// Pure, deterministic All Staff report-debt & stale-item detector (zero I/O).
//
// Evaluates:
// - R1: intake `answer` dispositions -> resolved by settled Monet/staff/wrap row, or
//       escalated into ONE tracked `kind:'question'` item past `answerGraceMs`.
// - R4: Monet assistant rows matching "report later" promises -> covered by an active
//       follow-up for that owner message, or auto-created as `kind:'promise'`.
// - 1:N work state across ALL linked sessions (`linkedSessionId` + `linkedSessionIds`,
//   including delegate session IDs) against `monet-inbox.json` and `sessions.json`.
// - Auto-bind of `laa-owner-note:<eventId>` assistant rows to linked active items.
// - `pendingReport` (--reply-turn) promotion or expiry.
// - Five debt classes (`unanswered`, `promise_open`, `verified_unreported`, `unclosed`,
//   `unlinked_active`) sorted due-first, oldest-first, capped at 50 entries (+ total).

import { detectOwnerConfirmation, detectPromise, detectUnactionedAdoption } from './all-staff-intake.mjs';

export const DEFAULT_DEBT_THRESHOLDS = Object.freeze({
  answerGraceMs: 10 * 60 * 1000,
  pendingReportExpiryMs: 15 * 60 * 1000,
  unansweredDueMs: 15 * 60 * 1000,
  promiseWithWorkDueMs: 10 * 60 * 1000,
  promiseNoWorkDueMs: 3 * 60 * 60 * 1000,
  verifiedUnreportedDueMs: 10 * 60 * 1000,
  unclosedDueMs: 10 * 60 * 1000,
  unlinkedActiveDueMs: 2 * 60 * 60 * 1000,
  adoptionNoWorkDueMs: 5 * 60 * 1000,
});

export const MAX_DEBT_ENTRIES = 50;

export const FOLLOWUP_COMPLETION_DELIVERIES = Object.freeze(['quiet', 'excerpt']);
export const FOLLOWUP_ATTENTION_LEVELS = Object.freeze(['needs_owner', 'residual', 'deliverable', 'none']);

const NEGATED_ATTENTION_CUES_RE = new RegExp(
  '残件(?:は|も)?(?:なし|ゼロ|0件?|ありません)|'
  + '問題(?:は|も)?(?:なし|ありません)|'
  + 'エラー(?:は|も)?(?:なし|ゼロ|0件?)|'
  + '不整合(?:は|も)?(?:なし|0件?)|'
  + '失敗(?:は|も)?(?:なし|0件?)|'
  + '確認(?:は)?不要|社長確認(?:は)?不要|最終確認をお願いします',
  'gu',
);
const NEEDS_OWNER_SUMMARY_RE = /社長(?:確認|判断|承認|選択|操作|決定)|ご(?:確認|判断|選択)ください|承認待ち|判断ボード|要確認|要判断|needs_owner/i;
const RESIDUAL_SUMMARY_RE = /残件|未完了|一部(?:未|のみ|保留)|注意点|懸念|ブロック|ブロッカー|制約|未反映|未配信|保留|要フォロー|要対応|見送り|失敗|エラー|復旧待ち|\b(?:partial|blocked|residual|caveat)\b/i;
const DELIVERABLE_LINK_RE = /hortensia:\/\/drive\?|drive\.google\.com\/|docs\.google\.com\/|https:\/\/(?:(?:www\.)?laa-inc\.com|[a-z0-9-]+\.laa-inc\.com|[a-z0-9-]+\.vercel\.app|[a-z0-9-]+\.pages\.dev)(?:\/|$|[\s)\]>、"'])/i;

function parseMs(value) {
  if (typeof value === 'number' && Number.isFinite(value)) return value;
  if (typeof value === 'string' && value) {
    const ms = Date.parse(value);
    if (Number.isFinite(ms)) return ms;
  }
  return 0;
}

export function itemKind(item) {
  if (item?.kind === 'question' || item?.kind === 'promise' || item?.kind === 'request') return item.kind;
  return 'request';
}

export function isQuietCompletion(item) {
  return item?.completionDelivery === 'quiet' || item?.ownerReply?.kind === 'quiet';
}

export function deriveAttentionLevel(item) {
  if (!item || typeof item !== 'object') return 'none';
  const explicit = FOLLOWUP_ATTENTION_LEVELS.includes(item.attentionLevel) ? item.attentionLevel : null;
  const summary = typeof item.completionSummary === 'string' ? item.completionSummary : '';
  const sanitized = summary.replace(NEGATED_ATTENTION_CUES_RE, ' ');
  const artifactsBlob = Array.isArray(item.verifiedArtifacts) ? item.verifiedArtifacts.join(' ') : '';
  const quiet = isQuietCompletion(item);

  // (a) Owner confirmation / decision / approval lock
  if (
    explicit === 'needs_owner'
    || item.requiresOwnerApproval === true
    || item.ownerApprovalBlocked === true
    || item.work?.verdict === 'needs_owner'
    || (!quiet && NEEDS_OWNER_SUMMARY_RE.test(sanitized))
  ) {
    return 'needs_owner';
  }

  // (c) Partial results, residuals, caveats, blockers, or active reopen
  const reopenedAfterReport = Boolean(
    typeof item.reopenNote === 'string'
    && item.reopenNote.trim().length > 0
    && (!item.reportedDoneAt || parseMs(item.reopenedAt) > parseMs(item.reportedDoneAt)),
  );
  if (explicit === 'residual' || reopenedAfterReport || RESIDUAL_SUMMARY_RE.test(sanitized)) {
    return 'residual';
  }

  // (b) Key deliverable for owner inspection
  if (
    explicit === 'deliverable'
    || (!quiet && (DELIVERABLE_LINK_RE.test(summary) || DELIVERABLE_LINK_RE.test(artifactsBlob)))
  ) {
    return 'deliverable';
  }

  return 'none';
}

export function attentionRank(item) {
  const level = deriveAttentionLevel(item);
  if (level === 'needs_owner') return 0;
  if (level === 'residual') return 1;
  if (level === 'deliverable') return 2;
  if (item?.completionDelivery === 'excerpt') return 3;
  if (isQuietCompletion(item)) return 5;
  return 4;
}

export function computeReplyFloorMs(item) {
  const created = parseMs(item?.createdAt);
  const reopened = parseMs(item?.reopenedAt);
  const workAt = item?.work?.state === 'verified' ? parseMs(item?.work?.at) : 0;
  return Math.max(created, reopened, workAt);
}

export function hasValidOwnerReply(item) {
  if (!item?.ownerReply || typeof item.ownerReply !== 'object') return false;
  if (item.ownerReply.kind === 'owner') return true;
  if (item.ownerReply.kind === 'quiet' && itemKind(item) !== 'request') return false;
  const replyAt = parseMs(item.ownerReply.at);
  if (replyAt <= 0) return false;
  return replyAt >= computeReplyFloorMs(item);
}

export function deriveReportState(item) {
  if (!item) return 'none';
  const quiet = isQuietCompletion(item);
  if (item.status === 'completed' || item.status === 'cancelled') {
    if (quiet) return 'recorded_quiet';
    return hasValidOwnerReply(item) || item.completedBy === 'reply' ? 'reported' : 'none';
  }
  const kind = itemKind(item);
  if (item.status === 'completed_pending_owner') {
    if (quiet) return 'recorded_quiet';
    if (hasValidOwnerReply(item)) return 'reported';
    if (item.reportedDoneAt && kind === 'request') return 'recorded_quiet';
  }
  const replied = hasValidOwnerReply(item);
  if (replied) return quiet ? 'recorded_quiet' : 'reported';
  if ((kind === 'question' || kind === 'promise') && (item.status === 'in_progress' || item.status === 'triggered')) {
    return 'awaiting_answer';
  }
  if (item.work?.state === 'verified' || item.work?.state === 'archived') {
    return 'report_due';
  }
  return 'none';
}

function asProjectMap(projectsById) {
  if (projectsById instanceof Map) return projectsById;
  if (Array.isArray(projectsById)) {
    const out = new Map();
    for (const p of projectsById) if (p?.id) out.set(p.id, p);
    return out;
  }
  if (projectsById && typeof projectsById === 'object') {
    return new Map(Object.entries(projectsById));
  }
  return new Map();
}

function resolveTargetRequirement(item, projects) {
  const projectId = item?.target?.projectId ?? null;
  const requirementId = item?.target?.requirementId ?? null;
  if (!projectId || !requirementId || !projects?.size) return null;
  const project = projects.get(projectId) ?? null;
  if (!project || !Array.isArray(project.requirements)) return null;
  return project.requirements.find((r) => r && r.id === requirementId && !r.withdrawnAt) ?? null;
}

function collectLinkedSessionIds(item, targetRequirement = null) {
  const ids = new Set();
  if (typeof item?.linkedSessionId === 'string' && item.linkedSessionId) ids.add(item.linkedSessionId);
  if (Array.isArray(item?.linkedSessionIds)) {
    for (const id of item.linkedSessionIds) {
      if (typeof id === 'string' && id) ids.add(id);
    }
  }
  if (Array.isArray(item?.trigger?.sessionIds)) {
    for (const id of item.trigger.sessionIds) {
      if (typeof id === 'string' && id) ids.add(id);
    }
  }
  if (Array.isArray(targetRequirement?.sessionIds)) {
    for (const id of targetRequirement.sessionIds) {
      if (typeof id === 'string' && id) ids.add(id);
    }
  }
  return [...ids];
}

function isRunningSession(session) {
  if (!session) return false;
  if (session.archivedAt || session.daemonArchivedAt || session.daemonDeletedAt) return false;
  const phase = String(session.phase ?? '').toLowerCase();
  const status = String(session.status ?? session.daemonStatus ?? '').toLowerCase();
  if (['closed', 'completed', 'done', 'archived'].includes(phase) || ['closed', 'completed', 'done'].includes(status)) {
    return false;
  }
  return ['running', 'starting', 'working', 'active', 'awaiting_decision', 'waiting_capacity', 'queued'].includes(phase)
    || ['running', 'working', 'waiting_capacity', 'queued'].includes(status);
}

function isArchivedSession(session) {
  if (!session) return true;
  const phase = String(session.phase ?? '').toLowerCase();
  return Boolean(session.archivedAt || session.daemonArchivedAt || session.daemonDeletedAt)
    || phase === 'closed' || phase === 'completed' || phase === 'archived';
}

function computeWorkState(item, { sessionIndex, inboxBySession, projects = null }) {
  const targetReq = resolveTargetRequirement(item, projects);
  const linked = collectLinkedSessionIds(item, targetReq);
  if (linked.length === 0) {
    if (targetReq?.status === 'completed') {
      return {
        state: 'verified',
        verdict: 'verified',
        at: targetReq.verifiedAt ?? targetReq.updatedAt ?? null,
        eventId: null,
        sessionId: null,
      };
    }
    return { state: 'none', verdict: null, at: null, eventId: null, sessionId: null };
  }
  const expanded = new Set();
  const sessions = [];
  for (const id of linked) {
    expanded.add(id);
    expanded.add(id.toLowerCase());
    const found = sessionIndex.get(id) ?? sessionIndex.get(id.toLowerCase()) ?? null;
    if (found) {
      sessions.push(found);
      if (found.id) expanded.add(found.id);
      if (found.delegate?.sessionId) expanded.add(found.delegate.sessionId);
    }
  }
  const running = sessions.find(isRunningSession);
  if (running) {
    return {
      state: 'running',
      verdict: null,
      at: running.updatedAt ?? running.createdAt ?? null,
      eventId: null,
      sessionId: running.id ?? linked[0],
    };
  }
  let bestVerified = null;
  let bestReturned = null;
  for (const sid of expanded) {
    const events = inboxBySession.get(sid) ?? [];
    for (const ev of events) {
      if (ev.kind !== 'session.returned') continue;
      const evAt = parseMs(ev.ackedAt ?? ev.at);
      const verdictKind = ev.verdict?.verdict ?? null;
      if (ev.state === 'acked' && (verdictKind === 'verified' || verdictKind === 'needs_owner')) {
        if (!bestVerified || evAt >= parseMs(bestVerified.ackedAt ?? bestVerified.at)) {
          bestVerified = ev;
        }
      } else if (!bestReturned || evAt >= parseMs(bestReturned.ackedAt ?? bestReturned.at)) {
        bestReturned = ev;
      }
    }
  }
  if (bestVerified) {
    return {
      state: 'verified',
      verdict: bestVerified.verdict?.verdict ?? 'verified',
      at: bestVerified.ackedAt ?? bestVerified.at ?? null,
      eventId: bestVerified.id ?? null,
      sessionId: bestVerified.sessionId ?? linked[0],
    };
  }
  if (targetReq?.status === 'completed') {
    return {
      state: 'verified',
      verdict: 'verified',
      at: targetReq.verifiedAt ?? targetReq.updatedAt ?? bestReturned?.ackedAt ?? bestReturned?.at ?? null,
      eventId: bestReturned?.id ?? null,
      sessionId: sessions[0]?.id ?? linked[0],
    };
  }
  const allArchived = sessions.length === 0 || sessions.every(isArchivedSession);
  if (allArchived) {
    const newestArchive = sessions
      .map((s) => s.archivedAt ?? s.daemonArchivedAt ?? s.daemonDeletedAt ?? s.updatedAt ?? s.createdAt ?? null)
      .filter(Boolean)
      .sort()
      .pop() ?? bestReturned?.ackedAt ?? bestReturned?.at ?? item.updatedAt ?? null;
    return {
      state: 'archived',
      verdict: bestReturned?.verdict?.verdict ?? null,
      at: newestArchive,
      eventId: bestReturned?.id ?? null,
      sessionId: sessions[0]?.id ?? linked[0],
    };
  }
  return {
    state: 'returned',
    verdict: bestReturned?.verdict?.verdict ?? null,
    at: bestReturned?.at ?? sessions[0]?.updatedAt ?? null,
    eventId: bestReturned?.id ?? null,
    sessionId: bestReturned?.sessionId ?? sessions[0]?.id ?? linked[0],
  };
}

function findResolvingReply(ownerRowId, assistantRows) {
  const after = assistantRows.filter((row) => row.rowId > ownerRowId && row.settled);
  const monetRow = after.find((row) => row.author === 'monet');
  if (!monetRow) return null;
  if (monetRow.wrap || !monetRow.mentionsStaff) return monetRow;
  // If Monet's native reply @mentions staff, wait for a later staff or chair_wrap row.
  const followup = after.find((row) => row.rowId > monetRow.rowId && (row.author === 'staff' || row.wrap));
  return followup ?? null;
}

function buildTitleFromText(text, fallback) {
  const firstLine = String(text ?? '')
    .split('\n')[0]
    .replace(/^\s*(?:[・•●○◦▪■□◆◇＊*]|[-‐–—]\s|\d{1,2}[.)．）、]|[①-⑳])\s*/u, '')
    .trim();
  return [...(firstLine || fallback)].slice(0, 60).join('');
}

export function detectReportDebt({
  items = [],
  intake = {},
  promises = {},
  confirmations = {},
  adoptions = {},
  ownerMessages = [],
  assistantRows = [],
  inboxEvents = [],
  sessionIndex = new Map(),
  projectsById = null,
  nowMs = Date.now(),
  thresholds = {},
  autoLockConfirmations = false,
} = {}) {
  const cfg = { ...DEFAULT_DEBT_THRESHOLDS, ...thresholds };
  const projects = asProjectMap(projectsById);
  const sortedAssistant = [...assistantRows].sort((a, b) => a.rowId - b.rowId);
  const sortedOwners = [...ownerMessages].sort((a, b) => a.rowId - b.rowId);
  const ownerByUid = new Map(sortedOwners.map((m) => [m.uid, m]));

  // Index inbox events by sessionId (and lowercase for safe lookup)
  const inboxBySession = new Map();
  for (const ev of inboxEvents) {
    if (!ev?.sessionId) continue;
    const keys = new Set([ev.sessionId, String(ev.sessionId).toLowerCase()]);
    for (const k of keys) {
      if (!inboxBySession.has(k)) inboxBySession.set(k, []);
      inboxBySession.get(k).push(ev);
    }
  }

  // Index owner-note rows by completion note key(s) (e.g. `laa-owner-note:evt_...`)
  const rowNoteKeys = (row) => {
    const out = [];
    if (Array.isArray(row.noteKeys)) {
      for (const k of row.noteKeys) if (typeof k === 'string' && k) out.push(k);
    }
    if (typeof row.noteKey === 'string' && row.noteKey && !out.includes(row.noteKey)) {
      out.push(row.noteKey);
    }
    return out;
  };
  const noteRows = sortedAssistant.filter((row) => row.author === 'note' && rowNoteKeys(row).length > 0 && row.settled);

  const answers = [];
  const create = [];
  const bind = [];
  const promote = [];
  const expirePending = [];
  const work = [];
  const promiseMarks = [];
  const retirePromises = [];
  const confirmationMarks = [];
  const clearConfirmations = [];
  const adoptionMarks = [];

  // 1. R1: evaluate `answer` intake dispositions (resolve or escalate past grace)
  for (const [uid, record] of Object.entries(intake ?? {})) {
    if (!record || !Array.isArray(record.dispositions)) continue;
    const answerDisps = record.dispositions.filter((d) => d?.action === 'answer');
    if (answerDisps.length === 0) continue;
    const existingState = record.answer?.state ?? 'pending';
    if (existingState !== 'pending') continue;
    const ownerRow = ownerByUid.get(uid);
    const ownerRowId = Number.isInteger(record.rowId) ? record.rowId : (ownerRow?.rowId ?? null);
    const receivedMs = parseMs(record.receivedAt ?? ownerRow?.receivedAt ?? record.triagedAt);
    const resolvedBy = ownerRowId !== null ? findResolvingReply(ownerRowId, sortedAssistant) : null;
    if (resolvedBy) {
      answers.push({ messageUid: uid, state: 'resolved', replyUid: resolvedBy.uid, at: resolvedBy.at });
    } else if (receivedMs > 0 && nowMs - receivedMs >= cfg.answerGraceMs) {
      const answerIndexes = new Set(answerDisps.map((d) => d.index));
      const ownerItems = (record.items ?? [])
        .filter((it) => answerIndexes.has(it.index))
        .map((it) => ({ messageUid: uid, itemIndex: it.index, text: it.text || '(質問)' }));
      const primaryText = ownerItems[0]?.text ?? record.text ?? '未回答の質問';
      answers.push({ messageUid: uid, state: 'escalated', replyUid: null, at: new Date(nowMs).toISOString() });
      create.push({
        dedupeKey: `answer:${uid}`,
        kind: 'question',
        title: buildTitleFromText(primaryText, '未回答の質問'),
        instruction: ownerItems.map((it) => it.text).join('\n') || primaryText,
        intakeMessageUid: uid,
        ownerItems,
        createdAt: record.receivedAt ?? ownerRow?.receivedAt ?? new Date(nowMs).toISOString(),
        conditionText: '質問への回答待ち（自動登録）',
      });
    }
  }

  // Track which owner message UIDs already have a non-cancelled follow-up covering them
  // (including `completed` items so finished requests never spawn duplicate zombie promises),
  // and map non-promise follow-ups per owner UID so superseded open promises auto-retire.
  const coveredOwnerUids = new Set();
  const nonPromiseByOwnerUid = new Map();
  for (const item of items) {
    if (!item || item.status === 'cancelled') continue;
    const isNonPromise = itemKind(item) !== 'promise';
    if (item.intakeMessageUid) {
      coveredOwnerUids.add(item.intakeMessageUid);
      if (isNonPromise && !nonPromiseByOwnerUid.has(item.intakeMessageUid)) {
        nonPromiseByOwnerUid.set(item.intakeMessageUid, item.id);
      }
    }
    if (Array.isArray(item.ownerItems)) {
      for (const oi of item.ownerItems) {
        if (oi?.messageUid) {
          coveredOwnerUids.add(oi.messageUid);
          if (isNonPromise && !nonPromiseByOwnerUid.has(oi.messageUid)) {
            nonPromiseByOwnerUid.set(oi.messageUid, item.id);
          }
        }
      }
    }
  }
  for (const c of create) {
    if (c.intakeMessageUid) coveredOwnerUids.add(c.intakeMessageUid);
  }

  // Retire open auto-created `promise` items whose owner message is already covered by
  // a real non-promise follow-up (e.g., created concurrently or after the Monet reply).
  const retiredPromiseSet = new Set();
  for (const item of items) {
    if (!item || itemKind(item) !== 'promise') continue;
    if (!['waiting', 'ready', 'in_progress', 'triggered'].includes(item.status)) continue;
    if (hasValidOwnerReply(item)) continue;
    const ownerUid = item.promise?.ownerMessageUid ?? item.intakeMessageUid ?? null;
    const supersededBy = ownerUid ? nonPromiseByOwnerUid.get(ownerUid) : null;
    if (supersededBy && supersededBy !== item.id) {
      retiredPromiseSet.add(item.id);
      retirePromises.push({
        followupId: item.id,
        supersededBy,
        ownerMessageUid: ownerUid,
      });
    }
  }

  // 2. R4: scan Monet native/wrap assistant rows for "report later" promises
  for (const row of sortedAssistant) {
    if (row.author !== 'monet' || !row.settled || !row.uid) continue;
    if (promises && promises[row.uid]) continue;
    const detected = detectPromise(row.text);
    if (!detected) continue;
    // Find immediately preceding owner message by rowId
    let precedingOwner = null;
    for (let i = sortedOwners.length - 1; i >= 0; i -= 1) {
      if (sortedOwners[i].rowId < row.rowId) {
        precedingOwner = sortedOwners[i];
        break;
      }
    }
    const ownerUid = precedingOwner?.uid ?? null;
    const covered = Boolean(ownerUid && coveredOwnerUids.has(ownerUid));
    if (covered) {
      promiseMarks.push({ replyUid: row.uid, followupId: null, covered: true, at: row.at ?? new Date(nowMs).toISOString() });
    } else {
      promiseMarks.push({ replyUid: row.uid, followupId: null, covered: false, at: row.at ?? new Date(nowMs).toISOString() });
      create.push({
        dedupeKey: `promise:${row.uid}`,
        kind: 'promise',
        title: buildTitleFromText(detected.excerpt, '後ほど報告の約束'),
        instruction: detected.excerpt,
        intakeMessageUid: ownerUid,
        ownerItems: [],
        promise: {
          replyUid: row.uid,
          ownerMessageUid: ownerUid,
          text: detected.excerpt,
          at: row.at ?? new Date(nowMs).toISOString(),
        },
        createdAt: row.at ?? new Date(nowMs).toISOString(),
        conditionText: '後ほど報告の約束（自動登録）',
      });
    }
  }

  // 2b. Owner-confirmation gate: Monet All Staff turns ending with an unanswered
  // confirmation/approval/choice question are auto-registered into 社長確認一覧
  // (`requiresOwnerApproval: true`, `status: 'waiting'`) and auto-cleared once a
  // subsequent owner message answers them.
  const approvalLockedOwnerUids = new Set();
  const approvalLockedReplyUids = new Set();
  const autoConfirmByReplyUid = new Map();
  for (const item of items) {
    if (!item || !['waiting', 'ready', 'in_progress', 'triggered'].includes(item.status)) continue;
    if (item.requiresOwnerApproval === true || item.ownerApprovalBlocked === true) {
      if (item.intakeMessageUid) approvalLockedOwnerUids.add(item.intakeMessageUid);
      if (item.confirmation?.replyUid) {
        approvalLockedReplyUids.add(item.confirmation.replyUid);
        autoConfirmByReplyUid.set(item.confirmation.replyUid, item);
      }
      if (Array.isArray(item.ownerItems)) {
        for (const oi of item.ownerItems) {
          if (oi?.messageUid) approvalLockedOwnerUids.add(oi.messageUid);
        }
      }
    }
  }
function isLikelyConfirmationReply(text) {
  const clean = String(text ?? '').trim();
  if (!clean) return false;
  // Multi-item numbered/bulleted batches are new owner request batches, not confirmation replies.
  const lines = clean.split(/\r?\n/).map((line) => line.trim()).filter(Boolean);
  const numberedOrBulleted = lines.filter((line) => /^(?:\d+[.)．、]|[-*・■●])\s*/u.test(line)).length;
  if (numberedOrBulleted >= 2 || clean.length > 240) return false;
  if (/^(?:はい|いいえ|OK|ok|了解|承認|進めて|お願い|頼む|それで|問題ない|大丈夫|やめて|中止|差し戻|保留|案?[A-E1-5]|[A-E1-5]で)/iu.test(clean)) {
    return true;
  }
  return /(?:承認|進めて|了解|OK|問題ない|それでお願い|差し戻|キャンセル|中止|やめて|却下|採用|保留|案[A-E1-5]|で進め|にして)/iu.test(clean);
}

  for (const row of sortedAssistant) {
    if (row.author !== 'monet' || !row.settled || !row.uid || row.mentionsStaff) continue;
    const answeringOwner = sortedOwners.find((m) => m.rowId > row.rowId && isLikelyConfirmationReply(m.text)) ?? null;
    const existingAuto = autoConfirmByReplyUid.get(row.uid) ?? null;
    if (existingAuto && answeringOwner) {
      clearConfirmations.push({
        followupId: existingAuto.id,
        replyUid: row.uid,
        answeredByUid: answeringOwner.uid,
        at: answeringOwner.receivedAt ?? new Date(nowMs).toISOString(),
      });
      confirmationMarks.push({
        replyUid: row.uid,
        followupId: existingAuto.id,
        answered: true,
        covered: true,
        at: answeringOwner.receivedAt ?? row.at ?? new Date(nowMs).toISOString(),
      });
      continue;
    }
    if (!autoLockConfirmations) continue;
    const existingMark = confirmations?.[row.uid] ?? null;
    if (existingMark && (existingMark.answered || existingMark.covered || existingMark.followupId)) continue;
    const detected = detectOwnerConfirmation(row.text);
    if (!detected) continue;
    if (answeringOwner) {
      confirmationMarks.push({
        replyUid: row.uid,
        followupId: null,
        answered: true,
        covered: true,
        at: answeringOwner.receivedAt ?? row.at ?? new Date(nowMs).toISOString(),
      });
      continue;
    }
    let precedingOwner = null;
    for (let i = sortedOwners.length - 1; i >= 0; i -= 1) {
      if (sortedOwners[i].rowId < row.rowId) {
        precedingOwner = sortedOwners[i];
        break;
      }
    }
    const ownerUid = precedingOwner?.uid ?? null;
    const covered = approvalLockedReplyUids.has(row.uid) || Boolean(ownerUid && approvalLockedOwnerUids.has(ownerUid));
    if (covered) {
      confirmationMarks.push({
        replyUid: row.uid,
        followupId: null,
        answered: false,
        covered: true,
        at: row.at ?? new Date(nowMs).toISOString(),
      });
    } else {
      confirmationMarks.push({
        replyUid: row.uid,
        followupId: null,
        answered: false,
        covered: false,
        at: row.at ?? new Date(nowMs).toISOString(),
      });
      create.push({
        dedupeKey: `confirm:${row.uid}`,
        kind: 'request',
        status: 'waiting',
        requiresOwnerApproval: true,
        attentionLevel: 'needs_owner',
        title: buildTitleFromText(precedingOwner?.text || detected.excerpt, '社長確認待ち'),
        instruction: detected.excerpt,
        intakeMessageUid: ownerUid,
        ownerItems: [],
        confirmation: {
          replyUid: row.uid,
          ownerMessageUid: ownerUid,
          text: detected.excerpt,
          at: row.at ?? new Date(nowMs).toISOString(),
        },
        createdAt: row.at ?? new Date(nowMs).toISOString(),
        conditionText: 'All Staffで確認待ちとして終了した案件（自動登録）',
      });
      approvalLockedReplyUids.add(row.uid);
      if (ownerUid) approvalLockedOwnerUids.add(ownerUid);
    }
  }

  // 2c. Fast-track unactioned-adoption gate: Monet All Staff replies that recommend/adopt
  // an item without launching a Session/flow in the same turn are auto-tracked so Monet
  // launches a pi-google Session within `adoptionNoWorkDueMs` (5 min) instead of stalling.
  for (const row of sortedAssistant) {
    if (row.author !== 'monet' || !row.settled || !row.uid || row.mentionsStaff) continue;
    if (adoptions && adoptions[row.uid]) continue;
    if (approvalLockedReplyUids.has(row.uid)) continue;
    const detected = detectUnactionedAdoption(row.text);
    if (!detected) continue;
    let precedingOwner = null;
    for (let i = sortedOwners.length - 1; i >= 0; i -= 1) {
      if (sortedOwners[i].rowId < row.rowId) {
        precedingOwner = sortedOwners[i];
        break;
      }
    }
    const ownerUid = precedingOwner?.uid ?? null;
    const covered = Boolean(ownerUid && coveredOwnerUids.has(ownerUid));
    if (covered) {
      adoptionMarks.push({ replyUid: row.uid, followupId: null, covered: true, at: row.at ?? new Date(nowMs).toISOString() });
    } else {
      adoptionMarks.push({ replyUid: row.uid, followupId: null, covered: false, at: row.at ?? new Date(nowMs).toISOString() });
      create.push({
        dedupeKey: `adoption:${row.uid}`,
        kind: 'request',
        status: 'in_progress',
        title: buildTitleFromText(precedingOwner?.text || detected.excerpt, '採用推奨の即時Session化'),
        instruction: detected.excerpt,
        intakeMessageUid: ownerUid,
        ownerItems: [],
        adoption: {
          replyUid: row.uid,
          ownerMessageUid: ownerUid,
          text: detected.excerpt,
          at: row.at ?? new Date(nowMs).toISOString(),
        },
        createdAt: row.at ?? new Date(nowMs).toISOString(),
        conditionText: '採用推奨の未Session化（即時pi-google起動対象・自動検知）',
      });
      if (ownerUid) coveredOwnerUids.add(ownerUid);
    }
  }

  // 3. Per-item work state, auto-bind (laa-owner-note:<evt>), pendingReport promotion/expiry, and debt classification
  const debtEntries = [];
  const effectiveItems = items.map((item) => {
    if (!item || retiredPromiseSet.has(item.id)) return item ? { ...item, status: 'cancelled' } : item;
    if (!['in_progress', 'triggered'].includes(item.status)) return item;
    const nextWork = computeWorkState(item, { sessionIndex, inboxBySession, projects });
    const isTrivialNone = item.work == null && nextWork.state === 'none';
    if (!isTrivialNone && JSON.stringify(item.work ?? null) !== JSON.stringify(nextWork)) {
      work.push({ followupId: item.id, work: nextWork });
    }
    const copy = { ...item, work: isTrivialNone ? (item.work ?? null) : nextWork };

    // Auto-bind via `laa-owner-note:<eventId>` if verified event already has an owner note
    if (!hasValidOwnerReply(copy) && nextWork.eventId) {
      const expectedKey = `laa-owner-note:${nextWork.eventId}`;
      const floorMs = computeReplyFloorMs(copy);
      const matchedNote = noteRows.find((r) => {
        const atMs = Number.isFinite(r.atMs) ? r.atMs : parseMs(r.at);
        return atMs >= floorMs && rowNoteKeys(r).some((k) => k === expectedKey || k.includes(nextWork.eventId));
      });
      if (matchedNote) {
        const reply = {
          kind: 'note',
          messageUid: matchedNote.uid,
          noteKey: expectedKey,
          at: matchedNote.at,
          recordedAt: new Date(nowMs).toISOString(),
          recordedBy: 'sweep',
        };
        bind.push({ followupId: copy.id, ownerReply: reply });
        copy.ownerReply = reply;
      }
    }

    // Pending turn reply (`--reply-turn` / `followups reply --turn`) promotion or 15-min expiry
    if (copy.pendingReport && typeof copy.pendingReport === 'object') {
      const afterRowId = Number(copy.pendingReport.afterRowId ?? 0);
      const claimedMs = parseMs(copy.pendingReport.claimedAt);
      const matchedTurn = sortedAssistant.find((r) => r.rowId > afterRowId && r.author === 'monet' && r.settled);
      if (matchedTurn) {
        const reply = {
          kind: 'turn',
          messageUid: matchedTurn.uid,
          noteKey: null,
          at: matchedTurn.at,
          recordedAt: new Date(nowMs).toISOString(),
          recordedBy: copy.pendingReport.by ?? 'monet',
        };
        promote.push({ followupId: copy.id, ownerReply: reply, pendingReport: copy.pendingReport });
        copy.ownerReply = reply;
        copy.pendingReport = null;
      } else if (claimedMs > 0 && nowMs - claimedMs >= cfg.pendingReportExpiryMs) {
        expirePending.push({ followupId: copy.id });
        copy.pendingReport = null;
      }
    }

    return copy;
  });

  // Evaluate 5 debt classes on active (`in_progress` | `triggered`) items (plus newly auto-created ones)
  const checkDebtForItem = (item) => {
    if (!item || !['in_progress', 'triggered'].includes(item.status)) return;
    const kind = itemKind(item);
    const replied = hasValidOwnerReply(item);
    const wState = item.work?.state ?? 'none';

    if (kind === 'question' && !replied && !item.pendingReport && wState !== 'running') {
      const sinceMs = parseMs(item.createdAt);
      const dueMs = sinceMs + cfg.unansweredDueMs;
      debtEntries.push({
        key: `unanswered:${item.id}`,
        class: 'unanswered',
        followupId: item.id,
        kind,
        title: item.title,
        sinceAt: new Date(sinceMs || nowMs).toISOString(),
        dueAt: new Date(dueMs || nowMs).toISOString(),
        due: nowMs >= dueMs,
        hasOwnerItems: Array.isArray(item.ownerItems) && item.ownerItems.length > 0,
        workState: wState,
      });
      return;
    }

    if (kind === 'promise' && !replied) {
      const sinceMs = parseMs(item.promise?.at ?? item.createdAt);
      const workDone = wState === 'verified' || wState === 'archived';
      const workAtMs = workDone ? parseMs(item.work?.at) : 0;
      const dueMs = workDone
        ? Math.max(sinceMs, workAtMs) + cfg.promiseWithWorkDueMs
        : sinceMs + cfg.promiseNoWorkDueMs;
      debtEntries.push({
        key: `promise_open:${item.id}`,
        class: 'promise_open',
        followupId: item.id,
        kind,
        title: item.title,
        sinceAt: new Date(sinceMs || nowMs).toISOString(),
        dueAt: new Date(dueMs || nowMs).toISOString(),
        due: nowMs >= dueMs,
        hasOwnerItems: Array.isArray(item.ownerItems) && item.ownerItems.length > 0,
        workState: wState,
      });
      return;
    }

    if (kind === 'request' && (wState === 'verified' || wState === 'archived') && !replied) {
      const sinceMs = parseMs(item.work?.at ?? item.updatedAt ?? item.createdAt);
      const dueMs = sinceMs + cfg.verifiedUnreportedDueMs;
      debtEntries.push({
        key: `verified_unreported:${item.id}`,
        class: 'verified_unreported',
        followupId: item.id,
        kind,
        title: item.title,
        sinceAt: new Date(sinceMs || nowMs).toISOString(),
        dueAt: new Date(dueMs || nowMs).toISOString(),
        due: nowMs >= dueMs,
        hasOwnerItems: Array.isArray(item.ownerItems) && item.ownerItems.length > 0,
        workState: wState,
        eventId: item.work?.eventId ?? null,
        sessionId: item.work?.sessionId ?? item.linkedSessionId ?? null,
        closureMode: 'list_quiet_or_excerpt',
      });
      return;
    }

    if (kind === 'request' && replied && ['verified', 'archived', 'none'].includes(wState)) {
      const sinceMs = parseMs(item.ownerReply?.recordedAt ?? item.ownerReply?.at ?? item.updatedAt);
      const dueMs = sinceMs + cfg.unclosedDueMs;
      debtEntries.push({
        key: `unclosed:${item.id}`,
        class: 'unclosed',
        followupId: item.id,
        kind,
        title: item.title,
        sinceAt: new Date(sinceMs || nowMs).toISOString(),
        dueAt: new Date(dueMs || nowMs).toISOString(),
        due: nowMs >= dueMs,
        hasOwnerItems: Array.isArray(item.ownerItems) && item.ownerItems.length > 0,
        workState: wState,
        noteKey: item.ownerReply?.noteKey ?? null,
      });
      return;
    }

    if (kind === 'request' && wState === 'none' && !replied && collectLinkedSessionIds(item).length === 0) {
      const isAdoption = Boolean(item.adoption && typeof item.adoption === 'object');
      const sinceMs = parseMs(isAdoption ? (item.adoption.at ?? item.createdAt) : (item.updatedAt ?? item.createdAt));
      const dueMs = sinceMs + (isAdoption ? cfg.adoptionNoWorkDueMs : cfg.unlinkedActiveDueMs);
      const debtClass = isAdoption ? 'unactioned_adoption' : 'unlinked_active';
      debtEntries.push({
        key: `${debtClass}:${item.id}`,
        class: debtClass,
        followupId: item.id,
        kind,
        title: item.title,
        sinceAt: new Date(sinceMs || nowMs).toISOString(),
        dueAt: new Date(dueMs || nowMs).toISOString(),
        due: nowMs >= dueMs,
        hasOwnerItems: Array.isArray(item.ownerItems) && item.ownerItems.length > 0,
        workState: wState,
      });
    }
  };

  for (const item of effectiveItems) {
    checkDebtForItem(item);
  }

  debtEntries.sort((a, b) => {
    if (a.due !== b.due) return a.due ? -1 : 1;
    return parseMs(a.sinceAt) - parseMs(b.sinceAt);
  });

  const debt = {
    computedAt: new Date(nowMs).toISOString(),
    total: debtEntries.length,
    dueCount: debtEntries.filter((e) => e.due).length,
    entries: debtEntries.slice(0, MAX_DEBT_ENTRIES),
  };

  return { create, bind, promote, expirePending, answers, work, promiseMarks, retirePromises, confirmationMarks, clearConfirmations, adoptionMarks, debt };
}
