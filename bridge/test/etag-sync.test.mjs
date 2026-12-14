// Contract tests for ETag / If-None-Match 304 differential sync across
// Bridge GET endpoints used by Hortensia Work/Projects/Sessions/Decisions
// (req_3ac6c391f91f).

import assert from 'node:assert/strict';
import { writeFileSync } from 'node:fs';
import { join } from 'node:path';
import test from 'node:test';
import { etagForJson, ifNoneMatchMatches } from '../src/routes/etag.mjs';
import { SESSION_ETAG_BUCKET_MS } from '../src/routes/sessions.mjs';
import { studioSnapshotEtag } from '../src/routes/studio.mjs';
import { encodeEventCursor, parseEventCursor } from '../src/sessions/cursor.mjs';
import { startBridge } from './helpers.mjs';

test('etag helper handles weak tags, strong tags, comma lists, and wildcards', () => {
  const tag = etagForJson({ items: [1, 2] });
  assert.match(tag, /^W\/"[0-9a-f]{24}"$/);
  assert.equal(ifNoneMatchMatches(tag, tag), true);
  assert.equal(ifNoneMatchMatches(tag.slice(2), tag), true);
  assert.equal(ifNoneMatchMatches(`"other", ${tag}`, tag), true);
  assert.equal(ifNoneMatchMatches('*', tag), true);
  assert.equal(ifNoneMatchMatches('"different"', tag), false);
  assert.equal(ifNoneMatchMatches('', tag), false);
  assert.equal(ifNoneMatchMatches(undefined, tag), false);
});

test('GET /v1/projects returns ETag, 304 when unchanged, and new ETag after mutation', async (t) => {
  const api = await startBridge();
  t.after(() => api.close());
  const token = await api.token(['sessions:read', 'sessions:write']);

  const first = await api.request('/v1/projects', { token });
  assert.equal(first.status, 200);
  const etag1 = first.headers.get('etag');
  assert.match(etag1 ?? '', /^W\/"[0-9a-f]{24}"$/);

  const cached = await api.request('/v1/projects', { token, headers: { 'if-none-match': etag1 } });
  assert.equal(cached.status, 304);
  assert.equal(cached.body, null);
  assert.equal(cached.headers.get('etag'), etag1);

  const created = await api.request('/v1/projects', {
    method: 'POST',
    token,
    key: 'proj-etag-1',
    body: { name: 'ETag Test Project' },
  });
  assert.equal(created.status, 201);

  const updated = await api.request('/v1/projects', { token, headers: { 'if-none-match': etag1 } });
  assert.equal(updated.status, 200);
  const etag2 = updated.headers.get('etag');
  assert.notEqual(etag2, etag1);
  assert.ok(updated.body.data.items.some((p) => p.name === 'ETag Test Project'));

  const cached2 = await api.request('/v1/projects', { token, headers: { 'if-none-match': etag2 } });
  assert.equal(cached2.status, 304);
  assert.equal(cached2.body, null);
});

test('GET /v1/sessions, /v1/sessions/:id, and /conversation support ETag / 304', async (t) => {
  let messages = [{ id: 'm1', role: 'user', text: 'hello', timestamp: '2026-11-29T15:00:00Z' }];
  let sessionPhase = 'idle';
  const sessionRow = {
    id: 'ses_0123456789abcdef',
    name: 'Test Session',
    nameSource: 'owner',
    delegateSessionId: 'ag-1',
    requestId: 'req-1',
    parentId: null,
    projectId: null,
    workspaceId: 'ws_1',
    cwd: '/Users/laa',
    profile: 'neon-high',
    requested: { provider: 'google', model: 'gemini-4-neon', effort: 'high' },
    observed: { provider: 'google', model: 'gemini-4-neon', effort: 'high' },
    runtimeVerified: true,
    get phase() { return sessionPhase; },
    pending: { count: 0, kinds: [] },
    resumedFrom: null,
    resumedTo: null,
    instructionVersion: null,
    instructionHash: null,
    createdAt: '2026-11-29T15:00:00Z',
    updatedAt: '2026-11-29T15:00:00Z',
    observedAt: '2026-11-29T15:00:00Z',
    events: { lastSeq: 1, oldestSeq: 1, cursor: 'c1' },
  };
  const fakeSessions = {
    async listSessions() { return { items: [sessionRow], nextCursor: null }; },
    views(items) { return items.map((s) => ({ ...s, phase: s.phase })); },
    view(s) { return { ...s, phase: s.phase }; },
    visibleRecords() { return [sessionRow]; },
    async getSession() { return { session: sessionRow, observation: { available: true, code: null } }; },
    async conversation() { return { items: [...messages], compacting: false, hasOlder: false }; },
  };

  const api = await startBridge({ sessions: { service: fakeSessions } });
  t.after(() => api.close());
  const token = await api.token(['sessions:read']);

  // 1) GET /v1/sessions
  const list1 = await api.request('/v1/sessions', { token });
  assert.equal(list1.status, 200);
  const listTag1 = list1.headers.get('etag');
  assert.ok(listTag1);
  const list304 = await api.request('/v1/sessions', { token, headers: { 'if-none-match': listTag1 } });
  assert.equal(list304.status, 304);
  assert.equal(list304.body, null);

  // 2) GET /v1/sessions/:id
  const detail1 = await api.request('/v1/sessions/ses_0123456789abcdef', { token });
  assert.equal(detail1.status, 200);
  const detailTag1 = detail1.headers.get('etag');
  assert.ok(detailTag1);
  assert.equal((await api.request('/v1/sessions/ses_0123456789abcdef', { token, headers: { 'if-none-match': detailTag1 } })).status, 304);

  // Mutate session phase -> both list and detail invalidate ETag.
  sessionPhase = 'running';
  const detail2 = await api.request('/v1/sessions/ses_0123456789abcdef', { token, headers: { 'if-none-match': detailTag1 } });
  assert.equal(detail2.status, 200);
  assert.equal(detail2.body.data.phase, 'running');
  assert.notEqual(detail2.headers.get('etag'), detailTag1);
  const list2 = await api.request('/v1/sessions', { token, headers: { 'if-none-match': listTag1 } });
  assert.equal(list2.status, 200);
  assert.notEqual(list2.headers.get('etag'), listTag1);

  // 3) GET /v1/sessions/:id/conversation
  const conv1 = await api.request('/v1/sessions/ses_0123456789abcdef/conversation?limit=40', { token });
  assert.equal(conv1.status, 200);
  const convTag1 = conv1.headers.get('etag');
  assert.ok(convTag1);
  assert.equal((await api.request('/v1/sessions/ses_0123456789abcdef/conversation?limit=40', { token, headers: { 'if-none-match': convTag1 } })).status, 304);

  messages.push({ id: 'm2', role: 'assistant', text: 'world', timestamp: '2026-11-29T15:01:00Z' });
  const conv2 = await api.request('/v1/sessions/ses_0123456789abcdef/conversation?limit=40', { token, headers: { 'if-none-match': convTag1 } });
  assert.equal(conv2.status, 200);
  assert.equal(conv2.body.data.items.length, 2);
  assert.notEqual(conv2.headers.get('etag'), convTag1);
});

test('GET /v1/sessions answers 304 when only the per-read event cursor changed (fnd_88ef440de326c92c)', async (t) => {
  // The real service stamps every view's events.cursor with the read time, so the raw
  // body differs on every poll; the list and detail must still revalidate as 304.
  let clock = Date.parse('2026-12-11T00:05:00Z');
  let phase = 'idle';
  const record = { id: 'ses_00000000000000aa', name: 'Poll', workspaceId: 'ws_1', profile: 'neon-high',
    createdAt: '2026-12-11T00:00:00Z', updatedAt: '2026-12-11T00:00:00Z' };
  const view = (r) => ({ ...r, phase, events: { lastSeq: 3, oldestSeq: 1,
    cursor: encodeEventCursor({ sessionId: r.id, seq: 3, now: clock }) } });
  const fakeSessions = {
    async listSessions() { return { items: [record], nextCursor: null }; },
    views(items) { return items.map(view); },
    view,
    visibleRecords() { return [record]; },
    async getSession() { return { session: record, observation: { available: true, code: null } }; },
  };
  const api = await startBridge({ now: () => clock, sessions: { service: fakeSessions } });
  t.after(() => api.close());
  const token = await api.token(['sessions:read']);

  const first = await api.request('/v1/sessions', { token });
  assert.equal(first.status, 200);
  const tag = first.headers.get('etag');
  const cursor = first.body.data.items[0].events.cursor;
  clock += 5_000;
  const again = await api.request('/v1/sessions', { token });
  assert.equal(again.status, 200);
  assert.notEqual(again.body.data.items[0].events.cursor, cursor, 'the body cursor still moves with each read');
  assert.equal(again.headers.get('etag'), tag, 'but the ETag does not');
  clock += 5_000;
  const polled = await api.request('/v1/sessions', { token, headers: { 'if-none-match': tag } });
  assert.equal(polled.status, 304, '200 -> 304 on an unchanged poll');
  assert.equal(polled.body, null);

  const detail = await api.request(`/v1/sessions/${record.id}`, { token });
  assert.equal(detail.status, 200);
  clock += 5_000;
  assert.equal((await api.request(`/v1/sessions/${record.id}`, { token,
    headers: { 'if-none-match': detail.headers.get('etag') } })).status, 304);

  // A real change still answers 200 with a new tag.
  phase = 'running';
  const changed = await api.request('/v1/sessions', { token, headers: { 'if-none-match': tag } });
  assert.equal(changed.status, 200);
  assert.notEqual(changed.headers.get('etag'), tag);

  // Within the hour the cached cursor stays valid; past the hour a fresh 200 reissues it,
  // so a 304-kept cursor is never near the 24-hour retention.
  const fresh = changed.headers.get('etag');
  clock += SESSION_ETAG_BUCKET_MS;
  const nextHour = await api.request('/v1/sessions', { token, headers: { 'if-none-match': fresh } });
  assert.equal(nextHour.status, 200);
  const reissued = nextHour.body.data.items[0].events.cursor;
  assert.equal(parseEventCursor(reissued, { sessionId: record.id, now: clock, retentionMs: 24 * 3_600_000 }), 3);
});

test('GET /v1/sessions answers 304 when only the sync stamp observedAt moved (Mac findings 2026-12-11)', async (t) => {
  // The visible-row sync re-stamps observedAt on most passes; the Mac's five-second
  // list poll must still revalidate, while a visible change still answers 200.
  const clock = Date.parse('2026-12-11T00:05:00Z');
  let seen = '2026-12-11T00:00:00.000Z';
  let phase = 'idle';
  const record = { id: 'ses_00000000000000bb', name: 'Stamp', workspaceId: 'ws_1', profile: 'neon-high',
    createdAt: '2026-12-11T00:00:00Z', updatedAt: '2026-12-11T00:00:00Z' };
  const view = (r) => ({ ...r, phase, observedAt: seen, events: { lastSeq: 2, oldestSeq: 1, cursor: 'c' } });
  const fakeSessions = {
    async listSessions() { return { items: [record], nextCursor: null }; },
    views(items) { return items.map(view); },
    view,
    visibleRecords() { return [record]; },
    async getSession() { return { session: record, observation: { available: true, status: { phase }, observedAt: seen } }; },
  };
  const api = await startBridge({ now: () => clock, sessions: { service: fakeSessions } });
  t.after(() => api.close());
  const token = await api.token(['sessions:read']);

  const first = await api.request('/v1/sessions', { token });
  assert.equal(first.status, 200);
  const tag = first.headers.get('etag');
  const detail = await api.request(`/v1/sessions/${record.id}`, { token });
  const detailTag = detail.headers.get('etag');

  seen = '2026-12-11T00:00:05.000Z';
  const polled = await api.request('/v1/sessions', { token, headers: { 'if-none-match': tag } });
  assert.equal(polled.status, 304, 'a re-stamped observedAt alone is not a change');
  assert.equal((await api.request(`/v1/sessions/${record.id}`, { token,
    headers: { 'if-none-match': detailTag } })).status, 304);
  const body = await api.request('/v1/sessions', { token });
  assert.equal(body.body.data.items[0].observedAt, seen, 'the body still carries the stamp');

  phase = 'running';
  const changed = await api.request('/v1/sessions', { token, headers: { 'if-none-match': tag } });
  assert.equal(changed.status, 200);
  assert.notEqual(changed.headers.get('etag'), tag);
  assert.equal((await api.request(`/v1/sessions/${record.id}`, { token,
    headers: { 'if-none-match': detailTag } })).status, 200);
});

test('GET /v1/decisions returns ETag and 304 when unchanged', async (t) => {
  let rows = [];
  const api = await startBridge({
    decisions: {
      service: {
        async list() { return { items: rows }; },
        get() { throw new Error('unused'); },
      },
    },
  });
  t.after(() => api.close());
  const token = await api.token(['sessions:read']);

  const first = await api.request('/v1/decisions', { token });
  assert.equal(first.status, 200);
  const etag1 = first.headers.get('etag');
  assert.ok(etag1);

  const cached = await api.request('/v1/decisions', { token, headers: { 'if-none-match': etag1 } });
  assert.equal(cached.status, 304);
  assert.equal(cached.body, null);

  rows = [{ id: 'dec_0123456789abcdef', title: 'Test', status: 'open' }];
  const second = await api.request('/v1/decisions', { token, headers: { 'if-none-match': etag1 } });
  assert.equal(second.status, 200);
  assert.equal(second.body.data.items.length, 1);
  assert.notEqual(second.headers.get('etag'), etag1);
});

test('GET /v1/studio/snapshot returns weak ETag, 304 when only volatile stamps move, and 200 on content or stale changes', async (t) => {
  let clock = Date.parse('2026-12-12T10:00:00.000Z');
  let lastSeen = '2026-12-12T10:00:00.000Z';
  let checkedAt = '2026-12-12T10:00:00.000Z';
  let balanceAt = '2026-12-12T10:00:00.000Z';
  let readiness = 'ready';
  let projectTitle = 'Work A';
  let failUpstream = false;

  const backend = {
    async snapshot() {
      if (failUpstream) {
        const err = new Error('Studio offline');
        err.status = 503;
        err.code = 'studio_not_connected';
        err.retryable = true;
        throw err;
      }
      return {
        online: true,
        accepting: true,
        lastSeen,
        contract: 2,
        projects: [{ id: 'p1', title: projectTitle, revision: 1, pages: [] }],
        principles: [],
        requests: [],
        atelier: {
          version: 1,
          projectId: 'atelier-202612',
          providers: [{ id: 'google-ultra', label: 'Google AI Ultra', kinds: ['image'], readiness, checkedAt }],
          aspects: ['1:1'],
          stylePacks: [],
          media: [{
            kind: 'image',
            label: 'Image',
            lane: 'direct',
            engines: [{
              id: 'google-ultra',
              label: 'Google AI Ultra',
              readiness,
              checkedAt,
              cost: { unit: 'credits', balance: 12, balanceSource: 'live', balanceAt },
            }],
          }],
        },
      };
    },
  };

  const api = await startBridge({ now: () => clock, studio: { backend, snapshotFreshMs: 0 } });
  t.after(() => api.close());
  const token = await api.token(['studio:read']);

  const first = await api.request('/v1/studio/snapshot', { token });
  assert.equal(first.status, 200);
  const tag1 = first.headers.get('etag');
  assert.match(tag1 ?? '', /^W\/"[0-9a-f]{24}"$/);
  assert.equal(tag1, studioSnapshotEtag(first.body.data));

  // Advance fetchedAt, lastSeen, checkedAt, and balanceAt without changing visible content.
  clock += 8_000;
  lastSeen = '2026-12-12T10:00:08.000Z';
  checkedAt = '2026-12-12T10:00:07.500Z';
  balanceAt = '2026-12-12T10:00:07.500Z';
  const unchanged = await api.request('/v1/studio/snapshot', { token, headers: { 'if-none-match': tag1 } });
  assert.equal(unchanged.status, 304, 'volatile fetchedAt/lastSeen/checkedAt/balanceAt alone must return 304');
  assert.equal(unchanged.body, null);
  assert.equal(unchanged.headers.get('etag'), tag1);

  // Unconditional read still returns the fresh timestamps in the body.
  const fullBody = await api.request('/v1/studio/snapshot', { token });
  assert.equal(fullBody.status, 200);
  assert.equal(fullBody.body.data.lastSeen, lastSeen);
  assert.equal(fullBody.body.data.atelier.providers[0].checkedAt, checkedAt);

  // Real readiness change invalidates the ETag.
  readiness = 'blocked';
  const readinessChanged = await api.request('/v1/studio/snapshot', { token, headers: { 'if-none-match': tag1 } });
  assert.equal(readinessChanged.status, 200);
  const tag2 = readinessChanged.headers.get('etag');
  assert.notEqual(tag2, tag1);
  assert.equal(readinessChanged.body.data.atelier.providers[0].readiness, 'blocked');

  // Project content change invalidates the ETag.
  projectTitle = 'Work B';
  const projectChanged = await api.request('/v1/studio/snapshot', { token, headers: { 'if-none-match': tag2 } });
  assert.equal(projectChanged.status, 200);
  const tag3 = projectChanged.headers.get('etag');
  assert.notEqual(tag3, tag2);

  // Stale/offline fallback invalidates the ETag so clients observe the offline transition.
  clock += 8_000;
  failUpstream = true;
  const offlineFallback = await api.request('/v1/studio/snapshot', { token, headers: { 'if-none-match': tag3 } });
  assert.equal(offlineFallback.status, 200);
  assert.equal(offlineFallback.body.data.stale, true);
  assert.equal(offlineFallback.body.data.online, false);
  const tagOffline = offlineFallback.headers.get('etag');
  assert.notEqual(tagOffline, tag3);
  const stillOffline = await api.request('/v1/studio/snapshot', { token, headers: { 'if-none-match': tagOffline } });
  assert.equal(stillOffline.status, 304);
});

test('GET /v1/sessions/reviewer returns weak ETag, 304 when unchanged, and 200 on status or staleness change', async (t) => {
  let clock = Date.parse('2026-12-14T04:00:00.000Z');
  const api = await startBridge({
    now: () => clock,
    supervisorFile: (dir) => join(dir, 'supervisor-status.json'),
  });
  t.after(() => api.close());
  const token = await api.token(['sessions:read']);
  const reviewerFile = join(api.dir, 'reviewer-status.json');
  const url = '/v1/sessions/reviewer';

  // Missing file -> unavailable with weak ETag, 304 on repeat.
  const missing1 = await api.request(url, { token });
  assert.equal(missing1.status, 200);
  assert.deepEqual(missing1.body.data, { state: 'unavailable', events: [] });
  const missingTag = missing1.headers.get('etag');
  assert.match(missingTag ?? '', /^W\/"[0-9a-f]{24}"$/);

  const missing304 = await api.request(url, { token, headers: { 'if-none-match': missingTag } });
  assert.equal(missing304.status, 304);
  assert.equal(missing304.body, null);
  assert.equal(missing304.headers.get('etag'), missingTag);

  // Active status written -> invalidates ETag and returns 200.
  const checkedAt = new Date(clock).toISOString();
  writeFileSync(reviewerFile, JSON.stringify({
    schema: 'laa.reviewer-status.v1',
    gate: 'ready',
    checkedAt,
    open: 2,
    deferred: 0,
    events: [{ kind: 'finished', at: checkedAt, count: 1 }],
  }));
  const queued = await api.request(url, { token, headers: { 'if-none-match': missingTag } });
  assert.equal(queued.status, 200);
  assert.equal(queued.body.data.state, 'queued');
  assert.equal(queued.body.data.open, 2);
  const queuedTag = queued.headers.get('etag');
  assert.match(queuedTag ?? '', /^W\/"[0-9a-f]{24}"$/);
  assert.notEqual(queuedTag, missingTag);

  // 15s steady-state poll within freshness window -> 304.
  clock += 15_000;
  const steady304 = await api.request(url, { token, headers: { 'if-none-match': queuedTag } });
  assert.equal(steady304.status, 304);
  assert.equal(steady304.body, null);
  assert.equal(steady304.headers.get('etag'), queuedTag);

  // Queue mutation -> 200 with new ETag.
  writeFileSync(reviewerFile, JSON.stringify({
    schema: 'laa.reviewer-status.v1',
    gate: 'ready',
    checkedAt,
    open: 0,
    deferred: 0,
    events: [{ kind: 'archived', at: new Date(clock).toISOString(), count: 2 }],
  }));
  const idle = await api.request(url, { token, headers: { 'if-none-match': queuedTag } });
  assert.equal(idle.status, 200);
  assert.equal(idle.body.data.state, 'idle');
  const idleTag = idle.headers.get('etag');
  assert.notEqual(idleTag, queuedTag);
  assert.equal((await api.request(url, { token, headers: { 'if-none-match': idleTag } })).status, 304);

  // Advancing past 15m freshness window flips state to stale -> 200 with new ETag, then 304 while stale.
  clock += 16 * 60_000;
  const stale = await api.request(url, { token, headers: { 'if-none-match': idleTag } });
  assert.equal(stale.status, 200);
  assert.equal(stale.body.data.state, 'stale');
  const staleTag = stale.headers.get('etag');
  assert.notEqual(staleTag, idleTag);

  const stillStale = await api.request(url, { token, headers: { 'if-none-match': staleTag } });
  assert.equal(stillStale.status, 304);
  assert.equal(stillStale.body, null);
  assert.equal(stillStale.headers.get('etag'), staleTag);
});
