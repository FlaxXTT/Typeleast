/**
 * Zero-latency effort recommendation for AI coding / chat agent tools.
 *
 * Detects whether the active destination window belongs to an AI agent tool
 * (Antigravity, OpenCode, Claude Code, ChatGPT, Codex, Cursor, Windsurf, etc.)
 * and estimates a concise English effort hint ("Effort · Ultra Fast" .. "Effort · Ultra")
 * from task complexity and urgency signals, with zero extra model calls.
 *
 * @module typeleast-service/effort-hint
 */
import { shortDictationUnits } from "./tasks/dictation.js";

const AGENT_TOOLS = [
  { id: "antigravity", name: "Antigravity", bundleRe: /antigravity/iu, titleRe: /\bantigravity\b/iu },
  { id: "opencode", name: "OpenCode", bundleRe: /opencode/iu, titleRe: /\bopen\s*code\b/iu },
  { id: "claude-code", name: "Claude Code", bundleRe: null, titleRe: /\bclaude\s*code\b/iu },
  { id: "codex", name: "Codex", bundleRe: /^com\.openai\.codex$/iu, titleRe: /\bcodex\b/iu },
  { id: "chatgpt", name: "ChatGPT", bundleRe: /^com\.openai\.chat$/iu, titleRe: /\bchatgpt\b/iu },
  { id: "claude", name: "Claude", bundleRe: /^com\.anthropic\.claudefordesktop$/iu, titleRe: /\bclaude\b/iu },
  { id: "cursor", name: "Cursor", bundleRe: /^com\.todesktop\.230313mzl4w4u92$/iu, titleRe: /\bcursor\b/iu },
  { id: "windsurf", name: "Windsurf", bundleRe: /^com\.exafunction\.windsurf$/iu, titleRe: /\bwindsurf\b/iu },
  { id: "gemini", name: "Gemini", bundleRe: null, titleRe: /\bgemini\b/iu },
  { id: "zed", name: "Zed", bundleRe: /^dev\.zed\.Zed$/iu, titleRe: null },
  { id: "copilot", name: "GitHub Copilot", bundleRe: null, titleRe: /\bcopilot\b/iu },
  { id: "deepseek", name: "DeepSeek", bundleRe: /^com\.deepseek\.dsh$/iu, titleRe: /\bdeepseek\b/iu },
];

const TRIVIAL_ACK = /^(?:好(?:的|吧|呀|啦)?|收到|明白|了解|知道了|没问题|沒問題|可以|行(?:的|吧)?|继续|繼續|谢谢|謝謝|感谢|感謝|嗯+|ok(?:ay)?|yes|yep|yeah|sure|thanks?|thx|lgtm|continue|go ahead|sounds good)[。！!?.，,\s]*$/iu;

const URGENCY_CUE = /(?:赶紧|趕緊|马上|馬上|立刻|立即|紧急|緊急|尽快|盡快|先快速|快速|直接给|直接改|顺手|順手|简单改|簡單改|一分钟|几秒|\b(?:asap|urgent(?:ly)?|quick(?:ly)?|fast|immediately|right now|hotfix|briefly|tldr)\b)/iu;

const ULTRA_DEPTH_CUE = /(?:彻底重构|徹底重構|完全重构|完全重構|深度分析|全面排查|全面审计|全面審計|系统性|系統性|从零设计|從零設計|极限优化|極限優化|根因分析|多角度|不要停|直到完全解决|\b(?:deep dive|thorough(?:ly)?|comprehensive|from scratch|full overhaul|end[- ]to[- ]end|exhaustive|first principles|don't stop)\b)/giu;

const HIGH_COMPLEXITY_CUE = /(?:架构|架構|重构|重構|并发|並發|竞态|競態|死锁|死鎖|内存泄漏|內存洩漏|性能优化|性能優化|算法|分布式|安全审计|安全審計|权限|權限|鉴权|鑒權|加密|签名|簽名|迁移|遷移|数据库|數據庫|索引|编译|編譯|内核|內核|跨模块|跨模塊|状态机|狀態機|协议|協議|排查|根因|设计方案|設計方案|评估|評估|实验|實驗|对比|對比|回归|回歸|\b(?:architect(?:ure)?|refactor|concurren(?:cy|t)|race condition|deadlock|memory leak|optimi[sz]e|algorithm|distributed|security|auth(?:entication|orization)?|migrat(?:e|ion)|schema|compiler|kernel|state machine|protocol|root cause|benchmark|pipeline|multi-file)\b)/giu;

const MEDIUM_COMPLEXITY_CUE = /(?:实现|實現|新增|添加|修复|修復|调试|調試|测试|測試|接口|组件|組件|样式|樣式|逻辑|邏輯|路由|规则|規則|打包|发布|發布|脚本|腳本|配置|提示词|提示詞|报错|報錯|异常|異常|\b(?:implement|add|fix|bug|debug|test|api|endpoint|component|route|rule|build|release|script|config|prompt|error|exception)\b)/giu;

const SIMPLE_TASK_CUE = /(?:改个名字|改個名字|改个文案|改個文案|翻译|翻譯|总结一下|總結一下|解释一下|解釋一下|查一下|看一下|格式化|拼写|拼寫|注释|註釋|\b(?:rename|typo|translate|summarize|explain|format|comment|one-liner)\b)/iu;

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

export const AGENT_EFFORT_ADDENDUM = '\n\nThe speaker is prompting an AI agent. In the same JSON object, also include "effort" set to one of: "ultra_fast", "low", "medium", "high", "extra_high", or "ultra" based on task difficulty and urgency (use "" for trivial acknowledgements).';

const EFFORT_LABELS = new Map([
  ["ultra_fast", "Effort Ultra Fast"],
  ["ultra-fast", "Effort Ultra Fast"],
  ["ultra fast", "Effort Ultra Fast"],
  ["ultrafast", "Effort Ultra Fast"],
  ["low", "Effort Low"],
  ["medium", "Effort Medium"],
  ["high", "Effort High"],
  ["extra_high", "Effort Extra High"],
  ["extra-high", "Effort Extra High"],
  ["extra high", "Effort Extra High"],
  ["extrahigh", "Effort Extra High"],
  ["xhigh", "Effort Extra High"],
  ["ultra", "Effort Ultra"],
]);

/** Normalize an LLM-emitted effort enum into the capsule's concise English label. */
export function formatEffortLabel(value) {
  const key = String(value ?? "").trim().toLowerCase().replace(/^effort\s+/u, "");
  return EFFORT_LABELS.get(key) ?? null;
}

/**
 * Recommend a concise English effort hint for an AI agent prompt.
 * Prefers the primary LLM's semantic `modelEffort` when present; otherwise falls back
 * to the 0ms heuristic (used for minimal/localDirect/on-device paths).
 */
export function recommendEffortHint(text, { appHint = "", windowTitle = "", tier = "full", modelEffort = "" } = {}) {
  const agent = detectAgentTarget(appHint, windowTitle);
  if (!agent) return null;
  const cleaned = String(text ?? "").trim();
  if (!cleaned || TRIVIAL_ACK.test(cleaned)) return null;

  const llmLabel = formatEffortLabel(modelEffort);
  if (llmLabel) return llmLabel;

  const units = shortDictationUnits(cleaned);
  // Only trigger on full/minimal (or brief) when substantial or actionable
  if (tier !== "full" && tier !== "minimal" && tier !== "brief") return null;
  if (units < 5) return null;

  const urgent = URGENCY_CUE.test(cleaned);
  const ultraHits = (cleaned.match(ULTRA_DEPTH_CUE) ?? []).length;
  const highHits = (cleaned.match(HIGH_COMPLEXITY_CUE) ?? []).length;
  const medHits = (cleaned.match(MEDIUM_COMPLEXITY_CUE) ?? []).length;
  const simple = SIMPLE_TASK_CUE.test(cleaned);
  const listItems = (cleaned.match(/(?:^|\n)\s*(?:\d+[.、)]|[-•*])\s+/gu) ?? []).length;
  const paragraphs = cleaned.split(/\n{2,}/u).filter(Boolean).length;

  let score = 0;
  // Length & structural breadth
  if (units >= 220) score += 4;
  else if (units >= 120) score += 3;
  else if (units >= 60) score += 2;
  else if (units >= 26) score += 1;

  if (listItems >= 4) score += 2;
  else if (listItems >= 2) score += 1;
  if (paragraphs >= 3) score += 1;

  // Engineering difficulty signals
  score += Math.min(ultraHits, 2) * 3;
  score += Math.min(highHits, 3) * 2;
  if (medHits >= 1) score += 1;
  if (simple && highHits === 0 && ultraHits === 0) score -= 1;

  // Urgency pulls simple/moderate tasks toward faster execution, while preserving high rigor for deep bugs
  if (urgent && ultraHits === 0 && highHits <= 1 && units < 120) {
    score -= 2;
  }

  // Ultra Fast: urgent low-difficulty ask
  if (urgent && score <= 1) {
    return "Effort Ultra Fast";
  }
  if (score <= 1) return "Effort Low";
  if (score <= 3) return "Effort Medium";
  if (score <= 6) return "Effort High";
  if (score <= 8 || (ultraHits === 0 && units < 180)) return "Effort Extra High";
  return "Effort Ultra";
}
