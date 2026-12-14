// Drop-in replacement for `createJsonFile` that mirrors the document into
// bridge.db (Harness Phase 1-B). Same arguments, same returned interface
// (`file`, `read`, `readView`, `mutate(fn, { tag })`, `subscribe`).
//
// Modes (`LAA_BRIDGE_DB_MODE`, else the `bridge-db.mode` file in the state
// directory; read once per store at construction; `LAA_BRIDGE_DB_MIRROR_DELAY_MS`
// sets the write coalescing window, default 250 ms, 0 = mirror synchronously):
//   off    — default. Returns the plain createJsonFile object: no behaviour change.
//   dual   — JSON stays the source of truth; after every committed write the
//            document is mirrored into bridge.db (coalesced, row-diffed).
//   shadow — dual, plus reads rebuild the document from bridge.db and record a
//            `shadow_mismatch` state event when it differs (rate-limited).
//
// The database never fails a JSON write or read: mirror and shadow errors are
// counted, logged once per area and recorded as `mirror_error` state events.

import { readFileSync, statSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { createJsonFile, SKIP_WRITE } from '../routes/state-file.mjs';
import { areaForFile } from './areas.mjs';
import { openBridgeDb } from './bridge-db.mjs';
import { compareShadow, mirrorDocument, recordMirrorError } from './mirror.mjs';

export const DB_MODES = Object.freeze(['off', 'dual', 'shadow']);
export const DB_MODE_ENV = 'LAA_BRIDGE_DB_MODE';
export const DB_DELAY_ENV = 'LAA_BRIDGE_DB_MIRROR_DELAY_MS';

export const DB_MODE_FILE = 'bridge-db.mode';

// The environment wins; otherwise a one-word `bridge-db.mode` file beside the
// state files turns the mirror on, so enabling or rolling back needs only a
// `launchctl kickstart -k` (no plist edit, no bootout).
export function resolveDbMode(env = process.env, stateDir = null) {
  const raw = env[DB_MODE_ENV];
  if (raw !== undefined && raw !== '') return DB_MODES.includes(raw) ? raw : 'off';
  if (!stateDir) return 'off';
  try {
    const value = readFileSync(join(stateDir, DB_MODE_FILE), 'utf8').trim();
    return DB_MODES.includes(value) ? value : 'off';
  } catch {
    return 'off';
  }
}

export const bridgeDbPath = (file) => join(dirname(file), 'bridge.db');

// One connection per database file per process, shared by every store.
const connections = new Map();
function sharedDb(path) {
  let db = connections.get(path);
  if (!db) {
    db = openBridgeDb(path);
    connections.set(path, db);
  }
  return db;
}
export function closeSharedDbs() {
  for (const db of connections.values()) {
    try { db.close(); } catch { /* already closed */ }
  }
  connections.clear();
}

const statKey = (file) => {
  try {
    const st = statSync(file);
    return `${st.mtimeMs}:${st.size}:${st.ino}`;
  } catch {
    return null;
  }
};

export function createStateFile(options) {
  const {
    db: injectedDb = null,
    dbPath = null,
    mode: forcedMode = null,
    env = process.env,
    mirrorDelayMs: givenDelay = null,
    shadowIntervalMs = 60_000,
    log = (line) => process.stderr.write(`${line}\n`),
    ...jsonOptions
  } = options;
  const json = createJsonFile(jsonOptions);
  const envDelay = Number.parseInt(env[DB_DELAY_ENV] ?? '', 10);
  const mirrorDelayMs = givenDelay ?? (Number.isSafeInteger(envDelay) && envDelay >= 0 ? envDelay : 250);
  const area = areaForFile(jsonOptions.file);
  const mode = forcedMode ?? resolveDbMode(env, dirname(json.file));
  if (!area || mode === 'off') return json;

  const status = { mode, area: area.area, mirrors: 0, errors: 0, busyDeferrals: 0, lastStats: null, lastShadow: null, lastError: null };
  let db = injectedDb;
  let dbFailed = false;
  let timer = null;
  let busyRetries = 0;
  let lastShadowKey = null;
  let lastShadowAt = 0;
  let warned = false;

  function database() {
    if (db) return db;
    if (dbFailed) return null;
    try {
      db = sharedDb(dbPath ?? bridgeDbPath(json.file));
    } catch (error) {
      dbFailed = true;
      fail(error);
    }
    return db;
  }

  function fail(error) {
    status.errors += 1;
    status.lastError = String(error?.message ?? error).slice(0, 300);
    if (!warned) {
      warned = true;
      log(`bridge.db ${area.area}: mirror disabled for this write (${status.lastError})`);
    }
    if (db) recordMirrorError(db, area, error);
  }

  function isSqliteBusy(error) {
    if (!error) return false;
    if (typeof error.errcode === 'number' && (error.errcode & 0xff) === 5) return true;
    return /database is locked|SQLITE_BUSY/i.test(String(error.message ?? error));
  }

  function mirrorNow({ nonBlocking = false } = {}) {
    timer = null;
    const handle = database();
    if (!handle) return null;
    if (nonBlocking) {
      try { handle.exec('PRAGMA busy_timeout = 35'); } catch { /* ignore */ }
    }
    try {
      // Read the file inside the transaction: see mirrorDocument.
      status.lastStats = mirrorDocument(handle, area, () => ({ sourceKey: statKey(json.file), doc: json.readView() }), { file: json.file });
      status.mirrors += 1;
      busyRetries = 0;
      return status.lastStats;
    } catch (error) {
      if (nonBlocking && isSqliteBusy(error) && busyRetries < 15) {
        busyRetries += 1;
        status.busyDeferrals += 1;
        if (!timer) {
          const retryMs = Math.min(250, Math.max(50, mirrorDelayMs));
          timer = setTimeout(() => mirrorNow({ nonBlocking: true }), retryMs);
          timer.unref?.();
        }
        return null;
      }
      busyRetries = 0;
      fail(error);
      return null;
    } finally {
      if (nonBlocking) {
        try { handle.exec('PRAGMA busy_timeout = 2000'); } catch { /* ignore */ }
      }
    }
  }

  function scheduleMirror() {
    if (mirrorDelayMs <= 0) return mirrorNow({ nonBlocking: false });
    if (timer) return null; // the pending pass reads the newest file anyway
    timer = setTimeout(() => mirrorNow({ nonBlocking: true }), mirrorDelayMs);
    timer.unref?.();
    return null;
  }

  // An area that has not been written since the mirror was switched on would
  // stay absent until its next write: seed it once, on first use.
  let seeded = false;
  function ensureSeeded() {
    if (seeded) return;
    seeded = true;
    const handle = database();
    if (!handle) return;
    try {
      const meta = handle.prepare('SELECT 1 AS present FROM area_meta WHERE area = ?').get(area.area);
      if (!meta && statKey(json.file)) scheduleMirror();
    } catch (error) {
      fail(error);
    }
  }

  function shadow(doc) {
    if (mode !== 'shadow') return;
    const key = statKey(json.file);
    const nowMs = Date.now();
    if (key === lastShadowKey || nowMs - lastShadowAt < shadowIntervalMs) return;
    if (timer) return; // a mirror is pending: comparing now would report its lag
    const handle = database();
    if (!handle) return;
    lastShadowKey = key;
    lastShadowAt = nowMs;
    try {
      status.lastShadow = compareShadow(handle, area, doc);
    } catch (error) {
      fail(error);
    }
  }

  return {
    file: json.file,
    read(options) {
      ensureSeeded();
      const doc = json.read(options);
      shadow(doc);
      return doc;
    },
    readView() {
      ensureSeeded();
      const doc = json.readView();
      shadow(doc);
      return doc;
    },
    mutate(fn, mutateOptions) {
      seeded = true; // a write mirrors the whole document anyway
      let wrote = false;
      const result = json.mutate((state, ctx) => {
        let skipped = false;
        const raw = fn(state, { skipWrite() { skipped = true; ctx.skipWrite(); } });
        if (raw !== null && typeof raw === 'object' && Object.hasOwn(raw, SKIP_WRITE)) skipped = true;
        wrote = !skipped;
        return raw;
      }, mutateOptions);
      if (wrote) scheduleMirror();
      return result;
    },
    subscribe: json.subscribe,
    // Operator/test helpers; not part of the createJsonFile interface.
    flushMirror() {
      if (timer) clearTimeout(timer);
      return mirrorNow();
    },
    mirrorStatus: () => ({ ...status }),
  };
}
