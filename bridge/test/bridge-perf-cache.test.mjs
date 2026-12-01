import assert from 'node:assert/strict';
import { chmodSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { createJsonFile, skipWrite } from '../src/routes/state-file.mjs';
import { createSessionStore } from '../src/sessions/store.mjs';
import { createSessionService, SYNC_FRESH_MS } from '../src/sessions/service.mjs';
import { daemonAdapter, daemonSessionID } from '../src/sessions/daemon.mjs';
import { createDecisionStore } from '../src/decisions/store.mjs';
import { createDecisionService } from '../src/decisions/service.mjs';
import { createGoogleConnection } from '../src/google/connection.mjs';

test('createJsonFile: stat cache hit, external file invalidation, compact serialization, and skipWrite', (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-bridge-state-cache-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const file = join(dir, 'state.json');

  const store = createJsonFile({
    file,
    schema: 1,
    initial: () => ({ items: {} }),
    compact: true,
  });

  let announcements = 0;
  store.subscribe(() => { announcements += 1; });

  store.mutate((doc) => { doc.items.a = { count: 1 }; }, { tag: 'a' });
  assert.equal(announcements, 1);

  const rawCompact = readFileSync(file, 'utf8');
  assert.equal(rawCompact.trim().includes('\n'), false, 'compact mode writes single-line JSON');

  const statBefore = statSync(file);

  // readView() hits memory cache without re-reading or cloning; read() returns an isolated clone.
  const view1 = store.readView();
  const view2 = store.readView();
  assert.equal(view1, view2, 'cache hit returns the same parsed object for readView()');

  const cloned = store.read();
  assert.notEqual(cloned, view1, 'read() returns a defensive clone');
  cloned.items.a.count = 999;
  assert.equal(store.readView().items.a.count, 1, 'mutating cloned read() does not corrupt cache');

  // External file replacement invalidates cache via mtimeMs/size/ino.
  const external = { schema: 1, items: { a: { count: 42 } } };
  writeFileSync(file, `${JSON.stringify(external)}\n`, { mode: 0o600 });
  assert.equal(store.readView().items.a.count, 42);

  // skipWrite via sentinel and via controls.skipWrite() both avoid writing or announcing.
  const statMid = statSync(file);
  const res1 = store.mutate((doc) => {
    doc.items.a.count = 1000; // ignored because skipWrite discards disk write
    return skipWrite('kept');
  });
  assert.equal(res1, 'kept');
  assert.equal(announcements, 1);
  assert.equal(statSync(file).ino, statMid.ino);
  assert.equal(store.readView().items.a.count, 42);

  const res2 = store.mutate((_doc, controls) => {
    controls.skipWrite();
    return 'skipped-by-control';
  });
  assert.equal(res2, 'skipped-by-control');
  assert.equal(announcements, 1);
  assert.equal(statSync(file).ino, statMid.ino);
  assert.notEqual(statBefore.ino, 0);
});

test('sessionStore: importDirectory skips write on observedAt-only refresh and read paths do not mutate cache', (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-bridge-store-noop-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  let clock = Date.parse('2026-12-01T00:00:00.000Z');
  const now = () => clock;
  const file = join(dir, 'sessions.json');
  const store = createSessionStore({ file, now });

  const baseRow = {
    id: 'ses_1111111111111111',
    requestId: 'paseo-1',
    source: 'paseo',
    parentId: null,
    routine: null,
    projectId: 'prj_000000000000',
    workspaceId: 'wks_1',
    cwd: '/tmp',
    name: 'Test Session',
    nameSource: 'agent',
    profile: 'claude',
    workspaceTitle: 'Workspace',
    workspaceRootCount: 1,
    requested: { provider: 'claude', model: 'claude-opus-5-5', effort: 'high' },
    observed: { provider: 'claude', model: 'claude-opus-5-5', effort: 'high' },
    phase: 'awaiting_review',
    pending: { hash: 'abc', count: 0, kinds: [], ids: [] },
    runtimeVerified: true,
    permissionLevel: 2,
    observedFast: false,
    fastAvailable: true,
    harness: 'claude',
    account: null,
    daemonStatus: 'idle',
    favorite: false,
    archivedAt: null,
    daemonArchivedAt: null,
    version: 1,
    delegate: { sessionId: 'agent-1' },
    createdAt: '2026-12-01T00:00:00.000Z',
    updatedAt: '2026-12-01T00:00:00.000Z',
    sourceUpdatedAt: '2026-12-01T00:00:00.000Z',
    observedAt: new Date(clock).toISOString(),
    attentionTimestamp: '2026-12-01T00:00:00.000Z',
    attentionReason: null,
    requiresAttention: false,
  };

  store.importDirectory([baseRow]);
  const statAfterFirst = statSync(file);

  // Advance clock so observedAt changes, while all meaningful fields remain identical.
  clock += 5000;
  let wrote = false;
  const unsub = store.subscribe(() => { wrote = true; });
  const transitions = store.importDirectory([{ ...baseRow, observedAt: new Date(clock).toISOString() }]);
  unsub();

  assert.deepEqual(transitions, []);
  assert.equal(wrote, false, 'pure observedAt refresh must skip disk write');
  assert.equal(statSync(file).ino, statAfterFirst.ino);
  assert.equal(statSync(file).mtimeMs, statAfterFirst.mtimeMs);

  // Meaningful change (phase) triggers write and transition event.
  clock += 1000;
  const phaseTransitions = store.importDirectory([{ ...baseRow, phase: 'running', daemonStatus: 'running', observedAt: new Date(clock).toISOString() }]);
  assert.equal(phaseTransitions.length, 1);
  assert.notEqual(statSync(file).ino, statAfterFirst.ino);

  // Non-mutating reads over retention boundary do not mutate cached stream events.
  clock += 25 * 60 * 60 * 1000;
  assert.deepEqual(store.allEvents(baseRow.id), []);
  assert.equal(store.oldestSeq(baseRow.id), 2);
  assert.deepEqual(store.seqInfo([baseRow.id]).get(baseRow.id), { lastSeq: 1, oldestSeq: 2 });
  assert.equal(store.readEvents(baseRow.id, { afterSeq: 0 }).items.length, 0);
});

test('syncDaemon: honors SYNC_FRESH_MS TTL cache, bypasses on force, and invalidates on mutations/decisions', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-bridge-sync-ttl-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  let clock = Date.parse('2026-12-01T10:00:00.000Z');
  const now = () => clock;

  let listCalls = 0;
  const rows = [{
    id: 'agent-ttl',
    title: 'TTL Session',
    workspaceId: 'wks_ttl',
    provider: 'claude',
    status: 'running',
    createdAt: '2026-12-01T09:59:00.000Z',
    updatedAt: '2026-12-01T09:59:00.000Z',
    labels: {},
  }];
  const client = {
    close: async () => {},
    fetchAgent: async ({ agentId }) => ({ agent: rows.find((r) => r.id === agentId) }),
    fetchAgents: async () => ({ entries: rows.map((agent) => ({ agent })), pageInfo: { nextCursor: null } }),
    fetchWorkspaces: async () => ({ entries: [{ id: 'wks_ttl', title: 'TTL WS' }], pageInfo: { nextCursor: null } }),
    setWorkspacePinned: async () => ({ pinnedAt: new Date(clock).toISOString() }),
    cancelAgent: async () => ({}),
  };

  const sessionStore = createSessionStore({ file: join(dir, 'sessions.json'), now });
  const daemon = daemonAdapter({ connect: async () => client, now });
  const origList = daemon.list;
  daemon.list = async () => {
    listCalls += 1;
    return origList();
  };
  listCalls = 0;
  const decisionStore = createDecisionStore({ dir, now });
  let sessionsProxy;
  const decisions = createDecisionService({
    store: decisionStore,
    sessionStore,
    daemon,
    notify: null,
    now,
    sessions: {
      syncDaemon: () => sessionsProxy.syncDaemon(),
      invalidateSync: () => sessionsProxy.invalidateSync(),
      decision: (id) => sessionsProxy.decision(id),
    },
  });
  const service = createSessionService({
    sessionStore,
    daemon,
    decisions,
    adapter: {},
    findWorkspace: async () => null,
    notify: async () => {},
    now,
  });
  sessionsProxy = service;

  assert.equal(SYNC_FRESH_MS, 2000);
  await service.syncDaemon();
  assert.equal(listCalls, 1);

  // Within SYNC_FRESH_MS, repeated syncDaemon / listSessions hits warm memory without hitting daemon.list.
  clock += 500;
  await service.listSessions();
  assert.equal(listCalls, 1);

  // { force: true } bypasses the TTL cache.
  await service.syncDaemon({ force: true });
  assert.equal(listCalls, 2);

  // After TTL expires, syncDaemon hits daemon.list again.
  clock += SYNC_FRESH_MS;
  await service.syncDaemon();
  assert.equal(listCalls, 3);

  // A local session mutation invalidates the cache immediately.
  const id = daemonSessionID('agent-ttl');
  await service.updateSession({ id, body: { favorite: true } });
  await service.syncDaemon();
  assert.equal(listCalls, 4);

  // A decision mutation (add / withdraw) invalidates the cache immediately.
  const added = decisions.add({
    requestId: 'dec-req-1',
    title: 'Check sync invalidation',
    summary: 'Confirm decision mutations invalidate session sync cache',
    impact: '【任せられる】Test only',
    options: [{ id: 'ok', label: 'OK', recommended: true }, { id: 'no', label: 'No' }],
    source: { paseoAgentId: 'agent-ttl' },
  });
  assert.ok(added.decision?.id);
  await service.syncDaemon();
  assert.equal(listCalls, 5);
});

test('googleConnection: caches OAuth access token in mode-0600 state file across instances, invalidates on 401, and diagnoses invalid_grant', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-bridge-google-cache-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  let clock = Date.parse('2026-12-01T12:00:00.000Z');
  const now = () => clock;
  const env = { LAA_BRIDGE_STATE_DIR: dir };

  let credentialReads = 0;
  let oauthCalls = 0;
  const makeFetch = (mode = 'ok') => async (url) => {
    const u = new URL(url);
    if (u.hostname === 'oauth2.googleapis.com') {
      oauthCalls += 1;
      if (mode === 'invalid_grant') {
        return new Response(JSON.stringify({ error: 'invalid_grant', error_description: 'Token has been expired or revoked.' }), { status: 400 });
      }
      return new Response(JSON.stringify({ access_token: `ya29.tok-${oauthCalls}`, expires_in: 3600 }), { status: 200 });
    }
    if (mode === '401') return new Response(JSON.stringify({ error: 'unauthorized' }), { status: 401 });
    return new Response(JSON.stringify({ ok: true }), { status: 200 });
  };

  const readCredential = async () => {
    credentialReads += 1;
    return { client_id: 'cid', client_secret: 'csec', refresh_token: 'rtok', calendar_id: 'primary' };
  };

  const firstConn = createGoogleConnection({ env, fetchImpl: makeFetch('ok'), readCredential, now, stateDir: dir });
  const tok1 = await firstConn.accessToken('calendar');
  assert.equal(tok1.value, 'ya29.tok-1');
  assert.equal(credentialReads, 1);
  assert.equal(oauthCalls, 1);

  const cacheFile = join(dir, 'google-token-cache.json');
  const st = statSync(cacheFile);
  assert.equal(st.mode & 0o777, 0o600, 'token cache file must be mode 0600');
  const rawDisk = readFileSync(cacheFile, 'utf8');
  assert.equal(rawDisk.includes('csec'), false, 'client_secret must never be written to disk');
  assert.equal(rawDisk.includes('rtok'), false, 'refresh_token must never be written to disk');

  // Simulate Bridge restart: brand-new connection instance reuses disk cache without calling helper or oauth2.
  clock += 60_000;
  const restartedConn = createGoogleConnection({ env, fetchImpl: makeFetch('ok'), readCredential, now, stateDir: dir });
  const tok2 = await restartedConn.accessToken('calendar');
  assert.equal(tok2.value, 'ya29.tok-1');
  assert.equal(credentialReads, 1);
  assert.equal(oauthCalls, 1);

  // A 401 clears both memory and disk cache so a subsequent restart refreshes properly.
  const failingConn = createGoogleConnection({ env, fetchImpl: makeFetch('401'), readCredential, now, stateDir: dir });
  await assert.rejects(failingConn.request('https://www.googleapis.com/calendar/v3/users/me/calendarList', {}, 'calendar'), { code: 'calendar_auth_required' });

  const after401Conn = createGoogleConnection({ env, fetchImpl: makeFetch('ok'), readCredential, now, stateDir: dir });
  const tok3 = await after401Conn.accessToken('calendar');
  assert.equal(tok3.value, 'ya29.tok-2');
  assert.equal(credentialReads, 2);
  assert.equal(oauthCalls, 2);

  // Expired token triggers refresh; Google returning invalid_grant yields diagnostic *_invalid_grant code.
  clock += 4_000_000;
  const expiredGrantConn = createGoogleConnection({ env, fetchImpl: makeFetch('invalid_grant'), readCredential, now, stateDir: dir });
  await assert.rejects(expiredGrantConn.accessToken('calendar'), (err) => err.code === 'calendar_invalid_grant' && /invalid_grant/.test(err.message));
  await assert.rejects(expiredGrantConn.accessToken('drive'), (err) => err.code === 'drive_invalid_grant' && /invalid_grant/.test(err.message));
  await assert.rejects(expiredGrantConn.scopedAccessToken('https://www.googleapis.com/auth/drive.readonly'), (err) => err.code === 'drive_invalid_grant');
  chmodSync(cacheFile, 0o600);
});
