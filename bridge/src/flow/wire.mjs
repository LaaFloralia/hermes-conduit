// Builds the requirement flow and Monet's inbox for one Bridge process and
// returns what routes/index.mjs needs: the routes, the session-transition hook
// and a starter for the timer. Kept here so the route table stays a few lines.

import { spawn } from 'node:child_process';
import { existsSync } from 'node:fs';
import { homedir } from 'node:os';
import { join, resolve } from 'node:path';
import { defaultStateDir } from '../config.mjs';
import { laneEnabled } from '../lane/guard.mjs';
import { createMonetInbox } from '../monet/inbox.mjs';
import { assignSessionProject } from '../sessions/projects.mjs';
import { buildLifecycleContextMap } from '../sessions/lifecycle.mjs';
import { conflict } from '../errors.mjs';
import { flowRoutes } from '../routes/flow.mjs';
import { flowConfigReader } from './config.mjs';
import { createFlowPipeline } from './pipeline.mjs';
import { createFlowRequirements } from './requirements.mjs';
import { createRunners } from './runners.mjs';
import { createFlowStore } from './store.mjs';
import { createVerifyRunner, gateChecksAsync, gateEnabled } from '../verify/gate.mjs';

const DEFAULT_SUPERVISOR_SCRIPT = join(homedir(), 'hq/harness/monet_supervisor.py');
const DEFAULT_PYTHON = existsSync('/opt/homebrew/bin/python3') ? '/opt/homebrew/bin/python3' : 'python3';
const DEFAULT_EXTRA_BIN_DIRS = Object.freeze([join(homedir(), '.local', 'bin'), '/opt/homebrew/bin', '/usr/local/bin']);

// launchd runs the Bridge with a minimal PATH (/usr/bin:/bin:/usr/sbin:/sbin),
// which causes helper CLIs (e.g. `node` via `laa-bridge`) to fail with exit 127.
export function supervisorEnv(baseEnv = process.env) {
  const current = typeof baseEnv?.PATH === 'string' && baseEnv.PATH ? baseEnv.PATH : '/usr/bin:/bin:/usr/sbin:/sbin';
  const parts = current.split(':').filter(Boolean);
  const missing = DEFAULT_EXTRA_BIN_DIRS.filter((dir) => !parts.includes(dir));
  return missing.length ? { ...baseEnv, PATH: [...missing, ...parts].join(':') } : { ...baseEnv, PATH: current };
}

// Best-effort detached wake for CLI commands that mutate the live state dir directly.
export function kickSupervisorFastWake({
  stateDir,
  kind = null,
  id = null,
  env = process.env,
  platform = process.platform,
  spawnFn = spawn,
  supervisorScript = DEFAULT_SUPERVISOR_SCRIPT,
  python = DEFAULT_PYTHON,
} = {}) {
  if (platform !== 'darwin' || env?.NODE_TEST_CONTEXT !== undefined || laneEnabled(env)) return false;
  if (!stateDir || env?.LAA_BRIDGE_STATE_DIR || resolve(stateDir) !== resolve(defaultStateDir())) return false;
  if (!existsSync(supervisorScript)) return false;
  try {
    const child = spawnFn(python, ['-B', supervisorScript, 'fast-wake'], {
      detached: true,
      stdio: 'ignore',
      env: { ...supervisorEnv(env), ...(kind ? { LAA_WAKE_KIND: String(kind) } : {}), ...(id ? { LAA_WAKE_ID: String(id) } : {}) },
    });
    child?.on?.('error', () => {});
    child?.unref?.();
    return true;
  } catch {
    return false;
  }
}

// Event-driven lightweight Bridge supervision wake (`monet_supervisor.py fast-wake`):
// runs only `run_bridge_supervision` (~300 ms) instead of kicking the full 25–50 s
// `com.laa.supervisor-tick` launchd job (which silently no-ops whenever already running).
// Debounces burst transitions into one spawn and coalesces arrivals while a pass is in flight.
export function createSupervisorWaker({
  now = () => Date.now(),
  minIntervalMs = 5_000,
  debounceMs = 0,
  spawnFn = spawn,
  supervisorScript = DEFAULT_SUPERVISOR_SCRIPT,
  python = DEFAULT_PYTHON,
  log = null,
} = {}) {
  let lastKickAt = 0;
  let inFlight = false;
  let pendingAfterExit = null;
  let timer = null;
  let closed = false;

  function fire(event) {
    if (closed) return false;
    const t = now();
    if (inFlight) {
      pendingAfterExit = event ?? pendingAfterExit ?? {};
      return false;
    }
    if (lastKickAt && t - lastKickAt < minIntervalMs) {
      if (debounceMs > 0 && !timer) {
        pendingAfterExit = event ?? pendingAfterExit ?? {};
        const wait = Math.max(1, minIntervalMs - (t - lastKickAt));
        timer = setTimeout(() => {
          timer = null;
          const next = pendingAfterExit;
          pendingAfterExit = null;
          if (next) fire(next);
        }, wait);
        timer.unref?.();
      }
      return false;
    }
    lastKickAt = t;
    try {
      const child = spawnFn(python, ['-B', supervisorScript, 'fast-wake'], {
        detached: true,
        stdio: 'ignore',
        env: supervisorEnv(process.env),
      });
      if (child && typeof child.on === 'function') {
        let tracked = false;
        const onDone = () => {
          if (!tracked) return;
          tracked = false;
          inFlight = false;
          const queued = pendingAfterExit;
          pendingAfterExit = null;
          if (queued && !closed) {
            const wait = Math.max(0, minIntervalMs - (now() - lastKickAt));
            if (wait > 0) {
              timer = setTimeout(() => { timer = null; fire(queued); }, wait);
              timer.unref?.();
            } else {
              fire(queued);
            }
          }
        };
        if (typeof child.once === 'function') {
          tracked = true;
          inFlight = true;
          child.once('exit', onDone);
          child.once('error', onDone);
        } else {
          child.on('error', () => {});
        }
      }
      child?.unref?.();
      try { log?.({ level: 'info', event: 'monet_supervisor_kicked', mode: 'fast-wake', inboxEventId: event?.id ?? null, kind: event?.kind ?? null }); } catch {}
      return true;
    } catch {
      inFlight = false;
      return false;
    }
  }

  const wake = (event) => {
    if (closed) return false;
    if (debounceMs > 0) {
      if (timer) {
        pendingAfterExit = event ?? pendingAfterExit;
        return false;
      }
      const wait = lastKickAt ? Math.max(debounceMs, minIntervalMs - (now() - lastKickAt)) : debounceMs;
      timer = setTimeout(() => {
        timer = null;
        const next = pendingAfterExit ?? event;
        pendingAfterExit = null;
        fire(next);
      }, wait);
      timer.unref?.();
      return true;
    }
    return fire(event);
  };
  wake.close = () => {
    closed = true;
    pendingAfterExit = null;
    if (timer) {
      clearTimeout(timer);
      timer = null;
    }
  };
  return wake;
}

export function createMonetFlow({ dir, now, options = {}, projects, sessionStore, sessions, decisionStore, decisions, findingStore, followupStore = null, reporter, tokenHash, log = null }) {
  const config = options.config ? () => options.config : flowConfigReader(options.configFile ? { file: options.configFile } : { file: options.live ? undefined : join(dir, 'requirement-flow.json') });
  const inbox = options.inbox ?? createMonetInbox({ dir, now, leaseMs: config().inbox.leaseMs, maxAttempts: config().inbox.maxAttempts });
  const flows = options.store ?? createFlowStore({ dir, now });
  const requirements = createFlowRequirements({ projects, now });
  const runners = options.runners ?? createRunners({ config, sessions: { createSession: (input) => sessions().createSession({ ...input, flow: true }),
    conversation: (id, page) => sessions().conversation(id, page), observe: (id, opts) => sessions().observe(id, opts), sendMessage: (input) => sessions().sendMessage(input), stopSession: (id) => sessions().stopSession(id),
    updateSession: (input) => {
      // A completed package, successful code check or flow withdrawal is not an
      // independent review. The HQ reviewer also owns its guarded Work archive.
      if (input.body?.archived === true) {
        const row = sessionStore.get(input.id);
        const ctx = row && buildLifecycleContextMap({ sessionStore, projectStore: projects, followupStore, decisions, flows, inbox }).forSession(row);
        if (!ctx?.hasReviewerVerdict || ctx.hasOpenDecision || ctx.hasOpenDelegableDecision || ctx.hasUnackedInbox || ctx.hasBusyFlowPackage
          || ctx.hasOpenRequirement || ctx.hasOpenFollowup || ctx.activeChildren) {
          throw conflict('review_required', 'return is not ready for independent closure');
        }
      }
      return sessions().updateSession(input);
    } },
  attach: (input) => assignSessionProject({ projects, sessionStore, ...input }), ...(options.oneshot ? { oneshot: options.oneshot } : {}) });
  const onMonetEvent = options.onMonetEvent !== undefined
    ? options.onMonetEvent
    : (options.live === true && process.platform === 'darwin'
      ? createSupervisorWaker({ now, debounceMs: 2_000, minIntervalMs: 5_000, log })
      : null);
  // laa-verify runs acceptance checks before Monet is woken (production, or a test that passes its own gate).
  const verifyGate = options.verifyGate !== undefined
    ? options.verifyGate
    : (options.live === true
      ? {
        enabled: () => gateEnabled(dir),
        prepare: ({ requirement, cwd }) => gateChecksAsync(requirement, { cwd }),
        run: createVerifyRunner({ stateDir: dir }),
      }
      : null);
  const pipeline = createFlowPipeline({ flows, inbox, requirements, projects, sessionStore, decisionStore, decisions, findingStore, followupStore, runners, config, reporter, onMonetEvent, verifyGate, now, log });
  return {
    pipeline, inbox, flows, config,
    routes: flowRoutes({ pipeline, flows, inbox, tokenHash }),
    onTransition: (transition) => pipeline.onTransition(transition),
    wakeSupervisor: (event) => (typeof onMonetEvent === 'function' ? onMonetEvent(event) : false),
    // The timer: scans the board and the findings, consumes what Bridge code handles and moves each open flow one step.
    start(registerCleanup) {
      const tick = () => { pipeline.tick().catch(() => {}); };
      const timer = setInterval(tick, config().tickMs);
      timer.unref();
      registerCleanup?.(() => {
        clearInterval(timer);
        onMonetEvent?.close?.();
      });
      tick();
    },
  };
}
