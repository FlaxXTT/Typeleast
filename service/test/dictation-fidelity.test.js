import test from "node:test";
import assert from "node:assert/strict";
import { contentLength, contentUnits, dictationFidelityIssue } from "../lib/dictation-fidelity.js";

const RAW = "你帮我把上周的会议记录整理成一段话，先讲清楚三个人分别负责什么，再写周五之前要交哪些材料，最后提醒大家下周一开始换新的会议室，直接给我可以复制的版本，不要加任何解释。";
const CONTEXT_LINE = "好的，把原文发给我，我马上整理成可以直接复制的版本。";

test("a short reply copied from the cursor context is caught as context leakage", () => {
  const issue = dictationFidelityIssue({
    rawText: RAW,
    output: CONTEXT_LINE,
    fieldContext: { before: "……" + CONTEXT_LINE, selected: "", after: "", windowTitle: "聊天" },
  });
  assert.equal(issue?.reason, "context-copied");
  assert.ok(issue.retained < 0.5);
});

test("a substantial draft unrelated to the transcript is caught without context", () => {
  const issue = dictationFidelityIssue({
    rawText: "明天上午九点在三楼会议室讨论秋季活动的预算和场地安排，请把需要确认的事项提前列出来。",
    output: "请把冰箱里的牛奶拿出来，顺便把窗户关上。",
  });
  assert.equal(issue?.reason, "unrelated-output");
  assert.ok(issue.retained <= 0.25);
});

test("ordinary cleanup, compression and self-correction keep their wording and pass", () => {
  const cases = [
    [
      "呃，那个，我想说一下，就是这个周五之前大家要把报名表交到二楼办公室，然后顺便提醒一下，记得带上学生证。",
      "周五之前大家把报名表交到二楼办公室，并记得带上学生证。",
    ],
    [
      "把文件交给李明，说错了，应该是王芳，她签完字以后会转交给财务。",
      "把文件交给王芳，她签完字以后会转交给财务。",
    ],
    [
      "会议改到周三下午两点，地点不变，大家记得带上各自的进度表，另外提前十分钟到。",
      "会议改到周三下午2点，地点不变。大家记得带上各自的进度表，并提前10分钟到。",
    ],
  ];
  for (const [rawText, output] of cases) {
    assert.equal(dictationFidelityIssue({ rawText, output }), null, output);
  }
});

test("an output that also appears in the transcript is not context leakage", () => {
  const rawText = "请把周五的会议纪要发给我。";
  assert.equal(dictationFidelityIssue({
    rawText,
    output: rawText,
    fieldContext: { before: rawText, selected: "", after: "", windowTitle: "邮件" },
  }), null);
});

test("short utterances never trigger the wording-share guard", () => {
  assert.equal(dictationFidelityIssue({ rawText: "收到", output: "好的" }), null);
  assert.equal(contentLength("Hi 你好"), 4);
  assert.ok(contentUnits("周五 报名表 API").has("周五"));
  assert.ok(contentUnits("周五 报名表 API").has("api"));
});
