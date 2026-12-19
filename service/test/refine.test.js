import test from "node:test";
import assert from "node:assert/strict";
import { VoicePolishService } from "../lib/service.js";

const route = {
  baseURL: "https://api.example.com/v1",
  model: "deepseek-chat",
  apiKey: "sk-test-refine-key",
  thinkingMode: "disabled",
};

test("refine task sharpens selected text with editor_context in user JSON and thinking enabled", async (t) => {
  const service = new VoicePolishService({ config: { language: "auto", timeoutMs: 30000 } });
  let captured = null;
  t.mock.method(service, "complete", async (options) => {
    captured = options;
    return { text: JSON.stringify({ text: "请把这段逻辑改为异步非阻塞执行，避免阻塞主线程。" }), attempts: 1 };
  });

  const result = await service.polish({
    task: "refine",
    rawText: "把这个东西改成不要卡住主线程的那种异步的写法",
    appHint: "com.google.antigravity",
    fieldContext: { before: "重构建议：", after: "", windowTitle: "TypeLeast" },
    llm: route,
  });

  assert.equal(result.task, "refine");
  assert.equal(result.fallback, false);
  assert.equal(result.text, "请把这段逻辑改为异步非阻塞执行，避免阻塞主线程。");
  assert.ok(captured, "model should be called");
  assert.equal(captured.temperature, 0.15);
  assert.equal(captured.route.thinkingMode, "enabled");
  assert.ok(captured.maxTokens >= 4096, "thinking mode should have enough token headroom");
  assert.doesNotMatch(captured.system, /重构建议/u, "editor context must stay out of system prompt");
  const userPayload = JSON.parse(captured.user);
  assert.equal(userPayload.selected_text, "把这个东西改成不要卡住主线程的那种异步的写法");
  assert.equal(userPayload.editor_context.app, "com.google.antigravity");
  assert.equal(userPayload.editor_context.text_before_cursor, "重构建议：");
});

test("refine task respects custom refinePrompt and preserves original text on failure", async (t) => {
  const okService = new VoicePolishService({ config: { language: "auto", timeoutMs: 30000 } });
  let systemUsed = "";
  t.mock.method(okService, "complete", async (options) => {
    systemUsed = options.system;
    return { text: JSON.stringify({ text: "Refined sentence." }), attempts: 1 };
  });
  const okRes = await okService.polish({
    task: "refine",
    rawText: "Rough sentence.",
    refinePrompt: "Keep it crisp and technical.",
    llm: route,
  });
  assert.equal(okRes.fallback, false);
  assert.equal(okRes.text, "Refined sentence.");
  assert.match(systemUsed, /Keep it crisp and technical\./u);

  const failService = new VoicePolishService({ config: { language: "auto", timeoutMs: 30000 } });
  t.mock.method(failService, "complete", async () => ({ text: "", attempts: 1 }));
  const failRes = await failService.polish({
    task: "refine",
    rawText: "Original text stays intact.",
    llm: route,
  });
  assert.equal(failRes.fallback, true);
  assert.equal(failRes.text, "Original text stays intact.");
});

test("refine task gracefully retries without thinking switch when a non-DeepSeek provider rejects it with HTTP 400", async () => {
  const bodies = [];
  const service = new VoicePolishService({
    config: { language: "auto", timeoutMs: 30000 },
    fetchImpl: async (_url, init) => {
      const body = JSON.parse(init.body);
      bodies.push(body);
      if ("reasoning_effort" in body) {
        return { ok: false, status: 400, headers: new Headers(), text: async () => "unsupported parameter" };
      }
      return {
        ok: true,
        status: 200,
        headers: new Headers({ "content-type": "application/json" }),
        json: async () => ({ choices: [{ message: { content: JSON.stringify({ text: "更精准的表述。" }) } }] }),
      };
    },
  });

  const res = await service.polish({
    task: "refine",
    rawText: "不够精准的表述。",
    llm: { baseURL: "https://api.custom-provider.example/v1", model: "custom-model", apiKey: "sk-test-key" },
  });

  assert.equal(res.fallback, false);
  assert.equal(res.text, "更精准的表述。");
  assert.equal(bodies.length, 2);
  assert.equal(bodies[0].reasoning_effort, "low");
  assert.equal("reasoning_effort" in bodies[1], false);

  // Second call to the same provider+model remembers the rejection and skips the 400 round-trip.
  const res2 = await service.polish({
    task: "refine",
    rawText: "第二次精修。",
    llm: { baseURL: "https://api.custom-provider.example/v1", model: "custom-model", apiKey: "sk-test-key" },
  });
  assert.equal(res2.fallback, false);
  assert.equal(bodies.length, 3);
  assert.equal("reasoning_effort" in bodies[2], false);
});

test("refine keeps full thinking timeout and propagates thinkingMode to backups when failover is configured", async (t) => {
  const service = new VoicePolishService({ config: { language: "auto", timeoutMs: 300000 } });
  const calls = [];
  t.mock.method(service, "complete", async (options) => {
    calls.push(options);
    return { text: JSON.stringify({ text: "精修结果。" }), attempts: 1 };
  });

  const res = await service.polish({
    task: "refine",
    rawText: "很短的话",
    llm: { baseURL: "https://api.deepseek.com/v1", model: "deepseek-chat", apiKey: "sk-primary-key", thinkingMode: "disabled" },
    llmBackups: [{ baseURL: "https://api.backup.example/v1", model: "backup-chat", apiKey: "sk-backup-key", thinkingMode: "disabled" }],
    hasConfiguredBackups: true,
  });

  assert.equal(res.fallback, false);
  assert.equal(calls.length, 1);
  assert.ok(calls[0].timeoutMs >= 90000, `Expected refine timeout >= 90000ms with backups, got ${calls[0].timeoutMs}`);
});
