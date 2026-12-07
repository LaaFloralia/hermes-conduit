// 2026-12-08: an archived row older than the 7-day compaction had its
// `pending` cleared by every prune, so every directory sync saw a pending
// change, appended a no-op `session.phase` (closed -> closed) event and
// rewrote sessions.json. With ~3,400 archived rows the file reached 150 MB,
// GET /v1/sessions took 13-21 s, and the app's 20 s reconcile lookup failed
// with "Macに届きません".
import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, statSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createSessionStore } from '../src/sessions/store.mjs';
import { createSessionService } from '../src/sessions/service.mjs';

const DAY = 86_400_000;

function tmp(t) {
  const dir = mkdtempSync(join(tmpdir(), 'laa-sync-storm-'));
  const prevMode = process.env.LAA_BRIDGE_DB_MODE;
  process.env.LAA_BRIDGE_DB_MODE = 'off';
  t.after(() => {
    if (prevMode === undefined) delete process.env.LAA_BRIDGE_DB_MODE; else process.env.LAA_BRIDGE_DB_MODE = prevMode;
    rmSync(dir, { recursive: true, force: true });
  });
  return dir;
}

const archivedAgent = (id, archivedAt) => ({
  id,
  provider: 'antigravity',
  model: 'gemini-4-neon',
  status: 'closed',
  cwd: '/Users/laa',
  workspaceId: 'ws-1',
  title: `Archived ${id}`,
  createdAt: '2026-11-01T00:00:00.000Z',
  updatedAt: archivedAt,
  archivedAt,
  requiresAttention: true,
  attentionReason: 'finished',
  attentionTimestamp: '2026-11-01T01:00:00.000Z',
  pendingPermissions: [],
});

function service(sessionStore, agents, now, calls = { list: 0 }) {
  const daemon = {
    list: async () => { calls.list += 1; return agents; },
    workspacePins: async () => [],
    capabilities: () => ({ effortUpdate: false, modelUpdate: false }),
    tidyWorkspaces: async () => ({ archived: [], skipped: 0 }),
  };
  return createSessionService({ sessionStore, daemon, now, syncFreshMs: 0 });
}

const totalEvents = (file) => {
  // Read through a fresh store so the count reflects what is on disk.
  const reader = createSessionStore({ file, now: () => Date.now(), retentionMs: Infinity });
  return reader.all().reduce((n, row) => n + (reader.headSeq(row.id) - reader.oldestSeq(row.id) + 1), 0);
};

test('directory sync of long-archived rows converges: no phase events, no rewrites', async (t) => {
  const dir = tmp(t);
  const file = join(dir, 'sessions.json');
  let clock = Date.parse('2026-12-08T00:00:00.000Z');
  const now = () => clock;
  const sessionStore = createSessionStore({ file, now });
  const agents = Array.from({ length: 5 }, (_, i) => archivedAgent(`agent-${i}`, new Date(clock - 20 * DAY).toISOString()));
  const svc = service(sessionStore, agents, now);

  await svc.syncDaemon({ force: true, syncDecisions: false });
  clock += 5_000;
  await svc.syncDaemon({ force: true, syncDecisions: false });
  const heads = new Map(sessionStore.all().map((row) => [row.id, sessionStore.headSeq(row.id)]));
  const versions = new Map(sessionStore.all().map((row) => [row.id, row.version]));
  const mtime = statSync(file).mtimeMs;

  for (const delta of [5_000, 15_000, 60_000, 3_600_000]) {
    clock += delta;
    await svc.syncDaemon({ force: true, syncDecisions: false });
  }

  for (const row of sessionStore.all()) {
    assert.equal(sessionStore.headSeq(row.id), heads.get(row.id), `${row.id}: no new events`);
    assert.equal(row.version, versions.get(row.id), `${row.id}: version unchanged`);
    assert.notEqual(row.pending, null, 'compaction keeps the pending summary the sync compares');
  }
  assert.equal(statSync(file).mtimeMs, mtime, 'sessions.json is not rewritten for unchanged archived rows');
});

test('a stored row without a pending summary is not a change against an empty one', (t) => {
  const dir = tmp(t);
  let clock = Date.parse('2026-12-08T00:00:00.000Z');
  const store = createSessionStore({ file: join(dir, 'sessions.json'), now: () => clock });
  const id = 'ses_00000000000000a1';
  const row = {
    id, requestId: 'r', phase: 'closed', version: 3, pending: null, requiresAttention: false,
    daemonArchivedAt: '2026-12-07T00:00:00.000Z', createdAt: '2026-12-01T00:00:00.000Z',
  };
  store.create({ record: row });
  const head = store.headSeq(id);
  const transitions = store.importDirectory([{ ...row, pending: { hash: 'h-empty', count: 0, kinds: [], ids: [] } }]);
  assert.deepEqual(transitions, []);
  assert.equal(store.headSeq(id), head);
  assert.equal(store.get(id).version, 3);

  // A real new pending request is still a change.
  store.importDirectory([{ ...row, phase: 'closed', pending: { hash: 'h-one', count: 1, kinds: ['permission'], ids: ['p1'] } }]);
  assert.equal(store.headSeq(id), head + 1);
});

test('prune drops the no-op phase residue of long-archived rows and keeps lastSeq and real events', (t) => {
  const dir = tmp(t);
  const file = join(dir, 'sessions.json');
  let clock = Date.parse('2026-12-07T12:00:00.000Z');
  const store = createSessionStore({ file, now: () => clock });
  const oldId = 'ses_00000000000000b1';
  const liveId = 'ses_00000000000000b2';
  const archivedAt = new Date(clock - 20 * DAY).toISOString();
  store.create({
    record: { id: oldId, requestId: 'r1', phase: 'closed', version: 1, daemonArchivedAt: archivedAt,
      pending: { hash: 'h', count: 0, kinds: [], ids: [] }, createdAt: archivedAt },
    events: [{ type: 'session.archived', payload: {} }],
  });
  store.create({
    record: { id: liveId, requestId: 'r2', phase: 'awaiting_decision', version: 1,
      pending: { hash: 'h', count: 0, kinds: [], ids: [] }, createdAt: archivedAt },
  });
  // Recreate the storm's residue directly in the journal.
  for (let i = 0; i < 50; i += 1) {
    store.update(oldId, () => [{ type: 'session.phase', payload: { phase: 'closed', previous: 'closed' } }]);
    store.update(liveId, () => [{ type: 'session.phase', payload: { phase: 'awaiting_decision', previous: 'awaiting_decision' } }]);
  }
  const oldHead = store.headSeq(oldId);
  const liveHead = store.headSeq(liveId);
  assert.equal(oldHead, 51);

  clock += 1_000;
  store.update(liveId, () => []); // any write runs prune

  assert.equal(store.headSeq(oldId), oldHead, 'lastSeq is kept so old cursors still see a gap');
  const page = store.eventPage(oldId, { afterSeq: 0, limit: 100 });
  assert.deepEqual(page.items.map((event) => event.type), ['session.archived'], 'only the real event remains');
  // A live (not archived) session keeps same-phase events: they announce pending changes.
  assert.equal(store.eventPage(liveId, { afterSeq: 0, limit: 100 }).items.length, 50);
  assert.equal(store.headSeq(liveId), liveHead);
  assert.ok(totalEvents(file) > 0);
});

test('a requestId lookup does not wait for a directory sync', async (t) => {
  const dir = tmp(t);
  const clock = Date.parse('2026-12-08T00:00:00.000Z');
  const sessionStore = createSessionStore({ file: join(dir, 'sessions.json'), now: () => clock });
  const calls = { list: 0 };
  const svc = service(sessionStore, [], () => clock, calls);
  sessionStore.create({ record: { id: 'ses_00000000000000c1', requestId: '6c0b7c6e-5f8e-4b8e-9d55-1f2d3c4b5a69',
    phase: 'running', version: 1, projectId: null, workspaceId: 'home', createdAt: new Date(clock).toISOString() } });

  const found = await svc.listSessions({ requestId: '6c0b7c6e-5f8e-4b8e-9d55-1f2d3c4b5a69' });
  assert.equal(calls.list, 0, 'no Work engine directory read for a reconcile lookup');
  assert.deepEqual(found.items.map((row) => row.id), ['ses_00000000000000c1']);

  await svc.listSessions({});
  assert.equal(calls.list, 1, 'the regular list still syncs');
});
