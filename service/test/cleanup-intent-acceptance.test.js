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

test('explicit requests for literal repeated wording survive a draft dropping a word', async t => {
  for (const [rawText, draft] of [
    ['我我说的是「你你」，请照录。', '我说的是「你」，请照录。'],
    ['我我这两个字要保留。', '我这两个字要保留。'],
    ['我我就是歌名。', '我就是歌名。'],
    ['You you is the exact wording.', 'You is the exact wording.'],
    ['You you is my chosen line, keep both.', 'You is my chosen line, keep both.'],
  ]) {
    const { service } = serviceWithReplies(t, draft);
    const result = await service.polish({ rawText, llm: primary, shortCleanup });
    assert.equal(result.text, rawText);
    assert.equal(result.reason, 'literal-repetition');
  }
});

test('dropping negation or changing a ticket number in a short draft triggers a factual check', async t => {
  const rawText = '我我周三不去，除非工单 17 恢复。';
  for (const [draft, issue] of [
    ['我周三去，除非工单 17 恢复。', { kind: 'omission', source: '不去', candidate: '' }],
    ['我周三不去，除非工单 18 恢复。', { kind: 'change', source: '17', candidate: '18' }],
  ]) {
    const { service, calls } = serviceWithReplies(t, draft, JSON.stringify({ ok: false, issues: [issue] }));
    const result = await service.polish({ rawText, llm: primary, shortCleanup });
    assert.equal(result.reason, 'fact-review');
    assert.equal(result.text, rawText);
    assert.deepEqual(calls.mock.calls.map(call => call.arguments[0].route.model), [primary.model, primary.model]);
  }
});

test('a declared correction cannot remove an intentionally repeated title', async t => {
  const rawText = '我我就是歌名。';
  const service = new VoicePolishService({ config: {} });
  t.mock.method(service, 'complete', async () => ({ text: JSON.stringify({
    text: '我就是歌名。', corrections: [{ asr_error: '我我', corrected_term: '我' }],
  }), attempts: 1 }));
  const result = await service.polish({ rawText, llm: primary, shortCleanup: { maxUnits: 25, fullAbove: 100 } });
  assert.equal(result.text, rawText);
  assert.equal(result.reason, 'literal-repetition');
});

test('the main model sends an expanded draft for factual review and delivers only a verified rewrite', async t => {
  const rawText = '出门后麻烦你去一趟前台，帮我把上次寄在那里的那个蓝色袋子拿回来。';
  const faithful = '麻烦你出门以后到前台去一趟。上次我把那个蓝色的袋子寄放在前台了，想请你到前台的时候帮我取出那个蓝色的袋子，再把袋子带回来。';
  const added = faithful + '前台会额外收取保管费。';
  for (const [draft, review, accepted] of [
    [faithful, JSON.stringify({ ok: true, issues: [] }), true],
    [faithful, 'unavailable', false],
    [added, JSON.stringify({ ok: false, issues: [{ kind: 'addition', source: '', candidate: '前台会额外收取保管费' }] }), false],
  ]) {
    const { service, calls } = serviceWithReplies(t, draft, review);
    const result = await service.polish({ rawText, llm: primary, shortCleanup });
    assert.equal(calls.mock.callCount(), 2, 'one generation and one factual review');
    assert.equal(calls.mock.calls[0].arguments[0].route.model, primary.model);
    const checked = JSON.parse(calls.mock.calls[1].arguments[0].user);
    assert.equal(calls.mock.calls[1].arguments[0].route.model, primary.model);
    assert.deepEqual(checked, { source: rawText, candidate: draft });
    assert.equal(result.model, primary.model);
    assert.equal(result.fallback, !accepted);
    assert.equal(result.text, accepted ? draft : rawText);
  }
});

test('short and long inputs also verify material expansions before insertion', async t => {
  const addition = '前台还会收一笔额外的保管费。';
  const review = JSON.stringify({ ok: false, issues: [{ kind: 'addition', source: '', candidate: '保管费' }] });
  for (const source of [
    '取回蓝色袋子。',
    '麻烦你去前台的时候把那个蓝色袋子取回来。袋子暂存在柜台旁边，外边贴着一张写了我名字的便签。里面的东西要按原样放好，带回来以后直接搁在我桌子旁边。要是前台的人问起是谁寄放的，请给他看我昨天下午填的那张登记单。我会把登记单放进信封，提前交给你。',
  ]) {
    const draft = source + '你到前台之后请填写新的保管协议，然后把双方签字的协议交给值班的人。' + addition;
    const { service, calls } = serviceWithReplies(t, draft, review);
    const result = await service.polish({ rawText: source, llm: primary, shortCleanup });
    assert.deepEqual(calls.mock.calls.map(call => call.arguments[0].route.model), [primary.model, primary.model]);
    assert.deepEqual(JSON.parse(calls.mock.calls[1].arguments[0].user), { source, candidate: draft });
    assert.equal(result.reason, 'fact-review');
    assert.equal(result.text.replaceAll('\n', ''), source);
  }
});

test('Apple checks an expansion on the same on-device route and holds unsupported additions', async t => {
  const llm = { baseURL: 'http://127.0.0.1/typeleast-apple-intelligence', model: 'apple-intelligence', apiKey: '' };
  const rawText = '出门后麻烦你去一趟前台，帮我把上次寄在那里的那个蓝色袋子拿回来。';
  const draft = '你出门以后请先去一趟前台，之前我把那个蓝色的袋子寄放在那里了。请帮我把蓝色袋子拿回来，并且替我付一笔保管费。';
  const review = { ok: false, issues: [{ kind: 'addition', source: '', candidate: '付一笔保管费' }] };
  const { service, calls } = serviceWithReplies(t, draft, JSON.stringify(review));
  const result = await service.polish({ rawText, llm, shortCleanup });
  assert.deepEqual(calls.mock.calls.map(call => call.arguments[0].route.model), [llm.model, llm.model]);
  assert.deepEqual(JSON.parse(calls.mock.calls[1].arguments[0].user), { source: rawText, candidate: draft });
  assert.equal(result.text, rawText);
  assert.equal(result.reason, 'fact-review');
});

test('Apple reviews changed negation and conditions while accepting unchanged constraints after reordering', async t => {
  const llm = { baseURL: 'http://127.0.0.1/typeleast-apple-intelligence', model: 'apple-intelligence' };
  for (const [rawText, draft, issue] of [
    ['明天不发。', '明天发。', { kind: 'omission', source: '不发', candidate: '' }],
    ['如果获批，明天再发。', '明天发。', { kind: 'omission', source: '如果获批', candidate: '' }],
    ['内部不发，客户发。', '客户不发，内部发。', { kind: 'change', source: '内部不发', candidate: '内部发' }],
    ["Don't send it tomorrow.", 'Send it tomorrow.', { kind: 'omission', source: "Don't", candidate: '' }],
    ['名单不发，附件如果获批就发。', '附件如果获批就发，名单不发。', null],
    ['明天讨论。', '明天再谈。', null],
  ]) {
    const { service, calls } = serviceWithReplies(t, draft, JSON.stringify({ ok: false, issues: [issue] }));
    const result = await service.polish({ rawText, llm });
    assert.equal(calls.mock.callCount(), issue ? 2 : 1, rawText);
    assert.ok(calls.mock.calls.every(call => call.arguments[0].route.model === llm.model));
    assert.equal(result.text, issue ? rawText : draft);
    assert.equal(result.fallback, Boolean(issue));
    if (issue) assert.equal(result.reason, 'fact-review');
  }
});

test('clear unpunctuated direct questions are repaired or fall back with their original wording', async t => {
  const apple = { baseURL: 'http://127.0.0.1/typeleast-apple-intelligence', model: 'apple-intelligence' };
  const requests = [
    ['那个，周日的小车还有空位吗', '周日的小车还有空位。', '周日的小车还有空位吗？'],
    ['请问周日有空位吗。', '周日有空位。', '请问周日有空位吗？'],
    ['Could you leave the envelope here', 'Leave the envelope here.', 'Could you leave the envelope here?'],
    ['Where did you leave the envelope', 'You left the envelope here.', 'Where did you leave the envelope?'],
  ];
  for (const llm of [primary, apple]) {
    for (const [rawText, draft, fixed] of requests) {
      for (const repair of [fixed, draft]) {
        const service = new VoicePolishService({ config: {} });
        const calls = t.mock.method(service, 'complete', async ({ system }) => ({
          text: system.startsWith('Repair the specified defects') ? repair : draft, attempts: 1,
        }));
        const result = await service.polish({ rawText, llm });
        assert.equal(calls.mock.callCount(), 2, rawText);
        const request = calls.mock.calls[1].arguments[0];
        assert.equal(request.route.model, llm.model);
        assert.deepEqual(JSON.parse(request.user), { source: rawText, draft });
        if (repair === fixed) {
          assert.equal(result.text, fixed);
          assert.equal(result.fallback, false);
        } else {
          assert.equal(result.reason, 'question-fidelity');
          assert.match(result.text, /吗|Could you|Where did you/u);
        }
      }
    }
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

const deepseek = { baseURL: 'https://api.deepseek.com', model: 'deepseek-flash', apiKey: 'fixture' };

function serviceWithIntentReplies(t, draft, revision, check) {
  const service = new VoicePolishService({ config: { deepSeekIntentReview: true } });
  const factCandidates = [];
  t.mock.method(service, 'complete', async ({ user }) => {
    const data = JSON.parse(user);
    if (Object.hasOwn(data, 'candidate')) {
      factCandidates.push(data.candidate);
      return { text: JSON.stringify(check(data.candidate)), attempts: 1 };
    }
    const payload = Object.hasOwn(data, 'draft') ? { decision: 'revise', text: revision } : { text: draft };
    return { text: JSON.stringify(payload), attempts: 1 };
  });
  return { service, factCandidates };
}

test('DeepSeek independently checks a changed owner and keeps the first draft on conflict or uncertainty', async t => {
  const rawText = 'Bring the invoices to the desk.';
  const draft = 'Take the invoices to the desk.';
  const revision = 'Maya will bring the invoices to the desk.';
  for (const [decision, expected] of [
    [{ ok: true, issues: [] }, revision],
    [{ ok: false, issues: [{ kind: 'addition', source: '', candidate: 'Maya' }] }, draft],
    [{ bad: 'malformed' }, draft],
  ]) {
    const { service, factCandidates } = serviceWithIntentReplies(t, draft, revision, () => decision);
    const result = await service.polish({ rawText, llm: deepseek });
    assert.deepEqual(factCandidates, [revision]);
    assert.equal(result.text, expected);
  }
});

test('discarding an auditor edit does not bypass first-draft checks', async t => {
  const rawText = 'Never share the invoices.';
  const draft = 'Share the invoices.';
  const revision = 'Maya will share the invoices.';
  const { service, factCandidates } = serviceWithIntentReplies(t, draft, revision, candidate => ({
    ok: false, issues: candidate === revision ? [{ kind: 'addition', source: '', candidate: 'Maya' }]
      : [{ kind: 'omission', source: 'Never', candidate: '' }],
  }));
  const result = await service.polish({ rawText, llm: deepseek });
  assert.deepEqual(factCandidates, [revision, draft]);
  assert.equal(result.text, rawText);
  assert.equal(result.reason, 'fact-review');
});

test('a postprocessed audit revision is checked against the exact output; unchanged drafts avoid another check', async t => {
  const rawText = '先检查数据，再给部门回复。';
  const draft = '请检查数据，然后给部门回复。';
  const revision = '先检查数据，。然后给部门回复。';
  const final = '先检查数据。然后给部门回复。';
  for (const [proposed, expected, checks] of [[revision, final, [revision, final]], [draft, draft, []]]) {
    const { service, factCandidates } = serviceWithIntentReplies(t, draft, proposed, () => ({ ok: true, issues: [] }));
    const result = await service.polish({ rawText, llm: deepseek });
    assert.deepEqual(factCandidates, checks);
    assert.equal(result.text, expected);
  }
});

test('a request to explain a schedule still requires the recipient to act', async t => {
  const rawText = '请说清明天集合地点，北门，雨大才改南门。';
  const announcement = '明天在北门集合，雨大才改南门。';
  const apple = { baseURL: 'http://127.0.0.1/typeleast-apple-intelligence', model: 'apple-intelligence' };
  for (const llm of [primary, apple]) {
    const evidence = { ok: false, issues: [{ kind: 'omission', source: '请说清', candidate: '' }] };
    const { service, calls } = serviceWithReplies(t, announcement, JSON.stringify(evidence));
    const rejected = await service.polish({ rawText, llm });
    assert.equal(calls.mock.callCount(), 3);
    assert.equal(rejected.text, rawText);
    assert.equal(rejected.reason, 'fact-review');

    const faithful = '麻烦告诉大家，明天在北门集合，雨大才改南门。';
    const verified = serviceWithReplies(t, faithful);
    const accepted = await verified.service.polish({ rawText, llm });
    assert.equal(verified.calls.mock.callCount(), 1);
    assert.equal(accepted.text, faithful);
  }
});

test('a repair that prepends the complete request to another announcement delivers the source once', async t => {
  const rawText = '请说清明天集合地点，北门，雨大才改南门。';
  const announcement = '明天在北门集合，雨大才改南门。';
  const service = new VoicePolishService({ config: {} });
  let calls = 0;
  t.mock.method(service, 'complete', async () => ({
    text: JSON.stringify({ text: ++calls === 1 ? announcement : rawText + announcement }), attempts: 1,
  }));
  const result = await service.polish({ rawText, llm: primary });
  assert.equal(calls, 2);
  assert.equal(result.text, rawText);
  assert.equal(result.reason, 'request-fidelity');
});
