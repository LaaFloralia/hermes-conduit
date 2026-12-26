// Unit tests for the two usage sources: the CodexBar feed projection and the
// in-process host sampler (ROADMAP 09, docs/laa/USAGE.md §4).
//
// These cover the rules the route tests only touch through one happy path:
// which reading wins when a provider has several windows, how expiry and
// staleness are decided, how a text field from a source is sanitised, and how
// the 10-second sample cache behaves.

import assert from 'node:assert/strict';
import { mkdtempSync, writeFileSync } from 'node:fs';
import { readFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import {
  createHostSampler,
  readDiskStatus,
  unavailableCpu,
  unavailableMemory,
} from '../src/usage/host.mjs';
import { UsageFeedError, unavailableUsageItems, usageItemsFromFeed } from '../src/usage/proxy.mjs';

const NOW = Date.parse('2026-10-29T05:00:00Z');
const FIXTURE_DIR = new URL('../../docs/laa/fixtures/usage/', import.meta.url);

function projection(providers, { now = NOW, autoStaleMs = 20 * 60 * 1000 } = {}) {
  return usageItemsFromFeed(
    { version: 1, fetchedAt: '2026-10-29T04:59:00Z', providers },
    { now, autoStaleMs },
  );
}

function byId(items, id) {
  const item = items.find((candidate) => candidate.id === id);
  assert.ok(item, `${id} is missing`);
  return item;
}

test('the quota value is the window with the least remaining, extras included', () => {
  const items = projection([{
    id: 'claude',
    kind: 'quota',
    available: true,
    updatedAt: '2026-10-29T04:58:00Z',
    source: 'codexbar-cli',
    windows: [
      { label: '5時間', remaining: 84, resetsAt: '2026-10-29T09:04:59Z', windowMinutes: 300 },
      { label: 'Weekly', remaining: 77, resetsAt: '2026-11-01T23:59:59Z', windowMinutes: 10080 },
    ],
    extraWindows: [{ label: 'Monthly', remaining: 41, resetsAt: '2026-11-25T08:42:44Z' }],
  }]);
  const item = byId(items, 'provider.claude.quota');
  assert.equal(item.value, 41);
  assert.equal(item.unit, 'percent');
  assert.equal(item.detail.windows.length, 3);
  assert.equal(item.expired, false);
});

test('a passed reset removes the entire quota value', () => {
  const item = byId(projection([{ id: 'claude', available: true, updatedAt: '2026-10-29T04:58:00Z',
    windows: [{ label: 'Session', remaining: 62, resetsAt: '2026-10-29T04:00:00Z' }] }]), 'provider.claude.quota');
  assert.equal(item.availability, 'unavailable');
  assert.equal(item.value, null);
  assert.equal(item.detail, undefined);
});

test('a provider without windows is unavailable instead of zero', () => {
  const items = projection([{ id: 'claude', kind: 'quota', available: true, updatedAt: '2026-10-29T04:58:00Z' }]);
  const item = byId(items, 'provider.claude.quota');
  assert.equal(item.availability, 'unavailable');
  assert.equal(item.value, null);
  assert.equal(item.nullReason, 'fetch_failed');
});

test('an invalid or excessive quota window cannot hide a potentially binding limit', () => {
  const good = { label: 'Weekly', remaining: 80, resetsAt: null };
  for (const bad of [null, {}, { label: 'Session', remaining: -1 }, { label: 'Session', remaining: 101 }]) {
    const item = byId(projection([{ id: 'claude', available: true, updatedAt: '2026-10-29T04:58:00Z',
      windows: [bad, good] }]), 'provider.claude.quota');
    assert.equal(item.availability, 'unavailable');
    assert.equal(item.value, null);
    assert.equal(item.nullReason, 'fetch_failed');
  }
  const overflow = byId(projection([{ id: 'claude', available: true, updatedAt: '2026-10-29T04:58:00Z',
    windows: Array(33).fill(good) }]), 'provider.claude.quota');
  assert.equal(overflow.availability, 'unavailable');
  const extras = byId(projection([{ id: 'claude', available: true, updatedAt: '2026-10-29T04:58:00Z',
    windows: Array(32).fill(good), extraWindows: [{ label: 'Session', remaining: 0, resetsAt: null }] }]), 'provider.claude.quota');
  assert.equal(extras.value, 0);
});

test('a live zero balance is real; retired providers are ignored', () => {
  const items = projection([
    { id: 'refuseless', source: 'live', available: true, updatedAt: '2026-10-29T04:58:00Z', currency: 'USD', amount: 0 },
    { id: 'deepseek', source: 'live', available: true, updatedAt: '2026-10-29T04:58:00Z', currency: 'USD', amount: 0 },
    { id: 'liquid', kind: 'usage', source: 'local', available: true, updatedAt: '2026-10-29T04:58:00Z' },
    { id: 'fal', source: 'live', available: true, updatedAt: '2026-10-29T04:58:00Z', amount: 42 },
    { id: 'retired-provider', source: 'live', available: true, updatedAt: '2026-10-29T04:58:00Z', currency: 'USD', amount: 43 },
    { id: 'jev', source: 'live', available: true, updatedAt: '2026-10-29T04:58:00Z', currency: 'USD', amount: 45 },
    { id: 'google-cloud', source: 'live', available: true, updatedAt: '2026-10-29T04:58:00Z', amount: 46 },
    { id: 'google-flow', source: 'live', available: true, updatedAt: '2026-10-29T04:58:00Z', remaining: 47 },
    { id: 'gemini', source: 'verified', available: true, updatedAt: '2026-10-29T04:58:00Z', amount: 44 },
  ]);
  assert.equal(byId(items, 'provider.refuseless.balance').value, 0);
  assert.equal(byId(items, 'provider.refuseless.balance').availability, 'available');
  // DeepSeek API and Liquid AI left Usage on 2026-11-29; an unknown row is skipped the same way.
  for (const id of ['gemini', 'fal', 'jev', 'google-cloud', 'google-flow', 'deepseek', 'retired-provider', 'liquid']) {
    assert.equal(items.some(item => item.id.startsWith(`provider.${id}.`)), false);
  }
});

test('expired and manually verified balances do not return numeric details', () => {
  const expired = byId(projection([
    { id: 'refuseless', source: 'live', available: true, updatedAt: '2026-10-29T04:58:00Z', currency: 'USD', amount: 5,
      components: [{ kind: 'monthly', amount: 5, expiresOnUtc: '2026-10-26' }] },
  ]), 'provider.refuseless.balance');
  const items = projection([
    { id: 'refuseless', source: 'verified', available: true, updatedAt: '2026-10-29T04:58:00Z', currency: 'USD', amount: 8 },
  ]);
  for (const item of [expired, byId(items, 'provider.refuseless.balance')]) {
    assert.equal(item.value, null);
    assert.equal(item.detail, undefined);
  }
  assert.equal(byId(items, 'provider.refuseless.balance').nullReason, 'not_auto');
});

test('verified and ten-minute-old live readings are unavailable', () => {
  const items = projection([
    { id: 'refuseless', source: 'verified', available: true, updatedAt: '2026-10-29T04:58:00Z', currency: 'USD', amount: 1 },
    { id: 'codex', available: true, updatedAt: '2026-10-29T04:50:00Z', windows: [{ label: 'Weekly', remaining: 48 }] },
  ]);
  for (const id of ['provider.refuseless.balance', 'provider.codex.quota']) {
    const item = byId(items, id);
    assert.equal(item.availability, 'unavailable');
    assert.equal(item.value, null);
    assert.equal(item.detail, undefined);
  }
});

test('removed Magnific feed rows are skipped completely from Usage projection', () => {
  const items = projection([
    { id: 'magnific', kind: 'unitCredits', source: 'verified', available: true, updatedAt: '2026-10-18T13:55:00Z', remaining: 179, renewsAt: null, monthlyGrantedAmount: 1000 },
  ]);
  assert.equal(items.some(item => item.id.startsWith('provider.magnific.')), false);
});

test('projection respects provider deadlines and separately ages quota extras', () => {
  const item = byId(projection([{ id: 'claude', source: 'live', available: true,
    updatedAt: '2026-10-29T04:51:00Z', freshUntil: '2026-10-29T05:00:30Z',
    windows: [{ label: 'Session', remaining: 0, resetsAt: '2026-10-29T06:00:00Z' }],
    extraWindows: [{ label: 'Session', remaining: 0, resetsAt: '2026-10-29T06:00:00Z' }],
    credits: { remaining: 0, updatedAt: '2026-10-29T04:52:00Z' },
    resetPasses: { available: true, remaining: 7, updatedAt: '2026-10-29T04:59:00Z' },
  }]), 'provider.claude.quota');
  assert.equal(item.detail.windows.length, 1);
  assert.equal(item.value, 0);
  assert.equal(item.detail.freshUntil, '2026-10-29T05:00:30.000Z');
  assert.equal(item.detail.credits.remaining, 0);
  assert.equal(item.detail.resetPasses, undefined);
  for (const changes of [{ updatedAt: null }, { updatedAt: '2026-10-29T05:02:01Z' },
                         { source: 'unknown' }, { freshUntil: '2026-10-29T05:00:00Z' },
                         { freshUntil: 'bad' }, { available: undefined }]) {
    const invalid = byId(projection([{ id: 'codex', source: 'live', available: true, updatedAt: '2026-10-29T04:59:00Z',
      windows: [{ label: 'Weekly', remaining: 24, resetsAt: null }], ...changes }]), 'provider.codex.quota');
    assert.equal(invalid.availability, 'unavailable');
    assert.equal(invalid.value, null);
    assert.equal(invalid.detail, undefined);
  }
  const oldCredits = byId(projection([{ id: 'codex', source: 'live', available: true, updatedAt: '2026-10-29T04:59:00Z',
    windows: [{ label: 'Weekly', remaining: 24 }], credits: { remaining: 8, updatedAt: '2026-10-29T04:50:00Z' } }]), 'provider.codex.quota');
  assert.equal(oldCredits.value, 24);
  assert.equal(oldCredits.detail.credits, undefined);
});

test('text from the feed is sanitised and never carries a credential or a path', () => {
  const items = projection([{
    id: 'claude',
    kind: 'quota',
    available: true,
    updatedAt: '2026-10-29T04:58:00Z',
    windows: [
      { label: 'Bearer sk-secret', remaining: 50, resetsAt: null },
      { label: '/Users/laa/secret', remaining: 60, resetsAt: null },
      { label: 'Session', remaining: 70, resetsAt: null },
    ],
  }]);
  const labels = byId(items, 'provider.claude.quota').detail.windows.map((window) => window.label);
  assert.deepEqual(labels, ['Window 1', 'Window 2', 'Session']);
});

test('an unknown provider id is ignored and a duplicate is rejected', () => {
  const items = projection([
    { id: 'clef', kind: 'status', available: true, updatedAt: '2026-10-29T04:58:00Z', value: '予備' },
    { id: 'refuseless', kind: 'balance', source: 'verified', available: true, updatedAt: '2026-10-29T04:00:00Z', currency: 'USD', amount: 0 },
  ]);
  assert.equal(items.some((item) => item.id.includes('clef')), false);
  assert.throws(() => projection([
    { id: 'refuseless', kind: 'balance', available: true, updatedAt: '2026-10-29T04:00:00Z', amount: 0 },
    { id: 'refuseless', kind: 'balance', available: true, updatedAt: '2026-10-29T04:00:00Z', amount: 0 },
  ]), UsageFeedError);
});

test('a feed more than 120 seconds in the future, missing time zone, or another version is rejected', () => {
  for (const fetchedAt of ['2026-10-29T05:02:01Z', '2026-10-29T04:59:00']) {
    assert.throws(() => usageItemsFromFeed({ version: 1, fetchedAt, providers: [] }, { now: NOW }), UsageFeedError);
  }
  assert.throws(() => usageItemsFromFeed({ version: 2, fetchedAt: '2026-10-29T04:59:00Z', providers: [] }, { now: NOW }), UsageFeedError);
});

test('future tolerance anchors expiration at receipt, and an older feed always expires', () => {
  const row = { id: 'claude', available: true, updatedAt: '2026-10-29T05:02:00Z',
    windows: [{ label: 'Session', remaining: 42, resetsAt: null }] };
  const feed = { version: 1, fetchedAt: row.updatedAt, providers: [row] };
  const fresh = byId(usageItemsFromFeed(feed, { now: NOW, receivedAt: NOW }), 'provider.claude.quota');
  assert.equal(fresh.value, 42);
  assert.equal(Date.parse(fresh.detail.freshUntil), NOW + 600_000);
  const aged = byId(usageItemsFromFeed(feed, { now: NOW + 600_000, receivedAt: NOW }), 'provider.claude.quota');
  assert.equal(aged.value, null);
  const future = { ...feed, providers: [{ ...row, updatedAt: '2026-10-29T05:02:01Z' }] };
  assert.equal(byId(usageItemsFromFeed(future, { now: NOW }), 'provider.claude.quota').value, null);
  assert.equal(byId(usageItemsFromFeed(future, { now: NOW + 2_000, receivedAt: NOW }), 'provider.claude.quota').value, null);
  const oldFeed = { ...feed, fetchedAt: '2026-10-29T04:50:00Z', providers: [{ ...row, updatedAt: '2026-10-29T05:00:00Z' }] };
  assert.equal(byId(usageItemsFromFeed(oldFeed, { now: NOW }), 'provider.claude.quota').value, null);
});

test('cost readings carry UTC periods and declared lag without inventing a watermark', () => {
  const base = { kind: 'cost', source: 'live', available: true, updatedAt: '2026-10-29T04:59:00Z',
    currency: 'USD', periodTimezone: 'UTC', todayAmount: 0, monthAmount: 1.25 };
  const items = projection([{ ...base, id: 'claude-api', sourceLag: 'typical-5m' }]);
  for (const id of ['claude-api']) {
    const today = byId(items, `provider.${id}.cost-today`);
    const month = byId(items, `provider.${id}.cost-month`);
    assert.equal(today.value, 0);
    assert.equal(month.value, 1.25);
    assert.equal(today.detail.periodTimezone, 'UTC');
    assert.equal(today.detail.reflectedThrough, undefined);
  }
  for (const changes of [{ sourceLag: null }, { periodTimezone: 'JST' }, { currency: 'JPY' }]) {
    const item = byId(projection([{ ...base, id: 'claude-api', sourceLag: 'typical-5m', ...changes }]), 'provider.claude-api.cost-today');
    assert.equal(item.value, null);
    assert.equal(item.nullReason, 'freshness_unknown');
  }
});

test('a missing todayAmount keeps the month amount and hides only today', () => {
  const base = { kind: 'cost', source: 'live', available: true, updatedAt: '2026-10-29T04:59:00Z',
    currency: 'USD', periodTimezone: 'UTC', monthAmount: 1.25 };
  const items = projection([{ ...base, id: 'claude-api', sourceLag: 'typical-5m' }]);
  for (const id of ['claude-api']) {
    const today = byId(items, `provider.${id}.cost-today`);
    const month = byId(items, `provider.${id}.cost-month`);
    assert.equal(today.value, null);
    assert.equal(today.nullReason, 'freshness_unknown');
    assert.equal(today.detail, undefined);
    assert.equal(month.value, 1.25);
    assert.equal(month.nullReason, undefined);
    assert.equal(month.detail.periodTimezone, 'UTC');
  }
});

test('an empty cost response is an unavailable provider, not a zero', () => {
  const row = { id: 'claude-api', kind: 'cost', source: 'live', available: false,
    updatedAt: null, reason: 'freshness_unknown' };
  const items = projection([row]);
  for (const period of ['today', 'month']) {
    const item = byId(items, `provider.claude-api.cost-${period}`);
    assert.equal(item.value, null);
    assert.equal(item.nullReason, 'freshness_unknown');
    assert.equal(item.detail, undefined);
  }
});

test('an API provider with no balance field reports no balance, never its spend', () => {
  const base = { kind: 'cost', source: 'live', available: true, updatedAt: '2026-10-29T04:59:00Z',
    currency: 'USD', periodTimezone: 'UTC', todayAmount: 0.96, monthAmount: 21.8 };
  const items = projection([{ ...base, id: 'claude-api', sourceLag: 'typical-5m' }]);
  for (const id of ['claude-api']) {
    const balance = byId(items, `provider.${id}.balance`);
    assert.equal(balance.kind, 'balance');
    assert.equal(balance.availability, 'unavailable');
    assert.equal(balance.value, null);
    assert.equal(balance.unit, 'usd');
    assert.equal(balance.nullReason, 'not_auto');
    assert.equal(balance.observedAt, null);
    assert.equal(balance.detail, undefined);
    // The spend keeps its own row and its own meaning.
    assert.equal(byId(items, `provider.${id}.cost-today`).value, 0.96);
    assert.equal(byId(items, `provider.${id}.cost-month`).value, 21.8);
  }
});

test('a published API balance is shown beside the spend and not replaced by it', () => {
  const row = { id: 'claude-api', kind: 'cost', source: 'live', available: true,
    updatedAt: '2026-10-29T04:59:00Z', currency: 'USD', amount: 21.8, periodTimezone: 'UTC',
    todayAmount: 0.96, monthAmount: 3.4, sourceLag: 'undisclosed' };
  const balance = byId(projection([row]), 'provider.claude-api.balance');
  assert.equal(balance.availability, 'available');
  assert.equal(balance.value, 21.8);
  assert.equal(balance.unit, 'usd');
  assert.equal(balance.detail.currency, 'USD');
  assert.equal(Date.parse(balance.detail.freshUntil), Date.parse('2026-10-29T05:09:00Z'));
  // Ten minutes on, the same row holds no number.
  const aged = byId(projection([row], { now: NOW + 600_000 }), 'provider.claude-api.balance');
  assert.equal(aged.value, null);
  assert.equal(aged.nullReason, 'fetch_failed');
  assert.equal(aged.detail, undefined);
  // A balance field that is present but unreadable is a failed read, not an
  // automatic source that does not exist.
  const broken = byId(projection([{ ...row, amount: 'n/a' }]), 'provider.claude-api.balance');
  assert.equal(broken.nullReason, 'fetch_failed');
});

test('a manually entered API balance is not the current balance', () => {
  const items = projection([{ id: 'claude-api', kind: 'balance', source: 'verified', available: true,
    updatedAt: '2026-10-29T04:58:00Z', currency: 'USD', amount: 58.51 }]);
  const balance = byId(items, 'provider.claude-api.balance');
  assert.equal(balance.availability, 'unavailable');
  assert.equal(balance.value, null);
  assert.equal(balance.nullReason, 'not_auto');
  assert.equal(balance.detail, undefined);
});

test('the host sampler computes CPU from a tick delta and caches for 10 seconds', async () => {
  let ticks = { user: 100, sys: 0, idle: 100 };
  let calls = 0;
  const cpus = () => {
    calls += 1;
    return [{ times: { user: ticks.user, nice: 0, sys: ticks.sys, idle: ticks.idle, irq: 0 } }];
  };
  let clock = 1_000_000;
  const exec = async () => {
    throw new Error('not used on this platform');
  };
  const sampler = createHostSampler({ now: () => clock, cpus, exec, platform: 'linux' });
  assert.equal(calls, 1, 'the baseline is taken when the Bridge starts');

  ticks = { user: 130, sys: 0, idle: 170 };
  clock += 5000;
  const first = await sampler.read();
  assert.equal(first.cpu.availability, 'available');
  assert.equal(first.cpu.value, 30);
  assert.equal(first.cpu.unit, 'percent');
  assert.equal(first.cpu.detail.windowSeconds, 5);
  assert.equal(first.cpu.detail.userPercent, 30);
  assert.equal(first.cpu.detail.systemPercent, 0);
  assert.equal(first.memory.availability, 'unavailable');
  assert.equal(first.memory.nullReason, 'unsupported');

  const before = calls;
  clock += 4000; // still inside the 10 s cache
  const cached = await sampler.read();
  assert.deepEqual(cached, first);
  assert.equal(calls, before, 'a cached read does not resample');

  ticks = { user: 140, sys: 0, idle: 260 };
  clock += 7000;
  const third = await sampler.read();
  assert.equal(third.cpu.value, 10);
  assert.ok(calls > before);
});

test('the host sampler reports memory from vm_stat page counts and swap usage', async () => {
  const vmStat = [
    'Mach Virtual Memory Statistics: (page size of 16384 bytes)',
    'Pages free:                                     9955.',
    'Pages active:                                 318685.',
    'Pages inactive:                               315096.',
    'Pages speculative:                              2396.',
    'Pages wired down:                             374708.',
  ].join('\n');
  // iostat's first line is the since-boot average; the last one is the interval
  // that counts.
  const iostat = [
    '    KB/t  tps  MB/s     KB/t  tps  MB/s     KB/t  tps  MB/s  us sy id   1m   5m   15m',
    '   37.57  485 17.81    71.43    0  0.00    50.85    1  0.04  17 12 71  579.15 287.48 139.27',
    '   53.20 6789 352.77     0.00    0  0.00    55.30  288 15.56  20 10 70  579.15 287.48 139.27',
  ].join('\n');
  const exec = async (command) => {
    if (command === '/usr/sbin/iostat') return { stdout: iostat };
    if (command === '/usr/bin/vm_stat') return { stdout: vmStat };
    if (command === '/usr/sbin/sysctl') return { stdout: 'total = 12288.00M  used = 1024.00M  free = 11264.00M  (encrypted)' };
    throw new Error(`unexpected command ${command}`);
  };
  const sampler = createHostSampler({
    now: () => 1_000_000,
    cpus: () => [{ times: { user: 1, nice: 0, sys: 1, idle: 8, irq: 0 } }],
    exec,
    platform: 'darwin',
  });
  const { cpu, memory } = await sampler.read();
  assert.equal(cpu.availability, 'available');
  assert.equal(cpu.value, 30);
  assert.deepEqual(cpu.detail, { windowSeconds: 1, userPercent: 20, systemPercent: 10 });
  assert.equal(memory.availability, 'available');
  assert.equal(memory.unit, 'bytes');
  assert.equal(memory.detail.availableBytes, (9955 + 315096 + 2396) * 16384);
  assert.equal(memory.detail.swapUsedBytes, 1024 * 1024 ** 2);
  assert.equal(memory.value, memory.detail.totalBytes - memory.detail.availableBytes);
  assert.match(memory.observedAt, /^1970-01-01T00:16:40Z$/);
});

test('a failing vm_stat or a non-Darwin host is unavailable, never zero', async () => {
  const sampler = createHostSampler({
    now: () => 1_000_000,
    cpus: () => [{ times: { user: 1, nice: 0, sys: 1, idle: 8, irq: 0 } }],
    exec: async () => { throw new Error('vm_stat failed'); },
    platform: 'darwin',
  });
  const { memory } = await sampler.read();
  assert.equal(memory.availability, 'unavailable');
  assert.equal(memory.value, null);
  assert.equal(memory.nullReason, 'fetch_failed');

  const fixture = JSON.parse(await readFile(new URL('mac-status-unavailable.json', FIXTURE_DIR), 'utf8'));
  assert.deepEqual(unavailableMemory('unsupported'), fixture.data.items[1]);
  assert.deepEqual(unavailableCpu('unsupported'), fixture.data.items[0]);
});

test('the storage-guard status file is read as written, and bad files stay unavailable', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-usage-disk-'));
  const write = (name, body) => {
    const file = join(dir, name);
    writeFileSync(file, typeof body === 'string' ? body : JSON.stringify(body));
    return file;
  };

  // The guard writes a +0900 offset; the item carries UTC at second precision.
  const good = write('good.json', {
    checked_at: '2026-10-29T14:32:00+0900',
    free_gb: 166.6,
    total_gb: 460.4,
    level: 'warn',
    findings: ['work 22.6GB（上限20GB）', 'Bearer sk-should-not-appear', '/Users/laa/private'],
  });
  const disk = await readDiskStatus({ file: good, now: () => Date.parse('2026-10-29T05:40:00Z') });
  assert.equal(disk.observedAt, '2026-10-29T05:32:00Z');
  assert.equal(disk.value, 166.6);
  assert.equal(disk.stale, false);
  assert.equal(disk.detail.volume, '/');
  assert.equal(disk.detail.totalGb, 460.4);
  assert.equal(disk.detail.level, 'warn');
  assert.deepEqual(disk.detail.findings, ['work 22.6GB（上限20GB）']);

  const broken = write('broken.json', '{"checked_at":');
  const unreadable = await readDiskStatus({ file: broken, now: () => NOW });
  assert.equal(unreadable.availability, 'unavailable');
  assert.equal(unreadable.nullReason, 'fetch_failed');

  const wrongShape = write('shape.json', { checked_at: 'yesterday', free_gb: 1, total_gb: 2 });
  const shape = await readDiskStatus({ file: wrongShape, now: () => NOW });
  assert.equal(shape.availability, 'unavailable');
  assert.equal(shape.value, null);

  const absent = await readDiskStatus({ file: join(dir, 'nope.json'), now: () => NOW });
  assert.equal(absent.nullReason, 'not_configured');
});


test('an API balance is the billing-page reading, below zero too, whether or not the costs were read', () => {
  const items = usageItemsFromFeed({ version: 1, fetchedAt: '2026-10-29T05:00:00Z', stale: false, providers: [
    { id: 'claude-api', kind: 'cost', available: false, source: 'live', reason: 'fetch_failed',
      balance: { amount: -0.19, confirmedAt: '2026-10-20T14:24:00Z' } },
  ] }, { now: Date.parse('2026-10-29T05:00:00Z') });
  const none = usageItemsFromFeed({ version: 1, fetchedAt: '2026-10-29T05:00:00Z', stale: false, providers: [
    { id: 'claude-api', kind: 'cost', available: false, source: 'live', reason: 'fetch_failed', balance: null },
  ] }, { now: Date.parse('2026-10-29T05:00:00Z') });
  const claude = byId(items, 'provider.claude-api.balance');
  assert.equal(claude.availability, 'available');
  assert.equal(claude.value, -0.19);
  assert.equal(claude.observedAt, '2026-10-20T14:24:00Z');
  assert.equal(claude.detail.sourceKind, 'verified');
  assert.equal(byId(none, 'provider.claude-api.balance').availability, 'unavailable');
});

test('a balance carries what it counts down from when the proxy names it, and nothing otherwise', () => {
  const items = usageItemsFromFeed({ version: 1, fetchedAt: '2026-10-29T05:00:00Z', stale: false, providers: [
    { id: 'claude-api', kind: 'cost', available: false, source: 'live', reason: 'fetch_failed',
      balance: { amount: 12.5, confirmedAt: '2026-10-20T14:24:00Z', grantedAmount: 50 } },
    { id: 'refuseless', kind: 'balance', available: true, source: 'live',
      updatedAt: '2026-10-29T04:58:00Z', amount: 8.5, currency: 'USD', grantedAmount: 10.27 },
  ] }, { now: Date.parse('2026-10-29T05:00:00Z') });
  assert.equal(byId(items, 'provider.claude-api.balance').detail.grantedAmount, 50);
  const zero = usageItemsFromFeed({ version: 1, fetchedAt: '2026-10-29T05:00:00Z', stale: false, providers: [
    { id: 'claude-api', kind: 'cost', available: false, source: 'live', reason: 'fetch_failed',
      balance: { amount: 0, confirmedAt: '2026-10-20T14:24:00Z', grantedAmount: 0 } },
  ] }, { now: Date.parse('2026-10-29T05:00:00Z') });
  assert.equal('grantedAmount' in byId(zero, 'provider.claude-api.balance').detail, false);
  assert.equal(byId(items, 'provider.refuseless.balance').detail.grantedAmount, 10.27);
});

test('a confirmed balance carries the day its credit lapses, and is expired past it', () => {
  const feed = { version: 1, fetchedAt: '2026-11-13T05:00:00Z', stale: false, providers: [
    { id: 'claude-api', kind: 'cost', available: false, source: 'live', reason: 'fetch_failed',
      balance: { amount: 160.24, confirmedAt: '2026-11-12T22:47:00Z', grantedAmount: 160.25, expiresOnUtc: '2026-12-13' } },
  ] };
  const before = usageItemsFromFeed(feed, { now: Date.parse('2026-11-13T05:00:00Z') });
  const claude = byId(before, 'provider.claude-api.balance');
  assert.equal(claude.detail.expiresOnUtc, '2026-12-13');
  assert.equal(claude.detail.grantedAmount, 160.25);
  assert.equal(claude.expired, false);
  const unreadable = usageItemsFromFeed({ ...feed, providers: [{ id: 'claude-api', kind: 'cost', available: false, source: 'live',
    reason: 'fetch_failed', balance: { amount: 5, confirmedAt: '2026-11-12T22:47:00Z', expiresOnUtc: 'soon' } }] },
  { now: Date.parse('2026-11-13T05:00:00Z') });
  assert.equal('expiresOnUtc' in byId(unreadable, 'provider.claude-api.balance').detail, false);
  const after = usageItemsFromFeed({ ...feed, fetchedAt: '2026-12-20T05:00:00Z' }, { now: Date.parse('2026-12-20T05:00:00Z') });
  assert.equal(byId(after, 'provider.claude-api.balance').expired, true);
});

test('Refuseless USD keeps its unit and priority, without Antigravity, nanoGPT, a removed provider, or removed Magnific', () => {
  const items = projection([
    { id: 'nanogpt', available: true, source: 'live', updatedAt: '2026-10-29T04:58:00Z',
      windows: [{ label: 'Weekly', remaining: 80, windowMinutes: 10080 }] },
    { id: 'magnific', kind: 'unitCredits', available: true, source: 'live',
      updatedAt: '2026-10-29T04:58:00Z', remaining: 2100, unit: 'AI credits' },
    { id: 'refuseless', kind: 'balance', available: true, source: 'live',
      updatedAt: '2026-10-29T04:58:00Z', amount: 14.5, currency: 'USD',
      components: [{ kind: 'balance', amount: 2 }] },
    { id: 'retired-provider', kind: 'balance', available: true, source: 'live',
      updatedAt: '2026-10-29T04:58:00Z', amount: 1, currency: 'USD' },
    { id: 'antigravity', available: true, updatedAt: '2026-10-29T04:58:00Z',
      windows: [{ label: 'Weekly', remaining: 90 }] },
  ]);
  assert.deepEqual([...new Set(items.map(item => item.id.split('.')[1]))].slice(0, 9),
    ['claude', 'codex', 'google-ai-pro-ultra',
      'muse', 'claude-api', 'grok-bot', 'opengateway', 'refuseless', 'google-ai-ultra-others']);
  assert.equal(items.some(item => /^provider\.(?:opencode|deepinfra)/.test(item.id)), false);
  // ChatGPT Pro (`codex`) is active again (2026-12-12) and always keeps its slot in the feed.
  assert.equal(items.some(item => item.id === 'provider.codex.quota'), true);
  assert.equal(items.some(item => item.id.startsWith('provider.retired-provider.')), false);
  assert.equal(items.some(item => item.id.startsWith('provider.antigravity.')), false);
  assert.equal(items.some(item => item.id.startsWith('provider.nanogpt.')), false);
  assert.equal(items.some(item => item.id.startsWith('provider.magnific.')), false);
  const refuseless = byId(items, 'provider.refuseless.balance');
  assert.equal(refuseless.unit, 'usd');
  assert.equal(refuseless.value, 14.5);
  assert.equal(refuseless.detail.components[0].amount, 2);
});

test('Google AI Ultra keeps its windows and active mark; legacy Pro Sub2-4 rows are completely omitted', () => {
  const now = Date.parse('2026-11-23T05:00:00Z');
  const row = (account, extra) => ({ id: `google-ai-pro-${account}`, name: `Google ${account}`, group: 'google-ai-pro',
    groupName: 'Google AI Ultra', kind: 'quota', source: 'agy-usage', updatedAt: '2026-11-23T04:58:00Z',
    freshUntil: '2026-11-23T05:03:00Z', ...extra });
  const feed = { version: 1, fetchedAt: '2026-11-23T04:59:00Z', providers: [
    row('ultra', { available: true, active: true, windows: [
      { label: '5時間', remaining: 0, resetsAt: '2026-11-23T07:00:00Z', windowMinutes: 300 },
      { label: '週間', remaining: 64.5, resetsAt: '2026-11-27T00:00:00Z', windowMinutes: 10080 }] }),
    row('sub4', { available: true, active: false, windows: [{ label: '5時間', remaining: 62, windowMinutes: 300 }] }),
    row('sub2', { available: true, active: false, windows: [{ label: '5時間', remaining: 50, windowMinutes: 300 }] }),
  ] };
  const items = usageItemsFromFeed(feed, { now, receivedAt: now });
  const ultra = byId(items, 'provider.google-ai-pro-ultra.quota');
  assert.equal(ultra.availability, 'available');
  assert.equal(ultra.label, 'Google AI Ultra');
  assert.equal(ultra.group, 'google-ai-pro');
  assert.equal(ultra.groupName, 'Google AI');
  assert.equal(ultra.active, true);
  // 0% is a real reading here, the binding window.
  assert.equal(ultra.value, 0);
  assert.deepEqual(ultra.detail.windows.map(w => [w.label, w.remainingPercent, w.windowMinutes]), [['5時間', 0, 300], ['週間', 64.5, 10080]]);
  assert.equal(ultra.detail.freshUntil, '2026-11-23T05:03:00.000Z');
  // The restored Pro account shares the Google card, with independent windows.
  assert.deepEqual(items.filter(item => item.group === 'google-ai-pro').map(item => item.id),
    ['provider.google-ai-pro-ultra.quota', 'provider.google-ai-pro-sub4.quota']);
  assert.equal(byId(items, 'provider.google-ai-pro-sub4.quota').value, 62);
  // A free-text reason never reaches the app.
  const reason = usageItemsFromFeed({ ...feed, providers: [row('ultra', { available: false, active: false, reason: 'サインインが切れています /Users/x' })] }, { now, receivedAt: now });
  assert.equal(byId(reason, 'provider.google-ai-pro-ultra.quota').nullReason, 'fetch_failed');
  const authed = usageItemsFromFeed({ ...feed, providers: [row('ultra', { available: false, active: false, reason: 'auth_required' })] }, { now, receivedAt: now });
  assert.deepEqual([byId(authed, 'provider.google-ai-pro-ultra.quota').nullReason, byId(authed, 'provider.google-ai-pro-ultra.quota').active], ['auth_required', false]);
  // A feed without the account still lists the row, unread.
  const empty = usageItemsFromFeed({ ...feed, providers: [] }, { now, receivedAt: now });
  const missing = byId(empty, 'provider.google-ai-pro-ultra.quota');
  assert.deepEqual([missing.availability, missing.value, missing.group, 'active' in missing], ['unavailable', null, 'google-ai-pro', false]);
  // Another source spelling is not automatic.
  const foreign = usageItemsFromFeed({ ...feed, providers: [{ ...feed.providers[0], source: 'scraped' }] }, { now, receivedAt: now });
  assert.equal(byId(foreign, 'provider.google-ai-pro-ultra.quota').availability, 'unavailable');
});

test('multi-Ultra peers project in numeric order with independent active, 3p, freshness, reset, sanitization, and duplicate rejection', () => {
  const now = Date.parse('2026-12-09T05:00:00Z');
  const row = (id, extra) => ({
    id, name: `${id}@private.example`, group: 'google-ai-pro', groupName: 'Upstream',
    kind: 'quota', source: 'agy-usage', updatedAt: '2026-12-09T04:58:00Z',
    freshUntil: '2026-12-09T05:05:00Z', ...extra,
  });
  const baseFeed = (providers) => ({ version: 1, fetchedAt: '2026-12-09T04:59:00Z', providers });

  // Numeric ordering: ultra -> ultra2 -> ultra3 -> ultra10 (legacy sub2 omitted) -> muse
  const items = usageItemsFromFeed(baseFeed([
    row('google-ai-pro-ultra10', { available: true, active: false, windows: [{ label: '週間', remaining: 30, resetsAt: '2026-12-15T00:00:00Z', windowMinutes: 10080 }] }),
    row('google-ai-pro-ultra3', { available: true, active: false, windows: [{ label: '週間', remaining: 60, resetsAt: '2026-12-15T00:00:00Z', windowMinutes: 10080 }] }),
    row('google-ai-pro-sub2', { available: true, active: false, windows: [{ label: '週間', remaining: 10, resetsAt: '2026-12-15T00:00:00Z', windowMinutes: 10080 }] }),
    row('google-ai-pro-ultra2', {
      available: true, active: true, active3p: true,
      windows: [
        { label: '5時間', remaining: 85, resetsAt: '2026-12-09T08:00:00Z', windowMinutes: 300 },
        { label: '週間', remaining: 92, resetsAt: '2026-12-15T00:00:00Z', windowMinutes: 10080 },
      ],
      thirdPartyWindows: [
        { id: '3p-5h', label: '3p5', remaining: 77, resetsAt: null, windowMinutes: 300 },
        { id: '3p-weekly', label: '3p7', remaining: 81, resetsAt: '2026-12-16T00:00:00Z', windowMinutes: 10080 },
      ],
    }),
    row('google-ai-pro-ultra', {
      available: true, active: false, active3p: false,
      windows: [
        { label: '5時間', remaining: 20, resetsAt: '2026-12-09T08:00:00Z', windowMinutes: 300 },
        { label: '週間', remaining: 50, resetsAt: '2026-12-15T00:00:00Z', windowMinutes: 10080 },
      ],
      thirdPartyWindows: [
        { id: '3p-weekly', label: '3p7', remaining: 40, resetsAt: '2026-12-16T00:00:00Z', windowMinutes: 10080 },
      ],
    }),
    // Invalid peer ids are skipped cleanly.
    row('google-ai-pro-ultra0', { available: true, windows: [{ label: '週間', remaining: 50, windowMinutes: 10080 }] }),
    row('google-ai-pro-ultra1', { available: true, windows: [{ label: '週間', remaining: 50, windowMinutes: 10080 }] }),
    row('google-ai-pro-ultra02', { available: true, windows: [{ label: '週間', remaining: 50, windowMinutes: 10080 }] }),
    row('google-ai-pro-ultra2x', { available: true, windows: [{ label: '週間', remaining: 50, windowMinutes: 10080 }] }),
  ]), { now, receivedAt: now });

  const google = items.filter((item) => item.group === 'google-ai-pro');
  assert.deepEqual(google.map((item) => [item.id, item.label, item.groupName, item.value, item.active]), [
    ['provider.google-ai-pro-ultra.quota', 'Google AI Ultra', 'Google AI', 20, false],
    ['provider.google-ai-pro-ultra2.quota', 'Google AI Ultra 2', 'Google AI', 85, true],
    ['provider.google-ai-pro-ultra3.quota', 'Google AI Ultra 3', 'Google AI', 60, false],
    ['provider.google-ai-pro-ultra10.quota', 'Google AI Ultra 10', 'Google AI', 30, false],
  ]);
  assert.equal(google[0].detail.active3p, false);
  assert.equal(google[0].detail.thirdPartyWindows.length, 1);
  assert.equal(google[1].detail.active3p, true);
  assert.equal(google[1].detail.thirdPartyWindows.length, 2);
  assert.equal(JSON.stringify(google).includes('@private.example'), false);
  // Confirm order relative to neighbors: right after codex, right before muse.
  const providerIds = items.map((item) => item.id);
  assert.equal(providerIds.indexOf('provider.google-ai-pro-ultra2.quota'), providerIds.indexOf('provider.google-ai-pro-ultra.quota') + 1);
  assert.ok(providerIds.indexOf('provider.google-ai-pro-ultra10.quota') < providerIds.indexOf('provider.muse.quota'));
  // Confirm no prefix collision with business/ultra.mjs (`provider.google-ai-pro-ultra.`).
  assert.equal('provider.google-ai-pro-ultra2.quota'.startsWith('provider.google-ai-pro-ultra.'), false);

  // Unavailable / auth_required / sanitized raw error on ultra2
  const authItems = usageItemsFromFeed(baseFeed([
    row('google-ai-pro-ultra', { available: true, active: true, windows: [{ label: '週間', remaining: 80, windowMinutes: 10080 }] }),
    row('google-ai-pro-ultra2', { available: false, active: false, reason: 'auth_required', updatedAt: null }),
  ]), { now, receivedAt: now });
  const authUltra2 = byId(authItems, 'provider.google-ai-pro-ultra2.quota');
  assert.deepEqual([authUltra2.availability, authUltra2.value, authUltra2.nullReason, authUltra2.active, authUltra2.label],
    ['unavailable', null, 'auth_required', false, 'Google AI Ultra 2']);

  for (const rawReason of ['Bearer sk-secret user@example.com /Users/laa', 'needs_owner_login']) {
    const sanitized = usageItemsFromFeed(baseFeed([
      row('google-ai-pro-ultra', { available: true, active: true, windows: [{ label: '週間', remaining: 80, windowMinutes: 10080 }] }),
      row('google-ai-pro-ultra2', { available: false, active: false, reason: rawReason, updatedAt: null }),
    ]), { now, receivedAt: now });
    const u2 = byId(sanitized, 'provider.google-ai-pro-ultra2.quota');
    assert.equal(u2.availability, 'unavailable');
    assert.equal(u2.nullReason, 'fetch_failed');
    assert.equal(JSON.stringify(u2).includes('sk-secret'), false);
    assert.equal(JSON.stringify(u2).includes('user@example.com'), false);
  }

  // Independent 10-minute freshness & reset expiry: stale or expired ultra2 does not break fresh ultra.
  const staleUltra2 = usageItemsFromFeed(baseFeed([
    row('google-ai-pro-ultra', { available: true, active: true, windows: [{ label: '週間', remaining: 80, resetsAt: '2026-12-15T00:00:00Z', windowMinutes: 10080 }] }),
    row('google-ai-pro-ultra2', { available: true, active: false, updatedAt: '2026-12-09T04:49:00Z', windows: [{ label: '週間', remaining: 90, resetsAt: '2026-12-15T00:00:00Z', windowMinutes: 10080 }] }),
  ]), { now, receivedAt: now });
  assert.equal(byId(staleUltra2, 'provider.google-ai-pro-ultra.quota').value, 80);
  assert.equal(byId(staleUltra2, 'provider.google-ai-pro-ultra2.quota').availability, 'unavailable');
  assert.equal(byId(staleUltra2, 'provider.google-ai-pro-ultra2.quota').value, null);

  const expiredResetUltra2 = usageItemsFromFeed(baseFeed([
    row('google-ai-pro-ultra', { available: true, active: true, windows: [{ label: '週間', remaining: 80, resetsAt: '2026-12-15T00:00:00Z', windowMinutes: 10080 }] }),
    row('google-ai-pro-ultra2', { available: true, active: false, windows: [{ label: '5時間', remaining: 90, resetsAt: '2026-12-09T05:00:00Z', windowMinutes: 300 }] }),
  ]), { now, receivedAt: now });
  assert.equal(byId(expiredResetUltra2, 'provider.google-ai-pro-ultra.quota').value, 80);
  assert.equal(byId(expiredResetUltra2, 'provider.google-ai-pro-ultra2.quota').availability, 'unavailable');
  assert.equal(byId(expiredResetUltra2, 'provider.google-ai-pro-ultra2.quota').value, null);

  // Duplicate ultra2 is strictly rejected.
  assert.throws(() => usageItemsFromFeed(baseFeed([
    row('google-ai-pro-ultra2', { available: true, windows: [{ label: '週間', remaining: 80, windowMinutes: 10080 }] }),
    row('google-ai-pro-ultra2', { available: true, windows: [{ label: '週間', remaining: 70, windowMinutes: 10080 }] }),
  ]), { now, receivedAt: now }), (err) => err instanceof UsageFeedError && err.code === 'duplicate_provider');

  // Single-Ultra backward compatibility (no ultra2, ended sub2-4 omitted).
  const single = usageItemsFromFeed(baseFeed([
    row('google-ai-pro-ultra', { available: true, active: true, windows: [{ label: '週間', remaining: 80, windowMinutes: 10080 }] }),
  ]), { now, receivedAt: now });
  assert.deepEqual(single.filter((i) => i.group === 'google-ai-pro').map((i) => i.id), ['provider.google-ai-pro-ultra.quota']);
});

test('Claude Max keeps both 5h and weekly limits', () => {
  const items = projection([{
    id: 'claude',
    kind: 'quota',
    available: true,
    updatedAt: '2026-10-29T04:58:00Z',
    windows: [
      { label: 'Session', remaining: 80, resetsAt: '2026-10-29T09:00:00Z', windowMinutes: 300 },
      { label: 'Weekly', remaining: 49, resetsAt: '2026-11-01T23:59:59Z', windowMinutes: 10080 },
    ],
  }]);
  const claude = byId(items, 'provider.claude.quota');
  assert.equal(claude.value, 49);
  assert.deepEqual(claude.detail.windows.map(w => [w.label, w.windowMinutes]), [['Session', 300], ['Weekly', 10080]]);
});

test('Muse accounts consolidate into a single unified Muse entry preferring the active available account', () => {
  const now = Date.parse('2026-11-26T12:45:00Z');
  // The shape usage-meters' muse_usage.py publishes.
  const row = (account, extra) => ({ id: `muse-${account}`, name: account, group: 'muse', groupName: 'Muse', kind: 'quota',
    source: 'muse-usage', ...extra });
  const feed = { version: 1, fetchedAt: '2026-11-26T12:44:00Z', providers: [
    row('Muse1', { available: true, active: true, updatedAt: '2026-11-26T12:41:29.593575+00:00',
      freshUntil: '2026-11-26T12:51:29.593575+00:00', device: 'Mac mini', accountState: 'ok', additionalBalance: '3B',
      windows: [{ label: '週間', remaining: 94, resetsAt: null, windowMinutes: 10080 }] }),
    row('Muse2', { available: false, active: false, updatedAt: null, reason: 'fetch_failed', accountState: 'unknown' }),
    row('Muse3', { available: false, active: false, updatedAt: null, reason: 'needs_owner_login', accountState: 'needs_owner_login' }),
  ] };
  const items = usageItemsFromFeed(feed, { now, receivedAt: now });
  const museRows = items.filter(item => item.id.startsWith('provider.muse'));
  assert.equal(museRows.length, 1);
  const muse = byId(items, 'provider.muse.quota');
  assert.deepEqual([muse.availability, muse.value, muse.label, muse.active],
    ['available', 94, 'Muse', true]);
  assert.deepEqual(muse.detail.windows.map(w => [w.label, w.remainingPercent, w.resetsAt, w.windowMinutes]), [['週間', 94, null, 10080]]);
  // Nothing beyond the allowance: no device, account state or Additional balance reaches the app.
  assert.equal(JSON.stringify(muse).includes('Mac mini'), false);
  assert.equal(JSON.stringify(muse).includes('3B'), false);
  // When only signed-out Muse row is present, auth_required surfaces on unified muse row.
  const authFeed = { version: 1, fetchedAt: '2026-11-26T12:44:00Z', providers: [
    row('Muse3', { available: false, active: true, updatedAt: null, reason: 'needs_owner_login', accountState: 'needs_owner_login' }),
  ] };
  const authMuse = byId(usageItemsFromFeed(authFeed, { now, receivedAt: now }), 'provider.muse.quota');
  assert.deepEqual([authMuse.availability, authMuse.value, authMuse.nullReason], ['unavailable', null, 'auth_required']);
  // Past its own freshUntil the reading carries no number.
  const late = usageItemsFromFeed(feed, { now: Date.parse('2026-11-26T12:52:00Z'), receivedAt: now });
  assert.deepEqual([byId(late, 'provider.muse.quota').availability, byId(late, 'provider.muse.quota').value], ['unavailable', null]);
  // needs_owner_login is Muse's word only.
  const google = usageItemsFromFeed({ ...feed, providers: [{ id: 'google-ai-pro-ultra', available: false, reason: 'needs_owner_login' }] },
    { now, receivedAt: now });
  assert.equal(byId(google, 'provider.google-ai-pro-ultra.quota').nullReason, 'fetch_failed');
});

test('A Muse reading taken around a job keeps its number for 24 hours while usage-meters vouches for it; the feed still expires in 10 minutes', () => {
  // The live shape on 2026-11-27: observed at 12:41, read again by the proxy at 17:57.
  const observed = '2026-11-26T12:41:29.593575+00:00';
  const fetchedAt = '2026-11-26T17:57:38Z';
  const now = Date.parse('2026-11-26T17:58:00Z');
  const muse = (extra) => ({ id: 'muse-Muse1', name: 'Muse1', group: 'muse', groupName: 'Muse', kind: 'quota', source: 'muse-usage',
    available: true, active: true, updatedAt: observed, freshUntil: '2026-11-26T18:07:38Z', accountState: 'ok',
    windows: [{ label: '週間', remaining: 94, resetsAt: null, windowMinutes: 10080 }], ...extra });
  const feed = (row, at = fetchedAt) => ({ version: 1, fetchedAt: at, providers: [row] });
  const item = (f, at = now) => byId(usageItemsFromFeed(f, { now: at, receivedAt: at }), 'provider.muse.quota');

  const fresh = item(feed(muse()));
  assert.deepEqual([fresh.availability, fresh.value, fresh.observedAt, fresh.stale], ['available', 94, '2026-11-26T12:41:29Z', false]);
  // The deadline is the feed's, never later than the producer's.
  assert.equal(fresh.detail.freshUntil, '2026-11-26T18:07:38.000Z');
  // A feed older than 10 minutes carries no number, however fresh the producer says the reading is.
  assert.equal(item(feed(muse()), Date.parse('2026-11-26T18:08:00Z')).value, null);
  // Past 24 hours from the observation there is no number, even if freshUntil said later.
  const dayOld = feed(muse({ freshUntil: '2026-11-27T12:50:00Z' }), '2026-11-27T12:42:00Z');
  assert.equal(item(dayOld, Date.parse('2026-11-27T12:42:00Z')).value, null);
  // Without the producer's freshUntil the ordinary 10-minute rule holds.
  assert.equal(item(feed(muse({ freshUntil: undefined }))).value, null);
  // Only Muse's source gets the longer reading: a CodexBar row of the same age has no number.
  const quota = { id: 'codex', available: true, updatedAt: observed, freshUntil: '2026-11-26T18:07:38Z',
    windows: [{ label: 'Weekly', remaining: 50, resetsAt: null, windowMinutes: 10080 }] };
  assert.equal(byId(usageItemsFromFeed(feed(quota), { now, receivedAt: now }), 'provider.codex.quota').value, null);
});

test('build quota metadata is scoped to the two optional lanes; stale, missing and malformed are not zero', () => {
  const fetchedAt = new Date(NOW).toISOString();
  const observedAt = '2026-10-28T22:58:00Z';
  const feed = { version: 1, fetchedAt, providers: ['xcode-cloud', 'grok-build-vm', 'grok-bot'].map((id) => ({
    id, source: 'local', kind: 'quota', available: true, updatedAt: fetchedAt, observedAt,
    estimated: false, additionalUsageUsd: 0, raw: 'do not forward',
    windows: [{ label: id === 'xcode-cloud' ? 'Monthly' : 'Weekly', remaining: 17.93333, resetsAt: '2026-10-31T23:51:00Z' }],
  })) };
  const items = usageItemsFromFeed(feed, { now: NOW });
  const cloud = byId(items, 'provider.xcode-cloud.quota');
  assert.equal(cloud.value, 17.93333);
  assert.equal(cloud.detail.buildObservedAt, observedAt);
  assert.equal(cloud.detail.buildEstimated, false);
  assert.equal(cloud.detail.additionalUsageUsd, undefined);
  assert.equal(byId(items, 'provider.grok-build-vm.quota').detail.additionalUsageUsd, 0);
  assert.equal(byId(items, 'provider.grok-bot.quota').detail.buildObservedAt, undefined);
  assert.ok(!JSON.stringify(items).includes('do not forward'));
  feed.providers[1].additionalUsageUsd = '0';
  feed.providers[0].available = false;
  const missing = usageItemsFromFeed(feed, { now: NOW });
  assert.equal(byId(missing, 'provider.grok-build-vm.quota').detail.additionalUsageUsd, undefined);
  assert.equal(byId(missing, 'provider.xcode-cloud.quota').value, null);
});

test('an unread benefit meter carries only a code-owned reason code, never a number or free text', () => {
  const now = Date.parse('2026-12-10T06:00:00Z');
  const meters = [
    { key: 'flow', unit: 'credits', status: 'auth_required', reason: 'flow_terms_pending' },
    { key: 'flow-music', unit: 'credits', status: 'not_configured', reason: 'music_single_session' },
    { key: 'api-credit', unit: 'jpy', status: 'not_configured', reason: 'no_billing_account' },
    { key: 'colab', unit: 'CU', status: 'fetch_failed', reason: 'Bearer abc /Users/x' },
    { key: 'storage', amount: 2e7, unit: 'bytes', totalBytes: 3e13, fetchedAt: '2026-12-10T05:00:00Z', status: 'ok', reason: 'flow_terms_pending' },
  ];
  const items = usageItemsFromFeed({ version: 1, fetchedAt: '2026-12-10T05:59:00Z', stale: false,
    providers: [{ id: 'google-ai-ultra2-others', kind: 'benefits', source: 'benefits', meters }] }, { now });
  const flow = byId(items, 'provider.google-ai-ultra2-others.flow');
  assert.equal(flow.nullReason, 'auth_required');
  assert.equal(flow.value, null);
  assert.deepEqual(flow.detail, { reasonCode: 'flow_terms_pending' });
  assert.deepEqual(byId(items, 'provider.google-ai-ultra2-others.flow-music').detail, { reasonCode: 'music_single_session' });
  assert.equal(byId(items, 'provider.google-ai-ultra2-others.api-credit').detail, undefined, 'an unknown reason is dropped');
  assert.equal(byId(items, 'provider.google-ai-ultra2-others.colab').detail, undefined, 'free text never travels');
  assert.equal(byId(items, 'provider.google-ai-ultra2-others.storage').detail.reasonCode, undefined, 'an ok reading has no reason');
});

test('each additional Ultra account gets its own AI Ultra N (Others) items after the primary, in N order', () => {
  const now = Date.parse('2026-12-09T06:00:00Z');
  const meters = (colab) => [
    { key: 'api-credit', unit: 'jpy', status: 'not_configured', reason: 'no_billing_account' },
    { key: 'flow', unit: 'credits', status: 'auth_required' },
    { key: 'colab', amount: colab, unit: 'CU', fetchedAt: '2026-12-09T05:00:00Z', status: 'ok' },
    { key: 'storage', amount: 2e7, unit: 'bytes', totalBytes: 3e13, fetchedAt: '2026-12-09T05:00:00Z', status: 'ok' },
  ];
  const feed = (providers) => ({ version: 1, fetchedAt: '2026-12-09T05:59:00Z', stale: false, providers });
  const peer = (id, colab, kind = 'benefits') => ({ id, kind, source: 'benefits', meters: meters(colab) });
  const items = usageItemsFromFeed(feed([
    peer('google-ai-ultra10-others', 10),
    peer('google-ai-ultra2-others', 2617.52),
    { id: 'google-ai-ultra-others', kind: 'benefits', source: 'benefits', meters: meters(2582.75) },
    peer('google-ai-ultra1-others', 1), peer('google-ai-ultra02-others', 2), peer('google-ai-ultra3-others', 3, 'quota'),
  ]), { now });
  const groups = [...new Set(items.filter((item) => /^google-ai-ultra\d*-others$/.test(item.group)).map((item) => item.group))];
  assert.deepEqual(groups, ['google-ai-ultra-others', 'google-ai-ultra2-others', 'google-ai-ultra10-others']);
  const peerItems = items.filter((item) => item.group === 'google-ai-ultra2-others');
  assert.deepEqual(peerItems.map((item) => item.id.split('.')[2]), ['api-credit', 'flow', 'flow-music', 'colab', 'storage']);
  for (const item of peerItems) {
    assert.equal(item.groupName, 'AI Ultra 2 (Others)');
    assert.ok(item.id.startsWith('provider.google-ai-ultra2-others.'));
  }
  assert.equal(byId(items, 'provider.google-ai-ultra2-others.colab').value, 2617.52);
  assert.equal(byId(items, 'provider.google-ai-ultra-others.colab').value, 2582.75, 'the primary keeps its own reading');
  assert.equal(byId(items, 'provider.google-ai-ultra2-others.storage').detail.totalBytes, 3e13);
  assert.equal(byId(items, 'provider.google-ai-ultra2-others.api-credit').nullReason, 'not_configured');
  assert.equal(byId(items, 'provider.google-ai-ultra2-others.api-credit').value, null, 'never a zero');
  assert.equal(byId(items, 'provider.google-ai-ultra2-others.flow').nullReason, 'auth_required');
  assert.equal(byId(items, 'provider.google-ai-ultra2-others.flow-music').nullReason, 'fetch_failed');
  assert.equal(items.some((item) => /google-ai-ultra(1|02|3)-others/.test(item.id)), false, 'invalid or non-benefits peers add nothing');
  // Absent peers add nothing; a duplicate peer row is rejected like any duplicate provider.
  const single = usageItemsFromFeed(feed([]), { now });
  assert.equal(single.some((item) => /google-ai-ultra\d+-others/.test(item.group ?? '')), false);
  assert.throws(() => usageItemsFromFeed(feed([peer('google-ai-ultra2-others', 1), peer('google-ai-ultra2-others', 2)]), { now }),
    (error) => error instanceof UsageFeedError && error.code === 'duplicate_provider');
});

test('AI Ultra (Others) maps code-owned benefit meters without prepaid/month-spend, applies monthly maximums, and never emits zero for unknown', () => {
  const now = Date.parse('2026-11-29T00:00:00Z');
  const feed = (meters) => ({ version: 1, fetchedAt: '2026-11-28T23:59:00Z', stale: false, providers: [
    { id: 'google-ai-ultra-others', kind: 'benefits', source: 'benefits', updatedAt: '2026-11-28T21:00:00Z', meters },
  ] });
  const items = usageItemsFromFeed(feed([
    { key: 'api-credit', amount: 17358.03, unit: 'jpy', grantedAmount: 17393, expiresOn: '2027-10-14', fetchedAt: '2026-11-28T21:00:00Z', status: 'ok' },
    { key: 'month-spend', amount: 3000, unit: 'jpy', grantedAmount: 15000, fetchedAt: '2026-11-28T21:00:00Z', status: 'ok' },
    { key: 'storage', amount: 5e11, unit: 'bytes', totalBytes: 3e13, fetchedAt: '2026-11-28T21:00:00Z', status: 'ok' },
    { key: 'flow', amount: 24500, unit: 'credits', status: 'ok', fetchedAt: '2026-11-28T21:00:00Z' },
    { key: 'flow-music', unit: 'credits', status: 'auth_required', fetchedAt: '2026-11-28T21:00:00Z' },
    { key: 'colab', amount: 1850, unit: 'CU', fetchedAt: '2026-11-18T21:00:00Z', status: 'ok' },
    { key: 'prepaid', amount: 800, unit: 'usd', fetchedAt: '2026-11-28T21:00:00Z', status: 'ok' },
    { key: 'unknown', amount: 1, unit: 'usd', fetchedAt: '2026-11-28T21:00:00Z', status: 'ok' },
  ]), { now });
  const benefits = items.filter((item) => item.group === 'google-ai-ultra-others');
  assert.deepEqual(benefits.map((item) => item.id.split('.')[2]),
    ['api-credit', 'flow', 'flow-music', 'colab', 'storage']);
  for (const item of benefits) assert.equal(item.groupName, 'AI Ultra (Others)');
  const credit = byId(items, 'provider.google-ai-ultra-others.api-credit');
  assert.equal(credit.value, 17358.03);
  assert.equal(credit.unit, 'jpy', 'the Developer Program credit is granted in yen');
  assert.equal(credit.observedAt, '2026-11-28T21:00:00Z');
  assert.deepEqual(credit.detail, { sourceKind: 'daily', grantedAmount: 17393, expiresOnUtc: '2027-10-14' });
  const flow = byId(items, 'provider.google-ai-ultra-others.flow');
  assert.equal(flow.value, 24500);
  assert.equal(flow.detail.grantedAmount, 25000);
  assert.equal(byId(items, 'provider.google-ai-ultra-others.storage').detail.totalBytes, 3e13);
  assert.equal(byId(items, 'provider.google-ai-ultra-others.flow-music').nullReason, 'auth_required');
  assert.equal(byId(items, 'provider.google-ai-ultra-others.flow-music').value, null);
  assert.equal(byId(items, 'provider.google-ai-ultra-others.colab').nullReason, 'freshness_unknown', 'older than eight days');
  assert.equal(items.some((item) => item.id.endsWith('.prepaid') || item.id.endsWith('.month-spend')), false);
  const none = usageItemsFromFeed({ version: 1, fetchedAt: '2026-11-28T23:59:00Z', providers: [] }, { now });
  assert.equal(none.filter((item) => item.group === 'google-ai-ultra-others' && item.value === null).length, 5);
});

test('Active ChatGPT Pro and Refuseless stay listed; unconfigured Refuseless reports not_configured (never zero)', () => {
  const unread = projection([
    { id: 'codex', name: 'Codex', available: false, reason: 'fetch_failed', updatedAt: null },
    { id: 'refuseless', name: 'Refuseless', available: false, reason: 'not_configured', updatedAt: null, source: 'live' },
  ]);
  assert.equal(byId(unread, 'provider.codex.quota').label, 'ChatGPT Pro');
  assert.equal(byId(unread, 'provider.codex.quota').availability, 'unavailable');
  const ref = byId(unread, 'provider.refuseless.balance');
  assert.equal(ref.label, 'Refuseless');
  assert.equal(ref.availability, 'unavailable');
  assert.equal(ref.nullReason, 'not_configured');
  assert.equal(ref.value, null);
  const reading = projection([
    { id: 'codex', available: true, source: 'live', updatedAt: '2026-10-29T04:58:00Z',
      windows: [{ label: 'Weekly', remaining: 80, windowMinutes: 10080, resetsAt: '2026-11-02T00:00:00Z' }] },
  ]);
  const plus = projection([{ id: 'codex-plus', available: true, source: 'live', updatedAt: '2026-10-29T04:58:00Z',
    windows: [{ label: 'Session', remaining: 77, windowMinutes: 300, resetsAt: '2026-10-29T07:00:00Z' },
      { label: 'Weekly', remaining: 64, windowMinutes: 10080, resetsAt: '2026-11-02T00:00:00Z' }] }]);
  assert.equal(byId(plus, 'provider.codex-plus.quota').label, 'ChatGPT Plus');
  assert.equal(byId(plus, 'provider.codex-plus.quota').detail.windows.length, 2);
  assert.equal(byId(plus, 'provider.codex.quota').availability, 'unavailable');
  assert.equal(byId(reading, 'provider.codex.quota').label, 'ChatGPT Pro');
  assert.equal(byId(reading, 'provider.codex.quota').value, 80);
  assert.equal(unavailableUsageItems().some(item => item.id === 'provider.codex.quota'), true,
    'active ChatGPT Pro keeps an unavailable placeholder when the feed is unreachable');
  assert.equal(unavailableUsageItems().some(item => item.id === 'provider.refuseless.balance'), true,
    'active Refuseless keeps an unavailable placeholder when the feed is unreachable');
});

test('Pi Google status nests per-account inside each Google AI Ultra item (from row.piGoogle or pi-google row)', () => {
  const items = projection([
    {
      id: 'google-ai-pro-ultra', name: 'Google AI Ultra', group: 'google-ai-pro', groupName: 'Google AI',
      kind: 'quota', source: 'agy-usage', available: true, active: true, updatedAt: '2026-10-29T04:58:00Z',
      windows: [{ label: '5時間', remaining: 75, windowMinutes: 300, resetsAt: '2026-10-29T08:00:00Z' }],
      piGoogle: {
        id: 'ultra', label: 'AI Ultra', state: 'exhausted', signedIn: true, ready: false,
        activeSessions: 0, perAccountCap: 3, cooldownUntil: '2026-11-01T08:00:00Z',
        cooldownKind: 'quota_exhausted', cooldownReason: 'monthly_third_party_allowance_exhausted',
        poolState: 'exhausted', fallbackProvider: 'antigravity', fallbackActive: true,
        fallbackAvailable: true, meterAvailable: false, updatedAt: '2026-10-29T04:58:00Z',
        freshUntil: '2026-10-29T05:08:00Z',
      },
    },
    {
      id: 'google-ai-pro-ultra2', name: 'Google AI Ultra 2', group: 'google-ai-pro', groupName: 'Google AI',
      kind: 'quota', source: 'agy-usage', available: true, active: false, updatedAt: '2026-10-29T04:58:00Z',
      windows: [{ label: '5時間', remaining: 90, windowMinutes: 300, resetsAt: '2026-10-29T08:00:00Z' }],
    },
    {
      id: 'pi-google', name: 'Pi Google', kind: 'status', source: 'pi-google-pool',
      available: true, updatedAt: '2026-10-29T04:58:00Z', freshUntil: '2026-10-29T05:08:00Z',
      poolState: 'cooling', reason: 'burst_rate_limit', fallbackActive: false,
      accounts: [
        { id: 'ultra2', label: 'AI Ultra 2', state: 'open', signedIn: true, ready: true, activeSessions: 1, perAccountCap: 3 },
      ],
    },
  ]);
  const u1 = byId(items, 'provider.google-ai-pro-ultra.quota');
  const u2 = byId(items, 'provider.google-ai-pro-ultra2.quota');
  assert.equal(u1.detail.piGoogle.id, 'ultra');
  assert.equal(u1.detail.piGoogle.state, 'exhausted');
  assert.equal(u1.detail.piGoogle.fallbackActive, true);
  assert.equal(u2.detail.piGoogle.id, 'ultra2');
  assert.equal(u2.detail.piGoogle.state, 'open');
  assert.equal(u2.detail.piGoogle.activeSessions, 1);
});

test('Web Gemini 5h and 7d sit inside each AI Ultra (N) (Others) card as percent-remaining quotas (2026-12-11)', () => {
  const web = (checkedAt, fiveRemaining, fiveReset) => ({ checkedAt, windows: [
    { id: '5h', windowMinutes: 300, remaining: fiveRemaining, ...(fiveReset ? { resetsAt: fiveReset } : {}) },
    { id: 'weekly', windowMinutes: 10080, remaining: 100, resetsAt: '2026-11-01T01:25:00Z' },
  ] });
  const items = projection([
    { id: 'google-ai-ultra-others', kind: 'benefits', available: true, meters: [],
      geminiWeb: web('2026-10-29T04:30:00Z', 99, '2026-10-29T07:25:00Z') },
    { id: 'google-ai-ultra2-others', kind: 'benefits', available: true, meters: [],
      geminiWeb: web('2026-10-29T04:31:00Z', 63) },
  ]);
  const five = byId(items, 'provider.google-ai-ultra-others.gemini-web-5h');
  assert.deepEqual([five.kind, five.unit, five.value, five.label, five.group, five.availability, five.observedAt],
    ['quota', 'percent', 99, 'Gemini Web 5h', 'google-ai-ultra-others', 'available', '2026-10-29T04:30:00Z']);
  assert.deepEqual(five.detail, { sourceKind: 'gemini-web',
    windows: [{ label: '5h', remainingPercent: 99, resetsAt: '2026-10-29T07:25:00Z', windowMinutes: 300 }] });
  const weekly = byId(items, 'provider.google-ai-ultra-others.gemini-web-weekly');
  assert.deepEqual([weekly.label, weekly.value, weekly.detail.windows[0].windowMinutes], ['Gemini Web 7d', 100, 10080]);
  const second = byId(items, 'provider.google-ai-ultra2-others.gemini-web-5h');
  assert.deepEqual([second.value, second.groupName, second.detail.windows[0].resetsAt], [63, 'AI Ultra 2 (Others)', null]);
});

test('a Web Gemini reading past its window age or its reset waits for the next read, never a stale number', () => {
  const card = (geminiWeb) => projection([{ id: 'google-ai-ultra-others', kind: 'benefits', available: true, meters: [], geminiWeb }]);
  const old = card({ checkedAt: '2026-10-29T01:30:00Z', windows: [
    { id: '5h', windowMinutes: 300, remaining: 99 }, { id: 'weekly', windowMinutes: 10080, remaining: 100 }] });
  const five = byId(old, 'provider.google-ai-ultra-others.gemini-web-5h');
  assert.deepEqual([five.availability, five.value, five.nullReason, five.detail], ['unavailable', null, 'freshness_unknown',
    { reasonCode: 'gemini_web_refresh_pending' }]);
  assert.equal(byId(old, 'provider.google-ai-ultra-others.gemini-web-weekly').availability, 'available', 'a 7d reading keeps 26h');
  const reset = card({ checkedAt: '2026-10-29T04:30:00Z', windows: [
    { id: '5h', windowMinutes: 300, remaining: 10, resetsAt: '2026-10-29T04:45:00Z' }] });
  assert.equal(byId(reset, 'provider.google-ai-ultra-others.gemini-web-5h').detail.reasonCode, 'gemini_web_refresh_pending');
  const unread = card({ checkedAt: '2026-10-29T04:30:00Z', windows: [{ id: '5h', windowMinutes: 300 },
    { id: 'weekly', windowMinutes: 300, remaining: 5 }] });
  for (const key of ['gemini-web-5h', 'gemini-web-weekly']) {
    assert.equal(byId(unread, `provider.google-ai-ultra-others.${key}`).nullReason, 'fetch_failed');
  }
  const none = card(undefined);
  assert.equal(none.some(item => item.id.includes('gemini-web')), false, 'a card without geminiWeb adds no row');
  assert.equal(unavailableUsageItems().some(item => item.id.includes('gemini-web')), false);
});
