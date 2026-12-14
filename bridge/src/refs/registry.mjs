// The short-number registry: one file next to state.json, written only by the
// Bridge server. A ref is an alias on top of an identity the source already
// owns (Linear issue id, session id, project id, routine id, skill name), so
// nothing here can rename or replace the object it points at.
//
// Allocation: a key that held a number before gets it back when the number is
// free (restore keeps its number). Otherwise the smallest free number wins,
// skipping numbers another key released within the last 24 hours so a stale
// chat message cannot silently point at a new object.
//
// Release happens only on a complete successful read of the kind's source, or
// on a Bridge-mediated archive/delete. A failed or paginated read never calls
// `observeComplete`, which is why this module has no partial-read entry point.

import { statSync } from 'node:fs';
import { StateFileError } from '../routes/state-file.mjs';
import { createJsonFile } from '../routes/state-file.mjs';

export const REFS_SCHEMA = 1;
export const COOLDOWN_MS = 24 * 60 * 60 * 1000;
export const HISTORY_MS = 30 * 24 * 60 * 60 * 1000;
export const MAX_N = 99999;
export const KINDS = Object.freeze(['task', 'session', 'project', 'routine', 'skill', 'decision', 'finding']);
export const PREFIX = Object.freeze({ task: 'T', session: 'S', project: 'P', routine: 'R', skill: 'K', decision: 'J', finding: 'F' });
export const KIND_BY_PREFIX = Object.freeze({ T: 'task', S: 'session', P: 'project', R: 'routine', K: 'skill', J: 'decision', F: 'finding' });
const PREFIX_PATTERN = /^([TSPRKJF])0*([1-9][0-9]{0,4})$/;

export class RefInputError extends Error {
  constructor(message = 'ref must look like T12') {
    super(message);
    this.name = 'RefInputError';
    this.code = 'ref_invalid';
  }
}

// NFKC folds full-width letters and digits; spaces, `-` and `_` are spoken or
// typed as separators, so `Ｔ１２`, `t 12` and `T-12` all become T12.
export function normalizeRefInput(input) {
  if (typeof input !== 'string') return null;
  const compact = input.normalize('NFKC').trim().replace(/[\s_-]/g, '').toUpperCase();
  const match = PREFIX_PATTERN.exec(compact);
  if (!match) return null;
  const n = Number(match[2]);
  if (!Number.isInteger(n) || n < 1 || n > MAX_N) return null;
  const kind = KIND_BY_PREFIX[match[1]];
  return { ref: `${PREFIX[kind]}${n}`, kind, n };
}

export function requireRefInput(input) {
  const normalized = normalizeRefInput(input);
  if (!normalized) throw new RefInputError();
  return normalized;
}

function cleanTitle(raw) {
  if (typeof raw !== 'string') return '';
  return raw.trim().slice(0, 200);
}

function copy(value) {
  return structuredClone(value);
}

function parseIdentifierNumber(identifier) {
  const match = /(\d+)\s*$/.exec(typeof identifier === 'string' ? identifier : '');
  return match ? Number(match[1]) : Number.MAX_SAFE_INTEGER;
}

// Initial bulk assignment order (contract): oldest first per kind. Tasks use
// the Linear identifier's number so BUS-12 precedes BUS-130.
export function orderRefItems(kind, items) {
  const rows = items.map((item, index) => ({ item, index }));
  rows.sort((a, b) => {
    const x = a.item;
    const y = b.item;
    let primary = 0;
    if (kind === 'task') {
      primary = parseIdentifierNumber(x.external?.linear) - parseIdentifierNumber(y.external?.linear);
    } else if (kind === 'session' || kind === 'project' || kind === 'decision' || kind === 'finding') {
      primary = String(x.createdAt ?? '').localeCompare(String(y.createdAt ?? ''));
    }
    if (primary !== 0) return primary;
    const keyOrder = String(x.key).localeCompare(String(y.key));
    if (keyOrder !== 0) return keyOrder;
    return a.index - b.index;
  });
  return rows.map((row) => row.item);
}

export function createRefRegistry({ file, now = () => Date.now() }) {
  const state = createJsonFile({
    file,
    schema: REFS_SCHEMA,
    initial: () => ({ records: [], observedAt: Object.fromEntries(KINDS.map((kind) => [kind, null])) }),
  });

  // List decoration asks for one ref per row; parse the file once per change
  // instead of once per row. Callers of readDoc never mutate the result.
  let cached = null;
  function readDoc() {
    let stamp = null;
    try {
      const info = statSync(file);
      stamp = `${info.ino}:${info.size}:${info.mtimeMs}`;
    } catch {
      // Missing file: fall through to the store, which returns the initial doc.
    }
    if (stamp !== null && cached?.stamp === stamp) return cached.doc;
    const doc = state.read();
    // A document that is valid JSON but not a registry is corrupt in the same
    // way: refuse it instead of starting over and handing out numbers twice.
    if (!Array.isArray(doc.records) || !doc.observedAt || typeof doc.observedAt !== 'object') {
      throw new StateFileError('state_corrupt', 'refs registry has an unexpected shape');
    }
    cached = stamp === null ? null : { stamp, doc };
    return doc;
  }

  // Track the latest observation timestamp in memory so unchanged periodic
  // `observeComplete` passes can skip rewriting/fsyncing the full multi-MB
  // refs.json while still surfacing fresh `observedAt` timestamps.
  const liveObservedAt = new Map();

  // Every write goes through the same shape check as a read: a document that
  // is not a registry must be surfaced, never repaired in place.
  function mutate(fn) {
    return state.mutate((doc, ctx) => {
      if (!Array.isArray(doc.records) || !doc.observedAt || typeof doc.observedAt !== 'object') {
        throw new StateFileError('state_corrupt', 'refs registry has an unexpected shape');
      }
      return fn(doc, ctx);
    });
  }

  function needsPrune(doc, at) {
    const cutoff = at - HISTORY_MS;
    return doc.records.some((record) => record.releasedAt !== null && Date.parse(record.releasedAt) < cutoff);
  }

  function prune(doc, at) {
    const cutoff = at - HISTORY_MS;
    const before = doc.records.length;
    doc.records = doc.records.filter((record) => record.releasedAt === null || Date.parse(record.releasedAt) >= cutoff);
    return doc.records.length !== before;
  }

  function heldNumber(record) {
    return record.releasedAt === null;
  }

  function sameExternal(a, b) {
    if (a === b) return true;
    return JSON.stringify(a ?? {}) === JSON.stringify(b ?? {});
  }

  function chooseNumber(doc, kind, key, at) {
    const held = new Set(doc.records.filter((r) => r.kind === kind && heldNumber(r)).map((r) => r.n));
    const cooling = new Set(doc.records
      .filter((r) => r.kind === kind && r.key !== key && r.releasedAt !== null
        && Date.parse(r.releasedAt) >= at - COOLDOWN_MS)
      .map((r) => r.n));
    for (let n = 1; n <= MAX_N; n += 1) {
      if (!held.has(n) && !cooling.has(n)) return n;
    }
    throw new StateFileError('refs_full', `no free ${PREFIX[kind]} number below ${MAX_N}`);
  }

  function assignIn(doc, { kind, key, title, external }, at) {
    const held = doc.records.find((r) => r.kind === kind && r.key === key && heldNumber(r));
    if (held) {
      let changed = false;
      const nextTitle = cleanTitle(title);
      if (held.title !== nextTitle) {
        held.title = nextTitle;
        changed = true;
      }
      if (external !== undefined && !sameExternal(held.external, external)) {
        held.external = external;
        changed = true;
      }
      return { record: held, changed };
    }

    const heldNums = new Set(doc.records.filter((r) => r.kind === kind && heldNumber(r)).map((r) => r.n));
    const prior = doc.records
      .filter((r) => r.kind === kind && r.key === key && r.releasedAt !== null)
      .sort((a, b) => String(b.releasedAt).localeCompare(String(a.releasedAt)));
    const restorable = prior.find((r) => !heldNums.has(r.n));
    const n = restorable ? restorable.n : chooseNumber(doc, kind, key, at);
    const record = {
      ref: `${PREFIX[kind]}${n}`,
      kind,
      n,
      key,
      title: cleanTitle(title),
      external: external ?? {},
      assignedAt: new Date(at).toISOString(),
      releasedAt: null,
    };
    doc.records.push(record);
    return { record, changed: true };
  }

  function activeRecord(doc, kind, key) {
    return doc.records.find((r) => r.kind === kind && r.key === key && heldNumber(r)) ?? null;
  }

  return {
    file,
    read: readDoc,

    assign({ kind, key, title = '', external = {} } = {}) {
      if (!KINDS.includes(kind)) throw new TypeError(`unknown ref kind: ${kind}`);
      if (typeof key !== 'string' || key === '') throw new TypeError('ref key must be a non-empty string');
      const at = now();
      const record = mutate((doc, ctx) => {
        const pruned = prune(doc, at);
        const { record: rec, changed } = assignIn(doc, { kind, key, title, external }, at);
        if (!pruned && !changed) ctx.skipWrite();
        return copy(rec);
      });
      return record;
    },

    // The only release path for a read: `items` is the complete live set.
    observeComplete(kind, items) {
      if (!KINDS.includes(kind)) throw new TypeError(`unknown ref kind: ${kind}`);
      if (!Array.isArray(items)) throw new TypeError('ref items must be an array');
      const at = now();
      const iso = new Date(at).toISOString();
      const ordered = orderRefItems(kind, items.filter((item) => typeof item?.key === 'string' && item.key !== ''));
      // Fast read-only no-op check: avoid lock + 1.5 MB clone/JSON.stringify/fsync
      // when periodic 5s/60s observers see the exact same held set and titles.
      const current = readDoc();
      if (current.observedAt[kind] != null && !needsPrune(current, at)) {
        const heldByKey = new Map();
        for (const rec of current.records) {
          if (rec.kind === kind && heldNumber(rec)) heldByKey.set(rec.key, rec);
        }
        const uniqueOrdered = [];
        const seen = new Set();
        for (const item of ordered) {
          if (seen.has(item.key)) continue;
          seen.add(item.key);
          uniqueOrdered.push(item);
        }
        let unchanged = heldByKey.size === uniqueOrdered.length;
        if (unchanged) {
          for (const item of uniqueOrdered) {
            const held = heldByKey.get(item.key);
            if (!held) { unchanged = false; break; }
            const nextTitle = cleanTitle(item.title);
            if (held.title !== nextTitle || !sameExternal(held.external, item.external ?? {})) {
              unchanged = false;
              break;
            }
          }
        }
        if (unchanged) {
          liveObservedAt.set(kind, iso);
          return { assigned: 0, released: 0, held: ordered.length };
        }
      }
      return mutate((doc, ctx) => {
        let dirty = prune(doc, at);
        const keys = new Set(ordered.map((item) => item.key));
        let released = 0;
        let assigned = 0;
        for (const record of doc.records) {
          if (record.kind !== kind || !heldNumber(record)) continue;
          if (!keys.has(record.key)) {
            record.releasedAt = iso;
            released += 1;
            dirty = true;
          }
        }
        const seen = new Set();
        for (const item of ordered) {
          if (seen.has(item.key)) continue;
          seen.add(item.key);
          const before = activeRecord(doc, kind, item.key);
          const { record, changed } = assignIn(doc, { kind, key: item.key, title: item.title, external: item.external ?? {} }, at);
          if (!before) {
            assigned += 1;
            dirty = true;
          } else {
            if (changed) dirty = true;
            if (item.title !== undefined) {
              const cleaned = cleanTitle(item.title);
              if (record.title !== cleaned) {
                record.title = cleaned;
                dirty = true;
              }
            }
          }
        }
        if (doc.observedAt[kind] == null) dirty = true;
        liveObservedAt.set(kind, iso);
        if (dirty) {
          doc.observedAt[kind] = iso;
        } else {
          ctx.skipWrite();
        }
        return { assigned, released, held: ordered.length };
      });
    },

    release(kind, key) {
      if (!KINDS.includes(kind)) throw new TypeError(`unknown ref kind: ${kind}`);
      const at = now();
      return mutate((doc, ctx) => {
        const record = activeRecord(doc, kind, key);
        if (!record) {
          ctx.skipWrite();
          return null;
        }
        record.releasedAt = new Date(at).toISOString();
        return copy(record);
      });
    },

    refFor(kind, key) {
      const record = activeRecord(readDoc(), kind, key);
      return record ? record.ref : null;
    },

    held(kinds = KINDS) {
      const doc = readDoc();
      const wanted = new Set(typeof kinds === 'string' ? [kinds] : kinds);
      return doc.records
        .filter((record) => heldNumber(record) && wanted.has(record.kind))
        .sort((a, b) => KINDS.indexOf(a.kind) - KINDS.indexOf(b.kind) || a.n - b.n)
        .map((record) => copy(record));
    },

    observedAt(kinds = KINDS) {
      const doc = readDoc();
      const list = typeof kinds === 'string' ? [kinds] : kinds;
      const out = {};
      for (const kind of list) {
        const disk = doc.observedAt[kind] ?? null;
        const mem = liveObservedAt.get(kind) ?? null;
        out[kind] = disk && mem ? (mem > disk ? mem : disk) : (mem ?? disk);
      }
      return out;
    },

    resolve(input) {
      const normalized = requireRefInput(input);
      const doc = readDoc();
      const holder = doc.records.find((r) => r.ref === normalized.ref && heldNumber(r)) ?? null;
      const previous = doc.records
        .filter((r) => r.ref === normalized.ref && r.releasedAt !== null
          && Date.parse(r.releasedAt) >= now() - HISTORY_MS)
        .sort((a, b) => String(b.releasedAt).localeCompare(String(a.releasedAt)))
        .map((record) => copy(record));
      return {
        ref: normalized.ref,
        kind: normalized.kind,
        status: holder ? 'active' : previous.length > 0 ? 'released' : 'unknown',
        holder: holder ? copy(holder) : null,
        previous,
      };
    },
  };
}
