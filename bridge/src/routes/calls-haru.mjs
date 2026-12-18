// Legacy module retained solely for the read-only Colab Usage card. Employee
// calls have no runtime controls, relay discovery, grants or dependency here.
import { execFile } from 'node:child_process';
import { homedir, userInfo } from 'node:os';
import { join } from 'node:path';
import { promisify } from 'node:util';

const run = promisify(execFile);

export function buildCliPath(existingPath = process.env.PATH, homeDir = homedir()) {
  return [...new Set([
    ...(homeDir ? [join(homeDir, '.local', 'bin')] : []), '/opt/homebrew/bin',
    ...(existingPath || '/usr/bin:/bin').split(':').filter(Boolean),
  ])].join(':');
}

export function createColabUsageProbe({ cliPath = process.env.LAA_HARU_CLI || join(homedir(), '.local/bin/laa-colab-haru') } = {}) {
  return {
    async status() {
      let cli;
      try {
        const { stdout } = await run(cliPath, ['status', '--relay-only', '--json'], {
          timeout: 6000, maxBuffer: 2 * 1024 * 1024,
          env: { PATH: buildCliPath(), HOME: process.env.HOME || homedir(), USER: process.env.USER || userInfo().username },
        });
        cli = JSON.parse(stdout);
      } catch { return null; }
      if (cli?.ok !== true) return null;
      const st = cli.state ?? {};
      const stopped = !st.session || st.stopped === true;
      const starting = stopped && cli.callUp?.state === 'starting';
      const relayOK = cli.relay_http === 200 && cli.relay?.ok === true;
      const originConnected = !stopped && relayOK && cli.relay.origin_connected === true;
      const expiresInMs = typeof cli.relay?.expires_in_ms === 'number'
        ? cli.relay.expires_in_ms : Number(st.expires_at_ms || 0) - Date.now();
      let state = starting ? 'starting' : 'stopped';
      if (!stopped) {
        if (!relayOK || !Number.isFinite(expiresInMs)) return null;
        state = expiresInMs <= 0 ? 'expired' : originConnected ? 'ready' : 'starting';
      }
      return {
        state, available: state === 'ready', originConnected, expiresInMs,
        account: stopped ? null : st.account, monthCU: cli.usage?.monthCU,
        monthlyCapCU: cli.usage?.monthlyCapCU, usageState: state === 'stopped' ? cli.usage?.lastFailure : null,
        model: starting ? cli.callUp.model ?? st.model : st.model,
        gpu: starting ? cli.callUp.gpu ?? st.gpu : st.gpu,
      };
    },
  };
}
