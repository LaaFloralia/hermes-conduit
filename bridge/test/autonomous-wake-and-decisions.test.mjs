import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createSupervisorWaker, kickSupervisorFastWake, supervisorEnv } from '../src/flow/wire.mjs';
import { createDecisionStore } from '../src/decisions/store.mjs';
import { createDecisionService } from '../src/decisions/service.mjs';
import { buildLifecycleContextMap, isContinuousSessionRow, sessionDisposition } from '../src/sessions/lifecycle.mjs';
import { createProjectStore } from '../src/routes/projects.mjs';
import { createFlowPipeline } from '../src/flow/pipeline.mjs';
import { createFlowStore } from '../src/flow/store.mjs';
import { createFlowRequirements } from '../src/flow/requirements.mjs';
import { createMonetInbox } from '../src/monet/inbox.mjs';
import { loadFlowConfig } from '../src/flow/config.mjs';
import { defaultStateDir } from '../src/config.mjs';

test('supervisorEnv prepends ~/.local/bin and /opt/homebrew/bin for launchd minimal PATH', () => {
  const env = supervisorEnv({ PATH: '/usr/bin:/bin', HOME: '/tmp/home' });
  const parts = env.PATH.split(':');
  assert.ok(parts.includes('/opt/homebrew/bin'));
  assert.ok(parts.some((p) => p.endsWith('/.local/bin')));
  assert.ok(parts.indexOf('/opt/homebrew/bin') < parts.indexOf('/usr/bin'));
});

test('createSupervisorWaker passes enriched PATH env and coalesces debounced wakes inside minIntervalMs', async () => {
  let clock = 1_000_000;
  const spawned = [];
  const wake = createSupervisorWaker({
    now: () => clock,
    minIntervalMs: 30_000,
    debounceMs: 0,
    spawnFn: (cmd, args, opts) => {
      spawned.push({ cmd, args, opts });
      return { on() {}, unref() {} };
    },
  });
  assert.equal(wake({ id: 'evt_1', kind: 'decision.opened' }), true);
  assert.equal(spawned.length, 1);
  assert.ok(spawned[0].opts.env.PATH.includes('/opt/homebrew/bin'));
  assert.ok(spawned[0].opts.env.PATH.includes('/.local/bin'));

  // kickSupervisorFastWake refuses non-live state dirs and NODE_TEST_CONTEXT.
  let cliKicks = 0;
  assert.equal(kickSupervisorFastWake({
    stateDir: defaultStateDir(),
    env: { NODE_TEST_CONTEXT: 'child-v8' },
    platform: 'darwin',
    spawnFn: () => { cliKicks += 1; return { on() {}, unref() {} }; },
  }), false);
  assert.equal(kickSupervisorFastWake({
    stateDir: '/tmp/not-live-bridge',
    env: {},
    platform: 'darwin',
    spawnFn: () => { cliKicks += 1; return { on() {}, unref() {} }; },
  }), false);
  assert.equal(cliKicks, 0);
});

test('hasOpenBlocking excludes delegable decisions while hasOpen and archive gate retain them; onDecisionEvent wakes supervisor', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'dec-blocking-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const now = () => Date.parse('2026-12-17T10:00:00Z');
  const store = createDecisionStore({ dir, now });
  const events = [];
  const service = createDecisionService({
    store,
    notify: null,
    now,
    onDecisionEvent: (ev) => events.push(ev),
  });

  const sesDelegable = { id: 'ses_1111111111111111', phase: 'awaiting_review', daemonStatus: 'idle', name: '通常作業', updatedAt: '2026-12-17T10:00:00Z', delegate: { sessionId: '01a20000-0000-0000-0000-000000000001' } };
  const sesOwner = { id: 'ses_2222222222222222', phase: 'awaiting_review', daemonStatus: 'idle', name: '課金作業', updatedAt: '2026-12-17T10:00:00Z', delegate: { sessionId: '01a20000-0000-0000-0000-000000000002' } };

  const del = service.add({
    title: '命名案の選択',
    summary: '案Aと案Bのどちらかを選択',
    options: [{ label: '案A', recommended: true }, { label: '案B' }],
    impact: '【任せられる】命名の調整のみ',
    requestId: 'req-del-1',
    source: { paseoAgentId: sesDelegable.delegate.sessionId },
  });
  assert.equal(del.decision.category, 'delegable');
  assert.equal(events.length, 1);
  assert.equal(events[0].kind, 'decision.opened');

  assert.equal(service.hasOpen(sesDelegable), true);
  assert.equal(service.hasOpenBlocking(sesDelegable), false);

  const own = service.add({
    title: '新規課金の承認',
    summary: '月額プランを追加する',
    options: [{ label: '承認', recommended: true }, { label: '見送り' }],
    impact: '【必ず社長：課金】月額費用が発生します',
    requestId: 'req-own-1',
    source: { paseoAgentId: sesOwner.delegate.sessionId },
  });
  assert.equal(own.decision.category, 'owner');
  assert.equal(service.hasOpen(sesOwner), true);
  assert.equal(service.hasOpenBlocking(sesOwner), true);
  // Owner-only open does not fire Monet auto-answer decision.opened wake.
  assert.equal(events.length, 1);

  const ctxMap = buildLifecycleContextMap({ sessionStore: { all: () => [sesDelegable, sesOwner] }, decisions: service });
  const ctxDel = ctxMap.forSession(sesDelegable);
  assert.equal(ctxDel.hasOpenDecision, true);
  assert.equal(ctxDel.hasOpenBlockingDecision, false);
  assert.equal(ctxDel.hasOpenDelegableDecision, true);
  const ctxOwn = ctxMap.forSession(sesOwner);
  assert.equal(ctxOwn.hasOpenDecision, true);
  assert.equal(ctxOwn.hasOpenBlockingDecision, true);
  assert.equal(ctxOwn.hasOpenDelegableDecision, false);
  assert.equal(sessionDisposition(sesOwner, ctxOwn).state, 'awaiting_decision');
  assert.notEqual(sessionDisposition(sesDelegable, ctxDel).state, 'awaiting_decision');

  await service.answer({ id: own.decision.id, deviceId: 'dev_owner', body: { optionIndex: 0, requestId: 'ans-own-1' } });
  assert.equal(events.length, 2);
  assert.equal(events[1].kind, 'decision.answered');
});

test('createProjectStore fires onRequirementCreated and pipeline.scan wakes on newly offered delegable decision', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'proj-wake-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  let clock = Date.parse('2026-12-17T10:00:00Z');
  const now = () => clock;
  const createdIds = [];
  const completedIds = [];
  const projects = createProjectStore({
    file: join(dir, 'projects.json'),
    now,
    onRequirementCreated: (ids) => createdIds.push(...ids),
    onRequirementCompleted: (ids) => completedIds.push(...ids),
  });
  projects.mutate((all) => {
    all.prj_111111111111 = {
      id: 'prj_111111111111',
      name: 'Test',
      nameSource: 'owner',
      version: 1,
      createdAt: new Date(clock).toISOString(),
      updatedAt: new Date(clock).toISOString(),
      requirements: [{ id: 'req_aaaaaaaaaaaa', title: 'R1', status: 'not_started' }],
    };
  });
  await new Promise((r) => queueMicrotask(r));
  assert.deepEqual(createdIds, ['req_aaaaaaaaaaaa']);
  assert.deepEqual(completedIds, []);

  projects.mutate((all) => {
    all.prj_111111111111.requirements[0].status = 'completed';
  });
  await new Promise((r) => queueMicrotask(r));
  assert.deepEqual(completedIds, ['req_aaaaaaaaaaaa']);

  const decisionStore = createDecisionStore({ dir, now });
  const inbox = createMonetInbox({ dir, now });
  inbox.since();
  clock += 1_000;
  decisionStore.add({
    title: 'CLI登録の委任判断',
    summary: 'Monetへ委任',
    options: [{ label: 'はい', recommended: true }, { label: 'いいえ' }],
    impact: '【任せられる】軽微な選択',
    requestId: 'req-cli-1',
    source: { sessionId: null, paseoAgentId: null, name: null },
  });
  writeFileSync(join(dir, 'override.json'), JSON.stringify({ inbox: { offerOpenDecisions: true } }));
  const woken = [];
  const pipeline = createFlowPipeline({
    flows: createFlowStore({ dir, now }),
    inbox,
    requirements: createFlowRequirements({ projects, now }),
    projects,
    sessionStore: { get: () => null, all: () => [] },
    decisionStore,
    decisions: createDecisionService({ store: decisionStore, notify: null, now }),
    runners: {},
    config: () => loadFlowConfig({ file: join(dir, 'override.json') }),
    onMonetEvent: (ev) => woken.push(ev),
    now,
  });
  assert.equal(pipeline.scan(), 1);
  assert.equal(woken.length, 1);
  assert.equal(woken[0].kind, 'decision.opened');
  // Second scan does not re-wake.
  assert.equal(pipeline.scan(), 0);
  assert.equal(woken.length, 1);
});

test('isContinuousSessionRow matches GPU continuous verification while rejecting prose docs', () => {
  assert.equal(isContinuousSessionRow({ name: 'Research・GPU｜手法完成までGPU継続検証(Neon親＋WebGemini・Dots併用)' }), true);
  assert.equal(isContinuousSessionRow({ name: '探索｜完成まで継続して実行' }), true);
  assert.equal(isContinuousSessionRow({ name: '仕様書｜継続検証の設計テスト' }), false);
  assert.equal(isContinuousSessionRow({ name: 'Harness｜改修', initialInstruction: { text: 'so the system continues operating 24/7 without owner intervention.' } }), false);
  assert.equal(isContinuousSessionRow({ name: 'Triteleia｜Dots常時稼働強化・連携' }), false);
  assert.equal(isContinuousSessionRow({ name: 'Console｜全体の仕組みの地図・24時間の流れ' }), false);
});
