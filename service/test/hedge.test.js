import test from "node:test";
import assert from "node:assert/strict";
import { canHedge, hedged, slowAfterMs } from "../lib/hedge.js";
import { ModelCallError } from "../lib/llm.js";
import { VoicePolishService } from "../lib/service.js";

const RAW = "帮我看看这个方案有没有问题";
const DRAFT = "帮我看看这个方案有没有问题。";
const ONLY = { baseURL: "https://api.deepseek.com", model: "deepseek-flash", apiKey: "only-key" };

/** Never answers; rejects when aborted, like fetch. */
const stuck = signal => new Promise((_, reject) => signal.addEventListener("abort", () => reject(signal.reason), { once: true }));
const later = (value, ms) => new Promise(resolve => setTimeout(resolve, ms, value));

test("a normal answer sends one request", async () => {
  let calls = 0;
  assert.equal(await hedged(async () => { calls += 1; return "a"; }, { afterMs: 20 }), "a");
  await later(null, 40);
  assert.equal(calls, 1);
});

test("a stuck request is overtaken by the second one and cancelled", async () => {
  const signals = [];
  const answer = await hedged(({ signal, second }) => { signals.push(signal); return second ? "b" : stuck(signal); }, { afterMs: 10 });
  assert.equal(answer, "b");
  assert.equal(signals.length, 2);
  assert.equal(signals[0].aborted, true);
});

test("the first request can still win after the second was sent", async () => {
  assert.equal(await hedged(({ signal, second }) => second ? stuck(signal) : later("a", 40), { afterMs: 10 }), "a");
});

test("an early failure is reported at once and a late one waits for the other request", async () => {
  const early = new ModelCallError("error", "refused", { code: "HTTP_401" });
  let calls = 0;
  await assert.rejects(hedged(async () => { calls += 1; throw early; }, { afterMs: 10 }), error => error === early);
  await later(null, 30);
  assert.equal(calls, 1);
  assert.equal(await hedged(async ({ second }) => {
    if (second) return later("b", 40);
    await later(null, 25);
    throw early;
  }, { afterMs: 10 }), "b");
  const second = new Error("second");
  await assert.rejects(hedged(async (call) => { await later(null, 25); throw call.second ? second : early; }, { afterMs: 10 }),
    error => error === early);
});

test("the first request's time limit ends the wait for both", async () => {
  const timeout = new ModelCallError("timeout", "deadline");
  await assert.rejects(hedged(async ({ signal, second }) => {
    if (second) return stuck(signal);
    await later(null, 25);
    throw timeout;
  }, { afterMs: 5 }), error => error === timeout);
});

test("cancelling stops both requests", async () => {
  const controller = new AbortController();
  const signals = [];
  const run = hedged(({ signal }) => { signals.push(signal); return stuck(signal); }, { afterMs: 5, signal: controller.signal });
  setTimeout(() => controller.abort(new Error("cancelled")), 25);
  await assert.rejects(run, /cancelled/);
  assert.deepEqual(signals.map(s => s.aborted), [true, true]);
});

test("local models and thinking models are not asked twice", () => {
  assert.equal(canHedge({ host: "api.deepseek.com" }), true);
  for (const route of [{ host: "127.0.0.1:11434" }, { host: "localhost:11434" }, { host: "[::1]:80" }, { host: "x.com", thinkingMode: "enabled" },
    { host: "api.deepseek.com", reasoningEffort: "high" }]) assert.equal(canHedge(route), false);
  assert.ok(slowAfterMs(0) >= 2000 && slowAfterMs(1500) > slowAfterMs(200));
});

test("with one API key a stuck draft and a stuck review still finish in a few seconds", async () => {
  let drafts = 0, reviews = 0;
  const service = new VoicePolishService({
    recognizer: { snapshot: () => ({}) }, config: {},
    fetchImpl: async (_, init) => {
      const review = Object.hasOwn(JSON.parse(JSON.parse(init.body).messages[1].content), "draft");
      if (review) { reviews += 1; return stuck(init.signal); }
      drafts += 1;
      if (drafts === 1) return stuck(init.signal);
      return new Response(JSON.stringify({ choices: [{ message: { content: JSON.stringify({ text: DRAFT }) }, finish_reason: "stop" }] }));
    },
  });
  const started = Date.now();
  const result = await service.polish({ rawText: RAW, task: "dictation", language: "auto", llm: ONLY });
  assert.equal(result.text, DRAFT);
  assert.equal(result.fallback, false);
  assert.deepEqual([drafts, reviews], [2, 1]);
  assert.ok(Date.now() - started < 6000);
});
