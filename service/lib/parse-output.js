/**
 * Parse a polishing reply into insertable text.
 *
 * The cleanup prompt's examples answer with
 * `{ "status": "success", "Terminology correction": [...], "user intention": "...", "text": "..." }`;
 * "ok" and "uncertain" are accepted too. Only `text` is inserted; the corrections and the
 * intention go to the app's history. A model does not
 * always comply: it may fence the JSON, add a sentence before it, or ignore the
 * schema entirely. None of those may end up in the user's document — a stray
 * brace or a duplicated answer is worse than falling back to the raw transcript.
 *
 * The parser therefore tries, in order: strict JSON, the `text` field recovered
 * from a malformed body, and finally treating the whole reply as plain text —
 * but only when the reply does not look like JSON at all.
 *
 * @module typeleast-service/parse-output
 */

/** A reply that still looks like JSON after every recovery attempt. */
function looksLikeJson(text) {
  return /^\s*[{[][\s\S]*[}\]]\s*$/u.test(text) || /"status"\s*:/u.test(text) || /"text"\s*:/u.test(text);
}

/** Remove one surrounding markdown fence, if present. */
function stripFence(text) {
  const match = text.match(/^\u0060{3}[A-Za-z0-9_-]*\r?\n([\s\S]*?)\r?\n?\u0060{3}\s*$/u);
  return match ? match[1].trim() : text;
}

/** Decode a JSON string literal captured by regex. */
function decodeJsonString(literal) {
  try {
    return JSON.parse('"' + literal + '"');
  } catch {
    const escaped = literal.replace(/[\u0000-\u001f]/gu, character => JSON.stringify(character).slice(1, -1));
    try { return JSON.parse('"' + escaped + '"'); }
    catch { return literal.replace(/\\n/gu, "\n").replace(/\\"/gu, '"'); }
  }
}

// A model can write the notes *inside* its text string, even with valid JSON.
const noteHeading = /(?:^|\r?\n)[ \t]*(?:[-*•][ \t]+|#{1,6}[ \t]+)?(?:\*{1,2}|\x60)?"?(Terminology corrections?|Corrections for spelling changes|Spelling corrections|user intention|asr_error|corrected_term)"?(?:\*{1,2}|\x60)?[ \t]*(?:[:：]|(?=\r?$))/gimu;

// The effort hint asks for these fields next to `text`. A model that ignores JSON
// writes them as plain lines; they are never something the user said.
const effortBasisLine = /^[ \t]*(?:[-*•][ \t]+)?[*\x60"']{0,3}effort[_ ]basis\b[^\n]*$/gimu;
const effortLine = /^[ \t]*(?:[-*•][ \t]+)?[*\x60"']{0,3}effort[*\x60"']{0,3}[ \t]*[:：][ \t*\x60"']*(?:ultra[_ -]?fast|minimal|low|default|medium|high|extra[_ -]?high|xhigh|max|ultra)?[*\x60"',.。 \t]*$/gimu;
const bodyLabel = /^\s*[*\x60"']{0,3}(?:text|final[_ ]text)[*\x60"']{0,3}[ \t]*[:：][ \t]*/iu;

function withoutEffortFields(text, dictated) {
  if (dictated.includes("effort_basis")) return text;
  // An "effort: high" line alone could be dictated, so it needs evidence of the other field
  // or of a transcript that never mentions effort.
  const body = text.replace(effortBasisLine, "");
  const cleaned = body !== text || !dictated.includes("effort") ? body.replace(effortLine, "") : body;
  return cleaned === text ? text : cleaned.trim().replace(bodyLabel, "");
}

/** A doubly escaped reply shows a literal backslash-n where a line break belongs. */
function withRealLineBreaks(text, dictated) {
  if (!text.includes("\\n") || text.includes("\n") || /\\|反斜[杠线線]|换行符|換行符|backslash|newline/iu.test(dictated)) return text;
  return text.replace(/(?:\\r)?\\n(?![a-z])/gu, "\n");
}

function transcriptOnly(text, source) {
  const dictated = source?.toLowerCase();
  if (dictated === undefined) return text.trim();
  text = withRealLineBreaks(withoutEffortFields(text, dictated), dictated);
  for (const match of text.matchAll(noteHeading)) {
    if (!dictated.includes(match[1].toLowerCase())) return text.slice(0, match.index).trim();
  }
  return text.trim();
}

/** Bounded corrections and intention from a reply, for the app's history. */
function learned(parsed) {
  const list = parsed["Terminology correction"] ?? parsed.corrections;
  const corrections = (Array.isArray(list) ? list : []).slice(0, 40).flatMap((item) => {
    const from = typeof item?.asr_error === "string" ? item.asr_error.trim().slice(0, 120) : "";
    const to = typeof item?.corrected_term === "string" ? item.corrected_term.trim().slice(0, 120) : "";
    const why = typeof item?.reason === "string" ? item.reason.trim().slice(0, 300) : "";
    return from && to ? [{ from, to, ...(why ? { reason: why } : {}) }] : [];
  });
  const intention = parsed["user intention"] ?? parsed.intention;
  return {
    ...(corrections.length ? { corrections } : {}),
    ...(typeof intention === "string" && intention.trim() ? { intention: intention.trim().slice(0, 2000) } : {}),
  };
}

/**
 * Parse one model reply.
 * @param {string} raw - the model's reply.
 * @returns {{ok: boolean, text: string, reason: string|null, mode: "json"|"regex"|"plain"|"none", failure?: string}}
 */
export function parsePolishOutput(raw, { source, allowParagraphs = false, acceptDraft = false } = {}) {
  const original = String(raw ?? "").trim();
  const stripped = stripFence(original);
  if (stripped.length === 0) return { ok: false, text: "", reason: null, mode: "none", failure: "empty" };

  // 1. Strict JSON.
  try {
    const parsed = JSON.parse(stripped);
    if (parsed !== null && typeof parsed === "object" && !Array.isArray(parsed)) {
      const status = typeof parsed.status === "string" ? parsed.status : undefined;
      const reason = typeof parsed.reason === "string" ? parsed.reason : null;
      if (!acceptDraft && status !== undefined && !["ok", "uncertain", "success"].includes(status)) {
        // The status is the model's own text and may repeat what was dictated: it never
        // goes into the failure code, which reaches the logs, /health and history.
        return { ok: false, text: "", reason, mode: "json", failure: "unexpected-status" };
      }
      const prose = allowParagraphs && Array.isArray(parsed.text) && parsed.text.length <= 64
        && parsed.text.every(part => typeof part === "string" && part.trim())
        ? parsed.text.map(part => part.trim()).join("\n\n") : parsed.text;
      // Some models wrap the whole requested object in another `text` string.
      if (typeof prose === "string" && source !== undefined && !source.trim().startsWith("{")) {
        const inner = stripFence(prose.trim());
        if (/^\{[\s\S]*"text"\s*:[\s\S]*\}$/u.test(inner)) {
          return parsePolishOutput(inner, { source, allowParagraphs, acceptDraft });
        }
      }
      if (typeof prose === "string") {
        const text = transcriptOnly(prose, source);
        if (text.length === 0) return { ok: false, text: "", reason, mode: "json", failure: "empty-text" };
        const effort = typeof parsed.effort === "string" ? parsed.effort.trim() : "";
        return { ok: true, text, reason, mode: "json", ...learned(parsed), ...(effort ? { effort } : {}) };
      }
      // An object without a text field is not insertable.
      return { ok: false, text: "", reason, mode: "json", failure: "no-text-field" };
    }
  } catch {
    // Fall through to the recovery paths.
  }

  // 2. Recover a text field from a malformed body.
  const field = stripped.match(/"text"\s*:\s*"((?:[^"\\]|\\.)*)"/u);
  if (field !== null) {
    const decoded = decodeJsonString(field[1]).trim();
    const text = transcriptOnly(decoded, source);
    const tail = stripped.slice(field.index + field[0].length).trimStart();
    if (source !== undefined && text === decoded && tail && !/^[,}]/u.test(tail)) {
      return { ok: false, text: "", reason: null, mode: "none", failure: "ambiguous-text-boundary" };
    }
    const reasonField = stripped.match(/"reason"\s*:\s*"((?:[^"\\]|\\.)*)"/u);
    const reason = reasonField === null ? null : decodeJsonString(reasonField[1]);
    if (text.length > 0) return { ok: true, text, reason, mode: "regex" };
    return { ok: false, text: "", reason, mode: "regex", failure: "empty-text" };
  }

  // 3. Plain text, but never JSON braces.
  if (looksLikeJson(stripped)) {
    return { ok: false, text: "", reason: null, mode: "none", failure: "unparsable-json" };
  }
  // A reply that repeats the request's own field names is an echo, not a draft.
  if (source !== undefined && /^\s*"?(?:raw_asr_transcript|editor_context)"?\s*[:：]/imu.test(stripped)
      && !/raw_asr_transcript|editor_context/iu.test(source)) {
    return { ok: false, text: "", reason: null, mode: "none", failure: "echoed-request" };
  }
  const plain = transcriptOnly(stripped, source);
  if (!plain) return { ok: false, text: "", reason: null, mode: "none", failure: "empty-text" };
  return { ok: true, text: plain, reason: null, mode: "plain" };
}
