/**
 * First-principles effort recommendation for AI coding / chat agent tools.
 *
 * Detects whether the active destination window belongs to an AI agent tool
 * (Antigravity, OpenCode, Claude Code, ChatGPT, Codex, Cursor, Windsurf, etc.),
 * appends a domain-agnostic first-principles rubric to the cleanup LLM prompt,
 * and maps the LLM's semantic effort judgment into the target tool's native
 * English tier label ("Minimal", "Ultra Fast", "Low", "Default", "Medium",
 * "High", "Xhigh", "Extra High", "Max", "Ultra").
 *
 * Zero keyword regexes, zero domain enumerations, zero heuristic guesswork.
 *
 * @module typeleast-service/effort-hint
 */

const AGENT_TOOLS = [
  { id: "antigravity", name: "Antigravity", role: "coding agent", bundleRe: /antigravity/iu, titleRe: /\bantigravity\b/iu },
  { id: "opencode", name: "OpenCode", role: "coding agent", bundleRe: /opencode/iu, titleRe: /\bopen\s*code\b/iu },
  { id: "claude-code", name: "Claude Code", role: "coding agent", bundleRe: null, titleRe: /\bclaude\s*code\b/iu },
  { id: "codex", name: "Codex", role: "coding agent", bundleRe: /^com\.openai\.codex$/iu, titleRe: /\bcodex\b/iu },
  { id: "chatgpt", name: "ChatGPT", role: "general assistant", bundleRe: /^com\.openai\.chat$/iu, titleRe: /\bchatgpt\b/iu },
  { id: "claude", name: "Claude", role: "general assistant", bundleRe: /^com\.anthropic\.claudefordesktop$/iu, titleRe: /\bclaude\b/iu },
  { id: "cursor", name: "Cursor", role: "coding agent", bundleRe: /^com\.todesktop\.230313mzl4w4u92$/iu, titleRe: /\bcursor\b/iu },
  { id: "windsurf", name: "Windsurf", role: "coding agent", bundleRe: /^com\.exafunction\.windsurf$/iu, titleRe: /\bwindsurf\b/iu },
  { id: "gemini", name: "Gemini", role: "general assistant", bundleRe: null, titleRe: /\bgemini\b/iu },
  { id: "zed", name: "Zed", role: "coding agent", bundleRe: /^dev\.zed\.Zed$/iu, titleRe: null },
  { id: "copilot", name: "GitHub Copilot", role: "coding agent", bundleRe: null, titleRe: /\bcopilot\b/iu },
  { id: "deepseek", name: "DeepSeek", role: "general assistant", bundleRe: /^com\.deepseek\.dsh$/iu, titleRe: /\bdeepseek\b/iu },
];

const TRIVIAL_ACK = /^(?:好(?:的|吧|呀|啦)?|收到|明白|了解|知道了|没问题|沒問題|可以|行(?:的|吧)?|继续|繼續|谢谢|謝謝|感谢|感謝|嗯+|ok(?:ay)?|yes|yep|yeah|sure|thanks?|thx|lgtm|continue|go ahead|sounds good)[。！!?.，,\s]*$/iu;

/** Return true when text is a purely conversational acknowledgement needing no effort tier. */
export function isTrivialAck(text) {
  const cleaned = String(text ?? "").trim();
  return !cleaned || TRIVIAL_ACK.test(cleaned);
}

/** Detect whether the target window belongs to an AI agent tool. */
export function detectAgentTarget(appHint, windowTitle) {
  const app = String(appHint ?? "").trim();
  const title = String(windowTitle ?? "").trim();
  if (!app && !title) return null;
  for (const tool of AGENT_TOOLS) {
    if (tool.bundleRe && app && tool.bundleRe.test(app)) return tool;
  }
  if (title) {
    for (const tool of AGENT_TOOLS) {
      if (tool.titleRe && tool.titleRe.test(title)) return tool;
    }
  }
  return null;
}

/**
 * Build the domain-agnostic first-principles effort addendum
 * (appended at end of system prompt to preserve prefix cache).
 */
export function agentEffortAddendum(agent) {
  const target = agent ? `${agent.name} (${agent.role ?? "AI agent"})` : "an AI agent";
  return `\n\nThe speaker is prompting ${target}. In the same JSON object, BEFORE "effort", include a brief internal field "effort_basis" (<= 12 words) answering one first-principles question: if an AI answered this instinctively with minimal deliberation, how likely would the result feel shallow, miss hidden constraints, or fail? Then set "effort" to one of: "ultra_fast", "low", "medium", "high", "extra_high", or "ultra" (use "" for trivial acknowledgements). Judge strictly by required reasoning depth, novelty or open-endedness, stakes, and urgency—never by message length or surface wording. A short prompt can demand "high" or "extra_high" when originality, taste, or deep deduction is needed; a long mechanical request can warrant "ultra_fast" or "low".`;
}

export const AGENT_EFFORT_ADDENDUM = agentEffortAddendum(null);

const EFFORT_KEYS = new Map([
  ["ultra_fast", "ultra_fast"],
  ["ultra-fast", "ultra_fast"],
  ["ultra fast", "ultra_fast"],
  ["ultrafast", "ultra_fast"],
  ["minimal", "ultra_fast"],
  ["low", "low"],
  ["default", "medium"],
  ["auto", "medium"],
  ["medium", "medium"],
  ["high", "high"],
  ["extra_high", "extra_high"],
  ["extra-high", "extra_high"],
  ["extra high", "extra_high"],
  ["extrahigh", "extra_high"],
  ["xhigh", "extra_high"],
  ["max", "ultra"],
  ["ultra", "ultra"],
]);

/**
 * Native effort tier names per AI agent tool / vendor (without an "Effort" prefix).
 * Canonical levels: ultra_fast | low | medium | high | extra_high | ultra.
 */
const AGENT_EFFORT_PALETTES = {
  // OpenAI ChatGPT / Codex
  chatgpt:     { ultra_fast: "Ultra Fast", low: "Low", medium: "Medium",  high: "High", extra_high: "Extra High", ultra: "Ultra" },
  codex:       { ultra_fast: "Ultra Fast", low: "Low", medium: "Medium",  high: "High", extra_high: "Extra High", ultra: "Ultra" },
  // Anthropic Claude Code / Claude
  "claude-code": { ultra_fast: "Low",      low: "Low", medium: "Default", high: "High", extra_high: "Xhigh",      ultra: "Max" },
  claude:      { ultra_fast: "Low",        low: "Low", medium: "Default", high: "High", extra_high: "Xhigh",      ultra: "Max" },
  // Google Antigravity / Gemini
  antigravity: { ultra_fast: "Minimal",    low: "Low", medium: "Medium",  high: "High", extra_high: "Extra High", ultra: "Extra High" },
  gemini:      { ultra_fast: "Minimal",    low: "Low", medium: "Medium",  high: "High", extra_high: "Extra High", ultra: "Extra High" },
  // OpenCode model variants
  opencode:    { ultra_fast: "Minimal",    low: "Low", medium: "Medium",  high: "High", extra_high: "Xhigh",      ultra: "Max" },
  // Editor agents (Cursor / Windsurf / Zed / Copilot)
  cursor:      { ultra_fast: "Low",        low: "Low", medium: "Default", high: "High", extra_high: "Extra High", ultra: "Max" },
  windsurf:    { ultra_fast: "Low",        low: "Low", medium: "Default", high: "High", extra_high: "Extra High", ultra: "Max" },
  zed:         { ultra_fast: "Low",        low: "Low", medium: "Default", high: "High", extra_high: "Extra High", ultra: "Max" },
  copilot:     { ultra_fast: "Low",        low: "Low", medium: "Default", high: "High", extra_high: "Extra High", ultra: "Max" },
  // DeepSeek
  deepseek:    { ultra_fast: "Low",        low: "Low", medium: "Default", high: "High", extra_high: "High",       ultra: "High" },
};

const DEFAULT_EFFORT_PALETTE = {
  ultra_fast: "Ultra Fast", low: "Low", medium: "Default", high: "High", extra_high: "Extra High", ultra: "Ultra",
};

/** Normalize a canonical or LLM-emitted effort enum into the target tool's native label. */
export function formatEffortLabel(value, agentId = "") {
  const key = EFFORT_KEYS.get(String(value ?? "").trim().toLowerCase().replace(/^effort\s+/u, ""));
  if (!key) return null;
  const palette = AGENT_EFFORT_PALETTES[agentId] ?? DEFAULT_EFFORT_PALETTE;
  return palette[key] ?? null;
}

/**
 * Format the LLM's first-principles `modelEffort` into the target AI agent tool's
 * native English label. Returns `null` for non-agent apps, trivial acknowledgements,
 * or whenever no LLM effort judgment was produced (never guesses with keyword regexes).
 */
export function recommendEffortHint(text, { appHint = "", windowTitle = "", modelEffort = "" } = {}) {
  const agent = detectAgentTarget(appHint, windowTitle);
  if (!agent) return null;
  if (isTrivialAck(text)) return null;
  return formatEffortLabel(modelEffort, agent.id);
}
