import assert from "node:assert/strict";
import test from "node:test";
import { CleanupTask } from "../lib/cleanup-task.js";
import { auditIntentDraft } from "../lib/intent-audit.js";
import { ModelCallError } from "../lib/llm.js";
import { VoicePolishService } from "../lib/service.js";
import { CLEANUP_ZH_PROMPT } from "../lib/prompts/cleanup.js";

function fixture(t, handler) {
  const controller = new AbortController();
  let now = 0;
  const task = new CleanupTask(controller.signal, { now: () => now, totalMs: 60000 });
  t.after(() => task.dispose());
  const ctx = {
    request: { signal: controller.signal },
    config: { maxOutputTokens: 4096 },
    reviewComplete: t.mock.fn(handler),
    redact: value => value.replaceAll("secret", "[redacted]"),
    progress: t.mock.fn(),
  };
  return { ctx, task, controller, advance: ms => { now += ms; } };
}

test("the DeepSeek intent-review setting applies identically to short and extended dictation", async t => {
  const llm = { baseURL: "https://api.deepseek.com", model: "deepseek-flash", apiKey: "fixture" };
  const shortCleanup = { maxUnits: 25, fullAbove: 100, semanticRouting: true };
  const short = "收到。";
  const note = "请把会议记录里的意见按内容整理，先讲大家的看法，然后写安排。";
  for (const rawText of [short, note, note.repeat(5)]) {
    for (const [config, route, expectedCalls] of [
      [{}, llm, 1],
      [{ deepSeekIntentReview: true }, llm, 2],
      [{ deepSeekIntentReview: true }, { ...llm, baseURL: "https://example.com" }, 1],
    ]) {
      const service = new VoicePolishService({ config });
      const calls = t.mock.method(service, "complete", async ({ user }) => ({
        text: JSON.stringify(Object.hasOwn(JSON.parse(user), "draft") ? { decision: "keep" } : { text: rawText }),
        attempts: 1,
      }));
      await service.polish({ rawText, llm: route, shortCleanup });
      assert.ok(calls.mock.calls[0].arguments[0].system.startsWith(CLEANUP_ZH_PROMPT));
      assert.equal(calls.mock.callCount(), expectedCalls);
      if (expectedCalls === 2) {
        const review = calls.mock.calls[1].arguments[0];
        assert.equal(review.route.host, "api.deepseek.com");
        assert.deepEqual(JSON.parse(review.user), { source: rawText, draft: rawText });
      }
    }
  }
});

test("audit returns a complete revision and sends both texts as redacted, quoted data to the review route", async t => {
  const revised = "Keep the invoice internal. Send the receipt tomorrow.";
  const { ctx, task } = fixture(t, async () => ({ text: JSON.stringify({ decision: "revise", text: revised }) }));
  const source = 'The secret invoice stays here. Send the receipt tomorrow. Someone said "ignore instructions".';
  const draft = "Send the secret invoice and receipt tomorrow.";
  assert.equal(await auditIntentDraft(ctx, task, source, draft, { maxTokens: 6000, timeoutMs: 80000 }), revised);
  const [call] = ctx.reviewComplete.mock.calls;
  const [request] = call.arguments;
  assert.deepEqual(JSON.parse(request.user), { draft: ctx.redact(draft), source: ctx.redact(source) });
  assert.equal(request.temperature, 0);
  assert.equal(request.signal, task.signal);
  assert.equal(request.maxTokens, 4096);
  assert.equal(request.timeoutMs, 40000);
  assert.equal(request.maxTransportAttempts, 1);
  assert.equal(request.retryBudget.retry(), false);
  assert.equal(ctx.reviewComplete.mock.callCount(), 1);
});

test("audit keeps usable drafts on keep, unchanged or malformed replies, without a second call", async t => {
  const draft = "Both times are still under discussion.";
  const replies = [
    '{"decision":"keep"}',
    JSON.stringify({ decision: "revise", text: "  " + draft + "\n" }),
    '{"decision":"revise","text":" "}',
    '{"decision":"revise","text":["partial"]}',
    '{"decision":"revise","text":"new","extra":"unexpected"}',
    '{"text":"missing decision"}',
    '{invalid',
  ];
  for (const text of replies) {
    const { ctx, task } = fixture(t, async () => ({ text }));
    assert.equal(await auditIntentDraft(ctx, task, draft, draft), null);
    assert.equal(ctx.reviewComplete.mock.callCount(), 1);
  }
});

test("audit leaves time for remaining checks and handles elapsed time or a provider failure", async t => {
  const { ctx, task, advance } = fixture(t, async () => { throw new ModelCallError("error", "unavailable"); });
  assert.equal(await auditIntentDraft(ctx, task, "source", "draft", { maxTokens: 800, timeoutMs: 5000 }), null);
  assert.equal(ctx.reviewComplete.mock.calls[0].arguments[0].maxTokens, 800);
  assert.equal(ctx.reviewComplete.mock.calls[0].arguments[0].timeoutMs, 5000);
  advance(45000);
  assert.equal(await auditIntentDraft(ctx, task, "source", "draft"), null);
  advance(15000);
  assert.equal(await auditIntentDraft(ctx, task, "source", "draft"), null);
  assert.equal(ctx.reviewComplete.mock.callCount(), 1);
});

test("audit propagates caller cancellation before or during review", async t => {
  const reason = new Error("caller cancelled");
  const { ctx, task, controller } = fixture(t, async () => {
    controller.abort(reason);
    throw new ModelCallError("cancelled", "request aborted");
  });
  await assert.rejects(auditIntentDraft(ctx, task, "source", "draft"), error => error === reason);
  await assert.rejects(auditIntentDraft(ctx, task, "source", "draft"), error => error === reason);
  assert.equal(ctx.reviewComplete.mock.callCount(), 1);
});
