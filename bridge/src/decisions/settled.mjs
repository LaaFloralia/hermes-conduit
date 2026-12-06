// Board items a requirement flow raised carry no asking conversation
// (`source.paseoAgentId` is null) and no deadline, so the asker check and the
// expiry never close them: only an answer or an explicit flow withdraw did.
// When the work they asked about has settled, they leave the board instead of
// waiting for the owner to ask for a cleanup (J27, 2026-12-05).
//
// Pure: the caller reads each store once per pass and passes the rows in.

export const FLOW_SETTLED = 'flow_settled';
const CLOSED_FLOW = new Set(['reported', 'failed', 'withdrawn']);

// `requirement(projectId, id)` returns the stored row (withdrawn rows included)
// or null when it cannot tell; an unknown requirement never settles anything.
//
// Returns Map(decisionId → cause): 'flow_closed', 'package_settled' or
// 'requirement_settled'. What stays:
// - a design decision of a live flow: it gates the dispatch of the packages;
// - a verdict decision whose package still exists unverified under a live flow
//   and an unsettled requirement: it gates that package's return;
// - an owner- or agent-raised item no flow and no inbox event links;
// - anything not open (answered items in delivery, withdrawn, expired).
export function settledFlowDecisions({ records, flows = [], events = [], requirement = () => null }) {
  const out = new Map();
  const open = new Set((records ?? []).filter((r) => r?.status === 'open').map((r) => r.id));
  if (!open.size) return out;
  const flowById = new Map(flows.filter((flow) => flow?.id).map((flow) => [flow.id, flow]));
  const rows = new Map();
  const requirementSettled = (projectId, id) => {
    if (!projectId || !id) return false;
    const key = `${projectId}\u0000${id}`;
    if (!rows.has(key)) {
      let row = null;
      try { row = requirement(projectId, id) ?? null; } catch { row = null; }
      rows.set(key, Boolean(row && (row.withdrawnAt || row.status === 'completed')));
    }
    return rows.get(key);
  };
  const packageCause = (flow, packageId, requirementId = null) => {
    if (CLOSED_FLOW.has(flow.state)) return 'flow_closed';
    if (!packageId) return requirementSettled(flow.projectId, requirementId) ? 'requirement_settled' : null;
    const pkg = (flow.packages ?? []).find((item) => item.id === packageId);
    if (!pkg || pkg.state === 'verified' || pkg.state === 'stopped' || pkg.state === 'waived') return 'package_settled';
    return requirementSettled(flow.projectId, pkg.requirementId) ? 'requirement_settled' : null;
  };
  // A flow's own record is authoritative for the decisions it lists.
  const listed = new Set();
  for (const flow of flowById.values()) {
    for (const entry of flow.decisions ?? []) {
      if (!entry?.id) continue;
      listed.add(entry.id);
      if (entry.answer !== null || entry.settled || !open.has(entry.id) || out.has(entry.id)) continue;
      const cause = entry.packageId ? packageCause(flow, entry.packageId) : CLOSED_FLOW.has(flow.state) ? 'flow_closed' : null;
      if (cause) out.set(entry.id, cause);
    }
  }
  // Decisions an inbox event raised itself (an unverifiable return, a verdict
  // outside a flow's decision list); `decision.*` events only echo the board.
  for (const event of events) {
    const id = event?.decisionId;
    if (!id || String(event.kind ?? '').startsWith('decision.') || !open.has(id) || listed.has(id) || out.has(id)) continue;
    let cause = null;
    if (event.flowId) {
      const flow = flowById.get(event.flowId);
      // Closed flows are pruned from the store some days after they close.
      cause = flow ? packageCause(flow, event.packageId ?? null, event.requirementId ?? null) : 'flow_closed';
    } else if (requirementSettled(event.projectId, event.requirementId)) cause = 'requirement_settled';
    if (cause) out.set(id, cause);
  }
  return out;
}
