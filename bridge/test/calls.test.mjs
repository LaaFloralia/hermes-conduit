import { test } from 'node:test';
import { createServer } from 'node:http';
import { once } from 'node:events';
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { startBridge } from './helpers.mjs';
import { classifyGptLiveApiFailure, resolveCallEngines } from '../src/routes/calls.mjs';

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
  return { file: join(dir, 'staff-call-engine.json'), hermesEnvFile: join(dir, 'hermes-personal.env.tpl'),
    openaiEnvFile: join(dir, 'openai-api.env.tpl'), usageFile: join(dir, 'gpt-live-api-usage.json') };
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
    mode: 'local_live',
    order: ['gemini_live', 'local_live'],
    engines: { local_live: { enabled: true }, gemini_live: waiting, gpt_live_api: { enabled: false, code: 'switched_off', reason: 'GPT Live API is not switched on in the staff call engine file', reasonJa: 'GPT Live（API）はMacの設定で有効になっていません', model: 'gpt-live-1.2' } },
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
    mode: 'local_live',
    order: ['gemini_live', 'local_live'],
    engines: { local_live: { enabled: true }, gemini_live: { enabled: true }, gpt_live_api: { enabled: false, code: 'switched_off', reason: 'GPT Live API is not switched on in the staff call engine file', reasonJa: 'GPT Live（API）はMacの設定で有効になっていません', model: 'gpt-live-1.2' } },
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


const OFFER = 'v=0\r\no=- 1 2 IN IP4 127.0.0.1\r\n';
const ANSWER = 'v=0\r\no=- 9 9 IN IP4 127.0.0.1\r\n';

test('staff phone mode: local_live default, legacy gpt_live_api selects ChatGPT subscription without an OpenAI key reference', async (t) => {
  const paths = files(t);
  const bridge = await startBridge({ calls: paths });
  t.after(() => bridge.close());
  const read = await bridge.token(['sessions:read']);
  const write = await bridge.token(['sessions:write', 'sessions:read']);
  // Default: the current ASR+TTS combination.
  let data = (await bridge.request(endpoint, { token: read })).body.data;
  assert.equal(data.mode, 'local_live');
  assert.equal(data.engine, 'local_live');
  // Writing needs sessions:write and a strict body.
  assert.equal((await bridge.request(endpoint, { method: 'PUT', token: read, body: { mode: 'local_live' } })).status, 403);
  for (const bad of [{}, { mode: 'gpt_live' }, { mode: 'local_live', extra: 1 }, [], { mode: 7 }]) {
    assert.equal((await bridge.request(endpoint, { method: 'PUT', token: write, body: bad })).status, 400);
  }
  // The legacy mode selects the ChatGPT subscription even with no API key
  // reference and no gpt_live_api switch in the file.
  let put = await bridge.request(endpoint, { method: 'PUT', token: write, body: { mode: 'gpt_live_api' } });
  assert.equal(put.status, 200);
  assert.equal(put.body.data.mode, 'gpt_live_api');
  assert.equal(put.body.data.engine, null, 'paid API engine is not enabled without a key reference');
  assert.deepEqual(put.body.data.order, ['gpt_live_api', 'gemini_live', 'local_live']);
  assert.equal(put.body.data.engines.gpt_live_api.enabled, false);
  assert.equal(JSON.parse(readFileSync(paths.file, 'utf8')).mode, 'gpt_live_api');
  // Back to Local Live.
  put = await bridge.request(endpoint, { method: 'PUT', token: write, body: { mode: 'local_live' } });
  assert.equal(put.status, 200);
  assert.equal(put.body.data.mode, 'local_live');
  assert.equal(put.body.data.engine, 'local_live');
  assert.deepEqual(put.body.data.order, ['gemini_live', 'local_live']);
  // The OpenAI key reference still controls the legacy API engine status.
  writeFileSync(paths.file, JSON.stringify({ gpt_live_api: { enabled: true } }));
  for (const ref of ['"op://Agents/Example/field', '"opaque"', 'op://Other/Item/field']) {
    writeFileSync(paths.openaiEnvFile, `OPENAI_API_KEY=${ref}\n`);
    assert.equal((await bridge.request(endpoint, { token: read })).body.data.engines.gpt_live_api.enabled, false);
  }
  for (const quote of ['', "'", '"']) {
    writeFileSync(paths.openaiEnvFile, `OPENAI_API_KEY=${quote}op://Agents/OpenAI API LAA/credential${quote}\n`);
    assert.equal((await bridge.request(endpoint, { token: read })).body.data.engines.gpt_live_api.enabled, true);
  }
  // With the key reference the legacy API engine status is enabled, and the
  // mode still reads back; other fields are preserved.
  put = await bridge.request(endpoint, { method: 'PUT', token: write, body: { mode: 'gpt_live_api' } });
  assert.equal(put.status, 200);
  assert.equal(put.body.data.mode, 'gpt_live_api');
  assert.equal(put.body.data.engine, 'gpt_live_api');
  assert.deepEqual(put.body.data.order, ['gpt_live_api', 'gemini_live', 'local_live']);
  assert.deepEqual(put.body.data.engines.gpt_live_api, { enabled: true, model: 'gpt-live-1.2' });
  assert.equal(JSON.parse(readFileSync(paths.file, 'utf8')).gpt_live_api.enabled, true, 'other fields preserved');
  assert.doesNotMatch(JSON.stringify(put.body.data), /op:\/\/|credential/);
  put = await bridge.request(endpoint, { method: 'PUT', token: write, body: { mode: 'local_live' } });
  assert.equal(put.body.data.mode, 'local_live');
  assert.equal(put.body.data.engine, 'local_live');
  assert.deepEqual(put.body.data.order, ['gemini_live', 'local_live']);
});

test('a selected but unavailable API mode is not silently replaced by Local Live', () => {
  const resolved = resolveCallEngines({ mode: 'gpt_live_api' }, { openaiKeyReference: true });
  assert.equal(resolved.mode, 'gpt_live_api');
  assert.equal(resolved.engine, null);
  assert.equal(resolved.engines.gpt_live_api.code, 'switched_off');
  assert.equal(resolveCallEngines({ mode: 'bogus' }).mode, 'local_live');
});

test('GPT Live API session: status reports paid API disabled, billing api only, paid exchange denied before secrets or network', async (t) => {
  const calls = [];
  const events = [];
  const { bridge, paths, token, path, post } = await gptLiveBridge(t, {
    exchange: async (request) => { calls.push(request); return { ok: true, answered: true, status: 201, sessionId: 'sess_123', sdp: ANSWER }; },
    log: (entry) => events.push(entry),
  });
  const status = await bridge.request('/v1/calls/gpt-live/status?profile=laa-monet', { token });
  assert.equal(status.status, 200);
  assert.equal(status.body.data.available, false, 'subscription path never available through the Bridge');
  assert.equal(status.body.data.api.available, false, 'paid API is disabled');
  assert.equal(status.body.data.api.enabled, true, 'legacy API status still reports the key reference');
  assert.equal(status.body.data.api.selected, true);
  assert.equal(status.body.data.api.model, 'gpt-live-1.2');
  assert.match(status.body.data.api.reason, /有料通話は無効/);
  assert.equal((await bridge.request('/v1/calls/gpt-live/status?profile=laa-nobody', { token })).status, 400);
  assert.equal((await bridge.request(path, { method: 'POST', token, body: { sdp: OFFER } })).status, 400, 'billing must be named api');
  assert.equal((await bridge.request(path, { method: 'POST', token, body: { sdp: OFFER, billing: 'subscription' } })).status, 400);
  assert.equal((await bridge.request(path, { method: 'POST', token, body: { sdp: 'not-an-offer', billing: 'api' } })).status, 400);
  const denied = await post({ sdp: OFFER, billing: 'api', briefing: '社長と話す' });
  assert.equal(denied.status, 403);
  assert.equal(denied.body.error.code, 'gpt_live_api_unavailable');
  assert.equal(denied.body.error.retryable, false);
  assert.match(denied.body.error.message, /有料通話は無効/);
  assert.match(denied.body.error.message, /No other voice path was used/);
  assert.equal(calls.length, 0, 'paid exchange is never called');
  assert.throws(() => readFileSync(paths.usageFile), /ENOENT/, 'usage is not recorded');
  assert.equal(events.filter((entry) => entry.event === 'gpt_live_api_session_requested').length, 0);
  assert.equal(events.filter((entry) => entry.event === 'gpt_live_api_session_failed').length, 0);
  assert.equal(events.filter((entry) => entry.event === 'gpt_live_api_session_denied').length, 1);
  // Back on Local Live: the paid session is still refused without an exchange.
  writeFileSync(paths.file, JSON.stringify({ mode: 'local_live', gpt_live_api: { enabled: true } }));
  const off = await bridge.request(path, { method: 'POST', token, body: { sdp: OFFER, billing: 'api' } });
  assert.equal(off.status, 403);
  assert.equal(off.body.error.code, 'gpt_live_api_unavailable');
  assert.equal(calls.length, 0);
});

async function gptLiveBridge(t, { exchange, dailyCalls = 20, log = null } = {}) {
  const paths = files(t);
  writeFileSync(paths.file, JSON.stringify({ mode: 'gpt_live_api', gpt_live_api: { enabled: true, dailyCalls } }));
  writeFileSync(paths.openaiEnvFile, 'OPENAI_API_KEY=op://Agents/OpenAI API LAA/credential\n');
  const bridge = await startBridge({ calls: { ...paths, exchange }, log });
  t.after(() => bridge.close());
  const token = await bridge.token(['sessions:write', 'sessions:read']);
  const path = '/v1/calls/gpt-live/session?profile=laa-cto';
  const post = (body = { sdp: OFFER, billing: 'api' }, options = {}) =>
    bridge.request(path, { method: 'POST', token, body, ...options });
  return { bridge, paths, token, path, post };
}

test('paid GPT Live session is denied even when the subscription mode is selected without any API key reference', async (t) => {
  const paths = files(t);
  writeFileSync(paths.file, JSON.stringify({ mode: 'gpt_live_api' }));
  const calls = [];
  const bridge = await startBridge({ calls: { ...paths, exchange: async (request) => { calls.push(request); return { ok: true, answered: true, status: 201, sessionId: 'sess_123', sdp: ANSWER }; } } });
  t.after(() => bridge.close());
  const token = await bridge.token(['sessions:write', 'sessions:read']);
  const engine = (await bridge.request(endpoint, { token })).body.data;
  assert.equal(engine.mode, 'gpt_live_api');
  assert.equal(engine.engine, null);
  assert.equal(engine.engines.gpt_live_api.enabled, false);
  const path = '/v1/calls/gpt-live/session?profile=laa-cto';
  const denied = await bridge.request(path, { method: 'POST', token, body: { sdp: OFFER, billing: 'api' } });
  assert.equal(denied.status, 403);
  assert.equal(denied.body.error.code, 'gpt_live_api_unavailable');
  assert.equal(calls.length, 0);
  assert.throws(() => readFileSync(paths.usageFile), /ENOENT/);
});

test('classifyGptLiveApiFailure keeps only safe reason codes and never echoes secrets', () => {
  const quota = classifyGptLiveApiFailure({ status: 429, reasonCode: 'insufficient_quota', message: 'x' });
  assert.equal(quota.status, 429);
  assert.equal(quota.code, 'gpt_live_api_quota');
  assert.equal(quota.details.reasonCode, 'insufficient_quota');
  const unknown = classifyGptLiveApiFailure({ status: 429, reasonCode: 'org-secret-12345', message: 'x' });
  assert.equal(unknown.status, 429);
  assert.equal(unknown.code, 'gpt_live_api_quota');
  assert.equal(unknown.details, undefined);
  assert.doesNotMatch(JSON.stringify(unknown), /org-secret-12345/);
  const upstream = classifyGptLiveApiFailure({ status: 401, reasonCode: 'invalid_api_key', message: 'OpenAIがAPIキーを拒否しました（HTTP 401）。' });
  assert.equal(upstream.status, 502);
  assert.equal(upstream.code, 'gpt_live_api_failed');
  assert.equal(upstream.details.reasonCode, 'invalid_api_key');
});
