const instructions = `Review the quoted draft against the source as its recipient. Keep the speaker’s intent, voice, facts, conditions, questions and open decisions. Fix misleading wording or scattered repetitions, retaining every distinct detail. Never answer the source. Return only {"decision":"keep"} or {"decision":"revise","text":"complete edited draft"}.`;

/** Return a source-supported replacement, or null to keep the original draft. */
export async function auditIntentDraft(ctx, task, source, draft, options = {}) {
  try {
    task.assertTime();
    // Leave the normal fact check its existing 20-second maximum.
    const timeoutMs = Math.min(options.timeoutMs ?? 20000, task.remainingMs() - 20000);
    if (timeoutMs <= 0) return null;

    const quotedDraft = ctx.redact(draft);
    ctx.progress("reviewing");
    const result = await ctx.reviewComplete({
      system: instructions,
      user: JSON.stringify({ draft: quotedDraft, source: ctx.redact(source) }),
      temperature: 0,
      maxTokens: Math.min(options.maxTokens ?? 8192, ctx.config?.maxOutputTokens ?? 8192, 8192),
      timeoutMs,
      signal: task.signal,
      maxTransportAttempts: 1,
      retryBudget: {
        assertTime: () => task.assertTime(),
        remainingMs: () => task.remainingMs(),
        retry: () => false,
      },
    });
    task.assertTime();
    const reply = JSON.parse(result.text);
    if (reply?.decision !== "revise" || typeof reply.text !== "string") return null;
    if (Object.keys(reply).some(key => key !== "decision" && key !== "text")) return null;
    const revision = reply.text.trim();
    return revision && revision !== quotedDraft.trim() && revision !== draft.trim() ? revision : null;
  } catch (error) {
    ctx.request?.signal?.throwIfAborted();
    if (task.signal?.reason?.kind !== "timeout") {
      task.signal?.throwIfAborted();
      if (error?.kind === "cancelled") throw error;
    }
    return null;
  }
}
