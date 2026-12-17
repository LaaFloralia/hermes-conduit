// Asynchronous, fail-closed adapter for the shared quota gate.
import { execFile } from 'node:child_process';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { BridgeError } from '../errors.mjs';

export function resolveQuotaGateBin(env = process.env) {
  return env.LAA_QUOTA_GATE_BIN || join(homedir(), '.local', 'bin', 'laa-quota-gate');
}

export function quotaBlockedError(verdict = {}) {
  const detail = verdict.detail || verdict.reason || 'quota exhausted';
  const meta = { retryable: true };
  if (verdict.resetsAt) meta.retryAt = verdict.resetsAt;
  return new BridgeError(409, 'quota_exhausted', detail, meta);
}

export async function checkQuotaGate({ profile, role = 'parent', isChild = false, parentProvider, parentAgentId,
  confidential = false, manual = false, preview = false, bin = null, timeoutMs = 18_000, env = process.env, execFileImpl = execFile, spawnSyncImpl = null } = {}) {
  const block = (reason) => ({ decision: 'block', profile, reason });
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
  if (proc?.status !== 2 && proc?.error) return block(proc.error.code === 'ENOENT' ? 'gate_unavailable' : 'timeout_or_error');
  if (proc?.signal || (proc?.status != null && ![0, 2].includes(proc.status))) return block('timeout_or_error');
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
