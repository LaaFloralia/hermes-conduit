import { DatabaseSync } from 'node:sqlite';
import { mkdirSync } from 'node:fs';
import { dirname } from 'node:path';
import { normalizeJa, parseShortRef, tokenizeQuery, makeSnippet } from './normalize.mjs';
import { isInternalText } from './internal-filter.mjs';
import { zoneOf } from '../brain/policy.mjs';
import { scheduleSqliteCheckpoint } from '../store/sqlite-store.mjs';

const BODY_CAP_BYTES = 8 * 1024;
const RESTRICTED_BODY_CAP_BYTES = 4 * 1024;
const PREVIEW_CAP_BYTES = 2 * 1024;
const DAY_MS = 24 * 60 * 60 * 1000;
const MAX_DATE_MS = 8_640_000_000_000_000;
const MAX_SAFE_INT = Number.MAX_SAFE_INTEGER;
const SCHEMA_VERSION = 3;

function visibleText(text) {
  const raw = String(text ?? '');
  const hasSlip = isInternalText(raw) && raw.includes('RESULT:');
  return raw
    .split(/\r?\n/u)
    .filter((line) => !isInternalText(line) && !(hasSlip && /^\s*(RESULT|REQUEST|CHANGED|VERIFIED|RESIDUAL|NEEDS_OWNER|MEMORY):/i.test(line)))
    .join('\n');
}

function capText(text, cap) {
  const source = String(text ?? '');
  const bytes = Buffer.from(source, 'utf8');
  if (bytes.length <= cap) return source;
  return bytes.subarray(0, cap).toString('utf8');
}

function scalarLength(text) {
  return [...String(text ?? '')].length;
}

function ftsQuote(token) {
  return `"${String(token).replace(/"/g, '""')}"`;
}

function safeInt(value) {
  if (!Number.isFinite(value)) return 0;
  const truncated = Math.trunc(value);
  return Math.abs(truncated) <= MAX_SAFE_INT ? truncated : 0;
}

function safeTimestampMs(value) {
  if (!Number.isFinite(value)) return 0;
  const truncated = Math.trunc(value);
  return truncated > 0 && truncated <= MAX_DATE_MS ? truncated : 0;
}

function iso(ms) {
  if (!Number.isFinite(ms) || ms <= 0 || ms > MAX_DATE_MS) return null;
  return new Date(ms).toISOString();
}

function rowToItem(row, query) {
  return {
    id: row.id,
    domain: row.domain,
    title: row.title,
    subtitle: row.subtitle,
    snippet: makeSnippet(row.body_preview || row.title, query, 180, (line) => isInternalText(line)),
    ref: row.ref ?? null,
    link: row.link,
    updatedAt: iso(row.updated_at_ms),
    localOnly: row.local_only === 1,
    restricted: row.restricted === 1,
    score: row.score ?? 0,
    _mtimeMs: row.mtime_ms,
    _sizeBytes: row.size_bytes,
  };
}

function tokenMatches(row, token) {
  const needle = normalizeJa(token, { stripProlonged: true });
  if (needle === '') return true;
  if ((row.norm_title ?? '').includes(needle)) return true;
  if (typeof row.norm_body === 'string') return row.norm_body.includes(needle);
  return normalizeJa(`${row.subtitle ?? ''}\n${row.body_preview ?? ''}`, { stripProlonged: true }).includes(needle);
}

export function createSearchIndex({
  dbPath,
  now = () => Date.now(),
  backgroundCheckpoint = process.env.NODE_TEST_CONTEXT === undefined && dbPath !== ':memory:',
} = {}) {
  if (dbPath !== ':memory:') mkdirSync(dirname(dbPath), { recursive: true });
  const db = new DatabaseSync(dbPath);
  const walAutocheckpoint = backgroundCheckpoint ? 0 : 1000;
  let checkpointTimer = null;
  let closed = false;

  function queueBackgroundCheckpoint() {
    if (!backgroundCheckpoint || closed || checkpointTimer || !dbPath || dbPath === ':memory:') return;
    checkpointTimer = setTimeout(() => {
      checkpointTimer = null;
      if (closed) return;
      void scheduleSqliteCheckpoint(dbPath).catch(() => {});
    }, 5_000);
    checkpointTimer.unref?.();
  }

  const currentVersion = db.prepare('PRAGMA user_version').get().user_version;
  if (currentVersion !== SCHEMA_VERSION) {
    db.exec(`
      DROP TRIGGER IF EXISTS docs_ai;
      DROP TRIGGER IF EXISTS docs_ad;
      DROP TRIGGER IF EXISTS docs_au;
      DROP TABLE IF EXISTS docs_fts;
      DROP TABLE IF EXISTS docs;
    `);
  }
  db.exec(`
    PRAGMA journal_mode = WAL;
    PRAGMA synchronous = NORMAL;
    PRAGMA temp_store = MEMORY;
    PRAGMA wal_autocheckpoint = ${walAutocheckpoint};
    PRAGMA journal_size_limit = 16777216;
    PRAGMA busy_timeout = 250;
    PRAGMA cache_size = -65536;
    PRAGMA mmap_size = 134217728;
    CREATE TABLE IF NOT EXISTS docs (
      rowid INTEGER PRIMARY KEY,
      id TEXT UNIQUE NOT NULL,
      domain TEXT NOT NULL,
      title TEXT NOT NULL,
      subtitle TEXT NOT NULL,
      ref TEXT,
      link TEXT NOT NULL,
      updated_at_ms INTEGER NOT NULL DEFAULT 0,
      local_only INTEGER NOT NULL DEFAULT 0,
      restricted INTEGER NOT NULL DEFAULT 0,
      source_kind TEXT NOT NULL,
      mtime_ms INTEGER NOT NULL DEFAULT 0,
      size_bytes INTEGER NOT NULL DEFAULT 0,
      norm_title TEXT NOT NULL,
      norm_body TEXT NOT NULL,
      body_preview TEXT NOT NULL
    );
    CREATE VIRTUAL TABLE IF NOT EXISTS docs_fts USING fts5(
      norm_title,
      norm_body,
      content='docs',
      content_rowid='rowid',
      tokenize='trigram'
    );
    CREATE TRIGGER IF NOT EXISTS docs_ai AFTER INSERT ON docs BEGIN
      INSERT INTO docs_fts(rowid, norm_title, norm_body) VALUES (new.rowid, new.norm_title, new.norm_body);
    END;
    CREATE TRIGGER IF NOT EXISTS docs_ad AFTER DELETE ON docs BEGIN
      INSERT INTO docs_fts(docs_fts, rowid, norm_title, norm_body) VALUES('delete', old.rowid, old.norm_title, old.norm_body);
    END;
    CREATE TRIGGER IF NOT EXISTS docs_au AFTER UPDATE ON docs BEGIN
      INSERT INTO docs_fts(docs_fts, rowid, norm_title, norm_body) VALUES('delete', old.rowid, old.norm_title, old.norm_body);
      INSERT INTO docs_fts(rowid, norm_title, norm_body) VALUES (new.rowid, new.norm_title, new.norm_body);
    END;
    CREATE INDEX IF NOT EXISTS docs_source_id ON docs(source_kind, id);
    CREATE INDEX IF NOT EXISTS docs_domain ON docs(domain, updated_at_ms DESC, rowid DESC);
    CREATE INDEX IF NOT EXISTS docs_domain_public ON docs(restricted, domain, updated_at_ms DESC, rowid DESC);
    CREATE INDEX IF NOT EXISTS docs_ref ON docs(ref);
    DELETE FROM docs
      WHERE mtime_ms > ${MAX_SAFE_INT} OR mtime_ms < -${MAX_SAFE_INT}
         OR updated_at_ms > ${MAX_DATE_MS} OR updated_at_ms < -${MAX_DATE_MS}
         OR size_bytes > ${MAX_SAFE_INT} OR size_bytes < -${MAX_SAFE_INT};
    PRAGMA user_version = ${SCHEMA_VERSION};
  `);

  const statements = {
    sourceRows: db.prepare('SELECT id, mtime_ms, size_bytes FROM docs WHERE source_kind = ?'),
    upsert: db.prepare(`INSERT OR REPLACE INTO docs (
      id, domain, title, subtitle, ref, link, updated_at_ms, local_only, restricted,
      source_kind, mtime_ms, size_bytes, norm_title, norm_body, body_preview
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`),
  };

  function parameterList(values) {
    return values.map(() => '?').join(',');
  }

  function syncSource(sourceKind, documents) {
    const kind = String(sourceKind);
    const rows = statements.sourceRows.all(kind);
    const existing = new Map(rows.map((row) => [row.id, row]));
    const seen = new Set();
    const changed = [];
    for (const raw of documents ?? []) {
      if (!raw || typeof raw.id !== 'string' || raw.id === '') continue;
      seen.add(raw.id);
      const mtimeMs = safeInt(raw.mtimeMs);
      const hintSize = Number.isFinite(raw.sizeBytes) ? safeInt(raw.sizeBytes) : null;
      const old = existing.get(raw.id);
      if (old && hintSize !== null && old.mtime_ms === mtimeMs && old.size_bytes === hintSize) {
        continue;
      }
      const loaded = typeof raw.loadDoc === 'function' ? raw.loadDoc() : null;
      if (typeof raw.loadDoc === 'function' && !loaded) continue;
      const restricted = raw.restricted === true;
      const rawBody = loaded ? loaded.body : (raw.body ?? raw.text ?? '');
      const visible = visibleText(rawBody);
      const body = capText(visible, restricted ? RESTRICTED_BODY_CAP_BYTES : BODY_CAP_BYTES);
      const bodyPreview = capText(visible, PREVIEW_CAP_BYTES);
      const title = String(loaded?.title ?? raw.title ?? '').slice(0, 500);
      const subtitle = String(raw.subtitle ?? '').slice(0, 500);
      const sizeBytes = hintSize ?? Buffer.byteLength(body);
      if (old && old.mtime_ms === mtimeMs && old.size_bytes === sizeBytes) {
        continue;
      }
      changed.push({
        id: raw.id,
        domain: String(raw.domain ?? 'doc'),
        title,
        subtitle,
        ref: typeof raw.ref === 'string' && raw.ref !== '' ? raw.ref : null,
        link: String(raw.link ?? ''),
        updatedAtMs: safeTimestampMs(Number.isFinite(raw.updatedAtMs) ? raw.updatedAtMs : Date.parse(raw.updatedAt ?? '') || 0),
        localOnly: raw.localOnly === true,
        restricted,
        sourceKind: kind,
        mtimeMs,
        sizeBytes,
        normTitle: normalizeJa(title, { stripProlonged: true }),
        normBody: normalizeJa(`${subtitle}\n${body}`, { stripProlonged: true }),
        bodyPreview,
      });
    }
    const removed = [...existing.keys()].filter((id) => !seen.has(id));
    if (changed.length > 0 || removed.length > 0) {
      db.exec('BEGIN');
      try {
        for (const doc of changed) {
          statements.upsert.run(
            doc.id, doc.domain, doc.title, doc.subtitle, doc.ref, doc.link,
            doc.updatedAtMs, doc.localOnly ? 1 : 0, doc.restricted ? 1 : 0,
            doc.sourceKind, doc.mtimeMs, doc.sizeBytes,
            doc.normTitle, doc.normBody, doc.bodyPreview,
          );
        }
        if (removed.length > 0) {
          const marks = parameterList(removed);
          db.prepare(`DELETE FROM docs WHERE source_kind = ? AND id IN (${marks})`).run(kind, ...removed);
        }
        db.exec('COMMIT');
        queueBackgroundCheckpoint();
      } catch (error) {
        db.exec('ROLLBACK');
        throw error;
      }
    }
    return { scanned: seen.size, changed: changed.length, removed: removed.length };
  }

  function lightColumns(needNormBody, prefix = '') {
    const p = prefix ? `${prefix}.` : '';
    return `${p}rowid, ${p}id, ${p}domain, ${p}title, ${p}subtitle, ${p}ref, ${p}link, ${p}updated_at_ms, ${p}local_only, ${p}restricted, ${p}source_kind, ${p}mtime_ms, ${p}size_bytes, ${p}norm_title, ${needNormBody ? `${p}norm_body, ` : ''}${p}body_preview`;
  }

  function instrRows(tokens, domains, includeRestricted, limitCap, sourceKind, needNormBody, allowBodyScan = true) {
    if (tokens.length === 0 || limitCap <= 0) return [];
    const titleConds = [];
    const titleParams = [];
    const bodyConds = [];
    const bodyParams = [];
    for (const token of tokens) {
      titleConds.push('instr(norm_title, ?) > 0');
      titleParams.push(token);
      bodyConds.push('(instr(norm_title, ?) > 0 OR instr(norm_body, ?) > 0)');
      bodyParams.push(token, token);
    }
    const filterClauses = ['(? = 1 OR restricted = 0)'];
    const filterParams = [includeRestricted ? 1 : 0];
    if (domains && domains.length > 0) {
      filterClauses.push(`domain IN (${parameterList(domains)})`);
      filterParams.push(...domains);
    }
    if (sourceKind) {
      filterClauses.push('source_kind = ?');
      filterParams.push(sourceKind);
    }
    const cols = lightColumns(needNormBody);
    const results = new Map();
    try {
      const titleSql = `SELECT ${cols} FROM docs WHERE ${titleConds.join(' AND ')} AND ${filterClauses.join(' AND ')} ORDER BY updated_at_ms DESC LIMIT ?`;
      for (const row of db.prepare(titleSql).all(...titleParams, ...filterParams, limitCap)) {
        results.set(row.rowid, row);
      }
      if (allowBodyScan && results.size < limitCap) {
        const remaining = limitCap - results.size;
        const bodySql = `SELECT ${cols} FROM docs WHERE ${bodyConds.join(' AND ')} AND ${filterClauses.join(' AND ')} LIMIT ?`;
        for (const row of db.prepare(bodySql).all(...bodyParams, ...filterParams, remaining)) {
          if (!results.has(row.rowid)) results.set(row.rowid, row);
        }
      }
    } catch { return [...results.values()]; }
    return [...results.values()];
  }

  function ftsRows(longTokens, domains, includeRestricted, limitCap, sourceKind, needNormBody) {
    if (longTokens.length === 0) return new Map();
    const query = longTokens.map(ftsQuote).join(' AND ');
    const cols = lightColumns(needNormBody, 'd');
    const clauses = ['docs_fts MATCH ?', '(? = 1 OR d.restricted = 0)'];
    const params = [query, includeRestricted ? 1 : 0];
    if (domains && domains.length > 0) {
      clauses.push(`d.domain IN (${parameterList(domains)})`);
      params.push(...domains);
    }
    if (sourceKind) {
      clauses.push('d.source_kind = ?');
      params.push(sourceKind);
    }
    let rows;
    try {
      rows = db.prepare(`SELECT d.rowid AS document_rowid, ${cols}, bm25(docs_fts, 6.0, 1.0) AS rank
        FROM docs_fts JOIN docs d ON d.rowid = docs_fts.rowid
        WHERE ${clauses.join(' AND ')}
        ORDER BY rank LIMIT ?`).all(...params, limitCap);
    } catch {
      return new Map();
    }
    return new Map(rows.map((row) => [row.rowid, row]));
  }

  function domainWeight(domain) {
    return { session: 18, decision: 16, task: 14, project: 12, doc: 10, calendar: 7, studio: 6 }[domain] ?? 5;
  }

  function score(row, query, tokens, ref, rank = null) {
    let value = domainWeight(row.domain);
    if (ref && row.ref === ref) value += 1000;
    const strictQuery = normalizeJa(query);
    const looseQuery = normalizeJa(query, { stripProlonged: true });
    if (looseQuery !== '') {
      if (row.norm_title === looseQuery) value += 500;
      else if (row.norm_title.startsWith(looseQuery)) value += 250;
      if (strictQuery !== '' && normalizeJa(row.title) === strictQuery) value += 25;
      else if (strictQuery !== '' && normalizeJa(row.body_preview).includes(strictQuery)) value += 10;
    }
    if (rank !== null) value += Math.max(0, -rank);
    value += tokens.length * 3;
    if (row.updated_at_ms > 0) {
      const ageDays = Math.max(0, (now() - row.updated_at_ms) / DAY_MS);
      value += 20 * Math.pow(0.5, ageDays / 14);
    }
    if (row.restricted === 1) value -= 30;
    return value;
  }

  function runQuery({ query, domains = null, limit = 20, includeRestricted = false, sourceKind = null }) {
    const original = String(query ?? '').trim();
    const normalized = normalizeJa(original, { stripProlonged: true });
    if (normalized === '') return null;
    const tokens = tokenizeQuery(normalized).filter((token) => token !== '');
    const longTokens = tokens.filter((token) => scalarLength(token) >= 3);
    const shortTokens = tokens.filter((token) => scalarLength(token) < 3);
    const ref = parseShortRef(original);
    const found = new Map();
    const needNormBody = shortTokens.length > 0;
    const ftsLimit = Math.max(limit * 8, 80);

    if (ref && !sourceKind) {
      const cols = lightColumns(needNormBody);
      const refs = domains && domains.length > 0
        ? db.prepare(`SELECT ${cols} FROM docs WHERE ref = ? AND domain IN (${parameterList(domains)}) AND (? = 1 OR restricted = 0)`)
            .all(ref, ...domains, includeRestricted ? 1 : 0)
        : db.prepare(`SELECT ${cols} FROM docs WHERE ref = ? AND (? = 1 OR restricted = 0)`).all(ref, includeRestricted ? 1 : 0);
      for (const row of refs) found.set(row.rowid, { row, rank: null, exactRef: true });
    }

    const ranked = ftsRows(longTokens, domains, includeRestricted, ftsLimit, sourceKind, needNormBody);
    for (const [rowid, row] of ranked) found.set(rowid, { row, rank: row.rank ?? null });

    if (longTokens.length === 0) {
      const skipBodyForRef = Boolean(ref && found.size > 0 && tokens.length === 1);
      const instrCap = Math.max(limit * 3, 40);
      for (const row of instrRows(tokens, domains, includeRestricted, instrCap, sourceKind, needNormBody, !skipBodyForRef)) {
        if (!found.has(row.rowid)) found.set(row.rowid, { row, rank: null });
      }
    }

    return { found, tokens, ref, hasShort: shortTokens.length > 0 };
  }

  function toSortedItems(state, original, limit) {
    if (!state || !state.found) return [];
    const { found, tokens, ref, hasShort } = state;
    const items = [];
    for (const { row, rank, exactRef = false } of found.values()) {
      if (!exactRef && hasShort && !tokens.every((token) => tokenMatches(row, token))) continue;
      const scored = { ...row, score: score(row, original, tokens, ref, rank) };
      items.push(rowToItem(scored, original));
    }
    return items
      .sort((a, b) => b.score - a.score || String(a.updatedAt ?? '').localeCompare(String(b.updatedAt ?? '')) * -1 || a.id.localeCompare(b.id))
      .slice(0, Math.max(1, limit));
  }

  function search({ query, domains = null, limit = 20, includeRestricted = false } = {}) {
    const original = String(query ?? '').trim();
    const state = runQuery({ query: original, domains, limit, includeRestricted });
    return toSortedItems(state, original, Math.max(1, limit));
  }

  function searchBrainDocs({ query, k = 50, includeRestricted = true } = {}) {
    const original = String(query ?? '').trim();
    const state = runQuery({ query: original, domains: ['doc'], limit: k, includeRestricted, sourceKind: 'brain' });
    if (!state || !state.found) return [];
    const { found, tokens, hasShort } = state;
    const scored = [];
    for (const { row, rank } of found.values()) {
      if (hasShort && !tokens.every((token) => tokenMatches(row, token))) continue;
      scored.push({ row, score: score(row, original, tokens, null, rank) });
    }
    scored.sort((a, b) => b.score - a.score || b.row.mtime_ms - a.row.mtime_ms || a.row.subtitle.localeCompare(b.row.subtitle));
    return scored.slice(0, Math.max(1, k)).map(({ row }) => ({
      path: row.subtitle,
      section: '',
      lines: null,
      zone: '',
      status: null,
      checked: null,
      relevance: null,
      relevanceStatus: 'unjudged',
      text: makeSnippet(row.body_preview || row.title, original, 4000, (line) => isInternalText(line)),
    }));
  }

  function spotlightItems({ limit = 200 } = {}) {
    const cap = Math.max(1, Math.min(200, Number(limit) || 200));
    const perDomainCap = Math.max(20, cap);
    const items = [];
    for (const domain of ['session', 'task', 'doc']) {
      const rows = db.prepare(`SELECT ${lightColumns(false)}, 0 AS score FROM docs
        WHERE restricted = 0 AND domain = ?
        ORDER BY updated_at_ms DESC, rowid DESC LIMIT ?`).all(domain, perDomainCap);
      for (const row of rows) {
        const item = rowToItem(row, '');
        items.push({ ...item, snippet: row.local_only === 1 ? '' : item.snippet.slice(0, 140) });
      }
    }
    return items
      .sort((a, b) => String(b.updatedAt ?? '').localeCompare(String(a.updatedAt ?? '')))
      .slice(0, cap);
  }

  function close() {
    closed = true;
    if (checkpointTimer) {
      clearTimeout(checkpointTimer);
      checkpointTimer = null;
    }
    db.close();
  }

  return { db, syncSource, search, searchBrainDocs, spotlightItems, close };
}

// Brain's owner search is deliberately lexical and local. `vault` and `policy`
// are the already-created Brain objects; this function never calls a model.
export function searchBrainOwner({ query, k = 5, vault, policy, excludeRestricted = false } = {}) {
  const text = String(query ?? '').trim();
  if (!vault || !policy || text === '') return [];
  const tokens = tokenizeQuery(normalizeJa(text, { stripProlonged: true }));
  const results = [];
  for (const file of vault.list({ allowedAreas: null, owner: true })) {
    if (file.unreadable) continue;
    const zone = zoneOf(policy, file.path);
    if (excludeRestricted && !zone.default) continue;
    let note;
    try { note = vault.read({ path: file.path, allowedAreas: null }); } catch { continue; }
    const visible = visibleText(note.text);
    const haystack = normalizeJa(`${note.path}\n${visible}`, { stripProlonged: true });
    if (!tokens.every((token) => haystack.includes(token))) continue;
    const snippet = makeSnippet(visible, text, 4000, (line) => isInternalText(line));
    results.push({
      path: note.path,
      section: '',
      lines: null,
      zone: note.area,
      status: note.status,
      checked: note.checked,
      relevance: null,
      relevanceStatus: 'unjudged',
      text: snippet,
    });
    if (results.length >= k) break;
  }
  return results;
}
