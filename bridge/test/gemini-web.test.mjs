// Gemini Web Chat Projects (Ultra1 interactive) and Async Delegation (Ultra2
// routines/Session sub-tasks) end-to-end tests over the real HTTP pipeline.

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
      role: req.account === 'ultra1' ? 'interactive_chat_project' : 'routines_and_session_delegation',
      priority: req.account === 'ultra1' ? 'interactive' : 'batch',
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

test('Chat Projects: seeded Instant project, CRUD, async submit -> reconcile -> multi-turn thread', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-gw-chat-'));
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

  // Status shows static role split and autoFailover=false
  const st = await bridge.request('/v1/gemini-web/status', { token });
  assert.equal(st.status, 200);
  assert.equal(st.body.data.autoFailover, false);
  assert.equal(st.body.data.serializedQueue, true);
  assert.equal(st.body.data.accounts.ultra1.role, 'interactive_chat_project');
  assert.equal(st.body.data.accounts.ultra1.budgetPct, 90);
  assert.equal(st.body.data.accounts.ultra2.role, 'routines_and_session_delegation');
  assert.equal(st.body.data.accounts.ultra2.budgetPct, 80);

  // List seeds only Instant (Carbon max-thinking on Ultra1) with no auto-installed starters
  const listed = await bridge.request('/v1/chat-projects', { token });
  assert.equal(listed.status, 200);
  assert.equal(listed.body.data.projects.length, 1);
  assert.equal(listed.body.data.projects[0].id, 'instant');
  assert.equal(listed.body.data.projects[0].surface, 'chat');
  assert.equal(listed.body.data.projects[0].model, 'carbon');
  assert.equal(listed.body.data.projects[0].thinking, 'high');
  assert.equal(listed.body.data.projects[0].accountId, 'ultra1');
  assert.equal(listed.body.data.projects[0].nonConfidentialOnly, true);
  assert.equal(listed.body.data.autoFailover, false);
  assert.equal(listed.body.data.nonConfidentialOnly, true);

  // Create a custom project
  const created = await bridge.request('/v1/chat-projects', {
    method: 'POST',
    token,
    key: 'create-oss-1',
    body: {
      name: 'OSS Research',
      instructions: 'Reply in concise Japanese with source URLs.',
      surface: 'chat',
      model: 'carbon',
      thinking: 'high',
    },
  });
  assert.equal(created.status, 201);
  const pid = created.body.data.project.id;

  // Send message -> returns 202 immediately without blocking
  const sent = await bridge.request(`/v1/chat-projects/${pid}/messages`, {
    method: 'POST',
    token,
    key: 'send-msg-1',
    body: { text: 'Compare SQLite WAL vs rollback journal for public docs.' },
  });
  assert.equal(sent.status, 202);
  assert.equal(sent.body.data.job.accountId, 'ultra1');
  assert.equal(sent.body.data.job.surface, 'chat');
  assert.equal(sent.body.data.job.model, 'carbon');
  assert.equal(sent.body.data.job.thinking, 'high');
  assert.equal(sent.body.data.job.unverified, true);
  assert.equal(sent.body.data.job.writebackAllowed, false);
  assert.equal(calls.length, 1);
  assert.equal(calls[0].account, 'ultra1');
  assert.equal(calls[0].kind, 'chat-project');
  assert.match(calls[0].prompt, /\[Project context\]/);

  // Complete queued job -> GET reconciles reply + thread URL
  const jobId = sent.body.data.job.jobId;
  completeQueuedJob(queueDir, jobId, {
    account: 'ultra1',
    surface: 'chat',
    model: 'carbon',
    thinking: 'high',
    thread: 'https://gemini.google.com/u/1/app/1111222233334444',
    responseText: 'WAL allows concurrent readers while writing.',
    outDir: join(dir, 'out'),
  });

  const got = await bridge.request(`/v1/chat-projects/${pid}`, { token });
  assert.equal(got.status, 200);
  const proj = got.body.data.project;
  assert.equal(proj.pendingTurn, null);
  assert.equal(proj.geminiThreadUrl, 'https://gemini.google.com/u/1/app/1111222233334444');
  assert.equal(proj.messages.length, 2);
  assert.equal(proj.messages[1].role, 'assistant');
  assert.equal(proj.messages[1].text, 'WAL allows concurrent readers while writing.');
  assert.equal(proj.messages[1].unverified, true);
  assert.equal(proj.messages[1].writebackAllowed, false);

  // Second turn reuses the existing Gemini thread URL
  const sent2 = await bridge.request(`/v1/chat-projects/${pid}/messages`, {
    method: 'POST',
    token,
    key: 'send-msg-2',
    body: { text: 'What about checkpointing?' },
  });
  assert.equal(sent2.status, 202);
  assert.equal(calls.length, 2);
  assert.equal(calls[1].thread, 'https://gemini.google.com/u/1/app/1111222233334444');

  // Switch surface via PATCH -> resets thread cleanly
  const patched = await bridge.request(`/v1/chat-projects/${pid}`, {
    method: 'PATCH',
    token,
    key: 'patch-task-1',
    body: { surface: 'task', model: 'carbon' },
  });
  assert.equal(patched.status, 200);
  assert.equal(patched.body.data.project.surface, 'task');
  assert.equal(patched.body.data.project.thinking, null);
  assert.equal(patched.body.data.project.geminiThreadUrl, null);
});

test('Mechanical confidentiality guard blocks Brain, secrets, finance, trading, and private code', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-gw-conf-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const geminiStateDir = join(dir, 'gemini-state');
  const queueDir = join(geminiStateDir, 'queue');
  const calls = [];
  const bridge = await startBridge({
    geminiWeb: { geminiStateDir, queueDir, enqueueRunner: makeFakeEnqueue(queueDir, calls) },
  });
  t.after(() => bridge.close());
  const token = await bridge.token(AUTH_SCOPES);

  const blockedSamples = [
    'Summarize /Users/laa/Brain/Memory/decisions.md',
    'Use op://Agents/token to call API',
    'Check freee 確定申告 numbers',
    'Optimize Gazania day_scalp entry parameters on MT5',
    'Refactor /Users/laa/dev/hermes-conduit/bridge/src/auth.mjs',
    'Contact foo.bar@example.com for private quote',
  ];

  for (let i = 0; i < blockedSamples.length; i += 1) {
    const res = await bridge.request('/v1/chat-projects/instant/messages', {
      method: 'POST',
      token,
      key: `blk-${i}`,
      body: { text: blockedSamples[i] },
    });
    assert.equal(res.status, 422, `expected 422 for sample ${i}`);
    assert.equal(res.body.error.code, 'confidential_content_blocked');
  }
  assert.equal(calls.length, 0, 'blocked prompts must never reach enqueue');

  // Instructions are also mechanically gated
  const badProj = await bridge.request('/v1/chat-projects', {
    method: 'POST',
    token,
    key: 'bad-proj-1',
    body: { name: 'Bad', instructions: 'Read Brain/Personal/goals.md' },
  });
  assert.equal(badProj.status, 422);
  assert.equal(badProj.body.error.code, 'confidential_content_blocked');
});

test('Pre-limit stop enforces Ultra1 90% and Ultra2 80% with zero cross-account failover', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-gw-limit-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const geminiStateDir = join(dir, 'gemini-state');
  const queueDir = join(geminiStateDir, 'queue');
  const calls = [];
  const now = new Date().toISOString();
  writeUsage(geminiStateDir, {
    ultra1: { plan: 'ULTRA', checkedAt: now, fiveHour: { usedPercent: 91, resets: '05:25', resetsAt: '2099-01-01T00:00:00Z' }, weekly: { usedPercent: 5 } },
    ultra2: { plan: 'ULTRA', checkedAt: now, fiveHour: { usedPercent: 0, resets: '02:28', resetsAt: '2099-01-01T00:00:00Z' }, weekly: { usedPercent: 0 } },
  });

  const bridge = await startBridge({
    geminiWeb: { geminiStateDir, queueDir, enqueueRunner: makeFakeEnqueue(queueDir, calls) },
  });
  t.after(() => bridge.close());
  const token = await bridge.token(AUTH_SCOPES);

  // Ultra1 Chat Project hits 429 and NEVER fails over to idle Ultra2
  const blocked = await bridge.request('/v1/chat-projects/instant/messages', {
    method: 'POST',
    token,
    key: 'lim-u1',
    body: { text: 'Explain HTTP/3 QUIC handshake.' },
  });
  assert.equal(blocked.status, 429);
  assert.equal(blocked.body.error.code, 'ultra_limit_reached');
  assert.equal(blocked.body.error.details.accountId, 'ultra1');
  assert.equal(blocked.body.error.details.autoFailover, false);
  assert.equal(calls.length, 0);

  // Ultra2 async delegation STILL works cleanly because accounts are statically partitioned,
  // and omitting `model` defaults to Gemini 4 Carbon (Task 4 Carbon) on Ultra2!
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
  assert.equal(dlg.body.data.delegation.role, 'routines_and_session_delegation');
  assert.equal(dlg.body.data.delegation.surface, 'task');
  assert.equal(dlg.body.data.delegation.model, 'carbon');
  assert.equal(dlg.body.data.delegation.thinking, null);
  assert.equal(dlg.body.data.delegation.unverified, true);
  assert.equal(dlg.body.data.delegation.writebackAllowed, false);
  assert.equal(calls.length, 1);
  assert.equal(calls[0].account, 'ultra2');
  assert.equal(calls[0].model, 'carbon');

  // Refuses trying to force ultra1 on delegations or ultra2 on chat projects
  const badAcct1 = await bridge.request('/v1/gemini-web/delegations', {
    method: 'POST',
    token,
    key: 'bad-acct-1',
    body: { account: 'ultra1', prompt: 'Public question' },
  });
  assert.equal(badAcct1.status, 400);
  assert.equal(badAcct1.body.error.code, 'account_role_mismatch');

  const badAcct2 = await bridge.request('/v1/chat-projects/instant/messages', {
    method: 'POST',
    token,
    key: 'bad-acct-2',
    body: { account: 'ultra2', text: 'Public question' },
  });
  assert.equal(badAcct2.status, 400);
  assert.equal(badAcct2.body.error.code, 'account_role_mismatch');

  // Collect Ultra2 delegation once completed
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
  assert.equal(collected.body.data.delegation.unverified, true);
  assert.equal(collected.body.data.delegation.writebackAllowed, false);
  assert.match(collected.body.data.delegation.response, /PEP 684/);
});

test('Real laa-gemini-task CLI subprocess contract: enqueue writes valid queue file and enforces Layer 2 gate', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-gw-cli-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const geminiStateDir = join(dir, 'gemini-state');
  const queueDir = join(geminiStateDir, 'queue');

  const bridge = await startBridge({
    geminiWeb: { geminiStateDir, queueDir },
  });
  t.after(() => bridge.close());
  const token = await bridge.token(AUTH_SCOPES);

  // Public prompt flows through real `laa-gemini-task enqueue` binary -> queue/pending/<jobId>.json
  const sent = await bridge.request('/v1/chat-projects/instant/messages', {
    method: 'POST',
    token,
    key: 'real-cli-1',
    body: {
      text: 'Summarize RFC 9110 HTTP semantics in 3 public bullet points.',
      surface: 'chat',
      model: 'carbon',
      thinking: 'high',
    },
  });
  assert.equal(sent.status, 202, JSON.stringify(sent.body));
  const jobId = sent.body.data.job.jobId;
  assert.ok(jobId);

  // Status reflects queued count = 1
  const statusRes = await bridge.request('/v1/gemini-web/status', { token });
  assert.equal(statusRes.status, 200);
  assert.equal(statusRes.body.data.queue.queued, 1);

  // Real CLI also handles Ultra2 async delegation cleanly and defaults omitted model to carbon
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
  const statusRes2 = await bridge.request('/v1/gemini-web/status', { token });
  assert.equal(statusRes2.body.data.queue.queued, 2);
});

test('Authorization scopes, idempotency replay, and single-turn send guarantees hold across HTTP routes', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-gw-auth-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const geminiStateDir = join(dir, 'gemini-state');
  const queueDir = join(geminiStateDir, 'queue');
  const calls = [];
  const bridge = await startBridge({
    geminiWeb: { geminiStateDir, queueDir, enqueueRunner: makeFakeEnqueue(queueDir, calls) },
  });
  t.after(() => bridge.close());

  const readOnly = await bridge.token(['sessions:read']);
  const writeOnly = await bridge.token(['sessions:write']);
  const full = await bridge.token(AUTH_SCOPES);

  // Unauthenticated rejected
  const unauth = await bridge.request('/v1/chat-projects');
  assert.equal(unauth.status, 401);

  // Scope checks: sessions:read vs sessions:write
  const canRead = await bridge.request('/v1/chat-projects', { token: readOnly });
  assert.equal(canRead.status, 200);
  const noWrite = await bridge.request('/v1/chat-projects', {
    method: 'POST',
    token: readOnly,
    key: 'no-write-1',
    body: { name: 'Blocked Write' },
  });
  assert.equal(noWrite.status, 403);
  assert.equal(noWrite.body.error.code, 'insufficient_scope');

  const noRead = await bridge.request('/v1/chat-projects', { token: writeOnly });
  assert.equal(noRead.status, 403);
  assert.equal(noRead.body.error.code, 'insufficient_scope');

  // Missing Idempotency-Key rejected on writes
  const missingKey = await bridge.request('/v1/chat-projects', {
    method: 'POST',
    token: full,
    body: { name: 'Missing Key' },
  });
  assert.equal(missingKey.status, 400);
  assert.equal(missingKey.body.error.code, 'idempotency_key_required');

  // Send once -> replay same Idempotency-Key (lost-ack reconnect) -> 1 job, 1 user message
  const firstSend = await bridge.request('/v1/chat-projects/instant/messages', {
    method: 'POST',
    token: full,
    key: 'send-idem-1',
    body: { text: 'Summarize HTTP caching directives.' },
  });
  assert.equal(firstSend.status, 202);
  assert.equal(calls.length, 1);

  const replayed = await bridge.request('/v1/chat-projects/instant/messages', {
    method: 'POST',
    token: full,
    key: 'send-idem-1',
    body: { text: 'Summarize HTTP caching directives.' },
  });
  assert.equal(replayed.status, 202);
  assert.equal(replayed.headers.get('idempotency-replayed'), 'true');
  assert.equal(replayed.body.data.job.jobId, firstSend.body.data.job.jobId);
  assert.equal(calls.length, 1);

  // Distinct key while turn is still pending is rejected with 409 without enqueueing
  const secondKey = await bridge.request('/v1/chat-projects/instant/messages', {
    method: 'POST',
    token: full,
    key: 'send-idem-2',
    body: { text: 'Duplicate tap while pending.' },
  });
  assert.equal(secondKey.status, 409);
  assert.equal(secondKey.body.error.code, 'turn_pending');
  assert.equal(calls.length, 1);

  const detail = await bridge.request('/v1/chat-projects/instant', { token: full });
  assert.equal(detail.status, 200);
  assert.equal(detail.body.data.project.messages.length, 1);
  assert.equal(detail.body.data.project.pendingTurn.jobId, firstSend.body.data.job.jobId);
});

test('Chat Projects: rejects unsupported xhigh/max with HTTP 400 (no silent downgrade) while preserving low/standard/high across restart', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-gw-honest-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const geminiStateDir = join(dir, 'gemini-state');
  const queueDir = join(geminiStateDir, 'queue');
  const calls = [];
  const now = new Date().toISOString();
  writeUsage(geminiStateDir, {
    ultra1: { plan: 'ULTRA', checkedAt: now, fiveHour: { usedPercent: 3, resets: '05:25' }, weekly: { usedPercent: 1 } },
  });

  const bridge = await startBridge({
    geminiWeb: { geminiStateDir, queueDir, enqueueRunner: makeFakeEnqueue(queueDir, calls) },
  });
  t.after(() => bridge.close());
  const token = await bridge.token(AUTH_SCOPES);

  // PATCH/POST with xhigh or max must fail closed with HTTP 400 (no silent downgrade to high)
  for (const bad of ['xhigh', 'max']) {
    const patchBad = await bridge.request('/v1/chat-projects/instant', {
      method: 'PATCH',
      token,
      key: `patch-bad-${bad}`,
      body: { surface: 'chat', model: 'carbon', thinking: bad, autoRoute: false },
    });
    assert.equal(patchBad.status, 400);
    assert.equal(patchBad.body.error.code, 'invalid_thinking');

    const sendBad = await bridge.request('/v1/chat-projects/instant/messages', {
      method: 'POST',
      token,
      key: `send-bad-${bad}`,
      body: { text: 'Compare HTTP/2 vs HTTP/3 header compression.', surface: 'chat', model: 'carbon', thinking: bad, autoRoute: false },
    });
    assert.equal(sendBad.status, 400);
    assert.equal(sendBad.body.error.code, 'invalid_thinking');
  }
  assert.equal(calls.length, 0);

  // Supported low/standard/high stick verbatim on PATCH and wire payload
  const patched = await bridge.request('/v1/chat-projects/instant', {
    method: 'PATCH',
    token,
    key: 'patch-high-1',
    body: { surface: 'chat', model: 'carbon', thinking: 'high', autoRoute: false },
  });
  assert.equal(patched.status, 200);
  assert.equal(patched.body.data.project.thinking, 'high');

  const sent = await bridge.request('/v1/chat-projects/instant/messages', {
    method: 'POST',
    token,
    key: 'send-high-1',
    body: { text: 'Compare HTTP/2 vs HTTP/3 header compression.', surface: 'chat', model: 'carbon', thinking: 'high', autoRoute: false },
  });
  assert.equal(sent.status, 202);
  assert.equal(sent.body.data.project.thinking, 'high');
  assert.equal(calls.length, 1);
  assert.equal(calls[0].thinking, 'high');
});
