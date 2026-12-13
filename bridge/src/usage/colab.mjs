import { availableItem, finiteNumber, isoFromMs, unavailableItem } from './items.mjs';

const base = { id: 'provider.colab.status', kind: 'status', label: 'Colab', unit: 'count', source: 'bridge-haru' };
const missing = () => unavailableItem({ ...base, reason: 'fetch_failed' });

// This scope is not sessions:read. Never forward call occupancy, session identifiers,
// paths, error text, relay metadata, voice slots or a raw CLI response.
export function colabItem(probe, at) {
  const state = probe?.state === 'stopped' && ['failed', 'cu_cap'].includes(probe.usageState)
    ? probe.usageState : probe?.state;
  if (!['ready', 'starting', 'stopped', 'expired', 'failed', 'cu_cap'].includes(state)) return missing();
  const ready = state === 'ready';
  let until = at + 150_000;
  if (ready) {
    if (!probe.available || probe.originConnected !== true || !(finiteNumber(probe.expiresInMs) > 0)) return missing();
    until = Math.min(until, at + probe.expiresInMs);
  }
  const live = ready || state === 'starting';
  const detail = {
    status: state, freshUntil: isoFromMs(until),
    gpu: live && ['A100', 'L4'].includes(probe.gpu) ? probe.gpu : null,
    haruModel: live && ['haru-122b', 'haru-4b'].includes(probe.model) ? probe.model : null,
    activeAccount: live && ['ultra1', 'ultra2'].includes(probe.account) ? probe.account : null,
    monthCU: finiteNumber(probe.monthCU), monthlyCapCU: finiteNumber(probe.monthlyCapCU),
  };
  return availableItem({ ...base, value: Number(ready), observedAt: isoFromMs(at), detail });
}

// Single flight with stale-while-revalidate; routine GETs never wait for the CLI.
// Only Sync waits, and the adapter bounds the read. No grant, launch or rotation.
export function createColabUsage(adapter, now) {
  let snapshot, pending, checkedAt;
  function refresh() {
    if (!pending) {
      const at = now();
      pending = Promise.resolve().then(() => adapter.status())
        .then(probe => colabItem(probe, at)).catch(missing)
        .then(row => { snapshot = row; checkedAt = at; })
        .finally(() => { pending = null; });
    }
    return pending;
  }
  void refresh();
  let lastRead = -Infinity;
  const poll = setInterval(() => {
    if (now() - lastRead < 130_000 && now() - checkedAt >= 10_000) void refresh();
  }, 15_000);
  poll.unref();
  return {
    refresh,
    close: () => clearInterval(poll),
    read() {
      const at = now();
      lastRead = at;
      if (!snapshot || at - checkedAt >= 10_000) void refresh();
      if (!snapshot || at < checkedAt || at >= Date.parse(snapshot.detail?.freshUntil)) return missing();
      return snapshot;
    },
  };
}
