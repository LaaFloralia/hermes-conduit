// Pure, derived session lifecycle disposition (zero stored fields, zero sync mutation).
// Single source of truth for whether a root Work session may be archived, needs review,
// needs bounded recovery, is parked, or is active.
import { parseSlip } from '../flow/parse.mjs';
import { projectRequirements } from '../routes/project-requirements.mjs';
import { collectPinnedSets, isDaemonWorkspaceId, isManualSession, isPinnedLabel } from './pin-guard.mjs';

export const CONTINUOUS_DIRECTIVE_RE = /\b(?:(?<!\b(?:periodic|scheduled|automated|active)\s+or\s+)continuous(?:ly)?\s+(?:session|loop|run|mode|execution|monitoring|hunt|search|research|accumulation|operation|work|task)(?!\s+(?:constraints?|limits?|quotas?|behaviou?rs?|tests?|checks?|metrics?|specs?|policies|requirements?|without|alerts?|pipelines?|systems?|routines?|jobs?|cron|setup|rules?|coverage|design)\b)|mode\s*[:=]\s*continuous|continuous\s*[:=]\s*true|run\s+continuously|keep\s+running|keep[- _]open|until[- ]?(?:complete|completed|done|finished|resolved)|until\s+all\s+\S+(?:\s+\S+){0,3}\s+(?:complete|completed|done|finished)|(?<!\b(?:operating|operates|operate)\s+)(?:24\s*\/\s*7|24x7)(?!\s+(?:daemon|service|health|uptime|watchdog|launchd|bot|crypto|markets?|trading|fx|assets?|feeds?|streams?|data|sessions?|without|availability|reliability|autonomy|support|coverage|readiness)\b)|(?:do\s+not|never)\s+(?:auto[- ]?)?archive(?:\s+(?:this(?:\s+session)?|me)\b|(?=\s*[.!?\n]|$))|no[- _]auto[- _]archive|don'?t\s+stop\s+until|never\s+stop(?:\s+(?:this\s+session|until)\b|(?=\s*[.!?\n]|$)))\b|(?:24時間(?:RSI|稼働|運用|監視|探索|継続|本完遂|365日)|24時間(?!(?:の流れ|以内|前後|前|後|ごと|単位|あたり|統計|集計|比較|グラフ|表示|表記|制|記録|履歴|分|超|以上|未満|Metrics|MetricKit))|継続セッション|継続実行|継続運用|継続監視|継続探索|継続検証(?!(?:の|仕様|設計|テスト|試験|要件|確認|ルール|ガード))|完成まで(?:GPU|継続|探索|検証|回し)|永続(?:ループ|セッション|稼働|実行)(?!(?:の|仕様|設計|テスト|試験|要件|確認|ルール|ガード))|(?:常時稼働|常駐稼働)(?!(?:の|と|を|が|に|へ|か|や|で(?:の|は|も)|状態|確認|検証|比較|混同|テスト|試験|監視仕様|ログ|前提|強化|連携|体制|基盤|構成|維持))|完了まで継続|完遂まで|終わるまで継続|(?:自動アーカイブ禁止|自動保管禁止|アーカイブ禁止)(?!(?:保護|機能|仕様|ルール|ガード|設計|対応|実装))|止めずに続け)/iu;
const NEGATED_RESIDUAL_NOTE_RE = /残件(?:は|も)?(?:なし|ゼロ|0件?|ありません)|問題(?:は|も)?(?:なし|ありません)|エラー(?:は|も)?(?:なし|ゼロ|0件?)|未確認(?:は|も)?(?:なし|0件?)|ブロッカー(?:は)?なし|\bno\s+(?:residuals?|blockers?|caveats?|issues?|errors?)\b/giu;
const RESIDUAL_NOTE_RE = /残件|一部完了|保留|未反映|未解決|未完|未達|継続中|要再確認|ブロッカー|【残件】|\b(?:partial|blocked|residual|caveat|milestone)\b/iu;

const ACTIVE_PHASES = new Set(['running', 'starting', 'working', 'created', 'queued', 'waiting_capacity', 'pending']);
export const DEFAULT_STALE_RUNNING_MS = 120 * 60_000;
const STALE_NON_RUNNING_PHASES = new Set(['paused', 'stopped', 'stop_unconfirmed', 'waiting_capacity', 'error', 'idle', 'closed']);

export function isSessionBusy(row) {
  return ACTIVE_PHASES.has(row.phase) || ACTIVE_PHASES.has(row.daemonStatus)
    || Boolean(row.waiting) || Number(row.queued) > 0 || Number(row.pending?.count) > 0;
}

export function lastSessionProgressMs(session, ctx = {}) {
  if (!session || typeof session !== 'object') return NaN;
  const candidates = [session.sourceUpdatedAt, session.updatedAt, session.lastActivityAt, ctx?.lastActivityAt];
  let best = NaN;
  for (const raw of candidates) {
    const ms = typeof raw === 'number' ? raw : Date.parse(raw ?? '');
    if (Number.isFinite(ms) && (!Number.isFinite(best) || ms > best)) best = ms;
  }
  return best;
}

export function isStaleRunningSession(session, { now = null, staleRunningMs = DEFAULT_STALE_RUNNING_MS, ctx = {} } = {}) {
  if (!session || typeof session !== 'object' || !Number.isFinite(now) || !(staleRunningMs > 0)) return false;
  if (session.archivedAt || session.daemonArchivedAt || session.daemonDeletedAt || session.parentId || session.routine) return false;
  const isRunning = (session.phase === 'running' || session.daemonStatus === 'running')
    && !STALE_NON_RUNNING_PHASES.has(session.phase)
    && session.daemonStatus !== 'waiting_capacity';
  if (!isRunning) return false;
  if (session.waiting || Number(session.queued) > 0 || Number(session.pending?.count) > 0) return false;
  if (session.stopRequestedAt || session.pausedAt || session.paused) return false;
  if (session.favorite === true || isPinnedLabel(session.labels) || session.labels?.['laa.owner']
    || ctx.isWorkspacePinned || ctx.hasPinnedDescendant) return false;
  if (isContinuousSessionRow(session, ctx.extraContinuousTexts ?? [])) return false;
  if (Number(ctx.activeChildren ?? 0) > 0) return false;
  const hasBlockingDecision = ctx.hasOpenBlockingDecision !== undefined
    ? Boolean(ctx.hasOpenBlockingDecision)
    : Boolean(ctx.hasOpenDecision);
  if (hasBlockingDecision) return false;
  const progressMs = lastSessionProgressMs(session, ctx);
  return Number.isFinite(progressMs) && (now - progressMs) >= staleRunningMs;
}
const OPEN_FOLLOWUP_STATUSES = new Set(['waiting', 'ready', 'in_progress', 'triggered']);
const CLOSED_FLOW_STATES = new Set(['reported', 'completed', 'withdrawn', 'cancelled']);
const DONE_PACKAGE_STATES = new Set(['verified', 'waived', 'done']);

export function isContinuousSessionRow(row, extras = []) {
  if (!row) return false;
  const labels = row.labels && typeof row.labels === 'object' ? row.labels : null;
  if (
    row.continuous === true
    || row.keepOpen === true
    || labels?.['laa.continuous']
    || labels?.continuous
    || labels?.['laa.until_complete']
    || labels?.['laa.keep_open']
    || labels?.['laa.no_auto_archive']
  ) return true;
  const initText = typeof row.initialInstruction === 'string' ? row.initialInstruction : row.initialInstruction?.text;
  const fields = [row.name, row.workspaceTitle, row.requestId, initText, ...extras];
  // Do not mistake listed employee duty hours, file paths/slugs (e.g. dots-24x7-harvest), or background service uptime prose for a keep-open session directive.
  const dutyHours = /^(C[A-Z]{1,3}(?:\([^\n)]*\))?[:：][^\n]*?[（(][^\n）)]*)24時間(?=[^\n）)]*[）)]\s*$)/gmu;
  const pathOrUrl = /(?:https?:\/\/|file:\/\/|~\/|\/(?:Users|tmp|var|Volumes|opt|etc)\/)[^\s"'`<>)\]]+/giu;
  const hyphenSlug24x7 = /[A-Za-z0-9_]+-24x7(?:-[A-Za-z0-9_]+)*/giu;
  const serviceUptime = /(?:Dots|D0TS|Web\s*Gemini|Bridge|Hermes|サービス|システム|会社|裏側)[はがもでを、\s]{1,12}24時間(?:365日)?/giu;
  return fields.some((value) => {
    if (typeof value !== 'string') return false;
    const cleaned = value
      .replace(dutyHours, '$1')
      .replace(pathOrUrl, ' ')
      .replace(hyphenSlug24x7, ' ')
      .replace(serviceUptime, ' ');
    return CONTINUOUS_DIRECTIVE_RE.test(cleaned);
  });
}

export function noteSignalsResidual(note) {
  if (typeof note !== 'string' || !note.trim()) return false;
  return RESIDUAL_NOTE_RE.test(note.replace(NEGATED_RESIDUAL_NOTE_RE, ' '));
}

/**
 * Derive lifecycle disposition for one Bridge session row without mutating any state.
 * @returns {{ state: string, action: 'keep'|'archive'|'review_required'|'recover'|'escalate', reason: string, blockers: string[] }}
 */
export function sessionDisposition(session, ctx = {}) {
  if (!session || typeof session !== 'object') {
    return { state: 'unknown', action: 'keep', reason: 'missing_session', blockers: ['missing_session'] };
  }
  if (session.archivedAt || session.daemonArchivedAt || session.daemonDeletedAt) {
    return { state: 'archived', action: 'keep', reason: 'already_archived', blockers: [] };
  }
  if (session.parentId) {
    return { state: 'child', action: 'keep', reason: 'child_session', blockers: ['child_session'] };
  }

  const blockers = [];
  if (isSessionBusy(session)) blockers.push('running');
  if (session.stopRequestedAt || session.pausedAt || session.paused || ['paused', 'stopped', 'stop_unconfirmed'].includes(session.phase)) blockers.push('held');
  if (Number(ctx.activeChildren ?? 0) > 0) blockers.push('active_children');
  if (session.favorite === true) blockers.push('favorite');
  if (isPinnedLabel(session.labels) || session.labels?.['laa.owner'] || ctx.isWorkspacePinned || ctx.hasPinnedDescendant) {
    blockers.push('pinned');
  }
  const ownerDevice = isManualSession(session);
  if (isContinuousSessionRow(session, ctx.extraContinuousTexts ?? [])) blockers.push('continuous');
  const hasBlockingDecision = ctx.hasOpenBlockingDecision !== undefined
    ? Boolean(ctx.hasOpenBlockingDecision)
    : Boolean(ctx.hasOpenDecision);
  if (hasBlockingDecision) blockers.push('open_decision');
  if (ctx.hasUnackedInbox) blockers.push('unacked_inbox');
  if (ctx.hasBusyFlowPackage) blockers.push('busy_package');

  const staleRunning = Number.isFinite(ctx.now) && isStaleRunningSession(session, {
    now: ctx.now,
    staleRunningMs: ctx.staleRunningMs ?? DEFAULT_STALE_RUNNING_MS,
    ctx,
  });

  if (blockers.length > 0) {
    if (staleRunning) {
      const protective = blockers.filter((b) => !['running', 'busy_package', 'unacked_inbox'].includes(b));
      if (protective.length === 0) {
        if (blockers.includes('unacked_inbox')) {
          return { state: 'verifying', action: 'keep', reason: 'unacked_inbox', blockers: ['unacked_inbox'] };
        }
        return { state: 'stalled', action: 'recover', reason: 'stale_running', blockers: ['stale_running'] };
      }
    }
    const state = blockers.includes('running') ? 'running'
      : blockers.includes('open_decision') ? 'awaiting_decision'
        : blockers.includes('unacked_inbox') ? 'verifying'
          : 'parked';
    return { state, action: 'keep', reason: blockers[0], blockers };
  }

  const slipText = typeof ctx.slipText === 'string' ? ctx.slipText : (typeof session.lastReply === 'string' ? session.lastReply : '');
  const parsed = slipText ? parseSlip(slipText) : { present: false, result: null, hasResidual: false, needsOwner: false };
  const silentReturn = session.phase === 'awaiting_review' && !slipText.trim();
  const review = (reason) => ({ state: 'returned', action: 'review_required', reason, blockers: [reason] });
  // Device origin is not a pin: keep ordinary unreturned conversations open,
  // review returned manual tasks (including silent awaiting_review stops), and archive unpinned ones once verified clean.
  if (ownerDevice) {
    const ownerReturned = Boolean(
      parsed.result || session.phase === 'awaiting_review' || /^【(?:完了|残件)】/mu.test(slipText),
    );
    if (session.phase === 'error' || session.daemonStatus === 'error') {
      return parsed.needsOwner
        ? { state: 'awaiting_decision', action: 'keep', reason: 'needs_owner', blockers: ['needs_owner'] }
        : review('owner_session_error');
    }
    if (!ownerReturned) {
      return { state: 'parked', action: 'keep', reason: 'owner_device', blockers: ['owner_device'] };
    }
    if (silentReturn && !(ctx.hasReviewerVerdict && ctx.hasVerifiedVerdict)) {
      return review('silent_return_needs_review');
    }
    if (parsed.result === 'partial' || parsed.result === 'blocked') {
      return review(`incomplete_slip:${parsed.result}`);
    }
    if (parsed.hasResidual || noteSignalsResidual(ctx.verdictNote) || /^【残件】/mu.test(slipText)) {
      return review('residual');
    }
    if (parsed.needsOwner) {
      return { state: 'awaiting_decision', action: 'keep', reason: 'needs_owner', blockers: ['needs_owner'] };
    }
    if (ctx.hasReviewerVerdict && ctx.hasVerifiedVerdict
      && !silentReturn
      && (parsed.result === 'done' || /^【完了】/mu.test(slipText) || (session.phase === 'awaiting_review' && !parsed.present))) {
      if (ctx.hasOpenRequirement && !ctx.ignoreOpenRequirementWhenVerified) {
        return { state: 'parked', action: 'keep', reason: 'open_requirements', blockers: ['open_requirements'] };
      }
      if (ctx.hasOpenFollowup && !ctx.ignoreOpenFollowupWhenVerified) {
        return { state: 'parked', action: 'keep', reason: 'open_followups', blockers: ['open_followups'] };
      }
      if (ctx.hasOpenDelegableDecision) {
        return { state: 'parked', action: 'keep', reason: 'open_delegable_decision', blockers: ['open_delegable_decision'] };
      }
      return { state: 'verified', action: 'archive', reason: 'verified_closure', blockers: [] };
    }
    return review(silentReturn ? 'silent_return_needs_review' : 'owner_session_returned');
  }
  if (parsed.result === 'partial' || parsed.result === 'blocked') return review(`incomplete_slip:${parsed.result}`);
  if (parsed.hasResidual || noteSignalsResidual(ctx.verdictNote)) return review('residual');
  if (parsed.needsOwner) {
    return { state: 'awaiting_decision', action: 'keep', reason: 'needs_owner', blockers: ['needs_owner'] };
  }

  if (session.phase === 'error' || session.daemonStatus === 'error') {
    const attempts = Number(ctx.recoveryAttempts ?? 0);
    if (parsed.result || ctx.hasVerifiedVerdict || ctx.requirementRehomedOrClosed || attempts >= 2) return review('error_returned');
    return { state: 'error', action: 'recover', reason: 'error_needs_recovery', blockers: ['error'] };
  }

  const notedAwaitingReview = session.phase === 'awaiting_review' && ['noted', 'not_mine'].includes(ctx.latestVerdict);
  const awaitingReviewerVerdict = session.phase === 'awaiting_review' && ctx.hasVerifiedVerdict && !ctx.hasReviewerVerdict;

  if (silentReturn) {
    if (notedAwaitingReview) return review('noted_awaiting_review');
    if (awaitingReviewerVerdict) return review('awaiting_reviewer_verdict');
    return review('silent_return_needs_review');
  }

  if (notedAwaitingReview && !ctx.hasVerifiedVerdict) {
    return review('noted_awaiting_review');
  }

  const hasVerifiedClosure = Boolean(
    ctx.hasVerifiedVerdict
    || CLOSED_FLOW_STATES.has(String(ctx.flowState ?? '').toLowerCase())
    || DONE_PACKAGE_STATES.has(String(ctx.packageState ?? '').toLowerCase()),
  );

  if (hasVerifiedClosure) {
    if (!ctx.hasReviewerVerdict || parsed.result !== 'done') return review('review_required');
    if (ctx.hasOpenRequirement && !ctx.ignoreOpenRequirementWhenVerified) {
      return { state: 'parked', action: 'keep', reason: 'open_requirements', blockers: ['open_requirements'] };
    }
    if (ctx.hasOpenFollowup && !ctx.ignoreOpenFollowupWhenVerified) {
      return { state: 'parked', action: 'keep', reason: 'open_followups', blockers: ['open_followups'] };
    }
    if (ctx.hasOpenDelegableDecision) {
      return { state: 'parked', action: 'keep', reason: 'open_delegable_decision', blockers: ['open_delegable_decision'] };
    }
    return { state: 'verified', action: 'archive', reason: 'verified_closure', blockers: [] };
  }

  if (session.phase === 'awaiting_review' && !parsed.present) {
    return review('unclassified_unread_finish');
  }

  if (ctx.hasOpenRequirement) blockers.push('open_requirements');
  if (ctx.hasOpenFollowup) blockers.push('open_followups');
  if (blockers.length > 0) {
    return { state: 'parked', action: 'keep', reason: blockers[0], blockers };
  }

  // Self-reported RESULT: done without Monet/code verdict NEVER auto-archives: route to review first.
  if (parsed.present && parsed.result === 'done') {
    return { state: 'returned', action: 'review_required', reason: 'unreviewed_done_slip', blockers: ['unreviewed_done_slip'] };
  }

  return { state: 'idle', action: 'escalate', reason: 'idle_without_closure', blockers: ['no_verified_closure'] };
}

export function buildLifecycleContextMap({ sessionStore, projectStore, followupStore, decisions, flows, inbox }) {
  const openRequirementSids = new Set();
  const closedRequirementSids = new Set();
  // The live project store exposes list(); some in-memory views expose all().
  // A partially committed link must guard both the Project and its follow-up.
  const sessionsByReq = new Map();
  const followups = followupStore?.allView?.() ?? followupStore?.all?.() ?? [];
  const linked = (item) => [item.linkedSessionId, item.work?.sessionId, ...(Array.isArray(item.linkedSessionIds) ? item.linkedSessionIds : [])];
  const index = (rid, ids) => {
    if (!rid) return;
    if (!sessionsByReq.has(rid)) sessionsByReq.set(rid, new Set());
    for (const id of ids) if (typeof id === 'string' && id.trim()) sessionsByReq.get(rid).add(id.trim());
  };
  for (const item of followups) {
    if (item && item.status !== 'cancelled') index(item.target?.requirementId, linked(item));
  }
  for (const proj of projectStore?.listView?.() ?? projectStore?.list?.() ?? projectStore?.all?.() ?? []) {
    if (proj.archivedAt) continue;
    for (const req of projectRequirements(proj)) {
      const hasOpenAcc = Array.isArray(req.acceptance) && req.acceptance.some((item) => !['passed', 'waived'].includes(item?.status));
      const isClosed = Boolean(req.withdrawnAt) || (['completed', 'cancelled', 'withdrawn'].includes(req.status) && !hasOpenAcc);
      index(req.id, req.sessionIds ?? []);
      for (const sid of sessionsByReq.get(req.id) ?? req.sessionIds ?? []) {
        if (typeof sid !== 'string' || !sid) continue;
        const k = sid.toLowerCase();
        if (isClosed) closedRequirementSids.add(k);
        else openRequirementSids.add(k);
      }
    }
  }
  const rehomedOrClosedSids = new Set([...closedRequirementSids].filter((k) => !openRequirementSids.has(k)));
  const openFollowupSids = new Set();
  for (const item of followups) {
    if (!item || !OPEN_FOLLOWUP_STATUSES.has(item.status)) continue;
    for (const sid of sessionsByReq.get(item.target?.requirementId) ?? linked(item)) {
      if (typeof sid === 'string' && sid.trim()) openFollowupSids.add(sid.trim().toLowerCase());
    }
  }
  const busyFlowSids = new Set();
  const flowStateBySid = new Map();
  const pkgStateBySid = new Map();
  for (const flow of flows?.listView?.() ?? flows?.list?.() ?? []) {
    if (flow.advisor?.sessionId) {
      const key = flow.advisor.sessionId.toLowerCase();
      flowStateBySid.set(key, flow.state);
      if (flow.advisor.state === 'running') busyFlowSids.add(key);
    }
    for (const pkg of flow.packages ?? []) {
      if (!pkg?.sessionId) continue;
      const key = pkg.sessionId.toLowerCase();
      flowStateBySid.set(key, flow.state);
      pkgStateBySid.set(key, pkg.state);
      if (['running', 'returned', 'blocked'].includes(pkg.state)) busyFlowSids.add(key);
    }
  }
  const unackedInboxSids = new Set();
  const latestAckedBySid = new Map();
  for (const ev of inbox?.list?.({ limit: 500 }) ?? []) {
    const sid = typeof ev?.sessionId === 'string' ? ev.sessionId.toLowerCase() : '';
    if (!sid) continue;
    if (ev.state === 'new' || ev.state === 'claimed') unackedInboxSids.add(sid);
    if (ev.state === 'acked' && (!ev.kind || ['session.returned', 'session.error'].includes(ev.kind))) {
      // An old claim can finish after a newer return. Receipt time must not
      // transfer that older verification onto a different Work revision.
      const ts = Date.parse(ev.at ?? ev.ackedAt ?? '') || 0;
      const prev = latestAckedBySid.get(sid);
      if (!prev || ts >= prev.ts) {
        latestAckedBySid.set(sid, { ts, key: ev.key, reviewer: ev.verdict?.by === 'reviewer', verdict: ev.verdict?.verdict ?? null, note: typeof ev.verdict?.note === 'string' ? ev.verdict.note : null });
      }
    }
  }
  const allSessions = sessionStore?.all?.() ?? [];
  const { pinnedWorkspaceIds } = collectPinnedSets(allSessions);
  const byId = new Map(allSessions.filter(Boolean).map((row) => [row.id, row]));
  const pinnedDescendantParents = new Set();
  const activeChildrenByParent = new Map();
  for (const row of allSessions) {
    if (!row?.parentId || row.archivedAt || row.daemonArchivedAt || row.daemonDeletedAt) continue;
    if (isSessionBusy(row)) {
      const seen = new Set();
      for (let p = row.parentId; p && !seen.has(p); p = byId.get(p)?.parentId) {
        seen.add(p);
        activeChildrenByParent.set(p, (activeChildrenByParent.get(p) ?? 0) + 1);
      }
    }
    if (row.favorite === true || isPinnedLabel(row.labels) || row.labels?.['laa.owner']) {
      let cur = row.parentId;
      const seen = new Set();
      while (cur && !seen.has(cur)) {
        seen.add(cur);
        pinnedDescendantParents.add(cur);
        cur = byId.get(cur)?.parentId ?? null;
      }
    }
  }
  return {
    forSession(row) {
      const keys = [row.id, row.delegate?.sessionId].filter(Boolean).map((v) => String(v).toLowerCase());
      const hasAny = (set) => keys.some((k) => set.has(k));
      const firstMap = (map) => { for (const k of keys) if (map.has(k)) return map.get(k); return null; };
      const latest = keys.map((k) => latestAckedBySid.get(k)).filter(Boolean).sort((a, b) => b.ts - a.ts)[0];
      const hasOpenAnyDecision = Boolean(decisions?.hasOpen?.(row));
      const hasOpenBlockingDecision = typeof decisions?.hasOpenBlocking === 'function'
        ? Boolean(decisions.hasOpenBlocking(row))
        : hasOpenAnyDecision;
      return {
        activeChildren: activeChildrenByParent.get(row.id) ?? 0,
        isWorkspacePinned: Boolean(isDaemonWorkspaceId(row.workspaceId) && pinnedWorkspaceIds.has(row.workspaceId)),
        hasPinnedDescendant: pinnedDescendantParents.has(row.id),
        hasOpenDecision: hasOpenAnyDecision,
        hasOpenBlockingDecision,
        hasOpenDelegableDecision: hasOpenAnyDecision && !hasOpenBlockingDecision,
        hasUnackedInbox: hasAny(unackedInboxSids),
        hasBusyFlowPackage: hasAny(busyFlowSids),
        hasOpenRequirement: hasAny(openRequirementSids),
        requirementRehomedOrClosed: hasAny(rehomedOrClosedSids),
        hasOpenFollowup: hasAny(openFollowupSids),
        hasVerifiedVerdict: latest?.verdict === 'verified',
        latestVerdict: latest?.verdict ?? null,
        hasReviewerVerdict: latest?.reviewer === true && latest.verdict === 'verified'
          && latest.ts >= (Date.parse(row.sourceUpdatedAt ?? row.attentionTimestamp ?? row.updatedAt) || 0)
          && (!row.attentionTimestamp || latest.key === `${row.id}:session.returned:${row.attentionTimestamp}`),
        flowState: firstMap(flowStateBySid),
        packageState: firstMap(pkgStateBySid),
        verdictNote: latest?.verdict === 'verified' ? latest.note : null,
      };
    },
  };
}

export function reconcileSessions({ sessionStore, projectStore, followupStore, decisions, flows, inbox, now = () => Date.now(), staleRunningMs = DEFAULT_STALE_RUNNING_MS }) {
  const ctxMap = buildLifecycleContextMap({ sessionStore, projectStore, followupStore, decisions, flows, inbox });
  const nowMs = now();
  const rows = [];
  for (const row of sessionStore?.all?.() ?? []) {
    if (!row || row.archivedAt || row.daemonArchivedAt || row.daemonDeletedAt || row.parentId) continue;
    const disp = sessionDisposition(row, { ...ctxMap.forSession(row), now: nowMs, staleRunningMs });
    const updatedMs = lastSessionProgressMs(row);
    const idleMinutes = Number.isFinite(updatedMs) ? Math.max(0, Math.floor((nowMs - updatedMs) / 60_000)) : 0;
    rows.push({
      sessionId: row.id,
      workSessionId: row.delegate?.sessionId ?? null,
      name: row.name ?? null,
      phase: row.phase ?? null,
      idleMinutes,
      ...disp,
    });
  }
  return rows;
}
