import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash, randomBytes } from 'node:crypto';
import { mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { classifyAudience } from '../src/notify/audience.mjs';
import { createOwnerNotifier, encodeNotificationSessionId } from '../src/notify/index.mjs';
import { createNotificationPreferences } from '../src/notify/preferences.mjs';
import { createProactiveNotifier, DEFAULT_PROACTIVE_DEEP_LINK, DEFAULT_PROACTIVE_LIMITS, isJstNightQuiet, proactiveHash } from '../src/notify/proactive.mjs';
import { resolveChatFilterEnabled, resolveNotifyPolicyEnabled, resolveProactiveLimits, resolveProactiveMode, resolveProactiveNightBehavior } from '../src/config.mjs';
import { createDecisionStore } from '../src/decisions/store.mjs';
import { createDecisionService, mayDeliverDecisionNotice } from '../src/decisions/service.mjs';
import { createSessionStore } from '../src/sessions/store.mjs';
import { createSessionService } from '../src/sessions/service.mjs';
import { createMonetInbox } from '../src/monet/inbox.mjs';
import { sessionEvent } from '../src/monet/events.mjs';
import { monetCommand } from '../src/cli-flow.mjs';
import { createStore } from '../src/store.mjs';
import { businessRoutes } from '../src/routes/index.mjs';
import { startBridge } from './helpers.mjs';

const dirFor = (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-audience-proactive-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
};
const decode = (e) => JSON.parse(Buffer.from(e.session_id.split('#')[1], 'base64url').toString());
const sha256 = (s) => createHash('sha256').update(s, 'utf8').digest('hex');
// 2026-11-29T10:00:00+09:00 (daytime JST)
const DAY_JST = Date.parse('2026-11-29T01:00:00.000Z');
const MONET_CALLER = Object.freeze({ kind: 'monet' });
const acceptMonet = (c) => (c === MONET_CALLER ? MONET_CALLER : null);

test('classifyAudience allowlists ONLY the 5 owner categories and fails closed on all other/internal/unknown kinds', () => {
  for (const event of [
    { kind: 'all.staff' },
    { kind: 'all_staff' },
    { kind: 'staff.chat', allStaff: true },
    { kind: 'staff.chat', group: 'all-staff' },
    { kind: 'routine.report' },
    { kind: 'routine' },
    { kind: 'decision.new', category: 'owner' },
    { kind: 'decision.failed', category: 'owner' },
    { kind: 'decision.new', impact: '【必ず社長：本人認証】パスキー承認が必要です' },
    { kind: 'decision.failed', impact: '【必ず社長：物理操作】端末を再起動してください' },
    { kind: 'decision.new', impact: '【必ず社長：実口座売買】開始条件の確認' },
    { kind: 'calendar' },
    { kind: 'atelier.completed' },
    { kind: 'monet.proactive', topic: 'owner_decision_stale' },
    { kind: 'monet.proactive', topic: 'quota_exhausted' },
    { kind: 'monet.proactive', topic: 'missed_execution' },
  ]) {
    const res = classifyAudience(event);
    assert.equal(res.audience, 'owner_chat', JSON.stringify(event));
    assert.equal(res.notify, true, JSON.stringify(event));
    assert.equal(typeof res.reason, 'string');
    assert.ok(res.reason.length > 0);
  }

  for (const event of [
    { kind: 'staff.chat' },
    { kind: 'staff.message' },
    { kind: 'monet.report' },
    { kind: 'monet.proactive' },
    { kind: 'task' },
    { kind: 'session.returned' },
    { kind: 'session.finished' },
    { kind: 'session.error' },
    { kind: 'session.stalled' },
    { kind: 'session.question' },
    { kind: 'session.approval' },
    { kind: 'session.dispatch' },
    { kind: 'session.handoff' },
    { kind: 'session.custom' },
    { kind: 'decision.new', category: 'delegable' },
    { kind: 'decision.new', category: 'unmarked' },
    { kind: 'decision.new' },
    { kind: 'decision.failed', category: 'delegable' },
    { kind: 'decision.failed' },
    { kind: 'decision.new', impact: '【任せられる】案Aで進めます' },
    { kind: 'decision.new', impact: '【必ず社長：ブランドの好み】配色案', category: 'owner' }, // impact derived synchronously -> delegable
    { kind: 'decision.new', impact: '未分類の影響' },
    { kind: 'decision.opened', category: 'delegable' },
    { kind: 'decision.answered', category: 'owner' },
    { kind: 'monet.inbox' },
    { kind: 'flow.step' },
    { kind: 'finding.delegated' },
    { kind: 'engine.notice' },
    { kind: 'agent-notification' },
    { kind: 'monet.proposal' },
    { kind: 'unknown.future.kind' },
    { kind: '' },
    {},
    null,
    undefined,
  ]) {
    const res = classifyAudience(event);
    assert.equal(res.audience, 'internal', JSON.stringify(event));
    assert.equal(res.notify, false, JSON.stringify(event));
    assert.equal(typeof res.reason, 'string');
    assert.ok(res.reason.length > 0);
  }
});

test('config rollback flags parse env defaults and overrides safely', () => {
  assert.equal(resolveNotifyPolicyEnabled({}), true);
  assert.equal(resolveNotifyPolicyEnabled({ LAA_BRIDGE_NOTIFY_POLICY: '0' }), false);
  assert.equal(resolveNotifyPolicyEnabled({ LAA_BRIDGE_NOTIFY_POLICY: 'false' }), false);
  assert.equal(resolveNotifyPolicyEnabled({ LAA_BRIDGE_NOTIFY_POLICY: 'off' }), false);
  assert.equal(resolveNotifyPolicyEnabled({ LAA_BRIDGE_NOTIFY_POLICY: '1' }), true);

  assert.equal(resolveProactiveMode({}), 'live');
  assert.equal(resolveProactiveMode({ LAA_BRIDGE_PROACTIVE_MODE: 'shadow' }), 'shadow');
  assert.equal(resolveProactiveMode({ LAA_BRIDGE_PROACTIVE_MODE: 'off' }), 'off');
  assert.equal(resolveProactiveMode({ LAA_BRIDGE_PROACTIVE_MODE: 'LIVE' }), 'live');
  assert.equal(resolveProactiveMode({ LAA_BRIDGE_PROACTIVE_MODE: 'bogus' }), 'off');

  assert.equal(resolveChatFilterEnabled({}), true);
  assert.equal(resolveChatFilterEnabled({ LAA_BRIDGE_CHAT_FILTER: '0' }), false);
  assert.equal(resolveChatFilterEnabled({ LAA_BRIDGE_CHAT_FILTER: 'false' }), false);
  assert.equal(resolveChatFilterEnabled({ LAA_BRIDGE_CHAT_FILTER: 'true' }), true);
});

test('notify egress enforces classifyAudience, allows laa://chat/*, and drops disallowed pending rows on flush', async (t) => {
  const dir = dirFor(t);
  const file = join(dir, 'owner-notifications.json');
  const sent = [];
  let online = true;
  const notify = createOwnerNotifier({
    file,
    deliver: async (e) => {
      if (!online) return { delivered: false, reason: 'offline' };
      sent.push(e);
      return { delivered: true };
    },
  });

  // Blocked kinds never deliver or queue.
  for (const blocked of [
    { kind: 'session.finished', title: '完了', body: '本文', deepLink: 'laa://work/sessions/ses_1', dedupeKey: 'b1' },
    { kind: 'session.error', title: 'エラー', body: '本文', deepLink: 'laa://work/sessions/ses_1', dedupeKey: 'b2' },
    { kind: 'session.question', title: '質問', body: '本文', deepLink: 'laa://work/sessions/ses_1', dedupeKey: 'b3' },
    { kind: 'decision.new', title: '判断', body: '本文', deepLink: 'laa://work/decisions/dec_0123456789abcdef', dedupeKey: 'b4', meta: { category: 'delegable' } },
    { kind: 'decision.new', title: '判断', body: '本文', deepLink: 'laa://work/decisions/dec_0123456789abcdef', dedupeKey: 'b5' },
    { kind: 'monet.inbox', title: '受信箱', body: '本文', deepLink: 'laa://work', dedupeKey: 'b6' },
    { kind: 'agent-notification', title: '内部', body: '本文', deepLink: 'laa://work', dedupeKey: 'b7' },
    { kind: 'monet.proposal', title: '提案', body: '本文', deepLink: 'laa://work', dedupeKey: 'b8' },
    { kind: 'unknown.kind', title: '未知', body: '本文', deepLink: 'laa://work', dedupeKey: 'b9' },
    { kind: 'staff.chat', title: 'Ada', body: '1:1チャット', deepLink: 'laa://chat/cto', dedupeKey: 'b10' },
    { kind: 'staff.message', title: 'Sora', body: '1:1メッセージ', deepLink: 'laa://chat/designer', dedupeKey: 'b11' },
    { kind: 'monet.proactive', title: 'Monetからのお知らせ', body: 'お知らせ', deepLink: 'laa://chat/laa-monet', dedupeKey: 'b12' },
    { kind: 'task', title: 'タスク', body: '本文', deepLink: 'laa://work', dedupeKey: 'b13' },
  ]) {
    const res = await notify(blocked);
    assert.deepEqual(res, { delivered: false, reason: 'blocked_by_policy' }, blocked.kind);
  }
  assert.equal(sent.length, 0);

  // Only allowlisted categories deliver; all 5 owner categories (including routine) default to alert.
  assert.equal((await notify({ kind: 'staff.chat', title: 'All Staff', body: '全体チャット', deepLink: 'laa://chat/all-staff', dedupeKey: 'ok1', meta: { allStaff: true } })).delivered, true);
  assert.equal((await notify({ kind: 'routine.report', title: '定期実行', body: '要確認があります。', deepLink: 'laa://chat/laa-monet', dedupeKey: 'ok2-routine' })).delivered, true);
  assert.equal((await notify({ kind: 'decision.new', title: '判断', body: '本人認証をお願いします。', deepLink: 'laa://work/decisions/dec_0123456789abcdef', dedupeKey: 'ok3', meta: { category: 'owner' } })).delivered, true);
  assert.equal((await notify({ kind: 'calendar', title: '予定', body: '10分後に開始します。', deepLink: 'laa://today', dedupeKey: 'ok4' })).delivered, true);
  assert.equal((await notify({ kind: 'atelier.completed', title: 'Atelier依頼が完成しました', body: '確認できます。', deepLink: 'laa://assets', dedupeKey: 'ok5' })).delivered, true);
  assert.equal((await notify({ kind: 'monet.proactive', title: '定額利用枠の待機', body: '回復後に再開します。', deepLink: 'laa://chat/all-staff', dedupeKey: 'ok6', meta: { topic: 'quota_exhausted' } })).delivered, true);
  assert.deepEqual(sent.map((e) => decode(e).k), ['staff.chat', 'routine.report', 'decision.new', 'calendar', 'atelier.completed', 'monet.proactive']);
  assert.equal(sent[0].session_id.split('#')[0], 'laa-bridge:laa://chat/all-staff');
  assert.equal(sent[4].session_id.split('#')[0], 'laa-bridge:laa://assets');

  // Legacy/queued disallowed rows are pruned by flush() without delivering, while queued All Staff rows still deliver.
  online = false;
  await notify({ kind: 'staff.chat', title: 'All Staff', body: '再送テスト', deepLink: 'laa://chat/all-staff', dedupeKey: 'queued-all-staff', meta: { allStaff: true } });
  const raw = JSON.parse(readFileSync(file, 'utf8'));
  raw.pending['legacy-err'] = { event: { type: 'response.ready', event_id: 'laa-bridge:legacy-err', profile: 'laa-monet', session_id: 'laa-bridge:laa://work', title: 'エラー', body: '本文' }, kind: 'session.error', queuedAt: Date.now() };
  raw.pending['legacy-unmarked'] = { event: { type: 'response.ready', event_id: 'laa-bridge:legacy-unmarked', profile: 'laa-monet', session_id: 'laa-bridge:laa://work/decisions/dec_0123456789abcdef', title: '判断', body: '本文' }, kind: 'decision.new', queuedAt: Date.now() };
  writeFileSync(file, JSON.stringify(raw));

  online = true;
  const beforeCount = sent.length;
  await notify.flush();
  assert.equal(sent.length, beforeCount + 1);
  assert.equal(sent.at(-1).body, '再送テスト');
  assert.deepEqual(JSON.parse(readFileSync(file, 'utf8')).pending, {});
});

test('sessions/service sends zero pushes for session.finished/session.error while preserving onTransition to Monet inbox', async (t) => {
  const dir = dirFor(t);
  let clock = DAY_JST;
  const now = () => clock;
  let status = 'running';
  const daemon = {
    workspacePins: async () => [],
    list: async () => [
      { id: 'agent-fin', title: '作業A', status, provider: 'claude', createdAt: new Date(DAY_JST).toISOString(), updatedAt: new Date(clock).toISOString() },
      { id: 'agent-err', title: '作業B', status: status === 'running' ? 'running' : 'error', provider: 'claude', createdAt: new Date(DAY_JST).toISOString(), updatedAt: new Date(clock).toISOString() },
    ],
  };
  const pushes = [];
  const inbox = createMonetInbox({ dir, now });
  const service = createSessionService({
    sessionStore: createSessionStore({ file: join(dir, 'sessions.json'), now }),
    daemon,
    adapter: {},
    findWorkspace: async () => null,
    notify: async (n) => { pushes.push(n); return { delivered: true }; },
    onTransition: (transition) => {
      const evt = sessionEvent(transition);
      if (evt) inbox.offer(evt);
    },
    now,
  });

  await service.syncDaemon();
  status = 'idle';
  clock += 5000;
  await service.syncDaemon();

  assert.equal(pushes.length, 0);
  const events = inbox.list();
  assert.deepEqual(events.map((e) => [e.kind, e.audience]).sort(), [
    ['session.error', 'internal'],
    ['session.returned', 'internal'],
  ]);
});

test('decisions/service passes category to notify; only owner-category decisions push through createOwnerNotifier', async (t) => {
  const dir = dirFor(t);
  const store = createDecisionStore({ dir, now: () => DAY_JST });
  const delivered = [];
  const notify = createOwnerNotifier({
    file: join(dir, 'owner-notifications.json'),
    now: () => DAY_JST,
    deliver: async (e) => { delivered.push(e); return { delivered: true }; },
  });
  const service = createDecisionService({ store, notify, now: () => DAY_JST });

  const owner = service.add({
    title: '本人認証',
    summary: 'パスキーの承認をお願いします',
    options: [{ label: '承認', recommended: true }, { label: '見送り' }],
    impact: '【必ず社長：本人認証】ログイン承認',
    requestId: 'req-owner',
  }).decision;
  const delegable = service.add({
    title: '配色の選択',
    summary: 'Monetが選べる判断です',
    options: [{ label: '案A', recommended: true }, { label: '案B' }],
    impact: '【必ず社長：ブランドの好み】Monetが回答可能',
    requestId: 'req-delegable',
  }).decision;
  const explicitDelegable = service.add({
    title: '進め方',
    summary: '通常判断です',
    options: [{ label: '案A', recommended: true }, { label: '案B' }],
    impact: '【任せられる】標準手順',
    requestId: 'req-delegable-2',
  }).decision;

  await service.sync();
  assert.equal(delivered.length, 1);
  assert.equal(decode(delivered[0]).k, 'decision.new');
  assert.equal(decode(delivered[0]).category, 'owner');
  assert.equal(decode(delivered[0]).id, owner.id);
  assert.equal(mayDeliverDecisionNotice('decision.new', `laa-bridge:laa://work/decisions/${owner.id}`, store), true);
  assert.equal(mayDeliverDecisionNotice('decision.new', `laa-bridge:laa://work/decisions/${delegable.id}`, store), false);
  assert.equal(mayDeliverDecisionNotice('decision.new', `laa-bridge:laa://work/decisions/${explicitDelegable.id}`, store), false);
  assert.equal(mayDeliverDecisionNotice('session.finished', 'laa-bridge:laa://work/sessions/ses_1', store), false);
});

const makeProactiveSink = (sent) => async (payload) => {
  const meta = { ...(payload.meta ?? {}), ...(payload.level === 'quiet' ? { lv: 'p' } : {}) };
  sent.push({
    type: 'response.ready',
    event_id: `laa-bridge:${payload.dedupeKey}`,
    profile: 'laa-monet',
    session_id: encodeNotificationSessionId(payload.deepLink, payload.kind, meta),
    title: payload.title,
    body: payload.body,
  });
  return { delivered: true };
};

test('proactive notifier: deterministic hash dedupe (6h), hourly cap (4/h), global/topic cooldown, night quiet, restart persistence', async (t) => {
  const dir = dirFor(t);
  const file = join(dir, 'monet-proactive.json');
  let clock = DAY_JST; // 10:00 JST
  const sent = [];
  const notify = makeProactiveSink(sent);
  const make = (extra = {}) => createProactiveNotifier({
    notify,
    file,
    now: () => clock,
    mode: 'live',
    resolveCaller: acceptMonet,
    ...extra,
  });

  // 1. Initial send succeeds with default deepLink and writes 0600 file.
  let proactive = make();
  const first = await proactive({
    caller: MONET_CALLER,
    topic: 'health',
    subjectKey: 'water-10',
    title: 'Monetからのお知らせ',
    body: '水分補給の時間です。',
  });
  assert.equal(first.sent, true);
  assert.equal(first.suppressed, false);
  assert.equal(first.deepLink, DEFAULT_PROACTIVE_DEEP_LINK);
  assert.equal(DEFAULT_PROACTIVE_DEEP_LINK, 'laa://chat/all-staff');
  assert.equal(first.hash, proactiveHash({ topic: 'health', subjectKey: 'water-10', body: '水分補給の時間です。' }));
  assert.equal(first.hash, sha256('health|water-10|水分補給の時間です。'));
  assert.equal(statSync(file).mode & 0o777, 0o600);
  assert.equal(sent.length, 1);
  assert.equal(sent[0].session_id.split('#')[0], `laa-bridge:${DEFAULT_PROACTIVE_DEEP_LINK}`);

  // 2. Duplicate hash suppressed even across restart within 6h.
  clock += 20 * 60_000; // 10:20 JST (past global cooldown)
  proactive = make(); // simulate restart
  const dup = await proactive({
    caller: MONET_CALLER,
    topic: 'health',
    subjectKey: 'water-10',
    title: 'Monetからのお知らせ',
    body: '水分補給の時間です。',
  });
  assert.equal(dup.sent, false);
  assert.equal(dup.suppressed, true);
  assert.equal(dup.reason, 'duplicate_hash');

  // 3. Per-topic cooldown (30m): different body on same topic at 10:20 JST is suppressed with cooldown.
  const topicCool = await proactive({
    caller: MONET_CALLER,
    topic: 'health',
    subjectKey: 'water-10b',
    title: 'Monetからのお知らせ',
    body: 'ストレッチの時間です。',
  });
  assert.equal(topicCool.sent, false);
  assert.equal(topicCool.reason, 'cooldown');

  // 4. Different topic at 10:20 JST (20m >= 15m global cooldown) succeeds.
  const second = await proactive({
    caller: MONET_CALLER,
    topic: 'schedule',
    subjectKey: 'meeting-1',
    title: '予定の確認',
    body: '次の予定が近づいています。',
    deepLink: 'laa://work/projects/prj_aaaaaaaaaaaa',
  });
  assert.equal(second.sent, true);
  assert.equal(second.deepLink, 'laa://work/projects/prj_aaaaaaaaaaaa');

  // 5. Global cooldown (15m): different topic 5m later is suppressed with cooldown.
  clock += 5 * 60_000; // 10:25 JST
  const globalCool = await proactive({
    caller: MONET_CALLER,
    topic: 'market',
    subjectKey: 'm1',
    title: '市況の確認',
    body: '重要指標の発表前です。',
  });
  assert.equal(globalCool.sent, false);
  assert.equal(globalCool.reason, 'cooldown');

  // 6. Hourly cap (maxPerHour = 4): send #3 at 10:35 JST and #4 at 10:50 JST, then #5 at 10:55 JST hits hourly_cap even across restart.
  clock += 10 * 60_000; // 10:35 JST (15m after #2)
  assert.equal((await proactive({ caller: MONET_CALLER, topic: 'market', subjectKey: 'm1', title: '市況の確認', body: '重要指標の発表前です。' })).sent, true);
  clock += 15 * 60_000; // 10:50 JST (15m after #3)
  assert.equal((await proactive({ caller: MONET_CALLER, topic: 'review', subjectKey: 'r1', title: '振り返り', body: '進捗を確認しましょう。', deepLink: 'laa://work/decisions/dec_0123456789abcdef' })).sent, true);
  assert.equal(sent.length, 4);

  clock += 5 * 60_000; // 10:55 JST (4 sent within 1h: 10:00, 10:20, 10:35, 10:50)
  proactive = make(); // simulate restart
  const capped = await proactive({ caller: MONET_CALLER, topic: 'other', subjectKey: 'o1', title: '追加の確認', body: '5件目の通知です。' });
  assert.equal(capped.sent, false);
  assert.equal(capped.suppressed, true);
  assert.equal(capped.reason, 'hourly_cap');
  assert.equal(sent.length, 4);

  // 7. After 6h from #1 (16:00 JST), the exact same hash as #1 is allowed again.
  clock = DAY_JST + 6 * 3600_000; // 16:00 JST
  const afterSixHours = await make()({
    caller: MONET_CALLER,
    topic: 'health',
    subjectKey: 'water-10',
    title: 'Monetからのお知らせ',
    body: '水分補給の時間です。',
  });
  assert.equal(afterSixHours.sent, true);
  assert.equal(sent.length, 5);

  // 8. Verify suppression ledger recorded all reasons with expected schema.
  const ledger = JSON.parse(readFileSync(file, 'utf8'));
  assert.deepEqual(ledger.suppressions.map((s) => s.reason), ['duplicate_hash', 'cooldown', 'cooldown', 'hourly_cap']);
  for (const row of ledger.suppressions) {
    assert.deepEqual(Object.keys(row).sort(), ['at', 'hash', 'reason', 'topic']);
  }
});

test('proactive notifier: JST night quiet 22:00-07:00 boundaries, shadow mode, off mode, owner surface & deepLink validation', async (t) => {
  const dir = dirFor(t);
  const file = join(dir, 'monet-proactive.json');
  const sent = [];
  let clock = Date.parse('2026-11-29T12:59:00.000Z'); // 21:59 JST
  const notify = makeProactiveSink(sent);

  assert.equal(isJstNightQuiet(Date.parse('2026-11-29T12:59:59.000Z')), false); // 21:59:59 JST
  assert.equal(isJstNightQuiet(Date.parse('2026-11-29T13:00:00.000Z')), true);  // 22:00:00 JST
  assert.equal(isJstNightQuiet(Date.parse('2026-11-29T21:59:59.000Z')), true);  // 06:59:59 JST
  assert.equal(isJstNightQuiet(Date.parse('2026-11-29T22:00:00.000Z')), false); // 07:00:00 JST

  // Shadow mode evaluates & logs without pushing.
  const shadow = createProactiveNotifier({ notify, file, now: () => clock, mode: 'shadow', resolveCaller: acceptMonet });
  const sh = await shadow({ caller: MONET_CALLER, topic: 'brief', subjectKey: 's1', title: '夕方の整理', body: '本日の残件を整理しました。' });
  assert.equal(sh.sent, false);
  assert.equal(sh.suppressed, true);
  assert.equal(sh.reason, 'shadow_mode');
  assert.equal(sent.length, 0);

  // Off mode records disabled without pushing.
  const off = createProactiveNotifier({ notify, file, now: () => clock, mode: 'off', resolveCaller: acceptMonet });
  const dis = await off({ caller: MONET_CALLER, topic: 'brief', subjectKey: 's1', title: '夕方の整理', body: '本日の残件を整理しました。' });
  assert.equal(dis.sent, false);
  assert.equal(dis.suppressed, true);
  assert.equal(dis.reason, 'disabled');
  assert.equal(sent.length, 0);

  // Night quiet at 22:00 JST suppresses live mode.
  clock = Date.parse('2026-11-29T13:00:00.000Z'); // 22:00 JST
  const live = createProactiveNotifier({ notify, file, now: () => clock, mode: 'live', resolveCaller: acceptMonet });
  const nq = await live({ caller: MONET_CALLER, topic: 'brief', subjectKey: 's2', title: '夜の確認', body: 'おやすみ前の確認です。' });
  assert.equal(nq.sent, false);
  assert.equal(nq.suppressed, true);
  assert.equal(nq.reason, 'night_quiet');

  // 07:00 JST next morning is allowed.
  clock = Date.parse('2026-11-29T22:00:00.000Z'); // 07:00 JST
  const morning = await live({ caller: MONET_CALLER, topic: 'brief', subjectKey: 's3', title: '朝の確認', body: '本日の予定です。' });
  assert.equal(morning.sent, true);
  assert.equal(sent.length, 1);

  // Owner surface validation & deepLink allowlist.
  await assert.rejects(
    live({ caller: MONET_CALLER, topic: 'brief', title: 'English title', body: '日本語の本文です。' }),
    { code: 'owner_surface_language', status: 422 },
  );
  await assert.rejects(
    live({ caller: MONET_CALLER, topic: 'brief', title: '日本語の題', body: 'RESULT: done' }),
    { code: 'owner_surface_language', status: 422 },
  );
  for (const badLink of ['laa://work/sessions/ses_1', 'https://example.com', 'laa://chat/../etc', 'laa://today', 'hortensia://work/decisions/dec_1']) {
    await assert.rejects(
      live({ caller: MONET_CALLER, topic: 'brief', title: '確認', body: '日本語の本文です。', deepLink: badLink }),
      { code: 'proactive_invalid', status: 400 },
      badLink,
    );
  }

  // Unauthorized callers are refused before reading/writing state or pushing.
  const unauthDefault = createProactiveNotifier({ notify, file, now: () => clock, mode: 'live' });
  assert.equal((await unauthDefault({ caller: MONET_CALLER, topic: 'x', title: '確認', body: '本文' })).reason, 'caller_unauthorized');
  const childBlocked = createProactiveNotifier({ notify, file, now: () => clock, mode: 'live', resolveCaller: () => ({ kind: 'monet', parentId: 'ses_1' }) });
  assert.equal((await childBlocked({ caller: MONET_CALLER, topic: 'x', title: '確認', body: '本文' })).reason, 'caller_unauthorized');

  const ledger = JSON.parse(readFileSync(file, 'utf8'));
  assert.deepEqual(ledger.suppressions.map((s) => s.reason), ['shadow_mode', 'disabled', 'night_quiet']);

  for (const okLink of [
    'hortensia://drive?account=workspace&id=1cr1z44jWQ54OrTM5M5v0PMZ2LkIaYcWl&kind=file',
    'laa://drive?id=folder123',
    'laa://assets/abc',
  ]) {
    const driveSent = [];
    const driveLive = createProactiveNotifier({
      notify: async (event) => { driveSent.push(event); return { delivered: true }; },
      file: join(dirFor(t), `proactive-${Buffer.from(okLink).toString('hex').slice(0, 12)}.json`),
      now: () => clock,
      mode: 'live',
      resolveCaller: async () => MONET_CALLER,
    });
    const res = await driveLive({ caller: MONET_CALLER, topic: 'drive-link', subjectKey: okLink, title: '成果物', body: 'ドライブに保存しました。', deepLink: okLink });
    assert.equal(res.sent, true, okLink);
    assert.equal(res.deepLink, okLink);
    assert.equal(driveSent.length, 1);
  }
});

test('HTTP POST /v1/monet/proactive and CLI laa-bridge monet proactive enforce Monet-only auth and guardrails', async (t) => {
  const token = randomBytes(32).toString('base64url');
  const delivered = [];
  let clock = DAY_JST;
  const now = () => clock;
  let sink;
  const h = await startBridge({
    now,
    monet: {
      tokenHash: sha256(token),
      notify: (n) => sink(n),
      proactiveMode: () => 'live',
    },
  });
  t.after(() => h.close());
  sink = makeProactiveSink(delivered);
  const deviceToken = await h.token(['sessions:read', 'sessions:write']);
  const payload = { topic: 'routine', subjectKey: 'daily-1', title: 'Monetからのお知らせ', body: '本日の予定を確認しました。', deepLink: 'laa://chat/laa-monet' };

  // Missing, wrong, or device bearer token -> 403 monet_caller_required.
  for (const authToken of [undefined, 'wrong-token', deviceToken]) {
    const res = await h.request('/v1/monet/proactive', { method: 'POST', token: authToken, body: payload });
    assert.equal(res.status, 403);
    assert.equal(res.body.error.code, 'monet_caller_required');
  }
  assert.equal(delivered.length, 0);

  // Unknown fields -> 400 payload_invalid.
  const extraField = await h.request('/v1/monet/proactive', { method: 'POST', token, body: { ...payload, extra: true } });
  assert.equal(extraField.status, 400);
  assert.equal(extraField.body.error.code, 'payload_invalid');

  // Valid Monet token -> 200 sent.
  const ok = await h.request('/v1/monet/proactive', { method: 'POST', token, body: payload });
  assert.equal(ok.status, 200);
  assert.equal(ok.body.data.sent, true);
  assert.equal(delivered.length, 1);

  // CLI `laa-bridge monet proactive --file <json>` hits the same endpoint and hits duplicate_hash.
  const inputFile = join(h.stateDir, 'proactive-in.json');
  writeFileSync(inputFile, JSON.stringify(payload));
  const lines = [];
  const origLog = console.log;
  console.log = (line) => lines.push(line);
  let code;
  try {
    code = await monetCommand(['proactive'], { file: inputFile }, {
      stateDir: h.stateDir,
      post: async (path, body) => {
        const res = await h.request(path, { method: 'POST', token, body });
        assert.equal(res.status, 200);
        return res.body.data;
      },
    });
  } finally {
    console.log = origLog;
  }
  assert.equal(code, 0);
  const cliOut = JSON.parse(lines.at(-1));
  assert.equal(cliOut.ok, true);
  assert.equal(cliOut.data.sent, false);
  assert.equal(cliOut.data.suppressed, true);
  assert.equal(cliOut.data.reason, 'duplicate_hash');
  assert.equal(delivered.length, 1);
});

test('proactive notifier: defers night_quiet/cooldown pushes and flushes them when window clears, or sends passive quiet at night', async (t) => {
  const dir = dirFor(t);
  const file = join(dir, 'monet-proactive.json');
  const sent = [];
  let clock = Date.parse('2026-11-29T13:15:00.000Z'); // 22:15 JST (night quiet)
  const notify = makeProactiveSink(sent);

  // 1. Default nightBehavior ('defer') queues overnight pushes without losing them.
  const makeDeferred = () => createProactiveNotifier({
    notify,
    file,
    now: () => clock,
    mode: 'live',
    nightBehavior: 'defer',
    resolveCaller: acceptMonet,
  });
  let p = makeDeferred();
  const n1 = await p({ caller: MONET_CALLER, topic: 'session_result', subjectKey: 's1', title: '完了報告', body: 'Night作業1が完了しました。' });
  const n2 = await p({ caller: MONET_CALLER, topic: 'flow_blocked', subjectKey: 's2', title: '停止通知', body: 'フローが止まっています。' });
  assert.equal(n1.suppressed, true);
  assert.equal(n1.queued, true);
  assert.equal(n1.reason, 'night_quiet');
  assert.equal(n2.queued, true);
  assert.equal(sent.length, 0);

  // Flush before 07:00 JST still holds both.
  assert.deepEqual(await p.flush(), { flushed: 0, remaining: 2 });
  assert.equal(sent.length, 0);

  // At 07:00 JST across restart, flush delivers #1 immediately and keeps #2 until global cooldown clears.
  clock = Date.parse('2026-11-29T22:00:00.000Z'); // 07:00 JST
  p = makeDeferred();
  assert.deepEqual(await p.flush(), { flushed: 1, remaining: 1 });
  assert.equal(sent.length, 1);
  assert.equal(sent[0].body, 'Night作業1が完了しました。');

  // After 15m global cooldown, flush delivers #2.
  clock += 15 * 60_000;
  assert.deepEqual(await p.flush(), { flushed: 1, remaining: 0 });
  assert.equal(sent.length, 2);
  assert.equal(sent[1].body, 'フローが止まっています。');

  // 2. nightBehavior ('quiet') delivers passive Lock Screen notifications during night quiet.
  const quietSent = [];
  let qClock = Date.parse('2026-11-29T14:00:00.000Z'); // 23:00 JST
  const quietNotify = makeProactiveSink(quietSent);
  const qp = createProactiveNotifier({
    notify: quietNotify,
    file: join(dir, 'monet-proactive-quiet.json'),
    now: () => qClock,
    mode: 'live',
    nightBehavior: 'quiet',
    resolveCaller: acceptMonet,
  });
  const qr = await qp({ caller: MONET_CALLER, topic: 'session_result', subjectKey: 'q1', title: '夜間完了', body: '静かに完了をお知らせします。' });
  assert.equal(qr.sent, true);
  assert.equal(qr.suppressed, false);
  assert.equal(quietSent.length, 1);
  assert.equal(decode(quietSent[0]).lv, 'p');

  // 3. Env limit resolvers validate bounds and support disabling night quiet / tuning cooldowns.
  assert.deepEqual(resolveProactiveLimits({}), {});
  assert.deepEqual(
    resolveProactiveLimits({
      LAA_BRIDGE_PROACTIVE_MAX_PER_HOUR: '10',
      LAA_BRIDGE_PROACTIVE_GLOBAL_COOLDOWN_MS: '60000',
      LAA_BRIDGE_PROACTIVE_TOPIC_COOLDOWN_MS: '120000',
      LAA_BRIDGE_PROACTIVE_NIGHT_START_JST: '22',
      LAA_BRIDGE_PROACTIVE_NIGHT_END_JST: '22',
    }),
    {
      maxPerHour: 10,
      globalCooldownMs: 60000,
      topicCooldownMs: 120000,
      nightStartHourJst: 22,
      nightEndHourJst: 22,
    },
  );
  assert.equal(isJstNightQuiet(Date.parse('2026-11-29T14:00:00.000Z'), { nightStartHourJst: 22, nightEndHourJst: 22 }), false);
  assert.equal(resolveProactiveNightBehavior({ LAA_BRIDGE_PROACTIVE_NIGHT_BEHAVIOR: 'QUIET' }), 'quiet');
  assert.equal(resolveProactiveNightBehavior({ LAA_BRIDGE_PROACTIVE_NIGHT_BEHAVIOR: 'invalid' }), 'defer');
});

test('All Staff blocks routine TestFlight/Mac release notices and expires stale queued pushes without 2h+ replay', async (t) => {
  const dir = dirFor(t);
  const file = join(dir, 'owner-notifications.json');
  let clock = Date.parse('2026-12-13T05:00:00.000Z');
  let online = true;
  const sent = [];
  const notify = createOwnerNotifier({
    file,
    now: () => clock,
    stalePendingMs: 30 * 60_000,
    deliver: async (e) => {
      if (!online) return { delivered: false, reason: 'offline' };
      sent.push(e);
      return { delivered: true };
    },
  });

  // 1. Routine TestFlight/Mac release notices are rejected from All Staff at classifyAudience and notify egress.
  for (const rel of [
    { kind: 'all.staff', body: 'HortensiaのTestFlight版（2612131145）とMac版で配信を確認しました。' },
    { kind: 'staff.chat', allStaff: true, body: 'CampanulaのTestFlight版（2026121305）で配信を確認しました。' },
    { kind: 'all.staff', topic: 'release', body: '配信完了' },
    { kind: 'all.staff', dedupeKey: 'release:abc123', body: '配信完了' },
    { kind: 'all.staff', body: 'LAA 0.1.15 (2612131145) for iOS is now available to test.' },
  ]) {
    const res = classifyAudience(rel);
    assert.equal(res.notify, false, JSON.stringify(rel));
    assert.equal(res.reason, 'release_notice_disallowed_in_all_staff', JSON.stringify(rel));
  }
  // Routine channel (non-All-Staff) stays permitted under its own preference.
  assert.equal(classifyAudience({ kind: 'routine.report', body: 'HortensiaのTestFlight版（2612131145）とMac版で配信を確認しました。' }).notify, true);

  const blocked = await notify({
    kind: 'all.staff',
    title: '進展',
    body: 'HortensiaのTestFlight版（2612131145）とMac版で配信を確認しました。',
    deepLink: 'laa://chat/all-staff',
    dedupeKey: 'release:2612131145',
    meta: { allStaff: true, group: 'all-staff', topic: 'release' },
  });
  assert.deepEqual(blocked, { delivered: false, reason: 'blocked_by_policy' });
  assert.equal(sent.length, 0);

  // 2. Priority All Staff deliverable link (video / HP) and email alerts pass cleanly when fresh.
  const deliverable = await notify({
    kind: 'all.staff',
    title: '動画納品完了',
    body: 'PR動画の検証が完了しました。',
    deepLink: 'hortensia://drive?account=workspace&id=1cr1z44jWQ54OrTM5M5v0PMZ2LkIaYcWl&kind=file',
    dedupeKey: 'deliverable:video-1',
    occurredAt: clock - 5 * 60_000,
    meta: { allStaff: true, group: 'all-staff' },
  });
  assert.equal(deliverable.delivered, true);

  // 3. Stale All Staff event (>30m old at ingress) is refused instead of firing 2h+ late.
  const staleIngress = await notify({
    kind: 'all.staff',
    title: '遅延イベント',
    body: '2時間前の通知です。',
    deepLink: 'laa://chat/all-staff',
    dedupeKey: 'stale-ingress-1',
    occurredAt: clock - 2 * 3600_000,
    meta: { allStaff: true, group: 'all-staff' },
  });
  assert.deepEqual(staleIngress, { delivered: false, reason: 'stale_notification' });

  // 4. Queued All Staff notice expires after stalePendingMs (30m) on flush, while durable owner decisions survive.
  online = false;
  await notify({
    kind: 'all.staff',
    title: 'All Staff',
    body: '一時オフライン中の通知',
    deepLink: 'laa://chat/all-staff',
    dedupeKey: 'queued-ephemeral-1',
    meta: { allStaff: true, group: 'all-staff' },
  });
  await notify({
    kind: 'decision.new',
    title: '本人認証',
    body: 'パスキーの承認をお願いします。',
    deepLink: 'laa://work/decisions/dec_0123456789abcdef',
    dedupeKey: 'queued-decision-1',
    meta: { category: 'owner' },
  });
  // Inject a legacy queued release notice to verify flush drains it without replay.
  const raw = JSON.parse(readFileSync(file, 'utf8'));
  raw.pending['legacy-release'] = {
    event: {
      type: 'response.ready',
      event_id: 'laa-bridge:legacy-release',
      profile: 'laa-monet',
      session_id: 'laa-bridge:laa://chat/all-staff',
      title: '進展',
      body: 'HortensiaのTestFlight版（2612131145）とMac版で配信を確認しました。',
    },
    kind: 'all.staff',
    dedupeKey: 'release:legacy',
    queuedAt: clock,
  };
  writeFileSync(file, JSON.stringify(raw));

  // Advance 2 hours (120m > 30m stalePendingMs) and bring relay back online.
  clock += 2 * 3600_000;
  online = true;
  const beforeFlush = sent.length;
  await notify.flush();
  assert.equal(sent.length, beforeFlush + 1);
  assert.equal(sent.at(-1).title, '本人認証');
  assert.deepEqual(JSON.parse(readFileSync(file, 'utf8')).pending, {});
});

test('proactive deferred: cooldown items expire after cooldownDeferredMaxAgeMs (30m default), night_quiet retained 24h, same-topic non-night replaced', async (t) => {
  const dir = dirFor(t);
  assert.equal(DEFAULT_PROACTIVE_LIMITS.cooldownDeferredMaxAgeMs, 30 * 60_000);
  assert.equal(DEFAULT_PROACTIVE_LIMITS.deferredMaxAgeMs, 24 * 3600_000);

  // --- Cooldown deferred: same-topic replacement + hash dedupe + 30m expiry ---
  const file = join(dir, 'monet-proactive-cooldown.json');
  let clock = DAY_JST;
  const payloads = [];
  const notify = async (payload) => { payloads.push(payload); return { delivered: true }; };
  const p = createProactiveNotifier({ notify, file, now: () => clock, mode: 'live', resolveCaller: acceptMonet });
  const first = await p({ caller: MONET_CALLER, topic: 'health', subjectKey: 's1', title: 'Monetからのお知らせ', body: '水分補給の時間です。' });
  assert.equal(first.sent, true);
  clock += 5 * 60_000;
  const oldQueued = await p({ caller: MONET_CALLER, topic: 'health', subjectKey: 's2', title: '状態', body: '古い状態です。' });
  assert.equal(oldQueued.queued, true);
  assert.equal(oldQueued.reason, 'cooldown');
  let ledger = JSON.parse(readFileSync(file, 'utf8'));
  assert.equal(ledger.deferred.length, 1);
  assert.equal(ledger.deferred[0].body, '古い状態です。');
  const oldEnqueuedAt = ledger.deferred[0].enqueuedAt;

  // Newer same-topic snapshot replaces the older queued one (no FIFO pileup).
  clock += 1 * 60_000;
  const newEnqueuedAt = clock;
  const newer = await p({ caller: MONET_CALLER, topic: 'health', subjectKey: 's3', title: '状態', body: '新しい状態です。' });
  assert.equal(newer.queued, true);
  assert.equal(newer.reason, 'cooldown');
  ledger = JSON.parse(readFileSync(file, 'utf8'));
  assert.equal(ledger.deferred.length, 1);
  assert.equal(ledger.deferred[0].body, '新しい状態です。');
  assert.equal(ledger.deferred[0].enqueuedAt, newEnqueuedAt);
  assert.notEqual(ledger.deferred[0].enqueuedAt, oldEnqueuedAt);

  // Hash dedupe is preserved: resending the queued snapshot does not pile up or refresh it.
  clock += 1 * 60_000;
  const dupQueued = await p({ caller: MONET_CALLER, topic: 'health', subjectKey: 's3', title: '状態', body: '新しい状態です。' });
  assert.equal(dupQueued.queued, true);
  ledger = JSON.parse(readFileSync(file, 'utf8'));
  assert.equal(ledger.deferred.length, 1);
  assert.equal(ledger.deferred[0].enqueuedAt, newEnqueuedAt);

  // After 30m from enqueue the cooldown deferred item is pruned, not resent on flush.
  clock = newEnqueuedAt + 31 * 60_000;
  assert.deepEqual(await p.flush(), { flushed: 0, remaining: 0 });
  assert.equal(payloads.length, 1);
  assert.equal(JSON.parse(readFileSync(file, 'utf8')).deferred.length, 0);

  // --- Configurable cooldownDeferredMaxAgeMs ---
  const file2 = join(dir, 'monet-proactive-custom-age.json');
  let clock2 = DAY_JST;
  const payloads2 = [];
  const p2 = createProactiveNotifier({
    notify: async (payload) => { payloads2.push(payload); return { delivered: true }; },
    file: file2, now: () => clock2, mode: 'live', resolveCaller: acceptMonet,
    limits: { cooldownDeferredMaxAgeMs: 10 * 60_000 },
  });
  assert.equal((await p2({ caller: MONET_CALLER, topic: 'health', subjectKey: 'c1', title: 'Monetからのお知らせ', body: '水分補給の時間です。' })).sent, true);
  clock2 += 5 * 60_000;
  assert.equal((await p2({ caller: MONET_CALLER, topic: 'health', subjectKey: 'c2', title: '状態', body: '短い期限の状態です。' })).queued, true);
  clock2 += 11 * 60_000; // 11m after enqueue > custom 10m, though global cooldown has cleared
  assert.deepEqual(await p2.flush(), { flushed: 0, remaining: 0 });
  assert.equal(payloads2.length, 1);

  // --- night_quiet: retained well past 30m (24h window) and same-topic entries are NOT replaced ---
  const nightFile = join(dir, 'monet-proactive-night-age.json');
  const nightSent = [];
  let nClock = Date.parse('2026-11-29T13:15:00.000Z'); // 22:15 JST
  const np = createProactiveNotifier({
    notify: async (payload) => { nightSent.push(payload); return { delivered: true }; },
    file: nightFile, now: () => nClock, mode: 'live', nightBehavior: 'defer', resolveCaller: acceptMonet,
  });
  assert.equal((await np({ caller: MONET_CALLER, topic: 'session_result', subjectKey: 'n1', title: '完了報告', body: '夜の作業1が完了しました。' })).reason, 'night_quiet');
  assert.equal((await np({ caller: MONET_CALLER, topic: 'session_result', subjectKey: 'n2', title: '完了報告', body: '夜の作業2が完了しました。' })).reason, 'night_quiet');
  ledger = JSON.parse(readFileSync(nightFile, 'utf8'));
  assert.equal(ledger.deferred.length, 2);
  assert.deepEqual(ledger.deferred.map((e) => e.body), ['夜の作業1が完了しました。', '夜の作業2が完了しました。']);
  nClock += 2 * 3600_000; // 00:15 JST, >30m later but still night: retained, not pruned, not yet delivered
  assert.deepEqual(await np.flush(), { flushed: 0, remaining: 2 });
  nClock = Date.parse('2026-11-29T22:00:00.000Z'); // 07:00 JST next morning (~8h45 after enqueue)
  assert.deepEqual(await np.flush(), { flushed: 1, remaining: 1 });
  assert.equal(nightSent.at(-1).body, '夜の作業1が完了しました。');
  nClock += 30 * 60_000; // same topic: topic cooldown (30m), not just global (15m)
  assert.deepEqual(await np.flush(), { flushed: 1, remaining: 0 });
  assert.equal(nightSent.at(-1).body, '夜の作業2が完了しました。');
});

test('proactive deferred: occurredAt forwarded on flush (stale dropped, not restored) and night_quiet exempt via maxAgeMs through real owner notifier', async (t) => {
  const dir = dirFor(t);

  // --- Capture: immediate sends use occurredAt=time; cooldown flush uses enqueuedAt with no maxAgeMs override ---
  const file = join(dir, 'monet-proactive-occurred.json');
  let clock = DAY_JST;
  const payloads = [];
  const p = createProactiveNotifier({
    notify: async (payload) => { payloads.push(payload); return { delivered: true }; },
    file, now: () => clock, mode: 'live', resolveCaller: acceptMonet,
  });
  assert.equal((await p({ caller: MONET_CALLER, topic: 'alpha', subjectKey: 'a1', title: 'Monetからのお知らせ', body: '最初の通知です。' })).sent, true);
  assert.equal(payloads[0].occurredAt, DAY_JST);
  clock += 5 * 60_000;
  const deferredAt = clock;
  const dq = await p({ caller: MONET_CALLER, topic: 'beta', subjectKey: 'b1', title: 'Monetからのお知らせ', body: '繰延された通知です。' });
  assert.equal(dq.queued, true);
  assert.equal(dq.reason, 'cooldown');
  clock += 11 * 60_000; // global cooldown cleared, deferred age 11m < 30m
  assert.deepEqual(await p.flush(), { flushed: 1, remaining: 0 });
  const flushedPayload = payloads.at(-1);
  assert.equal(flushedPayload.body, '繰延された通知です。');
  assert.equal(flushedPayload.occurredAt, deferredAt);
  assert.equal(flushedPayload.maxAgeMs, undefined);

  // --- Stale rejection at delivery: dropped, not restored for retry ---
  const staleFile = join(dir, 'monet-proactive-stale.json');
  let sClock = DAY_JST;
  const stalePayloads = [];
  const sp = createProactiveNotifier({
    notify: async (payload) => {
      stalePayloads.push(payload);
      if (Number.isFinite(payload.occurredAt) && sClock - payload.occurredAt > 30 * 60_000) {
        return { delivered: false, reason: 'stale_notification' };
      }
      return { delivered: true };
    },
    file: staleFile, now: () => sClock, mode: 'live', resolveCaller: acceptMonet,
    // Keep prune from expiring it first so the occurredAt egress check is exercised.
    limits: { cooldownDeferredMaxAgeMs: 2 * 3600_000 },
  });
  assert.equal((await sp({ caller: MONET_CALLER, topic: 'alpha', subjectKey: 'sa1', title: 'Monetからのお知らせ', body: '最初の通知です。' })).sent, true);
  sClock += 5 * 60_000;
  const staleDeferredAt = sClock;
  assert.equal((await sp({ caller: MONET_CALLER, topic: 'beta', subjectKey: 'sb1', title: 'Monetからのお知らせ', body: '古くなった繰延です。' })).queued, true);
  sClock += 40 * 60_000; // 35m after enqueue
  assert.deepEqual(await sp.flush(), { flushed: 0, remaining: 0 });
  const staleAttempt = stalePayloads.at(-1);
  assert.equal(staleAttempt.body, '古くなった繰延です。');
  assert.equal(staleAttempt.occurredAt, staleDeferredAt);
  assert.deepEqual(await sp.flush(), { flushed: 0, remaining: 0 });
  assert.equal(stalePayloads.filter((x) => x.body === '古くなった繰延です。').length, 1);

  // --- Real owner notifier: fresh cooldown flush delivers, >30m cooldown deferred is not resent, night_quiet overnight still delivers ---
  const ownerFile = join(dir, 'owner-notifications-occurred.json');
  let oClock = DAY_JST;
  const delivered = [];
  const owner = createOwnerNotifier({
    file: ownerFile, now: () => oClock,
    deliver: async (e) => { delivered.push(e); return { delivered: true }; },
  });
  const freshFile = join(dir, 'monet-proactive-real-fresh.json');
  const fresh = createProactiveNotifier({ notify: owner, file: freshFile, now: () => oClock, mode: 'live', resolveCaller: acceptMonet });
  assert.equal((await fresh({ caller: MONET_CALLER, topic: 'quota_exhausted', subjectKey: 'q1', title: '定額利用枠の待機', body: '利用枠の待機を開始しました。' })).sent, true);
  oClock += 5 * 60_000;
  assert.equal((await fresh({ caller: MONET_CALLER, topic: 'quota_exhausted', subjectKey: 'q2', title: '定額利用枠の待機', body: '利用枠の状態が更新されました。' })).queued, true);
  oClock += 26 * 60_000; // topic cooldown cleared; deferred age 26m < 30m ephemeral window
  assert.deepEqual(await fresh.flush(), { flushed: 1, remaining: 0 });
  assert.equal(delivered.at(-1).body, '利用枠の状態が更新されました。');

  // >30m cooldown deferred: pruned / stale-rejected, never resent through the real egress.
  const staleRealFile = join(dir, 'monet-proactive-real-stale.json');
  let rClock = DAY_JST;
  const roClockOwner = createOwnerNotifier({
    file: join(dir, 'owner-notifications-real-stale.json'), now: () => rClock,
    deliver: async (e) => { delivered.push(e); return { delivered: true }; },
  });
  const staleReal = createProactiveNotifier({ notify: roClockOwner, file: staleRealFile, now: () => rClock, mode: 'live', resolveCaller: acceptMonet });
  const beforeStale = delivered.length;
  assert.equal((await staleReal({ caller: MONET_CALLER, topic: 'quota_exhausted', subjectKey: 'r1', title: '定額利用枠の待機', body: '利用枠の待機を開始しました。' })).sent, true);
  rClock += 5 * 60_000;
  assert.equal((await staleReal({ caller: MONET_CALLER, topic: 'quota_exhausted', subjectKey: 'r2', title: '定額利用枠の待機', body: '古い利用枠の状態です。' })).queued, true);
  rClock += 31 * 60_000; // deferred age 31m > 30m
  assert.deepEqual(await staleReal.flush(), { flushed: 0, remaining: 0 });
  assert.equal(delivered.length, beforeStale + 1);
  assert.equal(delivered.at(-1).body, '利用枠の待機を開始しました。');

  // night_quiet overnight: occurredAt is ~8h45 old at flush, but maxAgeMs=24h keeps it deliverable.
  const nightRealFile = join(dir, 'monet-proactive-real-night.json');
  let nClock = Date.parse('2026-11-29T13:15:00.000Z'); // 22:15 JST
  const nightOwner = createOwnerNotifier({
    file: join(dir, 'owner-notifications-real-night.json'), now: () => nClock,
    deliver: async (e) => { delivered.push(e); return { delivered: true }; },
  });
  const nightReal = createProactiveNotifier({ notify: nightOwner, file: nightRealFile, now: () => nClock, mode: 'live', nightBehavior: 'defer', resolveCaller: acceptMonet });
  const beforeNight = delivered.length;
  const nq = await nightReal({ caller: MONET_CALLER, topic: 'quota_exhausted', subjectKey: 'nq1', title: '定額利用枠の待機', body: '夜間の利用枠の状態です。' });
  assert.equal(nq.queued, true);
  assert.equal(nq.reason, 'night_quiet');
  nClock = Date.parse('2026-11-29T22:00:00.000Z'); // 07:00 JST
  assert.deepEqual(await nightReal.flush(), { flushed: 1, remaining: 0 });
  assert.equal(delivered.length, beforeNight + 1);
  assert.equal(delivered.at(-1).body, '夜間の利用枠の状態です。');
});

test('notify.flush preserves maxAgeMs on pending night_quiet retries within 30m queuedAt cap and drops when maxAgeMs or queuedAt cap is exceeded', async (t) => {
  const dir = dirFor(t);

  // (a) night_quiet flush hits transient relay failure at 07:00 JST -> retry at 07:10 JST succeeds (including across restart).
  const ownerFile = join(dir, 'owner-notifications-night-retry.json');
  const proactiveFile = join(dir, 'monet-proactive-night-retry.json');
  const enqueuedAt = Date.parse('2026-11-29T13:15:00.000Z'); // 22:15 JST
  let clock = enqueuedAt;
  let online = false;
  const delivered = [];
  const makeOwner = () => createOwnerNotifier({
    file: ownerFile,
    now: () => clock,
    deliver: async (e) => {
      if (!online) return { delivered: false, reason: 'offline' };
      delivered.push(e);
      return { delivered: true };
    },
  });
  const owner = makeOwner();
  const proactive = createProactiveNotifier({
    notify: owner,
    file: proactiveFile,
    now: () => clock,
    mode: 'live',
    nightBehavior: 'defer',
    resolveCaller: acceptMonet,
  });

  const nq = await proactive({
    caller: MONET_CALLER,
    topic: 'quota_exhausted',
    subjectKey: 'nq-retry-1',
    title: '定額利用枠の待機',
    body: '夜間の利用枠通知（一時障害後に再送）です。',
  });
  assert.equal(nq.queued, true);
  assert.equal(nq.reason, 'night_quiet');

  const flushAt = Date.parse('2026-11-29T22:00:00.000Z'); // 07:00 JST (~8h45m after enqueue)
  clock = flushAt;
  assert.deepEqual(await proactive.flush(), { flushed: 1, remaining: 0 });
  assert.equal(delivered.length, 0);

  // Verify maxAgeMs and occurredAt were persisted on s.pending[key].
  const persistedPending = Object.values(JSON.parse(readFileSync(ownerFile, 'utf8')).pending);
  assert.equal(persistedPending.length, 1);
  assert.equal(persistedPending[0].queuedAt, flushAt);
  assert.equal(persistedPending[0].occurredAt, enqueuedAt);
  assert.equal(persistedPending[0].maxAgeMs, DEFAULT_PROACTIVE_LIMITS.deferredMaxAgeMs);

  // Advance 10m (queuedAt age 10m <= 30m, occurredAt age ~8h55m > 30m stalePendingMs but <= 24h maxAgeMs).
  clock = flushAt + 10 * 60_000;
  online = true;
  const ownerRestarted = makeOwner();
  await ownerRestarted.flush();
  assert.equal(delivered.length, 1);
  assert.equal(delivered[0].body, '夜間の利用枠通知（一時障害後に再送）です。');
  assert.deepEqual(JSON.parse(readFileSync(ownerFile, 'utf8')).pending, {});

  // Preserved 30m queuedAt cap: if relay stays down >30m after flush, night_quiet pending row is dropped to prevent infinite retries.
  const capOwnerFile = join(dir, 'owner-notifications-night-cap.json');
  const capProactiveFile = join(dir, 'monet-proactive-night-cap.json');
  let capClock = enqueuedAt;
  let capOnline = false;
  const capDelivered = [];
  const capOwner = createOwnerNotifier({
    file: capOwnerFile,
    now: () => capClock,
    deliver: async (e) => {
      if (!capOnline) return { delivered: false, reason: 'offline' };
      capDelivered.push(e);
      return { delivered: true };
    },
  });
  const capProactive = createProactiveNotifier({
    notify: capOwner,
    file: capProactiveFile,
    now: () => capClock,
    mode: 'live',
    nightBehavior: 'defer',
    resolveCaller: acceptMonet,
  });
  assert.equal((await capProactive({
    caller: MONET_CALLER,
    topic: 'quota_exhausted',
    subjectKey: 'nq-cap-1',
    title: '定額利用枠の待機',
    body: '30分超過で破棄される夜間通知です。',
  })).reason, 'night_quiet');
  capClock = flushAt; // 07:00 JST
  assert.deepEqual(await capProactive.flush(), { flushed: 1, remaining: 0 });
  assert.equal(Object.keys(JSON.parse(readFileSync(capOwnerFile, 'utf8')).pending).length, 1);
  capClock = flushAt + 31 * 60_000; // queuedAt age 31m > 30m stalePendingMs (occurredAt age ~9h16m < 24h)
  capOnline = true;
  await capOwner.flush();
  assert.equal(capDelivered.length, 0);
  assert.deepEqual(JSON.parse(readFileSync(capOwnerFile, 'utf8')).pending, {});

  // (b) Drop when maxAgeMs is exceeded on flush even if queuedAt is still within 30m.
  const maxAgeOwnerFile = join(dir, 'owner-notifications-maxage-drop.json');
  const maxAgeProactiveFile = join(dir, 'monet-proactive-maxage-drop.json');
  let maxClock = enqueuedAt; // 2026-11-29 22:15 JST
  let maxOnline = false;
  const maxDelivered = [];
  const maxOwner = createOwnerNotifier({
    file: maxAgeOwnerFile,
    now: () => maxClock,
    deliver: async (e) => {
      if (!maxOnline) return { delivered: false, reason: 'offline' };
      maxDelivered.push(e);
      return { delivered: true };
    },
  });
  const maxProactive = createProactiveNotifier({
    notify: maxOwner,
    file: maxAgeProactiveFile,
    now: () => maxClock,
    mode: 'live',
    nightBehavior: 'defer',
    resolveCaller: acceptMonet,
  });
  assert.equal((await maxProactive({
    caller: MONET_CALLER,
    topic: 'quota_exhausted',
    subjectKey: 'nq-maxage-1',
    title: '定額利用枠の待機',
    body: '24時間超過で破棄される夜間通知です。',
  })).reason, 'night_quiet');
  // Flush at next day 21:55 JST (daytime JST, occurredAt age 23h40m < 24h) while relay is offline.
  maxClock = enqueuedAt + (23 * 60 + 40) * 60_000;
  assert.deepEqual(await maxProactive.flush(), { flushed: 1, remaining: 0 });
  assert.equal(Object.keys(JSON.parse(readFileSync(maxAgeOwnerFile, 'utf8')).pending).length, 1);
  // Advance 25m: queuedAt age 25m <= 30m, but occurredAt age 24h05m > 24h maxAgeMs -> dropped.
  maxClock += 25 * 60_000;
  maxOnline = true;
  await maxOwner.flush();
  assert.equal(maxDelivered.length, 0);
  assert.deepEqual(JSON.parse(readFileSync(maxAgeOwnerFile, 'utf8')).pending, {});

  // Fallback to stalePendingMs when maxAgeMs is unset (and custom short maxAgeMs drop).
  const fallbackFile = join(dir, 'owner-notifications-fallback.json');
  let fbClock = DAY_JST;
  let fbOnline = false;
  const fbDelivered = [];
  const fbOwner = createOwnerNotifier({
    file: fallbackFile,
    now: () => fbClock,
    stalePendingMs: 30 * 60_000,
    deliver: async (e) => {
      if (!fbOnline) return { delivered: false, reason: 'offline' };
      fbDelivered.push(e);
      return { delivered: true };
    },
  });
  // Unset maxAgeMs: occurredAt 20m old at queue time -> after 11m queuedAt=11m<=30m, occurredAt=31m>stalePendingMs -> dropped.
  const qUnset = await fbOwner({
    kind: 'all.staff',
    title: 'All Staff',
    body: 'maxAgeMs未指定の通知です。',
    deepLink: 'laa://chat/all-staff',
    dedupeKey: 'unset-maxage-1',
    occurredAt: fbClock - 20 * 60_000,
    meta: { allStaff: true, group: 'all-staff' },
  });
  assert.equal(qUnset.queued, true);
  // Explicit short maxAgeMs (10m < 30m stalePendingMs): occurredAt=now -> after 11m queuedAt=11m<=30m, occurredAt=11m>10m -> dropped.
  const qShort = await fbOwner({
    kind: 'all.staff',
    title: 'All Staff',
    body: '短いmaxAgeMsの通知です。',
    deepLink: 'laa://chat/all-staff',
    dedupeKey: 'short-maxage-1',
    occurredAt: fbClock,
    maxAgeMs: 10 * 60_000,
    meta: { allStaff: true, group: 'all-staff' },
  });
  assert.equal(qShort.queued, true);
  const pendingByDedupe = Object.fromEntries(
    Object.values(JSON.parse(readFileSync(fallbackFile, 'utf8')).pending).map((row) => [row.dedupeKey, row]),
  );
  assert.equal(pendingByDedupe['unset-maxage-1'].maxAgeMs, undefined);
  assert.equal(pendingByDedupe['short-maxage-1'].maxAgeMs, 10 * 60_000);

  fbClock += 11 * 60_000;
  fbOnline = true;
  await fbOwner.flush();
  assert.equal(fbDelivered.length, 0);
  assert.deepEqual(JSON.parse(readFileSync(fallbackFile, 'utf8')).pending, {});
});

test('mayDeliverDecisionNotice decodes link fragment metadata and honors audienceMeta while keeping strict decision and policy blocking', (t) => {
  const dir = dirFor(t);
  const store = createDecisionStore({ dir, now: () => DAY_JST });
  const openOwner = store.add({
    title: '本人認証',
    summary: '確認',
    options: [{ label: '承認' }, { label: '見送り' }],
    impact: '【必ず社長：本人認証】確認',
    requestId: 'req-meta-open',
  }).decision;
  const delegable = store.add({
    title: '通常判断',
    summary: '確認',
    options: [{ label: 'A' }, { label: 'B' }],
    impact: '【任せられる】確認',
    requestId: 'req-meta-delegable',
  }).decision;
  const failedOwner = store.add({
    title: '再送判断',
    summary: '確認',
    options: [{ label: 'A' }, { label: 'B' }],
    impact: '【必ず社長：本人認証】確認',
    source: { sessionId: 'ses_0123456789abcdef', paseoAgentId: 'agent-meta-1' },
    requestId: 'req-meta-failed',
  }).decision;
  const reserved = store.reserve(failedOwner.id, 'dev_1', { optionIndex: 0, requestId: 'ans-meta-1' });
  store.settle(failedOwner.id, reserved.decision.delivery.messageId, 'failed', 'paseo_unavailable');

  // Allowed monet.proactive topics encoded in the link fragment pass without 4th arg.
  for (const topic of ['owner_decision_stale', 'quota_exhausted', 'missed_execution']) {
    const link = encodeNotificationSessionId('laa://chat/all-staff', 'monet.proactive', { topic });
    assert.equal(mayDeliverDecisionNotice('monet.proactive', link, store), true, `allowed proactive topic ${topic}`);
  }
  // Allowed monet.proactive legacy fallback (no fragment) passes when audienceMeta provides topic.
  assert.equal(
    mayDeliverDecisionNotice('monet.proactive', 'laa-bridge:laa://chat/all-staff', store, { topic: 'quota_exhausted' }),
    true,
  );
  // Disallowed / missing monet.proactive topics remain blocked.
  assert.equal(
    mayDeliverDecisionNotice('monet.proactive', encodeNotificationSessionId('laa://chat/all-staff', 'monet.proactive', { topic: 'health' }), store),
    false,
  );
  assert.equal(
    mayDeliverDecisionNotice('monet.proactive', encodeNotificationSessionId('laa://chat/all-staff', 'monet.proactive', {}), store),
    false,
  );
  assert.equal(mayDeliverDecisionNotice('monet.proactive', 'laa-bridge:laa://chat/all-staff', store), false);

  // Allowed all-staff staff.chat passes via allStaff:true or group:'all-staff' in fragment or audienceMeta.
  assert.equal(
    mayDeliverDecisionNotice('staff.chat', encodeNotificationSessionId('laa://chat/all-staff', 'staff.chat', { allStaff: true }), store),
    true,
  );
  assert.equal(
    mayDeliverDecisionNotice('staff.chat', encodeNotificationSessionId('laa://chat/all-staff', 'staff.chat', { group: 'all-staff' }), store),
    true,
  );
  assert.equal(
    mayDeliverDecisionNotice('staff.chat', 'laa-bridge:laa://chat/all-staff', store, { allStaff: true }),
    true,
  );
  // 1:1 staff.chat and release notices in All Staff remain blocked.
  assert.equal(
    mayDeliverDecisionNotice('staff.chat', encodeNotificationSessionId('laa://chat/cto', 'staff.chat', { group: 'cto' }), store),
    false,
  );
  assert.equal(mayDeliverDecisionNotice('staff.chat', 'laa-bridge:laa://chat/cto', store), false);
  assert.equal(
    mayDeliverDecisionNotice('staff.chat', encodeNotificationSessionId('laa://chat/all-staff', 'staff.chat', { allStaff: true, topic: 'release' }), store),
    false,
  );
  assert.equal(
    mayDeliverDecisionNotice('staff.chat', encodeNotificationSessionId('laa://chat/all-staff', 'staff.chat', { allStaff: true }), store, {
      allStaff: true,
      body: 'HortensiaのTestFlight版（2612131145）とMac版で配信を確認しました。',
    }),
    false,
  );

  // Disallowed kinds and invalid/non-owner/non-open decisions remain blocked.
  assert.equal(mayDeliverDecisionNotice('session.finished', 'laa-bridge:laa://work/sessions/ses_1', store), false);
  assert.equal(mayDeliverDecisionNotice('monet.inbox', 'laa-bridge:laa://work', store), false);
  assert.equal(mayDeliverDecisionNotice('decision.opened', `laa-bridge:laa://work/decisions/${openOwner.id}`, store), false);
  assert.equal(mayDeliverDecisionNotice('decision.new', 'laa-bridge:laa://work/decisions/not-valid', store), false);
  assert.equal(mayDeliverDecisionNotice('decision.new', 'laa-bridge:laa://work/decisions/dec_0000000000000000', store), false);
  assert.equal(mayDeliverDecisionNotice('decision.new', `laa-bridge:laa://work/decisions/${delegable.id}`, store), false);
  assert.equal(mayDeliverDecisionNotice('decision.new', `laa-bridge:laa://work/decisions/${openOwner.id}`, store), true);
  assert.equal(mayDeliverDecisionNotice('decision.failed', `laa-bridge:laa://work/decisions/${failedOwner.id}`, store), true);
  assert.equal(mayDeliverDecisionNotice('decision.new', `laa-bridge:laa://work/decisions/${failedOwner.id}`, store), false);
});

test('routes/index.mjs 30s owner notification flush retains and resends permitted monet.proactive (night_quiet/retry) and all-staff staff.chat while blocking disallowed kinds, topics, and invalid decisions', async (t) => {
  const dir = dirFor(t);
  const stateDir = join(dir, 'state');
  const notifyFile = join(stateDir, 'owner-notifications.json');
  let clock = DAY_JST; // 2026-11-29 10:00 JST
  const now = () => clock;
  const store = createStore({ dir: stateDir, idempotencyRetentionMs: 60_000, now });
  const decisionStore = createDecisionStore({ dir: stateDir, now });

  const openOwner = decisionStore.add({
    title: '承認確認',
    summary: 'パスキー承認をお願いします',
    options: [{ label: '承認' }, { label: '見送り' }],
    impact: '【必ず社長：本人認証】確認',
    requestId: 'req-flush-open',
  }).decision;
  // Prevent startup decisions.sync() from enqueueing a second duplicate row for openOwner.
  decisionStore.markNotification(openOwner.id, 'new');
  const delegable = decisionStore.add({
    title: '代理可能',
    summary: 'Monet判断',
    options: [{ label: 'A' }, { label: 'B' }],
    impact: '【任せられる】確認',
    requestId: 'req-flush-delegable',
  }).decision;
  const answeredOwner = decisionStore.add({
    title: '回答済み',
    summary: '既に回答済み',
    options: [{ label: 'A' }, { label: 'B' }],
    impact: '【必ず社長：本人認証】確認',
    requestId: 'req-flush-answered',
  }).decision;
  decisionStore.reserve(answeredOwner.id, 'dev_1', { optionIndex: 0, requestId: 'ans-flush-1' });

  let online = false;
  const sent = [];
  const notify = createOwnerNotifier({
    file: notifyFile,
    now,
    deliver: async (event) => {
      if (!online) return { delivered: false, reason: 'offline' };
      sent.push(event);
      return { delivered: true };
    },
  });

  // 1. Queue night_quiet deferred monet.proactive (deliverAfter 10m in the future).
  const deliverAfter = clock + 10 * 60_000;
  const deferredProactive = await notify({
    kind: 'monet.proactive',
    title: '定額利用枠の待機',
    body: '翌朝に再開状況を共有します。',
    deepLink: 'laa://chat/all-staff',
    dedupeKey: 'flush-proactive-night-quiet',
    meta: { topic: 'quota_exhausted' },
    deliverAfter,
  });
  assert.equal(deferredProactive.queued, true);
  assert.equal(deferredProactive.deferred, true);
  assert.equal(deferredProactive.reason, 'night_quiet');

  // 2. Queue retry monet.proactive (offline), all-staff staff.chat (allStaff:true & group:'all-staff'),
  //    an overlong legacy-fallback all-staff staff.chat (no #fragment), and a valid open owner decision.
  assert.equal((await notify({
    kind: 'monet.proactive',
    title: '判断待ちの滞留',
    body: '確認が必要な判断が残っています。',
    deepLink: 'laa://chat/all-staff',
    dedupeKey: 'flush-proactive-retry',
    meta: { topic: 'owner_decision_stale' },
  })).queued, true);
  assert.equal((await notify({
    kind: 'staff.chat',
    title: 'All Staff',
    body: 'allStaffフラグの再送テストです。',
    deepLink: 'laa://chat/all-staff',
    dedupeKey: 'flush-staff-allstaff',
    meta: { allStaff: true },
  })).queued, true);
  assert.equal((await notify({
    kind: 'staff.chat',
    title: 'All Staff',
    body: 'group指定の再送テストです。',
    deepLink: 'laa://chat/all-staff',
    dedupeKey: 'flush-staff-group',
    meta: { group: 'all-staff' },
  })).queued, true);
  assert.equal((await notify({
    kind: 'staff.chat',
    title: 'All Staff',
    body: '長大リンクのレガシー再送テストです。',
    deepLink: `laa://chat/all-staff?p=${'x'.repeat(350)}`,
    dedupeKey: 'flush-staff-legacy-fallback',
    meta: { allStaff: true, extra: 'y'.repeat(200) },
  })).queued, true);
  assert.equal((await notify({
    kind: 'decision.new',
    title: '判断: 承認確認',
    body: 'パスキー承認をお願いします',
    deepLink: `laa://work/decisions/${openOwner.id}`,
    dedupeKey: 'flush-decision-open-owner',
    meta: { id: openOwner.id, category: 'owner' },
  })).queued, true);

  // 3. Seed disallowed / invalid pending rows directly (as if from an older/bypassed producer).
  const seeded = JSON.parse(readFileSync(notifyFile, 'utf8'));
  const legacyFallbackRow = Object.values(seeded.pending).find((row) => row.dedupeKey === 'flush-staff-legacy-fallback');
  assert.ok(legacyFallbackRow && !legacyFallbackRow.event.session_id.includes('#'), 'overlong staff.chat falls back to fragment-less session_id');
  const legacyPending = (key, kind, deepLink, meta, title = '題', body = '本文') => {
    seeded.pending[key] = {
      event: {
        type: 'response.ready',
        event_id: `laa-bridge:${key}`,
        profile: 'laa-monet',
        session_id: encodeNotificationSessionId(deepLink, kind, meta),
        title,
        body,
      },
      kind,
      dedupeKey: key,
      ...(meta?.topic ? { topic: meta.topic } : {}),
      ...(meta?.category ? { category: meta.category } : {}),
      ...(meta?.allStaff === true ? { allStaff: true } : {}),
      ...(meta?.group ? { group: meta.group } : {}),
      queuedAt: clock,
    };
  };
  legacyPending('bad-proactive-topic', 'monet.proactive', 'laa://chat/all-staff', { topic: 'health' });
  legacyPending('bad-proactive-no-topic', 'monet.proactive', 'laa://chat/all-staff', {});
  legacyPending('bad-staff-1on1', 'staff.chat', 'laa://chat/cto', { group: 'cto' });
  legacyPending('bad-staff-release', 'staff.chat', 'laa://chat/all-staff', { allStaff: true }, 'All Staff', 'HortensiaのTestFlight版（2612131145）とMac版で配信を確認しました。');
  legacyPending('bad-session-finished', 'session.finished', 'laa://work/sessions/ses_1', {});
  legacyPending('bad-decision-404', 'decision.new', 'laa://work/decisions/dec_0000000000000000', { category: 'owner' });
  legacyPending('bad-decision-delegable', 'decision.new', `laa://work/decisions/${delegable.id}`, { category: 'owner' });
  legacyPending('bad-decision-answered', 'decision.new', `laa://work/decisions/${answeredOwner.id}`, { category: 'owner' });
  legacyPending('bad-decision-malformed', 'decision.new', 'laa://work/decisions/not-an-id', { category: 'owner' });
  writeFileSync(notifyFile, JSON.stringify(seeded));

  const cleanups = [];
  t.after(() => { for (const fn of cleanups) fn(); });

  let flushPasses = 0;
  let waitResolve = null;
  const waitForFlushPass = (target) => new Promise((resolve, reject) => {
    if (flushPasses >= target) return resolve();
    const timer = setTimeout(() => reject(new Error(`timed out waiting for flush pass ${target} (got ${flushPasses})`)), 2_000);
    waitResolve = () => {
      if (flushPasses >= target) {
        clearTimeout(timer);
        waitResolve = null;
        resolve();
      }
    };
  });

  // Mount the real routes/index.mjs live loop with a short interval to exercise the exact 30s flush callback.
  businessRoutes({
    store,
    now,
    options: {
      sessions: {
        live: true,
        daemon: { list: async () => [], workspacePins: async () => [] },
        options: { read: () => ({ providers: [], defaults: {} }) },
        notify,
        flushOwnerNotifications: async (mayDeliver) => {
          await notify.flush(mayDeliver);
          flushPasses += 1;
          waitResolve?.();
        },
        ownerNotificationFlushIntervalMs: 15,
        registerCleanup: (fn) => cleanups.push(fn),
      },
      decisions: { store: decisionStore, notify, immediateSync: false },
      monet: { notify, proactiveMode: 'off' },
      flow: { live: false, onMonetEvent: null, verifyGate: null },
      personalAlerts: { autoStart: false, watcher: { status: () => ({ ok: true }), list: () => [], poll: async () => ({}) } },
      calendar: { service: { list: async () => ({ items: [] }) }, remindersEnabled: false },
      linearOwnerTasks: { source: { listOwnerTasks: async () => [] }, dispatch: { tick: async () => {} } },
      studio: { backend: { snapshot: async () => ({ projects: [] }) } },
      workspaces: { roots: [join(dir, 'workspaces')] },
      routines: { read: async () => ({ data: [] }) },
      usage: { capacitySource: { read: () => [], close() {} } },
      geminiWeb: { geminiStateDir: join(dir, 'gemini-task-state') },
      payments: { readLedgerContracts: async () => ({ ratesDate: null, contracts: [] }) },
      ownerRoutines: { habitsFile: join(dir, 'owner-habits.yaml') },
      ownerGoals: { planFile: join(dir, 'owner-plan.yaml'), habitsFile: join(dir, 'owner-habits.yaml'), skillsFile: join(dir, 'owner-skills.yaml') },
      business: { policyPath: join(dir, 'business-policy.json') },
      staff: { path: join(dir, 'roster.yaml') },
      calls: { file: join(dir, 'staff-call-engine.json'), hermesEnvFile: join(dir, 'hermes-personal.env.tpl') },
      campaigns: { command: [process.execPath, '-e', 'process.exit(1)'] },
      brain: { vaultRoot: join(dir, 'brain'), policyFile: join(dir, 'brain-policy.yaml') },
      search: { hqRoot: join(dir, 'hq') },
    },
  });

  // Pass 1 (still offline, before deliverAfter): disallowed/invalid rows are discarded,
  // while all 6 permitted queued notices (including night_quiet deferred proactive) survive.
  await waitForFlushPass(1);
  assert.equal(sent.length, 0);
  const remainingAfterOfflinePass = Object.values(JSON.parse(readFileSync(notifyFile, 'utf8')).pending)
    .map((row) => row.dedupeKey)
    .sort();
  assert.deepEqual(remainingAfterOfflinePass, [
    'flush-decision-open-owner',
    'flush-proactive-night-quiet',
    'flush-proactive-retry',
    'flush-staff-allstaff',
    'flush-staff-group',
    'flush-staff-legacy-fallback',
  ]);

  // Pass 2 (back online, still before deliverAfter): the 5 immediate retry items deliver,
  // while the night_quiet deferred monet.proactive remains queued until deliverAfter.
  online = true;
  await waitForFlushPass(flushPasses + 2);
  const deliveredBodiesBeforeMorning = sent.map((e) => e.body).sort();
  assert.deepEqual(deliveredBodiesBeforeMorning, [
    'allStaffフラグの再送テストです。',
    'group指定の再送テストです。',
    'パスキー承認をお願いします',
    '確認が必要な判断が残っています。',
    '長大リンクのレガシー再送テストです。',
  ]);
  const remainingBeforeMorning = Object.values(JSON.parse(readFileSync(notifyFile, 'utf8')).pending)
    .map((row) => row.dedupeKey);
  assert.deepEqual(remainingBeforeMorning, ['flush-proactive-night-quiet']);

  // Pass 3 (advance clock past deliverAfter): night_quiet deferred monet.proactive delivers and pending empties.
  clock = deliverAfter + 1_000;
  await waitForFlushPass(flushPasses + 2);
  assert.equal(sent.length, 6);
  assert.equal(sent.at(-1).body, '翌朝に再開状況を共有します。');
  assert.deepEqual(JSON.parse(readFileSync(notifyFile, 'utf8')).pending, {});
});
