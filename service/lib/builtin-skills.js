import { fingerprint } from "./agent-config.js";

const REFRAME_SOURCE = "https://github.com/cursor/plugins/blob/main/pstack/skills/reframe/SKILL.md";
const REFRAME_DESCRIPTION =
  "Teach the expert words for what the operator is building, borrow words from neighboring fields that solved the same problem, then rewrite their description with them. Use for /reframe.";

const REFRAME_BODY = [
  "Teach the operator the expert words for what they are building. Start from their own files, code and description, not a summary.",
  "",
  "If their description could name more than one problem, first list the two or three problems it could be, each with the one term that names it and the sign that would tell it apart from the others. Then teach the words for the most likely one and say why you picked it.",
  "",
  "1. Give 8 to 12 terms, ranked by how much each would change what gets built. For each, give the word and its meaning in one plain sentence, the part of their description it names, one real project, paper or system that uses it that way, with a link, and what it lets them ask an agent for.",
  "2. Pick 2 or 3 neighboring fields that solved the same shape of problem under other names. For each, say what carries over, where the analogy breaks, and which terms come back.",
  "3. Name what they didn't mention but should care about.",
  "4. Rewrite their description with the new words.",
  "",
  "Open every link and confirm it uses the term that way. Cut any citation you can't confirm. No padding.",
].join("\n");

const REFRAME_MARKDOWN = [
  "---",
  "name: reframe",
  `description: "${REFRAME_DESCRIPTION}"`,
  "disable-model-invocation: true",
  "---",
  "",
  REFRAME_BODY,
  "",
].join("\n");

const REFRAME_DIGEST = fingerprint(REFRAME_MARKDOWN);
const REFRAME_ID = "skill:" + fingerprint(REFRAME_BODY);

export const BUILTIN_SKILLS = Object.freeze([
  Object.freeze({
    builtinKey: "reframe",
    markdown: REFRAME_MARKDOWN,
    item: Object.freeze({
      id: REFRAME_ID,
      kind: "skill",
      imported: true,
      dependencies: false,
      builtinKey: "reframe",
      name: "reframe",
      description: REFRAME_DESCRIPTION,
      folderCategory: "planning",
      wheelPreview: Object.freeze({ icon: "idea", summary: "精准重构需求词汇" }),
      markdownDigest: REFRAME_DIGEST,
      sources: Object.freeze([Object.freeze({ agent: "github", path: REFRAME_SOURCE })]),
      body: REFRAME_BODY,
    }),
  }),
]);

export function ensureBuiltinSkills(library) {
  const dismissed = new Set(Array.isArray(library.dismissedBuiltins) ? library.dismissedBuiltins : []);
  let added = false;
  for (const entry of BUILTIN_SKILLS) {
    if (dismissed.has(entry.builtinKey)) continue;
    const exists = library.skills.some(item => item.builtinKey === entry.builtinKey || item.id === entry.item.id);
    if (exists) continue;
    library.skills.push({
      ...entry.item,
      wheelPreview: { ...entry.item.wheelPreview },
      sources: entry.item.sources.map(source => ({ ...source })),
    });
    const records = library.markdown ??= {};
    if (records[entry.item.markdownDigest] !== entry.markdown) {
      records[entry.item.markdownDigest] = entry.markdown;
    }
    added = true;
  }
  return added;
}
