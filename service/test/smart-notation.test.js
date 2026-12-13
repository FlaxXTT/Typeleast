import test from "node:test";
import assert from "node:assert/strict";
import {
  detectFormulaSurface,
  latexExprToUnicode,
  normalizeUnicodeMathOutput,
  smartNotationAddendum,
} from "../lib/smart-notation.js";
import { plainDictationText, spaceDictationParagraphs } from "../lib/dictation-format.js";
import { normalizePunctuation } from "../lib/punctuation.js";
import { VoicePolishService } from "../lib/service.js";

test("detectFormulaSurface defaults to unicode-math across all apps and only uses latex-markdown on explicit request", () => {
  for (const input of [
    { appHint: "com.google.antigravity" },
    { appHint: "com.openai.codex" },
    { appHint: "com.anthropic.claudefordesktop" },
    { appHint: "com.microsoft.VSCode" },
    { appHint: "md.obsidian" },
    { appHint: "notion.id" },
    { appHint: "TeXShop" },
    { appHint: "com.google.Chrome", windowTitle: "Overleaf - Thesis" },
    { appHint: "com.google.Chrome", windowTitle: "ChatGPT" },
    { appHint: "com.apple.Notes", fieldContext: { before: "Given $\\Delta t = t_2 - t_1$, " } },
    { appHint: "com.tencent.xinWeChat" },
    { appHint: "com.google.antigravity", markdown: true, rawText: "用 Markdown 整理，德尔塔 t 等于 t2 减 t1" },
    { appHint: "com.google.antigravity", rawText: "德尔塔 t，不要用 LaTeX 格式" },
  ]) {
    assert.equal(detectFormulaSurface(input), "unicode-math", JSON.stringify(input));
  }

  for (const input of [
    { appHint: "com.tencent.xinWeChat", rawText: "用 LaTeX 写出德尔塔 t 等于 t2 减 t1" },
    { appHint: "com.google.antigravity", rawText: "把质能方程输出为 LaTeX" },
    { appHint: "com.apple.Notes", rawText: "给我 LaTeX 格式的偏导数" },
    { appHint: "com.openai.chat", rawText: "Write delta t in LaTeX." },
  ]) {
    assert.equal(detectFormulaSurface(input), "latex-markdown", JSON.stringify(input));
  }
});

test("smartNotationAddendum defaults to Unicode math symbols and switches to LaTeX only when explicitly asked", () => {
  const zhDefault = smartNotationAddendum({ rawText: "奈飞的财报显示德尔塔 t 变小了。", appHint: "com.google.antigravity" });
  assert.match(zhDefault, /专有名词标注/);
  assert.match(zhDefault, /首次出现/);
  assert.match(zhDefault, /Unicode 数学/);
  assert.match(zhDefault, /严禁输出未编译的 LaTeX/);
  assert.match(zhDefault, /不代为推导/);
  assert.match(zhDefault, /阿拉伯数字/);

  const zhExplicitLatex = smartNotationAddendum({ rawText: "用 LaTeX 写出德尔塔 t 等于 t2 减 t1。", appHint: "com.google.antigravity" });
  assert.match(zhExplicitLatex, /标准 LaTeX/);

  const enDefault = smartNotationAddendum({ rawText: "Let delta t equal t2 minus t1.", appHint: "com.openai.chat" });
  assert.match(enDefault, /Proper nouns:/);
  assert.match(enDefault, /Unicode mathematical/);
  assert.match(enDefault, /Never output uncompiled LaTeX/);

  const enExplicitLatex = smartNotationAddendum({ rawText: "Write delta t in LaTeX.", appHint: "com.openai.chat" });
  assert.match(enExplicitLatex, /standard LaTeX/);
});

test("latexExprToUnicode and normalizeUnicodeMathOutput convert accidental LaTeX into clean Unicode symbols", () => {
  assert.equal(latexExprToUnicode("\\Delta t"), "Δt");
  assert.equal(latexExprToUnicode("\\Delta t = t_2 - t_1"), "Δt = t₂ - t₁");
  assert.equal(latexExprToUnicode("E = mc^2"), "E = mc²");
  assert.equal(latexExprToUnicode("x_1^2 + x_2^2"), "x₁² + x₂²");
  assert.equal(latexExprToUnicode("\\alpha \\le \\beta"), "α ≤ β");
  assert.equal(latexExprToUnicode("\\frac{\\partial f}{\\partial t}"), "∂f/∂t");
  assert.equal(latexExprToUnicode("\\frac{a + b}{c + d}"), "(a + b)/(c + d)");
  assert.equal(latexExprToUnicode("\\sqrt{a^2 + b^2}"), "√(a² + b²)");
  assert.equal(latexExprToUnicode("\\mathrm{CO}_2"), "CO₂");
  assert.equal(latexExprToUnicode("\\sum_{i=1}^{n} x_i"), "∑ᵢ₌₁ⁿ xᵢ");
  assert.equal(latexExprToUnicode("x \\in \\mathbb{R}^n"), "x ∈ ℝⁿ");
  assert.equal(latexExprToUnicode("2 \\times 10^{-3}"), "2 × 10⁻³");
  assert.equal(latexExprToUnicode("O(n \\log n)"), "O(n log n)");

  const mixed = "时间间隔 $\\Delta t = t_2 - t_1$，能量 $E = mc^2$，代码 `$a^2$` 和价格从 $10 到 $20 保持不变。";
  assert.equal(
    normalizeUnicodeMathOutput(mixed, "时间间隔德尔塔 t 等于 t2 减 t1，能量 E 等于 mc 平方"),
    "时间间隔 Δt = t₂ - t₁，能量 E = mc²，代码 `$a^2$` 和价格从 $10 到 $20 保持不变。",
  );

  // Verbatim LaTeX already typed in rawText stays untouched.
  assert.equal(
    normalizeUnicodeMathOutput("原文是 $\\Delta t$。", "原文是 $\\Delta t$。"),
    "原文是 $\\Delta t$。",
  );
});

test("post-processing preserves explicit LaTeX math without mangling subscripts, operators, or currency", () => {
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

  const currency = "价格从 $10 到 $20，请确认_尽快_回复。";
  assert.equal(
    plainDictationText(currency, "价格从 10 美元到 20 美元请确认尽快回复"),
    "价格从 $10 到 $20，请确认尽快回复。",
  );
});

test("VoicePolishService defaults to Unicode math symbols and auto-converts accidental LaTeX from the LLM", async (t) => {
  const service = new VoicePolishService({ config: { deepSeekIntentReview: true } });
  const calls = [];
  t.mock.method(service, "complete", async (options) => {
    calls.push(options);
    if (calls.length === 1) {
      // Simulate an LLM slipping back into uncompiled LaTeX despite Unicode instructions.
      return {
        text: JSON.stringify({
          text: "我刚看了奈飞（Netflix）的财报，响应间隔 $\\Delta t = t_2 - t_1$ 明显缩短，而且 $E = mc^2$ 与 $\\alpha \\le \\beta$ 都成立。",
        }),
        attempts: 1,
      };
    }
    return { text: JSON.stringify({ aside: "", aside_still_in_draft: false, decision: "keep" }), attempts: 1 };
  });

  const result = await service.polish({
    rawText: "我刚看了奈飞的财报，响应间隔德尔塔 t 等于 t2 减 t1 明显缩短，而且 E 等于 m c 平方与阿尔法小于等于贝塔都成立。",
    appHint: "com.google.antigravity",
    llm: { baseURL: "https://api.deepseek.com", model: "deepseek-flash", apiKey: "test-key" },
  });

  assert.equal(result.fallback, false);
  assert.equal(
    result.text,
    "我刚看了奈飞（Netflix）的财报，响应间隔 Δt = t₂ - t₁ 明显缩短，而且 E = mc² 与 α ≤ β 都成立。",
  );
  assert.equal(calls.length, 2);
  assert.match(calls[0].system, /专有名词标注/);
  assert.match(calls[0].system, /Unicode 数学/);
  assert.match(calls[1].system, /Unicode 数学特殊字符/);
});

test("VoicePolishService preserves LaTeX output when the speaker explicitly requests LaTeX", async (t) => {
  const service = new VoicePolishService({ config: { deepSeekIntentReview: false } });
  const expected = "时间间隔为 $\\Delta t = t_2 - t_1$。";
  const calls = [];
  t.mock.method(service, "complete", async (options) => {
    calls.push(options);
    return { text: JSON.stringify({ text: expected }), attempts: 1 };
  });

  const result = await service.polish({
    rawText: "用 LaTeX 写出时间间隔为德尔塔 t 等于 t2 减 t1。",
    appHint: "com.google.antigravity",
    llm: { baseURL: "https://api.deepseek.com", model: "deepseek-flash", apiKey: "test-key" },
  });

  assert.equal(result.fallback, false);
  assert.equal(result.text, expected);
  assert.match(calls[0].system, /标准 LaTeX/);
});
