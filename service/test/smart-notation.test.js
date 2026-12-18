import test from "node:test";
import assert from "node:assert/strict";
import {
  detectFormulaSurface,
  latexExprToUnicode,
  normalizeFormulaFormat,
  normalizeUnicodeMathOutput,
  smartNotationAddendum,
} from "../lib/smart-notation.js";
import { plainDictationText, spaceDictationParagraphs } from "../lib/dictation-format.js";
import { normalizePunctuation } from "../lib/punctuation.js";
import { VoicePolishService } from "../lib/service.js";

test("normalizeFormulaFormat and detectFormulaSurface strictly follow the configured setting without heuristic switching", () => {
  for (const value of [undefined, null, "", "unicode", "unicode-math", "unknown"]) {
    assert.equal(normalizeFormulaFormat(value), "unicode");
    assert.equal(detectFormulaSurface({ formulaFormat: value }), "unicode-math");
  }
  for (const value of ["latex", "LaTeX", "latex-markdown"]) {
    assert.equal(normalizeFormulaFormat(value), "latex");
    assert.equal(detectFormulaSurface({ formulaFormat: value }), "latex-markdown");
  }
  // Never second-guess or auto-switch based on appHint, windowTitle, or spoken text.
  assert.equal(
    detectFormulaSurface({ formulaFormat: "unicode", appHint: "com.google.antigravity", rawText: "用 LaTeX 写德尔塔 t" }),
    "unicode-math",
  );
  assert.equal(
    detectFormulaSurface({ formulaFormat: "latex", appHint: "com.tencent.xinWeChat", rawText: "德尔塔 t，不要用 LaTeX" }),
    "latex-markdown",
  );
});

test("smartNotationAddendum emits strict Unicode or LaTeX instructions matching the chosen setting", () => {
  const zhUnicode = smartNotationAddendum({ rawText: "奈飞的财报显示德尔塔 t 变小了。", formulaFormat: "unicode" });
  assert.match(zhUnicode, /专有名词标注/);
  assert.match(zhUnicode, /首次出现/);
  assert.match(zhUnicode, /Unicode 符号格式/);
  assert.match(zhUnicode, /纯文本 Unicode 数学\/科学特殊字符/);
  assert.match(zhUnicode, /忠实转写口述的公式本身/);
  assert.doesNotMatch(zhUnicode, /严禁|不要|绝不|不得/);
  assert.match(zhUnicode, /阿拉伯数字/);

  const zhLatex = smartNotationAddendum({ rawText: "奈飞的财报显示德尔塔 t 变小了。", formulaFormat: "latex" });
  assert.match(zhLatex, /LaTeX 源码格式/);
  assert.match(zhLatex, /标准 LaTeX 源码/);
  assert.doesNotMatch(zhLatex, /严禁|不要|绝不|不得/);

  const enUnicode = smartNotationAddendum({ rawText: "Let delta t equal t2 minus t1.", formulaFormat: "unicode" });
  assert.match(enUnicode, /Proper nouns:/);
  assert.match(enUnicode, /Unicode symbol format/);
  assert.match(enUnicode, /human-readable Unicode/);
  assert.doesNotMatch(enUnicode, /\bnever\b/i);

  const enLatex = smartNotationAddendum({ rawText: "Let delta t equal t2 minus t1.", formulaFormat: "latex" });
  assert.match(enLatex, /LaTeX source format/);
  assert.match(enLatex, /standard LaTeX/);
  assert.doesNotMatch(enLatex, /\bnever\b/i);

  // Ordinary prose without math/science cues omits the formula paragraph to keep the prompt lean.
  const zhProse = smartNotationAddendum({ rawText: "把明天的会议改到下午三点吧。", formulaFormat: "unicode" });
  assert.match(zhProse, /专有名词标注/);
  assert.match(zhProse, /数字规范/);
  assert.doesNotMatch(zhProse, /公式渲染/);
  const enProse = smartNotationAddendum({ rawText: "Please move tomorrow's meeting to three.", formulaFormat: "unicode" });
  assert.match(enProse, /Proper nouns:/);
  assert.doesNotMatch(enProse, /Mathematical & scientific formulas/);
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

test("post-processing preserves LaTeX math when latex mode is active without mangling subscripts, operators, or currency", () => {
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
  assert.match(calls[0].system, /Unicode 符号格式/);
  assert.match(calls[1].system, /Unicode 数学特殊字符/);
});

test("VoicePolishService strictly outputs and preserves LaTeX source when formulaFormat is latex", async (t) => {
  const service = new VoicePolishService({ config: { deepSeekIntentReview: true } });
  const expected = "时间间隔为 $\\Delta t = t_2 - t_1$，能量为 $E = mc^2$。";
  const calls = [];
  t.mock.method(service, "complete", async (options) => {
    calls.push(options);
    if (calls.length === 1) {
      return { text: JSON.stringify({ text: expected }), attempts: 1 };
    }
    return { text: JSON.stringify({ aside: "", aside_still_in_draft: false, decision: "keep" }), attempts: 1 };
  });

  const result = await service.polish({
    rawText: "时间间隔为德尔塔 t 等于 t2 减 t1，能量为 E 等于 m c 平方。",
    appHint: "com.tencent.xinWeChat",
    formulaFormat: "latex",
    llm: { baseURL: "https://api.deepseek.com", model: "deepseek-flash", apiKey: "test-key" },
  });

  assert.equal(result.fallback, false);
  assert.equal(result.text, expected);
  assert.equal(calls.length, 2);
  assert.match(calls[0].system, /LaTeX 源码格式/);
  assert.match(calls[1].system, /标准 LaTeX 源码/);
});
