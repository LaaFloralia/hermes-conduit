// Authenticated control and short-lived WebSocket connect-grant routes for the
// disposable Haru full-duplex voice runtime (`laa-colab-haru`).
//
// Security invariants:
// - Fails closed unless `haru_live.enabled === true` in staff-call-engine.json
//   AND the runtime reports an active, non-expired session with origin connected.
// - Never hardcodes private relay hosts, D1 IDs, or credentials in this public
//   repository; runtime metadata comes from the local CLI at call time.
// - Short-lived per-session tokens are returned ONLY in `POST /v1/calls/haru/connect`
//   with `Cache-Control: no-store` and are never written to logs or error strings.
// - Non-confidential test lane only; recording/log persistence stays disabled.

import { execFile } from 'node:child_process';
import { createHash } from 'node:crypto';
import { readFile, stat } from 'node:fs/promises';
import { homedir, userInfo } from 'node:os';
import { join } from 'node:path';
import { promisify } from 'node:util';
import { BridgeError, badRequest } from '../errors.mjs';

const execFileAsync = promisify(execFile);

const MAX_CONFIG_BYTES = 16 * 1024;
const DEFAULT_REALTIME_PORT = 18767;
const CLI_TIMEOUT_MS = 30_000;
const STATUS_CLI_TIMEOUT_MS = 6_000;
const STATUS_CACHE_TTL_MS = 10_000;
const TRANSIENT_UNAVAILABLE_CACHE_TTL_MS = 2_000;
const POSITIVE_STATUS_CACHE_TTL_MS = 10_000;
const FAST_STATUS_TIMEOUT_MS = 1_750; // allow cross-region Modal / Cloudflare relay /v1/status RTT within Conduit's 2s engine refresh window
const STOP_TIMEOUT_MS = 120_000;
const REALTIME_PROBE_TIMEOUT_MS = 300;
const CONNECT_FIELDS = new Set(['rotate', 'takeover', 'ttlMinutes', 'voiceSlot', 'strict']);
const DISCONNECT_FIELDS = new Set(['expectedToken']);
const HARU_TOKEN_RE = /^[a-f0-9]{32}\.[A-Za-z0-9_-]{43}$/;
const SAFE_MODEL_RE = /^[a-z0-9._-]{1,64}$/i;
const SAFE_REGION_RE = /^[a-z0-9_-]{1,16}$/i;
const SAFE_HOST_RE = /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+$/i;
const SAFE_VOICE_SLOT_RE = /^[a-z][a-z0-9_-]{0,23}$/;
const CU_CAP_REASONS = new Set(['cu_floor', 'daily_cap', 'monthly_cap']);
const MAX_EXCLUDED_STAFF = 32;
export const ALWAYS_HARU_EXCLUDED_STAFF = Object.freeze(['monet-uncensored']);
export const HARU_BACKENDS = Object.freeze(['colab', 'modal']);

export function normalizeHaruBackend(raw) {
  return raw === 'modal' ? 'modal' : 'colab';
}

const defaultConfigFile = () => join(homedir(), '.config/laa/staff-call-engine.json');
const defaultCliPath = () => process.env.LAA_HARU_CLI || join(homedir(), '.local/bin/laa-colab-haru');
const defaultModalCliPath = () => process.env.LAA_HARU_MODAL_CLI || join(homedir(), '.local/bin/laa-modal-haru');

export function normalizeRelayHosts(raw) {
  if (!Array.isArray(raw)) return [];
  const hosts = [];
  for (const item of raw) {
    if (typeof item !== 'string') continue;
    const host = item.trim().toLowerCase();
    if (SAFE_HOST_RE.test(host) && !hosts.includes(host)) hosts.push(host);
  }
  return hosts;
}

export function normalizeStaffSlot(raw) {
  if (typeof raw !== 'string') return null;
  const trimmed = raw.trim().toLowerCase();
  if (!SAFE_VOICE_SLOT_RE.test(trimmed)) return null;
  const stripped = trimmed.startsWith('laa-') ? trimmed.slice(4) : trimmed;
  if (!SAFE_VOICE_SLOT_RE.test(stripped)) return null;
  return stripped;
}

export function normalizeExcludedStaff(raw) {
  if (!Array.isArray(raw)) return [];
  const staff = [];
  for (const item of raw) {
    if (staff.length >= MAX_EXCLUDED_STAFF) break;
    const normalized = normalizeStaffSlot(item);
    if (!normalized || normalized === 'default') continue;
    if (!staff.includes(normalized)) staff.push(normalized);
  }
  return staff;
}

export function enforceHaruExcludedStaff(raw) {
  const out = [];
  for (const item of ALWAYS_HARU_EXCLUDED_STAFF) {
    const normalized = normalizeStaffSlot(item);
    if (!normalized || normalized === 'default') continue;
    if (!out.includes(normalized)) out.push(normalized);
  }
  for (const item of normalizeExcludedStaff(raw)) {
    if (out.length >= MAX_EXCLUDED_STAFF) break;
    if (!out.includes(item)) out.push(item);
  }
  return out;
}

function sanitizeCuCapDetails(raw) {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return undefined;
  const out = {};
  if (typeof raw.reason === 'string' && CU_CAP_REASONS.has(raw.reason)) out.reason = raw.reason;
  for (const key of ['todayCu', 'dailyCap', 'monthCu', 'monthlyCap', 'floor', 'remainingAfter']) {
    if (typeof raw[key] === 'number' && Number.isFinite(raw[key])) out[key] = raw[key];
  }
  return Object.keys(out).length > 0 ? out : undefined;
}

function sanitizeStartPayload(raw, state) {
  const model = typeof raw?.model === 'string' && SAFE_MODEL_RE.test(raw.model) ? raw.model : null;
  const gpu = typeof raw?.gpu === 'string' && SAFE_MODEL_RE.test(raw.gpu) ? raw.gpu : null;
  const voiceLang = raw?.voiceLang === 'ja' || raw?.voiceLang === 'en' ? raw.voiceLang : null;
  const relayRegion = typeof raw?.relayRegion === 'string' && SAFE_REGION_RE.test(raw.relayRegion) ? raw.relayRegion : null;
  const startedAtUtc = typeof raw?.startedAtUtc === 'string' && Number.isFinite(Date.parse(raw.startedAtUtc))
    ? raw.startedAtUtc
    : null;
  return {
    ok: true,
    state,
    model,
    gpu,
    voiceLang,
    relayRegion,
    startedAtUtc,
  };
}

function sanitizeVoiceSlots(raw, { live = false, syntheticOnly = false } = {}) {
  if (!Array.isArray(raw)) return [];
  const out = [];
  for (const item of raw) {
    if (!item || typeof item !== 'object') continue;
    const staff = typeof item.staff === 'string' ? item.staff.trim().toLowerCase() : '';
    if (!SAFE_VOICE_SLOT_RE.test(staff)) continue;
    out.push({
      staff,
      mode: item.mode === 'custom_slot' ? 'custom_slot' : 'synthetic',
      // The local voice catalogue can be ready even on a synthetic-only VM.
      // Never treat a missing/false staging proof as a callable staff voice.
      ready: live && staff !== 'default'
        ? !syntheticOnly && item.ready === true && item.stagedOnVm === true
        : item.ready !== false,
      durationSec: typeof item.durationSec === 'number' && Number.isFinite(item.durationSec) ? item.durationSec : null,
      nonConfidentialAck: item.nonConfidentialAck !== false,
      updatedAtUtc: typeof item.updatedAtUtc === 'string' ? item.updatedAtUtc : null,
    });
  }
  return out;
}

export function buildCliPath(existingPath = process.env.PATH, homeDir = homedir()) {
  const preferred = [
    ...(homeDir ? [join(homeDir, '.local', 'bin')] : []),
    '/opt/homebrew/bin',
  ];
  const existing = typeof existingPath === 'string' && existingPath.length > 0
    ? existingPath.split(':').filter(Boolean)
    : ['/usr/bin', '/bin'];
  const merged = [];
  for (const entry of [...preferred, ...existing]) {
    if (!merged.includes(entry)) merged.push(entry);
  }
  return merged.join(':');
}

function currentUsername() {
  try {
    return userInfo().username || '';
  } catch {
    return '';
  }
}

function isFailedAllocationAttempt(attempt) {
  if (!attempt || typeof attempt !== 'object') return false;
  if (attempt.ok === false || attempt.success === false || attempt.allocated === false) return true;
  if (attempt.ok === true || attempt.success === true || attempt.allocated === true) return false;
  if (typeof attempt.status === 'string' && ['failed', 'error', 'unavailable', 'rejected'].includes(attempt.status.toLowerCase())) {
    return true;
  }
  if (typeof attempt.outcome === 'string' && ['failed', 'error', 'unavailable', 'rejected'].includes(attempt.outcome.toLowerCase())) {
    return true;
  }
  if (attempt.error !== undefined && attempt.error !== null && attempt.error !== false && attempt.error !== '') {
    return true;
  }
  return false;
}

export function sanitizeStagedVoiceSlotList(raw) {
  if (!Array.isArray(raw)) return [];
  const out = [];
  for (const item of raw) {
    const normalized = normalizeStaffSlot(item);
    if (normalized && !out.includes(normalized)) out.push(normalized);
  }
  return out;
}

function extractStagedVoiceSlots(cli) {
  const rawStaged = cli?.staged_voice_slots ?? cli?.stagedVoiceSlots;
  if (Array.isArray(rawStaged)) {
    return sanitizeStagedVoiceSlotList(rawStaged);
  }
  const out = [];
  const addSlot = (raw) => {
    const normalized = normalizeStaffSlot(raw);
    if (normalized && !out.includes(normalized)) out.push(normalized);
  };
  const rawSlots = cli?.voice_slots ?? cli?.voiceSlots;
  if (Array.isArray(rawSlots)) {
    for (const item of rawSlots) {
      if (item && typeof item === 'object' && (item.stagedOnVm === true || item.staged_on_vm === true)) {
        addSlot(item.staff ?? item.slot ?? item.name);
      }
    }
    return out;
  }
  if (rawSlots && typeof rawSlots === 'object') {
    for (const [key, val] of Object.entries(rawSlots)) {
      if (val && typeof val === 'object' && (val.stagedOnVm === true || val.staged_on_vm === true)) {
        addSlot(key);
      }
    }
  }
  return out;
}

function extractHaruTelemetry(cli) {
  const lastStart = cli?.last_start && typeof cli.last_start === 'object' && !Array.isArray(cli.last_start)
    ? cli.last_start
    : null;
  const rawColdStart = lastStart?.cold_start_s ?? cli?.cold_start_s ?? lastStart?.coldStartS ?? cli?.coldStartS;
  const coldStartS = typeof rawColdStart === 'number' && Number.isFinite(rawColdStart) && rawColdStart >= 0
    ? rawColdStart
    : null;
  const rawFallback = lastStart?.fallback_used ?? cli?.fallback_used ?? lastStart?.fallbackUsed ?? cli?.fallbackUsed;
  const fallbackUsed = rawFallback === true;
  let allocationErrorCount = 0;
  const attempts = Array.isArray(lastStart?.allocation_attempts)
    ? lastStart.allocation_attempts
    : (Array.isArray(cli?.allocation_attempts) ? cli.allocation_attempts : null);
  const rawErrCount = lastStart?.allocation_error_count ?? cli?.allocation_error_count;
  if (attempts) {
    allocationErrorCount = attempts.filter(isFailedAllocationAttempt).length;
  } else if (typeof rawErrCount === 'number' && Number.isFinite(rawErrCount) && rawErrCount >= 0) {
    allocationErrorCount = Math.floor(rawErrCount);
  }
  return {
    coldStartS,
    fallbackUsed,
    allocationErrorCount,
    stagedVoiceSlots: extractStagedVoiceSlots(cli),
  };
}

function parseOptionalObject(rawBody, allowed) {
  if (!rawBody || rawBody.length === 0) return {};
  let parsed;
  try {
    parsed = JSON.parse(rawBody.toString('utf8'));
  } catch {
    throw badRequest('payload_invalid', 'request body is not valid JSON');
  }
  if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
    throw badRequest('payload_invalid', 'request body must be a JSON object');
  }
  for (const key of Object.keys(parsed)) {
    if (!allowed.has(key)) throw badRequest('payload_invalid', 'request body contains unsupported fields');
  }
  return parsed;
}

async function readHaruConfig(configFile) {
  const defaults = {
    enabled: false,
    backend: 'colab',
    promoted: false,
    autoStart: false,
    excludedStaff: enforceHaruExcludedStaff([]),
    requireStaffVoice: true,
    relayHosts: [],
  };
  try {
    const info = await stat(configFile);
    if (!info.isFile() || info.size > MAX_CONFIG_BYTES) return defaults;
    const parsed = JSON.parse(await readFile(configFile, 'utf8'));
    if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
      return defaults;
    }
    const haru = parsed.haru_live !== null && typeof parsed.haru_live === 'object' && !Array.isArray(parsed.haru_live)
      ? parsed.haru_live
      : null;
    return {
      enabled: haru?.enabled === true,
      backend: normalizeHaruBackend(haru?.backend),
      promoted: haru?.promoted === true,
      autoStart: haru?.autoStart === true,
      excludedStaff: enforceHaruExcludedStaff(haru?.excludedStaff),
      requireStaffVoice: haru?.requireStaffVoice === false ? false : true,
      relayHosts: normalizeRelayHosts(haru?.relayHosts),
    };
  } catch {
    return defaults;
  }
}

async function runCliJson(cliPath, args, timeoutMs) {
  let stdout = '';
  try {
    const user = process.env.USER || currentUsername();
    const res = await execFileAsync(cliPath, args, {
      timeout: timeoutMs,
      maxBuffer: 2 * 1024 * 1024,
      env: {
        PATH: buildCliPath(),
        HOME: process.env.HOME || homedir(),
        ...(user ? { USER: user } : {}),
      },
    });
    stdout = res.stdout || '';
  } catch (err) {
    // Non-zero exit from laa-colab-haru still emits structured JSON on stdout; never propagate raw text.
    if (typeof err?.stdout === 'string' && err.stdout.trim().startsWith('{')) {
      stdout = err.stdout;
    } else {
      throw new BridgeError(503, 'haru_unavailable', 'Haru voice runtime is not available', { retryable: true });
    }
  }
  try {
    const parsed = JSON.parse(stdout);
    if (parsed && typeof parsed === 'object') return parsed;
  } catch {
    // Fall through to sanitized unavailable error.
  }
  throw new BridgeError(503, 'haru_unavailable', 'Haru voice runtime returned an invalid response', { retryable: true });
}

async function probeRealtimeBridge(port = DEFAULT_REALTIME_PORT) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), REALTIME_PROBE_TIMEOUT_MS);
  timer.unref();
  try {
    const res = await fetch(`http://127.0.0.1:${port}/health`, { signal: controller.signal });
    if (!res.ok) return { ready: false, port };
    const body = await res.json();
    return { ready: body?.ok === true && body?.available === true, port };
  } catch {
    return { ready: false, port };
  } finally {
    clearTimeout(timer);
  }
}

export function createHaruCliAdapter({
  cliPath = null,
  modalCliPath = null,
  file = process.env.LAA_STAFF_CALL_ENGINE_FILE,
  realtimePort = DEFAULT_REALTIME_PORT,
  statusCacheTtlMs = STATUS_CACHE_TTL_MS,
  transientUnavailableCacheTtlMs = TRANSIENT_UNAVAILABLE_CACHE_TTL_MS,
  fastStatusTimeoutMs = FAST_STATUS_TIMEOUT_MS,
  monotonicNow = () => performance.now(),
} = {}) {
  const configFile = file || defaultConfigFile();
  let cachedStatus = null;
  let cachedAt = -Infinity;
  let inFlightStatus = null;
  let cachedBackend = null;

  async function resolveCliPath() {
    if (typeof cliPath === 'string' && cliPath.length > 0) return { path: cliPath, backend: 'explicit' };
    const cfg = await readHaruConfig(configFile);
    const backend = cfg.backend;
    if (cachedBackend !== null && cachedBackend !== backend) {
      cachedStatus = null;
      inFlightStatus = null;
    }
    cachedBackend = backend;
    if (backend === 'modal') {
      return {
        path: (typeof modalCliPath === 'string' && modalCliPath.length > 0) ? modalCliPath : defaultModalCliPath(),
        backend: 'modal',
      };
    }
    return { path: defaultCliPath(), backend: 'colab' };
  }

  function recentStatus() {
    const age = Math.ceil(monotonicNow() - cachedAt);
    const negativeTtl = cachedStatus?.reason === 'status_timeout'
      ? Math.min(statusCacheTtlMs, transientUnavailableCacheTtlMs)
      : statusCacheTtlMs;
    if (!cachedStatus || age >= negativeTtl) return null;
    if (!cachedStatus.available) return cachedStatus;
    const remaining = Math.min(cachedStatus.expiresInMs - age,
      cachedStatus.expiresAt ? Date.parse(cachedStatus.expiresAt) - Date.now() : Infinity);
    if (!(remaining > 0)) return { ...cachedStatus, available: false, state: 'expired', expiresInMs: 0, reason: 'session_expired' };
    // Keep a shorter positive lease than the negative cache. Grants still check busy fresh.
    return age < POSITIVE_STATUS_CACHE_TTL_MS ? { ...cachedStatus, expiresInMs: remaining } : null;
  }

  async function fetchStatusFresh() {
    const { path: activeCliPath } = await resolveCliPath();
    const [cli, realtimeBridge] = await Promise.all([
      runCliJson(activeCliPath, ['status', '--relay-only', '--json'], STATUS_CLI_TIMEOUT_MS).catch(() => null),
      probeRealtimeBridge(realtimePort),
    ]);
    if (!cli || cli.ok !== true) {
      return {
        available: false,
        state: 'unavailable',
        model: null,
        gpu: null,
        voiceLang: null,
        originConnected: false,
        clientConnected: null,
        relayOccupancyKnown: false,
        relayRegion: null,
        expiresAt: null,
        expiresInMs: 0,
        realtimeBridge,
        voiceSlots: [],
        coldStartS: null,
        fallbackUsed: false,
        allocationErrorCount: 0,
        stagedVoiceSlots: [],
        reason: 'runtime_unreachable',
      };
    }
    const st = cli.state && typeof cli.state === 'object' ? cli.state : {};
    const callUp = cli.callUp && typeof cli.callUp === 'object' ? cli.callUp : null;
    const callUpStarting = callUp?.state === 'starting';
    const relay = cli.relay && typeof cli.relay === 'object' ? cli.relay : null;
    const stopped = !st.session || st.stopped === true;
    const relayOk = cli.relay_http === 200 && relay?.ok === true;
    const hasClientConnected = typeof relay?.client_connected === 'boolean';
    const relayOccupancyKnown = relayOk && hasClientConnected;
    const originConnected = !stopped && relayOk && relay?.origin_connected === true;
    const expiresAtMs = Number(st.expires_at_ms || 0);
    const expiresAt = expiresAtMs > 0 ? new Date(expiresAtMs).toISOString() : null;
    const expiresInMs = typeof relay?.expires_in_ms === 'number'
      ? Math.max(0, Math.floor(relay.expires_in_ms))
      : (expiresAtMs > 0 ? Math.max(0, expiresAtMs - Date.now()) : 0);
    const rawModel = (stopped && callUpStarting ? callUp?.model : null) ?? st.model;
    const rawGpu = (stopped && callUpStarting ? callUp?.gpu : null) ?? st.gpu;
    const rawVoiceLang = (stopped && callUpStarting ? callUp?.voice_lang : null) ?? st.voice_lang;
    const model = typeof rawModel === 'string' && SAFE_MODEL_RE.test(rawModel) ? rawModel : null;
    const gpu = typeof rawGpu === 'string' && SAFE_MODEL_RE.test(rawGpu) ? rawGpu : null;
    const voiceLang = rawVoiceLang === 'ja' || rawVoiceLang === 'en' ? rawVoiceLang : null;
    const rawRegion = (stopped && callUpStarting ? callUp?.relay_region : null) ?? relay?.location_hint ?? st.relay_region ?? null;
    const relayRegion = typeof rawRegion === 'string' && SAFE_REGION_RE.test(rawRegion) ? rawRegion : null;
    let state = 'stopped';
    let reason = 'no_active_session';
    if (!stopped) {
      if (!relayOk) {
        state = 'unavailable';
        reason = 'relay_unreachable';
      } else if (originConnected && expiresInMs > 0) {
        state = 'ready';
        reason = null;
      } else if (expiresInMs <= 0) {
        state = 'expired';
        reason = 'session_expired';
      } else {
        state = 'starting';
        reason = 'origin_not_connected';
      }
    } else if (callUpStarting) {
      state = 'starting';
      reason = 'starting';
    }
    const telemetry = extractHaruTelemetry(cli);
    return {
      available: state === 'ready',
      state,
      account: stopped ? null : st.account,
      monthCU: cli.usage?.monthCU,
      monthlyCapCU: cli.usage?.monthlyCapCU,
      usageState: stopped && !callUpStarting ? cli.usage?.lastFailure : null,
      model,
      gpu,
      voiceLang,
      originConnected,
      clientConnected: relayOccupancyKnown ? relay.client_connected : null,
      relayOccupancyKnown,
      relayRegion,
      expiresAt,
      expiresInMs,
      realtimeBridge,
      syntheticOnly: st.synthetic_only === true,
      voiceSlots: sanitizeVoiceSlots(cli.voice_slots ?? cli.voiceSlots, { live: true, syntheticOnly: st.synthetic_only === true }),
      ...telemetry,
      reason,
    };
  }

  function invalidateStatus() {
    cachedStatus = null;
    inFlightStatus = null;
  }

  async function mutate(args, timeout) {
    // A read spanning stop/revoke must not repopulate a post-mutation lease.
    invalidateStatus();
    const { path: activeCliPath } = await resolveCliPath();
    return runCliJson(activeCliPath, args, timeout).finally(invalidateStatus);
  }

  function refreshStatus() {
    if (!inFlightStatus) {
      const started = monotonicNow();
      const probe = fetchStatusFresh()
        .then((res) => {
          if (res.available) {
            const left = Math.min(res.expiresInMs - Math.ceil(monotonicNow() - started),
              res.expiresAt ? Date.parse(res.expiresAt) - Date.now() : Infinity);
            res = left > 0 ? { ...res, expiresInMs: left }
              : { ...res, available: false, state: 'expired', expiresInMs: 0, reason: 'session_expired' };
          }
          if (probe !== inFlightStatus) return { ...res, available: false, state: 'unavailable', expiresInMs: 0, reason: 'superseded' };
          if (!res.available && res.reason === 'runtime_unreachable' && cachedStatus?.reason === 'status_timeout') {
            res = { ...res, reason: 'status_timeout' };
          }
          cachedStatus = res;
          cachedAt = monotonicNow();
          return res;
        })
        .finally(() => {
          if (probe === inFlightStatus) inFlightStatus = null;
        });
      inFlightStatus = probe;
    }
    return inFlightStatus;
  }

  return {
    async status({ fresh = false } = {}) {
      // An older fast read might predate another client's connection. Never
      // reuse it for a mutation's authoritative busy/slot checks.
      if (fresh) invalidateStatus();
      else await resolveCliPath();
      return recentStatus() || refreshStatus();
    },

    async fastStatus() {
      await resolveCliPath();
      const recent = recentStatus();
      if (recent) return recent;
      const pending = refreshStatus();
      let timer;
      try {
        return await Promise.race([
          pending,
          new Promise((resolve) => {
            timer = setTimeout(() => {
              // Never resurrect a stale ready snapshot. The single flight can
              // still replace this negative result when the probe finishes.
              const unavailable = {
                available: false,
                state: 'unavailable',
                model: null,
                gpu: null,
                voiceLang: null,
                originConnected: false,
                clientConnected: false,
                relayRegion: null,
                expiresAt: null,
                expiresInMs: 0,
                realtimeBridge: { ready: false, port: realtimePort },
                voiceSlots: [],
                coldStartS: null,
                fallbackUsed: false,
                allocationErrorCount: 0,
                stagedVoiceSlots: [],
                reason: 'status_timeout',
              };
              if (pending === inFlightStatus) {
                cachedStatus = unavailable;
                cachedAt = monotonicNow();
              }
              resolve(unavailable);
            }, fastStatusTimeoutMs);
            timer.unref?.();
          }),
        ]);
      } finally {
        clearTimeout(timer);
      }
    },

    async connectGrant({ rotate = true, kick = false, ttlMinutes = 5 } = {}) {
      const args = ['client-grant', '--ttl-minutes', String(ttlMinutes), '--json'];
      if (kick) args.splice(1, 0, '--kick');
      if (rotate) args.splice(1, 0, '--rotate');
      return mutate(args, CLI_TIMEOUT_MS);
    },

    async disconnect() {
      return mutate(['client-revoke', '--json'], CLI_TIMEOUT_MS);
    },

    async voiceSlots() {
      const { path: activeCliPath } = await resolveCliPath();
      return runCliJson(activeCliPath, ['voice-slot', 'list', '--json'], STATUS_CLI_TIMEOUT_MS);
    },

    async start() {
      return mutate(['call-up', '--detach', '--json'], CLI_TIMEOUT_MS);
    },

    async stop() {
      return mutate(['stop', '--json'], STOP_TIMEOUT_MS);
    },
  };
}

function validateConnectGrant(raw, { relayHosts = [], selectedVoiceSlot = null, strict = true } = {}) {
  if (!raw || typeof raw !== 'object' || raw.ok !== true || raw.originConnected !== true) {
    throw new BridgeError(503, 'haru_unavailable', 'Haru voice runtime is not serving', { retryable: true });
  }
  let parsedUrl;
  try {
    parsedUrl = new URL(String(raw.webSocketUrl || ''));
  } catch {
    throw new BridgeError(503, 'haru_bad_grant', 'Haru runtime returned an invalid WebSocket URL', { retryable: false });
  }
  if (parsedUrl.protocol !== 'wss:' || parsedUrl.pathname !== '/v1/client' || parsedUrl.search !== '' || parsedUrl.hash !== '') {
    throw new BridgeError(503, 'haru_bad_grant', 'Haru runtime returned an invalid WebSocket URL', { retryable: false });
  }
  // Host pinning (B6): when relayHosts is configured in staff-call-engine.json, enforce exact allowlist match.
  if (relayHosts.length > 0 && !relayHosts.includes(parsedUrl.hostname.toLowerCase())) {
    throw new BridgeError(503, 'haru_bad_grant', 'Haru runtime returned an unpinned relay host', { retryable: false });
  }
  if (typeof raw.token !== 'string' || !HARU_TOKEN_RE.test(raw.token)) {
    throw new BridgeError(503, 'haru_bad_grant', 'Haru runtime returned an invalid session token', { retryable: false });
  }
  const expiresInMs = Number(raw.expiresInMs);
  if (typeof raw.expiresAt !== 'string' || !Number.isFinite(Date.parse(raw.expiresAt)) || !Number.isFinite(expiresInMs) || expiresInMs <= 0) {
    throw new BridgeError(503, 'haru_bad_grant', 'Haru runtime returned an expired connect grant', { retryable: false });
  }
  const connectExpiresInMs = Number.isFinite(Number(raw.connectExpiresInMs))
    ? Math.max(0, Math.floor(Number(raw.connectExpiresInMs)))
    : Math.floor(expiresInMs);
  const connectExpiresAt = typeof raw.connectExpiresAt === 'string' && Number.isFinite(Date.parse(raw.connectExpiresAt))
    ? raw.connectExpiresAt
    : raw.expiresAt;
  return {
    webSocketUrl: parsedUrl.toString(),
    protocol: typeof raw.protocol === 'string' && raw.protocol ? raw.protocol : 'laa-haru.v1',
    token: raw.token,
    rotated: raw.rotated === true,
    kicked: raw.kicked === true,
    expiresAt: raw.expiresAt,
    expiresInMs: Math.floor(expiresInMs),
    connectExpiresAt,
    connectExpiresInMs,
    model: typeof raw.model === 'string' && SAFE_MODEL_RE.test(raw.model) ? raw.model : null,
    gpu: typeof raw.gpu === 'string' && SAFE_MODEL_RE.test(raw.gpu) ? raw.gpu : null,
    voiceLang: raw.voiceLang === 'ja' || raw.voiceLang === 'en' ? raw.voiceLang : 'en',
    relayRegion: typeof raw.relayRegion === 'string' && SAFE_REGION_RE.test(raw.relayRegion) ? raw.relayRegion : null,
    framing: Array.isArray(raw.framing) ? raw.framing.filter((x) => typeof x === 'string') : ['opus-binary-v1', 'pcm16-binary-v1'],
    audioInputRate: Number.isSafeInteger(raw.audioInputRate) ? raw.audioInputRate : 16000,
    audioOutputRate: Number.isSafeInteger(raw.audioOutputRate) ? raw.audioOutputRate : 24000,
    nonConfidentialOnly: true,
    recordingDisabled: true,
    strict: strict === true,
    voiceSlot: selectedVoiceSlot,
    voiceSlots: sanitizeVoiceSlots(raw.voiceSlots),
  };
}

export function haruCallRoutes({
  file = process.env.LAA_STAFF_CALL_ENGINE_FILE,
  adapter = createHaruCliAdapter(),
  log = null,
} = {}) {
  const configFile = file || defaultConfigFile();
  // Single-flight mutex for mutating Haru relay token / VM operations (B5).
  let mutationChain = Promise.resolve();
  let inFlightStart = null;
  let lastStartBlockedCode = null;
  let lastIssuedGrantTokenHash = null;
  const hashToken = (token) => createHash('sha256').update(String(token)).digest('hex');
  function serializeMutation(fn) {
    const run = mutationChain.then(fn, fn);
    mutationChain = run.then(() => undefined, () => undefined);
    return run;
  }

  return [
    {
      method: 'GET',
      path: '/v1/calls/haru/status',
      auth: true,
      scope: 'sessions:read',
      idempotent: false,
      async handler() {
        const [haruConfig, status] = await Promise.all([
          readHaruConfig(configFile),
          adapter.status({ fresh: true }),
        ]);
        const rawState = status?.state ?? 'unavailable';
        if (rawState === 'ready' || rawState === 'starting') {
          lastStartBlockedCode = null;
        }
        const cuCapReached = haruConfig.enabled
          && (rawState === 'cu_cap' || status?.reason === 'haru_cu_cap'
            || ((rawState === 'stopped' || rawState === 'expired') && lastStartBlockedCode === 'haru_cu_cap'));
        const effectiveState = cuCapReached ? 'cu_cap' : rawState;
        const available = haruConfig.enabled && status?.available === true && effectiveState === 'ready';
        return {
          status: 200,
          data: {
            available,
            enabled: haruConfig.enabled,
            backend: haruConfig.backend,
            promoted: haruConfig.promoted,
            autoStart: haruConfig.autoStart,
            excludedStaff: haruConfig.excludedStaff,
            requireStaffVoice: haruConfig.requireStaffVoice,
            cuCapReached,
            relayHostsConfigured: haruConfig.relayHosts.length > 0,
            relayHosts: haruConfig.relayHosts,
            state: effectiveState,
            model: status?.model ?? null,
            gpu: status?.gpu ?? null,
            voiceLang: status?.voiceLang ?? null,
            originConnected: status?.originConnected === true,
            clientConnected: status?.clientConnected === true,
            relayRegion: status?.relayRegion ?? null,
            expiresAt: status?.expiresAt ?? null,
            expiresInMs: typeof status?.expiresInMs === 'number' ? Math.max(0, Math.floor(status.expiresInMs)) : 0,
            realtimeBridge: status?.realtimeBridge ?? { ready: false, port: DEFAULT_REALTIME_PORT },
            voiceSlots: sanitizeVoiceSlots(status?.voiceSlots),
            coldStartS: typeof status?.coldStartS === 'number' && Number.isFinite(status.coldStartS) && status.coldStartS >= 0
              ? status.coldStartS
              : null,
            fallbackUsed: status?.fallbackUsed === true,
            allocationErrorCount: typeof status?.allocationErrorCount === 'number'
              && Number.isFinite(status.allocationErrorCount) && status.allocationErrorCount >= 0
              ? Math.floor(status.allocationErrorCount)
              : 0,
            stagedVoiceSlots: sanitizeStagedVoiceSlotList(status?.stagedVoiceSlots),
            nonConfidentialOnly: true,
            recordingDisabled: true,
            reason: !haruConfig.enabled
              ? 'haru_disabled'
              : (cuCapReached ? 'haru_cu_cap' : (status?.reason ?? (available ? null : 'runtime_unavailable'))),
          },
        };
      },
    },
    {
      method: 'GET',
      path: '/v1/calls/haru/voices',
      auth: true,
      scope: 'sessions:read',
      idempotent: false,
      async handler() {
        let raw = null;
        try {
          if (typeof adapter.voiceSlots === 'function') {
            raw = await adapter.voiceSlots();
          } else {
            const st = await adapter.status();
            raw = { ok: true, defaultMode: 'synthetic', slots: st?.voiceSlots ?? [] };
          }
        } catch {
          raw = { ok: true, defaultMode: 'synthetic', slots: [] };
        }
        return {
          status: 200,
          data: {
            defaultMode: 'synthetic',
            nonConfidentialOnly: true,
            slots: sanitizeVoiceSlots(raw?.slots),
          },
        };
      },
    },
    {
      method: 'POST',
      path: '/v1/calls/haru/start',
      auth: true,
      scope: 'sessions:write',
      idempotent: false,
      bodyLimit: 1024,
      async handler({ rawBody }) {
        parseOptionalObject(rawBody, new Set());
        if (inFlightStart) {
          const joined = await inFlightStart;
          const joinedState = joined.state === 'ready' ? 'ready' : 'already_starting';
          return {
            status: 200,
            headers: { 'cache-control': 'no-store' },
            data: { ...joined, state: joinedState },
          };
        }
        const run = serializeMutation(async () => {
          const haruConfig = await readHaruConfig(configFile);
          if (!haruConfig.enabled) {
            throw new BridgeError(503, 'haru_disabled', 'haru_live is not enabled in staff-call-engine.json', { retryable: false });
          }
          if (typeof adapter.start !== 'function') {
            throw new BridgeError(503, 'haru_unavailable', 'Haru voice runtime start is not available', { retryable: false });
          }
          let result;
          try {
            result = await adapter.start();
          } catch (err) {
            if (err instanceof BridgeError) throw err;
            log?.({ level: 'warn', event: 'haru_start_failed' });
            throw new BridgeError(503, 'haru_unavailable', 'Haru voice runtime could not be started', { retryable: true });
          }
          if (!result || typeof result !== 'object' || result.ok !== true) {
            const errCode = typeof result?.code === 'string' ? result.code : '';
            if (errCode === 'cu_cap' || errCode === 'haru_cu_cap') {
              lastStartBlockedCode = 'haru_cu_cap';
              const details = sanitizeCuCapDetails(result?.details);
              log?.({ level: 'warn', event: 'haru_start_cu_cap', reason: details?.reason ?? null });
              throw new BridgeError(429, 'haru_cu_cap', 'Haru compute unit limit reached', {
                retryable: false,
                ...(details ? { details } : {}),
              });
            }
            if (errCode === 'vm_already_active') {
              throw new BridgeError(409, 'haru_busy', 'Another Haru runtime session is already active', { retryable: false });
            }
            log?.({ level: 'warn', event: 'haru_start_failed', code: SAFE_MODEL_RE.test(errCode) ? errCode : null });
            throw new BridgeError(503, 'haru_unavailable', 'Haru voice runtime could not be started', { retryable: true });
          }
          lastStartBlockedCode = null;
          const rawState = typeof result.state === 'string' ? result.state : 'starting';
          const state = rawState === 'already_starting' || rawState === 'ready' ? rawState : 'starting';
          const sanitized = sanitizeStartPayload(result, state);
          log?.({ level: 'info', event: 'haru_start_requested', state, model: sanitized.model });
          return sanitized;
        });
        inFlightStart = run;
        try {
          const data = await run;
          return {
            status: data.state === 'starting' ? 202 : 200,
            headers: { 'cache-control': 'no-store' },
            data,
          };
        } finally {
          if (inFlightStart === run) inFlightStart = null;
        }
      },
    },
    {
      method: 'POST',
      path: '/v1/calls/haru/connect',
      auth: true,
      scope: 'sessions:write',
      idempotent: false,
      bodyLimit: 2048,
      async handler({ rawBody }) {
        const body = parseOptionalObject(rawBody, CONNECT_FIELDS);
        const rotate = body.rotate === undefined ? true : body.rotate;
        const takeover = body.takeover === undefined ? false : body.takeover;
        const ttlMinutes = body.ttlMinutes === undefined ? 5 : body.ttlMinutes;
        const rawVoiceSlot = body.voiceSlot === undefined ? null : body.voiceSlot;
        const requestedStrict = body.strict === undefined ? null : body.strict;
        if (typeof rotate !== 'boolean') {
          throw badRequest('payload_invalid', 'rotate must be a boolean');
        }
        if (typeof takeover !== 'boolean') {
          throw badRequest('payload_invalid', 'takeover must be a boolean');
        }
        if (typeof ttlMinutes !== 'number' || !Number.isFinite(ttlMinutes) || ttlMinutes < 1 || ttlMinutes > 30) {
          throw badRequest('payload_invalid', 'ttlMinutes must be a number between 1 and 30');
        }
        if (requestedStrict !== null && typeof requestedStrict !== 'boolean') {
          throw badRequest('payload_invalid', 'strict must be a boolean');
        }
        let voiceSlot = null;
        if (rawVoiceSlot !== null) {
          if (typeof rawVoiceSlot !== 'string' || !SAFE_VOICE_SLOT_RE.test(rawVoiceSlot)) {
            throw badRequest('payload_invalid', 'voiceSlot must be a lowercase staff identifier');
          }
          voiceSlot = normalizeStaffSlot(rawVoiceSlot);
          if (!voiceSlot) {
            throw badRequest('payload_invalid', 'voiceSlot must be a lowercase staff identifier');
          }
        }
        return serializeMutation(async () => {
          const haruConfig = await readHaruConfig(configFile);
          if (voiceSlot !== null && haruConfig.excludedStaff.includes(voiceSlot)) {
            log?.({ level: 'warn', event: 'haru_staff_excluded', voiceSlot });
            throw new BridgeError(
              403,
              'haru_staff_excluded',
              'Requested staff profile is excluded from Haru Live and must use Local Live',
              { retryable: false },
            );
          }
          if (!haruConfig.enabled) {
            throw new BridgeError(503, 'haru_disabled', 'haru_live is not enabled in staff-call-engine.json', { retryable: false });
          }
          const strictMode = haruConfig.requireStaffVoice || requestedStrict === true;
          const isStaffSlot = voiceSlot !== null && voiceSlot !== 'default';
          // Takeover only overrides occupancy. A named call still needs fresh
          // runtime proof, including on a previously cached engine choice.
          const liveStatus = !takeover || isStaffSlot ? await adapter.status({ fresh: true }).catch(() => null) : null;
          if (!takeover) {
            if (!liveStatus || liveStatus.state !== 'ready' || liveStatus.reason === 'runtime_unreachable' || liveStatus.reason === 'relay_unreachable'
                || liveStatus.relayOccupancyKnown === false || typeof liveStatus.clientConnected !== 'boolean') {
              throw new BridgeError(503, 'haru_unavailable', 'Haru voice runtime status is unavailable', { retryable: true });
            }
            if (liveStatus.clientConnected === true) {
              throw new BridgeError(409, 'haru_busy', 'Another Haru voice call is already active', { retryable: false });
            }
          }
          if (isStaffSlot) {
            const liveSlot = Array.isArray(liveStatus?.voiceSlots) && liveStatus.voiceSlots.find((item) => item?.staff === voiceSlot);
            if (liveStatus?.state !== 'ready' || liveStatus.syntheticOnly === true
                || (strictMode && (liveSlot?.mode !== 'custom_slot' || liveSlot.ready !== true))) {
              throw new BridgeError(503, 'haru_voice_slot_unavailable', 'Requested staff voice is not staged on the active runtime', { retryable: false });
            }
          }
          if (isStaffSlot && strictMode) {
            let slotList = null;
            if (typeof adapter.voiceSlots === 'function') {
              try {
                slotList = await adapter.voiceSlots();
              } catch {
                slotList = null;
              }
            }
            const sanitizedSlots = slotList?.ok === false ? [] : sanitizeVoiceSlots(slotList?.slots);
            const matchedSlot = sanitizedSlots.find((item) => item.staff === voiceSlot);
            if (!matchedSlot || matchedSlot.mode !== 'custom_slot' || matchedSlot.ready !== true) {
              log?.({ level: 'warn', event: 'haru_voice_slot_unavailable', voiceSlot });
              throw new BridgeError(503, 'haru_voice_slot_unavailable', 'Requested staff voice slot is not available as a custom voice', { retryable: false });
            }
          }
          let rawGrant;
          try {
            rawGrant = await adapter.connectGrant({ rotate, kick: takeover, ttlMinutes });
          } catch (err) {
            if (err instanceof BridgeError) throw err;
            log?.({ level: 'warn', event: 'haru_connect_grant_failed' });
            throw new BridgeError(503, 'haru_unavailable', 'Haru voice runtime is not available', { retryable: true });
          }
          const grant = validateConnectGrant(rawGrant, {
            relayHosts: haruConfig.relayHosts,
            selectedVoiceSlot: voiceSlot,
            strict: strictMode,
          });
          lastIssuedGrantTokenHash = hashToken(grant.token);
          log?.({
            level: 'info',
            event: 'haru_connect_grant_issued',
            model: grant.model,
            rotated: grant.rotated,
            takeover,
            strict: grant.strict,
            voiceSlot: grant.voiceSlot,
          });
          return {
            status: 200,
            headers: { 'cache-control': 'no-store' },
            data: grant,
          };
        });
      },
    },
    {
      method: 'POST',
      path: '/v1/calls/haru/disconnect',
      auth: true,
      scope: 'sessions:write',
      idempotent: false,
      bodyLimit: 1024,
      async handler({ rawBody }) {
        const body = parseOptionalObject(rawBody, DISCONNECT_FIELDS);
        if (body.expectedToken !== undefined && (typeof body.expectedToken !== 'string' || !body.expectedToken || body.expectedToken.length > 4096)) {
          throw badRequest('invalid_haru_disconnect_request', 'expectedToken must be a non-empty string');
        }
        return serializeMutation(async () => {
          if (body.expectedToken !== undefined && (!lastIssuedGrantTokenHash || hashToken(body.expectedToken) !== lastIssuedGrantTokenHash)) {
            log?.({ level: 'info', event: 'haru_stale_disconnect_ignored', knownOwner: Boolean(lastIssuedGrantTokenHash) });
            return {
              status: 200,
              headers: { 'cache-control': 'no-store' },
              data: {
                ok: true,
                active: Boolean(lastIssuedGrantTokenHash),
                rotated: false,
                kicked: false,
                originConnected: Boolean(lastIssuedGrantTokenHash),
                staleIgnored: true,
              },
            };
          }
          let result = { ok: true, active: false, rotated: false, kicked: false, originConnected: false };
          if (typeof adapter.disconnect === 'function') {
            try {
              result = await adapter.disconnect();
            } catch (err) {
              if (err instanceof BridgeError) throw err;
              log?.({ level: 'warn', event: 'haru_disconnect_failed' });
              throw new BridgeError(503, 'haru_disconnect_failed', 'failed to disconnect Haru client session', { retryable: true });
            }
          }
          lastIssuedGrantTokenHash = null;
          log?.({ level: 'info', event: 'haru_client_disconnected', rotated: result?.rotated === true, kicked: result?.kicked === true });
          return {
            status: 200,
            headers: { 'cache-control': 'no-store' },
            data: {
              ok: result?.ok !== false,
              active: result?.active === true,
              rotated: result?.rotated === true,
              kicked: result?.kicked === true,
              originConnected: result?.originConnected === true,
            },
          };
        });
      },
    },
    {
      method: 'POST',
      path: '/v1/calls/haru/stop',
      auth: true,
      scope: 'sessions:write',
      idempotent: false,
      bodyLimit: 1024,
      async handler({ rawBody }) {
        parseOptionalObject(rawBody, new Set());
        return serializeMutation(async () => {
          let result;
          try {
            result = await adapter.stop();
          } catch (err) {
            if (err instanceof BridgeError) throw err;
            log?.({ level: 'warn', event: 'haru_stop_failed' });
            throw new BridgeError(503, 'haru_stop_failed', 'failed to stop Haru voice runtime', { retryable: true });
          }
          lastStartBlockedCode = null;
          const td = result?.teardown && typeof result.teardown === 'object' ? result.teardown : {};
          log?.({ level: 'info', event: 'haru_runtime_stopped', ok: result?.ok === true });
          return {
            status: 200,
            data: {
              stopped: result?.ok === true,
              vmStopped: td.vm_stopped === true,
              remainingSessions: Array.isArray(td.remaining_haru_sessions) ? td.remaining_haru_sessions.length : null,
              postStopClientHttp: typeof td.post_stop_client_status_http === 'number' ? td.post_stop_client_status_http : null,
              clientTokenWiped: td.client_token_wiped === true,
            },
          };
        });
      },
    },
  ];
}
