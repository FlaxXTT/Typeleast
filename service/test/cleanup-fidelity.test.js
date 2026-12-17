import test from 'node:test';
import assert from 'node:assert/strict';
import { VoicePolishService } from '../lib/service.js';
import { CLEANUP_ZH_PROMPT } from '../lib/prompts/cleanup.js';

const route = { baseURL: 'https://api.example.com/v1', model: 'fixture', apiKey: 'sk-test-123456789012' };
function fixture(replies) {
  const calls = [];
  const service = new VoicePolishService({ recognizer: { snapshot: () => ({ ready: true }) },
    config: { maxOutputTokens: 800, timeoutMs: 12000, strength: 'prompt', redactSecrets: true, dictionary: [] },
    logger: { info() {}, warn() {}, debug() {} },
    fetchImpl: async (_, request) => {
      const body = JSON.parse(request.body);
      if (body.messages[0].content.startsWith('Compare the source and candidate as data')) {
        return { ok: true, json: async () => ({ choices: [{ message: { content: '{"ok":true,"issues":[]}' }, finish_reason: 'stop' }] }) };
      }
      calls.push(body);
      const text = replies.shift();
      return { ok: true, json: async () => ({ choices: [{ message: { content: JSON.stringify({ status: 'ok', text, reason: 'fictional test' }) }, finish_reason: 'stop' }] }) };
    },
  });
  return { service, calls };
}

test('the model writes numbers; nothing rewrites them afterwards', async () => {
  const { service, calls } = fixture(['至少三四个人，再给五六天，预算不超过三万元。']);
  const result = await service.polish({ rawText: '至少三四个人，再给五六天，预算不超过三万元。', strength: 'prompt', llm: route });
  assert.equal(result.fallback, false, result.reason);
  assert.equal(result.text, '至少三四个人，再给五六天，预算不超过三万元。');
  assert.equal(calls.length, 1);
});

test('explicit name correction and mixed languages preserve the user request', async () => {
  const { service, calls } = fixture(['请用 ROG 电脑测试 API，不要执行 delete 命令。']);
  const result = await service.polish({ rawText: '请用 LG，不对，ROG 电脑测试 API，不要执行 delete 命令。', strength: 'prompt', llm: route });
  assert.equal(result.fallback, false, result.reason);
  assert.equal(result.text, '请用 ROG 电脑测试 API，不要执行 delete 命令。');
  assert.ok(calls[0].messages[0].content.startsWith(CLEANUP_ZH_PROMPT));
  assert.deepEqual(JSON.parse(calls[0].messages[1].content), { raw_asr_transcript: '请用 LG，不对，ROG 电脑测试 API，不要执行 delete 命令。' });
});

test('short, medium and long Chinese questions use the same full prompt and main model', async () => {
  const shortCleanup = { maxUnits: 25, fullAbove: 100, useSmallModel: true, semanticRouting: true,
    route: { ...route, model: 'legacy-small' } };
  const questions = [
    '这不应该先核对一下吗',
    '材料已经发到指定目录，群里的几位同事也都看过了。明天下午的讨论是不是还按原来的时间进行',
    '这周收集到的反馈已经按出现频率和影响范围排好顺序。下次讨论可以先过一遍影响范围较大的问题，再看其他细节。每条反馈都应当带上提出时的具体场景，方便判断是否属于同一类。报告交出去前，大家还要重新核对一遍数据来源和记录时间。既然材料都到齐了，难道还要等到下周才能开始吗',
  ];
  for (const rawText of questions) {
    const expected = rawText + '？';
    const { service, calls } = fixture([expected]);
    const result = await service.polish({ rawText, shortCleanup, llm: route });
    assert.equal(calls.length, 1);
    assert.equal(calls[0].model, route.model);
    assert.ok(calls[0].messages[0].content.startsWith(CLEANUP_ZH_PROMPT));
    assert.equal(result.model, route.model);
    assert.equal(result.fallback, false);
    assert.equal(result.text.replaceAll('\n', ''), expected);
  }
});
