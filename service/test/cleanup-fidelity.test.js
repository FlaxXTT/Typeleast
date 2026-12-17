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

test('a draft copied from the cursor context falls back to the tidied transcript', async () => {
  const rawText = '你帮我把上周的会议记录整理成一段话，先讲清楚三个人分别负责什么，再写周五之前要交哪些材料，最后提醒大家下周一开始换新的会议室，直接给我可以复制的版本，不要加任何解释。';
  const copied = '好的，把原文发给我，我马上整理成可以直接复制的版本。';
  const { service, calls } = fixture([copied]);
  const result = await service.polish({
    rawText, strength: 'prompt', llm: route,
    fieldContext: { before: '上一轮对话……' + copied, selected: '', after: '', windowTitle: '聊天' },
  });
  assert.equal(calls.length, 1);
  assert.equal(result.fallback, true);
  assert.equal(result.reason, 'unrelated-output');
  assert.match(result.detail, /context-copied/);
  assert.equal(result.text, rawText);
  assert.ok(!result.text.includes(copied));
});

test('a model answer to a dictated question falls back to the question', async () => {
  const rawText = '这个报错一直返回 500，是不是因为缓存没有清导致的？';
  const answer = '如果这里的缓存是指浏览器缓存，通常不是这个 500 的主因；更像是服务端配置问题。补救按这个顺序排查：\n1. 查看服务端日志：curl -s https://example.invalid/logs。';
  const { service } = fixture([answer]);
  const result = await service.polish({ rawText, strength: 'prompt', llm: route });
  assert.equal(result.fallback, true);
  assert.equal(result.reason, 'unrelated-output');
  assert.match(result.detail, /question-answered/);
  assert.equal(result.text, rawText);
  assert.ok(result.text.endsWith('？'));
});

test('a draft unrelated to the transcript falls back instead of being inserted', async () => {
  const rawText = '明天上午九点在三楼会议室讨论秋季活动的预算和场地安排，请把需要确认的事项提前列出来。';
  const unrelated = '请把冰箱里的牛奶拿出来，顺便把窗户关上。';
  const { service } = fixture([unrelated]);
  const result = await service.polish({ rawText, strength: 'prompt', llm: route });
  assert.equal(result.fallback, true);
  assert.equal(result.reason, 'unrelated-output');
  assert.match(result.detail, /unrelated-output/);
  assert.equal(result.text, rawText);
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
