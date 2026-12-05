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
import { readFile, stat } from 'node:fs/promises';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { promisify } from 'node:util';
import { BridgeError, badRequest } from '../errors.mjs';

const execFileAsync = promisify(execFile);

const MAX_CONFIG_BYTES = 16 * 1024;
const DEFAULT_REALTIME_PORT = 18767;
const CLI_TIMEOUT_MS = 30_000;
const STOP_TIMEOUT_MS = 120_000;
const REALTIME_PROBE_TIMEOUT_MS = 800;
const CONNECT_FIELDS = new Set(['rotate', 'ttlMinutes']);
const HARU_TOKEN_RE = /^[a-f0-9]{32}\.[A-Za-z0-9_-]{43}$/;
const SAFE_MODEL_RE = /^[a-z0-9._-]{1,64}$/i;
const SAFE_REGION_RE = /^[a-z0-9_-]{1,16}$/i;

const defaultConfigFile = () => join(homedir(), '.config/laa/staff-call-engine.json');
const defaultCliPath = () => process.env.LAA_HARU_CLI || join(homedir(), '.local/bin/laa-colab-haru');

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

async function readHaruEnabled(configFile) {
  try {
    const info = await stat(configFile);
    if (!info.isFile() || info.size > MAX_CONFIG_BYTES) return false;
    const parsed = JSON.parse(await readFile(configFile, 'utf8'));
    return parsed !== null && typeof parsed === 'object' && !Array.isArray(parsed)
      && parsed.haru_live !== null && typeof parsed.haru_live === 'object'
      && parsed.haru_live.enabled === true;
  } catch {
    return false;
  }
}

async function runCliJson(cliPath, args, timeoutMs) {
  let stdout = '';
  try {
    const res = await execFileAsync(cliPath, args, {
      timeout: timeoutMs,
      maxBuffer: 2 * 1024 * 1024,
      env: {
        PATH: process.env.PATH || '/Users/laa/.local/bin:/opt/homebrew/bin:/usr/bin:/bin',
        HOME: process.env.HOME || homedir(),
        USER: process.env.USER || 'laa',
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
  cliPath = defaultCliPath(),
  realtimePort = DEFAULT_REALTIME_PORT,
} = {}) {
  return {
    async status() {
      const [cli, realtimeBridge] = await Promise.all([
        runCliJson(cliPath, ['status', '--json'], CLI_TIMEOUT_MS).catch(() => null),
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
          clientConnected: false,
          relayRegion: null,
          expiresAt: null,
          expiresInMs: 0,
          realtimeBridge,
          reason: 'runtime_unreachable',
        };
      }
      const st = cli.state && typeof cli.state === 'object' ? cli.state : {};
      const relay = cli.relay && typeof cli.relay === 'object' ? cli.relay : null;
      const stopped = !st.session || st.stopped === true;
      const originConnected = !stopped && cli.relay_http === 200 && relay?.ok === true && relay?.origin_connected === true;
      const expiresAtMs = Number(st.expires_at_ms || 0);
      const expiresAt = expiresAtMs > 0 ? new Date(expiresAtMs).toISOString() : null;
      const expiresInMs = typeof relay?.expires_in_ms === 'number'
        ? Math.max(0, Math.floor(relay.expires_in_ms))
        : (expiresAtMs > 0 ? Math.max(0, expiresAtMs - Date.now()) : 0);
      const model = typeof st.model === 'string' && SAFE_MODEL_RE.test(st.model) ? st.model : null;
      const gpu = typeof st.gpu === 'string' && SAFE_MODEL_RE.test(st.gpu) ? st.gpu : null;
      const voiceLang = st.voice_lang === 'ja' || st.voice_lang === 'en' ? st.voice_lang : null;
      const rawRegion = relay?.location_hint ?? st.relay_region ?? null;
      const relayRegion = typeof rawRegion === 'string' && SAFE_REGION_RE.test(rawRegion) ? rawRegion : null;
      let state = 'stopped';
      let reason = 'no_active_session';
      if (!stopped) {
        if (originConnected && expiresInMs > 0) {
          state = 'ready';
          reason = null;
        } else if (expiresInMs <= 0) {
          state = 'expired';
          reason = 'session_expired';
        } else {
          state = 'starting';
          reason = 'origin_not_connected';
        }
      }
      return {
        available: state === 'ready',
        state,
        model,
        gpu,
        voiceLang,
        originConnected,
        clientConnected: relay?.client_connected === true,
        relayRegion,
        expiresAt,
        expiresInMs,
        realtimeBridge,
        reason,
      };
    },

    async connectGrant({ rotate = true, ttlMinutes = 15 } = {}) {
      const args = ['client-grant', '--ttl-minutes', String(ttlMinutes), '--json'];
      if (rotate) args.splice(1, 0, '--rotate');
      return runCliJson(cliPath, args, CLI_TIMEOUT_MS);
    },

    async stop() {
      return runCliJson(cliPath, ['stop', '--json'], STOP_TIMEOUT_MS);
    },
  };
}

function validateConnectGrant(raw) {
  if (!raw || typeof raw !== 'object' || raw.ok !== true || raw.originConnected !== true) {
    throw new BridgeError(503, 'haru_unavailable', 'Haru voice runtime is not serving', { retryable: true });
  }
  let parsedUrl;
  try {
    parsedUrl = new URL(String(raw.webSocketUrl || ''));
  } catch {
    throw new BridgeError(503, 'haru_bad_grant', 'Haru runtime returned an invalid WebSocket URL', { retryable: false });
  }
  if (parsedUrl.protocol !== 'wss:' || parsedUrl.pathname !== '/v1/client' || parsedUrl.search !== '') {
    throw new BridgeError(503, 'haru_bad_grant', 'Haru runtime returned an invalid WebSocket URL', { retryable: false });
  }
  if (typeof raw.token !== 'string' || !HARU_TOKEN_RE.test(raw.token)) {
    throw new BridgeError(503, 'haru_bad_grant', 'Haru runtime returned an invalid session token', { retryable: false });
  }
  const expiresInMs = Number(raw.expiresInMs);
  if (typeof raw.expiresAt !== 'string' || !Number.isFinite(Date.parse(raw.expiresAt)) || !Number.isFinite(expiresInMs) || expiresInMs <= 0) {
    throw new BridgeError(503, 'haru_bad_grant', 'Haru runtime returned an expired connect grant', { retryable: false });
  }
  return {
    webSocketUrl: parsedUrl.toString(),
    protocol: typeof raw.protocol === 'string' && raw.protocol ? raw.protocol : 'laa-haru.v1',
    token: raw.token,
    rotated: raw.rotated === true,
    expiresAt: raw.expiresAt,
    expiresInMs: Math.floor(expiresInMs),
    model: typeof raw.model === 'string' && SAFE_MODEL_RE.test(raw.model) ? raw.model : null,
    gpu: typeof raw.gpu === 'string' && SAFE_MODEL_RE.test(raw.gpu) ? raw.gpu : null,
    voiceLang: raw.voiceLang === 'ja' || raw.voiceLang === 'en' ? raw.voiceLang : 'en',
    relayRegion: typeof raw.relayRegion === 'string' && SAFE_REGION_RE.test(raw.relayRegion) ? raw.relayRegion : null,
    framing: Array.isArray(raw.framing) ? raw.framing.filter((x) => typeof x === 'string') : ['opus-binary-v1', 'pcm16-binary-v1'],
    audioInputRate: Number.isSafeInteger(raw.audioInputRate) ? raw.audioInputRate : 16000,
    audioOutputRate: Number.isSafeInteger(raw.audioOutputRate) ? raw.audioOutputRate : 24000,
    nonConfidentialOnly: true,
    recordingDisabled: true,
  };
}

export function haruCallRoutes({
  file = process.env.LAA_STAFF_CALL_ENGINE_FILE,
  adapter = createHaruCliAdapter(),
  log = null,
} = {}) {
  const configFile = file || defaultConfigFile();

  return [
    {
      method: 'GET',
      path: '/v1/calls/haru/status',
      auth: true,
      scope: 'sessions:read',
      idempotent: false,
      async handler() {
        const [enabled, status] = await Promise.all([
          readHaruEnabled(configFile),
          adapter.status(),
        ]);
        const available = enabled && status?.available === true;
        return {
          status: 200,
          data: {
            available,
            enabled,
            state: status?.state ?? 'unavailable',
            model: status?.model ?? null,
            gpu: status?.gpu ?? null,
            voiceLang: status?.voiceLang ?? null,
            originConnected: status?.originConnected === true,
            clientConnected: status?.clientConnected === true,
            relayRegion: status?.relayRegion ?? null,
            expiresAt: status?.expiresAt ?? null,
            expiresInMs: typeof status?.expiresInMs === 'number' ? Math.max(0, Math.floor(status.expiresInMs)) : 0,
            realtimeBridge: status?.realtimeBridge ?? { ready: false, port: DEFAULT_REALTIME_PORT },
            nonConfidentialOnly: true,
            recordingDisabled: true,
            reason: !enabled ? 'haru_disabled' : (status?.reason ?? (available ? null : 'runtime_unavailable')),
          },
        };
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
        const ttlMinutes = body.ttlMinutes === undefined ? 15 : body.ttlMinutes;
        if (typeof rotate !== 'boolean') {
          throw badRequest('payload_invalid', 'rotate must be a boolean');
        }
        if (typeof ttlMinutes !== 'number' || !Number.isFinite(ttlMinutes) || ttlMinutes < 1 || ttlMinutes > 30) {
          throw badRequest('payload_invalid', 'ttlMinutes must be a number between 1 and 30');
        }
        const enabled = await readHaruEnabled(configFile);
        if (!enabled) {
          throw new BridgeError(503, 'haru_disabled', 'haru_live is not enabled in staff-call-engine.json', { retryable: false });
        }
        let rawGrant;
        try {
          rawGrant = await adapter.connectGrant({ rotate, ttlMinutes });
        } catch (err) {
          if (err instanceof BridgeError) throw err;
          log?.({ level: 'warn', event: 'haru_connect_grant_failed' });
          throw new BridgeError(503, 'haru_unavailable', 'Haru voice runtime is not available', { retryable: true });
        }
        const grant = validateConnectGrant(rawGrant);
        log?.({ level: 'info', event: 'haru_connect_grant_issued', model: grant.model, rotated: grant.rotated });
        return {
          status: 200,
          headers: { 'cache-control': 'no-store' },
          data: grant,
        };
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
        let result;
        try {
          result = await adapter.stop();
        } catch (err) {
          if (err instanceof BridgeError) throw err;
          log?.({ level: 'warn', event: 'haru_stop_failed' });
          throw new BridgeError(503, 'haru_stop_failed', 'failed to stop Haru voice runtime', { retryable: true });
        }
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
      },
    },
  ];
}
