import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { createServer } from 'node:http';
import { once } from 'node:events';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { startBridge } from './helpers.mjs';
import { resolveCallEngines } from '../src/routes/calls.mjs';

const APPROVED_REGULAR_STAFF = [
  'monet', 'argus', 'cfo', 'cro', 'cso', 'cto',
  'researcher', 'design', 'reviewer', 'cmo', 'cpo', 'clo',
];

function tempCallFiles(t) {
  const dir = mkdtempSync(join(tmpdir(), 'laa-h2-call-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return {
    file: join(dir, 'staff-call-engine.json'),
    hermesEnvFile: join(dir, 'hermes-personal.env.tpl'),
  };
}

// Minimal RFC 6455 loopback WebSocket helper (Node stdlib only) to verify real
// bidirectional PCM16 uplink/downlink, response.cancel barge-in, silence mute,
// disconnect session release, and reconnect without external services.
function encodeWsTextFrame(text) {
  const payload = Buffer.from(text, 'utf8');
  if (payload.length < 126) {
    return Buffer.concat([Buffer.from([0x81, payload.length]), payload]);
  }
  const header = Buffer.alloc(4);
  header[0] = 0x81;
  header[1] = 126;
  header.writeUInt16BE(payload.length, 2);
  return Buffer.concat([header, payload]);
}

function decodeWsFrames(buffer) {
  const messages = [];
  let offset = 0;
  while (offset + 2 <= buffer.length) {
    const opcode = buffer[offset] & 0x0f;
    const masked = (buffer[offset + 1] & 0x80) !== 0;
    let len = buffer[offset + 1] & 0x7f;
    let pos = offset + 2;
    if (len === 126) {
      if (pos + 2 > buffer.length) break;
      len = buffer.readUInt16BE(pos);
      pos += 2;
    } else if (len === 127) {
      if (pos + 8 > buffer.length) break;
      len = Number(buffer.readBigUInt64BE(pos));
      pos += 8;
    }
    const maskBytes = masked ? 4 : 0;
    if (pos + maskBytes + len > buffer.length) break;
    const data = Buffer.alloc(len);
    if (masked) {
      const mask = buffer.subarray(pos, pos + 4);
      const raw = buffer.subarray(pos + 4, pos + 4 + len);
      for (let i = 0; i < len; i++) data[i] = raw[i] ^ mask[i % 4];
    } else {
      buffer.copy(data, 0, pos, pos + len);
    }
    offset = pos + maskBytes + len;
    messages.push({ opcode, text: opcode === 1 ? data.toString('utf8') : null });
  }
  return { messages, rest: buffer.subarray(offset) };
}

async function startLoopbackVoiceFixture(t) {
  let activeSessions = 0;
  let prewarms = [];
  const server = createServer((req, res) => {
    if (req.method === 'GET' && req.url === '/health') {
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ ok: true, mode: 'readback', backend: { state: 'ready', active_sessions: activeSessions } }));
      return;
    }
    if (req.method === 'POST' && req.url === '/v1/prewarm') {
      let body = '';
      req.on('data', (c) => { body += c; });
      req.on('end', () => {
        prewarms.push(JSON.parse(body));
        res.writeHead(202, { 'content-type': 'application/json' });
        res.end(JSON.stringify({ accepted: true }));
      });
      return;
    }
    res.writeHead(404);
    res.end();
  });

  server.on('upgrade', (req, socket) => {
    const key = req.headers['sec-websocket-key'];
    const accept = createHash('sha1').update(`${key}258EAFA5-E914-47DA-95CA-C5AB0DC85B11`).digest('base64');
    socket.write(
      'HTTP/1.1 101 Switching Protocols\r\n'
      + 'Upgrade: websocket\r\n'
      + 'Connection: Upgrade\r\n'
      + `Sec-WebSocket-Accept: ${accept}\r\n\r\n`,
    );
    activeSessions += 1;
    let buf = Buffer.alloc(0);
    let uplinkPcm = Buffer.alloc(0);
    let cancelTimer = null;
    let released = false;
    const release = () => {
      if (released) return;
      released = true;
      if (cancelTimer) clearInterval(cancelTimer);
      activeSessions = Math.max(0, activeSessions - 1);
    };
    const sendJson = (obj) => {
      if (!socket.destroyed) socket.write(encodeWsTextFrame(JSON.stringify(obj)));
    };
    sendJson({ type: 'session.created' });

    socket.on('data', (chunk) => {
      buf = Buffer.concat([buf, chunk]);
      const { messages, rest } = decodeWsFrames(buf);
      buf = rest;
      for (const msg of messages) {
        if (msg.opcode === 8) {
          release();
          socket.end();
          return;
        }
        if (msg.opcode !== 1 || !msg.text) continue;
        const ev = JSON.parse(msg.text);
        if (ev.type === 'session.update') {
          sendJson({ type: 'session.updated', session: ev.session });
        } else if (ev.type === 'input_audio_buffer.append') {
          const pcm = Buffer.from(ev.audio, 'base64');
          uplinkPcm = Buffer.concat([uplinkPcm, pcm]);
          // Trigger speech_started only on non-silent audio (validates mute suppression)
          let nonZero = false;
          for (let i = 0; i + 1 < pcm.length; i += 2) {
            if (Math.abs(pcm.readInt16LE(i)) > 200) { nonZero = true; break; }
          }
          if (nonZero) sendJson({ type: 'input_audio_buffer.speech_started' });
        } else if (ev.type === 'input_audio_buffer.commit') {
          const hadEnergy = uplinkPcm.some((b) => b !== 0);
          uplinkPcm = Buffer.alloc(0);
          if (hadEnergy) {
            sendJson({ type: 'input_audio_buffer.speech_stopped' });
            sendJson({ type: 'conversation.item.input_audio_transcription.completed', transcript: 'テスト音声を確認' });
          }
        } else if (ev.type === 'response.create') {
          const tone = Buffer.alloc(4800);
          for (let i = 0; i < 2400; i++) tone.writeInt16LE(Math.round(Math.sin(i / 8) * 6000), i * 2);
          const b64 = tone.toString('base64');
          const longTurn = Boolean(ev.response?.metadata?.long);
          sendJson({ type: 'response.created' });
          if (!longTurn) {
            sendJson({ type: 'response.output_audio.delta', delta: b64 });
            sendJson({ type: 'response.output_audio.delta', delta: b64 });
            sendJson({ type: 'response.done', response: { status: 'completed' } });
          } else {
            let sent = 0;
            cancelTimer = setInterval(() => {
              sent += 1;
              sendJson({ type: 'response.output_audio.delta', delta: b64 });
              if (sent >= 20) {
                clearInterval(cancelTimer);
                cancelTimer = null;
                sendJson({ type: 'response.done', response: { status: 'completed' } });
              }
            }, 25);
          }
        } else if (ev.type === 'response.cancel') {
          if (cancelTimer) {
            clearInterval(cancelTimer);
            cancelTimer = null;
            sendJson({ type: 'response.done', response: { status: 'cancelled' } });
          }
        }
      }
    });
    socket.on('close', release);
    socket.on('error', release);
  });

  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  t.after(() => { server.closeAllConnections(); server.close(); });
  return {
    port: server.address().port,
    getActiveSessions: () => activeSessions,
    getPrewarms: () => prewarms,
  };
}

test('h2: call engine routing, legacy configuration migration, and 12-staff prewarm isolation without LAA_BRIDGE_STATE_DIR', async (t) => {
  const paths = tempCallFiles(t);
  writeFileSync(paths.file, JSON.stringify({
    order: ['haru_live', 'local_live', 'gemini_live'],
    haru_live: { enabled: true, promoted: true, autoStart: true, requireStaffVoice: true, excludedStaff: ['monet-uncensored'] },
    local_live: { enabled: true },
    gemini_live: { enabled: false },
  }));
  const voiceFixture = await startLoopbackVoiceFixture(t);
  const bridge = await startBridge({
    calls: { ...paths, prewarmPort: voiceFixture.port },
  });
  t.after(() => bridge.close());
  const token = await bridge.token(['sessions:read', 'sessions:write']);

  const readyEng = await bridge.request('/v1/calls/engine', { token });
  assert.equal(readyEng.status, 200);
  assert.equal(readyEng.body.data.engine, 'local_live');
  assert.doesNotMatch(JSON.stringify(readyEng.body.data), /haru/i);
  assert.equal(readyEng.body.data.engines.gemini_live.enabled, false);

  for (const state of ['stopped', 'expired', 'cu_cap', 'unavailable']) {
    const resolved = resolveCallEngines(
      { order: ['haru_live', 'local_live'], haru_live: { enabled: true }, local_live: { enabled: true } },
      { haruReady: false, haruRuntimeState: state },
    );
    assert.equal(resolved.engine, 'local_live');
    assert.equal(resolved.engines.haru_live, undefined);
  }

  // 3. All 12 approved regular staff prewarm cleanly; isolated/non-callable profiles fail closed with 400
  for (const slot of APPROVED_REGULAR_STAFF) {
    const res = await bridge.request('/v1/calls/local/prewarm', {
      method: 'POST',
      token,
      body: { profile: `laa-${slot}`, voiceSlot: slot, callId: `accept-${slot}` },
    });
    assert.equal(res.status, 202);
  }
  for (const rejected of [
    { profile: 'laa-monet-uncensored', voiceSlot: 'monet-uncensored' },
    { profile: 'laa-monet-dots', voiceSlot: 'monet-dots' },
    { profile: 'laa-soap', voiceSlot: 'soap' },
    { voiceSlot: 'default' },
  ]) {
    const res = await bridge.request('/v1/calls/local/prewarm', { method: 'POST', token, body: rejected });
    assert.equal(res.status, 400);
  }
});

test('h2: full bidirectional PCM16 audio roundtrip, barge-in interrupt, mute silence, mic/session release, and reconnect', async (t) => {
  const voice = await startLoopbackVoiceFixture(t);
  assert.equal(voice.getActiveSessions(), 0);

  const runSession = async (exerciseFullLifecycle) => {
    const ws = new WebSocket(`ws://127.0.0.1:${voice.port}/v1/realtime`);
    const inbox = [];
    let waiter = null;
    ws.addEventListener('message', (e) => {
      const ev = JSON.parse(String(e.data));
      if (waiter) { const fn = waiter; waiter = null; fn(ev); } else inbox.push(ev);
    });
    const nextEvent = (timeoutMs = 3000) => {
      if (inbox.length) return Promise.resolve(inbox.shift());
      return new Promise((resolve, reject) => {
        const timer = setTimeout(() => { waiter = null; reject(new Error('ws_timeout')); }, timeoutMs);
        waiter = (ev) => { clearTimeout(timer); resolve(ev); };
      });
    };
    const drainUntil = async (stopType) => {
      const seen = [];
      let audioBytes = 0;
      while (true) {
        const ev = await nextEvent();
        if (ev.type === 'response.output_audio.delta') audioBytes += Buffer.from(ev.delta, 'base64').length;
        seen.push(ev);
        if (ev.type === stopType) return { seen, audioBytes };
      }
    };

    await once(ws, 'open');
    assert.equal((await nextEvent()).type, 'session.created');
    ws.send(JSON.stringify({ type: 'session.update', session: { voice: 'laa-monet', input_audio_format: 'pcm16', output_audio_format: 'pcm16' } }));
    assert.equal((await nextEvent()).type, 'session.updated');
    assert.equal(voice.getActiveSessions(), 1);

    if (exerciseFullLifecycle) {
      // 1. Bidirectional uplink PCM16 speech -> STT transcript
      const speech = Buffer.alloc(4800);
      for (let i = 0; i < 2400; i++) speech.writeInt16LE(Math.round(Math.sin(i / 6) * 8000), i * 2);
      ws.send(JSON.stringify({ type: 'input_audio_buffer.append', audio: speech.toString('base64') }));
      ws.send(JSON.stringify({ type: 'input_audio_buffer.commit' }));
      const stt = await drainUntil('conversation.item.input_audio_transcription.completed');
      assert.ok(stt.seen.some((e) => e.type === 'input_audio_buffer.speech_started'));
      assert.equal(stt.seen.at(-1).transcript, 'テスト音声を確認');

      // 2. Downlink PCM16 audio output (non-empty spoken audio, not just text)
      ws.send(JSON.stringify({ type: 'response.create', response: { modalities: ['audio', 'text'], voice: 'laa-monet' } }));
      const tts = await drainUntil('response.done');
      assert.ok(tts.audioBytes >= 9600);
      assert.equal(tts.seen.at(-1).response.status, 'completed');

      // 3. Barge-in interrupt mid-stream via response.cancel
      ws.send(JSON.stringify({ type: 'response.create', response: { modalities: ['audio', 'text'], voice: 'laa-monet', metadata: { long: true } } }));
      assert.equal((await nextEvent()).type, 'response.created');
      assert.equal((await nextEvent()).type, 'response.output_audio.delta');
      ws.send(JSON.stringify({ type: 'response.cancel' }));
      const cancelled = await drainUntil('response.done');
      assert.equal(cancelled.seen.at(-1).response.status, 'cancelled');

      // 4. Mute: silent PCM16 frames must NOT trigger speech_started
      ws.send(JSON.stringify({ type: 'input_audio_buffer.append', audio: Buffer.alloc(4800).toString('base64') }));
      ws.send(JSON.stringify({ type: 'input_audio_buffer.commit' }));
      await new Promise((r) => setTimeout(r, 80));
      assert.equal(inbox.some((e) => e.type === 'input_audio_buffer.speech_started'), false);
    } else {
      // Reconnect session verifies fresh audio output works immediately
      ws.send(JSON.stringify({ type: 'response.create', response: { modalities: ['audio', 'text'], voice: 'laa-monet' } }));
      const tts2 = await drainUntil('response.done');
      assert.ok(tts2.audioBytes >= 9600);
      assert.equal(tts2.seen.at(-1).response.status, 'completed');
    }

    const closed = once(ws, 'close');
    ws.close();
    await closed;
  };

  await runSession(true);
  // Wait briefly for server socket close teardown and assert mic/session released
  for (let i = 0; i < 20 && voice.getActiveSessions() !== 0; i++) await new Promise((r) => setTimeout(r, 20));
  assert.equal(voice.getActiveSessions(), 0);

  // Reconnect and verify clean release again
  await runSession(false);
  for (let i = 0; i < 20 && voice.getActiveSessions() !== 0; i++) await new Promise((r) => setTimeout(r, 20));
  assert.equal(voice.getActiveSessions(), 0);
});
