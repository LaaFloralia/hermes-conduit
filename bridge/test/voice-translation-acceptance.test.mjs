// Acceptance tests for Campanula Voice Bridge retirement & route boundaries.
// Verifies DeepSeek retirement migration to Gemma 4, Gemini Transcribe 1/Live 1 relay,
// rejection of unknown/retired IDs, and removal of the unrequested /v1/voice/translate route.
// Synthetic non-sensitive fixtures only; never contacts live Bridge or external APIs.

import assert from 'node:assert/strict';
import test from 'node:test';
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

test('polish and summarize migrate DeepSeek to Gemma 4 and reject unknown models', async (t) => {
  const logs = [];
  const { api, token } = await startVoiceBridge(t, {
    worker: stubWorker(),
    log: (entry) => logs.push(entry),
  });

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

test('transcribe accepts Gemini Transcribe 1 and Live 1 while /v1/voice/translate stays removed (404)', async (t) => {
  const hasTranslateRoute = voiceRoutes({ worker: null }).some(
    (r) => r.method === 'POST' && r.path === '/v1/voice/translate',
  );
  assert.equal(hasTranslateRoute, false, '/v1/voice/translate must not be mounted');

  const { api, token } = await startVoiceBridge(t, {
    worker: stubWorker({ STUB_ECHO_TRANSCRIBE: '1' }),
  });

  const translateRes = await api.request('/v1/voice/translate', {
    method: 'POST',
    token,
    body: { text: 'こんにちは', targetLanguage: 'en', sourceLanguage: 'ja', consentGranted: true },
  });
  assert.equal(translateRes.status, 404);

  const nonSilentPcm = Buffer.alloc(640, 0x2a).toString('base64');
  for (const model of ['gemini-transcribe-1', 'gemini-transcribe-live-1', 'haas-ja-v1.0-q8_0', 'haas-ja-v1.5-q8_0']) {
    const res = await api.request('/v1/voice/transcribe', {
      method: 'POST',
      token,
      body: { pcm16: nonSilentPcm, sampleRate: 16000, language: 'ja', model },
    });
    assert.equal(res.status, 200, `transcribe should accept ${model}`);
    assert.equal(res.body.data.model, model === 'haas-ja-v1.0-q8_0' ? 'haas-ja-v1.5-q8_0' : model);
  }
});
