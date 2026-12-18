import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createServer } from 'node:http';
import { once } from 'node:events';
import { startBridge } from './helpers.mjs';
import { projectStaffVoice } from '../src/routes/calls-voice-settings.mjs';

const path = '/v1/calls/voice-settings';
const revision = 'v1:empty';
function axis(...ids) {
  return { configured_engine: ids[0], effective_engine: ids[0], next_call_engine: ids[0],
    state: 'active', runtime_engine: ids[0], runtime_verified: true,
    capabilities: ids.map(id => ({ id, local_only: true, available: true, model: '/private/host/file' })) };
}
function settings() {
  return { schema: 'laa.staff-voice-settings.v1', scope: 'staff_local_live', external_egress: false,
    revision, active_call: false, live_service: { reachable: true, ready: true, health: '/private/host/worker' },
    voice_slots: { total: 13, approved: 12, missing: ['cto'] }, tts: axis('qwen3', 'irodori'), stt: axis('whisper', 'haas') };
}

async function lab(t) {
  const state = { raw: settings(), requests: [], response: 200 };
  const host = createServer(async (req, res) => {
    assert.equal(req.url, '/v1/settings');
    assert.equal(req.headers.authorization, undefined);
    let body = '';
    for await (const chunk of req) body += chunk;
    const patch = body && JSON.parse(body);
    state.requests.push({ method: req.method, patch });
    if (state.response !== 200) {
      res.writeHead(state.response, { location: '/elsewhere' });
      return res.end(JSON.stringify({ error: '/private/host/failure' }));
    }
    if (!patch) return res.end(JSON.stringify(state.raw));
    for (const key of ['tts', 'stt']) if (patch[key]) {
      const channel = state.raw[key];
      channel.configured_engine = channel.next_call_engine = patch[key].engine;
      if (state.raw.active_call) {
        channel.state = 'pending'; channel.active_call_engine = channel.runtime_engine;
      } else channel.effective_engine = channel.runtime_engine = patch[key].engine;
    }
    state.raw.revision = 'v1:' + String(state.requests.length).padStart(16, '0');
    return res.end(JSON.stringify({ ok: true, settings: state.raw, details: '/private/host/file' }));
  });
  host.listen(0, '127.0.0.1'); await once(host, 'listening');
  t.after(() => host.close());
  const bridge = await startBridge({ calls: { speechPort: host.address().port } });
  t.after(bridge.close);
  const read = await bridge.token(['sessions:read']);
  const write = await bridge.token(['sessions:write']);
  const get = token => bridge.request(path, { token });
  const patch = (token, body) => bridge.request(path, { token, method: 'PATCH', body });
  return { state, host, read, write, get, patch };
}

test('enforced authentication, scopes, closed patch, revision and no arbitrary forwarding', async t => {
  const { state, read, write, get, patch } = await lab(t);
  const valid = { revision, stt: 'haas' };
  assert.equal((await get()).status, 401);
  assert.equal((await patch(null, valid)).status, 401);
  assert.equal((await get(write)).status, 403);
  assert.equal((await patch(read, valid)).status, 403);
  for (const body of [{}, [], { revision }, { tts: 'qwen3' }, { ...valid, revision: 'v1:abc' },
    { ...valid, stt: ['haas'] }, { ...valid, tts: 'whisper' }, { ...valid, url: 'http://invalid' },
    { ...valid, fallback: true }, { ...valid, model: 'other' }, { ...valid, tts: 'haru_live' }, { ...valid, stt: null }]) {
    assert.equal((await patch(write, body)).status, 400);
  }
  assert.equal(state.requests.length, 0);
  const initial = await get(read);
  assert.equal(initial.status, 200);
  assert.deepEqual(initial.body.data.missing, ['cto']);
  assert.doesNotMatch(JSON.stringify(initial.body), /private|health|worker|model/);
  const r = await patch(write, valid);
  assert.equal(r.status, 200);
  assert.equal(r.body.data.tts.saved, 'qwen3');
  assert.equal(r.body.data.stt.saved, 'haas');
  assert.deepEqual(state.requests.at(-1), { method: 'PATCH', patch: { expected_revision: revision,
    reject_if_overridden: true, stt: { engine: 'haas', fallback: false } } });
});

test('four independent combinations, pending switch, offline, stale revision and missing model', async t => {
  const { state, host, read, write, get, patch } = await lab(t);
  for (const tts of ['irodori', 'qwen3']) for (const stt of ['haas', 'whisper']) {
    const r = await patch(write, { revision: state.raw.revision, tts, stt });
    assert.equal(r.status, 200);
    const fresh = (await get(read)).body.data;
    assert.equal(fresh.tts.runtime, tts);
    assert.equal(fresh.stt.runtime, stt);
    assert.equal(fresh.stt.verified, true);
  }
  state.raw.active_call = true;
  const pending = (await patch(write, { revision: state.raw.revision, tts: 'irodori' })).body.data;
  assert.equal(pending.tts.state, 'pending');
  assert.equal(pending.tts.active, 'qwen3');
  assert.equal(pending.tts.next, 'irodori');
  assert.equal(pending.tts.saved, 'irodori');
  for (const code of [409, 422, 302, 500]) {
    state.response = code;
    const result = await patch(write, { revision, stt: 'haas' });
    assert.equal(result.status, [409, 422].includes(code) ? code : 503);
    assert.doesNotMatch(JSON.stringify(result.body), /private|host|worker/);
  }
  host.close(); host.closeAllConnections();
  assert.equal((await get(read)).status, 503);
});

test('malformed host data fails closed, fixed model and reason projection', () => {
  for (const bad of [{ external_egress: true }, { revision: '/private' }, { live_service: {} },
    { tts: { ...settings().tts, runtime_engine: 'other' } },
    { voice_slots: { total: 13, approved: 12, missing: ['private'] } }, { tts: axis('external') }]) {
    assert.throws(() => projectStaffVoice({ ...settings(), ...bad }), { status: 503 });
  }
  const raw = settings();
  Object.assign(raw.tts, { configured_engine: 'irodori', overridden_by_env: true, state: 'overridden' });
  assert.equal(projectStaffVoice(raw).tts.override, true);
  assert.equal(projectStaffVoice(raw).tts.effective, 'qwen3');
  Object.assign(raw.stt, { last_error: 'internal/path', state: 'unavailable', next_call_engine: null, runtime_engine: null });
  Object.assign(raw.stt.capabilities[1], { available: false, reason_code: 'model_not_installed' });
  const view = projectStaffVoice(raw);
  assert.equal(view.stt.reason, 'unavailable');
  assert.equal(view.stt.capabilities[1].reason, 'model_not_installed');
  assert.equal(view.stt.verified, false);
});
