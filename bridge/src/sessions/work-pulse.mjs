// Lightweight live summary of ALL active Work Sessions (`work-pulse.json`),
// atomically updated by Bridge on session changes (+ 60s heartbeat) so Monet's
// interactive Chat hook (`hermes-laa-context`) can inject full Work awareness
// in <1 ms without parsing multi-MB `sessions.json` or spawning CLI subprocesses.

import { mkdirSync, renameSync, writeFileSync } from 'node:fs';
import { dirname } from 'node:path';
import { isSessionBusy } from './lifecycle.mjs';
import { dotsStatusOf, summarizeDotsStatuses } from '../dots-usage.mjs';

const LIVE_PHASES = new Set([
  'running', 'starting', 'working', 'created', 'queued', 'waiting_capacity',
  'pending', 'awaiting_decision', 'error', 'blocked',
]);
const RECENT_FINISH_MS = 30 * 60_000;
export const MAX_ACTIVE_ITEMS = 64;
const MAX_RECENT_ITEMS = 6;
const MAX_NAME_CHARS = 80;
const MAX_PROJECT_NAME_CHARS = 36;
const MAX_REPOS_PER_SESSION = 4;

const REPO_HINT_PATTERNS = [
  [/hermes-conduit|hortensia|bridge/iu, 'hermes-conduit'],
  [/\bhq\b|laa基盤|ハーネス|harness|orchestrat|supervisor|personal.?alert/iu, 'hq'],
  [/laa-work/iu, 'laa-work'],
  [/campanula|voice-input|キーボード/iu, 'voice-input'],
  [/triteleia|journal/iu, 'journal'],
  [/gazania|trading-bot/iu, 'trading-bot'],
  [/magnolia/iu, 'magnolia'],
  [/astrantia|studio/iu, 'studio'],
  [/alstroemeria|console/iu, 'console'],
  [/\bhp\b|laaquantumfund|vercel/iu, 'hp'],
  [/laa-jev|\bjev\b|\bd1\b/iu, 'laa-jev'],
  [/colab|haru|電話|通話/iu, 'colab'],
];

function cleanText(value, maxChars) {
  if (typeof value !== 'string') return '';
  return value.replace(/[\u0000-\u001f\u007f\u200e\u200f\u202a-\u202e\u2066-\u2069]/g, ' ')
    .trim()
    .replace(/\s+/g, ' ')
    .slice(0, maxChars);
}

function phasePriority(phase, busy) {
  if (phase === 'awaiting_decision') return 0;
  if (phase === 'error' || phase === 'blocked') return 1;
  if (busy || phase === 'running' || phase === 'starting' || phase === 'created' || phase === 'working') return 2;
  if (phase === 'queued' || phase === 'waiting_capacity' || phase === 'pending') return 3;
  if (phase === 'awaiting_review') return 4;
  return 5;
}

function extractSeat(row) {
  const actual = row.modelCheck?.actual && typeof row.modelCheck.actual === 'object' ? row.modelCheck.actual : null;
  const observed = row.observed && typeof row.observed === 'object' ? row.observed : null;
  const requested = row.requested && typeof row.requested === 'object' ? row.requested : null;
  const provider = cleanText(actual?.provider ?? observed?.provider ?? requested?.provider ?? row.provider ?? '', 40) || null;
  const model = cleanText(actual?.model ?? observed?.model ?? requested?.model ?? row.model ?? '', 80) || null;
  const effort = cleanText(
    actual?.effort ?? observed?.effort ?? observed?.thinkingOptionId
      ?? requested?.effort ?? row.effort ?? row.thinkingOptionId ?? '',
    32,
  ) || null;
  const verified = Boolean(row.runtimeVerified === true || actual?.model || observed?.model);
  return { provider, model, effort, verified };
}

function extractRepos(row, cleanName) {
  const out = [];
  const add = (val) => {
    const clean = cleanText(val, 40).toLowerCase();
    if (clean && !out.includes(clean) && out.length < MAX_REPOS_PER_SESSION) out.push(clean);
  };
  if (Array.isArray(row.repos)) {
    for (const r of row.repos) add(r);
  }
  if (Array.isArray(row.owns)) {
    for (const o of row.owns) {
      if (typeof o !== 'string') continue;
      const m = o.match(/\/Users\/laa\/(?:dev\/([^/\s]+)|(hq)(?:\/|$))/);
      if (m) add(m[1] || m[2]);
    }
  }
  const labelRepos = row.labels?.['laa.repos'];
  if (typeof labelRepos === 'string' && labelRepos.trim()) {
    for (const part of labelRepos.split(',')) add(part);
  }
  // Never infer a repo from home cwd `/Users/laa`; only check explicit dev/<repo> or hq cwds.
  if (typeof row.cwd === 'string' && row.cwd !== '/Users/laa') {
    const m = row.cwd.match(/^\/Users\/laa\/(?:dev\/([^/\s]+)|(hq))(?:\/|$)/);
    if (m) add(m[1] || m[2]);
  }
  if (!out.length && cleanName) {
    const head = cleanName.split('｜').slice(0, 2).join('｜');
    for (const [re, repo] of REPO_HINT_PATTERNS) {
      if (re.test(head)) add(repo);
    }
  }
  return out;
}

export function buildWorkPulse(sessions, {
  refs = null,
  projects = null,
  sourceAt = null,
  now = () => Date.now(),
} = {}) {
  const nowMs = now();
  const rows = Array.isArray(sessions) ? sessions : [];
  const projectLookup = new Map();
  const rawProjects = typeof projects === 'function' ? projects() : projects;
  if (Array.isArray(rawProjects)) {
    for (const p of rawProjects) {
      if (p && typeof p === 'object' && typeof p.id === 'string' && p.id) {
        projectLookup.set(p.id, {
          id: p.id,
          ref: typeof refs === 'function' ? (refs('project', p.id) ?? null) : null,
          name: cleanText(p.name ?? '', MAX_PROJECT_NAME_CHARS) || p.id,
        });
      }
    }
  } else if (rawProjects && typeof rawProjects === 'object') {
    for (const [pid, p] of Object.entries(rawProjects)) {
      if (p && typeof p === 'object') {
        projectLookup.set(pid, {
          id: pid,
          ref: typeof refs === 'function' ? (refs('project', pid) ?? null) : null,
          name: cleanText(p.name ?? '', MAX_PROJECT_NAME_CHARS) || pid,
        });
      }
    }
  }

  let running = 0;
  let queued = 0;
  let awaitingDecision = 0;
  let blocked = 0;
  let review = 0;
  let finishedRecent = 0;
  const liveCandidates = [];
  const recentCandidates = [];
  const referencedProjects = {};

  for (const row of rows) {
    if (!row || typeof row !== 'object') continue;
    if (row.daemonDeletedAt || row.routine || row.archivedAt || row.daemonArchivedAt) continue;
    const phase = typeof row.phase === 'string' ? row.phase : 'unknown';
    const busy = isSessionBusy(row);
    const updatedRaw = row.sourceUpdatedAt ?? row.updatedAt ?? row.createdAt ?? null;
    const updatedMs = typeof updatedRaw === 'string' ? Date.parse(updatedRaw) : NaN;
    const isQueued = phase === 'queued' || phase === 'waiting_capacity' || Boolean(row.waiting) || Number(row.queued) > 0;
    const isRunning = (busy && !isQueued) || phase === 'running' || phase === 'starting' || phase === 'created' || phase === 'working';
    const isAwaiting = phase === 'awaiting_decision' || Number(row.pending?.count) > 0;
    const isReview = phase === 'awaiting_review';
    const isBlocked = (phase === 'error' || phase === 'blocked' || (row.requiresAttention === true && !isReview && !isRunning && !isAwaiting));
    const isRecent = Number.isFinite(updatedMs) && (nowMs - updatedMs) <= RECENT_FINISH_MS;

    if (isRunning) running += 1;
    if (isQueued) queued += 1;
    if (isAwaiting) awaitingDecision += 1;
    if (isReview) review += 1;
    if (isBlocked && !isAwaiting) blocked += 1;
    if (!isRunning && !isQueued && !isAwaiting && !isBlocked && !isReview && isRecent) finishedRecent += 1;

    const isLive = busy || LIVE_PHASES.has(phase) || isAwaiting || isBlocked;
    if (isLive || isRecent) {
      const cleanName = cleanText(row.name ?? '', MAX_NAME_CHARS);
      const seat = extractSeat(row);
      const pid = typeof row.projectId === 'string' && row.projectId ? row.projectId : null;
      const proj = pid ? projectLookup.get(pid) : null;
      if (pid && proj) {
        referencedProjects[pid] = { ref: proj.ref, name: proj.name };
      }
      const parentId = typeof row.parentId === 'string' && row.parentId ? row.parentId : null;
      const candidate = {
        prio: phasePriority(phase, busy),
        updatedMs: Number.isFinite(updatedMs) ? updatedMs : 0,
        entry: {
          id: row.id,
          ref: typeof refs === 'function' ? (refs('session', row.id) ?? null) : null,
          parentId,
          parentRef: parentId && typeof refs === 'function' ? (refs('session', parentId) ?? null) : null,
          name: cleanName || null,
          phase,
          busy,
          projectId: pid,
          projectRef: proj?.ref ?? null,
          projectName: proj?.name ?? null,
          provider: seat.provider,
          model: seat.model,
          effort: seat.effort,
          verified: seat.verified,
          repos: extractRepos(row, cleanName),
          requirementId: typeof row.requirementId === 'string' ? row.requirementId : null,
          requirementIds: Array.isArray(row.requirementIds) ? row.requirementIds.filter((r) => typeof r === 'string' && r) : [],
          delegateSessionId: typeof row.delegate?.sessionId === 'string' ? row.delegate.sessionId : null,
          requestId: typeof row.requestId === 'string' ? row.requestId : null,
          dotsStatus: dotsStatusOf(row),
          dotsWaveId: typeof row.dotsUsage?.waveId === 'string' ? row.dotsUsage.waveId : null,
          updatedAt: updatedRaw,
        },
      };
      if (isLive) {
        liveCandidates.push(candidate);
      } else {
        recentCandidates.push(candidate);
      }
    }
  }

  const byPriority = (a, b) => (a.prio - b.prio) || (b.updatedMs - a.updatedMs) || String(a.entry.id).localeCompare(String(b.entry.id));
  liveCandidates.sort(byPriority);
  recentCandidates.sort(byPriority);

  const liveSlice = liveCandidates.slice(0, MAX_ACTIVE_ITEMS);
  const remainingSlots = Math.max(0, Math.min(MAX_RECENT_ITEMS, MAX_ACTIVE_ITEMS - liveSlice.length));
  const recentSlice = recentCandidates.slice(0, remainingSlots);
  const active = [...liveSlice, ...recentSlice].map((c) => c.entry);
  const complete = liveCandidates.length <= MAX_ACTIVE_ITEMS;
  const counts = { running, queued, awaitingDecision, blocked, review, finishedRecent };
  const dots = summarizeDotsStatuses(liveCandidates.map((c) => c.entry.dotsStatus));

  return {
    schema: 2,
    updatedAt: new Date(nowMs).toISOString(),
    sourceAt: typeof sourceAt === 'string' ? sourceAt : new Date(nowMs).toISOString(),
    complete,
    totalLive: liveCandidates.length,
    counts,
    dots,
    projects: referencedProjects,
    active,
  };
}

export function createWorkPulseWriter({
  file,
  readSessions,
  readProjects = null,
  readSourceAt = null,
  refs = null,
  now = () => Date.now(),
  debounceMs = 500,
  heartbeatMs = 60_000,
  heartbeatTimer = null,
} = {}) {
  let timer = null;
  let pulseInterval = null;
  let lastDigest = null;
  let lastWriteMs = -Infinity;
  let closed = false;

  function writeNow({ force = false } = {}) {
    if (closed) return false;
    try {
      const sourceAt = typeof readSourceAt === 'function' ? readSourceAt() : null;
      const payload = buildWorkPulse(readSessions(), { refs, projects: readProjects, sourceAt, now });
      const digest = JSON.stringify({ counts: payload.counts, active: payload.active, projects: payload.projects });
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

  const enableHeartbeat = heartbeatTimer === null ? (debounceMs > 0 && heartbeatMs > 0) : Boolean(heartbeatTimer);
  if (enableHeartbeat && heartbeatMs > 0) {
    pulseInterval = setInterval(() => {
      writeNow();
    }, heartbeatMs);
    pulseInterval.unref?.();
  }

  function close() {
    closed = true;
    if (timer) {
      clearTimeout(timer);
      timer = null;
    }
    if (pulseInterval) {
      clearInterval(pulseInterval);
      pulseInterval = null;
    }
  }

  return { writeNow, schedule, close };
}
