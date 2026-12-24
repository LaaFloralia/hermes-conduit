import assert from 'node:assert/strict';
import test from 'node:test';
import { startBridge } from './helpers.mjs';

function example() {
  const total = { first: '2026-09-30', input: 80, output: 20, cacheRead: 25, cacheWrite: null,
    reasoning: 3, total: 100, display: '100トークン', identity: 'private' };
  const group = { total, providers: { claude: null, gpt: total, googlePro: null, googleUltra: null } };
  return { status: 'ready', timezone: 'Asia/Tokyo', stale: false, asOf: 1790790000,
    ...group, periods: { week: [], month: [], year: [{ start: '2026-01-01', ...group }] },
    unplaced: { week: 100, month: 100, year: 0 }, coverage: ['observed', 'tier', 'private'] };
}

test('history requires usage:read, keeps the live feed separate and projects only display fields', async t => {
  let reads = 0;
  let source = example();
  const api = await startBridge({ usage: { fetcher: async url => {
    if (new URL(url).search !== '?history=1') return new Response('{}');
    reads++;
    return new Response(JSON.stringify(source));
  } } });
  t.after(() => api.close());
  const route = '/v1/usage/history';
  assert.equal((await api.request(route)).status, 401);
  assert.equal((await api.request(route, { token: await api.token(['tasks:read']) })).status, 403);
  assert.equal(reads, 0);
  const token = await api.token(['usage:read']);
  const res = await api.request(`${route}?refresh=1`, { token });
  assert.equal(res.status, 200);
  assert.equal(res.headers.get('cache-control'), 'no-store');
  assert.equal(res.body.data.providers[1].usage.total, 100);
  assert.equal(res.body.data.providers[0].usage, null);
  assert.equal(res.body.data.providers.length, 10);
  assert.ok(res.body.data.providers.some(p => p.id === 'googleOther' && p.usage === null));
  assert.ok(!JSON.stringify(res.body).includes('private'));
  assert.equal(reads, 1);
  source.unplaced.month = 50;
  assert.deepEqual((await api.request(route, { token })).body.data, { status: 'unavailable' });
  source = example();
  Object.assign(source.total, { input: null, output: null, cacheRead: null, reasoning: null, totalOnly: 100 });
  const unsplit = (await api.request(route, { token })).body.data.total;
  assert.equal(unsplit.totalOnly, 100);
  assert.equal(unsplit.input, null);
  source = { status: 'building' };
  assert.deepEqual((await api.request(route, { token })).body.data, { status: 'building' });
  source = example(); source.total.reasoning = 21;
  assert.deepEqual((await api.request(route, { token })).body.data, { status: 'unavailable' });
});
