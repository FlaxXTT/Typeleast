import test from "node:test";
import assert from "node:assert/strict";
import { parsePolishOutput } from "../lib/parse-output.js";

test("a well-formed reply yields text and reason", () => {
  const result = parsePolishOutput(JSON.stringify({ status: "ok", text: "Send the report.", reason: "Removed filler words." }));
  assert.equal(result.ok, true);
  assert.equal(result.text, "Send the report.");
  assert.equal(result.reason, "Removed filler words.");
  assert.equal(result.mode, "json");
});

test("a fenced reply is unwrapped before parsing", () => {
  const fenced = "```json\n" + JSON.stringify({ status: "ok", text: "Push the code to GitHub." }) + "\n```";
  const result = parsePolishOutput(fenced);
  assert.equal(result.ok, true);
  assert.equal(result.text, "Push the code to GitHub.");
});

test("a non-ok status is not inserted", () => {
  const result = parsePolishOutput(JSON.stringify({ status: "error", text: "should not appear", reason: "model refused" }));
  assert.equal(result.ok, false);
  assert.equal(result.text, "");
  assert.equal(result.failure, "unexpected-status");
});

test("the model's own status text never becomes the failure code", () => {
  const result = parsePolishOutput(JSON.stringify({ status: "明天下午三点和王总开会", text: "x" }));
  assert.equal(result.ok, false);
  assert.equal(result.failure, "unexpected-status");
});

test("a malformed body still yields its text field", () => {
  const broken = 'Sure! {"status":"ok","text":"We should ship it Friday.","reason":"fixed"} hope that helps';
  const result = parsePolishOutput(broken);
  assert.equal(result.ok, true);
  assert.equal(result.text, "We should ship it Friday.");
  assert.equal(result.mode, "regex");
});

test("plain prose passes through unchanged", () => {
  const result = parsePolishOutput("We should ship it Friday.");
  assert.equal(result.ok, true);
  assert.equal(result.text, "We should ship it Friday.");
  assert.equal(result.mode, "plain");
});

test("unparsable JSON never reaches the document as braces", () => {
  const result = parsePolishOutput('{"status": "ok", "text": }');
  assert.equal(result.ok, false);
  assert.equal(result.text, "");
  assert.equal(result.failure, "unparsable-json");
});

test("an empty text field is rejected", () => {
  assert.equal(parsePolishOutput(JSON.stringify({ status: "ok", text: "   " })).failure, "empty-text");
  assert.equal(parsePolishOutput("   ").failure, "empty");
});

test("an object without a text field is rejected", () => {
  const result = parsePolishOutput(JSON.stringify({ status: "ok", reason: "done" }));
  assert.equal(result.ok, false);
  assert.equal(result.failure, "no-text-field");
});

test("broken JSON recovers the spoken text before embedded model notes", () => {
  const malformed = '{"text":"先看 OpenAI 的对齐。\\n\\nTerminology correction:\n- asr_error: "alignment" → "对齐"\n- reason: "model note"}';
  const parsed = parsePolishOutput(malformed, { source: "先看 OpenAI 的 alignment。" });
  assert.equal(parsed.mode, "regex");
  assert.equal(parsed.text, "先看 OpenAI 的对齐。");
});

test("notes inside an otherwise valid text value never enter the draft", () => {
  const modelText = "我说过“以后再看”。\n\n**User intention**: this is internal";
  const parsed = parsePolishOutput(JSON.stringify({ text: modelText }), { source: "我说过“以后再看”。" });
  assert.equal(parsed.text, "我说过“以后再看”。");
  const heading = parsePolishOutput("继续说自己的观点。\n\n## Terminology correction\n- asr_error: internal", { source: "继续说自己的观点。" });
  assert.equal(heading.text, "继续说自己的观点。");
  const spellingNote = parsePolishOutput(JSON.stringify({ text: "先核对退款金额。\n\nCorrections for spelling changes:\n• 四百八 → 四百零八元" }),
    { source: "先核对退款金额，四百八，不对，是四百零八元。" });
  assert.equal(spellingNote.text, "先核对退款金额。");
  const literal = parsePolishOutput(JSON.stringify({ text: "要显示这行。\nTerminology correction: sample" }),
    { source: "要显示这行。Terminology correction: sample" });
  assert.equal(literal.text, "要显示这行。\nTerminology correction: sample");
});

test("an unescaped quote with no safe boundary rejects the draft", () => {
  const malformed = '{"text":"我当时说 "先想想" 再做决定。"}';
  const parsed = parsePolishOutput(malformed, { source: "我当时说“先想想”再做决定。" });
  assert.equal(parsed.failure, "ambiguous-text-boundary");
});

test("long prose can return explicit paragraphs in the text field", () => {
  const reply = JSON.stringify({ text: ["先说明背景。", "接下来讨论具体做法。"], intention: "internal note" });
  const parsed = parsePolishOutput(reply, { source: "背景与具体做法。", allowParagraphs: true });
  assert.equal(parsed.text, "先说明背景。\n\n接下来讨论具体做法。");
  assert.equal(parsed.intention, "internal note");
  assert.equal(parsePolishOutput(reply).failure, "no-text-field");
});
