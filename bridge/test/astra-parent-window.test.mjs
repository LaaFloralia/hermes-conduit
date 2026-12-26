import assert from 'node:assert/strict';
import test from 'node:test';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { astraParentWindow, matchesWorkParent, parentChoices } from '../src/sessions/work-parents.mjs';
import { gradeSession, isStandingProfile, planRoute } from '../src/sessions/auto-router.mjs';
import { createSessionService } from '../src/sessions/service.mjs';
import { createSessionStore } from '../src/sessions/store.mjs';
import { activeFlowParents, routePackageProfile } from '../src/flow/routing.mjs';
import { loadFlowConfig, validateFlowConfig } from '../src/flow/config.mjs';
import { advisorTask, packageTask } from '../src/flow/prompts.mjs';
import { createRunners } from '../src/flow/runners.mjs';

const BEFORE_WINDOW = Date.parse('2026-12-26T08:48:59Z');
const IN_WINDOW = Date.parse('2026-12-26T09:00:00Z');
const AT_END = Date.parse('2026-12-26T22:05:00Z');
const ASTRA_HIGH = 'pi-gpt-6.3-astra-high';
const ASTRA_XHIGH = 'pi-gpt-6.3-astra-xhigh';
const WINDOW = {
  enabled: true,
  startsAt: '2026-12-26T08:49:00Z',
  untilExclusive: '2026-12-26T22:05:00Z',
  parentDefault: ASTRA_HIGH,
  parentLarge: ASTRA_XHIGH,
  parentTrading: ASTRA_XHIGH,
  parentDesign: ASTRA_XHIGH,
  designSpecialist: ASTRA_XHIGH,
  designReview: ASTRA_XHIGH,
  allowedParents: [ASTRA_HIGH, ASTRA_XHIGH],
  claudePreserved: true,
  astraOnly: true,
  effortMaxForbidden: true,
};

function makeRegistry(overrides = {}) {
  const profiles = {
    [ASTRA_HIGH]: { pool: 'chatgpt-sub', harness: 'pi', model: 'gpt-6.3-astra', effort: 'high' },
    [ASTRA_XHIGH]: { pool: 'chatgpt-sub', harness: 'pi', model: 'gpt-6.3-astra', effort: 'xhigh' },
    'pi-gpt-6.3-astra-max': { pool: 'chatgpt-sub', harness: 'pi', model: 'gpt-6.3-astra', effort: 'max' },
    'neon-high': { pool: 'google-ai-ultra', harness: 'antigravity', model: 'gemini-4-neon', effort: 'high' },
    'neon-xhigh': { pool: 'google-ai-ultra', harness: 'antigravity', model: 'gemini-4-neon', effort: 'xhigh' },
    'carbon-high': { pool: 'google-ai-ultra', harness: 'antigravity', model: 'gemini-4-carbon', effort: 'high' },
    'opus-medium': { pool: 'claude-ultra', harness: 'claude', model: 'claude-opus-5-6', effort: 'medium' },
    'opus-high': { pool: 'claude-ultra', harness: 'claude', model: 'claude-opus-5-6', effort: 'high' },
    'opus-56-xhigh': { pool: 'claude-ultra', harness: 'claude', model: 'claude-opus-5-6', effort: 'xhigh' },
    'sonnet-high': { pool: 'claude-ultra', harness: 'claude', model: 'claude-sonnet-5-6', effort: 'high' },
    'mythos-high': { pool: 'claude-ultra', harness: 'claude', model: 'claude-mythos', effort: 'high' },
    'pi-opengateway-deepseek-flash-santa-high': { pool: 'opengateway', harness: 'pi-opengateway', model: 'deepseek/deepseek-v4.1-flash-santa', effort: 'high' },
    'pi-opengateway-deepseek-flash-santa-medium': { pool: 'opengateway', harness: 'pi-opengateway', model: 'deepseek/deepseek-v4.1-flash-santa', effort: 'medium' },
    'pi-opengateway-deepseek-flash-eco-high': { pool: 'opengateway', harness: 'pi-opengateway', model: 'deepseek/deepseek-v4.1-flash-eco', effort: 'high' },
    'pi-opengateway-deepseek-flash-eco-medium': { pool: 'opengateway', harness: 'pi-opengateway', model: 'deepseek/deepseek-v4.1-flash-eco', effort: 'medium' },
  };
  return {
    availability: { claudeMax: { enabled: true }, piGoogle: { enabled: true } },
    pools: {
      'chatgpt-sub': { status: 'active' },
      'google-ai-ultra': { status: 'active' },
      'claude-ultra': { status: 'active' },
      opengateway: { status: 'active' },
    },
    profiles,
    dispatch: {
      astraParentWindow: WINDOW,
      claudeWork: { enabled: true },
      deepseekRoute: {
        primary: 'pi-opengateway',
        profiles: {
          'pi-opengateway': {
            high: 'pi-opengateway-deepseek-flash-santa-high',
            medium: 'pi-opengateway-deepseek-flash-santa-medium',
          },
        },
      },
      googleRoute: { parent: 'antigravity', child: 'antigravity', routine: 'antigravity' },
    },
    orchestratorPresets: [{ id: 'preset-helium-ds1214', parentProfile: 'neon-high' }],
    ...overrides,
  };
}

const registry = makeRegistry();

const seat = (id, provider, model, effort) => ({ id, provider, model, effort });

test('astraParentWindow validates the active window, boundaries and auto-reads models.json', (t) => {
  assert.equal(astraParentWindow(registry, BEFORE_WINDOW), null);
  assert.deepEqual(astraParentWindow(registry, IN_WINDOW), WINDOW);
  assert.deepEqual(astraParentWindow(registry, AT_END - 1), WINDOW);
  assert.equal(astraParentWindow(registry, AT_END), null);
  assert.equal(astraParentWindow(registry, AT_END + 1), null);
  assert.equal(astraParentWindow({ ...registry, dispatch: { astraParentWindow: { ...WINDOW, enabled: false } } }, IN_WINDOW), null);
  assert.equal(astraParentWindow({ ...registry, dispatch: { astraParentWindow: { ...WINDOW, effortMaxForbidden: false } } }, IN_WINDOW), null);
  assert.equal(astraParentWindow({ ...registry, dispatch: { astraParentWindow: { ...WINDOW, allowedParents: [ASTRA_HIGH, 'carbon-high'] } } }, IN_WINDOW), null);
  assert.equal(astraParentWindow({ ...registry, dispatch: { astraParentWindow: { ...WINDOW, startsAt: 'bad' } } }, IN_WINDOW), null);

  const dir = mkdtempSync(join(tmpdir(), 'astra-window-models-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const file = join(dir, 'models.json');
  writeFileSync(file, JSON.stringify(registry));
  const prev = process.env.LAA_BRIDGE_MODELS_FILE;
  process.env.LAA_BRIDGE_MODELS_FILE = file;
  t.after(() => { if (prev === undefined) delete process.env.LAA_BRIDGE_MODELS_FILE; else process.env.LAA_BRIDGE_MODELS_FILE = prev; });
  assert.deepEqual(astraParentWindow(undefined, IN_WINDOW), WINDOW);
  assert.equal(astraParentWindow(undefined, AT_END), null);
});

test('matchesWorkParent and parentChoices allow Astra High/XHigh only inside the window and never Effort Max', () => {
  const high = seat(ASTRA_HIGH, 'pi', 'gpt-6.3-astra', 'high');
  const xhigh = seat(ASTRA_XHIGH, 'pi', 'gpt-6.3-astra', 'xhigh');
  const max = seat(ASTRA_HIGH, 'pi', 'gpt-6.3-astra', 'max');
  assert.equal(matchesWorkParent(ASTRA_HIGH, high, { registry, now: IN_WINDOW }), true);
  assert.equal(matchesWorkParent(ASTRA_XHIGH, xhigh, { registry, now: IN_WINDOW }), true);
  assert.equal(matchesWorkParent(ASTRA_HIGH, max, { registry, now: IN_WINDOW }), false);
  assert.equal(matchesWorkParent('pi-gpt-6.3-astra-max', seat('pi-gpt-6.3-astra-max', 'pi', 'gpt-6.3-astra', 'max'), { registry, now: IN_WINDOW }), false);
  assert.equal(matchesWorkParent(ASTRA_HIGH, high, { registry, now: AT_END }), false);
  assert.equal(matchesWorkParent(ASTRA_XHIGH, xhigh, { registry, now: AT_END }), false);

  const profiles = [
    { id: ASTRA_HIGH, provider: 'pi', model: 'gpt-6.3-astra', effort: 'high' },
    { id: ASTRA_XHIGH, provider: 'pi', model: 'gpt-6.3-astra', effort: 'xhigh' },
    { id: 'neon-high', provider: 'antigravity', model: 'gemini-4-neon', effort: 'high' },
    { id: 'neon-xhigh', provider: 'antigravity', model: 'gemini-4-neon', effort: 'xhigh' },
    { id: 'carbon-high', provider: 'antigravity', model: 'gemini-4-carbon', effort: 'high' },
    { id: 'preset-helium-ds1214', preset: true, presetId: 'preset-helium-ds1214', presetParentProfile: 'neon-high' },
  ];
  assert.deepEqual(parentChoices(profiles, { registry, now: IN_WINDOW }).map((p) => p.id), [
    ASTRA_HIGH, ASTRA_XHIGH,
  ]);
  assert.deepEqual(parentChoices(profiles, { registry, now: AT_END }).map((p) => p.id), [
    'neon-high', 'neon-xhigh', 'carbon-high', 'preset-helium-ds1214',
  ]);
});

test('without an explicit large override, even critical non-design work stays High until Ultra reset', () => {
  const standard = structuredClone(registry);
  const window = standard.dispatch.astraParentWindow;
  delete window.parentLarge;
  window.untilExclusive = '2026-12-26T22:03:18Z';
  const opts = { registry: standard, now: Date.parse(window.untilExclusive) - 1 };
  for (const tier of ['L', 'Hard', 'Critical']) {
    assert.equal(planRoute({ tier, domain: 'implementation' }, opts).profile, ASTRA_HIGH);
  }
  assert.equal(routePackageProfile({ title: 'backend' }, { ...opts, size: 'XL' }).profile, ASTRA_HIGH);
  assert.equal(astraParentWindow(standard, opts.now + 1), null);
});

test('planRoute routes automatic Work parents to Astra High/XHigh inside the window and reverts at expiry', () => {
  const normal = planRoute(gradeSession({ prompt: '実装とデバッグ' }), { registry, now: IN_WINDOW });
  assert.equal(normal.profile, ASTRA_HIGH);
  assert.equal(normal.worker, 'pi-opengateway-deepseek-flash-santa-high');
  assert.equal(normal.advisor, null);
  assert.equal(normal.fallback, null);

  for (const grade of [
    gradeSession({ prompt: 'トレード分析' }),
    gradeSession({ prompt: 'デザイン' }),
    ...['L', 'Hard', 'Critical'].map(tier => ({ domain: 'implementation', tier })),
    { domain: 'design', tier: 'M', studio: true },
    { domain: 'design', tier: 'M', threeD: true },
  ]) {
    const route = planRoute(grade, { registry, now: IN_WINDOW });
    assert.equal(route.profile, ASTRA_XHIGH, JSON.stringify(grade));
    assert.equal(route.worker, 'pi-opengateway-deepseek-flash-santa-high');
    assert.equal(route.advisor, null);
  }
  assert.equal(planRoute({ domain: 'routine', tier: 'M' }, { registry, now: IN_WINDOW }).profile, ASTRA_HIGH);
  assert.equal(planRoute({ domain: 'routine', tier: 'S' }, { registry, now: IN_WINDOW }).hold, 'routine_code_only');

  // Attached visual/design/studio/3D children and design review go to Astra XHigh, never Claude.
  for (const opts of [
    { isChild: true, parentProvider: 'pi' },
    { isChild: true, parentProvider: 'pi', role: 'reviewer' },
    { isChild: true, parentProvider: 'pi', role: 'advisor' },
  ]) {
    const route = planRoute({ domain: 'design', tier: 'M' }, { registry, now: IN_WINDOW, ...opts });
    assert.equal(route.profile, ASTRA_XHIGH, JSON.stringify(opts));
  }
  assert.equal(planRoute({ domain: 'implementation', tier: 'M' }, { registry, isChild: true, role: 'reviewer', parentProvider: 'pi', now: IN_WINDOW }).profile, ASTRA_HIGH);

  // Claude subscription profiles are not standing while preserved.
  for (const id of ['opus-medium', 'opus-high', 'opus-56-xhigh', 'sonnet-high', 'mythos-high']) {
    assert.equal(isStandingProfile(id, { registry, now: IN_WINDOW }), false, id);
  }
  assert.equal(isStandingProfile(ASTRA_HIGH, { registry, now: IN_WINDOW }), true);
  assert.equal(isStandingProfile(ASTRA_XHIGH, { registry, now: IN_WINDOW }), true);

  // Exact expiry: clean reversion to standing Neon/Carbon and Claude standing behavior.
  for (const [now, expected] of [[AT_END - 1, ASTRA_HIGH], [AT_END, 'neon-high'], [AT_END + 1, 'neon-high']]) {
    assert.equal(planRoute(gradeSession({ prompt: '実装とデバッグ' }), { registry, now }).profile, expected);
  }
  assert.equal(planRoute(gradeSession({ prompt: 'トレード分析' }), { registry, now: AT_END }).profile, 'neon-xhigh');
  assert.equal(planRoute(gradeSession({ prompt: 'デザイン' }), { registry, now: AT_END }).profile, 'neon-high');
  assert.equal(isStandingProfile('opus-medium', { registry, now: AT_END }), true);
  assert.equal(isStandingProfile(ASTRA_HIGH, { registry, now: AT_END }), true);
  assert.equal(matchesWorkParent(ASTRA_HIGH, seat(ASTRA_HIGH, 'pi', 'gpt-6.3-astra', 'high'), { registry, now: AT_END }), false);

  // Effort: Max is never emitted.
  for (const grade of [gradeSession({ prompt: '実装とデバッグ' }), gradeSession({ prompt: 'トレード分析' }), gradeSession({ prompt: 'デザイン' })]) {
    const route = planRoute(grade, { registry, now: IN_WINDOW });
    assert.notEqual(route.profile, 'pi-gpt-6.3-astra-max');
    assert.ok(!String(route.profile).endsWith('-max'));
  }
});

test('session service keeps Astra parents, blocks automatic Claude with claude_preserved_window, and preserves manual/staff-chat', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'astra-window-service-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const profiles = [
    { id: ASTRA_HIGH, provider: 'pi', model: 'gpt-6.3-astra', effort: 'high' },
    { id: ASTRA_XHIGH, provider: 'pi', model: 'gpt-6.3-astra', effort: 'xhigh' },
    { id: 'neon-high', provider: 'antigravity', model: 'gemini-4-neon', effort: 'high' },
    { id: 'neon-xhigh', provider: 'antigravity', model: 'gemini-4-neon', effort: 'xhigh' },
    { id: 'carbon-high', provider: 'antigravity', model: 'gemini-4-carbon', effort: 'high' },
    { id: 'opus-medium', provider: 'claude', model: 'claude-opus-5-6', effort: 'medium' },
    { id: 'opus-high', provider: 'claude', model: 'claude-opus-5-6', effort: 'high' },
    { id: 'sonnet-high', provider: 'claude', model: 'claude-sonnet-5-6', effort: 'high' },
  ];
  const launched = [];
  const gates = [];
  const makeService = (nowMs) => createSessionService({
    homeCwd: dir,
    sessionStore: createSessionStore({ file: join(dir, `sessions-${nowMs}.json`) }),
    choices: Object.assign(() => ({ profiles, switchProfiles: profiles }), { registry: () => registry }),
    now: () => nowMs,
    quotaGate: async (request) => { gates.push(request); return { decision: 'allow', profile: request.profile }; },
    adapter: {
      supportsParent: true,
      create: async (args) => {
        launched.push(args.profile);
        return { sessionId: `work-${launched.length}`, requested: { ...profiles.find((p) => p.id === args.profile), profile: args.profile } };
      },
    },
  });
  const active = makeService(IN_WINDOW);
  const normal = await active.createSession({ deviceId: 'owner', owner: true, body: { requestId: 'win-normal', prompt: '実装とデバッグ' } });
  assert.equal(normal.session.profile, ASTRA_HIGH);
  const trading = await active.createSession({ deviceId: 'owner', owner: true, body: { requestId: 'win-trading', prompt: 'トレード分析' } });
  assert.equal(trading.session.profile, ASTRA_XHIGH);
  assert.equal(gates.at(-1).profile, ASTRA_XHIGH);
  const design = await active.createSession({ deviceId: 'owner', owner: true, body: { requestId: 'win-design', prompt: 'デザイン' } });
  assert.equal(design.session.profile, ASTRA_XHIGH);

  // Automatic/flow Claude Work is blocked with the dedicated code.
  await assert.rejects(active.createSession({
    deviceId: 'requirement-flow', flow: true,
    body: { requestId: 'win-flow-claude', profile: 'opus-medium', prompt: 'Implement feature' },
  }), { code: 'claude_preserved_window' });

  // Attached Claude child is blocked too.
  await assert.rejects(active.createSession({
    deviceId: 'owner', owner: true,
    body: { requestId: 'win-child-claude', profile: 'opus-medium', prompt: 'child work', parentId: normal.session.id },
  }), { code: 'claude_preserved_window' });

  // Explicit manual owner pick keeps its standing model_choice_invalid (not the window code).
  await assert.rejects(active.createSession({
    deviceId: 'owner', owner: true,
    body: { requestId: 'win-manual-claude', profile: 'opus-medium', prompt: 'manual' },
  }), { code: 'model_choice_invalid' });

  // Staff-chat / advisor Claude remains preserved.
  const advisor = await active.createSession({
    deviceId: 'owner', owner: true, launchRole: 'advisor',
    body: { requestId: 'win-advisor-claude', profile: 'opus-medium', prompt: 'advise' },
  });
  assert.equal(advisor.session.profile, 'opus-medium');

  // After expiry automatic work reverts to Neon.
  const expired = makeService(AT_END);
  const after = await expired.createSession({ deviceId: 'owner', owner: true, body: { requestId: 'after-normal', prompt: '実装とデバッグ' } });
  assert.equal(after.session.profile, 'neon-high');
  const afterTrading = await expired.createSession({ deviceId: 'owner', owner: true, body: { requestId: 'after-trading', prompt: 'トレード分析' } });
  assert.equal(afterTrading.session.profile, 'neon-xhigh');
});

test('flow activeFlowParents, routePackageProfile, config, prompts and runners honor the window and expiry', async () => {
  assert.deepEqual(activeFlowParents({ registry, now: IN_WINDOW }), [ASTRA_HIGH, ASTRA_XHIGH]);
  for (const size of ['S', 'M', 'L', 'XL', 'Apex']) {
    const routed = routePackageProfile({ title: 'backend', profile: 'carbon-high' }, { size, registry, now: AT_END - 1 });
    assert.equal(routed.profile, ['S', 'M'].includes(size) ? ASTRA_HIGH : ASTRA_XHIGH);
  }
  assert.deepEqual(activeFlowParents({ registry, now: AT_END }), ['neon-high', 'neon-xhigh']);

  const activeParents = activeFlowParents({ registry, now: IN_WINDOW });
  assert.equal(routePackageProfile({ title: 'Gazania｜検証', profile: 'neon-high' }, { allowedProfiles: activeParents, registry, now: IN_WINDOW }).profile, ASTRA_XHIGH);
  assert.equal(routePackageProfile({ title: 'Astrantia｜ロゴとUI刷新', profile: 'neon-high' }, { allowedProfiles: activeParents, registry, now: IN_WINDOW }).profile, ASTRA_XHIGH);
  assert.equal(routePackageProfile({ title: 'Hortensia｜一覧修正', profile: 'neon-high' }, { allowedProfiles: activeParents, registry, now: IN_WINDOW }).profile, ASTRA_HIGH);
  for (const profile of ['neon-high', 'neon-xhigh', 'carbon-high']) {
    const stale = { request: { ownerText: 'XHigh' }, allowedProfiles: ['neon-high', 'neon-xhigh', 'carbon-high'], registry, now: AT_END - 1 };
    assert.equal(routePackageProfile({ title: '全面再設計と大規模障害復旧', profile }, stale).profile, ASTRA_HIGH);
    assert.equal(routePackageProfile({ title: 'Iris UI', profile }, stale).profile, ASTRA_XHIGH);
  }
  assert.equal(routePackageProfile({ title: 'Gazania｜検証', profile: 'neon-high' }, { registry, now: AT_END }).profile, 'neon-xhigh');
  assert.equal(routePackageProfile({ title: 'Astrantia｜ロゴとUI刷新', profile: 'neon-high' }, { allowedProfiles: activeParents, registry, now: AT_END }).profile, 'neon-high');
  assert.equal(routePackageProfile({ title: 'Hortensia｜一覧修正', profile: 'neon-high' }, { allowedProfiles: activeParents, registry, now: AT_END }).profile, 'neon-high');
  assert.ok(!routePackageProfile({ title: 'Hortensia｜一覧修正', profile: 'pi-gpt-6.3-astra-max' }, { allowedProfiles: [...activeParents, 'pi-gpt-6.3-astra-max'], registry, now: IN_WINDOW }).profile.endsWith('-max'));

  const raw = {
    advisorProfiles: [{ profile: 'neon-high', enabled: true }],
    advisorWhen: { minSize: 'L', risk: ['architecture'] },
    implementation: { defaultProfile: 'neon-high', allowedProfiles: ['neon-high', 'neon-xhigh'] },
    verifier: { profile: 'laa-monet', route: 'neon-high', fallbackRoute: 'neon-xhigh' },
  };
  const activeCfg = validateFlowConfig(raw, { apiOverride: false, claudeMax: true, registry, now: IN_WINDOW });
  assert.deepEqual(activeCfg.implementation.allowedProfiles, [ASTRA_HIGH, ASTRA_XHIGH]);
  assert.equal(activeCfg.implementation.defaultProfile, ASTRA_HIGH);
  const expiredCfg = validateFlowConfig(raw, { apiOverride: false, claudeMax: true, registry, now: AT_END });
  assert.deepEqual(expiredCfg.implementation.allowedProfiles, ['neon-high', 'neon-xhigh']);
  assert.throws(() => validateFlowConfig({ ...raw, implementation: { defaultProfile: 'neon-high', allowedProfiles: ['neon-high', 'pi-gpt-6.3-astra-max'] } }, { apiOverride: false, registry, now: IN_WINDOW }), /implementation_allowedProfiles_invalid/);
  assert.throws(() => validateFlowConfig({ ...raw, implementation: { defaultProfile: 'neon-high', allowedProfiles: ['neon-high', ASTRA_HIGH] } }, { apiOverride: false, registry, now: AT_END }), /implementation_allowedProfiles_invalid/);

  const flow = { id: 'flw_window', size: 'M', risk: [], request: { title: 'テスト要件', details: '詳細', repo: null }, staff: [] };
  const activeAdv = advisorTask({ flow, config: { ...activeCfg, registry, now: IN_WINDOW } });
  assert.ok(activeAdv.prompt.includes(`${ASTRA_HIGH}, ${ASTRA_XHIGH}. Default`));
  assert.ok(activeAdv.prompt.includes('Default pi-gpt-6.3-astra-high'));
  const expiredAdv = advisorTask({ flow, config: { ...expiredCfg, registry, now: AT_END } });
  assert.ok(expiredAdv.prompt.includes('neon-high, neon-xhigh. Default neon-high'));
  assert.ok(!expiredAdv.prompt.includes(ASTRA_HIGH));

  const activeBrief = packageTask({
    pkg: { id: 'wp1', profile: ASTRA_HIGH, title: 'テスト', prompt: 'do', repo: null, owns: [], after: [], purpose: 'p', completion: 'c', scope: 's', verification: 'v' },
    design: { summary: 's' }, requirement: { title: 't', acceptance: [] },
    config: { ...activeCfg, registry, now: IN_WINDOW },
  });
  assert.ok(activeBrief.prompt.includes('Keep the assigned Astra parent'));
  const expiredBrief = packageTask({
    pkg: { id: 'wp1', profile: 'neon-high', title: 'テスト', prompt: 'do', repo: null, owns: [], after: [], purpose: 'p', completion: 'c', scope: 's', verification: 'v' },
    design: { summary: 's' }, requirement: { title: 't', acceptance: [] },
    config: { ...expiredCfg, registry, now: AT_END },
  });
  assert.ok(expiredBrief.prompt.includes('Keep the assigned Neon parent'));

  // Runners accept Astra parents inside the window and reject them after expiry.
  const sessions = { createSession: async (args) => ({ session: { id: 's1', profile: args.body.profile } }) };
  const config = () => ({ ...activeCfg, staff: { timeoutMs: 0, outputLimitBytes: 65536, hermesBin: null, toolsets: null, rosterFile: '/nonexistent' } });
  const task = { prompt: 'do', purpose: 'p', completion: 'c', scope: 's', returnTo: null };
  const activeRunners = createRunners({ config, sessions, models: () => registry, now: () => IN_WINDOW });
  const started = await activeRunners.startSession({ requestId: 'r1', projectId: 'p1', profile: ASTRA_HIGH, name: 'n', task });
  assert.equal(started.session.profile, ASTRA_HIGH);
  await assert.rejects(activeRunners.startSession({ requestId: 'pin', projectId: 'p1', profile: 'neon-high', name: 'n', task }), /model_choice_invalid/);
  const expiredRunners = createRunners({ config, sessions, models: () => registry, now: () => AT_END });
  await assert.rejects(expiredRunners.startSession({ requestId: 'r2', projectId: 'p1', profile: ASTRA_HIGH, name: 'n', task }), /model_choice_invalid/);
});
