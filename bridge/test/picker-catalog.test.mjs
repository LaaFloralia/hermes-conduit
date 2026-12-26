import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import test from 'node:test';
import { IDEMPOTENCY_RETENTION_MS, PAIRING_TTL_MS } from '../src/config.mjs';
import { createBridge } from '../src/http.mjs';
import { laneClient } from '../src/lane/client.mjs';
import { issuePairing } from '../src/pairing.mjs';
import { isStandingProfile } from '../src/sessions/auto-router.mjs';
import { sessionOptionsFrom, sessionOptionsReader } from '../src/sessions/options.mjs';
import { createSessionService } from '../src/sessions/service.mjs';
import { createSessionStore } from '../src/sessions/store.mjs';
import { createStore } from '../src/store.mjs';
import { clearInheritedAdapters, startBridge } from './helpers.mjs';

const profile = (harness, model, effort = 'high', manual = false) => ({ harness, model, effort, manual });
const group = (id, name, order) => ({ id, name, order });
const model = (harnessId, model, profiles, defaultEffort, surfaces = ['session', 'chat']) => ({ harnessId, model, profiles, defaultEffort, surfaces });
const opus = 'claude-opus-5-5', sol = 'gpt-6.2-sol', flash = 'deepseek-v4.1-flash', uncensored = 'deepseek-v4.1-flash-abliterated-fast';
const go = JSON.stringify(['opencode-go', flash]), refused = JSON.stringify(['refuseless', uncensored]);
const goGroups = ['dsh-orchestrator', 'dsh-worker'];
const hermesProviders = { claude: 'claude-subscription-directsdk-experimental', codex: 'openai-codex', antigravity: 'laa-agy', dsh: 'laa-dsh' };
const fixture = {
  employees: { providers: { claude: hermesProviders.claude, codex: hermesProviders.codex, antigravity: 'laa-agy' } },
  models: Object.fromEntries([opus, sol, uncensored, 'claude-opus-5', 'gpt-6.1-sol', 'gpt-6-luna', flash, 'gemini-4-neon'].map((id) =>
    [id, { modelId: id, label: id }])),
  profiles: {
    'neon-high': profile('antigravity', 'gemini-4-neon', 'high'),
    'opus-medium': profile('claude', opus, 'medium'), 'opus-high': profile('claude', opus),
    'sol-medium': profile('codex', sol, 'medium'), 'sol-high': profile('codex', sol),
    'opus-xhigh': profile('claude', opus, 'xhigh', true),
    'old-opus': profile('claude', 'claude-opus-5'), 'old-sol': profile('codex', 'gpt-6.1-sol'),
    'luna-high': profile('codex', 'gpt-6-luna'), 'deepseek-flash-high': profile('dsh', flash), 'deepseek-flash-max': profile('dsh', flash, 'max'),
    'gpt-api-high': profile('pi-openai-api', sol, 'high', true), 'claude-api-high': profile('claude-api', opus, 'high', true),
    'uncensored-high': profile('dsh-refuseless', uncensored, 'high', true),
  },
  entrances: [
    { status: 'active', kind: 'work', work: { provider: 'claude', model: '{{id:claude-opus-5-5}}', thinking: 'medium' } },
    { status: 'active', kind: 'work', work: { provider: 'codex', model: '{{id:gpt-6.2-sol}}', thinking: 'medium' } },
    { status: 'active', kind: 'work', work: { provider: 'dsh', model: `["opencode-go","{{id:${flash}}}"]` } },
    { status: 'manual', kind: 'work', work: { provider: 'dsh-refuseless', model: `["refuseless","{{id:${uncensored}}}"]` } },
  ],
  dispatch: { manual_profiles: ['gpt-api-high', 'claude-api-high', 'uncensored-high'] },
  picker: {
    defaultProfile: 'neon-high',
    harnesses: [group('hermes', 'Hermes', 0), group('codex', 'Codex', 20), group('pi', 'Pi', 30), group('dsh-refuseless', 'Refuseless', 50), group('claude', 'Claude Code', 10),
      group('antigravity', 'Antigravity', 15), group('dsh-orchestrator', 'DSH Orchestrator', 35), group('dsh-worker', 'DSH Worker', 40)],
    models: [model('claude', opus, ['opus-medium'], 'medium'), model('codex', sol, ['sol-medium'], 'medium'),
      model('antigravity', 'gemini-4-neon', ['neon-high'], 'high'),
      ...goGroups.map((id) => model(id, flash, ['deepseek-flash-high', 'deepseek-flash-max'], 'high')),
      model('dsh-refuseless', uncensored, ['uncensored-high'], 'high', ['session'])],
  },
};

test('HQ Codex rows project Pi and Codex Fast without changing wire routes or Chat', () => {
  const stage = process.env.D23_STAGE_HQ_MODELS;
  const table = stage ? JSON.parse(readFileSync(stage, 'utf8')) : fixture;
  const anchored = sessionOptionsFrom(table);
  const moved = sessionOptionsFrom(table, (provider) => provider === 'codex' ? { harness: 'pi', available: true } : null);
  const gptIds = stage ? [sol, 'gpt-6.2-astra', 'gpt-6.1-terra'] : [sol];
  assert.deepEqual(moved.harnesses.filter(({ id }) => id === 'codex' || id === 'pi')
    .map(({ id, name, kind }) => [id, name, kind]), [['codex', 'Codex', 'codex'], ['pi', 'Pi', 'pi']]);
  const gptRoutes = (options) => options.models.filter(({ model }) => gptIds.includes(model));
  assert.deepEqual(gptRoutes(anchored).map(({ model, provider, harnessId, fastHarness }) => [model, provider, harnessId, fastHarness]),
    gptIds.map((id) => [id, 'codex', 'codex', undefined]));
  assert.deepEqual(gptRoutes(moved).map(({ model, provider, harnessId, harness, fastHarness }) => [model, provider, harnessId, harness, fastHarness]),
    gptIds.map((id) => [id, 'codex', 'pi', 'pi', 'codex']));
  assert.deepEqual(moved.switchProfiles.filter(({ id }) => id === 'sol-medium').map(({ provider, harness, fastHarness, fast }) =>
    [provider, harness, fastHarness, fast]), [['codex', 'pi', 'codex', true]]);
  assert.deepEqual(moved.chat, anchored.chat);
  const chatSol = moved.chat.models.find(({ model }) => model === sol);
  assert.deepEqual(chatSol, {
    harnessId: 'hermes', provider: 'codex', model: sol, chatProvider: 'openai-codex', chatModel: sol,
    label: table.models[sol].label, efforts: ['medium'], defaultEffort: 'medium',
  });
  const notManual = structuredClone(fixture);
  notManual.entrances.at(-1).status = 'active';
  assert.ok(!sessionOptionsFrom(notManual).models.some(({ model }) => model === refused));
  notManual.picker.defaultProfile = 'opus-high';
  assert.deepEqual(sessionOptionsFrom(notManual).profiles, [], 'a missing default must not select a manual fallback');
});

test('employee Chat requires a Chat-tagged subscription route, independent of Work availability', () => {
  const table = structuredClone(fixture);
  table.picker.models.find((row) => row.model === sol).surfaces = ['chat'];
  table.picker.models.find((row) => row.model === uncensored).surfaces.push('chat');
  table.picker.harnesses.push(group('claude-api', 'Claude API', 99));
  table.picker.models.push(model('claude-api', opus, ['claude-api-high'], 'high', ['chat']));
  table.employees.providers['claude-api'] = 'claude-api';
  const workUnavailable = (provider) => provider === 'codex' ? { harness: 'pi', available: false, reasonShort: 'unavailable' } : null;
  const { chat, profiles, models } = sessionOptionsFrom(table, workUnavailable);
  assert.ok(!profiles.some(({ model }) => model === sol));
  assert.equal(models.find(({ model }) => model === sol).available, false);
  assert.equal(chat.models.find(({ model }) => model === sol).label, sol);
  assert.ok(!Object.hasOwn(chat.models.find(({ model }) => model === sol), 'available'));
  assert.ok(!chat.models.some(({ provider }) => provider === 'claude-api'));
  // 2026-12-07: Refuseless is retired and never exposed in Chat or Session even if present in a legacy fixture.
  assert.ok(!chat.models.some(({ provider }) => provider === 'dsh-refuseless' || provider === 'pi-refuseless'));
  assert.ok(!models.some(({ provider }) => provider === 'dsh-refuseless' || provider === 'pi-refuseless'));
  table.picker.models.find((row) => row.model === sol).surfaces = ['session'];
  assert.ok(!sessionOptionsFrom(table).chat.models.some(({ model }) => model === sol));
});

test('Bridge HTTP lane returns only HQ options in both response variants', async (t) => {
  clearInheritedAdapters(t);
  const root = mkdtempSync(join(tmpdir(), 'laa-lane-'));
  const dir = join(root, 'state'), home = join(root, 'home'), modelsFile = join(home, 'hq/harness/models.json');
  for (const child of ['tmp', 'brain', 'sink']) mkdirSync(join(root, child));
  mkdirSync(dirname(modelsFile), { recursive: true });
  const stage = process.env.D23_STAGE_HQ_MODELS;
  writeFileSync(modelsFile, stage ? readFileSync(stage) : JSON.stringify(fixture));
  const env = { HOME: home, TMPDIR: join(root, 'tmp'), LAA_LANE_ID: 'd23-catalog', LAA_LANE_ROOT: root,
    LAA_BRIDGE_STATE_DIR: dir, LAA_BRIDGE_BRAIN_ROOT: join(root, 'brain'), LAA_BRIDGE_PORT: '0' };
  const saved = Object.fromEntries(Object.keys(env).map((key) => [key, process.env[key]]));
  let bridge;
  t.after(async () => {
    await bridge?.close();
    for (const [key, value] of Object.entries(saved)) {
      if (value === undefined) delete process.env[key];
      else process.env[key] = value;
    }
    rmSync(root, { recursive: true, force: true });
  });
  Object.assign(process.env, env);
  const store = createStore({ dir, idempotencyRetentionMs: IDEMPOTENCY_RETENTION_MS });
  bridge = createBridge({ store, testEndpoints: false, log: null });
  const { port } = await bridge.listen({ port: 0, host: '127.0.0.1' });
  const call = laneClient(`http://127.0.0.1:${port}`, env.LAA_LANE_ID);
  const { code } = issuePairing(store, { name: 'Catalog fixture', scopes: ['sessions:read'], ttlMs: PAIRING_TTL_MS });
  const enrollment = await call('/v1/devices/enroll', { method: 'POST', body: JSON.stringify({ code, name: 'Catalog reader' }) });
  assert.equal(enrollment.status, 201);
  const { data: auth } = await enrollment.json();
  const headers = { authorization: `Bearer ${auth.token}` };
  const read = async (query) => {
    const response = await call(`/v1/session-options${query}`, { headers });
    assert.equal(response.status, 200);
    return (await response.json()).data;
  };
  const options = await read('?catalogOnly=true');
  assert.deepEqual(await read(''), options);
  assert.equal(options.defaultProfile, 'neon-high');
  assert.equal(options.defaultMode, 'bypass');
  const ids = [opus, sol, go, ...(stage ? ['claude-mythos-5-2', 'gpt-6.2-astra', 'gpt-6.1-terra', 'gemini-4-neon', 'gemini-4-hydrogen'] : ['gemini-4-neon'])].sort();
  for (const field of ['models', 'efforts']) assert.deepEqual([...new Set(options[field].map((row) => row.model))].sort(), ids, field);
  assert.deepEqual([...new Set(options.switchProfiles.map((row) => row.model))].sort(), ids, 'switchProfiles');
  if (stage) {
    assert.ok(options.profiles.every((p) => ['neon-high', 'neon-xhigh', 'carbon-high', 'preset-uncensored-abliterated'].includes(p.id)));
  } else {
    assert.deepEqual(options.profiles.map((p) => p.id), ['neon-high']);
  }
  for (const field of ['switchProfiles', 'efforts', 'models']) {
    for (const id of [opus, sol]) {
      const rows = options[field].filter(({ model }) => model === id);
      assert.deepEqual(rows.flatMap(({ effort, efforts }) => efforts ?? [effort]), ['medium'], `${field} ${id}`);
    }
  }
  assert.deepEqual(options.harnesses.filter(({ id }) => goGroups.includes(id)).map(({ id, name, kind }) => [id, name, kind]), [
    ['dsh-orchestrator', 'DSH Orchestrator', 'dsh-orchestrator'], ['dsh-worker', 'DSH Worker', 'dsh-worker'],
  ]);
  assert.deepEqual(options.models.filter(({ model }) => model === go).map(({ harnessId, provider, efforts, defaultEffort, manual }) =>
    [harnessId, provider, efforts, defaultEffort, manual]), goGroups.map((id) => [id, 'dsh', ['high', 'max'], 'high', true]));
  assert.deepEqual(options.switchProfiles.filter(({ model }) => model === go).map(({ id }) => id), ['deepseek-flash-high', 'deepseek-flash-max']);
  assert.deepEqual(options.efforts.filter(({ model }) => model === go), [{ provider: 'dsh', model: go, efforts: ['high', 'max'], defaultEffort: 'high' }]);
  assert.ok(!options.models.some(({ model }) => model === refused), 'retired Refuseless is never exposed');
  assert.deepEqual(options.chat.harnesses, [{ id: 'hermes', name: 'Hermes', order: 0, kind: 'hermes' }]);
  assert.deepEqual(options.chat.models.map(({ model }) => model).sort(), ids);
  for (const row of options.chat.models) {
    assert.equal(row.harnessId, 'hermes');
    assert.equal(row.chatProvider, hermesProviders[row.provider]);
    assert.equal(row.chatModel, row.model === go ? flash : row.model);
    const session = options.models.find(({ provider, model }) => provider === row.provider && model === row.model);
    assert.ok(!row.efforts.includes('max'), 'Chat efforts never offer Max');
    assert.deepEqual([row.efforts, row.defaultEffort], [session.efforts.filter((e) => e !== 'max'), session.defaultEffort]);
  }
  assert.equal(options.chat.models.filter(({ provider }) => provider === 'dsh').length, 1);
  writeFileSync(modelsFile, '{}');
  const refusedReply = await call('/v1/session-options', { headers });
  assert.equal(refusedReply.status, 503);
  assert.equal((await refusedReply.json()).error.code, 'options_unavailable');
});

test('Bridge create enforces published choices while preserving trusted legacy pins, resumes and replays', async (t) => {
  const root = mkdtempSync(join(tmpdir(), 'd23-create-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const modelsFile = join(root, 'models.json');
  const stage = process.env.D23_STAGE_HQ_MODELS;
  const current = stage ? JSON.parse(readFileSync(stage, 'utf8')) : structuredClone(fixture);
  const PUBLIC_PRESET = 'preset-uncensored-abliterated';
  const PUBLIC_PARENT = 'pi-deepseek-1214-abliterated-fast-high';
  const carbon = 'gemini-4-carbon';
  const uncensoredFast = 'deepseek-v4.1-flash-abliterated-fast';
  const ensureModel = (table, key, modelId, extra = {}) => { table.models[key] ??= { modelId, label: modelId, ...extra }; };
  const ensurePool = (table, key, status) => { table.pools ??= {}; table.pools[key] ??= { status }; };
  const ensureProfile = (table, id, def) => { table.profiles[id] ??= def; };
  const ensureHarness = (table, id, name, order) => {
    if (!table.picker.harnesses.some((h) => h.id === id)) table.picker.harnesses.push(group(id, name, order));
  };
  const ensurePickerModel = (table, harnessId, modelId, profileId, defaultEffort) => {
    let row = table.picker.models.find((r) => r.harnessId === harnessId && r.model === modelId);
    if (!row) { row = model(harnessId, modelId, [], defaultEffort); table.picker.models.push(row); }
    if (!row.profiles.includes(profileId)) row.profiles.push(profileId);
  };
  const removePickerProfile = (table, profileId) => {
    for (const row of table.picker.models) row.profiles = row.profiles.filter((id) => id !== profileId);
  };
  ensurePool(current, 'google-ai-ultra', 'active');
  ensurePool(current, 'refuseless', 'manual');
  ensureModel(current, 'gemini-4-neon', 'gemini-4-neon');
  ensureModel(current, carbon, carbon);
  ensureModel(current, 'deepseek-uncensored-fast', uncensoredFast, { uncensored: true });
  ensureProfile(current, 'neon-high', { harness: 'antigravity', model: 'gemini-4-neon', effort: 'high', pool: 'google-ai-ultra' });
  ensureProfile(current, 'neon-xhigh', { harness: 'antigravity', model: 'gemini-4-neon', effort: 'xhigh', pool: 'google-ai-ultra' });
  ensureProfile(current, 'carbon-high', { harness: 'antigravity', model: carbon, effort: 'high', pool: 'google-ai-ultra', manual: true });
  ensureProfile(current, PUBLIC_PARENT, { harness: 'pi-refuseless', model: 'deepseek-uncensored-fast', effort: 'high', pool: 'refuseless', manual: true, gate: false, nonConfidential: true, uncensored: true });
  ensureHarness(current, 'antigravity', 'Antigravity', 15);
  ensurePickerModel(current, 'antigravity', 'gemini-4-neon', 'neon-high', 'high');
  current.picker.defaultProfile = 'neon-high';
  // The current catalog offers only the canonical Neon parent; the other seats
  // remain resolvable for stored pins/resumes but are no longer published.
  removePickerProfile(current, 'neon-xhigh');
  removePickerProfile(current, 'carbon-high');
  current.orchestratorPresets = [];
  const old = structuredClone(current);
  ensurePickerModel(old, 'antigravity', 'gemini-4-neon', 'neon-xhigh', 'high');
  ensurePickerModel(old, 'antigravity', carbon, 'carbon-high', 'high');
  old.orchestratorPresets = [{ id: PUBLIC_PRESET, label: 'DS1214 Abliterated Fast', harnessId: 'pi', parentProfile: PUBLIC_PARENT, manual: true, nonConfidential: true, uncensored: true }];
  writeFileSync(modelsFile, JSON.stringify(old));
  const calls = [];
  const requestedRoutes = {
    'neon-high': { provider: 'antigravity', model: 'gemini-4-neon', effort: 'high' },
    'neon-xhigh': { provider: 'antigravity', model: 'gemini-4-neon', effort: 'xhigh' },
    'carbon-high': { provider: 'antigravity', model: carbon, effort: 'high' },
    [PUBLIC_PARENT]: { provider: 'pi-refuseless', model: uncensoredFast, effort: 'high' },
  };
  const pinned = { id: 'project-a', defaultProfile: 'neon-xhigh' };
  const unpinned = { id: 'project-b' };
  const choices = sessionOptionsReader({ file: modelsFile });
  const sessions = createSessionService({
    choices, sessionStore: createSessionStore({ file: join(root, 'sessions.json') }), homeCwd: root,
    findProject: (id) => [pinned, unpinned].find((project) => project.id === id),
    adapter: {
      create: async ({ requestId, profile }) => {
        calls.push(profile);
        return { sessionId: requestId, requested: { profile, ...requestedRoutes[profile] } };
      },
      stop: async () => ({ daemonStatus: 'stopped' }),
    },
  });
  const create = (body, owner = false) => sessions.createSession({ deviceId: 'fixture-device', owner, body });
  const resume = (id, body) => sessions.resumeSession({ id, body, key: `resume-${id}`, deviceId: 'fixture-device', owner: true });
  const createBody = (requestId, projectId, extras = {}) => ({ requestId, prompt: 'fixture only', projectId, mode: 'bypass', fast: false, ...extras });
  const legacy = [];
  for (const profile of ['neon-xhigh', 'carbon-high', PUBLIC_PRESET]) {
    const body = createBody(`legacy-${profile}`, unpinned.id, { profile });
    const reply = await create(body, true);
    assert.equal(reply.created, true);
    const id = reply.session.id;
    const stopped = await sessions.stopSession(id);
    assert.equal(stopped.session.phase, 'stopped');
    legacy.push({ profile, body, id });
  }
  writeFileSync(modelsFile, JSON.stringify(current));
  const catalog = choices();
  assert.equal(catalog.defaultProfile, 'neon-high');
  const defaultWire = catalog.profiles.find(({ id }) => id === catalog.defaultProfile);
  assert.deepEqual([defaultWire.id, defaultWire.provider, defaultWire.model, defaultWire.effort], ['neon-high', 'antigravity', 'gemini-4-neon', 'high']);
  assert.ok(!catalog.profiles.some(({ id }) => ['neon-xhigh', 'carbon-high', PUBLIC_PRESET].includes(id)));

  const implicit = createBody('unpinned', unpinned.id, { prompt: 'patch x.mjs' });
  const automatic = await create(implicit);
  assert.equal(automatic.session.autoRoute.domain, 'implementation');
  const app = await create(createBody('current-app', unpinned.id, { profile: defaultWire.id }));
  const savedBody = createBody('saved-project', pinned.id);
  const project = await create(savedBody);
  for (const [reply, profile] of [[automatic, 'neon-high'], [app, 'neon-high'], [project, 'neon-xhigh']]) {
    assert.equal(reply.created, true);
    assert.equal(reply.session.profile, profile);
    assert.deepEqual(reply.session.requested, { profile, ...requestedRoutes[profile] });
  }
  assert.equal(calls.length, 6);
  for (const [index, profile] of ['opus-high', 'opus-xhigh', 'sol-high', 'unlisted-fixture'].entries()) {
    await assert.rejects(create(createBody(`unlisted-${index}`, pinned.id, { profile, resumedFrom: legacy[0].id })),
      { status: 400, code: 'model_choice_invalid' });
  }
  const replayHidden = await create(legacy[0].body);
  assert.equal(replayHidden.created, false);
  assert.equal(replayHidden.session.id, legacy[0].id);
  await assert.rejects(create({ ...legacy[0].body, prompt: 'changed fixture request' }), { status: 409 });
  assert.equal(calls.length, 6);
  await assert.rejects(resume(legacy[0].id, { message: 'fixture continuation', profile: 'sol-high' }), { status: 400, code: 'model_change_rejected' });
  const resumed = await resume(legacy[0].id, { message: 'fixture continuation' });
  assert.equal(resumed.created, true);
  assert.equal(resumed.session.profile, legacy[0].profile);
  assert.equal(resumed.session.resumedFrom, legacy[0].id);
  for (const { id } of legacy.slice(1)) {
    await assert.rejects(resume(id, { message: 'fixture continuation' }), { status: 400, code: 'model_choice_invalid' });
  }
  assert.deepEqual(calls, ['neon-xhigh', 'carbon-high', PUBLIC_PARENT, 'neon-high', 'neon-high', 'neon-xhigh', 'neon-xhigh']);
  const { retainedProfile: retained } = choices;
  assert.equal(retained('neon-xhigh'), null);
  assert.equal(retained('neon-xhigh', { sameProfileResume: true }).model, 'gemini-4-neon');
  assert.equal(retained('carbon-high', { sameProfileResume: true }), null);
  assert.equal(retained(PUBLIC_PARENT, { sameProfileResume: true }), null);
  assert.equal(retained('neon-xhigh', { savedPin: true }).model, 'gemini-4-neon');
  const movedDefault = structuredClone(current);
  movedDefault.picker.defaultProfile = 'sol-medium';
  writeFileSync(modelsFile, JSON.stringify(movedDefault));
  unpinned.defaultProfile = 'sol-medium';
  const retry = await create(implicit);
  assert.equal(retry.created, false);
  assert.equal(retry.session.id, automatic.session.id);
  assert.equal(retry.session.profile, 'neon-high');
  assert.equal(pinned.defaultProfile, 'neon-xhigh');
  delete movedDefault.profiles['neon-xhigh'];
  writeFileSync(modelsFile, JSON.stringify(movedDefault));
  const replayPin = await create(savedBody);
  assert.equal(replayPin.created, false);
  assert.equal(replayPin.session.id, project.session.id);
  await assert.rejects(create(createBody('missing-project-profile', pinned.id)), { status: 409, code: 'project_default_unavailable' });
  assert.equal(calls.length, 7);
});

test('unified 5-group picker exposes billing labels, both DeepSeek seats, Pi API seats, and never defaults to DeepSeek or API', (t) => {
  const prevOverride = process.env.LAA_GEMINI_API_OVERRIDE;
  process.env.LAA_GEMINI_API_OVERRIDE = '0';
  t.after(() => {
    if (prevOverride === undefined) delete process.env.LAA_GEMINI_API_OVERRIDE;
    else process.env.LAA_GEMINI_API_OVERRIDE = prevOverride;
  });
  const table = {
    models: {
      'claude-opus-5-5': { label: 'Claude Opus 5.5', modelId: 'claude-opus-5-5' },
      'claude-mythos-5-2': { label: 'Claude Mythos 5.2', modelId: 'claude-mythos-5-2' },
      'claude-sonnet-5-5': { label: 'Claude Sonnet 5.5', modelId: 'claude-sonnet-5-5' },
      'gemini-4-neon': { label: 'Gemini 4 Neon', modelId: 'gemini-4-neon' },
      'gemini-4-hydrogen': { label: 'Gemini 4 Hydrogen', modelId: 'gemini-4-hydrogen' },
      'gemini-pro-orchestrator-neon': { label: 'Orchestrator（Neon＋Hydrogen）', modelId: 'gemini-pro-orchestrator-neon' },
      'deepseek-flash': { label: 'DeepSeek V4.1 Flash', modelId: 'deepseek-v4.1-flash' },
      'deepseek-uncensored': { label: 'DeepSeek V4.1 Flash Abliterated', modelId: 'deepseek-v4.1-flash-abliterated-fast' },
      'swe-2.1': { label: 'SWE-2.1', modelId: 'swe-2.1' },
      'swe-2': { label: 'SWE-2', modelId: 'swe-2' },
      'gpt-oss-120b': { label: 'GPT-OSS 120B', modelId: 'gpt-oss-120b-medium' },
    },
    profiles: {
      'opus-medium': { model: 'claude-opus-5-5', harness: 'claude', effort: 'medium' },
      'mythos-high': { model: 'claude-mythos-5-2', harness: 'claude', effort: 'high', manual: true },
      'sonnet-medium': { model: 'claude-sonnet-5-5', harness: 'claude', effort: 'medium' },
      'neon-high': { model: 'gemini-4-neon', harness: 'antigravity', effort: 'high' },
      'hydrogen-high': { model: 'gemini-4-hydrogen', harness: 'antigravity', effort: 'high' },
      'neon-orchestrator': { model: 'gemini-pro-orchestrator-neon', harness: 'antigravity', effort: 'high' },
      'agy-opus-medium': { model: 'claude-opus-5-5', harness: 'antigravity', effort: 'medium' },
      'agy-opus-high': { model: 'claude-opus-5-5', harness: 'antigravity', effort: 'high' },
      'agy-sonnet-medium': { model: 'claude-sonnet-5-5', harness: 'antigravity', effort: 'medium', manual: true },
      'agy-gpt-oss-120b-medium': { model: 'gpt-oss-120b', harness: 'antigravity', effort: 'medium', manual: true },
      'pi-api-neon-high': { model: 'gemini-4-neon', harness: 'pi-gemini-api', effort: 'high', manual: true },
      'pi-api-hydrogen-high': { model: 'gemini-4-hydrogen', harness: 'pi-gemini-api', effort: 'high', manual: true },
      'pi-api-opus-medium': { model: 'claude-opus-5-5', harness: 'pi-claude-api', effort: 'medium', manual: true },
      'pi-api-mythos-high': { model: 'claude-mythos-5-2', harness: 'pi-claude-api', effort: 'high', manual: true },
      'pi-api-sonnet-medium': { model: 'claude-sonnet-5-5', harness: 'pi-claude-api', effort: 'medium', manual: true },
      'deepseek-flash-high': { model: 'deepseek-flash', harness: 'dsh', effort: 'high' },
      'deepseek-uncensored-high': { model: 'deepseek-uncensored', harness: 'dsh-refuseless', effort: 'high', manual: true },
      'swe-max': { model: 'swe-2.1', harness: 'devin', effort: 'max' },
      'swe2-max': { model: 'swe-2', harness: 'devin', effort: 'max' },
    },
    entrances: [
      { kind: 'work', status: 'active', work: { provider: 'antigravity', model: 'claude-opus-5-5', thinking: null } },
      { kind: 'work', status: 'manual', work: { provider: 'antigravity', model: 'claude-sonnet-5-5', thinking: null } },
      { kind: 'work', status: 'manual', work: { provider: 'antigravity', model: 'gpt-oss-120b-medium', thinking: 'medium' } },
      { kind: 'work', status: 'manual', work: { provider: 'pi-gemini-api', model: 'gemini-4-neon' } },
      { kind: 'work', status: 'manual', work: { provider: 'pi-gemini-api', model: 'gemini-4-hydrogen' } },
      { kind: 'work', status: 'manual', work: { provider: 'pi-claude-api', model: 'claude-opus-5-5' } },
      { kind: 'work', status: 'manual', work: { provider: 'pi-claude-api', model: 'claude-mythos-5-2' } },
      { kind: 'work', status: 'manual', work: { provider: 'pi-claude-api', model: 'claude-sonnet-5-5' } },
      { kind: 'work', status: 'manual', work: { provider: 'dsh-refuseless', model: '["refuseless","deepseek-v4.1-flash-abliterated-fast"]' } },
    ],
    employees: { providers: { claude: 'claude-subscription-directsdk-experimental', dsh: 'laa-dsh', antigravity: 'laa-agy' } },
    picker: {
      defaultProfile: 'opus-medium',
      harnesses: [
        { id: 'hermes', name: 'Hermes', order: 0 },
        { id: 'claude', name: 'Claude Code', order: 1 },
        { id: 'antigravity', name: 'Antigravity（AI Ultra / Pro1–3）', order: 2 },
        { id: 'pi', name: 'Pi（API）', order: 3 },
        { id: 'deepseek', name: 'DeepSeek', order: 4 },
        { id: 'devin', name: 'Devin（手動・12-08終了）', order: 5 },
      ],
      models: [
        { harnessId: 'claude', model: 'claude-opus-5-5', profiles: ['opus-medium'], defaultEffort: 'medium', surfaces: ['session', 'chat'] },
        { harnessId: 'claude', model: 'claude-mythos-5-2', profiles: ['mythos-high'], defaultEffort: 'high', surfaces: ['session', 'chat'] },
        { harnessId: 'claude', model: 'claude-sonnet-5-5', profiles: ['sonnet-medium'], defaultEffort: 'medium', surfaces: ['session', 'chat'] },
        { harnessId: 'antigravity', model: 'gemini-4-neon', profiles: ['neon-high'], defaultEffort: 'high', surfaces: ['session', 'chat'] },
        { harnessId: 'antigravity', model: 'gemini-4-hydrogen', profiles: ['hydrogen-high'], defaultEffort: 'high', surfaces: ['session', 'chat'] },
        { harnessId: 'antigravity', model: 'gemini-pro-orchestrator-neon', profiles: ['neon-orchestrator'], defaultEffort: 'high', surfaces: ['session'] },
        { harnessId: 'antigravity', model: 'claude-opus-5-5', profiles: ['agy-opus-medium', 'agy-opus-high'], defaultEffort: 'medium', surfaces: ['session'] },
        { harnessId: 'antigravity', model: 'claude-sonnet-5-5', profiles: ['agy-sonnet-medium'], defaultEffort: 'medium', surfaces: ['session'] },
        { harnessId: 'antigravity', model: 'gpt-oss-120b', profiles: ['agy-gpt-oss-120b-medium'], defaultEffort: 'medium', surfaces: ['session'] },
        { harnessId: 'pi', model: 'gemini-4-neon', profiles: ['pi-api-neon-high'], defaultEffort: 'high', surfaces: ['session'] },
        { harnessId: 'pi', model: 'gemini-4-hydrogen', profiles: ['pi-api-hydrogen-high'], defaultEffort: 'high', surfaces: ['session'] },
        { harnessId: 'pi', model: 'claude-opus-5-5', profiles: ['pi-api-opus-medium'], defaultEffort: 'medium', surfaces: ['session'] },
        { harnessId: 'pi', model: 'claude-mythos-5-2', profiles: ['pi-api-mythos-high'], defaultEffort: 'high', surfaces: ['session'] },
        { harnessId: 'pi', model: 'claude-sonnet-5-5', profiles: ['pi-api-sonnet-medium'], defaultEffort: 'medium', surfaces: ['session'] },
        { harnessId: 'deepseek', model: 'deepseek-flash', profiles: ['deepseek-flash-high'], defaultEffort: 'high', surfaces: ['session', 'chat'] },
        { harnessId: 'deepseek', model: 'deepseek-uncensored', profiles: ['deepseek-uncensored-high'], defaultEffort: 'high', surfaces: ['session', 'chat'] },
        { harnessId: 'devin', model: 'swe-2.1', profiles: ['swe-max'], defaultEffort: 'max', surfaces: ['session'] },
        { harnessId: 'devin', model: 'swe-2', profiles: ['swe2-max'], defaultEffort: 'max', surfaces: ['session'] },
      ],
    },
  };
  const options = sessionOptionsFrom(table, () => ({ available: true }));
  assert.equal(options.defaultProfile, 'neon-high');
  assert.deepEqual(options.harnesses.map((h) => h.id), ['antigravity', 'pi', 'deepseek']);
  assert.ok(!options.models.some((m) => m.provider === 'devin'), 'retired Devin excluded');
  assert.ok(options.models.every((m) => m.billing === undefined), 'explanatory billing subtitles removed (2026-12-20)');
  const dsRows = options.models.filter((m) => m.harnessId === 'deepseek');
  assert.equal(dsRows.length, 1);
  assert.equal(dsRows[0].label, 'DeepSeek V4.1 Flash');
  assert.equal(dsRows[0].metered, undefined);
  assert.equal(dsRows[0].manual, true);
  assert.equal(dsRows[0].billing, undefined);
  assert.ok(!options.models.some((m) => m.provider === 'dsh-refuseless'), 'retired Refuseless excluded');
  const piRows = options.models.filter((m) => m.harnessId === 'pi');
  assert.deepEqual(piRows.map((m) => `${m.provider}:${m.model}`), [
    'claude:claude-opus-5-5',
    'claude:claude-mythos-5-2',
    'claude:claude-sonnet-5-5',
    'pi-gemini-api:gemini-4-neon',
    'pi-gemini-api:gemini-4-hydrogen',
    'pi-claude-api:claude-opus-5-5',
    'pi-claude-api:claude-mythos-5-2',
    'pi-claude-api:claude-sonnet-5-5',
  ]);
  assert.ok(piRows.filter(m => m.provider === 'claude').every(m => !m.metered && m.harness === 'pi'));
  assert.ok(piRows.filter(m => m.provider !== 'claude').every((m) => m.metered === true && m.manual === true && m.label.endsWith(' (API)')));
  const agy3p = options.models.filter((m) => m.harnessId === 'antigravity' && !m.model.startsWith('gemini-'));
  assert.deepEqual(agy3p.map((m) => [m.model, m.efforts, m.manual, m.metered, m.surfaces, m.billing]), [
    ['claude-opus-5-5', ['medium', 'high'], undefined, undefined, ['session'], undefined],
    ['claude-sonnet-5-5', ['medium'], true, undefined, ['session'], undefined],
    ['gpt-oss-120b-medium', ['medium'], true, undefined, ['session'], undefined],
  ]);
  assert.ok(!options.chat.models.some((m) => m.provider === 'antigravity' && m.model !== 'gemini-4-neon' && m.model !== 'gemini-4-hydrogen'));
  assert.deepEqual(options.profiles.map((p) => p.id), ['neon-high']);
  assert.ok(options.switchProfiles.length > options.profiles.length);
  // DeepSeek or API can never be accepted as picker defaultProfile.
  const badDefault = structuredClone(table);
  badDefault.picker.defaultProfile = 'deepseek-flash-high';
  assert.equal(sessionOptionsFrom(badDefault).defaultProfile, null);
});

test('Pi MiniMax M4 and full Session -> Staff Chat parity preserve billing, metered, uncensored, and non-confidential flags', () => {
  const table = {
    models: {
      'claude-opus-5-5': { label: 'Claude Opus 5.5', modelId: 'claude-opus-5-5' },
      'gemini-4-neon': { label: 'Gemini 4 Neon', modelId: 'gemini-4-neon' },
      'minimax-m4': { label: 'MiniMax M4', modelId: 'minimax-m4' },
      'deepseek-flash': { label: 'DeepSeek V4.1 Flash', modelId: 'deepseek-v4.1-flash' },
      'deepseek-uncensored': { label: 'DS1214 Abliterated — DeepSeek V4.1 Flash Abliterated', modelId: 'deepseek-v4.1-flash-abliterated' },
      'colab-gemma-4-26b-a4b': { label: 'Gemma 4 26B-A4B Abliterated', modelId: 'laa-colab-open-llm', uncensored: true },
      'colab-qwen4-35b-a3b-std': { label: 'Qwen 4 35B-A3B（Colab A100・通常）', modelId: 'laa-colab-open-llm-qwen4-std', uncensored: false },
      'swe-2.1': { label: 'SWE-2.1', modelId: 'swe-2-1-medium' },
    },
    profiles: {
      'opus-medium': { model: 'claude-opus-5-5', harness: 'claude', effort: 'medium' },
      'neon-high': { model: 'gemini-4-neon', harness: 'antigravity', effort: 'high' },
      'agy-opus-low': { model: 'claude-opus-5-5', harness: 'antigravity', effort: 'low', manual: true },
      'agy-opus-medium': { model: 'claude-opus-5-5', harness: 'antigravity', effort: 'medium' },
      'agy-opus-high': { model: 'claude-opus-5-5', harness: 'antigravity', effort: 'high' },
      'pi-api-neon-high': { model: 'gemini-4-neon', harness: 'pi-gemini-api', effort: 'high', manual: true },
      'pi-api-opus-medium': { model: 'claude-opus-5-5', harness: 'pi-claude-api', effort: 'medium', manual: true },
      'pi-deepseek-flash-high': { model: 'deepseek-flash', harness: 'pi-opencode-go', effort: 'high', manual: true },
      'pi-deepseek-flash-max': { model: 'deepseek-flash', harness: 'pi-opencode-go', effort: 'max', manual: true },
      'pi-minimax-m4-high': { model: 'minimax-m4', harness: 'pi-opencode-go', effort: 'high', manual: true },
      'pi-minimax-m4-xhigh': { model: 'minimax-m4', harness: 'pi-opencode-go', effort: 'xhigh', manual: true },
      'pi-minimax-m4-max': { model: 'minimax-m4', harness: 'pi-opencode-go', effort: 'max', manual: true },
      'pi-deepseek-1214-abliterated-high': { model: 'deepseek-uncensored', harness: 'pi-refuseless', effort: 'high', manual: true },
      'pi-colab-llm-medium': { model: 'colab-gemma-4-26b-a4b', harness: 'pi-colab-llm', effort: 'medium', manual: true },
      'pi-colab-qwen4-std-medium': { model: 'colab-qwen4-35b-a3b-std', harness: 'pi-colab-llm', effort: 'medium', manual: true },
      'swe-high': { model: 'swe-2.1', harness: 'devin', effort: 'high', manual: true },
    },
    entrances: [
      { kind: 'work', status: 'active', work: { provider: 'antigravity', model: '{{id:claude-opus-5-5}}', thinking: null } },
      { kind: 'work', status: 'manual', work: { provider: 'pi-gemini-api', model: '{{id:gemini-4-neon}}', thinking: null } },
      { kind: 'work', status: 'manual', work: { provider: 'pi-claude-api', model: '{{id:claude-opus-5-5}}', thinking: null } },
      { kind: 'work', status: 'manual', work: { provider: 'pi-opencode-go', model: '{{id:deepseek-flash}}', thinking: null } },
      { kind: 'work', status: 'manual', work: { provider: 'pi-opencode-go', model: '{{id:minimax-m4}}', thinking: null } },
      { kind: 'work', status: 'manual', work: { provider: 'pi-refuseless', model: '{{id:deepseek-uncensored}}', thinking: 'high' } },
      { kind: 'work', status: 'manual', work: { provider: 'pi-colab-llm', model: '{{id:colab-gemma-4-26b-a4b}}', thinking: null } },
      { kind: 'work', status: 'manual', work: { provider: 'pi-colab-llm', model: '{{id:colab-qwen4-35b-a3b-std}}', thinking: null } },
    ],
    employees: {
      providers: {
        claude: 'claude-subscription-directsdk-experimental',
        antigravity: 'laa-agy',
        devin: 'laa-devin',
        'pi-gemini-api': 'laa-pi',
        'pi-claude-api': 'laa-pi',
        'pi-opencode-go': 'laa-pi',
        'pi-refuseless': 'laa-pi',
        'pi-colab-llm': 'laa-pi',
      },
    },
    picker: {
      defaultProfile: 'opus-medium',
      harnesses: [
        group('hermes', 'Hermes', 0),
        group('antigravity', 'Antigravity', 1),
        group('claude', 'Claude', 2),
        group('pi', 'Pi', 3),
        group('devin', 'Devin', 4),
      ],
      models: [
        model('claude', 'claude-opus-5-5', ['opus-medium'], 'medium', ['session', 'chat']),
        model('antigravity', 'gemini-4-neon', ['neon-high'], 'high', ['session', 'chat']),
        model('antigravity', 'claude-opus-5-5', ['agy-opus-low', 'agy-opus-medium', 'agy-opus-high'], 'medium', ['session', 'chat']),
        model('pi', 'gemini-4-neon', ['pi-api-neon-high'], 'high', ['session', 'chat']),
        model('pi', 'claude-opus-5-5', ['pi-api-opus-medium'], 'medium', ['session', 'chat']),
        model('pi', 'deepseek-flash', ['pi-deepseek-flash-high', 'pi-deepseek-flash-max'], 'high', ['session', 'chat']),
        model('pi', 'minimax-m4', ['pi-minimax-m4-high', 'pi-minimax-m4-xhigh', 'pi-minimax-m4-max'], 'high', ['session', 'chat']),
        model('pi', 'deepseek-uncensored', ['pi-deepseek-1214-abliterated-high'], 'high', ['session', 'chat']),
        model('pi', 'colab-gemma-4-26b-a4b', ['pi-colab-llm-medium'], 'medium', ['session', 'chat']),
        model('pi', 'colab-qwen4-35b-a3b-std', ['pi-colab-qwen4-std-medium'], 'medium', ['session', 'chat']),
        model('devin', 'swe-2.1', ['swe-high'], 'high', ['session', 'chat']),
      ],
    },
  };
  const opt = sessionOptionsFrom(table, () => ({ available: true }));
  assert.equal(opt.models.length, 10);
  const staffChatModels = opt.chat.models.filter((row) => row.chatProvider !== 'laa-monet-uncensored');
  const monetUncChatModels = opt.chat.models.filter((row) => row.chatProvider === 'laa-monet-uncensored');
  assert.equal(staffChatModels.length, 8, 'every active non-retired, non-uncensored Session model must be published in ordinary Staff Chat');
  assert.deepEqual(
    monetUncChatModels.map((row) => row.chatModel).sort(),
    ['deepseek-v4.1-flash-abliterated', 'laa-colab-open-llm'],
    'uncensored Refuseless DS1214 and Colab models isolate strictly to laa-monet-uncensored (standard Qwen 4 stays excluded)',
  );
  assert.ok(opt.chat.models.every((row) => row.harnessId === 'hermes'));

  const sessionMm = opt.models.find((m) => m.provider === 'pi-opencode-go' && m.model === 'minimax-m4');
  assert.deepEqual([sessionMm.efforts, sessionMm.defaultEffort, sessionMm.manual, sessionMm.metered, sessionMm.nonConfidential],
    [['high', 'xhigh', 'max'], 'high', true, undefined, true]);
  const chatMm = opt.chat.models.find((m) => m.provider === 'pi-opencode-go' && m.chatModel === 'minimax-m4');
  assert.deepEqual([chatMm.chatProvider, chatMm.efforts, chatMm.manual, chatMm.metered, chatMm.nonConfidential],
    ['laa-pi', ['high', 'xhigh'], true, undefined, true]);

  const sessionRef = opt.models.find((m) => m.provider === 'pi-refuseless' && m.model === 'deepseek-v4.1-flash-abliterated');
  assert.deepEqual([sessionRef.uncensored, sessionRef.nonConfidential, sessionRef.manual, sessionRef.billing],
    [true, true, true, undefined]);
  assert.equal(opt.chat.models.find((m) => m.provider === 'pi-refuseless' && m.chatProvider === 'laa-pi'), undefined,
    'Refuseless DS1214 must never leak onto laa-pi ordinary staff chat');
  const chatRef = monetUncChatModels.find((m) => m.provider === 'pi-refuseless' && m.chatModel === 'deepseek-v4.1-flash-abliterated');
  assert.deepEqual([chatRef.chatProvider, chatRef.uncensored, chatRef.nonConfidential, chatRef.manual],
    ['laa-monet-uncensored', true, true, true]);
  const sessionColab = opt.models.find((m) => m.provider === 'pi-colab-llm' && m.model === 'laa-colab-open-llm');
  assert.deepEqual([sessionColab.uncensored, sessionColab.nonConfidential, sessionColab.manual, sessionColab.billing],
    [true, true, true, undefined]);
  assert.equal(staffChatModels.find((m) => m.provider === 'pi-colab-llm' && m.chatModel === 'laa-colab-open-llm'), undefined,
    'uncensored Colab model must not leak onto laa-pi ordinary staff chat');
  const chatColab = monetUncChatModels.find((m) => m.provider === 'pi-colab-llm' && m.chatModel === 'laa-colab-open-llm');
  assert.deepEqual([chatColab.chatProvider, chatColab.chatModel, chatColab.uncensored, chatColab.nonConfidential, chatColab.manual],
    ['laa-monet-uncensored', 'laa-colab-open-llm', true, true, true]);
  const sessionColabStd = opt.models.find((m) => m.provider === 'pi-colab-llm' && m.model === 'laa-colab-open-llm-qwen4-std');
  assert.deepEqual([sessionColabStd.uncensored, sessionColabStd.nonConfidential, sessionColabStd.manual, sessionColabStd.billing],
    [false, true, true, undefined]);
  const chatColabStd = staffChatModels.find((m) => m.provider === 'pi-colab-llm' && m.chatModel === 'laa-colab-open-llm-qwen4-std');
  assert.deepEqual([chatColabStd.chatProvider, chatColabStd.chatModel, chatColabStd.uncensored, chatColabStd.nonConfidential, chatColabStd.manual],
    ['laa-pi', 'laa-colab-open-llm-qwen4-std', false, true, true]);
  assert.equal(opt.chat.models.find((m) => m.provider === 'devin'), undefined, 'retired Devin is excluded from Chat picker');
  assert.equal(opt.models.find((m) => m.provider === 'devin'), undefined, 'retired Devin is excluded from Session picker');
  const chatAgy3p = opt.chat.models.find((m) => m.provider === 'antigravity' && m.chatModel === 'claude-opus-5-5');
  assert.deepEqual([chatAgy3p.chatProvider, chatAgy3p.efforts], ['laa-agy', ['low', 'medium', 'high']]);

  const badDefault = structuredClone(table);
  badDefault.picker.defaultProfile = 'pi-minimax-m4-high';
  assert.equal(sessionOptionsFrom(badDefault).defaultProfile, null, 'Pi MiniMax M4 must never become the automatic default');
});

test('Refuseless DS1214 restore stays owner-only manual, gate:false, and blocks child, flow, non-owner and confidential launches', async (t) => {
  const root = mkdtempSync(join(tmpdir(), 'd23-refuseless-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const modelsFile = join(root, 'models.json');
  const PUBLIC_PRESET = 'preset-uncensored-abliterated';
  const PUBLIC_PARENT = 'pi-deepseek-1214-abliterated-fast-high';
  const table = {
    models: {
      'gemini-4-neon': { label: 'Gemini 4 Neon', modelId: 'gemini-4-neon' },
      'deepseek-uncensored-fast': { label: 'DS1214 Abliterated Fast — DeepSeek V4.1 Flash Abliterated Fast', modelId: 'deepseek-v4.1-flash-abliterated-fast', uncensored: true },
    },
    pools: {
      'google-ai-ultra': { status: 'active' },
      refuseless: { status: 'manual' },
    },
    profiles: {
      'neon-high': { model: 'gemini-4-neon', harness: 'antigravity', effort: 'high', pool: 'google-ai-ultra' },
      [PUBLIC_PARENT]: { model: 'deepseek-uncensored-fast', harness: 'pi-refuseless', effort: 'high', pool: 'refuseless', manual: true, gate: false, nonConfidential: true, uncensored: true },
    },
    entrances: [
      { kind: 'work', status: 'manual', work: { provider: 'pi-refuseless', model: '{{id:deepseek-uncensored-fast}}', thinking: 'high' } },
    ],
    employees: { providers: { antigravity: 'laa-agy', 'pi-refuseless': 'laa-pi' } },
    orchestratorPresets: [{ id: PUBLIC_PRESET, label: 'DS1214 Abliterated Fast', harnessId: 'pi', parentProfile: PUBLIC_PARENT, manual: true, nonConfidential: true, uncensored: true }],
    picker: {
      defaultProfile: 'neon-high',
      harnesses: [group('hermes', 'Hermes', 0), group('antigravity', 'Antigravity', 1), group('pi', 'Pi', 3)],
      models: [
        model('antigravity', 'gemini-4-neon', ['neon-high'], 'high', ['session', 'chat']),
      ],
    },
  };
  writeFileSync(modelsFile, JSON.stringify(table));
  const gateCalls = [];
  const sessions = createSessionService({
    choices: sessionOptionsReader({ file: modelsFile }),
    sessionStore: createSessionStore({ file: join(root, 'sessions.json') }),
    homeCwd: root,
    quotaGate: async (input) => { gateCalls.push(input.profile); return { decision: 'allow' }; },
    adapter: {
      create: async ({ requestId, profile }) => ({
        sessionId: requestId,
        requested: profile === PUBLIC_PARENT
          ? { profile, provider: 'pi-refuseless', model: 'deepseek-v4.1-flash-abliterated-fast', effort: 'high' }
          : { profile, provider: 'antigravity', model: 'gemini-4-neon', effort: 'high' },
      }),
      stop: async () => ({ daemonStatus: 'stopped' }),
    },
  });
  const body = (requestId, profile, extras = {}) => ({
    requestId, prompt: 'fixture only', profile, mode: 'bypass', fast: false, ...extras,
  });
  const ownerCreate = await sessions.createSession({ deviceId: 'fixture-device', owner: true, body: body('ref-owner', PUBLIC_PRESET) });
  assert.equal(ownerCreate.created, true);
  assert.equal(ownerCreate.session.requested.provider, 'pi-refuseless');
  assert.deepEqual(gateCalls, [], 'Refuseless manual route must bypass quota gate (gate:false)');
  await assert.rejects(sessions.createSession({ deviceId: 'fixture-device', owner: false, body: body('ref-nonowner', PUBLIC_PRESET) }),
    { status: 400, code: 'model_choice_invalid' });
  await assert.rejects(sessions.createSession({ deviceId: 'fixture-device', owner: true, flow: true, body: body('ref-flow', PUBLIC_PRESET) }),
    { status: 400, code: 'model_choice_invalid' });
  await assert.rejects(sessions.createSession({ deviceId: 'fixture-device', owner: true, body: body('ref-confidential', PUBLIC_PRESET, { confidential: true }) }),
    { status: 400, code: 'model_choice_invalid' });
  const parent = await sessions.createSession({ deviceId: 'fixture-device', owner: true, body: body('ref-parent', 'neon-high') });
  await assert.rejects(sessions.createSession({ deviceId: 'fixture-device', owner: true, body: body('ref-child', PUBLIC_PRESET, { parentId: parent.session.id }) }),
    { status: 400, code: 'model_choice_invalid' });
  assert.deepEqual(gateCalls, ['neon-high'], 'only the ordinary parent launch consults quotaGate');
});

test('Antigravity Orchestrator (Neon) is exposed as a distinct manual-only Session option bounded to Antigravity', () => {
  const table = {
    models: {
      'claude-opus-5-5': { label: 'Claude Opus 5.5', modelId: 'claude-opus-5-5' },
      'gemini-4-neon': { label: 'Gemini 4 Neon', modelId: 'gemini-4-neon' },
      'gemini-4-hydrogen': { label: 'Gemini 4 Hydrogen', modelId: 'gemini-4-hydrogen' },
      'gemini-pro-orchestrator-neon': { label: 'Orchestrator（Neon＋Hydrogen）', modelId: 'gemini-pro-orchestrator-neon' },
    },
    profiles: {
      'opus-medium': { model: 'claude-opus-5-5', harness: 'claude', effort: 'medium' },
      'neon-high': { model: 'gemini-4-neon', harness: 'antigravity', effort: 'high' },
      'hydrogen-high': { model: 'gemini-4-hydrogen', harness: 'antigravity', effort: 'high' },
      'neon-orchestrator': { model: 'gemini-pro-orchestrator-neon', harness: 'antigravity', effort: 'high', manual: true },
      'pi-bad-orchestrator': { model: 'gemini-pro-orchestrator-neon', harness: 'pi', effort: 'high', manual: true },
    },
    entrances: [
      { kind: 'work', status: 'manual', work: { provider: 'antigravity', model: 'gemini-pro-orchestrator-neon', thinking: null } },
    ],
    employees: { providers: { claude: 'claude-subscription-directsdk-experimental', antigravity: 'laa-agy', pi: 'laa-pi' } },
    picker: {
      defaultProfile: 'opus-medium',
      harnesses: [
        group('hermes', 'Hermes', 0),
        group('antigravity', 'Google AI Ultra（Neon / Hydrogen）', 1),
        group('claude', 'Claude Max（Opus / Mythos）', 2),
        group('pi', 'Pi', 3),
      ],
      models: [
        model('claude', 'claude-opus-5-5', ['opus-medium'], 'medium', ['session', 'chat']),
        model('antigravity', 'gemini-4-neon', ['neon-high'], 'high', ['session', 'chat']),
        model('antigravity', 'gemini-4-hydrogen', ['hydrogen-high'], 'high', ['session', 'chat']),
        model('antigravity', 'gemini-pro-orchestrator-neon', ['neon-orchestrator'], 'high', ['session', 'chat']),
        model('pi', 'gemini-pro-orchestrator-neon', ['pi-bad-orchestrator'], 'high', ['session']),
      ],
    },
  };
  const opt = sessionOptionsFrom(table, () => ({ available: true }));
  const agyModels = opt.models.filter((m) => m.harnessId === 'antigravity');
  assert.deepEqual(agyModels.map((m) => m.model), ['gemini-4-neon', 'gemini-4-hydrogen', 'gemini-pro-orchestrator-neon']);
  const orch = agyModels[2];
  assert.equal(orch.label, 'Orchestrator（Neon＋Hydrogen）');
  assert.equal(orch.provider, 'antigravity');
  assert.equal(orch.manual, true);
  assert.equal(orch.metered, undefined);
  assert.equal(orch.billing, undefined);
  const orchProfile = opt.switchProfiles.find((p) => p.id === 'neon-orchestrator');
  assert.equal(orchProfile.manual, true);
  assert.equal(orchProfile.metered, false);
  // Bounded to Antigravity only: Pi orchestrator entry is dropped and Staff Chat never includes Orchestrator.
  assert.ok(!opt.models.some((m) => m.model === 'gemini-pro-orchestrator-neon' && m.provider !== 'antigravity'));
  assert.ok(!opt.chat.models.some((m) => m.chatModel === 'gemini-pro-orchestrator-neon'));
  // Strictly excluded from automatic default selection and auto-router standing profiles.
  const badDefault = structuredClone(table);
  badDefault.picker.defaultProfile = 'neon-orchestrator';
  assert.equal(sessionOptionsFrom(badDefault).defaultProfile, null);
  assert.equal(isStandingProfile('neon-orchestrator'), false);
});
