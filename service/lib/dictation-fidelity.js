/**
 * Catastrophic-fidelity guard for one-shot dictation cleanup.
 *
 * The cleanup prompt normally preserves the speaker's content. This guard is a
 * last line of defence for answers that plainly did not come from the
 * transcript: a draft copied verbatim from the cursor context, or one whose
 * wording is almost entirely absent from what was said. It deliberately stays
 * narrow so ordinary editing, compression, self-corrections, number/term fixes
 * and layout changes are never rejected.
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

/**
 * Detect a draft that cannot be a faithful cleanup of the transcript.
 *
 * Returns null for every ordinary case. A hit means the caller should keep the
 * tidied transcript instead of inserting the model's draft.
 *
 * @param {object} input - the source sent to the model, the final candidate and optional cursor context.
 * @returns {{reason: "context-copied"|"unrelated-output", retained: number, rawLength: number, outputLength: number}|null}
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

  // A substantial draft that shares almost none of the speaker's wording with
  // a substantial transcript did not come from that transcript.
  if (rawLength >= 16 && outputLength >= 8 && outputUnits.size >= 6 && retained <= 0.25) {
    return { reason: "unrelated-output", retained, rawLength, outputLength };
  }
  return null;
}
