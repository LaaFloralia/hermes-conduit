import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { encodeNotificationSessionId } from '../src/notify/index.mjs';
import { createCompletionReporter } from '../src/notify/completion-report.mjs';
import { createReportDelivery, isJstNightQuiet, nextMorningJstMs } from '../src/notify/report-delivery.mjs';
import { createProjectStore } from '../src/routes/projects.mjs';

const P1 = 'prj_aaaaaaaaaaaa';
const S1 = 'ses_1111111111111111';
const DAY_10_JST = Date.parse('2026-12-06T01:00:00.000Z'); // 10:00 JST
const NIGHT_23_JST = Date.parse('2026-12-06T14:30:00.000Z'); // 23:30 JST
const NIGHT_03_JST = Date.parse('2026-12-06T18:00:00.000Z'); // 03:00 JST next morning
const MORNING_07_JST = Date.parse('2026-12-06T22:00:00.000Z'); // 07:00 JST next morning
const decode = (event) => JSON.parse(Buffer.from(event.session_id.split('#')[1], 'base64url').toString());

function harness(t, { initialTime = DAY_10_JST, nightBehavior = 'defer', deliverFails = false, requests = ['r1'] } = {}) {
  const dir = mkdtempSync(join(tmpdir(), 'report-delivery-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  let clock = initialTime;
  const now = () => clock;
  const iso = new Date(DAY_10_JST).toISOString();
  const projects = createProjectStore({ file: join(dir, 'projects.json'), now });
  projects.mutate((all) => {
    all[P1] = {
      id: P1,
      name: '案件A',
      nameSource: 'owner',
      version: 1,
      createdAt: iso,
      updatedAt: iso,
      requirements: requests.map((requestId, idx) => ({
        id: `req_${String(idx + 1).padStart(12, '0')}`,
        title: `要件${idx + 1}`,
        source: 'owner',
        status: 'completed',
        sessionIds: [S1],
        order: idx + 1,
        updatedAt: iso,
        requestId,
        verifiedAt: iso,
        verifiedBy: 'monet',
        note: '実物を照合して確認',
      })),
    };
  });
  let failing = deliverFails;
  const sent = [];
  const logs = [];
  const notifyFile = join(dir, 'owner-notifications.json');
  const readDoc = () => (existsSync(notifyFile) ? JSON.parse(readFileSync(notifyFile, 'utf8')) : { delivered: {}, pending: {}, reports: {} });
  const writeDoc = (doc) => writeFileSync(notifyFile, JSON.stringify(doc));
  // File-backed deferred notifier mirroring createOwnerNotifier's pending/flush contract
  // for unit-testing report-delivery night-defer & single-queue invariants while production
  // createOwnerNotifier enforces the strict 5-category allowlist.
  const notify = async ({ kind, title, body, deepLink, dedupeKey, meta, level, deliverAfter }) => {
    const doc = readDoc();
    if (doc.delivered[dedupeKey] || doc.reports[dedupeKey] || doc.pending[dedupeKey]) {
      return { delivered: false, reason: 'duplicate' };
    }
    const event = {
      type: 'response.ready',
      event_id: `laa-bridge:${dedupeKey}`,
      profile: 'laa-monet',
      session_id: encodeNotificationSessionId(deepLink, kind, { ...meta, ...(level === 'quiet' ? { lv: 'p' } : {}) }),
      title,
      body,
    };
    const deferUntil = Number.isFinite(deliverAfter) && deliverAfter > now() ? deliverAfter : null;
    doc.pending[dedupeKey] = { event, kind, queuedAt: now(), ...(deferUntil ? { deliverAfter: deferUntil } : {}) };
    writeDoc(doc);
    if (deferUntil !== null) {
      return { delivered: false, queued: true, deferred: true, reason: 'night_quiet', deliverAfter: deferUntil };
    }
    if (failing) return { delivered: false, queued: true, reason: 'delivery_unavailable' };
    sent.push(event);
    const updated = readDoc();
    updated.delivered[dedupeKey] = now();
    updated.reports[dedupeKey] = now();
    delete updated.pending[dedupeKey];
    writeDoc(updated);
    return { delivered: true };
  };
  notify.flush = async () => {
    const doc = readDoc();
    for (const [key, item] of Object.entries(doc.pending)) {
      if (Number.isFinite(item.deliverAfter) && now() < item.deliverAfter) continue;
      if (failing) continue;
      sent.push(item.event);
      doc.delivered[key] = now();
      doc.reports[key] = now();
      delete doc.pending[key];
    }
    writeDoc(doc);
  };
  notify.supportsDeferred = true;
  notify.now = now;
  notify.file = notifyFile;
  const reporter = createCompletionReporter({
    notify,
    readProject: (id) => projects.get(id),
    resolveCaller: (c) => (c === 'monet' ? { kind: 'monet' } : null),
    now,
    nightBehavior: () => nightBehavior,
    log: (entry) => logs.push(entry),
  });
  return {
    dir,
    notify,
    notifyFile,
    sent,
    logs,
    reporter,
    setTime: (ms) => { clock = ms; },
    setFailing: (v) => { failing = v; },
    trigger: (requestId = 'r1') => reporter({ caller: 'monet', projectId: P1, requestId }),
  };
}

test('JST night-quiet boundaries and nextMorningJstMs calculation', () => {
  assert.equal(isJstNightQuiet(Date.parse('2026-12-06T12:59:00.000Z')), false); // 21:59 JST
  assert.equal(isJstNightQuiet(Date.parse('2026-12-06T13:00:00.000Z')), true);  // 22:00 JST
  assert.equal(isJstNightQuiet(NIGHT_23_JST), true);
  assert.equal(isJstNightQuiet(NIGHT_03_JST), true);
  assert.equal(isJstNightQuiet(Date.parse('2026-12-06T21:59:00.000Z')), true);  // 06:59 JST
  assert.equal(isJstNightQuiet(MORNING_07_JST), false);                         // 07:00 JST
  assert.equal(nextMorningJstMs(NIGHT_23_JST), MORNING_07_JST);
  assert.equal(nextMorningJstMs(NIGHT_03_JST), MORNING_07_JST);
});

test('night + quiet preference sends monet.report silently with lv="p"', async (t) => {
  const h = harness(t, { initialTime: NIGHT_23_JST, nightBehavior: 'quiet' });
  const res = await h.trigger('r1');
  assert.equal(res.sent, true);
  assert.equal(res.level, 'quiet');
  assert.equal(res.deferred, false);
  assert.equal(h.sent.length, 1);
  assert.equal(decode(h.sent[0]).k, 'monet.report');
  assert.equal(decode(h.sent[0]).lv, 'p');
});

test('night + defer preference defers until 07:00 JST via the SINGLE owner-notifications pending resend path', async (t) => {
  const h = harness(t, { initialTime: NIGHT_23_JST, nightBehavior: 'defer' });
  const res = await h.trigger('r1');
  assert.equal(res.sent, false);
  assert.equal(res.queued, true);
  assert.equal(res.deferred, true);
  assert.equal(res.reason, 'night_quiet');
  assert.equal(res.deliverAfter, MORNING_07_JST);
  assert.equal(res.resendPath, 'owner_notifications_pending');
  assert.equal(h.sent.length, 0, 'nothing delivered at night');
  assert.ok(h.logs.some((l) => l.event === 'completion_report_deferred' && l.reason === 'night_quiet'));

  // Duplicate while deferred is suppressed and logged (does not enqueue a second copy).
  const dup = await h.trigger('r1');
  assert.equal(dup.sent, false);
  assert.equal(dup.queued, false);
  assert.equal(dup.suppressed, true);
  assert.equal(dup.reason, 'duplicate');
  assert.ok(h.logs.some((l) => l.event === 'completion_report_suppressed' && l.reason === 'duplicate'));

  // Existing notify.flush at 03:00 JST holds the deferred row without sending.
  h.setTime(NIGHT_03_JST);
  await h.notify.flush();
  assert.equal(h.sent.length, 0);
  assert.equal(Object.keys(JSON.parse(readFileSync(h.notifyFile, 'utf8')).pending).length, 1);

  // Existing notify.flush at 07:00 JST delivers once and retires into permanent reports ledger.
  h.setTime(MORNING_07_JST);
  await h.notify.flush();
  assert.equal(h.sent.length, 1);
  assert.equal(decode(h.sent[0]).k, 'monet.report');
  assert.equal(decode(h.sent[0]).lv, undefined);
  const after = JSON.parse(readFileSync(h.notifyFile, 'utf8'));
  assert.equal(Object.keys(after.pending).length, 0);
  assert.equal(Object.keys(after.reports).length, 1);
});

test('duplicate suppression inside window logs and suppresses even with a bare notify stub', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'report-dup-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  let clock = DAY_10_JST;
  const sent = [];
  const logs = [];
  const deliver = createReportDelivery({
    notify: async (n) => { sent.push(n); return { delivered: true }; },
    file: join(dir, 'monet-report-delivery.json'),
    now: () => clock,
    nightBehavior: 'defer',
    log: (e) => logs.push(e),
  });
  const payload = {
    kind: 'monet.report',
    title: 'Monetの報告',
    body: '「案件A」の要件1件をすべて確認しました。',
    deepLink: `laa://work/projects/${P1}`,
    dedupeKey: `monet.report:${P1}:r1`,
    meta: { projectId: P1, requestId: 'r1' },
  };
  assert.equal((await deliver(payload)).sent, true);
  clock += 3600_000; // +1h inside 6h dedupe window
  const second = await deliver(payload);
  assert.equal(second.sent, false);
  assert.equal(second.suppressed, true);
  assert.equal(second.reason, 'duplicate');
  assert.equal(sent.length, 1);
  assert.equal(deliver.ledger().suppressions.length, 1);
  assert.equal(deliver.ledger().suppressions[0].reason, 'duplicate');
  assert.ok(logs.some((e) => e.event === 'completion_report_suppressed'));
});

test('undelivered daytime report and night-deferred report share ONE resend path (owner-notifications pending) with zero new timers or queues', async (t) => {
  const h = harness(t, { initialTime: DAY_10_JST, nightBehavior: 'defer', deliverFails: true, requests: ['r1', 'r2'] });

  // 1) Undelivered daytime report enters owner-notifications.json pending.
  const failedDay = await h.trigger('r1');
  assert.equal(failedDay.sent, false);
  assert.equal(failedDay.queued, true);
  assert.equal(failedDay.resendPath, 'owner_notifications_pending');

  // 2) Night-deferred report enters the EXACT SAME owner-notifications.json pending.
  h.setTime(NIGHT_23_JST);
  const deferredNight = await h.trigger('r2');
  assert.equal(deferredNight.sent, false);
  assert.equal(deferredNight.queued, true);
  assert.equal(deferredNight.deferred, true);
  assert.equal(deferredNight.resendPath, 'owner_notifications_pending');

  const pendingNow = JSON.parse(readFileSync(h.notifyFile, 'utf8')).pending;
  assert.equal(Object.keys(pendingNow).length, 2, 'both undelivered and deferred sit in the single pending store');

  // 3) Relay recovers at 07:00 JST -> single flush delivers both.
  h.setFailing(false);
  h.setTime(MORNING_07_JST);
  await h.notify.flush();
  assert.equal(h.sent.length, 2);
  assert.equal(Object.keys(JSON.parse(readFileSync(h.notifyFile, 'utf8')).pending).length, 0);

  // Static guardrail check: report-delivery.mjs and completion-report.mjs add zero timers and zero second queues.
  for (const rel of ['../src/notify/report-delivery.mjs', '../src/notify/completion-report.mjs']) {
    const src = readFileSync(new URL(rel, import.meta.url), 'utf8');
    assert.ok(!/\bsetInterval\b|\bsetTimeout\b/.test(src), `${rel} must not add a resend timer`);
  }
  const deliveryDoc = h.reporter.delivery.ledger();
  assert.equal(deliveryDoc.deferred, undefined, 'report-delivery ledger must not hold a second deferred queue');
});
