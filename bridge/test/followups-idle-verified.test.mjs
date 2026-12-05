import test from 'node:test';
import assert from 'node:assert/strict';
import { collectVerifiedSessionIds, evaluateFollowupTriggers } from '../src/all-staff-followups.mjs';

const UUID = '01a23214-8993-8c0d-ba49-5b463827aff1';
const waiting = (sessionIds) => ({ id: 'fup_000000000001', title: 't', status: 'waiting', trigger: { type: 'session_completed', sessionIds }, target: {} });
const sessions = (overrides = {}) => new Map([['ses_aa', { id: 'ses_aa', phase: 'awaiting_review', daemonStatus: 'idle', delegate: { sessionId: UUID }, ...overrides }]]);

test('an idle session is not completed without a verification', () => {
  const result = evaluateFollowupTriggers([waiting([UUID])], { sessionsById: sessions() });
  assert.equal(result.transitions.length, 0);
});

test('an idle session whose return was verified completes the trigger, by Bridge id or Work UUID', () => {
  for (const verified of [['ses_aa'], [UUID.toUpperCase()]]) {
    const result = evaluateFollowupTriggers([waiting([UUID])], { sessionsById: sessions(), verifiedSessionIds: verified });
    assert.equal(result.transitions.length, 1, verified[0]);
    assert.equal(result.transitions[0].to, 'ready');
  }
  const byBridgeId = evaluateFollowupTriggers([waiting(['ses_aa'])], { sessionsById: sessions({ phase: 'stopped', daemonStatus: 'closed' }), verifiedSessionIds: [UUID] });
  assert.equal(byBridgeId.transitions.length, 1);
});

test('a running session is never completed by a verification', () => {
  const result = evaluateFollowupTriggers([waiting([UUID])], { sessionsById: sessions({ phase: 'running', daemonStatus: 'running' }), verifiedSessionIds: ['ses_aa'] });
  assert.equal(result.transitions.length, 0);
});

test('treatAwaitingReviewAsCompleted and archive rules are unchanged', () => {
  assert.equal(evaluateFollowupTriggers([waiting([UUID])], { sessionsById: sessions(), treatAwaitingReviewAsCompleted: true }).transitions.length, 1);
  assert.equal(evaluateFollowupTriggers([waiting([UUID])], { sessionsById: sessions({ archivedAt: 'x', phase: 'running' }) }).transitions.length, 1);
});

test('collectVerifiedSessionIds takes the latest verdict per session from the inbox and laa-verify evidence', () => {
  const events = [
    { kind: 'session.returned', state: 'acked', sessionId: 'ses_a', ackedAt: '2026-12-01T00:00:00Z', verdict: { verdict: 'verified' } },
    { kind: 'session.returned', state: 'acked', sessionId: 'ses_b', ackedAt: '2026-12-01T00:00:00Z', verdict: { verdict: 'verified' } },
    { kind: 'session.returned', state: 'acked', sessionId: 'ses_b', ackedAt: '2026-12-02T00:00:00Z', verdict: { verdict: 'rework' } },
    { kind: 'session.returned', state: 'acked', sessionId: 'ses_c', ackedAt: '2026-12-01T00:00:00Z', verdict: { verdict: 'noted' } },
    { kind: 'session.error', state: 'acked', sessionId: 'ses_d', verdict: { verdict: 'verified' } },
    { kind: 'session.returned', state: 'claimed', sessionId: 'ses_e', verdict: null },
  ];
  const evidence = [
    { verifiedBy: 'code:laa-verify', sessionId: 'ses_c', verdict: 'passed', finishedAt: '2026-12-03T00:00:00Z' },
    { verifiedBy: 'code:laa-verify', sessionId: 'ses_a', verdict: 'rework', finishedAt: '2026-12-03T00:00:00Z' },
    { verifiedBy: 'monet', sessionId: 'ses_f', verdict: 'passed', finishedAt: '2026-12-03T00:00:00Z' },
  ];
  assert.deepEqual(collectVerifiedSessionIds({ inboxEvents: events, evidence }).sort(), ['ses_c']);
  assert.deepEqual(collectVerifiedSessionIds({ inboxEvents: events }).sort(), ['ses_a']);
  assert.deepEqual(collectVerifiedSessionIds(), []);
});
