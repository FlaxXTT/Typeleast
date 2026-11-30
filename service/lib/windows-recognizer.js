/** Use an isolated GPU worker and retry the same audio on the bundled CPU when it fails. */
import { LocalRecognizer } from "./asr.js";
import { LocalModelProcess } from "./local-recognizer.js";
import { modelStatus, modelFor, filesForModel } from "./models.js";

export class WindowsRecognizer {
  constructor(options, runtimes) {
    this.options = options;
    this.runtimes = runtimes;
    this.cpu = options.cpu ?? new LocalRecognizer(options);
    this.makeWorker = options.makeWorker ?? ((info, runtime) => new LocalModelProcess(info, runtime));
    this.status = options.modelStatus ?? modelStatus;
    this.model = modelFor(options.modelId);
    this.selected = null;
    this.active = null;
    this.backend = null;
    this.provider = null;
    this.diagnostic = null;
    this.phase = "loading";
  }

  async prepare(signal, { retryFallback = false } = {}) {
    await this.runtimes.loading;
    signal?.throwIfAborted();
    const retryingGpu = retryFallback && this.active === this.cpu && this.runtimes.selected !== "cpu";
    if (this.active && this.selected === this.runtimeKey() && !retryingGpu) return this.phase;
    if (!(await this.status(this.options.modelsDir, filesForModel(this.model.id))).ready) {
      this.phase = "missing-model";
      return this.phase;
    }
    const key = this.runtimeKey();
    let worker;
    let backend = null;
    let diagnostic = null;
    for (const runtime of this.runtimes.candidates()) {
      const { modelId, modelsDir, numThreads, language } = this.options;
      const next = this.makeWorker({ modelId, modelsDir, numThreads, language, languages: this.model.languages }, runtime);
      try {
        if (await next.prepare(signal) === "ready") {
          worker = next;
          backend = runtime.backend;
          break;
        }
        diagnostic = "asr-provider-init-failed";
      } catch (error) {
        diagnostic = error.code === "model-timeout" ? "asr-provider-timeout" : "asr-provider-init-failed";
      }
      await next.release();
      signal?.throwIfAborted();
    }
    if (!worker && this.runtimes.selected !== "cpu" && !diagnostic) diagnostic = "asr-provider-not-installed";
    if (diagnostic) this.log(diagnostic);
    if (signal?.aborted) {
      await worker?.release();
      signal.throwIfAborted();
    }
    this.phase = worker ? "ready" : await this.cpu.prepare();
    const previous = this.active;
    this.active = worker ?? this.cpu;
    this.selected = this.phase === "ready" ? key : null;
    this.backend = backend ?? "cpu";
    this.provider = backend ? this.runtimes.selected : "cpu";
    this.diagnostic = diagnostic;
    if (previous && previous !== this.active) await previous.release();
    return this.phase;
  }

  runtimeKey() {
    return this.runtimes.selected + ":" + (this.runtimes.installed.get(this.runtimes.selected) ?? "") + ":" + (this.runtimes.adapterIndex ?? 0);
  }

  log(code) {
    this.options.logger?.warn?.("typeleast: Windows ASR %s: %s", this.runtimes.selected, code);
  }

  snapshot() {
    const state = this.active?.snapshot() ?? this.cpu.snapshot();
    return { ...state, phase: this.phase, ready: this.phase === "ready",
      runtimeAccel: { selected: this.runtimes.selected, active: this.provider,
        backend: this.backend, diagnostic: this.diagnostic } };
  }

  async transcribe(audio, language, signal) {
    if (await this.prepare(signal) !== "ready") throw Object.assign(new Error("Speech model is not ready"), { code: "speech-not-ready" });
    try {
      return await this.active.transcribe(audio, language, signal);
    } catch (error) {
      signal?.throwIfAborted();
      if (this.active === this.cpu || error.code === "invalid-language" || error.code === "invalid-audio") throw error;
      this.diagnostic = "asr-provider-decode-failed";
      this.log(this.diagnostic);
      await this.active.release();
      this.active = this.cpu;
      this.backend = "cpu";
      this.provider = "cpu";
      this.phase = await this.cpu.prepare();
      signal?.throwIfAborted();
      return this.cpu.transcribe(audio, language, signal);
    }
  }

  async release() {
    const active = this.active;
    this.active = null;
    this.selected = null;
    this.backend = null;
    this.provider = null;
    this.phase = "missing-model";
    await active?.release();
  }
}
