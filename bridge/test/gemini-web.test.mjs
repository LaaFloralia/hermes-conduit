// Gemini Web status, Async Delegation (Ultra2 routines/Session sub-tasks), and
// Chat Projects retirement (/v1/chat-projects -> 404) HTTP tests.

import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { startBridge } from './helpers.mjs';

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

test('Chat Projects routes are completely retired (404) while Gemini Web status and Ultra2 delegations remain intact', async (t) => {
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

  // Status shows static role split and autoFailover=false.
  const st = await bridge.request('/v1/gemini-web/status', { token });
  assert.equal(st.status, 200);
  assert.equal(st.body.data.autoFailover, false);
  assert.equal(st.body.data.serializedQueue, true);
  assert.equal(st.body.data.accounts.ultra2.role, 'routines_and_session_delegation');
  assert.equal(st.body.data.accounts.ultra2.budgetPct, 80);

  // Ultra2 async delegation still works cleanly and defaults omitted model to carbon.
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
  assert.equal(dlg.body.data.delegation.accountId, 'ultra2');
  assert.equal(dlg.body.data.delegation.model, 'carbon');
  assert.equal(dlg.body.data.delegation.thinking, null);
  assert.equal(dlg.body.data.delegation.unverified, true);
  assert.equal(dlg.body.data.delegation.writebackAllowed, false);
  assert.equal(calls.length, 1);

  const jobId = dlg.body.data.delegation.jobId;
  completeQueuedJob(queueDir, jobId, {
    account: 'ultra2',
    surface: 'task',
    model: 'carbon',
    thinking: null,
    thread: 'https://gemini.google.com/u/2/app/aaaa1111bbbb2222',
    responseText: 'Python 3.12 introduces PEP 684 per-interpreter GIL.',
    outDir: join(dir, 'out-u2'),
  });
  const collected = await bridge.request(`/v1/gemini-web/delegations/${jobId}`, { token });
  assert.equal(collected.status, 200);
  assert.equal(collected.body.data.delegation.ready, true);
  assert.match(collected.body.data.delegation.response, /PEP 684/);
});

test('Ultra2 delegations enforce confidentiality guard, 80% pre-limit stop, account pinning, auth, and idempotency', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-gw-guard-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const geminiStateDir = join(dir, 'gemini-state');
  const queueDir = join(geminiStateDir, 'queue');
  const calls = [];
  const now = new Date().toISOString();
  writeUsage(geminiStateDir, {
    ultra1: { plan: 'ULTRA', checkedAt: now, fiveHour: { usedPercent: 0, resetsAt: '2099-01-01T00:00:00Z' }, weekly: { usedPercent: 0 } },
    ultra2: { plan: 'ULTRA', checkedAt: now, fiveHour: { usedPercent: 85, resetsAt: '2099-01-01T00:00:00Z' }, weekly: { usedPercent: 0 } },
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

  // Refuses ultra1 override and stops at Ultra2 80% pre-limit without failover
  const badAcct = await bridge.request('/v1/gemini-web/delegations', {
    method: 'POST', token: full, key: 'bad-u1', body: { account: 'ultra1', prompt: 'Public question' },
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
    ultra2: { plan: 'ULTRA', checkedAt: now, fiveHour: { usedPercent: 10, resetsAt: '2099-01-01T00:00:00Z' }, weekly: { usedPercent: 5 } },
  });
  const first = await bridge.request('/v1/gemini-web/delegations', {
    method: 'POST', token: full, key: 'idem-1', body: { prompt: 'Summarize HTTP caching directives.' },
  });
  assert.equal(first.status, 202);
  const replay = await bridge.request('/v1/gemini-web/delegations', {
    method: 'POST', token: full, key: 'idem-1', body: { prompt: 'Summarize HTTP caching directives.' },
  });
  assert.equal(replay.status, 202);
  assert.equal(replay.headers.get('idempotency-replayed'), 'true');
  assert.equal(replay.body.data.delegation.jobId, first.body.data.delegation.jobId);
  assert.equal(calls.length, 1);
});

test('Real laa-gemini-task CLI subprocess contract handles Ultra2 delegation', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-gw-cli-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const geminiStateDir = join(dir, 'gemini-state');
  const queueDir = join(geminiStateDir, 'queue');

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
  assert.equal(dlg.body.data.delegation.accountId, 'ultra2');
  assert.equal(dlg.body.data.delegation.model, 'carbon');
  assert.equal(dlg.body.data.delegation.thinking, null);
  const statusRes = await bridge.request('/v1/gemini-web/status', { token });
  assert.equal(statusRes.status, 200);
  assert.equal(statusRes.body.data.queue.queued, 1);
});
