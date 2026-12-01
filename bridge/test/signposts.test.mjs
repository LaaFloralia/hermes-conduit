import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, readFileSync, statSync } from 'node:fs';
import { join } from 'node:path';
import { startBridge } from './helpers.mjs';

test('signposts: accepts batch, writes 0600 JSONL with UTC/JST and optional correlation hops', async (t) => {
  const fixedNow = Date.parse('2026-11-29T12:34:56.789Z');
  const api = await startBridge({ now: () => fixedNow });
  t.after(() => api.close());
  const token = await api.token(['sessions:read', 'sessions:write']);

  const payload = {
    items: [
      {
        ts: '2026-11-29T12:34:56.100Z',
        app: 'hortensia',
        surface: 'hortensia.chat.first_token',
        duration_ms: 412.5,
        platform: 'macos',
        outcome: 'ok',
        corr_id: 'corr_abc_123',
        session_digest: '0123456789abcdef',
        hops: { conduit_send_epoch_ms: 1795955696100, ws_first_text_ms: 412.5 },
      },
      {
        ts: '2026-11-29T12:34:56.200Z',
        app: 'hortensia',
        surface: 'hortensia.work.fmp',
        duration_ms: 95.0,
        platform: 'ios',
        outcome: 'ok',
      },
    ],
  };

  const res = await api.request('/v1/signposts', { method: 'POST', token, body: payload });
  assert.equal(res.status, 200);
  assert.deepEqual(res.body.data, { accepted: 2 });

  const file = join(api.stateDir, 'signposts', 'hortensia.jsonl');
  assert.equal(statSync(join(api.stateDir, 'signposts')).mode & 0o777, 0o700);
  assert.equal(statSync(file).mode & 0o777, 0o600);
  const rows = readFileSync(file, 'utf8').trim().split('\n').map((line) => JSON.parse(line));
  assert.equal(rows.length, 2);
  assert.equal(rows[0].corr_id, 'corr_abc_123');
  assert.equal(rows[0].session_digest, '0123456789abcdef');
  assert.deepEqual(rows[0].hops, { conduit_send_epoch_ms: 1795955696100, ws_first_text_ms: 412.5 });
  assert.equal(rows[0].bridge_recv_epoch_ms, fixedNow);
  assert.equal(rows[0].bridge_recv_utc, '2026-11-29T12:34:56.789Z');
  assert.equal(rows[0].bridge_recv_jst, '2026-11-29T21:34:56.789+09:00');
  assert.match(rows[0].device_id, /^dev_[0-9a-f]+$/);
});

test('signposts: voice-only devices may submit campanula items only', async (t) => {
  const api = await startBridge();
  t.after(() => api.close());
  const campanula = {
    ts: '2026-12-01T06:00:00.000Z',
    app: 'campanula',
    surface: 'campanula.candidate.latency',
    duration_ms: 12.5,
    platform: 'ios',
    outcome: 'ok',
  };
  const hortensia = {
    ts: '2026-12-01T06:00:01.000Z',
    app: 'hortensia',
    surface: 'hortensia.work.fmp',
    duration_ms: 95,
    platform: 'ios',
    outcome: 'ok',
  };
  const polish = await api.token(['voice:polish']);
  const signpostsDir = join(api.stateDir, 'signposts');
  const campanulaFile = join(signpostsDir, 'campanula.jsonl');
  const lines = () => readFileSync(campanulaFile, 'utf8').trim().split('\n').length;

  let res = await api.request('/v1/signposts', { method: 'POST', token: polish, body: { items: [hortensia] } });
  assert.deepEqual([res.status, res.body.error.code], [403, 'insufficient_scope']);
  assert.equal(existsSync(signpostsDir), false);

  res = await api.request('/v1/signposts', { method: 'POST', token: polish, body: { items: [campanula, hortensia] } });
  assert.deepEqual([res.status, res.body.error.code], [403, 'insufficient_scope']);
  assert.equal(existsSync(signpostsDir), false);

  res = await api.request('/v1/signposts', { method: 'POST', token: polish, body: { items: [campanula] } });
  assert.deepEqual([res.status, res.body.data], [200, { accepted: 1 }]);
  assert.equal(lines(), 1);
  assert.equal(existsSync(join(signpostsDir, 'hortensia.jsonl')), false);

  const transcribe = await api.token(['voice:transcribe']);
  res = await api.request('/v1/signposts', { method: 'POST', token: transcribe, body: { items: [campanula] } });
  assert.deepEqual([res.status, res.body.data], [200, { accepted: 1 }]);
  assert.equal(lines(), 2);

  const broader = await api.token(['voice:polish', 'sessions:read']);
  res = await api.request('/v1/signposts', { method: 'POST', token: broader, body: { items: [campanula] } });
  assert.deepEqual([res.status, res.body.error.code], [403, 'insufficient_scope']);
  assert.equal(lines(), 2);
});

test('signposts: rejects malformed payloads, unknown apps, bad scopes and unauthenticated callers', async (t) => {
  const api = await startBridge();
  t.after(() => api.close());
  const token = await api.token(['sessions:read', 'sessions:write']);
  const readOnly = await api.token(['sessions:read']);
  const validItem = {
    ts: '2026-11-29T12:34:56Z',
    app: 'hortensia',
    surface: 'hortensia.work.fmp',
    duration_ms: 10,
    platform: 'macos',
    outcome: 'ok',
  };

  for (const [body, code] of [
    [{ items: [] }, 'signposts_items_invalid'],
    [{ items: [{ ...validItem, app: 'unknown-app' }] }, 'signpost_app_invalid'],
    [{ items: [{ ...validItem, surface: '../escape' }] }, 'signpost_surface_invalid'],
    [{ items: [{ ...validItem, duration_ms: -1 }] }, 'signpost_duration_invalid'],
    [{ items: [{ ...validItem, platform: 'android' }] }, 'signpost_platform_invalid'],
    [{ items: [{ ...validItem, outcome: 'weird' }] }, 'signpost_outcome_invalid'],
    [{ items: [{ ...validItem, hops: { msg: 'text not allowed' } }] }, 'signpost_hops_invalid'],
  ]) {
    const res = await api.request('/v1/signposts', { method: 'POST', token, body });
    assert.deepEqual([res.status, res.body.error.code], [400, code]);
  }
  assert.equal((await api.request('/v1/signposts', { method: 'POST', token: readOnly, body: { items: [validItem] } })).status, 403);
  assert.equal((await api.request('/v1/signposts', { method: 'POST', body: { items: [validItem] } })).status, 401);
});
