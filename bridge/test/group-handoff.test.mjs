import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createStore } from '../src/store.mjs';
import { createBridge } from '../src/http.mjs';
import { hashToken, newDevice, randomToken } from '../src/auth.mjs';
import { formatAllStaffHandoffMessage } from '../src/routes/group-handoff.mjs';

function makeBridge() {
  const dir = mkdtempSync(join(tmpdir(), 'laa-handoff-'));
  const store = createStore({ dir });
  const token = randomToken();
  store.mutate((s) => {
    const dev = newDevice({ id: 'dev_handoff', name: 'iPhone', scopes: ['sessions:read', 'sessions:write'], platform: 'ios', now: 1_700_000_000_000 });
    dev.tokenHash = hashToken(token);
    s.devices[dev.id] = dev;
  });
  const bridge = createBridge({
    store,
    routeOptions: {
      personalAlerts: { autoStart: false },
    },
    log: null,
  });
  return { dir, token, bridge };
}

describe('All Staff 1:1 handoff route', () => {
  it('formats specialist handoff with @Monet mention and preserves speaker', () => {
    const formatted = formatAllStaffHandoffMessage({
      fromProfile: 'laa-cto',
      text: 'Whisper large v3 turbo を Campanula に追加し、Colab A100 確保を調整したい。',
      mentionMonet: true,
    });
    assert.equal(formatted.speaker, 'laa-cto');
    assert.equal(formatted.mentionMonet, true);
    assert.match(formatted.handoffMessage, /^@Monet 【1対1会話（Ada）からの引き継ぎ】/);
    assert.match(formatted.handoffMessage, /Whisper large v3 turbo/);
  });

  it('does not double-prefix @Monet when text already mentions Monet, and skips mention for Monet itself', () => {
    const withMention = formatAllStaffHandoffMessage({
      fromProfile: 'laa-design',
      text: '@Monet この案をAll Staffに共有します。',
      mentionMonet: true,
    });
    assert.equal(withMention.mentionMonet, true);
    assert.doesNotMatch(withMention.handoffMessage, /^@Monet/);

    const fromMonet = formatAllStaffHandoffMessage({
      fromProfile: 'laa-monet',
      text: '1対1での相談内容を共有します。',
      mentionMonet: true,
    });
    assert.equal(fromMonet.speaker, 'laa-monet');
    assert.equal(fromMonet.mentionMonet, false);
    assert.match(fromMonet.handoffMessage, /^【1対1会話（Monet）からの共有】/);
  });

  it('returns handoffMessage via HTTP with idempotency protection and validates inputs', async () => {
    const { dir, token, bridge } = makeBridge();
    const addr = await bridge.listen({ port: 0, host: '127.0.0.1' });
    const base = `http://127.0.0.1:${addr.port}`;
    try {
      const res = await fetch(`${base}/v1/groups/all-staff/handoff`, {
        method: 'POST',
        headers: {
          authorization: `Bearer ${token}`,
          'content-type': 'application/json',
          'idempotency-key': 'handoff-ada-001',
        },
        body: JSON.stringify({
          fromProfile: 'laa-cto',
          text: 'Haas と Gemini Transcribe を残した上で Whisper large-v3-turbo を追加する件',
          mentionMonet: true,
          sessionId: '20261213_092554_6581fb',
          messageId: 'msg-12163',
        }),
      });
      assert.equal(res.status, 201);
      const doc = await res.json();
      assert.equal(doc.data.targetGroup, 'all-staff');
      assert.equal(doc.data.fromProfile, 'laa-cto');
      assert.equal(doc.data.staffName, 'Ada');
      assert.equal(doc.data.mentionMonet, true);
      assert.match(doc.data.handoffMessage, /^@Monet 【1対1会話（Ada）からの引き継ぎ】/);

      const replay = await fetch(`${base}/v1/groups/all-staff/handoff`, {
        method: 'POST',
        headers: {
          authorization: `Bearer ${token}`,
          'content-type': 'application/json',
          'idempotency-key': 'handoff-ada-001',
        },
        body: JSON.stringify({
          fromProfile: 'laa-cto',
          text: 'Haas と Gemini Transcribe を残した上で Whisper large-v3-turbo を追加する件',
          mentionMonet: true,
          sessionId: '20261213_092554_6581fb',
          messageId: 'msg-12163',
        }),
      });
      assert.equal(replay.status, 201);
      assert.equal(replay.headers.get('idempotency-replayed'), 'true');
      const replayDoc = await replay.json();
      assert.equal(replayDoc.data.id, doc.data.id);

      const bad = await fetch(`${base}/v1/groups/all-staff/handoff`, {
        method: 'POST',
        headers: {
          authorization: `Bearer ${token}`,
          'content-type': 'application/json',
          'idempotency-key': 'handoff-bad-profile',
        },
        body: JSON.stringify({ fromProfile: 'laa-monet-uncensored', text: 'test' }),
      });
      assert.equal(bad.status, 400);
    } finally {
      await bridge.close();
      rmSync(dir, { recursive: true, force: true });
    }
  });
});
