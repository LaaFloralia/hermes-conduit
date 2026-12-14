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
//            In live servers (`mirrorDelayMs > 0`), mirroring and passive WAL
//            checkpoints run on a dedicated background `worker_threads` worker
//            so hashing, SQLite transactions, and WAL checkpoint `F_FULLFSYNC`
//            never block the HTTP event loop.
//   shadow — dual, plus reads rebuild the document from bridge.db and record a
//            `shadow_mismatch` state event when it differs (rate-limited).
//
// The database never fails a JSON write or read: mirror and shadow errors are
// counted, logged once per area and recorded as `mirror_error` state events.

import { readFileSync, statSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { Worker } from 'node:worker_threads';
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

// One connection per database file per process, shared by synchronous callers.
const connections = new Map();
function sharedDb(path) {
  let db = connections.get(path);
  if (!db) {
    db = openBridgeDb(path);
    connections.set(path, db);
  }
  return db;
}

// Single background worker thread for off-main-thread mirroring and passive WAL checkpoints.
let sharedWorker = null;
let nextWorkerReqId = 1;
const workerPending = new Map();

function settleAllWorkerPending(fallback) {
  const entries = [...workerPending.values()];
  workerPending.clear();
  for (const entry of entries) {
    try { entry.resolve(fallback); } catch { /* ignore */ }
  }
}

function getSqliteWorker() {
  if (sharedWorker) return sharedWorker;
  const worker = new Worker(new URL('./sqlite-worker.mjs', import.meta.url));
  worker.unref();
  worker.on('message', (msg) => {
    const entry = workerPending.get(msg?.id);
    if (entry) {
      workerPending.delete(msg.id);
      entry.resolve(msg);
    }
    if (workerPending.size === 0 && sharedWorker === worker) {
      worker.unref();
    }
  });
  worker.on('error', (err) => {
    if (sharedWorker === worker) sharedWorker = null;
    settleAllWorkerPending({ ok: false, busy: false, error: String(err?.message ?? err) });
  });
  worker.on('exit', (code) => {
    if (sharedWorker === worker) sharedWorker = null;
    if (workerPending.size > 0) {
      settleAllWorkerPending({ ok: false, busy: false, error: `sqlite worker exited (${code})` });
    }
  });
  sharedWorker = worker;
  return worker;
}

function callSqliteWorker(payload) {
  const worker = getSqliteWorker();
  const id = nextWorkerReqId++;
  if (workerPending.size === 0) worker.ref();
  return new Promise((resolve) => {
    workerPending.set(id, { resolve });
    try {
      worker.postMessage({ ...payload, id });
    } catch (err) {
      workerPending.delete(id);
      if (workerPending.size === 0) worker.unref();
      resolve({ ok: false, busy: false, error: String(err?.message ?? err) });
    }
  });
}

export function scheduleSqliteCheckpoint(dbPath, { force = false } = {}) {
  if (!dbPath || dbPath === ':memory:') return Promise.resolve(null);
  return callSqliteWorker({ op: 'checkpoint', dbPath, force }).then((res) => res?.checkpoint ?? null);
}

export async function flushSqliteWorker() {
  if (!sharedWorker || workerPending.size === 0) return;
  await Promise.allSettled([...workerPending.values()].map((entry) => new Promise((resolve) => {
    const prev = entry.resolve;
    entry.resolve = (val) => { prev(val); resolve(val); };
  })));
}

export function closeSharedDbs() {
  for (const db of connections.values()) {
    try { db.close(); } catch { /* already closed */ }
  }
  connections.clear();
  if (sharedWorker) {
    const worker = sharedWorker;
    sharedWorker = null;
    settleAllWorkerPending({ ok: true, stats: null, skipped: true });
    worker.unref();
    try { worker.postMessage({ id: 0, op: 'close' }); } catch { /* ignore */ }
    return worker.terminate();
  }
  return undefined;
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
    mirrorWorker: mirrorWorkerOpt = null,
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

  const targetDbPath = dbPath ?? bridgeDbPath(json.file);
  const useWorker = mirrorWorkerOpt === true
    || (mirrorWorkerOpt !== false
      && process.env.NODE_TEST_CONTEXT === undefined
      && mirrorDelayMs > 0
      && !injectedDb
      && mode === 'dual');

  const status = {
    mode,
    area: area.area,
    worker: useWorker,
    mirrors: 0,
    errors: 0,
    busyDeferrals: 0,
    lastStats: null,
    lastShadow: null,
    lastError: null,
  };
  let db = injectedDb;
  let dbFailed = false;
  let timer = null;
  let busyRetries = 0;
  let lastShadowKey = null;
  let lastShadowAt = 0;
  let warned = false;
  let workerInFlight = null;
  let workerQueued = false;
  let workerSeedOnly = false;

  function database() {
    if (db) return db;
    if (dbFailed) return null;
    try {
      db = sharedDb(targetDbPath);
    } catch (error) {
      dbFailed = true;
      fail(error);
    }
    return db;
  }

  function recordHostFailure(message) {
    status.errors += 1;
    status.lastError = String(message).slice(0, 300);
    if (!warned) {
      warned = true;
      log(`bridge.db ${area.area}: mirror disabled for this write (${status.lastError})`);
    }
  }

  function fail(error) {
    recordHostFailure(error?.message ?? error);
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

  function runWorkerMirror() {
    timer = null;
    if (workerInFlight) {
      workerQueued = true;
      return workerInFlight;
    }
    const seedOnlyPass = workerSeedOnly;
    workerSeedOnly = false;
    workerInFlight = (async () => {
      const res = await callSqliteWorker({
        op: 'mirror',
        dbPath: targetDbPath,
        file: json.file,
      });
      if (res?.ok) {
        busyRetries = 0;
        if (res.stats) {
          status.lastStats = res.stats;
          if (!(seedOnlyPass && res.skipped)) {
            status.mirrors += 1;
          }
        }
        return status.lastStats;
      }
      if (res?.busy && busyRetries < 15) {
        busyRetries += 1;
        status.busyDeferrals += 1;
        if (!timer) {
          const retryMs = Math.min(250, Math.max(50, mirrorDelayMs || 50));
          timer = setTimeout(() => { void runWorkerMirror(); }, retryMs);
          timer.unref?.();
        }
        return null;
      }
      busyRetries = 0;
      recordHostFailure(res?.error ?? 'worker mirror failed');
      return null;
    })().finally(() => {
      workerInFlight = null;
      if (workerQueued) {
        workerQueued = false;
        void runWorkerMirror();
      }
    });
    return workerInFlight;
  }

  function scheduleMirror({ seedOnly = false } = {}) {
    if (!useWorker) {
      if (mirrorDelayMs <= 0) return mirrorNow({ nonBlocking: false });
      if (timer) return null; // the pending pass reads the newest file anyway
      timer = setTimeout(() => mirrorNow({ nonBlocking: true }), mirrorDelayMs);
      timer.unref?.();
      return null;
    }
    if (!seedOnly) workerSeedOnly = false;
    else if (!timer && !workerInFlight) workerSeedOnly = true;
    if (mirrorDelayMs <= 0) {
      void runWorkerMirror();
      return null;
    }
    if (timer) return null;
    timer = setTimeout(() => { void runWorkerMirror(); }, mirrorDelayMs);
    timer.unref?.();
    return null;
  }

  // An area that has not been written since the mirror was switched on would
  // stay absent until its next write: seed it once, on first use.
  let seeded = false;
  function ensureSeeded() {
    if (seeded) return;
    seeded = true;
    if (useWorker) {
      if (statKey(json.file)) scheduleMirror({ seedOnly: true });
      return;
    }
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
      if (timer) {
        clearTimeout(timer);
        timer = null;
      }
      return mirrorNow();
    },
    async flushMirrorAsync() {
      if (timer) {
        clearTimeout(timer);
        timer = null;
      }
      if (useWorker) {
        return runWorkerMirror();
      }
      return mirrorNow();
    },
    mirrorStatus: () => ({ ...status }),
  };
}
