// All Staff deferred follow-up queue: durable store, owner-approval lock cross-check,
// and pure-function trigger evaluator (`evaluateFollowupTriggers`).
//
// Designed so Monet, Hortensia (All Staff UI), and proactive completion watchers
// (`monet_supervisor.py` / Bridge session transition hooks) share one canonical
// state machine and NEVER auto-start a requirement locked for owner approval.

import { createHash, randomBytes } from 'node:crypto';
import { appendFileSync, mkdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { BridgeError, badRequest, conflict, notFound } from './errors.mjs';
import { createStateFile } from './store/sqlite-store.mjs';
import { REQUIREMENT_ID, isOwnerApprovalBlocked, projectRequirements } from './routes/project-requirements.mjs';
import { SESSION_ID_PATTERN } from './sessions/store.mjs';
import {
  MESSAGE_UID,
  createHermesReplyResolver,
  detectOwnerCorrection,
  extractOwnerSpans,
  isQuestion,
  ownerMessageSha256,
  splitOwnerItems,
} from './all-staff-intake.mjs';
import { evaluateSurfaceTruth, formatSurfaceTruthError } from './flow/surface-truth.mjs';
import {
  FOLLOWUP_ATTENTION_LEVELS,
  FOLLOWUP_COMPLETION_DELIVERIES,
  attentionRank,
  computeReplyFloorMs,
  deriveAttentionLevel,
  deriveReportState,
  detectReportDebt,
  hasValidOwnerReply,
  isQuietCompletion,
  itemKind,
} from './all-staff-report-debt.mjs';

export {
  FOLLOWUP_ATTENTION_LEVELS,
  FOLLOWUP_COMPLETION_DELIVERIES,
  attentionRank,
  deriveAttentionLevel,
  isQuietCompletion,
};

export const FOLLOWUP_SCHEMA = 1;
export const FOLLOWUP_ID = /^fup_[0-9a-f]{12}$/;
export const PROJECT_ID = /^prj_[0-9a-f]{12}$/;
const UUID_PATTERN = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i;
const ASSIGN_TO_PATTERN = /^laa-[a-z0-9_-]{1,32}$/;

export const FOLLOWUP_STATUSES = Object.freeze([
  'waiting',
  'ready',
  'in_progress',
  'triggered',
  'completed_pending_owner',
  'completed',
  'cancelled',
]);
export const ACTIVE_FOLLOWUP_STATUSES = Object.freeze([
  'waiting',
  'ready',
  'in_progress',
  'triggered',
  'completed_pending_owner',
]);
export const CREATE_FOLLOWUP_STATUSES = Object.freeze([
  'waiting',
  'ready',
  'in_progress',
  'completed_pending_owner',
]);
export const HISTORY_FOLLOWUP_STATUSES = Object.freeze(['completed', 'cancelled']);
export const FOLLOWUP_SOURCES = Object.freeze(['owner', 'monet']);
export const FOLLOWUP_KINDS = Object.freeze(['request', 'question', 'promise']);

export function computeFollowupCounts(items, { debt = null } = {}) {
  const list = Array.isArray(items) ? items : [];
  const awaitingAnswer = list.filter((item) => deriveReportState(item) === 'awaiting_answer').length;
  const reportDebt = debt && typeof debt.dueCount === 'number'
    ? debt.dueCount
    : list.filter((item) => {
      const rs = deriveReportState(item);
      return rs === 'awaiting_answer' || rs === 'report_due';
    }).length;
  const pendingItems = list.filter((item) => item.status === 'completed_pending_owner');
  const quietPending = pendingItems.filter((item) => isQuietCompletion(item) && deriveAttentionLevel(item) === 'none').length;
  const attentionPending = pendingItems.length - quietPending;
  return {
    total: list.length,
    active: list.filter((item) => ACTIVE_FOLLOWUP_STATUSES.includes(item.status)).length,
    waiting: list.filter((item) => item.status === 'waiting').length,
    ready: list.filter((item) => item.status === 'ready').length,
    inProgress: list.filter((item) => item.status === 'in_progress' || item.status === 'triggered').length,
    pendingOwner: pendingItems.length,
    attentionPending,
    quietPending,
    completed: list.filter((item) => item.status === 'completed').length,
    history: list.filter((item) => HISTORY_FOLLOWUP_STATUSES.includes(item.status)).length,
    awaitingAnswer,
    reportDebt,
  };
}
export const FOLLOWUP_TRIGGER_TYPES = Object.freeze([
  'session_completed',
  'project_requirements_completed',
  'all_pending_except',
  'time',
  'manual',
]);

const TRIGGER_TYPE_ALIASES = Object.freeze({
  requirements_completed: 'project_requirements_completed',
  scheduled_time: 'time',
  manual_after_note: 'manual',
});

// Hot-store soft ceiling: once exceeded, oldest completed/cancelled history items are
// losslessly appended to `all-staff-followups-archive.jsonl` before removal from `doc.items`.
// Active items (waiting/ready/in_progress/triggered/completed_pending_owner) have their own
// higher ceiling so accumulated history never blocks new owner intakes.
export const MAX_ITEMS = 500;
export const MAX_ACTIVE_ITEMS = 1000;
const MAX_TITLE_CHARS = 140;
const MAX_SUMMARY_CHARS = 280;
const MAX_INSTRUCTION_BYTES = 4096;
const MAX_COMPLETION_SUMMARY_BYTES = 2048;
const MAX_CONDITION_CHARS = 240;
const MAX_TRIGGER_IDS = 32;
const MAX_ARTIFACTS = 16;
const MAX_ARTIFACT_CHARS = 180;
const MAX_MODEL_CHARS = 80;
const MAX_EFFORT_CHARS = 32;
const MAX_REQUEST_ID_CHARS = 200;
const MAX_LINKED_SESSION_IDS = 12;
const MAX_OWNER_ITEMS_PER_FOLLOWUP = 16;
const MAX_OWNER_ITEM_BYTES = 4096;
const MAX_EVIDENCE_BYTES = 1024;
const MIN_EVIDENCE_CHARS = 8;
const MAX_INTAKE_RECORDS = 2000;
const MAX_PROMISE_RECORDS = 2000;
const MAX_CONFIRMATION_RECORDS = 2000;
const MAX_ADOPTION_RECORDS = 2000;
const MAX_INTAKE_TEXT_BYTES = 8192;
const INTAKE_ACTIONS = Object.freeze(['new', 'link', 'none', 'answer', 'ask']);
const DEBT_STALE_WRITE_MS = 10 * 60 * 1000;

export const RECONCILIATION_SCHEMA = 'laa.intake-reconciliation.v1';
export const RECONCILIATION_STAGES = Object.freeze([
  'not_started',
  'in_progress',
  'implemented',
  'deployed',
  'installed',
  'verified',
  'partial',
  'blocked',
  'deferred',
]);
const SHA256_HEX = /^[0-9a-f]{64}$/;
const REF_ID_PATTERN = /^[A-Za-z0-9._:-]{1,48}$/;
const ACCEPTANCE_ID_PATTERN = /^[A-Za-z0-9_-]{1,24}$/;
const FLOW_ID_PATTERN = /^flw_[0-9a-f]{12}$/;
const MAX_RECONCILIATION_REFS_PER_SPAN = 16;
const MAX_RECONCILIATION_HISTORY = 32;
const RECONCILIATION_REF_KEYS = new Set([
  'refId',
  'clause',
  'verbatimExcerpt',
  'projectId',
  'requirementId',
  'acceptanceIds',
  'existingRequirementIds',
  'owner',
  'workPackageId',
  'flowId',
  'followupId',
  'sessionIds',
  'stage',
  'nightCutoffAt',
  'verifiedAt',
  'unmetReason',
  'continuationRef',
  'postCutoffFollowup',
  'ownerApprovalLocked',
]);
const RECONCILIATION_TOP_KEYS = new Set([
  '$schema',
  'schema',
  'uid',
  'sha256',
  'text',
  'receivedAt',
  'rowId',
  'chars',
  'bytes',
  'spanCount',
  'primaryFollowupId',
  'legacyProjectId',
  'legacyRequirementId',
  'flowId',
  'nightCutoffAt',
  'note',
  'expectedRevision',
  'spans',
  'evidenceMeta',
  'generatedAt',
  'summary',
]);

const TERMINAL_SESSION_PHASES = new Set(['closed', 'completed']);
const TERMINAL_SESSION_STATUSES = new Set(['completed', 'done', 'closed']);

function newFollowupId() {
  return `fup_${randomBytes(6).toString('hex')}`;
}

function cleanSingleLine(raw, field, maxChars, { optional = false } = {}) {
  if (raw === undefined || raw === null) {
    if (optional) return null;
    throw badRequest('payload_invalid', `${field} is required`);
  }
  if (typeof raw !== 'string') throw badRequest('payload_invalid', `${field} must be a string`);
  const trimmed = raw.trim().replace(/\s+/g, ' ');
  if (!trimmed) {
    if (optional) return null;
    throw badRequest('payload_invalid', `${field} is required`);
  }
  if (/[\u0000-\u001f\u007f]/.test(trimmed)) {
    throw badRequest('payload_invalid', `${field} must not contain control characters`);
  }
  if ([...trimmed].length > maxChars) {
    throw badRequest('payload_invalid', `${field} must be at most ${maxChars} characters`);
  }
  return trimmed;
}

function cleanMultiLine(raw, field, maxBytes, { optional = false } = {}) {
  if (raw === undefined || raw === null) {
    if (optional) return null;
    throw badRequest('payload_invalid', `${field} is required`);
  }
  if (typeof raw !== 'string') throw badRequest('payload_invalid', `${field} must be a string`);
  if (raw.includes('\0')) throw badRequest('payload_invalid', `${field} must not contain NUL bytes`);
  const trimmed = raw.trim();
  if (!trimmed) {
    if (optional) return null;
    throw badRequest('payload_invalid', `${field} is required`);
  }
  if (Buffer.byteLength(trimmed, 'utf8') > maxBytes) {
    throw badRequest('payload_invalid', `${field} must be at most ${maxBytes} bytes`);
  }
  return trimmed;
}

function normalizeIsoTime(raw, field) {
  if (raw === undefined || raw === null || raw === '') return null;
  if (typeof raw !== 'string') throw badRequest('payload_invalid', `${field} must be an ISO timestamp`);
  const parsed = Date.parse(raw);
  if (!Number.isFinite(parsed)) throw badRequest('payload_invalid', `${field} must be a valid ISO timestamp`);
  return new Date(parsed).toISOString();
}

function normalizeSessionIds(raw) {
  if (raw === undefined || raw === null) return [];
  if (!Array.isArray(raw)) throw badRequest('payload_invalid', 'trigger.sessionIds must be an array');
  if (raw.length > MAX_TRIGGER_IDS) throw badRequest('payload_invalid', `trigger.sessionIds holds at most ${MAX_TRIGGER_IDS} items`);
  const out = [];
  const seen = new Set();
  for (const entry of raw) {
    if (typeof entry !== 'string') throw badRequest('payload_invalid', 'trigger.sessionIds entries must be strings');
    const clean = entry.trim();
    if (!SESSION_ID_PATTERN.test(clean) && !UUID_PATTERN.test(clean)) {
      throw badRequest('payload_invalid', `invalid session id in trigger.sessionIds: ${clean}`);
    }
    const key = UUID_PATTERN.test(clean) ? clean.toLowerCase() : clean;
    if (!seen.has(key)) {
      seen.add(key);
      out.push(key);
    }
  }
  return out;
}

function normalizeRequirementIds(raw) {
  if (raw === undefined || raw === null) return [];
  if (!Array.isArray(raw)) throw badRequest('payload_invalid', 'trigger.requirementIds must be an array');
  if (raw.length > MAX_TRIGGER_IDS) throw badRequest('payload_invalid', `trigger.requirementIds holds at most ${MAX_TRIGGER_IDS} items`);
  const out = [];
  const seen = new Set();
  for (const entry of raw) {
    if (typeof entry !== 'string' || !REQUIREMENT_ID.test(entry.trim())) {
      throw badRequest('payload_invalid', 'trigger.requirementIds entries must be req_... IDs');
    }
    const clean = entry.trim();
    if (!seen.has(clean)) {
      seen.add(clean);
      out.push(clean);
    }
  }
  return out;
}

function normalizeOptionalProjectId(raw, field) {
  if (raw === undefined || raw === null || raw === '') return null;
  if (typeof raw !== 'string' || !PROJECT_ID.test(raw.trim())) {
    throw badRequest('payload_invalid', `${field} must be a prj_... ID`);
  }
  return raw.trim();
}

function normalizeOptionalRequirementId(raw, field) {
  if (raw === undefined || raw === null || raw === '') return null;
  if (typeof raw !== 'string' || !REQUIREMENT_ID.test(raw.trim())) {
    throw badRequest('payload_invalid', `${field} must be a req_... ID`);
  }
  return raw.trim();
}

function normalizeOptionalSessionId(raw, field) {
  if (raw === undefined || raw === null || raw === '') return null;
  if (typeof raw !== 'string') throw badRequest('payload_invalid', `${field} must be a string`);
  const clean = raw.trim();
  if (!SESSION_ID_PATTERN.test(clean) && !UUID_PATTERN.test(clean)) {
    throw badRequest('payload_invalid', `invalid session id in ${field}: ${clean}`);
  }
  return UUID_PATTERN.test(clean) ? clean.toLowerCase() : clean;
}

function mergeLinkedSessionIds(existingList, ...ids) {
  const out = [];
  const seen = new Set();
  for (const raw of [...(Array.isArray(existingList) ? existingList : []), ...ids]) {
    if (typeof raw !== 'string' || !raw.trim()) continue;
    const clean = UUID_PATTERN.test(raw.trim()) ? raw.trim().toLowerCase() : raw.trim();
    if (!SESSION_ID_PATTERN.test(clean) && !UUID_PATTERN.test(clean)) continue;
    if (!seen.has(clean)) {
      seen.add(clean);
      out.push(clean);
    }
  }
  return out.slice(-MAX_LINKED_SESSION_IDS);
}

function normalizeArtifacts(raw) {
  if (raw === undefined || raw === null) return [];
  if (!Array.isArray(raw)) throw badRequest('payload_invalid', 'verifiedArtifacts must be an array');
  if (raw.length > MAX_ARTIFACTS) throw badRequest('payload_invalid', `verifiedArtifacts holds at most ${MAX_ARTIFACTS} items`);
  const out = [];
  const seen = new Set();
  for (const entry of raw) {
    const clean = cleanSingleLine(entry, 'verifiedArtifacts[]', MAX_ARTIFACT_CHARS);
    if (!seen.has(clean)) {
      seen.add(clean);
      out.push(clean);
    }
  }
  return out;
}

// Verbatim owner items carried by a follow-up: the owner's own words, one bullet each,
// kept so completion is checked against them rather than against a worker's summary.
function normalizeOwnerItems(raw) {
  if (raw === undefined || raw === null) return [];
  if (!Array.isArray(raw)) throw badRequest('payload_invalid', 'ownerItems must be an array');
  if (raw.length > MAX_OWNER_ITEMS_PER_FOLLOWUP) {
    throw badRequest('payload_invalid', `ownerItems holds at most ${MAX_OWNER_ITEMS_PER_FOLLOWUP} items`);
  }
  return raw.map((entry) => {
    if (!entry || typeof entry !== 'object' || Array.isArray(entry)) {
      throw badRequest('payload_invalid', 'ownerItems entries must be objects');
    }
    const text = cleanMultiLine(entry.text, 'ownerItems[].text', MAX_OWNER_ITEM_BYTES);
    const messageUid = entry.messageUid === undefined || entry.messageUid === null ? null : String(entry.messageUid);
    if (messageUid !== null && !MESSAGE_UID.test(messageUid)) {
      throw badRequest('payload_invalid', 'ownerItems[].messageUid must be a Hermes message uid');
    }
    const itemIndex = entry.itemIndex === undefined || entry.itemIndex === null ? null : Number(entry.itemIndex);
    if (itemIndex !== null && (!Number.isInteger(itemIndex) || itemIndex < 1)) {
      throw badRequest('payload_invalid', 'ownerItems[].itemIndex must be a positive integer');
    }
    return { messageUid, itemIndex, text };
  });
}

// Per-item completion evidence: [{ index (1-based position in ownerItems), evidence }].
export function normalizeItemChecks(raw) {
  if (raw === undefined || raw === null) return [];
  if (!Array.isArray(raw)) throw badRequest('payload_invalid', 'itemChecks must be an array');
  if (raw.length > MAX_OWNER_ITEMS_PER_FOLLOWUP) {
    throw badRequest('payload_invalid', `itemChecks holds at most ${MAX_OWNER_ITEMS_PER_FOLLOWUP} entries`);
  }
  const out = new Map();
  for (const entry of raw) {
    if (!entry || typeof entry !== 'object' || Array.isArray(entry)) {
      throw badRequest('payload_invalid', 'itemChecks entries must be objects');
    }
    const index = Number(entry.index);
    if (!Number.isInteger(index) || index < 1) throw badRequest('payload_invalid', 'itemChecks[].index must be a positive integer');
    const evidence = cleanMultiLine(entry.evidence, 'itemChecks[].evidence', MAX_EVIDENCE_BYTES);
    if (out.has(index)) throw badRequest('payload_invalid', `itemChecks has item ${index} twice`);
    out.set(index, evidence);
  }
  return [...out.entries()].map(([index, evidence]) => ({ index, evidence }));
}

// The completion gate for a follow-up that carries verbatim owner items: each item
// needs its own evidence. A single summary copied onto every item does not count.
export function ownerItemsGate(item, checks) {
  const ownerItems = Array.isArray(item?.ownerItems) ? item.ownerItems : [];
  if (ownerItems.length === 0) return { ok: true, missing: [] };
  const byIndex = new Map(checks.map((check) => [check.index, check.evidence]));
  const missing = [];
  const unknown = checks.filter((check) => check.index > ownerItems.length).map((check) => check.index);
  if (unknown.length) {
    throw badRequest('payload_invalid', `itemChecks refers to items that do not exist: ${unknown.join(', ')}`);
  }
  ownerItems.forEach((owner, i) => {
    const evidence = byIndex.get(i + 1);
    if (!evidence || [...evidence.replace(/\s+/g, '')].length < MIN_EVIDENCE_CHARS) {
      missing.push({ index: i + 1, text: owner.text });
    }
  });
  const supplied = ownerItems.map((_, i) => byIndex.get(i + 1)).filter(Boolean);
  const duplicated = ownerItems.length > 1 && new Set(supplied.map((text) => text.trim())).size < supplied.length;
  return { ok: missing.length === 0 && !duplicated, missing, duplicated };
}

function ownerItemsUnverified(item, gate) {
  return new BridgeError(
    409,
    'owner_items_unverified',
    gate.duplicated
      ? 'each verbatim owner item needs its own evidence; the same text was given for several items'
      : `verify each verbatim owner item before reporting done (${gate.missing.length} without evidence)`,
    { details: { followupId: item.id, missing: gate.missing, ownerItems: item.ownerItems } },
  );
}

function normalizeAssignTo(raw) {
  if (raw === undefined || raw === null || raw === '') return null;
  if (typeof raw !== 'string') throw badRequest('payload_invalid', 'target.assignTo must be a string');
  const clean = raw.trim().toLowerCase();
  if (!ASSIGN_TO_PATTERN.test(clean)) {
    throw badRequest('payload_invalid', 'target.assignTo must be a valid staff profile (e.g. laa-monet)');
  }
  return clean;
}

function normalizeOptionalAttentionLevel(raw) {
  if (raw === undefined || raw === null || raw === '') return null;
  if (typeof raw !== 'string') throw badRequest('payload_invalid', 'attentionLevel must be a string');
  const clean = raw.trim().toLowerCase();
  if (!FOLLOWUP_ATTENTION_LEVELS.includes(clean)) {
    throw badRequest('payload_invalid', `attentionLevel must be one of: ${FOLLOWUP_ATTENTION_LEVELS.join(', ')}`);
  }
  return clean;
}

function normalizeOptionalCompletionDelivery(raw) {
  if (raw === undefined || raw === null || raw === '') return null;
  if (typeof raw !== 'string') throw badRequest('payload_invalid', 'completionDelivery must be a string');
  const clean = raw.trim().toLowerCase();
  if (!FOLLOWUP_COMPLETION_DELIVERIES.includes(clean)) {
    throw badRequest('payload_invalid', `completionDelivery must be one of: ${FOLLOWUP_COMPLETION_DELIVERIES.join(', ')}`);
  }
  return clean;
}

export function defaultConditionText(trigger) {
  switch (trigger.type) {
    case 'session_completed':
      return trigger.sessionIds?.length
        ? `対象セッション（${trigger.sessionIds.length}件）の完了後`
        : '対象セッションの完了後';
    case 'project_requirements_completed':
      return trigger.requirementIds?.length
        ? `指定要件（${trigger.requirementIds.length}件）の完了後`
        : 'プロジェクト内の全要件完了後';
    case 'all_pending_except':
      return '対象以外の残要件がすべて完了した後';
    case 'time':
      return trigger.afterAt ? `${trigger.afterAt} 以降` : '指定時刻以降';
    case 'manual':
    default:
      return '社長の指示・確認後に実行';
  }
}

export function normalizeTrigger(raw) {
  if (raw === undefined || raw === null) {
    return {
      type: 'manual',
      sessionIds: [],
      projectId: null,
      requirementIds: [],
      afterAt: null,
      conditionText: defaultConditionText({ type: 'manual' }),
    };
  }
  if (typeof raw !== 'object' || Array.isArray(raw)) {
    throw badRequest('payload_invalid', 'trigger must be an object');
  }
  const rawType = typeof raw.type === 'string' ? raw.type.trim() : '';
  const type = TRIGGER_TYPE_ALIASES[rawType] ?? rawType;
  if (!FOLLOWUP_TRIGGER_TYPES.includes(type)) {
    throw badRequest('payload_invalid', `trigger.type must be one of: ${FOLLOWUP_TRIGGER_TYPES.join(', ')}`);
  }
  const sessionIds = normalizeSessionIds(raw.sessionIds);
  const projectId = normalizeOptionalProjectId(raw.projectId, 'trigger.projectId');
  const requirementIds = normalizeRequirementIds(raw.requirementIds);
  const afterAt = normalizeIsoTime(raw.afterAt, 'trigger.afterAt');

  if (type === 'session_completed' && sessionIds.length === 0) {
    throw badRequest('payload_invalid', 'trigger.sessionIds requires at least one session ID for session_completed');
  }
  if (type === 'project_requirements_completed' && !projectId) {
    throw badRequest('payload_invalid', 'trigger.projectId is required for project_requirements_completed');
  }
  if (type === 'time' && !afterAt) {
    throw badRequest('payload_invalid', 'trigger.afterAt is required for time triggers');
  }

  const normalized = {
    type,
    ...(sessionIds.length ? { sessionIds } : { sessionIds: [] }),
    projectId,
    ...(requirementIds.length ? { requirementIds } : { requirementIds: [] }),
    afterAt,
    conditionText: '',
  };
  const customCondition = cleanSingleLine(raw.conditionText, 'trigger.conditionText', MAX_CONDITION_CHARS, { optional: true });
  normalized.conditionText = customCondition ?? defaultConditionText(normalized);
  return normalized;
}

export function normalizeTarget(raw) {
  if (raw === undefined || raw === null) {
    return { projectId: null, requirementId: null, assignTo: null };
  }
  if (typeof raw !== 'object' || Array.isArray(raw)) {
    throw badRequest('payload_invalid', 'target must be an object');
  }
  const projectId = normalizeOptionalProjectId(raw.projectId, 'target.projectId');
  const requirementId = normalizeOptionalRequirementId(raw.requirementId, 'target.requirementId');
  const assignTo = normalizeAssignTo(raw.assignTo);
  if (requirementId && !projectId) {
    throw badRequest('payload_invalid', 'target.projectId is required when target.requirementId is set');
  }
  return { projectId, requirementId, assignTo };
}

function asMap(collection, keySelector = (item) => item?.id) {
  if (!collection) return new Map();
  if (collection instanceof Map) return collection;
  if (Array.isArray(collection)) {
    const map = new Map();
    for (const item of collection) {
      const key = keySelector(item);
      if (key) map.set(key, item);
    }
    return map;
  }
  if (typeof collection === 'object') {
    return new Map(Object.entries(collection));
  }
  return new Map();
}

export function indexSessions(sessionsById) {
  const byId = new Map();
  const map = asMap(sessionsById);
  for (const [key, session] of map.entries()) {
    if (!session || typeof session !== 'object') continue;
    byId.set(key, session);
    if (typeof session.id === 'string') byId.set(session.id, session);
    const delegateId = session.delegate?.sessionId;
    if (typeof delegateId === 'string' && delegateId) {
      byId.set(delegateId.toLowerCase(), session);
    }
  }
  return byId;
}

// A Work session that returned and then went idle is done once its return was
// verified (Monet's `verified` verdict or a passing laa-verify evidence): it is
// never archived by itself, so without this the follow-up waits for a manual
// archive. A running session is never treated as done, verified or not.
const IDLE_SESSION_PHASES = new Set(['awaiting_review', 'stopped']);

function isIdleSession(session) {
  if (
    session.phase === 'running'
    || session.daemonStatus === 'running'
    || session.phase === 'waiting_capacity'
    || session.daemonStatus === 'waiting_capacity'
    || session.waiting === true
    || Number(session.queued) > 0
    || Number(session.pending?.count) > 0
  ) {
    return false;
  }
  return session.daemonStatus === 'idle' || IDLE_SESSION_PHASES.has(session.phase);
}

function verdictCoversSessionVersion(session, info) {
  if (!info || info.verified !== true) return false;
  const updatedAt = session?.sourceUpdatedAt ?? session?.updatedAt ?? null;
  if (!updatedAt) return true;
  const updatedMs = Date.parse(updatedAt);
  if (!Number.isFinite(updatedMs)) return true;
  if (info.reviewedUpdate) {
    if (info.reviewedUpdate !== updatedAt) return false;
  }
  const verifiedMs = Date.parse(info.at ?? '');
  if (!Number.isFinite(verifiedMs) || verifiedMs < updatedMs) return false;
  return true;
}

function isSessionCompleted(sessionId, {
  sessionIndex,
  completedSet,
  verifiedSet = new Set(),
  verifiedVersions = null,
  treatAwaitingReviewAsCompleted,
}) {
  const lookupKey = UUID_PATTERN.test(sessionId) ? sessionId.toLowerCase() : sessionId;
  if (completedSet.has(sessionId) || completedSet.has(lookupKey)) return true;
  const session = sessionIndex.get(sessionId) ?? sessionIndex.get(lookupKey) ?? null;
  if (!session) return false;
  if (session.archivedAt || session.daemonArchivedAt || session.daemonDeletedAt) return true;
  if (TERMINAL_SESSION_PHASES.has(session.phase)) return true;
  if (TERMINAL_SESSION_STATUSES.has(session.status)) return true;
  if (treatAwaitingReviewAsCompleted === true && session.phase === 'awaiting_review' && isIdleSession(session)) return true;
  if (isIdleSession(session)) {
    const delegateId = typeof session.delegate?.sessionId === 'string' ? session.delegate.sessionId.toLowerCase() : null;
    const keys = [sessionId, lookupKey, session.id, delegateId].filter(Boolean);
    if (verifiedVersions && verifiedVersions.size > 0) {
      for (const id of keys) {
        const info = verifiedVersions.get(id);
        if (info) {
          return verdictCoversSessionVersion(session, info);
        }
      }
    }
    if (verifiedSet.size && keys.some((id) => verifiedSet.has(id))) return true;
  }
  return false;
}

function hasUnresolvedVerdictResidual(verdictObj) {
  if (!verdictObj || typeof verdictObj !== 'object') return false;
  const rawResid = verdictObj.residual ?? verdictObj.report?.residual ?? null;
  if (rawResid === null || rawResid === undefined) return false;
  const clean = String(rawResid).trim().toLowerCase();
  if (!clean || clean === 'none' || clean === 'なし' || clean === 'n/a' || clean === '0') return false;
  const disp = verdictObj.residualDisposition;
  return !(Array.isArray(disp) && disp.length > 0);
}

// Detailed per-session latest verification versions from inbox events and laa-verify evidence.
// A later `rework` verdict, unresolved residual without disposition, or stale verdict predating
// a session update withdraws verification.
export function collectVerifiedSessionVersions({ inboxEvents = [], evidence = [], requireReviewer = false } = {}) {
  const latest = new Map();
  for (const event of Array.isArray(inboxEvents) ? inboxEvents : []) {
    if (event?.kind !== 'session.returned' || event.state !== 'acked' || typeof event.sessionId !== 'string') continue;
    const verdict = event.verdict?.verdict;
    if (!['verified', 'rework'].includes(verdict)) continue;
    const by = typeof event.verdict?.by === 'string' ? event.verdict.by : null;
    const at = String(event.ackedAt ?? event.at ?? '');
    const reviewedUpdate = typeof event.verdict?.reviewedUpdate === 'string' && event.verdict.reviewedUpdate.trim()
      ? event.verdict.reviewedUpdate.trim()
      : null;
    const reviewerOk = !requireReviewer || by === 'reviewer';
    const ok = verdict === 'verified' && reviewerOk && !hasUnresolvedVerdictResidual(event.verdict);
    const prev = latest.get(event.sessionId);
    if (!prev || prev.at <= at) {
      latest.set(event.sessionId, { at, by, reviewedUpdate, verified: ok });
    }
  }
  for (const item of Array.isArray(evidence) ? evidence : []) {
    if (item?.verifiedBy !== 'code:laa-verify' || typeof item.sessionId !== 'string') continue;
    const at = String(item.finishedAt ?? '');
    const prev = latest.get(item.sessionId);
    if (!prev || prev.at <= at) {
      latest.set(item.sessionId, { at, by: 'code:laa-verify', reviewedUpdate: null, verified: item.verdict === 'passed' });
    }
  }
  return latest;
}

// Session IDs whose latest return was verified: Monet inbox `session.returned`
// events acked with verdict `verified`, and laa-verify evidence that passed.
// A later `rework` verdict for the same session withdraws the verification.
// When `sessionsById` is supplied, stale verifications predating the session's
// latest update (or mismatched `reviewedUpdate`) and busy/waiting sessions are excluded.
export function collectVerifiedSessionIds({
  inboxEvents = [],
  evidence = [],
  sessionsById = null,
  requireReviewer = false,
} = {}) {
  const latest = collectVerifiedSessionVersions({ inboxEvents, evidence, requireReviewer });
  const sessionIndex = sessionsById ? indexSessions(sessionsById) : null;
  const out = [];
  for (const [id, value] of latest.entries()) {
    if (!value.verified) continue;
    if (sessionIndex) {
      const lookupKey = UUID_PATTERN.test(id) ? id.toLowerCase() : id;
      const session = sessionIndex.get(id) ?? sessionIndex.get(lookupKey) ?? null;
      if (session) {
        if (!isIdleSession(session)) continue;
        if (!verdictCoversSessionVersion(session, value)) continue;
      }
    }
    out.push(id);
  }
  return out;
}

// Cross-checks both the follow-up's own `requiresOwnerApproval` flag AND any
// linked Project requirement's server-side owner-approval start lock.
// Synchronize the linked Project requirement status and attached sessionIds
// whenever a follow-up transitions between active, reported-done, confirmed, or reopened.
// Respects owner-approval locks (never unlocks or starts a locked requirement for non-owner
// callers) and requirement acceptance gates (never bypasses unpassed acceptance items).
// Only the single synthetic intake criterion represents the whole set of verbatim
// owner items. Never map a check by position to an unrelated, failed or edited AC.
export function checkedIntakeAcceptance(req, followup, iso) {
  if (req.flowId || req.status === 'awaiting_decision' || req.acceptance?.length !== 1
    || ['residual', 'needs_owner'].includes(followup.attentionLevel)) return null;
  const [ac] = req.acceptance;
  const items = followup.ownerItems ?? [];
  const checks = followup.ownerItemChecks ?? [];
  if (ac?.id !== 'ac_1' || ac.origin !== 'owner' || ac.status !== 'open' || ac.check
    || !items.length || checks.length !== items.length || !ownerItemsGate(followup, checks).ok
    || !items.every((item, i) => checks.some((c) => c.index === i + 1 && c.text === item.text))) return null;
  const instruction = (followup.instruction || followup.title || '').trim();
  if (req.requestId && req.requestId !== `allstaff:${items[0].messageUid}:${items[0].itemIndex}`) return null;
  // Older defect-loop intakes did not store a requestId or a verbatim AC.
  // They must carry the same independently reviewed correction on both sides.
  const reviewedCorrection = !req.requestId && req.defectLoop?.independentVerifiedBy === 'reviewer'
    && req.defectLoop.sourceMessageUid && req.defectLoop.sourceMessageUid === followup.defectLoop?.sourceMessageUid;
  if (!reviewedCorrection && req.details && req.details !== instruction) return null;
  if (!reviewedCorrection && ac.text !== instruction) {
    if (Buffer.byteLength(instruction) <= 300) return null;
    let prefix = '';
    for (const ch of instruction) {
      if (Buffer.byteLength(prefix + ch) > 297) break;
      prefix += ch;
    }
    if (ac.text !== `${prefix.trimEnd()}…`) return null;
  }
  const note = [...checks.map((c) => c.evidence).join(' / ').replace(/\s+/gu, ' ').trim()].slice(0, 200).join('');
  return [{ ...ac, status: 'passed', note, checkedAt: followup.reportedDoneAt ?? iso }];
}

export function syncTargetRequirementFromFollowup(followup, {
  projectStore,
  sessionStore = null,
  callerKind = 'monet',
  now = () => Date.now(),
} = {}) {
  const projectId = followup?.target?.projectId ?? null;
  const requirementId = followup?.target?.requirementId ?? null;
  if (!projectId || !requirementId || !projectStore || typeof projectStore.mutate !== 'function') {
    return { synced: false, reason: 'no_target' };
  }
  const singleLineNote = (text, fallback) => {
    const raw = typeof text === 'string' ? text.replace(/[\r\n\u2028\u2029\0]+/gu, ' ').replace(/\s+/g, ' ').trim() : '';
    const value = raw || fallback;
    const chars = [...value];
    return chars.length > 200 ? `${chars.slice(0, 199).join('')}…` : value;
  };
  const candidateSessionIds = () => {
    const raw = [
      followup.work?.sessionId,
      followup.linkedSessionId,
      ...(Array.isArray(followup.linkedSessionIds) ? followup.linkedSessionIds : []),
    ];
    let delegateMap = null;
    const resolveDelegate = (candidate) => {
      if (!sessionStore || typeof sessionStore.all !== 'function') return null;
      if (!delegateMap) {
        delegateMap = new Map();
        for (const row of sessionStore.all()) {
          const did = typeof row?.delegate?.sessionId === 'string' ? row.delegate.sessionId.trim().toLowerCase() : '';
          if (did) delegateMap.set(did, row);
        }
      }
      return delegateMap.get(candidate.trim().toLowerCase()) ?? null;
    };
    const out = [];
    for (const id of raw) {
      if (typeof id !== 'string' || !id.trim()) continue;
      let resolvedId = null;
      if (SESSION_ID_PATTERN.test(id)) {
        if (sessionStore && typeof sessionStore.get === 'function') {
          const row = sessionStore.get(id);
          if (!row || row.projectId !== projectId) continue;
        }
        resolvedId = id;
      } else {
        const row = resolveDelegate(id);
        if (!row || !SESSION_ID_PATTERN.test(row.id) || row.projectId !== projectId) continue;
        resolvedId = row.id;
      }
      if (resolvedId && !out.includes(resolvedId)) out.push(resolvedId);
    }
    return out;
  };
  const clipUtf8 = (value, maxBytes) => {
    if (typeof value !== 'string' || Buffer.byteLength(value, 'utf8') <= maxBytes) return value;
    let out = '';
    for (const ch of value) {
      if (Buffer.byteLength(out + ch, 'utf8') > maxBytes - 3) break;
      out += ch;
    }
    return `${out}…`;
  };
  const mergeDefectLoop = (req) => {
    const raw = followup.defectLoop;
    if (!raw || typeof raw !== 'object') return false;
    const src = typeof raw.originalOwnerQuote === 'string'
      ? { ...raw, originalOwnerQuote: clipUtf8(raw.originalOwnerQuote, 1000) }
      : raw;
    if (!req.defectLoop || typeof req.defectLoop !== 'object') {
      req.defectLoop = { ...src };
      return true;
    }
    let changed = false;
    for (const key of ['remediationSessionId', 'antiRecurrenceRule', 'regressionTest', 'independentVerifiedBy', 'rootCauseClass', 'originalOwnerQuote', 'sourceMessageUid']) {
      if (src[key] && src[key] !== req.defectLoop[key]) {
        req.defectLoop[key] = src[key];
        changed = true;
      }
    }
    if (src.isOwnerCorrection === true && req.defectLoop.isOwnerCorrection !== true) {
      req.defectLoop.isOwnerCorrection = true;
      changed = true;
    }
    return changed;
  };
  try {
    return projectStore.mutate((allProjects, controls = {}) => {
      const abortNoWrite = (reason) => {
        controls.skipWrite?.();
        return { synced: false, reason };
      };
      const project = allProjects?.[projectId];
      if (!project || !Array.isArray(project.requirements)) return abortNoWrite('project_not_found');
      if (project.archivedAt) return abortNoWrite('project_archived');
      const req = project.requirements.find((row) => row && row.id === requirementId && !row.withdrawnAt);
      if (!req) return abortNoWrite('requirement_not_found');
      const iso = new Date(now()).toISOString();
      const locked = isOwnerApprovalBlocked(req);
      const bump = () => {
        req.updatedAt = iso;
        project.version = (project.version ?? 1) + 1;
        project.updatedAt = iso;
      };
      const attachSessions = () => {
        const toAdd = candidateSessionIds();
        if (!toAdd.length) return false;
        const current = Array.isArray(req.sessionIds) ? [...req.sessionIds] : [];
        let added = false;
        for (const sid of toAdd) {
          if (!current.includes(sid) && current.length < 30) {
            current.push(sid);
            added = true;
          }
        }
        if (added) req.sessionIds = current;
        return added;
      };

      if (followup.status === 'completed') {
        if (locked && callerKind !== 'owner') return abortNoWrite('owner_approval_locked');
        let changed = attachSessions();
        if (mergeDefectLoop(req)) changed = true;
        if (req.status !== 'completed') {
          req.status = 'completed';
          if (!req.note) req.note = singleLineNote(followup.completionSummary, 'All Staff完了確認済み');
          if (!req.verifiedBy) {
            req.verifiedBy = 'monet';
            req.verifiedAt = followup.ownerConfirmedAt ?? followup.completedAt ?? iso;
          }
          changed = true;
        }
        if (!changed) return abortNoWrite('unchanged');
        bump();
        return { synced: true, action: 'completed', requirementId };
      }

      if (followup.status === 'completed_pending_owner') {
        if (locked) return abortNoWrite('owner_approval_locked');
        let changed = attachSessions();
        if (mergeDefectLoop(req)) changed = true;
        if (req.status === 'completed') {
          if (!changed) return abortNoWrite('unchanged');
          bump();
          return { synced: true, action: 'session_linked', requirementId };
        }
        if (req.status === 'awaiting_decision' || ['residual', 'needs_owner'].includes(followup.attentionLevel)) {
          if (changed) bump();
          else controls.skipWrite?.();
          return { synced: changed, reason: 'open_work' };
        }
        const flowMissingAcceptance = Boolean(req.flowId) && (!Array.isArray(req.acceptance) || req.acceptance.length === 0);
        const surfaceCheck = evaluateSurfaceTruth({
          originalTexts: [
            req.title,
            req.details,
            followup.title,
            followup.instruction,
            ...(Array.isArray(followup.ownerItems) ? followup.ownerItems.map((oi) => oi?.text) : []),
          ],
          evidenceTexts: [
            followup.completionSummary,
            ...(Array.isArray(followup.verifiedArtifacts) ? followup.verifiedArtifacts : []),
            ...(Array.isArray(followup.ownerItemChecks) ? followup.ownerItemChecks.map((c) => c?.evidence) : []),
            req.note,
            req.evidence,
          ],
          surfaceProof: followup.surfaceProof ?? req.surfaceProof ?? [],
          requirement: req,
        });
        const dl = followup.defectLoop ?? req.defectLoop ?? null;
        const defectLoopBlocked = Boolean(
          dl?.isOwnerCorrection === true
          && (
            !(dl.antiRecurrenceRule || dl.regressionTest)
            || !(dl.independentVerifiedBy || req.verifiedBy === 'reviewer' || req.verifiedBy === 'code:laa-verify')
          ),
        );
        const checked = surfaceCheck.ok && !defectLoopBlocked && checkedIntakeAcceptance(req, followup, iso);
        if (checked) {
          req.acceptance = checked;
          changed = true;
        }
        const hasOpenAcceptance = Array.isArray(req.acceptance) && req.acceptance.some((a) => a && a.status !== 'passed');
        if (!hasOpenAcceptance && !flowMissingAcceptance && surfaceCheck.ok && !defectLoopBlocked) {
          req.status = 'completed';
          req.verifiedBy = dl?.independentVerifiedBy === 'reviewer' ? 'reviewer' : 'monet';
          req.verifiedAt = followup.reportedDoneAt ?? iso;
          req.note = singleLineNote(followup.completionSummary, 'All Staff対応・確認完了');
          if (Array.isArray(followup.surfaceProof) && followup.surfaceProof.length) req.surfaceProof = followup.surfaceProof;
          bump();
          return { synced: true, action: 'completed', requirementId };
        }
        if (req.status === 'not_started') {
          req.status = 'in_progress';
          bump();
          return { synced: true, action: 'in_progress', requirementId };
        }
        if (!changed) return abortNoWrite('unchanged');
        bump();
        return { synced: true, action: 'session_linked', requirementId };
      }

      if (followup.status === 'in_progress' || followup.status === 'triggered') {
        if (locked) return abortNoWrite('owner_approval_locked');
        let changed = attachSessions();
        if (mergeDefectLoop(req)) changed = true;
        if (req.status === 'not_started') {
          req.status = 'in_progress';
          bump();
          return { synced: true, action: 'in_progress', requirementId };
        }
        if (req.status === 'completed' && followup.reopenedAt && callerKind === 'owner') {
          req.status = 'in_progress';
          req.verifiedBy = null;
          req.verifiedAt = null;
          bump();
          return { synced: true, action: 'reopened', requirementId };
        }
        if (!changed) return abortNoWrite('unchanged');
        bump();
        return { synced: true, action: 'session_linked', requirementId };
      }

      if (followup.status === 'ready' || followup.status === 'waiting') {
        let changed = locked ? false : attachSessions();
        if (mergeDefectLoop(req)) changed = true;
        if (!changed) return abortNoWrite('unchanged');
        bump();
        return { synced: true, action: 'defect_loop_synced', requirementId };
      }

      return abortNoWrite('status_ignored');
    });
  } catch {
    return { synced: false, reason: 'sync_failed' };
  }
}

export function resolveOwnerApprovalLock(item, projectsById = null) {
  const projects = asMap(projectsById);
  const projectId = item?.target?.projectId ?? null;
  const requirementId = item?.target?.requirementId ?? null;

  if (projectId && requirementId) {
    const project = projects.get(projectId) ?? null;
    const requirement = project
      ? projectRequirements(project).find((row) => row.id === requirementId) ?? null
      : null;
    if (requirement && isOwnerApprovalBlocked(requirement)) {
      return {
        blocked: true,
        source: 'requirement_lock',
        reason: requirement.approvalReason ?? '対象要件は社長の着手承認ロック中です',
        projectId,
        requirementId,
        requirementTitle: requirement.title ?? null,
      };
    }
  }

  if (item?.requiresOwnerApproval === true) {
    return {
      blocked: true,
      source: 'followup_flag',
      reason: '着手前に社長の確認が必要です',
      projectId,
      requirementId,
      requirementTitle: null,
    };
  }

  return {
    blocked: false,
    source: null,
    reason: null,
    projectId,
    requirementId,
    requirementTitle: null,
  };
}

function evaluateSingleTrigger(item, { nowMs, sessionIndex, completedSet, verifiedSet, verifiedVersions, projects, treatAwaitingReviewAsCompleted }) {
  const trigger = item.trigger ?? { type: 'manual' };
  switch (trigger.type) {
    case 'session_completed': {
      const ids = Array.isArray(trigger.sessionIds) ? trigger.sessionIds : [];
      if (ids.length === 0) return { satisfied: false, pending: [], completed: [], reason: '待機対象セッション未設定' };
      const completed = [];
      const pending = [];
      for (const id of ids) {
        if (isSessionCompleted(id, { sessionIndex, completedSet, verifiedSet, verifiedVersions, treatAwaitingReviewAsCompleted })) {
          completed.push(id);
        } else {
          pending.push(id);
        }
      }
      return {
        satisfied: pending.length === 0,
        completed,
        pending,
        reason: pending.length === 0
          ? `対象セッション（${completed.length}件）が完了しました`
          : `セッション完了待ち（${completed.length}/${ids.length}件完了）`,
      };
    }

    case 'project_requirements_completed': {
      const project = trigger.projectId ? projects.get(trigger.projectId) ?? null : null;
      if (!project) {
        return { satisfied: false, completed: [], pending: trigger.requirementIds ?? [], reason: '対象プロジェクトが見つかりません' };
      }
      const active = projectRequirements(project);
      const byId = new Map(active.map((row) => [row.id, row]));
      const targetIds = Array.isArray(trigger.requirementIds) && trigger.requirementIds.length > 0
        ? trigger.requirementIds
        : active.map((row) => row.id);
      if (targetIds.length === 0) {
        return { satisfied: false, completed: [], pending: [], reason: '対象プロジェクトに要件がありません' };
      }
      const completed = [];
      const pending = [];
      for (const reqId of targetIds) {
        const row = byId.get(reqId);
        if (row && row.status === 'completed') completed.push(reqId);
        else pending.push(reqId);
      }
      return {
        satisfied: pending.length === 0,
        completed,
        pending,
        reason: pending.length === 0
          ? `対象要件（${completed.length}件）がすべて完了しました`
          : `要件完了待ち（${completed.length}/${targetIds.length}件完了）`,
      };
    }

    case 'all_pending_except': {
      const excluded = new Set([
        ...(Array.isArray(trigger.requirementIds) ? trigger.requirementIds : []),
        ...(item.target?.requirementId ? [item.target.requirementId] : []),
      ]);
      const candidateProjects = trigger.projectId
        ? [projects.get(trigger.projectId)].filter(Boolean)
        : [...projects.values()].filter((project) => project && !project.archivedAt);
      if (candidateProjects.length === 0) {
        return { satisfied: false, completed: [], pending: [], reason: '対象プロジェクトが見つかりません' };
      }
      const watched = [];
      for (const project of candidateProjects) {
        for (const row of projectRequirements(project)) {
          if (!excluded.has(row.id)) watched.push(row);
        }
      }
      if (watched.length === 0) {
        return { satisfied: false, completed: [], pending: [], reason: '監視対象の他要件がありません' };
      }
      const completed = watched.filter((row) => row.status === 'completed').map((row) => row.id);
      const pending = watched.filter((row) => row.status !== 'completed').map((row) => row.id);
      return {
        satisfied: pending.length === 0,
        completed,
        pending,
        reason: pending.length === 0
          ? `他の残要件（${completed.length}件）がすべて完了しました`
          : `他の残要件完了待ち（残り${pending.length}件）`,
      };
    }

    case 'time': {
      const afterMs = trigger.afterAt ? Date.parse(trigger.afterAt) : NaN;
      if (!Number.isFinite(afterMs)) {
        return { satisfied: false, completed: [], pending: [], reason: '指定時刻が未設定です' };
      }
      const satisfied = nowMs >= afterMs;
      return {
        satisfied,
        completed: satisfied ? [trigger.afterAt] : [],
        pending: satisfied ? [] : [trigger.afterAt],
        reason: satisfied ? `指定時刻（${trigger.afterAt}）に到達しました` : `指定時刻（${trigger.afterAt}）まで待機中`,
      };
    }

    case 'manual':
    default:
      return {
        satisfied: false,
        completed: [],
        pending: [],
        reason: '手動確認待ち',
      };
  }
}

// Pure-function evaluator for Monet / proactive completion watchers (`01a23214` / `monet_supervisor.py`).
// Never mutates input items; never recommends auto-starting a locked item.
export function evaluateFollowupTriggers(followups, context = {}) {
  const nowMs = typeof context.nowMs === 'number' && Number.isFinite(context.nowMs) ? context.nowMs : Date.now();
  const evaluatedAt = new Date(nowMs).toISOString();
  const projects = asMap(context.projectsById ?? context.projects);
  const sessionIndex = context.sessionIndex instanceof Map
    ? context.sessionIndex
    : indexSessions(context.sessionsById ?? context.sessions);
  const completedSet = new Set();
  for (const id of context.completedSessionIds ?? []) {
    if (typeof id === 'string' && id.trim()) {
      const clean = id.trim();
      completedSet.add(clean);
      if (UUID_PATTERN.test(clean)) completedSet.add(clean.toLowerCase());
    }
  }
  const verifiedSet = new Set();
  for (const id of context.verifiedSessionIds ?? []) {
    if (typeof id === 'string' && id.trim()) {
      const clean = id.trim();
      verifiedSet.add(clean);
      if (UUID_PATTERN.test(clean)) verifiedSet.add(clean.toLowerCase());
    }
  }
  let verifiedVersions = null;
  if (context.verifiedVersions instanceof Map) {
    verifiedVersions = new Map();
    for (const [id, info] of context.verifiedVersions.entries()) {
      if (typeof id !== 'string' || !id.trim()) continue;
      const clean = id.trim();
      verifiedVersions.set(clean, info);
      if (UUID_PATTERN.test(clean)) verifiedVersions.set(clean.toLowerCase(), info);
    }
  } else if (context.verifiedVersions && typeof context.verifiedVersions === 'object') {
    verifiedVersions = new Map();
    for (const [id, info] of Object.entries(context.verifiedVersions)) {
      if (typeof id !== 'string' || !id.trim()) continue;
      const clean = id.trim();
      verifiedVersions.set(clean, info);
      if (UUID_PATTERN.test(clean)) verifiedVersions.set(clean.toLowerCase(), info);
    }
  }
  const treatAwaitingReviewAsCompleted = context.treatAwaitingReviewAsCompleted === true;

  const transitions = [];
  const ready = [];
  const waiting = [];

  for (const item of Array.isArray(followups) ? followups : []) {
    if (!item || typeof item !== 'object') continue;
    if (item.status !== 'waiting' && item.status !== 'ready') continue;
    const lock = resolveOwnerApprovalLock(item, projects);

    if (item.status === 'ready') {
      ready.push({
        id: item.id,
        status: 'ready',
        newlyReady: false,
        canAutoStart: !lock.blocked,
        requiresOwnerConfirmation: lock.blocked,
        notificationKind: lock.blocked ? 'ready_for_owner_confirmation' : 'ready_for_handoff',
        lock,
        reason: item.triggerReason ?? '実行条件を満たしています',
        followup: item,
      });
      continue;
    }

    const check = evaluateSingleTrigger(item, {
      nowMs,
      sessionIndex,
      completedSet,
      verifiedSet,
      verifiedVersions,
      projects,
      treatAwaitingReviewAsCompleted,
    });

    if (check.satisfied) {
      const entry = {
        id: item.id,
        from: 'waiting',
        to: 'ready',
        status: 'ready',
        newlyReady: true,
        satisfied: true,
        canAutoStart: !lock.blocked,
        requiresOwnerConfirmation: lock.blocked,
        notificationKind: lock.blocked ? 'ready_for_owner_confirmation' : 'ready_for_handoff',
        lock,
        reason: check.reason,
        followup: item,
      };
      transitions.push(entry);
      ready.push(entry);
    } else {
      waiting.push({
        id: item.id,
        status: 'waiting',
        satisfied: false,
        lock,
        reason: check.reason,
        pending: check.pending,
        completed: check.completed,
        followup: item,
      });
    }
  }

  return {
    evaluatedAt,
    transitions,
    ready,
    waiting,
  };
}

// --- Receipt Reconciliation & Coverage Gate ----------------------------------

function normalizeAcceptanceIdList(raw, field) {
  if (raw === undefined || raw === null) return [];
  if (!Array.isArray(raw)) throw badRequest('payload_invalid', `${field} must be an array`);
  if (raw.length > 16) throw badRequest('payload_invalid', `${field} holds at most 16 items`);
  const out = [];
  const seen = new Set();
  for (const entry of raw) {
    if (typeof entry !== 'string' || !ACCEPTANCE_ID_PATTERN.test(entry.trim())) {
      throw badRequest('payload_invalid', `${field} entries must be valid acceptance IDs`);
    }
    const clean = entry.trim();
    if (!seen.has(clean)) {
      seen.add(clean);
      out.push(clean);
    }
  }
  return out;
}

function normalizeOptionalFlowId(raw, field) {
  if (raw === undefined || raw === null || raw === '') return null;
  if (typeof raw !== 'string' || !FLOW_ID_PATTERN.test(raw.trim())) {
    throw badRequest('payload_invalid', `${field} must be a flw_... ID`);
  }
  return raw.trim();
}

function normalizeOptionalFollowupId(raw, field) {
  if (raw === undefined || raw === null || raw === '') return null;
  if (typeof raw !== 'string' || !FOLLOWUP_ID.test(raw.trim())) {
    throw badRequest('payload_invalid', `${field} must be a fup_... ID`);
  }
  return raw.trim();
}

function indexActiveRequirements(projectsMap) {
  const byProject = new Map();
  const byReqId = new Map();
  for (const [projectId, project] of projectsMap.entries()) {
    if (!project || typeof project !== 'object') continue;
    const reqs = projectRequirements(project);
    const reqMap = new Map();
    for (const req of reqs) {
      reqMap.set(req.id, req);
      byReqId.set(req.id, { projectId, req });
    }
    byProject.set(projectId, { project, reqs: reqMap });
  }
  return { byProject, byReqId };
}

function followupMatchesReceipt(item, record) {
  if (!item || !record) return false;
  const uid = record.messageUid;
  if (item.intakeMessageUid === uid) return true;
  if (Array.isArray(item.ownerItems) && item.ownerItems.some((oi) => oi?.messageUid === uid)) return true;
  if (Array.isArray(record.dispositions) && record.dispositions.some((d) => d?.followupId === item.id)) return true;
  return false;
}

export function normalizeReconciliationPayload(record, input, { projectsById = null, existingItems = [] } = {}) {
  if (!record || typeof record !== 'object' || !MESSAGE_UID.test(String(record.messageUid ?? ''))) {
    throw notFound('intake record not found');
  }
  if (!input || typeof input !== 'object' || Array.isArray(input)) {
    throw badRequest('payload_invalid', 'reconciliation payload must be an object');
  }
  const unknownTop = Object.keys(input).filter((k) => !RECONCILIATION_TOP_KEYS.has(k));
  if (unknownTop.length) {
    throw badRequest('payload_invalid', `unexpected reconciliation fields: ${unknownTop.join(', ')}`);
  }
  if (input.uid !== undefined && input.uid !== null && String(input.uid).trim() !== record.messageUid) {
    throw badRequest('payload_invalid', 'reconciliation uid does not match target intake message uid');
  }
  const verbatimText = typeof record.text === 'string' ? record.text : '';
  const actualSha256 = ownerMessageSha256(verbatimText);
  if (input.sha256 !== undefined && input.sha256 !== null) {
    const suppliedSha = String(input.sha256).trim().toLowerCase();
    if (!SHA256_HEX.test(suppliedSha)) {
      throw badRequest('payload_invalid', 'sha256 must be a 64-character lowercase hex digest');
    }
    if (suppliedSha !== actualSha256) {
      throw conflict('intake_hash_mismatch', 'sha256 does not match the immutable verbatim intake text', {
        details: { messageUid: record.messageUid, expectedSha256: actualSha256, suppliedSha256: suppliedSha },
      });
    }
  }
  if (input.text !== undefined && input.text !== null) {
    if (typeof input.text !== 'string' || ownerMessageSha256(input.text) !== actualSha256) {
      throw conflict('intake_text_mismatch', 'verbatim intake text cannot be altered during reconciliation', {
        details: { messageUid: record.messageUid, expectedSha256: actualSha256 },
      });
    }
  }

  const extractedSpans = extractOwnerSpans(verbatimText);
  if (extractedSpans.length === 0) {
    throw badRequest('payload_invalid', 'intake record has no extractable text spans');
  }
  if (!input.spans || typeof input.spans !== 'object' || Array.isArray(input.spans)) {
    throw badRequest('payload_invalid', 'spans must be an object keyed by 1-based span index');
  }

  const itemsById = new Map((Array.isArray(existingItems) ? existingItems : []).filter(Boolean).map((it) => [it.id, it]));
  const defaultFollowupId = Array.isArray(record.dispositions)
    ? (record.dispositions.find((d) => typeof d?.followupId === 'string' && FOLLOWUP_ID.test(d.followupId))?.followupId ?? null)
    : null;
  const primaryFollowupId = input.primaryFollowupId !== undefined
    ? normalizeOptionalFollowupId(input.primaryFollowupId, 'primaryFollowupId')
    : defaultFollowupId;
  if (primaryFollowupId) {
    const fup = itemsById.get(primaryFollowupId);
    if (!fup) throw notFound(`follow-up ${primaryFollowupId} not found`);
    if (!followupMatchesReceipt(fup, record)) {
      throw conflict('followup_receipt_mismatch', `follow-up ${primaryFollowupId} does not belong to receipt ${record.messageUid}`);
    }
  }

  const legacyProjectId = normalizeOptionalProjectId(input.legacyProjectId, 'legacyProjectId');
  const legacyRequirementId = normalizeOptionalRequirementId(input.legacyRequirementId, 'legacyRequirementId');
  if (legacyRequirementId && !legacyProjectId) {
    throw badRequest('payload_invalid', 'legacyProjectId is required when legacyRequirementId is set');
  }
  const flowId = normalizeOptionalFlowId(input.flowId, 'flowId');
  const nightCutoffAt = normalizeIsoTime(input.nightCutoffAt, 'nightCutoffAt');
  const note = cleanSingleLine(input.note, 'note', MAX_CONDITION_CHARS, { optional: true });

  const projects = asMap(projectsById);
  const validateLiveProjects = projects.size > 0;
  const { byProject, byReqId } = validateLiveProjects ? indexActiveRequirements(projects) : { byProject: new Map(), byReqId: new Map() };

  if (validateLiveProjects && legacyProjectId && legacyRequirementId) {
    const pEntry = byProject.get(legacyProjectId);
    if (!pEntry || !pEntry.reqs.has(legacyRequirementId)) {
      throw notFound(`legacy requirement ${legacyRequirementId} not found in project ${legacyProjectId}`);
    }
  }

  const expectedKeys = extractedSpans.map((s) => s.key);
  const expectedKeySet = new Set(expectedKeys);
  const suppliedKeys = Object.keys(input.spans);
  const unexpectedKeys = suppliedKeys.filter((k) => !expectedKeySet.has(k));
  if (unexpectedKeys.length) {
    throw badRequest('payload_invalid', `unknown span keys: ${unexpectedKeys.join(', ')} (expected 1-${extractedSpans.length})`);
  }

  const missingSpans = [];
  for (const span of extractedSpans) {
    const rawEntry = input.spans[span.key];
    const list = Array.isArray(rawEntry)
      ? rawEntry
      : (rawEntry && typeof rawEntry === 'object' && Array.isArray(rawEntry.refs) ? rawEntry.refs : null);
    if (!list || list.length === 0) missingSpans.push(span.index);
  }
  if (missingSpans.length) {
    throw new BridgeError(
      400,
      'intake_spans_uncovered',
      `every evidence span 1-${extractedSpans.length} requires at least one coverage reference (missing: ${missingSpans.join(', ')})`,
      { details: { messageUid: record.messageUid, missingSpans, expectedSpanCount: extractedSpans.length } },
    );
  }

  const normalizedSpans = {};
  const seenRefIds = new Set();
  const ownerByTarget = new Map();
  let refCount = 0;

  for (const span of extractedSpans) {
    const rawEntry = input.spans[span.key];
    const rawList = Array.isArray(rawEntry) ? rawEntry : rawEntry.refs;
    if (rawList.length > MAX_RECONCILIATION_REFS_PER_SPAN) {
      throw badRequest('payload_invalid', `span ${span.key} holds at most ${MAX_RECONCILIATION_REFS_PER_SPAN} references`);
    }
    const cleanList = [];
    for (let i = 0; i < rawList.length; i += 1) {
      const rawRef = rawList[i];
      if (!rawRef || typeof rawRef !== 'object' || Array.isArray(rawRef)) {
        throw badRequest('payload_invalid', `span ${span.key}[${i}] must be an object`);
      }
      const badRefKeys = Object.keys(rawRef).filter((k) => !RECONCILIATION_REF_KEYS.has(k));
      if (badRefKeys.length) {
        throw badRequest('payload_invalid', `span ${span.key}[${i}] unexpected fields: ${badRefKeys.join(', ')}`);
      }
      const refId = cleanSingleLine(rawRef.refId, `spans.${span.key}[${i}].refId`, 48);
      if (!REF_ID_PATTERN.test(refId)) {
        throw badRequest('payload_invalid', `invalid refId: ${refId}`);
      }
      if (seenRefIds.has(refId)) {
        throw badRequest('payload_invalid', `duplicate refId across spans: ${refId}`);
      }
      seenRefIds.add(refId);

      const clause = cleanMultiLine(rawRef.clause, `spans.${span.key}[${i}].clause`, 600);
      const verbatimExcerpt = cleanMultiLine(rawRef.verbatimExcerpt, `spans.${span.key}[${i}].verbatimExcerpt`, 1024, { optional: true });
      if (verbatimExcerpt && !span.text.includes(verbatimExcerpt)) {
        throw badRequest('span_excerpt_mismatch', `span ${span.key} (${refId}) verbatimExcerpt is not a verbatim substring of span ${span.key}`, {
          details: { messageUid: record.messageUid, spanIndex: span.index, refId },
        });
      }
      const projectId = normalizeOptionalProjectId(rawRef.projectId, `spans.${span.key}[${i}].projectId`);
      if (!projectId) throw badRequest('payload_invalid', `spans.${span.key}[${i}].projectId is required`);
      const requirementId = normalizeOptionalRequirementId(rawRef.requirementId, `spans.${span.key}[${i}].requirementId`);
      if (!requirementId) throw badRequest('payload_invalid', `spans.${span.key}[${i}].requirementId is required`);
      const acceptanceIds = normalizeAcceptanceIdList(rawRef.acceptanceIds, `spans.${span.key}[${i}].acceptanceIds`);
      const existingRequirementIds = normalizeRequirementIds(rawRef.existingRequirementIds);
      const owner = cleanSingleLine(rawRef.owner, `spans.${span.key}[${i}].owner`, 80);
      const workPackageId = cleanSingleLine(rawRef.workPackageId, `spans.${span.key}[${i}].workPackageId`, 32, { optional: true });
      const refFlowId = normalizeOptionalFlowId(rawRef.flowId, `spans.${span.key}[${i}].flowId`);
      const refFollowupId = normalizeOptionalFollowupId(rawRef.followupId, `spans.${span.key}[${i}].followupId`);
      if (refFollowupId && !itemsById.has(refFollowupId)) {
        throw notFound(`follow-up ${refFollowupId} not found`);
      }
      const sessionIds = normalizeSessionIds(rawRef.sessionIds);
      let stage = null;
      if (rawRef.stage !== undefined && rawRef.stage !== null && rawRef.stage !== '') {
        if (typeof rawRef.stage !== 'string' || !RECONCILIATION_STAGES.includes(rawRef.stage.trim())) {
          throw badRequest('payload_invalid', `spans.${span.key}[${i}].stage must be one of: ${RECONCILIATION_STAGES.join(', ')}`);
        }
        stage = rawRef.stage.trim();
      }
      const refNightCutoffAt = normalizeIsoTime(rawRef.nightCutoffAt, `spans.${span.key}[${i}].nightCutoffAt`);
      const verifiedAt = normalizeIsoTime(rawRef.verifiedAt, `spans.${span.key}[${i}].verifiedAt`);
      const unmetReason = cleanSingleLine(rawRef.unmetReason, `spans.${span.key}[${i}].unmetReason`, MAX_CONDITION_CHARS, { optional: true });
      const continuationRef = cleanSingleLine(rawRef.continuationRef, `spans.${span.key}[${i}].continuationRef`, 200, { optional: true });
      if (rawRef.postCutoffFollowup !== undefined && typeof rawRef.postCutoffFollowup !== 'boolean') {
        throw badRequest('payload_invalid', `spans.${span.key}[${i}].postCutoffFollowup must be a boolean`);
      }
      const postCutoffFollowup = rawRef.postCutoffFollowup === true;

      let ownerApprovalLocked = false;
      if (validateLiveProjects) {
        const projEntry = byProject.get(projectId);
        if (!projEntry) throw notFound(`project ${projectId} not found`);
        const req = projEntry.reqs.get(requirementId);
        if (!req) throw notFound(`requirement ${requirementId} not found in project ${projectId}`);
        ownerApprovalLocked = isOwnerApprovalBlocked(req);
        const reqAcceptance = Array.isArray(req.acceptance) ? req.acceptance : [];
        if (reqAcceptance.length > 0) {
          if (acceptanceIds.length === 0) {
            throw badRequest('acceptance_id_required', `span ${span.key} (${refId}): requirement ${requirementId} has acceptance items; reference at least one acceptanceId`);
          }
          const knownAc = new Set(reqAcceptance.map((a) => a?.id).filter(Boolean));
          const unknownAc = acceptanceIds.filter((acId) => !knownAc.has(acId));
          if (unknownAc.length) {
            throw new BridgeError(400, 'acceptance_id_unknown', `unknown acceptance ids on ${requirementId}: ${unknownAc.join(', ')}`, {
              details: { requirementId, unknown: unknownAc, spanIndex: span.index, refId },
            });
          }
        }
        for (const existingReqId of existingRequirementIds) {
          if (!byReqId.has(existingReqId)) {
            throw notFound(`existing requirement ${existingReqId} not found`);
          }
        }
      }

      const targets = acceptanceIds.length
        ? acceptanceIds.map((acId) => `${requirementId}:${acId}`)
        : [`${requirementId}:*`];
      for (const targetKey of targets) {
        const prev = ownerByTarget.get(targetKey);
        if (prev && prev.owner !== owner) {
          throw conflict('duplicate_owner_assignment', `conflicting owners for ${targetKey}: ${prev.owner} vs ${owner}`, {
            details: { targetKey, owners: [prev.owner, owner], refs: [prev.refId, refId] },
          });
        }
        if (!prev) ownerByTarget.set(targetKey, { owner, refId });
      }

      cleanList.push({
        refId,
        clause,
        ...(verbatimExcerpt ? { verbatimExcerpt } : {}),
        projectId,
        requirementId,
        acceptanceIds,
        existingRequirementIds,
        owner,
        ...(workPackageId ? { workPackageId } : {}),
        ...(refFlowId ? { flowId: refFlowId } : {}),
        ...(refFollowupId ? { followupId: refFollowupId } : {}),
        ...(sessionIds.length ? { sessionIds } : {}),
        ...(stage ? { stage } : {}),
        ...(refNightCutoffAt ? { nightCutoffAt: refNightCutoffAt } : {}),
        ...(verifiedAt ? { verifiedAt } : {}),
        ...(unmetReason ? { unmetReason } : {}),
        ...(continuationRef ? { continuationRef } : {}),
        ...(postCutoffFollowup ? { postCutoffFollowup: true } : {}),
        ...(ownerApprovalLocked ? { ownerApprovalLocked: true } : {}),
      });
      refCount += 1;
    }
    normalizedSpans[span.key] = cleanList;
  }

  const canonical = {
    uid: record.messageUid,
    sha256: actualSha256,
    primaryFollowupId,
    legacyProjectId,
    legacyRequirementId,
    flowId,
    nightCutoffAt,
    spanCount: extractedSpans.length,
    spans: normalizedSpans,
  };
  const contentHash = createHash('sha256').update(JSON.stringify(canonical), 'utf8').digest('hex');

  return {
    ...canonical,
    refCount,
    spanDigests: extractedSpans.map((s) => ({
      index: s.index,
      key: s.key,
      start: s.start,
      end: s.end,
      chars: s.chars,
      bytes: s.bytes,
      sha256: s.sha256,
      lineCount: s.lineCount,
    })),
    contentHash,
    note,
  };
}

export function evaluateReconciliationCoverage(reconciliation, projectsById = null) {
  if (!reconciliation || typeof reconciliation !== 'object' || !reconciliation.spans) {
    return null;
  }
  const projects = asMap(projectsById);
  const hasProjects = projects.size > 0;
  const { byProject } = hasProjects ? indexActiveRequirements(projects) : { byProject: new Map() };

  const bySpan = {};
  const unverified = [];
  let totalRefs = 0;
  let verifiedRefs = 0;
  let ownerApprovalBlockedCount = 0;

  const spanKeys = Object.keys(reconciliation.spans).sort((a, b) => Number(a) - Number(b));
  for (const key of spanKeys) {
    const refs = Array.isArray(reconciliation.spans[key]) ? reconciliation.spans[key] : [];
    let spanVerified = 0;
    for (const ref of refs) {
      totalRefs += 1;
      if (!hasProjects) {
        unverified.push({
          spanIndex: Number(key),
          refId: ref.refId,
          projectId: ref.projectId,
          requirementId: ref.requirementId,
          owner: ref.owner,
          reason: 'projects_unavailable',
          openAcceptanceIds: [...(ref.acceptanceIds ?? [])],
          failedAcceptanceIds: [],
          missingAcceptanceIds: [],
        });
        continue;
      }
      const projEntry = byProject.get(ref.projectId);
      const req = projEntry?.reqs?.get(ref.requirementId) ?? null;
      if (!req) {
        unverified.push({
          spanIndex: Number(key),
          refId: ref.refId,
          projectId: ref.projectId,
          requirementId: ref.requirementId,
          owner: ref.owner,
          reason: 'requirement_missing',
          openAcceptanceIds: [],
          failedAcceptanceIds: [],
          missingAcceptanceIds: [...(ref.acceptanceIds ?? [])],
        });
        continue;
      }
      const locked = isOwnerApprovalBlocked(req);
      if (locked) ownerApprovalBlockedCount += 1;

      const reqAcceptance = Array.isArray(req.acceptance) ? req.acceptance : [];
      const refAcIds = Array.isArray(ref.acceptanceIds) ? ref.acceptanceIds : [];
      if (refAcIds.length > 0) {
        const acById = new Map(reqAcceptance.filter(Boolean).map((a) => [a.id, a]));
        const openIds = [];
        const failedIds = [];
        const missingIds = [];
        for (const acId of refAcIds) {
          const row = acById.get(acId);
          if (!row) missingIds.push(acId);
          else if (row.status === 'failed') failedIds.push(acId);
          else if (row.status !== 'passed') openIds.push(acId);
        }
        if (openIds.length === 0 && failedIds.length === 0 && missingIds.length === 0) {
          verifiedRefs += 1;
          spanVerified += 1;
        } else {
          const reason = missingIds.length
            ? 'acceptance_missing'
            : failedIds.length
              ? 'acceptance_failed'
              : 'acceptance_open';
          unverified.push({
            spanIndex: Number(key),
            refId: ref.refId,
            projectId: ref.projectId,
            requirementId: ref.requirementId,
            owner: ref.owner,
            reason,
            ownerApprovalBlocked: locked,
            openAcceptanceIds: openIds,
            failedAcceptanceIds: failedIds,
            missingAcceptanceIds: missingIds,
          });
        }
      } else {
        const openReqAc = reqAcceptance.filter((a) => a && a.status !== 'passed').map((a) => a.id);
        const passed = req.status === 'completed' && openReqAc.length === 0 && Boolean(req.verifiedBy);
        if (passed) {
          verifiedRefs += 1;
          spanVerified += 1;
        } else {
          unverified.push({
            spanIndex: Number(key),
            refId: ref.refId,
            projectId: ref.projectId,
            requirementId: ref.requirementId,
            owner: ref.owner,
            reason: openReqAc.length ? 'acceptance_open' : 'requirement_incomplete',
            ownerApprovalBlocked: locked,
            openAcceptanceIds: openReqAc,
            failedAcceptanceIds: [],
            missingAcceptanceIds: [],
          });
        }
      }
    }
    bySpan[key] = {
      total: refs.length,
      verified: spanVerified,
      unverified: refs.length - spanVerified,
      complete: refs.length > 0 && spanVerified === refs.length,
    };
  }

  return {
    complete: totalRefs > 0 && unverified.length === 0,
    uid: reconciliation.uid,
    sha256: reconciliation.sha256,
    revision: reconciliation.revision ?? 0,
    spanCount: reconciliation.spanCount ?? spanKeys.length,
    totalRefs,
    verifiedRefs,
    unverifiedCount: unverified.length,
    ownerApprovalBlockedCount,
    bySpan,
    unverified,
  };
}

function findReconciliationForFollowup(intake, item) {
  if (!intake || typeof intake !== 'object' || !item || typeof item !== 'object') return null;
  const uids = new Set();
  if (typeof item.intakeMessageUid === 'string' && MESSAGE_UID.test(item.intakeMessageUid)) {
    uids.add(item.intakeMessageUid);
  }
  if (Array.isArray(item.ownerItems)) {
    for (const oi of item.ownerItems) {
      if (typeof oi?.messageUid === 'string' && MESSAGE_UID.test(oi.messageUid)) uids.add(oi.messageUid);
    }
  }
  for (const uid of uids) {
    const rec = intake[uid]?.reconciliation;
    if (!rec || typeof rec !== 'object') continue;
    if (rec.primaryFollowupId === item.id) return rec;
    const refs = Object.values(rec.spans ?? {}).flat();
    if (refs.some((ref) => ref?.followupId === item.id)) return rec;
  }
  return null;
}

export function reconciliationCoverageGate(intake, item, projectsById = null) {
  const rec = findReconciliationForFollowup(intake, item);
  if (!rec) return { ok: true, reconciliation: null, coverage: null };
  const coverage = evaluateReconciliationCoverage(rec, projectsById);
  return { ok: Boolean(coverage?.complete), reconciliation: rec, coverage };
}

function reconciliationUnverifiedError(item, coverage) {
  return new BridgeError(
    409,
    'reconciliation_unverified',
    `cannot mark follow-up done while ${coverage.unverifiedCount} reconciled intake reference(s) remain unverified`,
    { details: { followupId: item.id, ...coverage } },
  );
}

// Decorate a stored follow-up with live linked Project/Requirement/Session names
// and real-time server-side owner-approval lock state.
export function decorateFollowup(item, { projectsById = null, sessionsById = null, sessionIndex: prebuiltSessionIndex = null, intake = null } = {}) {
  const projects = asMap(projectsById);
  const sessionIndex = prebuiltSessionIndex instanceof Map ? prebuiltSessionIndex : indexSessions(sessionsById);
  const lock = resolveOwnerApprovalLock(item, projects);
  const matchedReconciliation = findReconciliationForFollowup(intake, item);
  const intakeReconciliation = matchedReconciliation
    ? evaluateReconciliationCoverage(matchedReconciliation, projects)
    : null;

  const projectId = item.target?.projectId ?? item.trigger?.projectId ?? null;
  const project = projectId ? projects.get(projectId) ?? null : null;
  const targetProject = item.target?.projectId ? projects.get(item.target.projectId) ?? null : null;
  const targetRequirement = targetProject && item.target?.requirementId
    ? projectRequirements(targetProject).find((row) => row.id === item.target.requirementId) ?? null
    : null;

  const linkedSessionNames = (item.trigger?.sessionIds ?? []).map((id) => {
    const found = sessionIndex.get(id) ?? sessionIndex.get(id.toLowerCase()) ?? null;
    return found?.name ? `${found.name}` : id;
  });

  const triggerProject = item.trigger?.projectId ? projects.get(item.trigger.projectId) ?? null : null;
  const triggerReqById = triggerProject
    ? new Map(projectRequirements(triggerProject).map((row) => [row.id, row.title]))
    : new Map();
  const linkedRequirementTitles = (item.trigger?.requirementIds ?? []).map((id) => triggerReqById.get(id) ?? id);

  const linkedSessionRecord = item.linkedSessionId
    ? (sessionIndex.get(item.linkedSessionId) ?? sessionIndex.get(String(item.linkedSessionId).toLowerCase()) ?? null)
    : null;
  const effectiveAttention = deriveAttentionLevel({ ...item, ownerApprovalBlocked: lock.blocked });
  const effectiveDelivery = item.completionDelivery ?? (item.ownerReply?.kind === 'quiet' ? 'quiet' : null);
  const needsOwnerAttention = effectiveAttention !== 'none' || effectiveDelivery === 'excerpt';

  return {
    ...item,
    kind: itemKind(item),
    reportState: deriveReportState(item),
    completionDelivery: effectiveDelivery,
    attentionLevel: effectiveAttention,
    needsOwnerAttention,
    ownerReply: item.ownerReply ?? null,
    pendingReport: item.pendingReport ?? null,
    promise: item.promise ?? null,
    work: item.work ?? null,
    summary: item.summary ?? null,
    completionSummary: item.completionSummary ?? null,
    verifiedArtifacts: Array.isArray(item.verifiedArtifacts) ? item.verifiedArtifacts : [],
    ownerItems: Array.isArray(item.ownerItems) ? item.ownerItems : [],
    ownerItemChecks: Array.isArray(item.ownerItemChecks) ? item.ownerItemChecks : [],
    linkedSessionId: item.linkedSessionId ?? null,
    linkedSessionIds: mergeLinkedSessionIds(item.linkedSessionIds, item.linkedSessionId),
    linkedRequestId: item.linkedRequestId ?? null,
    linkedSessionName: linkedSessionRecord?.name ?? null,
    linkedSessionPhase: linkedSessionRecord?.phase ?? null,
    linkedSessionUpdatedAt: linkedSessionRecord?.sourceUpdatedAt ?? linkedSessionRecord?.updatedAt ?? null,
    linkedModel: item.linkedModel ?? null,
    linkedEffort: item.linkedEffort ?? null,
    reportedDoneAt: item.reportedDoneAt ?? null,
    reportedDoneBy: item.reportedDoneBy ?? null,
    ownerConfirmedAt: item.ownerConfirmedAt ?? null,
    ownerConfirmedBy: item.ownerConfirmedBy ?? null,
    reopenNote: item.reopenNote ?? null,
    reopenedAt: item.reopenedAt ?? null,
    ownerApprovalBlocked: lock.blocked,
    ownerApprovalLockSource: lock.source,
    ownerApprovalReason: lock.reason,
    linkedProjectName: project?.name ?? null,
    linkedRequirementTitle: targetRequirement?.title ?? (linkedRequirementTitles[0] ?? null),
    linkedRequirementTitles,
    linkedSessionNames,
    ...(intakeReconciliation ? { intakeReconciliation } : {}),
  };
}

export function buildAllStaffHandoffMessage(item, { ownerConfirmed = false, reopenNote = null } = {}) {
  if (reopenNote) {
    const lines = [
      `【依頼一覧からの追加修正・差し戻し】${item.title}`,
      `追加指示: ${reopenNote}`,
      `元の依頼: ${item.summary ?? item.instruction}`,
    ];
    return lines.join('\n');
  }
  const lines = [
    `【依頼一覧からの実行指示】${item.title}`,
    `内容: ${item.instruction}`,
  ];
  if (item.trigger?.conditionText) {
    lines.push(`待機条件: ${item.trigger.conditionText}`);
  }
  if (item.target?.assignTo && item.target.assignTo !== 'laa-monet') {
    lines.push(`担当候補: ${item.target.assignTo}`);
  }
  if (ownerConfirmed) {
    lines.push('確認: 社長確認のうえAll Staffへ引き渡し');
  }
  return lines.join('\n');
}

export function compactFollowupProjection(item) {
  const effectiveAttention = deriveAttentionLevel(item);
  const effectiveDelivery = item.completionDelivery ?? (item.ownerReply?.kind === 'quiet' ? 'quiet' : null);
  return {
    id: item.id,
    title: item.title,
    status: item.status,
    kind: itemKind(item),
    reportState: deriveReportState(item),
    completionDelivery: effectiveDelivery,
    attentionLevel: effectiveAttention,
    needsOwnerAttention: effectiveAttention !== 'none' || effectiveDelivery === 'excerpt',
    linkedSessionId: item.linkedSessionId ?? null,
    linkedSessionIds: mergeLinkedSessionIds(item.linkedSessionIds, item.linkedSessionId),
    ownerReply: item.ownerReply ?? null,
    work: item.work ?? null,
    ownerItems: Array.isArray(item.ownerItems) ? item.ownerItems : [],
  };
}

export function createAllStaffFollowupStore({
  file,
  now = () => Date.now(),
  replyResolver = null,
  maxItems = MAX_ITEMS,
  maxActiveItems = MAX_ACTIVE_ITEMS,
  archiveFile = null,
}) {
  const state = createStateFile({
    file,
    schema: FOLLOWUP_SCHEMA,
    initial: () => ({ items: [] }),
  });

  const effectiveArchiveFile = archiveFile !== null
    ? archiveFile
    : (typeof file === 'string' && file ? join(dirname(file), 'all-staff-followups-archive.jsonl') : null);
  const resolveReply = typeof replyResolver === 'function' ? replyResolver : createHermesReplyResolver();

  function archiveOrderKey(item) {
    return String(item?.completedAt ?? item?.cancelledAt ?? item?.updatedAt ?? item?.createdAt ?? '');
  }

  // Keep the hot store bounded by losslessly archiving oldest closed history items
  // (`completed` / `cancelled`) to a sibling JSONL file when inserting `needed` active items.
  // Only refuse with 409 `followup_limit_reached` when active items themselves exceed `maxActiveItems`.
  function ensureCapacity(doc, needed, { throwOnCap = true } = {}) {
    doc.items ??= [];
    const activeCount = doc.items.filter((item) => ACTIVE_FOLLOWUP_STATUSES.includes(item?.status)).length;
    if (activeCount + needed > maxActiveItems) {
      if (!throwOnCap) return { ok: false, archived: 0 };
      throw conflict('followup_limit_reached', `at most ${maxActiveItems} active follow-up items may be stored`);
    }
    const hotTarget = Math.max(maxItems, activeCount + needed);
    const excess = (doc.items.length + needed) - hotTarget;
    if (excess <= 0) return { ok: true, archived: 0 };

    const historyIndices = [];
    for (let i = 0; i < doc.items.length; i += 1) {
      if (HISTORY_FOLLOWUP_STATUSES.includes(doc.items[i]?.status)) {
        historyIndices.push(i);
      }
    }
    historyIndices.sort((a, b) => (
      archiveOrderKey(doc.items[a]).localeCompare(archiveOrderKey(doc.items[b]))
      || String(doc.items[a]?.id ?? '').localeCompare(String(doc.items[b]?.id ?? ''))
    ));
    const toArchive = historyIndices.slice(0, excess);
    if (toArchive.length === 0) return { ok: true, archived: 0 };

    const archivedAt = new Date(now()).toISOString();
    const payload = toArchive
      .map((idx) => `${JSON.stringify({ archivedAt, item: doc.items[idx] })}\n`)
      .join('');
    if (effectiveArchiveFile) {
      mkdirSync(dirname(effectiveArchiveFile), { recursive: true, mode: 0o700 });
      appendFileSync(effectiveArchiveFile, payload, { encoding: 'utf8', mode: 0o600 });
    }
    const removed = new Set(toArchive);
    doc.items = doc.items.filter((_, idx) => !removed.has(idx));
    return { ok: true, archived: toArchive.length };
  }

  function readItems() {
    const doc = state.readView();
    return Array.isArray(doc.items) ? doc.items : [];
  }

  function ownerReplyMissing(item) {
    return conflict(
      'owner_reply_missing',
      'an owner-facing reply record (pass --reply-key, --reply-uid, --reply-turn, or bind via followups reply) or --quiet for routine request completions is required before marking done',
      { details: { followupId: item?.id ?? null, replyFloor: new Date(computeReplyFloorMs(item)).toISOString() } },
    );
  }

  function resolveAndBuildOwnerReply(current, replySpec, { callerKind, iso }) {
    if (!replySpec || typeof replySpec !== 'object') return null;
    const noteKey = typeof replySpec.noteKey === 'string' && replySpec.noteKey.trim() ? replySpec.noteKey.trim() : null;
    const messageUid = typeof replySpec.messageUid === 'string' && replySpec.messageUid.trim() ? replySpec.messageUid.trim() : null;
    if (!noteKey && !messageUid) {
      throw badRequest('payload_invalid', 'reply requires noteKey, messageUid, or turn=true');
    }
    const resolved = resolveReply({ noteKey, messageUid });
    if (!resolved || !resolved.at) {
      throw conflict(
        'owner_reply_unverified',
        'owner-facing reply could not be verified in All Staff conversation history',
        { details: { followupId: current.id, noteKey, messageUid } },
      );
    }
    const replyMs = Date.parse(resolved.at);
    const floorMs = computeReplyFloorMs(current);
    if (!Number.isFinite(replyMs) || replyMs < floorMs) {
      throw conflict(
        'owner_reply_stale',
        'verified reply predates item creation, reopen, or latest verified work',
        {
          details: {
            followupId: current.id,
            replyAt: resolved.at,
            replyFloor: new Date(floorMs).toISOString(),
          },
        },
      );
    }
    return {
      kind: resolved.kind ?? (noteKey ? 'note' : 'turn'),
      messageUid: resolved.messageUid ?? messageUid ?? null,
      noteKey: resolved.noteKey ?? noteKey ?? null,
      at: new Date(replyMs).toISOString(),
      recordedAt: iso,
      recordedBy: callerKind,
    };
  }

  return {
    file,
    now,
    all() {
      return structuredClone(readItems());
    },
    allView() {
      return readItems();
    },
    list({ statuses = null } = {}) {
      const view = readItems();
      const filtered = (!statuses || statuses.size === 0)
        ? view
        : view.filter((item) => statuses.has(item.status));
      return structuredClone(filtered);
    },
    debt({ dueOnly = false } = {}) {
      const doc = state.readView();
      const raw = doc.debt && typeof doc.debt === 'object' ? doc.debt : { computedAt: null, total: 0, dueCount: 0, entries: [] };
      const entries = Array.isArray(raw.entries) ? raw.entries : [];
      const filtered = dueOnly ? entries.filter((entry) => entry.due) : entries;
      return structuredClone({
        computedAt: raw.computedAt ?? null,
        total: typeof raw.total === 'number' ? raw.total : entries.length,
        dueCount: typeof raw.dueCount === 'number' ? raw.dueCount : entries.filter((e) => e.due).length,
        entries: filtered,
      });
    },
    counts() {
      const doc = state.readView();
      return computeFollowupCounts(Array.isArray(doc.items) ? doc.items : [], { debt: doc.debt ?? null });
    },
    get(id) {
      const found = readItems().find((item) => item.id === id);
      return found ? structuredClone(found) : null;
    },
    create(body, { defaultSource = 'owner', callerKind = null, projectsById = null } = {}) {
      if (!body || typeof body !== 'object' || Array.isArray(body)) {
        throw badRequest('payload_invalid', 'request body must be an object');
      }
      const allowed = [
        'title',
        'summary',
        'instruction',
        'source',
        'kind',
        'trigger',
        'target',
        'status',
        'requiresOwnerApproval',
        'completionSummary',
        'verifiedArtifacts',
        'linkedSessionId',
        'linkedRequestId',
        'linkedModel',
        'linkedEffort',
        'ownerItems',
        'attentionLevel',
      ];
      const unknown = Object.keys(body).filter((key) => !allowed.includes(key));
      if (unknown.length) {
        throw badRequest('payload_invalid', `unexpected fields: ${unknown.join(', ')}`);
      }
      const title = cleanSingleLine(body.title, 'title', MAX_TITLE_CHARS);
      const summary = cleanSingleLine(body.summary, 'summary', MAX_SUMMARY_CHARS, { optional: true });
      const instruction = cleanMultiLine(body.instruction, 'instruction', MAX_INSTRUCTION_BYTES);
      const source = body.source === undefined ? defaultSource : body.source;
      if (!FOLLOWUP_SOURCES.includes(source)) {
        throw badRequest('payload_invalid', 'source must be owner or monet');
      }
      const kind = body.kind === undefined ? 'request' : body.kind;
      if (!FOLLOWUP_KINDS.includes(kind)) {
        throw badRequest('payload_invalid', `kind must be one of: ${FOLLOWUP_KINDS.join(', ')}`);
      }
      const trigger = normalizeTrigger(body.trigger);
      const target = normalizeTarget(body.target);
      const status = body.status === undefined ? 'waiting' : body.status;
      if (!CREATE_FOLLOWUP_STATUSES.includes(status)) {
        throw badRequest('payload_invalid', `initial status must be one of: ${CREATE_FOLLOWUP_STATUSES.join(', ')}`);
      }
      if (body.requiresOwnerApproval !== undefined && typeof body.requiresOwnerApproval !== 'boolean') {
        throw badRequest('payload_invalid', 'requiresOwnerApproval must be a boolean');
      }
      const completionSummary = cleanMultiLine(body.completionSummary, 'completionSummary', MAX_COMPLETION_SUMMARY_BYTES, { optional: true });
      const verifiedArtifacts = normalizeArtifacts(body.verifiedArtifacts);
      const linkedSessionId = normalizeOptionalSessionId(body.linkedSessionId, 'linkedSessionId');
      const linkedRequestId = cleanSingleLine(body.linkedRequestId, 'linkedRequestId', MAX_REQUEST_ID_CHARS, { optional: true });
      const linkedModel = cleanSingleLine(body.linkedModel, 'linkedModel', MAX_MODEL_CHARS, { optional: true });
      const linkedEffort = cleanSingleLine(body.linkedEffort, 'linkedEffort', MAX_EFFORT_CHARS, { optional: true });
      const ownerItems = normalizeOwnerItems(body.ownerItems);
      const attentionLevel = normalizeOptionalAttentionLevel(body.attentionLevel) ?? 'none';
      const effectiveCaller = callerKind ?? source;
      if (ownerItems.length && status === 'completed_pending_owner') {
        throw ownerItemsUnverified({ id: null, ownerItems }, { missing: ownerItems.map((o, i) => ({ index: i + 1, text: o.text })) });
      }
      if (status === 'completed_pending_owner' && effectiveCaller !== 'owner') {
        throw ownerReplyMissing({ id: null, createdAt: new Date(now()).toISOString() });
      }
      const iso = new Date(now()).toISOString();
      const draft = {
        id: newFollowupId(),
        kind,
        title,
        summary,
        instruction,
        source,
        createdAt: iso,
        updatedAt: iso,
        trigger,
        target,
        status,
        requiresOwnerApproval: body.requiresOwnerApproval === true,
        readyAt: status === 'ready' ? iso : null,
        triggeredAt: status === 'in_progress' ? iso : null,
        triggeredBy: status === 'in_progress' ? source : null,
        completionSummary,
        verifiedArtifacts,
        linkedSessionId,
        linkedSessionIds: mergeLinkedSessionIds([], linkedSessionId),
        linkedRequestId,
        linkedModel,
        linkedEffort,
        ownerItems,
        ownerItemChecks: [],
        ownerReply: null,
        pendingReport: null,
        promise: null,
        work: null,
        completionDelivery: null,
        attentionLevel,
        reportedDoneAt: status === 'completed_pending_owner' ? iso : null,
        reportedDoneBy: status === 'completed_pending_owner' ? source : null,
        ownerConfirmedAt: null,
        ownerConfirmedBy: null,
        reopenNote: null,
        reopenedAt: null,
        completedAt: null,
        cancelledAt: null,
        triggerReason: null,
      };
      // If linked requirement is owner-approval locked, keep requiresOwnerApproval reflected accurately.
      const lock = resolveOwnerApprovalLock(draft, projectsById);
      if (lock.blocked && lock.source === 'requirement_lock') {
        draft.requiresOwnerApproval = true;
      }

      return state.mutate((doc) => {
        ensureCapacity(doc, 1);
        doc.items.push(draft);
        return structuredClone(draft);
      });
    },
    update(id, body, { callerKind = 'owner', projectsById = null } = {}) {
      if (!FOLLOWUP_ID.test(id ?? '')) throw notFound('follow-up item not found');
      if (!body || typeof body !== 'object' || Array.isArray(body)) {
        throw badRequest('payload_invalid', 'request body must be an object');
      }
      const allowed = [
        'title',
        'summary',
        'instruction',
        'kind',
        'trigger',
        'target',
        'status',
        'requiresOwnerApproval',
        'triggerReason',
        'completionSummary',
        'verifiedArtifacts',
        'linkedSessionId',
        'linkedRequestId',
        'linkedModel',
        'linkedEffort',
        'attentionLevel',
      ];
      const keys = Object.keys(body);
      if (keys.length === 0 || keys.some((key) => !allowed.includes(key))) {
        throw badRequest('payload_invalid', `expected fields: ${allowed.join(', ')}`);
      }
      return state.mutate((doc) => {
        doc.items ??= [];
        const index = doc.items.findIndex((item) => item.id === id);
        if (index === -1) throw notFound('follow-up item not found');
        const current = doc.items[index];
        const next = structuredClone(current);
        const iso = new Date(now()).toISOString();

        if (body.title !== undefined) next.title = cleanSingleLine(body.title, 'title', MAX_TITLE_CHARS);
        if (body.summary !== undefined) next.summary = cleanSingleLine(body.summary, 'summary', MAX_SUMMARY_CHARS, { optional: true });
        if (body.instruction !== undefined) next.instruction = cleanMultiLine(body.instruction, 'instruction', MAX_INSTRUCTION_BYTES);
        if (body.kind !== undefined) {
          if (!FOLLOWUP_KINDS.includes(body.kind)) {
            throw badRequest('payload_invalid', `kind must be one of: ${FOLLOWUP_KINDS.join(', ')}`);
          }
          const currentKind = itemKind(current);
          if (body.kind !== currentKind) {
            if (currentKind === 'question' && body.kind === 'request') {
              const texts = [
                next.instruction,
                ...(Array.isArray(next.ownerItems) ? next.ownerItems.map((oi) => oi?.text ?? '') : []),
              ];
              if (texts.some((t) => isQuestion(t))) {
                throw conflict('question_needs_answer', 'cannot reclassify an actual question as request');
              }
              next.kind = 'request';
            } else {
              throw badRequest('payload_invalid', 'kind can only reclassify a non-question misclassified as question -> request');
            }
          }
        }
        if (body.trigger !== undefined) next.trigger = normalizeTrigger(body.trigger);
        if (body.target !== undefined) next.target = normalizeTarget(body.target);
        if (body.triggerReason !== undefined) {
          next.triggerReason = cleanSingleLine(body.triggerReason, 'triggerReason', MAX_CONDITION_CHARS, { optional: true });
        }
        if (body.completionSummary !== undefined) {
          next.completionSummary = cleanMultiLine(body.completionSummary, 'completionSummary', MAX_COMPLETION_SUMMARY_BYTES, { optional: true });
        }
        if (body.verifiedArtifacts !== undefined) {
          next.verifiedArtifacts = normalizeArtifacts(body.verifiedArtifacts);
        }
        if (body.linkedSessionId !== undefined) {
          const prevLinked = next.linkedSessionId ?? null;
          next.linkedSessionId = normalizeOptionalSessionId(body.linkedSessionId, 'linkedSessionId');
          next.linkedSessionIds = mergeLinkedSessionIds(next.linkedSessionIds, prevLinked, next.linkedSessionId);
          if (next.defectLoop && next.linkedSessionId && !next.defectLoop.remediationSessionId) {
            next.defectLoop = { ...next.defectLoop, remediationSessionId: next.linkedSessionId };
          }
        }
        if (body.linkedRequestId !== undefined) {
          next.linkedRequestId = cleanSingleLine(body.linkedRequestId, 'linkedRequestId', MAX_REQUEST_ID_CHARS, { optional: true });
        }
        if (body.linkedModel !== undefined) {
          next.linkedModel = cleanSingleLine(body.linkedModel, 'linkedModel', MAX_MODEL_CHARS, { optional: true });
        }
        if (body.linkedEffort !== undefined) {
          next.linkedEffort = cleanSingleLine(body.linkedEffort, 'linkedEffort', MAX_EFFORT_CHARS, { optional: true });
        }
        if (body.attentionLevel !== undefined) {
          next.attentionLevel = normalizeOptionalAttentionLevel(body.attentionLevel) ?? 'none';
        }

        if (body.requiresOwnerApproval !== undefined) {
          if (typeof body.requiresOwnerApproval !== 'boolean') {
            throw badRequest('payload_invalid', 'requiresOwnerApproval must be a boolean');
          }
          if (callerKind !== 'owner' && current.requiresOwnerApproval === true && body.requiresOwnerApproval === false) {
            throw new BridgeError(
              403,
              'owner_approval_unlock_forbidden',
              'only the owner may clear requiresOwnerApproval on a locked follow-up item',
            );
          }
          next.requiresOwnerApproval = body.requiresOwnerApproval;
        }

        const lock = resolveOwnerApprovalLock(next, projectsById);
        if (lock.blocked && lock.source === 'requirement_lock' && body.requiresOwnerApproval === false) {
          throw new BridgeError(
            403,
            'owner_approval_unlock_forbidden',
            'cannot clear approval lock while the target Project requirement is still locked for owner approval',
          );
        }

        if (body.status !== undefined) {
          if (!FOLLOWUP_STATUSES.includes(body.status)) {
            throw badRequest('payload_invalid', `status must be one of: ${FOLLOWUP_STATUSES.join(', ')}`);
          }
          if ((body.status === 'triggered' || body.status === 'in_progress') && lock.blocked && callerKind !== 'owner') {
            throw new BridgeError(
              403,
              'owner_approval_required',
              'locked follow-up item cannot be triggered automatically without explicit owner confirmation',
              { details: { followupId: current.id, lock } },
            );
          }
          if (body.status === 'completed' && callerKind !== 'owner') {
            throw new BridgeError(
              403,
              'owner_confirmation_required',
              'only the owner may confirm final completion; report work done via report-done (completed_pending_owner)',
              { details: { followupId: current.id } },
            );
          }
          if (body.status === 'completed_pending_owner' && callerKind !== 'owner' && current.status !== 'completed_pending_owner') {
            const gate = ownerItemsGate(current, Array.isArray(current.ownerItemChecks) ? current.ownerItemChecks : []);
            if (!gate.ok) throw ownerItemsUnverified(current, gate);
            const recGate = reconciliationCoverageGate(doc.intake, current, projectsById);
            if (!recGate.ok) throw reconciliationUnverifiedError(current, recGate.coverage);
            if (!hasValidOwnerReply(current)) throw ownerReplyMissing(current);
          }
          next.status = body.status;
          if (body.status === 'ready' && !next.readyAt) next.readyAt = iso;
          if (body.status === 'triggered' || body.status === 'in_progress') {
            next.triggeredAt = next.triggeredAt ?? iso;
            next.triggeredBy = next.triggeredBy ?? callerKind;
          }
          if (body.status === 'completed_pending_owner') {
            next.reportedDoneAt = iso;
            next.reportedDoneBy = callerKind;
          }
          if (body.status === 'completed') {
            next.completedAt = iso;
            next.ownerConfirmedAt = next.ownerConfirmedAt ?? iso;
            next.ownerConfirmedBy = next.ownerConfirmedBy ?? callerKind;
          }
          if (body.status === 'cancelled') next.cancelledAt = iso;
        }

        next.updatedAt = iso;
        doc.items[index] = next;
        return structuredClone(next);
      });
    },
    recordReply(id, {
      noteKey = null,
      messageUid = null,
      turn = false,
      afterRowId = null,
      callerKind = 'monet',
    } = {}) {
      if (!FOLLOWUP_ID.test(id ?? '')) throw notFound('follow-up item not found');
      if (!turn && !noteKey && !messageUid) {
        throw badRequest('payload_invalid', 'recordReply requires noteKey, messageUid, or turn=true');
      }
      return state.mutate((doc) => {
        doc.items ??= [];
        const index = doc.items.findIndex((item) => item.id === id);
        if (index === -1) throw notFound('follow-up item not found');
        const current = doc.items[index];
        if (current.status === 'cancelled') {
          throw conflict('followup_closed', 'cannot record reply on a cancelled item');
        }
        const iso = new Date(now()).toISOString();
        if (turn) {
          const next = {
            ...current,
            pendingReport: {
              afterRowId: Number.isInteger(afterRowId) ? afterRowId : 0,
              claimedAt: iso,
              by: callerKind,
            },
            updatedAt: iso,
          };
          doc.items[index] = next;
          return structuredClone(next);
        }
        const ownerReply = resolveAndBuildOwnerReply(current, { noteKey, messageUid }, { callerKind, iso });
        const kind = itemKind(current);
        const closesByReply = (kind === 'question' || kind === 'promise')
          && ['waiting', 'ready', 'in_progress', 'triggered'].includes(current.status);
        const next = {
          ...current,
          ownerReply,
          pendingReport: null,
          ...(closesByReply ? {
            status: 'completed',
            completedAt: iso,
            completedBy: 'reply',
            ownerConfirmedAt: null,
          } : {}),
          updatedAt: iso,
        };
        doc.items[index] = next;
        return structuredClone(next);
      });
    },
    reportDone(id, {
      completionSummary,
      verifiedArtifacts = null,
      linkedSessionId = undefined,
      linkedRequestId = undefined,
      itemChecks = null,
      reply = null,
      quiet = false,
      completionDelivery = undefined,
      attentionLevel = undefined,
      surfaceProof = null,
      antiRecurrenceRule = null,
      regressionTest = null,
      independentVerifiedBy = null,
      callerKind = 'monet',
      projectsById = null,
    } = {}) {
      if (!FOLLOWUP_ID.test(id ?? '')) throw notFound('follow-up item not found');
      if (typeof quiet !== 'boolean') throw badRequest('payload_invalid', 'quiet must be a boolean');
      const cleanDelivery = completionDelivery !== undefined
        ? normalizeOptionalCompletionDelivery(completionDelivery)
        : null;
      const cleanAttention = attentionLevel !== undefined
        ? normalizeOptionalAttentionLevel(attentionLevel)
        : null;
      const hasChatReplySpec = Boolean(reply && (reply.noteKey || reply.messageUid || reply.turn === true));
      const isQuiet = quiet === true || cleanDelivery === 'quiet' || reply?.quiet === true;
      if (isQuiet && (hasChatReplySpec || cleanDelivery === 'excerpt')) {
        throw badRequest('payload_invalid', 'quiet completion cannot be combined with an All Staff chat reply or excerpt delivery');
      }
      const cleanChecks = normalizeItemChecks(itemChecks);
      const cleanSummary = cleanMultiLine(completionSummary, 'completionSummary', MAX_COMPLETION_SUMMARY_BYTES);
      const cleanArtifacts = verifiedArtifacts !== null && verifiedArtifacts !== undefined
        ? normalizeArtifacts(verifiedArtifacts)
        : null;
      const cleanSession = linkedSessionId !== undefined
        ? normalizeOptionalSessionId(linkedSessionId, 'linkedSessionId')
        : undefined;
      const cleanRequest = linkedRequestId !== undefined
        ? cleanSingleLine(linkedRequestId, 'linkedRequestId', MAX_REQUEST_ID_CHARS, { optional: true })
        : undefined;
      return state.mutate((doc) => {
        doc.items ??= [];
        const index = doc.items.findIndex((item) => item.id === id);
        if (index === -1) throw notFound('follow-up item not found');
        const current = doc.items[index];
        if (current.status === 'cancelled') {
          throw conflict('followup_closed', 'cannot report done on a cancelled item');
        }
        if (current.status === 'completed' && current.ownerConfirmedAt) {
          throw conflict('followup_closed', 'item is already confirmed complete by the owner');
        }
        // I2: check ownerItemsGate first — strictly enforced for BOTH quiet and excerpted completions.
        const gate = ownerItemsGate(current, cleanChecks);
        if (!gate.ok) throw ownerItemsUnverified(current, gate);
        const nextArtifacts = cleanArtifacts ?? (Array.isArray(current.verifiedArtifacts) ? current.verifiedArtifacts : []);
        const nextSurfaceProof = Array.isArray(surfaceProof)
          ? surfaceProof
          : (Array.isArray(current.surfaceProof) ? current.surfaceProof : []);
        const nextDefectLoop = current.defectLoop
          ? {
            ...current.defectLoop,
            ...(!current.defectLoop.remediationSessionId && (cleanSession ?? current.linkedSessionId)
              ? { remediationSessionId: cleanSession ?? current.linkedSessionId }
              : {}),
            ...(antiRecurrenceRule ? { antiRecurrenceRule } : {}),
            ...(regressionTest ? { regressionTest } : {}),
            ...(independentVerifiedBy ? { independentVerifiedBy } : {}),
          }
          : null;
        if (callerKind !== 'owner') {
          const recGate = reconciliationCoverageGate(doc.intake, current, projectsById);
          if (!recGate.ok) throw reconciliationUnverifiedError(current, recGate.coverage);
          const surfaceEval = evaluateSurfaceTruth({
            originalTexts: [
              current.title,
              current.instruction,
              ...(Array.isArray(current.ownerItems) ? current.ownerItems.map((oi) => oi?.text) : []),
            ],
            evidenceTexts: [
              cleanSummary,
              ...nextArtifacts,
              ...cleanChecks.map((c) => c?.evidence),
            ],
            surfaceProof: nextSurfaceProof,
          });
          if (!surfaceEval.ok) {
            throw new BridgeError(422, 'surface_truth_mismatch', formatSurfaceTruthError(surfaceEval), {
              details: { followupId: current.id, surfaceTruth: surfaceEval },
            });
          }
          const isReconciledUmbrella = Boolean(
            current.intakeMessageUid && doc.intake?.[current.intakeMessageUid]?.reconciliation,
          );
          if (nextDefectLoop?.isOwnerCorrection === true && !isReconciledUmbrella) {
            const hasPrevention = Boolean(
              (typeof nextDefectLoop.antiRecurrenceRule === 'string' && nextDefectLoop.antiRecurrenceRule.trim())
              || (typeof nextDefectLoop.regressionTest === 'string' && nextDefectLoop.regressionTest.trim()),
            );
            const hasIndependentVerify = Boolean(
              (typeof nextDefectLoop.independentVerifiedBy === 'string' && nextDefectLoop.independentVerifiedBy.trim())
              || nextSurfaceProof.some((p) => p?.verifiedBy === 'reviewer' || p?.verifiedBy === 'code:laa-verify'),
            );
            if (!hasPrevention || !hasIndependentVerify) {
              throw new BridgeError(
                422,
                !hasPrevention ? 'defect_loop_prevention_required' : 'defect_loop_independent_verify_required',
                !hasPrevention
                  ? 'owner-correction item cannot close without an antiRecurrenceRule or regressionTest'
                  : 'owner-correction item cannot close until independent verification passes',
                { details: { followupId: current.id, defectLoop: nextDefectLoop } },
              );
            }
          }
        }

        const iso = new Date(now()).toISOString();
        const nextLinkedSession = cleanSession !== undefined ? cleanSession : (current.linkedSessionId ?? null);
        const mergedSessions = mergeLinkedSessionIds(current.linkedSessionIds, current.linkedSessionId, nextLinkedSession);
        const storedChecks = cleanChecks.map((check) => ({
          ...check,
          text: current.ownerItems?.[check.index - 1]?.text ?? null,
          checkedAt: iso,
          checkedBy: callerKind,
        }));

        // Deferred turn-bound report (--reply-turn): store pendingReport, keep active until sweep binds settled reply.
        if (reply && reply.turn === true) {
          const next = {
            ...current,
            completionSummary: cleanSummary,
            ownerItemChecks: storedChecks,
            verifiedArtifacts: nextArtifacts,
            linkedSessionId: nextLinkedSession,
            linkedSessionIds: mergedSessions,
            linkedRequestId: cleanRequest !== undefined ? cleanRequest : (current.linkedRequestId ?? null),
            ...(cleanAttention !== null ? { attentionLevel: cleanAttention } : {}),
            pendingReport: {
              afterRowId: Number.isInteger(reply.afterRowId) ? reply.afterRowId : 0,
              claimedAt: iso,
              by: callerKind,
              completionSummary: cleanSummary,
              itemChecks: cleanChecks,
              verifiedArtifacts: nextArtifacts,
              ...(cleanAttention !== null ? { attentionLevel: cleanAttention } : {}),
            },
            updatedAt: iso,
          };
          doc.items[index] = next;
          return structuredClone(next);
        }

        const kind = itemKind(current);
        const isQuestionOrPromise = kind === 'question' || kind === 'promise';

        // Path A (Ada & Merlin 2026-12-05): quiet completion is permitted ONLY for `kind: 'request'`
        // after passing ownerItemsGate above. Questions and report-later promises still require an All Staff chat answer.
        let boundReply = current.ownerReply ?? null;
        let resolvedDelivery = cleanDelivery;
        if (isQuiet) {
          if (isQuestionOrPromise) {
            throw conflict(
              'owner_reply_missing',
              'questions and report-later promises require an All Staff chat answer and cannot be closed with --quiet',
              { details: { followupId: current.id, kind } },
            );
          }
          boundReply = {
            kind: 'quiet',
            channel: 'followups_list',
            messageUid: null,
            noteKey: null,
            at: iso,
            recordedAt: iso,
            recordedBy: callerKind,
          };
          resolvedDelivery = 'quiet';
        } else {
          // I1: return gate requires a valid owner-facing reply record (either supplied now or previously bound).
          if (reply && (reply.noteKey || reply.messageUid)) {
            boundReply = resolveAndBuildOwnerReply(current, reply, { callerKind, iso });
          }
          const candidate = { ...current, ownerReply: boundReply };
          if (callerKind !== 'owner' && !hasValidOwnerReply(candidate)) {
            throw ownerReplyMissing(current);
          }
          resolvedDelivery = cleanDelivery ?? (boundReply?.kind === 'quiet' ? 'quiet' : 'excerpt');
        }

        const nextAttention = cleanAttention ?? (
          resolvedDelivery === 'quiet' && current.attentionLevel === 'residual' ? 'none' : (current.attentionLevel ?? 'none')
        );
        const next = {
          ...current,
          status: isQuestionOrPromise ? 'completed' : 'completed_pending_owner',
          completionSummary: cleanSummary,
          completionDelivery: resolvedDelivery,
          attentionLevel: nextAttention,
          ownerItemChecks: storedChecks,
          verifiedArtifacts: nextArtifacts,
          ...(nextSurfaceProof.length ? { surfaceProof: nextSurfaceProof } : {}),
          ...(nextDefectLoop ? { defectLoop: nextDefectLoop } : {}),
          linkedSessionId: nextLinkedSession,
          linkedSessionIds: mergedSessions,
          linkedRequestId: cleanRequest !== undefined ? cleanRequest : (current.linkedRequestId ?? null),
          ownerReply: boundReply,
          pendingReport: null,
          reportedDoneAt: iso,
          reportedDoneBy: callerKind,
          ...(isQuestionOrPromise ? { completedAt: iso, completedBy: 'reply', ownerConfirmedAt: null } : {}),
          updatedAt: iso,
        };
        doc.items[index] = next;
        return structuredClone(next);
      });
    },
    confirm(id, { callerKind = 'owner', confirmedBy = null } = {}) {
      if (!FOLLOWUP_ID.test(id ?? '')) throw notFound('follow-up item not found');
      if (callerKind !== 'owner') {
        throw new BridgeError(
          403,
          'owner_confirmation_required',
          'only the owner may confirm final completion of an All Staff request',
        );
      }
      return state.mutate((doc) => {
        doc.items ??= [];
        const index = doc.items.findIndex((item) => item.id === id);
        if (index === -1) throw notFound('follow-up item not found');
        const current = doc.items[index];
        if (current.status === 'cancelled') {
          throw conflict('followup_closed', 'cannot confirm a cancelled item');
        }
        const iso = new Date(now()).toISOString();
        const ownerReply = current.ownerReply ?? {
          kind: 'owner',
          messageUid: null,
          noteKey: null,
          at: iso,
          recordedAt: iso,
          recordedBy: confirmedBy ?? 'owner',
        };
        const next = {
          ...current,
          status: 'completed',
          ownerReply,
          pendingReport: null,
          completedAt: current.completedAt ?? iso,
          ownerConfirmedAt: iso,
          ownerConfirmedBy: confirmedBy ?? 'owner',
          updatedAt: iso,
        };
        doc.items[index] = next;
        return structuredClone(next);
      });
    },
    confirmBulk({ ids = null, status = null, callerKind = 'owner', confirmedBy = null } = {}) {
      if (callerKind !== 'owner') {
        throw new BridgeError(
          403,
          'owner_confirmation_required',
          'only the owner may confirm final completion of All Staff requests',
        );
      }
      let idSet = null;
      if (ids !== undefined && ids !== null) {
        if (!Array.isArray(ids) || ids.length === 0 || ids.length > 100) {
          throw badRequest('payload_invalid', 'ids must be a non-empty array of at most 100 follow-up IDs');
        }
        idSet = new Set();
        for (const rawId of ids) {
          if (typeof rawId !== 'string' || !FOLLOWUP_ID.test(rawId.trim())) {
            throw badRequest('payload_invalid', `invalid follow-up id in ids: ${rawId}`);
          }
          idSet.add(rawId.trim());
        }
      }
      const targetStatus = status ?? (idSet ? null : 'completed_pending_owner');
      if (targetStatus !== null && targetStatus !== 'completed_pending_owner') {
        throw badRequest('payload_invalid', 'bulk confirm by status only supports completed_pending_owner');
      }
      return state.mutate((doc, { skipWrite }) => {
        doc.items ??= [];
        const iso = new Date(now()).toISOString();
        const confirmedIds = [];
        const updatedItems = [];
        for (let i = 0; i < doc.items.length; i += 1) {
          const current = doc.items[i];
          if (!current || current.status === 'cancelled' || current.status === 'completed') continue;
          if (idSet && !idSet.has(current.id)) continue;
          if (targetStatus && current.status !== targetStatus) continue;
          const ownerReply = current.ownerReply ?? {
            kind: 'owner',
            messageUid: null,
            noteKey: null,
            at: iso,
            recordedAt: iso,
            recordedBy: confirmedBy ?? 'owner',
          };
          const next = {
            ...current,
            status: 'completed',
            ownerReply,
            pendingReport: null,
            completedAt: current.completedAt ?? iso,
            ownerConfirmedAt: iso,
            ownerConfirmedBy: confirmedBy ?? 'owner',
            updatedAt: iso,
          };
          doc.items[i] = next;
          confirmedIds.push(next.id);
          updatedItems.push(structuredClone(next));
        }
        if (confirmedIds.length === 0) skipWrite();
        return { confirmedIds, items: updatedItems };
      });
    },
    reopen(id, { note = null, status = 'in_progress', callerKind = 'owner' } = {}) {
      if (!FOLLOWUP_ID.test(id ?? '')) throw notFound('follow-up item not found');
      if (callerKind !== 'owner') {
        throw new BridgeError(403, 'owner_confirmation_required', 'only the owner may reopen an All Staff request');
      }
      const nextStatus = status === 'ready' || status === 'waiting' ? status : 'in_progress';
      const cleanNote = cleanMultiLine(note, 'note', MAX_COMPLETION_SUMMARY_BYTES, { optional: true });
      return state.mutate((doc) => {
        doc.items ??= [];
        const index = doc.items.findIndex((item) => item.id === id);
        if (index === -1) throw notFound('follow-up item not found');
        const current = doc.items[index];
        const iso = new Date(now()).toISOString();
        const next = {
          ...current,
          status: nextStatus,
          requiresOwnerApproval: false,
          ownerApprovalReason: null,
          ownerConfirmedAt: null,
          ownerConfirmedBy: null,
          completedAt: null,
          completedBy: null,
          ownerReply: null,
          pendingReport: null,
          completionDelivery: null,
          attentionLevel: 'residual',
          reopenNote: cleanNote,
          reopenedAt: iso,
          updatedAt: iso,
        };
        doc.items[index] = next;
        return {
          item: structuredClone(next),
          handoffMessage: buildAllStaffHandoffMessage(next, { reopenNote: cleanNote ?? '追加対応をお願いします' }),
        };
      });
    },
    trigger(id, { callerKind = 'owner', ownerConfirmed = false, reason = null, projectsById = null } = {}) {
      if (!FOLLOWUP_ID.test(id ?? '')) throw notFound('follow-up item not found');
      return state.mutate((doc) => {
        doc.items ??= [];
        const index = doc.items.findIndex((item) => item.id === id);
        if (index === -1) throw notFound('follow-up item not found');
        const current = doc.items[index];
        if (current.status === 'completed' || current.status === 'cancelled' || current.status === 'completed_pending_owner') {
          throw conflict('followup_closed', `cannot trigger follow-up in status ${current.status}`);
        }
        if (callerKind !== 'owner' && (current.status === 'in_progress' || current.status === 'triggered')) {
          throw conflict('followup_already_active', `follow-up ${current.id} is already ${current.status}`);
        }
        const lock = resolveOwnerApprovalLock(current, projectsById);
        if (lock.blocked) {
          if (callerKind !== 'owner' || ownerConfirmed !== true) {
            throw new BridgeError(
              403,
              'owner_approval_required',
              callerKind !== 'owner'
                ? 'cannot auto-start a follow-up item locked for owner approval; notify All Staff for owner confirmation'
                : 'owner confirmation is required to hand a locked follow-up item to All Staff',
              {
                details: {
                  followupId: current.id,
                  title: current.title,
                  requiresOwnerApproval: true,
                  lock,
                },
              },
            );
          }
        }
        const iso = new Date(now()).toISOString();
        const ownerUnlocked = callerKind === 'owner' && ownerConfirmed === true;
        const next = {
          ...current,
          status: 'triggered',
          ...(ownerUnlocked ? {
            requiresOwnerApproval: false,
            ownerApprovalReason: null,
            ownerConfirmedAt: iso,
            ownerConfirmedBy: 'owner',
          } : {}),
          readyAt: current.readyAt ?? iso,
          triggeredAt: iso,
          triggeredBy: callerKind,
          triggerReason: reason ?? current.triggerReason ?? (callerKind === 'owner' ? '社長がAll Staffへ引き渡し' : '待機条件を満たして起動'),
          updatedAt: iso,
        };
        doc.items[index] = next;
        return {
          item: structuredClone(next),
          lock,
          handoffMessage: buildAllStaffHandoffMessage(next, { ownerConfirmed: lock.blocked && ownerConfirmed }),
        };
      });
    },
    intakeState() {
      const doc = state.readView();
      return {
        intake: doc.intake && typeof doc.intake === 'object' && !Array.isArray(doc.intake) ? structuredClone(doc.intake) : {},
        intakeSince: typeof doc.intakeSince === 'string' ? doc.intakeSince : null,
      };
    },
    // Record what happened to every item of one verbatim owner message, atomically:
    // each item gets a new follow-up (one per item; splitting one item into several
    // is allowed, merging items is not), a link to an existing follow-up, or an
    // explicit "none" with a reason. An item left out fails the whole record.
    recordIntake(message, dispositions, {
      callerKind = 'monet',
      status = 'ready',
      linkedSessionId = undefined,
      projectsById = null,
    } = {}) {
      if (!message || !MESSAGE_UID.test(String(message.uid ?? ''))) throw badRequest('payload_invalid', 'a Hermes message uid is required');
      if (!['waiting', 'ready', 'in_progress'].includes(status)) {
        throw badRequest('payload_invalid', 'intake status must be waiting, ready or in_progress');
      }
      const items = splitOwnerItems(message.text);
      if (!Array.isArray(dispositions) || dispositions.length === 0) {
        throw new BridgeError(400, 'intake_items_uncovered', `record every item of the owner message (${items.length} detected)`, {
          details: { messageUid: message.uid, items },
        });
      }
      const byIndex = new Map(items.map((item) => [item.index, []]));
      for (const raw of dispositions) {
        const index = Number(raw?.index);
        if (!byIndex.has(index)) throw badRequest('payload_invalid', `item ${raw?.index} does not exist (detected 1-${items.length})`);
        const action = String(raw?.action ?? '');
        if (!INTAKE_ACTIONS.includes(action)) throw badRequest('payload_invalid', `item action must be one of: ${INTAKE_ACTIONS.join(', ')}`);
        const entry = { index, action };
        if (action === 'new' || action === 'ask') {
          entry.title = cleanSingleLine(raw.title, 'title', MAX_TITLE_CHARS, { optional: true });
        } else if (action === 'link') {
          if (!FOLLOWUP_ID.test(String(raw.followupId ?? ''))) throw badRequest('payload_invalid', `item ${index}: link needs a fup_... ID`);
          entry.followupId = raw.followupId;
        } else if (action === 'answer') {
          // Answered in this turn; resolved or escalated by sweep after ANSWER_GRACE.
        } else {
          entry.reason = cleanSingleLine(raw.reason, 'reason', MAX_CONDITION_CHARS);
          const ownerText = items.find((it) => it.index === index)?.text ?? '';
          const correction = detectOwnerCorrection(ownerText);
          if (correction) {
            throw badRequest(
              'correction_needs_remediation',
              `item ${index} is an owner defect/correction (${correction.rootCauseClass}) and cannot be closed as none; open a remediation follow-up/requirement or link an active remediation`,
              { details: { messageUid: message.uid, itemIndex: index, correction } },
            );
          }
          if (isQuestion(ownerText)) {
            throw badRequest(
              'question_needs_answer',
              `item ${index} looks like a question and cannot be closed as none; use answer (if answered in this turn) or ask[:<title>]`,
              { details: { messageUid: message.uid, itemIndex: index, text: ownerText } },
            );
          }
        }
        byIndex.get(index).push(entry);
      }
      const uncovered = items.filter((item) => byIndex.get(item.index).length === 0);
      if (uncovered.length) {
        throw new BridgeError(400, 'intake_items_uncovered', `every owner item needs new, link, answer, ask or none (${uncovered.length} missing)`, {
          details: { messageUid: message.uid, uncovered },
        });
      }
      for (const [index, entries] of byIndex) {
        if (entries.some((e) => e.action === 'none' || e.action === 'answer') && entries.length > 1) {
          throw badRequest('payload_invalid', `item ${index}: none/answer cannot be combined with new, ask or link`);
        }
      }
      const cleanSession = linkedSessionId !== undefined
        ? normalizeOptionalSessionId(linkedSessionId, 'linkedSessionId')
        : null;
      return state.mutate((doc) => {
        doc.items ??= [];
        if (!doc.intake || typeof doc.intake !== 'object' || Array.isArray(doc.intake)) doc.intake = {};
        if (doc.intake[message.uid]) {
          throw new BridgeError(409, 'intake_exists', 'this owner message already has an intake record', {
            details: { messageUid: message.uid, record: doc.intake[message.uid] },
          });
        }
        const iso = new Date(now()).toISOString();
        const created = [];
        const linked = [];
        const recorded = [];
        const newCount = [...byIndex.values()].flat().filter((e) => e.action === 'new' || e.action === 'ask').length;
        if (newCount > 0) {
          ensureCapacity(doc, newCount);
        }
        let hasAnswerDisposition = false;
        for (const item of items) {
          for (const entry of byIndex.get(item.index)) {
            const ownerItem = { messageUid: message.uid, itemIndex: item.index, text: item.text || '(画像・添付のみ)' };
            if (entry.action === 'new' || entry.action === 'ask') {
              const isAsk = entry.action === 'ask';
              const correction = detectOwnerCorrection(ownerItem.text);
              const firstLine = ownerItem.text.split('\n')[0].replace(/^\s*(?:[・•●○◦▪■□◆◇＊*]|[-‐–—]\s|\d{1,2}[.)．）、]|[①-⑳])\s*/u, '');
              const title = entry.title ?? cleanSingleLine([...firstLine].slice(0, 60).join('') || (isAsk ? '社長からの質問' : '社長依頼'), 'title', MAX_TITLE_CHARS);
              const itemStatus = isAsk ? 'in_progress' : status;
              const draft = {
                id: newFollowupId(),
                kind: isAsk ? 'question' : 'request',
                title,
                summary: null,
                instruction: ownerItem.text,
                source: 'owner',
                createdAt: iso,
                updatedAt: iso,
                ...(correction ? {
                  defectLoop: {
                    isOwnerCorrection: true,
                    rootCauseClass: correction.rootCauseClass,
                    originalOwnerQuote: correction.originalOwnerQuote,
                    sourceMessageUid: message.uid,
                    remediationSessionId: cleanSession,
                    antiRecurrenceRule: null,
                    regressionTest: null,
                    independentVerifiedBy: null,
                  },
                } : {}),
                trigger: normalizeTrigger({
                  type: 'manual',
                  conditionText: isAsk ? '質問への回答待ち（要確認）' : '社長がAll Staffで依頼（原文どおり1項目1件）',
                }),
                target: normalizeTarget(null),
                status: itemStatus,
                requiresOwnerApproval: false,
                readyAt: itemStatus === 'ready' ? iso : null,
                triggeredAt: itemStatus === 'in_progress' ? iso : null,
                triggeredBy: itemStatus === 'in_progress' ? callerKind : null,
                completionSummary: null,
                verifiedArtifacts: [],
                linkedSessionId: cleanSession,
                linkedSessionIds: mergeLinkedSessionIds([], cleanSession),
                linkedModel: null,
                linkedEffort: null,
                ownerItems: [ownerItem],
                ownerItemChecks: [],
                ownerReply: null,
                pendingReport: null,
                promise: null,
                work: null,
                reportedDoneAt: null,
                reportedDoneBy: null,
                ownerConfirmedAt: null,
                ownerConfirmedBy: null,
                reopenNote: null,
                reopenedAt: null,
                completedAt: null,
                cancelledAt: null,
                triggerReason: null,
                intakeMessageUid: message.uid,
              };
              doc.items.push(draft);
              created.push(structuredClone(draft));
              recorded.push({ index: item.index, action: entry.action, followupId: draft.id });
            } else if (entry.action === 'link') {
              const at = doc.items.findIndex((row) => row.id === entry.followupId);
              if (at === -1) throw notFound(`follow-up ${entry.followupId} not found`);
              const current = doc.items[at];
              if (current.status === 'cancelled' || current.status === 'completed') {
                throw conflict('followup_closed', `item ${item.index}: ${entry.followupId} is ${current.status}; record it as new instead`);
              }
              const ownerItems = Array.isArray(current.ownerItems) ? [...current.ownerItems] : [];
              if (ownerItems.length >= MAX_OWNER_ITEMS_PER_FOLLOWUP) {
                throw conflict('owner_items_full', `${entry.followupId} already carries ${MAX_OWNER_ITEMS_PER_FOLLOWUP} owner items`);
              }
              ownerItems.push(ownerItem);
              const linkCorrection = !current.defectLoop ? detectOwnerCorrection(ownerItem.text) : null;
              const next = {
                ...current,
                ownerItems,
                ownerItemChecks: [],
                ...(linkCorrection ? {
                  defectLoop: {
                    isOwnerCorrection: true,
                    rootCauseClass: linkCorrection.rootCauseClass,
                    originalOwnerQuote: linkCorrection.originalOwnerQuote,
                    sourceMessageUid: message.uid,
                    remediationSessionId: current.linkedSessionId ?? cleanSession ?? null,
                    antiRecurrenceRule: null,
                    regressionTest: null,
                    independentVerifiedBy: null,
                  },
                } : {}),
                updatedAt: iso,
              };
              // The owner repeating a request reported as done means it is not done (I5: clears ownerReply & pendingReport).
              if (current.status === 'completed_pending_owner') {
                Object.assign(next, {
                  status: 'in_progress',
                  reportedDoneAt: null,
                  reportedDoneBy: null,
                  ownerReply: null,
                  pendingReport: null,
                  completionDelivery: null,
                  attentionLevel: 'residual',
                  reopenedAt: iso,
                  reopenNote: '社長が同じ依頼を再指摘（未完了に戻しました）',
                });
              }
              doc.items[at] = next;
              linked.push(structuredClone(next));
              recorded.push({ index: item.index, action: 'link', followupId: next.id });
            } else if (entry.action === 'answer') {
              hasAnswerDisposition = true;
              recorded.push({ index: item.index, action: 'answer' });
            } else {
              recorded.push({ index: item.index, action: 'none', reason: entry.reason });
            }
          }
        }
        doc.intake[message.uid] = {
          messageUid: message.uid,
          rowId: Number.isInteger(message.rowId) ? message.rowId : null,
          receivedAt: typeof message.receivedAt === 'string' ? message.receivedAt : null,
          text: Buffer.byteLength(String(message.text ?? ''), 'utf8') > MAX_INTAKE_TEXT_BYTES
            ? `${String(message.text).slice(0, 2000)}…`
            : String(message.text ?? ''),
          items,
          dispositions: recorded,
          ...(hasAnswerDisposition ? { answer: { state: 'pending', replyUid: null, followupId: null } } : {}),
          triagedAt: iso,
          triagedBy: callerKind,
        };
        const keys = Object.keys(doc.intake);
        if (keys.length > MAX_INTAKE_RECORDS) {
          const activeFupIds = new Set(
            doc.items
              .filter((it) => it && ACTIVE_FOLLOWUP_STATUSES.includes(it.status))
              .map((it) => it.id),
          );
          const evictable = keys
            .filter((key) => {
              const rec = doc.intake[key];
              const pfid = rec?.reconciliation?.primaryFollowupId;
              return !(pfid && activeFupIds.has(pfid));
            })
            .sort((a, b) => String(doc.intake[a].triagedAt).localeCompare(String(doc.intake[b].triagedAt)));
          evictable
            .slice(0, Math.max(0, keys.length - MAX_INTAKE_RECORDS))
            .forEach((key) => { delete doc.intake[key]; });
        }
        return { record: structuredClone(doc.intake[message.uid]), created, linked };
      });
    },
    // Idempotent, concurrency-controlled reconciliation of an existing intake receipt:
    // preserves the verbatim owner message, existing follow-ups, owner checks, links,
    // and approval locks while attaching complete auditable span-to-requirement and
    // acceptance coverage (including compound spans).
    reconcileIntake(uid, payload, {
      callerKind = 'monet',
      expectedRevision = undefined,
      projectsById = null,
    } = {}) {
      if (!MESSAGE_UID.test(String(uid ?? ''))) {
        throw badRequest('payload_invalid', 'a 32-hex Hermes message uid is required');
      }
      if (expectedRevision !== undefined && expectedRevision !== null
        && (!Number.isInteger(expectedRevision) || expectedRevision < 0)) {
        throw badRequest('payload_invalid', 'expectedRevision must be a non-negative integer');
      }
      const wantedRevision = expectedRevision === null ? undefined : expectedRevision;
      return state.mutate((doc, { skipWrite }) => {
        doc.items ??= [];
        if (!doc.intake || typeof doc.intake !== 'object' || Array.isArray(doc.intake)) doc.intake = {};
        const record = doc.intake[uid];
        if (!record) throw notFound(`intake record ${uid} not found`);

        const normalized = normalizeReconciliationPayload(record, payload, {
          projectsById,
          existingItems: doc.items,
        });
        const current = record.reconciliation && typeof record.reconciliation === 'object'
          ? record.reconciliation
          : null;
        const currentRevision = Number.isInteger(current?.revision) ? current.revision : 0;

        // Idempotent replay of the exact canonical coverage: zero writes, zero revision bump, zero duplicates.
        if (current && current.contentHash === normalized.contentHash) {
          const prevRevision = Number.isInteger(current.previousRevision) ? current.previousRevision : 0;
          if (wantedRevision !== undefined && wantedRevision !== currentRevision && wantedRevision !== prevRevision) {
            throw conflict('reconciliation_conflict', 'expectedRevision does not match current reconciliation revision', {
              details: {
                messageUid: uid,
                currentRevision,
                expectedRevision: wantedRevision,
                currentContentHash: current.contentHash,
              },
            });
          }
          skipWrite();
          const coverage = evaluateReconciliationCoverage(current, projectsById);
          return {
            idempotent: true,
            changed: false,
            created: false,
            revision: currentRevision,
            record: structuredClone(record),
            reconciliation: structuredClone(current),
            coverage,
          };
        }

        // Non-identical change requires exact optimistic concurrency match.
        if (current) {
          if (wantedRevision === undefined || wantedRevision !== currentRevision) {
            throw conflict('reconciliation_conflict', 'reconciliation changed concurrently; supply current expectedRevision to update', {
              details: {
                messageUid: uid,
                currentRevision,
                expectedRevision: wantedRevision ?? null,
                currentContentHash: current.contentHash,
              },
            });
          }
        } else if (wantedRevision !== undefined && wantedRevision !== 0) {
          throw conflict('reconciliation_conflict', 'no reconciliation exists yet; expectedRevision must be 0 or omitted', {
            details: {
              messageUid: uid,
              currentRevision: 0,
              expectedRevision: wantedRevision,
            },
          });
        }

        const iso = new Date(now()).toISOString();
        const nextRevision = currentRevision + 1;
        const prevHistory = Array.isArray(current?.history) ? current.history : [];
        const historyEntry = {
          revision: nextRevision,
          at: iso,
          by: callerKind,
          contentHash: normalized.contentHash,
          spanCount: normalized.spanCount,
          refCount: normalized.refCount,
          ...(normalized.note ? { note: normalized.note } : {}),
        };
        const reconciliation = {
          schema: RECONCILIATION_SCHEMA,
          uid: normalized.uid,
          sha256: normalized.sha256,
          primaryFollowupId: normalized.primaryFollowupId,
          legacyProjectId: normalized.legacyProjectId,
          legacyRequirementId: normalized.legacyRequirementId,
          flowId: normalized.flowId,
          nightCutoffAt: normalized.nightCutoffAt,
          spanCount: normalized.spanCount,
          refCount: normalized.refCount,
          spanDigests: normalized.spanDigests,
          spans: normalized.spans,
          contentHash: normalized.contentHash,
          revision: nextRevision,
          previousRevision: currentRevision,
          reconciledAt: iso,
          reconciledBy: callerKind,
          history: [...prevHistory, historyEntry].slice(-MAX_RECONCILIATION_HISTORY),
        };
        record.reconciliation = reconciliation;
        const coverage = evaluateReconciliationCoverage(reconciliation, projectsById);
        return {
          idempotent: false,
          changed: true,
          created: !current,
          revision: nextRevision,
          record: structuredClone(record),
          reconciliation: structuredClone(reconciliation),
          coverage,
        };
      });
    },
    remove(id) {
      if (!FOLLOWUP_ID.test(id ?? '')) throw notFound('follow-up item not found');
      return state.mutate((doc) => {
        doc.items ??= [];
        const index = doc.items.findIndex((item) => item.id === id);
        if (index === -1) throw notFound('follow-up item not found');
        const [removed] = doc.items.splice(index, 1);
        return structuredClone(removed);
      });
    },
    evaluate(context = {}) {
      const nowMs = typeof context.nowMs === 'number' && Number.isFinite(context.nowMs) ? context.nowMs : now();
      const iso = new Date(nowMs).toISOString();
      return state.mutate((doc, { skipWrite }) => {
        doc.items ??= [];
        const evaluation = evaluateFollowupTriggers(doc.items, { ...context, nowMs });
        if (evaluation.transitions.length === 0) {
          skipWrite();
          return evaluation;
        }
        const byId = new Map(evaluation.transitions.map((entry) => [entry.id, entry]));
        doc.items = doc.items.map((item) => {
          const hit = byId.get(item.id);
          if (!hit) return item;
          const updated = {
            ...item,
            status: 'ready',
            readyAt: item.readyAt ?? iso,
            triggerReason: hit.reason,
            updatedAt: iso,
          };
          hit.followup = structuredClone(updated);
          return updated;
        });
        for (const entry of evaluation.ready) {
          const hit = byId.get(entry.id);
          if (hit) entry.followup = hit.followup;
        }
        return evaluation;
      });
    },
    syncRequirementApproval({ projectId, requirementId, blocked }) {
      if (!projectId || !requirementId || typeof blocked !== 'boolean') return [];
      return state.mutate((doc, { skipWrite }) => {
        doc.items ??= [];
        const iso = new Date(now()).toISOString();
        const syncedIds = [];
        for (const item of doc.items) {
          if (!ACTIVE_FOLLOWUP_STATUSES.includes(item.status)) continue;
          if (item.target?.projectId !== projectId || item.target?.requirementId !== requirementId) continue;
          if (blocked === false && item.requiresOwnerApproval === true) {
            item.requiresOwnerApproval = false;
            item.updatedAt = iso;
            syncedIds.push(item.id);
          } else if (blocked === true && item.requiresOwnerApproval !== true) {
            item.requiresOwnerApproval = true;
            item.updatedAt = iso;
            syncedIds.push(item.id);
          }
        }
        if (syncedIds.length === 0) skipWrite();
        return syncedIds;
      });
    },
    sweep({
      ownerMessages = [],
      assistantRows = [],
      inboxEvents = [],
      sessionsById = null,
      projectsById = null,
      nowMs = now(),
      thresholds = {},
    } = {}) {
      const iso = new Date(nowMs).toISOString();
      const sessionIndex = indexSessions(sessionsById);
      return state.mutate((doc, { skipWrite }) => {
        doc.items ??= [];
        if (!doc.intake || typeof doc.intake !== 'object' || Array.isArray(doc.intake)) doc.intake = {};
        if (!doc.promises || typeof doc.promises !== 'object' || Array.isArray(doc.promises)) doc.promises = {};
        if (!doc.confirmations || typeof doc.confirmations !== 'object' || Array.isArray(doc.confirmations)) doc.confirmations = {};
        if (!doc.adoptions || typeof doc.adoptions !== 'object' || Array.isArray(doc.adoptions)) doc.adoptions = {};

        const plan = detectReportDebt({
          items: doc.items,
          intake: doc.intake,
          promises: doc.promises,
          confirmations: doc.confirmations,
          adoptions: doc.adoptions,
          ownerMessages,
          assistantRows,
          inboxEvents,
          sessionIndex,
          projectsById,
          nowMs,
          thresholds,
        });

        let changed = false;
        const createdIds = [];
        const skippedAtCap = [];
        const boundIds = [];
        const promotedIds = [];
        const expiredPendingIds = [];
        const resolvedAnswers = [];
        const escalatedAnswers = [];
        const retiredPromiseIds = [];
        const clearedConfirmations = [];

        // 1. Apply work stamps
        const byId = new Map(doc.items.map((it, idx) => [it.id, idx]));
        for (const w of plan.work) {
          const idx = byId.get(w.followupId);
          if (idx === undefined) continue;
          doc.items[idx] = { ...doc.items[idx], work: w.work };
          changed = true;
        }

        // 2. Apply auto-binds (`laa-owner-note:<evt>`)
        for (const b of plan.bind) {
          const idx = byId.get(b.followupId);
          if (idx === undefined) continue;
          const current = doc.items[idx];
          const kind = itemKind(current);
          const closesByReply = (kind === 'question' || kind === 'promise')
            && ['waiting', 'ready', 'in_progress', 'triggered'].includes(current.status);
          doc.items[idx] = {
            ...current,
            ownerReply: b.ownerReply,
            pendingReport: null,
            ...(closesByReply ? { status: 'completed', completedAt: iso, completedBy: 'reply', ownerConfirmedAt: null } : {}),
            updatedAt: iso,
          };
          boundIds.push(current.id);
          changed = true;
        }

        // 3. Apply pendingReport promotions (--reply-turn / followups reply --turn)
        for (const p of plan.promote) {
          const idx = byId.get(p.followupId);
          if (idx === undefined) continue;
          const current = doc.items[idx];
          const next = {
            ...current,
            ownerReply: p.ownerReply,
            pendingReport: null,
            updatedAt: iso,
          };
          const kind = itemKind(current);
          if (kind === 'question' || kind === 'promise') {
            Object.assign(next, { status: 'completed', completedAt: iso, completedBy: 'reply', ownerConfirmedAt: null });
          } else if (p.pendingReport?.completionSummary) {
            const gate = ownerItemsGate(current, Array.isArray(p.pendingReport.itemChecks) ? p.pendingReport.itemChecks : (current.ownerItemChecks ?? []));
            const recGate = reconciliationCoverageGate(doc.intake, current, projectsById);
            if (gate.ok && recGate.ok && hasValidOwnerReply(next)) {
              Object.assign(next, {
                status: 'completed_pending_owner',
                completionSummary: p.pendingReport.completionSummary,
                completionDelivery: 'excerpt',
                ...(p.pendingReport.attentionLevel ? { attentionLevel: p.pendingReport.attentionLevel } : {}),
                reportedDoneAt: iso,
                reportedDoneBy: p.pendingReport.by ?? 'monet',
              });
            }
          }
          doc.items[idx] = next;
          promotedIds.push(current.id);
          changed = true;
        }

        // 4. Expire stale pendingReport claims (>15m without a settled Monet row)
        for (const ex of plan.expirePending) {
          const idx = byId.get(ex.followupId);
          if (idx === undefined) continue;
          doc.items[idx] = { ...doc.items[idx], pendingReport: null, updatedAt: iso };
          expiredPendingIds.push(ex.followupId);
          changed = true;
        }

        // 5. Apply R1 answer resolutions/escalations, R4 promise marks, and confirmation-ended registrations
        const escalatedByUid = new Map();
        const promiseFollowupByReplyUid = new Map();
        const confirmFollowupByReplyUid = new Map();
        const adoptionFollowupByReplyUid = new Map();
        for (const c of plan.create) {
          const cap = ensureCapacity(doc, 1, { throwOnCap: false });
          if (!cap.ok) {
            skippedAtCap.push(c.dedupeKey);
            continue;
          }
          if (cap.archived > 0) {
            byId.clear();
            doc.items.forEach((it, idx) => byId.set(it.id, idx));
          }
          const fid = newFollowupId();
          const itemStatus = c.status ?? 'in_progress';
          const draft = {
            id: fid,
            kind: c.kind,
            title: cleanSingleLine(c.title, 'title', MAX_TITLE_CHARS),
            summary: null,
            instruction: cleanMultiLine(c.instruction, 'instruction', MAX_INSTRUCTION_BYTES),
            source: 'monet',
            createdAt: c.createdAt ?? iso,
            updatedAt: iso,
            trigger: normalizeTrigger({ type: 'manual', conditionText: c.conditionText }),
            target: normalizeTarget(null),
            status: itemStatus,
            requiresOwnerApproval: Boolean(c.requiresOwnerApproval),
            ...(c.attentionLevel ? { attentionLevel: c.attentionLevel } : {}),
            readyAt: itemStatus === 'ready' ? iso : null,
            triggeredAt: itemStatus === 'in_progress' ? iso : null,
            triggeredBy: itemStatus === 'in_progress' ? 'sweep' : null,
            completionSummary: null,
            verifiedArtifacts: [],
            linkedSessionId: null,
            linkedSessionIds: [],
            linkedModel: null,
            linkedEffort: null,
            ownerItems: Array.isArray(c.ownerItems) ? c.ownerItems : [],
            ownerItemChecks: [],
            ownerReply: null,
            pendingReport: null,
            promise: c.promise ?? null,
            ...(c.confirmation ? { confirmation: c.confirmation } : {}),
            ...(c.adoption ? { adoption: c.adoption } : {}),
            work: null,
            reportedDoneAt: null,
            reportedDoneBy: null,
            ownerConfirmedAt: null,
            ownerConfirmedBy: null,
            reopenNote: null,
            reopenedAt: null,
            completedAt: null,
            cancelledAt: null,
            triggerReason: null,
            intakeMessageUid: c.intakeMessageUid ?? null,
          };
          doc.items.push(draft);
          byId.set(fid, doc.items.length - 1);
          createdIds.push(fid);
          if (c.kind === 'question' && c.intakeMessageUid) escalatedByUid.set(c.intakeMessageUid, fid);
          if (c.kind === 'promise' && c.promise?.replyUid) promiseFollowupByReplyUid.set(c.promise.replyUid, fid);
          if (c.confirmation?.replyUid) confirmFollowupByReplyUid.set(c.confirmation.replyUid, fid);
          if (c.adoption?.replyUid) adoptionFollowupByReplyUid.set(c.adoption.replyUid, fid);
          changed = true;
        }

        for (const rp of plan.retirePromises ?? []) {
          const idx = byId.get(rp.followupId);
          if (idx === undefined) continue;
          const current = doc.items[idx];
          if (!current || current.status === 'completed' || current.status === 'cancelled') continue;
          doc.items[idx] = {
            ...current,
            status: 'cancelled',
            cancelledAt: iso,
            triggerReason: `superseded_by_followup:${rp.supersededBy}`,
            updatedAt: iso,
          };
          retiredPromiseIds.push(current.id);
          changed = true;
        }

        for (const cl of plan.clearConfirmations ?? []) {
          const idx = byId.get(cl.followupId);
          if (idx === undefined) continue;
          const current = doc.items[idx];
          if (current.status === 'completed' || current.status === 'cancelled') continue;
          doc.items[idx] = {
            ...current,
            requiresOwnerApproval: false,
            status: 'completed',
            completedAt: iso,
            completedBy: 'owner_reply',
            ownerReply: {
              kind: 'owner',
              messageUid: cl.answeredByUid ?? null,
              noteKey: null,
              at: cl.at ?? iso,
              recordedAt: iso,
              recordedBy: 'sweep',
            },
            updatedAt: iso,
          };
          clearedConfirmations.push(current.id);
          changed = true;
        }

        for (const ans of plan.answers) {
          const rec = doc.intake[ans.messageUid];
          if (!rec) continue;
          rec.answer = {
            state: ans.state,
            replyUid: ans.replyUid ?? null,
            followupId: escalatedByUid.get(ans.messageUid) ?? null,
            at: ans.at ?? iso,
          };
          if (ans.state === 'resolved') resolvedAnswers.push(ans.messageUid);
          else if (ans.state === 'escalated') escalatedAnswers.push(ans.messageUid);
          changed = true;
        }

        for (const pm of plan.promiseMarks) {
          doc.promises[pm.replyUid] = {
            followupId: promiseFollowupByReplyUid.get(pm.replyUid) ?? null,
            covered: Boolean(pm.covered),
            at: pm.at ?? iso,
          };
          changed = true;
        }

        for (const cm of plan.confirmationMarks ?? []) {
          doc.confirmations[cm.replyUid] = {
            followupId: confirmFollowupByReplyUid.get(cm.replyUid) ?? cm.followupId ?? null,
            answered: Boolean(cm.answered),
            covered: Boolean(cm.covered),
            at: cm.at ?? iso,
          };
          changed = true;
        }

        for (const am of plan.adoptionMarks ?? []) {
          doc.adoptions[am.replyUid] = {
            followupId: adoptionFollowupByReplyUid.get(am.replyUid) ?? am.followupId ?? null,
            covered: Boolean(am.covered),
            at: am.at ?? iso,
          };
          changed = true;
        }

        for (const [mapObj, cap] of [
          [doc.promises, MAX_PROMISE_RECORDS],
          [doc.confirmations, MAX_CONFIRMATION_RECORDS],
          [doc.adoptions, MAX_ADOPTION_RECORDS],
        ]) {
          const keys = Object.keys(mapObj);
          if (keys.length > cap) {
            keys
              .sort((a, b) => String(mapObj[a]?.at ?? '').localeCompare(String(mapObj[b]?.at ?? '')))
              .slice(0, keys.length - cap)
              .forEach((key) => { delete mapObj[key]; });
            changed = true;
          }
        }

        // Recompute final debt snapshot if any items were created/bound/promoted so doc.debt is fresh immediately
        const finalDebt = changed
          ? detectReportDebt({
            items: doc.items,
            intake: doc.intake,
            promises: doc.promises,
            confirmations: doc.confirmations,
            adoptions: doc.adoptions,
            ownerMessages,
            assistantRows,
            inboxEvents,
            sessionIndex,
            projectsById,
            nowMs,
            thresholds,
          }).debt
          : plan.debt;

        const prevDebt = doc.debt ?? null;
        const prevComputedMs = prevDebt?.computedAt ? Date.parse(prevDebt.computedAt) : 0;
        const debtEntriesChanged = JSON.stringify(prevDebt?.entries ?? []) !== JSON.stringify(finalDebt.entries)
          || (prevDebt?.total ?? 0) !== finalDebt.total
          || (prevDebt?.dueCount ?? 0) !== finalDebt.dueCount;
        const debtStale = !Number.isFinite(prevComputedMs) || (nowMs - prevComputedMs) >= DEBT_STALE_WRITE_MS;

        if (changed || debtEntriesChanged || debtStale) {
          doc.debt = finalDebt;
        } else {
          skipWrite();
        }

        return {
          sweptAt: iso,
          wrote: changed || debtEntriesChanged || debtStale,
          createdIds,
          skippedAtCap,
          boundIds,
          promotedIds,
          expiredPendingIds,
          resolvedAnswers,
          escalatedAnswers,
          retiredPromiseIds,
          clearedConfirmations,
          debt: structuredClone(doc.debt ?? finalDebt),
        };
      });
    },
    recordIndependentVerification(id, {
      verifiedBy = 'reviewer',
      surfaceProof = null,
      antiRecurrenceRule = null,
      regressionTest = null,
      remediationSessionId = null,
    } = {}) {
      if (!FOLLOWUP_ID.test(id ?? '')) return null;
      const actor = typeof verifiedBy === 'string' && verifiedBy.trim() ? verifiedBy.trim() : 'reviewer';
      return state.mutate((doc, { skipWrite }) => {
        doc.items ??= [];
        const index = doc.items.findIndex((item) => item && item.id === id);
        if (index === -1) { skipWrite(); return null; }
        const current = doc.items[index];
        const nextProof = Array.isArray(surfaceProof) && surfaceProof.length
          ? surfaceProof
          : (Array.isArray(current.surfaceProof) ? current.surfaceProof : null);
        let changed = false;
        let nextDefectLoop = current.defectLoop;
        if (current.defectLoop && typeof current.defectLoop === 'object') {
          nextDefectLoop = { ...current.defectLoop };
          if (actor && nextDefectLoop.independentVerifiedBy !== actor) {
            nextDefectLoop.independentVerifiedBy = actor;
            changed = true;
          }
          if (remediationSessionId && !nextDefectLoop.remediationSessionId) {
            nextDefectLoop.remediationSessionId = remediationSessionId;
            changed = true;
          }
          if (antiRecurrenceRule && !nextDefectLoop.antiRecurrenceRule) {
            nextDefectLoop.antiRecurrenceRule = antiRecurrenceRule;
            changed = true;
          }
          if (regressionTest && !nextDefectLoop.regressionTest) {
            nextDefectLoop.regressionTest = regressionTest;
            changed = true;
          }
        }
        if (nextProof && JSON.stringify(nextProof) !== JSON.stringify(current.surfaceProof ?? null)) {
          changed = true;
        }
        if (!changed) { skipWrite(); return structuredClone(current); }
        const iso = new Date(now()).toISOString();
        const next = {
          ...current,
          ...(nextDefectLoop ? { defectLoop: nextDefectLoop } : {}),
          ...(nextProof ? { surfaceProof: nextProof } : {}),
          updatedAt: iso,
        };
        doc.items[index] = next;
        return structuredClone(next);
      });
    },
    mutate(fn) {
      return state.mutate(fn);
    },
  };
}
