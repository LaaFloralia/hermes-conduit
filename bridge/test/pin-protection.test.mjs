import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import test from 'node:test';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { startBridge } from './helpers.mjs';
import { daemonAdapter, daemonSessionID } from '../src/sessions/daemon.mjs';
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
