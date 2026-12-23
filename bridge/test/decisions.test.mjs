import assert from 'node:assert/strict';
import test from 'node:test';
import { mkdtempSync, rmSync, readFileSync, writeFileSync, statSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawn, spawnSync } from 'node:child_process';
import { createDecisionStore, decisionCategory } from '../src/decisions/store.mjs';
import { createDecisionService, WAIT_LIMITS } from '../src/decisions/service.mjs';
import { settledFlowDecisions } from '../src/decisions/settled.mjs';
import { createDecisionBadgePublisher, ownerBadgeCount } from '../src/decisions/badge.mjs';
import { createSessionStore } from '../src/sessions/store.mjs';
import { createSessionService } from '../src/sessions/service.mjs';
import { daemonAdapter, daemonSessionID } from '../src/sessions/daemon.mjs';
import { BridgeError } from '../src/errors.mjs';
import { startBridge } from './helpers.mjs';
import { createRefService } from '../src/refs/service.mjs';
import { decisionsCommand } from '../src/cli-decisions.mjs';

const cli = fileURLToPath(new URL('../bin/laa-bridge', import.meta.url));
const request = (extra = {}) => ({ title: '公開日を決める', summary: '公開準備が完了しました。日付を選んでください。',
  options: [{ label: '明日', detail: null, recommended: false }, { label: '来週', detail: '確認時間を確保', recommended: true }],
  impact: '【必ず社長：本人認証】', requestId: 'decision-1', source: { paseoAgentId: 'agent-1', name: 'HP｜公開' }, ...extra,
  // One conversation re-asking the same title replaces its open item; distinct asks get distinct titles.
  ...(extra.title === undefined && extra.requestId && extra.requestId !== 'decision-1' ? { title: `公開日を決める ${extra.requestId}`.slice(0, 60) } : {}) });
function fixture(t, options = {}) {
  const { start = Date.parse('2026-11-08T00:00:00Z'), ...serviceOptions } = options;
  const dir = mkdtempSync(join(tmpdir(), 'laa-decisions-test-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  let time = start;
  const now = () => time;
  const store = createDecisionStore({ dir, now });
  const notifications = [], sent = [];
  let afterSend = false;
  const daemon = { status: async () => ({ daemonStatus: afterSend ? 'running' : 'idle', activeTurn: afterSend, pending: [], updatedAt: new Date(time - 1000).toISOString() }),
    send: async (id, message) => { sent.push({ id, ...message }); afterSend = true; } };
  const service = createDecisionService({ store, now, daemon, notify: async (e) => { notifications.push(e); return { delivered: true }; }, ...serviceOptions });
  return { dir, store, service, notifications, sent, daemon, now, advance: (ms) => { time += ms; } };
}
const code = (expected) => (e) => e.code === expected;

test('store: shared add identity, recommended first, controls removed, no extra fields, 0600', (t) => {
  const f = fixture(t);
  const a = f.service.add(request({ title: '公開\n日\0を決める', secret: 'must not persist' })).decision;
  assert.match(a.id, /^dec_[0-9a-f]{16}$/);
  assert.equal(a.title, '公開日を決める');
  assert.equal(a.ref, null);
  assert.equal(a.source.sessionId, daemonSessionID('agent-1'));
  assert.deepEqual(a.options.map((o) => o.label), ['来週', '明日']);
  assert.equal(f.service.add(request({ title: '別の題名' })).decision.id, a.id);
  assert.notEqual(f.service.add(request({ source: { paseoAgentId: 'agent-2' } })).decision.id, a.id);
  assert.equal(statSync(f.store.file).mode & 0o777, 0o600);
  assert(!readFileSync(f.store.file, 'utf8').includes('must not persist'));
  const second = createDecisionStore({ dir: f.dir, now: f.now });
  assert.equal(second.get(a.id).title, a.title);
  assert(!('requestId' in f.service.get(a.id)));
});

test('store: field limits, invalid options/deadlines and free answers are rejected', (t) => {
  const f = fixture(t);
  for (const extra of [ { title: 'x'.repeat(61) }, { summary: 'x'.repeat(601) }, { options: [] },
    { options: [{ label: 'x'.repeat(81) }, { label: 'y' }] }, { options: [{ label: 'x', detail: 'a'.repeat(201) }, { label: 'y' }] },
    { options: [{ label: 'x', recommended: true }, { label: 'y', recommended: true }] }, { allowOther: 'yes' },
    { deadline: 'tomorrow' }, { deadline: '2026-02-30T00:00:00Z' }, { impact: `【必ず社長：本人認証】${'x'.repeat(201)}` }, { requestId: '\n' }, { source: { name: 'x'.repeat(201) } } ]) {
    assert.throws(() => f.service.add(request(extra)), code('decision_invalid'));
  }
  const r = f.service.add(request({ allowOther: false })).decision;
  assert.throws(() => f.store.reserve(r.id, 'phone', { requestId: 'free', optionIndex: null, note: '自由回答' }), code('decision_invalid'));
  for (const optionIndex of [-1, 2, '0', 0.5]) assert.throws(() => f.store.reserve(r.id, 'phone', { requestId: 'bad', optionIndex }), code('decision_invalid'));
  assert.throws(() => f.store.reserve(r.id, 'phone', { requestId: 'bad', optionIndex: 0, note: '\0' }), code('decision_invalid'));
});

test('strict impact prefix, legacy categories and owner-only pushes', async (t) => {
  const f = fixture(t);
  for (const impact of [null, '', ' 【任せられる】', 'prefix【任せられる】', '【必ず社長：】', '【必ず社長： 】', '【必ず社長:公開】', '【必ず社長：公\n開】']) {
    assert.throws(() => f.service.add(request({ impact })), { code: 'decision_category_required', status: 428 });
  }
  assert.equal(existsSync(f.store.file), false);
  const owner = f.service.add(request()).decision;
  assert.equal(owner.category, 'owner'); assert.equal(owner.ownerKind, '本人認証');
  const delegable = f.service.add(request({ requestId: 'delegable', impact: '【任せられる】運用' })).decision;
  assert.equal(delegable.category, 'delegable'); assert.equal(delegable.ownerKind, null);
  const disk = JSON.parse(readFileSync(f.store.file, 'utf8'));
  const legacy = { ...disk.records[0], id: 'dec_0000000000000002', requestId: 'legacy', impact: null };
  delete legacy.category; delete legacy.ownerKind;
  disk.records.push(legacy);
  writeFileSync(f.store.file, JSON.stringify(disk));
  const { items } = await f.service.list();
  assert.equal(items.find((item) => item.id === legacy.id).category, 'unmarked');
  // A category stored under an older owner-only list is re-derived, not a broken store.
  const stale = JSON.parse(readFileSync(f.store.file, 'utf8'));
  stale.records.find((r) => r.id === owner.id).category = 'delegable';
  writeFileSync(f.store.file, JSON.stringify(stale));
  assert.equal(f.store.get(owner.id).category, 'owner');
  assert.deepEqual(f.notifications.map((n) => n.meta.id), [owner.id]);
  await assert.rejects(f.service.answerAsMonet({ id: owner.id, body: { optionIndex: 0 }, reason: '推奨' }), { code: 'decision_owner_only', status: 409 });
  await assert.rejects(f.service.answerAsMonet({ id: delegable.id, body: { optionIndex: 0 }, reason: '三\n行\nの理由' }), code('decision_invalid'));
  assert.equal((await f.service.answerAsMonet({ id: legacy.id, body: { optionIndex: 0 }, reason: '任せられる件と確認' })).decision.answer.answeredBy, 'monet');
});

test('badge: only waiting owner decisions count, and answering and withdrawing clear them', async (t) => {
  const f = fixture(t);
  const first = f.service.add(request()).decision;
  const second = f.service.add(request({ requestId: 'second' })).decision;
  f.service.add(request({ requestId: 'delegable', impact: '【任せられる】' }));
  assert.equal(ownerBadgeCount([
    { category: 'unmarked', status: 'open' },
    { category: 'future-category', status: 'open' },
    { status: 'open' },
  ]), 0);
  await f.service.list();
  assert.equal(ownerBadgeCount(f.store.all()), 2);
  const answer = await f.service.answer({ id: first.id, deviceId: 'phone', body: { optionIndex: 0, requestId: 'answer-1' } });
  assert.equal(answer.ownerBadgeCount, 1);
  f.service.withdraw(second.id, '取り下げ');
  assert.equal(ownerBadgeCount(f.store.all()), 0);
});

test('badge publisher observes out-of-process withdrawals and expiry without a board read', async (t) => {
  const f = fixture(t);
  const withdraw = f.service.add(request()).decision;
  const expires = f.service.add(request({ requestId: 'expires', deadline: new Date(f.now() + 1000).toISOString() })).decision;
  f.service.add(request({ requestId: 'proxy', impact: '【任せられる】' }));
  const sent = [];
  let next;
  const publisher = createDecisionBadgePublisher({ store: f.store, now: f.now, deliver: async (event) => {
    sent.push(event);
    next?.();
    return { delivered: true };
  } });
  await publisher.refresh();
  t.after(publisher.start());
  const changed = new Promise((resolve, reject) => {
    const timeout = setTimeout(() => reject(new Error('withdraw did not trigger the live publisher')), 2500);
    next = () => { clearTimeout(timeout); resolve(); };
  });
  createDecisionStore({ dir: f.dir, now: f.now }).withdraw(withdraw.id, '取り下げ');
  await changed;
  f.advance(1000);
  await publisher.refresh();
  if (sent.at(-1).badge !== 0) await publisher.refresh();
  assert.equal(f.store.get(expires.id).status, 'withdrawn');
  assert.deepEqual(sent.map((e) => e.badge), [2, 1, 0]);
  assert(sent.every((e) => e.type === 'decision.badge' && Object.keys(e).length === 3));
});

test('badge publisher retries the same update and coalesces an answer before daemon delivery', async (t) => {
  const f = fixture(t);
  const row = f.service.add(request()).decision;
  const attempts = [];
  const publisher = createDecisionBadgePublisher({ store: f.store, now: f.now, deliver: async (event) => {
    attempts.push(event);
    return { delivered: attempts.length !== 1 };
  } });
  await publisher.refresh();
  await publisher.refresh();
  assert.equal(attempts.length, 1);
  f.advance(30_000);
  await publisher.refresh();
  assert.equal(attempts[0].event_id, attempts[1].event_id);
  let settle;
  const deliveryStarted = new Promise((resolve) => { settle = resolve; });
  let release;
  const waiting = new Promise((resolve) => { release = resolve; });
  const service = createDecisionService({ store: f.store, now: f.now, notify: null, refreshBadge: publisher.refresh,
    daemon: { ...f.daemon, send: async (...args) => { settle(); await waiting; return f.daemon.send(...args); } } });
  const answered = service.answer({ id: row.id, deviceId: 'phone', body: { optionIndex: 0, requestId: 'answer-before-delivery' } });
  await deliveryStarted;
  const badgeBeforeDelivery = attempts.at(-1).badge;
  release();
  assert.equal((await answered).ownerBadgeCount, 0);
  assert.equal(badgeBeforeDelivery, 0);
  assert.notEqual(attempts[1].event_id, attempts[2].event_id);
});

test('Monet delivery, idempotent replay, owner HTTP overturn, and answer-time stats', async (t) => {
  const f = fixture(t);
  const r = f.service.add(request({ impact: '【任せられる】' })).decision;
  f.service.add(request({ requestId: 'protected' }));
  const byMonet = () => f.service.answerAsMonet({ id: r.id, body: { optionIndex: 0 }, reason: '確認時間を確保' });
  const proxy = await byMonet();
  assert.equal(proxy.decision.delivery.state, 'delivered');
  assert.deepEqual(proxy.decision.answer, { optionIndex: 0, label: '来週', note: null, answeredAt: new Date(f.now()).toISOString(),
    deviceId: 'monet', answeredBy: 'monet', reason: '確認時間を確保' });
  assert.equal(f.sent.length, 1);
  assert.match(f.sent[0].text, /Monetが代理回答しました/);
  assert.equal((await byMonet()).replayed, true);
  assert.equal((await f.service.list()).items.find((row) => row.id === r.id).answer.answeredBy, 'monet');
  f.advance(10_000);
  const h = await startBridge({ decisions: { service: f.service } }); t.after(() => h.close());
  const token = await h.token();
  const post = (key) => h.request(`/v1/decisions/${r.id}/answer`, { method: 'POST', token, key, body: { requestId: key, optionIndex: 1, answeredBy: 'monet' } });
  const reply = await post('overturn');
  assert.equal(reply.status, 200);
  const { decision } = reply.body.data;
  assert.equal(decision.overturned, true);
  assert.deepEqual(decision.monetAnswer, proxy.decision.answer);
  assert.equal(decision.answer.answeredBy, 'owner'); assert.equal(decision.answer.label, '明日');
  assert.equal(decision.delivery.state, 'delivered');
  assert.match(f.sent[1].text, /社長がMonetの回答を変更/);
  assert.equal((await post('overturn')).status, 200);
  assert.equal((await post('another')).body.error.code, 'decision_closed');
  assert.equal((await byMonet()).decision.overturned, true);
  assert.equal(f.sent.length, 2);
  assert.deepEqual(f.service.stats(), { answeredByMonet: 1, overturnedByOwner: 1, ownerOnlyOpen: 1, monetOpen: 0, ownerAnswered: 1, monetOpenOldestAt: null, monetOpenStale: 0, monetDeliveryFailed: 0, escalated: 0 });
  const since = new Date(f.now()).toISOString();
  assert.deepEqual(f.service.stats(since), { answeredByMonet: 0, overturnedByOwner: 1, ownerOnlyOpen: 1, monetOpen: 0, ownerAnswered: 1, monetOpenOldestAt: null, monetOpenStale: 0, monetDeliveryFailed: 0, escalated: 0 });
  assert.deepEqual(f.service.monetLog(), [{ subject: r.title, chosenOption: '来週', reason: '確認時間を確保', time: proxy.decision.answer.answeredAt }]);
  assert.deepEqual(f.service.monetLog(since), []);
  assert.throws(() => f.service.stats('2026-02-30T00:00:00Z'), code('decision_invalid'));
});

test('owner overturn waits for an in-flight Monet delivery and sends only the current answer afterward', async (t) => {
  const f = fixture(t);
  let release, started;
  const paused = new Promise((resolve) => { release = resolve; });
  const inFlight = new Promise((resolve) => { started = resolve; });
  f.daemon.send = async (_id, message) => { f.sent.push(message); if (f.sent.length === 1) { started(); await paused; } };
  const r = f.service.add(request({ impact: '【任せられる】' })).decision;
  const proxy = f.service.answerAsMonet({ id: r.id, body: { optionIndex: 0 }, reason: '手順' });
  await inFlight;
  const owner = await f.service.answer({ id: r.id, deviceId: 'phone', body: { requestId: 'owner', optionIndex: 1 } });
  assert.equal(owner.decision.delivery.waiting, true); assert.equal(owner.decision.overturned, true);
  await f.service.deliverWaiting(); assert.equal(f.sent.length, 1);
  release(); await proxy;
  f.advance(15_001);
  await f.service.deliverWaiting();
  assert.equal(f.sent.length, 2);
  assert.match(f.sent[1].text, /選択: 明日/);
});

test('store: corrupt JSON and invalid schema refuse writes without resetting', (t) => {
  const f = fixture(t);
  f.service.add(request());
  const invalidRecord = JSON.parse(readFileSync(f.store.file, 'utf8'));
  invalidRecord.records[0].options[0].label = '';
  for (const raw of ['{bad', '{"schema":9}', '{"schema":1,"records":{},"operations":{},"notifications":{}}', JSON.stringify(invalidRecord)]) {
    writeFileSync(f.store.file, raw);
    assert.throws(() => f.store.all(), code('decisions_store_unavailable'));
    assert.throws(() => f.service.add(request()), code('decisions_store_unavailable'));
    assert.equal(readFileSync(f.store.file, 'utf8'), raw);
  }
});

test('answer: fixed Japanese text, stable message id, readback, device replay, closed conflicts', async (t) => {
  const f = fixture(t);
  const r = f.service.add(request()).decision;
  const body = { requestId: 'answer-1', optionIndex: 0, note: 'お願いします' };
  const a = await f.service.answer({ id: r.id, deviceId: 'phone', body });
  assert.equal(a.decision.delivery.state, 'delivered');
  assert.equal(a.decision.answer.deviceId, 'phone');
  assert.deepEqual(f.sent, [{ id: 'agent-1', messageId: `${r.id}:answer:1`, queue: true, force: false, text: `【判断ボードの回答】${r.id}「公開日を決める」\n選択: 来週\n補足: お願いします\n（社長が判断ボードで選びました。この判断で作業を続けてください。）` }]);
  assert.deepEqual(await f.service.answer({ id: r.id, deviceId: 'phone', body }), a);
  assert.equal(f.sent.length, 1);
  await assert.rejects(f.service.answer({ id: r.id, deviceId: 'phone', body: { ...body, optionIndex: 1 } }), code('decision_request_conflict'));
  await assert.rejects(f.service.answer({ id: r.id, deviceId: 'other', body }), code('decision_closed'));
  assert.deepEqual((await f.service.list()).items.map((i) => [i.status, i.delivery.state]), [['answered', 'delivered']]); f.advance(86_400_000); assert.deepEqual((await f.service.list()).items, []); // 回答済み shows a day
});

test('answer: no agent stores free answer for CLI without daemon or notification', async (t) => {
  const f = fixture(t, { daemon: null });
  const r = f.service.add(request({ source: {} })).decision;
  assert.equal(r.source.sessionId, null);
  const a = await f.service.answer({ id: r.id, deviceId: 'phone', body: { requestId: 'free', optionIndex: null, note: '再来週' } });
  assert.equal(a.decision.delivery.state, 'stored');
  assert.equal(a.decision.answer.label, '再来週');
  assert.equal(f.sent.length, 0);
  assert.equal(f.store.get(r.id).answer.label, '再来週');
});

// A conversation that no longer exists cannot take the answer: it leaves the
// board without a 届いていません notice, and 届け直す is refused (owner, 2026-11-14).
for (const failure of ['not_found', 'agent_archived']) {
  test(`delivery: ${failure} retires the answer instead of asking for a resend`, async (t) => {
    const f = fixture(t);
    f.daemon.status = async () => {
      if (failure === 'agent_archived') return { archivedAt: '2026-11-08' };
      throw new BridgeError(404, failure, 'do not leak details');
    };
    const r = f.service.add(request()).decision;
    const a = await f.service.answer({ id: r.id, deviceId: 'phone', body: { requestId: 'answer', optionIndex: 0 } });
    assert.equal(a.decision.status, 'answered');
    assert.equal(a.decision.delivery.state, 'gone');
    assert.equal(a.decision.delivery.error, failure);
    assert.equal((await f.service.list()).items.length, 0);
    await f.service.sync();
    assert.equal(f.notifications.filter((e) => e.kind === 'decision.failed').length, 0);
    await assert.rejects(f.service.answer({ id: r.id, deviceId: 'phone', body: { requestId: 'retry' }, retry: true }), code('decision_closed'));
    assert.equal(f.sent.length, 0);
  });
}

for (const failure of ['pending_decision_requires_reply', 'paseo_unavailable', 'delivery_unconfirmed']) {
  test(`delivery: ${failure} stays answered, visible, notifies once and retry uses next attempt`, async (t) => {
    const f = fixture(t);
    const normal = f.daemon.status;
    f.daemon.status = async () => {
      if (failure === 'pending_decision_requires_reply') return { pending: [{}] };
      if (failure === 'delivery_unconfirmed') return { daemonStatus: 'idle', updatedAt: '2026-11-07T00:00:00Z' };
      throw new BridgeError(503, failure, 'do not leak details');
    };
    const r = f.service.add(request()).decision;
    const a = await f.service.answer({ id: r.id, deviceId: 'phone', body: { requestId: 'answer', optionIndex: 0 } });
    assert.equal(a.decision.status, 'answered');
    assert.equal(a.decision.delivery.state, 'failed');
    assert.equal(a.decision.delivery.error, failure);
    assert.equal((await f.service.list()).items[0].id, r.id);
    await f.service.sync();
    assert.equal(f.notifications.filter((e) => e.kind === 'decision.failed').length, 1);
    f.daemon.status = normal;
    const retried = await f.service.answer({ id: r.id, deviceId: 'phone', body: { requestId: 'retry' }, retry: true });
    assert.equal(retried.decision.delivery.state, 'delivered');
    assert.equal(retried.decision.delivery.messageId, `${r.id}:answer:2`);
    assert.equal(retried.decision.delivery.attempts, 2);
    await f.service.answer({ id: r.id, deviceId: 'phone', body: { requestId: 'retry' }, retry: true });
    assert.equal(f.sent.filter((m) => m.messageId.endsWith(':2')).length, 1);
    await assert.rejects(f.service.answer({ id: r.id, deviceId: 'phone', body: { requestId: 'retry-again' }, retry: true }), code('decision_closed'));
  });
}

test('delivery: updatedAt advancement confirms an already completed turn; unknown errors are redacted', async (t) => {
  const f = fixture(t);
  let calls = 0;
  f.daemon.status = async () => ({ updatedAt: new Date(f.now() + (++calls > 1 ? 1000 : -1000)).toISOString(), daemonStatus: 'idle' });
  const r = f.service.add(request()).decision;
  assert.equal((await f.service.answer({ id: r.id, deviceId: 'phone', body: { requestId: 'a', optionIndex: 1 } })).decision.delivery.state, 'delivered');
  const other = f.service.add(request({ requestId: 'two' })).decision;
  f.daemon.send = async () => { throw new Error('private-path-and-secret'); };
  const failed = await f.service.answer({ id: other.id, deviceId: 'phone', body: { requestId: 'b', optionIndex: 0 } });
  assert.equal(failed.decision.delivery.error, 'paseo_unavailable');
  assert(!readFileSync(f.store.file, 'utf8').includes('private-path-and-secret'));
});

test('concurrent answers cannot send twice; interrupted pending delivery becomes retryable', async (t) => {
  const f = fixture(t);
  const r = f.service.add(request()).decision;
  let release;
  f.daemon.send = async () => { await new Promise((resolve) => { release = resolve; }); };
  const a = f.service.answer({ id: r.id, deviceId: 'phone', body: { requestId: 'a', optionIndex: 0 } });
  await new Promise((resolve) => setImmediate(resolve));
  await assert.rejects(f.service.answer({ id: r.id, deviceId: 'phone2', body: { requestId: 'b', optionIndex: 1 } }), code('decision_closed'));
  assert.equal((await f.service.answer({ id: r.id, deviceId: 'phone', body: { requestId: 'a', optionIndex: 0 } })).decision.delivery.state, 'pending');
  release(); await a;
  const other = f.service.add(request({ requestId: 'two' })).decision;
  f.store.reserve(other.id, 'phone', { requestId: 'crash', optionIndex: 0 });
  f.advance(61_000); await f.service.sync();
  assert.equal(f.store.get(other.id).delivery.error, 'delivery_unconfirmed');
});

test('list: failures first, deadlines then newest, native questions merged, archived and deleted excluded, dynamic refs', async (t) => {
  const sessionStore = { all: () => [
    { id: 'ses_1111111111111111', name: 'Native question', phase: 'awaiting_decision', pending: { kinds: ['question'] }, createdAt: '2026-11-06T00:00:00Z' },
    { id: 'ses_2222222222222222', phase: 'awaiting_decision', archivedAt: '2026-11-08' },
    { id: 'ses_3333333333333333', phase: 'awaiting_decision', daemonArchivedAt: '2026-11-08' },
    { id: 'ses_4444444444444444', phase: 'awaiting_decision', daemonDeletedAt: '2026-11-08' },
  ] };
  const sessions = { syncDaemon: async () => {}, decision: async () => ({ requests: [{ questions: [{ question: '選んでください' }] }] }) };
  const f = fixture(t, { sessionStore, sessions, refs: (kind) => kind === 'session' ? 'S3' : 'J1' });
  const later = f.service.add(request({ requestId: 'later', deadline: '2026-11-10T00:00:00Z' })).decision;
  const early = f.service.add(request({ requestId: 'early', deadline: '2026-11-09T00:00:00Z' })).decision;
  f.advance(1000);
  const newest = f.service.add(request({ requestId: 'newest' })).decision;
  const failed = f.service.add(request({ requestId: 'failed', deadline: '2026-11-20T00:00:00Z' })).decision;
  const reserved = f.store.reserve(failed.id, 'phone', { requestId: 'answer', optionIndex: 0 }).decision;
  f.store.settle(failed.id, reserved.delivery.messageId, 'failed', 'paseo_unavailable');
  const items = (await f.service.list()).items;
  assert.deepEqual(items.map((r) => r.id ?? r.sessionId), [failed.id, early.id, later.id, newest.id, 'ses_1111111111111111']);
  assert.equal(items[0].ref, 'J1'); assert.equal(items[0].sourceRef, 'S3');
  assert.equal(f.store.get(failed.id).ref, null);
  assert.equal(items.at(-1).summary, '選んでください'); assert.deepEqual(items.at(-1).kinds, ['question']);
});

test('notifications: CLI file is detected, new is deduplicated across restart, finished suppressed only while open', async (t) => {
  const f = fixture(t);
  const sessionStore = createSessionStore({ file: join(f.dir, 'sessions.json'), now: f.now });
  let status = 'running';
  const daemon = { list: async () => [{ id: 'agent-1', title: 'HP', status, createdAt: new Date(f.now()).toISOString(), updatedAt: new Date(f.now()).toISOString() }], workspacePins: async () => [] };
  const notifications = [];
  const sessions = createSessionService({ sessionStore, daemon, adapter: {}, decisions: f.service, notify: async (n) => { notifications.push(n); }, now: f.now });
  await sessions.syncDaemon();
  const otherStore = createDecisionStore({ dir: f.dir, now: f.now });
  const r = otherStore.add(request()).decision;
  status = 'idle'; f.advance(1000); await sessions.syncDaemon();
  assert.equal(notifications.length, 0);
  assert.equal(f.notifications.length, 1);
  assert.equal(f.notifications[0].kind, 'decision.new');
  assert.equal(f.notifications[0].body, '推奨: 来週');
  assert.equal(f.notifications[0].deepLink, `laa://work/decisions/${r.id}`);
  await createDecisionService({ store: otherStore, notify: async () => { assert.fail('duplicate after restart'); } }).sync();
  f.service.withdraw(r.id, '自分で解決');
  status = 'running'; f.advance(1000); await sessions.syncDaemon();
  status = 'idle'; f.advance(1000); await sessions.syncDaemon();
  assert.equal(notifications.length, 0);
});

test('history: retain closed 30 days; prune closed records, operations, notifications; retain open', async (t) => {
  const f = fixture(t);
  const open = f.service.add(request()).decision;
  const withdrawn = f.service.add(request({ requestId: 'withdraw' })).decision;
  f.service.withdraw(withdrawn.id, '解決');
  assert.equal(f.service.withdraw(withdrawn.id, '再試行').status, 'withdrawn');
  const answered = f.service.add(request({ requestId: 'answer', source: {} })).decision;
  await f.service.answer({ id: answered.id, deviceId: 'phone', body: { requestId: 'a', optionIndex: 1 } });
  assert.throws(() => f.service.withdraw(answered.id, '変更'), code('decision_closed'));
  f.advance(29 * 86400_000); assert.equal(f.store.all().length, 3);
  f.advance(2 * 86400_000); await f.service.sync();
  assert.deepEqual(f.store.all().map((r) => r.id), [open.id]);
  assert.deepEqual(JSON.parse(readFileSync(f.store.file, 'utf8')).operations, {});
  assert.notEqual(f.service.add(request({ requestId: 'withdraw' })).decision.id, withdrawn.id);
});

test('HTTP: authenticated read, reply scope, idempotency and closed detail history', async (t) => {
  const f = fixture(t);
  const r = f.service.add(request()).decision;
  const h = await startBridge({ decisions: { service: f.service } });
  t.after(() => h.close());
  const reader = await h.token(['sessions:read']);
  const writer = await h.token(['sessions:read', 'sessions:write']);
  assert.equal((await h.request('/v1/decisions')).status, 401);
  assert.equal((await h.request('/v1/decisions', { token: reader })).body.data.items[0].id, r.id);
  assert.equal((await h.request(`/v1/decisions/${r.id}`, { token: reader })).body.data.id, r.id);
  const path = `/v1/decisions/${r.id}/answer`;
  const body = { optionIndex: 0, requestId: 'http' };
  assert.equal((await h.request(path, { method: 'POST', token: reader, key: 'read-only', body })).status, 403);
  assert.equal((await h.request(path, { method: 'POST', token: writer, body })).status, 400);
  assert.equal((await h.request(path, { method: 'POST', token: writer, key: 'one', body: '{bad' })).status, 400);
  const a = await h.request(path, { method: 'POST', token: writer, key: 'two', body });
  assert.equal(a.status, 200); assert.equal(a.body.data.decision.delivery.state, 'delivered');
  assert.equal((await h.request(path, { method: 'POST', token: writer, key: 'two', body })).status, 200);
  assert.equal((await h.request(path, { method: 'POST', token: writer, key: 'three', body })).status, 200);
  assert.equal(f.sent.length, 1);
  assert.equal((await h.request(path, { method: 'POST', token: writer, key: 'four', body: { ...body, requestId: 'second' } })).status, 409);
  assert.equal((await h.request(`/v1/decisions/${r.id}`, { token: reader })).body.data.status, 'answered');
});

test('HTTP: full 8,000-char quick note and 1,500-char free answer survive store, delivery and replay', async (t) => {
  const f = fixture(t);
  const h = await startBridge({ decisions: { service: f.service } });
  t.after(() => h.close());
  const writer = await h.token(['sessions:write']);
  const reader = await h.token(['sessions:read']);
  for (const [name, optionIndex, quick, size] of [['option', 0, true, 8000], ['free', null, false, 1500]]) {
    const { id } = f.service.add(request({ requestId: name })).decision;
    const path = `/v1/decisions/${id}`;
    const prefix = '　音声の回答。\n\n二段目を保持👩‍💻。\t';
    const note = `${prefix}${'返'.repeat(size - [...prefix].length - 1)}。`;
    assert.equal([...note].length, size);
    const body = { requestId: `answer-${name}`, optionIndex, note, quick };
    const tooLong = await h.request(`${path}/answer`, { method: 'POST', token: writer, key: `${name}-over`, body: { ...body, note: '字'.repeat(8001) } });
    assert.equal(tooLong.status, 400);
    assert.equal(tooLong.body.error.code, 'decision_note_too_long');
    assert.match(tooLong.body.error.message, /8000文字以内/);
    assert.equal(f.store.get(id).status, 'open');
    const accepted = await h.request(`${path}/answer`, { method: 'POST', token: writer, key: name, body });
    assert.equal(accepted.status, 200);
    assert.equal(accepted.body.data.decision.delivery.state, 'delivered');
    const reload = await h.request(path, { token: reader });
    assert.equal(reload.status, 200);
    const saved = reload.body.data.answer[optionIndex === null ? 'label' : 'note'];
    assert.equal([...saved].length, size);
    assert.deepEqual(Buffer.from(saved, 'utf8'), Buffer.from(note, 'utf8'));
    assert.ok(f.sent.at(-1).text.includes(`${optionIndex === null ? '選択: ' : '補足: '}${note}\n`));
    const count = f.sent.length;
    assert.equal((await h.request(`${path}/answer`, { method: 'POST', token: writer, key: `${name}-retry`, body })).status, 200);
    assert.equal(f.sent.length, count);
  }
  assert.ok(f.notifications.every(n => !n.body.includes('二段目を保持')));
});

test('HTTP integration: CLI file + native questions, existing reply tickets, failed delivery retry through shared daemon', async (t) => {
  const agents = [
    { id: 'board-agent', title: '公開の会話', status: 'idle', createdAt: '2026-11-08T00:00:00Z', updatedAt: '2026-11-08T00:00:00Z' },
    { id: 'native-agent', title: '質問の会話', status: 'idle', createdAt: '2026-11-08T00:00:00Z', updatedAt: '2026-11-08T00:00:00Z', pendingPermissions: [{ id: 'question-1', kind: 'question', name: 'request_user_input_async', input: { questions: [{ title: 'どちらにしますか', options: ['A', 'B'] }] } }] },
  ];
  const sent = [], replied = [], notifications = [];
  let fail = true;
  const daemon = daemonAdapter({ connect: async () => ({
    fetchAgents: async () => ({ entries: agents.map((agent) => ({ agent })), pageInfo: {} }),
    fetchWorkspaces: async () => ({ entries: [] }),
    fetchAgent: async ({ agentId }) => ({ agent: agents.find((a) => a.id === agentId) }),
    sendMessage: async (id, message, options) => { if (fail) throw new Error('unavailable'); sent.push({ id, message, options }); Object.assign(agents[0], { status: 'running', activeTurn: { id: 'new-turn' } }); },
    respondToPermissionAndWait: async (id, requestId, response) => { replied.push({ id, requestId, response }); agents[1].pendingPermissions = []; },
    close: async () => {},
  }) });
  const h = await startBridge({ sessions: { daemon, notify: async () => {} }, decisions: { notify: async (e) => { notifications.push(e); return { delivered: true }; } },
    refs: (stateDir) => createRefService({ file: join(stateDir, 'refs.json') }) });
  t.after(() => h.close());
  const token = await h.token();
  await h.request('/v1/sessions', { token });
  await h.refs.observeSource('session');
  const added = runCli(h.stateDir, ['add', '--title', '公開日', '--summary', '公開日を選んでください', '--option', '明日', '--option', '来週', '--agent', 'board-agent', '--request-id', 'http-cli', '--impact', '【必ず社長：本人認証】', '--json']);
  assert.equal(added.status, 0, added.stderr);
  const r = JSON.parse(added.stdout).decision;
  assert.equal(r.source.name, '公開の会話');
  const ownerBoard = await h.request('/v1/decisions', { token });
  assert.equal(ownerBoard.status, 200); assert.equal(ownerBoard.body.data.audience, 'owner'); assert.equal(ownerBoard.body.data.items.length, 1);
  const board = await h.request('/v1/decisions?audience=all', { token });
  assert.equal(board.status, 200); assert.equal(board.body.data.items.length, 2);
  assert.equal(board.body.data.items.find((i) => i.kind === 'session').summary, 'どちらにしますか');
  assert.equal(notifications.filter((n) => n.kind === 'decision.new').length, 1);
  // The decision holds J1 from the first sync, and the notice carries it.
  const boardItem = board.body.data.items.find((i) => i.kind === 'board');
  assert.equal(boardItem.ref, 'J1'); assert.match(boardItem.sourceRef, /^S\d+$/);
  assert.equal(notifications.find((n) => n.kind === 'decision.new').title, '判断 J1: 公開日');
  assert.equal(h.refs.resolve('j1').holder.kind, 'decision');
  const native = daemonSessionID('native-agent');
  const ticket = (await h.request(`/v1/sessions/${native}/decision`, { token })).body.data;
  const reply = await h.request(`/v1/sessions/${native}/reply`, { method: 'POST', token, key: 'native-answer', body: { requestHash: ticket.requestHash, expiresAt: ticket.expiresAt, requestId: 'question-1', decision: 'answer', answers: { '0': 'B' } } });
  assert.equal(reply.status, 200); assert.equal(replied[0].response.updatedInput.answers['Question 1'], 'B');
  const answer = await h.request(`/v1/decisions/${r.id}/answer`, { method: 'POST', token, key: 'board-answer', body: { requestId: 'answer', optionIndex: 1 } });
  assert.equal(answer.status, 200); assert.equal(answer.body.data.decision.delivery.state, 'failed');
  fail = false;
  const retry = await h.request(`/v1/decisions/${r.id}/retry`, { method: 'POST', token, key: 'board-retry', body: { requestId: 'retry' } });
  assert.equal(retry.status, 200); assert.equal(retry.body.data.decision.delivery.state, 'delivered');
  assert.equal(sent[0].options.activeTurnBehavior, 'steer'); assert.equal(sent[0].options.messageId, `${r.id}:answer:2`);
  assert(!sent[0].message.includes('補足:'));
  assert.equal((await h.request('/v1/decisions', { token })).body.data.items.filter((i) => i.status !== 'answered').length, 0);
  // Delivered: it stays in 回答済み for a day, so J1 is still held.
  await h.refs.observeSource('decision');
  assert.equal(h.refs.refFor('decision', r.id), 'J1');
  assert.equal(JSON.parse(runCli(h.stateDir, ['status', r.id, '--json']).stdout).decision.delivery.state, 'delivered');
});

test('daemon: delivery snapshot keeps activeTurn and archive state without changing native question view', async () => {
  const agent = { id: 'agent', title: 'Title', status: 'idle', activeTurn: { id: 'turn' }, archivedAt: '2026-11-07', pendingPermissions: [{ id: 'q', kind: 'question', name: 'request_user_input_async', input: { questions: [{ title: '質問', options: ['はい', 'いいえ'] }] } }] };
  const adapter = daemonAdapter({ connect: async () => ({ fetchAgent: async () => ({ agent }), fetchWorkspaces: async () => ({ entries: [] }), close: async () => {} }) });
  const status = await adapter.status('agent');
  assert.equal(status.activeTurn, true); assert.equal(status.archivedAt, '2026-11-07'); assert.equal(status.phase, 'awaiting_decision');
  const d = await adapter.decision('agent');
  assert.deepEqual(d.requests[0].questions, [{ question: '質問', options: ['はい', 'いいえ'] }]);
});

function runCli(dir, args) {
  return spawnSync(cli, ['decide', ...args], { env: { ...process.env, PASEO_AGENT_ID: '', LAA_BRIDGE_STATE_DIR: dir }, encoding: 'utf8' });
}
test('real CLI: category enforcement, option/note proxy, replay, stats and report log', (t) => {
  const f = fixture(t);
  const base = ['add', '--title', '題', '--summary', '選択', '--option', '案A', '--option', '案B', '--request-id', 'proxy', '--json'];
  const rejected = runCli(f.dir, base);
  assert.notEqual(rejected.status, 0);
  assert.equal(JSON.parse(rejected.stdout).error.code, 'decision_category_required');
  const add = (...flags) => JSON.parse(runCli(f.dir, [...base, ...flags]).stdout).decision;
  const owner = add('--impact', '【必ず社長：本人認証】');
  const delegated = add('--impact', '【任せられる】', '--request-id', 'delegable');
  const note = add('--impact', '【任せられる】', '--request-id', 'note');
  const answer = (id, ...choice) => runCli(f.dir, ['answer', id, ...choice, '--by', 'monet', '--reason', '判断根拠', '--json']);
  assert.equal(JSON.parse(answer(owner.id, '--option', '1').stdout).error.code, 'decision_owner_only');
  const refStore = createRefService({ file: join(f.dir, 'refs.json') });
  refStore.registerSource('decision', () => [{ key: delegated.id, title: delegated.title }]);
  return refStore.observeSource('decision').then(() => {
    const ref = refStore.refFor('decision', delegated.id);
    assert.equal(JSON.parse(answer(ref, '--option', '2').stdout).decision.answer.label, '案B');
    assert.equal(JSON.parse(answer(ref, '--option', '2').stdout).replayed, true);
    assert.equal(JSON.parse(answer(note.id, '--note', '自由回答').stdout).decision.answer.label, '自由回答');
    assert.deepEqual(JSON.parse(runCli(f.dir, ['stats', '--json']).stdout),
      { ok: true, answeredByMonet: 2, overturnedByOwner: 0, ownerOnlyOpen: 1, monetOpen: 0, ownerAnswered: 0, monetOpenOldestAt: null, monetOpenStale: 0, monetDeliveryFailed: 0, escalated: 0 });
    const log = JSON.parse(runCli(f.dir, ['list', '--monet-log', '--since', '2000-01-01T00:00:00Z', '--json']).stdout);
    assert.deepEqual(log.items.map((row) => row.chosenOption).sort(), ['案B', '自由回答']);
    assert(log.items.every((row) => row.subject === '題' && row.reason === '判断根拠' && Date.parse(row.time) > 0));
  });
});

test('real CLI: add/status/list/withdraw, replay, usage/not-found/conflict/input/store exit codes', (t) => {
  // Real CLI uses live wall clock (30d retention prune); anchor fixture near now.
  const f = fixture(t, { start: Date.now() - 60_000 });
  const args = ['add', '--title', '判断', '--summary', '説明', '--option', '案A::詳細', '--option', '案B', '--recommended', '2', '--no-other', '--request-id', 'cli', '--impact', '【必ず社長：本人認証】', '--json'];
  const added = runCli(f.dir, args); assert.equal(added.status, 0, added.stderr);
  const r = JSON.parse(added.stdout).decision;
  assert.equal(r.options[0].label, '案B'); assert.equal(r.allowOther, false);
  assert.equal(JSON.parse(runCli(f.dir, args).stdout).decision.id, r.id);
  assert.equal(JSON.parse(runCli(f.dir, ['status', r.id, '--json']).stdout).decision.status, 'open');
  assert.equal(JSON.parse(runCli(f.dir, ['list', '--json']).stdout).items.length, 1);
  // Listing from CLI must leave the server's notification untouched.
  assert.equal(f.store.notificationDone(r.id, 'new'), false);
  assert.equal(runCli(f.dir, ['withdraw', r.id, '--reason', '解決', '--json']).status, 0);
  assert.equal(JSON.parse(runCli(f.dir, ['list', '--json']).stdout).items.length, 0);
  assert.equal(runCli(f.dir, ['status', 'dec_0000000000000000', '--json']).status, 3);
  assert.equal(runCli(f.dir, ['add']).status, 2);
  assert.equal(runCli(f.dir, ['add', '--title']).status, 2);
  assert.equal(runCli(f.dir, ['list', '--unknown', 'x']).status, 2);
  assert.equal(runCli(f.dir, args.map((v) => v === '判断' ? '題'.repeat(61) : v)).status, 5);
  const answered = f.service.add(request({ source: {}, requestId: 'stored' })).decision;
  f.store.reserve(answered.id, 'phone', { requestId: 'stored-answer', optionIndex: 0 });
  assert.equal(runCli(f.dir, ['withdraw', answered.id, '--reason', '解決']).status, 4);
  writeFileSync(f.store.file, '{bad');
  assert.equal(runCli(f.dir, ['list', '--json']).status, 6);
});

test('real CLI: shows the J number the server assigned and accepts it for status, without writing refs.json', (t) => {
  const f = fixture(t);
  const added = runCli(f.dir, ['add', '--title', '番号', '--summary', '説明', '--option', '案A', '--option', '案B', '--request-id', 'cli-ref', '--impact', '【必ず社長：本人認証】', '--json']);
  assert.equal(added.status, 0, added.stderr);
  const id = JSON.parse(added.stdout).decision.id;
  assert.equal(JSON.parse(added.stdout).decision.ref, null);
  assert.equal(existsSync(join(f.dir, 'refs.json')), false, 'the CLI never creates the registry');
  // The server numbers it (here: the same registry the server uses).
  createRefService({ file: join(f.dir, 'refs.json') }).observe('decision', [{ key: id, title: '番号', createdAt: new Date().toISOString(), external: {} }]);
  const status = runCli(f.dir, ['status', 'j1', '--json']);
  assert.equal(status.status, 0, status.stderr);
  assert.equal(JSON.parse(status.stdout).decision.id, id);
  assert.equal(JSON.parse(status.stdout).decision.ref, 'J1');
  assert.equal(JSON.parse(runCli(f.dir, ['list', '--json']).stdout).items[0].ref, 'J1');
});

test('real concurrent CLI writers keep one record for one idempotency key', async (t) => {
  const f = fixture(t);
  const args = ['decide', 'add', '--title', '判断', '--summary', '説明', '--option', '案A', '--option', '案B', '--request-id', 'race', '--impact', '【必ず社長：本人認証】', '--json'];
  const run = () => new Promise((resolve, reject) => {
    const child = spawn(cli, args, { env: { ...process.env, PASEO_AGENT_ID: '', LAA_BRIDGE_STATE_DIR: f.dir }, stdio: ['ignore', 'pipe', 'pipe'] });
    let out = '', err = ''; child.stdout.on('data', (b) => { out += b; }); child.stderr.on('data', (b) => { err += b; });
    child.on('error', reject); child.on('close', (status) => { if (status !== 0) reject(new Error(err)); else resolve(JSON.parse(out).decision.id); });
  });
  const ids = await Promise.all([run(), run(), run(), run()]);
  assert.equal(new Set(ids).size, 1); assert.equal(f.store.all().length, 1);
});

test('real concurrent CLI writers: 5 rounds of 4 writers keep one record per key and exit 0', async (t) => {
  const f = fixture(t, { start: Date.now() - 60_000 });
  const run = (args) => new Promise((resolve, reject) => {
    const child = spawn(cli, ['decide', ...args], { env: { ...process.env, PASEO_AGENT_ID: '', LAA_BRIDGE_STATE_DIR: f.dir }, stdio: ['ignore', 'pipe', 'pipe'] });
    let out = '', err = '';
    child.stdout.on('data', (b) => { out += b; });
    child.stderr.on('data', (b) => { err += b; });
    child.on('error', reject);
    child.on('close', (status) => resolve({ status, out, err }));
  });
  const roundIds = [];
  for (let round = 1; round <= 5; round += 1) {
    const args = ['add', '--title', `判断${round}`, '--summary', '説明', '--option', '案A', '--option', '案B',
      '--request-id', `stress-${round}`, '--impact', '【必ず社長：本人認証】', '--json'];
    const results = await Promise.all(Array.from({ length: 4 }, () => run(args)));
    for (const result of results) {
      assert.equal(result.status, 0, result.err);
      assert.equal(JSON.parse(result.out).ok, true);
    }
    const ids = results.map((result) => JSON.parse(result.out).decision.id);
    assert.equal(new Set(ids).size, 1, `round ${round} split one key across records`);
    roundIds.push(ids[0]);
  }
  assert.equal(new Set(roundIds).size, 5);
  assert.equal(f.store.all().length, 5);
});

test('decisionsCommand: non-BridgeError keeps generic stdout/stderr and logs only safe metadata', async () => {
  const secret = 'TOP-SECRET-PATH-/Users/owner/private/body';
  let out = '', err = '', calls = 0;
  const io = {
    write: (s) => {
      if (calls++ === 0) {
        const error = new Error(`failed at ${secret}`);
        error.name = 'SyntheticError';
        error.code = 'EIO';
        error.errno = -5;
        error.syscall = 'write';
        throw error;
      }
      out += s;
    },
    writeErr: (s) => { err += s; },
  };
  const status = await decisionsCommand(['help'], { json: true }, io);
  assert.equal(status, 1);
  assert.deepEqual(JSON.parse(out), { ok: false, error: { code: 'internal_error', message: 'unexpected failure' } });
  assert.ok(!out.includes(secret));
  const lines = err.split('\n').filter(Boolean);
  assert.equal(lines.length, 2);
  assert.equal(lines[0], 'laa-bridge: internal_error detail: SyntheticError code=EIO errno=-5 syscall=write');
  assert.equal(lines[1], 'laa-bridge: internal_error: unexpected failure');
  assert.ok(!err.includes(secret));
});

// A conversation in the middle of a turn refuses a second foreground prompt.
function busyFixture(t, options = {}) {
  const f = fixture(t, options);
  const state = { busy: true, archived: false, down: false, raceOnce: false };
  f.daemon.status = async () => {
    if (state.down) throw new BridgeError(503, 'paseo_unavailable', 'down');
    return { daemonStatus: state.busy ? 'running' : 'idle', activeTurn: state.busy, pending: [], archivedAt: state.archived ? '2026-11-08T00:00:00Z' : null,
      updatedAt: new Date(f.now() - 1000).toISOString() };
  };
  f.daemon.send = async (id, message) => {
    if (state.busy || state.raceOnce) { state.raceOnce = false; throw new BridgeError(409, 'session_busy', 'busy'); }
    f.sent.push({ id, ...message }); state.busy = true;
  };
  return { ...f, state };
}
const failedNotices = (f) => f.notifications.filter((e) => e.kind === 'decision.failed');

test('waiting: an answer to a busy conversation waits, stays on the board without a failure notice, then is delivered once the turn ends', async (t) => {
  const f = busyFixture(t);
  const r = f.service.add(request()).decision;
  const a = await f.service.answer({ id: r.id, deviceId: 'phone', body: { requestId: 'answer', optionIndex: 0 } });
  assert.equal(a.decision.delivery.state, 'pending');
  assert.equal(a.decision.delivery.waiting, true);
  assert.equal(a.decision.delivery.error, null);
  // Past the 60 s interruption rule and several checks: still waiting, never failed.
  for (let i = 0; i < 20; i += 1) { f.advance(15_000); await f.service.deliverWaiting(); }
  const listed = (await f.service.list()).items.find((i) => i.id === r.id);
  assert.equal(listed.delivery.state, 'pending'); assert.equal(listed.delivery.waiting, true);
  assert.equal(failedNotices(f).length, 0); assert.equal(f.sent.length, 0);
  // The owner cannot pile retries onto a waiting answer.
  await assert.rejects(f.service.answer({ id: r.id, deviceId: 'phone', body: { requestId: 'retry' }, retry: true }), code('decision_closed'));
  f.state.busy = false;
  f.advance(15_000); await f.service.deliverWaiting();
  const done = f.store.get(r.id);
  assert.equal(done.delivery.state, 'delivered');
  assert.equal(done.delivery.messageId, `${r.id}:answer:1`);
  assert(!('waiting' in done.delivery) && !('waitingSince' in done.delivery) && !('holds' in done.delivery));
  assert.deepEqual(f.sent.map((m) => m.messageId), [`${r.id}:answer:1`]);
  assert.equal((await f.service.list()).items.filter((i) => i.status !== 'answered' || i.delivery.state !== 'delivered').length, 0);
  assert.equal(failedNotices(f).length, 0);
});

test('waiting: one send per answer across concurrent passes, a lost race and later passes', async (t) => {
  const f = busyFixture(t);
  const r = f.service.add(request()).decision;
  await f.service.answer({ id: r.id, deviceId: 'phone', body: { requestId: 'answer', optionIndex: 0 } });
  // The turn ended, but another prompt wins the race: the answer goes back to waiting.
  f.state.busy = false; f.state.raceOnce = true;
  f.advance(15_000); await f.service.deliverWaiting();
  assert.equal(f.store.get(r.id).delivery.waiting, true); assert.equal(f.store.get(r.id).delivery.holds, 2);
  assert.equal(f.sent.length, 0);
  f.advance(15_000);
  await Promise.all([f.service.deliverWaiting(), f.service.deliverWaiting(), f.service.deliverWaiting()]);
  assert.equal(f.store.get(r.id).delivery.state, 'delivered');
  // A second service on the same file (the CLI, or the next Bridge) finds nothing left to send.
  const other = createDecisionService({ store: createDecisionStore({ dir: f.dir, now: f.now }), now: f.now, daemon: f.daemon, notify: null });
  f.state.busy = false; f.advance(60_000);
  await other.deliverWaiting(); await f.service.deliverWaiting();
  assert.equal(f.sent.length, 1);
  // A send claimed by a Bridge that then stopped is never repeated: it becomes a visible failure.
  const second = f.service.add(request({ requestId: 'two' })).decision;
  f.state.busy = true;
  await f.service.answer({ id: second.id, deviceId: 'phone', body: { requestId: 'answer-2', optionIndex: 0 } });
  const held = f.store.get(second.id);
  assert(f.store.release(second.id, held.delivery.messageId)); // claimed, then the Bridge died mid-send
  assert.equal(f.store.release(second.id, held.delivery.messageId), null);
  f.state.busy = false; f.advance(61_000);
  await other.deliverWaiting(); await other.sync();
  assert.equal(f.store.get(second.id).delivery.state, 'failed');
  assert.equal(f.store.get(second.id).delivery.error, 'delivery_unconfirmed');
  assert.equal(f.sent.length, 1);
});

test('waiting: an archived or deleted conversation leaves the board quietly; a stopped Paseo and an expired wait fail visibly, once', async (t) => {
  for (const [failure, arrange] of [
    ['agent_archived', (f) => { f.state.archived = true; }],
    ['not_found', (f) => { f.daemon.status = async () => { throw new BridgeError(404, 'not_found', 'gone'); }; }],
  ]) {
    const f = busyFixture(t);
    const r = f.service.add(request()).decision;
    await f.service.answer({ id: r.id, deviceId: 'phone', body: { requestId: 'answer', optionIndex: 0 } });
    arrange(f);
    f.advance(15_000); await f.service.deliverWaiting(); await f.service.deliverWaiting();
    assert.equal((await f.service.list()).items.find((i) => i.id === r.id), undefined);
    const gone = f.store.get(r.id);
    assert.equal(gone.delivery.state, 'gone'); assert.equal(gone.delivery.error, failure);
    assert(!('waiting' in gone.delivery));
    assert.equal(failedNotices(f).length, 0);
    assert.equal(f.sent.length, 0);
  }
  // Paseo restarting is tolerated for five minutes; stopped for longer is a failure.
  const f = busyFixture(t);
  const r = f.service.add(request()).decision;
  await f.service.answer({ id: r.id, deviceId: 'phone', body: { requestId: 'answer', optionIndex: 0 } });
  f.state.down = true;
  f.advance(15_000); await f.service.deliverWaiting();
  f.advance(120_000); await f.service.deliverWaiting();
  assert.equal(f.store.get(r.id).delivery.waiting, true);
  f.state.down = false; f.advance(15_000); await f.service.deliverWaiting();
  f.state.down = true;
  for (let i = 0; i < 6; i += 1) { f.advance(60_000); await f.service.deliverWaiting(); }
  assert.equal(f.store.get(r.id).delivery.error, 'paseo_unavailable');
  assert.equal(failedNotices(f).length, 1);
  // A day of a busy conversation ends the wait; that failure is not picked up again.
  const g = busyFixture(t);
  const d = g.service.add(request()).decision;
  await g.service.answer({ id: d.id, deviceId: 'phone', body: { requestId: 'answer', optionIndex: 0 } });
  g.advance(86_400_000 + 1); await g.service.deliverWaiting(); await g.service.deliverWaiting();
  assert.equal(g.store.get(d.id).delivery.error, 'delivery_wait_expired');
  assert.equal(failedNotices(g).length, 1);
  g.state.busy = false;
  const retried = await g.service.answer({ id: d.id, deviceId: 'phone', body: { requestId: 'retry' }, retry: true });
  assert.equal(retried.decision.delivery.state, 'delivered'); assert.equal(retried.decision.delivery.attempts, 2);
});

// The LAA Work engine queues a message behind a running turn, once per message id.
function engineFixture(t) {
  const f = busyFixture(t);
  const status = f.daemon.status;
  f.daemon.status = async (...args) => ({ ...(await status(...args)), engine: 'laa-work' });
  f.daemon.send = async (id, message) => {
    if (f.state.busy && !message.queue) throw new BridgeError(409, 'session_busy', 'busy');
    if (!f.sent.some((m) => m.messageId === message.messageId)) f.sent.push({ id, ...message });
    return { queued: f.state.busy };
  };
  return f;
}

test('waiting: a Work engine conversation that never idles gets the answer queued behind its turn, once, and it leaves the board (2026-11-26)', async (t) => {
  const f = engineFixture(t);
  const r = f.service.add(request()).decision;
  const a = await f.service.answer({ id: r.id, deviceId: 'phone', body: { requestId: 'answer', optionIndex: 0 } });
  assert.equal(a.decision.delivery.state, 'delivered');
  assert.equal(a.decision.delivery.queued, true);
  assert(!('waiting' in a.decision.delivery));
  assert.deepEqual(f.sent.map((m) => m.messageId), [`${r.id}:answer:1`]);
  assert.equal((await f.service.list()).items.find((i) => i.id === r.id)?.delivery.state, 'delivered');
  for (let i = 0; i < 5; i += 1) { f.advance(60_000); await f.service.deliverWaiting(); }
  assert.equal(f.sent.length, 1);
  assert.equal(failedNotices(f).length, 0);
});

test('waiting: an answer already held for a busy Work engine conversation is queued on the next pass, not after the turn ends', async (t) => {
  const f = busyFixture(t);
  const r = f.service.add(request()).decision;
  await f.service.answer({ id: r.id, deviceId: 'phone', body: { requestId: 'answer', optionIndex: 0 } });
  assert.equal(f.store.get(r.id).delivery.waiting, true);
  // The Bridge restarts with the engine-aware path while the conversation is still working.
  const g = engineFixture(t);
  const service = createDecisionService({ store: f.store, now: f.now, daemon: g.daemon, notify: null });
  g.state.busy = true;
  await service.deliverWaiting();
  const done = f.store.get(r.id);
  assert.equal(done.delivery.state, 'delivered'); assert.equal(done.delivery.queued, true);
  assert.deepEqual(g.sent.map((m) => m.messageId), [`${r.id}:answer:1`]);
  await service.deliverWaiting();
  assert.equal(g.sent.length, 1);
  // A conversation asking its own question still keeps the answer waiting.
  const h = engineFixture(t);
  const status = h.daemon.status;
  h.daemon.status = async (...args) => ({ ...(await status(...args)), pending: [{ id: 'perm' }] });
  const q = h.service.add(request()).decision;
  const answered = await h.service.answer({ id: q.id, deviceId: 'phone', body: { requestId: 'answer', optionIndex: 0 } });
  assert.equal(answered.decision.delivery.state, 'failed'); assert.equal(answered.decision.delivery.error, 'pending_decision_requires_reply');
  assert.equal(h.sent.length, 0);
});

test('waiting: survives a Bridge restart, and an answer an earlier Bridge filed as failed(session_busy) is picked up', async (t) => {
  const f = busyFixture(t);
  const r = f.service.add(request()).decision;
  await f.service.answer({ id: r.id, deviceId: 'phone', body: { requestId: 'answer', optionIndex: 0 } });
  // Written by the Bridge before this change.
  const old = f.service.add(request({ requestId: 'old', source: { paseoAgentId: 'agent-2' } })).decision;
  const reserved = f.store.reserve(old.id, 'phone', { requestId: 'old-answer', optionIndex: 1 }).decision;
  f.store.settle(old.id, reserved.delivery.messageId, 'failed', 'session_busy');
  const other = f.service.add(request({ requestId: 'other', source: { paseoAgentId: 'agent-3' } })).decision;
  const kept = f.store.reserve(other.id, 'phone', { requestId: 'other-answer', optionIndex: 1 }).decision;
  f.store.settle(other.id, kept.delivery.messageId, 'failed', 'agent_archived');
  // The stored shape stays readable by the store's own validation.
  const raw = JSON.parse(readFileSync(f.store.file, 'utf8')).records.find((x) => x.id === r.id).delivery;
  assert.deepEqual(Object.keys(raw).sort(), ['attempts', 'deliveredAt', 'error', 'holds', 'messageId', 'state', 'waiting', 'waitingSince']);
  assert.equal(raw.state, 'pending'); assert.equal(raw.error, null);
  // Restart: a new store and service over the same file.
  f.advance(3_600_000);
  const store = createDecisionStore({ dir: f.dir, now: f.now });
  const notices = [];
  const service = createDecisionService({ store, now: f.now, daemon: f.daemon, notify: async (e) => { notices.push(e); return { delivered: true }; } });
  await service.sync();
  assert.equal(store.get(r.id).delivery.waiting, true);
  await service.deliverWaiting(); // startup pass: still busy
  assert.equal(store.get(old.id).delivery.state, 'pending'); assert.equal(store.get(old.id).delivery.waiting, true);
  assert.equal(store.get(old.id).delivery.messageId, `${old.id}:answer:1`);
  assert.equal(store.get(other.id).delivery.error, 'agent_archived');
  assert.equal(f.sent.length, 0);
  f.state.busy = false;
  f.advance(60_000); await service.deliverWaiting();
  f.state.busy = false;
  f.advance(60_000); await service.deliverWaiting();
  assert.deepEqual(f.sent.map((m) => `${m.id} ${m.messageId}`).sort(), [`agent-1 ${r.id}:answer:1`, `agent-2 ${old.id}:answer:1`].sort());
  assert.equal(store.get(r.id).delivery.state, 'delivered'); assert.equal(store.get(old.id).delivery.state, 'delivered');
  assert.equal(notices.filter((e) => e.kind === 'decision.failed' && e.dedupeKey.startsWith(r.id)).length, 0);
});

test('gone: an asker that is archived, deleted or past its deadline leaves the board, and its answer is never resent', async (t) => {
  const agents = { 'agent-1': { archivedAt: null }, 'agent-2': { archivedAt: '2026-11-08T00:00:00Z' } };
  const daemon = {
    status: async (id) => {
      if (id === 'agent-down') throw new BridgeError(503, 'paseo_unavailable', 'down');
      if (!agents[id]) throw new BridgeError(404, 'not_found', 'Paseo agent not found');
      return { daemonStatus: 'idle', activeTurn: false, pending: [], updatedAt: new Date(0).toISOString(), ...agents[id] };
    },
    send: async () => { throw new BridgeError(404, 'not_found', 'Paseo agent not found'); },
  };
  const f = fixture(t, { daemon, sessionStore: { all: () => [{ id: daemonSessionID('agent-9'),
    delegate: { sessionId: 'agent-9' }, daemonDeletedAt: '2026-11-08T00:00:00Z' }] } });
  const kept = f.service.add(request({ requestId: 'kept' })).decision;
  const archived = f.service.add(request({ requestId: 'archived', source: { paseoAgentId: 'agent-2' } })).decision;
  const deleted = f.service.add(request({ requestId: 'deleted', source: { paseoAgentId: 'agent-9' } })).decision;
  const unreachable = f.service.add(request({ requestId: 'unreachable', source: { paseoAgentId: 'agent-down' } })).decision;
  const expired = f.service.add(request({ requestId: 'expired', deadline: '2026-11-08T12:00:00Z' })).decision;
  // Answered while its conversation was already gone: the delivery failed with not_found.
  const lost = f.service.add(request({ requestId: 'lost', source: { paseoAgentId: 'agent-7' } })).decision;
  const answered = await f.service.answer({ id: lost.id, deviceId: 'phone', body: { requestId: 'a1', optionIndex: 0 } });
  // Retired at once: not 届いていません, not 届け直す.
  assert.equal(answered.decision.delivery.state, 'gone');
  assert.equal(answered.decision.delivery.error, 'not_found');
  f.advance(86_400_000);
  const ids = (await f.service.list()).items.map((r) => r.id);
  // Paseo being unreachable is not proof the conversation is gone.
  assert.deepEqual(ids.sort(), [kept.id, unreachable.id].sort());
  assert.equal(f.store.get(archived.id).status, 'withdrawn');
  assert.equal(f.store.get(deleted.id).status, 'withdrawn');
  assert.equal(f.store.get(expired.id).status, 'withdrawn');
  const gone = f.store.get(lost.id);
  assert.equal(gone.status, 'answered');
  assert.equal(gone.delivery.state, 'gone');
  assert.equal(gone.delivery.error, 'not_found');
  assert.equal(gone.answer.label, '来週');
  // The board's 届け直す has nothing to send to: the retry is refused, nothing is sent.
  await assert.rejects(f.service.answer({ id: lost.id, deviceId: 'phone', body: { requestId: 'r1' }, retry: true }), code('decision_closed'));
  // The record still reads back (detail, history) and survives a reload.
  assert.equal(createDecisionStore({ dir: f.dir, now: f.now }).get(lost.id).delivery.state, 'gone');
});

test('add: a short Paseo id resolves to the one full id it names', (t) => {
  const sessionStore = { all: () => [
    { id: 'ses_aaaaaaaaaaaaaaaa', delegate: { sessionId: 'c0e83149-0f40-4f25-b29b-64f3bcf126d6' } },
    { id: 'ses_bbbbbbbbbbbbbbbb', delegate: { sessionId: 'd1111111-0000-4000-8000-000000000001' } },
    { id: 'ses_cccccccccccccccc', delegate: { sessionId: 'd1111111-0000-4000-8000-000000000002' } },
  ] };
  const f = fixture(t, { sessionStore });
  assert.equal(f.service.add(request({ requestId: 's1', source: { paseoAgentId: 'c0e83149' } })).decision.source.paseoAgentId, 'c0e83149-0f40-4f25-b29b-64f3bcf126d6');
  // Ambiguous or unknown prefixes are kept as given.
  assert.equal(f.service.add(request({ requestId: 's2', source: { paseoAgentId: 'd1111111' } })).decision.source.paseoAgentId, 'd1111111');
  assert.equal(f.service.add(request({ requestId: 's3', source: { paseoAgentId: 'e2222222' } })).decision.source.paseoAgentId, 'e2222222');
});

test('D-47: only the owner\'s own physical operation and authentication stay owner-only; brand and design choices are Monet\'s', async (t) => {
  const f = fixture(t);
  for (const kind of ['本人の操作', '本人操作', '本人の物理操作', '物理操作', '本人認証', '本人の認証', '本人', '本人 の 操作', 'Physical operation', 'authentication', 'Passkey', 'biometric', "owner's operation", '売買', '実口座', '発注', '取引の開始', 'Trading', 'trade']) {
    assert.equal(decisionCategory(`【必ず社長：${kind}】`).category, 'owner', kind);
  }
  for (const kind of ['停止', 'ブランドの好み', 'ブランド', '好み', '見た目', 'デザイン案', '名前', 'ロゴ', 'Brand', 'brand preference', 'BRAND', 'ｂｒａｎｄ', 'design']) {
    assert.deepEqual(decisionCategory(`【必ず社長：${kind}】`), { category: 'delegable', ownerKind: kind }, kind);
  }
  for (const kind of ['お金', '削除', '公開範囲', '社外への公開', '契約', '税務申告']) {
    assert.deepEqual(decisionCategory(`【必ず社長：${kind}】`), { category: 'owner', ownerKind: kind, highRisk: true }, kind);
  }
  assert.deepEqual(decisionCategory('【必ず社長：範囲拡大】'), { category: 'delegable', ownerKind: '範囲拡大', highRisk: true });
  for (const kind of ['本人の判断', '選択', 'look', 'aesthetic', 'new kind']) {
    assert.deepEqual(decisionCategory(`【必ず社長：${kind}】`), { category: 'owner', ownerKind: kind }, kind);
  }
  const money = f.service.add(request({ requestId: 'money', impact: '【必ず社長：お金】$1' })).decision;
  const scope = f.service.add(request({ requestId: 'scope', impact: '【必ず社長：範囲拡大】別件含む' })).decision;
  const brand = f.service.add(request({ requestId: 'brand', impact: '【必ず社長：ブランドの好み】' })).decision;
  const physical = f.service.add(request({ requestId: 'physical', impact: '【必ず社長：本人の操作】' })).decision;
  const auth = f.service.add(request({ requestId: 'auth', impact: '【必ず社長：本人認証】' })).decision;
  assert.equal(money.category, 'owner'); assert.equal(money.highRisk, true);
  assert.equal(scope.category, 'delegable'); assert.equal(scope.highRisk, true);
  assert.equal(brand.category, 'delegable'); assert.equal(brand.ownerKind, 'ブランドの好み');
  await f.service.list();
  assert.deepEqual(f.notifications.map((n) => n.meta.id).sort(), [money.id, physical.id, auth.id].sort());
  await assert.rejects(f.service.answerAsMonet({ id: money.id, body: { optionIndex: 0 }, reason: '社長指示04:25・追加購入なし' }), { code: 'decision_owner_only', status: 409 });
  assert.equal((await f.service.answerAsMonet({ id: scope.id, body: { optionIndex: 0 }, reason: '範囲拡大は要件内で調整' })).decision.answer.answeredBy, 'monet');
  const design = (await f.service.answerAsMonet({ id: brand.id, body: { optionIndex: 1 }, reason: '紙色と細い罫の基準に合う。\n案Aは色数が多く本文が埋もれる。' })).decision;
  assert.equal(design.answer.answeredBy, 'monet'); assert.equal(design.answer.reason, '紙色と細い罫の基準に合う。\n案Aは色数が多く本文が埋もれる。');
  for (const reason of ['a\nb\nc', 'a\rb', 'x'.repeat(201), '\n']) await assert.rejects(f.service.answerAsMonet({ id: scope.id, body: { optionIndex: 0 }, reason }), { code: 'decision_invalid' }, JSON.stringify(reason));
  for (const id of [money.id, physical.id, auth.id]) await assert.rejects(f.service.answerAsMonet({ id, body: { optionIndex: 0 }, reason: '推奨' }), { code: 'decision_owner_only', status: 409 });
  assert.equal(f.service.stats().answeredByMonet, 2); assert.equal(f.service.stats().ownerOnlyOpen, 3);
  // Records written before D-47 stored 【必ず社長：ブランドの好み】 as owner, and guard kinds
  // like 【必ず社長：お金】 stored as delegable before the unified table: both still read and
  // re-derive their current category on read.
  const disk = JSON.parse(readFileSync(f.store.file, 'utf8'));
  const base = disk.records.find((r) => r.id === physical.id);
  const legacyMoney = { ...base, id: 'dec_00000000000000aa', requestId: 'legacy-money', title: '古い支払い', impact: '【必ず社長：お金】', category: 'delegable', ownerKind: 'お金' };
  const legacyBrand = { ...base, id: 'dec_00000000000000ab', requestId: 'legacy-brand', title: '古いロゴ', impact: '【必ず社長：ブランドの好み】', category: 'owner', ownerKind: 'ブランドの好み' };
  disk.records.push(legacyMoney, legacyBrand);
  writeFileSync(f.store.file, JSON.stringify(disk));
  assert.equal(f.store.get(legacyMoney.id).category, 'owner');
  await assert.rejects(f.service.answerAsMonet({ id: legacyMoney.id, body: { optionIndex: 1 }, reason: '推奨案' }), { code: 'decision_owner_only', status: 409 });
  assert.equal(f.store.get(legacyBrand.id).category, 'delegable');
  assert.equal((await f.service.answerAsMonet({ id: legacyBrand.id, body: { optionIndex: 1 }, reason: '推奨案' })).decision.answer.answeredBy, 'monet');
  assert.equal(JSON.parse(readFileSync(f.store.file, 'utf8')).records.find((x) => x.id === legacyBrand.id).category, 'delegable');
  // The owner overturning Monet's design choice: the board row keeps both answers for the
  // supervisor's memory candidate (orchestrate overturned_decision_candidates).
  await f.service.answer({ id: brand.id, deviceId: 'phone', body: { optionIndex: 0, requestId: 'overturn' } });
  const row = (await f.service.list()).items.find((r) => r.id === brand.id);
  assert.equal(row.overturned, true); assert.equal(row.monetAnswer.label, brand.options[1].label); assert.equal(row.answer.label, brand.options[0].label);
  assert.equal(row.monetAnswer.reason, '紙色と細い罫の基準に合う。\n案Aは色数が多く本文が埋もれる。');
});

test('GA-10: real-account trading kinds are owner-only and Monet cannot answer them', async (t) => {
  const f = fixture(t);
  for (const kind of ['売買', '実口座', '発注', '取引', '実口座の発注', 'Trade', 'trading', 'real account', 'Real-Account']) {
    assert.equal(decisionCategory(`【必ず社長：${kind}】`).category, 'owner', kind);
  }
  const trade = f.service.add(request({ requestId: 'trade', impact: '【必ず社長：売買】Gazania 実口座' })).decision;
  assert.equal(trade.category, 'owner');
  await assert.rejects(f.service.answerAsMonet({ id: trade.id, body: { optionIndex: 0 }, reason: '推奨' }), { code: 'decision_owner_only', status: 409 });
  assert.equal(f.service.stats().answeredByMonet, 0);
});

test('2026-11-28: the same conversation re-asking the same title replaces its open item', (t) => {
  const f = fixture(t);
  const first = f.service.add(request({ requestId: 'icon-1', title: 'アイコン案' })).decision;
  const again = f.service.add(request({ requestId: 'icon-2', title: 'アイコン案' }));
  assert.deepEqual(again.superseded, [first.id]);
  assert.equal(f.store.get(first.id).status, 'withdrawn');
  const other = f.service.add(request({ requestId: 'icon-3', title: 'アイコン案', source: { paseoAgentId: 'agent-2' } })).decision;
  assert.equal(f.store.get(again.decision.id).status, 'open'); assert.equal(other.status, 'open');
});

test('sync: dispatches decision.new push for owner decisions while skipping delegable decisions', async (t) => {
  const f = fixture(t);
  const cliStore = createDecisionStore({ dir: f.dir, now: f.now });
  const owner = cliStore.add(request({ requestId: 'cli-owner', impact: '【必ず社長：本人認証】確認' })).decision;
  cliStore.add(request({ requestId: 'cli-delegable', impact: '【任せられる】運用判断' }));
  await f.service.sync();
  assert.equal(f.notifications.length, 1);
  assert.equal(f.notifications[0].kind, 'decision.new');
  assert.equal(f.notifications[0].meta.id, owner.id);
});

test('multilineText preserves line breaks in summary, option detail, and impact, while rejecting PC CLI / unverified Chrome login dumps', (t) => {
  const f = fixture(t);
  const saved = f.service.add(request({
    requestId: 'multiline-1',
    summary: '一行目\r\n・項目A  \n\n\n\n・項目B\x07',
    options: [
      { label: '案A', detail: '詳細1行目\r\n詳細2行目   ', recommended: true },
      { label: '案B', detail: '単一行', recommended: false },
    ],
    impact: '【必ず社長：本人認証】影響1行目\n影響2行目\n\n\n影響3行目',
  }), [], { author: 'agent' }).decision;
  assert.equal(saved.summary, '一行目\n・項目A\n\n・項目B');
  assert.equal(saved.options[0].detail, '詳細1行目\n詳細2行目');
  assert.equal(saved.impact, '【必ず社長：本人認証】影響1行目\n影響2行目\n\n影響3行目');
  assert.equal(f.store.get(saved.id).summary, '一行目\n・項目A\n\n・項目B');

  // Reject raw PC CLI commands and solvable Chrome login / 2FA / SMS / passkey prompts on owner-required agent decisions.
  for (const bad of [
    { summary: '次の手順を実行してください: node /Users/laa/script.mjs' },
    { summary: 'ターミナルで実行してください: launchctl kickstart gui/501/com.laa.bridge' },
    { summary: 'bash setup.sh で設定を更新してください' },
    { summary: '端末で実行して git status を確認してください' },
    { summary: 'op://Private/token を確認してください' },
    { summary: 'Chrome でログインしてください。' },
    { summary: 'Chrome でログインしてください（SMS認証コードの入力が必要なため）。' },
    { summary: 'Chrome でログインしてください（パスキー必須）。' },
    { summary: 'SMS認証コードを入力して2FAを通過してください。' },
    { summary: 'メール確認コードを入力してください。' },
    { summary: 'TOTPコードを入力してログインしてください。' },
  ]) {
    assert.throws(
      () => f.service.add(request({ requestId: `bad-${Math.random()}`, ...bad }), [], { author: 'agent' }),
      { code: 'decision_pc_command_forbidden', status: 422 },
      JSON.stringify(bad),
    );
  }

  // Allow Chrome login / 2FA when a truly non-delegable physical/biometric/vault blocker is explicitly stated.
  for (const okSummary of [
    'Chrome でログインしてください（物理セキュリティキーのタッチが必要なため）。',
    'Chrome でログインしてください（生体認証のみ対応・パスワード代替なし）。',
    '本人確認書類の提出と顔認証が必要です。',
    'Chrome でログインしてください（iPhone外SMSへの送信のみで端末未登録）。',
  ]) {
    const allowedPhysical = f.service.add(request({
      requestId: `ok-physical-${Math.random()}`,
      summary: okSummary,
    }), [], { author: 'agent' }).decision;
    assert.equal(allowedPhysical.category, 'owner');
  }
});

test('settled flow withdraws its open decisions: the rules, the badge and the board pass', async (t) => {
  const f = fixture(t);
  // Flow-raised items have no asking conversation; synthetic ids only.
  const flowItem = (requestId) => f.store.add(request({ requestId, source: { paseoAgentId: null, sessionId: null, name: null } })).decision.id;
  const ids = Object.fromEntries(['liveVerdict', 'liveDesign', 'closedFlow', 'verifiedPkg', 'missingPkg', 'completedReq', 'withdrawnReq', 'eventReq', 'eventGoneFlow', 'answered']
    .map((key) => [key, flowItem(`flow-${key}`)]));
  const own = f.service.add(request({ requestId: 'own-1' })).decision.id;
  f.store.reserve(ids.answered, 'device-1', { optionIndex: 0, requestId: 'answer-1' });
  const verdict = (id, packageId) => ({ key: `verdict:${id}`, purpose: 'verdict', packageId, id, answer: null });
  const design = (id) => ({ key: 'design:0', purpose: 'design', packageId: null, id, answer: null });
  const pkg = (id, state, requirementId = 'req_open') => ({ id, state, requirementId });
  const flows = [
    { id: 'flw_live', state: 'awaiting_decision', projectId: 'prj_x', packages: [pkg('wp1', 'blocked')], decisions: [verdict(ids.liveVerdict, 'wp1')] },
    { id: 'flw_design', state: 'awaiting_decision', projectId: 'prj_x', packages: [pkg('wp1', 'waiting', 'req_done')], decisions: [design(ids.liveDesign)] },
    { id: 'flw_failed', state: 'failed', projectId: 'prj_x', packages: [], decisions: [design(ids.closedFlow), { ...verdict(ids.answered, 'wp9') }] },
    { id: 'flw_mixed', state: 'dispatching', projectId: 'prj_x',
      packages: [pkg('wp1', 'verified'), pkg('wp3', 'blocked', 'req_done'), pkg('wp4', 'blocked', 'req_gone')],
      decisions: [verdict(ids.verifiedPkg, 'wp1'), verdict(ids.missingPkg, 'wp2'), verdict(ids.completedReq, 'wp3'), verdict(ids.withdrawnReq, 'wp4')] },
  ];
  const events = [
    { kind: 'session.returned', decisionId: ids.eventReq, projectId: 'prj_x', requirementId: 'req_done' },
    { kind: 'session.returned', decisionId: ids.eventGoneFlow, flowId: 'flw_pruned', packageId: 'wp1' },
    // Board echoes never link an item to a flow.
    { kind: 'decision.opened', decisionId: own, flowId: 'flw_failed' },
  ];
  const requirementRows = { req_open: { status: 'in_progress' }, req_done: { status: 'completed' }, req_gone: { status: 'in_progress', withdrawnAt: '2026-11-08T00:00:00Z' } };
  const requirement = (projectId, id) => (projectId === 'prj_x' ? requirementRows[id] ?? null : null);
  const settled = (records) => settledFlowDecisions({ records, flows, events, requirement });

  assert.deepEqual(Object.fromEntries(settled(f.store.all())), {
    [ids.closedFlow]: 'flow_closed', [ids.verifiedPkg]: 'package_settled', [ids.missingPkg]: 'package_settled',
    [ids.completedReq]: 'requirement_settled', [ids.withdrawnReq]: 'requirement_settled', [ids.eventReq]: 'requirement_settled', [ids.eventGoneFlow]: 'flow_closed' });
  // A requirement the caller cannot read settles nothing.
  assert.equal(settledFlowDecisions({ records: f.store.all(), flows: flows.slice(3, 4), events: [], requirement: () => { throw new Error('unreadable'); } }).size, 2);

  assert.equal(ownerBadgeCount(f.store.all()), 10);
  const board = createDecisionService({ store: f.store, now: f.now, daemon: f.daemon,
    notify: async (e) => { f.notifications.push(e); return { delivered: true }; }, settledDecisions: settled });
  const { items } = await board.list();
  const gone = [ids.closedFlow, ids.verifiedPkg, ids.missingPkg, ids.completedReq, ids.withdrawnReq, ids.eventReq, ids.eventGoneFlow];
  for (const id of gone) {
    const r = f.store.get(id);
    assert.deepEqual([r.status, r.withdrawReason], ['withdrawn', 'flow_settled']);
    assert.ok(!items.some((item) => item.id === id));
    assert.ok(!f.notifications.some((n) => n.meta?.id === id));
  }
  assert.deepEqual(items.filter((item) => item.status === 'open').map((item) => item.id).sort(), [ids.liveVerdict, ids.liveDesign, own].sort());
  assert.equal(f.store.get(ids.answered).status, 'answered');
  assert.ok(items.some((item) => item.id === ids.answered));
  assert.equal(ownerBadgeCount(f.store.all()), 3);
  // Idempotent: a second pass finds nothing, and an unreadable flow store leaves the board as it was.
  assert.equal(settled(f.store.all()).size, 0);
  // The store only ever withdraws what is still open.
  assert.deepEqual(f.store.withdrawSettled([ids.answered, ids.closedFlow]), []);
  assert.equal(f.store.get(ids.answered).status, 'answered');
  const broken = createDecisionService({ store: f.store, now: f.now, daemon: f.daemon, notify: null, settledDecisions: () => { throw new Error('flows unreadable'); } });
  assert.equal((await broken.list()).items.filter((item) => item.status === 'open').length, 3);
});

test('list passes syncDecisions=false to syncDaemon and checks distinct askers concurrently', async (t) => {
  const f = fixture(t);
  f.service.add(request({ requestId: 'p1', title: '項目1', source: { paseoAgentId: 'agent-a' } }));
  f.service.add(request({ requestId: 'p2', title: '項目2', source: { paseoAgentId: 'agent-b' } }));
  f.service.add(request({ requestId: 'p3', title: '項目3', source: { paseoAgentId: 'agent-a' } }));
  let active = 0, maxConcurrent = 0, calls = 0;
  const syncDaemonArgs = [];
  const slowDaemon = {
    async status(agentId) {
      calls += 1;
      active += 1;
      maxConcurrent = Math.max(maxConcurrent, active);
      await new Promise((r) => setTimeout(r, 30));
      active -= 1;
      return { id: agentId, archivedAt: null };
    },
  };
  const service = createDecisionService({
    store: f.store,
    now: f.now,
    daemon: slowDaemon,
    notify: null,
    sessions: {
      async syncDaemon(opts) { syncDaemonArgs.push(opts); },
      async decision() { return null; },
    },
  });
  const { items } = await service.list();
  assert.equal(items.length, 3);
  assert.deepEqual(syncDaemonArgs, [{ syncDecisions: false }]);
  assert.equal(calls, 2, 'deduplicates askerGone by source agent');
  assert.equal(maxConcurrent, 2, 'runs distinct askerGone checks concurrently');
});

test('immediateSync and onOwnerDecision trigger push + All Staff notice for new owner decisions only', async (t) => {
  const notices = [];
  const f = fixture(t, {
    immediateSync: true,
    onOwnerDecision: async ({ decision }) => { notices.push(decision.id); },
  });
  const delegable = f.service.add(request({ requestId: 'imm-del', impact: '【任せられる】運用判断' })).decision;
  assert.equal(delegable.category, 'delegable');
  await new Promise((r) => setTimeout(r, 20));
  assert.equal(f.notifications.length, 0);
  assert.equal(notices.length, 0);

  const owner = f.service.add(request({ requestId: 'imm-own', impact: '【必ず社長：本人認証】確認' })).decision;
  await new Promise((r) => setTimeout(r, 20));
  assert.deepEqual(f.notifications.map((n) => n.meta.id), [owner.id]);
  assert.deepEqual(notices, [owner.id]);
});

test('list answers from the store within 30 s of a pass and refreshes in the background', async (t) => {
  const f = fixture(t);
  f.service.add(request({ requestId: 'swr1', title: '項目1' }));
  let passes = 0, release = null;
  const service = createDecisionService({
    store: f.store, now: f.now, daemon: null, notify: null,
    sessions: {
      async syncDaemon() { passes += 1; if (release === 'hold') await new Promise((r) => { release = r; }); },
      async decision() { return null; },
    },
  });
  await service.list();
  assert.equal(passes, 1, 'the first read waits for a pass');
  f.advance(4_000); await service.list();
  assert.equal(passes, 1, 'within 5 s no new pass starts');
  f.advance(6_000); release = 'hold';
  const started = Date.now();
  const { items } = await service.list();
  assert.ok(Date.now() - started < 50, 'a 10 s old pass does not block the read');
  assert.equal(items.length, 1);
  assert.equal(passes, 2, 'the stale read starts one background pass');
  await service.list();
  assert.equal(passes, 2, 'reads share the running pass');
  release(); await new Promise((r) => setImmediate(r));
  f.advance(31_000); release = null;
  await service.list();
  assert.equal(passes, 3, 'state older than 30 s waits for a fresh pass');
});

test('media link guard: rejects external Drive URLs, malformed deep links, folder-only and local/secret paths on owner decisions while allowing valid direct links and non-video items', (t) => {
  const f = fixture(t);
  const VALID_ID = '1yBxE8larDBpweWBT3rDbXr8lri4XjQFd';
  const VALID_FILE_URL = `hortensia://drive?account=workspace&id=${VALID_ID}&kind=file`;
  const ownerVideo = (extra = {}) => request({
    title: 'LAA PR動画の最終採用確認',
    summary: `本編動画を確認してください。\n${VALID_FILE_URL}`,
    impact: '【必ず社長：最終採用】本番PR動画の採用可否',
    requestId: `media-${Math.random()}`,
    ...extra,
  });

  // Rule A: External Google Drive / Docs URLs rejected (both video and non-video owner decisions).
  for (const bad of [
    ownerVideo({ summary: `確認してください: https://drive.google.com/file/d/${VALID_ID}/view` }),
    ownerVideo({ summary: `確認してください: http://drive.google.com/open?id=${VALID_ID}` }),
    request({ requestId: 'ext-docs', summary: `議事録: https://docs.google.com/document/d/${VALID_ID}/edit` }),
    request({
      requestId: 'ext-opt',
      options: [
        { label: '案A', detail: `参照: https://drive.google.com/file/d/${VALID_ID}/view`, recommended: true },
        { label: '案B', detail: null, recommended: false },
      ],
    }),
  ]) {
    assert.throws(
      () => f.service.add(bad, [], { author: 'agent' }),
      (e) => e instanceof BridgeError && e.status === 422 && e.code === 'decision_media_link_invalid' && e.message.includes('hortensia://drive?account=workspace&id=<id>&kind=file'),
      JSON.stringify(bad),
    );
  }

  // Rule B: Strict allowlist for hortensia://drive and laa://drive URLs.
  for (const badUrl of [
    `hortensia://drive?id=${VALID_ID}&kind=file`, // missing account
    `laa://drive?id=${VALID_ID}&kind=file`, // missing account on laa://
    `hortensia://drive?account=personal&id=${VALID_ID}&kind=file`, // unknown account
    `hortensia://drive?account=workspace&id=${VALID_ID}&kind=file&token=abc`, // unexpected query param
    `hortensia://drive?account=workspace&account=ultra&id=${VALID_ID}&kind=file`, // duplicate param
    'hortensia://drive?account=workspace&id=short&kind=file', // invalid id (<8 chars)
    'hortensia://drive?account=workspace&id=&kind=file', // empty id
    `hortensia://drive?account=workspace&id=${VALID_ID}&kind=video`, // unknown kind
    'hortensia://drive?account=workspace&path=../secret.mp4', // path traversal
    'hortensia://drive?account=workspace&path=%2e%2e/secret.mp4', // encoded traversal
    'hortensia://drive?account=workspace&kind=file', // missing both id and path
    `hortensia://drive/extra?account=workspace&id=${VALID_ID}&kind=file`, // unexpected pathname
    `hortensia://drive?account=workspace&id=${VALID_ID}&kind=file#token=abc`, // unexpected fragment
  ]) {
    assert.throws(
      () => f.service.add(ownerVideo({ summary: `リンク確認: ${badUrl}` }), [], { author: 'agent' }),
      (e) => e instanceof BridgeError && e.status === 422 && e.code === 'decision_media_link_invalid',
      badUrl,
    );
  }

  // Rule C: Video/media review requires direct hortensia://drive kind=file link and forbids folder-only / local / secret paths.
  for (const bad of [
    ownerVideo({ summary: `フォルダのみ: hortensia://drive?account=workspace&id=${VALID_ID}&kind=folder` }),
    ownerVideo({ summary: `kind省略: hortensia://drive?account=workspace&id=${VALID_ID}` }),
    ownerVideo({ summary: `laaスキームのみ: laa://drive?account=workspace&id=${VALID_ID}&kind=file` }),
    ownerVideo({ summary: '動画リンクを貼り忘れました。確認をお願いします。' }),
    ownerVideo({ summary: `ローカルパス: /Users/laa/work/video.mp4\n${VALID_FILE_URL}` }),
    ownerVideo({ summary: `外付けSSD: /Volumes/SSD/video.mp4\n${VALID_FILE_URL}` }),
    ownerVideo({ summary: `ファイルURI参照: file:///tmp/a.mp4\n${VALID_FILE_URL}` }),
    ownerVideo({ summary: `秘密参照: op://vault/item\n${VALID_FILE_URL}` }),
    ownerVideo({ summary: `相対work動画: work/launch-20261208/final.mp4\n${VALID_FILE_URL}` }),
    request({ requestId: 'ext-mp4-no-link', title: '成果物の確認', summary: 'draft_v1.mp4 を確認してください' }),
  ]) {
    assert.throws(
      () => f.service.add(bad, [], { author: 'agent' }),
      (e) => e instanceof BridgeError && e.status === 422 && e.code === 'decision_media_link_invalid',
      JSON.stringify(bad.summary),
    );
  }

  // Passes valid video review decisions (bare, Markdown link, ultra account, option detail).
  const bare = f.service.add(ownerVideo({ requestId: 'ok-bare', title: 'PR動画の最終確認（裸URL）', summary: `こちらを視聴してください: ${VALID_FILE_URL}。` }), [], { author: 'agent' }).decision;
  assert.equal(bare.category, 'owner');
  const md = f.service.add(ownerVideo({ requestId: 'ok-md', title: 'PR動画の最終確認（MD）', summary: `確認用: [PR動画 v2（pr_v2.mp4）](${VALID_FILE_URL})` }), [], { author: 'agent' }).decision;
  assert.equal(md.category, 'owner');
  const ultra = f.service.add(ownerVideo({ requestId: 'ok-ultra', title: 'ブランド動画の採用確認', summary: `保存先: hortensia://drive?account=ultra&id=${VALID_ID}&kind=file` }), [], { author: 'agent' }).decision;
  assert.equal(ultra.category, 'owner');
  const inOption = f.service.add(ownerVideo({
    requestId: 'ok-opt',
    title: 'ローンチ動画の比較採用',
    summary: '2案を比較して選んでください。',
    options: [
      { label: '案Aを採用', detail: `[案A動画](${VALID_FILE_URL})`, recommended: true },
      { label: '作り直す', detail: null, recommended: false },
    ],
  }), [], { author: 'agent' }).decision;
  assert.equal(inOption.category, 'owner');

  // Passes non-video owner decisions (text-only, normal https:// website link, non-video folder link) and delegable items.
  const textOnly = f.service.add(request({ requestId: 'ok-text', title: '課金の承認', summary: '月額プランの更新を承認してください。', impact: '【必ず社長：お金】月額$20' }), [], { author: 'agent' }).decision;
  assert.equal(textOnly.category, 'owner');
  const webLink = f.service.add(request({ requestId: 'ok-web', title: '公開ページの承認', summary: '公開先: https://laa-inc.com/pricing を確認してください。', impact: '【必ず社長：公開】' }), [], { author: 'agent' }).decision;
  assert.equal(webLink.category, 'owner');
  const nonVideoFolder = f.service.add(request({
    requestId: 'ok-folder',
    title: '見積書フォルダの確認',
    summary: `資料一式: hortensia://drive?account=workspace&id=${VALID_ID}&kind=folder`,
    impact: '【必ず社長：お金】',
  }), [], { author: 'agent' }).decision;
  assert.equal(nonVideoFolder.category, 'owner');
  const delegableVideo = f.service.add(request({
    requestId: 'ok-delegable',
    title: 'PR動画の構成案確認',
    summary: `案は https://drive.google.com/file/d/${VALID_ID}/view を参照`,
    impact: '【任せられる】設計',
  }), [], { author: 'agent' }).decision;
  assert.equal(delegableVideo.category, 'delegable');

  // CLI also enforces the 422 guard and documents the rule in help output.
  const cliBad = runCli(f.dir, [
    'add', '--title', 'PR動画の採用確認', '--summary', `確認: https://drive.google.com/file/d/${VALID_ID}/view`,
    '--option', '採用する', '--option', 'やり直す', '--impact', '【必ず社長：最終採用】', '--request-id', 'cli-bad-drive', '--json',
  ]);
  assert.notEqual(cliBad.status, 0);
  const cliErr = JSON.parse(cliBad.stdout).error;
  assert.equal(cliErr.code, 'decision_media_link_invalid');
  assert.equal(cliErr.status, 422);
  const help = runCli(f.dir, ['help']);
  assert.equal(help.status, 0);
  assert.match(help.stdout, /hortensia:\/\/drive\?account=workspace&id=<id>&kind=file/);
  assert.match(help.stdout, /decide dismiss <id\|ref>/);
});

test('add: resolves Bridge ses_... and session refs to delegate.sessionId and rejects unresolvable or bogus agent IDs', (t) => {
  const realAgent = '01a2596d-4882-81e0-9ed1-b29bcf46c94d';
  const realSes = daemonSessionID(realAgent);
  const f = fixture(t);
  const sessionStore = createSessionStore({ file: join(f.dir, 'sessions.json'), now: f.now });
  // Populate sessions.json with one real session and one session lacking delegate.sessionId.
  writeFileSync(sessionStore.file, JSON.stringify({
    schema: 1,
    sessions: [
      { id: realSes, name: '全プロジェクト｜残要件', delegate: { sessionId: realAgent }, createdAt: '2026-12-09T00:00:00Z', updatedAt: '2026-12-09T00:00:00Z' },
      { id: 'ses_deadbeef00000001', name: '壊れたセッション', delegate: {}, createdAt: '2026-12-09T00:00:00Z', updatedAt: '2026-12-09T00:00:00Z' },
    ],
  }));
  const service = createDecisionService({ store: f.store, sessionStore, now: f.now, daemon: f.daemon, notify: null });

  // Passing a Bridge session ID resolves to the real delegate.sessionId and keeps real sessionId/name.
  const fromSes = service.add(request({ requestId: 'from-ses', source: { paseoAgentId: realSes, name: null } }), [], { author: 'agent' }).decision;
  assert.equal(fromSes.source.paseoAgentId, realAgent);
  assert.equal(fromSes.source.sessionId, realSes);
  assert.equal(fromSes.source.name, '全プロジェクト｜残要件');

  // Unresolvable Bridge session IDs, sessions without delegate.sessionId, non-agent Bridge IDs,
  // whitespace, and unknown short prefixes (author: agent) are rejected cleanly.
  for (const badAgent of ['ses_0000000000000000', 'ses_deadbeef00000001', 'dec_b11e5c47e55981be', 'prj_1234', 'J1', 'S99', 'bad agent', 'deadbeef']) {
    assert.throws(
      () => service.add(request({ requestId: `bad-${badAgent}`, source: { paseoAgentId: badAgent } }), [], { author: 'agent' }),
      code('decision_invalid'),
      badAgent,
    );
  }

  // CLI resolves both `ses_...` and `S1` ref via refs.json into delegate.sessionId.
  createRefService({ file: join(f.dir, 'refs.json') }).observe('session', [{ key: realSes, title: '全プロジェクト｜残要件', createdAt: '2026-12-09T00:00:00Z', external: {} }]);
  const cliFromSes = runCli(f.dir, ['add', '--title', '対象セッション解決', '--summary', '確認します', '--option', '進める', '--option', '見送る', '--impact', '【必ず社長：本人認証】', '--agent', realSes, '--request-id', 'cli-ses', '--json']);
  assert.equal(cliFromSes.status, 0, cliFromSes.stderr);
  assert.equal(JSON.parse(cliFromSes.stdout).decision.source.paseoAgentId, realAgent);
  assert.equal(JSON.parse(cliFromSes.stdout).decision.source.sessionId, realSes);

  const cliFromRef = runCli(f.dir, ['add', '--title', '参照番号解決', '--summary', '確認します', '--option', '進める', '--option', '見送る', '--impact', '【必ず社長：本人認証】', '--agent', 'S1', '--request-id', 'cli-ref-ses', '--json']);
  assert.equal(cliFromRef.status, 0, cliFromRef.stderr);
  assert.equal(JSON.parse(cliFromRef.stdout).decision.source.paseoAgentId, realAgent);

  const cliBad = runCli(f.dir, ['add', '--title', '不正宛先拒否', '--summary', '確認します', '--option', '進める', '--option', '見送る', '--impact', '【必ず社長：本人認証】', '--agent', 'ses_0000000000000000', '--request-id', 'cli-bad-ses', '--json']);
  assert.equal(cliBad.status, 5);
  assert.equal(JSON.parse(cliBad.stdout).error.code, 'decision_invalid');
});

test('legacy ses_... targets: deliver/reconcile resolve live sessions, retire invalid or archived ones, and preserve transient outages', async (t) => {
  const liveAgent = '01a2596d-4882-81e0-9ed1-b29bcf46c94d';
  const liveSes = daemonSessionID(liveAgent);
  const archivedAgent = '01a2596d-4882-81e0-9ed1-b29bcf46c94e';
  const archivedSes = daemonSessionID(archivedAgent);
  const f = fixture(t);
  const sentTo = [];
  const daemon = {
    status: async (id) => {
      if (id === 'agent-down') throw new BridgeError(503, 'paseo_unavailable', 'engine unreachable');
      if (id === archivedAgent) return { daemonStatus: 'idle', activeTurn: false, pending: [], archivedAt: '2026-12-09T00:00:00Z', updatedAt: '2026-12-09T00:00:00Z' };
      if (id === liveAgent) return { daemonStatus: 'running', activeTurn: true, engine: 'laa-work', pending: [], archivedAt: null, updatedAt: '2026-12-09T00:00:00Z' };
      throw new BridgeError(404, 'not_found', 'Paseo agent not found');
    },
    send: async (id, msg) => { sentTo.push({ id, msg }); return { queued: true }; },
  };
  const sessionStore = {
    all: () => [
      { id: liveSes, name: 'Live', delegate: { sessionId: liveAgent } },
      { id: archivedSes, name: 'Archived', delegate: { sessionId: archivedAgent } },
    ],
  };
  const service = createDecisionService({ store: f.store, sessionStore, now: f.now, daemon, notify: null });

  // Seed legacy corrupted records directly in store (pre-fix state).
  const legacyLive = f.store.add(request({ requestId: 'leg-live', source: { paseoAgentId: liveSes, sessionId: daemonSessionID(liveSes), name: null } })).decision;
  const legacyArchived = f.store.add(request({ requestId: 'leg-arch', source: { paseoAgentId: archivedSes, sessionId: daemonSessionID(archivedSes), name: null } })).decision;
  const legacyInvalid = f.store.add(request({ requestId: 'leg-bad', source: { paseoAgentId: 'ses_ffffffffffffffff', sessionId: daemonSessionID('ses_ffffffffffffffff'), name: null } })).decision;
  const transientDown = f.store.add(request({ requestId: 'leg-down', source: { paseoAgentId: 'agent-down', sessionId: daemonSessionID('agent-down'), name: null } })).decision;

  // Fail legacyArchived, legacyInvalid, and transientDown with old paseo_unavailable error.
  for (const rec of [legacyArchived, legacyInvalid, transientDown]) {
    const res = f.store.reserve(rec.id, 'phone', { requestId: `ans-${rec.id}`, optionIndex: 0 }).decision;
    f.store.settle(rec.id, res.delivery.messageId, 'failed', 'paseo_unavailable');
  }

  // Reconcile retires legacyArchived (agent_archived via resolved delegate) and legacyInvalid (invalid_target),
  // while leaving transientDown (real daemon outage) and legacyLive intact on the board.
  const listed = (await service.list()).items;
  assert.deepEqual(listed.map((r) => r.id).sort(), [legacyLive.id, transientDown.id].sort());
  assert.equal(f.store.get(legacyArchived.id).delivery.state, 'gone');
  assert.equal(f.store.get(legacyArchived.id).delivery.error, 'agent_archived');
  assert.equal(f.store.get(legacyInvalid.id).delivery.state, 'gone');
  assert.equal(f.store.get(legacyInvalid.id).delivery.error, 'invalid_target');
  assert.equal(f.store.get(transientDown.id).delivery.state, 'failed');
  assert.equal(f.store.get(transientDown.id).delivery.error, 'paseo_unavailable');

  // Answering legacyLive delivers cleanly to the real delegate.sessionId.
  const ans = await service.answer({ id: legacyLive.id, deviceId: 'phone', body: { requestId: 'ans-live', optionIndex: 0 } });
  assert.equal(ans.decision.delivery.state, 'delivered');
  assert.equal(sentTo.length, 1);
  assert.equal(sentTo[0].id, liveAgent);
});

test('dismiss: HTTP and CLI safely retire answered failed-delivery decisions while preserving saved answers', async (t) => {
  const f = fixture(t, { start: Date.now() - 60_000 });
  const h = await startBridge({ decisions: { service: f.service }, refs: (stateDir) => createRefService({ file: join(stateDir, 'refs.json') }) });
  t.after(() => h.close());
  const reader = await h.token(['sessions:read']);
  const writer = await h.token(['sessions:read', 'sessions:write']);

  // Create an open item, a delivered item, and two failed-delivery items (one for HTTP, one for CLI).
  const open = f.service.add(request({ requestId: 'd-open' })).decision;
  const delivered = f.service.add(request({ requestId: 'd-deliv' })).decision;
  await f.service.answer({ id: delivered.id, deviceId: 'phone', body: { requestId: 'a-deliv', optionIndex: 0 } });

  const failHttp = f.service.add(request({ requestId: 'd-fail-http' })).decision;
  const resHttp = f.store.reserve(failHttp.id, 'phone', { requestId: 'a-fail-http', optionIndex: 0 }).decision;
  f.store.settle(failHttp.id, resHttp.delivery.messageId, 'failed', 'paseo_unavailable');

  const failCli = f.service.add(request({ requestId: 'd-fail-cli' })).decision;
  const resCli = f.store.reserve(failCli.id, 'phone', { requestId: 'a-fail-cli', optionIndex: 1 }).decision;
  f.store.settle(failCli.id, resCli.delivery.messageId, 'failed', 'paseo_unavailable');

  // Scope & validation checks on POST /v1/decisions/:id/dismiss.
  assert.equal((await h.request(`/v1/decisions/${failHttp.id}/dismiss`, { method: 'POST', token: reader, key: 'k0', body: { requestId: 'k0' } })).status, 403);
  assert.equal((await h.request(`/v1/decisions/${failHttp.id}/dismiss`, { method: 'POST', token: writer, key: 'k-miss', body: {} })).status, 400);
  // Cannot dismiss open or already-delivered decisions.
  assert.equal((await h.request(`/v1/decisions/${open.id}/dismiss`, { method: 'POST', token: writer, key: 'k-open', body: { requestId: 'k-open' } })).status, 409);
  assert.equal((await h.request(`/v1/decisions/${delivered.id}/dismiss`, { method: 'POST', token: writer, key: 'k-deliv', body: { requestId: 'k-deliv' } })).status, 409);

  // Dismiss via HTTP succeeds, preserves answer, removes from owner board, and replays idempotently.
  const dismissed = await h.request(`/v1/decisions/${failHttp.id}/dismiss`, { method: 'POST', token: writer, key: 'k-dismiss', body: { requestId: 'k-dismiss' } });
  assert.equal(dismissed.status, 200);
  assert.equal(dismissed.body.data.decision.status, 'answered');
  assert.equal(dismissed.body.data.decision.answer.label, '来週');
  assert.equal(dismissed.body.data.decision.delivery.state, 'gone');
  assert.equal(dismissed.body.data.decision.delivery.error, 'owner_dismissed');
  assert.equal(dismissed.body.data.replayed, false);
  assert.equal(dismissed.body.data.ownerBadgeCount, 1);

  const replay = await h.request(`/v1/decisions/${failHttp.id}/dismiss`, { method: 'POST', token: writer, key: 'k-dismiss-2', body: { requestId: 'k-dismiss' } });
  assert.equal(replay.status, 200);
  assert.equal(replay.body.data.replayed, true);
  assert.equal((await h.request(`/v1/decisions/${failHttp.id}/dismiss`, { method: 'POST', token: writer, key: 'k-conflict', body: { requestId: 'k-dismiss', reason: 'different' } })).status, 409);

  // Dismissed item is gone from GET /v1/decisions and cannot be retried.
  const boardAfterHttp = (await h.request('/v1/decisions', { token: reader })).body.data.items;
  assert.ok(!boardAfterHttp.some((i) => i.id === failHttp.id));
  assert.equal((await h.request(`/v1/decisions/${failHttp.id}/retry`, { method: 'POST', token: writer, key: 'k-retry', body: { requestId: 'k-retry' } })).status, 409);

  // Dismiss via CLI works by ref (`J1`), is idempotent, and rejects open/delivered items with exit 4.
  createRefService({ file: join(f.dir, 'refs.json') }).observe('decision', [{ key: failCli.id, title: failCli.title, createdAt: failCli.createdAt, external: {} }]);
  const cliOpen = runCli(f.dir, ['dismiss', open.id, '--reason', 'not failed', '--json']);
  assert.equal(cliOpen.status, 4);
  assert.equal(JSON.parse(cliOpen.stdout).error.code, 'decision_closed');

  const cliDismiss = runCli(f.dir, ['dismiss', 'J1', '--reason', 'resolved_invalid_target', '--json']);
  assert.equal(cliDismiss.status, 0, cliDismiss.stderr);
  const cliBody = JSON.parse(cliDismiss.stdout);
  assert.equal(cliBody.decision.id, failCli.id);
  assert.equal(cliBody.decision.delivery.state, 'gone');
  assert.equal(cliBody.decision.delivery.error, 'resolved_invalid_target');
  assert.equal(cliBody.decision.answer.label, '明日');
  assert.equal(cliBody.replayed, false);

  const cliReplay = runCli(f.dir, ['dismiss', failCli.id, '--reason', 'resolved_invalid_target', '--json']);
  assert.equal(cliReplay.status, 0, cliReplay.stderr);
  assert.equal(JSON.parse(cliReplay.stdout).replayed, true);

  const cliList = JSON.parse(runCli(f.dir, ['list', '--json']).stdout).items;
  assert.ok(!cliList.some((i) => i.id === failCli.id));
});

test('no-op prune, requeueBusy, requeueMonetFailed, and replayed add skip rewriting decisions.json', (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-decisions-noop-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const store = createDecisionStore({ dir });
  const body = {
    title: 'テスト判断',
    summary: '確認用',
    options: [{ label: 'はい', recommended: true }, { label: 'いいえ' }],
    impact: '【任せられる】影響なし',
    requestId: 'req-noop-1',
    source: { paseoAgentId: 'agent-noop-1', sessionId: 'ses_0000000000000001', name: 'Test' },
  };
  assert.equal(store.add(body).replayed, false);
  const before = statSync(store.file);

  store.prune();
  assert.deepEqual(store.requeueBusy(), []);
  assert.deepEqual(store.requeueMonetFailed(), []);
  assert.equal(store.add(body).replayed, true);

  const after = statSync(store.file);
  assert.equal(after.ino, before.ino, 'no-op maintenance calls must not atomically rewrite decisions.json');
  assert.equal(after.mtimeMs, before.mtimeMs);
});

test('delivery: engine_draining is held and preserved instead of rounded to paseo_unavailable', async (t) => {
  const f = fixture(t, { limits: { ...WAIT_LIMITS, maxHolds: 2, unavailableMs: 60_000 } });
  let draining = true;
  let sentCount = 0;
  f.daemon.send = async (id, message) => { sentCount += 1; f.sent.push({ id, ...message }); };
  f.daemon.status = async () => {
    if (draining) throw new BridgeError(503, 'engine_draining', 'Work is preparing to reload');
    return { daemonStatus: sentCount > 0 ? 'running' : 'idle', activeTurn: sentCount > 0, pending: [], updatedAt: new Date(f.now() + 1000).toISOString() };
  };
  const r = f.service.add(request({ requestId: 'drain-ok' })).decision;
  const held = await f.service.answer({ id: r.id, deviceId: 'phone', body: { requestId: 'a-drain-ok', optionIndex: 0 } });
  assert.equal(held.decision.delivery.state, 'pending');
  assert.equal(held.decision.delivery.waiting, true);
  assert.equal(held.decision.delivery.error, null);
  assert.equal(f.notifications.filter((e) => e.kind === 'decision.failed').length, 0);

  // When the drain ends, deliverWaiting delivers cleanly.
  draining = false;
  f.advance(WAIT_LIMITS.fastMs);
  await f.service.deliverWaiting();
  assert.equal(f.store.get(r.id).delivery.state, 'delivered');
  assert.equal(f.sent.length, 1);

  // Persistent engine_draining exhausts with code `engine_draining`, not `paseo_unavailable`.
  draining = true;
  const r2 = f.service.add(request({ requestId: 'drain-persist' })).decision;
  await f.service.answer({ id: r2.id, deviceId: 'phone', body: { requestId: 'a-drain-persist', optionIndex: 0 } });
  f.advance(WAIT_LIMITS.fastMs);
  await f.service.deliverWaiting();
  f.advance(60_000);
  await f.service.deliverWaiting();
  const failed = f.store.get(r2.id);
  assert.equal(failed.delivery.state, 'failed');
  assert.equal(failed.delivery.error, 'engine_draining');
});

test('legacy ses_* decisions are not withdrawn or retired on transient sessionStore read errors, and CLI prints delivery.error', async (t) => {
  let failRead = false;
  const sessionStore = {
    all: () => {
      if (failRead) throw new Error('transient_sqlite_busy');
      return [{ id: 'ses_aaaaaaaaaaaaaaaa', delegate: { sessionId: 'agent-legacy-1' }, name: 'Legacy' }];
    },
  };
  const f = fixture(t, { start: Date.now(), sessionStore });
  const openLegacy = f.store.add({
    ...request({ requestId: 'legacy-open' }),
    source: { paseoAgentId: 'ses_aaaaaaaaaaaaaaaa', sessionId: 'ses_aaaaaaaaaaaaaaaa', name: 'Legacy' },
  }).decision;
  const failedLegacy = f.store.add({
    ...request({ requestId: 'legacy-failed' }),
    source: { paseoAgentId: 'ses_aaaaaaaaaaaaaaaa', sessionId: 'ses_aaaaaaaaaaaaaaaa', name: 'Legacy' },
  }).decision;
  const reserved = f.store.reserve(failedLegacy.id, 'phone', { requestId: 'a-legacy-failed', optionIndex: 0 }).decision;
  f.store.settle(failedLegacy.id, reserved.delivery.messageId, 'failed', 'paseo_unavailable');

  failRead = true;
  await f.service.list();
  assert.equal(f.store.get(openLegacy.id).status, 'open');
  assert.equal(f.store.get(failedLegacy.id).delivery.state, 'failed');
  assert.equal(f.store.get(failedLegacy.id).delivery.error, 'paseo_unavailable');

  // Answering during a transient store error fails transiently instead of retiring as invalid_target.
  const ans = await f.service.answer({ id: openLegacy.id, deviceId: 'phone', body: { requestId: 'a-legacy-open', optionIndex: 0 } });
  assert.equal(ans.decision.delivery.state, 'failed');
  assert.equal(ans.decision.delivery.error, 'paseo_unavailable');

  // Non-JSON CLI `status` prints delivery.error alongside delivery.state.
  const shown = runCli(f.dir, ['status', failedLegacy.id]);
  assert.equal(shown.status, 0, shown.stderr);
  assert.match(shown.stdout, /配達:\s*failed（paseo_unavailable）/);

  // Once sessionStore recovers, legacy target resolves cleanly.
  failRead = false;
  const retried = await f.service.answer({ id: failedLegacy.id, deviceId: 'phone', body: { requestId: 'retry-legacy-failed' }, retry: true });
  assert.equal(retried.decision.delivery.state, 'delivered');
});

test('isBridgeSessionId rejects short/non-hex ses_* IDs even when sessionStore is null', async (t) => {
  const f = fixture(t, { sessionStore: null });
  for (const bad of ['ses_123', 'ses_nothex', 'ses_foo_bar']) {
    assert.throws(
      () => f.service.add(request({ requestId: `add-${bad}`, source: { paseoAgentId: bad, name: 'Bad' } })),
      code('decision_invalid'),
    );
    const stored = f.store.add({
      ...request({ requestId: `legacy-${bad}` }),
      source: { paseoAgentId: bad, sessionId: bad, name: 'Legacy Bad' },
    }).decision;
    const ans = await f.service.answer({ id: stored.id, deviceId: 'phone', body: { requestId: `ans-${bad}`, optionIndex: 0 } });
    assert.equal(ans.decision.delivery.state, 'gone');
    assert.equal(ans.decision.delivery.error, 'invalid_target');
  }
  assert.equal(f.sent.length, 0);
});

test('sync does not prematurely fail an in-flight deliver past 60s, while still failing orphaned pending records', async (t) => {
  const f = fixture(t);
  let release;
  f.daemon.send = async (id, message) => {
    await new Promise((resolve) => { release = resolve; });
    f.sent.push({ id, ...message });
  };
  const r = f.service.add(request({ requestId: 'inflight-slow' })).decision;
  const pendingAnswer = f.service.answer({ id: r.id, deviceId: 'phone', body: { requestId: 'a-slow', optionIndex: 0 } });
  await new Promise((resolve) => setImmediate(resolve));

  f.advance(120_000);
  await f.service.sync();
  assert.equal(f.store.get(r.id).delivery.state, 'pending');

  // Orphaned pending (no active deliver call) is still failed after 60s.
  const orphan = f.service.add(request({ requestId: 'orphan-pending' })).decision;
  f.store.reserve(orphan.id, 'phone', { requestId: 'a-orphan', optionIndex: 0 });
  f.advance(61_000);
  await f.service.sync();
  assert.equal(f.store.get(orphan.id).delivery.state, 'failed');
  assert.equal(f.store.get(orphan.id).delivery.error, 'delivery_unconfirmed');

  // Completing the slow in-flight send still settles as delivered.
  f.daemon.status = async () => ({ daemonStatus: 'running', activeTurn: true, pending: [], updatedAt: new Date(f.now() + 1000).toISOString() });
  release();
  const done = await pendingAnswer;
  assert.equal(done.decision.delivery.state, 'delivered');
});

test('delivery preserves known codes, guards null status, logs redacted unknown errors, exhausts TypeError, and settles GONE atomically', async (t) => {
  const logs = [];
  const f = fixture(t, { log: (entry) => logs.push(entry) });

  // 1) Null after-send status maps cleanly to delivery_unconfirmed (not TypeError).
  let sentOnce = false;
  f.daemon.status = async () => (sentOnce ? null : { daemonStatus: 'idle', activeTurn: false, pending: [], updatedAt: new Date(f.now() - 1000).toISOString() });
  f.daemon.send = async () => { sentOnce = true; };
  const nullStatus = f.service.add(request({ requestId: 'null-after' })).decision;
  const rNull = await f.service.answer({ id: nullStatus.id, deviceId: 'phone', body: { requestId: 'a-null', optionIndex: 0 } });
  assert.equal(rNull.decision.delivery.state, 'failed');
  assert.equal(rNull.decision.delivery.error, 'delivery_unconfirmed');

  // 2) Known daemon/delegation error codes are preserved rather than collapsed.
  for (const errCode of ['session_stopped', 'delegation_failed', 'delegation_unavailable', 'delegation_busy']) {
    sentOnce = false;
    f.daemon.status = async () => { throw new BridgeError(503, errCode, `detail-${errCode}`); };
    const item = f.service.add(request({ requestId: `code-${errCode}` })).decision;
    const ans = await f.service.answer({ id: item.id, deviceId: 'phone', body: { requestId: `a-${errCode}`, optionIndex: 0 } });
    assert.equal(ans.decision.delivery.state, 'failed');
    assert.equal(ans.decision.delivery.error, errCode);
  }

  // 3) Unknown error emits redacted diagnostic without leaking message; TypeError sets exhausted=true.
  f.daemon.status = async () => { throw new TypeError('super-secret-path'); };
  const typeErrItem = f.service.add(request({ requestId: 'type-err', impact: '【任せられる】検証' })).decision;
  const typeErrAns = await f.service.answerAsMonet({ id: typeErrItem.id, body: { optionIndex: 0 }, reason: '型エラー' });
  assert.equal(typeErrAns.decision.delivery.state, 'failed');
  assert.equal(typeErrAns.decision.delivery.error, 'paseo_unavailable');
  assert.equal(typeErrAns.decision.delivery.exhausted, true);
  assert.ok(logs.some((e) => e.event === 'decision_delivery_unknown_error' && e.name === 'TypeError'));
  assert.ok(!JSON.stringify(logs).includes('super-secret-path'));

  // 4) GONE delivery settles directly to `gone` atomically via store.settle(..., { retire: true }).
  const origRetire = f.store.retire;
  let retireCalls = 0;
  f.store.retire = (...args) => { retireCalls += 1; return origRetire(...args); };
  f.daemon.status = async () => ({ archivedAt: '2026-12-20T00:00:00Z' });
  const goneItem = f.service.add(request({ requestId: 'atomic-gone' })).decision;
  const goneAns = await f.service.answer({ id: goneItem.id, deviceId: 'phone', body: { requestId: 'a-gone', optionIndex: 0 } });
  assert.equal(goneAns.decision.delivery.state, 'gone');
  assert.equal(goneAns.decision.delivery.error, 'agent_archived');
  assert.equal(retireCalls, 0);
});
