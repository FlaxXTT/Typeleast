import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
/** Dictation cleanup: the maintainer's prompt, kept verbatim in cleanup.md. */
export const CLEANUP_PROMPT = readFileSync(new URL("./cleanup.md", import.meta.url), "utf8").trim();
const chineseEditing = readFileSync(new URL("./cleanup-zh.md", import.meta.url), "utf8").trim();
const chineseLayout = "按信息密度分段，段间空一行；同主旨连写，换主题或实质转折另起段。并列主项或多项独立要求（哪怕短句）用 1.、2.、3. 分条列出，密集小项少用 •；单一事项或短偏好合写一句。迟说细节移到所属项紧邻处（必要时拆句）再删归类旁白。格式听原话。";
export const CLEANUP_ZH_PROMPT = chineseEditing + "\n" + chineseLayout + '\n只输出 JSON {"text":"..."}，换行写作 \\n。';
export const CLEANUP_ZH_COMPACT_PROMPT = chineseEditing + "\n" + chineseLayout.replaceAll("\\n", "\n") + "\n只输出正文。";
const SUPERSEDED_DEFAULTS = JSON.parse(readFileSync(new URL("./default-revisions.json", import.meta.url), "utf8"));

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
    system += '\n\nEdit quoted speech only. Apply editorial directions silently; retain instructions to the recipient and literal wording requests as intended. Merge restatements, retain distinct details, questions and uncertainty. Unless a format is specified, number distinct tasks and parallel requirements. Keep one idea per paragraph, with a blank line at a shift or contrast. Keep related details together. Output plain text in JSON {"text":"..."}.';
  }
  if (description) {
    system += "\n\nUser background (learned from earlier dictations): " + description;
  }
  return system;
}
