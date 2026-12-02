// A native executable can identify its own app. Generic shells need an agent title.
const WINDOWS_AGENTS = new Map([
  ["antigravity", "antigravity"],
  ["chatgpt", "chatgpt"],
  ["claude", "claude"],
  ["claude-code", "claude-code"],
  ["codex", "codex"],
  ["cursor", "cursor"],
  ["deepseek", "deepseek"],
  ["opencode", "opencode"],
  ["windsurf", "windsurf"],
  ["zed", "zed"],
]);

const WINDOWS_TERMINALS = new Set([
  "windowsterminal", "windowsterminalpreview", "openconsole", "conhost",
  "wt", "pwsh", "powershell", "cmd", "wezterm", "alacritty", "mintty",
]);

export function windowsAgentTarget(appHint, windowTitle, tools) {
  const app = String(appHint ?? "").trim().split(/[\\/]/u).at(-1).toLowerCase().replace(/\.exe$/u, "");
  const native = WINDOWS_AGENTS.get(app);
  if (native) return native;
  const title = String(windowTitle ?? "").trim();
  if (WINDOWS_TERMINALS.has(app)) {
    return tools.find(tool => ["antigravity", "opencode", "claude-code", "codex", "gemini"].includes(tool.id)
      && tool.titleRe?.test(title))?.id ?? null;
  }
  if (app === "code" || app === "code - insiders") {
    return tools.find(tool => ["claude-code", "codex"].includes(tool.id)
      && tool.titleRe?.test(title))?.id ?? "copilot";
  }
  return null;
}
