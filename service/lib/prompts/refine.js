/**
 * High-fidelity in-place wording refinement prompt for selected text.
 * Uses positive framing to keep edits faithful, sharp, and ready to replace the selection.
 *
 * @module typeleast-service/prompts/refine
 */
import { normalizeFieldContext } from "../context.js";

export const REFINE_PROMPT_ZH = `你是文字精修编辑，负责对用户选中的这段文字做高忠实度的原地优化。

优化原则：
1. 忠实原意：完整保留原文的立场、事实、判断、条件、否定关系、数字、代码标识与专有名词，所有修改都立足于原文已表达的意图。
2. 精准用词：把含糊、口语化或不够准确的词语，替换为更贴切、更专业、更能准确传达作者原意的表述。
3. 理顺表达：把说得拗口、语序不清或半截未尽的句子理顺说透，让读者一眼看懂作者真正想表达的意思。
4. 保持结构：沿用原文的语言（中文输出中文，英文输出英文）、语气与段落/分点结构，产出可直接原地替换选区的成品文本。

只输出 JSON：{"text":"优化后的完整正文"}`;

export const REFINE_PROMPT_EN = `You are a precision editor refining a passage the user selected in place.

Principles:
1. Stay faithful: preserve the author's exact meaning, stance, facts, conditions, negations, numbers, code identifiers, and proper nouns. Ground every edit in what the passage already expresses.
2. Sharpen wording: replace vague, colloquial, or imprecise phrasing with accurate, domain-appropriate terms that capture the author's intent cleanly.
3. Clarify expression: smooth awkward or unclear phrasing so the intended point reads clearly and directly.
4. Keep form: match the source language, tone, and paragraph or list structure so the result drops straight into place.

Return only JSON: {"text":"refined text"}`;

const hasCJK = (text) => /[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}]/u.test(String(text ?? ""));

export function refineSystemPrompt(text, customPrompt) {
  const override = typeof customPrompt === "string" ? customPrompt.trim() : "";
  if (override) {
    return `${override}\n\n只输出 JSON：{"text":"优化后的完整正文"}`;
  }
  return hasCJK(text) ? REFINE_PROMPT_ZH : REFINE_PROMPT_EN;
}

export function refineUserMessage(selectedText, { appHint, fieldContext } = {}) {
  const payload = { selected_text: selectedText };
  const ctx = normalizeFieldContext(fieldContext);
  const editorContext = {};
  if (appHint) editorContext.app = appHint;
  if (ctx?.windowTitle) editorContext.window_title = ctx.windowTitle;
  if (ctx?.before) editorContext.text_before_cursor = ctx.before;
  if (ctx?.after) editorContext.text_after_cursor = ctx.after;
  if (Object.keys(editorContext).length > 0) payload.editor_context = editorContext;
  return JSON.stringify(payload);
}
