import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import {
  DEFAULT_STALE_RUNNING_MS,
  buildLifecycleContextMap,
  isStaleRunningSession,
  reconcileSessions,
  sessionDisposition,
} from '../src/sessions/lifecycle.mjs';
import { createMonetInbox } from '../src/monet/inbox.mjs';
import { createFlowPipeline } from '../src/flow/pipeline.mjs';
import { createFlowStore } from '../src/flow/store.mjs';
import { createDecisionStore } from '../src/decisions/store.mjs';
import { createSessionStore } from '../src/sessions/store.mjs';
import { parseVerdict } from '../src/flow/parse.mjs';
import { changeRequirement } from '../src/routes/project-requirements.mjs';
import { startBridge } from './helpers.mjs';

const DONE_SLIP = 'RESULT: done\nREQUEST: x\nCHANGED: a.mjs\nVERIFIED: npm test pass\nRESIDUAL: none\nNEEDS_OWNER: none\nMEMORY: none';
const RESIDUAL_SLIP = 'RESULT: done\nREQUEST: x\nCHANGED: a.mjs\nVERIFIED: partial\nRESIDUAL: still pending MacBook sync\nNEEDS_OWNER: none\nMEMORY: none';
const PARTIAL_SLIP = 'RESULT: partial\nREQUEST: x\nCHANGED: a.mjs\nVERIFIED: none\nRESIDUAL: next phase\nNEEDS_OWNER: none\nMEMORY: none';

test('sessionDisposition: never archives on self-report, continuous, residual, or unrecovered error', () => {
  const base = { id: 'ses_0000000000000001', phase: 'idle', name: '通常の作業', updatedAt: '2026-12-10T00:00:00Z' };

  // Self-report without verdict -> review_required (NOT archive)
  const unrev = sessionDisposition(base, { slipText: DONE_SLIP });
  assert.equal(unrev.action, 'review_required');
  assert.equal(unrev.reason, 'unreviewed_done_slip');

  // Both staff and unpinned manual sessions archive after independent Veritas verification;
  // ordinary unreturned manual conversations stay open, and pinned/busy sessions stay protected.
  const accepted = { slipText: DONE_SLIP, hasVerifiedVerdict: true };
  assert.equal(sessionDisposition(base, accepted).action, 'review_required');
  const reviewed = { ...accepted, hasReviewerVerdict: true };
  const manual = { ...base, createdBy: 'dev_owner' };
  assert.equal(sessionDisposition(manual).action, 'keep');
  assert.equal(sessionDisposition(manual, reviewed).action, 'archive');
  assert.equal(sessionDisposition(manual, reviewed).reason, 'verified_closure');
  const failed = { ...manual, phase: 'error', daemonStatus: 'error' };
  assert.equal(sessionDisposition(failed).reason, 'owner_session_error');
  assert.equal(sessionDisposition(failed, reviewed).action, 'review_required');
  for (const guard of [{ favorite: true }, { stopRequestedAt: 'now' }, { paused: true }]) {
    assert.equal(sessionDisposition({ ...failed, ...guard }, reviewed).action, 'keep');
  }
  assert.equal(sessionDisposition(manual, { ...reviewed, hasReviewerVerdict: false }).action, 'review_required');
  assert.equal(sessionDisposition(manual, { slipText: '【完了】照合済み' }).action, 'review_required');
  assert.equal(sessionDisposition(manual, { ...reviewed, slipText: '【完了】照合済み' }).action, 'archive');
  assert.equal(sessionDisposition(manual, { ...reviewed, slipText: '【残件】未確認あり' }).action, 'review_required');
  for (const changes of [{ favorite: true }, { labels: { 'laa.pinned': 'true' } }, { queued: 1 }, { phase: 'waiting_capacity' }, { pending: { count: 1 } }]) {
    assert.equal(sessionDisposition({ ...manual, ...changes }, reviewed).action, 'keep');
  }
  for (const requestId of ['task-123', 'orch-123']) {
    assert.equal(sessionDisposition({ ...manual, requestId }, reviewed).action, 'archive');
  }
  assert.equal(sessionDisposition({ ...manual, manualSession: false }, reviewed).action, 'archive');
  assert.equal(sessionDisposition({ ...base, manualSession: true }, reviewed).action, 'archive');
  const verified = sessionDisposition(base, reviewed);
  assert.equal(verified.action, 'archive');
  assert.equal(verified.reason, 'verified_closure');

  // Residual or partial slip blocks archive even with verified verdict
  assert.equal(sessionDisposition(base, { ...reviewed, slipText: RESIDUAL_SLIP }).action, 'review_required');
  assert.equal(sessionDisposition(base, { ...reviewed, slipText: PARTIAL_SLIP }).action, 'review_required');

  // Continuous directive blocks archive
  assert.equal(
    sessionDisposition({ ...base, name: '24時間監視｜継続セッション' }, { slipText: DONE_SLIP, hasVerifiedVerdict: true }).action,
    'keep',
  );

  // Error session enters bounded recovery before escalation, never silent archive
  assert.equal(sessionDisposition({ ...base, phase: 'error' }, { recoveryAttempts: 0 }).action, 'recover');
  assert.equal(sessionDisposition({ ...base, phase: 'error' }, { recoveryAttempts: 2 }).action, 'review_required');
  assert.equal(sessionDisposition({ ...base, phase: 'error' }, accepted).action, 'review_required');
  assert.equal(sessionDisposition({ ...base, phase: 'error' }, { requirementRehomedOrClosed: true }).action, 'review_required');
});

test('review cannot cover a later return or queued descendant', () => {
  const base = { id: 'root', phase: 'idle', lastReply: DONE_SLIP, updatedAt: '2026-12-09T00:00:00Z' };
  const events = [{ sessionId: 'root', kind: 'session.returned', state: 'acked', ackedAt: '2026-12-10T00:00:00Z', verdict: { verdict: 'verified', by: 'reviewer' } }];
  const rows = [base, { id: 'sub', parentId: 'root' }];
  const check = () => sessionDisposition(base, buildLifecycleContextMap({ sessionStore: { all: () => rows }, inbox: { list: () => events } }).forSession(base));
  assert.equal(check().action, 'archive');
  rows.push({ id: 'child', parentId: 'sub', queued: 1 });
  assert.equal(check().action, 'keep');
  rows.pop();
  base.updatedAt = '2026-12-11T00:00:00Z';
  assert.equal(check().action, 'review_required');
  events.push({ sessionId: 'root', kind: 'session.returned', state: 'acked', ackedAt: '2026-12-12T00:00:00Z', verdict: { verdict: 'verified', by: 'monet' } });
  assert.equal(check().action, 'review_required');
});

test('GET /v1/sessions/reconcile exposes derived lifecycle states without mutating sessions', async (t) => {
  const bridge = await startBridge();
  t.after(() => bridge.close());
  const token = await bridge.token(['sessions:read']);
  const res = await bridge.request('/v1/sessions/reconcile', { token });
  assert.equal(res.status, 200);
  assert.equal(res.body.data.schema, 'laa.sessions-reconcile.v1');
  assert.ok(Array.isArray(res.body.data.items));
});

test('project-requirements supports deliverables, recurrence, and up to 16 acceptance items with origin', () => {
  const project = { id: 'prj_test00000001', requirements: [] };
  const acceptance = Array.from({ length: 16 }, (_, i) => ({
    id: `a${i + 1}`,
    text: `受入条件 ${i + 1}`,
    status: 'open',
    origin: i < 2 ? 'owner' : 'ai',
  }));
  const changed = changeRequirement(project, {
    action: 'add',
    body: {
      title: '動画成果物の共有',
      source: 'owner',
      deliverables: ['hortensia://drive?account=workspace&id=1jFnh49KuFvUJFncWBSf4SjkdsjxJ8NDu&kind=file'],
      recurrence: 2,
      acceptance,
    },
    iso: '2026-12-10T00:00:00.000Z',
    belongs: () => true,
    author: 'monet',
  });
  assert.equal(changed, true);
  const req = project.requirements[0];
  assert.equal(req.acceptance.length, 16);
  assert.equal(req.acceptance[0].origin, 'owner');
  assert.equal(req.recurrence, 2);
  assert.deepEqual(req.deliverables, ['hortensia://drive?account=workspace&id=1jFnh49KuFvUJFncWBSf4SjkdsjxJ8NDu&kind=file']);
});

test('parseVerdict accepts optional notifyOwner and deliverables and rejects invalid types', () => {
  const ok = parseVerdict({
    verdict: 'verified',
    note: '動画成果物の実物確認を完了。',
    notifyOwner: true,
    deliverables: ['hortensia://drive?account=workspace&id=1jFnh49KuFvUJFncWBSf4SjkdsjxJ8NDu&kind=file'],
  });
  assert.equal(ok.notifyOwner, true);
  assert.equal(ok.deliverables.length, 1);
  assert.throws(() => parseVerdict({ verdict: 'verified', note: 'x', notifyOwner: 'yes' }), /verdict_notify_owner_invalid/);
  assert.throws(() => parseVerdict({ verdict: 'verified', note: 'x', deliverables: ['a', 'b', 'c', 'd', 'e', 'f'] }), /verdict_deliverables_invalid/);
});

test('buildLifecycleContextMap counts only latest verified verdict (not noted/not_mine) and sets requirementRehomedOrClosed', () => {
  const ctxMap = buildLifecycleContextMap({
    sessionStore: { all: () => [] },
    projectStore: {
      all: () => [{
        id: 'prj_1',
        requirements: [
          { id: 'req_done', status: 'completed', acceptance: [{ id: 'a1', status: 'passed' }], sessionIds: ['ses_err'] },
        ],
      }],
    },
    followupStore: { all: () => [] },
    decisions: { hasOpen: () => false },
    flows: { list: () => [] },
    inbox: {
      list: () => [
        { id: 'evt_1', sessionId: 'ses_noted', state: 'acked', ackedAt: '2026-12-10T00:00:00Z', verdict: { verdict: 'noted', note: 'auto' } },
        { id: 'evt_2', sessionId: 'ses_rework', state: 'acked', ackedAt: '2026-12-10T00:00:00Z', verdict: { verdict: 'verified', note: 'ok' } },
        { id: 'evt_3', sessionId: 'ses_rework', state: 'acked', ackedAt: '2026-12-10T01:00:00Z', verdict: { verdict: 'rework', note: 'fix' } },
      ],
    },
  });
  assert.equal(ctxMap.forSession({ id: 'ses_noted' }).hasVerifiedVerdict, false);
  assert.equal(ctxMap.forSession({ id: 'ses_rework' }).hasVerifiedVerdict, false);
  assert.equal(ctxMap.forSession({ id: 'ses_err' }).requirementRehomedOrClosed, true);
});

test('silent awaiting_review stop routes both manual and staff sessions to review_required', () => {
  const manualSilent = sessionDisposition(
    { id: 'ses_5a53cf1a1fee98bc', createdBy: 'dev_aa8f2bf3ec34330b', requestId: '52f8a163-ee18-4cd7-bd2b-a79cf26322ad', phase: 'awaiting_review', daemonStatus: 'idle' },
    { slipText: '' },
  );
  assert.equal(manualSilent.action, 'review_required');
  assert.equal(manualSilent.reason, 'silent_return_needs_review');

  const staffSilentWithOpenReq = sessionDisposition(
    { id: 'ses_staff_silent', origin: 'laa-orchestrate', phase: 'awaiting_review', daemonStatus: 'idle' },
    { slipText: '', hasOpenRequirement: true },
  );
  assert.equal(staffSilentWithOpenReq.action, 'review_required');
  assert.equal(staffSilentWithOpenReq.reason, 'silent_return_needs_review');

  const staffUnclassified = sessionDisposition(
    { id: 'ses_staff_unclass', origin: 'laa-orchestrate', phase: 'awaiting_review', daemonStatus: 'idle' },
    { slipText: 'Updated continuation.md and stopped.' },
  );
  assert.equal(staffUnclassified.action, 'review_required');
  assert.equal(staffUnclassified.reason, 'unclassified_unread_finish');
});

test('continuous directive filter avoids prose false positives while keeping real continuous sessions protected', () => {
  const base = { id: 'ses_0000000000000002', phase: 'awaiting_review', daemonStatus: 'idle', updatedAt: '2026-12-12T00:00:00Z' };
  const reviewed = { slipText: DONE_SLIP, hasVerifiedVerdict: true, hasReviewerVerdict: true };
  // Prose specs mentioning continuous run constraints, daemon operation, or 24/7 crypto markets must not lock sessions.
  for (const initText of [
    'Evaluate failure/rate-limit behavior, and 24h single-slot continuous run constraints.',
    '欠測、未来情報、二重集計、乾式試験と常駐稼働の混同がないこと。',
    'Target 2-3 essential entries/day from broad multi-asset + 24/7 crypto without loosening EV/cost gates.',
    'Verify all 3 accounts are covered by active periodic or continuous monitoring without spamming noise.',
    'Read /Users/laa/work/dots-24x7-harvest-20261220/swarm_triage_report.md and summarize.',
    'あとは当然のごとくD0TSとかWeb Geminiですね。D0TSは24時間365日、これからはもう常に裏側で稼働し続けるというところにある。',
  ]) {
    const disp = sessionDisposition({ ...base, initialInstruction: { text: initText } }, reviewed);
    assert.equal(disp.action, 'archive', `false positive on: ${initText}`);
  }
  // Real continuous directives and explicit flags remain protected.
  for (const row of [
    { ...base, continuous: true },
    { ...base, labels: { 'laa.continuous': '1' } },
    { ...base, name: 'Gazania｜24時間RSI本完遂' },
    { ...base, initialInstruction: { text: 'Run 24/7 continuous edge search until complete.' } },
    { ...base, initialInstruction: { text: 'Do not auto-archive this session.' } },
    { ...base, initialInstruction: { text: 'このセッションは常駐稼働モードで運用する。' } },
  ]) {
    const disp = sessionDisposition(row, reviewed);
    assert.equal(disp.action, 'keep');
    assert.equal(disp.reason, 'continuous');
  }
});

test('stale daemonStatus=running detection flags frozen sessions without misclassifying genuinely active or protected ones', () => {
  const nowMs = Date.parse('2026-12-13T19:30:00.000Z');
  const staleRow = {
    id: 'ses_2dc5487e3cc05d5f',
    phase: 'running',
    daemonStatus: 'running',
    sourceUpdatedAt: '2026-12-13T06:29:29.756Z',
    updatedAt: '2026-12-13T06:29:29.756Z',
    observedAt: '2026-12-13T19:29:00.000Z',
    queued: 0,
    waiting: null,
    pending: { count: 0 },
    favorite: false,
  };
  assert.equal(isStaleRunningSession(staleRow, { now: nowMs }), true);
  const staleDisp = sessionDisposition(staleRow, { now: nowMs });
  assert.equal(staleDisp.state, 'stalled');
  assert.equal(staleDisp.action, 'recover');
  assert.equal(staleDisp.reason, 'stale_running');

  // Fresh observedAt never masks a frozen sourceUpdatedAt, while fresh sourceUpdatedAt stays active.
  const activeRow = { ...staleRow, id: 'ses_active0000000001', sourceUpdatedAt: '2026-12-13T19:00:00.000Z', updatedAt: '2026-12-13T19:00:00.000Z' };
  assert.equal(isStaleRunningSession(activeRow, { now: nowMs }), false);
  assert.equal(sessionDisposition(activeRow, { now: nowMs }).action, 'keep');
  assert.equal(sessionDisposition(activeRow, { now: nowMs }).reason, 'running');

  // Capacity-queued, waiting, pending-permission, pinned, favorite, continuous, active-child, and open-decision rows stay protected.
  const protectedCases = [
    [{ ...staleRow, queued: 2 }, {}],
    [{ ...staleRow, waiting: { reason: 'capacity' } }, {}],
    [{ ...staleRow, pending: { count: 1 } }, {}],
    [{ ...staleRow, favorite: true }, {}],
    [{ ...staleRow, labels: { 'laa.pinned': 'true' } }, {}],
    [{ ...staleRow, continuous: true }, {}],
    [{ ...staleRow, paused: true }, {}],
    [staleRow, { activeChildren: 1 }],
    [staleRow, { hasOpenDecision: true }],
  ];
  for (const [row, extraCtx] of protectedCases) {
    assert.equal(isStaleRunningSession(row, { now: nowMs, ctx: extraCtx }), false);
    assert.equal(sessionDisposition(row, { ...extraCtx, now: nowMs }).action, 'keep');
  }

  // Already-surfaced stale session with unacked inbox waits in verifying instead of re-escalating.
  const verifying = sessionDisposition(staleRow, { now: nowMs, hasUnackedInbox: true });
  assert.equal(verifying.state, 'verifying');
  assert.equal(verifying.action, 'keep');
  assert.equal(verifying.reason, 'unacked_inbox');

  // reconcileSessions reports stale_running, noted_awaiting_review, and awaiting_reviewer_verdict accurately.
  const notedRow = {
    id: 'ses_40391b384bedc439',
    phase: 'awaiting_review',
    daemonStatus: 'idle',
    sourceUpdatedAt: '2026-12-13T16:03:05.101Z',
    updatedAt: '2026-12-13T16:03:05.101Z',
    attentionTimestamp: '2026-12-13T15:58:03.090Z',
    favorite: false,
  };
  const monetVerifiedRow = {
    id: 'ses_bcb836ed1385d5f4',
    phase: 'awaiting_review',
    daemonStatus: 'idle',
    sourceUpdatedAt: '2026-12-13T13:09:39.348Z',
    updatedAt: '2026-12-13T13:09:39.348Z',
    attentionTimestamp: '2026-12-13T13:07:12.728Z',
    favorite: false,
  };
  const items = reconcileSessions({
    sessionStore: { all: () => [staleRow, activeRow, notedRow, monetVerifiedRow] },
    projectStore: { list: () => [] },
    followupStore: { all: () => [] },
    decisions: { hasOpen: () => false },
    flows: { list: () => [] },
    inbox: {
      list: () => [
        { id: 'evt_1', sessionId: notedRow.id, kind: 'session.returned', state: 'acked', at: '2026-12-13T15:58:04Z', ackedAt: '2026-12-13T15:59:07Z', verdict: { verdict: 'noted', by: 'monet' } },
        { id: 'evt_2', sessionId: monetVerifiedRow.id, kind: 'session.returned', state: 'acked', at: '2026-12-13T13:07:13Z', ackedAt: '2026-12-13T13:11:15Z', verdict: { verdict: 'verified', by: 'monet' } },
      ],
    },
    now: () => nowMs,
    staleRunningMs: DEFAULT_STALE_RUNNING_MS,
  });
  const byId = new Map(items.map((r) => [r.sessionId, r]));
  assert.equal(byId.get(staleRow.id).reason, 'stale_running');
  assert.equal(byId.get(staleRow.id).action, 'recover');
  assert.equal(byId.get(activeRow.id).reason, 'running');
  assert.equal(byId.get(notedRow.id).reason, 'noted_awaiting_review');
  assert.equal(byId.get(notedRow.id).action, 'review_required');
  assert.equal(byId.get(monetVerifiedRow.id).reason, 'awaiting_reviewer_verdict');
  assert.equal(byId.get(monetVerifiedRow.id).action, 'review_required');
});

test('pipeline reconcileStaleRunningSessions self-heals cached idle, emits one deduped session.stalled for hung runs, and clears on recovery', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-stale-run-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  let clock = Date.parse('2026-12-13T19:30:00.000Z');
  const now = () => clock;
  const sessionStore = createSessionStore({ file: join(dir, 'sessions.json'), now });
  const decisionStore = createDecisionStore({ dir, now });
  const inbox = createMonetInbox({ dir, now });
  const flows = createFlowStore({ dir, now });

  const makeRow = (id, name, sourceUpdatedAt) => ({
    id,
    requestId: `req-${id}`,
    source: 'paseo',
    projectId: 'prj_d82f97da13e4',
    name,
    phase: 'running',
    daemonStatus: 'running',
    sourceUpdatedAt,
    updatedAt: sourceUpdatedAt,
    observedAt: new Date(clock).toISOString(),
    queued: 0,
    waiting: null,
    pending: { count: 0 },
    favorite: false,
    version: 1,
    createdAt: sourceUpdatedAt,
  });

  // 1) Hung in daemon for 13h, 2) Stale cache that daemon already finished, 3) Genuinely active (daemon has fresh updatedAt).
  const hung = makeRow('ses_2dc5487e3cc05d5f', 'Hortensia｜TestFlight配信通知2時間遅延の修正', '2026-12-13T06:29:29.756Z');
  const cachedStale = makeRow('ses_d4fcbc0139ecdbd9', 'Hortensia｜Chat Projects修正', '2026-12-13T06:27:33.162Z');
  const active = makeRow('ses_1111111111111111', 'Active build session', '2026-12-13T16:00:00.000Z');
  sessionStore.create({ record: hung });
  sessionStore.create({ record: cachedStale });
  sessionStore.create({ record: active });

  const wakes = [];
  const observedIds = [];
  const pipeline = createFlowPipeline({
    flows,
    inbox,
    sessionStore,
    decisionStore,
    requirements: { get: () => null, list: () => [], forSession: () => null, update: () => {} },
    projects: { list: () => [], get: () => null },
    runners: {
      observeStatus: async (sid) => {
        observedIds.push(sid);
        if (sid === cachedStale.id) {
          sessionStore.update(sid, (rec) => {
            rec.phase = 'awaiting_review';
            rec.daemonStatus = 'idle';
            rec.attentionReason = 'finished';
            rec.attentionTimestamp = '2026-12-13T19:29:00.000Z';
            rec.sourceUpdatedAt = '2026-12-13T19:29:00.000Z';
            return [];
          });
          return { phase: 'awaiting_review', daemonStatus: 'idle' };
        }
        if (sid === active.id) {
          sessionStore.update(sid, (rec) => {
            rec.sourceUpdatedAt = '2026-12-13T19:28:00.000Z';
            rec.updatedAt = '2026-12-13T19:28:00.000Z';
            return [];
          });
          return { phase: 'running', daemonStatus: 'running', updatedAt: '2026-12-13T19:28:00.000Z' };
        }
        return { phase: 'running', daemonStatus: 'running', updatedAt: hung.sourceUpdatedAt };
      },
      lastReply: async () => '',
    },
    onMonetEvent: (ev) => wakes.push(ev),
    now,
    config: () => ({
      inbox: { leaseMs: 600_000, maxAttempts: 3, verifyOrigins: ['hermes-conduit'] },
      guards: { failureIndex: { enabled: false }, multiStageVerify: { enabled: false }, limits: {} },
    }),
  });

  const first = await pipeline.reconcileStaleRunningSessions({ force: true });
  assert.equal(first.selfHealed, 1, 'cached-stale session should self-heal via observeStatus');
  assert.equal(first.stalled, 1, 'only genuinely hung session should emit session.stalled');
  assert.deepEqual(observedIds.sort(), [active.id, cachedStale.id, hung.id].sort());

  const stalledEvs = inbox.list({ kind: 'session.stalled', limit: 20 });
  assert.equal(stalledEvs.length, 1);
  assert.equal(stalledEvs[0].sessionId, hung.id);
  assert.equal(stalledEvs[0].handler, 'monet');
  assert.equal(stalledEvs[0].state, 'new');
  assert.equal(stalledEvs[0].packet.staleSince, hung.sourceUpdatedAt);
  assert.ok(wakes.some((w) => w.id === stalledEvs[0].id));

  // Self-healed cachedStale emitted a normal session.returned, NOT session.stalled.
  const returnedEvs = inbox.list({ kind: 'session.returned', limit: 20 });
  assert.equal(returnedEvs.length, 1);
  assert.equal(returnedEvs[0].sessionId, cachedStale.id);

  // Active session emitted zero events.
  assert.equal(inbox.list({ limit: 20 }).filter((e) => e.sessionId === active.id).length, 0);

  // Repeated tick/reconcile emits zero duplicate session.stalled events.
  clock += 5 * 60_000;
  const second = await pipeline.reconcileStaleRunningSessions({ force: true });
  assert.equal(second.stalled, 0);
  assert.equal(inbox.list({ kind: 'session.stalled', limit: 20 }).length, 1);

  // When hung session recovers (transitions to idle/awaiting_review), inbox.reconcile clears session.stalled automatically.
  sessionStore.update(hung.id, (rec) => {
    rec.phase = 'awaiting_review';
    rec.daemonStatus = 'idle';
    rec.sourceUpdatedAt = new Date(clock).toISOString();
    return [];
  });
  pipeline.scan();
  const cleared = inbox.get(stalledEvs[0].id);
  assert.equal(cleared.state, 'acked');
  assert.equal(cleared.verdict.verdict, 'noted');
  assert.match(cleared.verdict.note, /滞留が解消/);
});

test('pipeline reconcileStuckAwaitingReview re-enters noted awaiting_review sessions once, enforces verdict, and skips benign digest/protected rows', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-noted-reentry-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  let clock = Date.parse('2026-12-13T16:00:00.000Z');
  const now = () => clock;
  const sessionStore = createSessionStore({ file: join(dir, 'sessions.json'), now });
  const decisionStore = createDecisionStore({ dir, now });
  const inbox = createMonetInbox({ dir, now });
  const flows = createFlowStore({ dir, now });

  const makeReturned = (id, name, extra = {}) => ({
    id,
    requestId: `req-${id}`,
    source: 'paseo',
    projectId: 'prj_edfcedd0785c',
    name,
    phase: 'awaiting_review',
    daemonStatus: 'idle',
    attentionTimestamp: '2026-12-13T15:58:00.000Z',
    attentionReason: 'finished',
    sourceUpdatedAt: '2026-12-13T15:58:00.000Z',
    updatedAt: '2026-12-13T15:58:00.000Z',
    queued: 0,
    waiting: null,
    pending: { count: 0 },
    favorite: false,
    version: 2,
    createdAt: '2026-12-13T13:00:00.000Z',
    ...extra,
  });

  // 1) Monet-noted session (like ses_40391b384bedc439)
  const monetNoted = makeReturned('ses_40391b384bedc439', 'ハーネス・全社｜夜間残要件一括完遂', {
    labels: { 'laa.personal_agent': 'worker' },
  });
  // 2) Legacy digest-noted successor session (like ses_b6bc1f14e1c9ea73)
  const digestSuccessor = makeReturned('ses_b6bc1f14e1c9ea73', 'Hortensia・Veritas｜Chat/Session文字拡大の即時原状復帰｜後継', {
    projectId: 'prj_000000000000',
  });
  // 3) Benign digest session (should NOT re-enter monet inbox)
  const benignDigest = makeReturned('ses_2222222222222222', 'メモ整理', { projectId: 'prj_000000000000' });
  // 4) Pinned monet-noted session (protected, should NOT re-enter)
  const pinnedNoted = makeReturned('ses_3333333333333333', '重要作業｜ピン留め', {
    favorite: true,
    labels: { 'laa.personal_agent': 'worker' },
  });

  for (const row of [monetNoted, digestSuccessor, benignDigest, pinnedNoted]) sessionStore.create({ record: row });

  // Seed prior acked verdict=noted events at t=16:00:00Z.
  const priorMonet = inbox.offer({
    kind: 'session.returned',
    key: `${monetNoted.id}:session.returned:${monetNoted.attentionTimestamp}`,
    sessionId: monetNoted.id,
    projectId: monetNoted.projectId,
    origin: 'hermes-conduit',
    handler: 'monet',
    packet: { title: monetNoted.name, phase: 'awaiting_review' },
  }).event;
  inbox.ack(priorMonet.id, { verdict: 'noted', note: '別管理のためnotedで受領' }, { by: 'monet' });

  inbox.offer({
    kind: 'session.returned',
    key: `${digestSuccessor.id}:session.returned:${digestSuccessor.attentionTimestamp}`,
    sessionId: digestSuccessor.id,
    projectId: digestSuccessor.projectId,
    origin: 'work',
    handler: 'digest',
    packet: { title: digestSuccessor.name, phase: 'awaiting_review' },
  });
  inbox.offer({
    kind: 'session.returned',
    key: `${benignDigest.id}:session.returned:${benignDigest.attentionTimestamp}`,
    sessionId: benignDigest.id,
    projectId: benignDigest.projectId,
    origin: 'work',
    handler: 'digest',
    packet: { title: benignDigest.name, phase: 'awaiting_review' },
  });
  const priorPinned = inbox.offer({
    kind: 'session.returned',
    key: `${pinnedNoted.id}:session.returned:${pinnedNoted.attentionTimestamp}`,
    sessionId: pinnedNoted.id,
    projectId: pinnedNoted.projectId,
    origin: 'hermes-conduit',
    handler: 'monet',
    packet: { title: pinnedNoted.name, phase: 'awaiting_review' },
  }).event;
  inbox.ack(priorPinned.id, { verdict: 'noted', note: '確認のみ' }, { by: 'monet' });

  const wakes = [];
  const pipeline = createFlowPipeline({
    flows,
    inbox,
    sessionStore,
    decisionStore,
    requirements: { get: () => null, list: () => [], forSession: () => null, update: () => {} },
    projects: { list: () => [], get: () => null },
    runners: { lastReply: async () => DONE_SLIP },
    onMonetEvent: (ev) => wakes.push(ev),
    now,
    config: () => ({
      inbox: { leaseMs: 600_000, maxAttempts: 3, verifyOrigins: ['hermes-conduit'] },
      guards: { failureIndex: { enabled: false }, multiStageVerify: { enabled: false }, limits: {} },
    }),
  });

  // Before 10-minute grace period: nothing re-enters.
  clock += 5 * 60_000;
  assert.equal(pipeline.reconcileStuckAwaitingReview({ force: true }), 0);

  // After 10-minute grace period: monetNoted and digestSuccessor re-enter once; benignDigest and pinnedNoted stay quiet.
  clock += 6 * 60_000;
  assert.equal(pipeline.reconcileStuckAwaitingReview({ force: true }), 2);

  const open = inbox.list({ state: 'new', handler: 'monet', limit: 20 });
  assert.equal(open.length, 2);
  const bySid = new Map(open.map((e) => [e.sessionId, e]));
  assert.ok(bySid.has(monetNoted.id));
  assert.ok(bySid.has(digestSuccessor.id));
  assert.equal(bySid.get(monetNoted.id).packet.reviewRecheckFor, priorMonet.id);
  assert.ok(bySid.get(digestSuccessor.id).packet.reviewRecheckFor);
  assert.equal(bySid.has(benignDigest.id), false);
  assert.equal(bySid.has(pinnedNoted.id), false);
  assert.equal(wakes.length, 2);

  // Repeated reconcile emits zero duplicates (anti-spam).
  clock += 15 * 60_000;
  assert.equal(pipeline.reconcileStuckAwaitingReview({ force: true }), 0);

  // Claiming and answering a reviewRecheckFor event rejects another `noted` verdict while still stuck idle.
  const monetRecheck = bySid.get(monetNoted.id);
  await assert.rejects(
    pipeline.applyVerdict(monetRecheck.id, { verdict: 'noted', note: '再度noted' }),
    { code: 'review_verdict_required' },
  );

  // Answering with `verified` resolves it cleanly and subsequent reconciles do not re-emit.
  await pipeline.applyVerdict(monetRecheck.id, { verdict: 'verified', note: '実物確認完了' });
  assert.equal(inbox.get(monetRecheck.id).verdict.verdict, 'verified');
  clock += 15 * 60_000;
  assert.equal(pipeline.reconcileStuckAwaitingReview({ force: true }), 0);
});
