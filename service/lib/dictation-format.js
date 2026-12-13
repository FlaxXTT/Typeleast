import { mapOutsideLiterals } from "./punctuation.js";

const markdownRequest = /(?:用|使用|采用|写成|输出为)\s*markdown\b|\b(?:use|format (?:it |this )?as|write (?:it |this )?in|return (?:it |this )?as)\s+markdown\b/iu;
const plainRequest = /纯文本|純文字|纯文字|(?:别|不(?:要|用|许)|禁止)[^。！？，,.!\n]{0,16}markdown\b|\b(?:plain text|no markdown|without markdown|don.t use markdown)\b/iu;
const aiHandoff = /(?:发给|發給|交给|交給|提供给|提供給|贴给|貼給)\s*(?:另一个|另一個|一个|一個|其他|下一个|下一個)\s*(?:AI|大(?:语言|語言)?模型|语言模型|語言模型)|\b(?:send|pass|give|paste|hand (?:it |this )?off)\b[^.!?\n]{0,80}\b(?:to another (?:AI|language model)|to the next (?:AI|language model))\b/iu;
const namedAgent = String.raw`(?:Claude(?:[ \t]+Code)?|Codex|Cursor(?:[ \t]+Agent)?)(?![\w-])`;
const namedAgentHandoff = new RegExp(
  String.raw`(?:^|[。！？.!?；;，,\n])\s*(?:请|請)?(?:帮我|幫我)?\s*(?:` +
  String.raw`(?:把|将|將)(?:[这這]段(?:[话話]|口述)?|[这這]份文字|我的口述)\s*` +
  String.raw`(?:整理[后後]|整理好再)?\s*(?:[发發交贴貼][给給])\s*${namedAgent}` +
  String.raw`|(?:[写寫]成|整理成|改成|生成|[这這]是)\s*(?:一[段份条條]\s*)?(?:给|給|供)\s*${namedAgent}` +
  String.raw`\s*(?:用\s*)?的\s*(?:提示[词詞]|任[务務][说說]明|指令))` +
  String.raw`|(?:^|[.!?;,\n])\s*(?:please\s+)?(?:write|draft|prepare|format|turn)\b[^.!?\n]{0,60}\b(?:prompt|task brief|instructions?)\s+for\s+${namedAgent}`,
  "iu",
);

export function dictationUsesMarkdown(source) {
  return !plainRequest.test(source) && (markdownRequest.test(source) || aiHandoff.test(source) || namedAgentHandoff.test(source));
}

const plainInstruction = "\n\nReturn paste-ready plain text in the JSON text field. Keep numbered lists and paragraphs. Omit Markdown formatting. Preserve meaningful symbols, including operators.";
const markdownInstruction = "\n\nThis request explicitly calls for Markdown or an AI handoff. Use Markdown only if it helps the requested structure.";
const spokenSymbolInstruction = " Keep typed symbols already present in the transcript. When the speaker clearly dictates a symbol to type, render the symbol instead of its name. Use ASCII for #, @ and !. Keep symbol names in ordinary discussion, preserve 或 as a conjunction, and use ∨ or || only when the mathematical or code notation is explicit. Render a clearly dictated numeric superscript with superscript digits unless the speaker requests source notation.";

export function dictationFormatInstruction(markdown) {
  return (markdown ? markdownInstruction : plainInstruction) + spokenSymbolInstruction;
}


// Only a standalone closing direction controls layout. Keep quoted directions and
// utterances consisting solely of a direction available for verbatim dictation.
export function splitLayoutDirection(source) {
  let text = source.trimEnd();
  let format = null;
  for (;;) {
    const last = /(?:^|(?<=[。！？.!?，,；;\n]))[ \t]*([^。！？.!?，,；;\n]+)[。！？.!?，,；;\n]*$/u.exec(text);
    if (!last) break;
    const clause = last[1].trim().replace(/^(?:请|請|please\s+)/iu, "");
    let requested;
    if (/^(?:不要分[条点]|别分[条点]|(?:写|整理|合并)成一(?:个自然|個自然|自然|个|個)?段|(?:use|write(?: it)? (?:as|in)) (?:a |one )?(?:single )?paragraph|no bullets)$/iu.test(clause)) requested = "prose";
    else if (/^(?:用(?:圆点|项目符号)(?:分条|列出)?|use bullet points)$/iu.test(clause)) requested = "bullets";
    else if (/^(?:不要编号|不用编号|别编号|no numbering|without numbering)$/iu.test(clause)) requested = "unnumbered";
    else break;
    format ??= requested;
    text = text.slice(0, last.index).trimEnd();
  }
  return format && /[\p{L}\p{N}]/u.test(text) ? { text, format } : { text: source, format: null };
}

// Spoken ordinals are an additional signal for repairing an explicitly numbered outline.
const spokenOrdinal = /(?:^|[，,。.!？?！；;：:\n])[ \t]*(?:第([一二12])(?=[，,、：: \t]|点|點|项|項|条|條|个|個|件|步|方面|部分|是)|([12])[.、)）](?=[ \t]+\D)|(first|second)(?=[,:]|[ \t]+point\b))/gimu;
const numberedLine = /^([ \t]*)([1-9]\d*)[.、)）][ \t]*(?=[^\d\s])/u;

export function explicitlyEnumeratesPoints(source) {
  let first = false;
  let ordered = false;
  mapOutsideLiterals(source, part => {
    for (const [, chinese, number, english] of part.matchAll(spokenOrdinal)) {
      const marker = (chinese || number || english).toLowerCase();
      if (["一", "1", "first"].includes(marker)) first = true;
      else if (first) ordered = true;
    }
    return part;
  });
  return ordered;
}

export function hasNumberedOutline(text) {
  let first = false;
  for (const line of text.split("\n")) {
    const marker = line.match(numberedLine)?.[2];
    if (marker === "1") first = true;
    else if (marker === "2" && first) return true;
  }
  return false;
}

const childLine = /^([ \t]*)[（(][a-zA-Z][）)][ \t]+(\S.*)$/u;

export function normalizeDictationSubpoints(text, source) {
  if (!hasNumberedOutline(text)) return text;
  const sourceLines = new Set(source.split(/\r?\n/u).map(line => line.trim()));
  let mainIndent;
  let childIndent;
  let index = 0;
  return text.split("\n").map(line => {
    const heading = line.match(numberedLine);
    if (heading && (mainIndent === undefined || heading[1].length <= mainIndent)) {
      mainIndent = heading[1].length;
      childIndent = undefined;
      index = 0;
      return line.trimEnd();
    }
    const child = line.match(childLine);
    if (!child || mainIndent === undefined) return line;
    const [, indent, content] = child;
    const depth = indent.length;
    childIndent ??= depth;
    if (childIndent !== depth || index >= 26) return line;
    const letter = String.fromCharCode(97 + index++);
    return sourceLines.has(line.trim()) ? line : " ".repeat(mainIndent + 3) + "(" + letter + ") " + content.trimEnd();
  }).join("\n");
}

const fenced = /^[ \t]*(?:\x60{3,}|~{3,})[^\r\n]*\r?\n([\s\S]*?)^[ \t]*(?:\x60{3,}|~{3,})[ \t]*(?=\r?$)/gmu;
const displayMathBlock = /\$\$[\s\S]+?\$\$|\\\[[\s\S]+?\\\]/gu;
const inline = /(?<!\\)\x60+([^\x60\n]+?)\x60+|\[([^\]\n]+)\]\(((?:[^()\s]|\([^()\s]*\))+)\)|https?:\/\/[^\s<>]+|\$\$[^$\n]+?\$\$|\\\[[^\n]+?\\\]|\\\([^\n]+?\\\)|(?<!\\)\$(?!\s)(?:\\\$|[^$\n])+?(?<!\s)\$(?!\d)/gu;
const emphasis = /(?<![\\*])(\*{2,3})(?![\s*])([^\n*]*?\S)\1(?!\*)|(?<![A-Za-z0-9_\\*])\*(?![\s*])([^\n*]*?\S)\*(?![A-Za-z0-9_*])|(?<![A-Za-z0-9_\\])(_{1,2})(?![\s_])([^\n_]*?\S)\4(?![A-Za-z0-9_])|(?<![\\~])~~(?!\s)([^\n~]*?\S)~~(?!~)/gu;
const rule = /^[ \t]*(?:\*{3,}|-{3,}|_{3,})[ \t]*$/u;
const tableDivider = /^[ \t]*\|?[ \t]*:?-{3,}:?(?:[ \t]*\|[ \t]*:?-{3,}:?)+[ \t]*\|?[ \t]*$/u;

function inlinePlain(text, source) {
  const clean = part => part.replace(emphasis, (match, _stars, bold, italic, _underscores, underlined, strike) =>
    source.includes(match) ? match : bold ?? italic ?? underlined ?? strike);
  let output = "";
  let offset = 0;
  for (const token of text.matchAll(inline)) {
    const [match, code, label, url] = token;
    output += clean(text.slice(offset, token.index));
    if (source.includes(match) || (!code && !label)) output += match;
    else if (code) output += code;
    else output += label === url ? url : clean(label) + " (" + url + ")";
    offset = token.index + match.length;
  }
  return output + clean(text.slice(offset));
}

function plainLines(text, source, sourceLines) {
  let inTable = false;
  const lines = text.split("\n");
  return lines.flatMap((line, index) => {
    if (inTable && tableDivider.test(line.trimEnd())) return [];
    inTable = line.includes("|") && (inTable || tableDivider.test(lines[index + 1]?.trimEnd() ?? ""));
    if (inTable) line = line.trim().replace(/^\||\|$/gu, "").split("|").map(cell => cell.trim()).join(" · ");
    if (rule.test(line) && !source.includes(line.trim())) return [""];
    const marked = line.match(/^([ \t]*)(?:#{1,6}[ \t]+|(?:> ?)+|[-+*][ \t]+)(\S.*)$/u);
    if (marked && !sourceLines.has(line)) {
      const [prefix, indent, content] = marked;
      const bullet = /^[-+*][ \t]/u.test(prefix.trimStart());
      const heading = /^#/u.test(prefix.trimStart());
      line = indent + (bullet ? "• " : "") + (heading ? content.replace(/[ \t]+#+[ \t]*$/u, "") : content);
    }
    return [inlinePlain(line, source)];
  }).join("\n");
}

// Flatten only generated presentation. Code, LaTeX math, spoken symbols and visible text
// stay usable when the next app displays every character literally.
export function plainDictationText(text, source) {
  const sourceLines = new Set(source.split(/\r?\n/u));
  const processOutsideFenced = (segment) => {
    let out = "";
    let pos = 0;
    for (const math of segment.matchAll(displayMathBlock)) {
      out += plainLines(segment.slice(pos, math.index), source, sourceLines) + math[0];
      pos = math.index + math[0].length;
    }
    return out + plainLines(segment.slice(pos), source, sourceLines);
  };
  let output = "";
  let offset = 0;
  for (const block of text.matchAll(fenced)) {
    output += processOutsideFenced(text.slice(offset, block.index)) + block[1].trimEnd();
    offset = block.index + block[0].length;
  }
  return (output + processOutsideFenced(text.slice(offset))).trim();
}

// Only fill in missing paragraph breaks at explicit topic or perspective changes.
const sentences = new Intl.Segmenter(undefined, { granularity: "sentence" });
const topicPivot = /^(?:接下来(?:我想|要|谈|讲|是)|回到|换个(?:角度|话题)|另一方面|说到|至于|再说|我相信|我有(?:的)?时候|(?:now (?:let.s|about)|turning to|as for|on the other hand|sometimes I)\b)/iu;

export function separateProseTopics(text) {
  const minimum = 55;
  if (text.length < minimum * 2 || /\n\s*\n|(?:^|\n)\s*(?:\d+[.)、]|[•*-])\s/u.test(text)) return text;
  const breaks = [];
  let previous = 0;
  for (const { segment, index } of sentences.segment(text)) {
    if (index - previous < minimum || text.length - index < minimum || !topicPivot.test(segment.trimStart())) continue;
    breaks.push(index);
    previous = index;
  }
  if (breaks.length === 0) return text;
  const bounds = [0, ...breaks, text.length];
  return bounds.slice(0, -1).map((from, i) => text.slice(from, bounds[i + 1]).trim()).join("\n\n");
}

const acknowledgement = /^(?:嗯+|呃+|啊+|对|当然|ok(?:ay)?)$/iu;
const breath = /^(?:[嗯呃啊]+|um|uh)$/iu;
const clauseBreak = /([，,。.!！?？；;]+)/u;
const deliberateRepeat = /[\p{N}]|说(?:两|三|几)遍|再说一次|强调|务必|一定/u;
const optionalSubject = /^(?:我们|你们|他们|她们|我|你|他|她)/u;
const interruptedRestart = /(^|[ \t，,。])((?:我|你|他|她)?(?:想|觉得|认为|希望|需要|说)|这个|那个|就是)(?:[ \t]*[-—–]+[ \t]*\2)+/gu;
const repeatedDiscourseWord = /(这个|那个|就是)\1+/gu;

// A spoken instruction to repeat the immediately following or preceding words is
// evidence of emphasis. Other restarts in the same dictation remain editable.
const repetitionCue = /(?:[说說讲講念读讀写寫](?:上)?[两兩三23]遍|再[说說讲講]一次|(?:故意|刻意)重[复複]|\b(?:say|write|repeat)(?: it| that| this)? (?:twice|three times)|\b(?:on purpose|intentionally repeated)\b)/iu;
const repeatKey = text => text.normalize("NFKC").toLowerCase().replace(/[\s\p{P}]/gu, "");

function requestedRefrains(source) {
  if (!repetitionCue.test(source)) return [];
  const clauses = source.split(/[，,。.!！?？；;：:\n]+/u).map(text => text.trim()).filter(Boolean);
  const refrains = [];
  for (let start = 0; start < clauses.length;) {
    const key = repeatKey(clauses[start]);
    let end = start + 1;
    while (end < clauses.length && repeatKey(clauses[end]) === key) end++;
    if (key && end - start > 1 && (repetitionCue.test(clauses[start - 1] ?? "") || repetitionCue.test(clauses[end] ?? ""))) {
      refrains.push({ key, count: end - start });
    }
    start = end;
  }
  return refrains;
}

const doubledWord = /(\p{Script=Han})\1|\b([a-z]+)[ \t]+\2\b/giu;
const namesFollowingWords = /(?:歌名|[书書片剧劇]名|[标標][题題]|网名|原[话話文]|\b(?:title|lyrics?|exact (?:words?|wording|phrase)))\s*(?:就?是|叫(?:做|作)?|[为為]|is|was|reads|[：:])\s*$/iu;
const namesPrecedingWords = /^\s*(?:[这這][两兩][个個]?字|(?:就?是|[为為])(?:我的|这首歌的|這首歌的)?(?:歌名|[书書片剧劇]名|[标標][题題]|原[话話文])|(?:is|are|was|were) (?:the |my |our )?(?:exact (?:words?|wording|phrase)|(?:chosen )?line|title|lyrics?)\b|[,，]\s*(?:请照录|請照錄|keep both\b))/iu;

export function losesLiteralRepeat(source, candidate) {
  if (source === candidate) return false;
  const output = repeatKey(candidate);
  // A title mentioned in the previous sentence does not turn a later stutter
  // into its title. Bind unquoted doubles to direct naming on either side.
  const outputQuotes = new Set();
  mapOutsideLiterals(candidate, (part, literal = "") => {
    if (/^[“「『"]/u.test(literal)) outputQuotes.add(repeatKey(literal));
    return part;
  });
  let lost = false;
  mapOutsideLiterals(source, (part, literal = "") => {
    for (const match of part.matchAll(doubledWord)) {
      if ((namesFollowingWords.test(part.slice(Math.max(0, match.index - 64), match.index))
          || namesPrecedingWords.test(part.slice(match.index + match[0].length, match.index + match[0].length + 64)))
          && !output.includes(repeatKey(match[0]))) lost = true;
    }
    if (/^[“「『"]/u.test(literal)) {
      for (const match of literal.matchAll(doubledWord)) {
        const word = repeatKey(match[0]);
        if (!output.includes(word)) lost = true;
        // A stutter outside the quotes cannot stand in for a changed quotation.
        const shortened = literal.slice(0, match.index) + (match[1] || match[2]) + literal.slice(match.index + match[0].length);
        if (outputQuotes.has(repeatKey(shortened)) && !outputQuotes.has(repeatKey(literal))) lost = true;
      }
    }
    return part;
  });
  return lost || requestedRefrains(source).some(({ key, count }) => output.includes(key) && !output.includes(key.repeat(count)));
}

function repeatedClause(previous, current) {
  if (/[!?！？]/u.test(previous.end + current.end)) return false;
  const left = previous.text.trim();
  const right = current.text.trim();
  if (/^(?:ok|okay)$/iu.test(left) && left.toLowerCase() === right.toLowerCase()) return true;
  if (right.length < 4 || deliberateRepeat.test(left + right)) return false;
  return left === right || left === right + "对" || left.replace(optionalSubject, "") === right;
}

function removeNearbyRepeats(line, refrains) {
  const speech = line.replace(interruptedRestart, "$1$2").replace(repeatedDiscourseWord, "$1");
  const parts = speech.split(clauseBreak);
  const out = [];
  for (let i = 0; i < parts.length; i += 2) {
    const clause = { text: parts[i], end: parts[i + 1] ?? "" };
    const value = clause.text.trim();
    if (!value && !clause.end) continue;
    if (breath.test(value) && parts.length > 2) continue;
    let prior = out.length - 1;
    while (prior > 0 && prior > out.length - 4 && acknowledgement.test(out[prior].text.trim())
           && !/^(?:ok|okay)$/iu.test(value)) prior -= 1;
    // Preserve deliberate repetitions of a complete sentence, especially emphatic
    // refrains. Adjacent fragments and stutters across filler remain eligible.
    const sentenceRepeat = prior === out.length - 1 && /[。.]$/u.test(out[prior]?.end ?? "")
      && out[prior]?.text.trim() === value;
    if (prior >= 0 && !sentenceRepeat && repeatedClause(out[prior], clause) && !refrains.has(repeatKey(value))) {
      out.length = prior + 1;
      const first = out[prior];
      if (first.text.trim() === value + "对") first.text = first.text.trimEnd().slice(0, -1);
      first.end = clause.end;
    } else {
      out.push(clause);
    }
  }
  return out.length ? out.map(({ text, end }) => text + end).join("") : line;
}

export function removeMechanicalRepeats(text, source = text) {
  const refrains = new Set(requestedRefrains(source).map(({ key }) => key));
  return mapOutsideLiterals(text, part => part.split("\n").map(line => removeNearbyRepeats(line, refrains)).join("\n"));
}

/** Space the model's semantic breaks without splitting on individual conjunctions. */
export function spaceDictationParagraphs(text, format) {
  if (format === "bullets" || format === "prose") return text;
  // Preserve multi-line display math blocks verbatim across paragraph reflow.
  const savedMath = [];
  let placeholderPrefix = "TYPELEAST_MATH_BLOCK_";
  while (text.includes(placeholderPrefix)) placeholderPrefix += "_";
  text = text.replace(displayMathBlock, (block) => {
    const token = placeholderPrefix + savedMath.length + "_END";
    savedMath.push([token, block]);
    return token;
  });
  // Expand a real inline enumeration, leaving decimals, URLs and quoted examples intact.
  text = mapOutsideLiterals(text, part => {
    const marker = /(?:^|[：:；;。])[ \t]*(\d+)[.、][ \t]*(?=[^\d\s])/gmu;
    const matches = [...part.matchAll(marker)];
    if (matches.length < 2 || !matches.every((m, i) => Number(m[1]) === i + 1)) return part;
    return part.replace(marker, (prefix, number) => {
      const lead = prefix.trimStart()[0];
      return (/[：:]/u.test(lead) ? lead : "") + "\n" + number + ". ";
    }).trimStart();
  });
  let item = 0;
  let inList = false;
  let output = text.split(/\n+/u).map((line, index) => {
    const nested = /^[ \t]+|^(?:[a-z]\)|\([a-z]\))/u.test(line);
    const topBullet = /^[•*-] +/u.test(line);
    if (topBullet && !format) line = line.replace(/^[•*-] +/u, () => (++item) + ". ");
    else if (!nested) item = 0;
    const numbered = /^\d+[.、)）]\s*/u.test(line);
    const isListLine = nested || numbered || topBullet;
    const startsNewList = numbered && /^1[.、)）]/u.test(line);
    const sameList = inList && isListLine && !startsNewList;
    const separator = !index ? "" : (nested || sameList || (topBullet && format)) ? "\n" : "\n\n";
    inList = isListLine;
    return separator + line.trimEnd();
  }).join("");
  for (const [token, block] of savedMath) output = output.split(token).join(block);
  return output;
}
