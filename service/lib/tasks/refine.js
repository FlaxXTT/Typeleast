/**
 * Selection refinement: one fast, high-fidelity LLM pass sharpens wording and clarity
 * of user-selected text for in-place replacement. On failure, returns the original text
 * unchanged with fallback=true so selection is never lost.
 *
 * @module typeleast-service/tasks/refine
 */
import { CleanupTask, cleanupParameters } from "../cleanup-task.js";
import { failureReason } from "../llm.js";
import { parsePolishOutput } from "../parse-output.js";
import { refineSystemPrompt, refineUserMessage } from "../prompts/refine.js";
import { parseVariants, variantInstruction } from "../variants.js";
import { timing } from "./timing.js";

export async function runRefine(ctx) {
  const { request, base, started, rawText, config } = ctx;
  const task = new CleanupTask(request.signal);
  let attempts = 0;
  const fail = (reason, offerFailover = false) => ctx.fail({
    ...base,
    text: rawText,
    fallback: true,
    reason,
    ...(offerFailover ? { offerFailover: true } : {}),
    ms: timing(started, 0),
    attempts,
  });
  try {
    ctx.progress("polishing");
    const variants = parseVariants(request.variants);
    const system = refineSystemPrompt(rawText, request.refinePrompt) + variantInstruction(variants);
    const user = refineUserMessage(ctx.redact(rawText), {
      appHint: request.appHint,
      fieldContext: request.fieldContext,
    });
    const params = cleanupParameters(rawText, "prompt", config);
    const result = await ctx.complete({
      system,
      user,
      ...params,
      maxTokens: Math.max(params.maxTokens ?? 0, 4096),
      timeoutMs: Math.min(config.timeoutMs ?? 300000, 300000, Math.max(params.timeoutMs ?? 0, 90000)),
      temperature: 0.15,
      signal: task.signal,
      retryBudget: task,
    });
    attempts += result.attempts ?? 1;
    task.assertTime();
    const parsed = parsePolishOutput(result.text);
    const refined = parsed.ok ? parsed.text.trim() : "";
    if (!refined) return fail("empty-output");
    return ctx.done({
      ...base,
      text: refined,
      ms: timing(started, 0),
      attempts,
    });
  } catch (error) {
    const reason = request.signal?.aborted ? "cancelled" : task.deadline.timedOut() ? "model-timeout" : failureReason(error);
    return fail(reason, error?.offerFailover === true);
  } finally {
    task.dispose();
  }
}
