// Opt-in archived-child history for a parent session:
// - `GET /v1/sessions?parentId=<parent>` keeps hiding archived children.
// - `GET /v1/sessions?parentId=<parent>&includeArchived=true` returns active,
//   Bridge-archived (`archivedAt`) and daemon-archived (`daemonArchivedAt`)
//   children, still excluding daemon-deleted and routine rows.
// - Root lists (`includeArchived=true`, `parentId=root&includeArchived=true`)
//   never gain archived root sessions, and `scope=all` / `archived=only` keep
//   their existing meaning.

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
  assert.equal(warm.body.data.items.length, 10);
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

  // Root lists never gain archived sessions: the unfiltered list keeps only
  // active rows, and parentId=root keeps only active root rows.
  const rootAll = await bridge.request('/v1/sessions?includeArchived=true', { token });
  assert.equal(rootAll.status, 200);
  assert.deepEqual(rootAll.body.data.items.map((item) => item.name).sort(), ['別の親', '子｜作業中', '子｜別の親の子', '親の会話'].sort());
  assert.equal(rootAll.body.data.total, 4);
  assert.equal(rootAll.body.data.archivedTotal, 4);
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

test('listSessions includeArchivedChildren retains archived descendants of active parents without leaking archived roots or orphans', async (t) => {
  const rows = [
    agent('active-parent', 'Gazania｜親', { status: 'running', updatedAt: '2026-12-21T09:00:00Z' }),
    child('kid-active', '子｜実行中', 'active-parent', { status: 'running', updatedAt: '2026-12-21T08:50:00Z' }),
    child('kid-bridge-arch', '子｜ブリッジ保管', 'active-parent', { status: 'closed', updatedAt: '2026-12-21T08:40:00Z' }),
    child('kid-daemon-arch', '子｜デーモン保管', 'active-parent', {
      status: 'closed',
      archivedAt: '2026-12-21T08:35:00Z',
      updatedAt: '2026-12-21T08:35:00Z',
      provider: 'pi-fireworks',
      model: 'accounts/fireworks/routers/deepseek-v4p1-flash-1214-ultrafast',
      thinkingOptionId: 'high',
    }),
    child('grandkid-arch', '孫｜保管済み', 'kid-daemon-arch', {
      status: 'closed',
      archivedAt: '2026-12-21T08:30:00Z',
      updatedAt: '2026-12-21T08:30:00Z',
    }),
    child('kid-deleted-mid', '子｜削除済み中間', 'active-parent', { updatedAt: '2026-12-21T08:25:00Z' }),
    child('grandkid-broken', '孫｜中間削除で孤立', 'kid-deleted-mid', {
      status: 'closed',
      archivedAt: '2026-12-21T08:20:00Z',
      updatedAt: '2026-12-21T08:20:00Z',
    }),
    child('kid-routine-arch', '子｜定期保管', 'active-parent', {
      status: 'closed',
      archivedAt: '2026-12-21T08:15:00Z',
      labels: { 'laa-cron': 'daily-20261221' },
    }),
    agent('arch-root', '保管済みの親', { status: 'closed', archivedAt: '2026-12-21T07:00:00Z' }),
    child('arch-root-kid', '子｜保管済み親の子', 'arch-root', { status: 'closed', archivedAt: '2026-12-21T07:05:00Z' }),
    child('arch-orphan', '子｜親不在の保管', 'missing-parent', { status: 'closed', archivedAt: '2026-12-21T07:10:00Z' }),
    child('cycle-a', '子｜循環A', 'cycle-b', { status: 'closed', archivedAt: '2026-12-21T07:15:00Z' }),
    child('cycle-b', '子｜循環B', 'cycle-a', { status: 'closed', archivedAt: '2026-12-21T07:16:00Z' }),
  ];

  const bridge = await startBridge({
    sessions: { daemon: daemonFor(rows), notify: async () => {}, syncFreshMs: 0 },
  });
  t.after(() => bridge.close());
  const token = await bridge.token();

  // Warm the store, then delete `kid-deleted-mid` from Paseo and archive `kid-bridge-arch` via Bridge.
  const warm = await bridge.request('/v1/sessions?scope=all', { token });
  assert.equal(warm.status, 200);
  rows.splice(rows.findIndex((a) => a.id === 'kid-deleted-mid'), 1);
  rows.splice(rows.findIndex((a) => a.id === 'kid-bridge-arch'), 1);
  const patched = await bridge.request(`/v1/sessions/${daemonSessionID('kid-bridge-arch')}`, {
    method: 'PATCH',
    token,
    key: 'archive-kid-bridge-arch-2',
    body: { archived: true },
  });
  assert.equal(patched.status, 200);

  // Plain GET /v1/sessions remains active-only (backward compatible for Projects tab and older clients).
  const plain = await bridge.request('/v1/sessions', { token });
  assert.equal(plain.status, 200);
  assert.deepEqual(plain.body.data.items.map((item) => item.name).sort(), ['Gazania｜親', '子｜実行中'].sort());
  assert.equal(plain.body.data.total, 2);

  // includeArchivedChildren=true retains active rows + archived descendants of active parents only.
  const retained = await bridge.request('/v1/sessions?includeArchivedChildren=true&limit=100', { token });
  assert.equal(retained.status, 200);
  const names = retained.body.data.items.map((item) => item.name).sort();
  assert.deepEqual(names, ['Gazania｜親', '子｜デーモン保管', '子｜ブリッジ保管', '子｜実行中', '孫｜保管済み'].sort());
  assert.equal(retained.body.data.total, 5);
  assert.equal(retained.body.data.nextCursor, null);
  assert.equal(retained.body.data.archivedTotal, 9);

  // Every archived item in the response has a parent present in the response (zero top-level archived leaks).
  const returnedIds = new Set(retained.body.data.items.map((item) => item.id));
  for (const item of retained.body.data.items) {
    if (item.archivedAt !== null) {
      assert.ok(item.parentId && returnedIds.has(item.parentId), `archived row ${item.name} must have parent in list`);
    }
  }
  const dsKid = retained.body.data.items.find((item) => item.name === '子｜デーモン保管');
  assert.equal(dsKid.phase, 'closed');
  assert.equal(dsKid.observed.model, 'accounts/fireworks/routers/deepseek-v4p1-flash-1214-ultrafast');
  assert.equal(dsKid.observed.effort, 'high');

  // Conditional ETag returns 304 on unchanged single-page includeArchivedChildren list.
  const etag = retained.headers.get('etag');
  assert.ok(etag);
  const cached = await bridge.request('/v1/sessions?includeArchivedChildren=true&limit=100', {
    token,
    headers: { 'if-none-match': etag },
  });
  assert.equal(cached.status, 304);

  // parentId=root and archived=only never leak unintended rows even with includeArchivedChildren=true.
  const rootOnly = await bridge.request('/v1/sessions?parentId=root&includeArchivedChildren=true', { token });
  assert.equal(rootOnly.status, 200);
  assert.deepEqual(rootOnly.body.data.items.map((item) => item.name), ['Gazania｜親']);

  // The flat recent preview needs the latest archived roots, not the latest
  // rows with children discarded after pagination.
  const preview = await bridge.request('/v1/sessions?archived=only&parentId=root&limit=1', { token });
  assert.equal(preview.status, 200);
  assert.deepEqual(preview.body.data.items.map((item) => item.name), ['保管済みの親']);
  assert.equal(preview.body.data.total, 1);
  assert.equal(preview.body.data.nextCursor, null);

  const archivedOnly = await bridge.request('/v1/sessions?archived=only&includeArchivedChildren=true', { token });
  assert.equal(archivedOnly.status, 200);
  assert.equal(archivedOnly.body.data.items.every((item) => item.archivedAt !== null), true);
  assert.equal(archivedOnly.body.data.items.some((item) => item.name === 'Gazania｜親'), false);
});
