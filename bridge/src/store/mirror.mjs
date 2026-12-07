// Mirror one JSON state document into bridge.db, and rebuild it back.
//
// A pass runs in one IMMEDIATE transaction and touches only rows whose JSON
// changed (per-row sha256), so a 10 MB sessions.json write turns into a handful
// of row upserts. A row that breaks a constraint (for example a withdrawn
// requirement still `awaiting_decision`) is not stored: it lands in
// `mirror_rejects` with the reason and a `reject` state event, and the rest of
// the document is mirrored. Any other SQLite error aborts the pass.

import { createHash } from 'node:crypto';
import { AREAS, acceptanceRows, columnsOf, decisionLinks, sha256 } from './areas.mjs';
import { inTransaction } from './bridge-db.mjs';

const SCOPED = { requirements: 'project_id' };
const CONSTRAINT = 19; // SQLITE_CONSTRAINT; extended codes keep it in the low byte

const keyOf = (table, id, scope) => (SCOPED[table] ? `${scope}\u0000${id}` : id);
const isConstraint = (error) => error?.code === 'ERR_SQLITE_ERROR' && (error.errcode & 0xff) === CONSTRAINT;

// Key-sorted JSON: two documents with the same content hash the same even when
// a rebuild put keys in a different order.
export function canonicalJson(value) {
  if (Array.isArray(value)) return `[${value.map(canonicalJson).join(',')}]`;
  if (value && typeof value === 'object') {
    return `{${Object.keys(value).filter((key) => value[key] !== undefined).sort()
      .map((key) => `${JSON.stringify(key)}:${canonicalJson(value[key])}`).join(',')}}`;
  }
  return JSON.stringify(value ?? null);
}
export const documentHash = (doc) => sha256(canonicalJson(doc));

const statementCache = new WeakMap();
function prepared(db, sql) {
  let cache = statementCache.get(db);
  if (!cache) statementCache.set(db, (cache = new Map()));
  let statement = cache.get(sql);
  if (!statement) cache.set(sql, (statement = db.prepare(sql)));
  return statement;
}

function event(db, area, entity, entityId, op, beforeHash, afterHash, data) {
  prepared(db, `INSERT INTO state_events (at, area, entity, entity_id, op, before_hash, after_hash, data) VALUES (?, ?, ?, ?, ?, ?, ?, ?)`)
    .run(new Date().toISOString(), area, entity, entityId ?? null, op, beforeHash ?? null, afterHash ?? null, data === undefined ? null : JSON.stringify(data));
}

function upsertSql(table, columns) {
  const all = ['id', ...columns, 'ord', 'doc', 'doc_hash'];
  const conflict = SCOPED[table] ? `(${SCOPED[table]}, id)` : '(id)';
  const updates = all.filter((column) => column !== 'id' && column !== SCOPED[table]).map((column) => `${column} = excluded.${column}`);
  return `INSERT INTO ${table} (${all.join(', ')}) VALUES (${all.map(() => '?').join(', ')}) ON CONFLICT${conflict} DO UPDATE SET ${updates.join(', ')}`;
}

function replaceChildren(db, row, reject) {
  prepared(db, 'DELETE FROM acceptance_checks WHERE project_id = ? AND requirement_id = ?').run(row.project_id, row.id);
  prepared(db, 'DELETE FROM decision_links WHERE project_id = ? AND requirement_id = ?').run(row.project_id, row.id);
  prepared(db, `DELETE FROM mirror_rejects WHERE entity = 'acceptance_checks' AND entity_id LIKE ? ESCAPE '\\'`)
    .run(`${row.id.replace(/[\\%_]/g, (c) => `\\${c}`)}/%`);
  for (const check of acceptanceRows(row.project_id, row.record)) {
    try {
      prepared(db, `INSERT OR REPLACE INTO acceptance_checks (project_id, requirement_id, check_id, type, text, command, expect_exit, status, checked_at, evidence_hash)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`).run(check.project_id, check.requirement_id, check.check_id, check.type, check.text, check.command,
      check.expect_exit, check.status, check.checked_at, check.evidence_hash);
    } catch (error) {
      if (!isConstraint(error)) throw error;
      reject('acceptance_checks', `${row.id}/${check.check_id}`, error.message.replace(/^CHECK constraint failed: /, 'check:'), check);
    }
  }
  for (const link of decisionLinks(row.project_id, row.record)) {
    prepared(db, 'INSERT OR IGNORE INTO decision_links (decision_id, project_id, requirement_id, source) VALUES (?, ?, ?, ?)')
      .run(link.decision_id, link.project_id, link.requirement_id, link.source);
  }
}

// Mirror a committed JSON document into the area's tables. `source` is the
// document itself or `() => ({ doc, sourceKey })`; a loader runs inside the
// write transaction, so concurrent mirrors serialize on the database lock and
// the last one to commit always read the newest file (no stale overwrite).
export function mirrorDocument(db, area, source, { file = area.file, sourceKey: givenKey = null, force = false } = {}) {
  const stats = { area: area.area, inserted: 0, updated: 0, deleted: 0, unchanged: 0, rejected: 0, rejects: [], skipped: false };
  inTransaction(db, () => {
    const { doc, sourceKey } = typeof source === 'function' ? source() : { doc: source, sourceKey: givenKey };
    if (!force && sourceKey) {
      const meta = prepared(db, 'SELECT source_key FROM area_meta WHERE area = ?').get(area.area);
      if (meta?.source_key === sourceKey) { stats.skipped = true; return; }
    }
    const { rows, extra } = area.toRows(doc);
    const rejectedNow = new Set();
    const reject = (table, id, reason, record) => {
      const entityId = id ?? '(missing id)';
      stats.rejected += 1;
      stats.rejects.push({ table, id: entityId, reason });
      rejectedNow.add(`${table}\u0000${entityId}`);
      const docText = JSON.stringify(record ?? null);
      const before = prepared(db, 'SELECT reason FROM mirror_rejects WHERE area = ? AND entity = ? AND entity_id = ?').get(area.area, table, entityId);
      prepared(db, `INSERT INTO mirror_rejects (area, entity, entity_id, reason, doc, at) VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT(area, entity, entity_id) DO UPDATE SET reason = excluded.reason, doc = excluded.doc, at = excluded.at`)
        .run(area.area, table, entityId, reason, docText, new Date().toISOString());
      if (!before || before.reason !== reason) event(db, area.area, table, entityId, 'reject', null, sha256(docText), { reason });
    };
    const metaDigest = createHash('sha256')
      .update(area.area)
      .update('\0')
      .update(String(Number.isInteger(doc.schema) ? doc.schema : 0))
      .update('\0')
      .update(canonicalJson(extra));
    for (const table of area.tables) {
      metaDigest.update('\0').update(table);
      const audited = !(area.unaudited ?? []).includes(table);
      const scopeColumn = SCOPED[table];
      const existing = new Map();
      for (const row of prepared(db, `SELECT id, ${scopeColumn ? `${scopeColumn} AS scope, ` : ''}ord, doc_hash FROM ${table}`).all()) {
        existing.set(keyOf(table, row.id, row.scope), row);
      }
      const seen = new Set();
      for (const row of rows[table]) {
        if (typeof row.id !== 'string' || !row.id) { reject(table, null, 'missing_id', row.record); continue; }
        const key = keyOf(table, row.id, row.scope);
        if (seen.has(key)) { reject(table, row.id, 'duplicate_id', row.record); continue; }
        seen.add(key);
        const text = JSON.stringify(row.record);
        const hash = sha256(text);
        metaDigest.update('\u0001').update(key).update(':').update(String(row.ord)).update(':').update(hash);
        const before = existing.get(key);
        if (before && before.doc_hash === hash && before.ord === row.ord) { stats.unchanged += 1; continue; }
        const columns = columnsOf(row);
        try {
          prepared(db, upsertSql(table, columns)).run(row.id, ...columns.map((column) => row[column] ?? null), row.ord, text, hash);
        } catch (error) {
          if (!isConstraint(error)) throw error;
          reject(table, row.id, error.message.replace(/^CHECK constraint failed: /, 'check:'), row.record);
          // A row that was valid before and is not now must not linger as if current.
          if (before) prepared(db, `DELETE FROM ${table} WHERE id = ?${scopeColumn ? ` AND ${scopeColumn} = ?` : ''}`).run(row.id, ...(scopeColumn ? [row.scope] : []));
          continue;
        }
        if (table === 'requirements') replaceChildren(db, row, reject);
        if (before) stats.updated += 1; else stats.inserted += 1;
        if (audited && before?.doc_hash !== hash) {
          event(db, area.area, table, row.id, before ? 'update' : 'insert', before?.doc_hash ?? null, hash,
            Object.fromEntries(columns.filter((column) => /status|state|phase|verdict|archived/.test(column)).map((column) => [column, row[column] ?? null])));
        }
      }
      for (const [key, before] of existing) {
        if (seen.has(key)) continue;
        prepared(db, `DELETE FROM ${table} WHERE id = ?${scopeColumn ? ` AND ${scopeColumn} = ?` : ''}`).run(before.id, ...(scopeColumn ? [before.scope] : []));
        stats.deleted += 1;
        if (audited) event(db, area.area, table, before.id, 'delete', before.doc_hash, null);
      }
    }
    // Child rejects (acceptance_checks) are cleared when their requirement is rewritten.
    for (const row of prepared(db, 'SELECT entity, entity_id FROM mirror_rejects WHERE area = ?').all(area.area)) {
      if (!area.tables.includes(row.entity)) continue;
      if (!rejectedNow.has(`${row.entity}\u0000${row.entity_id}`)) {
        prepared(db, 'DELETE FROM mirror_rejects WHERE area = ? AND entity = ? AND entity_id = ?').run(area.area, row.entity, row.entity_id);
      }
    }
    prepared(db, `INSERT INTO area_meta (area, file, schema, extra, doc_hash, source_key, synced_at) VALUES (?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(area) DO UPDATE SET file = excluded.file, schema = excluded.schema, extra = excluded.extra, doc_hash = excluded.doc_hash,
      source_key = excluded.source_key, synced_at = excluded.synced_at`)
      .run(area.area, file, Number.isInteger(doc.schema) ? doc.schema : 0, JSON.stringify(extra), metaDigest.digest('hex'), sourceKey, new Date().toISOString());
  });
  return stats;
}

// Rebuild the area's JSON document from bridge.db alone (null when never mirrored).
export function rebuildDocument(db, area) {
  const meta = prepared(db, 'SELECT schema, extra FROM area_meta WHERE area = ?').get(area.area);
  if (!meta) return null;
  const rows = {};
  for (const table of area.tables) {
    const scopeColumn = SCOPED[table];
    rows[table] = prepared(db, `SELECT id, ${scopeColumn ? `${scopeColumn} AS scope, ` : ''}doc FROM ${table} ORDER BY ord, rowid`).all()
      .map((row) => ({ id: row.id, scope: row.scope, record: JSON.parse(row.doc) }));
  }
  return area.fromRows({ schema: meta.schema, extra: JSON.parse(meta.extra), rows });
}

// Shadow-read: does bridge.db hold exactly the JSON document? Records a
// `shadow_mismatch` event (once per distinct pair of hashes) when it does not.
export function compareShadow(db, area, doc) {
  const rebuilt = rebuildDocument(db, area);
  const jsonHash = documentHash(doc);
  const dbHash = rebuilt ? documentHash(rebuilt) : null;
  const match = jsonHash === dbHash;
  if (!match) {
    const last = prepared(db, `SELECT before_hash, after_hash FROM state_events WHERE area = ? AND op = 'shadow_mismatch' ORDER BY seq DESC LIMIT 1`).get(area.area);
    if (!last || last.before_hash !== jsonHash || last.after_hash !== dbHash) {
      const rejects = prepared(db, 'SELECT count(*) AS n FROM mirror_rejects WHERE area = ?').get(area.area).n;
      event(db, area.area, 'document', null, 'shadow_mismatch', jsonHash, dbHash, { rejects, mirrored: rebuilt !== null });
    }
  }
  return { area: area.area, match, jsonHash, dbHash };
}

export function recordMirrorError(db, area, error) {
  try {
    event(db, area.area, 'document', null, 'mirror_error', null, null, { code: error?.code ?? null, message: String(error?.message ?? error).slice(0, 300) });
  } catch {
    // The database itself is unavailable; the caller's counter is the only trace.
  }
}

export { AREAS };
