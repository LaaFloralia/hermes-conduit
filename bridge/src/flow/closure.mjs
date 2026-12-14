// Repair the interrupted two-store write (report-done succeeded, Project sync
// did not). Never send, confirm an owner item, manufacture evidence or archive.
import { checkedIntakeAcceptance, reconciliationCoverageGate } from '../all-staff-followups.mjs';
import { changeRequirement, isOwnerApprovalBlocked, isOpenRequirement } from '../routes/project-requirements.mjs';
import { isSessionBusy, noteSignalsResidual } from '../sessions/lifecycle.mjs';
import { collectPinnedSets, isSessionRowPinned } from '../sessions/pin-guard.mjs';
import { evaluateSurfaceTruth } from './surface-truth.mjs';

// A Work session's execution project may differ from the intake project.
// Resolve the pair once for both the evidence packet and the final verdict.
export function returnTarget(event, session, linked) {
  const projectId = event.projectId ?? session?.projectId ?? null;
  const eligible = linked.filter((f) => f.status !== 'cancelled' && f.target?.projectId && f.target.requirementId
    && (!event.requirementId || f.target.requirementId === event.requirementId));
  const direct = eligible.find((f) => f.id === event.followupId);
  if (event.requirementId && event.projectId) return { projectId, requirementId: event.requirementId };
  const unique = new Map(eligible.map(({ target }) => [`${target.projectId}:${target.requirementId}`, target]));
  const match = direct?.target ?? (unique.size === 1 ? eligible[0].target : null);
  return match ? { projectId: match.projectId, requirementId: match.requirementId }
    : { projectId, requirementId: event.requirementId ?? null };
}

function checkedTransition(f, req, session, event, iso) {
  if (!isOpenRequirement(req) || !['in_progress', 'not_started'].includes(req.status)
    || req.source !== 'owner' || !req.requestId?.startsWith('allstaff:') || req.flowId
    || isOwnerApprovalBlocked(req) || req.defectLoop?.isOwnerCorrection || f.defectLoop?.isOwnerCorrection
    || !f.completionSummary || !f.reportedDoneAt || !['monet', 'reviewer'].includes(f.reportedDoneBy)
    || !['none', 'deliverable'].includes(f.attentionLevel) || f.reopenedAt || isOwnerApprovalBlocked(f)
    || !session?.attentionTimestamp || isSessionBusy(session) || session.paused || session.pausedAt
    || session.stopRequestedAt || session.parentId || session.routine || session.daemonDeletedAt
    || !['closed', 'awaiting_review'].includes(session.phase) || session.phase === 'closed' && !session.archivedAt && !session.daemonArchivedAt
    || event?.kind !== 'session.returned' || event.state !== 'acked' || event.decisionId
    || event.key !== `${session.id}:session.returned:${session.attentionTimestamp}`
    || !(Date.parse(session.attentionTimestamp) <= Date.parse(f.reportedDoneAt))
    || !(Date.parse(req.updatedAt) <= Math.max(Date.parse(event.ackedAt), Date.parse(f.reportedDoneAt)))
    || event.verdict?.verdict !== 'verified' || !['monet', 'reviewer'].includes(event.verdict.by)
    || !event.verdict.note || event.verdict.residualDisposition?.length || event.verdict.surfaceTruth?.ok === false
    || [event.verdict.note, f.completionSummary].some(noteSignalsResidual)) return null;
  // Matching a shared Session alone must not close a sibling request.
  if (event.followupId ? event.followupId !== f.id
    : event.requirementId ? event.requirementId !== req.id : !req.sessionIds?.includes(session.id)) return null;
  if (event.requirementId && event.requirementId !== req.id) return null;
  const acceptance = checkedIntakeAcceptance(req, f, iso);
  if (!acceptance || !f.ownerItemChecks.every((c) => c.checkedBy === f.reportedDoneBy && c.checkedAt
    && !noteSignalsResidual(c.evidence) && !/^verified via linked session\b/iu.test(c.evidence))) return null;
  const surfaceProof = f.surfaceProof ?? req.surfaceProof ?? [];
  const proof = evaluateSurfaceTruth({ originalTexts: [req.title, req.details, f.title, f.instruction, ...f.ownerItems.map((i) => i.text)],
    evidenceTexts: [f.completionSummary, ...f.ownerItemChecks.map((c) => c.evidence), ...(f.verifiedArtifacts ?? [])], surfaceProof, requirement: req });
  if (!proof.ok) return null;
  return { status: 'completed', verifiedBy: event.verdict.by, acceptance, note: event.verdict.note,
    evidence: acceptance[0].note, ...(surfaceProof.length ? { surfaceProof } : {}) };
}

export function reconcileCheckedReturns({ projects, followupStore, sessionStore, inbox, decisions, now = Date.now, apply = false }) {
  const completed = [];
  const projectRows = typeof projects.listView === 'function' ? projects.listView() : projects.list();
  const active = new Map(projectRows.filter((p) => !p.archivedAt).map((p) => [p.id, p]));
  const followups = typeof followupStore.allView === 'function' ? followupStore.allView() : followupStore.all();
  const items = followups.filter((f) => f.status === 'completed_pending_owner' && f.kind === 'request'
    && active.get(f.target?.projectId)?.requirements?.some((r) => r.id === f.target.requirementId && isOpenRequirement(r)));
  if (!items.length) return completed;
  const { intake } = followupStore.intakeState();
  const byRequirement = new Map();
  for (const f of followups) {
    if (f.status === 'cancelled' || !f.target?.requirementId) continue;
    const key = f.target.requirementId;
    byRequirement.set(key, 1 + (byRequirement.get(key) ?? 0));
  }
  const rows = sessionStore.all();
  const pins = collectPinnedSets(rows);
  const sessions = new Map();
  for (const row of rows) {
    sessions.set(row.id, row);
    if (row.delegate?.sessionId) sessions.set(row.delegate.sessionId, row);
  }
  const latest = new Map();
  for (const event of inbox.list({ limit: 500 })) {
    if (event.sessionId && ['session.returned', 'session.error'].includes(event.kind)) latest.set(event.sessionId, event);
  }
  const iso = new Date(now()).toISOString();
  for (const f of items) {
    const { projectId, requirementId: id } = f.target;
    if (byRequirement.get(id) !== 1) continue;
    const session = sessions.get(f.linkedSessionId);
    if (!session || isSessionRowPinned(session, pins)) continue;
    if (rows.some((s) => s.parentId === session.id && !s.archivedAt && isSessionBusy(s))) continue;
    const project = active.get(projectId);
    const req = project.requirements.find((r) => r.id === id);
    const event = latest.get(session.id);
    if (!reconciliationCoverageGate(intake, f, active).ok) continue;
    if (req.sessionIds?.some((sid) => sessions.get(sid) !== session)
      || (f.linkedSessionIds ?? []).some((sid) => sessions.get(sid) !== session)) continue;
    const body = checkedTransition(f, req, session, event, iso);
    if (!body || decisions.hasOpen(session)) continue;
    const transition = (p) => {
      if (!p || p.archivedAt || p.version !== project.version) return false;
      const changed = changeRequirement(p, { action: 'update', id, body, iso, author: 'monet', belongs: () => false });
      if (changed) { p.version = (p.version ?? 1) + 1; p.updatedAt = iso; }
      return changed;
    };
    try {
      if (!transition(structuredClone(project))) continue;
      if (apply && !projects.mutate((all) => transition(all[projectId]))) continue;
      completed.push(id);
      if (apply) project.version = (project.version ?? 1) + 1;
    } catch (error) {
      // A validation failure is real open work. Store failures retry on the next pass.
      if (![400, 409, 422].includes(error.status)) throw error;
    }
  }
  return completed;
}
