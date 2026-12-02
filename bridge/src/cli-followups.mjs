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
import { createSessionStore } from './sessions/store.mjs';
import {
  ACTIVE_FOLLOWUP_STATUSES,
  FOLLOWUP_ID,
  FOLLOWUP_STATUSES,
  HISTORY_FOLLOWUP_STATUSES,
  createAllStaffFollowupStore,
  decorateFollowup,
} from './all-staff-followups.mjs';

export const FOLLOWUPS_USAGE = `laa-bridge followups list [--status <csv>] [--all] [--json]
  laa-bridge followups get <fup_id> [--json]
  laa-bridge followups add [--file <json|->] [--title <text> --instruction <text> ...] [--json]
      --summary <text>    --status <waiting|ready|in_progress|completed_pending_owner>
      --trigger-type <session_completed|project_requirements_completed|all_pending_except|time|manual>
      --condition <text>    --session <id> (repeatable)    --project <prj_id>
      --requirement <req_id> (repeatable)    --after <iso>
      --target-project <prj_id>    --target-requirement <req_id>    --assign <laa-staff>
      --linked-session <id>    --linked-model <name>    --linked-effort <level>
      --completion-summary <text>    --artifact <text> (repeatable)
      --source <owner|monet>    --require-approval
  laa-bridge followups update <fup_id> [--file <json|->] [--title <text>] [--summary <text>] [--instruction <text>]
      [--status <waiting|ready|in_progress|triggered|completed_pending_owner|cancelled>] [--condition <text>]
      [--linked-session <id>] [--linked-model <name>] [--linked-effort <level>] [--require-approval] [--json]
  laa-bridge followups report-done <fup_id> --summary <text> [--artifact <text> ...] [--linked-session <id>] [--json]
  laa-bridge followups confirm <fup_id> --owner-confirmed [--json]
  laa-bridge followups reopen <fup_id> [--note <text>] --owner-confirmed [--json]
  laa-bridge followups complete <fup_id> [--summary <text>] [--artifact <text> ...] [--owner-confirmed] [--json]
  laa-bridge followups cancel <fup_id> [--json]
  laa-bridge followups delete <fup_id> [--json]
  laa-bridge followups trigger <fup_id> [--reason <text>] [--json]
  laa-bridge followups evaluate [--completed-session <id> ...] [--awaiting-review] [--json]`;

const MAX_INPUT = 65_536;
const BOOLEAN_FLAGS = new Set(['json', 'all', 'require-approval', 'help', 'awaiting-review', 'owner-confirmed']);
const REPEATED_FLAGS = new Set(['session', 'requirement', 'completed-session', 'artifact']);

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

function readContext(stateDir) {
  const projectStore = createProjectStore({ file: join(stateDir, 'projects.json') });
  const sessionStore = createSessionStore({ file: join(stateDir, 'sessions.json') });
  return {
    projectsById: new Map(projectStore.list().map((p) => [p.id, p])),
    sessionsById: new Map(sessionStore.all().map((s) => [s.id, s])),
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

export async function followupsCommand(
  rawArgv,
  {
    stateDir = resolveStateDir(),
    now = () => Date.now(),
    stdin = readStdin,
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

    const store = createAllStaffFollowupStore({ file: join(stateDir, 'all-staff-followups.json'), now });
    const context = readContext(stateDir);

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
        const all = store.all();
        const counts = {
          total: all.length,
          active: all.filter((item) => ACTIVE_FOLLOWUP_STATUSES.includes(item.status)).length,
          waiting: all.filter((item) => item.status === 'waiting').length,
          ready: all.filter((item) => item.status === 'ready').length,
          inProgress: all.filter((item) => item.status === 'in_progress' || item.status === 'triggered').length,
          pendingOwner: all.filter((item) => item.status === 'completed_pending_owner').length,
          completed: all.filter((item) => item.status === 'completed').length,
          history: all.filter((item) => HISTORY_FOLLOWUP_STATUSES.includes(item.status)).length,
        };
        const items = (statuses
          ? all.filter((item) => statuses.has(item.status))
          : flags.all ? all : all.filter((item) => ACTIVE_FOLLOWUP_STATUSES.includes(item.status)))
          .map((item) => decorateFollowup(item, context));
        return printOk({ items, counts }, json, out);
      }

      case 'get': {
        if (!FOLLOWUP_ID.test(target ?? '')) throw notFound('follow-up item not found');
        const item = store.get(target);
        if (!item) throw notFound('follow-up item not found');
        return printOk({ item: decorateFollowup(item, context) }, json, out);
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
            instruction: flags.instruction,
            source: flags.source ?? 'monet',
            ...(flags.status ? { status: flags.status } : {}),
            trigger,
            target: targetObj,
            ...(flags['linked-session'] ? { linkedSessionId: flags['linked-session'] } : {}),
            ...(flags['linked-model'] ? { linkedModel: flags['linked-model'] } : {}),
            ...(flags['linked-effort'] ? { linkedEffort: flags['linked-effort'] } : {}),
            ...(flags['completion-summary'] ? { completionSummary: flags['completion-summary'] } : {}),
            ...(flags.artifact ? { verifiedArtifacts: flags.artifact } : {}),
            ...(flags['require-approval'] ? { requiresOwnerApproval: true } : {}),
          };
        }
        const created = store.create(body, { defaultSource: 'monet', projectsById: context.projectsById });
        return printOk({ item: decorateFollowup(created, context) }, json, out);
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
          if (flags['linked-model'] !== undefined) patch.linkedModel = flags['linked-model'];
          if (flags['linked-effort'] !== undefined) patch.linkedEffort = flags['linked-effort'];
          if (flags['completion-summary'] !== undefined) patch.completionSummary = flags['completion-summary'];
          if (flags.artifact !== undefined) patch.verifiedArtifacts = flags.artifact;
          if (flags['require-approval']) patch.requiresOwnerApproval = true;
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
        // CLI mutations from Monet/automation cannot clear owner-approval locks or self-confirm final completion.
        const updated = store.update(target, patch, { callerKind: 'monet', projectsById: context.projectsById });
        return printOk({ item: decorateFollowup(updated, context) }, json, out);
      }

      case 'report-done': {
        if (!FOLLOWUP_ID.test(target ?? '')) throw notFound('follow-up item not found');
        const summary = flags.summary ?? flags['completion-summary'];
        const updated = store.reportDone(target, {
          completionSummary: summary,
          verifiedArtifacts: flags.artifact,
          linkedSessionId: flags['linked-session'],
          callerKind: 'monet',
        });
        return printOk({ item: decorateFollowup(updated, context) }, json, out);
      }

      case 'confirm': {
        if (!FOLLOWUP_ID.test(target ?? '')) throw notFound('follow-up item not found');
        const updated = store.confirm(target, {
          callerKind: flags['owner-confirmed'] ? 'owner' : 'monet',
          confirmedBy: 'owner-cli',
        });
        return printOk({ item: decorateFollowup(updated, context) }, json, out);
      }

      case 'reopen': {
        if (!FOLLOWUP_ID.test(target ?? '')) throw notFound('follow-up item not found');
        const result = store.reopen(target, {
          note: flags.note ?? null,
          status: flags.status ?? 'in_progress',
          callerKind: flags['owner-confirmed'] ? 'owner' : 'monet',
        });
        return printOk({
          item: decorateFollowup(result.item, context),
          handoffMessage: result.handoffMessage,
        }, json, out);
      }

      case 'complete': {
        if (!FOLLOWUP_ID.test(target ?? '')) throw notFound('follow-up item not found');
        if (flags['owner-confirmed']) {
          const updated = store.confirm(target, { callerKind: 'owner', confirmedBy: 'owner-cli' });
          return printOk({ item: decorateFollowup(updated, context) }, json, out);
        }
        const summary = flags.summary ?? flags['completion-summary'] ?? '対応・実物確認を完了しました。最終確認をお願いします。';
        const updated = store.reportDone(target, {
          completionSummary: summary,
          verifiedArtifacts: flags.artifact,
          linkedSessionId: flags['linked-session'],
          callerKind: 'monet',
        });
        return printOk({ item: decorateFollowup(updated, context) }, json, out);
      }

      case 'cancel': {
        if (!FOLLOWUP_ID.test(target ?? '')) throw notFound('follow-up item not found');
        const updated = store.update(target, { status: 'cancelled' }, { callerKind: 'monet', projectsById: context.projectsById });
        return printOk({ item: decorateFollowup(updated, context) }, json, out);
      }

      case 'delete': {
        if (!FOLLOWUP_ID.test(target ?? '')) throw notFound('follow-up item not found');
        const removed = store.remove(target);
        return printOk({ deleted: true, id: removed.id }, json, out);
      }

      case 'trigger': {
        if (!FOLLOWUP_ID.test(target ?? '')) throw notFound('follow-up item not found');
        // CLI trigger runs as Monet caller and strictly enforces server-side owner-approval locks.
        const result = store.trigger(target, {
          callerKind: 'monet',
          ownerConfirmed: false,
          reason: flags.reason ?? null,
          projectsById: context.projectsById,
        });
        return printOk({
          item: decorateFollowup(result.item, context),
          handoffMessage: result.handoffMessage,
          lock: result.lock,
        }, json, out);
      }

      case 'evaluate': {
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
