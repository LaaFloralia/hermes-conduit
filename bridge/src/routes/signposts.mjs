// Telemetry signpost receiver (hq/harness/bench/perf/SCHEMA.md).
//
// Hortensia (`LAAPerfSignpost.swift`) and correlated latency probes POST batches
// of compact, payload-free signpost records to `POST /v1/signposts`. Each valid
// item is appended as one JSON line to `<stateDir>/signposts/<app>.jsonl` with
// owner-only permissions (0600) and synchronized UTC/JST Bridge receipt stamps.

import { chmodSync, existsSync, mkdirSync, appendFileSync } from 'node:fs';
import { join } from 'node:path';
import { BridgeError, badRequest } from '../errors.mjs';
import { hasScope } from '../auth.mjs';
import { parseObjectBody } from './state-file.mjs';

export const SIGNPOST_BODY_LIMIT_BYTES = 64 * 1024;
export const SIGNPOST_MAX_ITEMS = 64;
const ALLOWED_APPS = new Set(['hortensia', 'gazania', 'triteleia', 'astrantia', 'campanula']);
const ALLOWED_PLATFORMS = new Set(['macos', 'ios', 'web']);
const ALLOWED_OUTCOMES = new Set(['ok', 'error', 'cancelled']);
const SURFACE_RE = /^[a-z0-9][a-z0-9._-]{1,79}$/;
const CORR_ID_RE = /^[A-Za-z0-9._:-]{1,80}$/;
const DIGEST_RE = /^[0-9a-f]{8,64}$/;
const HOP_KEY_RE = /^[a-z0-9_]{1,40}$/;
const VOICE_SCOPES = new Set(['voice:polish', 'voice:transcribe']);

function formatUtc(ms) {
  return new Date(ms).toISOString();
}

function formatJst(ms) {
  const jst = new Date(ms + 9 * 3600 * 1000).toISOString();
  return `${jst.slice(0, -1)}+09:00`;
}

function validateItem(raw, index) {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
    throw badRequest('signpost_item_invalid', `items[${index}] must be an object`);
  }
  const { ts, app, surface, duration_ms: durationMs, platform, outcome, corr_id: corrId, session_digest: sessionDigest, hops } = raw;
  if (typeof ts !== 'string' || ts.length < 10 || ts.length > 40 || Number.isNaN(Date.parse(ts))) {
    throw badRequest('signpost_ts_invalid', `items[${index}].ts must be ISO-8601`);
  }
  if (typeof app !== 'string' || !ALLOWED_APPS.has(app)) {
    throw badRequest('signpost_app_invalid', `items[${index}].app is not supported`);
  }
  if (typeof surface !== 'string' || !SURFACE_RE.test(surface)) {
    throw badRequest('signpost_surface_invalid', `items[${index}].surface is invalid`);
  }
  if (typeof durationMs !== 'number' || !Number.isFinite(durationMs) || durationMs < 0) {
    throw badRequest('signpost_duration_invalid', `items[${index}].duration_ms must be >= 0`);
  }
  if (typeof platform !== 'string' || !ALLOWED_PLATFORMS.has(platform)) {
    throw badRequest('signpost_platform_invalid', `items[${index}].platform is invalid`);
  }
  if (typeof outcome !== 'string' || !ALLOWED_OUTCOMES.has(outcome)) {
    throw badRequest('signpost_outcome_invalid', `items[${index}].outcome is invalid`);
  }
  const clean = {
    ts,
    app,
    surface,
    duration_ms: Math.round(durationMs * 1000) / 1000,
    platform,
    outcome,
  };
  if (corrId !== undefined && corrId !== null) {
    if (typeof corrId !== 'string' || !CORR_ID_RE.test(corrId)) {
      throw badRequest('signpost_corr_id_invalid', `items[${index}].corr_id is invalid`);
    }
    clean.corr_id = corrId;
  }
  if (sessionDigest !== undefined && sessionDigest !== null) {
    if (typeof sessionDigest !== 'string' || !DIGEST_RE.test(sessionDigest)) {
      throw badRequest('signpost_session_digest_invalid', `items[${index}].session_digest is invalid`);
    }
    clean.session_digest = sessionDigest;
  }
  if (hops !== undefined && hops !== null) {
    if (typeof hops !== 'object' || Array.isArray(hops)) {
      throw badRequest('signpost_hops_invalid', `items[${index}].hops must be an object`);
    }
    const entries = Object.entries(hops);
    if (entries.length > 24) {
      throw badRequest('signpost_hops_invalid', `items[${index}].hops exceeds 24 entries`);
    }
    const cleanHops = {};
    for (const [k, v] of entries) {
      if (!HOP_KEY_RE.test(k) || typeof v !== 'number' || !Number.isFinite(v)) {
        throw badRequest('signpost_hops_invalid', `items[${index}].hops.${k} must be a finite number`);
      }
      cleanHops[k] = v;
    }
    clean.hops = cleanHops;
  }
  return clean;
}

export function signpostRoutes({ dir, now = () => Date.now() }) {
  const root = join(dir, 'signposts');

  function post({ device, requestId, rawBody }) {
    // Full writers keep the previous scope gate. A voice-only device may submit
    // campanula numeric signposts only; anything broader still needs sessions:write.
    const fullAccess = hasScope(device, 'sessions:write');
    const scopes = Array.isArray(device?.scopes) ? device.scopes : [];
    const voiceOnly = scopes.length > 0 && scopes.every((scope) => VOICE_SCOPES.has(scope));
    if (!fullAccess && !voiceOnly) {
      throw new BridgeError(403, 'insufficient_scope', 'device is missing scope sessions:write');
    }
    const body = parseObjectBody(rawBody);
    if (!Array.isArray(body.items) || body.items.length === 0 || body.items.length > SIGNPOST_MAX_ITEMS) {
      throw badRequest('signposts_items_invalid', `items must be an array of 1..${SIGNPOST_MAX_ITEMS} signpost records`);
    }
    // Refuse the whole voice-only batch before validation or any filesystem write.
    if (!fullAccess && body.items.some((item) => item?.app !== 'campanula')) {
      throw new BridgeError(403, 'insufficient_scope', 'voice-only devices may submit campanula signposts only');
    }
    const cleanItems = body.items.map((item, index) => validateItem(item, index));
    const recvMs = Math.trunc(now());
    const stamp = {
      bridge_recv_epoch_ms: recvMs,
      bridge_recv_utc: formatUtc(recvMs),
      bridge_recv_jst: formatJst(recvMs),
      device_id: device?.id ?? null,
      request_id: requestId ?? null,
    };
    const byApp = new Map();
    for (const clean of cleanItems) {
      const record = { ...clean, ...stamp };
      if (!byApp.has(clean.app)) byApp.set(clean.app, []);
      byApp.get(clean.app).push(JSON.stringify(record));
    }
    mkdirSync(root, { recursive: true, mode: 0o700 });
    chmodSync(root, 0o700);
    for (const [app, lines] of byApp.entries()) {
      const file = join(root, `${app}.jsonl`);
      const existed = existsSync(file);
      appendFileSync(file, `${lines.join('\n')}\n`, { encoding: 'utf8', mode: 0o600 });
      if (!existed) chmodSync(file, 0o600);
    }
    return { status: 200, data: { accepted: body.items.length } };
  }

  return [
    {
      method: 'POST',
      path: '/v1/signposts',
      auth: true,
      idempotent: false,
      bodyLimit: SIGNPOST_BODY_LIMIT_BYTES,
      handler: post,
    },
  ];
}
