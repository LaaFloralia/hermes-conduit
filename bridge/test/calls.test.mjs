import { test } from 'node:test';
import { createServer } from 'node:http';
import { once } from 'node:events';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { startBridge } from './helpers.mjs';
import { resolveCallEngines } from '../src/routes/calls.mjs';

const endpoint = '/v1/calls/engine';
const waiting = {
  enabled: false,
  code: 'waiting_for_contract',
  reason: 'waiting for the Google AI Ultra contract / Gemini API key',
  reasonJa: 'Google AI Ultraの契約とGemini APIキーを待っています',
};

function files(t) {
  const dir = mkdtempSync(join(tmpdir(), 'laa-calls-test-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return { file: join(dir, 'staff-call-engine.json'), hermesEnvFile: join(dir, 'hermes-personal.env.tpl') };
}

test('local prewarm is authenticated, strict, loopback-only and does not await the speech server', async (t) => {
  const calls = [];
  const server = createServer(async (req, res) => {
    let json = '';
    for await (const chunk of req) json += chunk;
    calls.push({ method: req.method, url: req.url, body: JSON.parse(json), auth: req.headers.authorization });
    server.emit('received'); // deliberately leave the response pending
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  t.after(() => { server.closeAllConnections(); server.close(); });
  const bridge = await startBridge({ calls: { ...files(t), prewarmPort: server.address().port } });
  t.after(() => bridge.close());
  const path = '/v1/calls/local/prewarm';
  const token = await bridge.token(['sessions:write']);
  const post = body => bridge.request(path, { method: 'POST', token, body });
  assert.equal((await bridge.request(path, { method: 'POST', body: {} })).status, 401);
  const read = await bridge.token(['sessions:read']);
  assert.equal((await bridge.request(path, { method: 'POST', token: read, body: {} })).status, 403);
  assert.equal((await bridge.request(endpoint, { token: read })).status, 200);
  for (const bad of [[], {}, { callId: 'dial-1' }, { profile: 1 }, { profile: 'laa-cos' }, { profile: 'laa-monet-uncensored' },
    { voiceSlot: 'default' }, { voiceSlot: 'cos' }, { voiceSlot: 'monet-dots' }, { voiceSlot: '../cto' },
    { profile: 'laa-cto', voiceSlot: 'monet' }, { callId: '/x' }, { callId: 'x'.repeat(65) },
    { text: 'x' }, { audio: 'x' }, { path: 'x' }, { url: 'http://example.test' }]) {
    assert.equal((await post(bad)).status, 400);
  }
  assert.deepEqual(calls, []);
  for (const slot of ['cmo', 'cpo', 'clo']) {
    const warmed = once(server, 'received', { signal: AbortSignal.timeout(2000) });
    assert.equal((await post({ profile: `laa-${slot}`, voiceSlot: slot, callId: `dial-${slot}` })).status, 202);
    await warmed;
  }
  calls.length = 0;
  const body = { profile: 'laa-cto', voiceSlot: 'cto', callId: 'dial-12' };
  const received = once(server, 'received', { signal: AbortSignal.timeout(2000) });
  const start = performance.now();
  assert.equal((await post(body)).status, 202);
  assert.ok(performance.now() - start < 500);
  await received;
  assert.deepEqual(calls, [{ method: 'POST', url: '/v1/prewarm', body: { voice: 'laa-cto', generation: 'dial-12' }, auth: undefined }]);
});

test('call engine needs device auth and sessions:read', async (t) => {
  const bridge = await startBridge({ calls: files(t) });
  t.after(() => bridge.close());
  assert.equal((await bridge.request(endpoint)).status, 401);
  assert.equal((await bridge.request(endpoint, { token: await bridge.token(['brain:read']) })).status, 403);
  assert.equal((await bridge.request(endpoint, { token: await bridge.token(['sessions:read']) })).status, 200);
});

test('with no file a call runs on Local Live and Gemini Live waits for the contract', async (t) => {
  const bridge = await startBridge({ calls: files(t) });
  t.after(() => bridge.close());
  const response = await bridge.request(endpoint, { token: await bridge.token() });
  assert.deepEqual(response.body.data, {
    engine: 'local_live',
    order: ['gemini_live', 'local_live'],
    engines: { local_live: { enabled: true }, gemini_live: waiting },
    source: 'default',
  });
});

test('a key reference alone does not switch Gemini Live on', async (t) => {
  const paths = files(t);
  writeFileSync(paths.hermesEnvFile, 'GEMINI_API_KEY=op://Agents/Gemini API LAA/credential\n');
  const bridge = await startBridge({ calls: paths });
  t.after(() => bridge.close());
  const { data } = (await bridge.request(endpoint, { token: await bridge.token() })).body;
  assert.equal(data.engine, 'local_live');
  assert.deepEqual(data.engines.gemini_live, waiting);
});

test('the switch alone does not turn Gemini Live on without the key reference', async (t) => {
  const paths = files(t);
  writeFileSync(paths.file, JSON.stringify({ gemini_live: { enabled: true } }));
  writeFileSync(paths.hermesEnvFile, 'OPENCODE_GO_API_KEY=op://Agents/Other/credential\n# GEMINI_API_KEY=\nGEMINI_API_KEY=\n');
  const bridge = await startBridge({ calls: paths });
  t.after(() => bridge.close());
  const { data } = (await bridge.request(endpoint, { token: await bridge.token() })).body;
  assert.equal(data.engine, 'local_live');
  assert.equal(data.source, 'file');
  assert.equal(data.engines.gemini_live.enabled, false);
  assert.equal(data.engines.gemini_live.code, 'key_reference_missing');
});

test('the switch and the key reference together move calls to Gemini Live without a restart', async (t) => {
  const paths = files(t);
  const bridge = await startBridge({ calls: paths });
  t.after(() => bridge.close());
  const token = await bridge.token();
  assert.equal((await bridge.request(endpoint, { token })).body.data.engine, 'local_live');
  writeFileSync(paths.file, JSON.stringify({ gemini_live: { enabled: true } }));
  writeFileSync(paths.hermesEnvFile, 'export GEMINI_API_KEY = op://Agents/Gemini API LAA/credential\n');
  const { data } = (await bridge.request(endpoint, { token })).body;
  assert.deepEqual(data, {
    engine: 'gemini_live',
    order: ['gemini_live', 'local_live'],
    engines: { local_live: { enabled: true }, gemini_live: { enabled: true } },
    source: 'file',
  });
  // The response carries configuration only, never the reference or a value.
  assert.doesNotMatch(JSON.stringify(data), /op:\/\/|credential/);
});

test('the file can put Local Live first or switch an engine off', () => {
  const both = resolveCallEngines({ order: ['local_live', 'gemini_live'], gemini_live: { enabled: true } }, { keyReference: true });
  assert.equal(both.engine, 'local_live');
  assert.deepEqual(both.order, ['local_live', 'gemini_live']);
  const none = resolveCallEngines({ local_live: { enabled: false } });
  assert.equal(none.engine, null);
  assert.equal(none.engines.local_live.code, 'switched_off');
  const geminiOnly = resolveCallEngines({ local_live: { enabled: false }, gemini_live: { enabled: true } }, { keyReference: true });
  assert.equal(geminiOnly.engine, 'gemini_live');
});

test('unknown names, repeats and wrong types keep the defaults', () => {
  for (const config of [null, [], 'gemini_live', { order: 'gemini_live' }, { order: ['gpt_live', 'gpt_live', 7] },
    { gemini_live: true }, { gemini_live: { enabled: 'yes' } }, { gemini_live: { enabled: 1 } }]) {
    const resolved = resolveCallEngines(config, { keyReference: true });
    assert.equal(resolved.engine, 'local_live');
    assert.deepEqual(resolved.order, ['gemini_live', 'local_live']);
    assert.equal(resolved.engines.gemini_live.code, 'waiting_for_contract');
  }
  assert.deepEqual(resolveCallEngines({ order: ['local_live', 'local_live'] }).order, ['local_live', 'gemini_live']);
});

test('a malformed file falls back to the defaults and warns once per read', async (t) => {
  const paths = files(t);
  writeFileSync(paths.file, '{ not json');
  const events = [];
  const bridge = await startBridge({ calls: paths, log: (entry) => events.push(entry) });
  t.after(() => bridge.close());
  const { data } = (await bridge.request(endpoint, { token: await bridge.token() })).body;
  assert.equal(data.engine, 'local_live');
  assert.equal(data.source, 'default');
  assert.deepEqual(events.filter((entry) => entry.event === 'staff_call_engine_unreadable'),
    [{ level: 'warn', event: 'staff_call_engine_unreadable' }]);
});

test('haru_live engine config exposes sanitized autoStart, excludedStaff, and requireStaffVoice defaults and overrides', async (t) => {
  const defaults = resolveCallEngines({ order: ['haru_live', 'local_live'], haru_live: { enabled: true } }, { haruReady: true });
  assert.equal(defaults.engine, 'haru_live');
  assert.equal(defaults.engines.haru_live.autoStart, false);
  assert.deepEqual(defaults.engines.haru_live.excludedStaff, ['monet-uncensored']);
  assert.equal(defaults.engines.haru_live.requireStaffVoice, true);

  const sanitized = resolveCallEngines({
    order: ['haru_live', 'local_live'],
    haru_live: {
      enabled: true,
      promoted: true,
      autoStart: true,
      excludedStaff: ['laa-cfo', 'ARGUS', 'argus', 'monet-uncensored', 'laa-monet-uncensored', 'default', '../secret', '', 123],
      requireStaffVoice: false,
    },
  }, { haruReady: false, haruRuntimeState: 'stopped' });
  assert.equal(sanitized.engine, 'local_live');
  assert.equal(sanitized.engines.haru_live.promoted, true);
  assert.equal(sanitized.engines.haru_live.autoStart, true);
  assert.deepEqual(sanitized.engines.haru_live.excludedStaff, ['monet-uncensored', 'cfo', 'argus']);
  assert.equal(sanitized.engines.haru_live.requireStaffVoice, false);
  assert.equal(sanitized.engines.haru_live.runtimeState, 'stopped');

  const wrongTypes = resolveCallEngines({
    haru_live: {
      enabled: true,
      autoStart: 'yes',
      excludedStaff: 'cfo',
      requireStaffVoice: 'no',
    },
  }, { haruReady: false });
  assert.equal(wrongTypes.engines.haru_live.autoStart, false);
  assert.deepEqual(wrongTypes.engines.haru_live.excludedStaff, ['monet-uncensored']);
  assert.equal(wrongTypes.engines.haru_live.requireStaffVoice, true);

  const emptyExcluded = resolveCallEngines({
    haru_live: { enabled: true, excludedStaff: [] },
  }, { haruReady: false });
  assert.deepEqual(emptyExcluded.engines.haru_live.excludedStaff, ['monet-uncensored']);

  const overflowList = Array.from({ length: 40 }, (_, i) => `staff_${i}`);
  const overflowed = resolveCallEngines({
    haru_live: { enabled: true, excludedStaff: overflowList },
  }, { haruReady: false });
  assert.equal(overflowed.engines.haru_live.excludedStaff.length, 32);
  assert.equal(overflowed.engines.haru_live.excludedStaff.includes('monet-uncensored'), true);

  const paths = files(t);
  writeFileSync(paths.file, JSON.stringify({
    order: ['haru_live', 'local_live'],
    haru_live: {
      enabled: true,
      promoted: true,
      autoStart: true,
      excludedStaff: ['laa-cfo', 'bad/id'],
      requireStaffVoice: true,
    },
  }));
  const bridge = await startBridge({
    calls: paths,
    haruCalls: {
      adapter: {
        async fastStatus() { return { available: false, state: 'stopped' }; },
        async status() { return { available: false, state: 'stopped' }; },
      },
    },
  });
  t.after(() => bridge.close());
  const { data } = (await bridge.request(endpoint, { token: await bridge.token() })).body;
  assert.equal(data.engine, 'local_live');
  assert.equal(data.engines.haru_live.autoStart, true);
  assert.deepEqual(data.engines.haru_live.excludedStaff, ['monet-uncensored', 'cfo']);
  assert.equal(data.engines.haru_live.requireStaffVoice, true);
  assert.equal(data.engines.haru_live.runtimeState, 'stopped');

  writeFileSync(paths.file, JSON.stringify({
    order: ['haru_live', 'local_live'],
    haru_live: { enabled: true },
  }));
  const omitted = (await bridge.request(endpoint, { token: await bridge.token() })).body.data;
  assert.deepEqual(omitted.engines.haru_live.excludedStaff, ['monet-uncensored']);
});

test('GET /v1/calls/engine surfaces sanitized Haru telemetry and logs concise fallback events', async (t) => {
  const paths = files(t);
  writeFileSync(paths.file, JSON.stringify({
    order: ['haru_live', 'local_live'],
    haru_live: { enabled: true, excludedStaff: ['laa-cfo'] },
  }));
  let currentStatus = {
    available: false,
    state: 'stopped',
    reason: 'no_active_session',
    coldStartS: null,
    fallbackUsed: true,
    allocationErrorCount: 2,
    stagedVoiceSlots: ['monet', 'bad@example.invalid', '../secret'],
  };
  const events = [];
  const bridge = await startBridge({
    calls: paths,
    log: (entry) => events.push(entry),
    haruCalls: {
      adapter: {
        async fastStatus() { return currentStatus; },
        async status() { return currentStatus; },
      },
    },
  });
  t.after(() => bridge.close());
  const token = await bridge.token(['sessions:read']);

  const offlineRes = (await bridge.request(endpoint, { token })).body.data;
  assert.equal(offlineRes.engine, 'local_live');
  assert.equal(offlineRes.engines.haru_live.coldStartS, null);
  assert.equal(offlineRes.engines.haru_live.fallbackUsed, true);
  assert.equal(offlineRes.engines.haru_live.allocationErrorCount, 2);
  assert.deepEqual(offlineRes.engines.haru_live.stagedVoiceSlots, ['monet']);
  assert.doesNotMatch(JSON.stringify(offlineRes), /example\.invalid|\.\.\/secret/);

  const fallbackLogs1 = events.filter((e) => e.event === 'haru_engine_fallback');
  assert.deepEqual(fallbackLogs1, [{
    level: 'info',
    event: 'haru_engine_fallback',
    reason: 'no_active_session',
    state: 'stopped',
    coldStartS: null,
    fallbackUsed: true,
    stagedCount: 1,
  }]);

  events.length = 0;
  currentStatus = {
    available: true,
    state: 'ready',
    expiresInMs: 600_000,
    coldStartS: 19.2,
    fallbackUsed: false,
    allocationErrorCount: 0,
    stagedVoiceSlots: ['monet', 'cto'],
    voiceSlots: [
      { staff: 'monet', mode: 'custom_slot', ready: true },
      { staff: 'cto', mode: 'custom_slot', ready: true },
    ],
  };

  // Ready runtime with non-excluded staff does not emit fallback log
  const readyRes = (await bridge.request(`${endpoint}?staff=monet`, { token })).body.data;
  assert.equal(readyRes.engine, 'haru_live');
  assert.equal(readyRes.engines.haru_live.coldStartS, 19.2);
  assert.equal(readyRes.engines.haru_live.fallbackUsed, false);
  assert.equal(readyRes.engines.haru_live.allocationErrorCount, 0);
  assert.deepEqual(readyRes.engines.haru_live.stagedVoiceSlots, ['monet', 'cto']);
  assert.equal(events.filter((e) => e.event === 'haru_engine_fallback').length, 0);

  // Ready runtime with excluded staff requested emits single concise fallback log
  await bridge.request(`${endpoint}?staff=laa-cfo`, { token });
  const fallbackLogs2 = events.filter((e) => e.event === 'haru_engine_fallback');
  assert.deepEqual(fallbackLogs2, [{
    level: 'info',
    event: 'haru_engine_fallback',
    reason: 'staff_excluded',
    state: 'ready',
    coldStartS: 19.2,
    fallbackUsed: false,
    stagedCount: 2,
  }]);
});
