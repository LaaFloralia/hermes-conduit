// Isolated regressions for retiring unsolicited v1 Chat Project starters:
// - Fresh and legacy stores never auto-install starter records.
// - Reversible server-side active projection excludes only provably untouched
//   v1 starter records while preserving original JSON data and a recovery path.
// - Unknown, edited, renamed, same-name, manually created, and used records
//   remain active and reconcilable.
// - Consistent active visibility applies across list, detail, reconciliation,
//   stale mutations/sends, restarts, concurrency, idempotency, and auth.

import assert from 'node:assert/strict';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { createGeminiWebService } from '../src/gemini-web/service.mjs';
import { startBridge } from './helpers.mjs';

const AUTH_SCOPES = ['sessions:read', 'sessions:write'];

const V1_TEMPLATES = [
  {
    id: 'starter_technology',
    name: '技術リサーチ',
    instructions: '調べたい技術の用途と制約を整理し、公式仕様・リリースノート・論文を優先して調べてください。結論、対応バージョン、制約、試すべき最小例の順に日本語でまとめ、参照先のURLと日付を添えてください。未検証の点は明示してください。',
    surface: 'chat',
    model: 'carbon',
    thinking: 'high',
  },
  {
    id: 'starter_market',
    name: '競合・市場分析',
    instructions: '対象市場・地域・期間を明確にして、各社の公式発表や公的統計を調べてください。主な競合の顧客層、価格、強み、弱みを同じ軸で比較し、出典と基準日を添えてください。事実と仮説を分け、次に検証できる差別化案を提案してください。',
    surface: 'chat',
    model: 'carbon',
    thinking: 'high',
  },
  {
    id: 'starter_writing',
    name: '企画と文章',
    instructions: '読者と伝えたいことを整理し、切り口が異なる案を三つ、短い見出しと狙いで示してください。選んだ案は具体例を使った自然な日本語に仕上げ、根拠のない数字や誇張を避けてください。書き直しでは原文の意味と語り口を守ってください。',
    surface: 'chat',
    model: 'neon',
    thinking: 'standard',
  },
  {
    id: 'starter_sandbox',
    name: 'Debian 実験室',
    instructions: '公開サンプルまたは合成データだけで、隔離した Debian VM 内に最小の再現環境を作ってください。外部サービスへの書き込み、認証、課金は行わず、環境とバージョン、実行コマンド、期待値と実測値、再現手順を日本語で報告してください。未実行の手順は結果と区別してください。',
    surface: 'task',
    model: 'carbon',
    thinking: null,
  },
];

function makeInstant(ts = '2026-06-10T01:00:00.000Z', updatedAt = '2026-06-10T02:00:00.000Z') {
  return {
    id: 'instant',
    name: 'Instant',
    instructions: '',
    surface: 'chat',
    model: 'carbon',
    thinking: 'high',
    accountId: 'ultra1',
    nonConfidentialOnly: true,
    geminiThreadUrl: null,
    createdAt: ts,
    updatedAt,
    messages: [],
    pendingTurn: null,
  };
}

function makeUntouchedStarter(tpl, ts = '2026-06-15T10:00:00.000Z', overrides = {}) {
  return {
    id: tpl.id,
    name: tpl.name,
    instructions: tpl.instructions,
    surface: tpl.surface,
    model: tpl.model,
    thinking: tpl.thinking,
    autoRoute: false,
    accountId: 'ultra1',
    nonConfidentialOnly: true,
    geminiThreadUrl: null,
    createdAt: ts,
    updatedAt: ts,
    messages: [],
    pendingTurn: null,
    ...overrides,
  };
}

function makeFakeEnqueue(queueDir, recordedCalls, { delayMs = 0 } = {}) {
  return async (req) => {
    recordedCalls.push(req);
    if (delayMs > 0) await new Promise((resolve) => setTimeout(resolve, delayMs));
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

function completeQueuedJob(queueDir, jobId, {
  account = 'ultra1',
  surface = 'chat',
  model = 'carbon',
  thinking = 'high',
  thread = 'https://gemini.google.com/u/1/app/1111222233334444',
  responseText = 'Synthetic reconciled reply.',
  outDir,
}) {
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

test('fresh store returns only Instant across repeated, concurrent reads and restart without creating state or starters', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-starters-fresh-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const geminiStateDir = join(dir, 'gemini-state');
  const queueDir = join(geminiStateDir, 'queue');
  const calls = [];

  const bridge = await startBridge({
    geminiWeb: { geminiStateDir, queueDir, enqueueRunner: makeFakeEnqueue(queueDir, calls) },
  });
  t.after(() => bridge.close());
  const token = await bridge.token(AUTH_SCOPES);
  const stateFile = join(bridge.stateDir, 'chat-projects.json');

  // Repeated and concurrent reads never install starters or write chat-projects.json
  const concurrent = await Promise.all([
    bridge.request('/v1/chat-projects', { token }),
    bridge.request('/v1/chat-projects', { token }),
    bridge.request('/v1/chat-projects/instant', { token }),
  ]);
  assert.equal(concurrent[0].status, 200);
  assert.equal(concurrent[1].status, 200);
  assert.equal(concurrent[2].status, 200);
  assert.deepEqual(concurrent[0].body.data.projects.map((p) => p.id), ['instant']);
  assert.deepEqual(concurrent[1].body.data.projects.map((p) => p.id), ['instant']);
  assert.equal(concurrent[2].body.data.project.id, 'instant');
  assert.equal(existsSync(stateFile), false, 'fresh read must not create chat-projects.json');

  // Restart keeps only Instant
  await bridge.restart();
  const afterRestart = await bridge.request('/v1/chat-projects', { token });
  assert.equal(afterRestart.status, 200);
  assert.deepEqual(afterRestart.body.data.projects.map((p) => p.id), ['instant']);
  assert.equal(existsSync(stateFile), false);

  // Explicit user creation with a former starter name works without adding any starter_* rows
  const created = await bridge.request('/v1/chat-projects', {
    method: 'POST',
    token,
    key: 'fresh-create-1',
    body: { name: '技術リサーチ', instructions: 'User-owned research brief.' },
  });
  assert.equal(created.status, 201);
  assert.match(created.body.data.project.id, /^cp_/);
  const savedDoc = JSON.parse(readFileSync(stateFile, 'utf8'));
  assert.equal(savedDoc.starterVersion, undefined);
  assert.deepEqual(savedDoc.projects.map((p) => p.id), ['instant', created.body.data.project.id]);
});

test('pre-v1 legacy store (missing or zero starterVersion) never installs starters and keeps bytes and mtime stable', async (t) => {
  for (const variant of [{ label: 'missing', extra: {} }, { label: 'zero', extra: { starterVersion: 0 } }]) {
    const dir = mkdtempSync(join(tmpdir(), `laa-starters-legacy-${variant.label}-`));
    t.after(() => rmSync(dir, { recursive: true, force: true }));
    const geminiStateDir = join(dir, 'gemini-state');
    const queueDir = join(geminiStateDir, 'queue');
    const calls = [];

    const bridge = await startBridge({
      geminiWeb: { geminiStateDir, queueDir, enqueueRunner: makeFakeEnqueue(queueDir, calls) },
    });
    t.after(() => bridge.close());
    const token = await bridge.token(AUTH_SCOPES);
    const stateFile = join(bridge.stateDir, 'chat-projects.json');

    const legacyDoc = {
      schema: 1,
      ...variant.extra,
      projects: [
        makeInstant(),
        {
          id: 'cp_legacy0001',
          name: '技術リサーチ',
          instructions: 'Manual pre-v1 project.',
          surface: 'chat',
          model: 'carbon',
          thinking: 'high',
          autoRoute: false,
          accountId: 'ultra1',
          nonConfidentialOnly: true,
          geminiThreadUrl: null,
          createdAt: '2026-05-01T00:00:00.000Z',
          updatedAt: '2026-05-01T00:00:00.000Z',
          messages: [],
          pendingTurn: null,
        },
      ],
    };
    const rawBefore = `${JSON.stringify(legacyDoc, null, 2)}\n`;
    writeFileSync(stateFile, rawBefore, 'utf8');
    const mtimeBefore = statSync(stateFile).mtimeMs;

    const results = await Promise.all([
      bridge.request('/v1/chat-projects', { token }),
      bridge.request('/v1/chat-projects/cp_legacy0001', { token }),
      bridge.request('/v1/chat-projects', { token }),
    ]);
    assert.equal(results[0].status, 200);
    assert.deepEqual(results[0].body.data.projects.map((p) => p.id), ['instant', 'cp_legacy0001']);
    assert.equal(results[1].status, 200);
    assert.equal(results[1].body.data.project.name, '技術リサーチ');
    assert.equal(readFileSync(stateFile, 'utf8'), rawBefore);
    assert.equal(statSync(stateFile).mtimeMs, mtimeBefore);

    await bridge.restart();
    const afterRestart = await bridge.request('/v1/chat-projects', { token });
    assert.equal(afterRestart.status, 200);
    assert.deepEqual(afterRestart.body.data.projects.map((p) => p.id), ['instant', 'cp_legacy0001']);
    assert.equal(readFileSync(stateFile, 'utf8'), rawBefore);
    assert.equal(statSync(stateFile).mtimeMs, mtimeBefore);
  }
});

test('v1 untouched starters are retired reversibly across all endpoints without touching source JSON or hard-coding timestamps', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-starters-v1-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const geminiStateDir = join(dir, 'gemini-state');
  const queueDir = join(geminiStateDir, 'queue');
  const calls = [];
  const decideCalls = [];

  const bridge = await startBridge({
    geminiWeb: {
      geminiStateDir,
      queueDir,
      enqueueRunner: makeFakeEnqueue(queueDir, calls),
      decide: async (req) => { decideCalls.push(req); return null; },
    },
  });
  t.after(() => bridge.close());
  const token = await bridge.token(AUTH_SCOPES);
  const stateFile = join(bridge.stateDir, 'chat-projects.json');

  // Use synthetic timestamps different from production to verify timestamps are not hard-coded.
  const syntheticTs = '2026-07-04T09:15:30.250Z';
  const originalStarters = V1_TEMPLATES.map((tpl) => makeUntouchedStarter(tpl, syntheticTs));
  const v1Doc = {
    schema: 1,
    starterVersion: 1,
    projects: [makeInstant(), ...originalStarters],
  };
  const rawBefore = `${JSON.stringify(v1Doc, null, 2)}\n`;
  writeFileSync(stateFile, rawBefore, 'utf8');
  const mtimeBefore = statSync(stateFile).mtimeMs;

  // Concurrent and repeated reads hide all 4 untouched starters while keeping Instant and file mtime stable
  const [listed, listed2, instantDetail] = await Promise.all([
    bridge.request('/v1/chat-projects', { token }),
    bridge.request('/v1/chat-projects', { token }),
    bridge.request('/v1/chat-projects/instant', { token }),
  ]);
  assert.equal(listed.status, 200);
  assert.equal(listed2.status, 200);
  assert.equal(instantDetail.status, 200);
  assert.deepEqual(listed.body.data.projects.map((p) => p.id), ['instant']);
  assert.deepEqual(listed2.body.data.projects.map((p) => p.id), ['instant']);
  assert.equal(instantDetail.body.data.project.id, 'instant');
  assert.equal(readFileSync(stateFile, 'utf8'), rawBefore);
  assert.equal(statSync(stateFile).mtimeMs, mtimeBefore);

  // Stale detail, patch, delete, reset-thread, dismiss-pending, and send all return 404
  // without enqueueing, classifying, mutating state, or reintroducing retired records.
  for (const tpl of V1_TEMPLATES) {
    const getRes = await bridge.request(`/v1/chat-projects/${tpl.id}`, { token });
    assert.equal(getRes.status, 404, `GET ${tpl.id} must 404`);

    const patchRes = await bridge.request(`/v1/chat-projects/${tpl.id}`, {
      method: 'PATCH',
      token,
      key: `stale-patch-${tpl.id}`,
      body: { name: 'Revived Attempt' },
    });
    assert.equal(patchRes.status, 404, `PATCH ${tpl.id} must 404`);

    const delRes = await bridge.request(`/v1/chat-projects/${tpl.id}`, {
      method: 'DELETE',
      token,
      key: `stale-del-${tpl.id}`,
    });
    assert.equal(delRes.status, 404, `DELETE ${tpl.id} must 404`);

    const resetRes = await bridge.request(`/v1/chat-projects/${tpl.id}/reset-thread`, {
      method: 'POST',
      token,
      key: `stale-reset-${tpl.id}`,
      body: { clearMessages: true },
    });
    assert.equal(resetRes.status, 404, `reset-thread ${tpl.id} must 404`);

    const dismissRes = await bridge.request(`/v1/chat-projects/${tpl.id}/dismiss-pending`, {
      method: 'POST',
      token,
      key: `stale-dismiss-${tpl.id}`,
    });
    assert.equal(dismissRes.status, 404, `dismiss-pending ${tpl.id} must 404`);

    const sendRes = await bridge.request(`/v1/chat-projects/${tpl.id}/messages`, {
      method: 'POST',
      token,
      key: `stale-send-${tpl.id}`,
      body: { text: 'Should never enqueue onto a retired starter.' },
    });
    assert.equal(sendRes.status, 404, `send ${tpl.id} must 404`);
  }

  assert.equal(calls.length, 0);
  assert.equal(decideCalls.length, 0);
  assert.equal(readFileSync(stateFile, 'utf8'), rawBefore);
  assert.equal(statSync(stateFile).mtimeMs, mtimeBefore);

  // Restart preserves stability
  await bridge.restart();
  const afterRestart = await bridge.request('/v1/chat-projects', { token });
  assert.equal(afterRestart.status, 200);
  assert.deepEqual(afterRestart.body.data.projects.map((p) => p.id), ['instant']);
  assert.equal(readFileSync(stateFile, 'utf8'), rawBefore);
  assert.equal(statSync(stateFile).mtimeMs, mtimeBefore);

  // Active mutations (create same-name project, send, reconcile, update, delete) preserve all 4
  // retired source records verbatim in chat-projects.json and never leak them in responses.
  const manualSameName = await bridge.request('/v1/chat-projects', {
    method: 'POST',
    token,
    key: 'manual-same-name-1',
    body: {
      name: V1_TEMPLATES[0].name,
      instructions: V1_TEMPLATES[0].instructions,
      surface: V1_TEMPLATES[0].surface,
      model: V1_TEMPLATES[0].model,
      thinking: V1_TEMPLATES[0].thinking,
    },
  });
  assert.equal(manualSameName.status, 201);
  const manualId = manualSameName.body.data.project.id;
  assert.match(manualId, /^cp_/);

  const listWithManual = await bridge.request('/v1/chat-projects', { token });
  assert.deepEqual(listWithManual.body.data.projects.map((p) => p.id), ['instant', manualId]);

  const sent = await bridge.request(`/v1/chat-projects/${manualId}/messages`, {
    method: 'POST',
    token,
    key: 'manual-send-1',
    body: { text: 'Compare public RFCs.' },
  });
  assert.equal(sent.status, 202);
  completeQueuedJob(queueDir, sent.body.data.job.jobId, {
    outDir: join(dir, 'out'),
    responseText: 'RFC summary.',
  });
  const reconciled = await bridge.request(`/v1/chat-projects/${manualId}`, { token });
  assert.equal(reconciled.status, 200);
  assert.equal(reconciled.body.data.project.messages.length, 2);

  // Active reset-thread and dismiss-pending (after a failed job) work and preserve retired records
  const resetActive = await bridge.request(`/v1/chat-projects/${manualId}/reset-thread`, {
    method: 'POST',
    token,
    key: 'manual-reset-1',
    body: { clearMessages: true },
  });
  assert.equal(resetActive.status, 200);
  assert.equal(resetActive.body.data.project.geminiThreadUrl, null);
  assert.equal(resetActive.body.data.project.messages.length, 0);

  const sentFail = await bridge.request(`/v1/chat-projects/${manualId}/messages`, {
    method: 'POST',
    token,
    key: 'manual-send-fail-1',
    body: { text: 'Draft that will fail and be dismissed.' },
  });
  assert.equal(sentFail.status, 202);
  const failJobId = sentFail.body.data.job.jobId;
  mkdirSync(join(queueDir, 'done'), { recursive: true });
  try { rmSync(join(queueDir, 'pending', `${failJobId}.json`), { force: true }); } catch { /* ignore */ }
  writeFileSync(join(queueDir, 'done', `${failJobId}.json`), JSON.stringify({
    jobId: failJobId,
    account: 'ultra1',
    surface: 'chat',
    model: 'carbon',
    thinking: 'high',
    finishedAt: new Date().toISOString(),
    rc: 1,
    result: { ok: false, error: 'transient_error', message: 'Synthetic failure' },
  }));
  const failedState = await bridge.request(`/v1/chat-projects/${manualId}`, { token });
  assert.equal(failedState.status, 200);
  assert.equal(failedState.body.data.project.pendingTurn.status, 'failed');

  const dismissed = await bridge.request(`/v1/chat-projects/${manualId}/dismiss-pending`, {
    method: 'POST',
    token,
    key: 'manual-dismiss-1',
  });
  assert.equal(dismissed.status, 200);
  assert.equal(dismissed.body.data.draftText, 'Draft that will fail and be dismissed.');
  assert.equal(dismissed.body.data.project.pendingTurn, null);
  assert.equal(dismissed.body.data.project.messages.length, 0);

  const delManual = await bridge.request(`/v1/chat-projects/${manualId}`, {
    method: 'DELETE',
    token,
    key: 'manual-del-1',
  });
  assert.equal(delManual.status, 200);

  // Verify the 4 original untouched starter records are STILL intact verbatim on disk
  const persisted = JSON.parse(readFileSync(stateFile, 'utf8'));
  assert.equal(persisted.starterVersion, 1);
  const preservedStarters = persisted.projects.filter((p) => p.id.startsWith('starter_'));
  assert.deepEqual(preservedStarters, originalStarters);
});

test('mixed and modified fixture preserves every altered, same-name, unknown, used, or pending record while retiring only exact untouched templates', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-starters-mixed-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const queueDir = join(dir, 'queue');
  const calls = [];
  const baseTs = '2026-08-01T08:00:00.000Z';

  // Build isolated sub-cases so every single preservation invariant is verified individually
  // for all recognized starter IDs, plus a combined mixed store.
  const mustStayActiveCases = [
    ['renamed starter_technology', makeUntouchedStarter(V1_TEMPLATES[0], baseTs, { name: '技術リサーチ (カスタム)' })],
    ['trailing-space name starter_technology', makeUntouchedStarter(V1_TEMPLATES[0], baseTs, { name: '技術リサーチ ' })],
    ['edited instructions starter_market', makeUntouchedStarter(V1_TEMPLATES[1], baseTs, { instructions: `${V1_TEMPLATES[1].instructions}。` })],
    ['changed surface starter_writing', makeUntouchedStarter(V1_TEMPLATES[2], baseTs, { surface: 'task', thinking: null })],
    ['changed model starter_writing', makeUntouchedStarter(V1_TEMPLATES[2], baseTs, { model: 'carbon' })],
    ['changed thinking starter_technology', makeUntouchedStarter(V1_TEMPLATES[0], baseTs, { thinking: 'standard' })],
    ['autoRoute enabled starter_market', makeUntouchedStarter(V1_TEMPLATES[1], baseTs, { autoRoute: true })],
    ['updatedAt differs from createdAt starter_sandbox', makeUntouchedStarter(V1_TEMPLATES[3], baseTs, { updatedAt: '2026-08-01T08:00:01.000Z' })],
    ['non-empty messages starter_technology', makeUntouchedStarter(V1_TEMPLATES[0], baseTs, {
      messages: [{ id: 'msg_001', role: 'user', text: 'Public note', createdAt: baseTs }],
    })],
    ['existing threadUrl starter_market', makeUntouchedStarter(V1_TEMPLATES[1], baseTs, {
      geminiThreadUrl: 'https://gemini.google.com/u/1/app/1234567890abcdef',
    })],
    ['active pendingTurn starter_writing', makeUntouchedStarter(V1_TEMPLATES[2], baseTs, {
      pendingTurn: {
        turnId: 'turn_pending001',
        jobId: 'job_pending001',
        userMessageId: 'msg_u1',
        status: 'queued',
        surface: 'chat',
        model: 'neon',
        thinking: 'standard',
        accountId: 'ultra1',
        threadUrl: null,
        createdAt: baseTs,
        updatedAt: baseTs,
        error: null,
        message: null,
        resetsAt: null,
      },
    })],
    ['extra use-evidence key (threadSurface) starter_sandbox', makeUntouchedStarter(V1_TEMPLATES[3], baseTs, {
      threadSurface: 'task',
    })],
    ['extra metadata key starter_technology', makeUntouchedStarter(V1_TEMPLATES[0], baseTs, {
      ownerNote: 'keep',
    })],
    ['missing createdAt starter_market', makeUntouchedStarter(V1_TEMPLATES[1], baseTs, {
      createdAt: '',
      updatedAt: '',
    })],
    ['non-canonical date-only timestamp starter_technology', makeUntouchedStarter(V1_TEMPLATES[0], baseTs, {
      createdAt: '2026-08-01',
      updatedAt: '2026-08-01',
    })],
    ['non-canonical no-milliseconds UTC timestamp starter_market', makeUntouchedStarter(V1_TEMPLATES[1], baseTs, {
      createdAt: '2026-08-01T08:00:00Z',
      updatedAt: '2026-08-01T08:00:00Z',
    })],
    ['non-canonical timezone-offset timestamp starter_writing', makeUntouchedStarter(V1_TEMPLATES[2], baseTs, {
      createdAt: '2026-08-01T08:00:00.000+00:00',
      updatedAt: '2026-08-01T08:00:00.000+00:00',
    })],
    ['impossible calendar date timestamp starter_sandbox', makeUntouchedStarter(V1_TEMPLATES[3], baseTs, {
      createdAt: '2026-02-30T00:00:00.000Z',
      updatedAt: '2026-02-30T00:00:00.000Z',
    })],
    ['unknown starter_custom id', makeUntouchedStarter(V1_TEMPLATES[0], baseTs, {
      id: 'starter_custom',
    })],
    ['manual cp_* with identical template fields and equal timestamps', makeUntouchedStarter(V1_TEMPLATES[0], baseTs, {
      id: 'cp_manual_copy_1',
    })],
  ];

  for (let i = 0; i < mustStayActiveCases.length; i += 1) {
    const [label, record] = mustStayActiveCases[i];
    const subDir = join(dir, `case-${i}`);
    mkdirSync(subDir, { recursive: true });
    writeFileSync(join(subDir, 'chat-projects.json'), JSON.stringify({
      schema: 1,
      starterVersion: 1,
      projects: [makeInstant(), record],
    }, null, 2));

    const svc = createGeminiWebService({
      stateDir: subDir,
      geminiStateDir: subDir,
      queueDir: join(subDir, 'queue'),
      enqueueRunner: makeFakeEnqueue(join(subDir, 'queue'), calls),
    });
    const activeIds = svc.listProjects().projects.map((p) => p.id);
    assert.ok(activeIds.includes(record.id), `expected preserved active record for: ${label}`);
    assert.equal(svc.getProject(record.id).project.id, record.id, `detail must succeed for: ${label}`);
  }

  // Document-level v1 provenance check: unversioned / pre-v1 / non-v1 documents with
  // starter_* lookalikes (even with exact template fields and canonical timestamps) stay active.
  for (const variant of [
    { label: 'unversioned', extra: {} },
    { label: 'starterVersion-0', extra: { starterVersion: 0 } },
    { label: 'starterVersion-2', extra: { starterVersion: 2 } },
  ]) {
    const provDir = join(dir, `prov-${variant.label}`);
    mkdirSync(provDir, { recursive: true });
    const lookalike = makeUntouchedStarter(V1_TEMPLATES[0], baseTs);
    const provFile = join(provDir, 'chat-projects.json');
    const provRaw = `${JSON.stringify({ schema: 1, ...variant.extra, projects: [makeInstant(), lookalike] }, null, 2)}\n`;
    writeFileSync(provFile, provRaw, 'utf8');
    const provMtime = statSync(provFile).mtimeMs;

    const provSvc = createGeminiWebService({
      stateDir: provDir,
      geminiStateDir: provDir,
      queueDir: join(provDir, 'queue'),
      enqueueRunner: makeFakeEnqueue(join(provDir, 'queue'), calls),
    });
    assert.deepEqual(
      provSvc.listProjects().projects.map((p) => p.id),
      ['instant', lookalike.id],
      `lookalike in ${variant.label} doc must remain active`,
    );
    assert.equal(provSvc.getProject(lookalike.id).project.id, lookalike.id);
    assert.equal(readFileSync(provFile, 'utf8'), provRaw);
    assert.equal(statSync(provFile).mtimeMs, provMtime);

    // Mutations also remain allowed on active lookalike in non-v1 docs
    const renamed = provSvc.updateProject(lookalike.id, { name: 'Kept Lookalike' }).project;
    assert.equal(renamed.name, 'Kept Lookalike');
  }

  // Combined mixed inventory: 2 untouched starters retired, 2 used/modified starters + 2 same-name manual projects kept.
  const mixedDir = join(dir, 'mixed');
  mkdirSync(mixedDir, { recursive: true });
  const mixedQueue = join(mixedDir, 'queue');
  const pendingJobId = 'job_mixed_reconcile_1';
  const mixedDoc = {
    schema: 1,
    starterVersion: 1,
    projects: [
      makeInstant(),
      makeUntouchedStarter(V1_TEMPLATES[0], baseTs), // untouched -> retired
      makeUntouchedStarter(V1_TEMPLATES[1], baseTs, { // pending turn -> active & reconciled
        updatedAt: '2026-08-01T09:00:00.000Z',
        messages: [{ id: 'msg_m1', role: 'user', text: 'Market question', createdAt: '2026-08-01T09:00:00.000Z' }],
        pendingTurn: {
          turnId: 'turn_m1',
          jobId: pendingJobId,
          userMessageId: 'msg_m1',
          routeSource: null,
          status: 'queued',
          surface: 'chat',
          model: 'carbon',
          thinking: 'high',
          accountId: 'ultra1',
          threadUrl: null,
          createdAt: '2026-08-01T09:00:00.000Z',
          updatedAt: '2026-08-01T09:00:00.000Z',
          error: null,
          message: null,
          resetsAt: null,
        },
      }),
      makeUntouchedStarter(V1_TEMPLATES[2], baseTs, { name: '企画メモ' }), // renamed -> active
      makeUntouchedStarter(V1_TEMPLATES[3], baseTs), // untouched -> retired
      makeUntouchedStarter(V1_TEMPLATES[0], baseTs, { id: 'cp_same_name_a' }), // same name -> active
      makeUntouchedStarter(V1_TEMPLATES[0], baseTs, { id: 'cp_same_name_b' }), // duplicate name -> not collapsed
    ],
  };
  const mixedFile = join(mixedDir, 'chat-projects.json');
  writeFileSync(mixedFile, JSON.stringify(mixedDoc, null, 2));

  completeQueuedJob(mixedQueue, pendingJobId, {
    outDir: join(mixedDir, 'out'),
    responseText: 'Reconciled answer for active starter_market.',
  });

  const svc = createGeminiWebService({
    stateDir: mixedDir,
    geminiStateDir: mixedDir,
    queueDir: mixedQueue,
    enqueueRunner: makeFakeEnqueue(mixedQueue, calls),
  });
  const active = svc.listProjects().projects;
  assert.deepEqual(
    new Set(active.map((p) => p.id)),
    new Set(['instant', 'starter_market', 'starter_writing', 'cp_same_name_a', 'cp_same_name_b']),
  );
  // Pending turn on active starter_market reconciled cleanly
  const market = active.find((p) => p.id === 'starter_market');
  assert.equal(market.pendingTurn, null);
  assert.equal(market.messages.length, 2);
  assert.equal(market.messages[1].text, 'Reconciled answer for active starter_market.');
  assert.equal(market.messages[1].writebackAllowed, false);

  // Retired starters remain preserved verbatim in JSON after reconciliation write
  const persisted = JSON.parse(readFileSync(mixedFile, 'utf8'));
  assert.deepEqual(
    persisted.projects.find((p) => p.id === 'starter_technology'),
    makeUntouchedStarter(V1_TEMPLATES[0], baseTs),
  );
  assert.deepEqual(
    persisted.projects.find((p) => p.id === 'starter_sandbox'),
    makeUntouchedStarter(V1_TEMPLATES[3], baseTs),
  );

  // Subsequent reads after reconciliation do not rewrite chat-projects.json
  const stableRaw = readFileSync(mixedFile, 'utf8');
  const stableMtime = statSync(mixedFile).mtimeMs;
  svc.listProjects();
  svc.getProject('starter_market');
  assert.throws(() => svc.getProject('starter_technology'), { code: 'not_found' });
  assert.equal(readFileSync(mixedFile, 'utf8'), stableRaw);
  assert.equal(statSync(mixedFile).mtimeMs, stableMtime);
});

test('reversible recovery restores untouched starters verbatim and same-ms edits stay active', (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-starters-recover-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const stateFile = join(dir, 'chat-projects.json');
  const ts = '2026-09-01T12:00:00.000Z';
  const originalStarters = V1_TEMPLATES.map((tpl) => makeUntouchedStarter(tpl, ts));
  writeFileSync(stateFile, JSON.stringify({
    schema: 1,
    starterVersion: 1,
    projects: [makeInstant(), ...originalStarters],
  }, null, 2));

  // Default projection hides all 4
  const defaultSvc = createGeminiWebService({ stateDir: dir, geminiStateDir: dir, queueDir: join(dir, 'queue') });
  assert.deepEqual(defaultSvc.listProjects().projects.map((p) => p.id), ['instant']);
  assert.throws(() => defaultSvc.getProject('starter_technology'), { code: 'not_found' });

  // Active work does not destroy preserved source records
  const custom = defaultSvc.createProject({ name: 'User Project' }).project;
  assert.deepEqual(defaultSvc.listProjects().projects.map((p) => p.id), ['instant', custom.id]);

  // Reversing the projection recovers all 4 untouched records verbatim
  const recoverySvc = createGeminiWebService({
    stateDir: dir,
    geminiStateDir: dir,
    queueDir: join(dir, 'queue'),
    includeRetiredStarters: true,
  });
  const recovered = recoverySvc.listProjects().projects;
  assert.equal(recovered.length, 6);
  for (const orig of originalStarters) {
    assert.deepEqual(recoverySvc.getProject(orig.id).project, orig);
  }

  // Editing one recovered record activates it permanently even under default projection
  const edited = recoverySvc.updateProject('starter_technology', { instructions: 'Owner restored and customized.' }).project;
  assert.notEqual(edited.updatedAt, edited.createdAt);

  const defaultAfterRestore = createGeminiWebService({ stateDir: dir, geminiStateDir: dir, queueDir: join(dir, 'queue') });
  assert.deepEqual(
    new Set(defaultAfterRestore.listProjects().projects.map((p) => p.id)),
    new Set(['instant', custom.id, 'starter_technology']),
  );

  // Same-millisecond edit back to exact template text still advances updatedAt so active record never vanishes
  const sameMsDir = join(dir, 'same-ms');
  mkdirSync(sameMsDir, { recursive: true });
  const nowTs = new Date().toISOString();
  writeFileSync(join(sameMsDir, 'chat-projects.json'), JSON.stringify({
    schema: 1,
    starterVersion: 1,
    projects: [
      makeInstant(),
      makeUntouchedStarter(V1_TEMPLATES[0], nowTs, { name: 'Temp Name' }),
    ],
  }, null, 2));
  const sameMsSvc = createGeminiWebService({ stateDir: sameMsDir, geminiStateDir: sameMsDir, queueDir: join(sameMsDir, 'queue') });
  const reverted = sameMsSvc.updateProject('starter_technology', { name: V1_TEMPLATES[0].name }).project;
  assert.notEqual(reverted.updatedAt, reverted.createdAt);
  assert.ok(sameMsSvc.listProjects().projects.some((p) => p.id === 'starter_technology'));
});

test('Bridge a3 guarantees: concurrent sends, lost-ack replay, unchanged queued reads, and single reply reconciliation', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-starters-a3-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const geminiStateDir = join(dir, 'gemini-state');
  const queueDir = join(geminiStateDir, 'queue');
  const calls = [];

  const bridge = await startBridge({
    geminiWeb: {
      geminiStateDir,
      queueDir,
      enqueueRunner: makeFakeEnqueue(queueDir, calls, { delayMs: 40 }),
    },
  });
  t.after(() => bridge.close());
  const token = await bridge.token(AUTH_SCOPES);
  const stateFile = join(bridge.stateDir, 'chat-projects.json');

  // Seed v1 store with 4 untouched starters so we also verify they never interfere with send/reconcile
  const starters = V1_TEMPLATES.map((tpl) => makeUntouchedStarter(tpl, '2026-07-10T03:00:00.000Z'));
  writeFileSync(stateFile, JSON.stringify({
    schema: 1,
    starterVersion: 1,
    projects: [makeInstant(), ...starters],
  }, null, 2));

  // Two concurrent rapid sends with distinct keys -> exactly 1 accepted (202), 1 rejected (409 turn_pending)
  const [r1, r2] = await Promise.all([
    bridge.request('/v1/chat-projects/instant/messages', {
      method: 'POST',
      token,
      key: 'rapid-1',
      body: { text: 'Explain QUIC connection migration.' },
    }),
    bridge.request('/v1/chat-projects/instant/messages', {
      method: 'POST',
      token,
      key: 'rapid-2',
      body: { text: 'Explain QUIC connection migration.' },
    }),
  ]);
  const statuses = [r1.status, r2.status].sort((a, b) => a - b);
  assert.deepEqual(statuses, [202, 409]);
  assert.equal(calls.length, 1);
  const accepted = r1.status === 202 ? r1 : r2;
  const acceptedKey = r1.status === 202 ? 'rapid-1' : 'rapid-2';
  const jobId = accepted.body.data.job.jobId;

  // Unchanged reads while turn is queued in queue/pending/ do NOT rewrite chat-projects.json
  const rawWhileQueued = readFileSync(stateFile, 'utf8');
  const mtimeWhileQueued = statSync(stateFile).mtimeMs;
  const poll1 = await bridge.request('/v1/chat-projects', { token });
  const poll2 = await bridge.request('/v1/chat-projects/instant', { token });
  assert.equal(poll1.status, 200);
  assert.equal(poll2.status, 200);
  assert.deepEqual(poll1.body.data.projects.map((p) => p.id), ['instant']);
  assert.equal(poll2.body.data.project.messages.length, 1);
  assert.equal(poll2.body.data.project.pendingTurn.status, 'queued');
  assert.equal(readFileSync(stateFile, 'utf8'), rawWhileQueued);
  assert.equal(statSync(stateFile).mtimeMs, mtimeWhileQueued);

  // Lost-ack replay with the accepted Idempotency-Key returns 202 replay without duplicate enqueue or message
  const replay = await bridge.request('/v1/chat-projects/instant/messages', {
    method: 'POST',
    token,
    key: acceptedKey,
    body: { text: 'Explain QUIC connection migration.' },
  });
  assert.equal(replay.status, 202);
  assert.equal(replay.headers.get('idempotency-replayed'), 'true');
  assert.equal(replay.body.data.job.jobId, jobId);
  assert.equal(calls.length, 1);

  // Complete queued job -> single assistant reply reconciled, no auto-resubmission, mtime stable on subsequent reads
  completeQueuedJob(queueDir, jobId, {
    outDir: join(dir, 'out'),
    responseText: 'QUIC uses connection IDs to survive NAT rebinding.',
  });
  const done1 = await bridge.request('/v1/chat-projects/instant', { token });
  assert.equal(done1.status, 200);
  assert.equal(done1.body.data.project.pendingTurn, null);
  assert.equal(done1.body.data.project.messages.length, 2);
  assert.equal(done1.body.data.project.messages[0].role, 'user');
  assert.equal(done1.body.data.project.messages[1].role, 'assistant');
  assert.equal(done1.body.data.project.messages[1].writebackAllowed, false);

  const rawDone = readFileSync(stateFile, 'utf8');
  const mtimeDone = statSync(stateFile).mtimeMs;
  const done2 = await bridge.request('/v1/chat-projects/instant', { token });
  assert.equal(done2.status, 200);
  assert.equal(done2.body.data.project.messages.length, 2);
  assert.equal(readFileSync(stateFile, 'utf8'), rawDone);
  assert.equal(statSync(stateFile).mtimeMs, mtimeDone);
  assert.equal(calls.length, 1);

  // Retired starters stayed preserved on disk throughout send + reconcile
  const finalDoc = JSON.parse(readFileSync(stateFile, 'utf8'));
  assert.deepEqual(finalDoc.projects.filter((p) => p.id.startsWith('starter_')), starters);
});
