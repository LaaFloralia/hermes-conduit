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
import { geminiApiOverrideActive } from './gemini-api-override.mjs';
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
  'claude-api', 'pi-openai-api'];
// Metered API routes: offered only by hand, with the route in the label, and marked `metered`
// so a client can say so without keeping its own list.
const PAID_ROUTES = { 'hermes-claude-api': { prefix: 'anthropic:', suffix: '（API）' },
  'hermes-openai-api': { prefix: 'openai-api:', suffix: '（API）' },
  'claude-api': { prefix: '', suffix: '（API）' }, 'pi-openai-api': { prefix: '', suffix: '（API）' },
  'pi-gemini-api': { prefix: '', suffix: '（API）' }, 'pi-claude-api': { prefix: '', suffix: '（API）' } };
const MANUAL_API_ROUTES = new Set(['pi-gemini-api', 'pi-claude-api', 'claude-api', 'pi-openai-api', 'hermes-claude-api', 'hermes-openai-api']);
const MANUAL_OPT_IN_ROUTES = new Set(['pi-opencode-go', 'pi-opencode-free', 'opencode-free', 'pi-colab-llm', 'pi-refuseless', 'pi-google', 'pi-deepinfra']);
const UNCENSORED_ROUTES = new Set();
const NON_CONFIDENTIAL_ROUTES = new Set(['dsh', 'pi-opencode-go', 'pi-opencode-free', 'opencode-free', 'opencode-go', 'pi-colab-llm', 'pi-refuseless', 'pi-google']);
const NON_DEFAULT_PROVIDERS = new Set([...RETIRED_PROVIDERS, ...MANUAL_API_ROUTES, ...MANUAL_OPT_IN_ROUTES, 'pi', 'dsh']);
const ORCHESTRATOR_MODELS = new Set(['gemini-pro-orchestrator-neon']);
// The model id a Work entrance and the launch body carry for a profile.
const DSH_ROUTES = { dsh: 'opencode-go' };
const SUBSCRIPTION_PROVIDERS = new Set(['claude', 'pi', 'codex', 'antigravity', 'dsh']);
function billingLabel(provider, model, { mandatoryPiGoogle = false } = {}) {
  switch (provider) {
    case 'claude': return 'Claude 定額';
    case 'pi': return 'ChatGPT Pro 定額 · Pi';
    case 'antigravity': return ['claude-opus-5-5', 'claude-sonnet-5-5', 'gpt-oss-120b'].includes(model)
      ? 'Pro優先 → Ultra · Claude & GPT別枠'
      : ORCHESTRATOR_MODELS.has(model)
        ? 'Pro優先 → Ultra · 手動専用（内蔵Orchestrator）'
        : 'Pro優先 → Ultra · 開始時固定';
    case 'pi-google': return mandatoryPiGoogle
      ? 'Google AI Ultra · Pi（最優先・Ultra1→Ultra2自動ローテ・枯渇時Antigravityへ）'
      : 'Google AI Ultra · Pi（非機密専用・学習対象規約・7日再認証）';
    case 'pi-gemini-api': return 'Gemini API（月上限解除・自動チャージOFF）';
    case 'pi-claude-api': return 'Claude APIクレジット（12-13期限）';
    case 'dsh': return 'OpenCode Go 定額 · DSH Worker';
    case 'pi-opencode-go': return 'OpenCode Go 定額 · Pi（手動・非機密専用）';
    case 'pi-deepinfra': return 'DeepInfra 前払いクレジット（Workspace直結 ZDR）';
    // OpenCode Free ($0 official CLI/ACP, DS1214 Free, 2026-12-16).
    case 'opencode-free': return 'OpenCode Free $0 · 公式CLI（非機密専用）';
    // Retired Muse Ember 1.1 Free on Pi (ended 2026-12-15 UTC).
    case 'pi-opencode-free': return 'OpenCode Free（2026-12-15終了・退役）';
    case 'pi-colab-llm':
      if (model === 'colab-qwen4-35b-a3b-ja-fixed' || model === 'laa-colab-open-llm-qwen4-ja') {
        return 'Colab A100/L4 · Pi（非商用専用 CC-BY-NC-4.0・非機密専用・無検閲）';
      }
      if (model === 'colab-qwen4-35b-a3b-abliterated' || model === 'colab-qwen4-35b-a3b' || model === 'laa-colab-open-llm-qwen4-huihui' || model === 'laa-colab-open-llm-qwen4') {
        return 'Colab A100/L4 · Pi（Apache-2.0・公開データ専用・無検閲）';
      }
      if (model === 'colab-qwen4-35b-a3b-std' || model === 'laa-colab-open-llm-qwen4-std') {
        return 'Colab A100/L4 · Pi（Apache-2.0・公開データ専用・通常）';
      }
      return 'Colab L4 · Pi（Apache-2.0・公開データ専用・無検閲）';
    // Refuseless API restored on 2026-12-15 (owner policy): DS1214 Abliterated only, manual, gate:false.
    case 'pi-refuseless': return 'Refuseless API 従量 · Pi（無検閲・非機密専用）';
    case 'devin': return model === 'swe-2.1' ? 'Devin Pro（12-08まで無料）' : model === 'swe-2' ? 'Devin Pro（12-08終了）' : 'Devin Pro（従量枠）';
    default: return null;
  }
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

// Mirrors the wrapper's fast mapping: Claude Opus, Codex, and ChatGPT Pro GPT on Pi have a fast tier.
export function fastSupported(harness, modelId) {
  return (harness === 'claude' && typeof modelId === 'string' && modelId.startsWith('claude-opus'))
    || harness === 'codex'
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
      (route.thinking === profile.effort || (['dsh-refuseless', 'pi-refuseless', 'pi-opencode-go', 'pi-opencode-free', 'opencode-free', 'pi-colab-llm', 'pi-google', 'pi-gemini-api', 'pi-claude-api', 'pi-deepinfra', 'antigravity'].includes(profile.harness) && route.thinking == null));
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
      if (provider === 'pi' && (modelId !== 'gpt-6.3-astra' || !['low', 'medium', 'high', 'xhigh', 'max'].includes(effort)
        || !table.models[model].effortPolicy?.allowed?.includes(effort) || profile.pool !== 'chatgpt-sub'
        || id !== `pi-${modelId}-${effort}`)) continue;
      const pool = table.pools?.[profile.pool];
      if (RETIRED_PROVIDERS.has(provider) || disabledHarnesses.has(provider)
        || isRetiredLocalOrFree(provider, modelId)
        || pool?.group === 'ended'
        || ['retired', 'stopped'].includes(pool?.status)) continue;
      const first = choices[0];
      if (typeof provider !== 'string' || (first && first.provider !== provider) || efforts.has(effort)) continue;
      const wire = wireModel(provider, modelId);
      // Paid/API and Colab routes remain manual opt-in; Antigravity 3p seats require a matching active or manual HQ entrance.
      const metered = MANUAL_API_ROUTES.has(provider) || provider === 'pi-deepinfra';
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
      const onHold = table.pools?.[profile.pool]?.status === 'on_hold';
      choices.push(withAvailability({ id, label: table.models[model].label ?? modelId, provider,
        model: wire, effort, fast: fastSupported(provider, modelId),
        ...(supportsPersistent(provider, wire) ? { persistent: true } : {}),
        ...(billing ? { billing } : {}),
        ...(uncensored ? { uncensored: true } : declaredUncensored === false ? { uncensored: false } : {}),
        ...(declaredNonCommercial ? { nonCommercial: true } : {}),
        ...(nonConfidential ? { nonConfidential: true } : (mandatoryPiGoogle && provider === 'pi-google') ? { nonConfidential: false } : {}),
        ...(onHold ? { onHold: true } : provider === 'pi' ? { onHold: false } : {}),
        ...(metered ? { manual: true, metered: true } : (provider === 'dsh' || manualOptIn || profile.manual === true || isOrchestrator) ? { manual: true, metered: false } : {}) },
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
    const effectiveHarnessId = first.harness && first.harness !== first.provider && knownHarnesses.has(first.harness)
      ? first.harness : harnessId;
    const allManual = choices.every((choice) => choice.manual === true);
    const anyMetered = choices.some((choice) => choice.metered === true);
    const anyUncensored = choices.some((choice) => choice.uncensored === true);
    const anyNonCommercial = choices.some((choice) => choice.nonCommercial === true);
    const anyNonConfidential = choices.some((choice) => choice.nonConfidential === true);
    const anyOnHold = choices.some((choice) => choice.onHold === true);
    models.push({ harnessId: effectiveHarnessId, provider: first.provider, model: first.model, label: first.label,
      ...('harness' in first ? { harness: first.harness } : {}),
      ...(first.billing ? { billing: first.billing } : {}),
      ...(first.available === false ? { available: false, unavailableReason: first.unavailableReason } : {}),
      ...('fastHarness' in first ? { fastHarness: first.fastHarness } : {}),
      ...(anyUncensored ? { uncensored: true } : declaredUncensored === false ? { uncensored: false } : {}),
      ...(anyNonCommercial ? { nonCommercial: true } : {}),
      ...(anyNonConfidential ? { nonConfidential: true } : (mandatoryPiGoogle && first.provider === 'pi-google') ? { nonConfidential: false } : {}),
      ...(anyOnHold ? { onHold: true } : first.provider === 'pi' ? { onHold: false } : {}),
      ...(anyMetered ? { metered: true, manual: true } : allManual ? { manual: true } : {}),
      efforts: [...efforts], defaultEffort, profiles: choices.map((choice) => choice.id), surfaces });
    const { provider } = first;
    // Owner 2026-12-04, 2026-12-07 & 2026-12-15: every active Work Session model tagged for Chat
    // is also selectable in Staff Chat on its Hermes provider. Pi routes map through laa-pi, except
    // uncensored routes (Refuseless DS1214 Abliterated and Colab uncensored models), which stay
    // strictly isolated to Monet(無検閲) and never leak onto ordinary Staff Chat / laa-pi.
    if (!chatHarness || !surfaces.includes('chat') || isOrchestratorRow) continue;
    const chatProviders = [];
    if ((provider === 'pi-refuseless' || provider === 'pi-colab-llm') && anyUncensored) {
      chatProviders.push('laa-monet-uncensored');
    } else {
      const mappedProvider = table.employees?.providers?.[provider] ?? (provider === 'dsh' ? 'laa-dsh' : null);
      if (typeof mappedProvider === 'string' && mappedProvider) chatProviders.push(mappedProvider);
    }
    const chatEfforts = Array.isArray(row.chatEfforts) && row.chatEfforts.length
      ? dedupeEfforts(row.chatEfforts)
      : [...efforts];
    for (const chatProvider of chatProviders) {
      const key = JSON.stringify([chatProvider, modelId]);
      const candidate = { harnessId: chatHarness.id,
        provider, model: first.model, chatProvider, chatModel: modelId, label: table.models[model].label ?? modelId,
        efforts: chatEfforts, defaultEffort,
        ...(first.billing ? { billing: first.billing } : {}),
        ...(anyUncensored ? { uncensored: true } : declaredUncensored === false ? { uncensored: false } : {}),
        ...(anyNonCommercial ? { nonCommercial: true } : {}),
        ...(anyNonConfidential ? { nonConfidential: true } : (mandatoryPiGoogle && provider === 'pi-google') ? { nonConfidential: false } : {}),
        ...(anyOnHold ? { onHold: true } : first.provider === 'pi' ? { onHold: false } : {}),
        ...(anyMetered ? { metered: true, manual: true } : allManual ? { manual: true } : {}) };
      const existing = chatModels.get(key);
      // An active non-metered subscription route (e.g. pi-google) always supersedes a metered/API collision (e.g. pi-gemini-api).
      const beatsExisting = !existing
        || (existing.metered === true && candidate.metered !== true)
        || (existing.metered === candidate.metered && existing.manual === true && candidate.manual !== true)
        || (existing.provider === 'pi-gemini-api' && candidate.provider === 'pi-google');
      if (beatsExisting) {
        chatModels.set(key, candidate);
      }
    }
  }
  const published = validDefault ? [...profiles.values()] : [];
  const usedHarnesses = new Set(models.flatMap((row) => [row.harnessId, row.fastHarness]));
  const apiOverride = geminiApiOverrideActive();
  const workspace = profiles.get('pi-deepinfra-deepseek-flash-high');
  const workspaceDefault = table.pools?.['deepinfra-credit']?.privateDataByHarness?.['pi-deepinfra'] === true
    && workspace?.provider === 'pi-deepinfra' && workspace.model === 'deepseek-ai/DeepSeek-V4.1-Flash-1214'
    && workspace.effort === 'high';
  const effectiveDefault = validDefault && workspaceDefault ? workspace.id : validDefault
    ? (apiOverride && profiles.has('pi-api-neon-high') && profiles.get('pi-api-neon-high')?.available !== false
      ? 'pi-api-neon-high'
      : (mandatoryPiGoogle && profiles.has('pi-neon-high') && profiles.get('pi-neon-high')?.available !== false
        ? 'pi-neon-high'
        : defaultProfile))
    : null;
  const result = { profiles: published, switchProfiles: published,
    defaultProfile: effectiveDefault, defaultMode: 'bypass',
    harnesses: validDefault ? harnesses.filter((row) => usedHarnesses.has(row.id)) : [], models: validDefault ? models : [],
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
      && !disabledHarnesses.has(profile.harness)
      && !['retired', 'stopped'].includes(table?.pools?.[profile.pool]?.status)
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
    if (options.profiles.length === 0) {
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
