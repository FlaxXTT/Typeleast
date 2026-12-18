import test from "node:test";
import assert from "node:assert/strict";
import {
  LONG_DICTATION_CHUNK_CHARS,
  LONG_DICTATION_CONCURRENCY,
  mergeUsage,
  runWithConcurrency,
  splitDictationChunks,
} from "../lib/dictation-chunks.js";
import { VoicePolishService } from "../lib/service.js";

const ROUTE = { baseURL: "https://api.deepseek.com", model: "deepseek-flash", apiKey: "sk-test-123456789012" };

test("splitDictationChunks keeps short and medium transcripts as a single chunk", () => {
  const shortText = "这是一段普通的听写内容。".repeat(20);
  assert.deepEqual(splitDictationChunks(shortText), [shortText]);
  const boundary = "甲".repeat(LONG_DICTATION_CHUNK_CHARS);
  assert.deepEqual(splitDictationChunks(boundary), [boundary]);
});

test("splitDictationChunks splits 30-minute scale transcripts on sentence boundaries without orphan tails", () => {
  // ~7,500 chars (~30 min continuous Chinese dictation)
  const sentence = "我们需要确保长时间录音在普通性能的电脑上也能保持平稳的内存和延迟表现。";
  const longText = sentence.repeat(210);
  const chunks = splitDictationChunks(longText);
  assert.ok(chunks.length >= 4 && chunks.length <= 7, `unexpected chunk count: ${chunks.length}`);
  for (const chunk of chunks) {
    assert.ok(chunk.endsWith("。"), "chunks split cleanly at sentence endings");
    assert.ok(chunk.length <= LONG_DICTATION_CHUNK_CHARS + 300);
  }
  assert.equal(chunks.join(""), longText);
});

test("runWithConcurrency caps in-flight work and preserves item order", async () => {
  let active = 0;
  let peak = 0;
  const items = [1, 2, 3, 4, 5, 6, 7, 8];
  const results = await runWithConcurrency(items, 3, async (n) => {
    active += 1;
    peak = Math.max(peak, active);
    await new Promise(r => setTimeout(r, (9 - n) * 4));
    active -= 1;
    return n * 10;
  });
  assert.equal(peak, 3);
  assert.deepEqual(results, [10, 20, 30, 40, 50, 60, 70, 80]);
});

test("long dictation polishes chunks in parallel with continuity context and aggregated usage", async (t) => {
  const sentence = "这是一段用于验证超长口述分块并发整理逻辑的完整句子，包含关键术语 TypeLeast。";
  const rawText = sentence.repeat(80); // ~3,200 chars -> 3 chunks
  const expectedChunks = splitDictationChunks(rawText);
  assert.ok(expectedChunks.length >= 2);

  const service = new VoicePolishService({ config: { deepSeekIntentReview: false } });
  let inFlight = 0;
  let maxInFlight = 0;
  const seenUsers = [];

  t.mock.method(service, "complete", async ({ user }) => {
    inFlight += 1;
    maxInFlight = Math.max(maxInFlight, inFlight);
    const parsed = JSON.parse(user);
    seenUsers.push(parsed);
    await new Promise(r => setTimeout(r, 15));
    inFlight -= 1;
    return {
      text: JSON.stringify({ text: parsed.raw_asr_transcript }),
      attempts: 1,
      usage: { prompt_tokens: 100, completion_tokens: 50, total_tokens: 150 },
    };
  });

  const result = await service.polish({
    rawText,
    llm: ROUTE,
    appHint: "com.google.antigravity",
    fieldContext: { before: "初始光标前文", windowTitle: "长文笔记" },
  });

  assert.equal(result.fallback, false);
  assert.equal(seenUsers.length, expectedChunks.length);
  assert.ok(maxInFlight >= 2 && maxInFlight <= LONG_DICTATION_CONCURRENCY, `maxInFlight=${maxInFlight}`);
  assert.equal(seenUsers[0].editor_context.text_before_cursor, "初始光标前文");
  // Subsequent chunks receive the tail of the prior chunk as read-only continuity context.
  assert.ok(seenUsers[1].editor_context.text_before_cursor.endsWith(expectedChunks[0].slice(-60)));
  assert.deepEqual(result.usage, {
    prompt_tokens: 100 * expectedChunks.length,
    completion_tokens: 50 * expectedChunks.length,
    total_tokens: 150 * expectedChunks.length,
  });
  assert.equal(result.attempts, expectedChunks.length);
  for (const chunk of expectedChunks) {
    assert.ok(result.text.includes(chunk.slice(0, 40)));
  }
});

test("mergeUsage returns undefined when no provider usage is present", () => {
  assert.equal(mergeUsage([undefined, null]), undefined);
  assert.deepEqual(
    mergeUsage([{ prompt_tokens: 10, completion_tokens: 5 }, { prompt_tokens: 20, completion_tokens: 15, total_tokens: 35 }]),
    { prompt_tokens: 30, completion_tokens: 20, total_tokens: 35 },
  );
});
