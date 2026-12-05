import { lstatSync, readFileSync, realpathSync } from 'node:fs';
import { homedir } from 'node:os';
import { basename, dirname, join } from 'node:path';

export const DEFAULT_AWAITING_DECISIONS_MAX = 10;

export function resolveBusinessPolicyPath(env = process.env) {
  return env.LAA_BUSINESS_POLICY_PATH || join(homedir(), 'hq', 'harness', 'business-policy.json');
}

export function loadBusinessPolicy(policyPath = resolveBusinessPolicyPath()) {
  const fallback = {
    available: false,
    ultra: null,
    extraGates: {},
    limits: { awaitingDecisionsMax: DEFAULT_AWAITING_DECISIONS_MAX },
  };
  try {
    const info = lstatSync(policyPath);
    if (!info.isFile()) return fallback;
    if (realpathSync(policyPath) !== join(realpathSync(dirname(policyPath)), basename(policyPath))) return fallback;
    const raw = JSON.parse(readFileSync(policyPath, 'utf8'));
    if (!raw || typeof raw !== 'object' || raw.schema !== 'laa.business-policy.v1') return fallback;
    const extraGates = {};
    if (raw.extraGates && typeof raw.extraGates === 'object' && !Array.isArray(raw.extraGates)) {
      for (const [k, v] of Object.entries(raw.extraGates)) {
        if (Array.isArray(v)) extraGates[k] = v.filter((x) => typeof x === 'string' && x.trim().length > 0);
      }
    }
    const maxCap = Number.isInteger(raw.limits?.awaitingDecisionsMax) && raw.limits.awaitingDecisionsMax > 0
      ? raw.limits.awaitingDecisionsMax
      : DEFAULT_AWAITING_DECISIONS_MAX;
    return {
      available: true,
      ultra: raw.ultra && typeof raw.ultra === 'object' ? raw.ultra : null,
      extraGates,
      limits: { awaitingDecisionsMax: maxCap },
    };
  } catch {
    return fallback;
  }
}
