import { test } from 'node:test';
import assert from 'node:assert/strict';
import { chmodSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { homedir, tmpdir } from 'node:os';
import { join } from 'node:path';
import { startBridge } from './helpers.mjs';
import {
  ALWAYS_HARU_EXCLUDED_STAFF,
  buildCliPath,
  createHaruCliAdapter,
  enforceHaruExcludedStaff,
} from '../src/routes/calls-haru.mjs';
import { businessRoutes } from '../src/routes/index.mjs';
import { createStore } from '../src/store.mjs';

const VALID_TOKEN = `${'a'.repeat(32)}.${'B'.repeat(43)}`;

function callFiles(t) {
  const dir = mkdtempSync(join(tmpdir(), 'laa-calls-haru-test-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return { file: join(dir, 'staff-call-engine.json'), hermesEnvFile: join(dir, 'hermes-personal.env.tpl') };
}

function fakeAdapter({
  available = true,
  state = null,
  clientConnected = false,
  grantOverride = null,
  slotsOverride = null,
  startHandler = null,
} = {}) {
  const calls = [];
  return {
    calls,
    adapter: {
      async status() {
        calls.push('status');
        const resolvedState = state ?? (available ? 'ready' : 'stopped');
        return {
          available,
          state: resolvedState,
          model: available ? 'haru-122b' : null,
          gpu: available ? 'A100' : null,
          voiceLang: available ? 'ja' : null,
          originConnected: available,
          clientConnected,
          relayRegion: available ? 'apac' : null,
          expiresAt: available ? new Date(Date.now() + 900_000).toISOString() : null,
          expiresInMs: available ? 900_000 : 0,
          realtimeBridge: { ready: available, port: 18767 },
          voiceSlots: slotsOverride ?? [
            { staff: 'default', mode: 'synthetic', ready: true, durationSec: null, nonConfidentialAck: true, updatedAtUtc: null },
            { staff: 'monet', mode: 'synthetic', ready: true, durationSec: null, nonConfidentialAck: true, updatedAtUtc: null },
            { staff: 'cto', mode: 'custom_slot', ready: true, durationSec: 4.2, nonConfidentialAck: true, updatedAtUtc: '2026-12-05T12:00:00Z' },
          ],
          reason: available ? null : 'no_active_session',
        };
      },
      async connectGrant(opts) {
        calls.push(['connectGrant', opts]);
        if (grantOverride) return grantOverride;
        return {
          ok: true,
          webSocketUrl: 'wss://relay.example.test/v1/client',
          protocol: 'laa-haru.v1',
          token: VALID_TOKEN,
          rotated: opts.rotate,
          kicked: Boolean(opts.kick),
          expiresAt: new Date(Date.now() + 3_600_000).toISOString(),
          expiresInMs: 3_600_000,
          connectExpiresAt: new Date(Date.now() + opts.ttlMinutes * 60_000).toISOString(),
          connectExpiresInMs: opts.ttlMinutes * 60_000,
          model: 'haru-122b',
          gpu: 'A100',
          voiceLang: 'ja',
          relayRegion: 'apac',
          originConnected: true,
          framing: ['opus-binary-v1', 'pcm16-binary-v1'],
          audioInputRate: 16000,
          audioOutputRate: 24000,
          nonConfidentialOnly: true,
          recordingDisabled: true,
          voiceSlots: slotsOverride ?? [
            { staff: 'monet', mode: 'synthetic', ready: true },
            { staff: 'cto', mode: 'custom_slot', ready: true },
          ],
        };
      },
      async disconnect() {
        calls.push('disconnect');
        return { ok: true, active: true, rotated: true, kicked: true, originConnected: true };
      },
      async voiceSlots() {
        calls.push('voiceSlots');
        if (typeof slotsOverride === 'function') return slotsOverride();
        return {
          ok: true,
          defaultMode: 'synthetic',
          slots: slotsOverride ?? [
            { staff: 'default', mode: 'synthetic', ready: true, durationSec: null, nonConfidentialAck: true, updatedAtUtc: null },
            { staff: 'monet', mode: 'synthetic', ready: true, durationSec: null, nonConfidentialAck: true, updatedAtUtc: null },
            { staff: 'cto', mode: 'custom_slot', ready: true, durationSec: 4.2, nonConfidentialAck: true, updatedAtUtc: '2026-12-05T12:00:00Z' },
          ],
        };
      },
      async start() {
        calls.push('start');
        if (startHandler) return startHandler();
        return {
          ok: true,
          state: 'starting',
          detached: true,
          model: 'haru-122b',
          gpu: 'A100',
          voiceLang: 'ja',
          relayRegion: 'apac',
          startedAtUtc: '2026-12-06T00:00:00Z',
        };
      },
      async stop() {
        calls.push('stop');
        return {
          ok: true,
          teardown: {
            vm_stopped: true,
            remaining_haru_sessions: [],
            post_stop_client_status_http: 401,
            client_token_wiped: true,
          },
        };
      },
    },
  };
}

test('haru call routes enforce auth and scopes', async (t) => {
  const paths = callFiles(t);
  writeFileSync(paths.file, JSON.stringify({ haru_live: { enabled: true } }));
  const bridge = await startBridge({ calls: paths, haruCalls: { adapter: fakeAdapter().adapter } });
  t.after(() => bridge.close());

  assert.equal((await bridge.request('/v1/calls/haru/status')).status, 401);
  assert.equal((await bridge.request('/v1/calls/haru/status', { token: await bridge.token(['brain:read']) })).status, 403);
  assert.equal((await bridge.request('/v1/calls/haru/status', { token: await bridge.token(['sessions:read']) })).status, 200);

  assert.equal((await bridge.request('/v1/calls/haru/connect', { method: 'POST' })).status, 401);
  assert.equal((await bridge.request('/v1/calls/haru/connect', { method: 'POST', token: await bridge.token(['sessions:read']) })).status, 403);
  assert.equal((await bridge.request('/v1/calls/haru/start', { method: 'POST' })).status, 401);
  assert.equal((await bridge.request('/v1/calls/haru/start', { method: 'POST', token: await bridge.token(['sessions:read']) })).status, 403);
  assert.equal((await bridge.request('/v1/calls/haru/stop', { method: 'POST', token: await bridge.token(['sessions:read']) })).status, 403);
});

test('haru connect fails closed when haru_live is not enabled in staff-call-engine.json', async (t) => {
  const paths = callFiles(t);
  const fake = fakeAdapter({ available: true });
  const bridge = await startBridge({ calls: paths, haruCalls: { adapter: fake.adapter } });
  t.after(() => bridge.close());
  const token = await bridge.token(['sessions:read', 'sessions:write']);

  const statusRes = await bridge.request('/v1/calls/haru/status', { token });
  assert.equal(statusRes.status, 200);
  assert.equal(statusRes.body.data.enabled, false);
  assert.equal(statusRes.body.data.available, false);
  assert.equal(statusRes.body.data.reason, 'haru_disabled');
  assert.deepEqual(statusRes.body.data.excludedStaff, ['monet-uncensored']);

  const connectRes = await bridge.request('/v1/calls/haru/connect', { method: 'POST', token });
  assert.equal(connectRes.status, 503);
  assert.equal(connectRes.body.error.code, 'haru_disabled');
  assert.deepEqual(fake.calls, ['status']);
});

test('haru connect issues short-lived grant without logging token, validates payload, and stop tears down', async (t) => {
  const paths = callFiles(t);
  writeFileSync(paths.file, JSON.stringify({ order: ['haru_live', 'local_live'], haru_live: { enabled: true } }));
  const events = [];
  const fake = fakeAdapter({ available: true });
  const bridge = await startBridge({ calls: paths, haruCalls: { adapter: fake.adapter }, log: (e) => events.push(e) });
  t.after(() => bridge.close());
  const token = await bridge.token(['sessions:read', 'sessions:write']);

  // Engine selector picks haru_live when enabled & serving
  const engineRes = await bridge.request('/v1/calls/engine', { token });
  assert.equal(engineRes.status, 200);
  assert.equal(engineRes.body.data.engine, 'haru_live');
  assert.equal(engineRes.body.data.engines.haru_live.enabled, true);

  // Unknown fields and out-of-range TTL are rejected
  assert.equal((await bridge.request('/v1/calls/haru/connect', { method: 'POST', token, body: { secret: 'nope' } })).status, 400);
  assert.equal((await bridge.request('/v1/calls/haru/connect', { method: 'POST', token, body: { ttlMinutes: 90 } })).status, 400);

  // Valid connect grant
  const grantRes = await bridge.request('/v1/calls/haru/connect', {
    method: 'POST', token, body: { rotate: true, ttlMinutes: 10 },
  });
  assert.equal(grantRes.status, 200);
  assert.equal(grantRes.headers.get('cache-control'), 'no-store');
  assert.equal(grantRes.body.data.webSocketUrl, 'wss://relay.example.test/v1/client');
  assert.equal(grantRes.body.data.token, VALID_TOKEN);
  assert.equal(grantRes.body.data.rotated, true);
  assert.equal(grantRes.body.data.nonConfidentialOnly, true);
  assert.equal(grantRes.body.data.recordingDisabled, true);
  // Token must never appear in any Bridge log event
  assert.doesNotMatch(JSON.stringify(events), new RegExp(VALID_TOKEN.slice(33)));

  // Stop endpoint tears down and reports readback verification
  const stopRes = await bridge.request('/v1/calls/haru/stop', { method: 'POST', token });
  assert.equal(stopRes.status, 200);
  assert.deepEqual(stopRes.body.data, {
    stopped: true,
    vmStopped: true,
    remainingSessions: 0,
    postStopClientHttp: 401,
    clientTokenWiped: true,
  });
});

test('haru_live falls back to local_live when runtime is offline and rejects malformed grants', async (t) => {
  const paths = callFiles(t);
  writeFileSync(paths.file, JSON.stringify({ order: ['haru_live', 'local_live'], haru_live: { enabled: true } }));
  const offline = fakeAdapter({ available: false });
  const offlineBridge = await startBridge({ calls: paths, haruCalls: { adapter: offline.adapter } });
  t.after(() => offlineBridge.close());
  const offlineToken = await offlineBridge.token(['sessions:read', 'sessions:write']);

  const engineRes = await offlineBridge.request('/v1/calls/engine', { token: offlineToken });
  assert.equal(engineRes.status, 200);
  assert.equal(engineRes.body.data.engine, 'local_live');
  assert.equal(engineRes.body.data.engines.haru_live.enabled, false);
  assert.equal(engineRes.body.data.engines.haru_live.code, 'runtime_unavailable');

  // Offline runtime fails closed before requesting a connect grant
  const offlineGrantRes = await offlineBridge.request('/v1/calls/haru/connect', { method: 'POST', token: offlineToken });
  assert.equal(offlineGrantRes.status, 503);
  assert.equal(offlineGrantRes.body.error.code, 'haru_unavailable');
  assert.equal(offline.calls.some((c) => Array.isArray(c) && c[0] === 'connectGrant'), false);

  // Online runtime returning an insecure non-wss or query-string URL grant is rejected fail-closed
  const badGrant = fakeAdapter({
    available: true,
    grantOverride: { ok: true, originConnected: true, webSocketUrl: 'http://insecure.example/v1/client?tok=leak', token: VALID_TOKEN, expiresAt: new Date(Date.now() + 60_000).toISOString(), expiresInMs: 60_000 },
  });
  const bridge = await startBridge({ calls: paths, haruCalls: { adapter: badGrant.adapter } });
  t.after(() => bridge.close());
  const token = await bridge.token(['sessions:read', 'sessions:write']);

  const grantRes = await bridge.request('/v1/calls/haru/connect', { method: 'POST', token });
  assert.equal(grantRes.status, 503);
  assert.equal(grantRes.body.error.code, 'haru_bad_grant');
});

test('haru connect enforces busy guard (409), host pinning, voice slots, and client-only disconnect', async (t) => {
  const paths = callFiles(t);
  writeFileSync(paths.file, JSON.stringify({
    order: ['haru_live', 'local_live'],
    haru_live: { enabled: true, promoted: false, relayHosts: ['relay.example.test'] },
  }));
  const busy = fakeAdapter({ available: true, clientConnected: true });
  const bridge = await startBridge({ calls: paths, haruCalls: { adapter: busy.adapter } });
  t.after(() => bridge.close());
  const readToken = await bridge.token(['sessions:read']);
  const writeToken = await bridge.token(['sessions:read', 'sessions:write']);

  // Engine response surfaces promoted + pinned relayHosts
  const engineRes = await bridge.request('/v1/calls/engine', { token: readToken });
  assert.equal(engineRes.status, 200);
  assert.equal(engineRes.body.data.engines.haru_live.promoted, false);
  assert.deepEqual(engineRes.body.data.engines.haru_live.relayHosts, ['relay.example.test']);

  // Busy client returns 409 without rotating when takeover is omitted/false (B5)
  const busyRes = await bridge.request('/v1/calls/haru/connect', { method: 'POST', token: writeToken, body: { voiceSlot: 'monet' } });
  assert.equal(busyRes.status, 409);
  assert.equal(busyRes.body.error.code, 'haru_busy');
  assert.equal(busy.calls.some((c) => Array.isArray(c) && c[0] === 'connectGrant'), false);

  // Unknown / unreachable status fails closed with 503 haru_unavailable without rotating when takeover is false
  const unreachableAdapter = fakeAdapter({ available: true });
  unreachableAdapter.adapter.status = async () => ({ ok: false, available: false, clientConnected: false, reason: 'runtime_unreachable' });
  const unreachableBridge = await startBridge({ calls: paths, haruCalls: { adapter: unreachableAdapter.adapter } });
  t.after(() => unreachableBridge.close());
  const unreachableTok = await unreachableBridge.token(['sessions:read', 'sessions:write']);
  const unreachableRes = await unreachableBridge.request('/v1/calls/haru/connect', { method: 'POST', token: unreachableTok, body: { voiceSlot: 'cto' } });
  assert.equal(unreachableRes.status, 503);
  assert.equal(unreachableRes.body.error.code, 'haru_unavailable');
  assert.equal(unreachableAdapter.calls.some((c) => Array.isArray(c) && c[0] === 'connectGrant'), false);

  // Unknown relay occupancy (relayOccupancyKnown=false or clientConnected=null) fails closed with 503 haru_unavailable
  const unknownRelayAdapter = fakeAdapter({ available: false, clientConnected: null });
  unknownRelayAdapter.adapter.status = async () => ({
    ok: true, available: false, state: 'unavailable', clientConnected: null, relayOccupancyKnown: false, reason: 'relay_unreachable',
  });
  const unknownRelayBridge = await startBridge({ calls: paths, haruCalls: { adapter: unknownRelayAdapter.adapter } });
  t.after(() => unknownRelayBridge.close());
  const unknownRelayTok = await unknownRelayBridge.token(['sessions:read', 'sessions:write']);
  const unknownRelayRes = await unknownRelayBridge.request('/v1/calls/haru/connect', { method: 'POST', token: unknownRelayTok, body: { voiceSlot: 'cto' } });
  assert.equal(unknownRelayRes.status, 503);
  assert.equal(unknownRelayRes.body.error.code, 'haru_unavailable');
  assert.equal(unknownRelayAdapter.calls.some((c) => Array.isArray(c) && c[0] === 'connectGrant'), false);

  // Stale disconnect with mismatched expectedToken does not revoke a newer issued grant
  const takeTokRes = await bridge.request('/v1/calls/haru/connect', {
    method: 'POST', token: writeToken, body: { takeover: true, voiceSlot: 'cto' },
  });
  assert.equal(takeTokRes.status, 200);
  const discCallsBefore = busy.calls.filter((c) => c === 'disconnect').length;
  const staleDisc = await bridge.request('/v1/calls/haru/disconnect', {
    method: 'POST', token: writeToken, body: { expectedToken: '00000000000000000000000000000000.stale00000000000000000000000000000000000000' },
  });
  assert.equal(staleDisc.status, 200);
  assert.equal(staleDisc.body.data.staleIgnored, true);
  assert.equal(busy.calls.filter((c) => c === 'disconnect').length, discCallsBefore);

  // Fresh Bridge with unknown grant ownership (lastIssuedGrantTokenHash=null) fails closed on conditional disconnect
  const freshAdapter = fakeAdapter({ available: true, clientConnected: false });
  const freshBridge = await startBridge({ calls: paths, haruCalls: { adapter: freshAdapter.adapter } });
  t.after(() => freshBridge.close());
  const freshTok = await freshBridge.token(['sessions:read', 'sessions:write']);
  const freshCondDisc = await freshBridge.request('/v1/calls/haru/disconnect', {
    method: 'POST', token: freshTok, body: { expectedToken: VALID_TOKEN },
  });
  assert.equal(freshCondDisc.status, 200);
  assert.equal(freshCondDisc.body.data.staleIgnored, true);
  assert.equal(freshAdapter.calls.filter((c) => c === 'disconnect').length, 0);

  // Explicit takeover=true passes kick=true and returns pinned grant with selected custom voiceSlot + strict:true
  const takeRes = await bridge.request('/v1/calls/haru/connect', {
    method: 'POST', token: writeToken, body: { takeover: true, voiceSlot: 'cto' },
  });
  assert.equal(takeRes.status, 200);
  assert.equal(takeRes.body.data.kicked, true);
  assert.equal(takeRes.body.data.voiceSlot, 'cto');
  assert.equal(takeRes.body.data.strict, true);

  // Synthetic-only staff slot fails closed with 503 haru_voice_slot_unavailable (never silent synthetic voice)
  const synthSlotRes = await bridge.request('/v1/calls/haru/connect', {
    method: 'POST', token: writeToken, body: { takeover: true, voiceSlot: 'monet' },
  });
  assert.equal(synthSlotRes.status, 503);
  assert.equal(synthSlotRes.body.error.code, 'haru_voice_slot_unavailable');

  // Invalid voiceSlot rejected with 400
  const badSlot = await bridge.request('/v1/calls/haru/connect', {
    method: 'POST', token: writeToken, body: { voiceSlot: '../secret' },
  });
  assert.equal(badSlot.status, 400);

  // Voice slots endpoint returns sanitized per-staff slots
  const voicesRes = await bridge.request('/v1/calls/haru/voices', { token: readToken });
  assert.equal(voicesRes.status, 200);
  assert.equal(voicesRes.body.data.defaultMode, 'synthetic');
  assert.equal(voicesRes.body.data.slots.length, 3);

  // Client-only disconnect rotates/kicks without stopping VM and requires sessions:write
  assert.equal((await bridge.request('/v1/calls/haru/disconnect', { method: 'POST', token: readToken })).status, 403);
  const discRes = await bridge.request('/v1/calls/haru/disconnect', { method: 'POST', token: writeToken });
  assert.equal(discRes.status, 200);
  assert.equal(discRes.headers.get('cache-control'), 'no-store');
  assert.deepEqual(discRes.body.data, { ok: true, active: true, rotated: true, kicked: true, originConnected: true });

  // Unpinned relay host is rejected fail-closed (B6)
  writeFileSync(paths.file, JSON.stringify({
    haru_live: { enabled: true, relayHosts: ['other-pinned.example.test'] },
  }));
  const unpinnedRes = await bridge.request('/v1/calls/haru/connect', {
    method: 'POST', token: writeToken, body: { takeover: true },
  });
  assert.equal(unpinnedRes.status, 503);
  assert.equal(unpinnedRes.body.error.code, 'haru_bad_grant');
});

test('haru connect enforces strict custom_slot verification for staff voiceSlot and rejects excluded staff fail-closed with 403', async (t) => {
  assert.equal(Object.isFrozen(ALWAYS_HARU_EXCLUDED_STAFF), true);
  assert.deepEqual(ALWAYS_HARU_EXCLUDED_STAFF, ['monet-uncensored']);
  assert.deepEqual(enforceHaruExcludedStaff(undefined), ['monet-uncensored']);
  assert.deepEqual(enforceHaruExcludedStaff(['laa-monet-uncensored', 'MONET-UNCENSORED', 'laa-cfo']), ['monet-uncensored', 'cfo']);

  const paths = callFiles(t);
  writeFileSync(paths.file, JSON.stringify({
    order: ['haru_live', 'local_live'],
    haru_live: { enabled: true },
  }));
  const events = [];
  const fake = fakeAdapter({
    available: true,
    slotsOverride: [
      { staff: 'default', mode: 'synthetic', ready: true },
      { staff: 'iris', mode: 'synthetic', ready: true },
      { staff: 'monet', mode: 'custom_slot', ready: true, durationSec: 18.0 },
      { staff: 'monet-uncensored', mode: 'custom_slot', ready: true, durationSec: 24.5 },
      { staff: 'cto', mode: 'custom_slot', ready: true, durationSec: 12.4 },
      { staff: 'cfo', mode: 'custom_slot', ready: false, durationSec: 12.0 },
    ],
  });
  const bridge = await startBridge({ calls: paths, haruCalls: { adapter: fake.adapter }, log: (e) => events.push(e) });
  t.after(() => bridge.close());
  const token = await bridge.token(['sessions:read', 'sessions:write']);

  // GET /v1/calls/haru/status unconditionally includes monet-uncensored even when omitted in config
  const statusRes = await bridge.request('/v1/calls/haru/status', { token });
  assert.equal(statusRes.status, 200);
  assert.deepEqual(statusRes.body.data.excludedStaff, ['monet-uncensored']);

  // Excluded monet-uncensored (both prefixed and unprefixed) fails closed with 403 before adapter calls
  fake.calls.length = 0;
  const uncensoredPrefixed = await bridge.request('/v1/calls/haru/connect', {
    method: 'POST', token, body: { voiceSlot: 'laa-monet-uncensored' },
  });
  assert.equal(uncensoredPrefixed.status, 403);
  assert.equal(uncensoredPrefixed.body.error.code, 'haru_staff_excluded');
  assert.equal(uncensoredPrefixed.body.error.retryable, false);
  assert.deepEqual(fake.calls, []);

  const uncensoredPlain = await bridge.request('/v1/calls/haru/connect', {
    method: 'POST', token, body: { voiceSlot: 'monet-uncensored', takeover: true, strict: false },
  });
  assert.equal(uncensoredPlain.status, 403);
  assert.equal(uncensoredPlain.body.error.code, 'haru_staff_excluded');
  assert.equal(uncensoredPlain.body.error.retryable, false);
  assert.deepEqual(fake.calls, []);
  const excludedLogs = events.filter((e) => e.event === 'haru_staff_excluded');
  assert.equal(excludedLogs.length, 2);
  assert.deepEqual(excludedLogs[0], { level: 'warn', event: 'haru_staff_excluded', voiceSlot: 'monet-uncensored' });
  assert.doesNotMatch(JSON.stringify(excludedLogs), new RegExp(paths.file.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')));

  // Missing staff slot -> 503 haru_voice_slot_unavailable, no grant requested
  const missing = await bridge.request('/v1/calls/haru/connect', {
    method: 'POST', token, body: { voiceSlot: 'argus' },
  });
  assert.equal(missing.status, 503);
  assert.equal(missing.body.error.code, 'haru_voice_slot_unavailable');

  // Synthetic-only staff slot -> 503 haru_voice_slot_unavailable
  const synthetic = await bridge.request('/v1/calls/haru/connect', {
    method: 'POST', token, body: { voiceSlot: 'iris' },
  });
  assert.equal(synthetic.status, 503);
  assert.equal(synthetic.body.error.code, 'haru_voice_slot_unavailable');

  // Unready custom_slot -> 503 haru_voice_slot_unavailable
  const unready = await bridge.request('/v1/calls/haru/connect', {
    method: 'POST', token, body: { voiceSlot: 'cfo' },
  });
  assert.equal(unready.status, 503);
  assert.equal(unready.body.error.code, 'haru_voice_slot_unavailable');
  assert.equal(fake.calls.some((c) => Array.isArray(c) && c[0] === 'connectGrant'), false);

  // Regular staff slots (cto with laa- prefix, monet) still succeed with 200 OK and strict: true
  const okCto = await bridge.request('/v1/calls/haru/connect', {
    method: 'POST', token, body: { voiceSlot: 'laa-cto', strict: true },
  });
  assert.equal(okCto.status, 200);
  assert.equal(okCto.headers.get('cache-control'), 'no-store');
  assert.equal(okCto.body.data.voiceSlot, 'cto');
  assert.equal(okCto.body.data.strict, true);

  const okMonet = await bridge.request('/v1/calls/haru/connect', {
    method: 'POST', token, body: { voiceSlot: 'monet' },
  });
  assert.equal(okMonet.status, 200);
  assert.equal(okMonet.headers.get('cache-control'), 'no-store');
  assert.equal(okMonet.body.data.voiceSlot, 'monet');
  assert.equal(okMonet.body.data.strict, true);

  // Config-excluded staff slot fails closed with 403 haru_staff_excluded before invoking adapter methods
  writeFileSync(paths.file, JSON.stringify({
    order: ['haru_live', 'local_live'],
    haru_live: { enabled: true, excludedStaff: ['laa-cto'], requireStaffVoice: false },
  }));
  const statusWithConfigExcluded = await bridge.request('/v1/calls/haru/status', { token });
  assert.equal(statusWithConfigExcluded.status, 200);
  assert.deepEqual(statusWithConfigExcluded.body.data.excludedStaff, ['monet-uncensored', 'cto']);

  fake.calls.length = 0;
  const configExcludedRes = await bridge.request('/v1/calls/haru/connect', {
    method: 'POST', token, body: { voiceSlot: 'cto', takeover: true },
  });
  assert.equal(configExcludedRes.status, 403);
  assert.equal(configExcludedRes.body.error.code, 'haru_staff_excluded');
  assert.equal(configExcludedRes.body.error.retryable, false);
  assert.deepEqual(fake.calls, []);

  // voiceSlots failure fails closed with 503 haru_voice_slot_unavailable
  writeFileSync(paths.file, JSON.stringify({
    order: ['haru_live', 'local_live'],
    haru_live: { enabled: true },
  }));
  const failingSlots = fakeAdapter({
    available: true,
    slotsOverride: () => { throw new Error('cli failed'); },
  });
  const bridge2 = await startBridge({ calls: paths, haruCalls: { adapter: failingSlots.adapter } });
  t.after(() => bridge2.close());
  const token2 = await bridge2.token(['sessions:write']);
  const failRes = await bridge2.request('/v1/calls/haru/connect', {
    method: 'POST', token: token2, body: { voiceSlot: 'cto' },
  });
  assert.equal(failRes.status, 503);
  assert.equal(failRes.body.error.code, 'haru_voice_slot_unavailable');
});

test('a connected synthetic VM is not a staff call; check actual staging before promotion or rotation', async (t) => {
  const paths = callFiles(t);
  const config = { order: ['haru_live', 'local_live'], haru_live: { enabled: true, promoted: true, autoStart: true } };
  writeFileSync(paths.file, JSON.stringify(config));
  const cliPath = paths.file + '.cli';
  const snapshot = (synthetic, staged) => {
    const response = {
      ok: true, state: { session: 'fixture', gpu: 'L4', model: 'haru-4b', synthetic_only: synthetic },
      relay_http: 200, relay: { ok: true, origin_connected: true, client_connected: false, expires_in_ms: 600000 },
      voiceSlots: [
        { staff: 'default', mode: 'synthetic', ready: true, stagedOnVm: true },
        { staff: 'monet', mode: 'custom_slot', ready: true, stagedOnVm: staged },
        { staff: 'cmo', mode: 'custom_slot', ready: true, stagedOnVm: false },
        { staff: 'cto', mode: 'custom_slot', ready: true },
      ],
    };
    writeFileSync(cliPath, `#!/bin/sh\n[ "$1" = status ] || exit 1\nprintf '%s\\n' '${JSON.stringify(response)}'\n`, { mode: 0o700 });
  };
  const fake = fakeAdapter({ slotsOverride: ['monet', 'cmo', 'cto'].map(staff => ({ staff, mode: 'custom_slot', ready: true })) });
  const adapter = createHaruCliAdapter({ cliPath, statusCacheTtlMs: 0, realtimePort: 0 });
  const bridge = await startBridge({ calls: paths, haruCalls: { adapter: { ...fake.adapter, status: adapter.status, fastStatus: adapter.fastStatus } } });
  t.after(() => bridge.close());
  const token = await bridge.token(['sessions:read', 'sessions:write']);
  const readEngine = async () => (await bridge.request('/v1/calls/engine', { token })).body.data;
  const connect = (voiceSlot, takeover = false) => bridge.request('/v1/calls/haru/connect', {
    method: 'POST', token, body: { voiceSlot, takeover },
  });
  for (const [synthetic, staged] of [[true, false], [true, true], [false, false]]) {
    snapshot(synthetic, staged);
    const status = await adapter.status({ fresh: true });
    assert.equal(status.available, true, 'the transport still counts as connected in Usage');
    assert.equal(status.voiceSlots.find((s) => s.staff === 'monet').ready, false);
    const route = await readEngine();
    assert.equal(route.engine, 'local_live');
    assert.equal(route.engines.haru_live.runtimeState, 'ready');
    assert.equal(route.engines.haru_live.code, 'haru_voice_slot_unavailable');
    assert.equal(route.engines.haru_live.autoStart, false);
    for (const takeover of [false, true]) {
      const denied = await connect('monet', takeover);
      assert.equal(denied.status, 503);
      assert.equal(denied.body.error.code, 'haru_voice_slot_unavailable');
    }
  }
  snapshot(false, true);
  const route = await readEngine();
  assert.equal(route.engine, 'haru_live');
  assert.ok(!route.engines.haru_live.excludedStaff.includes('monet'));
  for (const staff of ['cmo', 'cto', 'monet-uncensored']) assert.ok(route.engines.haru_live.excludedStaff.includes(staff));
  assert.equal((await connect('cmo')).status, 503);
  assert.equal((await connect('cto')).status, 503);
  assert.deepEqual(fake.calls, [], 'no local catalogue or grant issued for missing live voices');
  assert.equal((await connect('monet')).status, 200);
  assert.equal(fake.calls.filter((c) => Array.isArray(c) && c[0] === 'connectGrant').length, 1);
});

test('haru start enforces single-flight, disabled, CU cap, no-store, lane exclusion, and redacts sign-in material', async (t) => {
  const paths = callFiles(t);
  const events = [];

  // 1) Disabled in config -> 503 haru_disabled without invoking adapter.start
  const disabledFake = fakeAdapter({ available: false });
  const disabledBridge = await startBridge({ calls: paths, haruCalls: { adapter: disabledFake.adapter }, log: (e) => events.push(e) });
  t.after(() => disabledBridge.close());
  const disabledTok = await disabledBridge.token(['sessions:write']);
  const disabledRes = await disabledBridge.request('/v1/calls/haru/start', { method: 'POST', token: disabledTok });
  assert.equal(disabledRes.status, 503);
  assert.equal(disabledRes.headers.get('cache-control'), 'no-store');
  assert.equal(disabledRes.body.error.code, 'haru_disabled');
  assert.equal(disabledFake.calls.includes('start'), false);

  // 2) Concurrent single-flight -> 202 starting + 200 already_starting with a single adapter.start call
  writeFileSync(paths.file, JSON.stringify({ haru_live: { enabled: true } }));
  let releaseStart;
  let markStartEntered;
  const startEntered = new Promise((resolve) => { markStartEntered = resolve; });
  const startGate = new Promise((resolve) => { releaseStart = resolve; });
  let startCount = 0;
  const sfFake = fakeAdapter({
    available: false,
    startHandler: async () => {
      startCount += 1;
      if (startCount === 1) {
        markStartEntered();
        await startGate;
        return {
          ok: true,
          state: 'starting',
          model: 'haru-122b',
          gpu: 'A100',
          voiceLang: 'ja',
          relayRegion: 'apac',
          startedAtUtc: '2026-12-06T00:00:00Z',
          signInUrl: 'https://accounts.example.invalid/oauth?code=SECRET_SIGNIN',
          cookie: 'SID=SECRET_COOKIE',
          token: 'Bearer SECRET_BEARER',
        };
      }
      return {
        ok: true,
        state: 'already_starting',
        model: 'haru-122b',
        gpu: 'A100',
        voiceLang: 'ja',
        relayRegion: 'apac',
        startedAtUtc: '2026-12-06T00:00:00Z',
      };
    },
  });
  const sfBridge = await startBridge({ calls: paths, haruCalls: { adapter: sfFake.adapter }, log: (e) => events.push(e) });
  t.after(() => sfBridge.close());
  const sfTok = await sfBridge.token(['sessions:read', 'sessions:write']);

  const firstPromise = sfBridge.request('/v1/calls/haru/start', { method: 'POST', token: sfTok });
  await startEntered;
  const secondPromise = sfBridge.request('/v1/calls/haru/start', { method: 'POST', token: sfTok });
  await new Promise((r) => setTimeout(r, 40));
  releaseStart();
  const [firstRes, secondRes] = await Promise.all([firstPromise, secondPromise]);

  assert.equal(startCount, 1);
  assert.equal(firstRes.status, 202);
  assert.equal(firstRes.headers.get('cache-control'), 'no-store');
  assert.equal(firstRes.body.data.state, 'starting');
  assert.equal(secondRes.status, 200);
  assert.equal(secondRes.headers.get('cache-control'), 'no-store');
  assert.equal(secondRes.body.data.state, 'already_starting');
  // No sign-in material leaks in response or logs
  assert.doesNotMatch(JSON.stringify([firstRes.body, secondRes.body, events]), /SECRET_SIGNIN|SECRET_COOKIE|SECRET_BEARER|signInUrl|cookie/);

  // Sequential call when runtime reports already_starting -> 200 already_starting
  const seqRes = await sfBridge.request('/v1/calls/haru/start', { method: 'POST', token: sfTok });
  assert.equal(seqRes.status, 200);
  assert.equal(seqRes.body.data.state, 'already_starting');
  assert.equal(startCount, 2);

  // Unknown body field rejected with 400
  const badBody = await sfBridge.request('/v1/calls/haru/start', { method: 'POST', token: sfTok, body: { extra: 1 } });
  assert.equal(badBody.status, 400);

  // 3) CU cap -> 429 haru_cu_cap, sanitized details, and status reflects cu_cap state
  const cuFake = fakeAdapter({
    available: false,
    startHandler: async () => ({
      ok: false,
      code: 'cu_cap',
      error: 'Haru daily CU cap exceeded; Bearer SECRET_TOKEN_DO_NOT_LEAK',
      details: { reason: 'daily_cap', todayCu: 30.0, dailyCap: 30.0, monthCu: 45.0, monthlyCap: 300.0, rawSecret: 'SECRET_DETAIL' },
    }),
  });
  const cuBridge = await startBridge({ calls: paths, haruCalls: { adapter: cuFake.adapter } });
  t.after(() => cuBridge.close());
  const cuTok = await cuBridge.token(['sessions:read', 'sessions:write']);
  const cuRes = await cuBridge.request('/v1/calls/haru/start', { method: 'POST', token: cuTok });
  assert.equal(cuRes.status, 429);
  assert.equal(cuRes.headers.get('cache-control'), 'no-store');
  assert.equal(cuRes.body.error.code, 'haru_cu_cap');
  assert.deepEqual(cuRes.body.error.details, { reason: 'daily_cap', todayCu: 30, dailyCap: 30, monthCu: 45, monthlyCap: 300 });
  assert.doesNotMatch(JSON.stringify(cuRes.body), /SECRET_TOKEN_DO_NOT_LEAK|SECRET_DETAIL/);

  const cuStatus = await cuBridge.request('/v1/calls/haru/status', { token: cuTok });
  assert.equal(cuStatus.status, 200);
  assert.equal(cuStatus.body.data.state, 'cu_cap');
  assert.equal(cuStatus.body.data.cuCapReached, true);
  assert.equal(cuStatus.body.data.reason, 'haru_cu_cap');

  // 4) Lab lane excludes all Haru routes including /v1/calls/haru/start
  const laneDir = mkdtempSync(join(tmpdir(), 'laa-haru-lane-'));
  t.after(() => rmSync(laneDir, { recursive: true, force: true }));
  const laneStore = createStore({ dir: laneDir });
  const laneRoutes = businessRoutes({ store: laneStore, lane: { id: 'lane-test', root: laneDir } });
  assert.equal(laneRoutes.some((r) => r.path === '/v1/calls/haru/start'), false);
  assert.equal(laneRoutes.some((r) => typeof r.path === 'string' && r.path.startsWith('/v1/calls/haru/')), false);
});

test('fast status never revives expired or timed-out ready; timeout is cached negative', async (t) => {
  const cliPath = callFiles(t).file;
  function probe(lifetime, wait = '', http = 200) {
    const result = { ok: true, state: { session: 'test' }, relay_http: http,
      relay: { ok: true, origin_connected: true, expires_in_ms: lifetime } };
    writeFileSync(cliPath, `#!/bin/sh\n${wait}\necho '${JSON.stringify(result)}'\n`, { mode: 0o700 });
  }
  let ms = 0;
  const monotonicNow = () => ms;
  probe(120);
  const adapter = createHaruCliAdapter({ cliPath, realtimePort: 1, monotonicNow });
  assert.equal((await adapter.status()).available, true);
  ms += 130;
  assert.equal((await adapter.fastStatus()).state, 'expired');
  probe(5000, '', 503);
  assert.equal((await adapter.status({ fresh: true })).available, false);
  probe(5000);
  const short = createHaruCliAdapter({ cliPath, realtimePort: 1, monotonicNow, statusCacheTtlMs: 80, fastStatusTimeoutMs: 250 });
  assert.equal((await short.status()).available, true);
  probe(5000, 'sleep 0.55');
  ms += 90;
  const start = performance.now();
  assert.equal((await short.fastStatus()).reason, 'status_timeout');
  assert.ok(performance.now() - start < 450);
  const again = performance.now();
  assert.equal((await short.fastStatus()).available, false);
  assert.ok(performance.now() - again < 100);
  // A potentially late ready cannot undo a fresh 503 (e.g. after stop).
  probe(5000, '', 503);
  assert.equal((await short.status({ fresh: true })).available, false);
  await new Promise(resolve => setTimeout(resolve, 350));
  assert.equal((await short.fastStatus()).available, false);
});

test('createHaruCliAdapter invokes call-up --detach --json and surfaces callUp starting state', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-haru-cli-fake-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const fakeCli = join(dir, 'laa-colab-haru');
  writeFileSync(fakeCli, `#!/bin/sh
cmd="$1"
shift
if [ "$cmd" = "call-up" ]; then
  if [ "$1" = "--detach" ] && [ "$2" = "--json" ]; then
    echo '{"ok":true,"state":"starting","detached":true,"model":"haru-122b","gpu":"A100","voiceLang":"ja","relayRegion":"apac","startedAtUtc":"2026-12-06T00:00:00Z"}'
    exit 0
  fi
  echo '{"ok":false,"code":"bad_args"}'
  exit 2
fi
if [ "$cmd" = "status" ]; then
  echo '{"ok":true,"state":{"stopped":true},"callUp":{"state":"starting","model":"haru-122b","gpu":"A100","voice_lang":"ja","relay_region":"apac"},"voiceSlots":[{"staff":"cto","mode":"custom_slot","ready":true}]}'
  exit 0
fi
if [ "$cmd" = "voice-slot" ]; then
  echo '{"ok":true,"defaultMode":"synthetic","slots":[{"staff":"cto","mode":"custom_slot","ready":true}]}'
  exit 0
fi
exit 2
`);
  chmodSync(fakeCli, 0o755);

  const adapter = createHaruCliAdapter({ cliPath: fakeCli, realtimePort: 1 });
  const startRes = await adapter.start();
  assert.equal(startRes.ok, true);
  assert.equal(startRes.state, 'starting');
  assert.equal(startRes.model, 'haru-122b');

  const statusRes = await adapter.status({ fresh: true });
  assert.equal(statusRes.available, false);
  assert.equal(statusRes.state, 'starting');
  assert.equal(statusRes.model, 'haru-122b');
  assert.equal(statusRes.voiceSlots.length, 1);
  assert.equal(statusRes.voiceSlots[0].staff, 'cto');
  assert.equal(statusRes.voiceSlots[0].mode, 'custom_slot');
});

test('createHaruCliAdapter fails closed for missing session, missing boolean, 503 relay, and stopped snapshots with zero grants', async (t) => {
  const paths = callFiles(t);
  writeFileSync(paths.file, JSON.stringify({
    order: ['haru_live', 'local_live'],
    haru_live: { enabled: true, promoted: false, relayHosts: ['relay.example.test'] },
  }));
  const dir = mkdtempSync(join(tmpdir(), 'laa-haru-cli-f06-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const fakeCli = join(dir, 'laa-colab-haru');
  const grantLog = join(dir, 'grants.log');
  const statusJson = join(dir, 'status.json');
  writeFileSync(fakeCli, `#!/bin/sh
cmd="$1"
shift
if [ "$cmd" = "status" ]; then
  cat "${statusJson}"
  exit 0
fi
if [ "$cmd" = "client-grant" ]; then
  echo "called" >> "${grantLog}"
  cat <<'JSON'
{"ok":true,"webSocketUrl":"wss://relay.example.test/v1/client","protocol":"laa-haru.v1","token":"${VALID_TOKEN}","rotated":true,"kicked":false,"expiresAt":"2027-01-01T00:00:00Z","expiresInMs":3600000,"connectExpiresAt":"2027-01-01T00:05:00Z","connectExpiresInMs":300000,"model":"haru-122b","gpu":"A100","voiceLang":"ja","relayRegion":"apac","originConnected":true,"framing":["opus-binary-v1","pcm16-binary-v1"],"audioInputRate":16000,"audioOutputRate":24000,"nonConfidentialOnly":true,"recordingDisabled":true,"voiceSlots":[{"staff":"default","mode":"synthetic","ready":true}]}
JSON
  exit 0
fi
exit 2
`);
  chmodSync(fakeCli, 0o755);

  const adapter = createHaruCliAdapter({ cliPath: fakeCli, realtimePort: 1 });
  const bridge = await startBridge({ calls: paths, haruCalls: { adapter } });
  t.after(() => bridge.close());
  const writeTok = await bridge.token(['sessions:read', 'sessions:write']);

  const cases = [
    { name: 'missing_session_503', payload: { ok: true, state: {}, relay_http: 503, relay: null } },
    { name: 'missing_client_connected_bool', payload: { ok: true, state: { session: 's1' }, relay_http: 200, relay: { ok: true, origin_connected: true, expires_in_ms: 5000 } } },
    { name: 'relay_http_503_active', payload: { ok: true, state: { session: 's1' }, relay_http: 503, relay: null } },
    { name: 'stopped_snapshot', payload: { ok: true, state: { session: 's1', stopped: true }, relay_http: 200, relay: { ok: true, origin_connected: false, client_connected: false, expires_in_ms: 0 } } },
  ];
  for (const tc of cases) {
    writeFileSync(statusJson, JSON.stringify(tc.payload));
    const st = await adapter.status({ fresh: true });
    if (tc.name !== 'stopped_snapshot') {
      assert.equal(st.relayOccupancyKnown, false, tc.name);
      assert.equal(st.clientConnected, null, tc.name);
    }
    const res = await bridge.request('/v1/calls/haru/connect', {
      method: 'POST', token: writeTok, body: { voiceSlot: 'default' },
    });
    assert.equal(res.status, 503, tc.name);
    assert.equal(res.body.error.code, 'haru_unavailable', tc.name);
  }
  const fsMod = await import('node:fs');
  assert.equal(fsMod.existsSync(grantLog), false);

  // Positive control: ready + explicitly unoccupied snapshot invokes client-grant and records into grants.log
  writeFileSync(statusJson, JSON.stringify({
    ok: true,
    state: { session: 's1', model: 'haru-122b', gpu: 'A100', voice_lang: 'ja', expires_at_ms: Date.now() + 600_000 },
    relay_http: 200,
    relay: { ok: true, origin_connected: true, client_connected: false, expires_in_ms: 600_000 },
  }));
  const readyRes = await bridge.request('/v1/calls/haru/connect', {
    method: 'POST', token: writeTok, body: { voiceSlot: 'default' },
  });
  assert.equal(readyRes.status, 200);
  assert.equal(fsMod.readFileSync(grantLog, 'utf8').trim(), 'called');
});

test('createHaruCliAdapter fastStatus tolerates active relay RTT >250ms without false status_timeout', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-haru-cli-fast-rtt-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const fakeCli = join(dir, 'laa-colab-haru');
  writeFileSync(fakeCli, `#!/bin/sh
sleep 0.30
cat <<'JSON'
{"ok":true,"state":{"session":"s-fast","model":"haru-122b","gpu":"A100","voice_lang":"ja","expires_at_ms":${Date.now() + 600_000}},"relay_http":200,"relay":{"ok":true,"origin_connected":true,"client_connected":false,"expires_in_ms":600000}}
JSON
`);
  chmodSync(fakeCli, 0o755);

  const adapter = createHaruCliAdapter({ cliPath: fakeCli, realtimePort: 1 });
  const st = await adapter.fastStatus();
  assert.equal(st.available, true);
  assert.equal(st.state, 'ready');
  assert.equal(st.model, 'haru-122b');
});

test('runCliJson prepends .local/bin and /opt/homebrew/bin without duplicates even when process.env.PATH is minimal', async (t) => {
  assert.equal(
    buildCliPath('/usr/bin:/bin:/usr/sbin:/sbin', '/Users/testuser'),
    '/Users/testuser/.local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin',
  );
  assert.equal(
    buildCliPath('/usr/bin:/opt/homebrew/bin:/Users/testuser/.local/bin:/bin', '/Users/testuser'),
    '/Users/testuser/.local/bin:/opt/homebrew/bin:/usr/bin:/bin',
  );

  const dir = mkdtempSync(join(tmpdir(), 'laa-haru-cli-path-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const seenPathFile = join(dir, 'seen-path.txt');
  const fakeCli = join(dir, 'laa-colab-haru');
  writeFileSync(fakeCli, `#!/bin/sh
printf '%s' "$PATH" > "${seenPathFile}"
printf '%s\n' '{"ok":true,"state":{"stopped":true}}'
`);
  chmodSync(fakeCli, 0o755);

  const prevPath = process.env.PATH;
  process.env.PATH = '/usr/bin:/bin';
  t.after(() => {
    if (prevPath === undefined) delete process.env.PATH;
    else process.env.PATH = prevPath;
  });

  const adapter = createHaruCliAdapter({ cliPath: fakeCli, realtimePort: 1 });
  const st = await adapter.status({ fresh: true });
  assert.equal(st.state, 'stopped');
  const seenPath = readFileSync(seenPathFile, 'utf8');
  const expectedPrefix = `${join(homedir(), '.local', 'bin')}:/opt/homebrew/bin:/usr/bin:/bin`;
  assert.equal(seenPath, expectedPrefix);
});

test('transient status_timeout uses shorter 2000ms negative cache TTL and recovers on next check', async (t) => {
  const cliPath = callFiles(t).file;
  let ms = 0;
  const adapter = createHaruCliAdapter({
    cliPath,
    realtimePort: 1,
    monotonicNow: () => ms,
    fastStatusTimeoutMs: 500,
  });

  writeFileSync(cliPath, '#!/bin/sh\nsleep 0.75\nexit 1\n', { mode: 0o700 });
  const timedOut = await adapter.fastStatus();
  assert.equal(timedOut.available, false);
  assert.equal(timedOut.reason, 'status_timeout');

  // Allow the slow background child process to finish before checking cache/recovery.
  await new Promise((resolve) => setTimeout(resolve, 950));

  const readyPayload = {
    ok: true,
    state: { session: 's-recover', model: 'haru-122b', gpu: 'A100', voice_lang: 'ja', expires_at_ms: Date.now() + 600_000 },
    relay_http: 200,
    relay: { ok: true, origin_connected: true, client_connected: false, expires_in_ms: 600_000 },
  };
  writeFileSync(cliPath, `#!/bin/sh\nprintf '%s\\n' '${JSON.stringify(readyPayload)}'\n`, { mode: 0o700 });

  ms += 1500;
  const stillCached = await adapter.fastStatus();
  assert.equal(stillCached.available, false);
  assert.equal(stillCached.reason, 'status_timeout');

  // Past 2000ms transient TTL (well below 10000ms STATUS_CACHE_TTL_MS), recovers on next check.
  ms += 500;
  const recovered = await adapter.fastStatus();
  assert.equal(recovered.available, true);
  assert.equal(recovered.state, 'ready');
  assert.equal(recovered.model, 'haru-122b');
});

test('sanitized Haru telemetry fields propagate cleanly without leaking private fields', async (t) => {
  const paths = callFiles(t);
  writeFileSync(paths.file, JSON.stringify({ order: ['haru_live', 'local_live'], haru_live: { enabled: true } }));
  const dir = mkdtempSync(join(tmpdir(), 'laa-haru-telemetry-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const fakeCli = join(dir, 'laa-colab-haru');
  const statusJson = join(dir, 'status.json');
  writeFileSync(fakeCli, `#!/bin/sh
cat "${statusJson}"
`);
  chmodSync(fakeCli, 0o755);

  writeFileSync(statusJson, JSON.stringify({
    ok: true,
    state: {
      session: 's-tel',
      account: 'private-account@example.invalid',
      model: 'haru-122b',
      gpu: 'L4',
      voice_lang: 'ja',
      expires_at_ms: Date.now() + 600_000,
    },
    relay_http: 200,
    relay: { ok: true, origin_connected: true, client_connected: false, expires_in_ms: 600_000 },
    last_start: {
      cold_start_s: 23.5,
      fallback_used: true,
      allocation_attempts: [
        { gpu: 'A100', ok: false, error: 'https://internal.example.invalid/secret?token=LEAK_ME' },
        { gpu: 'L4', ok: true },
      ],
    },
    staged_voice_slots: ['laa-monet', 'cto', 'user@example.invalid', '../evil', 'https://bad.example'],
  }));

  const adapter = createHaruCliAdapter({ cliPath: fakeCli, realtimePort: 1, statusCacheTtlMs: 0 });
  const bridge = await startBridge({ calls: paths, haruCalls: { adapter } });
  t.after(() => bridge.close());
  const token = await bridge.token(['sessions:read']);

  const statusRes = await bridge.request('/v1/calls/haru/status', { token });
  assert.equal(statusRes.status, 200);
  assert.equal(statusRes.body.data.coldStartS, 23.5);
  assert.equal(statusRes.body.data.fallbackUsed, true);
  assert.equal(statusRes.body.data.allocationErrorCount, 1);
  assert.deepEqual(statusRes.body.data.stagedVoiceSlots, ['monet', 'cto']);
  assert.doesNotMatch(JSON.stringify(statusRes.body), /private-account|example\.invalid|LEAK_ME|\.\.\/evil/);

  // Also test top-level fallback fields and object-map voice_slots where stagedOnVm === true
  writeFileSync(statusJson, JSON.stringify({
    ok: true,
    state: { session: 's-tel-2', expires_at_ms: Date.now() + 600_000 },
    relay_http: 200,
    relay: { ok: true, origin_connected: true, client_connected: false, expires_in_ms: 600_000 },
    cold_start_s: 12,
    fallback_used: false,
    allocation_error_count: 2,
    voice_slots: {
      'laa-argus': { stagedOnVm: true },
      cfo: { stagedOnVm: false },
      'bad@email.invalid': { stagedOnVm: true },
    },
  }));
  const st2 = await adapter.status({ fresh: true });
  assert.equal(st2.coldStartS, 12);
  assert.equal(st2.fallbackUsed, false);
  assert.equal(st2.allocationErrorCount, 2);
  assert.deepEqual(st2.stagedVoiceSlots, ['argus']);
});

test('haru_live backend:modal dynamically routes CLI calls to modalCliPath, invalidates cache on switch, and keeps monet-uncensored excluded', async (t) => {
  const paths = callFiles(t);
  const dir = mkdtempSync(join(tmpdir(), 'laa-haru-modal-backend-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const modalCli = join(dir, 'laa-modal-haru');
  const expiresAtMs = Date.now() + 600_000;
  writeFileSync(modalCli, `#!/bin/sh
if [ "$1" = "status" ]; then
  echo '${JSON.stringify({
    ok: true,
    backend: 'modal',
    state: {
      session: 'modal-laa-haru-4b-voice',
      stopped: false,
      model: 'haru-4b',
      gpu: 'L4',
      voice_lang: 'ja',
      relay_region: 'modal',
      expires_at_ms: expiresAtMs,
      synthetic_only: false,
      account: 'modal-starter',
    },
    relay_http: 200,
    relay: { ok: true, origin_connected: true, client_connected: false, expires_in_ms: 600000, location_hint: 'modal' },
    voiceSlots: [
      { staff: 'default', mode: 'synthetic', ready: true, stagedOnVm: true },
      { staff: 'monet', mode: 'custom_slot', ready: true, stagedOnVm: true, durationSec: 25.86, nonConfidentialAck: true },
    ],
    stagedVoiceSlots: ['monet'],
  })}'
elif [ "$1" = "voice-slot" ]; then
  echo '${JSON.stringify({
    ok: true,
    defaultMode: 'synthetic',
    slots: [
      { staff: 'default', mode: 'synthetic', ready: true },
      { staff: 'monet', mode: 'custom_slot', ready: true, durationSec: 25.86, nonConfidentialAck: true },
    ],
  })}'
elif [ "$1" = "client-grant" ]; then
  echo '${JSON.stringify({
    ok: true,
    originConnected: true,
    webSocketUrl: 'wss://modal-test.example.modal.run/v1/client',
    protocol: 'laa-haru.v1',
    token: VALID_TOKEN,
    rotated: true,
    kicked: false,
    expiresAt: new Date(expiresAtMs).toISOString(),
    expiresInMs: 600000,
    connectExpiresAt: new Date(Date.now() + 300_000).toISOString(),
    connectExpiresInMs: 300000,
    model: 'haru-4b',
    gpu: 'L4',
    voiceLang: 'ja',
    relayRegion: 'modal',
    framing: ['pcm16-binary-v1'],
    audioInputRate: 16000,
    audioOutputRate: 24000,
    nonConfidentialOnly: true,
    recordingDisabled: true,
    voiceSlots: [{ staff: 'monet', mode: 'custom_slot', ready: true }],
  })}'
else
  echo '{"ok":true}'
fi
`);
  chmodSync(modalCli, 0o755);

  writeFileSync(paths.file, JSON.stringify({
    order: ['local_live', 'haru_live', 'gemini_live'],
    local_live: { enabled: true },
    haru_live: {
      enabled: true,
      backend: 'modal',
      promoted: false,
      requireStaffVoice: true,
      relayHosts: ['modal-test.example.modal.run'],
    },
  }));

  const bridge = await startBridge({
    calls: paths,
    haruCalls: { modalCliPath: modalCli, realtimePort: 1 },
  });
  t.after(() => bridge.close());
  const token = await bridge.token(['sessions:read', 'sessions:write']);

  // Local Live remains primary when order puts local_live first; haru_live reports backend:modal + enabled:true
  const engineRes = await bridge.request('/v1/calls/engine', { token });
  assert.equal(engineRes.status, 200);
  assert.equal(engineRes.body.data.engine, 'local_live');
  assert.equal(engineRes.body.data.engines.haru_live.enabled, true);
  assert.equal(engineRes.body.data.engines.haru_live.backend, 'modal');
  assert.deepEqual(engineRes.body.data.engines.haru_live.relayHosts, ['modal-test.example.modal.run']);

  const statusRes = await bridge.request('/v1/calls/haru/status', { token });
  assert.equal(statusRes.status, 200);
  assert.equal(statusRes.body.data.available, true);
  assert.equal(statusRes.body.data.backend, 'modal');
  assert.equal(statusRes.body.data.model, 'haru-4b');
  assert.equal(statusRes.body.data.gpu, 'L4');
  assert.equal(statusRes.body.data.relayRegion, 'modal');

  // Connect grant succeeds for monet custom_slot and rejects monet-uncensored fail-closed with 403
  const grantRes = await bridge.request('/v1/calls/haru/connect', {
    method: 'POST',
    token,
    body: { voiceSlot: 'monet', strict: true },
  });
  assert.equal(grantRes.status, 200);
  assert.equal(grantRes.body.data.webSocketUrl, 'wss://modal-test.example.modal.run/v1/client');
  assert.equal(grantRes.body.data.model, 'haru-4b');
  assert.equal(grantRes.body.data.voiceSlot, 'monet');

  const blockedUncensored = await bridge.request('/v1/calls/haru/connect', {
    method: 'POST',
    token,
    body: { voiceSlot: 'monet-uncensored', strict: true },
  });
  assert.equal(blockedUncensored.status, 403);
  assert.equal(blockedUncensored.body.error.code, 'haru_staff_excluded');

  // Switching backend away from modal invalidates cached ready status immediately
  writeFileSync(paths.file, JSON.stringify({
    order: ['local_live', 'haru_live'],
    local_live: { enabled: true },
    haru_live: { enabled: true, backend: 'colab' },
  }));
  const switchedStatus = await bridge.request('/v1/calls/haru/status', { token });
  assert.equal(switchedStatus.status, 200);
  assert.equal(switchedStatus.body.data.backend, 'colab');
});
