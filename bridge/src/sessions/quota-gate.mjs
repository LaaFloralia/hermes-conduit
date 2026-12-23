// Asynchronous, fail-closed adapter for the shared quota gate.
import { execFile } from 'node:child_process';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { setTimeout as sleep } from 'node:timers/promises';
import { BridgeError } from '../errors.mjs';

export function resolveQuotaGateBin(env = process.env) {
  return env.LAA_QUOTA_GATE_BIN || join(homedir(), '.local', 'bin', 'laa-quota-gate');
}

// Why the gate did not allow a launch. The gate answers `block` for three
// different situations, and only the first one means that quota ran out:
//   usage_limit       a limit, hold, cooldown or cap applies now
//   probe_unavailable the meter or the gate itself could not be read; the
//                     subscription may be almost unused
//   route_refused     anything else: a routing rule, a retired or manual-only
//                     model, a missing sign-in
const PROBE_FAILURE = /_unreadable$|_(?:state|status|admission)_unavailable$|_health_unknown$/;
const GATE_FAILURES = new Set(['timeout_or_error', 'gate_unavailable', 'spawn_error', 'invalid_json', 'unexpected_schema', 'invalid_verdict', 'invalid_substitution']);
const USAGE_LIMIT = /exhausted|below_reserve|conservation|3p_unavailable$|(?:^|_)(?:held|hold(?:_active)?)$|marks_wait|cooldown|concurrency_cap|pacing_throttle|daily_limit|limit_reached|credit_zero|budget_exceeded/;

export function quotaBlockKind(reason) {
  if (typeof reason !== 'string' || reason === '') return 'probe_unavailable';
  if (GATE_FAILURES.has(reason) || PROBE_FAILURE.test(reason)) return 'probe_unavailable';
  return USAGE_LIMIT.test(reason) ? 'usage_limit' : 'route_refused';
}

// Status and code stay the same for every kind: clients treat 409 as "nothing
// was started" and give the draft back. `details.kind` tells them apart.
export function quotaBlockedError(verdict = {}) {
  const reason = verdict.reason || null;
  const kind = quotaBlockKind(reason);
  const said = verdict.detail ? `: ${verdict.detail}` : '';
  const message = kind === 'usage_limit' ? verdict.detail || reason
    : kind === 'probe_unavailable'
      ? `usage could not be checked (${reason ?? 'no reason given'}); this does not mean the quota is used up, retry shortly${said}`
      : `the route gate did not open this model (${reason})${said}`;
  const meta = { retryable: true, details: { kind, reason, transient: kind === 'probe_unavailable',
    ...(verdict.attempts > 1 ? { attempts: verdict.attempts } : {}) } };
  // An unread meter has no known reset; a date here would hold back the retry.
  if (verdict.resetsAt && kind !== 'probe_unavailable') meta.retryAt = verdict.resetsAt;
  return new BridgeError(409, 'quota_exhausted', message, meta);
}

// The meter files are replaced while they refresh, so a single failed read is
// often gone a moment later. Nothing else is asked twice: a real limit or a rule
// gives the same answer again.
export const PROBE_RETRY_DELAY_MS = 400;
// A first call that used its whole time leaves the second one this much, so the
// owner waits at most about 28 seconds for an answer.
const RETRY_EXTRA_MS = 10_000;
const retryableProbe = (verdict) => verdict.decision !== 'allow'
  && (verdict.reason === 'timeout_or_error' || /_unreadable$/.test(verdict.reason ?? ''));

// `retryDelayMs`: null asks once. By default only a live call retries, so tests
// that inject a gate see exactly the calls they make.
export async function checkQuotaGate({ retryDelayMs, timeoutMs = 18_000, ...request } = {}) {
  const { env = process.env, execFileImpl = execFile, spawnSyncImpl = null } = request;
  const live = !env.NODE_TEST_CONTEXT && execFileImpl === execFile && !spawnSyncImpl;
  const delay = retryDelayMs === undefined ? (live ? PROBE_RETRY_DELAY_MS : null) : retryDelayMs;
  const deadline = Date.now() + timeoutMs + RETRY_EXTRA_MS;
  const first = await askQuotaGate({ ...request, timeoutMs });
  if (delay === null || !retryableProbe(first)) return first;
  await sleep(delay);
  const second = await askQuotaGate({ ...request, timeoutMs: Math.max(1, Math.min(timeoutMs, deadline - Date.now())) });
  return { ...second, attempts: 2, firstReason: first.reason };
}

async function askQuotaGate({ profile, role = 'parent', isChild = false, parentProvider, parentAgentId,
  confidential = false, manual = false, preview = false, bin = null, timeoutMs, env = process.env, execFileImpl = execFile, spawnSyncImpl = null } = {}) {
  const block = (reason, detail) => ({ decision: 'block', profile, reason, ...(detail ? { detail } : {}) });
  if (typeof profile !== 'string' || !profile) return block('no_profile');
  // Keep synthetic Bridge integrations offline; production cannot disable admission.
  if (env.NODE_TEST_CONTEXT && !bin && !env.LAA_QUOTA_GATE_BIN && !spawnSyncImpl && execFileImpl === execFile
    && env.LAA_BRIDGE_ENABLE_QUOTA_GATE_IN_TESTS !== '1') {
    return { decision: 'allow', profile, skipped: true, reason: 'test_context' };
  }
  if (isChild && (!parentProvider || !parentAgentId)) return block('parent_identity_unavailable');
  const args = ['check', '--profile', profile, '--role', role, '--json'];
  if (isChild) args.push('--child', '--parent-provider', parentProvider, '--parent-agent-id', parentAgentId);
  if (confidential) args.push('--confidential');
  if (manual) args.push('--manual');
  if (preview) args.push('--preview');
  const gateBin = bin || resolveQuotaGateBin(env);
  const options = { encoding: 'utf8', timeout: timeoutMs, killSignal: 'SIGKILL', maxBuffer: 256 * 1024,
    env: { ...env, HOME: env.HOME || homedir() } };
  let proc;
  try {
    proc = spawnSyncImpl ? spawnSyncImpl(gateBin, args, options) : await new Promise((resolve) => {
      execFileImpl(gateBin, args, options, (error, stdout) => resolve({ stdout, status: error?.code ?? 0, error }));
    });
  } catch { return block('spawn_error'); }
  if (proc?.status !== 2 && proc?.error) {
    if (proc.error.code === 'ENOENT') return block('gate_unavailable', 'laa-quota-gate is not installed');
    return block('timeout_or_error', proc.error.killed ? `laa-quota-gate gave no answer within ${timeoutMs} ms` : `laa-quota-gate failed (${proc.error.code ?? 'error'})`);
  }
  if (proc?.signal || (proc?.status != null && ![0, 2].includes(proc.status))) {
    return block('timeout_or_error', `laa-quota-gate failed (${proc.signal ?? proc.status})`);
  }
  let raw;
  try { raw = JSON.parse(proc?.stdout); } catch { return block('invalid_json'); }
  if (raw?.schema !== 'laa.quota-gate.v1') return block('unexpected_schema');
  const { decision } = raw;
  if ((proc?.status === 2 && decision !== 'block') || !['allow', 'block', 'substitute'].includes(decision)) return block('invalid_verdict');
  const reason = typeof raw.reason === 'string' ? raw.reason : null;
  const detail = typeof raw.detail === 'string' ? raw.detail : null;
  const resetsAt = typeof raw.resetsAt === 'string' && Number.isFinite(Date.parse(raw.resetsAt)) ? raw.resetsAt : null;
  if (decision !== 'substitute') return { decision, profile, reason, detail, resetsAt, raw };
  const resolved = raw.resolved;
  if (typeof resolved?.profile !== 'string' || !/^[a-z0-9][a-z0-9._-]{0,62}$/.test(resolved.profile) || resolved.profile === profile) {
    return block('invalid_substitution');
  }
  return { decision, profile: resolved.profile, requestedProfile: profile, resolved, reason, detail, resetsAt, raw,
    substitution: { requestedProfile: profile, resolvedProfile: resolved.profile, provider: resolved.provider ?? null,
      model: resolved.model ?? null, effort: resolved.effort ?? null, reason, detail, resetsAt } };
}
