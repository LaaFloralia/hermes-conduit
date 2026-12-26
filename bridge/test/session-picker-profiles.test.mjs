import assert from 'node:assert/strict';
import test from 'node:test';
import { sessionOptionsFrom } from '../src/sessions/options.mjs';

// Synthetic public fixture mirroring the HQ picker table shape. No live HQ
// file, no provider probe and no real service call is used.
const profile = (harness, model, effort = 'high', extra = {}) => ({ harness, model, effort, ...extra });
const group = (id, name, order) => ({ id, name, order });
const modelRow = (harnessId, model, profiles, defaultEffort, surfaces = ['session', 'chat']) =>
  ({ harnessId, model, profiles, defaultEffort, surfaces });

const fixture = {
  models: {
    'gemini-4-neon': { label: 'Gemini 4 Neon', modelId: 'gemini-4-neon' },
    'gemini-4-carbon': { label: 'Gemini 4 Carbon', modelId: 'gemini-4-carbon' },
    'gpt-6.3-astra': { label: 'GPT-6.3 Astra', modelId: 'gpt-6.3-astra',
      effortPolicy: { allowed: ['low', 'medium', 'high', 'xhigh'] } },
    'claude-opus-5-6': { label: 'Claude Opus 5.6', modelId: 'claude-opus-5-6' },
    'deepseek-santa': { label: 'DeepSeek V4.1 Flash Santa', modelId: 'deepseek/deepseek-v4.1-flash-santa' },
    'deepseek-eco': { label: 'DeepSeek V4.1 Flash Eco', modelId: 'deepseek/deepseek-v4.1-flash-eco' },
    'devin-cloud': { label: 'Devin Cloud', modelId: 'devin-cloud' },
    'deepseek-flash': { label: 'DeepSeek V4.1 Flash', modelId: 'deepseek-v4.1-flash' },
    'retired-model': { label: 'Retired Model', modelId: 'retired-model', status: 'retired' },
  },
  pools: {
    'google-ai-ultra': { status: 'active' },
    'chatgpt-sub': { status: 'active' },
    'pi-google': { status: 'active' },
    'pi-opengateway': { status: 'active' },
    'claude-ultra': { status: 'active' },
    'pi-claude-api': { status: 'active' },
    'devin-cloud': { status: 'active' },
    'opencode-go': { status: 'on_hold' },
    'pi-deepinfra': { status: 'retired' },
  },
  profiles: {
    'neon-high': profile('antigravity', 'gemini-4-neon', 'high', { pool: 'google-ai-ultra' }),
    'neon-xhigh': profile('antigravity', 'gemini-4-neon', 'xhigh', { pool: 'google-ai-ultra' }),
    'carbon-high': profile('antigravity', 'gemini-4-carbon', 'high', { pool: 'google-ai-ultra' }),
    'pi-gpt-6.3-astra-high': profile('pi', 'gpt-6.3-astra', 'high', { pool: 'chatgpt-sub' }),
    'pi-gpt-6.3-astra-xhigh': profile('pi', 'gpt-6.3-astra', 'xhigh', { pool: 'chatgpt-sub' }),
    'pi-neon-high': profile('pi-google', 'gemini-4-neon', 'high', { pool: 'pi-google', manual: true }),
    'pi-carbon-high': profile('pi-google', 'gemini-4-carbon', 'high', { pool: 'pi-google', manual: true }),
    'pi-opengateway-santa-high': profile('pi-opengateway', 'deepseek-santa', 'high', { pool: 'pi-opengateway', manual: true }),
    'pi-opengateway-eco-high': profile('pi-opengateway', 'deepseek-eco', 'high', { pool: 'pi-opengateway', manual: true }),
    'opus-medium': profile('claude', 'claude-opus-5-6', 'medium', { pool: 'claude-ultra' }),
    'opus-high': profile('claude', 'claude-opus-5-6', 'high', { pool: 'claude-ultra' }),
    'opus-xhigh': profile('claude', 'claude-opus-5-6', 'xhigh', { pool: 'claude-ultra' }),
    'opus-56-xhigh': profile('claude', 'claude-opus-5-6', 'xhigh', { pool: 'claude-ultra' }),
    'pi-api-opus-56-high': profile('pi-claude-api', 'claude-opus-5-6', 'high', { pool: 'pi-claude-api', manual: true }),
    'devin-cloud-high': profile('devin-cloud', 'devin-cloud', 'high', { pool: 'devin-cloud', manual: true }),
    'pi-opencode-go-high': profile('pi-opencode-go', 'deepseek-flash', 'high', { pool: 'opencode-go', manual: true }),
    'pi-deepinfra-high': profile('pi-deepinfra', 'deepseek-flash', 'high', { pool: 'pi-deepinfra', manual: true }),
  },
  entrances: [
    { kind: 'work', status: 'manual', work: { provider: 'pi-google', model: 'gemini-4-neon' } },
    { kind: 'work', status: 'manual', work: { provider: 'pi-google', model: 'gemini-4-carbon' } },
    { kind: 'work', status: 'manual', work: { provider: 'pi-opengateway', model: 'deepseek/deepseek-v4.1-flash-santa' } },
    { kind: 'work', status: 'manual', work: { provider: 'pi-opengateway', model: 'deepseek/deepseek-v4.1-flash-eco' } },
    { kind: 'work', status: 'manual', work: { provider: 'pi-claude-api', model: 'claude-opus-5-6' } },
    { kind: 'work', status: 'manual', work: { provider: 'devin-cloud', model: 'devin-cloud', thinking: 'high' } },
    { kind: 'work', status: 'manual', work: { provider: 'pi-opencode-go', model: 'deepseek-v4.1-flash' } },
    { kind: 'work', status: 'manual', work: { provider: 'pi-deepinfra', model: 'deepseek-v4.1-flash' } },
  ],
  employees: { providers: { antigravity: 'laa-agy', pi: 'laa-pi', 'pi-google': 'laa-pi', 'pi-opengateway': 'laa-pi',
    claude: 'laa-pi', 'pi-claude-api': 'laa-pi', 'devin-cloud': 'laa-pi' } },
  orchestratorPresets: [
    { id: 'preset-helium-ds1214', label: 'Neon High（DS1214）', harnessId: 'antigravity', parentProfile: 'neon-high',
      effortProfiles: { high: 'neon-high' } },
    { id: 'preset-carbon-flagship', label: 'Carbon Flagship', harnessId: 'antigravity', parentProfile: 'carbon-high',
      effortProfiles: { high: 'carbon-high' } },
  ],
  picker: {
    defaultProfile: 'neon-high',
    harnesses: [
      group('hermes', 'Hermes', 0),
      group('antigravity', 'Antigravity', 1),
      group('claude', 'Claude Max（Pi）', 2),
      group('pi', 'Pi', 3),
      group('pi-claude-api', 'Pi', 6),
      group('devin-cloud', 'Devin Cloud', 7),
    ],
    models: [
      modelRow('antigravity', 'gemini-4-neon', ['neon-high', 'neon-xhigh'], 'high'),
      modelRow('antigravity', 'gemini-4-carbon', ['carbon-high'], 'high'),
      modelRow('pi', 'gpt-6.3-astra', ['pi-gpt-6.3-astra-high', 'pi-gpt-6.3-astra-xhigh'], 'high'),
      modelRow('pi', 'gemini-4-neon', ['pi-neon-high'], 'high'),
      modelRow('pi', 'gemini-4-carbon', ['pi-carbon-high'], 'high'),
      modelRow('pi', 'deepseek-santa', ['pi-opengateway-santa-high'], 'high'),
      modelRow('pi', 'deepseek-eco', ['pi-opengateway-eco-high'], 'high'),
      modelRow('pi', 'claude-opus-5-6', ['opus-medium', 'opus-high', 'opus-xhigh'], 'medium'),
      modelRow('pi-claude-api', 'claude-opus-5-6', ['pi-api-opus-56-high'], 'high'),
      modelRow('devin-cloud', 'devin-cloud', ['devin-cloud-high'], 'high'),
      modelRow('pi', 'deepseek-flash', ['pi-opencode-go-high'], 'high'),
      modelRow('pi', 'deepseek-flash', ['pi-deepinfra-high'], 'high'),
      modelRow('pi', 'retired-model', ['retired-high'], 'high'),
    ],
  },
};

const POLICY_REASON = '新規Workの親には使用できません';

test('pickerProfiles exposes every visible model while profiles stays the strict launch subset', () => {
  const opts = sessionOptionsFrom(fixture);
  assert.ok(Array.isArray(opts.pickerProfiles), 'sessionOptionsFrom must expose pickerProfiles');
  const picker = new Map(opts.pickerProfiles.map((p) => [p.id, p]));
  const parents = new Map(opts.profiles.map((p) => [p.id, p]));
  const switches = new Map(opts.switchProfiles.map((p) => [p.id, p]));

  // profiles is the strict launch subset: only admitted Work parents.
  assert.deepEqual(opts.profiles.map((p) => p.id), [
    'neon-high', 'neon-xhigh', 'carbon-high', 'preset-helium-ds1214', 'preset-carbon-flagship',
  ]);
  for (const id of parents.keys()) {
    assert.ok(picker.has(id), `admitted parent ${id} must also be in pickerProfiles`);
    assert.equal(picker.get(id).available, undefined, `admitted parent ${id} must not be policy-blocked`);
    assert.equal(picker.get(id).usageNote, undefined, `admitted parent ${id} must not carry a policy note`);
  }

  // Every visible Session model joins to pickerProfiles by provider/model.
  const visibleIds = new Set();
  for (const row of opts.models.filter((m) => m.surfaces.includes('session'))) {
    assert.ok(row.profiles.length > 0, `${row.provider}/${row.model} must expose profiles`);
    for (const id of row.profiles) {
      visibleIds.add(id);
      const p = picker.get(id);
      assert.ok(p, `visible model profile ${id} must be in pickerProfiles`);
      assert.deepEqual([p.provider, p.model], [row.provider, row.model], id);
    }
  }
  assert.deepEqual([...picker.keys()].sort(), [...visibleIds].sort(),
    'pickerProfiles must be exactly the visible Session model profiles');

  // Policy-blocked visible models stay in pickerProfiles with available:false.
  for (const id of [
    'pi-gpt-6.3-astra-high', 'pi-gpt-6.3-astra-xhigh',
    'pi-neon-high', 'pi-carbon-high',
    'pi-opengateway-santa-high', 'pi-opengateway-eco-high',
    'opus-medium', 'opus-high', 'opus-xhigh',
    'pi-api-opus-56-high', 'devin-cloud-high',
  ]) {
    assert.equal(parents.has(id), false, `${id} must not be a launch parent`);
    const p = picker.get(id);
    assert.ok(p, `${id} must remain visible in pickerProfiles`);
    assert.equal(p.available, false, `${id} must be marked available:false`);
    assert.equal(p.unavailableReason, POLICY_REASON, id);
    assert.equal(p.usageNote, POLICY_REASON, id);
  }

  // switchProfiles is unaffected: full published inventory, no policy annotation,
  // and switch-only profiles (design child) stay out of pickerProfiles.
  assert.ok(switches.has('opus-56-xhigh'), 'switch-only design profile must remain in switchProfiles');
  assert.equal(picker.has('opus-56-xhigh'), false, 'switch-only design profile must not enter pickerProfiles');
  assert.equal(opts.switchProfiles.length, opts.pickerProfiles.length + 1);
  for (const id of visibleIds) {
    const sw = switches.get(id);
    assert.ok(sw, `visible profile ${id} must remain in switchProfiles`);
    if (parents.has(id)) {
      assert.deepEqual(sw, picker.get(id), `admitted ${id} must be identical in switchProfiles and pickerProfiles`);
    } else {
      assert.equal(sw.available, undefined, `switchProfiles ${id} must not gain policy available:false`);
      assert.equal(sw.usageNote, undefined, `switchProfiles ${id} must not gain a policy usageNote`);
      assert.equal(sw.unavailableReason, undefined, `switchProfiles ${id} must not gain a policy reason`);
    }
  }

  // Retired OpenCode/DeepInfra rows never surface anywhere.
  for (const list of [opts.models, opts.pickerProfiles, opts.switchProfiles, opts.profiles]) {
    assert.equal(list.some((item) => /opencode|deepinfra|retired-model/.test(JSON.stringify(item))), false,
      'retired OpenCode/DeepInfra entries must be absent');
  }
});

test('provider availability does not widen profiles or overwrite the policy-blocked reason', () => {
  const unavailable = (provider) => provider === 'antigravity'
    ? { available: false, reasonShort: 'サインインなし', reason: 'Antigravity にサインイン済みのアカウントがありません' }
    : null;
  const opts = sessionOptionsFrom(fixture, unavailable);
  const picker = new Map(opts.pickerProfiles.map((p) => [p.id, p]));

  // profiles stays the same strict launch subset; provider state only marks it unavailable.
  assert.deepEqual(opts.profiles.map((p) => p.id), [
    'neon-high', 'neon-xhigh', 'carbon-high', 'preset-helium-ds1214', 'preset-carbon-flagship',
  ]);
  assert.equal(opts.profiles.find((p) => p.id === 'neon-high').available, false);
  assert.equal(picker.get('neon-high').available, false);
  assert.equal(picker.get('neon-high').unavailableReason, 'Antigravity にサインイン済みのアカウントがありません');

  // Policy-blocked entries keep the policy reason, not the provider reason.
  for (const id of ['pi-neon-high', 'pi-opengateway-santa-high', 'opus-high', 'pi-api-opus-56-high', 'devin-cloud-high']) {
    assert.equal(picker.get(id).available, false, id);
    assert.equal(picker.get(id).unavailableReason, POLICY_REASON, id);
    assert.equal(picker.get(id).usageNote, POLICY_REASON, id);
  }
  // switchProfiles still carries the provider state but no policy annotation.
  const sw = opts.switchProfiles.find((p) => p.id === 'pi-neon-high');
  assert.equal(sw.available, undefined);
  assert.equal(sw.usageNote, undefined);
});
