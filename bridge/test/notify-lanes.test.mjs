// Fixed 5-category notification allowlist (owner directive 2026-12-07):
// ONLY (1) All Staff, (2) Routine (定期実行), (3) Decision Board (判断ボード),
// (4) Calendar Events (カレンダー予定), (5) Atelier Deliverable Completion (Atelier依頼完成).
import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createOwnerNotifier } from '../src/notify/index.mjs';
import { createNotificationPreferences, DEFAULT_KINDS, notificationLevel } from '../src/notify/preferences.mjs';

const dirFor = (t) => { const dir = mkdtempSync(join(tmpdir(), 'laa-lanes-')); t.after(() => rmSync(dir, { recursive: true, force: true })); return dir; };
const decode = (e) => JSON.parse(Buffer.from(e.session_id.split('#')[1], 'base64url').toString());
const allStaff = (dedupeKey = 'as-1') => ({ kind: 'all.staff', title: 'All Staff', body: '確認しました。', deepLink: 'laa://chat/all-staff', dedupeKey });
const routine = (dedupeKey = 'rt-1') => ({ kind: 'routine.report', title: '定期実行', body: '要確認があります。', deepLink: 'laa://chat/laa-monet', dedupeKey });
const calendar = (dedupeKey = 'cal-1') => ({ kind: 'calendar', title: '予定', body: '10分後に開始します。', deepLink: 'laa://today', dedupeKey });
const atelier = (dedupeKey = 'at-1') => ({ kind: 'atelier.completed', title: 'Atelier依頼が完成しました', body: '納品物を確認できます。', deepLink: 'laa://assets', dedupeKey });
const finished = (dedupeKey = 'fin') => ({ kind: 'session.finished', title: '終了', body: '本文', deepLink: 'laa://work/sessions/ses_1', dedupeKey });
const report = (requestId = 'req_1', projectId = 'prj_1') => ({ kind: 'monet.report', title: '要件が完了しました', body: '確認済みです。',
  deepLink: `laa://work/projects/${projectId}`, dedupeKey: `monet.report:${projectId}:${requestId}`, meta: { projectId, requestId } });

test('fresh defaults: 4 real-time owner categories are alert; routine defaults off (quiet archive-only); legacy/other kinds are off', (t) => {
  const prefs = createNotificationPreferences({ file: join(dirFor(t), 'p.json') });
  assert.deepEqual(prefs.get().kinds, {
    all_staff: 'alert',
    routine: 'off',
    decision: 'alert',
    calendar: 'alert',
    atelier: 'alert',
  });
  for (const kind of ['all.staff', 'all_staff', 'decision.new', 'decision.failed', 'calendar', 'atelier.completed']) {
    assert.equal(notificationLevel(kind, prefs), 'alert', kind);
  }
  for (const kind of ['routine.report', 'routine']) {
    assert.equal(notificationLevel(kind, prefs), 'off', kind);
  }
  assert.equal(notificationLevel('monet.proactive', prefs, 'quota_exhausted'), 'alert');
  assert.equal(notificationLevel('monet.proactive', prefs, 'missed_execution'), 'alert');
  assert.equal(notificationLevel('monet.proactive', prefs, 'owner_decision_stale'), 'alert');
  assert.equal(notificationLevel('monet.proactive', prefs, 'owner_decision_new'), 'off');
  for (const kind of ['session.finished', 'session.error', 'monet.report', 'monet.proactive', 'staff.message', 'task', 'unknown.kind']) {
    assert.equal(notificationLevel(kind, prefs), 'off', kind);
  }
});

test('updates store only explicit allowlisted kinds; absent kinds follow DEFAULT_KINDS', (t) => {
  const file = join(dirFor(t), 'p.json');
  const prefs = createNotificationPreferences({ file, now: () => 1000 });
  prefs.update({ kinds: { calendar: 'quiet' } });
  assert.deepEqual(JSON.parse(readFileSync(file, 'utf8')).kinds, { calendar: 'quiet' });
  assert.deepEqual(prefs.get().kinds, { ...DEFAULT_KINDS, calendar: 'quiet' });
});

test('owner can configure alert/quiet/off for 4 mutable categories; decision stays unmutable; removed legacy keys rejected', (t) => {
  const prefs = createNotificationPreferences({ file: join(dirFor(t), 'p.json') });
  for (const kind of ['all_staff', 'routine', 'calendar', 'atelier']) {
    for (const level of ['alert', 'quiet', 'off']) {
      prefs.update({ kinds: { [kind]: level } });
      assert.equal(prefs.get().kinds[kind], level, `${kind}=${level}`);
    }
  }
  assert.throws(() => prefs.update({ kinds: { decision: 'off' } }));
  for (const removed of ['task', 'staff', 'report', 'proactive', 'finished', 'error', 'question', 'approval']) {
    assert.throws(() => prefs.update({ kinds: { [removed]: 'alert' } }), removed);
  }
});

test('legacy preference files strip removed keys cleanly while preserving decision and calendar', (t) => {
  const dir = dirFor(t);
  const legacyKinds = { decision: 'alert', question: 'alert', approval: 'alert', error: 'alert', finished: 'quiet', task: 'alert', calendar: 'quiet', report: 'off', proactive: 'alert', staff: 'alert' };
  const file = join(dir, 'legacy.json');
  writeFileSync(file, JSON.stringify({ schema: 1, kinds: legacyKinds, updatedAt: '2026-11-20T00:00:00.000Z', updatedBy: 'owner' }));
  const prefs = createNotificationPreferences({ file, now: () => 2000 });
  assert.deepEqual(prefs.get().kinds, {
    all_staff: 'alert',
    routine: 'off',
    decision: 'alert',
    calendar: 'quiet',
    atelier: 'alert',
  });
  prefs.update({ kinds: { atelier: 'quiet' } });
  const stored = JSON.parse(readFileSync(file, 'utf8')).kinds;
  assert.deepEqual(stored, { decision: 'alert', calendar: 'quiet', atelier: 'quiet' });
});

test('strict 5-category allowlist: all 5 categories deliver; legacy/internal kinds blocked by policy', async (t) => {
  const dir = dirFor(t), sent = [];
  const notify = createOwnerNotifier({ file: join(dir, 'n.json'), deliver: async (e) => { sent.push(e); return { delivered: true }; } });
  for (const blocked of [
    finished(),
    { ...finished('err'), kind: 'session.error' },
    report(),
    { kind: 'monet.proactive', title: '共有', body: '確認しました。', deepLink: 'laa://drive?id=folder123', dedupeKey: 'p1' },
    { kind: 'task', title: 'タスク', body: '本文', deepLink: 'laa://work', dedupeKey: 't1' },
    { kind: 'staff.message', title: 'Ada', body: '個別チャット', deepLink: 'laa://chat/laa-cto', dedupeKey: 'sm1' },
    { kind: 'staff.chat', title: 'Ada', body: '個別チャット', deepLink: 'laa://chat/laa-cto', dedupeKey: 'sc1' },
  ]) {
    assert.equal((await notify(blocked)).reason, 'blocked_by_policy', blocked.kind);
  }
  assert.equal((await notify(allStaff())).delivered, true);
  assert.equal((await notify({ kind: 'staff.chat', title: 'All Staff', body: '全体チャット', deepLink: 'laa://chat/all-staff', dedupeKey: 'sc-all', meta: { allStaff: true } })).delivered, true);
  assert.equal((await notify(routine())).reason, 'muted');
  assert.equal((await notify({ kind: 'decision.new', title: '判断', body: '確認してください', deepLink: 'laa://work/decisions/dec_0123456789abcdef', dedupeKey: 'dec-1', meta: { category: 'owner' } })).delivered, true);
  assert.equal((await notify(calendar())).delivered, true);
  assert.equal((await notify(atelier())).delivered, true);
  assert.equal((await notify({ kind: 'all.staff', title: 'All Staff', body: '確認', deepLink: 'hortensia://drive?account=workspace&id=1cr1z44jWQ54OrTM5M5v0PMZ2LkIaYcWl&kind=file', dedupeKey: 'drive-deeplink' })).delivered, true);
  assert.equal((await notify({ kind: 'all.staff', title: 'All Staff', body: '確認', deepLink: 'hortensia://unknown/path', dedupeKey: 'bad-hortensia-host' })).reason, 'invalid_notification');
  assert.deepEqual(sent.map((e) => decode(e).k), ['all.staff', 'staff.chat', 'decision.new', 'calendar', 'atelier.completed', 'all.staff']);
  // Explicit owner opt-in enables routine pushes when desired.
  const optInPrefs = createNotificationPreferences({ file: join(dir, 'optin-prefs.json') });
  optInPrefs.update({ kinds: { routine: 'alert' } });
  const optInNotify = createOwnerNotifier({ file: join(dir, 'n-optin.json'), preferences: optInPrefs, deliver: async (e) => { sent.push(e); return { delivered: true }; } });
  assert.equal((await optInNotify(routine('rt-optin'))).delivered, true);
});

test('dedupe survives restarts and failed delivery is retried cleanly; muting an allowlisted kind suppresses delivery', async (t) => {
  const dir = dirFor(t), file = join(dir, 'n.json');
  let ok = false, attempts = 0;
  const notify = createOwnerNotifier({ file, deliver: async () => { attempts++; return { delivered: ok }; } });
  assert.equal((await notify(atelier('retry-1'))).queued, true);
  assert.equal(attempts, 1);
  ok = true;
  await notify.flush();
  assert.equal(attempts, 2);
  const restarted = createOwnerNotifier({ file, deliver: async () => assert.fail('duplicate') });
  assert.equal((await restarted(atelier('retry-1'))).reason, 'duplicate');

  const preferences = createNotificationPreferences({ file: join(dir, 'p.json') });
  preferences.update({ kinds: { atelier: 'off' } });
  const mutedNotify = createOwnerNotifier({ file: join(dir, 'n2.json'), preferences, deliver: async () => assert.fail('muted') });
  assert.equal((await mutedNotify(atelier('muted-1'))).reason, 'muted');
});
