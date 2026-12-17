// `laa-bridge followups …`: CLI interface for the All Staff deferred follow-up queue.
//
// Used by Monet when the owner says '〇〇が終わったら△△やってね' in All Staff,
// and by proactive completion watchers (`monet_supervisor.py` / `01a23214`).
// Uses the same durable store (`all-staff-followups.json`), validators, and
// server-side owner-approval lock checks as the HTTP API.

import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { resolveStateDir } from './config.mjs';
import { badRequest, notFound } from './errors.mjs';
import { createProjectStore } from './routes/projects.mjs';
import { changeRequirement } from './routes/project-requirements.mjs';
import { createSessionStore } from './sessions/store.mjs';
import {
  ACTIVE_FOLLOWUP_STATUSES,
  FOLLOWUP_ID,
  FOLLOWUP_STATUSES,
  HISTORY_FOLLOWUP_STATUSES,
  compactFollowupProjection,
  createAllStaffFollowupStore,
  decorateFollowup,
  evaluateReconciliationCoverage,
  syncTargetRequirementFromFollowup,
} from './all-staff-followups.mjs';
import {
  MESSAGE_UID,
  createHermesReplyResolver,
  extractOwnerSpans,
  intakeSinceMs,
  latestAllStaffRowId,
  ownerMessageSha256,
  pendingIntake,
  readAllStaffAssistantRows,
  readAllStaffOwnerMessages,
  resolveHermesRoot,
  splitOwnerItems,
} from './all-staff-intake.mjs';
import { createMonetInbox } from './monet/inbox.mjs';

export const FOLLOWUPS_USAGE = `laa-bridge followups list [--status <csv>] [--all] [--compact] [--session <id>] [--ids <csv>] [--json]
  laa-bridge followups get <fup_id> [--json]
  laa-bridge followups add [--file <json|->] [--title <text> --instruction <text> ...] [--json]
      --summary <text>    --kind <request|question|promise>
      --status <waiting|ready|in_progress|completed_pending_owner>
      --trigger-type <session_completed|project_requirements_completed|all_pending_except|time|manual>
      --condition <text>    --session <id> (repeatable)    --project <prj_id>
      --requirement <req_id> (repeatable)    --after <iso>
      --target-project <prj_id>    --target-requirement <req_id>    --assign <laa-staff>
      --linked-session <id>    --linked-request <id>    --linked-model <name>    --linked-effort <level>
      --completion-summary <text>    --artifact <text> (repeatable)
      --attention <needs_owner|residual|deliverable|none>    --source <owner|monet>    --require-approval (explicit owner order only)
  laa-bridge followups update <fup_id> [--file <json|->] [--title <text>] [--summary <text>] [--instruction <text>]
      [--status <waiting|ready|in_progress|triggered|completed_pending_owner|cancelled>] [--condition <text>]
      [--target-project <prj_id>] [--target-requirement <req_id>] [--assign <laa-staff>]
      [--linked-session <id>] [--linked-request <id>] [--linked-model <name>] [--linked-effort <level>]
      [--attention <needs_owner|residual|deliverable|none>] [--require-approval] [--json]
  laa-bridge followups reply <fup_id> (--note-key <key> | --reply-uid <uid> | --turn) [--json]
  laa-bridge followups report-done <fup_id> --summary <text> (--quiet | --reply-key <key> | --reply-uid <uid> | --reply-turn)
      [--attention <needs_owner|residual|deliverable|none>] [--check "<n>=<evidence>" ...] [--artifact <text> ...] [--linked-session <id>] [--linked-request <id>]
      [--surface-proof <json> ...] [--anti-recurrence-rule <text>] [--regression-test <text>] [--independent-verified-by <id>] [--json]
      (every verbatim owner item still needs its own --check; use --quiet for routine request completions without an All Staff chat post; questions/promises require a chat reply)
  laa-bridge followups debt [--due] [--json]
  laa-bridge followups sweep [--json]
  laa-bridge followups link-projects [--json]   (backfill unlinked active request follow-ups into Projects)
  laa-bridge followups intake pending [--min-age <seconds>] [--since <iso>] [--json]
  laa-bridge followups intake baseline --since <iso> [--json]   (messages before it are not surfaced again)
  laa-bridge followups intake show <message_uid> [--json]
  laa-bridge followups intake record <message_uid> (--item "<n>=new[:<title>]" | --item "<n>=link:<fup_id>" | --item "<n>=answer" | --item "<n>=ask[:<title>]" | --item "<n>=none:<reason>") ...
      [--none <reason>] [--status <waiting|ready|in_progress>] [--linked-session <id>] [--json]
  laa-bridge followups intake reconcile <message_uid> --file <json|-> [--expected-revision <n>] [--json]
  laa-bridge followups confirm <fup_id> --owner-confirmed [--json]
  laa-bridge followups reopen <fup_id> [--note <text>] --owner-confirmed [--json]
  laa-bridge followups complete <fup_id> [--summary <text>] (--quiet | --reply-key <key> | --reply-uid <uid> | --reply-turn) [--attention <needs_owner|residual|deliverable|none>] [--artifact <text> ...] [--owner-confirmed] [--json]
  laa-bridge followups cancel <fup_id> [--json]
  laa-bridge followups delete <fup_id> [--json]
  laa-bridge followups trigger <fup_id> [--reason <text>] [--json]
  laa-bridge followups evaluate [--completed-session <id> ...] [--awaiting-review] [--json]`;

const MAX_INPUT = 65_536;
const BOOLEAN_FLAGS = new Set([
  'json',
  'all',
  'compact',
  'due',
  'turn',
  'reply-turn',
  'quiet',
  'require-approval',
  'help',
  'awaiting-review',
  'owner-confirmed',
]);
const REPEATED_FLAGS = new Set(['session', 'requirement', 'completed-session', 'artifact', 'item', 'check', 'surface-proof']);

function parseSurfaceProofFlags(values) {
  if (!Array.isArray(values) || values.length === 0) return null;
  const out = [];
  for (const raw of values) {
    let parsed;
    try {
      parsed = JSON.parse(String(raw));
    } catch {
      throw badRequest('payload_invalid', '--surface-proof must be valid JSON object or array');
    }
    if (Array.isArray(parsed)) {
      for (const entry of parsed) {
        if (!entry || typeof entry !== 'object' || Array.isArray(entry)) {
          throw badRequest('payload_invalid', '--surface-proof array entries must be objects');
        }
        out.push(entry);
      }
    } else if (parsed && typeof parsed === 'object') {
      out.push(parsed);
    } else {
      throw badRequest('payload_invalid', '--surface-proof must be a JSON object or array');
    }
  }
  return out.length ? out : null;
}

// "--check 2=commit abc on master" -> { index: 2, evidence: 'commit abc on master' }
export function parseItemChecks(values) {
  return (values ?? []).map((raw) => {
    const match = /^\s*(\d{1,2})\s*[=:]\s*([\s\S]+)$/.exec(String(raw));
    if (!match) throw badRequest('payload_invalid', `--check expects "<item number>=<evidence>": ${String(raw).slice(0, 40)}`);
    return { index: Number(match[1]), evidence: match[2] };
  });
}

// "--item 1=new:Title" | "--item 2=link:fup_..." | "--item 3=answer" | "--item 4=ask[:Title]" | "--item 5=none:reason"
export function parseIntakeItems(values) {
  return (values ?? []).map((raw) => {
    const match = /^\s*(\d{1,2})\s*=\s*(new|link|none|answer|ask)(?::([\s\S]*))?$/.exec(String(raw));
    if (!match) {
      throw badRequest(
        'payload_invalid',
        `--item expects "<n>=new[:title]", "<n>=link:<fup_id>", "<n>=answer", "<n>=ask[:title]" or "<n>=none:<reason>": ${String(raw).slice(0, 40)}`,
      );
    }
    const [, index, action, rest] = match;
    const value = rest?.trim() || undefined;
    if (action === 'new' || action === 'ask') return { index: Number(index), action, title: value };
    if (action === 'link') return { index: Number(index), action, followupId: value };
    if (action === 'answer') return { index: Number(index), action };
    return { index: Number(index), action, reason: value };
  });
}

function parseFollowupArgs(argv) {
  const positional = [];
  const flags = {};
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === '-h' || arg === '--help') {
      flags.help = true;
      continue;
    }
    if (arg.startsWith('--')) {
      const name = arg.slice(2);
      if (BOOLEAN_FLAGS.has(name)) {
        flags[name] = true;
        continue;
      }
      const value = argv[i + 1];
      if (value === undefined || value.startsWith('--')) {
        throw badRequest('followup_operation_invalid', `missing value for --${name}`);
      }
      if (REPEATED_FLAGS.has(name)) {
        flags[name] = [...(flags[name] ?? []), value];
      } else {
        flags[name] = value;
      }
      i += 1;
      continue;
    }
    positional.push(arg);
  }
  return { positional, flags };
}

async function readStdin() {
  const chunks = [];
  let bytes = 0;
  for await (const chunk of process.stdin) {
    bytes += chunk.length;
    if (bytes > MAX_INPUT) throw badRequest('input_oversize', 'input exceeds 64 KiB');
    chunks.push(chunk);
  }
  return Buffer.concat(chunks);
}

async function readObject(path, stdin) {
  let raw;
  if (path === '-') raw = await stdin();
  else {
    try { raw = readFileSync(path); } catch { throw badRequest('input_unreadable', 'the input file cannot be read'); }
    if (raw.length > MAX_INPUT) throw badRequest('input_oversize', 'input exceeds 64 KiB');
  }
  try {
    const value = JSON.parse(raw);
    if (value && typeof value === 'object' && !Array.isArray(value)) return value;
  } catch { /* Never echo input. */ }
  throw badRequest('payload_invalid', 'expected a JSON object');
}

function readProjectsContext(stateDir) {
  const projectStore = createProjectStore({ file: join(stateDir, 'projects.json') });
  return {
    projectsById: new Map(projectStore.list().map((p) => [p.id, p])),
    sessionsById: new Map(),
  };
}

function readContext(stateDir) {
  const projectStore = createProjectStore({ file: join(stateDir, 'projects.json') });
  const sessionStore = createSessionStore({ file: join(stateDir, 'sessions.json') });
  return {
    projectsById: new Map(projectStore.list().map((p) => [p.id, p])),
    sessionsById: new Map(sessionStore.all().map((s) => [s.id, s])),
  };
}

function buildReplyFlagSpec(flags, latestRowId) {
  const hasKey = typeof flags['reply-key'] === 'string' && flags['reply-key'].trim().length > 0;
  const hasUid = typeof flags['reply-uid'] === 'string' && flags['reply-uid'].trim().length > 0;
  const hasTurn = flags['reply-turn'] === true;
  if (!hasKey && !hasUid && !hasTurn) return null;
  if (hasTurn) return { turn: true, afterRowId: latestRowId() };
  return {
    noteKey: hasKey ? flags['reply-key'].trim() : null,
    messageUid: hasUid ? flags['reply-uid'].trim() : null,
  };
}

function printOk(data, json, out) {
  if (json) {
    out(`${JSON.stringify({ ok: true, data })}\n`);
    return 0;
  }
  if (Array.isArray(data.items)) {
    if (data.items.length === 0) {
      out('No follow-up items.\n');
      return 0;
    }
    for (const item of data.items) {
      const lockMark = item.ownerApprovalBlocked ? ' [LOCKED]' : '';
      out(`${item.id}  [${item.status}]${lockMark}  ${item.title}\n`);
      out(`  condition: ${item.trigger?.conditionText ?? '-'}\n`);
      out(`  next:      ${item.instruction.replace(/\s+/g, ' ').slice(0, 120)}\n`);
    }
    return 0;
  }
  if (data.item) {
    const item = data.item;
    const lockMark = item.ownerApprovalBlocked ? ' [LOCKED]' : '';
    out(`${item.id}  [${item.status}]${lockMark}  ${item.title}\n`);
    return 0;
  }
  out(`${JSON.stringify(data)}\n`);
  return 0;
}

function printErr(error, json, out, errOut) {
  const known = Boolean(error?.status);
  if (json) {
    out(`${JSON.stringify({
      ok: false,
      error: known ? error.code : 'followup_unavailable',
      ...(known ? { status: error.status, message: error.message } : { message: error?.message ?? 'error' }),
      ...(known && error.details ? { details: error.details } : {}),
    })}\n`);
  } else {
    errOut(`laa-bridge followups: ${error?.message ?? 'error'}\n`);
  }
  return error?.status === 404 ? 3 : error?.status === 403 ? 4 : error?.status === 409 ? 5 : 1;
}

function clipUtf8Bytes(value, maxBytes) {
  const cleaned = String(value ?? '').replace(/\0/g, '').trim();
  if (!cleaned) return '';
  if (Buffer.byteLength(cleaned) <= maxBytes) return cleaned;
  const ellipsis = '…';
  const budget = Math.max(1, maxBytes - Buffer.byteLength(ellipsis));
  let out = '';
  let used = 0;
  for (const ch of cleaned) {
    const b = Buffer.byteLength(ch);
    if (used + b > budget) break;
    out += ch;
    used += b;
  }
  return `${out.trimEnd()}${ellipsis}`;
}

function pickProjectForFollowup(activeProjects, text) {
  const s = String(text ?? '');
  const rules = [
    [/Hortensia|アプリ|タブ|チャット|通話|ウィジェット|TestFlight|Liquid Glass/i, 'Hortensia'],
    [/Studio|Astrantia|動画|PR動画|アニメ|3D|インスピ|デザイン|画像生成/i, 'Studio'],
    [/Gazania|Trading|トレード|XAUUSD|MT5/i, 'Trading'],
    [/Journal|Triteleia|日誌/i, 'Journal'],
    [/Console|Alstroemeria|コンソール/i, 'Console'],
    [/Campanula|キーボード/i, 'Campanula'],
    [/iPhone|iPad|MacBook|端末操作/i, '端末操作'],
    [/スキル|skill/i, '共通スキル'],
    [/Magnolia/i, 'Magnolia'],
    [/ハーネス|Harness|Hermes|Colab|Ultra|Gemini|Cloudflare|定期|Session|判断ボード|mekiki/i, 'ハーネス'],
  ];
  for (const [re, name] of rules) {
    if (re.test(s)) {
      const hit = activeProjects.find((p) => p.name === name);
      if (hit) return hit;
    }
  }
  return activeProjects.find((p) => p.name === 'ハーネス')
    ?? activeProjects.find((p) => p.id === 'prj_000000000000')
    ?? activeProjects[0];
}

// 2026-12-10 owner directive: unify all All Staff owner requests directly into Projects
// (依頼一覧 retired from UI; Projects is the single source of truth).
// Per-item error isolation ensures a single failing project never aborts durable intake records.
export function linkFollowupsToProjects({
  items,
  store,
  stateDir,
  lightContext,
  getLightContext,
  now,
  errOut = () => {},
}) {
  const projectLinks = [];
  const projectLinkErrors = [];
  const skippedWithdrawn = [];
  const activeProjects = [...(lightContext?.projectsById?.values?.() ?? [])].filter((p) => p && !p.archivedAt);
  if (activeProjects.length === 0) return { projectLinks, projectLinkErrors, skippedWithdrawn };

  const intakeProjectStore = createProjectStore({ file: join(stateDir, 'projects.json'), now });
  const hasAnyLinkedSession = items.some((it) => it && it.kind === 'request' && !it.target?.projectId
    && Boolean(it.linkedSessionId || it.work?.sessionId || (Array.isArray(it.linkedSessionIds) && it.linkedSessionIds.length)));
  let sessionsById = lightContext?.sessionsById ?? new Map();
  let sessionsByDelegate = null;
  if (hasAnyLinkedSession && sessionsById.size === 0) {
    try {
      const sStore = createSessionStore({ file: join(stateDir, 'sessions.json'), now });
      const rows = sStore.all();
      sessionsById = new Map(rows.map((s) => [s.id, s]));
    } catch { /* Best-effort session resolution; projects still link cleanly. */ }
  }
  const resolveSessionForProject = (rawId, projectId) => {
    if (typeof rawId !== 'string' || !rawId.trim()) return null;
    const direct = sessionsById.get(rawId);
    if (direct && direct.projectId === projectId) return direct.id;
    if (!sessionsByDelegate) {
      sessionsByDelegate = new Map();
      for (const row of sessionsById.values()) {
        const did = typeof row?.delegate?.sessionId === 'string' ? row.delegate.sessionId.trim().toLowerCase() : '';
        if (did) sessionsByDelegate.set(did, row);
      }
    }
    const viaDelegate = sessionsByDelegate.get(rawId.trim().toLowerCase());
    return viaDelegate && viaDelegate.projectId === projectId ? viaDelegate.id : null;
  };
  const isoNow = new Date(now()).toISOString();

  for (const item of items) {
    if (!item || item.kind !== 'request' || item.target?.projectId) continue;
    const rawTitle = String(item.title ?? item.instruction ?? '').trim();
    const rawInstr = String(item.instruction ?? item.title ?? '').trim() || rawTitle;
    if (!rawTitle) continue;
    const targetProj = pickProjectForFollowup(activeProjects, `${rawTitle} ${rawInstr}`);
    if (!targetProj) continue;
    const ownerRef = item.ownerItems?.[0];
    const reqKey = ownerRef ? `allstaff:${ownerRef.messageUid}:${ownerRef.itemIndex}` : `allstaff:${item.id}`;

    let linkedReqId = null;
    let withdrawnReqId = null;
    try {
      intakeProjectStore.mutate((all) => {
        const proj = all?.[targetProj.id];
        if (!proj) return;
        proj.requirements ??= [];
        // Check RAW requirements (including withdrawn) so an owner-withdrawn requestId is never resurrected.
        const rawMatch = proj.requirements.find((r) => r && r.requestId === reqKey);
        if (rawMatch) {
          if (rawMatch.withdrawnAt) {
            withdrawnReqId = rawMatch.id;
          } else {
            linkedReqId = rawMatch.id;
          }
          return;
        }
        const approvalPending = item.requiresOwnerApproval === true && item.ownerApprovalState !== 'approved' && !item.confirmation;
        const linkedSid = resolveSessionForProject(item.work?.sessionId, targetProj.id)
          ?? resolveSessionForProject(item.linkedSessionId, targetProj.id);
        const reqStatus = !approvalPending && item.status === 'in_progress' ? 'in_progress' : 'not_started';
        const body = {
          title: clipUtf8Bytes(rawTitle, 600),
          details: clipUtf8Bytes(rawInstr, 8192),
          source: 'owner',
          status: reqStatus,
          requestId: reqKey,
          sessionIds: !approvalPending && linkedSid ? [linkedSid] : [],
          acceptance: [{ id: 'ac_1', text: clipUtf8Bytes(rawInstr, 300), status: 'open', origin: 'owner' }],
          reason: 'All Staff 社長依頼を Projects へ自動登録',
          ...(item.defectLoop ? {
            defectLoop: {
              ...item.defectLoop,
              ...(typeof item.defectLoop.originalOwnerQuote === 'string'
                ? { originalOwnerQuote: clipUtf8Bytes(item.defectLoop.originalOwnerQuote, 1000) }
                : {}),
            },
          } : {}),
          ...(approvalPending ? {
            requiresOwnerApproval: true,
            ownerApprovalState: 'pending',
            ...(item.approvalReason ? { approvalReason: clipUtf8Bytes(item.approvalReason, 600) } : {}),
          } : {}),
        };
        const beforeLen = proj.requirements.length;
        changeRequirement(proj, {
          action: 'add',
          body,
          iso: isoNow,
          belongs: (sid) => sessionsById.get(sid)?.projectId === targetProj.id,
          author: 'monet',
        });
        const added = proj.requirements.length > beforeLen ? proj.requirements.at(-1) : null;
        if (added) {
          proj.version = (proj.version ?? 1) + 1;
          proj.updatedAt = isoNow;
          linkedReqId = added.id;
        }
      });
    } catch (error) {
      const code = error?.code ?? 'project_link_failed';
      const message = error?.message ?? String(error);
      projectLinkErrors.push({ followupId: item.id, projectId: targetProj.id, code, message });
      errOut(`[followups] project link failed (${item.id} -> ${targetProj.id}): ${code}: ${message}\n`);
      continue;
    }

    if (withdrawnReqId) {
      skippedWithdrawn.push({ followupId: item.id, projectId: targetProj.id, requirementId: withdrawnReqId, requestId: reqKey });
      continue;
    }

    if (linkedReqId) {
      try {
        store.update(item.id, { target: { projectId: targetProj.id, requirementId: linkedReqId } }, {
          callerKind: 'monet',
          projectsById: getLightContext().projectsById,
        });
        projectLinks.push({ followupId: item.id, projectId: targetProj.id, requirementId: linkedReqId });
      } catch (error) {
        const code = error?.code ?? 'followup_backlink_failed';
        const message = error?.message ?? String(error);
        projectLinkErrors.push({ followupId: item.id, projectId: targetProj.id, requirementId: linkedReqId, code, message });
        errOut(`[followups] back-link failed (${item.id} -> ${targetProj.id}/${linkedReqId}): ${code}: ${message}\n`);
      }
    }
  }
  return { projectLinks, projectLinkErrors, skippedWithdrawn };
}

export async function followupsCommand(
  rawArgv,
  {
    stateDir = resolveStateDir(),
    now = () => Date.now(),
    stdin = readStdin,
    hermesRoot = resolveHermesRoot(),
    replyResolver = null,
    latestRowId = null,
    sweepInputs = null,
    out = (text) => process.stdout.write(text),
    errOut = (text) => process.stderr.write(text),
  } = {},
) {
  let json = rawArgv.includes('--json');
  try {
    const { positional, flags } = parseFollowupArgs(rawArgv);
    json = flags.json === true;
    const [sub, target] = positional;
    if (flags.help || !sub || sub === 'help') {
      out(`${FOLLOWUPS_USAGE}\n`);
      return 0;
    }

    const effectiveReplyResolver = replyResolver ?? createHermesReplyResolver({ root: hermesRoot });
    const effectiveLatestRowId = latestRowId ?? (() => latestAllStaffRowId({ root: hermesRoot }));
    const store = createAllStaffFollowupStore({
      file: join(stateDir, 'all-staff-followups.json'),
      now,
      replyResolver: effectiveReplyResolver,
    });
    // L3 latency optimization: skip parsing the multi-MB sessions.json for reply|debt|intake|list --compact.
    let cachedContext = null;
    const getContext = () => {
      if (!cachedContext) cachedContext = { ...readContext(stateDir), intake: store.intakeState().intake };
      return cachedContext;
    };
    const getLightContext = () => ({ ...readProjectsContext(stateDir), intake: store.intakeState().intake });
    const syncRequirement = (item, callerKind = 'monet') => {
      if (!item?.target?.projectId || !item?.target?.requirementId) return;
      const projectStore = createProjectStore({ file: join(stateDir, 'projects.json'), now });
      const hasLinked = Boolean(item.linkedSessionId || item.work?.sessionId || (Array.isArray(item.linkedSessionIds) && item.linkedSessionIds.length));
      const sessionStore = hasLinked ? createSessionStore({ file: join(stateDir, 'sessions.json'), now }) : null;
      const res = syncTargetRequirementFromFollowup(item, { projectStore, sessionStore, callerKind, now });
      if (res.synced) cachedContext = null;
    };

    switch (sub) {
      case 'list': {
        let statuses = null;
        if (flags.status) {
          statuses = new Set();
          for (const part of flags.status.split(',')) {
            const clean = part.trim();
            if (!clean) continue;
            if (!FOLLOWUP_STATUSES.includes(clean)) throw badRequest('payload_invalid', `invalid status: ${clean}`);
            statuses.add(clean);
          }
        }
        let idSet = null;
        if (flags.ids) {
          idSet = new Set();
          for (const part of String(flags.ids).split(',')) {
            const clean = part.trim();
            if (!clean) continue;
            if (!FOLLOWUP_ID.test(clean)) throw badRequest('payload_invalid', `invalid follow-up id: ${clean}`);
            idSet.add(clean);
          }
        }
        const sessionFilter = Array.isArray(flags.session) && flags.session.length ? flags.session[0] : null;
        const all = store.all();
        const counts = store.counts();
        let filtered = statuses
          ? all.filter((item) => statuses.has(item.status))
          : flags.all ? all : all.filter((item) => ACTIVE_FOLLOWUP_STATUSES.includes(item.status));
        if (idSet) filtered = filtered.filter((item) => idSet.has(item.id));
        if (sessionFilter) {
          filtered = filtered.filter((item) => item.linkedSessionId === sessionFilter
            || (Array.isArray(item.linkedSessionIds) && item.linkedSessionIds.includes(sessionFilter)));
        }
        const items = flags.compact
          ? filtered.map(compactFollowupProjection)
          : filtered.map((item) => decorateFollowup(item, getContext()));
        return printOk({ items, counts }, json, out);
      }

      case 'get': {
        if (!FOLLOWUP_ID.test(target ?? '')) throw notFound('follow-up item not found');
        const item = store.get(target);
        if (!item) throw notFound('follow-up item not found');
        return printOk({ item: decorateFollowup(item, getContext()) }, json, out);
      }

      case 'add': {
        let body;
        if (flags.file !== undefined) {
          body = await readObject(flags.file, stdin);
        } else {
          const trigger = {
            type: flags['trigger-type'] ?? 'manual',
            ...(flags.session ? { sessionIds: flags.session } : {}),
            ...(flags.project ? { projectId: flags.project } : {}),
            ...(flags.requirement ? { requirementIds: flags.requirement } : {}),
            ...(flags.after ? { afterAt: flags.after } : {}),
            ...(flags.condition ? { conditionText: flags.condition } : {}),
          };
          const targetObj = {
            ...(flags['target-project'] ? { projectId: flags['target-project'] } : {}),
            ...(flags['target-requirement'] ? { requirementId: flags['target-requirement'] } : {}),
            ...(flags.assign ? { assignTo: flags.assign } : {}),
          };
          body = {
            title: flags.title,
            ...(flags.summary ? { summary: flags.summary } : {}),
            ...(flags.kind ? { kind: flags.kind } : {}),
            instruction: flags.instruction,
            source: flags.source ?? 'monet',
            ...(flags.status ? { status: flags.status } : {}),
            trigger,
            target: targetObj,
            ...(flags['linked-session'] ? { linkedSessionId: flags['linked-session'] } : {}),
            ...(flags['linked-request'] ? { linkedRequestId: flags['linked-request'] } : {}),
            ...(flags['linked-model'] ? { linkedModel: flags['linked-model'] } : {}),
            ...(flags['linked-effort'] ? { linkedEffort: flags['linked-effort'] } : {}),
            ...(flags['completion-summary'] ? { completionSummary: flags['completion-summary'] } : {}),
            ...(flags.artifact ? { verifiedArtifacts: flags.artifact } : {}),
            ...(flags.attention ? { attentionLevel: flags.attention } : {}),
            ...(flags['require-approval'] ? { requiresOwnerApproval: true } : {}),
          };
        }
        const context = getContext();
        const created = store.create(body, { defaultSource: 'monet', callerKind: 'monet', projectsById: context.projectsById });
        syncRequirement(created, 'monet');
        return printOk({ item: decorateFollowup(created, getContext()) }, json, out);
      }

      case 'update': {
        if (!FOLLOWUP_ID.test(target ?? '')) throw notFound('follow-up item not found');
        let patch;
        if (flags.file !== undefined) {
          patch = await readObject(flags.file, stdin);
        } else {
          patch = {};
          if (flags.title !== undefined) patch.title = flags.title;
          if (flags.summary !== undefined) patch.summary = flags.summary;
          if (flags.instruction !== undefined) patch.instruction = flags.instruction;
          if (flags.status !== undefined) patch.status = flags.status;
          if (flags['linked-session'] !== undefined) patch.linkedSessionId = flags['linked-session'];
          if (flags['linked-request'] !== undefined) patch.linkedRequestId = flags['linked-request'];
          if (flags['linked-model'] !== undefined) patch.linkedModel = flags['linked-model'];
          if (flags['linked-effort'] !== undefined) patch.linkedEffort = flags['linked-effort'];
          if (flags['completion-summary'] !== undefined) patch.completionSummary = flags['completion-summary'];
          if (flags.artifact !== undefined) patch.verifiedArtifacts = flags.artifact;
          if (flags.attention !== undefined) patch.attentionLevel = flags.attention;
          if (flags['require-approval']) patch.requiresOwnerApproval = true;
          if (flags['target-project'] !== undefined || flags['target-requirement'] !== undefined || flags.assign !== undefined) {
            const existing = store.get(target);
            if (!existing) throw notFound('follow-up item not found');
            patch.target = {
              ...(existing.target ?? {}),
              ...(flags['target-project'] !== undefined ? { projectId: flags['target-project'] } : {}),
              ...(flags['target-requirement'] !== undefined ? { requirementId: flags['target-requirement'] } : {}),
              ...(flags.assign !== undefined ? { assignTo: flags.assign } : {}),
            };
          }
          if (flags.condition !== undefined || flags['trigger-type'] !== undefined || flags.session || flags.project || flags.requirement || flags.after) {
            const existing = store.get(target);
            if (!existing) throw notFound('follow-up item not found');
            patch.trigger = {
              ...existing.trigger,
              ...(flags['trigger-type'] ? { type: flags['trigger-type'] } : {}),
              ...(flags.session ? { sessionIds: flags.session } : {}),
              ...(flags.project ? { projectId: flags.project } : {}),
              ...(flags.requirement ? { requirementIds: flags.requirement } : {}),
              ...(flags.after ? { afterAt: flags.after } : {}),
              ...(flags.condition ? { conditionText: flags.condition } : {}),
            };
          }
        }
        const context = getContext();
        // CLI mutations from Monet/automation cannot clear owner-approval locks or self-confirm final completion.
        const updated = store.update(target, patch, { callerKind: 'monet', projectsById: context.projectsById });
        syncRequirement(updated, 'monet');
        return printOk({ item: decorateFollowup(updated, getContext()) }, json, out);
      }

      case 'reply': {
        if (!FOLLOWUP_ID.test(target ?? '')) throw notFound('follow-up item not found');
        const turn = flags.turn === true;
        const noteKey = flags['note-key'] ?? flags['reply-key'] ?? null;
        const messageUid = flags['reply-uid'] ?? null;
        if (!turn && !noteKey && !messageUid) {
          throw badRequest('payload_invalid', 'reply requires --note-key <key>, --reply-uid <uid>, or --turn');
        }
        const updated = store.recordReply(target, {
          noteKey,
          messageUid,
          turn,
          afterRowId: turn ? effectiveLatestRowId() : null,
          callerKind: 'monet',
        });
        return printOk({ item: decorateFollowup(updated, { projectsById: new Map(), sessionsById: new Map() }) }, json, out);
      }

      case 'report-done': {
        if (!FOLLOWUP_ID.test(target ?? '')) throw notFound('follow-up item not found');
        const summary = flags.summary ?? flags['completion-summary'];
        const replySpec = buildReplyFlagSpec(flags, effectiveLatestRowId);
        const lightContext = getLightContext();
        const updated = store.reportDone(target, {
          completionSummary: summary,
          verifiedArtifacts: flags.artifact,
          linkedSessionId: flags['linked-session'],
          linkedRequestId: flags['linked-request'],
          itemChecks: parseItemChecks(flags.check),
          reply: replySpec,
          quiet: flags.quiet === true,
          ...(flags.attention !== undefined ? { attentionLevel: flags.attention } : {}),
          ...(flags['surface-proof'] ? { surfaceProof: parseSurfaceProofFlags(flags['surface-proof']) } : {}),
          ...(flags['anti-recurrence-rule'] !== undefined ? { antiRecurrenceRule: flags['anti-recurrence-rule'] } : {}),
          ...(flags['regression-test'] !== undefined ? { regressionTest: flags['regression-test'] } : {}),
          ...(flags['independent-verified-by'] !== undefined ? { independentVerifiedBy: flags['independent-verified-by'] } : {}),
          callerKind: 'monet',
          projectsById: lightContext.projectsById,
        });
        syncRequirement(updated, 'monet');
        return printOk({ item: decorateFollowup(updated, getLightContext()) }, json, out);
      }

      case 'debt': {
        const result = store.debt({ dueOnly: flags.due === true });
        if (json) return printOk(result, true, out);
        if (result.entries.length === 0) {
          out(flags.due ? 'No due report debt.\n' : 'No report debt.\n');
          return 0;
        }
        for (const entry of result.entries) {
          out(`[${entry.class}]${entry.due ? ' [DUE]' : ''}  ${entry.followupId}  ${entry.title}  (since ${entry.sinceAt ?? entry.since ?? '-'})\n`);
        }
        return 0;
      }

      case 'sweep': {
        const nowMs = now();
        let inputs;
        if (typeof sweepInputs === 'function') {
          inputs = await sweepInputs({ nowMs, stateDir, hermesRoot });
        } else {
          const { intakeSince } = store.intakeState();
          const sinceMs = intakeSinceMs({ intakeSince }, nowMs);
          const ownerMessages = await readAllStaffOwnerMessages({ root: hermesRoot, sinceMs });
          const assistantRows = await readAllStaffAssistantRows({ root: hermesRoot, sinceMs });
          const inbox = createMonetInbox({ dir: stateDir, now });
          const inboxEvents = inbox.list({ limit: 500 });
          const context = getContext();
          inputs = {
            ownerMessages,
            assistantRows,
            inboxEvents,
            sessionsById: context.sessionsById,
            projectsById: context.projectsById,
            nowMs,
          };
        }
        const result = store.sweep(inputs);
        return printOk(result, json, out);
      }

      case 'confirm': {
        if (!FOLLOWUP_ID.test(target ?? '')) throw notFound('follow-up item not found');
        const callerKind = flags['owner-confirmed'] ? 'owner' : 'monet';
        const updated = store.confirm(target, {
          callerKind,
          confirmedBy: 'owner-cli',
        });
        syncRequirement(updated, callerKind);
        return printOk({ item: decorateFollowup(updated, getLightContext()) }, json, out);
      }

      case 'reopen': {
        if (!FOLLOWUP_ID.test(target ?? '')) throw notFound('follow-up item not found');
        const callerKind = flags['owner-confirmed'] ? 'owner' : 'monet';
        const result = store.reopen(target, {
          note: flags.note ?? null,
          status: flags.status ?? 'in_progress',
          callerKind,
        });
        syncRequirement(result.item, callerKind);
        return printOk({
          item: decorateFollowup(result.item, getLightContext()),
          handoffMessage: result.handoffMessage,
        }, json, out);
      }

      case 'complete': {
        if (!FOLLOWUP_ID.test(target ?? '')) throw notFound('follow-up item not found');
        if (flags['owner-confirmed']) {
          const updated = store.confirm(target, { callerKind: 'owner', confirmedBy: 'owner-cli' });
          syncRequirement(updated, 'owner');
          return printOk({ item: decorateFollowup(updated, getLightContext()) }, json, out);
        }
        const summary = flags.summary ?? flags['completion-summary'] ?? '対応・実物確認を完了しました。最終確認をお願いします。';
        const replySpec = buildReplyFlagSpec(flags, effectiveLatestRowId);
        const lightContext = getLightContext();
        const updated = store.reportDone(target, {
          completionSummary: summary,
          verifiedArtifacts: flags.artifact,
          linkedSessionId: flags['linked-session'],
          linkedRequestId: flags['linked-request'],
          itemChecks: parseItemChecks(flags.check),
          reply: replySpec,
          quiet: flags.quiet === true,
          ...(flags.attention !== undefined ? { attentionLevel: flags.attention } : {}),
          ...(flags['surface-proof'] ? { surfaceProof: parseSurfaceProofFlags(flags['surface-proof']) } : {}),
          ...(flags['anti-recurrence-rule'] !== undefined ? { antiRecurrenceRule: flags['anti-recurrence-rule'] } : {}),
          ...(flags['regression-test'] !== undefined ? { regressionTest: flags['regression-test'] } : {}),
          ...(flags['independent-verified-by'] !== undefined ? { independentVerifiedBy: flags['independent-verified-by'] } : {}),
          callerKind: 'monet',
          projectsById: lightContext.projectsById,
        });
        syncRequirement(updated, 'monet');
        return printOk({ item: decorateFollowup(updated, getLightContext()) }, json, out);
      }

      case 'intake': {
        const op = target;
        const uid = positional[2];
        const nowMs = now();
        if (flags.since !== undefined && !Number.isFinite(Date.parse(flags.since))) {
          throw badRequest('payload_invalid', '--since must be an ISO timestamp');
        }
        if (op === 'baseline') {
          if (flags.since === undefined) throw badRequest('payload_invalid', '--since <iso> is required');
          const value = new Date(Date.parse(flags.since)).toISOString();
          store.mutate((doc) => { doc.intakeSince = value; });
          return printOk({ intakeSince: value }, json, out);
        }
        const { intake, intakeSince } = store.intakeState();
        const sinceMs = intakeSinceMs({ intakeSince: flags.since ?? intakeSince }, nowMs);
        const messages = await readAllStaffOwnerMessages({ root: hermesRoot, sinceMs });
        if (op === 'pending') {
          const minAgeMs = flags['min-age'] !== undefined ? Math.max(0, Number(flags['min-age']) * 1000 || 0) : 0;
          const pending = pendingIntake(messages, intake)
            .filter((message) => nowMs - Date.parse(message.receivedAt) >= minAgeMs);
          if (json) return printOk({ pending, count: pending.length, since: new Date(sinceMs).toISOString() }, true, out);
          if (pending.length === 0) {
            out('No owner messages are waiting for intake.\n');
            return 0;
          }
          for (const message of pending) {
            out(`${message.uid}  ${message.receivedAt}${message.steer ? '  (sent during a running turn)' : ''}  ${message.items.length} item(s)\n`);
            for (const item of message.items) out(`  ${item.index}. ${item.text.replace(/\s+/g, ' ').slice(0, 160)}\n`);
          }
          return 0;
        }
        if (!MESSAGE_UID.test(uid ?? '')) throw badRequest('payload_invalid', 'a 32-hex Hermes message uid is required');
        const message = messages.find((row) => row.uid === uid);
        if (op === 'show') {
          if (!message && !intake[uid]) throw notFound('no All Staff owner message with that uid in the intake window');
          const record = intake[uid] ?? null;
          const verbatim = message?.text ?? record?.text ?? '';
          const spans = extractOwnerSpans(verbatim);
          const lightContext = getLightContext();
          const reconciliation = record?.reconciliation ?? null;
          const coverage = reconciliation
            ? evaluateReconciliationCoverage(reconciliation, lightContext.projectsById)
            : null;
          return printOk({
            sha256: ownerMessageSha256(verbatim),
            spanCount: spans.length,
            spans,
            message: message ? { ...message, items: splitOwnerItems(message.text) } : null,
            record,
            reconciliation,
            coverage,
          }, true, out);
        }
        if (op === 'reconcile') {
          if (flags.file === undefined) {
            throw badRequest('payload_invalid', 'intake reconcile requires --file <json|->');
          }
          const payload = await readObject(flags.file, stdin);
          let expectedRevision = payload.expectedRevision;
          if (flags['expected-revision'] !== undefined) {
            if (!/^\d+$/.test(String(flags['expected-revision']).trim())) {
              throw badRequest('payload_invalid', '--expected-revision must be a non-negative integer');
            }
            expectedRevision = Number.parseInt(String(flags['expected-revision']).trim(), 10);
          }
          const lightContext = getLightContext();
          const result = store.reconcileIntake(uid, payload, {
            callerKind: 'monet',
            expectedRevision,
            projectsById: lightContext.projectsById,
          });
          return printOk(result, json, out);
        }
        if (op === 'record') {
          if (!message) throw notFound('no All Staff owner message with that uid in the intake window');
          const items = splitOwnerItems(message.text);
          const dispositions = flags.none !== undefined
            ? items.map((item) => ({ index: item.index, action: 'none', reason: flags.none }))
            : parseIntakeItems(flags.item);
          const lightContext = getLightContext();
          const result = store.recordIntake(message, dispositions, {
            callerKind: 'monet',
            status: flags.status ?? 'ready',
            linkedSessionId: flags['linked-session'],
            projectsById: lightContext.projectsById,
          });
          const seenIds = new Set(result.created.map((item) => item.id));
          const pendingUnlinked = store.all().filter((item) => (
            item
            && !seenIds.has(item.id)
            && item.kind === 'request'
            && !item.target?.projectId
            && ACTIVE_FOLLOWUP_STATUSES.includes(item.status)
          ));
          const { projectLinks, projectLinkErrors, skippedWithdrawn } = linkFollowupsToProjects({
            items: [...result.created, ...pendingUnlinked],
            store,
            stateDir,
            lightContext,
            getLightContext,
            now,
            errOut,
          });
          const freshContext = getLightContext();
          return printOk({
            record: result.record,
            created: result.created.map((item) => decorateFollowup(store.get(item.id) ?? item, freshContext)),
            linked: result.linked.map((item) => decorateFollowup(item, freshContext)),
            projectLinks,
            ...(projectLinkErrors.length ? { projectLinkErrors } : {}),
            ...(skippedWithdrawn.length ? { skippedWithdrawn } : {}),
          }, json, out);
        }
        throw badRequest('followup_operation_invalid', FOLLOWUPS_USAGE);
      }

      case 'link-projects': {
        const lightContext = getLightContext();
        const candidates = store.all().filter((item) => (
          item
          && item.kind === 'request'
          && !item.target?.projectId
          && ACTIVE_FOLLOWUP_STATUSES.includes(item.status)
        ));
        const { projectLinks, projectLinkErrors, skippedWithdrawn } = linkFollowupsToProjects({
          items: candidates,
          store,
          stateDir,
          lightContext,
          getLightContext,
          now,
          errOut,
        });
        return printOk({
          scanned: candidates.length,
          projectLinks,
          projectLinkErrors,
          skippedWithdrawn,
        }, json, out);
      }

      case 'cancel': {
        if (!FOLLOWUP_ID.test(target ?? '')) throw notFound('follow-up item not found');
        const lightContext = getLightContext();
        const updated = store.update(target, { status: 'cancelled' }, { callerKind: 'monet', projectsById: lightContext.projectsById });
        return printOk({ item: decorateFollowup(updated, lightContext) }, json, out);
      }

      case 'delete': {
        if (!FOLLOWUP_ID.test(target ?? '')) throw notFound('follow-up item not found');
        const removed = store.remove(target);
        return printOk({ deleted: true, id: removed.id }, json, out);
      }

      case 'trigger': {
        if (!FOLLOWUP_ID.test(target ?? '')) throw notFound('follow-up item not found');
        const lightContext = getLightContext();
        // CLI trigger runs as Monet caller and strictly enforces server-side owner-approval locks.
        const result = store.trigger(target, {
          callerKind: 'monet',
          ownerConfirmed: false,
          reason: flags.reason ?? null,
          projectsById: lightContext.projectsById,
        });
        if (!result.lock?.blocked) syncRequirement(result.item, 'monet');
        return printOk({
          item: decorateFollowup(result.item, getLightContext()),
          handoffMessage: result.handoffMessage,
          lock: result.lock,
        }, json, out);
      }

      case 'evaluate': {
        const context = getContext();
        const result = store.evaluate({
          nowMs: now(),
          projectsById: context.projectsById,
          sessionsById: context.sessionsById,
          completedSessionIds: flags['completed-session'] ?? [],
          treatAwaitingReviewAsCompleted: flags['awaiting-review'] === true,
        });
        return printOk({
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
        }, json, out);
      }

      default:
        throw badRequest('followup_operation_invalid', FOLLOWUPS_USAGE);
    }
  } catch (error) {
    return printErr(error, json, out, errOut);
  }
}
