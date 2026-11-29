import { mapOutsideLiterals } from "./punctuation.js";

// Runs of single letters joined by dashes or spaces can encode explicit spelling.
// Cased letters let adjacent text in uncased scripts delimit an alphabetic spelling.
const letter = String.raw`\p{Cased}\p{M}*`;
const edge = String.raw`[\p{Cased}\p{M}\p{N}\p{Pd}/／]`;
const spelling = String.raw`${letter}(?:(?:[ \t]*[\p{Pd}/／][ \t]*${letter}){2,}|(?:[ \t]+${letter}){3,})`;
const spelledWord = new RegExp(String.raw`(?<!${edge})${spelling}(?!${edge})`, "gu");
const echo = new RegExp(String.raw`(?<!${edge})((?:${letter}){2,})(?:[ \t]*[,，:：][ \t]*|[ \t]+)(${spelling})(?!${edge})`, "gu");
const separators = /[ \t\p{Pd}/／]+/gu;
const assemble = (spelling) => spelling.replace(separators, "");
const wordsIn = (text) => text.normalize("NFC").toLowerCase().match(/[\p{Cased}\p{M}\p{N}]+/gu) ?? [];

export function removeSpellingEchoes(text, resolved = text) {
  const resolvedWords = new Set(wordsIn(resolved));
  return mapOutsideLiterals(text, part => part.replace(echo, (match, named, letters) => {
    const token = named.normalize("NFC").toLowerCase();
    const spelled = assemble(letters).normalize("NFC").toLowerCase();
    if (token === spelled) return named;
    // A few spelled letters can also be misheard. Only accept a nearby name the
    // cleaned text actually retains, and keep shorter or unrelated spellings binding.
    if (!/^[A-Z][a-z]+$/.test(named) || !/^[a-z]+$/.test(spelled) || token.length < 7
        || token.length !== spelled.length || !resolvedWords.has(token) || resolvedWords.has(spelled)) return match;
    const mismatches = Array.from(token).filter((character, index) => character !== spelled[index]).length;
    return mismatches <= 2 ? named : match;
  }));
}

export function assembleSpelledWords(text) {
  return text.replace(spelledWord, assemble);
}

export function losesSpelledWords(source, candidate) {
  const supportedSource = removeSpellingEchoes(source, candidate);
  const spellings = Array.from(supportedSource.normalize("NFC").matchAll(spelledWord), ([word]) => assemble(word).toLowerCase());
  if (!spellings.length) return false;
  const words = new Set(assembleSpelledWords(candidate.normalize("NFC")).toLowerCase().match(/[\p{Cased}\p{M}\p{N}]+/gu));
  return spellings.some(word => !words.has(word));
}

// Mark English spans in mixed dictation so prose edits can move them without translating them.
const englishSpan = /[A-Za-z][A-Za-z0-9]*(?:[’'_-][A-Za-z0-9]+)*(?:[ \t]+[A-Za-z][A-Za-z0-9]*(?:[’'_-][A-Za-z0-9]+)*)*/gu;
const noncontentEnglish = /^(?:ok|okay|um|uh|ah|no|yeah)(?:[ \t]+(?:ok|okay|um|uh|ah|no|yeah))*$/iu;
const englishMarker = /(⟦TL:\d+)(?: [^⟧\r\n]*)?⟧/gu;

function hasEnglishSpan(text, term) {
  const escaped = term.replace(/[.*+?^${}()|[\]\\]/gu, "\\$&");
  return new RegExp(String.raw`(?<![\p{Script=Latin}\p{N}_-])${escaped}(?![\p{Script=Latin}\p{N}_-])`, "iu").test(text);
}

export function markSpokenEnglish(source) {
  const terms = {};
  const ids = new Map();
  if (!/\p{Script=Han}/u.test(source) || source.includes("⟦TL:")) return { text: source, terms };
  const text = mapOutsideLiterals(source, part => part.replace(englishSpan, (value, index) => {
    if (value.length < 2 || value.length > 80 || noncontentEnglish.test(value)
        || part[index - 1] === "@" || part[index + value.length] === "@"
        || value.startsWith("redacted")) return value;
    if (!ids.has(value)) {
      if (ids.size >= 24) return value;
      const marker = `⟦TL:${ids.size + 1}⟧`;
      ids.set(value, marker);
      terms[marker] = value;
    }
    return ids.get(value).slice(0, -1) + " " + value + "⟧";
  }));
  return { text, terms };
}

export function restoreSpokenEnglish(text, terms, corrections = [], source = "") {
  const values = Object.values(terms);
  const restored = text.replace(englishMarker, (marker, id) => terms[id + "⟧"] ?? marker)
    .replace(/⟦([^⟧\r\n]+)⟧/gu, (marker, term) =>
      values.includes(term) && !source.includes(marker) ? term : marker);
  const missing = values.filter(term => {
    if (hasEnglishSpan(restored, term)) return false;
    const correction = corrections.find(change => change.from === term && change.to.length <= 80
      && /^[A-Za-z][A-Za-z0-9’'._ +#-]*$/u.test(change.to));
    return !correction || !hasEnglishSpan(restored, correction.to);
  });
  return { text: restored, missing, invalidMarkers: values.length > 0 && restored.includes("⟦TL:") };
}
