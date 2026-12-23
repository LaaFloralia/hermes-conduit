import { test } from 'node:test';
import { createServer } from 'node:http';
import { once } from 'node:events';
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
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

test('staff phone mode: local_live default, gpt_live_api selectable only when switched on with the OpenAI key reference', async (t) => {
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
  // Not switched on yet: refused, nothing written.
  let refused = await bridge.request(endpoint, { method: 'PUT', token: write, body: { mode: 'gpt_live_api' } });
  assert.equal(refused.status, 409);
  assert.equal(refused.body.error.code, 'engine_unavailable');
  // Switched on but no OpenAI key reference: still refused.
  writeFileSync(paths.file, JSON.stringify({ gpt_live_api: { enabled: true } }));
  refused = await bridge.request(endpoint, { method: 'PUT', token: write, body: { mode: 'gpt_live_api' } });
  assert.equal(refused.status, 409);
  for (const ref of ['"op://Agents/Example/field', '"opaque"', 'op://Other/Item/field']) {
    writeFileSync(paths.openaiEnvFile, `OPENAI_API_KEY=${ref}\n`);
    assert.equal((await bridge.request(endpoint, { token: read })).body.data.engines.gpt_live_api.enabled, false);
  }
  for (const quote of ['', "'", '"']) {
    writeFileSync(paths.openaiEnvFile, `OPENAI_API_KEY=${quote}op://Agents/OpenAI API LAA/credential${quote}\n`);
    assert.equal((await bridge.request(endpoint, { token: read })).body.data.engines.gpt_live_api.enabled, true);
  }
  // Both modes selectable and read back.
  let put = await bridge.request(endpoint, { method: 'PUT', token: write, body: { mode: 'gpt_live_api' } });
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
  assert.equal(resolved.engine, null);
  assert.equal(resolved.engines.gpt_live_api.code, 'switched_off');
  assert.equal(resolveCallEngines({ mode: 'bogus' }).mode, 'local_live');
});

test('GPT Live API session: status, billing api only, daily cap, refund on refusal, no key in responses', async (t) => {
  const paths = files(t);
  writeFileSync(paths.file, JSON.stringify({ mode: 'gpt_live_api', gpt_live_api: { enabled: true, dailyCalls: 2, voice: 'cedar' } }));
  writeFileSync(paths.openaiEnvFile, 'OPENAI_API_KEY=op://Agents/OpenAI API LAA/credential\n');
  const calls = [];
  let reply = { ok: true, answered: true, status: 201, sessionId: 'sess_123', sdp: ANSWER };
  const bridge = await startBridge({ calls: { ...paths, exchange: async (request) => { calls.push(request); return reply; } } });
  t.after(() => bridge.close());
  const write = await bridge.token(['sessions:write', 'sessions:read']);
  const status = await bridge.request('/v1/calls/gpt-live/status?profile=laa-monet', { token: write });
  assert.equal(status.status, 200);
  assert.equal(status.body.data.available, false, 'subscription path never available');
  assert.equal(status.body.data.api.available, true);
  assert.equal(status.body.data.api.model, 'gpt-live-1.2');
  assert.equal((await bridge.request('/v1/calls/gpt-live/status?profile=laa-nobody', { token: write })).status, 400);
  const path = '/v1/calls/gpt-live/session?profile=laa-cto';
  assert.equal((await bridge.request(path, { method: 'POST', token: write, body: { sdp: OFFER } })).status, 400, 'billing must be named api');
  assert.equal((await bridge.request(path, { method: 'POST', token: write, body: { sdp: OFFER, billing: 'subscription' } })).status, 400);
  const ok = await bridge.request(path, { method: 'POST', token: write, body: { sdp: OFFER, billing: 'api', briefing: '社長と話す' } });
  assert.equal(ok.status, 200);
  assert.deepEqual(ok.body.data, { ok: true, auth: 'api', session: { id: 'sess_123' }, transport: { type: 'webrtc', sdp: ANSWER },
    source: 'bridge', model: 'gpt-live-1.2', voice: 'cedar', briefing_applied: true, greeting_applied: false });
  assert.equal(calls[0].session.model, 'gpt-live-1.2');
  assert.match(calls[0].session.instructions, /社長と話す/);
  assert.match(calls[0].session.instructions, /do not speak first/);
  // A refusal before any 2xx gives the slot back.
  reply = { ok: false, answered: false, status: 429, code: 'http_429', message: 'OpenAIの利用上限または残高不足です（HTTP 429）。' };
  const refused = await bridge.request(path, { method: 'POST', token: write, body: { sdp: OFFER, billing: 'api' } });
  assert.equal(refused.status, 429);
  assert.equal(refused.body.error.code, 'gpt_live_api_quota');
  assert.equal(refused.body.error.retryable, false);
  assert.match(refused.body.error.message, /No other voice path was used/);
  assert.equal(JSON.parse(readFileSync(paths.usageFile, 'utf8')).calls, 1);
  reply = { ok: true, answered: true, status: 201, sessionId: 'sess_456', sdp: ANSWER };
  assert.equal((await bridge.request(path, { method: 'POST', token: write, body: { sdp: OFFER, billing: 'api' } })).status, 200);
  // Daily cap reached.
  const capped = await bridge.request(path, { method: 'POST', token: write, body: { sdp: OFFER, billing: 'api' } });
  assert.equal(capped.status, 403);
  assert.equal(capped.body.error.code, 'gpt_live_api_unavailable');
  assert.equal(calls.length, 3);
  // Back on Local Live: the API session is refused without an exchange.
  writeFileSync(paths.file, JSON.stringify({ mode: 'local_live', gpt_live_api: { enabled: true } }));
  writeFileSync(paths.usageFile, '{}');
  const off = await bridge.request(path, { method: 'POST', token: write, body: { sdp: OFFER, billing: 'api' } });
  assert.equal(off.status, 403);
  assert.equal(calls.length, 3);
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

test('GPT Live API 429: quota and rate-limit reasons keep 429 and roll back the slot', async (t) => {
  const events = [];
  let reply = { ok: false, answered: false, status: 429, code: 'http_429', reasonCode: 'insufficient_quota',
    message: 'OpenAI APIの残高不足または利用上限に達しています（HTTP 429）。' };
  const { paths, post } = await gptLiveBridge(t, { exchange: async () => reply, log: (entry) => events.push(entry) });

  // a) insufficient_quota
  let res = await post();
  assert.equal(res.status, 429);
  assert.equal(res.body.error.code, 'gpt_live_api_quota');
  assert.equal(res.body.error.retryable, false);
  assert.equal(res.body.error.details.reasonCode, 'insufficient_quota');
  assert.match(res.body.error.message, /No other voice path was used/);
  assert.equal(JSON.parse(readFileSync(paths.usageFile, 'utf8')).calls, 0, 'usage rolled back');

  // b) billing_hard_limit_reached
  reply = { ...reply, reasonCode: 'billing_hard_limit_reached' };
  res = await post();
  assert.equal(res.status, 429);
  assert.equal(res.body.error.code, 'gpt_live_api_quota');
  assert.equal(res.body.error.retryable, false);
  assert.equal(res.body.error.details.reasonCode, 'billing_hard_limit_reached');

  // c) rate_limit_exceeded
  reply = { ...reply, reasonCode: 'rate_limit_exceeded' };
  res = await post();
  assert.equal(res.status, 429);
  assert.equal(res.body.error.code, 'gpt_live_api_rate_limited');
  assert.equal(res.body.error.retryable, false);
  assert.equal(res.body.error.details.reasonCode, 'rate_limit_exceeded');
  assert.match(res.body.error.message, /No other voice path was used/);

  const warns = events.filter((entry) => entry.event === 'gpt_live_api_session_failed');
  assert.deepEqual(warns.map((w) => [w.reasonCode, w.bridgeCode]), [
    ['insufficient_quota', 'gpt_live_api_quota'],
    ['billing_hard_limit_reached', 'gpt_live_api_quota'],
    ['rate_limit_exceeded', 'gpt_live_api_rate_limited'],
  ]);
});

test('GPT Live API 429: unknown or sensitive reason codes are never echoed', async (t) => {
  const events = [];
  let reply = { ok: false, answered: false, status: 429, code: 'http_429', reasonCode: 'org-secret-12345',
    message: 'OpenAI APIの利用上限または残高不足です（HTTP 429）。' };
  const { post } = await gptLiveBridge(t, { exchange: async () => reply, log: (entry) => events.push(entry) });
  for (const secret of ['org-secret-12345', 'sk-test']) {
    reply = { ...reply, reasonCode: secret };
    const res = await post();
    assert.equal(res.status, 429);
    assert.equal(res.body.error.code, 'gpt_live_api_quota');
    assert.equal(res.body.error.retryable, false);
    assert.equal(res.body.error.details, undefined);
    assert.doesNotMatch(JSON.stringify(res.body), new RegExp(secret));
  }
  const warns = events.filter((entry) => entry.event === 'gpt_live_api_session_failed');
  assert.equal(warns.length, 2);
  for (const warn of warns) assert.equal(warn.reasonCode, null);
  assert.doesNotMatch(JSON.stringify(events), /org-secret-12345|sk-test/);
});

test('GPT Live API upstream 401 is a 502, never the Bridge device-auth 401', async (t) => {
  const events = [];
  const reply = { ok: false, answered: false, status: 401, code: 'http_401', reasonCode: 'invalid_api_key',
    message: 'OpenAIがAPIキーを拒否しました（HTTP 401）。' };
  const { post } = await gptLiveBridge(t, { exchange: async () => reply, log: (entry) => events.push(entry) });
  const res = await post();
  assert.equal(res.status, 502);
  assert.equal(res.body.error.code, 'gpt_live_api_failed');
  assert.equal(res.body.error.retryable, false);
  assert.equal(res.body.error.details.reasonCode, 'invalid_api_key');
  assert.match(res.body.error.message, /No other voice path was used/);
  const warn = events.find((entry) => entry.event === 'gpt_live_api_session_failed');
  assert.equal(warn.status, 401);
  assert.equal(warn.bridgeCode, 'gpt_live_api_failed');
});

test('GPT Live API: a client abort during the exchange logs the real 429 status, not 200', async (t) => {
  const events = [];
  let release;
  const gate = new Promise((resolve) => { release = resolve; });
  let entered;
  const started = new Promise((resolve) => { entered = resolve; });
  const exchange = async () => {
    entered();
    await gate;
    return { ok: false, answered: false, status: 429, code: 'http_429', reasonCode: 'insufficient_quota',
      message: 'OpenAI APIの残高不足または利用上限に達しています（HTTP 429）。' };
  };
  const { bridge, path, token } = await gptLiveBridge(t, { exchange, log: (entry) => events.push(entry) });
  const controller = new AbortController();
  const pending = bridge.request(path, { method: 'POST', token, body: { sdp: OFFER, billing: 'api' }, signal: controller.signal });
  await started;
  controller.abort();
  await pending.catch(() => {});
  await new Promise((resolve) => setTimeout(resolve, 150));
  release();
  const deadline = Date.now() + 2000;
  let info;
  while (Date.now() < deadline) {
    info = events.find((entry) => entry.level === 'info' && entry.path === '/v1/calls/gpt-live/session');
    if (info) break;
    await new Promise((resolve) => setTimeout(resolve, 20));
  }
  assert.ok(info, 'request logged');
  assert.equal(info.status, 429);
  assert.equal(info.code, 'gpt_live_api_quota');
  assert.equal(info.clientClosed, true);
});
