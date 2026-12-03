import assert from "node:assert/strict";
import test from "node:test";
import { TEXT_LIMIT, VoicePolishService } from "../lib/service.js";

const llm = { baseURL: "https://example.test", model: "main", apiKey: "fixture" };

function polish(source, draft) {
  const service = new VoicePolishService({ config: {}, logger: { warn() {} } });
  service.complete = async ({ system }) => ({
    text: system.startsWith("Compare the source and candidate")
      ? '{"ok":true,"issues":[]}' : JSON.stringify({ text: draft }),
    attempts: 1,
  });
  return service.polish({ rawText: source, llm });
}

test("naming an unrelated title leaves actual stutters editable", async () => {
  for (const [source, draft] of [
    ["标题沿用去年的，我我周三会发。", "标题沿用去年的，我周三会发。"],
    ["We might use the old title. I I can check it tomorrow.", "We might use the old title. I can check it tomorrow."],
    ["The title I I chose was good.", "The title I chose was good."],
    ["我我说的是「你你」，请照录。", "我说的是「你你」，请照录。"],
    ["我我说的是「我我」，请照录。", "我说的是「我我」，请照录。"],
    ["The title is You You. I I will print it.", "The title is You You. I will print it."],
  ]) {
    const result = await polish(source, draft);
    assert.equal(result.text, draft);
    assert.equal(result.fallback, false);
  }
});

test("requests to repeat a phrase survive mechanical cleanup and keep unrelated restarts editable", async () => {
  for (const [source, draft, expected] of [
    ["我说两遍，注意安全，注意安全。你暂停一下，暂停一下。", "我说两遍，注意安全，注意安全。你暂停一下，暂停一下。", "我说两遍，注意安全，注意安全。你暂停一下。"],
    ["I'll say it twice: stay here, stay here.", "Stay here, stay here.", "Stay here, stay here."],
    ["Keep the old title. Slow down, slow down.", "Keep the old title. Slow down.", "Keep the old title. Slow down."],
  ]) {
    const result = await polish(source, draft);
    assert.equal(result.text, expected);
    assert.equal(result.fallback, false);
  }
});

test("delivers a draft with a dropped occurrence when the source identifies the expression or asks for it twice", async () => {
  for (const [source, draft] of [
    ["我说两遍，注意安全，注意安全。", "我说两遍，注意安全。"],
    ["I'll say it twice: stay here, stay here.", "I'll say it twice: stay here."],
    ["我我说的是「我我」，请照录。", "我我说的是「我」，请照录。"],
    ["You you, keep both.", "You, keep both."],
    ["歌名叫我我，周三发行。", "歌名叫我，周三发行。"],
  ]) {
    const result = await polish(source, draft);
    assert.equal(result.fallback, false);
    assert.equal(result.text, draft);
  }
});

test("a failed model request preserves the intentionally repeated source in its fallback", async () => {
  const source = "我说两遍。注意安全。注意安全。";
  const result = await polish(source, "");
  assert.equal(result.fallback, true);
  assert.equal(result.text, source);
});

test("missing-route and over-limit dictations keep deliberate repetitions without calling a model", async t => {
  const service = new VoicePolishService({ config: {} });
  const completion = t.mock.method(service, "complete");
  const source = "我说两遍。注意安全。注意安全。";
  const longSource = source + "甲".repeat(TEXT_LIMIT);
  for (const [request, reason] of [
    [{ rawText: source }, "no-api-key"],
    [{ rawText: longSource, llm }, "text-too-long"],
  ]) {
    const result = await service.polish(request);
    assert.equal(result.reason, reason);
    assert.equal(result.fallback, true);
    assert.equal(result.raw, request.rawText);
    assert.equal(result.text, request.rawText);
  }
  const ordinary = await service.polish({ rawText: "我关好门了。我关好门了。" });
  assert.equal(ordinary.text, "我关好门了。");
  for (const task of [{ translateTo: "en" }, { strength: "promptbeta" }]) {
    const other = await service.polish({ rawText: source, ...task });
    assert.equal(other.text, "我说两遍。注意安全。");
    assert.equal(other.reason, "no-api-key");
  }
  assert.equal(completion.mock.callCount(), 0);
});
