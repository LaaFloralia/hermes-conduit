// C-2 notification lanes + audience policy: finished & error off by default,
// named Monet report/proactive & staff lanes, permanent report dedupe ledger,
// explicit owner choices kept, disallowed session kinds blocked by policy.
import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createOwnerNotifier } from '../src/notify/index.mjs';
import { createNotificationPreferences, DEFAULT_KINDS, notificationLevel } from '../src/notify/preferences.mjs';

const dirFor = (t) => { const dir = mkdtempSync(join(tmpdir(), 'laa-lanes-')); t.after(() => rmSync(dir, { recursive: true, force: true })); return dir; };
const decode = (e) => JSON.parse(Buffer.from(e.session_id.split('#')[1], 'base64url').toString());
const report = (requestId = 'req_1', projectId = 'prj_1') => ({ kind: 'monet.report', title: '要件が完了しました', body: '確認済みです。',
  deepLink: `laa://work/projects/${projectId}`, dedupeKey: `monet.report:${projectId}:${requestId}`, meta: { projectId, requestId } });
const finished = (dedupeKey = 'fin') => ({ kind: 'session.finished', title: '終了', body: '本文', deepLink: 'laa://work/sessions/ses_1', dedupeKey });
const staff = (dedupeKey = 'staff-1') => ({ kind: 'staff.chat', title: 'Ada', body: '確認しました。', deepLink: 'laa://chat/cto', dedupeKey });

test('fresh defaults: finished & error off; report, proactive, staff, decision/question/approval alert', (t) => {
  const prefs = createNotificationPreferences({ file: join(dirFor(t), 'p.json') });
  assert.equal(prefs.get().kinds.finished, 'off');
  assert.equal(prefs.get().kinds.error, 'off');
  assert.equal(prefs.get().kinds.report, 'alert');
  assert.equal(prefs.get().kinds.proactive, 'alert');
  assert.equal(prefs.get().kinds.staff, 'alert');
  for (const kind of ['decision.new', 'decision.failed', 'session.question', 'session.approval', 'monet.report', 'monet.proactive', 'staff.chat', 'staff.message'])
    assert.equal(notificationLevel(kind, prefs), 'alert', kind);
  assert.equal(notificationLevel('session.finished', prefs), 'off');
  assert.equal(notificationLevel('session.error', prefs), 'off');
  assert.equal(notificationLevel('unknown.kind', prefs), 'alert');
});

test('updates store only explicit kinds; an absent kind follows the default', (t) => {
  const file = join(dirFor(t), 'p.json');
  const prefs = createNotificationPreferences({ file, now: () => 1000 });
  prefs.update({ kinds: { task: 'quiet' } });
  assert.deepEqual(JSON.parse(readFileSync(file, 'utf8')).kinds, { task: 'quiet' });
  assert.deepEqual(prefs.get().kinds, { ...DEFAULT_KINDS, task: 'quiet' });
});

test('the owner can still choose alert, quiet or off for finished, report, proactive and staff; decisions stay unmutable', (t) => {
  const prefs = createNotificationPreferences({ file: join(dirFor(t), 'p.json') });
  for (const kind of ['finished', 'report', 'proactive', 'staff']) for (const level of ['alert', 'quiet', 'off']) {
    prefs.update({ kinds: { [kind]: level } });
    assert.equal(prefs.get().kinds[kind], level, `${kind}=${level}`);
  }
  for (const kind of ['decision', 'question', 'approval']) assert.throws(() => prefs.update({ kinds: { [kind]: 'off' } }));
});

test('legacy finished=quiet and error=alert migrate once, except for a recorded owner choice', (t) => {
  const dir = dirFor(t);
  // Pre-change files carry every default materialized by the first update, so provenance is unknown.
  const legacyKinds = { decision: 'alert', question: 'alert', approval: 'alert', error: 'alert', finished: 'quiet', task: 'alert', calendar: 'alert' };
  for (const [name, doc] of [['s1.json', { schema: 1, kinds: legacyKinds, updatedAt: '2026-11-20T00:00:00.000Z' }],
    ['less.json', { kinds: legacyKinds, updatedAt: '2026-11-20T00:00:00.000Z' }]]) {
    const file = join(dir, name), original = JSON.stringify(doc);
    writeFileSync(file, original);
    const prefs = createNotificationPreferences({ file, now: () => 2000 });
    assert.equal(prefs.get().kinds.finished, 'off');
    assert.equal(prefs.get().kinds.error, 'off');
    assert.equal(prefs.get().kinds.report, 'alert');
    assert.equal(prefs.get().kinds.proactive, 'alert');
    assert.equal(prefs.get().kinds.staff, 'alert');
    const migrated = readFileSync(file, 'utf8');
    assert.equal(JSON.parse(migrated).finishedDefaultMigratedAt, new Date(2000).toISOString());
    prefs.get();
    assert.equal(readFileSync(file, 'utf8'), migrated, 'migration happens once');
    writeFileSync(file, JSON.stringify({ ...doc, updatedBy: 'owner' }));
    assert.equal(prefs.get().kinds.finished, 'quiet');
    assert.equal(prefs.get().kinds.error, 'alert');
    prefs.update({ kinds: { task: 'off' } });
    assert.equal(JSON.parse(readFileSync(file, 'utf8')).kinds.finished, 'quiet');
    assert.equal(JSON.parse(readFileSync(file, 'utf8')).kinds.error, 'alert');
  }
});

test('fresh install: session.finished and session.error are blocked by policy, staff and report deliver as alert', async (t) => {
  const dir = dirFor(t), sent = [];
  const notify = createOwnerNotifier({ file: join(dir, 'n.json'), deliver: async (e) => { sent.push(e); return { delivered: true }; } });
  assert.equal((await notify(finished())).reason, 'blocked_by_policy');
  assert.equal((await notify({ ...finished('err'), kind: 'session.error' })).reason, 'blocked_by_policy');
  assert.equal((await notify(staff())).delivered, true);
  assert.equal((await notify({ kind: 'staff.chat', title: 'Ada', body: '確認しました。', deepLink: 'hortensia://drive?account=workspace&id=1cr1z44jWQ54OrTM5M5v0PMZ2LkIaYcWl&kind=file', dedupeKey: 'drive-deeplink' })).delivered, true);
  assert.equal((await notify({ kind: 'monet.proactive', title: '共有', body: '確認しました。', deepLink: 'laa://drive?id=folder123', dedupeKey: 'laa-drive-deeplink' })).delivered, true);
  assert.equal((await notify({ kind: 'staff.chat', title: 'Ada', body: '確認しました。', deepLink: 'hortensia://unknown/path', dedupeKey: 'bad-hortensia-host' })).reason, 'invalid_notification');
  assert.equal((await notify(report())).delivered, true);
  assert.deepEqual(sent.map((e) => decode(e).k), ['staff.chat', 'staff.chat', 'monet.proactive', 'monet.report']);
  assert.equal(decode(sent[3]).lv, undefined);
});

test('report dedupe survives restarts and the 7-day / 2000-row window of other kinds', async (t) => {
  const dir = dirFor(t), file = join(dir, 'n.json'), sent = [];
  let clock = Date.parse('2026-11-25T00:00:00Z');
  const make = () => createOwnerNotifier({ file, now: () => clock, deliver: async (e) => { sent.push(e); return { delivered: true }; } });
  assert.equal((await make()(report())).delivered, true);
  clock += 8 * 86400_000;
  assert.equal((await make()(staff('staff-prune'))).delivered, true); // prunes the 7-day window
  const state = JSON.parse(readFileSync(file, 'utf8'));
  assert.equal(Object.keys(state.delivered).length, 1, 'the general window dropped the report');
  assert.equal(Object.keys(state.reports).length, 1, 'the report ledger kept it');
  assert.equal((await make()(report())).reason, 'duplicate');
  assert.equal((await make()(report('req_2'))).delivered, true);
  assert.deepEqual(sent.map((e) => decode(e).k), ['monet.report', 'staff.chat', 'monet.report']);
});

test('a replay cannot re-queue a report with an expired ambiguous delivery', async (t) => {
  const file = join(dirFor(t), 'n.json');
  let now = 1000, attempts = 0;
  const notify = createOwnerNotifier({ file, now: () => now, deliver: async () => { attempts++; return { delivered: false }; } });
  assert.equal((await notify(report())).queued, true);
  assert.equal((await notify(report())).reason, 'duplicate');
  now += 8 * 86400_000;
  await notify.flush();
  assert.equal((await notify(report())).reason, 'duplicate');
  assert.equal(attempts, 1);
});

test('a report whose dedupe key is not derived from its request is refused', async (t) => {
  const notify = createOwnerNotifier({ file: join(dirFor(t), 'n.json'), deliver: async () => assert.fail('sent') });
  for (const bad of [{ dedupeKey: 'monet.report:prj_1:other' }, { dedupeKey: 'free-form' }, { meta: {} }, { meta: { projectId: 'prj_1' } }])
    assert.equal((await notify({ ...report(), ...bad })).reason, 'invalid_notification');
});

test('a failed report delivery is retried, not recorded as delivered', async (t) => {
  const dir = dirFor(t), file = join(dir, 'n.json');
  let ok = false, attempts = 0;
  const notify = createOwnerNotifier({ file, deliver: async () => { attempts++; return { delivered: ok }; } });
  assert.equal((await notify(report())).queued, true);
  assert.equal(JSON.parse(readFileSync(file, 'utf8')).reports, undefined);
  ok = true; await notify.flush();
  assert.equal(attempts, 2);
  assert.equal((await notify(report())).reason, 'duplicate');
});

test('an explicit report=off mutes reports without touching the ledger', async (t) => {
  const dir = dirFor(t);
  const preferences = createNotificationPreferences({ file: join(dir, 'p.json') });
  preferences.update({ kinds: { report: 'off' } });
  const notify = createOwnerNotifier({ file: join(dir, 'n.json'), preferences, deliver: async () => assert.fail('sent') });
  assert.equal((await notify(report())).reason, 'muted');
});
