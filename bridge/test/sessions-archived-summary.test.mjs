// Archived session summary counts and bounded recent-10 reads:
// - `GET /v1/sessions` returns `total` (active) and `archivedTotal` (all past archived
//   sessions in scope, excluding routine/deleted rows, uncapped by page limit).
// - `GET /v1/sessions?archived=only&limit=10` returns at most 10 newest-archived rows,
//   along with the full `total` / `archivedTotal` count and nextCursor.

import assert from 'node:assert/strict';
import test from 'node:test';
import { daemonAdapter } from '../src/sessions/daemon.mjs';
import { startBridge } from './helpers.mjs';

const agent = (id, title, extra = {}) => ({
  id,
  title,
  workspaceId: 'wks_a',
  provider: 'dsh',
  status: 'idle',
  createdAt: '2026-12-01T00:00:00Z',
  updatedAt: '2026-12-01T00:00:00Z',
  labels: {},
  ...extra,
});

function daemonFor(rows) {
  const client = {
    close: async () => {},
    fetchAgent: async ({ agentId }) => ({ agent: rows.find((a) => a.id === agentId) }),
    fetchAgents: async () => ({ entries: rows.map((a) => ({ agent: a })), pageInfo: { nextCursor: null } }),
    fetchWorkspaces: async () => ({ entries: [{ id: 'wks_a', title: null }], pageInfo: { nextCursor: null } }),
  };
  return daemonAdapter({ connect: async () => client });
}

test('GET /v1/sessions exposes uncapped archivedTotal and supports lightweight archived=only&limit=10', async (t) => {
  const rows = [
    agent('active-1', 'Active 1', { updatedAt: '2026-12-13T09:00:00Z' }),
    agent('active-2', 'Active 2', { updatedAt: '2026-12-13T08:00:00Z' }),
    // Routine archived row must be excluded from archivedTotal.
    agent('routine-arch', 'Scheduled Job', {
      labels: { 'laa-cron': 'daily-20261213' },
      status: 'closed',
      archivedAt: '2026-12-13T09:50:00Z',
      updatedAt: '2026-12-13T09:50:00Z',
    }),
  ];
  for (let i = 1; i <= 15; i += 1) {
    const day = String(i).padStart(2, '0');
    rows.push(agent(`arch-${day}`, `Archived ${day}`, {
      status: 'closed',
      // Make arch-01 have an old updatedAt but the newest archivedAt to verify archivedAt sorting.
      updatedAt: i === 1 ? '2026-11-01T00:00:00Z' : `2026-12-${day}T01:00:00Z`,
      archivedAt: i === 1 ? '2026-12-20T12:00:00Z' : `2026-12-${day}T02:00:00Z`,
    }));
  }

  const bridge = await startBridge({
    sessions: { daemon: daemonFor(rows), notify: async () => {}, syncFreshMs: 0 },
  });
  t.after(() => bridge.close());
  const token = await bridge.token();

  // Active list includes total active count and full archivedTotal even with limit=1.
  const active = await bridge.request('/v1/sessions?limit=1', { token });
  assert.equal(active.status, 200);
  assert.equal(active.body.data.items.length, 1);
  assert.equal(active.body.data.total, 2);
  assert.equal(active.body.data.archivedTotal, 15);
  assert.ok(active.body.data.nextCursor);

  // Conditional GET returns 304 when unchanged.
  const etag = active.headers.get('etag');
  assert.ok(etag);
  const notModified = await bridge.request('/v1/sessions?limit=1', {
    token,
    headers: { 'if-none-match': etag },
  });
  assert.equal(notModified.status, 304);

  // Lightweight recent-10 archived fetch returns 10 items, newest archivedAt first, plus full total=15.
  const recentArchived = await bridge.request('/v1/sessions?archived=only&limit=10', { token });
  assert.equal(recentArchived.status, 200);
  assert.equal(recentArchived.body.data.items.length, 10);
  assert.equal(recentArchived.body.data.total, 15);
  assert.equal(recentArchived.body.data.archivedTotal, 15);
  assert.ok(recentArchived.body.data.nextCursor);
  assert.equal(recentArchived.body.data.items[0].name, 'Archived 01');
  assert.equal(recentArchived.body.data.items[1].name, 'Archived 15');
  assert.equal(recentArchived.body.data.items[9].name, 'Archived 07');

  // When a new session becomes archived, ETag invalidates and archivedTotal increments to 16.
  rows.push(agent('arch-16', 'Archived 16', {
    status: 'closed',
    updatedAt: '2026-12-21T00:00:00Z',
    archivedAt: '2026-12-21T01:00:00Z',
  }));
  const refreshed = await bridge.request('/v1/sessions?limit=1', {
    token,
    headers: { 'if-none-match': etag },
  });
  assert.equal(refreshed.status, 200);
  assert.equal(refreshed.body.data.archivedTotal, 16);
});

test('Claude Max sessions use Pi in list, detail and archive without changing provider history', async (t) => {
  const rows = [
    agent('running-max', 'Running Max', { provider: 'claude', harness: 'claude', status: 'running' }),
    agent('idle-max', 'Idle Max', { provider: 'claude' }),
    agent('other', 'Other', { provider: 'antigravity', harness: 'antigravity', model: 'claude-opus-5-5' }),
    agent('past', 'Past Max', { provider: 'claude', status: 'closed', archivedAt: '2026-12-20T00:00:00Z' }),
  ];
  const bridge = await startBridge({ sessions: { daemon: daemonFor(rows), notify: async () => {}, syncFreshMs: 0 } });
  t.after(() => bridge.close());
  const token = await bridge.token();
  const list = async path => (await bridge.request(path, { token })).body.data.items;
  const active = await list('/v1/sessions');
  assert.equal(active.find(s => s.name === 'Other').harness, 'antigravity');
  const past = await list('/v1/sessions?archived=only');
  const max = [...active, ...past].filter(s => s.name.endsWith(' Max'));
  assert.equal(max.length, 3);
  for (const s of max) {
    assert.equal(s.harness, 'pi');
    assert.equal(s.requested.provider, 'claude');
    assert.equal(s.observed.provider, 'claude');
    const detail = await bridge.request('/v1/sessions/' + s.id, { token });
    assert.equal(detail.body.data.harness, 'pi');
  }
});
