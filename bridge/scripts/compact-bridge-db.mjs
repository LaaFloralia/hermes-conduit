#!/usr/bin/env node
// Safely rebuild and compact bridge.db from the authoritative JSON state files
// while preserving settings and non-storm state_events audit history.
//
// Usage:
//   node scripts/compact-bridge-db.mjs --dry-run [--state-dir DIR]
//   node scripts/compact-bridge-db.mjs --apply   [--state-dir DIR] [--keep-backup]
//
// Always follow `--apply` with `laa-service-reload com.laa.bridge` so the live
// Bridge process closes its old SQLite fd and opens the compacted database.

import { DatabaseSync } from 'node:sqlite';
import {
  chmodSync,
  existsSync,
  readFileSync,
  renameSync,
  rmSync,
  statSync,
} from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { AREAS } from '../src/store/areas.mjs';
import { openBridgeDb } from '../src/store/bridge-db.mjs';
import { compareShadow, mirrorDocument } from '../src/store/mirror.mjs';

export const DEFAULT_STORM_START = '2026-12-07T18:08:00Z';
export const DEFAULT_STORM_END = '2026-12-07T23:25:00Z';

function fileSize(path) {
  try {
    return statSync(path).size;
  } catch {
    return 0;
  }
}

function dbTotalSize(dbPath) {
  return fileSize(dbPath) + fileSize(`${dbPath}-wal`) + fileSize(`${dbPath}-shm`);
}

function safeUnlink(path) {
  try {
    rmSync(path, { force: true });
  } catch {
    /* ignore */
  }
}

export function compactBridgeDb({
  stateDir,
  dbPath = join(stateDir, 'bridge.db'),
  apply = false,
  keepBackup = false,
  stormStart = DEFAULT_STORM_START,
  stormEnd = DEFAULT_STORM_END,
  maxSessionUpdates = 10_000,
} = {}) {
  const beforeBytes = dbTotalSize(dbPath);
  const tmpPath = `${dbPath}.compact.${process.pid}.${Date.now()}.tmp`;
  const backupPath = `${dbPath}.pre-compact.${process.pid}.bak`;
  const report = {
    stateDir,
    dbPath,
    apply,
    beforeBytes,
    afterBytes: 0,
    preservedEvents: 0,
    droppedStormEvents: 0,
    droppedExcessSessionUpdates: 0,
    areas: [],
    shadowMatched: false,
    integrity: null,
    swapped: false,
    backupPath: null,
  };

  try {
    const dest = openBridgeDb(tmpPath, { createDir: true });
    try {
      // 1. Preserve settings and non-storm state_events from existing bridge.db.
      if (existsSync(dbPath)) {
        const src = new DatabaseSync(dbPath, { readOnly: true });
        try {
          const settings = src.prepare('SELECT key, value FROM settings').all();
          const upsertSetting = dest.prepare(
            'INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value'
          );
          for (const row of settings) upsertSetting.run(row.key, row.value);

          const stormCountRow = src.prepare(
            `SELECT count(*) AS n FROM state_events
             WHERE area = 'sessions' AND op = 'update' AND at >= ? AND at <= ?`
          ).get(stormStart, stormEnd);
          report.droppedStormEvents = stormCountRow?.n ?? 0;

          // Keep all non-(sessions/update) events unconditionally, plus up to
          // `maxSessionUpdates` most recent non-storm sessions/update events.
          const sessionUpdateRows = src.prepare(
            `SELECT seq FROM state_events
             WHERE area = 'sessions' AND op = 'update' AND NOT (at >= ? AND at <= ?)
             ORDER BY seq DESC`
          ).all(stormStart, stormEnd);
          const minKeptSessionUpdateSeq = sessionUpdateRows.length > maxSessionUpdates
            ? sessionUpdateRows[maxSessionUpdates - 1].seq
            : 0;
          if (sessionUpdateRows.length > maxSessionUpdates) {
            report.droppedExcessSessionUpdates = sessionUpdateRows.length - maxSessionUpdates;
          }

          const insertEvent = dest.prepare(
            `INSERT INTO state_events (at, area, entity, entity_id, op, before_hash, after_hash, data)
             VALUES (?, ?, ?, ?, ?, ?, ?, ?)`
          );
          const rows = src.prepare(
            `SELECT at, area, entity, entity_id, op, before_hash, after_hash, data
             FROM state_events
             WHERE NOT (area = 'sessions' AND op = 'update')
                OR (NOT (at >= ? AND at <= ?) AND seq >= ?)
             ORDER BY seq ASC`
          ).all(stormStart, stormEnd, minKeptSessionUpdateSeq);

          dest.exec('BEGIN IMMEDIATE');
          try {
            for (const row of rows) {
              insertEvent.run(
                row.at,
                row.area,
                row.entity,
                row.entity_id,
                row.op,
                row.before_hash,
                row.after_hash,
                row.data
              );
            }
            dest.exec('COMMIT');
          } catch (error) {
            if (dest.isTransaction) dest.exec('ROLLBACK');
            throw error;
          }
          report.preservedEvents = rows.length;
        } finally {
          src.close();
        }
      }

      // 2. Mirror authoritative JSON documents into fresh tables and verify shadow round-trip.
      let allShadowMatched = true;
      for (const area of AREAS) {
        const file = join(stateDir, area.file);
        if (!existsSync(file)) {
          report.areas.push({ area: area.area, missing: true });
          continue;
        }
        const doc = JSON.parse(readFileSync(file, 'utf8'));
        const stats = mirrorDocument(dest, area, doc, { file, force: true });
        const shadow = compareShadow(dest, area, doc);
        if (!shadow.match) allShadowMatched = false;
        report.areas.push({
          area: area.area,
          inserted: stats.inserted,
          rejected: stats.rejected,
          shadowMatch: shadow.match,
        });
      }
      report.shadowMatched = allShadowMatched;
      if (!allShadowMatched) {
        throw new Error('shadow verification failed during compaction; aborting swap');
      }

      // 3. Verify integrity on the populated database, then close and checkpoint
      //    from a statement-free connection so WAL is truncated cleanly.
      const integrityRow = dest.prepare('PRAGMA integrity_check;').get();
      report.integrity = integrityRow?.integrity_check ?? String(integrityRow);
      if (report.integrity !== 'ok') {
        throw new Error(`SQLite integrity_check failed: ${report.integrity}`);
      }
    } finally {
      dest.close();
    }

    const checkpointDb = new DatabaseSync(tmpPath);
    try {
      checkpointDb.exec('PRAGMA wal_checkpoint(TRUNCATE);');
    } finally {
      checkpointDb.close();
    }

    safeUnlink(`${tmpPath}-wal`);
    safeUnlink(`${tmpPath}-shm`);
    try {
      chmodSync(tmpPath, 0o600);
    } catch {
      /* best effort */
    }
    report.afterBytes = fileSize(tmpPath);

    if (apply) {
      if (existsSync(dbPath)) {
        renameSync(dbPath, backupPath);
      }
      safeUnlink(`${dbPath}-wal`);
      safeUnlink(`${dbPath}-shm`);
      renameSync(tmpPath, dbPath);
      report.swapped = true;
      if (keepBackup && existsSync(backupPath)) {
        report.backupPath = backupPath;
      } else {
        safeUnlink(backupPath);
      }
    } else {
      safeUnlink(tmpPath);
    }
    return report;
  } catch (error) {
    safeUnlink(tmpPath);
    safeUnlink(`${tmpPath}-wal`);
    safeUnlink(`${tmpPath}-shm`);
    throw error;
  }
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const args = process.argv.slice(2);
  let stateDir = process.env.LAA_BRIDGE_STATE_DIR || join(homedir(), '.local/state/laa-bridge');
  let apply = false;
  let keepBackup = false;
  for (let i = 0; i < args.length; i += 1) {
    const arg = args[i];
    if (arg === '--apply') apply = true;
    else if (arg === '--dry-run') apply = false;
    else if (arg === '--keep-backup') keepBackup = true;
    else if (arg === '--state-dir' && args[i + 1]) {
      stateDir = args[i + 1];
      i += 1;
    }
  }
  const result = compactBridgeDb({ stateDir, apply, keepBackup });
  process.stdout.write(`${JSON.stringify(result, null, 2)}\n`);
}
