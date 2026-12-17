// Bounded, read-only, privacy-safe snapshot reader for the two Dots seats
// (`pro` = Monet, `plus` = Monet Plus).
//
// Reads existing local scheduler state (`laa-dots-autopilot/state.json`,
// `laa-dots-dual/plus_state.json`) and bounded companion queue metadata
// without writing to any state file, spawning subprocesses, or starting a
// polling daemon. Each file is opened with O_NOFOLLOW | O_NONBLOCK, capped in
// bytes before reading, and memoized by (dev, ino, size, mtimeMs, ctimeMs) as
// a compact sanitized projection so steady-state polls never retain prompt
// text in memory or re-parse unchanged JSON.
//
// Epistemic rule: a recent, readable, error-free empty source may report
// `idle`. A stale, missing, denied, corrupt, external-busy, reserved, error,
// or submission-uncertain source MUST NOT report `idle`.

import { constants } from 'node:fs';
import { lstat, open } from 'node:fs/promises';
import { basename, dirname, join } from 'node:path';
import { etagForJson } from '../routes/etag.mjs';

export const DOTS_ACTIVITY_SCHEMA = 'laa.dots-activity.v1';

// `dots-autopilot` runs every 120 s (timeout 300 s -> 420 s budget).
// `dots-dual-ops` runs every 180 s (timeout 300 s -> 480 s budget; 600 s with margin).
export const DEFAULT_PRO_STALE_AFTER_MS = 7 * 60 * 1000;
export const DEFAULT_PLUS_STALE_AFTER_MS = 10 * 60 * 1000;
export const DEFAULT_SUBMIT_CONFIRM_GRACE_MS = 90 * 1000;
export const DEFAULT_MAX_FUTURE_SKEW_MS = 60 * 1000;
const STATUS_TICK_MATCH_WINDOW_MS = 15 * 1000;

export const MAX_STATE_BYTES = 2 * 1024 * 1024;
export const MAX_QUEUE_BYTES = 4 * 1024 * 1024;
export const MAX_STATUS_BYTES = 256 * 1024;
export const MAX_LEASE_BYTES = 64 * 1024;

const SESSION_ID_RE = /^ses_[0-9a-f]{16}$/;
const PROJECT_ID_RE = /^prj_[0-9a-f]{12}$/;
const REQUIREMENT_ID_RE = /^req_[0-9a-f]{12}$/;
const WAVE_ID_RE = /^[A-Za-z0-9._:-]{3,80}$/;
const ISO_TIMESTAMP_RE = /^((?!0000)\d{4}-\d{2}-\d{2})T(?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d(?:\.(\d{1,9}))?(?:Z|[+-]\d{2}:\d{2})$/;

// Strict pattern rejections for emitted strings (no private literals in code).
const EMAIL_RE = /\b[^\s@]+@[^\s@]+\.[^\s@]{2,}\b/;
const URL_RE = /\bhttps?:\/\//i;
const LOCAL_PATH_RE = /(?:^|[\s(`'"[\]=:])(?:~\/|\/(?:Users|var|tmp|etc|Volumes|Applications|Library|private|home|opt|root)\/|[A-Za-z]:\\)/;
const SECRET_TOKEN_RE = /\b(?:sk-[A-Za-z0-9_-]{8,}|pk_[A-Za-z0-9_-]{8,}|rk_[A-Za-z0-9_-]{8,}|gh[pousr]_[A-Za-z0-9]{10,}|github_pat_[A-Za-z0-9_]{10,}|AIza[A-Za-z0-9_-]{10,}|xox[baprs]-[A-Za-z0-9-]{8,}|AKIA[0-9A-Z]{16}|Bearer\s+[A-Za-z0-9._~+/-]{8,}|op:\/\/[^\s]+)\b/i;
const HANDLE_RE = /(?:^|\s)@[A-Za-z0-9_.-]{2,}/;
const CONTROL_CHARS_RE = /[\p{Cc}\p{Cf}]/gu;

const STAFF_NAMES = Object.freeze({
  'laa-monet': 'Monet',
  'laa-cmo': 'Flora',
  'laa-cfo': 'Morgan',
  'laa-cpo': 'Kepler',
  'laa-cto': 'Ada',
  'laa-clo': 'Solon',
  'laa-cso': 'Talos',
  'laa-design': 'Iris',
  'laa-researcher': 'Fermi',
  'laa-reviewer': 'Veritas',
  'laa-argus': 'Argus',
  'laa-cro': 'Shannon',
});

// Explicit allowlist of public non-account routine IDs -> short UI labels.
const PUBLIC_ROUTINE_LABELS = Object.freeze({
  'discovery-intake-public': 'Discovery intake',
  'discovery-eval-public': 'Discovery eval',
  'technology-audit-public': 'Technology audit',
  'model-catalog-watch-public': 'Model catalog watch',
  'inspiration-intake-public': 'Inspiration intake',
  'laa-research-daily-public': 'Daily research',
  'campaign-hunt-public': 'Campaign hunt',
  'update-watch-public': 'Update watch',
  'benefits-monthly-public': 'Benefits check',
  'instructions-review-public': 'Instructions review',
  'task-proposals-public': 'Task proposals',
});

const CALLER_FIELDS = Object.freeze([
  'callerProfile',
  'originStaffProfile',
  'originEmployee',
  'originStaff',
  'staffProfile',
  'staffId',
  'employee',
  'caller',
  'requestedBy',
]);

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

function parseEpochSecondsMs(value) {
  if (typeof value !== 'number' || !Number.isFinite(value) || value <= 0) return null;
  const ms = Math.round(value * 1000);
  if (!Number.isFinite(ms) || ms <= 0) return null;
  const year = new Date(ms).getUTCFullYear();
  return year >= 2000 && year <= 9999 ? ms : null;
}

function toIsoOrNull(ms) {
  if (typeof ms !== 'number' || !Number.isFinite(ms)) return null;
  return new Date(ms).toISOString();
}

function stripControls(raw) {
  return String(raw ?? '').replace(CONTROL_CHARS_RE, (ch) => (ch === '\u200D' ? ch : ' ')).replace(/\s+/gu, ' ').trim();
}

function containsSensitiveText(text, blockedTokens = []) {
  if (!text) return false;
  if (EMAIL_RE.test(text) || URL_RE.test(text) || LOCAL_PATH_RE.test(text) || SECRET_TOKEN_RE.test(text) || HANDLE_RE.test(text)) {
    return true;
  }
  const lower = text.toLowerCase();
  for (const token of blockedTokens) {
    if (token && token.length >= 3 && lower.includes(token)) return true;
  }
  return false;
}

function sanitizeDisplayText(raw, { maxChars = 80, blockedTokens = [] } = {}) {
  if (typeof raw !== 'string') return null;
  const cleaned = stripControls(raw);
  if (!cleaned) return null;
  if (containsSensitiveText(cleaned, blockedTokens)) return null;
  const chars = [...cleaned];
  return chars.length > maxChars ? `${chars.slice(0, maxChars - 1).join('')}…` : cleaned;
}

function sanitizeWaveId(raw, blockedTokens = []) {
  if (typeof raw !== 'string') return null;
  const trimmed = raw.trim();
  if (!WAVE_ID_RE.test(trimmed)) return null;
  if (containsSensitiveText(trimmed, blockedTokens)) return null;
  return trimmed;
}

function sanitizeSessionId(raw) {
  if (typeof raw !== 'string') return null;
  const trimmed = raw.trim();
  return SESSION_ID_RE.test(trimmed) ? trimmed : null;
}

function sanitizeProjectId(raw) {
  if (typeof raw !== 'string') return null;
  const trimmed = raw.trim();
  return PROJECT_ID_RE.test(trimmed) ? trimmed : null;
}

function sanitizeRequirementId(raw) {
  if (typeof raw !== 'string') return null;
  const trimmed = raw.trim();
  return REQUIREMENT_ID_RE.test(trimmed) ? trimmed : null;
}

function sanitizeItemId(raw) {
  if (typeof raw !== 'string') return null;
  const trimmed = raw.trim();
  return /^[A-Za-z0-9._:-]{2,64}$/.test(trimmed) ? trimmed : null;
}

function sanitizeSubagents(raw) {
  if (Number.isInteger(raw) && raw >= 1 && raw <= 12) return raw;
  return null;
}

function collectBlockedTokens(record) {
  if (!isPlainObject(record)) return [];
  const tokens = [];
  for (const key of ['accountKey', 'accountRole', 'allowedLabel', 'emailDomain', 'handle']) {
    if (typeof record[key] === 'string') {
      const value = record[key].trim().toLowerCase().replace(/^@+/, '');
      if (value.length >= 3) tokens.push(value);
    }
  }
  return tokens;
}

function canonicalStaff(raw) {
  if (typeof raw === 'string') {
    const key = raw.trim().toLowerCase();
    const name = STAFF_NAMES[key];
    return name ? { kind: 'employee', profile: key, name, verified: true } : null;
  }
  if (isPlainObject(raw)) {
    if (raw.verified === false) return null;
    const candidate = typeof raw.profile === 'string'
      ? raw.profile
      : (typeof raw.staffProfile === 'string' ? raw.staffProfile : (typeof raw.id === 'string' ? raw.id : null));
    if (!candidate) return null;
    const key = candidate.trim().toLowerCase();
    const name = STAFF_NAMES[key];
    return name ? { kind: 'employee', profile: key, name, verified: true } : null;
  }
  return null;
}

function extractExplicitCaller(record) {
  if (!isPlainObject(record)) return null;
  for (const field of CALLER_FIELDS) {
    if (record[field] === undefined || record[field] === null) continue;
    const staff = canonicalStaff(record[field]);
    if (staff) return staff;
  }
  return null;
}

function sanitizeRoutine(record) {
  if (!isPlainObject(record)) return null;
  const rawId = typeof record.routineId === 'string' ? record.routineId.trim() : '';
  const isPrivateWatch = Boolean(
    record.privateDataException
    || record.mode === 'gmail_label_watch'
    || record.allowedLabel,
  );
  const isRoutineKind = Boolean(
    rawId
    || isPrivateWatch
    || record.kind === 'routine'
    || record.dualOpsKind === 'routine'
    || record.bucket === 'dual_ops_routine',
  );
  if (!isRoutineKind) return null;

  const lowerId = rawId.toLowerCase();
  if (!isPrivateWatch && lowerId.startsWith('gmail-status-')) {
    return { id: 'mail-service-status', label: 'Service status', scoped: false };
  }
  if (isPrivateWatch || lowerId.startsWith('gmail-connector-') || lowerId.startsWith('gmail-') || lowerId.includes('mail-watch') || lowerId.includes('gmail')) {
    return { id: 'mail-watch', label: 'Mail check', scoped: true };
  }
  if (record.accountKey) {
    return { id: 'mail-watch', label: 'Mail check', scoped: true };
  }
  if (Object.hasOwn(PUBLIC_ROUTINE_LABELS, lowerId)) {
    return { id: lowerId, label: PUBLIC_ROUTINE_LABELS[lowerId], scoped: false };
  }
  // Never emit unknown routine IDs verbatim; they may carry account suffixes.
  return { id: 'routine', label: 'Routine', scoped: false };
}

function classifyAction(raw) {
  if (typeof raw !== 'string') return { kind: null, token: null };
  const trimmed = raw.trim();
  if (!trimmed) return { kind: null, token: null };
  const colon = trimmed.indexOf(':');
  const head = (colon >= 0 ? trimmed.slice(0, colon) : trimmed).trim().toLowerCase();
  const tail = colon >= 0 ? trimmed.slice(colon + 1).trim() : '';
  const token = WAVE_ID_RE.test(tail) ? tail : null;
  return { kind: head, token };
}

function safeSourceTag(raw) {
  if (typeof raw !== 'string') return null;
  const trimmed = raw.trim().toLowerCase();
  if (!trimmed || trimmed.length > 64) return null;
  if (/^[a-z0-9_.:-]+$/.test(trimmed)) return trimmed;
  return null;
}

function projectWaveMetadata(raw) {
  if (raw === null || raw === undefined) return { present: false, valid: true, wave: null };
  if (!isPlainObject(raw)) return { present: true, valid: false, wave: null };
  const blockedTokens = collectBlockedTokens(raw);
  const waveId = sanitizeWaveId(raw.waveId, blockedTokens);
  // A wave object without a valid waveId is malformed (fail closed).
  if (typeof raw.waveId !== 'string' || !WAVE_ID_RE.test(raw.waveId.trim())) {
    return { present: true, valid: false, wave: null };
  }
  const linkedSessionIds = [];
  if (Array.isArray(raw.linkedSessionIds)) {
    for (const candidate of raw.linkedSessionIds.slice(0, 16)) {
      const sid = sanitizeSessionId(candidate);
      if (sid && !linkedSessionIds.includes(sid)) linkedSessionIds.push(sid);
    }
  }
  const targetKind = typeof raw.targetKind === 'string' ? raw.targetKind.trim().toLowerCase() : null;
  const targetSessionId = targetKind === 'session' ? sanitizeSessionId(raw.targetId) : null;
  const targetRequirementId = targetKind === 'requirement' ? sanitizeRequirementId(raw.targetId) : null;
  const routine = sanitizeRoutine(raw);
  return {
    present: true,
    valid: true,
    wave: {
      waveId,
      itemId: sanitizeItemId(raw.dualOpsItemId ?? raw.id),
      targetKind,
      kind: typeof raw.kind === 'string' ? raw.kind.trim().toLowerCase() : null,
      dualOpsKind: typeof raw.dualOpsKind === 'string' ? raw.dualOpsKind.trim().toLowerCase() : null,
      sourceKind: typeof raw.sourceKind === 'string' ? raw.sourceKind.trim().toLowerCase() : null,
      bucket: typeof raw.bucket === 'string' ? raw.bucket.trim().toLowerCase() : null,
      sourceTag: safeSourceTag(raw.source),
      originSessionId: sanitizeSessionId(raw.originSessionId ?? raw.sessionId),
      targetSessionId,
      linkedSessionIds,
      projectId: sanitizeProjectId(raw.projectId),
      projectName: routine?.scoped ? null : sanitizeDisplayText(raw.projectName, { maxChars: 48, blockedTokens }),
      requirementId: sanitizeRequirementId(raw.originRequirementId) ?? targetRequirementId,
      routine,
      caller: extractExplicitCaller(raw),
      submissionUncertain: raw.submissionUncertain === true,
      startedAtMs: parseIsoMs(raw.startedAt) ?? parseEpochSecondsMs(raw.startedEpoch),
      lastCheckedAtMs: parseIsoMs(raw.lastCheckedAt),
      subagents: sanitizeSubagents(raw.requestedSubagents ?? raw.subagents),
      hasSubmitReceipt: isPlainObject(raw.submitReceipt) && raw.submitReceipt.ok === true,
    },
  };
}

function projectProState(raw) {
  if (!isPlainObject(raw) || raw.schema !== 'laa.dots-autopilot.v1') {
    return { status: 'corrupt', code: 'invalid_schema' };
  }
  const active = projectWaveMetadata(raw.activeWave);
  if (!active.valid) return { status: 'corrupt', code: 'invalid_schema' };
  if (raw.lastTickAt === null || raw.lastTickAt === undefined) {
    return { status: 'corrupt', code: 'missing_timestamp' };
  }
  const lastTickAtMs = parseIsoMs(raw.lastTickAt);
  if (lastTickAtMs === null) {
    return { status: 'corrupt', code: 'invalid_timestamp' };
  }
  const lastErrorAtMs = isPlainObject(raw.lastError) ? parseIsoMs(raw.lastError.at) : null;
  return {
    status: 'ok',
    data: {
      lastTickAtMs,
      lastErrorAtMs,
      action: classifyAction(raw.lastAction),
      activeWave: active.wave,
    },
  };
}

function projectPlusState(raw) {
  if (!isPlainObject(raw) || raw.schema !== 'laa.dots-dual-ops-state.v1') {
    return { status: 'corrupt', code: 'invalid_schema' };
  }
  if (raw.seat !== undefined && raw.seat !== null) {
    const seat = typeof raw.seat === 'string' ? raw.seat.trim().toLowerCase() : '';
    if (!['plus', 'ultra', 'ultra1'].includes(seat)) {
      return { status: 'corrupt', code: 'invalid_schema' };
    }
  }
  const active = projectWaveMetadata(raw.activeWave);
  if (!active.valid) return { status: 'corrupt', code: 'invalid_schema' };
  if (raw.lastTickAt === null || raw.lastTickAt === undefined) {
    return { status: 'corrupt', code: 'missing_timestamp' };
  }
  const lastTickAtMs = parseIsoMs(raw.lastTickAt);
  if (lastTickAtMs === null) {
    return { status: 'corrupt', code: 'invalid_timestamp' };
  }
  const lastErrorAtMs = isPlainObject(raw.lastError) ? parseIsoMs(raw.lastError.at) : null;
  return {
    status: 'ok',
    data: {
      lastTickAtMs,
      lastInspectAtMs: parseEpochSecondsMs(raw.lastInspectAt),
      lastErrorAtMs,
      action: classifyAction(raw.lastAction),
      activeWave: active.wave,
    },
  };
}

function projectDualStatus(raw) {
  if (!isPlainObject(raw)) return { status: 'corrupt', code: 'invalid_schema' };
  const atMs = parseIsoMs(raw.at);
  if (atMs === null) return { status: 'corrupt', code: 'invalid_timestamp' };
  const plus = isPlainObject(raw.plus) ? raw.plus : null;
  const plusAction = typeof plus?.action === 'string' ? plus.action.trim().toLowerCase() : null;
  const uiState = isPlainObject(plus?.uiState) ? plus.uiState : null;
  return {
    status: 'ok',
    data: {
      atMs,
      plusAction: plusAction && /^[a-z0-9_]{2,64}$/.test(plusAction) ? plusAction : null,
      plusOk: typeof plus?.ok === 'boolean' ? plus.ok : null,
      plusUiChecked: typeof uiState?.checked === 'boolean' ? uiState.checked : null,
      plusUiBusy: typeof uiState?.busy === 'boolean' ? uiState.busy : null,
      plusWaveId: sanitizeWaveId(plus?.waveId),
    },
  };
}

function projectQueueFile(raw) {
  if (!isPlainObject(raw) || raw.schema !== 'laa.dots-dual-queue.v1' || !Array.isArray(raw.items)) {
    return { status: 'corrupt', code: 'invalid_schema' };
  }
  let pending = 0;
  let blocked = 0;
  const byId = new Map();
  const byWaveId = new Map();
  const uncertainItems = [];
  const submittingItems = [];
  for (const item of raw.items) {
    if (!isPlainObject(item)) continue;
    const status = typeof item.status === 'string' ? item.status.trim().toLowerCase() : '';
    if (status === 'pending') {
      pending += 1;
      continue;
    }
    if (status === 'blocked_after') {
      blocked += 1;
      continue;
    }
    if (status !== 'running' && status !== 'submitting' && status !== 'awaiting_submit_review') {
      continue;
    }
    const blockedTokens = collectBlockedTokens(item);
    const routine = sanitizeRoutine(item);
    const meta = {
      id: sanitizeItemId(item.id),
      waveId: sanitizeWaveId(item.waveId, blockedTokens),
      status,
      kind: typeof item.kind === 'string' ? item.kind.trim().toLowerCase() : null,
      sourceTag: safeSourceTag(item.source),
      sessionId: sanitizeSessionId(item.sessionId ?? item.originSessionId),
      projectId: sanitizeProjectId(item.projectId),
      projectName: routine?.scoped ? null : sanitizeDisplayText(item.projectName, { maxChars: 48, blockedTokens }),
      requirementId: sanitizeRequirementId(item.originRequirementId),
      routine,
      caller: extractExplicitCaller(item),
      updatedAtMs: parseIsoMs(item.updatedAt) ?? parseIsoMs(item.createdAt),
    };
    if (meta.id) byId.set(meta.id, meta);
    if (meta.waveId) byWaveId.set(meta.waveId, meta);
    if (status === 'awaiting_submit_review') uncertainItems.push(meta);
    else if (status === 'submitting') submittingItems.push(meta);
  }
  return {
    status: 'ok',
    data: { pending, blocked, byId, byWaveId, uncertainItems, submittingItems },
  };
}

function projectLeaseFile(raw) {
  if (!isPlainObject(raw)) return { status: 'corrupt', code: 'invalid_schema' };
  const sessionId = sanitizeSessionId(raw.sessionId);
  const expiresAtMs = parseEpochSecondsMs(raw.expiresEpoch) ?? parseIsoMs(raw.expiresAt);
  const seatRaw = typeof raw.seat === 'string' ? raw.seat.trim().toLowerCase() : 'plus';
  const seat = ['plus', 'ultra', 'ultra1'].includes(seatRaw) ? 'plus' : (seatRaw === 'pro' ? 'pro' : null);
  return {
    status: 'ok',
    data: {
      seat,
      sessionId,
      expiresAtMs,
      acquiredAtMs: parseIsoMs(raw.acquiredAt),
    },
  };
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
      const result = project(parsed);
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

export function resolveDotsStateDirs({
  supervisorFile = null,
  stateRoot = null,
  autopilotStateDir = null,
  dualStateDir = null,
} = {}) {
  let root = typeof stateRoot === 'string' && stateRoot.trim() ? stateRoot.trim() : null;
  if (!root && typeof supervisorFile === 'string' && supervisorFile.trim()) {
    const parent = dirname(supervisorFile.trim());
    // Production passes `~/.local/state/laa-orchestrate/supervisor-status.json`.
    // Tests passing `<tmp>/supervisor-status.json` must not scan `<tmp>/..`.
    if (basename(parent) === 'laa-orchestrate') {
      root = dirname(parent);
    }
  }
  return {
    autopilotStateDir: (typeof autopilotStateDir === 'string' && autopilotStateDir.trim())
      ? autopilotStateDir.trim()
      : (root ? join(root, 'laa-dots-autopilot') : null),
    dualStateDir: (typeof dualStateDir === 'string' && dualStateDir.trim())
      ? dualStateDir.trim()
      : (root ? join(root, 'laa-dots-dual') : null),
  };
}

function buildLookupContext(sessions, refs, refsIndexCache) {
  let sessionIndex = null;
  let refIndex = null;

  function ensureSessions() {
    if (sessionIndex !== null) return sessionIndex;
    const byId = new Map();
    const byWaveId = new Map();
    if (sessions && typeof sessions.visibleRecords === 'function') {
      try {
        for (const record of sessions.visibleRecords() ?? []) {
          if (!record || typeof record !== 'object') continue;
          const sid = sanitizeSessionId(record.id);
          if (!sid) continue;
          byId.set(sid, record);
          const usage = record.dotsUsage;
          if (isPlainObject(usage) && usage.status === 'running' && typeof usage.waveId === 'string') {
            const wid = usage.waveId.trim();
            if (wid && !byWaveId.has(wid)) byWaveId.set(wid, record);
          }
        }
      } catch {
        // Never let session lookup fail Dots activity snapshot.
      }
    }
    sessionIndex = { byId, byWaveId };
    return sessionIndex;
  }

  function ensureRefs() {
    if (refIndex !== null) return refIndex;
    const sessionRefs = new Map();
    const projectRefs = new Map();
    if (refs && typeof refs.registry?.read === 'function') {
      try {
        const doc = refs.registry.read();
        if (doc && typeof doc === 'object') {
          const cached = refsIndexCache.get(doc);
          if (cached) {
            refIndex = cached;
            return refIndex;
          }
          for (const rec of doc.records ?? []) {
            if (!rec || rec.releasedAt !== null) continue;
            if (rec.kind === 'session' && typeof rec.key === 'string') {
              sessionRefs.set(rec.key, rec);
            } else if (rec.kind === 'project' && typeof rec.key === 'string') {
              projectRefs.set(rec.key, rec);
            }
          }
          refIndex = { sessionRefs, projectRefs, fallback: false };
          refsIndexCache.set(doc, refIndex);
          return refIndex;
        }
      } catch {
        // Fall through to safe empty/fallback index.
      }
    }
    refIndex = { sessionRefs, projectRefs, fallback: Boolean(refs && typeof refs.refFor === 'function') };
    return refIndex;
  }

  function lookupSession(candidateIds, waveId) {
    const idx = ensureSessions();
    for (const sid of candidateIds) {
      if (!sid) continue;
      const found = idx.byId.get(sid);
      if (found) return { record: found, id: sid, verified: true };
    }
    if (waveId) {
      const byWave = idx.byWaveId.get(waveId);
      if (byWave) {
        const sid = sanitizeSessionId(byWave.id);
        if (sid) return { record: byWave, id: sid, verified: true };
      }
    }
    const firstId = candidateIds.find(Boolean) ?? null;
    return firstId ? { record: null, id: firstId, verified: false } : null;
  }

  function lookupSessionRef(id) {
    if (!id) return null;
    const idx = ensureRefs();
    const rec = idx.sessionRefs.get(id);
    if (rec?.ref) return String(rec.ref);
    if (idx.fallback) {
      try { return refs.refFor('session', id) ?? null; } catch { return null; }
    }
    return null;
  }

  function lookupProject(id, fallbackName) {
    if (!id) return null;
    const idx = ensureRefs();
    const rec = idx.projectRefs.get(id);
    let ref = rec?.ref ? String(rec.ref) : null;
    if (!ref && idx.fallback) {
      try { ref = refs.refFor('project', id) ?? null; } catch { ref = null; }
    }
    const authoritativeName = sanitizeDisplayText(rec?.title, { maxChars: 48 });
    return {
      id,
      ref,
      name: authoritativeName ?? fallbackName ?? null,
    };
  }

  return { lookupSession, lookupSessionRef, lookupProject };
}

function summarizeQueue(seat, ...queueResults) {
  let pending = 0;
  let blocked = 0;
  let adviserPending = seat === 'plus' ? 0 : null;
  let failure = null;
  let allUnconfigured = true;

  for (let i = 0; i < queueResults.length; i += 1) {
    const { result, isAdviser = false } = queueResults[i];
    if (!result || result.status === 'unconfigured') continue;
    allUnconfigured = false;
    if (result.status === 'missing') continue;
    if (result.status !== 'ok') {
      if (!failure) {
        failure = result.status === 'permission_denied'
          ? { status: 'permission_denied', reason: 'queue_permission_denied' }
          : result.status === 'corrupt'
            ? { status: 'corrupt', reason: 'queue_corrupt' }
            : { status: 'unreadable', reason: 'queue_unreadable' };
      }
      continue;
    }
    pending += result.data.pending;
    blocked += result.data.blocked;
    if (isAdviser) adviserPending = result.data.pending;
  }

  if (allUnconfigured) {
    return {
      queue: { status: 'unconfigured', pending: null, blocked: null, adviserPending: null },
      failureReason: null,
    };
  }
  if (failure) {
    return {
      queue: { status: failure.status, pending: null, blocked: null, adviserPending: null },
      failureReason: failure.reason,
    };
  }
  return {
    queue: { status: 'ok', pending, blocked, adviserPending },
    failureReason: null,
  };
}

function matchQueueItem(wave, queueDocs) {
  if (!wave) return null;
  for (const doc of queueDocs) {
    if (!doc) continue;
    if (wave.itemId && doc.byId.has(wave.itemId)) return doc.byId.get(wave.itemId);
    if (wave.waveId && doc.byWaveId.has(wave.waveId)) return doc.byWaveId.get(wave.waveId);
  }
  return null;
}

function inferWorkKind({ wave, queueItem, routine, hasSession }) {
  if (routine) return 'routine';
  const kind = wave?.kind ?? queueItem?.kind ?? null;
  const dualOpsKind = wave?.dualOpsKind ?? null;
  const sourceKind = wave?.sourceKind ?? null;
  const targetKind = wave?.targetKind ?? null;
  const bucket = wave?.bucket ?? null;
  if (kind === 'adviser' || sourceKind === 'adviser') return 'adviser';
  if (kind === 'proactive' || dualOpsKind === 'proactive' || bucket === 'dual_ops_proactive') return 'proactive';
  if (targetKind === 'session') return 'session';
  if (targetKind === 'requirement') return 'requirement';
  if (targetKind === 'catalog') return 'catalog';
  if (hasSession) return 'session';
  return 'unknown';
}

function isAutomatedSchedulerOrigin(wave, queueItem, workKind) {
  if (workKind === 'catalog' || workKind === 'proactive' || workKind === 'requirement') return true;
  const tag = wave?.sourceTag ?? queueItem?.sourceTag ?? '';
  return tag.startsWith('auto_') || tag.startsWith('extracted:') || tag === 'gazania_continuation_queue';
}

function buildAttribution({ wave = null, queueItem = null, lease = null, lookup }) {
  if (!wave && !queueItem && lease) {
    const matched = lookup.lookupSession([lease.sessionId], null);
    const session = matched
      ? {
          id: matched.id,
          ref: lookup.lookupSessionRef(matched.id),
          title: matched.verified ? sanitizeDisplayText(matched.record?.name, { maxChars: 80 }) : null,
          verified: matched.verified,
        }
      : null;
    const projectId = matched?.verified ? sanitizeProjectId(matched.record?.projectId) : null;
    const sessionCaller = matched?.verified
      ? (extractExplicitCaller(matched.record) ?? canonicalStaff(matched.record?.profile))
      : null;
    const caller = sessionCaller
      ?? (session?.verified
        ? { kind: 'session', profile: null, name: session.ref ?? session.title ?? 'Session', verified: true }
        : { kind: 'unknown', profile: null, name: null, verified: false });
    return {
      workKind: 'session',
      evidence: 'lease',
      waveId: null,
      startedAt: toIsoOrNull(lease.acquiredAtMs),
      subagents: null,
      caller,
      target: {
        session,
        project: lookup.lookupProject(projectId, null),
        requirementId: null,
        routine: null,
      },
    };
  }

  const primary = wave ?? queueItem;
  if (!primary) return null;
  const linkedQueue = wave ? queueItem : null;
  const routine = wave?.routine ?? queueItem?.routine ?? null;

  const candidateSessions = [
    wave?.originSessionId,
    wave?.targetSessionId,
    ...(wave?.linkedSessionIds ?? []),
    queueItem?.sessionId,
  ];
  const matched = lookup.lookupSession(candidateSessions, primary.waveId);
  const session = matched
    ? {
        id: matched.id,
        ref: lookup.lookupSessionRef(matched.id),
        title: matched.verified ? sanitizeDisplayText(matched.record?.name, { maxChars: 80 }) : null,
        verified: matched.verified,
      }
    : null;

  const projectId = wave?.projectId
    ?? linkedQueue?.projectId
    ?? (matched?.verified ? sanitizeProjectId(matched.record?.projectId) : null)
    ?? queueItem?.projectId
    ?? null;
  const projectFallbackName = routine?.scoped ? null : (wave?.projectName ?? queueItem?.projectName ?? null);
  const project = routine?.scoped ? null : lookup.lookupProject(projectId, projectFallbackName);
  const requirementId = wave?.requirementId ?? queueItem?.requirementId ?? null;
  const workKind = inferWorkKind({ wave, queueItem, routine, hasSession: Boolean(session) });

  // Precedence: explicit verified caller/employee -> linked session -> routine -> scheduler auto -> unknown.
  const explicitCaller = wave?.caller
    ?? queueItem?.caller
    ?? (matched?.verified ? (extractExplicitCaller(matched.record) ?? canonicalStaff(matched.record?.profile)) : null);

  let caller;
  if (explicitCaller) {
    caller = explicitCaller;
  } else if (session?.verified) {
    caller = { kind: 'session', profile: null, name: session.ref ?? session.title ?? 'Session', verified: true };
  } else if (routine) {
    caller = { kind: 'routine', profile: null, name: 'Routine', verified: true };
  } else if (isAutomatedSchedulerOrigin(wave, queueItem, workKind)) {
    caller = { kind: 'system', profile: null, name: 'Auto research', verified: false };
  } else {
    caller = { kind: 'unknown', profile: null, name: null, verified: false };
  }

  const evidence = session?.verified
    ? 'linked_session'
    : (wave ? 'scheduler_wave' : 'queue_item');

  return {
    workKind,
    evidence,
    waveId: primary.waveId ?? null,
    startedAt: toIsoOrNull(wave?.startedAtMs ?? queueItem?.updatedAtMs ?? null),
    subagents: wave?.subagents ?? null,
    caller,
    target: {
      session,
      project,
      requirementId,
      routine,
    },
  };
}

function emptyTarget() {
  return { session: null, project: null, requirementId: null, routine: null };
}

function makeUnavailableSeat({ seat, name, sourceStatus, reason, queue, staleAfterMs, updatedAtMs = null, lastTickAtMs = null, attribution = null, lastKnownState = null }) {
  return {
    seat,
    name,
    state: 'unavailable',
    lastKnownState,
    reason,
    workKind: attribution?.workKind ?? null,
    evidence: attribution?.evidence ?? 'none',
    submissionUncertain: false,
    startedAt: attribution?.startedAt ?? null,
    subagents: attribution?.subagents ?? null,
    waveId: attribution?.waveId ?? null,
    caller: attribution?.caller ?? { kind: 'unknown', profile: null, name: null, verified: false },
    target: attribution?.target ?? emptyTarget(),
    queue,
    source: {
      status: sourceStatus,
      stale: false,
      updatedAt: toIsoOrNull(updatedAtMs),
      lastTickAt: toIsoOrNull(lastTickAtMs),
      staleAfterMs,
    },
  };
}

function resolveUpdatedAtMs(candidates, nowMs, maxFutureSkewMs) {
  let latest = null;
  for (const ms of candidates) {
    if (typeof ms !== 'number' || !Number.isFinite(ms)) continue;
    if (ms > nowMs + maxFutureSkewMs) return { future: true, ms: null };
    if (latest === null || ms > latest) latest = ms;
  }
  return { future: false, ms: latest };
}

function evaluateProSeat({ stateRes, proQueueRes, lookup, nowMs, staleAfterMs, submitGraceMs, maxFutureSkewMs }) {
  const seat = 'pro';
  const name = 'Monet';
  const { queue, failureReason: queueFailure } = summarizeQueue(seat, { result: proQueueRes });

  if (stateRes.status !== 'ok') {
    return makeUnavailableSeat({
      seat, name, sourceStatus: stateRes.status, reason: stateRes.code, queue, staleAfterMs,
    });
  }

  const data = stateRes.data;
  const active = data.activeWave;
  const updated = resolveUpdatedAtMs(
    [data.lastTickAtMs, active?.lastCheckedAtMs, active?.startedAtMs, data.lastErrorAtMs],
    nowMs,
    maxFutureSkewMs,
  );
  if (updated.future || updated.ms === null) {
    return makeUnavailableSeat({
      seat, name, sourceStatus: 'corrupt', reason: 'invalid_timestamp', queue, staleAfterMs,
    });
  }

  const stale = nowMs - updated.ms > staleAfterMs;
  const proQueueDoc = proQueueRes.status === 'ok' ? proQueueRes.data : null;
  const matchedItem = matchQueueItem(active, [proQueueDoc]);
  const action = data.action;

  let derivedState = 'idle';
  let reason = null;
  let lastKnownState = null;
  let attribution = null;
  let sourceStatus = 'ok';

  if (active) {
    attribution = buildAttribution({ wave: active, queueItem: matchedItem, lookup });
    if (action.kind === 'error') {
      derivedState = 'unavailable';
      lastKnownState = active.submissionUncertain ? 'submission_uncertain' : 'running';
      reason = 'scheduler_error';
      sourceStatus = 'error';
    } else if (active.submissionUncertain) {
      const refMs = active.startedAtMs ?? data.lastTickAtMs;
      const elapsed = Math.max(0, nowMs - refMs);
      if (action.kind === 'submitting' && elapsed <= submitGraceMs) {
        derivedState = 'submitting';
        reason = 'submitting';
      } else {
        derivedState = 'submission_uncertain';
        reason = 'awaiting_submit_review';
      }
    } else if (action.kind === 'awaiting_submit_review') {
      derivedState = 'submission_uncertain';
      reason = 'awaiting_submit_review';
    } else if (action.kind === 'waiting') {
      derivedState = 'waiting';
      reason = 'awaiting_delivery';
    } else {
      derivedState = 'running';
    }
  } else {
    const uncertainItem = proQueueDoc?.uncertainItems?.[0] ?? null;
    const submittingItem = proQueueDoc?.submittingItems?.[0] ?? null;
    if (uncertainItem) {
      derivedState = 'submission_uncertain';
      reason = 'awaiting_submit_review';
      attribution = buildAttribution({ queueItem: uncertainItem, lookup });
    } else if (submittingItem) {
      const elapsed = submittingItem.updatedAtMs !== null ? Math.max(0, nowMs - submittingItem.updatedAtMs) : Infinity;
      derivedState = elapsed <= submitGraceMs ? 'submitting' : 'submission_uncertain';
      reason = derivedState === 'submitting' ? 'submitting' : 'awaiting_submit_review';
      attribution = buildAttribution({ queueItem: submittingItem, lookup });
    } else if (action.kind === 'awaiting_submit_review' || action.kind === 'submitting') {
      derivedState = 'submission_uncertain';
      reason = 'awaiting_submit_review';
    } else if (queueFailure) {
      derivedState = 'unavailable';
      reason = queueFailure;
      sourceStatus = 'error';
    } else if (action.kind === 'ui_busy_external') {
      derivedState = 'busy_external';
      reason = 'ui_busy_external';
    } else if (action.kind === 'submit_failed') {
      derivedState = 'unavailable';
      reason = 'submit_failed';
      sourceStatus = 'error';
    } else if (action.kind === 'error') {
      derivedState = 'unavailable';
      reason = 'scheduler_error';
      sourceStatus = 'error';
    } else {
      derivedState = 'idle';
    }
  }

  if (stale) {
    if (derivedState !== 'unavailable') lastKnownState = derivedState;
    derivedState = 'stale';
    reason = 'tick_stale';
    sourceStatus = 'stale';
  }

  const caller = attribution?.caller ?? (
    derivedState === 'idle'
      ? { kind: 'unassigned', profile: null, name: null, verified: true }
      : { kind: 'unknown', profile: null, name: null, verified: false }
  );

  return {
    seat,
    name,
    state: derivedState,
    lastKnownState,
    reason,
    workKind: attribution?.workKind ?? (derivedState === 'busy_external' ? 'external' : null),
    evidence: attribution?.evidence ?? (derivedState === 'busy_external' ? 'external_status' : 'none'),
    submissionUncertain: derivedState === 'submitting' || derivedState === 'submission_uncertain'
      || lastKnownState === 'submitting' || lastKnownState === 'submission_uncertain',
    startedAt: attribution?.startedAt ?? null,
    subagents: attribution?.subagents ?? null,
    waveId: attribution?.waveId ?? null,
    caller,
    target: attribution?.target ?? emptyTarget(),
    queue,
    source: {
      status: sourceStatus,
      stale,
      updatedAt: toIsoOrNull(updated.ms),
      lastTickAt: toIsoOrNull(data.lastTickAtMs),
      staleAfterMs,
    },
  };
}

function evaluatePlusSeat({ stateRes, statusRes, plusQueueRes, adviserQueueRes, leaseRes, lookup, nowMs, staleAfterMs, submitGraceMs, maxFutureSkewMs }) {
  const seat = 'plus';
  const name = 'Monet Plus';
  const { queue, failureReason: queueFailure } = summarizeQueue(
    seat,
    { result: plusQueueRes, isAdviser: false },
    { result: adviserQueueRes, isAdviser: true },
  );

  if (stateRes.status !== 'ok') {
    return makeUnavailableSeat({
      seat, name, sourceStatus: stateRes.status, reason: stateRes.code, queue, staleAfterMs,
    });
  }

  const data = stateRes.data;
  const active = data.activeWave;
  const statusDoc = statusRes.status === 'ok' ? statusRes.data : null;
  const statusFresh = Boolean(
    statusDoc
    && statusDoc.atMs <= nowMs + maxFutureSkewMs
    && statusDoc.atMs >= data.lastTickAtMs - STATUS_TICK_MATCH_WINDOW_MS
    && nowMs - statusDoc.atMs <= staleAfterMs,
  );
  const statusAction = statusFresh ? statusDoc.plusAction : null;

  const updated = resolveUpdatedAtMs(
    [data.lastTickAtMs, data.lastInspectAtMs, active?.lastCheckedAtMs, active?.startedAtMs, data.lastErrorAtMs],
    nowMs,
    maxFutureSkewMs,
  );
  if (updated.future || updated.ms === null) {
    return makeUnavailableSeat({
      seat, name, sourceStatus: 'corrupt', reason: 'invalid_timestamp', queue, staleAfterMs,
    });
  }

  const stale = nowMs - updated.ms > staleAfterMs;
  const plusQueueDoc = plusQueueRes.status === 'ok' ? plusQueueRes.data : null;
  const adviserQueueDoc = adviserQueueRes.status === 'ok' ? adviserQueueRes.data : null;
  const matchedItem = matchQueueItem(active, [adviserQueueDoc, plusQueueDoc]);
  const action = data.action;

  const activeLease = (
    leaseRes.status === 'ok'
    && leaseRes.data.seat === 'plus'
    && leaseRes.data.sessionId
    && leaseRes.data.expiresAtMs !== null
    && leaseRes.data.expiresAtMs > nowMs
  ) ? leaseRes.data : null;
  const leaseFailure = (leaseRes.status !== 'ok' && leaseRes.status !== 'missing' && leaseRes.status !== 'unconfigured')
    ? (leaseRes.status === 'permission_denied' ? 'permission_denied' : leaseRes.code)
    : null;

  let derivedState = 'idle';
  let reason = null;
  let lastKnownState = null;
  let attribution = null;
  let sourceStatus = 'ok';

  if (active) {
    attribution = buildAttribution({ wave: active, queueItem: matchedItem, lookup });
    if (active.submissionUncertain) {
      const refMs = active.startedAtMs ?? data.lastTickAtMs;
      const elapsed = Math.max(0, nowMs - refMs);
      if (action.kind === 'submitting' && statusAction !== 'plus_awaiting_submit_review' && elapsed <= submitGraceMs) {
        derivedState = 'submitting';
        reason = 'submitting';
      } else {
        derivedState = 'submission_uncertain';
        reason = 'awaiting_submit_review';
      }
    } else if (statusAction === 'plus_awaiting_submit_review' || action.kind === 'awaiting_submit_review') {
      derivedState = 'submission_uncertain';
      reason = 'awaiting_submit_review';
    } else if (statusAction === 'plus_inspect_error') {
      derivedState = 'unavailable';
      lastKnownState = 'running';
      reason = 'inspect_error';
      sourceStatus = 'error';
    } else if (action.kind === 'error') {
      derivedState = 'unavailable';
      lastKnownState = 'running';
      reason = 'scheduler_error';
      sourceStatus = 'error';
    } else {
      derivedState = 'running';
    }
  } else {
    const uncertainItem = adviserQueueDoc?.uncertainItems?.[0] ?? plusQueueDoc?.uncertainItems?.[0] ?? null;
    const submittingItem = adviserQueueDoc?.submittingItems?.[0] ?? plusQueueDoc?.submittingItems?.[0] ?? null;
    if (uncertainItem) {
      derivedState = 'submission_uncertain';
      reason = 'awaiting_submit_review';
      attribution = buildAttribution({ queueItem: uncertainItem, lookup });
    } else if (submittingItem) {
      const elapsed = submittingItem.updatedAtMs !== null ? Math.max(0, nowMs - submittingItem.updatedAtMs) : Infinity;
      derivedState = elapsed <= submitGraceMs ? 'submitting' : 'submission_uncertain';
      reason = derivedState === 'submitting' ? 'submitting' : 'awaiting_submit_review';
      attribution = buildAttribution({ queueItem: submittingItem, lookup });
    } else if (queueFailure) {
      derivedState = 'unavailable';
      reason = queueFailure;
      sourceStatus = 'error';
    } else if (statusRes.status !== 'ok' && statusRes.status !== 'missing' && statusRes.status !== 'unconfigured') {
      derivedState = 'unavailable';
      reason = statusRes.status === 'permission_denied' ? 'permission_denied' : statusRes.code;
      sourceStatus = statusRes.status;
    } else if (statusAction === 'plus_awaiting_submit_review') {
      derivedState = 'submission_uncertain';
      reason = 'awaiting_submit_review';
    } else if (statusAction === 'plus_wave_running' || statusAction === 'plus_dispatched' || statusAction === 'plus_waiting_poll_interval') {
      derivedState = 'unavailable';
      reason = 'io_error';
      sourceStatus = 'error';
    } else if (statusAction === 'skipped_gazania_pending') {
      derivedState = 'busy_external';
      reason = 'external_pending_collect';
    } else if (statusAction === 'skipped_plus_busy') {
      if (statusDoc.plusUiChecked === false) {
        derivedState = 'unavailable';
        reason = 'ui_unverified';
        sourceStatus = 'error';
      } else {
        derivedState = 'busy_external';
        reason = 'ui_busy_external';
      }
    } else if (statusAction === 'plus_inspect_error') {
      derivedState = 'unavailable';
      reason = 'inspect_error';
      sourceStatus = 'error';
    } else if (statusAction === 'plus_submit_failed') {
      derivedState = 'unavailable';
      reason = 'submit_failed';
      sourceStatus = 'error';
    } else if (statusAction === 'plus_item_rejected') {
      derivedState = 'unavailable';
      reason = 'item_rejected';
      sourceStatus = 'error';
    } else if (statusAction === 'idle_no_plus_items' || statusAction === 'plus_wave_collected' || statusAction === 'plus_wave_timed_out') {
      if (activeLease) {
        derivedState = 'reserved';
        reason = 'interactive_lease';
        attribution = buildAttribution({ lease: activeLease, lookup });
      } else if (leaseFailure) {
        derivedState = 'unavailable';
        reason = leaseFailure;
        sourceStatus = 'error';
      } else {
        derivedState = 'idle';
      }
    } else if (action.kind === 'awaiting_submit_review' || action.kind === 'submitting') {
      derivedState = 'submission_uncertain';
      reason = 'awaiting_submit_review';
    } else if (action.kind === 'plus_ui_busy_or_unverified') {
      derivedState = 'busy_external';
      reason = 'ui_unverified';
    } else if (action.kind === 'skipped_gazania_pending') {
      derivedState = 'busy_external';
      reason = 'external_pending_collect';
    } else if (action.kind === 'ui_busy_external') {
      derivedState = 'busy_external';
      reason = 'ui_busy_external';
    } else if (action.kind === 'submit_failed') {
      derivedState = 'unavailable';
      reason = 'submit_failed';
      sourceStatus = 'error';
    } else if (action.kind === 'error') {
      derivedState = 'unavailable';
      reason = 'scheduler_error';
      sourceStatus = 'error';
    } else if (activeLease) {
      derivedState = 'reserved';
      reason = 'interactive_lease';
      attribution = buildAttribution({ lease: activeLease, lookup });
    } else if (leaseFailure) {
      derivedState = 'unavailable';
      reason = leaseFailure;
      sourceStatus = 'error';
    } else {
      derivedState = 'idle';
    }
  }

  if (stale) {
    if (derivedState !== 'unavailable') lastKnownState = derivedState;
    derivedState = 'stale';
    reason = 'tick_stale';
    sourceStatus = 'stale';
  }

  const caller = attribution?.caller ?? (
    derivedState === 'idle'
      ? { kind: 'unassigned', profile: null, name: null, verified: true }
      : { kind: 'unknown', profile: null, name: null, verified: false }
  );

  return {
    seat,
    name,
    state: derivedState,
    lastKnownState,
    reason,
    workKind: attribution?.workKind ?? (derivedState === 'busy_external' ? 'external' : null),
    evidence: attribution?.evidence ?? (derivedState === 'busy_external' ? 'external_status' : 'none'),
    submissionUncertain: derivedState === 'submitting' || derivedState === 'submission_uncertain'
      || lastKnownState === 'submitting' || lastKnownState === 'submission_uncertain',
    startedAt: attribution?.startedAt ?? null,
    subagents: attribution?.subagents ?? null,
    waveId: attribution?.waveId ?? null,
    caller,
    target: attribution?.target ?? emptyTarget(),
    queue,
    source: {
      status: sourceStatus,
      stale,
      updatedAt: toIsoOrNull(updated.ms),
      lastTickAt: toIsoOrNull(data.lastTickAtMs),
      staleAfterMs,
    },
  };
}

// Exclude the per-request `observedAt` stamp from the ETag so unchanged 5 s
// polls answer 304 Not Modified, while any state, staleness, queue, or
// attribution change (including wall-clock expiry into `stale`) flips to 200.
export function dotsActivityEtag(snapshot) {
  if (!isPlainObject(snapshot)) return etagForJson(snapshot);
  const { observedAt: _observedAt, ...stable } = snapshot;
  return etagForJson(stable);
}

export function createDotsActivityReader({
  supervisorFile = null,
  stateRoot = null,
  autopilotStateDir = null,
  dualStateDir = null,
  sessions = null,
  refs = null,
  now = () => Date.now(),
  proStaleAfterMs = DEFAULT_PRO_STALE_AFTER_MS,
  plusStaleAfterMs = DEFAULT_PLUS_STALE_AFTER_MS,
  submitConfirmGraceMs = DEFAULT_SUBMIT_CONFIRM_GRACE_MS,
  maxFutureSkewMs = DEFAULT_MAX_FUTURE_SKEW_MS,
} = {}) {
  const dirs = resolveDotsStateDirs({ supervisorFile, stateRoot, autopilotStateDir, dualStateDir });
  const reader = createMemoizedFileReader();
  const refsIndexCache = new WeakMap();
  let inflight = null;

  async function computeSnapshot() {
    const nowMs = now();
    const [proStateRes, plusStateRes, statusRes, proQueueRes, plusQueueRes, adviserQueueRes, leaseRes] = await Promise.all([
      reader.readProjected(dirs.autopilotStateDir, 'state.json', MAX_STATE_BYTES, projectProState),
      reader.readProjected(dirs.dualStateDir, 'plus_state.json', MAX_STATE_BYTES, projectPlusState),
      reader.readProjected(dirs.dualStateDir, 'status.json', MAX_STATUS_BYTES, projectDualStatus),
      reader.readProjected(dirs.dualStateDir, 'pro_queue.json', MAX_QUEUE_BYTES, projectQueueFile),
      reader.readProjected(dirs.dualStateDir, 'plus_queue.json', MAX_QUEUE_BYTES, projectQueueFile),
      reader.readProjected(dirs.dualStateDir, 'adviser_queue.json', MAX_QUEUE_BYTES, projectQueueFile),
      reader.readProjected(dirs.dualStateDir, 'slot_lease.json', MAX_LEASE_BYTES, projectLeaseFile),
    ]);

    const lookup = buildLookupContext(sessions, refs, refsIndexCache);
    const pro = evaluateProSeat({
      stateRes: proStateRes,
      proQueueRes,
      lookup,
      nowMs,
      staleAfterMs: proStaleAfterMs,
      submitGraceMs: submitConfirmGraceMs,
      maxFutureSkewMs,
    });
    const plus = evaluatePlusSeat({
      stateRes: plusStateRes,
      statusRes,
      plusQueueRes,
      adviserQueueRes,
      leaseRes,
      lookup,
      nowMs,
      staleAfterMs: plusStaleAfterMs,
      submitGraceMs: submitConfirmGraceMs,
      maxFutureSkewMs,
    });

    return {
      schema: DOTS_ACTIVITY_SCHEMA,
      observedAt: new Date(nowMs).toISOString(),
      freshWindowMs: {
        pro: proStaleAfterMs,
        plus: plusStaleAfterMs,
      },
      seats: [pro, plus],
    };
  }

  return function readDotsActivity() {
    if (inflight) return inflight;
    const run = computeSnapshot().finally(() => {
      if (inflight === run) inflight = null;
    });
    inflight = run;
    return run;
  };
}
