/**
 * Catastrophic-fidelity guard for one-shot dictation cleanup.
 *
 * The cleanup prompt normally preserves the speaker's content. This guard is a
 * last line of defence for task mismatches: a draft copied verbatim from the
 * cursor context, a question replaced by an answer, or one whose wording is
 * almost entirely absent from what was said. It deliberately stays narrow so
 * ordinary editing, compression, self-corrections, number/term fixes and
 * layout changes are never rejected.
 *
 * @module typeleast-service/dictation-fidelity
 */

const CJK_RUN = /[\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff\u3040-\u30ff\uac00-\ud7af]+/gu;
const LATIN_TOKEN = /[a-z0-9]+(?:[._'’/-][a-z0-9]+)*/gu;
const COMPACT = /[\p{L}\p{N}]+/gu;

/** English function words carry no topical overlap, so they are not evidence. */
const STOP_WORDS = new Set([
  "the", "a", "an", "and", "or", "but", "if", "then", "so", "to", "of", "in", "on", "at",
  "for", "with", "is", "are", "was", "were", "be", "been", "it", "this", "that", "i", "you",
  "we", "they", "he", "she", "my", "your", "our", "their", "as", "by", "from", "not", "no",
]);

/** Meaningful characters after dropping punctuation, spaces and symbols. */
export function contentLength(text) {
  return (String(text ?? "").match(/[\p{L}\p{N}]/gu) ?? []).length;
}

/**
 * Comparison units: CJK bigrams plus lowercase latin words and numbers.
 * Bigrams expose the Chinese wording that survives editing; latin tokens do
 * the same where words already have boundaries.
 * @param {string} text - transcript or candidate.
 * @returns {Set<string>} the unit set.
 */
export function contentUnits(text) {
  const source = String(text ?? "").normalize("NFKC").toLowerCase();
  const units = new Set();
  for (const run of source.match(CJK_RUN) ?? []) {
    const chars = Array.from(run);
    if (chars.length === 1) units.add(chars[0]);
    for (let i = 0; i + 1 < chars.length; i += 1) units.add(chars[i] + chars[i + 1]);
  }
  for (const token of source.match(LATIN_TOKEN) ?? []) {
    if (token.length === 1 && !/\d/u.test(token)) continue;
    if (!STOP_WORDS.has(token)) units.add(token);
  }
  return units;
}

function compact(text) {
  return (String(text ?? "").normalize("NFKC").toLowerCase().match(COMPACT) ?? []).join("");
}

function retainedShare(rawUnits, outputUnits) {
  if (outputUnits.size === 0) return 1;
  let shared = 0;
  for (const unit of outputUnits) if (rawUnits.has(unit)) shared += 1;
  return shared / outputUnits.size;
}

function lastSentence(text) {
  const parts = String(text ?? "").trim().match(/[^。！？!?\n]+[。！？!?…]*/gu)?.map((part) => part.trim()).filter(Boolean) ?? [];
  return parts.at(-1) ?? String(text ?? "").trim();
}

/** Whether a sentence carries interrogative form, including punctuation-free ASR output. */
export function isQuestionSentence(sentence) {
  const source = String(sentence ?? "").trim();
  if (!source) return false;
  if (/[?？]/u.test(source)) return true;
  const bare = source
    .replace(/[”’」』"')）\]]+$/u, "")
    .replace(/[。.!！…\s]+$/u, "")
    .trim();
  if (/(?:吗|嗎|么|麼|呢|吧|对吧|對吧|是吧|好吗|好嗎|行吗|行嗎|可以吗|可以嗎|对不对|對不對|是不是|有没有|有沒有|要不要|能不能|可不可以|会不会|會不會)$/u.test(bare)) return true;
  if (/(?:是不是|有没有|有沒有|要不要|能不能|可不可以|会不会|會不會|对不对|對不對|是否)/u.test(bare)) return true;
  if (/^(?:那|那么|那如果|所以|但是|可是|不过|请问|我想问|我想知道|你知道)?[，,、\s]*(?:为什么|為何|为何|怎么|怎麼|怎样|怎樣|怎么样|怎麼樣|如何|什么|什麼|哪|谁|誰)/u.test(bare)) return true;
  if (/^(?:那|那么|那如果|所以|但是|可是|不过|请问|我想问|我想知道|你知道)?[，,、\s]*(?:why|how|what|when|where|who|which)\b/iu.test(bare)) return true;
  if (/^(?:is|are|was|were|do|does|did|can|could|would|should|will|have|has|am)\b/iu.test(bare)) return true;
  return false;
}

/**
 * Detect a draft that cannot be a faithful cleanup of the transcript.
 *
 * Returns null for every ordinary case. A hit means the caller should keep the
 * tidied transcript instead of inserting the model's draft.
 *
 * @param {object} input - the source sent to the model, the final candidate and optional cursor context.
 * @returns {{reason: "context-copied"|"question-answered"|"unrelated-output", retained: number, rawLength: number, outputLength: number}|null}
 */
export function dictationFidelityIssue({ rawText, output, fieldContext } = {}) {
  const raw = String(rawText ?? "");
  const candidate = String(output ?? "");
  const rawLength = contentLength(raw);
  const outputLength = contentLength(candidate);
  if (rawLength === 0 || outputLength === 0) return null;

  const rawUnits = contentUnits(raw);
  const outputUnits = contentUnits(candidate);
  if (outputUnits.size === 0) return null;
  const retained = retainedShare(rawUnits, outputUnits);

  // A complete sentence lifted verbatim from the context, absent from the transcript,
  // and not anchored in the transcript's own wording is context leakage.
  if (fieldContext !== null && typeof fieldContext === "object" && outputLength >= 6) {
    const contextText = ["before", "selected", "after"]
      .map((key) => (typeof fieldContext[key] === "string" ? fieldContext[key] : ""))
      .join("\n");
    const candidateKey = compact(candidate);
    if (candidateKey.length >= 6 && compact(contextText).includes(candidateKey)
        && !compact(raw).includes(candidateKey) && retained < 0.5) {
      return { reason: "context-copied", retained, rawLength, outputLength };
    }
  }

  // A dictated question must stay a question. If the transcript's last sentence
  // is interrogative, an output that answers it (drops every question cue) or
  // expands it into a long explanation is a task mismatch, not cleanup.
  if (isQuestionSentence(lastSentence(raw))) {
    const outputIsQuestion = /[?？]/u.test(candidate) || isQuestionSentence(lastSentence(candidate));
    if (!outputIsQuestion) return { reason: "question-answered", retained, rawLength, outputLength };
    if (outputLength > rawLength * 2.5 && outputLength - rawLength > 60) {
      return { reason: "question-answered", retained, rawLength, outputLength };
    }
  }

  // A substantial draft that shares almost none of the speaker's wording with
  // a substantial transcript did not come from that transcript.
  if (rawLength >= 16 && outputLength >= 8 && outputUnits.size >= 6 && retained <= 0.25) {
    return { reason: "unrelated-output", retained, rawLength, outputLength };
  }
  return null;
}
