import { mapOutsideLiterals, protectLiterals } from "./punctuation.js";

const cues = /(?:(?:啊|呃|不对|不對)[，,、 \t]*)?(?:(?:我?[ \t]*(?:刚才|剛才|刚|剛)?[ \t]*)?(?:说错了|說錯了|讲错了|講錯了|口误了|口誤了)[，,、。！!：:\s]*)+(?:应该是|應該是|应当是|應當是|应该说|應該說|正确的是|正確的是|更正为|更正為|改成|我说的是|我說的是)|\b(?:sorry[,.!; \t]+)?I\s+(?:meant|misspoke[, \t]+(?:it\s+)?should\s+be)\b/giu;
const boundary = /[,，、.。；;！？!?\n]/u;
const trailing = /[\s,，、.。；;！？!?]+$/u;
const leading = /^[\s,，、：:]+/u;
const letterList = /^[A-Z](?:[ ,，、]+[A-Z])*$/u;
const latinWord = /^[a-z][a-z0-9_+.-]*$/iu;
const measurement = /(?:[+-]?\d+(?:[.:]\d+)?|[零〇一二三四五六七八九十百千万萬两兩]+)\s*(?:分钟|分鐘|小时|小時|个月|個月|星期|公斤|毫米|厘米|千米|米|岁|歲|件|个|個|点半|點半|点|點|分|秒|日|号|號|月|年|元|%|[kcm]?g|[kcm]?m|hrs?|mins?|secs?)?$/iu;
const calendarTime = /(?:星期|礼拜|禮拜|周|週)[一二三四五六日天](?:上午|下午|早上|晚上|中午|凌晨)?(?:[零〇一二三四五六七八九十两兩0-9]{1,3}(?:点半|點半|点|點|:[0-9]{2}))?/u;
const sameEnding = (a, b) => a.length === b.length && b.length > 2 && /\p{Script=Han}{2}$/u.test(b) && a.endsWith(b.slice(-2));
const anotherSpeaker = /(?:他们|她们|你们|他們|她們|你們|你|他|她)(?:刚才|剛才|刚|剛|昨天|自己)?$/u;

// Restrict recipient replacement to unambiguous terms of address. An arbitrary
// Han span can include another action, as in “给小陈签字，改给小周”.
const recipient = String.raw`(?:[小老阿]\p{Script=Han}|\p{Script=Han}{1,2}(?:老师|老師|同学|同學|先生|女士)|[我你您他她][们們]?|[A-Z][a-z]+)`;
const redirects = new RegExp(String.raw`([给給])\s*${recipient}((?:\s*[,，]\s*改[给給]\s*${recipient})+)(?=\s*[,，。；;.!?！？]|$)`, "gu");
const reportedTransfer = /[：“”:「」『』说說称稱]|[问問](?![题題])|[转轉](?:述|告)|告[诉訴]|要求|提到|表示|原[话話文]|照[录錄]|[写寫]着/u;
const qualifiedTransfer = /[?？不没沒未别別吗嗎]|可能|也[许許]|或[许許]|大概|好像|待定|如果|假如|要是|除非|是否/u;
const pastTransfer = /[以原]先|以前|最初|昨天|已[经經]/u;

function resolveRecipientCorrection(source) {
  if (!/[,，]\s*改[给給]/u.test(source) || /‘[^’]*’|(?<!\p{L})'[^']+'(?!\p{L})/u.test(source)) return source;
  return protectLiterals(source, masked => masked.replace(/[^。；;.!?！？\n]+[。；;.!?！？]?/gu, sentence => {
    // Without an explicit self-correction, reported or tentative choices and
    // historical handoffs have to remain in the source.
    if (reportedTransfer.test(sentence) || qualifiedTransfer.test(sentence) || pastTransfer.test(sentence)) return sentence;
    return sentence.replace(redirects, (original, give, corrections, offset) => {
      const prefix = sentence.slice(0, offset).trim();
      if (!prefix || /[,，先再才曾]|[后後][来來]|[当當][时時]|原[来來]/u.test(prefix)) return original;
      if (/^\s*[,，]\s*改[给給]/u.test(sentence.slice(offset + original.length))) return original;
      const last = corrections.split(/[,，]\s*改[给給]\s*/u).at(-1);
      return give + last;
    });
  }));
}

/** Remove only explicit, directly adjacent corrections with an identifiable withdrawn span. */
export function resolveSelfCorrections(source) {
  let pending = false;
  const text = mapOutsideLiterals(resolveRecipientCorrection(source), part => {
    let output = part;
    let offset = 0;
    const pattern = new RegExp(cues);
    for (;;) {
      pattern.lastIndex = offset;
      const cue = pattern.exec(output);
      if (!cue) break;
      const start = cue.index;
      const end = start + cue[0].length;
      const before = output.slice(0, start);
      if (anotherSpeaker.test(before.trim())) {
        offset = end;
        continue;
      }
      const after = output.slice(end).replace(leading, "");
      const replacement = after.split(boundary, 1)[0].trim();
      const withdrawn = before.replace(trailing, "");
      const separator = Math.max(...Array.from(withdrawn.matchAll(/[,，、.。；;！？!?\n]/gu), match => match.index), -1);
      const previousClause = withdrawn.slice(separator + 1).trim();
      let replaceFrom = -1;
      if (replacement && previousClause) {
        if (letterList.test(replacement) && letterList.test(previousClause)) {
          const list = withdrawn.match(/(?:^|[^A-Za-z0-9])([A-Z](?:[ \t,，、]+[A-Z])*)$/u);
          replaceFrom = list ? withdrawn.length - list[1].length : withdrawn.length - previousClause.length;
        } else {
          const priorMeasure = withdrawn.match(measurement);
          const nextMeasure = replacement.match(measurement);
          const priorTime = previousClause.match(calendarTime);
          const nextTime = replacement.match(calendarTime);
          const sharedAction = nextTime && replacement.slice(nextTime[0].length).trim();
          if (priorTime && nextTime?.index === 0 && sharedAction &&
              previousClause.slice(priorTime.index + priorTime[0].length).trim() === sharedAction) {
            replaceFrom = withdrawn.length - previousClause.length + priorTime.index;
          } else if (priorMeasure && nextMeasure?.index === 0 &&
              !/[A-Za-z0-9]/u.test(withdrawn[(priorMeasure.index ?? 0) - 1] ?? "")) {
            replaceFrom = priorMeasure.index;
          } else if (latinWord.test(replacement) && latinWord.test(previousClause) || sameEnding(previousClause, replacement)) {
            replaceFrom = withdrawn.length - previousClause.length;
          }
        }
      }
      if (replaceFrom < 0) {
        pending = true;
        offset = end;
        continue;
      }
      const fixed = /^(?<letter>[A-Z])(?:[ ,，、]+\k<letter>)+$/u.exec(replacement)?.groups.letter ?? replacement;
      output = output.slice(0, replaceFrom) + fixed + after.slice(replacement.length).replace(/^[ \t]+(?=[.。！？!?，,；;])/u, "");
      offset = replaceFrom + fixed.length;
    }
    return output;
  });
  return { text: text.trim(), pending };
}
