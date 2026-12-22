import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, statSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createPaymentService, inferIconKey, inferCategory, isHiddenCancellingPayment } from '../src/payments.mjs';
import { startBridge } from './helpers.mjs';

const dirFor = (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-payments-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
};

const sampleLedger = async () => ({
  ratesDate: '2026-12-03',
  contracts: [
    {
      id: 'contract:cloudflare',
      name: 'Cloudflare',
      plan: 'Workers Paid',
      status: 'active',
      amount: 5,
      currency: 'USD',
      cadence: 'monthly',
      monthlyYen: 800,
      next: { kind: 'date', date: '2026-12-11' },
      attention: [],
    },
    {
      id: 'contract:onepassword',
      name: '1Password',
      plan: 'Individual Annual',
      status: 'active',
      amount: 39.5,
      currency: 'USD',
      cadence: 'yearly',
      monthlyYen: 527,
      next: { kind: 'date', date: '2027-04-12' },
      attention: [],
    },
    {
      id: 'contract:free:github',
      name: 'GitHub',
      plan: 'Free',
      status: 'active',
      amount: 0,
      currency: 'JPY',
      cadence: 'free',
      monthlyYen: 0,
      next: { kind: 'unknown' },
      attention: [],
    },
    {
      id: 'contract:claude-subscription',
      name: 'Claude（Ultra）',
      plan: 'Ultra',
      status: 'active',
      amount: null,
      currency: 'USD',
      cadence: 'monthly',
      monthlyYen: null,
      next: { kind: 'monthly' },
      attention: ['金額が未確認'],
    },
  ],
});

test('payments: merges read-only ledger contracts with personal recurring payments and overrides', async (t) => {
  const dir = dirFor(t);
  const service = createPaymentService({
    dir,
    now: () => Date.parse('2026-12-05T00:00:00Z'),
    readLedgerContracts: sampleLedger,
  });

  // Initial list excludes free/usage contracts and normalizes ledger billing days.
  const first = await service.list({ month: '2026-12' });
  assert.equal(first.month, '2026-12');
  assert.equal(first.ratesDate, '2026-12-03');
  assert.equal(first.items.length, 3);
  const cf = first.items.find((i) => i.id === 'contract:cloudflare');
  assert.equal(cf.source, 'ledger');
  assert.equal(cf.editable, false);
  assert.equal(cf.billingDay, 11);
  assert.equal(cf.iconKey, 'cloudflare');
  assert.equal(cf.billingYen, 800);
  const op = first.items.find((i) => i.id === 'contract:onepassword');
  assert.equal(op.billingMonth, 4);
  assert.equal(op.billingDay, 12);

  // Create personal recurring payment.
  const created = await service.create({
    body: {
      name: 'YouTube Premium',
      plan: '個人',
      amount: 1280,
      currency: 'JPY',
      cadence: 'monthly',
      billingDay: 6,
      note: 'カード自動引き落とし',
    },
  });
  assert.equal(created.source, 'personal');
  assert.equal(created.editable, true);
  assert.equal(created.iconKey, 'youtube');
  assert.equal(created.category, 'media');
  assert.equal(created.billingYen, 1280);
  assert.equal(statSync(service.file).mode & 0o777, 0o600);

  // Assign billingDay + amount override to ledger contract without mutating inventory.yaml.
  const patchedLedger = await service.update({
    id: 'contract:claude-subscription',
    body: { billingDay: 10, amount: 200, currency: 'USD', month: '2026-12', paid: true },
  });
  assert.equal(patchedLedger.billingDay, 10);
  assert.equal(patchedLedger.amount, 200);
  assert.ok(patchedLedger.billingYen > 25000);

  // Ledger items cannot be deleted.
  assert.throws(() => service.remove({ id: 'contract:cloudflare' }), (e) => e.status === 403 && e.code === 'ledger_read_only');

  // Reload from disk verifies persistence.
  const reloaded = createPaymentService({
    dir,
    now: () => Date.parse('2026-12-05T00:00:00Z'),
    readLedgerContracts: sampleLedger,
  });
  const after = await reloaded.list({ month: '2026-12' });
  assert.equal(after.items.length, 4);
  assert.equal(after.paidOverrides['contract:claude-subscription|2026-12'], true);
  assert.equal(after.items.find((i) => i.id === 'contract:claude-subscription').billingDay, 10);

  // Delete personal item cleans up paid override too.
  await reloaded.update({ id: created.id, body: { month: '2026-12', paid: true } });
  const removed = reloaded.remove({ id: created.id });
  assert.equal(removed.deleted, true);
  const finalList = await reloaded.list({ month: '2026-12' });
  assert.equal(finalList.items.length, 3);
  assert.equal(finalList.paidOverrides[`${created.id}|2026-12`], undefined);
});

test('payments: icon & category inference', () => {
  assert.equal(inferIconKey('', 'Spotify Duo'), 'spotify');
  assert.equal(inferIconKey('', 'X Premium'), 'x');
  assert.equal(inferIconKey('', 'GitHub Pro'), 'github');
  assert.equal(inferCategory('', 'ソフトバンク光'), 'telecom');
  assert.equal(inferCategory('', 'TradingView Plus'), 'finance');
});

test('payments: hides cancelling-this-month services and non-renewing contracts', async (t) => {
  assert.equal(isHiddenCancellingPayment({ id: 'contract:devin', name: 'Devin Pro' }), true);
  assert.equal(isHiddenCancellingPayment({ id: 'contract:opencode-free', name: 'OpenCode Go' }), false);
  assert.equal(isHiddenCancellingPayment({ id: 'pay_1', name: 'Framer F1' }), true);
  assert.equal(isHiddenCancellingPayment({ id: 'contract:cloudflare', name: 'Cloudflare', autoRenew: false }), true);
  assert.equal(isHiddenCancellingPayment({ id: 'contract:cloudflare:laa-inc-registrar', name: 'laa-inc.com', autoRenew: true }), false);

  const dir = dirFor(t);
  const service = createPaymentService({
    dir,
    now: () => Date.parse('2026-12-05T00:00:00Z'),
    readLedgerContracts: async () => ({
      ratesDate: '2026-12-05',
      contracts: [
        { id: 'contract:devin', name: 'Devin Pro', plan: 'Devin Pro', status: 'active', cadence: 'monthly', autoRenew: false, amount: 20, currency: 'USD' },
        { id: 'contract:opencode-free', name: 'OpenCode Go', plan: 'Go monthly', status: 'active', cadence: 'monthly', amount: 10, currency: 'USD' },
        { id: 'contract:cloudflare', name: 'Cloudflare', plan: 'Workers Paidは解約済み', status: 'active', cadence: 'monthly', autoRenew: false, amount: 5, currency: 'USD' },
        { id: 'contract:cloudflare:laa-inc-registrar', name: 'laa-inc.com', plan: 'Registrar', status: 'active', cadence: 'yearly', autoRenew: true, amount: 10.46, currency: 'USD', next: { kind: 'date', date: '2028-03-28' } },
        { id: 'contract:claude-subscription', name: 'Claude（Ultra）', plan: 'Ultra', status: 'active', cadence: 'monthly', autoRenew: true, amount: 220, currency: 'USD' },
      ],
    }),
  });

  await service.create({ body: { name: 'Framer F1', amount: 20, currency: 'USD', cadence: 'monthly', billingDay: 15 } });
  await service.create({ body: { name: 'YouTube Premium', amount: 1280, currency: 'JPY', cadence: 'monthly', billingDay: 6 } });

  const list = await service.list({ month: '2026-12' });
  const idsAndNames = list.items.map((i) => `${i.id}:${i.name}`);
  assert.equal(list.items.some((i) => /devin|framer/i.test(`${i.id} ${i.name}`)), false, `Unexpected hidden item in ${idsAndNames}`);
  assert.equal(list.items.some((i) => i.id === 'contract:opencode-free' && i.name === 'OpenCode Go'), true, `Expected OpenCode Go in ${idsAndNames}`);
  assert.equal(list.items.some((i) => i.id === 'contract:cloudflare'), false);
  assert.equal(list.items.some((i) => i.id === 'contract:cloudflare:laa-inc-registrar'), true);
  assert.equal(list.items.some((i) => i.id === 'contract:claude-subscription'), true);
  assert.equal(list.items.some((i) => i.name === 'YouTube Premium'), true);
});

test('payments API: scopes, CRUD, paid toggle, and persistence across HTTP', async (t) => {
  const bridge = await startBridge({ payments: { readLedgerContracts: sampleLedger } });
  t.after(() => bridge.close());
  const token = await bridge.token();
  assert.equal((await bridge.request('/v1/payments')).status, 401);

  const getRes = await bridge.request('/v1/payments?month=2026-12', { token });
  assert.equal(getRes.status, 200);
  assert.equal(getRes.body.data.items.length, 3);

  const postRes = await bridge.request('/v1/payments', {
    method: 'POST',
    token,
    body: { name: 'Spotify', amount: 980, currency: 'JPY', cadence: 'monthly', billingDay: 28 },
  });
  assert.equal(postRes.status, 201);
  const payId = postRes.body.data.id;
  assert.equal(postRes.body.data.iconKey, 'spotify');

  const patchPaid = await bridge.request(`/v1/payments/${encodeURIComponent(payId)}`, {
    method: 'PATCH',
    token,
    body: { month: '2026-12', paid: true },
  });
  assert.equal(patchPaid.status, 200);
  assert.equal(patchPaid.body.data.paid, true);

  const readOnly = await bridge.token(['tasks:read']);
  assert.equal((await bridge.request('/v1/payments', { method: 'POST', token: readOnly, body: { name: 'X' } })).status, 403);
  assert.equal((await bridge.request(`/v1/payments/${encodeURIComponent('contract:cloudflare')}`, { method: 'DELETE', token })).status, 403);
  assert.equal((await bridge.request(`/v1/payments/${encodeURIComponent(payId)}`, { method: 'DELETE', token })).status, 200);
});

test('payments: coalesces concurrent ledger reads, recovers quickly after transient error, and SWR refreshes stale ledger', async (t) => {
  const dir = dirFor(t);
  let clock = Date.parse('2026-12-17T00:00:00Z');
  let reads = 0;
  let shouldFail = false;
  let releasePending = null;

  const service = createPaymentService({
    dir,
    now: () => clock,
    readLedgerContracts: async () => {
      reads += 1;
      if (releasePending) {
        const gate = releasePending;
        releasePending = null;
        await gate;
      }
      if (shouldFail) throw new Error('temporary ledger timeout');
      return {
        ratesDate: `2026-12-17-r${reads}`,
        contracts: [
          {
            id: 'contract:cloudflare',
            name: 'Cloudflare',
            plan: 'Workers Paid',
            status: 'active',
            amount: 5,
            currency: 'USD',
            cadence: 'monthly',
            monthlyYen: 800,
            next: { kind: 'date', date: '2026-12-11' },
            attention: [],
          },
        ],
      };
    },
  });

  // 1) Concurrent cold calls coalesce into one reader invocation.
  let resolveGate;
  releasePending = new Promise((resolve) => { resolveGate = resolve; });
  const p1 = service.list({ month: '2026-12' });
  const p2 = service.list({ month: '2026-12' });
  resolveGate();
  const [r1, r2] = await Promise.all([p1, p2]);
  assert.equal(reads, 1);
  assert.equal(r1.ratesDate, '2026-12-17-r1');
  assert.equal(r2.ratesDate, '2026-12-17-r1');

  // 2) Past 5-minute TTL, SWR serves cached snapshot immediately and triggers background refresh.
  clock += 5 * 60 * 1000 + 1000;
  const staleHit = await service.list({ month: '2026-12' });
  assert.equal(staleHit.ratesDate, '2026-12-17-r1');
  await new Promise((resolve) => setTimeout(resolve, 10));
  assert.equal(reads, 2);
  const refreshed = await service.list({ month: '2026-12' });
  assert.equal(refreshed.ratesDate, '2026-12-17-r2');

  // 3) Transient error on a fresh service retries after short 15s backoff rather than 5 min.
  const dir2 = dirFor(t);
  let errClock = Date.parse('2026-12-17T00:00:00Z');
  let errReads = 0;
  const flaky = createPaymentService({
    dir: dir2,
    now: () => errClock,
    readLedgerContracts: async () => {
      errReads += 1;
      if (errReads === 1) throw new Error('offline');
      return sampleLedger();
    },
  });
  const firstFail = await flaky.list({ month: '2026-12' });
  assert.equal(firstFail.ledgerError, 'ledger_unavailable');
  assert.equal(errReads, 1);
  errClock += 10_000;
  await flaky.list({ month: '2026-12' });
  assert.equal(errReads, 1);
  errClock += 6_000; // 16s total -> retries and recovers
  const recovered = await flaky.list({ month: '2026-12' });
  assert.equal(errReads, 2);
  assert.equal(recovered.ledgerError, null);
  assert.equal(recovered.items.length, 3);
});

test('ChatGPT preserves December invoice and prices January onward from the scheduled USD rate', async t => {
  const contract = { id: 'contract:chatgpt', name: 'ChatGPT Pro（20x）', amount: 30000, currency: 'JPY',
    monthlyYen: 30000, cadence: 'monthly', next: { date: '2027-01-12' },
    renewalPrice: { effectiveDate: '2027-01-12', amount: 100, currency: 'USD' } };
  const api = createPaymentService({ dir: dirFor(t), readLedgerContracts: async () => ({ contracts: [contract] }) });
  for (const month of ['2027-01', '2027-02', '2026-12']) {
    const { items: [item], usdJpyRate } = await api.list({ month });
    assert.equal(item.billingDay, 12);
    const { effectiveMonth, before, after } = item.priceChange;
    assert.equal(effectiveMonth, '2027-01');
    assert.equal(before.billingYen, 30000);
    assert.equal(before.currency, 'JPY');
    assert.equal(after.amount, 100);
    assert.equal(after.billingYen, Math.round(100 * usdJpyRate));
    assert.equal(after.currency, 'USD');
    assert.equal(after.note, '');
    if (month === '2026-12') {
      assert.equal(item.billingYen, 30000);
      assert.match(item.note, /100 USD/);
    } else {
      assert.equal(item.amount, 100);
      assert.equal(item.currency, 'USD');
      assert.equal(item.monthlyYen, Math.round(100 * usdJpyRate));
      assert.equal(item.name, 'ChatGPT Pro');
    }
  }
  const updated = await api.update({ id: contract.id, body: { billingDay: 10 } });
  assert.equal(updated.billingDay, 10);
  assert.equal(updated.priceChange.after.amount, 100);
  assert.equal(updated.priceChange.before.billingYen, 30000);
});
