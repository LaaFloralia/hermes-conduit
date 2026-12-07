import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { startBridge } from './helpers.mjs';

function monetCredentials(token = 'monet-test-token-r1r4') {
  return { token, hash: createHash('sha256').update(token).digest('hex') };
}
import { createSessionStore } from '../src/sessions/store.mjs';
import { createSessionService } from '../src/sessions/service.mjs';
import { createFlowStore } from '../src/flow/store.mjs';
import { createFlowPipeline } from '../src/flow/pipeline.mjs';
import { createFlowRequirements } from '../src/flow/requirements.mjs';
import { loadFlowConfig } from '../src/flow/config.mjs';
import { createProjectStore } from '../src/routes/projects.mjs';
import { createDecisionStore } from '../src/decisions/store.mjs';
import { createDecisionService } from '../src/decisions/service.mjs';
import { createMonetInbox } from '../src/monet/inbox.mjs';
import { createCompletionReporter } from '../src/notify/completion-report.mjs';
import {
  createAllStaffFollowupStore,
  evaluateFollowupTriggers,
  syncTargetRequirementFromFollowup,
} from '../src/all-staff-followups.mjs';
import { detectReportDebt } from '../src/all-staff-report-debt.mjs';
import { followupsCommand } from '../src/cli-followups.mjs';

const P = 'prj_111111111111';
const MONET = { kind: 'monet', label: 'test' };
const ROSTER = 'roles:\n  - id: cto\n    name: テストCTO\n    active: true\n    always_in_meeting: true\n';
const SLIP = 'RESULT: done\nREQUEST: ok\nCHANGED: a.mjs\nVERIFIED: npm test\nRESIDUAL: none\nNEEDS_OWNER: none\n';

function tmpDir(t, prefix) {
  const dir = mkdtempSync(join(tmpdir(), prefix));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
}

// --- R1: Bloat Prevention ----------------------------------------------------

test('R1 sessionStore.prune compacts old archived rows and prunes old deleted rows while preserving favorites and 410 stream cursors', (t) => {
  const dir = tmpDir(t, 'laa-r1-session-store-');
  const day = 86_400_000;
  let clock = Date.parse('2026-12-01T00:00:00Z');
  const store = createSessionStore({ file: join(dir, 'sessions.json'), now: () => clock });

  const base = (id, overrides = {}) => ({
    id,
    requestId: `req-${id}`,
    requestDigest: `dig-${id}`,
    projectId: P,
    workspaceId: 'home',
    cwd: '/Users/laa',
    name: `Session ${id}`,
    profile: 'neon-high',
    phase: 'closed',
    version: 1,
    favorite: false,
    archivedAt: null,
    daemonArchivedAt: null,
    daemonDeletedAt: null,
    initialInstruction: { text: 'X'.repeat(5000), createdAt: new Date(clock).toISOString(), source: 'Bridge' },
    outbox: [
      { id: 'm1', status: 'sent', text: 'sent payload' },
      { id: 'm2', status: 'queued', text: 'queued payload' },
    ],
    modelLog: [
      { provider: 'antigravity', model: 'gemini-4-neon', from: '2026-12-01T00:00:00Z', to: '2026-12-01T00:05:00Z' },
      { provider: 'antigravity', model: 'gemini-4-neon', from: '2026-12-01T00:10:00Z', to: '2026-12-01T00:15:00Z' },
    ],
    pending: { hash: 'old-pending' },
    result: 'R'.repeat(1000),
    createdAt: new Date(clock).toISOString(),
    updatedAt: new Date(clock).toISOString(),
    ...overrides,
  });

  store.create({
    record: base('ses_0000000000000001', { daemonArchivedAt: '2026-12-01T00:00:00Z' }),
    events: [{ type: 'session.created', payload: {} }],
  });
  store.create({
    record: base('ses_0000000000000002', { daemonArchivedAt: '2026-12-01T00:00:00Z', favorite: true }),
    events: [{ type: 'session.created', payload: {} }],
  });
  store.create({
    record: base('ses_0000000000000003', { daemonDeletedAt: '2026-12-01T00:00:00Z' }),
    events: [{ type: 'session.created', payload: {} }],
  });

  // Advance 8 days (> 7d compact threshold, < 30d deleted prune threshold) and trigger prune via a fresh record.
  clock += 8 * day;
  store.create({ record: base('ses_0000000000000004', { phase: 'running', archivedAt: null }) });

  const oldArchived = store.get('ses_0000000000000001');
  assert.ok(oldArchived, 'archived row remains for Paseo directory reconcile');
  assert.equal(oldArchived.initialInstruction, undefined, 'initialInstruction stripped after 7d');
  assert.deepEqual(oldArchived.outbox, [{ id: 'm2', status: 'queued', text: 'queued payload' }], 'only sent outbox entries stripped');
  assert.equal(oldArchived.modelLog.length, 1, 'modelLog collapsed to tail entry');
  assert.equal(oldArchived.modelLog[0].to, '2026-12-01T00:15:00Z');
  assert.deepEqual(oldArchived.pending, { hash: 'old-pending' }, 'pending summary kept: the directory sync compares it');
  assert.ok(oldArchived.result.length <= 512);
  // Stream cursor monotonicity (410 gap detection) stays intact while session row exists.
  assert.equal(store.headSeq('ses_0000000000000001'), 1);
  assert.equal(store.oldestSeq('ses_0000000000000001'), 2);

  // Favorite session is untouched.
  const fav = store.get('ses_0000000000000002');
  assert.equal(fav.initialInstruction.text.length, 5000);
  assert.equal(fav.modelLog.length, 2);

  // Advance to 35 days (> 30d deleted prune threshold).
  clock += 27 * day;
  store.update('ses_0000000000000004', () => []);
  assert.equal(store.get('ses_0000000000000003'), null, 'deleted session older than 30d is pruned');
  assert.equal(store.headSeq('ses_0000000000000003'), 0, 'orphaned stream cleaned with deleted session');
});

test('R1 flowStore compacts verified/closed flows and losslessly archives closed overflow to JSONL', (t) => {
  const dir = tmpDir(t, 'laa-r1-flow-store-');
  let clock = Date.parse('2026-12-01T00:00:00Z');
  const store = createFlowStore({ dir, now: () => clock, keepClosedMax: 2, compactClosedAfterMs: 3600_000 });

  const makeClosed = (reqId, state = 'reported', extra = {}) => {
    clock += 1000;
    const { flow } = store.create({
      projectId: P,
      requestId: reqId,
      size: 'S',
      risk: [],
      request: { title: `要件 ${reqId}`, details: null, ownerText: null, repo: null, refs: [] },
    });
    store.advance(flow.id, 'intake', state, {
      packages: [{
        id: 'wp1',
        requirementId: 'req_000000000001',
        title: '作業1',
        state: state === 'reported' ? 'verified' : 'stopped',
        task: { prompt: 'T'.repeat(4000) },
        prompt: 'P'.repeat(2000),
      }],
      ...extra,
    });
    return flow.id;
  };

  const f1 = makeClosed('r1', 'reported');
  const f2 = makeClosed('r2', 'withdrawn');
  const fStopped = makeClosed('r-stopped', 'failed', { failure: { step: 'package:wp1', code: 'package_stopped', count: 1, at: new Date(clock).toISOString() } });
  // Advance 2 hours so closed flows pass compactClosedAfterMs, then add f3 to exceed keepClosedMax=2.
  clock += 2 * 3600_000;
  const f3 = makeClosed('r3', 'reported');
  // Trigger one more mutate so f3's verified package task is also compacted.
  store.update(f3, () => {});

  assert.equal(store.get(f1), null, 'oldest closed flow evicted when exceeding keepClosedMax');
  assert.ok(store.get(f2), 'second closed flow kept');
  assert.ok(store.get(f2).packages[0].task === null && store.get(f2).packages[0].prompt.length <= 500, 'old closed flow compacted');
  assert.ok(store.get(f3).packages[0].task === null, 'verified package task cleared immediately');
  assert.ok(store.get(fStopped), 'reopenable package_stopped failed flow is never evicted by keepClosedMax');
  assert.equal(store.get(fStopped).packages[0].task.prompt.length, 4000, 'reopenable package_stopped task preserved');

  const archiveLines = readFileSync(join(dir, 'requirement-flows-archive.jsonl'), 'utf8').trim().split('\n');
  assert.equal(archiveLines.length, 1);
  const archived = JSON.parse(archiveLines[0]);
  assert.equal(archived.id, f1);
  assert.ok(archived.archivedAt);
});

test('R1 followupStore.sweep caps promises and confirmations maps at 2000 entries', (t) => {
  const dir = tmpDir(t, 'laa-r1-fup-caps-');
  const clock = Date.parse('2026-12-08T00:00:00Z');
  const store = createAllStaffFollowupStore({ file: join(dir, 'all-staff-followups.json'), now: () => clock });
  store.mutate((doc) => {
    doc.promises = {};
    doc.confirmations = {};
    for (let i = 0; i < 2050; i += 1) {
      const uid = i.toString(16).padStart(32, '0');
      const at = new Date(clock - (2050 - i) * 1000).toISOString();
      doc.promises[uid] = { followupId: null, covered: true, at };
      doc.confirmations[uid] = { followupId: null, answered: true, covered: true, at };
    }
  });
  store.sweep({ nowMs: clock });
  const raw = JSON.parse(readFileSync(join(dir, 'all-staff-followups.json'), 'utf8'));
  assert.equal(Object.keys(raw.promises).length, 2000);
  assert.equal(Object.keys(raw.confirmations).length, 2000);
  // Oldest (0x0) evicted, newest (2049) retained.
  assert.equal(raw.promises['0'.repeat(32)], undefined);
  assert.ok(raw.promises[(2049).toString(16).padStart(32, '0')]);
});

// --- R2 + R3 + R4: Flow Pipeline Lifecycle -----------------------------------

function flowHarness(t) {
  const dir = tmpDir(t, 'laa-r234-flow-');
  const clock = { now: Date.parse('2026-12-08T00:00:00Z') };
  const now = () => clock.now;
  const iso = () => new Date(clock.now).toISOString();
  writeFileSync(join(dir, 'roster.yaml'), ROSTER);
  writeFileSync(join(dir, 'override.json'), JSON.stringify({ retryMs: 0, staff: { rosterFile: join(dir, 'roster.yaml') } }));
  const config = () => loadFlowConfig({ file: join(dir, 'override.json') });
  const projects = createProjectStore({ file: join(dir, 'projects.json'), now });
  projects.mutate((all) => {
    all[P] = { id: P, name: '案件A', nameSource: 'owner', version: 1, createdAt: iso(), updatedAt: iso(), requirements: [] };
  });
  const rows = new Map();
  const sessionStore = {
    get: (id) => (rows.has(id) ? structuredClone(rows.get(id)) : null),
    all: () => [...rows.values()].map((r) => structuredClone(r)),
  };
  const decisionStore = createDecisionStore({ dir, now });
  const decisions = createDecisionService({ store: decisionStore, sessionStore, notify: null, now });
  const inbox = createMonetInbox({ dir, now, leaseMs: config().inbox.leaseMs, maxAttempts: config().inbox.maxAttempts });
  const flows = createFlowStore({ dir, now });
  const requirements = createFlowRequirements({ projects, now });
  const followups = createAllStaffFollowupStore({ file: join(dir, 'all-staff-followups.json'), now });
  const calls = { start: [], send: [], stop: [], archive: [], reports: [] };
  const replies = new Map();
  const runners = {
    async runStaff() { return { state: 'absent', reason: 'dry', ms: 0 }; },
    async startSession(input) {
      calls.start.push(structuredClone(input));
      const id = `ses_${createHash('sha256').update(input.requestId).digest('hex').slice(0, 16)}`;
      const created = !rows.has(id);
      if (created) {
        rows.set(id, {
          id,
          name: input.name,
          phase: 'running',
          daemonStatus: 'running',
          projectId: input.projectId,
          profile: input.profile,
          delegate: { origin: 'laa-bridge', sessionId: `agent-${id}` },
          attentionTimestamp: null,
          favorite: false,
          archivedAt: null,
          daemonArchivedAt: null,
          daemonDeletedAt: null,
        });
      }
      return { sessionId: id, created };
    },
    async lastReply(id) { return replies.get(id) ?? SLIP; },
    async send(input) { calls.send.push(input); return { queued: false }; },
    async stop(id) {
      calls.stop.push(id);
      const row = rows.get(id);
      if (row) { row.phase = 'stopped'; row.daemonStatus = 'idle'; }
    },
    async archive(id) {
      calls.archive.push(id);
      const row = rows.get(id);
      if (row) row.archivedAt = iso();
    },
  };
  const reporter = createCompletionReporter({
    resolveCaller: (c) => (c === MONET ? MONET : null),
    readProject: (id) => projects.get(id),
    readOpenDecisions: () => decisionStore.all(),
    readSessions: () => sessionStore.all(),
    now,
    notify: async (event) => { calls.reports.push(event); return { delivered: true }; },
  });
  const pipeline = createFlowPipeline({
    flows, inbox, requirements, projects, sessionStore, decisionStore, decisions,
    followupStore: followups, runners, config, reporter, now,
  });
  const settle = async () => { await pipeline.idle(); await pipeline.tick(); await pipeline.idle(); await pipeline.tick(); await pipeline.idle(); };
  return { dir, clock, iso, projects, rows, sessionStore, decisionStore, inbox, flows, requirements, followups, calls, replies, pipeline, settle };
}

test('R2+R3+R4 flow pipeline: waives archive session, withdraw archives all sessions, archived packages unblock deadlocked flows, requirementId dedups open flows, and followup matches by requirementId', async (t) => {
  const h = flowHarness(t);

  // R4: Starting two flows with different requestIds for the SAME requirementId deduplicates to the first open flow.
  const req1 = h.requirements.add(P, { title: '重複起動テスト要件', source: 'owner' }, 'bridge');
  const fup1 = h.followups.create({
    title: '要件リンク済みフォローアップ',
    instruction: '要件を完了して報告する',
    status: 'in_progress',
    target: { projectId: P, requirementId: req1.id },
  }, { callerKind: 'monet', projectsById: new Map([[P, h.projects.get(P)]]) });

  const first = await h.pipeline.start({ projectId: P, requestId: 'req-a', requirementId: req1.id, title: '重複起動テスト要件', size: 'S', dryStaff: true });
  await h.settle();
  const second = await h.pipeline.start({ projectId: P, requestId: 'req-b', requirementId: req1.id, title: '重複起動テスト要件', size: 'S', dryStaff: true });
  assert.equal(first.created, true);
  assert.equal(second.created, false);
  assert.equal(second.flow.id, first.flow.id);

  const flow1 = h.flows.get(first.flow.id);
  const pkg1Sid = flow1.packages[0].sessionId;
  assert.ok(pkg1Sid);

  // R3: Session return links to active followup via target.requirementId even though linkedSessionId was never set on fup1.
  h.clock.now += 2000;
  Object.assign(h.rows.get(pkg1Sid), { phase: 'awaiting_review', daemonStatus: 'idle', attentionReason: 'finished', attentionTimestamp: h.iso() });
  const ev = h.pipeline.onTransition({ previous: 'running', current: h.sessionStore.get(pkg1Sid) });
  assert.equal(ev.followupId, fup1.id, 'session.returned matches active followup via target.requirementId');

  // R2: Withdraw archives BOTH busy and already-idle sessions after withdrawing flow decisions.
  const withdrawn = await h.pipeline.withdraw(flow1.id);
  assert.equal(withdrawn.withdrawn, true);
  assert.ok(h.calls.archive.includes(pkg1Sid), 'withdraw archives flow package session');

  // R3: Externally archived package without verification unblocks deadlocked flow cleanly -> package_stopped.
  const req2 = h.requirements.add(P, { title: '外部アーカイブ同期要件', source: 'owner' }, 'bridge');
  const f2Res = await h.pipeline.start({ projectId: P, requestId: 'req-arch', requirementId: req2.id, title: '外部アーカイブ同期要件', size: 'S', dryStaff: true });
  await h.settle();
  const f2 = h.flows.get(f2Res.flow.id);
  const pkg2Sid = f2.packages[0].sessionId;
  h.rows.get(pkg2Sid).daemonArchivedAt = h.iso();
  h.rows.get(pkg2Sid).phase = 'closed';
  await h.pipeline.tick();
  const f2After = h.flows.get(f2.id);
  assert.equal(f2After.packages[0].state, 'stopped');
  assert.equal(f2After.packages[0].stopReason, 'session_archived_or_missing');
  assert.equal(f2After.state, 'failed');
  assert.equal(f2After.failure?.code, 'package_stopped');

  // R2: Waiving a stopped package auto-archives its idle session (when not already archived).
  const req3 = h.requirements.add(P, { title: '免除時アーカイブ要件', source: 'owner' }, 'bridge');
  const f3Res = await h.pipeline.start({ projectId: P, requestId: 'req-waive', requirementId: req3.id, title: '免除時アーカイブ要件', size: 'S', dryStaff: true });
  await h.settle();
  const f3 = h.flows.get(f3Res.flow.id);
  const pkg3Sid = f3.packages[0].sessionId;
  Object.assign(h.rows.get(pkg3Sid), { phase: 'stopped', daemonStatus: 'idle' });
  h.flows.setPackage(f3.id, f3.packages[0].id, (draft) => { draft.state = 'stopped'; draft.stopReason = 'decision_stop'; });
  await h.pipeline.resolvePackage(f3.id, f3.packages[0].id, { action: 'waive', note: '別案で代替済みのため免除', caller: MONET });
  assert.ok(h.calls.archive.includes(pkg3Sid), 'waive auto-archives stopped package session');

  // R2: reconcileOrphanFlowSessions archives unarchived closed-flow sessions while skipping running/favorite/pending-inbox sessions.
  const req4 = h.requirements.add(P, { title: '孤立セッション清掃テスト', source: 'owner' }, 'bridge');
  const f4Res = await h.pipeline.start({ projectId: P, requestId: 'req-orphan', requirementId: req4.id, title: '孤立セッション清掃テスト', size: 'S', dryStaff: true });
  await h.settle();
  const f4 = h.flows.get(f4Res.flow.id);
  const pkg4Sid = f4.packages[0].sessionId;
  Object.assign(h.rows.get(pkg4Sid), { phase: 'awaiting_review', daemonStatus: 'idle', archivedAt: null });
  h.flows.advance(f4.id, f4.state, 'reported', { reportedAt: h.iso() });
  const archivedCount = await h.pipeline.reconcileOrphanFlowSessions({ force: true });
  assert.equal(archivedCount, 1);
  assert.ok(h.calls.archive.includes(pkg4Sid));
});

// --- R4: Session Service In-Flight Coalesce & Active Requirement Guard -------

test('R4 sessionService coalesces concurrent createSession calls and blocks non-owner non-flow duplicate launches on active requirement', async (t) => {
  const dir = tmpDir(t, 'laa-r4-session-svc-');
  const clock = Date.parse('2026-12-08T00:00:00Z');
  const iso = new Date(clock).toISOString();
  const sessionStore = createSessionStore({ file: join(dir, 'sessions.json'), now: () => clock });
  const projects = createProjectStore({ file: join(dir, 'projects.json'), now: () => clock });
  projects.mutate((all) => {
    all[P] = {
      id: P, name: 'Test Project', nameSource: 'owner', version: 1, createdAt: iso, updatedAt: iso,
      requirements: [{ id: 'req_000000000001', title: '要件1', status: 'in_progress', order: 0, sessionIds: [], createdAt: iso, updatedAt: iso }],
    };
  });

  let adapterCalls = 0;
  let releaseCreate;
  const gate = new Promise((resolve) => { releaseCreate = resolve; });
  const adapter = {
    origin: 'laa-bridge',
    async create({ requestId, profile }) {
      adapterCalls += 1;
      await gate;
      return { sessionId: `agent-${adapterCalls}`, requested: { profile, provider: 'antigravity' } };
    },
    async status() { return { phase: 'running', daemonStatus: 'running', modelCheck: { observed: null, runtimeVerified: false } }; },
  };
  const service = createSessionService({
    sessionStore,
    adapter,
    findWorkspace: async () => ({ path: '/Users/laa' }),
    findProject: (id) => projects.get(id),
    choices: () => ({ profiles: [{ id: 'neon-high', provider: 'antigravity', available: true }] }),
    quotaGate: () => ({ decision: 'allow' }),
    outboxPollMs: 0,
    now: () => clock,
  });

  // Concurrent identical requestId coalesces to ONE adapter.create() call.
  const body = { requestId: 'dup-req-1', projectId: P, requirementId: 'req_000000000001', profile: 'neon-high', prompt: 'run task' };
  const p1 = service.createSession({ body, owner: false, flow: false });
  const p2 = service.createSession({ body, owner: false, flow: false });
  // Concurrent different requestId for same requirementId (non-owner, non-flow) is rejected while p1 is in flight!
  await assert.rejects(
    () => service.createSession({ body: { ...body, requestId: 'dup-req-2' }, owner: false, flow: false }),
    (err) => err.status === 409 && err.code === 'requirement_session_active',
  );
  // Concurrent same requestId with different prompt is rejected with request_id_conflict.
  await assert.rejects(
    () => service.createSession({ body: { ...body, prompt: 'different prompt' }, owner: false, flow: false }),
    (err) => err.status === 409 && err.code === 'request_id_conflict',
  );
  releaseCreate();
  const [r1, r2] = await Promise.all([p1, p2]);
  assert.equal(adapterCalls, 1, 'adapter.create must be called exactly once for concurrent identical requestId');
  assert.equal(r1.session.id, r2.session.id);
  assert.equal(r1.created, true);
  assert.equal(r2.created, false);

  // Attach created session to requirement; another non-owner non-flow launch must be blocked with 409.
  projects.mutate((all) => { all[P].requirements[0].sessionIds = [r1.session.id]; });
  await assert.rejects(
    () => service.createSession({ body: { ...body, requestId: 'dup-req-3' }, owner: false, flow: false }),
    (err) => err.status === 409 && err.code === 'requirement_session_active',
  );
  // Flow multi-package launch (`flow: true`) and explicit owner launch (`owner: true`) remain permitted.
  const flowLaunch = await service.createSession({ body: { ...body, requestId: 'flow-pkg-2' }, owner: false, flow: true });
  assert.equal(flowLaunch.created, true);
  assert.equal(adapterCalls, 2);
});

// --- R2 + R3 + R4: End-to-End HTTP + Transition Hook + Followup/Req Sync -----

test('R2+R3+R4 HTTP integration: daemonArchivedAt transition triggers follow-up, report-done/confirm syncs requirement & auto-archives worker session, ETag reflects project edits, trigger blocks duplicate active calls', async (t) => {
  const monet = monetCredentials();
  let archivedViaDaemon = [];
  const bridge = await startBridge({
    monet: { tokenHash: monet.hash },
    sessions: {
      daemon: {
        list: async () => [],
        workspacePins: async () => [],
        exists: async () => true,
        archive: async (agentIds) => { archivedViaDaemon.push(...(Array.isArray(agentIds) ? agentIds : [agentIds])); },
      },
    },
  });
  t.after(() => bridge.close());

  const ownerToken = await bridge.token(['sessions:read', 'sessions:write']);

  // Create project + unlocked requirement.
  const prjRes = await bridge.request('/v1/projects', {
    method: 'POST', token: ownerToken, key: 'prj-sync-e2e', body: { name: '同期検証案件' },
  });
  const projectId = prjRes.body.data.id;
  let etag = prjRes.body.data.etag;
  const reqRes = await bridge.request(`/v1/projects/${projectId}/requirements`, {
    method: 'POST', token: ownerToken, key: 'req-sync-e2e', headers: { 'if-match': etag },
    body: { title: 'セッション管理を最適化する', source: 'owner' },
  });
  const reqId = reqRes.body.data.requirements[0].id;
  etag = reqRes.body.data.etag;

  // Seed two sessions via createSessionStore in bridge.stateDir: one worker session (`createdBy: null`) and one owner-device session (`createdBy: dev_1`).
  const seededStore = createSessionStore({ file: join(bridge.stateDir, 'sessions.json') });
  const iso = new Date().toISOString();
  seededStore.create({
    record: {
      id: 'ses_aaaa000000000001', requestId: 'w1', projectId, workspaceId: 'home', cwd: '/Users/laa',
      name: 'Worker 1', profile: 'neon-high', phase: 'awaiting_review', daemonStatus: 'idle',
      favorite: false, archivedAt: null, daemonArchivedAt: null, daemonDeletedAt: null,
      delegate: { sessionId: '11111111-1111-1111-1111-111111111111' },
      createdBy: null, createdAt: iso, updatedAt: iso,
    },
  });
  seededStore.create({
    record: {
      id: 'ses_bbbb000000000002', requestId: 'w2', projectId, workspaceId: 'home', cwd: '/Users/laa',
      name: 'Owner Session', profile: 'neon-high', phase: 'awaiting_review', daemonStatus: 'idle',
      favorite: false, archivedAt: null, daemonArchivedAt: null, daemonDeletedAt: null,
      delegate: { sessionId: '22222222-2222-2222-2222-222222222222' },
      createdBy: 'dev_owner1', createdAt: iso, updatedAt: iso,
    },
  });
  await bridge.restart();

  // Create followup linked to requirement & worker session (status: in_progress) -> should sync requirement to in_progress + attach sessionId!
  const fupRes = await bridge.request('/v1/monet/all-staff/followups', {
    method: 'POST',
    token: monet.token,
    body: {
      title: 'Session管理の最適化',
      instruction: 'R1-R4を仕上げる',
      status: 'in_progress',
      linkedSessionId: 'ses_aaaa000000000001',
      target: { projectId, requirementId: reqId },
    },
  });
  assert.equal(fupRes.status, 201);
  const fupId = fupRes.body.data.item.id;

  // R4: Non-owner re-trigger of an already in_progress followup returns 409 followup_already_active.
  const dupTrigger = await bridge.request(`/v1/monet/all-staff/followups/${fupId}/trigger`, {
    method: 'POST', token: monet.token, body: {},
  });
  assert.equal(dupTrigger.status, 409);
  assert.equal(dupTrigger.body.error.code, 'followup_already_active');

  // Verify requirement moved to in_progress and attached linkedSessionId.
  const prjMid = await bridge.request(`/v1/projects/${projectId}`, { token: ownerToken });
  const reqMid = prjMid.body.data.requirements.find((r) => r.id === reqId);
  assert.equal(reqMid.status, 'in_progress');
  assert.deepEqual(reqMid.sessionIds, ['ses_aaaa000000000001']);

  // R1 ETag check: GET /followups ETag changes when project version changes!
  const list1 = await bridge.request('/v1/monet/all-staff/followups', { token: ownerToken });
  const etag1 = list1.headers.get('etag');
  assert.ok(etag1);
  const patchPrj = await bridge.request(`/v1/projects/${projectId}`, {
    method: 'PATCH', token: ownerToken, key: 'prj-name-bump',
    headers: { 'if-match': prjMid.body.data.etag ?? prjMid.headers.get('etag') },
    body: { name: '同期検証案件（更新）' },
  });
  assert.equal(patchPrj.status, 200);
  const list2 = await bridge.request('/v1/monet/all-staff/followups', {
    token: ownerToken, headers: { 'if-none-match': etag1 },
  });
  assert.equal(list2.status, 200, 'ETag must NOT return stale 304 after project version changes');
  assert.equal(list2.body.data.items[0].linkedProjectName, '同期検証案件（更新）');

  // Report done (quiet) -> R3 syncs requirement to completed, R2 auto-archives idle worker session!
  const doneRes = await bridge.request(`/v1/monet/all-staff/followups/${fupId}/report-done`, {
    method: 'POST',
    token: monet.token,
    body: { completionSummary: 'R1〜R4の修正とテスト全通過を確認済み', quiet: true },
  });
  assert.equal(doneRes.status, 200);
  assert.equal(doneRes.body.data.item.status, 'completed_pending_owner');

  // R4: Triggering a completed_pending_owner followup returns 409 followup_closed.
  const triggerPending = await bridge.request(`/v1/monet/all-staff/followups/${fupId}/trigger`, {
    method: 'POST', token: ownerToken, body: {},
  });
  assert.equal(triggerPending.status, 409);
  assert.equal(triggerPending.body.error.code, 'followup_closed');

  // R3: Requirement is now completed with verifiedBy: 'monet'.
  const prjDone = await bridge.request(`/v1/projects/${projectId}`, { token: ownerToken });
  const reqDone = prjDone.body.data.requirements.find((r) => r.id === reqId);
  assert.equal(reqDone.status, 'completed');
  assert.equal(reqDone.verifiedBy, 'monet');

  // R2: Worker session was auto-archived, owner-device session was NOT.
  const workerAfter = await bridge.request('/v1/sessions/ses_aaaa000000000001', { token: ownerToken });
  assert.ok(workerAfter.body.data.archivedAt, 'idle worker session auto-archived on followup report-done');
  assert.ok(archivedViaDaemon.includes('11111111-1111-1111-1111-111111111111'));

  // Owner-device session linked to a cancelled followup must NEVER be auto-archived.
  const fupOwner = await bridge.request('/v1/monet/all-staff/followups', {
    method: 'POST', token: monet.token,
    body: { title: '社長セッション保護テスト', instruction: '確認', status: 'in_progress', linkedSessionId: 'ses_bbbb000000000002' },
  });
  await bridge.request(`/v1/monet/all-staff/followups/${fupOwner.body.data.item.id}`, {
    method: 'PATCH', token: monet.token, body: { status: 'cancelled' },
  });
  const ownerSessAfter = await bridge.request('/v1/sessions/ses_bbbb000000000002', { token: ownerToken });
  assert.equal(ownerSessAfter.body.data.archivedAt, null, 'owner-device session must never be auto-archived');
});

test('R3 daemonArchivedAt and requirement completion drive evaluateFollowupTriggers, detectReportDebt, and CLI sync', async (t) => {
  const dir = tmpDir(t, 'laa-r3-sync-');
  const nowMs = Date.parse('2026-12-08T01:00:00Z');
  const iso = new Date(nowMs).toISOString();

  // evaluateFollowupTriggers honors daemonArchivedAt & daemonDeletedAt (even when archivedAt is null).
  const evalRes = evaluateFollowupTriggers(
    [{
      id: 'fup_111111111111',
      status: 'waiting',
      title: 'アーカイブ後フォローアップ',
      trigger: { type: 'session_completed', sessionIds: ['ses_00000000000000aa'] },
      target: {},
    }],
    {
      nowMs,
      sessionsById: new Map([[
        'ses_00000000000000aa',
        { id: 'ses_00000000000000aa', phase: 'awaiting_review', archivedAt: null, daemonArchivedAt: iso },
      ]]),
    },
  );
  assert.equal(evalRes.transitions.length, 1);
  assert.equal(evalRes.transitions[0].to, 'ready');

  // detectReportDebt honors daemonArchivedAt (not running) AND target requirement completed -> work.state='verified'.
  const plan = detectReportDebt({
    items: [
      {
        id: 'fup_222222222222', kind: 'request', status: 'in_progress', title: 'daemonArchivedテスト',
        linkedSessionId: 'ses_00000000000000bb', createdAt: iso, updatedAt: iso,
      },
      {
        id: 'fup_333333333333', kind: 'request', status: 'in_progress', title: '要件完了反映テスト',
        target: { projectId: P, requirementId: 'req_000000000099' }, createdAt: iso, updatedAt: iso,
      },
    ],
    sessionIndex: new Map([[
      'ses_00000000000000bb',
      { id: 'ses_00000000000000bb', phase: 'running', archivedAt: null, daemonArchivedAt: iso },
    ]]),
    projectsById: new Map([[P, {
      id: P,
      requirements: [{ id: 'req_000000000099', status: 'completed', verifiedAt: iso, updatedAt: iso, sessionIds: [] }],
    }]]),
    nowMs: nowMs + 20 * 60_000,
  });
  const wArchived = plan.work.find((w) => w.followupId === 'fup_222222222222');
  assert.equal(wArchived?.work?.state, 'archived', 'daemonArchivedAt overrides stale running phase');
  const wReqDone = plan.work.find((w) => w.followupId === 'fup_333333333333');
  assert.equal(wReqDone?.work?.state, 'verified', 'completed target requirement sets work.state=verified');

  // CLI report-done syncs target requirement to completed.
  const projects = createProjectStore({ file: join(dir, 'projects.json'), now: () => nowMs });
  projects.mutate((all) => {
    all[P] = {
      id: P, name: 'CLI同期案件', nameSource: 'owner', version: 1, createdAt: iso, updatedAt: iso,
      requirements: [{ id: 'req_000000000077', title: 'CLI同期要件', status: 'not_started', order: 0, sessionIds: [], createdAt: iso, updatedAt: iso }],
    };
  });
  let out = '';
  const addCode = await followupsCommand([
    'add', '--title', 'CLI同期', '--instruction', '同期する', '--status', 'in_progress',
    '--target-project', P, '--target-requirement', 'req_000000000077', '--json',
  ], { stateDir: dir, now: () => nowMs, out: (s) => { out += s; }, errOut: () => {} });
  assert.equal(addCode, 0);
  const fupId = JSON.parse(out).data.item.id;
  assert.equal(projects.get(P).requirements[0].status, 'in_progress');

  out = '';
  const doneCode = await followupsCommand([
    'report-done', fupId, '--summary', 'CLIで完了報告済み', '--quiet', '--json',
  ], { stateDir: dir, now: () => nowMs, out: (s) => { out += s; }, errOut: () => {} });
  assert.equal(doneCode, 0);
  assert.equal(projects.get(P).requirements[0].status, 'completed');
  assert.equal(projects.get(P).requirements[0].verifiedBy, 'monet');

  // Owner reopen restores requirement to in_progress.
  out = '';
  const reopenCode = await followupsCommand([
    'reopen', fupId, '--note', '追加修正', '--owner-confirmed', '--json',
  ], { stateDir: dir, now: () => nowMs, out: (s) => { out += s; }, errOut: () => {} });
  assert.equal(reopenCode, 0);
  assert.equal(projects.get(P).requirements[0].status, 'in_progress');

  // Sync guard: locked requirement is never modified by non-owner caller.
  projects.mutate((all) => {
    all[P].requirements[0].requiresOwnerApproval = true;
    all[P].requirements[0].ownerApprovalState = 'pending';
    all[P].requirements[0].status = 'not_started';
  });
  const blockedSync = syncTargetRequirementFromFollowup(
    { status: 'completed_pending_owner', target: { projectId: P, requirementId: 'req_000000000077' }, completionSummary: 'done' },
    { projectStore: projects, callerKind: 'monet', now: () => nowMs },
  );
  assert.equal(blockedSync.synced, false);
  assert.equal(blockedSync.reason, 'owner_approval_locked');
  assert.equal(projects.get(P).requirements[0].status, 'not_started');
});

test('R3 routes/index evaluateFollowupsOnTransition unpacks {previous,current} transition payloads from syncDaemon', async (t) => {
  const monet = monetCredentials();
  const agentUuid = '33333333-3333-3333-3333-333333333333';
  const createdAt = '2026-12-08T00:00:00Z';
  let agentState = {
    id: agentUuid,
    title: '事前タスク',
    provider: 'antigravity',
    model: 'gemini-4-neon',
    status: 'running',
    cwd: '/Users/laa',
    workspaceId: 'ws-1',
    archivedAt: null,
    createdAt,
    updatedAt: '2026-12-08T00:01:00Z',
    attentionReason: null,
    requiresAttention: false,
  };
  const bridge = await startBridge({
    monet: { tokenHash: monet.hash },
    sessions: {
      syncFreshMs: 0,
      daemon: {
        list: async () => [agentState],
        workspacePins: async () => [],
        exists: async () => true,
      },
    },
  });
  t.after(() => bridge.close());

  const ownerToken = await bridge.token(['sessions:read', 'sessions:write']);
  // First sync imports agent as running.
  const firstList = await bridge.request('/v1/sessions', { token: ownerToken });
  assert.equal(firstList.status, 200);
  const bridgeSid = firstList.body.data.items.find((s) => s.name === '事前タスク' || s.delegate?.sessionId === agentUuid)?.id;
  assert.ok(bridgeSid);

  // Register a waiting follow-up keyed on bridgeSid completion.
  const fupRes = await bridge.request('/v1/monet/all-staff/followups', {
    method: 'POST',
    token: monet.token,
    body: {
      title: '遷移フックで即Ready化テスト',
      instruction: '先行セッション終了後に実行',
      status: 'waiting',
      trigger: { type: 'session_completed', sessionIds: [bridgeSid], conditionText: '先行完了後' },
    },
  });
  assert.equal(fupRes.status, 201);
  const fupId = fupRes.body.data.item.id;
  assert.equal(fupRes.body.data.item.status, 'waiting');

  // Now daemon transitions agent to closed + daemonArchivedAt set (with archivedAt still null on Bridge).
  agentState = {
    ...agentState,
    status: 'closed',
    archivedAt: '2026-12-08T00:05:00Z',
    updatedAt: '2026-12-08T00:05:00Z',
  };
  // Trigger syncDaemon via GET /v1/sessions (syncFreshMs: 0).
  const secondList = await bridge.request('/v1/sessions?scope=all', { token: ownerToken });
  assert.equal(secondList.status, 200);

  // Without manually calling /followups/evaluate, evaluateFollowupsOnTransition must have moved fupId to `ready`!
  const afterFup = await bridge.request(`/v1/monet/all-staff/followups/${fupId}`, { token: monet.token });
  assert.equal(afterFup.status, 200);
  assert.equal(afterFup.body.data.item.status, 'ready', 'onTransition({previous,current}) must evaluate waiting followups to ready');
});

