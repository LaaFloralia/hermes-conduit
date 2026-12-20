// Bounded, read-only, privacy-safe snapshot reader for the live build
// environments shown in the Sessions header:
//   - Xcode Cloud (`~/.local/state/laa-xcc/ledger.json`)
//   - Grok Build Mac VM (`~/.local/state/laa-xcc/grok-vm-ledger.json` + optional
//     `grok-vm-active.json` concurrent lease file)
//   - Mac mini local build slot (`/tmp/laa-xcodebuild-slots/holder.json`)
//
// Reads only local files with O_NOFOLLOW | O_NONBLOCK, caps bytes before
// reading, and memoizes by (dev, ino, size, mtimeMs, ctimeMs). Never spawns
// subprocesses, never calls external APIs, and never emits URLs, local paths,
// emails, or tokens on the wire.
//
// Epistemic rule: only a readable, valid, non-stale source may report `idle`.
// Missing, denied, corrupt, symlinked, or unconfigured sources report
// `unavailable`.

import { constants } from 'node:fs';
import { lstat, open } from 'node:fs/promises';
import { homedir } from 'node:os';
import { basename, dirname, join } from 'node:path';
import { etagForJson } from '../routes/etag.mjs';

export const BUILD_ENV_SCHEMA = 'laa.build-env.v1';

export const DEFAULT_FREE_MINUTES = 25 * 60;
export const DEFAULT_RELEASE_RESERVE_MINUTES = 300;
export const DEFAULT_CAPTURE_RESERVE_MINUTES = 450;
export const DEFAULT_FALLBACK_THRESHOLD_MINUTES = 60;
export const DEFAULT_ESTIMATE_MINUTES = 60;
export const DEFAULT_WATCHDOG_QUEUED_MINUTES = 60;
export const DEFAULT_WATCHDOG_RUNNING_MINUTES = 150;
export const DEFAULT_BUILD_SLOT_DIR = '/tmp/laa-xcodebuild-slots';
export const DEFAULT_XCC_CONFIG_FILE = '/Users/laa/hq/harness/xcode-cloud/xcode-cloud.json';

export const MAX_XCC_LEDGER_BYTES = 4 * 1024 * 1024;
export const MAX_GROK_LEDGER_BYTES = 2 * 1024 * 1024;
export const MAX_GROK_ACTIVE_BYTES = 256 * 1024;
export const MAX_SLOT_HOLDER_BYTES = 64 * 1024;
export const MAX_XCC_CONFIG_BYTES = 512 * 1024;

const MAX_ACTIVE_ITEMS = 6;
const ISO_TIMESTAMP_RE = /^((?!0000)\d{4}-\d{2}-\d{2})T(?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d(?:\.(\d{1,9}))?(?:Z|[+-]\d{2}:\d{2})$/;
const TOKEN_RE = /^[A-Za-z0-9._:-]{1,64}$/;
const LEASE_ID_RE = /^[A-Za-z0-9._:-]{3,80}$/;
const SLOT_PRIORITIES = new Set(['release', 'quick', 'unsigned']);
const EMAIL_RE = /\b[^\s@]+@[^\s@]+\.[^\s@]{2,}\b/;
const URL_RE = /\bhttps?:\/\//i;
const LOCAL_PATH_RE = /(?:^|[\s(`'"[\]=:])(?:~\/|\/(?:Users|var|tmp|etc|Volumes|Applications|Library|private|home|opt|root)\/|[A-Za-z]:\\)/;
const SECRET_TOKEN_RE = /\b(?:sk-[A-Za-z0-9_-]{8,}|pk_[A-Za-z0-9_-]{8,}|rk_[A-Za-z0-9_-]{8,}|gh[pousr]_[A-Za-z0-9]{10,}|github_pat_[A-Za-z0-9_]{10,}|AIza[A-Za-z0-9_-]{10,}|xox[baprs]-[A-Za-z0-9-]{8,}|AKIA[0-9A-Z]{16}|Bearer\s+[A-Za-z0-9._~+/-]{8,}|op:\/\/[^\s]+)\b/i;
const POOL_PCT_RE = /(?:Premium\s+|Grok\s+Build\s+)(\d+(?:\.\d+)?)%/i;
const POOL_WEEKLY_PCT_RE = /(\d+(?:\.\d+)?)%\s*weekly/i;

function isPlainObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

function round2(value) {
  return Math.round(value * 100) / 100;
}

function parseIsoMs(value) {
  const match = typeof value === 'string' && ISO_TIMESTAMP_RE.exec(value);
  if (!match) return null;
  const [, date] = match;
  const midnight = Date.parse(`${date}T00:00:00Z`);
  const ms = Date.parse(value);
  if (!Number.isFinite(midnight) || !Number.isFinite(ms)) return null;
  const utcYear = new Date(ms).getUTCFullYear();
  if (!(utcYear >= 1 && utcYear <= 9999)) return null;
  if (new Date(midnight).toISOString().slice(0, 10) !== date) return null;
  return ms;
}

function toIsoOrNull(ms) {
  if (typeof ms !== 'number' || !Number.isFinite(ms)) return null;
  return new Date(ms).toISOString();
}

function isSensitive(text) {
  return EMAIL_RE.test(text) || URL_RE.test(text) || LOCAL_PATH_RE.test(text) || SECRET_TOKEN_RE.test(text);
}

function sanitizeToken(raw, fallback = 'unknown') {
  if (typeof raw !== 'string') return fallback;
  const trimmed = raw.trim();
  if (!TOKEN_RE.test(trimmed) || isSensitive(trimmed)) return fallback;
  return trimmed;
}

function sanitizeLeaseId(raw) {
  if (typeof raw !== 'string') return null;
  const trimmed = raw.trim();
  if (!LEASE_ID_RE.test(trimmed) || isSensitive(trimmed)) return null;
  return trimmed;
}

function extractPoolUsedPct(raw) {
  if (typeof raw !== 'string' || !raw.trim()) return null;
  const match = POOL_WEEKLY_PCT_RE.exec(raw) || POOL_PCT_RE.exec(raw);
  if (!match) return null;
  const num = Number(match[1]);
  if (!Number.isFinite(num) || num < 0 || num > 100) return null;
  return round2(num);
}

function defaultIsPidAlive(pid) {
  if (!Number.isInteger(pid) || pid <= 0) return false;
  try {
    process.kill(pid, 0);
    return true;
  } catch (error) {
    return error?.code === 'EPERM';
  }
}

function mapFsError(error) {
  const code = error?.code;
  if (code === 'ENOENT' || code === 'ENOTDIR') return { status: 'missing', code: 'state_missing' };
  if (code === 'EACCES' || code === 'EPERM') return { status: 'permission_denied', code: 'permission_denied' };
  if (code === 'ELOOP') return { status: 'corrupt', code: 'symlink_rejected' };
  return { status: 'unreadable', code: 'io_error' };
}

function createMemoizedFileReader() {
  const cache = new Map();

  async function readProjected(dir, filename, maxBytes, project) {
    if (!dir) return { status: 'unconfigured', code: 'source_unconfigured' };
    try {
      const dirStat = await lstat(dir);
      if (dirStat.isSymbolicLink()) return { status: 'corrupt', code: 'symlink_rejected' };
      if (!dirStat.isDirectory()) return { status: 'corrupt', code: 'invalid_schema' };
    } catch (error) {
      cache.delete(join(dir, filename));
      return mapFsError(error);
    }

    const filePath = join(dir, filename);
    let handle;
    try {
      handle = await open(filePath, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
      const stat = await handle.stat();
      if (!stat.isFile()) {
        cache.delete(filePath);
        return { status: 'corrupt', code: 'invalid_schema' };
      }
      if (stat.size > maxBytes) {
        cache.delete(filePath);
        return { status: 'corrupt', code: 'file_too_large' };
      }
      const stamp = `${stat.dev}:${stat.ino}:${stat.size}:${stat.mtimeMs}:${stat.ctimeMs}`;
      const hit = cache.get(filePath);
      if (hit && hit.stamp === stamp) {
        return hit.result;
      }
      const chunkSize = Math.min(maxBytes + 1, Math.max(4096, Math.min(stat.size + 1, 256 * 1024)));
      const chunks = [];
      let total = 0;
      while (total <= maxBytes) {
        const remaining = (maxBytes + 1) - total;
        const buf = Buffer.alloc(Math.min(chunkSize, remaining));
        const { bytesRead } = await handle.read(buf, 0, buf.length, null);
        if (!bytesRead) break;
        chunks.push(bytesRead === buf.length ? buf : buf.subarray(0, bytesRead));
        total += bytesRead;
      }
      if (total > maxBytes) {
        cache.delete(filePath);
        return { status: 'corrupt', code: 'file_too_large' };
      }
      const text = chunks.length === 1 ? chunks[0].toString('utf8') : Buffer.concat(chunks, total).toString('utf8');
      let parsed;
      try {
        parsed = JSON.parse(text);
      } catch {
        cache.delete(filePath);
        return { status: 'corrupt', code: 'corrupt_json' };
      }
      const result = project(parsed, stat.mtimeMs);
      cache.set(filePath, { stamp, result });
      return result;
    } catch (error) {
      cache.delete(filePath);
      return mapFsError(error);
    } finally {
      await handle?.close().catch(() => {});
    }
  }

  return { readProjected };
}

function projectXccLedger(raw, mtimeMs) {
  if (!isPlainObject(raw) || raw.schema !== 'laa.xcc-ledger.v1' || !isPlainObject(raw.runs)) {
    return { status: 'corrupt', code: 'invalid_schema' };
  }
  const runs = [];
  for (const [runId, entry] of Object.entries(raw.runs)) {
    if (!isPlainObject(entry)) continue;
    const progress = typeof entry.executionProgress === 'string'
      ? entry.executionProgress.trim().toUpperCase()
      : 'UNKNOWN';
    const completion = typeof entry.completionStatus === 'string'
      ? entry.completionStatus.trim().toUpperCase()
      : null;
    const createdAtMs = parseIsoMs(entry.createdDate);
    const startedAtMs = parseIsoMs(entry.startedDate);
    const finishedAtMs = parseIsoMs(entry.finishedDate);
    const month = typeof entry.month === 'string' && /^\d{4}-\d{2}$/.test(entry.month)
      ? entry.month
      : (createdAtMs !== null ? new Date(createdAtMs).toISOString().slice(0, 7) : null);
    const computeMinutes = (typeof entry.computeMinutes === 'number' && Number.isFinite(entry.computeMinutes) && entry.computeMinutes >= 0)
      ? entry.computeMinutes
      : 0;
    runs.push({
      id: sanitizeToken(runId, 'run'),
      app: sanitizeToken(entry.app, 'unknown'),
      kind: sanitizeToken(entry.kind, 'unknown'),
      progress,
      completion,
      month,
      computeMinutes,
      createdAtMs,
      startedAtMs,
      finishedAtMs,
    });
  }
  return {
    status: 'ok',
    data: {
      runs,
      mtimeMs: Number.isFinite(mtimeMs) ? mtimeMs : null,
    },
  };
}

function projectGrokLedger(raw, mtimeMs) {
  if (!isPlainObject(raw) || raw.schema !== 'laa.grok-mac-vm-ledger.v1' || !Array.isArray(raw.receipts)) {
    return { status: 'corrupt', code: 'invalid_schema' };
  }
  let latest = null;
  let latestMs = -1;
  for (const entry of raw.receipts) {
    if (!isPlainObject(entry)) continue;
    const recordedAtMs = parseIsoMs(entry.recordedAt);
    const item = {
      app: sanitizeToken(entry.app, 'unknown'),
      kind: sanitizeToken(entry.kind, 'unknown'),
      status: sanitizeToken(entry.status, 'UNKNOWN').toUpperCase(),
      recordedAtMs,
      poolUsedPct: extractPoolUsedPct(entry.poolUsage),
    };
    const rankMs = recordedAtMs ?? 0;
    if (latest === null || rankMs >= latestMs) {
      latest = item;
      latestMs = rankMs;
    }
  }
  return {
    status: 'ok',
    data: {
      totalReceipts: raw.receipts.length,
      latest,
      mtimeMs: Number.isFinite(mtimeMs) ? mtimeMs : null,
    },
  };
}

function projectGrokActive(raw, mtimeMs) {
  if (!isPlainObject(raw) || raw.schema !== 'laa.grok-mac-vm-active.v1' || !Array.isArray(raw.leases)) {
    return { status: 'corrupt', code: 'invalid_schema' };
  }
  const leases = [];
  for (const entry of raw.leases) {
    if (!isPlainObject(entry)) continue;
    const leaseId = sanitizeLeaseId(entry.leaseId);
    const expiresAtMs = parseIsoMs(entry.expiresAt);
    if (!leaseId || expiresAtMs === null) continue;
    leases.push({
      leaseId,
      app: sanitizeToken(entry.app, 'unknown'),
      kind: sanitizeToken(entry.kind, 'unknown'),
      fixtureRepro: entry.fixtureRepro === true,
      startedAtMs: parseIsoMs(entry.startedAt),
      expiresAtMs,
    });
  }
  return {
    status: 'ok',
    data: {
      leases,
      mtimeMs: Number.isFinite(mtimeMs) ? mtimeMs : null,
    },
  };
}

function projectSlotHolder(raw) {
  if (!isPlainObject(raw)) return { status: 'corrupt', code: 'invalid_schema' };
  const pid = raw.pid;
  if (!Number.isInteger(pid) || pid <= 0) return { status: 'corrupt', code: 'invalid_schema' };
  const priority = typeof raw.priority === 'string' && SLOT_PRIORITIES.has(raw.priority)
    ? raw.priority
    : 'unknown';
  const label = typeof raw.label === 'string' ? sanitizeToken(raw.label, 'build') : null;
  const startedAtMs = typeof raw.startedAt === 'number' && Number.isFinite(raw.startedAt) && raw.startedAt > 0
    ? Math.round(raw.startedAt * 1000)
    : parseIsoMs(raw.startedAt);
  return {
    status: 'ok',
    data: { pid, priority, label, startedAtMs },
  };
}

function projectXccConfig(raw) {
  if (!isPlainObject(raw) || raw.schema !== 'laa.xcode-cloud-config.v2') {
    return { status: 'corrupt', code: 'invalid_schema' };
  }
  const gh = isPlainObject(raw.grokMacVm) && isPlainObject(raw.grokMacVm.githubApp)
    ? raw.grokMacVm.githubApp
    : {};
  const selectedCount = Array.isArray(gh.selectedRepositories)
    ? gh.selectedRepositories.filter((r) => typeof r === 'string' && r.trim().length > 0).length
    : 0;
  const githubAppAuthorized = gh.authorized === true && selectedCount > 0;
  return {
    status: 'ok',
    data: { githubAppAuthorized, selectedCount },
  };
}

const RELEASE_USAGE_KINDS = new Set(['testflight', 'archive-ios', 'archive-catalyst']);

function evaluateXcodeCloud({
  ledgerRes,
  nowMs,
  freeMinutes,
  releaseOnlyDefault,
  releaseReserveMinutes,
  captureReserveMinutes,
  fallbackThresholdMinutes,
  estimateMinutes,
  maxQueuedMinutes,
  maxRunningMinutes,
}) {
  const baseBudget = {
    freeMinutes,
    measuredMinutes: null,
    releaseMinutes: null,
    nonReleaseMinutes: null,
    remainingFreeMinutes: null,
    effectiveRemainingFreeMinutes: null,
    releaseReserveMinutes,
    captureReserveMinutes,
    fallbackThresholdMinutes,
    releaseOnlyDefault,
  };
  if (ledgerRes.status !== 'ok') {
    return {
      state: 'unavailable',
      reason: ledgerRes.code,
      sourceStatus: ledgerRes.status,
      parallelSupported: true,
      releaseAvailable: false,
      nonReleasePolicy: releaseOnlyDefault ? 'release_only_default' : 'reserve_protected',
      runningCount: 0,
      queuedCount: 0,
      stuckCount: 0,
      activeRuns: [],
      lastRun: null,
      budget: baseBudget,
      updatedAt: null,
    };
  }

  const currentMonth = new Date(nowMs).toISOString().slice(0, 7);
  let measuredMinutes = 0;
  let releaseMinutes = 0;
  let nonReleaseMinutes = 0;
  let runningCount = 0;
  let queuedCount = 0;
  let stuckCount = 0;
  const activeRuns = [];
  let lastFinished = null;
  let lastFinishedMs = -1;

  for (const run of ledgerRes.data.runs) {
    if (run.progress === 'COMPLETE') {
      if (run.month === currentMonth) {
        measuredMinutes += run.computeMinutes;
        if (RELEASE_USAGE_KINDS.has(run.kind)) releaseMinutes += run.computeMinutes;
        else nonReleaseMinutes += run.computeMinutes;
      }
      const finMs = run.finishedAtMs ?? run.createdAtMs ?? 0;
      if (lastFinished === null || finMs >= lastFinishedMs) {
        lastFinished = run;
        lastFinishedMs = finMs;
      }
      continue;
    }

    const isQueued = run.progress === 'PENDING' || run.progress === 'QUEUED';
    const refMs = run.startedAtMs ?? run.createdAtMs;
    const maxAgeMs = (isQueued ? maxQueuedMinutes : maxRunningMinutes) * 60 * 1000;
    const stuck = refMs !== null && (nowMs - refMs) > maxAgeMs;
    if (stuck) stuckCount += 1;
    if (isQueued) queuedCount += 1;
    else runningCount += 1;

    activeRuns.push({
      app: run.app,
      kind: run.kind,
      progress: run.progress,
      startedAt: toIsoOrNull(run.startedAtMs ?? run.createdAtMs),
      stuck,
      _sortMs: run.startedAtMs ?? run.createdAtMs ?? 0,
    });
  }

  activeRuns.sort((a, b) => b._sortMs - a._sortMs || a.app.localeCompare(b.app));
  const compactActive = activeRuns.slice(0, MAX_ACTIVE_ITEMS).map(({ _sortMs, ...rest }) => rest);

  measuredMinutes = round2(measuredMinutes);
  releaseMinutes = round2(releaseMinutes);
  nonReleaseMinutes = round2(nonReleaseMinutes);
  const remainingFreeMinutes = round2(Math.max(0, freeMinutes - measuredMinutes));
  const reservedRunning = round2((runningCount + queuedCount) * estimateMinutes);
  const effectiveRemainingFreeMinutes = round2(Math.max(0, remainingFreeMinutes - reservedRunning));

  let state;
  let reason = null;
  if (stuckCount > 0) {
    state = 'stale';
    reason = 'run_stuck';
  } else if (runningCount > 0) {
    state = 'running';
  } else if (queuedCount > 0) {
    state = 'queued';
  } else if (remainingFreeMinutes <= 0) {
    state = 'capped';
    reason = 'free_tier_exhausted';
  } else {
    state = 'idle';
  }

  const lastRun = lastFinished
    ? {
        app: lastFinished.app,
        kind: lastFinished.kind,
        status: lastFinished.completion ?? 'UNKNOWN',
        finishedAt: toIsoOrNull(lastFinished.finishedAtMs ?? lastFinished.createdAtMs),
      }
    : null;

  const updatedMs = ledgerRes.data.mtimeMs ?? (lastFinishedMs > 0 ? lastFinishedMs : null);
  return {
    state,
    reason,
    sourceStatus: 'ok',
    parallelSupported: true,
    releaseAvailable: state !== 'capped',
    nonReleasePolicy: releaseOnlyDefault ? 'release_only_default' : 'reserve_protected',
    runningCount,
    queuedCount,
    stuckCount,
    activeRuns: compactActive,
    lastRun,
    budget: {
      freeMinutes,
      measuredMinutes,
      releaseMinutes,
      nonReleaseMinutes,
      remainingFreeMinutes,
      effectiveRemainingFreeMinutes,
      releaseReserveMinutes,
      captureReserveMinutes,
      fallbackThresholdMinutes,
      releaseOnlyDefault,
    },
    updatedAt: toIsoOrNull(updatedMs),
  };
}

function evaluateGrokVm({ ledgerRes, activeRes, configRes, nowMs }) {
  const githubAppAuthorized = configRes?.status === 'ok'
    ? configRes.data.githubAppAuthorized === true
    : false;
  const publicReposOnly = !githubAppAuthorized;

  if (ledgerRes.status !== 'ok') {
    return {
      state: 'unavailable',
      reason: ledgerRes.code,
      sourceStatus: ledgerRes.status,
      parallelSupported: true,
      publicReposOnly,
      githubAppAuthorized,
      activeCount: 0,
      activeJobs: [],
      totalReceipts: 0,
      lastReceipt: null,
      poolUsedPct: null,
      updatedAt: null,
    };
  }
  if (activeRes.status !== 'ok' && activeRes.status !== 'missing' && activeRes.status !== 'unconfigured') {
    return {
      state: 'unavailable',
      reason: activeRes.code,
      sourceStatus: activeRes.status,
      parallelSupported: true,
      publicReposOnly,
      githubAppAuthorized,
      activeCount: 0,
      activeJobs: [],
      totalReceipts: ledgerRes.data.totalReceipts,
      lastReceipt: null,
      poolUsedPct: ledgerRes.data.latest?.poolUsedPct ?? null,
      updatedAt: toIsoOrNull(ledgerRes.data.mtimeMs),
    };
  }

  const liveLeases = activeRes.status === 'ok'
    ? activeRes.data.leases.filter((lease) => lease.expiresAtMs > nowMs)
    : [];
  liveLeases.sort((a, b) => (b.startedAtMs ?? 0) - (a.startedAtMs ?? 0) || a.leaseId.localeCompare(b.leaseId));
  const activeJobs = liveLeases.slice(0, MAX_ACTIVE_ITEMS).map((lease) => ({
    app: lease.app,
    kind: lease.kind,
    fixtureRepro: lease.fixtureRepro,
    startedAt: toIsoOrNull(lease.startedAtMs),
    expiresAt: toIsoOrNull(lease.expiresAtMs),
  }));

  const latest = ledgerRes.data.latest;
  const lastReceipt = latest
    ? {
        app: latest.app,
        kind: latest.kind,
        status: latest.status,
        recordedAt: toIsoOrNull(latest.recordedAtMs),
      }
    : null;

  const updatedMs = Math.max(
    ledgerRes.data.mtimeMs ?? 0,
    activeRes.status === 'ok' ? (activeRes.data.mtimeMs ?? 0) : 0,
  ) || null;

  return {
    state: liveLeases.length > 0 ? 'running' : 'idle',
    reason: null,
    sourceStatus: 'ok',
    parallelSupported: true,
    publicReposOnly,
    githubAppAuthorized,
    activeCount: liveLeases.length,
    activeJobs,
    totalReceipts: ledgerRes.data.totalReceipts,
    lastReceipt,
    poolUsedPct: latest?.poolUsedPct ?? null,
    updatedAt: toIsoOrNull(updatedMs),
  };
}

function evaluateMacMiniSlot({ holderRes, isPidAlive }) {
  if (holderRes.status === 'unconfigured') {
    return { state: 'unavailable', reason: 'source_unconfigured', sourceStatus: 'unconfigured', holder: null };
  }
  if (holderRes.status === 'missing') {
    return { state: 'idle', reason: null, sourceStatus: 'ok', holder: null };
  }
  if (holderRes.status !== 'ok') {
    return { state: 'unavailable', reason: holderRes.code, sourceStatus: holderRes.status, holder: null };
  }
  const { pid, priority, label, startedAtMs } = holderRes.data;
  if (isPidAlive(pid)) {
    return {
      state: 'running',
      reason: null,
      sourceStatus: 'ok',
      holder: { priority, label, startedAt: toIsoOrNull(startedAtMs) },
    };
  }
  return { state: 'idle', reason: null, sourceStatus: 'ok', holder: null };
}

export function resolveBuildEnvDirs({
  supervisorFile = null,
  stateRoot = null,
  xccStateDir = null,
  buildSlotDir = null,
  xccConfigFile = null,
} = {}) {
  let root = typeof stateRoot === 'string' && stateRoot.trim() ? stateRoot.trim() : null;
  let productionSupervisor = false;
  if (!root && typeof supervisorFile === 'string' && supervisorFile.trim()) {
    const parent = dirname(supervisorFile.trim());
    // Mirror resolveDotsStateDirs: only scan sibling state dir when pointed at `laa-orchestrate/`.
    if (basename(parent) === 'laa-orchestrate') {
      root = dirname(parent);
      productionSupervisor = true;
    }
  }
  const resolvedXcc = (typeof xccStateDir === 'string' && xccStateDir.trim())
    ? xccStateDir.trim()
    : (root ? join(root, 'laa-xcc') : null);
  const resolvedSlot = (typeof buildSlotDir === 'string' && buildSlotDir.trim())
    ? buildSlotDir.trim()
    : (productionSupervisor ? DEFAULT_BUILD_SLOT_DIR : null);
  const isHomeProductionState = productionSupervisor && root === join(homedir(), '.local', 'state');
  const resolvedConfigFile = (typeof xccConfigFile === 'string' && xccConfigFile.trim())
    ? xccConfigFile.trim()
    : (isHomeProductionState ? DEFAULT_XCC_CONFIG_FILE : null);
  return {
    xccStateDir: resolvedXcc,
    buildSlotDir: resolvedSlot,
    xccConfigDir: resolvedConfigFile ? dirname(resolvedConfigFile) : null,
    xccConfigName: resolvedConfigFile ? basename(resolvedConfigFile) : null,
  };
}

// Exclude per-request `observedAt` so unchanged polls answer 304 Not Modified,
// while any lane state, count, active run, budget, or lease change flips to 200.
export function buildEnvEtag(snapshot) {
  if (!isPlainObject(snapshot)) return etagForJson(snapshot);
  const { observedAt: _observedAt, ...stable } = snapshot;
  return etagForJson(stable);
}

export function createBuildEnvReader({
  supervisorFile = null,
  stateRoot = null,
  xccStateDir = null,
  buildSlotDir = null,
  xccConfigFile = null,
  isPidAlive = defaultIsPidAlive,
  now = () => Date.now(),
  freeMinutes = DEFAULT_FREE_MINUTES,
  releaseOnlyDefault = true,
  releaseReserveMinutes = DEFAULT_RELEASE_RESERVE_MINUTES,
  captureReserveMinutes = DEFAULT_CAPTURE_RESERVE_MINUTES,
  fallbackThresholdMinutes = DEFAULT_FALLBACK_THRESHOLD_MINUTES,
  estimateMinutes = DEFAULT_ESTIMATE_MINUTES,
  maxQueuedMinutes = DEFAULT_WATCHDOG_QUEUED_MINUTES,
  maxRunningMinutes = DEFAULT_WATCHDOG_RUNNING_MINUTES,
} = {}) {
  const dirs = resolveBuildEnvDirs({ supervisorFile, stateRoot, xccStateDir, buildSlotDir, xccConfigFile });
  const reader = createMemoizedFileReader();
  let inflight = null;

  async function computeSnapshot() {
    const nowMs = now();
    const [xccLedgerRes, grokLedgerRes, grokActiveRes, slotHolderRes, xccConfigRes] = await Promise.all([
      reader.readProjected(dirs.xccStateDir, 'ledger.json', MAX_XCC_LEDGER_BYTES, projectXccLedger),
      reader.readProjected(dirs.xccStateDir, 'grok-vm-ledger.json', MAX_GROK_LEDGER_BYTES, projectGrokLedger),
      reader.readProjected(dirs.xccStateDir, 'grok-vm-active.json', MAX_GROK_ACTIVE_BYTES, projectGrokActive),
      reader.readProjected(dirs.buildSlotDir, 'holder.json', MAX_SLOT_HOLDER_BYTES, projectSlotHolder),
      dirs.xccConfigDir && dirs.xccConfigName
        ? reader.readProjected(dirs.xccConfigDir, dirs.xccConfigName, MAX_XCC_CONFIG_BYTES, projectXccConfig)
        : Promise.resolve({ status: 'unconfigured', code: 'source_unconfigured' }),
    ]);

    const xcodeCloud = evaluateXcodeCloud({
      ledgerRes: xccLedgerRes,
      nowMs,
      freeMinutes,
      releaseOnlyDefault,
      releaseReserveMinutes,
      captureReserveMinutes,
      fallbackThresholdMinutes,
      estimateMinutes,
      maxQueuedMinutes,
      maxRunningMinutes,
    });
    const grokMacVm = evaluateGrokVm({
      ledgerRes: grokLedgerRes,
      activeRes: grokActiveRes,
      configRes: xccConfigRes,
      nowMs,
    });
    const macMini = evaluateMacMiniSlot({
      holderRes: slotHolderRes,
      isPidAlive,
    });

    return {
      schema: BUILD_ENV_SCHEMA,
      observedAt: new Date(nowMs).toISOString(),
      parallelPolicy: {
        releaseLane: 'xcode_cloud',
        simAndPublicDevLane: 'grok_mac_vm',
        privateDevLane: grokMacVm.githubAppAuthorized ? 'grok_mac_vm' : 'mac_mini',
        xcodeCloudReleaseOnlyDefault: releaseOnlyDefault,
      },
      xcodeCloud,
      grokMacVm,
      macMini,
    };
  }

  return function readBuildEnv() {
    if (inflight) return inflight;
    const run = computeSnapshot().finally(() => {
      if (inflight === run) inflight = null;
    });
    inflight = run;
    return run;
  };
}
