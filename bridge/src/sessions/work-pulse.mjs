// Lightweight ~1 KB live summary of active Work Sessions (`work-pulse.json`),
// atomically updated by Bridge on session changes so Monet's interactive Chat
// hook (`hermes-laa-context`) can inject current Work awareness in <0.2 ms
// without parsing multi-MB `sessions.json` or spawning CLI subprocesses.

import { mkdirSync, renameSync, writeFileSync } from 'node:fs';
import { dirname } from 'node:path';

const ACTIVE_PHASES = new Set(['running', 'starting', 'created', 'awaiting_decision', 'awaiting_review', 'error', 'blocked']);
const RECENT_FINISH_MS = 30 * 60_000;
const MAX_ACTIVE_ITEMS = 8;
const MAX_NAME_CHARS = 80;

function phasePriority(phase) {
  if (phase === 'awaiting_decision') return 0;
  if (phase === 'error' || phase === 'blocked') return 1;
  if (phase === 'running' || phase === 'starting' || phase === 'created') return 2;
  if (phase === 'awaiting_review') return 3;
  return 4;
}

export function buildWorkPulse(sessions, { refs = null, now = () => Date.now() } = {}) {
  const nowMs = now();
  const rows = Array.isArray(sessions) ? sessions : [];
  let running = 0;
  let awaitingDecision = 0;
  let blocked = 0;
  let finishedRecent = 0;
  const candidates = [];

  for (const row of rows) {
    if (!row || typeof row !== 'object') continue;
    if (row.daemonDeletedAt || row.routine || row.archivedAt || row.daemonArchivedAt) continue;
    const phase = typeof row.phase === 'string' ? row.phase : 'unknown';
    const updatedRaw = row.sourceUpdatedAt ?? row.updatedAt ?? row.createdAt ?? null;
    const updatedMs = typeof updatedRaw === 'string' ? Date.parse(updatedRaw) : NaN;
    const isRunning = phase === 'running' || phase === 'starting' || phase === 'created';
    const isAwaiting = phase === 'awaiting_decision';
    const isBlocked = phase === 'error' || phase === 'blocked' || row.requiresAttention === true;
    const isRecent = Number.isFinite(updatedMs) && (nowMs - updatedMs) <= RECENT_FINISH_MS;

    if (isRunning) running += 1;
    if (isAwaiting) awaitingDecision += 1;
    if (isBlocked && !isAwaiting) blocked += 1;
    if (!isRunning && !isAwaiting && !isBlocked && isRecent) finishedRecent += 1;

    if (ACTIVE_PHASES.has(phase) || isRecent) {
      const cleanName = typeof row.name === 'string'
        ? row.name.replace(/[\u0000-\u001f\u007f]/g, ' ').trim().replace(/\s+/g, ' ').slice(0, MAX_NAME_CHARS)
        : '';
      candidates.push({
        prio: phasePriority(phase),
        updatedMs: Number.isFinite(updatedMs) ? updatedMs : 0,
        entry: {
          id: row.id,
          ref: typeof refs === 'function' ? (refs('session', row.id) ?? null) : null,
          name: cleanName || null,
          phase,
          projectId: row.projectId ?? null,
          updatedAt: updatedRaw,
        },
      });
    }
  }

  candidates.sort((a, b) => (a.prio - b.prio) || (b.updatedMs - a.updatedMs) || String(a.entry.id).localeCompare(String(b.entry.id)));
  const active = candidates.slice(0, MAX_ACTIVE_ITEMS).map((c) => c.entry);
  const counts = { running, awaitingDecision, blocked, finishedRecent };
  return {
    schema: 1,
    updatedAt: new Date(nowMs).toISOString(),
    counts,
    active,
  };
}

export function createWorkPulseWriter({
  file,
  readSessions,
  refs = null,
  now = () => Date.now(),
  debounceMs = 500,
  heartbeatMs = 60_000,
} = {}) {
  let timer = null;
  let lastDigest = null;
  let lastWriteMs = -Infinity;
  let closed = false;

  function writeNow({ force = false } = {}) {
    if (closed) return false;
    try {
      const payload = buildWorkPulse(readSessions(), { refs, now });
      const digest = JSON.stringify({ counts: payload.counts, active: payload.active });
      const currentMs = now();
      if (!force && digest === lastDigest && (currentMs - lastWriteMs) < heartbeatMs) {
        return false;
      }
      mkdirSync(dirname(file), { recursive: true, mode: 0o700 });
      const tmp = `${file}.${process.pid}.tmp`;
      writeFileSync(tmp, `${JSON.stringify(payload)}\n`, { encoding: 'utf8', mode: 0o600 });
      renameSync(tmp, file);
      lastDigest = digest;
      lastWriteMs = currentMs;
      return true;
    } catch {
      return false;
    }
  }

  function schedule() {
    if (closed || timer) return;
    if (!(debounceMs > 0)) {
      writeNow();
      return;
    }
    timer = setTimeout(() => {
      timer = null;
      writeNow();
    }, debounceMs);
    timer.unref?.();
  }

  function close() {
    closed = true;
    if (timer) {
      clearTimeout(timer);
      timer = null;
    }
  }

  return { writeNow, schedule, close };
}
