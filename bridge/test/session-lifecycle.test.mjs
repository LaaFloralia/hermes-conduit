import { test } from 'node:test';
import assert from 'node:assert/strict';
import { sessionDisposition, buildLifecycleContextMap } from '../src/sessions/lifecycle.mjs';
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
