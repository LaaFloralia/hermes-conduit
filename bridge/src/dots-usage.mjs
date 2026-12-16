// Canonical per-requirement and per-session GPT Dots usage tracking.
//
// New waves request six simultaneous GPT-6.3 Astra [ultra] workers.
// `tier` identifies the local plan, not a service tier or evidence of execution. Track four mutually
// exclusive states: `unused`, `running`, `used`, `excluded_confidential`.

import { badRequest } from './errors.mjs';

export const DOTS_STATUSES = new Set(['unused', 'running', 'used', 'excluded_confidential']);
export const DEFAULT_DOTS_TIER = 'astra-6.3-ultra';
const LEGACY_DOTS_TIER = 'astra-6.3-persistent';
export const ALLOWED_DOTS_TIERS = new Set([DEFAULT_DOTS_TIER]);
export const DEFAULT_DOTS_SUBAGENTS = 6;
export const MAX_DOTS_SUBAGENTS = 6;
export const WAVE_ID_PATTERN = /^[A-Za-z0-9._:-]{3,120}$/;

const ALLOWED_KEYS = new Set([
  'status',
  'waveId',
  'tier',
  'subagents',
  'startedAt',
  'completedAt',
  'updatedAt',
  'handoffPath',
  'verifiedUrls',
  'totalUrls',
  'sequence',
  'reason',
]);

const isIsoTime = (value) => typeof value === 'string' && Number.isFinite(Date.parse(value));

function cleanSingleLine(raw, field, maxChars) {
  if (raw === null || raw === undefined) return null;
  if (typeof raw !== 'string' || raw.includes('\0') || /[\r\n\u2028\u2029]/u.test(raw)) {
    throw badRequest('payload_invalid', `${field} must be a single-line string`);
  }
  const trimmed = raw.trim();
  if (!trimmed) return null;
  if ([...trimmed].length > maxChars) {
    throw badRequest('payload_invalid', `${field} must be at most ${maxChars} characters`);
  }
  return trimmed;
}

function parseNonNegInt(raw, field) {
  if (raw === null || raw === undefined) return null;
  if (!Number.isInteger(raw) || raw < 0 || raw > 1_000_000_000) {
    throw badRequest('payload_invalid', `${field} must be a non-negative integer`);
  }
  return raw;
}

export function dotsStatusOf(record) {
  const status = record?.dotsUsage?.status;
  return DOTS_STATUSES.has(status) ? status : 'unused';
}

export function normalizeDotsUsage(record) {
  const raw = record?.dotsUsage;
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
    return null;
  }
  const status = DOTS_STATUSES.has(raw.status) ? raw.status : 'unused';
  return {
    status,
    waveId: typeof raw.waveId === 'string' && raw.waveId ? raw.waveId : null,
    tier: typeof raw.tier === 'string' && raw.tier ? raw.tier : (raw.waveId ? null : DEFAULT_DOTS_TIER),
    subagents: Number.isInteger(raw.subagents) ? raw.subagents : DEFAULT_DOTS_SUBAGENTS,
    startedAt: typeof raw.startedAt === 'string' ? raw.startedAt : null,
    completedAt: typeof raw.completedAt === 'string' ? raw.completedAt : null,
    updatedAt: typeof raw.updatedAt === 'string' ? raw.updatedAt : null,
    handoffPath: typeof raw.handoffPath === 'string' ? raw.handoffPath : null,
    verifiedUrls: Number.isInteger(raw.verifiedUrls) ? raw.verifiedUrls : null,
    totalUrls: Number.isInteger(raw.totalUrls) ? raw.totalUrls : null,
    sequence: Number.isInteger(raw.sequence) ? raw.sequence : null,
    reason: typeof raw.reason === 'string' ? raw.reason : null,
  };
}

export function parseDotsUsage(raw, iso, existing = null) {
  if (raw === null) return null;
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
    throw badRequest('payload_invalid', 'dotsUsage must be an object or null');
  }
  for (const key of Object.keys(raw)) {
    if (!ALLOWED_KEYS.has(key)) {
      throw badRequest('payload_invalid', `dotsUsage has unsupported field: ${key}`);
    }
  }
  const status = raw.status;
  if (typeof status !== 'string' || !DOTS_STATUSES.has(status)) {
    throw badRequest('payload_invalid', 'dotsUsage.status must be unused, running, used or excluded_confidential');
  }

  let waveId = raw.waveId === undefined ? (status === 'unused' ? null : (existing?.waveId ?? null)) : raw.waveId;
  if (waveId !== null) {
    if (typeof waveId !== 'string' || !WAVE_ID_PATTERN.test(waveId)) {
      throw badRequest('payload_invalid', 'dotsUsage.waveId must be 3-120 characters of [A-Za-z0-9._:-]');
    }
  }
  if (status === 'running' && !waveId) {
    throw badRequest('payload_invalid', 'dotsUsage.waveId is required when status is running');
  }

  // A wave can outlive a policy change. Close or annotate an existing legacy
  // wave under its original label, but never admit a new legacy launch.
  const sameWave = Boolean(waveId && existing?.waveId === waveId);
  const legacyClose = sameWave && existing.tier === LEGACY_DOTS_TIER
    && ['running', 'used'].includes(existing.status) && status === 'used';
  const tier = raw.tier ?? (sameWave ? existing.tier : DEFAULT_DOTS_TIER);
  if ((sameWave && tier !== existing.tier) || (!legacyClose && !ALLOWED_DOTS_TIERS.has(tier))) {
    throw badRequest('payload_invalid', `dotsUsage.tier must be ${DEFAULT_DOTS_TIER} for a new wave (no tier downgrade or relabeling)`);
  }
  // A new identifier cannot inherit the previous wave's timing or evidence.
  if (!sameWave) existing = null;

  const subagents = raw.subagents === undefined || raw.subagents === null ? DEFAULT_DOTS_SUBAGENTS : raw.subagents;
  if (!Number.isInteger(subagents) || subagents < 1 || subagents > MAX_DOTS_SUBAGENTS) {
    throw badRequest('payload_invalid', `dotsUsage.subagents must be an integer between 1 and ${MAX_DOTS_SUBAGENTS}`);
  }
  if ((status === 'running' || status === 'used') && subagents !== DEFAULT_DOTS_SUBAGENTS) {
    throw badRequest('payload_invalid', `dotsUsage.subagents must be fixed at ${DEFAULT_DOTS_SUBAGENTS} for ${DEFAULT_DOTS_TIER}`);
  }

  let startedAt = raw.startedAt === undefined
    ? (status === 'unused' ? null : (existing?.startedAt ?? null))
    : raw.startedAt;
  if (startedAt !== null && !isIsoTime(startedAt)) {
    throw badRequest('payload_invalid', 'dotsUsage.startedAt must be null or an ISO timestamp');
  }
  if (status === 'running' && startedAt === null) startedAt = iso;

  let completedAt = raw.completedAt === undefined
    ? (status === 'used' ? (existing?.completedAt ?? iso) : null)
    : raw.completedAt;
  if (completedAt !== null && !isIsoTime(completedAt)) {
    throw badRequest('payload_invalid', 'dotsUsage.completedAt must be null or an ISO timestamp');
  }
  if (status === 'running') completedAt = null;

  let updatedAt = raw.updatedAt === undefined ? iso : raw.updatedAt;
  if (updatedAt !== null && !isIsoTime(updatedAt)) {
    throw badRequest('payload_invalid', 'dotsUsage.updatedAt must be null or an ISO timestamp');
  }
  if (updatedAt === null) updatedAt = iso;

  const handoffPath = raw.handoffPath === undefined
    ? (status === 'unused' ? null : (existing?.handoffPath ?? null))
    : cleanSingleLine(raw.handoffPath, 'dotsUsage.handoffPath', 500);
  const reason = raw.reason === undefined
    ? (status === 'unused' ? null : (existing?.reason ?? null))
    : cleanSingleLine(raw.reason, 'dotsUsage.reason', 400);
  const verifiedUrls = raw.verifiedUrls === undefined
    ? (status === 'unused' ? null : (existing?.verifiedUrls ?? null))
    : parseNonNegInt(raw.verifiedUrls, 'dotsUsage.verifiedUrls');
  const totalUrls = raw.totalUrls === undefined
    ? (status === 'unused' ? null : (existing?.totalUrls ?? null))
    : parseNonNegInt(raw.totalUrls, 'dotsUsage.totalUrls');
  const sequence = raw.sequence === undefined
    ? (status === 'unused' ? null : (existing?.sequence ?? null))
    : parseNonNegInt(raw.sequence, 'dotsUsage.sequence');

  return {
    status,
    waveId,
    tier,
    subagents,
    startedAt,
    completedAt,
    updatedAt,
    handoffPath,
    verifiedUrls,
    totalUrls,
    sequence,
    reason,
  };
}

export function summarizeDotsStatuses(items) {
  const counts = {
    unused: 0,
    running: 0,
    used: 0,
    excluded_confidential: 0,
  };
  for (const item of items ?? []) {
    const status = typeof item === 'string'
      ? (DOTS_STATUSES.has(item) ? item : 'unused')
      : dotsStatusOf(item);
    counts[status] = (counts[status] ?? 0) + 1;
  }
  return counts;
}

export function buildDotsUsageReport({
  projects = [],
  sessions = [],
  projectId = null,
  includeArchived = false,
  now = () => Date.now(),
} = {}) {
  const reqItems = [];
  for (const project of projects ?? []) {
    if (!project || (project.archivedAt && !includeArchived)) continue;
    if (projectId && project.id !== projectId) continue;
    const rows = Array.isArray(project.requirements) ? project.requirements : [];
    for (const item of rows) {
      if (!item || typeof item !== 'object' || item.withdrawnAt) continue;
      if (!includeArchived && item.status === 'completed') continue;
      const dotsUsage = normalizeDotsUsage(item);
      reqItems.push({
        projectId: project.id,
        projectName: project.name ?? null,
        id: item.id,
        title: item.title ?? '',
        status: item.status ?? 'not_started',
        requiresOwnerApproval: item.requiresOwnerApproval === true,
        ownerApprovalState: item.ownerApprovalState ?? null,
        sessionIds: Array.isArray(item.sessionIds) ? item.sessionIds : [],
        dotsStatus: dotsStatusOf(item),
        dotsUsage,
        updatedAt: item.updatedAt ?? null,
      });
    }
  }

  const projectNames = new Map((projects ?? []).filter(Boolean).map((p) => [p.id, p.name ?? null]));
  const sessionItems = [];
  for (const row of sessions ?? []) {
    if (!row || typeof row !== 'object' || row.daemonDeletedAt || row.routine) continue;
    const archived = Boolean(row.archivedAt || row.daemonArchivedAt);
    if (archived && !includeArchived) continue;
    if (projectId && row.projectId !== projectId) continue;
    const dotsUsage = normalizeDotsUsage(row);
    sessionItems.push({
      id: row.id,
      delegateSessionId: row.delegate?.sessionId ?? null,
      name: row.name ?? null,
      projectId: row.projectId ?? null,
      projectName: projectNames.get(row.projectId) ?? null,
      phase: row.phase ?? null,
      archivedAt: row.archivedAt ?? row.daemonArchivedAt ?? null,
      dotsStatus: dotsStatusOf(row),
      dotsUsage,
      updatedAt: row.sourceUpdatedAt ?? row.updatedAt ?? null,
    });
  }
  sessionItems.sort((a, b) => String(b.updatedAt ?? '').localeCompare(String(a.updatedAt ?? '')) || a.id.localeCompare(b.id));

  return {
    schema: 'laa.dots-usage.v1',
    generatedAt: new Date(now()).toISOString(),
    tier: DEFAULT_DOTS_TIER,
    reasoningEffort: 'ultra',
    subagents: DEFAULT_DOTS_SUBAGENTS,
    requirements: {
      total: reqItems.length,
      byDotsStatus: summarizeDotsStatuses(reqItems.map((r) => r.dotsStatus)),
      items: reqItems,
    },
    sessions: {
      total: sessionItems.length,
      byDotsStatus: summarizeDotsStatuses(sessionItems.map((s) => s.dotsStatus)),
      items: sessionItems,
    },
  };
}
