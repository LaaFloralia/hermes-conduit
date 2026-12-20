import assert from 'node:assert/strict';
import test from 'node:test';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { AUTO_RECOMMEND_REASON, autoRecommendEligible, createDecisionStore, decisionCategory } from '../src/decisions/store.mjs';
import { createDecisionService } from '../src/decisions/service.mjs';
import { startBridge } from './helpers.mjs';

const request = (extra = {}) => ({
  title: '確認する',
  summary: '内容を確認してください。',
  options: [
    { label: 'A案', detail: null, recommended: false },
    { label: 'B案', detail: '推奨', recommended: true },
  ],
  impact: '【必ず社長：確認】',
  requestId: 'auto-1',
  source: { paseoAgentId: 'agent-1', name: 'テスト' },
  ...extra,
  ...(extra.title === undefined && extra.requestId && extra.requestId !== 'auto-1'
    ? { title: `確認する ${extra.requestId}`.slice(0, 60) } : {}),
});

function fixture(t, options = {}) {
  const { start = Date.parse('2026-12-19T04:00:00Z'), ...serviceOptions } = options;
  const dir = mkdtempSync(join(tmpdir(), 'laa-decisions-auto-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  let time = start;
  const now = () => time;
  const store = createDecisionStore({ dir, now });
  const sent = [];
  let afterSend = false;
  const daemon = {
    status: async () => ({ daemonStatus: afterSend ? 'running' : 'idle', activeTurn: afterSend, pending: [], updatedAt: new Date(time - 1000).toISOString() }),
    send: async (id, message) => { sent.push({ id, ...message }); afterSend = true; },
  };
  const service = createDecisionService({ store, now, daemon, notify: null, ...serviceOptions });
  return { dir, store, service, sent, now };
}

test('auto-recommend answers only safe owner items with a single recommended option', async (t) => {
  const f = fixture(t);
  const safe = f.service.add(request({ requestId: 'safe', impact: '【必ず社長：確認】' })).decision;
  const strict = [
    ['physical', '【必ず社長：本人の操作】'],
    ['auth', '【必ず社長：本人認証】'],
    ['trade', '【必ず社長：実口座の売買】'],
    ['adoption', '【必ず社長：最終見た目】'],
  ].map(([id, impact]) => f.service.add(request({ requestId: id, impact })).decision);
  const guarded = [
    ['money', '【必ず社長：お金】'],
    ['publish', '【必ず社長：社外への公開】'],
    ['deletion', '【必ず社長：削除】'],
    ['legal', '【必ず社長：税務申告】'],
  ].map(([id, impact]) => f.service.add(request({ requestId: id, impact })).decision);
  const noRecommended = f.service.add(request({ requestId: 'norec', options: [
    { label: 'A案', detail: null, recommended: false },
    { label: 'B案', detail: null, recommended: false },
  ] })).decision;
  assert.equal(safe.category, 'owner');
  assert.equal(decisionCategory('【必ず社長：確認】').category, 'owner');
  assert.equal(autoRecommendEligible(safe), true);
  for (const r of [...strict, ...guarded, noRecommended]) assert.equal(autoRecommendEligible(r), false, r.title);

  assert.deepEqual(await f.service.applyAutoRecommend(), { enabled: false, answered: [] });
  assert.equal(f.sent.length, 0);

  const enabled = await f.service.setAutoRecommend(true);
  assert.equal(enabled.enabled, true);
  assert.deepEqual(enabled.answered, [safe.id]);
  assert.equal(f.sent.length, 1);
  assert.match(f.sent[0].text, /Monetが代理回答しました/);
  const answered = f.store.get(safe.id);
  assert.equal(answered.status, 'answered');
  assert.equal(answered.answer.answeredBy, 'monet');
  assert.equal(answered.answer.label, 'B案');
  assert.equal(answered.answer.reason, AUTO_RECOMMEND_REASON);
  assert.equal(answered.delivery.state, 'delivered');
  for (const r of [...strict, ...guarded, noRecommended]) {
    const current = f.store.get(r.id);
    assert.equal(current.status, 'open', r.title);
    assert.equal(current.answer, null);
  }
  // Idempotent: a second pass answers nothing and sends nothing.
  assert.deepEqual(await f.service.applyAutoRecommend(), { enabled: true, answered: [] });
  assert.equal(f.sent.length, 1);

  // The setting persists across a Bridge restart; new safe items are answered on the next pass.
  const store2 = createDecisionStore({ dir: f.dir, now: f.now });
  const service2 = createDecisionService({ store: store2, now: f.now, notify: null, daemon: null });
  assert.equal(service2.autoRecommendState().enabled, true);
  const next = service2.add(request({ requestId: 'safe-2', impact: '【必ず社長：確認】' })).decision;
  assert.deepEqual((await service2.applyAutoRecommend()).answered, [next.id]);
  assert.equal(store2.get(next.id).answer.label, 'B案');

  // Turning it off persists and stops future automatic answers.
  const off = await service2.setAutoRecommend(false);
  assert.equal(off.enabled, false);
  const later = service2.add(request({ requestId: 'safe-3', impact: '【必ず社長：確認】' })).decision;
  assert.deepEqual(await service2.applyAutoRecommend(), { enabled: false, answered: [] });
  assert.equal(store2.get(later.id).status, 'open');
});

test('store refuses auto-recommend on strict classes, escalations, missing recommendations, and closed items', async (t) => {
  const f = fixture(t);
  const physical = f.service.add(request({ requestId: 'physical', impact: '【必ず社長：本人の操作】' })).decision;
  const money = f.service.add(request({ requestId: 'money', impact: '【必ず社長：お金】' })).decision;
  const noRecommended = f.service.add(request({ requestId: 'norec', options: [
    { label: 'A案', detail: null, recommended: false },
    { label: 'B案', detail: null, recommended: false },
  ] })).decision;
  const delegable = f.service.add(request({ requestId: 'delegable', impact: '【任せられる】' })).decision;
  f.service.add(request({ requestId: 'scope', impact: '【必ず社長：範囲拡大】' }));
  const escalated = f.store.escalate(delegable.id, { kind: '確認', reason: '念のため社長へ' }).decision;
  assert.equal(escalated.category, 'owner');
  for (const r of [physical, money, noRecommended, escalated]) {
    assert.throws(() => f.store.autoRecommend(r.id), (e) => ['decision_owner_only', 'decision_auto_recommend_ineligible'].includes(e.code), r.title);
  }
  const safe = f.service.add(request({ requestId: 'safe', impact: '【必ず社長：確認】' })).decision;
  const first = f.store.autoRecommend(safe.id);
  assert.equal(first.replayed, false);
  assert.equal(first.decision.answer.answeredBy, 'monet');
  assert.throws(() => f.store.autoRecommend(safe.id), (e) => e.code === 'decision_auto_recommend_ineligible');
  // The owner can still overturn the automatic answer.
  const overturn = await f.service.answer({ id: safe.id, deviceId: 'phone', body: { optionIndex: 1, requestId: 'overturn' } });
  assert.equal(overturn.decision.answer.answeredBy, 'owner');
  assert.equal(overturn.decision.answer.label, 'A案');
  assert.equal(overturn.decision.overturned, true);
  assert.equal(overturn.decision.monetAnswer.reason, AUTO_RECOMMEND_REASON);
});

test('HTTP GET/PUT /v1/decisions/auto-recommend persists the toggle', async (t) => {
  const f = fixture(t);
  const h = await startBridge({ decisions: { service: f.service } });
  t.after(() => h.close());
  const token = await h.token();
  const read = () => h.request('/v1/decisions/auto-recommend', { token });
  const write = (enabled, key) => h.request('/v1/decisions/auto-recommend', { method: 'PUT', token, key, body: { enabled } });
  assert.deepEqual((await read()).body.data, { enabled: false, updatedAt: null });
  const safe = f.service.add(request({ requestId: 'http-safe', impact: '【必ず社長：確認】' })).decision;
  const on = await write(true, 'auto-on');
  assert.equal(on.status, 200);
  assert.equal(on.body.data.enabled, true);
  assert.deepEqual(on.body.data.answered, [safe.id]);
  assert.equal((await read()).body.data.enabled, true);
  assert.equal(f.store.get(safe.id).answer.answeredBy, 'monet');
  const bad = await write('yes', 'auto-bad');
  assert.equal(bad.status, 400);
  const off = await write(false, 'auto-off');
  assert.equal(off.body.data.enabled, false);
  assert.equal((await read()).body.data.enabled, false);
});

test('auto-recommend fails closed on unrecognized owner kinds, supervisorOwnerGuards, and publish/purchase text under 確認', async (t) => {
  const f = fixture(t);
  const blockedCases = [
    request({ requestId: 'unknown-kind', impact: '【必ず社長：未知の種別】' }),
    request({ requestId: 'extra-proc', impact: '【必ず社長：本人手続き】' }),
    request({ requestId: 'extra-mgmt', impact: '【必ず社長：経営判断】' }),
    request({ requestId: 'extra-sns', impact: '【必ず社長：SNS操作】' }),
    request({ requestId: 'pub-hero', impact: '【必ず社長：確認】本番HPのhero差し替え' }),
    request({ requestId: 'pub-card', title: '名刺の発注確認', impact: '【必ず社長：確認】' }),
    request({ requestId: 'pub-sns', summary: 'SNS投稿をそのまま実行します。', impact: '【必ず社長：確認】' }),
  ].map((body) => f.service.add(body).decision);

  for (const r of blockedCases) {
    assert.equal(autoRecommendEligible(r), false, `expected fail-closed for ${r.requestId} (${r.impact})`);
  }
  const enabled = await f.service.setAutoRecommend(true);
  assert.deepEqual(enabled.answered, []);
  for (const r of blockedCases) {
    assert.equal(f.store.get(r.id).status, 'open', r.requestId);
  }
});
