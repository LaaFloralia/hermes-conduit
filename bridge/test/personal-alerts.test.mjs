import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import {
  classifyEmailHeader,
  createPersonalAlertWatcher,
  createPythonProjectionPersonalAlerts,
  sanitizeUntrustedHeader,
} from '../src/notify/personal-alerts.mjs';
import { createStore } from '../src/store.mjs';
import { createBridge } from '../src/http.mjs';
import { hashToken, newDevice, randomToken } from '../src/auth.mjs';

describe('Personal mail & Vercel alert classifier', () => {
  it('detects Vercel 10GB Deployment Storage limit and 75% warning accurately', () => {
    const limit = classifyEmailHeader({
      account: 'floralia@laa-inc.com',
      fromAddr: 'notifications@vercel.com',
      fromName: 'Vercel',
      subject: 'Deployment Storage limit reached on laafloralia-projects',
    });
    assert.equal(limit.alert, true);
    assert.equal(limit.category, 'infra_quota');
    assert.equal(limit.severity, 'critical');
    assert.equal(limit.speaker, 'laa-cto');
    assert.equal(limit.service, 'Vercel');

    const warn = classifyEmailHeader({
      account: 'floralia@laa-inc.com',
      fromAddr: 'notifications@vercel.com',
      fromName: 'Vercel',
      subject: '75% of Deployment Storage used on laafloralia-projects',
    });
    assert.equal(warn.alert, true);
    assert.equal(warn.category, 'infra_quota');
    assert.equal(warn.severity, 'warning');
  });

  it('suppresses OTP/login, TestFlight routine, Vercel import/promo, and marketing spam', () => {
    const noiseCases = [
      { fromAddr: 'notifications@vercel.com', subject: '1 new project available to import', reason: 'promo_noise' },
      { fromAddr: 'notifications@vercel.com', subject: 'New sign-in detected on your Vercel account', reason: 'auth_noise' },
      { fromAddr: 'ship@info.vercel.com', subject: 'Black Friday exclusive, .com domains on sale', reason: 'promo_noise' },
      { fromAddr: 'testflight_no_reply@email.apple.com', subject: 'LAA 0.1.15 (2612130707) for iOS is now available to test.', reason: 'testflight_routine' },
      { fromAddr: 'no_reply@email.apple.com', subject: 'App Store Connect: Version 0.1.15 (2612131145) has completed processing', reason: 'testflight_routine' },
      { fromAddr: 'no_reply@appstoreconnect.apple.com', subject: 'LAA 0.1.15 (2612131145) is now ready to test', reason: 'testflight_routine' },
      { fromAddr: 'testflight_no_reply@email.apple.com', subject: 'LAA 0.1.15 のテストの準備ができました', reason: 'testflight_routine' },
      { fromAddr: 'info@buyma.com', subject: '急に寒い!緊急「アウタークーポン」', reason: 'promo_noise' },
      { fromAddr: 'no-reply@mercari.jp', subject: '新着「ポケモンカード」', reason: 'promo_noise' },
      { fromAddr: 'no-reply@accounts.google.com', subject: 'Your Google verification code is 123456', reason: 'auth_noise' },
      { fromAddr: 'noreply@myfxbook.com', subject: 'Myfxbook Weekly Economic Calendar', reason: 'promo_noise' },
    ];
    for (const tc of noiseCases) {
      const res = classifyEmailHeader({ account: 'floralia@laa-inc.com', ...tc });
      assert.equal(res.alert, false, `Expected suppression for "${tc.subject}", got ${JSON.stringify(res)}`);
      assert.equal(res.reason, tc.reason);
    }
  });

  it('classifies billing failures, security compromises, and strips untrusted URLs/control chars', () => {
    const billing = classifyEmailHeader({
      account: 'floralia@laa-inc.com',
      fromAddr: 'billing@stripe.com',
      subject: 'Payment failed for your subscription https://evil.example/phish\u0000',
    });
    assert.equal(billing.alert, true);
    assert.equal(billing.category, 'billing_finance');
    assert.equal(billing.severity, 'critical');
    assert.equal(billing.speaker, 'laa-cfo');
    assert.doesNotMatch(billing.subject, /https?:\/\//);

    const sec = classifyEmailHeader({
      account: 'floralia@laa-inc.com',
      fromAddr: 'security@github.com',
      subject: 'API key exposed in public repository',
    });
    assert.equal(sec.alert, true);
    assert.equal(sec.category, 'account_security');
    assert.equal(sec.speaker, 'laa-cso');

    assert.equal(sanitizeUntrustedHeader('Hello\u202e https://a.test/x \n world'), 'Hello [URL省略] world');
  });

  it('prioritizes actionable Apple @email.apple.com alerts and company HR/deadline emails over sender promo filter', () => {
    const appleReject = classifyEmailHeader({
      account: 'floralia@laa-inc.com',
      fromAddr: 'no_reply@email.apple.com',
      fromName: 'App Store Connect',
      subject: 'App Review rejected your app submission for LAA',
    });
    assert.equal(appleReject.alert, true);
    assert.equal(appleReject.category, 'infra_quota');
    assert.equal(appleReject.severity, 'critical');
    assert.equal(appleReject.speaker, 'laa-cto');

    const companyAction = classifyEmailHeader({
      account: 'h-nagamitsu@e-deftribe.com',
      fromAddr: 'noreply@kaonavi.jp',
      fromName: 'カオナビ',
      subject: '【提出のお願い】今月の週報・通勤費申請について',
    });
    assert.equal(companyAction.alert, true);
    assert.equal(companyAction.category, 'owner_important');
    assert.equal(companyAction.severity, 'warning');
    assert.equal(companyAction.speaker, 'laa-monet');
  });

  it('detects HP Web3Forms inquiries, explicit inquiries across all 3 owner accounts, and human replies without bank-debit noise', () => {
    const web3 = classifyEmailHeader({
      account: 'floralia@laa-inc.com',
      fromAddr: 'notifications@web3forms.com',
      fromName: 'Web3Forms',
      subject: '[Consulting] 株式会社テスト (50-100万円)',
    });
    assert.equal(web3.alert, true);
    assert.equal(web3.category, 'owner_inquiry');
    assert.equal(web3.speaker, 'laa-monet');

    for (const tc of [
      { account: 'floralia@laa-inc.com', fromAddr: 'info@client.co.jp', subject: '【お問い合わせ】AI自動化のご相談' },
      { account: 'laalabx@gmail.com', fromAddr: 'yamada@partner.jp', subject: 'お見積り依頼の件' },
      { account: 'haru1238686@icloud.com', fromAddr: 'sato@example.jp', subject: 'Re: 来週のお打ち合わせ日程調整のご連絡' },
    ]) {
      const hit = classifyEmailHeader(tc);
      assert.equal(hit.alert, true, `Expected inquiry/contact alert for ${tc.account}: ${tc.subject}`);
      assert.equal(hit.category, 'owner_inquiry');
      assert.equal(hit.speaker, 'laa-monet');
    }

    const bankDebit = classifyEmailHeader({
      account: 'haru1238686@icloud.com',
      fromAddr: 'service@debit.resonabank.co.jp',
      fromName: 'りそな銀行',
      subject: 'りそなデビットカードご利用のご連絡',
    });
    assert.equal(bankDebit.alert, false);
    assert.equal(bankDebit.reason, 'not_actionable');
  });
});

describe('PersonalAlertWatcher delivery, dedupe, ack, and HTTP routes', () => {
  it('pushes high-signal mail & Vercel alerts via Bridge all.staff egress once and dedupes repeats', async () => {
    const dir = mkdtempSync(join(tmpdir(), 'laa-alerts-'));
    const cfgPath = join(dir, 'mail.json');
    writeFileSync(cfgPath, JSON.stringify({
      accounts: [{ account: 'floralia@laa-inc.com', source: 'apple-mail' }],
    }));

    const pushed = [];
    let clock = Date.parse('2026-12-13T00:30:00Z');

    const incoming = [
      {
        id: 'apple:381115',
        rowId: 381115,
        account: 'floralia@laa-inc.com',
        fromAddr: 'notifications@vercel.com',
        fromName: 'Vercel',
        subject: 'Deployment Storage limit reached on laafloralia-projects',
        receivedAtMs: Date.parse('2026-12-13T00:25:08Z'),
      },
      {
        id: 'apple:381116',
        rowId: 381116,
        account: 'haru1238686@icloud.com',
        fromAddr: 'info@buyma.com',
        fromName: 'BUYMA',
        subject: '緊急「アウタークーポン」',
        receivedAtMs: Date.parse('2026-12-13T00:26:00Z'),
      },
    ];

    const watcher = createPersonalAlertWatcher({
      stateDir: dir,
      mailConfigPath: cfgPath,
      now: () => clock,
      readMailHeaders: async ({ afterRowId }) => ({
        rows: incoming.filter((r) => r.rowId > afterRowId),
        maxRowId: 381116,
      }),
      readVercel: async () => ({
        status: 'ok',
        projectName: 'laaquantumfund',
        deploymentCount: 65,
        hasMore: false,
        productionId: 'dpl_live_prod',
      }),
      notify: async (payload) => {
        pushed.push(payload);
        return { delivered: true };
      },
    });

    try {
      const dry = await watcher.scanMail({ dryRun: true });
      assert.equal(dry.matched.length, 1);
      assert.equal(dry.delivered, 0);
      assert.equal(pushed.length, 0);

      const first = await watcher.scanMail();
      assert.equal(first.delivered, 1);
      assert.equal(pushed.length, 1);
      assert.equal(pushed[0].kind, 'all.staff');
      assert.equal(pushed[0].deepLink, 'laa://chat/all-staff');
      assert.equal(pushed[0].meta.speaker, 'laa-cto');
      assert.match(pushed[0].body, /Deployment Storage limit reached/);

      const second = await watcher.scanMail();
      assert.equal(second.delivered, 0);
      assert.equal(pushed.length, 1);

      clock += 60_000;
      const vRes = await watcher.scanVercel();
      assert.equal(vRes.alerted, true);
      assert.equal(pushed.length, 2);
      assert.equal(pushed[1].kind, 'all.staff');
      assert.match(pushed[1].body, /65 件/);

      const vRes2 = await watcher.scanVercel();
      assert.equal(vRes2.alerted, false);
      assert.equal(pushed.length, 2);

      const st = watcher.status();
      assert.equal(st.stats.alerted, 2);
      assert.equal(st.unackedCount, 2);
      assert.equal(st.vercel.deploymentCount, 65);

      const acked = watcher.acknowledge(st.recentAlerts[0].id);
      assert.ok(acked?.ackedAt);
      assert.equal(watcher.status().unackedCount, 1);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  it('serves GET /v1/alerts/personal, POST /scan, and POST /:id/ack over HTTP', async () => {
    const dir = mkdtempSync(join(tmpdir(), 'laa-alerts-http-'));
    const store = createStore({ dir });
    const token = randomToken();
    store.mutate((s) => {
      const dev = newDevice({ id: 'dev_alerts', name: 'iPhone', scopes: ['sessions:read', 'sessions:write'], platform: 'ios', now: 1_700_000_000_000 });
      dev.tokenHash = hashToken(token);
      s.devices[dev.id] = dev;
    });
    const bridge = createBridge({
      store,
      routeOptions: {
        personalAlerts: {
          autoStart: false,
          readMailHeaders: async () => ({ rows: [], maxRowId: 10 }),
          readVercel: async () => ({ status: 'ok', projectName: 'laaquantumfund', deploymentCount: 3, hasMore: false, productionId: 'dpl_1' }),
          notify: async () => ({ delivered: true }),
        },
      },
      log: null,
    });
    const addr = await bridge.listen({ port: 0, host: '127.0.0.1' });
    const base = `http://127.0.0.1:${addr.port}`;
    try {
      const getRes = await fetch(`${base}/v1/alerts/personal`, {
        headers: { authorization: `Bearer ${token}` },
      });
      assert.equal(getRes.status, 200);
      const getDoc = await getRes.json();
      assert.equal(getDoc.data.enabled, true);

      const scanRes = await fetch(`${base}/v1/alerts/personal/scan`, {
        method: 'POST',
        headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
        body: JSON.stringify({ dryRun: true, includeVercel: true }),
      });
      assert.equal(scanRes.status, 200);
      const scanDoc = await scanRes.json();
      assert.equal(scanDoc.data.dryRun, true);
      assert.equal(scanDoc.data.vercel.status.deploymentCount, 3);
      assert.equal(scanDoc.data.vercel.alerted, false);

      const missingAck = await fetch(`${base}/v1/alerts/personal/alt_missing00000000/ack`, {
        method: 'POST',
        headers: { authorization: `Bearer ${token}` },
      });
      assert.equal(missingAck.status, 404);
    } finally {
      await bridge.close();
      rmSync(dir, { recursive: true, force: true });
    }
  });

  it('serves sanitized Python sensing projection in live mode and flags missing/stale projections explicitly', async () => {
    const dir = mkdtempSync(join(tmpdir(), 'laa-py-proj-'));
    const projFile = join(dir, 'personal-alerts-projection.json');
    let clock = Date.parse('2026-12-13T04:00:00.000Z');
    const cliCalls = [];
    const reader = createPythonProjectionPersonalAlerts({
      projectionFile: projFile,
      now: () => clock,
      execFileImpl: async (_bin, args) => {
        cliCalls.push(args);
        if (args.includes('ack')) {
          return { stdout: JSON.stringify({ ok: true, alert: { id: 'alt_12345678', ackedAt: '2026-12-13T04:01:00Z' } }) };
        }
        return { stdout: JSON.stringify({ delivered: 0, sources: { mail: { ran: true, ok: true } } }) };
      },
    });
    try {
      // Missing projection -> explicit degraded: true (never silent healthy zeros)
      const missing = reader.status();
      assert.equal(missing.degraded, true);
      assert.equal(missing.reason, 'projection_missing');

      // Fresh projection -> healthy read
      writeFileSync(projFile, JSON.stringify({
        schema: 'laa.personal-alerts.projection.v2',
        updatedAt: '2026-12-13T03:58:00.000Z',
        degraded: false,
        monitoredAccounts: [{ account: 'floralia@laa-inc.com', source: 'apple-mail' }],
        unackedCount: 1,
        recentAlerts: [{ id: 'alt_12345678', category: 'infra_quota' }],
        stats: { scannedMail: 42, alerted: 1, suppressed: {} },
      }));
      const fresh = reader.status();
      assert.equal(fresh.degraded, false);
      assert.equal(fresh.producer, 'python-sensing');
      assert.equal(fresh.stats.scannedMail, 42);

      // Stale projection (>15m) -> explicit degraded: true
      clock += 20 * 60_000;
      const stale = reader.status();
      assert.equal(stale.degraded, true);
      assert.equal(stale.reason, 'projection_stale');

      // Scan & ack delegate cleanly to Python CLI
      const scanRes = await reader.scanAll({ dryRun: true, includeVercel: true });
      assert.equal(scanRes.producer, 'python-sensing');
      assert.equal(scanRes.sources.mail.ok, true);
      const ackRes = await reader.acknowledge('alt_12345678');
      assert.equal(ackRes.id, 'alt_12345678');
      assert.equal(cliCalls.length, 2);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });
});
