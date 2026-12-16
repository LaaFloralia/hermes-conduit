// Session records and their per-session event journal.
//
// Records and journal live in one JSON document so a phase change and the event
// that describes it commit together: a crash cannot leave an event for a change
// that was not stored (or the other way round). Events are kept for 24 hours
// (BRIDGE.md section 9). Sequence numbers keep counting after old events are
// pruned, so a cursor below `oldestSeq` is an explicit gap and never a silent
// "no new events".

import { skipWrite } from '../routes/state-file.mjs';
import { createStateFile } from '../store/sqlite-store.mjs';
import { conflict, notFound } from '../errors.mjs';

export const SESSION_SCHEMA = 1;
export const SESSION_ID_PATTERN = /^ses_[0-9a-f]{16}$/;
export const EVENT_RETENTION_MS = 24 * 60 * 60 * 1000;
export const COMPACT_ARCHIVED_AFTER_MS = 24 * 60 * 60 * 1000;
export const PRUNE_DELETED_AFTER_MS = 30 * 24 * 60 * 60 * 1000;
const COMPACT_RESULT_MAX_CHARS = 512;

function deepEqual(a, b) {
  if (Object.is(a, b)) return true;
  if (a === null || b === null || typeof a !== 'object' || typeof b !== 'object') return false;
  if (Array.isArray(a) !== Array.isArray(b)) return false;
  if (Array.isArray(a)) {
    if (a.length !== b.length) return false;
    for (let i = 0; i < a.length; i += 1) {
      if (!deepEqual(a[i], b[i])) return false;
    }
    return true;
  }
  const keysA = Object.keys(a);
  const keysB = Object.keys(b);
  if (keysA.length !== keysB.length) return false;
  for (const key of keysA) {
    if (!Object.hasOwn(b, key) || !deepEqual(a[key], b[key])) return false;
  }
  return true;
}

function sessionsMeaningfullyEqual(previous, current) {
  if (previous === current) return true;
  if (!previous || !current) return false;
  const keys = new Set([...Object.keys(previous), ...Object.keys(current)]);
  for (const key of keys) {
    if (key === 'observedAt') continue;
    if (!deepEqual(previous[key], current[key])) return false;
  }
  return true;
}

// No pending request on either side is no change, whether a row stores the
// empty summary or none at all (older and compacted rows have none).
export function pendingChanged(previous, current) {
  const empty = (pending) => pending == null || (pending.count ?? 0) === 0;
  if (empty(previous) && empty(current)) return false;
  return previous?.hash !== current?.hash;
}

export function createSessionStore({
  file,
  now = () => Date.now(),
  retentionMs = EVENT_RETENTION_MS,
  compactArchivedAfterMs = COMPACT_ARCHIVED_AFTER_MS,
  pruneDeletedAfterMs = PRUNE_DELETED_AFTER_MS,
}) {
  const state = createStateFile({
    file,
    schema: SESSION_SCHEMA,
    initial: () => ({ sessions: {}, streams: {} }),
    compact: true,
  });

  function cutoff() {
    return now() - retentionMs;
  }

  function liveStreamEvents(stream, limit) {
    const events = stream?.events;
    if (!Array.isArray(events) || events.length === 0) return [];
    return events.filter((event) => Date.parse(event.occurredAt) >= limit);
  }

  function effectiveStream(doc, id, limit) {
    const stream = doc.streams?.[id];
    if (!stream) return { stream: null, events: [] };
    const events = liveStreamEvents(stream, limit);
    if (events.length === 0 && doc.sessions?.[id] === undefined) {
      return { stream: null, events: [] };
    }
    return { stream, events };
  }

  function archivedTimestampMs(row) {
    const raw = row?.archivedAt ?? row?.daemonArchivedAt ?? row?.daemonDeletedAt ?? null;
    if (typeof raw !== 'string' || !raw) return NaN;
    return Date.parse(raw);
  }

  function compactArchivedRow(row) {
    let changed = false;
    if (row.initialInstruction !== undefined) {
      delete row.initialInstruction;
      changed = true;
    }
    if (Array.isArray(row.outbox) && row.outbox.length > 0) {
      const kept = row.outbox.filter((entry) => entry && entry.status !== 'sent');
      if (kept.length !== row.outbox.length) {
        if (kept.length > 0) row.outbox = kept;
        else delete row.outbox;
        changed = true;
      }
    }
    if (Array.isArray(row.modelLog) && row.modelLog.length > 1) {
      row.modelLog = [row.modelLog[row.modelLog.length - 1]];
      changed = true;
    }
    // `pending` stays: it is a small summary, and the directory sync compares
    // its hash. Clearing it made every sync see a change on every old archived
    // row, append a no-op phase event and rewrite the whole file (2026-12-08).
    if (typeof row.result === 'string' && row.result.length > COMPACT_RESULT_MAX_CHARS) {
      row.result = `${row.result.slice(0, COMPACT_RESULT_MAX_CHARS - 1)}…`;
      changed = true;
    }
    return changed;
  }

  // A phase event whose phase did not change, on a long-archived session, says
  // nothing a reader can act on. The loop fixed above wrote one per row per
  // sync; drop that residue (lastSeq stays, so cursors still detect gaps).
  function dropNoopPhaseEvents(stream) {
    const events = stream?.events;
    if (!Array.isArray(events) || events.length === 0) return false;
    const kept = events.filter((event) => !(event?.type === 'session.phase'
      && event.payload?.phase === event.payload?.previous));
    if (kept.length === events.length) return false;
    stream.events = kept;
    return true;
  }

  function rowNeedsCompaction(row) {
    if (row.initialInstruction !== undefined) return true;
    if (Array.isArray(row.outbox) && row.outbox.some((entry) => !entry || entry.status === 'sent')) return true;
    if (Array.isArray(row.modelLog) && row.modelLog.length > 1) return true;
    if (typeof row.result === 'string' && row.result.length > COMPACT_RESULT_MAX_CHARS) return true;
    return false;
  }

  function hasNoopPhaseEvents(stream) {
    const events = stream?.events;
    if (!Array.isArray(events) || events.length === 0) return false;
    return events.some((event) => event?.type === 'session.phase'
      && event.payload?.phase === event.payload?.previous);
  }

  const DELETED_ACTIVE_PHASES = new Set(['starting', 'queued', 'running', 'awaiting_review', 'awaiting_decision']);

  function isLegacyStuckTombstonePhase(row) {
    if (!row || row.favorite === true) return false;
    if (row.daemonDeletedAt && DELETED_ACTIVE_PHASES.has(row.phase)) return true;
    return row.phase === 'awaiting_review' && Boolean(row.daemonArchivedAt || row.daemonDeletedAt);
  }

  function needsDaemonTombstoneReconcile(row) {
    if (!row || row.favorite === true) return false;
    if (!(row.daemonArchivedAt || row.daemonDeletedAt)) return false;
    return isLegacyStuckTombstonePhase(row) || !row.archivedAt;
  }

  function reconcileDaemonTombstoneRow(row) {
    if (!needsDaemonTombstoneReconcile(row)) return false;
    let changed = false;
    const tombstoneAt = row.daemonArchivedAt ?? row.daemonDeletedAt;
    if (!row.archivedAt && tombstoneAt) {
      row.archivedAt = tombstoneAt;
      if (!row.archiveSource) row.archiveSource = 'daemon_reconciled';
      changed = true;
    }
    if (isLegacyStuckTombstonePhase(row)) {
      row.phase = 'closed';
      changed = true;
    }
    return changed;
  }

  // Read-only check matching `prune(doc)`: lets steady-state unchanged syncs
  // and observations skip `state.mutate()` entirely (avoiding a full multi-MB
  // structuredClone of sessions.json when nothing would change).
  function needsPrune(doc) {
    const nowMs = now();
    const limit = nowMs - retentionMs;
    const compactCutoff = compactArchivedAfterMs >= 0 ? nowMs - compactArchivedAfterMs : -Infinity;
    const deletedCutoff = pruneDeletedAfterMs >= 0 ? nowMs - pruneDeletedAfterMs : -Infinity;
    if (!doc.sessions || !doc.streams) return true;
    for (const [id, row] of Object.entries(doc.sessions)) {
      if (!row || row.favorite === true) continue;
      if (row.daemonDeletedAt && pruneDeletedAfterMs >= 0) {
        const delMs = Date.parse(row.daemonDeletedAt);
        if (Number.isFinite(delMs) && delMs <= deletedCutoff) return true;
      }
      if (isLegacyStuckTombstonePhase(row)) return true;
      if (row.archivedAt || row.daemonArchivedAt || row.daemonDeletedAt) {
        if (hasNoopPhaseEvents(doc.streams[id])) return true;
        if (compactArchivedAfterMs >= 0) {
          const archMs = archivedTimestampMs(row);
          if (Number.isFinite(archMs) && archMs <= compactCutoff && rowNeedsCompaction(row)) return true;
        }
      }
    }
    for (const [id, stream] of Object.entries(doc.streams)) {
      const orig = stream.events ?? [];
      if (orig.some((event) => !(Date.parse(event.occurredAt) >= limit))) return true;
      if (orig.length === 0 && doc.sessions[id] === undefined) return true;
    }
    return false;
  }

  // Pruning never removes a stream's lastSeq while its session exists: a cursor
  // issued before the prune must still be recognisable as expired instead of
  // looking like "new stream". Old archived/deleted non-favorite sessions have
  // bulky payloads compacted in place so sessions.json stays bounded while
  // preserving identity, dedup digests, and Paseo directory reconciliation.
  function prune(doc) {
    const nowMs = now();
    const limit = nowMs - retentionMs;
    const compactCutoff = compactArchivedAfterMs >= 0 ? nowMs - compactArchivedAfterMs : -Infinity;
    const deletedCutoff = pruneDeletedAfterMs >= 0 ? nowMs - pruneDeletedAfterMs : -Infinity;
    let pruned = false;
    if (!doc.sessions) { doc.sessions = {}; pruned = true; }
    if (!doc.streams) { doc.streams = {}; pruned = true; }
    for (const [id, row] of Object.entries(doc.sessions)) {
      if (!row || row.favorite === true) continue;
      if (row.daemonDeletedAt && pruneDeletedAfterMs >= 0) {
        const delMs = Date.parse(row.daemonDeletedAt);
        if (Number.isFinite(delMs) && delMs <= deletedCutoff) {
          delete doc.sessions[id];
          pruned = true;
          continue;
        }
      }
      if (isLegacyStuckTombstonePhase(row)) {
        if (reconcileDaemonTombstoneRow(row)) pruned = true;
      }
      if (row.archivedAt || row.daemonArchivedAt || row.daemonDeletedAt) {
        if (dropNoopPhaseEvents(doc.streams[id])) pruned = true;
        if (compactArchivedAfterMs >= 0) {
          const archMs = archivedTimestampMs(row);
          if (Number.isFinite(archMs) && archMs <= compactCutoff) {
            if (compactArchivedRow(row)) pruned = true;
          }
        }
      }
    }
    for (const [id, stream] of Object.entries(doc.streams)) {
      const orig = stream.events ?? [];
      const events = orig.filter((event) => Date.parse(event.occurredAt) >= limit);
      if (events.length !== orig.length) {
        stream.events = events;
        pruned = true;
      }
      if (events.length === 0 && doc.sessions[id] === undefined) {
        delete doc.streams[id];
        pruned = true;
      }
    }
    return pruned;
  }

  function readEvents(doc, id, { afterSeq = 0, limit = 100 } = {}) {
    const { stream, events: live } = effectiveStream(doc, id, cutoff());
    const events = live.filter((event) => event.seq > afterSeq);
    return {
      items: events.slice(0, limit),
      headSeq: stream?.lastSeq ?? 0,
      oldestSeq: events[0]?.seq ?? (stream?.lastSeq ?? 0) + 1,
    };
  }

  return {
    file,
    get(id) {
      const doc = state.readView();
      return doc.sessions?.[id] ?? null;
    },
    all() {
      const doc = state.readView();
      return Object.values(doc.sessions ?? {});
    },
    // One-shot reconciliation of legacy unpinned rows already archived or deleted in
    // Paseo/daemon that remained stuck with `phase === 'awaiting_review'` and `archivedAt === null`.
    // Never touches pinned (`favorite === true`) or live unarchived sessions. Idempotent.
    reconcileDaemonTombstones() {
      const view = state.readView();
      let pending = 0;
      for (const row of Object.values(view.sessions ?? {})) {
        if (isLegacyStuckTombstonePhase(row)) {
          pending += 1;
        }
      }
      if (pending === 0) return { reconciled: 0 };
      return state.mutate((doc, controls) => {
        let reconciled = 0;
        for (const row of Object.values(doc.sessions ?? {})) {
          if (isLegacyStuckTombstonePhase(row)) {
            if (reconcileDaemonTombstoneRow(row)) reconciled += 1;
          }
        }
        if (reconciled === 0) controls.skipWrite();
        return { reconciled };
      });
    },
    // Distinguishes live unarchived `awaiting_review` sessions from legacy daemon tombstones
    // and pin-protected sessions so backlog metrics never conflate ghost rows with live work.
    backlogSummary() {
      const rows = Object.values(state.readView().sessions ?? {});
      let liveAwaitingReviewUnpinned = 0;
      let liveAwaitingReviewPinned = 0;
      let legacyDaemonTombstoneAwaitingReview = 0;
      let unarchivedStoppedUnpinned = 0;
      let pinnedProtected = 0;
      for (const row of rows) {
        if (!row) continue;
        const isPinned = row.favorite === true;
        if (isPinned && !row.archivedAt && !row.daemonArchivedAt && !row.daemonDeletedAt) pinnedProtected += 1;
        if (row.archivedAt) continue;
        const isTombstone = Boolean(row.daemonArchivedAt || row.daemonDeletedAt);
        if (row.phase === 'awaiting_review') {
          if (isTombstone) legacyDaemonTombstoneAwaitingReview += 1;
          else if (isPinned) liveAwaitingReviewPinned += 1;
          else liveAwaitingReviewUnpinned += 1;
        } else if (row.phase === 'stopped' && !isTombstone && !isPinned) {
          unarchivedStoppedUnpinned += 1;
        }
      }
      return {
        liveAwaitingReviewUnpinned,
        liveAwaitingReviewPinned,
        legacyDaemonTombstoneAwaitingReview,
        unarchivedStoppedUnpinned,
        pinnedProtected,
      };
    },
    // Create a session and its first events atomically. Returns
    // `{record, created}`; a retried create for the same id returns the record
    // that already exists instead of producing a second session.
    create({ record, events = [] }) {
      return state.mutate((doc) => {
        const pruned = prune(doc);
        const existing = doc.sessions?.[record.id];
        if (existing) {
          const result = { record: existing, created: false };
          return pruned ? result : skipWrite(result);
        }
        const stream = (doc.streams[record.id] ??= { lastSeq: 0, events: [] });
        doc.sessions[record.id] = record;
        for (const event of events) {
          const seq = ++stream.lastSeq;
          stream.events.push({
            seq,
            type: event.type,
            version: record.version ?? 1,
            occurredAt: new Date(now()).toISOString(),
            payload: event.payload ?? {},
          });
        }
        return { record, created: true };
      }, { tag: record.id });
    },
    // Apply an observation or an operation: `mutate(record)` may edit the
    // record in place and returns the events to append. Version increments once
    // per change set; when `skipIfUnchanged` is set, unchanged observations
    // skip cloning/rewriting the entire sessions.json document.
    update(id, mutate, { skipIfUnchanged = false, touchUpdatedAt = true } = {}) {
      if (skipIfUnchanged) {
        const view = state.readView();
        const existing = view.sessions?.[id];
        if (!existing) {
          if (!needsPrune(view)) return null;
        } else {
          const candidate = structuredClone(existing);
          const previewEvents = mutate(candidate) ?? [];
          if (previewEvents.length === 0 && sessionsMeaningfullyEqual(existing, candidate) && !needsPrune(view)) {
            return { record: existing, events: [], skippedWrite: true };
          }
        }
      }
      return state.mutate((doc) => {
        const pruned = prune(doc);
        const record = doc.sessions?.[id];
        if (!record) return pruned ? null : skipWrite(null);
        const before = skipIfUnchanged ? structuredClone(record) : null;
        const stream = (doc.streams[id] ??= { lastSeq: 0, events: [] });
        const events = mutate(record) ?? [];
        if (skipIfUnchanged && !pruned && events.length === 0 && sessionsMeaningfullyEqual(before, record)) {
          return skipWrite({ record, events: [], skippedWrite: true });
        }
        const appended = [];
        if (events.length > 0) {
          record.version = (record.version ?? 1) + 1;
          for (const event of events) {
            const seq = ++stream.lastSeq;
            const entry = {
              seq,
              type: event.type,
              version: record.version,
              occurredAt: new Date(now()).toISOString(),
              payload: event.payload ?? {},
            };
            stream.events.push(entry);
            appended.push(entry);
          }
        }
        if (touchUpdatedAt || events.length > 0) {
          record.updatedAt = new Date(now()).toISOString();
        }
        return { record, events: appended };
      }, { tag: id });
    },
    backfillProjects(defaultId) {
      if (!Object.values(state.readView().sessions ?? {}).some((row) => !row.projectId)) return;
      state.mutate((doc, controls) => {
        const rows = doc.sessions ?? {};
        let changed = false;
        const inherit = (row, seen = new Set()) => {
          if (row.projectId) return row.projectId;
          changed = true;
          if (seen.has(row.id)) return defaultId;
          seen.add(row.id);
          const parent = rows[row.parentId];
          row.launchProjectId ??= null;
          return row.projectId = parent ? inherit(parent, seen) : defaultId;
        };
        for (const row of Object.values(rows)) inherit(row);
        if (!changed) controls.skipWrite();
      });
    },
    moveProject(id, projectId, validate) {
      return state.mutate((doc) => {
        prune(doc);
        const root = doc.sessions[id];
        if (!root || root.daemonDeletedAt) throw notFound('session not found');
        const parent = doc.sessions[root.parentId];
        if (parent && parent.projectId !== projectId) {
          throw conflict('parent_project_mismatch', 'move the parent session to move its children');
        }
        const byParent = new Map();
        for (const row of Object.values(doc.sessions)) {
          if (!row.parentId) continue;
          if (!byParent.has(row.parentId)) byParent.set(row.parentId, []);
          byParent.get(row.parentId).push(row);
        }
        const moving = [root];
        const rows = new Set([id]);
        for (const row of moving) for (const child of byParent.get(row.id) ?? []) {
          if (rows.has(child.id)) continue;
          moving.push(child);
          rows.add(child.id);
        }
        validate({ root, moving, rows });
        const iso = new Date(now()).toISOString();
        for (const row of moving) {
          if (row.projectId === projectId) continue;
          if (!Object.hasOwn(row, 'launchProjectId')) row.launchProjectId = row.projectId ?? null;
          row.projectId = projectId;
          row.version = (row.version ?? 1) + 1;
          row.updatedAt = iso;
          const stream = (doc.streams[row.id] ??= { lastSeq: 0, events: [] });
          stream.events.push({ seq: ++stream.lastSeq, type: 'session.project', version: row.version,
            occurredAt: iso, payload: { projectId } });
        }
        return root;
      }, { tag: id });
    },
    // One atomic directory snapshot, rather than rewriting the complete file
    // once per agent. Directory input contains metadata only.
    importDirectory(rows) {
      const incoming = new Map(rows.map((row) => [row.id, row]));
      function buildImported(sessionsMap, row) {
        function importedProject(target, seen = new Set()) {
          const stored = sessionsMap[target.id];
          if (stored?.projectId) return stored.projectId;
          if (seen.has(target.id)) return target.projectId;
          seen.add(target.id);
          const parent = sessionsMap[target.parentId] ?? incoming.get(target.parentId);
          return parent ? importedProject(parent, seen) : target.projectId;
        }
        const previous = sessionsMap[row.id];
        const current = previous ? { ...previous, ...row,
          // A sync that could not read Paseo's pin leaves the local choice
          // alone; only a known value replaces it.
          favorite: row.favorite === undefined ? previous.favorite === true : row.favorite === true,
          // Paseo decides: a session it brought back is back here too.
          archivedAt: ((previous.daemonArchivedAt && !row.daemonArchivedAt)
            || (previous.archiveSource === 'daemon_reconciled' && !row.daemonArchivedAt))
            ? null
            : previous.archivedAt,
          ...(previous.archiveSource === 'daemon_reconciled' && !row.daemonArchivedAt ? { archiveSource: null } : {}),
          // The agent is in Paseo's directory again, so an earlier "gone from
          // Paseo" mark no longer describes it.
          daemonDeletedAt: null,
          // A read without a feature list says nothing about Fast support.
          fastAvailable: row.fastAvailable === undefined ? previous.fastAvailable : row.fastAvailable,
          name: previous.nameSource === 'owner' ? previous.name : row.name,
          nameSource: previous.nameSource === 'owner' ? 'owner' : 'agent',
          requested: previous.requested ?? row.requested,
          delegate: previous.delegate ?? row.delegate,
          requestId: previous.requestId ?? row.requestId,
          source: previous.source ?? row.source,
          projectId: importedProject(row),
        } : { ...row, favorite: row.favorite === true, daemonDeletedAt: row.daemonDeletedAt ?? null, projectId: importedProject(row) };
        if (previous?.stopRequestedAt) current.phase = previous.phase;
        if (current.favorite !== true && current.daemonArchivedAt && current.phase === 'awaiting_review') {
          current.phase = 'closed';
          if (!current.archivedAt) {
            current.archivedAt = current.daemonArchivedAt;
            if (!current.archiveSource) current.archiveSource = 'daemon_reconciled';
          }
        }
        const changed = previous && (previous.phase !== current.phase || pendingChanged(previous.pending, current.pending) || (current.requiresAttention && previous.attentionTimestamp !== current.attentionTimestamp));
        return { previous, current, changed };
      }

      // Fast read-only pre-check: avoid a full multi-MB structuredClone of
      // sessions.json and lockfile I/O when nothing in the directory changed
      // and nothing needs pruning.
      const view = state.readView();
      if (!needsPrune(view)) {
        const viewSessions = view.sessions ?? {};
        let anyDirty = false;
        for (const row of rows) {
          const { previous, current, changed } = buildImported(viewSessions, row);
          if (!previous || changed || !sessionsMeaningfullyEqual(previous, current)) {
            anyDirty = true;
            break;
          }
        }
        if (!anyDirty) return [];
      }

      return state.mutate((doc, controls) => {
        const pruned = prune(doc);
        let dirty = pruned;
        const transitions = [];
        for (const row of rows) {
          const { previous, current, changed } = buildImported(doc.sessions, row);
          if (changed) {
            const stream = (doc.streams[row.id] ??= { lastSeq: 0, events: [] });
            current.version = (previous.version ?? 1) + 1;
            stream.events.push({ seq: ++stream.lastSeq, type: 'session.phase', version: current.version,
              occurredAt: new Date(now()).toISOString(), payload: { phase: current.phase, previous: previous.phase } });
            transitions.push({ previous: previous.phase, current });
            dirty = true;
          }
          if (!previous && ['awaiting_decision', 'error'].includes(current.phase)) transitions.push({ previous: null, current });
          if (!previous || changed || !sessionsMeaningfullyEqual(previous, current)) {
            doc.sessions[row.id] = current;
            dirty = true;
          }
        }
        if (!dirty) controls.skipWrite();
        return transitions;
      });
    },
    readEvents(id, options) {
      const doc = state.readView();
      return readEvents(doc, id, options);
    },
    // One read for the three things a long-poll needs on arrival: the record,
    // the oldest sequence the journal still covers, and the page itself. The
    // cached document is shared read-only without re-parsing or cloning.
    eventPage(id, options) {
      const doc = state.readView();
      const record = doc.sessions?.[id];
      if (!record) return null;
      return { record, ...readEvents(doc, id, options) };
    },
    // Announce every write to this file, tagged with the session id when the
    // store knows it (`null` for a directory sync, which can touch any).
    subscribe(listener) {
      return state.subscribe(listener);
    },
    // Journal-only read used by the log artifact: no write, same retention.
    allEvents(id) {
      const doc = state.readView();
      return effectiveStream(doc, id, cutoff()).events;
    },
    headSeq(id) {
      return state.readView().streams?.[id]?.lastSeq ?? 0;
    },
    oldestSeq(id) {
      const doc = state.readView();
      const { stream, events } = effectiveStream(doc, id, cutoff());
      return events[0]?.seq ?? (stream?.lastSeq ?? 0) + 1;
    },
    // The two journal positions a list row shows, for many sessions from one
    // read: a row's own `headSeq` + `oldestSeq` used to parse the whole document twice
    // (2.4 MB, 1297 sessions) and that cost scaled with the number of rows.
    seqInfo(ids) {
      const doc = state.readView();
      const limit = cutoff();
      const info = new Map();
      for (const id of ids) {
        const { stream, events } = effectiveStream(doc, id, limit);
        const lastSeq = stream?.lastSeq ?? 0;
        info.set(id, {
          lastSeq,
          oldestSeq: events[0]?.seq ?? lastSeq + 1,
        });
      }
      return info;
    },
  };
}
