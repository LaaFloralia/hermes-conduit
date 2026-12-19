import { randomBytes } from 'node:crypto';
import { BridgeError, badRequest, conflict, notFound } from '../errors.mjs';
import { assertOwnerSurface } from '../owner-surface.mjs';
import { SESSION_ID_PATTERN } from '../sessions/store.mjs';
import { evaluateSurfaceTruth, formatSurfaceTruthError } from '../flow/surface-truth.mjs';
import { dotsStatusOf, normalizeDotsUsage, parseDotsUsage, summarizeDotsStatuses } from '../dots-usage.mjs';

export const REQUIREMENT_ID = /^req_[0-9a-f]{12}$/;
export const MAX_OPEN_REQUIREMENTS = 200;
const MAX_SESSIONS = 30;
const STATES = new Set(['not_started', 'in_progress', 'awaiting_decision', 'completed']);
const SOURCES = new Set(['owner', 'ai']);
const VERIFY_FIELDS = ['verifiedBy', 'note', 'evidence', 'requestId', 'deliverables', 'recurrence', 'surfaceProof', 'defectLoop'];
const DOTS_FIELDS = ['dotsUsage'];
export const SEQUENCE_FIELDS = ['afterRequirementIds', 'sequenceGroup', 'sequenceOrder'];
const MAX_PREREQUISITES = 12;
// Written by the requirement flow (Monet's verdicts and the Bridge pipeline) only: an
// implementation session must not be able to rewrite what it will be checked against.
const DESIGN_FIELDS = ['acceptance', 'design', 'flowId'];
const DESIGN_AUTHORS = new Set(['monet', 'bridge']);
// Owner-approval start lock: a locked & unapproved requirement cannot start a Session
// or requirement flow. AI/agent callers may lock a requirement, never unlock or approve it.
export const APPROVAL_FIELDS = ['requiresOwnerApproval', 'ownerApprovalState', 'ownerApprovedAt', 'ownerApprovedBy', 'ownerApprovalNote', 'approvalReason'];
const OWNER_APPROVAL_STATES = new Set(['none', 'pending', 'approved']);
const APPROVAL_AUTHORS = new Set(['owner', 'owner_instruction']);
export const FLOW_ID = /^flw_[0-9a-f]{12}$/;
const MAX_ACCEPTANCE = 16;
const MAX_DELIVERABLES = 20;
const ACCEPTANCE_STATES = new Set(['open', 'passed', 'failed']);
const ACCEPTANCE_ORIGINS = new Set(['owner', 'ai']);
export const REQUEST_ID_PATTERN = /^[A-Za-z0-9._:-]{1,200}$/;
export const isVerifier = (value) => value === 'monet' || value === 'reviewer' || (typeof value === 'string' && SESSION_ID_PATTERN.test(value));
// laa-verify's mechanical gate. Only Bridge code (author `bridge`) may record it; no request body can.
export const CODE_VERIFIER = 'code:laa-verify';
export const isRecordedVerifier = (value) => isVerifier(value) || value === CODE_VERIFIER;
const verifierFor = (author) => (value) => isVerifier(value) || (author === 'bridge' && value === CODE_VERIFIER);
export const validVerificationNote = (value) => typeof value === 'string' && Boolean(value.trim()) && [...value].length <= 200 && !/[\r\n\u2028\u2029\0]/u.test(value);

export function isOwnerApprovalBlocked(item) {
  if (!item || item.requiresOwnerApproval !== true) return false;
  return !(item.ownerApprovalState === 'approved' && Boolean(item.ownerApprovedAt));
}

export function assertOwnerApprovalUnlocked(item) {
  if (!isOwnerApprovalBlocked(item)) return;
  const reason = item.approvalReason ? ` (${item.approvalReason})` : '';
  throw new BridgeError(
    403,
    'owner_approval_required',
    `requirement ${item.id} requires explicit owner approval before starting${reason}`,
    {
      details: {
        requirementId: item.id,
        title: item.title ?? null,
        requiresOwnerApproval: true,
        ownerApprovalState: item.ownerApprovalState ?? 'pending',
        approvalReason: item.approvalReason ?? null,
      },
    },
  );
}

function approvalFields(item, next, body, iso, author) {
  if (!APPROVAL_FIELDS.some((key) => body[key] !== undefined)) return;
  const canApprove = APPROVAL_AUTHORS.has(author);
  const currentlyLocked = item?.requiresOwnerApproval === true;
  if (body.requiresOwnerApproval !== undefined && typeof body.requiresOwnerApproval !== 'boolean') {
    throw badRequest('payload_invalid', 'requiresOwnerApproval must be a boolean');
  }
  if (body.ownerApprovalState !== undefined && !OWNER_APPROVAL_STATES.has(body.ownerApprovalState)) {
    throw badRequest('payload_invalid', 'ownerApprovalState must be none, pending or approved');
  }
  if (body.ownerApprovedAt !== undefined && body.ownerApprovedAt !== null && !isoTime(body.ownerApprovedAt)) {
    throw badRequest('payload_invalid', 'ownerApprovedAt must be null or an ISO time');
  }
  if (body.ownerApprovedBy !== undefined && body.ownerApprovedBy !== null
    && (typeof body.ownerApprovedBy !== 'string' || !body.ownerApprovedBy.trim() || body.ownerApprovedBy.length > 64 || /[\r\n\0]/u.test(body.ownerApprovedBy))) {
    throw badRequest('payload_invalid', 'ownerApprovedBy must be null or text up to 64 characters');
  }
  const approvalReason = body.approvalReason === undefined ? undefined : text(body.approvalReason, 'approvalReason', 600, true);
  const ownerApprovalNote = body.ownerApprovalNote === undefined ? undefined : text(body.ownerApprovalNote, 'ownerApprovalNote', 600, true);

  if (!canApprove) {
    const triesUnlock = (currentlyLocked && body.requiresOwnerApproval === false)
      || body.ownerApprovalState === 'approved'
      || (currentlyLocked && body.ownerApprovalState === 'none')
      || body.ownerApprovedAt !== undefined
      || body.ownerApprovedBy !== undefined
      || body.ownerApprovalNote !== undefined;
    if (triesUnlock) {
      throw new BridgeError(
        403,
        'owner_approval_unlock_forbidden',
        'only the owner or an explicit owner-authorized approval path may approve or unlock a locked requirement',
      );
    }
  }

  if (body.ownerApprovalState === 'approved' || (canApprove && body.ownerApprovedAt)) {
    next.requiresOwnerApproval = true;
    next.ownerApprovalState = 'approved';
    next.ownerApprovedAt = body.ownerApprovedAt ?? iso;
    next.ownerApprovedBy = body.ownerApprovedBy ?? author;
    if (ownerApprovalNote !== undefined) next.ownerApprovalNote = ownerApprovalNote;
    if (approvalReason !== undefined) next.approvalReason = approvalReason;
    return;
  }

  if (body.requiresOwnerApproval === false || body.ownerApprovalState === 'none') {
    next.requiresOwnerApproval = false;
    next.ownerApprovalState = 'none';
    next.ownerApprovedAt = null;
    next.ownerApprovedBy = canApprove ? (body.ownerApprovedBy ?? author) : null;
    if (ownerApprovalNote !== undefined) next.ownerApprovalNote = ownerApprovalNote;
    next.approvalReason = approvalReason === undefined ? null : approvalReason;
    return;
  }

  if (body.requiresOwnerApproval === true || body.ownerApprovalState === 'pending') {
    next.requiresOwnerApproval = true;
    next.ownerApprovalState = 'pending';
    next.ownerApprovedAt = null;
    next.ownerApprovedBy = null;
    next.ownerApprovalNote = null;
    if (approvalReason !== undefined) next.approvalReason = approvalReason;
    return;
  }

  if (approvalReason !== undefined) next.approvalReason = approvalReason;
  if (canApprove && ownerApprovalNote !== undefined) next.ownerApprovalNote = ownerApprovalNote;
}

function verification(next, body, iso, author) {
  const agent = author === 'agent';
  if (body.requestId !== undefined) {
    if (!(body.requestId === null || (typeof body.requestId === 'string' && REQUEST_ID_PATTERN.test(body.requestId)))) {
      throw badRequest('payload_invalid', 'invalid requirement requestId');
    }
    next.requestId = body.requestId;
  }
  if (body.note !== undefined) {
    if (body.note !== null && !validVerificationNote(body.note)) throw new BridgeError(422, 'requirement_note_invalid', 'note must be a single line of at most 200 characters');
    if (agent && body.note !== null) assertOwnerSurface(body.note, 'note');
    next.note = body.note;
  }
  if (body.evidence !== undefined) next.evidence = text(body.evidence, 'evidence', 8192, true);
  if (body.deliverables !== undefined) {
    if (body.deliverables === null) {
      next.deliverables = [];
    } else if (!Array.isArray(body.deliverables) || body.deliverables.length > MAX_DELIVERABLES) {
      throw badRequest('payload_invalid', `deliverables holds at most ${MAX_DELIVERABLES} items`);
    } else {
      next.deliverables = body.deliverables.map((entry) => text(entry, 'deliverable', 1024, false));
    }
  }
  if (body.recurrence !== undefined) {
    if (body.recurrence !== null && (!Number.isInteger(body.recurrence) || body.recurrence < 0 || body.recurrence > 10000)) {
      throw badRequest('payload_invalid', 'recurrence must be a non-negative integer');
    }
    next.recurrence = body.recurrence ?? 0;
  }
  if (body.surfaceProof !== undefined) {
    if (body.surfaceProof === null) {
      next.surfaceProof = [];
    } else if (!Array.isArray(body.surfaceProof) || body.surfaceProof.length > 12) {
      throw badRequest('payload_invalid', 'surfaceProof holds at most 12 entries');
    } else {
      next.surfaceProof = body.surfaceProof.map((entry) => {
        if (!entry || typeof entry !== 'object' || Array.isArray(entry)) throw badRequest('payload_invalid', 'invalid surfaceProof entry');
        return {
          surface: text(entry.surface, 'surfaceProof.surface', 64, false),
          ...(entry.route != null ? { route: text(entry.route, 'surfaceProof.route', 200, true) } : {}),
          ...(entry.url != null ? { url: text(entry.url, 'surfaceProof.url', 400, true) } : {}),
          observed: text(entry.observed, 'surfaceProof.observed', 600, false),
          ...(entry.artifact != null ? { artifact: text(entry.artifact, 'surfaceProof.artifact', 400, true) } : {}),
          ...(entry.device != null ? { device: text(entry.device, 'surfaceProof.device', 64, true) } : {}),
          ...(entry.build != null ? { build: text(entry.build, 'surfaceProof.build', 120, true) } : {}),
          ...(entry.verifiedBy != null ? { verifiedBy: text(entry.verifiedBy, 'surfaceProof.verifiedBy', 64, true) } : {}),
        };
      });
    }
  }
  if (body.defectLoop !== undefined) {
    if (body.defectLoop === null) {
      next.defectLoop = null;
    } else if (typeof body.defectLoop !== 'object' || Array.isArray(body.defectLoop)) {
      throw badRequest('payload_invalid', 'defectLoop must be an object or null');
    } else {
      const dl = body.defectLoop;
      next.defectLoop = {
        isOwnerCorrection: dl.isOwnerCorrection === true,
        rootCauseClass: dl.rootCauseClass == null ? 'general_defect' : text(dl.rootCauseClass, 'defectLoop.rootCauseClass', 64, false),
        originalOwnerQuote: dl.originalOwnerQuote == null ? null : text(dl.originalOwnerQuote, 'defectLoop.originalOwnerQuote', 1000, true),
        sourceMessageUid: dl.sourceMessageUid == null ? null : text(dl.sourceMessageUid, 'defectLoop.sourceMessageUid', 64, true),
        remediationSessionId: dl.remediationSessionId == null ? null : text(dl.remediationSessionId, 'defectLoop.remediationSessionId', 64, true),
        antiRecurrenceRule: dl.antiRecurrenceRule == null ? null : text(dl.antiRecurrenceRule, 'defectLoop.antiRecurrenceRule', 600, true),
        regressionTest: dl.regressionTest == null ? null : text(dl.regressionTest, 'defectLoop.regressionTest', 400, true),
        independentVerifiedBy: dl.independentVerifiedBy == null ? null : text(dl.independentVerifiedBy, 'defectLoop.independentVerifiedBy', 64, true),
      };
    }
  }
  const okVerifier = verifierFor(author);
  if (body.verifiedBy !== undefined && body.verifiedBy !== null && !okVerifier(body.verifiedBy)) {
    throw new BridgeError(422, 'requirement_verifier_invalid', 'verifiedBy must be monet, reviewer or a Bridge session ID');
  }
  if (agent && body.status === 'completed' && (!okVerifier(body.verifiedBy) || !validVerificationNote(body.note))) {
    throw new BridgeError(422, 'requirement_verification_required', 'completed requires verifiedBy and note');
  }
  if (body.status !== undefined || body.verifiedBy !== undefined || body.note !== undefined || body.requestId !== undefined) {
    const verified = body.status === 'completed' && okVerifier(body.verifiedBy) && validVerificationNote(body.note);
    next.verifiedBy = verified ? body.verifiedBy : null;
    next.verifiedAt = verified ? iso : null;
  }
}

const oneLine = (value, chars) => typeof value === 'string' && Boolean(value.trim()) && [...value].length <= chars && !/[\r\n\u2028\u2029\0]/u.test(value);
const isoTime = (value) => typeof value === 'string' && Number.isFinite(Date.parse(value));

export function parseAcceptance(raw) {
  if (raw === null) return [];
  if (!Array.isArray(raw) || raw.length > MAX_ACCEPTANCE) throw badRequest('payload_invalid', `acceptance holds at most ${MAX_ACCEPTANCE} items`);
  const items = raw.map((item) => {
    if (!item || typeof item !== 'object' || Array.isArray(item) || typeof item.id !== 'string' || !/^[A-Za-z0-9_-]{1,24}$/.test(item.id)) {
      throw badRequest('payload_invalid', 'each acceptance item needs an id of 1-24 letters, digits, _ or -');
    }
    const status = item.status ?? 'open';
    if (!ACCEPTANCE_STATES.has(status)) throw badRequest('payload_invalid', 'acceptance status is open, passed or failed');
    if (item.note != null && !oneLine(item.note, 200)) throw badRequest('payload_invalid', 'acceptance note must be a single line of at most 200 characters');
    if (item.checkedAt != null && !isoTime(item.checkedAt)) throw badRequest('payload_invalid', 'acceptance checkedAt must be an ISO time');
    if (item.origin != null && !ACCEPTANCE_ORIGINS.has(item.origin)) throw badRequest('payload_invalid', 'acceptance origin must be owner or ai');
    return { id: item.id, text: text(item.text, 'acceptance text', 300, false), check: item.check == null ? null : text(item.check, 'acceptance check', 600, true),
      status, note: item.note ?? null, checkedAt: item.checkedAt ?? null, ...(item.origin ? { origin: item.origin } : {}) };
  });
  if (new Set(items.map((item) => item.id)).size !== items.length) throw badRequest('payload_invalid', 'acceptance ids must be distinct');
  return items;
}

// Merge Monet status updates into a requirement's existing acceptance items, preserving each item's
// text, check, and origin verbatim. Unknown IDs fail closed instead of inventing criteria.
export function mergeAcceptanceUpdates(current = [], { acceptance, acceptAll = false, defaultNote = null, iso } = {}) {
  const list = Array.isArray(current) ? current : [];
  if (acceptAll !== undefined && typeof acceptAll !== 'boolean') {
    throw badRequest('payload_invalid', 'acceptAll must be a boolean');
  }
  if (acceptAll && acceptance !== undefined) {
    throw badRequest('payload_invalid', 'specify either acceptance or acceptAll, not both');
  }
  if (defaultNote !== null && defaultNote !== undefined && !oneLine(defaultNote, 200)) {
    throw new BridgeError(422, 'requirement_note_invalid', 'note must be a single line of at most 200 characters');
  }
  if (acceptAll) {
    if (!list.length) return null;
    return list.map((item) => ({
      ...item,
      status: 'passed',
      note: defaultNote ?? item.note ?? null,
      checkedAt: iso,
    }));
  }
  if (!Array.isArray(acceptance) || !acceptance.length || acceptance.length > MAX_ACCEPTANCE) {
    throw badRequest('payload_invalid', `acceptance must be a non-empty array of at most ${MAX_ACCEPTANCE} updates`);
  }
  const byId = new Map();
  for (const entry of acceptance) {
    if (!entry || typeof entry !== 'object' || Array.isArray(entry)) {
      throw badRequest('payload_invalid', 'each acceptance update must be an object');
    }
    if (Object.keys(entry).some((key) => !['id', 'status', 'note'].includes(key))) {
      throw badRequest('payload_invalid', 'acceptance updates only accept id, status and note');
    }
    if (typeof entry.id !== 'string' || !/^[A-Za-z0-9_-]{1,24}$/.test(entry.id)) {
      throw badRequest('payload_invalid', 'each acceptance update needs an id of 1-24 letters, digits, _ or -');
    }
    if (byId.has(entry.id)) throw badRequest('payload_invalid', 'acceptance update ids must be distinct');
    const st = entry.status ?? 'passed';
    if (!ACCEPTANCE_STATES.has(st)) throw badRequest('payload_invalid', 'acceptance status is open, passed or failed');
    if (entry.note !== undefined && entry.note !== null && !oneLine(entry.note, 200)) {
      throw new BridgeError(422, 'requirement_note_invalid', 'acceptance note must be a single line of at most 200 characters');
    }
    byId.set(entry.id, { status: st, note: entry.note });
  }
  const known = new Set(list.map((item) => item.id));
  const unknown = [...byId.keys()].filter((id) => !known.has(id));
  if (unknown.length) {
    throw new BridgeError(400, 'acceptance_id_unknown', `unknown acceptance ids: ${unknown.join(', ')}`, { details: { unknown } });
  }
  return list.map((item) => {
    const update = byId.get(item.id);
    if (!update) return item;
    const nextNote = update.note !== undefined ? update.note : (defaultNote ?? item.note ?? null);
    return { ...item, status: update.status, note: nextNote, checkedAt: iso };
  });
}

function parseDesign(raw) {
  if (raw === null) return null;
  if (!raw || typeof raw !== 'object' || Array.isArray(raw) || Object.keys(raw).some((key) => !['flowId', 'summary', 'advisedBy', 'staff', 'staffSynthesis'].includes(key))) {
    throw badRequest('payload_invalid', 'design holds flowId, summary, advisedBy, staff and optional staffSynthesis');
  }
  if (raw.flowId != null && !FLOW_ID.test(raw.flowId)) throw badRequest('payload_invalid', 'invalid design flowId');
  if (raw.summary != null && (typeof raw.summary !== 'string' || [...raw.summary].length > 600 || raw.summary.includes('\0'))) {
    throw badRequest('payload_invalid', 'design summary must be text up to 600 characters');
  }
  if (raw.advisedBy != null && (typeof raw.advisedBy !== 'string' || !/^[a-z0-9._-]{1,60}$/.test(raw.advisedBy))) throw badRequest('payload_invalid', 'invalid design advisedBy');
  const staff = raw.staff ?? [];
  if (!Array.isArray(staff) || staff.length > 8 || !staff.every((id) => typeof id === 'string' && /^[a-z0-9_-]{1,24}$/.test(id))) {
    throw badRequest('payload_invalid', 'design staff lists up to 8 role ids');
  }
  let staffSynthesis;
  if (raw.staffSynthesis !== undefined) {
    if (!Array.isArray(raw.staffSynthesis) || raw.staffSynthesis.length > 8) {
      throw badRequest('payload_invalid', 'design staffSynthesis lists up to 8 entries');
    }
    const seenRoles = new Set();
    staffSynthesis = raw.staffSynthesis.map((entry) => {
      if (!entry || typeof entry !== 'object' || Array.isArray(entry)) throw badRequest('payload_invalid', 'invalid design staffSynthesis entry');
      if (typeof entry.role !== 'string' || !/^[a-z0-9_-]{1,24}$/.test(entry.role)) throw badRequest('payload_invalid', 'invalid design staffSynthesis role');
      if (seenRoles.has(entry.role)) throw badRequest('payload_invalid', 'design staffSynthesis roles must be distinct');
      seenRoles.add(entry.role);
      if (!['adopted', 'modified', 'rejected'].includes(entry.decision)) throw badRequest('payload_invalid', 'invalid design staffSynthesis decision');
      if (typeof entry.rationale !== 'string' || !entry.rationale.trim() || [...entry.rationale].length > 400 || entry.rationale.includes('\0')) {
        throw badRequest('payload_invalid', 'invalid design staffSynthesis rationale');
      }
      return { role: entry.role, decision: entry.decision, rationale: entry.rationale.trim() };
    });
  }
  return { flowId: raw.flowId ?? null, summary: raw.summary ?? null, advisedBy: raw.advisedBy ?? null, staff, ...(staffSynthesis !== undefined ? { staffSynthesis } : {}) };
}

// The flow's own fields. `author` is decided by the calling code, never read from a request body.
function designFields(next, body, author) {
  if (!DESIGN_FIELDS.some((key) => body[key] !== undefined)) return;
  if (!DESIGN_AUTHORS.has(author)) throw new BridgeError(403, 'requirement_design_forbidden', 'acceptance, design and flowId are written by the requirement flow only');
  if (body.acceptance !== undefined) next.acceptance = parseAcceptance(body.acceptance);
  if (body.design !== undefined) next.design = parseDesign(body.design);
  if (body.flowId !== undefined) {
    if (body.flowId !== null && !FLOW_ID.test(body.flowId)) throw badRequest('payload_invalid', 'invalid requirement flowId');
    next.flowId = body.flowId;
  }
}

// Completion by anyone but the owner needs every acceptance item passed (the owner may close a
// requirement by hand in the app). Read against the list this same change leaves behind.
function assertAcceptancePassed(acceptance, statusValue, author, flowId = null) {
  if (author === 'owner' || statusValue !== 'completed') return;
  // A requirement that came through the requirement flow cannot be completed without its acceptance list.
  if (flowId && (!Array.isArray(acceptance) || !acceptance.length)) {
    throw new BridgeError(422, 'acceptance_missing', 'a requirement of the requirement flow needs its acceptance items before completion');
  }
  if (!Array.isArray(acceptance)) return;
  const open = acceptance.filter((item) => item.status !== 'passed').map((item) => item.id);
  if (open.length) throw new BridgeError(422, 'acceptance_open', `acceptance items are not passed: ${open.join(', ')}`, { details: { open } });
}

function assertSurfaceAndDefectClosure(merged, statusValue, author) {
  if (author === 'owner' || statusValue !== 'completed') return;
  const surfaceEval = evaluateSurfaceTruth({ requirement: merged });
  if (!surfaceEval.ok) {
    throw new BridgeError(422, 'surface_truth_mismatch', formatSurfaceTruthError(surfaceEval), {
      details: { requirementId: merged.id ?? null, surfaceTruth: surfaceEval },
    });
  }
  const dl = merged.defectLoop;
  if (dl && dl.isOwnerCorrection === true) {
    const hasPrevention = Boolean(
      (typeof dl.antiRecurrenceRule === 'string' && dl.antiRecurrenceRule.trim())
      || (typeof dl.regressionTest === 'string' && dl.regressionTest.trim()),
    );
    if (!hasPrevention) {
      throw new BridgeError(
        422,
        'defect_loop_prevention_required',
        'owner-correction requirement cannot close without an antiRecurrenceRule or regressionTest',
        { details: { requirementId: merged.id ?? null, rootCauseClass: dl.rootCauseClass ?? null } },
      );
    }
    const hasIndependentVerify = Boolean(
      (typeof dl.independentVerifiedBy === 'string' && dl.independentVerifiedBy.trim())
      || merged.verifiedBy === 'reviewer'
      || merged.verifiedBy === CODE_VERIFIER
      || (Array.isArray(merged.surfaceProof) && merged.surfaceProof.some((p) => p?.verifiedBy === 'reviewer' || p?.verifiedBy === CODE_VERIFIER)),
    );
    if (!hasIndependentVerify) {
      throw new BridgeError(
        422,
        'defect_loop_independent_verify_required',
        'owner-correction requirement cannot close until independent verification passes',
        { details: { requirementId: merged.id ?? null, rootCauseClass: dl.rootCauseClass ?? null } },
      );
    }
  }
}

// Withdrawing must not be a way around acceptance or an owner-approval lock: only the owner
// (or the flow itself for non-locked flow requirements) removes them.
function assertWithdrawAllowed(item, author) {
  if (author === 'owner') return;
  if (isOwnerApprovalBlocked(item)) {
    throw new BridgeError(403, 'requirement_withdraw_forbidden', 'a locked requirement waiting for owner approval is withdrawn by the owner only');
  }
  if (DESIGN_AUTHORS.has(author)) return;
  if (item.flowId || (Array.isArray(item.acceptance) && item.acceptance.length)) {
    throw new BridgeError(403, 'requirement_withdraw_forbidden', 'a requirement of the requirement flow is withdrawn by the owner or the flow only');
  }
}

function logDenominator(project, at, delta, reason) {
  const fallback = delta === 1 ? '要件を追加' : '要件を取下げ';
  const line = reason === undefined ? fallback : text(reason, 'reason', 800, false);
  project.requirementDenominatorLog = [...(project.requirementDenominatorLog ?? []), { at, delta, reason: line }].slice(-20);
}

export function projectRequirements(project) {
  return (project.requirements ?? []).filter((item) => !item.withdrawnAt).sort((a, b) => a.order - b.order);
}

// A withdrawal sets `withdrawnAt` and keeps the stored `status` as history, so a raw
// `status !== 'completed'` count includes withdrawn rows (50 raw vs 16 open on 2026-12-10).
// Every open count reads this one predicate.
export function isOpenRequirement(item) {
  return Boolean(item) && typeof item === 'object' && !item.withdrawnAt && item.status !== 'completed';
}

export function isRequirementVerifiedComplete(item) {
  if (!item || typeof item !== 'object' || item.withdrawnAt || item.status !== 'completed') return false;
  if (!item.verifiedAt || !isRecordedVerifier(item.verifiedBy)) return false;
  if (Array.isArray(item.acceptance) && item.acceptance.some((a) => a && a.status !== 'passed')) return false;
  return true;
}

function parseAfterRequirementIds(raw, { selfId = null } = {}) {
  if (raw === null) return [];
  if (!Array.isArray(raw) || raw.length > MAX_PREREQUISITES) {
    throw badRequest('payload_invalid', `afterRequirementIds must be an array of at most ${MAX_PREREQUISITES} requirement IDs`);
  }
  const seen = new Set();
  const out = [];
  for (const id of raw) {
    if (typeof id !== 'string' || !REQUIREMENT_ID.test(id)) {
      throw badRequest('payload_invalid', 'each afterRequirementIds entry must be a valid requirement ID (req_...)');
    }
    if (selfId && id === selfId) {
      throw new BridgeError(400, 'requirement_dependency_cycle', `requirement ${selfId} cannot depend on itself`);
    }
    if (seen.has(id)) {
      throw badRequest('payload_invalid', 'afterRequirementIds must not contain duplicates');
    }
    seen.add(id);
    out.push(id);
  }
  return out;
}

function parseSequenceGroup(raw) {
  if (raw === null) return null;
  if (!oneLine(raw, 64)) {
    throw badRequest('payload_invalid', 'sequenceGroup must be null or a single-line string up to 64 characters');
  }
  return raw.trim();
}

function parseSequenceOrder(raw) {
  if (raw === null) return null;
  if (!Number.isInteger(raw) || raw < 1 || raw > 1000) {
    throw badRequest('payload_invalid', 'sequenceOrder must be null or an integer between 1 and 1000');
  }
  return raw;
}

function assertNoDependencyCycle(activeRequirements, targetId, nextDeps) {
  if (!targetId || !Array.isArray(nextDeps) || !nextDeps.length) return;
  const graph = new Map();
  for (const req of activeRequirements ?? []) {
    if (!req || !req.id || req.withdrawnAt) continue;
    graph.set(req.id, req.id === targetId ? nextDeps : (Array.isArray(req.afterRequirementIds) ? req.afterRequirementIds : []));
  }
  graph.set(targetId, nextDeps);
  const visiting = new Set();
  const stack = [...nextDeps];
  while (stack.length) {
    const cur = stack.pop();
    if (cur === targetId) {
      throw new BridgeError(409, 'requirement_dependency_cycle', `dependency cycle detected involving ${targetId}`);
    }
    if (visiting.has(cur)) continue;
    visiting.add(cur);
    const deps = graph.get(cur);
    if (Array.isArray(deps)) {
      for (const dep of deps) stack.push(dep);
    }
  }
}

function applySequenceFields(next, body, { selfId = null, activeRequirements = [] } = {}) {
  if (body.afterRequirementIds !== undefined) {
    const parsed = parseAfterRequirementIds(body.afterRequirementIds, { selfId });
    if (selfId) assertNoDependencyCycle(activeRequirements, selfId, parsed);
    next.afterRequirementIds = parsed;
  }
  if (body.sequenceGroup !== undefined) {
    next.sequenceGroup = parseSequenceGroup(body.sequenceGroup);
  }
  if (body.sequenceOrder !== undefined) {
    next.sequenceOrder = parseSequenceOrder(body.sequenceOrder);
  }
}

function indexActiveRequirements(allProjects) {
  const byId = new Map();
  const byGroup = new Map();
  for (const proj of allProjects ?? []) {
    if (!proj || proj.archivedAt) continue;
    for (const req of projectRequirementsRaw(proj)) {
      if (req.withdrawnAt || !req.id) continue;
      byId.set(req.id, { projectId: proj.id, requirement: req });
      if (typeof req.sequenceGroup === 'string' && req.sequenceGroup.trim()) {
        const key = req.sequenceGroup.trim();
        let list = byGroup.get(key);
        if (!list) { list = []; byGroup.set(key, list); }
        list.push(req);
      }
    }
  }
  return { byId, byGroup };
}

export function sequenceStateFor(item, allProjects = [], index = null) {
  if (!item || typeof item !== 'object') return null;
  const deps = Array.isArray(item.afterRequirementIds) ? item.afterRequirementIds.filter((id) => typeof id === 'string' && REQUIREMENT_ID.test(id)) : [];
  const group = typeof item.sequenceGroup === 'string' && item.sequenceGroup.trim() ? item.sequenceGroup.trim() : null;
  const order = Number.isInteger(item.sequenceOrder) ? item.sequenceOrder : null;
  if (!deps.length && !group) return null;
  const resolved = index ?? indexActiveRequirements(allProjects);
  const satisfiedBy = [];
  const blockedBy = [];
  for (const depId of deps) {
    const entry = resolved.byId.get(depId);
    if (entry && isRequirementVerifiedComplete(entry.requirement)) satisfiedBy.push(depId);
    else blockedBy.push(depId);
  }
  const activeGroupSiblings = [];
  if (group) {
    for (const sib of resolved.byGroup.get(group) ?? []) {
      if (sib.id === item.id || sib.withdrawnAt || sib.status === 'completed') continue;
      if (sib.status === 'in_progress' || sib.status === 'awaiting_decision' || (Array.isArray(sib.sessionIds) && sib.sessionIds.length > 0)) {
        activeGroupSiblings.push(sib.id);
      }
    }
  }
  const ready = item.status === 'not_started' && !item.withdrawnAt && blockedBy.length === 0 && activeGroupSiblings.length === 0;
  let label;
  if (item.status === 'completed') label = '完了済み';
  else if (item.status === 'in_progress') label = '順次実行中';
  else if (item.status === 'awaiting_decision') label = '判断待ち';
  else if (blockedBy.length > 0) label = `Veritas検収待ち（前提${blockedBy.length}件）`;
  else if (activeGroupSiblings.length > 0) label = `順番待機中（同グループ実行中${activeGroupSiblings.length}件）`;
  else label = '前提検収済み・実行可能';
  return {
    group,
    order,
    afterRequirementIds: deps,
    blockedBy,
    satisfiedBy,
    activeGroupSiblings,
    ready,
    trigger: 'veritas_verified',
    label,
  };
}

export function summarizeSequenceStates(requirements, allProjects = []) {
  const index = indexActiveRequirements(allProjects);
  let queued = 0;
  let waitingPrereq = 0;
  let ready = 0;
  const groups = new Set();
  for (const item of requirements ?? []) {
    if (!isOpenRequirement(item)) continue;
    const state = sequenceStateFor(item, allProjects, index);
    if (!state) continue;
    if (state.group) groups.add(state.group);
    if (item.status === 'not_started') {
      queued += 1;
      if (state.ready) ready += 1;
      else waitingPrereq += 1;
    }
  }
  return { queued, waitingPrereq, ready, groups: [...groups].sort() };
}

// Open requirements across projects (archived projects excluded unless asked), plus how
// many non-completed rows were left out as withdrawn, so a raw count can be reconciled.
export function openRequirementsSummary(projects, { includeArchived = false } = {}) {
  const items = [];
  const byStatus = {};
  let withdrawnExcluded = 0;
  const seqIndex = indexActiveRequirements(projects);
  for (const project of projects ?? []) {
    if (!project || (project.archivedAt && !includeArchived)) continue;
    for (const item of projectRequirementsRaw(project)) {
      if (item.status === 'completed') continue;
      if (item.withdrawnAt) { withdrawnExcluded += 1; continue; }
      byStatus[item.status] = (byStatus[item.status] ?? 0) + 1;
      const sequenceState = sequenceStateFor(item, projects, seqIndex);
      items.push({ projectId: project.id, projectName: project.name ?? null, id: item.id, title: item.title ?? '', status: item.status,
        sessionIds: item.sessionIds ?? [], flowId: item.flowId ?? null, updatedAt: item.updatedAt ?? null,
        dotsStatus: dotsStatusOf(item), dotsUsage: normalizeDotsUsage(item),
        ...(Array.isArray(item.afterRequirementIds) && item.afterRequirementIds.length ? { afterRequirementIds: item.afterRequirementIds } : {}),
        ...(item.sequenceGroup ? { sequenceGroup: item.sequenceGroup } : {}),
        ...(Number.isInteger(item.sequenceOrder) ? { sequenceOrder: item.sequenceOrder } : {}),
        ...(sequenceState ? { sequenceState } : {}) });
    }
  }
  return { open: items.length, byStatus, byDotsStatus: summarizeDotsStatuses(items.map((r) => r.dotsStatus)), withdrawnExcluded, items };
}

function projectRequirementsRaw(project) {
  return (Array.isArray(project.requirements) ? project.requirements : []).filter((item) => item && typeof item === 'object')
    .sort((a, b) => (a.order ?? 0) - (b.order ?? 0));
}

function text(raw, field, bytes, optional) {
  if (optional && raw === null) return null;
  if (typeof raw !== 'string' || raw.includes('\0') || Buffer.byteLength(raw) > bytes || (!optional && !raw.trim())) {
    throw badRequest('payload_invalid', `${field} must be ${optional ? 'null or ' : ''}text up to ${bytes} bytes`);
  }
  return optional && !raw.trim() ? null : raw;
}

export const parseProgressNote = (raw) => text(raw, 'progressNote', 2048, true);

function fields(body, allowed) {
  if (!Object.keys(body).length || Object.keys(body).some((key) => !allowed.includes(key))) {
    throw badRequest('payload_invalid', `expected fields: ${allowed.join(', ')}`);
  }
}

function status(raw) {
  if (!STATES.has(raw)) throw badRequest('payload_invalid', 'invalid requirement status');
  return raw;
}

function sessionIds(raw, belongs) {
  if (!Array.isArray(raw) || raw.length > MAX_SESSIONS || !raw.every((id) => typeof id === 'string' && SESSION_ID_PATTERN.test(id))
    || new Set(raw).size !== raw.length) {
    throw badRequest('payload_invalid', `sessionIds must contain at most ${MAX_SESSIONS} distinct Bridge session IDs`);
  }
  if (!raw.every(belongs)) throw conflict('session_project_mismatch', 'assign each linked session to this project first');
  return raw;
}

export function changeRequirement(project, { action, id, body, iso, belongs, author = 'owner' }) {
  const active = projectRequirements(project);
  if (action === 'order') {
    fields(body, ['ids']);
    const byId = new Map(active.map((item) => [item.id, item]));
    if (!Array.isArray(body.ids) || body.ids.length !== active.length
      || new Set(body.ids).size !== active.length || !body.ids.every((key) => byId.has(key))) {
      throw badRequest('payload_invalid', 'ids must be a permutation of all current requirements');
    }
    let changed = false;
    body.ids.forEach((key, index) => {
      const item = byId.get(key);
      if (item.order !== index) { changed = true; item.order = index; item.updatedAt = iso; }
    });
    return changed;
  }
  if (action === 'add') {
    fields(body, ['title', 'details', 'source', 'status', 'sessionIds', 'reason', ...VERIFY_FIELDS, ...DESIGN_FIELDS, ...APPROVAL_FIELDS, ...DOTS_FIELDS, ...SEQUENCE_FIELDS]);
    if (!SOURCES.has(body.source)) throw badRequest('payload_invalid', 'source must be owner or ai');
    const nextStatus = body.status === undefined ? 'not_started' : status(body.status);
    if (nextStatus !== 'completed' && active.filter(isOpenRequirement).length >= MAX_OPEN_REQUIREMENTS) {
      throw conflict('requirement_limit', `a project holds up to ${MAX_OPEN_REQUIREMENTS} open requirements`);
    }
    const next = {};
    verification(next, body, iso, author);
    designFields(next, body, author);
    approvalFields(null, next, body, iso, author);
    applySequenceFields(next, body, { activeRequirements: active });
    if (body.dotsUsage !== undefined) next.dotsUsage = parseDotsUsage(body.dotsUsage, iso, null);
    assertAcceptancePassed(next.acceptance, body.status, author, next.flowId ?? null);
    if (author === 'agent' && body.reason !== undefined) assertOwnerSurface(body.reason, 'reason');
    const nextSessions = body.sessionIds === undefined ? [] : sessionIds(body.sessionIds, belongs);
    const draft = {
      id: `req_${randomBytes(6).toString('hex')}`,
      title: text(body.title, 'title', 600, false),
      details: body.details === undefined ? null : text(body.details, 'details', 8192, true),
      source: body.source,
      status: nextStatus,
      sessionIds: nextSessions,
      order: (active.at(-1)?.order ?? -1) + 1,
      updatedAt: iso,
      ...next,
    };
    if (author !== 'owner' && isOwnerApprovalBlocked(draft) && (nextStatus === 'in_progress' || nextSessions.length > 0)) {
      assertOwnerApprovalUnlocked(draft);
    }
    assertSurfaceAndDefectClosure(draft, nextStatus, author);
    logDenominator(project, iso, 1, body.reason);
    (project.requirements ??= []).push(draft);
    return true;
  }
  const item = active.find((entry) => entry.id === id);
  if (!item) throw notFound('requirement not found');
  if (action === 'withdraw') {
    if (Object.keys(body).length) fields(body, ['reason']);
    assertWithdrawAllowed(item, author);
    if (author === 'agent' && body.reason !== undefined) assertOwnerSurface(body.reason, 'reason');
    logDenominator(project, iso, -1, body.reason);
    if (item.status === 'awaiting_decision') item.status = 'in_progress';
    item.withdrawnAt = item.updatedAt = iso;
    return true;
  }
  const next = {};
  if (action === 'attach') {
    assertOwnerApprovalUnlocked(item);
    next.sessionIds = sessionIds([...new Set([...item.sessionIds, body.sessionId])], belongs);
    if (item.status === 'not_started') next.status = 'in_progress';
  } else if (action === 'approval') {
    if (!APPROVAL_AUTHORS.has(author)) {
      throw new BridgeError(
        403,
        'owner_approval_unlock_forbidden',
        'only the owner or an explicit owner-authorized approval path may approve or unlock a locked requirement',
      );
    }
    fields(body, ['action', 'reason', 'ownerInstruction', 'approvedBy']);
    if (!['approve', 'unlock', 'lock'].includes(body.action)) {
      throw badRequest('payload_invalid', 'action must be approve, unlock or lock');
    }
    const reason = body.reason === undefined ? undefined : text(body.reason, 'reason', 600, true);
    const ownerInstruction = body.ownerInstruction === undefined ? undefined : text(body.ownerInstruction, 'ownerInstruction', 600, true);
    const approvedBy = body.approvedBy === undefined
      ? author
      : (typeof body.approvedBy === 'string' && body.approvedBy.trim() && body.approvedBy.length <= 64 && !/[\r\n\0]/u.test(body.approvedBy))
        ? body.approvedBy.trim()
        : (() => { throw badRequest('payload_invalid', 'approvedBy must be text up to 64 characters'); })();
    const note = ownerInstruction !== undefined ? ownerInstruction : (reason !== undefined ? reason : null);
    if (body.action === 'approve') {
      next.requiresOwnerApproval = true;
      next.ownerApprovalState = 'approved';
      next.ownerApprovedAt = iso;
      next.ownerApprovedBy = approvedBy;
      next.ownerApprovalNote = note;
    } else if (body.action === 'unlock') {
      next.requiresOwnerApproval = false;
      next.ownerApprovalState = 'none';
      next.ownerApprovedAt = null;
      next.ownerApprovedBy = approvedBy;
      next.ownerApprovalNote = note;
      next.approvalReason = null;
    } else {
      next.requiresOwnerApproval = true;
      next.ownerApprovalState = 'pending';
      next.ownerApprovedAt = null;
      next.ownerApprovedBy = null;
      next.ownerApprovalNote = null;
      if (reason !== undefined) next.approvalReason = reason;
    }
  } else {
    fields(body, ['title', 'details', 'status', 'sessionIds', ...VERIFY_FIELDS, ...DESIGN_FIELDS, ...APPROVAL_FIELDS, ...DOTS_FIELDS, ...SEQUENCE_FIELDS]);
    verification(next, body, iso, author);
    designFields(next, body, author);
    approvalFields(item, next, body, iso, author);
    applySequenceFields(next, body, { selfId: item.id, activeRequirements: active });
    if (body.dotsUsage !== undefined) next.dotsUsage = parseDotsUsage(body.dotsUsage, iso, item.dotsUsage ?? null);
    assertAcceptancePassed(next.acceptance ?? item.acceptance, body.status, author, next.flowId ?? item.flowId ?? null);
    // Replaying the same verified transition must not re-date the evidence.
    if (next.verifiedAt && next.verifiedBy === item.verifiedBy && next.note === item.note
      && (next.requestId === undefined || next.requestId === item.requestId) && item.verifiedAt) next.verifiedAt = item.verifiedAt;
    if (body.title !== undefined) {
      next.title = text(body.title, 'title', 600, false);
      if (item.source === 'owner' && next.title !== item.title) {
        throw conflict('requirement_title_locked', 'keep the owner’s original words and update details instead');
      }
    }
    if (body.details !== undefined) next.details = text(body.details, 'details', 8192, true);
    if (body.status !== undefined) next.status = status(body.status);
    if (body.sessionIds !== undefined) next.sessionIds = sessionIds(body.sessionIds, belongs);
    const merged = { ...item, ...next };
    // A reopened false positive cannot be re-certified by replaying the old
    // file inventory or by removing the correction flag in a separate patch.
    if (author !== 'owner' && item.defectLoop?.rootCauseClass === 'unverified_completion') {
      if (merged.defectLoop?.rootCauseClass !== 'unverified_completion' || !merged.defectLoop.isOwnerCorrection) {
        throw new BridgeError(422, 'recheck_required', 'keep the independent recheck on the corrected requirement');
      }
      if (next.status === 'completed' && item.status !== 'completed'
          && (!next.evidence?.trim() || next.evidence.trim() === item.evidence?.trim())) {
        throw new BridgeError(422, 'fresh_evidence_required', 'submit new outcome evidence with the independent recheck');
      }
    }
    assertSurfaceAndDefectClosure(merged, next.status ?? item.status, author);
    if (author !== 'owner' && isOwnerApprovalBlocked(merged)) {
      if (next.status === 'in_progress' || next.status === 'completed' || next.acceptance !== undefined) assertOwnerApprovalUnlocked(merged);
      if (next.sessionIds !== undefined) {
        const existingSessions = new Set(item.sessionIds ?? []);
        if (next.sessionIds.some((sid) => !existingSessions.has(sid))) assertOwnerApprovalUnlocked(merged);
      }
    }
  }
  if (!Object.keys(next).some((key) => JSON.stringify(next[key]) !== JSON.stringify(item[key]))) return false;
  Object.assign(item, next, { updatedAt: iso });
  return true;
}
