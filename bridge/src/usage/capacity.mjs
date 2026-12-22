import { statfs } from 'node:fs/promises';
import { chmodSync, closeSync, mkdirSync, openSync, readFileSync, renameSync, writeSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { userInfo } from 'node:os';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { fileURLToPath } from 'node:url';
import { resolveStateDir } from '../config.mjs';
import { assertTestStateDir, laneEnabled } from '../lane/guard.mjs';
import { availableMemoryBytes } from './host.mjs';
import { googleConnection } from '../google/connection.mjs';
import { createUltraGoogleConnection, DRIVE_ACCOUNTS, matchesDriveAccount } from '../drive/google.mjs';
import { availableItem, unavailableItem, isoFromMs } from './items.mjs';

const CACHE_MS = 10_000;
const GOOGLE_QUOTA_DISK_CACHE_TTL_MS = 30_000;
const FRESH_MS = 10 * 60_000;
const MACBOOK_FRESH_MS = 24 * 60 * 60_000;
const GIB = 1024 ** 3;
const TIB = 1024 ** 4;
const ultraName = DRIVE_ACCOUNTS.find(a => a.id === 'ultra').name;
const definitions = [
  ['capacity.mac-mini.memory', 'Mac mini · Memory', 'Mac mini', 'memory', 'bridge-host-sampler'],
  ['capacity.mac-mini.ssd', 'Mac mini · SSD', 'Mac mini', 'ssd', 'filesystem'],
  ['capacity.google-drive', 'Google Drive', 'Google Drive', 'google-storage', 'google-drive'],
  ['capacity.google-drive.ultra', `Google Drive · ${ultraName}`, `Google Drive ${ultraName}`, 'google-storage', 'google-drive-ultra'],
  ['capacity.macbook.memory', 'MacBook · Memory', 'MacBook', 'memory', 'macbook-ssh'],
  ['capacity.macbook.ssd', 'MacBook · SSD', 'MacBook', 'ssd', 'macbook-ssh'],
  ['capacity.icloud', 'iCloud', 'iCloud', 'cloud', 'unsupported'],
].map(([id, label, deviceLabel, resourceType, source]) => ({ id, label, deviceLabel, resourceType, source, kind: 'capacity', unit: 'bytes' }));

function unavailable(def, reason = 'fetch_failed') {
  return unavailableItem({ ...def, reason });
}
function bytes(value) {
  const n = typeof value === 'string' && /^\d+$/.test(value) ? Number(value) : value;
  return Number.isSafeInteger(n) && n >= 0 ? n : null;
}
function project(def, sample, now) {
  if (!sample) return unavailable(def);
  if (sample.reason) return unavailable(def, sample.reason);
  const observed = Date.parse(sample.observedAt);
  const total = bytes(sample.totalBytes), available = bytes(sample.availableBytes), used = bytes(sample.usedBytes);
  if (!Number.isFinite(observed) || observed > now || total === null || total === 0 || available === null || used === null || available > total || (def.resourceType === 'google-storage' ? available !== Math.max(0, total - used) : used > total || used + available !== total)) return unavailable(def);
  const ultra = def.source === 'google-drive-ultra';
  // Ultra keeps at least 2 TiB free (hq/tools/STORAGE.md); below 1 TiB is critical.
  const warning = def.resourceType === 'ssd' ? 80 * GIB : ultra ? Math.min(2 * TIB, Math.floor(total * 0.1)) : def.resourceType === 'google-storage' ? Math.floor(total * 0.1) : null;
  const critical = def.resourceType === 'ssd' ? 40 * GIB : ultra ? Math.min(TIB, Math.floor(total * 0.05)) : def.resourceType === 'google-storage' ? Math.floor(total * 0.02) : null;
  const status = def.resourceType === 'google-storage' && !ultra
    ? used / total >= 0.98 ? 'critical' : used / total >= 0.90 ? 'warning' : 'normal'
    : critical !== null && available < critical ? 'critical' : warning !== null && available < warning ? 'warning' : warning !== null ? 'normal' : 'unknown';
  const driveUsage = bytes(sample.driveUsageBytes);
  const extra = def.resourceType === 'google-storage' ? { driveUsageBytes: driveUsage } : {};
  const freshUntil = observed + (def.source === 'macbook-ssh' ? MACBOOK_FRESH_MS : FRESH_MS);
  return availableItem({ ...def, value: used, observedAt: isoFromMs(observed), stale: now >= freshUntil,
    detail: { totalBytes: total, availableBytes: available, freshUntil: isoFromMs(freshUntil), deviceLabel: def.deviceLabel, resourceType: def.resourceType, status, warningFreeBytes: warning, criticalFreeBytes: critical, ...extra } });
}

function resolveQuotaCacheFile({ cacheFile, env = process.env, useDefaultDiskCache = false } = {}) {
  if (typeof cacheFile === 'string' && cacheFile.trim() !== '') {
    const target = resolve(cacheFile.trim());
    assertTestStateDir(dirname(target), env, [target]);
    return target;
  }
  if (!useDefaultDiskCache || process.env.NODE_TEST_CONTEXT !== undefined || laneEnabled(env)) {
    return null;
  }
  if (typeof env.LAA_BRIDGE_STATE_DIR === 'string' && env.LAA_BRIDGE_STATE_DIR.trim() !== '') {
    const target = join(resolve(env.LAA_BRIDGE_STATE_DIR.trim()), 'google-quota-cache.json');
    assertTestStateDir(dirname(target), env, [target]);
    return target;
  }
  return join(resolveStateDir(env), 'google-quota-cache.json');
}

function readQuotaDiskCache(file, expected, at, ttlMs) {
  if (!file || !(ttlMs > 0)) return null;
  try {
    const parsed = JSON.parse(readFileSync(file, 'utf8'));
    if (!parsed || typeof parsed !== 'object' || parsed.schema !== 1) return null;
    const entry = parsed.entries?.[expected];
    if (!entry || typeof entry !== 'object') return null;
    if (!Number.isFinite(entry.observedAtMs) || at < entry.observedAtMs || at - entry.observedAtMs >= ttlMs) return null;
    const totalBytes = bytes(entry.totalBytes);
    const usedBytes = bytes(entry.usedBytes);
    const availableBytes = bytes(entry.availableBytes);
    const driveUsageBytes = entry.driveUsageBytes === null ? null : bytes(entry.driveUsageBytes);
    if (totalBytes === null || totalBytes === 0 || usedBytes === null || availableBytes !== Math.max(0, totalBytes - usedBytes)) return null;
    if (entry.driveUsageBytes !== null && driveUsageBytes === null) return null;
    return { totalBytes, usedBytes, availableBytes, driveUsageBytes };
  } catch {
    return null;
  }
}

function writeQuotaDiskCache(file, expected, value, observedAtMs) {
  if (!file) return;
  try {
    let entries = {};
    try {
      const existing = JSON.parse(readFileSync(file, 'utf8'));
      if (existing && typeof existing === 'object' && existing.schema === 1 && existing.entries && typeof existing.entries === 'object') {
        entries = { ...existing.entries };
      }
    } catch { /* ignore missing or corrupt cache */ }
    entries[expected] = { ...value, observedAtMs };
    const dir = dirname(file);
    mkdirSync(dir, { recursive: true, mode: 0o700 });
    const tmp = `${file}.${process.pid}.${Math.random().toString(16).slice(2)}.tmp`;
    const fd = openSync(tmp, 'wx', 0o600);
    try {
      writeSync(fd, `${JSON.stringify({ schema: 1, entries })}\n`, 0, 'utf8');
    } finally {
      closeSync(fd);
    }
    renameSync(tmp, file);
    chmodSync(file, 0o600);
  } catch {
    // Disk quota caching is strictly best-effort; never fail a capacity read.
  }
}

export async function readGoogleCapacity({
  connection = googleConnection,
  expectedEmail = process.env.LAA_GOOGLE_DRIVE_EXPECTED_EMAIL,
  now = Date.now,
  env = process.env,
  cacheFile,
  cacheTtlMs = GOOGLE_QUOTA_DISK_CACHE_TTL_MS,
  bypassCache = false,
} = {}) {
  const expected = expectedEmail?.trim().toLowerCase();
  if (!expected) throw new Error('Google Drive account not configured');
  const resolvedCache = resolveQuotaCacheFile({
    cacheFile,
    env,
    useDefaultDiskCache: connection === googleConnection || (ultraConnection !== null && connection === ultraConnection),
  });
  if (!bypassCache) {
    const cached = readQuotaDiskCache(resolvedCache, expected, now(), cacheTtlMs);
    if (cached) return cached;
  }
  const url = 'https://www.googleapis.com/drive/v3/about?fields=user(emailAddress),storageQuota(limit,usage,usageInDrive)';
  let response;
  try {
    response = await connection.request(url, {}, 'drive');
  } catch (error) {
    if (error?.code !== 'drive_auth_required') throw error;
    // The shared connection invalidated a rejected cached access token; retry once with a fresh token.
    response = await connection.request(url, {}, 'drive');
  }
  const data = await connection.json(response, 'drive');
  const actual = data?.user?.emailAddress;
  if (!matchesDriveAccount(actual, expected)) throw new Error('account mismatch');
  const totalBytes = bytes(data.storageQuota?.limit), usedBytes = bytes(data.storageQuota?.usage);
  if (totalBytes === null || usedBytes === null) throw new Error('invalid quota');
  const result = { totalBytes, usedBytes, availableBytes: Math.max(0, totalBytes - usedBytes), driveUsageBytes: bytes(data.storageQuota?.usageInDrive) };
  writeQuotaDiskCache(resolvedCache, expected, result, now());
  return result;
}

// The Google AI Ultra 30 TB Drive (personal account, separate from Workspace).
// The connection is created on first use so importing this module never runs
// the 1Password helper; it shares the Drive screen's Ultra token cache file.
let ultraConnection = null;
export async function readUltraCapacity({ connection, expectedEmail = DRIVE_ACCOUNTS.find(a => a.id === 'ultra')?.expectedEmail, ...rest } = {}) {
  ultraConnection ??= connection ?? createUltraGoogleConnection();
  return readGoogleCapacity({ connection: connection ?? ultraConnection, expectedEmail, ...rest });
}

const execFileAsync = promisify(execFile);
const script = fileURLToPath(new URL('../../scripts/macbook-capacity.sh', import.meta.url));
const template = fileURLToPath(new URL('../../scripts/macbook-capacity.env.tpl', import.meta.url));

export function parseMacBookCapacity(output) {
  if (typeof output !== 'string') throw new Error('invalid sample');
  const match = /^__MEMORY__\n(\d+)\n__VM__\n([\s\S]+?)\n__DISK__\n([\s\S]+?)\s*$/.exec(output.replaceAll('\r\n', '\n'));
  if (!match) throw new Error('invalid sample');
  const totalMemory = bytes(match[1]);
  const availableMemory = availableMemoryBytes(match[2], totalMemory);
  const rows = match[3].split('\n');
  const disk = rows.length === 2 ? rows[1].trim().split(/\s+/) : [];
  const totalDisk = bytes(disk[1]), availableDisk = bytes(disk[3]);
  if (availableMemory === null || disk.length < 6 || totalDisk === null || totalDisk === 0 || availableDisk === null || availableDisk > totalDisk || !Number.isSafeInteger(totalDisk * 1024) || !Number.isSafeInteger(availableDisk * 1024)) throw new Error('invalid sample');
  return {
    memory: { totalBytes: totalMemory, availableBytes: availableMemory, usedBytes: totalMemory - availableMemory },
    ssd: { totalBytes: totalDisk * 1024, availableBytes: availableDisk * 1024, usedBytes: (totalDisk - availableDisk) * 1024 },
  };
}

export async function readMacBookCapacity({ exec = execFileAsync, env = process.env } = {}) {
  try {
    const { stdout } = await exec('/Users/laa/.config/laa/op-run-batch.sh', [template, script], {
      timeout: 35_000,
      maxBuffer: 64 * 1024,
      env: {
        ...env,
        PATH: `/opt/homebrew/bin:${env.PATH || '/usr/bin:/bin:/usr/sbin:/sbin'}`,
        USER: env.USER || userInfo().username,
        HOME: env.HOME || userInfo().homedir,
      },
    });
    return parseMacBookCapacity(stdout);
  } catch {
    throw new Error('MacBook capacity unavailable');
  }
}

export function createCapacitySource({ host, now = Date.now, cacheMs = CACHE_MS, diskStat = () => statfs('/'), google = readGoogleCapacity, ultra = readUltraCapacity, macbook = readMacBookCapacity } = {}) {
  // Reader slots: 0 Mac mini memory, 1 Mac mini SSD, 2 Workspace Drive, 3 MacBook, 4 Ultra Drive.
  const cached = [null, null, null, null, null];
  const inflight = [null, null, null, null, null];
  const attemptedAt = [null, null, null, null, null];
  const sampled = [0, 1, 2, 4];
  const slotOf = { 'capacity.mac-mini.memory': 0, 'capacity.mac-mini.ssd': 1, 'capacity.google-drive': 2, 'capacity.google-drive.ultra': 4 };
  let closed = false;
  const readers = [
    async () => {
      const { memory } = await host.read();
      if (memory.availability !== 'available') return { reason: memory.nullReason ?? 'fetch_failed' };
      return { totalBytes: memory.detail?.totalBytes, availableBytes: memory.detail?.availableBytes, usedBytes: memory.value, observedAt: memory.observedAt };
    },
    async () => {
      const s = await diskStat();
      const totalBytes = s.blocks * s.bsize, availableBytes = s.bavail * s.bsize;
      return { totalBytes, availableBytes, usedBytes: totalBytes - availableBytes };
    },
    google,
    macbook,
    ultra,
  ];
  function refresh(index) {
    if (closed || inflight[index]) return inflight[index];
    const started = now();
    attemptedAt[index] = started;
    inflight[index] = Promise.resolve().then(readers[index]).then(value => {
      const observedAt = value.observedAt ?? isoFromMs(started);
      if (index === 3 && ['capacity.macbook.memory', 'capacity.macbook.ssd'].some(id => project(definitions.find(d => d.id === id), { ...value[id.endsWith('memory') ? 'memory' : 'ssd'], observedAt }, now()).availability !== 'available')) throw new Error('invalid sample');
      if (!closed) cached[index] = { ...value, observedAt };
    }).catch(error => {
      if (!closed) cached[index] = { reason: /auth_required|invalid_grant|access_denied/.test(error?.code ?? '') ? 'auth_required' : 'fetch_failed' };
    }).finally(() => { inflight[index] = null; });
    return inflight[index];
  }
  return {
    read({ sample = true } = {}) {
      const at = now();
      for (const i of sample ? sampled : []) {
        const interval = i >= 2 ? 5 * 60_000 : cacheMs;
        if (attemptedAt[i] === null || at < attemptedAt[i] || at - attemptedAt[i] >= interval) refresh(i);
      }
      return definitions.map(def => {
        if (def.id in slotOf) return project(def, cached[slotOf[def.id]], at);
        if (def.source === 'unsupported') return unavailable(def, 'unsupported');
        const sample = cached[3];
        return project(def, sample?.reason ? sample : sample && { ...sample[def.id.endsWith('memory') ? 'memory' : 'ssd'], observedAt: sample.observedAt }, at);
      });
    },
    refresh,
    async refreshInstant() {
      const at = now();
      await Promise.all([0, 1].map(i => inflight[i] ??
        (attemptedAt[i] === null || at < attemptedAt[i] || at - attemptedAt[i] >= 1000 ? refresh(i) : null)));
    },
    refreshMacBook: () => refresh(3),
    close() { closed = true; },
  };
}
