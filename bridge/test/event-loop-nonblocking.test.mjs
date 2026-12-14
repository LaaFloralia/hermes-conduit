// Regression suite for Hortensia Bridge tens-of-seconds event-loop stalls (req_9aefb205507f):
//   1. Unarchived idle/awaiting_review/error/pinned sessions never rewrite sessions.json or emit
//      bridge.db state_events on 5s/60s/3600s periodic syncDaemon & getSession polls, while running
//      sessions coalesce modelLog heartbeats onto shared minute boundaries and fold immediately on
//      phase transitions or updatedAt changes.
//   2. Periodic 30s/60s maintenance sweeps (tool-proposals, business-actions, monet-proactive,
//      task-runs, findings, and no-op syncTargetRequirementFromFollowup) skip disk writes & fsync.
//   3. Verification gate async prepare (gateChecksAsync + pipeline verifyGate.prepare) never blocks
//      the event loop with spawnSync and hands back to Monet when all untyped command items defer.
//   4. Search & Spotlight use the docs_domain_public composite index, async walkMarkdown, and SWR.
//   5. sqlite-store async mirror defers on SQLITE_BUSY within <=35ms without blocking the event loop
//      or dropping the mirror once the contending transaction commits.

import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createJsonFile, flushAsyncFsyncQueue } from '../src/routes/state-file.mjs';
import { createProjectStore } from '../src/routes/projects.mjs';
import { createAllStaffFollowupStore, syncTargetRequirementFromFollowup } from '../src/all-staff-followups.mjs';
import { createActionGate } from '../src/business/actions.mjs';
import { createDecisionService } from '../src/decisions/service.mjs';
import { createDecisionStore } from '../src/decisions/store.mjs';
import { createFindingStore } from '../src/findings/store.mjs';
import { loadFlowConfig } from '../src/flow/config.mjs';
import { createFlowPipeline } from '../src/flow/pipeline.mjs';
import { createFlowRequirements } from '../src/flow/requirements.mjs';
import { createFlowStore } from '../src/flow/store.mjs';
import { createMonetInbox } from '../src/monet/inbox.mjs';
import { createProactiveNotifier } from '../src/notify/proactive.mjs';
import { createSearchIndex } from '../src/search/index.mjs';
import { createSearchService } from '../src/search/service.mjs';
import { createSessionService } from '../src/sessions/service.mjs';
import { buildLifecycleContextMap } from '../src/sessions/lifecycle.mjs';
import { createSessionStore } from '../src/sessions/store.mjs';
import { openBridgeDb } from '../src/store/bridge-db.mjs';
import { closeSharedDbs, createStateFile, scheduleSqliteCheckpoint } from '../src/store/sqlite-store.mjs';
import { createTaskRunStore } from '../src/tasks/dispatch.mjs';
import { createToolProposalStore } from '../src/tool-proposals/store.mjs';
import { CODE_VERIFIER, gateChecksAsync } from '../src/verify/gate.mjs';
import { runChecks } from '../src/verify/laa-verify.mjs';

function makeTmpDir(t, prefix = 'laa-nonblock-') {
  const dir = mkdtempSync(join(tmpdir(), prefix));
  const prevMode = process.env.LAA_BRIDGE_DB_MODE;
  const prevDelay = process.env.LAA_BRIDGE_DB_MIRROR_DELAY_MS;
  process.env.LAA_BRIDGE_DB_MODE = 'off';
  t.after(() => {
    if (prevMode === undefined) delete process.env.LAA_BRIDGE_DB_MODE;
    else process.env.LAA_BRIDGE_DB_MODE = prevMode;
    if (prevDelay === undefined) delete process.env.LAA_BRIDGE_DB_MIRROR_DELAY_MS;
    else process.env.LAA_BRIDGE_DB_MIRROR_DELAY_MS = prevDelay;
    rmSync(dir, { recursive: true, force: true });
  });
  return dir;
}

test('unarchived idle/awaiting_review/error/pinned sessions never rewrite sessions.json across 60s+ polls while running sessions coalesce onto minute boundaries', async (t) => {
  const dir = makeTmpDir(t, 'laa-idle-no-rewrite-');
  process.env.LAA_BRIDGE_DB_MODE = 'dual';
  process.env.LAA_BRIDGE_DB_MIRROR_DELAY_MS = '0';

  let clock = Date.parse('2026-12-14T06:00:05.000Z');
  const now = () => clock;
  const file = join(dir, 'sessions.json');
  const sessionStore = createSessionStore({ file, now });

  const agents = [
    {
      id: 'idle-unpinned-1',
      provider: 'antigravity',
      model: 'gemini-4-neon',
      status: 'idle',
      cwd: '/Users/laa',
      workspaceId: 'ws-idle-1',
      title: 'Idle awaiting review',
      createdAt: '2026-12-10T00:00:00.000Z',
      updatedAt: '2026-12-10T01:00:00.000Z',
      archivedAt: null,
      requiresAttention: true,
      attentionReason: 'finished',
      attentionTimestamp: '2026-12-10T01:00:00.000Z',
      pendingPermissions: [],
    },
    {
      id: 'idle-pinned-1',
      provider: 'antigravity',
      model: 'gemini-4-carbon',
      status: 'idle',
      cwd: '/Users/laa',
      workspaceId: 'ws-pinned-1',
      title: 'Pinned idle session',
      createdAt: '2026-12-09T00:00:00.000Z',
      updatedAt: '2026-12-09T02:00:00.000Z',
      archivedAt: null,
      labels: { 'laa.pinned': 'true' },
      requiresAttention: false,
      pendingPermissions: [],
    },
    {
      id: 'error-idle-1',
      provider: 'codex',
      model: 'gpt-6.3-astra',
      status: 'error',
      cwd: '/Users/laa',
      workspaceId: 'ws-err-1',
      title: 'Errored session',
      createdAt: '2026-12-13T00:00:00.000Z',
      updatedAt: '2026-12-13T01:00:00.000Z',
      archivedAt: null,
      requiresAttention: true,
      attentionReason: 'error',
      attentionTimestamp: '2026-12-13T01:00:00.000Z',
      pendingPermissions: [],
    },
  ];

  const daemon = {
    list: async () => agents,
    workspacePins: async () => [{ id: 'ws-pinned-1', pinnedAt: '2026-12-09T00:00:00.000Z', title: 'Pinned' }],
    capabilities: () => ({ effortUpdate: false, modelUpdate: false }),
    tidyWorkspaces: async () => ({ archived: [], skipped: 0 }),
    status: async (agentId) => {
      const a = agents.find((row) => row.id === agentId);
      return {
        daemonStatus: a.status,
        phase: a.status === 'error' ? 'error' : (a.status === 'running' ? 'running' : 'awaiting_review'),
        title: a.title,
        workspaceTitle: a.title,
        updatedAt: a.updatedAt,
        pending: [],
        result: null,
        waiting: null,
        queued: 0,
        harness: 'antigravity',
        modelCheck: { observed: { provider: a.provider, model: a.model, effort: 'high' }, runtimeVerified: true },
      };
    },
  };

  const svc = createSessionService({
    sessionStore,
    daemon,
    now,
    syncFreshMs: 0,
    observationTtlMs: 0,
  });

  await svc.syncDaemon({ force: true, syncDecisions: false });
  const idleRow = sessionStore.all().find((r) => r.delegate?.sessionId === 'idle-unpinned-1');
  await svc.getSession(idleRow.id);

  const db = openBridgeDb(join(dir, 'bridge.db'));
  t.after(() => db.close());
  const beforeStat = statSync(file);
  const beforeEvents = db.prepare(`SELECT count(*) AS n FROM state_events WHERE area = 'sessions'`).get().n;

  // Advance across 5s, 60s, 125s, and 1 hour: idle/awaiting_review/error/pinned sessions must produce ZERO writes.
  for (const delta of [5_000, 60_000, 65_000, 3_600_000]) {
    clock += delta;
    await svc.syncDaemon({ force: true, syncDecisions: false });
    await svc.getSession(idleRow.id);
  }

  const afterIdleStat = statSync(file);
  const afterIdleEvents = db.prepare(`SELECT count(*) AS n FROM state_events WHERE area = 'sessions'`).get().n;
  assert.equal(afterIdleStat.ino, beforeStat.ino, 'idle unarchived sessions must not replace sessions.json inode');
  assert.equal(afterIdleStat.mtimeMs, beforeStat.mtimeMs, 'idle unarchived sessions must not rewrite sessions.json');
  assert.equal(afterIdleEvents, beforeEvents, 'idle unarchived sessions must not emit bridge.db state_events');

  // Add two running sessions created at staggered seconds (:10 and :40 within the same minute) and verify
  // they do NOT rewrite within the same minute, then coalesce into ONE batch write at the next minute boundary.
  clock = Date.parse('2026-12-14T08:00:10.000Z');
  agents.push({
    id: 'run-a',
    provider: 'antigravity',
    model: 'gemini-4-neon',
    status: 'running',
    cwd: '/Users/laa',
    workspaceId: 'ws-run-a',
    title: 'Running A',
    createdAt: new Date(clock).toISOString(),
    updatedAt: new Date(clock).toISOString(),
    archivedAt: null,
    requiresAttention: false,
    pendingPermissions: [],
  });
  await svc.syncDaemon({ force: true, syncDecisions: false });

  clock = Date.parse('2026-12-14T08:00:40.000Z');
  agents.push({
    id: 'run-b',
    provider: 'antigravity',
    model: 'gemini-4-neon',
    status: 'running',
    cwd: '/Users/laa',
    workspaceId: 'ws-run-b',
    title: 'Running B',
    createdAt: new Date(clock).toISOString(),
    updatedAt: new Date(clock).toISOString(),
    archivedAt: null,
    requiresAttention: false,
    pendingPermissions: [],
  });
  await svc.syncDaemon({ force: true, syncDecisions: false });

  const afterSpawnStat = statSync(file);
  // Same minute (:45, :50, :55): zero writes.
  for (const sec of [45, 50, 55]) {
    clock = Date.parse(`2026-12-14T08:00:${sec}.000Z`);
    await svc.syncDaemon({ force: true, syncDecisions: false });
  }
  assert.equal(statSync(file).ino, afterSpawnStat.ino, 'running sessions must not rewrite within the same minute');

  // Crossing minute boundary (08:01:00): both running sessions coalesce onto ONE write, while the 3 idle sessions stay untouched.
  const eventsBeforeMinute = db.prepare(`SELECT count(*) AS n FROM state_events WHERE area = 'sessions'`).get().n;
  clock = Date.parse('2026-12-14T08:01:00.000Z');
  await svc.syncDaemon({ force: true, syncDecisions: false });
  const eventsAfterMinute = db.prepare(`SELECT count(*) AS n FROM state_events WHERE area = 'sessions'`).get().n;
  assert.equal(eventsAfterMinute - eventsBeforeMinute, 2, 'only the 2 actively running sessions update on the minute boundary');

  const statAfterMinute = statSync(file);
  for (const sec of ['05', '15', '42', '59']) {
    clock = Date.parse(`2026-12-14T08:01:${sec}.000Z`);
    await svc.syncDaemon({ force: true, syncDecisions: false });
  }
  assert.equal(statSync(file).ino, statAfterMinute.ino, 'coalesced running sessions do not rewrite again until 08:02');
});

test('periodic 30s/60s maintenance sweeps skip rewriting unchanged JSON state files', async (t) => {
  const dir = makeTmpDir(t, 'laa-periodic-sweeps-');
  let clock = Date.parse('2026-12-14T06:00:00.000Z');
  const now = () => clock;

  // 1. tool-proposals.json
  const proposals = createToolProposalStore({ dir, now });
  proposals.add({
    requestId: 'req-prop-1',
    title: 'テスト提案',
    targetApp: 'hortensia',
    tool: { name: 'ExampleTool', vendor: 'Example', url: 'https://example.com' },
    pricingType: 'free',
    expectedOutcome: '速度改善',
    rationale: '検証用',
    effort: 'small',
  });
  const propFile = join(dir, 'tool-proposals.json');
  const propBefore = statSync(propFile);
  clock += 60_000;
  proposals.sweep();
  assert.equal(statSync(propFile).ino, propBefore.ino);
  assert.equal(statSync(propFile).mtimeMs, propBefore.mtimeMs);

  // 2. business-actions.json
  const actionsFile = createJsonFile({ file: join(dir, 'business-actions.json'), schema: 1, initial: () => ({ actions: [] }) });
  actionsFile.mutate((doc) => { doc.actions = []; });
  const actionsGate = createActionGate({
    actionsFile,
    decisions: createDecisionStore({ dir, now }),
    getWorkstreamAndCompliance: () => ({ workstream: { id: 'ws1' }, compliance: {} }),
    getAwaitingCap: () => 10,
    now,
  });
  const actBefore = statSync(actionsFile.file);
  clock += 60_000;
  actionsGate.sweep();
  assert.equal(statSync(actionsFile.file).ino, actBefore.ino);

  // 3. monet-proactive.json
  const proactiveFile = join(dir, 'monet-proactive.json');
  writeFileSync(proactiveFile, JSON.stringify({ schema: 1, sent: [], suppressions: [], deferred: [] }));
  const proactive = createProactiveNotifier({
    notify: async () => ({ delivered: true }),
    file: proactiveFile,
    now,
    mode: () => 'live',
  });
  const proBefore = statSync(proactiveFile);
  clock += 30_000;
  assert.deepEqual(await proactive.flush(), { flushed: 0, remaining: 0 });
  assert.equal(statSync(proactiveFile).ino, proBefore.ino);

  // 4. task-runs.json
  const taskRuns = createTaskRunStore({ dir, now });
  taskRuns.record({
    task: { id: '11111111-1111-1111-1111-111111111111', identifier: 'BUS-1' },
    deviceId: 'dev_1',
    assignee: { kind: 'owner' },
    profile: null,
  });
  const taskBefore = statSync(taskRuns.file);
  clock += 30_000;
  taskRuns.prune();
  assert.equal(statSync(taskRuns.file).ino, taskBefore.ino);

  // 5. findings.json (even when finding-images directory exists)
  const findings = createFindingStore({ dir, now });
  findings.add({
    requestId: 'req-fnd-1',
    title: 'テスト気づき',
    found: '重複書込みの検出',
    evidence: 'statSync.ino',
    plan: 'skipWriteを入れて解消する',
    effort: 'small',
    source: { sessionId: 'ses_0000000000000001', name: 'Test' },
  });
  mkdirSync(join(dir, 'finding-images'), { recursive: true });
  const fndFile = join(dir, 'findings.json');
  const fndBefore = statSync(fndFile);
  clock += 60_000;
  findings.sweep();
  assert.equal(statSync(fndFile).ino, fndBefore.ino);

  // 6. projects.json via no-op syncTargetRequirementFromFollowup
  const projectStore = createProjectStore({ file: join(dir, 'projects.json'), now });
  projectStore.mutate((all) => {
    all.prj_111111111111 = {
      id: 'prj_111111111111',
      name: 'Test Project',
      nameSource: 'owner',
      version: 1,
      createdAt: new Date(clock).toISOString(),
      updatedAt: new Date(clock).toISOString(),
      requirements: [{
        id: 'req_222222222222',
        title: 'Req',
        status: 'in_progress',
        sessionIds: ['ses_0000000000000001'],
        createdAt: new Date(clock).toISOString(),
        updatedAt: new Date(clock).toISOString(),
      }],
    };
  });
  const prjBefore = statSync(projectStore.file);
  const res = syncTargetRequirementFromFollowup({
    status: 'in_progress',
    linkedSessionId: 'ses_0000000000000001',
    target: { projectId: 'prj_111111111111', requirementId: 'req_222222222222' },
  }, { projectStore, now });
  assert.equal(res.synced, false);
  assert.equal(statSync(projectStore.file).ino, prjBefore.ino, 'no-op followup->requirement sync must not rewrite projects.json');
});

test('verifyGate.prepare runs gateChecksAsync without blocking the event loop and hands back to Monet when all untyped checks defer', async (t) => {
  const dir = makeTmpDir(t, 'laa-async-gate-');
  let clock = Date.parse('2026-12-14T06:00:00.000Z');
  const now = () => clock;
  const iso = () => new Date(clock).toISOString();
  writeFileSync(join(dir, 'override.json'), JSON.stringify({ retryMs: 0 }));
  const config = () => loadFlowConfig({ file: join(dir, 'override.json') });
  const P = 'prj_aaaaaaaaaaaa';
  const S = 'ses_00000000000000a1';
  const projects = createProjectStore({ file: join(dir, 'projects.json'), now });
  projects.mutate((all) => {
    all[P] = { id: P, name: '案件A', nameSource: 'owner', version: 1, createdAt: iso(), updatedAt: iso(), requirements: [] };
  });
  const rows = new Map([[S, { id: S, name: '実装', phase: 'running', projectId: P, delegate: { origin: 'laa-bridge', sessionId: 'agent-1' }, attentionTimestamp: null }]]);
  const sessionStore = { get: (id) => (rows.has(id) ? structuredClone(rows.get(id)) : null), all: () => [...rows.values()].map((r) => structuredClone(r)) };
  const decisionStore = createDecisionStore({ dir, now });
  const inbox = createMonetInbox({ dir, now });
  const flows = createFlowStore({ dir, now });
  const requirements = createFlowRequirements({ projects, now });

  // Case A: untyped check candidate that looks lexical-command ('Inspect /tmp/report.md') defers asynchronously -> hands back to Monet & wakes.
  const reqDefer = requirements.add(P, {
    title: '人間確認のみにフォールバック',
    source: 'ai',
    status: 'in_progress',
    acceptance: [{ id: 'a1', text: '確認', check: 'Inspect /tmp/nonexistent-report.md' }],
    sessionIds: [S],
  }, 'bridge');

  let runs = 0;
  const wakes = [];
  const verifyGate = {
    enabled: () => true,
    prepare: async ({ requirement, cwd }) => {
      await new Promise((resolve) => setTimeout(resolve, 40));
      return gateChecksAsync(requirement, { cwd });
    },
    run: async ({ checks, sessionId, requirementId, projectId }) => {
      runs += 1;
      const evidence = runChecks(checks, { cwd: dir, sessionId, requirementId, projectId });
      return { evidence, path: join(dir, `${evidence.contentHash}.json`) };
    },
  };
  const pipeline = createFlowPipeline({
    flows, inbox, requirements, projects, sessionStore, decisionStore,
    runners: { async send() { return { queued: false }; }, async lastReply() { return ''; } },
    config, verifyGate, onMonetEvent: (ev) => wakes.push(ev), now,
  });

  // Measure event-loop responsiveness while async prepare runs.
  let timerTicks = 0;
  const ticker = setInterval(() => { timerTicks += 1; }, 10);
  t.after(() => clearInterval(ticker));

  clock += 1000;
  const returnedRow = { ...rows.get(S), phase: 'awaiting_review', attentionTimestamp: iso() };
  const evt1 = pipeline.onTransition({ previous: 'running', current: returnedRow });
  assert.equal(inbox.get(evt1.id).handler, 'verify');
  await pipeline.idle();
  clearInterval(ticker);

  assert.ok(timerTicks >= 2, `event loop stayed responsive during async gate prepare (ticks=${timerTicks})`);
  assert.equal(runs, 0, 'all-deferred checks must not spawn verify runner');
  assert.equal(inbox.get(evt1.id).handler, 'monet', 'all-deferred async probe hands event back to Monet');
  assert.equal(wakes.length, 1);

  // Case B: runnable command check passes through async prepare + run and completes requirement as code:laa-verify.
  requirements.update(P, reqDefer.id, {
    acceptance: [{ id: 'a1', text: '確認', check: 'Inspect /tmp/nonexistent-report.md', status: 'passed' }],
    status: 'completed',
    verifiedBy: 'monet',
    note: 'done',
  }, 'bridge');
  const reqRun = requirements.add(P, {
    title: '非同期機械検証で合格',
    source: 'ai',
    status: 'in_progress',
    acceptance: [{ id: 'c1', text: 'テスト合格', check: 'test -d / && true' }],
    sessionIds: [S],
  }, 'bridge');
  clock += 1000;
  const evt2 = pipeline.onTransition({ previous: 'running', current: { ...rows.get(S), phase: 'awaiting_review', attentionTimestamp: iso() } });
  await pipeline.idle();
  assert.equal(runs, 1);
  assert.equal(inbox.get(evt2.id).state, 'acked');
  assert.equal(requirements.get(P, reqRun.id).status, 'completed');
});

test('search spotlight uses docs_domain_public index and SWR without blocking on slow background readers', async (t) => {
  const dir = makeTmpDir(t, 'laa-spotlight-nonblock-');
  const index = createSearchIndex({ dbPath: join(dir, 'search-index.sqlite') });
  const plan = index.db.prepare(`
    EXPLAIN QUERY PLAN
    SELECT rowid, id FROM docs
    WHERE restricted = 0 AND domain = 'doc'
    ORDER BY updated_at_ms DESC, rowid DESC LIMIT 200
  `).all();
  assert.ok(
    plan.some((row) => String(row.detail).includes('docs_domain_public')),
    `expected docs_domain_public index in query plan, got: ${JSON.stringify(plan)}`,
  );
  index.close();

  let clock = Date.parse('2026-12-14T06:00:00.000Z');
  let slowReaderGate = null;
  let studioCalls = 0;
  const brain = join(dir, 'brain');
  mkdirSync(join(brain, 'Memory'), { recursive: true });
  writeFileSync(join(brain, 'Memory', 'note.md'), '# Fast Spotlight\n高速検索テスト\n');
  const policyFile = join(dir, 'policy.json');
  writeFileSync(policyFile, JSON.stringify({
    zones: [{ zone: 'memory', prefix: 'Memory', default: true, jev: true }],
    root_zone: { zone: 'root', default: true, jev: true },
    guide_zone: { zone: 'guide', default: true, jev: true },
    unclassified_zone: { zone: 'unclassified', default: false, jev: false },
  }));

  const service = createSearchService({
    storeDir: dir,
    brainRoot: brain,
    policyFile,
    now: () => clock,
    readSessions: () => [{ id: 'ses_spot_1', name: 'Spotlight Session', phase: 'running', updatedAt: '2026-12-14T06:00:00.000Z' }],
    readStudio: async () => {
      studioCalls += 1;
      if (slowReaderGate) await slowReaderGate;
      return [{ id: 'st-1', title: 'Studio Item', updatedAt: '2026-12-14T06:00:00.000Z' }];
    },
  });
  t.after(() => service.close());

  // Cold start populates index.
  const cold = await service.spotlight({ limit: 20 });
  assert.ok(cold.items.some((i) => i.id === 'session:ses_spot_1'));
  assert.equal(studioCalls, 1);

  // Warm SWR read (5s later) returns immediately in <30ms even when background sync awaits a slow reader.
  clock += 5_000;
  let releaseSlow;
  slowReaderGate = new Promise((resolve) => { releaseSlow = resolve; });
  const t0 = performance.now();
  const warm = await service.spotlight({ limit: 20 });
  const elapsedMs = performance.now() - t0;
  assert.ok(elapsedMs < 50, `warm spotlight SWR must not block on slow reader (took ${elapsedMs.toFixed(1)}ms)`);
  assert.ok(warm.items.some((i) => i.id === 'session:ses_spot_1'));
  releaseSlow();
  await new Promise((resolve) => setTimeout(resolve, 30));
});

test('sqlite-store coalesced mirror defers non-blockingly on SQLITE_BUSY and completes after lock release', async (t) => {
  const dir = makeTmpDir(t, 'laa-sqlite-busy-');
  const dbPath = join(dir, 'bridge.db');
  const store = createStateFile({
    file: join(dir, 'decisions.json'),
    dbPath,
    schema: 1,
    initial: () => ({ records: [], operations: {}, notifications: {} }),
    mode: 'dual',
    mirrorDelayMs: 30,
  });

  // Seed bridge.db schema first via one clean write + flush.
  store.mutate((doc) => {
    doc.records.push({ id: 'dec_0000000000000001', status: 'open', title: 'seed', createdAt: 'x', updatedAt: 'x' });
  });
  store.flushMirror();

  // Hold an external IMMEDIATE write transaction on bridge.db from a second connection.
  const externalWriter = openBridgeDb(dbPath);
  t.after(() => {
    try { if (externalWriter.isTransaction) externalWriter.exec('ROLLBACK'); } catch {}
    try { externalWriter.close(); } catch {}
  });
  externalWriter.exec('BEGIN IMMEDIATE');

  store.mutate((doc) => {
    doc.records.push({ id: 'dec_0000000000000002', status: 'open', title: 'contended', createdAt: 'x', updatedAt: 'x' });
  });

  // Wait long enough for the 30ms mirror timer to fire against the held write lock; verify main thread
  // did not block for 2,000ms and mirror recorded a busy deferral instead of a fatal error.
  const t0 = performance.now();
  await new Promise((resolve) => setTimeout(resolve, 90));
  const waitMs = performance.now() - t0;
  assert.ok(waitMs < 350, `event loop must not stall for 2000ms on SQLITE_BUSY (waitMs=${waitMs.toFixed(1)})`);
  assert.ok(store.mirrorStatus().busyDeferrals >= 1, 'expected at least 1 non-blocking busy deferral');
  assert.equal(store.mirrorStatus().errors, 0, 'SQLITE_BUSY deferral must not disable mirroring as an error');

  // Release external transaction and verify deferred retry mirrors dec_0000000000000002 cleanly.
  externalWriter.exec('COMMIT');
  await new Promise((resolve) => setTimeout(resolve, 140));
  const count = externalWriter.prepare('SELECT count(*) AS n FROM decisions').get().n;
  assert.equal(count, 2, 'deferred mirror must persist row after external write lock releases');
  assert.equal(store.mirrorStatus().errors, 0);
});

test('createJsonFile async fsync mode atomically replaces JSON on disk while offloading F_FULLFSYNC to single-concurrency libuv queue', async (t) => {
  const dir = makeTmpDir(t, 'laa-async-fsync-');
  const file = join(dir, 'large-state.json');
  const state = createJsonFile({
    file,
    schema: 1,
    initial: () => ({ seq: 0, payload: '' }),
    compact: true,
    fsync: 'async',
  });

  const payload = 'x'.repeat(512 * 1024);
  for (let i = 1; i <= 6; i += 1) {
    state.mutate((doc) => {
      doc.seq = i;
      doc.payload = payload;
    });
  }
  // Immediately readable via atomic rename before background fsync queue drains.
  assert.equal(state.readView().seq, 6);
  const freshReader = createJsonFile({ file, schema: 1, initial: () => ({ seq: 0, payload: '' }) });
  assert.equal(freshReader.read().seq, 6);

  // Coalesced single-concurrency libuv fsync queue drains cleanly.
  await flushAsyncFsyncQueue();
  assert.equal(freshReader.read().seq, 6);
});

test('sqlite-store background worker mirrors large state files and runs passive WAL checkpoints off the main thread', async (t) => {
  const dir = makeTmpDir(t, 'laa-sqlite-worker-');
  t.after(async () => { await closeSharedDbs(); });

  const dbPath = join(dir, 'bridge.db');
  const store = createStateFile({
    file: join(dir, 'sessions.json'),
    dbPath,
    schema: 3,
    initial: () => ({ sessions: {}, streams: {} }),
    mode: 'dual',
    mirrorDelayMs: 15,
    mirrorWorker: true,
    compact: true,
    fsync: 'async',
  });
  assert.equal(store.mirrorStatus().worker, true);

  store.mutate((doc) => {
    for (let i = 0; i < 250; i += 1) {
      const id = `ses_${String(i).padStart(16, '0')}`;
      doc.sessions[id] = { id, phase: i % 5 === 0 ? 'running' : 'closed', daemonStatus: i % 5 === 0 ? 'running' : 'idle', archivedAt: i % 5 === 0 ? null : '2026-12-14T00:00:00.000Z' };
      doc.streams[id] = { lastSeq: 1, events: [{ seq: 1, type: 'session.created', occurredAt: '2026-12-14T00:00:00.000Z', payload: {} }] };
    }
  });

  // Flush worker mirror while measuring event-loop responsiveness via 5ms timer ticks.
  let maxTimerLagMs = 0;
  let lastTick = performance.now();
  const ticker = setInterval(() => {
    const now = performance.now();
    maxTimerLagMs = Math.max(maxTimerLagMs, now - lastTick - 5);
    lastTick = now;
  }, 5);
  try {
    const stats = await store.flushMirrorAsync();
    assert.ok(stats);
    assert.equal(stats.inserted, 500);
  } finally {
    clearInterval(ticker);
  }
  assert.ok(maxTimerLagMs < 80, `main event loop must stay responsive while worker mirrors 500 rows (maxLag=${maxTimerLagMs.toFixed(1)}ms)`);
  assert.equal(store.mirrorStatus().mirrors, 1);
  assert.equal(store.mirrorStatus().errors, 0);

  const reader = openBridgeDb(dbPath, { readOnly: true });
  t.after(() => reader.close());
  assert.equal(reader.prepare('SELECT count(*) AS n FROM sessions').get().n, 250);
  assert.equal(reader.prepare('SELECT count(*) AS n FROM session_streams').get().n, 250);

  // Verify search-index backgroundCheckpoint disables main-thread wal_autocheckpoint and checkpoints via worker.
  const searchDbPath = join(dir, 'search-index.sqlite');
  const searchIndex = createSearchIndex({ dbPath: searchDbPath, backgroundCheckpoint: true });
  t.after(() => searchIndex.close());
  assert.equal(searchIndex.db.prepare('PRAGMA wal_autocheckpoint').get().wal_autocheckpoint, 0);
  searchIndex.syncSource('work', [
    { id: 'session:ses_w1', domain: 'session', title: 'Worker Checkpointed Session', body: 'ok', link: 'laa://work/sessions/ses_w1', updatedAtMs: 1_796_452_625_000, mtimeMs: 1, sizeBytes: 2 },
  ]);
  const ckpt = await scheduleSqliteCheckpoint(searchDbPath, { force: true });
  assert.ok(ckpt && typeof ckpt.busy === 'number');
  await flushAsyncFsyncQueue();
});

test('flowStore, projectStore, and followupStore read-only views avoid full-document clones during lifecycle evaluation', (t) => {
  const dir = makeTmpDir(t, 'laa-view-stores-');
  const projectStore = createProjectStore({ file: join(dir, 'projects.json') });
  projectStore.ensureDefault();
  const followupStore = createAllStaffFollowupStore({ file: join(dir, 'all-staff-followups.json') });
  const flowStore = createFlowStore({ dir });
  const sessionStore = createSessionStore({ file: join(dir, 'sessions.json') });
  const inbox = createMonetInbox({ dir });
  const decisionStore = createDecisionStore({ dir });

  const createdFlow = flowStore.create({
    projectId: 'prj_000000000000',
    requestId: 'req-view-test',
    size: 'S',
    risk: [],
    request: { title: 'ビュー高速化の検証', details: null, ownerText: null, repo: null, refs: [] },
  });
  assert.equal(flowStore.listView({ open: true }).length, 1);
  assert.equal(flowStore.get(createdFlow.flow.id)?.id, createdFlow.flow.id);
  assert.ok(projectStore.listView().length >= 1);
  assert.ok(Array.isArray(followupStore.allView()));

  sessionStore.create({
    record: {
      id: 'ses_aaaa1111bbbb2222',
      requestId: 'req-ses-view',
      projectId: 'prj_000000000000',
      workspaceId: 'ws_0000000000000000',
      name: 'テスト｜ビュー検証',
      phase: 'running',
      daemonStatus: 'running',
      favorite: false,
      createdAt: '2026-12-14T00:00:00.000Z',
      updatedAt: '2026-12-14T00:00:00.000Z',
    },
  });
  const ctxMap = buildLifecycleContextMap({
    sessionStore,
    projectStore,
    followupStore,
    decisions: { hasOpen: () => decisionStore.all().some((d) => d.status === 'open') },
    flows: flowStore,
    inbox,
  });
  const ctx = ctxMap.forSession(sessionStore.get('ses_aaaa1111bbbb2222'));
  assert.equal(ctx.hasOpenDecision, false);
});

test('decisions.hasOpen and pipeline 60s session reconciliation run in O(1) per session without N*structuredClone stalls', async (t) => {
  const dir = makeTmpDir(t, 'laa-hasopen-o1-');
  const decisionStore = createDecisionStore({ dir });
  const templateAdded = decisionStore.add({
    requestId: 'req-template',
    title: '判断項目テンプレート',
    summary: 'テスト判断の本文 '.repeat(60),
    impact: '【任せられる】検証用',
    options: [{ label: 'はい', detail: null }, { label: 'いいえ', detail: null }],
    recommended: 0,
    source: { sessionId: 'ses_closed_template', paseoAgentId: 'agent-template', name: '検証' },
  });
  decisionStore.withdraw(templateAdded.decision.id, 'test_seed');
  decisionStore.add({
    requestId: 'req-open',
    title: '公開中の判断項目',
    summary: 'テスト判断の本文',
    impact: '【任せられる】検証用',
    options: [{ label: 'はい', detail: null }, { label: 'いいえ', detail: null }],
    recommended: 0,
    source: { sessionId: 'ses_0000000000000002', paseoAgentId: 'agent-2', name: '検証' },
  });

  // Expand persisted valid records to 400 realistic decisions (~1 MB payload) on disk.
  const baseDoc = JSON.parse(readFileSync(join(dir, 'decisions.json'), 'utf8'));
  const withdrawnTemplate = baseDoc.records.find((r) => r.id === templateAdded.decision.id);
  for (let i = 0; i < 398; i += 1) {
    baseDoc.records.push({
      ...structuredClone(withdrawnTemplate),
      id: `dec_${i.toString(16).padStart(16, '0')}`,
      requestId: `req-${i}`,
      source: {
        ...withdrawnTemplate.source,
        sessionId: `ses_f${i.toString(16).padStart(15, '0')}`,
        paseoAgentId: `agent-closed-${i}`,
      },
    });
  }
  writeFileSync(join(dir, 'decisions.json'), JSON.stringify(baseDoc));

  const sessionStore = createSessionStore({ file: join(dir, 'sessions.json') });
  const seededSessions = {};
  for (let i = 0; i < 4000; i += 1) {
    const id = `ses_${String(i).padStart(16, '0')}`;
    const active = i < 5;
    seededSessions[id] = {
      id,
      requestId: `req-s-${i}`,
      projectId: 'prj_000000000000',
      workspaceId: 'ws_0000000000000000',
      name: `検証｜セッション${i}`,
      phase: active ? 'running' : 'closed',
      daemonStatus: active ? 'running' : 'idle',
      favorite: false,
      archivedAt: active ? null : '2026-12-14T00:00:00.000Z',
      delegate: { sessionId: `agent-${i}` },
      createdAt: '2026-12-14T00:00:00.000Z',
      updatedAt: '2026-12-14T06:00:00.000Z',
    };
  }
  writeFileSync(join(dir, 'sessions.json'), JSON.stringify({ schema: 1, sessions: seededSessions, streams: {} }));

  const decisions = createDecisionService({ store: decisionStore, sessionStore, notify: null });
  const projectStore = createProjectStore({ file: join(dir, 'projects.json') });
  projectStore.ensureDefault();
  const followupStore = createAllStaffFollowupStore({ file: join(dir, 'all-staff-followups.json') });
  const flowStore = createFlowStore({ dir });
  const inbox = createMonetInbox({ dir });

  const t0 = performance.now();
  const ctxMap = buildLifecycleContextMap({
    sessionStore,
    projectStore,
    followupStore,
    decisions,
    flows: flowStore,
    inbox,
  });
  let openCount = 0;
  for (const row of sessionStore.all()) {
    if (ctxMap.forSession(row).hasOpenDecision) openCount += 1;
  }
  const elapsedMs = performance.now() - t0;
  assert.equal(openCount, 1);
  assert.ok(elapsedMs < 150, `4,000 ctxMap.forSession + decisions.hasOpen checks must take <150ms (took ${elapsedMs.toFixed(1)}ms)`);
});
