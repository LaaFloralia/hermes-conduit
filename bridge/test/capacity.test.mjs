import { createHash } from 'node:crypto';
import { DRIVE_ACCOUNTS } from '../src/drive/google.mjs';
import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { createCapacitySource, readGoogleCapacity, readUltraCapacity, readMacBookCapacity, parseMacBookCapacity } from '../src/usage/capacity.mjs';
import { usageRoutes } from '../src/routes/usage.mjs';

const G = 1024 ** 3;
const T = 1024 ** 4;
const at = Date.parse('2026-11-08T00:00:00Z');
const memory = { availability: 'available', value: 6 * G, observedAt: new Date(at).toISOString(), detail: { totalBytes: 16 * G, availableBytes: 10 * G } };
const byId = items => new Map(items.map(item => [item.id, item]));
const create = (opts = {}) => createCapacitySource({ now: () => at, host: { read: async () => ({ memory }) }, diskStat: async () => ({ blocks: 100 * G, bavail: 80 * G, bsize: 1 }), google: async () => ({ totalBytes: 100, availableBytes: 40, usedBytes: 60 }), ultra: async () => ({ totalBytes: 30 * T, usedBytes: 300 * G, availableBytes: 30 * T - 300 * G, driveUsageBytes: 200 * G }), macbook: async () => ({ memory: { totalBytes: 16 * G, availableBytes: 10 * G, usedBytes: 6 * G }, ssd: { totalBytes: 100 * G, availableBytes: 50 * G, usedBytes: 50 * G } }), ...opts });
const settle = async source => { await Promise.all([0, 1, 2, 3, 4].map(i => source.refresh(i))); };

test('capacity projects validated bytes, thresholds and unsupported devices', async t => {
  const source = create(); t.after(source.close); await settle(source);
  const items = byId(source.read());
  assert.equal(items.get('capacity.mac-mini.memory').value, 6 * G);
  assert.equal(items.get('capacity.mac-mini.ssd').detail.status, 'normal');
  assert.equal(items.get('capacity.google-drive').value, 60);
  assert.equal(items.get('capacity.google-drive').detail.resourceType, 'google-storage');
  assert.equal(items.get('capacity.mac-mini.memory').detail.status, 'unknown');
  for (const [used, status] of [[89, 'normal'], [90, 'warning'], [97, 'warning'], [98, 'critical'], [101, 'critical']]) {
    const s = create({ google: async () => ({ totalBytes: 100, usedBytes: used, availableBytes: Math.max(0, 100 - used), driveUsageBytes: 12 }) }); t.after(s.close); await settle(s);
    const item = byId(s.read()).get('capacity.google-drive');
    assert.equal(item.detail.status, status);
    assert.equal(item.detail.driveUsageBytes, 12);
  }
  assert.equal(items.get('capacity.macbook.memory').value, 6 * G);
  assert.equal(items.get('capacity.macbook.ssd').value, 50 * G);
  assert.equal(items.get('capacity.icloud').value, null);
  for (const [free, status] of [[80 * G - 1, 'warning'], [40 * G, 'warning'], [40 * G - 1, 'critical']]) {
    const s = create({ diskStat: async () => ({ blocks: 100 * G, bavail: free, bsize: 1 }) }); t.after(s.close); await settle(s);
    assert.equal(byId(s.read()).get('capacity.mac-mini.ssd').detail.status, status);
  }
});

test('failures, malformed and future samples do not become numbers; old samples are stale', async t => {
  let time = at;
  const s = create({ now: () => time, google: async () => { throw new Error('failed'); }, diskStat: async () => ({ blocks: 1, bavail: 2, bsize: 1 }) }); t.after(s.close); await settle(s);
  let items = byId(s.read());
  assert.equal(items.get('capacity.google-drive').nullReason, 'fetch_failed');
  assert.equal(items.get('capacity.mac-mini.ssd').value, null);
  time += 10_000; items = byId(s.read());
  assert.equal(items.get('capacity.mac-mini.memory').stale, false);
  time = at + 600_000; items = byId(s.read());
  assert.equal(items.get('capacity.mac-mini.memory').stale, true);
  time = at - 1; assert.equal(byId(s.read()).get('capacity.mac-mini.memory').value, null);
});

test('Google capacity requires a configured account and accepts only its quota', async () => {
  const expectedEmail = '  OWNER@example.test  ';
  let requests = 0;
  const connection = { request: async () => { requests++; return {}; } };
  await assert.rejects(readGoogleCapacity({ connection, expectedEmail: '  ' }), /account not configured/);
  assert.equal(requests, 0);
  for (const emailAddress of ['other@example.test', null, 123]) {
    connection.json = async () => ({ user: { emailAddress }, storageQuota: { limit: '100', usage: '1' } });
    await assert.rejects(readGoogleCapacity({ connection, expectedEmail }), /account mismatch/);
  }
  connection.json = async () => ({ user: { emailAddress: 'owner@example.test' }, storageQuota: { limit: '100', usage: '60', usageInDrive: '15' } });
  assert.deepEqual(await readGoogleCapacity({ connection, expectedEmail }), { totalBytes: 100, usedBytes: 60, availableBytes: 40, driveUsageBytes: 15 });
  connection.json = async () => ({ user: { emailAddress: 'owner@example.test' }, storageQuota: {} });
  await assert.rejects(readGoogleCapacity({ connection, expectedEmail }), /invalid quota/);
});

test('capacity requests share inflight and do not wait', async t => {
  let resolve, calls = 0;
  const s = create({ google: () => { calls++; return new Promise(r => { resolve = r; }); } }); t.after(s.close);
  assert.equal(calls, 0);
  assert.equal(byId(s.read()).get('capacity.google-drive').value, null);
  await Promise.resolve();
  assert.equal(s.refresh(2), s.refresh(2));
  assert.equal(calls, 1);
  assert.equal(byId(s.read()).get('capacity.google-drive').value, null);
  resolve({ totalBytes: 100, usedBytes: 10, availableBytes: 90 }); await s.refresh(2);
  assert.equal(byId(s.read()).get('capacity.google-drive').value, 10);
});

test('usage returns capacity independently of a failed feed', async t => {
  const capacity = create(); await settle(capacity);
  const routes = usageRoutes({ now: () => at, fetcher: async () => { throw Error('offline'); }, capacitySource: capacity });
  t.after(capacity.close);
  const result = await routes.find(route => route.path === '/v1/usage').handler();
  assert.equal(byId(result.data.items).get('capacity.mac-mini.memory').value, 6 * G);
  assert.equal(byId(result.data.items).get('provider.claude.quota').value, null);
});


test('lazy cache intervals and close do not publish pending results', async t => {
  let time = at, calls = 0, done;
  const s = create({ now: () => time, google: async () => { calls++; return { totalBytes: 100, usedBytes: 10, availableBytes: 90 }; } }); t.after(s.close);
  s.read(); await settle(s);
  time += 10_000; s.read(); await s.refresh(0); await s.refresh(1);
  assert.equal(calls, 1);
  time = at + 300_000; s.read(); await s.refresh(2); assert.equal(calls, 2);
  const closed = create({ google: () => new Promise(resolve => { done = resolve; }) });
  closed.read(); await Promise.resolve(); const pending = closed.refresh(2); closed.close();
  done({ totalBytes: 100, usedBytes: 10, availableBytes: 90 }); await pending;
  assert.equal(byId(closed.read()).get('capacity.google-drive').value, null);
});

const macbookOutput = `__MEMORY__
17179869184
__VM__
Mach Virtual Memory Statistics: (page size of 16384 bytes)
Pages free:                               100.
Pages inactive:                           200.
Pages speculative:                         50.
__DISK__
Filesystem 1024-blocks Used Available Capacity iused ifree %iused Mounted on
/dev/disk3s5 500000000 120000000 100000000 55% 100 200 10% /System/Volumes/Data
`;

test('MacBook fixture uses host memory formula and Data-volume available bytes', async () => {
  const sample = parseMacBookCapacity(macbookOutput);
  assert.deepEqual(sample.memory, { totalBytes: 17179869184, availableBytes: 350 * 16384, usedBytes: 17179869184 - 350 * 16384 });
  assert.deepEqual(sample.ssd, { totalBytes: 500000000 * 1024, availableBytes: 100000000 * 1024, usedBytes: 400000000 * 1024 });
  let seen;
  const result = await readMacBookCapacity({ exec: async (...args) => { seen = args; return { stdout: macbookOutput }; } });
  assert.deepEqual(result, sample);
  assert.equal(seen[0], '/Users/laa/.config/laa/op-run-batch.sh');
  assert.equal(seen[1].length, 2);
  assert.equal(seen[2].timeout, 35000);
});

test('MacBook parser rejects partial, malformed and overflow responses; timeout is generic', async () => {
  for (const output of ['', macbookOutput.replace('Pages inactive:', 'Pages missing:'), macbookOutput.split('__DISK__')[0], macbookOutput.replace('500000000', '99999999999999999'), macbookOutput.replace('100000000 55%', '600000000 55%')]) assert.throws(() => parseMacBookCapacity(output));
  await assert.rejects(readMacBookCapacity({ exec: async () => { throw new Error('secret stderr'); } }), { message: 'MacBook capacity unavailable' });
});

test('MacBook samples only on the routine path, single-flight, and fails as a pair', async t => {
  let time = at, calls = 0, resolve;
  const source = create({ now: () => time, macbook: () => { calls++; return new Promise(r => { resolve = r; }); } }); t.after(source.close);
  source.read(); source.read({ force: true }); await Promise.resolve();
  assert.equal(calls, 0);
  const pending = source.refreshMacBook();
  assert.equal(pending, source.refreshMacBook());
  await Promise.resolve(); assert.equal(calls, 1);
  resolve(parseMacBookCapacity(macbookOutput)); await pending;
  let result = byId(source.read());
  assert.equal(result.get('capacity.macbook.memory').availability, 'available');
  assert.equal(result.get('capacity.macbook.ssd').availability, 'available');
  time += 300_000; source.read(); source.read({ force: true }); await Promise.resolve();
  assert.equal(calls, 1);
  const second = source.refreshMacBook(); await Promise.resolve(); assert.equal(calls, 2);
  resolve({ memory: parseMacBookCapacity(macbookOutput).memory }); await second;
  result = byId(source.read());
  assert.equal(result.get('capacity.macbook.memory').value, null); assert.equal(result.get('capacity.macbook.ssd').value, null);
  const stale = create({ now: () => time, macbook: async () => parseMacBookCapacity(macbookOutput) }); t.after(stale.close);
  await stale.refreshMacBook(); time += 600_000;
  assert.equal(byId(stale.read()).get('capacity.macbook.memory').stale, false);
  time += 86_400_000; result = byId(stale.read());
  assert.equal(result.get('capacity.macbook.memory').stale, true); assert.equal(result.get('capacity.macbook.ssd').stale, true);
  const failed = create({ macbook: async () => { throw new Error('timeout'); } }); t.after(failed.close); failed.read(); await failed.refresh(3);
  result = byId(failed.read()); assert.equal(result.get('capacity.macbook.memory').value, null); assert.equal(result.get('capacity.macbook.ssd').value, null);
});

test('MacBook credential helper receives its CLI path and login identity under launchd', async () => {
  let options;
  await readMacBookCapacity({ env: { PATH: '/usr/bin:/bin:/usr/sbin:/sbin' }, exec: async (_cmd, _args, opts) => { options = opts; return { stdout: macbookOutput }; } });
  assert.ok(options.env.PATH.split(':').includes('/opt/homebrew/bin'));
  assert.ok(options.env.USER);
  assert.ok(options.env.HOME.startsWith('/'));
  assert.equal(options.env.OP_SERVICE_ACCOUNT_TOKEN, undefined);
  assert.equal(options.env.MACBOOK_PASSWORD, undefined);
});

test('Ultra Drive capacity is its own row with 2 TiB / 1 TiB free thresholds', async t => {
  const source = create(); t.after(source.close); await settle(source);
  const items = source.read();
  const ids = items.map(item => item.id);
  assert.equal(ids.indexOf('capacity.google-drive.ultra'), ids.indexOf('capacity.google-drive') + 1);
  const item = byId(items).get('capacity.google-drive.ultra');
  assert.equal(item.availability, 'available');
  assert.equal(item.value, 300 * G);
  assert.equal(item.detail.totalBytes, 30 * T);
  assert.equal(item.detail.resourceType, 'google-storage');
  assert.equal(item.detail.deviceLabel, 'Google Drive ' + DRIVE_ACCOUNTS[1].name);
  assert.equal(item.detail.driveUsageBytes, 200 * G);
  assert.equal(item.detail.warningFreeBytes, 2 * T);
  assert.equal(item.detail.criticalFreeBytes, T);
  assert.equal(item.detail.status, 'normal');
  assert.equal(byId(items).get('capacity.google-drive').value, 60);
  for (const [free, status] of [[2 * T, 'normal'], [2 * T - 1, 'warning'], [T, 'warning'], [T - 1, 'critical']]) {
    const s = create({ ultra: async () => ({ totalBytes: 30 * T, usedBytes: 30 * T - free, availableBytes: free }) }); t.after(s.close); await settle(s);
    assert.equal(byId(s.read()).get('capacity.google-drive.ultra').detail.status, status);
  }
});

test('Ultra Drive auth or fetch failure stays a quiet unavailable row and never blocks', async t => {
  for (const [error, reason] of [[Object.assign(new Error('x'), { code: 'drive_auth_required' }), 'auth_required'], [new Error('offline'), 'fetch_failed']]) {
    const s = create({ ultra: async () => { throw error; } }); t.after(s.close); await settle(s);
    const items = byId(s.read());
    assert.equal(items.get('capacity.google-drive.ultra').value, null);
    assert.equal(items.get('capacity.google-drive.ultra').nullReason, reason);
    assert.equal(items.get('capacity.google-drive').value, 60);
  }
  let calls = 0;
  const pending = create({ ultra: () => { calls++; return new Promise(() => {}); } }); t.after(pending.close);
  assert.equal(byId(pending.read()).get('capacity.google-drive.ultra').value, null);
  await Promise.resolve();
  pending.read();
  assert.equal(calls, 1);
});

test('readUltraCapacity checks the Ultra account email', async () => {
  const connection = { request: async () => ({}), json: async () => ({ user: { emailAddress: 'someone@example.test' }, storageQuota: { limit: '100', usage: '1' } }) };
  await assert.rejects(readUltraCapacity({ connection }), /account mismatch/);
  connection.json = async () => ({ user: { emailAddress: 'ULTRA@example.test' }, storageQuota: { limit: '100', usage: '1', usageInDrive: '1' } });
  const hash = 'sha256:' + createHash('sha256').update('ultra@example.test').digest('hex');
  assert.equal((await readUltraCapacity({ connection, expectedEmail: hash })).totalBytes, 100);
  await assert.rejects(readUltraCapacity({ connection, expectedEmail: hash + '0' }), /account mismatch/);
  assert.deepEqual(await readUltraCapacity({ connection, expectedEmail: 'ultra@example.test' }), { totalBytes: 100, usedBytes: 1, availableBytes: 99, driveUsageBytes: 1 });
});

test('readGoogleCapacity uses short-TTL disk cache per account and retries once on drive_auth_required', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-capacity-cache-'));
  try {
    const cacheFile = join(dir, 'google-quota-cache.json');
    let time = at;
    let calls = 0;
    let failFirst = true;
    const connection = {
      request: async () => {
        calls += 1;
        if (failFirst) {
          failFirst = false;
          throw Object.assign(new Error('expired'), { code: 'drive_auth_required' });
        }
        return {};
      },
      json: async () => ({ user: { emailAddress: 'owner@example.test' }, storageQuota: { limit: '100', usage: String(20 + calls), usageInDrive: '10' } }),
    };
    // First call hits 401 once, retries, succeeds and writes cache.
    const first = await readGoogleCapacity({ connection, expectedEmail: 'owner@example.test', now: () => time, cacheFile });
    assert.equal(calls, 2);
    assert.deepEqual(first, { totalBytes: 100, usedBytes: 22, availableBytes: 78, driveUsageBytes: 10 });

    // Within 30s TTL: returns cached value with 0 extra requests.
    time += 29_999;
    const second = await readGoogleCapacity({ connection, expectedEmail: 'owner@example.test', now: () => time, cacheFile });
    assert.equal(calls, 2);
    assert.deepEqual(second, first);

    // bypassCache forces a fresh fetch.
    const forced = await readGoogleCapacity({ connection, expectedEmail: 'owner@example.test', now: () => time, cacheFile, bypassCache: true });
    assert.equal(calls, 3);
    assert.deepEqual(forced, { totalBytes: 100, usedBytes: 23, availableBytes: 77, driveUsageBytes: 10 });

    // After 30s TTL: refreshes automatically.
    time += 30_000;
    const refreshed = await readGoogleCapacity({ connection, expectedEmail: 'owner@example.test', now: () => time, cacheFile });
    assert.equal(calls, 4);
    assert.deepEqual(refreshed, { totalBytes: 100, usedBytes: 24, availableBytes: 76, driveUsageBytes: 10 });

    // Different account email does not collide in cache.
    connection.json = async () => ({ user: { emailAddress: 'other@example.test' }, storageQuota: { limit: '200', usage: '50', usageInDrive: '40' } });
    const other = await readGoogleCapacity({ connection, expectedEmail: 'other@example.test', now: () => time, cacheFile });
    assert.equal(calls, 5);
    assert.deepEqual(other, { totalBytes: 200, usedBytes: 50, availableBytes: 150, driveUsageBytes: 40 });
    // Original account still hits cache.
    const stillCached = await readGoogleCapacity({ connection, expectedEmail: 'owner@example.test', now: () => time, cacheFile });
    assert.equal(calls, 5);
    assert.deepEqual(stillCached, refreshed);

    // Corrupt cache file is silently ignored and overwritten on next read.
    writeFileSync(cacheFile, '{not-json');
    connection.json = async () => ({ user: { emailAddress: 'owner@example.test' }, storageQuota: { limit: '100', usage: '30', usageInDrive: '12' } });
    const recovered = await readGoogleCapacity({ connection, expectedEmail: 'owner@example.test', now: () => time, cacheFile });
    assert.equal(calls, 6);
    assert.deepEqual(recovered, { totalBytes: 100, usedBytes: 30, availableBytes: 70, driveUsageBytes: 12 });
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
