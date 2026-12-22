// Shared across Session windows. The account-wide status file can be hours
// old, so sample only the retained account via the read-only budget command.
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
  return async ({ waitMs = 300 } = {}) => {
    const time = now();
    if (!pending && time >= next) {
      next = time + 30_000;
      pending = refresh().catch(() => {}).finally(() => { pending = null; });
    }
    // A cold read gets a short head start, never wait on a slow Colab command.
    if (pending && (!sample || time - sample.observedAt >= 60_000)) {
      let timer;
      await Promise.race([pending, new Promise(resolve => { timer = setTimeout(resolve, waitMs); })]);
      clearTimeout(timer);
    }
    const age = now() - sample?.observedAt;
    return age >= 0 && age < 60_000 ? sample : null;
  };
}
