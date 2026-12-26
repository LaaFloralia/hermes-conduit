import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, writeFileSync, chmodSync, existsSync } from 'node:fs';
import { tmpdir, homedir } from 'node:os';
import { join } from 'node:path';
import { checkQuotaGate, quotaBlockKind, quotaBlockedError } from '../src/sessions/quota-gate.mjs';
import { delegationError } from '../src/sessions/adapter.mjs';
import { createSessionService } from '../src/sessions/service.mjs';
import { createSessionStore } from '../src/sessions/store.mjs';

function makeFakeGate(dir, payload, exitCode = 0) {
  const p = join(dir, 'fake-quota-gate.mjs');
  writeFileSync(p, `#!/usr/bin/env node\nconsole.log(${JSON.stringify(JSON.stringify(payload))});\nprocess.exit(${exitCode});\n`);
  chmodSync(p, 0o755);
  return p;
}

function makeService({ dir, quotaGate }) {
  const sessionStore = createSessionStore({ file: join(dir, 'sessions.json') });
  const calls = [];
  const adapter = {
    origin: 'laa-bridge',
    async create(req) {
      calls.push(req);
      return { sessionId: `work-${calls.length}`, requested: { profile: req.profile } };
    },
    async status() { return { phase: 'running' }; },
  };
  const profiles = [
    { id: 'agy-opus-high', provider: 'antigravity', model: 'claude-opus-5-5', effort: 'high', available: true },
    { id: 'hydrogen-high', provider: 'antigravity', model: 'gemini-4-hydrogen', effort: 'high', available: true },
    { id: 'agy-opus-medium', provider: 'antigravity', model: 'claude-opus-5-5', effort: 'medium', available: true },
    { id: 'opus-medium', provider: 'claude', model: 'claude-opus-5-5', effort: 'medium', available: true },
    { id: 'opus-high', provider: 'claude', model: 'claude-opus-5-5', effort: 'high', available: true },
    { id: 'pi-api-hydrogen-high', provider: 'pi-gemini-api', model: 'gemini-4-hydrogen', effort: 'high', available: true },
    { id: 'neon-high', provider: 'antigravity', model: 'gemini-4-neon', effort: 'high', available: true },
    { id: 'pi-neon-high', provider: 'pi-google', model: 'gemini-4-neon', effort: 'high', available: true },
    { id: 'pi-api-neon-high', provider: 'pi-gemini-api', model: 'gemini-4-neon', effort: 'high', available: true },
    { id: 'deepseek-flash-high', provider: 'dsh', model: 'deepseek-v4.1-flash', effort: 'high', available: true },
  ];
  const choices = () => ({ defaultProfile: 'neon-high', profiles, switchProfiles: profiles });
  choices.registry = () => ({ availability: { piGoogle: { enabled: true } }, dispatch: { googleRoute: { parent: 'pi-google', mandatoryAllRoutes: true } } });
  const service = createSessionService({
    sessionStore,
    adapter,
    choices,
    findWorkspace: async () => ({ path: dir }),
    quotaGate,
    log: () => {},
  });
  return { service, sessionStore, calls };
}

test('checkQuotaGate parses allow, substitute, and block responses from laa.quota-gate.v1', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'bridge-qg-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));

  const allowBin = makeFakeGate(dir, {
    schema: 'laa.quota-gate.v1',
    decision: 'allow',
    requested: { profile: 'hydrogen-high', provider: 'antigravity', model: 'gemini-4-hydrogen', effort: 'high' },
    resolved: { profile: 'hydrogen-high', provider: 'antigravity', model: 'gemini-4-hydrogen', effort: 'high' },
    reason: 'open',
    detail: 'quota open',
    resetsAt: null,
  });
  const allowRes = await checkQuotaGate({ profile: 'hydrogen-high', bin: allowBin });
  assert.equal(allowRes.decision, 'allow');
  assert.equal(allowRes.profile, 'hydrogen-high');

  const subBin = makeFakeGate(dir, {
    schema: 'laa.quota-gate.v1',
    decision: 'substitute',
    requested: { profile: 'agy-opus-high', provider: 'antigravity', model: 'claude-opus-5-5', effort: 'high' },
    resolved: { profile: 'hydrogen-high', provider: 'antigravity', model: 'gemini-4-hydrogen', effort: 'high' },
    reason: '3p_exhausted',
    detail: '3p weekly exhausted',
    resetsAt: '2026-12-06T00:04:42Z',
  });
  const subRes = await checkQuotaGate({ profile: 'agy-opus-high', bin: subBin });
  assert.equal(subRes.decision, 'substitute');
  assert.equal(subRes.profile, 'hydrogen-high');
  assert.equal(subRes.substitution.requestedProfile, 'agy-opus-high');
  assert.equal(subRes.substitution.resolvedProfile, 'hydrogen-high');
  assert.equal(subRes.substitution.resetsAt, '2026-12-06T00:04:42Z');

  const blockBin = makeFakeGate(dir, {
    schema: 'laa.quota-gate.v1',
    decision: 'block',
    requested: { profile: 'opus-high', provider: 'claude', model: 'claude-opus-5-5', effort: 'high' },
    resolved: null,
    reason: 'claude_hold',
    detail: 'Claude held until 2026-12-02 18:00 JST',
    resetsAt: '2026-12-02T09:00:00Z',
  }, 2);
  const blockRes = await checkQuotaGate({ profile: 'opus-high', bin: blockBin });
  assert.equal(blockRes.decision, 'block');
  assert.equal(blockRes.reason, 'claude_hold');
  const err = quotaBlockedError(blockRes);
  assert.equal(err.status, 409);
  assert.equal(err.code, 'quota_exhausted');
});

test('bad JSON, unexpected schema/verdict, a missing gate, and timeout all fail closed', async () => {
  const schema = 'laa.quota-gate.v1';
  for (const [error, stdout, reason] of [
    [null, 'not JSON', 'invalid_json'], [null, '{}', 'unexpected_schema'],
    [null, JSON.stringify({ schema, decision: 'whatever' }), 'invalid_verdict'],
    [{ code: 'ENOENT' }, '', 'gate_unavailable'], [{ killed: true, signal: 'SIGKILL' }, '', 'timeout_or_error'],
  ]) {
    const result = await checkQuotaGate({ profile: 'opus-high', execFileImpl(_bin, _args, opts, callback) {
      assert.ok(opts.timeout > 15_000);
      setImmediate(() => callback(error, stdout));
    } });
    assert.deepEqual([result.decision, result.reason], ['block', reason]);
  }
});

// Answers the queued verdicts in order and counts the calls.
function scriptedGate(...answers) {
  const calls = [];
  return { calls, execFileImpl(_bin, args, opts, callback) {
    calls.push({ args, timeout: opts.timeout });
    const answer = answers[Math.min(calls.length, answers.length) - 1];
    setImmediate(() => (answer.error ? callback(answer.error, '')
      : callback(answer.decision === 'block' ? { code: 2 } : null, JSON.stringify({ schema: 'laa.quota-gate.v1', ...answer }))));
  } };
}

test('an unreadable meter or a gate timeout is asked once more, and the second answer counts', async () => {
  const unreadable = (reason) => ({ decision: 'block', reason, detail: 'widget fetch failed' });
  for (const first of [unreadable('claude_unreadable'), unreadable('opencode_go_unreadable'),
    { error: { killed: true, signal: 'SIGKILL' } }, { error: { code: 1 } },
    { ...unreadable('agy_3p_unreadable'), decision: 'substitute', resolved: { profile: 'neon-high' } }]) {
    const gate = scriptedGate(first, { decision: 'allow', reason: 'open' });
    const result = await checkQuotaGate({ profile: 'opus-high', execFileImpl: gate.execFileImpl, retryDelayMs: 1 });
    assert.deepEqual([result.decision, result.profile, result.attempts, result.firstReason],
      ['allow', 'opus-high', 2, first.reason ?? 'timeout_or_error']);
    assert.equal(gate.calls.length, 2);
    assert.deepEqual(gate.calls[1].args, gate.calls[0].args);
  }
  const persistent = scriptedGate(unreadable('claude_unreadable'));
  const blocked = await checkQuotaGate({ profile: 'opus-high', execFileImpl: persistent.execFileImpl, retryDelayMs: 1 });
  assert.deepEqual([blocked.decision, blocked.reason, blocked.attempts, persistent.calls.length], ['block', 'claude_unreadable', 2, 2]);
  const exhausted = scriptedGate(unreadable('claude_unreadable'), { decision: 'block', reason: 'claude_below_reserve', detail: '5h 2% left' });
  const limit = await checkQuotaGate({ profile: 'opus-high', execFileImpl: exhausted.execFileImpl, retryDelayMs: 1 });
  assert.equal(quotaBlockedError(limit).details.kind, 'usage_limit', 'a limit found by the second read is a limit');
});

test('a limit, a rule, a missing gate and a bad answer are asked once; an injected gate is never retried by default', async () => {
  for (const answer of [{ decision: 'block', reason: 'claude_below_reserve' }, { decision: 'block', reason: 'rule_g_violation' },
    { decision: 'whatever' }, { error: { code: 'ENOENT' } }, { decision: 'allow', reason: 'open' }]) {
    const gate = scriptedGate(answer);
    const result = await checkQuotaGate({ profile: 'opus-high', execFileImpl: gate.execFileImpl, retryDelayMs: 1 });
    assert.equal(gate.calls.length, 1, JSON.stringify(answer));
    assert.equal(result.attempts, undefined);
  }
  for (const retryDelayMs of [undefined, null]) {
    const gate = scriptedGate({ decision: 'block', reason: 'claude_unreadable' });
    await checkQuotaGate({ profile: 'opus-high', execFileImpl: gate.execFileImpl, retryDelayMs });
    assert.equal(gate.calls.length, 1);
  }
});

test('a live call retries by itself, within a bounded total time', async (t) => {
  // A real gate process, and an environment that is not a test's.
  const dir = mkdtempSync(join(tmpdir(), 'bridge-qg-live-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const bin = join(dir, 'gate.mjs');
  writeFileSync(bin, `#!${process.execPath}
import { existsSync, writeFileSync } from 'node:fs';
const seen = ${JSON.stringify(join(dir, 'seen'))}, again = existsSync(seen);
writeFileSync(seen, '');
console.log(JSON.stringify({ schema: 'laa.quota-gate.v1', ...(again ? { decision: 'allow', reason: 'open' } : { decision: 'block', reason: 'claude_unreadable' }) }));
process.exit(again ? 0 : 2);
`);
  chmodSync(bin, 0o755);
  const { NODE_TEST_CONTEXT: _test, ...env } = process.env;
  const result = await checkQuotaGate({ profile: 'opus-high', bin, env });
  assert.deepEqual([result.decision, result.attempts, result.firstReason], ['allow', 2, 'claude_unreadable']);

  const slow = scriptedGate({ error: { killed: true, signal: 'SIGKILL' } });
  const delayed = (...args) => { setTimeout(() => slow.execFileImpl(...args), 60); };
  await checkQuotaGate({ profile: 'opus-high', execFileImpl: delayed, retryDelayMs: 1, timeoutMs: 10_030 });
  assert.equal(slow.calls[0].timeout, 10_030);
  assert.ok(slow.calls[1].timeout <= 10_030 && slow.calls[1].timeout > 9_000);
});

test('the refusal names an unread meter, a rule and a real limit apart while its status and code stay', () => {
  const refusal = (verdict) => {
    const error = quotaBlockedError({ decision: 'block', ...verdict });
    assert.deepEqual([error.status, error.code, error.retryable], [409, 'quota_exhausted', true]);
    return error;
  };
  for (const reason of ['claude_unreadable', 'opencode_go_unreadable', 'timeout_or_error', 'gate_unavailable', 'spawn_error', 'invalid_json', 'google_state_unavailable']) {
    const error = refusal({ reason, detail: 'widget fetch failed', attempts: 2, resetsAt: '2026-12-30T00:00:00Z' });
    assert.deepEqual(error.details, { kind: 'probe_unavailable', reason, transient: true, attempts: 2 });
    assert.match(error.message, new RegExp(`could not be checked \\(${reason}\\).*does not mean the quota is used up.*widget fetch failed`));
    assert.equal(error.retryAt, undefined, 'an unread meter must not postpone the retry to a reset date');
  }
  for (const reason of ['rule_g_violation', 'opus_retired', 'claude_contract_ended', 'agy_opus_56_manual_only', 'pi_sign_in_required']) {
    const error = refusal({ reason, detail: 'choose another route' });
    assert.deepEqual(error.details, { kind: 'route_refused', reason, transient: false });
    assert.match(error.message, new RegExp(`${reason}.*choose another route`));
  }
  for (const reason of ['claude_hold', 'claude_hold_active', 'claude_below_reserve', 'chatgpt_sub_held', 'chatgpt_sub_exhausted',
    'agy_gemini_marks_wait', 'pi_google_concurrency_cap', 'opencode_free_cooldown']) {
    const error = refusal({ reason, detail: 'Claude held until 18:00', resetsAt: '2026-12-30T00:00:00Z' });
    assert.deepEqual(error.details, { kind: 'usage_limit', reason, transient: false });
    assert.equal(error.message, 'Claude held until 18:00');
    assert.equal(error.retryAt, '2026-12-30T00:00:00Z');
  }
  assert.equal(quotaBlockKind('carbon_hold_unreadable'), 'probe_unavailable');
  assert.equal(quotaBlockedError().details.kind, 'probe_unavailable', 'no verdict is not evidence of a limit');
});

test('child quota receives the stored provider and Work parent identity', async () => {
  const details = { profile: 'sonnet-high', role: 'coding-child', isChild: true, parentProvider: 'claude', parentAgentId: 'actual-work-parent' };
  const result = await checkQuotaGate({ ...details, execFileImpl(_bin, args, _opts, callback) {
    assert.deepEqual(args, ['check', '--profile', 'sonnet-high', '--role', 'coding-child', '--json', '--child', '--parent-provider', 'claude', '--parent-agent-id', 'actual-work-parent']);
    callback(null, JSON.stringify({ schema: 'laa.quota-gate.v1', decision: 'allow' }));
  } });
  assert.equal(result.decision, 'allow');
  assert.equal((await checkQuotaGate({ ...details, parentAgentId: null, execFileImpl() { assert.fail('invoked'); } })).reason, 'parent_identity_unavailable');
});

test('createSessionService blocks before adapter.create and persists 0 records on quota block', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'bridge-qg-block-'));
  const savedOverride = process.env.LAA_GEMINI_API_OVERRIDE;
  process.env.LAA_GEMINI_API_OVERRIDE = '0';
  t.after(() => {
    if (savedOverride === undefined) delete process.env.LAA_GEMINI_API_OVERRIDE;
    else process.env.LAA_GEMINI_API_OVERRIDE = savedOverride;
    rmSync(dir, { recursive: true, force: true });
  });

  const { service, sessionStore, calls } = makeService({
    dir,
    quotaGate: () => ({ decision: 'block', reason: 'claude_hold', detail: 'held until reset', resetsAt: '2026-12-02T09:00:00Z' }),
  });

  await assert.rejects(
    () => service.createSession({
      deviceId: 'dev-1',
      body: { requestId: 'req-block-1', profile: 'neon-high', prompt: 'hello' },
    }),
    (err) => err.status === 409 && err.code === 'quota_exhausted',
  );
  assert.equal(calls.length, 0);
  assert.equal(sessionStore.all().length, 0);
});

test('createSessionService substitutes profile pre-flight, records quotaSubstitution, and keeps idempotency', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'bridge-qg-sub-'));
  const savedOverride = process.env.LAA_GEMINI_API_OVERRIDE;
  process.env.LAA_GEMINI_API_OVERRIDE = '0';
  t.after(() => {
    if (savedOverride === undefined) delete process.env.LAA_GEMINI_API_OVERRIDE;
    else process.env.LAA_GEMINI_API_OVERRIDE = savedOverride;
    rmSync(dir, { recursive: true, force: true });
  });

  const { service, calls } = makeService({
    dir,
    quotaGate: ({ profile }) => ({
      decision: 'substitute',
      profile: 'pi-neon-high',
      requestedProfile: profile,
      reason: 'google_route_pi_primary',
      detail: 'same Neon seat on Pi Google',
      resetsAt: null,
      substitution: {
        requestedProfile: profile,
        resolvedProfile: 'pi-neon-high',
        provider: 'pi-google',
        model: 'gemini-4-neon',
        effort: 'high',
        reason: 'google_route_pi_primary',
        detail: 'same Neon seat on Pi Google',
        resetsAt: null,
      },
    }),
  });

  const first = await service.createSession({
    deviceId: 'dev-1',
    body: { requestId: 'req-sub-1', profile: 'neon-high', prompt: 'do work' },
  });
  assert.equal(first.created, true);
  assert.equal(first.session.profile, 'pi-neon-high');
  assert.equal(first.session.quotaSubstitution.requestedProfile, 'neon-high');
  assert.equal(first.session.quotaSubstitution.resolvedProfile, 'pi-neon-high');
  assert.equal(calls.length, 1);
  assert.equal(calls[0].profile, 'pi-neon-high');

  // Idempotent retry with the same requestId and original requested profile succeeds.
  const retry = await service.createSession({
    deviceId: 'dev-1',
    body: { requestId: 'req-sub-1', profile: 'neon-high', prompt: 'do work' },
  });
  assert.equal(retry.created, false);
  assert.equal(retry.session.id, first.session.id);
  assert.equal(calls.length, 1);
});

test('agy-opus cascade: AGY 3p closed substitutes Claude subscription Opus at matching effort (owner 2026-12-04)', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'bridge-qg-opus-'));
  const savedOverride = process.env.LAA_GEMINI_API_OVERRIDE;
  process.env.LAA_GEMINI_API_OVERRIDE = '0';
  t.after(() => {
    if (savedOverride === undefined) delete process.env.LAA_GEMINI_API_OVERRIDE;
    else process.env.LAA_GEMINI_API_OVERRIDE = savedOverride;
    rmSync(dir, { recursive: true, force: true });
  });
  const verdict = (profile, resolved) => ({
    schema: 'laa.quota-gate.v1', decision: 'substitute',
    requested: { profile, provider: 'antigravity', model: 'claude-opus-5-5', effort: resolved.effort, group: '3p' },
    resolved: { provider: 'claude', model: 'claude-opus-5-5', pool: 'claude-ultra', group: 'claude', ...resolved },
    reason: 'agy_3p_marks_wait', detail: 'antigravity/claude-opus-5-5 closed (agy_3p_marks_wait); substituted to Claude subscription',
    resetsAt: '2026-12-06T00:04:42Z',
  });
  for (const [requested, resolved] of [['agy-opus-medium', { profile: 'opus-medium', effort: 'medium' }], ['agy-opus-high', { profile: 'opus-high', effort: 'high' }]]) {
    const bin = makeFakeGate(dir, verdict(requested, resolved));
    const res = await checkQuotaGate({ profile: requested, role: 'child', isChild: true, parentProvider: 'antigravity', parentAgentId: 'p1', bin });
    assert.equal(res.decision, 'substitute');
    assert.equal(res.profile, resolved.profile);
    assert.deepEqual([res.substitution.provider, res.substitution.model, res.substitution.effort], ['claude', 'claude-opus-5-5', resolved.effort]);
    assert.equal(res.resetsAt, '2026-12-06T00:04:42Z');
  }

  // Rule G: under a Claude parent the gate never returns antigravity; Claude Opus is what the child runs.
  const ruleG = makeFakeGate(dir, { ...verdict('agy-opus-high', { profile: 'opus-high', effort: 'high' }), reason: 'rule_g_violation' });
  const rg = await checkQuotaGate({ profile: 'agy-opus-high', role: 'child', isChild: true, parentProvider: 'claude', parentAgentId: 'p2', bin: ruleG });
  assert.equal(rg.profile, 'opus-high');
  assert.notEqual(rg.substitution.provider, 'antigravity');

  // Service blocks substitution onto retired Claude Opus profiles (Opus retired 2026-12-11)
  // and honors substitution onto standing Gemini profiles instead.
  const { service: blockedService } = makeService({ dir, quotaGate: ({ profile }) => ({
    decision: 'substitute', profile: 'opus-medium', requestedProfile: profile, reason: 'agy_3p_marks_wait', detail: '3p closed',
    resetsAt: '2026-12-06T00:04:42Z',
    substitution: { requestedProfile: profile, resolvedProfile: 'opus-medium', provider: 'claude', model: 'claude-opus-5-5', effort: 'medium',
      reason: 'agy_3p_marks_wait', detail: '3p closed', resetsAt: '2026-12-06T00:04:42Z' },
  }) });
  await assert.rejects(
    blockedService.createSession({ deviceId: 'dev-1', body: { requestId: 'req-opus-blocked', profile: 'neon-high', prompt: 'light task' } }),
    { status: 409, code: 'quota_exhausted' },
  );

  const { service, calls } = makeService({ dir, quotaGate: ({ profile }) => ({
    decision: 'substitute', profile: 'pi-neon-high', requestedProfile: profile, reason: 'google_route_pi_primary', detail: 'same Neon seat on Pi Google',
    resetsAt: null,
    substitution: { requestedProfile: profile, resolvedProfile: 'pi-neon-high', provider: 'pi-google', model: 'gemini-4-neon', effort: 'high',
      reason: 'google_route_pi_primary', detail: 'same Neon seat on Pi Google', resetsAt: null },
  }) });
  const created = await service.createSession({ deviceId: 'dev-1', body: { requestId: 'req-opus-1', profile: 'neon-high', prompt: 'light task' } });
  assert.equal(created.session.profile, 'pi-neon-high');
  assert.equal(created.session.quotaSubstitution.requestedProfile, 'neon-high');
  assert.equal(calls[0].profile, 'pi-neon-high');
});

test('adapter maps quota_exhausted and quota_blocked to 409 retryable quota_exhausted', () => {
  for (const code of ['quota_exhausted', 'quota_blocked']) {
    const err = delegationError(code);
    assert.equal(err.status, 409);
    assert.equal(err.code, 'quota_exhausted');
    assert.equal(err.retryable, true);
  }
});

test('installed quota gate returns a schema-valid refusal for an offline invalid target' , async () => {
  const realBin = join(homedir(), '.local', 'bin', 'laa-quota-gate');
  if (!existsSync(realBin)) return;
  const res = await checkQuotaGate({ profile: 'invalid-offline-probe', role: 'parent', bin: realBin });
  assert.equal(res.decision, 'block');
  assert.equal(res.reason, 'invalid_target');
  assert.equal(res.raw?.schema, 'laa.quota-gate.v1');
});

test('checkQuotaGate passes --preview when requested and createSessionService uses preview for owner-manual pi-opencode-go', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'bridge-qg-preview-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  let capturedArgs = null;
  const res = await checkQuotaGate({
    profile: 'pi-muse-ember-1.1-go-high',
    role: 'parent',
    manual: true,
    preview: true,
    execFileImpl(_bin, args, _opts, callback) {
      capturedArgs = args;
      callback(null, JSON.stringify({ schema: 'laa.quota-gate.v1', decision: 'allow', reason: 'explicit_manual_route' }));
    },
  });
  assert.equal(res.decision, 'allow');
  assert.deepEqual(capturedArgs, ['check', '--profile', 'pi-muse-ember-1.1-go-high', '--role', 'parent', '--json', '--manual', '--preview']);

  const gateCalls = [];
  const sessionStore = createSessionStore({ file: join(dir, 'sessions.json') });
  const profiles = [
    { id: 'neon-high', provider: 'antigravity', model: 'gemini-4-neon', effort: 'high', available: true },
    { id: 'pi-deepseek-flash-fast-high', provider: 'pi-opencode-go', model: 'deepseek-v4.1-flash-fast', effort: 'high', available: true, manual: true, nonConfidential: true },
    { id: 'pi-muse-ember-1.1-go-high', provider: 'pi-opencode-go', model: 'muse-ember-1.1', effort: 'high', available: true, manual: true, nonConfidential: true },
    { id: 'pi-deepseek-1214-abliterated-fast-high', provider: 'pi-refuseless', model: 'deepseek-v4.1-flash-abliterated-fast', effort: 'high', available: true, manual: true, nonConfidential: true, uncensored: true, gate: false },
    { id: 'preset-uncensored-abliterated', provider: 'pi-refuseless', model: 'preset:uncensored-abliterated', effort: 'high', available: true, preset: true, presetId: 'preset-uncensored-abliterated', presetParentProfile: 'pi-deepseek-1214-abliterated-fast-high', manual: true, nonConfidential: true, uncensored: true },
  ];
  const choices = () => ({ defaultProfile: 'neon-high', profiles, switchProfiles: profiles });
  choices.registry = () => ({ orchestratorPresets: [{ id: 'preset-uncensored-abliterated', label: 'DS1214 Abliterated Fast', harnessId: 'pi', parentProfile: 'pi-deepseek-1214-abliterated-fast-high', manual: true, nonConfidential: true, uncensored: true }] });
  const service = createSessionService({
    sessionStore,
    adapter: {
      origin: 'laa-bridge',
      async create(req) { return { sessionId: `work-${req.profile}`, requested: { profile: req.profile } }; },
      async status() { return { phase: 'running' }; },
    },
    choices,
    findWorkspace: async () => ({ path: dir }),
    quotaGate: (req) => {
      gateCalls.push(req);
      return { decision: 'allow', profile: req.profile, reason: 'explicit_manual_route' };
    },
    log: () => {},
  });
  // pi-opencode-go manual routes are no longer valid Work parents; exercise the
  // owner-manual preview path through an advisor launch, and the public preset as a parent.
  for (const [profile, launchRole] of [
    ['pi-deepseek-flash-fast-high', 'advisor'],
    ['pi-muse-ember-1.1-go-high', 'advisor'],
    ['preset-uncensored-abliterated', null],
  ]) {
    const created = await service.createSession({
      deviceId: 'dev-1',
      owner: true,
      ...(launchRole ? { launchRole } : {}),
      body: { requestId: `req-${profile}`, profile, prompt: 'hello' },
    });
    assert.equal(created.created, true, profile);
  }
  assert.equal(gateCalls.length, 2);
  assert.equal(gateCalls[0].preview, true);
  assert.equal(gateCalls[0].manual, true);
  assert.equal(gateCalls[1].preview, true);
  assert.equal(gateCalls[1].manual, true);
});
