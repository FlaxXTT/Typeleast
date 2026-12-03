import test from 'node:test';
import assert from 'node:assert/strict';
import { VoicePolishService } from '../lib/service.js';

test('a changed unit in dictation does not veto the draft', async () => {
  const service = new VoicePolishService({
    recognizer: { transcribe: async () => ({ text: '' }) },
    fetchImpl: async () => ({ ok: true, status: 200, json: async () => ({ choices: [{ message: { content: JSON.stringify({ status: 'ok', text: '报告周四发，不超过三月。' }) }, finish_reason: 'stop' }] }) }),
    config: { maxOutputTokens: 400, timeoutMs: 5000, strength: 'prompt', redactSecrets: true },
    logger: { warn() {}, info() {}, debug() {} },
  });
  const raw = '报告周三发，不对，改为周四，不超过三页。';
  const result = await service.polish({ rawText: raw, task: 'dictation', llm: { baseURL: 'https://api.example.com/v1', model: 'test', apiKey: 'fictional-key' } });
  assert.equal(result.text, '报告周四发，不超过三月。');
  assert.equal(result.raw, raw);
  assert.equal(result.fallback, false);
  assert.equal(result.qualityReview, undefined);
});

test('valid normalisation is still delivered', async () => {
  const service = new VoicePolishService({
    recognizer: { transcribe: async () => ({ text: '' }) },
    fetchImpl: async (_url, init) => ({ ok: true, status: 200, json: async () => ({ choices: [{ message: { content: JSON.parse(init.body).messages[0].content.startsWith('Compare the source and candidate as data') ? '{"ok":true,"issues":[]}' : JSON.stringify({ status: 'ok', text: '不超过3页。' }) }, finish_reason: 'stop' }] }) }),
    config: { maxOutputTokens: 400, timeoutMs: 5000, strength: 'prompt', redactSecrets: true },
    logger: { warn() {}, info() {}, debug() {} },
  });
  const result = await service.polish({ rawText: '不超过三页。', task: 'dictation', llm: { baseURL: 'https://api.example.com/v1', model: 'test', apiKey: 'fictional-key' } });
  assert.equal(result.text, '不超过3页。');
  assert.equal(result.fallback, false);
  assert.equal(result.qualityReview, undefined);
});

test('the recognition-to-cleanup path delivers the draft without a review dialog', async () => {
  const original = '报告周三发，不对，改为周四，不超过三页。';
  const service = new VoicePolishService({
    recognizer: { transcribe: async () => ({ text: original }) },
    fetchImpl: async () => ({ ok: true, status: 200, json: async () => ({ choices: [{ message: { content: JSON.stringify({ status: 'ok', text: '报告周四发，不超过三月。' }) }, finish_reason: 'stop' }] }) }),
    config: { maxOutputTokens: 400, timeoutMs: 5000, strength: 'prompt', redactSecrets: true, maxAudioBytes: 4194304, maxDurationSeconds: 120 },
    logger: { warn() {}, info() {}, debug() {} },
  });
  const audio = Buffer.alloc(44 + 3200);
  audio.write('RIFF'); audio.writeUInt32LE(audio.length - 8, 4); audio.write('WAVEfmt ', 8);
  audio.writeUInt32LE(16, 16); audio.writeUInt16LE(1, 20); audio.writeUInt16LE(1, 22);
  audio.writeUInt32LE(16000, 24); audio.writeUInt32LE(32000, 28); audio.writeUInt16LE(2, 32); audio.writeUInt16LE(16, 34);
  audio.write('data', 36); audio.writeUInt32LE(3200, 40);
  const result = await service.transcribeAndPolish({ audio, task: 'dictation', llm: { baseURL: 'https://api.example.com/v1', model: 'test', apiKey: 'fictional-key' } });
  assert.equal(result.text, '报告周四发，不超过三月。');
  assert.equal(result.raw, original);
  assert.equal(result.fallback, false);
  assert.equal(result.qualityReview, undefined);
});

test('the delivered draft follows the configured Chinese writing variant', async () => {
  const service = new VoicePolishService({
    recognizer: { transcribe: async () => ({ text: '' }) },
    fetchImpl: async () => ({ ok: true, status: 200, json: async () => ({ choices: [{ message: { content: JSON.stringify({ status: 'ok', text: '报告不超过三月。' }) }, finish_reason: 'stop' }] }) }),
    config: { maxOutputTokens: 400, timeoutMs: 5000, strength: 'prompt', redactSecrets: true },
    logger: { warn() {}, info() {}, debug() {} },
  });
  const result = await service.polish({ rawText: '报告不超过三页。', task: 'dictation', language: 'zh', variants: 'zh=tw', llm: { baseURL: 'https://api.example.com/v1', model: 'test', apiKey: 'fictional-key' } });
  assert.equal(result.text, '報告不超過三月。');
  assert.equal(result.raw, '报告不超过三页。');
  assert.equal(result.qualityReview, undefined);
});

test('translation is held when the reviewer detects changed content', async () => {
  const service = new VoicePolishService({
    recognizer: { transcribe: async () => ({ text: '' }) },
    fetchImpl: async (_url, init) => ({ ok: true, status: 200, json: async () => ({ choices: [{ message: { content: JSON.parse(init.body).messages[0].content.startsWith('Compare the source and candidate as data') ? JSON.stringify({ok:false,issues:[{kind:'change',source:'三页',candidate:'三月'}]}) : '三月' }, finish_reason: 'stop' }] }) }),
    config: { maxOutputTokens: 400, timeoutMs: 5000, strength: 'prompt', redactSecrets: true },
    logger: { warn() {}, info() {}, debug() {} },
  });
  const result = await service.polish({ rawText: '不超过三页。', task: 'translation', translateTo: 'ja', llm: { baseURL: 'https://api.example.com/v1', model: 'test', apiKey: 'fictional-key' } });
  assert.equal(result.text, '');
  assert.equal(result.translated, 'ja');
  assert.equal(result.qualityReview.kind, 'facts');
  assert.equal(result.qualityReview.candidate, '三月');
});

async function cleanupWithReviewer(rawText, text, reviewReply) {
  let reviewCalls = 0;
  const service = new VoicePolishService({
    recognizer: { transcribe: async () => ({ text: '' }) },
    fetchImpl: async (_url, init) => {
      const isReview = JSON.parse(init.body).messages[0].content.startsWith('Compare the source and candidate as data');
      if (isReview) {
        reviewCalls++;
        if (reviewReply instanceof Error) throw reviewReply;
      }
      const content = isReview ? reviewReply : JSON.stringify({ status: 'ok', text });
      return { ok: true, status: 200, json: async () => ({ choices: [{ message: { content }, finish_reason: 'stop' }] }) };
    },
    config: { maxOutputTokens: 400, timeoutMs: 5000, strength: 'prompt', redactSecrets: true },
    logger: { warn() {}, info() {}, debug() {} },
  });
  const result = await service.polish({ rawText, task: 'dictation', llm: { baseURL: 'https://api.example.com/v1', model: 'test', apiKey: 'fictional-key' } });
  return { result, reviewCalls };
}

test('routine wording, unchanged constraints and length alone do not start a cleanup review', async () => {
  const long = '这是今天讨论的内容，稍后会把详细记录发送给大家。'.repeat(30);
  for (const [original, edited] of [
    ['我们明天会把报告发给大家的。', '我们明天会把报告发给大家。'],
    ['这个草稿请不要发出去。', '这个草稿请不要发送。'],
    ['预算为1000元。', '预算为1,000元。'],
    ['周三还是周五交付，暂不确定。还要准备一份报告。', '1. 交付日是周三还是周五，暂不确定。\n\n2. 还要准备一份报告。'],
    ['“现在开始。”', '“现在开始。”'],
    [long, long.replace('稍后会', '稍后将')],
  ]) {
    const { result, reviewCalls } = await cleanupWithReviewer(original, edited, new Error('review should not run'));
    assert.equal(reviewCalls, 0);
    assert.equal(result.text, edited);
    assert.equal(result.qualityReview, undefined);
  }
});
