import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createStore } from '../src/store.mjs';
import { createSessionStore } from '../src/sessions/store.mjs';
import { createSessionService } from '../src/sessions/service.mjs';
import { createGoogleCalendar } from '../src/calendar/google.mjs';
import { openBridgeDb } from '../src/store/bridge-db.mjs';

test('syncDaemon does not rewrite sessions.json or emit state_events for stopped/closed sessions', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'bridge-speed-sessions-'));
  const prevMode = process.env.LAA_BRIDGE_DB_MODE;
  const prevDelay = process.env.LAA_BRIDGE_DB_MIRROR_DELAY_MS;
  process.env.LAA_BRIDGE_DB_MODE = 'dual';
  process.env.LAA_BRIDGE_DB_MIRROR_DELAY_MS = '0';
  try {
    let clock = Date.parse('2026-12-07T10:00:00.000Z');
    const file = join(dir, 'sessions.json');
    const sessionStore = createSessionStore({ file, now: () => clock });
    const daemon = {
      list: async () => [
        {
          id: 'agent-stopped-1',
          provider: 'antigravity',
          model: 'gemini-4-neon',
          status: 'closed',
          cwd: '/Users/laa',
          workspaceId: 'ws-1',
          title: 'Stopped Session',
          createdAt: '2026-12-07T08:00:00.000Z',
          updatedAt: '2026-12-07T08:30:00.000Z',
          archivedAt: null,
        },
        {
          id: 'agent-archived-2',
          provider: 'claude',
          model: 'claude-opus-5-5',
          status: 'closed',
          cwd: '/Users/laa',
          workspaceId: 'ws-1',
          title: 'Archived Session',
          createdAt: '2026-12-07T08:00:00.000Z',
          updatedAt: '2026-12-07T08:30:00.000Z',
          archivedAt: '2026-12-07T09:00:00.000Z',
        },
      ],
      workspacePins: async () => [],
      capabilities: () => ({ effortUpdate: false, modelUpdate: false }),
      tidyWorkspaces: async () => ({ archived: [], skipped: 0 }),
    };
    const svc = createSessionService({
      sessionStore,
      daemon,
      now: () => clock,
      syncFreshMs: 0,
    });

    await svc.syncDaemon({ force: true, syncDecisions: false });
    // Simulate stopRequestedAt keeping phase='stopped' while daemon reports 'closed'.
    const first = sessionStore.all().find((s) => s.delegate?.sessionId === 'agent-stopped-1');
    assert.ok(first);
    sessionStore.update(first.id, (rec) => {
      rec.phase = 'stopped';
      rec.stopRequestedAt = '2026-12-07T09:00:00.000Z';
      return [];
    });

    // Run one sync so updatedAt/favorite settle to their synced representation.
    await svc.syncDaemon({ force: true, syncDecisions: false });
    const db = openBridgeDb(join(dir, 'bridge.db'));
    const eventsBefore = db.prepare(`SELECT count(*) AS n FROM state_events WHERE area = 'sessions'`).get().n;
    const mtimeBefore = statSync(file).mtimeMs;

    // Advance 5s, 10s, 5m, 1h: closed/stopped/archived sessions must never trigger rewrites or events.
    for (const delta of [5_000, 10_000, 300_000, 3_600_000]) {
      clock += delta;
      await svc.syncDaemon({ force: true, syncDecisions: false });
    }

    const eventsAfter = db.prepare(`SELECT count(*) AS n FROM state_events WHERE area = 'sessions'`).get().n;
    const mtimeAfter = statSync(file).mtimeMs;
    assert.equal(eventsAfter, eventsBefore, 'closed/stopped sessions must not emit new state_events');
    assert.equal(mtimeAfter, mtimeBefore, 'sessions.json must not be rewritten when closed/stopped sessions are unchanged');
    db.close();
  } finally {
    if (prevMode === undefined) delete process.env.LAA_BRIDGE_DB_MODE; else process.env.LAA_BRIDGE_DB_MODE = prevMode;
    if (prevDelay === undefined) delete process.env.LAA_BRIDGE_DB_MIRROR_DELAY_MS; else process.env.LAA_BRIDGE_DB_MIRROR_DELAY_MS = prevDelay;
    rmSync(dir, { recursive: true, force: true });
  }
});

test('createStore.readView caches unchanged state.json and reloads immediately after external edits', () => {
  const dir = mkdtempSync(join(tmpdir(), 'bridge-speed-store-'));
  try {
    const store = createStore({ dir, idempotencyRetentionMs: 60_000 });
    store.mutate((s) => {
      s.devices.dev_1 = { id: 'dev_1', tokenHash: 'aaa', revokedAt: null, scopes: ['sessions:read'] };
    });
    const v1 = store.readView();
    const v2 = store.readView();
    assert.equal(v1, v2, 'unchanged state.json returns cached view');
    // Simulate out-of-process CLI revocation by writing a new file with different content/size.
    const updated = { ...store.read(), devices: { dev_1: { id: 'dev_1', tokenHash: 'aaa', revokedAt: '2026-12-07T10:00:00Z', scopes: ['sessions:read'] } } };
    writeFileSync(store.file, `${JSON.stringify(updated, null, 2)}\n`);
    const v3 = store.readView();
    assert.notEqual(v3, v1, 'external state.json change invalidates cache immediately');
    assert.equal(v3.devices.dev_1.revokedAt, '2026-12-07T10:00:00Z');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('createGoogleCalendar caches calendars and events, coalesces concurrent reads, and invalidates on writes', async () => {
  let clock = 1_000_000;
  let calListCalls = 0;
  let eventListCalls = 0;
  const env = {
    LAA_GOOGLE_CALENDAR_CLIENT_ID: 'c',
    LAA_GOOGLE_CALENDAR_CLIENT_SECRET: 's',
    LAA_GOOGLE_CALENDAR_REFRESH_TOKEN: 'r',
  };
  const resp = (body) => new Response(JSON.stringify(body), { status: 200 });
  const service = createGoogleCalendar({
    env,
    now: () => clock,
    calendarsCacheMs: 60_000,
    eventsCacheMs: 15_000,
    fetchImpl: async (url, opts) => {
      const s = String(url);
      if (s.startsWith('https://oauth2.googleapis.com/token')) return resp({ access_token: 'tok', expires_in: 3600 });
      if (s.includes('/calendarList')) {
        calListCalls += 1;
        return resp({ items: [{ id: 'primary', summary: 'Main', accessRole: 'owner' }] });
      }
      if (opts?.method === 'DELETE') return new Response(null, { status: 204 });
      if (opts?.method === 'POST') return resp({ id: 'ev1', summary: 'New', start: { dateTime: '2026-12-07T10:00:00Z' }, end: { dateTime: '2026-12-07T11:00:00Z' } });
      eventListCalls += 1;
      return resp({ items: [{ id: 'ev1', summary: 'Old', start: { dateTime: '2026-12-07T10:00:00Z' }, end: { dateTime: '2026-12-07T11:00:00Z' } }] });
    },
  });
  const [c1, c2] = await Promise.all([service.calendars(), service.calendars()]);
  assert.equal(calListCalls, 1, 'concurrent calendars() share one upstream call');
  assert.equal(c1.items.length, 1);
  assert.equal(c2.items.length, 1);
  await service.calendars();
  assert.equal(calListCalls, 1, 'warm TTL hit avoids upstream call');

  const q = { start: '2026-12-07T00:00:00Z', end: '2026-12-14T00:00:00Z' };
  await Promise.all([service.list(q), service.list(q)]);
  assert.equal(eventListCalls, 1, 'concurrent list() share one upstream call');
  await service.list(q);
  assert.equal(eventListCalls, 1, 'warm events TTL hit avoids upstream call');

  // Write invalidates both caches immediately.
  await service.remove({ calendarId: 'primary', id: 'ev1', etag: '"1"' });
  await service.list(q);
  await service.calendars();
  assert.equal(eventListCalls, 2);
  assert.equal(calListCalls, 2);

  // Expiry refreshes after TTL.
  clock += 20_000;
  await service.list(q);
  assert.equal(eventListCalls, 3);
});
