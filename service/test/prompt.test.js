import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { CLEANUP_PROMPT, CLEANUP_ZH_PROMPT, cleanupSystemPrompt, isChineseDominant, PROFILE_LIMIT } from "../lib/prompts/cleanup.js";
import { directTranslatePrompt, TRANSLATE_PROMPT, translateBatches, translateUserMessage } from "../lib/prompts/translate.js";
import { buildUserMessage, HARNESS_ADDENDUM_MARKER, PROMPT_SOURCES, PROMPT_VERSION, systemPromptFor } from "../lib/prompt.js";
import { PROFILE_PROMPT, profileMessage, readProfile } from "../lib/prompts/profile.js";
import { dictationUsesMarkdown, splitLayoutDirection } from "../lib/dictation-format.js";

test("the dictation prompt is the maintainer's cleanup.md, verbatim", () => {
  assert.deepEqual(PROMPT_SOURCES, ["typeleast"]);
  assert.match(PROMPT_VERSION, /-dictation\+assistant\+translate$/);
  const file = readFileSync(new URL("../lib/prompts/cleanup.md", import.meta.url), "utf8").trim();
  assert.equal(CLEANUP_PROMPT, file);
  assert.equal(systemPromptFor(), CLEANUP_PROMPT);
  assert.equal(systemPromptFor({ fieldContext: null, profile: "" }), CLEANUP_PROMPT);
});

test("the cloud cleanup templates use the same JSON output contract", () => {
  for (const prompt of [CLEANUP_PROMPT, CLEANUP_ZH_PROMPT]) {
    assert.match(prompt, /\{"text":\s*"\.\.\."\}/u);
    assert.ok(prompt.includes('\\n'));
  }
});

test("the learned description is appended after static rules for prefix caching and is capped", () => {
  const prompt = cleanupSystemPrompt("做 CFD 仿真的工程师");
  assert.ok(prompt.startsWith(CLEANUP_PROMPT));
  assert.equal(prompt, CLEANUP_PROMPT + "\n\nUser background (learned from earlier dictations): 做 CFD 仿真的工程师");
  const long = cleanupSystemPrompt("字".repeat(PROFILE_LIMIT + 50));
  assert.equal(long.length - CLEANUP_PROMPT.length, "\n\nUser background (learned from earlier dictations): ".length + PROFILE_LIMIT);
});

test("isChineseDominant excludes Japanese kana and English-dominant mixed utterances", () => {
  assert.equal(isChineseDominant("今天下午三点开会，把三个需求过一下。"), true);
  assert.equal(isChineseDominant("帮我把 v2.1.31 的 API 接口文档补齐。"), true);
  assert.equal(isChineseDominant("今日の会議は3時からです。よろしくお願いします。"), false);
  assert.equal(isChineseDominant("We should ship the new API before Friday and test 微信 login flow."), false);
  assert.equal(cleanupSystemPrompt("", "", { rawText: "今日の会議は3時からです。" }), CLEANUP_PROMPT);
  assert.equal(cleanupSystemPrompt("", "", { rawText: "We should ship the new API before Friday and test 微信 login flow." }), CLEANUP_PROMPT);
  assert.equal(cleanupSystemPrompt("", "", { rawText: "今天下午三点开会，把三个需求过一下。" }), CLEANUP_ZH_PROMPT);
});

test("the custom dictation prompt retains question, uncertainty, and nested-outline guidance", () => {
  const custom = "Tidy this transcript.";
  const prompt = cleanupSystemPrompt("", custom);
  assert.ok(prompt.startsWith(custom));
  assert.match(prompt, /questions and uncertainty/iu);
  for (const system of [cleanupSystemPrompt(), prompt]) {
    assert.match(system, /number distinct (?:parallel points|tasks)/iu);
    assert.match(system, /blank line/iu);
  }
});

test("literal or standalone formatting words remain part of the dictated message", () => {
  for (const text of ['请不要分条。', '他写了“不要分条。”', 'Keep the words "use bullet points".']) {
    assert.deepEqual(splitLayoutDirection(text), { text, format: null });
  }
  assert.deepEqual(splitLayoutDirection("导出为 PDF。写成一个自然段，不要分条。"), { text: "导出为 PDF。", format: "prose" });
});

test("named Agent handoffs allow Markdown only when the dictated draft is explicitly for the Agent", () => {
  for (const input of [
    "请把这段话整理后发给 Claude Code。",
    "请整理成给 Codex 的提示词。",
    "这是给 Cursor Agent 的任务说明。",
    "Draft a prompt for Codex.",
  ]) assert.equal(dictationUsesMarkdown(input), true, input);
  for (const input of [
    "我想使用 Claude Code 构建软件。",
    "Cursor 和 Codex 的输入框都能粘贴吗？",
    "我昨天把这段话发给 Codex。",
    "他说「把这段发给 Codex」，我还没发。",
    "把这段发给 Codex，但使用纯文本。",
    "这是给 ClaudeCloud 的指令。",
  ]) assert.equal(dictationUsesMarkdown(input), false, input);
});

test("only the cursor context rides in the addendum", () => {
  const prompt = systemPromptFor({ fieldContext: { windowTitle: "New Message", before: "Hi Emma,", after: "" } });
  const [base, addendum] = prompt.split(HARNESS_ADDENDUM_MARKER);
  assert.equal(base.trimEnd(), CLEANUP_PROMPT);
  assert.match(addendum, /Window title: "New Message"/);
  assert.match(addendum, /Text before the cursor: "Hi Emma,"/);
  assert.doesNotMatch(addendum, /Selected text|Text after the cursor|dictionary|spelled/i);
});

test("the user message has the shape the examples use", () => {
  assert.deepEqual(JSON.parse(buildUserMessage({ rawText: "你好" })), { raw_asr_transcript: "你好" });
});

test("translation uses the maintainer's prompt and user template, in batches of 8 paragraphs", () => {
  const prompt = directTranslatePrompt("en");
  assert.match(prompt, /^Translate academic and research content into English using/);
  assert.match(prompt, /Smith et al\. \(2021\)`; translate only the surrounding prose\./);
  assert.doesNotMatch(prompt, /\{\{|"status"|# Profile/);
  assert.equal(translateUserMessage("zh", "Hello"), "Translate to 中文（简体中文）:\n\nHello");
  assert.deepEqual(translateBatches("a\n\nb"), ["a\n\nb"]);
  assert.equal(translateBatches(Array.from({ length: 17 }, (_, i) => "p" + i).join("\n")).length, 3);
});

test("the description is learned from corrections and intentions only", () => {
  assert.equal(profileMessage([]), "");
  assert.equal(profileMessage([{ text: "正文" }]), "");
  const message = profileMessage([{ corrections: [{ from: "哭达", to: "CUDA" }], intention: "修复显存溢出", text: "不应出现" }]);
  assert.match(message, /哭达 → CUDA/);
  assert.match(message, /修复显存溢出/);
  assert.doesNotMatch(message, /不应出现/);
  assert.match(PROFILE_PROMPT, /1000/);
  assert.equal(Array.from(readProfile("x".repeat(1500))).length, PROFILE_LIMIT);
  assert.equal(readProfile("  一段\n描述  "), "一段 描述");
});

test("a prompt saved in Settings replaces the default; empty means the default", () => {
  assert.equal(directTranslatePrompt("en", "Into {{to}}, plainly."), "Into English, plainly.");
  assert.equal(directTranslatePrompt("en", "  "), directTranslatePrompt("en"));
});

test("the Mac app's default prompt is the service's", () => {
  const swift = readFileSync(new URL("../../apps/macos/Sources/Settings.swift", import.meta.url), "utf8");
  assert.ok(swift.includes(JSON.stringify(TRANSLATE_PROMPT)));
});

test("paragraph spacing preserves enumerations, quotations and explicit bullet lists", async () => {
  const { spaceDictationParagraphs } = await import("../lib/dictation-format.js");
  assert.equal(spaceDictationParagraphs("目标一致。\n不过期限变了。"), "目标一致。\n\n不过期限变了。");
  assert.equal(spaceDictationParagraphs("三个功能：1. 上传；2. 纠错；3. 保存"), "三个功能：\n\n1. 上传\n\n2. 纠错\n\n3. 保存");
  assert.equal(spaceDictationParagraphs("请保留“1. 上传；2. 保存”。"), "请保留“1. 上传；2. 保存”。");
  assert.equal(spaceDictationParagraphs("• 安静\n• 能退", "bullets"), "• 安静\n• 能退");
});
