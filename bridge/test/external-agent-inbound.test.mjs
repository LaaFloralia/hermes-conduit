import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createStore } from '../src/store.mjs';
import { createBridge } from '../src/http.mjs';
import { hashToken, newDevice, randomToken } from '../src/auth.mjs';
import {
  sanitizeInboundText,
  validateInboundSecurity,
  validatePublicHttpsUrl,
} from '../src/routes/external-agent-inbound.mjs';

function makeBridge({ nowRef = { value: Date.parse('2026-12-14T05:00:00Z') }, limits = {}, notifyMock = null } = {}) {
  const dir = mkdtempSync(join(tmpdir(), 'laa-ext-inbound-'));
  const store = createStore({ dir });
  const deviceToken = randomToken();
  const readOnlyToken = randomToken();
  const monetToken = randomToken();
  const monetTokenHash = createHash('sha256').update(monetToken).digest('hex');

  store.mutate((s) => {
    const dev = newDevice({ id: 'dev_owner', name: 'iPhone', scopes: ['sessions:read', 'sessions:write'], platform: 'ios', now: nowRef.value });
    dev.tokenHash = hashToken(deviceToken);
    s.devices[dev.id] = dev;

    const ro = newDevice({ id: 'dev_ro', name: 'ReadOnly', scopes: ['sessions:read'], platform: 'ios', now: nowRef.value });
    ro.tokenHash = hashToken(readOnlyToken);
    s.devices[ro.id] = ro;
  });

  const notifications = [];
  const notify = notifyMock ?? (async (evt) => {
    notifications.push(evt);
    return { delivered: true };
  });

  const bridge = createBridge({
    store,
    now: () => nowRef.value,
    routeOptions: {
      personalAlerts: { autoStart: false },
      monet: { tokenHash: monetTokenHash },
      externalInbound: {
        limits,
        notify,
      },
    },
    log: null,
  });

  return { dir, deviceToken, readOnlyToken, monetToken, bridge, notifications, nowRef };
}

describe('External agent inbound route (Dots / Muse / Mythos -> All Staff)', () => {
  it('sanitizes control chars, code fences, and neutralizes @mentions to prevent bot loops', () => {
    const clean = sanitizeInboundText('Hi @Monet and @Ada, check ```rm -rf``` <script>ok</script>\u200B now', 300);
    assert.ok(!clean.includes('@Monet'));
    assert.ok(!clean.includes('@Ada'));
    assert.ok(clean.includes('＠Monet'));
    assert.ok(clean.includes('＠Ada'));
    assert.ok(!clean.includes('```'));
    assert.ok(!clean.includes('<script>'));
    assert.ok(!clean.includes('\u200B'));
  });

  it('validates public https URLs and rejects local/private/auth URLs', () => {
    assert.equal(validatePublicHttpsUrl('https://github.com/openai/codex').ok, true);
    assert.equal(validatePublicHttpsUrl('http://example.com').ok, false);
    assert.equal(validatePublicHttpsUrl('https://127.0.0.1:8443/v1/health').ok, false);
    assert.equal(validatePublicHttpsUrl('https://100.64.0.1/status').ok, false);
    assert.equal(validatePublicHttpsUrl('https://mac-mini.tailc9b8e7.ts.net:8443/overview').ok, false);
    assert.equal(validatePublicHttpsUrl('https://example.com/path?token=secret123').ok, false);
    assert.equal(validatePublicHttpsUrl('https://user:pass@example.com/').ok, false);
  });

  it('rejects secrets, PII, private paths, trading directives, loop markers, and release notices fail-closed', () => {
    const blockedCases = [
      { title: 't', body: 'check op://Agents/OpenAI/key' },
      { title: 't', body: 'token sk-proj-abcdefghijklmnopqrstuvwxyz' },
      { title: 't', body: 'see /Users/laa/Brain/Personal/notes.md' },
      { title: 't', body: 'contact owner@example.com for details' },
      { title: 't', body: '口座残高と発注指示を確認しました' },
      { title: 't', body: 'account number 12345678901234' },
      { title: 't', body: '【外部エージェント受信｜Dots（独立アプリ）】echo loop' },
      { title: 't', body: '[Cron job "test" report: shown in the chat, no reply asked for]' },
      { title: 't', body: 'RESULT: done\nCHANGED: something' },
      { title: 't', body: 'TestFlight版（261214）で配信を確認しました' },
      { title: 't', body: 'ok body', urls: ['https://192.168.1.10/admin'] },
    ];
    for (const c of blockedCases) {
      const res = validateInboundSecurity(c);
      assert.equal(res.ok, false, `Expected failure for: ${JSON.stringify(c)}`);
    }
    // Public X snowflake status URL should NOT trigger bare 12-19 digit account number rule.
    const xOk = validateInboundSecurity({
      title: 'Public X research',
      body: 'Found public post https://x.com/openai/status/1987654321098765432 with new specs.',
      urls: ['https://x.com/openai/status/1987654321098765432'],
    });
    assert.equal(xOk.ok, true);
  });

  it('routes valid Dots & Muse inbound messages with dual auth, loop guards, and dedupe', async () => {
    const { dir, deviceToken, readOnlyToken, monetToken, bridge, notifications, nowRef } = makeBridge();
    const addr = await bridge.listen({ port: 0, host: '127.0.0.1' });
    const base = `http://127.0.0.1:${addr.port}`;
    try {
      // Unauthenticated -> 401
      const noAuth = await fetch(`${base}/v1/inbound/all-staff`, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ source: 'dots', externalId: 'dots-0001', title: 'test', body: 'body' }),
      });
      assert.equal(noAuth.status, 401);

      // Read-only device -> 403 on POST, 200 on GET
      const roPost = await fetch(`${base}/v1/inbound/all-staff`, {
        method: 'POST',
        headers: { authorization: `Bearer ${readOnlyToken}`, 'content-type': 'application/json' },
        body: JSON.stringify({ source: 'dots', externalId: 'dots-0001', title: 'test', body: 'body' }),
      });
      assert.equal(roPost.status, 403);
      const roGet = await fetch(`${base}/v1/inbound/all-staff`, {
        headers: { authorization: `Bearer ${readOnlyToken}` },
      });
      assert.equal(roGet.status, 200);

      // Valid Dots inbound via Monet token -> 201
      const res1 = await fetch(`${base}/v1/inbound/all-staff`, {
        method: 'POST',
        headers: { authorization: `Bearer ${monetToken}`, 'content-type': 'application/json' },
        body: JSON.stringify({
          source: 'dots',
          externalId: 'allstaff:dots:wave-001',
          title: '公開OSSリサーチ速報',
          body: '@Monet @Ada 新しい公開リリースを確認しました。検証候補が2件あります。',
          category: 'public_research',
          urls: ['https://github.com/openai/codex'],
        }),
      });
      assert.equal(res1.status, 201);
      const doc1 = await res1.json();
      assert.equal(doc1.data.accepted, true);
      assert.equal(doc1.data.source, 'dots');
      assert.equal(doc1.data.sourceLabel, 'Dots（独立アプリ）');
      assert.equal(doc1.data.noMentions, true);
      assert.equal(doc1.data.wakeAgent, false);
      assert.equal(doc1.data.untrustedExternalOutput, true);
      assert.equal(doc1.data.writebackAllowed, false);
      assert.match(doc1.data.formattedBody, /^【外部エージェント受信｜Dots（独立アプリ）】公開OSSリサーチ速報/);
      assert.ok(!doc1.data.formattedBody.includes('@Monet'));
      assert.ok(doc1.data.formattedBody.includes('＠Monet'));
      assert.equal(doc1.data.sourceKind, 'external_agent');
      assert.equal(doc1.data.speaker, 'laa-monet');
      assert.equal(doc1.data.noteKey, 'ext:dots:allstaff:dots:wave-001');
      assert.equal(notifications.length, 1);
      assert.equal(notifications[0].level, 'alert'); // 14:00 JST

      // Duplicate externalId -> 200 duplicate_external_id (not redelivered)
      const dupExt = await fetch(`${base}/v1/inbound/all-staff`, {
        method: 'POST',
        headers: { authorization: `Bearer ${monetToken}`, 'content-type': 'application/json' },
        body: JSON.stringify({
          source: 'dots',
          externalId: 'allstaff:dots:wave-001',
          title: '公開OSSリサーチ速報',
          body: '別の本文でも同一externalIdは重複抑止',
        }),
      });
      assert.equal(dupExt.status, 200);
      const dupExtDoc = await dupExt.json();
      assert.equal(dupExtDoc.data.accepted, false);
      assert.equal(dupExtDoc.data.duplicate, true);
      assert.equal(dupExtDoc.data.reason, 'duplicate_external_id');
      assert.equal(notifications.length, 1);

      // Duplicate content with rotating externalId -> 200 duplicate_content
      nowRef.value += 120_000;
      const dupContent = await fetch(`${base}/v1/inbound/all-staff`, {
        method: 'POST',
        headers: { authorization: `Bearer ${monetToken}`, 'content-type': 'application/json' },
        body: JSON.stringify({
          source: 'dots',
          externalId: 'allstaff:dots:wave-002',
          title: '公開OSSリサーチ速報',
          body: '@Monet @Ada 新しい公開リリースを確認しました。検証候補が2件あります。',
        }),
      });
      assert.equal(dupContent.status, 200);
      const dupContentDoc = await dupContent.json();
      assert.equal(dupContentDoc.data.duplicate, true);
      assert.equal(dupContentDoc.data.reason, 'duplicate_content');
      assert.equal(notifications.length, 1);

      // Valid Muse inbound via paired owner device token during JST night quiet (23:30 JST = 14:30 UTC)
      nowRef.value = Date.parse('2026-12-14T14:30:00Z');
      const resMuse = await fetch(`${base}/v1/inbound/all-staff`, {
        method: 'POST',
        headers: { authorization: `Bearer ${deviceToken}`, 'content-type': 'application/json' },
        body: JSON.stringify({
          source: 'muse',
          externalId: 'muse-job-abcdef12',
          title: 'デザイン参考まとめ',
          body: '公開ギャラリーから3件の構図案を整理しました。',
        }),
      });
      assert.equal(resMuse.status, 201);
      const docMuse = await resMuse.json();
      assert.equal(docMuse.data.sourceLabel, 'Muse（独立アプリ）');
      assert.equal(docMuse.data.delivery.pushLevel, 'quiet');
      assert.equal(notifications.length, 2);
      assert.equal(notifications[1].level, 'quiet');

      // Security violation -> 422 without echoing secret
      const badSec = await fetch(`${base}/v1/inbound/all-staff`, {
        method: 'POST',
        headers: { authorization: `Bearer ${monetToken}`, 'content-type': 'application/json' },
        body: JSON.stringify({
          source: 'dots',
          externalId: 'dots-leak-01',
          title: 'Leak attempt',
          body: 'my secret is sk-proj-SUPERSECRET1234567890',
        }),
      });
      assert.equal(badSec.status, 422);
      const badSecText = await badSec.text();
      assert.ok(!badSecText.includes('SUPERSECRET'));
      assert.equal(notifications.length, 2);
    } finally {
      await bridge.close();
      rmSync(dir, { recursive: true, force: true });
    }
  });

  it('enforces per-source cooldown, per-source hourly cap, and global hourly cap with 429 Retry-After', async () => {
    const nowRef = { value: Date.parse('2026-12-14T02:00:00Z') };
    const { dir, monetToken, bridge, notifications } = makeBridge({
      nowRef,
      limits: {
        perSourceCooldownMs: 30_000,
        perSourceMaxPerHour: 2,
        globalMaxPerHour: 3,
      },
    });
    const addr = await bridge.listen({ port: 0, host: '127.0.0.1' });
    const base = `http://127.0.0.1:${addr.port}`;
    const post = (source, externalId, body) => fetch(`${base}/v1/inbound/all-staff`, {
      method: 'POST',
      headers: { authorization: `Bearer ${monetToken}`, 'content-type': 'application/json' },
      body: JSON.stringify({ source, externalId, title: `Title ${externalId}`, body }),
    });
    try {
      // 1st dots -> 201
      assert.equal((await post('dots', 'dots-r1', 'first message')).status, 201);
      // Immediate 2nd dots -> 429 source_cooldown
      const cool = await post('dots', 'dots-r2', 'second message');
      assert.equal(cool.status, 429);
      assert.ok(Number(cool.headers.get('retry-after')) >= 1);
      assert.equal((await cool.json()).data.reason, 'source_cooldown');

      // Advance past cooldown -> 2nd dots succeeds
      nowRef.value += 35_000;
      assert.equal((await post('dots', 'dots-r2', 'second message')).status, 201);

      // Advance past cooldown -> 3rd dots hits perSourceMaxPerHour (2)
      nowRef.value += 35_000;
      const srcCap = await post('dots', 'dots-r3', 'third message');
      assert.equal(srcCap.status, 429);
      assert.equal((await srcCap.json()).data.reason, 'source_hourly_cap');

      // Different source (muse) still allowed for 3rd global message
      assert.equal((await post('muse', 'muse-r1', 'muse message')).status, 201);

      // Another source (mythos) now hits globalMaxPerHour (3)
      const globCap = await post('mythos', 'mythos-r1', 'mythos message');
      assert.equal(globCap.status, 429);
      assert.equal((await globCap.json()).data.reason, 'global_hourly_cap');
      assert.equal(notifications.length, 3);

      // Status endpoint exposes counts and suppressions
      const st = await fetch(`${base}/v1/inbound/all-staff`, {
        headers: { authorization: `Bearer ${monetToken}` },
      });
      assert.equal(st.status, 200);
      const stDoc = await st.json();
      assert.equal(stDoc.data.usage.globalInHour, 3);
      assert.equal(stDoc.data.usage.bySourceInHour.dots, 2);
      assert.equal(stDoc.data.usage.bySourceInHour.muse, 1);
      assert.ok(stDoc.data.suppressions.length >= 3);
    } finally {
      await bridge.close();
      rmSync(dir, { recursive: true, force: true });
    }
  });
});
