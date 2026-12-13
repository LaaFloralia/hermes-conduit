import assert from 'node:assert/strict';
import test from 'node:test';
import { colabItem, createColabUsage } from '../src/usage/colab.mjs';
import { usageRoutes } from '../src/routes/usage.mjs';

const ready = { available: true, originConnected: true, expiresInMs: 5_000, state: 'ready', model: 'haru-122b', gpu: 'A100', account: 'ultra2', monthCU: 17.5, monthlyCapCU: 3800 };
test('usage never projects voice metadata or guesses connection from local state', () => {
  for (const state of ['stopped', 'starting', 'ready', 'expired', 'cu_cap', 'failed']) {
    const item = colabItem({ ...ready, state, model: 'PRIVATE', account: 'PRIVATE', token: 'PRIVATE', clientConnected: true }, 0);
    assert.equal(item.value, Number(state === 'ready'));
    assert.equal(item.detail.status, state);
    assert.equal(item.detail.monthCU, 17.5);
    assert.equal(item.detail.gpu, ['starting', 'ready'].includes(state) ? 'A100' : null);
    assert.doesNotMatch(JSON.stringify(item), /PRIVATE|clientConnected/);
  }
  for (const changes of [{ expiresInMs: 0 }, { originConnected: false }, { state: 'unknown' }, { available: false }]) {
    assert.equal(colabItem({ ...ready, ...changes }, 0).value, null);
  }
  assert.equal(colabItem({state:'stopped', usageState:'failed'}, 0).detail.status, 'failed');
});

test('single flight, immediate GET during refresh, expiry and failures', async t => {
  let at = 0, calls = 0, resolve;
  const source = createColabUsage({ status: () => { calls++; return new Promise(done => { resolve = done; }); } }, () => at);
  t.after(source.close);
  assert.equal(source.read().value, null);
  const done = Promise.all([source.refresh(), source.refresh()]);
  await Promise.resolve();
  assert.equal(calls, 1);
  resolve(ready);
  await done;
  assert.equal(source.read().value, 1);
  at += 5_000;
  assert.equal(source.read().value, null);
  const failed = source.refresh();
  await Promise.resolve();
  resolve(Promise.reject(new Error('PRIVATE')));
  await failed;
  assert.equal(source.read().value, null);
});

test('usage:read Sync returns the Haru row even when the proxy is offline', async t => {
  const [route] = usageRoutes({ haruAdapter: { status: async () => ready },
    fetcher: async () => { throw Error('offline'); }, registerCleanup: fn => t.after(fn),
    capacitySource: { read: () => [], close() {} }, collectMacBook: false });
  assert.equal(route.scope, 'usage:read');
  const { data } = await route.handler({ req: { url: '/v1/usage?refresh=1' } });
  const row = data.items.find(item => item.id === 'provider.colab.status');
  assert.equal(row.detail.activeAccount, 'ultra2');
  assert.equal(row.detail.haruModel, 'haru-122b');
});
