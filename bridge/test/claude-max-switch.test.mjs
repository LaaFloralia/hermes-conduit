import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, utimesSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import {
  claudeMaxEnabled,
  isClaudeSubscriptionProfile,
  piGoogleMandatory,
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

const ON_SEAT_POLICY_SNAPSHOT = '- Resolve child seats via `hq/harness/models.py --resolve <role>` and verify live headroom with `laa-quota-gate` before spawning (enforce Rule G and active concurrency caps; never spawn forbidden parent seats or retired providers). Read back provider, model, and effort of every start.';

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

// Other manual parent providers do not re-enable a Claude subscription, chat,
// an automatic fallback or a new Carbon effort. Devin and Local LLM are retired
// from Hortensia picker routes (2026-12-14). Keep these boundaries explicit.
function assertIndependentPickerRoutes(opts) {
  assert.ok(!opts.profiles.some(p => p.provider === 'devin' || p.provider === 'pi-local' || p.provider === 'local'));
  assert.ok(!opts.harnesses.some(h => h.id === 'devin' || h.id === 'pi-local' || h.id === 'local'));
  assert.ok(!opts.profiles.some(p => p.model === 'claude-opus-5-5'));
  const ultra = opts.profiles.filter(p => p.id.startsWith('agy-opus-'));
  assert.deepEqual(ultra.map(p => p.id), ['agy-opus-56-medium', 'agy-opus-56-high']);
  assert.ok(ultra.every(p => p.provider === 'antigravity' && p.model === 'claude-opus-5-6'
    && p.manual && !p.metered && p.label.includes('Google AI Ultra')));
  assert.ok(!opts.chat.models.some(m => m.provider === 'antigravity' && m.model === 'claude-opus-5-6'));
  assert.ok(!opts.chat.models.some(m => m.model === 'claude-opus-5-5' || m.provider === 'devin' || m.provider === 'pi-local'));
  assert.deepEqual(opts.profiles.filter(p => p.id.startsWith('carbon-')).map(p => p.id), ['carbon-high']);
  const chatCarbon = opts.chat.models.find(m => m.provider === 'antigravity' && m.model === 'gemini-4-carbon');
  assert.ok(chatCarbon);
  assert.deepEqual(chatCarbon.efforts, ['low', 'medium', 'high']);
}

test('Claude Max uses Pi for every Work model and preset, including cold and legacy probes', () => {
  const liveTable = JSON.parse(readFileSync('/Users/laa/hq/harness/models.json', 'utf8'));
  const opts = sessionOptionsFrom(liveTable);
  for (const options of [opts, sessionOptionsFrom(liveTable, id => ({ harness: id, available: true }))]) {
    assert.ok(!options.harnesses.some(h => h.id === 'claude'));
    assert.ok(options.harnesses.some(h => h.id === 'pi' && h.kind === 'pi'));
    const rows = options.models.filter(row => row.provider === 'claude');
    assert.deepEqual(rows.filter(row => !row.preset).map(row => row.model), ['claude-opus-5-6', 'claude-sonnet-5-6']);
    assert.equal(rows.filter(row => row.preset).length, 1);
    assert.ok(rows.every(row => row.harnessId === 'pi' && row.harness === 'pi'));
    for (const profiles of [options.profiles, options.switchProfiles]) {
      const max = profiles.filter(p => p.provider === 'claude');
      assert.ok(max.length >= rows.length);
      assert.ok(max.every(p => p.harness === 'pi' && !p.fast && !p.fastHarness));
    }
    assert.ok(options.chat.models.filter(m => m.provider === 'claude').every(m => m.harnessId === 'hermes'));
  }
});

test('live HQ models.json (Claude Max subscription, DS workers and Colab): flow config, routing, and picker invariants', (t) => {
  const original = process.env.LAA_GOOGLE_STATE;
  const originalGpt = process.env.LAA_GPT_STATE;
  process.env.LAA_GOOGLE_STATE = 'exhausted';
  process.env.LAA_GPT_STATE = 'exhausted';
  t.after(() => {
    if (original === undefined) delete process.env.LAA_GOOGLE_STATE; else process.env.LAA_GOOGLE_STATE = original;
    if (originalGpt === undefined) delete process.env.LAA_GPT_STATE; else process.env.LAA_GPT_STATE = originalGpt;
  });
  const liveTable = JSON.parse(readFileSync('/Users/laa/hq/harness/models.json', 'utf8'));
  assert.equal(claudeMaxEnabled(liveTable), true);
  const opts = sessionOptionsFrom(liveTable);
  // req_956108db291e / req_891ce1e1da64: Opus 5.6 is banned as normal Work Parent (default Neon);
  // Claude API ($100 cap) and Devin Cloud ($200 cap) are active manual picker entries.
  assert.equal(opts.defaultProfile, 'neon-high');
  assertIndependentPickerRoutes(opts);
  assert.deepEqual(opts.chat.models.filter(m => m.provider === 'claude').map(m => m.model), ['claude-opus-5-6', 'claude-sonnet-5-6']);
  assert.ok(opts.chat.models.filter(m => m.provider === 'claude').every(m => m.chatProvider === 'laa-pi'));
  assert.ok(!opts.harnesses.some((h) => h.id === 'devin'));
  assert.ok(!opts.harnesses.some(h => h.id === 'claude'));
  assert.ok(opts.profiles.some((p) => p.provider === 'pi-claude-api' && p.manual === true && p.metered === true));
  assert.ok(opts.profiles.some((p) => p.provider === 'devin-cloud' && p.manual === true && p.metered === true));
  assert.ok(!opts.profiles.some((p) => p.id.startsWith('agy-sonnet-')));
  assert.ok(opts.profiles.some((p) => p.id === 'pi-gpt-6.3-astra-high'));
  assert.ok(!opts.profiles.some((p) => p.id === 'dots-max' || p.provider === 'dots'), 'Dots is retired from Hortensia');
  assert.ok(!opts.switchProfiles.some((p) => p.id === 'dots-max'));
  // Owner 2026-12-21 (uid=1eab3ec8a5a4493dbdfaea82a092371a): active Colab best-practice models
  // (Muse Glimmer 1.5 30B Standard & CHiPS-Abliterated) are published on Session + Chat pickers;
  // legacy Colab Qwen4/Gemma4/Huihui remain excluded from Session picker.
  assert.ok(opts.profiles.some((p) => p.id === 'pi-colab-muse-glimmer-std-medium'), 'Muse Glimmer Standard must be present in Session picker');
  assert.ok(opts.profiles.some((p) => p.id === 'pi-colab-muse-glimmer-chips-medium'), 'Muse Glimmer CHiPS-Abliterated must be present in Session picker');
  assert.ok(!opts.profiles.some((p) => p.id === 'pi-colab-qwen4-huihui-medium'), 'removed Huihui Colab profile must stay absent');
  const uncensoredSession = opts.profiles.filter((p) => p.uncensored === true);
  assert.deepEqual(uncensoredSession.map((p) => [p.id, p.provider, p.model, p.manual, p.nonConfidential]), [
    ['pi-deepseek-1214-abliterated-high', 'pi-refuseless', 'deepseek-v4.1-flash-abliterated', true, true],
    ['pi-deepseek-1214-abliterated-fast-high', 'pi-refuseless', 'deepseek-v4.1-flash-abliterated-fast', true, true],
    ['pi-colab-muse-glimmer-chips-medium', 'pi-colab-llm', 'laa-colab-open-llm-muse-glimmer-chips', true, true],
    ['pi-colab-muse-glimmer-chips-high', 'pi-colab-llm', 'laa-colab-open-llm-muse-glimmer-chips', true, true],
    ['preset-uncensored-abliterated', 'pi-refuseless', 'preset:uncensored-abliterated', true, true],
  ]);
  const allPresets = opts.profiles.filter((p) => p.preset === true);
  const expected = [
    'preset-carbon-flagship',
    'preset-neon-astra-helium',
    'preset-neon-ds1214',
    'preset-helium-ds1214',
    'preset-opus-ds1214-medium',
    'preset-opus-ds1214',
    'preset-opus-ds1214-xhigh',
    'preset-astra-ds1214',
    'preset-uncensored-abliterated',
  ].sort();
  assert.deepEqual(allPresets.map(p => p.id).sort(), expected);
  assert.deepEqual(opts.switchProfiles.filter(p => p.preset === true).map(p => p.id).sort(), expected);
  assert.equal(opts.models.filter(m => m.preset === true).length, 7, 'exactly 7 Orchestrator+Swarm preset rows in Model Picker');
  const opusPresetRow = opts.models.find(m => m.presetId === 'preset-opus-ds1214');
  assert.deepEqual(opusPresetRow?.efforts, ['medium', 'high', 'xhigh']);
  assert.ok(!opts.profiles.some(p => p.effort === 'max'), 'Effort: Max is strictly forbidden across all picker profiles');
  assert.ok(allPresets.some((p) => p.id === 'preset-carbon-flagship' && p.provider === 'antigravity' && p.manual === true), 'Apex Carbon preset present under Antigravity');
  assert.ok(!opts.chat.models.some((m) => String(m.model).startsWith('preset:')), 'presets never leak into Staff Chat');

  const cfg = loadFlowConfig({ file: '/Users/laa/hq/harness/requirement-flow.json', apiOverride: false, claudeMax: true });
  assert.equal(cfg.claudeMax, true);
  const direct = 'pi-deepinfra-deepseek-flash-high';
  const parent = 'opus-medium';
  // Automatic implementation packages are parents, not attached workers.
  assert.equal(pickAdvisor(cfg), 'pi-gpt-6.3-astra-xhigh');
  assert.equal(pickAdvisor(cfg, { after: 'pi-gpt-6.3-astra-xhigh' }), 'neon-xhigh');
  assert.deepEqual(cfg.problems, []);
  assert.deepEqual(cfg.implementation.allowedProfiles, [parent, 'opus-high', 'opus-xhigh', 'neon-high', 'neon-xhigh', 'pi-gpt-6.3-astra-xhigh']);
  assert.equal(cfg.implementation.defaultProfile, parent);
  assert.equal(cfg.verifier.route, direct);
  for (const profile of ['neon-high', direct, parent]) {
    assert.equal(routePackageProfile({ profile }, cfg.implementation).profile, parent);
  }
  // DeepInfra DS1214 (pi-deepinfra) added as active manual non-confidential Session/Chat pick;
  // Refuseless DS1214 Abliterated stays uncensored manual pick; standard DS1214 / Free / retired Ember Free stay excluded.
  const allowedManualGoSession = new Set([
    'pi-deepseek-flash-fast-high',
    'pi-deepseek-flash-fast-max',
    'pi-muse-ember-1.1-go-high',
    'pi-muse-ember-1.1-go-xhigh',
  ]);
  const allowedManualDeepInfraSession = new Set([
    'pi-deepinfra-deepseek-flash-medium',
    'pi-deepinfra-deepseek-flash-high',
  ]);
  const allowedManualFireworksSession = new Set([
    'pi-fireworks-deepseek-flash-ultrafast-medium',
    'pi-fireworks-deepseek-flash-ultrafast-high',
    'pi-fireworks-deepseek-flash-medium',
    'pi-fireworks-deepseek-flash-high',
  ]);
  const allowedManualSessionDeepSeekEmber = new Set([
    ...allowedManualGoSession,
    ...allowedManualDeepInfraSession,
    ...allowedManualFireworksSession,
    'pi-deepseek-1214-abliterated-high',
    'pi-deepseek-1214-abliterated-fast-high',
  ]);
  for (const profiles of [opts.profiles, opts.switchProfiles]) {
    for (const pid of allowedManualGoSession) {
      assert.equal(profiles.find((p) => p.id === pid), undefined, `On Hold Session profile ${pid} must be excluded (2026-12-20)`);
    }
    for (const pid of allowedManualDeepInfraSession) {
      const hit = profiles.find((p) => p.id === pid);
      assert.ok(hit, `expected owner-manual DeepInfra Session profile ${pid}`);
      assert.equal(hit.provider, 'pi-deepinfra');
      assert.equal(hit.manual, true);
      assert.equal(Boolean(hit.nonConfidential), false);
      assert.equal(Boolean(hit.onHold), false);
      assert.ok(!/DeepInfra/.test(hit.label), 'Session picker model label must not expose DeepInfra');
      assert.ok(!/DeepInfra/.test(hit.billing ?? ''), 'Session picker billing label must not expose DeepInfra');
      assert.notEqual(hit.id, opts.defaultProfile, 'DS1214 is an owner pick, never the default parent (req_521cef655654)');
    }
    for (const pid of allowedManualFireworksSession) {
      const hit = profiles.find((p) => p.id === pid);
      assert.ok(hit, `expected owner-manual Fireworks Session profile ${pid}`);
      assert.equal(hit.provider, 'pi-fireworks');
      assert.equal(hit.manual, true);
      assert.equal(Boolean(hit.nonConfidential), false);
      assert.equal(Boolean(hit.onHold), false);
      assert.notEqual(hit.id, opts.defaultProfile, 'Fireworks DS1214 is an owner pick, never the default parent');
    }
    const refHit = profiles.find((p) => p.id === 'pi-deepseek-1214-abliterated-high');
    assert.ok(refHit, 'expected sole uncensored Refuseless Session profile');
    assert.equal(refHit.provider, 'pi-refuseless');
    assert.equal(refHit.manual, true);
    assert.equal(refHit.nonConfidential, true);
    assert.equal(refHit.uncensored, true);
    assert.notEqual(refHit.id, opts.defaultProfile);
    assert.ok(
      !profiles.some(({ id, model, preset, provider }) => !allowedManualSessionDeepSeekEmber.has(id) && !(preset === true && (provider === 'antigravity' || (provider === 'claude' && /^preset-opus-ds1214(?:-(medium|xhigh))?$/.test(id)) || (provider === 'pi' && id === 'preset-astra-ds1214' && model === 'preset:astra-ds1214'))) && /deepseek|ds[-_ ]?1214|muse-ember/i.test(`${id} ${model}`)),
      'only DeepInfra/Fireworks DS1214, On-Hold OpenCode Go DS1214 Fast/Ember 1.1, Refuseless DS1214 Abliterated, and approved Antigravity, Claude or Astra Orchestrator+Swarm presets may reference DS1214',
    );
    assert.ok(
      !profiles.some(({ id, provider, model }) => /pi-local|colab-qwen|colab-gemma|laa-colab-open-llm-(?:qwen|gemma)|ollama|lmstudio|local-qwen|qwen3\.5(?::|-abliterated)|qwen3:4b/i.test(`${id} ${provider} ${model}`)),
      'zero local or legacy Colab LLM entries may appear in Session profiles (Muse Glimmer 1.5 30B best-practice only)',
    );
  }
  assert.notEqual(cfg.verifier.fallbackRoute, 'neon-xhigh');

  const flow = { id: 'flw_snap', size: 'M', risk: [], request: { title: 'テスト要件', details: '詳細', repo: null }, staff: [] };
  const adv = advisorTask({ flow, config: cfg });
  const ruleLine = adv.prompt.split('\n').find((line) => line.startsWith('- "profile" is one of:'));
  assert.ok(ruleLine.includes(cfg.implementation.allowedProfiles.join(', ')));
  assert.match(ruleLine, /Opus 5.6.*Medium normally.*XHigh.*important 3D.*Max is manual only/);
  assert.doesNotMatch(ruleLine, /default to Neon/i);
  assert.ok(!ruleLine.includes('mythos-high'));

  const brief = packageTask({
    pkg: { id: 'wp1', profile: 'neon-high', title: 'テスト', prompt: 'do', repo: null, owns: [], after: [], purpose: 'p', completion: 'c', scope: 's', verification: 'v' },
    design: { summary: 's' },
    requirement: { title: 't', acceptance: [] },
    config: cfg,
  });
  assert.ok(brief.prompt.includes(ON_SEAT_POLICY_SNAPSHOT));
  assert.ok(!brief.prompt.includes('dec_329268062cd96875'));
  assert.ok(!brief.prompt.includes('2026-12-08'));

  for (const [domain, tier, profile] of [['architecture','S','opus-medium'],['implementation','M','opus-medium'],['security','Hard','opus-high'],['design','L','opus-high'],['trading','L','opus-xhigh']]) {
    const result = planRoute({ domain, tier }, { registry: liveTable });
    assert.equal(result.profile, profile);
    assert.equal(result.worker, 'pi-fireworks-deepseek-flash-' + (profile === 'opus-medium' ? 'medium' : 'high'));
    assert.equal(result.fallback, null);
    assert.equal(planRoute({ domain, tier }, { registry: liveTable, isChild: true, parentProvider: 'claude' }).profile, domain === 'design' ? profile : result.worker);
  }
  assert.equal(planRoute({domain: 'design', threeD: true, tier: 'Hard'}, {registry: liveTable}).profile, 'opus-high');
  assert.equal(planRoute({domain: 'design', threeD: true, important3D: true, tier: 'M'}, {registry: liveTable}).profile, 'opus-56-xhigh');
  for (const rows of [opts.profiles, opts.switchProfiles]) {
    assert.ok(rows.some(row => row.id === 'opus-56-xhigh' && row.model === 'claude-opus-5-6' && row.effort === 'xhigh' && row.provider === 'claude'));
    assert.ok(!rows.some(row => row.id === 'opus-56-max' || row.id === 'opus-max'));
  }
  const missingDesign = structuredClone(liveTable);
  delete missingDesign.profiles['opus-56-xhigh'];
  assert.deepEqual(planRoute({domain:'design', threeD:true, important3D:true, tier:'Critical'}, {registry:missingDesign}), {hold:'studio_route_unavailable'});
  const small = planRoute({domain: 'implementation', tier: 'S'}, {registry: liveTable});
  assert.equal(small.profile, 'opus-medium');
  assert.equal(small.preset, 'preset-opus-ds1214');
  assert.equal(small.worker, 'pi-fireworks-deepseek-flash-medium');
  assert.equal(planRoute({domain: 'implementation', tier: 'S'}, {registry: liveTable, isChild: true, parentProvider: 'claude'}).profile, small.worker);
  const normal = structuredClone(liveTable);
  normal.dispatch.claudeWork.surge = false;
  for (const [tier, effort] of [['S','medium'],['Hard','high']]) {
    const pair = planRoute({domain:'implementation', tier}, {registry:normal});
    assert.equal(pair.profile, 'opus-' + effort);
    assert.ok(pair.worker.endsWith('-' + effort));
  }
  for (const [domain, tier, expectedChild] of [
    ['architecture', 'S', 'pi-fireworks-deepseek-flash-high'],
    ['security', 'S', 'pi-fireworks-deepseek-flash-high'],
    ['implementation', 'Hard', 'pi-fireworks-deepseek-flash-high'],
    ['design', 'M', 'opus-medium'],
    ['review', 'Hard', 'pi-gpt-6.3-astra-high'],
  ]) {
    assert.deepEqual(planRoute({ domain, tier }, { registry: liveTable, isChild: true, parentProvider: 'pi-google' }), { profile: expectedChild, fallback: null, worker: null, advisor: null });
  }
  assert.deepEqual(routePackageProfile({ title: 'Bridge｜テスト', profile: 'neon-xhigh' }, { allowedProfiles: ['neon-high','neon-xhigh'], claudeMax: true }), { profile: 'neon-high', rule: 'xhigh_unjustified', from: 'neon-xhigh' });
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

test('claudeMax=off: auto-router never emits Claude-subscription or Opus profiles, resolves advisers to neon-xhigh, and stays Neon/Hydrogen', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'claude-off-router-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const offRegistry = makeRegistry({ claudeMax: false });
  const domains = ['architecture', 'implementation', 'design', 'japanese', 'research', 'security', 'routine'];

  for (const id of ['opus-medium', 'opus-high', 'opus-max', 'sonnet-medium', 'sonnet-high', 'mythos-high', 'agy-opus-medium', 'agy-opus-high']) {
    assert.equal(isStandingProfile(id, { claudeMax: false }), false, `${id} must not be standing when off`);
  }
  for (const id of ['neon-high', 'neon-xhigh', 'hydrogen-medium', 'hydrogen-high']) {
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

  // Simple implementation/architecture start on hydrogen-high with hydrogen-medium fallback.
  assert.deepEqual(planRoute({ domain: 'implementation', tier: 'S' }, { claudeMax: false, registry: offRegistry }), {
    profile: 'hydrogen-high', fallback: 'hydrogen-medium', worker: null, advisor: null,
  });
  assert.deepEqual(planRoute({ domain: 'design', tier: 'L' }, { claudeMax: false, registry: offRegistry }), {
    profile: 'neon-high', fallback: null, worker: 'hydrogen-high', advisor: 'neon-xhigh',
  });
  assert.deepEqual(planRoute({ domain: 'implementation', tier: 'Hard' }, { claudeMax: false, registry: offRegistry }), {
    profile: 'neon-xhigh', fallback: 'hydrogen-high', worker: 'W3', advisor: 'neon-xhigh',
  });
  assert.equal(planRoute({ domain: 'security', tier: 'S' }, { claudeMax: false, registry: offRegistry }).profile, 'hydrogen-medium');

  // Children: Claude parent holds; Google parent uses Hydrogen/Neon, design -> neon-high/neon-xhigh.
  assert.equal(planRoute({ domain: 'implementation', tier: 'M' }, { isChild: true, parentProvider: 'claude', claudeMax: false }).hold, 'child_transport_unavailable');
  assert.deepEqual(planRoute({ domain: 'implementation', tier: 'M' }, { isChild: true, parentProvider: 'antigravity', claudeMax: false, registry: offRegistry }), {
    profile: 'hydrogen-high', fallback: 'hydrogen-medium', worker: null, advisor: null,
  });
  assert.deepEqual(planRoute({ domain: 'implementation', tier: 'Hard' }, { isChild: true, parentProvider: 'laa-agy', claudeMax: false, registry: offRegistry }), {
    profile: 'neon-high', fallback: 'hydrogen-high', worker: null, advisor: null,
  });
  assert.deepEqual(planRoute({ domain: 'design', tier: 'L' }, { isChild: true, parentProvider: 'antigravity', claudeMax: false, registry: offRegistry }), {
    profile: 'neon-high', fallback: null, worker: null, advisor: null,
  });
  assert.deepEqual(planRoute({ domain: 'design', tier: 'Hard' }, { isChild: true, parentProvider: 'antigravity', claudeMax: false, registry: offRegistry }), {
    profile: 'neon-xhigh', fallback: null, worker: null, advisor: null,
  });

  // admitRoute: when hydrogen-high is blocked or unoffered, falls back to hydrogen-medium.
  const raw = { schema: 'laa.quota-gate.v1' };
  const simplePlan = planRoute({ domain: 'implementation', tier: 'S' }, { claudeMax: false, registry: offRegistry });
  const exhausted = await admitRoute(simplePlan, {
    offered: (id) => ({ id, provider: 'antigravity' }),
    quotaError: quotaBlockedError,
    check: async (id) => (id === 'hydrogen-high' ? { decision: 'block', reason: 'agy_gemini_exhausted', raw } : { decision: 'allow' }),
  });
  assert.equal(exhausted.offered.id, 'hydrogen-medium');
  assert.equal(exhausted.substitution.reason, 'agy_gemini_exhausted');

  const noHigh = await admitRoute(simplePlan, {
    offered: (id) => (id === 'hydrogen-medium' ? { id, provider: 'antigravity' } : null),
    quotaError: quotaBlockedError,
    check: async () => ({ decision: 'allow' }),
  });
  assert.equal(noHigh.offered.id, 'hydrogen-medium');

  // End-to-end session service with switch-off modelsFile: auto-routes to hydrogen-high, rejects opus-medium.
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
        return { sessionId: `work-${launched.length}`, requested: { profile: req.profile, provider: 'antigravity', model: 'gemini-4-hydrogen', effort: 'high' } };
      },
    },
  });
  const auto = await service.createSession({ body: { requestId: 'auto-1', prompt: 'patch x.mjs' }, deviceId: 'owner', owner: true });
  assert.equal(auto.session.profile, 'hydrogen-high');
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

test('claudeMax=off: flow config loader, seat gate, and prompts contain zero Claude-subscription or Opus profiles', (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'claude-off-flow-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const modelsFile = join(dir, 'models.json');
  const flowOverride = join(dir, 'requirement-flow.json');

  writeFileSync(modelsFile, JSON.stringify(makeRegistry({ claudeMax: false })));
  // Exercise the legacy mixed-seat policy independently of the live Workspace-only policy.
  const legacy = JSON.parse(readFileSync('/Users/laa/hq/harness/requirement-flow.json', 'utf8'));
  legacy.advisorProfiles = ['pi-gpt-6.3-astra-high', 'neon-xhigh'];
  legacy.implementation = { defaultProfile:'neon-high', allowedProfiles:['neon-high', 'neon-xhigh', 'pi-gpt-6.3-astra-high', 'pi-gpt-6.3-astra-max', 'hydrogen-high', 'hydrogen-medium'] };
  legacy.verifier = {profile:'laa-reviewer',route:'pi-gpt-6.3-astra-high',fallbackRoute:'neon-xhigh'};
  writeFileSync(flowOverride, JSON.stringify(legacy));

  const cfgOff = loadFlowConfig({ file: flowOverride, modelsFile, apiOverride: false });
  assert.equal(cfgOff.claudeMax, false);
  assert.deepEqual(cfgOff.problems, []);
  assert.equal(pickAdvisor(cfgOff), 'pi-gpt-6.3-astra-high');
  assert.deepEqual(cfgOff.advisorProfiles.map((a) => [a.profile, a.enabled]), [
    ['pi-gpt-6.3-astra-high', true], ['neon-xhigh', true],
  ]);
  assert.equal(cfgOff.implementation.defaultProfile, 'neon-high');
  assert.deepEqual(cfgOff.implementation.allowedProfiles, [
    'neon-high', 'neon-xhigh', 'pi-gpt-6.3-astra-high', 'pi-gpt-6.3-astra-max', 'hydrogen-high', 'hydrogen-medium',
  ]);
  assert.equal(cfgOff.verifier.route, 'pi-gpt-6.3-astra-high');
  assert.equal(cfgOff.verifier.fallbackRoute, 'neon-xhigh');
  assert.equal(CLAUDE_SUB_ID_IN_TEXT.test(JSON.stringify(cfgOff)), false, 'loaded flow config must contain zero Claude-subscription ids');

  // Round-trip through validateFlowConfig works (CONFIG_KEYS accepts claudeMax).
  const roundTripped = validateFlowConfig(JSON.parse(JSON.stringify(cfgOff)), { apiOverride: false, claudeMax: false });
  assert.equal(roundTripped.claudeMax, false);
  assert.equal(pickAdvisor(roundTripped), 'pi-gpt-6.3-astra-high');

  // flowConfigReader reloads automatically when models.json switches from ON to OFF.
  const modelsToggle = join(dir, 'models-toggle.json');
  writeFileSync(modelsToggle, JSON.stringify(makeRegistry({ claudeMax: true })));
  const reader = flowConfigReader({ file: flowOverride, modelsFile: modelsToggle });
  assert.equal(reader().claudeMax, true);
  assert.ok(!reader().implementation.allowedProfiles.includes('opus-medium'));
  writeFileSync(modelsToggle, JSON.stringify(makeRegistry({ claudeMax: false })));
  const future = new Date(Date.now() + 5000);
  utimesSync(modelsToggle, future, future);
  const reloaded = reader();
  assert.equal(reloaded.claudeMax, false);
  assert.equal(CLAUDE_SUB_ID_IN_TEXT.test(JSON.stringify(reloaded)), false);

  // Seat gate under claudeMax=off: unjustified neon-xhigh -> neon-high; simple -> hydrogen-high; legacy Opus -> Neon/Hydrogen.
  const offAllowed = cfgOff.implementation.allowedProfiles;
  const offNo3p = ['neon-high', 'neon-xhigh', 'hydrogen-high', 'hydrogen-medium'];
  assert.deepEqual(routePackageProfile({ title: 'Bridge｜実装と検証', profile: 'neon-xhigh' }, { allowedProfiles: offAllowed, claudeMax: false }), {
    profile: 'neon-high', rule: 'xhigh_unjustified', from: 'neon-xhigh',
  });
  assert.equal(routePackageProfile({ title: 'HP｜ブランド配色デザイン刷新', profile: 'neon-xhigh' }, { allowedProfiles: offAllowed, claudeMax: false }).profile, 'neon-xhigh');
  assert.deepEqual(routePackageProfile({ title: 'Astrantia｜Iris強化とデザイン刷新', profile: 'neon-high' }, { allowedProfiles: offAllowed, claudeMax: false }), {
    profile: 'neon-xhigh', rule: 'studio_neon_parent', from: 'neon-high',
  });
  assert.deepEqual(routePackageProfile({ title: 'HQ文書｜記録整理', profile: 'neon-high' }, { allowedProfiles: offAllowed, claudeMax: false }), {
    profile: 'hydrogen-high', rule: 'light_to_hydrogen', from: 'neon-high',
  });
  assert.deepEqual(routePackageProfile({ title: '小さい修正', profile: 'neon-high' }, { allowedProfiles: offNo3p, synthesized: true, claudeMax: false }), {
    profile: 'hydrogen-high', rule: 'small_flow_to_hydrogen', from: 'neon-high',
  });
  for (const [from, expected] of [
    ['mythos-high', 'neon-xhigh'],
    ['opus-max', 'neon-high'],
    ['opus-high', 'neon-high'],
    ['opus-medium', 'hydrogen-high'],
    ['sonnet-medium', 'hydrogen-high'],
  ]) {
    const out = routePackageProfile({ title: 'HQ文書｜整理', profile: from }, { allowedProfiles: offAllowed, claudeMax: false });
    assert.equal(out.profile, expected, `off seat gate for ${from}`);
    assert.equal(isClaudeSubscriptionProfile(out.profile), false);
  }
  assert.equal(routePackageProfile({ title: 'HQ文書｜整理', profile: 'opus-medium' }, { allowedProfiles: offNo3p, claudeMax: false }).profile, 'hydrogen-high');

  // Flow prompts under claudeMax=off: zero Claude-subscription or Opus ids in advisorTask and packageTask.
  const flow = { id: 'flw_off', size: 'M', risk: [], request: { title: 'テスト要件', details: '詳細', repo: null }, staff: [] };
  const advOff = advisorTask({ flow, config: cfgOff });
  assert.equal(CLAUDE_SUB_ID_IN_TEXT.test(advOff.prompt), false, `advisorTask off prompt leaked Claude id:\n${advOff.prompt}`);
  assert.ok(advOff.prompt.includes(offAllowed.join(', ')));
  assert.ok(advOff.prompt.includes('Leave delegation entirely to each parent'));
  assert.ok(!advOff.prompt.includes('agy-opus-'));
  assert.ok(advOff.prompt.includes('hydrogen-high'));

  const briefOff = packageTask({
    pkg: { id: 'wp1', profile: 'neon-high', title: 'テスト', prompt: 'do', repo: null, owns: [], after: [], purpose: 'p', completion: 'c', scope: 's', verification: 'v' },
    design: { summary: 's' },
    requirement: { title: 't', acceptance: [] },
    config: cfgOff,
  });
  assert.equal(CLAUDE_SUB_ID_IN_TEXT.test(briefOff.prompt), false, `packageTask off prompt leaked Claude id:\n${briefOff.prompt}`);
  assert.ok(briefOff.prompt.includes('standing Antigravity / allowed pool seats only'));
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
  assert.equal(opts.defaultProfile, 'pi-neon-high');
  const offNoPiMandatory = structuredClone(off);
  offNoPiMandatory.dispatch.googleRoute.mandatoryAllRoutes = false;
  assert.equal(sessionOptionsFrom(offNoPiMandatory).defaultProfile, 'neon-high');
  assert.doesNotMatch(sessionOptionsFrom(offNoPiMandatory).defaultProfile, /deepseek|deepinfra/);
  assert.ok(!opts.profiles.some((p) => p.provider === 'claude' || isClaudeSubscriptionProfile(p.id, off)));
  assert.ok(!opts.harnesses.some((h) => h.id === 'claude'));
  assert.ok(!opts.chat.models.some((m) => m.provider === 'claude'));
  assertIndependentPickerRoutes(opts);
  assert.ok(opts.profiles.some((p) => p.id === 'pi-gpt-6.3-astra-high'));

  const cfg = loadFlowConfig({ file: '/Users/laa/hq/harness/requirement-flow.json', modelsFile, apiOverride: false });
  assert.equal(cfg.claudeMax, false);
  // req_521cef655654: the flow design adviser is Astra High; DeepSeek stays subagent-only.
  assert.equal(pickAdvisor(cfg), 'pi-gpt-6.3-astra-xhigh');
  assert.equal(CLAUDE_SUB_ID_IN_TEXT.test(JSON.stringify(cfg)), false);
  const adv = advisorTask({
    flow: { id: 'flw_live_clone', size: 'M', risk: [], request: { title: 'テスト', details: '詳細', repo: null }, staff: [] },
    config: cfg,
  });
  assert.equal(CLAUDE_SUB_ID_IN_TEXT.test(adv.prompt), false);
});


test('Ultra Opus waits for a fresh Antigravity offer independently of Claude Max', async () => {
  const { withAvailability } = await import('../src/sessions/availability.mjs');
  const profile = { provider: 'antigravity', model: 'claude-opus-5-6', label: 'Claude Opus 5.6（Google AI Ultra）' };
  const catalog = (available, age = 0) => () => JSON.stringify({
    available, checkedAt: new Date(Date.now() - age).toISOString(), accounts: ['ultra2'],
  });
  for (const read of [() => '{}', catalog(false), catalog(true, 12 * 3600_000)]) {
    assert.equal(withAvailability(profile, null, read).available, false);
    assert.match(withAvailability(profile, null, read).label, /提供待ち/);
    assert.notEqual(withAvailability({ ...profile, provider: 'claude' }, null, read).available, false);
  }
  assert.notEqual(withAvailability(profile, null, catalog(true)).available, false);
  assert.equal(withAvailability(profile, { modelIds: ['gemini-4-neon'] }, catalog(true)).available, false);
});
