// The requirement flow against the real session service: what the runners send
// to createSession / sendMessage / conversation must be what the service takes.
// Only the delegation adapter, the conversation log and the staff one-shot are stubs.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createDecisionStore } from '../src/decisions/store.mjs';
import { createDecisionService } from '../src/decisions/service.mjs';
import { createRunners, runHermesOneshot } from '../src/flow/runners.mjs';
import { loadFlowConfig } from '../src/flow/config.mjs';
import { createMonetFlow } from '../src/flow/wire.mjs';
import { createProjectStore } from '../src/routes/projects.mjs';
import { projectRequirements } from '../src/routes/project-requirements.mjs';
import { assignSessionProject } from '../src/sessions/projects.mjs';
import { createSessionService } from '../src/sessions/service.mjs';
import { createSessionStore } from '../src/sessions/store.mjs';

const P = 'prj_aaaaaaaaaaaa';
const AFTER_WINDOW = Date.parse('2026-12-27T00:00:00Z');
const MONET = { kind: 'monet' };
const SLIP = 'RESULT: done\nCHANGED: bridge/src/x.mjs — abc1234\nVERIFIED: node --test — 3 pass\nRESIDUAL: none\nNEEDS_OWNER: none';
const STAFF = 'POSITION: 進めてよい\nEVIDENCE: 既存の一覧で足りる\nRISK: 件数の取得が遅い\nALTERNATIVE: none\nASK: none\nSCOPE: 一覧の見出しだけ\nACCEPTANCE:\n- 見出しに件数が出る\n- 既存の試験が通る';

// The delegation path (laa-personal-agent) reduced to what the service calls.
function delegation(now = () => Date.now()) {
  const records = new Map();
  const calls = [];
  const need = (requestId) => records.get(requestId);
  return {
    origin: 'laa-bridge', calls, records,
    idle(requestId) { Object.assign(need(requestId), { daemonStatus: 'idle', updatedAt: new Date(now() + 1000).toISOString() }); },
    async create({ requestId, profile, cwd, task, title, mode }) {
      calls.push({ op: 'create', requestId, profile, cwd, task, title, mode });
      if (!records.has(requestId)) records.set(requestId, { sessionId: `agent-${records.size + 1}`, daemonStatus: 'running', messages: [], updatedAt: new Date(now()).toISOString(),
        requested: { profile, provider: 'claude', model: 'claude-opus', effort: 'medium' } });
      const record = need(requestId);
      return { sessionId: record.sessionId, requested: record.requested, phase: 'created', reused: false };
    },
    async status({ requestId }) {
      const record = need(requestId);
      return { phase: record.daemonStatus === 'idle' ? 'awaiting_review' : 'running', requested: record.requested, daemonStatus: record.daemonStatus, title: null, pending: [], result: null, updatedAt: record.updatedAt };
    },
    async send({ requestId, messageId, text }) {
      calls.push({ op: 'send', requestId, messageId, text });
      Object.assign(need(requestId), { daemonStatus: 'running' });
      need(requestId).messages.push(text);
      return { sent: true };
    },
    async stop({ requestId }) { calls.push({ op: 'stop', requestId }); return { stopConfirmed: true, daemonStatus: 'idle' }; },
  };
}

test('staff one-shot, session start with the brief, reply read-back, rework message and the verdict, through the real session service', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'flow-runners-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const liveModels = JSON.parse(readFileSync('/Users/laa/hq/harness/models.json', 'utf8'));
  if (liveModels.dispatch?.astraParentWindow) liveModels.dispatch.astraParentWindow.enabled = false;
  const modelsFile = join(dir, 'models.json');
  writeFileSync(modelsFile, JSON.stringify(liveModels));
  const prevModels = process.env.LAA_BRIDGE_MODELS_FILE;
  process.env.LAA_BRIDGE_MODELS_FILE = modelsFile;
  t.after(() => { if (prevModels === undefined) delete process.env.LAA_BRIDGE_MODELS_FILE; else process.env.LAA_BRIDGE_MODELS_FILE = prevModels; });
  const startedAt = Date.now();
  const now = () => AFTER_WINDOW + (Date.now() - startedAt);
  writeFileSync(join(dir, 'roster.yaml'), 'roles:\n  - id: cto\n    name: Ada\n    company: { seat: member, work: [implementation], lens: "実現性" }\n  - id: cpo\n    name: Kepler\n    company: { seat: member, work: [normal_parent], lens: "順番" }\n');
  writeFileSync(join(dir, 'flow.json'), JSON.stringify({ retryMs: 0, staff: { rosterFile: join(dir, 'roster.yaml'), hermesBin: process.execPath } }));
  const projects = createProjectStore({ file: join(dir, 'projects.json'), now });
  const iso = new Date().toISOString();
  projects.mutate((all) => { all[P] = { id: P, name: '案件A', nameSource: 'owner', version: 1, createdAt: iso, updatedAt: iso, requirements: [] }; });
  const sessionStore = createSessionStore({ file: join(dir, 'sessions.json') });
  const adapter = delegation(now);
  const decisionStore = createDecisionStore({ dir, now });
  const decisions = createDecisionService({ store: decisionStore, sessionStore, notify: null, now });
  const replies = new Map();
  let flow = null;
  const service = createSessionService({ sessionStore, adapter, decisions, notify: async () => ({ delivered: false }), now, observationTtlMs: 0,
    history: async (agentId) => ({ items: replies.get(agentId) ?? [] }),
    onTransition: (transition) => flow?.onTransition(transition),
    findProject: (id) => projects.get(id), activeProjectIds: () => new Set([P]),
    moveProject: (input) => assignSessionProject({ projects, sessionStore, ...input }) });
  const oneshots = [];
  const reports = [];
  const flowConfig = loadFlowConfig({ file: join(dir, 'flow.json'), now: AFTER_WINDOW });
  const flowRunners = createRunners({ config: () => flowConfig, now: () => AFTER_WINDOW,
    sessions: {
      createSession: (input) => service.createSession({ ...input, flow: true }),
      conversation: (id, page) => service.conversation(id, page),
      observe: (id, opts) => service.observe(id, opts),
      sendMessage: (input) => service.sendMessage(input),
      stopSession: (id) => service.stopSession(id),
      updateSession: (input) => service.updateSession(input),
    },
    attach: (input) => assignSessionProject({ projects, sessionStore, ...input }),
    oneshot: async (input) => { oneshots.push(input); return { state: 'done', text: STAFF, reason: null, ms: 4 }; } });
  flow = createMonetFlow({ dir, now, projects, sessionStore, sessions: () => service, decisionStore, decisions,
    options: { config: flowConfig, runners: flowRunners },
    reporter: async ({ caller, projectId, requestId }) => { if (caller !== MONET) return { sent: false, reason: 'caller_unauthorized' }; reports.push(`${projectId}:${requestId}`); return { sent: true }; } });
  const { pipeline } = flow;
  const settle = async () => { await pipeline.idle(); await pipeline.tick(); await pipeline.idle(); };

  const started = await pipeline.start({ projectId: P, requestId: 'r1', title: 'Work一覧に件数を出す', details: '一覧の見出しに件数を出す', size: 'S', repo: '/Users/laa/dev/hermes-conduit' });
  await settle(); await settle(); await settle();

  // Staff: one hermes one-shot per chosen role, on that role's own profile.
  assert.deepEqual(oneshots.map((call) => call.profile), ['laa-cto', 'laa-cpo']);
  // timeoutMs 0 = no wall-clock cap on staff one-shots (owner directive 2026-12-19: no investigation caps).
  assert.ok(oneshots[0].prompt.includes('Work一覧に件数を出す') && oneshots[0].timeoutMs >= 0);
  let current = flow.flows.get(started.flow.id);
  assert.deepEqual(current.staff.map((row) => [row.state, row.scope]), [['done', '一覧の見出しだけ'], ['done', '一覧の見出しだけ']]);
  assert.equal(current.state, 'verifying', JSON.stringify(current.failure));

  // The session: created once by the real service, in the project, linked to the requirement, with the brief as its first instruction.
  const creates = adapter.calls.filter((call) => call.op === 'create');
  assert.equal(creates.length, 1);
  // A small flow skips the adviser and is light by definition: the seat gate starts it on Hydrogen High (Opus retired).
  assert.equal(creates[0].profile, 'neon-high');
  const pkg = current.packages[0];
  const row = sessionStore.get(pkg.sessionId);
  assert.equal(row.projectId, P);
  assert.match(row.name, /^実装｜/);
  const [requirement] = projectRequirements(projects.get(P));
  assert.deepEqual(requirement.sessionIds, [pkg.sessionId]);
  const sent = JSON.stringify(creates[0].task);
  for (const part of ['/Users/laa/dev/hermes-conduit', 'DONE CONDITION', '見出しに件数が出る', 'RESULT / REQUEST / CHANGED / VERIFIED / RESIDUAL / NEEDS_OWNER / MEMORY']) assert.ok(sent.includes(part), part);
  await settle(); await settle();
  assert.equal(adapter.calls.filter((call) => call.op === 'create').length, 1);

  // The turn ends; the row is refreshed by a read, and the flow picks the return up from the stored row.
  const delegateRequest = creates[0].requestId;
  replies.set(row.delegate.sessionId, [{ id: 'm1', type: 'assistant_message', role: 'assistant', text: `実装しました。\n${SLIP}` }]);
  adapter.idle(delegateRequest);
  await service.getSession(pkg.sessionId);
  assert.equal(sessionStore.get(pkg.sessionId).phase, 'awaiting_review');
  await settle();
  let { events } = await pipeline.claim({ caller: MONET });
  assert.equal(events.length, 1);
  assert.equal(events[0].packet.claimedResult, 'done');
  assert.ok(events[0].packet.lastMessage.includes('CHANGED: bridge/src/x.mjs'));

  // Rework goes to the same conversation through the service.
  await pipeline.applyVerdict(events[0].id, { verdict: 'rework', note: '試験の結果がない', followup: 'Run node --test and paste the summary line.' }, { caller: MONET });
  const message = adapter.calls.find((call) => call.op === 'send');
  assert.deepEqual([message.requestId, message.text.includes('Run node --test and paste the summary line.')], [delegateRequest, true]);
  await settle(); await settle();
  assert.deepEqual((await pipeline.claim({ caller: MONET })).events, []);

  adapter.idle(delegateRequest);
  await service.getSession(pkg.sessionId);
  await settle();
  ({ events } = await pipeline.claim({ caller: MONET }));
  assert.equal(events.length, 1);
  assert.equal(events[0].packet.package.rework, 1);
  const out = await pipeline.applyVerdict(events[0].id, { verdict: 'verified', note: '試験の結果を確認', acceptance: events[0].packet.acceptance.map((item) => ({ id: item.id, status: 'passed' })) }, { caller: MONET });
  assert.equal(out.requirement, 'completed');
  assert.equal(flow.flows.get(started.flow.id).state, 'reported');
  assert.deepEqual(reports, [`${P}:r1`]);
});

test('private staffing overrides CSO and configured non-gate models before Hermes sees the prompt', async () => {
  const seen = [];
  const runners = createRunners({ config: () => ({ staff: { hermesBin: process.execPath } }), sessions: {},
    models: () => ({ employees: { profiles: { 'laa-cio': { profile: 'manual' } } }, profiles: { manual: { gate: false } } }),
    oneshot: async (call) => { seen.push(call); return { state: 'done', text: STAFF }; } });
  for (const profile of ['laa-cso', 'laa-cio', 'laa-cto']) await runners.runStaff({ member: { profile }, prompt: 'private fixture' });
  const safe = ['--provider', 'laa-agy', '-m', 'gemini-4-neon', '--reasoning', 'high'];
  assert.deepEqual(seen.map((call) => call.modelArgs), [safe, safe, undefined]);
});

test('the staff one-shot runs hermes with the profile and the prompt, bounds the wait and the output, and never throws', async () => {
  const script = (code) => ['-e', code];
  const run = (code, extra = {}) => runHermesOneshot({ bin: process.execPath, profile: 'laa-cto', prompt: 'P', timeoutMs: 5000,
    spawnImpl: (bin, args, options) => { seen.push(args); return spawnNode(bin, script(code), options); }, ...extra });
  const seen = [];
  const envs = [];
  const runWithEnv = (code, extra = {}) => runHermesOneshot({ bin: process.execPath, profile: 'laa-cto', prompt: 'P', timeoutMs: 5000,
    spawnImpl: (bin, args, options) => { seen.push(args); envs.push(options.env); return spawnNode(bin, script(code), options); }, ...extra });
  const { spawn: spawnNode } = await import('node:child_process');
  const ok = await run('process.stdout.write("POSITION: ok")');
  assert.deepEqual([ok.state, ok.text], ['done', 'POSITION: ok']);
  assert.deepEqual(seen[0], ['-p', 'laa-cto', '-z', 'P']);
  // Under launchd the staff one-shot still needs the user-level tool directories on PATH.
  const okEnv = await runWithEnv('process.stdout.write("POSITION: ok")', { env: { HOME: '/tmp', PATH: '/usr/bin:/bin' } });
  assert.equal(okEnv.state, 'done');
  assert.deepEqual(envs.at(-1).PATH.split(':'), ['/Users/laa/.local/bin', '/opt/homebrew/bin', '/usr/bin', '/bin']);
  const keptEnv = await runWithEnv('process.stdout.write("POSITION: ok")', { env: { HOME: '/tmp', PATH: '/opt/homebrew/bin:/custom/bin' } });
  assert.equal(keptEnv.state, 'done');
  assert.deepEqual(envs.at(-1).PATH.split(':'), ['/Users/laa/.local/bin', '/opt/homebrew/bin', '/custom/bin']);
  assert.deepEqual((await run('process.exit(3)')).state, 'absent');
  assert.deepEqual((await run('')).reason, 'empty_reply');
  const slow = await run('setTimeout(() => {}, 60000)', { timeoutMs: 200 });
  assert.deepEqual([slow.state, slow.reason], ['timeout', 'timeout']);
  const big = await run('process.stdout.write("x".repeat(200000)); setTimeout(() => {}, 60000)', { outputLimitBytes: 1000 });
  assert.deepEqual([big.state, big.reason], ['done', 'output_truncated']);
  assert.equal((await runHermesOneshot({ bin: '/nonexistent/hermes', profile: 'laa-cto', prompt: 'P', timeoutMs: 100 })).reason, 'hermes_missing');
});

test('internal flow can resolve unlisted neon-high but not neon-medium or manual profiles; HTTP cannot assert flow', async (t) => {
  const prevOverride = process.env.LAA_GEMINI_API_OVERRIDE;
  process.env.LAA_GEMINI_API_OVERRIDE = '0';
  t.after(() => {
    if (prevOverride === undefined) delete process.env.LAA_GEMINI_API_OVERRIDE;
    else process.env.LAA_GEMINI_API_OVERRIDE = prevOverride;
  });
  const { startBridge } = await import('./helpers.mjs');
  const { sessionOptionsReader } = await import('../src/sessions/options.mjs');
  const dir = mkdtempSync(join(tmpdir(), 'flow-internal-profile-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const modelsFile = join(dir, 'models.json');
  writeFileSync(modelsFile, JSON.stringify({
    models: {
      'claude-opus-5-5': { label: 'Claude Opus 5.5', modelId: 'claude-opus-5-5' },
      'gemini-4-neon': { label: 'Gemini 4 Neon', modelId: 'gemini-4-neon' },
    },
    profiles: {
      'opus-medium': { model: 'claude-opus-5-5', harness: 'claude', effort: 'medium' },
      'neon-high': { model: 'gemini-4-neon', harness: 'antigravity', effort: 'high' },
      'neon-medium': { model: 'gemini-4-neon', harness: 'antigravity', effort: 'medium' },
      'neon-manual': { model: 'gemini-4-neon', harness: 'antigravity', effort: 'xhigh', manual: true },
    },
    picker: {
      defaultProfile: 'opus-medium',
      harnesses: [
        { id: 'claude', name: 'Claude Code', order: 10 },
        { id: 'antigravity', name: 'Antigravity', order: 20 },
      ],
      models: [
        { harnessId: 'claude', model: 'claude-opus-5-5', profiles: ['opus-medium'], defaultEffort: 'medium', surfaces: ['session'] },
      ],
    },
  }));
  const choices = sessionOptionsReader({ file: modelsFile });
  const adapter = delegation();
  const bridge = await startBridge({ sessions: { adapter, choices } });
  t.after(() => bridge.close());
  const token = await bridge.token();

  // External HTTP POST /v1/sessions ignores body.flow and rejects unlisted neon-medium.
  const ext = await bridge.request('/v1/sessions', {
    method: 'POST', token, key: 'k-ext-neon',
    body: { requestId: 'req-ext-neon', profile: 'neon-medium', prompt: 'test', flow: true },
  });
  assert.equal(ext.status, 400);
  assert.equal(ext.body.error.code, 'model_choice_invalid');

  // Internal flow: true path (and createMonetFlow wiring) resolves neon-high through retainedProfile,
  // while manual/unknown remain rejected, and flow runner send uses delivery: 'now'.
  const sessions = createSessionService({
    sessionStore: createSessionStore({ file: join(dir, 'sessions.json') }),
    adapter,
    choices,
    findWorkspace: async () => null,
    notify: async () => {},
  });
  t.after(() => sessions.close());
  const created = await sessions.createSession({
    deviceId: 'requirement-flow',
    flow: true,
    body: { requestId: 'req-flow-neon', profile: 'neon-high', prompt: 'flow prompt', mode: 'bypass' },
  });
  assert.equal(created.created, true);
  assert.equal(created.session.profile, 'neon-high');
  await assert.rejects(sessions.createSession({ deviceId: 'requirement-flow', flow: true,
    body: { requestId: 'req-flow-medium', profile: 'neon-medium', prompt: 'x' } }), { code: 'model_choice_invalid' });
  await assert.rejects(
    sessions.createSession({ deviceId: 'requirement-flow', flow: true, body: { requestId: 'req-flow-manual', profile: 'neon-manual', prompt: 'x' } }),
    { status: 400, code: 'model_choice_invalid' },
  );
  await assert.rejects(
    sessions.createSession({ deviceId: 'requirement-flow', flow: true, body: { requestId: 'req-flow-unknown', profile: 'missing-prof', prompt: 'x' } }),
    { status: 400, code: 'model_choice_invalid' },
  );
  const { createRunners } = await import('../src/flow/runners.mjs');
  const seenCreates = [];
  const seenSends = [];
  const projects = createProjectStore({ file: join(dir, 'projects.json'), now: () => Date.now() });
  const iso = new Date().toISOString();
  projects.mutate((all) => { all[P] = { id: P, name: '案件A', nameSource: 'owner', version: 1, createdAt: iso, updatedAt: iso, requirements: [] }; });
  writeFileSync(join(dir, 'roster.yaml'), 'roles:\n  - id: cto\n    name: Ada\n    company: { seat: member, work: [implementation], lens: "実現性" }\n');
  const flowSessions = createSessionStore({ file: join(dir, 'flow-sessions.json') });
  const flowService = createSessionService({
    sessionStore: flowSessions,
    adapter,
    choices,
    findProject: (id) => projects.get(id),
    activeProjectIds: () => new Set([P]),
    moveProject: (input) => assignSessionProject({ projects, sessionStore: flowSessions, ...input }),
    findWorkspace: async () => null,
    notify: async () => {},
  });
  t.after(() => flowService.close());
  const flowConfig = {
    advisorProfiles: [{ profile: 'opus-medium', enabled: true, reason: null }],
    advisorWhen: { minSize: 'L', risk: [] },
    implementation: { defaultProfile: 'neon-high', allowedProfiles: ['neon-high'] },
    session: { mode: 'bypass' },
    staff: { max: 2, min: 1, timeoutMs: 5000, outputLimitBytes: 1024, hermesBin: null, toolsets: null, rosterFile: join(dir, 'roster.yaml') },
    maxRunningPackages: 1, maxRework: 1, tickMs: 5000, retryMs: 0,
    inbox: { leaseMs: 60000, maxAttempts: 3, verifyOrigins: [], offerOpenDecisions: false },
    verifier: {},
  };
  const flowRunners = createRunners({ config: () => flowConfig, now: () => AFTER_WINDOW,
    sessions: {
      createSession: async (input) => {
        const withFlow = { ...input, flow: true };
        seenCreates.push(withFlow);
        return flowService.createSession(withFlow);
      },
      conversation: (id, page) => flowService.conversation(id, page),
      sendMessage: (input) => { seenSends.push(input); return flowService.sendMessage(input); },
      stopSession: (id) => flowService.stopSession(id),
    },
    oneshot: async () => ({ state: 'done', text: STAFF, reason: null, ms: 4 }) });
  const flow = createMonetFlow({
    dir,
    now: () => AFTER_WINDOW,
    projects,
    sessionStore: flowSessions,
    sessions: () => ({
      createSession: async (input) => {
        seenCreates.push(input);
        return flowService.createSession(input);
      },
      conversation: (id, page) => flowService.conversation(id, page),
      sendMessage: (input) => { seenSends.push(input); return flowService.sendMessage(input); },
      stopSession: (id) => flowService.stopSession(id),
    }),
    decisionStore: createDecisionStore({ dir, now: () => AFTER_WINDOW }),
    decisions: { hasOpen: () => false },
    options: { config: flowConfig, runners: flowRunners },
  });
  await flow.pipeline.start({ projectId: P, requestId: 'req-wire-1', title: 'Neonフロー', details: '詳細', size: 'S', repo: '/Users/laa/dev/hermes-conduit', dryStaff: true });
  for (let i = 0; i < 3; i += 1) {
    await flow.pipeline.idle();
    await flow.pipeline.tick();
    await flow.pipeline.idle();
  }
  assert.equal(seenCreates.length, 1);
  assert.equal(seenCreates[0].flow, true);
  assert.equal(seenCreates[0].body.profile, 'neon-high');
  const runner = createRunners({
    config: () => ({ session: { mode: 'bypass' } }),
    sessions: { sendMessage: async (input) => { seenSends.push(input); return { queued: false }; } },
  });
  await runner.send({ sessionId: 'ses_1111111111111111', messageId: 'm-wire', text: 'rework' });
  assert.equal(seenSends[0].body.delivery, 'now');
  assert.equal(seenSends[0].source, 'flow');
});
