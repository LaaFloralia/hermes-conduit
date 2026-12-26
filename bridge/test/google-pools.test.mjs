import assert from 'node:assert/strict';
import { mkdirSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { test } from 'node:test';
import { snapshot } from '../src/sessions/daemon.mjs';
import { createReviewerStateReader } from '../src/sessions/reviewer-state.mjs';
import {
  GOOGLE_POOLS_SCHEMA,
  createGooglePoolsReader,
  googlePoolsStableForEtag,
  resolveGooglePoolsDirs,
} from '../src/sessions/google-pools.mjs';
import { reviewerResponseEtag } from '../src/routes/sessions.mjs';
import { startBridge } from './helpers.mjs';

const NOW = Date.parse('2026-12-24T03:00:00Z');
const iso = (ms) => new Date(ms).toISOString();
const todayJst = '2026-12-24';

function writeJson(dir, name, data) {
  mkdirSync(dir, { recursive: true });
  writeFileSync(join(dir, name), JSON.stringify(data));
}

function dirs(dir) {
  return {
    usageStateDir: join(dir, 'laa-usage'),
    agyStateDir: join(dir, 'laa-agy'),
    colabStateDir: join(dir, 'laa-colab'),
    colabLlmStateDir: join(dir, 'laa-colab-llm'),
    geminiTaskStateDir: join(dir, 'laa-gemini-task'),
  };
}

function writePriority(dir, google = {}) {
  writeJson(dirs(dir).usageStateDir, 'account-priority.json', {
    schema: 'laa.account-priority.v1',
    google: {
      preferred: 'ultra',
      accounts: { ultra: null, ultra2: null, sub4: null },
      changedOn: todayJst,
      dates: {},
      ...google,
    },
  });
}

function writeAgyUsage(dir, accounts) {
  writeJson(dirs(dir).agyStateDir, 'usage.json', { accounts });
}

function writeColabAccounts(dir, { ultra1, ultra2, updatedAtMs = NOW }) {
  const entry = (active, limit = 10) => ({
    status: 'ok',
    concurrency_limit: limit,
    live_usage: { active_assignments: active, balance: 100.5, usage_rate: 0.5 },
  });
  writeJson(dirs(dir).colabStateDir, 'accounts.json', {
    schema: 'laa.colab-accounts.v1',
    updated_at_utc: iso(updatedAtMs),
    accounts: {
      ...(ultra1 !== undefined ? { ultra1: entry(ultra1) } : {}),
      ...(ultra2 !== undefined ? { ultra2: entry(ultra2) } : {}),
    },
  });
}

function makeTempDir(t) {
  return { dir: null };
}

async function tempDir(t) {
  const { mkdtempSync, rmSync } = await import('node:fs');
  const { tmpdir } = await import('node:os');
  const dir = mkdtempSync(join(tmpdir(), 'laa-google-pools-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
}

test('resolveGooglePoolsDirs derives the state root only from laa-orchestrate and honors overrides', () => {
  const under = resolveGooglePoolsDirs({ supervisorFile: '/tmp/state/laa-orchestrate/supervisor-status.json' });
  assert.equal(under.root, '/tmp/state');
  assert.equal(under.agyStateDir, '/tmp/state/laa-agy');
  assert.equal(under.usageStateDir, '/tmp/state/laa-usage');
  assert.equal(under.colabStateDir, '/tmp/state/laa-colab');
  assert.equal(under.colabLlmStateDir, '/tmp/state/laa-colab-llm');
  assert.equal(under.geminiTaskStateDir, '/tmp/state/laa-gemini-task');

  const other = resolveGooglePoolsDirs({ supervisorFile: '/tmp/other/supervisor-status.json' });
  assert.equal(other.root, null);
  assert.equal(other.usageStateDir, null);
  assert.equal(other.colabStateDir, null);

  const explicit = resolveGooglePoolsDirs({
    supervisorFile: '/tmp/state/laa-orchestrate/supervisor-status.json',
    colabStateDir: '/custom/colab',
    stateRoot: '/root',
  });
  assert.equal(explicit.root, '/root');
  assert.equal(explicit.colabStateDir, '/custom/colab');
  assert.equal(explicit.usageStateDir, '/root/laa-usage');
});

test('priority picks Ultra 1 primary and reports failoverActive on Ultra 1 -> Ultra 2 failover', async (t) => {
  const dir = await tempDir(t);
  writePriority(dir, { computePreferred: 'ultra' });
  writeAgyUsage(dir, {
    ultra: { available: true, fiveHourRemaining: 80, weeklyRemaining: 90, weeklyResetsAt: iso(NOW + 86400000), expiresOn: '2026-12-31' },
    ultra2: { available: true, fiveHourRemaining: 70, weeklyRemaining: 80, weeklyResetsAt: iso(NOW + 86400000), expiresOn: '2026-12-31' },
    sub4: { available: true, fiveHourRemaining: 50, weeklyRemaining: 60, expiresOn: '2026-12-31' },
  });
  const read = createGooglePoolsReader({ ...dirs(dir), now: () => NOW });
  const primary = await read({ sessionAccountCounts: { ultra1: 2 } });
  assert.equal(primary.schema, GOOGLE_POOLS_SCHEMA);
  assert.equal(primary.priority.sessionPreferred, 'ultra1');
  assert.equal(primary.priority.computePreferred, 'ultra1');
  assert.equal(primary.priority.activeSessionAccount, 'ultra1');
  assert.equal(primary.priority.failoverActive, false);
  const u1 = primary.priority.accounts.find((a) => a.id === 'ultra1');
  assert.equal(u1.activeSessions, 2);
  assert.equal(u1.available, true);
  assert.equal(u1.exhausted, false);
  assert.equal(u1.fiveHourRemaining, 80);
  assert.equal(u1.weeklyRemaining, 90);
  assert.equal(u1.weeklyResetsAt, iso(NOW + 86400000));
  assert.equal(u1.expiresOn, '2026-12-31');
  const u2 = primary.priority.accounts.find((a) => a.id === 'ultra2');
  assert.equal(u2.activeSessions, 0);
  assert.equal(primary.priority.accounts.find((a) => a.id === 'sub4').id, 'sub4');

  // Ultra 1 low 5h remaining -> exhausted -> failover to Ultra 2.
  writeAgyUsage(dir, {
    ultra: { available: true, fiveHourRemaining: 5, weeklyRemaining: 90, expiresOn: '2026-12-31' },
    ultra2: { available: true, fiveHourRemaining: 70, weeklyRemaining: 80, expiresOn: '2026-12-31' },
    sub4: { available: true, fiveHourRemaining: 50, weeklyRemaining: 60, expiresOn: '2026-12-31' },
  });
  const failover = await read({});
  assert.equal(failover.priority.sessionPreferred, 'ultra1');
  assert.equal(failover.priority.activeSessionAccount, 'ultra2');
  assert.equal(failover.priority.failoverActive, true);
  const u1b = failover.priority.accounts.find((a) => a.id === 'ultra1');
  assert.equal(u1b.exhausted, true);

  // Disabled 5h is null, weekly <= 2 exhausts, and expired end dates are filtered out.
  writePriority(dir, { preferred: 'ultra2', computePreferred: 'sub4', accounts: { ultra: null, ultra2: null, sub4: '2026-12-01' } });
  writeAgyUsage(dir, {
    ultra: { available: true, fiveHourDisabled: true, fiveHourRemaining: 99, weeklyRemaining: 90, expiresOn: '2026-12-31' },
    ultra2: { available: true, fiveHourRemaining: 70, weeklyRemaining: 2, expiresOn: '2026-12-31' },
    sub4: { available: true, fiveHourRemaining: 50, weeklyRemaining: 60, expiresOn: '2026-12-31' },
  });
  const alt = await read({});
  assert.equal(alt.priority.sessionPreferred, 'ultra2');
  assert.equal(alt.priority.computePreferred, 'ultra2');
  assert.equal(alt.priority.accounts.some((a) => a.id === 'sub4'), false);
  const u1c = alt.priority.accounts.find((a) => a.id === 'ultra1');
  assert.equal(u1c.fiveHourRemaining, null);
  assert.equal(u1c.exhausted, false);
  const u2c = alt.priority.accounts.find((a) => a.id === 'ultra2');
  assert.equal(u2c.exhausted, true);
  assert.equal(alt.priority.activeSessionAccount, null);

  // Daily date override applies only when changedOn differs from today.
  writePriority(dir, { preferred: 'ultra2', changedOn: '2026-12-23', dates: { [todayJst]: 'ultra' }, computePreferred: 'ultra2' });
  writeAgyUsage(dir, {
    ultra: { available: true, fiveHourRemaining: 80, weeklyRemaining: 90 },
    ultra2: { available: true, fiveHourRemaining: 70, weeklyRemaining: 80 },
  });
  const dated = await read({});
  assert.equal(dated.priority.sessionPreferred, 'ultra1');
  assert.equal(dated.priority.computePreferred, 'ultra2');

  // computePreferred restricted to ultra1/ultra2.
  writePriority(dir, { preferred: 'sub4', computePreferred: 'ultra2' });
  writeAgyUsage(dir, { sub4: { available: true, fiveHourRemaining: 50, weeklyRemaining: 60 } });
  const restricted = await read({});
  assert.equal(restricted.priority.sessionPreferred, 'sub4');
  assert.equal(restricted.priority.computePreferred, 'ultra2');
  assert.equal(restricted.priority.activeSessionAccount, 'sub4');
  writePriority(dir, { preferred: 'sub4', computePreferred: 'sub4' });
  assert.equal((await read({})).priority.computePreferred, null);
});

test('colab projects U1/U2 active counts, retained ultra2 overlay, stale/unavailable states and llmRuntime', async (t) => {
  const dir = await tempDir(t);
  writePriority(dir, { computePreferred: 'ultra2' });
  writeColabAccounts(dir, { ultra1: 1, ultra2: 2 });
  const read = createGooglePoolsReader({
    ...dirs(dir),
    now: () => NOW,
    readLiveColabAccount: async () => null,
  });
  const snap = await read({
    colabSnapshot: { llmRuntime: { state: 'active', account: 'ultra2', gpu: 'L4', updatedAt: iso(NOW) } },
  });
  assert.equal(snap.colab.state, 'active');
  assert.equal(snap.colab.preferred, 'ultra2');
  assert.equal(snap.colab.totalActive, 3);
  assert.equal(snap.colab.totalLimit, 20);
  assert.deepEqual(snap.colab.accounts.ultra1, {
    status: 'ok', active: 1, limit: 10, balance: 100.5, rate: 0.5, updatedAt: iso(NOW),
  });
  assert.equal(snap.colab.accounts.ultra2.active, 2);
  assert.deepEqual(snap.colab.llmRuntime, { state: 'active', account: 'ultra2', gpu: 'L4' });

  // Newer retained ultra2 sample overrides the older account-wide file.
  const newer = NOW + 60_000;
  const overlaid = await createGooglePoolsReader({ ...dirs(dir), now: () => newer, readLiveColabAccount: async () => null })({
    retainedUltra2: { active: 4, limit: 12, balance: 99, rate: 0.4, observedAt: newer },
  });
  assert.equal(overlaid.colab.accounts.ultra2.active, 4);
  assert.equal(overlaid.colab.accounts.ultra2.limit, 12);
  assert.equal(overlaid.colab.accounts.ultra2.updatedAt, iso(newer));
  assert.equal(overlaid.colab.totalActive, 5);

  // Older retained sample never overwrites newer data.
  const older = await createGooglePoolsReader({ ...dirs(dir), now: () => NOW, readLiveColabAccount: async () => null })({
    retainedUltra2: { active: 4, limit: 12, balance: 99, rate: 0.4, observedAt: NOW - 120_000 },
  });
  assert.equal(older.colab.accounts.ultra2.active, 2);

  // Live reader overrides when newer than files.
  const live = await createGooglePoolsReader({
    ...dirs(dir),
    now: () => NOW + 5_000,
    readLiveColabAccount: async (account) => account === 'ultra1'
      ? { account: 'ultra1', concurrency_limit: 8, live_usage: { active_assignments: 3, balance: 90, usage_rate: 0.2 }, observedAt: NOW + 5_000 }
      : null,
  })();
  assert.equal(live.colab.accounts.ultra1.active, 3);
  assert.equal(live.colab.accounts.ultra1.limit, 8);

  // Stale beyond 30 minutes.
  const stale = await createGooglePoolsReader({
    ...dirs(dir),
    now: () => NOW + 31 * 60_000,
    readLiveColabAccount: async () => null,
  })();
  assert.equal(stale.colab.state, 'stale');

  // Missing/unconfigured accounts -> unavailable with null totals.
  const missing = await createGooglePoolsReader({ ...dirs(await tempDir(t)), now: () => NOW, readLiveColabAccount: async () => null })();
  assert.equal(missing.colab.state, 'unavailable');
  assert.equal(missing.colab.totalActive, null);
  assert.equal(missing.colab.totalLimit, null);
  assert.deepEqual(missing.colab.accounts, { ultra1: null, ultra2: null });
  assert.deepEqual(missing.colab.llmRuntime, { state: 'idle', account: null, gpu: null });
});

test('webGemini states, receipts sanitization, and queue counts', async (t) => {
  const dir = await tempDir(t);
  const read = createGooglePoolsReader({ ...dirs(dir), now: () => NOW });
  const empty = await read({});
  assert.equal(empty.webGemini.state, 'unavailable');

  const usage = (submits = 0) => ({
    schema: 'laa.gemini-task-usage.v1',
    accounts: {
      ultra1: {
        fiveHour: { usedPercent: 12 }, weekly: { usedPercent: 34 },
        submits24h: submits, lastSubmitAt: iso(NOW - 3600_000), lastFetchAt: iso(NOW - 1800_000), checkedAt: iso(NOW - 60_000),
      },
      ultra2: {
        fiveHour: { usedPercent: 56 }, weekly: { usedPercent: 78 },
        submits24h: 0, lastSubmitAt: null, lastFetchAt: null, checkedAt: iso(NOW - 60_000),
      },
    },
  });
  writeJson(dirs(dir).geminiTaskStateDir, 'usage.json', usage(2));
  const recent = await read({});
  assert.equal(recent.webGemini.state, 'recent');
  assert.equal(recent.webGemini.submits24h, 2);
  assert.deepEqual(recent.webGemini.accounts.ultra1, {
    fiveHourUsedPct: 12,
    weeklyUsedPct: 34,
    submits24h: 2,
    receipts24h: 0,
    lastSubmitAt: iso(NOW - 3600_000),
    lastFetchAt: iso(NOW - 1800_000),
    checkedAt: iso(NOW - 60_000),
  });
  assert.equal(recent.webGemini.accounts.ultra2.fiveHourUsedPct, 56);
  assert.equal(recent.webGemini.lastUsedAt, iso(NOW - 3600_000));

  // Pending -> queued.
  mkdirSync(join(dirs(dir).geminiTaskStateDir, 'queue', 'pending'), { recursive: true });
  writeJson(join(dirs(dir).geminiTaskStateDir, 'queue', 'pending'), 'job1.json', { prompt: 'secret' });
  assert.equal((await read({})).webGemini.state, 'queued');
  assert.equal((await read({})).webGemini.pendingCount, 1);

  // Running -> active.
  mkdirSync(join(dirs(dir).geminiTaskStateDir, 'queue', 'running'), { recursive: true });
  writeJson(join(dirs(dir).geminiTaskStateDir, 'queue', 'running'), 'job2.json', { prompt: 'secret' });
  const active = await read({});
  assert.equal(active.webGemini.state, 'active');
  assert.equal(active.webGemini.runningCount, 1);

  // Receipts: only whitelisted account/model/timestamp survive, PII/URLs stripped.
  mkdirSync(dirs(dir).geminiTaskStateDir, { recursive: true });
  const lines = [
    JSON.stringify({ accountId: 'ultra1', model: 'neon', timestamp: iso(NOW - 1000), email: 'owner@example.com', url: 'https://secret.example/path', prompt: 'top secret', token: 'tok_123', keyring: 'laa-keyring' }),
    JSON.stringify({ accountId: 'ultra2', model: 'carbon', timestamp: iso(NOW - 500), email: 'other@example.com' }),
    JSON.stringify({ accountId: 'owner@example.com', model: 'neon', timestamp: iso(NOW - 400), url: 'https://leak.example' }),
    JSON.stringify({ accountId: 'ultra1', model: 'gpt-x', timestamp: iso(NOW - 300), url: 'https://leak.example' }),
  ];
  writeFileSync(join(dirs(dir).geminiTaskStateDir, 'receipts.jsonl'), lines.join('\n') + '\n');
  const withReceipts = await read({});
  const serialized = JSON.stringify(withReceipts);
  assert.equal(serialized.includes('owner@example.com'), false);
  assert.equal(serialized.includes('secret.example'), false);
  assert.equal(serialized.includes('top secret'), false);
  assert.equal(serialized.includes('tok_123'), false);
  assert.equal(serialized.includes('laa-keyring'), false);
  assert.equal(withReceipts.webGemini.receipts24h, 2);
  assert.equal(withReceipts.webGemini.accounts.ultra1.receipts24h, 1);
  assert.equal(withReceipts.webGemini.accounts.ultra2.receipts24h, 1);
  assert.equal(withReceipts.webGemini.lastAccount, 'ultra2');
  assert.equal(withReceipts.webGemini.lastModel, 'carbon');
  assert.equal(withReceipts.webGemini.lastUsedAt, iso(NOW - 500));

  // Empty usage + empty queue -> idle.
  const idleDir = await tempDir(t);
  writeJson(dirs(idleDir).geminiTaskStateDir, 'usage.json', { schema: 'laa.gemini-task-usage.v1', accounts: {} });
  mkdirSync(join(dirs(idleDir).geminiTaskStateDir, 'queue', 'pending'), { recursive: true });
  const idle = await createGooglePoolsReader({ ...dirs(idleDir), now: () => NOW })({});
  assert.equal(idle.webGemini.state, 'idle');
});

test('googlePoolsStableForEtag and reviewerResponseEtag ignore volatile observedAt stamps', () => {
  const poolsA = {
    schema: GOOGLE_POOLS_SCHEMA,
    priority: { accounts: [] },
    colab: { state: 'active', accounts: { ultra1: { active: 1, updatedAt: iso(NOW) }, ultra2: { active: 2, updatedAt: iso(NOW) } } },
    webGemini: { state: 'idle' },
  };
  const poolsB = JSON.parse(JSON.stringify(poolsA));
  poolsB.colab.observedAt = NOW + 5;
  assert.deepEqual(googlePoolsStableForEtag(poolsB), googlePoolsStableForEtag(poolsA));

  const payloadA = { state: 'idle', events: [], ultra2: { active: 2, limit: 10, balance: 1, rate: 0.5, observedAt: NOW }, googlePools: poolsA };
  const payloadB = { ...payloadA, ultra2: { ...payloadA.ultra2, observedAt: NOW + 10_000 }, googlePools: poolsB };
  assert.equal(reviewerResponseEtag(payloadA), reviewerResponseEtag(payloadB));
  // Actual content change still changes the tag.
  const changed = { ...payloadB, ultra2: { ...payloadB.ultra2, active: 3 } };
  assert.notEqual(reviewerResponseEtag(payloadA), reviewerResponseEtag(changed));
});

test('daemon snapshot attributes agy, pi-google and colab accounts with non-empty strings only', () => {
  const base = { title: 't', status: 'running', provider: 'pi', updatedAt: iso(NOW) };
  const agy = snapshot({ ...base, labels: { 'laa.agy-account': 'ultra', 'laa.pi-google-account': 'ultra2', 'laa.colab-account': 'ultra1' }, runtimeInfo: { account: 'sub4' } }, NOW);
  assert.equal(agy.account, 'ultra');
  const piGoogle = snapshot({ ...base, labels: { 'laa.agy-account': '', 'laa.pi-google-account': 'ultra2', 'laa.colab-account': 'ultra1' }, runtimeInfo: { account: 'sub4' } }, NOW);
  assert.equal(piGoogle.account, 'ultra2');
  const colab = snapshot({ ...base, labels: { 'laa.agy-account': null, 'laa.colab-account': 'ultra1' }, runtimeInfo: { account: 'sub4' } }, NOW);
  assert.equal(colab.account, 'ultra1');
  const runtime = snapshot({ ...base, labels: { 'laa.agy-account': 42 }, runtimeInfo: { account: 'sub4' } }, NOW);
  assert.equal(runtime.account, 'sub4');
  const none = snapshot({ ...base, labels: { 'laa.agy-account': '   ' }, runtimeInfo: { account: '' } }, NOW);
  assert.equal(none.account, null);
});

test('reviewer-state forSession counts and listReviews priority sorting/limit', () => {
  const at = iso(NOW);
  const events = [{
    kind: 'session.returned', state: 'acked', sessionId: 'ses_aaaaaaaaaaaaaaaa', at, ackedAt: at,
    verdict: {
      verdict: 'verified', by: 'reviewer', note: 'done', evidence: 'e'.repeat(400),
      checkedItems: ['one', 'two', 'three'],
      surfaceTruth: { ok: false, failedCodes: ['missing_icon', 'bad_copy'] },
      residualDisposition: [
        { disposition: 'fix' }, { disposition: 'drop' }, 'keep', { action: 'drop' },
      ],
    },
  }];
  const reader = createReviewerStateReader({
    inbox: { list: () => events },
    flows: { list: () => [] },
    projects: { list: () => [] },
  });
  const snap = reader.snapshot(new Map());
  const record = { id: 'ses_aaaaaaaaaaaaaaaa', phase: 'idle', updatedAt: at };
  const r = snap.forSession(record);
  assert.equal(r.status, 'verified');
  assert.equal(r.checksPassedCount, 3);
  assert.equal(r.checkedCount, 3);
  assert.equal(r.unmetCount, 2);
  assert.equal(r.residualCount, 2);
  // Absent residualDisposition omits residualCount; object values are counted too.
  const noResidual = createReviewerStateReader({
    inbox: { list: () => [{ ...events[0], verdict: { verdict: 'verified', by: 'reviewer', checkedItems: ['a'] } }] },
    flows: { list: () => [] }, projects: { list: () => [] },
  }).snapshot(new Map()).forSession(record);
  assert.equal(noResidual.residualCount, undefined);
  assert.equal(noResidual.checkedCount, 1);
  assert.equal(noResidual.unmetCount, undefined);
  const objectResidual = createReviewerStateReader({
    inbox: { list: () => [{ ...events[0], verdict: { verdict: 'verified', by: 'reviewer', residualDisposition: { a: { action: 'fix' }, b: { disposition: 'drop' }, c: { action: 'watch' } } } }] },
    flows: { list: () => [] }, projects: { list: () => [] },
  }).snapshot(new Map()).forSession(record);
  assert.equal(objectResidual.residualCount, 2);

  const views = [
    { id: 'ses_1', name: 'queued one', reviewer: { status: 'queued', stage: 'q', updatedAt: '2026-12-24T01:00:00Z', checkedItems: ['a'] } },
    { id: 'ses_2', name: 'verified one', reviewer: { status: 'verified', stage: 'v', updatedAt: '2026-12-24T03:00:00Z' } },
    { id: 'ses_3', name: 'verifying one', reviewer: { status: 'verifying', stage: 'x', updatedAt: '2026-12-24T00:00:00Z' } },
    { id: 'ses_4', name: 'rework one', reviewer: { status: 'rework', stage: 'r', updatedAt: '2026-12-24T02:00:00Z', reworkCount: 2, surfaceTruth: { ok: true, failedCodes: [] } } },
    { id: 'ses_5', name: 'needs owner', reviewer: { status: 'needs_owner', stage: 'n', updatedAt: '2026-12-24T02:30:00Z' } },
    { id: 'ses_6', name: 'archived one', reviewer: { status: 'archived', stage: 'a' } },
    { id: 'ses_7', name: 'archived view', archivedAt: at, reviewer: { status: 'verifying', stage: 'x' } },
    { id: 'ses_8', name: 'weird', reviewer: { status: 'mystery', stage: 'm' } },
    { id: 'ses_9', name: 'queued two', reviewer: { status: 'queued', stage: 'q', updatedAt: '2026-12-24T02:00:00Z' } },
  ];
  const list = snap.listReviews(views, 8);
  assert.deepEqual(list.map((x) => x.sessionId), ['ses_3', 'ses_4', 'ses_5', 'ses_9', 'ses_1', 'ses_2', 'ses_8']);
  assert.equal(list[0].stage, 'x');
  assert.equal(list[1].reworkCount, 2);
  assert.equal(list[1].surfaceTruthOk, true);
  assert.equal(list[1].residualCount, 0);
  assert.equal(list[3].checksPassedCount, 0);
  assert.equal(list[2].ref, null);
  assert.equal(snap.listReviews(views, 2).length, 2);
  assert.equal(snap.listReviews(views, 0).length, 0);
  // Sanitized: evidence clipped to 180, name to 80.
  const long = snap.listReviews([{ id: 'ses_long', name: 'n'.repeat(200), reviewer: { status: 'verified', evidence: 'e'.repeat(400) } }], 1)[0];
  assert.equal(long.name.length, 80);
  assert.equal(long.evidence.length, 180);
});

test('GET /v1/sessions/reviewer includes googlePools, ultra2 fallback, reviews, and stays 304-stable', async (t) => {
  let clock = NOW;
  const sid = 'ses_aaaaaaaaaaaaaaaa';
  const sessionRecord = { id: sid, name: 'Reviewed work', phase: 'idle', updatedAt: iso(NOW), account: 'ultra' };
  const fakeSessions = {
    visibleRecords: () => [sessionRecord],
    views: (records) => records.map((r) => ({ id: r.id, name: r.name, phase: r.phase, updatedAt: r.updatedAt, archivedAt: null })),
    view: (r) => r,
  };
  const inbox = {
    list: () => [{
      kind: 'session.returned', state: 'acked', sessionId: sid, at: iso(NOW), ackedAt: iso(NOW),
      verdict: { verdict: 'verified', by: 'reviewer', checkedItems: ['a', 'b'], surfaceTruth: { ok: true, failedCodes: [] } },
    }],
  };
  const api = await startBridge({
    now: () => clock,
    supervisorFile: (dir) => join(dir, 'laa-orchestrate', 'supervisor-status.json'),
    sessions: { service: fakeSessions },
    flow: { inbox, store: { list: () => [] } },
    colabStatus: { isPidAlive: () => false },
  });
  t.after(() => api.close());

  writePriority(api.dir, { computePreferred: 'ultra' });
  writeAgyUsage(api.dir, {
    ultra: { available: true, fiveHourRemaining: 80, weeklyRemaining: 90 },
    ultra2: { available: true, fiveHourRemaining: 70, weeklyRemaining: 80 },
  });
  writeColabAccounts(api.dir, { ultra1: 1, ultra2: 2 });

  const token = await api.token(['sessions:read']);
  const res = await api.request('/v1/sessions/reviewer', { token });
  assert.equal(res.status, 200);
  const data = res.body.data;
  assert.equal(data.googlePools.schema, GOOGLE_POOLS_SCHEMA);
  assert.equal(data.googlePools.priority.activeSessionAccount, 'ultra1');
  assert.equal(data.googlePools.priority.accounts.find((a) => a.id === 'ultra1').activeSessions, 1);
  assert.equal(data.googlePools.colab.accounts.ultra2.active, 2);
  // Fallback ultra2 object populated from colab when retainedUsage is absent.
  assert.equal(data.ultra2.active, 2);
  assert.equal(data.ultra2.limit, 10);
  assert.equal(data.ultra2.balance, 100.5);
  assert.equal(data.ultra2.rate, 0.5);
  assert.equal(data.reviews.length, 1);
  assert.equal(data.reviews[0].sessionId, sid);
  assert.equal(data.reviews[0].checksPassedCount, 2);
  const etag = res.headers.get('etag');
  assert.match(etag ?? '', /^W\/"[0-9a-f]{24}"$/);

  // Steady-state poll -> 304.
  clock += 10_000;
  const again = await api.request('/v1/sessions/reviewer', { token, headers: { 'if-none-match': etag } });
  assert.equal(again.status, 304);
});

test('compute.google emits exact schema, expiry filtering, marks failover, disabled 5h, and stale nulls', async (t) => {
  const dir = await tempDir(t);
  writePriority(dir, {
    preferred: 'ultra',
    computePreferred: 'ultra',
    accounts: { ultra: '2026-12-28', ultra2: null, sub4: null },
  });
  writeAgyUsage(dir, {
    ultra: {
      available: true,
      fiveHour: { disabled: true, remaining: 0 },
      weekly: { remaining: 0, resetsAt: iso(NOW + 3_600_000) },
    },
    ultra2: {
      available: true,
      fiveHour: { remaining: 70, resetsAt: iso(NOW + 3_600_000) },
      weekly: { remaining: 80, resetsAt: iso(NOW + 86_400_000) },
    },
    sub4: { available: true, fiveHour: { remaining: 50 }, weekly: { remaining: 60 } },
  });
  writeJson(dirs(dir).agyStateDir, 'usage.json', {
    ...JSON.parse((await import('node:fs')).readFileSync(join(dirs(dir).agyStateDir, 'usage.json'), 'utf8')),
    updatedAt: iso(NOW),
  });

  const read = createGooglePoolsReader({ ...dirs(dir), now: () => NOW });
  const snap = await read({ sessionAccountCounts: { ultra1: 1, ultra2: 2 } });
  const compute = snap.compute;
  assert.equal(compute.schema, 'laa.google-compute.v1');
  assert.equal(compute.google.preferred, 'ultra1');
  assert.equal(compute.google.active, 'ultra2');
  assert.equal(compute.google.failoverActive, true);
  assert.equal(compute.google.reason, 'weekly');
  assert.equal(compute.google.fresh, true);
  const u1 = compute.google.accounts.find((a) => a.id === 'ultra1');
  assert.deepEqual(Object.keys(u1).sort(), ['activeSessions', 'available', 'endsOn', 'fiveHour', 'fresh', 'id', 'weekly']);
  assert.deepEqual(u1, {
    id: 'ultra1',
    endsOn: '2026-12-27',
    available: true,
    fresh: true,
    activeSessions: 1,
    fiveHour: { remaining: null, resetsAt: null, disabled: true },
    weekly: { remaining: 0, resetsAt: iso(NOW + 3_600_000), disabled: false },
  });
  const u2 = compute.google.accounts.find((a) => a.id === 'ultra2');
  assert.equal(u2.endsOn, null);
  assert.equal(u2.activeSessions, 2);
  assert.deepEqual(u2.fiveHour, { remaining: 70, resetsAt: iso(NOW + 3_600_000), disabled: false });

  // After 2026-12-28 JST, ultra1 disappears from accounts automatically.
  const afterMs = Date.parse('2026-12-29T03:00:00Z');
  writeJson(dirs(dir).agyStateDir, 'usage.json', {
    ...JSON.parse((await import('node:fs')).readFileSync(join(dirs(dir).agyStateDir, 'usage.json'), 'utf8')),
    updatedAt: iso(afterMs),
  });
  const after = createGooglePoolsReader({ ...dirs(dir), now: () => afterMs });
  const afterSnap = await after({});
  assert.equal(afterSnap.compute.google.accounts.some((a) => a.id === 'ultra1'), false);
  assert.equal(afterSnap.compute.google.active, 'ultra2');
  assert.equal(afterSnap.compute.google.failoverActive, true);

  // marks.json overrides usability and supplies the failover reason.
  writeJson(dirs(dir).agyStateDir, 'marks.json', {
    accounts: { ultra2: { reason: 'weekly', until: iso(NOW + 600_000) } },
  });
  const marked = await read({});
  assert.equal(marked.compute.google.active, null);
  assert.equal(marked.compute.google.reason, 'weekly');
  // Expired marks are ignored.
  writeJson(dirs(dir).agyStateDir, 'marks.json', {
    accounts: { ultra2: { reason: 'weekly', until: iso(NOW - 600_000) } },
  });
  const markExpired = await read({});
  assert.equal(markExpired.compute.google.active, 'ultra2');
  // A five_hour mark on ultra1 when otherwise usable triggers failover reason five_hour.
  writePriority(dir, { preferred: 'ultra', computePreferred: 'ultra', accounts: { ultra: null, ultra2: null, sub4: null } });
  writeAgyUsage(dir, {
    ultra: { available: true, fiveHour: { remaining: 80 }, weekly: { remaining: 90 } },
    ultra2: { available: true, fiveHour: { remaining: 70 }, weekly: { remaining: 80 } },
  });
  writeJson(dirs(dir).agyStateDir, 'usage.json', {
    ...JSON.parse((await import('node:fs')).readFileSync(join(dirs(dir).agyStateDir, 'usage.json'), 'utf8')),
    updatedAt: iso(NOW),
  });
  writeJson(dirs(dir).agyStateDir, 'marks.json', { accounts: { ultra: { reason: 'five_hour' } } });
  const fiveHourMark = await read({});
  assert.equal(fiveHourMark.compute.google.active, 'ultra2');
  assert.equal(fiveHourMark.compute.google.failoverActive, true);
  assert.equal(fiveHourMark.compute.google.reason, 'five_hour');

  // Stale usage: fresh:false and values null (never fabricated 0).
  writeJson(dirs(dir).agyStateDir, 'marks.json', {});
  const staleDir = await tempDir(t);
  writePriority(staleDir, { preferred: 'ultra', computePreferred: 'ultra', accounts: { ultra: null, ultra2: null } });
  writeAgyUsage(staleDir, {
    ultra: { available: true, fiveHour: { remaining: 0 }, weekly: { remaining: 0 } },
    ultra2: { available: true, fiveHour: { remaining: 70 }, weekly: { remaining: 80 } },
  });
  writeJson(dirs(staleDir).agyStateDir, 'usage.json', {
    ...JSON.parse((await import('node:fs')).readFileSync(join(dirs(staleDir).agyStateDir, 'usage.json'), 'utf8')),
    updatedAt: iso(NOW - 31 * 60_000),
  });
  const stale = await createGooglePoolsReader({ ...dirs(staleDir), now: () => NOW })({});
  assert.equal(stale.compute.google.fresh, false);
  assert.equal(stale.compute.google.active, null);
  for (const account of stale.compute.google.accounts) {
    assert.equal(account.fresh, false);
    assert.equal(account.available, false);
    assert.equal(account.fiveHour, null);
    assert.equal(account.weekly, null);
  }
});

test('compute.colab exact shape, per-account fresh nulling, preferred and llm normalization', async (t) => {
  const dir = await tempDir(t);
  writePriority(dir, { computePreferred: 'ultra2' });
  writeColabAccounts(dir, { ultra1: 1, ultra2: 2 });
  const snap = await createGooglePoolsReader({
    ...dirs(dir),
    now: () => NOW,
    readLiveColabAccount: async () => null,
  })({
    colabSnapshot: { llmRuntime: { state: 'active', account: 'ultra', gpu: 'L4' } },
  });
  assert.deepEqual(snap.compute.colab, {
    preferred: 'ultra2',
    fresh: true,
    accounts: [
      { id: 'ultra1', active: 1, limit: 10, balance: 100.5, rate: 0.5, fresh: true },
      { id: 'ultra2', active: 2, limit: 10, balance: 100.5, rate: 0.5, fresh: true },
    ],
    llm: { state: 'active', gpu: 'L4', account: 'ultra1' },
  });
  const stale = await createGooglePoolsReader({
    ...dirs(dir),
    now: () => NOW + 31 * 60_000,
    readLiveColabAccount: async () => null,
  })({
    colabSnapshot: { llmRuntime: { state: 'weird', account: 'sub4', gpu: 42 } },
  });
  assert.equal(stale.compute.colab.fresh, false);
  assert.deepEqual(stale.compute.colab.accounts, [
    {
      id: 'ultra1', active: null, limit: null, balance: null, rate: null, fresh: false,
      updatedAt: iso(NOW), lastBalance: 100.5,
    },
    {
      id: 'ultra2', active: null, limit: null, balance: null, rate: null, fresh: false,
      updatedAt: iso(NOW), lastBalance: 100.5,
    },
  ]);
  for (const account of stale.compute.colab.accounts) {
    assert.equal(account.fresh, false);
    assert.equal(account.balance, null, 'stale balance must never read as live');
    assert.equal(account.updatedAt, iso(NOW));
    assert.equal(account.lastBalance, 100.5);
  }
  assert.deepEqual(stale.compute.colab.llm, { state: 'unavailable', gpu: null, account: null });

  // A missing account is stale too, with no last confirmation to report.
  const dirMissing = await tempDir(t);
  writeColabAccounts(dirMissing, { ultra1: 1 });
  const staleMissing = await createGooglePoolsReader({
    ...dirs(dirMissing),
    now: () => NOW + 31 * 60_000,
    readLiveColabAccount: async () => null,
  })({ colabSnapshot: {} });
  assert.deepEqual(staleMissing.compute.colab.accounts[1], {
    id: 'ultra2', active: null, limit: null, balance: null, rate: null, fresh: false,
    updatedAt: null, lastBalance: null,
  });
});

test('compute.web recomputes submits24h from receipts, per-account queue counts, limited flag and model allowlist', async (t) => {
  const dir = await tempDir(t);
  const root = dirs(dir).geminiTaskStateDir;
  writeJson(root, 'usage.json', {
    schema: 'laa.gemini-task-usage.v1',
    checkedAt: iso(NOW - 60_000),
    accounts: {
      ultra1: {
        fiveHour: { usedPercent: 100, resetsAt: iso(NOW + 3_600_000) },
        weekly: { usedPercent: 50, resetsAt: iso(NOW + 86_400_000) },
        submits24h: 99,
        lastModel: 'gpt-not-allowed',
      },
      ultra2: {
        fiveHour: { usedPercent: 10, resetsAt: iso(NOW + 3_600_000) },
        weekly: { usedPercent: 100, resetsAt: iso(NOW - 3_600_000) },
        submits24h: 99,
        lastModel: 'carbon',
      },
    },
  });
  // Queue jobs: running + submitted count as running, pending as queued.
  writeJson(join(root, 'queue', 'running'), 'a.json', { account: 'ultra', model: 'neon', prompt: 'secret' });
  writeJson(join(root, 'queue', 'submitted'), 'b.json', { accountId: 'ultra2', model: 'carbon' });
  writeJson(join(root, 'queue', 'pending'), 'c.json', { accountId: 'ultra2', model: 'helium' });
  writeJson(join(root, 'queue', 'pending'), 'd.json', { accountId: 'ultra1', model: 'neon' });
  // Receipts: one inside 24h for ultra1, one inside for ultra2, one outside window.
  writeFileSync(join(root, 'receipts.jsonl'), [
    JSON.stringify({ accountId: 'ultra1', model: 'neon', timestamp: iso(NOW - 1_000), email: 'leak@example.com' }),
    JSON.stringify({ accountId: 'ultra2', model: 'helium', timestamp: iso(NOW - 2_000), url: 'https://leak.example' }),
    JSON.stringify({ accountId: 'ultra1', model: 'neon', timestamp: iso(NOW - 25 * 3_600_000) }),
    JSON.stringify({ accountId: 'ultra2', model: 'gpt-x', timestamp: iso(NOW - 3_000) }),
  ].join('\n') + '\n');

  const snap = await createGooglePoolsReader({ ...dirs(dir), now: () => NOW })({});
  const web = snap.compute.web;
  assert.equal(web.activeAccount, 'ultra2');
  assert.equal(web.fresh, true);
  const w1 = web.accounts.find((a) => a.id === 'ultra1');
  const w2 = web.accounts.find((a) => a.id === 'ultra2');
  assert.deepEqual(Object.keys(w1).sort(), ['fresh', 'id', 'lastModel', 'lastSubmitAt', 'limited', 'queued', 'running', 'submits24h']);
  assert.equal(w1.running, 1);
  assert.equal(w1.queued, 1);
  assert.equal(w1.submits24h, 1);
  assert.equal(w1.lastModel, 'neon');
  assert.equal(w1.lastSubmitAt, iso(NOW - 1_000));
  assert.equal(w1.limited, true);
  assert.equal(w1.fresh, true);
  assert.equal(w2.running, 1);
  assert.equal(w2.queued, 1);
  assert.equal(w2.submits24h, 1);
  assert.equal(w2.lastModel, 'helium');
  assert.equal(w2.limited, false);
  const serialized = JSON.stringify(snap);
  assert.equal(serialized.includes('leak@example.com'), false);
  assert.equal(serialized.includes('leak.example'), false);
  assert.equal(serialized.includes('secret'), false);

  // When receipts.jsonl is missing, fall back to usage.json submits24h.
  const fallbackDir = await tempDir(t);
  writeJson(dirs(fallbackDir).geminiTaskStateDir, 'usage.json', {
    schema: 'laa.gemini-task-usage.v1',
    checkedAt: iso(NOW),
    accounts: {
      ultra1: { submits24h: 7, lastSubmitAt: iso(NOW - 500), lastModel: 'neon' },
      ultra2: { submits24h: 3, lastModel: 'bad-model' },
    },
  });
  const fallback = await createGooglePoolsReader({ ...dirs(fallbackDir), now: () => NOW })({});
  assert.equal(fallback.compute.web.accounts.find((a) => a.id === 'ultra1').submits24h, 7);
  assert.equal(fallback.compute.web.accounts.find((a) => a.id === 'ultra1').lastModel, 'neon');
  assert.equal(fallback.compute.web.accounts.find((a) => a.id === 'ultra2').lastModel, null);

  // Stale usage with no receipts/queue is not fresh.
  const staleDir = await tempDir(t);
  writeJson(dirs(staleDir).geminiTaskStateDir, 'usage.json', {
    schema: 'laa.gemini-task-usage.v1',
    checkedAt: iso(NOW - 50 * 60_000),
    accounts: { ultra1: { submits24h: 5 } },
  });
  const stale = await createGooglePoolsReader({ ...dirs(staleDir), now: () => NOW })({});
  assert.equal(stale.compute.web.fresh, false);
  assert.equal(stale.compute.web.accounts.find((a) => a.id === 'ultra1').fresh, false);
});

test('reviewerResponseEtag rounds colab balance to integer and rate to 1 decimal', () => {
  const payload = (balance, rate) => ({
    state: 'idle', events: [],
    ultra2: { active: 1, limit: 10, balance, rate, observedAt: NOW },
    compute: { colab: { accounts: [{ id: 'ultra1', active: 1, limit: 10, balance, rate, fresh: true }] } },
  });
  assert.equal(reviewerResponseEtag(payload(100.4, 0.54)), reviewerResponseEtag(payload(100.49, 0.51)));
  assert.equal(reviewerResponseEtag(payload(100.4, 0.54)), reviewerResponseEtag(payload(100.4, 0.54)));
  assert.notEqual(reviewerResponseEtag(payload(100.4, 0.54)), reviewerResponseEtag(payload(101.6, 0.54)));
  assert.notEqual(reviewerResponseEtag(payload(100.4, 0.54)), reviewerResponseEtag(payload(100.4, 0.66)));
});

test('GET /v1/sessions list attaches colab with account for open pi-colab-llm sessions only', async (t) => {
  const colabSession = {
    id: 'ses_aaaaaaaaaaaaaaaa', name: 'Colab work', phase: 'running',
    observed: { provider: 'pi-colab-llm' }, requested: { provider: 'pi-colab-llm' }, updatedAt: iso(NOW),
  };
  const otherSession = {
    id: 'ses_bbbbbbbbbbbbbbbb', name: 'Other work', phase: 'running',
    observed: { provider: 'antigravity' }, requested: { provider: 'antigravity' }, updatedAt: iso(NOW),
  };
  const fakeSessions = {
    visibleRecords: () => [colabSession, otherSession],
    listSessions: async () => ({ items: [colabSession, otherSession], nextCursor: null }),
    views: (records) => records.map((r) => ({
      id: r.id, name: r.name, phase: r.phase, observed: r.observed, requested: r.requested,
      archivedAt: null, updatedAt: r.updatedAt,
    })),
    view: (r) => r,
  };
  const colabSnapshot = {
    state: 'active', scope: 'account', activeCount: 1, concurrencyLimit: 10,
    updatedAt: iso(NOW - 60_000), freshUntil: iso(NOW + 29 * 60_000),
    accounts: [{ id: 'ultra1', activeAssignments: 0 }, { id: 'ultra2', activeAssignments: 1 }],
    llmRuntime: {
      state: 'active', reason: null, gpu: 'L4', account: 'ultra2',
      updatedAt: iso(NOW - 120_000), freshUntil: iso(NOW + 10 * 60_000),
    },
  };
  const api = await startBridge({
    now: () => NOW,
    sessions: { service: fakeSessions },
    colabStatus: async () => colabSnapshot,
  });
  t.after(() => api.close());
  const token = await api.token(['sessions:read']);
  const res = await api.request('/v1/sessions', { token });
  assert.equal(res.status, 200);
  const items = res.body.data.items;
  const colabItem = items.find((item) => item.id === colabSession.id);
  const otherItem = items.find((item) => item.id === otherSession.id);
  assert.equal(colabItem.colab?.scope, 'session');
  assert.equal(colabItem.colab?.account, 'ultra2');
  assert.equal(otherItem.colab, undefined);
});

test('real agy usage.json array schema + groups.gemini and inclusive endsOn date', async (t) => {
  const dir = await tempDir(t);
  writePriority(dir, {
    preferred: 'ultra',
    computePreferred: 'ultra',
    accounts: { ultra: '2026-12-28', ultra2: null, sub4: null },
  });
  writeJson(dirs(dir).agyStateDir, 'usage.json', {
    fetchedAt: iso(NOW),
    freshUntil: iso(NOW + 15 * 60_000),
    accounts: [
      {
        id: 'ultra',
        expiresOn: '2026-12-27',
        available: true,
        groups: {
          gemini: {
            '5h': { remaining: 100.0, resetsAt: null, disabled: true },
            weekly: { remaining: 0.0, resetsAt: iso(NOW + 3_600_000) },
          },
        },
      },
      {
        id: 'ultra2',
        expiresOn: '2026-12-31',
        available: true,
        groups: {
          gemini: {
            '5h': { remaining: 70.0, resetsAt: iso(NOW + 3_600_000) },
            weekly: { remaining: 80.0, resetsAt: iso(NOW + 86_400_000) },
          },
        },
      },
    ],
  });
  const snap = await createGooglePoolsReader({ ...dirs(dir), now: () => NOW })({});
  assert.equal(snap.compute.google.fresh, true);
  const u1 = snap.compute.google.accounts.find((a) => a.id === 'ultra1');
  const u2 = snap.compute.google.accounts.find((a) => a.id === 'ultra2');
  assert.equal(u1.endsOn, '2026-12-27');
  assert.deepEqual(u1.fiveHour, { remaining: null, resetsAt: null, disabled: true });
  assert.deepEqual(u1.weekly, { remaining: 0, resetsAt: iso(NOW + 3_600_000), disabled: false });
  assert.equal(u2.endsOn, '2026-12-31');
  assert.equal(u2.fiveHour.remaining, 70);
  assert.equal(snap.compute.google.preferred, 'ultra1');
  assert.equal(snap.compute.google.active, 'ultra2');
  assert.equal(snap.compute.google.failoverActive, true);
  assert.equal(snap.compute.google.reason, 'weekly');

  // Without usage.expiresOn, the exclusive priority cutoff becomes inclusive endsOn.
  const dir2 = await tempDir(t);
  writePriority(dir2, { preferred: 'ultra', accounts: { ultra: '2026-12-28', ultra2: null } });
  writeJson(dirs(dir2).agyStateDir, 'usage.json', {
    fetchedAt: iso(NOW),
    accounts: [
      { id: 'ultra', available: true, groups: { gemini: { weekly: { remaining: 90 } } } },
      { id: 'ultra2', available: true, groups: { gemini: { weekly: { remaining: 80 } } } },
    ],
  });
  const snap2 = await createGooglePoolsReader({ ...dirs(dir2), now: () => NOW })({});
  assert.equal(snap2.compute.google.accounts.find((a) => a.id === 'ultra1').endsOn, '2026-12-27');
  assert.equal(snap2.compute.google.accounts.find((a) => a.id === 'ultra2').endsOn, null);
});

test('real agy marks.json { ultra: { gemini: iso } } format and reason inference', async (t) => {
  const dir = await tempDir(t);
  writePriority(dir, { preferred: 'ultra', accounts: { ultra: null, ultra2: null } });
  writeJson(dirs(dir).agyStateDir, 'usage.json', {
    fetchedAt: iso(NOW),
    accounts: [
      { id: 'ultra', available: true, groups: { gemini: { '5h': { remaining: 80 }, weekly: { remaining: 0 } } } },
      { id: 'ultra2', available: true, groups: { gemini: { '5h': { remaining: 70 }, weekly: { remaining: 80 } } } },
    ],
  });
  writeJson(dirs(dir).agyStateDir, 'marks.json', {
    ultra: { gemini: iso(NOW + 600_000) },
    sub4: { gemini: iso(NOW - 600_000), '3p': iso(NOW + 600_000) },
  });
  const marked = await createGooglePoolsReader({ ...dirs(dir), now: () => NOW })({});
  assert.equal(marked.compute.google.active, 'ultra2');
  assert.equal(marked.compute.google.failoverActive, true);
  // Timestamp-only gemini mark reports the underlying weekly reason, not 'other'.
  assert.equal(marked.compute.google.reason, 'weekly');

  // Healthy usage + active gemini mark -> reason falls back to mark reason 'other'.
  writeJson(dirs(dir).agyStateDir, 'usage.json', {
    fetchedAt: iso(NOW),
    accounts: [
      { id: 'ultra', available: true, groups: { gemini: { '5h': { remaining: 80 }, weekly: { remaining: 90 } } } },
      { id: 'ultra2', available: true, groups: { gemini: { '5h': { remaining: 70 }, weekly: { remaining: 80 } } } },
    ],
  });
  const otherReason = await createGooglePoolsReader({ ...dirs(dir), now: () => NOW })({});
  assert.equal(otherReason.compute.google.active, 'ultra2');
  assert.equal(otherReason.compute.google.reason, 'other');

  // Expired gemini timestamp is ignored.
  writeJson(dirs(dir).agyStateDir, 'marks.json', { ultra: { gemini: iso(NOW - 600_000) } });
  const expired = await createGooglePoolsReader({ ...dirs(dir), now: () => NOW })({});
  assert.equal(expired.compute.google.active, 'ultra1');
  assert.equal(expired.compute.google.failoverActive, false);
});

test('fallback Colab reader is invoked as a function and live ultra2 is skipped when retained sample is fresh', async (t) => {
  const dir = await tempDir(t);
  writePriority(dir, { computePreferred: 'ultra1' });
  writeColabAccounts(dir, { ultra1: 1, ultra2: 2 });
  writeJson(dirs(dir).colabLlmStateDir, 'runtime-state.json', {
    schema: 'laa.colab-llm-runtime-state.v1',
    stopped: false,
    account: 'ultra2',
    bootstrap: { cuda_device: 'L4' },
    tunnel_pid: process.pid,
    resumed_at_utc: iso(NOW - 60_000),
  });
  const fromFile = await createGooglePoolsReader({
    ...dirs(dir),
    now: () => NOW,
    readLiveColabAccount: async () => null,
  })({});
  assert.equal(fromFile.compute.colab.llm.state, 'active');
  assert.equal(fromFile.compute.colab.llm.account, 'ultra2');
  assert.equal(fromFile.compute.colab.llm.gpu, 'L4');

  // Fresh retained ultra2 sample avoids spawning liveRead('ultra2').
  const called = [];
  await createGooglePoolsReader({
    ...dirs(dir),
    now: () => NOW,
    readLiveColabAccount: async (account) => {
      called.push(account);
      return account === 'ultra1'
        ? { account: 'ultra1', concurrency_limit: 10, live_usage: { active_assignments: 3, balance: 90, usage_rate: 0.2 } }
        : { account: 'ultra2', concurrency_limit: 10, live_usage: { active_assignments: 9, balance: 90, usage_rate: 0.2 } };
    },
  })({ retainedUltra2: { active: 4, limit: 12, balance: 99, rate: 0.4, observedAt: NOW - 60_000 } });
  assert.deepEqual(called, ['ultra1']);

  // Stale retained sample still samples both accounts.
  called.length = 0;
  await createGooglePoolsReader({
    ...dirs(dir),
    now: () => NOW,
    readLiveColabAccount: async (account) => { called.push(account); return null; },
  })({ retainedUltra2: { active: 4, limit: 12, balance: 99, rate: 0.4, observedAt: NOW - 31 * 60_000 } });
  assert.deepEqual(called.sort(), ['ultra1', 'ultra2']);
});

test('real receipts.jsonl mixes fetch and submit lines; fetch ignored and tail keeps 200 lines', async (t) => {
  const dir = await tempDir(t);
  const root = dirs(dir).geminiTaskStateDir;
  writeJson(root, 'usage.json', {
    schema: 'laa.gemini-task-usage.v1',
    checkedAt: iso(NOW),
    accounts: { ultra1: { submits24h: 999 }, ultra2: { submits24h: 999 } },
  });
  const lines = [];
  // Many fetch lines after the submit must not push it out of the tail.
  lines.push(JSON.stringify({ command: 'submit', accountId: 'ultra1', model: 'neon', submittedAt: iso(NOW - 1_000) }));
  lines.push(JSON.stringify({ command: 'submit', accountId: 'ultra2', model: 'carbon', submitted_at: iso(NOW - 2_000) }));
  for (let i = 0; i < 60; i += 1) {
    lines.push(JSON.stringify({ command: 'fetch', accountId: 'ultra1', model: 'neon', timestamp: iso(NOW - 500 + i) }));
  }
  writeFileSync(join(root, 'receipts.jsonl'), lines.join('\n') + '\n');
  const snap = await createGooglePoolsReader({ ...dirs(dir), now: () => NOW })({});
  const w1 = snap.compute.web.accounts.find((a) => a.id === 'ultra1');
  const w2 = snap.compute.web.accounts.find((a) => a.id === 'ultra2');
  assert.equal(w1.submits24h, 1);
  assert.equal(w2.submits24h, 1);
  assert.equal(w1.lastSubmitAt, iso(NOW - 1_000));
  assert.equal(w2.lastSubmitAt, iso(NOW - 2_000));
  assert.equal(w1.lastModel, 'neon');
  assert.equal(snap.webGemini.receipts24h, 2);
});

test('web usage freshness uses 45 minute window', async (t) => {
  const freshDir = await tempDir(t);
  writeJson(dirs(freshDir).geminiTaskStateDir, 'usage.json', {
    schema: 'laa.gemini-task-usage.v1',
    checkedAt: iso(NOW - 40 * 60_000),
    accounts: { ultra1: { submits24h: 4 } },
  });
  const fresh = await createGooglePoolsReader({ ...dirs(freshDir), now: () => NOW })({});
  assert.equal(fresh.compute.web.fresh, true);
  assert.equal(fresh.compute.web.accounts.find((a) => a.id === 'ultra1').submits24h, 4);

  const staleDir = await tempDir(t);
  writeJson(dirs(staleDir).geminiTaskStateDir, 'usage.json', {
    schema: 'laa.gemini-task-usage.v1',
    checkedAt: iso(NOW - 50 * 60_000),
    accounts: { ultra1: { submits24h: 4 } },
  });
  const stale = await createGooglePoolsReader({ ...dirs(staleDir), now: () => NOW })({});
  assert.equal(stale.compute.web.fresh, false);
  assert.equal(stale.compute.web.accounts.find((a) => a.id === 'ultra1').fresh, false);
});

test('googlePoolsStableForEtag and reviewerResponseEtag are stable when colab account updatedAt changes', () => {
  const poolsA = {
    schema: GOOGLE_POOLS_SCHEMA,
    colab: {
      state: 'active',
      accounts: {
        ultra1: { status: 'ok', active: 1, limit: 10, balance: 100.4, rate: 0.54, updatedAt: iso(NOW) },
        ultra2: { status: 'ok', active: 2, limit: 10, balance: 100.49, rate: 0.51, updatedAt: iso(NOW) },
      },
    },
    compute: {
      schema: 'laa.google-compute.v1',
      colab: {
        preferred: 'ultra1', fresh: true,
        accounts: [
          { id: 'ultra1', active: 1, limit: 10, balance: 100.4, rate: 0.54, fresh: true },
          { id: 'ultra2', active: 2, limit: 10, balance: 100.49, rate: 0.51, fresh: true },
        ],
        llm: { state: 'idle', gpu: null, account: null },
      },
    },
  };
  const poolsB = JSON.parse(JSON.stringify(poolsA));
  poolsB.colab.accounts.ultra1.updatedAt = iso(NOW + 15_000);
  poolsB.colab.accounts.ultra2.updatedAt = iso(NOW + 15_000);
  poolsB.colab.accounts.ultra1.balance = 100.6; // still rounds to 101? keep same rounding as A's 100.4? no -> use 100.4
  poolsB.colab.accounts.ultra1.balance = 100.4;
  assert.equal(JSON.stringify(googlePoolsStableForEtag(poolsB)).includes('updatedAt'), false);
  assert.deepEqual(googlePoolsStableForEtag(poolsB), googlePoolsStableForEtag(poolsA));
  const payloadA = { state: 'idle', events: [], googlePools: poolsA, ultra2: { active: 2, limit: 10, balance: 100.4, rate: 0.54, observedAt: NOW } };
  const payloadB = { state: 'idle', events: [], googlePools: poolsB, ultra2: { active: 2, limit: 10, balance: 100.4, rate: 0.54, observedAt: NOW + 15_000 } };
  assert.equal(reviewerResponseEtag(payloadA), reviewerResponseEtag(payloadB));
});
