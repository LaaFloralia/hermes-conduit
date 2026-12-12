// Independent acceptance tests for Campanula Voice Bridge translation & retirement contracts (c1-c4).
// Works cleanly against both baseline master (before /v1/voice/translate lands) and the
// translation-enabled bridge lineage (when POST /v1/voice/translate is mounted).
// Synthetic non-sensitive fixtures only; never contacts live Bridge or external APIs.

import assert from 'node:assert/strict';
import test from 'node:test';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { startBridge } from './helpers.mjs';
import { createVoiceWorker } from '../src/voice/worker.mjs';
import { voiceRoutes } from '../src/routes/voice.mjs';

const STUB = fileURLToPath(new URL('./fixtures/voice-worker-stub.mjs', import.meta.url));

function stubWorker(env = {}, options = {}) {
  return createVoiceWorker({
    command: process.execPath,
    args: [STUB],
    env: { PATH: process.env.PATH ?? '/usr/bin:/bin', ...env },
    requestTimeoutMs: 2000,
    coldTimeoutMs: 2000,
    killGraceMs: 300,
    restartDelayMs: 0,
    ...options,
  });
}

async function startVoiceBridge(t, { worker = null, scopes = ['voice:polish', 'voice:transcribe'], log = null } = {}) {
  const api = await startBridge({ voice: { worker, timeoutMs: 2000 }, log });
  t.after(async () => {
    await worker?.stop?.();
    await api.close();
  });
  const token = await api.token(scopes);
  return { api, token };
}

function markerDir(t) {
  const dir = mkdtempSync(join(tmpdir(), 'voice-translate-accept-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
}

const hasTranslateRoute = voiceRoutes({ worker: null }).some(
  (r) => r.method === 'POST' && r.path === '/v1/voice/translate',
);

test('c1/c3: polish and summarize migrate DeepSeek to Gemma 4 and reject unknown or TPC models', async (t) => {
  const logs = [];
  const { api, token } = await startVoiceBridge(t, {
    worker: stubWorker(),
    log: (entry) => logs.push(entry),
  });

  // Retired DeepSeek silently migrates to Gemma 4 on polish and summarize.
  for (const path of ['/v1/voice/polish', '/v1/voice/summarize']) {
    const marker = `NON_SENSITIVE_MIGRATION_FIXTURE_${path.slice(10)}`;
    const migrated = await api.request(path, {
      method: 'POST',
      token,
      body: { text: marker, language: 'ja', model: 'cf-deepseek-v4.1-flash' },
    });
    assert.equal(migrated.status, 200, `${path} should migrate retired DeepSeek`);
    assert.equal(migrated.body.data.model, 'cf-gemma-4-26b-a4b');
    assert.equal(JSON.stringify(logs).includes(marker), false, 'Bridge must never log request text');

    // Literal unknown/TPC models must be rejected with 400.
    for (const badModel of ['TPC', 'tpc', 'google-translate', 'unknown-provider']) {
      const rejected = await api.request(path, {
        method: 'POST',
        token,
        body: { text: 'テスト', language: 'ja', model: badModel },
      });
      assert.equal(rejected.status, 400, `${path} must reject model=${badModel}`);
    }
  }
});

test('c1/c2/c4: /v1/voice/translate contract (or explicit 404 when unmerged on baseline)', async (t) => {
  const logs = [];
  const { api, token } = await startVoiceBridge(t, {
    worker: stubWorker(),
    log: (entry) => logs.push(entry),
  });

  if (!hasTranslateRoute) {
    // Baseline master does not yet mount /v1/voice/translate: it must return 404,
    // never silently fall through to /v1/voice/polish or return 200.
    const res = await api.request('/v1/voice/translate', {
      method: 'POST',
      token,
      body: { text: 'こんにちは', targetLanguage: 'en', sourceLanguage: 'ja', consentGranted: true },
    });
    assert.equal(res.status, 404);
    return;
  }

  // Auth and scope enforcement
  assert.equal((await api.request('/v1/voice/translate', {
    method: 'POST',
    body: { text: 'こんにちは', targetLanguage: 'en', consentGranted: true },
  })).status, 401);

  const transcribeOnly = await api.token(['voice:transcribe']);
  assert.equal((await api.request('/v1/voice/translate', {
    method: 'POST',
    token: transcribeOnly,
    body: { text: 'こんにちは', targetLanguage: 'en', consentGranted: true },
  })).status, 403);

  // Consent enforcement
  for (const consentBody of [
    { text: 'こんにちは', targetLanguage: 'en' },
    { text: 'こんにちは', targetLanguage: 'en', consentGranted: false },
    { text: 'こんにちは', targetLanguage: 'en', consentGranted: 'true' },
  ]) {
    const denied = await api.request('/v1/voice/translate', { method: 'POST', token, body: consentBody });
    assert.equal(denied.status, 400);
    assert.equal(denied.body.error.code, 'consent_required');
  }

  // Bidirectional JA <-> EN + zh/zh-Hant, distinct from input, no text logged
  const pairs = [
    { text: '本日の会議は10時開始です。', sourceLanguage: 'ja', targetLanguage: 'en' },
    { text: 'The verification check succeeded.', sourceLanguage: 'en', targetLanguage: 'ja' },
    { text: 'Hello world', sourceLanguage: 'auto', targetLanguage: 'zh-Hant' },
  ];
  for (const pair of pairs) {
    const res = await api.request('/v1/voice/translate', {
      method: 'POST',
      token,
      body: { ...pair, provider: 'google-translate', consentGranted: true },
    });
    assert.equal(res.status, 200, JSON.stringify(pair));
    assert.notEqual(res.body.data.text, pair.text, 'Translation output must differ from raw passthrough');
    assert.equal(res.body.data.provider, 'google-translate');
    assert.equal(res.body.data.model, 'google-translate-v3');
    assert.equal(res.body.data.targetLanguage, pair.targetLanguage);
    assert.equal(JSON.stringify(logs).includes(pair.text), false);
  }

  // Reject disallowed providers, invalid languages, empty text, oversized payloads, unknown keys
  for (const bad of [
    { text: 'Hello', targetLanguage: 'ja', provider: 'deepseek', consentGranted: true },
    { text: 'Hello', targetLanguage: 'ja', provider: 'TPC', consentGranted: true },
    { text: 'Hello', targetLanguage: 'ja', provider: 'cf-gemma-4-26b-a4b', consentGranted: true },
    { text: 'Hello', targetLanguage: 'xx', consentGranted: true },
    { text: 'Hello', targetLanguage: 'ja', sourceLanguage: 'xx', consentGranted: true },
    { text: '   \n  ', targetLanguage: 'ja', consentGranted: true },
    { text: 'x'.repeat(4001), targetLanguage: 'ja', consentGranted: true },
    { text: 'Hello', targetLanguage: 'ja', consentGranted: true, unexpected: true },
  ]) {
    const res = await api.request('/v1/voice/translate', { method: 'POST', token, body: bad });
    assert.equal(res.status, 400, JSON.stringify(bad));
  }
});

test('c2: translation worker quota, unavailability, and malformed replies never turn into HTTP 200', async (t) => {
  if (!hasTranslateRoute) return;

  const dir = markerDir(t);
  const quotaBridge = await startVoiceBridge(t, {
    worker: stubWorker({ STUB_ONCE: 'quota_exceeded', STUB_ONCE_FILE: join(dir, 'q') }),
  });
  const quotaRes = await quotaBridge.api.request('/v1/voice/translate', {
    method: 'POST',
    token: quotaBridge.token,
    body: { text: 'Hello', targetLanguage: 'ja', sourceLanguage: 'en', consentGranted: true },
  });
  assert.equal(quotaRes.status, 429);
  assert.equal(quotaRes.body.error.code, 'translate_quota_exceeded');

  const unavailBridge = await startVoiceBridge(t, {
    worker: stubWorker({ STUB_ONCE: 'unavailable', STUB_ONCE_FILE: join(dir, 'u') }),
  });
  const unavailRes = await unavailBridge.api.request('/v1/voice/translate', {
    method: 'POST',
    token: unavailBridge.token,
    body: { text: 'Hello', targetLanguage: 'ja', sourceLanguage: 'en', consentGranted: true },
  });
  assert.equal(unavailRes.status, 503);
  assert.equal(unavailRes.body.error.code, 'translate_unavailable');

  // Empty/nothing/NUL-byte worker replies must fail with 503 (never silent passthrough).
  for (const badReply of [
    { ok: true, text: '   ', provider: 'google-translate', model: 'google-translate-v3', targetLanguage: 'ja' },
    { ok: true, nothing: true, provider: 'google-translate', model: 'google-translate-v3', targetLanguage: 'ja' },
    { ok: true, text: 'bad\u0000text', provider: 'google-translate', model: 'google-translate-v3', targetLanguage: 'ja' },
  ]) {
    const badBridge = await startVoiceBridge(t, {
      worker: stubWorker({ STUB_REPLY: JSON.stringify(badReply) }),
    });
    const badRes = await badBridge.api.request('/v1/voice/translate', {
      method: 'POST',
      token: badBridge.token,
      body: { text: 'Hello', targetLanguage: 'ja', sourceLanguage: 'en', consentGranted: true },
    });
    assert.equal(badRes.status, 503, JSON.stringify(badReply));
    assert.equal(badRes.body.error.code, 'voice_bad_reply', JSON.stringify(badReply));
  }
});
