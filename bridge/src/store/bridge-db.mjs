// bridge.db: the SQLite (WAL) mirror of the Bridge's JSON state, on its way to
// becoming the one transactional source of truth (Harness Phase 1-B).
//
// Until cut-over the JSON files stay authoritative. `sqlite-store.mjs` mirrors
// every committed JSON document into these tables (dual-write) and can compare
// a read against them (shadow-read). Rows keep the full JSON of their record in
// `doc`, so a document can be rebuilt from the tables alone; the typed columns
// exist for constraints, joins and the invariant views.
//
// Invariants enforced by the schema itself:
//   - a withdrawn requirement can never be `awaiting_decision` (CHECK);
//   - statuses are closed sets (CHECK), so an unknown state cannot be mirrored;
//   - `state_events` is append-only (triggers abort UPDATE and DELETE);
//   - closing a decision records an `invariant` event for every requirement it
//     leaves stranded in `awaiting_decision`, and — once `enforce_cascade` is 1
//     (cut-over) — moves that requirement back to `in_progress` in the same
//     transaction.

import { DatabaseSync } from 'node:sqlite';
import { chmodSync, mkdirSync } from 'node:fs';
import { dirname } from 'node:path';

export const BRIDGE_DB_SCHEMA_VERSION = 1;

export const REQUIREMENT_STATES = ['not_started', 'in_progress', 'awaiting_decision', 'completed'];
export const DECISION_STATES = ['open', 'answered', 'withdrawn'];
export const FOLLOWUP_STATES = ['waiting', 'ready', 'in_progress', 'triggered', 'completed_pending_owner', 'completed', 'cancelled'];
export const INBOX_STATES = ['new', 'claimed', 'acked', 'failed'];
export const FLOW_STATES = ['intake', 'expanding', 'advising', 'designed', 'dispatching', 'verifying', 'awaiting_decision', 'reported', 'failed', 'withdrawn'];
export const CHECK_TYPES = ['command', 'file_exists', 'ast_grep', 'app_gate', 'human_visual'];

const list = (values) => values.map((value) => `'${value}'`).join(', ');

// Every mirrored table shares the bookkeeping columns: `ord` (position in the
// source array or map, for a faithful rebuild), `doc` (the record's JSON) and
// `doc_hash` (sha256 of `doc`; NULL after a trigger edited the row in SQL so
// the next mirror pass rewrites it from JSON).
const ROW = `ord INTEGER NOT NULL, doc TEXT NOT NULL, doc_hash TEXT`;

export const SCHEMA_SQL = `
CREATE TABLE IF NOT EXISTS settings (
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL
) STRICT;
INSERT OR IGNORE INTO settings (key, value) VALUES ('enforce_cascade', '0');

CREATE TABLE IF NOT EXISTS area_meta (
  area TEXT PRIMARY KEY,
  file TEXT NOT NULL,
  schema INTEGER NOT NULL,
  extra TEXT NOT NULL,          -- top-level JSON fields that are not row collections
  doc_hash TEXT NOT NULL,       -- sha256 of the whole JSON document last mirrored
  source_key TEXT,              -- mtimeMs:size:ino of the JSON file last mirrored
  synced_at TEXT NOT NULL
) STRICT;

CREATE TABLE IF NOT EXISTS projects (
  id TEXT PRIMARY KEY,
  name TEXT,
  archived_at TEXT,
  ${ROW}
) STRICT;

CREATE TABLE IF NOT EXISTS requirements (
  id TEXT NOT NULL,
  project_id TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  status TEXT NOT NULL CHECK (status IN (${list(REQUIREMENT_STATES)})),
  withdrawn_at TEXT,
  verified_by TEXT,
  verified_at TEXT,
  flow_id TEXT,
  ${ROW},
  PRIMARY KEY (project_id, id),
  CONSTRAINT withdrawn_not_awaiting CHECK (NOT (status = 'awaiting_decision' AND withdrawn_at IS NOT NULL))
) STRICT;
CREATE INDEX IF NOT EXISTS requirements_by_id ON requirements(id);
CREATE INDEX IF NOT EXISTS requirements_by_status ON requirements(status);

-- Index-only: rebuilt from requirements.doc on every requirement write.
CREATE TABLE IF NOT EXISTS acceptance_checks (
  project_id TEXT NOT NULL,
  requirement_id TEXT NOT NULL,
  check_id TEXT NOT NULL,
  type TEXT NOT NULL CHECK (type IN (${list(CHECK_TYPES)})),
  text TEXT,
  command TEXT,
  expect_exit INTEGER,
  status TEXT NOT NULL CHECK (status IN ('open', 'passed', 'failed')),
  checked_at TEXT,
  evidence_hash TEXT,
  PRIMARY KEY (project_id, requirement_id, check_id),
  FOREIGN KEY (project_id, requirement_id) REFERENCES requirements(project_id, id) ON DELETE CASCADE
) STRICT;

CREATE TABLE IF NOT EXISTS decisions (
  id TEXT PRIMARY KEY,
  status TEXT NOT NULL CHECK (status IN (${list(DECISION_STATES)})),
  category TEXT,
  request_id TEXT,
  created_at TEXT,
  updated_at TEXT,
  ${ROW}
) STRICT;

-- Which requirement a decision blocks. Index-only until the Bridge writes the
-- link itself: today it is recovered from dec_… IDs in the requirement text.
CREATE TABLE IF NOT EXISTS decision_links (
  decision_id TEXT NOT NULL,
  project_id TEXT NOT NULL,
  requirement_id TEXT NOT NULL,
  source TEXT NOT NULL CHECK (source IN ('note', 'explicit')),
  PRIMARY KEY (decision_id, project_id, requirement_id),
  FOREIGN KEY (project_id, requirement_id) REFERENCES requirements(project_id, id) ON DELETE CASCADE
) STRICT;
CREATE INDEX IF NOT EXISTS decision_links_by_requirement ON decision_links(project_id, requirement_id);

CREATE TABLE IF NOT EXISTS followups (
  id TEXT PRIMARY KEY,
  status TEXT NOT NULL CHECK (status IN (${list(FOLLOWUP_STATES)})),
  trigger_type TEXT,
  target_project_id TEXT,
  target_requirement_id TEXT,
  linked_session_id TEXT,
  ${ROW}
) STRICT;

CREATE TABLE IF NOT EXISTS inbox_events (
  id TEXT PRIMARY KEY,
  kind TEXT NOT NULL,
  state TEXT NOT NULL CHECK (state IN (${list(INBOX_STATES)})),
  handler TEXT,
  session_id TEXT,
  decision_id TEXT,
  requirement_id TEXT,
  verdict TEXT,
  at TEXT,
  ${ROW}
) STRICT;
CREATE INDEX IF NOT EXISTS inbox_by_session ON inbox_events(session_id, verdict);

CREATE TABLE IF NOT EXISTS flows (
  id TEXT PRIMARY KEY,
  state TEXT NOT NULL CHECK (state IN (${list(FLOW_STATES)})),
  project_id TEXT,
  ${ROW}
) STRICT;

CREATE TABLE IF NOT EXISTS sessions (
  id TEXT PRIMARY KEY,
  phase TEXT,
  daemon_status TEXT,
  archived_at TEXT,
  project_id TEXT,
  delegate_session_id TEXT,
  ${ROW}
) STRICT;
CREATE INDEX IF NOT EXISTS sessions_by_delegate ON sessions(delegate_session_id);

CREATE TABLE IF NOT EXISTS session_streams (
  id TEXT PRIMARY KEY,
  last_seq INTEGER,
  ${ROW}
) STRICT;

-- Rows the mirror could not store because they break a constraint. The JSON
-- write still happened; this is the cleansing list's live counterpart.
CREATE TABLE IF NOT EXISTS mirror_rejects (
  area TEXT NOT NULL,
  entity TEXT NOT NULL,
  entity_id TEXT NOT NULL,
  reason TEXT NOT NULL,
  doc TEXT NOT NULL,
  at TEXT NOT NULL,
  PRIMARY KEY (area, entity, entity_id)
) STRICT;

-- Append-only audit log and trigger queue: consumers keep a cursor on seq.
CREATE TABLE IF NOT EXISTS state_events (
  seq INTEGER PRIMARY KEY AUTOINCREMENT,
  at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
  area TEXT NOT NULL,
  entity TEXT NOT NULL,
  entity_id TEXT,
  op TEXT NOT NULL CHECK (op IN ('insert', 'update', 'delete', 'reject', 'invariant', 'cascade', 'shadow_mismatch', 'mirror_error')),
  before_hash TEXT,
  after_hash TEXT,
  data TEXT
) STRICT;
CREATE INDEX IF NOT EXISTS state_events_by_entity ON state_events(entity, entity_id);

CREATE TRIGGER IF NOT EXISTS state_events_no_update BEFORE UPDATE ON state_events
BEGIN SELECT RAISE(ABORT, 'state_events is append-only'); END;
CREATE TRIGGER IF NOT EXISTS state_events_no_delete BEFORE DELETE ON state_events
BEGIN SELECT RAISE(ABORT, 'state_events is append-only'); END;

-- A decision closing while a linked requirement still waits on it.
CREATE TRIGGER IF NOT EXISTS decision_closed_strands_requirement
AFTER UPDATE OF status ON decisions
WHEN OLD.status = 'open' AND NEW.status IN ('answered', 'withdrawn')
BEGIN
  INSERT INTO state_events (area, entity, entity_id, op, data)
  SELECT 'projects', 'requirement', r.id, 'invariant',
         json_object('rule', 'decision_closed_requirement_awaiting', 'decisionId', NEW.id, 'decisionStatus', NEW.status,
                     'projectId', r.project_id, 'enforced', (SELECT value FROM settings WHERE key = 'enforce_cascade') = '1')
  FROM requirements r JOIN decision_links l ON l.project_id = r.project_id AND l.requirement_id = r.id
  WHERE l.decision_id = NEW.id AND r.status = 'awaiting_decision'
    AND NOT EXISTS (SELECT 1 FROM decision_links l2 JOIN decisions d2 ON d2.id = l2.decision_id
                    WHERE l2.project_id = r.project_id AND l2.requirement_id = r.id AND d2.id <> NEW.id AND d2.status = 'open');
END;

-- Cut-over behaviour: the same transaction moves the stranded requirement on.
CREATE TRIGGER IF NOT EXISTS decision_closed_cascade
AFTER UPDATE OF status ON decisions
WHEN OLD.status = 'open' AND NEW.status IN ('answered', 'withdrawn')
  AND (SELECT value FROM settings WHERE key = 'enforce_cascade') = '1'
BEGIN
  UPDATE requirements
     SET status = 'in_progress', doc = json_set(doc, '$.status', 'in_progress'), doc_hash = NULL
   WHERE status = 'awaiting_decision'
     AND EXISTS (SELECT 1 FROM decision_links l WHERE l.decision_id = NEW.id AND l.project_id = requirements.project_id AND l.requirement_id = requirements.id)
     AND NOT EXISTS (SELECT 1 FROM decision_links l2 JOIN decisions d2 ON d2.id = l2.decision_id
                     WHERE l2.project_id = requirements.project_id AND l2.requirement_id = requirements.id AND d2.id <> NEW.id AND d2.status = 'open');
END;

CREATE TRIGGER IF NOT EXISTS requirement_cascade_logged
AFTER UPDATE OF status ON requirements
WHEN OLD.status = 'awaiting_decision' AND NEW.status = 'in_progress' AND NEW.doc_hash IS NULL
BEGIN
  INSERT INTO state_events (area, entity, entity_id, op, data)
  VALUES ('projects', 'requirement', NEW.id, 'cascade', json_object('projectId', NEW.project_id, 'from', OLD.status, 'to', NEW.status));
END;

-- Invariant views: the cleansing list, recomputable at any time.
CREATE VIEW IF NOT EXISTS v_stale_awaiting_decision AS
SELECT r.project_id, r.id AS requirement_id, r.withdrawn_at,
       (SELECT group_concat(l.decision_id) FROM decision_links l WHERE l.project_id = r.project_id AND l.requirement_id = r.id) AS linked_decisions
FROM requirements r
WHERE r.status = 'awaiting_decision'
  AND NOT EXISTS (SELECT 1 FROM decision_links l JOIN decisions d ON d.id = l.decision_id
                  WHERE l.project_id = r.project_id AND l.requirement_id = r.id AND d.status = 'open');

CREATE VIEW IF NOT EXISTS v_completed_unverified AS
SELECT r.project_id, r.id AS requirement_id, r.verified_by,
       CASE WHEN r.verified_by IS NULL THEN 'missing' WHEN r.verified_by LIKE 'ses\\_%' ESCAPE '\\' THEN 'self' ELSE 'other' END AS kind
FROM requirements r
WHERE r.status = 'completed' AND r.withdrawn_at IS NULL
  AND (r.verified_by IS NULL OR r.verified_by LIKE 'ses\\_%' ESCAPE '\\');

CREATE VIEW IF NOT EXISTS v_idle_verified_sessions AS
SELECT s.id, s.delegate_session_id, s.phase, s.daemon_status
FROM sessions s
WHERE s.archived_at IS NULL
  AND (s.daemon_status = 'idle' OR s.phase IN ('awaiting_review', 'stopped'))
  AND EXISTS (SELECT 1 FROM inbox_events e WHERE e.session_id = s.id AND e.kind = 'session.returned' AND e.verdict = 'verified');
`;

// `createDir` is for the importer only: a Bridge store opens bridge.db beside a
// JSON file it just wrote, and must not recreate a state directory that was removed.
export function openBridgeDb(path, { readOnly = false, createDir = false } = {}) {
  if (createDir && !readOnly && path !== ':memory:') {
    mkdirSync(dirname(path), { recursive: true, mode: 0o700 });
  }
  const db = new DatabaseSync(path, readOnly ? { readOnly: true } : {});
  // WAL keeps readers (laa-orchestrate, monet_supervisor.py, Alstroemeria)
  // off the writer's lock; busy_timeout matches createJsonFile's 2 s lock wait.
  db.exec('PRAGMA busy_timeout = 2000; PRAGMA foreign_keys = ON;');
  if (readOnly) return db;
  db.exec('PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL; PRAGMA temp_store = MEMORY; PRAGMA wal_autocheckpoint = 1000; PRAGMA journal_size_limit = 16777216;');
  const current = db.prepare('PRAGMA user_version').get().user_version;
  if (current > BRIDGE_DB_SCHEMA_VERSION) {
    db.close();
    throw new Error(`bridge.db schema ${current} is newer than this Bridge (${BRIDGE_DB_SCHEMA_VERSION})`);
  }
  if (current < BRIDGE_DB_SCHEMA_VERSION) {
    db.exec('BEGIN IMMEDIATE');
    try {
      db.exec(SCHEMA_SQL);
      db.exec(`PRAGMA user_version = ${BRIDGE_DB_SCHEMA_VERSION}`);
      db.exec('COMMIT');
    } catch (error) {
      db.exec('ROLLBACK');
      db.close();
      throw error;
    }
  }
  if (path !== ':memory:') {
    try { chmodSync(path, 0o600); } catch { /* owner-only is best effort, as for the JSON files */ }
  }
  return db;
}

// Run fn inside one IMMEDIATE transaction (one writer at a time, readers unaffected).
export function inTransaction(db, fn) {
  db.exec('BEGIN IMMEDIATE');
  try {
    const out = fn();
    db.exec('COMMIT');
    return out;
  } catch (error) {
    if (db.isTransaction) db.exec('ROLLBACK');
    throw error;
  }
}

export function setEnforceCascade(db, on) {
  db.prepare(`INSERT INTO settings (key, value) VALUES ('enforce_cascade', ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value`)
    .run(on ? '1' : '0');
}
