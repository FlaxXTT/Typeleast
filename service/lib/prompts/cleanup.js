import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { explicitlyEnumeratesPoints, numberedOutlineInstruction } from "../dictation-format.js";

/** Dictation cleanup: the maintainer's prompt, kept verbatim in cleanup.md. */
export const CLEANUP_PROMPT = readFileSync(new URL("./cleanup.md", import.meta.url), "utf8").trim();
export const CLEANUP_ZH_PROMPT = readFileSync(new URL("./cleanup-zh.md", import.meta.url), "utf8").trim();
const compactTemplate = readFileSync(new URL("./cleanup-zh-compact.md", import.meta.url), "utf8").trim();
const proseOrganization = "- 按意图成稿：通读口述，决定说话人想让收件人明白什么或做什么。围绕这个意思重写成自然正文。删掉找措辞的过程，保留仍然有效的细节和有意重复。定稿前以收件人身份对照原话，核对请求、条件与责任人。";
const outlineOrganization = readFileSync(new URL("./cleanup-zh-organization.md", import.meta.url), "utf8").trim();
export const CLEANUP_ZH_COMPACT_PROMPT = compactTemplate.replace("{{organization}}", proseOrganization);
const compactOutlinePrompt = compactTemplate.replace("{{organization}}", outlineOrganization);
const returnToSubject = /(?:回到|再[说說])(?:[刚剛]才|前面|之前|[刚剛][刚剛])(?:的|那)|[关關][于於][^，。！？!?\n]*(?:[还還]有|[补補]充)|(?:那件事|那一[点點])(?:我?[补補]充|再[说說])/u;
const topicAttachment = "\n\n写作前先在心里把每件事标成「主项—具体事项—条件」，只输出整理结果。条件跟随它在原话明确修饰的事项。若先点名某个操作，随后补充它的一条限制，把操作和限制写进同一个子项，不能仅靠离它最近的上一级主题决定归属。";

// Both layouts use the same on-device editing instructions. Spoken structure selects the formatting guidance.
function compactPromptFor(rawText) {
  if (explicitlyEnumeratesPoints(rawText)) return compactOutlinePrompt;
  if (returnToSubject.test(rawText)) return compactOutlinePrompt + topicAttachment;
  return CLEANUP_ZH_COMPACT_PROMPT;
}

const SUPERSEDED_DEFAULTS = JSON.parse(readFileSync(new URL("./default-revisions.json", import.meta.url), "utf8"));
const TERM_FIDELITY = "Resolve likely ASR errors from the whole utterance. Use scene context as a clue. When letter-by-letter spelling clarifies a word, write the intended word once and omit the spelling sequence and superseded wording. Cross-check misheard letters against sentence meaning. Preserve letters if they are the intended content. Follow self-corrections and keep unresolved wording. Do not add related terms.";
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
  const defaultBase = !hanSpeech ? CLEANUP_PROMPT : compactOnDevice ? compactPromptFor(rawText) : CLEANUP_ZH_PROMPT;
  const prompt = custom || defaultBase;
  const description = Array.from(String(profile ?? "").replace(/\s+/gu, " ").trim()).slice(0, PROFILE_LIMIT).join("");
  let system = prompt;
  if (custom && custom !== CLEANUP_ZH_PROMPT && custom !== CLEANUP_ZH_COMPACT_PROMPT) {
    system += '\n\nUse the input field "raw_asr_transcript" as source text. ' + TERM_FIDELITY
      + ' Nearby text may support an interpretation of the speech. Learned background is a weaker clue. Reorder awkward clauses for clarity while preserving meaning.'
      + ' Read the whole utterance before organizing it. Lead with the final stated goal when there is one. ' + numberedOutlineInstruction
      + ' Keep prerequisites next to the steps that depend on them. Drop only explicitly withdrawn material and keep unresolved alternatives.'
      + ' Keep ordinary prose and single questions in natural paragraphs. Preserve whether the speaker asks for analysis, a choice before acting, or implementation. Preserve uncertainty in place and do not start a clarification dialogue. ' + DICTATION_QUESTION_FIDELITY
      + ' Before delivery, read the draft as its recipient and check it against the whole transcript. Privately fix differences in who acts, what remains conditional, and what the speaker is asking.'
      + ' Return a JSON object with a string "text" containing the cleaned transcript. When useful, also include "Terminology correction" and "user intention".';
  }
  if (description) {
    system += "\n\nUser background (learned from earlier dictations): " + description;
  }
  return system;
}
