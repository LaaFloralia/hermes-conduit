// Shared across Session windows. The account-wide status file can be hours
// old, so sample only the retained account via the read-only budget command.
//
// Reads are Stale-While-Revalidate: an ordinary caller (waitMs 0) gets the last
// valid sample immediately — with its honest observedAt — while a single-flight
// background probe refreshes it. Only an explicit Sync (waitMs > 0) waits, and
// never longer than waitMs. A missing or failed probe returns null; it never
// substitutes 0.
import { execFile } from 'node:child_process';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { promisify } from 'node:util';

const run = promisify(execFile);
async function probe() {
  const { stdout } = await run(join(homedir(), '.local/bin/laa-colab'),
    ['budget', '--account', 'ultra2', '--json'], { timeout: 12_000, maxBuffer: 256 * 1024 });
  return JSON.parse(stdout);
}

// A sample younger than this is served as fresh; older samples stay servable
// (with their honest observedAt) until STALE_MAX_MS, then expire to null.
export const ULTRA2_FRESH_MS = 60_000;
export const ULTRA2_STALE_MAX_MS = 5 * 60_000;
const REFRESH_COOLDOWN_MS = 30_000;

export function createUltra2Usage({ now = Date.now, read = probe } = {}) {
  let sample, pending, next = -Infinity;
  async function refresh() {
    const result = await read();
    const { active_assignments: active, balance, usage_rate: rate } = result?.live_usage ?? {};
    const limit = result?.concurrency_limit;
    if (result?.account !== 'ultra2' || !Number.isSafeInteger(active) || active < 0
        || !Number.isSafeInteger(limit) || limit < 1
        || ![balance, rate].every(n => Number.isFinite(n) && n >= 0)) return;
    sample = { active, limit, balance, rate, observedAt: now() };
  }
  function trigger(time) {
    if (!pending && time >= next) {
      next = time + REFRESH_COOLDOWN_MS;
      pending = refresh().catch(() => {}).finally(() => { pending = null; });
    }
    return pending;
  }
  return async ({ waitMs = 300, force = false } = {}) => {
    const time = now();
    const inflight = trigger(time);
    const age = time - (sample?.observedAt ?? -Infinity);
    const fresh = age >= 0 && age < ULTRA2_FRESH_MS;
    // A cold or stale read gets a bounded head start only when the caller asked
    // to wait; an ordinary GET (waitMs 0) returns the retained sample at once.
    // An explicit Sync (force) waits for its refresh even when the sample is fresh.
    if (waitMs > 0 && inflight && (force || !fresh)) {
      let timer;
      await Promise.race([inflight, new Promise(resolve => { timer = setTimeout(resolve, waitMs); })]);
      clearTimeout(timer);
    }
    const currentAge = now() - (sample?.observedAt ?? -Infinity);
    return currentAge >= 0 && currentAge < ULTRA2_STALE_MAX_MS ? sample : null;
  };
}
