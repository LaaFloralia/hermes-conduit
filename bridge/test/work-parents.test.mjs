import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { sessionOptionsFrom } from '../src/sessions/options.mjs';
import { entriesForContext } from '../src/sessions/model-catalog.mjs';
import { planRoute, TIERS } from '../src/sessions/auto-router.mjs';
import { createSessionService } from '../src/sessions/service.mjs';
import { createSessionStore } from '../src/sessions/store.mjs';

const manual = 'preset-uncensored-abliterated';
const direct = 'pi-deepseek-1214-abliterated-fast-high';
const small = 'preset-helium-ds1214';
const astra = 'pi-gpt-6.3-astra-high';
const preset = (id, parentProfile, harnessId = 'antigravity') => ({ id, label: id, parentProfile, harnessId, prompt: id });
const registry = {
  pools: { 'chatgpt-sub': { status: 'active' }, 'claude-ultra': { status: 'active' } },
  availability: { claudeMax: { enabled: true }, piGoogle: { enabled: true } },
  dispatch: { claudeWork: { enabled: true, surge: true }, googleRoute: { mandatoryAllRoutes: true },
    legacyPresetAliases: { 'preset-opus-work-xhigh': 'neon-high', 'public-alias': manual } },
  models: {
    'gemini-4-neon': { modelId: 'gemini-4-neon' }, 'gemini-4-carbon': { modelId: 'gemini-4-carbon' },
    'gemini-helium': { modelId: 'gemini-helium' }, 'claude-opus-5-6': { modelId: 'claude-opus-5-6' },
    'gpt-6.3-astra': { modelId: 'gpt-6.3-astra', effortPolicy: { allowed: ['high'] } },
    public: { modelId: 'deepseek-v4.1-flash-abliterated-fast' },
  },
  employees: { providers: { antigravity: 'laa-agy', pi: 'laa-pi', claude: 'laa-claude' } },
  profiles: {
    'neon-high': { harness: 'antigravity', model: 'gemini-4-neon', effort: 'high' },
    'neon-xhigh': { harness: 'antigravity', model: 'gemini-4-neon', effort: 'xhigh' },
    'helium-high': { harness: 'antigravity', model: 'gemini-helium', effort: 'high' },
    'carbon-high': { harness: 'antigravity', model: 'gemini-4-carbon', effort: 'high', manual: true },
    'opus-medium': { harness: 'claude', model: 'claude-opus-5-6', effort: 'medium', pool: 'claude-ultra' },
    [astra]: { harness: 'pi', model: 'gpt-6.3-astra', effort: 'high', pool: 'chatgpt-sub' },
    [direct]: { harness: 'pi-refuseless', model: 'public', effort: 'high', manual: true },
  },
  picker: { defaultProfile: 'neon-high', harnesses: ['antigravity', 'pi', 'claude', 'hermes'].map((id, order) => ({ id, name: id, order })),
    models: [
      ['antigravity', 'gemini-4-neon', ['neon-high', 'neon-xhigh']], ['antigravity', 'gemini-helium', ['helium-high']],
      ['antigravity', 'gemini-4-carbon', ['carbon-high']], ['pi', 'gpt-6.3-astra', [astra]], ['claude', 'claude-opus-5-6', ['opus-medium']],
    ].map(([harnessId, model, profiles]) => ({ harnessId, model, profiles, defaultEffort: harnessId === 'claude' ? 'medium' : 'high', surfaces: ['session', 'chat'] })) },
  orchestratorPresets: [preset(small, 'neon-high'), preset('preset-neon-ds1214', 'neon-high'),
    preset('preset-neon-astra-helium', 'neon-xhigh'), preset('preset-carbon-flagship', 'carbon-high'),
    preset('preset-astra-ds1214', astra, 'pi'), preset('preset-opus-ds1214', 'opus-medium', 'claude'),
    { ...preset(manual, direct, 'pi'), manual: true, nonConfidential: true, uncensored: true }],
};

function fixture(t, verdict = { decision: 'allow' }) {
  const dir = mkdtempSync(join(tmpdir(), 'parent-policy-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const launches = [];
  const choices = Object.assign(() => sessionOptionsFrom(registry), { registry: () => registry });
  const service = createSessionService({ homeCwd: dir, sessionStore: createSessionStore({ file: join(dir, 'sessions.json') }),
    choices, quotaGate: async () => verdict, findProject: id => ({ id, defaultProfile: id === 'public-pin' ? manual : astra }),
    adapter: { supportsParent: true, create: async args => {
      launches.push(args);
      const requested = choices().switchProfiles.find(p => p.id === args.profile);
      return { sessionId: `fake-${launches.length}`, requested: { ...requested, profile: args.profile } };
    } },
  });
  let seq = 0;
  const launch = (profile, body = {}, flags = {}) => service.createSession({ owner: true, deviceId: 'fixture', ...flags,
    body: { profile, prompt: 'patch test.js', requestId: `fixture-${++seq}`, ...body } });
  return { launch, launches };
}

test('only five presets and three raw parents, with child, switch and Chat catalogs intact', () => {
  const opts = sessionOptionsFrom(registry);
  assert.equal(opts.defaultProfile, 'neon-high');
  assert.deepEqual(opts.profiles.map(p => p.id), ['neon-high', 'neon-xhigh', 'carbon-high', small, 'preset-neon-ds1214',
    'preset-neon-astra-helium', 'preset-carbon-flagship', manual]);
  assert.equal(opts.profiles.find(p => p.id === small).presetParentProfile, 'neon-high');
  assert.ok(!opts.models.some(m => /preset:(opus|astra)/.test(m.model)));
  for (const id of [astra, 'opus-medium', 'helium-high']) {
    const p = opts.switchProfiles.find(p => p.id === id);
    assert.ok(opts.chat.models.some(m => m.chatModel === p.model));
    assert.ok(!entriesForContext(opts.catalog, 'session_new').eligible.some(e => e.profiles.includes(id)));
    assert.ok(entriesForContext(opts.catalog, 'session_switch').eligible.some(e => e.profiles.includes(id)));
  }
  const stale = structuredClone(registry);
  stale.orchestratorPresets[0].parentProfile = 'helium-high';
  stale.orchestratorPresets.at(-1).manual = false;
  assert.ok(!sessionOptionsFrom(stale).profiles.some(p => [small, manual].includes(p.id)));
});

test('no parent fallback regardless of topic or exhausted legacy plan; attached specialists survive', () => {
  for (const domain of ['design', 'review', 'architecture', 'implementation', 'research', 'japanese', 'security', 'trading', 'routine']) {
    for (const tier of TIERS) {
      const plan = planRoute({ tier, domain }, { registry });
      if (plan.hold) { assert.equal(domain, 'routine'); continue; }
      assert.ok(['neon-high', 'neon-xhigh'].includes(plan.profile));
      assert.equal(plan.fallback, null);
    }
  }
  const childRegistry = structuredClone(registry);
  childRegistry.dispatch.claudeWork.enabled = false;
  childRegistry.dispatch.claudeAgents = { 'design-worker.md': 'opus-medium' };
  assert.equal(planRoute({ tier: 'S', domain: 'design' }, { registry: childRegistry, isChild: true }).profile, 'opus-medium');
  assert.equal(planRoute({ tier: 'S', domain: 'review' }, { registry, isChild: true }).profile, astra);
});

test('manual, automatic, pinned, flow, retry and child admission are separate', async t => {
  const { launch, launches } = fixture(t);
  for (const profile of ['opus-medium', astra, 'helium-high', direct, 'preset-astra-ds1214', 'preset-opus-ds1214',
    'preset-opus-work-xhigh', 'preset-opus-ds1214-high', 'public-alias']) {
    await assert.rejects(launch(profile), { code: 'model_choice_invalid' });
  }
  for (const projectId of ['public-pin', 'astra-pin']) await assert.rejects(launch(undefined, { projectId }), { code: 'project_default_unavailable' });
  for (const flags of [{ owner: false }, { flow: true }]) await assert.rejects(launch(manual, {}, flags), { code: 'model_choice_invalid' });
  await assert.rejects(launch(manual, { confidential: true }), { code: 'model_choice_invalid' });
  assert.equal(launches.length, 0);
  const first = await launch(undefined, { requestId: 'first' });
  assert.equal(first.session.profile, 'neon-high');
  assert.equal(launches[0].preset, small);
  assert.equal((await launch(undefined, { requestId: 'first' })).created, false);
  assert.equal(launches.length, 1);
  await launch(small);
  assert.equal(launches.at(-1).profile, 'neon-high');
  assert.equal(launches.at(-1).preset, small);
  await launch('preset-carbon-flagship');
  assert.equal(launches.at(-1).profile, 'carbon-high');
  await launch(manual);
  assert.equal(launches.at(-1).profile, direct);
  assert.equal(launches.at(-1).preset, manual);
  await launch(astra, { parentId: first.session.id });
  assert.equal(launches.at(-1).profile, astra);
});

test('optional local registry agrees on all parent bindings and attached specialist routes', { skip: !process.env.LAA_TEST_WORK_MODELS }, () => {
  const registry = JSON.parse(readFileSync(process.env.LAA_TEST_WORK_MODELS, 'utf8'));
  // Exercise the standing bindings regardless of wall time; the window tests
  // exercise the overlay at its inclusive/exclusive timestamps.
  if (registry.dispatch?.astraParentWindow) registry.dispatch.astraParentWindow.enabled = false;
  const opts = sessionOptionsFrom(registry);
  assert.deepEqual(opts.profiles.map(p => p.id).sort(), ['neon-high', 'neon-xhigh', 'carbon-high', small, 'preset-neon-ds1214',
    'preset-neon-astra-helium', 'preset-carbon-flagship', manual].sort());
  assert.equal(opts.defaultProfile, 'neon-high');
  for (const id of [astra, 'opus-medium', 'opus-high', 'opus-xhigh', 'opus-56-xhigh', 'pi-neon-high', 'pi-neon-xhigh']) {
    assert.ok(opts.switchProfiles.some(p => p.id === id), `missing specialist or transport ${id}`);
  }
  assert.equal(planRoute({ tier: 'S', domain: 'design' }, { registry, isChild: true }).profile, 'opus-medium');
  assert.equal(planRoute({ tier: 'Critical', domain: 'design', cues: ['important_3d'] }, { registry, isChild: true }).profile, 'opus-56-xhigh');
  assert.equal(planRoute({ tier: 'M', domain: 'review' }, { registry, isChild: true }).profile, astra);
});

test('stale quota substitutions cannot reintroduce retired parents', async t => {
  for (const profile of ['opus-medium', astra, 'helium-high', 'pi-neon-high']) {
    const { launch, launches } = fixture(t, { decision: 'substitute', reason: 'google_route_pi_primary', profile });
    for (const requested of [undefined, 'neon-high', small]) await assert.rejects(launch(requested), { code: 'quota_exhausted' });
    assert.equal(launches.length, 0);
  }
});
