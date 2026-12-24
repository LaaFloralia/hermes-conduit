// Bounded, read-only, privacy-safe snapshot reader for live Colab allocation
// state shown inline in the Hortensia Work Session detail header:
//   - Account-wide Colab Ultra assignments (`~/.local/state/laa-colab/accounts.json`,
//     schema `laa.colab-accounts.v1`)
//   - Session-linked Colab LLM runtime (`~/.local/state/laa-colab-llm/runtime-state.json`,
//     schema `laa.colab-llm-runtime-state.v1`, only for open `pi-colab-llm` sessions)
//
// Reads only local JSON files with O_NOFOLLOW | O_NONBLOCK, caps bytes before
// reading, and memoizes by (dev, ino, size, mtimeMs, ctimeMs). Never spawns
// subprocesses, never calls external APIs, and never emits URLs, local paths,
// emails, keyring services, or tokens on the wire.
//
// Epistemic rule:
//   - Only a readable, valid, fresh source may report `active` or `idle`.
//   - Missing, denied, corrupt, symlinked, or unconfigured sources report
//     `unavailable` (fail closed).
//   - Stale snapshots (`nowMs - updatedAtMs > staleMs`) report `stale` with
//     `activeCount: null` — never fabricating `active` from stale data.
//   - Session-linked (`scope: 'session'`) is reported ONLY when the session's
//     effective provider is `pi-colab-llm` and the session is open; otherwise
//     account-wide assignments are reported honestly as `scope: 'account'`.

import { constants } from 'node:fs';
import { lstat, open } from 'node:fs/promises';
import { basename, dirname, join } from 'node:path';
import { etagForJson } from '../routes/etag.mjs';

export const COLAB_STATUS_SCHEMA = 'laa.colab-status.v1';

export const DEFAULT_COLAB_STALE_MS = 30 * 60 * 1000;
export const DEFAULT_LLM_RUNTIME_STALE_MS = 90 * 60 * 1000;
export const MAX_FUTURE_SKEW_MS = 5 * 60 * 1000;
export const MAX_ACCOUNTS_BYTES = 512 * 1024;
export const MAX_LLM_RUNTIME_BYTES = 256 * 1024;

const ISO_TIMESTAMP_RE = /^((?!0000)\d{4}-\d{2}-\d{2})T(?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d(?:\.(\d{1,9}))?(?:Z|[+-]\d{2}:\d{2})$/;
const KNOWN_ACCOUNTS = new Set(['ultra1', 'ultra2']);
const KNOWN_ACCOUNT_STATUSES = new Set(['ready', 'needs_oauth', 'error', 'degraded', 'unavailable']);
const KNOWN_GPUS = ['H100', 'A100', 'L4', 'T4', 'V100'];
const CLOSED_SESSION_PHASES = new Set(['closed', 'stopped', 'retired']);

function isPlainObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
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

function nonNegativeInt(value) {
  return typeof value === 'number' && Number.isInteger(value) && value >= 0 ? value : null;
}

function positiveInt(value) {
  return typeof value === 'number' && Number.isInteger(value) && value > 0 ? value : null;
}

function extractGpuToken(raw) {
  if (typeof raw !== 'string' || !raw.trim()) return null;
  const upper = raw.toUpperCase();
  for (const gpu of KNOWN_GPUS) {
    if (new RegExp(`\\b${gpu}\\b`).test(upper)) return gpu;
  }
  return null;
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

function projectAccountsState(raw) {
  if (!isPlainObject(raw) || raw.schema !== 'laa.colab-accounts.v1' || !isPlainObject(raw.accounts)) {
    return { status: 'corrupt', code: 'invalid_schema' };
  }
  const updatedAtMs = parseIsoMs(raw.updated_at_utc);
  if (updatedAtMs === null) {
    return { status: 'corrupt', code: 'invalid_timestamp' };
  }
  const accounts = [];
  let sumActive = 0;
  let hasActive = false;
  let sumLimit = 0;
  let hasLimit = false;

  for (const [key, entry] of Object.entries(raw.accounts)) {
    if (!KNOWN_ACCOUNTS.has(key) || !isPlainObject(entry)) continue;
    const liveUsage = isPlainObject(entry.live_usage) ? entry.live_usage : null;
    const activeAssignments = liveUsage ? nonNegativeInt(liveUsage.active_assignments) : null;
    const concurrencyLimit = positiveInt(entry.concurrency_limit);
    const statusRaw = typeof entry.status === 'string' ? entry.status.trim().toLowerCase() : 'unavailable';
    const status = KNOWN_ACCOUNT_STATUSES.has(statusRaw) ? statusRaw : 'unavailable';
    if (activeAssignments !== null) {
      sumActive += activeAssignments;
      hasActive = true;
    }
    if (concurrencyLimit !== null) {
      sumLimit += concurrencyLimit;
      hasLimit = true;
    }
    accounts.push({
      id: key,
      status,
      activeAssignments,
      concurrencyLimit,
    });
  }

  const combinedActive = nonNegativeInt(raw.combined_active_assignments) ?? (hasActive ? sumActive : null);
  const combinedLimit = positiveInt(raw.combined_concurrency_limit) ?? (hasLimit ? sumLimit : null);
  if (combinedActive === null) {
    return { status: 'corrupt', code: 'missing_assignments' };
  }

  return {
    status: 'ok',
    data: {
      updatedAtMs,
      activeCount: combinedActive,
      concurrencyLimit: combinedLimit,
      accounts,
    },
  };
}

function projectLlmRuntimeState(raw) {
  if (!isPlainObject(raw) || raw.schema !== 'laa.colab-llm-runtime-state.v1') {
    return { status: 'corrupt', code: 'invalid_schema' };
  }
  const stopped = raw.stopped === true;
  const accountRaw = typeof raw.account === 'string' ? raw.account.trim().toLowerCase() : null;
  const account = accountRaw && KNOWN_ACCOUNTS.has(accountRaw) ? accountRaw : null;
  const bootstrap = isPlainObject(raw.bootstrap) ? raw.bootstrap : null;
  const gpu = extractGpuToken(bootstrap?.cuda_device) ?? extractGpuToken(raw.gpu);
  const tunnelPid = positiveInt(raw.tunnel_pid);
  const watchdogPid = positiveInt(raw.watchdog_pid);
  const createdAtMs = parseIsoMs(raw.resumed_at_utc) ?? parseIsoMs(raw.created_at_utc);
  const stoppedAtMs = parseIsoMs(raw.stopped_at_utc);
  const leaseExpiresMs = (typeof raw.intent_lease_expires_epoch === 'number' && Number.isFinite(raw.intent_lease_expires_epoch))
    ? Math.round(raw.intent_lease_expires_epoch * 1000)
    : parseIsoMs(raw.intent_lease_expires_at_utc);

  return {
    status: 'ok',
    data: {
      stopped,
      account,
      gpu,
      tunnelPid,
      watchdogPid,
      createdAtMs,
      stoppedAtMs,
      leaseExpiresMs,
    },
  };
}

function evaluateAccounts({ accountsRes, nowMs, staleMs }) {
  if (accountsRes.status === 'unconfigured') {
    return {
      state: 'unavailable',
      scope: 'unknown',
      reason: 'source_unconfigured',
      sourceStatus: 'unconfigured',
      activeCount: null,
      concurrencyLimit: null,
      accounts: [],
      updatedAt: null,
      freshUntil: null,
    };
  }
  if (accountsRes.status !== 'ok') {
    return {
      state: 'unavailable',
      scope: 'unknown',
      reason: accountsRes.code,
      sourceStatus: accountsRes.status,
      activeCount: null,
      concurrencyLimit: null,
      accounts: [],
      updatedAt: null,
      freshUntil: null,
    };
  }
  const { updatedAtMs, activeCount, concurrencyLimit, accounts } = accountsRes.data;
  const ageMs = nowMs - updatedAtMs;
  if (ageMs < -MAX_FUTURE_SKEW_MS) {
    return {
      state: 'unavailable',
      scope: 'unknown',
      reason: 'clock_skew',
      sourceStatus: 'corrupt',
      activeCount: null,
      concurrencyLimit,
      accounts: [],
      updatedAt: toIsoOrNull(updatedAtMs),
      freshUntil: null,
    };
  }
  if (ageMs > staleMs) {
    return {
      state: 'stale',
      scope: 'unknown',
      reason: 'snapshot_stale',
      sourceStatus: 'stale',
      activeCount: null,
      concurrencyLimit,
      accounts,
      updatedAt: toIsoOrNull(updatedAtMs),
      freshUntil: null,
    };
  }
  const freshUntil = toIsoOrNull(updatedAtMs + staleMs);
  return {
    state: activeCount > 0 ? 'active' : 'idle',
    scope: 'account',
    reason: null,
    sourceStatus: 'ok',
    activeCount,
    concurrencyLimit,
    accounts,
    updatedAt: toIsoOrNull(updatedAtMs),
    freshUntil,
  };
}

function evaluateLlmRuntime({ llmRes, nowMs, staleMs, isPidAlive }) {
  if (llmRes.status === 'unconfigured') {
    return { state: 'unavailable', reason: 'source_unconfigured', gpu: null, account: null, updatedAt: null, freshUntil: null };
  }
  if (llmRes.status === 'missing') {
    return { state: 'idle', reason: null, gpu: null, account: null, updatedAt: null, freshUntil: null };
  }
  if (llmRes.status !== 'ok') {
    return { state: 'unavailable', reason: llmRes.code, gpu: null, account: null, updatedAt: null, freshUntil: null };
  }
  const { stopped, account, gpu, tunnelPid, watchdogPid, createdAtMs, stoppedAtMs, leaseExpiresMs } = llmRes.data;
  if (stopped) {
    return {
      state: 'idle',
      reason: null,
      gpu: null,
      account: null,
      updatedAt: toIsoOrNull(stoppedAtMs ?? createdAtMs),
      freshUntil: null,
    };
  }
  const pidAlive = (tunnelPid !== null && isPidAlive(tunnelPid)) || (watchdogPid !== null && isPidAlive(watchdogPid));
  const leaseValid = leaseExpiresMs !== null && nowMs < leaseExpiresMs;
  if (pidAlive || leaseValid) {
    // Bucket PID-derived expiry to 5-minute boundaries so steady-state polls
    // keep stable ETags (304 Not Modified) while guaranteeing >=5m validity.
    const bucketMs = 5 * 60 * 1000;
    const pidFreshUntilMs = (Math.floor(nowMs / bucketMs) + 2) * bucketMs;
    const freshUntilMs = leaseValid
      ? Math.min(leaseExpiresMs, (Math.floor(nowMs / bucketMs) + 1) * bucketMs + staleMs)
      : pidFreshUntilMs;
    return {
      state: 'active',
      reason: null,
      gpu,
      account,
      updatedAt: toIsoOrNull(createdAtMs),
      freshUntil: toIsoOrNull(freshUntilMs),
    };
  }
  if (createdAtMs !== null && nowMs - createdAtMs > staleMs) {
    return { state: 'stale', reason: 'runtime_stale', gpu: null, account: null, updatedAt: toIsoOrNull(createdAtMs), freshUntil: null };
  }
  return { state: 'idle', reason: 'process_not_running', gpu: null, account: null, updatedAt: toIsoOrNull(createdAtMs), freshUntil: null };
}

export function resolveColabStatusDirs({
  supervisorFile = null,
  stateRoot = null,
  colabStateDir = null,
  colabLlmStateDir = null,
} = {}) {
  let root = typeof stateRoot === 'string' && stateRoot.trim() ? stateRoot.trim() : null;
  if (!root && typeof supervisorFile === 'string' && supervisorFile.trim()) {
    const parent = dirname(supervisorFile.trim());
    // Mirror resolveBuildEnvDirs / resolveDotsStateDirs: only scan sibling
    // state dirs when pointed at `laa-orchestrate/`.
    if (basename(parent) === 'laa-orchestrate') {
      root = dirname(parent);
    }
  }
  const resolvedColab = (typeof colabStateDir === 'string' && colabStateDir.trim())
    ? colabStateDir.trim()
    : (root ? join(root, 'laa-colab') : null);
  const resolvedLlm = (typeof colabLlmStateDir === 'string' && colabLlmStateDir.trim())
    ? colabLlmStateDir.trim()
    : (root ? join(root, 'laa-colab-llm') : null);
  return {
    colabStateDir: resolvedColab,
    colabLlmStateDir: resolvedLlm,
  };
}

// Exclude per-request `observedAt` so unchanged polls answer 304 Not Modified,
// while any state, scope, count, GPU, or account change flips to 200.
export function colabStatusEtag(snapshot) {
  if (!isPlainObject(snapshot)) return etagForJson(snapshot);
  const { observedAt: _observedAt, ...stable } = snapshot;
  return etagForJson(stable);
}

function isOpenColabLlmSession(session) {
  if (!isPlainObject(session)) return false;
  if (session.archivedAt || session.daemonArchivedAt) return false;
  if (typeof session.phase === 'string' && CLOSED_SESSION_PHASES.has(session.phase)) return false;
  const provider = session.observed?.provider ?? session.requested?.provider ?? null;
  return provider === 'pi-colab-llm';
}

export function sessionColabView(session, snapshot) {
  if (!isPlainObject(snapshot)) return null;
  if (isOpenColabLlmSession(session)) {
    const llm = snapshot.llmRuntime;
    if (!isPlainObject(llm) || llm.reason === 'source_unconfigured') {
      return null;
    }
    if (llm.state === 'active') {
      return {
        state: 'active',
        scope: 'session',
        activeCount: 1,
        concurrencyLimit: snapshot.concurrencyLimit ?? null,
        gpu: llm.gpu ?? null,
        account: llm.account ?? null,
        updatedAt: llm.updatedAt ?? null,
        freshUntil: llm.freshUntil ?? null,
      };
    }
    return {
      state: llm.state,
      scope: 'session',
      activeCount: llm.state === 'idle' ? 0 : null,
      concurrencyLimit: snapshot.concurrencyLimit ?? null,
      gpu: null,
      account: null,
      updatedAt: llm.updatedAt ?? null,
      freshUntil: null,
    };
  }
  if (snapshot.sourceStatus === 'unconfigured') return null;
  const accountActive = (id) => {
    const entry = Array.isArray(snapshot.accounts)
      ? snapshot.accounts.find((account) => account?.id === id)
      : null;
    return Number.isInteger(entry?.activeAssignments) ? entry.activeAssignments : null;
  };
  return {
    state: snapshot.state,
    scope: snapshot.scope,
    activeCount: snapshot.activeCount ?? null,
    concurrencyLimit: snapshot.concurrencyLimit ?? null,
    gpu: null,
    account: null,
    ultra1Active: accountActive('ultra1'),
    ultra2Active: accountActive('ultra2'),
    updatedAt: snapshot.updatedAt ?? null,
    freshUntil: snapshot.freshUntil ?? null,
  };
}

export function createColabStatusReader({
  supervisorFile = null,
  stateRoot = null,
  colabStateDir = null,
  colabLlmStateDir = null,
  staleMs = DEFAULT_COLAB_STALE_MS,
  llmStaleMs = DEFAULT_LLM_RUNTIME_STALE_MS,
  isPidAlive = defaultIsPidAlive,
  now = () => Date.now(),
} = {}) {
  const dirs = resolveColabStatusDirs({ supervisorFile, stateRoot, colabStateDir, colabLlmStateDir });
  const reader = createMemoizedFileReader();
  let inflight = null;

  async function computeSnapshot() {
    const nowMs = now();
    const [accountsRes, llmRes] = await Promise.all([
      reader.readProjected(dirs.colabStateDir, 'accounts.json', MAX_ACCOUNTS_BYTES, projectAccountsState),
      reader.readProjected(dirs.colabLlmStateDir, 'runtime-state.json', MAX_LLM_RUNTIME_BYTES, projectLlmRuntimeState),
    ]);

    const evaluated = evaluateAccounts({ accountsRes, nowMs, staleMs });
    const llmRuntime = evaluateLlmRuntime({ llmRes, nowMs, staleMs: llmStaleMs, isPidAlive });

    return {
      schema: COLAB_STATUS_SCHEMA,
      observedAt: new Date(nowMs).toISOString(),
      state: evaluated.state,
      scope: evaluated.scope,
      reason: evaluated.reason,
      sourceStatus: evaluated.sourceStatus,
      activeCount: evaluated.activeCount,
      concurrencyLimit: evaluated.concurrencyLimit,
      accounts: evaluated.accounts,
      llmRuntime,
      updatedAt: evaluated.updatedAt,
      freshUntil: evaluated.freshUntil,
    };
  }

  function read() {
    if (inflight) return inflight;
    const run = computeSnapshot().finally(() => {
      if (inflight === run) inflight = null;
    });
    inflight = run;
    return run;
  }

  read.forSession = async function forSession(session) {
    try {
      const snapshot = await read();
      return sessionColabView(session, snapshot);
    } catch {
      return null;
    }
  };

  return read;
}
