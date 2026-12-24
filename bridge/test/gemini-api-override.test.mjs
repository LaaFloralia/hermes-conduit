import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { join } from 'node:path';
import { homedir, tmpdir } from 'node:os';
import { geminiApiOverrideActive, mapGeminiApiProfile } from '../src/sessions/gemini-api-override.mjs';
import { piGoogleMandatory, sessionOptionsFrom } from '../src/sessions/options.mjs';
import { createSessionService } from '../src/sessions/service.mjs';
import { createSessionStore } from '../src/sessions/store.mjs';
import { validateFlowConfig } from '../src/flow/config.mjs';

test('geminiApiOverrideActive and mapGeminiApiProfile map Neon/Hydrogen/3p cleanly', () => {
  assert.equal(geminiApiOverrideActive({ LAA_GEMINI_API_OVERRIDE: '1' }), true);
  assert.equal(geminiApiOverrideActive({ LAA_GEMINI_API_OVERRIDE: '0' }), false);
  assert.equal(mapGeminiApiProfile('neon-high'), 'pi-api-neon-high');
  assert.equal(mapGeminiApiProfile('neon-xhigh'), 'pi-api-neon-high');
  assert.equal(mapGeminiApiProfile('hydrogen-medium'), 'pi-api-hydrogen-high');
  assert.equal(mapGeminiApiProfile('agy-opus-high'), 'agy-opus-high');
  assert.equal(mapGeminiApiProfile('agy-sonnet-high'), 'agy-sonnet-high');
  for (const p of ['agy-opus-low', 'agy-opus-medium', 'agy-opus-high', 'agy-sonnet-low', 'agy-sonnet-medium', 'agy-sonnet-high']) {
    assert.equal(mapGeminiApiProfile(p, { includeAgy3p: true }), 'pi-api-hydrogen-high');
  }
  assert.equal(mapGeminiApiProfile('swe-high', { includeAgy3p: true }), 'swe-high');
  assert.equal(mapGeminiApiProfile('deepseek-flash-high', { includeAgy3p: true }), 'deepseek-flash-high');
});

test('sessionOptionsFrom selects pi-api-neon-high as defaultProfile during temporary API override', () => {
  const table = JSON.parse(readFileSync(join(homedir(), 'hq', 'harness', 'models.json'), 'utf8'));
  const prev = process.env.LAA_GEMINI_API_OVERRIDE;
  const prevGoogleState = process.env.LAA_GOOGLE_STATE;
  const prevGptState = process.env.LAA_GPT_STATE;
  try {
    process.env.LAA_GEMINI_API_OVERRIDE = '1';
    // req_521cef655654: Workspace DS1214 is never the default Session parent, whatever its data class.
    assert.equal(sessionOptionsFrom(table).defaultProfile, 'pi-api-neon-high');
    table.pools['deepinfra-credit'].privateDataByHarness['pi-deepinfra'] = false;
    const opts = sessionOptionsFrom(table);
    assert.equal(opts.defaultProfile, 'pi-api-neon-high');
    process.env.LAA_GEMINI_API_OVERRIDE = '0';
    process.env.LAA_GOOGLE_STATE = 'healthy';
    process.env.LAA_GPT_STATE = 'healthy';
    assert.equal(sessionOptionsFrom(table).defaultProfile, piGoogleMandatory(table) ? 'pi-neon-high' : table.picker.defaultProfile);
    // 2026-12-24 owner rule (other_meters_exhausted): single-meter Google exhaustion does not trip Opus fallback.
    process.env.LAA_GOOGLE_STATE = 'exhausted';
    process.env.LAA_GPT_STATE = 'healthy';
    assert.equal(sessionOptionsFrom(table).defaultProfile, piGoogleMandatory(table) ? 'pi-neon-high' : table.picker.defaultProfile);
    // Both Google and GPT/Astra exhausted: fall back to table.picker.defaultProfile.
    process.env.LAA_GPT_STATE = 'exhausted';
    assert.equal(sessionOptionsFrom(table).defaultProfile, table.picker.defaultProfile);
  } finally {
    if (prev === undefined) delete process.env.LAA_GEMINI_API_OVERRIDE;
    else process.env.LAA_GEMINI_API_OVERRIDE = prev;
    if (prevGoogleState === undefined) delete process.env.LAA_GOOGLE_STATE;
    else process.env.LAA_GOOGLE_STATE = prevGoogleState;
    if (prevGptState === undefined) delete process.env.LAA_GPT_STATE;
    else process.env.LAA_GPT_STATE = prevGptState;
  }
});

test('validateFlowConfig maps Neon/Hydrogen/3p to Pi Gemini API during override while still blocking DeepSeek and GPT', () => {
  const raw = {
    advisorProfiles: [
      { profile: 'mythos-high', enabled: false, reason: 'claude hold' },
      { profile: 'neon-high', enabled: true },
    ],
    advisorWhen: { minSize: 'L', risk: ['architecture'] },
    implementation: {
      defaultProfile: 'agy-opus-high',
      allowedProfiles: ['agy-opus-high', 'neon-high', 'hydrogen-high'],
    },
    verifier: { profile: 'laa-monet', route: 'neon-high', fallbackRoute: 'opus-medium' },
  };
  const cfg = validateFlowConfig(raw, { apiOverride: true, claudeMax: true });
  assert.equal(cfg.advisorProfiles[1].profile, 'pi-api-neon-high');
  assert.equal(cfg.implementation.defaultProfile, 'pi-api-hydrogen-high');
  assert.deepEqual(cfg.implementation.allowedProfiles, ['pi-api-hydrogen-high', 'pi-api-neon-high']);
  assert.equal(cfg.verifier.route, 'pi-api-neon-high');

  assert.throws(() => validateFlowConfig({
    ...raw,
    implementation: { defaultProfile: 'deepseek-flash-high', allowedProfiles: ['deepseek-flash-high'] },
  }, { apiOverride: true }), /implementation_allowedProfiles_invalid/);
  assert.throws(() => validateFlowConfig({
    ...raw,
    implementation: { defaultProfile: 'deepseek-uncensored-high', allowedProfiles: ['deepseek-uncensored-high'] },
  }, { apiOverride: true }), /implementation_allowedProfiles_invalid/);
});

function makeServiceFixture(t, { daemon = null, log = null } = {}) {
  const dir = mkdtempSync(join(tmpdir(), 'gemini-override-svc-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const sessionStore = createSessionStore({ file: join(dir, 'sessions.json') });
  const creates = [];
  const profiles = [
    { id: 'opus-medium', provider: 'claude', model: 'claude-opus-5-5', effort: 'medium', available: true },
    { id: 'pi-api-neon-high', provider: 'pi-gemini-api', model: 'gemini-4-neon', effort: 'high', manual: true, available: true },
    { id: 'pi-api-hydrogen-high', provider: 'pi-gemini-api', model: 'gemini-4-hydrogen', effort: 'high', manual: true, available: true },
    { id: 'agy-opus-high', provider: 'antigravity', model: 'claude-opus-5-5', effort: 'high', available: true },
    { id: 'agy-sonnet-medium', provider: 'antigravity', model: 'claude-sonnet-5-5', effort: 'medium', available: true },
    { id: 'deepseek-flash-high', provider: 'dsh', model: '["opencode-go","deepseek-v4.1-flash"]', effort: 'high', available: true },
    { id: 'deepseek-uncensored-high', provider: 'dsh-refuseless', model: '["refuseless","deepseek-v4.1-flash-abliterated-fast"]', effort: 'high', manual: true, available: true },
  ];
  const choices = () => ({ defaultProfile: 'opus-medium', profiles, switchProfiles: profiles });
  const adapter = {
    async create(input) {
      creates.push(structuredClone(input));
      const p = profiles.find((item) => item.id === input.profile);
      return {
        sessionId: `agent-${creates.length}`,
        requested: { profile: input.profile, provider: p?.provider ?? 'claude', model: p?.model ?? 'unknown', effort: p?.effort ?? 'high' },
      };
    },
    async send() { return {}; },
    async stop() { return { daemonStatus: 'stopped' }; },
  };
  const service = createSessionService({
    sessionStore,
    adapter,
    daemon,
    choices,
    findWorkspace: async () => ({ path: dir }),
    homeCwd: dir,
    history: async () => ({ items: [{ role: 'user', text: 'start' }, { role: 'assistant', text: 'ready' }] }),
    modelSwitchOptions: { pollMs: 1, timeoutMs: 200 },
    log,
  });
  return { dir, sessionStore, creates, service };
}

test('service.createSession preserves explicit owner pins under the temporary API override', async (t) => {
  const prev = process.env.LAA_GEMINI_API_OVERRIDE;
  process.env.LAA_GEMINI_API_OVERRIDE = '1';
  t.after(() => {
    if (prev === undefined) delete process.env.LAA_GEMINI_API_OVERRIDE;
    else process.env.LAA_GEMINI_API_OVERRIDE = prev;
  });
  const { creates, service } = makeServiceFixture(t);
  const resOpus = await service.createSession({
    deviceId: 'dev_1',
    owner: true,
    body: { requestId: 'req-agy-opus', profile: 'agy-opus-high', prompt: '設計を進めてください。', mode: 'bypass' },
  });
  const resSonnet = await service.createSession({
    deviceId: 'dev_1',
    owner: true,
    body: { requestId: 'req-agy-sonnet', profile: 'agy-sonnet-medium', prompt: '実装を進めてください。', mode: 'bypass' },
  });
  assert.equal(resOpus.session.profile, 'agy-opus-high');
  assert.equal(resSonnet.session.profile, 'agy-sonnet-medium');
  assert.deepEqual(creates.map((c) => c.profile), ['agy-opus-high', 'agy-sonnet-medium']);
});

test('service enforces child-only DSH (with worker profile) and blocks parent dsh and child dsh-refuseless', async (t) => {
  const { creates, service } = makeServiceFixture(t);
  await assert.rejects(
    service.createSession({
      deviceId: 'dev_1',
      owner: true,
      body: { requestId: 'req-parent-dsh', profile: 'deepseek-flash-high', prompt: '調査してください。', mode: 'bypass' },
    }),
    (err) => err.status === 400 && err.code === 'model_choice_invalid',
  );
  const parent = await service.createSession({
    deviceId: 'dev_1',
    owner: true,
    body: { requestId: 'req-parent-opus', profile: 'opus-medium', prompt: '親セッションです。', mode: 'bypass' },
  });
  await assert.rejects(
    service.createSession({
      deviceId: 'dev_1',
      owner: true,
      body: { requestId: 'req-child-refuseless', parentId: parent.session.id, profile: 'deepseek-uncensored-high', prompt: '子セッションです。', mode: 'bypass' },
    }),
    (err) => err.status === 400 && err.code === 'model_choice_invalid',
  );
  await assert.rejects(
    service.createSession({
      deviceId: 'dev_1',
      owner: false,
      flow: true,
      body: { requestId: 'req-flow-dsh', parentId: parent.session.id, profile: 'deepseek-flash-high', prompt: 'フローです。', mode: 'bypass' },
    }),
    (err) => err.status === 400 && err.code === 'model_choice_invalid',
  );
  const child = await service.createSession({
    deviceId: 'dev_1',
    owner: false,
    body: { requestId: 'req-child-dsh', parentId: parent.session.id, profile: 'deepseek-flash-high', prompt: '非機密の調査を進めてください。', mode: 'bypass' },
  });
  assert.equal(child.session.profile, 'deepseek-flash-high');
  assert.equal(child.session.parentId, parent.session.id);
  assert.deepEqual(creates.at(-1).env, { LAA_DSH_TOOLS_PROFILE: 'worker' });

  await assert.rejects(
    service.updateSession({
      id: parent.session.id,
      owner: true,
      body: { provider: 'dsh', model: '["opencode-go","deepseek-v4.1-flash"]', effort: 'high' },
    }),
    (err) => err.status === 400 && err.code === 'model_choice_invalid',
  );
  await assert.rejects(
    service.updateSession({
      id: child.session.id,
      owner: true,
      body: { provider: 'dsh-refuseless', model: '["refuseless","deepseek-v4.1-flash-abliterated-fast"]', effort: 'high' },
    }),
    (err) => err.status === 400 && err.code === 'model_choice_invalid',
  );
});

test('deliver() switches pre-override Antigravity Neon/Hydrogen/3p to Pi(API), keeps direct claude untouched, and logs switch failures cleanly', async (t) => {
  const prev = process.env.LAA_GEMINI_API_OVERRIDE;
  process.env.LAA_GEMINI_API_OVERRIDE = '1';
  t.after(() => {
    if (prev === undefined) delete process.env.LAA_GEMINI_API_OVERRIDE;
    else process.env.LAA_GEMINI_API_OVERRIDE = prev;
  });

  const logs = [];
  const continuations = [];
  const sends = [];
  const continuationsById = new Map();
  let failContinuationFor = null;
  const daemon = {
    async continuationSource(agentId) {
      if (agentId === failContinuationFor) throw new Error('paseo_continuation_unavailable');
      return { permissionLevel: 2, cwd: '/tmp' };
    },
    async startContinuation({ id, target }) {
      continuations.push({ id, target });
      continuationsById.set(id, target);
    },
    async status(id) {
      const target = continuationsById.get(id);
      if (target) {
        return {
          phase: 'awaiting_review',
          activeTurn: false,
          daemonStatus: 'idle',
          modelCheck: { runtimeVerified: true, observed: { provider: target.provider, model: target.model, effort: target.effort } },
        };
      }
      return { phase: 'awaiting_review', activeTurn: false, daemonStatus: 'idle', permissionLevel: 2 };
    },
    async archiveDelegate() {},
    async send(agentId, payload) { sends.push({ agentId, ...payload }); },
  };
  const { dir, sessionStore, service } = makeServiceFixture(t, { daemon, log: (entry) => logs.push(entry) });
  const seed = (id, profile, provider, model) => sessionStore.create({
    record: {
      id,
      requestId: `req-${id}`,
      delegate: { requestId: `dlg-${id}`, sessionId: `agent-${id}` },
      workspaceId: 'home',
      cwd: dir,
      name: id,
      nameSource: 'owner',
      source: 'paseo',
      profile,
      mode: 'bypass',
      phase: 'awaiting_review',
      requested: { profile, provider, model, effort: 'high' },
      observed: { provider, model, effort: 'high' },
      outbox: [],
      createdAt: new Date().toISOString(),
    },
  });

  const ID_NEON = 'ses_0000000000000001';
  const ID_HYDRO = 'ses_0000000000000002';
  const ID_AGY_OPUS = 'ses_0000000000000003';
  const ID_AGY_SONNET = 'ses_0000000000000004';
  const ID_CLAUDE = 'ses_0000000000000005';
  const ID_FAIL = 'ses_0000000000000006';

  seed(ID_NEON, 'neon-high', 'antigravity', 'gemini-4-neon');
  seed(ID_HYDRO, 'hydrogen-high', 'antigravity', 'gemini-4-hydrogen');
  seed(ID_AGY_OPUS, 'agy-opus-high', 'antigravity', 'claude-opus-5-5');
  seed(ID_AGY_SONNET, 'agy-sonnet-medium', 'antigravity', 'claude-sonnet-5-5');
  seed(ID_CLAUDE, 'opus-medium', 'claude', 'claude-opus-5-5');
  seed(ID_FAIL, 'agy-opus-high', 'antigravity', 'claude-opus-5-5');
  failContinuationFor = `agent-${ID_FAIL}`;

  await service.sendMessage({ id: ID_NEON, body: { message: 'hello neon', messageId: 'm-neon' }, owner: true });
  await service.sendMessage({ id: ID_HYDRO, body: { message: 'hello hydro', messageId: 'm-hydro' }, owner: true });
  await service.sendMessage({ id: ID_AGY_OPUS, body: { message: 'hello agy opus', messageId: 'm-opus' }, owner: true });
  await service.sendMessage({ id: ID_AGY_SONNET, body: { message: 'hello agy sonnet', messageId: 'm-sonnet' }, owner: true });
  await service.sendMessage({ id: ID_CLAUDE, body: { message: 'hello direct claude', messageId: 'm-claude' }, owner: true });
  await service.sendMessage({ id: ID_FAIL, body: { message: 'hello fail fallback', messageId: 'm-fail' }, owner: true });

  assert.deepEqual(
    continuations.map((c) => [c.target.provider, c.target.model, c.target.effort]),
    [
      ['pi-gemini-api', 'gemini-4-neon', 'high'],
      ['pi-gemini-api', 'gemini-4-hydrogen', 'high'],
      ['pi-gemini-api', 'gemini-4-hydrogen', 'high'],
      ['pi-gemini-api', 'gemini-4-hydrogen', 'high'],
    ],
  );
  assert.equal(sessionStore.get(ID_NEON).profile, 'pi-api-neon-high');
  assert.equal(sessionStore.get(ID_HYDRO).profile, 'pi-api-hydrogen-high');
  assert.equal(sessionStore.get(ID_AGY_OPUS).profile, 'pi-api-hydrogen-high');
  assert.equal(sessionStore.get(ID_AGY_SONNET).profile, 'pi-api-hydrogen-high');
  assert.equal(sessionStore.get(ID_CLAUDE).profile, 'opus-medium');
  assert.equal(sessionStore.get(ID_CLAUDE).observed.provider, 'claude');
  assert.equal(sends.find((s) => s.messageId === 'm-claude')?.agentId, `agent-${ID_CLAUDE}`);
  // Failed switch fell through to deliver the message rather than dropping it, and emitted structured telemetry.
  assert.equal(sends.find((s) => s.messageId === 'm-fail')?.agentId, `agent-${ID_FAIL}`);
  assert.equal(logs.length, 1);
  assert.equal(logs[0].level, 'warn');
  assert.equal(logs[0].event, 'gemini_api_override_switch_failed');
  assert.equal(logs[0].sessionId, ID_FAIL);
  assert.equal(logs[0].fromProvider, 'antigravity');
  assert.equal(logs[0].fromModel, 'claude-opus-5-5');
  assert.equal(logs[0].targetProvider, 'pi-gemini-api');
  assert.equal(logs[0].targetModel, 'gemini-4-hydrogen');
  assert.ok(logs[0].errorCode && logs[0].message);
});
