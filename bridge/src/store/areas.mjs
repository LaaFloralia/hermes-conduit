// Projections between one JSON state document and its bridge.db rows.
//
// `toRows(doc)` splits a document into table rows plus the top-level fields
// that are not row collections (`extra`). `fromRows(read)` rebuilds the same
// document from the tables, so shadow-read can prove the mirror is lossless
// before the JSON files stop being the source of truth.
//
// Every row carries `id`, `ord` and the record itself as `record`; the other
// keys are the typed columns of its table. `scope` (when set) is the parent key
// the table rows belong to, so a rebuild can group children (requirements by
// project).

import { createHash } from 'node:crypto';
import { basename } from 'node:path';

export const sha256 = (text) => createHash('sha256').update(text).digest('hex');

const DECISION_REF = /\bdec_[0-9a-f]{16}\b/g;
const str = (value) => (typeof value === 'string' && value ? value : null);

function entries(collection) {
  if (Array.isArray(collection)) return collection.map((record, ord) => [record?.id, record, ord]);
  if (collection && typeof collection === 'object') return Object.entries(collection).map(([key, record], ord) => [key, record, ord]);
  return [];
}

function omit(record, keys) {
  const out = {};
  for (const [key, value] of Object.entries(record)) if (!keys.includes(key)) out[key] = value;
  return out;
}

// Legacy acceptance items carry a free-form shell `check`; items without one
// cannot be run by code and go to a person (Monet / Iris) as human_visual.
export function acceptanceRows(projectId, requirement) {
  const items = Array.isArray(requirement.acceptance) ? requirement.acceptance : [];
  return items.filter((item) => item && typeof item.id === 'string').map((item) => {
    const type = typeof item.type === 'string' ? item.type : (typeof item.check === 'string' && item.check ? 'command' : 'human_visual');
    return {
      project_id: projectId,
      requirement_id: requirement.id,
      check_id: item.id,
      type,
      text: str(item.text),
      command: str(item.check ?? item.run),
      expect_exit: Number.isInteger(item.expectExit) ? item.expectExit : (type === 'command' ? 0 : null),
      status: ['open', 'passed', 'failed'].includes(item.status) ? item.status : 'open',
      checked_at: str(item.checkedAt),
      evidence_hash: str(item.evidence?.contentHash),
    };
  });
}

export function decisionLinks(projectId, requirement) {
  const text = [requirement.note, requirement.details, requirement.verificationNote, requirement.approvalReason]
    .filter((value) => typeof value === 'string').join('\n');
  const ids = new Set(text.match(DECISION_REF) ?? []);
  if (typeof requirement.decisionId === 'string') ids.add(requirement.decisionId);
  return [...ids].map((decisionId) => ({
    decision_id: decisionId,
    project_id: projectId,
    requirement_id: requirement.id,
    source: decisionId === requirement.decisionId ? 'explicit' : 'note',
  }));
}

const projects = {
  area: 'projects',
  file: 'projects.json',
  tables: ['projects', 'requirements'],
  toRows(doc) {
    const rows = { projects: [], requirements: [] };
    for (const [id, project, ord] of entries(doc.projects)) {
      if (!project || typeof project !== 'object') continue;
      const hasRequirements = Object.hasOwn(project, 'requirements');
      rows.projects.push({ id, ord, record: { ...omit(project, ['requirements']), ...(hasRequirements ? { requirements: [] } : {}) },
        name: str(project.name), archived_at: str(project.archivedAt) });
      for (const [rid, requirement, rord] of entries(project.requirements)) {
        if (!requirement || typeof requirement !== 'object') continue;
        rows.requirements.push({ id: rid, ord: rord, scope: id, record: requirement,
          project_id: id, status: requirement.status, withdrawn_at: str(requirement.withdrawnAt),
          verified_by: str(requirement.verifiedBy), verified_at: str(requirement.verifiedAt), flow_id: str(requirement.flowId) });
      }
    }
    return { rows, extra: omit(doc, ['schema', 'projects']) };
  },
  fromRows({ schema, extra, rows }) {
    const doc = { schema, ...extra, projects: {} };
    for (const row of rows.projects) doc.projects[row.id] = row.record;
    for (const row of rows.requirements) doc.projects[row.scope]?.requirements?.push(row.record);
    return doc;
  },
};

const decisions = {
  area: 'decisions',
  file: 'decisions.json',
  tables: ['decisions'],
  toRows(doc) {
    return {
      rows: { decisions: entries(doc.records).map(([id, record, ord]) => ({ id, ord, record,
        status: record.status, category: str(record.category), request_id: str(record.requestId),
        created_at: str(record.createdAt), updated_at: str(record.updatedAt) })) },
      extra: omit(doc, ['schema', 'records']),
    };
  },
  fromRows({ schema, extra, rows }) {
    return { schema, ...extra, records: rows.decisions.map((row) => row.record) };
  },
};

const followups = {
  area: 'followups',
  file: 'all-staff-followups.json',
  tables: ['followups'],
  toRows(doc) {
    return {
      rows: { followups: entries(doc.items).map(([id, record, ord]) => ({ id, ord, record,
        status: record.status, trigger_type: str(record.trigger?.type), target_project_id: str(record.target?.projectId),
        target_requirement_id: str(record.target?.requirementId), linked_session_id: str(record.linkedSessionId) })) },
      extra: omit(doc, ['schema', 'items']),
    };
  },
  fromRows({ schema, extra, rows }) {
    return { schema, ...extra, items: rows.followups.map((row) => row.record) };
  },
};

const inbox = {
  area: 'inbox',
  file: 'monet-inbox.json',
  tables: ['inbox_events'],
  toRows(doc) {
    return {
      rows: { inbox_events: entries(doc.events).map(([id, record, ord]) => ({ id, ord, record,
        kind: record.kind, state: record.state, handler: str(record.handler), session_id: str(record.sessionId),
        decision_id: str(record.decisionId), requirement_id: str(record.requirementId),
        verdict: str(record.verdict?.verdict), at: str(record.at) })) },
      extra: omit(doc, ['schema', 'events']),
    };
  },
  fromRows({ schema, extra, rows }) {
    return { schema, ...extra, events: rows.inbox_events.map((row) => row.record) };
  },
};

const flows = {
  area: 'flows',
  file: 'requirement-flows.json',
  tables: ['flows'],
  toRows(doc) {
    return {
      rows: { flows: entries(doc.flows).map(([id, record, ord]) => ({ id, ord, record, state: record.state, project_id: str(record.projectId) })) },
      extra: omit(doc, ['schema', 'flows']),
    };
  },
  fromRows({ schema, extra, rows }) {
    const doc = { schema, ...extra, flows: {} };
    for (const row of rows.flows) doc.flows[row.id] = row.record;
    return doc;
  },
};

const sessions = {
  area: 'sessions',
  file: 'sessions.json',
  tables: ['sessions', 'session_streams'],
  // Streams change on every turn; auditing each would flood state_events.
  unaudited: ['session_streams'],
  toRows(doc) {
    return {
      rows: {
        sessions: entries(doc.sessions).map(([id, record, ord]) => ({ id, ord, record,
          phase: str(record.phase), daemon_status: str(record.daemonStatus), archived_at: str(record.archivedAt),
          project_id: str(record.projectId), delegate_session_id: str(record.delegate?.sessionId)?.toLowerCase() ?? null })),
        session_streams: entries(doc.streams).map(([id, record, ord]) => ({ id, ord, record,
          last_seq: Number.isSafeInteger(record?.lastSeq) ? record.lastSeq : null })),
      },
      extra: omit(doc, ['schema', 'sessions', 'streams']),
    };
  },
  fromRows({ schema, extra, rows }) {
    const doc = { schema, ...extra, sessions: {}, streams: {} };
    for (const row of rows.sessions) doc.sessions[row.id] = row.record;
    for (const row of rows.session_streams) doc.streams[row.id] = row.record;
    return doc;
  },
};

export const AREAS = Object.freeze([projects, decisions, followups, inbox, flows, sessions]);
const BY_FILE = new Map(AREAS.map((area) => [area.file, area]));

export function areaForFile(file) {
  return BY_FILE.get(basename(file)) ?? null;
}

// The typed column names of a table (everything a row carries except bookkeeping).
export function columnsOf(row) {
  return Object.keys(row).filter((key) => !['id', 'ord', 'record', 'scope'].includes(key));
}
