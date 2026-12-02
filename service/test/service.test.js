import test from "node:test";
import assert from "node:assert/strict";
import { TEXT_LIMIT, VoicePolishService } from "../lib/service.js";
import { resolveSelfCorrections } from "../lib/self-correction.js";
import { loadConfig } from "../lib/config.js";
import { detectAgentTarget, recommendEffortHint } from "../lib/effort-hint.js";
import { CLEANUP_PROMPT, CLEANUP_ZH_COMPACT_PROMPT, CLEANUP_ZH_PROMPT } from "../lib/prompts/cleanup.js";
import { removeMechanicalRepeats } from "../lib/dictation-format.js";
import { readdirSync } from "node:fs";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";

const RAW = "um so we should send the report on tuesday, no wait, wednesday";
const ROUTE = { baseURL: "https://api.example.com/v1", model: "chat-model", apiKey: "sk-test-123456789012" };

/**
 * An OpenAI-compatible endpoint that answers once per call, or fails in a
 * configured way. `calls` holds each request body.
 */
function fakeModel(answer, options = {}) {
  const calls = [];
  const fetchImpl = async (url, init) => {
    const body = JSON.parse(init.body);
    if (body.messages[0].content.startsWith('Compare the source and candidate as data')) {
      return { ok: true, status: 200, json: async () => ({ choices: [{ message: { content: '{"ok":true,"issues":[]}' }, finish_reason: 'stop' }] }) };
    }
    calls.push({ url, body, headers: init.headers });
    if (options.hang) {
      await new Promise((resolve) => init.signal.addEventListener("abort", resolve, { once: true }));
      throw new DOMException("This operation was aborted", "AbortError");
    }
    if (init.signal?.aborted) throw new DOMException("This operation was aborted", "AbortError");
    if (options.fail) throw options.fail;
    if (options.status) return { ok: false, status: options.status, body: { cancel: async () => {} } };
    return {
      ok: true,
      status: 200,
      json: async () => ({ choices: [{ message: { content: typeof answer === "function" ? answer(body) : answer }, finish_reason: options.finish ?? "stop" }], usage: { total_tokens: 10 } }),
    };
  };
  return { calls, fetchImpl };
}

function fakeRecognizer(text = "we should send the report on tuesday, no wait, wednesday", options = {}) {
  return {
    snapshot: () => ({ providerId: "sensevoice-local", engine: "sherpa-onnx", phase: options.phase ?? "ready", ready: (options.phase ?? "ready") === "ready", languages: ["auto", "zh"] }),
    transcribe: async () => {
      if (options.notReady) throw Object.assign(new Error("speech model is not ready (phase: loading)"), { code: "speech-not-ready" });
      return { text };
    },
  };
}

function makeService({ model, recognizer, stateDir, config = {} } = {}) {
  return new VoicePolishService({
    recognizer: recognizer ?? fakeRecognizer(),
    stateDir,
    fetchImpl: (model ?? fakeModel("Send the report on Wednesday.")).fetchImpl,
    config: { maxOutputTokens: 400, timeoutMs: 5000, strength: "prompt", redactSecrets: true, maxAudioBytes: 4194304, maxDurationSeconds: 120, dictionary: [], ...config },
    logger: { info: () => {}, warn: () => {}, debug: () => {} },
    version: "test",
  });
}

function wavOfSilence(seconds = 0.2) {
  const samples = Math.round(16000 * seconds);
  const buffer = Buffer.alloc(44 + samples * 2);
  buffer.write("RIFF", 0, "ascii"); buffer.writeUInt32LE(36 + samples * 2, 4); buffer.write("WAVE", 8, "ascii");
  buffer.writeUInt32LE(16, 16); buffer.writeUInt16LE(1, 20); buffer.writeUInt16LE(1, 22);
  buffer.writeUInt32LE(16000, 24); buffer.writeUInt32LE(32000, 28); buffer.writeUInt16LE(2, 32); buffer.writeUInt16LE(16, 34);
  buffer.write("data", 36, "ascii"); buffer.writeUInt32LE(samples * 2, 40);
  return buffer;
}

test("progress retains new requests and recently updated requests at capacity", () => {
  const service = makeService();
  for (let index = 0; index < 20; index++) {
    service.setProgress(`request-${index}`, { stage: "recognizing", completed: 0, total: 0 });
  }
  service.setProgress("request-0", { stage: "generating", completed: 0, total: 1 });
  service.setProgress("request-20", { stage: "generating", completed: 0, total: 1 });
  assert.equal(service.taskProgress("request-0").stage, "generating");
  assert.equal(service.taskProgress("request-1").stage, "waiting");
  assert.equal(service.taskProgress("request-20").stage, "generating");
  assert.equal(service.progress.size, 20);
});

test("short cleanup progress only starts when either input path invokes the model", async () => {
  const rawText = "send the report on tuesday";
  const model = fakeModel(JSON.stringify({ text: "Send the report on Tuesday.", corrections: [] }));
  const fetch = model.fetchImpl;
  let requestId = "local";
  const modelStages = [];
  model.fetchImpl = (...args) => {
    modelStages.push(service.taskProgress(requestId).stage);
    return fetch(...args);
  };
  const recognizer = fakeRecognizer(rawText);
  recognizer.transcribe = async () => {
    assert.equal(service.taskProgress(requestId).stage, "recognizing");
    return { text: rawText };
  };
  const service = makeService({ model, recognizer });
  const shortCleanup = { maxUnits: 25, fullAbove: 100 };
  await service.transcribeAndPolish({ audio: wavOfSilence(), llm: ROUTE, shortCleanup, requestId });
  requestId = "online";
  await service.polish({ rawText, llm: ROUTE, shortCleanup, requestId });
  requestId = "raw-only";
  await service.polish({ rawText, llm: ROUTE, shortCleanup, requestId, skipCleanup: true });
  assert.deepEqual(modelStages, ["generating", "generating"]);
  assert.equal(service.taskProgress("raw-only").stage, "waiting");
});

test("explicit speech retractions reach short cleanup and its fallback as final wording only", async () => {
  const rawText = "A A A B B B 啊说错了说错了，应该是 C C C 。";
  const model = fakeModel('{"text":"C。","corrections":[]}');
  const service = makeService({ model });
  const request = { rawText, llm: ROUTE, shortCleanup: { maxUnits: 25, fullAbove: 100 } };
  const result = await service.polish(request);
  assert.equal(result.raw, rawText);
  assert.equal(result.text, "C。");
  assert.equal(JSON.parse(model.calls[0].body.messages[1].content).raw_asr_transcript, "C。");
  assert.equal((await service.polish({ ...request, llm: undefined })).text, "C。");
  assert.equal((await service.polish({ ...request, skipCleanup: true })).text, rawText);
  assert.equal((await makeService({ model: fakeModel("", { status: 503 }) }).polish(request)).text, "C。");
});

test("corrections keep surrounding instructions, and quoted corrections are still content", async () => {
  const service = makeService();
  const result = await service.polish({ rawText: "先准备材料，等15分钟，说错了，应该是25分钟，然后出门。", language: "zh" });
  assert.equal(result.text, "先准备材料，等25分钟，然后出门。");
  const quoted = "他说：“A 说错了，应该是 B。”";
  assert.equal((await service.polish({ rawText: quoted })).text, quoted);
  const reported = "他刚才说错了，应该是周四。";
  assert.equal((await service.polish({ rawText: reported })).text, reported);
  const model = fakeModel('{"text":"请把文件交给王芳。"}');
  const interpreted = await makeService({ model }).polish({ rawText: "请把文件交给李明，说错了，应该是王芳。",
    llm: ROUTE, shortCleanup: { maxUnits: 25, fullAbove: 100 } });
  assert.match(model.calls[0].body.messages[0].content, /explicit spoken correction/u);
  assert.equal(interpreted.text, "请把文件交给王芳。");
});

test("a direct recipient correction reaches both models with the final addressee and the unrelated instructions intact", async t => {
  const rawText = "红盒给小陈，改给小周，他签字后再开；蓝盒留这儿。";
  const corrected = "红盒给小周，他签字后再开；蓝盒留这儿。";
  const reversed = "红盒给小周，改给小陈，他签字后再开；蓝盒留这儿。";
  const apple = { baseURL: "http://127.0.0.1/typeleast-apple-intelligence", model: "apple-intelligence" };
  for (const llm of [apple, ROUTE]) {
    const service = makeService();
    const calls = t.mock.method(service, "complete", async ({ user }) => {
      const source = llm === apple ? user : JSON.parse(user).raw_asr_transcript;
      return { text: source === rawText ? reversed : source, attempts: 1 };
    });
    const result = await service.polish({ rawText, llm });
    assert.equal(calls.mock.callCount(), 1);
    assert.equal(result.raw, rawText);
    assert.equal(result.text, corrected);
    assert.equal(result.fallback, false);
    assert.equal((await service.polish({ rawText, llm, skipCleanup: true })).text, rawText);
  }
});

test("ambiguous handoffs, quotations and separately ordered actions keep both recipients", () => {
  for (const source of [
    "小吴问：红盒给小陈，改给小周吗？",
    "她说红盒给小陈，改给小周。",
    "红盒给小陈，改给小周，还没定。",
    "红盒给小陈，可能改给小周。",
    "如果红盒给小陈，改给小周。",
    "不要把红盒给小陈，改给小周。",
    "红盒先给小陈，改给小周。",
    "过去已经把红盒给小陈，改给小周。",
    "红盒给小陈签字，改给小周。",
    "红盒给小陈，蓝盒改给小周。",
    "请照录「红盒给小陈，改给小周」。",
    "他引用的是‘红盒给小陈，改给小周’这句话。",
  ]) assert.equal(resolveSelfCorrections(source).text, source);
  assert.equal(resolveSelfCorrections("把文件交给李老师，改给王老师，改给周老师。").text, "把文件交给周老师。");
});

test('language conversion uses the recognizer\'s effective language, not an unsupported saved hint', async () => {
  const recognizer = { transcribe: async () => ({ text: '会社の設定', language: 'auto', detectedLanguage: null }) };
  const service = makeService({ recognizer });
  const result = await service.transcribe(Buffer.alloc(0), 'zh');
  assert.equal(result.language, 'auto');
  assert.equal(result.text, '会社の設定');
});

test("a clean transcript is polished with the user's own route", async () => {
  const model = fakeModel("Send the report on Wednesday.");
  const service = makeService({ model });
  const result = await service.polish({ rawText: RAW, strength: "prompt", llm: ROUTE });
  assert.equal(result.fallback, false);
  assert.equal(result.text, "Send the report on Wednesday.");
  assert.equal(result.provider, "custom:api.example.com");
  assert.equal(result.model, "chat-model");
  assert.equal(model.calls.length, 1);
  assert.equal(model.calls[0].url, "https://api.example.com/v1/chat/completions");
  assert.equal(model.calls[0].body.model, "chat-model");
  assert.equal(service.snapshot().provider, "custom:api.example.com", "/health names the last route, never the key");
  assert.ok(!JSON.stringify(service.snapshot()).includes(ROUTE.apiKey));
});

test("without an API key the tidied transcript is held and nothing is called", async () => {
  const model = fakeModel("should not be used");
  const service = makeService({ model });
  const result = await service.polish({ rawText: "呃，我们周三把报告发出去吧。", strength: "prompt" });
  assert.ok(result.fallback || result.uncertain, 'not a clean pass');
  assert.equal(result.reason, "no-api-key");
  assert.equal(result.text, "我们周三把报告发出去。");
  assert.equal(model.calls.length, 0);
  assert.equal(result.reason, "no-api-key");
  // A malformed route counts as no route: it is never half-used.
  const insecure = await service.polish({ rawText: RAW, llm: { ...ROUTE, baseURL: "http://api.example.com/v1" } });
  assert.equal(insecure.reason, "no-api-key");
  assert.equal(model.calls.length, 0);
  assert.notEqual(result.text, '', 'a result is inserted, never held');
  assert.equal(result.clarification, undefined);
});

test("the model gets the cleanup prompt, the learned description and the transcript as JSON", async () => {
  const model = fakeModel("Send the report on Wednesday.");
  const service = makeService({ model });
  await service.polish({ rawText: RAW, strength: "prompt", appHint: "com.apple.mail", llm: ROUTE, profile: "写周报的产品经理" });
  const [system, user] = model.calls[0].body.messages;
  assert.equal(system.role, "system");
  assert.ok(system.content.startsWith(CLEANUP_PROMPT));
  assert.match(system.content, /User background \(learned from earlier dictations\): 写周报的产品经理/);
  assert.match(system.content, /Application identifier: "com\.apple\.mail"/);
  assert.doesNotMatch(system.content, /Window title:|Text before the cursor:/);
  assert.equal(user.role, "user");
  assert.deepEqual(JSON.parse(user.content), { raw_asr_transcript: RAW });
  assert.equal(model.calls[0].body.messages.length, 2);
});

test("saving the ASR Engineering prompt changes the next dictation on both recognition paths", async (t) => {
  const stateDir = await mkdtemp(join(tmpdir(), "typeleast-asr-prompt-"));
  t.after(() => rm(stateDir, { recursive: true, force: true }));
  const file = join(stateDir, "asr-engineering.md");
  const model = fakeModel('{"text":"Send the report on Wednesday."}');
  const service = makeService({ model, stateDir });
  const input = { rawText: RAW, llm: ROUTE };
  const currentPrompt = () => model.calls.at(-1).body.messages[0].content;

  await service.polish(input);
  assert.equal(currentPrompt(), CLEANUP_PROMPT);

  await writeFile(file, "  Preserve the original paragraph breaks.  ");
  await service.polish({ ...input, profile: "研究者", fieldContext: { before: "项目邮件" } });
  assert.match(currentPrompt(), /^Preserve the original paragraph breaks\./);
  assert.match(currentPrompt(), /User background .*研究者/);
  assert.match(currentPrompt(), /JSON \{"text":"\.\.\."\}/u);
  assert.match(currentPrompt(), /Text before the cursor: "项目邮件"/);
  assert.ok(!currentPrompt().includes(CLEANUP_PROMPT));

  await writeFile(file, "Keep each sentence short.");
  const result = await service.transcribeAndPolish({ audio: wavOfSilence(), llm: ROUTE });
  assert.equal(result.fallback, false);
  assert.match(currentPrompt(), /^Keep each sentence short\./);

  await service.polish({ ...input, translateTo: "en" });
  assert.doesNotMatch(currentPrompt(), /Keep each sentence short/);

  await rm(file);
  await service.polish(input);
  assert.equal(currentPrompt(), CLEANUP_PROMPT);
});

test("legacy short prompt files remain intact while the full prompt controls both dictation entries at every length", async t => {
  const stateDir = await mkdtemp(join(tmpdir(), "typeleast-legacy-prompts-"));
  t.after(() => rm(stateDir, { recursive: true, force: true }));
  const legacyFiles = [
    ["brief-cleanup.md", "Use my retired brief wording.\n"],
    ["minimal-cleanup.md", "Use my retired minimal wording.\n"],
  ];
  for (const [name, value] of legacyFiles) await writeFile(join(stateDir, name), value);

  const policy = { maxUnits: 25, fullAbove: 100, useSmallModel: true, route: { ...ROUTE, model: "retired-small" } };
  const note = "发给研发组之前，请先把原始记录核对一遍，再和项目组讨论。";
  for (const custom of ["", "Keep the author's terms as spoken."]) {
    await writeFile(join(stateDir, "asr-engineering.md"), custom);
    for (const rawText of ["收到。", note, note.repeat(5)]) {
      const model = fakeModel(JSON.stringify({ text: rawText }));
      const service = makeService({ model, stateDir, recognizer: fakeRecognizer(rawText) });
      await service.polish({ rawText, llm: ROUTE, shortCleanup: policy });
      await service.transcribeAndPolish({ audio: wavOfSilence(), llm: ROUTE, shortCleanup: policy });
      assert.equal(model.calls.length, 2);
      for (const { body } of model.calls) {
        assert.equal(body.model, ROUTE.model);
        assert.ok(body.messages[0].content.startsWith(custom || CLEANUP_ZH_PROMPT));
        assert.doesNotMatch(body.messages[0].content, /retired brief wording|retired minimal wording/);
      }
    }
  }
  for (const [name, value] of legacyFiles) assert.equal(await readFile(join(stateDir, name), "utf8"), value);
});

test("a success reply inserts its text; corrections and intention come back for the history", async () => {
  const reply = JSON.stringify({ status: "success", "Terminology correction": [{ asr_error: "哭达", corrected_term: "CUDA", reason: "显存报错" }],
    "user intention": "1. 修复显存溢出", text: "修复 CUDA out of memory。" });
  const service = makeService({ model: fakeModel(reply) });
  const result = await service.polish({ rawText: "修复哭达 out of memory", llm: ROUTE });
  assert.equal(result.fallback, false);
  assert.equal(result.text, "修复 CUDA out of memory。");
  assert.deepEqual(result.corrections, [{ from: "哭达", to: "CUDA", reason: "显存报错" }]);
  assert.equal(result.intention, "1. 修复显存溢出");
});

test("punctuation cleanup preserves the literal code and quotes while dropping generated backticks", async () => {
  const reply = JSON.stringify({ status: "success", text: "禁止二级标题。，话术要简明。，运行 `a.,b` 和“好，。”" });
  const service = makeService({ model: fakeModel(reply) });
  const result = await service.polish({ rawText: "禁止二级标题", llm: ROUTE });
  assert.equal(result.text, "禁止二级标题。话术要简明。运行 a.,b 和“好，。”");
});

test("explicit spoken symbols render locally and ordinary mentions remain text", async () => {
  const model = fakeModel("Unused.");
  const service = makeService({ model });
  const cases = [
    ["井号。", "#"], ["输入一个艾特。", "@"], ["感叹号。", "!"], ["上标二。", "²"], ["逻辑或。", "∨"],
    ["逻辑或符号。", "∨"], ["双竖线。", "||"], ["脱字符。", "^"], ["井号、艾特、感叹号", "# @ !"],
    ["开会，感叹号。", "开会!"], ["开会结尾加感叹号。", "开会!"],
    ["A 逻辑或 B", "A ∨ B"], ["写 x 上标 2", "写 x²"], ["C 上标 -23", "C⁻²³"],
    ["井号空格 发布说明", "# 发布说明"], ["井号 27", "#27"],
    ["艾特小王，请看一下。", "@小王，请看一下。"], ["hello 艾特 example.com", "hello@example.com"],
    ["或", "或"], ["茶或咖啡都可以。", "茶或咖啡都可以。"], ["看一下井号键。", "看一下井号键。"],
    ["艾特一下小王。", "艾特一下小王。"], ["上标格式用来写指数。", "上标格式用来写指数。"],
    ["这里有一个标点符号，感叹号。", "这里有一个标点符号，感叹号。"],
    ["保留“感叹号”二字和 `井号`。", "保留“感叹号”二字和 `井号`。"],
  ];
  for (const [rawText, expected] of cases) {
    const result = await service.polish({ rawText, llm: ROUTE, skipCleanup: true });
    assert.equal(result.text, expected, rawText);
    assert.equal(result.raw, rawText);
  }
  assert.equal((await service.polish({ rawText: "上标三", llm: ROUTE })).text, "³");
  assert.equal(model.calls.length, 0);
});

test("cleanup preserves explicitly dictated symbols even when the model drops them", async () => {
  const rawText = "井号空格 发布说明\n逻辑或\n逻辑或";
  const model = fakeModel(JSON.stringify({ text: "发布说明\n∨" }));
  const service = makeService({ model, recognizer: fakeRecognizer(rawText) });
  const result = await service.transcribeAndPolish({ audio: wavOfSilence(), llm: ROUTE });
  assert.equal(result.text, "# 发布说明\n∨\n∨");
  assert.equal(result.raw, rawText);
  assert.match(model.calls[0].body.messages[0].content, /clearly dictates a symbol/u);
  assert.match(model.calls[0].body.messages[1].content, /# 发布说明/u);
  assert.equal((await service.polish({ rawText: "开会，感叹号。", task: "dictation" })).text, "开会!");
});

test("ordinary dictation strips generated Markdown from the Harness eq requirements without losing numbering or multiplication", async () => {
  const rawText = "扫描界面的展示与交互，第一，来源标识用图标；第二，列表形式保留长滚动列表；第三，左下角的元素稍大。Harness EQ 导入时删除拖入 Skill、Markdown 和 MCP 配置下方的小字。用 2 * 3 做计算示例。";
  const modelDraft = [
    "## 扫描界面的展示与交互", "",
    "1. **来源标识**：用图标展示来源。",
    "2. **列表形式**：保留长滚动列表。",
    "3. **页面调整**：放大左下角元素。", "",
    "### Harness EQ 导入",
    "- **具体修改**：删除拖入 Skill、Markdown 和 MCP 配置下方的小字。",
    "- 用 \x602 * 3\x60 做计算示例。",
  ].join("\n");
  const model = fakeModel(JSON.stringify({ text: modelDraft }));
  const service = makeService({ model });
  const result = await service.polish({ rawText, llm: ROUTE });
  assert.equal(result.fallback, false);
  assert.ok(model.calls[0].body.messages[0].content.startsWith(CLEANUP_ZH_PROMPT));
  assert.equal(result.text, [
    "扫描界面的展示与交互", "",
    "1. 来源标识：用图标展示来源。",
    "2. 列表形式：保留长滚动列表。",
    "3. 页面调整：放大左下角元素。", "",
    "Harness EQ 导入",
    "• 具体修改：删除拖入 Skill、Markdown 和 MCP 配置下方的小字。",
    "• 用 2 * 3 做计算示例。",
  ].join("\n"));
  const handoff = await service.polish({ rawText: rawText + "请整理后发给另一个 AI。", llm: ROUTE });
  assert.match(handoff.text, /[*][*]来源标识[*][*]/);
  const specificallyPlain = await service.polish({ rawText: rawText + "发给另一个 AI。禁止整理输出使用 Markdown 格式。", llm: ROUTE });
  assert.equal(specificallyPlain.text, result.text);
});


test("verified terms are scoped to the actual dictation and passed as quoted data", async () => {
  const rawText = "我准备用 Claude Code 比较 RAG 的检索方式，先验证结果再继续。";
  const model = fakeModel(JSON.stringify({ text: rawText }));
  const service = makeService({ model });
  const result = await service.polish({ rawText, llm: ROUTE, protectedTerms: ["Claude Code", "RAG", "Cloudflare", "换成别的"] });
  assert.equal(result.text, rawText);
  const system = model.calls[0].body.messages[0].content;
  const note = system.slice(system.lastIndexOf("Keep the spelling, case, and punctuation"));
  assert.match(note, /\["Claude Code","RAG"\]/u);
  assert.doesNotMatch(note, /Cloudflare|换成别的/u);
});

test("a long plain dictation separates explicit topic changes after discarding model notes", async () => {
  const background = "这次讨论是为了理解我们在采访时为什么会经常打断对方。录音里有几段，两个人讲着讲着就抢了话。原先我们想试试不同的设备。我们也留意了说话习惯，有些人停顿较长，旁边的人会以为这句话已经结束。";
  const method = "接下来我想说怎么复盘。我们可以先按话题给访谈做标记，再对照录音回看当时的提问。需要分清是问题本身难理解，还是两个人在抢话。最后把容易误会的那几段找出来，再和采访人一起听一遍。";
  const rawText = background + method;
  const draft = JSON.stringify({ text: rawText + "\n\nTerminology correction:\n- asr_error: internal" });
  const model = fakeModel(draft);
  const service = makeService({ model });
  const result = await service.polish({ rawText, llm: ROUTE, shortCleanup: { maxUnits: 25, fullAbove: 100 } });
  assert.equal(result.text, background + "\n\n" + method);
  assert.equal(result.fallback, false);
  assert.equal(model.calls[0].body.messages[0].content, CLEANUP_ZH_PROMPT);
});

test("a long dictation retries invalid formatting from the source before falling back", async () => {
  const rawText = "早上我想先说交接，现有的工单仍由当前负责人跟进，交接只涉及后续新收到的工单。再说文档，里面的负责人姓名和群里的值班表需要一致。最后关于附件，先确认有没有重复文件，记录生成时间，方便下次核对。备份仍然放在各自的项目目录，周五统一检查。";
  const cleaned = "现有工单由当前负责人继续跟进，只交接新收到的工单。\n\n文档的负责人姓名须与值班表一致。核对重复附件并记录生成时间，备份保存在各自项目目录，周五统一检查。";
  const model = fakeModel(({ messages }) => JSON.parse(messages[1].content).formatting_problem
    ? JSON.stringify({ text: cleaned }) : '{"text": ["交接缺少结尾"');
  const result = await makeService({ model }).polish({ rawText, llm: ROUTE });
  assert.equal(result.text, cleaned);
  assert.equal(result.fallback, false);
  assert.equal(model.calls.length, 2);
  assert.deepEqual(JSON.parse(model.calls[1].body.messages[1].content), {
    raw_asr_transcript: rawText,
    formatting_problem: "unparsable-json",
  });
});

test("a transcript repeated before its numbered rewrite is retried as one finished version", async () => {
  const items = [
    "现有的工单仍由当前负责人跟进，交接只涉及以后新收到的工单，先核对应答模板是否齐全。",
    "文档中的负责人要和值班表一致，检查附件有没有重复并记录文件生成时间。",
    "备份仍放在各自项目的指定目录里，周五由负责交接的同事核对全部内容。",
  ];
  const source = "先说一下交接工作的安排。" + items.join("");
  const list = items.map((item, index) => `${index + 1}. ${item}`).join("\n");
  const model = fakeModel(({ messages }) => {
    const input = JSON.parse(messages[1].content);
    return JSON.stringify({ text: input.formatting_problem ? list : source + "\n\n" + list });
  });
  const result = await makeService({ model }).polish({ rawText: source, llm: ROUTE });
  assert.equal(result.text, list);
  assert.equal(result.fallback, false);
  assert.equal(model.calls.length, 2);
  assert.equal(JSON.parse(model.calls[1].body.messages[1].content).formatting_problem, "transcript-repeated-before-list");
});

test("a flattened spoken outline is retried with late conditions under their own points", async () => {
  const rawText = "有两件事。第一，发布先在测试环境做，正式上线等我确认。第二，客服准备回复。发布那部分还要先跑回滚，客服这边只说还在核查。";
  const expected = [
    "1. 发布",
    "   (a) 先在测试环境验证回滚。",
    "   (b) 正式上线等我确认。",
    "2. 客服",
    "   (a) 准备回复，只说还在核查。",
  ].join("\n");
  const model = fakeModel(({ messages }) => {
    const payload = JSON.parse(messages[1].content);
    if (payload.formatting_problem) return JSON.stringify({
      text: expected.replace(/^   \(a\)/gmu, "(a)").replace(/^   \(b\)/gmu, "(b)"),
    });
    return JSON.stringify({ text: "发布先在测试环境做，正式上线等我确认。客服准备回复。发布先跑回滚，客服只说还在核查。" });
  });
  const result = await makeService({ model }).polish({
    rawText, llm: ROUTE,
    shortCleanup: { maxUnits: 25, fullAbove: 120, semanticRouting: true },
  });
  assert.equal(result.text, expected);
  assert.equal(result.fallback, false);
  assert.equal(model.calls.length, 2);
  assert.deepEqual(JSON.parse(model.calls[1].body.messages[1].content), {
    raw_asr_transcript: rawText,
    formatting_problem: "missing-numbered-points",
  });
  assert.match(model.calls[1].body.messages[0].content, /Group nonadjacent remarks by subject/);
});

test("dense checklists preserve standalone and nested bullets on the first cleanup call", async () => {
  const source = "导出用PDF保留页码隐去姓名图片别压缩文件名带日期";
  const checklist = "• 导出为 PDF\n• 保留页码\n• 隐去姓名\n• 图片别压缩\n• 文件名带日期";
  const nested = "1. 导出\n   • 导出为 PDF\n   • 图片别压缩\n2. 交付\n   • 把预览链接发给设计组";
  for (const [rawText, expected] of [[source, checklist], ["导出用 PDF，图片别压缩。把预览链接发给设计组。", nested]]) {
    const model = fakeModel(JSON.stringify({ text: expected.replaceAll("•", "-") }));
    const result = await makeService({ model }).polish({ rawText, llm: ROUTE });
    assert.equal(result.text, expected);
    assert.equal(result.fallback, false);
    assert.equal(model.calls.length, 1);
  }
});

test("an explicit paragraph request overrides spoken numbers without a repair call", async () => {
  const model = fakeModel(JSON.stringify({ text: "导出 PDF 时保留页码。" }));
  const rawText = "第一，导出 PDF。第二，保留页码。不要分条。";
  const result = await makeService({ model }).polish({ rawText, llm: ROUTE });
  assert.equal(result.text, "导出 PDF 时保留页码。");
  assert.equal(result.fallback, false);
  assert.equal(model.calls.length, 1);
  assert.equal(result.raw, rawText);
  assert.equal(JSON.parse(model.calls[0].body.messages[1].content).raw_asr_transcript, "第一，导出 PDF。第二，保留页码。");
  assert.match(model.calls[0].body.messages[0].content, /one natural paragraph/);

});

test("plain dictation removes interrupted restarts without erasing emphatic or quoted repetition", () => {
  const input = "呃，我想- 我想- 我想解释这个观点。你暂停一下，暂停一下。如果情况变了，他不会这样说对，当然。对，他不会这样说。非常非常重要！也保留“暂停一下，暂停一下”。";
  const output = removeMechanicalRepeats(input);
  assert.equal(output, "我想解释这个观点。你暂停一下。如果情况变了，他不会这样说。非常非常重要！也保留“暂停一下，暂停一下”。");
});

test("mixed-language long prose sends clean raw_asr_transcript without invasive TL markers", async () => {
  const first = "我想聊聊 alignment。对话会在碰到规则时改变说话方式，听起来像在解释系统为什么这样工作。这个例子是为了说清楚什么情况下我们会明显注意到这个变化。";
  const second = "接下来想讲 boundary 和 privacy。有时被理解是一件好事，但有些细节我希望留给自己。对话的对象和当时的场景都影响我愿意说多少。这里说的是聊天时的偏好。";
  const rawText = first + second;
  const model = fakeModel(JSON.stringify({ text: first + "\n\n" + second }));
  const result = await makeService({ model }).polish({ rawText, llm: ROUTE });
  const payload = JSON.parse(model.calls[0].body.messages[1].content);
  assert.equal(payload.raw_asr_transcript, rawText);
  assert.equal(payload.spoken_english, undefined);
  assert.equal(result.text, first + "\n\n" + second);
  assert.equal(result.fallback, false);
});

test("the description of the user's work is built from history items in one call", async () => {
  const model = fakeModel("从事流体仿真，常用 OpenFOAM。");
  const service = makeService({ model });
  const result = await service.buildProfile({ llm: ROUTE, items: [{ corrections: [{ from: "欧喷丰", to: "OpenFOAM" }], intention: "跑 LES" }] });
  assert.equal(result.profile, "从事流体仿真，常用 OpenFOAM。");
  assert.match(model.calls[0].body.messages[1].content, /欧喷丰 → OpenFOAM/);
  assert.deepEqual(await service.buildProfile({ llm: ROUTE, items: [] }), { profile: "" });
  assert.equal(model.calls.length, 1, "nothing to learn from, no call");
  await assert.rejects(service.buildProfile({ llm: null, items: [] }), { code: "no-api-key" });
});

test("a JSON reply is unwrapped: only its text is inserted, its reason is recorded", async () => {
  const reply = JSON.stringify({ status: "ok", text: "Send the report on Wednesday.", reason: "Fixed the date and removed filler words." });
  const service = makeService({ model: fakeModel(reply) });
  const result = await service.polish({ rawText: RAW, strength: "prompt", llm: ROUTE });
  assert.equal(result.fallback, false);
  assert.equal(result.text, "Send the report on Wednesday.");
  assert.equal(result.outputMode, "json");
  assert.equal(result.modelNote, "Fixed the date and removed filler words.");
  assert.ok(!result.text.includes("{"), "no braces reach the document");
});

test("a malformed JSON reply still yields its text field", async () => {
  const reply = 'Here you go: {"status":"ok","text":"Send the report on Wednesday."} — done';
  const service = makeService({ model: fakeModel(reply) });
  const result = await service.polish({ rawText: RAW, strength: "prompt", llm: ROUTE });
  assert.equal(result.fallback, false);
  assert.equal(result.text, "Send the report on Wednesday.");
  assert.equal(result.outputMode, "regex");
});

test("a status the model made up stays out of /health and the log", async () => {
  const warnings = [];
  const service = makeService({ model: fakeModel(JSON.stringify({ status: "send the wednesday report", text: "x" })) });
  service.logger = { info: () => {}, warn: (...args) => warnings.push(args.join(" ")), debug: () => {} };
  const result = await service.polish({ rawText: RAW, strength: "prompt", llm: ROUTE });
  assert.ok(result.fallback || result.uncertain, 'not a clean pass');
  assert.equal(result.detail, "output-format:unexpected-status");
  const everywhere = JSON.stringify([service.snapshot(), warnings]);
  assert.ok(!everywhere.includes("wednesday report"), everywhere);
});

test("an unusable reply falls back to the transcript and is counted", async () => {
  const service = makeService({ model: fakeModel('{"status":"ok","text": }') });
  const result = await service.polish({ rawText: RAW, strength: "prompt", llm: ROUTE });
  assert.ok(result.fallback || result.uncertain, 'not a clean pass');
  assert.equal(result.reason, "output-format");
  assert.match(result.detail, /output-format/);
  assert.equal(service.snapshot().stats.jsonFallback, 1);
  assert.notEqual(result.text, '', 'a result is inserted, never held');
  assert.equal(result.clarification, undefined);
});

test("an unreachable model falls back to the raw transcript, retried once, and says why", async () => {
  const refused = new TypeError("fetch failed", { cause: Object.assign(new Error("connect ECONNREFUSED"), { code: "ECONNREFUSED" }) });
  const service = makeService({ model: fakeModel("", { fail: refused }) });
  const result = await service.polish({ rawText: RAW, strength: "prompt", llm: ROUTE });
  assert.ok(result.fallback || result.uncertain, 'not a clean pass');
  assert.equal(result.reason, "model-error:NETWORK");
  assert.equal(result.text, RAW);
  assert.equal(result.attempts, 2);
  assert.match(result.detail, /^api\.example\.com unreachable: fetch failed \(2 attempts, \d+ ms\)$/);
  assert.ok(!result.detail.includes(ROUTE.apiKey));
  assert.notEqual(result.text, '', 'a result is inserted, never held');
  assert.equal(result.clarification, undefined);
});

test("model failures are named by what actually went wrong", async () => {
  const cases = [
    [fakeModel("Send the", { finish: "length" }), "model-max-tokens", /token limit/],
    [fakeModel("", { finish: "tool_calls" }), "model-tool-calls", /requested a tool/],
    [fakeModel("", { status: 401 }), "model-error:HTTP_401", /HTTP 401/],
    [fakeModel("", { status: 503 }), "model-error:HTTP_503", /HTTP 503 \(2 attempts/],
  ];
  for (const [model, reason, detail] of cases) {
      const service = makeService({ model });
    const result = await service.polish({ rawText: RAW, strength: "prompt", llm: ROUTE });
    assert.equal(result.fallback, true, reason);
    assert.equal(result.reason, reason);
    assert.match(result.detail, detail, reason);
    assert.equal(service.snapshot().stats.lastError.startsWith(`${reason}: `), true, reason);
  }
});

test("a model that outlives the deadline is reported as a timeout and not retried", async () => {
  const service = makeService({ model: fakeModel("", { hang: true }), config: { timeoutMs: 30 } });
  const result = await service.polish({ rawText: RAW, strength: "prompt", llm: ROUTE });
  assert.equal(result.reason, "model-timeout");
  assert.equal(result.attempts, 2, "a timeout has one shared retry");
  assert.match(result.detail, /^no answer from api\.example\.com within 30 ms/);
  assert.notEqual(result.text, '', 'a result is inserted, never held');
  assert.equal(result.clarification, undefined);
});

test("a caller that goes away is reported as cancelled", async () => {
  const controller = new AbortController();
  controller.abort(new Error("client disconnected"));
  const service = makeService({});
  const result = await service.polish({ rawText: RAW, strength: "prompt", signal: controller.signal, llm: ROUTE });
  assert.ok(result.fallback || result.uncertain, 'not a clean pass');
  assert.equal(result.reason, "cancelled");
});

test("recent fallbacks are kept for /health, newest first and capped at five", async () => {
  const service = makeService({ model: fakeModel("Send the", { finish: "length" }) });
  for (let index = 0; index < 6; index += 1) {
    await service.polish({ rawText: RAW, strength: "prompt", appHint: `app.${index}`, llm: ROUTE });
  }
  const state = service.snapshot();
  assert.equal(state.stats.modelCalls, 6);
  assert.equal(state.stats.modelFallbacks, 6);
  assert.equal(state.recentFailures.length, 5);
  assert.equal(state.recentFailures[0].app, "app.5");
  assert.equal(state.recentFailures[4].app, "app.1");
  assert.equal(state.recentFailures[0].reason, "model-max-tokens");
  assert.equal(typeof state.recentFailures[0].ms, "number");
  // Dictated text never reaches /health.
  assert.ok(!JSON.stringify(state.recentFailures).includes("wednesday"));
  // The snapshot is detached from the live buffer.
  state.recentFailures[0].reason = "mutated";
  assert.equal(service.snapshot().recentFailures[0].reason, "model-max-tokens");
});

test("a successful polish records no failure detail", async () => {
  const service = makeService({});
  const result = await service.polish({ rawText: RAW, strength: "prompt", llm: ROUTE });
  assert.equal(result.fallback, false);
  assert.equal(result.detail ?? null, null);
  assert.equal(service.snapshot().stats.modelCalls, 2);
  assert.equal(service.snapshot().stats.modelFallbacks, 0);
  assert.deepEqual(service.snapshot().recentFailures, []);
});

test("retired strength=off uses natural cleanup instead of skipping the model", async () => {
  const model = fakeModel('{"status":"ok","text":"' + RAW + '","reason":"kept"}');
  const service = makeService({ model });
  const result = await service.polish({ rawText: RAW, strength: "off", llm: ROUTE });
  assert.equal(result.text, RAW);
  assert.equal(result.fallback, false);
  assert.equal(result.reason, null);
  assert.equal(model.calls.length, 1);
});

test("a dictation-only cleanup switch preserves the transcript without contacting the model", async () => {
  const model = fakeModel("Send the report on Wednesday.");
  const service = makeService({ model });
  const result = await service.polish({ rawText: RAW, llm: ROUTE, skipCleanup: true });
  assert.equal(result.text, RAW);
  assert.equal(result.fallback, false);
  assert.equal(model.calls.length, 0);
  await service.polish({ rawText: RAW, llm: ROUTE, task: "translation", translateTo: "en", skipCleanup: true });
  assert.ok(model.calls.length > 0);
});

test("legacy length and auxiliary-model settings never bypass the configured dictation route", async () => {
  const rawText = "把通知关掉。";
  const draft = "关闭通知。";
  const small = { ...ROUTE, model: "retired-small-model" };
  const model = fakeModel(JSON.stringify({ text: draft }));
  const service = makeService({ model, recognizer: fakeRecognizer(rawText) });
  for (const shortCleanup of [undefined, { maxUnits: 40 }, { maxUnits: 25, fullAbove: 100, semanticRouting: true, useSmallModel: true, route: small }]) {
    for (const entry of ["polish", "transcribeAndPolish"]) {
      const input = entry === "polish" ? { rawText } : { audio: wavOfSilence() };
      const result = await service[entry]({ ...input, shortCleanup, llm: ROUTE });
      assert.equal(result.text, draft);
      assert.equal(result.model, ROUTE.model);
      assert.equal(result.fallback, false);
      const body = model.calls.at(-1).body;
      assert.equal(body.model, ROUTE.model);
      assert.ok(body.messages[0].content.startsWith(CLEANUP_ZH_PROMPT));
      assert.deepEqual(JSON.parse(body.messages[1].content), { raw_asr_transcript: rawText });
    }
  }
  assert.equal(model.calls.length, 6);
});

test("a retired short-model configuration cannot mask primary-route failures", async () => {
  const rawText = "Confirm tomorrow.";
  const small = { ...ROUTE, model: "short" };
  const model = fakeModel("", { status: 401 });
  const result = await makeService({ model }).polish({ rawText, llm: ROUTE,
    shortCleanup: { maxUnits: 25, route: small } });
  assert.equal(result.text, rawText);
  assert.equal(result.fallback, true);
  assert.equal(result.reason, "model-error:HTTP_401");
  assert.deepEqual(model.calls.map(call => call.body.model), [ROUTE.model]);
});

test("over-limit dictation retains the input cap before generation", async () => {
  const model = fakeModel("unexpected model invocation");
  const rawText = "a".repeat(TEXT_LIMIT + 1);
  const result = await makeService({ model }).polish({ rawText, llm: ROUTE });
  assert.equal(result.raw, rawText);
  assert.equal(result.fallback, true);
  assert.equal(result.reason, "text-too-long");
  assert.equal(model.calls.length, 0);
});

test("short dictation routing leaves explicit translation and assistant on the configured model", async () => {
  for (const task of ["translation", "assistant"]) {
    const model = fakeModel('{"text":"Ready"}');
    const service = makeService({ model });
    await service.polish({ rawText: "准备好了", task, translateTo: task === "translation" ? "en" : undefined,
      llm: ROUTE, shortCleanup: { maxUnits: 12 } });
    assert.ok(model.calls.length > 0);
    assert.ok(model.calls.every(call => call.body.model === ROUTE.model));
  }
});

test("the primary model receives full reasoning and prompt context across former length thresholds", async () => {
  const llm = { baseURL: "https://api.deepseek.com", model: "deepseek-flash", apiKey: "test-key", reasoningEffort: "low" };
  const shortCleanup = { maxUnits: 25, fullAbove: 100, useSmallModel: true, semanticRouting: true, route: { ...llm, model: "retired" } };
  const passage = "开会之前请整理好昨天大家交来的会议记录并把它们放进指定文件夹以备查阅";
  for (const units of [24, 25, 26, 99, 100, 101, 120, 121]) {
    const rawText = passage.repeat(Math.ceil(units / passage.length)).slice(0, units) + "。";
    const model = fakeModel(JSON.stringify({ text: rawText }));
    const result = await makeService({ model, config: { maxOutputTokens: 2048 } }).polish({
      rawText, llm, shortCleanup, appHint: "com.example.editor", profile: "test profile",
      fieldContext: { before: "cursor evidence" },
    });
    assert.equal(result.fallback, false);
    assert.equal(result.text, rawText);
    assert.equal(model.calls.length, 1);
    const body = model.calls[0].body;
    assert.equal(body.model, llm.model);
    assert.equal(body.thinking.type, "enabled");
    assert.equal(body.reasoning_effort, "low");
    assert.equal(body.max_tokens, 2048);
    const prompt = body.messages[0].content;
    assert.ok(prompt.startsWith(CLEANUP_ZH_PROMPT));
    assert.match(prompt, /test profile/);
    assert.match(prompt, /cursor evidence/);
    assert.match(prompt, /com\.example\.editor/);
  }
});

test("enabling DeepSeek review in config.json delivers only the revised dictation and discards first-draft metadata", async t => {
  const stateDir = await mkdtemp(join(tmpdir(), "typeleast-intent-config-"));
  t.after(() => rm(stateDir, { recursive: true, force: true }));
  assert.equal((await loadConfig(stateDir)).value.deepSeekIntentReview, false);
  await writeFile(join(stateDir, "config.json"), JSON.stringify({ deepSeekIntentReview: true }));
  const { value: config, issues } = await loadConfig(stateDir);
  assert.deepEqual(issues, []);
  assert.equal(config.deepSeekIntentReview, true);
  const rawText = "We need someone to collect the figures for the report. We have not chosen an owner yet.";
  const wrong = "Maya will collect the figures for the report.";
  const revised = "We need someone to collect the figures for the report. The owner has yet to be chosen.";
  const model = fakeModel(body => {
    const data = JSON.parse(body.messages[1].content);
    return JSON.stringify(Object.hasOwn(data, "draft")
      ? { decision: "revise", text: revised }
      : { text: wrong, reason: "first draft note", intention: "Maya was chosen" });
  });
  const llm = { baseURL: "https://api.deepseek.com", model: "deepseek-flash", apiKey: "test-key" };
  const result = await makeService({ model, stateDir, config }).polish({ rawText, llm });
  assert.ok(model.calls[0].body.messages[0].content.startsWith(CLEANUP_PROMPT));
  assert.equal(model.calls.length, 2);
  assert.equal(model.calls[1].url, model.calls[0].url);
  assert.equal(model.calls[1].body.model, llm.model);
  assert.deepEqual(JSON.parse(model.calls[1].body.messages[1].content), { draft: wrong, source: rawText });
  assert.equal(result.text, revised);
  assert.equal(result.intention, undefined);
  assert.equal(result.modelNote, undefined);
  assert.equal(result.fallback, false);
});

test("DeepSeek honors the saved full cleanup prompt without a built-in intent revision", async t => {
  const rawText = "The receipt is ready. The address still needs to be confirmed.";
  const custom = "Preserve my sentence order and retain line breaks.";
  const stateDir = await mkdtemp(join(tmpdir(), "typeleast-intent-override-"));
  t.after(() => rm(stateDir, { recursive: true, force: true }));
  await writeFile(join(stateDir, "asr-engineering.md"), custom);
  const model = fakeModel(JSON.stringify({ text: rawText }));
  const llm = { baseURL: "https://api.deepseek.com", model: "deepseek-flash", apiKey: "test-key" };
  const result = await makeService({ model, stateDir, config: { deepSeekIntentReview: true } }).polish({ rawText, llm });
  assert.equal(result.text, rawText);
  assert.equal(result.fallback, false);
  assert.equal(model.calls.length, 1);
  assert.ok(model.calls[0].body.messages[0].content.startsWith(custom));
  assert.deepEqual(JSON.parse(model.calls[0].body.messages[1].content), { raw_asr_transcript: rawText });
});

test("short drafts receive the same ASR repair and corrections metadata as extended dictation", async () => {
  const shortCleanup = { maxUnits: 25, fullAbove: 100, useSmallModel: true, route: { ...ROUTE, model: "small" } };
  const cases = [
    ["呃，快递的乌流有点怪。", "快递的物流有点怪。", "乌流", "物流"],
    ["我想把文见尽早移过来。", "我想尽早把文件移过来。", "文见", "文件"],
    ["请用 Cloud Code 查看项目代码。", "请用 Claude Code 查看项目代码。", "Cloud Code", "Claude Code"],
    ["天上那片 Claude 把太阳挡住了。", "天上那片 cloud 把太阳挡住了。", "Claude", "cloud"],
  ];
  for (const [source, draft, from, to] of cases) {
    for (const suffix of ["", "另外，交接的时候请附上记录和说明。".repeat(8)]) {
      const rawText = source + suffix;
      const text = draft + suffix;
      const model = fakeModel(JSON.stringify({ text, corrections: [{ asr_error: from, corrected_term: to }] }));
      const result = await makeService({ model }).polish({ rawText, llm: ROUTE, shortCleanup });
      assert.equal(result.text, text);
      assert.deepEqual(result.corrections, [{ from, to }]);
      assert.equal(model.calls[0].body.model, ROUTE.model);
      assert.deepEqual(JSON.parse(model.calls[0].body.messages[1].content), { raw_asr_transcript: rawText });
    }
  }
});

test("the full prompt uses nearby terminology even in a short mixed-language rewrite", async () => {
  const shortCleanup = { maxUnits: 25, fullAbove: 100 };
  for (const fixture of [
    {
      raw: "我想使用 Cloud Code 去构建这个软件。",
      scene: "使用 Anthropic 的编程代理 Claude Code",
      text: "我想用 Claude Code 构建这个软件。",
      from: "Cloud Code", to: "Claude Code",
    },
    {
      raw: "我打算用 Claude Code 调试集群。",
      scene: "用 Google Cloud 的 Cloud Code 插件调试 Kubernetes 应用",
      text: "我想用 Cloud Code 调试集群。",
      from: "Claude Code", to: "Cloud Code",
    },
  ]) {
    const model = fakeModel(JSON.stringify({ text: fixture.text,
      corrections: [{ asr_error: fixture.from, corrected_term: fixture.to }] }));
    const result = await makeService({ model }).polish({ rawText: fixture.raw, llm: ROUTE, shortCleanup,
      appHint: "com.example.editor",
      fieldContext: { before: "Omitted distant text. " + "Earlier notes. ".repeat(80) + "API key: " + ROUTE.apiKey + " " + fixture.scene,
        selected: "Local terminology for this edit", windowTitle: "Project notes" },
    });
    assert.equal(result.text, fixture.text);
    const system = model.calls[0].body.messages[0].content;
    assert.ok(system.startsWith(CLEANUP_ZH_PROMPT));
    assert.ok(system.includes(fixture.scene));
    assert.match(system, /Window title: "Project notes"/);
    assert.match(system, /Local terminology for this edit/);
    assert.doesNotMatch(system, /Omitted distant text|sk-test-123456789012/);
    assert.equal(model.calls.length, 1);
  }
});

test("explicit letters survive cleanup in either direction, regardless of the app", async () => {
  const shortCleanup = { maxUnits: 25, fullAbove: 100 };
  const continuation = "这里是前面已经说过的解释。";
  for (const repeat of [0, 3, 10]) {
    const suffix = "。" + continuation.repeat(repeat);
    for (const [spelled, correct, wrong] of [
      ["C-L-O-U-D", "cloud", "Claude"],
      ["C-L-A-U-D-E", "Claude", "cloud"],
      ["C L O U D", "cloud", "cloudflare"],
      ["Δ-Ε-Λ-Τ-Α", "ΔΕΛΤΑ", "ΔΕΛΤΑΣ"],
    ]) {
      const rawText = "这个词拼成" + spelled + suffix;
      for (const [term, expected] of [[correct, "这个词拼成" + correct + suffix], [wrong, rawText]]) {
        const model = fakeModel(JSON.stringify({ text: "这个词拼成" + term + suffix, corrections: [] }));
        const result = await makeService({ model }).polish({ rawText, llm: ROUTE, shortCleanup, appHint: "com.example.terminal" });
        assert.equal(result.text, expected);
        assert.equal(result.qualityReview, undefined);
        assert.equal(model.calls.length, 1);
      }
    }
  }
});

test("cleanup keeps a corrected word once and discards dictated spelling echoes", async () => {
  const shortCleanup = { maxUnits: 25, fullAbove: 100 };
  for (const repeat of [0, 3, 10]) {
    const rest = "。" + "后面还要检查连接和同步是否正常。".repeat(repeat);
    for (const [raw, draft, corrections] of [
      ["我想打开 Tailscale，p a i r s c a l e", "我想打开 Tailscale，P-A-I-R-S-C-A-L-E", []],
      ["我想打开 Paint，T-A-I-L-S-C-A-L-E", "我想打开 Tailscale，T-A-I-L-S-C-A-L-E",
        [{ asr_error: "Paint", corrected_term: "Tailscale" }]],
    ]) {
      const model = fakeModel(JSON.stringify({ text: draft + rest, corrections }));
      const result = await makeService({ model }).polish({ rawText: raw + rest, llm: ROUTE, shortCleanup });
      assert.equal(result.text, "我想打开 Tailscale" + rest);
      assert.equal(model.calls.length, 1);
    }
  }
});

test("an explicit provider thinking toggle applies at every dictation length", async () => {
  const llm = { ...ROUTE, baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1",
    thinkingMode: "enabled", thinkingControl: "enableThinking" };
  for (const units of [5, 26, 101]) {
    const rawText = "字".repeat(units) + "。";
    const model = fakeModel(JSON.stringify({ text: rawText }));
    await makeService({ model }).polish({ rawText, llm, shortCleanup: { maxUnits: 25, fullAbove: 100 } });
    assert.equal(model.calls[0].body.enable_thinking, true);
  }
});

test("an empty transcript is reported without calling the model", async () => {
  const model = fakeModel("nope");
  const service = makeService({ model });
  const result = await service.polish({ rawText: "   ", strength: "prompt", llm: ROUTE });
  assert.ok(result.fallback || result.uncertain, 'not a clean pass');
  assert.equal(result.reason, "empty-transcript");
  assert.equal(model.calls.length, 0);
});

test("transcribeAndPolish runs local recognition then cleanup and reports both timings", async () => {
  const service = makeService({ recognizer: fakeRecognizer("send the report on tuesday no wait wednesday") });
  const result = await service.transcribeAndPolish({ audio: wavOfSilence(), language: "en", appHint: "com.apple.mail", requestId: "r1", llm: ROUTE });
  assert.equal(result.requestId, "r1");
  assert.equal(result.raw, "send the report on tuesday no wait wednesday");
  assert.equal(result.text, "Send the report on Wednesday.");
  assert.equal(result.fallback, false);
  assert.ok(result.ms.total >= 0);
  assert.equal(typeof result.ms.transcribe, "number");
});

test("recognition-only requests preserve the transcript, language, and noise review before cleanup", async () => {
  const calls = [];
  const recognizer = fakeRecognizer();
  let noiseSuspected = false;
  recognizer.transcribe = async (audio, language, signal, modelId) => {
    calls.push(modelId);
    return { text: "test transcript", language: "auto", detectedLanguage: "en", noiseSuspected };
  };
  const model = fakeModel("unused");
  const service = makeService({ recognizer, model });
  const request = { audio: wavOfSilence(), recognitionOnly: true, speechModelId: "fixture-local", llm: ROUTE };
  const result = await service.transcribeAndPolish(request);
  assert.equal(result.raw, "test transcript");
  assert.equal(result.recognitionLanguage, "en");
  assert.equal(result.ms.polish, 0);
  noiseSuspected = true;
  const review = await service.transcribeAndPolish(request);
  assert.equal(review.raw, "");
  assert.equal(review.noiseCandidate, "test transcript");
  assert.equal(review.noiseSuspected, true);
  assert.deepEqual(calls, ["fixture-local", "fixture-local"]);
  assert.equal(model.calls.length, 0);
});

test("a recogniser that is still loading is reported as speech-not-ready", async () => {
  const service = makeService({ recognizer: fakeRecognizer("x", { notReady: true, phase: "loading" }) });
  await assert.rejects(
    () => service.transcribeAndPolish({ audio: wavOfSilence(), llm: ROUTE }),
    (error) => error.code === "speech-not-ready",
  );
  assert.equal(service.snapshot().speech.ready, false);
  assert.equal(service.snapshot().speech.phase, "loading");
});

test("malformed audio never reaches the recogniser", async () => {
  const service = makeService({});
  await assert.rejects(() => service.transcribeAndPolish({ audio: Buffer.from("garbage that is definitely not audio") }), (error) => error.code === "invalid-audio");
});

test("snapshot reports readiness and counters", async () => {
  const service = makeService({});
  const before = service.snapshot();
  assert.equal(before.speech.ready, true);
  assert.equal(before.speech.providerId, "sensevoice-local");
  await service.transcribeAndPolish({ audio: wavOfSilence(), llm: ROUTE });
  const after = service.snapshot();
  assert.equal(after.stats.dictations, 1);
  assert.equal(after.stats.polished, 1);
  assert.equal(after.stats.fallback, 0);
  assert.equal(typeof after.promptVersion, "string");
});

test("the target field's text reaches the model in the addendum, redacted", async () => {
  const model = fakeModel("Send the report on Wednesday.");
  const service = makeService({ model });
  await service.polish({
    rawText: RAW,
    appHint: "com.apple.mail",
    llm: ROUTE,
    fieldContext: { before: "Hi Emma, my token is sk-abcdefghijklmnopqrstuvwxyz", selected: "", after: "", windowTitle: "Re: report" },
  });
  const [system, user] = model.calls[0].body.messages;
  assert.match(system.content, /Window title: "Re: report"/);
  assert.match(system.content, /Text before the cursor: "Hi Emma/);
  assert.doesNotMatch(system.content, /sk-abcdefghijklmnop/, "secrets in the field are redacted before leaving");
  assert.deepEqual(JSON.parse(user.content), { raw_asr_transcript: RAW }, "the field never leaks into the user message");
});

test("a dictated secret is redacted before it reaches the model", async () => {
  const model = fakeModel("my api key is [redacted-key]");
  const service = makeService({ model });
  await service.polish({ rawText: "my api key is sk-abcdefghijklmnopqrstuvwxyz", llm: ROUTE });
  assert.doesNotMatch(JSON.stringify(model.calls[0].body), /sk-abcdefghijklmnop/);
});

test("dictation language reaches recognition and invalid languages do not run recognition", async () => {
  const languages = [];
  const service = makeService({ recognizer: {
    snapshot: () => ({ ready: true }),
    transcribe: async (_audio, language) => { languages.push(language); return { text: "hello" }; },
  } });
  for (const language of ["auto", "zh", "en", "yue", "ja", "ko"]) {
    await service.transcribeAndPolish({ audio: wavOfSilence(), language, strength: "prompt" });
  }
  assert.deepEqual(languages, ["auto", "zh", "en", "yue", "ja", "ko"]);
  await assert.rejects(service.transcribeAndPolish({ audio: wavOfSilence(), language: "bad" }), { code: "invalid-language" });
  assert.equal(languages.length, 6);
});

test("the recommendation comes only from the app's official page, read from the network", async () => {
  const page = "<html><script>ignored</script><body>Claude Opus 5.5 is our most capable model. Claude Sonnet 5.5 balances speed.</body>" + " ".repeat(300) + "x".repeat(200) + "</html>";
  const calls = [];
  let answer = JSON.stringify({ model: "Claude Opus 5.5", reason: "适合复杂任务" });
  let online = true;
  const fetchImpl = async (url, init) => {
    calls.push({ url: String(url), body: init.body });
    if (String(url).includes("/chat/completions")) {
      return { ok: true, status: 200, json: async () => ({ choices: [{ message: { content: answer }, finish_reason: "stop" }] }) };
    }
    if (!online) throw new Error("offline");
    return { ok: true, status: 200, url: String(url), text: async () => page };
  };
  const service = new VoicePolishService({ recognizer: fakeRecognizer(), config: { timeoutMs: 1000 }, fetchImpl });
  const task = "重构这个模块，我的密码是 hunter2";

  const none = await service.recommendModel({ llm: ROUTE, appHint: "com.apple.Notes", windowTitle: "", task });
  assert.deepEqual(none, { recommendation: null, notice: "unsupported-app" });
  assert.equal(calls.length, 0);

  const good = await service.recommendModel({ llm: ROUTE, appHint: "com.anthropic.claudefordesktop", windowTitle: "", task });
  assert.deepEqual(good.recommendation, { app: "Claude", model: "Claude Opus 5.5", reason: "适合复杂任务", source: "platform.claude.com" });
  assert.equal(calls[0].url, "https://platform.claude.com/docs/en/models/overview");
  assert.equal(calls[0].body, undefined);
  const sent = calls.find(c => c.url.includes("/chat/completions")).body;
  assert.match(sent, /most capable model/);
  assert.doesNotMatch(sent, /ignored|hunter2/);

  answer = JSON.stringify({ model: "Claude Opus 9", reason: "凭记忆" });
  const invented = await service.recommendModel({ llm: ROUTE, appHint: "com.anthropic.claudefordesktop", task });
  assert.equal(invented.recommendation, null);
  assert.equal(invented.notice, "no-match");

  online = false;
  const titled = await service.recommendModel({ llm: ROUTE, appHint: "com.google.Chrome", windowTitle: "ChatGPT - Google Chrome", task });
  assert.equal(titled.recommendation, null);
  assert.equal(titled.notice, "page-unavailable");
  assert.equal(titled.app, "ChatGPT");
});

test("recommendEffortHint maps LLM first-principles effort to native vendor labels without regex guessing", () => {
  assert.equal(detectAgentTarget("com.google.antigravity", "")?.id, "antigravity");
  assert.equal(detectAgentTarget("com.googlecode.iterm2", "OpenCode — workspace")?.id, "opencode");
  assert.equal(detectAgentTarget("com.googlecode.iterm2", "Claude Code")?.id, "claude-code");
  assert.equal(detectAgentTarget("com.openai.chat", "")?.id, "chatgpt");
  assert.equal(detectAgentTarget("com.tencent.xinWeChat", "微信"), null);
  for (const app of ["com.tencent.xinWeChat", "com.tinyspeck.slackmacgap", "com.apple.Notes", ""]) {
    assert.equal(detectAgentTarget(app, "Codex"), null);
    assert.equal(recommendEffortHint("请仔细核对方案", { appHint: app, windowTitle: "Claude Code", modelEffort: "high" }), null);
  }
  assert.equal(detectAgentTarget("com.google.Chrome", "Codex 讨论群 - 微信网页版"), null);
  assert.equal(detectAgentTarget("com.google.Chrome", "ChatGPT - Google Chrome")?.id, "chatgpt");
  assert.equal(detectAgentTarget("com.google.Chrome", "ChatGPT | Slack - Google Chrome"), null);
  assert.equal(detectAgentTarget("com.example.opencode.chat", "OpenCode"), null);

  // Never guesses with keyword heuristics when modelEffort is absent
  assert.equal(recommendEffortHint("帮我重构整个认证架构并排查并发竞态", { appHint: "com.google.antigravity" }), null);
  assert.equal(recommendEffortHint("帮我创新性地重新设计一下这个交互方案", { appHint: "com.openai.chat" }), null);

  // Non-agent apps and trivial acks emit no effort hint even if modelEffort is present
  assert.equal(recommendEffortHint("帮我重构整个认证架构", { appHint: "com.tencent.xinWeChat", modelEffort: "high" }), null);
  assert.equal(recommendEffortHint("好的", { appHint: "com.google.antigravity", modelEffort: "low" }), null);
  assert.equal(recommendEffortHint("ok", { appHint: "com.openai.chat", modelEffort: "low" }), null);

  // Per-vendor native effort labels (no "Effort" prefix)
  assert.equal(recommendEffortHint("改个按钮文案", { appHint: "com.openai.chat", modelEffort: "ultra_fast" }), "Ultra Fast");
  assert.equal(recommendEffortHint("改个按钮文案", { appHint: "com.google.antigravity", modelEffort: "ultra_fast" }), "Minimal");
  assert.equal(recommendEffortHint("解释一下配置项", { appHint: "com.antigravity.app", modelEffort: "low" }), "Low");
  assert.equal(recommendEffortHint("新增校验逻辑", { appHint: "com.googlecode.iterm2", windowTitle: "Claude Code", modelEffort: "medium" }), "Default");
  assert.equal(recommendEffortHint("探索新交互方案", { appHint: "com.googlecode.iterm2", windowTitle: "OpenCode", modelEffort: "high" }), "High");
  assert.equal(recommendEffortHint("深挖根因", { appHint: "com.googlecode.iterm2", windowTitle: "OpenCode", modelEffort: "extra_high" }), "Xhigh");
  assert.equal(recommendEffortHint("深挖根因", { appHint: "com.google.antigravity", modelEffort: "extra_high" }), "Extra High");
  assert.equal(recommendEffortHint("全面审计", { appHint: "com.openai.chat", modelEffort: "ultra" }), "Ultra");
  assert.equal(recommendEffortHint("全面审计", { appHint: "com.googlecode.iterm2", windowTitle: "Claude Code", modelEffort: "ultra" }), "Max");
});

test("dictation in agent tools receives the effort hint at every length and ordinary apps omit it", async () => {
  // 1) Short clean prompt in an Agent tool routes to LLM for first-principles effort judgment
  const shortPrompt = "我想做一个更有创意的新交互方案。";
  const shortAgentModel = fakeModel(JSON.stringify({
    text: shortPrompt,
    effort_basis: "open-ended creative design; shallow answer fails",
    effort: "high",
  }));
  const shortAgentRes = await makeService({ model: shortAgentModel }).polish({
    rawText: shortPrompt,
    llm: ROUTE,
    appHint: "com.google.antigravity",
    shortCleanup: { maxUnits: 25, fullAbove: 120, semanticRouting: true, useSmallModel: false },
  });
  assert.equal(shortAgentModel.calls.length, 1);
  assert.match(shortAgentModel.calls[0].body.messages[0].content, /Antigravity \(coding agent\)/);
  assert.match(shortAgentModel.calls[0].body.messages[0].content, /first-principles question/);
  assert.equal(shortAgentRes.effortHint, "High");

  // A short acknowledgment still invokes the primary model.
  const ackModel = fakeModel(JSON.stringify({ text: "好的" }));
  const ackRes = await makeService({ model: ackModel }).polish({
    rawText: "好的",
    llm: ROUTE,
    appHint: "com.google.antigravity",
    shortCleanup: { maxUnits: 25, fullAbove: 120, semanticRouting: true, useSmallModel: false },
  });
  assert.equal(ackModel.calls.length, 1);
  assert.equal(ackRes.model, ROUTE.model);
  assert.equal(ackRes.effortHint, undefined);

  // Normal apps also send short, already punctuated dictation through the model.
  const nonAgentModel = fakeModel(JSON.stringify({ text: "把通知关掉。" }));
  const nonAgentRes = await makeService({ model: nonAgentModel }).polish({
    rawText: "把通知关掉。",
    llm: ROUTE,
    appHint: "com.tencent.xinWeChat",
    shortCleanup: { maxUnits: 25, fullAbove: 120, semanticRouting: true, useSmallModel: false },
  });
  assert.equal(nonAgentModel.calls.length, 1);
  assert.equal(nonAgentRes.model, ROUTE.model);
  assert.equal(nonAgentRes.effortHint, undefined);

  // 4) Full-tier dictation in an Agent tool requests and uses LLM effort
  const promptText = "把这套状态机重新理一遍，确保所有并发边界分支都不会出现死锁，同时把状态转换的回归测试全部补齐。";
  const agentModel = fakeModel(JSON.stringify({ text: promptText, effort_basis: "concurrency state machine, deadlock risk", effort: "extra_high" }));
  const agentRes = await makeService({ model: agentModel }).polish({
    rawText: promptText,
    llm: ROUTE,
    appHint: "com.google.antigravity",
    shortCleanup: { maxUnits: 25, fullAbove: 120, semanticRouting: true, useSmallModel: false },
  });
  assert.equal(agentModel.calls.length, 1);
  assert.match(agentModel.calls[0].body.messages[0].content, /Antigravity \(coding agent\)/);
  assert.match(agentModel.calls[0].body.messages[0].content, /effort_basis/);
  assert.equal(agentRes.effortHint, "Extra High");

  const terminalModel = fakeModel(JSON.stringify({ text: promptText, effort: "extra_high" }));
  const terminalRes = await makeService({ model: terminalModel }).polish({
    rawText: promptText,
    llm: ROUTE,
    appHint: "WindowsTerminal.exe",
    targetWindowTitle: "Claude Code",
    fieldContext: { windowTitle: "Codex" },
    shortCleanup: { maxUnits: 25, fullAbove: 120, semanticRouting: true, useSmallModel: false },
  });
  assert.equal(terminalModel.calls.length, 1);
  assert.match(terminalModel.calls[0].body.messages[0].content, /Claude Code \(coding agent\)/);
  assert.equal(terminalRes.effortHint, "Xhigh");

  // 5) Full-tier dictation in a non-Agent app never appends effort_basis
  const chatModel = fakeModel(JSON.stringify({ text: promptText }));
  const chatRes = await makeService({ model: chatModel }).polish({
    rawText: promptText,
    llm: ROUTE,
    appHint: "com.tencent.xinWeChat",
    shortCleanup: { maxUnits: 25, fullAbove: 120, semanticRouting: true, useSmallModel: false },
  });
  assert.equal(chatModel.calls.length, 1);
  assert.doesNotMatch(chatModel.calls[0].body.messages[0].content, /effort_basis/);
  assert.equal(chatRes.effortHint, undefined);
});

test("Apple Chinese dictation uses the on-device full template and direct transcript at every length", async t => {
  const llm = { baseURL: "http://127.0.0.1/typeleast-apple-intelligence", model: "apple-intelligence" };
  const policy = { maxUnits: 25, fullAbove: 100, semanticRouting: true, useSmallModel: true, route: ROUTE };
  for (const rawText of ["好", "收到", "核对稿件，确认后发布。", "核对稿件，确认后把记录交给编辑部。".repeat(9)]) {
    const service = makeService({ model: { fetchImpl: () => assert.fail("local cleanup attempted an HTTP request") } });
    const calls = t.mock.method(service, "complete", async () => ({ text: rawText, attempts: 1 }));
    const result = await service.polish({ rawText, llm, llmBackups: [ROUTE], hasConfiguredBackups: true, shortCleanup: policy });
    assert.equal(result.model, llm.model);
    assert.equal(calls.mock.callCount(), 1);
    const request = calls.mock.calls[0].arguments[0];
    assert.equal(request.route.model, llm.model);
    assert.ok(request.system.startsWith(CLEANUP_ZH_COMPACT_PROMPT));
    assert.equal(request.user, rawText);
    assert.equal(result.fallback, false);
  }
});

test("explicit schedule correction removes the old time without removing a separate same-day task", async () => {
  const model = fakeModel(body => {
    const { raw_asr_transcript: text } = JSON.parse(body.messages[1].content);
    assert.doesNotMatch(text, /周三下午三点/);
    assert.match(text, /周五下午两点发给测试/);
    assert.match(text, /周三还是要发清单/);
    return JSON.stringify({ text });
  });
  const source = "我想周三下午三点发给测试，不对，刚说错了，改成周五下午两点发给测试。周三还是要发清单。";
  const result = await makeService({ model }).polish({ rawText: source, llm: ROUTE });
  assert.doesNotMatch(result.text, /周三下午三点/);
  assert.match(result.text, /周三还是要发清单/);
});

test("cleanup rejects greedy line-level repetition loops", async () => {
  const rawText = "我们需要在测试环境验证回滚、锁等待和数据一致性三个验收点。";
  const looped = ("- 不能把锁等待、旧版写入的数据一致性与回滚分成三个验收点。\n").repeat(5);
  const model = fakeModel(JSON.stringify({ text: looped }));
  const result = await makeService({ model }).polish({ rawText, llm: ROUTE });
  assert.equal(result.fallback, true);
  assert.equal(result.reason, "repetition-loop");
});

test("cleanup retries when a question is turned into a directive", async () => {
  for (const question of ["如果测试不过，能不能先推迟？", "难道测试没过也要上线吗？"]) {
    const model = fakeModel(body => JSON.stringify({ text: body.messages[0].content.startsWith("Repair the specified defects")
      ? "先核对发布计划。" + question : "先核对发布计划。请推迟发布。" }));
    const result = await makeService({ model }).polish({ rawText: "先核对发布计划。" + question, llm: ROUTE });
    assert.equal(result.text, "先核对发布计划。" + question);
    assert.equal(model.calls.length, 2);
  }
});

test("cleanup keeps the original question if correction still loses it", async () => {
  const rawText = "如果测试不过，能不能先推迟？";
  const model = fakeModel('{"text":"请推迟发布。"}');
  const result = await makeService({ model }).polish({ rawText, llm: ROUTE });
  assert.equal(result.text, rawText);
  assert.equal(result.reason, "question-fidelity");
});

test("cleanup asks the model to merge a recap without deleting a distinct failure condition", async () => {
  const rawText = "重试上限两次，不算第一次。两次都失败就显示手动按钮。刚说的两次就是第一次失败后额外重试两次。";
  const model = fakeModel(body => {
    if (!body.messages[0].content.startsWith("Repair the specified defects")) return JSON.stringify({ text: rawText });
    assert.match(JSON.parse(body.messages[1].content).repeated_limit_recap, /刚说的两次/);
    return JSON.stringify({ text: "第一次失败后额外重试两次。两次都失败就显示手动按钮。" });
  });
  const result = await makeService({ model }).polish({ rawText, llm: ROUTE });
  assert.equal(result.text, "第一次失败后额外重试两次。两次都失败就显示手动按钮。");
  assert.equal(model.calls.length, 2);
});
