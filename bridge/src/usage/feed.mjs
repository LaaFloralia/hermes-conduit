// Background collection keeps requests nonblocking. A failed latest read clears
// the cache; a previous process's snapshot is never treated as a fresh read.
// Explicit Sync requests (`forceUpstream: true`) coalesce a bounded upstream
// refresh (`?refresh=1`) without blocking background cadence.

import { readUsageFeed } from './proxy.mjs';

function withRefreshParam(rawUrl) {
  try {
    const parsed = new URL(rawUrl);
    parsed.searchParams.set('refresh', '1');
    return parsed.toString();
  } catch {
    return rawUrl;
  }
}

export function createUsageFeedSource({
  url,
  fetcher,
  refreshTimeoutMs = 30000,
  // Stay below Hortensia's 20s request timeout while allowing usage-proxy's 10s bounded Sync.
  forceRefreshTimeoutMs = 15000,
  refreshIntervalMs = 60000,
  now = () => Date.now(),
} = {}) {
  // A persisted last-good sample cannot establish whether the last attempt
  // failed before a restart. Start empty and only trust this process's reads.
  let cached = null;
  let receivedAt = null;
  const observationAnchors = new Map();
  let inflight = null;
  let forceInflight = null;
  let closed = false;
  const controller = new AbortController();

  function recordFeed(feed) {
    if (closed) return null;
    cached = feed;
    receivedAt = now();
    for (const [id, anchor] of observationAnchors) {
      if (receivedAt - anchor.receivedAt >= 720_000) observationAnchors.delete(id);
    }
    for (const row of Array.isArray(feed.providers) ? feed.providers : []) {
      if (!row || typeof row.id !== 'string' || typeof row.updatedAt !== 'string') continue;
      const observedAt = Date.parse(row.updatedAt);
      if (!Number.isFinite(observedAt)) continue;
      const prior = observationAnchors.get(row.id);
      if (!prior || prior.observedAt !== observedAt) {
        observationAnchors.set(row.id, { observedAt, receivedAt });
      }
    }
    return feed;
  }

  function startRefresh({ forceUpstream = false } = {}) {
    if (closed) return Promise.resolve(null);
    if (forceUpstream) {
      if (forceInflight !== null) return forceInflight;
      const targetUrl = url ? withRefreshParam(url) : url;
      const run = readUsageFeed({
        url: targetUrl,
        fetcher,
        timeoutMs: Math.min(refreshTimeoutMs, forceRefreshTimeoutMs),
        signal: controller.signal,
      })
        .then(recordFeed)
        .catch(() => {
          if (closed) return null;
          // Preserve prior valid cache if a forced upstream refresh times out;
          // if the proxy itself is dead the next scheduled read invalidates it.
          return cached;
        })
        .finally(() => { if (forceInflight === run) forceInflight = null; });
      forceInflight = run;
      return run;
    }
    if (inflight !== null) return inflight;
    const run = readUsageFeed({ url, fetcher, timeoutMs: refreshTimeoutMs, signal: controller.signal })
      .then(recordFeed)
      .catch(() => {
        if (closed) return null;
        // A failed latest attempt invalidates the old value immediately.
        cached = null;
        receivedAt = null;
        return null;
      })
      .finally(() => { if (inflight === run) inflight = null; });
    inflight = run;
    return run;
  }

  // Scheduled collection never holds up an app request.
  startRefresh();
  const timer = setInterval(() => { startRefresh(); }, refreshIntervalMs);
  timer.unref?.();
  return {
    read: async () => ({ feed: cached, receivedAt, observationAnchors: new Map(observationAnchors) }),
    refresh: startRefresh,
    close: () => { closed = true; controller.abort(); clearInterval(timer); },
    snapshot: () => cached,
    get inflight() { return inflight !== null || forceInflight !== null; },
  };
}
