import test from 'node:test';
import assert from 'node:assert/strict';
import { createUltra2Usage, ULTRA2_FRESH_MS, ULTRA2_STALE_MAX_MS } from '../src/sessions/ultra2-usage.mjs';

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
  // Past the fresh window the last valid sample is still served (SWR) with its
  // honest observedAt, and expires to null only past the stale bound.
  clock = ULTRA2_FRESH_MS + 1_000;
  assert.deepEqual(await usage({ waitMs: 0 }), expected);
  clock = ULTRA2_STALE_MAX_MS + 1;
  assert.equal(await usage({ waitMs: 0 }), null);
  const missing = createUltra2Usage({ read: async () => ({ ...row, account: 'ultra2', live_usage: {} }) });
  assert.equal(await missing(), null);
  assert.equal(await createUltra2Usage({ read: async () => { throw Error(); } })(), null);
});

test('ordinary read is non-blocking SWR: returns retained sample at once and refreshes single-flight', async () => {
  let clock = 0, count = 0;
  let release;
  const slow = new Promise((resolve) => { release = resolve; });
  const row = (balance) => ({ account: 'ultra2',
    live_usage: { active_assignments: 2, balance, usage_rate: 1.5 }, concurrency_limit: 5 });
  const usage = createUltra2Usage({ now: () => clock, read: async () => {
    count++;
    if (count === 1) return slow;
    return row(1500);
  } });

  // Cold read with waitMs 0 returns null immediately (never a fabricated 0)
  // while the single-flight probe is still pending.
  const started = Date.now();
  assert.equal(await usage({ waitMs: 0 }), null);
  assert.ok(Date.now() - started < 50, 'waitMs 0 must not wait for the probe');
  assert.equal(count, 1);
  // A second concurrent ordinary read joins the same probe.
  assert.equal(await usage({ waitMs: 0 }), null);
  assert.equal(count, 1, 'single-flight background refresh');

  release(row(1234.5));
  await new Promise((resolve) => setTimeout(resolve, 10));
  const expected = { active: 2, limit: 5, balance: 1234.5, rate: 1.5, observedAt: 0 };
  assert.deepEqual(await usage({ waitMs: 0 }), expected);
  assert.equal(count, 1, 'fresh sample does not re-probe');

  // Past the fresh window the retained sample is served immediately with its
  // honest observedAt while one background refresh runs.
  clock = ULTRA2_FRESH_MS + 1_000;
  const staleStarted = Date.now();
  assert.deepEqual(await usage({ waitMs: 0 }), expected);
  assert.ok(Date.now() - staleStarted < 50, 'stale SWR read must not wait');
  assert.equal(count, 2);
  await new Promise((resolve) => setTimeout(resolve, 10));
  assert.deepEqual(await usage({ waitMs: 0 }), { ...expected, balance: 1500, observedAt: clock });
  assert.equal(count, 2);
});

test('explicit wait is bounded by waitMs and a failed probe never fabricates 0', async () => {
  let clock = 0;
  const never = createUltra2Usage({ now: () => clock, read: () => new Promise(() => {}) });
  const started = Date.now();
  assert.equal(await never({ waitMs: 50 }), null);
  const elapsed = Date.now() - started;
  assert.ok(elapsed >= 40 && elapsed < 500, `bounded wait took ${elapsed}ms`);

  // A probe that resolves within the budget is awaited and served.
  let release;
  const slow = new Promise((resolve) => { release = resolve; });
  const usage = createUltra2Usage({ now: () => clock, read: async () => slow });
  setTimeout(() => release({ account: 'ultra2',
    live_usage: { active_assignments: 1, balance: 42, usage_rate: 0.5 }, concurrency_limit: 5 }), 30);
  assert.deepEqual(await usage({ waitMs: 500 }),
    { active: 1, limit: 5, balance: 42, rate: 0.5, observedAt: 0 });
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
  applyUltra2Usage(rows, sample, 10000);
  assert.deepEqual(rows.map(r => r.value), [2366, 2336.2, 2366]);
  assert.equal(rows[1].detail.grantedAmount, 4000);
  assert.equal(rows[1].detail.creditUnit, 'CU');
  assert.equal(rows[1].observedAt, new Date(10000).toISOString());
  assert.equal(rows[1].stale, false);
  applyUltra2Usage(rows, { balance: 100, observedAt: 6000 });
  assert.equal(rows[1].value, 2336.2);
  // A stale retained sample keeps its honest observedAt and is marked stale.
  const staleRows = structuredClone(initial);
  applyUltra2Usage(staleRows, sample, 10000 + ULTRA2_FRESH_MS + 1);
  assert.equal(staleRows[1].value, 2336.2);
  assert.equal(staleRows[1].observedAt, new Date(10000).toISOString());
  assert.equal(staleRows[1].stale, true);
});
