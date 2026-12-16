// Anti-regression suite for 2026-12-08 Hortensia Session / Bridge stability:
//   1. GET /v1/sessions serves cached rows via SWR without blocking on slow Paseo directory syncs,
//      coalesces concurrent callers onto one single-flight sync, and bounds stale-cache wait budget.
//   2. GET /v1/sessions/:id coalesces concurrent observations and never rewrites sessions.json or
//      emits bridge.db state_events when only observedAt advances.
//   3. 410 event_history_gap and 410 cursor_expired return { oldestSeq, headSeq, cursor } details
//      so clients recover in a single shot without looping.
//   4. Steady-state importDirectory across 1,000+ archived rows stays fast (<150ms) with zero writes.
//   5. Prune drops closed->closed no-op phase residue on all archived sessions (including <7d old).

import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { mkdirSync, mkdtempSync, realpathSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { startBridge } from './helpers.mjs';
import { createSessionStore } from '../src/sessions/store.mjs';
import { createSessionService } from '../src/sessions/service.mjs';
import { openBridgeDb } from '../src/store/bridge-db.mjs';
import { compactBridgeDb } from '../scripts/compact-bridge-db.mjs';

function makeTmpDir(t, prefix = 'laa-stability-') {
  const dir = mkdtempSync(join(tmpdir(), prefix));
  const prevMode = process.env.LAA_BRIDGE_DB_MODE;
  const prevDelay = process.env.LAA_BRIDGE_DB_MIRROR_DELAY_MS;
  process.env.LAA_BRIDGE_DB_MODE = 'off';
  t.after(() => {
    if (prevMode === undefined) delete process.env.LAA_BRIDGE_DB_MODE; else process.env.LAA_BRIDGE_DB_MODE = prevMode;
    if (prevDelay === undefined) delete process.env.LAA_BRIDGE_DB_MIRROR_DELAY_MS; else process.env.LAA_BRIDGE_DB_MIRROR_DELAY_MS = prevDelay;
    rmSync(dir, { recursive: true, force: true });
  });
  return dir;
}

function makeAgent(id, { status = 'idle', archivedAt = null, updatedAt = '2026-12-08T00:00:00.000Z' } = {}) {
  return {
    id,
    provider: 'antigravity',
    model: 'gemini-4-neon',
    status,
    cwd: '/Users/laa',
    workspaceId: `ws-${id}`,
    title: `Session ${id}`,
    createdAt: '2026-12-01T00:00:00.000Z',
    updatedAt,
    archivedAt,
    requiresAttention: false,
    pendingPermissions: [],
  };
}

test('listSessions SWR serves cached rows immediately during slow background sync and coalesces concurrent polls', async (t) => {
  const dir = makeTmpDir(t, 'laa-swr-');
  let clock = Date.parse('2026-12-08T00:00:00.000Z');
  const now = () => clock;
  const sessionStore = createSessionStore({ file: join(dir, 'sessions.json'), now });

  let listCalls = 0;
  let releaseSecondSync = null;
  let agents = [makeAgent('agent-live-1', { status: 'running' })];
  const daemon = {
    list: async () => {
      listCalls += 1;
      if (listCalls >= 2) {
        await new Promise((resolve) => { releaseSecondSync = resolve; });
      }
      return agents;
    },
    workspacePins: async () => [],
    capabilities: () => ({ effortUpdate: false, modelUpdate: false }),
    tidyWorkspaces: async () => ({ archived: [], skipped: 0 }),
  };

  const svc = createSessionService({
    sessionStore,
    daemon,
    now,
    syncFreshMs: 2_000,
    syncStaleMaxMs: 30_000,
    syncWaitBudgetMs: 1_500,
  });

  // Cold start populates the store synchronously.
  const cold = await svc.listSessions();
  assert.equal(cold.items.length, 1);
  assert.equal(listCalls, 1);

  // Move into the SWR window (between 2s and 30s): 5 concurrent callers must
  // return cached rows immediately without awaiting the slow daemon.list() and
  // must trigger only ONE background daemon.list() call.
  clock += 5_000;
  agents = [
    makeAgent('agent-live-1', { status: 'running' }),
    makeAgent('agent-live-2', { status: 'running' }),
  ];

  const started = Date.now();
  const concurrent = await Promise.all(Array.from({ length: 5 }, () => svc.listSessions()));
  const elapsedMs = Date.now() - started;

  assert.ok(elapsedMs < 200, `SWR cached listSessions must not block (took ${elapsedMs}ms)`);
  for (const page of concurrent) assert.equal(page.items.length, 1);
  assert.equal(listCalls, 2, '5 concurrent SWR polls must share 1 background sync');
  assert.ok(releaseSecondSync, 'background sync must be in flight');

  // Completing the background sync makes the new session visible on the next read.
  releaseSecondSync();
  await new Promise((resolve) => setTimeout(resolve, 20));
  const after = await svc.listSessions();
  assert.equal(after.items.length, 2);
  assert.equal(listCalls, 2);
});

test('stale listSessions respects syncWaitBudgetMs when store already has cached rows', async (t) => {
  const dir = makeTmpDir(t, 'laa-budget-');
  let clock = Date.parse('2026-12-08T00:00:00.000Z');
  const now = () => clock;
  const sessionStore = createSessionStore({ file: join(dir, 'sessions.json'), now });

  let listCalls = 0;
  let releaseSlow = null;
  const daemon = {
    list: async () => {
      listCalls += 1;
      if (listCalls === 1) return [makeAgent('agent-1', { status: 'running' })];
      await new Promise((resolve) => { releaseSlow = resolve; });
      return [makeAgent('agent-1', { status: 'running' })];
    },
    workspacePins: async () => [],
    capabilities: () => ({ effortUpdate: false, modelUpdate: false }),
    tidyWorkspaces: async () => ({ archived: [], skipped: 0 }),
  };

  const svc = createSessionService({
    sessionStore,
    daemon,
    now,
    syncFreshMs: 2_000,
    syncStaleMaxMs: 30_000,
    syncWaitBudgetMs: 60,
  });

  await svc.listSessions();
  clock += 60_000; // Past syncStaleMaxMs.
  const t0 = Date.now();
  const page = await svc.listSessions();
  const elapsed = Date.now() - t0;

  assert.equal(page.items.length, 1);
  assert.ok(elapsed < 400, `budgeted stale sync must return cached rows promptly (took ${elapsed}ms)`);
  releaseSlow?.();
  await new Promise((resolve) => setTimeout(resolve, 10));
});

test('observe coalesces concurrent status calls and skips sessions.json/bridge.db writes when unchanged', async (t) => {
  const dir = makeTmpDir(t, 'laa-observe-noop-');
  process.env.LAA_BRIDGE_DB_MODE = 'dual';
  process.env.LAA_BRIDGE_DB_MIRROR_DELAY_MS = '0';

  let clock = Date.parse('2026-12-08T00:00:00.000Z');
  const now = () => clock;
  const file = join(dir, 'sessions.json');
  const sessionStore = createSessionStore({ file, now });

  let statusCalls = 0;
  let releaseStatus = null;
  const baseStatus = {
    daemonStatus: 'running',
    phase: 'running',
    title: 'Active Work',
    workspaceTitle: 'Active Work',
    updatedAt: '2026-12-08T00:00:00.000Z',
    pending: [],
    result: null,
    waiting: null,
    queued: 0,
    harness: 'antigravity',
    account: 'ultra',
    permissionLevel: 2,
    features: [],
    modelCheck: { observed: { provider: 'antigravity', model: 'gemini-4-neon', effort: 'xhigh' }, runtimeVerified: true },
  };
  const daemon = {
    list: async () => [makeAgent('agent-obs-1', { status: 'running' })],
    workspacePins: async () => [],
    capabilities: () => ({ effortUpdate: false, modelUpdate: false }),
    tidyWorkspaces: async () => ({ archived: [], skipped: 0 }),
    status: async () => {
      statusCalls += 1;
      if (releaseStatus === 'hold') {
        await new Promise((resolve) => { releaseStatus = resolve; });
      }
      return { ...baseStatus };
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
  const id = sessionStore.all()[0].id;

  // First observation settles observed fields onto disk.
  await svc.getSession(id);
  assert.equal(statusCalls, 1);

  const db = openBridgeDb(join(dir, 'bridge.db'));
  t.after(() => db.close());
  const mtimeBefore = statSync(file).mtimeMs;
  const inoBefore = statSync(file).ino;
  const eventsBefore = db.prepare(`SELECT count(*) AS n FROM state_events WHERE area = 'sessions'`).get().n;

  // Concurrent unchanged observations must coalesce onto 1 daemon.status() call,
  // avoid rewriting sessions.json or inserting bridge.db state_events, and
  // still report the fresh observation timestamp.
  clock += 10_000;
  releaseStatus = 'hold';
  const p1 = svc.getSession(id);
  const p2 = svc.getSession(id);
  const p3 = svc.getSession(id);
  await new Promise((resolve) => setTimeout(resolve, 10));
  assert.equal(statusCalls, 2, '3 concurrent getSession calls must share 1 daemon.status IPC');
  releaseStatus();
  const results = await Promise.all([p1, p2, p3]);

  assert.equal(results[0].observation.observedAt, new Date(clock).toISOString());
  assert.equal(statSync(file).mtimeMs, mtimeBefore, 'unchanged observation must not rewrite sessions.json');
  assert.equal(statSync(file).ino, inoBefore, 'unchanged observation must not replace sessions.json inode');
  const eventsAfter = db.prepare(`SELECT count(*) AS n FROM state_events WHERE area = 'sessions'`).get().n;
  assert.equal(eventsAfter, eventsBefore, 'unchanged observation must not emit bridge.db state_events');
});

test('410 event_history_gap and cursor_expired carry recovery details for single-shot resync', async (t) => {
  const prevMode = process.env.LAA_BRIDGE_DB_MODE;
  process.env.LAA_BRIDGE_DB_MODE = 'off';
  t.after(() => {
    if (prevMode === undefined) delete process.env.LAA_BRIDGE_DB_MODE; else process.env.LAA_BRIDGE_DB_MODE = prevMode;
  });
  let clock = Date.parse('2026-12-08T00:00:00.000Z');
  const now = () => clock;
  const adapter = {
    create: async ({ requestId }) => ({
      sessionId: 'ag-gap-1',
      requested: { profile: 'opus-medium', provider: 'claude', model: 'claude-opus-5-5', effort: 'medium' },
      phase: 'created',
      reused: false,
      requestId,
    }),
    status: async () => ({
      phase: 'running',
      daemonStatus: 'running',
      pending: [],
      result: null,
      modelCheck: {
        requested: { profile: 'opus-medium', provider: 'claude', model: 'claude-opus-5-5', effort: 'medium' },
        observed: { provider: 'claude', model: 'claude-opus-5-5', effort: 'medium' },
        runtimeVerified: true,
      },
    }),
  };
  const fixtureDir = realpathSync(mkdtempSync(join(tmpdir(), 'laa-gap-ws-')));
  t.after(() => rmSync(fixtureDir, { recursive: true, force: true }));
  const root = join(fixtureDir, 'workspaces');
  const repo = join(root, 'repo');
  mkdirSync(join(repo, '.git'), { recursive: true });
  const realRepo = realpathSync(repo);
  const workspaceId = `ws_${createHash('sha256').update(realRepo, 'utf8').digest('hex').slice(0, 16)}`;

  const bridge = await startBridge({
    now,
    workspace: { roots: [root], gitRun: async () => '' },
    sessions: {
      adapter,
      options: () => ({ profiles: [{ id: 'opus-medium', provider: 'claude', model: 'claude-opus-5-5', effort: 'medium' }] }),
      quotaGate: async () => ({ decision: 'allow' }),
      eventRetentionMs: 1_000,
      observationTtlMs: 0,
      pollMs: 25,
    },
  });
  t.after(() => bridge.close());
  const token = await bridge.token();

  const created = await bridge.request('/v1/sessions', {
    method: 'POST',
    token,
    key: 'k-gap-1',
    body: { requestId: 'req-gap-1', prompt: 'hello', profile: 'opus-medium', workspaceId },
  });
  assert.equal(created.status, 201, JSON.stringify(created.body));
  const id = created.body.data.id;
  const oldCursor = created.body.data.events.cursor;

  // Age past the 1s retention window so both cursor and afterSeq=0 produce 410.
  clock += 2_000;

  const expired = await bridge.request(`/v1/sessions/${id}/events?cursor=${oldCursor}`, { token });
  assert.equal(expired.status, 410);
  assert.equal(expired.body.error.code, 'cursor_expired');
  assert.equal(typeof expired.body.error.details?.cursor, 'string');
  assert.ok(Number.isInteger(expired.body.error.details?.oldestSeq));
  assert.ok(Number.isInteger(expired.body.error.details?.headSeq));

  const gap = await bridge.request(`/v1/sessions/${id}/events?afterSeq=0`, { token });
  assert.equal(gap.status, 410);
  assert.equal(gap.body.error.code, 'event_history_gap');
  const recoveredCursor = gap.body.error.details?.cursor;
  assert.equal(typeof recoveredCursor, 'string');
  assert.ok(gap.body.error.details.oldestSeq >= 2);
  assert.ok(gap.body.error.details.headSeq >= 1);

  // Single-shot resync: feeding details.cursor right back succeeds immediately with 200.
  const resynced = await bridge.request(`/v1/sessions/${id}/events?cursor=${encodeURIComponent(recoveredCursor)}&wait=0`, {
    token,
  });
  assert.equal(resynced.status, 200);
});

test('importDirectory over 1,000 archived sessions stays fast with zero disk rewrites and cleans <7d noop residue', async (t) => {
  const dir = makeTmpDir(t, 'laa-scale-');
  const file = join(dir, 'sessions.json');
  let clock = Date.parse('2026-12-08T00:00:00.000Z');
  const now = () => clock;
  const sessionStore = createSessionStore({ file, now });

  const archivedAt = '2026-12-07T00:00:00.000Z'; // 1 day old (< 7d compaction threshold)
  const agents = Array.from({ length: 1_000 }, (_, i) =>
    makeAgent(`arch-${i}`, { status: 'closed', archivedAt, updatedAt: archivedAt }));
  const daemon = {
    list: async () => agents,
    workspacePins: async () => [],
    capabilities: () => ({ effortUpdate: false, modelUpdate: false }),
    tidyWorkspaces: async () => ({ archived: [], skipped: 0 }),
  };
  const svc = createSessionService({ sessionStore, daemon, now, syncFreshMs: 0 });

  await svc.syncDaemon({ force: true, syncDecisions: false });
  // Inject a closed->closed no-op event on a <7d archived session and verify prune cleans it.
  const sampleId = sessionStore.all()[0].id;
  sessionStore.update(sampleId, () => [{ type: 'session.phase', payload: { phase: 'closed', previous: 'closed' } }]);
  clock += 5_000;
  await svc.syncDaemon({ force: true, syncDecisions: false });
  assert.equal(sessionStore.eventPage(sampleId, { afterSeq: 0, limit: 100 }).items.length, 0,
    'archived <7d session no-op phase residue must be pruned');

  const mtimeBefore = statSync(file).mtimeMs;
  const t0 = performance.now();
  for (let i = 0; i < 5; i += 1) {
    clock += 5_000;
    await svc.syncDaemon({ force: true, syncDecisions: false });
  }
  const avgMs = (performance.now() - t0) / 5;

  assert.equal(statSync(file).mtimeMs, mtimeBefore, 'unchanged 1,000-row directory syncs must not rewrite sessions.json');
  assert.ok(avgMs < 250, `steady-state 1,000-row sync should stay well under 250ms (avg ${avgMs.toFixed(1)}ms)`);
});

test('compactBridgeDb drops storm sessions/update rows while preserving settings, other events, and shadow match', async (t) => {
  const dir = makeTmpDir(t, 'laa-compact-');
  const file = join(dir, 'sessions.json');
  const dbPath = join(dir, 'bridge.db');
  const sessionStore = createSessionStore({ file, now: () => Date.parse('2026-12-08T00:00:00.000Z') });
  sessionStore.importDirectory([makeAgent('agent-compact-1')]);

  const db = openBridgeDb(dbPath, { createDir: true });
  db.prepare(`INSERT INTO settings (key, value) VALUES ('enforce_cascade', '1') ON CONFLICT(key) DO UPDATE SET value = excluded.value`).run();
  const insert = db.prepare(`INSERT INTO state_events (at, area, entity, entity_id, op, data) VALUES (?, ?, ?, ?, ?, ?)`);
  insert.run('2026-12-07T10:00:00.000Z', 'decisions', 'decision', 'dec_1', 'insert', '{}');
  insert.run('2026-12-07T20:00:00.000Z', 'sessions', 'session', 'ses_1', 'update', '{}');
  insert.run('2026-12-07T21:00:00.000Z', 'sessions', 'session', 'ses_1', 'update', '{}');
  insert.run('2026-12-08T00:10:00.000Z', 'sessions', 'session', 'ses_1', 'update', '{}');
  db.close();

  const dry = compactBridgeDb({ stateDir: dir, apply: false });
  assert.equal(dry.droppedStormEvents, 2);
  assert.equal(dry.preservedEvents, 2);
  assert.equal(dry.shadowMatched, true);
  assert.equal(dry.integrity, 'ok');
  assert.equal(dry.swapped, false);

  const applied = compactBridgeDb({ stateDir: dir, apply: true });
  assert.equal(applied.swapped, true);
  assert.equal(applied.shadowMatched, true);
  assert.equal(applied.integrity, 'ok');

  const reopened = openBridgeDb(dbPath, { readOnly: true });
  try {
    assert.equal(reopened.prepare(`SELECT value FROM settings WHERE key = 'enforce_cascade'`).get().value, '1');
    const keptUpdates = reopened.prepare(`SELECT count(*) AS n FROM state_events WHERE area = 'sessions' AND op = 'update'`).get().n;
    assert.equal(keptUpdates, 1, 'storm sessions/update events must be dropped while keeping non-storm update');
    const keptDecision = reopened.prepare(`SELECT count(*) AS n FROM state_events WHERE area = 'decisions'`).get().n;
    assert.equal(keptDecision, 1);
  } finally {
    reopened.close();
  }
});

test('B8: daemonDeletedAt reconciles unpinned active phases to closed+archivedAt, skips pinned, and stays zero-rewrite idempotent', (t) => {
  const dir = makeTmpDir(t, 'laa-b8-');
  const file = join(dir, 'sessions.json');
  let clock = Date.parse('2026-12-16T00:00:00.000Z');
  const makeRow = (id, phase, favorite = false) => ({
    id,
    requestId: `req-${id}`,
    name: id,
    phase,
    version: 1,
    favorite,
    createdAt: '2026-12-15T00:00:00.000Z',
    updatedAt: '2026-12-15T00:00:00.000Z',
    daemonArchivedAt: null,
    daemonDeletedAt: '2026-12-15T12:00:00.000Z',
    archivedAt: null,
  });
  writeFileSync(file, JSON.stringify({
    schema: 1,
    sessions: {
      ses_0000000000000001: makeRow('ses_0000000000000001', 'running', false),
      ses_0000000000000002: makeRow('ses_0000000000000002', 'awaiting_decision', false),
      ses_0000000000000003: makeRow('ses_0000000000000003', 'running', true),
    },
    streams: {},
  }));
  const store = createSessionStore({ file, now: () => clock });
  const first = store.reconcileDaemonTombstones();
  assert.equal(first.reconciled, 2);
  const r1 = store.get('ses_0000000000000001');
  const r2 = store.get('ses_0000000000000002');
  const r3 = store.get('ses_0000000000000003');
  assert.equal(r1.phase, 'closed');
  assert.equal(r1.archivedAt, '2026-12-15T12:00:00.000Z');
  assert.equal(r1.archiveSource, 'daemon_reconciled');
  assert.equal(r2.phase, 'closed');
  assert.equal(r3.phase, 'running', 'pinned tombstone must remain untouched');
  assert.equal(r3.archivedAt, null);

  const mtimeBefore = statSync(store.file).mtimeMs;
  clock += 5000;
  const second = store.reconcileDaemonTombstones();
  assert.equal(second.reconciled, 0);
  assert.equal(statSync(store.file).mtimeMs, mtimeBefore, 'second reconcile must not rewrite sessions.json');
});
