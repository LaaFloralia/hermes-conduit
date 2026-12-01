// Pre-flight quota gate wrapper for LAA Bridge session and flow launches.
// Calls `/Users/laa/.local/bin/laa-quota-gate check --json` (schema laa.quota-gate.v1)
// so doomed sessions on exhausted/held providers are substituted or blocked before
// `adapter.create()` persists an error session.

import { spawnSync } from 'node:child_process';
import { existsSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { BridgeError } from '../errors.mjs';

export function resolveQuotaGateBin(env = process.env) {
  if (env.LAA_QUOTA_GATE_BIN) return env.LAA_QUOTA_GATE_BIN;
  return join(homedir(), '.local', 'bin', 'laa-quota-gate');
}

export function quotaBlockedError(verdict = {}) {
  const detail = verdict.detail || verdict.reason || 'quota exhausted';
  const meta = { retryable: true };
  if (verdict.resetsAt) meta.retryAt = verdict.resetsAt;
  return new BridgeError(409, 'quota_exhausted', detail, meta);
}

export function checkQuotaGate({
  profile,
  role = 'parent',
  isChild = false,
  bin = null,
  timeoutMs = 10000,
  env = process.env,
  spawnSyncImpl = spawnSync,
} = {}) {
  if (!profile || typeof profile !== 'string') {
    return { decision: 'allow', skipped: true, reason: 'no_profile' };
  }
  if (String(env.LAA_BRIDGE_SKIP_QUOTA_GATE ?? '').trim() === '1') {
    return { decision: 'allow', skipped: true, reason: 'disabled' };
  }
  if (env.NODE_TEST_CONTEXT && String(env.LAA_BRIDGE_ENABLE_QUOTA_GATE_IN_TESTS ?? '').trim() !== '1' && !bin) {
    return { decision: 'allow', skipped: true, reason: 'test_context' };
  }
  const gateBin = bin || resolveQuotaGateBin(env);
  if (!existsSync(gateBin)) {
    return { decision: 'allow', skipped: true, reason: 'gate_unavailable' };
  }

  const args = ['check', '--profile', profile, '--role', role, '--json'];
  if (isChild) args.push('--child');

  let proc;
  try {
    proc = spawnSyncImpl(gateBin, args, {
      encoding: 'utf8',
      timeout: timeoutMs,
      env: { ...env, HOME: env.HOME || homedir() },
    });
  } catch (err) {
    return { decision: 'allow', skipped: true, reason: 'spawn_error', detail: err?.message ?? String(err) };
  }

  const stdout = String(proc?.stdout ?? '').trim();
  if (!stdout) {
    return { decision: 'allow', skipped: true, reason: proc?.error ? 'timeout_or_error' : 'empty_output' };
  }

  let parsed;
  try {
    parsed = JSON.parse(stdout);
  } catch {
    return { decision: 'allow', skipped: true, reason: 'invalid_json' };
  }

  if (!parsed || typeof parsed !== 'object' || parsed.schema !== 'laa.quota-gate.v1') {
    return { decision: 'allow', skipped: true, reason: 'unexpected_schema' };
  }

  const decision = parsed.decision;
  const reason = parsed.reason ?? null;
  const detail = parsed.detail ?? null;
  const resetsAt = parsed.resetsAt ?? null;

  if (decision === 'block') {
    return { decision: 'block', profile, reason, detail, resetsAt, raw: parsed };
  }
  if (decision === 'substitute' && parsed.resolved?.profile) {
    const resolvedProfile = parsed.resolved.profile;
    return {
      decision: 'substitute',
      profile: resolvedProfile,
      requestedProfile: profile,
      resolved: parsed.resolved,
      reason,
      detail,
      resetsAt,
      substitution: {
        requestedProfile: profile,
        resolvedProfile,
        provider: parsed.resolved.provider ?? null,
        model: parsed.resolved.model ?? null,
        effort: parsed.resolved.effort ?? null,
        reason,
        detail,
        resetsAt,
      },
      raw: parsed,
    };
  }
  return { decision: 'allow', profile, reason, detail, resetsAt, raw: parsed };
}
