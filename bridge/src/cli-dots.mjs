// `laa-bridge dots` — Local operator & autopilot CLI for per-requirement and
// per-session GPT Dots usage tracking (`unused` | `running` | `used` | `excluded_confidential`).

import { join } from 'node:path';
import { resolveStateDir } from './config.mjs';
import { badRequest, notFound } from './errors.mjs';
import {
  buildDotsUsageReport,
  DEFAULT_DOTS_SUBAGENTS,
  dotsStatusOf,
  normalizeDotsUsage,
  parseDotsUsage,
  readDotsLiveStatus,
} from './dots-usage.mjs';
import { createProjectStore } from './routes/projects.mjs';
import { changeRequirement, REQUIREMENT_ID } from './routes/project-requirements.mjs';
import { resolveProject } from './sessions/projects.mjs';
import { createSessionStore, SESSION_ID_PATTERN } from './sessions/store.mjs';

export const DOTS_USAGE = `laa-bridge dots — 要件・Session別 GPT Dots 使用状態（unused|running|used|excluded_confidential）
  laa-bridge dots status [--project <name|id>] [--all] [--json]
  laa-bridge dots live [--json]   (2垢 1-interactive/1-prequeued 稼働・リース・回収待ち状態)
  laa-bridge dots mark-req <project name|id> <req_id> --status <status> [--wave-id <id>]
             [--tier astra-6.2-ultra] [--subagents 6] [--handoff <path>]
             [--verified-urls N] [--total-urls N] [--sequence N] [--reason <text>] [--sync-sessions] [--json]
  laa-bridge dots mark-session <ses_id|Work agent UUID> --status <status> [--wave-id <id>]
             [--tier astra-6.2-ultra] [--subagents 6] [--handoff <path>]
             [--verified-urls N] [--total-urls N] [--sequence N] [--reason <text>] [--json]
  --tier is a local tracking identifier. New waves: six concurrent GPT-6.2 Astra [ultra] workers (reasoning effort: ultra).`;

const UUID = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i;

function parseOptionalInt(raw, flagName) {
  if (raw === undefined) return undefined;
  const n = Number(raw);
  if (!Number.isInteger(n) || n < 0) {
    throw badRequest('payload_invalid', `--${flagName} must be a non-negative integer`);
  }
  return n;
}

function buildUsagePatchFromFlags(flags) {
  if (typeof flags.status !== 'string' || !flags.status.trim()) {
    throw badRequest('payload_invalid', '--status is required (unused|running|used|excluded_confidential)');
  }
  const patch = {
    status: flags.status.trim(),
    tier: flags.tier !== undefined ? String(flags.tier).trim() : undefined,
    subagents: flags.subagents !== undefined ? parseOptionalInt(flags.subagents, 'subagents') : DEFAULT_DOTS_SUBAGENTS,
  };
  if (flags['wave-id'] !== undefined) patch.waveId = String(flags['wave-id']).trim() || null;
  if (flags.handoff !== undefined) patch.handoffPath = String(flags.handoff).trim() || null;
  if (flags.reason !== undefined) patch.reason = String(flags.reason).trim() || null;
  if (flags['verified-urls'] !== undefined) patch.verifiedUrls = parseOptionalInt(flags['verified-urls'], 'verified-urls');
  if (flags['total-urls'] !== undefined) patch.totalUrls = parseOptionalInt(flags['total-urls'], 'total-urls');
  if (flags.sequence !== undefined) patch.sequence = parseOptionalInt(flags.sequence, 'sequence');
  return patch;
}

export async function dotsCommand(positional, flags, {
  stateDir = resolveStateDir(),
  now = () => Date.now(),
} = {}) {
  const [command, arg1, arg2, extra] = positional;
  try {
    if (flags.help || !command) {
      console.log(DOTS_USAGE);
      return 0;
    }
    if (extra !== undefined) {
      throw badRequest('dots_operation_invalid', DOTS_USAGE);
    }

    const projects = createProjectStore({ file: join(stateDir, 'projects.json'), now });
    const sessionStore = createSessionStore({ file: join(stateDir, 'sessions.json'), now });

    if (command === 'live') {
      if (arg1 !== undefined || Object.keys(flags).some((f) => f !== 'json')) {
        throw badRequest('dots_operation_invalid', DOTS_USAGE);
      }
      const live = readDotsLiveStatus({
        projects: projects.list(),
        sessions: sessionStore.all(),
        now,
      });
      if (flags.json) {
        console.log(JSON.stringify({ ok: true, data: live }));
      } else {
        const leaseStr = live.interactiveLease.active ? `lease=${live.interactiveLease.sessionId}(${live.interactiveLease.remainingSeconds}s)` : 'lease=open';
        console.log(
          `Dots [${live.slotAllocation.mode}] | pro(prequeued): wave=${live.pro.activeWaveId ?? 'idle'} pending=${live.pro.queueCounts.pending ?? 0} | plus(interactive ${leaseStr}): wave=${live.plus.activeWaveId ?? 'idle'} adv=${live.plus.adviserQueueCounts.pending ?? 0} q=${live.plus.plusQueueCounts.pending ?? 0} | harvest pending=${live.harvest.pendingCount}`,
        );
      }
      return 0;
    }

    if (command === 'status') {
      if (arg1 !== undefined || Object.keys(flags).some((f) => !['project', 'all', 'json'].includes(f))) {
        throw badRequest('dots_operation_invalid', DOTS_USAGE);
      }
      const projectId = flags.project ? resolveProject(projects, flags.project).id : null;
      const report = buildDotsUsageReport({
        projects: projects.list(),
        sessions: sessionStore.all(),
        projectId,
        includeArchived: flags.all === true,
        now,
      });
      if (flags.json) {
        console.log(JSON.stringify({ ok: true, data: report }));
      } else {
        const rs = report.requirements.byDotsStatus;
        const ss = report.sessions.byDotsStatus;
        console.log(
          `Dots (${report.tier} x${report.subagents}) | requirements: unused=${rs.unused} running=${rs.running} used=${rs.used} excluded=${rs.excluded_confidential} | sessions: unused=${ss.unused} running=${ss.running} used=${ss.used} excluded=${ss.excluded_confidential}`,
        );
        for (const r of report.requirements.items) {
          console.log(`REQ\t${r.dotsStatus}\t${r.projectName ?? r.projectId}\t${r.id}\t${r.dotsUsage?.waveId ?? '-'}\t${r.title}`);
        }
        for (const s of report.sessions.items) {
          console.log(`SES\t${s.dotsStatus}\t${s.projectName ?? s.projectId ?? '-'}\t${s.id}\t${s.dotsUsage?.waveId ?? '-'}\t${s.name ?? ''}`);
        }
      }
      return 0;
    }

    if (command === 'mark-req') {
      const allowed = ['status', 'wave-id', 'tier', 'subagents', 'handoff', 'verified-urls', 'total-urls', 'sequence', 'reason', 'sync-sessions', 'json'];
      if (!arg1 || !REQUIREMENT_ID.test(arg2 ?? '') || Object.keys(flags).some((f) => !allowed.includes(f))) {
        throw badRequest('dots_operation_invalid', DOTS_USAGE);
      }
      const project = resolveProject(projects, arg1);
      const patch = buildUsagePatchFromFlags(flags);
      const iso = new Date(now()).toISOString();
      let updatedReq = null;
      projects.mutate((all, controls) => {
        const record = all[project.id];
        if (!record) throw notFound('project not found');
        const changed = changeRequirement(record, {
          action: 'update',
          id: arg2,
          body: { dotsUsage: patch },
          iso,
          belongs: () => true,
          author: 'agent',
        });
        updatedReq = (record.requirements ?? []).find((row) => row.id === arg2) ?? null;
        if (changed) {
          record.version += 1;
          record.updatedAt = iso;
        } else {
          controls.skipWrite();
        }
        return record;
      });
      const syncedSessionIds = [];
      if (flags['sync-sessions'] === true && Array.isArray(updatedReq?.sessionIds)) {
        for (const sid of updatedReq.sessionIds) {
          const row = sessionStore.get(sid);
          if (!row || row.daemonDeletedAt || row.archivedAt || row.daemonArchivedAt) continue;
          // Mirror the validated requirement, including the original effort on late links.
          const nextUsage = normalizeDotsUsage(updatedReq);
          sessionStore.update(sid, (current) => {
            if (JSON.stringify(current.dotsUsage ?? null) === JSON.stringify(nextUsage)) return [];
            current.dotsUsage = nextUsage;
            return [{
              type: 'session.dots',
              payload: {
                status: nextUsage?.status ?? 'unused',
                waveId: nextUsage?.waveId ?? null,
                tier: nextUsage?.tier ?? null,
                subagents: nextUsage?.subagents ?? null,
              },
            }];
          }, { skipIfUnchanged: true });
          syncedSessionIds.push(sid);
        }
      }
      console.log(JSON.stringify({
        ok: true,
        data: {
          target: 'requirement',
          projectId: project.id,
          requirementId: arg2,
          dotsStatus: dotsStatusOf(updatedReq),
          dotsUsage: normalizeDotsUsage(updatedReq),
          syncedSessionIds,
        },
      }));
      return 0;
    }

    if (command === 'mark-session') {
      const allowed = ['status', 'wave-id', 'tier', 'subagents', 'handoff', 'verified-urls', 'total-urls', 'sequence', 'reason', 'json'];
      if (!arg1 || arg2 !== undefined || Object.keys(flags).some((f) => !allowed.includes(f))) {
        throw badRequest('dots_operation_invalid', DOTS_USAGE);
      }
      const row = UUID.test(arg1)
        ? sessionStore.all().find((item) => item.delegate?.sessionId?.toLowerCase() === arg1.toLowerCase())
        : SESSION_ID_PATTERN.test(arg1)
          ? sessionStore.get(arg1)
          : (() => { throw badRequest('session_id_invalid', 'use a Bridge session ID or Work agent UUID'); })();
      if (!row || row.daemonDeletedAt) throw notFound('session not found');
      const iso = new Date(now()).toISOString();
      const nextUsage = parseDotsUsage(buildUsagePatchFromFlags(flags), iso, row.dotsUsage ?? null);
      const updated = sessionStore.update(row.id, (current) => {
        if (JSON.stringify(current.dotsUsage ?? null) === JSON.stringify(nextUsage)) return [];
        current.dotsUsage = nextUsage;
        return [{
          type: 'session.dots',
          payload: {
            status: nextUsage?.status ?? 'unused',
            waveId: nextUsage?.waveId ?? null,
            tier: nextUsage?.tier ?? null,
            subagents: nextUsage?.subagents ?? null,
          },
        }];
      }, { skipIfUnchanged: true });
      const finalRow = updated?.record ?? row;
      console.log(JSON.stringify({
        ok: true,
        data: {
          target: 'session',
          sessionId: finalRow.id,
          dotsStatus: dotsStatusOf(finalRow),
          dotsUsage: normalizeDotsUsage(finalRow),
        },
      }));
      return 0;
    }

    throw badRequest('dots_operation_invalid', DOTS_USAGE);
  } catch (error) {
    const safeCode = error.status === 404 ? 'project_or_session_not_found' : error.status ? error.code : 'dots_unavailable';
    console.log(JSON.stringify({
      ok: false,
      error: safeCode,
      ...(error.message ? { message: error.message } : {}),
    }));
    return error.status === 404 ? 3 : error.status === 409 || error.status === 412 ? 4 : 1;
  }
}
