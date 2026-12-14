// Dedicated background worker thread for non-blocking SQLite operations:
//   1) Coalesced JSON -> bridge.db row-diff mirroring (`op: 'mirror'`)
//   2) Off-main-thread passive WAL checkpoints (`op: 'checkpoint'`) for bridge.db
//      and search-index.sqlite so `fcntl(F_FULLFSYNC)` inside `sqlite3WalCheckpoint`
//      never blocks the Bridge HTTP event loop under macOS VM swap pressure.

import { readFileSync, statSync } from 'node:fs';
import { DatabaseSync } from 'node:sqlite';
import { parentPort } from 'node:worker_threads';
import { areaForFile } from './areas.mjs';
import { openBridgeDb } from './bridge-db.mjs';
import { mirrorDocument, recordMirrorError } from './mirror.mjs';

const CHECKPOINT_MIN_INTERVAL_MS = 15_000;

const bridgeDbs = new Map();
const auxDbs = new Map();
const lastCheckpointAt = new Map();

function isSqliteBusy(error) {
  if (!error) return false;
  if (typeof error.errcode === 'number' && (error.errcode & 0xff) === 5) return true;
  return /database is locked|SQLITE_BUSY/i.test(String(error.message ?? error));
}

function getBridgeDb(dbPath) {
  let db = bridgeDbs.get(dbPath);
  if (!db) {
    db = openBridgeDb(dbPath);
    // Disable automatic checkpoint inside COMMIT and run explicit PASSIVE checkpoints
    // on this worker thread at bounded intervals.
    db.exec('PRAGMA busy_timeout = 500; PRAGMA wal_autocheckpoint = 0;');
    bridgeDbs.set(dbPath, db);
  }
  return db;
}

function getAuxDb(dbPath) {
  const existingBridge = bridgeDbs.get(dbPath);
  if (existingBridge) return existingBridge;
  let db = auxDbs.get(dbPath);
  if (!db) {
    db = new DatabaseSync(dbPath);
    db.exec('PRAGMA busy_timeout = 250;');
    auxDbs.set(dbPath, db);
  }
  return db;
}

function maybePassiveCheckpoint(db, dbPath, force = false) {
  const nowMs = Date.now();
  if (!force && nowMs - (lastCheckpointAt.get(dbPath) ?? 0) < CHECKPOINT_MIN_INTERVAL_MS) {
    return null;
  }
  lastCheckpointAt.set(dbPath, nowMs);
  try {
    const row = db.prepare('PRAGMA wal_checkpoint(PASSIVE)').get();
    return row ? { busy: row.busy, log: row.log, checkpointed: row.checkpointed } : null;
  } catch {
    return null;
  }
}

function closeAll() {
  for (const db of bridgeDbs.values()) {
    try { db.close(); } catch { /* ignore */ }
  }
  bridgeDbs.clear();
  for (const db of auxDbs.values()) {
    try { db.close(); } catch { /* ignore */ }
  }
  auxDbs.clear();
  lastCheckpointAt.clear();
}

parentPort?.on('message', (msg) => {
  const id = msg?.id;
  try {
    if (msg?.op === 'mirror') {
      const { dbPath, file } = msg;
      const area = areaForFile(file);
      if (!area) {
        parentPort.postMessage({ id, ok: true, stats: null, skipped: true });
        return;
      }
      const db = getBridgeDb(dbPath);
      try {
        const stats = mirrorDocument(db, area, () => {
          const st = statSync(file);
          const raw = readFileSync(file, 'utf8');
          return {
            sourceKey: `${st.mtimeMs}:${st.size}:${st.ino}`,
            doc: JSON.parse(raw),
          };
        }, { file });
        if (!stats.skipped) {
          maybePassiveCheckpoint(db, dbPath, false);
        }
        parentPort.postMessage({ id, ok: true, stats, skipped: stats.skipped === true });
      } catch (error) {
        if (error?.code === 'ENOENT') {
          parentPort.postMessage({ id, ok: true, stats: null, skipped: true });
          return;
        }
        if (isSqliteBusy(error)) {
          parentPort.postMessage({
            id,
            ok: false,
            busy: true,
            error: String(error?.message ?? error).slice(0, 300),
          });
          return;
        }
        try { recordMirrorError(db, area, error); } catch { /* ignore */ }
        parentPort.postMessage({
          id,
          ok: false,
          busy: false,
          error: String(error?.message ?? error).slice(0, 300),
        });
      }
      return;
    }

    if (msg?.op === 'checkpoint') {
      const { dbPath, force = false } = msg;
      const db = getAuxDb(dbPath);
      const checkpoint = maybePassiveCheckpoint(db, dbPath, force);
      parentPort.postMessage({ id, ok: true, checkpoint });
      return;
    }

    if (msg?.op === 'close') {
      closeAll();
      parentPort.postMessage({ id, ok: true });
      return;
    }

    parentPort.postMessage({ id, ok: false, busy: false, error: `unknown op: ${String(msg?.op)}` });
  } catch (error) {
    parentPort.postMessage({
      id,
      ok: false,
      busy: isSqliteBusy(error),
      error: String(error?.message ?? error).slice(0, 300),
    });
  }
});
