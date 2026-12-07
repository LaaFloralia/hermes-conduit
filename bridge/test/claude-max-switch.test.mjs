import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, utimesSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import {
  claudeMaxEnabled,
  isClaudeSubscriptionProfile,
  sessionOptionsFrom,
  sessionOptionsReader,
} from '../src/sessions/options.mjs';
import {
  TIERS,
  admitRoute,
  isStandingProfile,
  planRoute,
} from '../src/sessions/auto-router.mjs';
import { quotaBlockedError } from '../src/sessions/quota-gate.mjs';
import { createSessionService } from '../src/sessions/service.mjs';
import { createSessionStore } from '../src/sessions/store.mjs';
import {
  flowConfigReader,
  loadFlowConfig,
  pickAdvisor,
  validateFlowConfig,
} from '../src/flow/config.mjs';
import { routePackageProfile } from '../src/flow/routing.mjs';
import { advisorTask, packageTask } from '../src/flow/prompts.mjs';
import { startBridge } from './helpers.mjs';

// Matches any standalone Claude-subscription profile id (opus-*, sonnet-*, mythos-*, haiku-*, fable-*),
// while NOT matching Antigravity 3p (agy-opus-*, agy-sonnet-*) or Pi API (pi-api-opus-*, pi-api-mythos-*).
const CLAUDE_SUB_ID_IN_TEXT = /(?<![a-z0-9-])(?:opus|sonnet|mythos|haiku|fable)-[a-z0-9-]+|(?<![a-z0-9-])opus-\*/i;

const ON_PROFILE_RULE_SNAPSHOT = '- "profile" is one of: neon-high, neon-xhigh, opus-medium, opus-high, opus-max, agy-opus-medium, agy-opus-high, sonnet-high, sonnet-medium, hydrogen-high, hydrogen-medium. Default neon-high. Parent package profiles stay strictly non-DSH (under temporary Gemini API override use pi-api-neon-high / pi-api-hydrogen-high; otherwise ordinary coding, wiring, UI implementation from an existing spec, verification, ops and large multi-part work -> neon-high (default); neon-xhigh ONLY for visual design/Studio/image/motion, genuinely hard optimization or architecture, or when the owner asked for XHigh in words, and such a package must set "xhighReason" to one of visual-design, hard-optimization, owner-explicit and name it in its title or purpose (the Bridge seat gate moves an unjustified neon-xhigh to neon-high); heavy Claude-side architecture/implementation -> opus-max (via laa-quota-gate); simple/light (docs, ledger, records, settings, renames, small well-specified fixes) -> agy-opus-medium, agy-opus-high when the task needs care (always the agy-opus-* id, never opus-*: laa-quota-gate substitutes opus-medium / opus-high only when Antigravity 3p is closed, Hydrogen only when both are closed), Japanese drafting -> hydrogen-high, mythos-high only when the design states why the package is non-confidential hard design or important design direction (manual seat, CVP boundary, no substitute)). Implementation parents may spawn child-only SWE-2.1 (swe-high) + DSH (deepseek-flash-high, LAA_DSH_TOOLS_PROFILE=worker, non-private tasks only; never dsh-refuseless, never DSH parents or flow packages, never retired seats).';

const ON_R3_SNAPSHOT = '- R3: Seat by difficulty with effort stated; fallback Claude <-> Google only (or Pi(API) when override active), never DeepSeek parent.';
const ON_R4_SNAPSHOT = '- R4 / J57 (dec_329268062cd96875): Until 2026-12-08 PT (2026-12-09 17:00 JST), at most one SWE-2.1 child per Session (P0 priority, default High, global cap 2, overflow to Hydrogen/Antigravity 3p). After 2026-12-08 PT, mandatory SWE-2.1 retires (0 auto SWE-2.1): children default to Opus Medium (agy-opus-medium -> opus-medium -> Hydrogen via laa-quota-gate under Neon parents; opus-medium under Claude parents, Rule G), High only for hard subtasks, Neon XHigh for design ($0/day; Devin Pro manual-only through 12-27 then Free 12-28). Read back provider, model, effort of every start.';

function makeRegistry({ claudeMax = true, keepPickerClaudeRows = false, includeAgy3p = true } = {}) {
  const claudeRows = [
    { harnessId: 'claude', model: 'claude-opus-5-5', profiles: ['opus-medium', 'opus-high', 'opus-max'], defaultEffort: 'medium', surfaces: ['session', 'chat'] },
    { harnessId: 'claude', model: 'claude-mythos-5-2', profiles: ['mythos-high'], defaultEffort: 'high', surfaces: ['session', 'chat'] },
    { harnessId: 'claude', model: 'claude-sonnet-5-5', profiles: ['sonnet-medium', 'sonnet-high'], defaultEffort: 'medium', surfaces: ['session', 'chat'] },
  ];
  const agyRows = [
    { harnessId: 'antigravity', model: 'gemini-4-neon', profiles: ['neon-high', 'neon-xhigh'], defaultEffort: 'high', surfaces: ['session', 'chat'] },
    { harnessId: 'antigravity', model: 'gemini-4-hydrogen', profiles: ['hydrogen-low', 'hydrogen-medium', 'hydrogen-high'], defaultEffort: 'high', surfaces: ['session', 'chat'] },
    ...(includeAgy3p
      ? [{ harnessId: 'antigravity', model: 'claude-opus-5-5', profiles: ['agy-opus-medium', 'agy-opus-high'], defaultEffort: 'medium', surfaces: ['session'] }]
      : []),
  ];
  return {
    availability: {
      claudeMax: {
        enabled: claudeMax,
        harnesses: ['claude'],
      },
    },
    pools: {
      'claude-ultra': { status: claudeMax ? 'active' : 'stopped', group: claudeMax ? 'main' : 'ended', harnesses: ['claude'] },
      'google-ai-ultra': { status: 'active', group: 'main', harnesses: ['antigravity'] },
    },
    models: {
      'claude-opus-5-5': { label: 'Claude Opus 5.5', modelId: 'claude-opus-5-5' },
      'claude-mythos-5-2': { label: 'Claude Mythos 5.2', modelId: 'claude-mythos-5-2' },
      'claude-sonnet-5-5': { label: 'Claude Sonnet 5.5', modelId: 'claude-sonnet-5-5' },
      'gemini-4-neon': { label: 'Gemini 4 Neon', modelId: 'gemini-4-neon' },
      'gemini-4-hydrogen': { label: 'Gemini 4 Hydrogen', modelId: 'gemini-4-hydrogen' },
    },
    profiles: {
      'opus-medium': { model: 'claude-opus-5-5', harness: 'claude', effort: 'medium', pool: 'claude-ultra' },
      'opus-high': { model: 'claude-opus-5-5', harness: 'claude', effort: 'high', pool: 'claude-ultra' },
      'opus-max': { model: 'claude-opus-5-5', harness: 'claude', effort: 'max', pool: 'claude-ultra' },
      'mythos-high': { model: 'claude-mythos-5-2', harness: 'claude', effort: 'high', manual: true, pool: 'claude-ultra' },
      'sonnet-medium': { model: 'claude-sonnet-5-5', harness: 'claude', effort: 'medium', pool: 'claude-ultra' },
      'sonnet-high': { model: 'claude-sonnet-5-5', harness: 'claude', effort: 'high', pool: 'claude-ultra' },
      'neon-high': { model: 'gemini-4-neon', harness: 'antigravity', effort: 'high', pool: 'google-ai-ultra' },
      'neon-xhigh': { model: 'gemini-4-neon', harness: 'antigravity', effort: 'xhigh', pool: 'google-ai-ultra' },
      'hydrogen-low': { model: 'gemini-4-hydrogen', harness: 'antigravity', effort: 'low', pool: 'google-ai-ultra' },
      'hydrogen-medium': { model: 'gemini-4-hydrogen', harness: 'antigravity', effort: 'medium', pool: 'google-ai-ultra' },
      'hydrogen-high': { model: 'gemini-4-hydrogen', harness: 'antigravity', effort: 'high', pool: 'google-ai-ultra' },
      'agy-opus-medium': { model: 'claude-opus-5-5', harness: 'antigravity', effort: 'medium', pool: 'google-ai-ultra' },
      'agy-opus-high': { model: 'claude-opus-5-5', harness: 'antigravity', effort: 'high', pool: 'google-ai-ultra' },
    },
    entrances: [
      { kind: 'work', status: 'active', work: { provider: 'antigravity', model: '{{id:claude-opus-5-5}}', thinking: null } },
      ...(claudeMax ? [{ kind: 'work', status: 'active', work: { provider: 'claude', model: '{{id:claude-opus-5-5}}', thinking: 'medium' } }] : []),
    ],
    employees: {
      providers: {
        claude: 'claude-subscription-directsdk-experimental',
        antigravity: 'laa-agy',
      },
    },
    dispatch: {
      parentDefaults: claudeMax
        ? { claude: 'opus-medium', hermes: 'neon-high', antigravity: 'neon-high' }
        : { hermes: 'neon-high', antigravity: 'neon-high' },
      quotaFallback: {
        profile: claudeMax ? 'opus-high' : 'hydrogen-high',
        byPool: {
          'google-ai-ultra': { profile: claudeMax ? 'opus-high' : 'hydrogen-high' },
        },
      },
      preFlightGate: {
        agy3pClaudeSubstitute: claudeMax
          ? { 'agy-opus-medium': 'opus-medium', 'agy-opus-high': 'opus-high' }
          : {},
      },
    },
    workLedger: {
      advise: claudeMax ? ['opus-max', 'opus-high', 'mythos-high'] : ['neon-xhigh'],
      singleShot: claudeMax ? 'mythos-high' : 'neon-xhigh',
    },
    picker: {
      defaultProfile: 'neon-high',
      harnesses: [
        { id: 'hermes', name: 'Hermes', order: 0 },
        { id: 'antigravity', name: 'Google AI Ultra', order: 1 },
        { id: 'claude', name: 'Claude Max', order: 2 },
      ],
      models: [...((claudeMax || keepPickerClaudeRows) ? claudeRows : []), ...agyRows],
    },
  };
}

test('claudeMax=on: snapshots for prompt profile rules, package rules, flow config, and routing match pre-change output exactly', () => {
  const liveTable = JSON.parse(readFileSync('/Users/laa/hq/harness/models.json', 'utf8'));
  assert.equal(claudeMaxEnabled(liveTable), true);
  const opts = sessionOptionsFrom(liveTable);
  assert.equal(opts.defaultProfile, 'neon-high');
  assert.ok(opts.profiles.some((p) => p.id === 'opus-medium'));
  assert.ok(opts.profiles.some((p) => p.id === 'agy-opus-medium'));

  const cfg = loadFlowConfig({ file: '/Users/laa/hq/harness/requirement-flow.json', apiOverride: false, claudeMax: true });
  assert.equal(cfg.claudeMax, true);
  assert.equal(pickAdvisor(cfg), 'neon-xhigh');
  assert.equal(pickAdvisor(cfg, { after: 'neon-xhigh' }), 'opus-max');
  assert.deepEqual(cfg.implementation.allowedProfiles, [
    'neon-high', 'neon-xhigh', 'opus-medium', 'opus-high', 'opus-max',
    'agy-opus-medium', 'agy-opus-high', 'sonnet-high', 'sonnet-medium',
    'hydrogen-high', 'hydrogen-medium',
  ]);
  assert.equal(cfg.verifier.fallbackRoute, 'opus-medium');

  const flow = { id: 'flw_snap', size: 'M', risk: [], request: { title: 'テスト要件', details: '詳細', repo: null }, staff: [] };
  const adv = advisorTask({ flow, config: cfg });
  const ruleLine = adv.prompt.split('\n').find((line) => line.startsWith('- "profile" is one of:'));
  assert.equal(ruleLine, ON_PROFILE_RULE_SNAPSHOT);

  const brief = packageTask({
    pkg: { id: 'wp1', profile: 'neon-high', title: 'テスト', prompt: 'do', repo: null, owns: [], after: [], purpose: 'p', completion: 'c', scope: 's', verification: 'v' },
    design: { summary: 's' },
    requirement: { title: 't', acceptance: [] },
    config: cfg,
  });
  assert.ok(brief.prompt.includes(ON_R3_SNAPSHOT));
  assert.ok(brief.prompt.includes(ON_R4_SNAPSHOT));

  assert.deepEqual(planRoute({ domain: 'architecture', tier: 'S' }, { claudeMax: true }), { profile: 'agy-opus-medium', fallback: 'opus-medium', worker: null, advisor: null });
  assert.deepEqual(planRoute({ domain: 'security', tier: 'S' }, { claudeMax: true }), { profile: 'sonnet-medium', fallback: 'hydrogen-medium', worker: null, advisor: null });
  assert.deepEqual(planRoute({ domain: 'implementation', tier: 'Hard' }, { claudeMax: true }), { profile: 'neon-xhigh', fallback: 'opus-high', worker: 'W3', advisor: 'mythos-high' });
  assert.deepEqual(routePackageProfile({ title: 'Bridge｜テスト', profile: 'neon-xhigh' }, { allowedProfiles: cfg.implementation.allowedProfiles, claudeMax: true }), { profile: 'neon-high', rule: 'xhigh_unjustified', from: 'neon-xhigh' });
});

test('claudeMax=off: sessionOptionsFrom and retainedProfile exclude all Claude-subscription profiles even if picker rows remain', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'claude-off-options-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));

  for (const keepPickerClaudeRows of [false, true]) {
    const reg = makeRegistry({ claudeMax: false, keepPickerClaudeRows });
    if (keepPickerClaudeRows) reg.picker.defaultProfile = 'opus-medium';
    const opts = sessionOptionsFrom(reg);
    assert.equal(opts.defaultProfile, 'neon-high');
    assert.ok(!opts.profiles.some((p) => isClaudeSubscriptionProfile(p.id, reg)), `no Claude sub profiles (keepRows=${keepPickerClaudeRows})`);
    assert.ok(!opts.switchProfiles.some((p) => isClaudeSubscriptionProfile(p.id, reg)));
    assert.ok(!opts.models.some((m) => m.provider === 'claude'));
    assert.ok(!opts.harnesses.some((h) => h.id === 'claude'));
    assert.ok(!opts.chat.models.some((m) => m.provider === 'claude'));
    assert.ok(opts.profiles.some((p) => p.id === 'agy-opus-medium'), 'Antigravity 3p agy-opus-medium stays');
    assert.ok(opts.profiles.some((p) => p.id === 'agy-opus-high'), 'Antigravity 3p agy-opus-high stays');
    assert.ok(opts.profiles.some((p) => p.id === 'hydrogen-high'));
  }

  // Legacy (non-picker) table also respects claudeMax=false and never defaults to opus-high.
  const legacyOff = makeRegistry({ claudeMax: false });
  delete legacyOff.picker;
  const legacyOpts = sessionOptionsFrom(legacyOff);
  assert.equal(legacyOpts.defaultProfile, 'neon-high');
  assert.ok(!legacyOpts.profiles.some((p) => p.provider === 'claude'));
  assert.ok(legacyOpts.profiles.some((p) => p.id === 'agy-opus-medium'));

  // retainedProfile refuses Claude-subscription profiles when claudeMax is off.
  const modelsFile = join(dir, 'models.json');
  writeFileSync(modelsFile, JSON.stringify(makeRegistry({ claudeMax: false, keepPickerClaudeRows: true })));
  const reader = sessionOptionsReader({ file: modelsFile });
  assert.equal(reader.claudeMax(), false);
  assert.equal(reader.retainedProfile('opus-medium', { savedPin: true }), null);
  assert.equal(reader.retainedProfile('opus-high', { sameProfileResume: true }), null);
  assert.equal(reader.retainedProfile('mythos-high', { savedPin: true }), null);
  assert.equal(reader.retainedProfile('neon-high', { savedPin: true })?.id, 'neon-high');

  // HTTP /v1/session-options against a switch-off modelsFile exposes zero Claude-subscription profiles.
  const bridge = await startBridge({ sessions: { modelsFile } });
  t.after(() => bridge.close());
  const token = await bridge.token(['sessions:read']);
  const res = await bridge.request('/v1/session-options?catalogOnly=true', { token });
  assert.equal(res.status, 200);
  assert.equal(res.body.data.defaultProfile, 'neon-high');
  assert.ok(!res.body.data.profiles.some((p) => p.provider === 'claude' || isClaudeSubscriptionProfile(p.id)));
  assert.ok(res.body.data.profiles.some((p) => p.id === 'agy-opus-medium'));
});

test('claudeMax=off: auto-router never emits Claude-subscription profiles, resolves advisers to neon-xhigh, and falls back agy-opus -> Hydrogen', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'claude-off-router-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const offRegistry = makeRegistry({ claudeMax: false });
  const domains = ['architecture', 'implementation', 'design', 'japanese', 'research', 'security', 'routine'];

  for (const id of ['opus-medium', 'opus-high', 'opus-max', 'sonnet-medium', 'sonnet-high', 'mythos-high']) {
    assert.equal(isStandingProfile(id, { claudeMax: false }), false, `${id} must not be standing when off`);
  }
  for (const id of ['neon-high', 'neon-xhigh', 'hydrogen-medium', 'hydrogen-high', 'agy-opus-medium', 'agy-opus-high']) {
    assert.equal(isStandingProfile(id, { claudeMax: false }), true, `${id} stays standing when off`);
  }

  for (const domain of domains) {
    for (const tier of TIERS) {
      const plan = planRoute({ domain, tier }, { claudeMax: false, registry: offRegistry });
      if (plan.hold) continue;
      for (const [field, value] of Object.entries({ profile: plan.profile, fallback: plan.fallback, worker: plan.worker, advisor: plan.advisor })) {
        if (!value) continue;
        assert.equal(isClaudeSubscriptionProfile(value), false, `${domain}/${tier} ${field}=${value}`);
      }
      assert.ok(isStandingProfile(plan.profile, { claudeMax: false }), `${domain}/${tier} profile=${plan.profile}`);
      if (plan.fallback) assert.ok(isStandingProfile(plan.fallback, { claudeMax: false }), `${domain}/${tier} fallback=${plan.fallback}`);
      if (plan.advisor) assert.ok(['neon-xhigh', 'neon-high'].includes(plan.advisor), `${domain}/${tier} advisor=${plan.advisor}`);
    }
  }

  // Simple implementation/architecture start on agy-opus-medium with Hydrogen fallback.
  assert.deepEqual(planRoute({ domain: 'implementation', tier: 'S' }, { claudeMax: false, registry: offRegistry }), {
    profile: 'agy-opus-medium', fallback: 'hydrogen-high', worker: null, advisor: null,
  });
  assert.deepEqual(planRoute({ domain: 'design', tier: 'L' }, { claudeMax: false, registry: offRegistry }), {
    profile: 'neon-xhigh', fallback: null, worker: 'agy-opus-medium', advisor: 'neon-xhigh',
  });
  assert.deepEqual(planRoute({ domain: 'implementation', tier: 'Hard' }, { claudeMax: false, registry: offRegistry }), {
    profile: 'neon-xhigh', fallback: 'hydrogen-high', worker: 'W3', advisor: 'neon-xhigh',
  });
  assert.equal(planRoute({ domain: 'security', tier: 'S' }, { claudeMax: false, registry: offRegistry }).profile, 'hydrogen-high');

  // Children: Claude parent holds; Google parent uses agy-opus -> Hydrogen / Neon, design -> neon-xhigh.
  assert.equal(planRoute({ domain: 'implementation', tier: 'M' }, { isChild: true, parentProvider: 'claude', claudeMax: false }).hold, 'child_transport_unavailable');
  assert.deepEqual(planRoute({ domain: 'implementation', tier: 'M' }, { isChild: true, parentProvider: 'antigravity', claudeMax: false, registry: offRegistry }), {
    profile: 'agy-opus-medium', fallback: 'hydrogen-high', worker: null, advisor: null,
  });
  assert.deepEqual(planRoute({ domain: 'implementation', tier: 'Hard' }, { isChild: true, parentProvider: 'laa-agy', claudeMax: false, registry: offRegistry }), {
    profile: 'agy-opus-high', fallback: 'neon-high', worker: null, advisor: null,
  });
  assert.deepEqual(planRoute({ domain: 'design', tier: 'L' }, { isChild: true, parentProvider: 'antigravity', claudeMax: false, registry: offRegistry }), {
    profile: 'neon-xhigh', fallback: null, worker: null, advisor: null,
  });

  // admitRoute: when 3p is exhausted or unoffered, simple task falls back to hydrogen-high.
  const raw = { schema: 'laa.quota-gate.v1' };
  const simplePlan = planRoute({ domain: 'implementation', tier: 'S' }, { claudeMax: false, registry: offRegistry });
  const exhausted = await admitRoute(simplePlan, {
    offered: (id) => ({ id, provider: 'antigravity' }),
    quotaError: quotaBlockedError,
    check: async (id) => (id === 'agy-opus-medium' ? { decision: 'block', reason: 'agy_3p_exhausted', raw } : { decision: 'allow' }),
  });
  assert.equal(exhausted.offered.id, 'hydrogen-high');
  assert.equal(exhausted.substitution.reason, 'agy_3p_exhausted');

  const no3p = await admitRoute(simplePlan, {
    offered: (id) => (id === 'hydrogen-high' ? { id, provider: 'antigravity' } : null),
    quotaError: quotaBlockedError,
    check: async () => ({ decision: 'allow' }),
  });
  assert.equal(no3p.offered.id, 'hydrogen-high');
  assert.equal(no3p.substitution.reason, 'agy_3p_not_offered');

  // End-to-end session service with switch-off modelsFile: auto-routes to agy-opus-medium, rejects opus-medium.
  const modelsFile = join(dir, 'models-off.json');
  writeFileSync(modelsFile, JSON.stringify(offRegistry));
  const choices = sessionOptionsReader({ file: modelsFile });
  const launched = [];
  const service = createSessionService({
    homeCwd: dir,
    sessionStore: createSessionStore({ file: join(dir, 'sessions.json') }),
    choices,
    quotaGate: async () => ({ decision: 'allow' }),
    adapter: {
      supportsParent: true,
      create: async (req) => {
        launched.push(req.profile);
        return { sessionId: `work-${launched.length}`, requested: { profile: req.profile, provider: 'antigravity', model: 'claude-opus-5-5', effort: 'medium' } };
      },
    },
  });
  const auto = await service.createSession({ body: { requestId: 'auto-1', prompt: 'patch x.mjs' }, deviceId: 'owner', owner: true });
  assert.equal(auto.session.profile, 'agy-opus-medium');
  assert.equal(auto.session.autoRoute.advisor, null);
  await assert.rejects(
    service.createSession({ body: { requestId: 'explicit-opus', profile: 'opus-medium', prompt: 'hi' }, deviceId: 'owner', owner: true }),
    { status: 400, code: 'model_choice_invalid' },
  );
  await assert.rejects(
    service.createSession({ body: { requestId: 'explicit-mythos', profile: 'mythos-high', prompt: 'hi' }, deviceId: 'owner', owner: true }),
    { status: 400, code: 'model_choice_invalid' },
  );
});

test('claudeMax=off: flow config loader, seat gate, and prompts contain zero Claude-subscription profiles', (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'claude-off-flow-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const modelsFile = join(dir, 'models.json');
  const flowOverride = join(dir, 'requirement-flow.json');

  // Write switch-off registry fixture AND leave override with live HQ requirement-flow.json (still listing Claude seats).
  writeFileSync(modelsFile, JSON.stringify(makeRegistry({ claudeMax: false })));
  writeFileSync(flowOverride, readFileSync('/Users/laa/hq/harness/requirement-flow.json', 'utf8'));

  const cfgOff = loadFlowConfig({ file: flowOverride, modelsFile, apiOverride: false });
  assert.equal(cfgOff.claudeMax, false);
  assert.deepEqual(cfgOff.problems, []);
  assert.equal(pickAdvisor(cfgOff), 'neon-xhigh');
  assert.deepEqual(cfgOff.advisorProfiles.map((a) => [a.profile, a.enabled]), [
    ['neon-xhigh', true],
    ['neon-high', true],
  ]);
  assert.equal(cfgOff.implementation.defaultProfile, 'neon-high');
  assert.deepEqual(cfgOff.implementation.allowedProfiles, [
    'neon-high', 'neon-xhigh', 'agy-opus-medium', 'agy-opus-high', 'hydrogen-high', 'hydrogen-medium',
  ]);
  assert.equal(cfgOff.verifier.route, 'neon-high');
  assert.equal(cfgOff.verifier.fallbackRoute, 'agy-opus-medium');
  assert.equal(CLAUDE_SUB_ID_IN_TEXT.test(JSON.stringify(cfgOff)), false, 'loaded flow config must contain zero Claude-subscription ids');

  // Round-trip through validateFlowConfig works (CONFIG_KEYS accepts claudeMax).
  const roundTripped = validateFlowConfig(JSON.parse(JSON.stringify(cfgOff)), { apiOverride: false, claudeMax: false });
  assert.equal(roundTripped.claudeMax, false);
  assert.equal(pickAdvisor(roundTripped), 'neon-xhigh');

  // flowConfigReader reloads automatically when models.json switches from ON to OFF.
  const modelsToggle = join(dir, 'models-toggle.json');
  writeFileSync(modelsToggle, JSON.stringify(makeRegistry({ claudeMax: true })));
  const reader = flowConfigReader({ file: flowOverride, modelsFile: modelsToggle });
  assert.equal(reader().claudeMax, true);
  assert.ok(reader().implementation.allowedProfiles.includes('opus-medium'));
  writeFileSync(modelsToggle, JSON.stringify(makeRegistry({ claudeMax: false })));
  const future = new Date(Date.now() + 5000);
  utimesSync(modelsToggle, future, future);
  const reloaded = reader();
  assert.equal(reloaded.claudeMax, false);
  assert.equal(CLAUDE_SUB_ID_IN_TEXT.test(JSON.stringify(reloaded)), false);

  // Seat gate under claudeMax=off: unjustified neon-xhigh -> neon-high stays unchanged;
  // simple packages -> agy-opus-medium, or hydrogen-high when 3p is not allowed;
  // any legacy Claude-subscription profile is rewritten off Claude.
  const offAllowed = cfgOff.implementation.allowedProfiles;
  const offNo3p = ['neon-high', 'neon-xhigh', 'hydrogen-high', 'hydrogen-medium'];
  assert.deepEqual(routePackageProfile({ title: 'Bridge｜実装と検証', profile: 'neon-xhigh' }, { allowedProfiles: offAllowed, claudeMax: false }), {
    profile: 'neon-high', rule: 'xhigh_unjustified', from: 'neon-xhigh',
  });
  assert.equal(routePackageProfile({ title: 'HP｜ブランド配色デザイン刷新', profile: 'neon-xhigh' }, { allowedProfiles: offAllowed, claudeMax: false }).profile, 'neon-xhigh');
  assert.deepEqual(routePackageProfile({ title: 'HQ文書｜記録整理', profile: 'neon-high' }, { allowedProfiles: offAllowed, claudeMax: false }), {
    profile: 'agy-opus-medium', rule: 'light_to_opus', from: 'neon-high',
  });
  assert.deepEqual(routePackageProfile({ title: 'HQ文書｜記録整理', profile: 'neon-high' }, { allowedProfiles: offNo3p, claudeMax: false }), {
    profile: 'hydrogen-high', rule: 'light_to_hydrogen', from: 'neon-high',
  });
  assert.deepEqual(routePackageProfile({ title: '小さい修正', profile: 'neon-high' }, { allowedProfiles: offNo3p, synthesized: true, claudeMax: false }), {
    profile: 'hydrogen-high', rule: 'small_flow_to_hydrogen', from: 'neon-high',
  });
  for (const [from, expected] of [
    ['mythos-high', 'neon-xhigh'],
    ['opus-max', 'agy-opus-high'],
    ['opus-high', 'agy-opus-high'],
    ['opus-medium', 'agy-opus-medium'],
    ['sonnet-medium', 'agy-opus-medium'],
  ]) {
    const out = routePackageProfile({ title: 'HQ文書｜整理', profile: from }, { allowedProfiles: offAllowed, claudeMax: false });
    assert.equal(out.profile, expected, `off seat gate for ${from}`);
    assert.equal(isClaudeSubscriptionProfile(out.profile), false);
  }
  assert.equal(routePackageProfile({ title: 'HQ文書｜整理', profile: 'opus-medium' }, { allowedProfiles: offNo3p, claudeMax: false }).profile, 'hydrogen-high');

  // Flow prompts under claudeMax=off: zero Claude-subscription ids in advisorTask and packageTask.
  const flow = { id: 'flw_off', size: 'M', risk: [], request: { title: 'テスト要件', details: '詳細', repo: null }, staff: [] };
  const advOff = advisorTask({ flow, config: cfgOff });
  assert.equal(CLAUDE_SUB_ID_IN_TEXT.test(advOff.prompt), false, `advisorTask off prompt leaked Claude id:\n${advOff.prompt}`);
  assert.ok(advOff.prompt.includes('neon-high, neon-xhigh, agy-opus-medium, agy-opus-high, hydrogen-high, hydrogen-medium'));
  assert.ok(advOff.prompt.includes('the Bridge seat gate moves an unjustified neon-xhigh to neon-high'));
  assert.ok(advOff.prompt.includes('laa-quota-gate substitutes Hydrogen when Antigravity 3p is closed'));

  const cfgOffNo3p = { ...cfgOff, implementation: { defaultProfile: 'neon-high', allowedProfiles: offNo3p } };
  const advOffNo3p = advisorTask({ flow, config: cfgOffNo3p });
  assert.equal(CLAUDE_SUB_ID_IN_TEXT.test(advOffNo3p.prompt), false);
  assert.ok(!advOffNo3p.prompt.includes('agy-opus-'));
  assert.ok(advOffNo3p.prompt.includes('hydrogen-high'));

  const briefOff = packageTask({
    pkg: { id: 'wp1', profile: 'neon-high', title: 'テスト', prompt: 'do', repo: null, owns: [], after: [], purpose: 'p', completion: 'c', scope: 's', verification: 'v' },
    design: { summary: 's' },
    requirement: { title: 't', acceptance: [] },
    config: cfgOff,
  });
  assert.equal(CLAUDE_SUB_ID_IN_TEXT.test(briefOff.prompt), false, `packageTask off prompt leaked Claude id:\n${briefOff.prompt}`);
  assert.ok(briefOff.prompt.includes('agy-opus-medium -> hydrogen-high'));
  assert.ok(!briefOff.prompt.includes('CVP boundary'));
});

test('claudeMax=off: cloned real HQ models.json with claudeMax=false yields zero Claude-subscription offers, routes, or flow config entries', (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'claude-off-live-clone-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const live = JSON.parse(readFileSync('/Users/laa/hq/harness/models.json', 'utf8'));
  const off = structuredClone(live);
  off.availability.claudeMax.enabled = false;
  off.pools['claude-ultra'].status = 'stopped';
  off.pools['claude-ultra'].group = 'ended';
  off.workLedger.advise = ['neon-xhigh'];
  off.workLedger.singleShot = 'neon-xhigh';
  off.dispatch.quotaFallback.profile = 'hydrogen-high';
  off.dispatch.quotaFallback.byPool['google-ai-ultra'].profile = 'hydrogen-high';

  const modelsFile = join(dir, 'models-off.json');
  writeFileSync(modelsFile, JSON.stringify(off));

  const opts = sessionOptionsFrom(off);
  assert.equal(opts.defaultProfile, 'neon-high');
  assert.ok(!opts.profiles.some((p) => p.provider === 'claude' || isClaudeSubscriptionProfile(p.id, off)));
  assert.ok(!opts.harnesses.some((h) => h.id === 'claude'));
  assert.ok(!opts.chat.models.some((m) => m.provider === 'claude'));
  assert.ok(opts.profiles.some((p) => p.id === 'agy-opus-medium'));
  assert.ok(opts.profiles.some((p) => p.id === 'agy-opus-high'));

  const cfg = loadFlowConfig({ file: '/Users/laa/hq/harness/requirement-flow.json', modelsFile, apiOverride: false });
  assert.equal(cfg.claudeMax, false);
  assert.equal(pickAdvisor(cfg), 'neon-xhigh');
  assert.equal(CLAUDE_SUB_ID_IN_TEXT.test(JSON.stringify(cfg)), false);
  const adv = advisorTask({
    flow: { id: 'flw_live_clone', size: 'M', risk: [], request: { title: 'テスト', details: '詳細', repo: null }, staff: [] },
    config: cfg,
  });
  assert.equal(CLAUDE_SUB_ID_IN_TEXT.test(adv.prompt), false);
});

