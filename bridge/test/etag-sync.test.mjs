// Contract tests for ETag / If-None-Match 304 differential sync across
// Bridge GET endpoints used by Hortensia Work/Projects/Sessions/Decisions
// (req_3ac6c391f91f).

import assert from 'node:assert/strict';
import test from 'node:test';
import { etagForJson, ifNoneMatchMatches } from '../src/routes/etag.mjs';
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
