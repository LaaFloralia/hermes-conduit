import { astraParentWindow, parentChoices, validParentPreset } from './work-parents.mjs';
// /v1/session-options — the model/effort choices the app offers for a new
// session, read from the HQ model table (hq/harness/models.json) that
// laa-personal-agent resolves profiles against. Reading the same file keeps the
// app from offering a profile the wrapper would refuse.

import { readFileSync, statSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { resolvePaseoBin } from '../config.mjs';
import { BridgeError } from '../errors.mjs';
import { supportsPersistent } from './features.mjs';
import { providerAvailability, withAvailability } from './availability.mjs';
import { entranceProfiles, workRoute } from './entrance-profiles.mjs';
import {
  RETIRED_PROVIDERS,
  WORKER_ONLY_PROVIDERS,
  buildCanonicalCatalog,
  dedupeEfforts,
  isRetiredLocalOrFree,
} from './model-catalog.mjs';

export const CLAUDE_SUBSCRIPTION_PROFILE_RE = /^(?:opus|sonnet|mythos|haiku|fable)-/i;

export function isClaudeSubscriptionProfile(id, table = null) {
  if (typeof id !== 'string' || !id) return false;
  const entry = table?.profiles?.[id];
  if (entry && typeof entry === 'object') {
    return entry.harness === 'claude' || entry.pool === 'claude-ultra';
  }
  return CLAUDE_SUBSCRIPTION_PROFILE_RE.test(id);
}

export function claudeMaxEnabled(table) {
  if (table?.availability?.claudeMax && typeof table.availability.claudeMax.enabled === 'boolean') {
    return table.availability.claudeMax.enabled;
  }
  const poolStatus = table?.pools?.['claude-ultra']?.status;
  if (poolStatus === 'stopped' || poolStatus === 'retired' || poolStatus === 'ended') {
    return false;
  }
  return true;
}

export function piGoogleMandatory(table) {
  return table?.availability?.piGoogle?.enabled === true
    && table?.dispatch?.googleRoute?.mandatoryAllRoutes === true;
}

function disabledClaudeHarnesses(table) {
  const disabled = new Set();
  if (!claudeMaxEnabled(table)) {
    const harnesses = table?.availability?.claudeMax?.harnesses;
    for (const h of (Array.isArray(harnesses) && harnesses.length ? harnesses : ['claude'])) {
      disabled.add(h);
    }
  }
  if (table?.availability?.piClaudeApi?.enabled === false) {
    const harnesses = table?.availability?.piClaudeApi?.harnesses;
    for (const h of (Array.isArray(harnesses) && harnesses.length ? harnesses : ['pi-claude-api'])) {
      disabled.add(h);
    }
  }
  return disabled;
}

let registryCache = { file: null, mtimeMs: -1, table: null };

export function readModelsRegistry({ file = resolveModelsFile() } = {}) {
  try {
    const mtimeMs = statSync(file).mtimeMs;
    if (registryCache.file === file && registryCache.mtimeMs === mtimeMs) return registryCache.table;
    const table = JSON.parse(readFileSync(file, 'utf8'));
    registryCache = { file, mtimeMs, table };
    return table;
  } catch {
    return null;
  }
}

export function claudeMaxEnabledFromFile({ file = resolveModelsFile() } = {}) {
  const table = readModelsRegistry({ file });
  return table ? claudeMaxEnabled(table) : true;
}
// The harnesses a Work session can run on; one that cannot run now keeps its place with the
// engine's reason on its label (availability.mjs). Dots (`dots-max`) is retired from Hortensia
// (owner, 2026-12-14): it is never offered, listed or switched to; the local dots-bridge
// `send_to_app` receiver used directly by ChatGPT.app is unaffected (hq/tools/DOTS.md).
// Claude Code and Pi on their API keys (`claude-api`, `pi-openai-api`) are the same harnesses on
// a metered key; HQ's delegation entry runs them (personal_agent_bridge.mjs) when a manual Work
// entrance names the exact route (2026-11-26, the harness selector).
const WORK_HARNESSES = ['claude', 'pi', 'codex', 'dsh', 'hermes-claude-api', 'hermes-openai-api', 'antigravity',
  'claude-api', 'pi-openai-api', 'pi-google', 'pi-opengateway', 'pi-deepinfra', 'pi-fireworks', 'pi-opencode-go', 'pi-opencode-free',
  'pi-gemini-api', 'pi-claude-api', 'pi-colab-llm', 'pi-refuseless', 'devin-cloud'];
// Metered API routes: offered only by hand, with the route in the label, and marked `metered`
// so a client can say so without keeping its own list.
const PAID_ROUTES = { 'hermes-claude-api': { prefix: 'anthropic:', suffix: '（API）' },
  'hermes-openai-api': { prefix: 'openai-api:', suffix: '（API）' },
  'claude-api': { prefix: '', suffix: '（API）' }, 'pi-openai-api': { prefix: '', suffix: '（API）' },
  'pi-gemini-api': { prefix: '', suffix: '（API）' }, 'pi-claude-api': { prefix: '', suffix: '（API）' } };
const MANUAL_API_ROUTES = new Set(['pi-gemini-api', 'pi-claude-api', 'claude-api', 'pi-openai-api', 'hermes-claude-api', 'hermes-openai-api']);
const MANUAL_OPT_IN_ROUTES = new Set(['pi-opencode-go', 'pi-opencode-free', 'opencode-free', 'pi-colab-llm', 'pi-refuseless', 'pi-google', 'pi-opengateway', 'pi-deepinfra', 'pi-fireworks', 'devin-cloud']);
const UNCENSORED_ROUTES = new Set();
const NON_CONFIDENTIAL_ROUTES = new Set(['dsh', 'pi-opencode-go', 'pi-opencode-free', 'opencode-free', 'opencode-go', 'pi-colab-llm', 'pi-refuseless', 'pi-google', 'devin-cloud']);
const NON_DEFAULT_PROVIDERS = new Set([...RETIRED_PROVIDERS, ...MANUAL_API_ROUTES, ...MANUAL_OPT_IN_ROUTES, 'pi', 'dsh']);
const ORCHESTRATOR_MODELS = new Set(['gemini-pro-orchestrator-neon']);
// The model id a Work entrance and the launch body carry for a profile.
const DSH_ROUTES = { dsh: 'opencode-go' };
const SUBSCRIPTION_PROVIDERS = new Set(['claude', 'pi', 'codex', 'antigravity', 'dsh']);
const API_DISPLAY_PROVIDERS = new Set(['pi-openai-api', 'pi-gemini-api', 'pi-claude-api', 'claude-api', 'hermes-claude-api', 'hermes-openai-api']);
function pickerDisplayLabel(provider, modelId, label) {
  if (typeof label !== 'string' || !label) return label;
  // The same Ultra account has independent Antigravity and third-party
  // allowances. Keep the distinction in the title used by installed clients.
  if (provider === 'antigravity' && (modelId === 'claude-opus-5-5' || modelId === 'claude-opus-5-6')) return label + '（Google AI Ultra）';
  if (modelId === 'gemini-4-neon' || modelId === 'gemini-4-carbon' || modelId === 'gemini-helium') {
    if (provider === 'pi-google') return `${label}（Pi月間枠）`;
  }
  if (provider === 'devin-cloud') {
    return /\(Devin\)\s*$/i.test(label) ? label : `${label} (Devin)`;
  }
  if (API_DISPLAY_PROVIDERS.has(provider) && !/\(API\)\s*$/i.test(label)) {
    return `${label} (API)`;
  }
  return label;
}
function billingLabel() {
  // Owner 2026-12-20: remove all explanatory billing subtitles under model names;
  // metered API routes are distinguished directly in the model name (`(API)`).
  return null;
}
function wireModel(harness, modelId) {
  if (Object.hasOwn(DSH_ROUTES, harness)) return JSON.stringify([DSH_ROUTES[harness], modelId]);
  return (PAID_ROUTES[harness]?.prefix ?? '') + modelId;
}

// One reader of the engine's provider states for the live Bridge.
let shared = null;
export function sharedProviderAvailability() {
  if (shared === null) {
    let bin = null;
    try { bin = resolvePaseoBin(); } catch { bin = null; }
    shared = providerAvailability({ bin });
    void shared.refresh();
  }
  return shared;
}

export function resolveModelsFile(env = process.env) {
  return env.LAA_BRIDGE_MODELS_FILE || join(homedir(), 'hq', 'harness', 'models.json');
}

// Mirrors the wrapper's fast mapping: Codex and ChatGPT Pro GPT on Pi have a fast tier.
export function fastSupported(harness, modelId) {
  return harness === 'codex'
    || (harness === 'pi' && typeof modelId === 'string' && modelId.startsWith('gpt-'));
}

// HQ writes a wire id as {{id:<model key>}} and expands it on each read
// (hq/harness/models.py). The Bridge reads the raw file, so it expands the same
// way. An unknown key stays as written and matches nothing.
function expandModelId(table, value) {
  if (typeof value !== 'string') return value;
  return value.replace(/\{\{id:([^{}]+)\}\}/g, (written, key) =>
    (typeof table.models?.[key]?.modelId === 'string' ? table.models[key].modelId : written));
}

// Manual paid routes require an exact manual Work entrance. Other manual
// profiles may also be named by HQ dispatch.manual_profiles; neither changes
// the automatic default.
function entranceExists(table, profile, statuses = ['manual']) {
  const modelId = table.models?.[profile.model]?.modelId;
  const wire = profile.harness === 'dsh' ? modelId : wireModel(profile.harness, modelId);
  return typeof modelId === 'string' && (table.entrances ?? []).some((entry) => {
    const route = workRoute(entry);
    return statuses.includes(entry.status) && route?.provider === profile.harness && expandModelId(table, route.model) === wire &&
      (route.thinking === profile.effort || (['dsh-refuseless', 'pi-refuseless', 'pi-opencode-go', 'pi-opencode-free', 'opencode-free', 'pi-colab-llm', 'pi-google', 'pi-gemini-api', 'pi-openai-api', 'pi-claude-api', 'pi-opengateway', 'pi-deepinfra', 'pi-fireworks', 'antigravity'].includes(profile.harness) && route.thinking == null));
  });
}

// HQ chooses what is visible. Route/model ids and existing profile ids remain
// the launch contract; display harness ids need not equal the provider id.
function pickerOptions(table, availability) {
  const picker = table.picker;
  const claudeMax = claudeMaxEnabled(table);
  const mandatoryPiGoogle = piGoogleMandatory(table);
  const disabledHarnesses = disabledClaudeHarnesses(table);
  const harnesses = (Array.isArray(picker?.harnesses) ? picker.harnesses : [])
    .filter((row) => typeof row?.id === 'string' && typeof row.name === 'string' && Number.isFinite(row.order) && !RETIRED_PROVIDERS.has(row.id))
    .map(({ id, name, order, kind }) => ({ id, name, order, kind: kind ?? id }))
    .sort((a, b) => a.order - b.order);
  const knownHarnesses = new Set(harnesses.map((row) => row.id));
  const pickerHarness = (choice, fallback) => choice.harness && choice.harness !== choice.provider && knownHarnesses.has(choice.harness)
    ? choice.harness : fallback;
  const chatHarness = harnesses.find(({ id }) => id === 'hermes');
  const profiles = new Map();
  const models = [];
  const chatModels = new Map();
  const rawDefault = picker?.defaultProfile;
  const parentDefaults = table.dispatch?.parentDefaults ?? {};
  const defaultProfile = (!claudeMax && typeof rawDefault === 'string' && isClaudeSubscriptionProfile(rawDefault, table))
    ? (parentDefaults.antigravity ?? parentDefaults.hermes ?? 'neon-high')
    : rawDefault;
  let validDefault = false;
  for (const row of Array.isArray(picker?.models) ? picker.models : []) {
    const { harnessId, model, defaultEffort, surfaces } = row ?? {};
    const modelEntry = table.models?.[model];
    const modelId = modelEntry?.modelId;
    // HQ keeps retired models as history-only rows (status 'retired'); they are never offered.
    if (modelEntry?.status === 'retired' || isRetiredLocalOrFree(null, modelId)) continue;
    const modelLabel = modelEntry?.label ?? modelId ?? '';
    // Per-model safety & license classification from HQ (models.<id>.uncensored / nonCommercial).
    const declaredUncensored = typeof modelEntry?.uncensored === 'boolean' ? modelEntry.uncensored : null;
    const declaredNonCommercial = modelEntry?.nonCommercial === true;
    if (!knownHarnesses.has(harnessId) || typeof modelId !== 'string' || !Array.isArray(row.profiles)
      || !Array.isArray(surfaces) || !surfaces.some((surface) => surface === 'session' || surface === 'chat')) continue;
    const choices = [];
    const efforts = new Set();
    for (const id of row.profiles) {
      const profile = table.profiles?.[id];
      if (profile?.model !== model || Object.hasOwn(table.aliases ?? {}, id) || typeof profile.effort !== 'string') continue;
      const { harness: provider, effort } = profile;
      if (table.dispatch?.effortRules?.maxForbidden === true && effort === 'max') continue;
      if (provider === 'pi' && (modelId !== 'gpt-6.3-astra' || !['low', 'medium', 'high', 'xhigh'].includes(effort)
        || !table.models[model].effortPolicy?.allowed?.includes(effort) || profile.pool !== 'chatgpt-sub'
        || id !== `pi-${modelId}-${effort}`)) continue;
      const pool = table.pools?.[profile.pool];
      // Owner 2026-12-21: paid OpenAI API (gpt-6.3-astra-api-high / pi-openai-api) must not appear as an active choice.
      if (RETIRED_PROVIDERS.has(provider) || disabledHarnesses.has(provider)
        || provider === 'pi-openai-api'
        || isRetiredLocalOrFree(provider, modelId)
        || pool?.group === 'ended'
        || ['retired', 'stopped', 'on_hold'].includes(pool?.status)) continue;
      const first = choices[0];
      if (typeof provider !== 'string' || (first && first.provider !== provider) || efforts.has(effort)) continue;
      const wire = wireModel(provider, modelId);
      // Paid/API and Colab routes remain manual opt-in; Antigravity 3p seats require a matching active or manual HQ entrance.
      const metered = MANUAL_API_ROUTES.has(provider) || provider === 'pi-opengateway' || provider === 'pi-deepinfra' || provider === 'pi-fireworks' || provider === 'devin-cloud';
      const manualOptIn = MANUAL_OPT_IN_ROUTES.has(provider);
      const uncensored = declaredUncensored !== null
        ? declaredUncensored
        : (UNCENSORED_ROUTES.has(provider) || /abliterated|uncensored/i.test(modelId) || /abliterated|uncensored/i.test(modelLabel));
      const agy3p = provider === 'antigravity' && !model.startsWith('gemini-');
      const isOrchestrator = ORCHESTRATOR_MODELS.has(model) || ORCHESTRATOR_MODELS.has(modelId);
      if (isOrchestrator && provider !== 'antigravity') continue;
      if ((metered || manualOptIn) && !(profile.manual === true && entranceExists(table, profile, ['manual']))) continue;
      if (agy3p && !entranceExists(table, profile, profile.manual === true ? ['manual', 'active'] : ['active'])) continue;
      const billing = billingLabel(provider, model, { mandatoryPiGoogle });
      const nonConfidential = NON_CONFIDENTIAL_ROUTES.has(provider) && !(mandatoryPiGoogle && provider === 'pi-google');
      choices.push(withAvailability({ id, label: pickerDisplayLabel(provider, modelId, table.models[model].label ?? modelId), provider,
        model: wire, effort, fast: fastSupported(provider, modelId),
        ...(supportsPersistent(provider, wire) ? { persistent: true } : {}),
        ...(billing ? { billing } : {}),
        ...(uncensored ? { uncensored: true } : declaredUncensored === false ? { uncensored: false } : {}),
        ...(declaredNonCommercial ? { nonCommercial: true } : {}),
        ...(nonConfidential ? { nonConfidential: true } : (mandatoryPiGoogle && provider === 'pi-google') ? { nonConfidential: false } : {}),
        ...(provider === 'pi' ? { onHold: false } : {}),
        // Picker permission is about roots, not automatic attached-worker admission.
        ...(metered ? { manual: true, metered: true } : (agy3p || provider === 'dsh' || manualOptIn || profile.manual === true || isOrchestrator) ? { manual: true, metered: false } : {}) },
      availability?.(provider) ?? null));
      efforts.add(effort);
    }
    if (!efforts.has(defaultEffort)) continue;
    const first = choices[0];
    // Worker-only providers (e.g. opencode-free, pi-openrouter) must never leak into Session/Chat pickers
    // even if a malformed picker.models row names them; they are exposed solely in `catalog.entries` as worker-only.
    if (WORKER_ONLY_PROVIDERS.has(first.provider)) continue;
    const isOrchestratorRow = ORCHESTRATOR_MODELS.has(model) || ORCHESTRATOR_MODELS.has(modelId);
    if (surfaces.includes('session')) {
      for (const choice of choices) profiles.set(choice.id, choice);
      validDefault ||= !isOrchestratorRow && choices.some(({ id, effort, provider }) => id === defaultProfile && effort === defaultEffort
        && table.profiles[id].manual !== true && !NON_DEFAULT_PROVIDERS.has(provider));
    }
    const effectiveHarnessId = pickerHarness(first, harnessId);
    const allManual = choices.every((choice) => choice.manual === true);
    const anyMetered = choices.some((choice) => choice.metered === true);
    const anyUncensored = choices.some((choice) => choice.uncensored === true);
    const anyNonCommercial = choices.some((choice) => choice.nonCommercial === true);
    const anyNonConfidential = choices.some((choice) => choice.nonConfidential === true);
    models.push({ harnessId: effectiveHarnessId, provider: first.provider, model: first.model, label: first.label,
      ...('harness' in first ? { harness: first.harness } : {}),
      ...(first.billing ? { billing: first.billing } : {}),
      ...(first.available === false ? { available: false, unavailableReason: first.unavailableReason } : {}),
      ...('fastHarness' in first ? { fastHarness: first.fastHarness } : {}),
      ...(anyUncensored ? { uncensored: true } : declaredUncensored === false ? { uncensored: false } : {}),
      ...(anyNonCommercial ? { nonCommercial: true } : {}),
      ...(anyNonConfidential ? { nonConfidential: true } : (mandatoryPiGoogle && first.provider === 'pi-google') ? { nonConfidential: false } : {}),
      ...(first.provider === 'pi' ? { onHold: false } : {}),
      ...(anyMetered ? { metered: true, manual: true } : allManual ? { manual: true } : {}),
      efforts: [...efforts], defaultEffort, profiles: choices.map((choice) => choice.id), surfaces });
    const { provider } = first;
    // Owner 2026-12-04, 2026-12-07, 2026-12-15 & 2026-12-20: every active Work Session model tagged for Chat
    // is also selectable in Staff Chat on its Hermes provider. Pi routes map through laa-pi (with explicit
    // `<route>/<model>` IDs for API routes so subscription and API twins never collide), except uncensored
    // routes (Refuseless DS1214 Abliterated and Colab uncensored models), which stay strictly isolated to
    // Monet(無検閲) and never leak onto ordinary Staff Chat / laa-pi.
    if (!chatHarness || !surfaces.includes('chat') || isOrchestratorRow) continue;
    const chatProviders = [];
    if ((provider === 'pi-refuseless' || provider === 'pi-colab-llm') && anyUncensored) {
      chatProviders.push('laa-monet-uncensored');
    } else {
      const mappedProvider = table.employees?.providers?.[provider] ?? (provider === 'dsh' ? 'laa-dsh' : null);
      if (typeof mappedProvider === 'string' && mappedProvider) chatProviders.push(mappedProvider);
    }
    const rawChatEfforts = Array.isArray(row.chatEfforts) && row.chatEfforts.length
      ? dedupeEfforts(row.chatEfforts)
      : [...efforts];
    const chatEfforts = (table.dispatch?.effortRules?.maxForbidden === true || provider !== 'dots')
      ? rawChatEfforts.filter((effort) => effort.toLowerCase() !== 'max')
      : rawChatEfforts;
    for (const chatProvider of chatProviders) {
      const chatModel = chatProvider === 'laa-pi' && (provider === 'pi-openai-api' || provider === 'pi-gemini-api' || provider === 'pi-claude-api')
        ? `${provider}/${modelId}`
        : modelId;
      const key = JSON.stringify([chatProvider, chatModel]);
      const candidate = { harnessId: chatHarness.id,
        provider, model: first.model, chatProvider, chatModel, label: pickerDisplayLabel(provider, modelId, table.models[model].label ?? modelId),
        efforts: chatEfforts, defaultEffort,
        ...(first.billing ? { billing: first.billing } : {}),
        ...(anyUncensored ? { uncensored: true } : declaredUncensored === false ? { uncensored: false } : {}),
        ...(anyNonCommercial ? { nonCommercial: true } : {}),
        ...(anyNonConfidential ? { nonConfidential: true } : (mandatoryPiGoogle && provider === 'pi-google') ? { nonConfidential: false } : {}),
        ...(first.provider === 'pi' ? { onHold: false } : {}),
        ...(anyMetered ? { metered: true, manual: true } : allManual ? { manual: true } : {}) };
      const existing = chatModels.get(key);
      // An active non-metered subscription route (e.g. pi-google) always supersedes a metered/API collision.
      const beatsExisting = !existing
        || (existing.metered === true && candidate.metered !== true)
        || (existing.metered === candidate.metered && existing.manual === true && candidate.manual !== true)
        || (existing.provider === 'pi-gemini-api' && candidate.provider === 'pi-google');
      if (beatsExisting) {
        chatModels.set(key, candidate);
      }
    }
  }
  // Presets are Session-only. Never expose a stale parent binding from an older registry.
  const maxForbidden = table.dispatch?.effortRules?.maxForbidden === true;
  const presetModels = [];
  for (const preset of Array.isArray(table.orchestratorPresets) ? table.orchestratorPresets : []) {
    if (!validParentPreset(preset) || typeof preset.label !== 'string'
      || typeof preset.parentProfile !== 'string' || !knownHarnesses.has(preset.harnessId)) continue;
    const parentProf = table.profiles?.[preset.parentProfile];
    const parentModel = parentProf ? table.models?.[parentProf.model] : null;
    const pool = parentProf ? table.pools?.[parentProf.pool] : null;
    if (!parentProf || !parentModel || typeof parentModel.modelId !== 'string' || typeof parentProf.effort !== 'string') continue;
    if (maxForbidden && parentProf.effort === 'max') continue;
    const provider = parentProf.harness;
    if (RETIRED_PROVIDERS.has(provider) || disabledHarnesses.has(provider)
      || isRetiredLocalOrFree(provider, parentModel.modelId)
      || pool?.group === 'ended' || ['retired', 'stopped', 'on_hold'].includes(pool?.status)) continue;
    if (WORKER_ONLY_PROVIDERS.has(provider)) continue;
    const wire = `preset:${preset.id.replace(/^preset-/, '')}`;
    const uncensored = preset.uncensored === true;
    const nonConfidential = preset.nonConfidential === true || NON_CONFIDENTIAL_ROUTES.has(provider);
    const manual = preset.manual === true || parentProf.manual === true;
    const effortMapEntries = (preset.effortProfiles && typeof preset.effortProfiles === 'object' && !Array.isArray(preset.effortProfiles))
      ? Object.entries(preset.effortProfiles).filter(([effKey, pid]) => {
        if (pid !== preset.parentProfile || (maxForbidden && effKey === 'max')) return false;
        const ep = table.profiles?.[pid];
        return ep && ep.harness === provider && ep.pool === parentProf.pool && ep.effort === effKey;
      })
      : [[parentProf.effort, preset.parentProfile]];
    if (effortMapEntries.length === 0) continue;
    const presetChoiceIds = [];
    const presetEfforts = [];
    let primaryChoice = null;
    for (const [effKey, effParentId] of effortMapEntries) {
      const effProf = table.profiles[effParentId];
      const effModel = table.models?.[effProf.model] ?? parentModel;
      const choiceId = effParentId === preset.parentProfile ? preset.id : `${preset.id}-${effKey}`;
      const choice = withAvailability({
        id: choiceId,
        label: preset.label,
        provider,
        model: wire,
        effort: effProf.effort,
        fast: false,
        preset: true,
        presetId: preset.id,
        presetParentProfile: effParentId,
        presetParentModel: effModel.modelId,
        ...(uncensored ? { uncensored: true } : { uncensored: false }),
        ...(nonConfidential ? { nonConfidential: true } : {}),
        ...(manual ? { manual: true, metered: false } : {}),
      }, availability?.(provider) ?? null);
      if (!profiles.has(effParentId)) {
        profiles.set(effParentId, withAvailability({
          id: effParentId, provider, model: wireModel(provider, effModel.modelId),
          label: effModel.label ?? effModel.modelId, effort: effProf.effort, fast: false,
          ...(effProf.manual === true ? { manual: true, metered: false } : {}),
        }, availability?.(provider) ?? null));
      }
      profiles.set(choice.id, choice);
      presetChoiceIds.push(choice.id);
      presetEfforts.push(effProf.effort);
      if (effParentId === preset.parentProfile || !primaryChoice) primaryChoice = choice;
    }
    // Keep designProfile (e.g. opus-56-xhigh) resolvable for Session launch/switch without widening Chat.
    for (const extraPid of [preset.designProfile, ...(Array.isArray(preset.alternateParentProfiles) ? preset.alternateParentProfiles : [])]) {
      if (typeof extraPid !== 'string' || !extraPid || profiles.has(extraPid)) continue;
      const extraProf = table.profiles?.[extraPid];
      const extraModel = extraProf ? table.models?.[extraProf.model] : null;
      if (!extraProf || !extraModel || (maxForbidden && extraProf.effort === 'max')) continue;
      if (extraProf.harness !== provider || extraProf.pool !== parentProf.pool) continue;
      profiles.set(extraPid, withAvailability({
        id: extraPid, provider, model: wireModel(provider, extraModel.modelId),
        label: extraModel.label ?? extraModel.modelId, effort: extraProf.effort, fast: false,
        ...(extraProf.manual === true ? { manual: true, metered: false } : {}),
      }, availability?.(provider) ?? null));
    }
    presetModels.push({
      harnessId: pickerHarness(primaryChoice, preset.harnessId),
      ...(primaryChoice.harness ? { harness: primaryChoice.harness } : {}),
      provider,
      model: wire,
      label: preset.label,
      preset: true,
      presetId: preset.id,
      presetParentProfile: preset.parentProfile,
      presetParentModel: parentModel.modelId,
      ...(primaryChoice.available === false ? { available: false, unavailableReason: primaryChoice.unavailableReason } : {}),
      ...(uncensored ? { uncensored: true } : { uncensored: false }),
      ...(nonConfidential ? { nonConfidential: true } : {}),
      ...(manual ? { manual: true } : {}),
      efforts: dedupeEfforts(presetEfforts),
      defaultEffort: parentProf.effort,
      profiles: presetChoiceIds,
      surfaces: ['session'],
    });
  }
  const allModels = [...presetModels.filter((row) => row.harnessId === 'antigravity'), ...models, ...presetModels.filter((row) => row.harnessId !== 'antigravity')];
  // The design child used to be discovered via a parent preset. Keep it
  // resolvable for attached children after that preset disappears from HQ.
  const design = table.profiles?.['opus-56-xhigh'];
  const opus = profiles.get('opus-xhigh');
  if (opus?.provider === 'claude' && design?.harness === 'claude' && design.effort === 'xhigh'
    && design.pool === 'claude-ultra' && !design.manual && table.models?.[design.model]?.modelId === opus.model) {
    profiles.set('opus-56-xhigh', { ...opus, id: 'opus-56-xhigh' });
  }
  const published = validDefault ? [...profiles.values()] : [];
  const usedHarnesses = new Set(allModels.flatMap((row) => [row.harnessId, row.fastHarness]));
  // Models and switchProfiles also supply running-session efforts and Chat. Narrow only launch choices.
  const now = Date.now();
  const parents = parentChoices(published, { registry: table, now });
  const preferred = astraParentWindow(table, now)?.parentDefault ?? 'neon-high';
  const effectiveDefault = parents.find(p => p.id === preferred && p.available !== false)?.id ?? null;
  // Visibility is not admission. Exclude switch-only aliases and never mutate the
  // provider state used by existing sessions, Chat or attached workers.
  const visible = new Set(allModels.filter(m => m.surfaces.includes('session')).flatMap(m => m.profiles));
  const admitted = new Set(parents.map(p => p.id));
  const removed = new Set(['opencode', 'pi-opencode', 'pi-opencode-go', 'opencode-go', 'pi-deepinfra', 'pi-fireworks']);
  const pickerProfiles = published.filter(p => visible.has(p.id) && !removed.has(p.provider)).map(p => admitted.has(p.id) ? p : {
    ...p, available: false, unavailableReason: p.unavailableReason ?? '新規Workの親には使用できません',
    usageNote: p.usageNote ?? '新規Workの親には使用できません',
  });
  const result = { profiles: parents, pickerProfiles, switchProfiles: published,
    defaultProfile: effectiveDefault, defaultMode: 'bypass',
    harnesses: validDefault ? harnesses.filter((row) => usedHarnesses.has(row.id)) : [], models: validDefault ? allModels : [],
    chat: { harnesses: validDefault && chatModels.size ? [chatHarness] : [], models: validDefault ? [...chatModels.values()] : [] } };
  result.catalog = buildCanonicalCatalog(table, result, { disabledHarnesses });
  return result;
}

export function sessionOptionsFrom(table, availability = null) {
  if (Object.hasOwn(table ?? {}, 'picker')) return pickerOptions(table, availability);
  const claudeMax = claudeMaxEnabled(table);
  const disabledHarnesses = disabledClaudeHarnesses(table);
  const aliases = table?.aliases ?? {};
  const manualProfiles = new Set(table?.dispatch?.manual_profiles ?? []);
  const paidRoute = (profile) => Object.hasOwn(PAID_ROUTES, profile.harness);
  const choices = Object.entries(table?.profiles ?? {})
    .filter(([id, profile]) => profile && !Object.hasOwn(aliases, id)
      && !RETIRED_PROVIDERS.has(profile.harness)
      && profile.harness !== 'pi-openai-api'
      && !disabledHarnesses.has(profile.harness)
      && !['retired', 'stopped', 'on_hold'].includes(table?.pools?.[profile.pool]?.status)
      && !(table?.dispatch?.effortRules?.maxForbidden === true && profile.effort === 'max')
      && (profile.manual !== true || (!paidRoute(profile) && manualProfiles.has(id)) || entranceExists(table, profile, ['manual'])))
    .filter(([, profile]) => WORK_HARNESSES.includes(profile.harness) &&
      (!paidRoute(profile) || profile.manual === true) && typeof profile.effort === 'string');
  const automaticIds = choices.filter(([, profile]) => profile.manual !== true).map(([id]) => id);
  // Existing clients fall back to the first item when defaultProfile is null.
  // Fail closed if HQ has no automatic choice, rather than selecting a manual one.
  const profiles = (automaticIds.length ? choices : [])
    .map(([id, profile]) => {
      const model = table.models?.[profile.model] ?? {};
      return withAvailability({
        id,
        label: (model.label ?? profile.model) + (PAID_ROUTES[profile.harness]?.suffix ?? ''),
        provider: profile.harness,
        model: wireModel(profile.harness, model.modelId ?? profile.model),
        effort: profile.effort,
        fast: fastSupported(profile.harness, model.modelId),
        ...(supportsPersistent(profile.harness, model.modelId) ? { persistent: true } : {}),
        ...(paidRoute(profile) ? { metered: true } : {}),
      }, availability?.(profile.harness) ?? null);
    });
  const parentDefaults = table?.dispatch?.parentDefaults ?? {};
  const registryDefault = [
    parentDefaults.antigravity,
    parentDefaults.hermes,
    ...(claudeMax ? [parentDefaults.claude] : []),
  ].find((id) => typeof id === 'string' && automaticIds.includes(id));
  return {
    profiles,
    switchProfiles: entranceProfiles(table, profiles),
    defaultProfile: registryDefault ?? (automaticIds[0] ?? null),
    defaultMode: 'bypass',
  };
}

// `availability` is the engine's provider states (sharedProviderAvailability) or null.
export function sessionOptionsReader({ file = resolveModelsFile(), availability = null, requirePicker = false } = {}) {
  const readTable = () => {
    let table;
    try {
      table = JSON.parse(readFileSync(file, 'utf8'));
    } catch {
      throw new BridgeError(503, 'options_unavailable', 'the model table cannot be read', { retryable: true });
    }
    if (requirePicker && !Object.hasOwn(table ?? {}, 'picker')) {
      throw new BridgeError(503, 'options_unavailable', 'the HQ model picker is missing', { retryable: true });
    }
    return table;
  };
  const readOptions = () => {
    const options = sessionOptionsFrom(readTable(), availability ? (provider) => availability.get(provider) : null);
    if (options.profiles.length === 0 && !options.switchProfiles?.length) {
      throw new BridgeError(503, 'options_unavailable', 'the model table lists no usable profile', { retryable: true });
    }
    return options;
  };
  // Only callers that have verified a stored choice can resolve a hidden profile.
  readOptions.retainedProfile = (id, { savedPin = false, sameProfileResume = false } = {}) => {
    if (!savedPin && !sameProfileResume) return null;
    const table = readTable();
    const profile = table?.profiles?.[id];
    const disabledHarnesses = disabledClaudeHarnesses(table);
    if (!table?.picker || !profile || Object.hasOwn(table.aliases ?? {}, id)) return null;
    if (table.dispatch?.effortRules?.maxForbidden === true && profile.effort === 'max') return null;
    const pool = table.pools?.[profile.pool];
    const model = table.models?.[profile.model];
    if (RETIRED_PROVIDERS.has(profile.harness)
      || disabledHarnesses.has(profile.harness)
      || pool?.group === 'ended'
      || ['retired', 'stopped'].includes(pool?.status)
      || model?.status === 'retired'
      || isRetiredLocalOrFree(profile.harness, model?.modelId)
      || !SUBSCRIPTION_PROVIDERS.has(profile.harness) || typeof profile.effort !== 'string') return null;
    if (!savedPin && (profile.manual === true || (table.dispatch?.manual_profiles ?? []).includes(id))) return null;
    if (typeof model?.modelId !== 'string') return null;
    return withAvailability({ id, provider: profile.harness, model: wireModel(profile.harness, model.modelId),
      effort: profile.effort }, availability?.get(profile.harness) ?? null);
  };
  readOptions.claudeMax = () => {
    try { return claudeMaxEnabled(readTable()); } catch { return true; }
  };
  readOptions.registry = () => {
    try { return readTable(); } catch { return null; }
  };
  return readOptions;
}
