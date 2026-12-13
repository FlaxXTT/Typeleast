import { isChineseDominant } from "./prompts/cleanup.js";

const instructionsZh = `先判断 source 的整段意图与各分句关系，再以收件人视角核查 draft。
按顺序输出 JSON 字段：
1. "aside"：摘出 source 中仅对整理器说明归属、分组、顺序或排版的旁白；没有填 ""（给收件人的指示和引号内指定原话不是旁白）。
2. "aside_still_in_draft"：布尔值，判断 draft 是否仍残留该旁白，或虽删旁白却把对应细节孤悬在无关项后（未紧邻所属对象/事项）。
3. "decision"：若 "aside_still_in_draft" 为 true，必须返回 "revise"；此外若 draft 误导核心请求、漏掉事实/否定/条件/例外/确定程度（倾向/已定/开放提问）/疑问/未决/刻意强调、残留改口旧值/改口过程（如“我改成…”）或同义重复句，也返回 "revise"；否则返回 "keep"。注意：对专有名词首次补充的括号官方英文名（如“奈飞（Netflix）”）、将口述数学/物理/化学/统计表达式直接写成 Unicode 数学特殊字符（如 Δt、E = mc²、x₁² + x₂²、α ≤ β、CO₂）或在原话明确要求时写成 LaTeX，以及将口述中文数字规范为阿拉伯数字（如 1、2、3）均属于合规格式转换，不得视为添意而删改，也不要擅自把 Unicode 数学符号改回文字或 $...$ 源码。
4. 仅当 "decision" 为 "revise" 时输出 "text"：完整修改稿（已把迟说细节紧邻归入所属对象或事项旁，必要时拆句或分段，并彻底删净旁白；保留合规的专有名词官方英文标注与公式渲染；保持口吻和人称；不代答、不添意；换行写作 \\n）。`;

const instructionsEn = `Infer the source’s purpose and how each clause supports its sentence, then review the draft as its recipient.
Return JSON with keys in this exact order:
1. "aside": quote ONLY speaker-to-editor remarks about composing this draft (placement, grouping, order, or format), or "" if none. Any request addressed to the recipient or telling the recipient what to do with their own work/document/reply, and any quoted literal wording, is content—NEVER an aside (leave "aside" as "").
2. "aside_unresolved": boolean — true ONLY if "aside" is non-empty AND the draft either still contains words from "aside" or leaves its detail detached from its target.
3. "decision": "revise" if "aside_unresolved" is true, OR if the draft misstates the request, drops facts/negation/conditions/exceptions/certainty level (leaning vs decided vs open question)/questions/deliberate emphasis, keeps retracted self-corrections or self-correction narration, or leaves synonymous/repeated sentences; otherwise "keep". Official parenthetical English names on first mention of localized proper nouns, direct Unicode math/science symbols (such as Δt, E = mc², α ≤ β, CO₂) for spoken expressions (or LaTeX when explicitly requested), and Arabic numeral normalization are valid formatting—never flag, remove, or convert Unicode math back into raw $...$ LaTeX.
4. Include "text" only when "decision" is "revise": the complete edited draft with the detail placed directly beside its target (splitting a sentence or paragraph if needed) and the aside completely removed, preserving valid proper-noun English annotations and formula renderings, keeping voice and person, never answering or inventing (line breaks as \\n).`;

export async function auditIntentDraft(ctx, task, source, draft, options = {}) {
  try {
    task.assertTime();
    // Skip optional editing when the request is close to its deadline.
    const timeoutMs = Math.min(options.timeoutMs ?? 20000, task.remainingMs() - 20000);
    if (timeoutMs <= 0) return null;

    const quotedDraft = ctx.redact(draft);
    ctx.progress("reviewing");
    const result = await ctx.reviewComplete({
      system: isChineseDominant(source) ? instructionsZh : instructionsEn,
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
    const revision = reply.text.trim();
    if (!revision || revision === quotedDraft.trim() || revision === draft.trim()) return null;
    return revision;
  } catch (error) {
    ctx.request?.signal?.throwIfAborted();
    if (task.signal?.reason?.kind !== "timeout") {
      task.signal?.throwIfAborted();
      if (error?.kind === "cancelled") throw error;
    }
    return null;
  }
}
