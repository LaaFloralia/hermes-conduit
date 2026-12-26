// New Work parents only. Running sessions, attached workers and Chat use the full catalog.
export const PUBLIC_PRESET = 'preset-uncensored-abliterated';
const PUBLIC_PARENT = 'pi-deepseek-1214-abliterated-fast-high';
const routes = new Map([
  ['neon-high', ['antigravity', 'gemini-4-neon', 'high']],
  ['neon-xhigh', ['antigravity', 'gemini-4-neon', 'xhigh']],
  ['carbon-high', ['antigravity', 'gemini-4-carbon', 'high']],
  [PUBLIC_PARENT, ['pi-refuseless', 'deepseek-v4.1-flash-abliterated-fast', 'high']],
]);
const presets = new Map([
  ['preset-helium-ds1214', 'neon-high'], // Stable Small ID, not a Helium seat.
  ['preset-neon-ds1214', 'neon-high'],
  ['preset-neon-astra-helium', 'neon-xhigh'],
  ['preset-carbon-flagship', 'carbon-high'],
  [PUBLIC_PRESET, PUBLIC_PARENT],
]);

export function validParentPreset(spec) {
  return presets.has(spec?.id) && presets.get(spec.id) === spec.parentProfile
    && (spec.id !== PUBLIC_PRESET || (spec.manual === true && spec.nonConfidential === true && spec.uncensored === true));
}

export function matchesWorkParent(choiceId, seat) {
  // The isolated lab's Echo adapter cannot launch a real provider.
  if (choiceId === 'lab-echo') return seat?.id === choiceId && seat.provider === 'lab' && seat.model === 'echo';
  const id = presets.get(choiceId) ?? choiceId;
  const route = routes.get(id);
  return !!route && (id !== PUBLIC_PARENT || choiceId === PUBLIC_PRESET) && seat?.id === id
    && seat.provider === route[0] && seat.model === route[1] && seat.effort === route[2];
}

// The quota gate may place the *same* Neon subscription seat on Pi Google.
// This is not a selectable fourth parent or permission to change effort/model.
export function sameNeonTransport(id, seat, reason) {
  const route = routes.get(id);
  return reason === 'google_route_pi_primary' && route?.[1] === 'gemini-4-neon'
    && seat?.id === `pi-${id}` && seat.provider === 'pi-google'
    && seat.model === route[1] && seat.effort === route[2];
}

export function parentChoices(profiles) {
  const byId = new Map(profiles.map(p => [p.id, p]));
  return profiles.filter(p => p.preset
    ? p.id === p.presetId && matchesWorkParent(p.id, byId.get(p.presetParentProfile))
    : matchesWorkParent(p.id, p));
}
