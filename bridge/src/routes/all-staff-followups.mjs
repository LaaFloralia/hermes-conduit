// /v1/monet/all-staff/followups — All Staff deferred follow-up queue HTTP API.
//
// Accessible by BOTH:
// 1. Paired owner devices (Hortensia iOS / Mac Catalyst) with `sessions:read` / `sessions:write`
// 2. Trusted Monet runner (`LAA_BRIDGE_MONET_TOKEN`) via `monetAuthorizer`
//
// Owner-approval lock invariants:
// - Linked Project requirement locks are cross-checked on every read, evaluate, update and trigger.
// - Monet/automation callers can NEVER auto-trigger a locked follow-up (returns 403 `owner_approval_required`)
//   and can NEVER clear `requiresOwnerApproval` from true to false.

import { createHash } from 'node:crypto';
import { authenticate, hasScope } from '../auth.mjs';
import { BridgeError, badRequest, notFound } from '../errors.mjs';
import { monetAuthorizer } from './monet.mjs';
import { parseObjectBody } from './state-file.mjs';
import {
  ACTIVE_FOLLOWUP_STATUSES,
  FOLLOWUP_ID,
  FOLLOWUP_STATUSES,
  attentionRank,
  compactFollowupProjection,
  computeFollowupCounts,
  decorateFollowup,
  evaluateReconciliationCoverage,
  indexSessions,
  syncTargetRequirementFromFollowup,
} from '../all-staff-followups.mjs';
import {
  MESSAGE_UID,
  extractOwnerSpans,
  latestAllStaffRowId,
  ownerMessageSha256,
} from '../all-staff-intake.mjs';

function makeDualAuthorizer({ deviceStore, tokenHash, onDeviceAuth = null }) {
  const checkMonet = monetAuthorizer(tokenHash);
  return (req, { scope }) => {
    const authHeader = req.headers.authorization;
    if (typeof authHeader !== 'string' || !authHeader.trim()) {
      throw new BridgeError(401, 'unauthenticated', 'Bearer token is required');
    }
    // 1. Try trusted Monet runner credential first (constant-time SHA-256 compare).
    try {
      const monetCaller = checkMonet(req);
      return { callerKind: 'monet', monetCaller, device: null };
    } catch {
      // Fall through to paired device authentication.
    }
    // 2. Try paired owner device authentication.
    if (!deviceStore) {
      throw new BridgeError(401, 'invalid_token', 'token is not recognised');
    }
    const auth = authenticate(deviceStore.read(), authHeader);
    if (auth.reason === 'missing') throw new BridgeError(401, 'unauthenticated', 'Bearer token is required');
    if (auth.reason === 'invalid_token') throw new BridgeError(401, 'invalid_token', 'token is not recognised');
    if (auth.reason === 'token_revoked') throw new BridgeError(401, 'token_revoked', 'device has been revoked');
    // These routes authenticate outside the main pipeline; record the device's
    // last use here too so a token used only on them is not shown as idle (BUS-567 F2).
    onDeviceAuth?.(auth.device);
    if (scope && !hasScope(auth.device, scope)) {
      throw new BridgeError(403, 'insufficient_scope', `device is missing scope ${scope}`);
    }
    return { callerKind: 'owner', monetCaller: null, device: auth.device };
  };
}

function parseStatusFilter(url) {
  const raw = url.searchParams.get('status');
  if (!raw) return null;
  const statuses = new Set();
  for (const part of raw.split(',')) {
    const clean = part.trim();
    if (!clean) continue;
    if (!FOLLOWUP_STATUSES.includes(clean)) {
      throw badRequest('payload_invalid', `invalid status filter: ${clean}`);
    }
    statuses.add(clean);
  }
  return statuses.size > 0 ? statuses : null;
}

function sortItems(items) {
  const rank = {
    completed_pending_owner: 0,
    ready: 1,
    in_progress: 2,
    triggered: 3,
    waiting: 4,
    completed: 5,
    cancelled: 6,
  };
  return [...items].sort((a, b) => {
    const diff = (rank[a.status] ?? 9) - (rank[b.status] ?? 9);
    if (diff !== 0) return diff;
    const attDiff = attentionRank(a) - attentionRank(b);
    if (attDiff !== 0) return attDiff;
    return String(b.updatedAt ?? '').localeCompare(String(a.updatedAt ?? ''))
      || String(a.id).localeCompare(String(b.id));
  });
}

export function createAllStaffFollowupRoutes({
  followups,
  deviceStore = null,
  onDeviceAuth = null,
  projectStore = null,
  sessionStore = null,
  tokenHash = null,
  proactive = null,
  verifiedSessionIds = () => [],
  archiveFollowupSessions = null,
  latestRowId = () => latestAllStaffRowId(),
  now = () => Date.now(),
}) {
  const authorize = makeDualAuthorizer({ deviceStore, tokenHash, onDeviceAuth });

  function readContext() {
    const projectsById = new Map((projectStore?.list?.() ?? []).map((project) => [project.id, project]));
    const sessions = sessionStore?.all?.() ?? [];
    const sessionsById = new Map(sessions.map((session) => [session.id, session]));
    // Build the session lookup index once per request instead of rebuilding it
    // inside `decorateFollowup` for every follow-up item (O(F * N) -> O(N + F)).
    const sessionIndex = indexSessions(sessionsById);
    const intake = typeof followups.intakeState === 'function' ? followups.intakeState().intake : {};
    return { projectsById, sessionsById, sessionIndex, intake };
  }

  function currentCounts() {
    return typeof followups.counts === 'function' ? followups.counts() : computeFollowupCounts(followups.all());
  }

  function parseReplySpec(raw) {
    if (raw === undefined || raw === null) return null;
    if (typeof raw !== 'object' || Array.isArray(raw)) {
      throw badRequest('payload_invalid', 'reply must be an object');
    }
    const allowed = ['noteKey', 'messageUid', 'turn', 'afterRowId', 'quiet'];
    if (Object.keys(raw).some((key) => !allowed.includes(key))) {
      throw badRequest('payload_invalid', `reply expected fields: ${allowed.join(', ')}`);
    }
    if (raw.turn !== undefined && typeof raw.turn !== 'boolean') {
      throw badRequest('payload_invalid', 'reply.turn must be a boolean');
    }
    if (raw.quiet !== undefined && typeof raw.quiet !== 'boolean') {
      throw badRequest('payload_invalid', 'reply.quiet must be a boolean');
    }
    if (raw.noteKey !== undefined && raw.noteKey !== null && typeof raw.noteKey !== 'string') {
      throw badRequest('payload_invalid', 'reply.noteKey must be a string');
    }
    if (raw.messageUid !== undefined && raw.messageUid !== null && typeof raw.messageUid !== 'string') {
      throw badRequest('payload_invalid', 'reply.messageUid must be a string');
    }
    if (raw.afterRowId !== undefined && raw.afterRowId !== null && !Number.isInteger(raw.afterRowId)) {
      throw badRequest('payload_invalid', 'reply.afterRowId must be an integer');
    }
    if (raw.turn === true) {
      return {
        turn: true,
        afterRowId: Number.isInteger(raw.afterRowId) ? raw.afterRowId : latestRowId(),
        ...(raw.quiet === true ? { quiet: true } : {}),
      };
    }
    return {
      noteKey: raw.noteKey ?? null,
      messageUid: raw.messageUid ?? null,
      ...(raw.quiet === true ? { quiet: true } : {}),
    };
  }

  let listCache = null;

  function listSignature(all, counts, key) {
    const itemsSig = all.map((item) => `${item.id}:${item.status}:${item.updatedAt ?? ''}:${item.requiresOwnerApproval ? 1 : 0}`).join(';');
    const projectVer = typeof projectStore?.list === 'function'
      ? projectStore.list().map((p) => `${p.id}:${p.version ?? 0}`).join(',')
      : '';
    let sessionVer = '';
    if (typeof sessionStore?.all === 'function') {
      const refIds = new Set();
      for (const item of all) {
        if (item.linkedSessionId) refIds.add(item.linkedSessionId.toLowerCase());
        if (Array.isArray(item.linkedSessionIds)) {
          for (const sid of item.linkedSessionIds) if (sid) refIds.add(sid.toLowerCase());
        }
        if (Array.isArray(item.trigger?.sessionIds)) {
          for (const sid of item.trigger.sessionIds) if (sid) refIds.add(sid.toLowerCase());
        }
      }
      if (refIds.size > 0) {
        const matched = [];
        for (const s of sessionStore.all()) {
          const sid = typeof s?.id === 'string' ? s.id.toLowerCase() : '';
          const did = typeof s?.delegate?.sessionId === 'string' ? s.delegate.sessionId.toLowerCase() : '';
          if (refIds.has(sid) || (did && refIds.has(did))) {
            matched.push(`${s.id}:${s.phase ?? ''}:${s.archivedAt ?? s.daemonArchivedAt ?? s.daemonDeletedAt ?? ''}:${s.updatedAt ?? ''}`);
          }
        }
        matched.sort();
        sessionVer = matched.join(',');
      }
    }
    const intake = typeof followups.intakeState === 'function' ? followups.intakeState().intake : {};
    const reconSig = Object.entries(intake)
      .filter(([, rec]) => rec?.reconciliation)
      .map(([uid, rec]) => `${uid}:${rec.reconciliation.revision ?? 0}:${rec.reconciliation.contentHash ?? ''}`)
      .sort()
      .join(',');
    return `${key}|${itemsSig}|${JSON.stringify(counts)}|${projectVer}|${sessionVer}|${reconSig}`;
  }

  function syncReq(item, callerKind) {
    return syncTargetRequirementFromFollowup(item, { projectStore, sessionStore, callerKind, now });
  }

  async function archiveForFollowups(items, reason) {
    if (typeof archiveFollowupSessions !== 'function' || !items?.length) return 0;
    try {
      return await archiveFollowupSessions(items, reason);
    } catch {
      return 0;
    }
  }

  function list({ req, res, requestId }) {
    authorize(req, { scope: 'sessions:read' });
    const url = new URL(req.url ?? '/v1/monet/all-staff/followups', 'http://127.0.0.1');
    const statuses = parseStatusFilter(url);
    const includeHistory = url.searchParams.get('includeHistory') !== 'false';
    const compact = url.searchParams.get('compact') === '1' || url.searchParams.get('compact') === 'true';
    const sessionFilter = url.searchParams.get('session')?.trim() || null;
    const idsParam = url.searchParams.get('ids');
    let idSet = null;
    if (idsParam) {
      idSet = new Set();
      for (const part of idsParam.split(',')) {
        const clean = part.trim();
        if (!clean) continue;
        if (!FOLLOWUP_ID.test(clean)) throw badRequest('payload_invalid', `invalid follow-up id filter: ${clean}`);
        idSet.add(clean);
      }
    }
    const all = followups.all();
    const counts = currentCounts();
    const cacheKey = `${url.search}|${compact}`;
    const sig = listSignature(all, counts, cacheKey);
    const etag = `"${createHash('sha1').update(sig).digest('hex').slice(0, 16)}"`;
    if (req.headers?.['if-none-match'] === etag && res) {
      res.writeHead(304, {
        'cache-control': 'no-store',
        'x-content-type-options': 'nosniff',
        'x-request-id': requestId ?? '',
        etag,
      });
      res.end();
      return;
    }
    if (listCache && listCache.sig === sig) {
      return { status: 200, data: listCache.data, headers: { etag } };
    }
    let filtered = statuses
      ? all.filter((item) => statuses.has(item.status))
      : includeHistory
        ? all
        : all.filter((item) => ACTIVE_FOLLOWUP_STATUSES.includes(item.status));
    if (idSet) {
      filtered = filtered.filter((item) => idSet.has(item.id));
    }
    if (sessionFilter) {
      filtered = filtered.filter((item) => item.linkedSessionId === sessionFilter
        || (Array.isArray(item.linkedSessionIds) && item.linkedSessionIds.includes(sessionFilter)));
    }
    let data;
    if (compact) {
      data = { items: sortItems(filtered).map(compactFollowupProjection), counts };
    } else {
      const context = readContext();
      data = { items: sortItems(filtered.map((item) => decorateFollowup(item, context))), counts };
    }
    listCache = { sig, data };
    return { status: 200, data, headers: { etag } };
  }

  function debt({ req }) {
    authorize(req, { scope: 'sessions:read' });
    const url = new URL(req.url ?? '/v1/monet/all-staff/followups/debt', 'http://127.0.0.1');
    const dueOnly = url.searchParams.get('due') === '1' || url.searchParams.get('due') === 'true';
    return { status: 200, data: followups.debt({ dueOnly }) };
  }

  function get({ req, params }) {
    authorize(req, { scope: 'sessions:read' });
    const id = params[0];
    if (!FOLLOWUP_ID.test(id)) throw notFound('follow-up item not found');
    const item = followups.get(id);
    if (!item) throw notFound('follow-up item not found');
    return { status: 200, data: { item: decorateFollowup(item, readContext()) } };
  }

  function create({ req, rawBody }) {
    const { callerKind } = authorize(req, { scope: 'sessions:write' });
    const body = parseObjectBody(rawBody);
    const context = readContext();
    const created = followups.create(body, { defaultSource: callerKind, callerKind, projectsById: context.projectsById });
    const synced = syncReq(created, callerKind);
    listCache = null;
    const outContext = synced.synced ? readContext() : context;
    return { status: 201, data: { item: decorateFollowup(created, outContext), counts: currentCounts() } };
  }

  async function update({ req, rawBody, params }) {
    const { callerKind } = authorize(req, { scope: 'sessions:write' });
    const id = params[0];
    const body = parseObjectBody(rawBody);
    const context = readContext();
    const updated = followups.update(id, body, { callerKind, projectsById: context.projectsById });
    const synced = syncReq(updated, callerKind);
    let archived = 0;
    if (updated.status === 'cancelled' || updated.status === 'completed_pending_owner') {
      archived = await archiveForFollowups([updated], `followup_${updated.status}`);
    }
    listCache = null;
    const outContext = (synced.synced || archived > 0) ? readContext() : context;
    return { status: 200, data: { item: decorateFollowup(updated, outContext), counts: currentCounts() } };
  }

  function remove({ req, params }) {
    authorize(req, { scope: 'sessions:write' });
    const id = params[0];
    const removed = followups.remove(id);
    listCache = null;
    return { status: 200, data: { deleted: true, id: removed.id, counts: currentCounts() } };
  }

  async function trigger({ req, rawBody, params }) {
    const { callerKind } = authorize(req, { scope: 'sessions:write' });
    const id = params[0];
    const body = parseObjectBody(rawBody);
    const allowed = ['ownerConfirmed', 'reason'];
    if (Object.keys(body).some((key) => !allowed.includes(key))) {
      throw badRequest('payload_invalid', `expected fields: ${allowed.join(', ')}`);
    }
    if (body.ownerConfirmed !== undefined && typeof body.ownerConfirmed !== 'boolean') {
      throw badRequest('payload_invalid', 'ownerConfirmed must be a boolean');
    }
    if (body.reason !== undefined && body.reason !== null && typeof body.reason !== 'string') {
      throw badRequest('payload_invalid', 'reason must be a string');
    }
    const context = readContext();
    const result = followups.trigger(id, {
      callerKind,
      ownerConfirmed: body.ownerConfirmed === true,
      reason: typeof body.reason === 'string' && body.reason.trim() ? body.reason.trim() : null,
      projectsById: context.projectsById,
    });
    // When the owner approves a requirement-locked followup in 社長確認, also unlock
    // the linked project requirement so the item immediately leaves the confirmation queue.
    if (callerKind === 'owner' && body.ownerConfirmed === true
      && result.lock?.blocked && result.lock.source === 'requirement_lock'
      && result.lock.projectId && result.lock.requirementId
      && typeof projectStore?.update === 'function') {
      const iso = new Date(now()).toISOString();
      try {
        projectStore.update(result.lock.projectId, (record) => {
          const reqs = Array.isArray(record.requirements) ? record.requirements : [];
          const target = reqs.find((r) => r.id === result.lock.requirementId);
          if (target) {
            target.ownerApprovalState = 'approved';
            target.ownerApprovedAt = iso;
            target.ownerApprovedBy = 'owner';
            target.approvalReason = null;
            target.updatedAt = iso;
          }
          return record;
        });
      } catch { /* Best effort: followup itself is already triggered & unlocked. */ }
    }
    if (!result.lock?.blocked) {
      syncReq(result.item, callerKind);
    }
    listCache = null;
    const updatedContext = readContext();
    return {
      status: 200,
      data: {
        item: decorateFollowup(result.item, updatedContext),
        handoffMessage: result.handoffMessage,
        lock: result.lock,
        counts: currentCounts(),
      },
    };
  }

  async function evaluate({ req, rawBody }) {
    const { monetCaller } = authorize(req, { scope: 'sessions:write' });
    const body = parseObjectBody(rawBody);
    const allowed = ['completedSessionIds', 'verifiedSessionIds', 'treatAwaitingReviewAsCompleted', 'notify'];
    if (Object.keys(body).some((key) => !allowed.includes(key))) {
      throw badRequest('payload_invalid', `expected fields: ${allowed.join(', ')}`);
    }
    if (body.completedSessionIds !== undefined && !Array.isArray(body.completedSessionIds)) {
      throw badRequest('payload_invalid', 'completedSessionIds must be an array');
    }
    if (body.verifiedSessionIds !== undefined && !Array.isArray(body.verifiedSessionIds)) {
      throw badRequest('payload_invalid', 'verifiedSessionIds must be an array');
    }
    const context = readContext();
    const result = followups.evaluate({
      nowMs: now(),
      projectsById: context.projectsById,
      sessionsById: context.sessionsById,
      sessionIndex: context.sessionIndex,
      completedSessionIds: body.completedSessionIds ?? [],
      // Idle sessions whose return was verified count as done (Monet inbox verdicts, laa-verify).
      verifiedSessionIds: [...(body.verifiedSessionIds ?? []), ...verifiedSessionIds()],
      treatAwaitingReviewAsCompleted: body.treatAwaitingReviewAsCompleted === true,
    });

    const notifications = [];
    if (body.notify === true && monetCaller && typeof proactive === 'function') {
      for (const transition of result.transitions) {
        try {
          const notice = await proactive({
            caller: monetCaller,
            topic: 'all_staff_followup_ready',
            subjectKey: `followup:${transition.id}`,
            title: transition.requiresOwnerConfirmation
              ? `【要確認】${transition.followup.title}`
              : `【待機キュー準備完了】${transition.followup.title}`,
            body: transition.requiresOwnerConfirmation
              ? `${transition.reason}。社長承認ロック中のため自動開始していません。All Staffで確認してください。`
              : `${transition.reason}。All Staffの待機キューから着手できます。`,
            deepLink: 'laa://chat/all-staff',
          });
          notifications.push({ id: transition.id, notice });
        } catch {
          notifications.push({ id: transition.id, notice: { sent: false, reason: 'notify_failed' } });
        }
      }
    }

    return {
      status: 200,
      data: {
        evaluatedAt: result.evaluatedAt,
        transitions: result.transitions.map((entry) => ({
          ...entry,
          followup: decorateFollowup(entry.followup, context),
        })),
        ready: result.ready.map((entry) => ({
          ...entry,
          followup: decorateFollowup(entry.followup, context),
        })),
        waiting: result.waiting.map((entry) => ({
          ...entry,
          followup: decorateFollowup(entry.followup, context),
        })),
        ...(notifications.length ? { notifications } : {}),
      },
    };
  }

  async function reply({ req, rawBody, params }) {
    const { callerKind } = authorize(req, { scope: 'sessions:write' });
    const id = params[0];
    const body = parseObjectBody(rawBody);
    const spec = parseReplySpec(body);
    const context = readContext();
    const updated = followups.recordReply(id, { ...spec, callerKind });
    listCache = null;
    return { status: 200, data: { item: decorateFollowup(updated, context), counts: currentCounts() } };
  }

  async function reportDone({ req, rawBody, params }) {
    const { callerKind } = authorize(req, { scope: 'sessions:write' });
    const id = params[0];
    const body = parseObjectBody(rawBody);
    const allowed = ['completionSummary', 'verifiedArtifacts', 'linkedSessionId', 'linkedRequestId', 'itemChecks', 'reply', 'quiet', 'completionDelivery', 'attentionLevel', 'surfaceProof', 'antiRecurrenceRule', 'regressionTest', 'independentVerifiedBy'];
    if (Object.keys(body).some((key) => !allowed.includes(key))) {
      throw badRequest('payload_invalid', `expected fields: ${allowed.join(', ')}`);
    }
    const replySpec = parseReplySpec(body.reply);
    const context = readContext();
    const updated = followups.reportDone(id, {
      completionSummary: body.completionSummary,
      verifiedArtifacts: body.verifiedArtifacts,
      linkedSessionId: body.linkedSessionId,
      linkedRequestId: body.linkedRequestId,
      itemChecks: body.itemChecks,
      reply: replySpec,
      ...(body.quiet !== undefined ? { quiet: body.quiet } : {}),
      ...(body.completionDelivery !== undefined ? { completionDelivery: body.completionDelivery } : {}),
      ...(body.attentionLevel !== undefined ? { attentionLevel: body.attentionLevel } : {}),
      ...(body.surfaceProof !== undefined ? { surfaceProof: body.surfaceProof } : {}),
      ...(body.antiRecurrenceRule !== undefined ? { antiRecurrenceRule: body.antiRecurrenceRule } : {}),
      ...(body.regressionTest !== undefined ? { regressionTest: body.regressionTest } : {}),
      ...(body.independentVerifiedBy !== undefined ? { independentVerifiedBy: body.independentVerifiedBy } : {}),
      callerKind,
      projectsById: context.projectsById,
    });
    const synced = syncReq(updated, callerKind);
    const archived = updated.status === 'completed_pending_owner'
      ? await archiveForFollowups([updated], 'followup_reported_done')
      : 0;
    listCache = null;
    const outContext = (synced.synced || archived > 0) ? readContext() : context;
    return { status: 200, data: { item: decorateFollowup(updated, outContext), counts: currentCounts() } };
  }

  async function confirm({ req, rawBody, params }) {
    const { callerKind, device } = authorize(req, { scope: 'sessions:write' });
    const id = params[0];
    if (rawBody && String(rawBody).trim()) parseObjectBody(rawBody);
    const context = readContext();
    const updated = followups.confirm(id, {
      callerKind,
      confirmedBy: device?.name ?? 'owner',
    });
    const synced = syncReq(updated, callerKind);
    const archived = await archiveForFollowups([updated], 'followup_confirmed');
    listCache = null;
    const outContext = (synced.synced || archived > 0) ? readContext() : context;
    return { status: 200, data: { item: decorateFollowup(updated, outContext), counts: currentCounts() } };
  }

  async function confirmBulk({ req, rawBody }) {
    const { callerKind, device } = authorize(req, { scope: 'sessions:write' });
    const body = rawBody && String(rawBody).trim() ? parseObjectBody(rawBody) : {};
    const allowed = ['ids', 'status'];
    if (Object.keys(body).some((key) => !allowed.includes(key))) {
      throw badRequest('payload_invalid', `expected fields: ${allowed.join(', ')}`);
    }
    const context = readContext();
    const result = followups.confirmBulk({
      ids: body.ids ?? null,
      status: body.status ?? null,
      callerKind,
      confirmedBy: device?.name ?? 'owner',
    });
    let anySynced = false;
    for (const item of result.items) {
      if (syncReq(item, callerKind).synced) anySynced = true;
    }
    const archived = await archiveForFollowups(result.items, 'followup_confirmed');
    listCache = null;
    const outContext = (anySynced || archived > 0) ? readContext() : context;
    return {
      status: 200,
      data: {
        confirmedIds: result.confirmedIds,
        items: result.items.map((item) => decorateFollowup(item, outContext)),
        counts: currentCounts(),
      },
    };
  }

  async function reopen({ req, rawBody, params }) {
    const { callerKind } = authorize(req, { scope: 'sessions:write' });
    const id = params[0];
    const body = rawBody && String(rawBody).trim() ? parseObjectBody(rawBody) : {};
    const allowed = ['note', 'status'];
    if (Object.keys(body).some((key) => !allowed.includes(key))) {
      throw badRequest('payload_invalid', `expected fields: ${allowed.join(', ')}`);
    }
    const context = readContext();
    const result = followups.reopen(id, {
      note: body.note ?? null,
      status: body.status ?? 'in_progress',
      callerKind,
    });
    const synced = syncReq(result.item, callerKind);
    listCache = null;
    const outContext = synced.synced ? readContext() : context;
    return {
      status: 200,
      data: {
        item: decorateFollowup(result.item, outContext),
        handoffMessage: result.handoffMessage,
        counts: currentCounts(),
      },
    };
  }

  function parseExpectedRevision(req, body) {
    if (body && body.expectedRevision !== undefined && body.expectedRevision !== null) {
      if (!Number.isInteger(body.expectedRevision) || body.expectedRevision < 0) {
        throw badRequest('payload_invalid', 'expectedRevision must be a non-negative integer');
      }
      return body.expectedRevision;
    }
    const ifMatch = req?.headers?.['if-match'];
    if (typeof ifMatch === 'string' && ifMatch.trim()) {
      const stripped = ifMatch.trim().replace(/^W\//i, '').replace(/^"(.*)"$/, '$1').trim();
      if (!/^\d+$/.test(stripped)) {
        throw badRequest('payload_invalid', 'if-match header must be a non-negative revision integer');
      }
      return Number.parseInt(stripped, 10);
    }
    return undefined;
  }

  function getIntake({ req, params }) {
    authorize(req, { scope: 'sessions:read' });
    const uid = params[0];
    if (!MESSAGE_UID.test(uid ?? '')) throw notFound('intake record not found');
    const { intake } = followups.intakeState();
    const record = intake[uid];
    if (!record) throw notFound('intake record not found');
    const context = readContext();
    const text = typeof record.text === 'string' ? record.text : '';
    const sha256 = ownerMessageSha256(text);
    const spans = extractOwnerSpans(text);
    const reconciliation = record.reconciliation ?? null;
    const coverage = reconciliation ? evaluateReconciliationCoverage(reconciliation, context.projectsById) : null;
    const etag = `"${reconciliation?.revision ?? 0}"`;
    return {
      status: 200,
      headers: { etag },
      data: {
        uid,
        sha256,
        spanCount: spans.length,
        spans,
        record,
        reconciliation,
        coverage,
      },
    };
  }

  function reconcileIntake({ req, rawBody, params }) {
    const { callerKind } = authorize(req, { scope: 'sessions:write' });
    const uid = params[0];
    if (!MESSAGE_UID.test(uid ?? '')) throw notFound('intake record not found');
    const body = parseObjectBody(rawBody);
    const expectedRevision = parseExpectedRevision(req, body);
    const context = readContext();
    const result = followups.reconcileIntake(uid, body, {
      callerKind,
      expectedRevision,
      projectsById: context.projectsById,
    });
    if (result.changed) listCache = null;
    const etag = `"${result.revision}"`;
    return {
      status: 200,
      headers: { etag },
      data: {
        ...result,
        counts: currentCounts(),
      },
    };
  }

  return [
    { method: 'GET', path: '/v1/monet/all-staff/followups', auth: false, handler: list },
    { method: 'GET', path: '/v1/monet/all-staff/followups/debt', auth: false, handler: debt },
    { method: 'POST', path: '/v1/monet/all-staff/followups', auth: false, bodyLimit: 16_384, handler: create },
    { method: 'POST', path: '/v1/monet/all-staff/followups/evaluate', auth: false, bodyLimit: 16_384, handler: evaluate },
    { method: 'POST', path: '/v1/monet/all-staff/followups/confirm-bulk', auth: false, bodyLimit: 8192, handler: confirmBulk },
    { method: 'GET', pattern: /^\/v1\/monet\/all-staff\/intake\/([0-9a-f]{32})$/, auth: false, handler: getIntake },
    { method: 'POST', pattern: /^\/v1\/monet\/all-staff\/intake\/([0-9a-f]{32})\/reconcile$/, auth: false, bodyLimit: 65_536, handler: reconcileIntake },
    { method: 'GET', pattern: /^\/v1\/monet\/all-staff\/followups\/(fup_[0-9a-f]{12})$/, auth: false, handler: get },
    { method: 'PATCH', pattern: /^\/v1\/monet\/all-staff\/followups\/(fup_[0-9a-f]{12})$/, auth: false, bodyLimit: 16_384, handler: update },
    { method: 'DELETE', pattern: /^\/v1\/monet\/all-staff\/followups\/(fup_[0-9a-f]{12})$/, auth: false, handler: remove },
    { method: 'POST', pattern: /^\/v1\/monet\/all-staff\/followups\/(fup_[0-9a-f]{12})\/trigger$/, auth: false, bodyLimit: 4096, handler: trigger },
    { method: 'POST', pattern: /^\/v1\/monet\/all-staff\/followups\/(fup_[0-9a-f]{12})\/reply$/, auth: false, bodyLimit: 4096, handler: reply },
    { method: 'POST', pattern: /^\/v1\/monet\/all-staff\/followups\/(fup_[0-9a-f]{12})\/report-done$/, auth: false, bodyLimit: 8192, handler: reportDone },
    { method: 'POST', pattern: /^\/v1\/monet\/all-staff\/followups\/(fup_[0-9a-f]{12})\/confirm$/, auth: false, bodyLimit: 4096, handler: confirm },
    { method: 'POST', pattern: /^\/v1\/monet\/all-staff\/followups\/(fup_[0-9a-f]{12})\/reopen$/, auth: false, bodyLimit: 8192, handler: reopen },
  ];
}
