/**
 * General, first-principles notation intelligence for dictation cleanup:
 *   1. Proper-noun official English annotation (e.g. 奈飞 → 奈飞（Netflix） on first mention).
 *   2. Context-aware mathematical, physical, chemical, statistical, and algorithmic formula
 *      rendering adapted to what the destination dialog can render (LaTeX/Markdown vs Unicode).
 *
 * Zero hardcoded entity tables or formula dictionaries — delegates semantic resolution
 * to the cleanup LLM while selecting the right target rendering surface deterministically.
 *
 * @module typeleast-service/smart-notation
 */

import { detectAgentTarget } from "./effort-hint.js";
import { isChineseDominant } from "./prompts/cleanup.js";

/** Destination bundle IDs that natively render Markdown + LaTeX math or edit LaTeX source. */
const LATEX_APP_BUNDLES = new Set([
  // AI chat, agent, and research workspaces
  "com.google.antigravity", "com.antigravity.app", "antigravity",
  "com.openai.chat", "com.openai.codex",
  "com.anthropic.claudefordesktop", "com.claude-prism.desktop",
  "com.deepseek.dsh",
  "ai.opencode.desktop", "opencode",
  "com.t3tools.t3code",
  "com.todesktop.230313mzl4w4u92", // Cursor / Grok Build
  "com.anysphere.sand", // Grok Bot
  "ai.papilot.desktop",
  "com.nousresearch.hermes.setup",
  "com.exafunction.windsurf",
  "com.raycast.macos",
  "com.cherry-ai.cherrystudio", "xyz.chatboxapp.app", "ai.jan.jan",
  // Code & Markdown / Academic / LaTeX editors
  "com.microsoft.vscode", "com.microsoft.vscodeinsiders", "code", "dev.zed.zed",
  "md.obsidian", "notion.id", "abnerworks.typora", "com.electron.logseq",
  "com.lukilabs.lukiapp", "net.shinyfrog.bear", "net.cozic.joplin-desktop",
  "org.zotero.zotero", "com.linear",
  "com.electron.lark", "com.bytedance.lark", "com.yuque.app",
  "texshop", "fr.chachatelier.pierre.latexit", "com.texstudio.texstudio",
  "com.vallettaventures.texpad", "org.lyx.lyx",
]);

/** Destination bundle IDs that display plain/rich text without rendering `$...$` LaTeX syntax. */
const PLAIN_TEXT_APP_BUNDLES = new Set([
  "com.tencent.xinwechat", "com.tencent.qq", "com.alibaba.dingtalkmac", "com.tencent.weworkmac",
  "com.apple.mobilesms", "com.apple.mail", "com.apple.notes", "com.apple.textedit",
  "com.tinyspeck.slackmacgap", "com.hnc.discord", "ru.keepcoder.telegram", "net.whatsapp.whatsapp",
  "com.apple.iwork.pages", "com.apple.iwork.keynote", "com.apple.iwork.numbers",
  "com.microsoft.word", "com.microsoft.excel", "com.microsoft.powerpoint",
  "com.apple.finder",
]);

const BROWSER_BUNDLES = new Set([
  "com.apple.safari", "com.apple.safaritechnologypreview", "org.mozilla.firefox", "org.chromium.chromium",
  "com.google.chrome", "com.google.chrome.beta", "com.google.chrome.canary", "com.microsoft.edgemac",
  "com.microsoft.edgemac.beta", "com.microsoft.edgemac.dev", "com.brave.browser", "company.thebrowser.browser",
  "com.vivaldi.vivaldi", "com.operasoftware.opera", "chrome", "msedge", "firefox", "brave", "vivaldi", "opera",
]);

const PLAIN_BROWSER_TITLES = /\b(?:gmail|outlook|mail\.google|qq\s*邮箱|网易邮箱|微信网页版|web\s*whatsapp|telegram\s*web)\b/iu;

const EXPLICIT_LATEX_REQUEST = /(?:用|使用|写成|输出为?|转为?)\s*(?:latex|tex|markdown\s*公式)|\b(?:use|in|as|format\s+as)\s+latex\b/iu;
const EXPLICIT_PLAIN_MATH_REQUEST = /(?:不要|别|不用|禁止)[^。！？，,.!\n]{0,12}(?:latex|tex|\$)|\b(?:no|without|don't\s+use)\s+latex\b/iu;
const CURSOR_HAS_LATEX = /\$\$[\s\S]+?\$\$|\\\(|\\\[|\\(?:frac|sqrt|Delta|alpha|beta|gamma|sigma|lambda|omega|theta|sum|int|partial|nabla|infty|times|cdot|leq|geq|neq|approx|begin\{|documentclass)\b/u;

/**
 * Decide which formula notation the destination dialog can directly display:
 *   - "latex-markdown": inline `$...$` and display `$$...$$` (AI tools, Markdown/LaTeX editors, web dialogs)
 *   - "unicode-math":   clean Unicode symbols (`Δt`, `E = mc²`, `CO₂`) for plain-text IM / email / notes apps
 */
export function detectFormulaSurface({ appHint = "", windowTitle = "", fieldContext = null, rawText = "", markdown = false } = {}) {
  const source = String(rawText ?? "");
  if (EXPLICIT_PLAIN_MATH_REQUEST.test(source)) return "unicode-math";
  if (markdown || EXPLICIT_LATEX_REQUEST.test(source)) return "latex-markdown";

  const nearby = [fieldContext?.before, fieldContext?.selected, fieldContext?.after].filter(Boolean).join("\n");
  if (nearby && CURSOR_HAS_LATEX.test(nearby)) return "latex-markdown";

  const title = String(windowTitle || fieldContext?.windowTitle || "").trim();
  if (/\.(?:tex|md|mdx|rmd|qmd|ipynb)\b|\b(?:overleaf|latex|katex|mathjax|jupyter|colab|notion|obsidian|typora|chatgpt|claude|gemini|deepseek|perplexity|kimi|grok|github|gitlab|antigravity|opencode|codex|cursor)\b/iu.test(title)) {
    return "latex-markdown";
  }

  if (detectAgentTarget(appHint, title)) return "latex-markdown";

  const app = String(appHint ?? "").trim().toLowerCase();
  if (LATEX_APP_BUNDLES.has(app)) return "latex-markdown";
  if (PLAIN_TEXT_APP_BUNDLES.has(app)) return "unicode-math";
  if (BROWSER_BUNDLES.has(app)) {
    return PLAIN_BROWSER_TITLES.test(title) ? "unicode-math" : "latex-markdown";
  }
  return "latex-markdown";
}

/**
 * Build the general proper-noun + formula addendum appended to the cleanup system prompt.
 */
export function smartNotationAddendum({ rawText = "", appHint = "", windowTitle = "", fieldContext = null, markdown = false, compactOnDevice = false } = {}) {
  const surface = detectFormulaSurface({ appHint, windowTitle, fieldContext, rawText, markdown });
  const zh = isChineseDominant(rawText);

  if (zh) {
    const nounRule = compactOnDevice
      ? "专有名词：中文口述提及公认有唯一官方英文名的外国品牌/公司/产品/机构/模型/学术概念或外文人名译名且原话未说英文时，首次出现紧跟中文括号标注（如“奈飞（Netflix）”），后续不重复；中文原生词、已说英文或不确定的绝不标注，多义词须按语境判断。"
      : "专有名词标注：当中文口述中出现有公认唯一官方英文/外文名称的外国品牌、公司、产品、技术或模型、学术机构、期刊、定理/专业概念或外文人名译名，且原话仅说出中文译名、尚未出现对应英文时，在全文首次出现处紧跟中文括号标注其准确官方英文名（例如“奈飞（Netflix）”“英伟达（NVIDIA）”“贝叶斯定理（Bayes' theorem）”），同一段话后续重复提及不再重复标注。中文原生实体、普通日常词、原话已直接说出英文或对应关系不确定时绝不强加；遇到一词多义（如“苹果”“亚马逊”“特斯拉”“双子座”）须结合语境判断，仅在确指专有名词时标注。";

    const formulaRule = surface === "latex-markdown"
      ? (compactOnDevice
          ? "公式：当前输入框支持 LaTeX 渲染。口述数学/物理/化学/统计/复杂度符号或方程（非普通数字、日期、金额、版本号）直接写成标准 LaTeX：行内用 `$...$`（如 `$\\Delta t$`），独立完整方程用 `$$...$$`。只转写表达，不求解推导。"
          : "公式渲染：当前输入框支持 LaTeX/Markdown 数学渲染。当说话人口述数学、物理、化学、统计或算法复杂度等符号、变量或公式表达式（如希腊字母、上下标、分式、根号、微积分、极限、求和、矩阵、物理定律、化学式、显著性指标等，排除普通日常数字、日期、金额、版本号与一般百分比）时，直接渲染为可直接展示的标准 LaTeX 公式：行内符号或短表达式用 `$...$`（如 `$\\Delta t$`、`$E = mc^2$`、`$p < 0.05$`、`$O(n \\log n)$`），独立成句的完整方程或复杂公式用独立块 `$$...$$`。只忠实转写说话人口述的公式本身，绝不代为推导、化简或求解；若原话仅提及定理/公式名称而非口述表达式，则按专有名词处理而不强行展开公式。")
      : (compactOnDevice
          ? "公式：当前输入框不渲染 `$...$`。口述数学/物理/化学/统计符号或方程（非普通数字、日期、金额）直接写成清晰可读的 Unicode 数学符号（如 `Δt`、`E = mc²`、`CO₂`），不输出 `$` 和反斜杠；只转写不求解。"
          : "公式渲染：当前输入框为纯文本环境（不会渲染 `$...$` 语法）。当说话人口述数学、物理、化学、统计或算法复杂度等符号、变量或公式表达式（排除普通日常数字、日期、金额、版本号与一般百分比）时，直接渲染为清晰可读的 Unicode 数学/化学符号（如 `Δt`、`Δt = t₂ − t₁`、`E = mc²`、`α`、`β`、`√(a² + b²)`、`≤`、`≥`、`≠`、`≈`、`∞`、`CO₂`、`H₂O`），不要输出原始 `$` 或 LaTeX 反斜杠命令（除非原话明确要求 LaTeX）。只忠实转写公式本身，绝不代为推导、化简或求解。");

    const numeralRule = compactOnDevice
      ? "数字规范：数值、数量、序号、列举编号、时间与比例一律用阿拉伯数字（如 `1、2、3`、`1. 2. 3.`、`3 个`），不要写成中文“一、二、三”；仅固定成语与惯用词（如“一直”“一定”“统一”“唯一”）保留汉字。"
      : "数字规范：口述的数值、数量、序号、并列列举编号、日期、时间、比例、倍数、参数及明确提到的数字一律优先使用阿拉伯数字（如 `1、2、3`、`1. 2. 3.`、`第 1 点`、`3 个`、`20%`），不要保留或改写成中文数字“一、二、三”；仅固定成语、熟语和构词成分（如“一定”“一直”“一般”“统一”“唯一”“一方面”“一举两得”）保留汉字。";

    return `\n\n${nounRule}\n${formulaRule}\n${numeralRule}`;
  }

  const nounRuleEn = "Proper nouns: When a localized/non-English name is used for a well-established foreign brand, company, product, institution, theorem, or person whose official English name is unambiguous and not yet stated, append the official English name in parentheses on first mention only. Never annotate native terms, already-English names, or uncertain mappings, and disambiguate polysemous words from context.";
  const formulaRuleEn = surface === "latex-markdown"
    ? "Mathematical & scientific formulas: The destination renders LaTeX/Markdown math. Whenever the speaker dictates mathematical, physical, chemical, statistical, or algorithmic complexity symbols or equations (not ordinary prose numbers, dates, currency, or versions), render them directly as standard LaTeX—inline `$...$` for symbols/short expressions (e.g. `$\\Delta t$`, `$E = mc^2$`, `$p < 0.05$`, `$O(n \\log n)$`) and display `$$...$$` for standalone multi-term equations. Transcribe only what was spoken; never solve, simplify, or derive."
    : "Mathematical & scientific formulas: The destination is plain text and does not render `$...$`. Whenever the speaker dictates mathematical, physical, chemical, statistical, or complexity symbols or equations (not ordinary prose numbers, dates, currency, or versions), render them directly using clean Unicode notation (e.g. `Δt`, `E = mc²`, `α`, `≤`, `≥`, `≠`, `≈`, `CO₂`) without raw `$` or backslash commands unless the speaker explicitly asks for LaTeX. Transcribe only what was spoken; never solve or derive.";

  return `\n\n${nounRuleEn}\n${formulaRuleEn}`;
}
