import { BridgeError, badRequest } from '../errors.mjs';
import { LOCAL_SLOTS } from './calls.mjs';

const path = '/v1/calls/voice-settings';
const revision = /^v1:(empty|[0-9a-f]{16})$/;
const validRevision = value => typeof value === 'string' && revision.test(value);
const engines = { tts: ['irodori', 'qwen3'], stt: ['whisper', 'haas'] };
const states = ['active', 'pending', 'standby', 'overridden', 'fallback', 'unavailable'];
const reasons = new Set(['binary_missing', 'speech_binary_missing', 'model_not_installed', 'runtime_missing',
  'default_reference_missing', 'no_approved_staff_voices', 'unsupported_sample_rate', 'worker_timeout',
  'startup_timeout', 'startup_failed', 'worker_fatal', 'worker_eof', 'service_unreachable', 'env_override_active',
  'config_invalid', 'config_conflict', 'stt_inference_failed', 'active_call_pending']);
const reason = value => value == null ? null : reasons.has(value) ? value : 'unavailable';
const unavailable = () => new BridgeError(503, 'speech_unavailable', 'Local speech settings unavailable');

function update(rawBody) {
  const invalid = () => badRequest('payload_invalid', 'Expected a revision and supported speech engine');
  let body;
  try { body = JSON.parse(rawBody.toString('utf8')); } catch { throw invalid(); }
  if (!validRevision(body?.revision) || Object.keys(body).some(k => !['revision', 'tts', 'stt'].includes(k))
      || (!Object.hasOwn(body, 'tts') && !Object.hasOwn(body, 'stt'))) throw invalid();
  const patch = { expected_revision: body.revision, reject_if_overridden: true };
  for (const axis of ['tts', 'stt']) {
    if (!Object.hasOwn(body, axis)) continue;
    if (!engines[axis].includes(body[axis])) throw invalid();
    // Never opt the employee into a silent substitution. Do not rewrite the other axis.
    patch[axis] = { engine: body[axis], fallback: false };
  }
  return patch;
}

function channel(axis, raw) {
  const allowed = engines[axis];
  const known = id => allowed.includes(id) ? id : null;
  if (!known(raw?.configured_engine) || !states.includes(raw.state) || !Array.isArray(raw.capabilities)
      || ['effective_engine', 'next_call_engine', 'runtime_engine', 'active_call_engine']
        .some(key => raw[key] != null && !known(raw[key]))) throw unavailable();
  const capabilities = allowed.map(id => {
    const matches = raw.capabilities.filter(c => c?.id === id);
    if (matches.length !== 1 || matches[0].local_only !== true) throw unavailable();
    const c = matches[0];
    return { id, available: c.available === true, reason: reason(c.reason_code) };
  });
  return {
    saved: raw.configured_engine, effective: known(raw.effective_engine), next: known(raw.next_call_engine),
    runtime: known(raw.runtime_engine), active: known(raw.active_call_engine), state: raw.state,
    verified: axis === 'stt' && raw.runtime_verified === true && !!known(raw.runtime_engine),
    fallback: raw.fallback_active === true, override: raw.overridden_by_env === true,
    reason: reason(raw.unavailable_reason ?? raw.fallback_reason ?? raw.last_error), capabilities,
  };
}

// Project the local contract, not /health, a config file or a client-supplied URL.
export function projectStaffVoice(raw) {
  if (raw?.schema !== 'laa.staff-voice-settings.v1' || raw.scope !== 'staff_local_live'
      || raw.external_egress !== false || raw.live_service?.reachable !== true
      || !validRevision(raw.revision) || raw.config_status === 'invalid' || typeof raw.active_call !== 'boolean') throw unavailable();
  const slots = raw.voice_slots;
  const staff = [...LOCAL_SLOTS, 'monet-uncensored'];
  if (slots?.total !== staff.length || !Array.isArray(slots.missing) || slots.missing.length > staff.length
      || slots.missing.some(id => !staff.includes(id)) || slots.approved !== staff.length - new Set(slots.missing).size) throw unavailable();
  return {
    revision: raw.revision, activeCall: raw.active_call, ready: raw.live_service.ready === true,
    warning: Array.isArray(raw.warnings) && raw.warnings.some(w => w !== 'some_staff_voice_slots_unavailable'),
    missing: staff.filter(id => slots.missing.includes(id)),
    tts: channel('tts', raw.tts), stt: channel('stt', raw.stt),
  };
}

export function staffVoiceSettingsRoutes({ speechPort = 18765 } = {}) {
  const port = Number(speechPort);
  async function exchange(patch) {
    if (!Number.isInteger(port) || port < 1 || port > 65535) throw unavailable();
    try {
      const response = await fetch(`http://127.0.0.1:${port}/v1/settings`, {
        method: patch ? 'PATCH' : 'GET', redirect: 'error', signal: AbortSignal.timeout(5000),
        ...(patch ? { headers: { 'content-type': 'application/json' }, body: JSON.stringify(patch) } : {}),
      });
      const chunks = [];
      let size = 0;
      for await (const chunk of response.body) {
        size += chunk.length;
        if (size > 32768) throw unavailable();
        chunks.push(chunk);
      }
      const raw = JSON.parse(Buffer.concat(chunks).toString('utf8'));
      if (patch && response.status === 409) throw new BridgeError(409, 'config_conflict', 'Refresh speech settings');
      if (patch && response.status === 422) throw new BridgeError(422, 'engine_unavailable', 'Speech engine unavailable');
      if (!response.ok || (patch && raw?.ok !== true)) throw unavailable();
      const data = projectStaffVoice(patch ? raw.settings : raw);
      if (patch && ['tts', 'stt'].some(k => patch[k] && patch[k].engine !== data[k].saved)) {
        throw new BridgeError(409, 'config_conflict', 'Refresh speech settings');
      }
      return { status: 200, data };
    } catch (error) {
      if (error instanceof BridgeError) throw error;
      throw unavailable();
    }
  }
  return [
    { method: 'GET', path, auth: true, scope: 'sessions:read', handler: () => exchange() },
    { method: 'PATCH', path, auth: true, scope: 'sessions:write', idempotent: false, bodyLimit: 256,
      handler: ({ rawBody }) => exchange(update(rawBody)) },
  ];
}
