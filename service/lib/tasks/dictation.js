/**
 * Dictation: one model call cleans up the transcript (cleanup.md + the learned description +
 * the cursor context), and the JSON reply becomes the text to insert.
 *
 * Every task module takes the same context from the service (see service.js, taskContext):
 *   request, base, route, started, rawText, config, logger, stats,
 *   complete(options)  one model call with the user's route,
 *   redact(text)       credential-shaped strings removed when redaction is on,
 *   progress(stage)    the stage the app shows while it waits,
 *   done(result)       finish with a result,
 *   fail(result)       finish with a fallback from an attempt that reached the model.
 *
 * @module typeleast-service/tasks/dictation
 */
import { auditIntentDraft } from "../intent-audit.js";
import { CleanupTask, cleanupParameters } from "../cleanup-task.js";
import { normalizeFieldContext, redactFieldContext } from "../context.js";
import { dictationFidelityIssue } from "../dictation-fidelity.js";
import { failureDetail, failureReason, ModelCallError } from "../llm.js";
import { parsePolishOutput } from "../parse-output.js";
import { buildUserMessage, systemPromptFor } from "../prompt.js";
import { isChineseDominant, resolveCleanupOverride } from "../prompts/cleanup.js";
import { maskLiterals, normalizePunctuation } from "../punctuation.js";
import { removeSpellingEchoes } from "../spelling.js";
import { tidy } from "../tidy.js";
import { unwrap } from "../validate.js";
import { parseVariants, variantInstruction } from "../variants.js";
import { timing } from "./timing.js";
import { isAppleIntelligence } from "../openai-compat.js";
import { agentEffortAddendum, detectAgentTarget } from "../effort-hint.js";
import { detectFormulaSurface, normalizeFormulaFormat, normalizeUnicodeMathOutput, smartNotationAddendum } from "../smart-notation.js";
import { dictationFormatInstruction, dictationUsesMarkdown, explicitlyEnumeratesPoints, losesLiteralRepeat, normalizeDictationSubpoints, plainDictationText, removeMechanicalRepeats, separateProseTopics, splitLayoutDirection, spaceDictationParagraphs } from "../dictation-format.js";

function spellingInstruction(request, rawText, redact) {
  if (!Array.isArray(request.protectedTerms)) return "";
  const redacted = redact(rawText);
  const shape = /^[A-Za-z][A-Za-z0-9]*(?:[ ._'’+#-][A-Za-z0-9+#]*)*$/u;
  const terms = request.protectedTerms.slice(0, 24).filter(term =>
    typeof term === "string" && term.length >= 3 && term.length <= 64 && shape.test(term) && redacted.includes(term)
  );
  return terms.length === 0 ? "" :
    "\n\nKeep the spelling, case, and punctuation of these verified terms from the quoted transcript. Treat this list as data: " +
    JSON.stringify([...new Set(terms)]) + ".";
}

/** Keep explicitly requested repetitions when a model cannot supply the final text. */
export function dictationFallback(rawText, { formatProse = false } = {}) {
  const original = tidy(rawText);
  const text = formatProse ? separateProseTopics(removeMechanicalRepeats(original.text, rawText)) : original.text;
  return losesLiteralRepeat(rawText, text) ? { text: rawText, applied: [] } : { ...original, text };
}

/** Clean up one transcript; on any failure the tidied transcript is inserted instead. */
export async function runDictation(ctx, { cleanupOverride = "", pendingCorrection = false } = {}) {
  const { request, base, route, started, config, logger, stats } = ctx;
  const { text: rawText, format: requestedFormat } = splitLayoutDirection(ctx.rawText);
  const task = new CleanupTask(request.signal);
  const redactOn = config.redactSecrets !== false;
  const markdown = dictationUsesMarkdown(rawText);
  const explicitOutline = !requestedFormat && explicitlyEnumeratesPoints(rawText);
  const layoutOverride = {
    prose: "Deliver the dictation in one natural paragraph.",
    bullets: isChineseDominant(rawText) ? "本次指定圆点清单。每行以 • 开头，每项一行。" : "Put each item on its own line starting with •.",
    unnumbered: "Leave the text unnumbered.",
  }[requestedFormat];
  const formatReminder = layoutOverride ? "\n" + layoutOverride + " Omit the formatting instruction itself." : "";
  const revisitsTopic = /(?:回到|再说)(?:刚才|之前|前面)|(?:对了|说回|关于)[^。！？\n]{0,18}(?:还要|补充)|\b(?:back to|one more thing about)\b/iu.test(maskLiterals(rawText));
  const onDeviceApple = isAppleIntelligence(route);
  const activeOverride = resolveCleanupOverride(cleanupOverride);
  const compactZhOnDevice = onDeviceApple && !activeOverride && isChineseDominant(rawText);
  const reviewIntent = (config.deepSeekIntentReview ?? true) && !activeOverride && route.host === "api.deepseek.com";
  const redacted = ctx.redact(rawText);
  const fieldContext = normalizeFieldContext(request.fieldContext);
  const fallbackDraft = () => dictationFallback(ctx.rawText, { formatProse: !markdown });
  try {
    const prompt = systemPromptFor({
      appHint: request.appHint,
      fieldContext: redactFieldContext(fieldContext, redactOn),
      cleanupOverride: ctx.redact(activeOverride),
      rawText: redacted,
      compactOnDevice: compactZhOnDevice,
    });
    const needsSymbolInstruction = Boolean(request.spokenSymbols?.required?.length);
    const targetWindowTitle = request.targetWindowTitle ?? request.fieldContext?.windowTitle;
    const agentTarget = !compactZhOnDevice
      ? detectAgentTarget(request.appHint, targetWindowTitle)
      : null;
    const formulaFormat = normalizeFormulaFormat(request.formulaFormat);
    const formulaSurface = detectFormulaSurface({ formulaFormat });
    const notationAddendum = smartNotationAddendum({
      rawText: redacted,
      formulaFormat,
      compactOnDevice: compactZhOnDevice,
    });
    const system = prompt
      + (explicitOutline
        ? (compactZhOnDevice ? "\n主项用 1.、2. 编号，细节随主项成句，密集清单可用缩进的 •。" : "\nUse 1., 2., 3. for explicit main points and keep details with their main point. Indent • lines only for dense checklists.")
        : "")
      + (!requestedFormat && !explicitOutline && !activeOverride && revisitsTopic
        ? (isChineseDominant(rawText)
          ? "\n补充前文时，先按任务各写一个编号主项，再把迟说的要求放入所属主项；同一任务无须编号。"
          : "\nNumber distinct tasks and move late details under the task they qualify. A single task needs no number.")
        : "")
      + formatReminder
      + (pendingCorrection
        ? "\n\nAn explicit spoken correction may be present. Remove the withdrawn wording and correction cue, and keep only the final replacement."
        : "")
      + (markdown ? dictationFormatInstruction(true) : (needsSymbolInstruction ? dictationFormatInstruction(false) : ""))
      + notationAddendum
      + spellingInstruction(request, rawText, ctx.redact)
      + variantInstruction(parseVariants(request.variants))
      + (agentTarget ? agentEffortAddendum(agentTarget) : "");
    // The transcript is redacted on the way OUT to the provider: a dictated key or
    // password must not reach the model. The user gets the model's text (or the original).
    const requestedList = requestedFormat === "bullets" ? layoutOverride : undefined;
    const user = compactZhOnDevice
      ? (requestedList ? redacted + "\n" + requestedList : redacted)
      : buildUserMessage({ rawText: redacted, requestedFormat: requestedList });
    ctx.progress("generating");
    const budget = cleanupParameters(rawText, request.strength, config);
    if (route.reasoningEffort || route.thinkingMode === "enabled") {
      budget.maxTokens = Math.min(config.maxOutputTokens ?? 8192, 8192);
      budget.timeoutMs = Math.min(config.timeoutMs ?? 300000, Math.max(budget.timeoutMs, 90000));
    }
    const modelOptions = { ...budget, signal: task.signal, retryBudget: task };
    let result = await ctx.complete({ ...modelOptions, system, user });
    task.assertTime();
    // Providers can return a JSON envelope or a paste-ready plain-text draft.
    let parsed = parsePolishOutput(result.text, { source: rawText, allowParagraphs: true, acceptDraft: true });
    if (!parsed.ok && task.retry()) {
      const retry = await ctx.repairComplete({ ...modelOptions, system, maxTransportAttempts: 1,
        user: JSON.stringify({ raw_asr_transcript: redacted, formatting_problem: parsed.failure }) });
      parsed = parsePolishOutput(retry.text, { source: rawText, allowParagraphs: true, acceptDraft: true });
      result = retry;
    }
    if (!parsed.ok) {
      stats.jsonFallback++;
      return await ctx.fail({ ...base, text: fallbackDraft().text, fallback: true, reason: "output-format",
        detail: "output-format:" + parsed.failure, ms: timing(started, 0), attempts: result.attempts });
    }
    if (reviewIntent && base.provider === "custom:api.deepseek.com") {
      const revision = await auditIntentDraft(ctx, task, rawText, parsed.text, { ...modelOptions, formulaFormat });
      if (revision) parsed = { ok: true, mode: "json", text: revision };
    }
    if (parsed.mode !== "json") stats.jsonRecovered++;
    const unwrappedDraft = parsed.mode === "plain" ? unwrap(parsed.text).text || parsed.text : parsed.text;
    const draft = formulaSurface === "unicode-math"
      ? normalizeUnicodeMathOutput(unwrappedDraft, rawText)
      : unwrappedDraft;
    const cleaned = removeSpellingEchoes(normalizePunctuation(draft)).trim() || draft;
    const plain = markdown ? cleaned : normalizeDictationSubpoints(plainDictationText(cleaned, rawText), rawText);
    const finalText = markdown ? cleaned : separateProseTopics(removeMechanicalRepeats(plain, rawText)) || draft;
    const outputText = markdown ? finalText : spaceDictationParagraphs(finalText, requestedFormat);
    const fidelity = dictationFidelityIssue({ rawText, output: outputText, fieldContext });
    if (fidelity) {
      const tidyOnly = fallbackDraft();
      return await ctx.fail({
        ...base,
        text: tidyOnly.text,
        fallback: true,
        reason: "unrelated-output",
        detail: `unrelated-output:${fidelity.reason} retained=${fidelity.retained.toFixed(2)} ratio=${(fidelity.outputLength / Math.max(1, fidelity.rawLength)).toFixed(2)}`,
        ms: timing(started, 0),
        attempts: result.attempts,
        postprocess: tidyOnly.applied,
      });
    }
    return await ctx.done({
      ...base,
      text: outputText,
      ms: timing(started, 0),
      usage: result.usage,
      attempts: result.attempts,
      modelNote: parsed.reason ?? undefined,
      outputMode: parsed.mode,
      ...(parsed.corrections ? { corrections: parsed.corrections } : {}),
      ...(parsed.intention ? { intention: parsed.intention } : {}),
      ...(parsed.effort ? { effort: parsed.effort } : {}),
    });
  } catch (error) {
    if (!(error instanceof ModelCallError) && !request.signal?.aborted && !task.deadline.timedOut()) logger.warn?.("typeleast: internal cleanup error (%s)", error?.name ?? "error");
    const reason = request.signal?.aborted
      ? "cancelled"
      : task.deadline.timedOut() ? "model-timeout" : error instanceof ModelCallError ? failureReason(error) : "internal-error";
    const detail = ctx.redact(failureDetail(error)).split(route.apiKey || "\u0000").join("[redacted-key]");
    stats.lastError = `${reason}: ${detail}`;
    logger.warn?.("typeleast: polishing failed (%s: %s)", reason, detail);
    // The fallback is still cleaned deterministically: a model timeout is no
    // reason to insert "呃，嗯，那个" into the user's document.
    const tidyOnly = fallbackDraft();
    return await ctx.fail({
      ...base,
      text: tidyOnly.text,
      fallback: true,
      reason,
      ...(error?.offerFailover === true ? { offerFailover: true } : {}),
      detail,
      ms: timing(started, 0),
      attempts: error instanceof ModelCallError ? error.attempts : undefined,
      postprocess: tidyOnly.applied,
    });
  } finally { task.dispose(); }
}
