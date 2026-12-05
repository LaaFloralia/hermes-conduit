// All Staff deferred follow-up queue: durable store, owner-approval lock cross-check,
// and pure-function trigger evaluator (`evaluateFollowupTriggers`).
//
// Designed so Monet, Hortensia (All Staff UI), and proactive completion watchers
// (`monet_supervisor.py` / Bridge session transition hooks) share one canonical
// state machine and NEVER auto-start a requirement locked for owner approval.

import { randomBytes } from 'node:crypto';
import { BridgeError, badRequest, conflict, notFound } from './errors.mjs';
import { createStateFile } from './store/sqlite-store.mjs';
import { REQUIREMENT_ID, isOwnerApprovalBlocked, projectRequirements } from './routes/project-requirements.mjs';
import { SESSION_ID_PATTERN } from './sessions/store.mjs';
import { MESSAGE_UID, splitOwnerItems } from './all-staff-intake.mjs';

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

export function computeFollowupCounts(items) {
  const list = Array.isArray(items) ? items : [];
  return {
    total: list.length,
    active: list.filter((item) => ACTIVE_FOLLOWUP_STATUSES.includes(item.status)).length,
    waiting: list.filter((item) => item.status === 'waiting').length,
    ready: list.filter((item) => item.status === 'ready').length,
    inProgress: list.filter((item) => item.status === 'in_progress' || item.status === 'triggered').length,
    pendingOwner: list.filter((item) => item.status === 'completed_pending_owner').length,
    completed: list.filter((item) => item.status === 'completed').length,
    history: list.filter((item) => HISTORY_FOLLOWUP_STATUSES.includes(item.status)).length,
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

const MAX_ITEMS = 300;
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
const MAX_INTAKE_TEXT_BYTES = 8192;
const INTAKE_ACTIONS = Object.freeze(['new', 'link', 'none']);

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
  if (session.phase === 'running' || session.daemonStatus === 'running') return false;
  return session.daemonStatus === 'idle' || IDLE_SESSION_PHASES.has(session.phase);
}

function isSessionCompleted(sessionId, { sessionIndex, completedSet, verifiedSet = new Set(), treatAwaitingReviewAsCompleted }) {
  const lookupKey = UUID_PATTERN.test(sessionId) ? sessionId.toLowerCase() : sessionId;
  if (completedSet.has(sessionId) || completedSet.has(lookupKey)) return true;
  const session = sessionIndex.get(sessionId) ?? sessionIndex.get(lookupKey) ?? null;
  if (!session) return false;
  if (session.archivedAt) return true;
  if (TERMINAL_SESSION_PHASES.has(session.phase)) return true;
  if (TERMINAL_SESSION_STATUSES.has(session.status)) return true;
  if (treatAwaitingReviewAsCompleted === true && session.phase === 'awaiting_review') return true;
  if (verifiedSet.size && isIdleSession(session)) {
    const delegateId = typeof session.delegate?.sessionId === 'string' ? session.delegate.sessionId.toLowerCase() : null;
    if ([sessionId, lookupKey, session.id, delegateId].some((id) => id && verifiedSet.has(id))) return true;
  }
  return false;
}

// Session IDs whose latest return was verified: Monet inbox `session.returned`
// events acked with verdict `verified`, and laa-verify evidence that passed.
// A later `rework` verdict for the same session withdraws the verification.
export function collectVerifiedSessionIds({ inboxEvents = [], evidence = [] } = {}) {
  const latest = new Map();
  for (const event of Array.isArray(inboxEvents) ? inboxEvents : []) {
    if (event?.kind !== 'session.returned' || event.state !== 'acked' || typeof event.sessionId !== 'string') continue;
    const verdict = event.verdict?.verdict;
    if (!['verified', 'rework'].includes(verdict)) continue;
    const at = String(event.ackedAt ?? event.at ?? '');
    const prev = latest.get(event.sessionId);
    if (!prev || prev.at <= at) latest.set(event.sessionId, { at, verified: verdict === 'verified' });
  }
  for (const item of Array.isArray(evidence) ? evidence : []) {
    if (item?.verifiedBy !== 'code:laa-verify' || typeof item.sessionId !== 'string') continue;
    const at = String(item.finishedAt ?? '');
    const prev = latest.get(item.sessionId);
    if (!prev || prev.at <= at) latest.set(item.sessionId, { at, verified: item.verdict === 'passed' });
  }
  return [...latest].filter(([, value]) => value.verified).map(([id]) => id);
}

// Cross-checks both the follow-up's own `requiresOwnerApproval` flag AND any
// linked Project requirement's server-side owner-approval start lock.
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

function evaluateSingleTrigger(item, { nowMs, sessionIndex, completedSet, verifiedSet, projects, treatAwaitingReviewAsCompleted }) {
  const trigger = item.trigger ?? { type: 'manual' };
  switch (trigger.type) {
    case 'session_completed': {
      const ids = Array.isArray(trigger.sessionIds) ? trigger.sessionIds : [];
      if (ids.length === 0) return { satisfied: false, pending: [], completed: [], reason: '待機対象セッション未設定' };
      const completed = [];
      const pending = [];
      for (const id of ids) {
        if (isSessionCompleted(id, { sessionIndex, completedSet, verifiedSet, treatAwaitingReviewAsCompleted })) {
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

// Decorate a stored follow-up with live linked Project/Requirement/Session names
// and real-time server-side owner-approval lock state.
export function decorateFollowup(item, { projectsById = null, sessionsById = null, sessionIndex: prebuiltSessionIndex = null } = {}) {
  const projects = asMap(projectsById);
  const sessionIndex = prebuiltSessionIndex instanceof Map ? prebuiltSessionIndex : indexSessions(sessionsById);
  const lock = resolveOwnerApprovalLock(item, projects);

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

  return {
    ...item,
    summary: item.summary ?? null,
    completionSummary: item.completionSummary ?? null,
    verifiedArtifacts: Array.isArray(item.verifiedArtifacts) ? item.verifiedArtifacts : [],
    ownerItems: Array.isArray(item.ownerItems) ? item.ownerItems : [],
    ownerItemChecks: Array.isArray(item.ownerItemChecks) ? item.ownerItemChecks : [],
    linkedSessionId: item.linkedSessionId ?? null,
    linkedSessionIds: mergeLinkedSessionIds(item.linkedSessionIds, item.linkedSessionId),
    linkedRequestId: item.linkedRequestId ?? null,
    linkedSessionName: linkedSessionRecord?.name ?? null,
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

export function createAllStaffFollowupStore({ file, now = () => Date.now() }) {
  const state = createStateFile({
    file,
    schema: FOLLOWUP_SCHEMA,
    initial: () => ({ items: [] }),
  });

  function readItems() {
    const doc = state.readView();
    return Array.isArray(doc.items) ? doc.items : [];
  }

  return {
    file,
    now,
    all() {
      return structuredClone(readItems());
    },
    list({ statuses = null } = {}) {
      const items = structuredClone(readItems());
      if (!statuses || statuses.size === 0) return items;
      return items.filter((item) => statuses.has(item.status));
    },
    get(id) {
      const found = readItems().find((item) => item.id === id);
      return found ? structuredClone(found) : null;
    },
    create(body, { defaultSource = 'owner', projectsById = null } = {}) {
      if (!body || typeof body !== 'object' || Array.isArray(body)) {
        throw badRequest('payload_invalid', 'request body must be an object');
      }
      const allowed = [
        'title',
        'summary',
        'instruction',
        'source',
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
      if (ownerItems.length && status === 'completed_pending_owner') {
        throw ownerItemsUnverified({ id: null, ownerItems }, { missing: ownerItems.map((o, i) => ({ index: i + 1, text: o.text })) });
      }
      const iso = new Date(now()).toISOString();
      const draft = {
        id: newFollowupId(),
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
        doc.items ??= [];
        if (doc.items.length >= MAX_ITEMS) {
          throw conflict('followup_limit_reached', `at most ${MAX_ITEMS} follow-up items may be stored`);
        }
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
    reportDone(id, {
      completionSummary,
      verifiedArtifacts = null,
      linkedSessionId = undefined,
      linkedRequestId = undefined,
      itemChecks = null,
      callerKind = 'monet',
    } = {}) {
      if (!FOLLOWUP_ID.test(id ?? '')) throw notFound('follow-up item not found');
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
        const gate = ownerItemsGate(current, cleanChecks);
        if (!gate.ok) throw ownerItemsUnverified(current, gate);
        const iso = new Date(now()).toISOString();
        const nextLinkedSession = cleanSession !== undefined ? cleanSession : (current.linkedSessionId ?? null);
        const next = {
          ...current,
          status: 'completed_pending_owner',
          completionSummary: cleanSummary,
          ownerItemChecks: cleanChecks.map((check) => ({
            ...check,
            text: current.ownerItems?.[check.index - 1]?.text ?? null,
            checkedAt: iso,
            checkedBy: callerKind,
          })),
          verifiedArtifacts: cleanArtifacts ?? (Array.isArray(current.verifiedArtifacts) ? current.verifiedArtifacts : []),
          linkedSessionId: nextLinkedSession,
          linkedSessionIds: mergeLinkedSessionIds(current.linkedSessionIds, current.linkedSessionId, nextLinkedSession),
          linkedRequestId: cleanRequest !== undefined ? cleanRequest : (current.linkedRequestId ?? null),
          reportedDoneAt: iso,
          reportedDoneBy: callerKind,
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
        const next = {
          ...current,
          status: 'completed',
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
          const next = {
            ...current,
            status: 'completed',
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
          ownerConfirmedAt: null,
          ownerConfirmedBy: null,
          completedAt: null,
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
        if (current.status === 'completed' || current.status === 'cancelled') {
          throw conflict('followup_closed', `cannot trigger follow-up in status ${current.status}`);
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
        const next = {
          ...current,
          status: 'triggered',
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
        if (action === 'new') {
          entry.title = cleanSingleLine(raw.title, 'title', MAX_TITLE_CHARS, { optional: true });
        } else if (action === 'link') {
          if (!FOLLOWUP_ID.test(String(raw.followupId ?? ''))) throw badRequest('payload_invalid', `item ${index}: link needs a fup_... ID`);
          entry.followupId = raw.followupId;
        } else {
          entry.reason = cleanSingleLine(raw.reason, 'reason', MAX_CONDITION_CHARS);
        }
        byIndex.get(index).push(entry);
      }
      const uncovered = items.filter((item) => byIndex.get(item.index).length === 0);
      if (uncovered.length) {
        throw new BridgeError(400, 'intake_items_uncovered', `every owner item needs new, link or none (${uncovered.length} missing)`, {
          details: { messageUid: message.uid, uncovered },
        });
      }
      for (const [index, entries] of byIndex) {
        if (entries.some((e) => e.action === 'none') && entries.length > 1) {
          throw badRequest('payload_invalid', `item ${index}: none cannot be combined with new or link`);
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
        const newCount = [...byIndex.values()].flat().filter((e) => e.action === 'new').length;
        if (doc.items.length + newCount > MAX_ITEMS) {
          throw conflict('followup_limit_reached', `at most ${MAX_ITEMS} follow-up items may be stored`);
        }
        for (const item of items) {
          for (const entry of byIndex.get(item.index)) {
            const ownerItem = { messageUid: message.uid, itemIndex: item.index, text: item.text || '(画像・添付のみ)' };
            if (entry.action === 'new') {
              const firstLine = ownerItem.text.split('\n')[0].replace(/^\s*(?:[・•●○◦▪■□◆◇＊*]|[-‐–—]\s|\d{1,2}[.)．）、]|[①-⑳])\s*/u, '');
              const title = entry.title ?? cleanSingleLine([...firstLine].slice(0, 60).join('') || '社長依頼', 'title', MAX_TITLE_CHARS);
              const draft = {
                id: newFollowupId(),
                title,
                summary: null,
                instruction: ownerItem.text,
                source: 'owner',
                createdAt: iso,
                updatedAt: iso,
                trigger: normalizeTrigger({ type: 'manual', conditionText: '社長がAll Staffで依頼（原文どおり1項目1件）' }),
                target: normalizeTarget(null),
                status,
                requiresOwnerApproval: false,
                readyAt: status === 'ready' ? iso : null,
                triggeredAt: status === 'in_progress' ? iso : null,
                triggeredBy: status === 'in_progress' ? callerKind : null,
                completionSummary: null,
                verifiedArtifacts: [],
                linkedSessionId: cleanSession,
                linkedModel: null,
                linkedEffort: null,
                ownerItems: [ownerItem],
                ownerItemChecks: [],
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
              recorded.push({ index: item.index, action: 'new', followupId: draft.id });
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
              const next = { ...current, ownerItems, ownerItemChecks: [], updatedAt: iso };
              // The owner repeating a request reported as done means it is not done.
              if (current.status === 'completed_pending_owner') {
                Object.assign(next, {
                  status: 'in_progress',
                  reportedDoneAt: null,
                  reportedDoneBy: null,
                  reopenedAt: iso,
                  reopenNote: '社長が同じ依頼を再指摘（未完了に戻しました）',
                });
              }
              doc.items[at] = next;
              linked.push(structuredClone(next));
              recorded.push({ index: item.index, action: 'link', followupId: next.id });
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
          triagedAt: iso,
          triagedBy: callerKind,
        };
        const keys = Object.keys(doc.intake);
        if (keys.length > MAX_INTAKE_RECORDS) {
          keys
            .sort((a, b) => String(doc.intake[a].triagedAt).localeCompare(String(doc.intake[b].triagedAt)))
            .slice(0, keys.length - MAX_INTAKE_RECORDS)
            .forEach((key) => { delete doc.intake[key]; });
        }
        return { record: structuredClone(doc.intake[message.uid]), created, linked };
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
    mutate(fn) {
      return state.mutate(fn);
    },
  };
}
