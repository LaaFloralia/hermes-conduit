// The requirement flow end to end with fake runners: real project, decision,
// flow and inbox stores in a throwaway directory; staff one-shots and Work
// sessions are stubs that record what they were asked.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createProjectStore } from '../src/routes/projects.mjs';
import { projectRequirements } from '../src/routes/project-requirements.mjs';
import { createDecisionStore } from '../src/decisions/store.mjs';
import { createDecisionService } from '../src/decisions/service.mjs';
import { createFindingStore } from '../src/findings/store.mjs';
import { createCompletionReporter } from '../src/notify/completion-report.mjs';
import { createMonetInbox } from '../src/monet/inbox.mjs';
import { geminiApiOverrideActive } from '../src/sessions/gemini-api-override.mjs';
import { loadFlowConfig } from '../src/flow/config.mjs';
import { createFlowPipeline } from '../src/flow/pipeline.mjs';
import { createSupervisorWaker } from '../src/flow/wire.mjs';
import { advisorTask } from '../src/flow/prompts.mjs';
import { createFlowRequirements } from '../src/flow/requirements.mjs';
import { createFlowStore } from '../src/flow/store.mjs';

const P = 'prj_aaaaaaaaaaaa';
const T0 = Date.parse('2026-11-28T09:00:00.000Z');
const MONET = { kind: 'monet' };
const ROSTER = `roles:
  - id: cto
    name: Ada
    company: { seat: member, work: [implementation], lens: "実現性" }
  - id: cpo
    name: Kepler
    company: { seat: member, work: [normal_parent], lens: "順番" }
  - id: cfo
    name: Morgan
    company: { seat: member, work: [judgment], lens: "費用" }
    confidential: true
`;
const SLIP = 'RESULT: done\nCHANGED: bridge/src/x.mjs — abc1234\nVERIFIED: node --test — 3 pass\nRESIDUAL: none\nNEEDS_OWNER: none';
const designReply = (over = {}) => `設計しました。\n\`\`\`json\n${JSON.stringify({ schema: 'laa.design.v1', summary: '件数を一覧に出す',
  staffSynthesis: [
    { role: 'cfo', decision: 'adopted', rationale: '費用影響なしを確認して採用' },
    { role: 'cto', decision: 'adopted', rationale: 'BridgeとUIの責務分離を採用' },
    { role: 'cpo', decision: 'modified', rationale: '既存依頼との重複を除き依存順を確定' },
  ],
  requirements: [{ title: '件数を出す', details: '一覧の見出しに件数', acceptance: [{ id: 'a1', text: '見出しに件数が出る', check: '一覧を開く' }, { id: 'a2', text: 'テストが通る', check: 'node --test' }] }],
  packages: [
    { id: 'wp1', requirement: 0, title: 'Bridge｜件数を返す', profile: 'opus-medium', repo: '/Users/laa/dev/hermes-conduit', owns: ['bridge/src/x.mjs'], after: [], purpose: 'p1', completion: 'c1', scope: 's1', prompt: 'do wp1' },
    { id: 'wp2', requirement: 0, title: 'アプリ｜件数を表示', profile: 'swe-high', repo: null, owns: ['Conduit/x.swift'], after: ['wp1'], purpose: 'p2', completion: 'c2', scope: 's2', prompt: 'do wp2' },
  ], risks: [], ownerDecisions: [], ...over })}\n\`\`\``;

function harness(t, { config: over = {}, claudeMax, staff = null, reporterFails = false, followupStore = null, log = null } = {}) {
  const dir = mkdtempSync(join(tmpdir(), 'flow-pipeline-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const clock = { now: T0 };
  const now = () => clock.now;
  const iso = () => new Date(clock.now).toISOString();
  writeFileSync(join(dir, 'roster.yaml'), ROSTER);
  writeFileSync(join(dir, 'override.json'), JSON.stringify({ retryMs: 0, staff: { rosterFile: join(dir, 'roster.yaml') }, ...over }));
  const config = () => loadFlowConfig({ file: join(dir, 'override.json'), ...(claudeMax !== undefined ? { claudeMax } : {}) });
  assert.deepEqual(config().problems, []);
  const projects = createProjectStore({ file: join(dir, 'projects.json'), now });
  projects.mutate((all) => { all[P] = { id: P, name: '案件A', nameSource: 'owner', version: 1, createdAt: iso(), updatedAt: iso(), requirements: [] }; });
  const rows = new Map();
  const sessionStore = { get: (id) => (rows.has(id) ? structuredClone(rows.get(id)) : null), all: () => [...rows.values()].map((row) => structuredClone(row)) };
  const decisionStore = createDecisionStore({ dir, now });
  const decisions = createDecisionService({ store: decisionStore, sessionStore, notify: null, now });
  const inbox = createMonetInbox({ dir, now, leaseMs: config().inbox.leaseMs, maxAttempts: config().inbox.maxAttempts });
  const flows = createFlowStore({ dir, now });
  const requirements = createFlowRequirements({ projects, now });
  const calls = { staff: [], start: [], send: [], stop: [], archive: [], reports: [] };
  const replies = new Map();
  const failStart = new Map();
  const runners = {
    async runStaff({ member, prompt }) {
      calls.staff.push({ role: member.role, prompt });
      return staff ? staff(member) : { state: 'done', ms: 5, position: 'go', evidence: '', risk: `${member.role}のリスク`, alternative: 'none', ask: 'none', scope: `${member.role}の範囲`, acceptance: [`${member.role}が確認できる`] };
    },
    async startSession(input) {
      calls.start.push(structuredClone(input));
      const code = failStart.get(input.profile) ?? failStart.get(input.requestId);
      if (code) {
        const spec = typeof code === 'object' ? code : { code };
        const error = new Error(spec.code);
        error.message = spec.code;
        if (spec.retryAt) error.retryAt = spec.retryAt;
        if (spec.details) error.details = spec.details;
        throw error;
      }
      const id = `ses_${createHash('sha256').update(input.requestId).digest('hex').slice(0, 16)}`;
      const created = !rows.has(id);
      if (created) rows.set(id, { id, name: input.name, phase: 'running', projectId: input.projectId, profile: input.profile, delegate: { origin: 'laa-bridge', sessionId: `agent-${id}` }, attentionTimestamp: null });
      return { sessionId: id, created };
    },
    async lastReply(id) { return replies.get(id) ?? ''; },
    async send(input) { calls.send.push(input); return { queued: false }; },
    async stop(id) { calls.stop.push(id); },
    async archive(id) {
      calls.archive.push(id);
      const row = rows.get(id);
      if (row) row.archivedAt = iso();
    },
  };
  const reporter = createCompletionReporter({ resolveCaller: (c) => (c === MONET ? MONET : null), readProject: (id) => projects.get(id),
    readOpenDecisions: () => decisionStore.all(), readSessions: () => sessionStore.all(), now,
    notify: async (event) => { if (reporterFails) return { delivered: false, reason: typeof reporterFails === 'string' ? reporterFails : 'delivery_unavailable' };
      if (calls.reports.some((sent) => sent.dedupeKey === event.dedupeKey)) return { delivered: false, reason: 'duplicate' };
      calls.reports.push(event); return { delivered: true }; } });
  const make = () => createFlowPipeline({ flows, inbox, requirements, projects, sessionStore, decisionStore, decisions, followupStore, runners, config, reporter, now, log });
  const pipeline = make();
  // A Work session ends its turn: the row changes and the session service reports the transition.
  const returns = (sessionId, text, { phase = 'awaiting_review', through = pipeline } = {}) => {
    clock.now += 1000;
    const row = rows.get(sessionId);
    Object.assign(row, { phase, attentionTimestamp: iso() });
    replies.set(sessionId, text);
    return through.onTransition({ previous: 'running', current: structuredClone(row) });
  };
  const settle = async (through = pipeline) => { await through.idle(); await through.tick(); await through.idle(); };
  return { dir, clock, config, projects, rows, decisionStore, decisions, inbox, flows, requirements, calls, replies, failStart, pipeline, make, returns, settle,
    requirementsOf: () => projectRequirements(projects.get(P)),
    start: (body = {}, through = pipeline) => through.start({ projectId: P, requestId: 'r1', title: 'Work一覧に件数を出す', details: 'アプリの一覧の見出しに件数', size: 'S', ...body }) };
}
const verified = (ids, note = '実物と照合して確認') => ({ verdict: 'verified', note, acceptance: ids.map((id) => ({ id, status: 'passed', note: '確認済み' })) });

test('isolated candidate releases only its integration dependency; actual acceptance remains mandatory', async (t) => {
  const h = harness(t);
  const { flow } = await h.start({ size: 'M', dryStaff: true });
  await h.settle();
  h.returns(h.flows.get(flow.id).advisor.sessionId, designReply());
  await h.settle(); await h.settle();
  const initial = h.flows.get(flow.id).packages[0];
  h.returns(initial.sessionId, SLIP);
  const [turn] = (await h.pipeline.claim({ caller: MONET })).events;
  assert.equal(turn.packet.integrationTarget, 'wp2');
  assert.match(turn.prompt, /candidate_ready/);
  const vote = { verdict: 'candidate_ready', note: '候補の変更と試験結果を照合', stages: {
    stage1: { status: 'passed', command: 'node --test', evidence: '3/3' },
    stage2: { status: 'passed', basis: 'observed', checkedItems: ['wp1'], evidence: 'candidate abc1234: inspected the API response and tests' },
    stage3: { status: 'passed', verifierRoute: 'pi-gpt-6.3-astra-max' },
  } };
  await assert.rejects(h.pipeline.applyVerdict(turn.id, vote), { code: 'candidate_not_transferable' });
  await assert.rejects(h.pipeline.applyVerdict(turn.id, { ...vote, acceptance: [] }, { caller: MONET }), { code: 'verdict_invalid' });
  await assert.rejects(h.pipeline.applyVerdict(turn.id, { ...vote, stages: {} }, { caller: MONET }), { code: 'candidate_evidence_required' });
  if (initial.profile.includes('astra')) vote.stages.stage3.verifierRoute = 'pi-neon-high';
  const handoff = await h.pipeline.applyVerdict(turn.id, vote, { caller: MONET });
  assert.equal(handoff.applied, 'candidate_ready');
  assert.equal(h.requirementsOf()[0].status, 'in_progress');
  assert.ok(h.requirementsOf()[0].acceptance.every((a) => a.status === 'open'));
  assert.equal(h.calls.reports.length, 0);
  const [first, last] = h.flows.get(flow.id).packages;
  assert.equal(first.state, 'returned');
  assert.equal(last.state, 'running');
  h.returns(last.sessionId, SLIP);
  const [end] = (await h.pipeline.claim({ caller: MONET })).events;
  assert.equal(end.packet.candidateInputs[0].id, first.id);
  assert.equal(end.packet.candidateInputs[0].hash, 'abc1234');
  assert.match(last.task.prompt, /wp1@abc1234/);
  assert.doesNotMatch(last.task.prompt, /inspected the API response|already verified/);
  assert.match(end.prompt, /wp1@abc1234/);
  assert.doesNotMatch(end.prompt, /candidate_ready/);
  await assert.rejects(h.pipeline.applyVerdict(end.id, vote, { caller: MONET }), { code: 'candidate_not_transferable' });
  const integrated = { ...verified(['a1', 'a2']), stages: structuredClone(vote.stages) };
  integrated.stages.stage3.verifierRoute = last.profile.includes('astra') ? 'pi-neon-high' : 'pi-gpt-6.3-astra-max';
  integrated.stages.stage2.evidence = 'observed the integrated API count in the list header';
  await assert.rejects(h.pipeline.applyVerdict(end.id, integrated, { caller: MONET }), { code: 'candidate_inputs_unchecked' });
  integrated.stages.stage2.checkedItems = ['wp1@abc1234', 'count in header'];
  await assert.rejects(h.pipeline.applyVerdict(end.id, { ...integrated, ...verified(['a1']) }, { caller: MONET }), { code: 'acceptance_open' });
  h.rows.get(first.sessionId).favorite = true;
  await assert.rejects(h.pipeline.applyVerdict(end.id, integrated, { caller: MONET }), { code: 'candidate_changed' });
  h.rows.get(first.sessionId).favorite = false;
  h.rows.get(last.sessionId).paused = true;
  await assert.rejects(h.pipeline.applyVerdict(end.id, integrated, { caller: MONET }), { code: 'candidate_changed' });
  h.rows.get(last.sessionId).paused = false;
  assert.equal(h.requirementsOf()[0].status, 'in_progress');
  await h.pipeline.applyVerdict(end.id, integrated, { caller: MONET });
  assert.equal(h.requirementsOf()[0].status, 'completed');
  assert.equal(h.flows.get(flow.id).packages[0].integratedBy, last.id);
  assert.equal(h.calls.reports.length, 1);
});

test('a noted idle package gets exactly one evidence recheck, not a fake running worker or a retry storm', async (t) => {
  const h = harness(t);
  const { flow } = await h.start();
  await h.settle();
  await h.settle();
  const sid = h.flows.get(flow.id).packages[0].sessionId;
  h.returns(sid, SLIP);
  const [{ id }] = (await h.pipeline.claim({ caller: MONET })).events;
  await h.pipeline.applyVerdict(id, { verdict: 'noted' }, { caller: MONET });
  h.clock.now += 11 * 60_000;
  for (const guard of [{ favorite: true }, { paused: true }, { stopRequestedAt: 'hold' }, { queued: 1 }, { daemonStatus: 'running' }]) {
    Object.assign(h.rows.get(sid), guard);
    await h.settle();
    assert.equal(h.inbox.list({ state: 'new' }).length, 0);
    delete h.rows.get(sid)[Object.keys(guard)[0]];
  }
  await h.settle();
  await h.settle(h.make());
  const events = (await h.pipeline.claim({ caller: MONET })).events;
  assert.equal(events.length, 1);
  assert.equal(events[0].packet.packageCheckFor, id);
  assert.equal(h.flows.get(flow.id).packages[0].state, 'returned');
  assert.equal(h.inbox.get(id).verdict.verdict, 'noted');
  await assert.rejects(h.pipeline.applyVerdict(events[0].id, { verdict: 'noted' }, { caller: MONET }), { code: 'package_verdict_required' });
  h.rows.get(sid).paused = true;
  await assert.rejects(h.pipeline.applyVerdict(events[0].id, verified(['a1', 'a2']), { caller: MONET }), { code: 'return_changed' });
  delete h.rows.get(sid).paused;
  await h.pipeline.applyVerdict(events[0].id, verified(['a1', 'a2']), { caller: MONET });
  assert.equal(h.requirementsOf()[0].status, 'completed');
  assert.equal(h.calls.send.length, 0);
  assert.equal(h.calls.start.length, 1);
});

test('S without risk: staff expand, no adviser, one session, verified, one report', async (t) => {
  const h = harness(t);
  const { flow, created } = await h.start();
  assert.equal(created, true);
  assert.match(flow.id, /^flw_[0-9a-f]{12}$/);
  const [requirement] = h.requirementsOf();
  assert.equal(requirement.title, 'Work一覧に件数を出す');
  assert.equal(requirement.source, 'owner');
  assert.equal(requirement.flowId, flow.id);
  assert.equal(requirement.requestId, 'r1');
  assert.deepEqual(flow.requirementIds, [requirement.id]);

  await h.settle();
  assert.deepEqual(h.calls.staff.map((call) => call.role), ['cto', 'cpo']);
  let current = h.flows.get(flow.id);
  assert.deepEqual(current.staff.map((row) => [row.role, row.state]), [['cto', 'done'], ['cpo', 'done']]);
  assert.deepEqual(current.advisor, { profile: null, sessionId: null, state: 'skipped', reason: 'size_S' });
  // Each consulted role contributed scope, risk and acceptance; the acceptance became the requirement's.
  assert.equal(current.staff[0].scope, 'ctoの範囲');
  assert.deepEqual(h.requirementsOf()[0].acceptance.map((item) => [item.id, item.text, item.status]), [['a1', 'ctoが確認できる', 'open'], ['a2', 'cpoが確認できる', 'open']]);
  assert.deepEqual(h.requirementsOf()[0].design.staff, ['cto', 'cpo']);
  assert.equal(h.requirementsOf()[0].design.advisedBy, null);

  await h.settle();
  current = h.flows.get(flow.id);
  assert.equal(current.state, 'verifying');
  assert.equal(h.calls.start.length, 1);
  const [launch] = h.calls.start;
  // A small flow skips the adviser and is light by definition: the seat gate starts it on Hydrogen High (Opus retired).
  const expectedDefault = geminiApiOverrideActive() ? 'pi-api-neon-high' : 'hydrogen-high';
  assert.equal(launch.requestId, `${flow.id}:wp1`);
  assert.equal(launch.profile, expectedDefault);
  if (!geminiApiOverrideActive()) assert.deepEqual(current.packages[0].profileRouting && { ...current.packages[0].profileRouting, at: null }, { from: 'neon-high', to: 'hydrogen-high', rule: 'small_flow_to_hydrogen', at: null });
  assert.equal(launch.requirementId, requirement.id);
  assert.match(launch.name, /^実装｜/);
  for (const part of ['TASK:', 'OWNED FILES', 'DONE CONDITION:', 'ACCEPTANCE ITEMS', 'VERIFICATION YOU MUST RUN', 'RESULT / REQUEST / CHANGED / VERIFIED / RESIDUAL / NEEDS_OWNER / MEMORY', 'ctoが確認できる']) assert.ok(launch.task.prompt.includes(part), part);
  for (const field of ['purpose', 'completion', 'scope', 'returnTo']) assert.ok(launch.task[field], field);

  // Re-entrancy: more ticks do not start a second session.
  await h.settle(); await h.settle();
  assert.equal(h.calls.start.length, 1);

  const sessionId = current.packages[0].sessionId;
  const event = h.returns(sessionId, `実装しました。\n${SLIP}`);
  assert.equal(event.kind, 'session.returned');
  assert.equal(event.handler, 'monet');
  assert.equal(event.flowId, flow.id);
  assert.equal(h.flows.get(flow.id).packages[0].state, 'returned');

  const claimed = await h.pipeline.claim({ caller: MONET });
  assert.equal(claimed.events.length, 1);
  const [turn] = claimed.events;
  assert.equal(turn.packet.claimedResult, 'done');
  assert.equal(turn.packet.slip.CHANGED, 'bridge/src/x.mjs — abc1234');
  assert.deepEqual(turn.packet.acceptance.map((item) => item.id), ['a1', 'a2']);
  assert.ok(turn.prompt.includes(`laa-bridge monet ack ${turn.id} --verdict-file`));

  // A verdict that leaves an item open cannot complete the requirement.
  await assert.rejects(h.pipeline.applyVerdict(turn.id, verified(['a1']), { caller: MONET }), (error) => error.code === 'acceptance_open');
  assert.equal(h.requirementsOf()[0].status, 'in_progress');
  await assert.rejects(h.pipeline.applyVerdict(turn.id, verified(['a1', 'zz']), { caller: MONET }), (error) => error.code === 'verdict_acceptance_unknown');
  await assert.rejects(h.pipeline.applyVerdict(turn.id, { verdict: 'verified', note: 'checked it' }, { caller: MONET }), (error) => error.code === 'owner_surface_language');

  const applied = await h.pipeline.applyVerdict(turn.id, { ...verified(['a1', 'a2']), report: { result: '件数を出した', verification: 'テスト3件', residual: 'なし' } }, { caller: MONET });
  assert.equal(applied.requirement, 'completed');
  assert.deepEqual(applied.reports, [{ flowId: flow.id, reported: true, reason: null }]);
  const done = h.requirementsOf()[0];
  assert.equal(done.status, 'completed');
  assert.equal(done.verifiedBy, 'monet');
  assert.equal(done.note, '実物と照合して確認');
  assert.ok(done.acceptance.every((item) => item.status === 'passed' && item.checkedAt));
  current = h.flows.get(flow.id);
  assert.equal(current.state, 'reported');
  assert.deepEqual(current.report, { result: '件数を出した', verification: 'テスト3件', residual: 'なし' });
  assert.equal(h.calls.reports.length, 1);
  assert.equal(h.calls.reports[0].dedupeKey, `monet.report:${P}:r1`);

  // Replays change nothing: the same verdict, more ticks, another claim.
  assert.equal((await h.pipeline.applyVerdict(turn.id, verified(['a1', 'a2']), { caller: MONET })).replayed, true);
  await h.settle();
  assert.deepEqual((await h.pipeline.claim({ caller: MONET })).events, []);
  assert.equal(h.calls.reports.length, 1);
  assert.equal(h.calls.start.length, 1);
  assert.deepEqual(current.steps.map((step) => step.state), ['intake', 'expanding', 'designed', 'dispatching', 'verifying', 'reported']);
});

test('the same request starts one flow; a different title under its requestId is refused', async (t) => {
  const h = harness(t);
  const first = await h.start({ dryStaff: true });
  const second = await h.start({ dryStaff: true });
  assert.equal(second.created, false);
  assert.equal(second.flow.id, first.flow.id);
  assert.equal(h.requirementsOf().length, 1);
  await assert.rejects(h.start({ title: '別の要件' }), (error) => error.code === 'flow_request_conflict');
  await assert.rejects(h.start({ requestId: 'r2', title: 'english only' }), (error) => error.code === 'owner_surface_language');
  await assert.rejects(h.start({ requestId: 'r2', size: 'XL' }), (error) => error.code === 'flow_invalid');
  await assert.rejects(h.start({ requestId: 'r2', risk: ['fun'] }), (error) => error.code === 'flow_invalid');
  await assert.rejects(h.start({ requestId: 'r2', repo: '/etc/passwd' }), (error) => error.code === 'flow_invalid');
  await assert.rejects(h.pipeline.start({ projectId: 'prj_bbbbbbbbbbbb', requestId: 'r2', title: '要件' }), (error) => error.status === 404);
});

test('M: Astra Max advises in a session, auto-archives on design, packages run in order and auto-archive on verify', async (t) => {
  const h = harness(t);
  const { flow } = await h.start({ size: 'M', risk: ['money'] });
  await h.settle();
  // The confidential role is consulted on the title only.
  const cfo = h.calls.staff.find((call) => call.role === 'cfo');
  assert.ok(cfo && !cfo.prompt.includes('一覧の見出しに件数') && cfo.prompt.includes('Work一覧に件数を出す'));
  let current = h.flows.get(flow.id);
  assert.equal(current.state, 'advising');
  await h.settle();
  current = h.flows.get(flow.id);
  assert.equal(current.advisor.state, 'running');
  const advise = h.calls.start.at(-1);
  const expectedAdvisor = geminiApiOverrideActive() ? 'pi-api-neon-high' : 'pi-gpt-6.3-astra-max';
  assert.equal(advise.profile, expectedAdvisor);
  assert.equal(advise.requestId, `${flow.id}:advise`);
  assert.match(advise.name, /^設計｜/);
  assert.ok(advise.task.prompt.includes('STAFF CONTRIBUTIONS') && advise.task.prompt.includes('ctoのリスク') && advise.task.prompt.includes('laa.design.v1'));

  // The adviser's return is consumed by the pipeline, not by a Monet turn, and auto-archived.
  const advisorSid = current.advisor.sessionId;
  const event = h.returns(advisorSid, designReply());
  assert.equal(event.handler, 'pipeline');
  await h.settle();
  current = h.flows.get(flow.id);
  assert.equal(current.advisor.state, 'done');
  assert.ok(h.calls.archive.includes(advisorSid), 'completed advisor session must be auto-archived');
  assert.equal(h.inbox.get(event.id).state, 'acked');
  assert.deepEqual((await h.pipeline.claim({ caller: MONET })).events, []);
  const [requirement] = h.requirementsOf();
  assert.equal(requirement.title, 'Work一覧に件数を出す');
  assert.equal(requirement.details, '一覧の見出しに件数');
  assert.deepEqual(requirement.acceptance.map((item) => item.id), ['a1', 'a2']);
  assert.equal(requirement.design.advisedBy, expectedAdvisor);
  assert.equal(requirement.design.staffSynthesis.length, 3);
  // A non-allowed, retired Opus, or Devin profile named by the design falls back to the configured parent.
  const expectedDefault = geminiApiOverrideActive() ? 'pi-api-neon-high' : 'neon-high';
  assert.deepEqual(current.packages.map((item) => [item.id, item.profile, item.requestedProfile, item.state]), [['wp1', expectedDefault, 'opus-medium', 'running'], ['wp2', expectedDefault, 'swe-high', 'waiting']]);
  assert.equal(current.state, 'dispatching');

  // wp2 waits for wp1's verdict.
  await h.settle(); await h.settle();
  assert.deepEqual(h.calls.start.map((call) => call.requestId), [`${flow.id}:advise`, `${flow.id}:wp1`]);
  h.returns(current.packages[0].sessionId, SLIP);
  let [turn] = (await h.pipeline.claim({ caller: MONET })).events;
  const first = await h.pipeline.applyVerdict(turn.id, verified(['a1'], 'Bridge側を確認'), { caller: MONET });
  assert.equal(first.requirement, 'in_progress');
  assert.deepEqual(h.requirementsOf()[0].acceptance.map((item) => item.status), ['passed', 'open']);
  await h.settle();
  current = h.flows.get(flow.id);
  assert.deepEqual(current.packages.map((item) => item.state), ['verified', 'running']);
  assert.equal(current.state, 'verifying');
  assert.ok(h.calls.start.at(-1).task.prompt.includes('Depends on packages already verified: wp1'));

  h.returns(current.packages[1].sessionId, SLIP);
  [turn] = (await h.pipeline.claim({ caller: MONET })).events;
  const last = await h.pipeline.applyVerdict(turn.id, verified(['a2'], 'アプリ側を確認'), { caller: MONET });
  assert.equal(last.requirement, 'completed');
  assert.equal(h.flows.get(flow.id).state, 'reported');
  assert.equal(h.calls.reports.length, 1);
});

test('an unusable design gets one repair; a second one stops the flow and tells Monet once', async (t) => {
  const h = harness(t);
  const { flow } = await h.start({ size: 'L' });
  await h.settle(); await h.settle();
  const sessionId = h.flows.get(flow.id).advisor.sessionId;
  h.returns(sessionId, '設計は口頭で説明します。');
  await h.settle();
  assert.equal(h.flows.get(flow.id).state, 'advising');
  assert.equal(h.calls.send.length, 1);
  assert.equal(h.calls.send[0].messageId, `${flow.id}:advise:repair`);
  assert.match(h.calls.send[0].text, /design_block_missing/);
  // Owner-facing text must be Japanese: an English acceptance item is a second unusable reply.
  h.returns(sessionId, designReply({ requirements: [{ title: '件数', acceptance: [{ id: 'a1', text: 'the count is shown' }] }] }));
  await h.settle();
  const failed = h.flows.get(flow.id);
  assert.equal(failed.state, 'failed');
  assert.equal(failed.failure.step, 'design');
  assert.equal(h.calls.send.length, 1);
  const notices = h.inbox.list({ kind: 'flow.step' });
  assert.deepEqual(notices.map((event) => [event.key, event.handler, event.packet.state]), [[`${flow.id}:failed`, 'monet', 'failed']]);
  await h.settle(); await h.settle();
  assert.equal(h.inbox.list({ kind: 'flow.step' }).length, 1);
  assert.equal(h.calls.start.length, 1);
});

test('a step that fails twice with the same error stops; a different error starts the count again', async (t) => {
  const h = harness(t);
  const { flow } = await h.start({ dryStaff: true });
  await h.settle();
  h.failStart.set(`${flow.id}:wp1`, 'delegation_busy');
  await h.settle();
  let current = h.flows.get(flow.id);
  assert.equal(current.state, 'dispatching');
  assert.deepEqual([current.failure.step, current.failure.code, current.failure.count], ['dispatch:wp1', 'delegation_busy', 1]);
  h.failStart.set(`${flow.id}:wp1`, 'delegation_timeout');
  await h.settle();
  current = h.flows.get(flow.id);
  assert.deepEqual([current.state, current.failure.code, current.failure.count], ['dispatching', 'delegation_timeout', 1]);
  await h.settle();
  current = h.flows.get(flow.id);
  assert.equal(current.state, 'failed');
  assert.equal(current.failure.count, 2);
  assert.equal(h.inbox.list({ kind: 'flow.step' }).length, 1);
  const attempts = h.calls.start.length;
  await h.settle(); await h.settle();
  assert.equal(h.calls.start.length, attempts);
});

test('an adviser that cannot take a session: the next enabled one is used; Neon stays off until it is switched on', async (t) => {
  const withFallback = harness(t, { claudeMax: true, config: { advisorProfiles: [{ profile: 'mythos-high', enabled: true }, { profile: 'neon-high', enabled: false, reason: 'waiting for contract' }, { profile: 'opus-high', enabled: true }] } });
  withFallback.failStart.set('mythos-high', 'model_choice_invalid');
  const { flow } = await withFallback.start({ size: 'M', dryStaff: true });
  await withFallback.settle(); await withFallback.settle(); await withFallback.settle();
  assert.deepEqual(withFallback.calls.start.map((call) => [call.profile, call.requestId]), [['mythos-high', `${flow.id}:advise`], ['opus-high', `${flow.id}:advise:1`]]);
  assert.equal(withFallback.flows.get(flow.id).advisor.profile, 'opus-high');
  assert.ok(!withFallback.calls.start.some((call) => call.profile === 'neon-high'));

  const alone = harness(t, { claudeMax: true, config: { advisorProfiles: [{ profile: 'mythos-high', enabled: true }, { profile: 'neon-high', enabled: false, reason: 'disabled for single-adviser test' }] } });
  alone.failStart.set('mythos-high', 'model_choice_invalid');
  const lone = await alone.start({ size: 'M', dryStaff: true });
  await alone.settle(); await alone.settle();
  assert.equal(alone.flows.get(lone.flow.id).state, 'failed');
  assert.deepEqual(alone.calls.start.map((call) => call.profile), ['mythos-high']);
});


test('an adviser blocked by quota moves to the next enabled adviser at once without failing the flow', async (t) => {
  const h = harness(t, { claudeMax: true, config: { advisorProfiles: [{ profile: 'mythos-high', enabled: true }, { profile: 'neon-xhigh', enabled: false, reason: 'waiting for contract' }, { profile: 'opus-high', enabled: true }] } });
  h.failStart.set('mythos-high', { code: 'quota_exhausted', details: { kind: 'usage_limit', reason: 'claude_exhausted' } });
  const { flow } = await h.start({ size: 'M', dryStaff: true });
  await h.settle(); await h.settle(); await h.settle();
  const current = h.flows.get(flow.id);
  assert.equal(current.state, 'advising');
  assert.equal(current.failure, null);
  assert.equal(current.retryAt, null);
  assert.equal(current.advisor.profile, 'opus-high');
  assert.equal(current.advisor.attempt, 1);
  assert.deepEqual(h.calls.start.map((call) => [call.profile, call.requestId]), [['mythos-high', `${flow.id}:advise`], ['opus-high', `${flow.id}:advise:1`]]);
  assert.equal(h.inbox.list({ kind: 'flow.step' }).length, 0);
});

test('a route_refused quota block also advances to the next enabled adviser', async (t) => {
  const h = harness(t, { claudeMax: true, config: { advisorProfiles: [{ profile: 'mythos-high', enabled: true }, { profile: 'opus-high', enabled: true }] } });
  h.failStart.set('mythos-high', { code: 'quota_exhausted', details: { kind: 'route_refused', reason: 'manual_only' } });
  const { flow } = await h.start({ size: 'M', dryStaff: true });
  await h.settle(); await h.settle(); await h.settle();
  const current = h.flows.get(flow.id);
  assert.equal(current.state, 'advising');
  assert.equal(current.advisor.profile, 'opus-high');
  assert.deepEqual(h.calls.start.map((call) => call.profile), ['mythos-high', 'opus-high']);
});

test('an unreadable quota meter retries the same adviser once, then falls back to the next enabled one', async (t) => {
  const h = harness(t, { claudeMax: true, config: { advisorProfiles: [{ profile: 'mythos-high', enabled: true }, { profile: 'opus-high', enabled: true }] } });
  h.failStart.set('mythos-high', { code: 'quota_exhausted', details: { kind: 'probe_unavailable', reason: 'meter_unreadable' } });
  const { flow } = await h.start({ size: 'M', dryStaff: true });
  await h.settle();
  let current = h.flows.get(flow.id);
  assert.equal(current.state, 'advising');
  assert.equal(current.advisor.profile, 'mythos-high');
  assert.deepEqual([current.failure?.step, current.failure?.code, current.failure?.count], ['advise', 'quota_exhausted', 1]);
  assert.deepEqual(h.calls.start.map((call) => call.profile), ['mythos-high']);
  // Second attempt: the same profile is tried once more, then the next enabled adviser takes over.
  await h.settle();
  current = h.flows.get(flow.id);
  assert.equal(current.state, 'advising');
  assert.equal(current.failure, null);
  assert.equal(current.advisor.profile, 'opus-high');
  assert.equal(current.advisor.attempt, 1);
  assert.deepEqual(h.calls.start.map((call) => [call.profile, call.requestId]), [['mythos-high', `${flow.id}:advise`], ['mythos-high', `${flow.id}:advise`]]);
  await h.settle();
  assert.deepEqual(h.calls.start.map((call) => [call.profile, call.requestId]), [['mythos-high', `${flow.id}:advise`], ['mythos-high', `${flow.id}:advise`], ['opus-high', `${flow.id}:advise:1`]]);
});

test('when every advisor profile is quota-blocked the flow fails cleanly', async (t) => {
  const h = harness(t, { claudeMax: true, config: { advisorProfiles: [{ profile: 'mythos-high', enabled: true }, { profile: 'opus-high', enabled: true }] } });
  for (const profile of ['mythos-high', 'opus-high']) h.failStart.set(profile, { code: 'quota_exhausted', details: { kind: 'usage_limit', reason: 'exhausted' } });
  const { flow } = await h.start({ size: 'M', dryStaff: true });
  for (let i = 0; i < 8; i += 1) await h.settle();
  const current = h.flows.get(flow.id);
  assert.equal(current.state, 'failed');
  assert.deepEqual([current.failure.step, current.failure.code, current.failure.count], ['advise', 'quota_exhausted', 2]);
  assert.deepEqual(h.calls.start.map((call) => call.profile), ['mythos-high', 'opus-high', 'opus-high']);
  const notices = h.inbox.list({ kind: 'flow.step' });
  assert.deepEqual(notices.map((event) => [event.key, event.handler, event.packet.state]), [[`${flow.id}:failed`, 'monet', 'failed']]);
});

test('a quota-blocked package defers until the gate retryAt instead of the generic retry clock', async (t) => {
  const h = harness(t);
  const retryAt = new Date(T0 + 60_000).toISOString();
  for (const profile of ['pi-api-neon-high', 'neon-high', 'hydrogen-high']) h.failStart.set(profile, { code: 'quota_exhausted', retryAt });
  const { flow } = await h.start();
  await h.settle();
  let current = h.flows.get(flow.id);
  assert.equal(current.failure.code, 'quota_exhausted');
  assert.equal(current.retryAt, retryAt);
  const starts = h.calls.start.length;
  h.clock.now += 30_000;
  await h.pipeline.tick();
  assert.equal(h.calls.start.length, starts);
  h.clock.now += 31_000;
  for (const profile of ['pi-api-neon-high', 'neon-high', 'hydrogen-high']) h.failStart.delete(profile);
  await h.pipeline.tick();
  await h.pipeline.idle();
  assert.equal(h.calls.start.length, starts + 1);
  current = h.flows.get(flow.id);
  assert.equal(current.failure, null);
  assert.equal(current.packages[0].state, 'running');
});

test('rework goes back to the same session, twice at most; then it is a board item', async (t) => {
  const h = harness(t);
  const { flow } = await h.start({ dryStaff: true });
  await h.settle(); await h.settle();
  const sessionId = h.flows.get(flow.id).packages[0].sessionId;
  for (let round = 1; round <= 2; round += 1) {
    h.returns(sessionId, SLIP);
    const [turn] = (await h.pipeline.claim({ caller: MONET })).events;
    assert.equal(turn.packet.package.rework, round - 1);
    const out = await h.pipeline.applyVerdict(turn.id, { verdict: 'rework', note: 'テストが未実行', followup: 'Run node --test and report the outcome.', acceptance: [{ id: 'a1', status: 'failed', note: '未確認' }] }, { caller: MONET });
    assert.equal(out.applied, 'rework');
    assert.deepEqual(h.calls.send.at(-1), { sessionId, messageId: `${turn.id}:rework`, text: 'Run node --test and report the outcome.' });
    const pkg = h.flows.get(flow.id).packages[0];
    assert.deepEqual([pkg.state, pkg.rework], ['running', round]);
    assert.equal(h.requirementsOf()[0].acceptance[0].status, 'failed');
  }
  h.returns(sessionId, SLIP);
  const [turn] = (await h.pipeline.claim({ caller: MONET })).events;
  const sends = h.calls.send.length;
  const out = await h.pipeline.applyVerdict(turn.id, { verdict: 'rework', note: 'まだ通らない', followup: 'again' }, { caller: MONET });
  assert.equal(out.escalated, 'rework_limit');
  assert.equal(h.calls.send.length, sends);
  const decision = h.decisionStore.get(out.decisionId);
  assert.equal(decision.status, 'open');
  assert.equal(decision.category, 'delegable');
  assert.equal(decision.title, '手直しが収束しません');
  const current = h.flows.get(flow.id);
  assert.equal(current.state, 'awaiting_decision');
  assert.equal(current.packages[0].state, 'blocked');
  assert.equal(h.requirementsOf()[0].status, 'awaiting_decision');

  // The open item reaches Monet as an inbox event; its answer goes back to the session.
  await h.settle();
  const [opened] = (await h.pipeline.claim({ caller: MONET })).events;
  assert.equal(opened.kind, 'decision.opened');
  await h.decisions.answerAsMonet({ id: decision.id, body: { optionIndex: 1 }, reason: '範囲を絞って続ける' });
  await h.pipeline.applyVerdict(opened.id, { verdict: 'noted', note: '判断ボードで回答' }, { caller: MONET });
  await h.settle();
  const resumed = h.flows.get(flow.id);
  assert.equal(resumed.state, 'verifying');
  assert.equal(resumed.packages[0].state, 'running');
  assert.equal(h.requirementsOf()[0].status, 'in_progress');
  assert.match(h.calls.send.at(-1).text, /^【判断ボードの回答】「手直しが収束しません」\n選択: /);
  assert.equal(h.calls.send.at(-1).sessionId, sessionId);
  const answers = h.inbox.list({ kind: 'decision.answered' });
  assert.deepEqual(answers.map((event) => [event.handler, event.state]), [['pipeline', 'acked']]);
  // The same answer is not sent twice.
  const sent = h.calls.send.length;
  await h.settle(); await h.settle();
  assert.equal(h.calls.send.length, sent);
});

test('needs_owner: both owner-only and delegable decisions remain open until an explicit answer', async (t) => {
  const h = harness(t);
  const { flow } = await h.start({ dryStaff: true });
  await h.settle(); await h.settle();
  const sessionId = h.flows.get(flow.id).packages[0].sessionId;
  h.returns(sessionId, SLIP);
  let [turn] = (await h.pipeline.claim({ caller: MONET })).events;
  const brand = await h.pipeline.applyVerdict(turn.id, { verdict: 'needs_owner', note: '見出しの色が決まらない',
    decision: { title: '見出しの色', options: ['藤色', '白'], recommended: 0, impact: '【必ず社長：本人の操作】見出しの色' } }, { caller: MONET });
  assert.equal(brand.answeredBy, undefined);
  assert.equal(h.decisionStore.get(brand.decisionId).category, 'owner');
  assert.equal(h.flows.get(flow.id).state, 'awaiting_decision');
  await h.settle();
  // No turn is spent while the owner has not answered.
  assert.deepEqual((await h.pipeline.claim({ caller: MONET })).events, []);
  await h.decisions.answer({ id: brand.decisionId, deviceId: 'dev_1', body: { requestId: 'ans1', optionIndex: 1 } });
  await h.settle();
  assert.equal(h.flows.get(flow.id).state, 'verifying');
  assert.match(h.calls.send.at(-1).text, /選択: 白/);

  h.returns(sessionId, SLIP);
  [turn] = (await h.pipeline.claim({ caller: MONET })).events;
  const sends = h.calls.send.length;
  const delegable = await h.pipeline.applyVerdict(turn.id, { verdict: 'needs_owner', note: '保存先が二通りある',
    decision: { title: '保存先', options: ['既存の場所', '新しい場所'], recommended: 0, impact: '【任せられる】保存先の選択' } }, { caller: MONET });
  await h.settle();
  assert.equal(delegable.answeredBy, undefined);
  assert.equal(h.decisionStore.get(delegable.decisionId).status, 'open');
  assert.equal(h.calls.send.length, sends);
  assert.equal(h.flows.get(flow.id).state, 'awaiting_decision');
  await h.decisions.answerAsMonet({ id: delegable.decisionId, body: { optionIndex: 1 }, reason: '確認の結果です' });
  await h.settle();
  assert.equal(h.calls.send.length, sends + 1);
  assert.match(h.calls.send.at(-1).text, /選択: 新しい場所[\s\S]*Monetが回答しました/);
  assert.equal(h.flows.get(flow.id).state, 'verifying');
});

test('a withdrawn verdict AND its withdrawn scope retire only the idle envelope, without consent or Session changes', async (t) => {
  const h = harness(t);
  const { flow } = await h.start({ dryStaff: true });
  await h.settle(); await h.settle();
  const [pkg] = h.flows.get(flow.id).packages;
  h.returns(pkg.sessionId, SLIP);
  const [turn] = (await h.pipeline.claim({ caller: MONET })).events;
  const result = await h.pipeline.applyVerdict(turn.id, { verdict: 'needs_owner', note: '選択が必要です',
    decision: { title: '選択', options: ['第一案', '第二案'], recommended: 0, impact: '【任せられる】確認' } }, { caller: MONET });
  h.decisions.withdraw(result.decisionId, 'No longer applies');
  await h.settle();
  assert.equal(h.flows.get(flow.id).state, 'awaiting_decision');
  const calls = structuredClone(h.calls);
  h.requirements.withdraw(P, pkg.requirementId, 'Scope withdrawn');
  const project = h.projects.get(P);
  const session = h.rows.get(pkg.sessionId);
  for (const key of ['favorite', 'paused', 'protected']) {
    session[key] = true;
    await h.settle();
    assert.equal(h.flows.get(flow.id).state, 'awaiting_decision');
    delete session[key];
  }
  await h.settle(); await h.settle();
  const after = h.flows.get(flow.id);
  assert.equal(after.state, 'withdrawn');
  assert.equal(after.withdrawalReason, 'withdrawn_verdict_scope');
  assert.equal(after.decisions[0].answer, null);
  assert.equal(after.packages[0].state, 'blocked');
  assert.equal(h.decisionStore.get(result.decisionId).status, 'withdrawn');
  assert.deepEqual(h.projects.get(P), project);
  await h.pipeline.reconcileOrphanFlowSessions({ force: true });
  for (const key of ['start', 'send', 'stop', 'archive', 'reports']) assert.deepEqual(h.calls[key], calls[key]);
});

test('withdrawn and expired needs_owner records never resume the waiting package', async (t) => {
  for (const kind of ['withdrawn', 'expired']) await t.test(kind, async (t) => {
    const h = harness(t);
    const { flow } = await h.start({ dryStaff: true });
    await h.settle(); await h.settle();
    h.returns(h.flows.get(flow.id).packages[0].sessionId, SLIP);
    const [turn] = (await h.pipeline.claim({ caller: MONET })).events;
    const sends = h.calls.send.length;
    const result = await h.pipeline.applyVerdict(turn.id, { verdict: 'needs_owner', note: '選択が必要です',
      decision: { title: '選択', options: ['第一案', '第二案'], recommended: 0, impact: '【任せられる】確認' } }, { caller: MONET });
    if (kind === 'withdrawn') h.decisions.withdraw(result.decisionId, 'No longer applies');
    else {
      const data = JSON.parse(readFileSync(h.decisionStore.file, 'utf8'));
      data.records.find((record) => record.id === result.decisionId).deadline = new Date(h.clock.now - 1).toISOString();
      writeFileSync(h.decisionStore.file, JSON.stringify(data));
      h.decisionStore.expireAndReadOpen();
    }
    await h.settle(); await h.settle();
    const current = h.flows.get(flow.id);
    assert.equal(current.state, 'awaiting_decision');
    assert.equal(current.decisions[0].answer, null);
    assert.equal(current.decisions[0].blockedBy, kind);
    assert.equal(h.requirementsOf()[0].status, 'awaiting_decision');
    assert.equal(h.calls.send.length, sends);
  });
});

test('design decisions go to the board first; the flow dispatches once they are answered', async (t) => {
  const h = harness(t);
  const { flow } = await h.start({ size: 'M', dryStaff: true });
  await h.settle(); await h.settle();
  h.returns(h.flows.get(flow.id).advisor.sessionId, designReply({ ownerDecisions: [{ title: '件数の置き場所', summary: '見出しか行末か', options: ['見出し', '行末'], recommended: 1 }] }));
  await h.settle(); await h.settle();
  let current = h.flows.get(flow.id);
  assert.equal(current.state, 'awaiting_decision');
  assert.equal(h.calls.start.length, 1);
  const [item] = current.decisions;
  const record = h.decisionStore.get(item.id);
  assert.equal(record.category, 'delegable');
  assert.equal(record.options[0].label, '行末');
  await h.settle(); await h.settle();
  assert.equal(h.decisionStore.all().length, 1);
  await h.decisions.answerAsMonet({ id: item.id, body: { optionIndex: 0 }, reason: '行末が読みやすい' });
  await h.settle(); await h.settle();
  current = h.flows.get(flow.id);
  assert.equal(current.decisions[0].answer, '行末');
  assert.ok(ACTIVE(current.state));
  assert.ok(h.calls.start.at(-1).task.prompt.includes('- 件数の置き場所: 行末'));
});
const ACTIVE = (state) => ['dispatching', 'verifying'].includes(state);

test('sessions outside a flow: a requirement-linked return is verified, a Monet hand-off is verified, the owner\'s own session is digest-only', async (t) => {
  const h = harness(t);
  const linked = 'ses_00000000000000a1', handoff = 'ses_00000000000000a2', own = 'ses_00000000000000a3';
  const requirement = h.requirements.add(P, { title: '手で登録した要件', source: 'owner', requestId: 'r9' });
  h.projects.mutate((all) => { all[P].requirements.find((item) => item.id === requirement.id).sessionIds = [linked]; });
  for (const id of [linked, handoff, own]) h.rows.set(id, { id, name: `作業${id.slice(-2)}`, phase: 'running', projectId: P, source: 'paseo', delegate: { sessionId: `agent-${id}` } });
  const fire = (id, labels = null) => { h.clock.now += 1000; Object.assign(h.rows.get(id), { phase: 'awaiting_review', attentionTimestamp: new Date(h.clock.now).toISOString() }); h.replies.set(id, SLIP);
    return h.pipeline.onTransition({ previous: 'running', current: structuredClone(h.rows.get(id)), labels }); };
  const a = fire(linked);
  const b = fire(handoff, { 'laa.personal_agent': 'worker' });
  const c = fire(own);
  assert.deepEqual([a.handler, a.requirementId, a.origin], ['monet', requirement.id, 'work']);
  assert.deepEqual([b.handler, b.origin], ['monet', 'hermes-conduit']);
  assert.deepEqual([c.handler, c.state], ['digest', 'acked']);
  assert.equal(h.pipeline.onTransition({ previous: 'running', current: { ...h.rows.get(own), parentId: linked } }), null);
  const { events } = await h.pipeline.claim({ limit: 5, caller: MONET });
  assert.deepEqual(events.map((event) => event.sessionId), [linked, handoff]);
  await h.pipeline.applyVerdict(events[0].id, { verdict: 'verified', note: '成果物を確認' }, { caller: MONET });
  const row = h.requirementsOf().find((item) => item.id === requirement.id);
  assert.deepEqual([row.status, row.verifiedBy, row.note], ['completed', 'monet', '成果物を確認']);
  const rework = await h.pipeline.applyVerdict(events[1].id, { verdict: 'rework', followup: 'VERIFIED is missing; run the check.' }, { caller: MONET });
  assert.equal(rework.applied, 'rework');
  assert.equal(h.calls.send.at(-1).sessionId, handoff);
  await assert.rejects(h.pipeline.applyVerdict(c.id, { verdict: 'noted' }, { caller: MONET }), (error) => error.code === 'monet_event_not_claimable');
  assert.match(h.pipeline.digest(), /^受信箱: 未照合0件/);
});

test('a decision answered with nobody to deliver it to reaches Monet instead of being stored and forgotten', async (t) => {
  const h = harness(t);
  const { decision } = h.decisionStore.add({ title: '保存先を選ぶ', summary: 'Monetの会話から登録', impact: '【必ず社長：本人の操作】名前', requestId: 'd1',
    options: [{ label: '案A' }, { label: '案B' }], source: { paseoAgentId: null } });
  await h.settle();
  assert.deepEqual((await h.pipeline.claim({ caller: MONET })).events, []);
  await h.decisions.answer({ id: decision.id, deviceId: 'dev_1', body: { requestId: 'a1', optionIndex: 1 } });
  assert.equal(h.decisionStore.get(decision.id).delivery.state, 'stored');
  await h.settle();
  const { events } = await h.pipeline.claim({ caller: MONET });
  assert.deepEqual(events.map((event) => [event.kind, event.decisionId, event.packet.label]), [['decision.answered', decision.id, '案B']]);
  await h.pipeline.applyVerdict(events[0].id, { verdict: 'noted', note: '回答を受け取りました' }, { caller: MONET });
  await h.settle();
  assert.deepEqual((await h.pipeline.claim({ caller: MONET })).events, []);
});

test('a return Monet never verifies raises one board item; choosing to look again re-arms it once', async (t) => {
  const h = harness(t, { config: { inbox: { leaseMs: 1000, maxAttempts: 2 } } });
  const { flow } = await h.start({ dryStaff: true });
  await h.settle(); await h.settle();
  const event = h.returns(h.flows.get(flow.id).packages[0].sessionId, SLIP);
  for (let i = 0; i < 2; i += 1) { assert.equal((await h.pipeline.claim({ caller: MONET })).events.length, 1); h.clock.now += 1001; }
  const out = await h.pipeline.claim({ caller: MONET });
  assert.deepEqual(out.events, []);
  assert.equal(out.exhausted.length, 1);
  const decision = h.decisionStore.get(out.exhausted[0].decisionId);
  assert.equal(decision.title, 'Monetが照合できなかった返却');
  assert.equal(h.inbox.get(event.id).state, 'failed');
  h.clock.now += 1001;
  assert.deepEqual((await h.pipeline.claim({ caller: MONET })).exhausted, []);
  assert.equal(h.decisionStore.all().length, 1);
  await h.decisions.answerAsMonet({ id: decision.id, body: { optionIndex: 0 }, reason: 'もう一度確認する' });
  await h.settle();
  const again = h.inbox.get(event.id);
  assert.deepEqual([again.state, again.attempts, again.packet.rearmed], ['new', 0, true]);
  // A second exhaustion does not ask again.
  for (let i = 0; i < 3; i += 1) { await h.pipeline.claim({ caller: MONET }); h.clock.now += 1001; }
  assert.equal(h.inbox.get(event.id).state, 'failed');
  assert.equal(h.decisionStore.all().length, 1);
});

test('a missed transition is recovered from the stored row; a restart mid-flow continues without doing work twice', async (t) => {
  const h = harness(t);
  const { flow } = await h.start({ dryStaff: true });
  await h.settle(); await h.settle();
  const sessionId = h.flows.get(flow.id).packages[0].sessionId;
  // The turn ended while no hook was listening.
  h.clock.now += 1000;
  Object.assign(h.rows.get(sessionId), { phase: 'awaiting_review', attentionTimestamp: new Date(h.clock.now).toISOString() });
  h.replies.set(sessionId, SLIP);
  const restarted = h.make();
  await h.settle(restarted);
  assert.equal(h.flows.get(flow.id).packages[0].state, 'returned');
  await h.settle(restarted); await h.settle(restarted);
  assert.equal(h.inbox.list({ kind: 'session.returned' }).length, 1);
  assert.equal(h.calls.start.length, 1);
  const [turn] = (await restarted.claim({ caller: MONET })).events;
  await restarted.applyVerdict(turn.id, verified(['a1']), { caller: MONET });
  assert.equal(h.flows.get(flow.id).state, 'reported');
});

test('permanent policy suppression settles verified work without retrying a forbidden report', async (t) => {
  const h = harness(t, { reporterFails: 'blocked_by_policy' });
  const { flow } = await h.start({ dryStaff: true });
  await h.settle(); await h.settle();
  h.returns(h.flows.get(flow.id).packages[0].sessionId, SLIP);
  const [turn] = (await h.pipeline.claim({ caller: MONET })).events;
  const out = await h.pipeline.applyVerdict(turn.id, verified(['a1']), { caller: MONET });
  assert.deepEqual(out.reports, [{ flowId: flow.id, reported: true, reason: 'blocked_by_policy' }]);
  assert.equal(h.calls.reports.length, 0);
  assert.deepEqual(await h.pipeline.settle({ caller: MONET }), []);
});

test('the report needs Monet\'s authenticated call and is retried until it is accepted', async (t) => {
  const h = harness(t, { reporterFails: true });
  const { flow } = await h.start({ dryStaff: true });
  await h.settle(); await h.settle();
  h.returns(h.flows.get(flow.id).packages[0].sessionId, SLIP);
  const [turn] = (await h.pipeline.claim({ caller: MONET })).events;
  const out = await h.pipeline.applyVerdict(turn.id, verified(['a1']), { caller: MONET });
  assert.deepEqual(out.reports, [{ flowId: flow.id, reported: false, reason: 'delivery_unavailable' }]);
  assert.equal(h.flows.get(flow.id).state, 'verifying');
  await h.settle();
  assert.deepEqual(await h.pipeline.settle({ caller: null }), []);
  assert.deepEqual(await h.pipeline.settle({ caller: { kind: 'device' } }), [{ flowId: flow.id, reported: false, reason: 'caller_unauthorized' }]);
  assert.equal(h.flows.get(flow.id).state, 'verifying');
});

test('withdraw stops the flow\'s sessions and open decisions; requirements go only when asked', async (t) => {
  const h = harness(t);
  const { flow } = await h.start({ dryStaff: true });
  await h.settle(); await h.settle();
  const sessionId = h.flows.get(flow.id).packages[0].sessionId;
  const out = await h.pipeline.withdraw(flow.id, { withRequirements: true });
  assert.equal(out.flow.state, 'withdrawn');
  assert.deepEqual(h.calls.stop, [sessionId]);
  assert.deepEqual(h.requirementsOf(), []);
  await h.settle(); await h.settle();
  assert.equal(h.calls.start.length, 1);
  assert.equal((await h.pipeline.withdraw(flow.id)).withdrawn, true);
  // The same request can be started again after a withdrawal.
  const again = await h.start({ dryStaff: true });
  assert.equal(again.created, true);
  assert.notEqual(again.flow.id, flow.id);
});

test('withdraw withRequirements or detachRequirements cleans up requirements linked to already failed/withdrawn flows (but never reported flows)', async (t) => {
  const h = harness(t);

  // 1) Already-withdrawn flow whose requirement was left behind can be cleaned up with withRequirements: true.
  const first = await h.start({ requestId: 'closed-withdrawn-1', dryStaff: true });
  await h.settle();
  const reqId1 = h.flows.get(first.flow.id).requirementIds[0];
  await h.pipeline.withdraw(first.flow.id, { withRequirements: false });
  assert.equal(h.flows.get(first.flow.id).state, 'withdrawn');
  assert.equal(h.requirementsOf().some((r) => r.id === reqId1), true);
  const cleanup1 = await h.pipeline.withdraw(first.flow.id, { withRequirements: true });
  assert.equal(cleanup1.withdrawn, true);
  assert.deepEqual(cleanup1.withdrawnRequirements, [reqId1]);
  assert.equal(h.requirementsOf().some((r) => r.id === reqId1), false);

  // 2) Failed flow + withRequirements withdraws its linked requirement.
  const second = await h.start({ requestId: 'closed-failed-withdraw', dryStaff: true });
  const reqId2 = h.flows.get(second.flow.id).requirementIds[0];
  h.flows.advance(second.flow.id, h.flows.get(second.flow.id).state, 'failed', { failure: 'advisor_session_error' }, { by: 'bridge' });
  const cleanup2 = await h.pipeline.withdraw(second.flow.id, { withRequirements: true });
  assert.equal(cleanup2.flow.state, 'failed');
  assert.deepEqual(cleanup2.withdrawnRequirements, [reqId2]);
  assert.equal(h.requirementsOf().some((r) => r.id === reqId2), false);

  // 3) Failed flow + detachRequirements clears flowId without withdrawing the requirement.
  const third = await h.start({ requestId: 'closed-failed-detach', dryStaff: true });
  const reqId3 = h.flows.get(third.flow.id).requirementIds[0];
  h.flows.advance(third.flow.id, h.flows.get(third.flow.id).state, 'failed', { failure: 'design_block_missing' }, { by: 'bridge' });
  const cleanup3 = await h.pipeline.withdraw(third.flow.id, { detachRequirements: true });
  assert.deepEqual(cleanup3.detachedRequirements, [reqId3]);
  const detached = h.requirementsOf().find((r) => r.id === reqId3);
  assert.ok(detached);
  assert.equal(detached.flowId, null);

  // 4) Reported flow never withdraws or detaches requirements.
  const fourth = await h.start({ requestId: 'closed-reported', dryStaff: true });
  const reqId4 = h.flows.get(fourth.flow.id).requirementIds[0];
  h.flows.advance(fourth.flow.id, h.flows.get(fourth.flow.id).state, 'reported', {}, { by: 'monet' });
  const cleanup4 = await h.pipeline.withdraw(fourth.flow.id, { withRequirements: true });
  assert.equal(cleanup4.withdrawn, false);
  assert.equal(h.requirementsOf().some((r) => r.id === reqId4), true);
  assert.equal(h.requirementsOf().find((r) => r.id === reqId4).flowId, fourth.flow.id);
});

test('an absent or late staff member does not hold the flow', async (t) => {
  const h = harness(t, { staff: (member) => (member.role === 'cto' ? { state: 'timeout', reason: 'timeout', ms: 180000 } : { state: 'absent', reason: 'reply_unparsed', ms: 3 }) });
  const { flow } = await h.start();
  await h.settle(); await h.settle();
  const current = h.flows.get(flow.id);
  assert.deepEqual(current.staff.map((row) => row.state), ['timeout', 'absent']);
  assert.ok(ACTIVE(current.state));
  assert.deepEqual(h.requirementsOf()[0].acceptance.map((item) => item.text), ['依頼した結果が実物で確認できる']);
  assert.equal(h.calls.staff.length, 2);
});

test('one turn seen twice (a late or stale row) is not a second return', async (t) => {
  const h = harness(t);
  const late = (sessionId, ms) => {
    const row = structuredClone(h.rows.get(sessionId));
    row.attentionTimestamp = new Date(h.clock.now + ms).toISOString();
    return h.pipeline.onTransition({ previous: 'running', current: row });
  };
  // The adviser: after the repair message, the first turn arriving again must not count as the second unusable reply.
  const advised = await h.start({ size: 'M', dryStaff: true });
  await h.settle(); await h.settle();
  const adviser = h.flows.get(advised.flow.id).advisor.sessionId;
  h.returns(adviser, '設計は口頭で説明します。');
  await h.settle();
  assert.equal(h.calls.send.length, 1);
  assert.equal(late(adviser, -1), null);
  await h.settle();
  assert.equal(h.flows.get(advised.flow.id).state, 'advising');
  h.returns(adviser, designReply());
  await h.settle();
  assert.equal(h.flows.get(advised.flow.id).advisor.state, 'done');
  await h.pipeline.withdraw(advised.flow.id);

  // A package: the row still shows the turn before the rework message.
  const { flow } = await h.start({ requestId: 'r2', dryStaff: true });
  await h.settle(); await h.settle();
  const sessionId = h.flows.get(flow.id).packages[0].sessionId;
  h.returns(sessionId, SLIP);
  let [turn] = (await h.pipeline.claim({ caller: MONET })).events;
  await h.pipeline.applyVerdict(turn.id, { verdict: 'rework', followup: 'Run the check.' }, { caller: MONET });
  const before = h.inbox.list({ kind: 'session.returned', limit: 500 }).length;
  assert.equal(late(sessionId, -1), null);
  await h.settle(); await h.settle();
  assert.equal(h.inbox.list({ kind: 'session.returned', limit: 500 }).length, before);
  assert.equal(h.flows.get(flow.id).packages[0].state, 'running');

  // The real second return, reported twice under two keys (e.g., arriving while the first is claimed):
  // Monet verifies acceptance; the package waits for Veritas, but the duplicate is still reconciled
  // without wasting a second Monet turn (or returns `superseded` if still live/pinned).
  h.returns(sessionId, SLIP);
  const claimedFirst = (await h.pipeline.claim({ limit: 5, caller: MONET })).events;
  assert.equal(claimedFirst.length, 1);
  const dup = late(sessionId, 1);
  assert.notEqual(dup, null);
  const first = await h.pipeline.applyVerdict(claimedFirst[0].id, verified(['a1']), { caller: MONET });
  assert.equal(first.requirement, 'completed');
  assert.ok(!h.calls.archive.includes(sessionId), 'Monet verification does not replace independent review');
  const claimedSecond = (await h.pipeline.claim({ limit: 5, caller: MONET })).events;
  assert.equal(claimedSecond.length, 0);
  assert.equal(h.inbox.get(dup.id).state, 'acked');
  assert.equal(h.calls.reports.length, 1);
  assert.equal(h.flows.get(flow.id).state, 'reported');
});

test('override maps agy-opus/agy-sonnet packages to pi-api-hydrogen-high, blocks dsh/dsh-refuseless packages, and advises child-only SWE-2.1 + DSH', async (t) => {
  const prev = process.env.LAA_GEMINI_API_OVERRIDE;
  process.env.LAA_GEMINI_API_OVERRIDE = '1';
  t.after(() => {
    if (prev === undefined) delete process.env.LAA_GEMINI_API_OVERRIDE;
    else process.env.LAA_GEMINI_API_OVERRIDE = prev;
  });
  const h = harness(t, {
    config: {
      advisorProfiles: [{ profile: 'neon-high', enabled: true }],
      implementation: { defaultProfile: 'agy-opus-high', allowedProfiles: ['agy-opus-high', 'agy-sonnet-high', 'neon-high'] },
    },
  });
  const cfg = h.config();
  assert.equal(cfg.implementation.defaultProfile, 'pi-api-hydrogen-high');
  assert.deepEqual(cfg.implementation.allowedProfiles, ['pi-api-hydrogen-high', 'pi-api-neon-high']);

  const { flow } = await h.start({ size: 'M', dryStaff: true });
  await h.settle(); await h.settle();
  const adviseCall = h.calls.start.at(-1);
  assert.equal(adviseCall.profile, 'pi-api-neon-high');
  assert.ok(adviseCall.task.prompt.includes('pi-api-neon-high'));
  assert.ok(adviseCall.task.prompt.includes('pi-api-hydrogen-high'));
  assert.ok(adviseCall.task.prompt.includes('swe-high'));
  assert.ok(adviseCall.task.prompt.includes('deepseek-flash-high'));
  assert.ok(adviseCall.task.prompt.includes('LAA_DSH_TOOLS_PROFILE=worker'));
  assert.ok(adviseCall.task.prompt.includes('dsh-refuseless'));

  const advisor = h.flows.get(flow.id).advisor;
  h.returns(advisor.sessionId, designReply({
    packages: [
      { id: 'wp1', requirement: 0, title: 'Bridge｜3p指定', profile: 'agy-sonnet-high', repo: '/Users/laa/dev/hermes-conduit', owns: ['bridge/src/a.mjs'], after: [], purpose: 'p1', completion: 'c1', scope: 's1', prompt: 'do wp1' },
      { id: 'wp2', requirement: 0, title: 'Bridge｜DSH拒否', profile: 'deepseek-flash-high', repo: '/Users/laa/dev/hermes-conduit', owns: ['bridge/src/b.mjs'], after: [], purpose: 'p2', completion: 'c2', scope: 's2', prompt: 'do wp2' },
      { id: 'wp3', requirement: 0, title: 'Bridge｜Refuseless拒否', profile: 'deepseek-uncensored-high', repo: '/Users/laa/dev/hermes-conduit', owns: ['bridge/src/c.mjs'], after: [], purpose: 'p3', completion: 'c3', scope: 's3', prompt: 'do wp3' },
    ],
  }));
  await h.settle();
  const dispatched = h.flows.get(flow.id);
  // None of agy-sonnet-high, deepseek-flash-high, or deepseek-uncensored-high leak through as parent flow packages.
  assert.deepEqual(dispatched.packages.map((p) => [p.id, p.profile]), [
    ['wp1', 'pi-api-hydrogen-high'],
    ['wp2', 'pi-api-hydrogen-high'],
    ['wp3', 'pi-api-hydrogen-high'],
  ]);
  const promptText = advisorTask({ flow: { ...dispatched, size: 'M', risk: [] }, config: cfg }).prompt;
  assert.ok(promptText.includes('deepseek-flash-high') && promptText.includes('swe-high'));
});

test('onMonetEvent fires once for new monet session.returned events and createSupervisorWaker debounces launchctl kicks', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'flow-waker-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  let clock = T0;
  const now = () => clock;
  const projects = createProjectStore({ file: join(dir, 'projects.json'), now });
  projects.mutate((all) => {
    all[P] = { id: P, name: '案件A', nameSource: 'owner', version: 1, createdAt: new Date(T0).toISOString(), updatedAt: new Date(T0).toISOString(), requirements: [] };
  });
  const inbox = createMonetInbox({ dir, now });
  const flows = createFlowStore({ dir, now });
  const requirements = createFlowRequirements({ projects, now });
  const decisionStore = createDecisionStore({ dir, now });
  const rows = new Map();
  const sessionStore = { get: (id) => rows.get(id) ?? null, all: () => [...rows.values()] };
  writeFileSync(join(dir, 'roster.yaml'), ROSTER);
  writeFileSync(join(dir, 'override.json'), JSON.stringify({ retryMs: 0, staff: { rosterFile: join(dir, 'roster.yaml') } }));
  const config = () => loadFlowConfig({ file: join(dir, 'override.json') });

  const seen = [];
  const pipeline = createFlowPipeline({
    flows,
    inbox,
    requirements,
    projects,
    sessionStore,
    decisionStore,
    runners: {},
    config,
    onMonetEvent: (ev) => seen.push(ev),
    now,
  });

  const session = {
    id: 'ses_aabbccddeeff',
    name: 'テスト完了セッション',
    phase: 'awaiting_review',
    projectId: P,
    attentionReason: 'finished',
    updatedAt: new Date(T0).toISOString(),
    delegate: { origin: 'hermes-conduit' },
  };
  rows.set(session.id, session);
  const ev1 = pipeline.onTransition({ previous: 'running', current: session });
  assert.equal(ev1?.kind, 'session.returned');
  assert.equal(seen.length, 1);
  assert.equal(seen[0].id, ev1.id);

  // Duplicate transition with the same key does not fire a second wakeup.
  pipeline.onTransition({ previous: 'running', current: session });
  assert.equal(seen.length, 1);

  // The first wake sees a pending Monet inbox item. Only the acknowledged
  // return may now be triaged by Veritas, once even on verdict replay.
  await pipeline.applyVerdict(ev1.id, { verdict: 'noted' });
  await pipeline.applyVerdict(ev1.id, { verdict: 'noted' });
  assert.deepEqual(seen.slice(1), [{ id: ev1.id, kind: 'review.ready' }]);
  const digest = { ...session, id: 'ses_0000000000000002', delegate: { origin: 'local-fixture' } };
  const ev2 = pipeline.onTransition({ previous: 'running', current: digest });
  assert.equal(ev2.handler, 'digest');
  assert.equal(ev2.state, 'acked');
  pipeline.onTransition({ previous: 'running', current: digest });
  for (const [index, guard] of [{ favorite: true }, { stopRequestedAt: 'now' }, { paused: true }].entries()) {
    pipeline.onTransition({ previous: 'running', current: { ...digest, id: `ses_000000000000000${index + 3}`, ...guard } });
  }
  assert.deepEqual(seen.slice(2), [{ id: ev2.id, kind: 'review.ready' }]);

  // createSupervisorWaker invokes monet_supervisor.py fast-wake at most once per minIntervalMs.
  const spawned = [];
  const fakeSpawn = (cmd, args, opts) => {
    spawned.push({ cmd, args, opts });
    return { on() {}, unref() {} };
  };
  const wake = createSupervisorWaker({ now, minIntervalMs: 30_000, spawnFn: fakeSpawn });
  assert.equal(wake(ev1), true);
  assert.equal(wake(ev1), false);
  clock += 31_000;
  assert.equal(wake(ev1), true);
  assert.equal(spawned.length, 2);
  assert.equal(spawned[0].args[0], '-B');
  assert.ok(spawned[0].args[1].endsWith('/monet_supervisor.py'));
  assert.equal(spawned[0].args[2], 'fast-wake');
});

test('a package whose profile cannot take a session falls back once to neon-high; mythos packages are never rewritten', async (t) => {
  const prev = process.env.LAA_GEMINI_API_OVERRIDE;
  process.env.LAA_GEMINI_API_OVERRIDE = '0';
  t.after(() => {
    if (prev === undefined) delete process.env.LAA_GEMINI_API_OVERRIDE;
    else process.env.LAA_GEMINI_API_OVERRIDE = prev;
  });

  // 1) Ordinary package rewritten to default (neon-high) once on model_choice_invalid.
  const h = harness(t, { claudeMax: true, config: { implementation: { allowedProfiles: ['neon-high', 'hydrogen-high', 'mythos-high'], defaultProfile: 'neon-high' } } });
  h.failStart.set('hydrogen-high', 'model_choice_invalid');
  const { flow } = await h.start({ size: 'M' });
  await h.settle(); await h.settle();
  const adviser = h.flows.get(flow.id).advisor.sessionId;
  h.returns(adviser, designReply({
    packages: [
      { id: 'wp1', requirement: 0, title: 'Bridge｜件数を返す', profile: 'hydrogen-high', repo: '/Users/laa/dev/hermes-conduit', owns: ['bridge/src/x.mjs'], after: [], purpose: 'p1', completion: 'c1', scope: 's1', prompt: 'do wp1' },
      { id: 'wp2', requirement: 0, title: 'アプリ｜件数を表示', profile: 'swe-high', repo: null, owns: ['Conduit/x.swift'], after: ['wp1'], purpose: 'p2', completion: 'c2', scope: 's2', prompt: 'do wp2' },
    ],
  }));
  await h.settle(); await h.settle(); await h.settle();
  const current = h.flows.get(flow.id);
  const wp1 = current.packages.find((item) => item.id === 'wp1');
  assert.equal(wp1.profile, 'neon-high');
  assert.deepEqual([wp1.profileFallback.from, wp1.profileFallback.code], ['hydrogen-high', 'model_choice_invalid']);
  assert.equal(wp1.state, 'running');
  assert.notEqual(current.state, 'failed');
  assert.deepEqual(h.calls.start.filter((call) => call.requestId === `${flow.id}:wp1`).map((call) => call.profile), ['hydrogen-high', 'neon-high']);

  // A fixed mythos package fails visibly without forwarding the task to the default provider.
  for (const fixed of ['mythos-high']) for (const code of ['model_choice_invalid', 'profile_unsupported']) {
    const mh = harness(t, { claudeMax: true, config: {
      advisorProfiles: [{ profile: 'neon-xhigh', enabled: true }],
      implementation: { allowedProfiles: ['neon-high', 'hydrogen-high', fixed], defaultProfile: 'neon-high' },
    } });
    mh.failStart.set(fixed, code);
    const { flow: mflow } = await mh.start({ requestId: `r-${fixed}-${code}`, size: 'M', dryStaff: true });
    await mh.settle(); await mh.settle();
    const madviser = mh.flows.get(mflow.id).advisor.sessionId;
    mh.returns(madviser, designReply({
      packages: [{ id: 'wp1', requirement: 0, title: '設計｜重要デザイン', profile: fixed, repo: '/Users/laa/dev/hermes-conduit', owns: ['docs/x.md'], after: [], purpose: 'p1', completion: 'c1', scope: 's1', prompt: 'design direction' }],
    }));
    await mh.settle(); await mh.settle(); await mh.settle();
    const mcurrent = mh.flows.get(mflow.id);
    const mwp1 = mcurrent.packages.find((item) => item.id === 'wp1');
    assert.equal(mwp1.profile, fixed);
    assert.equal(mwp1.profileFallback, undefined);
    assert.equal(mcurrent.state, 'failed');
    assert.deepEqual([mcurrent.failure.step, mcurrent.failure.code], ['dispatch:wp1', code]);
    assert.deepEqual(mh.calls.start.filter((call) => call.requestId === `${mflow.id}:wp1`).map((call) => call.profile), [fixed]);
    assert.deepEqual(mh.inbox.list({ kind: 'flow.step' }).map((ev) => [ev.key, ev.packet.code]), [[`${mflow.id}:failed`, code]]);
  }

  // Owner 2026-12-13: a parent package proposed on pi-gpt-6.3-astra-max is rewritten to Neon before dispatch.
  {
    const ah = harness(t, { claudeMax: false, config: {
      advisorProfiles: [{ profile: 'neon-xhigh', enabled: true }],
      implementation: { allowedProfiles: ['neon-high', 'neon-xhigh', 'hydrogen-high', 'pi-gpt-6.3-astra-max'], defaultProfile: 'neon-high' },
    } });
    const { flow: aflow } = await ah.start({ requestId: 'r-astra-parent-neon', size: 'M', dryStaff: true });
    await ah.settle(); await ah.settle();
    const aadviser = ah.flows.get(aflow.id).advisor.sessionId;
    ah.returns(aadviser, designReply({
      packages: [{ id: 'wp1', requirement: 0, title: '設計｜重要デザイン', profile: 'pi-gpt-6.3-astra-max', repo: '/Users/laa/dev/hermes-conduit', owns: ['docs/x.md'], after: [], purpose: 'p1', completion: 'c1', scope: 's1', prompt: 'design direction' }],
    }));
    await ah.settle(); await ah.settle(); await ah.settle();
    const acurrent = ah.flows.get(aflow.id);
    const awp1 = acurrent.packages.find((item) => item.id === 'wp1');
    assert.equal(awp1.profile, 'neon-high');
    assert.equal(awp1.state, 'running');
    assert.deepEqual(ah.calls.start.filter((call) => call.requestId === `${aflow.id}:wp1`).map((call) => call.profile), ['neon-high']);
  }
});

test('flow decision gate: risk flag + unmarked design decision, verifier unmarked needs_owner, and 【必ず社長：設計】/unknown kind file as category=delegable', async (t) => {
  const h = harness(t);
  // 1) Flow with risk flags + unmarked design decision, 【必ず社長：設計】, and unknown 【必ず社長：判断】/【必ず社長：音声ソース】 -> all category=delegable.
  const { flow } = await h.start({ requestId: 'gate-delegable', size: 'M', risk: ['money', 'auth'], dryStaff: true });
  await h.settle(); await h.settle();
  const adviser = h.flows.get(flow.id).advisor.sessionId;
  h.returns(adviser, designReply({
    ownerDecisions: [
      { title: '未区分の設計選択', summary: 'リスク旗つきでも社長宛てにしない', options: ['案A', '案B'], recommended: 0 },
      { title: '平文の影響説明', summary: '接頭辞なしの技術選択', options: ['方式A', '方式B'], recommended: 0, impact: '技術方式の選択' },
      { title: '設計区分の選択', summary: '設計は委譲可能', options: ['案1', '案2'], recommended: 0, impact: '【必ず社長：設計】APIの形を選ぶ' },
      { title: '未知区分の選択', summary: '未知区分もフローでは委譲', options: ['音源A', '音源B'], recommended: 0, impact: '【必ず社長：音声ソース】BGM候補の選定' },
    ],
  }));
  await h.settle(); await h.settle();
  const designed = h.flows.get(flow.id);
  assert.equal(designed.state, 'awaiting_decision');
  assert.equal(designed.decisions.length, 4);
  const records = designed.decisions.map((item) => h.decisionStore.get(item.id));
  for (const r of records) {
    assert.equal(r.category, 'delegable', `${r.title}: expected delegable, got ${r.category} (${r.impact})`);
    assert.equal(r.ownerKind, null, `${r.title}: expected ownerKind null`);
    assert.ok(r.impact.startsWith('【任せられる】'), `${r.title}: impact=${r.impact}`);
    assert.equal(r.status, 'open');
  }
  assert.equal(records[0].impact, '【任せられる】要件フローでの選択');
  assert.equal(records[1].impact, '【任せられる】技術方式の選択');
  assert.equal(records[2].impact, '【任せられる】設計：APIの形を選ぶ');
  assert.equal(records[3].impact, '【任せられる】音声ソース：BGM候補の選定');

  // Direct non-flow caller (decide add) still keeps the fail-safe unknownOwnerKindDefaultsTo=owner rule.
  const directUnknown = h.decisionStore.add({
    title: '直接登録の未知区分',
    summary: '他経路の安全側既定は維持',
    options: [{ label: '案A', recommended: true }, { label: '案B', recommended: false }],
    impact: '【必ず社長：判断】直接登録',
    requestId: 'direct-unknown-kind',
    source: { paseoAgentId: null },
  }).decision;
  assert.equal(directUnknown.category, 'owner');
  assert.equal(directUnknown.ownerKind, '判断');

  // 2) Verifier needs_owner with unmarked impact, 【必ず社長：設計】, and unknown 【必ず社長：判断】 -> all category=delegable.
  const vh = harness(t);
  for (const [idx, spec] of [
    ['照合の区分なし', '確認方式の選択', '【任せられる】確認方式の選択'],
    ['照合の設計区分', '【必ず社長：設計】画面配置', '【任せられる】設計：画面配置'],
    ['照合の未知区分', '【必ず社長：判断】進め方', '【任せられる】判断：進め方'],
    ['照合の本文なし未知区分', '【必ず社長：判断】', '【任せられる】判断'],
  ].entries()) {
    const [title, impact, expectedImpact] = spec;
    const { flow: vflow } = await vh.start({ requestId: `gate-verifier-delegable-${idx}`, title: `照合確認${idx}`, dryStaff: true });
    await vh.settle(); await vh.settle();
    const sessionId = vh.flows.get(vflow.id).packages[0].sessionId;
    const ev = vh.returns(sessionId, SLIP);
    const [turn] = (await vh.pipeline.claim({ caller: MONET, ids: [ev.id] })).events;
    const out = await vh.pipeline.applyVerdict(turn.id, {
      verdict: 'needs_owner',
      note: `${title}を確認`,
      decision: { title, options: ['第一案', '第二案'], recommended: 0, impact },
    }, { caller: MONET });
    const rec = vh.decisionStore.get(out.decisionId);
    assert.equal(rec.category, 'delegable', `${title} (${idx})`);
    assert.equal(rec.ownerKind, null, `${title} (${idx})`);
    assert.equal(rec.impact, expectedImpact, `${title} (${idx})`);
    assert.equal(rec.status, 'open');
    await vh.decisions.answerAsMonet({ id: rec.id, body: { optionIndex: 0 }, reason: 'Monetが判断して継続' });
    await vh.settle();
    const openEvs = (await vh.pipeline.claim({ caller: MONET })).events;
    for (const item of openEvs) await vh.pipeline.applyVerdict(item.id, { verdict: 'noted', note: '処理済み' }, { caller: MONET });
    await vh.settle();
  }
});

test('flow decision gate: four owner-only kinds (【必ず社長：本人の物理操作】【必ず社長：本人認証】【必ず社長：実口座の売買開始】【必ず社長：最終採用】) stay category=owner and refuse Monet with decision_owner_only', async (t) => {
  const h = harness(t);
  const { flow } = await h.start({ requestId: 'gate-owner-four', size: 'M', risk: ['auth', 'trade'], dryStaff: true });
  await h.settle(); await h.settle();
  const adviser = h.flows.get(flow.id).advisor.sessionId;
  const cases = [
    ['物理操作の確認', '【必ず社長：本人の物理操作】端末の物理ボタン押下', '本人の物理操作'],
    ['本人認証の確認', '【必ず社長：本人認証】パスキー承認が必要', '本人認証'],
    ['実口座売買の開始', '【必ず社長：実口座の売買開始】本番口座への切替', '実口座の売買開始'],
    ['最終採用の確認', '【必ず社長：最終採用】本番PR動画の最終見た目承認', '最終採用'],
  ];
  const videoLink = 'hortensia://drive?account=workspace&id=1yBxE8larDBpweWBT3rDbXr8lri4XjQFd&kind=file';
  const summaryFor = (title, impact) => (impact.includes('動画') ? `${title}の根拠 ${videoLink}` : `${title}の根拠`);
  h.returns(adviser, designReply({
    ownerDecisions: cases.map(([title, impact]) => ({ title, summary: summaryFor(title, impact), options: ['実施する', '見送る'], recommended: 0, impact })),
  }));
  await h.settle(); await h.settle();
  const current = h.flows.get(flow.id);
  assert.equal(current.state, 'awaiting_decision');
  assert.equal(current.decisions.length, cases.length);
  for (let i = 0; i < cases.length; i += 1) {
    const [, expectedImpact, expectedKind] = cases[i];
    const rec = h.decisionStore.get(current.decisions[i].id);
    assert.equal(rec.category, 'owner', expectedKind);
    assert.equal(rec.ownerKind, expectedKind);
    assert.equal(rec.impact, expectedImpact);
    assert.equal(rec.status, 'open');
    await assert.rejects(
      h.decisions.answerAsMonet({ id: rec.id, body: { optionIndex: 0 }, reason: '代理回答不可の確認' }),
      { code: 'decision_owner_only', status: 409 },
    );
    assert.equal(h.decisionStore.get(rec.id).status, 'open');
  }

  // Verifier needs_owner path also preserves all 4 owner-only kinds and rejects Monet proxy answers.
  const vh = harness(t);
  for (const [idx, [title, impact, expectedKind]] of cases.slice(1).entries()) {
    const { flow: vflow } = await vh.start({ requestId: `gate-verifier-owner-${idx}`, title: `本人判断確認${idx}`, dryStaff: true });
    await vh.settle(); await vh.settle();
    const sessionId = vh.flows.get(vflow.id).packages[0].sessionId;
    const ev = vh.returns(sessionId, SLIP);
    const [turn] = (await vh.pipeline.claim({ caller: MONET, ids: [ev.id] })).events;
    const out = await vh.pipeline.applyVerdict(turn.id, {
      verdict: 'needs_owner',
      note: `${title}が必要`,
      decision: { title, ...(impact.includes('動画') ? { summary: summaryFor(title, impact) } : {}), options: ['承認する', '見送る'], recommended: 0, impact },
    }, { caller: MONET });
    const rec = vh.decisionStore.get(out.decisionId);
    assert.equal(rec.category, 'owner', expectedKind);
    assert.equal(rec.ownerKind, expectedKind);
    assert.equal(rec.impact, impact);
    await assert.rejects(
      vh.decisions.answerAsMonet({ id: rec.id, body: { optionIndex: 0 }, reason: '代理回答不可' }),
      { code: 'decision_owner_only', status: 409 },
    );
    await vh.decisions.answer({ id: rec.id, deviceId: 'dev_owner', body: { requestId: `owner-${expectedKind}`, optionIndex: 0 } });
    await vh.settle();
  }
});

test('flow decision gate: 【必ず社長：課金】 keeps its high-risk classification; owner-answered record refuses Monet with decision_closed', async (t) => {
  const h = harness(t);
  const { flow } = await h.start({ requestId: 'gate-high-risk', size: 'M', risk: ['money'], dryStaff: true });
  await h.settle(); await h.settle();
  const adviser = h.flows.get(flow.id).advisor.sessionId;
  h.returns(adviser, designReply({
    ownerDecisions: [
      { title: '新規課金の確認', summary: '月額プラン契約の要否', options: ['契約しない', '契約する'], recommended: 0, impact: '【必ず社長：課金】月額$20の新規契約' },
      { title: '社外公開の確認', summary: '公開タイミング', options: ['保留', '公開'], recommended: 0, impact: '【必ず社長：公開】社外向け告知' },
      { title: '既存データの削除', summary: '不可逆削除の要否', options: ['残す', '削除する'], recommended: 0, impact: '【必ず社長：削除】古い記録の完全削除' },
      { title: '社長回答済み保護', summary: '社長が回答した記録をMonetが上書きできない確認', options: ['案A', '案B'], recommended: 0, impact: '【任せられる】キャラ正本の選択' },
    ],
  }));
  await h.settle(); await h.settle();
  const current = h.flows.get(flow.id);
  const [billing, publish, deletion, ownerAnswered] = current.decisions.map((item) => h.decisionStore.get(item.id));
  for (const [rec, expectedKind, expectedPrefix] of [
    [billing, '課金', '【必ず社長：課金】'],
    [publish, '公開', '【必ず社長：公開】'],
    [deletion, '削除', '【必ず社長：削除】'],
  ]) {
    assert.equal(rec.category, 'owner', expectedKind);
    assert.equal(rec.ownerKind, expectedKind);
    assert.equal(rec.highRisk, true, expectedKind);
    assert.ok(rec.impact.startsWith(expectedPrefix), rec.impact);
  }

  // A record already answered by the owner cannot be answered again by Monet (decision_closed).
  assert.equal(ownerAnswered.category, 'delegable');
  await h.decisions.answer({
    id: ownerAnswered.id,
    deviceId: 'dev_owner',
    body: { requestId: 'owner-fixed-1', optionIndex: null, note: 'べつせっしょんで決めるのでまって' },
  });
  await assert.rejects(
    h.decisions.answerAsMonet({ id: ownerAnswered.id, body: { optionIndex: 0 }, reason: '上書き不可の確認' }),
    { code: 'decision_closed', status: 409 },
  );
  const after = h.decisionStore.get(ownerAnswered.id);
  assert.equal(after.status, 'answered');
  assert.equal(after.answer.answeredBy, 'owner');
  assert.equal(after.answer.label, 'べつせっしょんで決めるのでまって');
  assert.equal(after.overturned, undefined);
});

// A rework-limit item of a flow, raised the way J27 was (synthetic ids only).
async function reworkLimitItem(h, requestId, title) {
  const { flow } = await h.start({ dryStaff: true, requestId, title });
  await h.settle(); await h.settle();
  const sessionId = h.flows.get(flow.id).packages[0].sessionId;
  const event = h.returns(sessionId, SLIP);
  const [turn] = (await h.pipeline.claim({ caller: MONET, ids: [event.id] })).events;
  const out = await h.pipeline.applyVerdict(turn.id, { verdict: 'rework', note: 'まだ通らない', followup: 'again' }, { caller: MONET });
  assert.equal(out.escalated, 'rework_limit');
  assert.equal(h.flows.get(flow.id).state, 'awaiting_decision');
  return { flowId: flow.id, sessionId, decisionId: out.decisionId };
}

test('settled flow withdraws its open decisions', async (t) => {
  const h = harness(t, { config: { maxRework: 0 } });
  const live = await reworkLimitItem(h, 'r-live', '件数を出す（継続中）');
  const closed = await reworkLimitItem(h, 'r-closed', '件数を出す（停止）');
  const done = await reworkLimitItem(h, 'r-done', '件数を出す（要件完了）');
  const verifiedPkg = await reworkLimitItem(h, 'r-verified', '件数を出す（照合済み）');
  const answered = await reworkLimitItem(h, 'r-answered', '件数を出す（回答済み）');
  // An item an agent asked on the board directly, with no flow behind it.
  const own = h.decisionStore.add({ title: '色を選ぶ', summary: '見出しの色', options: [{ label: '青' }, { label: '緑' }], impact: '【任せられる】見た目',
    requestId: 'own-1', source: { paseoAgentId: 'agent-own-1', sessionId: null, name: null } }).decision;

  // The flow stopped (a step failed twice) while its item was open.
  h.flows.advance(closed.flowId, 'awaiting_decision', 'failed', { retryAt: null });
  // The owner completed the requirement by other means.
  const doneReq = h.flows.get(done.flowId).requirementIds[0];
  h.projects.mutate((all) => { all[P].requirements.find((row) => row.id === doneReq).status = 'completed'; });
  // A return of the package still queued for Monet is verified while its item is open.
  h.clock.now += 1000;
  const again = h.pipeline.replay(verifiedPkg.sessionId);
  const [turn] = (await h.pipeline.claim({ caller: MONET, ids: [again.id] })).events;
  const ids = turn.packet.acceptance.map((item) => item.id);
  await h.pipeline.applyVerdict(turn.id, verified(ids), { caller: MONET });
  assert.equal(h.flows.get(verifiedPkg.flowId).packages[0].state, 'verified');
  // An answered item (stored for the flow) whose flow then stopped stays answered.
  await h.decisions.answerAsMonet({ id: answered.decisionId, body: { optionIndex: 0 }, reason: '範囲を見直す' });
  h.flows.advance(answered.flowId, ['awaiting_decision', 'verifying', 'dispatching'], 'failed', { retryAt: null });

  const due = h.pipeline.settledDecisions(h.decisionStore.all());
  assert.deepEqual(Object.fromEntries(due), { [closed.decisionId]: 'flow_closed', [done.decisionId]: 'requirement_settled', [verifiedPkg.decisionId]: 'package_settled' });

  // The board's reconcile pass withdraws them, silently.
  const notices = [];
  const board = createDecisionService({ store: h.decisionStore, notify: async (event) => { notices.push(event); return { delivered: true }; }, now: () => h.clock.now,
    settledDecisions: (records) => h.pipeline.settledDecisions(records) });
  const listed = (await board.list()).items;
  const status = (id) => h.decisionStore.get(id);
  for (const id of [closed.decisionId, done.decisionId, verifiedPkg.decisionId]) {
    assert.equal(status(id).status, 'withdrawn');
    assert.equal(status(id).withdrawReason, 'flow_settled');
    assert.ok(!listed.some((item) => item.id === id));
  }
  assert.equal(status(live.decisionId).status, 'open');
  assert.equal(status(own.id).status, 'open');
  assert.equal(status(answered.decisionId).status, 'answered');
  assert.deepEqual(listed.filter((item) => item.status === 'open').map((item) => item.id).sort(), [live.decisionId, own.id].sort());
  assert.ok(listed.some((item) => item.id === answered.decisionId));
  assert.deepEqual(notices, []);
  assert.equal(h.pipeline.settledDecisions(h.decisionStore.all()).size, 0);

  // The flows go on: the verified package's flow resumes without sending an answer;
  // the live flow still waits on its item.
  const sends = h.calls.send.length;
  await h.settle(); await h.settle();
  const resumed = h.flows.get(verifiedPkg.flowId);
  assert.notEqual(resumed.state, 'awaiting_decision');
  assert.equal(resumed.decisions.find((item) => item.id === verifiedPkg.decisionId).settled, 'flow_settled');
  assert.equal(h.calls.send.slice(sends).filter((call) => call.sessionId === verifiedPkg.sessionId).length, 0);
  assert.equal(h.flows.get(live.flowId).state, 'awaiting_decision');
  assert.equal(h.decisionStore.get(live.decisionId).status, 'open');
});

test('the tick withdraws settled items when nobody reads the board', async (t) => {
  const h = harness(t, { config: { maxRework: 0 } });
  const closed = await reworkLimitItem(h, 'r-tick', '件数を出す（停止・巡回）');
  h.flows.advance(closed.flowId, 'awaiting_decision', 'failed', { retryAt: null });
  await h.settle();
  assert.equal(h.decisionStore.get(closed.decisionId).withdrawReason, 'flow_settled');
});

test('the rework-limit escalation raises one item per package while it is open', async (t) => {
  const h = harness(t, { config: { maxRework: 0 } });
  const first = await reworkLimitItem(h, 'r-once', '件数を出す（一度だけ）');
  // A second return of the blocked package still queued for Monet is sent back once more.
  h.clock.now += 1000;
  const event = h.pipeline.replay(first.sessionId);
  const [turn] = (await h.pipeline.claim({ caller: MONET, ids: [event.id] })).events;
  const out = await h.pipeline.applyVerdict(turn.id, { verdict: 'rework', note: 'まだ通らない', followup: 'again' }, { caller: MONET });
  assert.equal(out.escalated, 'rework_limit');
  assert.equal(out.decisionId, first.decisionId);
  assert.equal(out.joined, first.decisionId);
  const items = h.decisionStore.all().filter((r) => r.status === 'open' && r.title === '手直しが収束しません');
  assert.deepEqual(items.map((r) => r.id), [first.decisionId]);
  const flow = h.flows.get(first.flowId);
  assert.equal(flow.decisions.filter((item) => item.purpose === 'verdict').length, 1);
  assert.equal(flow.state, 'awaiting_decision');
  assert.equal(flow.packages[0].state, 'blocked');

  // Once that item is answered with rework, one rework grant is added; after it is spent, a later exhaustion asks again.
  await h.decisions.answerAsMonet({ id: first.decisionId, body: { optionIndex: 1 }, reason: '範囲を絞って続ける' });
  await h.settle(); await h.settle();
  const resumedDecision = h.decisionStore.get(first.decisionId);
  assert.equal(resumedDecision.delivery.state, 'delivered');
  assert.ok(resumedDecision.delivery.deliveredAt);
  assert.equal(h.flows.get(first.flowId).packages[0].reworkGrants, 1);
  const grantedReturn = h.returns(first.sessionId, SLIP);
  const [grantedTurn] = (await h.pipeline.claim({ caller: MONET, ids: [grantedReturn.id] })).events;
  const grantedOut = await h.pipeline.applyVerdict(grantedTurn.id, { verdict: 'rework', note: '追加1回の手直し', followup: 'fix once' }, { caller: MONET });
  assert.equal(grantedOut.applied, 'rework');
  assert.equal(grantedOut.decisionId, undefined);
  assert.equal(h.flows.get(first.flowId).packages[0].rework, 1);

  const later = h.returns(first.sessionId, SLIP);
  const [next] = (await h.pipeline.claim({ caller: MONET, ids: [later.id] })).events;
  const third = await h.pipeline.applyVerdict(next.id, { verdict: 'rework', note: 'まだ通らない', followup: 'again' }, { caller: MONET });
  assert.ok(third.decisionId);
  assert.notEqual(third.decisionId, first.decisionId);
  assert.equal(third.joined, undefined);
});

test('rework-limit answered with stop-work sends nothing, stops the package, marks delivery delivered, closes the flow, and prevents recurrence', async (t) => {
  const h = harness(t, { config: { maxRework: 0 } });
  const item = await reworkLimitItem(h, 'r-stop-work', '件数を出す（停止選択）');
  const sendsBefore = h.calls.send.length;
  const stopsBefore = h.calls.stop.length;

  // optionIndex 0 is the recommended option: 「この作業を止めて要件を見直す」.
  await h.decisions.answerAsMonet({ id: item.decisionId, body: { optionIndex: 0 }, reason: '上限到達のため作業を止めて要件を見直す' });
  await h.settle(); await h.settle();

  // Nothing is sent to the session (and the session is not destroyed so Monet may reopen it).
  assert.equal(h.calls.send.length, sendsBefore);
  assert.equal(h.calls.stop.length, stopsBefore);

  // Delivery settles from stored to delivered with a timestamp.
  const settledDecision = h.decisionStore.get(item.decisionId);
  assert.equal(settledDecision.status, 'answered');
  assert.equal(settledDecision.delivery.state, 'delivered');
  assert.ok(settledDecision.delivery.deliveredAt);

  // Package is marked stopped with stoppedAt/stopReason and the single-package flow closes cleanly.
  const flow = h.flows.get(item.flowId);
  assert.equal(flow.packages[0].state, 'stopped');
  assert.ok(flow.packages[0].stoppedAt);
  assert.equal(flow.packages[0].stopReason, 'decision_stop');
  assert.equal(flow.state, 'failed');
  assert.equal(flow.failure?.code, 'package_stopped');

  // A late return from the stopped session is acked as noted and never raises a duplicate decision.
  const decisionsBefore = h.decisionStore.all().length;
  const late = h.returns(item.sessionId, SLIP);
  assert.equal(late.state, 'acked');
  assert.equal(late.verdict?.verdict, 'noted');
  await h.settle();
  assert.equal(h.decisionStore.all().length, decisionsBefore);
});

test('multi-package flow keeps sibling packages running after one package stops, then closes cleanly once siblings settle', async (t) => {
  const h = harness(t, { config: { maxRework: 0 } });
  const { flow } = await h.start({ dryStaff: true, requestId: 'r-multi-stop', title: '並列パッケージの片側停止' });
  await h.settle(); await h.settle();
  // Inject a running sibling package (wp2) and a dependent package (wp3 after wp1) on the flow.
  const wp1Session = h.flows.get(flow.id).packages[0].sessionId;
  const wp2Session = 'ses_sibling00000002';
  h.rows.set(wp2Session, { id: wp2Session, name: '実装｜兄弟パッケージ', phase: 'running', projectId: P, source: 'paseo', delegate: { sessionId: 'agent-wp2' } });
  h.flows.update(flow.id, (draft) => {
    const reqId = draft.packages[0].requirementId;
    draft.packages.push(
      { ...structuredClone(draft.packages[0]), id: 'wp2', title: '兄弟作業', sessionId: wp2Session, state: 'running', rework: 0, after: [] },
      { ...structuredClone(draft.packages[0]), id: 'wp3', title: '後続作業', sessionId: null, state: 'waiting', rework: 0, after: ['wp1'] },
    );
    draft.packages[1].requirementId = reqId;
    draft.packages[2].requirementId = reqId;
  });

  // wp1 hits rework limit and Monet chooses stop-work.
  const ev1 = h.returns(wp1Session, SLIP);
  const [turn1] = (await h.pipeline.claim({ caller: MONET, ids: [ev1.id] })).events;
  const escalated = await h.pipeline.applyVerdict(turn1.id, { verdict: 'rework', note: '収束しない', followup: 'again' }, { caller: MONET });
  assert.equal(escalated.escalated, 'rework_limit');

  const sendsBefore = h.calls.send.length;
  await h.decisions.answerAsMonet({ id: escalated.decisionId, body: { optionIndex: 0 }, reason: 'wp1を止めて見直す' });
  await h.settle(); await h.settle();

  assert.equal(h.calls.send.length, sendsBefore);
  let cur = h.flows.get(flow.id);
  assert.equal(cur.packages.find((p) => p.id === 'wp1').state, 'stopped');
  assert.equal(cur.packages.find((p) => p.id === 'wp2').state, 'running');
  assert.notEqual(cur.state, 'failed');

  // Late return from stopped wp1 is acked as noted without triggering gate or decision while flow is still active.
  const late = h.returns(wp1Session, SLIP);
  assert.equal(late.state, 'acked');
  assert.equal(late.verdict?.verdict, 'noted');

  // Once wp2 verifies, no active or runnable packages remain (wp3 depends on stopped wp1), so flow closes cleanly.
  const ev2 = h.returns(wp2Session, SLIP);
  const [turn2] = (await h.pipeline.claim({ caller: MONET, ids: [ev2.id] })).events;
  await h.pipeline.applyVerdict(turn2.id, verified(turn2.packet.acceptance.map((a) => a.id)), { caller: MONET });
  await h.settle();
  cur = h.flows.get(flow.id);
  assert.equal(cur.packages.find((p) => p.id === 'wp2').state, 'verified');
  assert.equal(cur.state, 'failed');
  assert.equal(cur.failure?.code, 'package_stopped');
});

test('advisor reconciliation: fast finish (same-ms timestamp) is harvested and auto-archived; capacity-queued idle advisor is not falsely failed', async (t) => {
  const h = harness(t);
  const { flow } = await h.start({ size: 'M', dryStaff: true });
  await h.settle(); await h.settle();
  const advisorSid = h.flows.get(flow.id).advisor.sessionId;
  // Simulate capacity-queued unstarted session: awaiting_review with attentionReason=null and empty reply.
  Object.assign(h.rows.get(advisorSid), { phase: 'awaiting_review', attentionReason: null, attentionTimestamp: new Date(h.clock.now + 100).toISOString() });
  h.replies.set(advisorSid, '');
  await h.settle();
  assert.equal(h.flows.get(flow.id).state, 'advising', 'unstarted capacity-queued session must stay advising');
  assert.equal(h.flows.get(flow.id).advisor.repairs, 0, 'unstarted capacity-queued session must not trigger repair');

  // Now simulate fast finish whose attentionTimestamp is slightly before startedAt (observe skew) with attentionReason=finished.
  Object.assign(h.rows.get(advisorSid), { phase: 'awaiting_review', attentionReason: 'finished', attentionTimestamp: new Date(h.clock.now - 200).toISOString() });
  h.replies.set(advisorSid, designReply());
  await h.settle();
  assert.equal(h.flows.get(flow.id).advisor.state, 'done');
  assert.ok(h.calls.archive.includes(advisorSid), 'reconciled advisor must be auto-archived');
});

test('parallel dispatch: up to 5 independent ready packages launch in a single tick', async (t) => {
  const h = harness(t);
  const { flow } = await h.start({ size: 'M', dryStaff: true });
  await h.settle(); await h.settle();
  const advisorSid = h.flows.get(flow.id).advisor.sessionId;
  const pkgs = [1, 2, 3, 4, 5, 6].map((n) => ({
    id: `wp${n}`, requirement: 0, title: `Bridge｜並列作業${n}`, profile: 'neon-high',
    repo: '/Users/laa/dev/hermes-conduit', owns: [`bridge/src/p${n}.mjs`], after: [],
    purpose: `p${n}`, completion: `c${n}`, scope: `s${n}`, prompt: `do wp${n}`,
  }));
  h.returns(advisorSid, designReply({ packages: pkgs }));
  await h.settle();
  const current = h.flows.get(flow.id);
  assert.equal(current.packages.filter((p) => p.state === 'running').length, 5);
  assert.equal(current.packages.filter((p) => p.state === 'waiting').length, 1);
});

test('staffSynthesis gate: advisor omitting staffSynthesis when staff contributed triggers repair', async (t) => {
  const h = harness(t);
  const { flow } = await h.start({ size: 'M' });
  await h.settle(); await h.settle();
  const advisorSid = h.flows.get(flow.id).advisor.sessionId;
  h.returns(advisorSid, designReply({ staffSynthesis: undefined }));
  await h.settle();
  assert.equal(h.flows.get(flow.id).state, 'advising');
  assert.equal(h.flows.get(flow.id).advisor.repairs, 1);
  assert.equal(h.flows.get(flow.id).advisor.reason, 'staff_synthesis_required');
  assert.equal(h.calls.send.length, 1);
  h.returns(advisorSid, designReply({
    staffSynthesis: [
      { role: 'cto', decision: 'adopted', rationale: 'Bridge分離を採用' },
      { role: 'cpo', decision: 'rejected', rationale: '別件重複のため除外' },
    ],
  }));
  await h.settle();
  assert.equal(h.flows.get(flow.id).advisor.state, 'done');
  assert.equal(h.flows.get(flow.id).design.staffSynthesis.length, 2);
});

test('opinion synthesis end-to-end: S-size staff conflict escalates to advisor, rejects unresolved conflict/vague acceptance, and passes after repair', async (t) => {
  const h = harness(t, {
    staff: (member) => {
      if (member.role === 'cto') {
        return {
          state: 'done', ms: 5,
          position: 'stop — 既存APIスキーマを壊す変更は不可',
          evidence: 'bridge/src/routes/projects.mjs 確認済み',
          risk: '旧クライアントのパース失敗',
          alternative: '後方互換の任意フィールドとして追加',
          ask: 'none',
          scope: 'Bridge互換層のみ',
          acceptance: ['既存スキーマの後方互換テストがpassする'],
        };
      }
      return {
        state: 'done', ms: 5,
        position: 'go — そのまま既存フィールドを置換',
        evidence: 'UNVERIFIED',
        risk: 'none',
        alternative: 'none',
        ask: 'none',
        scope: '全置換',
        acceptance: ['問題なく動作する'],
      };
    },
  });

  // Size S with no risk flags normally skips advisor, but staff conflict (stop vs go) MUST escalate.
  const { flow } = await h.start({ size: 'S', risk: [] });
  await h.settle();
  assert.equal(h.flows.get(flow.id).state, 'advising');
  assert.equal(h.flows.get(flow.id).advisor.reason, 'staff_conflict');
  await h.settle();
  const advisorSid = h.flows.get(flow.id).advisor.sessionId;
  const advPrompt = h.calls.start.at(-1).task.prompt;
  assert.ok(advPrompt.includes('[CONFLICT DETECTED:'));
  assert.ok(advPrompt.includes('evidence [UNGROUNDED]: UNVERIFIED'));

  // 1st advisor reply blindly adopts both conflicting roles -> refused & triggers repair with conflict hint
  h.returns(advisorSid, designReply({
    staffSynthesis: [
      { role: 'cto', decision: 'adopted', rationale: '互換性維持の懸念をそのまま採用' },
      { role: 'cpo', decision: 'adopted', rationale: '全置換案もそのまま採用する' },
    ],
  }));
  await h.settle();
  assert.equal(h.flows.get(flow.id).state, 'advising');
  assert.equal(h.flows.get(flow.id).advisor.repairs, 1);
  assert.equal(h.flows.get(flow.id).advisor.reason, 'staff_synthesis_conflict_unresolved');
  assert.match(h.calls.send[0].text, /staff_synthesis_conflict_unresolved/);
  assert.match(h.calls.send[0].text, /modified or rejected/);

  // 2nd advisor reply resolves the conflict, rejects ungrounded scope creep, and provides verifiable acceptance
  h.returns(advisorSid, designReply({
    staffSynthesis: [
      { role: 'cto', decision: 'adopted', rationale: '既存API互換を守るため任意フィールド追加を採用' },
      { role: 'cpo', decision: 'rejected', rationale: '根拠がUNVERIFIEDかつ破壊的変更になるため全置換案を却下' },
    ],
    requirements: [{
      title: 'Work一覧に件数を出す',
      details: '後方互換を保って一覧見出しに件数を追加する',
      acceptance: [
        { id: 'a1', text: '既存スキーマの後方互換テストがexit 0で通る', check: 'node --test /Users/laa/dev/hermes-conduit/bridge/test/projects.test.mjs' },
        { id: 'a2', text: '一覧見出しに件数が表示される', check: 'LOOK: 一覧見出しに件数が表示されることを確認' },
      ],
    }],
  }));
  await h.settle();
  const designed = h.flows.get(flow.id);
  assert.equal(designed.advisor.state, 'done');
  assert.equal(designed.design.staffSynthesis.length, 2);
  assert.equal(designed.design.staffSynthesis.find((e) => e.role === 'cpo').decision, 'rejected');
  const [req] = h.requirementsOf();
  assert.equal(req.design.staffSynthesis.length, 2);
  assert.equal(req.acceptance.length, 2);
  await h.settle();
  const wp1Start = h.calls.start.find((call) => call.requestId === `${flow.id}:wp1`);
  assert.ok(wp1Start?.task?.prompt.includes('cpo [rejected]: 根拠がUNVERIFIEDかつ破壊的変更になるため全置換案を却下'));
});

test('verify gate: startGate passes package/flow repo as cwd; advisory and check_unrunnable hand back without rework; mixed failures keep rework path', async (t) => {
  const h = harness(t, { config: { maxRework: 2, guards: { failureIndex: { enabled: true }, multiStageVerify: { enabled: true } } } });
  const findingStore = createFindingStore({ dir: h.dir, now: () => h.clock.now });
  const seenChecks = [];
  let nextEvidence = null;
  const verifyGate = {
    enabled: () => true,
    run: async ({ checks }) => {
      seenChecks.push(structuredClone(checks));
      return { evidence: nextEvidence(checks), path: join(h.dir, 'ev.json') };
    },
  };
  const pipeline = createFlowPipeline({
    flows: h.flows,
    inbox: h.inbox,
    requirements: h.requirements,
    projects: h.projects,
    sessionStore: { get: (id) => (h.rows.has(id) ? structuredClone(h.rows.get(id)) : null), all: () => [...h.rows.values()].map((r) => structuredClone(r)) },
    decisionStore: h.decisionStore,
    decisions: h.decisions,
    findingStore,
    runners: {
      async runStaff() { return { state: 'absent', reason: 'dry', ms: 0 }; },
      async startSession(input) {
        h.calls.start.push(structuredClone(input));
        const id = `ses_${createHash('sha256').update(input.requestId).digest('hex').slice(0, 16)}`;
        if (!h.rows.has(id)) {
          h.rows.set(id, { id, name: input.name, phase: 'running', projectId: input.projectId, profile: input.profile, delegate: { origin: 'laa-bridge', sessionId: `agent-${id}` }, attentionTimestamp: null });
        }
        return { sessionId: id, created: true };
      },
      async lastReply(id) { return h.replies.get(id) ?? ''; },
      async send(input) { h.calls.send.push(input); return { queued: false }; },
      async stop(id) { h.calls.stop.push(id); },
      async archive() {},
    },
    config: h.config,
    now: () => h.clock.now,
    verifyGate,
  });

  const { flow } = await pipeline.start({
    projectId: P,
    requestId: 'r-gate-adv',
    title: '参考照合と実行不能の保護',
    repo: '/Users/laa/dev/hermes-conduit',
    size: 'S',
    dryStaff: true,
  });
  await h.settle(pipeline);
  await h.settle(pipeline);
  const reqId = h.flows.get(flow.id).requirementIds[0];
  h.requirements.update(P, reqId, {
    acceptance: [
      { id: 'a1', text: 'wp1の項目', check: 'true', status: 'open' },
      { id: 'a2', text: 'wp2の項目', check: 'true', status: 'open' },
    ],
  }, 'bridge');
  h.flows.update(flow.id, (draft) => {
    const base = structuredClone(draft.packages[0]);
    draft.packages.push({ ...base, id: 'wp2', title: '兄弟作業', sessionId: null, state: 'waiting', after: ['wp1'], rework: 0 });
  });
  const wp1Sid = h.flows.get(flow.id).packages[0].sessionId;

  // 1) Advisory: sibling wp2 is not verified -> gate rework is advisory (no acceptance patch, no rework, no failure index, no streak).
  nextEvidence = () => ({
    verdict: 'rework',
    contentHash: 'advhash000000001',
    finishedAt: new Date(h.clock.now).toISOString(),
    summary: { passed: ['a1'], failed: ['a2'], errors: [], deferred: [] },
    checks: [
      { id: 'a1', type: 'command', status: 'passed', exitCode: 0 },
      { id: 'a2', type: 'command', status: 'failed', exitCode: 1, output: 'not yet built' },
    ],
  });
  const evAdv = h.returns(wp1Sid, SLIP, { through: pipeline });
  await pipeline.idle();
  assert.equal(seenChecks.at(-1)[0].cwd, '/Users/laa/dev/hermes-conduit', 'startGate passes pkg/flow repo as cwd');
  assert.equal(h.calls.send.length, 0);
  assert.equal(h.flows.get(flow.id).packages[0].rework, 0);
  assert.equal(pipeline.failureIndex.list().length, 0);
  assert.deepEqual(h.requirementsOf().find((r) => r.id === reqId).acceptance.map((a) => a.status), ['open', 'open']);
  const storedAdv = h.inbox.get(evAdv.id);
  assert.equal(storedAdv.handler, 'monet');
  assert.equal(storedAdv.state, 'new');
  assert.equal(storedAdv.packet.verification.state, 'advisory');
  assert.deepEqual(storedAdv.packet.verification.pendingPackages, ['wp2']);

  // Claim advisory event -> multiStage guidance lists passed/failed/contentHash and accepts stage1 from verdict.
  const [claimedAdv] = (await pipeline.claim({ caller: MONET, ids: [evAdv.id] })).events;
  assert.ok(claimedAdv.prompt.includes('state=advisory'));
  assert.ok(claimedAdv.prompt.includes('advhash000000001'));
  await pipeline.applyVerdict(claimedAdv.id, { verdict: 'noted', note: '次へ進む' }, { caller: MONET });

  // 2) Mark sibling wp2 verified -> unrunnable-only checks (exit=127 & spawn error) hand back as check_unrunnable without rework, record index.
  h.flows.setPackage(flow.id, 'wp2', (draft) => { draft.state = 'verified'; });
  nextEvidence = () => ({
    verdict: 'rework',
    contentHash: 'unrunhash0000001',
    finishedAt: new Date(h.clock.now).toISOString(),
    summary: { passed: [], failed: ['a1'], errors: ['a2'], deferred: [] },
    checks: [
      { id: 'a1', type: 'command', status: 'failed', exitCode: 127, output: 'not found' },
      { id: 'a2', type: 'command', status: 'error', reason: 'spawn:ENOENT' },
    ],
  });
  const evUnrun1 = h.returns(wp1Sid, SLIP, { through: pipeline });
  await pipeline.idle();
  assert.equal(h.calls.send.length, 0);
  assert.equal(h.flows.get(flow.id).packages[0].rework, 0);
  assert.equal(pipeline.failureIndex.list().length, 1);
  assert.equal(findingStore.all().length, 0, 'single unrunnable occurrence (<2) does not open Findings card yet');
  const storedUnrun1 = h.inbox.get(evUnrun1.id);
  assert.equal(storedUnrun1.handler, 'monet');
  assert.equal(storedUnrun1.packet.verification.state, 'check_unrunnable');
  const [claimedUnrun1] = (await pipeline.claim({ caller: MONET, ids: [evUnrun1.id] })).events;
  assert.ok(claimedUnrun1.prompt.includes('state=check_unrunnable'));
  assert.ok(claimedUnrun1.prompt.includes('unrunhash0000001'));
  await pipeline.applyVerdict(claimedUnrun1.id, { verdict: 'noted', note: '環境確認中' }, { caller: MONET });

  // Second unrunnable occurrence (exit=126) -> still no rework, records in failureIndex without opening Findings card (retired 2026-12-12).
  nextEvidence = () => ({
    verdict: 'rework',
    contentHash: 'unrunhash0000002',
    finishedAt: new Date(h.clock.now).toISOString(),
    summary: { passed: ['a1'], failed: ['a2'], errors: [], deferred: [] },
    checks: [
      { id: 'a1', type: 'command', status: 'passed', exitCode: 0 },
      { id: 'a2', type: 'command', status: 'failed', exitCode: 126, output: 'permission denied' },
    ],
  });
  const evUnrun2 = h.returns(wp1Sid, SLIP, { through: pipeline });
  await pipeline.idle();
  assert.equal(h.calls.send.length, 0);
  assert.equal(h.flows.get(flow.id).packages[0].rework, 0);
  assert.equal(pipeline.failureIndex.list().length, 2);
  assert.equal(findingStore.all().length, 0);
  const [claimedUnrun2] = (await pipeline.claim({ caller: MONET, ids: [evUnrun2.id] })).events;
  await pipeline.applyVerdict(claimedUnrun2.id, { verdict: 'noted', note: '次へ進む' }, { caller: MONET });

  // 3) Mixed failures (one exit=127 + one exit=1) keep the normal rework path.
  nextEvidence = () => ({
    verdict: 'rework',
    contentHash: 'mixedhash0000001',
    finishedAt: new Date(h.clock.now).toISOString(),
    summary: { passed: [], failed: ['a1', 'a2'], errors: [], deferred: [] },
    checks: [
      { id: 'a1', type: 'command', status: 'failed', exitCode: 127, output: 'not found' },
      { id: 'a2', type: 'command', status: 'failed', exitCode: 1, output: 'assertion failed' },
    ],
  });
  const evMixed = h.returns(wp1Sid, SLIP, { through: pipeline });
  await pipeline.idle();
  assert.equal(h.calls.send.length, 1, 'mixed failure sends normal rework');
  assert.equal(h.flows.get(flow.id).packages[0].rework, 1);
  assert.equal(h.inbox.get(evMixed.id).state, 'acked');
  assert.equal(h.inbox.get(evMixed.id).verdict?.verdict, 'rework');
});

test('auto-archive gate on inbox verified ack: blocks partial, residual, open requirements, open follow-ups, continuous, and milestone returns; allows true complete', async (t) => {
  const activeFollowups = [];
  const followupStore = { all: () => activeFollowups };
  const logs = [];
  const h = harness(t, { followupStore, log: (entry) => logs.push(entry) });
  const { pipeline } = h;

  const addStandalone = (id, props = {}) => {
    const row = {
      id,
      name: props.name ?? `Standalone｜${id}`,
      phase: 'running',
      projectId: P,
      profile: 'neon-xhigh',
      delegate: { origin: 'hermes-conduit', sessionId: `work-${id}` },
      attentionTimestamp: null,
      ...props,
    };
    h.rows.set(id, row);
    return row;
  };

  // Helper: trigger standalone return -> claim -> applyVerdict('verified')
  const returnAndVerify = async (sid, replyText, note = '実物確認済み', by = 'reviewer') => {
    const ev = h.returns(sid, replyText, { through: pipeline });
    assert.ok(ev, `return event expected for ${sid}`);
    const [claimed] = (await pipeline.claim({ caller: MONET, ids: [ev.id] })).events;
    assert.ok(claimed, `claimed event expected for ${sid}`);
    await pipeline.applyVerdict(claimed.id, { verdict: 'verified', note, by }, { caller: MONET });
    return h.inbox.get(ev.id);
  };
  const blockGateFor = (sid) => logs.find((entry) => entry.event === 'flow_session_auto_archive_blocked' && entry.sessionId === sid)?.gate;

  const monetOnly = 'ses_00000000000000fc';
  addStandalone(monetOnly);
  await returnAndVerify(monetOnly, SLIP, '受入確認済み', 'monet');
  assert.equal(blockGateFor(monetOnly), 'review_required');
  assert.ok(!h.calls.archive.includes(monetOnly));

  // (a) RESULT: partial with RESIDUAL -> must NOT archive on verified ack.
  const sidPartial = 'ses_0000000000000001';
  addStandalone(sidPartial);
  await returnAndVerify(sidPartial, 'RESULT: partial\nCHANGED: phase 1\nVERIFIED: tests pass\nRESIDUAL: phase 2 remaining\nNEEDS_OWNER: none');
  assert.ok(!h.calls.archive.includes(sidPartial), 'partial slip must NOT auto-archive');
  assert.equal(blockGateFor(sidPartial), 'incomplete_slip:partial');

  // (b) RESULT: done with non-none multiline RESIDUAL (Gazania ses_491de65b5ccfc231 regression) -> must NOT archive.
  const sidDoneResid = 'ses_0000000000000002';
  addStandalone(sidDoneResid, { name: 'Gazania｜P0是正と検証' });
  await returnAndVerify(
    sidDoneResid,
    'RESULT: done\nCHANGED: trading-bot 64ca0fe\nVERIFIED: 629 passed\nRESIDUAL:\n- KeepAlive daemons still on pre-commit code\n- Disk 82.4GB < 84GB\nNEEDS_OWNER: none',
  );
  assert.ok(!h.calls.archive.includes(sidDoneResid), 'done slip with non-none RESIDUAL must NOT auto-archive');
  assert.equal(blockGateFor(sidDoneResid), 'slip_has_residual');

  // (c1a) Clean done slip but linked requirement still has an open acceptance item -> must NOT archive.
  const sidOpenAcc = 'ses_0000000000000003';
  addStandalone(sidOpenAcc);
  h.projects.mutate((all) => {
    all[P].requirements.push({
      id: 'req_000000000001',
      title: '一部未検証の要件',
      status: 'in_progress',
      sessionIds: [sidOpenAcc],
      acceptance: [
        { id: 'a1', text: 'Phase 1', status: 'passed' },
        { id: 'a2', text: 'Phase 2', status: 'open' },
      ],
      createdAt: new Date(h.clock.now).toISOString(),
      updatedAt: new Date(h.clock.now).toISOString(),
    });
  });
  await assert.rejects(() => returnAndVerify(sidOpenAcc, SLIP), { code: 'acceptance_open' });
  assert.ok(!h.calls.archive.includes(sidOpenAcc), 'session with open requirement acceptance must NOT auto-archive');

  // (c1b) Clean done slip with a second linked requirement still in_progress -> must NOT archive.
  const sidOpenReq = 'ses_0000000000000009';
  addStandalone(sidOpenReq);
  h.projects.mutate((all) => {
    all[P].requirements.push(
      {
        id: 'req_000000000010',
        title: '第1要件',
        status: 'in_progress',
        sessionIds: [sidOpenReq],
        createdAt: new Date(h.clock.now).toISOString(),
        updatedAt: new Date(h.clock.now).toISOString(),
      },
      {
        id: 'req_000000000011',
        title: '第2未完要件',
        status: 'in_progress',
        sessionIds: [sidOpenReq],
        createdAt: new Date(h.clock.now).toISOString(),
        updatedAt: new Date(h.clock.now).toISOString(),
      },
    );
  });
  await returnAndVerify(sidOpenReq, SLIP);
  assert.ok(!h.calls.archive.includes(sidOpenReq), 'session with another open linked requirement must NOT auto-archive');
  assert.equal(blockGateFor(sidOpenReq), 'open_requirements');

  // (c2) Clean done slip but open linked All Staff follow-up -> must NOT archive.
  const sidOpenFup = 'ses_0000000000000004';
  addStandalone(sidOpenFup);
  activeFollowups.push({ id: 'fup_000000000001', status: 'in_progress', linkedSessionId: sidOpenFup });
  await returnAndVerify(sidOpenFup, SLIP);
  assert.ok(!h.calls.archive.includes(sidOpenFup), 'session with open linked follow-up must NOT auto-archive');
  assert.equal(blockGateFor(sidOpenFup), 'open_followups');

  // (d) Clean done slip but explicit continuous / until-complete / 24/7 directive -> must NOT archive.
  const sidCont247 = 'ses_0000000000000005';
  addStandalone(sidCont247, {
    name: 'Gazania｜24時間RSI本完遂',
    initialInstruction: { text: 'Run 24/7 continuous edge hunting until complete.' },
  });
  await returnAndVerify(sidCont247, SLIP);
  assert.ok(!h.calls.archive.includes(sidCont247), 'continuous/24-7 session must NOT auto-archive');
  assert.equal(blockGateFor(sidCont247), 'continuous_session');

  const sidUntil = 'ses_0000000000000006';
  addStandalone(sidUntil, { name: 'Backfill until complete' });
  await returnAndVerify(sidUntil, SLIP);
  assert.ok(!h.calls.archive.includes(sidUntil), 'until-complete session must NOT auto-archive');
  assert.equal(blockGateFor(sidUntil), 'continuous_session');

  // (e) Milestone return without RESULT: done slip -> must NOT archive on verified ack.
  const sidMilestone = 'ses_0000000000000007';
  addStandalone(sidMilestone);
  await returnAndVerify(sidMilestone, 'Phase 1 milestone checked; ready for next step.');
  assert.ok(!h.calls.archive.includes(sidMilestone), 'milestone return without RESULT: done must NOT auto-archive');
  assert.equal(blockGateFor(sidMilestone), 'slip_missing_done');

  // (f) True complete: RESULT: done + RESIDUAL: none + NEEDS_OWNER: none + all linked requirements completed + no open follow-ups + non-continuous -> ALLOWED to archive.
  const sidComplete = 'ses_0000000000000008';
  addStandalone(sidComplete);
  h.projects.mutate((all) => {
    all[P].requirements.push({
      id: 'req_000000000002',
      title: '完了した要件',
      status: 'completed',
      sessionIds: [sidComplete],
      createdAt: new Date(h.clock.now).toISOString(),
      updatedAt: new Date(h.clock.now).toISOString(),
    });
  });
  activeFollowups.push({ id: 'fup_000000000002', status: 'completed', linkedSessionId: sidComplete });
  await returnAndVerify(sidComplete, SLIP);
  assert.ok(h.calls.archive.includes(sidComplete), 'true complete session must be allowed to auto-archive');
});

test('Veritas (verdict.by="reviewer") completes a flow requirement with verifiedBy="reviewer" and archives without 403', async (t) => {
  const h = harness(t);
  const { flow } = await h.start({ requestId: 'veritas-by-reviewer-1' });
  await h.settle();
  await h.settle();
  const running = h.flows.get(flow.id);
  const pkg = running.packages[0];
  assert.ok(pkg.sessionId);
  h.returns(pkg.sessionId, `実装しました。\n${SLIP}`);
  const claimed = await h.pipeline.claim({ caller: MONET });
  assert.equal(claimed.events.length, 1);
  const [turn] = claimed.events;
  const reqBefore = h.requirementsOf()[0];
  const passedAcc = (reqBefore.acceptance ?? []).map((a) => ({ id: a.id, status: 'passed', note: '実物照合OK' }));
  const out = await h.pipeline.applyVerdict(turn.id, {
    verdict: 'verified',
    by: 'reviewer',
    note: 'Veritas独立レビューで受入条件を全項目照合済み',
    acceptance: passedAcc,
  }, { caller: MONET });
  assert.equal(out.requirement, 'completed');
  const reqAfter = h.requirementsOf()[0];
  assert.equal(reqAfter.status, 'completed');
  assert.equal(reqAfter.verifiedBy, 'reviewer');
  assert.equal(h.inbox.get(turn.id).verdict.by, 'reviewer');
  assert.equal(h.flows.get(flow.id).packages[0].state, 'verified');
  assert.ok(h.calls.archive.includes(pkg.sessionId));
});
