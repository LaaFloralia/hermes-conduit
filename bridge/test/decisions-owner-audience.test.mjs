import assert from 'node:assert/strict';
import test from 'node:test';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';
import {
  createDecisionStore,
  decisionCategory,
  loadDecisionPolicy,
  monetReviewHighRiskKind,
  ownerOnlyKind,
} from '../src/decisions/store.mjs';
import { createDecisionService, mayDeliverDecisionNotice, WAIT_LIMITS } from '../src/decisions/service.mjs';
import { createDecisionBadgePublisher, ownerBadgeCount } from '../src/decisions/badge.mjs';
import { classifyAudience } from '../src/notify/audience.mjs';
import { createRefService } from '../src/refs/service.mjs';
import { BridgeError } from '../src/errors.mjs';
import { startBridge } from './helpers.mjs';

const cli = fileURLToPath(new URL('../bin/laa-bridge', import.meta.url));

const request = (extra = {}) => ({
  title: '確認事項',
  summary: '対応方針を選んでください。',
  options: [
    { label: '案A', detail: '推奨手順', recommended: true },
    { label: '案B', detail: '別案', recommended: false },
  ],
  impact: '【必ず社長：本人認証】',
  requestId: 'req-1',
  source: { paseoAgentId: 'agent-1', name: 'テスト会話' },
  ...extra,
  ...(extra.title === undefined && extra.requestId && extra.requestId !== 'req-1'
    ? { title: `確認事項 ${extra.requestId}`.slice(0, 60) }
    : {}),
});

function fixture(t, options = {}) {
  const { start = Date.parse('2026-12-07T00:00:00Z'), ...serviceOptions } = options;
  const dir = mkdtempSync(join(tmpdir(), 'laa-dec-owner-aud-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  let time = start;
  const now = () => time;
  const store = createDecisionStore({ dir, now });
  const notifications = [];
  const sent = [];
  let afterSend = false;
  const daemon = {
    status: async () => ({
      daemonStatus: afterSend ? 'running' : 'idle',
      activeTurn: afterSend,
      pending: [],
      updatedAt: new Date(time - 1000).toISOString(),
    }),
    send: async (id, message) => {
      sent.push({ id, ...message });
      afterSend = true;
    },
  };
  const service = createDecisionService({
    store,
    now,
    daemon,
    notify: async (e) => { notifications.push(e); return { delivered: true }; },
    ...serviceOptions,
  });
  return { dir, store, service, notifications, sent, daemon, now, advance: (ms) => { time += ms; } };
}

function runCli(dir, args) {
  return spawnSync(cli, ['decide', ...args], {
    env: { ...process.env, PASEO_AGENT_ID: '', LAA_BRIDGE_STATE_DIR: dir },
    encoding: 'utf8',
  });
}

test('C1 classification table: owner, guard, unknown, delegable, scope, mixed kinds, and policy fallback', (t) => {
  // Delegable: 【任せられる】, delegableKinds, and scope alone.
  assert.deepEqual(decisionCategory('【任せられる】x'), { category: 'delegable', ownerKind: null });
  assert.deepEqual(decisionCategory('【必ず社長：デザイン】配色'), { category: 'delegable', ownerKind: 'デザイン' });
  assert.deepEqual(decisionCategory('【必ず社長：範囲拡大】別タスク追加'), { category: 'delegable', ownerKind: '範囲拡大', highRisk: true });

  // Owner: ownerOnlyKinds, guard kinds (money, publish, deletion, legal), and unknown kinds.
  assert.deepEqual(decisionCategory('【必ず社長：本人認証】パスキー'), { category: 'owner', ownerKind: '本人認証' });
  for (const kind of ['課金・認証', '課金', '契約', '公開', '削除', '申告']) {
    assert.deepEqual(decisionCategory(`【必ず社長：${kind}】詳細`), { category: 'owner', ownerKind: kind, highRisk: true }, kind);
  }
  assert.deepEqual(decisionCategory('【必ず社長：未知の種別】確認'), { category: 'owner', ownerKind: '未知の種別' });

  // Mixed kinds: owner wins; highRisk preserved on guard/scope matches.
  assert.deepEqual(decisionCategory('【必ず社長：デザイン・課金】'), { category: 'owner', ownerKind: 'デザイン・課金', highRisk: true });
  assert.deepEqual(decisionCategory('【必ず社長：デザイン・本人認証】'), { category: 'owner', ownerKind: 'デザイン・本人認証' });
  assert.deepEqual(decisionCategory('【必ず社長：範囲拡大・公開】'), { category: 'owner', ownerKind: '範囲拡大・公開', highRisk: true });
  assert.deepEqual(decisionCategory('【必ず社長：範囲拡大・本人認証】'), { category: 'owner', ownerKind: '範囲拡大・本人認証', highRisk: true });

  // Exported helpers stay intact for pipeline.mjs and audience.mjs.
  assert.equal(ownerOnlyKind('本人認証'), true);
  assert.equal(monetReviewHighRiskKind('課金'), true);
  assert.equal(monetReviewHighRiskKind('範囲拡大'), true);
  assert.equal(monetReviewHighRiskKind('デザイン'), false);

  // Policy key ownerBoardGuardKinds honored when valid, falls back to default when absent or invalid.
  const dir = mkdtempSync(join(tmpdir(), 'laa-policy-test-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const basePolicy = JSON.parse(readFileSync('/Users/laa/hq/harness/decision-policy.json', 'utf8'));

  const customPath = join(dir, 'custom.json');
  writeFileSync(customPath, JSON.stringify({ ...basePolicy, ownerBoardGuardKinds: ['money', 'publish', 'deletion', 'legal', 'scope'] }));
  const customPolicy = loadDecisionPolicy(customPath);
  assert.deepEqual(decisionCategory('【必ず社長：範囲拡大】', customPolicy), { category: 'owner', ownerKind: '範囲拡大', highRisk: true });

  const invalidGuardPath = join(dir, 'invalid-guard.json');
  writeFileSync(invalidGuardPath, JSON.stringify({ ...basePolicy, ownerBoardGuardKinds: [] }));
  const invalidGuardPolicy = loadDecisionPolicy(invalidGuardPath);
  assert.equal(decisionCategory('【必ず社長：課金】', invalidGuardPolicy).category, 'owner');
  assert.equal(decisionCategory('【必ず社長：範囲拡大】', invalidGuardPolicy).category, 'delegable');

  // Unreadable policy: fail closed — every 【必ず社長：…】 becomes owner.
  const fallbackPolicy = loadDecisionPolicy(join(dir, 'missing-policy.json'));
  for (const kind of ['デザイン', '範囲拡大', '課金・認証', '未知']) {
    assert.deepEqual(decisionCategory(`【必ず社長：${kind}】`, fallbackPolicy), { category: 'owner', ownerKind: kind }, kind);
  }
  assert.deepEqual(decisionCategory('【任せられる】x', fallbackPolicy), { category: 'delegable', ownerKind: null });
});

test('C2 escalation: tighten-only, idempotent, persists, refuses Monet, notifies once, counts badge, CLI by id/ref', async (t) => {
  const f = fixture(t);
  const item = f.service.add(request({ requestId: 'del-1', impact: '【任せられる】通常の判断' })).decision;
  assert.equal(item.category, 'delegable');
  assert.equal(ownerBadgeCount(f.store.all()), 0);
  await f.service.sync();
  assert.equal(f.notifications.length, 0);

  // Invalid inputs rejected.
  assert.throws(() => f.store.escalate(item.id, { kind: '', reason: '一行理由' }), { code: 'decision_invalid' });
  assert.throws(() => f.store.escalate(item.id, { kind: '課金', reason: '一行目\n二行目' }), { code: 'decision_invalid' });

  // Escalate via store.
  const first = f.store.escalate(item.id, { kind: '課金・認証', reason: '内容に決済確定が含まれるため社長確認が必要' });
  assert.equal(first.replayed, false);
  assert.equal(first.decision.category, 'owner');
  assert.equal(first.decision.ownerKind, '課金・認証');
  assert.equal(first.decision.highRisk, true);
  assert.deepEqual(first.decision.escalation, {
    kind: '課金・認証',
    reason: '内容に決済確定が含まれるため社長確認が必要',
    at: new Date(f.now()).toISOString(),
    by: 'monet',
  });

  // Idempotent on repeated calls and never removed.
  f.advance(60_000);
  const second = f.store.escalate(item.id, { kind: '別種別', reason: '別理由' });
  assert.equal(second.replayed, true);
  assert.deepEqual(second.decision.escalation, first.decision.escalation);

  // Reload from disk validates escalated record and keeps owner category.
  const reloaded = createDecisionStore({ dir: f.dir, now: f.now }).get(item.id);
  assert.equal(reloaded.category, 'owner');
  assert.equal(reloaded.ownerKind, '課金・認証');
  assert.deepEqual(reloaded.escalation, first.decision.escalation);

  // Monet proxy answer is refused.
  await assert.rejects(
    f.service.answerAsMonet({ id: item.id, body: { optionIndex: 0 }, reason: '代理回答' }),
    { code: 'decision_owner_only', status: 409 },
  );

  // Normal sync sends decision.new once, and badge counts it.
  assert.equal(ownerBadgeCount(f.store.all()), 1);
  await f.service.sync();
  await f.service.sync();
  assert.equal(f.notifications.filter((n) => n.kind === 'decision.new' && n.meta.id === item.id).length, 1);

  // Owner can still answer, and escalation remains persisted after answering (never removed).
  const answered = await f.service.answer({ id: item.id, deviceId: 'phone', body: { requestId: 'ans-1', optionIndex: 0 } });
  assert.equal(answered.decision.status, 'answered');
  assert.deepEqual(f.store.get(item.id).escalation, first.decision.escalation);
  assert.throws(() => f.store.escalate(item.id, { kind: '課金', reason: '再格上げ' }), { code: 'decision_closed' });

  // CLI decide escalate works with J ref and --json.
  const cliItem = f.service.add(request({ requestId: 'del-cli', impact: '【任せられる】確認' })).decision;
  createRefService({ file: join(f.dir, 'refs.json') }).observe('decision', [
    { key: cliItem.id, title: cliItem.title, createdAt: cliItem.createdAt, external: {} },
  ]);
  const escalated = runCli(f.dir, ['escalate', 'J1', '--kind', '公開', '--reason', '社外公開を伴うため社長へ格上げ', '--json']);
  assert.equal(escalated.status, 0, escalated.stderr);
  const parsed = JSON.parse(escalated.stdout);
  assert.equal(parsed.ok, true);
  assert.equal(parsed.replayed, false);
  assert.equal(parsed.decision.id, cliItem.id);
  assert.equal(parsed.decision.category, 'owner');
  assert.equal(parsed.decision.ownerKind, '公開');
  assert.equal(parsed.decision.escalation.by, 'monet');

  const replayedCli = runCli(f.dir, ['escalate', cliItem.id, '--kind', '公開', '--reason', '社外公開を伴うため社長へ格上げ', '--json']);
  assert.equal(replayedCli.status, 0, replayedCli.stderr);
  assert.equal(JSON.parse(replayedCli.stdout).replayed, true);
});

test('C3 origin: accepted in-process on store.add only; ignored/rejected from service.add and CLI', (t) => {
  const f = fixture(t);

  // Valid in-process origins for all three purposes.
  const design = f.store.add(
    request({ requestId: 'orig-design', impact: '【任せられる】設計確認' }),
    [],
    { origin: { kind: 'flow', purpose: 'design', flowId: 'flw_0123456789ab', packageId: null } },
  ).decision;
  assert.deepEqual(design.origin, { kind: 'flow', purpose: 'design', flowId: 'flw_0123456789ab', packageId: null });

  const verdict = f.store.add(
    request({ requestId: 'orig-verdict', impact: '【任せられる】検証確認' }),
    [],
    { origin: { kind: 'flow', purpose: 'verdict', flowId: 'flw_0123456789ab', packageId: 'wp1' } },
  ).decision;
  assert.deepEqual(verdict.origin, { kind: 'flow', purpose: 'verdict', flowId: 'flw_0123456789ab', packageId: 'wp1' });

  const unverified = f.store.add(
    request({ requestId: 'orig-unverified', impact: '【任せられる】未検証確認' }),
    [],
    { origin: { kind: 'flow', purpose: 'unverified', flowId: 'flw_0123456789ab', packageId: 'wp2' } },
  ).decision;
  assert.deepEqual(unverified.origin, { kind: 'flow', purpose: 'unverified', flowId: 'flw_0123456789ab', packageId: 'wp2' });

  // Standalone unverified/verdict session events may carry null flowId/packageId (pipeline.mjs).
  const standalone = f.store.add(
    request({ requestId: 'orig-null-flow', impact: '【任せられる】単独確認' }),
    [],
    { origin: { kind: 'flow', purpose: 'unverified', flowId: null, packageId: null } },
  ).decision;
  assert.deepEqual(standalone.origin, { kind: 'flow', purpose: 'unverified', flowId: null, packageId: null });

  // Reload validates origin.
  assert.deepEqual(createDecisionStore({ dir: f.dir, now: f.now }).get(verdict.id).origin, verdict.origin);
  assert.deepEqual(createDecisionStore({ dir: f.dir, now: f.now }).get(standalone.id).origin, standalone.origin);

  // Invalid origins rejected.
  for (const bad of [
    { kind: 'other', purpose: 'design', flowId: 'flw_1', packageId: null },
    { kind: 'flow', purpose: 'invalid', flowId: 'flw_1', packageId: null },
    { kind: 'flow', purpose: 'design', flowId: '', packageId: null },
    { kind: 'flow', purpose: 'design', flowId: 'flw_1', packageId: null, extra: true },
  ]) {
    assert.throws(
      () => f.store.add(request({ requestId: `bad-${Math.random()}`, impact: '【任せられる】x' }), [], { origin: bad }),
      { code: 'decision_invalid' },
    );
  }

  // Body.origin on store.add is ignored.
  const bodyOrigin = f.store.add(request({
    requestId: 'body-origin',
    impact: '【任せられる】x',
    origin: { kind: 'flow', purpose: 'design', flowId: 'flw_spoof', packageId: null },
  })).decision;
  assert.equal(bodyOrigin.origin, undefined);

  // service.add never persists origin from body or options.
  const svcOrigin = f.service.add(
    request({
      requestId: 'svc-origin',
      impact: '【任せられる】x',
      origin: { kind: 'flow', purpose: 'design', flowId: 'flw_spoof', packageId: null },
    }),
    [],
    { author: 'agent', origin: { kind: 'flow', purpose: 'design', flowId: 'flw_spoof2', packageId: null } },
  ).decision;
  assert.equal(svcOrigin.origin, undefined);
  assert.equal(f.store.get(svcOrigin.id).origin, undefined);

  // CLI rejects --origin flag.
  const cliOrigin = runCli(f.dir, [
    'add', '--title', '確認', '--summary', '内容', '--option', 'A', '--option', 'B',
    '--impact', '【任せられる】x', '--request-id', 'cli-orig', '--origin', 'flow', '--json',
  ]);
  assert.equal(cliOrigin.status, 2);
});

test('C4 audience filtering, HTTP default/all/400, ETag per audience, monetQueue, and CLI --audience', async (t) => {
  const sessionStore = {
    all: () => [
      { id: 'ses_1111111111111111', name: 'Native ticket', phase: 'awaiting_decision', pending: { kinds: ['question'] }, createdAt: '2026-12-07T00:00:00Z' },
    ],
  };
  const sessions = {
    syncDaemon: async () => {},
    decision: async () => ({ requests: [{ questions: [{ question: 'ネイティブ質問' }] }] }),
  };
  // Real CLI uses live wall clock (24h settled visibility window); anchor fixture near now.
  const f = fixture(t, { sessionStore, sessions, start: Date.now() - 120_000 });

  const ownerOpen = f.service.add(request({ requestId: 'owner-open', impact: '【必ず社長：課金・認証】' })).decision;
  const monetOpenOld = f.service.add(request({ requestId: 'monet-open-1', impact: '【任せられる】古い件' })).decision;
  f.advance(60_000);
  const monetOpenNew = f.service.add(request({ requestId: 'monet-open-2', impact: '【必ず社長：範囲拡大】新しい件' })).decision;

  // Monet settled delivered answer (within 24h) -> visible in owner view (回答済み) & overturnable.
  const monetSettled = f.service.add(request({ requestId: 'monet-settled', impact: '【任せられる】解決済' })).decision;
  await f.service.answerAsMonet({ id: monetSettled.id, body: { optionIndex: 0 }, reason: '基準通りで決定' });

  // Monet settled stored answer (no paseoAgentId, within 24h) -> visible in owner view.
  const monetStored = f.service.add(request({ requestId: 'monet-stored', impact: '【任せられる】保存済', source: {} })).decision;
  await f.service.answerAsMonet({ id: monetStored.id, body: { optionIndex: 1 }, reason: 'フロー案件を回答' });

  // Monet failed delivery -> hidden from owner view, counted in monetQueue.failedDeliveries.
  const monetFailed = f.service.add(request({ requestId: 'monet-failed', impact: '【任せられる】失敗件' })).decision;
  const origSend = f.daemon.send;
  f.daemon.send = async () => { throw new BridgeError(503, 'paseo_unavailable', 'down'); };
  await f.service.answerAsMonet({ id: monetFailed.id, body: { optionIndex: 0 }, reason: '試行' });
  assert.equal(f.store.get(monetFailed.id).delivery.state, 'failed');

  // Monet waiting delivery -> hidden from owner view.
  const monetWaiting = f.service.add(request({ requestId: 'monet-waiting', impact: '【任せられる】待機件' })).decision;
  f.daemon.send = async () => { throw new BridgeError(409, 'session_busy', 'busy'); };
  await f.service.answerAsMonet({ id: monetWaiting.id, body: { optionIndex: 0 }, reason: '待機' });
  assert.equal(f.store.get(monetWaiting.id).delivery.waiting, true);
  f.daemon.send = origSend;

  // Service list({ audience: 'owner' }) vs list({ audience: 'all' }).
  const ownerList = await f.service.list({ audience: 'owner' });
  assert.equal(ownerList.audience, 'owner');
  assert.deepEqual(ownerList.monetQueue, {
    open: 2,
    oldestOpenAt: monetOpenOld.createdAt,
    failedDeliveries: 1,
  });
  const ownerIds = ownerList.items.map((i) => i.id ?? i.sessionId).sort();
  assert.deepEqual(ownerIds, [ownerOpen.id, monetSettled.id, monetStored.id].sort());
  assert.equal(ownerList.items.find((i) => i.id === ownerOpen.id).audience, 'owner');
  assert.equal(ownerList.items.find((i) => i.id === monetSettled.id).audience, 'monet');
  assert.equal(ownerList.items.find((i) => i.id === monetSettled.id).answer.reason, '基準通りで決定');

  const allList = await f.service.list({ audience: 'all' });
  assert.equal(allList.audience, 'all');
  assert.deepEqual(allList.monetQueue, ownerList.monetQueue);
  assert.ok(allList.items.some((i) => i.id === monetOpenOld.id && i.audience === 'monet'));
  assert.ok(allList.items.some((i) => i.id === monetOpenNew.id && i.audience === 'monet'));
  assert.ok(allList.items.some((i) => i.id === monetFailed.id && i.audience === 'monet'));
  assert.ok(allList.items.some((i) => i.id === monetWaiting.id && i.audience === 'monet'));
  assert.ok(allList.items.some((i) => i.kind === 'session' && i.sessionId === 'ses_1111111111111111' && i.audience === 'monet'));

  // HTTP route: default owner, ?audience=all, ?audience=invalid -> 400, ETag differs by audience.
  const h = await startBridge({ decisions: { service: f.service } });
  t.after(() => h.close());
  const token = await h.token(['sessions:read', 'sessions:write']);

  const resDefault = await h.request('/v1/decisions', { token });
  assert.equal(resDefault.status, 200);
  assert.equal(resDefault.body.data.audience, 'owner');
  assert.deepEqual(resDefault.body.data.items.map((i) => i.id).sort(), [ownerOpen.id, monetSettled.id, monetStored.id].sort());
  assert.deepEqual(resDefault.body.data.monetQueue, ownerList.monetQueue);
  const etagOwner = resDefault.headers.get('etag');
  assert.ok(etagOwner);

  // Advance clock slightly: unchanged board returns 304 (fetchedAt excluded from ETag).
  f.advance(2000);
  const res304 = await h.request('/v1/decisions', { token, headers: { 'if-none-match': etagOwner } });
  assert.equal(res304.status, 304);

  const resAll = await h.request('/v1/decisions?audience=all', { token });
  assert.equal(resAll.status, 200);
  assert.equal(resAll.body.data.audience, 'all');
  const etagAll = resAll.headers.get('etag');
  assert.ok(etagAll);
  assert.notEqual(etagAll, etagOwner);

  // Sending owner's ETag to ?audience=all does not return 304.
  const resAllWithOwnerTag = await h.request('/v1/decisions?audience=all', { token, headers: { 'if-none-match': etagOwner } });
  assert.equal(resAllWithOwnerTag.status, 200);

  // Invalid audience query params -> 400.
  for (const badQuery of ['?audience=monet', '?audience=', '?audience=owner&audience=all']) {
    const badRes = await h.request(`/v1/decisions${badQuery}`, { token });
    assert.equal(badRes.status, 400, badQuery);
    assert.equal(badRes.body.error.code, 'decision_invalid');
  }

  // Empty board still produces distinct ETags for owner vs all.
  const emptyFixture = fixture(t);
  const emptyBridge = await startBridge({ decisions: { service: emptyFixture.service } });
  t.after(() => emptyBridge.close());
  const emptyToken = await emptyBridge.token(['sessions:read']);
  const emptyOwnerTag = (await emptyBridge.request('/v1/decisions', { token: emptyToken })).headers.get('etag');
  const emptyAllTag = (await emptyBridge.request('/v1/decisions?audience=all', { token: emptyToken })).headers.get('etag');
  assert.notEqual(emptyOwnerTag, emptyAllTag);

  // Owner can still overturn a Monet settled answer visible in owner view.
  const overturn = await h.request(`/v1/decisions/${monetSettled.id}/answer`, {
    method: 'POST',
    token,
    key: 'overturn-1',
    body: { requestId: 'overturn-1', optionIndex: 1 },
  });
  assert.equal(overturn.status, 200);
  assert.equal(overturn.body.data.decision.overturned, true);

  // CLI decide list defaults to all and supports --audience owner|all.
  const cliDefault = JSON.parse(runCli(f.dir, ['list', '--json']).stdout);
  assert.equal(cliDefault.audience, 'all');
  assert.ok(cliDefault.items.some((i) => i.id === monetOpenOld.id));

  const cliOwner = JSON.parse(runCli(f.dir, ['list', '--audience', 'owner', '--json']).stdout);
  assert.equal(cliOwner.audience, 'owner');
  assert.ok(!cliOwner.items.some((i) => i.id === monetOpenOld.id));
  assert.ok(!cliOwner.items.some((i) => i.id === monetFailed.id));
  assert.ok(!cliOwner.items.some((i) => i.id === monetWaiting.id));
  assert.ok(cliOwner.items.some((i) => i.id === ownerOpen.id));
  assert.ok(cliOwner.items.some((i) => i.id === monetStored.id));

  assert.equal(runCli(f.dir, ['list', '--audience', 'bogus', '--json']).status, 2);
});

test('C5 failed Monet delivery is requeued through waiting path, bounded by WAIT_LIMITS, then counted as failed', async (t) => {
  // 1) Transient failure recovers via deliverWaiting.
  const f = fixture(t);
  let failSend = true;
  let sentCount = 0;
  f.daemon.send = async (id, message) => {
    if (failSend) throw new BridgeError(503, 'paseo_unavailable', 'down');
    sentCount += 1;
    f.sent.push({ id, ...message });
  };
  f.daemon.status = async () => ({
    daemonStatus: sentCount > 0 ? 'running' : 'idle',
    activeTurn: sentCount > 0,
    pending: [],
    updatedAt: new Date(f.now() - 1000).toISOString(),
  });
  const item = f.service.add(request({ requestId: 'retry-ok', impact: '【任せられる】一時障害' })).decision;
  await f.service.answerAsMonet({ id: item.id, body: { optionIndex: 0 }, reason: '自動再送テスト' });
  assert.equal(f.store.get(item.id).delivery.state, 'failed');
  assert.equal(f.service.stats().monetDeliveryFailed, 1);

  failSend = false;
  await f.service.deliverWaiting();
  assert.equal(f.store.get(item.id).delivery.state, 'delivered');
  assert.equal(f.store.get(item.id).delivery.attempts, 2);
  assert.equal(f.service.stats().monetDeliveryFailed, 0);

  // 2) Persistent send failure stops at maxHolds and remains failed & counted.
  const g = fixture(t, { limits: { ...WAIT_LIMITS, maxHolds: 3 } });
  let sendAttempts = 0;
  g.daemon.send = async () => { sendAttempts += 1; throw new BridgeError(503, 'paseo_unavailable', 'still down'); };
  const bounded = g.service.add(request({ requestId: 'retry-cap', impact: '【任せられる】継続障害' })).decision;
  await g.service.answerAsMonet({ id: bounded.id, body: { optionIndex: 0 }, reason: '上限確認' });
  assert.equal(sendAttempts, 1);
  for (let i = 0; i < 6; i += 1) {
    g.advance(15_000);
    await g.service.deliverWaiting();
  }
  assert.equal(sendAttempts, 3);
  assert.equal(g.store.get(bounded.id).delivery.state, 'failed');
  assert.equal(g.service.stats().monetDeliveryFailed, 1);
  assert.equal((await g.service.list({ audience: 'owner' })).monetQueue.failedDeliveries, 1);

  // 3) Unavailable daemon for >= unavailableMs exhausts wait and does not loop.
  const u = fixture(t);
  u.daemon.status = async () => { throw new BridgeError(503, 'paseo_unavailable', 'stopped'); };
  const down = u.service.add(request({ requestId: 'retry-down', impact: '【任せられる】停止' })).decision;
  await u.service.answerAsMonet({ id: down.id, body: { optionIndex: 0 }, reason: '停止確認' });
  assert.equal(u.store.get(down.id).delivery.state, 'failed');
  for (let i = 0; i < 8; i += 1) {
    u.advance(60_000);
    await u.service.deliverWaiting();
  }
  const exhausted = u.store.get(down.id);
  assert.equal(exhausted.delivery.state, 'failed');
  assert.equal(exhausted.delivery.exhausted, true);
  assert.equal(exhausted.delivery.attempts, 2);
  // Further passes do not requeue it again.
  u.advance(60_000);
  await u.service.deliverWaiting();
  assert.equal(u.store.get(down.id).delivery.state, 'failed');
  assert.equal(u.store.get(down.id).delivery.attempts, 2);
  assert.equal(u.service.stats().monetDeliveryFailed, 1);

  // 4) Gone (not_found) is retired, never requeued, never counted as failed; owner failure is not auto-requeued.
  const gone = fixture(t);
  gone.daemon.status = async () => { throw new BridgeError(404, 'not_found', 'gone'); };
  const lost = gone.service.add(request({ requestId: 'gone-1', impact: '【任せられる】消失' })).decision;
  await gone.service.answerAsMonet({ id: lost.id, body: { optionIndex: 0 }, reason: '消失確認' });
  await gone.service.deliverWaiting();
  assert.equal(gone.store.get(lost.id).delivery.state, 'gone');
  assert.equal(gone.service.stats().monetDeliveryFailed, 0);

  // 5) requeueMonetFailed keeps the original messageId (preventing duplicates on delivery_unconfirmed)
  //    and enforces fastMs backoff across requeues instead of hammering every 5s.
  const dup = fixture(t, { limits: { ...WAIT_LIMITS, maxHolds: 3 } });
  const seenIds = [];
  dup.daemon.status = async () => ({
    daemonStatus: 'idle',
    activeTurn: false,
    pending: [],
    updatedAt: new Date(dup.now() - 1000).toISOString(),
  });
  dup.daemon.send = async (_id, message) => { seenIds.push(message.messageId); };
  const unconf = dup.service.add(request({ requestId: 'retry-unconf', impact: '【任せられる】未確認再送' })).decision;
  await dup.service.answerAsMonet({ id: unconf.id, body: { optionIndex: 0 }, reason: '重複防止' });
  assert.equal(dup.store.get(unconf.id).delivery.error, 'delivery_unconfirmed');
  assert.equal(seenIds.length, 1);

  // First deliverWaiting retries immediately (no prior nextCheck entry), recording nextCheck at +15s.
  await dup.service.deliverWaiting();
  assert.equal(seenIds.length, 2);
  assert.equal(seenIds[1], seenIds[0]);

  // 5s later must be suppressed by nextCheck (keyed on decision id, not messageId).
  dup.advance(5_000);
  await dup.service.deliverWaiting();
  assert.equal(seenIds.length, 2);

  // At +15s total, third attempt runs with the exact same messageId and exhausts cleanly.
  dup.advance(10_000);
  await dup.service.deliverWaiting();
  assert.equal(seenIds.length, 3);
  assert.deepEqual(seenIds, [seenIds[0], seenIds[0], seenIds[0]]);
  assert.equal(dup.store.get(unconf.id).delivery.state, 'failed');
  assert.equal(dup.store.get(unconf.id).delivery.exhausted, true);
});

test('C6 stats: monetOpenOldestAt, monetOpenStale (>30m delegable or unmarked), monetDeliveryFailed, escalated', async (t) => {
  const f = fixture(t);
  const oldDelegable = f.service.add(request({ requestId: 'old-del', impact: '【任せられる】古い' })).decision;
  // Inject a legacy unmarked open record created at t=0.
  const disk = JSON.parse(readFileSync(f.store.file, 'utf8'));
  const legacyUnmarked = {
    ...disk.records[0],
    id: 'dec_0000000000000099',
    requestId: 'legacy-unmarked',
    title: '古い未分類',
    impact: null,
  };
  delete legacyUnmarked.category;
  delete legacyUnmarked.ownerKind;
  disk.records.push(legacyUnmarked);
  writeFileSync(f.store.file, JSON.stringify(disk));

  const ownerOld = f.service.add(request({ requestId: 'owner-old', impact: '【必ず社長：本人認証】' })).decision;
  f.advance(20 * 60_000);
  const freshDelegable = f.service.add(request({ requestId: 'fresh-del', impact: '【必ず社長：デザイン】新しい' })).decision;
  const escalatedItem = f.service.add(request({ requestId: 'esc-1', impact: '【任せられる】格上げ対象' })).decision;
  f.service.escalate(escalatedItem.id, { kind: '契約', reason: '契約締結を含むため社長へ' });

  // At +20m: nothing is > 30m yet.
  let stats = f.service.stats();
  assert.equal(stats.monetOpen, 3);
  assert.equal(stats.monetOpenOldestAt, oldDelegable.createdAt);
  assert.equal(stats.monetOpenStale, 0);
  assert.equal(stats.escalated, 1);
  assert.equal(stats.ownerOnlyOpen, 2); // ownerOld + escalatedItem

  // Advance +11m (total 31m for oldDelegable & legacyUnmarked, 11m for freshDelegable).
  f.advance(11 * 60_000);
  stats = f.service.stats();
  assert.equal(stats.monetOpenStale, 2);
  assert.equal(stats.monetOpen, 3);
  assert.equal(stats.monetOpenOldestAt, oldDelegable.createdAt);

  // Escalation respects --since cutoff.
  assert.equal(f.service.stats(new Date(f.now()).toISOString()).escalated, 0);

  // Failed Monet delivery increments monetDeliveryFailed.
  f.daemon.send = async () => { throw new BridgeError(503, 'paseo_unavailable', 'down'); };
  await f.service.answerAsMonet({ id: freshDelegable.id, body: { optionIndex: 0 }, reason: '失敗確認' });
  assert.equal(f.service.stats().monetDeliveryFailed, 1);
  assert.equal(ownerOld.category, 'owner');
});

test('C7 proof: monet items produce no push and no badge across sync, mayDeliverDecisionNotice, audience.mjs, and badge.mjs', async (t) => {
  const f = fixture(t);
  const monetA = f.service.add(request({ requestId: 'm-a', impact: '【任せられる】通常' })).decision;
  const monetB = f.service.add(request({ requestId: 'm-b', impact: '【必ず社長：デザイン】配色' })).decision;
  const monetC = f.service.add(request({ requestId: 'm-c', impact: '【必ず社長：範囲拡大】スコープ' })).decision;

  // 1) service.sync produces zero pushes even for failed Monet deliveries.
  await f.service.sync();
  assert.equal(f.notifications.length, 0);
  f.daemon.send = async () => { throw new BridgeError(503, 'paseo_unavailable', 'down'); };
  await f.service.answerAsMonet({ id: monetC.id, body: { optionIndex: 0 }, reason: '失敗しても通知しない' });
  await f.service.sync();
  assert.equal(f.notifications.length, 0);

  // 2) mayDeliverDecisionNotice denies all monet items.
  for (const r of [monetA, monetB, monetC]) {
    assert.equal(mayDeliverDecisionNotice('decision.new', `laa-bridge:laa://work/decisions/${r.id}`, f.store), false);
    assert.equal(mayDeliverDecisionNotice('decision.failed', `laa-bridge:laa://work/decisions/${r.id}`, f.store), false);
  }

  // 3) classifyAudience in notify/audience.mjs denies monet impacts/categories and allows owner/guard/escalated.
  for (const event of [
    { kind: 'decision.new', impact: '【任せられる】x' },
    { kind: 'decision.new', impact: '【必ず社長：デザイン】配色' },
    { kind: 'decision.new', impact: '【必ず社長：範囲拡大】別案' },
    { kind: 'decision.failed', category: 'delegable' },
    { kind: 'decision.new', category: 'unmarked' },
  ]) {
    assert.equal(classifyAudience(event).notify, false, JSON.stringify(event));
  }
  for (const event of [
    { kind: 'decision.new', impact: '【必ず社長：課金・認証】' },
    { kind: 'decision.new', impact: '【必ず社長：契約】' },
    { kind: 'decision.new', impact: '【必ず社長：公開】' },
    { kind: 'decision.new', impact: '【必ず社長：削除】' },
    { kind: 'decision.new', impact: '【必ず社長：申告】' },
    { kind: 'decision.new', impact: '【必ず社長：未知】' },
    { kind: 'decision.new', impact: '【任せられる】x', escalation: { kind: '課金', reason: '格上げ', at: '2026-12-07T00:00:00Z', by: 'monet' } },
  ]) {
    assert.equal(classifyAudience(event).notify, true, JSON.stringify(event));
  }

  // 4) badge.mjs reports 0 for monet items, and updates to 1 once escalated to owner.
  const badges = [];
  const publisher = createDecisionBadgePublisher({
    store: f.store,
    now: f.now,
    deliver: async (e) => { badges.push(e.badge); return { delivered: true }; },
  });
  await publisher.refresh();
  assert.deepEqual(badges, [0]);
  assert.equal(ownerBadgeCount(f.store.all()), 0);

  f.store.escalate(monetA.id, { kind: '課金', reason: '課金確認が必要' });
  await publisher.refresh();
  assert.deepEqual(badges, [0, 1]);
  assert.equal(mayDeliverDecisionNotice('decision.new', `laa-bridge:laa://work/decisions/${monetA.id}`, f.store), true);
  await f.service.sync();
  assert.deepEqual(f.notifications.map((n) => n.meta.id), [monetA.id]);
});
