// One-shot import of a COPY of the Bridge JSON state into a bridge.db, with a
// report of row counts, shadow round-trip results and invariant violations.
// The cleansing list is a proposal only: nothing in the JSON copy is changed.

import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { AREAS } from './areas.mjs';
import { openBridgeDb } from './bridge-db.mjs';
import { compareShadow, mirrorDocument } from './mirror.mjs';

const DISPOSABLE = /(使い捨て|検証プロジェクト|試験\s*\d|Monet試験|C\d+検証)/u;
const TABLES = ['projects', 'requirements', 'acceptance_checks', 'decisions', 'decision_links', 'followups', 'inbox_events', 'flows', 'sessions', 'session_streams', 'mirror_rejects', 'state_events'];

const readJson = (path) => JSON.parse(readFileSync(path, 'utf8'));

// Top-level task rows of laa-orchestrate plans whose status is still `error`.
export function orchestrateErrors(dir) {
  if (!dir || !existsSync(dir)) return [];
  const out = [];
  for (const name of readdirSync(dir).filter((file) => file.endsWith('.json')).sort()) {
    let plan;
    try { plan = readJson(join(dir, name)); } catch { continue; }
    if (!plan || typeof plan.tasks !== 'object' || Array.isArray(plan.tasks)) continue;
    for (const [taskId, task] of Object.entries(plan.tasks)) {
      if (task?.status !== 'error') continue;
      out.push({ plan: name.replace(/\.json$/, ''), taskId, sessionId: task.sessionId ?? null, sessionStatus: task.sessionStatus ?? null,
        statusSince: task.statusSince ?? null, note: task.note ?? null });
    }
  }
  return out;
}

export function importState({ stateDir, dbPath, orchestrateDir = null, now = new Date() }) {
  const db = openBridgeDb(dbPath, { createDir: true });
  const report = { generatedAt: now.toISOString(), stateDir, dbPath, areas: [], counts: {}, shadow: [], invariants: {}, cleansing: [] };
  const docs = {};
  try {
    for (const area of AREAS) {
      const path = join(stateDir, area.file);
      if (!existsSync(path)) { report.areas.push({ area: area.area, file: area.file, missing: true }); continue; }
      const started = process.hrtime.bigint();
      const doc = readJson(path);
      docs[area.area] = doc;
      const stats = mirrorDocument(db, area, doc, { file: path, force: true });
      const fullMs = Number(process.hrtime.bigint() - started) / 1e6;
      // A second pass over the unchanged document measures the steady-state cost of one dual-write.
      const again = process.hrtime.bigint();
      const noop = mirrorDocument(db, area, doc, { file: path, force: true });
      const noopMs = Number(process.hrtime.bigint() - again) / 1e6;
      report.areas.push({ area: area.area, file: area.file, inserted: stats.inserted, rejected: stats.rejected, rejects: stats.rejects,
        fullImportMs: Math.round(fullMs), unchangedPassMs: Math.round(noopMs), unchangedPassWrites: noop.inserted + noop.updated + noop.deleted });
      report.shadow.push(compareShadow(db, area, doc));
    }
    for (const table of TABLES) report.counts[table] = db.prepare(`SELECT count(*) AS n FROM ${table}`).get().n;
    report.invariants = invariants(db, docs, orchestrateDir);
    report.cleansing = cleansingList(report.invariants);
  } finally {
    db.close();
  }
  return report;
}

function invariants(db, docs, orchestrateDir) {
  const all = (sql, ...args) => db.prepare(sql).all(...args).map((row) => ({ ...row }));
  const rejectedAwaiting = all(`SELECT entity_id AS requirementId, reason, json_extract(doc, '$.withdrawnAt') AS withdrawnAt,
      json_extract(doc, '$.title') AS title FROM mirror_rejects WHERE entity = 'requirements' AND reason LIKE '%withdrawn%'`);
  const projectOf = new Map();
  for (const project of Object.values(docs.projects?.projects ?? {})) {
    for (const requirement of project.requirements ?? []) projectOf.set(requirement.id, { projectId: project.id, projectName: project.name });
  }
  for (const row of rejectedAwaiting) Object.assign(row, projectOf.get(row.requirementId) ?? {});
  const staleAwaiting = all(`SELECT v.project_id AS projectId, p.name AS projectName, v.requirement_id AS requirementId,
      json_extract(r.doc, '$.title') AS title, v.linked_decisions AS linkedDecisions, r.doc AS doc
      FROM v_stale_awaiting_decision v JOIN requirements r ON r.project_id = v.project_id AND r.id = v.requirement_id
      JOIN projects p ON p.id = v.project_id ORDER BY v.project_id, r.ord`).map(({ doc, ...row }) => {
    const linked = row.linkedDecisions ? row.linkedDecisions.split(',') : [];
    const statuses = linked.map((id) => db.prepare('SELECT status FROM decisions WHERE id = ?').get(id)?.status ?? 'not_in_decisions_json');
    return { ...row, linkedDecisions: linked, linkedDecisionStatuses: statuses, note: JSON.parse(doc).note ?? null };
  });
  const openDecisions = db.prepare(`SELECT count(*) AS n FROM decisions WHERE status = 'open'`).get().n;
  const disposable = Object.values(docs.projects?.projects ?? {}).filter((project) => DISPOSABLE.test(project.name ?? '')).map((project) => ({
    projectId: project.id, name: project.name, archivedAt: project.archivedAt ?? null,
    // Withdrawn rows count too: a withdrawn `in_progress` row still shows up in raw status counts.
    openRequirements: (project.requirements ?? []).filter((r) => r.status !== 'completed')
      .map((r) => ({ id: r.id, status: r.status, withdrawnAt: r.withdrawnAt ?? null, title: r.title })),
  })).filter((project) => !project.archivedAt || project.openRequirements.length);
  const unverified = all(`SELECT kind, count(*) AS n FROM v_completed_unverified GROUP BY kind`);
  const completed = db.prepare(`SELECT count(*) AS n FROM requirements WHERE status = 'completed' AND withdrawn_at IS NULL`).get().n;
  const idleVerified = all(`SELECT id, delegate_session_id AS delegateSessionId, phase, daemon_status AS daemonStatus FROM v_idle_verified_sessions`);
  const idleVerifiedIds = new Set(idleVerified.flatMap((row) => [row.id, row.delegateSessionId].filter(Boolean)));
  const followupsUnblocked = all(`SELECT id, status, json_extract(doc, '$.title') AS title, json_extract(doc, '$.trigger.sessionIds') AS sessionIds
      FROM followups WHERE status = 'waiting' AND trigger_type = 'session_completed'`)
    .map((row) => ({ ...row, sessionIds: JSON.parse(row.sessionIds ?? '[]') }))
    .filter((row) => row.sessionIds.length && row.sessionIds.every((id) => idleVerifiedIds.has(id) || idleVerifiedIds.has(String(id).toLowerCase())));
  const idleUnarchived = db.prepare(`SELECT count(*) AS n FROM sessions WHERE archived_at IS NULL AND daemon_status = 'idle'`).get().n;
  return {
    awaitingWithdrawn: rejectedAwaiting,
    staleAwaitingDecision: { openDecisions, rows: staleAwaiting },
    disposableProjects: disposable,
    completedUnverified: { completed, byKind: unverified },
    idleVerifiedSessions: { count: idleVerified.length, sessions: idleVerified },
    followupsUnblockedByIdleVerified: followupsUnblocked,
    idleUnarchivedSessions: idleUnarchived,
    orchestrateErrors: orchestrateErrors(orchestrateDir),
    otherRejects: all(`SELECT area, entity, entity_id AS entityId, reason FROM mirror_rejects WHERE NOT (entity = 'requirements' AND reason LIKE '%withdrawn%')`),
  };
}

// Proposed actions; `applied` stays false — the parent applies them through
// the Bridge API (or by owner decision) after Track 2 merges.
function cleansingList(inv) {
  const out = [];
  for (const row of inv.awaitingWithdrawn) {
    out.push({ issue: 'awaiting_decision_with_withdrawnAt', projectId: row.projectId ?? null, id: row.requirementId, title: row.title,
      proposedAction: 'set status to in_progress (keeps withdrawnAt; the withdrawn row stays out of active lists)', via: 'PATCH /v1/projects/{id}/requirements/{rid} status=in_progress (owner/monet)', applied: false });
  }
  for (const row of inv.staleAwaitingDecision.rows) {
    out.push({ issue: 'awaiting_decision_without_open_decision', projectId: row.projectId, id: row.requirementId, title: row.title,
      linkedDecisions: row.linkedDecisions.map((id, index) => `${id}:${row.linkedDecisionStatuses[index]}`),
      proposedAction: 'move to in_progress (or completed with verifiedBy after laa-verify) — no open decision blocks it', applied: false });
  }
  for (const project of inv.disposableProjects) {
    out.push({ issue: 'disposable_project_open', projectId: project.projectId, id: project.projectId, title: project.name,
      archivedAt: project.archivedAt, openRequirements: project.openRequirements.map((r) => `${r.id}:${r.status}${r.withdrawnAt ? ':withdrawn' : ''}`),
      proposedAction: project.archivedAt
        ? 'already archived: set the withdrawn requirement status to not_started so raw in_progress counts and all_pending_except ignore it'
        : 'withdraw open requirements and archive the project', applied: false });
  }
  for (const row of inv.orchestrateErrors) {
    out.push({ issue: 'orchestrate_task_error', id: `${row.plan}/${row.taskId}`, sessionId: row.sessionId, sessionStatus: row.sessionStatus,
      proposedAction: row.sessionStatus === 'closed' || row.sessionStatus === 'archived'
        ? 'mark task superseded/closed in the plan (session already closed); stop the per-tick re-record'
        : 'inspect session, then relaunch or close the task', applied: false });
  }
  for (const row of inv.followupsUnblockedByIdleVerified) {
    out.push({ issue: 'followup_blocked_on_idle_verified_session', id: row.id, title: row.title, sessionIds: row.sessionIds,
      proposedAction: 'becomes ready automatically once isSessionCompleted accepts idle+verified (INTEGRATION step 4)', applied: false });
  }
  for (const row of inv.otherRejects) {
    out.push({ issue: 'mirror_reject', id: `${row.area}/${row.entity}/${row.entityId}`, reason: row.reason, proposedAction: 'fix the record or widen the schema before cut-over', applied: false });
  }
  return out;
}
