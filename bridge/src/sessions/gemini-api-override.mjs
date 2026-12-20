// Shared reader for the reversible owner-approved temporary Gemini API override
// (~/.config/laa/gemini-api-override.json, managed by `laa-gemini-api-override on|off|status`).
import { readFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';

const NEON_PROFILES = new Set([
  'neon-low', 'neon-medium', 'neon-high', 'neon-xhigh',
  'pro-neon-high', 'pro-neon-xhigh', 'pi-neon-high', 'pi-neon-xhigh',
]);
const HELIUM_PROFILES = new Set([
  'helium-low', 'helium-medium', 'helium-high', 'helium-xhigh',
  'pro-helium-high', 'pi-helium-high',
]);
const HYDROGEN_PROFILES = new Set([
  'hydrogen-low', 'hydrogen-medium', 'hydrogen-high', 'hydrogen-xhigh',
  'pro-hydrogen-high', 'pi-hydrogen-high',
]);
const AGY_3P_PROFILES = new Set([
  'agy-opus-low', 'agy-opus-medium', 'agy-opus-high',
  'agy-sonnet-low', 'agy-sonnet-medium', 'agy-sonnet-high',
]);

export function geminiApiOverrideActive(env = process.env) {
  const raw = env?.LAA_GEMINI_API_OVERRIDE;
  if (typeof raw === 'string' && raw.trim() !== '') {
    const low = raw.trim().toLowerCase();
    if (['1', 'true', 'yes', 'on'].includes(low)) return true;
    if (['0', 'false', 'no', 'off'].includes(low)) return false;
  }
  const file = env?.LAA_GEMINI_API_OVERRIDE_FILE || join(homedir(), '.config', 'laa', 'gemini-api-override.json');
  try {
    const data = JSON.parse(readFileSync(file, 'utf8'));
    return data?.enabled === true;
  } catch {
    return false;
  }
}

export function mapGeminiApiProfile(profile, { includeAgy3p = false } = {}) {
  if (typeof profile !== 'string') return profile;
  const pid = profile.trim();
  if (NEON_PROFILES.has(pid)) return 'pi-api-neon-high';
  if (HELIUM_PROFILES.has(pid)) return 'pi-api-helium-high';
  if (HYDROGEN_PROFILES.has(pid)) return 'pi-api-hydrogen-high';
  if (includeAgy3p && (AGY_3P_PROFILES.has(pid) || pid.startsWith('agy-opus-') || pid.startsWith('agy-sonnet-'))) {
    return 'pi-api-hydrogen-high';
  }
  return pid;
}
