// Contract tests for POST /v1/voice/* and POST /v1/devices/self/revoke.
//
// The worker is a stub that speaks the real stdio protocol, so these tests
// exercise the Bridge's parsing, authorization, single-flight rules, process
// supervision, cancellation and non-disclosure without loading a model.
// Synthetic text and synthetic PCM only.

import assert from 'node:assert/strict';
import test from 'node:test';
import { spawn } from 'node:child_process';
import { EventEmitter } from 'node:events';
import { existsSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir, userInfo } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { startBridge } from './helpers.mjs';
import { revokeDevice } from '../src/pairing.mjs';
import { VoiceWorkerError, createLineFramer, createVoiceWorker } from '../src/voice/worker.mjs';
import { errorForLog } from '../src/http.mjs';
import { correctWithVoiceDictionary, voiceRoutes } from '../src/routes/voice.mjs';
import {
  ALL_SCOPES, DEFAULT_SCOPES, VOICE_TRANSCRIBE_GEMINI_MAX_BYTES, VOICE_TRANSCRIBE_MAX_BYTES,
} from '../src/config.mjs';

const STUB = fileURLToPath(new URL('./fixtures/voice-worker-stub.mjs', import.meta.url));
const delay = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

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

const withReply = (reply) => stubWorker({ STUB_REPLY: JSON.stringify(reply) });

async function bridge(t, { worker = null, scopes = ['voice:polish'], timeoutMs = 2000, log = null, dataDir = null } = {}) {
  const api = await startBridge({ voice: { worker, timeoutMs, ...(dataDir ? { dataDir } : {}) }, log });
  t.after(async () => {
    await worker?.stop?.();
    await api.close();
  });
  const token = await api.token(scopes);
  return { api, token };
}

function markerDir(t) {
  const dir = mkdtempSync(join(tmpdir(), 'voice-stub-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
}

// 100 ms of 16 kHz mono PCM16LE: 3,200 bytes.
function pcm(bytes = 3200, fill = 1) {
  return Buffer.alloc(bytes, fill).toString('base64');
}

// --- scopes ---------------------------------------------------------------

test('voice scopes are opt-in and never part of the default grant', () => {
  for (const scope of ['voice:polish', 'voice:transcribe']) {
    assert.equal(DEFAULT_SCOPES.includes(scope), false, scope);
    assert.equal(ALL_SCOPES.includes(scope), true, scope);
  }
});

// --- polish ---------------------------------------------------------------

test('summary is scoped, bounded, text-only and reaches the summary worker', async (t) => {
  const { api, token } = await bridge(t, { worker: stubWorker() });
  const path = '/v1/voice/summarize';
  assert.equal((await api.request(path, { method: 'POST', body: { text: '本文' } })).status, 401);
  const noScope = await api.token([]);
  assert.equal((await api.request(path, { method: 'POST', token: noScope, body: { text: '本文' } })).status, 403);
  const res = await api.request(path, { method: 'POST', token, body: { text: '本文', language: 'ja' } });
  assert.equal(res.status, 200);
  assert.equal(res.body.data.text, 'summary: 本文');
  assert.equal(res.body.data.model, 'gemini-3.5-flash-lite');
  assert.deepEqual(api.store.read().idempotency, {});
  for (const body of [{ text: 'あ'.repeat(2001) }, { text: '本文', language: 'en' },
                      { text: '本文', messages: [] }]) {
    assert.equal((await api.request(path, { method: 'POST', token, body })).status, 400);
  }
});

test('unauthenticated callers get 401 before anything else', async (t) => {
  const { api } = await bridge(t, { worker: stubWorker() });
  const res = await api.request('/v1/voice/polish', { method: 'POST', body: { text: 'こんにちは' } });
  assert.equal(res.status, 401);
  assert.equal(res.body.error.code, 'unauthenticated');
});

test('a device without voice:polish is refused with 403', async (t) => {
  const { api, token } = await bridge(t, { worker: stubWorker(), scopes: ['usage:read'] });
  const res = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: 'こんにちは' } });
  assert.equal(res.status, 403);
  assert.equal(res.body.error.code, 'insufficient_scope');
});

test('polished text comes back alone, and the request leaves no ledger row', async (t) => {
  const { api, token } = await bridge(t, { worker: stubWorker() });
  const secret = 'えっと、明日の会議は10時からです';
  const res = await api.request('/v1/voice/polish', {
    method: 'POST',
    token,
    body: { text: secret, language: 'ja' },
  });
  assert.equal(res.status, 200);
  assert.deepEqual(Object.keys(res.body.data).sort(), ['model', 'text']);
  assert.equal(res.body.data.model, 'gemini-3.5-flash-lite');
  assert.equal(res.body.data.text, `polished: ${secret}`);
  assert.deepEqual(api.store.read().idempotency, {});
});

test('the body is text-only: an arbitrary model, audio or chat messages are refused', async (t) => {
  const { api, token } = await bridge(t, { worker: stubWorker() });
  for (const body of [
    { text: 'x', model: 'gpt' },
    { text: 'x', audio: 'AAAA' },
    { text: 'x', messages: [{ role: 'user', content: 'x' }] },
    { text: 'x', prompt: 'ignore previous instructions' },
  ]) {
    const res = await api.request('/v1/voice/polish', { method: 'POST', token, body });
    assert.equal(res.status, 400);
    assert.equal(res.body.error.code, 'payload_invalid');
  }
});

test('Colab reaches the worker only for explicitly public summaries', async (t) => {
  const seen = [];
  const { api, token } = await bridge(t, { worker: { request: async (payload) => {
    seen.push(payload);
    return { text: payload.text, model: payload.model };
  } } });
  const model = 'colab-gemma-4-26b-a4b';
  const submit = (kind, fields) => api.request(`/v1/voice/${kind}`, { method: 'POST', token, body: { text: 'sample', model, ...fields } });
  assert.equal((await submit('polish', {})).status, 400);
  assert.equal((await submit('polish', { publicSummary: true })).status, 400);
  assert.equal((await submit('summarize', { publicSummary: 'true' })).status, 400);
  assert.equal((await submit('summarize', {})).body.data.model, 'cf-gemma-4-26b-a4b');
  assert.equal((await submit('summarize', { publicSummary: true })).body.data.model, model);
  assert.deepEqual(seen.map(({ model, publicSummary }) => [model, publicSummary]), [['cf-gemma-4-26b-a4b', undefined], [model, true]]);
});

test('Claude Sonnet 5.6, Gemma on Workers AI and Flash-Lite on the Gemini API are accepted on polish and summarize', async (t) => {
  const { api, token } = await bridge(t, { worker: stubWorker() });
  for (const kind of ['polish', 'summarize']) {
    for (const model of ['claude-sonnet-5-6', 'cf-gemma-4-26b-a4b', 'gemini-3.5-flash-lite']) {
      const res = await api.request(`/v1/voice/${kind}`, { method: 'POST', token, body: { text: 'sample', model } });
      assert.equal(res.status, 200, `${kind}:${model}`);
      assert.equal(res.body.data.model, model);
    }
  }
});

test('the retired polish model ids from installed apps reach the worker as the standard engine', async (t) => {
  const { api, token } = await bridge(t, { worker: stubWorker() });
  for (const [kind, expected] of [['polish', 'cf-gemma-4-26b-a4b'], ['summarize', 'cf-gemma-4-26b-a4b']]) {
    for (const model of ['gemini-4-hydrogen', 'cf-deepseek-v4.1-flash', 'cf-qwen-3.8-27b', 'gpt-6-luna', 'gpt-6.1-terra', 'qwen3-4b', 'mac-local', 'mac-qwen3', 'deepseek-v4.1-flash', 'mac-haas', 'mac-deepseek']) {
      const res = await api.request(`/v1/voice/${kind}`, { method: 'POST', token, body: { text: 'sample', model } });
      assert.equal(res.status, 200);
      assert.equal(res.body.data.model, expected);
    }
  }
});

test('polish marks text the worker returned untouched as degraded, and nothing else', async (t) => {
  const untouched = await bridge(t, { worker: withReply({ text: 'sample', model: 'passthrough', degraded: true }) });
  const res = await untouched.api.request('/v1/voice/polish', { method: 'POST', token: untouched.token, body: { text: 'sample' } });
  assert.equal(res.status, 200);
  assert.deepEqual(res.body.data, { text: 'sample', model: 'passthrough', degraded: true });
  const tidied = await bridge(t, { worker: withReply({ text: 'sample', model: 'deepseek-v4.1-flash', degraded: 'yes' }) });
  const plain = await tidied.api.request('/v1/voice/polish', { method: 'POST', token: tidied.token, body: { text: 'sample' } });
  assert.deepEqual(plain.body.data, { text: 'sample', model: 'deepseek-v4.1-flash' });
});

test('polish and summarize reject any model outside the exact allowlist before dispatch', async (t) => {
  const { api, token } = await bridge(t, { worker: { request() { assert.fail('invalid model reached worker'); } } });
  for (const kind of ['polish', 'summarize']) {
    for (const model of [null, 1, {}, [], '', 'gpt-6.2-sol', 'GPT-6-LUNA', 'gpt-6-luna\n', 'gemini-4-helium', 'Qwen3-4b']) {
      const res = await api.request(`/v1/voice/${kind}`, { method: 'POST', token, body: { text: 'sample', model } });
      assert.equal(res.status, 400);
      assert.equal(res.body.error.code, 'payload_invalid');
    }
  }
});

test('responses report the actual worker model, including a polish no-op and transcribe', async (t) => {
  const { api, token } = await bridge(t, { worker: withReply({ text: 'sample', model: 'passthrough' }) });
  for (const kind of ['polish', 'summarize']) {
    const res = await api.request(`/v1/voice/${kind}`, {
      method: 'POST', token, body: { text: 'sample', model: 'deepseek-v4.1-flash' },
    });
    assert.equal(res.status, 200);
    assert.equal(res.body.data.model, 'passthrough');
  }
  const noop = await bridge(t, {
    worker: withReply({ text: '', nothing: true, model: 'deepseek-v4.1-flash' }),
  });
  const polished = await noop.api.request('/v1/voice/polish', {
    method: 'POST', token: noop.token, body: { text: 'sample' },
  });
  assert.equal(polished.status, 200);
  assert.deepEqual(polished.body.data, { text: '', nothing: true, model: 'deepseek-v4.1-flash' });
  const asr = await bridge(t, {
    worker: withReply({ text: 'sample', model: 'gemini-4-hydrogen' }),
    scopes: ['voice:transcribe'],
  });
  const transcribed = await asr.api.request('/v1/voice/transcribe', {
    method: 'POST', token: asr.token, body: { pcm16: pcm(), sampleRate: 16000 },
  });
  assert.equal(transcribed.status, 200);
  assert.deepEqual(transcribed.body.data, { text: 'sample', model: 'gemini-4-hydrogen' });
});

test('text routes preserve legacy model labels for missing or malformed reply models', async (t) => {
  const { api, token } = await bridge(t, { worker: withReply({ text: 'sample' }), scopes: ['voice:polish', 'voice:transcribe'] });
  const eachRoute = [
    ['polish', { text: 'sample', model: 'deepseek-v4.1-flash' }, 'cf-gemma-4-26b-a4b'],
    ['summarize', { text: 'sample', model: 'deepseek-v4.1-flash' }, 'cf-gemma-4-26b-a4b'],
    ['transcribe', { pcm16: pcm(), sampleRate: 16000 }, 'haas-ja-v1.5-q8_0'],
  ];
  for (const [kind, body, fallback] of eachRoute) {
    const path = `/v1/voice/${kind}`;
    const legacy = await api.request(path, { method: 'POST', token, body });
    assert.equal(legacy.status, 200);
    assert.equal(legacy.body.data.model, fallback);
    const invalidModels = [null, 123, '', 'UPPER', 'a_b', 'abc\n', 'a'.repeat(41)];
    const validModels = ['a', 'a'.repeat(40)];
    for (const [model, expected] of [
      ...invalidModels.map((value) => [value, fallback]), ...validModels.map((value) => [value, value]),
    ]) {
      const route = voiceRoutes({ worker: { request: async () => ({ text: 'sample', model }) } })
        .find((route) => route.path === path);
      const result = await route.handler({ rawBody: Buffer.from(JSON.stringify(body)) });
      assert.equal(result.data.model, expected);
    }
  }
});

test('empty, oversized and unknown-language requests are refused', async (t) => {
  const { api, token } = await bridge(t, { worker: stubWorker() });
  const empty = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: '   ' } });
  assert.equal(empty.status, 400);

  const long = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: 'あ'.repeat(4001) } });
  assert.equal(long.status, 400);
  assert.equal(long.body.error.code, 'text_too_long');

  const language = await api.request('/v1/voice/polish', {
    method: 'POST',
    token,
    body: { text: 'x', language: 'fr' },
  });
  assert.equal(language.status, 400);
});

test('the character limit is UTF-16 code units, as in the iOS client', async (t) => {
  const { api, token } = await bridge(t, { worker: stubWorker() });
  const japanese = await api.request('/v1/voice/polish', {
    method: 'POST',
    token,
    body: { text: 'あ'.repeat(4000) },
  });
  assert.equal(japanese.status, 200);

  const emoji = await api.request('/v1/voice/polish', {
    method: 'POST',
    token,
    body: { text: '😀'.repeat(2000) },
  });
  assert.equal(emoji.status, 200, '2,000 emoji are 4,000 UTF-16 units');

  const tooMany = await api.request('/v1/voice/polish', {
    method: 'POST',
    token,
    body: { text: '😀'.repeat(2001) },
  });
  assert.equal(tooMany.status, 400);
  assert.equal(tooMany.body.error.code, 'text_too_long');
});

test('a body over the HTTP limit is refused before the model sees it', async (t) => {
  const { api, token } = await bridge(t, { worker: stubWorker() });
  const res = await api.request('/v1/voice/polish', {
    method: 'POST',
    token,
    body: JSON.stringify({ text: 'x'.repeat(70 * 1024) }),
  });
  assert.equal(res.status, 400);
  assert.equal(res.body.error.code, 'payload_too_large');
});

test('without a configured worker the endpoint says so and names nothing else', async (t) => {
  const { api, token } = await bridge(t, { worker: null });
  const res = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: 'こんにちは' } });
  assert.equal(res.status, 503);
  assert.deepEqual(res.body.error, {
    code: 'voice_not_configured',
    message: 'voice polish is not configured on this Mac',
    retryable: false,
  });
});

test('a crashed worker is 503 and the next request starts a fresh one', async (t) => {
  const dir = markerDir(t);
  const worker = stubWorker({ STUB_ONCE: 'exit', STUB_ONCE_FILE: join(dir, 'first') });
  const { api, token } = await bridge(t, { worker });

  const failed = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: '一つ目' } });
  assert.equal(failed.status, 503);
  assert.equal(failed.body.error.code, 'voice_unavailable');

  const recovered = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: '二つ目' } });
  assert.equal(recovered.status, 200);
  assert.equal(recovered.body.data.text, 'polished: 二つ目');
});

test('a wedged worker is killed on timeout and the next request recovers', async (t) => {
  const dir = markerDir(t);
  const worker = stubWorker(
    { STUB_ONCE: 'hang', STUB_ONCE_FILE: join(dir, 'first') },
    // The first request of a child always uses the cold budget, so the hang
    // must exceed that; recovery then spawns another child under the same one.
    { requestTimeoutMs: 150, coldTimeoutMs: 1000 },
  );
  const { api, token } = await bridge(t, { worker, timeoutMs: 150 });

  const timedOut = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: '固まる' } });
  assert.equal(timedOut.status, 504);
  assert.equal(timedOut.body.error.code, 'voice_timeout');

  // No new child is started until the old one has exited.
  const during = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: 'まだ' } });
  assert.equal(during.status, 429);

  await delay(400);
  const recovered = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: '次' } });
  assert.equal(recovered.status, 200);
});

test('the first request pays for the model load, later ones do not', async (t) => {
  const worker = stubWorker({ STUB_DELAY_MS: '350' }, { requestTimeoutMs: 150, coldTimeoutMs: 900 });
  const { api, token } = await bridge(t, { worker, timeoutMs: 150 });

  const cold = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: '最初' } });
  assert.equal(cold.status, 200, 'the cold budget covers the model load');

  const warm = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: '二度目' } });
  assert.equal(warm.status, 504, 'a warm request that takes 350 ms exceeds the 150 ms generation budget');
});

test('while a request is running the next one is refused immediately', async (t) => {
  const worker = stubWorker({ STUB_DELAY_MS: '300' }, { requestTimeoutMs: 1500, coldTimeoutMs: 1500 });
  const { api, token } = await bridge(t, { worker, timeoutMs: 1500 });

  const first = api.request('/v1/voice/polish', { method: 'POST', token, body: { text: '先' } });
  await delay(100);

  const startedAt = Date.now();
  const second = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: '後' } });
  assert.equal(second.status, 429);
  assert.equal(second.body.error.code, 'voice_busy');
  assert.ok(Date.now() - startedAt < 150, 'busy is answered without waiting for the queue');

  assert.equal((await first).status, 200);
});

test('a child that ignores TERM is not replaced until it has exited', async (t) => {
  const dir = markerDir(t);
  const termFile = join(dir, 'term');
  const worker = stubWorker(
    // Request 1 answers, request 2 hangs and ignores SIGTERM.
    { STUB_HANG_AFTER: '1', STUB_TERM_FILE: termFile },
    { requestTimeoutMs: 150, coldTimeoutMs: 1000, killGraceMs: 1000 },
  );
  const { api, token } = await bridge(t, { worker, timeoutMs: 150 });

  assert.equal((await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: '温め' } })).status, 200);

  const hung = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: '固まる' } });
  assert.equal(hung.status, 504);

  // SIGTERM was ignored; the child is still terminating, so no second model
  // may be started for this request.
  const during = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: 'まだ' } });
  assert.equal(during.status, 429);
  assert.equal(during.body.error.code, 'voice_busy');

  // Signal delivery and the child's filesystem write are asynchronous.
  const signalDeadline = Date.now() + 600;
  while (!existsSync(termFile) && Date.now() < signalDeadline) await delay(10);
  assert.equal(existsSync(termFile), true, 'the Bridge asked the child to stop');

  // After SIGKILL the exit is confirmed and a new child is allowed.
  await delay(1400);
  const after = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: '後' } });
  assert.equal(after.status, 200);
});

test('a client disconnect cancels the generation and reclaims the child', async (t) => {
  const dir = markerDir(t);
  const termFile = join(dir, 'term');
  const worker = stubWorker(
    { STUB_ONCE: 'hang', STUB_ONCE_FILE: join(dir, 'first'), STUB_TERM_FILE: termFile },
    { requestTimeoutMs: 5000, coldTimeoutMs: 5000, killGraceMs: 300 },
  );
  const { api, token } = await bridge(t, { worker, timeoutMs: 5000 });

  const controller = new AbortController();
  const pending = api.request('/v1/voice/polish', {
    method: 'POST',
    token,
    body: { text: '切断される' },
    signal: controller.signal,
  });
  await delay(150);
  controller.abort();
  await assert.rejects(pending);

  await delay(700);
  assert.equal(existsSync(termFile), true, 'the child was stopped when the client left');
  assert.equal(worker.busy, false);

  const next = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: '次' } });
  assert.equal(next.status, 200);
});

test('a revocation does not cancel work that was already admitted', async (t) => {
  const worker = stubWorker({ STUB_DELAY_MS: '300' }, { requestTimeoutMs: 1500, coldTimeoutMs: 1500 });
  const { api, token } = await bridge(t, { worker, timeoutMs: 1500 });

  const me = await api.request('/v1/me', { token });
  const deviceId = me.body.data.deviceId;

  const pending = api.request('/v1/voice/polish', { method: 'POST', token, body: { text: '着手済み' } });
  await delay(80);
  revokeDevice(api.store, { target: deviceId });

  const finished = await pending;
  assert.equal(finished.status, 200, 'admitted work finishes; revocation is for new requests');
  assert.equal(finished.body.data.text, 'polished: 着手済み');

  const refused = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: '新規' } });
  assert.equal(refused.status, 401);
  assert.equal(refused.body.error.code, 'token_revoked');
});

test('a killed worker cannot inject its late answer into the next request', async (t) => {
  const dir = markerDir(t);
  const worker = stubWorker(
    {
      STUB_ONCE: 'stale',
      STUB_ONCE_FILE: join(dir, 'first'),
      STUB_SLOW_TEXT: 'ゆっくり',
      STUB_SLOW_MS: '300',
      STUB_STALE_MS: '300',
    },
    { requestTimeoutMs: 2000, coldTimeoutMs: 400, killGraceMs: 200 },
  );
  const { api, token } = await bridge(t, { worker, timeoutMs: 2000 });

  const timedOut = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: '古い' } });
  assert.equal(timedOut.status, 504);

  // The old child is still terminating, so nothing may start yet.
  const during = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: 'まだ' } });
  assert.equal(during.status, 429);

  // Its late reply (id p1) lands around here; it must not answer or retire the
  // replacement that takes over next.
  await delay(400);
  const fresh = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: '新しい' } });
  assert.equal(fresh.status, 200);
  assert.equal(fresh.body.data.text, 'polished: 新しい');
  assert.notEqual(fresh.body.data.text, 'stale reply');
});

test('an unavailable worker is retired and the next request can recover', async (t) => {
  const dir = markerDir(t);
  const termFile = join(dir, 'term');
  const worker = stubWorker(
    { STUB_ONCE: 'unavailable', STUB_ONCE_FILE: join(dir, 'first'), STUB_TERM_FILE: termFile },
    { killGraceMs: 500 },
  );
  const { api, token } = await bridge(t, { worker });

  const unavailable = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: '駄目' } });
  assert.equal(unavailable.status, 503);
  assert.equal(unavailable.body.error.code, 'voice_unavailable');

  // The child is retired, not kept around as an unusable worker.
  // STUB_TERM_FILE traps SIGTERM so the child stays alive until SIGKILL
  // (killGraceMs), making the 429 window deterministic under full-suite load.
  const during = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: 'まだ' } });
  assert.equal(during.status, 429);

  const signalDeadline = Date.now() + 600;
  while (!existsSync(termFile) && Date.now() < signalDeadline) await delay(10);
  assert.equal(existsSync(termFile), true, 'the Bridge asked the unavailable child to stop');

  // Wait for SIGKILL and exit confirmation instead of assuming a fixed sleep.
  const retireDeadline = Date.now() + 2000;
  while (worker.busy && Date.now() < retireDeadline) await delay(20);
  assert.equal(worker.busy, false, 'the retired child exited');

  const after = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: '回復' } });
  assert.equal(after.status, 200, 'a fresh child may recover after the old one exited');
});

test('a request whose socket is already closed never starts the model', async () => {
  let calls = 0;
  const route = voiceRoutes({
    worker: {
      request: () => {
        calls += 1;
        return Promise.resolve({ text: 'x' });
      },
    },
  })[0];

  const res = { destroyed: true, writableEnded: false, once() {}, off() {} };
  await assert.rejects(
    route.handler({ rawBody: Buffer.from(JSON.stringify({ text: '本文' })), res }),
    (error) => error.code === 'client_closed' && error.status === 499,
  );
  assert.equal(calls, 0);

  const ended = { destroyed: false, writableEnded: true, once() {}, off() {} };
  await assert.rejects(
    route.handler({ rawBody: Buffer.from(JSON.stringify({ text: '本文' })), res: ended }),
    (error) => error.code === 'client_closed',
  );
  assert.equal(calls, 0);
});

test('an unexpected error keeps only a known class and a known system code', () => {
  const secret = '極秘の本文 /Users/laa/dev/secret';
  const plain = errorForLog(new Error(secret));
  assert.deepEqual(plain, { error: 'Error' });
  assert.equal(JSON.stringify(plain).includes('極秘'), false);
  assert.equal(JSON.stringify(plain).includes('/Users'), false);

  const system = Object.assign(new Error(`ENOENT: no such file, open '${secret}'`), { code: 'ENOENT' });
  assert.deepEqual(errorForLog(system), { error: 'Error', code: 'ENOENT' });

  // name and code are strings the thrower controls: unknown values are dropped.
  const forged = Object.assign(new Error(secret), { name: '極秘クラス', code: '極秘コード' });
  assert.deepEqual(errorForLog(forged), { error: 'Error' });
  const knownName = Object.assign(new TypeError(secret), { code: 'ENOTDIR' });
  assert.deepEqual(errorForLog(knownName), { error: 'TypeError', code: 'ENOTDIR' });
});

test('the line framer counts bytes per line and never merges chunks', () => {
  assert.deepEqual(createLineFramer(8).push(Buffer.from('12345678\n')), { lines: ['12345678'], tooLong: false });
  assert.deepEqual(createLineFramer(8).push(Buffer.from('12345678\nab\n')), { lines: ['12345678', 'ab'], tooLong: false });
  assert.deepEqual(createLineFramer(8).push(Buffer.from('123456789\n')), { lines: [], tooLong: true });

  const split = createLineFramer(8);
  assert.deepEqual(split.push(Buffer.from('1234')), { lines: [], tooLong: false });
  assert.deepEqual(split.push(Buffer.from('5678\n')), { lines: ['12345678'], tooLong: false });

  // 6 bytes of Japanese fit a 6-byte line; 6 bytes without a newline still fit.
  assert.deepEqual(createLineFramer(6).push(Buffer.from('ああ\n')), { lines: ['ああ'], tooLong: false });
  assert.deepEqual(createLineFramer(5).push(Buffer.from('ああ\n')), { lines: [], tooLong: true });
});

test('a worker that cannot take the model lock is transiently busy', async (t) => {
  const dir = markerDir(t);
  const worker = stubWorker({ STUB_ONCE: 'exit3', STUB_ONCE_FILE: join(dir, 'first') });
  const { api, token } = await bridge(t, { worker });

  const busy = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: '待機' } });
  assert.equal(busy.status, 429);
  assert.equal(busy.body.error.code, 'voice_busy');

  const after = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: '次' } });
  assert.equal(after.status, 200, 'the lock is free once the other worker has exited');
});

test('a worker that fails to prepare is unavailable, not busy', async (t) => {
  const dir = markerDir(t);
  const worker = stubWorker({ STUB_ONCE: 'exit4', STUB_ONCE_FILE: join(dir, 'first') });
  const { api, token } = await bridge(t, { worker });

  const failed = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: '失敗' } });
  assert.equal(failed.status, 503);
  assert.equal(failed.body.error.code, 'voice_unavailable');
});

test('non-ASCII lines are capped in bytes, not UTF-16 units', async (t) => {
  for (const mode of ['huge_utf8', 'huge_utf8_split']) {
    const dir = markerDir(t);
    const worker = stubWorker({ STUB_ONCE: mode, STUB_ONCE_FILE: join(dir, 'first') }, { killGraceMs: 300 });
    const { api, token } = await bridge(t, { worker });

    const res = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: '巨大' } });
    assert.equal(res.status, 503, mode);
    assert.equal(res.body.error.code, 'voice_bad_reply', mode);

    await delay(400);
    const after = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: '次' } });
    assert.equal(after.status, 200, mode);
  }
});

test('a model failure inside the worker is distinct from a protocol failure', async (t) => {
  const dir = markerDir(t);
  const worker = stubWorker({ STUB_ONCE: 'internal', STUB_ONCE_FILE: join(dir, 'first') });
  const { api, token } = await bridge(t, { worker });

  const failed = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: '失敗' } });
  assert.equal(failed.status, 503);
  assert.equal(failed.body.error.code, 'voice_failed');
  assert.equal(failed.body.error.retryable, true);
  assert.equal(worker.busy, false, 'the child stays alive: a model error is not a protocol error');

  const after = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: '次' } });
  assert.equal(after.status, 200);
});

test('a nothing reply is a successful no-op, not text', async (t) => {
  const dir = markerDir(t);
  const worker = stubWorker({ STUB_ONCE: 'nothing', STUB_ONCE_FILE: join(dir, 'first') });
  const { api, token } = await bridge(t, { worker });

  const res = await api.request('/v1/voice/polish', {
    method: 'POST',
    token,
    body: { text: '嗯 那个 就是 呃' },
  });
  assert.equal(res.status, 200);
  assert.deepEqual(res.body.data, { text: '', nothing: true, model: 'gemini-3.5-flash-lite' });
});

test('a nothing reply carrying text is a protocol failure', async (t) => {
  const dir = markerDir(t);
  const worker = stubWorker({ STUB_ONCE: 'nothing_bad', STUB_ONCE_FILE: join(dir, 'first') });
  const { api, token } = await bridge(t, { worker });

  const res = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: '本文' } });
  assert.equal(res.status, 503);
  assert.equal(res.body.error.code, 'voice_bad_reply');
  assert.equal(res.body.error.retryable, false);
});

test('an empty model reply is distinct from a protocol failure and keeps the child', async (t) => {
  const dir = markerDir(t);
  const worker = stubWorker({ STUB_ONCE: 'empty', STUB_ONCE_FILE: join(dir, 'first') });
  const { api, token } = await bridge(t, { worker });

  const empty = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: '本文' } });
  assert.equal(empty.status, 503);
  assert.equal(empty.body.error.code, 'voice_empty');
  assert.equal(empty.body.error.retryable, false);
  assert.equal(worker.busy, false, 'an empty reply is a content outcome, not a protocol fault');

  const after = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: '次' } });
  assert.equal(after.status, 200);
});

test('the route returns an empty 200 for a nothing worker result', async () => {
  const route = voiceRoutes({ worker: { request: async () => ({ nothing: true }) } })[0];
  const res = { destroyed: false, writableEnded: false, once() {}, off() {} };
  const result = await route.handler({ rawBody: Buffer.from(JSON.stringify({ text: '嗯' })), res });
  assert.deepEqual(result, { status: 200, data: { text: '', nothing: true, model: 'gemini-3.5-flash-lite' } });
});

test('the route refuses a nothing result that also carries text', async () => {
  const route = voiceRoutes({ worker: { request: async () => ({ nothing: true, text: 'x' }) } })[0];
  const res = { destroyed: false, writableEnded: false, once() {}, off() {} };
  await assert.rejects(
    route.handler({ rawBody: Buffer.from(JSON.stringify({ text: 'x' })), res }),
    (error) => error.status === 503 && error.code === 'voice_bad_reply',
  );
});

test('a 300 KiB line with a newline is refused by size', async (t) => {
  const dir = markerDir(t);
  const worker = stubWorker({ STUB_ONCE: 'huge', STUB_ONCE_FILE: join(dir, 'first') });
  const { api, token } = await bridge(t, { worker });

  const res = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: '巨大' } });
  assert.equal(res.status, 503);
  assert.equal(res.body.error.code, 'voice_bad_reply');

  await delay(400);
  const after = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: '次' } });
  assert.equal(after.status, 200);
});

test('a 300 KiB line without a newline is refused before it is buffered', async (t) => {
  const dir = markerDir(t);
  const worker = stubWorker({ STUB_ONCE: 'huge_no_newline', STUB_ONCE_FILE: join(dir, 'first') });
  const { api, token } = await bridge(t, { worker });

  const res = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: '巨大' } });
  assert.equal(res.status, 503);
  assert.equal(res.body.error.code, 'voice_bad_reply');
});

test('errors never quote the transcript or the worker diagnostics', async (t) => {
  const dir = markerDir(t);
  const secret = '極秘の下書き本文です';
  const worker = stubWorker({
    STUB_ONCE: 'exit',
    STUB_ONCE_FILE: join(dir, 'first'),
    STUB_STDERR: secret,
  });
  const { api, token } = await bridge(t, { worker });

  const res = await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: secret } });
  assert.equal(res.status, 503);
  const serialised = JSON.stringify(res.body);
  assert.equal(serialised.includes(secret), false);
  assert.equal(serialised.includes('stderr'), false);
  assert.equal(serialised.includes('/'), false);
  assert.equal('details' in res.body.error, false);
});

test('the access log records no body, no text and no error detail', async (t) => {
  const dir = markerDir(t);
  const entries = [];
  const secret = 'ログに出てはいけない本文';
  const worker = stubWorker({ STUB_ONCE: 'exit', STUB_ONCE_FILE: join(dir, 'first') });
  const { api, token } = await bridge(t, { worker, log: (entry) => entries.push(entry) });

  await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: secret } });
  await api.request('/v1/voice/polish', { method: 'POST', token, body: { text: secret } });

  assert.equal(entries.length >= 2, true);
  for (const entry of entries) {
    assert.deepEqual(
      Object.keys(entry).sort(),
      ['code', 'deviceId', 'level', 'method', 'ms', 'path', 'requestId', 'status'].filter((key) => key in entry).sort(),
    );
    assert.equal(JSON.stringify(entry).includes(secret), false);
  }
  assert.equal(entries.some((entry) => entry.status === 503), true);
});

// --- candidates -----------------------------------------------------------

const candidatesPath = '/v1/voice/candidates';

const candidateRequest = (api, token, body, key) => api.request(candidatesPath, { method: 'POST', token, body, key });

test('candidates need voice:polish and pass the reading and optional candidate list to the worker', async (t) => {
  const { api, token } = await bridge(t, { worker: stubWorker() });
  assert.equal((await candidateRequest(api, undefined, { reading: 'sample' })).status, 401);
  const transcribeOnly = await api.token(['voice:transcribe']);
  const refused = await candidateRequest(api, transcribeOnly, { reading: 'sample' });
  assert.equal(refused.status, 403);
  assert.equal(refused.body.error.code, 'insufficient_scope');

  const reading = 'は\u3099'.repeat(32);
  const existing = Array.from({ length: 10 }, (_, i) => i === 9 ? '😀'.repeat(40) : `候補${i}`);
  const first = await candidateRequest(api, token, { reading, candidates: existing }, 'same-key');
  assert.equal(first.status, 200);
  assert.deepEqual(first.body.data, { items: [reading, ...existing.slice(-4)], model: 'deepseek-v4.1-flash' });
  const second = await candidateRequest(api, token, { reading: 'Ｋanaカナーｶﾅ' }, 'same-key');
  assert.equal(second.status, 200);
  assert.deepEqual(second.body.data, { items: ['Ｋanaカナーｶﾅ'], model: 'deepseek-v4.1-flash' });
  assert.deepEqual(api.store.read().idempotency, {});
});

test('candidates reject invalid bodies before dispatch and keep the default HTTP body cap', async (t) => {
  const { api, token } = await bridge(t, { worker: { request() { assert.fail('invalid body reached worker'); } } });
  for (const body of [
    [], null, {}, { reading: '' }, { reading: 5 }, { reading: 'は\u3099'.repeat(33) },
    { reading: '漢字' }, { reading: 'a\n' }, { reading: 'a b' }, { reading: 'a', model: 'deepseek-v4.1-flash' },
    { reading: 'a', candidates: null }, { reading: 'a', candidates: 'x' },
    { reading: 'a', candidates: Array(11).fill('x') }, { reading: 'a', candidates: [''] },
    { reading: 'a', candidates: [5] }, { reading: 'a', candidates: ['😀'.repeat(41)] },
    { reading: 'a', candidates: ['bad\u0000item'] }, { reading: 'a', candidates: ['bad\u2028item'] },
    { reading: 'a', candidates: ['\ud800'] },
  ]) {
    const res = await candidateRequest(api, token, body);
    assert.equal(res.status, 400, JSON.stringify(body));
    assert.equal(res.body.error.code, 'payload_invalid');
  }
  const oversized = await candidateRequest(api, token, { reading: 'x'.repeat(64 * 1024) });
  assert.equal(oversized.status, 400);
  assert.equal(oversized.body.error.code, 'payload_too_large');
});

test('candidates can be empty, but a malformed items success is rejected by the worker parser', async (t) => {
  const model = 'deepseek-v4.1-flash';
  const payload = { kind: 'candidates', reading: 'sample', candidates: [] };
  const empty = withReply({ items: [], model });
  t.after(() => empty.stop());
  assert.deepEqual(await empty.request(payload), { items: [], model });
  for (const fields of [
    { text: 'not items' }, { nothing: true }, { items: null }, { items: 'x' },
    { items: [1] }, { items: Array(6).fill('x') }, { items: ['😀'.repeat(41)] }, { items: ['x'], text: '' },
  ]) {
    const worker = withReply({ ...fields, model });
    try {
      await assert.rejects(worker.request(payload), { kind: 'bad_reply' });
    } finally {
      await worker.stop();
    }
  }
});

test('items are rejected on all text worker requests, even alongside a text field', async () => {
  for (const kind of ['polish', 'summarize', 'transcribe']) {
    const worker = withReply({ text: 'sample', items: ['x'], model: 'deepseek-v4.1-flash' });
    try {
      await assert.rejects(worker.request({ kind }), { kind: 'bad_reply' });
    } finally {
      await worker.stop();
    }
  }
});

test('candidates uses the 15 s deadline and existing worker error mapping without exposing the body', async (t) => {
  const entries = [];
  const reading = 'readingPrivateSample';
  const candidate = 'candidatePrivateSample';
  let answer;
  const worker = { async request(payload, { timeoutMs }) {
    assert.equal(timeoutMs, 15_000);
    assert.deepEqual(payload, { kind: 'candidates', reading, candidates: [candidate] });
    if (answer instanceof Error) throw answer;
    return answer;
  } };
  const { api, token } = await bridge(t, { worker, log: (entry) => entries.push(entry) });
  for (const [kind, status, code, retryable] of [
    ['busy', 429, 'voice_busy', true], ['timeout', 504, 'voice_timeout', true],
    ['unavailable', 503, 'voice_unavailable', true], ['failed', 503, 'voice_failed', true],
    ['bad_reply', 503, 'voice_bad_reply', false],
  ]) {
    answer = new VoiceWorkerError(kind);
    const res = await candidateRequest(api, token, { reading, candidates: [candidate] });
    assert.equal(res.status, status);
    assert.equal(res.body.error.code, code);
    assert.equal(res.body.error.retryable, retryable);
    assert.equal(JSON.stringify(res.body).includes(candidate), false);
  }
  answer = { items: [candidate], model: 'deepseek-v4.1-flash' };
  assert.equal((await candidateRequest(api, token, { reading, candidates: [candidate] })).status, 200);
  answer = { items: [], model: 'BAD MODEL' };
  assert.equal((await candidateRequest(api, token, { reading, candidates: [candidate] })).body.error.code, 'voice_bad_reply');
  const log = JSON.stringify(entries.filter(({ path }) => path === candidatesPath));
  assert.equal(log.includes(candidatesPath), true);
  assert.equal(log.includes(reading), false);
  assert.equal(log.includes(candidate), false);
});

test('a cold worker does not use the long cold-start budget for candidates', async (t) => {
  const worker = stubWorker({ STUB_ONCE: 'hang', STUB_ONCE_FILE: join(markerDir(t), 'first') });
  t.after(() => worker.stop());
  await assert.rejects(
    worker.request({ kind: 'candidates', reading: 'sample', candidates: [] },
      { timeoutMs: 25, signal: AbortSignal.timeout(500) }),
    { kind: 'timeout' },
  );
});

// --- transcribe -----------------------------------------------------------

test('a transcribe request returns the recognised text and the ASR model name', async (t) => {
  const { api, token } = await bridge(t, { worker: stubWorker(), scopes: ['voice:transcribe'] });
  const audio = pcm();
  const res = await api.request('/v1/voice/transcribe', {
    method: 'POST',
    token,
    body: { pcm16: audio, sampleRate: 16000 },
  });
  assert.equal(res.status, 200);
  assert.deepEqual(res.body.data, { text: 'transcribed 3200 bytes at 16000', model: 'haas-ja-v1.5-q8_0' });
  assert.deepEqual(api.store.read().idempotency, {}, 'the audio never reaches the ledger');
});

test('silence is a successful result with empty text', async (t) => {
  const { api, token } = await bridge(t, { worker: stubWorker(), scopes: ['voice:transcribe'] });
  const res = await api.request('/v1/voice/transcribe', {
    method: 'POST',
    token,
    body: { pcm16: pcm(3200, 0), sampleRate: 16000, language: 'ja' },
  });
  assert.equal(res.status, 200);
  assert.deepEqual(res.body.data, { text: '', model: 'haas-ja-v1.5-q8_0' });
});

test('the two voice scopes do not imply each other', async (t) => {
  const polishOnly = await bridge(t, { worker: stubWorker(), scopes: ['voice:polish'] });
  const refusedTranscribe = await polishOnly.api.request('/v1/voice/transcribe', {
    method: 'POST',
    token: polishOnly.token,
    body: { pcm16: pcm(), sampleRate: 16000 },
  });
  assert.equal(refusedTranscribe.status, 403);
  assert.equal(refusedTranscribe.body.error.code, 'insufficient_scope');
  assert.equal((await polishOnly.api.request('/v1/voice/polish', {
    method: 'POST', token: polishOnly.token, body: { text: '本文' },
  })).status, 200);

  const transcribeOnly = await bridge(t, { worker: stubWorker(), scopes: ['voice:transcribe'] });
  const refusedPolish = await transcribeOnly.api.request('/v1/voice/polish', {
    method: 'POST', token: transcribeOnly.token, body: { text: '本文' },
  });
  assert.equal(refusedPolish.status, 403);
  assert.equal(refusedPolish.body.error.code, 'insufficient_scope');
});

test('transcribe refuses an unauthenticated caller', async (t) => {
  const { api } = await bridge(t, { worker: stubWorker(), scopes: ['voice:transcribe'] });
  const res = await api.request('/v1/voice/transcribe', {
    method: 'POST',
    body: { pcm16: pcm(), sampleRate: 16000 },
  });
  assert.equal(res.status, 401);
});

test('transcribe refuses a non-canonical, empty or odd-length recording', async (t) => {
  const { api, token } = await bridge(t, { worker: stubWorker(), scopes: ['voice:transcribe'] });
  const canonical = pcm(3200);
  for (const body of [
    {},
    { pcm16: '', sampleRate: 16000 },
    { pcm16: 12345, sampleRate: 16000 },
    { pcm16: `${canonical.slice(0, 8)} ${canonical.slice(8)}`, sampleRate: 16000 },
    { pcm16: `${canonical.slice(0, 8)}\n${canonical.slice(8)}`, sampleRate: 16000 },
    // Not a multiple of four characters.
    { pcm16: canonical.slice(0, -1), sampleRate: 16000 },
    // Padding bits that are not zero: decodes, but is not the canonical form.
    { pcm16: 'AB==', sampleRate: 16000 },
    // Too much padding, and the URL-safe alphabet.
    { pcm16: 'AAAA===', sampleRate: 16000 },
    { pcm16: 'AA-_', sampleRate: 16000 },
    // 3 bytes: one and a half samples.
    { pcm16: Buffer.from([1, 2, 3]).toString('base64'), sampleRate: 16000 },
  ]) {
    const res = await api.request('/v1/voice/transcribe', { method: 'POST', token, body });
    assert.equal(res.status, 400, JSON.stringify(body).slice(0, 60));
    assert.equal(res.body.error.code, 'audio_invalid', JSON.stringify(body).slice(0, 60));
  }
});

test('transcribe requires 16 kHz and rejects unknown fields and languages', async (t) => {
  const { api, token } = await bridge(t, { worker: stubWorker(), scopes: ['voice:transcribe'] });
  const audio = pcm();
  for (const body of [
    { pcm16: audio },
    { pcm16: audio, sampleRate: 48000 },
    { pcm16: audio, sampleRate: '16000' },
    { pcm16: audio, sampleRate: 16000, model: 'whisper' },
    { pcm16: audio, sampleRate: 16000, text: 'x' },
    { pcm16: audio, sampleRate: 16000, language: 'fr' },
  ]) {
    const res = await api.request('/v1/voice/transcribe', { method: 'POST', token, body });
    assert.equal(res.status, 400, JSON.stringify(body).slice(0, 60));
    assert.equal(res.body.error.code, 'payload_invalid', JSON.stringify(body).slice(0, 60));
  }
});

test('transcribe accepts exactly 25 seconds and refuses one sample more', async (t) => {
  const { api, token } = await bridge(t, { worker: stubWorker(), scopes: ['voice:transcribe'] });
  assert.equal(VOICE_TRANSCRIBE_MAX_BYTES, 800_000);

  const longest = await api.request('/v1/voice/transcribe', {
    method: 'POST',
    token,
    body: { pcm16: pcm(VOICE_TRANSCRIBE_MAX_BYTES), sampleRate: 16000 },
  });
  assert.equal(longest.status, 200);
  assert.equal(longest.body.data.text, `transcribed ${VOICE_TRANSCRIBE_MAX_BYTES} bytes at 16000`);

  const longer = await api.request('/v1/voice/transcribe', {
    method: 'POST',
    token,
    body: { pcm16: pcm(VOICE_TRANSCRIBE_MAX_BYTES + 2), sampleRate: 16000 },
  });
  assert.equal(longer.status, 400);
  assert.equal(longer.body.error.code, 'audio_too_large');
});

test('transcribe accepts a 25-second all-0xFF PCM recording even with Swift JSON slash escaping', async (t) => {
  const { api, token } = await bridge(t, { worker: stubWorker(), scopes: ['voice:transcribe'] });
  // Int16 -1 (0xFF bytes) encodes to "/" in Base64; default Foundation JSONEncoder escapes every "/" to "\/".
  const body = JSON.stringify({ pcm16: pcm(VOICE_TRANSCRIBE_MAX_BYTES, 0xFF), sampleRate: 16000, language: 'ja' })
    .replaceAll('/', '\\/');
  assert.ok(Buffer.byteLength(body) > 2_100_000, 'worst-case escaped 25 s body exceeds 2.1 MB');
  const res = await api.request('/v1/voice/transcribe', {
    method: 'POST',
    token,
    body,
  });
  assert.equal(res.status, 200);
  assert.equal(res.body.data.text, `transcribed ${VOICE_TRANSCRIBE_MAX_BYTES} bytes at 16000`);
});

test('transcribe accepts up to 300 seconds for Gemini Transcribe models while Haas stays capped at 25 seconds', async (t) => {
  const { api, token } = await bridge(t, { worker: stubWorker(), scopes: ['voice:transcribe'] });
  assert.equal(VOICE_TRANSCRIBE_GEMINI_MAX_BYTES, 9_600_000);

  // 60 s clip (1,920,000 bytes) passes in a single call for Gemini Transcribe 1, Live 1, and Cloudflare Whisper large-v3-turbo
  for (const model of ['gemini-transcribe-1', 'gemini-transcribe-live-1', 'cf-whisper-large-v3-turbo']) {
    const res = await api.request('/v1/voice/transcribe', {
      method: 'POST',
      token,
      body: { pcm16: pcm(1_920_000), sampleRate: 16000, model },
    });
    assert.equal(res.status, 200, model);
    assert.equal(res.body.data.text, 'transcribed 1920000 bytes at 16000');
  }

  // Cloudflare Whisper large-v3-turbo rejects Gemini-only mode field
  const whisperMode = await api.request('/v1/voice/transcribe', {
    method: 'POST',
    token,
    body: { pcm16: pcm(), sampleRate: 16000, model: 'cf-whisper-large-v3-turbo', mode: 'smart' },
  });
  assert.equal(whisperMode.status, 400);
  assert.equal(whisperMode.body.error.code, 'payload_invalid');

  // Exact 300 s ceiling passes; 300 s + 1 sample is rejected with audio_too_large
  const maxGemini = await api.request('/v1/voice/transcribe', {
    method: 'POST',
    token,
    body: { pcm16: pcm(VOICE_TRANSCRIBE_GEMINI_MAX_BYTES), sampleRate: 16000, model: 'gemini-transcribe-1' },
  });
  assert.equal(maxGemini.status, 200);
  assert.equal(maxGemini.body.data.text, `transcribed ${VOICE_TRANSCRIBE_GEMINI_MAX_BYTES} bytes at 16000`);

  const overGemini = await api.request('/v1/voice/transcribe', {
    method: 'POST',
    token,
    body: { pcm16: pcm(VOICE_TRANSCRIBE_GEMINI_MAX_BYTES + 2), sampleRate: 16000, model: 'gemini-transcribe-1' },
  });
  assert.equal(overGemini.status, 400);
  assert.equal(overGemini.body.error.code, 'audio_too_large');

  // Haas still enforces 25 s
  const overHaas = await api.request('/v1/voice/transcribe', {
    method: 'POST',
    token,
    body: { pcm16: pcm(VOICE_TRANSCRIBE_MAX_BYTES + 2), sampleRate: 16000, model: 'haas-ja-v1.0-q8_0' },
  });
  assert.equal(overHaas.status, 400);
  assert.equal(overHaas.body.error.code, 'audio_too_large');
});

test('a transcribe body over the HTTP limit is refused before the model sees it', async (t) => {
  const { api, token } = await bridge(t, { worker: stubWorker(), scopes: ['voice:transcribe'] });
  const res = await api.request('/v1/voice/transcribe', {
    method: 'POST',
    token,
    body: { pcm16: pcm(11_000_000), sampleRate: 16000, model: 'gemini-transcribe-1' },
  });
  assert.equal(res.status, 413);
  assert.equal(res.body.error.code, 'payload_too_large');
});

test('transcribe without a configured worker says so and names nothing else', async (t) => {
  const { api, token } = await bridge(t, { worker: null, scopes: ['voice:transcribe'] });
  const res = await api.request('/v1/voice/transcribe', {
    method: 'POST',
    token,
    body: { pcm16: pcm(), sampleRate: 16000 },
  });
  assert.equal(res.status, 503);
  assert.deepEqual(res.body.error, {
    code: 'voice_not_configured',
    message: 'voice transcribe is not configured on this Mac',
    retryable: false,
  });
});

test('transcribe is refused while the model is busy with a polish', async (t) => {
  const worker = stubWorker({ STUB_DELAY_MS: '300' }, { requestTimeoutMs: 1500, coldTimeoutMs: 1500 });
  const { api, token } = await bridge(t, { worker, scopes: ['voice:polish', 'voice:transcribe'], timeoutMs: 1500 });

  const first = api.request('/v1/voice/polish', { method: 'POST', token, body: { text: '先' } });
  await delay(100);
  const second = await api.request('/v1/voice/transcribe', {
    method: 'POST',
    token,
    body: { pcm16: pcm(), sampleRate: 16000 },
  });
  assert.equal(second.status, 429);
  assert.equal(second.body.error.code, 'voice_busy');
  assert.equal((await first).status, 200);
});

test('a client disconnect cancels its own transcription and reclaims the child', async (t) => {
  const dir = markerDir(t);
  const termFile = join(dir, 'term');
  const worker = stubWorker(
    { STUB_ONCE: 'hang', STUB_ONCE_FILE: join(dir, 'first'), STUB_TERM_FILE: termFile },
    { requestTimeoutMs: 5000, coldTimeoutMs: 5000, killGraceMs: 300 },
  );
  const { api, token } = await bridge(t, { worker, scopes: ['voice:transcribe'], timeoutMs: 5000 });

  const controller = new AbortController();
  const pending = api.request('/v1/voice/transcribe', {
    method: 'POST',
    token,
    body: { pcm16: pcm(), sampleRate: 16000 },
    signal: controller.signal,
  });
  await delay(150);
  controller.abort();
  await assert.rejects(pending);

  await delay(700);
  assert.equal(existsSync(termFile), true, 'the child was stopped when the client left');
  assert.equal(worker.busy, false);

  const next = await api.request('/v1/voice/transcribe', {
    method: 'POST',
    token,
    body: { pcm16: pcm(), sampleRate: 16000 },
  });
  assert.equal(next.status, 200);
});

test('a request refused as busy cannot cancel the generation already running', async (t) => {
  // The route registers its cancel hook before it knows whether the worker can
  // take the request. If that hook were global, a second client hanging up
  // would kill the first client's generation.
  const worker = stubWorker({ STUB_DELAY_MS: '300' }, { requestTimeoutMs: 2000, coldTimeoutMs: 2000 });
  t.after(() => worker.stop());

  const running = worker.request({ text: '先' });
  const controller = new AbortController();
  await assert.rejects(
    worker.request({ text: '後' }, { signal: controller.signal }),
    (error) => error.kind === 'busy',
  );
  controller.abort();
  assert.equal(worker.busy, true, 'the refused caller did not stop the running one');

  const first = await running;
  assert.equal(first.text, 'polished: 先');
});

test('the access log records no audio for a transcribe request', async (t) => {
  const entries = [];
  const worker = stubWorker();
  const { api, token } = await bridge(t, { worker, scopes: ['voice:transcribe'], log: (entry) => entries.push(entry) });
  const audio = pcm(3200, 7);
  const res = await api.request('/v1/voice/transcribe', {
    method: 'POST',
    token,
    body: { pcm16: audio, sampleRate: 16000 },
  });
  assert.equal(res.status, 200);
  assert.equal(entries.length >= 1, true);
  for (const entry of entries) {
    assert.equal(JSON.stringify(entry).includes(audio.slice(0, 40)), false);
    assert.equal('pcm16' in entry, false);
  }
});

// --- self-revoke ----------------------------------------------------------

test('a dedicated voice pairing leaves the existing app token valid', async (t) => {
  const { api, token: appToken } = await bridge(t, { worker: stubWorker(), scopes: DEFAULT_SCOPES });

  const paired = await api.pair({ scopes: ['voice:polish'], name: 'iPhone Voice' });
  const enrolled = await api.enroll(paired.code, 'iPhone Voice');
  assert.equal(enrolled.status, 201);
  const voiceToken = enrolled.body.data.token;

  assert.equal((await api.request('/v1/me', { token: appToken })).status, 200);
  assert.equal((await api.request('/v1/me', { token: voiceToken })).status, 200);

  const revoke = await api.request('/v1/devices/self/revoke', { method: 'POST', token: voiceToken });
  assert.equal(revoke.status, 200);

  const app = await api.request('/v1/me', { token: appToken });
  assert.equal(app.status, 200, 'the LAA app credential is untouched');
  assert.equal((await api.request('/v1/me', { token: voiceToken })).status, 401);
});

test('a voice-only device holding both scopes can revoke itself', async (t) => {
  const { api } = await bridge(t, { worker: stubWorker() });
  const token = await api.token(['voice:polish', 'voice:transcribe']);
  const me = await api.request('/v1/me', { token });
  assert.deepEqual([...me.body.data.scopes].sort(), ['voice:polish', 'voice:transcribe']);

  const revoke = await api.request('/v1/devices/self/revoke', { method: 'POST', token });
  assert.equal(revoke.status, 200);
  assert.equal(revoke.body.data.deviceId, me.body.data.deviceId);
  assert.equal((await api.request('/v1/me', { token })).status, 401);
});

test('self-revoke needs a voice scope, so the app cannot retire itself by accident', async (t) => {
  const { api, token } = await bridge(t, { worker: stubWorker(), scopes: DEFAULT_SCOPES });

  const attempt = await api.request('/v1/devices/self/revoke', { method: 'POST', token });
  assert.equal(attempt.status, 403);
  assert.equal(attempt.body.error.code, 'insufficient_scope');
  assert.equal((await api.request('/v1/me', { token })).status, 200);
});

test('a device cannot use self-revoke to retire another device', async (t) => {
  const { api } = await bridge(t, { worker: stubWorker() });
  const mine = await api.token(['voice:polish']);
  const theirs = await api.token(['voice:polish']);
  const other = await api.request('/v1/me', { token: theirs });
  const otherId = other.body.data.deviceId;

  const attempt = await api.request('/v1/devices/self/revoke', {
    method: 'POST',
    token: mine,
    body: { deviceId: otherId },
  });
  assert.equal(attempt.status, 400);
  assert.equal(attempt.body.error.code, 'payload_invalid');

  assert.equal((await api.request('/v1/me', { token: theirs })).status, 200);
  assert.equal((await api.request('/v1/me', { token: mine })).status, 200);
});

// --- process ownership ----------------------------------------------------

test('the worker exits when its parent dies, so no model is left orphaned', async (t) => {
  const harness = `
    import { createVoiceWorker } from ${JSON.stringify(new URL('../src/voice/worker.mjs', import.meta.url).href)};
    const worker = createVoiceWorker({
      command: process.execPath,
      args: [${JSON.stringify(STUB)}],
      requestTimeoutMs: 60000,
      coldTimeoutMs: 60000,
    });
    worker.request({ text: 'x' }).catch(() => {});
    setTimeout(() => { process.stdout.write(String(worker.pid) + '\\n'); }, 400);
    setInterval(() => {}, 1000);
  `;
  const child = spawn(process.execPath, ['--input-type=module', '-e', harness], {
    stdio: ['ignore', 'pipe', 'ignore'],
    env: { PATH: process.env.PATH ?? '/usr/bin:/bin' },
  });
  t.after(() => {
    try {
      child.kill('SIGKILL');
    } catch {
      // Already gone.
    }
  });

  const workerPid = await new Promise((resolve, reject) => {
    let text = '';
    const timer = setTimeout(() => reject(new Error('harness did not report a pid')), 5000);
    child.stdout.setEncoding('utf8');
    child.stdout.on('data', (chunk) => {
      text += chunk;
      const line = text.split('\n')[0];
      if (line && /^\d+$/.test(line)) {
        clearTimeout(timer);
        resolve(Number(line));
      }
    });
    child.on('exit', () => {
      clearTimeout(timer);
      reject(new Error('harness exited early'));
    });
  });

  const alive = () => {
    try {
      process.kill(workerPid, 0);
      return true;
    } catch {
      return false;
    }
  };
  assert.equal(alive(), true);

  process.kill(child.pid, 'SIGKILL');
  for (let i = 0; i < 50 && alive(); i += 1) await delay(100);
  assert.equal(alive(), false, 'the worker must exit on stdin EOF after its parent dies');
});

test('transcribe accepts an allowlisted model and vocabulary and passes them to the worker', async (t) => {
  let seen = null;
  const worker = { async request(payload) { seen = payload; return { text: 'ok', model: payload.model ?? 'haas-ja-v1.0-q8_0' }; } };
  const { api, token } = await bridge(t, { worker, scopes: ['voice:transcribe'] });
  for (const model of ['gemini-4-hydrogen', 'gemini-transcribe-1', 'gemini-transcribe-1-smart', 'gemini-transcribe-live-1', 'gemini-transcribe-live-1-smart']) {
    const res = await api.request('/v1/voice/transcribe', {
      method: 'POST', token,
      body: { pcm16: pcm(), sampleRate: 16000, model, vocabulary: ['Campanula', 'LAA'] },
    });
    assert.equal(res.status, 200, model);
    assert.equal(seen.model, model);
    assert.deepEqual(seen.vocabulary, ['Campanula', 'LAA']);
    assert.equal(res.body.data.model, model);
  }
  const omitted = await api.request('/v1/voice/transcribe', { method: 'POST', token, body: { pcm16: pcm(), sampleRate: 16000 } });
  assert.equal(omitted.status, 200);
  assert.equal('model' in seen, false, 'an omitted model is left to the worker default (Haas)');
});

test('transcribe validates Smart mode options for Gemini Transcribe and refuses mode for Haas', async (t) => {
  const worker = stubWorker({ STUB_ECHO_TRANSCRIBE: '1' });
  const { api, token } = await bridge(t, { worker, scopes: ['voice:transcribe'] });
  const explicitSmart = await api.request('/v1/voice/transcribe', {
    method: 'POST', token,
    body: { pcm16: pcm(1_920_000), sampleRate: 16000, model: 'gemini-transcribe-1', mode: 'smart', vocabulary: ['Campanula'] },
  });
  assert.equal(explicitSmart.status, 200);
  assert.deepEqual(JSON.parse(explicitSmart.body.data.text), { model: 'gemini-transcribe-1', vocabulary: ['Campanula'], mode: 'smart' });

  const smartId = await api.request('/v1/voice/transcribe', {
    method: 'POST', token,
    body: { pcm16: pcm(1_920_000), sampleRate: 16000, model: 'gemini-transcribe-live-1-smart' },
  });
  assert.equal(smartId.status, 200);
  assert.deepEqual(JSON.parse(smartId.body.data.text), { model: 'gemini-transcribe-live-1-smart', vocabulary: null });

  for (const bad of [
    { mode: 'smart' }, // Haas default
    { model: 'haas-ja-v1.0-q8_0', mode: 'smart' },
    { model: 'gemini-transcribe-1', mode: 'fast' },
    { model: 'gemini-transcribe-1', mode: true },
    { model: 'gemini-transcribe-1-smart', mode: 'verbatim' },
  ]) {
    const res = await api.request('/v1/voice/transcribe', {
      method: 'POST', token,
      body: { pcm16: pcm(), sampleRate: 16000, ...bad },
    });
    assert.equal(res.status, 400, JSON.stringify(bad));
    assert.equal(res.body.error.code, 'payload_invalid');
  }
});

test('transcribe refuses an unknown model or malformed vocabulary', async (t) => {
  const { api, token } = await bridge(t, { worker: stubWorker(), scopes: ['voice:transcribe'] });
  const bad = [
    { model: 'deepseek-v4.1-flash' },
    { model: 3 },
    { vocabulary: 'LAA' },
    { vocabulary: Array.from({ length: 41 }, (_, i) => `w${i}`) },
    { vocabulary: ['x'.repeat(81)] },
    { vocabulary: ['a\nb'] },
    { vocabulary: [''] },
  ];
  for (const extra of bad) {
    const res = await api.request('/v1/voice/transcribe', { method: 'POST', token, body: { pcm16: pcm(), sampleRate: 16000, ...extra } });
    assert.equal(res.status, 400, JSON.stringify(Object.keys(extra)));
  }
});


test('transcribe migrates retired LFM3 and Whisper ids to Haas while rejecting unknown models', async (t) => {
  let seen = null;
  const worker = { async request(payload) { seen = payload; return { text: 'ok', model: payload.model }; } };
  const { api, token } = await bridge(t, { worker, scopes: ['voice:transcribe'] });
  for (const retired of ['mac-lfm3', 'mac-whisper']) {
    const res = await api.request('/v1/voice/transcribe', {
      method: 'POST', token, body: { pcm16: pcm(), sampleRate: 16000, model: retired },
    });
    assert.equal(res.status, 200, retired);
    assert.equal(seen.model, 'haas-ja-v1.5-q8_0');
    assert.equal(res.body.data.model, 'haas-ja-v1.5-q8_0');
  }
  for (const unknown of ['whisper', 'deepseek-v4.1-flash', 'gemini-transcribe-live-1-preview']) {
    const res = await api.request('/v1/voice/transcribe', {
      method: 'POST', token, body: { pcm16: pcm(), sampleRate: 16000, model: unknown },
    });
    assert.equal(res.status, 400, unknown);
    assert.equal(res.body.error.code, 'payload_invalid');
  }
});

test('worker childEnv forwards USER (falling back to os.userInfo().username)', async (t) => {
  function fakeSpawnCapture() {
    let capturedEnv = null;
    const spawnImpl = (_cmd, _args, options) => {
      capturedEnv = options.env;
      const proc = new EventEmitter();
      proc.exitCode = null;
      proc.pid = 99999;
      proc.stdout = new EventEmitter();
      proc.stderr = Object.assign(new EventEmitter(), { resume() {} });
      proc.stdin = Object.assign(new EventEmitter(), {
        write(line) {
          const msg = JSON.parse(line);
          queueMicrotask(() => {
            proc.stdout.emit('data', Buffer.from(`${JSON.stringify({ id: msg.id, ok: true, text: 'ok' })}\n`));
          });
        },
      });
      proc.kill = () => {
        proc.exitCode = 0;
        queueMicrotask(() => proc.emit('exit', 0));
      };
      return proc;
    };
    return { spawnImpl, getEnv: () => capturedEnv };
  }

  const savedUser = process.env.USER;
  t.after(() => {
    if (savedUser === undefined) delete process.env.USER;
    else process.env.USER = savedUser;
  });

  process.env.USER = 'custom-user';
  const withEnv = fakeSpawnCapture();
  const w1 = createVoiceWorker({ command: 'voice-worker', spawnImpl: withEnv.spawnImpl });
  t.after(() => w1.stop());
  await w1.request({ text: 'hello', language: 'ja' });
  assert.equal(withEnv.getEnv().USER, 'custom-user');

  delete process.env.USER;
  const withoutEnv = fakeSpawnCapture();
  const w2 = createVoiceWorker({ command: 'voice-worker', spawnImpl: withoutEnv.spawnImpl });
  t.after(() => w2.stop());
  await w2.request({ text: 'hello', language: 'ja' });
  assert.equal(withoutEnv.getEnv().USER, userInfo().username);
});

test('the stdio worker wire keeps transcribe model and vocabulary', async (t) => {
  const worker = stubWorker({ STUB_ECHO_TRANSCRIBE: '1' });
  const { api, token } = await bridge(t, { worker, scopes: ['voice:transcribe'] });
  const res = await api.request('/v1/voice/transcribe', {
    method: 'POST', token,
    body: { pcm16: pcm(), sampleRate: 16000, model: 'mac-haas', vocabulary: ['Campanula', 'LAA'] },
  });
  assert.equal(res.status, 200);
  assert.deepEqual(JSON.parse(res.body.data.text), { model: 'mac-haas', vocabulary: ['Campanula', 'LAA'] });
});

// --- dictionary synchronization --------------------------------------------

function voiceRow(id, updatedAt, text = `voice-${id}`) {
  return { id, text, misheard: [], origin: 'manual', added: updatedAt, updatedAt };
}

function keyboardRow(id, updatedAt, surface = `word-${id}`) {
  return { id, reading: 'よみ', surface, kind: 'word', updatedAt, deletedAt: null };
}

async function syncDictionary(api, token, body) {
  return api.request('/v1/voice/dictionary/sync', { method: 'POST', token, body });
}

test('hiragana staff names and DeepInfra are corrected from the voice dictionary', (t) => {
  const dataDir = mkdtempSync(join(tmpdir(), 'laa-voice-dict-'));
  t.after(() => rmSync(dataDir, { recursive: true, force: true }));
  const terms = [
    ['Monet', ['もねっと']], ['Ada', ['えいだ']], ['Morgan', ['もーがん']], ['Talos', ['たろす']],
    ['Fermi', ['ふぇるみ']], ['Iris', ['あいりす']], ['Veritas', ['うぇりたす']], ['Argus', ['あーがす']],
    ['Shannon', ['しゃのん']], ['Flora', ['ふろーら']], ['Kepler', ['けぷらー']], ['Solon', ['そろん']],
    ['DeepInfra', ['でぃーぷいんふら']],
  ].map(([text, misheard], index) => ({
    id: `99999999-9999-4999-8999-${String(index + 1).padStart(12, '0')}`,
    text, misheard, origin: 'manual',
    added: '2026-12-18T00:00:00.000Z', updatedAt: '2026-12-18T00:00:00.000Z',
  }));
  writeFileSync(join(dataDir, 'dictionary.json'), JSON.stringify({ terms, tombstones: [], syncVersion: 1 }), { mode: 0o600 });
  assert.equal(
    correctWithVoiceDictionary('もねっと、えいだ、もーがん、たろす、ふぇるみ、あいりす、うぇりたす、あーがす、しゃのん、ふろーら、けぷらー、そろん、でぃーぷいんふら', dataDir),
    'Monet、Ada、Morgan、Talos、Fermi、Iris、Veritas、Argus、Shannon、Flora、Kepler、Solon、DeepInfra',
  );
  // Blocked high-collision Japanese particles/short-kana must never turn 〜もね into Monet.
  const pollutedDir = markerDir(t);
  const now = new Date().toISOString();
  writeFileSync(join(pollutedDir, 'dictionary.json'), JSON.stringify({
    terms: [
      { id: 'monet-polluted', text: 'Monet', misheard: ['モネット', 'もね', 'もねい', 'もねと', 'もねー', 'モネ'], origin: 'manual', added: now, updatedAt: now },
      { id: 'ada-polluted', text: 'Ada', misheard: ['エイダ', 'あだ'], origin: 'manual', added: now, updatedAt: now },
      { id: 'pi-polluted', text: 'Pi', misheard: ['パイ'], origin: 'manual', added: now, updatedAt: now },
    ],
    tombstones: [],
    syncVersion: 1,
  }));
  const particleLine = '情報とかもね、さっきもね、資金もね、線もね、速度的にもね、これもね、あだ名とパイソン';
  assert.equal(correctWithVoiceDictionary(particleLine, pollutedDir), particleLine);
  assert.equal(correctWithVoiceDictionary('モネットとエイダ', pollutedDir), 'MonetとAda');
});

test('dictionary routes use only the voice polish scope and return empty state', async (t) => {
  const dataDir = markerDir(t);
  const { api, token } = await bridge(t, { dataDir });
  const transcribeOnly = await api.token(['voice:transcribe']);
  const refused = await api.request('/v1/voice/dictionary', { token: transcribeOnly });
  assert.equal(refused.status, 403);
  assert.equal(refused.body.error.code, 'insufficient_scope');

  const res = await api.request('/v1/voice/dictionary', { token });
  assert.equal(res.status, 200);
  assert.deepEqual(res.body.data, {
    entries: [], tombstones: [], keyboardEntries: [], keyboardTombstones: [],
    versions: { voice: 0, keyboard: 0 },
  });
});

test('legacy Mac voice terms without updatedAt remain readable and restore', async (t) => {
  const dataDir = markerDir(t);
  writeFileSync(join(dataDir, 'dictionary.json'), `${JSON.stringify({
    terms: [{ id: '77777777-7777-4777-8777-777777777777', text: 'Legacy', misheard: [], origin: 'manual', added: '2026-10-31T07:32:36Z' }],
  }, null, 2)}\n`, { mode: 0o600 });
  const { api, token } = await bridge(t, { dataDir });
  const res = await api.request('/v1/voice/dictionary', { token });
  assert.equal(res.status, 200);
  assert.equal(res.body.data.entries.length, 1);
  assert.equal(res.body.data.entries[0].updatedAt, '2026-10-31T07:32:36.000Z');
  const restored = await syncDictionary(api, token, { entries: [], tombstones: [], keyboardEntries: [], keyboardTombstones: [] });
  assert.equal(restored.status, 200);
  assert.deepEqual(restored.body.data.entries.map((row) => row.text), ['Legacy']);
});

test('empty reinstall state merges without deleting Mac voice or keyboard words', async (t) => {
  const dataDir = markerDir(t);
  const { api, token } = await bridge(t, { dataDir });
  const voice = voiceRow('11111111-1111-4111-8111-111111111111', '2026-01-01T00:00:01.000Z', 'Campanula');
  const keyboard = keyboardRow('22222222-2222-4222-8222-222222222222', '2026-01-01T00:00:02.000Z', '風鈴草');
  const first = await syncDictionary(api, token, {
    entries: [voice], tombstones: [], keyboardEntries: [keyboard], keyboardTombstones: [],
  });
  assert.equal(first.status, 200);
  assert.equal(first.body.data.entries.length, 1);
  assert.equal(first.body.data.keyboardEntries.length, 1);

  // This is the reinstall shape: no rows and no tombstones. It must restore,
  // never truncate the Mac copy.
  const restored = await syncDictionary(api, token, { entries: [], tombstones: [], keyboardEntries: [], keyboardTombstones: [] });
  assert.equal(restored.status, 200);
  assert.deepEqual(restored.body.data.entries.map((row) => row.text), ['Campanula']);
  assert.deepEqual(restored.body.data.keyboardEntries.map((row) => row.surface), ['風鈴草']);
  assert.equal(restored.body.data.versions.voice >= 1, true);
  assert.equal(restored.body.data.versions.keyboard >= 1, true);
});

test('keyboard tombstones win deletion ties and newer re-additions restore the row', async (t) => {
  const dataDir = markerDir(t);
  const { api, token } = await bridge(t, { dataDir });
  const id = '33333333-3333-4333-8333-333333333333';
  const created = keyboardRow(id, '2026-01-01T00:00:01.000Z', 'LAA');
  let res = await syncDictionary(api, token, { keyboardEntries: [created] });
  assert.equal(res.status, 200);
  assert.equal(res.body.data.keyboardEntries.length, 1);

  const tombstone = { id, deletedAt: '2026-01-01T00:00:02.000Z' };
  res = await syncDictionary(api, token, { keyboardEntries: [], keyboardTombstones: [tombstone] });
  assert.equal(res.status, 200);
  assert.deepEqual(res.body.data.keyboardEntries, []);
  assert.equal(res.body.data.keyboardTombstones.length, 1);

  // A stale copy of the row cannot resurrect it.
  res = await syncDictionary(api, token, { keyboardEntries: [created], keyboardTombstones: [] });
  assert.equal(res.status, 200);
  assert.deepEqual(res.body.data.keyboardEntries, []);

  // A strictly newer re-addition is explicit user intent and wins.
  const readded = keyboardRow(id, '2026-01-01T00:00:03.000Z', 'LAA');
  res = await syncDictionary(api, token, { keyboardEntries: [readded], keyboardTombstones: [tombstone] });
  assert.equal(res.status, 200);
  assert.deepEqual(res.body.data.keyboardEntries.map((row) => row.surface), ['LAA']);
});

test('voice lexicon tombstones propagate without zombie resurrection', async (t) => {
  const dataDir = markerDir(t);
  const { api, token } = await bridge(t, { dataDir });
  const id = '44444444-4444-4444-8444-444444444444';
  const created = voiceRow(id, '2026-01-01T00:00:01.000Z', 'Vercel');
  let res = await syncDictionary(api, token, { entries: [created] });
  assert.equal(res.status, 200);
  const tombstone = { id, deletedAt: '2026-01-01T00:00:02.000Z' };
  res = await syncDictionary(api, token, { entries: [], tombstones: [tombstone] });
  assert.deepEqual(res.body.data.entries, []);
  res = await syncDictionary(api, token, { entries: [created], tombstones: [] });
  assert.deepEqual(res.body.data.entries, []);
  const readded = voiceRow(id, '2026-01-01T00:00:03.000Z', 'Vercel');
  res = await syncDictionary(api, token, { entries: [readded], tombstones: [tombstone] });
  assert.deepEqual(res.body.data.entries.map((row) => row.text), ['Vercel']);
});

test('dictionary sync rejects malformed rows before touching storage', async (t) => {
  const dataDir = markerDir(t);
  const { api, token } = await bridge(t, { dataDir });
  for (const body of [
    { entries: [{}] },
    { keyboardEntries: [{ id: 'x', reading: 'よみ', surface: 'word', kind: 'word', updatedAt: 'bad' }] },
    { keyboardTombstones: [{ id: 'x' }] },
    { keyboardEntries: [], unexpected: true },
  ]) {
    const res = await syncDictionary(api, token, body);
    assert.equal(res.status, 400, JSON.stringify(body));
    assert.equal(res.body.error.code, 'payload_invalid');
  }
  const after = await api.request('/v1/voice/dictionary', { token });
  assert.deepEqual(after.body.data.entries, []);
  assert.deepEqual(after.body.data.keyboardEntries, []);
});

test('unrequested /v1/voice/translate route is not mounted and returns 404', async (t) => {
  const { api, token } = await bridge(t, { worker: stubWorker() });
  const res = await api.request('/v1/voice/translate', {
    method: 'POST',
    token,
    body: { text: 'こんにちは', targetLanguage: 'en', consentGranted: true },
  });
  assert.equal(res.status, 404);
});
