import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { snapshot } from '../src/sessions/daemon.mjs';
import { sessionEvent } from '../src/monet/events.mjs';
import { loadFlowConfig } from '../src/flow/config.mjs';
import { createFlowPipeline } from '../src/flow/pipeline.mjs';
import { createFlowRequirements } from '../src/flow/requirements.mjs';
import { createFlowStore } from '../src/flow/store.mjs';
import { failureProposalKey, proposalKeyOf, proposeImprovement } from '../src/flow/failure-index.mjs';
import { createProjectStore } from '../src/routes/projects.mjs';
import { createDecisionStore } from '../src/decisions/store.mjs';
import { createFindingStore } from '../src/findings/store.mjs';
import { createMonetInbox } from '../src/monet/inbox.mjs';
import { gateChecks, minimalEnv } from '../src/verify/gate.mjs';
import { isRunnableCommand } from '../src/verify/laa-verify.mjs';

const P = 'prj_aaaaaaaaaaaa';
const T0 = Date.parse('2026-12-07T01:00:00.000Z');
const MONET = { kind: 'monet' };
const ROSTER = `roles:
  - id: cto
    name: Ada
    company: { seat: member, work: [implementation], lens: "実現性" }
`;

function dirFor(t) {
  const dir = mkdtempSync(join(tmpdir(), 'empty-rework-guard-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
}

test('daemon snapshot & sessionEvent: capacity-queued idle sessions stay waiting_capacity and never emit session.returned', () => {
  const queuedAgent = {
    id: '01a24bc6-756f-8b48-b4b7-71a745cb9787',
    title: 'Queued task',
    provider: 'antigravity',
    model: 'gemini-4-neon',
    status: 'idle',
    activeTurn: null,
    waiting: { reason: 'slots_full', detail: '9 running + 1 build >= 10', since: '2026-12-06T19:30:04.134Z', position: 38 },
    queued: 1,
    attentionReason: 'finished',
    updatedAt: '2026-12-06T19:30:04.122Z',
  };
  const snap = snapshot(queuedAgent, T0);
  assert.equal(snap.phase, 'waiting_capacity');
  assert.equal(snap.queued, 1);
  assert.equal(snap.waiting.reason, 'slots_full');
  assert.equal(snap.waiting.position, 38);

  // Even if a stale row still had phase=awaiting_review with waiting/queued set, sessionEvent suppresses it.
  assert.equal(sessionEvent({
    current: { id: 'ses_1', phase: 'awaiting_review', waiting: snap.waiting, queued: 1, attentionReason: 'finished' },
    reconciled: true,
  }), null);
  assert.equal(sessionEvent({
    current: { id: 'ses_1', phase: 'awaiting_review', waiting: null, queued: 2, attentionReason: 'finished' },
    previous: 'running',
  }), null);
  // Unstarted reconcile row with explicit attentionReason: null never fires session.returned.
  assert.equal(sessionEvent({
    current: { id: 'ses_1', phase: 'awaiting_review', waiting: null, queued: 0, attentionReason: null },
    reconciled: true,
  }), null);
  // Real error with waiting still emits session.error so usage_limit errors are not hidden.
  const errSnap = snapshot({ ...queuedAgent, status: 'error' }, T0);
  assert.equal(errSnap.phase, 'error');
  const errEvt = sessionEvent({
    current: { id: 'ses_1', phase: 'error', waiting: errSnap.waiting, queued: 4, attentionReason: 'error' },
    reconciled: true,
  });
  assert.equal(errEvt?.kind, 'session.error');
});

test('pipeline: capacity-queued and empty-return sessions never increment pkg.rework or raise 手直しが収束しません', async (t) => {
  const dir = dirFor(t);
  let clock = T0;
  const now = () => clock;
  const iso = () => new Date(clock).toISOString();
  writeFileSync(join(dir, 'roster.yaml'), ROSTER);
  writeFileSync(join(dir, 'override.json'), JSON.stringify({
    retryMs: 0,
    staff: { rosterFile: join(dir, 'roster.yaml') },
    guards: { failureIndex: { enabled: true } },
  }));
  const config = () => loadFlowConfig({ file: join(dir, 'override.json'), apiOverride: false });
  const projects = createProjectStore({ file: join(dir, 'projects.json'), now });
  projects.mutate((all) => {
    all[P] = { id: P, name: '案件Q', nameSource: 'owner', version: 1, createdAt: iso(), updatedAt: iso(), requirements: [] };
  });
  const rows = new Map();
  const sessionStore = { get: (id) => (rows.has(id) ? structuredClone(rows.get(id)) : null), all: () => [...rows.values()].map((r) => structuredClone(r)) };
  const decisionStore = createDecisionStore({ dir, now });
  const findingStore = createFindingStore({ dir, now });
  const inbox = createMonetInbox({ dir, now });
  const flows = createFlowStore({ dir, now });
  const requirements = createFlowRequirements({ projects, now });
  const calls = { send: [] };
  let replyText = '';
  let liveObserved = null;
  const runners = {
    async runStaff() { return { state: 'done', ms: 1, position: 'go', evidence: '', risk: '', alternative: 'none', ask: 'none', scope: '', acceptance: ['テストが通る'] }; },
    async startSession(input) {
      const id = `ses_${createHash('sha256').update(input.requestId).digest('hex').slice(0, 16)}`;
      rows.set(id, { id, name: input.name, phase: 'running', projectId: input.projectId, profile: input.profile, waiting: { reason: 'slots_full', position: 5 }, queued: 1, delegate: { origin: 'laa-bridge', sessionId: `agent-${id}` }, attentionTimestamp: null, attentionReason: null });
      return { sessionId: id, created: true };
    },
    async lastReply() { return replyText; },
    async observeStatus() { return liveObserved; },
    async send(input) { calls.send.push(input); return { queued: false }; },
    async stop() {},
  };
  const pipeline = createFlowPipeline({
    flows, inbox, requirements, projects, sessionStore, decisionStore, findingStore, runners, config, now,
  });

  const { flow } = await pipeline.start({
    projectId: P,
    requestId: 'r-empty-guard-1',
    title: '空返却ループの根治を確認する',
    size: 'S',
    dryStaff: true,
  });
  await pipeline.idle();
  await pipeline.tick();
  await pipeline.idle();
  await pipeline.tick();
  await pipeline.idle();

  const sid = flows.get(flow.id).packages[0].sessionId;
  // 1) While waiting for Mac mini capacity, ticks and transitions must NOT create inbox events.
  clock += 5000;
  pipeline.onTransition({ previous: 'running', current: { ...rows.get(sid), phase: 'awaiting_review', attentionTimestamp: iso(), attentionReason: 'finished' } });
  await pipeline.tick();
  assert.equal(inbox.list({ state: 'new', handler: 'monet' }).length, 0);
  assert.equal(flows.get(flow.id).packages[0].rework, 0);

  // 2) If a premature event reaches claim while live observe says waiting, claim defers it cleanly.
  Object.assign(rows.get(sid), { waiting: null, queued: 0, phase: 'awaiting_review', attentionTimestamp: iso(), attentionReason: 'finished' });
  liveObserved = { phase: 'running', waiting: { reason: 'slots_full', position: 3 }, queued: 1 };
  pipeline.onTransition({ previous: 'running', current: structuredClone(rows.get(sid)) });
  const claimedWhileWaiting = await pipeline.claim({ caller: MONET });
  assert.equal(claimedWhileWaiting.events.length, 0);
  assert.equal(flows.get(flow.id).packages[0].state, 'running');
  assert.equal(decisionStore.all().length, 0);

  // 3) Genuinely idle session returning empty text (or capacity notice only) 3 times:
  //    never increments pkg.rework, never files a '手直しが収束しません' Decision Board card!
  liveObserved = { phase: 'awaiting_review', waiting: null, queued: 0 };
  replyText = '[Notice] Waiting for Mac mini capacity: other sessions are already waiting.';
  for (let i = 1; i <= 3; i += 1) {
    clock += 5000;
    Object.assign(rows.get(sid), { phase: 'awaiting_review', attentionTimestamp: iso(), attentionReason: 'finished' });
    pipeline.onTransition({ previous: 'running', current: structuredClone(rows.get(sid)) });
    const { events } = await pipeline.claim({ caller: MONET });
    assert.equal(events.length, 1);
    const res = await pipeline.applyVerdict(events[0].id, {
      verdict: 'rework',
      note: '空返却のため差し戻し',
      followup: 'Return a complete Handoff Slip.',
    }, { caller: MONET });
    if (i <= 2) {
      assert.equal(res.applied, 'empty_retry');
      assert.equal(flows.get(flow.id).packages[0].rework, 0);
      assert.equal(flows.get(flow.id).packages[0].emptyRetries, i);
      assert.match(calls.send.at(-1).text, /ORIGINAL BRIEF:/);
      assert.match(calls.send.at(-1).text, /never directly under \/tmp/);
    } else {
      assert.equal(res.applied, 'stopped');
      assert.equal(res.stopReason, 'empty_output_exhausted');
    }
  }
  assert.equal(flows.get(flow.id).packages[0].rework, 0);
  assert.equal(decisionStore.all().filter((d) => d.title === '手直しが収束しません').length, 0);
});

test('verify gate & failure index: PATH includes ~/.local/bin, repo cwd honored, syntax/placeholders rejected, findings consolidated by class', (t) => {
  const dir = dirFor(t);
  const env = minimalEnv({ PATH: '/usr/bin:/bin', HOME: '/Users/laa' });
  assert.ok(env.PATH.split(':').includes('/Users/laa/.local/bin'));

  const checks = gateChecks({ status: 'in_progress', acceptance: [{ id: 'a1', check: 'true' }] }, { home: '/tmp', repo: dir });
  assert.equal(checks[0].cwd, dir);

  // Syntax errors, <placeholders>, and non-executable relative paths become non-runnable (human_visual).
  assert.equal(isRunnableCommand('for p in a; do echo (broken'), false);
  assert.equal(isRunnableCommand('laa-offload verify <theme> --target ultra'), false);
  assert.equal(isRunnableCommand('bridge/src/flow/requirement-flow.json'), false);
  assert.equal(isRunnableCommand('true'), true);

  // Class-based consolidation: exit=127/126 verify_gate failures consolidate to ONE Finding;
  // ordinary exit=1 / rework failures return null and do not create noisy Findings.
  const findingStore = createFindingStore({ dir, now: () => T0 });
  const e1 = { id: 'fai_1', packageId: 'wp1', kind: 'verify_gate', cause: 'verify_env', causeCount: 1, signature: 'laa-verify:a1:command:failed:exit=127:', signatureKey: '1111111111111111', count: 3, preconditions: ['profile=neon-high'], refutation: 'pass', at: new Date(T0).toISOString(), firstAt: new Date(T0).toISOString() };
  const e2 = { id: 'fai_2', packageId: 'wp2', kind: 'verify_gate', cause: 'verify_env', causeCount: 1, signature: 'laa-verify:d4:command:failed:exit=126:|d5:command:failed:exit=1:', signatureKey: '2222222222222222', count: 4, preconditions: ['profile=opus-high'], refutation: 'pass', at: new Date(T0 + 1000).toISOString(), firstAt: new Date(T0 + 1000).toISOString() };
  const e3 = { id: 'fai_3', packageId: 'wp2', kind: 'verify_gate', cause: 'verify_checks', causeCount: 2, signature: 'laa-verify:a1:command:failed:exit=1:', signatureKey: '3333333333333333', count: 2, preconditions: ['profile=opus-high'], refutation: 'pass', at: new Date(T0).toISOString() };
  const e4 = { id: 'fai_4', packageId: 'wp2', kind: 'rework', cause: 'rework', causeCount: 2, signature: 'rework:a5:x', signatureKey: '4444444444444444', count: 2, preconditions: ['profile=opus-high'], refutation: 'pass', at: new Date(T0).toISOString() };
  assert.equal(proposalKeyOf(e1), 'flow-failure-proposal:verify-env');
  assert.equal(proposalKeyOf(e2), 'flow-failure-proposal:verify-env');
  assert.equal(failureProposalKey(e1), 'flow-failure-proposal:verify-env');
  assert.equal(proposalKeyOf(e3), null);
  assert.equal(proposalKeyOf(e4), null);
  assert.equal(proposeImprovement({ entry: e1, entries: [e1], findingStore }), null);
  const f1 = proposeImprovement({ entry: e2, entries: [e1, e2], findingStore });
  const f2 = proposeImprovement({ entry: e2, entries: [e1, e2], findingStore });
  assert.equal(f1.id, f2.id);
  assert.equal(proposeImprovement({ entry: e3, entries: [e1, e2, e3], findingStore }), null);
  assert.equal(proposeImprovement({ entry: e4, entries: [e1, e2, e4], findingStore }), null);
  assert.equal(findingStore.all().length, 1);
});

test('verify gate: unrunnable exit=127 check hands back to Monet as check_unrunnable without auto-reworking worker', async (t) => {
  const dir = dirFor(t);
  let clock = T0;
  const now = () => clock;
  const iso = () => new Date(clock).toISOString();
  writeFileSync(join(dir, 'roster.yaml'), ROSTER);
  writeFileSync(join(dir, 'override.json'), JSON.stringify({
    retryMs: 0,
    staff: { rosterFile: join(dir, 'roster.yaml') },
    guards: { failureIndex: { enabled: true } },
  }));
  const config = () => loadFlowConfig({ file: join(dir, 'override.json'), apiOverride: false });
  const projects = createProjectStore({ file: join(dir, 'projects.json'), now });
  projects.mutate((all) => {
    all[P] = { id: P, name: '案件U', nameSource: 'owner', version: 1, createdAt: iso(), updatedAt: iso(), requirements: [] };
  });
  const rows = new Map();
  const sessionStore = { get: (id) => (rows.has(id) ? structuredClone(rows.get(id)) : null), all: () => [...rows.values()].map((r) => structuredClone(r)) };
  const decisionStore = createDecisionStore({ dir, now });
  const findingStore = createFindingStore({ dir, now });
  const inbox = createMonetInbox({ dir, now });
  const flows = createFlowStore({ dir, now });
  const requirements = createFlowRequirements({ projects, now });
  const calls = { send: [], wake: [] };
  const runners = {
    async runStaff() { return { state: 'done', ms: 1, position: 'go', evidence: '', risk: '', alternative: 'none', ask: 'none', scope: '', acceptance: ['確認'] }; },
    async startSession(input) {
      const id = `ses_${createHash('sha256').update(input.requestId).digest('hex').slice(0, 16)}`;
      rows.set(id, { id, name: input.name, phase: 'running', projectId: input.projectId, profile: input.profile, delegate: { origin: 'laa-bridge', sessionId: `agent-${id}` }, attentionTimestamp: null });
      return { sessionId: id, created: true };
    },
    async lastReply() { return 'RESULT: done\nCHANGED: a.mjs\nVERIFIED: ok\nRESIDUAL: none\nNEEDS_OWNER: none'; },
    async send(input) { calls.send.push(input); return { queued: false }; },
    async stop() {},
  };
  const verifyGate = {
    enabled: () => true,
    run: async ({ checks }) => ({
      evidence: {
        verdict: 'rework',
        contentHash: 'deadbeef12345678',
        finishedAt: iso(),
        summary: { passed: [], failed: [checks[0].id], errors: [], deferred: [] },
        checks: [{ id: checks[0].id, type: 'command', status: 'failed', exitCode: 127, output: 'sh: missing-cli: command not found' }],
      },
      path: join(dir, 'ev.json'),
    }),
  };
  const pipeline = createFlowPipeline({
    flows, inbox, requirements, projects, sessionStore, decisionStore, findingStore, runners, config, verifyGate,
    onMonetEvent: (e) => calls.wake.push(e), now,
  });
  const { flow } = await pipeline.start({ projectId: P, requestId: 'r-unrunnable-1', title: '実行不能チェックの保護', size: 'S', dryStaff: true });
  await pipeline.idle(); await pipeline.tick(); await pipeline.idle(); await pipeline.tick(); await pipeline.idle();
  const reqId = flows.get(flow.id).requirementIds[0];
  requirements.update(P, reqId, { acceptance: [{ id: 'a1', text: 'CLI実行', check: 'true', status: 'open' }] }, 'bridge');
  const sid = flows.get(flow.id).packages[0].sessionId;
  clock += 1000;
  Object.assign(rows.get(sid), { phase: 'awaiting_review', attentionTimestamp: iso(), attentionReason: 'finished' });
  const ev = pipeline.onTransition({ previous: 'running', current: structuredClone(rows.get(sid)) });
  await pipeline.idle();
  const after = inbox.get(ev.id);
  assert.equal(after.handler, 'monet');
  assert.equal(after.packet.verification.state, 'check_unrunnable');
  assert.equal(calls.send.length, 0, 'unrunnable check must NOT auto-rework worker');
  assert.equal(findingStore.all().length, 0, 'first unrunnable occurrence (<2) records index without opening card yet');
  // Second unrunnable occurrence reaches summed causeCount >= 2 and creates one aggregated card.
  clock += 1000;
  Object.assign(rows.get(sid), { phase: 'awaiting_review', attentionTimestamp: iso(), attentionReason: 'finished' });
  pipeline.onTransition({ previous: 'running', current: structuredClone(rows.get(sid)) });
  await pipeline.idle();
  assert.equal(calls.send.length, 0, 'repeated unrunnable check must still NOT auto-rework worker');
  assert.equal(findingStore.all().length, 1);
  assert.equal(findingStore.all()[0].requestId, 'flow-failure-proposal:verify-env');
});
