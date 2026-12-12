// laa-verify gate (Harness 1-3): a session return on a requirement with runnable
// acceptance checks is verified by code before Monet is woken.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createProjectStore } from '../src/routes/projects.mjs';
import { changeRequirement, projectRequirements } from '../src/routes/project-requirements.mjs';
import { createDecisionStore } from '../src/decisions/store.mjs';
import { createMonetInbox } from '../src/monet/inbox.mjs';
import { loadFlowConfig } from '../src/flow/config.mjs';
import { createFlowPipeline } from '../src/flow/pipeline.mjs';
import { createFlowRequirements } from '../src/flow/requirements.mjs';
import { createFlowStore } from '../src/flow/store.mjs';
import { runChecks } from '../src/verify/laa-verify.mjs';
import { CODE_VERIFIER, createVerifyRunner, gateChecks, gateEnabled, reworkText } from '../src/verify/gate.mjs';

const P = 'prj_aaaaaaaaaaaa';
const S = 'ses_00000000000000a1';
const T0 = Date.parse('2026-12-05T09:00:00.000Z');

function harness(t, { acceptance, gate = 'inline', enabled = true } = {}) {
  const dir = mkdtempSync(join(tmpdir(), 'verify-gate-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const clock = { now: T0 };
  const now = () => clock.now;
  const iso = () => new Date(clock.now).toISOString();
  writeFileSync(join(dir, 'override.json'), JSON.stringify({ retryMs: 0 }));
  const config = () => loadFlowConfig({ file: join(dir, 'override.json') });
  const projects = createProjectStore({ file: join(dir, 'projects.json'), now });
  projects.mutate((all) => { all[P] = { id: P, name: '案件A', nameSource: 'owner', version: 1, createdAt: iso(), updatedAt: iso(), requirements: [] }; });
  const rows = new Map([[S, { id: S, name: '実装', phase: 'running', projectId: P, delegate: { origin: 'laa-bridge', sessionId: 'agent-1' }, attentionTimestamp: null }]]);
  const sessionStore = { get: (id) => (rows.has(id) ? structuredClone(rows.get(id)) : null), all: () => [...rows.values()].map((row) => structuredClone(row)) };
  const decisionStore = createDecisionStore({ dir, now });
  const inbox = createMonetInbox({ dir, now });
  const flows = createFlowStore({ dir, now });
  const requirements = createFlowRequirements({ projects, now });
  const requirement = requirements.add(P, { title: '件数を出す', source: 'ai', status: 'in_progress', acceptance, sessionIds: [S] }, 'bridge');
  const calls = { send: [], wake: [], runs: 0 };
  const runners = { async send(input) { calls.send.push(input); return { queued: false }; }, async lastReply() { return ''; } };
  const verifyGate = gate === 'inline'
    ? { enabled: () => enabled, run: async ({ checks, sessionId, requirementId, projectId }) => {
      calls.runs += 1;
      const evidence = runChecks(checks, { cwd: dir, sessionId, requirementId, projectId });
      return { evidence, path: join(dir, `${evidence.contentHash}.json`) };
    } }
    : gate;
  const pipeline = createFlowPipeline({ flows, inbox, requirements, projects, sessionStore, decisionStore, runners, config, verifyGate,
    onMonetEvent: (event) => calls.wake.push(event), now });
  const returns = ({ resume = true } = {}) => {
    clock.now += 1000;
    const row = rows.get(S);
    Object.assign(row, { phase: 'awaiting_review', attentionTimestamp: iso() });
    const event = pipeline.onTransition({ previous: 'running', current: structuredClone(row) });
    if (resume) row.phase = 'running';
    return event;
  };
  return { dir, clock, inbox, calls, pipeline, returns, requirement, read: () => projectRequirements(projects.get(P))[0] };
}

test('all mechanical checks pass: requirement completed by code, no Monet turn, no message', async (t) => {
  const h = harness(t, { acceptance: [{ id: 'a1', text: 'テストが通る', check: 'true' }, { id: 'a2', text: 'ファイルがある', check: 'test -d /' }] });
  const event = h.returns({ resume: false });
  assert.equal(h.inbox.get(event.id).handler, 'verify');
  await h.pipeline.idle();
  const after = h.inbox.get(event.id);
  assert.equal(after.state, 'acked');
  assert.equal(after.verdict.verdict, 'verified');
  assert.equal(after.verdict.by, CODE_VERIFIER);
  assert.equal(after.packet.verification.verdict, 'passed');
  const req = h.read();
  assert.equal(req.status, 'completed');
  assert.equal(req.verifiedBy, CODE_VERIFIER);
  assert.deepEqual(req.acceptance.map((item) => item.status), ['passed', 'passed']);
  assert.deepEqual(h.calls.send, []);
  assert.deepEqual(h.calls.wake, [{ id: event.id, kind: 'review.ready' }]);
});

test('no review wake if the worker resumed during verification', async (t) => {
  const h = harness(t, { acceptance: [{ id: 'a1', text: 'OK', check: 'exit 0' }] });
  const event = h.returns();
  await h.pipeline.idle();
  assert.equal(h.inbox.get(event.id).state, 'acked');
  assert.deepEqual(h.calls.wake, []);
});

test('a mechanical failure goes back to the session as rework without waking Monet', async (t) => {
  const h = harness(t, { acceptance: [{ id: 'a1', text: 'テストが通る', check: 'echo broken-test >&2; exit 3' }] });
  const event = h.returns();
  await h.pipeline.idle();
  const after = h.inbox.get(event.id);
  assert.equal(after.state, 'acked');
  assert.equal(after.verdict.verdict, 'rework');
  assert.equal(after.verdict.by, CODE_VERIFIER);
  assert.equal(h.calls.send.length, 1);
  assert.equal(h.calls.send[0].sessionId, S);
  assert.match(h.calls.send[0].text, /a1 \[command\] failed exit=3/);
  assert.match(h.calls.send[0].text, /broken-test/);
  const req = h.read();
  assert.notEqual(req.status, 'completed');
  assert.equal(req.acceptance[0].status, 'failed');
  assert.deepEqual(h.calls.wake, []);
});

test('after two code reworks in a row the third failure is Monet’s to decide', async (t) => {
  const h = harness(t, { acceptance: [{ id: 'a1', text: 'テストが通る', check: 'exit 1' }] });
  for (let i = 0; i < 2; i += 1) { h.returns(); await h.pipeline.idle(); }
  assert.equal(h.calls.send.length, 2);
  const third = h.returns();
  await h.pipeline.idle();
  const after = h.inbox.get(third.id);
  assert.equal(after.state, 'new');
  assert.equal(after.handler, 'monet');
  assert.equal(after.packet.verification.state, 'rework_limit');
  assert.equal(h.calls.send.length, 2);
  assert.equal(h.calls.wake.length, 1);
});

test('a person-only item leaves the event to Monet with the evidence attached', async (t) => {
  const h = harness(t, { acceptance: [{ id: 'a1', text: 'テストが通る', check: 'true' }, { id: 'a2', text: '見た目が整っている' }] });
  const event = h.returns();
  await h.pipeline.idle();
  const after = h.inbox.get(event.id);
  assert.equal(after.state, 'new');
  assert.equal(after.handler, 'monet');
  assert.equal(after.packet.verification.state, 'needs_human');
  assert.deepEqual(after.packet.verification.deferred, ['a2']);
  assert.equal(h.read().acceptance[0].status, 'passed');
  assert.notEqual(h.read().status, 'completed');
  assert.equal(h.calls.wake.length, 1);
  assert.deepEqual(h.calls.send, []);
});

test('no runnable check: the gate stays out of the way', async (t) => {
  const h = harness(t, { acceptance: [{ id: 'a1', text: '見た目が整っている' }] });
  const event = h.returns();
  assert.equal(h.inbox.get(event.id).handler, 'monet');
  assert.equal(h.calls.runs, 0);
  assert.equal(h.calls.wake.length, 1);
});

test('switched off: Monet gets the return as before', async (t) => {
  const h = harness(t, { acceptance: [{ id: 'a1', text: 'テストが通る', check: 'true' }], enabled: false });
  const event = h.returns();
  assert.equal(h.inbox.get(event.id).handler, 'monet');
  assert.equal(h.calls.runs, 0);
});

test('a runner failure hands the event back to Monet with the reason', async (t) => {
  const h = harness(t, { acceptance: [{ id: 'a1', text: 'テストが通る', check: 'true' }],
    gate: { enabled: () => true, run: async () => { throw new Error('spawn ENOENT'); } } });
  const event = h.returns();
  await h.pipeline.idle();
  const after = h.inbox.get(event.id);
  assert.equal(after.handler, 'monet');
  assert.equal(after.packet.verification.state, 'error');
  assert.match(after.packet.verification.error, /ENOENT/);
  assert.equal(h.calls.wake.length, 1);
});

test('a gate run lost to a restart is given back to Monet after the timeout', async (t) => {
  let release;
  const h = harness(t, { acceptance: [{ id: 'a1', text: 'テストが通る', check: 'true' }],
    gate: { enabled: () => true, run: () => new Promise((resolve) => { release = resolve; }) } });
  const event = h.returns();
  h.clock.now += 46 * 60_000;
  await h.pipeline.tick();
  const after = h.inbox.get(event.id);
  assert.equal(after.handler, 'monet');
  assert.equal(after.packet.verification.state, 'interrupted');
  release({ evidence: runChecks([{ id: 'a1', type: 'command', run: 'true' }], { cwd: h.dir }), path: '/dev/null' });
  await h.pipeline.idle();
  assert.equal(h.inbox.get(event.id).state, 'new', 'a late result does not overrule Monet');
});

test('only Bridge code may record code:laa-verify as the verifier', () => {
  const project = { id: P, requirements: [{ id: 'req_aaaaaaaaaaaa', title: 't', details: null, source: 'owner', status: 'in_progress', sessionIds: [], acceptance: [], createdAt: '2026-12-01T00:00:00.000Z', updatedAt: '2026-12-01T00:00:00.000Z' }] };
  const body = { status: 'completed', verifiedBy: CODE_VERIFIER, note: '機械検証で合格' };
  for (const author of ['agent', 'owner', 'monet']) {
    assert.throws(() => changeRequirement(structuredClone(project), { action: 'update', id: 'req_aaaaaaaaaaaa', body, iso: new Date().toISOString(), belongs: () => true, author }),
      /verifiedBy/, author);
  }
  const ok = structuredClone(project);
  changeRequirement(ok, { action: 'update', id: 'req_aaaaaaaaaaaa', body, iso: new Date().toISOString(), belongs: () => true, author: 'bridge' });
  assert.equal(projectRequirements(ok)[0].verifiedBy, CODE_VERIFIER);
});

test('gateChecks: cwd precedence (verifyCwd > existing options.cwd > home), typed items untouched, completed skipped', (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'verify-gate-cwd-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const filePath = join(dir, 'not-a-dir.txt');
  writeFileSync(filePath, 'x');

  const checks = gateChecks({ status: 'in_progress', acceptance: [{ id: 'a1', check: 'true' }, { id: 'a2', text: 'look' }] }, { home: '/tmp' });
  assert.deepEqual(checks.map((c) => [c.id, c.type, c.cwd]), [['a1', 'command', '/tmp'], ['a2', 'human_visual', '/tmp']]);

  // options.cwd (existing directory) beats home; requirement.verifyCwd beats options.cwd.
  const withCwd = gateChecks({ status: 'in_progress', acceptance: [{ id: 'a1', check: 'true' }] }, { home: '/tmp', cwd: dir });
  assert.equal(withCwd[0].cwd, dir);
  const withVerifyCwd = gateChecks({ status: 'in_progress', verifyCwd: '/var/tmp', acceptance: [{ id: 'a1', check: 'true' }] }, { home: '/tmp', cwd: dir });
  assert.equal(withVerifyCwd[0].cwd, '/var/tmp');

  // Non-existent or non-directory options.cwd falls back to home.
  const missingCwd = gateChecks({ status: 'in_progress', acceptance: [{ id: 'a1', check: 'true' }] }, { home: '/tmp', cwd: join(dir, 'missing') });
  assert.equal(missingCwd[0].cwd, '/tmp');
  const fileCwd = gateChecks({ status: 'in_progress', acceptance: [{ id: 'a1', check: 'true' }] }, { home: '/tmp', cwd: filePath });
  assert.equal(fileCwd[0].cwd, '/tmp');

  // Typed items pass through unchanged (not reclassified even if command is synthetic).
  const typed = gateChecks({
    status: 'in_progress',
    acceptance: [{ id: 't1', type: 'command', run: 'nonexistent_typed_bin_xyz', expectExit: 127 }],
  }, { home: '/tmp', cwd: dir });
  assert.equal(typed.length, 1);
  assert.equal(typed[0].type, 'command');
  assert.equal(typed[0].run, 'nonexistent_typed_bin_xyz');
  assert.equal(typed[0].cwd, dir);

  assert.deepEqual(gateChecks({ status: 'completed', acceptance: [{ id: 'a1', check: 'true' }] }), []);
  assert.deepEqual(gateChecks({ status: 'in_progress', acceptance: [{ id: 'a2', text: 'look' }] }), []);
  assert.deepEqual(gateChecks({ status: 'in_progress', withdrawnAt: '2026-12-01', acceptance: [{ id: 'a1', check: 'true' }] }), []);
});

test('gateEnabled reads the mode file (default on)', (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'verify-gate-mode-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  assert.equal(gateEnabled(dir), true);
  writeFileSync(join(dir, 'verify-gate.mode'), 'off\n');
  assert.equal(gateEnabled(dir), false);
});

test('the real CLI runner writes sealed evidence under the state dir', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'verify-gate-cli-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const run = createVerifyRunner({ stateDir: dir, env: { PATH: process.env.PATH, HOME: dir } });
  const { evidence, path } = await run({ checks: [{ id: 'a1', type: 'command', run: 'true', cwd: dir }, { id: 'a2', type: 'command', run: 'exit 4', cwd: dir }],
    sessionId: S, requirementId: 'req_aaaaaaaaaaaa', projectId: P });
  assert.equal(evidence.verdict, 'rework');
  assert.equal(evidence.verifiedBy, CODE_VERIFIER);
  assert.ok(path.startsWith(join(dir, 'evidence', S)));
  assert.ok(existsSync(path));
  assert.equal(JSON.parse(readFileSync(path, 'utf8')).contentHash, evidence.contentHash);
  assert.match(reworkText(evidence), /a2 \[command\] failed exit=4/);
});

test('checks run without credentials, PATH order includes HOME/.local/bin, and rework text marks 126/127 and redacts secrets', async (t) => {
  const { minimalEnv, redact } = await import('../src/verify/gate.mjs');
  const env = minimalEnv({ PATH: '/custom/bin:/usr/bin:/bin', HOME: '/Users/x', LAA_BRIDGE_MONET_TOKEN: 'secret', OP_SERVICE_ACCOUNT_TOKEN: 'ops_x', ANTHROPIC_API_KEY: 'k' });
  assert.deepEqual(Object.keys(env).sort(), ['HOME', 'LAA_VERIFY_GATE', 'PATH']);
  assert.deepEqual(env.PATH.split(':'), [
    '/Users/x/.local/bin',
    '/custom/bin',
    '/opt/homebrew/bin',
    '/usr/local/bin',
    '/usr/bin',
    '/bin',
    '/usr/sbin',
    '/sbin',
  ]);
  // Without HOME set, no bogus ~/.local/bin is prepended, and Homebrew stays ahead of /usr/bin.
  const noHomeEnv = minimalEnv({ PATH: '/usr/bin:/bin' });
  assert.deepEqual(noHomeEnv.PATH.split(':'), [
    '/opt/homebrew/bin',
    '/usr/local/bin',
    '/usr/bin',
    '/bin',
    '/usr/sbin',
    '/sbin',
  ]);
  assert.equal(redact('token sk-abcdefghijklmnop1234 and Bearer abcdefghijklmnopqrstu ok'), 'token [redacted] and [redacted] ok');

  // reworkText marks exit 126 and 127 lines as harness-unrunnable.
  const msg = reworkText({
    contentHash: 'abc123',
    checks: [
      { id: 'a1', type: 'command', status: 'failed', exitCode: 127, text: 'missing cli', output: 'not found' },
      { id: 'a2', type: 'command', status: 'failed', exitCode: 126, text: 'not exec', output: 'Permission denied' },
      { id: 'a3', type: 'command', status: 'failed', exitCode: 1, text: 'normal fail', output: 'mismatch' },
    ],
  });
  assert.match(msg, /a1 \[command\] failed exit=127 — the harness could not run this command \(not found \/ not executable\)/);
  assert.match(msg, /a2 \[command\] failed exit=126 — the harness could not run this command \(not found \/ not executable\)/);
  assert.doesNotMatch(msg, /a3 \[command\] failed exit=1 — the harness could not run/);

  const dir = mkdtempSync(join(tmpdir(), 'verify-gate-env-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  process.env.LAA_FAKE_SECRET_FOR_TEST = 'leak';
  t.after(() => { delete process.env.LAA_FAKE_SECRET_FOR_TEST; });
  const run = createVerifyRunner({ stateDir: dir });
  const { evidence } = await run({ checks: [{ id: 'a1', type: 'command', run: 'test -z "$LAA_FAKE_SECRET_FOR_TEST"', cwd: dir }], sessionId: S, requirementId: 'req_aaaaaaaaaaaa', projectId: P });
  assert.equal(evidence.verdict, 'passed');
});
