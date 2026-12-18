/**
 * Sentence-aware chunking and bounded-concurrency helpers for long dictations
 * (e.g., 10–60 minute transcripts that would exceed single-call max_tokens or
 * take minutes to decode serially). Short/medium dictations (<= maxChars)
 * return a single chunk and bypass multi-chunk orchestration entirely.
 *
 * @module typeleast-service/dictation-chunks
 */

export const LONG_DICTATION_CHUNK_CHARS = 1500;
export const LONG_DICTATION_MIN_TAIL_CHARS = 300;
export const LONG_DICTATION_OVERLAP_CHARS = 120;
export const LONG_DICTATION_CONCURRENCY = 4;

/** Find the best split index in `text` within `(minPos, maxPos]`, preferring paragraph -> line -> sentence -> clause. */
function findSplitIndex(text, minPos, maxPos) {
  const window = text.slice(minPos, maxPos);
  const candidates = [
    /\n{2,}/gu,
    /\n/gu,
    /[。！？!?](?:[”’"」』）)])?/gu,
    /[；;，,、]/gu,
    /[ \t]+/gu,
  ];
  for (const pattern of candidates) {
    let lastEnd = -1;
    for (const match of window.matchAll(pattern)) {
      lastEnd = match.index + match[0].length;
    }
    if (lastEnd > 0) return minPos + lastEnd;
  }
  return maxPos;
}

/**
 * Split a long transcript into clean chunks. Returns `[text]` unchanged when
 * `text.length <= maxChars`.
 */
export function splitDictationChunks(
  rawText,
  { maxChars = LONG_DICTATION_CHUNK_CHARS, minTailChars = LONG_DICTATION_MIN_TAIL_CHARS } = {},
) {
  const text = String(rawText ?? "");
  if (text.length <= maxChars) return [text];

  const chunks = [];
  let start = 0;
  while (start < text.length) {
    if (text.length - start <= maxChars) {
      chunks.push(text.slice(start).trim());
      break;
    }
    // If the remainder after this chunk would be a tiny orphan tail, keep it together when within maxChars + minTailChars.
    if (text.length - start <= maxChars + minTailChars) {
      chunks.push(text.slice(start).trim());
      break;
    }
    const minPos = start + Math.floor(maxChars * 0.55);
    const maxPos = Math.min(text.length, start + maxChars);
    const splitAt = findSplitIndex(text, minPos, maxPos);
    const piece = text.slice(start, splitAt).trim();
    if (piece) chunks.push(piece);
    start = splitAt;
    while (start < text.length && /\s/u.test(text[start])) start += 1;
  }
  return chunks.length > 0 ? chunks : [text];
}

/** Run `worker(item, index)` over `items` with at most `concurrency` in flight, preserving order. */
export async function runWithConcurrency(items, concurrency, worker) {
  const results = new Array(items.length);
  const limit = Math.max(1, Math.min(concurrency, items.length));
  let next = 0;

  async function loop() {
    while (true) {
      const index = next;
      if (index >= items.length) return;
      next += 1;
      results[index] = await worker(items[index], index);
    }
  }

  await Promise.all(Array.from({ length: limit }, () => loop()));
  return results;
}

/** Sum standard OpenAI-compatible usage objects across chunks. */
export function mergeUsage(usages) {
  let prompt = 0;
  let completion = 0;
  let total = 0;
  let any = false;
  for (const u of usages) {
    if (!u || typeof u !== "object") continue;
    if (typeof u.prompt_tokens === "number") { prompt += u.prompt_tokens; any = true; }
    if (typeof u.completion_tokens === "number") { completion += u.completion_tokens; any = true; }
    if (typeof u.total_tokens === "number") { total += u.total_tokens; any = true; }
  }
  if (!any) return undefined;
  return {
    prompt_tokens: prompt,
    completion_tokens: completion,
    total_tokens: total || prompt + completion,
  };
}
