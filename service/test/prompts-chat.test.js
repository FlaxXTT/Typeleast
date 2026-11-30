import test from "node:test";
import assert from "node:assert/strict";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  getPromptChat,
  importPromptAsSkill,
  normalizeSearchQuery,
  PROMPTS_CHAT_MCP_URL,
  registerPromptsChatMcp,
  searchPromptsChat,
} from "../lib/prompts-chat.js";
import { libraryRequest } from "../lib/agent-library.js";

test("normalizeSearchQuery maps Chinese intents to English keywords and keeps English intact", () => {
  assert.deepEqual(normalizeSearchQuery("code review"), { original: "code review", effective: "code review" });
  const zh = normalizeSearchQuery("帮我找一个代码审查和安全审计的提示词");
  assert.match(zh.effective, /code review/);
  assert.match(zh.effective, /security audit/);
  assert.equal(normalizeSearchQuery("  ").effective, "");
});

test("searchPromptsChat and getPromptChat parse prompts.chat MCP JSON-RPC responses and cache", async () => {
  let calls = 0;
  const fetchImpl = async (url, init) => {
    calls += 1;
    assert.equal(url, PROMPTS_CHAT_MCP_URL);
    const body = JSON.parse(init.body);
    if (body.params.name === "search_prompts") {
      return {
        ok: true,
        status: 200,
        json: async () => ({
          result: {
            content: [{
              type: "text",
              text: JSON.stringify({
                query: body.params.arguments.query,
                count: 1,
                prompts: [{
                  id: "p-123",
                  slug: "code-reviewer",
                  title: "Code Reviewer",
                  description: "Reviews pull requests carefully",
                  contentPreview: "Act as a senior engineer...",
                  category: "Development",
                  tags: ["Code", "Review"],
                  author: "alice",
                  votes: 42,
                  link: "https://prompts.chat/prompts/p-123_code-reviewer",
                }],
              }),
            }],
          },
        }),
      };
    }
    return {
      ok: true,
      status: 200,
      json: async () => ({
        result: {
          content: [{
            type: "text",
            text: JSON.stringify({
              id: "p-123",
              slug: "code-reviewer",
              title: "Code Reviewer",
              description: "Reviews pull requests carefully",
              content: "Act as a senior engineer and review the diff for bugs and security issues.",
              category: "Development",
              tags: ["Code", "Review"],
              author: "alice",
              link: "https://prompts.chat/prompts/p-123_code-reviewer",
            }),
          }],
        },
      }),
    };
  };

  const first = await searchPromptsChat({ query: "代码审查", limit: 5, fetchImpl, useCache: true });
  assert.equal(first.count, 1);
  assert.equal(first.prompts[0].id, "p-123");
  assert.equal(first.prompts[0].title, "Code Reviewer");
  assert.equal(calls, 1);

  // Second identical search hits cache
  const cached = await searchPromptsChat({ query: "代码审查", limit: 5, fetchImpl, useCache: true });
  assert.equal(cached.cached, true);
  assert.equal(calls, 1);

  const detail = await getPromptChat({ id: "p-123", fetchImpl, useCache: false });
  assert.match(detail.content, /senior engineer/);
  assert.equal(calls, 2);
});

test("importPromptAsSkill and registerPromptsChatMcp populate TypeLeast agent-library.json", async () => {
  const dir = await mkdtemp(join(tmpdir(), "typeleast-prompts-chat-test-"));
  try {
    const skillRes = await importPromptAsSkill({
      stateDir: dir,
      prompt: {
        slug: "code-reviewer",
        title: "Code Reviewer",
        description: "Reviews diffs carefully",
        content: "Review the staged diff for correctness, security, and missing tests.",
        link: "https://prompts.chat/prompts/p-123_code-reviewer",
      },
    });
    assert.equal(skillRes.ok, true);

    const mcpRes = await registerPromptsChatMcp({ stateDir: dir });
    assert.equal(mcpRes.ok, true);
    assert.equal(mcpRes.url, PROMPTS_CHAT_MCP_URL);

    const listed = await libraryRequest({ action: "list" }, { storage: join(dir, "agent-library.json") });
    const allItems = listed.items ?? [...(listed.skills ?? []), ...(listed.mcps ?? [])];
    assert.ok(allItems.some(s => s.kind === "skill" && (/code reviewer/iu.test(s.name) || /code-reviewer/iu.test(s.id))));
    assert.ok(allItems.some(m => m.kind === "mcp" && m.name === "prompts_chat"));
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});
