// Verdict stop/rework actions, per-package verdict decision budget, legacy stop
// reconciliation, Monet-only reopen/waive resolution, runnable-command &
// sibling-scope gate rules, decision origin propagation, and settled cleanup.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { chmodSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { flowCommand } from '../src/cli-flow.mjs';
import { createDecisionService } from '../src/decisions/service.mjs';
import { createDecisionStore } from '../src/decisions/store.mjs';
import { settledFlowDecisions } from '../src/decisions/settled.mjs';
import { BridgeError } from '../src/errors.mjs';
import { loadFlowConfig, SHIPPED_LIMITS, validateFlowConfig } from '../src/flow/config.mjs';
import { createFlowPipeline } from '../src/flow/pipeline.mjs';
import { advisorTask } from '../src/flow/prompts.mjs';
import { createFlowRequirements } from '../src/flow/requirements.mjs';
import { createFlowStore } from '../src/flow/store.mjs';
import { createMonetFlow } from '../src/flow/wire.mjs';
import { createMonetInbox } from '../src/monet/inbox.mjs';
import { projectRequirements } from '../src/routes/project-requirements.mjs';
import { createProjectStore } from '../src/routes/projects.mjs';
import { gateChecks } from '../src/verify/gate.mjs';
import { fromAcceptance, isRunnableCommand, runChecks } from '../src/verify/laa-verify.mjs';

const CLI = fileURLToPath(new URL('../src/cli.mjs', import.meta.url));
const P = 'prj_aaaaaaaaaaaa';
const MONET = { kind: 'monet' };
const TOKEN = 'm'.repeat(43);
const T0 = Date.parse('2026-12-07T00:00:00.000Z');
const AFTER_WINDOW = Date.parse('2026-12-27T00:00:00Z');
const SLIP = 'RESULT: done\nCHANGED: a.mjs — abc1234\nVERIFIED: node --test — pass\nRESIDUAL: none\nNEEDS_OWNER: none';
const verified = (ids, note = '実物で確認した') => ({ verdict: 'verified', note, acceptance: ids.map((id) => ({ id, status: 'passed' })) });

const ROSTER = `roles:
  - id: cto
    name: Ada
    company: { seat: member, work: [implementation], lens: "実現性" }
`;

function harness(t, { config: override = {}, verifyGate = null, spyDecisionAdd = null } = {}) {
  const dir = mkdtempSync(join(tmpdir(), 'flow-verdict-stop-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const clock = { now: T0 };
  const now = () => clock.now;
  const iso = () => new Date(clock.now).toISOString();
  writeFileSync(join(dir, 'roster.yaml'), ROSTER);
  writeFileSync(join(dir, 'override.json'), JSON.stringify({
    retryMs: 0,
    staff: { rosterFile: join(dir, 'roster.yaml') },
    ...override,
  }));
  const config = () => loadFlowConfig({ file: join(dir, 'override.json'), apiOverride: false, now: AFTER_WINDOW });
  const projects = createProjectStore({ file: join(dir, 'projects.json'), now });
  projects.mutate((all) => {
    all[P] = { id: P, name: '案件A', nameSource: 'owner', version: 1, createdAt: iso(), updatedAt: iso(), requirements: [] };
  });
  const rows = new Map();
  const replies = new Map();
  const sessionStore = {
    get: (id) => (rows.has(id) ? structuredClone(rows.get(id)) : null),
    all: () => [...rows.values()].map((row) => structuredClone(row)),
  };
  const rawDecisionStore = createDecisionStore({ dir, now });
  const decisionStore = spyDecisionAdd
    ? {
      ...rawDecisionStore,
      add(body, imageInputs, extra) {
        spyDecisionAdd({ body, imageInputs, extra });
        return rawDecisionStore.add(body, imageInputs, extra);
      },
    }
    : rawDecisionStore;
  const decisions = createDecisionService({ store: decisionStore, sessionStore, notify: null, now });
  const inbox = createMonetInbox({ dir, now, leaseMs: 10_000, maxAttempts: 2 });
  const flows = createFlowStore({ dir, now });
  const requirements = createFlowRequirements({ projects, now });
  const calls = { start: [], send: [], stop: [], reports: [], gateRuns: 0, wake: [] };
  const runners = {
    async runStaff() { return { state: 'absent', reason: 'dry', ms: 0 }; },
    async startSession(input) {
      calls.start.push(input);
      const id = `ses_${createHash('sha256').update(input.requestId).digest('hex').slice(0, 16)}`;
      if (!rows.has(id)) {
        rows.set(id, { id, name: input.name, phase: 'running', projectId: input.projectId, delegate: { origin: 'laa-bridge', sessionId: `agent-${id}` }, attentionTimestamp: null });
      }
      return { sessionId: id, created: true };
    },
    async lastReply(id) { return replies.get(id) ?? ''; },
    async send(input) { calls.send.push(input); return { queued: false }; },
    async stop(id) { calls.stop.push(id); },
    async archive() {},
  };
  const resolvedGate = verifyGate === 'inline'
    ? {
      enabled: () => true,
      run: async ({ checks, sessionId, requirementId, projectId }) => {
        calls.gateRuns += 1;
        const evidence = runChecks(checks, { cwd: dir, sessionId, requirementId, projectId });
        return { evidence, path: join(dir, `${evidence.contentHash}.json`) };
      },
    }
    : verifyGate;
  const reporter = async ({ caller, projectId, requestId }) => {
    if (caller?.kind !== 'monet') return { sent: false, reason: 'caller_unauthorized' };
    calls.reports.push({ projectId, requestId });
    return { sent: true, reason: 'sent' };
  };
  const pipeline = createFlowPipeline({
    flows, inbox, requirements, projects, sessionStore, decisionStore, decisions, runners, config, reporter,
    verifyGate: resolvedGate, onMonetEvent: (ev) => calls.wake.push(ev), now,
  });
  const flowBundle = createMonetFlow({
    dir, now,
    options: { configFile: join(dir, 'override.json'), runners, inbox, store: flows, verifyGate: resolvedGate, onMonetEvent: (ev) => calls.wake.push(ev) },
    projects, sessionStore, sessions: () => null, decisionStore, decisions, reporter,
    tokenHash: createHash('sha256').update(TOKEN).digest('hex'),
  });
  const callRoute = async (method, path, body, token = TOKEN) => {
    const url = new URL(path, 'http://localhost');
    for (const route of flowBundle.routes) {
      if (route.method !== method) continue;
      const params = route.pattern ? url.pathname.match(route.pattern)?.slice(1) : route.path === url.pathname ? [] : null;
      if (!params) continue;
      return route.handler({
        req: { url: path, headers: token ? { authorization: `Bearer ${token}` } : {} },
        rawBody: body === undefined ? undefined : Buffer.from(JSON.stringify(body)),
        params,
      });
    }
    throw new BridgeError(404, 'not_found', 'no route');
  };
  const start = (extra = {}) => pipeline.start({ projectId: P, requestId: extra.requestId ?? 'r-1', title: extra.title ?? '件数を出す', size: 'S', dryStaff: true, ...extra });
  const returns = (sessionId, text = SLIP) => {
    clock.now += 1000;
    replies.set(sessionId, text);
    const row = rows.get(sessionId);
    Object.assign(row, { phase: 'awaiting_review', attentionReason: 'finished', attentionTimestamp: iso() });
    const event = pipeline.onTransition({ previous: 'running', current: structuredClone(row) });
    row.phase = 'running';
    return event;
  };
  const settle = async () => { await pipeline.idle(); await pipeline.tick(); await pipeline.idle(); };
  return { dir, clock, iso, flows, inbox, projects, requirements, rows, replies, decisionStore, decisions, pipeline, flowBundle, calls, start, returns, settle, callRoute };
}

test('C1/C2: verdict decision carries aligned actions; stop sends nothing, sets stopped/stoppedAt/stopReason, restores requirement, notifies Monet once, ignores late return, and closes flow with package_stopped', async (t) => {
  const h = harness(t, { config: { maxRework: 0 }, verifyGate: 'inline' });
  const { flow } = await h.start({ requestId: 'r-stop-c2', title: '停止時の挙動確認' });
  await h.settle(); await h.settle();
  const reqId = h.flows.get(flow.id).requirementIds[0];
  h.requirements.update(P, reqId, { acceptance: [{ id: 'a1', text: 'テストが通る', check: 'exit 1', status: 'open' }] }, 'bridge');
  const sid = h.flows.get(flow.id).packages[0].sessionId;

  // First return triggers gate -> rework_limit (maxRework=0) -> Monet hands back -> Monet verdicts rework -> board item.
  const ev1 = h.returns(sid, SLIP);
  await h.pipeline.idle();
  assert.equal(h.calls.gateRuns, 1);
  const [turn1] = (await h.pipeline.claim({ caller: MONET, ids: [ev1.id] })).events;
  const escalated = await h.pipeline.applyVerdict(turn1.id, { verdict: 'rework', note: '収束しない', followup: 'fix' }, { caller: MONET });
  assert.equal(escalated.escalated, 'rework_limit');
  assert.equal(h.requirements.get(P, reqId).status, 'awaiting_decision');

  // C1: verdict decision entry carries aligned actions ['rework', 'stop'].
  const decEntry = h.flows.get(flow.id).decisions.find((d) => d.id === escalated.decisionId);
  assert.deepEqual(decEntry.actions, ['rework', 'stop']);
  assert.equal(decEntry.options.length, 2);

  // Answer stop (optionIndex 0 is recommended 'この作業を止めて要件を見直す').
  const sendsBefore = h.calls.send.length;
  const stopsBefore = h.calls.stop.length;
  await h.decisions.answerAsMonet({ id: escalated.decisionId, body: { optionIndex: 0 }, reason: '要件を見直すため停止' });
  await h.settle(); await h.settle();

  // C2: nothing sent to session, session not killed, package stopped with stoppedAt & stopReason, requirement back to in_progress.
  assert.equal(h.calls.send.length, sendsBefore);
  assert.equal(h.calls.stop.length, stopsBefore);
  const after = h.flows.get(flow.id);
  assert.equal(after.packages[0].state, 'stopped');
  assert.ok(after.packages[0].stoppedAt);
  assert.equal(after.packages[0].stopReason, 'decision_stop');
  assert.equal(h.requirements.get(P, reqId).status, 'in_progress');

  // One Monet inbox event for package_stopped and one for failed (package_stopped).
  const stepEvents = h.inbox.list({ kind: 'flow.step', limit: 50 });
  const stoppedEvs = stepEvents.filter((e) => e.key === `${flow.id}:wp1:stopped`);
  assert.equal(stoppedEvs.length, 1);
  assert.equal(stoppedEvs[0].packet.state, 'package_stopped');
  assert.equal(after.state, 'failed');
  assert.equal(after.failure?.code, 'package_stopped');
  const failedEvs = stepEvents.filter((e) => e.key === `${flow.id}:failed`);
  assert.equal(failedEvs.length, 1);
  assert.equal(failedEvs[0].packet.code, 'package_stopped');

  // Late return from the stopped package: acked as noted, no gate run, no rework, no decision.
  const decisionsBefore = h.decisionStore.all().length;
  const gateBefore = h.calls.gateRuns;
  const late = h.returns(sid, SLIP);
  await h.pipeline.idle();
  assert.equal(late.state, 'acked');
  assert.equal(late.verdict?.verdict, 'noted');
  assert.equal(h.calls.gateRuns, gateBefore);
  assert.equal(h.calls.send.length, sendsBefore);
  assert.equal(h.decisionStore.all().length, decisionsBefore);
});

test('C1: custom actions resolve stop even with non-standard labels; free-text answer resolves as rework with note and +1 grant', async (t) => {
  const h = harness(t, { config: { maxRework: 0 } });
  const { flow } = await h.start({ requestId: 'r-custom-actions', title: '自由回答と独自actions' });
  await h.settle(); await h.settle();
  const sid = h.flows.get(flow.id).packages[0].sessionId;

  // Escalate to rework_limit, answer with free text (optionIndex: null).
  const ev1 = h.returns(sid, SLIP);
  const [turn1] = (await h.pipeline.claim({ caller: MONET, ids: [ev1.id] })).events;
  const esc = await h.pipeline.applyVerdict(turn1.id, { verdict: 'rework', note: '上限', followup: 'fix' }, { caller: MONET });
  await h.decisions.answerAsMonet({ id: esc.decisionId, body: { optionIndex: null, note: 'ログ出力だけ直して再提出' }, reason: '自由回答で方針を指示' });
  await h.settle(); await h.settle();

  assert.equal(h.flows.get(flow.id).packages[0].state, 'running');
  assert.equal(h.flows.get(flow.id).packages[0].reworkGrants, 1);
  assert.match(h.calls.send.at(-1).text, /ログ出力だけ直して再提出/);

  // Custom actions on a second flow: custom label mapped to 'stop' via actions array.
  const { flow: f2 } = await h.start({ requestId: 'r-custom-stop', title: '独自ラベル停止' });
  await h.settle(); await h.settle();
  const sid2 = h.flows.get(f2.id).packages[0].sessionId;
  const ev2 = h.returns(sid2, SLIP);
  const [turn2] = (await h.pipeline.claim({ caller: MONET, ids: [ev2.id] })).events;
  const esc2 = await h.pipeline.applyVerdict(turn2.id, {
    verdict: 'needs_owner',
    note: '方針確認',
    decision: { title: '独自選択', options: ['続ける案', '打ち切る案'], recommended: 0, impact: '【任せられる】方針' },
  }, { caller: MONET });
  // Attach explicit actions aligned with options on the flow decision entry.
  h.flows.update(f2.id, (draft) => {
    const entry = draft.decisions.find((d) => d.id === esc2.decisionId);
    entry.actions = ['rework', 'stop'];
  });
  const sendsBefore = h.calls.send.length;
  await h.decisions.answerAsMonet({ id: esc2.decisionId, body: { optionIndex: 1 }, reason: '打ち切りを選択' });
  await h.settle(); await h.settle();
  assert.equal(h.calls.send.length, sendsBefore);
  assert.equal(h.flows.get(f2.id).packages[0].state, 'stopped');
  assert.equal(h.flows.get(f2.id).packages[0].stopReason, 'decision_stop');
});

test('C3/C4: rework answer grants +1 rework; config clamps maxVerdictDecisions; exceeding budget or escalating after stop stops package without a board item', async (t) => {
  // Config clamping for maxVerdictDecisions.
  const dir = mkdtempSync(join(tmpdir(), 'flow-cfg-clamp-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const overFile = join(dir, 'over.json');
  writeFileSync(overFile, JSON.stringify({ maxVerdictDecisions: 99 }));
  const clamped = loadFlowConfig({ file: overFile, apiOverride: false, now: AFTER_WINDOW });
  assert.equal(clamped.maxVerdictDecisions, SHIPPED_LIMITS.maxVerdictDecisions);
  assert.equal(clamped.maxVerdictDecisions, 2);
  writeFileSync(overFile, JSON.stringify({ maxVerdictDecisions: 1 }));
  assert.equal(loadFlowConfig({ file: overFile, apiOverride: false, now: AFTER_WINDOW }).maxVerdictDecisions, 1);
  assert.throws(() => validateFlowConfig({ ...clamped, maxVerdictDecisions: -1 }, { apiOverride: false, now: AFTER_WINDOW }), /maxVerdictDecisions_invalid/);

  // Budget = 2, maxRework = 0.
  const h = harness(t, { config: { maxRework: 0, maxVerdictDecisions: 2 } });
  const { flow } = await h.start({ requestId: 'r-budget', title: '手直し付与と起票上限' });
  await h.settle(); await h.settle();
  const sid = h.flows.get(flow.id).packages[0].sessionId;

  // Escalation 1 -> D1; answer rework -> reworkGrants = 1.
  let ev = h.returns(sid, SLIP);
  let [turn] = (await h.pipeline.claim({ caller: MONET, ids: [ev.id] })).events;
  const d1 = await h.pipeline.applyVerdict(turn.id, { verdict: 'rework', note: '1回目の上限', followup: 'try 1' }, { caller: MONET });
  assert.ok(d1.decisionId);
  await h.decisions.answerAsMonet({ id: d1.decisionId, body: { optionIndex: 1 }, reason: '1回追加で手直し' });
  await h.settle(); await h.settle();
  assert.equal(h.flows.get(flow.id).packages[0].reworkGrants, 1);

  // Granted rework 1 runs without raising a board item (0 < 0 + 1).
  ev = h.returns(sid, SLIP);
  [turn] = (await h.pipeline.claim({ caller: MONET, ids: [ev.id] })).events;
  const rw1 = await h.pipeline.applyVerdict(turn.id, { verdict: 'rework', note: '追加枠の手直し1', followup: 'granted 1' }, { caller: MONET });
  assert.equal(rw1.applied, 'rework');
  assert.equal(rw1.decisionId, undefined);
  assert.equal(h.flows.get(flow.id).packages[0].rework, 1);

  // Escalation 2 -> D2 (1 >= 0 + 1, budget count 1 < 2); answer rework -> reworkGrants = 2.
  ev = h.returns(sid, SLIP);
  [turn] = (await h.pipeline.claim({ caller: MONET, ids: [ev.id] })).events;
  const d2 = await h.pipeline.applyVerdict(turn.id, { verdict: 'rework', note: '2回目の上限', followup: 'try 2' }, { caller: MONET });
  assert.ok(d2.decisionId);
  assert.notEqual(d2.decisionId, d1.decisionId);
  await h.decisions.answerAsMonet({ id: d2.decisionId, body: { optionIndex: 1 }, reason: '2回目の追加手直し' });
  await h.settle(); await h.settle();
  assert.equal(h.flows.get(flow.id).packages[0].reworkGrants, 2);

  // Granted rework 2 runs without raising a board item (1 < 0 + 2).
  ev = h.returns(sid, SLIP);
  [turn] = (await h.pipeline.claim({ caller: MONET, ids: [ev.id] })).events;
  const rw2 = await h.pipeline.applyVerdict(turn.id, { verdict: 'rework', note: '追加枠の手直し2', followup: 'granted 2' }, { caller: MONET });
  assert.equal(rw2.applied, 'rework');
  assert.equal(h.flows.get(flow.id).packages[0].rework, 2);

  // Escalation 3 -> budget exhausted (2 >= 2) -> stopped without a 3rd board item.
  const countBefore = h.decisionStore.all().length;
  ev = h.returns(sid, SLIP);
  [turn] = (await h.pipeline.claim({ caller: MONET, ids: [ev.id] })).events;
  const stopped = await h.pipeline.applyVerdict(turn.id, { verdict: 'rework', note: '3回目の上限', followup: 'try 3' }, { caller: MONET });
  assert.equal(stopped.decisionId, undefined);
  assert.equal(stopped.stopped, true);
  assert.equal(stopped.stopReason, 'decision_budget_exhausted');
  assert.equal(h.decisionStore.all().length, countBefore);
  const finalFlow = h.flows.get(flow.id);
  assert.equal(finalFlow.packages[0].state, 'stopped');
  assert.equal(finalFlow.packages[0].stopReason, 'decision_budget_exhausted');
  assert.equal(finalFlow.state, 'failed');
  assert.equal(finalFlow.failure?.code, 'package_stopped');

  // Escalation after a stop answer (even when reopened and verdict count < maxVerdictDecisions) stops with decision_budget_exhausted.
  const h2 = harness(t, { config: { maxRework: 0, maxVerdictDecisions: 2 } });
  const { flow: f2 } = await h2.start({ requestId: 'r-after-stop', title: '停止後再開からの再エスカレーション' });
  await h2.settle(); await h2.settle();
  const sid2 = h2.flows.get(f2.id).packages[0].sessionId;
  let ev2 = h2.returns(sid2, SLIP);
  let [t2] = (await h2.pipeline.claim({ caller: MONET, ids: [ev2.id] })).events;
  const escStop = await h2.pipeline.applyVerdict(t2.id, { verdict: 'rework', note: '上限', followup: 'fix' }, { caller: MONET });
  await h2.decisions.answerAsMonet({ id: escStop.decisionId, body: { optionIndex: 0 }, reason: '一度停止' });
  await h2.settle(); await h2.settle();
  assert.equal(h2.flows.get(f2.id).packages[0].state, 'stopped');

  // Reopen gives 1 rework grant.
  await h2.pipeline.resolvePackage(f2.id, 'wp1', { action: 'reopen', note: '方針を変えて再開します', caller: MONET });
  assert.equal(h2.flows.get(f2.id).packages[0].state, 'running');
  // Spend the 1 rework grant.
  ev2 = h2.returns(sid2, SLIP);
  [t2] = (await h2.pipeline.claim({ caller: MONET, ids: [ev2.id] })).events;
  const grantUsed = await h2.pipeline.applyVerdict(t2.id, { verdict: 'rework', note: '再開後の手直し', followup: 'adjust' }, { caller: MONET });
  assert.equal(grantUsed.applied, 'rework');
  // Next rework hits limit -> since a stop answer already occurred, stops without raising a 2nd board item.
  const decCountBefore = h2.decisionStore.all().length;
  ev2 = h2.returns(sid2, SLIP);
  [t2] = (await h2.pipeline.claim({ caller: MONET, ids: [ev2.id] })).events;
  const postStop = await h2.pipeline.applyVerdict(t2.id, { verdict: 'rework', note: '再度上限', followup: 'again' }, { caller: MONET });
  assert.equal(postStop.decisionId, undefined);
  assert.equal(postStop.stopReason, 'decision_budget_exhausted');
  assert.equal(h2.decisionStore.all().length, decCountBefore);
  assert.equal(h2.flows.get(f2.id).packages[0].state, 'stopped');
});

test('C5: legacy reconcile on tick settles running/blocked/returned packages whose latest applied verdict answer is stop, idempotently, while respecting reopenedAt', async (t) => {
  const h = harness(t);
  const { flow } = await h.start({ requestId: 'r-legacy-flw445', title: '既存フローの停止整合' });
  await h.settle(); await h.settle();
  const reqId = h.flows.get(flow.id).requirementIds[0];

  // Create a legacy stop decision record in decisionStore (like dec_fba4eb3f5d753aac).
  const legacyDec = h.decisionStore.add({
    title: '手直しが収束しません',
    summary: '上限到達',
    options: [
      { label: 'この作業を止めて要件を見直す', recommended: true },
      { label: '直す範囲を絞ってもう一度手直しする', recommended: false },
    ],
    impact: '【任せられる】手直しの上限に達しました',
    requestId: 'legacy-stop-1',
    source: { paseoAgentId: null, sessionId: h.flows.get(flow.id).packages[0].sessionId, name: '実装｜wp1' },
  }).decision;
  await h.decisions.answerAsMonet({ id: legacyDec.id, body: { optionIndex: 0 }, reason: '旧版で停止を選択' });
  const answeredAt = h.decisionStore.get(legacyDec.id).answer.answeredAt;

  // Mutate flow to mimic flw_445d0f8f462e: wp1 running (with legacy applied stop answer, no actions), wp2 waiting after wp1, wp3 running, wp4 returned (with stop answer + later reopenedAt).
  const wp3Sid = 'ses_legacy0000000003';
  const wp4Sid = 'ses_legacy0000000004';
  const wp5Sid = 'ses_legacy0000000005';
  h.rows.set(wp3Sid, { id: wp3Sid, name: '実装｜wp3', phase: 'running', projectId: P, delegate: { sessionId: 'a3' } });
  h.rows.set(wp4Sid, { id: wp4Sid, name: '実装｜wp4', phase: 'running', projectId: P, delegate: { sessionId: 'a4' } });
  h.rows.set(wp5Sid, { id: wp5Sid, name: '実装｜wp5', phase: 'running', projectId: P, delegate: { sessionId: 'a5' } });
  const reopenedLater = new Date(Date.parse(answeredAt) + 60_000).toISOString();
  h.flows.update(flow.id, (draft) => {
    draft.state = 'dispatching';
    const base = structuredClone(draft.packages[0]);
    draft.packages.push(
      { ...base, id: 'wp2', title: '後続', sessionId: null, state: 'waiting', after: ['wp1'], rework: 0 },
      { ...base, id: 'wp3', title: '並列稼働', sessionId: wp3Sid, state: 'running', after: [], rework: 0 },
      { ...base, id: 'wp4', title: '再開済み', sessionId: wp4Sid, state: 'running', after: [], rework: 2, reopenedAt: reopenedLater },
      { ...base, id: 'wp5', title: '返却状態', sessionId: wp5Sid, state: 'returned', after: [], rework: 2 },
    );
    draft.decisions.push(
      { key: 'verdict:legacy1', purpose: 'verdict', packageId: 'wp1', id: legacyDec.id, title: '手直しが収束しません',
        options: ['直す範囲を絞ってもう一度手直しする', 'この作業を止めて要件を見直す'], recommended: 1,
        answer: 'この作業を止めて要件を見直す', answeredBy: 'monet', applied: `${legacyDec.id}:1` },
      { key: 'verdict:legacy4', purpose: 'verdict', packageId: 'wp4', id: legacyDec.id, title: '手直しが収束しません',
        options: ['直す範囲を絞ってもう一度手直しする', 'この作業を止めて要件を見直す'], recommended: 1,
        answer: 'この作業を止めて要件を見直す', answeredBy: 'monet', applied: `${legacyDec.id}:1` },
      { key: 'verdict:legacy5', purpose: 'verdict', packageId: 'wp5', id: legacyDec.id, title: '手直しが収束しません',
        options: ['直す範囲を絞ってもう一度手直しする', 'この作業を止めて要件を見直す'], recommended: 1,
        answer: 'この作業を止めて要件を見直す', answeredBy: 'monet', applied: `${legacyDec.id}:1` },
    );
  });
  h.requirements.update(P, reqId, { status: 'awaiting_decision' }, 'bridge');

  const sendsBefore = h.calls.send.length;
  const decisionsBefore = h.decisionStore.all().length;

  await h.settle();
  const after1 = h.flows.get(flow.id);
  assert.equal(after1.state, 'dispatching', 'open sibling wp3 keeps flow open');
  assert.equal(after1.packages.find((p) => p.id === 'wp1').state, 'stopped');
  assert.equal(after1.packages.find((p) => p.id === 'wp1').stopReason, 'decision_stop');
  assert.equal(after1.packages.find((p) => p.id === 'wp5').state, 'stopped');
  assert.equal(after1.packages.find((p) => p.id === 'wp4').state, 'running', 'reopenedAt later than stop answer is preserved');
  assert.equal(after1.packages.find((p) => p.id === 'wp3').state, 'running');
  assert.equal(h.requirements.get(P, reqId).status, 'in_progress');
  assert.equal(h.calls.send.length, sendsBefore);
  assert.equal(h.decisionStore.all().length, decisionsBefore);

  // Second tick is idempotent.
  const eventsBefore = h.inbox.list({ kind: 'flow.step', limit: 50 }).length;
  await h.settle();
  assert.equal(h.inbox.list({ kind: 'flow.step', limit: 50 }).length, eventsBefore);
  assert.equal(h.flows.get(flow.id).packages.find((p) => p.id === 'wp1').state, 'stopped');
  assert.equal(h.flows.get(flow.id).packages.find((p) => p.id === 'wp4').state, 'running');
});

test('C6: Monet-only resolve route & CLI reopen and waive; waive unlocks dependents, preserves requirement completion rules, and lists residual in flow report', async (t) => {
  const h = harness(t, { config: { maxRework: 0 } });
  const { flow } = await h.start({ requestId: 'r-resolve-c6', title: '再開と免除の操作' });
  await h.settle(); await h.settle();
  const reqId = h.flows.get(flow.id).requirementIds[0];
  const wp1Sid = h.flows.get(flow.id).packages[0].sessionId;

  // Add dependent wp2 (after wp1) so waive unblocks it.
  h.flows.update(flow.id, (draft) => {
    const base = structuredClone(draft.packages[0]);
    draft.packages.push({ ...base, id: 'wp2', title: '後続パッケージ', sessionId: null, state: 'waiting', after: ['wp1'], rework: 0, task: null });
  });

  // Stop wp1 via verdict decision.
  const ev1 = h.returns(wp1Sid, SLIP);
  const [t1] = (await h.pipeline.claim({ caller: MONET, ids: [ev1.id] })).events;
  const esc = await h.pipeline.applyVerdict(t1.id, { verdict: 'rework', note: '上限', followup: 'fix' }, { caller: MONET });
  await h.decisions.answerAsMonet({ id: esc.decisionId, body: { optionIndex: 0 }, reason: '一旦停止' });
  await h.settle(); await h.settle();
  assert.equal(h.flows.get(flow.id).packages.find((p) => p.id === 'wp1').state, 'stopped');
  assert.equal(h.flows.get(flow.id).state, 'failed');
  assert.equal(h.flows.get(flow.id).failure?.code, 'package_stopped');

  // Auth guard: missing or invalid bearer refused with 403 monet_caller_required.
  for (const token of [null, 'x'.repeat(43)]) {
    await assert.rejects(
      h.callRoute('POST', `/v1/flows/${flow.id}/packages/wp1/resolve`, { action: 'reopen', note: '再開する' }, token),
      (err) => err.status === 403 && err.code === 'monet_caller_required',
    );
  }
  // English-only note refused with 422 owner_surface_language.
  await assert.rejects(
    h.callRoute('POST', `/v1/flows/${flow.id}/packages/wp1/resolve`, { action: 'reopen', note: 'reopen in english only' }),
    (err) => err.status === 422 && err.code === 'owner_surface_language',
  );

  // CLI reopen via note-file.
  const post = async (path, body) => (await h.callRoute('POST', path, body)).data;
  const runCli = async (positional, flags, stdinText = null) => {
    const lines = [];
    const orig = console.log;
    console.log = (line) => lines.push(line);
    try {
      const code = await flowCommand(positional, flags, {
        stateDir: h.dir,
        post,
        stdin: async () => Buffer.from(stdinText ?? ''),
      });
      return { code, out: JSON.parse(lines.at(-1)) };
    } finally {
      console.log = orig;
    }
  };
  const noteFile = join(h.dir, 'reopen-note.txt');
  writeFileSync(noteFile, '前提を整理したので再実行してください');
  const reopened = await runCli(['package', flow.id, 'wp1'], { reopen: true, 'note-file': noteFile });
  assert.equal(reopened.code, 0);
  assert.equal(reopened.out.ok, true);
  assert.equal(reopened.out.data.package.state, 'running');
  assert.ok(reopened.out.data.package.reopenedAt);
  assert.equal(reopened.out.data.package.reworkGrants, 1);
  assert.equal(reopened.out.data.messageId, `${flow.id}:wp1:reopen:1`);
  assert.equal(h.calls.send.at(-1).messageId, `${flow.id}:wp1:reopen:1`);
  assert.equal(h.calls.send.at(-1).text, '前提を整理したので再実行してください');
  assert.notEqual(h.flows.get(flow.id).state, 'failed');

  // Reconcile tick after reopen must NOT re-stop wp1.
  await h.settle();
  assert.equal(h.flows.get(flow.id).packages.find((p) => p.id === 'wp1').state, 'running');

  // Re-stop wp1 via budget exhaustion, then waive via CLI stdin (`--note-file -`).
  let ev = h.returns(wp1Sid, SLIP);
  let [turn] = (await h.pipeline.claim({ caller: MONET, ids: [ev.id] })).events;
  await h.pipeline.applyVerdict(turn.id, { verdict: 'rework', note: '追加枠消化', followup: 'one more' }, { caller: MONET });
  ev = h.returns(wp1Sid, SLIP);
  [turn] = (await h.pipeline.claim({ caller: MONET, ids: [ev.id] })).events;
  const stoppedAgain = await h.pipeline.applyVerdict(turn.id, { verdict: 'rework', note: '再度上限', followup: 'again' }, { caller: MONET });
  assert.equal(stoppedAgain.stopReason, 'decision_budget_exhausted');
  assert.equal(h.flows.get(flow.id).packages.find((p) => p.id === 'wp1').state, 'stopped');

  const waived = await runCli(['package', flow.id, 'wp1'], { waive: true, 'note-file': '-' }, '上限設定は反映済みのため後続へ進める');
  assert.equal(waived.code, 0);
  assert.equal(waived.out.ok, true);
  assert.equal(waived.out.data.package.state, 'waived');
  // Requirement completion rules unchanged: waive alone does NOT complete the requirement.
  assert.notEqual(h.requirements.get(P, reqId).status, 'completed');
  // Waive satisfies `after`, so wp2 is now dispatched and running!
  await h.settle();
  const afterWaive = h.flows.get(flow.id);
  const wp2 = afterWaive.packages.find((p) => p.id === 'wp2');
  assert.equal(wp2.state, 'running');
  assert.ok(wp2.sessionId);

  // Verify wp2 with all acceptance items passed -> requirement completes and flow report lists wp1 in residual.
  const ev2 = h.returns(wp2.sessionId, SLIP);
  const [turn2] = (await h.pipeline.claim({ caller: MONET, ids: [ev2.id] })).events;
  const done2 = await h.pipeline.applyVerdict(turn2.id, verified(turn2.packet.acceptance.map((a) => a.id)), { caller: MONET });
  assert.equal(done2.requirement, 'completed');
  assert.equal(done2.flow.state, 'reported');
  assert.match(done2.flow.report.residual, /wp1/);
  assert.match(done2.flow.report.residual, /上限設定は反映済み/);

  // Shell CLI parses --waive / --reopen flags properly and enforces Monet credential.
  const env = { ...process.env, LAA_BRIDGE_STATE_DIR: h.dir };
  delete env.LAA_BRIDGE_MONET_TOKEN;
  const shellOut = spawnSync(process.execPath, [CLI, 'flow', 'package', flow.id, 'wp1', '--waive', '--note-file', '-'], {
    env, encoding: 'utf8', input: 'テスト免除', timeout: 10_000,
  });
  assert.equal(shellOut.status, 1, shellOut.stderr);
  assert.equal(JSON.parse(shellOut.stdout).error, 'monet_caller_required');
});

test('C7: runnable command filter, sibling_scope handback with verifyPrompt guidance, and advisorTask rule', async (t) => {
  const tmp = mkdtempSync(join(tmpdir(), 'c7-exec-'));
  t.after(() => rmSync(tmp, { recursive: true, force: true }));
  const execPath = join(tmp, 'ok.sh');
  const plainPath = join(tmp, 'plain.txt');
  writeFileSync(execPath, '#!/bin/sh\nexit 0\n');
  chmodSync(execPath, 0o755);
  writeFileSync(plainPath, 'not executable\n');

  // C7(a): prose checks become human_visual; runnable commands stay command.
  assert.equal(isRunnableCommand('退避前後の空き容量を確認する'), false);
  assert.equal(isRunnableCommand('node -v # 日本語コメントは外にある'), false);
  assert.equal(isRunnableCommand('Verify the UI renders cleanly'), false);
  assert.equal(isRunnableCommand('cd /tmp && nonexistent_cmd_12345'), false);
  assert.equal(isRunnableCommand('FOO=1 nonexistent_cmd_12345'), false);
  assert.equal(isRunnableCommand(plainPath), false);
  assert.equal(isRunnableCommand('/no/such/binary/here'), false);

  assert.equal(isRunnableCommand('true'), true);
  assert.equal(isRunnableCommand('cd /tmp && FOO=1 BAR="a b" node -e "console.log(\'日本語OK\')"'), true);
  assert.equal(isRunnableCommand('grep -q "完了" /etc/hosts'), true);
  assert.equal(isRunnableCommand(execPath), true);
  assert.equal(isRunnableCommand(`cd /tmp && ${execPath}`), true);

  assert.equal(fromAcceptance({ id: 'a1', text: '表示確認', check: '画面で目視確認する' }).type, 'human_visual');
  assert.equal(fromAcceptance({ id: 'a2', text: 'テスト', check: 'cd /tmp && node -v' }).type, 'command');
  // Requirement with only prose checks produces empty gateChecks (gate skipped).
  assert.deepEqual(gateChecks({ status: 'in_progress', acceptance: [{ id: 'a1', text: '確認', check: '返却票に結果があること' }] }), []);

  // C7(b): advisory handback when another package of the same requirement is not verified.
  const h = harness(t, { config: { maxRework: 2, guards: { multiStageVerify: { enabled: true } } }, verifyGate: 'inline' });
  const { flow } = await h.start({ requestId: 'r-sibling-scope', title: '並列パッケージの機械検証範囲' });
  await h.settle(); await h.settle();
  const reqId = h.flows.get(flow.id).requirementIds[0];
  h.requirements.update(P, reqId, {
    acceptance: [
      { id: 'a1', text: 'wp1の項目', check: 'true', status: 'open' },
      { id: 'a2', text: 'wp2の項目', check: 'exit 1', status: 'open' },
    ],
  }, 'bridge');
  h.flows.update(flow.id, (draft) => {
    const base = structuredClone(draft.packages[0]);
    draft.packages.push({ ...base, id: 'wp2', title: '兄弟パッケージ', sessionId: null, state: 'waiting', after: ['wp1'], rework: 0 });
  });
  const wp1Sid = h.flows.get(flow.id).packages[0].sessionId;
  const sendsBefore = h.calls.send.length;
  const ev = h.returns(wp1Sid, SLIP);
  await h.pipeline.idle();

  // Handed back to Monet with state advisory and pendingPackages: no automatic rework and no rework count!
  const storedEv = h.inbox.get(ev.id);
  assert.equal(storedEv.handler, 'monet');
  assert.equal(storedEv.state, 'new');
  assert.equal(storedEv.packet.verification.state, 'advisory');
  assert.deepEqual(storedEv.packet.verification.pendingPackages, ['wp2']);
  assert.equal(h.calls.send.length, sendsBefore);
  assert.equal(h.flows.get(flow.id).packages[0].rework, 0);

  // Claim prompt instructs Monet that the advisory gate is non-binding and to run the package's own checks.
  const [claimed] = (await h.pipeline.claim({ caller: MONET, ids: [ev.id] })).events;
  assert.match(claimed.prompt, /advisory/);
  assert.match(claimed.prompt, /own automated checks/i);

  // Once sibling wp2 is verified, mechanical failure triggers normal code rework.
  h.flows.setPackage(flow.id, 'wp2', (draft) => { draft.state = 'verified'; });
  await h.pipeline.applyVerdict(claimed.id, { verdict: 'noted', note: '次へ進む' }, { caller: MONET });
  const evAfter = h.returns(wp1Sid, SLIP);
  await h.pipeline.idle();
  assert.equal(h.inbox.get(evAfter.id).state, 'acked');
  assert.equal(h.inbox.get(evAfter.id).verdict?.verdict, 'rework');
  assert.equal(h.flows.get(flow.id).packages[0].rework, 1);

  // C7(c): advisorTask instructs adviser that check must be a shell command exiting 0 from /Users/laa or empty.
  const cfg = { ...loadFlowConfig({ file: join(h.dir, 'override.json'), apiOverride: false, now: AFTER_WINDOW }), now: AFTER_WINDOW };
  const task = advisorTask({ flow: h.flows.get(flow.id), config: cfg });
  assert.match(task.prompt, /shell command.*exits 0 from \/Users\/laa/i);
  assert.match(task.prompt, /left empty/i);
});

test('C8/C9: raiseDecision passes origin metadata as 3rd arg to decisionStore.add; settled.mjs settles stopped and waived packages', async (t) => {
  const origins = [];
  const h = harness(t, { config: { maxRework: 0 }, spyDecisionAdd: ({ extra }) => origins.push(extra) });

  // 1) Design decision origin.
  const { flow: fDesign } = await h.start({ requestId: 'r-origin-design', size: 'M', dryStaff: true });
  await h.settle(); await h.settle();
  const advSid = h.flows.get(fDesign.id).advisor.sessionId;
  h.returns(advSid, [
    '```json',
    JSON.stringify({
      schema: 'laa.design.v1',
      summary: '設計確認',
      requirements: [{ title: '件数を出す', details: '詳細', acceptance: [{ id: 'a1', text: '確認できる', check: null }] }],
      packages: [{ id: 'wp1', requirement: 0, title: '実装', profile: 'neon-high', repo: null, owns: [], after: [], purpose: 'p', completion: 'c', scope: 's', prompt: 'do' }],
      risks: [],
      ownerDecisions: [{ title: '設計確認', summary: '案を選ぶ', options: ['案A', '案B'], recommended: 0, impact: '【任せられる】設計' }],
    }),
    '```',
  ].join('\n'));
  await h.settle(); await h.settle();
  assert.deepEqual(origins.at(-1), { origin: { kind: 'flow', purpose: 'design', flowId: fDesign.id, packageId: null } });

  // 2) Verdict decision origin.
  const { flow: fVerdict } = await h.start({ requestId: 'r-origin-verdict', size: 'S', dryStaff: true });
  await h.settle(); await h.settle();
  const sid = h.flows.get(fVerdict.id).packages[0].sessionId;
  const ev = h.returns(sid, SLIP);
  const [turn] = (await h.pipeline.claim({ caller: MONET, ids: [ev.id] })).events;
  const esc = await h.pipeline.applyVerdict(turn.id, { verdict: 'rework', note: '上限', followup: 'fix' }, { caller: MONET });
  assert.deepEqual(origins.at(-1), { origin: { kind: 'flow', purpose: 'verdict', flowId: fVerdict.id, packageId: 'wp1' } });

  // 3) Unverified decision origin (exhaust inbox attempts on a fresh flow with no open decision).
  const { flow: fUnverified } = await h.start({ requestId: 'r-origin-unverified', size: 'S', dryStaff: true });
  await h.settle(); await h.settle();
  const sidU = h.flows.get(fUnverified.id).packages[0].sessionId;
  const evU = h.returns(sidU, SLIP);
  await h.pipeline.claim({ caller: MONET, ids: [evU.id] });
  h.clock.now += 20_000;
  await h.pipeline.claim({ caller: MONET, ids: [evU.id] });
  h.clock.now += 20_000;
  await h.pipeline.claim({ caller: MONET, ids: [evU.id] });
  assert.deepEqual(origins.at(-1), { origin: { kind: 'flow', purpose: 'unverified', flowId: fUnverified.id, packageId: 'wp1' } });

  // C9: settledFlowDecisions marks open verdict items on stopped and waived packages as package_settled, leaving blocked open.
  const records = [
    { id: 'dec_0000000000000001', status: 'open' },
    { id: 'dec_0000000000000002', status: 'open' },
    { id: 'dec_0000000000000003', status: 'open' },
  ];
  const flows = [{
    id: 'flw_111111111111',
    projectId: P,
    state: 'awaiting_decision',
    packages: [
      { id: 'wp1', state: 'stopped', requirementId: 'req_1' },
      { id: 'wp2', state: 'waived', requirementId: 'req_1' },
      { id: 'wp3', state: 'blocked', requirementId: 'req_1' },
    ],
    decisions: [
      { id: 'dec_0000000000000001', purpose: 'verdict', packageId: 'wp1', answer: null },
      { id: 'dec_0000000000000002', purpose: 'verdict', packageId: 'wp2', answer: null },
      { id: 'dec_0000000000000003', purpose: 'verdict', packageId: 'wp3', answer: null },
    ],
  }];
  const settled = settledFlowDecisions({ records, flows, events: [] });
  assert.equal(settled.get('dec_0000000000000001'), 'package_settled');
  assert.equal(settled.get('dec_0000000000000002'), 'package_settled');
  assert.equal(settled.has('dec_0000000000000003'), false);
  assert.ok(esc.decisionId);
});

test('media link guard in pipeline raiseDecision: rejects invalid owner video verdict without acking inbox event or creating decision, and accepts valid direct link', async (t) => {
  const VALID_ID = '1yBxE8larDBpweWBT3rDbXr8lri4XjQFd';
  const VALID_URL = `hortensia://drive?account=workspace&id=${VALID_ID}&kind=file`;
  const h = harness(t);
  const { flow } = await h.start({ requestId: 'r-video-guard', title: 'PR動画の最終確認' });
  await h.settle(); await h.settle();
  const sid = h.flows.get(flow.id).packages[0].sessionId;
  const ev = h.returns(sid, SLIP);
  const [turn] = (await h.pipeline.claim({ caller: MONET, ids: [ev.id] })).events;

  const badDecisions = [
    {
      title: 'PR動画の最終採用',
      summary: `動画を確認してください: https://drive.google.com/file/d/${VALID_ID}/view`,
      options: ['採用する', '作り直す'],
      recommended: 0,
      impact: '【必ず社長：最終採用】PR動画の本番採用',
    },
    {
      title: 'PR動画の最終採用',
      summary: `フォルダのみ: hortensia://drive?account=workspace&id=${VALID_ID}&kind=folder`,
      options: ['採用する', '作り直す'],
      recommended: 0,
      impact: '【必ず社長：最終採用】PR動画の本番採用',
    },
    {
      title: 'PR動画の最終採用',
      summary: `account省略: hortensia://drive?id=${VALID_ID}&kind=file`,
      options: ['採用する', '作り直す'],
      recommended: 0,
      impact: '【必ず社長：最終採用】PR動画の本番採用',
    },
    {
      title: 'PR動画の最終採用',
      summary: `ローカル参照: /Users/laa/work/pr.mp4\n${VALID_URL}`,
      options: ['採用する', '作り直す'],
      recommended: 0,
      impact: '【必ず社長：最終採用】PR動画の本番採用',
    },
  ];

  for (const decision of badDecisions) {
    await assert.rejects(
      () => h.pipeline.applyVerdict(turn.id, { verdict: 'needs_owner', note: '動画確認を依頼', decision }, { caller: MONET }),
      (err) => err instanceof BridgeError && err.status === 422 && err.code === 'decision_media_link_invalid',
    );
    // Inbox event remains unacked and no broken board decision was persisted.
    assert.notEqual(h.inbox.get(ev.id).state, 'acked');
    assert.equal(h.decisionStore.all().length, 0);
  }

  // Valid direct hortensia://drive kind=file link succeeds and acks the inbox event.
  const ok = await h.pipeline.applyVerdict(turn.id, {
    verdict: 'needs_owner',
    note: '動画確認を依頼',
    decision: {
      title: 'PR動画の最終採用',
      summary: `動画を確認してください。\n[PR動画を見る](${VALID_URL})`,
      options: ['採用する', '作り直す'],
      recommended: 0,
      impact: '【必ず社長：最終採用】PR動画の本番採用',
    },
  }, { caller: MONET });
  assert.ok(ok.decisionId);
  assert.equal(h.inbox.get(ev.id).state, 'acked');
  assert.equal(h.decisionStore.all().length, 1);
  assert.equal(h.decisionStore.get(ok.decisionId).category, 'owner');

  // Non-video owner verdict still succeeds with no Drive link.
  const { flow: fText } = await h.start({ requestId: 'r-non-video-owner', title: '公開承認の確認' });
  await h.settle(); await h.settle();
  const sidText = h.flows.get(fText.id).packages[0].sessionId;
  const evText = h.returns(sidText, SLIP);
  const [turnText] = (await h.pipeline.claim({ caller: MONET, ids: [evText.id] })).events;
  const okText = await h.pipeline.applyVerdict(turnText.id, {
    verdict: 'needs_owner',
    note: '公開承認を依頼',
    decision: {
      title: 'LP公開の承認',
      summary: 'ステージング確認が完了しました。https://laa-inc.com/preview を確認のうえ公開を承認してください。',
      options: ['公開する', '保留する'],
      recommended: 0,
      impact: '【必ず社長：公開】本番公開',
    },
  }, { caller: MONET });
  assert.ok(okText.decisionId);
  assert.equal(h.inbox.get(evText.id).state, 'acked');
});
