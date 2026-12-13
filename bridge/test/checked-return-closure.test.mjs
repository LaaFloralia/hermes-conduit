import test from 'node:test';
import assert from 'node:assert/strict';
import { reconcileCheckedReturns, returnTarget } from '../src/flow/closure.mjs';
import { openRequirementsSummary } from '../src/routes/project-requirements.mjs';
import { buildLifecycleContextMap } from '../src/sessions/lifecycle.mjs';

function fixture() {
  const iso = '2026-12-12T11:29:19.314Z';
  const text = 'Verify the workflow on the test project';
  const req = { id: 'req_aaaaaaaaaaaa', status: 'in_progress', title: text, source: 'owner', updatedAt: iso,
    requestId: 'allstaff:abc:1', sessionIds: ['ses_1'], acceptance: [{ id: 'ac_1', text, status: 'open', origin: 'owner' }] };
  const p = { id: 'prj_a', version: 2, requirements: [req] };
  const s = { id: 'ses_1', delegate: { sessionId: 'work' }, phase: 'awaiting_review', attentionTimestamp: iso };
  const f = { id: 'fup_a', kind: 'request', status: 'completed_pending_owner', attentionLevel: 'none', instruction: text,
    target: { projectId: p.id, requirementId: req.id }, linkedSessionId: 'work', reportedDoneAt: iso,
    reportedDoneBy: 'monet', completionSummary: 'Test project passed', ownerItems: [{ messageUid: 'abc', itemIndex: 1, text }],
    ownerItemChecks: [{ index: 1, text, checkedBy: 'monet', checkedAt: iso, evidence: 'Unit tests: verified 30/30 against recorded fixture' }] };
  const e = { key: `ses_1:session.returned:${iso}`, sessionId: 'ses_1', kind: 'session.returned', state: 'acked', ackedAt: iso,
    followupId: f.id, verdict: { by: 'reviewer', verdict: 'verified', note: 'Recorded fixture independently checked, 30/30' } };
  const deps = { projects: { list: () => [structuredClone(p)], mutate: (fn) => fn({ prj_a: p }) },
    inbox: { list: () => [e] }, sessionStore: { all: () => [s] }, followupStore: { all: () => [f], intakeState: () => ({ intake: {} }) },
    decisions: { hasOpen: () => false }, apply: true };
  return { p, req, s, f, e, deps };
}

test('checked return repairs only the interrupted Project write; no new Session, archive or owner confirmation', () => {
  const { p, req, f, deps } = fixture();
  assert.equal(openRequirementsSummary([p]).open, 1);
  assert.deepEqual(reconcileCheckedReturns({ ...deps, apply: false }), [req.id]);
  assert.equal(p.version, 2);
  assert.deepEqual(reconcileCheckedReturns(deps), [req.id]);
  assert.equal(openRequirementsSummary([p]).open, 0);
  assert.equal(req.verifiedBy, 'reviewer');
  assert.equal(req.acceptance[0].status, 'passed');
  assert.equal(f.status, 'completed_pending_owner');
  assert.deepEqual(reconcileCheckedReturns(deps), []);
  assert.equal(p.version, 3);
});

test('CAS and state_busy leave a retryable checked return, never a fake completion', () => {
  const { p, req, deps } = fixture();
  const mutate = deps.projects.mutate;
  deps.projects.mutate = () => { throw Object.assign(new Error('state_busy'), { status: 503 }); };
  assert.throws(() => reconcileCheckedReturns(deps), /state_busy/);
  deps.projects.mutate = (fn) => { p.version++; return mutate(fn); };
  assert.deepEqual(reconcileCheckedReturns(deps), []);
  assert.equal(req.status, 'in_progress');
  deps.projects.mutate = mutate;
  assert.deepEqual(reconcileCheckedReturns(deps), [req.id]);
});

test('idle, stale or partial proof and owner or device guards never authorize reconciliation', () => {
  for (const change of [
    ({ e }) => { e.state = 'new'; }, ({ e }) => { e.key += 'stale'; }, ({ e }) => { e.verdict.by = 'bridge'; },
    ({ e }) => { e.verdict.verdict = 'rework'; }, ({ e }) => { e.followupId = 'sibling'; },
    ({ f }) => { f.ownerItemChecks = []; }, ({ f }) => { f.ownerItemChecks[0].text += 'extra'; },
    ({ f }) => { f.attentionLevel = 'residual'; }, ({ f }) => { f.ownerItemChecks[0].evidence = 'verified via linked session ses_1'; },
    ({ s }) => { s.favorite = true; }, ({ s }) => { s.daemonStatus = 'running'; }, ({ s }) => { s.paused = true; },
    ({ req }) => { req.requiresOwnerApproval = true; }, ({ req }) => { req.acceptance[0].status = 'failed'; },
    ({ req }) => { req.acceptance[0].text += 'edited'; }, ({ req }) => { req.status = 'awaiting_decision'; },
    ({ req }) => { req.updatedAt = '2026-12-13T00:00:00Z'; }, ({ req }) => { req.withdrawnAt = req.updatedAt; },
    ({ deps }) => { deps.decisions.hasOpen = () => true; }, ({ p }) => { p.archivedAt = 'already'; },
  ]) {
    const state = fixture();
    change(state);
    assert.deepEqual(reconcileCheckedReturns(state.deps), [], change.toString());
    assert.equal(state.p.version, 2);
  }
});

test('live store list() and one-sided links guard the Session in both directions', () => {
  const { deps, req, f, s, e } = fixture();
  const live = () => buildLifecycleContextMap({ ...deps, projectStore: deps.projects }).forSession(s);
  req.sessionIds = [];
  assert.equal(live().hasOpenRequirement, true);
  req.sessionIds = [s.id];
  delete f.linkedSessionId;
  f.status = 'in_progress';
  assert.equal(live().hasOpenFollowup, true);
  f.status = 'completed_pending_owner';
  req.status = 'completed';
  req.acceptance[0].status = 'passed';
  assert.equal(live().hasOpenRequirement, false);
  assert.equal(live().hasOpenFollowup, false);
  assert.equal(live().hasReviewerVerdict, true);
  e.at = '2026-12-11T00:00:00Z';
  e.ackedAt = '2026-12-13T00:00:00Z';
  assert.equal(live().hasReviewerVerdict, false, 'late acknowledgement of an older event');
  e.at = e.ackedAt;
  e.key += ':old';
  assert.equal(live().hasReviewerVerdict, false, 'wrong return key');
});

test('execution and acceptance projects cannot be spliced; shared Sessions cannot choose arbitrary siblings', () => {
  const { f, e } = fixture();
  const other = { id: 'fup_b', target: { projectId: 'prj_b', requirementId: 'req_b' } };
  assert.deepEqual(returnTarget(e, { projectId: 'prj_work' }, [other, f]), f.target);
  assert.equal(returnTarget({}, { projectId: 'prj_work' }, [other, f]).requirementId, null);
  assert.deepEqual(returnTarget(other.target, {}, [f]), other.target);
});
