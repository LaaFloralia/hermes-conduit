// Opt-in archived-child history for a parent session:
// - `GET /v1/sessions?parentId=<parent>` keeps hiding archived children.
// - `GET /v1/sessions?parentId=<parent>&includeArchived=true` returns active,
//   Bridge-archived (`archivedAt`) and daemon-archived (`daemonArchivedAt`)
//   children, still excluding daemon-deleted and routine rows.
// - Unfiltered active lists (`GET /v1/sessions`) keep non-deleted, non-routine
//   archived children whose root ancestor is still unarchived so the Sessions
//   list shows a parent's completed subagents, while archived root sessions and
//   their children never leak in, and `parentId=root` keeps active roots only.

import assert from 'node:assert/strict';
import test from 'node:test';
import { daemonAdapter, daemonSessionID } from '../src/sessions/daemon.mjs';
import { startBridge } from './helpers.mjs';

const agent = (id, title, extra = {}) => ({
  id,
  title,
  workspaceId: 'wks_a',
  provider: 'dsh',
  status: 'idle',
  createdAt: '2026-11-01T00:00:00Z',
  updatedAt: '2026-12-01T00:00:00Z',
  labels: {},
  ...extra,
});

const child = (id, title, parent, extra = {}) => agent(id, title, {
  ...extra,
  labels: { 'paseo.parent-agent-id': parent, ...(extra.labels ?? {}) },
});

function daemonFor(rows) {
  const client = {
    close: async () => {},
    fetchAgent: async ({ agentId }) => ({ agent: rows.find((a) => a.id === agentId) }),
    fetchAgents: async () => ({ entries: rows.map((a) => ({ agent: a })), pageInfo: { nextCursor: null } }),
    fetchWorkspaces: async () => ({ entries: [{ id: 'wks_a', title: null }], pageInfo: { nextCursor: null } }),
    archiveAgent: async (id) => { rows.find((a) => a.id === id).archivedAt = '2026-12-10T00:00:00Z'; },
  };
  return daemonAdapter({ connect: async () => client });
}

test('parentId children history is opt-in and excludes deleted/routine/other-parent rows', async (t) => {
  const rows = [
    agent('parent', '親の会話'),
    agent('other-parent', '別の親'),
    agent('root-arch', '過去の会話', { status: 'closed', archivedAt: '2026-12-01T00:00:00Z' }),
    child('kid-active', '子｜作業中', 'parent'),
    child('kid-bridge-arch', '子｜ブリッジ保管', 'parent'),
    child('kid-daemon-arch', '子｜デーモン保管', 'parent', { status: 'closed', archivedAt: '2026-12-05T00:00:00Z' }),
    child('kid-gone', '子｜消えた子', 'parent'),
    child('kid-routine', '子｜定期', 'parent', { labels: { 'laa-cron': 'daily-20261213' } }),
    child('other-kid-active', '子｜別の親の子', 'other-parent'),
    child('other-kid-arch', '子｜別の親の保管', 'other-parent', { status: 'closed', archivedAt: '2026-12-06T00:00:00Z' }),
    child('root-arch-kid', '子｜過去の子', 'root-arch', { status: 'closed', archivedAt: '2026-12-02T00:00:00Z' }),
  ];

  const bridge = await startBridge({
    sessions: { daemon: daemonFor(rows), notify: async () => {}, syncFreshMs: 0 },
  });
  t.after(() => bridge.close());
  const token = await bridge.token();

  // Warm the store with every row, then drop two agents from the daemon
  // directory: one is archived through the Bridge (archivedAt only), the other
  // is gone from Paseo (daemonDeletedAt).
  const warm = await bridge.request('/v1/sessions?scope=all', { token });
  assert.equal(warm.status, 200);
  assert.equal(warm.body.data.items.length, 11);
  rows.splice(rows.findIndex((a) => a.id === 'kid-gone'), 1);
  rows.splice(rows.findIndex((a) => a.id === 'kid-bridge-arch'), 1);

  const archived = await bridge.request(`/v1/sessions/${daemonSessionID('kid-bridge-arch')}`, {
    method: 'PATCH',
    token,
    key: 'archive-kid-bridge-arch',
    body: { archived: true },
  });
  assert.equal(archived.status, 200);
  assert.equal(typeof archived.body.data.archivedAt, 'string');

  // Default parent list: active children only.
  const plain = await bridge.request('/v1/sessions?parentId=' + daemonSessionID('parent'), { token });
  assert.equal(plain.status, 200);
  assert.deepEqual(plain.body.data.items.map((item) => item.name), ['子｜作業中']);
  assert.equal(plain.body.data.total, 1);
  assert.equal(plain.body.data.archivedTotal, 2);

  // Opt-in history: active + Bridge-archived + daemon-archived children.
  const history = await bridge.request(`/v1/sessions?parentId=${daemonSessionID('parent')}&includeArchived=true`, { token });
  assert.equal(history.status, 200);
  const names = history.body.data.items.map((item) => item.name).sort();
  assert.deepEqual(names, ['子｜デーモン保管', '子｜ブリッジ保管', '子｜作業中'].sort());
  assert.equal(history.body.data.total, 3);
  assert.equal(history.body.data.archivedTotal, 2);
  const byName = new Map(history.body.data.items.map((item) => [item.name, item]));
  assert.equal(typeof byName.get('子｜ブリッジ保管').archivedAt, 'string');
  assert.equal(typeof byName.get('子｜デーモン保管').archivedAt, 'string');
  assert.equal(byName.get('子｜作業中').archivedAt, null);
  // Deleted, routine and other-parent children stay out.
  assert.equal(history.body.data.items.some((item) => item.name === '子｜消えた子'), false);
  assert.equal(history.body.data.items.some((item) => item.name === '子｜定期'), false);
  assert.equal(history.body.data.items.some((item) => item.name === '子｜別の親の子'), false);
  assert.equal(history.body.data.items.some((item) => item.name === '子｜別の親の保管'), false);

  // Unfiltered Sessions list keeps completed/archived subagents of active root
  // sessions so parent rows show their subagent counts and expand, while
  // archived roots (`過去の会話`) and their children (`子｜過去の子`) stay out.
  const activeList = await bridge.request('/v1/sessions', { token });
  assert.equal(activeList.status, 200);
  assert.deepEqual(
    activeList.body.data.items.map((item) => item.name).sort(),
    ['別の親', '子｜デーモン保管', '子｜ブリッジ保管', '子｜作業中', '子｜別の親の保管', '子｜別の親の子', '親の会話'].sort(),
  );
  const rootAll = await bridge.request('/v1/sessions?includeArchived=true', { token });
  assert.equal(rootAll.status, 200);
  assert.deepEqual(
    rootAll.body.data.items.map((item) => item.name).sort(),
    ['別の親', '子｜デーモン保管', '子｜ブリッジ保管', '子｜作業中', '子｜別の親の保管', '子｜別の親の子', '親の会話'].sort(),
  );
  assert.equal(rootAll.body.data.total, 7);
  assert.equal(rootAll.body.data.archivedTotal, 5);
  const rootExplicit = await bridge.request('/v1/sessions?parentId=root&includeArchived=true', { token });
  assert.equal(rootExplicit.status, 200);
  assert.deepEqual(rootExplicit.body.data.items.map((item) => item.name).sort(), ['別の親', '親の会話'].sort());
  assert.equal(rootExplicit.body.data.total, 2);
  assert.equal(rootExplicit.body.data.archivedTotal, 1);

  // scope=all still returns every child of the parent, including archived,
  // deleted and routine rows.
  const all = await bridge.request(`/v1/sessions?parentId=${daemonSessionID('parent')}&scope=all`, { token });
  assert.equal(all.status, 200);
  assert.equal(all.body.data.total, 5);
  assert.equal(all.body.data.archivedTotal, undefined);

  // archived=only keeps its meaning even with includeArchived=true.
  const archivedOnly = await bridge.request(`/v1/sessions?parentId=${daemonSessionID('parent')}&archived=only&includeArchived=true`, { token });
  assert.equal(archivedOnly.status, 200);
  assert.deepEqual(archivedOnly.body.data.items.map((item) => item.name).sort(), ['子｜ブリッジ保管', '子｜デーモン保管'].sort());
  assert.equal(archivedOnly.body.data.total, 2);
  assert.equal(archivedOnly.body.data.archivedTotal, 2);
});
