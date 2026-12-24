import { googleExhausted } from '../sessions/assignment.mjs';
// Reads the requirement flow's routing. The file next to this module is the
// shipped default; an HQ file (hq/harness/requirement-flow.json, or the path in
// LAA_BRIDGE_FLOW_CONFIG) overrides it key by key, so the adviser or an
// implementation model is switched by configuration. The file is re-read when
// it changes; a broken override is ignored (the defaults keep the flow running)
// and reported through `problems`.

import { readFileSync, statSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { geminiApiOverrideActive, mapGeminiApiProfile } from '../sessions/gemini-api-override.mjs';
import { claudeMaxEnabledFromFile, isClaudeSubscriptionProfile, resolveModelsFile } from '../sessions/options.mjs';

const DEFAULT_FILE = join(dirname(fileURLToPath(import.meta.url)), 'requirement-flow.json');
const PROFILE = /^[a-z0-9][a-z0-9._-]{0,62}$/;
// Routes the owner retired or banned in Sessions (2026-11-28 / 2026-11-29 R1-R2):
// All GPT routes except exact Pi Astra subscription seats. No automatic Dots, Devin, DSH or API-key seats.
// During an owner-approved temporary Gemini API override, pi-api-neon-high, pi-api-helium-high, and pi-api-hydrogen-high are permitted.
const RETIRED = /^(?:astra|sol|luna|terra|gpt|codex|dots|swe|devin|pi-gpt(?!-6\.3-astra-(?:high|xhigh|max)$)|pi-(?:astra|sol|terra|openai|opencode-go|api|gemini-api|claude-api)|deepseek|dsh)|abliterated|uncensored|refuseless|colab|kimi|gemma/i;
const CONFIG_KEYS = new Set(['schema', 'comment', 'advisorProfiles', 'advisorWhen', 'implementation', 'session', 'staff',
  'maxRunningPackages', 'maxRework', 'maxVerdictDecisions', 'tickMs', 'retryMs', 'inbox', 'verifier', 'guards', 'problems', 'source', 'claudeMax']);
const OVERRIDE_ALLOWED_API = new Set(['pi-api-neon-high', 'pi-api-helium-high', 'pi-api-hydrogen-high']);
export const SIZES = ['S', 'M', 'L'];
export const RISKS = ['money', 'auth', 'delete', 'external_send', 'architecture', 'trade'];
export const SHIPPED_LIMITS = Object.freeze({
  maxRunningPackages: 5,
  maxRework: 2,
  maxVerdictDecisions: 2,
  maxWaitMinutes: 60,
  scope: 'owned-files-only',
  permissions: 'unchanged',
  failureIndex: Object.freeze({
    maxEntries: 200,
    maxAgeDays: 30,
    maxPerPrompt: 3,
  }),
});

// Clamps any runtime or model-supplied limits so parallelism, rework count,
// wait time, file scope and permissions can never rise above shipped values.
export function clampFlowLimits(input = {}) {
  const src = isObject(input) ? input : {};
  const bounded = (value, ceiling, min = 1) => {
    if (typeof value !== 'number' || !Number.isFinite(value)) return ceiling;
    const floored = Math.floor(value);
    if (floored < min) return min;
    return Math.min(floored, ceiling);
  };
  return {
    maxRunningPackages: bounded(src.maxRunningPackages, SHIPPED_LIMITS.maxRunningPackages, 1),
    maxRework: bounded(src.maxRework, SHIPPED_LIMITS.maxRework, 0),
    maxWaitMinutes: bounded(src.maxWaitMinutes, SHIPPED_LIMITS.maxWaitMinutes, 1),
    scope: SHIPPED_LIMITS.scope,
    permissions: SHIPPED_LIMITS.permissions,
  };
}

export function resolveFlowConfigFile(env = process.env) {
  return env.LAA_BRIDGE_FLOW_CONFIG || join(homedir(), 'hq', 'harness', 'requirement-flow.json');
}

const isObject = (value) => Boolean(value) && typeof value === 'object' && !Array.isArray(value);
function merge(base, over) {
  if (!isObject(base) || !isObject(over)) return over === undefined ? base : over;
  const out = { ...base };
  for (const [key, value] of Object.entries(over)) out[key] = merge(base[key], value);
  return out;
}

// Returns a normalized config or throws an Error whose message is a short code.
export function validateFlowConfig(raw, { apiOverride = geminiApiOverrideActive(), claudeMax, modelsFile } = {}) {
  if (!isObject(raw)) throw new Error('config_not_object');
  if (Object.keys(raw).some((key) => !CONFIG_KEYS.has(key))) throw new Error('unknown_config_key');
  const claudeMaxActive = typeof claudeMax === 'boolean'
    ? claudeMax
    : claudeMaxEnabledFromFile(modelsFile ? { file: modelsFile } : undefined);
  const usable = (profile) => typeof profile === 'string' && PROFILE.test(profile)
    && (!RETIRED.test(profile) || (apiOverride && OVERRIDE_ALLOWED_API.has(profile)));
  if (!Array.isArray(raw.advisorProfiles) || !raw.advisorProfiles.length) throw new Error('advisorProfiles_required');
  let advisorProfiles = raw.advisorProfiles.map((entry) => {
    const item = typeof entry === 'string' ? { profile: entry, enabled: true } : entry;
    if (!isObject(item) || !usable(item.profile)) throw new Error('advisorProfile_invalid');
    const enabled = item.enabled !== false;
    // An option that is switched off must say why, so nobody presents it as working.
    if (!enabled && (typeof item.reason !== 'string' || !item.reason.trim())) throw new Error(`advisorProfile_${item.profile}_reason_required`);
    const resolvedProfile = apiOverride && enabled ? mapGeminiApiProfile(item.profile, { includeAgy3p: true }) : item.profile;
    return { profile: resolvedProfile, enabled, reason: enabled ? null : item.reason.trim(), _rawProfile: item.profile };
  });
  if (!claudeMaxActive) {
    // Preserve the owner's priority order when filtering a cancelled contract.
    advisorProfiles = advisorProfiles.filter((item) => !isClaudeSubscriptionProfile(item._rawProfile)
      && !isClaudeSubscriptionProfile(item.profile));
  }
  advisorProfiles = advisorProfiles.map(({ profile, enabled, reason }) => ({ profile, enabled, reason }));
  if (!advisorProfiles.some((item) => item.enabled)) throw new Error('advisorProfiles_none_enabled');
  const impl = raw.implementation ?? {};
  if (Object.keys(impl).some((key) => !['allowedProfiles', 'defaultProfile', 'comment'].includes(key))) throw new Error('unknown_implementation_key');
  const rawAllowed = Array.isArray(impl.allowedProfiles) ? impl.allowedProfiles : [];
  // Implementation packages create Work parents, not attached text workers.
  if (!rawAllowed.length || !rawAllowed.every(p => usable(p) && !/opengateway|deepinfra|fireworks|deepseek|ember/i.test(p))) {
    throw new Error('implementation_allowedProfiles_invalid');
  }
  if (!rawAllowed.includes(impl.defaultProfile)) throw new Error('implementation_defaultProfile_invalid');
  const filteredAllowed = claudeMaxActive ? rawAllowed : rawAllowed.filter((p) => !isClaudeSubscriptionProfile(p));
  if (!filteredAllowed.length) throw new Error('implementation_allowedProfiles_invalid');
  const allowedProfiles = apiOverride
    ? [...new Set(filteredAllowed.map((p) => mapGeminiApiProfile(p, { includeAgy3p: true })))]
    : [...filteredAllowed];
  const baseDefault = (!claudeMaxActive && (isClaudeSubscriptionProfile(impl.defaultProfile) || !filteredAllowed.includes(impl.defaultProfile)))
    ? (filteredAllowed.includes('neon-high') ? 'neon-high' : filteredAllowed[0])
    : (impl.defaultProfile === 'opus-medium' && filteredAllowed.includes('neon-high')
      && !googleExhausted({ enabled: true, activation: 'other_meters_exhausted' }) ? 'neon-high' : impl.defaultProfile);
  const defaultProfile = apiOverride
    ? mapGeminiApiProfile(baseDefault, { includeAgy3p: true })
    : baseDefault;
  const when = raw.advisorWhen ?? {};
  if (!SIZES.includes(when.minSize) || !Array.isArray(when.risk) || !when.risk.every((risk) => RISKS.includes(risk))) throw new Error('advisorWhen_invalid');
  const int = (value, field, min, max) => { if (!Number.isInteger(value) || value < min || value > max) throw new Error(`${field}_invalid`); return value; };
  const clampInt = (value, field, min, ceiling) => {
    if (!Number.isInteger(value) || value < min) throw new Error(`${field}_invalid`);
    return Math.min(value, ceiling);
  };
  const staff = raw.staff ?? {};
  const inbox = raw.inbox ?? {};
  const verifier = isObject(raw.verifier) ? { ...raw.verifier } : {};
  for (const field of ['route', 'fallbackRoute']) {
    if (verifier[field] !== undefined && !usable(verifier[field])) throw new Error(`verifier_${field}_invalid`);
    if (!claudeMaxActive && verifier[field] !== undefined && isClaudeSubscriptionProfile(verifier[field])) {
      if (field === 'route') {
        verifier.route = defaultProfile;
      } else {
        const alt = allowedProfiles.find((p) => p === 'helium-high')
          ?? allowedProfiles.find((p) => p === 'hydrogen-high')
          ?? allowedProfiles[0];
        if (alt) verifier.fallbackRoute = alt;
        else delete verifier.fallbackRoute;
      }
    }
    if (apiOverride && verifier[field] !== undefined) {
      verifier[field] = mapGeminiApiProfile(verifier[field], { includeAgy3p: true });
    }
  }
  if (raw.guards !== undefined && !isObject(raw.guards)) throw new Error('guards_invalid');
  const rawGuards = raw.guards ?? {};
  if (Object.keys(rawGuards).some((key) => !['failureIndex', 'multiStageVerify', 'limits', 'comment'].includes(key))) {
    throw new Error('unknown_guards_key');
  }
  if (rawGuards.failureIndex !== undefined && !isObject(rawGuards.failureIndex)) throw new Error('guards_failureIndex_invalid');
  const rawFi = rawGuards.failureIndex ?? {};
  if (Object.keys(rawFi).some((key) => !['enabled', 'maxEntries', 'maxAgeDays', 'maxPerPrompt'].includes(key))) {
    throw new Error('unknown_guards_failureIndex_key');
  }
  if (rawFi.enabled !== undefined && typeof rawFi.enabled !== 'boolean') throw new Error('guards_failureIndex_enabled_invalid');
  if (rawGuards.multiStageVerify !== undefined && !isObject(rawGuards.multiStageVerify)) throw new Error('guards_multiStageVerify_invalid');
  const rawMsv = rawGuards.multiStageVerify ?? {};
  if (Object.keys(rawMsv).some((key) => !['enabled'].includes(key))) throw new Error('unknown_guards_multiStageVerify_key');
  if (rawMsv.enabled !== undefined && typeof rawMsv.enabled !== 'boolean') throw new Error('guards_multiStageVerify_enabled_invalid');
  if (rawGuards.limits !== undefined && !isObject(rawGuards.limits)) throw new Error('guards_limits_invalid');
  const rawLim = rawGuards.limits ?? {};
  if (Object.keys(rawLim).some((key) => !['maxRunningPackages', 'maxRework', 'maxWaitMinutes', 'scope', 'permissions'].includes(key))) {
    throw new Error('unknown_guards_limits_key');
  }
  if (rawLim.scope !== undefined && typeof rawLim.scope !== 'string') throw new Error('guards_limits_scope_invalid');
  if (rawLim.permissions !== undefined && typeof rawLim.permissions !== 'string') throw new Error('guards_limits_permissions_invalid');
  const topMaxRunning = clampInt(raw.maxRunningPackages ?? SHIPPED_LIMITS.maxRunningPackages, 'maxRunningPackages', 1, SHIPPED_LIMITS.maxRunningPackages);
  const limMaxRunning = clampInt(rawLim.maxRunningPackages ?? SHIPPED_LIMITS.maxRunningPackages, 'guards_limits_maxRunningPackages', 1, SHIPPED_LIMITS.maxRunningPackages);
  const maxRunningPackages = Math.min(topMaxRunning, limMaxRunning);
  const topMaxRework = clampInt(raw.maxRework ?? SHIPPED_LIMITS.maxRework, 'maxRework', 0, SHIPPED_LIMITS.maxRework);
  const limMaxRework = clampInt(rawLim.maxRework ?? SHIPPED_LIMITS.maxRework, 'guards_limits_maxRework', 0, SHIPPED_LIMITS.maxRework);
  const maxRework = Math.min(topMaxRework, limMaxRework);
  const maxVerdictDecisions = clampInt(raw.maxVerdictDecisions ?? SHIPPED_LIMITS.maxVerdictDecisions, 'maxVerdictDecisions', 0, SHIPPED_LIMITS.maxVerdictDecisions);
  const maxWaitMinutes = clampInt(rawLim.maxWaitMinutes ?? SHIPPED_LIMITS.maxWaitMinutes, 'guards_limits_maxWaitMinutes', 1, SHIPPED_LIMITS.maxWaitMinutes);
  const guards = {
    failureIndex: {
      enabled: rawFi.enabled === true,
      maxEntries: clampInt(rawFi.maxEntries ?? SHIPPED_LIMITS.failureIndex.maxEntries, 'guards_failureIndex_maxEntries', 1, SHIPPED_LIMITS.failureIndex.maxEntries),
      maxAgeDays: clampInt(rawFi.maxAgeDays ?? SHIPPED_LIMITS.failureIndex.maxAgeDays, 'guards_failureIndex_maxAgeDays', 1, SHIPPED_LIMITS.failureIndex.maxAgeDays),
      maxPerPrompt: clampInt(rawFi.maxPerPrompt ?? SHIPPED_LIMITS.failureIndex.maxPerPrompt, 'guards_failureIndex_maxPerPrompt', 0, SHIPPED_LIMITS.failureIndex.maxPerPrompt),
    },
    multiStageVerify: {
      enabled: rawMsv.enabled === true,
    },
    limits: {
      maxRunningPackages,
      maxRework,
      maxWaitMinutes,
      scope: SHIPPED_LIMITS.scope,
      permissions: SHIPPED_LIMITS.permissions,
    },
  };
  return {
    advisorProfiles,
    advisorWhen: { minSize: when.minSize, risk: [...when.risk] },
    implementation: { defaultProfile, allowedProfiles },
    session: { mode: raw.session?.mode === 'default' ? 'default' : 'bypass' },
    staff: {
      max: int(staff.max ?? 4, 'staff_max', 1, 4), min: int(staff.min ?? 2, 'staff_min', 1, 4),
      timeoutMs: int(staff.timeoutMs ?? 0, 'staff_timeoutMs', 0, 900_000),
      outputLimitBytes: int(staff.outputLimitBytes ?? 65_536, 'staff_outputLimitBytes', 1024, 1_048_576),
      hermesBin: typeof staff.hermesBin === 'string' && staff.hermesBin.startsWith('/') ? staff.hermesBin : null,
      toolsets: typeof staff.toolsets === 'string' && staff.toolsets ? staff.toolsets : null,
      rosterFile: typeof staff.rosterFile === 'string' && staff.rosterFile.startsWith('/') ? staff.rosterFile : join(homedir(), 'hq', 'roles', 'roster.yaml'),
    },
    maxRunningPackages,
    maxRework,
    maxVerdictDecisions,
    tickMs: int(raw.tickMs ?? 15_000, 'tickMs', 1000, 600_000),
    retryMs: int(raw.retryMs ?? 30_000, 'retryMs', 0, 3_600_000),
    inbox: {
      leaseMs: int(inbox.leaseMs ?? 600_000, 'inbox_leaseMs', 1000, 86_400_000),
      maxAttempts: int(inbox.maxAttempts ?? 3, 'inbox_maxAttempts', 1, 10),
      verifyOrigins: Array.isArray(inbox.verifyOrigins) ? inbox.verifyOrigins.filter((origin) => typeof origin === 'string') : [],
      offerOpenDecisions: inbox.offerOpenDecisions !== false,
    },
    verifier,
    guards,
    claudeMax: claudeMaxActive,
  };
}

function readJson(file) {
  return JSON.parse(readFileSync(file, 'utf8'));
}

export function loadFlowConfig({ file = resolveFlowConfigFile(), defaults = DEFAULT_FILE, apiOverride = geminiApiOverrideActive(), claudeMax, modelsFile } = {}) {
  const base = readJson(defaults);
  const problems = [];
  let merged = base;
  let override = null;
  try { override = readJson(file); } catch (error) { if (error.code !== 'ENOENT') problems.push('override_unreadable'); }
  const validateOpts = { apiOverride, claudeMax, modelsFile };
  if (override) {
    try { validateFlowConfig(merge(base, override), validateOpts); merged = merge(base, override); } catch (error) { problems.push(`override_ignored:${error.message}`); }
  }
  return { ...validateFlowConfig(merged, validateOpts), problems, source: override && !problems.length ? file : defaults };
}

// A reader that reloads when either file's mtime changes.
export function flowConfigReader(options = {}) {
  const file = options.file ?? resolveFlowConfigFile();
  const modelsFile = options.modelsFile ?? resolveModelsFile();
  let cached = null, mark = '';
  const mtime = (path) => { try { return statSync(path).mtimeMs; } catch { return 0; } };
  return () => {
    const next = `${mtime(file)}:${mtime(options.defaults ?? DEFAULT_FILE)}:${mtime(modelsFile)}:${geminiApiOverrideActive() ? '1' : '0'}`;
    if (!cached || next !== mark) { cached = loadFlowConfig({ ...options, file, modelsFile }); mark = next; }
    return cached;
  };
}

// The adviser to use now: the first enabled entry. `after` skips to the next
// one when a profile could not start a session.
export function pickAdvisor(config, { after = null } = {}) {
  const enabled = config.advisorProfiles.filter((item) => item.enabled).map((item) => item.profile);
  if (after === null) return enabled[0] ?? null;
  const index = enabled.indexOf(after);
  return index >= 0 ? enabled[index + 1] ?? null : enabled[0] ?? null;
}

export function needsAdvisor(config, { size, risk = [] }) {
  return SIZES.indexOf(size) >= SIZES.indexOf(config.advisorWhen.minSize) || risk.some((item) => config.advisorWhen.risk.includes(item));
}
