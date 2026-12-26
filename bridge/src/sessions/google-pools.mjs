// Read-only, privacy-safe projection of the owner's Google pools (Antigravity
// account priority + usage, Colab concurrency, and Web Gemini task usage).
//
// Every file is read with O_NOFOLLOW | O_NONBLOCK under a 512 KiB cap. Nothing
// here emits emails, URLs, filesystem paths, prompts, tokens, or keyring names,
// and a missing/corrupt source always fails closed instead of throwing.

import { execFile } from 'node:child_process';
import { constants } from 'node:fs';
import { lstat, open, readdir } from 'node:fs/promises';
import { homedir } from 'node:os';
import { basename, dirname, join } from 'node:path';
import { promisify } from 'node:util';
import { createColabStatusReader } from './colab-status.mjs';

export const GOOGLE_POOLS_SCHEMA = 'laa.google-pools.v1';
export const GOOGLE_COMPUTE_SCHEMA = 'laa.google-compute.v1';

const MAX_READ_BYTES = 512 * 1024;
const COLAB_ACCOUNTS_SCHEMA = 'laa.colab-accounts.v1';
const GEMINI_USAGE_SCHEMA = 'laa.gemini-task-usage.v1';
const COLAB_STALE_MS = 30 * 60 * 1000;
const USAGE_STALE_MS = 30 * 60 * 1000;
const WEB_USAGE_STALE_MS = 45 * 60 * 1000;
const LIVE_COLAB_COOLDOWN_MS = 45_000;
const LIVE_COLAB_TTL_MS = 120_000;
const LIVE_COLAB_WAIT_MS = 300;
const DAY_MS = 24 * 60 * 60 * 1000;
const OPEN_FLAGS = constants.O_RDONLY | (constants.O_NOFOLLOW ?? 0) | (constants.O_NONBLOCK ?? 0);
const run = promisify(execFile);

const isPlainObject = (value) => Boolean(value) && typeof value === 'object' && !Array.isArray(value);
const hasOwn = (object, key) => Object.prototype.hasOwnProperty.call(object, key);
const ALLOWED_WEB_MODELS = Object.freeze(['neon', 'carbon', 'helium']);

function normalizeAccountId(value) {
  if (typeof value !== 'string') return null;
  const trimmed = value.trim();
  if (!trimmed) return null;
  if (trimmed === 'ultra') return 'ultra1';
  if (trimmed === 'ultra1' || trimmed === 'ultra2' || trimmed === 'sub4') return trimmed;
  return null;
}

function normalizeGoogleAccount(value) {
  const id = normalizeAccountId(value);
  return id === 'ultra1' || id === 'ultra2' || id === 'sub4' ? id : null;
}

function normalizeWebAccount(value) {
  const id = normalizeAccountId(value);
  return id === 'ultra1' || id === 'ultra2' ? id : null;
}

function normalizeWebModel(value) {
  if (typeof value !== 'string') return null;
  const model = value.trim().toLowerCase();
  return ALLOWED_WEB_MODELS.includes(model) ? model : null;
}

function firstFinite(...values) {
  for (const value of values) {
    if (typeof value === 'number' && Number.isFinite(value)) return value;
  }
  return null;
}

function firstNonNegInt(...values) {
  for (const value of values) {
    if (Number.isInteger(value) && value >= 0) return value;
  }
  return null;
}

function firstPosInt(...values) {
  for (const value of values) {
    if (Number.isInteger(value) && value >= 1) return value;
  }
  return null;
}

function firstNonNegNumber(...values) {
  for (const value of values) {
    if (typeof value === 'number' && Number.isFinite(value) && value >= 0) return value;
  }
  return null;
}

function toMs(value) {
  if (typeof value === 'number' && Number.isFinite(value) && value > 0) return value;
  if (typeof value === 'string' && value.trim()) {
    const parsed = Date.parse(value);
    if (Number.isFinite(parsed)) return parsed;
  }
  return null;
}

function safeTimeString(value) {
  if (typeof value === 'number' && Number.isFinite(value) && value > 0) return new Date(value).toISOString();
  if (typeof value !== 'string') return null;
  const trimmed = value.trim();
  if (!trimmed || trimmed.length > 40) return null;
  const parsed = Date.parse(trimmed);
  return Number.isFinite(parsed) ? trimmed : null;
}

function safeDateString(value) {
  if (typeof value === 'number' && Number.isFinite(value) && value > 0) return new Date(value).toISOString();
  if (typeof value !== 'string') return null;
  const trimmed = value.trim();
  if (!trimmed || trimmed.length > 40) return null;
  return /^\d{4}-\d{2}-\d{2}(?:[T ].*)?$/.test(trimmed) ? trimmed : null;
}

function todayJst(nowMs) {
  try {
    return new Intl.DateTimeFormat('en-CA', { timeZone: 'Asia/Tokyo' }).format(new Date(nowMs));
  } catch {
    return new Date(nowMs + 9 * 60 * 60 * 1000).toISOString().slice(0, 10);
  }
}

function documentTimestamp(data, accountTimestamps = []) {
  const top = toMs(data?.updatedAt ?? data?.updated_at ?? data?.checkedAt ?? data?.checked_at
    ?? data?.observedAt ?? data?.observed_at ?? data?.fetchedAt ?? data?.fetched_at ?? null);
  if (top !== null) return top;
  let latest = null;
  for (const value of accountTimestamps) {
    const ms = toMs(value);
    if (ms !== null && (latest === null || ms > latest)) latest = ms;
  }
  return latest;
}

function isFreshAt(timestampMs, nowMs, staleMs = USAGE_STALE_MS) {
  if (timestampMs === null) return true;
  return nowMs - timestampMs <= staleMs;
}

async function checkDir(dir) {
  if (typeof dir !== 'string' || !dir.trim()) return { status: 'unconfigured' };
  try {
    const stats = await lstat(dir);
    if (stats.isSymbolicLink() || !stats.isDirectory()) return { status: 'unreadable' };
    return { status: 'ok' };
  } catch (error) {
    return { status: error?.code === 'ENOENT' ? 'missing' : 'unreadable' };
  }
}

async function readBoundedJson(dir, filename, maxBytes = MAX_READ_BYTES) {
  const dirCheck = await checkDir(dir);
  if (dirCheck.status !== 'ok') return dirCheck;
  let handle = null;
  try {
    handle = await open(join(dir, filename), OPEN_FLAGS);
    const stats = await handle.stat();
    if (!stats.isFile()) return { status: 'unreadable' };
    if (stats.size > maxBytes) return { status: 'too_large' };
    const buffer = Buffer.alloc(Math.max(0, Math.min(stats.size, maxBytes)));
    let offset = 0;
    while (offset < buffer.length) {
      const { bytesRead } = await handle.read(buffer, offset, buffer.length - offset, offset);
      if (bytesRead <= 0) break;
      offset += bytesRead;
    }
    const text = buffer.subarray(0, offset).toString('utf8');
    try {
      return { status: 'ok', data: JSON.parse(text) };
    } catch {
      return { status: 'corrupt' };
    }
  } catch (error) {
    if (error?.code === 'ENOENT') return { status: 'missing' };
    return { status: 'unreadable' };
  } finally {
    if (handle) { try { await handle.close(); } catch { /* ignore */ } }
  }
}

async function readTailLinesInfo(dir, filename, { maxBytes = 256 * 1024, maxLines = 20 } = {}) {
  const dirCheck = await checkDir(dir);
  if (dirCheck.status !== 'ok') return { exists: false, lines: [] };
  let handle = null;
  try {
    handle = await open(join(dir, filename), OPEN_FLAGS);
    const stats = await handle.stat();
    if (!stats.isFile()) return { exists: false, lines: [] };
    if (stats.size <= 0) return { exists: true, lines: [] };
    const start = Math.max(0, stats.size - maxBytes);
    const length = Math.min(stats.size, maxBytes);
    const buffer = Buffer.alloc(length);
    let offset = 0;
    while (offset < length) {
      const { bytesRead } = await handle.read(buffer, offset, length - offset, start + offset);
      if (bytesRead <= 0) break;
      offset += bytesRead;
    }
    let text = buffer.subarray(0, offset).toString('utf8');
    if (start > 0) {
      const newline = text.indexOf('\n');
      text = newline >= 0 ? text.slice(newline + 1) : '';
    }
    const lines = text.split('\n').map((line) => line.trim()).filter(Boolean).slice(-maxLines);
    return { exists: true, lines };
  } catch {
    return { exists: false, lines: [] };
  } finally {
    if (handle) { try { await handle.close(); } catch { /* ignore */ } }
  }
}

async function listJsonFiles(dir) {
  const dirCheck = await checkDir(dir);
  if (dirCheck.status !== 'ok') return { exists: false, names: [] };
  try {
    const names = await readdir(dir);
    return { exists: true, names: names.filter((name) => typeof name === 'string' && name.endsWith('.json')) };
  } catch {
    return { exists: false, names: [] };
  }
}

async function readQueueBucket(dir, maxFiles = 200) {
  const listed = await listJsonFiles(dir);
  if (!listed.exists) return { exists: false, count: 0, jobs: [] };
  const jobs = [];
  for (const name of listed.names.slice(0, maxFiles)) {
    const res = await readBoundedJson(dir, name, 64 * 1024);
    if (res.status !== 'ok' || !isPlainObject(res.data)) continue;
    const job = res.data;
    const accountId = normalizeWebAccount(job.accountId ?? job.account ?? job.account_id ?? null);
    const model = normalizeWebModel(job.model ?? null);
    const ms = toMs(job.timestamp ?? job.at ?? job.submittedAt ?? job.submitted_at ?? job.createdAt ?? job.created_at ?? null);
    jobs.push({ accountId, model, ms });
  }
  return { exists: true, count: listed.names.length, jobs };
}

export function resolveGooglePoolsDirs({
  supervisorFile = null,
  stateRoot = null,
  agyStateDir = null,
  usageStateDir = null,
  colabStateDir = null,
  colabLlmStateDir = null,
  geminiTaskStateDir = null,
} = {}) {
  let root = typeof stateRoot === 'string' && stateRoot.trim() ? stateRoot.trim() : null;
  if (!root && typeof supervisorFile === 'string' && supervisorFile.trim()) {
    const parent = dirname(supervisorFile.trim());
    if (basename(parent) === 'laa-orchestrate') root = dirname(parent);
  }
  const pick = (explicit, name) => (typeof explicit === 'string' && explicit.trim()
    ? explicit.trim()
    : (root ? join(root, name) : null));
  return {
    root,
    agyStateDir: pick(agyStateDir, 'laa-agy'),
    usageStateDir: pick(usageStateDir, 'laa-usage'),
    colabStateDir: pick(colabStateDir, 'laa-colab'),
    colabLlmStateDir: pick(colabLlmStateDir, 'laa-colab-llm'),
    geminiTaskStateDir: pick(geminiTaskStateDir, 'laa-gemini-task'),
  };
}

function stableClone(value, flags = { seenColab: false, inColabAccounts: false }) {
  if (Array.isArray(value)) return value.map((child) => stableClone(child, flags));
  if (isPlainObject(value)) {
    const out = {};
    for (const [key, child] of Object.entries(value)) {
      if (key === 'observedAt') continue;
      if (flags.inColabAccounts && key === 'updatedAt') continue;
      if (key === 'balance' && typeof child === 'number' && Number.isFinite(child)) {
        out[key] = Math.round(child);
        continue;
      }
      if (key === 'rate' && typeof child === 'number' && Number.isFinite(child)) {
        out[key] = Math.round(child * 10) / 10;
        continue;
      }
      const nextFlags = {
        seenColab: flags.seenColab || key === 'colab',
        inColabAccounts: flags.inColabAccounts || (key === 'accounts' && flags.seenColab),
      };
      out[key] = stableClone(child, nextFlags);
    }
    return out;
  }
  return value;
}

// Steady-state polls compare equal: probe observation stamps are volatile.
export function googlePoolsStableForEtag(pools) {
  return stableClone(pools);
}

function emptyPriority() {
  return { sessionPreferred: null, computePreferred: null, activeSessionAccount: null, failoverActive: false, accounts: [] };
}

function emptyComputeGoogle() {
  return { preferred: null, active: null, failoverActive: false, reason: null, fresh: false, accounts: [] };
}

function unavailableColab() {
  return {
    state: 'unavailable',
    preferred: 'ultra1',
    totalActive: null,
    totalLimit: null,
    accounts: { ultra1: null, ultra2: null },
    llmRuntime: { state: 'unavailable', account: null, gpu: null },
  };
}

function emptyComputeColab() {
  return {
    preferred: null,
    fresh: false,
    accounts: [
      { id: 'ultra1', active: null, limit: null, balance: null, rate: null, fresh: false },
      { id: 'ultra2', active: null, limit: null, balance: null, rate: null, fresh: false },
    ],
    llm: { state: 'unavailable', gpu: null, account: null },
  };
}

function unavailableWebGemini() {
  return {
    state: 'unavailable',
    accounts: { ultra1: null, ultra2: null },
    runningCount: 0,
    submittedCount: 0,
    pendingCount: 0,
    submits24h: 0,
    receipts24h: 0,
    lastAccount: null,
    lastModel: null,
    lastUsedAt: null,
  };
}

function emptyComputeWeb() {
  return {
    activeAccount: null,
    fresh: false,
    accounts: [
      { id: 'ultra1', running: 0, queued: 0, submits24h: 0, lastSubmitAt: null, lastModel: null, limited: false, fresh: false },
      { id: 'ultra2', running: 0, queued: 0, submits24h: 0, lastSubmitAt: null, lastModel: null, limited: false, fresh: false },
    ],
  };
}

function normalizeMarkReason(raw) {
  if (typeof raw !== 'string') return 'other';
  const text = raw.trim().toLowerCase();
  if (!text) return 'other';
  if (text.includes('week')) return 'weekly';
  if (text.includes('five') || text.includes('5h') || text.includes('5_hour') || text.includes('hour')) return 'five_hour';
  return 'other';
}

function parseMarks(data, nowMs) {
  const marks = new Map();
  if (!isPlainObject(data)) return marks;
  const container = isPlainObject(data.accounts) ? data.accounts
    : (isPlainObject(data.marks) ? data.marks : data);
  for (const rawKey of ['ultra', 'ultra2', 'sub4']) {
    const id = rawKey === 'ultra' ? 'ultra1' : rawKey;
    const entry = hasOwn(container, rawKey) ? container[rawKey]
      : (hasOwn(container, id) ? container[id] : null);
    if (entry === null || entry === undefined || entry === false) continue;
    if (entry === true) { marks.set(id, { reason: 'other', untilMs: null }); continue; }
    if (typeof entry === 'string') {
      const stringMs = toMs(entry);
      if (stringMs !== null) {
        if (stringMs > nowMs) marks.set(id, { reason: 'other', untilMs: stringMs });
        continue;
      }
      const text = entry.trim().toLowerCase();
      if (!text || ['ok', 'none', 'clear', 'available', 'ready'].includes(text)) continue;
      marks.set(id, { reason: normalizeMarkReason(text), untilMs: null });
      continue;
    }
    if (!isPlainObject(entry)) continue;
    if (typeof entry.gemini === 'string') {
      const geminiMs = toMs(entry.gemini);
      if (geminiMs !== null && geminiMs > nowMs) {
        marks.set(id, { reason: 'other', untilMs: geminiMs });
        continue;
      }
    }
    const untilMs = toMs(entry.until ?? entry.untilAt ?? entry.until_at ?? entry.expiresAt
      ?? entry.expires_at ?? entry.resetsAt ?? entry.resetAt ?? entry.reset_at ?? null);
    if (untilMs !== null && untilMs <= nowMs) continue;
    const markText = typeof entry.mark === 'string' ? entry.mark.trim().toLowerCase() : '';
    const reasonText = typeof entry.reason === 'string' ? entry.reason.trim().toLowerCase() : '';
    const kindText = typeof entry.kind === 'string' ? entry.kind.trim().toLowerCase() : '';
    const stateText = typeof entry.state === 'string' ? entry.state.trim().toLowerCase() : '';
    const negativeFlag = entry.marked === true || entry.failed === true || entry.exhausted === true
      || entry.limited === true || entry.blocked === true || entry.available === false || entry.ok === false
      || ['exhausted', 'limited', 'failed', 'blocked', 'marked', 'unavailable', 'error'].includes(stateText)
      || (markText && !['ok', 'none', 'clear', 'available', 'ready'].includes(markText))
      || (reasonText && !['ok', 'none', 'clear', 'available', 'ready'].includes(reasonText))
      || (kindText && !['ok', 'none', 'clear', 'available', 'ready'].includes(kindText));
    if (!negativeFlag) continue;
    const rawReason = reasonText || kindText || markText || stateText || null;
    marks.set(id, { reason: normalizeMarkReason(rawReason), untilMs });
  }
  return marks;
}

function indexUsageAccounts(data) {
  if (!isPlainObject(data)) return {};
  const raw = data.accounts;
  if (Array.isArray(raw)) {
    const out = {};
    for (const row of raw) {
      if (!isPlainObject(row) || typeof row.id !== 'string') continue;
      const id = row.id.trim();
      if (!id) continue;
      if (id === 'ultra' || id === 'ultra1') out.ultra = row;
      else out[id] = row;
    }
    return out;
  }
  if (isPlainObject(raw)) {
    const out = { ...raw };
    if (!hasOwn(out, 'ultra') && isPlainObject(out.ultra1)) out.ultra = out.ultra1;
    return out;
  }
  return data;
}

function normalizeDateOnly(value) {
  if (typeof value === 'number' && Number.isFinite(value) && value > 0) {
    return new Date(value).toISOString().slice(0, 10);
  }
  if (typeof value !== 'string') return null;
  const trimmed = value.trim();
  const match = /^(\d{4}-\d{2}-\d{2})/.exec(trimmed);
  if (match) return match[1];
  const parsed = Date.parse(trimmed);
  return Number.isFinite(parsed) ? new Date(parsed).toISOString().slice(0, 10) : null;
}

function subtractOneDay(dateOnly) {
  const ms = Date.parse(`${dateOnly}T00:00:00Z`);
  if (!Number.isFinite(ms)) return null;
  return new Date(ms - 24 * 60 * 60 * 1000).toISOString().slice(0, 10);
}

function buildGoogle({ priorityRes, agyUsageRes, marksRes, dayJst, nowMs, sessionAccountCounts }) {
  const priority = emptyPriority();
  const compute = emptyComputeGoogle();
  const priorityOk = priorityRes.status === 'ok' && isPlainObject(priorityRes.data);
  const google = priorityOk && isPlainObject(priorityRes.data.google) ? priorityRes.data.google : null;
  if (!google) {
    return { priority, compute, computePreferred: null, sessionPreferred: null };
  }

  const accountsRaw = isPlainObject(google.accounts) ? google.accounts : {};
  const endFor = (rawKey) => {
    if (!hasOwn(accountsRaw, rawKey)) return null;
    const end = accountsRaw[rawKey];
    return typeof end === 'string' && end.trim() ? end.trim() : null;
  };
  const eligible = (rawKey) => {
    const end = endFor(rawKey);
    return !end || dayJst < end;
  };
  const rawKeyFor = (id) => (id === 'ultra1' ? 'ultra' : id);
  const eligibleNorm = (id) => Boolean(id) && eligible(rawKeyFor(id));

  let choice = google.preferred ?? null;
  const dates = isPlainObject(google.dates) ? google.dates : null;
  const dayChoice = dates && hasOwn(dates, dayJst) ? dates[dayJst] : null;
  if (dayChoice && google.changedOn !== dayJst) choice = dayChoice;
  const sessionPreferred = normalizeAccountId(choice);

  const rawCompute = google.computePreferred ?? google.compute_preferred
    ?? priorityRes.data.computePreferred ?? priorityRes.data.compute_preferred ?? null;
  let computeCandidate = normalizeAccountId(rawCompute);
  if (!computeCandidate || computeCandidate === 'sub4' || !eligibleNorm(computeCandidate)) {
    computeCandidate = sessionPreferred;
  }
  const computePreferred = computeCandidate === 'ultra1' || computeCandidate === 'ultra2' ? computeCandidate : null;

  const marks = marksRes.status === 'ok' ? parseMarks(marksRes.data, nowMs) : new Map();
  const usageOk = agyUsageRes.status === 'ok' && isPlainObject(agyUsageRes.data);
  const usageAccounts = usageOk ? indexUsageAccounts(agyUsageRes.data) : {};
  const usageTimestamps = usageOk
    ? ['ultra', 'ultra2', 'sub4'].map((key) => {
      const entry = usageAccounts[key];
      return isPlainObject(entry)
        ? (entry.updatedAt ?? entry.updated_at ?? entry.checkedAt ?? entry.checked_at ?? entry.observedAt ?? entry.observed_at ?? null)
        : null;
    })
    : [];
  const usageTs = usageOk ? documentTimestamp(agyUsageRes.data, usageTimestamps) : null;
  const googleFresh = usageOk && isFreshAt(usageTs, nowMs);

  const accounts = [];
  const computeAccounts = [];
  const byId = new Map();
  const rawKeys = ['ultra', 'ultra2', 'sub4'];
  for (const rawKey of rawKeys) {
    if (!eligible(rawKey)) continue;
    const id = rawKey === 'ultra' ? 'ultra1' : rawKey;
    const entry = usageOk && hasOwn(usageAccounts, rawKey) && isPlainObject(usageAccounts[rawKey])
      ? usageAccounts[rawKey] : null;
    const usageExpiresOn = normalizeDateOnly(entry?.expiresOn ?? entry?.expires_on ?? entry?.expiresAt ?? entry?.expires_at ?? null);
    const cutoffEnd = normalizeDateOnly(endFor(rawKey));
    const endsOn = usageExpiresOn ?? (cutoffEnd ? subtractOneDay(cutoffEnd) : null);
    const accountFresh = googleFresh && entry !== null;
    const mark = marks.get(id) ?? null;
    const rawActive = sessionAccountCounts?.[id];
    const activeSessions = Number.isInteger(rawActive) && rawActive >= 0 ? rawActive : 0;

    let available = false;
    let fiveHourRemaining = null;
    let weeklyRemaining = null;
    let weeklyResetsAt = null;
    let expiresOn = null;
    let exhausted = false;
    let fiveHour = null;
    let weekly = null;

    if (accountFresh) {
      available = typeof entry.available === 'boolean'
        ? entry.available
        : (entry.disabled !== true && entry.exhausted !== true);
      const fiveHourRaw = entry.fiveHour ?? entry.five_hour ?? entry.groups?.gemini?.['5h']
        ?? entry.groups?.gemini?.fiveHour ?? entry.groups?.gemini?.five_hour ?? null;
      const fiveHourDisabled = entry.fiveHourDisabled === true || entry.five_hour_disabled === true
        || fiveHourRaw?.disabled === true || fiveHourRaw?.enabled === false;
      fiveHourRemaining = fiveHourDisabled ? null : firstFinite(
        entry.fiveHourRemaining, entry.five_hour_remaining, fiveHourRaw?.remaining,
        fiveHourRaw?.remainingPercent, fiveHourRaw?.remaining_percent, fiveHourRaw?.left, entry.fiveHourLeft,
      );
      const fiveHourResetsAt = safeTimeString(
        entry.fiveHourResetsAt ?? entry.five_hour_resets_at ?? fiveHourRaw?.resetsAt
        ?? fiveHourRaw?.resets_at ?? fiveHourRaw?.resetAt ?? null,
      );
      if (fiveHourRaw !== null || fiveHourRemaining !== null || fiveHourResetsAt !== null || fiveHourDisabled) {
        fiveHour = { remaining: fiveHourRemaining, resetsAt: fiveHourResetsAt, disabled: fiveHourDisabled };
      }

      const weeklyRaw = entry.weekly ?? entry.groups?.gemini?.weekly ?? null;
      const weeklyDisabled = entry.weeklyDisabled === true || entry.weekly_disabled === true
        || weeklyRaw?.disabled === true || weeklyRaw?.enabled === false;
      weeklyRemaining = weeklyDisabled ? null : firstFinite(
        entry.weeklyRemaining, entry.weekly_remaining, weeklyRaw?.remaining,
        weeklyRaw?.remainingPercent, weeklyRaw?.remaining_percent, weeklyRaw?.left, entry.weeklyLeft,
      );
      weeklyResetsAt = safeTimeString(
        entry.weeklyResetsAt ?? entry.weekly_resets_at ?? weeklyRaw?.resetsAt ?? weeklyRaw?.resets_at
        ?? weeklyRaw?.resetAt ?? entry.weeklyResetAt ?? null,
      );
      if (weeklyRaw !== null || weeklyRemaining !== null || weeklyResetsAt !== null || weeklyDisabled) {
        weekly = { remaining: weeklyRemaining, resetsAt: weeklyResetsAt, disabled: weeklyDisabled };
      }
      expiresOn = safeDateString(entry.expiresOn ?? entry.expires_on ?? entry.expiresAt ?? entry.expires_at ?? null);
      exhausted = !available || (weeklyRemaining !== null && weeklyRemaining <= 2)
        || (fiveHourRemaining !== null && fiveHourRemaining <= 5);
    }

    const account = {
      id,
      available: accountFresh ? available : false,
      fiveHourRemaining,
      weeklyRemaining,
      weeklyResetsAt,
      expiresOn,
      exhausted,
      activeSessions,
    };
    accounts.push(account);
    byId.set(id, { account, fresh: accountFresh, entry, mark, endsOn });

    computeAccounts.push({
      id,
      endsOn,
      available: accountFresh ? available : false,
      fresh: accountFresh,
      activeSessions,
      fiveHour,
      weekly,
    });
  }

  const usable = (id) => {
    const row = byId.get(id);
    if (!row || !row.fresh || row.mark) return false;
    return row.account.available && !row.account.exhausted;
  };
  let activeSessionAccount = null;
  if (sessionPreferred === 'ultra1') {
    activeSessionAccount = usable('ultra1') ? 'ultra1' : (usable('ultra2') ? 'ultra2' : null);
  } else if (sessionPreferred && usable(sessionPreferred)) {
    activeSessionAccount = sessionPreferred;
  }

  const reasonFor = (id) => {
    const row = byId.get(id);
    if (!row) return 'other';
    if (row.mark && row.mark.reason && row.mark.reason !== 'other') return row.mark.reason;
    if (row.fresh) {
      if (row.account.weeklyRemaining !== null && row.account.weeklyRemaining <= 2) return 'weekly';
      if (row.account.fiveHourRemaining !== null && row.account.fiveHourRemaining <= 5) return 'five_hour';
    }
    return row.mark?.reason ?? 'other';
  };
  const failoverActive = sessionPreferred === 'ultra1' && activeSessionAccount === 'ultra2';
  const reason = sessionPreferred && activeSessionAccount !== sessionPreferred
    ? reasonFor(sessionPreferred) : null;

  priority.sessionPreferred = sessionPreferred;
  priority.computePreferred = computePreferred;
  priority.activeSessionAccount = activeSessionAccount;
  priority.failoverActive = failoverActive;
  priority.accounts = accounts;

  compute.preferred = normalizeGoogleAccount(sessionPreferred);
  compute.active = normalizeGoogleAccount(activeSessionAccount);
  compute.failoverActive = failoverActive;
  compute.reason = reason;
  compute.fresh = googleFresh;
  compute.accounts = computeAccounts;

  return { priority, compute, computePreferred, sessionPreferred };
}

function normalizeBudgetResult(result, account, nowMs) {
  if (!isPlainObject(result)) return null;
  const direct = {
    active: firstNonNegInt(result.active),
    limit: firstPosInt(result.limit),
    balance: firstNonNegNumber(result.balance),
    rate: firstNonNegNumber(result.rate),
  };
  const fromBudget = {
    active: firstNonNegInt(result.live_usage?.active_assignments),
    limit: firstPosInt(result.concurrency_limit),
    balance: firstNonNegNumber(result.live_usage?.balance),
    rate: firstNonNegNumber(result.live_usage?.usage_rate),
  };
  const pick = direct.active !== null || direct.limit !== null || direct.balance !== null || direct.rate !== null
    ? direct : fromBudget;
  if (pick.active === null || pick.limit === null || pick.balance === null || pick.rate === null) return null;
  if (typeof result.account === 'string' && normalizeAccountId(result.account) !== account) return null;
  const observedAt = toMs(result.observedAt ?? result.observed_at ?? result.updatedAt ?? result.updated_at);
  return {
    active: pick.active,
    limit: pick.limit,
    balance: pick.balance,
    rate: pick.rate,
    observedAt: observedAt ?? null,
    fallbackNow: nowMs,
  };
}

function parseColabEntry(entry, updatedAtIso) {
  if (!isPlainObject(entry)) return null;
  const rawStatus = typeof entry.status === 'string' ? entry.status.trim().toLowerCase() : '';
  const status = /^[a-z][a-z0-9_]{0,23}$/.test(rawStatus) ? rawStatus : 'unavailable';
  return {
    status,
    active: firstNonNegInt(entry.live_usage?.active_assignments),
    limit: firstPosInt(entry.concurrency_limit),
    balance: firstNonNegNumber(entry.live_usage?.balance),
    rate: firstNonNegNumber(entry.live_usage?.usage_rate),
    updatedAt: updatedAtIso,
  };
}

function createLiveColabSampler({ now }) {
  const bin = join(homedir(), '.local/bin/laa-colab');
  const samples = new Map();
  const pending = new Map();
  const nextAllowed = new Map();

  async function refresh(account) {
    const { stdout } = await run(bin, ['budget', '--account', account, '--json'], {
      timeout: 12_000,
      maxBuffer: 256 * 1024,
    });
    const sample = normalizeBudgetResult(JSON.parse(stdout), account, now());
    if (sample) samples.set(account, { ...sample, observedAt: sample.observedAt ?? now() });
  }

  return async function readLive(account) {
    const time = now();
    const sample = samples.get(account);
    const age = sample ? time - sample.observedAt : Infinity;
    if (!pending.has(account) && time >= (nextAllowed.get(account) ?? -Infinity)) {
      nextAllowed.set(account, time + LIVE_COLAB_COOLDOWN_MS);
      const task = refresh(account).catch(() => {}).finally(() => {
        if (pending.get(account) === task) pending.delete(account);
      });
      pending.set(account, task);
    }
    const task = pending.get(account);
    if (task && (!sample || age >= LIVE_COLAB_TTL_MS)) {
      let timer;
      await Promise.race([task, new Promise((resolve) => { timer = setTimeout(resolve, LIVE_COLAB_WAIT_MS); })]);
      clearTimeout(timer);
    }
    const latest = samples.get(account);
    const latestAge = latest ? now() - latest.observedAt : Infinity;
    return latestAge >= 0 && latestAge < LIVE_COLAB_TTL_MS ? latest : null;
  };
}

async function buildColab({ colabRes, retainedUltra2, liveRead, llmRuntime, nowMs }) {
  const accounts = { ultra1: null, ultra2: null };
  if (colabRes.status === 'ok' && isPlainObject(colabRes.data)
    && colabRes.data.schema === COLAB_ACCOUNTS_SCHEMA
    && isPlainObject(colabRes.data.accounts)) {
    const updatedMs = toMs(colabRes.data.updated_at_utc ?? colabRes.data.updatedAt);
    if (updatedMs !== null) {
      const iso = new Date(updatedMs).toISOString();
      accounts.ultra1 = parseColabEntry(colabRes.data.accounts.ultra1 ?? colabRes.data.accounts.ultra, iso);
      accounts.ultra2 = parseColabEntry(colabRes.data.accounts.ultra2, iso);
    }
  }

  const overlay = (account, sample) => {
    if (!sample) return;
    const current = accounts[account];
    const currentMs = toMs(current?.updatedAt);
    if (sample.observedAt !== null) {
      if (currentMs !== null && sample.observedAt <= currentMs) return;
      accounts[account] = {
        status: current?.status ?? 'ready',
        active: sample.active,
        limit: sample.limit,
        balance: sample.balance,
        rate: sample.rate,
        updatedAt: new Date(sample.observedAt).toISOString(),
      };
    } else {
      accounts[account] = {
        status: current?.status ?? 'ready',
        active: sample.active,
        limit: sample.limit,
        balance: sample.balance,
        rate: sample.rate,
        updatedAt: current?.updatedAt ?? new Date(sample.fallbackNow ?? nowMs).toISOString(),
      };
    }
  };

  let retainedUltra2Fresh = false;
  if (isPlainObject(retainedUltra2)) {
    const observedMs = toMs(retainedUltra2.observedAt);
    if (observedMs !== null) {
      const retainedSample = normalizeBudgetResult({ ...retainedUltra2, observedAt: observedMs }, 'ultra2', nowMs);
      if (retainedSample) {
        retainedUltra2Fresh = nowMs - observedMs <= COLAB_STALE_MS;
        overlay('ultra2', retainedSample);
      }
    }
  }

  if (typeof liveRead === 'function') {
    const liveAccounts = retainedUltra2Fresh ? ['ultra1'] : ['ultra1', 'ultra2'];
    const samples = await Promise.all(liveAccounts.map((account) =>
      Promise.resolve().then(() => liveRead(account)).catch(() => null)));
    for (let index = 0; index < liveAccounts.length; index += 1) {
      overlay(liveAccounts[index], normalizeBudgetResult(samples[index], liveAccounts[index], nowMs));
    }
  }

  const present = [accounts.ultra1, accounts.ultra2].filter(Boolean);
  let totalActive = null;
  let totalLimit = null;
  if (present.length) {
    let activeSum = 0;
    let activeSeen = false;
    let limitSum = 0;
    let limitSeen = false;
    for (const account of present) {
      if (Number.isInteger(account.active)) { activeSum += account.active; activeSeen = true; }
      if (Number.isInteger(account.limit)) { limitSum += account.limit; limitSeen = true; }
    }
    totalActive = activeSeen ? activeSum : null;
    totalLimit = limitSeen ? limitSum : null;
  }

  let latestMs = null;
  for (const account of present) {
    const ms = toMs(account.updatedAt);
    if (ms !== null && (latestMs === null || ms > latestMs)) latestMs = ms;
  }

  let state;
  if (!present.length || latestMs === null) {
    state = 'unavailable';
    totalActive = null;
    totalLimit = null;
  } else if (nowMs - latestMs > COLAB_STALE_MS) {
    state = 'stale';
  } else {
    state = (totalActive ?? 0) > 0 ? 'active' : 'idle';
  }

  const source = isPlainObject(llmRuntime) ? llmRuntime : null;
  const runtime = {
    state: typeof source?.state === 'string' && source.state ? source.state : 'unavailable',
    account: typeof source?.account === 'string' && source.account ? source.account : null,
    gpu: typeof source?.gpu === 'string' && source.gpu ? source.gpu : null,
  };

  const computeAccounts = ['ultra1', 'ultra2'].map((id) => {
    const account = accounts[id];
    const ms = toMs(account?.updatedAt);
    const fresh = Boolean(account) && ms !== null && nowMs - ms <= COLAB_STALE_MS;
    if (!fresh) {
      return {
        id,
        active: null,
        limit: null,
        balance: null,
        rate: null,
        fresh: false,
        updatedAt: account?.updatedAt ?? null,
        lastBalance: typeof account?.balance === 'number' ? account.balance : null,
      };
    }
    return {
      id,
      active: Number.isInteger(account.active) ? account.active : null,
      limit: Number.isInteger(account.limit) ? account.limit : null,
      balance: typeof account.balance === 'number' ? account.balance : null,
      rate: typeof account.rate === 'number' ? account.rate : null,
      fresh: true,
    };
  });
  const llmState = ['active', 'idle', 'stale', 'unavailable'].includes(runtime.state)
    ? runtime.state : 'unavailable';
  const llmAccount = normalizeWebAccount(runtime.account);
  const compute = {
    preferred: null,
    fresh: state === 'active' || state === 'idle',
    accounts: computeAccounts,
    llm: {
      state: llmState,
      gpu: runtime.gpu,
      account: llmAccount,
    },
  };

  return { state, totalActive, totalLimit, accounts, llmRuntime: runtime, compute };
}

function sanitizeReceipt(line) {
  let parsed;
  try { parsed = JSON.parse(line); } catch { return null; }
  if (!isPlainObject(parsed)) return null;
  if (typeof parsed.command === 'string' && parsed.command.trim().toLowerCase() !== 'submit') return null;
  const accountId = normalizeWebAccount(parsed.accountId ?? parsed.account ?? parsed.account_id ?? null);
  if (!accountId) return null;
  const model = normalizeWebModel(parsed.model ?? null);
  if (!model) return null;
  const tsMs = toMs(parsed.submittedAt ?? parsed.submitted_at ?? parsed.timestamp ?? parsed.at
    ?? parsed.ts ?? parsed.createdAt ?? parsed.created_at ?? null);
  if (tsMs === null) return null;
  return { accountId, model, timestamp: new Date(tsMs).toISOString(), _ms: tsMs };
}

function buildWeb({ usageRes, running, submitted, pending, receiptsInfo, nowMs }) {
  const usageOk = usageRes.status === 'ok' && isPlainObject(usageRes.data)
    && usageRes.data.schema === GEMINI_USAGE_SCHEMA;
  const usageAccounts = usageOk && isPlainObject(usageRes.data.accounts) ? usageRes.data.accounts : {};
  const queueOk = running.exists || submitted.exists || pending.exists;

  const usageTimestamps = usageOk
    ? ['ultra1', 'ultra2'].map((id) => {
      const snap = usageAccounts[id];
      return isPlainObject(snap)
        ? (snap.checkedAt ?? snap.checked_at ?? snap.updatedAt ?? snap.updated_at ?? snap.fetchedAt ?? snap.fetched_at ?? null)
        : null;
    })
    : [];
  const usageTs = usageOk ? documentTimestamp(usageRes.data, usageTimestamps) : null;
  const usageFresh = usageOk && isFreshAt(usageTs, nowMs, WEB_USAGE_STALE_MS);
  const receiptsExist = receiptsInfo.exists;

  const receipts = receiptsInfo.lines.map(sanitizeReceipt).filter(Boolean);
  const cutoff = nowMs - DAY_MS;
  const inWindow = (ms) => ms >= cutoff && ms <= nowMs;
  const receipts24hByAccount = { ultra1: 0, ultra2: 0 };
  const latestReceiptByAccount = { ultra1: null, ultra2: null };
  for (const receipt of receipts) {
    if (inWindow(receipt._ms)) receipts24hByAccount[receipt.accountId] += 1;
    const prev = latestReceiptByAccount[receipt.accountId];
    if (!prev || receipt._ms >= prev._ms) latestReceiptByAccount[receipt.accountId] = receipt;
  }
  let latestReceipt = null;
  for (const receipt of receipts) {
    if (!latestReceipt || receipt._ms >= latestReceipt._ms) latestReceipt = receipt;
  }

  const jobsOf = (bucket) => (Array.isArray(bucket?.jobs) ? bucket.jobs : []);
  const allJobs = [
    ...jobsOf(running).map((job) => ({ ...job, bucket: 'running' })),
    ...jobsOf(submitted).map((job) => ({ ...job, bucket: 'submitted' })),
    ...jobsOf(pending).map((job) => ({ ...job, bucket: 'pending' })),
  ];
  const runningByAccount = { ultra1: 0, ultra2: 0 };
  const queuedByAccount = { ultra1: 0, ultra2: 0 };
  for (const job of allJobs) {
    if (!job.accountId) continue;
    if (job.bucket === 'pending') queuedByAccount[job.accountId] += 1;
    else runningByAccount[job.accountId] += 1;
  }
  const latestJobAccount = (() => {
    for (const buckets of [['running', 'submitted'], ['pending']]) {
      const candidates = allJobs.filter((job) => buckets.includes(job.bucket) && job.accountId);
      if (!candidates.length) continue;
      let best = null;
      for (const job of candidates) {
        if (!best || (job.ms ?? 0) >= (best.ms ?? 0)) best = job;
      }
      return best.accountId;
    }
    return null;
  })();

  const accounts = { ultra1: null, ultra2: null };
  const computeAccounts = [];
  let submits24h = 0;
  let receipts24h = 0;
  let latestSubmitMs = null;
  let latestUsageAccount = null;
  let latestUsageMs = null;

  for (const id of ['ultra1', 'ultra2']) {
    const snap = isPlainObject(usageAccounts[id]) ? usageAccounts[id] : null;
    const accountReceipts24h = receipts24hByAccount[id] ?? 0;
    const fiveHour = snap?.fiveHour ?? snap?.five_hour ?? null;
    const weekly = snap?.weekly ?? null;
    const fiveHourUsedPct = firstFinite(
      fiveHour?.usedPercent, fiveHour?.used_percent, snap?.fiveHourUsedPct, snap?.five_hour_used_pct,
    );
    const weeklyUsedPct = firstFinite(
      weekly?.usedPercent, weekly?.used_percent, snap?.weeklyUsedPct, snap?.weekly_used_pct,
    );
    const fiveHourResetMs = toMs(fiveHour?.resetsAt ?? fiveHour?.resets_at ?? snap?.fiveHourResetsAt ?? snap?.five_hour_resets_at ?? null);
    const weeklyResetMs = toMs(weekly?.resetsAt ?? weekly?.resets_at ?? snap?.weeklyResetsAt ?? snap?.weekly_resets_at ?? null);
    const limited = usageFresh && (
      (fiveHourUsedPct !== null && fiveHourUsedPct >= 100 && fiveHourResetMs !== null && fiveHourResetMs > nowMs)
      || (weeklyUsedPct !== null && weeklyUsedPct >= 100 && weeklyResetMs !== null && weeklyResetMs > nowMs)
    );

    let usageSubmits = firstNonNegInt(snap?.submits24h, snap?.submits_24h, snap?.submits?.last24h);
    if (usageSubmits === null && Array.isArray(snap?.submits)) {
      usageSubmits = snap.submits.filter((stamp) => {
        const ms = toMs(stamp);
        return ms !== null && inWindow(ms);
      }).length;
    }
    const usageLastSubmitAt = safeTimeString(snap?.lastSubmitAt ?? snap?.last_submit_at ?? null);
    const usageLastFetchAt = safeTimeString(snap?.lastFetchAt ?? snap?.last_fetch_at ?? snap?.lastFetchedAt ?? null);
    const usageCheckedAt = safeTimeString(snap?.checkedAt ?? snap?.checked_at ?? null);
    const usageLastModel = normalizeWebModel(snap?.lastModel ?? snap?.last_model ?? null);

    const accountSubmits = receiptsExist
      ? accountReceipts24h
      : (usageFresh ? (usageSubmits ?? 0) : 0);
    const receiptLatest = latestReceiptByAccount[id];
    const lastSubmitAt = receiptsExist
      ? (receiptLatest ? receiptLatest.timestamp : null)
      : (usageFresh ? usageLastSubmitAt : null);
    const lastModel = receiptsExist
      ? (receiptLatest?.model ?? (usageFresh ? usageLastModel : null))
      : (usageFresh ? usageLastModel : null);
    const submitMs = toMs(lastSubmitAt);
    if (submitMs !== null && (latestSubmitMs === null || submitMs > latestSubmitMs)) latestSubmitMs = submitMs;
    const usageTimeMs = toMs(usageLastSubmitAt ?? usageLastFetchAt ?? usageCheckedAt);
    if (usageTimeMs !== null && (latestUsageMs === null || usageTimeMs > latestUsageMs)) {
      latestUsageMs = usageTimeMs;
      latestUsageAccount = id;
    }

    const accountFresh = usageFresh || receiptsExist;
    submits24h += accountSubmits;
    receipts24h += accountReceipts24h;
    computeAccounts.push({
      id,
      running: runningByAccount[id],
      queued: queuedByAccount[id],
      submits24h: accountSubmits,
      lastSubmitAt,
      lastModel,
      limited,
      fresh: accountFresh,
    });

    if (!snap && accountReceipts24h === 0 && runningByAccount[id] === 0 && queuedByAccount[id] === 0) continue;
    accounts[id] = {
      fiveHourUsedPct,
      weeklyUsedPct,
      submits24h: accountSubmits,
      receipts24h: accountReceipts24h,
      lastSubmitAt: usageFresh || !receiptsExist ? usageLastSubmitAt : lastSubmitAt,
      lastFetchAt: usageFresh ? usageLastFetchAt : null,
      checkedAt: usageFresh ? usageCheckedAt : null,
    };
  }

  const runningCount = running.count;
  const submittedCount = submitted.count;
  const pendingCount = pending.count;

  let state;
  if (!usageOk && !queueOk && !receiptsExist) state = 'unavailable';
  else if (runningCount + submittedCount > 0) state = 'active';
  else if (pendingCount > 0) state = 'queued';
  else if (submits24h > 0) state = 'recent';
  else state = 'idle';

  let lastUsedMs = latestReceipt?._ms ?? null;
  if (latestSubmitMs !== null && (lastUsedMs === null || latestSubmitMs > lastUsedMs)) lastUsedMs = latestSubmitMs;

  const activeAccount = latestJobAccount ?? latestReceipt?.accountId ?? latestUsageAccount ?? null;

  const compute = {
    activeAccount: normalizeWebAccount(activeAccount),
    fresh: usageFresh || receiptsExist || queueOk,
    accounts: computeAccounts,
  };

  return {
    webGemini: {
      state,
      accounts,
      runningCount,
      submittedCount,
      pendingCount,
      submits24h,
      receipts24h,
      lastAccount: latestReceipt?.accountId ?? null,
      lastModel: latestReceipt?.model ?? null,
      lastUsedAt: lastUsedMs === null ? null : new Date(lastUsedMs).toISOString(),
    },
    compute,
  };
}

export function createGooglePoolsReader({
  supervisorFile = null,
  stateRoot = null,
  agyStateDir = null,
  usageStateDir = null,
  colabStateDir = null,
  colabLlmStateDir = null,
  geminiTaskStateDir = null,
  readLiveColabAccount = null,
  now = () => Date.now(),
} = {}) {
  const dirs = resolveGooglePoolsDirs({
    supervisorFile, stateRoot, agyStateDir, usageStateDir,
    colabStateDir, colabLlmStateDir, geminiTaskStateDir,
  });
  const liveRead = typeof readLiveColabAccount === 'function'
    ? readLiveColabAccount
    : (!process.env.NODE_TEST_CONTEXT && supervisorFile
      ? createLiveColabSampler({ now })
      : null);
  let fallbackColab = null;

  async function readFallbackLlmRuntime() {
    if (!dirs.colabStateDir && !dirs.colabLlmStateDir) return null;
    try {
      if (!fallbackColab) {
        fallbackColab = createColabStatusReader({
          colabStateDir: dirs.colabStateDir,
          colabLlmStateDir: dirs.colabLlmStateDir,
          now,
        });
      }
      const snapshot = await fallbackColab();
      return snapshot?.llmRuntime ?? null;
    } catch {
      return null;
    }
  }

  return async function read({ sessionAccountCounts = null, colabSnapshot = null, retainedUltra2 = null } = {}) {
    try {
      const nowMs = now();
      const dayJst = todayJst(nowMs);
      const providedLlm = isPlainObject(colabSnapshot?.llmRuntime) ? colabSnapshot.llmRuntime : null;
      const [
        priorityRes, agyUsageRes, marksRes, colabRes, geminiUsageRes,
        running, submitted, pending, receiptsInfo, fallbackLlm,
      ] = await Promise.all([
        readBoundedJson(dirs.usageStateDir, 'account-priority.json'),
        readBoundedJson(dirs.agyStateDir, 'usage.json'),
        readBoundedJson(dirs.agyStateDir, 'marks.json'),
        readBoundedJson(dirs.colabStateDir, 'accounts.json'),
        readBoundedJson(dirs.geminiTaskStateDir, 'usage.json'),
        readQueueBucket(dirs.geminiTaskStateDir ? join(dirs.geminiTaskStateDir, 'queue', 'running') : null),
        readQueueBucket(dirs.geminiTaskStateDir ? join(dirs.geminiTaskStateDir, 'queue', 'submitted') : null),
        readQueueBucket(dirs.geminiTaskStateDir ? join(dirs.geminiTaskStateDir, 'queue', 'pending') : null),
        readTailLinesInfo(dirs.geminiTaskStateDir, 'receipts.jsonl', { maxBytes: 256 * 1024, maxLines: 200 }),
        providedLlm ? Promise.resolve(providedLlm) : readFallbackLlmRuntime(),
      ]);

      const google = buildGoogle({
        priorityRes,
        agyUsageRes,
        marksRes,
        dayJst,
        nowMs,
        sessionAccountCounts,
      });
      const colab = await buildColab({
        colabRes,
        retainedUltra2,
        liveRead,
        llmRuntime: providedLlm ?? fallbackLlm,
        nowMs,
      });
      const web = buildWeb({
        usageRes: geminiUsageRes,
        running,
        submitted,
        pending,
        receiptsInfo,
        nowMs,
      });

      const computeColab = { ...colab.compute, preferred: google.computePreferred ?? null };
      const compute = {
        schema: GOOGLE_COMPUTE_SCHEMA,
        google: google.compute,
        colab: computeColab,
        web: web.compute,
      };

      return {
        schema: GOOGLE_POOLS_SCHEMA,
        priority: google.priority,
        colab: { ...colab, preferred: google.computePreferred ?? 'ultra1' },
        webGemini: web.webGemini,
        compute,
      };
    } catch {
      return {
        schema: GOOGLE_POOLS_SCHEMA,
        priority: emptyPriority(),
        colab: unavailableColab(),
        webGemini: unavailableWebGemini(),
        compute: {
          schema: GOOGLE_COMPUTE_SCHEMA,
          google: emptyComputeGoogle(),
          colab: emptyComputeColab(),
          web: emptyComputeWeb(),
        },
      };
    }
  };
}
