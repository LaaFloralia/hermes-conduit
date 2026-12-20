import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { mapGeminiApiProfile } from '../src/sessions/gemini-api-override.mjs';
import { createSessionService } from '../src/sessions/service.mjs';
import { createSessionStore } from '../src/sessions/store.mjs';
import { validateFlowConfig } from '../src/flow/config.mjs';
import { modelFamily, selectVerifierRoute } from '../src/flow/verify-stages.mjs';
import { routePackageProfile } from '../src/flow/routing.mjs';

test('mapGeminiApiProfile maps Helium profiles to pi-api-helium-high', () => {
  for (const p of ['helium-low', 'helium-medium', 'helium-high', 'helium-xhigh', 'pro-helium-high', 'pi-helium-high']) {
    assert.equal(mapGeminiApiProfile(p), 'pi-api-helium-high');
  }
});

test('validateFlowConfig allows Helium and pi-api-helium-high under temporary Gemini API override', () => {
  const raw = {
    advisorProfiles: [{ profile: 'neon-high', enabled: true }],
    advisorWhen: { minSize: 'L', risk: ['architecture'] },
    implementation: {
      defaultProfile: 'helium-high',
      allowedProfiles: ['neon-high', 'helium-high'],
    },
    verifier: { profile: 'laa-monet', route: 'neon-high', fallbackRoute: 'helium-high' },
  };
  const cfg = validateFlowConfig(raw, { apiOverride: true, claudeMax: false });
  assert.equal(cfg.implementation.defaultProfile, 'pi-api-helium-high');
  assert.deepEqual(cfg.implementation.allowedProfiles, ['pi-api-neon-high', 'pi-api-helium-high']);
  assert.equal(cfg.verifier.fallbackRoute, 'pi-api-helium-high');

  const explicit = validateFlowConfig({
    ...raw,
    implementation: {
      defaultProfile: 'pi-api-helium-high',
      allowedProfiles: ['pi-api-neon-high', 'pi-api-helium-high'],
    },
  }, { apiOverride: true, claudeMax: false });
  assert.equal(explicit.implementation.defaultProfile, 'pi-api-helium-high');
});

test('modelFamily classifies Helium as google and DeepInfra/Fireworks DS1214 as deepseek', () => {
  for (const p of ['helium-high', 'helium-low', 'pi-helium-high', 'pi-api-helium-high', 'agy-helium-high']) {
    assert.equal(modelFamily(p), 'google', p);
  }
  for (const p of ['pi-deepinfra-deepseek-flash-high', 'pi-fireworks-deepseek-flash-ultrafast-high']) {
    assert.equal(modelFamily(p), 'deepseek', p);
  }
  const v = selectVerifierRoute({
    implementingProfile: 'helium-high',
    verifierConfig: { route: 'neon-high', fallbackRoute: 'pi-gpt-6.3-astra-high' },
  });
  assert.equal(v.independent, true);
  assert.equal(v.route, 'pi-gpt-6.3-astra-high');
});

test('routePackageProfile routes S-size flows to helium-high when allowed', () => {
  const routed = routePackageProfile(
    { id: 'wp1', title: 'Update settings label', purpose: 'Small rename', profile: 'neon-high' },
    { size: 'S', allowedProfiles: ['neon-high', 'helium-high'], claudeMax: false },
  );
  assert.equal(routed.profile, 'helium-high');
});

test('service.createSession handles pi-helium-high -> helium-high failover and S-tier helium downgrade', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'helium-svc-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const sessionStore = createSessionStore({ file: join(dir, 'sessions.json') });
  const profiles = [
    { id: 'neon-xhigh', provider: 'antigravity', model: 'gemini-4-neon', effort: 'xhigh', available: true },
    { id: 'neon-high', provider: 'antigravity', model: 'gemini-4-neon', effort: 'high', available: true },
    { id: 'helium-high', provider: 'antigravity', model: 'gemini-helium', effort: 'high', available: true },
    { id: 'pi-helium-high', provider: 'pi-google', model: 'gemini-helium', effort: 'high', available: true },
  ];
  const creates = [];
  const service = createSessionService({
    sessionStore,
    adapter: {
      async create(input) {
        creates.push(input);
        const p = profiles.find((x) => x.id === input.profile);
        return { sessionId: `agent-${creates.length}`, requested: { profile: input.profile, provider: p.provider, model: p.model, effort: p.effort } };
      },
      async send() { return {}; },
      async stop() { return { daemonStatus: 'stopped' }; },
    },
    choices: () => ({ defaultProfile: 'neon-high', profiles, switchProfiles: profiles }),
    findWorkspace: async () => ({ path: dir }),
    homeCwd: dir,
    quotaGate: async (req) => (req.profile === 'pi-helium-high'
      ? { decision: 'substitute', reason: 'pi_google_exhausted', profile: 'helium-high' }
      : { decision: 'allow', profile: req.profile }),
  });

  // pi-helium-high -> helium-high failover on pi_google_exhausted
  const failedOver = await service.createSession({
    body: { requestId: 'req-helium-fo', profile: 'pi-helium-high', prompt: 'Inspect logs' },
    owner: true,
  });
  assert.equal(failedOver.session.profile, 'helium-high');
  assert.equal(failedOver.session.quotaSubstitution.reason, 'pi_google_exhausted');

  // Non-owner S-tier neon-xhigh downgrades to helium-high when helium-high is standing offered
  const downgraded = await service.createSession({
    body: { requestId: 'req-helium-s', profile: 'neon-xhigh', prompt: 'Rename typo in README' },
    owner: false,
  });
  assert.equal(downgraded.session.profile, 'helium-high');
  assert.equal(downgraded.session.quotaSubstitution.reason, 'xhigh_downgraded_by_difficulty');
});

test('deliver switches antigravity gemini-helium and agy-opus to pi-api-helium-high when Gemini API override is active', async (t) => {
  const prev = process.env.LAA_GEMINI_API_OVERRIDE;
  process.env.LAA_GEMINI_API_OVERRIDE = '1';
  t.after(() => {
    if (prev === undefined) delete process.env.LAA_GEMINI_API_OVERRIDE;
    else process.env.LAA_GEMINI_API_OVERRIDE = prev;
  });

  const dir = mkdtempSync(join(tmpdir(), 'helium-override-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const sessionStore = createSessionStore({ file: join(dir, 'sessions.json') });
  const continuations = [];
  const continuationsById = new Map();
  const profiles = [
    { id: 'pi-api-neon-high', provider: 'pi-gemini-api', model: 'gemini-4-neon', effort: 'high', manual: true, available: true },
    { id: 'pi-api-helium-high', provider: 'pi-gemini-api', model: 'gemini-helium', effort: 'high', manual: true, available: true },
    { id: 'helium-high', provider: 'antigravity', model: 'gemini-helium', effort: 'high', available: true },
    { id: 'agy-opus-high', provider: 'antigravity', model: 'claude-opus-5-5', effort: 'high', available: true },
  ];
  const service = createSessionService({
    sessionStore,
    adapter: { async create() { throw new Error('unused'); }, async send() { return {}; }, async stop() { return {}; } },
    daemon: {
      async continuationSource() { return { permissionLevel: 2, cwd: dir }; },
      async startContinuation({ id, target }) { continuations.push({ id, target }); continuationsById.set(id, target); },
      async status(id) {
        const target = continuationsById.get(id);
        return target
          ? { phase: 'awaiting_review', activeTurn: false, daemonStatus: 'idle', modelCheck: { runtimeVerified: true, observed: { provider: target.provider, model: target.model, effort: target.effort } } }
          : { phase: 'awaiting_review', activeTurn: false, daemonStatus: 'idle', permissionLevel: 2 };
      },
      async archiveDelegate() {},
      async send() {},
    },
    choices: () => ({ defaultProfile: 'pi-api-neon-high', profiles, switchProfiles: profiles }),
    findWorkspace: async () => ({ path: dir }),
    homeCwd: dir,
    history: async () => ({ items: [{ role: 'user', text: 'hi' }, { role: 'assistant', text: 'ok' }] }),
    modelSwitchOptions: { pollMs: 1, timeoutMs: 200 },
  });

  const seed = (id, profile, model) => sessionStore.create({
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
      requested: { profile, provider: 'antigravity', model, effort: 'high' },
      observed: { provider: 'antigravity', model, effort: 'high' },
      outbox: [],
      createdAt: new Date().toISOString(),
    },
  });

  seed('ses_0000000000000011', 'helium-high', 'gemini-helium');
  seed('ses_0000000000000012', 'agy-opus-high', 'claude-opus-5-5');

  await service.sendMessage({ id: 'ses_0000000000000011', body: { message: 'hi helium', messageId: 'm-1' }, owner: true });
  await service.sendMessage({ id: 'ses_0000000000000012', body: { message: 'hi agy opus', messageId: 'm-2' }, owner: true });

  assert.deepEqual(
    continuations.map((c) => [c.target.provider, c.target.model, c.target.effort]),
    [
      ['pi-gemini-api', 'gemini-helium', 'high'],
      ['pi-gemini-api', 'gemini-helium', 'high'],
    ],
  );
  assert.equal(sessionStore.get('ses_0000000000000011').profile, 'pi-api-helium-high');
  assert.equal(sessionStore.get('ses_0000000000000012').profile, 'pi-api-helium-high');
});
