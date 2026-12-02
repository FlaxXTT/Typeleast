import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
/** Dictation cleanup: the maintainer's prompt, kept verbatim in cleanup.md. */
export const CLEANUP_PROMPT = readFileSync(new URL("./cleanup.md", import.meta.url), "utf8").trim();
const chineseEditing = readFileSync(new URL("./cleanup-zh.md", import.meta.url), "utf8").trim();
const chineseLayout = "排版要求：同一主题的并列要求逐项分行：如“免糖去冰杯盖盖紧”写成“• 免糖\\n• 去冰\\n• 盖紧杯盖”。多件事先分组编号，迟说的细节归回原组。动作与条件成句，叙述成段，格式听原话。";
export const CLEANUP_ZH_PROMPT = chineseEditing + '\n只输出 JSON {"text":"..."}，换行写作 \\n。\n' + chineseLayout;
export const CLEANUP_ZH_COMPACT_PROMPT = chineseEditing + "\n只输出正文。\n" + chineseLayout.replaceAll("\\n", "\n");
const SUPERSEDED_DEFAULTS = JSON.parse(readFileSync(new URL("./default-revisions.json", import.meta.url), "utf8"));
export const DICTATION_QUESTION_FIDELITY = "Keep each direct or rhetorical question as a question, with its original interrogative wording, polarity, condition, and emphasis. A question about whether to act must leave the decision open. Never rewrite it as a command, recommendation, agreed plan, or statement. Restore a missing question mark when the wording clearly asks a question. Keep statements of uncertainty as statements.";

export function resolveCleanupOverride(override = "") {
  const custom = override.trim();
  if (!custom || custom === CLEANUP_PROMPT) return "";
  const previous = SUPERSEDED_DEFAULTS["asr-engineering.md"];
  return previous?.includes(createHash("sha256").update(custom).digest("hex")) ? "" : custom;
}

/** Longest learned description of the user's work, in characters. */
export const PROFILE_LIMIT = 1000;

/** True when the utterance is primarily Chinese (excludes Japanese kana and English-dominant text with incidental Han chars). */
export function isChineseDominant(rawText) {
  const text = String(rawText ?? "");
  if (!text || /[\p{Script=Hiragana}\p{Script=Katakana}]/u.test(text)) return false;
  const hanCount = (text.match(/\p{Script=Han}/gu) ?? []).length;
  if (hanCount === 0) return false;
  const latinWords = (text.match(/[A-Za-z]+/gu) ?? []).length;
  if (hanCount < 3) return /^[\p{Script=Han}\p{P}\p{N}\p{S}\s]+$/u.test(text);
  return hanCount / (hanCount + latinWords) >= 0.15;
}

/** The prompt with the learned description appended at the end to preserve static prefix caching. */
export function cleanupSystemPrompt(profile = "", override = "", { rawText = "", compactOnDevice = false } = {}) {
  const custom = resolveCleanupOverride(override);
  const hanSpeech = isChineseDominant(rawText);
  const defaultBase = !hanSpeech ? CLEANUP_PROMPT : compactOnDevice ? CLEANUP_ZH_COMPACT_PROMPT : CLEANUP_ZH_PROMPT;
  const prompt = custom || defaultBase;
  const description = Array.from(String(profile ?? "").replace(/\s+/gu, " ").trim()).slice(0, PROFILE_LIMIT).join("");
  let system = prompt;
  if (custom && custom !== CLEANUP_ZH_PROMPT && custom !== CLEANUP_ZH_COMPACT_PROMPT) {
    system += '\n\nEdit quoted speech only. Merge restatements, retain distinct details, questions and uncertainty. Unless a format is specified, number distinct tasks and put parallel requirements on separate • lines. Output plain text in JSON {"text":"..."}.';
  }
  if (description) {
    system += "\n\nUser background (learned from earlier dictations): " + description;
  }
  return system;
}
