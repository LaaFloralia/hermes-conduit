// Single-token flower brand switch for Bridge payloads (SPEC §1.4).
// Switch 'Magnolia' <-> 'Camellia' here without touching routes, scopes, or ids.

export const BUSINESS_APP_ID = 'business';
export const BUSINESS_APP_LABEL = 'Magnolia';

export const TARGET_APP_LABELS = Object.freeze({
  hortensia: 'Hortensia',
  alstroemeria: 'Alstroemeria',
  astrantia: 'Astrantia',
  triteleia: 'Triteleia',
  gazania: 'Gazania',
  campanula: 'Campanula',
  business: BUSINESS_APP_LABEL,
  harness: 'Harness',
  company: 'LAA',
});

export const VALID_TARGET_APPS = new Set(Object.keys(TARGET_APP_LABELS));

export function targetAppLabel(appId) {
  return TARGET_APP_LABELS[appId] ?? appId;
}
