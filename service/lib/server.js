/**
 * The TypeLeast local service: one loopback HTTP server that recognises speech
 * on this computer and cleans the text with the user's own model.
 *
 * Both apps start it (bin/typeleast-service.mjs) and talk to it at
 * http://127.0.0.1:<port>/api/voice-polish. The port is chosen by the OS on
 * every start and published to <state dir>/runtime.json; the first line the
 * process prints on stdout carries it too.
 *
 * @module typeleast-service/server
 */
import { createServer } from "node:http";
import { mkdir, rm } from "node:fs/promises";
import { join } from "node:path";
import { format } from "node:util";
import { SpeechModels } from "./speech-models.js";
import { importModels, MODEL_FILES, modelStatus } from "./models.js";
import { loadConfig } from "./config.js";
import { createHandler, MAX_META_BYTES } from "./http.js";
import { defaultModelsDir, defaultStateDir, windowsRuntimesDir } from "./paths.js";
import { WindowsAsrRuntimes } from "./windows-asr-runtimes.js";
import { publishRuntime, withdrawRuntime } from "./runtime.js";
import { VoicePolishService } from "./service.js";
import { ensureToken } from "./token.js";
import { secureHandler } from "./secure-channel.js";
import { MAX_MEETING_BYTES } from "./tasks/meeting.js";

export const VERSION = "0.2.0";

/** Log lines go to stderr (stdout is reserved for the ready line). */
export const stderrLogger = {
  info: (...args) => process.stderr.write(`[typeleast] ${format(...args)}\n`),
  warn: (...args) => process.stderr.write(`[typeleast] warning: ${format(...args)}\n`),
  debug: () => {},
};

/**
 * Start the service.
 * @param {object} [options] - stateDir, modelsDir, port (0 = any), logger, and recognizer for tests.
 * @returns {Promise<{port: number, service: VoicePolishService, recognizer: object, stateDir: string, modelsDir: string, close: () => Promise<void>}>}
 */
export async function startService(options = {}) {
  const stateDir = options.stateDir ?? defaultStateDir();
  const modelsDir = options.modelsDir ?? defaultModelsDir();
  const logger = options.logger ?? stderrLogger;
  const host = "127.0.0.1";

  await mkdir(stateDir, { recursive: true });
  const { value: config, issues } = await loadConfig(stateDir);
  for (const issue of issues) logger.warn?.("config.json: %s", issue.message);

  // Versions up to 1.17.8 kept a history of digests and a copy of the dictionary here;
  // the apps own the history now, so the leftovers are removed.
  for (const leftover of ["history.jsonl", "dictionary.json"]) await rm(join(stateDir, leftover), { force: true }).catch(() => {});
  if (process.platform === "win32" && !options.recognizer && options.bundledModelsDir) {
    const { missing } = await modelStatus(modelsDir);
    if (missing.length) {
      try {
        await importModels({ from: options.bundledModelsDir, modelsDir, files: MODEL_FILES.filter(file => missing.includes(file.id)) });
      } catch { logger.warn?.("typeleast: bundled CPU ASR model could not be copied"); }
    }
  }
  const recognizer = options.recognizer ?? new SpeechModels({
    modelsDir, selectionPath: join(stateDir, "speech-model.json"), numThreads: config.numThreads,
    language: config.language, logger, localASREnabled: options.localASREnabled,
    runtimes: process.platform === "win32" && process.arch === "x64"
      ? new WindowsAsrRuntimes({ dir: options.runtimesDir ?? windowsRuntimesDir(), logger }) : undefined,
  });
  const service = new VoicePolishService({
    recognizer,
    config,
    stateDir,
    logger,
    version: VERSION,
  });
  if (recognizer instanceof SpeechModels) recognizer.beforeActivate = async signal => {
    while (service.pending > 0 || service.queue > 0) { signal?.throwIfAborted(); await new Promise(resolve => setTimeout(resolve, 50)); }
  };
  const token = await ensureToken(join(stateDir, "api-token"));

  const plainHandler = createHandler({ service, logger, currentToken: async () => token, proofKey: options.proofKey ?? null });
  const maxSecureBytes = Math.max(
    2 * MAX_MEETING_BYTES,
    Math.ceil((config.maxAudioBytes + 46 + MAX_META_BYTES) * 4 / 3),
  ) + 2 * 1024 * 1024;
  const handler = options.secureTransport ? secureHandler(plainHandler, options.proofKey, maxSecureBytes) : plainHandler;
  const server = createServer((req, res) => {
    void handler(req, res);
  });
  await new Promise((resolve, reject) => {
    server.once("error", reject);
    server.listen(options.port ?? 0, host, () => {
      server.off("error", reject);
      resolve();
    });
  });
  const port = server.address().port;
  await publishRuntime({ stateDir, port, pid: process.pid, version: VERSION, startedAt: service.startedAt, host });
  logger.info?.("listening on %s:%d", host, port);

  // Loading the model takes about half a second; requests that arrive first
  // get speech-not-ready and the apps show "loading".
  void recognizer.prepare();

  let closed = false;
  return {
    port,
    service,
    recognizer,
    stateDir,
    modelsDir,
    async close() {
      if (closed) return;
      closed = true;
      service.meetings.cancel();
      // Kill a persistent speech worker immediately, including when an HTTP
      // request is still waiting for recognition. Do not wait for its queue.
      try { await recognizer.release?.(); } catch { /* Continue closing the server. */ }
      await withdrawRuntime({ stateDir, pid: process.pid });
      server.closeAllConnections?.();
      await new Promise((resolve) => server.close(() => resolve()));
    },
  };
}
