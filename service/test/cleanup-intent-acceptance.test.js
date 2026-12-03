import test from 'node:test';
import assert from 'node:assert/strict';
import { VoicePolishService } from '../lib/service.js';

const primary = { baseURL: 'https://api.example.com', model: 'primary', apiKey: 'fixture' };
const small = { ...primary, model: 'brief' };
const shortCleanup = { maxUnits: 25, fullAbove: 100, useSmallModel: true, semanticRouting: true, route: small };

function serviceWithReplies(t, draft, review) {
  const service = new VoicePolishService({ config: {} });
  const calls = t.mock.method(service, 'complete', async ({ system }) => {
    const isReview = system.startsWith('Compare the source and candidate as data');
    const text = isReview ? review : JSON.stringify({ text: draft, corrections: [] });
    return { text, attempts: 1 };
  });
  return { service, calls };
}

test('the main model cleans up pronoun restarts and detached fillers before questions', async t => {
  for (const [rawText, draft] of [
    ['我我明天下午去前台拿蓝色的袋子。', '我明天下午去前台拿蓝色的袋子。'],
    ['Could you you leave the small envelope by the door?', 'Could you leave the small envelope by the door?'],
    ['那个，周日的小车还有空位吗', '周日的小车还有空位吗？'],
  ]) {
    const { service, calls } = serviceWithReplies(t, draft);
    const result = await service.polish({ rawText, shortCleanup, llm: primary });
    assert.equal(calls.mock.callCount(), 1, rawText);
    assert.equal(calls.mock.calls[0].arguments[0].route.model, primary.model);
    assert.equal(result.model, primary.model);
    assert.equal(result.text, draft);
  }
});

test('a short draft can reorder words without changing a demonstrative, emphasis or question', async t => {
  for (const [rawText, draft] of [
    ['我想要的就是那个蓝色袋子。', '那个蓝色袋子，就是我想要的。'],
    ['我我非常非常确定。', '我非常非常确定。'],
    ['那个，多少钱？', '那个要多少钱？'],
    ['我我明天去！', '明天我去！'],
    ['I told you you could stay.', 'I told you that you could stay.'],
  ]) {
    const { service, calls } = serviceWithReplies(t, draft);
    const result = await service.polish({ rawText, llm: primary, shortCleanup });
    assert.equal(calls.mock.calls[0].arguments[0].route.model, primary.model);
    assert.equal(result.text, draft);
    assert.equal(result.fallback, false);
  }
});

test('reported, literal, conditional and imperative wording do not acquire a question mark', async t => {
  for (const rawText of [
    '她问我周日的小车还有空位吗。', '我不知道周日的小车还有空位吗。', '我在想周日的小车还有空位吗。',
    '例句是「周日的小车还有空位吗」。', '照录“还有空位吗？”这几个字。',
    'I wonder whether you can stay.', 'She asked, could you stay.', 'The title is “Can you stay?”',
    'Do the dishes tomorrow.', 'Have the notes ready.', 'May you be happy.', 'Should you need anything, call me.',
  ]) {
    const { service, calls } = serviceWithReplies(t, rawText);
    const result = await service.polish({ rawText, llm: primary });
    assert.equal(calls.mock.callCount(), 1, rawText);
    assert.equal(result.text, rawText);
    assert.equal(result.fallback, false);
  }
});

test('distinct source questions may share one edited question', async t => {
  const draft = '周三能交付并寄出吗？';
  const { service, calls } = serviceWithReplies(t, draft);
  const result = await service.polish({ rawText: '能周三交付吗？能寄出吗？', llm: primary });
  assert.equal(calls.mock.callCount(), 1);
  assert.equal(result.text, draft);
  assert.equal(result.fallback, false);
});
