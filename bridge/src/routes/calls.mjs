// Which engine an AI-employee call runs on. The choice lives on this Mac so
// the apps switch engines without a rebuild: they read it before each call.
//
//   local_live   The host's speech server hears and speaks, and the turn runs
//                in the employee's own Hermes chat. No external voice model.
//   gemini_live  Gemini Live over WebSocket. The key stays on the Hermes host,
//                which mints a single-use ephemeral token per connection; the
//                apps never hold it. Off until the contract and the key exist.
//
// This route returns configuration only. It never reads a secret: the key
// check looks for the *reference line* in the Hermes host's env template
// (an `op://` pointer resolved at run time by op-run-batch), not its value.
// Whether the host can actually mint a token is the Hermes plugin's status
// (`/api/plugins/conduit_push/gemini-live/status`), which the app asks next.

import { readFile, stat } from 'node:fs/promises';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { lanePath } from '../lane/guard.mjs';
import { badRequest } from '../errors.mjs';
import {
  enforceHaruExcludedStaff,
  normalizeHaruBackend,
  normalizeRelayHosts,
  normalizeStaffSlot,
  sanitizeStagedVoiceSlotList,
} from './calls-haru.mjs';

export const CALL_ENGINES = Object.freeze(['gemini_live', 'local_live', 'haru_live']);
const SAFE_HARU_RUNTIME_STATES = new Set(['ready', 'starting', 'stopped', 'expired', 'cu_cap', 'unavailable']);
const SAFE_REASON_RE = /^[a-z][a-z0-9_]{0,47}$/;
// Gemini first once it is switched on; Local Live is what answers until then.
// `haru_live` is strictly opt-in and only appears when configured in the engine file.
export const DEFAULT_CALL_ENGINE_ORDER = Object.freeze(['gemini_live', 'local_live']);

const WAITING_FOR_CONTRACT = Object.freeze({
  code: 'waiting_for_contract',
  reason: 'waiting for the Google AI Ultra contract / Gemini API key',
  reasonJa: 'Google AI Ultraの契約とGemini APIキーを待っています',
});
const KEY_REFERENCE_MISSING = Object.freeze({
  code: 'key_reference_missing',
  reason: 'gemini_live is switched on, but the Hermes host env template has no GEMINI_API_KEY reference',
  reasonJa: 'Gemini Liveは有効ですが、HermesホストにGemini APIキーの参照がありません',
});
const HARU_RUNTIME_UNAVAILABLE = Object.freeze({
  code: 'runtime_unavailable',
  reason: 'haru_live is switched on, but no live Haru voice runtime is serving',
  reasonJa: 'Haru音声ランタイムが起動していません',
});
const SWITCHED_OFF = Object.freeze({
  code: 'switched_off',
  reason: 'switched off in the staff call engine file',
  reasonJa: '設定で無効になっています',
});

// Only the key's name and that something follows it. The value is an `op://`
// reference in this template, and it is never returned or logged either way.
const KEY_REFERENCE = /^[ \t]*(?:export[ \t]+)?(?:GEMINI_API_KEY|GOOGLE_API_KEY)[ \t]*=[ \t]*\S/m;
const MAX_CONFIG_BYTES = 16 * 1024;
const MAX_TEMPLATE_BYTES = 64 * 1024;

const defaultConfigFile = () => join(homedir(), '.config/laa/staff-call-engine.json');
const defaultHermesEnvFile = () => join(homedir(), '.config/laa/hermes-personal.env.tpl');

function sanitizeHaruTelemetry(raw) {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return null;
  const telemetry = {};
  if ('coldStartS' in raw) {
    telemetry.coldStartS = typeof raw.coldStartS === 'number' && Number.isFinite(raw.coldStartS) && raw.coldStartS >= 0
      ? raw.coldStartS
      : null;
  }
  if ('fallbackUsed' in raw) {
    telemetry.fallbackUsed = raw.fallbackUsed === true;
  }
  if ('allocationErrorCount' in raw) {
    telemetry.allocationErrorCount = typeof raw.allocationErrorCount === 'number'
      && Number.isFinite(raw.allocationErrorCount) && raw.allocationErrorCount >= 0
      ? Math.floor(raw.allocationErrorCount)
      : 0;
  }
  if ('stagedVoiceSlots' in raw) {
    telemetry.stagedVoiceSlots = sanitizeStagedVoiceSlotList(raw.stagedVoiceSlots);
  }
  return Object.keys(telemetry).length > 0 ? telemetry : null;
}

// A malformed or partial file changes only what it states clearly: an unknown
// engine name is dropped, a missing one keeps its place in the default order.
export function resolveCallEngines(
  config,
  { keyReference = false, haruReady = false, haruRuntimeState = null, missingVoices = [], haruTelemetry = null } = {},
) {
  const stated = config !== null && typeof config === 'object' && !Array.isArray(config) ? config : {};
  const listed = Array.isArray(stated.order)
    ? stated.order.filter((name, index, all) => CALL_ENGINES.includes(name) && all.indexOf(name) === index)
    : [];
  const haruConfigured = (stated.haru_live !== null && typeof stated.haru_live === 'object') || listed.includes('haru_live');
  const order = [
    ...listed,
    ...DEFAULT_CALL_ENGINE_ORDER.filter((name) => !listed.includes(name)),
    ...(haruConfigured && !listed.includes('haru_live') ? ['haru_live'] : []),
  ];
  const flag = (name) => (stated[name] !== null && typeof stated[name] === 'object' ? stated[name].enabled : undefined);

  const engines = {};
  // Local Live needs nothing outside this Mac: on unless the file says off.
  engines.local_live = flag('local_live') === false ? { enabled: false, ...SWITCHED_OFF } : { enabled: true };
  // Gemini Live is on only when the file says so *and* the key reference
  // exists. Absent, null or malformed all read as "not switched on yet".
  if (flag('gemini_live') !== true) engines.gemini_live = { enabled: false, ...WAITING_FOR_CONTRACT };
  else if (!keyReference) engines.gemini_live = { enabled: false, ...KEY_REFERENCE_MISSING };
  else engines.gemini_live = { enabled: true };

  if (haruConfigured) {
    const haruBlock = stated.haru_live !== null && typeof stated.haru_live === 'object' && !Array.isArray(stated.haru_live)
      ? stated.haru_live
      : {};
    const promoted = haruBlock.promoted === true;
    const autoStart = haruBlock.autoStart === true;
    const configured = enforceHaruExcludedStaff(haruBlock.excludedStaff);
    const excludedStaff = enforceHaruExcludedStaff([...configured, ...missingVoices]);
    // A connected synthetic warm-up is useful in Usage, but cannot answer as
    // an employee. Keep the app on its normal fallback without another boot.
    const noStaffVoice = missingVoices.length > 0 && (
      missingVoices.some((slot) => !excludedStaff.includes(slot))
      || [...LOCAL_SLOTS].every((slot) => excludedStaff.includes(slot))
    );
    const requireStaffVoice = haruBlock.requireStaffVoice === false ? false : true;
    const relayHosts = normalizeRelayHosts(haruBlock.relayHosts);
    const sanitizedTelemetry = sanitizeHaruTelemetry(haruTelemetry);
    const haruMeta = {
      backend: normalizeHaruBackend(haruBlock.backend),
      promoted,
      autoStart,
      excludedStaff,
      requireStaffVoice,
      ...(relayHosts.length > 0 ? { relayHosts } : {}),
      ...(typeof haruRuntimeState === 'string' && SAFE_HARU_RUNTIME_STATES.has(haruRuntimeState)
        ? { runtimeState: haruRuntimeState }
        : {}),
      ...(sanitizedTelemetry ?? {}),
    };
    if (flag('haru_live') !== true) engines.haru_live = { enabled: false, ...haruMeta, ...SWITCHED_OFF };
    else if (!haruReady) engines.haru_live = { enabled: false, ...haruMeta, ...HARU_RUNTIME_UNAVAILABLE };
    else if (noStaffVoice) engines.haru_live = { enabled: false, ...haruMeta, autoStart: false,
      code: 'haru_voice_slot_unavailable', reason: 'No eligible staff voice is staged on this runtime' };
    else engines.haru_live = { enabled: true, ...haruMeta };
  }

  return { engine: order.find((name) => engines[name]?.enabled) ?? null, order, engines };
}

async function readBounded(file, limit) {
  const info = await stat(file);
  if (!info.isFile() || info.size > limit) throw new Error('unreadable');
  return readFile(file, 'utf8');
}

// Only approved regular staff references (never isolated monet-uncensored or draft/unknown slots).
const LOCAL_SLOTS = new Set(['monet', 'argus', 'cfo', 'cro', 'cso', 'cto', 'researcher', 'design', 'reviewer', 'cmo', 'cpo', 'clo']);
const WARM_FIELDS = new Set(['profile', 'voiceSlot', 'callId']);

export function localPrewarmRoute({ prewarmPort = process.env.LAA_LOCAL_PREWARM_PORT ?? 18765 } = {}) {
  // Only the port is configurable. Never follow redirects to another origin.
  const port = Number(prewarmPort);
  return {
    method: 'POST', path: '/v1/calls/local/prewarm', auth: true, scope: 'sessions:write',
    idempotent: false, bodyLimit: 512,
    async handler({ rawBody }) {
      const invalid = () => badRequest('payload_invalid', 'Expected optional local staff identifiers and callId');
      let body;
      try { body = JSON.parse(rawBody.toString('utf8')); } catch { throw invalid(); }
      if (!body || typeof body !== 'object' || Array.isArray(body)
          || Object.entries(body).some(([key, value]) => !WARM_FIELDS.has(key) || typeof value !== 'string')) throw invalid();
      const { profile, voiceSlot, callId } = body;
      if ((profile === undefined && voiceSlot === undefined)
          || (profile !== undefined && (!profile.startsWith('laa-') || !LOCAL_SLOTS.has(profile.slice(4))))
          || (voiceSlot !== undefined && (!LOCAL_SLOTS.has(voiceSlot) || (profile && profile !== `laa-${voiceSlot}`)))
          || (callId !== undefined && !/^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$/.test(callId))) throw invalid();
      if (Number.isInteger(port) && port > 0 && port <= 65535) {
        // The speech proxy takes a single canonical voice and opaque generation,
        // not Bridge field names. Never guess a default voice for a slotless hint.
        const voice = profile ?? (voiceSlot ? `laa-${voiceSlot}` : undefined);
        void fetch(`http://127.0.0.1:${port}/v1/prewarm`, {
          method: 'POST', redirect: 'error', signal: AbortSignal.timeout(750),
          headers: { 'content-type': 'application/json' }, body: JSON.stringify({ voice, generation: callId }),
        }).then(response => response.body?.cancel()).catch(() => {});
      }
      // Acceptance only, not a promise of runtime or slot readiness.
      return { status: 202, data: { accepted: true } };
    },
  };
}

export function callEngineRoutes({
  file = process.env.LAA_STAFF_CALL_ENGINE_FILE,
  hermesEnvFile = process.env.LAA_HERMES_ENV_TEMPLATE,
  haruStatus = null,
  log,
  lane,
} = {}) {
  // A lab lane reads only inside its own root, never the owner's live files.
  const inLane = (path, name, edge) => (lane ? lanePath(lane.root, path || join(lane.root, name), edge) : path);
  async function read(req) {
    let config = null;
    let source = 'default';
    try {
      const path = inLane(file, 'staff-call-engine.json', 'LAA_STAFF_CALL_ENGINE_FILE') || defaultConfigFile();
      config = JSON.parse(await readBounded(path, MAX_CONFIG_BYTES));
      source = 'file';
    } catch (error) {
      // No file is the normal state before the switch; anything else is worth a line.
      if (error?.code !== 'ENOENT') log?.({ level: 'warn', event: 'staff_call_engine_unreadable' });
    }
    let keyReference = false;
    try {
      const path = inLane(hermesEnvFile, 'hermes-personal.env.tpl', 'LAA_HERMES_ENV_TEMPLATE') || defaultHermesEnvFile();
      keyReference = KEY_REFERENCE.test(await readBounded(path, MAX_TEMPLATE_BYTES));
    } catch { /* No template reads as no key reference. */ }
    let haruReady = false;
    let haruRuntimeState = null;
    let missingVoices = [];
    let haruStatusSnapshot = null;
    let haruTelemetry = null;
    if (!lane && haruStatus && config?.haru_live?.enabled === true) {
      try {
        const st = await haruStatus();
        haruStatusSnapshot = st && typeof st === 'object' ? st : null;
        haruReady = st?.available === true && st.state === 'ready' && Number.isFinite(st.expiresInMs) && st.expiresInMs > 0;
        if (typeof st?.state === 'string') haruRuntimeState = st.state;
        haruTelemetry = sanitizeHaruTelemetry(st);
        if (haruReady && (st.syntheticOnly === true || config.haru_live.requireStaffVoice !== false)) {
          const slots = !st.syntheticOnly && Array.isArray(st.voiceSlots) ? st.voiceSlots : [];
          missingVoices = [...LOCAL_SLOTS].filter((staff) => !slots.some((slot) =>
            slot?.staff === staff && slot.mode === 'custom_slot' && slot.ready === true));
        }
      } catch {
        haruReady = false;
      }
    }
    const resolved = resolveCallEngines(config, {
      keyReference,
      haruReady,
      haruRuntimeState,
      missingVoices,
      haruTelemetry,
    });
    if (!lane && haruStatus && config?.haru_live?.enabled === true) {
      const searchParams = req?.url ? new URL(req.url, 'http://127.0.0.1').searchParams : null;
      const requestedStaff = normalizeStaffSlot(
        searchParams?.get('staff') ?? searchParams?.get('voiceSlot') ?? null,
      );
      const haruEngine = resolved.engines.haru_live;
      const excludedFallback = Boolean(
        (requestedStaff && haruEngine?.excludedStaff?.includes(requestedStaff))
        || haruEngine?.code === 'haru_voice_slot_unavailable',
      );
      const haruUnavailable = haruStatusSnapshot?.available === false || !haruStatusSnapshot;
      if (haruUnavailable || excludedFallback) {
        const rawReason = haruUnavailable
          ? (haruStatusSnapshot?.reason ?? haruEngine?.code ?? 'runtime_unavailable')
          : (haruEngine?.code === 'haru_voice_slot_unavailable' ? 'haru_voice_slot_unavailable' : 'staff_excluded');
        const reason = typeof rawReason === 'string' && SAFE_REASON_RE.test(rawReason)
          ? rawReason
          : 'runtime_unavailable';
        const state = typeof haruRuntimeState === 'string' && SAFE_HARU_RUNTIME_STATES.has(haruRuntimeState)
          ? haruRuntimeState
          : 'unavailable';
        const stagedCount = Array.isArray(haruTelemetry?.stagedVoiceSlots)
          ? haruTelemetry.stagedVoiceSlots.length
          : 0;
        log?.({
          level: 'info',
          event: 'haru_engine_fallback',
          reason,
          state,
          coldStartS: haruTelemetry?.coldStartS ?? null,
          fallbackUsed: haruTelemetry?.fallbackUsed === true,
          stagedCount,
        });
      }
    }
    return { ...resolved, source };
  }
  return [{
    method: 'GET', path: '/v1/calls/engine', auth: true, scope: 'sessions:read',
    handler: async ({ req } = {}) => ({ status: 200, data: await read(req) }),
  }];
}
