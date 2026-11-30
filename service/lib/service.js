/**
 * VoicePolishService — "transcribe, then make it sayable".
 *
 * Two entry points matter:
 *   polish()              text -> cleaned text (/polish)
 *   transcribeAndPolish() WAV  -> text (/dictate, used by both apps)
 *
 * Both share one rule: the raw transcript is never lost. Any failure, timeout,
 * rejection, missing key or missing model returns the raw text (deterministically
 * tidied) with a reason and a short detail.
 *
 * The service keeps no dictation history: each app keeps it (encrypted) and sends,
 * with every request, the short description of the user's work it learned from it.
 *
 * Recognition is local (asr.js). Cleanup uses the model and API key the app
 * sends with each request (openai-compat.js); the service stores no key.
 *
 * @module typeleast-service/service
 */
import { canonicalStrength, LANGUAGES } from "./config.js";
import { taskFor } from "./dictation-task.js";
import { redactSecrets } from "./context.js";
import { promptVersionFor, readSavedPrompt } from "./prompt.js";
import { completeOpenAI, isAppleIntelligence, normalizeRoute, routeLabel } from "./openai-compat.js";
import { modelCompletion, modelRoutes } from "./model-failover.js";
import { createDeadline } from "./llm.js";
import { tidy } from "./tidy.js";
import { validateWav } from "./wav.js";
import { hasRepetitionLoop } from "./asr-review.js";
import { TRANSLATE_LANGUAGES } from "./prompts/translate.js";
import { applyVariants, parseVariants } from "./variants.js";
import { runDictation, runShortDictation, shortDictationUnits } from "./tasks/dictation.js";
import { resolveSelfCorrections } from "./self-correction.js";
import { keepsSpokenSymbols, renderSpokenSymbols } from "./spoken-symbols.js";
import { runTranslation } from "./tasks/translation.js";
import { AssistantSessions } from "./tasks/assistant.js";
import { buildProfile } from "./tasks/profile.js";
import { ModelRecommender } from "./tasks/model-recommend.js";
import { MeetingJobs } from "./tasks/meeting.js";
import { timing } from "./tasks/timing.js";
import { recommendEffortHint } from "./effort-hint.js";

const SELF_CORRECTION_CUE = new RegExp([
  // Unambiguous spoken self-correction verbs/phrases
  "(?:说错了|說錯了|讲错了|講錯了|打错了|打錯了|念错了|唸錯了|口误|口誤|嘴瓢|重来|重來|我是说|我是說|准确来说|準確來說|准确说|準確說|改(?:成|为|為)|换(?:成|为|為)|換(?:成|为|為))",
  // Contextual Chinese retraction markers after a clause boundary or filler (avoids evaluative "方案不对" / "这不是")
  "(?:(?:^|[，,、。！？!?\\s])(?:呃|额|嗯|啊|哎|哦|噢|诶)*\\s*(?:不是|不对|不對)(?=[，,、\\s]|不是|不对|不對|应该|應該|是|改|换|換|要|用))",
  // Spoken pause/retraction cues ("等一下", "等等")
  "(?:(?:^|[，,、。！？!?\\s])(?:呃|额|嗯|啊|哎|哦|噢|诶)?\\s*(?:等一下|等等)(?=[，,、\\s]|是|要|改|换|換|把|给|給|用))",
  // Resignation/retraction "算了" when not idiomatic "就算了/算了吧"
  "(?:(?<![就也都]|还是|還是)算了(?!吧|呗|唄))",
  // Inline filler immediately overriding a number/date/time/floor ("在二楼，哦三楼会议室")
  "(?:[，,、\\s](?:哦|噢|呃|额|哎)[，,、\\s]*(?:[零〇一二两兩三四五六七八九十百千万萬\\d]+|[周星期][一二三四五六日天]|上午|下午|晚上|明天|后天|後天|下周|下週))",
  // English spoken self-correction cues (avoids bare evaluative "actually")
  "(?:\\b(?:sorry|i meant|no wait|wait no|scratch that|make that|or rather)\\b|(?:^|[，,、。.\\s])actually(?=[，,\\s]*(?:no|make|let'?s|change|never ?mind|wait)))",
].join("|"), "iu");

const MULTI_TOPIC_CUE = new RegExp([
  // Chinese discourse enumerators (avoids "第一次", "最后结果", "说对了", "你还有吗")
  "第一(?=[，,、：:\\s]|点|點|个|個|是|步|条|條|项|項|件|方面)",
  "(?:^|[，,、。！？!?\\s])(?:首先|其次|另外|顺便|順便|差点忘了|差點忘了|一是|二是|三是)",
  "(?:^|[，,、。！？!?\\s])(?:还有|還有)(?=[，,、：:\\s]|一(?:个|個|点|點|件|条|條|项|項)|就是|是)",
  "(?:^|[，,、。！？!?\\s])(?:对了|對了)(?=[，,、：:\\s])",
  "(?:^|[，,、。！？!?\\s])(?:最后|最後)(?=[，,、：:\\s]|一(?:点|點|个|個|条|條|项|項|步|件)|再|还|還|要|是|把|给|給|帮|幫|说|說|提|补充|補充)",
  // English discourse markers (avoids "first time", "a second")
  "(?:^|[,.;\\s])(?:first(?:ly)?(?!\\s+(?:time|day|place|version|draft))|second(?:ly)?(?!\\s+(?:time|day|place|version|draft))|third(?:ly)?|also|by the way|finally)(?=[,:\\s])",
].join("|"), "giu");

const COMPACT_LIST_CUE = /(?:几个|幾個|几点|幾點|[三四五六七八九两兩\d]+(?:个|個|点|點|条|條|项|項|件事|东西|東西|地方|问题|問題)|分别是|分別是|如下|以下几|以下幾)/u;

const SPOKEN_FILLER_FOR_LLM = /(?:(?:那个|那個|这个|這個)(?=[，,、\s]|呃|额|嗯|啊|就是|然后|然後)|就是说|就是說|就是|然后|然後|其实|其實|大概|好像|怎么说|怎麼說|怎么讲|怎麼講|的话|的話|什么的|什麼的|\b(?:um|uh|er|erm|like|you know|i mean|sort of|kind of|basically|literally)\b)/iu;
const ALLOWED_ZH_REDUPLICATION = new Set([
  "看看", "试试", "想想", "等等", "慢慢", "好好", "刚刚", "谢谢", "哈哈", "呵呵", "嘻嘻",
  "人人", "天天", "年年", "常常", "往往", "轻轻", "悄悄", "早早", "快快", "多多", "少少",
  "高高", "小小", "大大", "长长", "短短", "妈妈", "爸爸", "哥哥", "姐姐", "弟弟", "妹妹",
  "爷爷", "奶奶", "宝宝", "星星", "点点", "件件", "条条", "处处", "时时", "事事", "家家",
  "户户", "个个", "次次", "回回", "声声", "步步", "层层", "重重", "默默", "渐渐", "微微",
  "聊聊", "问问", "听听", "说说", "写写", "改改", "查查", "找找", "算算", "走走", "坐坐",
  "稳稳", "顺顺", "亮亮", "确确", "实实", "仅仅", "偏偏", "白白", "活活", "生生", "硬硬",
  "软软", "暖暖", "凉凉", "满满", "空空", "松松", "紧紧", "准准", "乖乖", "呆呆", "傻傻",
  "偷偷", "暗暗", "静静",
]);
const QUESTION_CUE = /(?:吗|嗎|是不是|能不能|可不可以|有没有|有沒有|怎么|怎麼|为什么|為什麼|多少|几点|幾點|哪儿|哪兒|哪里|哪裡|哪个|哪個|谁|誰|啥|\b(?:what|why|how|when|where|who|which|can you|could you|would you|do you|is it|are there)\b)/iu;

function hasStutterRepeat(text) {
  if (/\b([a-z]{2,})\s+\1\b/iu.test(text)) return true;
  if (/([\p{Script=Han}])\1{2,}/u.test(text)) return true;
  if (/([\p{Script=Han}]{2,3})\1/u.test(text)) return true;
  for (const m of text.matchAll(/([\p{Script=Han}])\1/gu)) {
    if (!ALLOWED_ZH_REDUPLICATION.has(m[0])) return true;
  }
  return false;
}

/**
 * Decide whether a `minimal`-tier utterance is clean enough for 0ms / ¥0 local tidy()
 * instead of spending a cloud/model call. Uses 5 cleanliness/risk gates rather than
 * a rigid short-character cutoff so clean 15–25 unit sentences also bypass the model.
 */
export function canLocalTidyDirect(rawText, { units = shortDictationUnits(rawText), maxUnits = 25, protectedTerms = [] } = {}) {
  const text = String(rawText ?? "").trim();
  if (!text || units <= 0 || units > maxUnits || text.length > 512) return false;
  if (SPOKEN_FILLER_FOR_LLM.test(text)) return false;
  if (hasStutterRepeat(text)) return false;
  const hasHan = /\p{Script=Han}/u.test(text);
  const hasLatin = /[A-Za-z]/u.test(text);
  if (hasHan && hasLatin) return false;
  if (/\b[A-Za-z](?:[\s-]+[A-Za-z]){2,}\b/u.test(text)) return false;
  if (Array.isArray(protectedTerms) && protectedTerms.some(t => typeof t === "string" && t.length >= 2 && text.includes(t))) return false;
  const hasPunct = /[，,。！？!?；;：:、]/u.test(text);
  if (units > 12 && !hasPunct) return false;
  if (QUESTION_CUE.test(text) && !/[?？]\s*$/u.test(text)) return false;
  const internalPauses = (text.match(/[，,、；;：:]/gu) ?? []).length;
  if (internalPauses > 1) return false;
  const endMarks = (text.match(/[。！？!?]/gu) ?? []).length;
  if (endMarks > 1) return false;
  if (endMarks === 1 && !/[。！？!?]\s*$/u.test(text)) return false;
  return true;
}

/** Fast 0ms deterministic tiering replaces slow/biased LLM semantic routing. */
export function deterministicCleanupTier(rawText, { maxUnits = 25, fullAbove = 120, pendingCorrection = false } = {}) {
  if (pendingCorrection) return "full";
  const units = shortDictationUnits(rawText);
  const hasSelfCorr = SELF_CORRECTION_CUE.test(rawText);
  const topicMatches = (rawText.match(MULTI_TOPIC_CUE) ?? []).length;
  const pauseCount = (rawText.match(/[，,、；;：:]/gu) ?? []).length;
  const hasCompactList = COMPACT_LIST_CUE.test(rawText) && pauseCount >= 2;
  if (units <= maxUnits && !hasSelfCorr && topicMatches === 0 && !hasCompactList && rawText.length <= 512) return "minimal";
  if (units <= fullAbove && !hasSelfCorr && topicMatches <= 1 && !(hasCompactList && pauseCount >= 3)) return "brief";
  return "full";
}

/** Longest transcript cleaned by the model, in characters. */
export const TEXT_LIMIT = 32000;
/** Hard ceiling on concurrent recognition+polish work. */
const MAX_PENDING = 2;
/** How many further requests may wait before the endpoint reports backpressure. */
const MAX_QUEUE = 4;
/** How many recent fallbacks /health reports. */
const MAX_RECENT_FAILURES = 5;

class BackpressureError extends Error {
  constructor() {
    super("too many dictations in flight");
    this.name = "BackpressureError";
    this.code = "busy";
  }
}

/** Recognition, cleanup and validation for one user. */
export class VoicePolishService {
  /**
   * @param {object} options - recognizer, configuration and logger.
   */
  constructor(options) {
    this.recognizer = options.recognizer;
    this.config = options.config;
    this.stateDir = options.stateDir;
    /** fetch for model calls; injected in tests. */
    this.fetchImpl = options.fetchImpl;
    this.logger = options.logger ?? { info: () => {}, warn: () => {}, debug: () => {} };
    this.pending = 0;
    this.queue = 0;
    this.version = options.version ?? "0.2.0";
    /** The route of the most recent cleanup, for /health: "custom:<host>" and model id. */
    this.lastRoute = { provider: null, model: null };
    this.startedAt = Date.now();
    // dictations/polished/fallback/lastMs count /dictate; modelCalls and
    // modelFallbacks count every polish() that reached the model, /polish included.
    this.stats = { dictations: 0, polished: 0, fallback: 0, lastError: null, lastMs: null, modelCalls: 0, modelFallbacks: 0, jsonFallback: 0, jsonRecovered: 0 };
    /** Newest first; only attempts that reached the model and fell back. */
    this.recentFailures = [];
    /** Prompt mode's open clarifications. */
    this.assistant = new AssistantSessions(this.stateDir);
    this.recommender = new ModelRecommender({ complete: (o) => this.complete(o), redact: (text) => this.redactDetail(text), fetchImpl: this.fetchImpl });
    this.progress = new Map();
    this.meetings = new MeetingJobs({
      recognizer: signal => this.recognizer.meetingRecognizer(signal),
      dualTrack: Boolean(this.recognizer.runtimes), logger: this.logger,
    });
  }

  setProgress(id, value) {
    if (typeof id !== 'string' || !/^[A-Za-z0-9-]{1,80}$/.test(id)) return;
    for (const [key, item] of this.progress) if (Date.now() - item.updated > 600000) this.progress.delete(key);
    const previous = this.progress.get(id);
    if (previous) this.progress.delete(id);
    else if (this.progress.size >= 20) this.progress.delete(this.progress.keys().next().value);
    this.progress.set(id, {stage:value.stage,completed:value.completed,total:value.total,
      sourceCharacters:value.sourceCharacters ?? previous?.sourceCharacters,
      sourceWords:value.sourceWords ?? previous?.sourceWords, updated:Date.now()});
  }
  taskProgress(id) {
    const item = this.progress.get(id);
    return item && Date.now() - item.updated < 600000 ? {stage:item.stage,completed:item.completed,total:item.total,sourceCharacters:item.sourceCharacters,sourceWords:item.sourceWords} : {stage:'waiting',completed:0,total:0};
  }

  get strength() {
    return "prompt";
  }

  /**
   * Availability of the pieces this service needs, without doing any work.
   * @returns {object} a detached readiness report.
   */
  snapshot() {
    const speech = this.speechSnapshot();
    return {
      version: this.version,
      promptVersion: promptVersionFor(),
      startedAt: this.startedAt,
      provider: this.lastRoute.provider,
      model: this.lastRoute.model,
      promptSource: "typeleast",
      temperature: this.config.temperature ?? 0.3,
      maxOutputTokens: Math.min(this.config.maxOutputTokens ?? 8192, 8192),
      strength: this.strength,
      task: "dictation",
      speech,
      stats: { ...this.stats },
      recentFailures: this.recentFailures.map((entry) => ({ ...entry })),
      pending: this.pending,
      queue: this.queue,
    };
  }

  /** The local recogniser's state. */
  speechSnapshot() {
    try {
      return this.recognizer.snapshot();
    } catch (error) {
      return { providerId: null, phase: "unavailable", ready: false, error: message(error) };
    }
  }

  /**
   * Clean up one transcript.
   * @param {object} request - raw text, app hint, strength, session and signal.
   * @returns {Promise<object>} the polished (or raw) text plus telemetry.
   */
  async polish(request) {
    request = { ...request };
    const taskKind = taskFor(request);
    if (taskKind !== 'translation') request.translateTo = null;
    else if (!Object.hasOwn(TRANSLATE_LANGUAGES, request.translateTo ?? '')) throw Object.assign(new Error('translation target required'),{code:'invalid-task'});
    request.task = taskKind;
    request.strength = taskKind === "assistant" ? "promptbeta" : "prompt";
    const started = Date.now();
    const originalText = String(request.rawText ?? "").trim();
    const skipCleanup = taskKind === "dictation" && request.skipCleanup === true;
    const overLimit = !skipCleanup && Array.from(originalText).length > TEXT_LIMIT;
    const strength = canonicalStrength(request.strength ?? this.strength);
    const correction = taskKind === "dictation" && !skipCleanup && !overLimit ? resolveSelfCorrections(originalText) : null;
    const corrected = correction?.text ?? originalText;
    const rendered = taskKind === "dictation" ? renderSpokenSymbols(corrected) : null;
    const rawText = rendered?.text ?? corrected;
    if (rendered?.required.length) request.spokenSymbols = rendered;
    if (overLimit) return this.recordAndReturn(request, {
      task: taskKind, raw: originalText, text: tidy(rawText).text, fallback: true, reason: "text-too-long", ms: timing(started, 0),
    });
    const base = {
      task: taskKind,
      raw: originalText,
      text: rawText,
      fallback: false,
      reason: null,
      model: null,
      provider: null,
      ms: { transcribe: 0, polish: Date.now() - started, total: Date.now() - started },
    };
    // Skipping Prompt Beta's questions sends no answer at all, which is not an empty dictation.
    const betaSkip = strength === "promptbeta" && request.betaSkip === true && Boolean(request.betaSession);
    if (rawText.length === 0 && !betaSkip && !(strength === "promptbeta" && (request.betaSession || request.baseline))) {
      if (strength === "promptbeta") return { ...base, text: "", fallback: true, reason: "empty-transcript" };
      return await this.recordAndReturn(request, { ...base, fallback: true, reason: "empty-transcript" });
    }
    if (skipCleanup || (request.spokenSymbols && !/[\p{L}\p{Nd}]/u.test(rawText))) {
      return await this.recordAndReturn(request, base);
    }
    const policy = request.shortCleanup;
    const limit = policy?.maxUnits;
    const fullAbove = policy?.fullAbove;
    const tiered = Number.isInteger(fullAbove) && fullAbove > limit && fullAbove <= 400;
    const units = taskKind === "dictation" && !correction?.pending && Number.isInteger(limit) && limit >= 1 && limit <= 40
      ? shortDictationUnits(rawText) : Infinity;
    const semantic = taskKind === "dictation" && tiered && policy.semanticRouting === true;
    const mainRoute = normalizeRoute(request.llm);
    const briefRoute = !isAppleIntelligence(mainRoute) && tiered && policy.useSmallModel === true ? normalizeRoute(policy.route) : null;
    let tier;
    let independent = false;
    if (semantic) {
      tier = deterministicCleanupTier(rawText, {
        maxUnits: Number.isInteger(limit) ? limit : 25,
        fullAbove: Number.isInteger(fullAbove) ? Math.max(fullAbove, 120) : 120,
        pendingCorrection: Boolean(correction?.pending),
      });
      // Route A: for cloud primary models without a configured small model, promote brief -> full
      // so 26-120 unit multi-point dictations use the unified adaptive prompt instead of brief-cleanup.md.
      if (tier === "brief" && !briefRoute && !isAppleIntelligence(mainRoute)) {
        tier = "full";
      }
    } else {
      tier = units <= limit ? "minimal" : tiered && units <= fullAbove ? "brief" : "full";
    }
    request._cleanupTier = tier;
    if (semantic && tier === "minimal" && !isAppleIntelligence(mainRoute)
        && canLocalTidyDirect(rawText, { units, maxUnits: Number.isInteger(limit) ? limit : 25, protectedTerms: request.protectedTerms })) {
      const tidied = tidy(rawText);
      return await this.recordAndReturn(request, {
        ...base, text: tidied.text, ms: timing(started, 0), localDirect: true, postprocess: tidied.applied,
      });
    }
    const short = tier === "minimal";
    const brief = tier === "brief";
    const lighter = short || brief;
    const useSmall = (short && !tiered) || (brief && policy.useSmallModel === true);
    const custom = useSmall ? (semantic ? briefRoute ?? mainRoute : normalizeRoute(policy.route)) : mainRoute;
    const sameModel = short && !tiered && custom?.model.toLowerCase() === mainRoute?.model.toLowerCase();
    if (lighter && (!custom || sameModel || (short && rawText.length > 512))) {
      return await this.recordAndReturn(request, base);
    }
    // Without a usable main route, insert the deterministically tidied transcript.
    if (!custom) {
      const tidyOnly = tidy(rawText);
      return await this.recordAndReturn(request, { ...base, text: tidyOnly.text, fallback: true, reason: "no-api-key", postprocess: tidyOnly.applied });
    }
    if (lighter || taskKind !== "dictation") {
      delete custom.reasoningEffort;
      if (custom.thinkingMode === "enabled") custom.thinkingMode = "disabled";
    }
    base.provider = routeLabel(custom);
    base.model = custom.model;
    this.lastRoute = { provider: base.provider, model: base.model };

    const routes = modelRoutes(custom, lighter || isAppleIntelligence(custom) ? [] : request.llmBackups);
    const deferred = !lighter && !isAppleIntelligence(custom) && request.hasConfiguredBackups === true;
    const ctx = this.taskContext({ request, base, route: custom, routes, deferred, started, rawText });
    if (short) {
      const cleanupOverride = tiered && this.stateDir ? await readSavedPrompt(this.stateDir, "minimal-cleanup.md", this.logger) : "";
      return await runShortDictation(ctx, { minimal: tiered, cleanupOverride });
    }
    if (brief) {
      const cleanupOverride = this.stateDir ? await readSavedPrompt(this.stateDir, "brief-cleanup.md", this.logger) : "";
      return await runDictation(ctx, { cleanupOverride, brief: true });
    }
    // 翻译模式 has its own hotkey and prompt: one call cleans up and translates.
    const translateTo = Object.hasOwn(TRANSLATE_LANGUAGES, request.translateTo ?? "") ? request.translateTo : null;
    if (translateTo) return await runTranslation(ctx, translateTo);
    if (strength === "promptbeta") return await this.assistant.run(ctx, betaSkip);
    const cleanupOverride = this.stateDir ? await readSavedPrompt(this.stateDir, "asr-engineering.md", this.logger) : "";
    return await runDictation(ctx, { cleanupOverride, pendingCorrection: correction?.pending, semanticFull: semantic, independent });
  }

  async classifyCleanup(rawText) {
    return deterministicCleanupTier(rawText);
  }

  /**
   * What a task module receives: the request, the route, and the service's hooks for model
   * calls, redaction, progress and finishing (see tasks/dictation.js).
   */
  taskContext({ request, base, route, routes = [route], deferred = false, started, rawText }) {
    let successfulRoute = route;
    const invoke = modelCompletion({ routes, hasDeferredBackups: deferred, rawText, task: request.task,
      complete: (options) => this.complete(options),
      onSuccess: (used, switched) => {
        successfulRoute = used;
        base.provider = routeLabel(used);
        base.model = used.model;
        if (switched) base.switchedProvider = true;
        this.lastRoute = { provider: base.provider, model: base.model };
      },
    });
    return {
      request, base, route, started, rawText,
      config: this.config,
      logger: this.logger,
      stats: this.stats,
      complete: invoke,
      repairComplete: (options) => this.complete({ ...options, route: successfulRoute }),
      reviewComplete: (options) => this.complete({
        ...options,
        route: {
          ...successfulRoute,
          reasoningEffort: undefined,
          thinkingMode: successfulRoute.thinkingMode === "enabled" ? "disabled" : successfulRoute.thinkingMode,
        },
      }),
      redact: (text) => {
        let output = this.redactDetail(text);
        for (const item of routes) if (item.apiKey) output = output.split(item.apiKey).join("[redacted-key]");
        return output;
      },
      progress: (stage) => this.setProgress(request.requestId, { stage, completed: 0, total: 1 }),
      done: (result) => this.recordAndReturn(request, result),
      fail: (result) => this.recordFallback(request, result),
    };
  }

  /** One model call; every call is counted for /health. */
  complete(options) {
    this.stats.modelCalls += 1;
    return completeOpenAI({ ...options,
      ...(this.fetchImpl ? { fetchImpl: this.fetchImpl } : {}) });
  }

  /** Prompt mode's sessions, for the tests and diagnostics. */
  get betaSessions() {
    return this.assistant.map;
  }

  /** Drop expired prompt-mode sessions. */
  pruneBetaSessions(now = Date.now()) {
    this.assistant.prune(now);
  }

  /** Forget a prompt-mode session the user cancelled. */
  cancelBeta(sessionId) {
    return this.assistant.cancel(sessionId);
  }

  /**
   * Remember a fallback from an attempt that reached the model, then record and
   * return it like any other result.
   * @param {object} request - the original request.
   * @param {object} result - the fallback result about to be returned.
   * @returns {Promise<object>} the same result.
   */
  async recordFallback(request, result) {
    this.stats.modelFallbacks += 1;
    this.recentFailures.unshift({
      ts: Date.now(),
      reason: result.reason,
      detail: result.detail ?? null,
      app: request.appHint ?? null,
      strength: request.strength ?? this.strength,
      ms: result.ms.polish,
    });
    this.recentFailures.length = Math.min(this.recentFailures.length, MAX_RECENT_FAILURES);
    return await this.recordAndReturn(request, result);
  }

  /** Failure text can quote provider responses; keep it to the history's privacy rules. */
  redactDetail(detail) {
    return this.config.redactSecrets === false ? detail : redactSecrets(detail);
  }

  /** Finish one polish attempt: every exit path of polish() goes through here. */
  async recordAndReturn(request, result) {
    const symbols = request.spokenSymbols;
    if (symbols && !result.qualityReview && !keepsSpokenSymbols(result.text, symbols.required)) {
      // Explicit formatting survives a model that rewrites or drops it.
      result.text = symbols.text;
      result.fallback = true;
      result.reason ??= "spoken-symbols";
      delete result.corrections;
      delete result.intention;
    }
    // The written variant (繁體) is the last step, so the history and the inserted text agree.
    // It is for Chinese only: a translation into another language is never converted.
    const target = Object.hasOwn(TRANSLATE_LANGUAGES, request.translateTo ?? "") ? request.translateTo : null;
    // A failed translation returns source text. Unknown languages never opt in by their script.
    const outputLanguage = target ? (result.fallback ? "auto" : target) : (request.language ?? this.config.language ?? "auto");
    if (request.variants) {
      const variants = parseVariants(request.variants);
      result.text = await applyVariants(result.text, variants, outputLanguage);
      if (result.translationProgress) {
        result.translationProgress.text = await applyVariants(result.translationProgress.text, variants, target);
      }
      // The user chooses the actual final draft, including the configured
      // Chinese writing variant, rather than a version transformed later.
      if (result.qualityReview) {
        result.qualityReview.candidate = await applyVariants(result.qualityReview.candidate, variants, outputLanguage);
        if (Array.isArray(result.qualityReview.issues)) {
          for (const issue of result.qualityReview.issues) {
            const converted = await applyVariants(issue.candidate, variants, outputLanguage);
            issue.candidate = converted && result.qualityReview.candidate.includes(converted) ? converted : "";
          }
        }
      }
    }
    if (!result.fallback && !result.beta?.sessionId && !result.qualityReview && !result.translated && result.text) {
      const effortHint = recommendEffortHint(result.text, {
        appHint: request.appHint,
        windowTitle: request.targetWindowTitle ?? request.fieldContext?.windowTitle,
        tier: request._cleanupTier ?? "full",
        modelEffort: result.effort,
      });
      if (effortHint) result.effortHint = effortHint;
    }
    result.suggestions = [];
    return result;
  }

  /**
   * Transcribe recorded audio and clean up the transcript.
   * @param {object} request - WAV bytes plus per-request options.
   * @returns {Promise<object>} the result, including the raw transcript.
   */
  async transcribeAndPolish(request) {
    if (this.pending >= MAX_PENDING) {
      if (this.queue >= MAX_QUEUE) throw new BackpressureError();
      this.queue += 1;
      try {
        await this.waitForSlot(request.signal);
      } finally {
        this.queue -= 1;
      }
    }
    this.pending += 1;
    const started = Date.now();
    try {
      const audio = request.audio;
      if (Buffer.isBuffer(audio) && audio.length > this.config.maxAudioBytes) {
        const error = new Error(`audio is ${audio.length} bytes, over the ${this.config.maxAudioBytes} limit`);
        error.code = "audio-too-large";
        throw error;
      }
      validateWav(audio, this.config.maxDurationSeconds);
      const language = request.language ?? this.config.language ?? "auto";
      if (!LANGUAGES.includes(language)) {
        const error = new Error("unsupported recognition language");
        error.code = "invalid-language";
        throw error;
      }
      this.setProgress(request.requestId,{stage:"recognizing",completed:0,total:0});
      const spoken = await this.transcribe(audio, language, request.signal, request.speechModelId);
      const reviewReason = spoken.noiseSuspected && spoken.text.trim() ? 'suspected-noise'
        : hasRepetitionLoop(spoken.text) ? 'recognition-repetition' : null;
      if (reviewReason) {
        // Older clients may insert `raw` when `text` is empty. Keep both empty
        // so only a client that supports explicit review can use the candidate.
        const result = { requestId: request.requestId, task: request.task, text: '', raw: '',
          fallback: true, fallbackReason: reviewReason, noiseSuspected: true,
          noiseCandidate: spoken.text, suggestions: [],
          ms: { transcribe: Math.round(spoken.ms), polish: 0, total: Date.now() - started } };
        this.setProgress(request.requestId,{stage:"complete",completed:1,total:1});
        this.stats.dictations += 1;
        this.stats.fallback += 1;
        this.stats.lastMs = result.ms.total;
        return result;
      }
      if (request.recognitionOnly) {
        const total = Date.now() - started;
        this.setProgress(request.requestId, { stage: "complete", completed: 1, total: 1 });
        this.stats.dictations += 1;
        this.stats.lastMs = total;
        return { task: "dictation", text: spoken.text, raw: spoken.text, recognitionLanguage: spoken.language,
          ms: { transcribe: Math.round(spoken.ms), polish: 0, total } };
      }
      if (request.translateTo && spoken.text) {
        const characters = [...new Intl.Segmenter(undefined, { granularity: 'grapheme' }).segment(spoken.text)].length;
        const words = [...new Intl.Segmenter(undefined, { granularity: 'word' }).segment(spoken.text)].filter(part => part.isWordLike).length;
        this.setProgress(request.requestId, { stage: 'translating', completed: 0, total: 1, sourceCharacters: characters, sourceWords: words });
      }
      const polished = await this.polish({
        task: request.task,
        skipCleanup: request.skipCleanup,
        shortCleanup: request.shortCleanup,
        targetWindowTitle: request.targetWindowTitle,
        protectedTerms: request.protectedTerms,
        requestId: request.requestId,
        rawText: spoken.text,
        language: spoken.language ?? language,
        appHint: request.appHint,
        strength: request.strength,
        fieldContext: request.fieldContext ?? null,
        llm: request.llm ?? null,
        llmBackups: request.llmBackups,
        hasConfiguredBackups: request.hasConfiguredBackups === true,
        signal: request.signal,
        betaSession: request.betaSession ?? null,
        retryInitial: request.retryInitial === true,
        baseline: request.baseline ?? null,
        translatePrompt: request.translatePrompt ?? "",
        translateTo: request.translateTo ?? null,
        variants: request.variants ?? null,
        profile: request.profile ?? "",
      });
      const result = {
        requestId: request.requestId,
        task: polished.task,
        text: polished.text,
        raw: polished.raw ?? spoken.text,
        fallback: polished.fallback,
        fallbackReason: polished.reason ?? undefined,
        suggestions: [],
        model: polished.model,
        provider: polished.provider,
        ...(polished.switchedProvider ? { switchedProvider: true } : {}),
        ...(polished.offerFailover ? { offerFailover: true } : {}),
        strength: request.strength ?? this.strength,
        ms: {
          transcribe: Math.round(spoken.ms),
          polish: polished.ms.polish,
          total: Date.now() - started,
        },
        ...(polished.corrections ? { corrections: polished.corrections } : {}),
        ...(polished.intention ? { intention: polished.intention } : {}),
        ...(polished.qualityReview ? { qualityReview: polished.qualityReview } : {}),
        ...(polished.beta ? { beta: polished.beta } : {}),
        ...(polished.translated ? { translated: polished.translated } : {}),
        ...(polished.effortHint ? { effortHint: polished.effortHint } : {}),
        ...(polished.localDirect ? { localDirect: true } : {}),
        ...(polished.translationProgress ? { translationProgress: polished.translationProgress } : {}),
        ...(spoken.language ? { recognitionLanguage: spoken.language } : {}),
      };
      this.setProgress(request.requestId,{stage:"complete",completed:1,total:1});
      this.stats.dictations += 1;
      if (result.fallback) this.stats.fallback += 1;
      else if (!result.beta?.sessionId) this.stats.polished += 1;
      this.stats.lastMs = result.ms.total;
      return result;
    } finally {
      this.pending -= 1;
    }
  }

  /**
   * Recognise the audio locally. When the model is not loaded yet this throws
   * speech-not-ready (and loading starts), so the app can say so honestly.
   */
  async transcribe(audio, language, signal, speechModelId) {
    const started = Date.now();
    const deadline = createDeadline(signal,300000);
    try {
      deadline.signal.throwIfAborted();
      const spoken = await this.recognizer.transcribe(audio, language, deadline.signal, speechModelId);
      deadline.signal.throwIfAborted();
      // Some recognizers cannot honor an older saved language hint. Use the
      // language actually sent to the recognizer, not the stale request, when
      // deciding whether language-specific output conversion is safe.
      const effectiveLanguage = spoken.language ?? language;
      return { text: String(spoken.text ?? "").trim(), language: effectiveLanguage !== "auto" ? effectiveLanguage : (spoken.detectedLanguage ?? "auto"),
        noiseSuspected: spoken.noiseSuspected === true, ms: Date.now() - started };
    } finally { deadline.dispose(); }
  }

  /**
   * Describe the user's work from what their history learned: the terms the model corrected and
   * what they asked for. The app calls this once when it starts and keeps the answer.
   * @param {object} request - the route and the history items.
   * @returns {Promise<{profile: string}>} at most PROFILE_LIMIT characters, possibly empty.
   */
  async buildProfile(request) {
    return buildProfile(request, (options) => this.complete(options), (text) => this.redactDetail(text));
  }

  /** Which of the current app's models suits a finished prompt (see tasks/model-recommend.js). */
  async recommendModel(request) {
    return this.recommender.recommend(request);
  }

  /** Wait for a free slot without polling. */
  async waitForSlot(signal) {
    const deadlineAt = Date.now() + 15000;
    while (this.pending >= MAX_PENDING) {
      if (signal?.aborted) throw signal.reason ?? new Error("aborted");
      if (Date.now() > deadlineAt) throw new BackpressureError();
      await new Promise((resolve) => setTimeout(resolve, 50));
    }
  }
}



/** Narrow an unknown throwable to a printable message. */
function message(error) {
  return error instanceof Error ? error.message : String(error);
}

