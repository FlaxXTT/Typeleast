/**
 * Built-in MCP client for prompts.chat (https://prompts.chat/api/mcp).
 *
 * Uses standard Streamable HTTP JSON-RPC (`tools/call`) with zero extra dependencies
 * and no API key required for search_prompts / get_prompt. Includes a lightweight
 * TTL cache and Chinese-to-English search assist so Chinese queries hit rich results.
 *
 * @module typeleast-service/prompts-chat
 */
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { libraryRequest } from "./agent-library.js";

export const PROMPTS_CHAT_MCP_URL = "https://prompts.chat/api/mcp";
const CACHE_TTL_MS = 10 * 60 * 1000;
const REQUEST_TIMEOUT_MS = 8000;

const ZH_SEARCH_MAP = [
  [/代码审查|代码评审|检视代码|review/iu, "code review"],
  [/安全审计|漏洞|安全检查|安全/iu, "security audit"],
  [/重构|优化代码|架构/iu, "refactor architecture"],
  [/调试|排查|排错|报错|bug/iu, "debug"],
  [/单元测试|测试|用例/iu, "unit test"],
  [/周报|日报|汇报/iu, "weekly report"],
  [/邮件|商务邮件|回复邮件/iu, "email"],
  [/翻译|润色|英文写作/iu, "translator writing"],
  [/总结|摘要|纪要/iu, "summarize"],
  [/数据库|sql|查询/iu, "sql database"],
  [/前端|ui|界面|css/iu, "frontend ui"],
  [/后端|接口|api/iu, "backend api"],
  [/算法|数据结构/iu, "algorithm"],
  [/产品经理|需求|prd/iu, "product manager"],
  [/面试|简历/iu, "interview"],
  [/写作|文案|文章|公众号|小红书/iu, "copywriting"],
  [/提示词|prompt/iu, "prompt engineer"],
  [/学习|教学|老师|解释/iu, "tutor explain"],
  [/git|提交|commit/iu, "git commit"],
  [/linux|终端|命令行|脚本/iu, "linux terminal"],
];

/** Map Chinese search intent to English keywords for prompts.chat when helpful. */
export function normalizeSearchQuery(rawQuery) {
  const trimmed = String(rawQuery ?? "").trim();
  if (!trimmed) return { original: "", effective: "" };
  if (!/\p{Script=Han}/u.test(trimmed)) return { original: trimmed, effective: trimmed };
  const mapped = [];
  for (const [pattern, english] of ZH_SEARCH_MAP) {
    if (pattern.test(trimmed)) mapped.push(english);
  }
  const latin = (trimmed.match(/[A-Za-z0-9][A-Za-z0-9._+-]*/gu) ?? []).join(" ");
  if (mapped.length > 0) {
    const combined = [...new Set([...mapped, ...(latin ? [latin] : [])])].join(" ").trim();
    return { original: trimmed, effective: combined };
  }
  return { original: trimmed, effective: latin || trimmed };
}

function parseMcpToolPayload(rpc) {
  if (rpc?.error) {
    const err = new Error(rpc.error.message || "prompts.chat MCP error");
    err.code = "prompts-chat-rpc";
    throw err;
  }
  const blocks = Array.isArray(rpc?.result?.content) ? rpc.result.content : [];
  const textBlock = blocks.find(b => b?.type === "text" && typeof b.text === "string");
  if (!textBlock) return null;
  try {
    return JSON.parse(textBlock.text);
  } catch {
    return { rawText: textBlock.text };
  }
}

async function callMcpTool(name, args, { fetchImpl = globalThis.fetch, signal } = {}) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(new DOMException("prompts.chat timeout", "TimeoutError")), REQUEST_TIMEOUT_MS);
  const onAbort = () => controller.abort(signal.reason);
  signal?.addEventListener?.("abort", onAbort, { once: true });
  try {
    const res = await fetchImpl(PROMPTS_CHAT_MCP_URL, {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        "Accept": "application/json, text/event-stream",
      },
      body: JSON.stringify({
        jsonrpc: "2.0",
        id: Date.now(),
        method: "tools/call",
        params: { name, arguments: args },
      }),
      signal: controller.signal,
    });
    if (!res.ok) {
      const err = new Error(`prompts.chat HTTP ${res.status}`);
      err.code = "prompts-chat-http";
      throw err;
    }
    const rpc = await res.json();
    return parseMcpToolPayload(rpc);
  } finally {
    clearTimeout(timer);
    signal?.removeEventListener?.("abort", onAbort);
  }
}

const searchCache = new Map();
const promptCache = new Map();

function readCache(cache, key, now = Date.now()) {
  const entry = cache.get(key);
  if (!entry) return undefined;
  if (now - entry.ts > CACHE_TTL_MS) {
    cache.delete(key);
    return undefined;
  }
  return entry.value;
}

function writeCache(cache, key, value, now = Date.now()) {
  if (cache.size >= 64) cache.delete(cache.keys().next().value);
  cache.set(key, { ts: now, value });
}

function normalizePromptSummary(item) {
  return {
    id: String(item?.id ?? ""),
    slug: String(item?.slug ?? ""),
    title: String(item?.title ?? "").trim() || "Untitled Prompt",
    description: String(item?.description ?? "").trim(),
    contentPreview: String(item?.contentPreview ?? item?.content ?? "").trim(),
    category: String(item?.category ?? "").trim(),
    tags: Array.isArray(item?.tags) ? item.tags.map(t => String(t)).filter(Boolean).slice(0, 6) : [],
    author: String(item?.author ?? "").trim(),
    votes: Number.isFinite(Number(item?.votes)) ? Number(item.votes) : 0,
    link: typeof item?.link === "string" && /^https:\/\/prompts\.chat\//u.test(item.link) ? item.link : "",
  };
}

/** Search public prompts from prompts.chat MCP. */
export async function searchPromptsChat({ query, limit = 12, fetchImpl, signal, useCache = true } = {}) {
  const { original, effective } = normalizeSearchQuery(query);
  const safeLimit = Math.max(1, Math.min(20, Number(limit) || 12));
  if (!effective) return { query: original, effectiveQuery: "", count: 0, prompts: [] };

  const cacheKey = `${effective.toLowerCase()}::${safeLimit}`;
  if (useCache) {
    const cached = readCache(searchCache, cacheKey);
    if (cached) return { ...cached, query: original, cached: true };
  }

  const payload = await callMcpTool("search_prompts", { query: effective, limit: safeLimit }, { fetchImpl, signal });
  const prompts = Array.isArray(payload?.prompts)
    ? payload.prompts.map(normalizePromptSummary).filter(p => p.id)
    : [];
  const result = { query: original, effectiveQuery: effective, count: prompts.length, prompts };
  if (useCache) writeCache(searchCache, cacheKey, result);
  return result;
}

/** Fetch full prompt content by ID from prompts.chat MCP. */
export async function getPromptChat({ id, fetchImpl, signal, useCache = true } = {}) {
  const cleanId = String(id ?? "").trim();
  if (!cleanId) throw Object.assign(new Error("prompt id required"), { code: "invalid-request" });

  if (useCache) {
    const cached = readCache(promptCache, cleanId);
    if (cached) return { ...cached, cached: true };
  }

  const payload = await callMcpTool("get_prompt", { id: cleanId }, { fetchImpl, signal });
  if (!payload || typeof payload.content !== "string") {
    throw Object.assign(new Error("prompt not found"), { code: "not-found" });
  }
  const result = {
    ...normalizePromptSummary(payload),
    content: payload.content,
  };
  if (useCache) writeCache(promptCache, cleanId, result);
  return result;
}

function safeSlug(value) {
  return String(value ?? "prompt").toLowerCase().replace(/[^a-z0-9]+/gu, "-").replace(/^-+|-+$/gu, "").slice(0, 48) || "prompt";
}

function yamlQuoted(value) {
  return JSON.stringify(String(value ?? "").replace(/[\r\n]+/gu, " ").trim().slice(0, 200));
}

/** Import a prompts.chat template into TypeLeast's local Markdown Skill library (available in Harness EQ). */
export async function importPromptAsSkill({ stateDir, prompt }) {
  if (!stateDir) throw Object.assign(new Error("stateDir required"), { code: "invalid-request" });
  const title = String(prompt?.title ?? "").trim();
  const content = String(prompt?.content ?? "").trim();
  if (!title || !content) throw Object.assign(new Error("title and content required"), { code: "invalid-request" });

  const description = String(prompt?.description ?? "").trim() || `Imported from prompts.chat: ${title}`;
  const link = typeof prompt?.link === "string" && /^https:\/\/prompts\.chat\//u.test(prompt.link) ? prompt.link : "";
  const frontmatter = [
    "---",
    `name: ${yamlQuoted(title)}`,
    `description: ${yamlQuoted(description)}`,
    ...(link ? [`source: ${yamlQuoted(link)}`] : []),
    "---",
    "",
    content,
    "",
  ].join("\n");

  const tempDir = await mkdtemp(join(tmpdir(), "typeleast-prompt-skill-"));
  const filePath = join(tempDir, `${safeSlug(prompt?.slug || title)}.md`);
  try {
    await writeFile(filePath, frontmatter, "utf8");
    const storage = join(stateDir, "agent-library.json");
    const preview = await libraryRequest({ action: "preview-import", paths: [filePath] }, { storage });
    const confirmed = await libraryRequest({
      action: "confirm-import",
      paths: [filePath],
      token: preview.token,
      modes: { [filePath]: "full" },
      centralizeMarkdown: true,
    }, { storage });
    return { ok: true, title, imported: confirmed.importedFiles ?? {} };
  } finally {
    await rm(tempDir, { recursive: true, force: true }).catch(() => {});
  }
}

/** Register built-in prompts.chat remote MCP into TypeLeast's managed MCP library (for Harness EQ). */
export async function registerPromptsChatMcp({ stateDir }) {
  if (!stateDir) throw Object.assign(new Error("stateDir required"), { code: "invalid-request" });
  const tempDir = await mkdtemp(join(tmpdir(), "typeleast-prompt-mcp-"));
  const configPath = join(tempDir, "mcp.json");
  try {
    await writeFile(configPath, JSON.stringify({
      mcpServers: {
        prompts_chat: {
          url: PROMPTS_CHAT_MCP_URL,
          description: "Search and fetch community AI prompts from prompts.chat",
        },
      },
    }, null, 2), "utf8");
    const storage = join(stateDir, "agent-library.json");
    const preview = await libraryRequest({ action: "preview-import", paths: [configPath] }, { storage });
    const confirmed = await libraryRequest({
      action: "confirm-import",
      paths: [configPath],
      token: preview.token,
      modes: { [configPath]: "full" },
    }, { storage });
    return { ok: true, name: "prompts_chat", url: PROMPTS_CHAT_MCP_URL, imported: confirmed.importedFiles ?? {} };
  } finally {
    await rm(tempDir, { recursive: true, force: true }).catch(() => {});
  }
}
