import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { startBridge } from './helpers.mjs';

const VALID_TOKEN = `${'a'.repeat(32)}.${'B'.repeat(43)}`;

function callFiles(t) {
  const dir = mkdtempSync(join(tmpdir(), 'laa-calls-haru-test-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return { file: join(dir, 'staff-call-engine.json'), hermesEnvFile: join(dir, 'hermes-personal.env.tpl') };
}

function fakeAdapter({ available = true, clientConnected = false, grantOverride = null } = {}) {
  const calls = [];
  return {
    calls,
    adapter: {
      async status() {
        calls.push('status');
        return {
          available,
          state: available ? 'ready' : 'stopped',
          model: available ? 'haru-122b' : null,
          gpu: available ? 'A100' : null,
          voiceLang: available ? 'ja' : null,
          originConnected: available,
          clientConnected,
          relayRegion: available ? 'apac' : null,
          expiresAt: available ? new Date(Date.now() + 900_000).toISOString() : null,
          expiresInMs: available ? 900_000 : 0,
          realtimeBridge: { ready: available, port: 18767 },
          voiceSlots: [{ staff: 'monet', mode: 'synthetic', ready: true, durationSec: null, nonConfidentialAck: true, updatedAtUtc: null }],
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
          voiceSlots: [{ staff: 'monet', mode: 'synthetic', ready: true }],
        };
      },
      async disconnect() {
        calls.push('disconnect');
        return { ok: true, active: true, rotated: true, kicked: true, originConnected: true };
      },
      async voiceSlots() {
        calls.push('voiceSlots');
        return {
          ok: true,
          defaultMode: 'synthetic',
          slots: [
            { staff: 'monet', mode: 'synthetic', ready: true, durationSec: null, nonConfidentialAck: true, updatedAtUtc: null },
            { staff: 'cto', mode: 'custom_slot', ready: true, durationSec: 4.2, nonConfidentialAck: true, updatedAtUtc: '2026-12-05T12:00:00Z' },
          ],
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
  const badGrant = fakeAdapter({
    available: false,
    grantOverride: { ok: true, originConnected: true, webSocketUrl: 'http://insecure.example/v1/client?tok=leak', token: VALID_TOKEN, expiresAt: new Date(Date.now() + 60_000).toISOString(), expiresInMs: 60_000 },
  });
  const bridge = await startBridge({ calls: paths, haruCalls: { adapter: badGrant.adapter } });
  t.after(() => bridge.close());
  const token = await bridge.token(['sessions:read', 'sessions:write']);

  const engineRes = await bridge.request('/v1/calls/engine', { token });
  assert.equal(engineRes.status, 200);
  assert.equal(engineRes.body.data.engine, 'local_live');
  assert.equal(engineRes.body.data.engines.haru_live.enabled, false);
  assert.equal(engineRes.body.data.engines.haru_live.code, 'runtime_unavailable');

  // Insecure non-wss or query-string URL grant is rejected fail-closed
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

  // Explicit takeover=true passes kick=true and returns pinned grant with selected voiceSlot
  const takeRes = await bridge.request('/v1/calls/haru/connect', {
    method: 'POST', token: writeToken, body: { takeover: true, voiceSlot: 'monet' },
  });
  assert.equal(takeRes.status, 200);
  assert.equal(takeRes.body.data.kicked, true);
  assert.equal(takeRes.body.data.voiceSlot, 'monet');

  // Invalid voiceSlot rejected with 400
  const badSlot = await bridge.request('/v1/calls/haru/connect', {
    method: 'POST', token: writeToken, body: { voiceSlot: '../secret' },
  });
  assert.equal(badSlot.status, 400);

  // Voice slots endpoint returns sanitized per-staff slots
  const voicesRes = await bridge.request('/v1/calls/haru/voices', { token: readToken });
  assert.equal(voicesRes.status, 200);
  assert.equal(voicesRes.body.data.defaultMode, 'synthetic');
  assert.equal(voicesRes.body.data.slots.length, 2);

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
