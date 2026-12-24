import assert from 'node:assert/strict';
import test from 'node:test';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import {
  CANONICAL_CATALOG_SCHEMA,
  RETIRED_PROVIDERS,
  buildCanonicalCatalog,
  canonicalModelId,
  dedupeEfforts,
  entriesForContext,
  isPoolExpired,
  isRetiredLocalOrFree,
  normalizeModelKey,
  reconcileEntrances,
  stripEffortSuffix,
} from '../src/sessions/model-catalog.mjs';
import { sessionOptionsFrom, sessionOptionsReader } from '../src/sessions/options.mjs';

const LIVE_MODELS_PATH = '/Users/laa/hq/harness/models.json';
const loadLive = () => JSON.parse(readFileSync(LIVE_MODELS_PATH, 'utf8'));

test('normalizeModelKey, stripEffortSuffix and dedupeEfforts match Swift normalization contract', () => {
  assert.equal(normalizeModelKey('["opencode-go","deepseek-v4.1-flash"]'), 'deepseek-v4-1-flash');
  assert.equal(normalizeModelKey('openai-api:gpt-6.3-astra[1m]'), 'gpt-6-3-astra');
  assert.equal(normalizeModelKey('anthropic:claude-opus-5-5-20261201'), 'claude-opus-5-5');
  assert.equal(normalizeModelKey('opencode/muse-ember-1.1-free'), 'muse-ember-1-1-free');
  assert.equal(normalizeModelKey('qwen3:4b'), 'qwen3-4b');
  assert.equal(stripEffortSuffix('gemini-4-neon-high'), 'gemini-4-neon');
  assert.equal(stripEffortSuffix('deepseek-v4.1-flash-fast'), 'deepseek-v4.1-flash-fast');
  assert.deepEqual(dedupeEfforts(['high', 'LOW', 'high', 'xhigh', 'medium', '']), ['low', 'medium', 'high', 'xhigh']);
  assert.equal(canonicalModelId('pi-opencode-go', 'muse-ember-1.1'), 'pi-opencode-go:muse-ember-1.1');
  assert.equal(isRetiredLocalOrFree('pi-opencode-free', 'muse-ember-1.1-free'), true);
  assert.equal(isRetiredLocalOrFree('ollama', 'llama3'), true);
  assert.equal(isRetiredLocalOrFree('laa-pi', 'ollama:qwen3'), true);
  assert.equal(isRetiredLocalOrFree('laa-pi', 'muse-ember-1.1-free'), true);
  assert.equal(isRetiredLocalOrFree('pi-opencode-go', 'muse-ember-1.1'), false);
  assert.equal(isPoolExpired({ group: 'ended', status: 'retired' }), true);
  assert.equal(isPoolExpired({ group: 'small', status: 'active', ends: '2026-12-15' }, new Date('2026-12-18T00:00:00Z')), true);
  assert.equal(isPoolExpired({ group: 'small', status: 'active', ends: '2026-12-20' }, new Date('2026-12-18T00:00:00Z')), false);
});

test('live models.json 4-entrance reconciliation matches canonical catalog and preserves local speech', () => {
  const table = loadLive();
  const opts = sessionOptionsFrom(table);
  const rec = reconcileEntrances(table, opts);

  assert.equal(rec.schema, CANONICAL_CATALOG_SCHEMA);
  assert.equal(rec.valid, true);
  assert.equal(rec.sessionNewEqualsSwitch, true);
  assert.equal(rec.chatRegularEqualsStaffBulk, true);
  // Owner 2026-12-24: OpenGateway Santa/Eco replaces DeepInfra + 2 Fireworks (-1),
  // Antigravity Ultra reverted to Opus 5.5, Pi Sonnet 5.6 (sub + API) removed (-2).
  const presetCount = table.orchestratorPresets.length;
  const nonPresetSession = rec.entrances.sessionNew.eligibleIds.filter((id) => !id.includes(':preset:'));
  assert.equal(rec.entrances.sessionNew.eligibleCount, 17 + presetCount);
  assert.equal(rec.entrances.sessionSwitch.eligibleCount, 17 + presetCount);
  assert.equal(rec.entrances.sessionNew.eligibleIds.filter((id) => id.includes(':preset:')).length, presetCount);
  assert.equal(nonPresetSession.length, 17);
  assert.ok(nonPresetSession.includes('antigravity:claude-opus-5-5'));
  assert.ok(!nonPresetSession.includes('antigravity:claude-opus-5-6'));
  assert.ok(!nonPresetSession.includes('claude:claude-sonnet-5-6'));
  assert.ok(!nonPresetSession.includes('pi-claude-api:claude-sonnet-5-6'));
  assert.ok(nonPresetSession.includes('pi-opengateway:deepseek/deepseek-v4.1-flash-santa'));
  assert.ok(nonPresetSession.includes('pi-opengateway:deepseek/deepseek-v4.1-flash-eco'));
  assert.equal(rec.entrances.chatRegular.eligibleCount, 12);
  assert.equal(rec.entrances.chatUncensored.eligibleCount, 3);
  assert.equal(rec.entrances.staffBulkChat.eligibleCount, 12);
  assert.equal(rec.entrances.staffBulkVoice.eligibleCount, 12);
  assert.ok(!rec.entrances.chatRegular.eligibleIds.includes('claude:claude-sonnet-5-6'));
  assert.ok(!rec.entrances.chatRegular.eligibleIds.includes('pi-claude-api:claude-sonnet-5-6'));
  for (const entrance of ['chatRegular', 'chatUncensored', 'staffBulkChat', 'staffBulkVoice']) {
    assert.ok(!rec.entrances[entrance].eligibleIds.some((id) => /opencode-go/i.test(id)), `${entrance} must not offer On Hold`);
  }
  assert.equal(rec.summary.supersededChatEntries, 0);
  assert.ok(rec.summary.localSpeechRetained.includes('haas-ja-v1.5'));
  assert.equal(table.pools.local.status, 'active');

  // API routes use distinct `<route>/<model>` chat IDs on laa-pi, so zero Chat entries are superseded.
  const supersededIds = opts.catalog.entries.filter((e) => e.supersededBy).map((e) => [e.id, e.supersededBy]);
  assert.deepEqual(supersededIds, []);

  // 2026-12-21 owner directives: paid OpenAI API (gpt-6.3-astra-api-high) is excluded;
  // Helium is Work Parent-only (workChild='forbidden'); Astra is Design/Review/Adviser only;
  // Muse Glimmer 1.5 30B Standard & CHiPS-Abliterated are active in Session & Chat.
  assert.ok(!opts.catalog.entries.some((e) => e.provider === 'pi-openai-api'));
  const astraSub = opts.catalog.entries.find((e) => e.id === 'pi:gpt-6.3-astra');
  assert.ok(astraSub);
  assert.equal(astraSub.restrictions.workChild, 'design_review_adviser_only');
  const helium = opts.catalog.entries.find((e) => e.id === 'antigravity:gemini-helium');
  assert.ok(helium);
  assert.equal(helium.chatProvider, 'laa-agy');
  assert.equal(helium.restrictions.workChild, 'forbidden');
  assert.ok(helium.profiles.includes('helium-high'));
  const heliumApi = opts.catalog.entries.find((e) => e.id === 'pi-gemini-api:gemini-helium');
  assert.ok(heliumApi);
  assert.equal(heliumApi.chatProvider, 'laa-pi');
  assert.equal(heliumApi.restrictions.workChild, 'forbidden');
  assert.equal(heliumApi.label, 'Gemini 4 Helium (API)');
  assert.ok(!opts.catalog.entries.some((e) => e.modelId === 'gemini-4-helium'));
  const glimmerStd = opts.catalog.entries.find((e) => e.id === 'pi-colab-llm:laa-colab-open-llm-muse-glimmer-std');
  const glimmerChips = opts.catalog.entries.find((e) => e.id === 'pi-colab-llm:laa-colab-open-llm-muse-glimmer-chips');
  assert.ok(glimmerStd && glimmerStd.uncensored === false && glimmerStd.chatProvider === 'laa-pi');
  const claudeApiOpus = opts.catalog.entries.find((e) => e.id === 'pi-claude-api:claude-opus-5-6');
  const claudeApiSonnet = opts.catalog.entries.find((e) => e.id === 'pi-claude-api:claude-sonnet-5-6');
  const claudeSubSonnet = opts.catalog.entries.find((e) => e.id === 'claude:claude-sonnet-5-6');
  const devinCloud = opts.catalog.entries.find((e) => e.id === 'devin-cloud:devin-cloud');
  assert.ok(claudeApiOpus && claudeApiOpus.label.endsWith(' (API)') && claudeApiOpus.manual === true && claudeApiOpus.metered === true);
  assert.equal(claudeApiSonnet, undefined, 'Pi Sonnet 5.6 API removed');
  assert.equal(claudeSubSonnet, undefined, 'Pi Sonnet 5.6 subscription removed');
  assert.ok(devinCloud && devinCloud.label.endsWith('(Devin)') && devinCloud.manual === true && devinCloud.metered === true);
  assert.equal(devinCloud.restrictions.workParent, 'manual_owner_nonconfidential');
  assert.equal(devinCloud.restrictions.workChild, 'forbidden');
  assert.ok(glimmerChips && glimmerChips.uncensored === true && glimmerChips.chatProvider === 'laa-monet-uncensored');
  for (const id of [helium.id, heliumApi.id, glimmerStd.id]) {
    assert.ok(rec.entrances.sessionNew.eligibleIds.includes(id), id);
    assert.ok(rec.entrances.chatRegular.eligibleIds.includes(id), id);
  }
  assert.ok(rec.entrances.sessionNew.eligibleIds.includes(glimmerChips.id), glimmerChips.id);
  assert.ok(rec.entrances.chatUncensored.eligibleIds.includes(glimmerChips.id), glimmerChips.id);

  // Refuseless DS1214 Abliterated is marked metered in catalog and isolated in Chat to laa-monet-uncensored.
  const ref = opts.catalog.entries.find((e) => e.id === 'pi-refuseless:deepseek-v4.1-flash-abliterated');
  assert.ok(ref);
  assert.equal(ref.metered, true);
  assert.equal(ref.uncensored, true);
  assert.equal(ref.nonConfidential, true);
  assert.equal(ref.chatProvider, 'laa-monet-uncensored');
  assert.equal(ref.restrictions.workParent, 'manual_owner_nonconfidential');

  // OpenGateway sionic-ai ZDR DS1214 Santa & Eco (2026-12-24 fup_92fc50424811) replace retired DeepInfra & Fireworks DS1214.
  for (const ogId of [
    'pi-opengateway:deepseek/deepseek-v4.1-flash-santa',
    'pi-opengateway:deepseek/deepseek-v4.1-flash-eco',
  ]) {
    const og = opts.catalog.entries.find((e) => e.id === ogId);
    assert.ok(og, ogId);
    assert.equal(og.metered, true);
    assert.equal(og.manual, true);
    assert.equal(Boolean(og.nonConfidential), false);
    assert.equal(og.onHold, false);
    assert.equal(og.chatProvider, 'laa-pi');
    assert.ok(rec.entrances.sessionNew.eligibleIds.includes(og.id));
    assert.ok(rec.entrances.chatRegular.eligibleIds.includes(og.id));
    assert.ok(rec.entrances.sessionConfidential.eligibleIds.includes(og.id));
  }
  for (const retiredId of [
    'pi-deepinfra:deepseek-ai/DeepSeek-V4.1-Flash-1214',
    'pi-fireworks:accounts/fireworks/routers/deepseek-v4p1-flash-1214-ultrafast',
    'pi-fireworks:accounts/fireworks/models/deepseek-v4p1-flash-1214',
  ]) {
    assert.equal(opts.catalog.entries.find((e) => e.id === retiredId), undefined, `${retiredId} must be retired`);
  }

  // DS1214 Free and OpenRouter standby are worker-only (separate from Go, never in Session/Chat eligible lists).
  assert.ok(rec.workerOnly.some((w) => w.id === 'opencode-free:opencode/deepseek-v4.1-flash-free'));
  assert.ok(rec.workerOnly.some((w) => w.id === 'pi-openrouter:deepseek/deepseek-v4.1-flash-1214'));
  assert.ok(!rec.entrances.sessionNew.eligibleIds.includes('opencode-free:opencode/deepseek-v4.1-flash-free'));
  assert.ok(!rec.entrances.chatRegular.eligibleIds.includes('opencode-free:opencode/deepseek-v4.1-flash-free'));
  assert.ok(!rec.entrances.sessionNew.eligibleIds.includes('pi-openrouter:deepseek/deepseek-v4.1-flash-1214'));
  assert.ok(!rec.entrances.chatRegular.eligibleIds.includes('pi-openrouter:deepseek/deepseek-v4.1-flash-1214'));

  // Zero local LLMs and zero retired Ember 1.1 Free anywhere in catalog entries or picker outputs.
  for (const id of rec.entrances.sessionNew.eligibleIds) {
    assert.ok(!RETIRED_PROVIDERS.has(id.split(':')[0]), id);
    assert.ok(!/muse-ember-1\.1-free|qwen3:4b|local-qwen|ollama|lmstudio/i.test(id), id);
  }
  assert.ok(opts.catalog.entries.every((e) => !/muse-ember-1\.1-free/i.test(e.modelId)));
});

test('entriesForContext enforces owner/child/confidential/flow/providerSwitch/canChangeModel/persistent boundaries', () => {
  const table = loadLive();
  const opts = sessionOptionsFrom(table);
  const { catalog } = opts;

  const ownerNew = entriesForContext(catalog, 'session_new', { owner: true, isChild: false, confidential: false });
  assert.ok(ownerNew.distinctEligibleIds.includes('pi-refuseless:deepseek-v4.1-flash-abliterated'));
  assert.ok(ownerNew.distinctEligibleIds.includes('pi-refuseless:deepseek-v4.1-flash-abliterated-fast'));
  assert.ok(!ownerNew.distinctEligibleIds.some((id) => id.startsWith('pi-opencode-go:')));

  for (const restricted of [
    'pi-refuseless:deepseek-v4.1-flash-abliterated',
    'pi-refuseless:deepseek-v4.1-flash-abliterated-fast',
  ]) {
    const child = entriesForContext(catalog, 'session_new', { owner: true, isChild: true });
    assert.ok(child.disabled.some((d) => d.entry.id === restricted && d.reason.includes('子Session')));
    const conf = entriesForContext(catalog, 'session_new', { owner: true, confidential: true });
    assert.ok(conf.disabled.some((d) => d.entry.id === restricted && d.reason.includes('機密')));
    const nonOwner = entriesForContext(catalog, 'session_new', { owner: false });
    assert.ok(nonOwner.disabled.some((d) => d.entry.id === restricted && d.reason.includes('オーナー')));
    const flow = entriesForContext(catalog, 'session_new', { owner: true, isFlow: true });
    assert.ok(flow.disabled.some((d) => d.entry.id === restricted && d.reason.includes('フロー')));
  }

  // providerSwitch: false keeps cross-provider entries disabled with explicit reason.
  const noSwitch = entriesForContext(catalog, 'session_switch', {
    owner: true, currentProvider: 'antigravity', providerSwitch: false, canChangeModel: true,
  });
  assert.ok(noSwitch.eligible.every((e) => e.provider === 'antigravity'));
  const blockedCross = noSwitch.disabled.find((d) => d.entry.id === 'pi:gpt-6.3-astra');
  assert.ok(blockedCross && blockedCross.reason.includes('提供元'));

  // canChangeModel: false disables all session models.
  const noChange = entriesForContext(catalog, 'session_switch', { owner: true, canChangeModel: false });
  assert.equal(noChange.eligible.length, 0);
  assert.ok(noChange.disabled.some((d) => d.entry.id === 'pi-google:gemini-4-neon' && d.reason.includes('モデル変更')));

  // persistent: true disables all session models.
  const persist = entriesForContext(catalog, 'session_switch', { owner: true, persistent: true });
  assert.equal(persist.eligible.length, 0);
  assert.ok(persist.disabled.some((d) => d.reason.includes('Persistent')));
});

test('malformed picker.models listing worker-only opencode-free is stripped from pickers and kept worker-only', () => {
  const table = {
    pools: {
      'google-ai-ultra': { group: 'main', status: 'active' },
      'opencode-zen-free': { group: 'small', status: 'manual' },
    },
    models: {
      'gemini-4-neon': { label: 'Gemini 4 Neon', modelId: 'gemini-4-neon' },
      'deepseek-flash-free': { label: 'DS1214 Free', modelId: 'opencode/deepseek-v4.1-flash-free' },
    },
    profiles: {
      'neon-high': { model: 'gemini-4-neon', harness: 'antigravity', effort: 'high', pool: 'google-ai-ultra' },
      'oc-free-high': { model: 'deepseek-flash-free', harness: 'opencode-free', effort: 'high', manual: true, gate: false, pool: 'opencode-zen-free' },
    },
    entrances: [
      { kind: 'work', status: 'manual', work: { provider: 'opencode-free', model: '{{id:deepseek-flash-free}}', thinking: null } },
    ],
    employees: { providers: { antigravity: 'laa-agy', 'opencode-free': 'laa-pi' } },
    picker: {
      defaultProfile: 'neon-high',
      harnesses: [
        { id: 'hermes', name: 'Hermes', order: 0 },
        { id: 'antigravity', name: 'Antigravity', order: 1 },
        { id: 'opencode', name: 'OpenCode', order: 2 },
      ],
      models: [
        { harnessId: 'antigravity', model: 'gemini-4-neon', profiles: ['neon-high'], defaultEffort: 'high', chatEfforts: ['high', 'low', 'high'], surfaces: ['session', 'chat'] },
        { harnessId: 'opencode', model: 'deepseek-flash-free', profiles: ['oc-free-high'], defaultEffort: 'high', surfaces: ['session', 'chat'] },
      ],
    },
  };
  const opts = sessionOptionsFrom(table);
  assert.deepEqual(opts.profiles.map((p) => p.id), ['neon-high']);
  assert.equal(opts.models.some((m) => m.provider === 'opencode-free'), false);
  assert.equal(opts.chat.models.some((m) => m.provider === 'opencode-free'), false);
  assert.deepEqual(opts.chat.models[0].efforts, ['low', 'high']);
  const cat = opts.catalog.entries.find((e) => e.provider === 'opencode-free');
  assert.ok(cat && cat.surfaces.length === 1 && cat.surfaces[0] === 'worker');
});

test('retainedProfile rejects retired models, ended pools, and retired providers; no-contract fails closed 503', (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'model-catalog-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const file = join(dir, 'models.json');
  const table = {
    pools: {
      'google-ai-ultra': { group: 'main', status: 'active' },
      'ended-pool': { group: 'ended', status: 'active' },
    },
    models: {
      'gemini-4-neon': { label: 'Gemini 4 Neon', modelId: 'gemini-4-neon' },
      'retired-model': { label: 'Old', modelId: 'old-1', status: 'retired' },
      'ember-free': { label: 'Ember Free', modelId: 'muse-ember-1.1-free' },
    },
    profiles: {
      'neon-high': { model: 'gemini-4-neon', harness: 'antigravity', effort: 'high', pool: 'google-ai-ultra' },
      'old-high': { model: 'retired-model', harness: 'antigravity', effort: 'high', pool: 'google-ai-ultra' },
      'ended-high': { model: 'gemini-4-neon', harness: 'antigravity', effort: 'high', pool: 'ended-pool' },
      'local-high': { model: 'gemini-4-neon', harness: 'pi-local', effort: 'high', pool: 'google-ai-ultra' },
      'free-high': { model: 'ember-free', harness: 'pi-opencode-free', effort: 'high', pool: 'google-ai-ultra' },
    },
    picker: {
      defaultProfile: 'neon-high',
      harnesses: [{ id: 'antigravity', name: 'Antigravity', order: 1 }],
      models: [{ harnessId: 'antigravity', model: 'gemini-4-neon', profiles: ['neon-high'], defaultEffort: 'high', surfaces: ['session'] }],
    },
  };
  writeFileSync(file, JSON.stringify(table));
  const reader = sessionOptionsReader({ file, requirePicker: true });
  assert.ok(reader.retainedProfile('neon-high', { savedPin: true }));
  assert.equal(reader.retainedProfile('old-high', { savedPin: true }), null);
  assert.equal(reader.retainedProfile('ended-high', { savedPin: true }), null);
  assert.equal(reader.retainedProfile('local-high', { savedPin: true }), null);
  assert.equal(reader.retainedProfile('free-high', { savedPin: true }), null);

  // No-contract / empty picker fails closed with 503 options_unavailable.
  writeFileSync(file, JSON.stringify({ pools: {}, models: {}, profiles: {}, picker: { defaultProfile: null, harnesses: [], models: [] } }));
  assert.throws(() => reader(), (err) => err.status === 503 && err.code === 'options_unavailable');
  const emptyCat = buildCanonicalCatalog({}, { models: [], defaultProfile: null, chat: { models: [] } });
  assert.equal(emptyCat.valid, false);
  assert.deepEqual(emptyCat.entries, []);
});
