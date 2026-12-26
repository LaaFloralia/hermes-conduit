// New Work parents only. Running sessions, attached workers and Chat use the full catalog.
import { readModelsRegistry } from './options.mjs';

export const PUBLIC_PRESET = 'preset-uncensored-abliterated';
const PUBLIC_PARENT = 'pi-deepseek-1214-abliterated-fast-high';
export const ASTRA_PARENT_HIGH = 'pi-gpt-6.3-astra-high';
export const ASTRA_PARENT_XHIGH = 'pi-gpt-6.3-astra-xhigh';
const ASTRA_PARENTS = Object.freeze([ASTRA_PARENT_HIGH, ASTRA_PARENT_XHIGH]);
const routes = new Map([
  ['neon-high', ['antigravity', 'gemini-4-neon', 'high']],
  ['neon-xhigh', ['antigravity', 'gemini-4-neon', 'xhigh']],
  ['carbon-high', ['antigravity', 'gemini-4-carbon', 'high']],
  [PUBLIC_PARENT, ['pi-refuseless', 'deepseek-v4.1-flash-abliterated-fast', 'high']],
]);
const astraRoutes = new Map([
  [ASTRA_PARENT_HIGH, ['pi', 'gpt-6.3-astra', 'high']],
  [ASTRA_PARENT_XHIGH, ['pi', 'gpt-6.3-astra', 'xhigh']],
]);
const presets = new Map([
  ['preset-helium-ds1214', 'neon-high'], // Stable Small ID, not a Helium seat.
  ['preset-neon-ds1214', 'neon-high'],
  ['preset-neon-astra-helium', 'neon-xhigh'],
  ['preset-carbon-flagship', 'carbon-high'],
  [PUBLIC_PRESET, PUBLIC_PARENT],
]);

// Reversible, time-bounded Astra parent window from hq/harness/models.json
// dispatch.astraParentWindow. Returns the window object only while it is valid
// and active; otherwise null (standing Neon/Carbon + manual uncensored rules).
export function astraParentWindow(registry, nowMs = Date.now()) {
  const reg = registry === undefined ? readModelsRegistry() : registry;
  const window = reg?.dispatch?.astraParentWindow;
  if (!window || window.enabled !== true) return null;
  if (window.effortMaxForbidden === false) return null;
  const startsAt = Date.parse(window.startsAt);
  const untilExclusive = Date.parse(window.untilExclusive);
  if (!Number.isFinite(startsAt) || !Number.isFinite(untilExclusive)) return null;
  const now = Number.isFinite(nowMs) ? nowMs : Date.now();
  if (!(startsAt <= now && now < untilExclusive)) return null;
  const allowed = Array.isArray(window.allowedParents) ? window.allowedParents : [];
  if (!allowed.length || !allowed.every((id) => ASTRA_PARENTS.includes(id))) return null;
  return window;
}

export function validParentPreset(spec) {
  return presets.has(spec?.id) && presets.get(spec.id) === spec.parentProfile
    && (spec.id !== PUBLIC_PRESET || (spec.manual === true && spec.nonConfidential === true && spec.uncensored === true));
}

export function matchesWorkParent(choiceId, seat, opts = {}) {
  // The isolated lab's Echo adapter cannot launch a real provider.
  if (choiceId === 'lab-echo') return seat?.id === choiceId && seat.provider === 'lab' && seat.model === 'echo';
  if (seat?.effort === 'max') return false;
  const window = astraParentWindow(opts.registry, opts.now);
  if (window) {
    if (!window.allowedParents.includes(choiceId)) return false;
    const route = astraRoutes.get(choiceId);
    return !!route && seat?.id === choiceId && seat.provider === route[0]
      && seat.model === route[1] && seat.effort === route[2] && seat.effort !== 'max';
  }
  const id = presets.get(choiceId) ?? choiceId;
  const route = routes.get(id);
  return !!route && (id !== PUBLIC_PARENT || choiceId === PUBLIC_PRESET) && seat?.id === id
    && seat.provider === route[0] && seat.model === route[1] && seat.effort === route[2] && seat.effort !== 'max';
}

// The quota gate may place the *same* Neon subscription seat on Pi Google.
// This is not a selectable fourth parent or permission to change effort/model.
export function sameNeonTransport(id, seat, reason) {
  const route = routes.get(id);
  return reason === 'google_route_pi_primary' && route?.[1] === 'gemini-4-neon'
    && seat?.id === `pi-${id}` && seat.provider === 'pi-google'
    && seat.model === route[1] && seat.effort === route[2];
}

export function parentChoices(profiles, opts = {}) {
  const byId = new Map(profiles.map(p => [p.id, p]));
  return profiles.filter(p => p.preset
    ? p.id === p.presetId && matchesWorkParent(p.id, byId.get(p.presetParentProfile), opts)
    : matchesWorkParent(p.id, p, opts));
}
