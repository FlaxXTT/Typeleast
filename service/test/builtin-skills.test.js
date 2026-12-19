import test from "node:test";
import assert from "node:assert/strict";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { libraryRequest } from "../lib/agent-library.js";

test("built-in reframe skill is available in list, wheel, preview, and invoke, and stays deleted when removed", async t => {
  const dir = await mkdtemp(join(tmpdir(), "typeleast-builtins-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const storage = join(dir, "agent-library.json");

  const defaultList = await libraryRequest({ action: "list" }, { storage });
  assert.equal(defaultList.items.length, 0);

  const listed = await libraryRequest({ action: "list" }, { storage, includeBuiltins: true });
  const reframe = listed.items.find(item => item.name === "reframe");
  assert.ok(reframe, "built-in reframe skill should be listed");
  assert.equal(reframe.kind, "skill");
  assert.equal(reframe.folderCategory, "planning");
  assert.ok(!("builtinKey" in reframe), "internal builtinKey should not leak into public item");

  const wheel = await libraryRequest({ action: "list", surface: "wheel" }, { storage, includeBuiltins: true });
  assert.ok(wheel.items.some(item => item.id === reframe.id), "reframe should appear in wheel");

  const invoked = await libraryRequest({ action: "invoke", items: [reframe.id] }, { storage, includeBuiltins: true });
  assert.match(invoked.text, /^Teach the operator the expert words for what they are building\./u);
  assert.match(invoked.text, /Open every link and confirm it uses the term that way\. Cut any citation you can't confirm\. No padding\.$/u);

  const preview = await libraryRequest({ action: "skill-preview", items: [reframe.id] }, { storage, includeBuiltins: true });
  assert.match(preview.text, /^---\nname: reframe\n/u);
  assert.match(preview.text, /disable-model-invocation: true/u);

  const deleted = await libraryRequest({ action: "delete-library-items", items: [reframe.id] }, { storage, includeBuiltins: true });
  assert.equal(deleted.deleted, 1);

  const afterDelete = await libraryRequest({ action: "list" }, { storage, includeBuiltins: true });
  assert.equal(afterDelete.items.some(item => item.name === "reframe"), false);
});
