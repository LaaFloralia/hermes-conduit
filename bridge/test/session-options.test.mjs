import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { daemonAdapter } from '../src/sessions/daemon.mjs';
import { sessionOptionsFrom } from '../src/sessions/options.mjs';
import { startBridge } from './helpers.mjs';

const table = {
  profiles: {
    'opus-high': { model: 'opus', harness: 'claude', effort: 'high' },
    'sonnet-high': { model: 'sonnet', harness: 'claude', effort: 'high' },
    'sol-high': { model: 'terra', harness: 'codex', effort: 'high' },
    'astra-high': { model: 'terra', harness: 'codex', effort: 'xhigh' },
    'astra-max': { model: 'astra', harness: 'codex', effort: 'max', manual: true },
    'fable-high': { model: 'fable', harness: 'claude', effort: 'high', manual: true },
    'deepseek-flash-high': { model: 'flash', harness: 'dsh', effort: 'high' },
  },
  aliases: { 'astra-high': 'sol-xhigh' },
  models: {
    opus: { label: 'Claude Opus 5.5', modelId: 'claude-opus-5-5' },
    sonnet: { label: 'Claude Sonnet 5.5', modelId: 'claude-sonnet-5-5' },
    terra: { label: 'GPT-6.1 Terra', modelId: 'gpt-6.1-terra' },
    astra: { label: 'GPT-6 Astra', modelId: 'gpt-6-astra' },
    fable: { label: 'Claude Fable 5.2', modelId: 'claude-fable-5-2' },
    flash: { label: 'DeepSeek V4.1-Flash-1017', modelId: 'deepseek-v4.1-flash' },
  },
  entrances: [{ kind: 'paseo', status: 'manual', paseo: { provider: 'claude', model: 'claude-fable-5-2', thinking: 'high' } }],
};

test('options expose explicit manual Work entrances, skip other manual profiles and aliases, and mark fast', () => {
  const options = sessionOptionsFrom(table);
  assert.deepEqual(options.profiles.map((item) => [item.id, item.fast]), [
    ['opus-high', false], ['sonnet-high', false], ['sol-high', true], ['fable-high', false], ['deepseek-flash-high', false],
  ]);
  assert.equal(options.profiles[0].label, 'Claude Opus 5.5');
  assert.equal(options.defaultProfile, 'opus-high');
  assert.equal(options.defaultMode, 'bypass');
});

test('manual profile requires a matching manual provider, model and effort', () => {
  const fable = table.entrances[0];
  const offered = (entry) => sessionOptionsFrom({ ...table, entrances: [entry] }).profiles.some((p) => p.id === 'fable-high');
  assert.equal(offered(fable), true);
  for (const changed of [
    { ...fable, kind: 'product' },
    { ...fable, status: 'stopped' },
    { ...fable, status: 'active' },
    { ...fable, paseo: { ...fable.paseo, provider: 'codex' } },
    { ...fable, paseo: { ...fable.paseo, model: 'claude-fable-5-1' } },
    { ...fable, paseo: { ...fable.paseo, thinking: 'max' } },
  ]) assert.equal(offered(changed), false);
});

test('a manual entrance written as an HQ id template is offered; an unknown template is not', () => {
  const fable = table.entrances[0];
  const offered = (model) => sessionOptionsFrom({ ...table, entrances: [{ ...fable, paseo: { ...fable.paseo, model } }] })
    .profiles.some((p) => p.id === 'fable-high');
  assert.equal(offered('{{id:fable}}'), true);
  assert.equal(offered('{{id:missing}}'), false);
  assert.equal(offered('{{id:sonnet}}'), false);
});

test('manual profiles never become the automatic default or the sole fallback', () => {
  const onlyFable = { 'fable-high': table.profiles['fable-high'] };
  const noAutomatic = sessionOptionsFrom({ ...table, profiles: onlyFable });
  assert.deepEqual(noAutomatic.profiles, []);
  assert.equal(noAutomatic.defaultProfile, null);
  const fallback = sessionOptionsFrom({ ...table, profiles: { ...onlyFable, 'sonnet-high': table.profiles['sonnet-high'] } });
  assert.equal(fallback.defaultProfile, 'sonnet-high');
  assert.deepEqual(fallback.profiles.map((p) => p.id), ['fable-high', 'sonnet-high']);
});

test('Claude API choices retain their paid route and require an explicit manual entrance', () => {
  const api = { ...table, profiles: { ...table.profiles,
    'fable-api-high': { model: 'fable', harness: 'hermes-claude-api', effort: 'high', manual: true },
  }, entrances: [...table.entrances, { kind: 'paseo', status: 'manual', paseo: {
    provider: 'hermes-claude-api', model: 'anthropic:{{id:fable}}', thinking: 'high',
  } }] };
  const options = sessionOptionsFrom(api);
  assert.deepEqual(options.profiles.find(p => p.id === 'fable-api-high'), {
    id: 'fable-api-high', label: 'Claude Fable 5.2（API）', provider: 'hermes-claude-api',
    model: 'anthropic:claude-fable-5-2', effort: 'high', fast: false, metered: true,
  });
  assert.equal(options.defaultProfile, 'opus-high');
  api.entrances.at(-1).status = 'stopped';
  assert.ok(!sessionOptionsFrom(api).profiles.some(p => p.id === 'fable-api-high'));
  api.entrances.at(-1).status = 'manual';
  api.profiles['fable-api-high'].manual = false;
  assert.ok(!sessionOptionsFrom(api).profiles.some(p => p.id === 'fable-api-high'));
});

test('GET /v1/session-options reads the model table and fails closed when it is missing', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-bridge-options-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const file = join(dir, 'models.json');
  writeFileSync(file, JSON.stringify(table));
  const bridge = await startBridge({ sessions: { modelsFile: file } });
  t.after(() => bridge.close());
  const token = await bridge.token();
  const ok = await bridge.request('/v1/session-options', { token });
  assert.equal(ok.status, 200);
  assert.equal(ok.body.data.profiles.length, 5);
  assert.ok(ok.body.data.profiles.some((profile) => profile.id === 'fable-high'));
  rmSync(file);
  const down = await bridge.request('/v1/session-options', { token });
  assert.equal(down.status, 503);
  assert.equal(down.body.error.code, 'options_unavailable');
});

test('the options carry the efforts Paseo lists per model; a provider it cannot list is left out', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-bridge-options-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const file = join(dir, 'models.json');
  writeFileSync(file, JSON.stringify(table));
  const asked = [];
  const client = {
    close: async () => {},
    getLastServerInfoMessage: () => ({ features: {} }),
    listProviderModels: async (provider) => {
      asked.push(provider);
      if (provider === 'codex') throw new Error('provider is not signed in');
      if (provider === 'dsh') return { models: [{ id: 'flash', thinkingOptions: [] }, { id: 7 }] };
      return { models: [
        { id: 'claude-fable-5-2', thinkingOptions: [{ id: 'low' }, { id: 'high', isDefault: true }, { id: 'max' }, { id: '' }, {}] },
        { id: 'claude-opus-5-5', thinkingOptions: [{ id: 'medium' }, { id: 'high' }] },
      ] };
    },
  };
  let clock = 1000;
  const daemon = daemonAdapter({ connect: async () => client, now: () => clock });
  const bridge = await startBridge({ sessions: { modelsFile: file, daemon } });
  t.after(() => bridge.close());
  const token = await bridge.token();
  const first = await bridge.request('/v1/session-options', { token });
  assert.equal(first.status, 200);
  assert.equal(first.body.data.profiles.length, 5);
  assert.deepEqual(first.body.data.efforts, [
    { provider: 'claude', model: 'claude-fable-5-2', efforts: ['low', 'high'] },
    { provider: 'claude', model: 'claude-opus-5-5', efforts: ['medium', 'high'] },
  ]);
  // Within a minute Paseo is not asked again for a provider it answered.
  await bridge.request('/v1/session-options', { token });
  assert.equal(asked.filter((provider) => provider === 'claude').length, 1);
  clock += 61_000;
  await bridge.request('/v1/session-options', { token });
  assert.equal(asked.filter((provider) => provider === 'claude').length, 2);
});

test('without Paseo the options list no efforts and still answer', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-bridge-options-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const file = join(dir, 'models.json');
  writeFileSync(file, JSON.stringify(table));
  const bridge = await startBridge({ sessions: { modelsFile: file } });
  t.after(() => bridge.close());
  const reply = await bridge.request('/v1/session-options', { token: await bridge.token() });
  assert.equal(reply.status, 200);
  assert.deepEqual(reply.body.data.efforts, []);
});

test('named manual dispatch profiles expose Max and Ultra Code without replacing the automatic default', () => {
  const extended = { ...table, profiles: { ...table.profiles,
    'fable-max': { model: 'fable', harness: 'claude', effort: 'max', manual: true },
    'fable-ultracode': { model: 'fable', harness: 'claude', effort: 'ultracode', manual: true },
  }, dispatch: { manual_profiles: ['astra-max', 'fable-max', 'fable-ultracode'] } };
  const options = sessionOptionsFrom(extended);
  assert.equal(options.defaultProfile, 'opus-high');
  for (const id of extended.dispatch.manual_profiles) {
    assert.ok(options.profiles.some(p => p.id === id));
    assert.ok(options.switchProfiles.some(p => p.id === id));
  }
  assert.equal(options.profiles.find(p => p.id === 'astra-max').model, 'gpt-6-astra');
});

test('a removed DSH provider is never offered, even with a manual entrance naming it', () => {
  const removed = { ...table, profiles: { ...table.profiles,
    'uncensored-high': { model: 'uncensored', harness: 'dsh-removed', effort: 'high', manual: true },
    'uncensored-max': { model: 'uncensored', harness: 'dsh-removed', effort: 'max', manual: true },
  }, models: { ...table.models, uncensored: { modelId: 'deepseek-uncensored', label: 'DeepSeek Uncensored' } },
  dispatch: { manual_profiles: ['uncensored-high', 'uncensored-max'] },
  entrances: [{ kind: 'paseo', status: 'manual', paseo: {
    provider: 'dsh-removed', model: '["removed","{{id:uncensored}}"]', thinking: null,
  } }] };
  const options = sessionOptionsFrom(removed);
  for (const id of removed.dispatch.manual_profiles) {
    assert.ok(!options.profiles.some(p => p.id === id));
    assert.ok(!options.switchProfiles.some(p => p.id === id));
  }
  assert.ok(!options.profiles.some(p => p.provider === 'dsh-removed'));
  assert.equal(options.defaultProfile, 'opus-high');
});

test('HTTP launch catalog does not call provider discovery; full options still do', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-bridge-options-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const file = join(dir, 'models.json');
  writeFileSync(file, JSON.stringify(table));
  let calls = 0;
  const daemon = { efforts: async () => {
    calls++;
    return [{ model: 'example', efforts: ['high'] }];
  } };
  const bridge = await startBridge({ sessions: { modelsFile: file, daemon } });
  t.after(() => bridge.close());
  const token = await bridge.token(['sessions:read']);
  for (let i = 0; i < 2; i++) {
    const fast = await bridge.request('/v1/session-options?catalogOnly=true', { token });
    assert.equal(fast.status, 200);
    assert.equal(calls, 0);
    assert.equal(fast.body.data.defaultProfile, 'opus-high');
    assert.deepEqual(fast.body.data.profiles, sessionOptionsFrom(table).profiles);
    assert.deepEqual(fast.body.data.efforts, []);
  }
  const full = await bridge.request('/v1/session-options', { token });
  assert.equal(full.status, 200);
  assert.ok(calls > 0);
  assert.equal(full.body.data.efforts.length, calls);
});

test('provider discovery coalesces cold calls, refreshes stale rows and backs off failures', async () => {
  let clock = 0, calls = 0, fail = false, release;
  let gate = new Promise(resolve => { release = resolve; });
  const client = { close: async () => {}, listProviderModels: async () => {
    calls++;
    await gate;
    if (fail) throw new Error('offline');
    return { models: [{ id: 'model', thinkingOptions: [{ id: 'max' }, { id: 'high' }] }] };
  } };
  const adapter = daemonAdapter({ connect: async () => client, now: () => clock });
  const a = adapter.efforts('claude'), b = adapter.efforts('claude');
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(calls, 1);
  release();
  assert.deepEqual(await a, await b);
  clock = 61_000;
  gate = new Promise(resolve => { release = resolve; });
  assert.deepEqual(await adapter.efforts('claude'), [{ model: 'model', efforts: ['high'] }]);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(calls, 2);
  fail = true; release();
  await new Promise(resolve => setImmediate(resolve));
  await adapter.efforts('claude');
  assert.equal(calls, 2);
});

test('new parents reject raw Refuseless, DS1214, Muse, Pi Google, paid and retired keys even for the owner', async (t) => {
  const calls = [];
  const requested = {
    'pi-deepseek-1214-abliterated-high': { provider: 'pi-refuseless', model: 'deepseek-v4.1-flash-abliterated', effort: 'high' },
    'pi-opengateway-deepseek-flash-santa-high': { provider: 'pi-opengateway', model: 'deepseek/deepseek-v4.1-flash-santa', effort: 'high' },
    'pi-opengateway-deepseek-flash-eco-high': { provider: 'pi-opengateway', model: 'deepseek/deepseek-v4.1-flash-eco', effort: 'high' },
    'pi-colab-muse-glimmer-std-medium': { provider: 'pi-colab-llm', model: 'laa-colab-open-llm-muse-glimmer-std', effort: 'medium' },
    'pi-colab-muse-glimmer-chips-medium': { provider: 'pi-colab-llm', model: 'laa-colab-open-llm-muse-glimmer-chips', effort: 'medium' },
    'pi-neon-high': { provider: 'pi-google', model: 'gemini-4-neon', effort: 'high' },
  };
  const bridge = await startBridge({ sessions: { adapter: {
    create: async ({ profile }) => {
      calls.push(profile);
      return { sessionId: `fixture-${profile}`, requested: { profile, ...requested[profile] } };
    },
  } } });
  t.after(() => bridge.close());
  const token = await bridge.token();
  for (const profile of Object.keys(requested)) {
    const result = await bridge.request('/v1/sessions', { token, method: 'POST', key: `launch-${profile}`, body: {
      requestId: `launch-${profile}`, profile, prompt: 'fixture only', mode: 'bypass',
    } });
    assert.equal(result.status, 400);
    assert.equal(result.body.error.code, 'model_choice_invalid');
  }
  assert.deepEqual(calls, []);
  for (const rejected of [
    'gpt-6.3-astra-api-high',
    'pi-deepseek-flash-fast-high', 'pi-muse-ember-1.1-go-high',
    'pi-colab-qwen4-ja-high', 'pi-colab-qwen4-std-high', 'pi-colab-llm-high',
    'pi-colab-qwen4-huihui-high', 'pi-kimi-abliterated-high', 'pi-local-uncensored-9b-high',
    'mythos-max', 'swe-high', 'pi-claude-opus-high', 'agy-sonnet-high',
  ]) {
    const rejectedRes = await bridge.request('/v1/sessions', { token, method: 'POST', key: `launch-${rejected}`, body: {
      requestId: `launch-${rejected}`, profile: rejected, prompt: 'fixture only', mode: 'bypass',
    } });
    assert.equal(rejectedRes.status, 400, `expected 400 for ${rejected}`);
  }
});

test('Dots (dots-max) is retired from Hortensia: never offered even when HQ still lists it', () => {
  const withDots = {
    ...table,
    profiles: { ...table.profiles, 'dots-max': { model: 'dots', harness: 'dots', effort: 'max', manual: true } },
    models: { ...table.models, dots: { label: 'Monet（Dots）', modelId: 'dots' } },
    entrances: [...table.entrances, { kind: 'work', status: 'manual', work: { provider: 'dots', model: 'dots', thinking: 'max' } }],
    dispatch: { manual_profiles: ['dots-max'] },
  };
  const options = sessionOptionsFrom(withDots, () => ({ available: true }));
  assert.ok(!options.profiles.some((item) => item.id === 'dots-max' || item.provider === 'dots'));
  assert.notEqual(options.defaultProfile, 'dots-max');
  assert.ok(!options.switchProfiles.some((item) => item.provider === 'dots'));
});

test('New Session never lists Dots from the picker catalog, connected or not', async t => {
  const { providerAvailability } = await import('../src/sessions/availability.mjs');
  const dir = mkdtempSync(join(tmpdir(), 'session-dots-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const file = join(dir, 'catalog.json');
  writeFileSync(file, JSON.stringify({
    profiles: { 'neon-high': { model: 'gemini-4-neon', harness: 'antigravity', effort: 'high' },
      'dots-max': { model: 'dots', harness: 'dots', effort: 'max', manual: true } },
    models: { 'gemini-4-neon': { modelId: 'gemini-4-neon', label: 'Neon' }, dots: { modelId: 'dots', label: 'Dots' } },
    entrances: [{ kind: 'work', status: 'manual', work: { provider: 'dots', model: 'dots', thinking: 'max' } }],
    picker: { defaultProfile: 'neon-high',
      harnesses: [{ id: 'antigravity', name: 'Antigravity', order: 0 }, { id: 'dots', name: 'Dots', order: 1 }],
      models: [{ harnessId: 'antigravity', model: 'gemini-4-neon', profiles: ['neon-high'], defaultEffort: 'high', surfaces: ['session'] },
        { harnessId: 'dots', model: 'dots', profiles: ['dots-max'], defaultEffort: 'max', surfaces: ['session'] }] },
  }));
  let live = [];
  const availability = providerAvailability({ bin: '/fake/laa-work', run: (_bin, args, _opts, done) => {
    const result = args[1] === 'ls' ? live : [{ id: 'dots' }];
    setImmediate(() => done(null, JSON.stringify(result)));
  } });
  await availability.refresh();
  const bridge = await startBridge({ sessions: { modelsFile: file, availability } });
  t.after(() => bridge.close());
  const token = await bridge.token(['sessions:read']);
  for (const [probe, state] of [[false, []], [true, [{ id: 'dots', available: true, modelIds: ['dots'] }]],
    [true, [{ id: 'dots', available: false, reason: 'connector offline' }]]]) {
    live = state;
    const reply = await bridge.request(`/v1/session-options?catalogOnly=true&refreshProviders=${probe}`, { token });
    assert.equal(reply.status, 200);
    const data = reply.body.data;
    assert.equal(data.defaultProfile, 'neon-high');
    assert.ok(!data.profiles.some(p => p.id === 'dots-max' || p.provider === 'dots'));
    assert.ok(!data.switchProfiles.some(p => p.provider === 'dots'));
    assert.ok(!(data.harnesses ?? []).some(h => h.id === 'dots'));
  }
});

test('a provider the engine cannot run now stays listed with its reason on the label', () => {
  const engine = {
    dsh: { id: 'dsh', available: false, reason: 'Dotが接続していません。', reasonShort: 'Dotsの契約切れか未接続' },
    codex: { id: 'codex', available: false, reason: 'old engine wording' },
    claude: { id: 'claude', available: true, reason: null },
  };
  const options = sessionOptionsFrom(table, (provider) => engine[provider] ?? null);
  const byId = Object.fromEntries(options.profiles.map((p) => [p.id, p]));
  assert.equal(byId['deepseek-flash-high'].label, 'DeepSeek V4.1-Flash-1017（Dotsの契約切れか未接続のため使えません）');
  assert.equal(byId['deepseek-flash-high'].available, false);
  assert.equal(byId['deepseek-flash-high'].unavailableReason, 'Dotが接続していません。');
  // An engine that gives no short reason still says the choice cannot run.
  assert.equal(byId['sol-high'].label, 'GPT-6.1 Terra（今は使えません）');
  assert.equal(byId['opus-high'].label, 'Claude Opus 5.5');
  assert.equal(byId['opus-high'].available, undefined);
  assert.deepEqual(options.profiles.map((p) => p.id), sessionOptionsFrom(table).profiles.map((p) => p.id));
});

test('provider states come from the engine CLI, are kept a while and survive a failed read', async () => {
  const { providerAvailability } = await import('../src/sessions/availability.mjs');
  let clock = 0;
  let calls = 0;
  let answer = JSON.stringify([{ id: 'muse', available: false, reason: 'x', reasonShort: '未契約・未導入' }]);
  const run = (bin, args, opts, done) => { calls += 1; assert.deepEqual(args, ['provider', 'ls', '--json']); setImmediate(() => done(answer ? null : new Error('down'), answer ?? '')); };
  const states = providerAvailability({ bin: '/fake/laa-work', ttlMs: 1000, run, now: () => clock });
  assert.equal(states.get('muse'), null);
  await states.refresh();
  assert.equal(states.get('muse').reasonShort, '未契約・未導入');
  assert.equal(calls, 1);
  clock = 2000; answer = null;
  states.get('muse');
  await states.refresh();
  assert.equal(states.get('muse').reasonShort, '未契約・未導入');
  assert.equal(providerAvailability({ bin: null }).get('muse'), null);
});

test('providerAvailability marks models absent from live engine catalog as awaiting engine reload', async () => {
  const { providerAvailability, withAvailability } = await import('../src/sessions/availability.mjs');
  const seen = [];
  const run = (bin, args, opts, done) => {
    seen.push(args);
    if (args[1] === 'ls') {
      return setImmediate(() => done(null, JSON.stringify([
        { id: 'pi-colab-llm', available: true, models: 1 },
        { id: 'antigravity', available: true, models: 2, modelIds: ['gemini-4-neon', 'gemini-4-hydrogen'] },
      ])));
    }
    if (args[1] === 'models' && args[2] === 'pi-colab-llm') {
      return setImmediate(() => done(null, JSON.stringify([{ id: 'laa-colab-open-llm' }])));
    }
    return setImmediate(() => done(new Error('unexpected'), ''));
  };
  const states = providerAvailability({ bin: '/fake/laa-work', ttlMs: 1000, run, now: () => 0 });
  await states.refresh();
  assert.deepEqual(seen, [['provider', 'ls', '--json'], ['provider', 'models', 'pi-colab-llm', '--json']]);
  const gemma = withAvailability({ id: 'pi-colab-llm-high', label: 'Gemma 4', provider: 'pi-colab-llm', model: 'laa-colab-open-llm' }, states.get('pi-colab-llm'));
  assert.equal(gemma.available, undefined);
  const qwen4 = withAvailability({ id: 'pi-colab-qwen4-high', label: '無検閲Qwen4', provider: 'pi-colab-llm', model: 'laa-colab-open-llm-qwen4' }, states.get('pi-colab-llm'));
  assert.equal(qwen4.available, false);
  assert.match(qwen4.label, /エンジン反映待ち/);
  assert.match(qwen4.unavailableReason, /エンジン再起動後/);
  const missingRefuseless = withAvailability({ id: 'pi-deepseek-1214-abliterated-high', label: 'DS1214 Abliterated', provider: 'pi-refuseless', model: 'deepseek-v4.1-flash-abliterated' }, states.get('pi-refuseless'));
  assert.equal(missingRefuseless.available, false);
  assert.match(missingRefuseless.label, /エンジン反映待ち/);
});


test('Muse is not a Work choice: Work has no Muse CLI (owner, 2026-11-23)', () => {
  const withMuse = {
    ...table,
    profiles: { ...table.profiles, 'muse-high': { model: 'muse', harness: 'muse', effort: 'high', manual: true } },
    models: { ...table.models, muse: { label: 'Muse', modelId: 'muse' } },
    dispatch: { manual_profiles: ['muse-high'] },
  };
  for (const state of [null, { available: true }, { available: false, reason: 'Muse Code CLI is not installed' }]) {
    const options = sessionOptionsFrom(withMuse, () => state);
    assert.ok(!options.profiles.some((p) => p.provider === 'muse'));
    assert.ok(!options.switchProfiles.some((p) => p.provider === 'muse'));
  }
});

test('GPT API is a paid manual route with the openai-api: wire id (the Hermes provider; openai: resolves to the ChatGPT plan) and （API）, offered only from a manual entrance', () => {
  const api = { ...table, profiles: { ...table.profiles,
    'gpt-api-55-high': { model: 'gpt55api', harness: 'hermes-openai-api', effort: 'high', manual: true },
    'gpt-api-unlisted-high': { model: 'gpt55api', harness: 'hermes-openai-api', effort: 'xhigh', manual: true },
  }, models: { ...table.models, gpt55api: { label: 'GPT-5.5', modelId: 'gpt-5.5' } },
  // A paid route is not offered by naming it in manual_profiles alone.
  dispatch: { manual_profiles: ['gpt-api-unlisted-high'] },
  entrances: [...table.entrances, { kind: 'work', status: 'manual', work: {
    provider: 'hermes-openai-api', model: 'openai-api:{{id:gpt55api}}', thinking: 'high' } }] };
  const options = sessionOptionsFrom(api);
  assert.deepEqual(options.profiles.find((p) => p.id === 'gpt-api-55-high'), {
    id: 'gpt-api-55-high', label: 'GPT-5.5（API）', provider: 'hermes-openai-api', model: 'openai-api:gpt-5.5', effort: 'high', fast: false, metered: true,
  });
  assert.ok(!options.profiles.some((p) => p.id === 'gpt-api-unlisted-high'));
  assert.ok(options.switchProfiles.some((p) => p.id === 'gpt-api-55-high'));
  assert.equal(options.defaultProfile, 'opus-high');
  api.profiles['gpt-api-55-high'].manual = false;
  assert.ok(!sessionOptionsFrom(api).profiles.some((p) => p.id === 'gpt-api-55-high'));
});

test('Gemini on Antigravity is a subscription manual choice from manual_profiles or an entrance, never the default', () => {
  const efforts = ['low', 'medium', 'high', 'xhigh'];
  const gemini = { ...table, profiles: { ...table.profiles,
    ...Object.fromEntries(efforts.map((effort) => [`neon-${effort}`, { model: 'neon', harness: 'antigravity', effort, manual: true }])),
    'hydrogen-high': { model: 'hydrogen', harness: 'antigravity', effort: 'high', manual: true },
  }, models: { ...table.models, neon: { label: 'Gemini 4 Neon', modelId: 'gemini-4-neon' },
    hydrogen: { label: 'Gemini 4 Hydrogen', modelId: 'gemini-4-hydrogen' } },
  dispatch: { manual_profiles: efforts.map((effort) => `neon-${effort}`) },
  entrances: [...table.entrances, { kind: 'work', status: 'manual', work: { provider: 'antigravity', model: '{{id:hydrogen}}', thinking: 'high' } }] };
  const options = sessionOptionsFrom(gemini);
  const neon = options.profiles.filter((p) => p.provider === 'antigravity' && p.model === 'gemini-4-neon');
  assert.deepEqual(neon.map((p) => [p.effort, p.label, p.fast]), efforts.map((effort) => [effort, 'Gemini 4 Neon', false]));
  assert.deepEqual(options.profiles.find((p) => p.id === 'hydrogen-high'),
    { id: 'hydrogen-high', label: 'Gemini 4 Hydrogen', provider: 'antigravity', model: 'gemini-4-hydrogen', effort: 'high', fast: false });
  assert.equal(options.defaultProfile, 'opus-high');
  const unavailable = sessionOptionsFrom(gemini, (provider) => provider === 'antigravity'
    ? { available: false, reason: 'no signed-in account', reasonShort: 'サインイン済みのアカウントなし' } : null);
  assert.equal(unavailable.profiles.find((p) => p.id === 'neon-high').label, 'Gemini 4 Neon（サインイン済みのアカウントなしのため使えません）');
});

// The harness selector (2026-11-26): each profile names the harness its sessions start on, as the
// engine reports it (`laa-work provider ls --json`, work-engine.json `harnesses`). A moved provider
// stays on its own harness for Fast, so a Fast-capable profile also names that one.
test('profiles name the harness the engine starts them on, and where Fast runs', async () => {
  const engine = {
    claude: { id: 'claude', harness: 'claude', available: true },
    codex: { id: 'codex', harness: 'pi', available: true },
    dsh: { id: 'dsh', harness: 'dsh', available: false, reason: 'down', reasonShort: '停止中' },
  };
  const options = sessionOptionsFrom(table, (provider) => engine[provider] ?? null);
  const byId = Object.fromEntries(options.profiles.map((p) => [p.id, p]));
  assert.equal(byId['opus-high'].harness, 'pi');
  assert.equal(byId['opus-high'].fastHarness, undefined, 'Claude Max has no separate Fast harness');
  assert.equal(byId['sol-high'].harness, 'pi');
  assert.equal(byId['sol-high'].fastHarness, 'codex', 'Fast keeps a moved Codex session on Codex');
  assert.equal(byId['sol-high'].provider, 'codex', 'the launch body still names the provider');
  assert.equal(byId['deepseek-flash-high'].harness, 'dsh');
  assert.equal(byId['deepseek-flash-high'].available, false);
  // Before the engine has answered nothing is claimed.
  assert.equal(sessionOptionsFrom(table).profiles.find((p) => p.id === 'sol-high').harness, undefined);
  // The daemon snapshot carries the harness a running session is on.
  const { snapshot } = await import('../src/sessions/daemon.mjs');
  assert.equal(snapshot({ provider: 'codex', harness: 'pi', status: 'idle' }, Date.now()).harness, 'pi');
  assert.equal(snapshot({ provider: 'codex', runtimeInfo: { extra: { harness: 'codex' } }, status: 'idle' }, Date.now()).harness, 'codex');
  assert.equal(snapshot({ provider: 'claude', status: 'idle' }, Date.now()).harness, null);
});

// Claude Code and Pi on their API keys (2026-11-26): the engine's own providers, offered only by
// hand behind an exact manual entrance, marked metered, never the default; a subscription
// profile never carries the mark.
test('Claude Code and Pi API routes are manual, metered choices behind an exact entrance', () => {
  const api = { ...table, profiles: { ...table.profiles,
    'opus-api-high': { model: 'opus', harness: 'claude-api', effort: 'high', manual: true },
    'sol-api-high': { model: 'terra', harness: 'pi-openai-api', effort: 'high', manual: true },
  }, entrances: [...table.entrances,
    { kind: 'paseo', status: 'manual', paseo: { provider: 'claude-api', model: '{{id:opus}}', thinking: 'high' } },
    { kind: 'work', status: 'manual', work: { provider: 'pi-openai-api', model: '{{id:terra}}', thinking: 'high' } },
  ] };
  const options = sessionOptionsFrom(api);
  const byId = Object.fromEntries(options.profiles.map((p) => [p.id, p]));
  assert.deepEqual(byId['opus-api-high'], { id: 'opus-api-high', label: 'Claude Opus 5.5（API）', provider: 'claude-api',
    model: 'claude-opus-5-5', effort: 'high', fast: false, metered: true });
  // Owner 2026-12-21: pi-openai-api is permanently excluded from active choices (no paid OpenAI API).
  assert.equal(byId['sol-api-high'], undefined);
  assert.equal(byId['opus-high'].metered, undefined, 'a subscription route is not marked');
  assert.equal(options.defaultProfile, 'opus-high');
  // Without its manual entrance a metered route is not offered.
  const bare = sessionOptionsFrom({ ...api, entrances: table.entrances });
  assert.ok(!bare.profiles.some((p) => ['claude-api', 'pi-openai-api'].includes(p.provider)));
  // A metered profile not marked manual is never offered.
  const auto = structuredClone(api); auto.profiles['opus-api-high'].manual = false;
  assert.ok(!sessionOptionsFrom(auto).profiles.some((p) => p.id === 'opus-api-high'));
});

test('only GPT-6.3 Astra via Pi is active for Session and Chat', async () => {
  const { readFileSync } = await import('node:fs');
  const liveTable = JSON.parse(readFileSync('/Users/laa/hq/harness/models.json', 'utf8'));
  const standingTable = structuredClone(liveTable);
  if (standingTable.dispatch?.astraParentWindow) standingTable.dispatch.astraParentWindow.enabled = false;
  const options = sessionOptionsFrom(standingTable);
  const piGptModels = options.models.filter((m) => m.provider === 'pi');
  assert.deepEqual(
    piGptModels.map((m) => [m.harnessId, m.model, m.label, m.billing, m.metered ?? false, m.onHold]),
    [
      ['pi', 'gpt-6.3-astra', 'GPT-6.3 Astra', undefined, false, false],
    ],
  );
  // GPT-6.2 Astra is retired; paid OpenAI API (gpt-6.3-astra-api-high / pi-openai-api) must NOT appear as an active choice.
  assert.ok(!options.models.some((m) => m.provider === 'codex' || m.provider === 'pi-openai-api'
    || m.model === 'gpt-6-luna' || m.model === 'gpt-6.2-astra'));
  assert.ok(!options.profiles.some((p) => p.id === 'gpt-6.3-astra-api-high' || p.provider === 'pi-openai-api'));
  const chatPiGpt = options.chat.models.filter((m) => m.provider === 'pi');
  const levels = ['low', 'medium', 'high', 'xhigh'];
  for (const row of [piGptModels[0], chatPiGpt[0]]) {
    assert.deepEqual(row.efforts, levels);
    assert.equal(row.defaultEffort, 'high');
  }
  for (const effort of levels) {
    assert.ok(!options.profiles.some(p => p.id === `pi-gpt-6.3-astra-${effort}`));
    const choice = options.switchProfiles.find(p => p.id === `pi-gpt-6.3-astra-${effort}`);
    assert.deepEqual([choice.provider, choice.model, choice.effort], ['pi', 'gpt-6.3-astra', effort]);
  }
  assert.deepEqual(
    chatPiGpt.map((m) => [m.chatProvider, m.chatModel, m.onHold]),
    [
      ['laa-pi', 'gpt-6.3-astra', false],
    ],
  );
});

test('on_hold pools emit onHold:true, retired Refuseless is excluded, and uncensored Colab/local models isolate to laa-monet-uncensored', () => {
  const twoTier = {
    pools: {
      'claude-ultra': { status: 'active' },
      local: { status: 'active' },
      'colab-llm': { status: 'manual' },
      'chatgpt-sub': { status: 'on_hold' },
      'opencode-go': { status: 'on_hold' },
      refuseless: { status: 'retired' },
    },
    models: {
      'claude-opus-5-5': { label: 'Claude Opus 5.5', modelId: 'claude-opus-5-5' },
      'local-qwen3.5-4b': { label: 'Qwen 3.5 4B', modelId: 'qwen3.5:4b' },
      'local-qwen3.5-9b-abliterated': { label: 'Qwen 3.5 9B Abliterated', modelId: 'qwen3.5-abliterated:9b' },
      'local-qwen3.5-4b-abliterated': { label: 'Qwen 3.5 4B Abliterated', modelId: 'qwen3.5-abliterated:4b' },
      'colab-qwen4-35b-a3b-ja-fixed': { label: 'Qwen 4 35B Uncensored ja-fixed', modelId: 'laa-colab-open-llm-qwen4-ja', uncensored: true, nonCommercial: true },
      'colab-gemma-4-26b-a4b': { label: 'Gemma 4 26B-A4B Abliterated', modelId: 'laa-colab-open-llm', uncensored: true },
      'colab-qwen3.6-35b-a3b': { label: 'Qwen 3.6 35B (retired)', modelId: 'laa-colab-open-llm-qwen36', uncensored: true, status: 'retired' },
      'colab-qwen4-35b-a3b': { label: 'Qwen 4 35B Uncensored', modelId: 'laa-colab-open-llm-qwen4', uncensored: true },
      'colab-qwen4-35b-a3b-std': { label: 'Qwen 4 35B Standard', modelId: 'laa-colab-open-llm-qwen4-std', uncensored: false },
      'colab-qwen3.5-122b-a10b': { label: 'Qwen 3.5 122B (retired)', modelId: 'laa-colab-open-llm-heavy', uncensored: true, status: 'retired' },
      'gpt-6.2-sol': { label: 'GPT-6.2 Sol', modelId: 'gpt-6.2-sol' },
      'minimax-m4': { label: 'MiniMax M4', modelId: 'minimax-m4' },
      'kimi-abliterated': { label: 'Kimi Abliterated', modelId: 'kimi-k3.1-pro-abliterated' },
    },
    profiles: {
      'opus-medium': { model: 'claude-opus-5-5', harness: 'claude', effort: 'medium', pool: 'claude-ultra' },
      'pi-local-medium': { model: 'local-qwen3.5-4b', harness: 'pi-local', effort: 'medium', manual: true, pool: 'local' },
      'pi-local-uncensored-9b-high': { model: 'local-qwen3.5-9b-abliterated', harness: 'pi-local', effort: 'high', manual: true, pool: 'local' },
      'pi-local-uncensored-4b-medium': { model: 'local-qwen3.5-4b-abliterated', harness: 'pi-local', effort: 'medium', manual: true, pool: 'local' },
      'pi-colab-qwen4-ja-medium': { model: 'colab-qwen4-35b-a3b-ja-fixed', harness: 'pi-colab-llm', effort: 'medium', manual: true, pool: 'colab-llm' },
      'pi-colab-llm-medium': { model: 'colab-gemma-4-26b-a4b', harness: 'pi-colab-llm', effort: 'medium', manual: true, pool: 'colab-llm' },
      'pi-colab-qwen36-medium': { model: 'colab-qwen3.6-35b-a3b', harness: 'pi-colab-llm', effort: 'medium', manual: true, pool: 'colab-llm' },
      'pi-colab-qwen4-medium': { model: 'colab-qwen4-35b-a3b', harness: 'pi-colab-llm', effort: 'medium', manual: true, pool: 'colab-llm' },
      'pi-colab-qwen4-std-medium': { model: 'colab-qwen4-35b-a3b-std', harness: 'pi-colab-llm', effort: 'medium', manual: true, pool: 'colab-llm' },
      'pi-colab-heavy-medium': { model: 'colab-qwen3.5-122b-a10b', harness: 'pi-colab-llm', effort: 'medium', manual: true, pool: 'colab-llm' },
      'pi-sol-medium': { model: 'gpt-6.2-sol', harness: 'pi', effort: 'medium', manual: true, pool: 'chatgpt-sub' },
      'pi-minimax-m4-high': { model: 'minimax-m4', harness: 'pi-opencode-go', effort: 'high', manual: true, pool: 'opencode-go' },
      'pi-kimi-abliterated-high': { model: 'kimi-abliterated', harness: 'pi-refuseless', effort: 'high', manual: true, pool: 'refuseless' },
    },
    entrances: [
      { kind: 'work', status: 'manual', work: { provider: 'pi-local', model: '{{id:local-qwen3.5-4b}}', thinking: null } },
      { kind: 'work', status: 'manual', work: { provider: 'pi-local', model: '{{id:local-qwen3.5-9b-abliterated}}', thinking: null } },
      { kind: 'work', status: 'manual', work: { provider: 'pi-local', model: '{{id:local-qwen3.5-4b-abliterated}}', thinking: null } },
      { kind: 'work', status: 'manual', work: { provider: 'pi-colab-llm', model: '{{id:colab-qwen4-35b-a3b-ja-fixed}}', thinking: null } },
      { kind: 'work', status: 'manual', work: { provider: 'pi-colab-llm', model: '{{id:colab-gemma-4-26b-a4b}}', thinking: null } },
      { kind: 'work', status: 'manual', work: { provider: 'pi-colab-llm', model: '{{id:colab-qwen3.6-35b-a3b}}', thinking: null } },
      { kind: 'work', status: 'manual', work: { provider: 'pi-colab-llm', model: '{{id:colab-qwen4-35b-a3b}}', thinking: null } },
      { kind: 'work', status: 'manual', work: { provider: 'pi-colab-llm', model: '{{id:colab-qwen4-35b-a3b-std}}', thinking: null } },
      { kind: 'work', status: 'manual', work: { provider: 'pi-colab-llm', model: '{{id:colab-qwen3.5-122b-a10b}}', thinking: null } },
      { kind: 'work', status: 'manual', work: { provider: 'pi', model: '{{id:gpt-6.2-sol}}', thinking: 'medium' } },
      { kind: 'work', status: 'manual', work: { provider: 'pi-opencode-go', model: '{{id:minimax-m4}}', thinking: null } },
      { kind: 'work', status: 'manual', work: { provider: 'pi-refuseless', model: '{{id:kimi-abliterated}}', thinking: 'high' } },
    ],
    employees: {
      providers: {
        claude: 'claude-subscription-directsdk-experimental',
        'pi-local': 'laa-pi',
        'pi-colab-llm': 'laa-pi',
        pi: 'laa-pi',
        'pi-opencode-go': 'laa-pi',
      },
    },
    picker: {
      defaultProfile: 'opus-medium',
      harnesses: [
        { id: 'hermes', name: 'Hermes', order: 0 },
        { id: 'claude', name: 'Claude', order: 1 },
        { id: 'pi', name: 'Pi', order: 2 },
      ],
      models: [
        { harnessId: 'claude', model: 'claude-opus-5-5', profiles: ['opus-medium'], defaultEffort: 'medium', surfaces: ['session', 'chat'] },
        { harnessId: 'pi', model: 'local-qwen3.5-4b', profiles: ['pi-local-medium'], defaultEffort: 'medium', surfaces: ['session', 'chat'] },
        { harnessId: 'pi', model: 'local-qwen3.5-9b-abliterated', profiles: ['pi-local-uncensored-9b-high'], defaultEffort: 'high', surfaces: ['session', 'chat'] },
        { harnessId: 'pi', model: 'local-qwen3.5-4b-abliterated', profiles: ['pi-local-uncensored-4b-medium'], defaultEffort: 'medium', surfaces: ['session', 'chat'] },
        { harnessId: 'pi', model: 'colab-qwen4-35b-a3b-ja-fixed', profiles: ['pi-colab-qwen4-ja-medium'], defaultEffort: 'medium', surfaces: ['session', 'chat'] },
        { harnessId: 'pi', model: 'colab-gemma-4-26b-a4b', profiles: ['pi-colab-llm-medium'], defaultEffort: 'medium', surfaces: ['session', 'chat'] },
        { harnessId: 'pi', model: 'colab-qwen3.6-35b-a3b', profiles: ['pi-colab-qwen36-medium'], defaultEffort: 'medium', surfaces: ['session', 'chat'] },
        { harnessId: 'pi', model: 'colab-qwen4-35b-a3b', profiles: ['pi-colab-qwen4-medium'], defaultEffort: 'medium', surfaces: ['session', 'chat'] },
        { harnessId: 'pi', model: 'colab-qwen4-35b-a3b-std', profiles: ['pi-colab-qwen4-std-medium'], defaultEffort: 'medium', surfaces: ['session', 'chat'] },
        { harnessId: 'pi', model: 'colab-qwen3.5-122b-a10b', profiles: ['pi-colab-heavy-medium'], defaultEffort: 'medium', surfaces: ['session', 'chat'] },
        { harnessId: 'pi', model: 'gpt-6.2-sol', profiles: ['pi-sol-medium'], defaultEffort: 'medium', surfaces: ['session', 'chat'] },
        { harnessId: 'pi', model: 'minimax-m4', profiles: ['pi-minimax-m4-high'], defaultEffort: 'high', surfaces: ['session', 'chat'] },
        { harnessId: 'pi', model: 'kimi-abliterated', profiles: ['pi-kimi-abliterated-high'], defaultEffort: 'high', surfaces: ['session', 'chat'] },
      ],
    },
  };
  const opts = sessionOptionsFrom(twoTier);
  assert.equal(opts.defaultProfile, null);
  const byModel = Object.fromEntries(opts.models.map((m) => [m.model, m]));
  // 2026-12-14: Mac mini Local LLM (pi-local) is retired from pickers; Colab Open-LLM models stay active.
  assert.equal(byModel['qwen3.5:4b'], undefined, 'retired pi-local must not appear');
  assert.equal(byModel['qwen3.5-abliterated:9b'], undefined, 'retired pi-local must not appear');
  assert.equal(byModel['qwen3.5-abliterated:4b'], undefined, 'retired pi-local must not appear');
  assert.equal(byModel['kimi-k3.1-pro-abliterated'], undefined, 'retired Refuseless must not appear');
  assert.equal(byModel['laa-colab-open-llm-qwen4-ja'].billing, undefined);
  assert.equal(byModel['laa-colab-open-llm-qwen4-ja'].nonConfidential, true);
  assert.equal(byModel['laa-colab-open-llm-qwen4-ja'].nonCommercial, true);
  assert.equal(byModel['laa-colab-open-llm-qwen4-ja'].uncensored, true);
  assert.equal(opts.switchProfiles.find((p) => p.id === 'pi-colab-qwen4-ja-medium').nonCommercial, true);
  assert.equal(byModel['laa-colab-open-llm'].billing, undefined);
  assert.equal(byModel['laa-colab-open-llm'].nonConfidential, true);
  assert.equal(byModel['laa-colab-open-llm'].nonCommercial, undefined);
  assert.equal(byModel['laa-colab-open-llm'].uncensored, true);
  assert.equal(byModel['laa-colab-open-llm-qwen4'].billing, undefined);
  assert.equal(byModel['laa-colab-open-llm-qwen4'].nonConfidential, true);
  assert.equal(byModel['laa-colab-open-llm-qwen4'].uncensored, true);
  // 2026-12-07: per-model safety — standard Qwen 4 is explicitly non-uncensored, manual, public-only; retired rows are hidden.
  const std = byModel['laa-colab-open-llm-qwen4-std'];
  assert.equal(std.uncensored, false);
  assert.equal(std.nonConfidential, true);
  assert.equal(std.manual, true);
  assert.equal(std.billing, undefined);
  assert.equal(opts.switchProfiles.find((p) => p.id === 'pi-colab-qwen4-std-medium').uncensored, false);
  assert.equal(byModel['laa-colab-open-llm-qwen36'], undefined, 'retired Colab Qwen 3.6 35B must not appear');
  assert.equal(opts.profiles.some((p) => p.id === 'pi-colab-qwen36-medium'), false);
  assert.equal(byModel['laa-colab-open-llm-heavy'], undefined, 'retired Colab Qwen 3.5 122B must not appear');
  assert.equal(opts.profiles.some((p) => p.id === 'pi-colab-heavy-medium'), false);
  assert.equal(byModel['gpt-6.2-sol'], undefined);
  // Owner 2026-12-20: On Hold pools are completely excluded from Model Selection (Session & Chat).
  assert.equal(byModel['minimax-m4'], undefined);
  const monetUncChat = opts.chat.models.filter((m) => m.chatProvider === 'laa-monet-uncensored');
  assert.deepEqual(
    monetUncChat.map((m) => m.chatModel).sort(),
    ['laa-colab-open-llm', 'laa-colab-open-llm-qwen4', 'laa-colab-open-llm-qwen4-ja'],
  );
  assert.ok(monetUncChat.every((m) => m.uncensored === true && m.onHold === undefined && m.metered === undefined));
  assert.equal(monetUncChat.find((m) => m.chatModel === 'laa-colab-open-llm-qwen4-ja').nonCommercial, true);
  assert.equal(monetUncChat.find((m) => m.chatModel === 'laa-colab-open-llm-qwen4-ja').nonConfidential, true);
  assert.equal(monetUncChat.some((m) => m.chatModel === 'laa-colab-open-llm-qwen4-std'), false, 'standard Qwen 4 must never enter laa-monet-uncensored');
  const piChatByModel = Object.fromEntries(opts.chat.models.filter((m) => m.chatProvider === 'laa-pi').map((m) => [m.chatModel, m]));
  assert.equal(piChatByModel['qwen3.5:4b'], undefined, 'retired pi-local must not appear in Staff Chat');
  // h1-3b: uncensored Colab/local models stay strictly on laa-monet-uncensored and never leak onto laa-pi.
  assert.equal(piChatByModel['laa-colab-open-llm'], undefined);
  assert.equal(piChatByModel['laa-colab-open-llm-qwen4'], undefined);
  assert.equal(piChatByModel['laa-colab-open-llm-qwen4-ja'], undefined);
  assert.equal(piChatByModel['qwen3.5-abliterated:4b'], undefined);
  assert.equal(piChatByModel['qwen3.5-abliterated:9b'], undefined);
  assert.equal(piChatByModel['laa-colab-open-llm-qwen4-std'].uncensored, false);
  assert.equal(piChatByModel['laa-colab-open-llm-qwen4-std'].nonConfidential, true);
  assert.equal(piChatByModel['laa-colab-open-llm-qwen4-std'].manual, true);
  assert.equal(piChatByModel['laa-colab-open-llm-qwen36'], undefined);
  assert.equal(piChatByModel['laa-colab-open-llm-heavy'], undefined);
  assert.equal(piChatByModel['gpt-6.2-sol'], undefined);
  assert.equal(piChatByModel['minimax-m4'], undefined);
  assert.equal(piChatByModel['kimi-k3.1-pro-abliterated'], undefined);
});

test('Pi Google AI Ultra seats (pi-google) are session-only manual nonConfidential choices with Unpaid Terms notice', () => {
  const piGoogleTable = {
    profiles: {
      'neon-high': { model: 'gemini-4-neon', harness: 'antigravity', effort: 'high' },
      'pi-neon-high': { model: 'gemini-4-neon', harness: 'pi-google', effort: 'high', manual: true, gate: false },
      'pi-neon-xhigh': { model: 'gemini-4-neon', harness: 'pi-google', effort: 'xhigh', manual: true, gate: false },
      'pi-hydrogen-high': { model: 'gemini-4-hydrogen', harness: 'pi-google', effort: 'high', manual: true, gate: false },
    },
    models: {
      'gemini-4-neon': { label: 'Gemini 4 Neon', modelId: 'gemini-4-neon' },
      'gemini-4-hydrogen': { label: 'Gemini 4 Hydrogen', modelId: 'gemini-4-hydrogen' },
    },
    entrances: [
      { kind: 'work', status: 'active', work: { provider: 'antigravity', model: 'gemini-4-neon', thinking: null } },
      { kind: 'work', status: 'manual', work: { provider: 'pi-google', model: 'gemini-4-neon', thinking: null } },
      { kind: 'work', status: 'manual', work: { provider: 'pi-google', model: 'gemini-4-hydrogen', thinking: null } },
    ],
    picker: {
      defaultProfile: 'neon-high',
      harnesses: [
        { id: 'antigravity', name: 'Antigravity', order: 0 },
        { id: 'pi', name: 'Pi', order: 1 },
      ],
      models: [
        { harnessId: 'antigravity', model: 'gemini-4-neon', profiles: ['neon-high'], defaultEffort: 'high', surfaces: ['session', 'chat'] },
        { harnessId: 'pi', model: 'gemini-4-neon', profiles: ['pi-neon-high', 'pi-neon-xhigh'], defaultEffort: 'high', surfaces: ['session'] },
        { harnessId: 'pi', model: 'gemini-4-hydrogen', profiles: ['pi-hydrogen-high'], defaultEffort: 'high', surfaces: ['session'] },
      ],
    },
  };
  const ready = sessionOptionsFrom(piGoogleTable, (provider) => provider === 'pi-google' ? { id: 'pi-google', available: true, reason: null } : null);
  const piGoogleModels = ready.models.filter((m) => m.provider === 'pi-google');
  assert.deepEqual(piGoogleModels.map((m) => m.model).sort(), ['gemini-4-hydrogen', 'gemini-4-neon']);
  for (const m of piGoogleModels) {
    assert.equal(m.manual, true);
    assert.equal(m.nonConfidential, true);
    assert.equal(m.metered, undefined);
    assert.deepEqual(m.surfaces, ['session']);
    assert.equal(m.billing, undefined);
  }
  const neonPi = piGoogleModels.find((m) => m.model === 'gemini-4-neon');
  assert.deepEqual(neonPi.efforts, ['high', 'xhigh']);
  assert.deepEqual(neonPi.profiles, ['pi-neon-high', 'pi-neon-xhigh']);
  // Never exposed in Staff Chat and never the default profile.
  assert.equal(ready.chat.models.some((m) => m.provider === 'pi-google'), false);
  assert.notEqual(ready.defaultProfile, 'pi-neon-high');

  const unauth = sessionOptionsFrom(piGoogleTable, (provider) => (
    provider === 'pi-google'
      ? { id: 'pi-google', available: false, reason: 'Googleサインイン待ち', reasonShort: 'Googleのサインイン待ち' }
      : null
  ));
  const piNeon = unauth.switchProfiles.find((p) => p.id === 'pi-neon-high');
  assert.equal(piNeon.available, false);
  assert.equal(piNeon.nonConfidential, true);
  assert.match(piNeon.label, /Googleのサインイン待ち/);
});

test('mandatory Pi-Google transport does not replace the canonical neon-high parent choice', () => {
  const table = {
    availability: { piGoogle: { enabled: true } },
    dispatch: { googleRoute: { parent: 'pi-google', child: 'pi-google', routine: 'pi-google', mandatoryAllRoutes: true } },
    profiles: {
      'neon-high': { model: 'gemini-4-neon', harness: 'antigravity', effort: 'high' },
      'pi-neon-high': { model: 'gemini-4-neon', harness: 'pi-google', effort: 'high', manual: true, gate: true },
      'pi-hydrogen-high': { model: 'gemini-4-hydrogen', harness: 'pi-google', effort: 'high', manual: true, gate: true },
    },
    models: {
      'gemini-4-neon': { label: 'Gemini 4 Neon', modelId: 'gemini-4-neon' },
      'gemini-4-hydrogen': { label: 'Gemini 4 Hydrogen', modelId: 'gemini-4-hydrogen' },
    },
    entrances: [
      { kind: 'work', status: 'manual', work: { provider: 'pi-google', model: '{{id:gemini-4-neon}}', thinking: null } },
      { kind: 'work', status: 'manual', work: { provider: 'pi-google', model: '{{id:gemini-4-hydrogen}}', thinking: null } },
    ],
    employees: { providers: { 'pi-google': 'laa-pi', antigravity: 'laa-agy' } },
    picker: {
      defaultProfile: 'neon-high',
      harnesses: [
        { id: 'hermes', name: 'Hermes', order: 0 },
        { id: 'antigravity', name: 'Antigravity', order: 1 },
        { id: 'pi', name: 'Pi', order: 3 },
      ],
      models: [
        { harnessId: 'antigravity', model: 'gemini-4-neon', profiles: ['neon-high'], defaultEffort: 'high', surfaces: ['session', 'chat'] },
        { harnessId: 'pi', model: 'gemini-4-neon', profiles: ['pi-neon-high'], defaultEffort: 'high', surfaces: ['session', 'chat'] },
        { harnessId: 'pi', model: 'gemini-4-hydrogen', profiles: ['pi-hydrogen-high'], defaultEffort: 'high', surfaces: ['session', 'chat'] },
      ],
    },
  };
  const opts = sessionOptionsFrom(table, (provider) => provider === 'pi-google' ? { id: 'pi-google', available: true, modelIds: ['gemini-4-neon', 'gemini-4-hydrogen'] } : null);
  assert.equal(opts.defaultProfile, 'neon-high');
  for (const p of opts.switchProfiles.filter((row) => row.provider === 'pi-google')) {
    assert.equal(p.nonConfidential, false);
    assert.equal(p.billing, undefined);
  }
  for (const m of opts.models.filter((row) => row.provider === 'pi-google')) {
    assert.equal(m.nonConfidential, false);
  }
  for (const cm of opts.chat.models.filter((row) => row.provider === 'pi-google')) {
    assert.equal(cm.nonConfidential, false);
  }
});

test('h1-3a: active pi-google subscription supersedes earlier metered pi-gemini-api on (laa-pi, gemini-4-neon)', () => {
  const table = {
    availability: { piGoogle: { enabled: true }, googleAiUltra: { enabled: true }, piGeminiApi: { enabled: true } },
    dispatch: { googleRoute: { parent: 'pi-google', child: 'pi-google', routine: 'pi-google', mandatoryAllRoutes: true } },
    pools: {
      'gemini-api': { label: 'Gemini API', billing: 'Gemini API（月上限解除・自動チャージOFF）', metered: true },
      'google-ai-ultra': { label: 'Google AI Ultra', billing: 'Google AI Ultra（Pi 最優先）' },
    },
    profiles: {
      'neon-high': { model: 'gemini-4-neon', harness: 'antigravity', effort: 'high' },
      'pi-api-neon-high': { model: 'gemini-4-neon', harness: 'pi-gemini-api', effort: 'high', manual: true, pool: 'gemini-api' },
      'pi-neon-medium': { model: 'gemini-4-neon', harness: 'pi-google', effort: 'medium', manual: true, pool: 'google-ai-ultra' },
      'pi-neon-high': { model: 'gemini-4-neon', harness: 'pi-google', effort: 'high', manual: true, pool: 'google-ai-ultra' },
      'pi-neon-xhigh': { model: 'gemini-4-neon', harness: 'pi-google', effort: 'xhigh', manual: true, pool: 'google-ai-ultra' },
    },
    models: {
      'gemini-4-neon': { label: 'Gemini 4 Neon', modelId: 'gemini-4-neon' },
    },
    entrances: [
      { kind: 'work', status: 'active', work: { provider: 'antigravity', model: '{{id:gemini-4-neon}}', thinking: null } },
      { kind: 'work', status: 'manual', work: { provider: 'pi-gemini-api', model: '{{id:gemini-4-neon}}', thinking: null } },
      { kind: 'work', status: 'manual', work: { provider: 'pi-google', model: '{{id:gemini-4-neon}}', thinking: null } },
    ],
    employees: { providers: { antigravity: 'laa-agy', 'pi-gemini-api': 'laa-pi', 'pi-google': 'laa-pi' } },
    picker: {
      defaultProfile: 'neon-high',
      harnesses: [
        { id: 'hermes', name: 'Hermes', order: 0 },
        { id: 'antigravity', name: 'Antigravity', order: 1 },
        { id: 'pi', name: 'Pi', order: 2 },
      ],
      models: [
        { harnessId: 'antigravity', model: 'gemini-4-neon', profiles: ['neon-high'], defaultEffort: 'high', surfaces: ['session', 'chat'] },
        { harnessId: 'pi', model: 'gemini-4-neon', profiles: ['pi-api-neon-high'], defaultEffort: 'high', surfaces: ['session', 'chat'] },
        { harnessId: 'pi', model: 'gemini-4-neon', profiles: ['pi-neon-medium', 'pi-neon-high', 'pi-neon-xhigh'], defaultEffort: 'high', surfaces: ['session', 'chat'] },
      ],
    },
  };
  const opts = sessionOptionsFrom(table, (p) => ({ id: p, available: true, modelIds: ['gemini-4-neon'] }));
  const row = opts.chat.models.find((m) => m.chatProvider === 'laa-pi' && m.chatModel === 'gemini-4-neon');
  assert.ok(row);
  assert.equal(row.provider, 'pi-google');
  assert.equal(row.metered, undefined);
  assert.deepEqual(row.efforts, ['medium', 'high', 'xhigh']);
});

test('retired Muse Ember 1.1 Free (pi-opencode-free) is excluded even without retired flag, while Ember 1.1 Go stays active and DS1214 Free is worker-only', () => {
  const table = {
    pools: {
      'google-ai-ultra': { group: 'main', status: 'active' },
      'opencode-free': { group: 'ended', status: 'retired', ends: '2026-12-15' },
      'opencode-go': { group: 'small', status: 'active' },
      'opencode-zen-free': { group: 'small', status: 'manual' },
    },
    models: {
      'gemini-4-neon': { label: 'Gemini 4 Neon', modelId: 'gemini-4-neon' },
      'muse-ember-1.1-free': { label: 'Muse Ember 1.1 Free', modelId: 'muse-ember-1.1-free' },
      'muse-ember-1.1': { label: 'Ember 1.1 — Muse Ember 1.1', modelId: 'muse-ember-1.1' },
      'deepseek-flash-free': { label: 'DS1214 Free', modelId: 'opencode/deepseek-v4.1-flash-free' },
    },
    profiles: {
      'neon-high': { model: 'gemini-4-neon', harness: 'antigravity', effort: 'high', pool: 'google-ai-ultra' },
      'pi-muse-ember-1.1-free-high': { model: 'muse-ember-1.1-free', harness: 'pi-opencode-free', effort: 'high', manual: true, gate: false },
      'pi-muse-ember-1.1-go-high': { model: 'muse-ember-1.1', harness: 'pi-opencode-go', effort: 'high', manual: true, gate: false, pool: 'opencode-go' },
      'pi-muse-ember-1.1-go-xhigh': { model: 'muse-ember-1.1', harness: 'pi-opencode-go', effort: 'xhigh', manual: true, gate: false, pool: 'opencode-go' },
      'opencode-deepseek-flash-free-high': { model: 'deepseek-flash-free', harness: 'opencode-free', effort: 'high', manual: true, gate: false, pool: 'opencode-zen-free' },
    },
    entrances: [
      { kind: 'work', status: 'manual', work: { provider: 'pi-opencode-free', model: '{{id:muse-ember-1.1-free}}', thinking: null } },
      { kind: 'work', status: 'manual', work: { provider: 'pi-opencode-go', model: '{{id:muse-ember-1.1}}', thinking: null } },
      { kind: 'work', status: 'manual', work: { provider: 'opencode-free', model: '{{id:deepseek-flash-free}}', thinking: null } },
    ],
    picker: {
      defaultProfile: 'neon-high',
      harnesses: [
        { id: 'antigravity', name: 'Antigravity', order: 1 },
        { id: 'pi', name: 'Pi', order: 3 },
      ],
      models: [
        { harnessId: 'antigravity', model: 'gemini-4-neon', profiles: ['neon-high'], defaultEffort: 'high', surfaces: ['session'] },
        { harnessId: 'pi', model: 'muse-ember-1.1-free', profiles: ['pi-muse-ember-1.1-free-high'], defaultEffort: 'high', surfaces: ['session'] },
        { harnessId: 'pi', model: 'muse-ember-1.1', profiles: ['pi-muse-ember-1.1-go-high', 'pi-muse-ember-1.1-go-xhigh'], defaultEffort: 'high', surfaces: ['session'] },
      ],
    },
  };
  const opts = sessionOptionsFrom(table);
  assert.equal(opts.models.find((m) => m.model === 'muse-ember-1.1-free'), undefined, 'retired Ember Free must be excluded');
  assert.equal(opts.profiles.find((p) => p.provider === 'pi-opencode-free'), undefined, 'retired pi-opencode-free must be excluded');
  const emberGo = opts.models.find((m) => m.model === 'muse-ember-1.1');
  assert.ok(emberGo, 'active Ember 1.1 Go must remain listed');
  assert.equal(emberGo.harnessId, 'pi');
  assert.equal(emberGo.provider, 'pi-opencode-go');
  assert.equal(emberGo.nonConfidential, true);
  assert.equal(emberGo.manual, true);
  assert.deepEqual(emberGo.efforts, ['high', 'xhigh']);
  // DS1214 Free is NOT in picker arrays, but IS recorded as worker-only in canonical catalog.
  assert.equal(opts.models.find((m) => /deepseek-v4\.1-flash-free/.test(m.model)), undefined);
  assert.equal(opts.profiles.find((p) => p.provider === 'opencode-free'), undefined);
  const dsFreeCat = opts.catalog.entries.find((e) => e.id === 'opencode-free:opencode/deepseek-v4.1-flash-free');
  assert.ok(dsFreeCat, 'DS1214 Free must appear as worker-only entry in catalog');
  assert.deepEqual(dsFreeCat.surfaces, ['worker']);
  assert.equal(dsFreeCat.restrictions.workParent, 'forbidden');
  assert.equal(dsFreeCat.restrictions.separateFromGo, true);
  assert.equal(opts.defaultProfile, 'neon-high');
});

test('picker chatEfforts exposes Carbon low/medium/high in Chat without widening Work session profiles', () => {
  const table = {
    models: {
      'gemini-4-neon': { label: 'Gemini 4 Neon', modelId: 'gemini-4-neon' },
      'gemini-4-carbon': { label: 'Gemini 4 Carbon', modelId: 'gemini-4-carbon' },
    },
    profiles: {
      'neon-high': { model: 'gemini-4-neon', harness: 'antigravity', effort: 'high', pool: 'google-ai-ultra' },
      'carbon-high': { model: 'gemini-4-carbon', harness: 'antigravity', effort: 'high', pool: 'google-ai-ultra' },
    },
    employees: { providers: { antigravity: 'laa-agy' } },
    picker: {
      defaultProfile: 'neon-high',
      harnesses: [
        { id: 'hermes', name: 'Hermes', order: 0 },
        { id: 'antigravity', name: 'Antigravity', order: 1 },
      ],
      models: [
        { harnessId: 'antigravity', model: 'gemini-4-neon', profiles: ['neon-high'], defaultEffort: 'high', surfaces: ['session', 'chat'] },
        {
          harnessId: 'antigravity',
          model: 'gemini-4-carbon',
          profiles: ['carbon-high'],
          chatEfforts: ['low', 'medium', 'high'],
          defaultEffort: 'high',
          surfaces: ['session', 'chat'],
        },
      ],
    },
  };
  const opts = sessionOptionsFrom(table);
  const workCarbon = opts.models.find((m) => m.model === 'gemini-4-carbon');
  const chatCarbon = opts.chat.models.find((m) => m.chatProvider === 'laa-agy' && m.chatModel === 'gemini-4-carbon');
  assert.deepEqual(workCarbon.efforts, ['high']);
  assert.deepEqual(workCarbon.profiles, ['carbon-high']);
  assert.deepEqual(chatCarbon.efforts, ['low', 'medium', 'high']);
  assert.equal(chatCarbon.defaultEffort, 'high');
});

test('live /v1/session-options route excludes On Hold and local/Colab LLMs and keeps Session/Chat parity minus Orchestrator and Ultra Opus', async () => {
  const { createSessionRoutes } = await import('../src/routes/sessions.mjs');
  const { sessionOptionsReader } = await import('../src/sessions/options.mjs');
  const readOptions = sessionOptionsReader({ file: '/Users/laa/hq/harness/models.json', requirePicker: true });
  const routes = createSessionRoutes({ sessions: {}, sessionOptions: readOptions });
  const optRoute = routes.find((r) => r.method === 'GET' && r.path === '/v1/session-options');
  assert.ok(optRoute, '/v1/session-options route must exist');
  const res = await optRoute.handler({ req: { url: '/v1/session-options?catalogOnly=true' } });
  assert.equal(res.status, 200);
  const data = res.data;

  // Owner 2026-12-20: On Hold (OpenCode Go) removed from Model Selection, zero billing subtitles,
  // API routes distinguished by `(API)` label, and Chat equals Session minus Orchestrator.
  assert.equal(data.models.some((m) => m.provider === 'pi-opencode-go' || m.onHold === true), false, 'On Hold models must be absent from Session picker');
  assert.equal(data.chat.models.some((m) => m.provider === 'pi-opencode-go' || m.onHold === true), false, 'On Hold models must be absent from Chat picker');
  assert.equal(data.models.every((m) => m.billing === undefined), true, 'Session models carry no billing subtitle');
  assert.equal(data.chat.models.every((m) => m.billing === undefined), true, 'Chat models carry no billing subtitle');
  const { orchestratorPresets } = JSON.parse(readFileSync('/Users/laa/hq/harness/models.json', 'utf8'));
  const ultraOpus = data.models.find(m => m.provider === 'antigravity' && m.model === 'claude-opus-5-5');
  assert.ok(ultraOpus, 'Antigravity Google AI Ultra Opus 5.5 must be present');
  assert.deepEqual(ultraOpus.efforts, ['medium', 'high']);
  assert.equal(ultraOpus.defaultEffort, 'medium');
  assert.equal(ultraOpus.manual, true, 'Ultra 3p roots require manual selection even with automatic attached workers');
  assert.equal(data.profiles.some(p => p.id.startsWith('agy-opus-')), false, 'No automatic Ultra Opus root');
  assert.equal(Boolean(ultraOpus.metered), false);
  assert.match(ultraOpus.label, /Google AI Ultra/);
  assert.equal(data.models.length, 19 + orchestratorPresets.length);
  assert.equal(data.models.filter((m) => !String(m.model).startsWith('preset:')).length, 19);
  // The launcher consumes pickerProfiles, not the switch-only inventory. Every
  // visible effort must join to its provider/model without granting a new root.
  const sheet = new Map(data.pickerProfiles.map(p => [p.id, p]));
  const roots = new Set(data.profiles.map(p => p.id));
  for (const [harness, provider, model] of [
    ['antigravity', 'antigravity', 'gemini-4-neon'], ['antigravity', 'antigravity', 'gemini-4-carbon'],
    ['pi', 'pi', 'gpt-6.3-astra'], ['pi', 'pi-google', 'gemini-4-neon'], ['pi', 'pi-google', 'gemini-4-carbon'],
    ['pi', 'pi-opengateway', 'deepseek/deepseek-v4.1-flash-santa'],
    ['pi', 'pi-opengateway', 'deepseek/deepseek-v4.1-flash-eco'], ['pi', 'claude', 'claude-opus-5-6'],
    ['pi-claude-api', 'pi-claude-api', 'claude-opus-5-6'], ['devin-cloud', 'devin-cloud', 'devin-cloud'],
  ]) {
    const row = data.models.find(m => m.harnessId === harness && m.provider === provider && m.model === model);
    assert.ok(row?.profiles.length, `${harness}/${provider}/${model}`);
    for (const id of row.profiles) {
      const p = sheet.get(id);
      assert.deepEqual([p?.provider, p?.model], [provider, model], id);
      if (!roots.has(id)) assert.equal(p.available, false, id);
    }
  }
  assert.equal(data.pickerProfiles.some(p => /opencode|deepinfra|fireworks/.test(p.provider) || p.effort === 'max'), false);
  assert.equal(data.models.some(m => m.provider === 'antigravity' && m.model === 'claude-opus-5-6'), false, 'Antigravity Opus 5.6 reverted to 5.5 while unavailable');
  assert.equal(data.models.some(m => m.model === 'claude-sonnet-5-6'), false, 'Pi Sonnet 5.6 (sub and API) removed');
  assert.equal(data.chat.models.some(m => m.model === 'claude-sonnet-5-6' || m.chatModel === 'claude-sonnet-5-6'), false, 'Pi Sonnet 5.6 removed from chat');
  for (const m of data.models.filter(m => m.provider === 'antigravity')) {
    assert.equal(String(m.label).includes('通常枠'), false, `Antigravity label must not append （通常枠）: ${m.label}`);
  }
  const presetModels = data.models.filter((m) => String(m.model).startsWith('preset:'));
  assert.deepEqual(presetModels.map(m => m.model).sort(), orchestratorPresets.map(p => p.id.replace(/^preset-/, 'preset:')).sort());
  assert.equal(new Set(presetModels.map((m) => m.label)).size, presetModels.length, 'all preset labels must be unique');
  assert.equal(presetModels.some(m => /^preset-(opus|astra)-/.test(m.presetId)), false);
  assert.equal(presetModels.find(m => m.presetId === 'preset-helium-ds1214')?.presetParentProfile, 'neon-high');
  assert.equal(data.pickerProfiles.filter(p => p.preset).length, 5);
  assert.match(String(presetModels.find(m => m.presetId === 'preset-carbon-flagship')?.label), /Opus 5\.6/);
  assert.match(String(presetModels.find(m => m.presetId === 'preset-neon-astra-helium')?.label), /Opus 5\.6/);
  for (const m of presetModels) {
    const label = String(m.label);
    assert.equal(/ds1214|deepseek/i.test(label), false, `preset label must not name DS1214/DeepSeek: ${label}`);
    assert.equal(
      /^(?:minimax-|gpt-oss-120b|gpt-6\.1-sol|gpt-6\.1-terra|claude-|opus|laa-colab-open-llm|colab-|\[|\/|laa-)/i.test(label),
      false,
      `preset label must not match legacy displayModel rewrite prefixes: ${label}`,
    );
  }
  assert.equal(data.chat.models.length, 15);
  assert.equal(data.chat.models.some((m) => m.chatModel === 'gemini-pro-orchestrator-neon'), false);
  assert.equal(data.models.some((m) => m.provider === 'pi-openai-api'), false, 'paid OpenAI API must be absent');
  const claudeApiRows = data.models.filter((m) => m.provider === 'pi-claude-api');
  assert.equal(claudeApiRows.length, 1, 'expected Claude Opus 5.6 (API) only (Sonnet 5.6 API removed)');
  assert.equal(claudeApiRows[0].model, 'claude-opus-5-6');
  assert.ok(claudeApiRows.every((m) => m.label.endsWith(' (API)') && m.manual === true && m.metered === true));
  const devinCloudRows = data.models.filter((m) => m.provider === 'devin-cloud');
  assert.equal(devinCloudRows.length, 1, 'expected Devin Cloud (Devin) row');
  assert.ok(devinCloudRows[0].label.endsWith('(Devin)') && devinCloudRows[0].manual === true && devinCloudRows[0].metered === true);
  const geminiApiRows = data.models.filter((m) => m.provider === 'pi-gemini-api');
  assert.ok(geminiApiRows.length > 0, 'expected pi-gemini-api rows');
  assert.ok(geminiApiRows.every((m) => m.label.endsWith(' (API)')), 'pi-gemini-api labels must end with (API)');

  // Zero local LLMs on Session/Chat surfaces; legacy Colab Qwen4/Gemma4 stay off Session while
  // Muse Glimmer 1.5 30B Standard & CHiPS-Abliterated appear cleanly on both Session and Chat (owner 2026-12-21).
  const localRe = /pi-local|ollama-local|ollama|lmstudio|local-qwen|qwen3\.5(?::|-abliterated)|qwen3:4b/i;
  for (const list of [data.profiles, data.switchProfiles, data.models, data.harnesses, data.efforts, data.chat.models]) {
    assert.equal(list.some((item) => localRe.test(JSON.stringify(item))), false, `local LLM leaked into /v1/session-options: ${JSON.stringify(list)}`);
  }
  const legacyColabRe = /colab-qwen4|colab-gemma|laa-colab-open-llm-(?:qwen|gemma)/i;
  const sessionModels = data.models.filter((m) => Array.isArray(m.surfaces) && m.surfaces.includes('session'));
  assert.ok(!data.profiles.some(p => ['pi-refuseless', 'pi-opengateway'].includes(p.provider) && !p.preset));
  for (const list of [data.switchProfiles, data.efforts, sessionModels]) {
    assert.equal(list.some((item) => legacyColabRe.test(JSON.stringify(item))), false, `legacy Colab LLM leaked into Session surface: ${JSON.stringify(list)}`);
  }
  const glimmerStdSession = sessionModels.find((m) => m.model === 'laa-colab-open-llm-muse-glimmer-std');
  const glimmerChipsSession = sessionModels.find((m) => m.model === 'laa-colab-open-llm-muse-glimmer-chips');
  assert.ok(glimmerStdSession && glimmerStdSession.uncensored === false && glimmerStdSession.manual === true);
  assert.ok(glimmerChipsSession && glimmerChipsSession.uncensored === true && glimmerChipsSession.manual === true);
  assert.ok(data.chat.models.some((m) => m.chatProvider === 'laa-pi' && m.chatModel === 'laa-colab-open-llm-muse-glimmer-std' && m.uncensored === false));
  assert.ok(data.chat.models.some((m) => m.chatProvider === 'laa-monet-uncensored' && m.chatModel === 'laa-colab-open-llm-muse-glimmer-chips' && m.uncensored === true));

  // Uncensored models on Session surface: Refuseless DS1214 Abliterated (+Fast & unified preset) + Muse Glimmer 1.5 30B CHiPS-Abliterated.
  const uncensoredSessionModels = sessionModels.filter((m) => m.uncensored === true);
  assert.deepEqual(
    uncensoredSessionModels.map((m) => [m.provider, m.model, m.manual, m.nonConfidential, m.efforts]),
    [
      ['pi-refuseless', 'deepseek-v4.1-flash-abliterated', true, true, ['high']],
      ['pi-refuseless', 'deepseek-v4.1-flash-abliterated-fast', true, true, ['high']],
      ['pi-colab-llm', 'laa-colab-open-llm-muse-glimmer-chips', true, true, ['medium', 'high']],
      ['pi-refuseless', 'preset:uncensored-abliterated', true, true, ['high']],
    ],
  );
  const refProfile = data.switchProfiles.find((p) => p.id === 'pi-deepseek-1214-abliterated-high');
  assert.ok(refProfile && refProfile.provider === 'pi-refuseless' && refProfile.uncensored === true && refProfile.manual === true && refProfile.nonConfidential === true);

  // Canonical catalog is attached and free of local LLMs and retired Ember 1.1 Free.
  assert.equal(data.catalog?.schema, 'laa.model-catalog.v1');
  assert.equal(data.catalog?.valid, true);
  assert.ok(Array.isArray(data.catalog?.entries) && data.catalog.entries.length > 0);
  assert.equal(data.catalog.entries.some((e) => localRe.test(JSON.stringify(e))), false);
  assert.equal(data.catalog.entries.some((e) => /muse-ember-1\.1-free|pi-opencode-free/i.test(JSON.stringify(e))), false);
});

test('Gemini picker keeps plain Antigravity labels while separating Pi monthly and API routes', () => {
  const fixture = {
    models: {}, profiles: {}, entrances: [],
    employees: { providers: { antigravity: 'laa-agy', 'pi-google': 'laa-pi', 'pi-gemini-api': 'laa-pi' } },
    picker: { defaultProfile: 'antigravity-gemini-4-neon', models: [],
      harnesses: ['antigravity', 'pi', 'hermes'].map((id, order) => ({ id, name: id, order })) },
  };
  const cases = [];
  for (const [key, modelId, label] of [['gemini-4-neon', 'gemini-4-neon', 'Gemini 4 Neon'], ['gemini-4-helium', 'gemini-helium', 'Gemini 4 Helium']]) {
    fixture.models[key] = { modelId, label };
    for (const [provider, suffix] of [['antigravity', ''], ['pi-google', '（Pi月間枠）'], ['pi-gemini-api', ' (API)']]) {
      const id = provider + '-' + key;
      const harnessId = provider === 'antigravity' ? provider : 'pi';
      fixture.profiles[id] = { model: key, harness: provider, effort: 'high', manual: harnessId === 'pi' };
      fixture.entrances.push({ kind: 'work', status: 'manual', work: { provider, model: modelId, thinking: 'high' } });
      fixture.picker.models.push({ harnessId, model: key, profiles: [id], defaultEffort: 'high', surfaces: ['session', 'chat'] });
      cases.push({ id, provider, modelId, harnessId, title: label + suffix });
    }
  }
  const opts = sessionOptionsFrom(fixture);
  assert.equal(opts.defaultProfile, null, 'custom legacy profile ids are not eligible parents');
  for (const { id, provider, modelId, harnessId, title } of cases) {
    for (const rows of [opts.switchProfiles, opts.models, opts.chat.models]) {
      assert.equal(rows.find(r => r.model === modelId && r.provider === provider)?.label, title, id);
    }
    assert.equal(opts.models.find(r => r.profiles.includes(id)).harnessId, harnessId);
  }
});
