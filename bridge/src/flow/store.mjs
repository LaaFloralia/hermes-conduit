// Requirement flows: one record per owner requirement that is moving from
// intake to the report (schema laa.flow.v1). The pipeline is the only writer;
// every step is a compare-and-set on `state`, so a retried or overlapping step
// cannot move a flow twice.

import { randomBytes } from 'node:crypto';
import { appendFileSync, chmodSync, mkdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { createStateFile } from '../store/sqlite-store.mjs';
import { BridgeError, conflict, notFound } from '../errors.mjs';

export const FLOW_ID = /^flw_[0-9a-f]{12}$/;
export const PACKAGE_ID = /^[A-Za-z0-9_-]{1,24}$/;
export const PACKAGE_STATES = ['waiting', 'running', 'returned', 'blocked', 'verified', 'stopped', 'waived'];
export const FLOW_STATES = ['intake', 'expanding', 'advising', 'designed', 'dispatching', 'verifying', 'awaiting_decision', 'reported', 'failed', 'withdrawn'];
export const CLOSED_STATES = ['reported', 'failed', 'withdrawn'];
export const KEEP_CLOSED_MS = 30 * 86400_000;
export const KEEP_CLOSED_MAX = 100;
export const COMPACT_CLOSED_AFTER_MS = 24 * 60 * 60 * 1000;
const MAX_STEPS = 60;
const COMPACT_PROMPT_CHARS = 500;

const isReopenableFailed = (flow) => flow?.state === 'failed' && flow?.failure?.code === 'package_stopped';

function compactFlowInPlace(flow, time, compactClosedAfterMs) {
  if (!flow || typeof flow !== 'object') return;
  for (const pkg of flow.packages ?? []) {
    if ((pkg.state === 'verified' || pkg.state === 'waived') && pkg.task != null) {
      pkg.task = null;
    }
  }
  if (!CLOSED_STATES.includes(flow.state) || isReopenableFailed(flow)) return;
  if (compactClosedAfterMs < 0) return;
  const updatedMs = Date.parse(flow.updatedAt ?? '');
  if (!Number.isFinite(updatedMs) || time - updatedMs < compactClosedAfterMs) return;
  for (const pkg of flow.packages ?? []) {
    if (pkg.task != null) pkg.task = null;
    if (typeof pkg.prompt === 'string' && pkg.prompt.length > COMPACT_PROMPT_CHARS) {
      pkg.prompt = `${pkg.prompt.slice(0, COMPACT_PROMPT_CHARS - 1)}…`;
    }
  }
}

export function createFlowStore({
  dir,
  now = () => Date.now(),
  keepClosedMax = KEEP_CLOSED_MAX,
  compactClosedAfterMs = COMPACT_CLOSED_AFTER_MS,
}) {
  const stamp = () => new Date(now()).toISOString();
  const file = createStateFile({ file: join(dir, 'requirement-flows.json'), initial: () => ({ flows: {} }), compact: true });
  const archiveFile = join(dir, 'requirement-flows-archive.jsonl');

  function appendArchive(evicted) {
    if (!evicted.length) return;
    const archivedAt = stamp();
    const lines = `${evicted.map((flow) => JSON.stringify({ ...flow, archivedAt })).join('\n')}\n`;
    mkdirSync(dirname(archiveFile), { recursive: true, mode: 0o700 });
    appendFileSync(archiveFile, lines, { mode: 0o600 });
    chmodSync(archiveFile, 0o600);
  }

  function access(fn) {
    try { return fn(); } catch (error) {
      if (error instanceof BridgeError) throw error;
      throw new BridgeError(503, 'flow_store_unavailable', '要件フローの保存先を読み書きできません。', { retryable: true });
    }
  }
  const readView = () => access(() => file.readView().flows ?? {});
  function mutate(fn) {
    return access(() => file.mutate((doc) => {
      doc.flows ??= {};
      const time = now();
      const evicted = [];
      for (const [id, flow] of Object.entries(doc.flows)) {
        if (CLOSED_STATES.includes(flow.state) && time - Date.parse(flow.updatedAt) > KEEP_CLOSED_MS) {
          evicted.push(flow);
          delete doc.flows[id];
          continue;
        }
        compactFlowInPlace(flow, time, compactClosedAfterMs);
      }
      if (keepClosedMax >= 0) {
        const closed = Object.entries(doc.flows)
          .filter(([, flow]) => CLOSED_STATES.includes(flow.state) && !isReopenableFailed(flow));
        if (closed.length > keepClosedMax) {
          closed.sort((a, b) => String(a[1].updatedAt ?? '').localeCompare(String(b[1].updatedAt ?? '')) || a[0].localeCompare(b[0]));
          for (const [id, flow] of closed.slice(0, closed.length - keepClosedMax)) {
            evicted.push(flow);
            delete doc.flows[id];
          }
        }
      }
      if (evicted.length > 0) appendArchive(evicted);
      return structuredClone(fn(doc.flows));
    }));
  }
  function step(flow, state, by, note) {
    flow.steps = [...(flow.steps ?? []), { at: stamp(), state, by, note: note ? [...String(note)].slice(0, 200).join('') : null }].slice(-MAX_STEPS);
    flow.updatedAt = stamp();
  }
  function must(flows, id) {
    const flow = flows[id];
    if (!flow) throw notFound('flow not found');
    return flow;
  }

  return {
    file: file.file,
    get: (id) => { const flow = readView()[id]; return flow ? structuredClone(flow) : null; },
    listView({ state = null, projectId = null, open = false } = {}) {
      return Object.values(readView())
        .filter((flow) => (!state || flow.state === state) && (!projectId || flow.projectId === projectId)
          && (!open || !CLOSED_STATES.includes(flow.state)))
        .sort((a, b) => a.createdAt.localeCompare(b.createdAt));
    },
    list(filter = {}) {
      return structuredClone(this.listView(filter));
    },
    // Idempotent per (projectId, requestId) and per active (projectId, requirementId):
    // the same owner request or already-running requirement starts one open flow.
    create(input) {
      return mutate((flows) => {
        const existing = Object.values(flows).find((flow) => flow.projectId === input.projectId && flow.requestId === input.requestId && flow.state !== 'withdrawn');
        if (existing) {
          if (existing.request.title !== input.request.title) throw conflict('flow_request_conflict', 'requestId was used for a different requirement');
          return { flow: existing, created: false };
        }
        if (input.requirementId) {
          const activeForRequirement = Object.values(flows).find((flow) =>
            flow.projectId === input.projectId
            && !CLOSED_STATES.includes(flow.state)
            && (flow.requirementId === input.requirementId
              || (Array.isArray(flow.requirementIds) && flow.requirementIds.includes(input.requirementId))));
          if (activeForRequirement) {
            return { flow: activeForRequirement, created: false };
          }
        }
        const at = stamp();
        const flow = {
          schema: 'laa.flow.v1', id: `flw_${randomBytes(6).toString('hex')}`, requestId: input.requestId, projectId: input.projectId,
          ...(input.requirementId ? { requirementId: input.requirementId } : {}),
          state: 'intake', size: input.size, risk: input.risk, request: input.request, dryStaff: input.dryStaff === true,
          requirementIds: [], staff: [], advisor: null, design: null, packages: [], decisions: [], failure: null, retryAt: null,
          steps: [{ at, state: 'intake', by: input.by ?? 'monet', note: null }], createdAt: at, updatedAt: at, reportedAt: null, report: null,
        };
        flows[flow.id] = flow;
        return { flow, created: true };
      });
    },
    // Compare-and-set: applies `patch` and moves `from` → `to` only when the flow
    // is still in `from`. Returns { flow, moved }. `to === from` records progress
    // inside a state without a step entry.
    advance(id, from, to, patch = {}, { by = 'bridge', note = null } = {}) {
      return mutate((flows) => {
        const flow = must(flows, id);
        const allowed = Array.isArray(from) ? from : [from];
        if (!allowed.includes(flow.state)) return { flow, moved: false };
        const next = typeof patch === 'function' ? patch(flow) ?? {} : patch;
        Object.assign(flow, next);
        if (to !== flow.state) { flow.state = to; step(flow, to, by, note); } else flow.updatedAt = stamp();
        return { flow, moved: true };
      });
    },
    // Edit one package (or one staff row) under the lock; `fn` mutates the row.
    setPackage(id, packageId, fn) {
      return mutate((flows) => {
        const flow = must(flows, id);
        const pkg = flow.packages.find((item) => item.id === packageId);
        if (!pkg) throw notFound('flow package not found');
        fn(pkg, flow);
        flow.updatedAt = stamp();
        return flow;
      });
    },
    setStaff(id, role, patch) {
      return mutate((flows) => {
        const flow = must(flows, id);
        const row = flow.staff.find((item) => item.role === role);
        if (row) Object.assign(row, patch);
        flow.updatedAt = stamp();
        return flow;
      });
    },
    update(id, fn) {
      return mutate((flows) => { const flow = must(flows, id); fn(flow); flow.updatedAt = stamp(); return flow; });
    },
  };
}
