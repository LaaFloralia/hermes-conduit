// Which Work providers can start a session now, as the LAA Work engine reports it
// (`laa-work provider ls --json`). The session options stay synchronous: the answer is read in
// the background and kept for a short while, and until the first one nothing is marked.
// A provider that cannot run stays in the list with its reason on the label (Gemini with no
// signed-in account), so choosing it is never a silent wait.

import { execFile } from 'node:child_process';
import { dirname } from 'node:path';

const ENGINE_RELOAD_WAIT_SHORT = 'エンジン反映待ち';
const ENGINE_RELOAD_WAIT_REASON = '稼働中のWorkエンジンに未反映のため、エンジン再起動後に利用できます';
const WORK_DYNAMIC_PROVIDERS = new Set(['dots', 'pi-local', 'pi-colab-llm', 'pi-opencode-go', 'pi-claude-api', 'pi-gemini-api', 'pi-google']);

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
      if (provider === 'dots') {
        // A connected relay is not enough: the running engine must also
        // implement this text-only seat. Never use the staged catalog here.
        if (!loaded || (found && typeof found.available !== 'boolean')) {
          return { id: provider, available: false, reasonShort: '確認中', reason: 'Dots の接続を確認しています。' };
        }
        if (found?.available && !found.modelIds?.includes('dots')) {
          return { id: provider, available: false, reasonShort: ENGINE_RELOAD_WAIT_SHORT, reason: ENGINE_RELOAD_WAIT_REASON };
        }
      }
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
export function withAvailability(profile, state) {
  if (state && typeof state.harness === 'string' && state.harness) {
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
  if (profile.provider === 'dots' && state.available === true && state.modelIds?.includes(profile.model)) {
    return { ...profile, available: true };
  }
  if (Array.isArray(state.modelIds) && state.modelIds.length > 0 && typeof profile.model === 'string'
    && !state.modelIds.includes(profile.model)) {
    return {
      ...profile,
      label: `${profile.label}（${ENGINE_RELOAD_WAIT_SHORT}のため使えません）`,
      available: false,
      unavailableReason: ENGINE_RELOAD_WAIT_REASON,
    };
  }
  return profile;
}
