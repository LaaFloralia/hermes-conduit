import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import test from 'node:test';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { startBridge } from './helpers.mjs';
import { daemonAdapter, daemonSessionID } from '../src/sessions/daemon.mjs';
import { PIN_LABEL } from '../src/sessions/pin-guard.mjs';
import { BridgeError } from '../src/errors.mjs';
import { createSessionService } from '../src/sessions/service.mjs';
import { createSessionStore } from '../src/sessions/store.mjs';
import { buildLifecycleContextMap, sessionDisposition } from '../src/sessions/lifecycle.mjs';
import { createFlowPipeline } from '../src/flow/pipeline.mjs';
import { createFlowStore } from '../src/flow/store.mjs';
import { createMonetInbox } from '../src/monet/inbox.mjs';
import { createDecisionStore } from '../src/decisions/store.mjs';
import { createProjectStore } from '../src/routes/projects.mjs';

function makeDaemonFixture() {
  const calls = [];
  const agents = [
    { id: 'ag-root', title: 'MHNow｜v2', provider: 'antigravity', status: 'idle', workspaceId: 'lws_mhnow', labels: {}, createdAt: '2026-12-08T15:00:00Z', updatedAt: '2026-12-09T04:00:00Z' },
    { id: 'ag-kid', title: '子｜検品', provider: 'antigravity', status: 'idle', workspaceId: 'lws_mhnow', labels: { 'paseo.parent-agent-id': 'ag-root' }, createdAt: '2026-12-08T15:01:00Z', updatedAt: '2026-12-09T04:00:00Z' },
    { id: 'ag-home', title: 'PoGo｜位置偽装', provider: 'antigravity', status: 'idle', workspaceId: 'lws_pogo', labels: {}, createdAt: '2026-12-08T10:00:00Z', updatedAt: '2026-12-09T04:00:00Z' },
  ];
  const workspaces = [
    { id: 'lws_mhnow', workspaceKind: 'local', pinnedAt: null },
    { id: 'lws_pogo', workspaceKind: 'local', pinnedAt: null },
  ];
  const client = {
    close: async () => {},
    fetchAgent: async ({ agentId }) => ({ agent: agents.find((a) => a.id === agentId) }),
    fetchAgents: async () => ({ entries: agents.map((agent) => ({ agent })), pageInfo: { nextCursor: null } }),
    fetchWorkspaces: async () => ({ entries: workspaces.filter((w) => !w.archived) }),
    archiveAgent: async (id) => { calls.push(['archiveAgent', id]); agents.find((a) => a.id === id).archivedAt = '2026-12-09T22:00:00Z'; },
    setWorkspacePinned: async (id, pinned) => {
      calls.push(['setWorkspacePinned', id, pinned]);
      const ws = workspaces.find((w) => w.id === id);
      ws.pinnedAt = pinned ? '2026-12-09T22:00:00Z' : null;
      return { pinnedAt: ws.pinnedAt };
    },
    updateAgent: async (id, { labels }) => {
      calls.push(['updateAgent', id, labels]);
      const a = agents.find((row) => row.id === id);
      a.labels = { ...(a.labels ?? {}) };
      for (const [k, v] of Object.entries(labels ?? {})) {
        if (v === null) delete a.labels[k];
        else a.labels[k] = String(v);
      }
      return { agent: a };
    },
    archiveWorkspace: async (id) => { calls.push(['archiveWorkspace', id]); workspaces.find((w) => w.id === id).archived = true; return { error: null }; },
    restoreWorkspace: async (id) => { calls.push(['restoreWorkspace', id]); workspaces.find((w) => w.id === id).archived = false; },
    refreshAgent: async (id) => { calls.push(['refreshAgent', id]); agents.find((a) => a.id === id).archivedAt = null; },
  };
  return { calls, agents, workspaces, client, daemon: daemonAdapter({ connect: async () => client, now: () => Date.parse('2026-12-10T00:00:00Z') }) };
}

test('Bridge updateSession refuses archiving pinned sessions, combined unpin+archive, automated unpin, and pinned child trees; mirrors laa.pinned for home workspace', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'bridge-pin-')); t.after(() => rmSync(dir, { recursive: true, force: true }));
  const f = makeDaemonFixture();
  const store = createSessionStore({ file: join(dir, 'sessions.json') });
  const service = createSessionService({ sessionStore: store, daemon: f.daemon, adapter: {}, findWorkspace: async () => null, notify: async () => {}, syncFreshMs: 0 });
  await service.syncDaemon();

  const rootId = daemonSessionID('ag-root');
  const kidId = daemonSessionID('ag-kid');
  const homeId = daemonSessionID('ag-home');
  // Simulate a Bridge-created home-workspace session (like PoGo 01a24c30).
  store.update(homeId, (row) => { row.workspaceId = 'home'; return []; });

  // Owner pins home-workspace session -> mirrors laa.pinned onto Work agent even though workspaceId === 'home'.
  await service.updateSession({ id: homeId, body: { favorite: true }, owner: true });
  assert.equal(store.get(homeId).favorite, true);
  assert.equal(f.agents.find((a) => a.id === 'ag-home').labels['laa.pinned'], 'true');

  // Direct archive, combined { archived: true, favorite: false }, and automated { favorite: false } MUST ALL FAIL CLOSED.
  await assert.rejects(service.updateSession({ id: homeId, body: { archived: true }, owner: true }), { status: 409, code: 'session_pinned' });
  await assert.rejects(service.updateSession({ id: homeId, body: { archived: true, favorite: false }, owner: true }), { status: 409, code: 'session_pinned' });
  await assert.rejects(service.updateSession({ id: homeId, body: { favorite: false }, owner: false }), { status: 409, code: 'session_pinned' });
  assert.equal(store.get(homeId).favorite, true);
  assert.equal(store.get(homeId).archivedAt, null);

  // Pinning a child blocks archiving its parent.
  store.update(kidId, (row) => { row.favorite = true; return []; });
  await assert.rejects(service.updateSession({ id: rootId, body: { archived: true }, owner: true }), { status: 409, code: 'session_pinned' });
  assert.equal(store.get(rootId).archivedAt, null);
  assert.equal(store.get(kidId).archivedAt, null);

  // Even when a session is pinned only on the daemon workspace (not yet favorite in Bridge), daemon.archive refuses it.
  store.update(kidId, (row) => { row.favorite = false; return []; });
  f.workspaces.find((w) => w.id === 'lws_mhnow').pinnedAt = '2026-12-09T22:00:00Z';
  await assert.rejects(service.updateSession({ id: rootId, body: { archived: true }, owner: true }), { status: 409, code: 'session_pinned' });
  assert.equal(store.get(rootId).archivedAt, null);
  assert.equal(f.calls.filter(([op]) => op === 'archiveAgent').length, 0);

  // Explicit owner unpin (without archived: true) succeeds and clears laa.pinned, after which archive succeeds.
  await service.updateSession({ id: homeId, body: { favorite: false }, owner: true });
  assert.equal(store.get(homeId).favorite, false);
  assert.equal(f.agents.find((a) => a.id === 'ag-home').labels['laa.pinned'], undefined);
  const archived = await service.updateSession({ id: homeId, body: { archived: true }, owner: true });
  assert.ok(archived.session.archivedAt);
});

test('unpinned manual New Session can be archived automatically; pinned manual New Session remains strictly blocked', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'bridge-owner-')); t.after(() => rmSync(dir, { recursive: true, force: true }));
  const f = makeDaemonFixture();
  const store = createSessionStore({ file: join(dir, 'sessions.json') });
  const service = createSessionService({ sessionStore: store, daemon: f.daemon, adapter: {}, findWorkspace: async () => null, notify: async () => {}, syncFreshMs: 0 });
  await service.syncDaemon();
  const id = daemonSessionID('ag-home');
  store.update(id, row => { row.createdBy = 'dev_owner'; row.manualSession = true; row.phase = 'awaiting_review'; row.favorite = true; return []; });
  // Pinned manual session is strictly blocked from automated archive.
  await assert.rejects(service.updateSession({ id, body: { archived: true }, owner: false }), { code: 'session_pinned' });
  assert.equal(store.get(id).archivedAt, null);
  // A concurrent restart or pause after review still blocks the final write.
  for (const phase of ['running', 'paused', 'stop_unconfirmed']) {
    store.update(id, row => { row.favorite = false; row.phase = phase; return []; });
    await assert.rejects(service.updateSession({ id, body: { archived: true }, owner: false }), { code: 'session_running' });
    assert.equal(store.get(id).archivedAt, null);
  }
  store.update(id, row => { row.phase = 'awaiting_review'; return []; });
  await service.updateSession({ id, body: { archived: true }, owner: false });
  assert.ok(store.get(id).archivedAt);
});

test('Bridge tidyWorkspaces protects Bridge favorite sessions even when workspace pinnedAt is null', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'bridge-tidy-pin-')); t.after(() => rmSync(dir, { recursive: true, force: true }));
  const f = makeDaemonFixture();
  const store = createSessionStore({ file: join(dir, 'sessions.json') });
  let clock = Date.parse('2026-12-09T14:00:00Z');
  const service = createSessionService({
    sessionStore: store, daemon: f.daemon, adapter: {}, findWorkspace: async () => null, notify: async () => {},
    syncFreshMs: 0, now: () => clock,
  });
  // First sync sees active session; owner pins it in Bridge.
  await service.syncDaemon();
  store.update(daemonSessionID('ag-root'), (row) => { row.favorite = true; return []; });
  // Even if the agent was archived externally and 1 hour passes, tidyWorkspaces through syncDaemon MUST protect lws_mhnow.
  f.agents[0].archivedAt = '2026-12-09T13:59:37.985Z';
  f.agents[1].archivedAt = '2026-12-09T13:59:37.985Z';
  clock = Date.parse('2026-12-09T15:00:00Z');
  f.calls.length = 0;
  await service.syncDaemon();
  assert.equal(f.workspaces.find((w) => w.id === 'lws_mhnow').archived, undefined);
  assert.equal(f.calls.filter(([op]) => op === 'setWorkspacePinned' || op === 'archiveWorkspace').length, 0);
});

test('Bridge lifecycle disposition and flow archiveSessionSafe block favorite, laa.pinned, pinned-workspace, and pinned-descendant sessions', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'bridge-flow-pin-')); t.after(() => rmSync(dir, { recursive: true, force: true }));
  const now = () => Date.parse('2026-12-10T00:00:00Z');
  const sessionStore = createSessionStore({ file: join(dir, 'sessions.json'), now });
  const projectStore = createProjectStore({ file: join(dir, 'projects.json'), now });
  const decisionStore = createDecisionStore({ dir, now });
  const flows = createFlowStore({ dir, now });
  const inbox = createMonetInbox({ dir, now });

  sessionStore.create({ record: { id: 'ses_1111111111111111', parentId: null, workspaceId: 'lws_a', delegate: { sessionId: 'ag-1' }, phase: 'awaiting_review', favorite: false, labels: { 'laa.pinned': 'true' }, archivedAt: null } });
  sessionStore.create({ record: { id: 'ses_2222222222222222', parentId: null, workspaceId: 'lws_b', delegate: { sessionId: 'ag-2' }, phase: 'awaiting_review', favorite: false, archivedAt: null } });
  sessionStore.create({ record: { id: 'ses_3333333333333333', parentId: 'ses_2222222222222222', workspaceId: 'lws_b', delegate: { sessionId: 'ag-3' }, phase: 'awaiting_review', favorite: true, archivedAt: null } });

  const ctxMap = buildLifecycleContextMap({ sessionStore, projectStore, decisions: null, flows, inbox });
  const d1 = sessionDisposition(sessionStore.get('ses_1111111111111111'), { ...ctxMap.forSession(sessionStore.get('ses_1111111111111111')), hasVerifiedVerdict: true });
  assert.equal(d1.action, 'keep');
  assert.ok(d1.blockers.includes('pinned'));

  const d2 = sessionDisposition(sessionStore.get('ses_2222222222222222'), { ...ctxMap.forSession(sessionStore.get('ses_2222222222222222')), hasVerifiedVerdict: true });
  assert.equal(d2.action, 'keep');
  assert.ok(d2.blockers.includes('pinned'));

  // Flow pipeline orphan archival MUST NOT call runners.archive for laa.pinned or parent of pinned child.
  const archiveCalls = [];
  const logs = [];
  const proj = projectStore.ensureDefault();
  flows.create({
    projectId: proj.id, requestId: 'req-pin-flow', size: 'S', risk: [], dryStaff: true,
    request: { title: 'テスト要件', details: null, ownerText: null, repo: null, refs: [] },
  });
  const flw = flows.list()[0];
  flows.advance(flw.id, 'intake', 'withdrawn', {
    advisor: { profile: 'neon-high', sessionId: 'ses_1111111111111111', state: 'done' },
    packages: [{ id: 'p1', requirementId: 'req_1', title: 'pkg', profile: 'neon-high', state: 'verified', sessionId: 'ses_2222222222222222', after: [] }],
  });
  const pipeline = createFlowPipeline({
    flows, inbox, requirements: { get: () => null, list: () => [] }, projects: projectStore,
    sessionStore, decisionStore,
    runners: { archive: async (sid) => { archiveCalls.push(sid); } },
    config: () => ({ retryMs: 1000, maxRunningPackages: 2, maxRework: 1, maxWaitMinutes: 30, staff: { rosterFile: '', max: 1, min: 0 }, implementation: { allowedProfiles: [], defaultProfile: 'neon-high' }, inbox: { verifyOrigins: [] } }),
    now, log: (entry) => logs.push(entry),
  });
  const count = await pipeline.reconcileOrphanFlowSessions({ force: true });
  assert.equal(count, 0);
  assert.deepEqual(archiveCalls, []);
  assert.ok(logs.some((e) => e.event === 'flow_session_auto_archive_blocked' && e.sessionId === 'ses_1111111111111111' && e.gate === 'pinned'));
  assert.ok(logs.some((e) => e.event === 'flow_session_auto_archive_blocked' && e.sessionId === 'ses_2222222222222222' && e.gate === 'pinned_tree'));
});

test('Bridge HTTP followup report-done/confirm and PATCH /v1/sessions/:id NEVER archive a pinned session', async (t) => {
  const token = 'monet-pin-test-token';
  const tokenHash = createHash('sha256').update(token).digest('hex');
  const archivedViaDaemon = [];
  const bridge = await startBridge({
    monet: { tokenHash },
    sessions: {
      daemon: {
        list: async () => [],
        workspacePins: async () => [],
        exists: async () => true,
        setAgentPinned: async () => ({}),
        archive: async (ids) => { archivedViaDaemon.push(...(Array.isArray(ids) ? ids : [ids])); },
      },
    },
  });
  t.after(() => bridge.close());

  const ownerToken = await bridge.token(['sessions:read', 'sessions:write']);
  const seeded = createSessionStore({ file: join(bridge.stateDir, 'sessions.json') });
  const iso = new Date().toISOString();
  seeded.create({
    record: {
      id: 'ses_f394a8c7bede8646', requestId: 'mhnow-pin', projectId: null, workspaceId: 'home', cwd: '/Users/laa',
      name: 'Magnolia｜モンハンNow非表示出品v2', profile: 'neon-xhigh', phase: 'awaiting_review', daemonStatus: 'idle',
      favorite: true, archivedAt: null, daemonArchivedAt: null, daemonDeletedAt: null,
      delegate: { sessionId: '01a25639-a03b-8a2c-ad11-3e251ad4afc7' },
      createdBy: null, createdAt: iso, updatedAt: iso,
    },
  });
  await bridge.restart();

  // Direct HTTP PATCH archive (even with favorite: false in the same request) MUST return 409 session_pinned.
  const patch1 = await bridge.request('/v1/sessions/ses_f394a8c7bede8646', {
    method: 'PATCH', token: ownerToken, key: 'pin-arch-1', body: { archived: true },
  });
  assert.equal(patch1.status, 409);
  assert.equal(patch1.body.error.code, 'session_pinned');

  const patch2 = await bridge.request('/v1/sessions/ses_f394a8c7bede8646', {
    method: 'PATCH', token: ownerToken, key: 'pin-arch-2', body: { archived: true, favorite: false },
  });
  assert.equal(patch2.status, 409);
  assert.equal(patch2.body.error.code, 'session_pinned');

  // Closing a linked follow-up via report-done AND confirm MUST NOT archive the pinned session.
  const fup = await bridge.request('/v1/monet/all-staff/followups', {
    method: 'POST', token,
    body: { title: 'MHNow復元', instruction: '確認', status: 'in_progress', linkedSessionId: 'ses_f394a8c7bede8646' },
  });
  assert.equal(fup.status, 201);
  const fupId = fup.body.data.item.id;

  const doneRes = await bridge.request(`/v1/monet/all-staff/followups/${fupId}/report-done`, {
    method: 'POST', token, body: { completionSummary: '完了', quiet: true },
  });
  assert.equal(doneRes.status, 200);

  const confirmRes = await bridge.request(`/v1/monet/all-staff/followups/${fupId}/confirm`, {
    method: 'POST', token: ownerToken, body: {},
  });
  assert.equal(confirmRes.status, 200);

  const after = await bridge.request('/v1/sessions/ses_f394a8c7bede8646', { token: ownerToken });
  assert.equal(after.status, 200);
  assert.equal(after.body.data.archivedAt, null);
  assert.equal(after.body.data.favorite, true);
  assert.deepEqual(archivedViaDaemon, []);
});

test('owner-confirmed unpinForArchive archives pinned sessions while automated callers stay blocked', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-pin-owner-archive-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const store = createSessionStore({ file: join(dir, 'sessions.json') });

  const daemonAgents = [
    { id: 'ag-home', title: '純正メモ｜LAA実装照合', workspaceId: 'lws_shared_home', status: 'idle', archivedAt: null, labels: { [PIN_LABEL]: 'true' } },
    { id: 'ag-ded', title: 'Pinned Dedicated', workspaceId: 'lws_ded0000000000001', status: 'idle', archivedAt: null, labels: { [PIN_LABEL]: 'true' } },
    { id: 'ag-running', title: 'Pinned Running', workspaceId: 'lws_run0000000000001', status: 'running', archivedAt: null, labels: { [PIN_LABEL]: 'true' } },
    { id: 'ag-shared-a', title: 'Pinned Shared A', workspaceId: 'lws_shr0000000000001', status: 'idle', archivedAt: null, labels: { [PIN_LABEL]: 'true' } },
    { id: 'ag-shared-b', title: 'Pinned Shared B', workspaceId: 'lws_shr0000000000001', status: 'idle', archivedAt: null, labels: { [PIN_LABEL]: 'true' } },
  ];
  const daemonWorkspaces = [
    { id: 'lws_shared_home', workspaceKind: 'local', pinnedAt: null, archivedAt: null },
    { id: 'lws_ded0000000000001', workspaceKind: 'local', pinnedAt: '2026-12-10T00:00:00.000Z', archivedAt: null },
    { id: 'lws_run0000000000001', workspaceKind: 'local', pinnedAt: '2026-12-10T00:00:00.000Z', archivedAt: null },
    { id: 'lws_shr0000000000001', workspaceKind: 'local', pinnedAt: '2026-12-10T00:00:00.000Z', archivedAt: null },
  ];
  const unpinnedWorkspaces = [];
  const archivedWorkspaces = [];
  const archivedAgents = [];
  const labelUpdates = [];

  const fakeClient = {
    close: async () => {},
    fetchAgent: async ({ agentId }) => ({ agent: daemonAgents.find((row) => row.id === agentId) }),
    fetchAgents: async () => ({ entries: daemonAgents.map((agent) => ({ agent })), pageInfo: { nextCursor: null } }),
    fetchWorkspaces: async () => ({ entries: daemonWorkspaces.filter((w) => !w.archived) }),
    updateAgent: async (id, patch) => {
      labelUpdates.push({ id, patch });
      const a = daemonAgents.find((row) => row.id === id);
      if (a && patch?.labels) {
        a.labels = { ...(a.labels ?? {}) };
        for (const [k, v] of Object.entries(patch.labels)) {
          if (v === null) delete a.labels[k];
          else a.labels[k] = String(v);
        }
      }
      return { agent: a };
    },
    setWorkspacePinned: async (wsId, pinned) => {
      if (!pinned) unpinnedWorkspaces.push(wsId);
      const w = daemonWorkspaces.find((row) => row.id === wsId);
      if (w) w.pinnedAt = pinned ? new Date().toISOString() : null;
      return { pinnedAt: w?.pinnedAt ?? null };
    },
    archiveAgent: async (id) => {
      archivedAgents.push(id);
      const a = daemonAgents.find((row) => row.id === id);
      if (a) a.archivedAt = new Date().toISOString();
    },
    archiveWorkspace: async (wsId) => {
      archivedWorkspaces.push(wsId);
      const w = daemonWorkspaces.find((row) => row.id === wsId);
      if (w) w.archived = true;
      return { error: null };
    },
  };

  const daemon = daemonAdapter({ connect: async () => fakeClient });
  const service = createSessionService({
    sessionStore: store,
    outbox: { enqueue: () => {}, ack: () => {} },
    workspaces: [{ id: 'home', name: 'Home', cwd: '/Users/laa' }],
    daemon,
    run: async () => {},
  });

  const iso = new Date().toISOString();
  const seed = (id, workspaceId, agentId, name) => store.create({
    record: {
      id, requestId: `req-${id}`, projectId: null, workspaceId, cwd: '/Users/laa',
      name, profile: 'neon-high', phase: 'idle', daemonStatus: 'idle',
      favorite: true, labels: { [PIN_LABEL]: 'true' },
      archivedAt: null, daemonArchivedAt: null, daemonDeletedAt: null,
      delegate: { sessionId: agentId }, createdBy: null, createdAt: iso, updatedAt: iso,
    },
  });

  const homeId = 'ses_pin_home_owner_1';
  const dedId = 'ses_pin_ded_owner_1';
  const runId = 'ses_pin_run_owner_1';
  const sharedA = 'ses_pin_shared_a_1';
  const sharedB = 'ses_pin_shared_b_1';
  seed(homeId, 'home', 'ag-home', '純正メモ｜LAA実装照合');
  seed(dedId, 'lws_ded0000000000001', 'ag-ded', 'Pinned Dedicated');
  seed(runId, 'lws_run0000000000001', 'ag-running', 'Pinned Running');
  seed(sharedA, 'lws_shr0000000000001', 'ag-shared-a', 'Pinned Shared A');
  seed(sharedB, 'lws_shr0000000000001', 'ag-shared-b', 'Pinned Shared B');

  // 1. Automated caller (owner: false) is STILL 100% blocked even with unpinForArchive: true.
  await assert.rejects(
    () => service.updateSession({ id: homeId, body: { archived: true, unpinForArchive: true }, owner: false }),
    (err) => err instanceof BridgeError && err.status === 409 && err.code === 'session_pinned',
  );
  assert.equal(store.get(homeId).favorite, true);
  assert.equal(store.get(homeId).archivedAt, null);

  // 2. unpinForArchive without archived: true is rejected with 400 payload_invalid.
  await assert.rejects(
    () => service.updateSession({ id: homeId, body: { unpinForArchive: true, favorite: false }, owner: true }),
    (err) => err instanceof BridgeError && err.status === 400 && err.code === 'payload_invalid',
  );

  // 3. Running pinned session fails with 409 session_running BEFORE unpinning anything!
  await assert.rejects(
    () => service.updateSession({ id: runId, body: { archived: true, unpinForArchive: true }, owner: true }),
    (err) => err instanceof BridgeError && err.status === 409 && err.code === 'session_running',
  );
  assert.equal(store.get(runId).favorite, true);
  assert.equal(store.get(runId).archivedAt, null);
  assert.equal(daemonAgents.find((a) => a.id === 'ag-running').labels[PIN_LABEL], 'true');
  assert.ok(daemonWorkspaces.find((w) => w.id === 'lws_run0000000000001').pinnedAt != null);

  // 4. Shared pinned workspace with another pinned session outside the tree is refused!
  await assert.rejects(
    () => service.updateSession({ id: sharedA, body: { archived: true, unpinForArchive: true }, owner: true }),
    (err) => err instanceof BridgeError && err.status === 409 && err.code === 'session_pinned',
  );
  assert.equal(store.get(sharedA).favorite, true);
  assert.equal(store.get(sharedB).favorite, true);

  // 5. Owner-confirmed unpinForArchive succeeds on home-workspace pinned session (like 純正メモ｜LAA実装照合).
  const homeResult = await service.updateSession({ id: homeId, body: { archived: true, unpinForArchive: true }, owner: true });
  assert.equal(homeResult.session.favorite, false);
  assert.ok(homeResult.session.archivedAt);
  assert.ok(archivedAgents.includes('ag-home'));
  assert.equal(daemonAgents.find((a) => a.id === 'ag-home').labels[PIN_LABEL], undefined);

  // 6. Owner-confirmed unpinForArchive succeeds on dedicated pinned workspace: unpins & archives workspace too.
  const dedResult = await service.updateSession({ id: dedId, body: { archived: true, unpinForArchive: true }, owner: true });
  assert.equal(dedResult.session.favorite, false);
  assert.ok(dedResult.session.archivedAt);
  assert.ok(archivedAgents.includes('ag-ded'));
  assert.ok(unpinnedWorkspaces.includes('lws_ded0000000000001'));
  assert.ok(archivedWorkspaces.includes('lws_ded0000000000001'));
});

test('HTTP PATCH /v1/sessions/:id with owner unpinForArchive: true archives pinned session cleanly', async (t) => {
  const archivedViaDaemon = [];
  const bridge = await startBridge({
    sessions: {
      daemon: {
        list: async () => [],
        workspacePins: async () => [],
        exists: async () => true,
        setAgentPinned: async () => ({}),
        archive: async (ids, opts) => {
          assert.ok(opts?.allowUnpinAgentIds instanceof Set && opts.allowUnpinAgentIds.has('01a25f79-bee8-8074-9cb1-6de8fee2d647'));
          archivedViaDaemon.push(...(Array.isArray(ids) ? ids : [ids]));
        },
      },
    },
  });
  t.after(() => bridge.close());

  const ownerToken = await bridge.token(['sessions:read', 'sessions:write']);
  const seeded = createSessionStore({ file: join(bridge.stateDir, 'sessions.json') });
  const iso = new Date().toISOString();
  seeded.create({
    record: {
      id: 'ses_bfa46fba35b5bdf9', requestId: 'notes-pin-test', projectId: null, workspaceId: 'home', cwd: '/Users/laa',
      name: '純正メモ｜LAA実装照合', profile: 'neon-high', phase: 'idle', daemonStatus: 'idle',
      favorite: true, archivedAt: null, daemonArchivedAt: null, daemonDeletedAt: null,
      delegate: { sessionId: '01a25f79-bee8-8074-9cb1-6de8fee2d647' },
      createdBy: null, createdAt: iso, updatedAt: iso,
    },
  });
  await bridge.restart();

  const patchConfirmed = await bridge.request('/v1/sessions/ses_bfa46fba35b5bdf9', {
    method: 'PATCH', token: ownerToken, key: 'pin-owner-confirm-1',
    body: { archived: true, unpinForArchive: true },
  });
  assert.equal(patchConfirmed.status, 200);
  assert.equal(patchConfirmed.body.data.favorite, false);
  assert.ok(patchConfirmed.body.data.archivedAt);
  assert.deepEqual(archivedViaDaemon, ['01a25f79-bee8-8074-9cb1-6de8fee2d647']);
});
