import test from 'node:test';
import assert from 'node:assert/strict';
import { createUltra2Usage } from '../src/sessions/ultra2-usage.mjs';

test('Ultra 2 usage shares a read, strips private fields, expires and never substitutes Ultra 1', async () => {
  let clock = 0, count = 0;
  const row = { account: 'ultra2', live_usage: { active_assignments: 3, balance: 2342.71, usage_rate: 1.84 },
    concurrency_limit: 5, ledger_path: 'private' };
  const usage = createUltra2Usage({ now: () => clock, read: async () => { count++; return row; } });
  const expected = { active: 3, limit: 5, balance: 2342.71, rate: 1.84, observedAt: 0 };
  assert.deepEqual(await Promise.all([usage(), usage()]), [expected, expected]);
  assert.equal(count, 1);
  row.account = 'ultra1';
  clock = 30_000;
  assert.deepEqual(await usage(), expected);
  clock = 61_000;
  assert.equal(await usage(), null);
  const missing = createUltra2Usage({ read: async () => ({ ...row, account: 'ultra2', live_usage: {} }) });
  assert.equal(await missing(), null);
  assert.equal(await createUltra2Usage({ read: async () => { throw Error(); } })(), null);
});

test('Usage overlays only older retained Colab CU; daily data survives a missed probe', async () => {
  const { applyUltra2Usage } = await import('../src/routes/usage.mjs');
  const sample = { balance: 2336.2, observedAt: 10000 };
  const rows = ['ultra', 'ultra2', 'ultra3'].map(id => ({
    id: 'provider.google-ai-' + id + '-others.colab', kind: 'balance', unit: 'count', value: 2366,
    detail: { sourceKind: 'daily', creditUnit: 'CU', grantedAmount: 4000 }, observedAt: new Date(5000).toISOString(),
  }));
  const initial = structuredClone(rows);
  applyUltra2Usage(rows, null);
  assert.deepEqual(rows, initial);
  applyUltra2Usage(rows, sample);
  assert.deepEqual(rows.map(r => r.value), [2366, 2336.2, 2366]);
  assert.equal(rows[1].detail.grantedAmount, 4000);
  assert.equal(rows[1].detail.creditUnit, 'CU');
  assert.equal(rows[1].observedAt, new Date(10000).toISOString());
  applyUltra2Usage(rows, { balance: 100, observedAt: 6000 });
  assert.equal(rows[1].value, 2336.2);
});
