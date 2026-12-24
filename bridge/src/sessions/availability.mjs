// Which Work providers can start a session now, as the LAA Work engine reports it
// (`laa-work provider ls --json`). The session options stay synchronous: the answer is read in
// the background and kept for a short while, and until the first one nothing is marked.
// A provider that cannot run stays in the list with its reason on the label (Gemini with no
// signed-in account), so choosing it is never a silent wait.

import { execFile } from 'node:child_process';
import { dirname, join } from 'node:path';
import { homedir } from 'node:os';
import { readFileSync } from 'node:fs';

const ENGINE_RELOAD_WAIT_SHORT = 'エンジン反映待ち';
const ENGINE_RELOAD_WAIT_REASON = '稼働中のWorkエンジンに未反映のため、エンジン再起動後に利用できます';
const WORK_DYNAMIC_PROVIDERS = new Set(['pi-colab-llm', 'pi-opengateway', 'pi-deepinfra', 'pi-fireworks', 'pi-opencode-go', 'pi-refuseless', 'pi-claude-api', 'pi-gemini-api', 'pi-google', 'devin-cloud']);

export function providerAvailability({ bin, ttlMs = 30_000, timeoutMs = 10_000, run = execFile, now = Date.now } = {}) {
  let byId = new Map();
  let loaded = false;
  let at = -Infinity;
  let loading = null;
  // launchd starts the Bridge with a minimal PATH; the CLI's shebang runs `node`.
  const path = [dirname(process.execPath), '/opt/homebrew/bin', '/usr/local/bin', process.env.PATH].filter(Boolean).join(':');
  const execOpts = () => ({ timeout: timeoutMs, maxBuffer: 256 * 1024, env: { ...process.env, PATH: path } });

  function fetchModelIds(providerId) {
    return new Promise((resolve) => {
      run(bin, ['provider', 'models', providerId, '--json'], execOpts(), (error, stdout) => {
        if (error) return resolve(null);
        try {
          const list = JSON.parse(stdout);
          if (Array.isArray(list)) {
            return resolve(list.filter((m) => m && typeof m.id === 'string').map((m) => m.id));
          }
        } catch { /* ignore unreadable model list */ }
        resolve(null);
      });
    });
  }

  function refresh() {
    if (!bin) return Promise.resolve();
    loading ??= new Promise((resolve) => {
      run(bin, ['provider', 'ls', '--json'], execOpts(), async (error, stdout) => {
        if (!error) {
          try {
            const list = JSON.parse(stdout);
            if (Array.isArray(list)) {
              const entries = list.filter((p) => p && typeof p.id === 'string');
              const enriched = await Promise.all(entries.map(async (p) => {
                if (p.available === false || Array.isArray(p.modelIds) || !(Number.isFinite(p.models) && p.models > 0)) {
                  return p;
                }
                const modelIds = await fetchModelIds(p.id);
                return Array.isArray(modelIds) ? { ...p, modelIds } : p;
              }));
              byId = new Map(enriched.map((p) => [p.id, p]));
              loaded = true;
              at = now();
            }
          } catch { /* keep the last answer */ }
        }
        loading = null;
        resolve();
      });
    });
    return loading;
  }

  return {
    // The engine's last word on one provider, or null before it has answered.
    get(provider) {
      if (now() - at > ttlMs) void refresh();
      const found = byId.get(provider);
      if (found) return found;
      if (loaded && WORK_DYNAMIC_PROVIDERS.has(provider)) {
        return { id: provider, available: false, reasonShort: ENGINE_RELOAD_WAIT_SHORT, reason: ENGINE_RELOAD_WAIT_REASON };
      }
      return null;
    },
    refresh,
  };
}

// A profile whose provider cannot take a session now keeps its place in the list and says why.
// It also names the harness the profile's sessions start on (`harness`, the engine's
// work-engine.json move: codex -> pi). A moved provider stays on its own harness for what the
// other cannot do; Fast is the one a profile carries, so `fastHarness` names where Fast runs
// (LAA Work agents.mjs #plan: Pi has no Fast tier).
export function withAvailability(profile, state, readUltraCatalog = readFileSync) {
  if (profile.provider === 'antigravity' && profile.model === 'claude-opus-5-6') {
    let ready = false;
    try {
      const data = JSON.parse(readUltraCatalog(join(homedir(), '.local/state/laa-agy/opus56.json'), 'utf8'));
      const age = Date.now() - Date.parse(data.checkedAt);
      ready = data.available === true && Array.isArray(data.accounts) && data.accounts.length > 0
        && age >= 0 && age < 12 * 3600_000;
    } catch { /* No current offer from the installed agy. */ }
    if (!ready) return { ...profile, available: false,
      ...(profile.label ? { label: profile.label + '・提供待ち' } : {}),
      unavailableReason: 'Google AI UltraのAntigravityでOpus 5.6の提供を確認できていません。' };
  }
  // Claude Max keeps its subscription key even when the engine reports the
  // provider as its harness. Pi is also the route before the first probe.
  if (profile.provider === 'claude') {
    profile = { ...profile, harness: 'pi' };
  } else if (state && typeof state.harness === 'string' && state.harness) {
    profile = { ...profile, harness: state.harness,
      ...(profile.fast && state.harness !== profile.provider ? { fastHarness: profile.provider } : {}) };
  }
  if (!state) return profile;
  if (state.available === false) {
    const short = typeof state.reasonShort === 'string' && state.reasonShort.trim() ? state.reasonShort.trim() : null;
    return {
      ...profile,
      label: `${profile.label}（${short ? `${short}のため使えません` : '今は使えません'}）`,
      available: false,
      unavailableReason: typeof state.reason === 'string' ? state.reason : null,
    };
  }
  const wireCheckModel = typeof profile.presetParentModel === 'string' && profile.presetParentModel
    ? profile.presetParentModel
    : profile.model;
  if (Array.isArray(state.modelIds) && state.modelIds.length > 0 && typeof wireCheckModel === 'string'
    && !state.modelIds.includes(wireCheckModel)) {
    return {
      ...profile,
      label: `${profile.label}（${ENGINE_RELOAD_WAIT_SHORT}のため使えません）`,
      available: false,
      unavailableReason: ENGINE_RELOAD_WAIT_REASON,
    };
  }
  return profile;
}
