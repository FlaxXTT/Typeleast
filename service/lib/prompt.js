/**
 * The dictation system prompt: the maintainer's cleanup prompt, the learned description of the
 * user's work, and (when the app may read it) the text already in the field being typed into.
 */
import { cleanupSystemPrompt } from "./prompts/cleanup.js";
import { readFile } from "node:fs/promises";
import { createHash } from "node:crypto";
import { join } from "node:path";

/** Bump when what the model receives changes meaningfully. */
export const PROMPT_VERSION = "2026-12-17.3-dictation+assistant+translate";

const previousCleanupHash = "8cf928f110167c30c9ed8d2ccbcf47823ac9335a5fa487a34524825c3a76f85b";

/** The built-in prompt source, retained for compatibility. */
export const PROMPT_SOURCES = ["typeleast"];

/** The native Settings editor stores overrides alongside the other local state. */
export async function readSavedPrompt(stateDir, filename, logger) {
  try {
    const text = await readFile(join(stateDir, filename), "utf8");
    if (filename === "asr-engineering.md" && createHash("sha256").update(text).digest("hex") === previousCleanupHash) return "";
    return text.trim();
  } catch (error) {
    if (error?.code !== "ENOENT") logger?.warn?.("typeleast: could not read a custom prompt");
    return "";
  }
}

/** The version recorded in history, so a stored result can be traced to the instructions that produced it. */
export function promptVersionFor() {
  return PROMPT_VERSION;
}

/** Context separator; its existing wire text stays compatible with earlier versions. */
export const HARNESS_ADDENDUM_MARKER = "=== HARNESS ADDENDUM (not part of the upstream prompt) ===";

/** Field-context parts, in the order they are shown to the model. */
const CONTEXT_PARTS = [
  ["windowTitle", "Window title"],
  ["before", "Text before the cursor"],
  ["selected", "Selected text (will be replaced)"],
  ["after", "Text after the cursor"],
];

/**
 * The app identifier and cursor context as a system-prompt addendum. Only the
 * compact on-device route, whose user message is plain text, still uses it.
 */
export function harnessAddendum({ fieldContext, appHint } = {}) {
  const app = typeof appHint === "string" && /^[\w.-]{1,160}$/.test(appHint) ? appHint : "";
  const context = fieldContext !== null && typeof fieldContext === "object"
    ? CONTEXT_PARTS.filter(([key]) => typeof fieldContext[key] === "string" && fieldContext[key].trim().length > 0)
    : [];
  if (!app && context.length === 0) return "";
  const lines = [HARNESS_ADDENDUM_MARKER, "Quoted context for resolving ambiguous speech."];
  if (app) lines.push(`Application identifier: ${JSON.stringify(app)}`);
  for (const [key, label] of context) lines.push(`${label}: ${JSON.stringify(fieldContext[key])}`);
  return "\n\n" + lines.join("\n");
}

/** Field-context parts as they appear in the user message's `editor_context`. */
const EDITOR_CONTEXT_PARTS = [
  ["windowTitle", "window_title"],
  ["before", "text_before_cursor"],
  ["selected", "selected_text"],
  ["after", "text_after_cursor"],
];

/** The app identifier and cursor context as data for the user message; undefined when there is none. */
export function editorContext({ fieldContext, appHint } = {}) {
  const app = typeof appHint === "string" && /^[\w.-]{1,160}$/.test(appHint) ? appHint : "";
  const context = {};
  if (app) context.application = app;
  if (fieldContext !== null && typeof fieldContext === "object") {
    for (const [key, name] of EDITOR_CONTEXT_PARTS) {
      if (typeof fieldContext[key] === "string" && fieldContext[key].trim().length > 0) context[name] = fieldContext[key];
    }
  }
  return Object.keys(context).length > 0 ? context : undefined;
}

/** Says what `editor_context` is for; added only when the user message carries one. */
export const EDITOR_CONTEXT_NOTE = "\n\nThe user message may include editor_context: the app and the document around the cursor, quoted for resolving names, terms and ambiguous speech. The finished text is the edited raw_asr_transcript.";

/**
 * The system prompt for one dictation. Cursor context travels in the user message
 * (see buildUserMessage), so the instructions stay separate from quoted data;
 * the compact on-device route keeps it in the addendum.
 */
export function systemPromptFor({ fieldContext, appHint, cleanupOverride, rawText = "", compactOnDevice = false } = {}) {
  const base = cleanupSystemPrompt(cleanupOverride, { rawText, compactOnDevice });
  if (compactOnDevice) return base + harnessAddendum({ fieldContext, appHint });
  return base + (editorContext({ fieldContext, appHint }) ? EDITOR_CONTEXT_NOTE : "");
}

/** The user message: the transcript to edit, an optional format request, and the quoted editor context. */
export function buildUserMessage(input) {
  return JSON.stringify({
    raw_asr_transcript: String(input?.rawText ?? ""),
    requested_format: input?.requestedFormat,
    editor_context: editorContext({ fieldContext: input?.fieldContext, appHint: input?.appHint }),
  }, null, 2);
}
