// Superseded `usage_limit` error ancestors stay out of the default Work list
// while remaining readable through scope=all. A standalone meter-hit error
// stays visible, and the extra supersession metadata must not cause a
// sessions.json rewrite on an unchanged second directory sync.

import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, statSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { daemonAdapter, daemonSessionID } from '../src/sessions/daemon.mjs';
import { createSessionService } from '../src/sessions/service.mjs';
import { createSessionStore } from '../src/sessions/store.mjs';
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

const usageLimitError = (id, title, extra = {}) => agent(id, title, {
  status: 'error',
  lastError: { code: 'usage_limit' },
  ...extra,
});

function daemonFor(rows) {
  const client = {
    close: async () => {},
    fetchAgent: async ({ agentId }) => ({ agent: rows.find((row) => row.id === agentId) }),
    fetchAgents: async () => ({ entries: rows.map((row) => ({ agent: row })), pageInfo: { nextCursor: null } }),
    fetchWorkspaces: async () => ({ entries: [{ id: 'wks_a', title: null }], pageInfo: { nextCursor: null } }),
  };
  return daemonAdapter({ connect: async () => client });
}

function supersessionRows() {
  return [
    // Reverse pointer on the successor: its label names the old delegate ID.
    usageLimitError('old-reverse', '置換済みエラー（逆参照）'),
    agent('new-reverse', '後継（実行中）', {
      status: 'running',
      labels: { 'laa.usage-limit-successor-of': 'old-reverse' },
    }),
    // Forward pointer on the error row: a Bridge session ID of the successor.
    usageLimitError('old-forward', '置換済みエラー（順参照）', {
      supersededBy: daemonSessionID('new-forward'),
    }),
    agent('new-forward', '後継（完了）', { status: 'closed' }),
    // Child of a superseded error ghost must not leak into the default list.
    agent('ghost-child', '子｜置換済みの子', {
      labels: { 'paseo.parent-agent-id': 'old-reverse' },
    }),
    // Dangling forward pointer to a missing record must NOT hide the error.
    usageLimitError('dangling-forward', 'リンク切れエラー', {
      supersededBy: daemonSessionID('missing-successor'),
    }),
    // No successor: this meter-hit error remains visible.
    usageLimitError('standalone', '後継なしエラー'),
  ];
}

test('superseded usage_limit errors leave the default list but stay in scope=all', async (t) => {
  const rows = supersessionRows();
  const bridge = await startBridge({
    sessions: { daemon: daemonFor(rows), notify: async () => {}, syncFreshMs: 0 },
  });
  t.after(() => bridge.close());
  const token = await bridge.token();

  const list = await bridge.request('/v1/sessions', { token });
  assert.equal(list.status, 200);
  assert.deepEqual(
    list.body.data.items.map((item) => item.name).sort(),
    ['リンク切れエラー', '後継（実行中）', '後継（完了）', '後継なしエラー'].sort(),
  );

  const all = await bridge.request('/v1/sessions?scope=all', { token });
  assert.equal(all.status, 200);
  assert.equal(all.body.data.items.length, rows.length);
  const byName = new Map(all.body.data.items.map((item) => [item.name, item]));
  assert.equal(byName.get('置換済みエラー（逆参照）').supersededBy, daemonSessionID('new-reverse'));
  assert.equal(byName.get('置換済みエラー（順参照）').supersededBy, daemonSessionID('new-forward'));
  assert.equal(byName.get('リンク切れエラー').supersededBy, undefined);
  assert.equal(byName.get('後継なしエラー').supersededBy, undefined);
});

test('two consecutive syncDaemon passes with supersession metadata do not rewrite sessions.json', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-superseded-sync-'));
  const prevMode = process.env.LAA_BRIDGE_DB_MODE;
  process.env.LAA_BRIDGE_DB_MODE = 'off';
  t.after(() => {
    if (prevMode === undefined) delete process.env.LAA_BRIDGE_DB_MODE; else process.env.LAA_BRIDGE_DB_MODE = prevMode;
    rmSync(dir, { recursive: true, force: true });
  });
  const file = join(dir, 'sessions.json');
  let clock = Date.parse('2026-12-08T00:00:00.000Z');
  const now = () => clock;
  const sessionStore = createSessionStore({ file, now });
  const rows = supersessionRows();
  const daemon = {
    list: async () => rows,
    workspacePins: async () => [],
    capabilities: () => ({ effortUpdate: false, modelUpdate: false }),
    tidyWorkspaces: async () => ({ archived: [], skipped: 0 }),
  };
  const service = createSessionService({ sessionStore, daemon, now, syncFreshMs: 0 });

  await service.syncDaemon({ force: true, syncDecisions: false });
  const heads = new Map(sessionStore.all().map((row) => [row.id, sessionStore.headSeq(row.id)]));
  const versions = new Map(sessionStore.all().map((row) => [row.id, row.version]));
  const mtime = statSync(file).mtimeMs;
  await new Promise((resolve) => setTimeout(resolve, 20));

  clock += 5_000;
  await service.syncDaemon({ force: true, syncDecisions: false });

  for (const row of sessionStore.all()) {
    assert.equal(sessionStore.headSeq(row.id), heads.get(row.id), `${row.id}: no new events`);
    assert.equal(row.version, versions.get(row.id), `${row.id}: version unchanged`);
  }
  assert.equal(statSync(file).mtimeMs, mtime, 'sessions.json is not rewritten on an unchanged second sync');
  const stored = sessionStore.all();
  const oldReverse = stored.find((row) => row.delegate?.sessionId === 'old-reverse');
  assert.equal(oldReverse.lastErrorCode, 'usage_limit');
  assert.equal(stored.find((row) => row.delegate?.sessionId === 'new-reverse').successorOf, 'old-reverse');
  const visible = service.visibleRecords();
  assert.equal(
    visible.some((row) => row.delegate?.sessionId === 'old-reverse'),
    false,
    'visibleRecords also hides the superseded error',
  );
  assert.equal(
    visible.some((row) => row.delegate?.sessionId === 'ghost-child'),
    false,
    'visibleRecords also hides children of superseded error roots',
  );
  assert.equal(
    visible.some((row) => row.delegate?.sessionId === 'dangling-forward'),
    true,
    'visibleRecords keeps error rows whose forward supersededBy target does not exist',
  );

  let allCalls = 0;
  const origAll = sessionStore.all.bind(sessionStore);
  sessionStore.all = (...args) => {
    allCalls += 1;
    return origAll(...args);
  };
  const rendered = service.views(stored);
  assert.equal(rendered.length, stored.length);
  assert.equal(allCalls, 1, 'views() builds the successor lookup in one store pass');
});
