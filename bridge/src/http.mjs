// HTTP surface of the LAA Bridge (BRIDGE.md sections 3 and 9).
//
// Envelope:  {"data":...,"requestId":"..."} / {"error":{"code","message","retryable"},"requestId"}
// Codes:     400 invalid, 401 unauthenticated/revoked, 403 scope, 404 outside
//            range, 409 idempotency conflict, 429 throttled, 503 dependency down.
//
// The listener is loopback-only; reachability is Tailscale Serve's job and is
// deliberately not treated as authentication.

import { createServer } from 'node:http';
import { randomBytes } from 'node:crypto';
import { gzip } from 'node:zlib';
import {
  BODY_LIMIT_BYTES,
  IDEMPOTENCY_INFLIGHT_GRACE_MS,
  STUDIO_SCOPES,
  VERSION,
  testEndpointsEnabled,
} from './config.mjs';
import {
  authenticate,
  hasScope,
  hashPairingCode,
  hashToken,
  newDevice,
  normalizePairingCode,
  randomDeviceId,
  randomToken,
} from './auth.mjs';
import { IDEMPOTENCY_KEY_PATTERN, complete, release, requestFingerprint, reserve } from './idempotency.mjs';
import { WORK_ORIGIN_KEY_PATH, workOriginKey } from './sessions/work-origin.mjs';
import { createGoogleDrive } from './drive/google.mjs';
import { driveRoutes } from './routes/drive.mjs';
import { BridgeError, badRequest } from './errors.mjs';
import { businessRoutes } from './routes/index.mjs';
import { LANE_HEADER, laneEnabled, laneMissing, validateLane } from './lane/guard.mjs';
import { laneAdapters, refusedLaneEdge } from './lane/adapters.mjs';
import { resolvePort } from './config.mjs';
import { readSupervisorStatus } from './supervisor-status.mjs';

// JSON responses at least this large go gzip-compressed to a client that
// accepts it (URLSession, fetch). Level 5 keeps a 1 MB list under ~10 ms.
export const GZIP_MIN_BYTES = 1024;
const GZIP_LEVEL = 5;

function parseQuality(params) {
  const qParam = params.map((p) => p.trim()).find((p) => p.startsWith('q='));
  if (qParam === undefined) return 1;
  const raw = qParam.slice(2).trim();
  if (!/^(?:0(?:\.\d{0,3})?|1(?:\.0{0,3})?)$/.test(raw)) return Number.NaN;
  return Number(raw);
}

export function acceptsGzip(req) {
  const header = req?.headers?.['accept-encoding'];
  if (typeof header !== 'string' || !header.trim()) return false;
  let explicitQ = null;
  let wildcardQ = null;
  for (const part of header.split(',')) {
    const [rawName, ...params] = part.split(';');
    const name = rawName.trim().toLowerCase();
    if (!name) continue;
    const q = parseQuality(params);
    if (Number.isNaN(q)) continue;
    if (name === 'gzip' || name === 'x-gzip') {
      explicitQ = explicitQ === null ? q : Math.max(explicitQ, q);
    } else if (name === '*') {
      wildcardQ = wildcardQ === null ? q : Math.max(wildcardQ, q);
    }
  }
  if (explicitQ !== null) return explicitQ > 0;
  return wildcardQ !== null && wildcardQ > 0;
}

function mergeVaryAcceptEncoding(headers = {}) {
  const existingKey = Object.keys(headers).find((k) => k.toLowerCase() === 'vary');
  const existing = existingKey ? String(headers[existingKey] ?? '').trim() : '';
  if (!existing) return { ...headers, vary: 'accept-encoding' };
  const tokens = existing.split(',').map((t) => t.trim().toLowerCase()).filter(Boolean);
  if (tokens.includes('*') || tokens.includes('accept-encoding')) return headers;
  const merged = { ...headers };
  if (existingKey !== 'vary') delete merged[existingKey];
  merged.vary = `${existing}, accept-encoding`;
  return merged;
}

export { BridgeError };

const LOOPBACK_ORIGIN = /^https?:\/\/(127\.0\.0\.1|localhost|\[::1\])(:\d+)?$/;
const ENROLL_FAILURE_WINDOW_MS = 60 * 1000;
const ENROLL_FAILURE_LIMIT = 10;

// An unexpected error may carry the request text (a JSON parse message quotes
// its input) or a filesystem path. The operator log keeps the error class and
// a known system code only: enough to trace a fault, nothing that identifies
// the user's words or the Mac's layout.
const ERROR_NAMES = new Set([
  'Error', 'TypeError', 'RangeError', 'SyntaxError', 'ReferenceError', 'URIError',
  'EvalError', 'AggregateError', 'StateError', 'BridgeError',
]);

// Node's own system codes. Anything else is dropped: a custom error's `code`
// is just another string the thrower controls and may carry user text.
const ERROR_CODES = new Set([
  'ENOENT', 'EACCES', 'EPERM', 'ECONNREFUSED', 'ECONNRESET', 'ETIMEDOUT', 'EIO',
  'ENOSPC', 'EMFILE', 'ENFILE', 'EPIPE', 'EAGAIN', 'ENOTDIR', 'EISDIR', 'ELOOP',
  'ENAMETOOLONG', 'EADDRINUSE', 'EHOSTUNREACH', 'ENETUNREACH',
]);

export function errorForLog(err) {
  const name = ERROR_NAMES.has(err?.name) ? err.name : 'Error';
  const entry = { error: name };
  if (ERROR_CODES.has(err?.code)) entry.code = err.code;
  return entry;
}

// Consume rejected upload bytes without buffering so a client still writing can
// receive the HTTP error. Bound both time and traffic from a dishonest peer.
function drainRejectedUpload(req, { timeoutMs, maxBytes }) {
  if (req.readableEnded) return Promise.resolve('complete');
  if (req.destroyed) return Promise.resolve('closed');
  return new Promise((resolve) => {
    let bytes = 0, done = false;
    const finish = (ok) => {
      if (done) return;
      done = true; clearTimeout(timer);
      req.off('data', onData); req.off('end', onEnd); req.off('error', onClose); req.off('aborted', onClose);
      resolve(ok);
    };
    const onEnd = () => finish('complete');
    const onClose = () => finish('closed');
    const onLimit = () => { req.pause(); finish('limit'); };
    const onData = (chunk) => { bytes += chunk.length; if (bytes > maxBytes) onLimit(); };
    const timer = setTimeout(onLimit, timeoutMs);
    timer.unref();
    req.on('data', onData); req.once('end', onEnd); req.once('error', onClose); req.once('aborted', onClose);
    req.resume();
  });
}

// A rejected request still occupies a connection while it drains. Bound those
// connections separately from the slots used by valid uploads.
export function createRejectedUploadDrainer({ timeoutMs = 5 * 60_000, maxBytes = 32 * 1024 * 1024, maxConcurrent = 4 } = {}) {
  let draining = 0;
  return async (req) => {
    if (req.readableEnded) return 'complete';
    if (req.destroyed) return 'closed';
    if (draining >= maxConcurrent) { req.pause(); return 'limit'; }
    draining += 1;
    try { return await drainRejectedUpload(req, { timeoutMs, maxBytes }); }
    finally { draining -= 1; }
  };
}

function parseJsonBody(raw) {
  if (raw.length === 0) return undefined;
  try {
    return JSON.parse(raw.toString('utf8'));
  } catch {
    throw badRequest('payload_invalid', 'request body is not valid JSON');
  }
}

function requireObject(payload) {
  if (payload === undefined) return {};
  if (payload === null || typeof payload !== 'object' || Array.isArray(payload)) {
    throw badRequest('payload_invalid', 'request body must be a JSON object');
  }
  return payload;
}

export function createBridge({
  store,
  version = VERSION,
  testEndpoints = testEndpointsEnabled(),
  allowedOrigins = [],
  drive = undefined,
  now = () => Date.now(),
  log = defaultLog(),
  routeOptions = {},
  rejectedUploadDrainer = createRejectedUploadDrainer(),
} = {}) {
  const lane = laneEnabled() ? validateLane(process.env, { stateDir: store.dir, port: resolvePort() }) : null;
  if (lane) routeOptions = laneAdapters(lane, store, now);
  const startedAt = now();
  const enrollFailures = [];
  const cleanup = [];

  function sendJson(res, status, body, requestId, headers = {}) {
    // A cancelled request may finish after the socket is gone; writing then
    // would throw inside the error path.
    if (res.writableEnded || res.destroyed) return;
    const payload = `${JSON.stringify(body)}\n`;
    const byteLength = Buffer.byteLength(payload);
    const base = mergeVaryAcceptEncoding({
      'content-type': 'application/json; charset=utf-8',
      'cache-control': 'no-store',
      'x-content-type-options': 'nosniff',
      'x-request-id': requestId,
      ...headers,
    });
    const plain = () => {
      if (res.writableEnded || res.destroyed) return;
      res.writeHead(status, { ...base, 'content-length': byteLength });
      res.end(payload);
    };
    if (!acceptsGzip(res.req) || byteLength < GZIP_MIN_BYTES) return plain();
    // Off the event loop: a list or a conversation page is hundreds of KB of
    // JSON, sent to the iPhone over cellular every few seconds.
    gzip(payload, { level: GZIP_LEVEL }, (error, compressed) => {
      if (error) return plain();
      if (res.writableEnded || res.destroyed) return;
      res.writeHead(status, {
        ...base,
        'content-encoding': 'gzip',
        'content-length': compressed.length,
      });
      res.end(compressed);
    });
  }

  function ok(res, status, data, requestId, headers = {}) {
    if (status === 304) {
      if (!res.writableEnded && !res.destroyed) {
        const responseHeaders = mergeVaryAcceptEncoding({
          'cache-control': 'no-store',
          'x-request-id': requestId,
          ...headers,
        });
        res.writeHead(status, responseHeaders);
        res.end();
      }
      return;
    }
    sendJson(res, status, { data, requestId }, requestId, headers);
  }

  function fail(res, requestId, error, headers = {}) {
    sendJson(
      res,
      error.status,
      {
        error: {
          code: error.code,
          message: error.message,
          retryable: error.retryable,
          ...(error.details === undefined ? {} : { details: error.details }),
        },
        requestId,
      },
      requestId,
      headers,
    );
  }

  async function readBody(req, limit = BODY_LIMIT_BYTES) {
    const chunks = [];
    let size = 0;
    for await (const chunk of req) {
      size += chunk.length;
      if (size > limit) {
        req.pause();
        if (limit !== BODY_LIMIT_BYTES) throw new BridgeError(413, 'payload_too_large', `request body exceeds ${limit} bytes`);
        throw badRequest('payload_too_large', `request body exceeds ${limit} bytes`);
      }
      chunks.push(chunk);
    }
    return Buffer.concat(chunks);
  }

  function checkOrigin(req) {
    const origin = req.headers.origin;
    if (!origin) return; // native clients send no Origin
    if (allowedOrigins.includes(origin) || LOOPBACK_ORIGIN.test(origin)) return;
    throw new BridgeError(403, 'origin_rejected', 'request origin is not allowed');
  }

  function recentEnrollFailures() {
    const t = now();
    while (enrollFailures.length > 0 && enrollFailures[0] < t - ENROLL_FAILURE_WINDOW_MS) {
      enrollFailures.shift();
    }
    return enrollFailures.length;
  }

  function noteEnrollFailure() {
    enrollFailures.push(now());
    if (recentEnrollFailures() >= ENROLL_FAILURE_LIMIT) {
      throw new BridgeError(429, 'rate_limited', 'too many failed pairing attempts', { retryable: true });
    }
  }

  // Last use per device, written at most once an hour per device (the store
  // parses the whole file on each call). Shown by `laa-bridge devices` so a
  // stale or leaked token can be spotted; never returned to clients.
  const LAST_USE_INTERVAL_MS = 3600 * 1000;
  const lastUseNoted = new Map();
  function noteDeviceUse(device) {
    const t = now();
    const stored = device.lastUsedAt ? Date.parse(device.lastUsedAt) : 0;
    if (t - (Number.isFinite(stored) ? stored : 0) <= LAST_USE_INTERVAL_MS) return;
    if (t - (lastUseNoted.get(device.id) ?? 0) <= LAST_USE_INTERVAL_MS) return;
    lastUseNoted.set(device.id, t);
    setImmediate(() => {
      try {
        store.mutate((state) => { if (state.devices[device.id]) state.devices[device.id].lastUsedAt = new Date(t).toISOString(); }, { fsync: 'async' });
      } catch (err) {
        log?.({ level: 'warn', event: 'device_last_use_failed', ...errorForLog(err) });
      }
    });
  }

  // --- handlers: return {status, data}; the pipeline owns the envelope -------

  function health() {
    return { status: 200, data: { version, uptimeSeconds: Math.floor((now() - startedAt) / 1000), ...(lane ? { lane: lane.id } : {}) } };
  }

  async function status() {
    const supervisor = await readSupervisorStatus(routeOptions.supervisorFile, now);
    return { status: 200, data: { ...health().data, supervisor } };
  }

  function enroll({ rawBody }) {
    // The window is checked before any code is evaluated: once it is full, a
    // correct code is refused too, so guessing gains nothing (BUS-567 F1).
    if (recentEnrollFailures() >= ENROLL_FAILURE_LIMIT) {
      throw new BridgeError(429, 'rate_limited', 'too many failed pairing attempts', { retryable: true });
    }
    const payload = requireObject(parseJsonBody(rawBody));
    const code = normalizePairingCode(payload.code);
    if (!code) {
      noteEnrollFailure();
      throw badRequest('payload_invalid', 'code must be an 8-character pairing code');
    }
    const name = typeof payload.name === 'string' ? payload.name.trim() : '';
    if (name.length === 0 || name.length > 64) {
      throw badRequest('payload_invalid', 'name must be 1-64 characters');
    }
    const platform = payload.platform === undefined ? null : String(payload.platform).slice(0, 32);
    const codeHash = hashPairingCode(code);
    const t = now();

    const result = store.mutate((state) => {
      const pairing = state.pairings[codeHash];
      if (!pairing) return { error: new BridgeError(401, 'pairing_code_invalid', 'pairing code is not valid') };
      if (pairing.usedAt) return { error: new BridgeError(401, 'pairing_code_used', 'pairing code has already been used') };
      if (pairing.expiresAt < t) return { error: new BridgeError(401, 'pairing_code_expired', 'pairing code has expired') };

      const token = randomToken();
      // Pairing codes issued by older versions must not bypass the explicit grant.
      const scopes = pairing.scopes.filter((scope) => !STUDIO_SCOPES.includes(scope));
      const device = newDevice({ id: randomDeviceId(), name, scopes, platform, now: t });
      device.tokenHash = hashToken(token);
      state.devices[device.id] = device;
      pairing.usedAt = t;
      pairing.deviceId = device.id;
      return { device, token };
    });

    if (result.error) {
      noteEnrollFailure();
      throw result.error;
    }
    // The plaintext token exists only in this response; state keeps its hash.
    return {
      status: 201,
      data: {
        deviceId: result.device.id,
        token: result.token,
        scopes: result.device.scopes,
        createdAt: result.device.createdAt,
      },
    };
  }

  function me({ device }) {
    return {
      status: 200,
      data: {
        deviceId: device.id,
        name: device.name,
        scopes: device.scopes,
        platform: device.platform,
        createdAt: device.createdAt,
        installedBuild: device.installedBuild ?? null,
      },
    };
  }

  // Exists only when LAA_BRIDGE_TEST_ENDPOINTS=1: the state-changing stand-in
  // that exercises the idempotency ledger until real business endpoints exist.
  function testEcho({ device, rawBody }) {
    const payload = parseJsonBody(rawBody);
    return {
      status: 201,
      data: {
        echo: payload ?? null,
        deviceId: device.id,
        mutationId: `mut_${randomBytes(6).toString('hex')}`,
      },
    };
  }

  const driveAdapter = lane ? null : (drive === undefined ? createGoogleDrive() : drive);
  if (!lane && drive === undefined && process.env.NODE_TEST_CONTEXT === undefined && typeof driveAdapter?.warmStreamTokens === 'function') {
    const warm = () => {
      driveAdapter.warmStreamTokens().catch(() => {});
    };
    const initialWarm = setTimeout(warm, 1500);
    initialWarm.unref();
    const keepFresh = setInterval(warm, 35 * 60_000);
    keepFresh.unref();
    cleanup.push(() => {
      clearTimeout(initialWarm);
      clearInterval(keepFresh);
    });
  }
  const ROUTES = [
    { method: 'GET', path: '/v1/health', auth: false, handler: health },
    { method: 'GET', path: '/v1/status', auth: true, scope: 'usage:read', handler: status },
    // The LAA Work engine reads this to check the Bridge's mark on the owner's messages.
    { method: 'GET', path: WORK_ORIGIN_KEY_PATH, auth: false, handler: () => ({ status: 200, data: workOriginKey() }) },
    { method: 'POST', path: '/v1/devices/enroll', auth: false, idempotent: false, handler: enroll },
    { method: 'GET', path: '/v1/me', auth: true, handler: me },
    { method: 'POST', path: '/v1/_test/echo', auth: true, scope: 'sessions:write', idempotent: true, testOnly: true, handler: testEcho },
    ...(lane ? [] : driveRoutes({ adapter: driveAdapter, now, log })),
    ...businessRoutes({ store, now, lane, options: { ...routeOptions, log, driveAdapter, onDeviceAuth: noteDeviceUse,
      sessions: { ...routeOptions.sessions, registerCleanup: (fn) => cleanup.push(fn) },
      calendar: { ...routeOptions.calendar, registerCleanup: (fn) => cleanup.push(fn) },
      usage: { ...routeOptions.usage, registerCleanup: (fn) => cleanup.push(fn) },
      tasks: { ...routeOptions.tasks, registerCleanup: (fn) => cleanup.push(fn) } } }),
  ];

  // --- request pipeline -----------------------------------------------------

  function matchesLane(req) {
    return lane ? req.headers[LANE_HEADER] === lane.id : req.headers[LANE_HEADER] === undefined;
  }

  async function handle(req, res, expectingBody = false) {
    const requestId = `req_${randomBytes(8).toString('hex')}`;
    if (lane) res.setHeader(LANE_HEADER, lane.id);
    if (!matchesLane(req)) {
      res.shouldKeepAlive = false;
      fail(res, requestId, new BridgeError(421, 'lane_mismatch', 'request belongs to a different lane'), { connection: 'close' });
      return;
    }
    if (expectingBody) res.writeContinue();
    const started = now();
    const url = new URL(req.url ?? '/', 'http://127.0.0.1');
    const pathname = url.pathname.length > 1 && url.pathname.endsWith('/')
      ? url.pathname.slice(0, -1)
      : url.pathname;
    let deviceId = null;
    let errorCode = null;
    let route = null;
    let reservation = null;
    let streamingUpload = false;
    // The status the handler decided on. res.statusCode stays Node's default 200
    // when the client closed the connection or when gzip() writes the head off
    // the event loop, so the log line must not read it back.
    let loggedStatus = null;
    let clientClosed = false;

    try {
      checkOrigin(req);
      const candidates = ROUTES.filter((route) => (route.pattern ? route.pattern.test(pathname) : route.path === pathname));
      const refused = lane && !candidates.some((candidate) => candidate.laneOnly === true) && refusedLaneEdge(pathname);
      if (refused) {
        res.shouldKeepAlive = false;
        throw laneMissing(refused);
      }

      if (candidates.length === 0) {
        throw new BridgeError(404, 'not_found', 'no such endpoint');
      }
      route = candidates.find((candidate) => candidate.method === req.method);
      if (!route) {
        throw new BridgeError(405, 'method_not_allowed', `${req.method} is not allowed on ${pathname}`);
      }
      if (route.testOnly && !testEndpoints) {
        // Hide test endpoints entirely in a normal deployment.
        throw new BridgeError(404, 'not_found', 'no such endpoint');
      }

      streamingUpload = route.streamBody === true;
      const bodylessGetHead = (req.method === 'GET' || req.method === 'HEAD')
        && req.headers['content-length'] === undefined
        && req.headers['transfer-encoding'] === undefined;
      const rawBody = (route.streamBody || bodylessGetHead)
        ? Buffer.alloc(0)
        : await readBody(req, route.bodyLimit ?? BODY_LIMIT_BYTES);
      if (route.streamBody) res.shouldKeepAlive = false;

      let device = null;
      if (route.auth) {
        const auth = authenticate(store.readView ? store.readView() : store.read(), req.headers.authorization);
        if (auth.reason === 'missing') throw new BridgeError(401, 'unauthenticated', 'Bearer token is required');
        if (auth.reason === 'invalid_token') throw new BridgeError(401, 'invalid_token', 'token is not recognised');
        if (auth.reason === 'token_revoked') throw new BridgeError(401, 'token_revoked', 'device has been revoked');
        device = auth.device;
        deviceId = device.id;
        noteDeviceUse(device);
        for (const scope of [route.scope, ...(route.additionalScopes ?? [])].filter(Boolean)) {
          if (!hasScope(device, scope)) throw new BridgeError(403, 'insufficient_scope', `device is missing scope ${scope}`);
        }
      }

      let idempotencyKey = null;
      if (route.idempotent) {
        idempotencyKey = req.headers['idempotency-key'];
        if (typeof idempotencyKey !== 'string' || idempotencyKey === '') {
          throw badRequest('idempotency_key_required', 'Idempotency-Key header is required');
        }
        if (!IDEMPOTENCY_KEY_PATTERN.test(idempotencyKey)) {
          throw badRequest('idempotency_key_invalid', 'Idempotency-Key must be 1-200 of A-Z a-z 0-9 . _ : -');
        }
        const fingerprint = requestFingerprint(req.method, pathname, rawBody);
        const outcome = store.mutate((state) => reserve(state, {
          deviceId: device.id,
          key: idempotencyKey,
          method: req.method,
          path: pathname,
          fingerprint,
          now: now(),
          inflightGraceMs: IDEMPOTENCY_INFLIGHT_GRACE_MS,
          resumeUnresolved: route.resumeUnresolved === true,
        }), { fsync: 'async' });

        if (outcome.action === 'conflict') {
          throw new BridgeError(409, 'idempotency_key_conflict', 'Idempotency-Key was used for a different request');
        }
        if (outcome.action === 'in_flight') {
          throw new BridgeError(409, 'idempotency_key_in_flight', 'the same Idempotency-Key is still executing', { retryable: true });
        }
        if (outcome.action === 'unresolved') {
          throw new BridgeError(409, 'idempotency_outcome_unknown', 'the earlier request never finished; reconcile before retrying');
        }
        if (outcome.action === 'replay') {
          const data = route.replay ? await route.replay({ rawBody, device, entry: outcome.entry }) : outcome.entry.response;
          loggedStatus = route.replayStatus ?? outcome.entry.httpStatus ?? 200;
          ok(res, route.replayStatus ?? outcome.entry.httpStatus ?? 200, data, requestId, {
            'idempotency-replayed': 'true',
          });
          return;
        }
        reservation = { deviceId: device.id, key: idempotencyKey, fingerprint, createdAt: outcome.entry.createdAt };
      }

      const params = route.pattern ? (route.pattern.exec(pathname) ?? []).slice(1) : [];
      const result = await route.handler({ req, res, requestId, device, rawBody, params });
      // A streaming handler (Drive content) writes its own bytes and returns nothing.
      if (!result) return;
      if (idempotencyKey) {
        store.mutate((state) => complete(state, {
          deviceId: device.id,
          key: idempotencyKey,
          httpStatus: result.status,
          response: result.idempotencyData ?? result.data,
          now: now(),
        }), { fsync: 'async' });
      }
      loggedStatus = result.status;
      ok(res, result.status, result.data, requestId, result.headers ?? {});
    } catch (err) {
      let error = err instanceof BridgeError
        ? err
        : new BridgeError(500, 'internal_error', 'unexpected server error');
      if (reservation && route?.releaseOnError?.(error)) {
        try {
          if (!store.mutate((state) => release(state, reservation), { fsync: 'async' })) throw new Error('reservation changed');
        } catch {
          error = new BridgeError(503, 'idempotency_release_failed', 'Unable to release the retry reservation');
        }
      }
      errorCode = error.code;
      loggedStatus = error.status;
      if (!(err instanceof BridgeError) && log) {
        log({ level: 'error', requestId, ...errorForLog(err) });
      }
      if (!res.headersSent && (res.destroyed || res.writableEnded)) clientClosed = true;
      if (!res.headersSent) {
        const drain = streamingUpload ? await rejectedUploadDrainer(req) : 'complete';
        if (drain === 'closed') clientClosed = true;
        if (drain === 'complete') fail(res, requestId, error);
        else if (drain === 'limit' && !req.destroyed) {
          // Deliver the original refusal before closing an oversized, slow or
          // excess stream. Never keep that connection alive for another request.
          res.shouldKeepAlive = false;
          fail(res, requestId, error, { connection: 'close' });
        }
      }
    } finally {
      if (log) {
        log({
          level: 'info',
          requestId,
          method: req.method,
          path: pathname.replace(/^(\/v1\/drive\/files\/)[^/]+/, '$1<item>'),
          status: loggedStatus ?? res.statusCode,
          ms: now() - started,
          deviceId,
          code: errorCode,
          ...(clientClosed ? { clientClosed: true } : {}),
        });
      }
    }
  }

  function dispatch(req, res, expectingBody = false) {
    handle(req, res, expectingBody).catch(() => {
      if (!res.headersSent) {
        res.writeHead(500, { 'content-type': 'application/json; charset=utf-8' });
        res.end('{"error":{"code":"internal_error","message":"unexpected server error","retryable":false}}');
      }
    });
  }
  const server = createServer(dispatch);
  // Do not let Node acknowledge an upload before checking its lane header.
  server.on('checkContinue', (req, res) => dispatch(req, res, true));
  server.on('checkExpectation', (req, res) => {
    if (!matchesLane(req)) return dispatch(req, res);
    if (lane) res.setHeader(LANE_HEADER, lane.id);
    res.writeHead(417, { connection: 'close' });
    res.end();
  });
  return {
    server,
    version,
    startedAt,
    listen({ port, host }) {
      if (lane && (host !== '127.0.0.1' || port !== resolvePort())) {
        throw new BridgeError(503, 'lane_config_unsafe', 'LAA_BRIDGE_PORT: must bind the validated lane loopback port');
      }
      return new Promise((resolvePromise, reject) => {
        this.server.once('error', reject);
        this.server.listen(port, host, () => {
          this.server.off('error', reject);
          resolvePromise(this.server.address());
        });
      });
    },
    close() {
      for (const fn of cleanup.splice(0)) fn();
      return new Promise((resolvePromise) => {
        this.server.closeAllConnections?.();
        this.server.close(() => resolvePromise());
      });
    },
  };
}

function defaultLog() {
  if (process.env.LAA_BRIDGE_QUIET === '1') return null;
  return (entry) => {
    process.stdout.write(`${JSON.stringify({ ts: new Date().toISOString(), ...entry })}\n`);
  };
}
