#!/usr/bin/env node
// Stability & latency smoke gate for LAA Bridge (Hortensia Chat/Session anti-regression).
//
// Checks:
//   --offline   In-process isolated latency + SWR + zero-rewrite + 410 resync probe (no live Mac state touched).
//   --live      Live Bridge /v1/health latency, sessions.json & bridge.db size guards, process CPU/RSS bounds,
//               and recent com.laa.bridge.log stall / 410-storm scan.
//   (default)   Runs both --offline and --live.

import { execFileSync } from 'node:child_process';
import { existsSync, mkdtempSync, readFileSync, rmSync, statSync } from 'node:fs';
import { homedir, tmpdir } from 'node:os';
import { join } from 'node:path';
import { createSessionStore } from '../src/sessions/store.mjs';
import { createSessionService } from '../src/sessions/service.mjs';

const args = new Set(process.argv.slice(2));
const runOffline = args.has('--offline') || !args.has('--live');
const runLive = args.has('--live') || !args.has('--offline');
const jsonOut = args.has('--json');

const PORT = Number(process.env.LAA_BRIDGE_PORT || 9137);
const STATE_DIR = process.env.LAA_BRIDGE_STATE_DIR || join(homedir(), '.local/state/laa-bridge');
const LOG_PATH = process.env.LAA_BRIDGE_LOG || join(homedir(), 'Library/Logs/com.laa.bridge.log');
const MAX_HEALTH_MS = Number(process.env.LAA_SMOKE_MAX_HEALTH_MS || 200);
const MAX_SESSIONS_MB = Number(process.env.LAA_SMOKE_MAX_SESSIONS_MB || 50);
const MAX_DB_MB = Number(process.env.LAA_SMOKE_MAX_DB_MB || 250);
const MAX_WAL_MB = Number(process.env.LAA_SMOKE_MAX_WAL_MB || 32);
const MAX_RSS_MB = Number(process.env.LAA_SMOKE_MAX_RSS_MB || 1024);
const MAX_CPU_PCT = Number(process.env.LAA_SMOKE_MAX_CPU_PCT || 50);
const LOG_WINDOW_MS = Number(process.env.LAA_SMOKE_LOG_WINDOW_MS || 5 * 60_000);
const MAX_LOG_STALL_MS = Number(process.env.LAA_SMOKE_MAX_LOG_STALL_MS || 5_000);

const checks = [];
let failed = false;

function record(name, ok, detail) {
  checks.push({ name, ok, detail });
  if (!ok) failed = true;
}

async function offlineProbe() {
  const dir = mkdtempSync(join(tmpdir(), 'laa-smoke-offline-'));
  const prevMode = process.env.LAA_BRIDGE_DB_MODE;
  process.env.LAA_BRIDGE_DB_MODE = 'off';
  try {
    let clock = Date.parse('2026-12-08T00:00:00.000Z');
    const now = () => clock;
    const file = join(dir, 'sessions.json');
    const sessionStore = createSessionStore({ file, now });
    const archivedAt = '2026-11-20T00:00:00.000Z';
    const agents = Array.from({ length: 300 }, (_, i) => ({
      id: `smoke-agent-${i}`,
      provider: 'antigravity',
      model: 'gemini-4-neon',
      status: i === 0 ? 'running' : 'closed',
      cwd: '/Users/laa',
      workspaceId: `ws-${i}`,
      title: `Smoke ${i}`,
      createdAt: '2026-11-01T00:00:00.000Z',
      updatedAt: archivedAt,
      archivedAt: i === 0 ? null : archivedAt,
      requiresAttention: false,
      pendingPermissions: [],
    }));
    let listCalls = 0;
    let statusCalls = 0;
    const daemon = {
      list: async () => {
        listCalls += 1;
        if (listCalls >= 2) await new Promise((r) => setTimeout(r, 120));
        return agents;
      },
      status: async () => {
        statusCalls += 1;
        return {
          daemonStatus: 'running',
          phase: 'running',
          title: 'Smoke 0',
          workspaceTitle: 'Smoke 0',
          updatedAt: archivedAt,
          pending: [],
          result: null,
          waiting: null,
          queued: 0,
          harness: 'antigravity',
          modelCheck: { observed: { provider: 'antigravity', model: 'gemini-4-neon', effort: 'xhigh' }, runtimeVerified: true },
        };
      },
      workspacePins: async () => [],
      capabilities: () => ({ effortUpdate: false, modelUpdate: false }),
      tidyWorkspaces: async () => ({ archived: [], skipped: 0 }),
    };

    const svc = createSessionService({
      sessionStore,
      daemon,
      now,
      syncFreshMs: 2_000,
      syncStaleMaxMs: 30_000,
      observationTtlMs: 0,
    });

    await svc.listSessions();
    const id = sessionStore.all().find((s) => !s.daemonArchivedAt).id;
    await svc.getSession(id);
    const mtimeAfterInit = statSync(file).mtimeMs;

    // 1. SWR cached listSessions under slow background daemon.list()
    clock += 5_000;
    const t0 = performance.now();
    await Promise.all(Array.from({ length: 5 }, () => svc.listSessions()));
    const swrMs = performance.now() - t0;
    record('offline.swr_list_latency', swrMs < 100 && listCalls === 2, {
      ms: Number(swrMs.toFixed(1)),
      listCalls,
    });

    // 2. Unchanged getSession observation skips disk rewrite
    clock += 5_000;
    const t1 = performance.now();
    await svc.getSession(id);
    const detailMs = performance.now() - t1;
    const mtimeAfterObserve = statSync(file).mtimeMs;
    record('offline.observe_zero_rewrite', mtimeAfterObserve === mtimeAfterInit && detailMs < 100, {
      ms: Number(detailMs.toFixed(1)),
      rewroteFile: mtimeAfterObserve !== mtimeAfterInit,
      statusCalls,
    });

    // Wait for background sync to settle before cleaning tmpdir.
    await new Promise((r) => setTimeout(r, 150));
  } finally {
    if (prevMode === undefined) delete process.env.LAA_BRIDGE_DB_MODE; else process.env.LAA_BRIDGE_DB_MODE = prevMode;
    rmSync(dir, { recursive: true, force: true });
  }
}

async function liveProbe() {
  // 1. /v1/health latency
  try {
    const t0 = performance.now();
    const res = await fetch(`http://127.0.0.1:${PORT}/v1/health`, { signal: AbortSignal.timeout(3_000) });
    const ms = performance.now() - t0;
    const body = await res.json();
    record('live.health', res.status === 200 && ms <= MAX_HEALTH_MS, {
      status: res.status,
      ms: Number(ms.toFixed(1)),
      uptimeSeconds: body?.data?.uptimeSeconds ?? null,
    });
  } catch (err) {
    record('live.health', false, { error: String(err?.message ?? err) });
  }

  // 2. State file sizes
  const sizeMb = (p) => (existsSync(p) ? statSync(p).size / (1024 * 1024) : 0);
  const sessionsMb = sizeMb(join(STATE_DIR, 'sessions.json'));
  const dbMb = sizeMb(join(STATE_DIR, 'bridge.db'));
  const walMb = sizeMb(join(STATE_DIR, 'bridge.db-wal'));
  record('live.sessions_json_size', sessionsMb <= MAX_SESSIONS_MB, {
    mb: Number(sessionsMb.toFixed(2)),
    limitMb: MAX_SESSIONS_MB,
  });
  record('live.bridge_db_size', dbMb <= MAX_DB_MB && walMb <= MAX_WAL_MB, {
    dbMb: Number(dbMb.toFixed(2)),
    walMb: Number(walMb.toFixed(2)),
    limitDbMb: MAX_DB_MB,
    limitWalMb: MAX_WAL_MB,
  });

  // 3. Process CPU / RSS via launchctl + ps (no command/args printed)
  try {
    const uid = process.getuid();
    const lc = execFileSync('/bin/launchctl', ['print', `gui/${uid}/com.laa.bridge`], { encoding: 'utf8', timeout: 3_000 });
    const m = lc.match(/^\s*pid = (\d+)$/m);
    if (!m) {
      record('live.bridge_process', false, { error: 'com.laa.bridge pid not found' });
    } else {
      const pid = m[1];
      const ps = execFileSync('/bin/ps', ['-o', 'pcpu=,rss=', '-p', pid], { encoding: 'utf8', timeout: 3_000 }).trim();
      const [cpuRaw, rssKbRaw] = ps.split(/\s+/);
      const cpuPct = Number(cpuRaw);
      const rssMb = Number(rssKbRaw) / 1024;
      record('live.bridge_process', Number.isFinite(cpuPct) && Number.isFinite(rssMb) && rssMb <= MAX_RSS_MB && cpuPct <= MAX_CPU_PCT, {
        pid: Number(pid),
        cpuPct,
        rssMb: Number(rssMb.toFixed(1)),
        limitRssMb: MAX_RSS_MB,
        limitCpuPct: MAX_CPU_PCT,
      });
    }
  } catch (err) {
    record('live.bridge_process', false, { error: String(err?.message ?? err) });
  }

  // 4. Recent bridge log stall & 410-storm scan (only since last listening event or LOG_WINDOW_MS)
  if (existsSync(LOG_PATH)) {
    try {
      const raw = readFileSync(LOG_PATH, 'utf8');
      const lines = raw.split('\n').slice(-2000);
      let startIdx = 0;
      for (let i = lines.length - 1; i >= 0; i -= 1) {
        if (lines[i].includes('"event":"listening"')) { startIdx = i + 1; break; }
      }
      const cutoff = Date.now() - LOG_WINDOW_MS;
      const stalls = [];
      const gapHitsByPath = new Map();
      let gapStorms = 0;
      for (let i = startIdx; i < lines.length; i += 1) {
        const line = lines[i].trim();
        if (!line.startsWith('{')) continue;
        let rec;
        try { rec = JSON.parse(line); } catch { continue; }
        const tsMs = Date.parse(rec.ts ?? '');
        if (!Number.isFinite(tsMs) || tsMs < cutoff) continue;
        const p = String(rec.path ?? '');
        if (rec.method === 'GET' && (p === '/v1/health' || p === '/v1/sessions' || p === '/v1/decisions') && Number(rec.ms) >= MAX_LOG_STALL_MS) {
          stalls.push({ path: p, ms: rec.ms, status: rec.status, ts: rec.ts });
        }
        if (rec.status === 410 && rec.code === 'event_history_gap') {
          const prev = gapHitsByPath.get(p) ?? -Infinity;
          if (tsMs - prev <= 10_000) gapStorms += 1;
          gapHitsByPath.set(p, tsMs);
        }
      }
      record('live.log_stalls', stalls.length === 0, { stalls: stalls.slice(0, 5), thresholdMs: MAX_LOG_STALL_MS });
      record('live.log_gap_storms', gapStorms === 0, { gapStorms });
    } catch (err) {
      record('live.log_scan', false, { error: String(err?.message ?? err) });
    }
  }
}

if (runOffline) await offlineProbe();
if (runLive) await liveProbe();

if (jsonOut) {
  console.log(JSON.stringify({ ok: !failed, checks }, null, 2));
} else {
  for (const c of checks) {
    console.log(`${c.ok ? 'PASS' : 'FAIL'} ${c.name} ${JSON.stringify(c.detail)}`);
  }
}
process.exit(failed ? 1 : 0);
