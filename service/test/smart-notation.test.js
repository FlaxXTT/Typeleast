import test from "node:test";
import assert from "node:assert/strict";
import { detectFormulaSurface, smartNotationAddendum } from "../lib/smart-notation.js";
import { plainDictationText, spaceDictationParagraphs } from "../lib/dictation-format.js";
import { normalizePunctuation } from "../lib/punctuation.js";
import { VoicePolishService } from "../lib/service.js";

test("detectFormulaSurface routes AI tools, Markdown/LaTeX editors, and web dialogs to latex-markdown", () => {
  for (const input of [
    { appHint: "com.google.antigravity" },
    { appHint: "com.openai.codex" },
    { appHint: "com.anthropic.claudefordesktop" },
    { appHint: "com.claude-prism.desktop" },
    { appHint: "com.deepseek.dsh" },
    { appHint: "ai.opencode.desktop" },
    { appHint: "com.t3tools.t3code" },
    { appHint: "com.microsoft.VSCode" },
    { appHint: "md.obsidian" },
    { appHint: "notion.id" },
    { appHint: "org.zotero.zotero" },
    { appHint: "TeXShop" },
    { appHint: "fr.chachatelier.pierre.LaTeXiT" },
    { appHint: "com.google.Chrome", windowTitle: "Overleaf - Thesis" },
    { appHint: "com.google.Chrome", windowTitle: "ChatGPT" },
    { appHint: "com.apple.Notes", fieldContext: { before: "Given $\\Delta t = t_2 - t_1$, " } },
    { appHint: "com.tencent.xinWeChat", rawText: "用 LaTeX 写出德尔塔 t 等于 t2 减 t1" },
  ]) {
    assert.equal(detectFormulaSurface(input), "latex-markdown", JSON.stringify(input));
  }
});

test("detectFormulaSurface routes plain-text IM, email, and notes apps to unicode-math", () => {
  for (const input of [
    { appHint: "com.tencent.xinWeChat" },
    { appHint: "com.apple.MobileSMS" },
    { appHint: "com.apple.mail" },
    { appHint: "com.apple.Notes" },
    { appHint: "com.tinyspeck.slackmacgap" },
    { appHint: "com.microsoft.Word" },
    { appHint: "com.google.Chrome", windowTitle: "Inbox - Gmail - Google Chrome" },
    { appHint: "com.google.antigravity", rawText: "德尔塔 t，不要用 LaTeX" },
  ]) {
    assert.equal(detectFormulaSurface(input), "unicode-math", JSON.stringify(input));
  }
});

test("smartNotationAddendum instructs both first-mention proper-noun annotation and surface-appropriate formulas", () => {
  const zhLatex = smartNotationAddendum({ rawText: "奈飞的财报显示德尔塔 t 变小了。", appHint: "com.google.antigravity" });
  assert.match(zhLatex, /专有名词标注/);
  assert.match(zhLatex, /首次出现/);
  assert.match(zhLatex, /标准 LaTeX/);
  assert.match(zhLatex, /不代为推导/);
  assert.match(zhLatex, /阿拉伯数字/);

  const zhUnicode = smartNotationAddendum({ rawText: "奈飞的财报显示德尔塔 t 变小了。", appHint: "com.tencent.xinWeChat" });
  assert.match(zhUnicode, /专有名词标注/);
  assert.match(zhUnicode, /Unicode/);
  assert.match(zhUnicode, /不要输出原始/);

  const enLatex = smartNotationAddendum({ rawText: "Let delta t equal t2 minus t1.", appHint: "com.openai.chat" });
  assert.match(enLatex, /Proper nouns:/);
  assert.match(enLatex, /standard LaTeX/);
});

test("post-processing preserves inline and display LaTeX math without mangling subscripts, operators, or currency", () => {
  const inline = "奈飞（Netflix）的时间间隔 $\\Delta t = t_2 - t_1$ 且 $x_1 + x_2 = a * b * c$。";
  assert.equal(normalizePunctuation(inline), inline);
  assert.equal(plainDictationText(inline, "奈飞的时间间隔德尔塔 t"), inline);

  const mixedMarkdownAndMath = "这是**重点**，变量 $x_1 + x_2$ 满足 _注意_ 条件。";
  assert.equal(
    plainDictationText(mixedMarkdownAndMath, "这是重点变量 x1 加 x2 满足注意条件"),
    "这是重点，变量 $x_1 + x_2$ 满足 注意 条件。",
  );

  const multilineBlock = "公式如下：\n$$\n\\Delta t = t_2 - t_1\nF = ma\n$$\n以上是推导前提。";
  assert.equal(plainDictationText(multilineBlock, "公式如下"), multilineBlock);
  assert.equal(
    spaceDictationParagraphs(multilineBlock),
    "公式如下：\n\n$$\n\\Delta t = t_2 - t_1\nF = ma\n$$\n\n以上是推导前提。",
  );

  // Currency spans like "$10 to $20" must not be treated as LaTeX math literals.
  const currency = "价格从 $10 到 $20，请确认_尽快_回复。";
  assert.equal(
    plainDictationText(currency, "价格从 10 美元到 20 美元请确认尽快回复"),
    "价格从 $10 到 $20，请确认尽快回复。",
  );
});

test("VoicePolishService passes smart-notation instructions and preserves LaTeX + proper-noun output end-to-end", async (t) => {
  const service = new VoicePolishService({ config: { deepSeekIntentReview: true } });
  const expected = "我刚看了奈飞（Netflix）的财报，响应间隔 $\\Delta t = t_2 - t_1$ 明显缩短，而且 $x_1 + x_2$ 更稳定。";
  const calls = [];
  t.mock.method(service, "complete", async (options) => {
    calls.push(options);
    if (calls.length === 1) {
      return { text: JSON.stringify({ text: expected }), attempts: 1 };
    }
    return { text: JSON.stringify({ aside: "", aside_still_in_draft: false, decision: "keep" }), attempts: 1 };
  });

  const result = await service.polish({
    rawText: "我刚看了奈飞的财报，响应间隔德尔塔 t 等于 t2 减 t1 明显缩短，而且 x1 加 x2 更稳定。",
    appHint: "com.google.antigravity",
    llm: { baseURL: "https://api.deepseek.com", model: "deepseek-flash", apiKey: "test-key" },
  });

  assert.equal(result.fallback, false);
  assert.equal(result.text, expected);
  assert.equal(calls.length, 2);
  assert.match(calls[0].system, /专有名词标注/);
  assert.match(calls[0].system, /标准 LaTeX/);
  assert.match(calls[1].system, /合规格式转换/);
});
