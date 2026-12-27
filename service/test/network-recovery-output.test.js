import test from "node:test";
import assert from "node:assert/strict";
import { VoicePolishService } from "../lib/service.js";
import { parsePolishOutput } from "../lib/parse-output.js";
import { withoutModelMarkup } from "../lib/openai-compat.js";

const RAW = "网络恢复了帮我看看这个方案有没有问题";
const DRAFT = "网络恢复了，帮我看看这个方案有没有问题。";
const LEAK = "effort_basis: High stakes request with hidden constraints.\n\neffort: ultra";
const MAIN = { baseURL: "https://api.deepseek.com", model: "deepseek-flash", apiKey: "main-key" };
const BACKUP = { baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1", model: "qwen3.7-flash", apiKey: "backup-key" };

function harness(answer) {
  const calls = [];
  const service = new VoicePolishService({
    recognizer: { snapshot: () => ({}) }, config: { deepSeekIntentReview: false },
    fetchImpl: async (url, init) => {
      const body = JSON.parse(init.body);
      calls.push(body);
      const content = answer(body, calls.length);
      if (content instanceof Error) throw content;
      return new Response(JSON.stringify({ choices: [{ message: { content }, finish_reason: "stop" }] }));
    },
  });
  const polish = (extra = {}) => service.polish({ rawText: RAW, task: "dictation", language: "auto",
    appHint: "ai.opencode.desktop", llm: MAIN, llmBackups: [BACKUP], ...extra });
  return { calls, polish };
}

test("a reconnect hiccup keeps the main model instead of switching providers", async () => {
  const { calls, polish } = harness((_, n) => n === 1 ? new TypeError("fetch failed") : JSON.stringify({ text: DRAFT }));
  const result = await polish();
  assert.deepEqual(calls.map(c => c.model), ["deepseek-flash", "deepseek-flash"]);
  assert.equal(result.text, DRAFT);
  assert.equal(result.switchedProvider, undefined);
});

test("a backup that answers only with effort fields is asked again and never pasted", async () => {
  const { calls, polish } = harness((body) => body.model === MAIN.model ? new TypeError("fetch failed")
    : body.messages[0].content.includes("effort_basis") ? LEAK : DRAFT);
  const result = await polish();
  assert.deepEqual(calls.map(c => c.model), ["deepseek-flash", "deepseek-flash", "qwen3.7-flash", "qwen3.7-flash"]);
  assert.equal(result.fallback, false);
  assert.equal(result.text, DRAFT);
});

test("when every reply is internal fields the transcript is kept as a fallback", async () => {
  const { polish } = harness(() => LEAK);
  const result = await polish();
  assert.equal(result.fallback, true);
  assert.equal(result.reason, "output-format");
  assert.equal(result.raw, RAW);
  assert.doesNotMatch(result.text, /effort/u);
});

test("effort fields around a plain draft are removed and dictated ones are kept", () => {
  const parse = (reply, source = RAW) => parsePolishOutput(reply, { source, acceptDraft: true });
  for (const reply of [`${DRAFT}\n\n${LEAK}`, `${LEAK}\ntext: ${DRAFT}`, `- **effort_basis**: x\n- **effort**: high\n\n${DRAFT}`,
    JSON.stringify({ text: `${DRAFT}\neffort_basis: x\neffort: low` })]) {
    assert.equal(parse(reply).text, DRAFT);
  }
  assert.equal(parse(LEAK).failure, "empty-text");
  assert.equal(parse("把这行写进配置：\neffort: high", "把这行写进配置 effort high").text, "把这行写进配置：\neffort: high");
});

test("nested JSON, literal line breaks and echoed requests are not pasted", () => {
  const parse = (reply, source = RAW) => parsePolishOutput(reply, { source, acceptDraft: true });
  assert.equal(parse(JSON.stringify({ text: JSON.stringify({ text: DRAFT }) })).text, DRAFT);
  assert.equal(parse(JSON.stringify({ text: "第一段。\\n\\n1. 第二段。" })).text, "第一段。\n\n1. 第二段。");
  assert.equal(parse(JSON.stringify({ text: "用 \\n 表示换行。" }), "用反斜杠 n 表示换行").text, "用 \\n 表示换行。");
  assert.equal(parse(`raw_asr_transcript: ${RAW}`).failure, "echoed-request");
});

test("reasoning blocks and template tokens never leave the model call", () => {
  assert.equal(withoutModelMarkup(`<think>\n先想想\n</think>\n\n${DRAFT}`, RAW), DRAFT);
  assert.equal(withoutModelMarkup(`先想想\n</think>\n${DRAFT}<|im_end|>`, RAW), DRAFT);
  assert.equal(withoutModelMarkup("<think>没有结束", RAW), "");
  assert.equal(withoutModelMarkup("解释 <think>x</think> 标签", "解释 <think>x</think> 标签"), "解释 <think>x</think> 标签");
});

test("with backups held by the app, the main model is reconnected once before failover is offered", async () => {
  const main = harness((_, n) => n === 1 ? new TypeError("fetch failed") : JSON.stringify({ text: DRAFT }));
  assert.equal((await main.polish({ llmBackups: undefined, hasConfiguredBackups: true })).text, DRAFT);
  assert.equal(main.calls.length, 2);
  const down = harness(() => new TypeError("fetch failed"));
  const failed = await down.polish({ llmBackups: undefined, hasConfiguredBackups: true }).catch(error => error);
  assert.equal(failed.offerFailover ?? failed.fallback, true);
  assert.equal(down.calls.length, 2);
});
