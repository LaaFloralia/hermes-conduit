// The requirement flow: owner requirement → staff expansion → design adviser →
// designed requirement with acceptance criteria and briefs → implementation
// sessions → Monet's verification → one report.
//
// Principle: code moves the state, models only produce bounded text. Every
// step reads the flow record, performs at most one side effect guarded by an
// idempotency key (a requestId, a decision requestId, a message id) and writes
// the next state with a compare-and-set, so a step can be retried or run twice
// without doing its work twice. A step that fails twice in a row with the same
// error stops the flow and tells Monet once; nothing loops.

import { dirname } from 'node:path';
import { BridgeError, badRequest, conflict, notFound } from '../errors.mjs';
import { decisionCategory, monetReviewHighRiskKind, ownerOnlyKind, parseOwnerImpact } from '../decisions/store.mjs';
import { assertValidDecisionMediaLinks } from '../decisions/links.mjs';
import { isOwnerSurface } from '../owner-surface.mjs';
import { assertOwnerApprovalUnlocked, isOwnerApprovalBlocked, projectRequirements, REQUIREMENT_ID, REQUEST_ID_PATTERN } from '../routes/project-requirements.mjs';
import { isVerified } from '../notify/completion-report.mjs';
import { decisionEvents, findingEvents, sessionEvent, stalledSessionEvent } from '../monet/events.mjs';
import { KEEP_MS, monetDigest } from '../monet/inbox.mjs';
import { buildLifecycleContextMap, DEFAULT_STALE_RUNNING_MS, isContinuousSessionRow, isSessionBusy, isStaleRunningSession, noteSignalsResidual } from '../sessions/lifecycle.mjs';
import { packetFor } from '../monet/evidence.mjs';
import { CODE_VERIFIER, GATE_HANDLER, gateChecks, hasGateCandidate, MAX_CODE_REWORK, reworkText, verificationSummary } from '../verify/gate.mjs';
import { acceptancePatch, MECHANICAL } from '../verify/laa-verify.mjs';
import { clampFlowLimits, needsAdvisor, pickAdvisor, RISKS, SHIPPED_LIMITS, SIZES } from './config.mjs';
import { createFailureIndex, proposeImprovement } from './failure-index.mjs';
import { detectStaffConflicts, parseDesign, parseSlip, parseVerdict } from './parse.mjs';
import { advisorRepair, advisorTask, clipBytes, packageTask, reworkPrompt, staffPrompt, synthesizeDesign, verifyPrompt } from './prompts.mjs';
import { mergeAcceptance } from './requirements.mjs';
import { reconcileCheckedReturns, returnTarget } from './closure.mjs';
import { routePackageProfile } from './routing.mjs';
import { isFixedWorkProfile } from '../sessions/assignment.mjs';
import { pickStaff, readRoster } from './staffing.mjs';
import { CLOSED_STATES, PACKAGE_ID } from './store.mjs';
import { candidateHash, checkCandidateTransfer, evaluateVerificationStages, extractOriginalItems, missingStagesMessage, selectVerifierRoute } from './verify-stages.mjs';
import { evaluateSurfaceTruth, extractRequestedSurfaces, formatSurfaceTruthError } from './surface-truth.mjs';
import { FLOW_SETTLED, settledFlowDecisions } from '../decisions/settled.mjs';
import { collectPinnedSets, hasPinnedInTree, isPinnedLabel, isSessionRowPinned } from '../sessions/pin-guard.mjs';

// A temporary Gemini API override maps every allowed profile to pi-api-*; the seat gate stands aside then.
const apiOverrideRoutes = (cfg) => (cfg.implementation?.allowedProfiles ?? []).some((id) => id.startsWith('pi-api-'));

const ROOT = '/Users/laa';
const ACTIVE = ['dispatching', 'verifying'];
const STAFF_DONE = ['done', 'absent', 'timeout'];
const PACKAGE_BUSY = ['running', 'returned', 'blocked'];
const PACKAGE_DONE = ['verified', 'waived'];
const PACKAGE_SETTLED = ['verified', 'waived', 'stopped'];
const NO_RETRY = ['model_choice_invalid', 'profile_unsupported', 'payload_invalid', 'project_default_unavailable', 'owner_approval_required'];
const ORPHAN_ARCHIVE_INTERVAL_MS = 5 * 60_000;
const SESSION_RECONCILE_INTERVAL_MS = 60_000;
const NOTED_REVIEW_REENTRY_MS = 10 * 60_000;
const MISSING_SESSION_GRACE_MS = 60_000;
const TERMINAL_NOTED_RE = /統合|アーカイブ|削除済み|照合済みの同一作業包|免除済み|停止済み/u;
const CAPACITY_NOTICE_RE = /^\s*\[Notice\]\s*Waiting for Mac mini capacity\b/i;
const MAX_EMPTY_RETRIES = 2;
const CLOSED_FOLLOWUP_STATUSES = new Set(['completed', 'cancelled', 'completed_pending_owner']);
const isEmptyOrCapacityOnly = (text) => typeof text !== 'string' || !text.trim() || CAPACITY_NOTICE_RE.test(text.trim());
const isSessionCapacityWaiting = (row) => Boolean(row && (row.waiting || (Number(row.queued) > 0 && row.phase !== 'error')));
const chars = (value, max) => { const all = [...String(value ?? '')]; return all.length > max ? `${all.slice(0, max - 1).join('')}…` : all.join(''); };
const codeOf = (error) => (error instanceof BridgeError ? error.code : error?.message && /^[a-z0-9_:.-]{1,80}$/i.test(error.message) ? error.message : 'internal_error');

export function createFlowPipeline({ flows, inbox, requirements, projects, sessionStore, decisionStore, decisions = null, findingStore = null,
  followupStore = null, runners, config, reporter = null, onMonetEvent = null, verifyGate = null, failureIndex = null, now = () => Date.now(), log = null }) {
  const stamp = () => new Date(now()).toISOString();
  const busy = new Set();
  const background = new Set();
  const report = (event, fields = {}) => { try { log?.({ level: 'info', event, ...fields }); } catch { /* Logging never fails a step. */ } };
  const track = (promise) => { const p = promise.catch(() => {}).finally(() => background.delete(p)); background.add(p); return p; };
  const resolvedFailureIndex = failureIndex ?? (flows?.file ? createFailureIndex({ dir: dirname(flows.file), now }) : null);

  function activeGuards(cfg = config()) {
    const rawLim = cfg?.guards?.limits ?? {};
    const limits = clampFlowLimits({
      maxRunningPackages: Math.min(cfg?.maxRunningPackages ?? SHIPPED_LIMITS.maxRunningPackages, rawLim.maxRunningPackages ?? SHIPPED_LIMITS.maxRunningPackages),
      maxRework: Math.min(cfg?.maxRework ?? SHIPPED_LIMITS.maxRework, rawLim.maxRework ?? SHIPPED_LIMITS.maxRework),
      maxWaitMinutes: rawLim.maxWaitMinutes ?? SHIPPED_LIMITS.maxWaitMinutes,
    });
    const rawMaxVerdict = cfg?.maxVerdictDecisions;
    const maxVerdictDecisions = Number.isInteger(rawMaxVerdict)
      ? Math.min(Math.max(rawMaxVerdict, 0), SHIPPED_LIMITS.maxVerdictDecisions)
      : SHIPPED_LIMITS.maxVerdictDecisions;
    const rawFi = cfg?.guards?.failureIndex ?? {};
    const shippedFi = SHIPPED_LIMITS.failureIndex;
    return {
      failureIndex: {
        enabled: rawFi.enabled === true,
        maxEntries: Number.isInteger(rawFi.maxEntries) && rawFi.maxEntries >= 1 ? Math.min(rawFi.maxEntries, shippedFi.maxEntries) : shippedFi.maxEntries,
        maxAgeDays: Number.isInteger(rawFi.maxAgeDays) && rawFi.maxAgeDays >= 1 ? Math.min(rawFi.maxAgeDays, shippedFi.maxAgeDays) : shippedFi.maxAgeDays,
        maxPerPrompt: Number.isInteger(rawFi.maxPerPrompt) && rawFi.maxPerPrompt >= 0 ? Math.min(rawFi.maxPerPrompt, shippedFi.maxPerPrompt) : shippedFi.maxPerPrompt,
      },
      multiStageVerify: {
        enabled: cfg?.guards?.multiStageVerify?.enabled === true,
      },
      limits,
      maxVerdictDecisions,
    };
  }
  const reworkLimit = (pkg, guards) => guards.limits.maxRework + (pkg?.reworkGrants ?? 0);

  const ownerTextsOf = (flow, requirement) => [
    flow?.request?.title,
    flow?.request?.details,
    flow?.request?.ownerText,
    requirement?.title,
    requirement?.details,
  ].filter((value) => typeof value === 'string' && value.trim());

  function recordFailureAndPropose(input, cfg = config()) {
    const guards = activeGuards(cfg);
    if (!guards.failureIndex.enabled || !resolvedFailureIndex) return null;
    try {
      // Findings retired (2026-12-12): record normalized failure signatures in
      // failure-index.json for retry guarding without emitting Findings cards.
      return resolvedFailureIndex.record({ ...input, limits: guards.failureIndex });
    } catch (error) {
      report('failure_index_record_failed', { code: codeOf(error) });
      return null;
    }
  }

  // --- failure rule ----------------------------------------------------------

  // First failure of a step: remember it and try again after `retryMs`. The same
  // error a second time: the flow stops and Monet is told once.
  function fail(flowId, step, error, { final = false } = {}) {
    const code = codeOf(error);
    let stopped = false;
    const flow = flows.update(flowId, (draft) => {
      if (CLOSED_STATES.includes(draft.state)) return;
      const same = draft.failure?.step === step && draft.failure.code === code;
      draft.failure = { step, code, count: same ? draft.failure.count + 1 : 1, at: stamp() };
      draft.retryAt = error?.retryAt ?? new Date(now() + config().retryMs).toISOString();
      if (final || draft.failure.count >= 2 || NO_RETRY.includes(code)) stopped = true;
    });
    report('flow_step_failed', { flowId, step, code });
    if (step.startsWith('dispatch:')) {
      const packageId = step.slice('dispatch:'.length);
      const pkg = flow.packages.find((item) => item.id === packageId) ?? null;
      recordFailureAndPropose({
        flowId,
        packageId,
        repo: pkg?.repo ?? flow.request?.repo ?? null,
        kind: 'package_failed',
        signature: `dispatch:${code}`,
        preconditions: { step, profile: pkg?.effectiveProfile ?? pkg?.profile ?? 'unknown', code },
        refutation: `Package ${packageId} starts cleanly or profile/quota precondition changes.`,
        evidence: `flow:${flowId}:${step}`,
        ownerTexts: ownerTextsOf(flow, null),
      });
    } else if (stopped) {
      recordFailureAndPropose({
        flowId,
        packageId: null,
        repo: flow.request?.repo ?? null,
        kind: 'package_failed',
        signature: `flow_failed:${step}:${code}`,
        preconditions: { step, state: flow.state, code },
        refutation: `Step ${step} completes without ${code}.`,
        evidence: `flow:${flowId}:${step}`,
        ownerTexts: ownerTextsOf(flow, null),
      });
    }
    if (!stopped) return flow;
    const closed = flows.advance(flowId, flow.state, 'failed', { retryAt: null, resume: null }, { note: `${step}: ${code}` }).flow;
    if (code !== 'package_stopped') track(archiveFlowSessions(closed, 'flow_failed'));
    inbox.offer({ kind: 'flow.step', key: `${flowId}:failed`, handler: 'monet', flowId, projectId: closed.projectId,
      requirementId: closed.requirementIds[0] ?? null, origin: 'laa-bridge',
      packet: { title: closed.request.title, step, code, state: 'failed' } });
    return closed;
  }
  const ok = { failure: null, retryAt: null };

  // --- intake ----------------------------------------------------------------

  function parseStart(input) {
    if (!input || typeof input !== 'object' || Array.isArray(input)) throw badRequest('flow_invalid', 'expected a JSON object');
    const allowed = ['projectId', 'requestId', 'requirementId', 'title', 'details', 'ownerText', 'size', 'risk', 'repo', 'refs', 'dryStaff'];
    if (Object.keys(input).some((key) => !allowed.includes(key))) throw badRequest('flow_invalid', `expected fields: ${allowed.join(', ')}`);
    const text = (value, field, bytes, optional) => {
      if (value == null || value === '') { if (optional) return null; throw badRequest('flow_invalid', `${field} is required`); }
      if (typeof value !== 'string' || value.includes('\0') || Buffer.byteLength(value) > bytes) throw badRequest('flow_invalid', `${field} must be text up to ${bytes} bytes`);
      return value.trim();
    };
    if (typeof input.projectId !== 'string' || !/^prj_[0-9a-f]{12}$/.test(input.projectId)) throw badRequest('flow_invalid', 'projectId is required');
    if (typeof input.requestId !== 'string' || !REQUEST_ID_PATTERN.test(input.requestId)) throw badRequest('flow_invalid', 'requestId is required (letters, digits, . _ : -)');
    let requirementId = null;
    if (input.requirementId !== undefined && input.requirementId !== null) {
      if (typeof input.requirementId !== 'string' || !REQUIREMENT_ID.test(input.requirementId)) throw badRequest('flow_invalid', 'invalid requirementId');
      requirementId = input.requirementId;
    }
    const size = input.size ?? 'M';
    if (!SIZES.includes(size)) throw badRequest('flow_invalid', 'size is S, M or L');
    const risk = input.risk ?? [];
    if (!Array.isArray(risk) || !risk.every((item) => RISKS.includes(item))) throw badRequest('flow_invalid', `risk lists any of: ${RISKS.join(', ')}`);
    const repo = text(input.repo, 'repo', 400, true);
    if (repo !== null && (!(repo === ROOT || repo.startsWith(`${ROOT}/`)) || repo.split('/').includes('..'))) throw badRequest('flow_invalid', `repo must be an absolute path under ${ROOT}`);
    const refs = input.refs ?? [];
    if (!Array.isArray(refs) || refs.length > 20 || !refs.every((item) => typeof item === 'string' && item.length <= 40)) throw badRequest('flow_invalid', 'refs lists up to 20 short references');
    const title = text(input.title, 'title', 600, false);
    // The title becomes the owner's requirement, shown to the owner as written.
    if (!isOwnerSurface(title)) throw new BridgeError(422, 'owner_surface_language', 'title: 社長の言葉（日本語）で入力してください。');
    return { projectId: input.projectId, requestId: input.requestId, requirementId, size, risk: [...new Set(risk)], dryStaff: input.dryStaff === true,
      request: { title, details: text(input.details, 'details', 8192, true), ownerText: text(input.ownerText, 'ownerText', 8192, true), repo, refs } };
  }

  async function start(input, { by = 'monet' } = {}) {
    const parsed = parseStart(input);
    const project = projects.get(parsed.projectId);
    if (!project) throw notFound('project not found');
    if (project.archivedAt) throw conflict('project_archived', 'choose an active project');
    const activeRequirements = projectRequirements(project);
    if (parsed.requirementId) {
      const target = activeRequirements.find((item) => item.id === parsed.requirementId);
      if (!target) throw notFound('requirement not found');
      assertOwnerApprovalUnlocked(target);
    } else {
      const matched = activeRequirements.find((item) => isOwnerApprovalBlocked(item)
        && ((item.requestId && item.requestId === parsed.requestId) || item.title.trim() === parsed.request.title.trim()));
      if (matched) assertOwnerApprovalUnlocked(matched);
    }
    const { flow, created } = flows.create({ ...parsed, by });
    if (flow.state === 'intake') await run(flow.id);
    // The consults start now, not at the next tick; the caller already has its answer.
    void run_(flow.id);
    return { flow: flows.get(flow.id), created };
  }

  function stepIntake(flow) {
    // A retry after a crash finds the requirement it already added by its flowId.
    let requirement = (flow.requirementId ? requirements.get(flow.projectId, flow.requirementId) : null)
      ?? requirements.list(flow.projectId).find((item) => item.flowId === flow.id) ?? null;
    if (requirement) {
      assertOwnerApprovalUnlocked(requirement);
      if (requirement.flowId !== flow.id || requirement.status === 'not_started') {
        requirement = requirements.update(flow.projectId, requirement.id, {
          flowId: flow.id,
          ...(requirement.status === 'not_started' ? { status: 'in_progress' } : {}),
        });
      }
    } else {
      requirement = requirements.add(flow.projectId, { title: flow.request.title, details: flow.request.details, source: 'owner',
        status: 'in_progress', requestId: flow.requestId, flowId: flow.id, reason: '要件フローで受付' });
    }
    const cfg = config();
    const staff = pickStaff({ request: flow.request, size: flow.size, risk: flow.risk, roster: readRoster(cfg.staff.rosterFile), max: cfg.staff.max, min: cfg.staff.min })
      .map((member) => ({ ...member, state: flow.dryStaff ? 'absent' : 'pending', reason: flow.dryStaff ? 'dry' : null, attempts: 0, startedAt: null, ms: 0 }));
    flows.advance(flow.id, 'intake', 'expanding', { requirementIds: [requirement.id], staff, ...ok }, { note: staff.map((row) => row.role).join(', ') || 'no staff' });
  }

  // --- staff expansion --------------------------------------------------------

  const staffRuns = new Map();
  function stepExpanding(flow) {
    const cfg = config();
    for (const row of flow.staff) {
      const key = `${flow.id}:${row.role}`;
      if (STAFF_DONE.includes(row.state) || staffRuns.has(key)) continue;
      // `running` without a live run means the Bridge restarted mid-consult.
      if (row.attempts >= 2) { flows.setStaff(flow.id, row.role, { state: row.state === 'running' ? 'timeout' : 'absent', reason: 'attempts_exhausted' }); continue; }
      flows.setStaff(flow.id, row.role, { state: 'running', attempts: row.attempts + 1, startedAt: stamp() });
      const consult = runners.runStaff({ member: row, prompt: staffPrompt({ member: row, flow }) })
        .then((result) => { flows.setStaff(flow.id, row.role, { ...result, startedAt: null }); }, () => { flows.setStaff(flow.id, row.role, { state: 'absent', reason: 'runner_failed' }); })
        .finally(() => { staffRuns.delete(key); void run_(flow.id); });
      staffRuns.set(key, consult);
      track(consult);
    }
    const current = flows.get(flow.id);
    if (!current.staff.every((row) => STAFF_DONE.includes(row.state))) return;
    const conflicts = detectStaffConflicts(current.staff);
    if (needsAdvisor(cfg, current) || conflicts.hasConflict) {
      const profile = pickAdvisor(cfg);
      const reason = !needsAdvisor(cfg, current) && conflicts.hasConflict ? 'staff_conflict' : null;
      flows.advance(flow.id, 'expanding', 'advising', { advisor: { profile, sessionId: null, state: 'pending', attempt: 0, repairs: 0, reason }, ...ok }, { note: reason ? `${profile} (${reason})` : profile });
    } else {
      applyDesign(current, synthesizeDesign({ flow: current, config: cfg }), { from: 'expanding', advisor: { profile: null, sessionId: null, state: 'skipped', reason: `size_${current.size}` } });
    }
  }

  // --- adviser ----------------------------------------------------------------

  async function archiveSessionSafe(
    sessionId,
    reason,
    { afterStop = false, pendingSessionIds = null, requireCompleteGate = false, checkSlipIfPresent = false, flow = null, pkg = null, event = null, verifier = null, verdictNote = null, lastText = null } = {},
  ) {
    if (!sessionId || typeof runners.archive !== 'function') return false;
    const row = sessionStore.get(sessionId);
    if (!row || row.archivedAt || row.daemonArchivedAt || row.daemonDeletedAt) return false;
    // Unconditional pin invariant: never auto-archive a pinned session, a session in a
    // pinned workspace, or a parent whose descendant is pinned.
    if (row.favorite === true || isPinnedLabel(row.labels)) {
      report('flow_session_auto_archive_blocked', { sessionId, reason, gate: 'pinned' });
      return false;
    }
    if (typeof sessionStore.all === 'function') {
      const allRows = sessionStore.all();
      const { pinnedWorkspaceIds, pinnedAgentIds } = collectPinnedSets(allRows);
      const byParent = new Map();
      for (const child of allRows) {
        if (!child?.parentId) continue;
        let list = byParent.get(child.parentId);
        if (!list) byParent.set(child.parentId, (list = []));
        list.push(child);
      }
      const tree = [row];
      const seenTree = new Set([row.id]);
      for (const cur of tree) {
        for (const child of byParent.get(cur.id) ?? []) {
          if (child?.id && !seenTree.has(child.id)) {
            seenTree.add(child.id);
            tree.push(child);
          }
        }
      }
      if (hasPinnedInTree(tree, { pinnedWorkspaceIds, pinnedAgentIds })) {
        report('flow_session_auto_archive_blocked', { sessionId, reason, gate: 'pinned_tree' });
        return false;
      }
      if (tree.some((child) => child !== row && !child.archivedAt && isSessionBusy(child))) return false;
    }
    // A stop request (or a stale stopped package) is never proof of idle.
    if (isSessionBusy(row) || row.paused || row.pausedAt || row.stopRequestedAt
      || ['paused', 'stop_unconfirmed'].includes(row.phase)) return false;
    if (decisions?.hasOpen?.(row)) return false;
    if (pendingSessionIds && pendingSessionIds.has(sessionId)) return false;
    if (requireCompleteGate || checkSlipIfPresent) {
      // Acceptance (including a mechanical pass) is not a post-Session review.
      // An orphan sweep must not race Veritas after the parent flow is reported.
      if (verifier !== 'reviewer') {
        report('flow_session_auto_archive_blocked', { sessionId, reason, gate: 'review_required' });
        return false;
      }
      const workSid = row.delegate?.sessionId ?? null;
      if (isContinuousSessionRow(row, [pkg?.title, pkg?.purpose, pkg?.completion])) {
        report('flow_session_auto_archive_blocked', { sessionId, reason, gate: 'continuous_session' });
        return false;
      }
      if (noteSignalsResidual(verdictNote)) {
        report('flow_session_auto_archive_blocked', { sessionId, reason, gate: 'verdict_note_has_residual' });
        return false;
      }
      if (lastText !== null || typeof runners.lastReply === 'function') {
        const replyText = lastText !== null ? lastText : (await runners.lastReply(sessionId).catch(() => '') ?? '');
        const parsed = parseSlip(replyText);
        if (requireCompleteGate && (!parsed.present || parsed.result !== 'done')) {
          report('flow_session_auto_archive_blocked', { sessionId, reason, gate: parsed.result ? `incomplete_slip:${parsed.result}` : 'slip_missing_done' });
          return false;
        }
        if (parsed.present && parsed.result !== 'done') {
          report('flow_session_auto_archive_blocked', { sessionId, reason, gate: `incomplete_slip:${parsed.result}` });
          return false;
        }
        if (parsed.hasResidual) {
          report('flow_session_auto_archive_blocked', { sessionId, reason, gate: 'slip_has_residual' });
          return false;
        }
        if (parsed.needsOwner) {
          report('flow_session_auto_archive_blocked', { sessionId, reason, gate: 'slip_needs_owner' });
          return false;
        }
      }
      if (requireCompleteGate) {
        const isMultiPkgHandoff = Boolean(
          flow && pkg && PACKAGE_DONE.includes(pkg.state)
          && (flow.packages ?? []).some((other) => other.requirementId === pkg.requirementId && other.id !== pkg.id && !PACKAGE_DONE.includes(other.state)),
        );
        const pid = row.projectId ?? flow?.projectId ?? event?.projectId ?? null;
        const linkedReqIds = new Set([event?.requirementId, row.requirementId, pkg?.requirementId].filter(Boolean));
        if (pid && (projects?.getView || projects?.get)) {
          const proj = typeof projects.getView === 'function' ? projects.getView(pid) : projects.get(pid);
          const reqs = proj ? projectRequirements(proj) : [];
          for (const req of reqs) {
            if (!req || req.withdrawnAt) continue;
            const reqSids = Array.isArray(req.sessionIds) ? req.sessionIds : [];
            const isLinked = linkedReqIds.has(req.id) || reqSids.includes(sessionId) || (workSid && reqSids.includes(workSid));
            if (!isLinked) continue;
            if (isMultiPkgHandoff && req.id === pkg.requirementId) continue;
            const hasOpenAcc = Array.isArray(req.acceptance) && req.acceptance.some((item) => !['passed', 'waived'].includes(item?.status));
            if (!['completed', 'cancelled', 'withdrawn'].includes(req.status) || hasOpenAcc) {
              report('flow_session_auto_archive_blocked', { sessionId, reason, gate: 'open_requirements', requirementId: req.id });
              return false;
            }
          }
        }
        if (followupStore && typeof followupStore.all === 'function') {
          const skeys = new Set([sessionId, workSid].filter(Boolean).map((v) => String(v).toLowerCase()));
          const followupRows = typeof followupStore.allView === 'function' ? followupStore.allView() : followupStore.all();
          for (const item of followupRows) {
            if (!item || CLOSED_FOLLOWUP_STATUSES.has(item.status)) continue;
            const fSids = [item.linkedSessionId, ...(Array.isArray(item.linkedSessionIds) ? item.linkedSessionIds : [])]
              .filter(Boolean).map((v) => String(v).toLowerCase());
            const targetReq = item.target?.requirementId ?? null;
            const matchesSid = fSids.some((sid) => skeys.has(sid));
            const matchesRequest = Boolean(item.linkedRequestId && row.requestId && item.linkedRequestId === row.requestId);
            const matchesReq = Boolean(targetReq && linkedReqIds.has(targetReq) && !(isMultiPkgHandoff && targetReq === pkg.requirementId));
            if (matchesSid || matchesRequest || matchesReq) {
              report('flow_session_auto_archive_blocked', { sessionId, reason, gate: 'open_followups', followupId: item.id });
              return false;
            }
          }
        }
      }
    }
    try {
      await runners.archive(sessionId);
      report('flow_session_auto_archived', { sessionId, reason });
      return true;
    } catch (error) {
      report('flow_session_auto_archive_failed', { sessionId, reason, code: codeOf(error) });
      return false;
    }
  }

  async function archiveFlowSessions(flow, reason, { stoppedIds = new Set(), includeStoppedPackages = false, pendingSessionIds = null } = {}) {
    if (!flow || typeof runners.archive !== 'function') return 0;
    const reopenable = flow.state === 'failed' && flow.failure?.code === 'package_stopped';
    const isPermanentlyClosed = CLOSED_STATES.includes(flow.state) && !reopenable;
    const pkgBySid = new Map();
    const ids = new Set();
    if (flow.advisor?.sessionId) {
      if (includeStoppedPackages || isPermanentlyClosed || flow.advisor.state !== 'running' || stoppedIds.has(flow.advisor.sessionId)) {
        ids.add(flow.advisor.sessionId);
      }
    }
    for (const pkg of flow.packages ?? []) {
      if (!pkg?.sessionId) continue;
      pkgBySid.set(pkg.sessionId, pkg);
      if (includeStoppedPackages || isPermanentlyClosed || PACKAGE_DONE.includes(pkg.state) || stoppedIds.has(pkg.sessionId)) {
        ids.add(pkg.sessionId);
      }
    }
    let count = 0;
    for (const sid of ids) {
      const pkg = pkgBySid.get(sid) ?? null;
      const afterStop = stoppedIds.has(sid);
      const checkSlipIfPresent = Boolean(pkg && !afterStop && reason !== 'flow_withdrawn' && pkg.state !== 'waived');
      if (await archiveSessionSafe(sid, reason, { afterStop, pendingSessionIds, checkSlipIfPresent, flow, pkg })) count += 1;
    }
    return count;
  }

  function sessionName(prefix, title) {
    const base = /｜/.test(title) && isOwnerSurface(title) ? title : `${prefix}｜${title}`;
    return clipBytes(base.replace(/\s+/gu, ' ').trim(), 96);
  }

  async function stepAdvising(flow) {
    const advisor = flow.advisor;
    if (advisor.state === 'pending') {
      const profile = advisor.profile || pickAdvisor(config());
      const nonce = advisor.launchNonce ? `:r${advisor.launchNonce}` : '';
      try {
        for (const rid of flow.requirementIds ?? []) assertOwnerApprovalUnlocked(requirements.get(flow.projectId, rid));
        const beganAt = stamp();
        const { sessionId } = await runners.startSession({ requestId: `${flow.id}:advise${advisor.attempt ? `:${advisor.attempt}` : ''}${nonce}`, projectId: flow.projectId, launchRole: 'advisor',
          profile, name: sessionName('設計', chars(flow.request.title, 24)), task: advisorTask({ flow, config: config() }) });
        flows.advance(flow.id, 'advising', 'advising', { advisor: { ...advisor, profile, sessionId, state: 'running', startedAt: beganAt, requireStaffSynthesis: true }, ...ok });
      } catch (error) {
        const code = codeOf(error);
        if (code === 'request_id_conflict' && (advisor.launchNonce ?? 0) < 5) {
          flows.advance(flow.id, 'advising', 'advising', { advisor: { ...advisor, profile, launchNonce: (advisor.launchNonce ?? 0) + 1, reason: `${profile}:request_id_conflict_retry` } });
          return;
        }
        // A quota block is not a retry of the same exhausted adviser: a usage limit
        // or a refused route moves to the next enabled one at once. An unreadable
        // meter (`probe_unavailable`) does not mean the quota is used up, so it
        // gets one retry on the same profile before the next enabled one is used.
        const probe = code === 'quota_exhausted' && error?.details?.kind === 'probe_unavailable'
          && !(flow.failure?.step === 'advise' && flow.failure?.code === 'quota_exhausted');
        const advance = code !== 'owner_approval_required'
          && (NO_RETRY.includes(code) || (code === 'quota_exhausted' && !probe));
        const next = advance ? pickAdvisor(config(), { after: profile }) : null;
        // This adviser cannot take a session now: the next enabled one is the configured fallback.
        if (next) flows.advance(flow.id, 'advising', 'advising', { advisor: { ...advisor, profile: next, attempt: advisor.attempt + 1, reason: `${profile}:${code}` }, ...ok });
        else fail(flow.id, 'advise', error, { final: code === 'owner_approval_required' });
      }
      return;
    }
    if (advisor.state === 'running') {
      const row = advisor.sessionId ? sessionStore.get(advisor.sessionId) : null;
      if (!row || row.archivedAt || row.daemonArchivedAt || row.daemonDeletedAt) {
        await consumeAdvisor(flow, { sessionId: advisor.sessionId, kind: 'session.returned', packet: { reconciled: true, archivedOrMissing: true } });
        return;
      }
      const offered = reconcileSession(flow, advisor.sessionId, 'advisor');
      // If the advisor already finished idle (e.g. a prior inbox event with this same
      // attentionTimestamp was acked as waiting_capacity or an interrupted repair),
      // harvest it directly instead of leaving the flow wedged forever.
      if (!offered?.created && row.attentionReason === 'finished' && ['awaiting_review', 'stopped'].includes(row.phase) && fresh(row, advisor)) {
        await consumeAdvisor(flow, { sessionId: advisor.sessionId, kind: 'session.returned', packet: { reconciled: true } });
      }
    }
  }

  // A design must read as owner text where it reaches the owner.
  function ownerTextProblem(design) {
    const owner = [...design.requirements.slice(1).map((item) => item.title), ...design.requirements.flatMap((item) => item.acceptance.map((entry) => entry.text)),
      ...design.ownerDecisions.flatMap((item) => [item.title, ...item.options])];
    return owner.every(isOwnerSurface) ? null : 'owner_facing_text_must_be_japanese (requirement titles, acceptance text, decision titles and options)';
  }

  async function consumeAdvisor(flow, event) {
    const advisor = flow.advisor;
    if (flow.state !== 'advising' || advisor?.sessionId !== event.sessionId) return 'stale';
    const cfg = config();
    const row = advisor.sessionId ? sessionStore.get(advisor.sessionId) : null;
    const doneStaff = (flow.staff ?? []).filter((item) => item.state === 'done');
    const staffRoles = doneStaff.map((item) => item.role);
    let parsed;
    if (event.kind === 'session.error') parsed = { ok: false, error: 'advisor_session_error', fatal: true };
    else {
      const text = await runners.lastReply(advisor.sessionId).catch(() => '');
      // An unstarted session waiting in laa-work's capacity queue shows phase=awaiting_review
      // with attentionReason=null and empty reply; never misclassify it as a finished/empty turn.
      if (event.packet?.reconciled === true && !event.packet?.archivedOrMissing && !text.trim() && !row?.attentionReason) {
        return 'waiting_capacity';
      }
      if (event.packet?.archivedOrMissing && !text.trim()) {
        parsed = { ok: false, error: 'advisor_session_gone', fatal: true };
      } else {
        parsed = parseDesign(text, {
          allowedProfiles: cfg.implementation.allowedProfiles,
          defaultProfile: cfg.implementation.defaultProfile,
          root: ROOT,
          staffRoles,
          staff: doneStaff,
          requireStaffSynthesis: advisor.requireStaffSynthesis === true && staffRoles.length > 0,
          requestTitle: flow.request?.title ?? null,
          requestDetails: flow.request?.details ?? null,
        });
        if (parsed.ok) { const problem = ownerTextProblem(parsed.design); if (problem) parsed = { ok: false, error: problem }; }
      }
    }
    if (parsed.ok) {
      applyDesign(flow, parsed.design, { from: 'advising', advisor: { ...advisor, state: 'done' } });
      await archiveSessionSafe(advisor.sessionId, 'advisor_done');
      return 'designed';
    }
    if (!parsed.fatal && advisor.repairs < 1) {
      // One repair: tell the adviser what was unusable and wait for its next return.
      const beganAt = stamp();
      await runners.send({ sessionId: advisor.sessionId, messageId: `${flow.id}:advise:repair`, text: advisorRepair(parsed.error, staffRoles) });
      flows.advance(flow.id, 'advising', 'advising', { advisor: { ...advisor, repairs: advisor.repairs + 1, reason: parsed.error, resumedAt: beganAt } });
      return 'repair';
    }
    const next = parsed.fatal ? pickAdvisor(cfg, { after: advisor.profile }) : null;
    if (next) {
      await archiveSessionSafe(advisor.sessionId, 'advisor_replaced');
      flows.advance(flow.id, 'advising', 'advising', { advisor: { profile: next, sessionId: null, state: 'pending', attempt: advisor.attempt + 1, repairs: 0, reason: `${advisor.profile}:${parsed.error}` } });
      return 'next_advisor';
    }
    // The repair was already this step's second chance.
    flows.update(flow.id, (draft) => { draft.advisor = { ...advisor, state: 'failed', reason: chars(parsed.error, 200) }; });
    await archiveSessionSafe(advisor.sessionId, 'advisor_failed');
    fail(flow.id, 'design', new Error(parsed.error.replace(/[^a-z0-9_:.-]/gi, '_').slice(0, 80)), { final: true });
    return 'failed';
  }

  // --- design → requirements, packages, decisions ------------------------------

  function applyDesign(flow, design, { from, advisor }) {
    const staffRoles = flow.staff.filter((row) => row.state === 'done').map((row) => row.role);
    const staffSynthesis = Array.isArray(design.staffSynthesis) ? design.staffSynthesis : [];
    const meta = { flowId: flow.id, summary: design.summary, advisedBy: advisor.state === 'done' ? advisor.profile : null, staff: staffRoles, ...(staffSynthesis.length ? { staffSynthesis } : {}) };
    const open = (items) => items.map((item) => ({ id: item.id, text: item.text, check: item.check ?? null, status: 'open' }));
    const existing = requirements.list(flow.projectId).filter((item) => item.flowId === flow.id);
    const ids = [];
    design.requirements.forEach((item, index) => {
      if (index === 0) {
        // The owner's words stay as the title; the design adds what "done" means.
        const id = flow.requirementIds[0];
        requirements.update(flow.projectId, id, { ...(item.details ? { details: item.details } : {}), acceptance: open(item.acceptance), design: meta, flowId: flow.id });
        ids.push(id);
        return;
      }
      const found = existing.find((row) => row.title === item.title && row.id !== flow.requirementIds[0]);
      ids.push((found ?? requirements.add(flow.projectId, { title: item.title, details: item.details, source: 'ai', requestId: flow.requestId, flowId: flow.id,
        acceptance: open(item.acceptance), design: meta, reason: '設計で要件を分けました' })).id);
    });
    const cfg = config();
    const synthesized = advisor.state !== 'done';
    const packages = design.packages.map((item) => {
      // The seat gate (routing.mjs) settles the adviser's profile before anything is stored.
      const seat = routePackageProfile(item, { request: flow.request, size: flow.size ?? flow.request?.size ?? null,
        allowedProfiles: cfg.implementation.allowedProfiles, apiOverride: apiOverrideRoutes(cfg), synthesized, claudeMax: cfg.claudeMax });
      return {
        id: item.id, requirementId: ids[item.requirement], title: item.title, profile: seat.profile, requestedProfile: item.requestedProfile ?? null,
        ...(seat.rule ? { profileRouting: { from: seat.from, to: seat.profile, rule: seat.rule, at: stamp() } } : {}),
        ...(item.xhighReason ? { xhighReason: item.xhighReason } : {}),
        repo: item.repo, owns: item.owns, after: item.after, purpose: item.purpose, completion: item.completion, scope: item.scope,
        verification: item.verification ?? '', prompt: item.prompt, task: null, sessionId: null, state: 'waiting', rework: 0, reworkGrants: 0, startedAt: null,
      };
    });
    const pending = design.ownerDecisions.map((item, index) => ({ key: `design:${index}`, purpose: 'design', packageId: null, id: null, title: item.title,
      summary: item.summary || item.title, options: item.options, recommended: item.recommended, impact: item.impact, answer: null }));
    flows.advance(flow.id, from, 'designed', { advisor, requirementIds: ids, packages, decisions: [...(flow.decisions ?? []), ...pending],
      design: { schema: design.schema, summary: design.summary, risks: design.risks, staffSynthesis, source: advisor.state === 'done' ? 'advisor' : 'synthesized' }, ...ok },
    { note: `${ids.length} requirement(s), ${packages.length} package(s)` });
  }

  // Flow-raised decisions reach the owner only for the four owner-only kinds
  // (physical, auth, trade, productionAdoption) or keep monet-review high-risk
  // kinds (money, publish, deletion, legal, scope) as filed. Unmarked,
  // delegable, or unknown 【必ず社長：K】 prefixes become 【任せられる】 while
  // retaining any declared kind in the text.
  function normalizeFlowImpact(impact) {
    const raw = typeof impact === 'string' ? impact.trim() : '';
    if (raw.startsWith('【任せられる】')) return raw;
    const parsed = parseOwnerImpact(raw);
    if (parsed) {
      if (ownerOnlyKind(parsed.kind) || monetReviewHighRiskKind(parsed.kind)) return raw;
      const rest = parsed.rest.trim();
      return rest ? `【任せられる】${parsed.kind}：${rest}` : `【任せられる】${parsed.kind}`;
    }
    return `【任せられる】${raw || '要件フローでの選択'}`;
  }

  // The board's own limits (title 60, summary 600, label 80, detail 200, impact 200 characters).
  function raiseDecision({ requestId, title, summary, options, recommended, impact, sessionId = null, name = null, origin = null }) {
    const marked = normalizeFlowImpact(impact);
    const body = { title: chars(title, 60), summary: chars(summary || title, 600), impact: chars(marked, 200), allowOther: true, requestId,
      options: options.map((label, index) => ({ label: chars(label, 80), detail: [...label].length > 80 ? chars(label, 200) : null, recommended: index === recommended })),
      source: { paseoAgentId: null, sessionId, name: name ? chars(name, 200) : null } };
    if (decisionCategory(marked).category === 'owner') {
      assertValidDecisionMediaLinks(body);
    }
    return decisionStore.add(body, [], { origin: origin ?? { kind: 'flow', purpose: 'verdict', flowId: null, packageId: null } }).decision;
  }

  function stepDesigned(flow) {
    const pending = flow.decisions.filter((item) => item.purpose === 'design' && !item.id);
    if (pending.length) {
      const made = new Map();
      for (const item of pending) {
        const decision = raiseDecision({ requestId: `${flow.id}:${item.key}`, title: item.title, summary: item.summary, options: item.options,
          recommended: item.recommended, impact: item.impact, name: `要件フロー｜${chars(flow.request.title, 40)}`,
          origin: { kind: 'flow', purpose: 'design', flowId: flow.id, packageId: null } });
        made.set(item.key, decision.id);
      }
      flows.advance(flow.id, 'designed', 'awaiting_decision', (draft) => {
        for (const item of draft.decisions) if (made.has(item.key)) item.id = made.get(item.key);
        return { resume: 'dispatching', ...ok };
      }, { note: `${pending.length} decision(s)` });
      return;
    }
    flows.advance(flow.id, 'designed', 'dispatching', ok);
  }

  // --- decisions ----------------------------------------------------------------

  const REWORK_LIMIT_TITLE = '手直しが収束しません';
  const IDENTICAL_RETRY_TITLE = '同一条件の失敗で再送を停止';
  const STOP_WORK_OPTION = 'この作業を止めて要件を見直す';
  const REWORK_OPTIONS = new Set(['直す範囲を絞ってもう一度手直しする', '前提や方針を変えて手直しする']);

  function resolveVerdictAction(entry, { label, optionIndex = undefined } = {}) {
    if (optionIndex === null) return 'rework';
    const chosen = typeof label === 'string' ? label.trim() : '';
    if (!chosen) return 'rework';
    if (Array.isArray(entry?.actions) && Array.isArray(entry?.options)) {
      const idx = entry.options.findIndex((opt) => opt === chosen || chars(opt, 80) === chosen);
      if (idx >= 0 && (entry.actions[idx] === 'stop' || entry.actions[idx] === 'rework')) {
        return entry.actions[idx];
      }
    }
    if (chosen === STOP_WORK_OPTION) return 'stop';
    if (REWORK_OPTIONS.has(chosen)) return 'rework';
    return 'rework';
  }

  function verdictBudgetExhausted(flow, packageId, guards) {
    const verdictEntries = (flow?.decisions ?? []).filter(
      (item) => item.purpose === 'verdict' && item.packageId === packageId && item.id,
    );
    if (verdictEntries.length >= guards.maxVerdictDecisions) return true;
    return verdictEntries.some(
      (item) => item.answer !== null && resolveVerdictAction(item, { label: item.answer }) === 'stop',
    );
  }

  function markDecisionDelivered(record) {
    if (record?.delivery?.state === 'stored' && record.delivery.messageId) {
      try { decisionStore.settle?.(record.id, record.delivery.messageId, 'delivered', null, { fromStored: true }); } catch { /* Best-effort status sync. */ }
    }
  }

  function dependsOnStopped(pkg, byId, visited = new Set()) {
    if (!pkg || visited.has(pkg.id)) return false;
    visited.add(pkg.id);
    for (const depId of pkg.after ?? []) {
      const dep = byId.get(depId);
      if (!dep) continue;
      if (dep.state === 'stopped') return true;
      if (dep.state === 'waiting' && dependsOnStopped(dep, byId, visited)) return true;
    }
    return false;
  }

  function closeIfStoppedFlow(flowId) {
    const current = flows.get(flowId);
    if (!current || CLOSED_STATES.includes(current.state)) return false;
    const stoppedPkg = current.packages.find((item) => item.state === 'stopped');
    if (!stoppedPkg) return false;
    const busyCount = current.packages.filter((item) => PACKAGE_BUSY.includes(item.state)).length;
    if (busyCount > 0) return false;
    const done = new Set(current.packages.filter((item) => PACKAGE_DONE.includes(item.state)).map((item) => item.id));
    const waiting = current.packages.filter((item) => item.state === 'waiting');
    const hasRunnable = waiting.some((item) => item.after.every((id) => done.has(id)));
    if (hasRunnable) return false;
    const byId = new Map(current.packages.map((item) => [item.id, item]));
    if (!waiting.every((item) => dependsOnStopped(item, byId))) return false;
    fail(flowId, `package:${stoppedPkg.id}`, new BridgeError(409, 'package_stopped', `package ${stoppedPkg.id} stopped`), { final: true });
    return true;
  }

  function stopPackage(flowId, packageId, { stopReason = 'decision_stop', note = null } = {}) {
    const before = flows.get(flowId);
    if (!before) return null;
    const target = before.packages.find((item) => item.id === packageId);
    if (!target || PACKAGE_DONE.includes(target.state)) return before;
    const at = stamp();
    flows.setPackage(flowId, packageId, (draft) => {
      if (PACKAGE_DONE.includes(draft.state)) return;
      Object.assign(draft, {
        state: 'stopped',
        stoppedAt: at,
        stopReason,
        ...(note ? { note: chars(note, 200) } : {}),
      });
    });
    if (target.requirementId) {
      try {
        const req = requirements.get(before.projectId, target.requirementId);
        if (req && req.status !== 'completed' && !req.withdrawnAt) {
          requirements.update(before.projectId, target.requirementId, { status: 'in_progress' }, 'bridge');
        }
      } catch { /* Requirement may be missing or withdrawn. */ }
    }
    inbox.offer({
      kind: 'flow.step',
      key: `${flowId}:${packageId}:stopped`,
      handler: 'monet',
      flowId,
      projectId: before.projectId,
      packageId,
      requirementId: target.requirementId ?? before.requirementIds[0] ?? null,
      origin: 'laa-bridge',
      packet: {
        title: before.request.title,
        packageId,
        packageTitle: target.title,
        state: 'package_stopped',
        stopReason,
        ...(note ? { note: chars(note, 200) } : {}),
      },
    });
    try { withdrawSettled(); } catch { /* Best-effort settlement. */ }
    if (!closeIfStoppedFlow(flowId)) resumeIfDecided(flowId);
    return flows.get(flowId);
  }

  function openVerdictDecision(flow, packageId, title) {
    const current = flows.get(flow.id) ?? flow;
    for (const item of current.decisions) {
      if (item.purpose !== 'verdict' || item.packageId !== packageId || item.title !== title || !item.id || decided(item)) continue;
      try { if (decisionStore.get(item.id).status === 'open') return { id: item.id, title: item.title }; } catch { /* Pruned: raise a new one. */ }
    }
    return null;
  }

  function answerText(record) {
    const a = record.answer;
    const who = a.answeredBy === 'monet' ? `Monetが回答しました。理由: ${a.reason}` : record.overturned ? '社長がMonetの回答を変更しました。こちらを優先してください。' : '社長が判断ボードで選びました。';
    return `【判断ボードの回答】「${record.title}」\n選択: ${a.label}${a.note ? `\n補足: ${a.note}` : ''}\n（${who}この判断で作業を続け、最後に返却票で返してください。）`;
  }

  // Record a board answer on the flow and act on it. Idempotent per delivery attempt.
  async function consumeDecision(flow, record) {
    const entry = flow.decisions.find((item) => item.id === record.id);
    if (!entry) return 'stale';
    // Withdrawn because its package, requirement or flow settled: it no longer
    // gates anything, so the flow goes on without sending an answer anywhere.
    if (record.status === 'withdrawn' && record.withdrawReason === FLOW_SETTLED) {
      if (!entry.settled) flows.update(flow.id, (draft) => {
        const item = draft.decisions.find((row) => row.id === record.id);
        delete item.blockedBy;
        item.settled = FLOW_SETTLED;
      });
      resumeIfDecided(flow.id);
      return 'settled';
    }
    const blocker = record.status === 'withdrawn' ? (record.withdrawReason === 'expired' ? 'expired' : 'withdrawn')
      : record.status === 'open' && record.deadline && Date.parse(record.deadline) <= now() ? 'expired'
      : record.deadline && record.answer?.answeredAt && Date.parse(record.answer.answeredAt) >= Date.parse(record.deadline) ? 'expired'
      : record.category === 'owner' && record.answer?.answeredBy === 'monet' ? 'owner_required' : null;
    if (blocker) {
      if (entry.blockedBy !== blocker) flows.update(flow.id, (draft) => {
        draft.decisions.find((row) => row.id === record.id).blockedBy = blocker;
      });
      return blocker;
    }
    if (record.status !== 'answered' || !record.answer) return 'open';
    const mark = `${record.id}:${record.delivery?.attempts ?? 0}`;
    if (entry.applied === mark) {
      markDecisionDelivered(record);
      return 'replayed';
    }
    const answeredAt = record.answer.answeredAt ?? stamp();
    if (entry.purpose === 'verdict') {
      const action = resolveVerdictAction(entry, { label: record.answer.label, optionIndex: record.answer.optionIndex });
      if (action === 'stop') {
        // Send nothing to the session: stop the package, restore requirement status, and notify Monet once.
        flows.update(flow.id, (draft) => {
          const item = draft.decisions.find((row) => row.id === record.id);
          delete item.blockedBy;
          Object.assign(item, { answer: record.answer.label, answeredBy: record.answer.answeredBy ?? 'owner', answeredAt, applied: mark });
        });
        stopPackage(flow.id, entry.packageId, { stopReason: 'decision_stop', note: record.answer.reason ?? record.answer.label });
        markDecisionDelivered(record);
        return 'stopped';
      }
      const pkg = flow.packages.find((item) => item.id === entry.packageId);
      if (pkg?.sessionId) await runners.send({ sessionId: pkg.sessionId, messageId: `${mark}:flow`, text: answerText(record) });
      if (pkg) {
        const req = requirements.get(flow.projectId, pkg.requirementId);
        if (req && req.status !== 'completed' && !req.withdrawnAt) {
          requirements.update(flow.projectId, pkg.requirementId, { status: 'in_progress' });
        }
      }
    }
    flows.update(flow.id, (draft) => {
      const item = draft.decisions.find((row) => row.id === record.id);
      delete item.blockedBy;
      Object.assign(item, { answer: record.answer.label, answeredBy: record.answer.answeredBy ?? 'owner', answeredAt, applied: mark });
      if (item.purpose === 'verdict') {
        const pkg = draft.packages.find((row) => row.id === item.packageId);
        if (pkg && !PACKAGE_DONE.includes(pkg.state)) {
          pkg.reworkGrants = (pkg.reworkGrants ?? 0) + 1;
          if (pkg.state === 'blocked' || (pkg.state === 'stopped' && record.overturned)) {
            const at = stamp();
            Object.assign(pkg, {
              state: 'running',
              resumedAt: at,
              ...(pkg.state === 'stopped' ? { reopenedAt: at, stopReason: null } : {}),
            });
          }
        }
      }
    });
    markDecisionDelivered(record);
    resumeIfDecided(flow.id);
    return 'applied';
  }

  const decided = (item) => !item.id || item.answer !== null || Boolean(item.settled);
  function resumeIfDecided(flowId) {
    const current = flows.get(flowId);
    if (current?.state === 'awaiting_decision' && current.decisions.every(decided)) {
      flows.advance(flowId, 'awaiting_decision', current.resume ?? 'verifying', { resume: null, ...ok });
    }
  }

  // A withdrawn board item is not an answer. If its exact scope has also
  // been withdrawn and every other scope is verified, the envelope has no
  // live work left. Retire only that envelope; never call withdraw() here:
  // it can stop workers, detach requirements or initiate Session archival.
  function retireWithdrawnWait(flow) {
    const pending = flow.decisions.filter((item) => !decided(item));
    if (!pending.length || !flow.packages.length || flow.advisor?.state === 'running'
        || flow.packages.some((p) => !['verified', 'blocked'].includes(p.state))) return false;
    const project = projects.get(flow.projectId);
    if (!project || project.archivedAt || !flow.requirementIds?.length) return false;
    const scopes = new Map((project.requirements ?? []).filter((r) => r.flowId === flow.id).map((r) => [r.id, r]));
    if (scopes.size !== flow.requirementIds.length || flow.requirementIds.some((id) => !scopes.has(id)
        || !flow.packages.some((p) => p.requirementId === id))) return false;
    const blocked = new Map();
    const pins = collectPinnedSets(sessionStore.all());
    for (const pkg of flow.packages) {
      const req = scopes.get(pkg.requirementId);
      if (!req || isOwnerApprovalBlocked(req)) return false;
      if (pkg.state === 'verified') {
        if (req.withdrawnAt || !isVerified(req)) return false;
        continue;
      }
      const session = pkg.sessionId && sessionStore.get(pkg.sessionId);
      if (!Number.isFinite(Date.parse(req.withdrawnAt)) || !session || session.phase !== 'awaiting_review'
          || session.archivedAt || session.daemonArchivedAt || session.daemonDeletedAt || session.stopRequestedAt
          || session.paused || session.pausedAt || session.protected || isSessionBusy(session)
          || isSessionRowPinned(session, pins) || decisions?.hasOpen?.(session)) return false;
      blocked.set(pkg.id, pkg);
    }
    if (blocked.size !== pending.length) return false;
    for (const item of pending) {
      const pkg = blocked.get(item.packageId);
      if (!pkg || item.purpose !== 'verdict' || item.applied) return false;
      let rec;
      try { rec = decisionStore.get(item.id); } catch { return false; }
      if (rec?.status !== 'withdrawn' || rec.answer || rec.withdrawReason === 'expired'
          || rec.origin?.kind !== 'flow' || rec.origin.flowId !== flow.id || rec.origin.packageId !== pkg.id
          || rec.origin.purpose !== 'verdict' || rec.source?.sessionId !== pkg.sessionId) return false;
      blocked.delete(pkg.id);
    }
    const result = flows.advance(flow.id, 'awaiting_decision', 'withdrawn', {
      retryAt: null, resume: null, withdrawalReason: 'withdrawn_verdict_scope',
    }, { by: 'bridge', note: 'withdrawn_verdict_scope' });
    if (result.moved) report('flow_withdrawn_scope_retired', { flowId: flow.id, count: pending.length });
    return result.moved;
  }

  async function stepAwaitingDecision(flow) {
    if (retireWithdrawnWait(flow)) return;
    // The scan normally delivers answers as events; this read covers a missed one.
    await Promise.all(flow.decisions.filter((item) => !decided(item)).map(async (item) => {
      let record = null;
      try { record = decisionStore.get(item.id); } catch { /* Pruned or unreadable: a later tick retries. */ }
      if (record) await consumeDecision(flows.get(flow.id), record);
    }));
    resumeIfDecided(flow.id);
  }

  // --- dispatch and verification ---------------------------------------------------

  // A session whose return the transition hook missed (a restart, an observation
  // that changed the phase first) is offered from its stored row, under the same key.
  function reconcileSession(flow, sessionId, role = 'package') {
    const row = sessionId ? sessionStore.get(sessionId) : null;
    if (!row || isSessionCapacityWaiting(row)) return null;
    const input = sessionEvent({ current: row, reconciled: true, hasOpenDecision: false });
    if (!input) return null;
    // A note acknowledges a message, not the package. Older versions moved
    // returned → running on a note, then fresh() suppressed this exact stamp
    // forever. Re-offer just the evidence check once, never restart a worker.
    if (role === 'package' && input.kind === 'session.returned' && row.phase === 'awaiting_review'
        && !isSessionBusy(row) && !row.paused && !row.pausedAt && !row.stopRequestedAt && !row.parentId
        && !row.archivedAt && !row.daemonArchivedAt && !row.daemonDeletedAt && !row.routine && row.attentionTimestamp) {
      const pkg = flow.packages.find((p) => p.sessionId === sessionId);
      if (pkg?.state === 'running' && pkg.resumedAt && !fresh(row, pkg)) {
        const prior = inbox.list({ kind: 'session.returned', limit: 500 }).findLast((e) => e.sessionId === sessionId);
        if (prior?.key === input.key && prior.flowId === flow.id && prior.packageId === pkg.id
            && prior.state === 'acked' && prior.verdict?.by === 'monet'
            && ['noted', 'not_mine'].includes(prior.verdict.verdict) && !prior.decisionId
            && Math.abs(Date.parse(prior.ackedAt) - Date.parse(pkg.resumedAt)) < 60_000
            && now() - Date.parse(prior.ackedAt) >= 10 * 60_000
            && !isSessionRowPinned(row, collectPinnedSets(sessionStore.all())) && !decisions?.hasOpen?.(row)) {
          const next = inbox.offer({ ...prior, key: `${input.key}:package-check`, packet: {
            ...input.packet, reconciled: true, packageCheckFor: prior.id, returnKey: input.key,
          } });
          flows.setPackage(flow.id, pkg.id, (p) => {
            if (p.state === 'running' && p.sessionId === sessionId) Object.assign(p, { state: 'returned', returnedAt: stamp() });
          });
          if (next.created) wake(next.event.id);
          return next;
        }
      }
    }
    const offered = offerSession({ ...input, packet: { ...input.packet, reconciled: true } }, row);
    if (offered.created && offered.event?.handler === 'pipeline') track(consume());
    return offered;
  }

  // Reconcile busy packages whose session was externally archived or deleted:
  // promote to `verified` if already verified, otherwise stop cleanly so the
  // flow cannot stay deadlocked in `verifying`/`dispatching` forever.
  function reconcileArchivedPackages(flow) {
    const busyPkgs = (flow?.packages ?? []).filter((pkg) => (pkg.state === 'running' || pkg.state === 'returned') && pkg.sessionId);
    if (!busyPkgs.length) return 0;
    let ackedReturns = null;
    const readAckedReturns = () => {
      if (ackedReturns === null) ackedReturns = inbox.list({ kind: 'session.returned', state: 'acked', limit: 200 });
      return ackedReturns;
    };
    let changed = 0;
    for (const pkg of busyPkgs) {
      const row = sessionStore.get(pkg.sessionId);
      const isGone = row
        ? Boolean(row.archivedAt || row.daemonArchivedAt || row.daemonDeletedAt)
        : Boolean(pkg.startedAt && Number.isFinite(Date.parse(pkg.startedAt)) && now() - Date.parse(pkg.startedAt) >= MISSING_SESSION_GRACE_MS);
      if (!isGone) continue;
      const sinceMs = Date.parse(pkg.resumedAt ?? pkg.startedAt ?? '') || 0;
      const verifiedEv = readAckedReturns().find((ev) =>
        ev.sessionId === pkg.sessionId
        && ev.verdict?.verdict === 'verified'
        && (!sinceMs || (Date.parse(ev.ackedAt ?? ev.at ?? '') || 0) >= sinceMs - 1000));
      const req = pkg.requirementId ? requirements.get(flow.projectId, pkg.requirementId) : null;
      if (verifiedEv || (req && isVerified(req))) {
        const at = verifiedEv?.ackedAt ?? req?.verifiedAt ?? stamp();
        const note = verifiedEv?.verdict?.note ?? req?.note ?? '検証済みセッションのアーカイブから同期';
        flows.setPackage(flow.id, pkg.id, (draft) => {
          if (draft.state === 'running' || draft.state === 'returned') {
            Object.assign(draft, { state: 'verified', verifiedAt: at, note: chars(note, 200) });
          }
        });
        changed += 1;
      } else {
        stopPackage(flow.id, pkg.id, {
          stopReason: 'session_archived_or_missing',
          note: '対象セッションがアーカイブまたは削除されたため作業包を停止しました',
        });
        changed += 1;
      }
    }
    return changed;
  }

  // A candidate remains returned (not verified). Only its explicitly dependent
  // final package on the same requirement can consume it, never another flow.
  function integrationFor(flow, pkg) {
    if (!pkg?.requirementId || pkg.state !== 'returned' || !ACTIVE.includes(flow.state)) return null;
    const targets = flow.packages.filter((p) => p.after?.includes(pkg.id));
    const [target] = targets;
    return targets.length === 1 && target.requirementId === pkg.requirementId && target.state === 'waiting'
      && !flow.packages.some((p) => p.after?.includes(target.id)) ? target : null;
  }

  // Re-derive from the checked receipt, including legacy rows that captured
  // a numeric branch suffix. Do not rewrite its historical evidence or hash.
  const candidateRef = ({ id, candidate }) => ({ id, hash: candidateHash(candidate.evidence) });

  function currentCandidate(flow, pkg, target, pins) {
    const c = pkg.candidate;
    if (!c || pkg.state !== 'returned' || target.id !== c.target || !target.after?.includes(pkg.id)
        || target.requirementId !== pkg.requirementId || !pkg.sessionId || pkg.sessionId !== c.sessionId) return false;
    let receipt;
    try { receipt = inbox.get(c.eventId); } catch { return false; }
    if (!candidateRef(pkg).hash || receipt?.state !== 'acked' || receipt.flowId !== flow.id || receipt.packageId !== pkg.id
        || receipt.sessionId !== c.sessionId || receipt.verdict?.verdict !== 'candidate_ready' || receipt.verdict.by !== 'monet'
        || receipt.verdict.evidence !== c.evidence || (c.hash && receipt.verdict.hash !== c.hash)) return false;
    const row = sessionStore.get(pkg.sessionId);
    return row?.phase === 'awaiting_review' && row.attentionTimestamp === c.stamp && !isSessionBusy(row)
      && !row.paused && !row.pausedAt && !row.stopRequestedAt && !row.archivedAt && !row.daemonArchivedAt
      && !row.daemonDeletedAt && !decisions?.hasOpen?.(row) && !isSessionRowPinned(row, pins);
  }

  async function stepActive(flow) {
    const cfg = config();
    const guards = activeGuards(cfg);
    reconcileArchivedPackages(flow);
    const afterReconcile = flows.get(flow.id);
    if (!afterReconcile || !ACTIVE.includes(afterReconcile.state)) return;
    for (const pkg of afterReconcile.packages) if (pkg.state === 'running') reconcileSession(afterReconcile, pkg.sessionId, 'package');
    while (true) {
      const current = flows.get(flow.id);
      if (!current || !ACTIVE.includes(current.state)) break;
      const done = new Set(current.packages.filter((item) => PACKAGE_DONE.includes(item.state)).map((item) => item.id));
      const transfers = new Map();
      if (current.packages.some((p) => p.candidate && p.state === 'returned')) {
        const pins = collectPinnedSets(sessionStore.all());
        for (const p of current.packages) {
          const target = p.candidate && integrationFor(current, p);
          if (target && currentCandidate(current, p, target, pins)) {
            transfers.set(p.id, target.id);
          }
        }
      }
      const running = current.packages.filter((item) => PACKAGE_BUSY.includes(item.state) && !transfers.has(item.id)).length;
      const ready = current.packages.find((item) => item.state === 'waiting'
        && item.after.every((id) => done.has(id) || transfers.get(id) === item.id));
      if (!ready || running >= guards.limits.maxRunningPackages) break;
      try {
        const reqRow = requirements.get(current.projectId, ready.requirementId);
        assertOwnerApprovalUnlocked(reqRow);
        // Queued packages designed before the seat gate existed get the same rule at dispatch.
        const seat = routePackageProfile(ready, { request: current.request, size: current.size ?? current.request?.size ?? null,
          allowedProfiles: cfg.implementation.allowedProfiles, apiOverride: apiOverrideRoutes(cfg),
          synthesized: current.design?.source === 'synthesized', claudeMax: cfg.claudeMax });
        if (seat.rule) {
          flows.setPackage(flow.id, ready.id, (draft) => Object.assign(draft, { profile: seat.profile,
            profileRouting: { from: seat.from, to: seat.profile, rule: seat.rule, at: stamp() } }));
          report('flow_package_profile_routed', { flowId: flow.id, packageId: ready.id, from: seat.from, to: seat.profile, rule: seat.rule });
          ready.profile = seat.profile;
        }
        // The brief is fixed before the first attempt, so a retry sends the same request.
        let task = ready.task;
        if (!task) {
          const knownFailures = guards.failureIndex.enabled && resolvedFailureIndex
            ? resolvedFailureIndex.match({ repo: ready.repo ?? current.request?.repo ?? null, packageId: ready.id, flowId: current.id,
              limit: guards.failureIndex.maxPerPrompt, limits: guards.failureIndex })
            : [];
          const candidates = current.packages.filter((p) => transfers.get(p.id) === ready.id).map(candidateRef);
          task = packageTask({ pkg: ready, design: current.design, requirement: reqRow, candidates,
            decisions: current.decisions.filter((item) => item.purpose === 'design'), knownFailures, config: cfg });
          flows.setPackage(flow.id, ready.id, (draft) => { draft.task = task; });
        }
        const beganAt = stamp();
        const nonce = ready.launchNonce ? `:r${ready.launchNonce}` : '';
        const { sessionId, session } = await runners.startSession({ requestId: `${flow.id}:${ready.id}${nonce}`, projectId: current.projectId, requirementId: ready.requirementId,
          profile: ready.profile, name: sessionName('実装', chars(ready.title, 28)), task });
        flows.setPackage(flow.id, ready.id, (draft, whole) => { Object.assign(draft, { sessionId, state: 'running', startedAt: beganAt,
          ...(session?.profile && session.profile !== ready.profile ? { effectiveProfile: session.profile } : {}),
          ...(session?.quotaSubstitution ? { quotaSubstitution: session.quotaSubstitution } : {}) }); Object.assign(whole, ok); });
      } catch (error) {
        // A design that named a profile the Session service cannot take now is not a reason to stop
        // the flow (model_choice_invalid was the most common dispatch failure): fall back once to
        // the configured implementation default before the failure rule applies. A fixed
        // subscription must wait rather than forwarding its instructions to another provider.
        const code = codeOf(error);
        if (code === 'request_id_conflict' && (ready.launchNonce ?? 0) < 3) {
          flows.setPackage(flow.id, ready.id, (draft) => Object.assign(draft, { launchNonce: (draft.launchNonce ?? 0) + 1 }));
          report('flow_package_request_id_conflict_retry', { flowId: flow.id, packageId: ready.id, launchNonce: (ready.launchNonce ?? 0) + 1 });
          return;
        }
        const fallback = cfg.implementation?.defaultProfile;
        const isMythos = typeof ready.profile === 'string' && ready.profile.startsWith('mythos-');
        if (!isMythos && !isFixedWorkProfile(ready.profile) && ['model_choice_invalid', 'profile_unsupported'].includes(code)
            && fallback && fallback !== ready.profile && !ready.profileFallback) {
          flows.setPackage(flow.id, ready.id, (draft) => Object.assign(draft, { profile: fallback, profileFallback: { from: ready.profile, code, at: stamp() } }));
          report('flow_package_profile_fallback', { flowId: flow.id, packageId: ready.id, from: ready.profile, to: fallback, code });
          return;
        }
        fail(flow.id, `dispatch:${ready.id}`, error);
        return;
      }
    }
    const after = flows.get(flow.id);
    if (!ACTIVE.includes(after.state)) return;
    if (closeIfStoppedFlow(flow.id)) return;
    const next = after.packages.some((item) => item.state === 'waiting') ? 'dispatching' : 'verifying';
    if (next !== after.state) flows.advance(flow.id, after.state, next, {});
  }

  // --- the step loop ------------------------------------------------------------

  async function step(flow) {
    switch (flow.state) {
      case 'intake': return stepIntake(flow);
      case 'expanding': return stepExpanding(flow);
      case 'advising': return stepAdvising(flow);
      case 'designed': return stepDesigned(flow);
      case 'awaiting_decision': return stepAwaitingDecision(flow);
      case 'dispatching': case 'verifying': return stepActive(flow);
      default: return undefined;
    }
  }

  // One step of one flow at a time. A call that arrives while a step is running
  // (a staff consult finishing, an event) asks for one more pass instead of overlapping it.
  const again = new Set();
  async function run(flowId) {
    if (busy.has(flowId)) { again.add(flowId); return; }
    busy.add(flowId);
    try {
      do {
        again.delete(flowId);
        const flow = flows.get(flowId);
        if (!flow || CLOSED_STATES.includes(flow.state)) return;
        if (flow.retryAt && Date.parse(flow.retryAt) > now()) return;
        try { await step(flow); } catch (error) { fail(flowId, 'step', error); }
      } while (again.has(flowId));
    } finally { busy.delete(flowId); again.delete(flowId); }
  }
  const run_ = (flowId) => track(run(flowId));

  // --- inbox feeding ----------------------------------------------------------------

  const readDecisionsView = () => (typeof decisionStore?.allView === 'function' ? decisionStore.allView() : decisionStore.all());

  function findBySession(sessionId) {
    const openFlows = typeof flows.listView === 'function' ? flows.listView({ open: true }) : flows.list({ open: true });
    for (const flow of openFlows) {
      if (flow.advisor?.sessionId === sessionId) return { flow: structuredClone(flow), role: 'advisor' };
      const pkg = flow.packages.find((item) => item.sessionId === sessionId);
      if (pkg) {
        const cloned = structuredClone(flow);
        return { flow: cloned, role: 'package', pkg: cloned.packages.find((item) => item.id === pkg.id) ?? structuredClone(pkg) };
      }
    }
    return null;
  }

  function findClosedStoppedBySession(sessionId) {
    const failedFlows = typeof flows.listView === 'function' ? flows.listView({ state: 'failed' }) : flows.list({ state: 'failed' });
    for (const flow of failedFlows) {
      if (flow.failure?.code !== 'package_stopped') continue;
      const pkg = flow.packages.find((item) => item.sessionId === sessionId && (item.state === 'stopped' || item.state === 'waived'));
      if (pkg) {
        const cloned = structuredClone(flow);
        return { flow: cloned, role: 'package', pkg: cloned.packages.find((item) => item.id === pkg.id) ?? structuredClone(pkg) };
      }
    }
    return null;
  }

  // A flow's session has returned only if the row changed after the flow last set
  // it to work. Without this, a row the sync has not refreshed yet (still showing
  // the turn before a rework or a repair message) would read as a second return.
  // On the very first turn (no resumedAt yet), allow up to 1s observe skew when
  // attentionReason === 'finished' so a fast return is never blinded by stamp order.
  const fresh = (row, working) => {
    const since = working?.resumedAt ?? working?.startedAt;
    if (!since) return true;
    const ts = Date.parse(row?.attentionTimestamp ?? row?.sourceUpdatedAt ?? row?.updatedAt ?? '') || 0;
    const sinceMs = Date.parse(since);
    if (!working?.resumedAt && row?.attentionReason === 'finished') return ts >= sinceMs - 1000;
    return ts > sinceMs;
  };

  const ACTIVE_FOLLOWUP_STATES = new Set(['in_progress', 'triggered', 'ready', 'waiting']);

  function findActiveFollowupForSession(sessionId, row = null, { requirementId = null, projectId = null } = {}) {
    if (!followupStore || typeof followupStore.all !== 'function') return null;
    const keys = new Set();
    for (const raw of [sessionId, row?.delegate?.sessionId]) {
      if (typeof raw === 'string' && raw.trim()) keys.add(raw.trim().toLowerCase());
    }
    const reqKey = typeof row?.requestId === 'string' && row.requestId.trim() ? row.requestId.trim() : null;
    if (keys.size === 0 && !reqKey && !requirementId) return null;
    let reqMatch = null;
    const followupRows = typeof followupStore.allView === 'function' ? followupStore.allView() : followupStore.all();
    for (const item of followupRows) {
      if (!item || !ACTIVE_FOLLOWUP_STATES.has(item.status)) continue;
      const linkedIds = [item.linkedSessionId, ...(Array.isArray(item.linkedSessionIds) ? item.linkedSessionIds : [])];
      if (keys.size > 0 && linkedIds.some((id) => typeof id === 'string' && keys.has(id.trim().toLowerCase()))) return item;
      if (reqKey && typeof item.linkedRequestId === 'string' && item.linkedRequestId.trim() === reqKey) return item;
      if (!reqMatch && requirementId && item.target?.requirementId === requirementId
        && (!projectId || !item.target?.projectId || item.target.projectId === projectId)) {
        reqMatch = item;
      }
    }
    return reqMatch;
  }

  function linkedFollowupsFor(event, session = null) {
    if (!followupStore || typeof followupStore.all !== 'function') return [];
    const seen = new Set();
    const out = [];
    const push = (item) => {
      if (!item || !item.id || seen.has(item.id)) return;
      seen.add(item.id);
      out.push(item);
    };
    const keys = new Set();
    for (const raw of [event?.sessionId, session?.id, session?.delegate?.sessionId]) {
      if (typeof raw === 'string' && raw.trim()) keys.add(raw.trim().toLowerCase());
    }
    const reqKey = typeof session?.requestId === 'string' && session.requestId.trim() ? session.requestId.trim() : null;
    const all = typeof followupStore.allView === 'function' ? followupStore.allView() : followupStore.all();
    if (event?.followupId) {
      const direct = all.find((item) => item && item.id === event.followupId);
      if (direct) push(direct);
    }
    for (const item of all) {
      if (!item || item.status === 'cancelled') continue;
      const linkedIds = [item.linkedSessionId, item.work?.sessionId, ...(Array.isArray(item.linkedSessionIds) ? item.linkedSessionIds : [])];
      if (keys.size > 0 && linkedIds.some((id) => typeof id === 'string' && keys.has(id.trim().toLowerCase()))) {
        push(item);
        continue;
      }
      if (reqKey && typeof item.linkedRequestId === 'string' && item.linkedRequestId.trim() === reqKey) {
        push(item);
        continue;
      }
      if (event?.requirementId && item.target?.requirementId === event.requirementId
        && (!event.projectId || !item.target?.projectId || item.target.projectId === event.projectId)) {
        push(item);
      }
    }
    return out;
  }

  // Before acknowledgement the supervisor must leave this Session alone. A
  // digest is born acknowledged; otherwise signal only after acceptance. This
  // is a debounced wake, not another inbox item, verdict or direct dispatch.
  function hasBlockingDecision(row) {
    return typeof decisions?.hasOpenBlocking === 'function'
      ? Boolean(decisions.hasOpenBlocking(row))
      : Boolean(decisions?.hasOpen?.(row));
  }

  function wakeReview(event, row) {
    if (!row || !['session.returned', 'session.error'].includes(event.kind)
      || row.favorite || isPinnedLabel(row.labels) || row.stopRequestedAt || row.pausedAt || row.paused
      || row.archivedAt || row.daemonArchivedAt || row.daemonDeletedAt || row.parentId || row.routine
      || isSessionBusy(row) || hasBlockingDecision(row)) return;
    try { onMonetEvent?.({ id: event.id, kind: 'review.ready' }); } catch { /* The periodic sweep remains authoritative. */ }
  }

  function shouldVerifyStandaloneSession(input, row, { requirement = null, matchedFollowup = null, cfg = config() } = {}) {
    const sessionTitle = String(row?.name ?? input?.packet?.session?.name ?? input?.packet?.title ?? '');
    const isSuccessorSession = Boolean(
      row?.labels?.['laa.successor-of']
      || row?.labels?.['laa.successorOf']
      || /(?:｜後継(?=$|\s|[（(｜])|後継セッション|\b(?:continuation|successor)\b)/iu.test(sessionTitle),
    );
    const touchesRequestedSurface = extractRequestedSurfaces([sessionTitle]).length > 0;
    return Boolean(
      requirement
      || matchedFollowup
      || cfg.inbox.verifyOrigins.includes(input.origin)
      || (input.kind === 'session.returned' && (isSuccessorSession || touchesRequestedSurface)),
    );
  }

  // Decide who consumes a session event and attach what links it to a requirement.
  function offerSession(input, row) {
    if (input.kind === 'session.returned' && isSessionCapacityWaiting(row)) return { event: null, created: false };
    const hit = findBySession(input.sessionId) ?? findClosedStoppedBySession(input.sessionId);
    const working = hit?.role === 'advisor' ? hit.flow.advisor : hit?.pkg;
    if (working && input.kind === 'session.returned' && !fresh(row, working)) return { event: null, created: false };
    const requirement = !hit && input.projectId ? requirements.forSession(input.projectId, input.sessionId) : null;
    const targetReqId = hit?.role === 'package' ? hit.pkg.requirementId : (requirement?.id ?? null);
    const targetProjectId = hit?.flow?.projectId ?? input.projectId ?? null;
    const matchedFollowup = findActiveFollowupForSession(input.sessionId, row, { requirementId: targetReqId, projectId: targetProjectId });
    let linked;
    if (input.kind === 'session.stalled') {
      const resolvedRequirementId = targetReqId ?? matchedFollowup?.target?.requirementId ?? null;
      const resolvedProjectId = hit?.flow?.projectId ?? (requirement ? targetProjectId : matchedFollowup?.target?.projectId ?? targetProjectId);
      linked = {
        ...(hit?.flow?.id ? { flowId: hit.flow.id } : {}),
        ...(hit?.role === 'package' && hit?.pkg?.id ? { packageId: hit.pkg.id } : {}),
        ...(resolvedProjectId ? { projectId: resolvedProjectId } : {}),
        ...(resolvedRequirementId ? { requirementId: resolvedRequirementId } : {}),
        ...(matchedFollowup ? { followupId: matchedFollowup.id } : {}),
        handler: 'monet',
      };
    } else if (hit?.role === 'advisor') linked = { flowId: hit.flow.id, projectId: hit.flow.projectId, handler: 'pipeline', packet: { ...input.packet, role: 'advisor' } };
    else if (hit) linked = { flowId: hit.flow.id, projectId: hit.flow.projectId, packageId: hit.pkg.id, requirementId: hit.pkg.requirementId, ...(matchedFollowup ? { followupId: matchedFollowup.id } : {}), handler: 'monet' };
    else {
      const resolvedRequirementId = requirement?.id ?? matchedFollowup?.target?.requirementId ?? null;
      const resolvedProjectId = requirement ? targetProjectId : matchedFollowup?.target?.projectId ?? targetProjectId;
      const verify = shouldVerifyStandaloneSession(input, row, { requirement, matchedFollowup });
      linked = {
        ...(resolvedProjectId ? { projectId: resolvedProjectId } : {}),
        requirementId: resolvedRequirementId,
        ...(matchedFollowup ? { followupId: matchedFollowup.id } : {}),
        handler: verify ? 'monet' : 'digest',
      };
    }
    const { event, created } = inbox.offer({ ...input, ...linked });
    if (created && event.handler === 'digest') wakeReview(event, row);
    if (hit?.role === 'package' && (hit.pkg.state === 'stopped' || hit.pkg.state === 'waived')) {
      if (created && event.state === 'new') {
        const note = hit.pkg.state === 'waived' ? '免除済みの作業包のため記録のみ' : '停止済みの作業包のため記録のみ';
        const acked = inbox.ack(event.id, { verdict: 'noted', note }, { by: 'bridge' });
        return { event: acked.event, created: true };
      }
      return { event, created };
    }
    if (created && hit?.role === 'package' && input.kind !== 'session.stalled') {
      flows.setPackage(hit.flow.id, hit.pkg.id, (draft) => { if (draft.state === 'running') Object.assign(draft, { state: 'returned', returnedAt: stamp() }); });
    }
    return { event, created };
  }

  // --- laa-verify gate (Harness 1-3) -------------------------------------------

  const wake = (id) => { try { onMonetEvent?.(inbox.get(id)); } catch { /* Best-effort wakeup. */ } };
  // Back to Monet with what the gate learned (or why it could not decide).
  function handBack(id, verification) {
    try {
      const event = inbox.get(id);
      if (event.handler !== GATE_HANDLER) return;
      inbox.annotate(id, { handler: 'monet', packet: { verification } });
      wake(id);
    } catch (error) { report('verify_gate_handback_failed', { code: codeOf(error) }); }
  }

  // Code reworks in a row for this session and requirement, newest first.
  function codeReworkStreak(event) {
    const rows = inbox.list({ kind: 'session.returned', state: 'acked', limit: 500 })
      .filter((row) => row.sessionId === event.sessionId && row.requirementId === event.requirementId && row.id !== event.id)
      .sort((a, b) => b.at.localeCompare(a.at));
    let streak = 0;
    for (const row of rows) {
      if (row.verdict?.verdict === 'noted' && /統合/u.test(row.verdict?.note ?? '')) continue;
      if (row.verdict?.verdict === 'rework' && row.verdict?.by === CODE_VERIFIER) streak += 1;
      else break;
    }
    return streak;
  }

  function startGate(event, row) {
    if (!verifyGate || !verifyGate.enabled()) return false;
    if (isSessionCapacityWaiting(row)) return false;
    const projectId = event.projectId ?? row?.projectId ?? null;
    if (!event.requirementId || !projectId) return false;
    const requirement = requirements.get(projectId, event.requirementId);
    if (!hasGateCandidate(requirement)) return false;
    const flow = event.flowId ? flows.get(event.flowId) : null;
    const pkg = flow && event.packageId ? flow.packages.find((item) => item.id === event.packageId) ?? null : null;
    const targetCwd = pkg?.repo ?? flow?.request?.repo ?? undefined;
    if (typeof verifyGate.prepare === 'function') {
      const startedAt = stamp();
      inbox.annotate(event.id, { handler: GATE_HANDLER, projectId, packet: { verification: { state: 'running', by: CODE_VERIFIER, startedAt } } });
      track((async () => {
        const checks = await verifyGate.prepare({ requirement, cwd: targetCwd });
        const latest = inbox.get(event.id);
        if (latest.state !== 'new' || latest.handler !== GATE_HANDLER) return;
        if (!Array.isArray(checks) || !checks.length) {
          inbox.annotate(event.id, { handler: 'monet', packet: { verification: { state: 'skipped', by: CODE_VERIFIER } } });
          wake(event.id);
          return;
        }
        inbox.annotate(event.id, { handler: GATE_HANDLER, projectId, packet: { verification: { state: 'running', by: CODE_VERIFIER, startedAt, checks: checks.length } } });
        report('verify_gate_started', { inboxEventId: event.id, requirementId: requirement.id, checks: checks.length });
        const { evidence, path } = await verifyGate.run({ checks, sessionId: event.sessionId, requirementId: requirement.id, projectId });
        await applyCodeVerdict(event.id, evidence, path);
      })().catch((error) => handBack(event.id, { state: 'error', by: CODE_VERIFIER, error: chars(String(error?.message ?? error), 160) })));
      return true;
    }
    const checks = gateChecks(requirement, { cwd: targetCwd });
    if (!checks.length) return false;
    inbox.annotate(event.id, { handler: GATE_HANDLER, projectId, packet: { verification: { state: 'running', by: CODE_VERIFIER, startedAt: stamp(), checks: checks.length } } });
    report('verify_gate_started', { inboxEventId: event.id, requirementId: requirement.id, checks: checks.length });
    track(verifyGate.run({ checks, sessionId: event.sessionId, requirementId: requirement.id, projectId })
      .then(({ evidence, path }) => applyCodeVerdict(event.id, evidence, path))
      .catch((error) => handBack(event.id, { state: 'error', by: CODE_VERIFIER, error: chars(String(error?.message ?? error), 160) })));
    return true;
  }

  async function applyCodeVerdict(id, evidence, path) {
    const event = inbox.get(id);
    if (event.state !== 'new' || event.handler !== GATE_HANDLER) return;
    const summary = verificationSummary(evidence, path);
    const projectId = event.projectId;
    const requirement = requirements.get(projectId, event.requirementId);
    const session = event.sessionId ? sessionStore.get(event.sessionId) : null;
    const flow = event.flowId ? flows.get(event.flowId) : null;
    const pkg = flow && event.packageId ? flow.packages.find((item) => item.id === event.packageId) ?? null : null;
    report('verify_gate_done', { inboxEventId: id, verdict: evidence.verdict, contentHash: evidence.contentHash });
    if (pkg?.state === 'stopped' || pkg?.state === 'waived') {
      inbox.annotate(id, { handler: 'monet', packet: { verification: { ...summary, state: pkg.state } } });
      inbox.ack(id, { verdict: 'noted', note: pkg.state === 'waived' ? '対象作業はすでに免除済みのため照合を終了' : '対象作業はすでに停止済みのため照合を終了' }, { by: CODE_VERIFIER });
      return;
    }
    if (!requirement || !session) { handBack(id, { ...summary, state: 'unapplied', reason: requirement ? 'session_missing' : 'requirement_missing' }); return; }
    const cfg = config();
    const guards = activeGuards(cfg);
    const patch = acceptancePatch(requirement.acceptance ?? [], evidence);
    if (evidence.verdict === 'rework') {
      const pendingPackages = flow && pkg
        ? flow.packages
          .filter((item) => item.requirementId === pkg.requirementId && item.id !== pkg.id && item.state !== 'verified')
          .map((item) => item.id)
        : [];
      if (pendingPackages.length > 0) {
        handBack(id, { ...summary, state: 'advisory', pendingPackages });
        return;
      }
      const failedMechanical = (evidence.checks ?? []).filter((r) => MECHANICAL.includes(r.type) && r.status !== 'passed');
      const isUnrunnableCheck = (r) => r.exitCode === 126 || r.exitCode === 127 || (r.status === 'error' && String(r.reason ?? '').startsWith('spawn:'));
      if (failedMechanical.length > 0 && failedMechanical.every(isUnrunnableCheck)) {
        if (guards.failureIndex.enabled && resolvedFailureIndex) {
          const failedIds = summary.failed.concat(summary.errors).sort();
          const sigParts = failedMechanical
            .map((r) => `${r.id}:${r.type}:${r.status}:exit=${r.exitCode ?? ''}:${r.reason ?? ''}`)
            .sort();
          const signature = `laa-verify:${sigParts.join('|') || failedIds.join(',') || 'failed'}`;
          recordFailureAndPropose({
            flowId: flow?.id ?? null,
            packageId: pkg?.id ?? null,
            repo: pkg?.repo ?? flow?.request?.repo ?? null,
            kind: 'verify_gate',
            signature,
            preconditions: { profile: pkg?.effectiveProfile ?? pkg?.profile ?? session.profile ?? 'unknown', exits: sigParts.join(',') },
            refutation: 'Verification runner PATH/executable resolves and check runs with a valid exit status.',
            evidence: `verify:${evidence.contentHash}`,
            ownerTexts: ownerTextsOf(flow, requirement),
          }, cfg);
        }
        handBack(id, { ...summary, state: 'check_unrunnable' });
        return;
      }
      requirements.update(projectId, requirement.id, { acceptance: patch.acceptance }, 'bridge');
      let reworkMessage = reworkText(evidence);
      if (guards.failureIndex.enabled && resolvedFailureIndex) {
        const failedIds = summary.failed.concat(summary.errors).sort();
        const sigParts = (evidence.checks ?? [])
          .filter((r) => MECHANICAL.includes(r.type) && r.status !== 'passed')
          .map((r) => `${r.id}:${r.type}:${r.status}:exit=${r.exitCode ?? ''}:${r.reason ?? ''}`)
          .sort();
        const signature = `laa-verify:${sigParts.join('|') || failedIds.join(',') || 'failed'}`;
        const lastText = await runners.lastReply?.(session.id).catch(() => '') ?? '';
        const changed = parseSlip(lastText).slip.CHANGED || '';
        const preconditions = {
          profile: pkg?.effectiveProfile ?? pkg?.profile ?? session.profile ?? 'unknown',
          failedChecks: failedIds.join(',') || 'unknown',
          exits: sigParts.join(',') || 'failed',
          ...(changed ? { changed } : {}),
        };
        const refutation = `laa-verify checks (${failedIds.join(', ') || 'mechanical'}) pass with new sealed evidence hash.`;
        const ownerTexts = ownerTextsOf(flow, requirement);
        const retryCheck = resolvedFailureIndex.checkRetry({ packageId: pkg?.id ?? null, signature, preconditions, ownerTexts, limits: guards.failureIndex });
        recordFailureAndPropose({
          flowId: flow?.id ?? null,
          packageId: pkg?.id ?? null,
          repo: pkg?.repo ?? flow?.request?.repo ?? null,
          kind: 'verify_gate',
          signature,
          preconditions,
          refutation,
          evidence: `verify:${evidence.contentHash}`,
          ownerTexts,
        }, cfg);
        if (retryCheck.block && flow && pkg) {
          const pending = openVerdictDecision(flow, pkg.id, IDENTICAL_RETRY_TITLE);
          if (!pending && verdictBudgetExhausted(flow, pkg.id, guards)) {
            stopPackage(flow.id, pkg.id, { stopReason: 'decision_budget_exhausted', note: `判断起票上限到達（${failedIds.join(', ')}）` });
            inbox.annotate(id, { handler: 'monet', packet: { verification: { ...summary, state: 'decision_budget_exhausted' } } });
            inbox.ack(id, { verdict: 'noted', note: chars(`判断起票上限のため作業包を停止（${failedIds.join(', ')}）`, 200) }, { by: CODE_VERIFIER });
            return;
          }
          const decision = pending ?? raiseDecision({
            requestId: `${id}:identical-retry`,
            title: IDENTICAL_RETRY_TITLE,
            summary: `「${chars(pkg.title, 60)}」は前提条件が変わらないまま同じ検証失敗（${chars(retryCheck.signature, 60)}）が反復したため自動再送を止めました。`,
            options: ['前提や方針を変えて手直しする', STOP_WORK_OPTION],
            recommended: 0,
            impact: '【任せられる】同一の失敗条件での再送を抑止しました',
            sessionId: session.id,
            name: session.name ?? `要件フロー｜${chars(flow.request.title, 40)}`,
            origin: { kind: 'flow', purpose: 'verdict', flowId: flow.id, packageId: pkg.id },
          });
          if (requirement.status !== 'completed') requirements.update(projectId, requirement.id, { status: 'awaiting_decision' }, 'bridge');
          flows.update(flow.id, (draft) => {
            if (!draft.decisions.some((item) => item.id === decision.id)) {
              draft.decisions.push({ key: `verdict:${id}`, purpose: 'verdict', packageId: pkg.id, id: decision.id, title: decision.title,
                options: ['前提や方針を変えて手直しする', STOP_WORK_OPTION], actions: ['rework', 'stop'], recommended: 0, answer: null });
            }
            const row = draft.packages.find((item) => item.id === pkg.id);
            if (row && row.state !== 'verified') row.state = 'blocked';
          });
          flows.advance(flow.id, ACTIVE, 'awaiting_decision', { resume: 'verifying' }, { by: CODE_VERIFIER, note: chars(decision.title, 80) });
          inbox.annotate(id, { handler: 'monet', decisionId: decision.id, packet: { verification: { ...summary, state: 'identical_retry' } } });
          inbox.ack(id, { verdict: 'needs_owner', note: chars(`同一条件の検証失敗（${failedIds.join(', ')}）のため判断ボードへ切替`, 200), decisionId: decision.id }, { by: CODE_VERIFIER });
          scan();
          await consume();
          return;
        }
        const knownFailures = resolvedFailureIndex.match({ repo: pkg?.repo ?? flow?.request?.repo ?? null, packageId: pkg?.id ?? null, flowId: flow?.id ?? null,
          limit: guards.failureIndex.maxPerPrompt, limits: guards.failureIndex });
        reworkMessage = reworkPrompt({ followup: reworkMessage, knownFailures });
      }
      const grants = pkg?.reworkGrants ?? 0;
      const limited = (pkg && pkg.rework >= reworkLimit(pkg, guards)) || codeReworkStreak(event) >= Math.min(MAX_CODE_REWORK, guards.limits.maxRework) + grants;
      if (limited) { handBack(id, { ...summary, state: 'rework_limit' }); return; }
      const beganAt = stamp();
      await runners.send({ sessionId: session.id, messageId: `${id}:laa-verify-rework`, text: reworkMessage });
      if (pkg) flows.setPackage(flow.id, pkg.id, (draft) => Object.assign(draft, { state: 'running', rework: draft.rework + 1, returnedAt: null, resumedAt: beganAt }));
      inbox.annotate(id, { handler: 'monet', packet: { verification: summary } });
      inbox.ack(id, { verdict: 'rework', note: chars(`機械検証で不合格（${summary.failed.concat(summary.errors).join(', ')}）`, 200) }, { by: CODE_VERIFIER });
      return;
    }
    if (evidence.verdict === 'passed') {
      if (flow && pkg && (guards.multiStageVerify.enabled || flow.packages.some((p) => p.candidate?.target === pkg.id))) {
        requirements.update(projectId, requirement.id, { acceptance: patch.acceptance }, 'bridge');
        handBack(id, { ...summary, state: 'stage1_passed' });
        return;
      }
      const others = flow && pkg ? flow.packages.filter((item) => item.requirementId === pkg.requirementId && item.id !== pkg.id && !PACKAGE_DONE.includes(item.state)) : [];
      const body = others.length ? { acceptance: patch.acceptance } : { acceptance: patch.acceptance, status: 'completed', verifiedBy: CODE_VERIFIER, note: patch.note };
      requirements.update(projectId, requirement.id, body, 'bridge');
      if (pkg) flows.setPackage(flow.id, pkg.id, (draft) => Object.assign(draft, { state: 'verified', verifiedAt: stamp(), note: patch.note }));
      const freshFlow = flow ? (flows.get(flow.id) ?? flow) : null;
      const freshPkg = freshFlow && pkg ? (freshFlow.packages.find((item) => item.id === pkg.id) ?? pkg) : pkg;
      await archiveSessionSafe(session.id, 'package_verified', { requireCompleteGate: true, flow: freshFlow, pkg: freshPkg, event, verdictNote: patch.note });
      inbox.annotate(id, { handler: 'monet', packet: { verification: summary } });
      inbox.ack(id, { verdict: 'verified', note: chars(`機械検証で全項目合格（${evidence.contentHash.slice(0, 12)}）`, 200) }, { by: CODE_VERIFIER });
      wakeReview(event, session);
      if (flow) await run(flow.id);
      await settle();
      return;
    }
    // needs_human: mechanical items passed; Monet looks only at what a person must judge.
    requirements.update(projectId, requirement.id, { acceptance: patch.acceptance }, 'bridge');
    handBack(id, { ...summary, state: 'needs_human' });
  }

  // A gate run lost to a restart: give the event back to Monet after the timeout.
  function reclaimStaleGates(maxAgeMs = 45 * 60_000) {
    const boundedMs = Math.min(maxAgeMs, activeGuards().limits.maxWaitMinutes * 60_000);
    for (const event of inbox.list({ state: 'new', handler: GATE_HANDLER, limit: 200 })) {
      const started = Date.parse(event.packet?.verification?.startedAt ?? event.at);
      if (now() - started > boundedMs) handBack(event.id, { state: 'interrupted', by: CODE_VERIFIER });
    }
  }

  // Called by the session service for every phase change it sees, any origin.
  function onTransition({ previous, current, child = false, labels = null }) {
    try {
      const hasOpenDecision = hasBlockingDecision(current);
      const input = sessionEvent({ previous, current, child, labels, hasOpenDecision });
      if (!input) return null;
      const offered = offerSession(input, current);
      if (offered.created && offered.event.handler === 'pipeline') track(consume());
      // Mechanical acceptance runs first; Monet/Veritas is woken immediately on any unpinned root session return.
      if (offered.created && offered.event.state === 'new' && offered.event.handler === 'monet' && offered.event.kind === 'session.returned' && startGate(offered.event, current)) return offered.event;
      const shouldWakeReviewer = offered.created
        && offered.event.state === 'new'
        && (
          (offered.event.handler === 'monet' && (offered.event.kind === 'session.returned' || offered.event.kind === 'session.error'))
          || (!child && current?.favorite !== true && offered.event.kind === 'session.returned')
        );
      if (shouldWakeReviewer) {
        try { onMonetEvent?.(offered.event); } catch { /* Best-effort wakeup never breaks transition handling. */ }
      }
      return offered.event;
    } catch (error) {
      report('monet_inbox_offer_failed', { code: codeOf(error) });
      return null;
    }
  }

  function reconcileInbox() {
    if (verifyGate) reclaimStaleGates();
    const openDecisions = new Set(readDecisionsView().filter((row) => row.status === 'open').map((row) => row.id));
    const hasSessions = typeof sessionStore?.all === 'function';
    const sessionsById = hasSessions ? new Map(sessionStore.all().map((row) => [row.id, row])) : null;
    const result = inbox.reconcile({
      isDecisionOpen: (id) => Boolean(id && openDecisions.has(id)),
      isSessionLive: sessionsById
        ? (id) => {
          if (!id) return true;
          const row = sessionsById.get(id);
          return Boolean(row && !row.archivedAt && !row.daemonArchivedAt && !row.daemonDeletedAt);
        }
        : null,
      isSessionStillStalled: sessionsById
        ? (id, event) => {
          const row = sessionsById.get(id);
          if (!row || row.archivedAt || row.daemonArchivedAt || row.daemonDeletedAt) return false;
          if (row.phase !== 'running' && row.daemonStatus !== 'running') return false;
          if (['paused', 'stopped', 'stop_unconfirmed', 'waiting_capacity', 'error', 'idle', 'closed'].includes(row.phase)) return false;
          const curStamp = row.sourceUpdatedAt ?? row.updatedAt ?? row.lastActivityAt ?? '';
          if (event?.packet?.staleSince && curStamp && curStamp !== event.packet.staleSince) return false;
          return true;
        }
        : null,
    });
    // A duplicate may arrive while the real return is claimed. Closing that
    // event must not depend on the (now independently reviewed) archive.
    for (const ev of inbox.list({ state: 'new', handler: 'monet', kind: 'session.returned', limit: 200 })) {
      if (!ev.flowId || !ev.packageId || !ev.sessionId) continue;
      const pkg = flows.get(ev.flowId)?.packages.find((item) => item.id === ev.packageId);
      if (pkg?.state === 'verified' && pkg.sessionId === ev.sessionId) {
        inbox.ack(ev.id, { verdict: 'noted', note: '照合済みの同一作業包の返却' }, { by: 'bridge' });
      }
    }
    if (followupStore && typeof followupStore.all === 'function') {
      for (const event of inbox.list({ state: 'new', handler: 'monet', limit: 200 })) {
        if (event.followupId || !event.sessionId || !['session.returned', 'session.error'].includes(event.kind)) continue;
        const row = sessionsById?.get(event.sessionId) ?? null;
        const matched = findActiveFollowupForSession(event.sessionId, row, {
          requirementId: event.requirementId ?? null,
          projectId: event.projectId ?? row?.projectId ?? null,
        });
        if (matched) {
          try { inbox.annotate(event.id, { followupId: matched.id }); } catch { /* ignore race */ }
        }
      }
    }
    return result;
  }

  // The decision board and the findings list, read from their stores so that a
  // record written by the CLI (another process) is seen too.
  function scan() {
    const since = inbox.since();
    const open = typeof flows.listView === 'function' ? flows.listView({ open: true }) : flows.list({ open: true });
    const byDecision = new Map(open.flatMap((flow) => flow.decisions.filter((item) => item.id).map((item) => [item.id, { flow, item }])));
    // Decisions an inbox event raised itself: an unverifiable return, or a verdict on a session outside any flow.
    const raised = new Map(inbox.list({ limit: 500 }).filter((event) => event.decisionId && event.kind !== 'decision.answered' && event.kind !== 'decision.opened')
      .map((event) => [event.decisionId, event]));
    const link = (record) => {
      const hit = byDecision.get(record.id);
      if (hit) return { fields: { flowId: hit.flow.id, projectId: hit.flow.projectId, packageId: hit.item.packageId ?? null }, answered: 'pipeline' };
      const event = raised.get(record.id);
      if (event) return { answered: 'pipeline' };
      return null;
    };
    let offered = 0;
    let firstWake = null;
    for (const input of decisionEvents(readDecisionsView(), { since, now: now(), maxAgeMs: KEEP_MS, link, offerOpen: config().inbox.offerOpenDecisions })) {
      const res = inbox.offer(input);
      if (res.created) {
        offered += 1;
        if (!firstWake && res.event?.state === 'new' && res.event?.handler === 'monet'
          && (res.event.kind === 'decision.opened' || res.event.kind === 'decision.answered')) {
          firstWake = res.event;
        }
      }
    }
    if (firstWake) {
      try { onMonetEvent?.(firstWake); } catch { /* Best-effort wakeup never breaks scan. */ }
    }
    // Findings retired (2026-12-12): do not enqueue new findingEvents into Monet inbox.
    reconcileInbox();
    return offered;
  }

  // Events Bridge code consumes itself: adviser returns and answers to the flow's own decisions.
  let consuming = null;
  function consume() {
    consuming ??= (async () => {
      for (const event of inbox.list({ state: 'new', handler: 'pipeline', limit: 100 })) {
        try {
          let outcome = 'noted';
          if (event.kind.startsWith('session.')) {
            const flow = event.flowId ? flows.get(event.flowId) : null;
            outcome = flow ? await consumeAdvisor(flow, event) : 'stale';
          } else if (event.kind === 'decision.answered') {
            const record = decisionStore.get(event.decisionId);
            const flow = event.flowId ? flows.get(event.flowId) : null;
            if (flow) outcome = await consumeDecision(flow, record);
            else outcome = await consumeRaised(record);
          }
          inbox.ack(event.id, { verdict: 'noted', note: chars(outcome, 80) }, { by: 'bridge' });
          if (event.flowId) await run(event.flowId);
        } catch (error) {
          report('flow_event_failed', { event: event.id, code: codeOf(error) });
          // Leave the event new; it is retried on the next pass, and its flow's failure rule bounds the retries.
          if (event.flowId) fail(event.flowId, `event:${event.kind}`, error);
          if (!event.flowId || CLOSED_STATES.includes(flows.get(event.flowId)?.state)) inbox.fail(event.id, codeOf(error));
        }
      }
    })().finally(() => { consuming = null; });
    return consuming;
  }

  // --- what Monet could not verify ----------------------------------------------------

  const RECHECK = 'もう一度照合する', CLOSE = '記録だけ残して閉じる';
  function raiseUnverified(event) {
    // Asked once per event: a second exhaustion leaves it failed without another board item.
    if (event.kind === 'decision.opened' || event.packet?.rearmed || event.decisionId) return null;
    const decision = raiseDecision({ requestId: `monet-inbox:${event.id}`, title: 'Monetが照合できなかった返却',
      summary: `「${chars(event.packet?.title ?? event.kind, 80)}」の照合が${event.attempts}回とも完了しませんでした（${event.kind}）。`, options: [RECHECK, CLOSE], recommended: 0,
      impact: '【任せられる】返却の照合が止まっています', sessionId: event.sessionId, name: '要件フロー｜受信箱',
      origin: { kind: 'flow', purpose: 'unverified', flowId: event.flowId ?? null, packageId: event.packageId ?? null } });
    inbox.annotate(event.id, { decisionId: decision.id, packet: { unverified: true } });
    return decision.id;
  }
  // The answer to a decision an inbox event raised: re-arm an unverifiable return,
  // or hand the answer to the session whose verdict asked for it.
  async function consumeRaised(record) {
    const event = inbox.list({ limit: 500 }).find((row) => row.decisionId === record.id && !row.kind.startsWith('decision.'));
    if (!event || record.status !== 'answered' || (record.category === 'owner' && record.answer?.answeredBy === 'monet')
      || (record.deadline && Date.parse(record.answer?.answeredAt) >= Date.parse(record.deadline))) return 'stale';
    if (event.packet?.unverified) {
      if (record.answer.label !== RECHECK) {
        markDecisionDelivered(record);
        return 'closed';
      }
      inbox.annotate(event.id, { packet: { rearmed: true } });
      inbox.rearm(event.id);
      markDecisionDelivered(record);
      return 'rearmed';
    }
    const sessionId = event.packet?.forwardTo ?? null;
    const offerFallbackToMonet = (reason) => {
      inbox.offer({
        kind: 'decision.answered',
        key: `${record.id}:fallback`,
        handler: 'monet',
        decisionId: record.id,
        sessionId: sessionId ?? event.sessionId ?? null,
        projectId: event.projectId ?? null,
        requirementId: event.requirementId ?? null,
        origin: 'laa-bridge',
        packet: {
          title: record.title,
          ref: record.ref ?? null,
          answer: record.answer,
          fallbackReason: reason,
          originalSessionId: sessionId,
          answerText: answerText(record),
        },
      });
      if (event.requirementId && event.projectId) requirements.update(event.projectId, event.requirementId, { status: 'in_progress' });
      markDecisionDelivered(record);
      return 'forwarded_to_monet';
    };
    const targetSession = sessionId ? sessionStore.get(sessionId) : null;
    if (!sessionId || !targetSession || targetSession.archivedAt) {
      return offerFallbackToMonet(!sessionId ? 'no_session' : !targetSession ? 'session_not_found' : 'agent_archived');
    }
    try {
      await runners.send({ sessionId, messageId: `${record.id}:answer:${record.delivery.attempts}:flow`, text: answerText(record) });
    } catch (error) {
      const code = codeOf(error);
      if (['agent_archived', 'session_archived', 'session_stopped', 'session_not_found', 'agent_not_found', 'delegation_session_missing'].includes(code)) {
        return offerFallbackToMonet(code);
      }
      throw error;
    }
    if (event.requirementId && event.projectId) requirements.update(event.projectId, event.requirementId, { status: 'in_progress' });
    markDecisionDelivered(record);
    return 'forwarded';
  }

  // --- Monet's side: claim, verdict, report ----------------------------------------------

  async function packet(event) {
    const session = event.sessionId ? sessionStore.get(event.sessionId) : null;
    const flow = event.flowId ? flows.get(event.flowId) : null;
    const pkg = flow && event.packageId ? flow.packages.find((item) => item.id === event.packageId) ?? null : null;
    const linkedFollowups = linkedFollowupsFor(event, session);
    const { projectId, requirementId } = returnTarget(event, session, linkedFollowups);
    const requirement = requirementId && projectId ? requirements.get(projectId, requirementId) : null;
    let lastMessage = null, unavailable = null;
    if (session && event.kind.startsWith('session.')) {
      try { lastMessage = await runners.lastReply(session.id); } catch (error) { unavailable = codeOf(error); }
    }
    const built = packetFor({ event, session, requirement, pkg, followups: linkedFollowups, lastMessage, unavailable });
    if (event.packet?.packageCheckFor) built.packageCheckFor = event.packet.packageCheckFor;
    if (event.packet?.reviewRecheckFor) built.reviewRecheckFor = event.packet.reviewRecheckFor;
    if (event.packet?.staleSince) built.staleSince = event.packet.staleSince;
    const integration = pkg && integrationFor(flow, pkg);
    if (integration) built.integrationTarget = integration.id;
    if (pkg) {
      const candidates = flow.packages.filter((p) => p.candidate?.target === pkg.id && p.state === 'returned');
      if (candidates.length) built.candidateInputs = candidates.map((p) => ({ ...candidateRef(p), evidence: p.candidate.evidence }));
    }
    const cfg = config();
    const guards = activeGuards(cfg);
    let multiStage = null;
    if ((guards.multiStageVerify.enabled || integration || built.candidateInputs) && event.kind.startsWith('session.')) {
      const implementingProfile = pkg?.effectiveProfile ?? pkg?.profile ?? session?.profile ?? null;
      multiStage = {
        enabled: true,
        selection: selectVerifierRoute({ implementingProfile, verifierConfig: cfg.verifier }),
        originalItems: extractOriginalItems({ flow, requirement, event, followups: linkedFollowups, session }),
        gate: event.packet?.verification ?? null,
        pkg,
        packageCount: flow?.packages?.length ?? null,
      };
      built.multiStageVerify = multiStage;
    }
    return { ...event, packet: built, prompt: verifyPrompt({ event, packet: built, multiStage }) };
  }

  async function claim({ limit = 3, ids = null, caller = null } = {}) {
    await settle({ caller });
    reconcileInbox();
    const { events, exhausted } = inbox.claim({ limit, ids });
    const raised = exhausted.map((event) => ({ id: event.id, decisionId: raiseUnverified(event) }));
    const ready = [];
    for (const event of events) {
      if (event.kind === 'session.returned' && event.sessionId) {
        const stored = sessionStore.get(event.sessionId);
        let live = stored;
        let waiting = isSessionCapacityWaiting(stored);
        if (!waiting && typeof runners.lastReply === 'function') {
          const probe = await runners.lastReply(event.sessionId).catch(() => null);
          if (probe !== null && isEmptyOrCapacityOnly(probe) && typeof runners.observeStatus === 'function') {
            const observed = await runners.observeStatus(event.sessionId).catch(() => null);
            if (observed) {
              live = { ...(stored ?? {}), ...observed };
              waiting = isSessionCapacityWaiting(live) || live.phase === 'running';
            }
          }
        }
        if (waiting) {
          inbox.ack(event.id, { verdict: 'noted', note: '容量待ち・未実行のため照合を保留' }, { by: 'bridge' });
          if (event.flowId && event.packageId) {
            flows.setPackage(event.flowId, event.packageId, (draft) => {
              if (draft.state === 'returned') Object.assign(draft, { state: 'running', returnedAt: null });
            });
          }
          report('session_return_deferred_capacity_waiting', { eventId: event.id, sessionId: event.sessionId });
          continue;
        }
      }
      ready.push(await packet(event));
    }
    return { events: ready, exhausted: raised };
  }

  function requireVerdictTarget(event) {
    if (event.handler !== 'monet') throw conflict('monet_event_not_claimable', 'this event is not verified by Monet');
  }

  async function applyVerdict(eventId, raw, { caller = null } = {}) {
    const event = inbox.get(eventId);
    requireVerdictTarget(event);
    if (event.state === 'acked') return { event, replayed: true };
    if (event.state === 'failed') throw conflict('monet_event_closed', 'the event already failed; re-arm it first');
    let verdict;
    try { verdict = parseVerdict(raw); } catch (error) { throw new BridgeError(422, 'verdict_invalid', `verdict: ${chars(error.message, 240)}`); }
    if (verdict.note !== null && !isOwnerSurface(verdict.note)) throw new BridgeError(422, 'owner_surface_language', 'note: 日本語で入力してください。');
    const iso = stamp();
    const flow = event.flowId ? flows.get(event.flowId) : null;
    const pkg = flow && event.packageId ? flow.packages.find((item) => item.id === event.packageId) ?? null : null;
    const session = event.sessionId ? sessionStore.get(event.sessionId) : null;
    const linkedFollowups = linkedFollowupsFor(event, session);
    const { projectId, requirementId } = returnTarget(event, session, linkedFollowups);
    const requirement = requirementId && projectId ? requirements.get(projectId, requirementId) : null;
    const isSession = event.kind.startsWith('session.');
    const merged = () => {
      try { return mergeAcceptance(requirement?.acceptance ?? [], verdict.acceptance, iso); }
      catch (error) { throw new BridgeError(422, 'verdict_acceptance_unknown', `unknown acceptance ids: ${(error.ids ?? []).join(', ')}`); }
    };
    const cfg = config();
    const guards = activeGuards(cfg);
    const result = { applied: verdict.verdict };
    let effective = verdict.verdict;
    // A second event for a return that is already verified, stopped or waived changes nothing.
    if (isSession && PACKAGE_SETTLED.includes(pkg?.state)) { effective = 'noted'; result.applied = 'superseded'; }
    else if (event.packet?.packageCheckFor) {
      if (!session || !pkg || !ACTIVE.includes(flow.state) || pkg.sessionId !== session.id
          || session.phase !== 'awaiting_review' || isSessionBusy(session) || session.paused || session.pausedAt
          || session.stopRequestedAt || session.archivedAt || session.daemonArchivedAt || session.daemonDeletedAt
          || decisions?.hasOpen?.(session) || isSessionRowPinned(session, collectPinnedSets(sessionStore.all()))
          || event.packet.returnKey !== `${session.id}:session.returned:${session.attentionTimestamp}`) {
        throw conflict('return_changed', 'the package check no longer targets a current idle return');
      }
      if (['noted', 'not_mine'].includes(effective)) {
        throw conflict('package_verdict_required', 'check package evidence: verified, rework or needs_owner; a note cannot resume an idle worker');
      }
    } else if (event.packet?.reviewRecheckFor) {
      const stampKey = session ? `${session.id}:session.returned:${session.attentionTimestamp ?? session.sourceUpdatedAt ?? session.updatedAt ?? ''}` : null;
      const stillStuckIdle = Boolean(
        session
        && !session.archivedAt && !session.daemonArchivedAt && !session.daemonDeletedAt
        && session.phase === 'awaiting_review' && !isSessionBusy(session)
        && !session.paused && !session.pausedAt && !session.stopRequestedAt
        && (!event.packet.returnKey || event.packet.returnKey === stampKey),
      );
      if (stillStuckIdle && ['noted', 'not_mine'].includes(effective)) {
        throw conflict('review_verdict_required', 'resolve this awaiting_review session with verified, rework, or needs_owner; noted leaves it stuck');
      }
    }

    if (verdict.verdict === 'candidate_ready') {
      const target = pkg && integrationFor(flow, pkg);
      if (caller?.kind !== 'monet' || !target || event.kind !== 'session.returned' || event.state !== 'claimed'
          || !requirement || requirement.id !== pkg.requirementId || projectId !== flow.projectId
          || requirement.withdrawnAt || requirement.status !== 'in_progress'
          || !session?.attentionTimestamp || pkg.sessionId !== session.id || session.phase !== 'awaiting_review'
          || session.paused || session.pausedAt || session.stopRequestedAt || session.archivedAt || session.daemonArchivedAt
          || session.daemonDeletedAt || isSessionBusy(session) || decisions?.hasOpen?.(session)
          || isSessionRowPinned(session, collectPinnedSets(sessionStore.all()))
          || (event.packet?.returnKey ?? event.key) !== `${session.id}:session.returned:${session.attentionTimestamp}`) {
        throw conflict('candidate_not_transferable', 'requires a current idle input and its waiting integration package');
      }
      assertOwnerApprovalUnlocked(requirement);
      const check = checkCandidateTransfer({ verdict, event, pkg, verifierConfig: cfg.verifier });
      if (!check.ok) throw new BridgeError(422, 'candidate_evidence_required', check.reason);
      flows.setPackage(flow.id, pkg.id, (draft) => {
        draft.candidate = { target: target.id, sessionId: session.id, stamp: session.attentionTimestamp,
          eventId: event.id, hash: check.hash, evidence: check.stage2.evidence, checkedAt: iso };
      });
      const ack = inbox.ack(event.id, { verdict: 'candidate_ready', note: verdict.note, hash: check.hash,
        evidence: check.stage2.evidence, stages: verdict.stages }, { by: 'monet' });
      await run(flow.id);
      return { event: ack.event, applied: 'candidate_ready', requirement: 'in_progress', integrationTarget: target.id, reports: [] };
    }

    // Surface-Truth Verification Gate (always active, independent of multiStageVerify toggle):
    // A session touching a user-visible surface (live HP `/`, visual/3D/image asset, iPhone
    // TestFlight build, Mac app, Drive video) CANNOT transition to verified using only backend,
    // text, commit-SHA, curl-200, or wrong-subpage evidence. Rejects fake completions and
    // triggers concrete rework when a resumable session is available.
    let triggeredSurfaceAutoRework = false;
    let cachedLastText = null;
    if (isSession && effective === 'verified') {
      const originalTexts = extractOriginalItems({ flow, requirement, event, followups: linkedFollowups, session });
      const surfaceEval = evaluateSurfaceTruth({ originalTexts, verdict, requirement, pkg, packageCount: flow?.packages?.length ?? null });
      if (!surfaceEval.ok) {
        const failureSig = surfaceEval.failures.map((f) => `${f.surface}:${f.code}`).sort().join(',');
        const codeSig = surfaceEval.failures.map((f) => f.code).sort().join(',');
        const reqId = requirement?.id ?? null;
        let priorSameSurface = null;
        if (session && failureSig && typeof inbox.list === 'function') {
          const recent = inbox.list({ state: 'acked', kind: 'session.returned', limit: 200 });
          for (let i = recent.length - 1; i >= 0; i -= 1) {
            const ev = recent[i];
            if (ev.id === event.id || ev.sessionId !== session.id) continue;
            if ((ev.requirementId ?? null) !== reqId) continue;
            const st = ev.verdict?.surfaceTruth;
            if (ev.verdict?.verdict !== 'rework' || st?.ok !== false) continue;
            const prevCodes = Array.isArray(st.failedCodes) ? [...st.failedCodes].sort().join(',') : '';
            const prevSig = typeof st.signature === 'string' ? st.signature : prevCodes;
            if (prevSig && (prevSig === failureSig || prevSig === codeSig)) {
              priorSameSurface = ev;
              break;
            }
          }
        }
        let suppressDuplicateRework = false;
        if (priorSameSurface && session) {
          if (!pkg) {
            // Standalone sessions have no pkg.rework cap; never loop identical surface-truth reworks.
            suppressDuplicateRework = true;
          } else {
            cachedLastText = await runners.lastReply?.(session.id).catch(() => '') ?? '';
            const slipStatus = String(parseSlip(cachedLastText).slip?.status || parseSlip(cachedLastText).slip?.RESULT || '').trim().toLowerCase();
            if (slipStatus === 'blocked' || /surface_truth/i.test(cachedLastText)) {
              suppressDuplicateRework = true;
            }
          }
        }
        if (session && typeof runners.send === 'function' && verdict.autoRework !== false && !suppressDuplicateRework) {
          effective = 'rework';
          triggeredSurfaceAutoRework = true;
          verdict = {
            ...verdict,
            verdict: 'rework',
            followup: surfaceEval.reworkPrompt,
            note: '実画面・要求面の証跡不足のため自動差戻し',
          };
          result.applied = 'rework';
          result.rejectedVerified = true;
          result.reason = 'surface_truth_mismatch';
          result.surfaceTruth = surfaceEval;
          report('surface_truth_rejected_to_rework', {
            eventId,
            sessionId: session.id,
            requirementId: reqId,
            codes: surfaceEval.failures.map((f) => f.code),
          });
        } else {
          if (suppressDuplicateRework) {
            report('surface_truth_rework_deduped', {
              eventId,
              priorEventId: priorSameSurface.id,
              sessionId: session.id,
              requirementId: reqId,
              codes: surfaceEval.failures.map((f) => f.code),
            });
          }
          throw new BridgeError(422, 'surface_truth_mismatch', formatSurfaceTruthError(surfaceEval), {
            details: {
              surfaceTruth: surfaceEval,
              ...(suppressDuplicateRework ? { duplicateReworkSuppressed: true, priorEventId: priorSameSurface.id } : {}),
            },
          });
        }
      } else if (surfaceEval.required.length > 0) {
        result.surfaceTruth = surfaceEval;
      }
    }

    // Multi-stage verification guard: accept verified ONLY when all 3 stages are recorded.
    // Missing stages are a verifier omission, NEVER a worker implementation failure:
    // reject the verdict with 422 so Monet supplies the missing stages without sending
    // a bogus rework to the worker, incrementing pkg.rework, or filing failure Findings.
    const inputs = pkg ? flow.packages.filter((p) => p.candidate?.target === pkg.id && p.state === 'returned') : [];
    if (isSession && effective === 'verified' && inputs.length) {
      const pins = collectPinnedSets(sessionStore.all());
      if (!requirement || requirement.id !== pkg.requirementId || projectId !== flow.projectId || requirement.withdrawnAt
          || !ACTIVE.includes(flow.state) || pkg.sessionId !== event.sessionId || session?.phase !== 'awaiting_review'
          || !session.attentionTimestamp || (event.packet?.returnKey ?? event.key) !== `${session.id}:session.returned:${session.attentionTimestamp}`
          || session.paused || session.pausedAt || session.stopRequestedAt || session.archivedAt || session.daemonArchivedAt
          || session.daemonDeletedAt || isSessionBusy(session) || decisions?.hasOpen?.(session) || isSessionRowPinned(session, pins)
          || inputs.some((p) => !currentCandidate(flow, p, pkg, pins))) {
        throw conflict('candidate_changed', 'recheck the current integration and its inputs');
      }
      assertOwnerApprovalUnlocked(requirement);
      const checked = new Set((verdict.stages?.stage2?.checkedItems ?? []).map((item) => item.item ?? item));
      if (inputs.map(candidateRef).some(({ id, hash }) => !hash || !checked.has(`${id}@${hash}`))) {
        throw new BridgeError(422, 'candidate_inputs_unchecked', 'include each verified id@hash in stage2.checkedItems');
      }
    }
    if (isSession && effective === 'verified' && (guards.multiStageVerify.enabled || inputs.length)) {
      const stageEval = evaluateVerificationStages({ verdict, event, flow, pkg, requirement, followups: linkedFollowups, session, verifierConfig: cfg.verifier });
      if (!stageEval.ok) {
        throw new BridgeError(422, 'verification_stages_missing', missingStagesMessage(stageEval), {
          details: { missing: stageEval.missing, reasons: stageEval.reasons },
        });
      }
      result.stages = stageEval.stages;
      result.verifierSelection = stageEval.selection;
    }

    // Empty-return / capacity-waiting guard: a session still queued for Mac mini capacity
    // or exiting with 0-char empty output (no slip, no assistant reply) must NEVER increment
    // pkg.rework, pollute failure-index, or raise '手直しが収束しません' on the Decision Board.
    if (isSession && effective === 'rework' && session && !triggeredSurfaceAutoRework) {
      cachedLastText = await runners.lastReply?.(session.id).catch(() => '') ?? '';
      if (isEmptyOrCapacityOnly(cachedLastText)) {
        const observed = typeof runners.observeStatus === 'function'
          ? await runners.observeStatus(session.id).catch(() => null)
          : null;
        const liveSession = observed ? { ...session, ...observed } : session;
        if (isSessionCapacityWaiting(liveSession) || liveSession.phase === 'running') {
          if (pkg && pkg.state === 'returned') {
            flows.setPackage(flow.id, pkg.id, (draft) => Object.assign(draft, { state: 'running', returnedAt: null }));
          }
          const acked = inbox.ack(eventId, { verdict: 'noted', note: '容量待ち・実行中のため手直し再送を抑止' }, { by: 'bridge' });
          report('rework_suppressed_capacity_waiting', { eventId, sessionId: session.id, flowId: flow?.id ?? null, packageId: pkg?.id ?? null });
          return { event: acked.event, replayed: false, applied: 'waiting_capacity', suppressed: 'capacity_waiting' };
        }
        const prevEmptyRetries = pkg?.emptyRetries ?? 0;
        if (!pkg || prevEmptyRetries < MAX_EMPTY_RETRIES) {
          const beganAt = stamp();
          const baseFollowup = verdict.followup || 'Your previous turn produced no visible assistant reply or Handoff Slip. Continue the assigned task, verify real artifacts, and return a complete Handoff Slip (RESULT, REQUEST, CHANGED, VERIFIED, RESIDUAL, NEEDS_OWNER).';
          const briefParts = pkg ? [
            pkg.title ? `TASK: ${pkg.title}` : null,
            pkg.prompt ? `ORIGINAL BRIEF:\n${chars(pkg.prompt, 4000)}` : null,
            pkg.completion ? `DONE CONDITION: ${chars(pkg.completion, 600)}` : null,
            'HYGIENE: Stage any temporary files inside /Users/laa/work/<task>-<YYYYMMDD>/ (never directly under /tmp) and clean them up before returning.',
          ].filter(Boolean) : [];
          const retryText = briefParts.length ? `${baseFollowup}\n\n${briefParts.join('\n\n')}` : baseFollowup;
          await runners.send({
            sessionId: session.id,
            messageId: `${event.id}:empty-retry:${prevEmptyRetries + 1}`,
            text: retryText,
          });
          if (pkg) {
            flows.setPackage(flow.id, pkg.id, (draft) => Object.assign(draft, {
              state: 'running',
              emptyRetries: (draft.emptyRetries ?? 0) + 1,
              returnedAt: null,
              resumedAt: beganAt,
            }));
          }
          const acked = inbox.ack(eventId, { verdict: 'noted', note: `空返却のため手直し回数を消費せず再実行（${prevEmptyRetries + 1}/${MAX_EMPTY_RETRIES}）` }, { by: 'bridge' });
          report('rework_converted_to_empty_retry', { eventId, sessionId: session.id, emptyRetries: prevEmptyRetries + 1 });
          return { event: acked.event, replayed: false, applied: 'empty_retry', emptyRetries: prevEmptyRetries + 1 };
        }
        // After MAX_EMPTY_RETRIES consecutive empty outputs with no assistant reply at all,
        // stop cleanly without filing a spurious '手直しが収束しません' Decision Board card.
        stopPackage(flow.id, pkg.id, { stopReason: 'empty_output_exhausted', note: '空返却が連続したため自動停止（判断ボード起票なし）' });
        const acked = inbox.ack(eventId, { verdict: 'noted', note: '空返却が連続したため作業包を自動停止' }, { by: 'bridge' });
        report('package_stopped_empty_output_exhausted', { eventId, sessionId: session.id, flowId: flow.id, packageId: pkg.id });
        return { event: acked.event, replayed: false, applied: 'stopped', stopReason: 'empty_output_exhausted' };
      }
    }

    // Failure index guard: record rework, block only identical retries (same package, same signature, unchanged preconditions),
    // and enrich rework prompts with at most 3 matching known failure entries.
    if (isSession && effective === 'rework' && guards.failureIndex.enabled && resolvedFailureIndex) {
      const lastText = cachedLastText !== null ? cachedLastText : (session ? (await runners.lastReply?.(session.id).catch(() => '') ?? '') : '');
      const changed = parseSlip(lastText).slip.CHANGED || '';
      const failedIds = verdict.acceptance.filter((item) => item.status === 'failed').map((item) => item.id).sort();
      const signature = `rework:${failedIds.length ? `${failedIds.join(',')}:` : ''}${verdict.followup}`;
      const preconditions = {
        profile: pkg?.effectiveProfile ?? pkg?.profile ?? session?.profile ?? 'unknown',
        ...(failedIds.length ? { failedAcceptance: failedIds.join(',') } : {}),
        ...(changed ? { changed } : {}),
      };
      const refutation = failedIds.length
        ? `Acceptance items (${failedIds.join(', ')}) pass against observed output.`
        : 'Changed artifact/test output resolves the rework cause.';
      const ownerTexts = ownerTextsOf(flow, requirement);
      const retryCheck = resolvedFailureIndex.checkRetry({ packageId: pkg?.id ?? null, signature, preconditions, ownerTexts, limits: guards.failureIndex });
      recordFailureAndPropose({
        flowId: flow?.id ?? null,
        packageId: pkg?.id ?? null,
        repo: pkg?.repo ?? flow?.request?.repo ?? null,
        kind: 'rework',
        signature,
        preconditions,
        refutation,
        evidence: `event:${event.id}${session ? `:session:${session.id}` : ''}`,
        ownerTexts,
      }, cfg);
      if (retryCheck.block && pkg) {
        effective = 'needs_owner';
        verdict.decision = {
          title: IDENTICAL_RETRY_TITLE,
          summary: `「${chars(pkg.title, 60)}」は前提条件が変わらないまま同じ失敗（${chars(retryCheck.signature, 60)}）が反復したため自動再送を止めました。`,
          options: ['前提や方針を変えて手直しする', STOP_WORK_OPTION],
          actions: ['rework', 'stop'],
          recommended: 0,
          impact: '【任せられる】同一の失敗条件での再送を抑止しました',
        };
        result.applied = 'needs_owner';
        result.escalated = 'identical_retry';
        result.blockedSignature = retryCheck.signature;
      } else {
        const knownFailures = resolvedFailureIndex.match({ repo: pkg?.repo ?? flow?.request?.repo ?? null, packageId: pkg?.id ?? null, flowId: flow?.id ?? null,
          limit: guards.failureIndex.maxPerPrompt, limits: guards.failureIndex });
        verdict.followup = reworkPrompt({ followup: verdict.followup, knownFailures });
      }
    }

    // A package that has used its rework allowance is not sent back again: it becomes a board item.
    if (effective === 'rework' && pkg && pkg.rework >= reworkLimit(pkg, guards)) {
      effective = 'needs_owner';
      verdict.decision = { title: REWORK_LIMIT_TITLE, summary: `「${chars(pkg.title, 60)}」は手直しを${pkg.rework}回行っても照合を通りませんでした。${verdict.note ?? ''}`,
        options: ['直す範囲を絞ってもう一度手直しする', STOP_WORK_OPTION], actions: ['rework', 'stop'], recommended: 1, impact: '【任せられる】手直しの上限に達しました' };
      result.escalated = 'rework_limit';
    }

    if (isSession && effective === 'verified') {
      const verifierActor = verdict.by === 'reviewer' ? 'reviewer' : 'monet';
      const surfaceProof = verdict.surfaceProof ?? verdict.stages?.stage2?.surfaceProof ?? null;
      if (verifierActor === 'reviewer' && linkedFollowups.length && typeof followupStore?.recordIndependentVerification === 'function') {
        const remSid = session?.delegate?.sessionId ?? session?.id ?? null;
        for (const fup of linkedFollowups) {
          if (fup.target?.requirementId && fup.target.requirementId !== requirementId) continue;
          try {
            followupStore.recordIndependentVerification(fup.id, {
              verifiedBy: 'reviewer',
              surfaceProof,
              remediationSessionId: remSid,
            });
          } catch { /* Best-effort defectLoop sync to linked followups. */ }
        }
      }
      if (requirement) {
        const acceptance = merged();
        // With several packages on one requirement, only the last one's verdict completes it.
        const others = flow && pkg ? flow.packages.filter((item) => item.requirementId === pkg.requirementId && item.id !== pkg.id && !PACKAGE_DONE.includes(item.state) && !inputs.includes(item)) : [];
        const complete = others.length === 0;
        const stageEvidence = verdict.stages?.stage2?.evidence ?? null;
        const baseDl = requirement.defectLoop ?? linkedFollowups.find((f) => f?.defectLoop)?.defectLoop ?? null;
        const nextDefectLoop = baseDl
          ? {
            ...baseDl,
            ...(typeof baseDl.originalOwnerQuote === 'string'
              ? { originalOwnerQuote: clipBytes(baseDl.originalOwnerQuote, 1000) }
              : {}),
            ...(verifierActor === 'reviewer' ? { independentVerifiedBy: 'reviewer' } : {}),
          }
          : null;
        const defectLoopNeedsPrevention = Boolean(
          nextDefectLoop?.isOwnerCorrection === true
          && !(nextDefectLoop.antiRecurrenceRule || nextDefectLoop.regressionTest),
        );
        const defectLoopNeedsIndependent = Boolean(
          nextDefectLoop?.isOwnerCorrection === true
          && !(nextDefectLoop.independentVerifiedBy || verifierActor === 'reviewer'),
        );
        const canCompleteReq = complete && !defectLoopNeedsPrevention && !defectLoopNeedsIndependent;
        const body = {
          ...(requirement.acceptance ? { acceptance } : {}),
          ...(nextDefectLoop ? { defectLoop: nextDefectLoop } : {}),
          ...(canCompleteReq ? {
            status: 'completed',
            verifiedBy: verifierActor,
            note: verdict.note,
            ...(stageEvidence ? { evidence: stageEvidence } : {}),
            ...(surfaceProof ? { surfaceProof } : {}),
          } : {}),
        };
        if (inputs.length && !canCompleteReq) throw conflict('integration_incomplete', 'all candidate gates must be satisfied together');
        // The Bridge flow pipeline is the authorized DESIGN_AUTHORS writer ('monet'); preserve `verifiedBy: verifierActor`.
        if (Object.keys(body).length) requirements.update(projectId, requirement.id, body, 'monet');
        result.requirement = canCompleteReq
          ? 'completed'
          : defectLoopNeedsPrevention
            ? 'pending_defect_prevention'
            : defectLoopNeedsIndependent
              ? 'pending_independent_verify'
              : 'in_progress';
      }
      if (pkg) flows.setPackage(flow.id, pkg.id, (draft, whole) => {
        Object.assign(draft, { state: 'verified', verifiedAt: iso, note: verdict.note,
          ...(result.stages ? { verificationStages: result.stages } : {}) });
        for (const input of inputs) {
          const ready = whole.packages.find((p) => p.id === input.id);
          if (ready?.state !== 'returned' || ready.candidate?.eventId !== input.candidate.eventId) {
            throw conflict('candidate_changed', 'integration inputs changed while verifying');
          }
          Object.assign(ready, { state: 'verified', verifiedAt: iso, integratedBy: pkg.id });
        }
      });
      if (session?.id) {
        const freshFlow = flow ? (flows.get(flow.id) ?? flow) : null;
        const freshPkg = freshFlow && pkg ? (freshFlow.packages.find((item) => item.id === pkg.id) ?? pkg) : pkg;
        await archiveSessionSafe(session.id, freshPkg ? 'package_verified' : 'inbox_verified', {
          requireCompleteGate: true, flow: freshFlow, pkg: freshPkg, event, verifier: verifierActor, verdictNote: verdict.note, lastText: cachedLastText,
        });
      }
    } else if (isSession && effective === 'rework') {
      if (!session) throw conflict('session_missing', 'the session of this event no longer exists');
      const beganAt = stamp();
      await runners.send({ sessionId: session.id, messageId: `${event.id}:rework`, text: verdict.followup });
      if (requirement?.acceptance && verdict.acceptance.length) requirements.update(projectId, requirement.id, { acceptance: merged() }, 'monet');
      if (pkg) flows.setPackage(flow.id, pkg.id, (draft) => Object.assign(draft, { state: 'running', rework: draft.rework + 1, returnedAt: null, resumedAt: beganAt }));
    } else if (effective === 'needs_owner') {
      const d = verdict.decision;
      // One rework-limit / identical-retry item per package: a further return of
      // the same package while it is open joins it instead of raising a duplicate.
      const pending = (result.escalated === 'rework_limit' || result.escalated === 'identical_retry') && flow && pkg
        ? openVerdictDecision(flow, pkg.id, d.title)
        : null;
      if (!pending && flow && pkg && verdictBudgetExhausted(flow, pkg.id, guards)) {
        stopPackage(flow.id, pkg.id, { stopReason: 'decision_budget_exhausted', note: verdict.note ?? d.title });
        effective = 'noted';
        result.applied = 'stopped';
        result.stopped = true;
        result.stopReason = 'decision_budget_exhausted';
      } else {
        const decision = pending ?? raiseDecision({ requestId: `${event.id}:decision`, title: d.title, summary: d.summary, options: d.options, recommended: d.recommended, impact: d.impact,
          sessionId: session?.id ?? null, name: session?.name ?? (flow ? `要件フロー｜${chars(flow.request.title, 40)}` : null),
          origin: { kind: 'flow', purpose: 'verdict', flowId: flow?.id ?? null, packageId: pkg?.id ?? null } });
        if (pending) result.joined = pending.id;
        result.decisionId = decision.id;
        if (requirement && requirement.status !== 'completed') requirements.update(projectId, requirement.id, { status: 'awaiting_decision' }, 'monet');
        if (flow && pkg) {
          flows.update(flow.id, (draft) => {
            if (!draft.decisions.some((item) => item.id === decision.id)) {
              draft.decisions.push({ key: `verdict:${event.id}`, purpose: 'verdict', packageId: pkg.id, id: decision.id, title: d.title,
                options: d.options, ...(Array.isArray(d.actions) ? { actions: d.actions } : {}), recommended: d.recommended, answer: null });
            }
            const row = draft.packages.find((item) => item.id === pkg.id);
            if (row && row.state !== 'verified') row.state = 'blocked';
          });
          flows.advance(flow.id, ACTIVE, 'awaiting_decision', { resume: 'verifying' }, { by: 'monet', note: chars(d.title, 80) });
        } else {
          // Outside a flow the event itself remembers where the answer goes.
          inbox.annotate(event.id, { decisionId: decision.id, projectId, packet: { forwardTo: isSession ? session?.id ?? null : null } });
        }
      }
    } else if (isSession && pkg && ['noted', 'not_mine'].includes(effective)) {
      // Nothing to verify yet: the session goes on, and its next return is a new event.
      flows.setPackage(flow.id, pkg.id, (draft) => { if (draft.state === 'returned') Object.assign(draft, { state: 'running', resumedAt: iso }); });
    }

    if (verdict.report && flow) flows.update(flow.id, (draft) => { draft.report = verdict.report; });
    const surfaceTruthSummary = result.surfaceTruth
      ? {
        ok: result.surfaceTruth.ok === true,
        required: (result.surfaceTruth.required ?? []).map((s) => s.surface),
        failedCodes: (result.surfaceTruth.failures ?? []).map((f) => f.code),
        signature: (result.surfaceTruth.failures ?? []).map((f) => `${f.surface}:${f.code}`).sort().join(','),
      }
      : null;
    const verdictEvidence = verdict.stages?.stage2?.evidence ?? null;
    const verdictCheckedItems = Array.isArray(verdict.stages?.stage2?.checkedItems) ? verdict.stages.stage2.checkedItems : null;
    const acked = inbox.ack(event.id, {
      verdict: effective, note: verdict.note,
      ...(result.decisionId ? { decisionId: result.decisionId } : {}),
      ...(verdict.residualDisposition ? { residualDisposition: verdict.residualDisposition } : {}),
      ...(verdictEvidence ? { evidence: verdictEvidence } : {}),
      ...(verdictCheckedItems?.length ? { checkedItems: verdictCheckedItems } : {}),
      ...(surfaceTruthSummary ? { surfaceTruth: surfaceTruthSummary } : {}),
    }, { by: verdict.by === 'reviewer' ? 'reviewer' : 'monet' });
    if (isSession && !pkg?.stoppedAt && ['verified', 'noted'].includes(effective) && verdict.by !== 'reviewer') {
      wakeReview(acked.event, session);
    }
    if (result.decisionId) { scan(); await consume(); }
    if (flow) await run(flow.id);
    const reports = await settle({ caller });
    return { event: acked.event, replayed: false, ...result, flow: flow ? summary(flows.get(flow.id)) : null, reports };
  }

  // The single report: when every requirement of the flow's request is verified,
  // the existing completion reporter sends one `monet.report` (deduplicated per
  // project and request). It needs the authenticated Monet caller, so it runs
  // inside Monet's own calls (verdict, claim) and never from a timer.
  async function settle({ caller = null } = {}) {
    if (!reporter || !caller) return [];
    const out = [];
    for (const flow of flows.list({ state: 'verifying' })) {
      if (!flow.packages.length || !flow.packages.every((item) => PACKAGE_DONE.includes(item.state))) continue;
      const rows = requirements.list(flow.projectId).filter((item) => flow.requirementIds.includes(item.id));
      if (!rows.length || !rows.every(isVerified)) continue;
      const reportRequestId = rows.find((item) => item.requestId === flow.requestId)?.requestId
        ?? rows.find((item) => typeof item.requestId === 'string' && item.requestId)?.requestId
        ?? flow.requestId;
      let outcome;
      try { outcome = await reporter({ caller, projectId: flow.projectId, requestId: reportRequestId }); } catch (error) { outcome = { sent: false, reason: codeOf(error) }; }
      const flowHasOwnOpenDecision = (flow.decisions ?? []).some((d) => {
        const rec = decisionStore.get?.(d.id);
        return rec ? rec.status === 'open' : d.status === 'open';
      });
      const done = outcome.sent || outcome.queued
        || ['duplicate', 'muted', 'blocked_by_policy', 'no_requirements'].includes(outcome.reason)
        || (outcome.reason === 'decision_pending' && !flowHasOwnOpenDecision);
      if (done) {
        const waived = flow.packages.filter((item) => item.state === 'waived');
        const waivedResidual = waived.map((item) => `${item.id}（免除: ${item.waiveNote ?? item.note ?? '理由記載なし'}）`).join(' / ');
        const baseLines = flow.report ?? { result: `要件${rows.length}件を完了`, verification: chars(rows.map((item) => item.note).filter(Boolean).join(' / '), 200), residual: 'なし' };
        const lines = waivedResidual
          ? {
            ...baseLines,
            residual: chars(
              baseLines.residual && !['なし', 'none'].includes(String(baseLines.residual).trim().toLowerCase())
                ? `${baseLines.residual} / ${waivedResidual}`
                : waivedResidual,
              200,
            ),
          }
          : baseLines;
        const reported = flows.advance(flow.id, 'verifying', 'reported', { reportedAt: stamp(), report: lines, ...ok }, { by: 'monet', note: outcome.reason ?? 'sent' }).flow;
        await archiveFlowSessions(reported, 'flow_reported');
      }
      out.push({ flowId: flow.id, reported: done, reason: outcome.reason ?? null });
    }
    return out;
  }

  // Monet-only package resolution: reopen a stopped package (granting one rework
  // and sending a Japanese note with a stable message id) or waive it so
  // dependents can proceed and the flow report records it as residual.
  async function resolvePackage(flowId, packageId, { action, note, by = 'monet', caller = null } = {}) {
    if (!PACKAGE_ID.test(packageId ?? '')) throw badRequest('payload_invalid', 'invalid packageId');
    if (!['reopen', 'waive'].includes(action)) throw badRequest('payload_invalid', 'action must be reopen or waive');
    if (typeof note !== 'string' || !note.trim() || [...note.trim()].length > 2000) {
      throw badRequest('payload_invalid', 'note must be non-empty text up to 2000 characters');
    }
    const cleanNote = note.trim();
    if (!isOwnerSurface(cleanNote)) throw new BridgeError(422, 'owner_surface_language', 'note: 日本語で入力してください。');
    const flow = flows.get(flowId);
    if (!flow) throw notFound('flow not found');
    const pkg = flow.packages.find((item) => item.id === packageId);
    if (!pkg) throw notFound('flow package not found');
    if (CLOSED_STATES.includes(flow.state) && !(flow.state === 'failed' && flow.failure?.code === 'package_stopped')) {
      throw conflict('flow_closed', 'flow is already closed');
    }
    if (pkg.state !== 'stopped') throw conflict('package_not_stopped', 'only a stopped package can be resolved');

    const at = stamp();
    if (action === 'reopen') {
      if (!pkg.sessionId || !sessionStore.get(pkg.sessionId)) {
        throw conflict('session_missing', 'the session of this package no longer exists');
      }
      const reopenCount = (pkg.reopenCount ?? 0) + 1;
      const messageId = `${flow.id}:${pkg.id}:reopen:${reopenCount}`;
      await runners.send({ sessionId: pkg.sessionId, messageId, text: cleanNote });
      flows.setPackage(flow.id, pkg.id, (draft) => {
        Object.assign(draft, {
          state: 'running',
          reopenedAt: at,
          resumedAt: at,
          returnedAt: null,
          reopenCount,
          reopenNote: chars(cleanNote, 200),
          reworkGrants: (draft.reworkGrants ?? 0) + 1,
          stopReason: null,
        });
      });
      if (pkg.requirementId) {
        try {
          const req = requirements.get(flow.projectId, pkg.requirementId);
          if (req && req.status !== 'completed' && !req.withdrawnAt) {
            requirements.update(flow.projectId, pkg.requirementId, { status: 'in_progress' }, by);
          }
        } catch { /* Requirement may be missing or withdrawn. */ }
      }
      const cur = flows.get(flow.id);
      if (cur.state === 'failed') {
        const next = cur.packages.some((item) => item.state === 'waiting') ? 'dispatching' : 'verifying';
        flows.advance(flow.id, 'failed', next, { ...ok, resume: null }, { by, note: chars(`作業包を再開（${pkg.id}）`, 80) });
      }
      await run(flow.id);
      const after = flows.get(flow.id);
      return { flow: summary(after), package: after.packages.find((item) => item.id === pkg.id), action, messageId };
    }

    flows.setPackage(flow.id, pkg.id, (draft) => {
      Object.assign(draft, {
        state: 'waived',
        waivedAt: at,
        waiveNote: chars(cleanNote, 200),
        note: chars(cleanNote, 200),
      });
    });
    if (pkg.sessionId) await archiveSessionSafe(pkg.sessionId, 'package_waived');
    try { withdrawSettled(); } catch { /* Best-effort settlement. */ }
    const cur = flows.get(flow.id);
    if (cur.state === 'failed') {
      const next = cur.packages.some((item) => item.state === 'waiting') ? 'dispatching' : 'verifying';
      flows.advance(flow.id, 'failed', next, { ...ok, resume: null }, { by, note: chars(`作業包を免除（${pkg.id}）`, 80) });
    }
    await run(flow.id);
    const reports = await settle({ caller });
    const after = flows.get(flow.id);
    return { flow: summary(after), package: after.packages.find((item) => item.id === pkg.id), action, reports };
  }

  // Idempotent reconciliation on each tick: in open flows, any busy package
  // whose latest applied verdict answer is stop becomes stopped, unless it was
  // reopened after that answer. Reads decisionStore at most once per pass.
  function reconcileStoppedPackages() {
    const openFlows = flows.list({ open: true });
    const candidates = [];
    for (const flow of openFlows) {
      for (const pkg of flow.packages ?? []) {
        if (!PACKAGE_BUSY.includes(pkg.state)) continue;
        const applied = (flow.decisions ?? []).filter(
          (item) => item.purpose === 'verdict' && item.packageId === pkg.id && item.applied && item.answer !== null,
        );
        if (!applied.length) continue;
        candidates.push({ flow, pkg, applied });
      }
    }
    if (!candidates.length) return 0;
    const byId = new Map(readDecisionsView().map((row) => [row.id, row]));
    let reconciled = 0;
    for (const { flow, pkg, applied } of candidates) {
      let latest = applied[applied.length - 1];
      let latestTs = Date.parse(latest.answeredAt ?? byId.get(latest.id)?.answer?.answeredAt ?? '') || 0;
      for (const item of applied) {
        const ts = Date.parse(item.answeredAt ?? byId.get(item.id)?.answer?.answeredAt ?? '') || 0;
        if (ts > latestTs) { latest = item; latestTs = ts; }
      }
      const rec = byId.get(latest.id) ?? null;
      const action = resolveVerdictAction(latest, { label: latest.answer, optionIndex: rec?.answer?.optionIndex });
      if (action !== 'stop') continue;
      if (pkg.reopenedAt) {
        const reopenedMs = Date.parse(pkg.reopenedAt);
        if (!Number.isFinite(reopenedMs) || !latestTs || reopenedMs >= latestTs) continue;
      }
      stopPackage(flow.id, pkg.id, { stopReason: 'decision_stop', note: rec?.answer?.reason ?? latest.answer });
      if (rec) markDecisionDelivered(rec);
      reconciled += 1;
    }
    return reconciled;
  }

  // --- withdraw, tick, views ----------------------------------------------------------

  async function withdraw(flowId, { withRequirements = false, detachRequirements = false, by = 'monet' } = {}) {
    const flow = flows.get(flowId);
    if (!flow) throw notFound('flow not found');
    const disposeRequirements = (target) => {
      const withdrawnRequirements = [];
      const detachedRequirements = [];
      if (withRequirements) {
        for (const id of target.requirementIds ?? []) {
          try {
            requirements.withdraw(target.projectId, id, '要件フローを取下げ');
            withdrawnRequirements.push(id);
          } catch { /* Already withdrawn or owner-approval locked. */ }
        }
      } else if (detachRequirements) {
        for (const id of target.requirementIds ?? []) {
          try {
            const current = requirements.get(target.projectId, id);
            if (current && current.flowId === target.id) {
              requirements.update(target.projectId, id, { flowId: null });
              detachedRequirements.push(id);
            }
          } catch { /* Already withdrawn or not linked. */ }
        }
      }
      return { withdrawnRequirements, detachedRequirements };
    };
    if (CLOSED_STATES.includes(flow.state)) {
      if ((withRequirements || detachRequirements) && (flow.state === 'failed' || flow.state === 'withdrawn')) {
        const disposed = disposeRequirements(flow);
        return { flow, withdrawn: flow.state === 'withdrawn', stopped: [], ...disposed };
      }
      return { flow, withdrawn: flow.state === 'withdrawn' };
    }
    const moved = flows.advance(flowId, flow.state, 'withdrawn', { retryAt: null }, { by }).flow;
    for (const item of moved.decisions) if (item.id && item.answer === null) { try { decisionStore.withdraw(item.id, 'flow_withdrawn', { ifOpen: true }); } catch { /* Already closed. */ } }
    const stopped = [];
    const sessionsToStop = [moved.advisor?.state === 'running' ? moved.advisor.sessionId : null, ...moved.packages.filter((item) => PACKAGE_BUSY.includes(item.state)).map((item) => item.sessionId)].filter(Boolean);
    for (const id of sessionsToStop) {
      try { await runners.stop(id); stopped.push(id); } catch { /* A session that already ended needs no stop. */ }
    }
    await archiveFlowSessions(moved, 'flow_withdrawn', { stoppedIds: new Set(stopped), includeStoppedPackages: true });
    const disposed = disposeRequirements(moved);
    return { flow: flows.get(flowId), withdrawn: true, stopped, ...disposed };
  }

  // Open board items this flow machinery raised whose flow, package or
  // requirement has settled (decisions/settled.mjs). Each store is read once.
  function settledDecisions(records) {
    const projectRows = new Map();
    const readProj = typeof projects.getView === 'function' ? (id) => projects.getView(id) : (id) => projects.get(id);
    const requirement = (projectId, id) => {
      if (!projectRows.has(projectId)) projectRows.set(projectId, readProj(projectId)?.requirements ?? null);
      return projectRows.get(projectId)?.find((item) => item.id === id) ?? null;
    };
    const allFlows = typeof flows.listView === 'function' ? flows.listView() : flows.list();
    return settledFlowDecisions({ records, flows: allFlows, events: inbox.list({ limit: 500 }), requirement });
  }
  // The board's reconcile pass does this on every read; the tick covers a board nobody reads.
  function withdrawSettled() {
    const due = settledDecisions(readDecisionsView());
    const withdrawn = due.size ? decisionStore.withdrawSettled([...due.keys()]) : [];
    for (const id of withdrawn) report('decision_flow_settled', { id, cause: due.get(id) });
    return withdrawn;
  }

  let lastOrphanArchiveAt = -Infinity;
  async function reconcileOrphanFlowSessions({ force = false } = {}) {
    if (typeof runners.archive !== 'function') return 0;
    const t = now();
    if (!force && t - lastOrphanArchiveAt < ORPHAN_ARCHIVE_INTERVAL_MS) return 0;
    lastOrphanArchiveAt = t;
    const pendingSessionIds = new Set();
    for (const state of ['new', 'claimed']) {
      for (const ev of inbox.list({ state, limit: 200 })) {
        if (ev?.sessionId) pendingSessionIds.add(ev.sessionId);
      }
    }
    let archived = 0;
    const allFlows = typeof flows.listView === 'function' ? flows.listView() : flows.list();
    for (const flow of allFlows) {
      const reopenable = flow.state === 'failed' && flow.failure?.code === 'package_stopped';
      if (CLOSED_STATES.includes(flow.state) && !reopenable) {
        if (flow.withdrawalReason === 'withdrawn_verdict_scope') continue;
        archived += await archiveFlowSessions(flow, 'closed_flow_orphan', { pendingSessionIds });
      } else if (!CLOSED_STATES.includes(flow.state)) {
        if (flow.advisor?.sessionId && ['done', 'failed'].includes(flow.advisor.state)) {
          if (await archiveSessionSafe(flow.advisor.sessionId, 'open_flow_advisor_orphan', { pendingSessionIds })) archived += 1;
        }
        for (const pkg of flow.packages ?? []) {
          if (pkg?.sessionId && PACKAGE_DONE.includes(pkg.state)) {
            if (await archiveSessionSafe(pkg.sessionId, 'open_flow_package_orphan', { pendingSessionIds, requireCompleteGate: pkg.state !== 'waived', flow, pkg })) archived += 1;
          }
        }
      }
    }
    return archived;
  }

  let lastStaleReconcileAt = -Infinity;
  async function reconcileStaleRunningSessions({ force = false, staleRunningMs = DEFAULT_STALE_RUNNING_MS } = {}) {
    if (typeof sessionStore?.all !== 'function') return { selfHealed: 0, stalled: 0 };
    const t = now();
    if (!force && t - lastStaleReconcileAt < SESSION_RECONCILE_INTERVAL_MS) return { selfHealed: 0, stalled: 0 };
    lastStaleReconcileAt = t;
    const ctxMap = buildLifecycleContextMap({ sessionStore, projectStore: projects, followupStore, decisions, flows, inbox });
    let selfHealed = 0;
    let stalled = 0;
    for (const row of sessionStore.all()) {
      if (!row || row.archivedAt || row.daemonArchivedAt || row.daemonDeletedAt || row.routine) continue;
      if (row.phase !== 'running' && row.daemonStatus !== 'running') continue;
      const ctx = ctxMap.forSession(row);
      if (ctx.hasUnackedInbox) continue;
      if (!isStaleRunningSession(row, { now: t, staleRunningMs, ctx })) continue;
      let freshRow = row;
      if (typeof runners?.observeStatus === 'function') {
        const observed = await runners.observeStatus(row.id).catch(() => null);
        const reloaded = sessionStore.get?.(row.id) ?? null;
        if (reloaded) {
          freshRow = reloaded;
        } else if (observed && typeof observed === 'object') {
          freshRow = { ...row, ...observed };
        }
        if (freshRow.phase !== 'running' && freshRow.daemonStatus !== 'running') {
          selfHealed += 1;
          report('session_stale_running_self_healed', { sessionId: freshRow.id, phase: freshRow.phase ?? null, daemonStatus: freshRow.daemonStatus ?? null });
          if (freshRow.phase === 'awaiting_review' || freshRow.phase === 'error') {
            onTransition({ previous: 'running', current: freshRow, child: Boolean(freshRow.parentId), labels: freshRow.labels ?? null });
          }
          continue;
        }
        const freshCtx = buildLifecycleContextMap({ sessionStore, projectStore: projects, followupStore, decisions, flows, inbox }).forSession(freshRow);
        if (freshCtx.hasUnackedInbox || !isStaleRunningSession(freshRow, { now: now(), staleRunningMs, ctx: freshCtx })) continue;
      }
      const stalledInput = stalledSessionEvent({
        current: freshRow,
        child: false,
        labels: freshRow.labels ?? null,
        hasOpenDecision: hasBlockingDecision(freshRow),
      });
      if (!stalledInput) continue;
      const offered = offerSession({ ...stalledInput, packet: { ...stalledInput.packet, reconciled: true } }, freshRow);
      if (offered.created && offered.event?.state === 'new') {
        stalled += 1;
        report('session_stale_running_detected', {
          sessionId: freshRow.id,
          eventId: offered.event.id,
          staleSince: stalledInput.packet.staleSince,
        });
        wake(offered.event.id);
      }
    }
    return { selfHealed, stalled };
  }

  let lastNotedReviewReconcileAt = -Infinity;
  function reconcileStuckAwaitingReview({ force = false, graceMs = NOTED_REVIEW_REENTRY_MS } = {}) {
    if (typeof sessionStore?.all !== 'function') return 0;
    const t = now();
    if (!force && t - lastNotedReviewReconcileAt < SESSION_RECONCILE_INTERVAL_MS) return 0;
    lastNotedReviewReconcileAt = t;
    const ctxMap = buildLifecycleContextMap({ sessionStore, projectStore: projects, followupStore, decisions, flows, inbox });
    const cfg = config();
    const byKey = new Map();
    for (const ev of inbox.list({ kind: 'session.returned', limit: 500 })) {
      if (ev?.key) byKey.set(ev.key, ev);
    }
    let reentered = 0;
    for (const row of sessionStore.all()) {
      if (!row || row.archivedAt || row.daemonArchivedAt || row.daemonDeletedAt || row.parentId || row.routine) continue;
      if (row.phase !== 'awaiting_review' || isSessionBusy(row) || row.paused || row.pausedAt || row.stopRequestedAt) continue;
      if (row.favorite === true || isPinnedLabel(row.labels) || row.labels?.['laa.owner']) continue;
      const ctx = ctxMap.forSession(row);
      if (ctx.isWorkspacePinned || ctx.hasPinnedDescendant || ctx.activeChildren > 0 || (ctx.hasOpenBlockingDecision ?? ctx.hasOpenDecision) || ctx.hasUnackedInbox) continue;
      if (isContinuousSessionRow(row)) continue;
      // Active/stopped flow packages have their own bounded package-check / stop semantics.
      if (findBySession(row.id) || findClosedStoppedBySession(row.id)) continue;
      const input = sessionEvent({ current: row, reconciled: true, hasOpenDecision: false, labels: row.labels ?? null });
      if (!input || input.kind !== 'session.returned') continue;
      const recheckKey = `${input.key}:review-recheck`;
      if (byKey.has(recheckKey)) continue;
      const prior = byKey.get(input.key);
      if (!prior || prior.state !== 'acked' || prior.decisionId) continue;
      if (!['noted', 'not_mine'].includes(prior.verdict?.verdict)) continue;
      if (TERMINAL_NOTED_RE.test(prior.verdict?.note ?? '')) continue;
      const ackedMs = Date.parse(prior.ackedAt ?? prior.at ?? '');
      if (!Number.isFinite(ackedMs) || t - ackedMs < graceMs) continue;
      const requirement = row.projectId ? requirements.forSession(row.projectId, row.id) : null;
      const targetReqId = requirement?.id ?? prior.requirementId ?? null;
      const targetProjectId = row.projectId ?? prior.projectId ?? null;
      const matchedFollowup = findActiveFollowupForSession(row.id, row, { requirementId: targetReqId, projectId: targetProjectId });
      if (prior.handler === 'digest' && !shouldVerifyStandaloneSession(input, row, { requirement, matchedFollowup, cfg })) continue;
      const resolvedRequirementId = requirement?.id ?? matchedFollowup?.target?.requirementId ?? prior.requirementId ?? null;
      const resolvedProjectId = requirement ? targetProjectId : (matchedFollowup?.target?.projectId ?? targetProjectId);
      const next = inbox.offer({
        ...input,
        key: recheckKey,
        handler: 'monet',
        ...(resolvedProjectId ? { projectId: resolvedProjectId } : {}),
        ...(resolvedRequirementId ? { requirementId: resolvedRequirementId } : {}),
        ...(matchedFollowup ? { followupId: matchedFollowup.id } : prior.followupId ? { followupId: prior.followupId } : {}),
        packet: {
          ...input.packet,
          reconciled: true,
          reviewRecheckFor: prior.id,
          returnKey: input.key,
        },
      });
      if (next.created) {
        byKey.set(recheckKey, next.event);
        reentered += 1;
        report('session_noted_review_reentered', {
          sessionId: row.id,
          eventId: next.event.id,
          priorEventId: prior.id,
          priorHandler: prior.handler,
        });
        wake(next.event.id);
      }
    }
    return reentered;
  }

  let ticking = null;
  let lastClosureAt = -Infinity;
  function tick() {
    ticking ??= (async () => {
      try { scan(); } catch (error) { report('monet_inbox_scan_failed', { code: codeOf(error) }); }
      try { reconcileStoppedPackages(); } catch (error) { report('flow_reconcile_stopped_failed', { code: codeOf(error) }); }
      try { withdrawSettled(); } catch (error) { report('decision_flow_settled_failed', { code: codeOf(error) }); }
      await consume();
      if (followupStore?.intakeState && decisions?.hasOpen && now() - lastClosureAt >= 60_000) {
        lastClosureAt = now();
        try {
          const ids = reconcileCheckedReturns({ projects, followupStore, sessionStore, inbox, decisions, now, apply: true });
          if (ids.length) report('checked_returns_reconciled', { count: ids.length });
        } catch (error) { report('checked_returns_retry', { code: codeOf(error) }); }
      }
      for (const flow of flows.list({ open: true })) await run(flow.id);
      try { await reconcileStaleRunningSessions(); } catch (error) { report('flow_stale_running_reconcile_failed', { code: codeOf(error) }); }
      try { reconcileStuckAwaitingReview(); } catch (error) { report('flow_noted_review_reconcile_failed', { code: codeOf(error) }); }
      try { await reconcileOrphanFlowSessions(); } catch (error) { report('flow_orphan_archive_failed', { code: codeOf(error) }); }
    })().finally(() => { ticking = null; });
    return ticking;
  }

  const summary = (flow) => ({ id: flow.id, state: flow.state, projectId: flow.projectId, requestId: flow.requestId, title: flow.request.title, size: flow.size,
    requirementIds: flow.requirementIds, staff: flow.staff.map((row) => ({ role: row.role, state: row.state })), advisor: flow.advisor ? { profile: flow.advisor.profile, state: flow.advisor.state, sessionId: flow.advisor.sessionId } : null,
    packages: flow.packages.map((item) => ({
      id: item.id, title: item.title, profile: item.profile, state: item.state, sessionId: item.sessionId, rework: item.rework,
      ...(item.reworkGrants ? { reworkGrants: item.reworkGrants } : {}),
      ...(item.stoppedAt ? { stoppedAt: item.stoppedAt } : {}),
      ...(item.stopReason ? { stopReason: item.stopReason } : {}),
      ...(item.reopenedAt ? { reopenedAt: item.reopenedAt } : {}),
      ...(item.waivedAt ? { waivedAt: item.waivedAt } : {}),
    })),
    decisions: flow.decisions.map((item) => ({ id: item.id, purpose: item.purpose, title: item.title, answer: item.answer, ...(item.blockedBy ? { blockedBy: item.blockedBy } : {}),
      ...(item.settled ? { settled: item.settled } : {}) })),
    failure: flow.failure, report: flow.report, createdAt: flow.createdAt, updatedAt: flow.updatedAt, reportedAt: flow.reportedAt });

  return {
    start, tick, run, onTransition, scan, consume, claim, applyVerdict, settle, withdraw, resolvePackage, reconcileStoppedPackages, reconcileOrphanFlowSessions, reconcileStaleRunningSessions, reconcileStuckAwaitingReview, summary, settledDecisions, withdrawSettled,
    failureIndex: resolvedFailureIndex,
    // A synthetic return for one session, to exercise the verification path on a real conversation.
    replay(sessionId) {
      const row = sessionStore.get(sessionId);
      if (!row) throw notFound('session not found');
      const input = sessionEvent({ current: { ...row, phase: 'awaiting_review' }, reconciled: true });
      if (!input) throw conflict('session_not_replayable', 'child, routine and archived sessions are not verified');
      const hit = findBySession(sessionId);
      const requirement = !hit && row.projectId ? requirements.forSession(row.projectId, sessionId) : null;
      return inbox.offer({ ...input, key: `${sessionId}:replay:${now()}`, handler: 'monet', flowId: hit?.flow.id ?? null, projectId: hit?.flow.projectId ?? row.projectId ?? null,
        packageId: hit?.pkg?.id ?? null, requirementId: hit?.pkg?.requirementId ?? requirement?.id ?? null }).event;
    },
    digest: () => monetDigest({ events: inbox.list({ limit: 40 }), flows: flows.list() }),
    // Everything started in the background (staff consults, event handling) has finished.
    async idle() { while (background.size || ticking || consuming) await Promise.allSettled([...background, ticking, consuming].filter(Boolean)); },
  };
}
