import { mkdtemp, rm, writeFile, access } from 'node:fs/promises';
import { tmpdir } from 'node:os';
/** A local model executes in a disposable child, without model-provider credentials. */
import { fork } from 'node:child_process';
import { createRequire } from 'node:module';
import { delimiter, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { inspectLocalModel, localConfig } from './local-models.js';
import { joinSegments, LocalRecognizer } from './asr.js';
import { splitWavChunks } from './wav.js';

export const modelEnvironment = (env = process.env) => Object.fromEntries(['PATH', 'SystemRoot', 'WINDIR', 'TMP', 'TEMP', 'TMPDIR'].filter(k => typeof env[k] === 'string').map(k => [k, env[k]]));
const fail = code => Object.assign(new Error('local speech model could not be used'), { code });

export class LocalModelProcess {
  constructor(description, runtime = null) {
    this.description = description;
    this.runtime = runtime;
    this.phase = 'loading';
    this.nextId = 0;
    this.pending = new Map();
  }
  snapshot() { return { phase: this.phase, ready: this.phase === 'ready', languages: this.description.languages, modelName: this.description.name, canSetLanguage: this.description.canSetLanguage }; }
  async prepare(signal) {
    signal?.throwIfAborted();
    if (this.child) return this.phase;
    const env = modelEnvironment();
    if (this.runtime) env.PATH = this.runtime.dir + (env.PATH ? delimiter + env.PATH : '');
    const child = fork(fileURLToPath(import.meta.url), ['--local-asr-worker'], {
      env, execArgv: [], windowsHide: true, stdio: ['ignore', 'ignore', this.runtime ? 'pipe' : 'ignore', 'ipc'],
    });
    this.child = child;
    this.providerRejected = false;
    let tail = '';
    child.stderr?.on('data', data => {
      tail = (tail + data.toString()).slice(-8192);
      if (/fallback to cpu|falling back to cpu/iu.test(tail)) this.providerRejected = true;
    });
    child.on('message', message => {
      const entry = this.pending.get(message?.id);
      if (!entry) return;
      this.pending.delete(message.id); clearTimeout(entry.timer);
      if (message.ok) entry.resolve(message.value); else entry.reject(fail('model-load-failed'));
    });
    const died = () => {
      if (this.child !== child) return;
      this.child = null;
      this.phase = 'error';
      for (const entry of this.pending.values()) { clearTimeout(entry.timer); entry.reject(fail('model-load-failed')); }
      this.pending.clear();
    };
    child.on('error', died);
    child.on('exit', died);
    try {
      let runtime = this.runtime;
      if (runtime?.backend === "directml") {
        const configDir = await mkdtemp(join(tmpdir(), "typeleast-dml-"));
        this.configDir = configDir;
        const config = join(configDir, "provider.txt");
        await writeFile(config, `device_id=${runtime.adapterIndex ?? 0}\n`, { flag: "wx" });
        runtime = { ...runtime, provider: "directml:" + config };
      } else if (runtime?.backend === "openvino") {
        const config = join(runtime.dir, "provider.txt");
        await access(config);
        runtime = { ...runtime, provider: "openvino:" + config };
      }
      const description = runtime ? { ...this.description, runtime } : this.description;
      await this.call('prepare', description, this.runtime ? 90_000 : 180_000, signal);
      if (this.providerRejected) throw fail('asr-provider-unavailable');
      this.phase = 'ready';
      return this.phase;
    } catch (error) { await this.release(); throw error; }
  }
  call(action, value, timeout = 300000, signal) {
    signal?.throwIfAborted();
    if (!this.child?.connected) return Promise.reject(fail('speech-not-ready'));
    return new Promise((resolve, reject) => {
      const id = ++this.nextId;
      const timer = setTimeout(() => { this.pending.delete(id); finish(reject)(fail('model-timeout')); void this.release(); }, timeout);
      const abort = () => { this.pending.delete(id); clearTimeout(timer); finish(reject)(signal.reason); void this.release(); };
      signal?.addEventListener('abort',abort,{once:true});
      const finish = fn => result => { signal?.removeEventListener('abort',abort); fn(result); };
      this.pending.set(id, { resolve:finish(resolve), reject:finish(reject), timer });
      this.child.send({ id, action, value }, error => {
        if (!error || !this.pending.delete(id)) return;
        clearTimeout(timer);
        finish(reject)(fail('model-load-failed'));
      });
    });
  }
  async transcribe(audio, language, signal) {
    if (!Buffer.isBuffer(audio) || audio.length > 128 * 1024 * 1024) return Promise.reject(fail('invalid-audio'));
    const chunks = audio.length > 25165824 ? splitWavChunks(audio) : [{ offsetSamples: 0, wav: audio }];
    if (chunks.some(chunk => chunk.wav.length > 25165824)) return Promise.reject(fail('invalid-audio'));
    signal?.throwIfAborted();
    if (!this.child) await this.prepare(signal);
    if (this.providerRejected) throw fail('asr-provider-unavailable');
    if (chunks.length === 1) {
      const result = await this.call('transcribe', { audio: audio.toString('base64'), language }, 300000, signal);
      if (this.providerRejected) throw fail('asr-provider-unavailable');
      return result;
    }
    const texts = [];
    const segments = [];
    let detectedLanguage = null;
    for (const chunk of chunks) {
      signal?.throwIfAborted();
      const part = await this.call('transcribe', { audio: chunk.wav.toString('base64'), language }, 300000, signal);
      if (this.providerRejected) throw fail('asr-provider-unavailable');
      if (part?.text?.trim()) texts.push(part.text);
      if (!detectedLanguage && part?.detectedLanguage) detectedLanguage = part.detectedLanguage;
      for (const seg of part?.segments ?? []) {
        segments.push({
          ...seg,
          index: segments.length,
          startSample: (seg.startSample ?? 0) + chunk.offsetSamples,
        });
      }
    }
    return { text: joinSegments(texts), language, detectedLanguage, segments };
  }
  metrics() { return this.call('metrics', null); }
  async release() {
    this.phase = 'error';
    const child = this.child; this.child = null;
    const configDir = this.configDir; this.configDir = null;
    if (configDir) await rm(configDir, { recursive: true, force: true }).catch(() => {});
    if (!child) return;
    for (const p of this.pending.values()) { clearTimeout(p.timer); p.reject(fail('model-load-failed')); } this.pending.clear();
    if (child.exitCode !== null || child.signalCode !== null) return;
    await new Promise(resolve => {
      const timer = setTimeout(() => child.kill('SIGKILL'), 2000);
      const done = () => { clearTimeout(timer); resolve(); };
      child.once('exit', done); child.once('error', done); child.kill();
    });
  }
}

function loadRuntime(dir) {
  const require = createRequire(import.meta.url);
  const addon = require(join(dir, 'sherpa-onnx.node'));
  // The vendor-specific native addon is isolated to this worker. All backends use
  // the same pinned upstream JS API and cannot replace the service's CPU addon.
  const id = require.resolve('sherpa-onnx-node/addon.js');
  require.cache[id] = { id, filename: id, loaded: true, exports: addon };
  return require('sherpa-onnx-node');
}

if (process.argv[2] === '--local-asr-worker' && process.send) {
  let recognizer;
  process.on('disconnect', () => process.exit(0));
  process.on('message', async ({ id, action, value }) => {
    try {
      let result;
      if (action === 'prepare' && !recognizer) {
        if (value.runtime) {
          const { modelId, modelsDir, numThreads, language, runtime } = value;
          recognizer = new LocalRecognizer({
            modelId, modelsDir, numThreads, language,
            provider: runtime.provider ?? runtime.backend,
            loadSherpa: () => loadRuntime(runtime.dir),
          });
        } else {
          const d = await inspectLocalModel({ name: value.name, family: value.family, directory: value.directory, files: value.files });
          recognizer = new LocalRecognizer({ modelsDir: d.directory, modelId: d.family, modelDefinition: { ...d, files: d.inventory },
            configFactory: options => localConfig(d, options), language: 'auto', numThreads: 2 });
        }
        if (await recognizer.prepare() !== 'ready') throw fail('model-load-failed');
        result = true;
      } else if (action === 'transcribe' && recognizer && typeof value.audio === 'string' && value.audio.length <= 33554432) {
        result = await recognizer.transcribe(Buffer.from(value.audio, 'base64'), value.language);
      } else if (action === 'metrics' && recognizer) {
        result = { rssMiB: Math.round(process.memoryUsage().rss / 1024 ** 2), maxRssMiB: Math.round(process.resourceUsage().maxRSS / 1024) };
      } else throw fail('invalid-local-model');
      process.send({ id, ok: true, value: result });
    } catch { process.send({ id, ok: false }); }
  });
}
