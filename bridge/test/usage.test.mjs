// /v1/usage and /v1/mac/status over the real HTTP pipeline (ROADMAP 09).
//
// The fixture-driven tests are the acceptance check from USAGE.md §7: the same
// readings the fixtures show must come out of the route with the same fields,
// and every item — fixture or live — must satisfy the item contract (null value
// only with `unavailable` and a `nullReason`, never a zero stand-in).

import assert from 'node:assert/strict';
import { mkdtempSync, writeFileSync } from 'node:fs';
import { readFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { HOST_ITEM_KINDS, ITEM_KINDS, ITEM_UNITS, NULL_REASONS } from '../src/usage/items.mjs';
import { usageItemsFromFeed } from '../src/usage/proxy.mjs';
import { startBridge } from './helpers.mjs';

const FIXTURE_DIR = new URL('../../docs/laa/fixtures/usage/', import.meta.url);
const NOW = Date.parse('2026-10-29T04:52:00Z');
const usageRead = { scopes: ['usage:read'] };
const FABLE_ID = 'claude-weekly-scoped-fable';
const FABLE = { id: FABLE_ID, label: 'Fable', windowMinutes: 10080, remaining: 0, resetsAt: '2026-11-02T00:00:00Z' };
const FABLE_DETAIL = { id: FABLE_ID, label: 'Fable', windowMinutes: 10080, remainingPercent: 0, resetsAt: FABLE.resetsAt };

function fixture(name) {
  return readFile(new URL(name, FIXTURE_DIR), 'utf8').then((text) => JSON.parse(text));
}

function assertItemShape(item, where) {
  const at = `${where} ${item?.id ?? '(no id)'}`;
  assert.ok(item && typeof item === 'object' && !Array.isArray(item), `${at}: item must be an object`);
  assert.ok(typeof item.id === 'string' && item.id.length > 0, `${at}: id`);
  assert.ok([...ITEM_KINDS, ...HOST_ITEM_KINDS, 'capacity'].includes(item.kind), `${at}: kind ${item.kind}`);
  assert.ok(typeof item.label === 'string' && item.label.length > 0, `${at}: label`);
  assert.ok(item.value === null || (typeof item.value === 'number' && Number.isFinite(item.value)), `${at}: value`);
  assert.ok(ITEM_UNITS.includes(item.unit), `${at}: unit ${item.unit}`);
  assert.ok(typeof item.source === 'string' && item.source.length > 0, `${at}: source`);
  assert.ok(item.observedAt === null || /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$/.test(item.observedAt), `${at}: observedAt`);
  assert.ok(['available', 'unavailable'].includes(item.availability), `${at}: availability`);
  for (const flag of ['stale', 'estimated', 'expired']) {
    assert.equal(typeof item[flag], 'boolean', `${at}: ${flag}`);
  }
  if (item.availability === 'unavailable') {
    assert.equal(item.value, null, `${at}: an unavailable item never carries a value`);
    assert.ok(NULL_REASONS.includes(item.nullReason), `${at}: nullReason ${item.nullReason}`);
    assert.equal(item.observedAt, null, `${at}: an unavailable item has no observation time`);
    assert.equal(item.stale, false, `${at}: an unavailable item is not called stale`);
  } else {
    assert.notEqual(item.value, null, `${at}: an available item has a value`);
    assert.equal(item.nullReason, undefined, `${at}: only unavailable items carry nullReason`);
  }
}

function feed(overrides = {}) {
  return {
    version: 1,
    fetchedAt: '2026-10-29T04:49:24Z',
    providers: [
      {
        id: 'claude',
        name: 'Claude',
        kind: 'quota',
        available: true,
        updatedAt: '2026-10-29T04:49:23Z',
        windows: [
          { label: 'Session', remaining: 62, resetsAt: '2026-10-29T09:00:00Z', windowMinutes: 300 },
          { label: 'Weekly', remaining: 71, resetsAt: '2026-11-02T00:00:00Z' },
        ],
      },
      {
        id: 'opencode-go',
        name: 'OpenCode',
        kind: 'quota',
        available: true,
        updatedAt: '2026-10-29T04:49:12Z',
        windows: [{ label: 'Weekly', remaining: 48, resetsAt: '2026-11-01T00:00:00Z' }],
      },
      {
        id: 'refuseless',
        name: 'Refuseless',
        kind: 'balance',
        source: 'verified',
        available: true,
        updatedAt: '2026-10-23T10:34:25Z',
        currency: 'USD',
        amount: 12.4,
        components: [
          { kind: 'monthly', amount: 10, grantedAmount: 20 },
          { kind: 'purchased', amount: 2.4 },
        ],
      },
      {
        id: 'gemini',
        name: 'Gemini API（旧）',
        kind: 'balance',
        source: 'verified',
        available: true,
        updatedAt: '2026-10-11T09:14:00Z',
        currency: 'USD',
        amount: 0,
        expiresOnUtc: '2026-10-25',
      },
      {
        id: 'magnific',
        name: 'Magnific',
        kind: 'unitCredits',
        source: 'verified',
        available: true,
        updatedAt: '2026-10-18T13:55:00Z',
        remaining: 250,
        renewsAt: '2026-11-01T00:00:00Z',
        monthlyGrantedAmount: 1000,
      },
      {
        id: 'liquid',
        name: 'Liquid AI',
        kind: 'usage',
        source: 'local',
        available: true,
        updatedAt: '2026-10-29T04:49:24Z',
        recordedUsage: {
          scope: 'recorded-calls',
          model: 'd1-ultra',
          startedAt: '2026-10-22T04:49:24Z',
          lastRecordedAt: '2026-10-29T04:49:24Z',
          requestCount: 120,
          inputTokens: 140000,
          outputTokens: 44000,
          costUsd: 1.2,
        },
      },
      {
        id: 'claude-api',
        name: 'Claude API',
        kind: 'balance',
        source: 'verified',
        available: false,
        updatedAt: '2026-10-12T00:20:14Z',
        currency: 'USD',
        amount: 58.51,
        components: [
          { kind: 'monthly', amount: 58.51, grantedAmount: 100, expiresOnUtc: '2026-10-26' },
          { kind: 'purchased', amount: 0 },
        ],
      },
    ],
    ...overrides,
  };
}

function fetcherFor(body) {
  return async () => ({
    ok: true,
    headers: { get: () => null },
    text: async () => (typeof body === 'string' ? body : JSON.stringify(body)),
  });
}

function bridgeWithFeed(payload, { now = () => NOW } = {}) {
  return startBridge({ now, usage: { fetcher: fetcherFor(payload), autoStaleMs: 20 * 60 * 1000 } });
}

function writeStatus(document) {
  const dir = mkdtempSync(join(tmpdir(), 'laa-usage-status-'));
  const file = join(dir, 'status.json');
  writeFileSync(file, typeof document === 'string' ? document : JSON.stringify(document));
  return file;
}

test('usage and mac status require a device with usage:read', async (t) => {
  const api = await bridgeWithFeed(feed());
  t.after(() => api.close());

  const anonymous = await api.request('/v1/usage');
  assert.equal(anonymous.status, 401);
  assert.equal(anonymous.body.error.code, 'unauthenticated');

  const narrow = await api.token(['tasks:read']);
  const denied = await api.request('/v1/usage', { token: narrow });
  assert.equal(denied.status, 403);
  assert.equal(denied.body.error.code, 'insufficient_scope');

  const deniedMac = await api.request('/v1/mac/status', { token: narrow });
  assert.equal(deniedMac.status, 403);

  const token = await api.token(['usage:read']);
  const allowed = await api.request('/v1/usage', { token });
  assert.equal(allowed.status, 200);
  assert.deepEqual(Object.keys(allowed.body.data).sort(), ['fetchedAt', 'items', 'nextCursor']);
  assert.equal(allowed.body.data.nextCursor, null);
  // The receipt time of the served snapshot, not of this request.
  assert.equal(allowed.body.data.fetchedAt, new Date(NOW).toISOString());
  assert.match(allowed.body.requestId, /^req_/);
  assert.equal(allowed.headers.get('cache-control'), 'no-store');
});

test('the HTTP response contains fresh readings only, with reasons for other sources', async (t) => {
  const api = await bridgeWithFeed(feed());
  t.after(() => api.close());
  const token = await api.token(usageRead.scopes);
  const res = await api.request('/v1/usage', { token });
  assert.equal(res.status, 200);
  const items = res.body.data.items;
  const byId = new Map(items.map(item => [item.id, item]));
  assert.equal(byId.get('provider.claude.quota').value, 62);
  assert.equal(byId.has('provider.opencode-go.quota'), false, 'OpenCode Go removed from Usage On Hold on 2026-12-20');
  assert.equal(byId.has('provider.liquid.usage'), false, 'Liquid AI left Usage on 2026-11-29');
  assert.equal(byId.has('provider.magnific.credits'), false, 'Magnific removed from Usage on 2026-12-05');
  assert.equal(byId.get('provider.refuseless.balance').value, null);
  assert.equal(byId.get('provider.refuseless.balance').nullReason, 'not_auto');
  assert.equal(byId.get('provider.refuseless.balance').detail, undefined);
  assert.equal(items.some(item => item.id.includes('gemini')), false);
  for (const id of ['jev', 'google-cloud', 'google-flow']) {
    assert.equal(items.some(item => item.id.startsWith(`provider.${id}.`)), false);
  }
  assert.equal(byId.get('provider.claude-api.cost-today').value, null);
  for (const item of items) assertItemShape(item, 'usage');
});

function claudeFrom(payload, now = NOW) {
  return usageItemsFromFeed(payload, { now }).find((item) => item.id === 'provider.claude.quota');
}

test('old proxy payload is unchanged and zero Fable stays display-only over HTTP', async (t) => {
  const payload = feed();
  const ordinary = claudeFrom(payload);
  assert.equal(ordinary.value, 62);
  assert.equal(ordinary.detail.fableWeekly, undefined);
  payload.providers[0].fableWeekly = { ...FABLE, label: 'private@example.test', raw: 'PRIVATE' };
  const api = await bridgeWithFeed(payload);
  t.after(() => api.close());
  const token = await api.token(usageRead.scopes);
  const response = await api.request('/v1/usage', { token });
  assert.equal(response.status, 200);
  const claude = response.body.data.items.find((item) => item.id === ordinary.id);
  assert.deepEqual(claude, { ...ordinary, detail: { ...ordinary.detail, fableWeekly: FABLE_DETAIL } });
});

test('malformed or expired fableWeekly leaves the ordinary item byte-for-byte unchanged', () => {
  const payload = feed();
  const ordinary = claudeFrom(payload);
  const row = payload.providers[0];
  for (const field of [null, 0, [FABLE], {}, { ...FABLE, id: 'other' },
    { ...FABLE, windowMinutes: '10080' }, { ...FABLE, windowMinutes: 300 },
    ...[null, NaN, Infinity, -1, 101, true, '0'].map((remaining) => ({ ...FABLE, remaining })),
    ...[null, 'invalid', '2026-11-02T00:00:00', new Date(NOW).toISOString(), '2026-10-28T00:00:00Z']
      .map((resetsAt) => ({ ...FABLE, resetsAt }))]) {
    row.fableWeekly = field;
    assert.deepEqual(claudeFrom(payload), ordinary);
  }
  row.fableWeekly = { ...FABLE, resetsAt: new Date(NOW + 1000).toISOString() };
  assert.equal(claudeFrom(payload).detail.fableWeekly.remainingPercent, 0);
  delete row.fableWeekly;
  const afterReset = claudeFrom(payload, NOW + 1000);
  row.fableWeekly = { ...FABLE, resetsAt: new Date(NOW + 1000).toISOString() };
  assert.deepEqual(claudeFrom(payload, NOW + 1000), afterReset);
});

test('equal-duration windows use scope, not order; ordinary legacy extras still bind', () => {
  const payload = feed();
  const row = payload.providers[0];
  const [session, weekly] = row.windows;
  const ordinaryWeekly = { ...weekly, windowMinutes: 10080, remaining: 49 };
  const scoped = { ...FABLE, remaining: 'malformed', resetsAt: new Date(NOW).toISOString() };
  const ordinaryExtra = { ...ordinaryWeekly, label: 'Another weekly quota', remaining: 40 };
  row.extraWindows = [{ ...scoped, id: 'other-model', scoped: true }, ordinaryExtra, { ...scoped, scope: 'model' }];
  row.fableWeekly = FABLE;
  for (const windows of [[scoped, ordinaryWeekly, session], [session, scoped, ordinaryWeekly]]) {
    row.windows = windows;
    const claude = claudeFrom(payload);
    assert.equal(claude.value, 40);
    assert.deepEqual(claude.detail.windows.map(({ label }) => label),
      [...windows.filter((entry) => entry !== scoped), ordinaryExtra].map(({ label }) => label));
    assert.deepEqual(claude.detail.fableWeekly, FABLE_DETAIL);
  }
});

test('fableWeekly cannot rescue an unavailable, stale or expired ordinary Claude quota', () => {
  const payload = feed();
  const original = payload.providers[0];
  for (const change of [{ available: false }, { windows: [] }, { windows: [FABLE] },
    { updatedAt: '2026-10-29T04:42:00Z' }, { updatedAt: '2026-10-29T04:55:00Z' },
    { windows: [{ ...original.windows[0], resetsAt: new Date(NOW).toISOString() }] }]) {
    payload.providers[0] = { ...original, fableWeekly: FABLE, ...change };
    const claude = claudeFrom(payload);
    assert.equal(claude.value, null);
    assert.equal(claude.availability, 'unavailable');
    assert.equal(claude.detail, undefined);
  }
});

test('Google AI Ultra keeps exact active flags; retired Pro Sub2-4 accounts omit completely', () => {
  const payload = feed();
  payload.providers.push(
    { ...payload.providers[0], id: 'google-ai-pro-ultra', active: true, fableWeekly: FABLE,
      windows: [{ ...payload.providers[0].windows[0], remaining: 92 }] },
    { ...payload.providers[0], id: 'google-ai-pro-sub2', active: false,
      windows: [{ ...payload.providers[0].windows[0], remaining: 0 }] },
    { ...payload.providers[0], id: 'google-ai-pro-sub3', active: false,
      windows: [{ ...payload.providers[0].windows[0], remaining: 40 }] },
  );
  const google = usageItemsFromFeed(payload, { now: NOW }).filter((item) => item.group === 'google-ai-pro');
  assert.deepEqual(google.map((item) => [item.id, item.label, item.value, item.active, item.detail.fableWeekly]), [
    ['provider.google-ai-pro-ultra.quota', 'Google AI Ultra', 92, true, undefined],
  ]);
});

test('after ten minutes neither live nor manually verified readings retain numbers', async (t) => {
  const late = Date.parse('2026-10-29T05:20:00Z');
  const api = await bridgeWithFeed(feed(), { now: () => late });
  t.after(() => api.close());
  const token = await api.token(usageRead.scopes);
  const res = await api.request('/v1/usage', { token });
  const byId = new Map(res.body.data.items.map(item => [item.id, item]));
  for (const id of ['provider.claude.quota', 'provider.refuseless.balance']) {
    const item = byId.get(id);
    assert.equal(item.availability, 'unavailable');
    assert.equal(item.value, null);
    assert.equal(item.detail, undefined);
  }
  assert.equal(byId.has('provider.magnific.credits'), false);
});

test('an unreachable proxy is a 200 with unavailable items, never zeros', async (t) => {
  const api = await startBridge({
    now: () => NOW,
    usage: { fetcher: async () => { throw new Error('connect ECONNREFUSED 127.0.0.1:8081'); } },
  });
  t.after(() => api.close());
  const token = await api.token(usageRead.scopes);
  const res = await api.request('/v1/usage', { token });
  assert.equal(res.status, 200);
  assert.ok(res.body.data.items.length >= 13);
  for (const item of res.body.data.items.filter(item => item.kind !== 'capacity')) {
    assert.equal(item.availability, 'unavailable');
    assert.equal(item.value, null);
    assert.equal(item.nullReason, 'fetch_failed');
    assert.equal(item.observedAt, null);
    assertItemShape(item, 'down');
  }
});

test('a future-dated or malformed feed is discarded', async (t) => {
  const future = feed({ fetchedAt: '2026-10-29T06:00:00Z' });
  const api = await bridgeWithFeed(future);
  t.after(() => api.close());
  const token = await api.token(usageRead.scopes);
  const res = await api.request('/v1/usage', { token });
  assert.equal(res.status, 200);
  assert.ok(res.body.data.items.filter(item => item.kind !== 'capacity').every((item) => item.availability === 'unavailable'));

  const other = await bridgeWithFeed(feed({ version: 2 }));
  t.after(() => other.close());
  const token2 = await other.token(usageRead.scopes);
  const res2 = await other.request('/v1/usage', { token: token2 });
  assert.equal(res2.status, 200);
  assert.ok(res2.body.data.items.filter(item => item.kind !== 'capacity').every((item) => item.value === null));
});

test('mac status returns CPU, memory and the storage-guard reading', async (t) => {
  const normal = await fixture('mac-status-normal.json');
  const [fixtureCpu, fixtureMemory, fixtureDisk] = normal.data.items;
  const file = writeStatus({
    checked_at: '2026-10-29T05:32:00Z',
    free_gb: 166.6,
    total_gb: 460.4,
    level: 'warn',
    findings: fixtureDisk.detail.findings,
  });
  const api = await startBridge({
    now: () => Date.parse('2026-10-29T05:40:00Z'),
    usage: {
      sampler: { read: async () => ({ cpu: fixtureCpu, memory: fixtureMemory }) },
      storageStatusFile: file,
    },
  });
  t.after(() => api.close());
  const token = await api.token(usageRead.scopes);
  const res = await api.request('/v1/mac/status', { token });
  assert.equal(res.status, 200);
  assert.equal(res.body.data.nextCursor, null);
  assert.deepEqual(res.body.data.items, normal.data.items);
  for (const item of res.body.data.items) assertItemShape(item, 'mac');
});

test('the storage-guard reading is stale after 26 hours and absent without a file', async (t) => {
  const file = writeStatus({
    checked_at: '2026-10-28T05:32:00Z',
    free_gb: 166.6,
    total_gb: 460.4,
    level: 'warn',
    findings: [],
  });
  const sampler = {
    read: async () => ({
      cpu: { id: 'host.cpu', kind: 'host.cpu', label: 'CPU', value: null, unit: 'percent', source: 'bridge-host-sampler', observedAt: null, availability: 'unavailable', stale: false, estimated: false, expired: false, nullReason: 'unsupported' },
      memory: { id: 'host.memory', kind: 'host.memory', label: 'メモリ', value: null, unit: 'bytes', source: 'bridge-host-sampler', observedAt: null, availability: 'unavailable', stale: false, estimated: false, expired: false, nullReason: 'unsupported' },
    }),
  };
  const api = await startBridge({
    now: () => Date.parse('2026-10-29T09:00:00Z'), // 27.5 h after checked_at
    usage: { sampler, storageStatusFile: file },
  });
  t.after(() => api.close());
  const token = await api.token(usageRead.scopes);
  const res = await api.request('/v1/mac/status', { token });
  const disk = res.body.data.items[2];
  assert.equal(disk.value, 166.6, 'a stale reading keeps its value');
  assert.equal(disk.stale, true);
  assert.equal(disk.observedAt, '2026-10-28T05:32:00Z');

  const missing = await startBridge({
    now: () => Date.parse('2026-10-29T09:00:00Z'),
    usage: { sampler, storageStatusFile: join(tmpdir(), 'laa-usage-missing', 'status.json') },
  });
  t.after(() => missing.close());
  const token2 = await missing.token(usageRead.scopes);
  const res2 = await missing.request('/v1/mac/status', { token: token2 });
  assert.equal(res2.status, 200);
  assert.equal(res2.body.data.items[2].availability, 'unavailable');
  assert.equal(res2.body.data.items[2].value, null);
  assert.equal(res2.body.data.items[2].nullReason, 'not_configured');
});

test('every fixture satisfies the item contract', async (t) => {
  for (const name of ['usage-normal.json', 'usage-degraded.json', 'mac-status-normal.json', 'mac-status-unavailable.json']) {
    const body = await fixture(name);
    assert.deepEqual(Object.keys(body).sort(), ['data', 'requestId'], name);
    const keys = name.startsWith('usage-') ? ['fetchedAt', 'items', 'nextCursor'] : ['items', 'nextCursor'];
    assert.deepEqual(Object.keys(body.data).sort(), keys, name);
    for (const item of body.data.items) assertItemShape(item, name);
  }
  const degraded = (await fixture('usage-degraded.json')).data.items;
  for (const item of degraded) assert.equal(item.value, null);
});

test('a slow proxy read never holds a usage response', async (t) => {
  // The reading source (the CodexBar proxy) can take seconds; the response must not.
  const fetcher = (url, { signal } = {}) => new Promise((resolve, reject) => {
    const timer = setTimeout(() => resolve({ ok: true, headers: { get: () => null }, text: async () => JSON.stringify(feed()) }), 5000);
    signal?.addEventListener('abort', () => {
      clearTimeout(timer);
      reject(Object.assign(new Error('aborted'), { name: 'AbortError' }));
    }, { once: true });
  });
  const api = await startBridge({ now: () => NOW, usage: { fetcher, autoStaleMs: 20 * 60 * 1000 } });
  t.after(() => api.close());
  const token = await api.token(['usage:read']);
  for (const attempt of ['first', 'second']) {
    const started = Date.now();
    const response = await api.request('/v1/usage', { token });
    const elapsed = Date.now() - started;
    assert.equal(response.status, 200);
    assert.ok(elapsed < 50, `the ${attempt} response took ${elapsed} ms`);
    assert.deepEqual(Object.keys(response.body.data).sort(), ['fetchedAt', 'items', 'nextCursor']);
    assert.equal(response.body.data.fetchedAt, null, 'nothing has been read yet');
    assert.ok(response.body.data.items.filter(item => item.kind !== 'capacity').every((item) => item.availability === 'unavailable'));
  }
});


test('usage exposes injected capacity even when the feed fails', async t => {
  const fixtureItem = { id: 'capacity.macbook.memory', kind: 'capacity', label: 'MacBook · Memory', value: 60, unit: 'bytes', source: 'fixture', observedAt: '2026-10-29T04:49:24Z', availability: 'available', stale: false, estimated: false, expired: false, detail: { totalBytes: 100, availableBytes: 40 } };
  const api = await startBridge({ now: () => NOW, usage: { fetcher: async () => { throw Error('offline'); }, capacitySource: { read: () => [fixtureItem], close() {} } } });
  t.after(() => api.close());
  const token = await api.token(usageRead.scopes);
  const result = await api.request('/v1/usage', { token });
  assert.deepEqual(result.body.data.items.find(item => item.id === fixtureItem.id), fixtureItem);
});

test('usage passes validated thirdPartyWindows only on google-ai-pro accounts', () => {
  const f = feed();
  f.providers.push({
    id: 'google-ai-pro-ultra2', name: 'Google AI Ultra 2', group: 'google-ai-pro', groupName: 'Google AI',
    kind: 'quota', source: 'agy-usage', available: true, active: false, active3p: true, updatedAt: '2026-10-29T04:49:20Z',
    windows: [
      { label: '5時間', remaining: 0, resetsAt: '2026-10-29T09:00:00Z', windowMinutes: 300 },
      { label: '週間', remaining: 0, resetsAt: '2026-11-02T00:00:00Z', windowMinutes: 10080 },
    ],
    thirdPartyWindows: [
      { id: '3p-5h', label: 'Claude (3p) 5時間', remaining: 88.2, resetsAt: null, windowMinutes: 300 },
      { id: '3p-weekly', label: 'Claude & GPT 7d', remaining: 94.1, resetsAt: '2026-11-03T00:00:00Z', windowMinutes: 10080 },
      { id: '3p-5h', label: 'dup', remaining: 1, resetsAt: null, windowMinutes: 300 },
      { id: '3p-weekly', label: 'expired', remaining: 1, resetsAt: '2026-10-29T04:00:00Z', windowMinutes: 10080 },
    ],
  });
  f.providers[0].thirdPartyWindows = [{ id: '3p-5h', label: 'x', remaining: 50, resetsAt: null, windowMinutes: 300 }];
  const items = usageItemsFromFeed(f, { now: NOW });
  const ultra2 = items.find((i) => i.id === 'provider.google-ai-pro-ultra2.quota');
  assertItemShape(ultra2, 'google-3p');
  assert.equal(ultra2.detail.active3p, true);
  assert.deepEqual(ultra2.detail.thirdPartyWindows, [
    { id: '3p-5h', label: 'Claude (3p) 5h', windowMinutes: 300, remainingPercent: 88.2, resetsAt: null },
    { id: '3p-weekly', label: 'Claude (3p) 7d', windowMinutes: 10080, remainingPercent: 94.1, resetsAt: '2026-11-03T00:00:00Z' },
  ]);
  const claude = items.find((i) => i.id === 'provider.claude.quota');
  assert.equal(claude.detail.thirdPartyWindows, undefined);
});

test('multi-Ultra peers stream in numeric order over /v1/usage with code-owned labels and independent active/3p', async (t) => {
  const payload = feed();
  payload.providers.push(
    {
      id: 'google-ai-pro-ultra10', name: 'leak10@example.com', group: 'google-ai-pro', groupName: 'Custom',
      kind: 'quota', source: 'agy-usage', available: true, active: false, updatedAt: '2026-10-29T04:49:20Z',
      windows: [{ label: '週間', remaining: 55, resetsAt: '2026-11-02T00:00:00Z', windowMinutes: 10080 }],
    },
    {
      id: 'google-ai-pro-ultra3', name: 'leak3@example.com', group: 'google-ai-pro', groupName: 'Custom',
      kind: 'quota', source: 'agy-usage', available: false, active: false, reason: 'auth_required', updatedAt: null,
    },
    {
      id: 'google-ai-pro-ultra', name: 'primary@example.com', group: 'google-ai-pro', groupName: 'Custom',
      kind: 'quota', source: 'agy-usage', available: true, active: false, active3p: true, updatedAt: '2026-10-29T04:49:20Z',
      windows: [
        { label: '5時間', remaining: 40, resetsAt: '2026-10-29T09:00:00Z', windowMinutes: 300 },
        { label: '週間', remaining: 70, resetsAt: '2026-11-02T00:00:00Z', windowMinutes: 10080 },
      ],
      thirdPartyWindows: [
        { id: '3p-5h', label: 'Claude (3p) 5h', remaining: 90, resetsAt: null, windowMinutes: 300 },
        { id: '3p-weekly', label: 'Claude (3p) 7d', remaining: 95, resetsAt: '2026-11-03T00:00:00Z', windowMinutes: 10080 },
      ],
    },
    {
      id: 'google-ai-pro-ultra2', name: 'ultra2@example.com', group: 'google-ai-pro', groupName: 'Custom',
      kind: 'quota', source: 'agy-usage', available: true, active: true, active3p: false, updatedAt: '2026-10-29T04:49:21Z',
      windows: [
        { label: '5時間', remaining: 100, resetsAt: '2026-10-29T09:00:00Z', windowMinutes: 300 },
        { label: '週間', remaining: 88, resetsAt: '2026-11-02T00:00:00Z', windowMinutes: 10080 },
      ],
      thirdPartyWindows: [
        { id: '3p-5h', label: 'Claude (3p) 5h', remaining: 75, resetsAt: null, windowMinutes: 300 },
      ],
    },
    // Invalid peer suffixes must be ignored cleanly.
    { id: 'google-ai-pro-ultra1', kind: 'quota', source: 'agy-usage', available: true, updatedAt: '2026-10-29T04:49:20Z', windows: [{ label: '週間', remaining: 10, windowMinutes: 10080 }] },
    { id: 'google-ai-pro-ultra02', kind: 'quota', source: 'agy-usage', available: true, updatedAt: '2026-10-29T04:49:20Z', windows: [{ label: '週間', remaining: 10, windowMinutes: 10080 }] },
  );
  const api = await bridgeWithFeed(payload);
  t.after(() => api.close());
  const token = await api.token(usageRead.scopes);
  const res = await api.request('/v1/usage', { token });
  assert.equal(res.status, 200);
  const items = res.body.data.items;
  for (const item of items) assertItemShape(item, 'multi-ultra');

  const google = items.filter((item) => item.group === 'google-ai-pro');
  assert.deepEqual(google.map((item) => [item.id, item.label, item.groupName, item.availability, item.value, item.active]), [
    ['provider.google-ai-pro-ultra.quota', 'Google AI Ultra', 'Google AI', 'available', 40, false],
    ['provider.google-ai-pro-ultra2.quota', 'Google AI Ultra 2', 'Google AI', 'available', 88, true],
    ['provider.google-ai-pro-ultra3.quota', 'Google AI Ultra 3', 'Google AI', 'unavailable', null, false],
    ['provider.google-ai-pro-ultra10.quota', 'Google AI Ultra 10', 'Google AI', 'available', 55, false],
  ]);
  assert.equal(google[0].detail.active3p, true);
  assert.equal(google[0].detail.thirdPartyWindows.length, 2);
  assert.equal(google[1].detail.active3p, false);
  assert.deepEqual(google[1].detail.thirdPartyWindows, [
    { id: '3p-5h', label: 'Claude (3p) 5h', windowMinutes: 300, remainingPercent: 75, resetsAt: null },
  ]);
  assert.equal(google[2].nullReason, 'auth_required');
  assert.equal(google[2].detail, undefined);
  assert.equal(JSON.stringify(google).includes('@example.com'), false);
  assert.equal(items.some((i) => i.id.includes('ultra1.') || i.id.includes('ultra02.')), false);
  // Confirm business/ultra.mjs primary prefix does not match ultra2+.
  assert.equal(google[1].id.startsWith('provider.google-ai-pro-ultra.'), false);
});

test('single-Ultra HTTP feed stays backward compatible with no synthetic ultra2 row', async (t) => {
  const payload = feed();
  payload.providers.push({
    id: 'google-ai-pro-ultra', name: 'Google AI Ultra', group: 'google-ai-pro', groupName: 'Google AI',
    kind: 'quota', source: 'agy-usage', available: true, active: true, updatedAt: '2026-10-29T04:49:20Z',
    windows: [{ label: '週間', remaining: 91, resetsAt: '2026-11-02T00:00:00Z', windowMinutes: 10080 }],
  });
  const api = await bridgeWithFeed(payload);
  t.after(() => api.close());
  const token = await api.token(usageRead.scopes);
  const res = await api.request('/v1/usage', { token });
  assert.equal(res.status, 200);
  const google = res.body.data.items.filter((item) => item.group === 'google-ai-pro');
  assert.deepEqual(google.map((item) => item.id), ['provider.google-ai-pro-ultra.quota']);
});

test('pi-google pool status projects honest state, cooldowns, active sessions, and AGY fallback without secrets', async (t) => {
  const payload = feed();
  payload.providers.push({
    id: 'pi-google',
    name: 'Pi Google raw@example.com /Users/laa/secret',
    kind: 'status',
    source: 'pi-google-pool',
    available: true,
    updatedAt: '2026-10-29T04:49:20Z',
    freshUntil: '2026-10-29T04:59:20Z',
    poolState: 'exhausted',
    reason: 'monthly_third_party_allowance_exhausted',
    activeAccount: null,
    fallbackProvider: 'antigravity',
    fallbackActive: true,
    fallbackAvailable: true,
    activeTotal: 0,
    maxConcurrent: 6,
    concurrencyCap: 0,
    perAccountCap: 3,
    availableSlots: 0,
    resetsAt: '2026-11-01T08:00:00Z',
    meterAvailable: false,
    accounts: [
      {
        id: 'ultra',
        label: 'owner@example.com',
        dir: '/Users/laa/.local/share/laa-work/pi/agent-google',
        state: 'exhausted',
        signedIn: true,
        ready: false,
        activeSessions: 0,
        perAccountCap: 3,
        cooldownUntil: '2026-11-01T08:00:00Z',
        cooldownKind: 'quota_exhausted',
        cooldownReason: 'monthly_third_party_allowance_exhausted',
      },
      {
        id: 'ultra2',
        label: 'second@example.com',
        state: 'exhausted',
        signedIn: true,
        ready: false,
        activeSessions: 0,
        perAccountCap: 3,
        cooldownUntil: '2026-11-01T08:00:00Z',
        cooldownKind: 'quota_exhausted',
        cooldownReason: 'monthly_third_party_allowance_exhausted',
      },
    ],
  });
  const api = await bridgeWithFeed(payload);
  t.after(() => api.close());
  const token = await api.token(usageRead.scopes);
  const res = await api.request('/v1/usage', { token });
  assert.equal(res.status, 200);
  const item = res.body.data.items.find((row) => row.id === 'provider.pi-google.status');
  assert.ok(item);
  assertItemShape(item, 'pi-google');
  assert.equal(item.kind, 'status');
  assert.equal(item.label, 'Pi Google');
  assert.equal(item.unit, 'count');
  assert.equal(item.value, 0);
  assert.equal(item.availability, 'available');
  assert.equal(item.detail.sourceKind, 'pi-google-pool');
  assert.equal(item.detail.status, 'exhausted');
  assert.equal(item.detail.reasonCode, 'monthly_third_party_allowance_exhausted');
  assert.equal(item.detail.fallbackActive, true);
  assert.equal(item.detail.fallbackProvider, 'antigravity');
  assert.equal(item.detail.fallbackAvailable, true);
  assert.equal(item.detail.meterAvailable, false);
  assert.equal(item.detail.resetsAt, '2026-11-01T08:00:00Z');
  assert.deepEqual(
    item.detail.accounts.map((a) => [a.id, a.label, a.state, a.activeSessions, a.perAccountCap]),
    [
      ['ultra', 'AI Ultra', 'exhausted', 0, 3],
      ['ultra2', 'AI Ultra 2', 'exhausted', 0, 3],
    ],
  );
  const raw = JSON.stringify(item);
  assert.equal(raw.includes('@example.com'), false);
  assert.equal(raw.includes('/Users/'), false);
});

test('pi-google pool status rejects invalid poolState as unavailable without leaking fields', async (t) => {
  const payload = feed();
  payload.providers.push({
    id: 'pi-google',
    kind: 'status',
    source: 'pi-google-pool',
    available: true,
    updatedAt: '2026-10-29T04:49:20Z',
    poolState: 'bogus_state',
  });
  const api = await bridgeWithFeed(payload);
  t.after(() => api.close());
  const token = await api.token(usageRead.scopes);
  const res = await api.request('/v1/usage', { token });
  assert.equal(res.status, 200);
  const item = res.body.data.items.find((row) => row.id === 'provider.pi-google.status');
  assert.ok(item);
  assert.equal(item.availability, 'unavailable');
  assert.equal(item.value, null);
  assert.equal(item.nullReason, 'fetch_failed');
  assert.equal(item.detail, undefined);
});

test('Grok Bot and Build share one weekly meter; cancelled OpenCode/DeepInfra stay absent', async (t) => {
  const payload = feed();
  payload.providers.push({
    id: 'deepinfra',
    name: 'DeepInfra',
    kind: 'balance',
    source: 'live',
    available: true,
    updatedAt: '2026-10-29T04:49:10Z',
    currency: 'USD',
    amount: 9.52,
    grantedAmount: 20.0,
    autoTopUp: false,
  });
  const resetsAt = '2026-10-29T06:18:07Z';
  payload.providers.push({ id: 'grok-bot', kind: 'quota', source: 'local', available: true,
    updatedAt: '2026-10-29T04:51:00Z', freshUntil: '2026-10-29T05:01:00Z',
    windows: [{ label: 'Weekly', remaining: 27.5, windowMinutes: 10080, resetsAt }] });
  const api = await bridgeWithFeed(payload);
  t.after(() => api.close());
  const token = await api.token(usageRead.scopes);
  const res = await api.request('/v1/usage', { token });
  assert.equal(res.status, 200);
  const { items } = res.body.data;
  const cancelled = (row) => /^provider\.(?:pi-)?(?:deepinfra|opencode)/.test(row.id);
  assert.equal(items.some(cancelled), false);
  const shared = items.filter(row => row.id === 'provider.grok-bot.quota');
  assert.equal(shared.length, 1);
  assertItemShape(shared[0], 'grok-bot');
  assert.equal(shared[0].value, 27.5);
  assert.equal(shared[0].detail.windows.length, 1);
  assert.equal(shared[0].detail.windows[0].resetsAt, resetsAt);

  const unavailablePayload = feed();
  unavailablePayload.providers.push({
    id: 'deepinfra',
    name: 'DeepInfra',
    kind: 'balance',
    available: false,
    reason: 'stale_snapshot',
  });
  const apiDown = await bridgeWithFeed(unavailablePayload);
  t.after(() => apiDown.close());
  const tokenDown = await apiDown.token(usageRead.scopes);
  const resDown = await apiDown.request('/v1/usage', { token: tokenDown });
  assert.equal(resDown.status, 200);
  assert.equal(resDown.body.data.items.some(cancelled), false);
});

test('ordinary GET /v1/usage is non-blocking SWR under a 2000ms retained probe; ?refresh=1 awaits bounded refresh', async (t) => {
  const { createUltra2Usage } = await import('../src/sessions/ultra2-usage.mjs');
  let clock = NOW;
  let calls = 0;
  const probeRow = (balance) => ({
    account: 'ultra2',
    live_usage: { active_assignments: 2, balance, usage_rate: 1.5 },
    concurrency_limit: 5,
  });
  const retainedUsage = createUltra2Usage({
    now: () => clock,
    read: async () => {
      calls++;
      if (calls === 1) {
        await new Promise((resolve) => setTimeout(resolve, 2000));
        return probeRow(1234.5);
      }
      if (calls === 2) {
        await new Promise((resolve) => setTimeout(resolve, 50));
        return probeRow(1500);
      }
      return { account: 'ultra2', live_usage: {} }; // invalid probe: no new sample
    },
  });
  const payload = feed();
  payload.providers.push({
    id: 'google-ai-ultra2-others',
    kind: 'benefits',
    source: 'benefits',
    meters: [{ key: 'colab', amount: 2000, unit: 'CU', fetchedAt: '2026-10-29T04:49:00Z', status: 'ok' }],
  });
  const api = await startBridge({ now: () => clock, usage: {
    fetcher: fetcherFor(payload), autoStaleMs: 20 * 60 * 1000, retainedUsage,
  } });
  t.after(() => api.close());
  const token = await api.token(usageRead.scopes);
  const colab = (res) => res.body.data.items.find((item) => item.id === 'provider.google-ai-ultra2-others.colab');

  // Two concurrent ordinary GETs return immediately while the 2000ms probe is pending.
  const started = Date.now();
  const [first, second] = await Promise.all([
    api.request('/v1/usage', { token }),
    api.request('/v1/usage', { token }),
  ]);
  const elapsed = Date.now() - started;
  assert.equal(first.status, 200);
  assert.equal(second.status, 200);
  assert.ok(elapsed < 100, `ordinary GET took ${elapsed}ms under a 2000ms probe`);
  assert.equal(calls, 1, 'exactly one single-flight background refresh');
  assert.equal(colab(first).value, 2000, 'no sample yet: daily feed value, never a fabricated 0');
  assert.equal(colab(first).observedAt, '2026-10-29T04:49:00Z');

  // The background probe completes; the next ordinary GET serves the updated sample.
  await new Promise((resolve) => setTimeout(resolve, 2100));
  const updated = await api.request('/v1/usage', { token });
  assert.equal(updated.status, 200);
  assert.equal(colab(updated).value, 1234.5);
  assert.equal(colab(updated).observedAt, new Date(NOW).toISOString());
  assert.equal(calls, 1, 'a fresh sample does not re-probe');

  // Explicit Sync (?refresh=1) past the cooldown awaits the bounded refresh.
  clock = NOW + 31_000;
  const syncStarted = Date.now();
  const sync = await api.request('/v1/usage?refresh=1', { token });
  const syncElapsed = Date.now() - syncStarted;
  assert.equal(sync.status, 200);
  assert.ok(syncElapsed >= 40, `?refresh=1 must await the probe (took ${syncElapsed}ms)`);
  assert.equal(calls, 2);
  assert.equal(colab(sync).value, 1500);
  assert.equal(colab(sync).observedAt, new Date(NOW + 31_000).toISOString());

  // A failed probe keeps the last valid sample with its honest observedAt, never 0.
  clock = NOW + 62_000;
  const failed = await api.request('/v1/usage?refresh=1', { token });
  assert.equal(failed.status, 200);
  assert.equal(calls, 3);
  assert.equal(colab(failed).value, 1500);
  assert.equal(colab(failed).observedAt, new Date(NOW + 31_000).toISOString());
});
