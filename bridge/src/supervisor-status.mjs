import { constants } from 'node:fs';
import { open } from 'node:fs/promises';
import { dirname, join } from 'node:path';

const MAX_BYTES = 256 * 1024;
const counts = ['runningAll', 'readyPending', 'stalled', 'needsJudgement', 'reportedUnverified',
  'memoryPending', 'boardDelegable', 'boardOwnerOnly', 'notStartedEligible', 'staleInProgress'];
const metrics = ['tickDurationMs', 'inspectP95Ms', 'swapUsedPct'];
const reasonTokens = /^[a-z_]+(?:,[a-z_]+)*$/;
const timestamp = /^((?!0000)\d{4}-\d{2}-\d{2})T(?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d(?:\.(\d{1,9}))?(?:Z|[+-]\d{2}:\d{2})$/;
function parseTime(value) {
  const match = typeof value === 'string' && timestamp.exec(value);
  if (!match) return null;
  const [, date, digits = ''] = match;
  const midnight = Date.parse(`${date}T00:00:00Z`), ms = Date.parse(value);
  const utcYear = new Date(ms).getUTCFullYear();
  if (!(utcYear >= 1 && utcYear <= 9999)) return null;
  // Date.parse can normalize an invalid calendar date (e.g. February 30).
  if (!Number.isFinite(midnight) || new Date(midnight).toISOString().slice(0, 10) !== date) return null;
  let end = digits.length;
  while (end > 0 && digits[end - 1] === '0') end--;
  return { ms, fraction: digits.slice(0, end) };
}
const count = (value) => Number.isSafeInteger(value) && value >= 0;
const metric = (value) => Number.isFinite(value) && value >= 0 && value <= Number.MAX_SAFE_INTEGER;

async function readSnapshot(file) {
  const missing = null;
  if (!file) return missing;
  let handle;
  try {
    handle = await open(file, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
    const stat = await handle.stat();
    if (!stat.isFile() || stat.size > MAX_BYTES) return missing;
    const bytes = Buffer.alloc(MAX_BYTES + 1);
    let size = 0;
    while (size < bytes.length) {
      const { bytesRead } = await handle.read(bytes, size, bytes.length - size);
      if (!bytesRead) break;
      size += bytesRead;
    }
    if (size > MAX_BYTES) return missing;
    return JSON.parse(bytes.toString('utf8', 0, size));
  } catch {
    return missing;
  } finally {
    await handle?.close().catch(() => {});
  }
}

const validLease = (raw, time) => {
  const until = parseTime(raw?.workerUntil);
  return until && until.ms > time && until.ms <= time + 30 * 60_000 && count(raw.batchSize) && raw.batchSize > 0;
};

// Internal join keys only. No dossier, packet or transcript belongs on the wire.
export async function activeReviewVersions(supervisorFile, now) {
  const versions = new Map();
  if (!supervisorFile) return versions;
  const raw = await readSnapshot(join(dirname(supervisorFile), 'reviewer-status.json'));
  if (raw?.schema !== 'laa.reviewer-status.v1' || !validLease(raw, now())) return versions;
  for (const [sid, stamp] of Object.entries(raw.versions ?? {})) {
    if (parseTime(stamp)) versions.set(sid.toLowerCase(), stamp);
  }
  return versions;
}

// Expose only aggregate activity, never raw worker output, identifiers, or
// titles. Validate the worker lease separately from the last queue scan.
function improvementCounters(value) {
  const fields = ['knowledgeCount', 'candidateCount', 'pendingCount', 'promotedCount', 'regressionPreventedCount'];
  if (!value || !fields.every((key) => count(value[key]))
      || value.pendingCount + value.promotedCount > value.candidateCount
      || value.regressionPreventedCount > value.promotedCount) return null;
  const at = parseTime(value.latestPromotedAt);
  if (value.promotedCount && (!at || typeof value.latestRevision !== 'string'
      || !/^[a-f0-9]{40}$/.test(value.latestRevision))) return null;
  return { ...Object.fromEntries(fields.map((key) => [key, value[key]])),
    latestRevision: value.promotedCount ? value.latestRevision : null,
    latestPromotedAt: value.promotedCount ? new Date(at.ms).toISOString() : null };
}

// Optional deferred breakdown: closure waits for requirements/delivery evidence,
// retry waits for an error retry. Invalid or absent values stay unknown (omitted)
// so a legacy or malformed snapshot is never mislabeled as retry.
function deferredBreakdown(raw, deferred) {
  const valid = (value) => count(value) && value <= deferred;
  let closure = raw.closurePending === undefined ? null : (valid(raw.closurePending) ? raw.closurePending : null);
  let retry = raw.retryPending === undefined ? null : (valid(raw.retryPending) ? raw.retryPending : null);
  if (closure != null && retry != null && closure + retry > deferred) {
    closure = null;
    retry = null;
  }
  return {
    ...(closure != null ? { closurePending: closure } : {}),
    ...(retry != null ? { retryPending: retry } : {}),
  };
}

export async function readReviewerStatus(supervisorFile, now) {
  const missing = { state: 'unavailable', events: [] };
  if (!supervisorFile) return missing;
  const raw = await readSnapshot(join(dirname(supervisorFile), 'reviewer-status.json'));
  const checked = parseTime(raw?.checkedAt);
  const time = now();
  if (raw?.schema !== 'laa.reviewer-status.v1' || !checked || checked.ms > time
    || !['ready', 'disabled', 'limited', 'unavailable'].includes(raw.gate)
    || !count(raw.open) || !count(raw.deferred) || raw.deferred > raw.open || !Array.isArray(raw.events ?? [])) return missing;
  const events = [];
  for (const row of (raw.events ?? []).slice(0, 8)) {
    const at = parseTime(row?.at);
    if (!at || at.ms > time || !count(row.count) || !row.count
      || !['started', 'finished', 'archived', 'failed', 'launch_failed', 'timeout'].includes(row.kind)) continue;
    events.push({ kind: row.kind, count: row.count, at: new Date(at.ms).toISOString() });
  }
  const until = parseTime(raw.workerUntil);
  const expired = raw.workerUntil != null && !validLease(raw, time);
  const stale = expired || time - checked.ms > 15 * 60_000;
  const archived = parseTime(raw.lastArchivedAt);
  const state = stale ? 'stale' : until ? 'running' : raw.gate !== 'ready' ? raw.gate
    : raw.open === 0 ? 'idle' : raw.open === raw.deferred ? 'deferred' : 'queued';
  return { state, checkedAt: new Date(checked.ms).toISOString(), events,
    ...(!stale && ['ready', 'limited'].includes(raw.gate)
      ? { open: raw.open, deferred: raw.deferred, ...deferredBreakdown(raw, raw.deferred) } : {}),
    ...(state === 'running' ? { batchSize: raw.batchSize } : {}),
    ...(!stale && raw.selfImprovement !== undefined ? { selfImprovement: improvementCounters(raw.selfImprovement) } : {}),
    ...(archived && archived.ms <= time ? { lastArchivedAt: new Date(archived.ms).toISOString() } : {}) };
}

export async function readSupervisorStatus(file, now) {
  const missing = { status: 'missing' };
  try {
    const raw = await readSnapshot(file);
    if (raw?.schema !== 'laa.supervisor-status.v1' || !['ok', 'degraded', 'stalled'].includes(raw.status)) return missing;
    const checked = parseTime(raw.checkedAt), deadline = parseTime(raw.nextCheckBy);
    if (!checked || !deadline || deadline.ms < checked.ms
      || (deadline.ms === checked.ms && deadline.fraction < checked.fraction)) return missing;
    const reason = raw.reason;
    const safeReason = typeof reason === 'string' && reason.length <= 200 && reasonTokens.test(reason);
    const rawCounts = {
      ...(raw.counts && typeof raw.counts === 'object' ? raw.counts : {}),
      ...(count(raw.counts?.notStartedEligible) ? {} : (count(raw.notStartedEligible) ? { notStartedEligible: raw.notStartedEligible } : {})),
      ...(count(raw.counts?.staleInProgress) ? {} : (count(raw.staleAudit?.staleCount) ? { staleInProgress: raw.staleAudit.staleCount } : {})),
    };
    return {
      status: now() > deadline.ms ? 'stale' : raw.status,
      ...(safeReason ? { reason } : {}),
      checkedAt: new Date(checked.ms).toISOString(),
      nextCheckBy: new Date(deadline.ms).toISOString(),
      ...Object.fromEntries(metrics.filter((key) => metric(raw[key])).map((key) => [key, raw[key]])),
      ...(count(raw.vmPressureLevel) ? { vmPressureLevel: raw.vmPressureLevel } : {}),
      counts: Object.fromEntries(counts.filter((key) => count(rawCounts[key])).map((key) => [key, rawCounts[key]])),
      ...(Array.isArray(raw.sla?.breaches) ? { slaBreachCount: raw.sla.breaches.length } : {}),
      ...(Array.isArray(raw.cronLintWarnings) ? { cronLintWarningCount: raw.cronLintWarnings.length } : {}),
    };
  } catch {
    return missing;
  }
}
