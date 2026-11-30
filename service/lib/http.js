/**
 * Loopback HTTP surface for the dictation apps.
 *
 * The server listens on 127.0.0.1 only (server.js). On top of that:
 *   - the Host header must be loopback (a DNS-rebinding guard: a web page in a
 *     browser cannot reach this port under another name);
 *   - every request needs the private bearer token, compared in constant time;
 *   - bodies are bounded before they are buffered.
 *
 * @module typeleast-service/http
 */
import { createHmac } from "node:crypto";
import { join } from "node:path";
import { libraryRequest } from "./agent-library.js";
import { authorize } from "./token.js";
import { WavError } from "./wav.js";
import { normalizeFieldContext, parseFieldContext } from "./context.js";
import { completeOpenAI, normalizeRoute, parseRouteHeader, probeThinking } from "./openai-compat.js";
import { MAX_MEETING_BYTES } from "./tasks/meeting.js";
import { organizeSpeaks } from "./tasks/speak.js";
import { getPromptChat, importPromptAsSkill, registerPromptsChatMcp, searchPromptsChat } from "./prompts-chat.js";


export const ROUTE_PREFIX = "/api/voice-polish";
export const MAX_JSON_BYTES = 256 * 1024;
/** The metadata object sent with each dictation ahead of the audio. */
export const MAX_META_BYTES = 128 * 1024;

const LOOPBACK_HOSTS = new Set(["127.0.0.1", "localhost", "[::1]", "::1"]);

/** Reject requests whose Host header is not loopback. */
export function hostAllowed(req) {
  const header = req.headers?.host;
  if (typeof header !== "string" || header.length === 0) return false;
  const name = header.startsWith("[") ? header.slice(0, header.indexOf("]") + 1) : header.split(":")[0];
  return LOOPBACK_HOSTS.has(name.toLowerCase());
}

/** Write a JSON reply. */
function reply(res, status, body) {
  const json = JSON.stringify(body);
  res.writeHead(status, { "content-type": "application/json; charset=utf-8", "content-length": Buffer.byteLength(json) });
  res.end(json);
}

/** Buffer a request body with a hard ceiling. */
function readBody(req, limit) {
  return new Promise((resolve, reject) => {
    const declared = Number(req.headers["content-length"]);
    if (Number.isFinite(declared) && declared > limit) {
      const error = new Error("request body too large");
      error.status = 413;
      error.code = "payload-too-large";
      reject(error);
      return;
    }
    const chunks = [];
    let size = 0;
    req.on("data", (chunk) => {
      size += chunk.length;
      if (size > limit) {
        const error = new Error("request body too large");
        error.status = 413;
        error.code = "payload-too-large";
        req.destroy();
        reject(error);
        return;
      }
      chunks.push(chunk);
    });
    req.on("end", () => resolve(Buffer.concat(chunks)));
    req.on("error", reject);
  });
}

/** Translate a thrown value into an HTTP status and code. */
function classify(error) {
  if (error instanceof SyntaxError) return { status: 400, code: "invalid-json" };
  const code = error?.code ?? (error instanceof WavError ? "invalid-audio" : "error");
  switch (code) {
    case "payload-too-large":
      return { status: 413, code };
    case "invalid-runtime":
    case "invalid-model":
    case "invalid-local-model":
    case "invalid-language":
    case "invalid-prompt":
    case "invalid-task":
    case "invalid-meeting-id":
      return { status: 400, code };
    case "invalid-audio":
    case "audio-too-large":
      return { status: 400, code };
    case "speech-model-changed":
    case "runtime-busy":
    case "runtime-not-installed":
    case "model-busy":
    case "model-not-installed":
    case "meeting-cancelled":
      return { status: 409, code };
    case "runtime-unsupported":
    case "meeting-not-found":
      return { status: 404, code };
    case "beta-expired":
      return { status: 410, code };
    case "busy":
      return { status: 429, code };
    case "speech-not-ready":
      return { status: 503, code };
    default:
      return { status: 500, code };
  }
}

/** The HMAC answer to the app's challenge, or nothing when there is no key or no valid challenge. */
export function proofFor(proofKey, challenge) {
  if (!proofKey || typeof challenge !== "string" || !/^[0-9a-f]{32,128}$/.test(challenge)) return {};
  return { proof: createHmac("sha256", Buffer.from(proofKey, "hex")).update(challenge).digest("hex") };
}

/**
 * Build the request handler. Dependencies are injected so this module can be
 * exercised in tests without a network listener.
 * @param {object} options - service, token accessor and logger.
 * @returns {(req: object, res: object) => Promise<void>} the route handler.
 */
export function createHandler(options) {
  const { service, logger } = options;
  // Shared with the app that started this process (see bin/typeleast-service.mjs).
  const proofKey = typeof options.proofKey === "string" && options.proofKey.length > 0 ? options.proofKey : null;
  const currentToken = options.currentToken;

  return async function handle(req, res) {
    const controller=new AbortController();
    res.once?.("close",()=>{if(!res.writableEnded)controller.abort(new DOMException("Client disconnected","AbortError"));});
    try {
      if (!hostAllowed(req)) {
        reply(res, 403, { error: "requests must address a loopback host", code: "forbidden-host" });
        return;
      }
      const token = await currentToken();
      if (!authorize(token, req.headers.authorization)) {
        reply(res, 401, { error: "missing or invalid bearer token", code: "unauthorized" });
        return;
      }
      const url = new URL(req.url ?? "/", "http://127.0.0.1");
      if (url.pathname !== ROUTE_PREFIX && !url.pathname.startsWith(ROUTE_PREFIX + "/")) {
        reply(res, 404, { error: `unknown endpoint ${url.pathname}`, code: "not-found" });
        return;
      }
      const route = url.pathname.slice(ROUTE_PREFIX.length) || "/";

      if (route === "/health" && req.method === "GET") {
        const state = service.snapshot();
        reply(res, 200, {
          ok: state.speech.ready || state.speech.phase === "disabled",
          service: "typeleast",
          version: state.version,
          provider: state.provider,
          model: state.model,
          speech: state.speech,
          strength: state.strength,
          task: state.task,
          maxOutputTokens: state.maxOutputTokens,
          pending: state.pending,
          queue: state.queue,
          pid: process.pid,
          ...proofFor(proofKey, req.headers["x-typeleast-challenge"]),
          // Added fields only: the native client decodes the ones above. These
          // say why polishing fell back, which `ok` (recogniser readiness) does not.
          promptSource: state.promptSource,
          promptVersion: state.promptVersion,
          temperature: state.temperature,
          stats: state.stats,
          recentFailures: state.recentFailures,
        });
        return;
      }

      if (route === "/test-llm" && req.method === "POST") {
        // Test the selected route with fixture text. Nothing is recorded in
        // history, and neither the key nor probe responses are echoed back.
        const body = JSON.parse((await readBody(req, MAX_JSON_BYTES)).toString("utf8") || "{}");
        const llm = normalizeRoute(body.llm);
        if (!llm) {
          reply(res, 400, { ok: false, error: "base URL must be https (or http to this computer), and model and key are required", code: "invalid-route" });
          return;
        }
        const started = Date.now();
        const connected = async (details) => {
          const ms = Date.now() - started;
          const thinkingCapability = body.probeThinking === true ? await probeThinking({ route: llm }) : undefined;
          reply(res, 200, { ok: true, ms, model: llm.model, ...details, thinkingCapability });
        };
        try {
          const result = await completeOpenAI({
            route: llm,
            system: "Reply with exactly: OK",
            user: "ping",
            maxTokens: 64,
            timeoutMs: 20000,
            ...(body.probeThinking === true ? { maxTransportAttempts: 1 } : {}),
          });
          await connected({ sample: String(result.text).slice(0, 40) });
        } catch (error) {
          // A reply cut off at the token limit still proves the address, key and
          // model all work; the model just thinks before answering.
          if (error?.kind === "max-tokens") {
            await connected({ code: "thinking", note: "model thinks before answering" });
            return;
          }
          reply(res, 200, { ok: false, ms: Date.now() - started, code: error?.code ?? error?.kind ?? "error", error: error instanceof Error ? error.message : String(error) });
        }
        return;
      }

      if (route.startsWith("/models/runtimes") &&
          ["/models/runtimes", "/models/runtimes/download", "/models/runtimes/active", "/models/runtimes/cancel"].includes(route)) {
        const recognizer = service.recognizer;
        if (!recognizer.runtimes) throw Object.assign(new Error("ASR runtime management is available on Windows x64"), { code: "runtime-unsupported" });
        if (route === "/models/runtimes" && req.method === "GET") {
          reply(res, 200, await recognizer.runtimeCatalog());
          return;
        }
        if (route === "/models/runtimes/cancel" && req.method === "POST") {
          recognizer.runtimes.cancel();
          reply(res, 200, { ok: true });
          return;
        }
        if (route === "/models/runtimes/download" && req.method === "POST" || route === "/models/runtimes/active" && req.method === "PUT") {
          const body = JSON.parse((await readBody(req, MAX_JSON_BYTES)).toString("utf8") || "{}");
          if (typeof body?.provider !== "string") throw Object.assign(new Error("ASR runtime provider required"), { code: "invalid-runtime" });
          if (route.endsWith("/download")) {
            recognizer.runtimes.download(body.provider, body.source);
            reply(res, 202, { ok: true });
          } else {
            await recognizer.activateRuntime(body.provider, body.adapterIndex);
            reply(res, 200, await recognizer.runtimeCatalog());
          }
          return;
        }
      }

      if (route === "/models" && req.method === "GET") {
        reply(res, 200, await service.recognizer.catalog());
        return;
      }
      if (route === "/models/local-asr" && req.method === "PUT") {
        const body = JSON.parse((await readBody(req, MAX_JSON_BYTES)).toString("utf8"));
        if (typeof body?.enabled !== "boolean") {
          reply(res, 400, { error: "enabled must be a boolean", code: "invalid-model" });
          return;
        }
        service.recognizer.setLocalEnabled(body.enabled);
        reply(res, 200, { ok: true });
        return;
      }
      if (route === '/models/storage/delete' && req.method === 'POST') {
        const body = JSON.parse((await readBody(req, MAX_JSON_BYTES)).toString('utf8') || '{}');
        if (typeof body.modelId !== 'string' || typeof body.partialOnly !== 'boolean')
          throw Object.assign(new Error('invalid storage request'), { code: 'invalid-model' });
        await service.recognizer.clearModelStorage(body.modelId, body.partialOnly);
        reply(res, 200, { ok: true });
        return;
      }
      if (['/models/local/inspect', '/models/local/register', '/models/local/remove', '/models/register-known'].includes(route) && req.method === 'POST') {
        const body = JSON.parse((await readBody(req, MAX_JSON_BYTES)).toString('utf8') || '{}');
        if (route === '/models/local/inspect') reply(res, 200, await service.recognizer.inspectLocal(body));
        else if (route === '/models/local/register') reply(res, 202, { ok: true, modelId: service.recognizer.registerLocal(body) });
        else {
          if (typeof body?.modelId !== 'string') throw Object.assign(new Error('invalid model id'), { code: 'invalid-model' });
          if (route === '/models/register-known') await service.recognizer.registerKnown(body.modelId);
          else await service.recognizer.removeLocal(body.modelId);
          reply(res, 200, { ok: true });
        }
        return;
      }
      if (["/models/download", "/models/active", "/models/download/cancel"].includes(route)
          && req.method === (route === "/models/active" ? "PUT" : "POST")) {
        const body = JSON.parse((await readBody(req, MAX_JSON_BYTES)).toString("utf8") || "{}");
        if (!body || Array.isArray(body) || typeof body !== "object") {
          reply(res, 400, { error: "model request must be an object", code: "invalid-model" }); return;
        }
        const modelId = body.modelId === undefined ? (service.recognizer.defaultId ?? "sensevoice-small") : body.modelId;
        // An empty mirror means huggingface.co itself, even if the service started with HF_ENDPOINT:
        // clearing the setting takes effect without a restart. No field keeps the startup default.
        const endpoint = typeof body.endpoint !== "string" ? undefined
          : body.endpoint.trim() === "" ? "" : /^https:\/\/[^/\s]+/i.test(body.endpoint) ? body.endpoint : undefined;
        if (route === "/models/download/cancel") service.recognizer.cancel(modelId);
        else if (typeof service.recognizer.start === "function") {
          service.recognizer.start(modelId, { endpoint, activate: route === "/models/active" || body.activate !== false, download: route !== "/models/active" });
        } else await service.recognizer.downloadAndPrepare({ endpoint });
        reply(res, 202, { ok: true, phase: "accepted" });
        return;
      }

      if (route === "/tasks/progress" && req.method === "GET") {
        reply(res, 200, service.taskProgress(url.searchParams.get('id'))); return;
      }
      if (["/prompts-chat/search", "/prompts-chat/get", "/prompts-chat/import-skill", "/prompts-chat/register-mcp"].includes(route) && req.method === "POST") {
        const body = JSON.parse((await readBody(req, MAX_JSON_BYTES)).toString("utf8") || "{}");
        if (route === "/prompts-chat/search") {
          reply(res, 200, await searchPromptsChat({
            query: body.query, limit: body.limit, fetchImpl: service.fetchImpl, signal: controller.signal,
          }));
        } else if (route === "/prompts-chat/get") {
          reply(res, 200, await getPromptChat({
            id: body.id, fetchImpl: service.fetchImpl, signal: controller.signal,
          }));
        } else if (route === "/prompts-chat/import-skill") {
          reply(res, 200, await importPromptAsSkill({ stateDir: service.stateDir, prompt: body }));
        } else {
          reply(res, 200, await registerPromptsChatMcp({ stateDir: service.stateDir }));
        }
        return;
      }
      if (route === "/polish" && req.method === "POST") {
        const body = JSON.parse((await readBody(req, MAX_JSON_BYTES)).toString("utf8") || "{}");
        const result = await service.polish({
          rawText: body.text,
          protectedTerms: body.protectedTerms,
          skipCleanup: body.skipCleanup === true,
          shortCleanup: body.shortCleanup,
          targetWindowTitle: typeof body.targetWindowTitle === "string" ? body.targetWindowTitle.slice(0, 200) : undefined,
          betaSession: typeof body.betaSession === "string" ? body.betaSession : null,
          betaSkip: body.betaSkip === true,
          retryInitial: body.retryInitial === true,
          task: body.task,
          source: body.source === 'selection' ? 'selection' : null,
          baseline: typeof body.baseline === "string" ? body.baseline : null,
          translatePrompt: typeof body.translatePrompt === "string" ? body.translatePrompt : "",
          requestId: body.requestId,
          profile: typeof body.profile === "string" ? body.profile : "",
          language: typeof body.language === "string" ? body.language : "auto",
          appHint: body.appHint ?? null,
          strength: body.strength,
          fieldContext: normalizeFieldContext(body.fieldContext),
          llm: normalizeRoute(body.llm),
          llmBackups: body.llmBackups,
          hasConfiguredBackups: body.hasConfiguredBackups === true,
          translateTo: typeof body.translateTo === "string" ? body.translateTo : null,
          variants: body.variants ?? null,
          signal: controller.signal,
        });
        // service.polish() records the attempt itself.
        reply(res, 200, {
          requestId: body.requestId ?? null,
          task: result.task,
          text: result.text,
          raw: result.raw,
          suggestions: [],
          fallback: result.fallback,
          fallbackReason: result.reason ?? undefined,
          model: result.model,
          provider: result.provider,
          ...(result.switchedProvider ? { switchedProvider: true } : {}),
          ...(result.offerFailover ? { offerFailover: true } : {}),
          ms: result.ms,
          ...(result.translated ? { translated: result.translated } : {}),
          ...(result.translationProgress ? { translationProgress: result.translationProgress } : {}),
          ...(result.corrections ? { corrections: result.corrections } : {}),
          ...(result.intention ? { intention: result.intention } : {}),
          ...(result.qualityReview ? { qualityReview: result.qualityReview } : {}),
          ...(result.beta ? { beta: result.beta } : {}),
          ...(result.effortHint ? { effortHint: result.effortHint } : {}),
          ...(result.localDirect ? { localDirect: true } : {}),
        });
        return;
      }

      if (route === "/profile" && req.method === "POST") {
        // The history items are only read here to write the description; nothing is stored.
        const body = JSON.parse((await readBody(req, MAX_JSON_BYTES)).toString("utf8") || "{}");
        reply(res, 200, await service.buildProfile({ llm: normalizeRoute(body.llm), items: body.items, signal: controller.signal }));
        return;
      }

      if (route === "/agent-library" && req.method === "POST") {
        const body = JSON.parse((await readBody(req, MAX_JSON_BYTES)).toString("utf8") || "{}");
        const allowed = ["list", "scan-skills", "scan-mcps", "confirm-mcp-scan", "preview-import", "confirm-import",
          "preview-github-import", "confirm-github-import", "preview-skills", "invoke", "set-library-ignored"];
        if (!allowed.includes(body?.action) || !service.stateDir) {
          reply(res, 400, { error: "invalid-request" });
          return;
        }
        try {
          reply(res, 200, await libraryRequest(body, { storage: join(service.stateDir, "agent-tool-library.json") }));
        } catch (error) {
          const code = ["changed", "invalid-request", "library-full", "github-link", "github-unavailable",
            "github-rate-limit", "github-too-large", "github-no-skill"].includes(error?.message) ? error.message : "unavailable";
          reply(res, 200, { error: code });
        }
        return;
      }

      if (route === "/speak/organize" && req.method === "POST") {
        const body = JSON.parse((await readBody(req, MAX_JSON_BYTES)).toString("utf8") || "{}");
        try {
          reply(res, 200, await organizeSpeaks({ items: body.items, route: normalizeRoute(body.llm),
            language: body.language, classifyOnly: body.classifyOnly === true, includePreview: body.includePreview === true,
            complete: options => service.complete(options), signal: controller.signal }));
        } catch {
          reply(res, 200, { items: [] });
        }
        return;
      }

      if (route === "/prompts/recommend-model" && req.method === "POST") {
        const body = JSON.parse((await readBody(req, MAX_JSON_BYTES)).toString("utf8") || "{}");
        reply(res, 200, await service.recommendModel({ llm: normalizeRoute(body.llm), appHint: body.appHint, windowTitle: body.windowTitle, task: body.task, signal: controller.signal }));
        return;
      }

      if (route === "/dictate" && req.method === "POST") {
        // The body is a JSON object (x-voice-meta-bytes long, may be 0) then the WAV. The object
        // carries what cannot travel in a header, such as the learned description of the user's work.
        const metaBytes = Number(req.headers["x-voice-meta-bytes"] ?? "0");
        if (!Number.isInteger(metaBytes) || metaBytes < 0 || metaBytes > MAX_META_BYTES) {
          reply(res, 400, { error: "invalid-meta", code: "invalid-meta" });
          return;
        }
        const body = await readBody(req, service.config.maxAudioBytes + 46 + metaBytes);
        let meta = {};
        if (metaBytes > 0) {
          try { meta = JSON.parse(body.subarray(0, metaBytes).toString("utf8")); } catch { meta = null; }
          if (meta === null || typeof meta !== "object" || Array.isArray(meta)) {
            reply(res, 400, { error: "invalid-meta", code: "invalid-meta" });
            return;
          }
        }
        const audio = body.subarray(metaBytes);
        const result = await service.transcribeAndPolish({
          recognitionOnly: req.headers["x-voice-recognition-only"] === "1",
          speechModelId: typeof req.headers["x-voice-speech-model"] === "string" ? req.headers["x-voice-speech-model"] : undefined,
          skipCleanup: meta.skipCleanup === true,
          shortCleanup: meta.shortCleanup,
          targetWindowTitle: typeof meta.targetWindowTitle === "string" ? meta.targetWindowTitle.slice(0, 200) : undefined,
          protectedTerms: meta.protectedTerms,
          profile: typeof meta.profile === "string" ? meta.profile : "",
          baseline: typeof meta.baseline === "string" ? meta.baseline : null,
          translatePrompt: typeof meta.translatePrompt === "string" ? meta.translatePrompt : "",
          task: req.headers["x-voice-task"],
          requestId: req.headers["x-request-id"] ?? undefined,
          audio,
          signal: controller.signal,
          language: req.headers["x-voice-language"] ?? undefined,
          appHint: req.headers["x-voice-app"] ?? null,
          strength: req.headers["x-voice-strength"] ?? undefined,
          fieldContext: parseFieldContext(req.headers["x-voice-context"]),
          llm: parseRouteHeader(req.headers["x-voice-llm"]),
          llmBackups: meta.llmBackups,
          hasConfiguredBackups: meta.hasConfiguredBackups === true,
          betaSession: req.headers["x-voice-beta-session"] || null,
          retryInitial: meta.retryInitial === true,
          translateTo: req.headers["x-voice-translate"] || null,
          variants: req.headers["x-voice-variants"] || null,
        });
        reply(res, 200, result);
        return;
      }

      // A meeting: the WAV goes up, then the app polls. The transcript comes with the finished status.
      if (route === "/meetings" && req.method === "POST") {
        const language = typeof req.headers["x-voice-language"] === "string" ? req.headers["x-voice-language"] : "auto";
        const requestId = req.headers["x-meeting-request-id"];
        const split = Number(req.headers["x-meeting-track-bytes"] ?? 0);
        if (!Number.isInteger(split) || split < 0 || split > MAX_MEETING_BYTES ||
            (split > 0 && !service.meetings.dualTrack)) throw Object.assign(new Error("Invalid meeting track boundaries"), { code: "invalid-audio" });
        const payload = await readBody(req, split ? 2 * MAX_MEETING_BYTES : MAX_MEETING_BYTES);
        if (split && payload.length !== split * 2)
          throw Object.assign(new Error("Meeting tracks must have the same length"), { code: "invalid-audio" });
        reply(res, 202, { id: service.meetings.start({ audio: split ? payload.subarray(0, split) : payload,
          loopback: split ? payload.subarray(split) : undefined, language, requestId }) });
        return;
      }
      if (route === "/meetings/status" && req.method === "GET") {
        reply(res, 200, service.meetings.status(url.searchParams.get("id")));
        return;
      }
      if (route === "/meetings/cancel" && req.method === "POST") {
        const body = JSON.parse((await readBody(req, MAX_JSON_BYTES)).toString("utf8") || "{}");
        reply(res, 200, { ok: true, cancelled: service.meetings.cancel(typeof body?.id === "string" ? body.id : "") });
        return;
      }

      // Prompt Beta: generate without answering the questions, or forget them.
      if ((["/prompts/beta/finish", "/prompts/beta/cancel", "/assistant/finish", "/assistant/cancel"].includes(route)) && req.method === "POST") {
        const body = JSON.parse((await readBody(req, MAX_JSON_BYTES)).toString("utf8") || "{}");
        const sessionId = typeof body?.sessionId === "string" ? body.sessionId : "";
        if (route.endsWith("/cancel")) {
          reply(res, 200, { ok: true, cancelled: service.cancelBeta(sessionId) });
          return;
        }
        const result = await service.polish({
          // Answers chosen in the panel but not sent before 生成.
          rawText: typeof body?.answer === "string" ? body.answer : "",
          appHint: req.headers["x-voice-app"] ?? null,
          strength: "promptbeta",
          llm: parseRouteHeader(req.headers["x-voice-llm"]),
          llmBackups: body.llmBackups,
          hasConfiguredBackups: body.hasConfiguredBackups === true,
          betaSession: sessionId,
          betaSkip: true,
          variants: req.headers["x-voice-variants"] || null,
          signal: controller.signal,
        });
        reply(res, 200, {
          requestId: null, task:"assistant", text: result.text, raw: result.raw, fallback: result.fallback,
          fallbackReason: result.reason ?? undefined, model: result.model, provider: result.provider,
          ...(result.switchedProvider ? { switchedProvider: true } : {}),
          ...(result.offerFailover ? { offerFailover: true } : {}),
          suggestions: result.suggestions ?? [],
          strength: "promptbeta", ms: result.ms, ...(result.beta ? { beta: result.beta } : {}),
        });
        return;
      }

      reply(res, 404, { error: `unknown endpoint ${url.pathname}`, code: "not-found" });
    } catch (error) {
      const { status, code } = classify(error);
      // JSON parser errors may include submitted keys or text. Never echo the input.
      const detail = code === "invalid-json" ? "invalid JSON body" : status >= 500 ? "internal service error" : error instanceof Error ? error.message : String(error);
      if (status >= 500) logger?.warn?.("typeleast: request failed (%s)", code);
      if (!res.headersSent) reply(res, status, { error: detail, code });
      else res.destroy();
    }
  };
}
