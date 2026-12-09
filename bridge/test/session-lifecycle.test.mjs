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

  // Verified closure with clean slip -> archive
  const verified = sessionDisposition(base, { slipText: DONE_SLIP, hasVerifiedVerdict: true });
  assert.equal(verified.action, 'archive');
  assert.equal(verified.reason, 'verified_closure');

  // Residual or partial slip blocks archive even with verified verdict
  assert.equal(sessionDisposition(base, { slipText: RESIDUAL_SLIP, hasVerifiedVerdict: true }).action, 'keep');
  assert.equal(sessionDisposition(base, { slipText: PARTIAL_SLIP, hasVerifiedVerdict: true }).action, 'keep');

  // Continuous directive blocks archive
  assert.equal(
    sessionDisposition({ ...base, name: '24時間監視｜継続セッション' }, { slipText: DONE_SLIP, hasVerifiedVerdict: true }).action,
    'keep',
  );

  // Error session enters bounded recovery before escalation, never silent archive
  assert.equal(sessionDisposition({ ...base, phase: 'error' }, { recoveryAttempts: 0 }).action, 'recover');
  assert.equal(sessionDisposition({ ...base, phase: 'error' }, { recoveryAttempts: 2 }).action, 'escalate');
  assert.equal(
    sessionDisposition({ ...base, phase: 'error' }, { recoveryAttempts: 2, requirementRehomedOrClosed: true }).action,
    'archive',
  );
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
