/**
 * General, first-principles notation intelligence for dictation cleanup:
 *   1. Proper-noun official English annotation (e.g. 奈飞 → 奈飞（Netflix） on first mention).
 *   2. Direct, paste-ready Unicode mathematical/scientific symbols by default everywhere
 *      (e.g. Δt, E = mc², x₁² + x₂², α ≤ β, ∂f/∂t, CO₂), switching to LaTeX source
 *      (`$...$` / `$$...$$`) only when the speaker explicitly requests LaTeX.
 *   3. Arabic numeral preference for spoken values, quantities, ordinals, and lists.
 *
 * Zero hardcoded entity tables or formula dictionaries — delegates semantic resolution
 * to the cleanup LLM while enforcing Unicode output deterministically as a safety net.
 *
 * @module typeleast-service/smart-notation
 */

import { isChineseDominant } from "./prompts/cleanup.js";

const EXPLICIT_LATEX_REQUEST = /(?:(?:用|使用|写成|输出(?:为|成)?|转(?:为|成)?|按|以|给我)\s*(?:latex|tex|markdown\s*公式)|(?:latex|tex)\s*(?:格式|源码|代码|语法|公式))|\b(?:use|in|as|format\s+as|output\s+(?:in|as))\s+latex\b/iu;
const EXPLICIT_PLAIN_MATH_REQUEST = /(?:不要|别|不用|禁止)[^。！？，,.!\n]{0,12}(?:latex|tex|\$)|\b(?:no|without|don't\s+use)\s+latex\b/iu;

/**
 * Decide formula rendering mode:
 *   - "unicode-math" (default everywhere): directly readable Unicode symbols (`Δt`, `E = mc²`, `CO₂`)
 *   - "latex-markdown": only when the speaker explicitly requests LaTeX source notation
 */
export function detectFormulaSurface({ rawText = "" } = {}) {
  const source = String(rawText ?? "");
  if (EXPLICIT_PLAIN_MATH_REQUEST.test(source)) return "unicode-math";
  if (EXPLICIT_LATEX_REQUEST.test(source)) return "latex-markdown";
  return "unicode-math";
}

/**
 * Build the general proper-noun + formula + numeral addendum appended to the cleanup system prompt.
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
          ? "公式：说话人明确要求 LaTeX。口述数学/物理/化学/统计/复杂度符号或方程（非普通数字、日期、金额、版本号）写成标准 LaTeX：行内用 `$...$`（如 `$\\Delta t$`），独立完整方程用 `$$...$$`。只转写表达，不求解推导。"
          : "公式渲染：说话人明确要求输出 LaTeX。当说话人口述数学、物理、化学、统计或算法复杂度等符号、变量或公式表达式（排除普通日常数字、日期、金额、版本号与一般百分比）时，输出标准 LaTeX 公式：行内符号或短表达式用 `$...$`（如 `$\\Delta t$`、`$E = mc^2$`、`$p < 0.05$`、`$O(n \\log n)$`），独立成句的完整方程或复杂公式用独立块 `$$...$$`。只忠实转写公式本身，绝不代为推导、化简或求解。")
      : (compactOnDevice
          ? "公式：口述数学/物理/化学/统计/复杂度符号或方程（非普通数字、日期、金额、版本号）必须直接输出肉眼可读的 Unicode 数学特殊字符（如 `Δt`、`E = mc²`、`x₁² + x₂²`、`α ≤ β`、`∂f/∂t`、`CO₂`），严禁输出 `$`、反斜杠命令（如 `\\Delta`）或 `^`、`_` 源码；只转写不求解。"
          : "公式渲染：当说话人口述数学、物理、化学、统计或算法复杂度等符号、变量或公式表达式（如希腊字母、上下标、幂次、分式、根号、微积分、求和、物理定律、化学式、不等关系、集合符号等，排除普通日常数字、日期、金额、版本号与一般百分比）时，必须直接输出可直接粘贴、肉眼立即可读的 Unicode 数学/科学特殊字符（例如 `Δt`、`Δt = t₂ - t₁`、`E = mc²`、`x₁² + x₂²`、`α ≤ β`、`∂f/∂t`、`√(a² + b²)`、`∑ᵢ₌₁ⁿ xᵢ`、`CO₂`、`H₂O`、`× ÷ ± ≈ ≠ ≤ ≥ ∞ ∂ ∇ → ∈ ℝ`；复杂分式写成紧凑可读形式如 `(a + b)/(c + d)`）。严禁输出未编译的 LaTeX 源码（不要输出 `$...$`、`$$...$$`、`\\(...)`、反斜杠命令如 `\\Delta`、`\\frac` 或裸 `^2`、`_1`）。只忠实转写公式本身，绝不代为推导、化简或求解；若原话仅提及定理/公式名称而非口述表达式，则按专有名词处理而不强行展开公式。");

    const numeralRule = compactOnDevice
      ? "数字规范：数值、数量、序号、列举编号、时间与比例一律用阿拉伯数字（如 `1、2、3`、`1. 2. 3.`、`3 个`），不要写成中文“一、二、三”；仅固定成语与惯用词（如“一直”“一定”“统一”“唯一”）保留汉字。"
      : "数字规范：口述的数值、数量、序号、并列列举编号、日期、时间、比例、倍数、参数及明确提到的数字一律优先使用阿拉伯数字（如 `1、2、3`、`1. 2. 3.`、`第 1 点`、`3 个`、`20%`），不要保留或改写成中文数字“一、二、三”；仅固定成语、熟语和构词成分（如“一定”“一直”“一般”“统一”“唯一”“一方面”“一举两得”）保留汉字。";

    return `\n\n${nounRule}\n${formulaRule}\n${numeralRule}`;
  }

  const nounRuleEn = "Proper nouns: When a localized/non-English name is used for a well-established foreign brand, company, product, institution, theorem, or person whose official English name is unambiguous and not yet stated, append the official English name in parentheses on first mention only. Never annotate native terms, already-English names, or uncertain mappings, and disambiguate polysemous words from context.";
  const formulaRuleEn = surface === "latex-markdown"
    ? "Mathematical & scientific formulas: The speaker explicitly requested LaTeX. Render dictated mathematical, physical, chemical, statistical, or algorithmic complexity symbols or equations (not ordinary prose numbers, dates, currency, or versions) as standard LaTeX—inline `$...$` for symbols/short expressions (e.g. `$\\Delta t$`, `$E = mc^2$`) and display `$$...$$` for standalone multi-term equations. Transcribe only what was spoken; never solve, simplify, or derive."
    : "Mathematical & scientific formulas: Whenever the speaker dictates mathematical, physical, chemical, statistical, or complexity symbols or equations (not ordinary prose numbers, dates, currency, or versions), render them directly using paste-ready, human-readable Unicode mathematical and scientific characters (e.g. `Δt`, `E = mc²`, `x₁² + x₂²`, `α ≤ β`, `∂f/∂t`, `√(a² + b²)`, `CO₂`, `H₂O`, `× ÷ ± ≈ ≠ ≤ ≥ ∞ ∂ ∇ → ∈ ℝ`; compact readable fractions like `(a + b)/(c + d)`). Never output uncompiled LaTeX source (`$...$`, `$$...$$`, `\\(...)`, backslash commands like `\\Delta`, or raw `^2`/`_1`). Transcribe only what was spoken; never solve or derive.";

  return `\n\n${nounRuleEn}\n${formulaRuleEn}`;
}

// ---------------------------------------------------------------------------
// Deterministic LaTeX-to-Unicode safety net
// ---------------------------------------------------------------------------
// Even when instructed to emit Unicode math directly, LLMs occasionally emit
// delimited LaTeX (`$\Delta t$`, `$E = mc^2$`). When the active mode is
// "unicode-math", convert generated LaTeX spans into readable Unicode symbols
// while leaving code spans, currency (`$10 to $20`), and literal source intact.

const SUPERSCRIPT_MAP = {
  "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴",
  "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
  "+": "⁺", "-": "⁻", "−": "⁻", "=": "⁼", "(": "⁽", ")": "⁾",
  "a": "ᵃ", "b": "ᵇ", "c": "ᶜ", "d": "ᵈ", "e": "ᵉ", "f": "ᶠ",
  "g": "ᵍ", "h": "ʰ", "i": "ⁱ", "j": "ʲ", "k": "ᵏ", "l": "ˡ",
  "m": "ᵐ", "n": "ⁿ", "o": "ᵒ", "p": "ᵖ", "r": "ʳ", "s": "ˢ",
  "t": "ᵗ", "u": "ᵘ", "v": "ᵛ", "w": "ʷ", "x": "ˣ", "y": "ʸ", "z": "ᶻ",
  "T": "ᵀ",
};

const SUBSCRIPT_MAP = {
  "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄",
  "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉",
  "+": "₊", "-": "₋", "−": "₋", "=": "₌", "(": "₍", ")": "₎",
  "a": "ₐ", "e": "ₑ", "h": "ₕ", "i": "ᵢ", "j": "ⱼ", "k": "ₖ",
  "l": "ₗ", "m": "ₘ", "n": "ₙ", "o": "ₒ", "p": "ₚ", "r": "ᵣ",
  "s": "ₛ", "t": "ₜ", "u": "ᵤ", "v": "ᵥ", "x": "ₓ",
};

const BLACKBOARD_BOLD = {
  R: "ℝ", Z: "ℤ", N: "ℕ", Q: "ℚ", C: "ℂ", E: "𝔼", P: "ℙ", H: "ℍ",
};

/** Symbols that attach tightly to a following variable (e.g. `\Delta t` → `Δt`, `\partial f` → `∂f`). */
const TIGHT_PREFIX_SYMBOLS = {
  alpha: "α", beta: "β", gamma: "γ", delta: "δ", epsilon: "ε", varepsilon: "ε",
  zeta: "ζ", eta: "η", theta: "θ", vartheta: "ϑ", iota: "ι", kappa: "κ",
  lambda: "λ", mu: "μ", nu: "ν", xi: "ξ", pi: "π", varpi: "ϖ",
  rho: "ρ", varrho: "ϱ", sigma: "σ", varsigma: "ς", tau: "τ", upsilon: "υ",
  phi: "φ", varphi: "φ", chi: "χ", psi: "ψ", omega: "ω",
  Gamma: "Γ", Delta: "Δ", Theta: "Θ", Lambda: "Λ", Xi: "Ξ",
  Pi: "Π", Sigma: "Σ", Upsilon: "Υ", Phi: "Φ", Psi: "Ψ", Omega: "Ω",
  partial: "∂", nabla: "∇",
};

const SYMBOL_COMMANDS = {
  ...TIGHT_PREFIX_SYMBOLS,
  times: "×", div: "÷", pm: "±", mp: "∓", cdot: "·", ast: "∗", star: "⋆", circ: "∘", bullet: "•",
  le: "≤", leq: "≤", ge: "≥", geq: "≥", ne: "≠", neq: "≠",
  approx: "≈", equiv: "≡", sim: "∼", simeq: "≃", cong: "≅", propto: "∝", ll: "≪", gg: "≫",
  infty: "∞", sum: "∑", prod: "∏", int: "∫", iint: "∬", iiint: "∭", oint: "∮",
  to: "→", rightarrow: "→", leftarrow: "←", leftrightarrow: "↔",
  Rightarrow: "⇒", Leftarrow: "⇐", Leftrightarrow: "⇔", implies: "⇒", iff: "⇔", mapsto: "↦",
  uparrow: "↑", downarrow: "↓",
  in: "∈", notin: "∉", ni: "∋", subset: "⊂", supset: "⊃", subseteq: "⊆", supseteq: "⊇",
  cup: "∪", cap: "∩", emptyset: "∅", varnothing: "∅",
  forall: "∀", exists: "∃", neg: "¬", lnot: "¬", land: "∧", wedge: "∧", lor: "∨", vee: "∨",
  oplus: "⊕", otimes: "⊗", perp: "⊥", parallel: "∥", angle: "∠",
  degree: "°", prime: "′", dots: "…", ldots: "…", cdots: "⋯", vdots: "⋮", ddots: "⋱",
  therefore: "∴", because: "∵", hbar: "ℏ", ell: "ℓ", Re: "ℜ", Im: "ℑ", aleph: "ℵ",
};

const FUNCTION_COMMANDS = new Set([
  "sin", "cos", "tan", "cot", "sec", "csc",
  "arcsin", "arccos", "arctan", "sinh", "cosh", "tanh",
  "log", "ln", "lg", "exp", "lim", "limsup", "liminf",
  "max", "min", "sup", "inf", "arg", "det", "dim", "gcd", "mod", "Pr", "deg", "ker", "hom",
]);

const ACCENT_COMBINING = {
  bar: "\u0304", overline: "\u0304",
  hat: "\u0302", widehat: "\u0302",
  vec: "\u20D7",
  dot: "\u0307", ddot: "\u0308",
  tilde: "\u0303", widetilde: "\u0303",
};

const WRAPPER_COMMANDS = new Set([
  "text", "textrm", "textbf", "textit", "mathrm", "mathbf", "mathit",
  "mathsf", "mathtt", "mathcal", "mathfrak", "operatorname", "boldsymbol", "rm", "bf", "it",
]);

function skipWhitespace(str, index) {
  let i = index;
  while (i < str.length && /[ \t]/.test(str[i])) i++;
  return i;
}

function readGroup(str, start, open = "{", close = "}") {
  if (str[start] !== open) return null;
  let depth = 0;
  for (let i = start; i < str.length; i++) {
    if (str[i] === "\\" && i + 1 < str.length) { i++; continue; }
    if (str[i] === open) depth++;
    else if (str[i] === close) {
      depth--;
      if (depth === 0) return { content: str.slice(start + 1, i), next: i + 1 };
    }
  }
  return null;
}

function readLatexArg(str, start) {
  const i = skipWhitespace(str, start);
  if (i >= str.length) return null;
  if (str[i] === "{") return readGroup(str, i);
  if (str[i] === "\\") {
    const m = /^\\([A-Za-z]+|.)/.exec(str.slice(i));
    if (m) return { content: m[0], next: i + m[0].length };
  }
  return { content: str[i], next: i + 1 };
}

function mapScriptChars(text, table) {
  const compact = text.replace(/\s+/g, "");
  if (!compact) return null;
  let out = "";
  for (const ch of Array.from(compact)) {
    const mapped = table[ch];
    if (!mapped) return null;
    out += mapped;
  }
  return out;
}

function isSimpleFractionPart(part, isDenominator) {
  if (!part) return true;
  if (/^\([^()]*\)$/.test(part)) return true;
  if (/[+=−≈≠≤≥<>]|\s[+-]\s|\s/.test(part)) return false;
  if (part.slice(1).includes("-")) return false;
  if (isDenominator && /[/*×·]/.test(part)) return false;
  return true;
}

function isSimpleRadicand(body) {
  return Boolean(body) && !/[\s+=−/*×÷·≈≠≤≥<>()]/.test(body) && !body.slice(1).includes("-");
}

function convertLatexSingleLine(expr) {
  let s = String(expr ?? "")
    .replace(/\\(?:begin|end)\{(?:aligned|align\*?|equation\*?|gather\*?|cases|split)\}/g, "")
    .replace(/\\(?:left|right|big|Big|bigg|Bigg|displaystyle|textstyle|scriptstyle|limits|nolimits)(?![A-Za-z])/g, "")
    .replace(/\\(?:quad|qquad|[,;: ])/g, " ")
    .replace(/\\!/g, "")
    .replace(/&/g, " ");

  // Resolve structured commands (fractions, roots, blackboard bold, accents, text wrappers).
  let resolved = "";
  for (let i = 0; i < s.length;) {
    if (s[i] === "\\") {
      const cmdMatch = /^\\([A-Za-z]+)/.exec(s.slice(i));
      if (cmdMatch) {
        const name = cmdMatch[1];
        const afterCmd = i + cmdMatch[0].length;
        if (name === "frac" || name === "dfrac" || name === "tfrac") {
          const numArg = readLatexArg(s, afterCmd);
          const denArg = numArg ? readLatexArg(s, numArg.next) : null;
          if (numArg && denArg) {
            const num = convertLatexSingleLine(numArg.content);
            const den = convertLatexSingleLine(denArg.content);
            const fmtNum = isSimpleFractionPart(num, false) ? num : `(${num})`;
            const fmtDen = isSimpleFractionPart(den, true) ? den : `(${den})`;
            resolved += `${fmtNum}/${fmtDen}`;
            i = denArg.next;
            continue;
          }
        } else if (name === "sqrt") {
          let cursor = skipWhitespace(s, afterCmd);
          let rootIndex = null;
          if (s[cursor] === "[") {
            const opt = readGroup(s, cursor, "[", "]");
            if (opt) { rootIndex = convertLatexSingleLine(opt.content); cursor = opt.next; }
          }
          const bodyArg = readLatexArg(s, cursor);
          if (bodyArg) {
            const body = convertLatexSingleLine(bodyArg.content);
            const prefix = rootIndex === "3" ? "∛"
              : rootIndex === "4" ? "∜"
              : rootIndex ? `${mapScriptChars(rootIndex, SUPERSCRIPT_MAP) ?? rootIndex}√`
              : "√";
            resolved += isSimpleRadicand(body) ? `${prefix}${body}` : `${prefix}(${body})`;
            i = bodyArg.next;
            continue;
          }
        } else if (name === "mathbb") {
          const arg = readLatexArg(s, afterCmd);
          if (arg) {
            const inner = arg.content.trim();
            resolved += Array.from(inner).map(ch => BLACKBOARD_BOLD[ch] ?? ch).join("");
            i = arg.next;
            continue;
          }
        } else if (ACCENT_COMBINING[name]) {
          const arg = readLatexArg(s, afterCmd);
          if (arg) {
            const inner = convertLatexSingleLine(arg.content);
            const chars = Array.from(inner);
            resolved += chars.length === 1 ? chars[0] + ACCENT_COMBINING[name] : inner + ACCENT_COMBINING[name];
            i = arg.next;
            continue;
          }
        } else if (WRAPPER_COMMANDS.has(name)) {
          const arg = readLatexArg(s, afterCmd);
          if (arg) {
            resolved += name === "text" || name === "textrm" ? arg.content : convertLatexSingleLine(arg.content);
            i = arg.next;
            continue;
          }
        }
      }
    }
    resolved += s[i++];
  }

  // Replace escaped punctuation and symbol/function commands.
  resolved = resolved
    .replace(/\\([%$#&_{}])/g, "$1")
    .replace(/\\([A-Za-z]+)([ \t]*)/g, (match, name, trailingSpace, offset, whole) => {
      if (TIGHT_PREFIX_SYMBOLS[name]) {
        const nextChar = whole[offset + match.length] ?? "";
        const keepSpace = trailingSpace && !/^[A-Za-z0-9(\[{_^]/.test(nextChar);
        return TIGHT_PREFIX_SYMBOLS[name] + (keepSpace ? " " : "");
      }
      if (SYMBOL_COMMANDS[name]) return SYMBOL_COMMANDS[name] + (trailingSpace ? " " : "");
      if (FUNCTION_COMMANDS.has(name)) return name + (trailingSpace ? " " : "");
      return match;
    });

  // Convert superscripts (`^`) and subscripts (`_`).
  let scripted = "";
  for (let i = 0; i < resolved.length;) {
    const ch = resolved[i];
    if (ch === "^" || ch === "_") {
      const arg = readLatexArg(resolved, i + 1);
      if (arg) {
        const inner = convertLatexSingleLine(arg.content);
        const mapped = mapScriptChars(inner, ch === "^" ? SUPERSCRIPT_MAP : SUBSCRIPT_MAP);
        if (mapped) {
          scripted += mapped;
        } else {
          const needsParens = /\s/.test(inner) || inner.length > 1;
          scripted += ch + (needsParens && !/^\([^()]*\)$/.test(inner) ? `(${inner})` : inner);
        }
        i = arg.next;
        continue;
      }
    }
    scripted += ch;
    i++;
  }

  return scripted
    .replace(/[{}]/g, "")
    .replace(/[ \t]{2,}/g, " ")
    .replace(/ ([.,;:!?)\]}])/g, "$1")
    .replace(/([(\[{]) /g, "$1")
    .trim();
}

/** Convert a LaTeX math expression (without outer delimiters) into readable Unicode math. */
export function latexExprToUnicode(expr) {
  const lines = String(expr ?? "")
    .replace(/\\\\/g, "\n")
    .split(/\r?\n/u)
    .map(line => convertLatexSingleLine(line))
    .filter(Boolean);
  return lines.join("\n");
}

const CODE_OR_MATH = /```[\s\S]*?```|`[^`\n]*`|\$\$[\s\S]+?\$\$|\\\[[\s\S]+?\\\]|\\\([^\n]+?\\\)|(?<!\\)\$(?!\s)(?:\\\$|[^$\n])+?(?<!\s)\$(?!\d)/gu;

function looksLikeCurrencySpan(inner) {
  // Reject prose between two dollar amounts such as `$10 到 $20` or `$50 and $100`.
  if (/^\d[\d.,]*\s+(?:到|至|和|与|或|比|涨到|降到|and|to|or|for|per|vs\.?)\b/iu.test(inner)) return true;
  if (/[\p{Script=Han}]/u.test(inner.replace(/\\text\{[^}]*\}/g, ""))) return true;
  return false;
}

/**
 * Convert generated LaTeX math spans (`$...$`, `$$...$$`, `\(...\)`, `\[...\]`) into
 * directly readable Unicode mathematical symbols while preserving code spans, currency,
 * and any LaTeX spans already present verbatim in `rawText`.
 */
export function normalizeUnicodeMathOutput(text, rawText = "") {
  const source = String(rawText ?? "");
  return String(text ?? "").replace(CODE_OR_MATH, (match) => {
    if (match.startsWith("`")) return match;
    if (source.includes(match)) return match;
    let inner;
    if (match.startsWith("$$") && match.endsWith("$$")) inner = match.slice(2, -2);
    else if (match.startsWith("\\[") && match.endsWith("\\]")) inner = match.slice(2, -2);
    else if (match.startsWith("\\(") && match.endsWith("\\)")) inner = match.slice(2, -2);
    else if (match.startsWith("$") && match.endsWith("$")) {
      inner = match.slice(1, -1);
      if (looksLikeCurrencySpan(inner)) return match;
    } else {
      return match;
    }
    const converted = latexExprToUnicode(inner);
    return converted || match;
  });
}
