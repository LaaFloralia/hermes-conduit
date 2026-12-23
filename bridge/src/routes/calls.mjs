// Which engine an AI-employee call runs on. The choice lives on this Mac so
// the apps switch engines without a rebuild: they read it before each call.
//
//   local_live   The host's speech server hears and speaks, and the turn runs
//                in the employee's own Hermes chat. No external voice model.
//   gemini_live  Gemini Live over WebSocket. The key stays on the Hermes host,
//                which mints a single-use ephemeral token per connection; the
//                apps never hold it. Off until the contract and the key exist.
//   gpt_live_api GPT Live 1.2 on the OpenAI API key (billed per minute). Chosen
//                only by the owner's explicit `mode` (PUT /v1/calls/engine from
//                the staff phone settings); local_live stays the default. The
//                Bridge exchanges the WebRTC offer itself: the key is injected by
//                1Password into a one-shot child (scripts/gpt-live-api-exchange.py)
//                and never enters the Bridge, the dashboard or Hermes' env, so no
//                other OpenAI-billed path (TTS/STT autodetect) can start.
//
// This route returns configuration only. It never reads a secret: the key
// check looks for the *reference line* in the Hermes host's env template
// (an `op://` pointer resolved at run time by op-run-batch), not its value.
// Whether the host can actually mint a token is the Hermes plugin's status
// (`/api/plugins/conduit_push/gemini-live/status`), which the app asks next.

import { mkdir, readFile, rename, stat, writeFile } from 'node:fs/promises';
import { spawn } from 'node:child_process';
import { homedir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { lanePath } from '../lane/guard.mjs';
import { BridgeError, badRequest, conflict } from '../errors.mjs';

export const CALL_ENGINES = Object.freeze(['gemini_live', 'local_live']);
export const DEFAULT_CALL_ENGINE_ORDER = Object.freeze(['gemini_live', 'local_live']);
// The owner-selectable staff phone modes. local_live is the default and the
// current ASR+TTS combination; gpt_live_api is never chosen implicitly.
export const CALL_MODES = Object.freeze(['local_live', 'gpt_live_api']);
export const DEFAULT_CALL_MODE = 'local_live';
export const GPT_LIVE_API_DEFAULT_MODEL = 'gpt-live-1.2';
export const GPT_LIVE_API_DEFAULT_VOICE = 'marin';
export const GPT_LIVE_API_DEFAULT_DAILY_CALLS = 20;

// OpenAI's own error codes that may be echoed back to the app. Anything else
// (messages, account/org ids, key fragments) is dropped: only these exact
// strings ever leave the Bridge.
export const GPT_LIVE_QUOTA_REASONS = new Set([
  'insufficient_quota', 'billing_hard_limit_reached', 'billing_not_active',
  'credit_balance_too_low', 'quota_exceeded', 'account_deactivated', 'organization_suspended',
]);
export const GPT_LIVE_RATE_LIMIT_REASONS = new Set(['rate_limit_exceeded', 'slow_down']);
export const GPT_LIVE_SAFE_REASONS = new Set([
  ...GPT_LIVE_QUOTA_REASONS, ...GPT_LIVE_RATE_LIMIT_REASONS, 'invalid_api_key', 'model_not_found',
]);

// Maps the one-shot exchange's refusal to the Bridge's own error. A 429 keeps
// its status so the app can tell a quota stop from a rate limit; every other
// upstream refusal (including OpenAI's 401) is a 502 here, never the Bridge's
// own device-auth 401.
export function classifyGptLiveApiFailure(answer) {
  const reasonCode = typeof answer?.reasonCode === 'string' && GPT_LIVE_SAFE_REASONS.has(answer.reasonCode)
    ? answer.reasonCode
    : null;
  if (answer?.status === 429) {
    if (reasonCode && GPT_LIVE_RATE_LIMIT_REASONS.has(reasonCode)) {
      return { status: 429, code: 'gpt_live_api_rate_limited', retryable: false, reasonCode,
        details: { reasonCode },
        message: 'OpenAI APIのレート制限に達しました（HTTP 429）。No other voice path was used.' };
    }
    if (reasonCode && GPT_LIVE_QUOTA_REASONS.has(reasonCode)) {
      return { status: 429, code: 'gpt_live_api_quota', retryable: false, reasonCode,
        details: { reasonCode },
        message: 'OpenAI APIの残高不足または利用上限に達しています（HTTP 429）。No other voice path was used.' };
    }
    return { status: 429, code: 'gpt_live_api_quota', retryable: false, reasonCode: null, details: undefined,
      message: 'OpenAI APIの利用上限または残高不足です（HTTP 429）。No other voice path was used.' };
  }
  return { status: 502, code: 'gpt_live_api_failed', retryable: false, reasonCode,
    details: reasonCode ? { reasonCode } : undefined,
    message: `${answer.message} No other voice path was used.` };
}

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
const GPT_LIVE_API_OFF = Object.freeze({
  code: 'switched_off',
  reason: 'GPT Live API is not switched on in the staff call engine file',
  reasonJa: 'GPT Live（API）はMacの設定で有効になっていません',
});
const OPENAI_KEY_REFERENCE_MISSING = Object.freeze({
  code: 'key_reference_missing',
  reason: 'gpt_live_api is switched on, but the OpenAI API env template has no OPENAI_API_KEY reference',
  reasonJa: 'GPT Live（API）は有効ですが、OpenAI APIキーの参照が見つかりません',
});
const SWITCHED_OFF = Object.freeze({
  code: 'switched_off',
  reason: 'switched off in the staff call engine file',
  reasonJa: '設定で無効になっています',
});

// Only the key's name and that something follows it. The value is an `op://`
// reference in this template, and it is never returned or logged either way.
const KEY_REFERENCE = /^[ \t]*(?:export[ \t]+)?(?:GEMINI_API_KEY|GOOGLE_API_KEY)[ \t]*=[ \t]*\S/m;
// The deployed dotenv template quotes Agents references containing spaces.
const OPENAI_KEY_REFERENCE = /^[ \t]*(?:export[ \t]+)?OPENAI_API_KEY[ \t]*=[ \t]*(["']?)op:\/\/Agents\/[^/"'\r\n]+\/[^"'\r\n]+\1[ \t]*$/m;
const MAX_CONFIG_BYTES = 16 * 1024;
const MAX_TEMPLATE_BYTES = 64 * 1024;

const defaultConfigFile = () => join(homedir(), '.config/laa/staff-call-engine.json');
const defaultHermesEnvFile = () => join(homedir(), '.config/laa/hermes-personal.env.tpl');
const defaultOpenAIEnvFile = () => join(homedir(), '.config/laa/openai-api.env.tpl');
const defaultUsageFile = () => join(homedir(), '.local/state/laa-bridge/gpt-live-api-usage.json');
const OP_RUN_BATCH = '/Users/laa/.config/laa/op-run-batch.sh';
const EXCHANGE_SCRIPT = join(dirname(fileURLToPath(import.meta.url)), '../../scripts/gpt-live-api-exchange.py');

// A malformed or partial file changes only what it states clearly: an unknown
// engine name is dropped, a missing one keeps its place in the default order.
export function resolveCallEngines(
  config,
  { keyReference = false, openaiKeyReference = false } = {},
) {
  const stated = config !== null && typeof config === 'object' && !Array.isArray(config) ? config : {};
  const listed = Array.isArray(stated.order)
    ? stated.order.filter((name, index, all) => CALL_ENGINES.includes(name) && all.indexOf(name) === index)
    : [];
  const order = [
    ...listed,
    ...DEFAULT_CALL_ENGINE_ORDER.filter((name) => !listed.includes(name)),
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

  // GPT Live on the API key: on only when the file says so *and* the OpenAI
  // key reference exists; selected only by an explicit owner `mode`.
  const api = stated.gpt_live_api !== null && typeof stated.gpt_live_api === 'object' && !Array.isArray(stated.gpt_live_api) ? stated.gpt_live_api : {};
  const apiModel = typeof api.model === 'string' && /^gpt-live-[0-9a-z.-]{1,24}$/.test(api.model) ? api.model : GPT_LIVE_API_DEFAULT_MODEL;
  if (api.enabled !== true) engines.gpt_live_api = { enabled: false, ...GPT_LIVE_API_OFF, model: apiModel };
  else if (!openaiKeyReference) engines.gpt_live_api = { enabled: false, ...OPENAI_KEY_REFERENCE_MISSING, model: apiModel };
  else engines.gpt_live_api = { enabled: true, model: apiModel };
  const mode = CALL_MODES.includes(stated.mode) ? stated.mode : DEFAULT_CALL_MODE;
  // A selected but unavailable API mode is not silently replaced by Local Live:
  // the API engine still leads the order and `engine` reads null for it, so the
  // app fails the call with the reason instead of switching paths.
  const ordered = mode === 'gpt_live_api' ? ['gpt_live_api', ...order] : order;
  const engine = mode === 'gpt_live_api'
    ? (engines.gpt_live_api.enabled ? 'gpt_live_api' : null)
    : order.find((name) => engines[name]?.enabled) ?? null;
  return { engine, mode, order: ordered, engines };
}

export function gptLiveApiSettings(config) {
  const stated = config !== null && typeof config === 'object' && !Array.isArray(config) ? config : {};
  const api = stated.gpt_live_api !== null && typeof stated.gpt_live_api === 'object' && !Array.isArray(stated.gpt_live_api) ? stated.gpt_live_api : {};
  const model = typeof api.model === 'string' && /^gpt-live-[0-9a-z.-]{1,24}$/.test(api.model) ? api.model : GPT_LIVE_API_DEFAULT_MODEL;
  const voice = typeof api.voice === 'string' && /^[a-z][a-z0-9_-]{0,31}$/.test(api.voice) ? api.voice : GPT_LIVE_API_DEFAULT_VOICE;
  const dailyCalls = Number.isInteger(api.dailyCalls) && api.dailyCalls >= 0 && api.dailyCalls <= 200 ? api.dailyCalls : GPT_LIVE_API_DEFAULT_DAILY_CALLS;
  const instructions = typeof api.instructions === 'string' ? api.instructions.slice(0, 8000) : '';
  return { model, voice, dailyCalls, instructions };
}

async function readBounded(file, limit) {
  const info = await stat(file);
  if (!info.isFile() || info.size > limit) throw new Error('unreadable');
  return readFile(file, 'utf8');
}

// Only approved regular staff references (never isolated monet-uncensored or draft/unknown slots).
export const LOCAL_SLOTS = new Set(['monet', 'argus', 'cfo', 'cro', 'cso', 'cto', 'researcher', 'design', 'reviewer', 'cmo', 'cpo', 'clo']);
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
  openaiEnvFile = process.env.LAA_OPENAI_API_ENV_TEMPLATE,
  usageFile = process.env.LAA_GPT_LIVE_API_USAGE_FILE,
  exchange,
  now = () => new Date(),
  log,
  lane,
} = {}) {
  // A lab lane reads only inside its own root, never the owner's live files.
  const inLane = (path, name, edge) => (lane ? lanePath(lane.root, path || join(lane.root, name), edge) : path);
  // A lab lane never reaches 1Password or OpenAI unless a test injects a stand-in.
  const exchangeOnce = exchange ?? (lane
    ? async () => ({ ok: false, answered: false, code: 'lane_refused', message: 'Lab lanes never start a billed GPT Live call.' })
    : runGptLiveApiExchange);
  const configPath = () => inLane(file, 'staff-call-engine.json', 'LAA_STAFF_CALL_ENGINE_FILE') || defaultConfigFile();
  async function readConfig() {
    try {
      return { config: JSON.parse(await readBounded(configPath(), MAX_CONFIG_BYTES)), source: 'file' };
    } catch (error) {
      // No file is the normal state before the switch; anything else is worth a line.
      if (error?.code !== 'ENOENT') log?.({ level: 'warn', event: 'staff_call_engine_unreadable' });
      return { config: null, source: 'default', unreadable: error?.code !== 'ENOENT' };
    }
  }
  async function references() {
    let keyReference = false;
    try {
      const path = inLane(hermesEnvFile, 'hermes-personal.env.tpl', 'LAA_HERMES_ENV_TEMPLATE') || defaultHermesEnvFile();
      keyReference = KEY_REFERENCE.test(await readBounded(path, MAX_TEMPLATE_BYTES));
    } catch { /* No template reads as no key reference. */ }
    let openaiKeyReference = false;
    try {
      const path = inLane(openaiEnvFile, 'openai-api.env.tpl', 'LAA_OPENAI_API_ENV_TEMPLATE') || defaultOpenAIEnvFile();
      openaiKeyReference = OPENAI_KEY_REFERENCE.test(await readBounded(path, MAX_TEMPLATE_BYTES));
    } catch { /* No template reads as no key reference. */ }
    return { keyReference, openaiKeyReference };
  }
  async function read() {
    const { config, source } = await readConfig();
    const resolved = resolveCallEngines(config, await references());
    return { ...resolved, source };
  }
  async function writeMode(mode) {
    const { config, unreadable } = await readConfig();
    if (unreadable) throw conflict('engine_config_unreadable', 'The staff call engine file is unreadable; fix it on the Mac first');
    const next = { ...(config && typeof config === 'object' && !Array.isArray(config) ? config : {}), mode };
    const path = configPath();
    await mkdir(dirname(path), { recursive: true });
    const temp = `${path}.${process.pid}.${Date.now()}.tmp`;
    await writeFile(temp, `${JSON.stringify(next, null, 2)}\n`, { mode: 0o600 });
    await rename(temp, path);
    log?.({ level: 'info', event: 'staff_call_mode_changed', mode });
  }
  const usagePath = () => inLane(usageFile, 'gpt-live-api-usage.json', 'LAA_GPT_LIVE_API_USAGE_FILE') || defaultUsageFile();
  const today = () => {
    const jst = new Date(now().getTime() + 9 * 3600 * 1000);
    return jst.toISOString().slice(0, 10);
  };
  async function usage() {
    try {
      const doc = JSON.parse(await readBounded(usagePath(), MAX_CONFIG_BYTES));
      return doc?.day === today() && Number.isInteger(doc.calls) ? doc : { day: today(), calls: 0 };
    } catch { return { day: today(), calls: 0 }; }
  }
  async function recordUsage(doc) {
    const path = usagePath();
    await mkdir(dirname(path), { recursive: true });
    const temp = `${path}.${process.pid}.${Date.now()}.tmp`;
    await writeFile(temp, `${JSON.stringify(doc)}\n`, { mode: 0o600 });
    await rename(temp, path);
  }
  async function apiStatus() {
    const { config } = await readConfig();
    const resolved = resolveCallEngines(config, await references());
    const settings = gptLiveApiSettings(config);
    const state = resolved.engines.gpt_live_api;
    const used = await usage();
    const status = { auth: 'api', model: settings.model, voice: settings.voice, enabled: state.enabled,
      selected: resolved.mode === 'gpt_live_api', daily_limit: settings.dailyCalls, used_today: used.calls };
    if (!state.enabled) return { ...status, available: false, reason: state.reasonJa ?? state.reason };
    if (resolved.mode !== 'gpt_live_api') return { ...status, available: false, reason: '社員電話の設定でGPT Live（API）が選ばれていません' };
    if (used.calls >= settings.dailyCalls) return { ...status, available: false, reason: `本日のGPT Live（API）通話上限（${settings.dailyCalls}回）に達しました` };
    return { ...status, available: true, reason: null };
  }
  const profileOf = (req) => {
    const raw = new URL(req.url, 'http://bridge.invalid').searchParams.get('profile');
    if (raw == null || raw === '') return null;
    if (!raw.startsWith('laa-') || !LOCAL_SLOTS.has(raw.slice(4))) throw badRequest('payload_invalid', 'profile must be an approved staff profile');
    return raw;
  };
  return [{
    method: 'GET', path: '/v1/calls/engine', auth: true, scope: 'sessions:read',
    handler: async () => ({ status: 200, data: await read() }),
  }, {
    method: 'PUT', path: '/v1/calls/engine', auth: true, scope: 'sessions:write', idempotent: false, bodyLimit: 256,
    async handler({ rawBody }) {
      let body;
      try { body = JSON.parse(rawBody.toString('utf8')); } catch { body = null; }
      if (!body || typeof body !== 'object' || Array.isArray(body) || Object.keys(body).some((k) => k !== 'mode')
          || !CALL_MODES.includes(body.mode)) throw badRequest('payload_invalid', 'Expected {"mode":"local_live"|"gpt_live_api"}');
      if (body.mode === 'gpt_live_api') {
        const current = await read();
        const state = current.engines.gpt_live_api;
        if (!state.enabled) throw conflict('engine_unavailable', state.reasonJa ?? state.reason ?? 'GPT Live（API）は使えません');
      }
      await writeMode(body.mode);
      return { status: 200, data: await read() };
    },
  }, {
    // GPTLiveClient-compatible readiness: the subscription path is never used
    // for staff calls through the Bridge; only `api` can be available.
    method: 'GET', path: '/v1/calls/gpt-live/status', auth: true, scope: 'sessions:read',
    async handler({ req }) {
      profileOf(req);
      const api = await apiStatus();
      return { status: 200, data: { ok: true, auth: 'subscription', available: false,
        reason: 'LAA staff calls use GPT Live on the API key only', model: api.model, voice: api.voice, api } };
    },
  }, {
    method: 'POST', path: '/v1/calls/gpt-live/session', auth: true, scope: 'sessions:write', idempotent: false,
    bodyLimit: 700 * 1024,
    async handler({ req, rawBody }) {
      const profile = profileOf(req);
      let body;
      try { body = JSON.parse(rawBody.toString('utf8')); } catch { body = null; }
      const request = cleanSessionRequest(body);
      const api = await apiStatus();
      if (!api.available) throw new BridgeError(403, 'gpt_live_api_unavailable', `${api.reason} No other voice path was used.`);
      const { config } = await readConfig();
      const settings = gptLiveApiSettings(config);
      const voice = request.voice ?? settings.voice;
      let instructions = settings.instructions;
      if (request.briefing) instructions = instructions ? `${instructions}\n\n${request.briefing}` : request.briefing;
      if (!request.callOpening && request.greeting == null) {
        instructions = instructions ? `${instructions}\n\n${GPT_LIVE_WAIT_FOR_USER}` : GPT_LIVE_WAIT_FOR_USER;
      }
      const session = { model: settings.model, instructions, audio: { output: { voice } }, delegation: { type: 'client' } };
      if (request.history) session.input = request.history;
      // Counted before the exchange so a crash mid-exchange never under-counts a billed call.
      const used = await usage();
      await recordUsage({ day: used.day, calls: used.calls + 1 });
      log?.({ level: 'info', event: 'gpt_live_api_session_requested', profile, model: settings.model });
      const answer = await exchangeOnce({ sdp: request.sdp, session });
      if (!answer.ok) {
        // Nothing billed when OpenAI refused before answering 2xx: give the slot back.
        if (!answer.answered) await recordUsage({ day: used.day, calls: used.calls });
        const mapped = classifyGptLiveApiFailure(answer);
        log?.({ level: 'warn', event: 'gpt_live_api_session_failed', status: answer.status ?? null, code: answer.code, reasonCode: mapped.reasonCode, bridgeCode: mapped.code });
        throw new BridgeError(mapped.status, mapped.code, mapped.message, { retryable: mapped.retryable, details: mapped.details });
      }
      return { status: 200, data: { ok: true, auth: 'api', session: { id: answer.sessionId },
        transport: { type: 'webrtc', sdp: answer.sdp }, source: 'bridge', model: settings.model, voice,
        briefing_applied: Boolean(request.briefing), greeting_applied: false } };
    },
  }];
}

const GPT_LIVE_WAIT_FOR_USER = 'Opening policy: do not speak first. When the call starts, stay silent until the user '
  + 'speaks, then answer what they said. This applies whatever the persona above says.';
const MAX_HISTORY_ITEMS = 40;
const MAX_BRIEFING_CHARS = 64 * 1024;

function cleanSessionRequest(body) {
  const invalid = (message) => badRequest('payload_invalid', message);
  if (!body || typeof body !== 'object' || Array.isArray(body)) throw invalid('Request body must be a JSON object');
  if (body.billing !== 'api') throw invalid('billing must be api: staff calls through the Bridge never use the subscription');
  if (typeof body.sdp !== 'string' || !body.sdp.startsWith('v=0') || body.sdp.length > 64 * 1024) throw invalid('sdp must be a WebRTC SDP offer');
  let history = null;
  if (body.history != null) {
    if (!Array.isArray(body.history) || !body.history.every((item) => item && typeof item === 'object' && !Array.isArray(item))) throw invalid('history must be a list of conversation items');
    history = body.history.slice(-MAX_HISTORY_ITEMS);
    if (!history.length) history = null;
  }
  let voice = null;
  if (body.voice != null && body.voice !== '') {
    if (typeof body.voice !== 'string' || !/^[a-z][a-z0-9_-]{0,31}$/.test(body.voice.trim().toLowerCase())) throw invalid('voice must be a voice name such as marin');
    voice = body.voice.trim().toLowerCase();
  }
  let briefing = null;
  if (body.briefing != null) {
    if (typeof body.briefing !== 'string' || body.briefing.length > MAX_BRIEFING_CHARS) throw invalid('briefing must be text within the limit');
    briefing = body.briefing.trim() || null;
  }
  let greeting = null;
  if (body.greeting != null) {
    if (typeof body.greeting !== 'string' || body.greeting.length > 800) throw invalid('greeting must be short text');
    greeting = body.greeting;
  }
  if (body.call_opening != null && typeof body.call_opening !== 'boolean') throw invalid('call_opening must be true or false');
  return { sdp: body.sdp, history, voice, briefing, greeting, callOpening: body.call_opening === true };
}

// One OpenAI exchange in a child that alone receives the key from 1Password.
// Python, not node: node rewrites its process title, after which macOS
// `pgrep -fl` prints the environment as arguments (op-run-batch.sh note).
export function runGptLiveApiExchange({ sdp, session }, {
  opRunBatch = OP_RUN_BATCH, template = defaultOpenAIEnvFile(), script = EXCHANGE_SCRIPT, timeoutMs = 40_000,
} = {}) {
  return new Promise((resolve) => {
    let child;
    try {
      child = spawn(opRunBatch, [template, '/usr/bin/python3', script], { stdio: ['pipe', 'pipe', 'ignore'] });
    } catch {
      resolve({ ok: false, answered: false, code: 'spawn_failed', message: 'GPT Live（API）を開始できませんでした。' });
      return;
    }
    let out = '';
    const timer = setTimeout(() => child.kill('SIGKILL'), timeoutMs);
    child.stdout.on('data', (chunk) => { if (out.length < 256 * 1024) out += chunk; });
    child.on('error', () => {});
    child.on('close', () => {
      clearTimeout(timer);
      let parsed = null;
      try { parsed = JSON.parse(out.trim().split('\n').pop() || 'null'); } catch { parsed = null; }
      if (!parsed || typeof parsed !== 'object') {
        resolve({ ok: false, answered: false, code: 'exchange_failed', message: 'GPT Live（API）の接続に失敗しました。' });
        return;
      }
      resolve(parsed);
    });
    // A child that exits before reading its input breaks the pipe (EPIPE); 'close' reports the failure.
    child.stdin.on('error', () => {});
    child.stdin.end(JSON.stringify({ sdp, session }));
  });
}
