// Gemini Web status, Async Delegation (Ultra2 routines/Session sub-tasks), and
// Chat Projects retirement (/v1/chat-projects -> 404) HTTP tests.

import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { startBridge } from './helpers.mjs';
import { resolveActiveGeminiWebAccount, ultra2EnabledByPolicy } from '../src/gemini-web/service.mjs';

const AUTH_SCOPES = ['sessions:read', 'sessions:write'];

function writeUsage(geminiStateDir, accounts) {
  mkdirSync(geminiStateDir, { recursive: true });
  writeFileSync(join(geminiStateDir, 'usage.json'), JSON.stringify({
    schema: 'laa.gemini-task-usage.v1',
    accounts,
  }, null, 2));
}

function makeFakeEnqueue(queueDir, recordedCalls) {
  return async (req) => {
    recordedCalls.push(req);
    const jobId = `job_${String(recordedCalls.length).padStart(4, '0')}`;
    const pendingDir = join(queueDir, 'pending');
    mkdirSync(pendingDir, { recursive: true });
    writeFileSync(join(pendingDir, `${jobId}.json`), JSON.stringify({
      jobId,
      account: req.account,
      role: 'routines_and_session_delegation',
      priority: 'batch',
      kind: req.kind,
      dataClass: req.dataClass,
      surface: req.surface,
      model: req.model,
      thinking: req.thinking,
      thread: req.thread,
      budgetPct: req.budgetPct,
      metadata: req.metadata,
      createdAt: new Date().toISOString(),
    }));
    return { exitCode: 0, payload: { ok: true, jobId, createdAt: new Date().toISOString() } };
  };
}

function completeQueuedJob(queueDir, jobId, { account, surface, model, thinking, thread, responseText, outDir }) {
  const doneDir = join(queueDir, 'done');
  mkdirSync(doneDir, { recursive: true });
  mkdirSync(outDir, { recursive: true });
  const responseFile = join(outDir, `${jobId}.md`);
  writeFileSync(responseFile, responseText, 'utf8');
  try { rmSync(join(queueDir, 'pending', `${jobId}.json`), { force: true }); } catch { /* ignore */ }
  writeFileSync(join(doneDir, `${jobId}.json`), JSON.stringify({
    jobId,
    account,
    surface,
    model,
    thinking,
    finishedAt: new Date().toISOString(),
    rc: 0,
    result: {
      ok: true,
      state: 'ready',
      accountId: account,
      surface,
      model,
      thinking,
      thread,
      responseFile,
      responseSha256: 'deadbeef',
    },
  }));
}

test('Chat Projects routes are completely retired (404) while Gemini Web status and ultra1 delegations remain intact', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-gw-retire-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const geminiStateDir = join(dir, 'gemini-state');
  const queueDir = join(geminiStateDir, 'queue');
  const calls = [];
  const now = new Date().toISOString();
  writeUsage(geminiStateDir, {
    ultra1: { plan: 'ULTRA', checkedAt: now, fiveHour: { usedPercent: 4, resets: '05:25' }, weekly: { usedPercent: 1 } },
    ultra2: { plan: 'ULTRA', checkedAt: now, fiveHour: { usedPercent: 2, resets: '02:28' }, weekly: { usedPercent: 0 } },
  });

  const bridge = await startBridge({
    geminiWeb: { geminiStateDir, queueDir, enqueueRunner: makeFakeEnqueue(queueDir, calls) },
  });
  t.after(() => bridge.close());
  const token = await bridge.token(AUTH_SCOPES);

  // Retired Chat Projects endpoints all return 404.
  for (const [method, path] of [
    ['GET', '/v1/chat-projects'],
    ['POST', '/v1/chat-projects'],
    ['GET', '/v1/chat-projects/instant'],
    ['PATCH', '/v1/chat-projects/instant'],
    ['DELETE', '/v1/chat-projects/instant'],
    ['POST', '/v1/chat-projects/instant/messages'],
    ['POST', '/v1/chat-projects/instant/reset-thread'],
    ['POST', '/v1/chat-projects/instant/dismiss-pending'],
  ]) {
    const res = await bridge.request(path, { method, token, key: `retire-${method}-${path}`, body: method === 'GET' ? undefined : {} });
    assert.equal(res.status, 404, `expected 404 for retired ${method} ${path}`);
  }

  // Both meters visible. No replay of already submitted jobs.
  const st = await bridge.request('/v1/gemini-web/status', { token });
  assert.equal(st.status, 200);
  assert.equal(st.body.data.autoFailover, false);
  assert.equal(st.body.data.serializedQueue, true);
  assert.equal(st.body.data.activeAccount, 'ultra1');
  assert.equal(st.body.data.ultra2Enabled, true);
  assert.equal(st.body.data.accounts.ultra1.role, 'primary_active');
  assert.equal(st.body.data.accounts.ultra1.budgetPct, 100);
  assert.equal(st.body.data.accounts.ultra2.role, 'routines_and_session_delegation');
  assert.equal(st.body.data.accounts.ultra2.budgetPct, 80);
  assert.equal(st.body.data.accounts.ultra2.locked, false);
  assert.equal(st.body.data.accounts.ultra2.fiveHour.usedPercent, 2);

  // Async delegation routes to ultra1 primary and defaults omitted model to neon.
  const dlg = await bridge.request('/v1/gemini-web/delegations', {
    method: 'POST',
    token,
    key: 'dlg-u2-1',
    body: {
      kind: 'session-subtask',
      surface: 'task',
      dataClass: 'public',
      prompt: 'Benchmark Python 3.11 vs 3.12 public release notes.',
      sessionId: 'ses_parent_01',
    },
  });
  assert.equal(dlg.status, 202);
  assert.equal(dlg.body.data.delegation.accountId, 'ultra1');
  assert.equal(dlg.body.data.delegation.budgetPct, 100);
  assert.equal(dlg.body.data.delegation.model, 'neon');
  assert.equal(dlg.body.data.delegation.thinking, null);
  assert.equal(dlg.body.data.delegation.unverified, true);
  assert.equal(dlg.body.data.delegation.writebackAllowed, false);
  assert.equal(calls.length, 1);

  const jobId = dlg.body.data.delegation.jobId;
  completeQueuedJob(queueDir, jobId, {
    account: 'ultra1',
    surface: 'task',
    model: 'carbon',
    thinking: null,
    thread: 'https://gemini.google.com/u/1/app/aaaa1111bbbb2222',
    responseText: 'Python 3.12 introduces PEP 684 per-interpreter GIL.',
    outDir: join(dir, 'out-u1'),
  });
  const collected = await bridge.request(`/v1/gemini-web/delegations/${jobId}`, { token });
  assert.equal(collected.status, 200);
  assert.equal(collected.body.data.delegation.ready, true);
  assert.match(collected.body.data.delegation.response, /PEP 684/);
});

test('Delegations enforce confidentiality guard, 100% pre-limit stop, account pinning, auth, and idempotency', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-gw-guard-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const geminiStateDir = join(dir, 'gemini-state');
  const queueDir = join(geminiStateDir, 'queue');
  const calls = [];
  const now = new Date().toISOString();
  writeUsage(geminiStateDir, {
    ultra1: { plan: 'ULTRA', checkedAt: now, fiveHour: { usedPercent: 100, resetsAt: '2099-01-01T00:00:00Z' }, weekly: { usedPercent: 0 } },
    ultra2: { plan: 'ULTRA', checkedAt: now, fiveHour: { usedPercent: 0, resetsAt: '2099-01-01T00:00:00Z' }, weekly: { usedPercent: 0 } },
  });

  const bridge = await startBridge({
    geminiWeb: { geminiStateDir, queueDir, enqueueRunner: makeFakeEnqueue(queueDir, calls) },
  });
  t.after(() => bridge.close());
  const readOnly = await bridge.token(['sessions:read']);
  const writeOnly = await bridge.token(['sessions:write']);
  const full = await bridge.token(AUTH_SCOPES);

  // Auth / scope enforcement
  assert.equal((await bridge.request('/v1/gemini-web/status')).status, 401);
  assert.equal((await bridge.request('/v1/gemini-web/delegations', { token: writeOnly })).status, 403);
  assert.equal((await bridge.request('/v1/gemini-web/delegations', {
    method: 'POST', token: readOnly, key: 'k-ro', body: { prompt: 'Public docs' },
  })).status, 403);
  assert.equal((await bridge.request('/v1/gemini-web/delegations', {
    method: 'POST', token: full, body: { prompt: 'Missing key' },
  })).status, 400);

  // Confidential content blocked before enqueue
  for (const [i, sample] of [
    'Summarize /Users/laa/Brain/Memory/decisions.md',
    'Use op://Agents/token to call API',
    'Check freee 確定申告 numbers',
    'Optimize Gazania day_scalp entry parameters on MT5',
    'Contact foo.bar@example.com for private quote',
  ].entries()) {
    const res = await bridge.request('/v1/gemini-web/delegations', {
      method: 'POST', token: full, key: `conf-${i}`, body: { prompt: sample },
    });
    assert.equal(res.status, 422);
    assert.equal(res.body.error.code, 'confidential_content_blocked');
  }

  // Refuses ultra2 override (standby 0% lock) and stops at ultra1 100% pre-limit without failover
  const badAcct = await bridge.request('/v1/gemini-web/delegations', {
    method: 'POST', token: full, key: 'bad-u2', body: { account: 'ultra2', prompt: 'Public question' },
  });
  assert.equal(badAcct.status, 400);
  assert.equal(badAcct.body.error.code, 'account_role_mismatch');

  const preLimit = await bridge.request('/v1/gemini-web/delegations', {
    method: 'POST', token: full, key: 'pre-limit', body: { prompt: 'Explain HTTP/3 QUIC handshake.' },
  });
  assert.equal(preLimit.status, 429);
  assert.equal(preLimit.body.error.code, 'ultra_limit_reached');
  assert.equal(preLimit.body.error.details.autoFailover, false);
  assert.equal(calls.length, 0);

  // When below limit, idempotency replay returns the single enqueued delegation
  writeUsage(geminiStateDir, {
    ultra1: { plan: 'ULTRA', checkedAt: now, fiveHour: { usedPercent: 10, resetsAt: '2099-01-01T00:00:00Z' }, weekly: { usedPercent: 5 } },
    ultra2: { plan: 'ULTRA', checkedAt: now, fiveHour: { usedPercent: 0, resetsAt: '2099-01-01T00:00:00Z' }, weekly: { usedPercent: 0 } },
  });
  const first = await bridge.request('/v1/gemini-web/delegations', {
    method: 'POST', token: full, key: 'idem-1', body: { prompt: 'Summarize HTTP caching directives.' },
  });
  assert.equal(first.status, 202);
  assert.equal(first.body.data.delegation.accountId, 'ultra1');
  const replay = await bridge.request('/v1/gemini-web/delegations', {
    method: 'POST', token: full, key: 'idem-1', body: { prompt: 'Summarize HTTP caching directives.' },
  });
  assert.equal(replay.status, 202);
  assert.equal(replay.headers.get('idempotency-replayed'), 'true');
  assert.equal(replay.body.data.delegation.jobId, first.body.data.delegation.jobId);
  assert.equal(calls.length, 1);
});

test('Real laa-gemini-task CLI subprocess contract routes to ultra1 primary even when priority prefers ultra2', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-gw-cli-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const geminiStateDir = join(dir, 'gemini-state');
  const queueDir = join(geminiStateDir, 'queue');

  // Under NODE_TEST_CONTEXT both Bridge and the real laa-gemini-task CLI honor
  // LAA_ACCOUNT_PRIORITY_FILE. Pin it to ultra2 to prove policy accountRouting.ultra2Enabled=false
  // still keeps ultra1 primary and refuses ultra2 routing.
  const priorityFile = join(dir, 'account-priority.json');
  writeFileSync(priorityFile, JSON.stringify({
    google: { accounts: { ultra: null, ultra2: null }, preferred: 'ultra2' },
  }));
  const previousHome = process.env.HOME;
  const previousPriorityFile = process.env.LAA_ACCOUNT_PRIORITY_FILE;
  process.env.HOME = dir;
  process.env.LAA_ACCOUNT_PRIORITY_FILE = priorityFile;
  t.after(() => {
    if (previousHome === undefined) delete process.env.HOME;
    else process.env.HOME = previousHome;
    if (previousPriorityFile === undefined) delete process.env.LAA_ACCOUNT_PRIORITY_FILE;
    else process.env.LAA_ACCOUNT_PRIORITY_FILE = previousPriorityFile;
  });
  const bridge = await startBridge({ geminiWeb: { geminiStateDir, queueDir } });
  t.after(() => bridge.close());
  const token = await bridge.token(AUTH_SCOPES);

  const dlg = await bridge.request('/v1/gemini-web/delegations', {
    method: 'POST',
    token,
    key: 'real-cli-u2',
    body: {
      kind: 'session-subtask',
      surface: 'task',
      dataClass: 'public',
      prompt: 'Check Debian 12 Python version and list standard library json module docs.',
      sessionId: 'ses_cli_verify',
    },
  });
  assert.equal(dlg.status, 202, JSON.stringify(dlg.body));
  assert.equal(dlg.body.data.delegation.accountId, 'ultra1');
  assert.equal(dlg.body.data.delegation.model, 'neon');
  assert.equal(dlg.body.data.delegation.thinking, null);
  const statusRes = await bridge.request('/v1/gemini-web/status', { token });
  assert.equal(statusRes.status, 200);
  assert.equal(statusRes.body.data.queue.queued, 1);

  const advCli = await bridge.request('/v1/gemini-web/delegations', {
    method: 'POST',
    token,
    key: 'real-cli-adv',
    body: {
      kind: 'session-adviser',
      dataClass: 'public',
      prompt: 'Advise on idempotency key retention window trade-offs in REST APIs.',
      sessionId: 'ses_cli_adv',
    },
  });
  assert.equal(advCli.status, 202, JSON.stringify(advCli.body));
  assert.equal(advCli.body.data.delegation.accountId, 'ultra1');
  assert.equal(advCli.body.data.delegation.surface, 'task');
  assert.equal(advCli.body.data.delegation.thinking, null);

  const fbCli = await bridge.request('/v1/gemini-web/owner-fallback', {
    method: 'POST',
    token,
    key: 'real-cli-fb',
    body: {
      dataClass: 'public',
      prompt: '公開デザインのタイポグラフィ設計で押さえるべき基本原則を3点教えて。',
    },
  });
  assert.equal(fbCli.status, 202, JSON.stringify(fbCli.body));
  assert.equal(fbCli.body.data.fallback.accountId, 'ultra1');
  assert.equal(fbCli.body.data.fallback.surface, 'task');
  assert.equal(fbCli.body.data.fallback.model, 'neon');
  assert.equal(fbCli.body.data.fallback.thinking, null);

  // Verify what the CLI actually queued, not only what the HTTP response advertised.
  const queued = await bridge.request('/v1/gemini-web/status', { token });
  assert.equal(queued.status, 200);
  for (const { jobId } of [dlg.body.data.delegation, advCli.body.data.delegation, fbCli.body.data.fallback]) {
    const job = queued.body.data.recentJobs.find(item => item.jobId === jobId);
    assert.ok(job, jobId);
    assert.deepEqual([job.accountId, job.surface, job.model], ['ultra1', 'task', 'neon']);
  }
});

test('Session adviser and owner instant fallback (ultra1 Task Neon by default, Carbon or Chat only when named) honor static partition and guards', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-gw-adv-fb-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const geminiStateDir = join(dir, 'gemini-state');
  const queueDir = join(geminiStateDir, 'queue');
  const calls = [];
  const now = new Date().toISOString();
  writeUsage(geminiStateDir, {
    ultra1: { plan: 'ULTRA', checkedAt: now, fiveHour: { usedPercent: 10, resetsAt: '2099-01-01T00:00:00Z' }, weekly: { usedPercent: 5 } },
    ultra2: { plan: 'ULTRA', checkedAt: now, fiveHour: { usedPercent: 5, resetsAt: '2099-01-01T00:00:00Z' }, weekly: { usedPercent: 1 } },
  });

  const bridge = await startBridge({
    geminiWeb: { geminiStateDir, queueDir, enqueueRunner: makeFakeEnqueue(queueDir, calls) },
  });
  t.after(() => bridge.close());
  const token = await bridge.token(AUTH_SCOPES);

  // session-adviser defaults to Task Neon on ultra1 (<=100%): Chat gave no answer in live runs (2026-12-23)
  const adv = await bridge.request('/v1/gemini-web/delegations', {
    method: 'POST',
    token,
    key: 'adv-u2-1',
    body: {
      kind: 'session-adviser',
      dataClass: 'public',
      prompt: 'Compare optimistic concurrency vs MVCC for public offline-first sync.',
      sessionId: 'ses_adv_01',
    },
  });
  assert.equal(adv.status, 202);
  assert.equal(adv.body.data.delegation.accountId, 'ultra1');
  assert.equal(adv.body.data.delegation.surface, 'task');
  assert.equal(adv.body.data.delegation.model, 'neon');
  assert.equal(adv.body.data.delegation.thinking, null);
  assert.equal(adv.body.data.delegation.budgetPct, 100);

  const named = await bridge.request('/v1/gemini-web/delegations', {
    method: 'POST',
    token,
    key: 'adv-u2-named',
    body: {
      kind: 'session-adviser',
      dataClass: 'public',
      surface: 'chat',
      model: 'carbon',
      prompt: 'Compare two public CRDT libraries for offline-first sync.',
      sessionId: 'ses_adv_02',
    },
  });
  assert.equal(named.status, 202);
  assert.deepEqual([named.body.data.delegation.surface, named.body.data.delegation.model, named.body.data.delegation.thinking], ['chat', 'carbon', 'high']);

  // ja-routine & task-media route on ultra1 Task Neon
  const ja = await bridge.request('/v1/gemini-web/delegations', {
    method: 'POST',
    token,
    key: 'ja-u2-1',
    body: {
      kind: 'ja-routine',
      dataClass: 'public',
      prompt: '公開記事の要点を自然な日本語で要約してください。',
      routineId: 'ja-public-digest',
    },
  });
  assert.equal(ja.status, 202);
  assert.equal(ja.body.data.delegation.accountId, 'ultra1');
  assert.equal(ja.body.data.delegation.surface, 'task');
  assert.equal(ja.body.data.delegation.model, 'neon');

  // Owner instant fallback pins to ultra1 Task Neon (<=100%), interactive priority
  const fb = await bridge.request('/v1/gemini-web/owner-fallback', {
    method: 'POST',
    token,
    key: 'fb-u1-1',
    body: {
      prompt: '公開プロダクトのオンボーディング案を3つ比較して。',
      threadUrl: 'https://gemini.google.com/u/1/app/1122334455667788',
    },
  });
  assert.equal(fb.status, 202);
  assert.equal(fb.body.data.fallback.accountId, 'ultra1');
  assert.equal(fb.body.data.fallback.priority, 'interactive');
  assert.equal(fb.body.data.fallback.kind, 'owner-fallback');
  assert.equal(fb.body.data.fallback.surface, 'task');
  assert.equal(fb.body.data.fallback.model, 'neon');
  assert.equal(fb.body.data.fallback.thinking, null);
  assert.equal(fb.body.data.fallback.budgetPct, 100);
  assert.equal(fb.body.data.fallback.unverified, true);
  assert.equal(fb.body.data.fallback.writebackAllowed, false);

  // Rejects ultra2 account override, bad thread URL, and confidential content on owner-fallback
  const badAcct = await bridge.request('/v1/gemini-web/owner-fallback', {
    method: 'POST',
    token,
    key: 'fb-bad-acct',
    body: { account: 'ultra2', prompt: 'Public brainstorming' },
  });
  assert.equal(badAcct.status, 400);
  assert.equal(badAcct.body.error.code, 'account_role_mismatch');

  const badThread = await bridge.request('/v1/gemini-web/owner-fallback', {
    method: 'POST',
    token,
    key: 'fb-bad-thread',
    body: { prompt: 'Public brainstorming', threadUrl: 'https://gemini.google.com/u/2/app/1122334455667788' },
  });
  assert.equal(badThread.status, 400);
  assert.equal(badThread.body.error.code, 'invalid_thread_url');

  const conf = await bridge.request('/v1/gemini-web/owner-fallback', {
    method: 'POST',
    token,
    key: 'fb-conf',
    body: { prompt: 'Summarize /Users/laa/Brain/Memory/decisions.md' },
  });
  assert.equal(conf.status, 422);
  assert.equal(conf.body.error.code, 'confidential_content_blocked');

  // Collect completed owner fallback job
  const fbJobId = fb.body.data.fallback.jobId;
  completeQueuedJob(queueDir, fbJobId, {
    account: 'ultra1',
    surface: 'chat',
    model: 'carbon',
    thinking: 'high',
    thread: 'https://gemini.google.com/u/1/app/1122334455667788',
    responseText: '結論: 3案の比較結果です。',
    outDir: join(dir, 'out-u1'),
  });
  const got = await bridge.request(`/v1/gemini-web/owner-fallback/${fbJobId}`, { token });
  assert.equal(got.status, 200);
  assert.equal(got.body.data.fallback.ready, true);
  assert.match(got.body.data.fallback.response, /結論/);

  // ultra1 100% pre-limit stops cleanly with 429 and autoFailover=false
  writeUsage(geminiStateDir, {
    ultra1: { plan: 'ULTRA', checkedAt: now, fiveHour: { usedPercent: 100, resetsAt: '2099-01-01T00:00:00Z' }, weekly: { usedPercent: 1 } },
    ultra2: { plan: 'ULTRA', checkedAt: now, fiveHour: { usedPercent: 0, resetsAt: '2099-01-01T00:00:00Z' }, weekly: { usedPercent: 0 } },
  });
  const limited = await bridge.request('/v1/gemini-web/owner-fallback', {
    method: 'POST',
    token,
    key: 'fb-limit',
    body: { prompt: 'Public brainstorming when ultra1 is full' },
  });
  assert.equal(limited.status, 429);
  assert.equal(limited.body.error.code, 'ultra_limit_reached');
  assert.equal(limited.body.error.details.autoFailover, false);
});

test('resolveActiveGeminiWebAccount defaults to ultra1 and only routes ultra2 when policy and priority both enable it', (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-gw-route-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const priorityFile = join(dir, 'account-priority.json');
  writeFileSync(priorityFile, JSON.stringify({
    google: { accounts: { ultra: null, ultra2: null }, preferred: 'ultra2' },
  }));
  const disabledPolicy = join(dir, 'policy-disabled.json');
  writeFileSync(disabledPolicy, JSON.stringify({
    schema: 'laa.web-gemini-dots-policy.v1',
    accountRouting: { ultra2Enabled: false, batchAccount: 'ultra1' },
  }));
  const enabledPolicy = join(dir, 'policy-enabled.json');
  writeFileSync(enabledPolicy, JSON.stringify({
    schema: 'laa.web-gemini-dots-policy.v1',
    accountRouting: { ultra2Enabled: true, batchAccount: 'ultra2' },
  }));

  const automatic = join(dir, 'policy-automatic.json');
  writeFileSync(automatic, JSON.stringify({ accountRouting: { ultra2Enabled: true, batchAccount: 'ultra1',
    fallbackAccount: 'ultra2', routingMode: 'primary_then_fallback_on_fresh_confirmed_exhaustion' } }));
  const env = { LAA_WEB_GEMINI_POLICY_FILE: automatic, LAA_ACCOUNT_PRIORITY_FILE: priorityFile };
  const at = new Date('2026-12-26T09:00:00Z');
  for (const [usedPercent, age, reset, expected] of [[99, 1, 2, 'ultra1'], [100, 1, 2, 'ultra2'],
    [100, 4000, 2, 'ultra1'], [100, 1, -1, 'ultra1']]) {
    writeFileSync(join(dir, 'usage.json'), JSON.stringify({ accounts: { ultra1: {
      checkedAt: new Date(+at - age * 1000), fiveHour: { usedPercent, resetsAt: new Date(+at + reset * 1000) },
    } } }));
    assert.equal(resolveActiveGeminiWebAccount(env, at, dir), expected);
  }
  // Policy disabled: ultra1 even when priority prefers ultra2.
  assert.equal(ultra2EnabledByPolicy({ LAA_WEB_GEMINI_POLICY_FILE: disabledPolicy }), false);
  assert.equal(resolveActiveGeminiWebAccount({ LAA_WEB_GEMINI_POLICY_FILE: disabledPolicy, LAA_ACCOUNT_PRIORITY_FILE: priorityFile }), 'ultra1');

  // Policy enabled but priority file absent: ultra1 default/fallback.
  assert.equal(ultra2EnabledByPolicy({ LAA_WEB_GEMINI_POLICY_FILE: enabledPolicy }), true);
  assert.equal(resolveActiveGeminiWebAccount({ LAA_WEB_GEMINI_POLICY_FILE: enabledPolicy, LAA_ACCOUNT_PRIORITY_FILE: join(dir, 'missing.json') }), 'ultra1');

  // Policy enabled and priority explicitly prefers ultra2: ultra2 opt-in.
  assert.equal(resolveActiveGeminiWebAccount({ LAA_WEB_GEMINI_POLICY_FILE: enabledPolicy, LAA_ACCOUNT_PRIORITY_FILE: priorityFile }), 'ultra2');

  // Missing policy file: ultra1 default.
  assert.equal(resolveActiveGeminiWebAccount({ LAA_WEB_GEMINI_POLICY_FILE: join(dir, 'missing-policy.json'), LAA_ACCOUNT_PRIORITY_FILE: priorityFile }), 'ultra1');
});
