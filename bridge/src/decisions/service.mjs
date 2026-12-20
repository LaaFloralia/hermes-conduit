import { daemonSessionID } from '../sessions/daemon.mjs';
import { notifyOwner } from '../notify/index.mjs';
import { classifyAudience } from '../notify/audience.mjs';
import { BridgeError, badRequest } from '../errors.mjs';
import { assertOwnerSurface } from '../owner-surface.mjs';
import { AUTO_RECOMMEND_REASON, autoRecommendEligible, decisionCategory } from './store.mjs';
import { assertValidDecisionMediaLinks } from './links.mjs';
import { dirname, join } from 'node:path';
import { createJsonFile } from '../routes/state-file.mjs';

const RAW_PC_CLI_RE = /\bnode\s+\/Users\/\S+|(?:^|[\s`"'(])(?:bash|sh|zsh|launchctl|npm|pnpm|git|curl)\s+(?:[-./A-Za-z0-9_]+\S*)|(?:^|[\s`"'(])op\s+(?:run|read|item|signin|whoami)\b|op:\/\/[^\s]+|(?:端末|ターミナル)(?:で|から)実行/imu;
const CHROME_LOGIN_RE = /(?:Chrome|ブラウザ)\s*(?:で|に|から|の)?.{0,24}(?:ログイン|サインイン|再ログイン)|(?:ログイン|サインイン|再ログイン).{0,24}(?:Chrome|ブラウザ)/iu;
const SOLVABLE_AUTH_PROMPT_RE = /(?:SMS(?:認証|確認)?コード|メール(?:認証|確認)?コード|(?:確認|認証)コード(?:を|の)?(?:入力|取得|送付|読み取り)|ワンタイム(?:パスワード|コード)|TOTP|2FA(?:コード)?(?:を|の)?(?:入力|承認|通過)|プッシュ通知(?:を|の)?承認)/iu;
const PHYSICAL_BLOCKER_RE = /(?:物理2FA|物理セキュリティキー|ハードウェアキー|生体認証|顔認証|本人確認書類|KYC|音声通話認証|電話(?:通話|着信)認証|個人保管庫|1Password非対応|1Password(?:アカウント|マスター)パスワード|iPhone外の?SMS|SMS未登録端末|外部端末パスキー|iPhone(?:未到達|使用中拒否))/u;

export function assertNoOwnerCliOr1PasswordDump(body) {
  const combined = [
    body?.title,
    body?.summary,
    body?.impact,
    ...(Array.isArray(body?.options) ? body.options.flatMap((o) => [o?.label, o?.detail]) : []),
  ].filter((v) => typeof v === 'string' && v).join('\n');
  if (RAW_PC_CLI_RE.test(combined)) {
    throw new BridgeError(422, 'decision_pc_command_forbidden',
      '社長の判断にPC上のCLIコマンドやターミナル実行手順・1Password参照を含めないでください。');
  }
  if ((CHROME_LOGIN_RE.test(combined) || SOLVABLE_AUTH_PROMPT_RE.test(combined)) && !PHYSICAL_BLOCKER_RE.test(combined)) {
    throw new BridgeError(422, 'decision_pc_command_forbidden',
      'Chromeログインや2FA・SMS・確認コード・TOTP・プッシュ承認は1Password Agents（laa-op-browser-fill/laa-op-otp/laa-admin ui）・laa-mail-code・laa-phoneで自律突破してください。社長へ依頼する場合は代行できない物理的理由（物理セキュリティキー・生体認証・本人確認書類・音声通話認証・個人保管庫・1Password非対応・1Passwordアカウントパスワード・iPhone外SMS・外部端末パスキー等）を明記してください。');
  }
}

const SYNC_RETRY_MS = 5_000, MAX_NOTIFICATION_RETRY_MS = 5 * 60_000;

// A busy conversation gets the answer when its turn ends. The wait is bounded:
// checked every 15 s for ten minutes, then every minute, for at most a day or
// 50 refused sends; Paseo may be unreachable for five minutes of that.
export const WAIT_LIMITS = Object.freeze({ fastMs: 15_000, fastForMs: 600_000, slowMs: 60_000, maxMs: 86_400_000, maxHolds: 50, unavailableMs: 300_000 });
export const MONET_OPEN_STALE_MS = 30 * 60_000;
export const isWaiting = (r) => r.status === 'answered' && r.delivery?.state === 'pending' && r.delivery.waitingSince !== undefined;
// Answered items stay listed for a day (the app's 「回答済み」, 2026-11-28 owner):
// Monet's answers so the owner can overturn them, the owner's own for reference.
export const ANSWERED_SHOWN_MS = 86_400_000;
export const isRecentSettledAnswer = (r, time = Date.now()) => r.status === 'answered'
  && (r.delivery?.state === 'delivered' || r.delivery?.state === 'stored')
  && time - Date.parse(r.answer?.answeredAt) < ANSWERED_SHOWN_MS;
export const onDecisionBoard = (r, time = Date.now()) => r.status === 'open' || (r.status === 'answered' && r.delivery?.state === 'failed') || isWaiting(r)
  || (r.status === 'answered' && r.delivery?.state !== 'gone' && time - Date.parse(r.answer?.answeredAt) < ANSWERED_SHOWN_MS);
import { ownerBadgeCount } from './badge.mjs';

function decodeNotificationLinkMeta(link) {
  if (typeof link !== 'string') return {};
  const hash = link.lastIndexOf('#');
  if (hash < 0 || hash === link.length - 1) return {};
  try {
    const parsed = JSON.parse(Buffer.from(link.slice(hash + 1), 'base64url').toString('utf8'));
    return parsed && typeof parsed === 'object' && !Array.isArray(parsed) ? parsed : {};
  } catch {
    return {};
  }
}

export function mayDeliverDecisionNotice(kind, link, store, meta = null) {
  const linkMeta = decodeNotificationLinkMeta(link);
  const resolvedKind = typeof kind === 'string' && kind ? kind : linkMeta.k;
  const isDecision = typeof resolvedKind === 'string' && resolvedKind.startsWith('decision.');
  const extra = meta && typeof meta === 'object' ? meta : {};
  if (!classifyAudience({
    kind: resolvedKind,
    topic: extra.topic ?? linkMeta.topic,
    category: isDecision ? 'owner' : (extra.category ?? linkMeta.category),
    allStaff: extra.allStaff ?? linkMeta.allStaff,
    group: extra.group ?? linkMeta.group,
    title: extra.title,
    body: extra.body,
    dedupeKey: extra.dedupeKey,
  }).notify) return false;
  const id = typeof link === 'string'
    ? /^laa-bridge:laa:\/\/work\/decisions\/(dec_[0-9a-f]{16})(?:#|$)/.exec(link)?.[1]
    : undefined;
  if (!id) return !isDecision;
  try {
    const record = store.get(id);
    if (record.category !== 'owner') return false;
    if (resolvedKind === 'decision.failed') return record.status === 'answered' && record.delivery?.state === 'failed';
    if (resolvedKind === 'decision.new') return record.status === 'open';
    return record.status === 'open' || (record.status === 'answered' && record.delivery?.state === 'failed');
  }
  catch (e) {
    if (e instanceof BridgeError && e.status === 404) return false;
    throw e; // An unreadable store defers the push rather than dropping it.
  }
}
const awaitingNative = (r) => r.phase === 'awaiting_decision' && !r.archivedAt && !r.daemonArchivedAt && !r.daemonDeletedAt;
const proxyAnswer = (r) => r.monetAnswer ?? (r.answer?.answeredBy === 'monet' ? r.answer : null);
function sinceTime(since) {
  if (since === undefined) return -Infinity;
  if (typeof since !== 'string' || !/^\d{4}-\d\d-\d\dT\d\d:\d\d(?::\d\d(?:\.\d{1,9})?)?(?:Z|[+-]\d\d:\d\d)$/.test(since)
    || !Number.isFinite(Date.parse(since)) || new Date(Date.parse(since.slice(0, 10))).toISOString().slice(0, 10) !== since.slice(0, 10)) {
    throw badRequest('decision_invalid', '--since must be an ISO 8601 timestamp');
  }
  return Date.parse(since);
}

// The All Staff requests a decision holds up (wp3 `relatedFollowups`, 2026-12-06).
// Read-only and additive: an unreadable followups file yields [] and never fails
// the decision read. Linked means the followup names the decision's Bridge
// session or its Work agent (case-insensitive), or that session's requestId.
export const RELATED_FOLLOWUP_STATUSES = Object.freeze(['ready', 'in_progress', 'triggered', 'waiting']);
export const RELATED_FOLLOWUPS_MAX = 3;
const RELATED_TITLE_MAX = 140;
const lowerId = (v) => (typeof v === 'string' && v.trim() ? v.trim().toLowerCase() : null);
function relatedTitle(raw) {
  if (typeof raw !== 'string') return null;
  const clean = raw.replace(/[\u0000-\u001f\u007f]/g, ' ').trim().replace(/\s+/g, ' ');
  return clean ? [...clean].slice(0, RELATED_TITLE_MAX).join('') : null;
}
export function indexRelatedFollowups(followups) {
  const bySession = new Map(), byRequest = new Map();
  const rank = Object.fromEntries(RELATED_FOLLOWUP_STATUSES.map((s, i) => [s, i]));
  const add = (map, key, entry) => { if (key) (map.get(key) ?? map.set(key, new Set()).get(key)).add(entry); };
  for (const f of Array.isArray(followups) ? followups : []) {
    if (!f || typeof f.id !== 'string' || !Object.hasOwn(rank, f.status)) continue;
    const title = relatedTitle(f.title);
    if (!title) continue;
    const entry = { id: f.id, title, status: f.status, rank: rank[f.status], updatedAt: String(f.updatedAt ?? '') };
    for (const sid of [f.linkedSessionId, ...(Array.isArray(f.linkedSessionIds) ? f.linkedSessionIds : [])]) add(bySession, lowerId(sid), entry);
    for (const rid of [f.linkedRequestId, f.target?.requirementId]) if (typeof rid === 'string' && rid.trim()) add(byRequest, rid.trim(), entry);
  }
  return { bySession, byRequest };
}
export function relatedFollowupsFor(index, { sessionIds = [], requestId = null } = {}) {
  if (!index) return [];
  const found = new Set();
  for (const id of sessionIds) for (const e of index.bySession.get(lowerId(id)) ?? []) found.add(e);
  if (typeof requestId === 'string' && requestId.trim()) for (const e of index.byRequest.get(requestId.trim()) ?? []) found.add(e);
  return [...found].sort((a, b) => a.rank - b.rank || b.updatedAt.localeCompare(a.updatedAt) || a.id.localeCompare(b.id))
    .slice(0, RELATED_FOLLOWUPS_MAX).map(({ id, title, status }) => ({ id, title, status }));
}

export function createDecisionService({ store, sessionStore = null, sessions = null, daemon = null, notify = notifyOwner,
  refs = null, observeRefs = null, refreshBadge = null, onOwnerDecision = null, onDecisionEvent = null, immediateSync = false, log = null, now = () => Date.now(), limits = WAIT_LIMITS,
  // (records) → Map(id → cause) of open flow-raised items whose work has settled
  // (settled.mjs); the requirement flow supplies it. Null: nothing is withdrawn.
  settledDecisions = null,
  autoRecommendFile = typeof store?.file === 'string' ? join(dirname(store.file), 'decision-auto-recommend.json') : null,
  followupsFile = typeof store?.file === 'string' ? join(dirname(store.file), 'all-staff-followups.json') : null }) {
  const sessionRef = (id) => refs?.('session', id) ?? null;
  const followupsState = followupsFile ? createJsonFile({ file: followupsFile, initial: () => ({ items: [] }) }) : null;
  const autoRecommendState = autoRecommendFile ? createJsonFile({ file: autoRecommendFile, schema: 1, initial: () => ({ enabled: false, updatedAt: null }) }) : null;
  let applyingAutoRecommend = null;
  const autoRecommendView = (s) => ({ enabled: s?.enabled === true, updatedAt: typeof s?.updatedAt === 'string' ? s.updatedAt : null });
  const autoRecommendEnabled = () => {
    try { return autoRecommendState?.readView()?.enabled === true; } catch { return false; }
  };
  let cachedFollowups = { view: null, index: null };
  // One read of each store per call, indexed in memory (PROJECT-RULES).
  function relatedContext(allSessions = null) {
    let index = null, sessionsById = new Map(), sessionsByAgent = new Map();
    try {
      const view = followupsState?.readView() ?? null;
      if (view) {
        if (view !== cachedFollowups.view) {
          cachedFollowups = { view, index: indexRelatedFollowups(view.items) };
        }
        index = cachedFollowups.index;
      }
    } catch { index = null; }
    if (index) {
      try {
        for (const r of allSessions ?? sessionStore?.all() ?? []) {
          sessionsById.set(r.id, r);
          const agent = lowerId(r.delegate?.sessionId);
          if (agent && !sessionsByAgent.has(agent)) sessionsByAgent.set(agent, r);
        }
      } catch { sessionsById = new Map(); sessionsByAgent = new Map(); }
    }
    return { index, sessionsById, sessionsByAgent };
  }
  function relatedFor(context, { sessionId, paseoAgentId = null, session = undefined }) {
    if (!context.index) return [];
    const row = session ?? (sessionId && context.sessionsById.get(sessionId))
      ?? (paseoAgentId && context.sessionsById.get(paseoAgentId))
      ?? context.sessionsByAgent.get(lowerId(paseoAgentId)) ?? null;
    return relatedFollowupsFor(context.index, { sessionIds: [sessionId, row?.id, row?.delegate?.sessionId, paseoAgentId], requestId: row?.requestId ?? null });
  }
  const withRelated = (item, context, source) => ({ ...item, relatedFollowups: relatedFor(context, source) });
  function view(record) {
    const { requestId, previousAttempt, ...visible } = record;
    return { ...visible, audience: record.category === 'owner' ? 'owner' : 'monet', ref: refs?.('decision', record.id) ?? record.ref, sourceRef: sessionRef(record.source.sessionId) };
  }
  const recordsView = () => (typeof store.allView === 'function' ? store.allView() : store.all());
  const openDecisionKeysCache = new WeakMap();
  const EMPTY_OPEN_KEYS = Object.freeze({ all: new Set(), blocking: new Set() });
  function openDecisionKeys(records) {
    if (!records || typeof records !== 'object') return EMPTY_OPEN_KEYS;
    let entry = openDecisionKeysCache.get(records);
    if (!entry) {
      const all = new Set();
      const blocking = new Set();
      for (const r of records) {
        if (r?.status !== 'open') continue;
        const isBlocking = r.category === 'owner';
        if (r.source?.sessionId) {
          const key = `s:${r.source.sessionId}`;
          all.add(key);
          if (isBlocking) blocking.add(key);
        }
        if (r.source?.paseoAgentId) {
          const key = `a:${r.source.paseoAgentId}`;
          all.add(key);
          if (isBlocking) blocking.add(key);
        }
      }
      entry = { all, blocking };
      openDecisionKeysCache.set(records, entry);
    }
    return entry;
  }
  const matchOpenKeys = (session, keys) => Boolean(
    session && ((session.id && keys.has(`s:${session.id}`))
      || (session.delegate?.sessionId && keys.has(`a:${session.delegate.sessionId}`))),
  );
  const hasOpen = (session) => matchOpenKeys(session, openDecisionKeys(recordsView()).all);
  // Only strict owner-gated decisions park a session; delegable/unmarked items route to Monet asynchronously.
  const hasOpenBlocking = (session) => matchOpenKeys(session, openDecisionKeys(recordsView()).blocking);
  const emitDecisionEvent = (kind, decision) => {
    if (typeof onDecisionEvent !== 'function' || !decision) return;
    try {
      onDecisionEvent({
        id: decision.id,
        kind,
        category: decision.category,
        sessionId: decision.source?.sessionId ?? null,
        decisionId: decision.id,
      });
    } catch { /* Best-effort wakeup never fails a decision mutation. */ }
  };
  const notificationRetry = new Map();
  const inFlightDeliveries = new Set();
  let syncing, syncRetryAt = -Infinity;
  const report = (event, fields = {}, level = 'error') => { try { log?.({ level, event, ...fields }); } catch {} };
  async function sync() {
    if (syncing) return syncing;
    if (now() < syncRetryAt) return;
    syncing = (async () => {
      store.prune();
      // Number new decisions before announcing them, so the notice carries J….
      await observeRefs?.();
      const due = new Set();
      const records = recordsView();
      for (let r of records) {
        // An interrupted Bridge must not leave an accepted answer pending forever.
        // Neither a waiting answer nor one still in flight in this process is interrupted.
        if (r.delivery?.state === 'pending' && !r.delivery.waiting && !inFlightDeliveries.has(r.delivery.messageId) && now() - Date.parse(r.updatedAt) > 60_000) r = store.settle(r.id, r.delivery.messageId, 'failed', 'delivery_unconfirmed');
        const key = r.status === 'open' ? 'new' : r.delivery?.state === 'failed' ? `failed:${r.delivery.attempts}` : null;
        if (!notify || r.category !== 'owner' || !key || store.notificationDone(r.id, key)) continue;
        const dedupeKey = `${r.id}:${key}`, previous = notificationRetry.get(dedupeKey);
        due.add(dedupeKey);
        if (previous && now() < previous.at) continue;
        try {
          const failed = key.startsWith('failed:');
          const ref = refs?.('decision', r.id), recommended = r.options.find((o) => o.recommended);
          const result = await notify({ kind: failed ? 'decision.failed' : 'decision.new', title: `${failed ? '届いていません' : '判断'}${ref ? ` ${ref}` : ''}: ${r.title}`,
            body: failed ? '回答を保存しました。判断ボードから再送してください。' : recommended ? `推奨: ${recommended.label}` : r.summary.slice(0, 160),
            meta: failed ? { id: r.id, category: r.category } : { id: r.id, category: r.category, o: r.options.map((o) => o.label), ...(r.deadline ? { d: Math.floor(Date.parse(r.deadline) / 1000) } : {}) },
            deepLink: `laa://work/decisions/${r.id}`, dedupeKey });
          // The notifier owns delivery retries only once its outbox accepted the event.
          if (result?.reason === 'invalid_notification'
            || (result?.delivered === false && !result.queued && !['duplicate', 'muted', 'blocked_by_policy'].includes(result.reason))) throw new Error('notification_not_accepted');
          store.markNotification(r.id, key);
          notificationRetry.delete(dedupeKey);
          if (!failed && typeof onOwnerDecision === 'function') {
            Promise.resolve(onOwnerDecision({ decision: view(r), ref })).catch(() => {
              report('decision_all_staff_notice_error', { id: r.id });
            });
          }
        } catch {
          const delay = Math.min(previous ? previous.delay * 2 : SYNC_RETRY_MS, MAX_NOTIFICATION_RETRY_MS);
          notificationRetry.set(dedupeKey, { delay, at: now() + delay });
          report('decision_notification_retry');
        }
      }
      for (const key of notificationRetry.keys()) if (!due.has(key)) notificationRetry.delete(key);
    })().catch(() => {
      // Maintenance is incidental to either GET; the board still reads its store normally.
      syncRetryAt = now() + SYNC_RETRY_MS;
      report('decision_sync_retry');
    }).finally(() => { syncing = null; });
    return syncing;
  }
  // A decision whose asker is gone (archived or deleted conversation, a past
  // deadline, or a permanently invalid target) leaves the board instead of
  // asking the owner to resend into nothing (owner, 2026-11-14 / 2026-12-10).
  // Paseo being unreachable is not "gone".
  const ANY_BRIDGE_SESSION_RE = /^ses_/i;
  const INVALID_AGENT_ID_RE = /^(?:dec|prj|req|fup|flw|tsk|tpr|ble|ws|img)_|^[JSPTFR]\d+$|\s/i;
  const GONE = ['agent_archived', 'not_found', 'invalid_target'];
  const isBridgeSessionId = (id) => ANY_BRIDGE_SESSION_RE.test(id);
  function readAllSessionsState() {
    try { return { rows: sessionStore?.all() ?? [], ok: true }; } catch { return { rows: [], ok: false }; }
  }
  function readAllSessions() {
    return readAllSessionsState().rows;
  }
  // Resolve a stored target safely: legacy records that stored a Bridge session
  // ID (`ses_...`) as `paseoAgentId` map to that session's real `delegate.sessionId`
  // when present, or fail cleanly as `invalid_target` instead of `paseo_unavailable`.
  // A transient session-store read failure must never classify a legacy ID as gone.
  function resolveTarget(source, allSessions = null, { sessionsOk = true } = {}) {
    const raw = typeof source?.paseoAgentId === 'string' ? source.paseoAgentId.trim() : null;
    if (!raw) return { agentId: null, sessionId: source?.sessionId ?? null, invalid: false, reason: null };
    if (isBridgeSessionId(raw)) {
      const state = allSessions == null ? readAllSessionsState() : { rows: allSessions, ok: sessionsOk };
      if (!state.ok) {
        return { agentId: null, sessionId: source?.sessionId ?? null, invalid: false, unavailable: true, reason: 'paseo_unavailable' };
      }
      const match = state.rows.find((r) => typeof r.id === 'string' && r.id.toLowerCase() === raw.toLowerCase());
      if (match?.delegate?.sessionId) {
        return { agentId: match.delegate.sessionId, sessionId: match.id, invalid: false, reason: null, legacyResolved: true };
      }
      return { agentId: null, sessionId: source?.sessionId ?? null, invalid: true, reason: 'invalid_target' };
    }
    if (INVALID_AGENT_ID_RE.test(raw)) {
      return { agentId: null, sessionId: source?.sessionId ?? null, invalid: true, reason: 'invalid_target' };
    }
    return { agentId: raw, sessionId: source?.sessionId ?? null, invalid: false, reason: null };
  }
  async function askerGone(source, allSessions, confirmedDeleted, { sessionsOk = true } = {}) {
    const target = resolveTarget(source, allSessions, { sessionsOk });
    if (target.unavailable) return null;
    if (target.invalid) return target.reason;
    const agent = target.agentId;
    if (!agent || !daemon) return null;
    try {
      const status = await daemon.status(agent);
      return status?.archivedAt ? 'agent_archived' : null;
    } catch (e) {
      // The router can transiently miss an agent. Require the session sync's
      // independently confirmed deletion of this exact session and delegate.
      return e instanceof BridgeError && e.status === 404 && e.code === 'not_found' && confirmedDeleted(source, target) ? 'not_found' : null;
    }
  }
  async function reconcile() {
    let cachedSessionsState;
    const allSessionsState = () => (cachedSessionsState ??= readAllSessionsState());
    const allSessions = () => allSessionsState().rows;
    let deleted;
    const confirmedDeleted = (source, target = null) => {
      try {
        deleted ??= new Map(allSessions().filter((r) => r.daemonDeletedAt).map((r) => [r.id, r.delegate?.sessionId]));
        return deleted.get(source.sessionId) === source.paseoAgentId
          || Boolean(target?.sessionId && deleted.get(target.sessionId) === target.agentId);
      } catch { return false; }
    };
    const records = store.expireAndReadOpen({ clone: false });
    let settled = new Set();
    if (settledDecisions) {
      try {
        const due = settledDecisions(records);
        if (due?.size) {
          settled = new Set(store.withdrawSettled([...due.keys()]));
          for (const id of settled) report('decision_flow_settled', { id, cause: due.get(id) }, 'info');
          if (settled.size) sessions?.invalidateSync?.();
        }
      } catch { report('decision_flow_settled_retry'); }
    }
    const goneChecks = new Map();
    const checkKey = (source) => `${source?.sessionId ?? ''}\0${source?.paseoAgentId ?? ''}`;
    for (const r of records) {
      if (settled.has(r.id)) continue;
      const needsCheck = r.status === 'open'
        || (r.status === 'answered' && r.delivery?.state === 'failed' && !GONE.includes(r.delivery.error));
      if (needsCheck && r.source?.paseoAgentId) {
        const { rows, ok: sessionsOk } = allSessionsState();
        if (daemon || resolveTarget(r.source, rows, { sessionsOk }).invalid) {
          const key = checkKey(r.source);
          if (!goneChecks.has(key)) goneChecks.set(key, askerGone(r.source, rows, confirmedDeleted, { sessionsOk }));
        }
      }
    }
    const goneResults = new Map();
    if (goneChecks.size) {
      const entries = [...goneChecks.entries()];
      const resolved = await Promise.all(entries.map(([, p]) => p));
      entries.forEach(([key], idx) => goneResults.set(key, resolved[idx]));
    }
    for (const r of records) {
      if (settled.has(r.id)) continue;
      if (r.status === 'open') {
        if (goneResults.get(checkKey(r.source))) store.withdraw(r.id, 'source_gone', { ifOpen: true });
      } else if (r.status === 'answered' && r.delivery?.state === 'failed') {
        const reason = GONE.includes(r.delivery.error) ? r.delivery.error : goneResults.get(checkKey(r.source));
        if (reason) store.retire(r.id, reason, r.delivery.messageId);
      }
    }
  }
  // Every device polls the board; one full pass (engine sync, asker checks)
  // serves them all for a few seconds instead of costing ~350 ms per read.
  // Devices poll about every 15 s, so a 5 s window alone made nearly every
  // read pay the ~300 ms pass (2026-12-07: p50 303 ms over 5,685 reads/day).
  // Within LIST_STALE_MAX_MS of a completed pass a read answers from the
  // store at once and refreshes in the background; older state still waits.
  // Owner answers and withdrawals are written to the store, so they show at once.
  const LIST_FRESH_MS = 5_000;
  const LIST_STALE_MAX_MS = 120_000;
  let listSyncedAt = -Infinity;
  let listSyncing = null;
  function startListSync() {
    listSyncing ??= (async () => {
      try {
        await sessions?.syncDaemon({ syncDecisions: false });
        await reconcile();
        await sync();
        listSyncedAt = now();
      } finally { listSyncing = null; }
    })();
    return listSyncing;
  }
  async function list({ local = false, audience = 'all' } = {}) {
    if (audience !== 'owner' && audience !== 'all') throw badRequest('decision_invalid', 'audience must be owner or all');
    const age = now() - listSyncedAt;
    if (!local && age >= LIST_FRESH_MS) {
      const pass = startListSync();
      if (age >= LIST_STALE_MAX_MS) await pass;
      else pass.catch((err) => report('decision_list_background_sync_failed', { code: err?.code ?? null }));
    }
    const currentTime = now();
    const allRecords = recordsView();
    let monetOpen = 0;
    let oldestOpenAt = null;
    let oldestOpenMs = Infinity;
    let failedDeliveries = 0;
    for (const r of allRecords) {
      if (r.status === 'open' && r.category !== 'owner') {
        monetOpen += 1;
        const createdMs = Date.parse(r.createdAt);
        if (createdMs < oldestOpenMs) { oldestOpenMs = createdMs; oldestOpenAt = r.createdAt; }
      } else if (r.status === 'answered' && r.answer?.answeredBy === 'monet' && r.delivery?.state === 'failed') {
        failedDeliveries += 1;
      }
    }
    const monetQueue = { open: monetOpen, oldestOpenAt, failedDeliveries };
    const allSessions = (local || sessions) ? (sessionStore?.all() ?? []) : null;
    const related = relatedContext(allSessions);
    const includeBoard = (r) => (audience === 'all' || r.category === 'owner'
      ? onDecisionBoard(r, currentTime)
      : isRecentSettledAnswer(r, currentTime));
    const items = allRecords.filter(includeBoard).map((r) => withRelated({ kind: 'board', ...view(structuredClone(r)) }, related, r.source ?? {}));
    if (audience === 'all') {
      const nativeSessions = allSessions ? allSessions.filter(awaitingNative) : [];
      const nativeDetails = !local && nativeSessions.length
        ? await Promise.all(nativeSessions.map((r) => sessions.decision(r.id)))
        : [];
      for (let i = 0; i < nativeSessions.length; i += 1) {
        const r = nativeSessions[i];
        // Native requests stay in their persisted session records and use the
        // existing typed ticket/reply path. The local CLI reads the synced mirror.
        const detail = !local && nativeDetails[i];
        const first = detail?.requests?.[0];
        items.push({ kind: 'session', sessionId: r.id, ref: sessionRef(r.id), title: r.name, status: 'open', category: 'unmarked', ownerKind: null, audience: 'monet',
          summary: first?.questions?.[0]?.question || first?.name || '判断待ち', kinds: r.pending?.kinds ?? [],
          ...(local ? { requestHash: r.pending?.hash ?? null } : {}), createdAt: r.createdAt, deadline: null,
          relatedFollowups: relatedFor(related, { sessionId: r.id, session: r }) });
      }
    }
    items.sort((a, b) => Number(b.delivery?.state === 'failed') - Number(a.delivery?.state === 'failed')
      || (a.deadline === null ? Infinity : Date.parse(a.deadline)) - (b.deadline === null ? Infinity : Date.parse(b.deadline))
      || Date.parse(b.createdAt) - Date.parse(a.createdAt));
    return { items, audience, monetQueue, fetchedAt: new Date(currentTime).toISOString() };
  }
  const KNOWN = ['agent_archived', 'pending_decision_requires_reply', 'session_busy', 'session_stopped', 'engine_draining', 'delegation_unavailable', 'delegation_busy', 'delegation_failed', 'paseo_unavailable', 'delivery_unconfirmed', 'not_found', 'invalid_target'];
  const TRANSIENT = new Set(['paseo_unavailable', 'engine_draining', 'delegation_unavailable', 'delegation_busy']);
  const failure = (e, decisionId = null) => {
    const raw = e?.code ?? e?.message;
    if (KNOWN.includes(raw)) return raw;
    const safeCode = typeof e?.code === 'string' && /^[a-z0-9_]{1,48}$/i.test(e.code) ? e.code : null;
    report('decision_delivery_unknown_error', { id: decisionId, name: e?.name ?? 'Error', code: safeCode });
    return 'paseo_unavailable';
  };
  async function deliver(record) {
    if (record.delivery.state !== 'pending' || record.delivery.waiting) return record;
    const messageId = record.delivery.messageId;
    let error = null, queued = false, nonRetryable = false;
    inFlightDeliveries.add(messageId);
    try {
      const rawAgent = typeof record.source?.paseoAgentId === 'string' ? record.source.paseoAgentId.trim() : '';
      const sessionsState = isBridgeSessionId(rawAgent) ? readAllSessionsState() : { rows: null, ok: true };
      const target = resolveTarget(record.source, sessionsState.rows, { sessionsOk: sessionsState.ok });
      if (target.unavailable) throw new BridgeError(503, 'paseo_unavailable', 'session store unavailable');
      if (target.invalid) throw new BridgeError(404, 'invalid_target', 'decision target agent id is invalid');
      const targetAgent = target.agentId;
      if (!daemon || !targetAgent) throw new Error('paseo_unavailable');
      const before = await daemon.status(targetAgent);
      if (before.archivedAt) throw new Error('agent_archived');
      if (before.pending?.length) throw new Error('pending_decision_requires_reply');
      const sentAt = now();
      const a = record.answer;
      const who = a.answeredBy === 'monet' ? `Monetが代理回答しました。理由: ${a.reason}`
        : record.overturned ? '社長がMonetの回答を変更しました。こちらを優先してください。' : '社長が判断ボードで選びました。この判断で作業を続けてください。';
      const message = `【判断ボードの回答】${refs?.('decision', record.id) ?? record.ref ?? record.id}「${record.title}」\n選択: ${a.label}${a.note ? `\n補足: ${a.note}` : ''}\n（${who}）`;
      // A Work engine session queues the answer behind its running turn (once per
      // message id) instead of refusing it, so a parent that never idles still
      // gets it at its next turn and the answer leaves the board (2026-11-26).
      const sent = await daemon.send(targetAgent, { text: message, messageId, queue: true, force: false });
      queued = sent?.queued === true;
      const after = queued ? null : await daemon.status(targetAgent);
      if (!queued && (!after || (!after.activeTurn && after.daemonStatus !== 'running' && !(Date.parse(after.updatedAt) > sentAt && Date.parse(after.updatedAt) > Date.parse(before.updatedAt))))) throw new Error('delivery_unconfirmed');
    } catch (e) {
      nonRetryable = e instanceof TypeError || e instanceof ReferenceError;
      error = failure(e, record.id);
    } finally {
      inFlightDeliveries.delete(messageId);
    }
    // `session_busy` (and `engine_draining` during a graceful Work reload) are
    // transient refusals before anything is accepted: wait and deliver cleanly.
    if ((error === 'session_busy' || error === 'engine_draining') && (record.delivery.holds ?? 0) < limits.maxHolds) return store.hold(record.id, messageId);
    const settledError = error === 'session_busy' ? 'delivery_wait_expired' : error;
    const exhausted = Boolean(error) && (nonRetryable || (record.answer?.answeredBy === 'monet' && record.delivery.attempts >= limits.maxHolds));
    const updated = store.settle(record.id, messageId, error ? 'failed' : 'delivered', settledError, { queued, exhausted, retire: GONE.includes(error) });
    sessions?.invalidateSync?.();
    await sync();
    return updated;
  }
  const nextCheck = new Map(), unavailableSince = new Map();
  let delivering;
  // Called at startup and on a timer. One pass at a time; each waiting answer is
  // claimed in the store before its single send, so it is never sent twice.
  async function deliverWaiting() {
    if (delivering) return delivering;
    delivering = (async () => {
      store.requeueBusy();
      store.requeueMonetFailed?.({ maxMs: limits.maxMs, maxHolds: limits.maxHolds });
      const waiting = recordsView().filter((r) => isWaiting(r) && r.delivery.waiting);
      const waitingSessions = waiting.length ? readAllSessionsState() : { rows: null, ok: true };
      for (const key of nextCheck.keys()) if (!waiting.some((r) => r.id === key)) { nextCheck.delete(key); unavailableSince.delete(key); }
      let settled = false;
      for (const r of waiting) {
        const key = r.id, messageId = r.delivery.messageId, waited = now() - Date.parse(r.delivery.waitingSince);
        const fail = (error, opts = {}) => { const claimed = store.release(r.id, messageId); if (claimed) { store.settle(r.id, messageId, 'failed', error, { ...opts, retire: GONE.includes(error) }); settled = true; } };
        if (waited > limits.maxMs) { fail('delivery_wait_expired', { exhausted: true }); continue; }
        if (now() < (nextCheck.get(key) ?? 0)) continue;
        nextCheck.set(key, now() + (waited < limits.fastForMs ? limits.fastMs : limits.slowMs));
        const target = resolveTarget(r.source, waitingSessions.rows, { sessionsOk: waitingSessions.ok });
        if (target.invalid) { fail('invalid_target'); continue; }
        let status;
        try {
          if (target.unavailable) throw new BridgeError(503, 'paseo_unavailable', 'session store unavailable');
          if (!daemon || !target.agentId) throw new Error('paseo_unavailable');
          status = await daemon.status(target.agentId);
          unavailableSince.delete(key);
        } catch (e) {
          const error = failure(e, r.id);
          if (TRANSIENT.has(error)) {
            // A restarting Paseo or draining Work engine is not a lost conversation; a stopped one is.
            if (!unavailableSince.has(key)) unavailableSince.set(key, now());
            if (now() - unavailableSince.get(key) >= limits.unavailableMs) fail(error, { exhausted: true });
          } else fail(error, { exhausted: e instanceof TypeError || e instanceof ReferenceError });
          continue;
        }
        if (status.archivedAt) { fail('agent_archived'); continue; }
        // Asking its own question, or (outside the Work engine, which queues)
        // still working: the answer keeps waiting.
        if (status.pending?.length) continue;
        if (status.engine !== 'laa-work' && (status.activeTurn || !['idle', 'closed', 'error'].includes(status.daemonStatus))) continue;
        const claimed = store.release(r.id, messageId);
        if (!claimed) continue;
        const result = await deliver(claimed);
        if (result.delivery?.state !== 'pending') settled = true;
      }
      if (settled) await sync();
    })().finally(() => { delivering = null; });
    return delivering;
  }
  // The owner's auto-recommend toggle (2026-12-19): answer open owner-board items that
  // carry a single recommended option and are not strict owner-only or guard/high-risk
  // classes. The store re-checks eligibility; anything refused stays on the board.
  async function applyAutoRecommend() {
    if (!autoRecommendState) return { enabled: false, answered: [] };
    if (!autoRecommendEnabled()) return { enabled: false, answered: [] };
    if (applyingAutoRecommend) return applyingAutoRecommend;
    applyingAutoRecommend = (async () => {
      const answered = [];
      for (const r of recordsView()) {
        if (!autoRecommendEligible(r)) continue;
        let result;
        try { result = store.autoRecommend(r.id, AUTO_RECOMMEND_REASON); }
        catch (e) {
          if (e instanceof BridgeError && ['decision_closed', 'decision_expired', 'decision_auto_recommend_ineligible'].includes(e.code)) continue;
          throw e;
        }
        if (result.replayed) continue;
        const updated = await deliver(result.decision);
        emitDecisionEvent('decision.answered', updated);
        answered.push(r.id);
      }
      if (answered.length) { await refreshBadge?.(); sessions?.invalidateSync?.(); }
      return { enabled: true, answered };
    })().finally(() => { applyingAutoRecommend = null; });
    return applyingAutoRecommend;
  }
  return {
    view, hasOpen, hasOpenBlocking, sync, list, deliverWaiting, applyAutoRecommend,
    autoRecommendState: () => (autoRecommendState ? autoRecommendView(autoRecommendState.readView()) : { enabled: false, updatedAt: null }),
    setAutoRecommend: async (enabled) => {
      if (typeof enabled !== 'boolean') throw badRequest('decision_auto_recommend_invalid', 'enabled must be true or false');
      if (!autoRecommendState) return { enabled: false, updatedAt: null, answered: [] };
      const state = autoRecommendState.mutate((s) => {
        if (s.enabled !== enabled) { s.enabled = enabled; s.updatedAt = new Date(now()).toISOString(); }
        return autoRecommendView(s);
      });
      const applied = enabled ? await applyAutoRecommend() : { answered: [] };
      return { ...state, answered: applied.answered };
    },
    get: (id) => {
      const record = store.get(id);
      return withRelated(view(record), relatedContext(), record.source ?? {});
    },
    image: (id, imgId, size) => store.image(id, imgId, size),
    add(body, imageInputs, { author = 'owner' } = {}) {
      // C-5: what an agent files reaches the owner verbatim, so it must read as owner text.
      if (author === 'agent') {
        assertOwnerSurface(body.title, 'title');
        assertOwnerSurface(body.summary, 'summary');
        for (const [i, option] of (Array.isArray(body.options) ? body.options : []).entries()) {
          assertOwnerSurface(option?.label, `options[${i}].label`);
          if (option?.detail) assertOwnerSurface(option.detail, `options[${i}].detail`);
        }
        if (body.source?.name != null) assertOwnerSurface(body.source.name, 'name');
        if (decisionCategory(body?.impact).category === 'owner') {
          assertValidDecisionMediaLinks(body);
          assertNoOwnerCliOr1PasswordDump(body);
        }
      }
      const rawAgent = typeof body.source?.paseoAgentId === 'string' ? body.source.paseoAgentId.trim() : body.source?.paseoAgentId;
      let agent = rawAgent || null;
      const allSessions = sessionStore ? readAllSessions() : [];
      let session = null;
      if (agent) {
        if (typeof agent !== 'string') throw badRequest('decision_invalid', 'agent must be text');
        if (isBridgeSessionId(agent)) {
          // A Bridge session ID (`ses_...`) must map to its real Work agent ID;
          // never store `ses_...` as paseoAgentId or hash it into a fake sessionId.
          const matched = allSessions.find((r) => typeof r.id === 'string' && r.id.toLowerCase() === agent.toLowerCase());
          if (!matched?.delegate?.sessionId) {
            throw badRequest('decision_invalid', `agent "${agent}" is a Bridge session ID with no resolvable Work agent ID`);
          }
          session = matched;
          agent = matched.delegate.sessionId;
        } else if (INVALID_AGENT_ID_RE.test(agent)) {
          throw badRequest('decision_invalid', `agent "${agent}" is not a valid Work agent ID`);
        } else if (/^[0-9a-f]{6,12}$/i.test(agent)) {
          // A short id (the first 8 characters Paseo prints) is resolved to the
          // single full id it names, or delivery later finds no conversation.
          const matchedRows = allSessions.filter((r) => r.delegate?.sessionId?.toLowerCase().startsWith(agent.toLowerCase()));
          const uniqueIds = [...new Set(matchedRows.map((r) => r.delegate.sessionId))];
          if (uniqueIds.length === 1) {
            agent = uniqueIds[0];
            session = matchedRows[0];
          } else if (author === 'agent' && sessionStore != null) {
            throw badRequest('decision_invalid', uniqueIds.length > 1
              ? `agent prefix "${agent}" matches multiple Work sessions; pass the full ID`
              : `agent prefix "${agent}" does not match any known Work session`);
          }
        } else {
          session = allSessions.find((r) => r.delegate?.sessionId === agent) ?? null;
        }
      }
      const added = store.add({ ...body, source: { paseoAgentId: agent, sessionId: session?.id ?? (agent ? daemonSessionID(agent) : (body.source?.sessionId ?? null)), name: body.source?.name ?? session?.name ?? null } }, imageInputs);
      sessions?.invalidateSync?.();
      if (added.decision.category === 'owner') {
        void refreshBadge?.();
        if (immediateSync && notify) void sync().catch(() => {});
      } else if (!added.replayed && added.decision.status === 'open') {
        emitDecisionEvent('decision.opened', added.decision);
      }
      return added;
    },
    withdraw: (id, reason) => {
      const result = view(store.withdraw(id, reason));
      sessions?.invalidateSync?.();
      return result;
    },
    dismiss({ id, deviceId = 'cli', body = {} } = {}) {
      const reason = body?.reason ?? (deviceId === 'cli' ? 'operator_dismissed' : 'owner_dismissed');
      const result = store.dismiss(id, { deviceId, requestId: body?.requestId ?? null, reason });
      if (!result.replayed) {
        sessions?.invalidateSync?.();
        void refreshBadge?.();
      }
      return { decision: view(result.decision), replayed: result.replayed, ownerBadgeCount: ownerBadgeCount(store.all()) };
    },
    escalate(id, { kind, reason } = {}) {
      const result = store.escalate(id, { kind, reason });
      if (!result.replayed) {
        sessions?.invalidateSync?.();
        void refreshBadge?.();
        if (immediateSync && notify) void sync().catch(() => {});
        emitDecisionEvent('decision.escalated', result.decision);
      }
      return { decision: view(result.decision), replayed: result.replayed };
    },
    stats(since) {
      const cutoff = sinceTime(since);
      const currentTime = now();
      const within = (answer) => answer && Date.parse(answer.answeredAt) >= cutoff;
      const counts = {
        answeredByMonet: 0,
        overturnedByOwner: 0,
        ownerOnlyOpen: 0,
        monetOpen: 0,
        ownerAnswered: 0,
        monetOpenOldestAt: null,
        monetOpenStale: 0,
        monetDeliveryFailed: 0,
        escalated: 0,
      };
      let oldestMonetMs = Infinity;
      for (const r of store.all()) {
        if (within(proxyAnswer(r))) counts.answeredByMonet++;
        if (r.answer?.answeredBy !== 'monet' && within(r.answer)) {
          counts.ownerAnswered++;
          if (r.overturned) counts.overturnedByOwner++;
        }
        if (r.escalation && Date.parse(r.escalation.at) >= cutoff) counts.escalated++;
        if (r.status === 'open') {
          if (r.category === 'owner') counts.ownerOnlyOpen++;
          else {
            counts.monetOpen++;
            const createdMs = Date.parse(r.createdAt);
            if (createdMs < oldestMonetMs) {
              oldestMonetMs = createdMs;
              counts.monetOpenOldestAt = r.createdAt;
            }
            if (currentTime - createdMs > MONET_OPEN_STALE_MS) counts.monetOpenStale++;
          }
        } else if (r.status === 'answered' && r.answer?.answeredBy === 'monet' && r.delivery?.state === 'failed') {
          counts.monetDeliveryFailed++;
        }
      }
      return counts;
    },
    monetLog(since) {
      const cutoff = sinceTime(since);
      return store.all().flatMap((r) => {
        const a = proxyAnswer(r);
        return a && Date.parse(a.answeredAt) >= cutoff ? [{ subject: r.title, chosenOption: a.label, reason: a.reason, time: a.answeredAt }] : [];
      }).sort((a, b) => b.time.localeCompare(a.time));
    },
    async answerAsMonet({ id, body, reason }) {
      const result = store.reserveMonet(id, body, reason);
      const updated = result.replayed ? result.decision : await deliver(result.decision);
      if (!result.replayed) emitDecisionEvent('decision.answered', updated);
      return { decision: view(updated), replayed: result.replayed };
    },
    async answer({ id, deviceId, body, retry = false }) {
      const result = store.reserve(id, deviceId, body, retry);
      if (!retry && !result.replayed && result.decision.category === 'owner') void refreshBadge?.();
      const updated = result.replayed ? result.decision : await deliver(result.decision);
      if (!retry && !result.replayed) emitDecisionEvent('decision.answered', updated);
      const decision = view(updated);
      return { decision, ownerBadgeCount: ownerBadgeCount(store.all()) };
    },
  };
}
