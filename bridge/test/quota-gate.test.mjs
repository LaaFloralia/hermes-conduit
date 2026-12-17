import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, writeFileSync, chmodSync, existsSync } from 'node:fs';
import { tmpdir, homedir } from 'node:os';
import { join } from 'node:path';
import { checkQuotaGate, quotaBlockedError } from '../src/sessions/quota-gate.mjs';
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
    { id: 'pi-api-neon-high', provider: 'pi-gemini-api', model: 'gemini-4-neon', effort: 'high', available: true },
    { id: 'deepseek-flash-high', provider: 'dsh', model: 'deepseek-v4.1-flash', effort: 'high', available: true },
  ];
  const choices = () => ({ defaultProfile: 'hydrogen-high', profiles, switchProfiles: profiles });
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
      body: { requestId: 'req-block-1', profile: 'hydrogen-high', prompt: 'hello' },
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
      profile: 'hydrogen-high',
      requestedProfile: profile,
      reason: '3p_exhausted',
      detail: '3p weekly exhausted',
      resetsAt: '2026-12-06T00:04:42Z',
      substitution: {
        requestedProfile: profile,
        resolvedProfile: 'hydrogen-high',
        provider: 'antigravity',
        model: 'gemini-4-hydrogen',
        effort: 'high',
        reason: '3p_exhausted',
        detail: '3p weekly exhausted',
        resetsAt: '2026-12-06T00:04:42Z',
      },
    }),
  });

  const first = await service.createSession({
    deviceId: 'dev-1',
    body: { requestId: 'req-sub-1', profile: 'agy-opus-high', prompt: 'do work' },
  });
  assert.equal(first.created, true);
  assert.equal(first.session.profile, 'hydrogen-high');
  assert.equal(first.session.quotaSubstitution.requestedProfile, 'agy-opus-high');
  assert.equal(first.session.quotaSubstitution.resolvedProfile, 'hydrogen-high');
  assert.equal(calls.length, 1);
  assert.equal(calls[0].profile, 'hydrogen-high');

  // Idempotent retry with the same requestId and original requested profile succeeds.
  const retry = await service.createSession({
    deviceId: 'dev-1',
    body: { requestId: 'req-sub-1', profile: 'agy-opus-high', prompt: 'do work' },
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
    blockedService.createSession({ deviceId: 'dev-1', body: { requestId: 'req-opus-blocked', profile: 'agy-opus-medium', prompt: 'light task' } }),
    { status: 409, code: 'quota_exhausted' },
  );

  const { service, calls } = makeService({ dir, quotaGate: ({ profile }) => ({
    decision: 'substitute', profile: 'neon-high', requestedProfile: profile, reason: 'opus_retired', detail: 'opus retired -> neon-high',
    resetsAt: null,
    substitution: { requestedProfile: profile, resolvedProfile: 'neon-high', provider: 'antigravity', model: 'gemini-4-neon', effort: 'high',
      reason: 'opus_retired', detail: 'opus retired -> neon-high', resetsAt: null },
  }) });
  const created = await service.createSession({ deviceId: 'dev-1', body: { requestId: 'req-opus-1', profile: 'agy-opus-medium', prompt: 'light task' } });
  assert.equal(created.session.profile, 'neon-high');
  assert.equal(created.session.quotaSubstitution.requestedProfile, 'agy-opus-medium');
  assert.equal(calls[0].profile, 'neon-high');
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
    { id: 'pi-deepseek-1214-abliterated-high', provider: 'pi-refuseless', model: 'deepseek-v4.1-flash-abliterated', effort: 'high', available: true, manual: true, nonConfidential: true, uncensored: true },
  ];
  const service = createSessionService({
    sessionStore,
    adapter: {
      origin: 'laa-bridge',
      async create(req) { return { sessionId: `work-${req.profile}`, requested: { profile: req.profile } }; },
      async status() { return { phase: 'running' }; },
    },
    choices: () => ({ defaultProfile: 'neon-high', profiles, switchProfiles: profiles }),
    findWorkspace: async () => ({ path: dir }),
    quotaGate: (req) => {
      gateCalls.push(req);
      return { decision: 'allow', profile: req.profile, reason: 'explicit_manual_route' };
    },
    log: () => {},
  });
  for (const profile of ['pi-deepseek-flash-fast-high', 'pi-muse-ember-1.1-go-high', 'pi-deepseek-1214-abliterated-high']) {
    const created = await service.createSession({
      deviceId: 'dev-1',
      owner: true,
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
