// The mechanical half of verification (Harness 1-3): when a session returns on a
// requirement whose acceptance holds runnable checks, Bridge runs them with
// laa-verify in a child process BEFORE Monet is woken. A mechanical failure goes
// straight back to the session as a rework (no Monet turn); a full pass completes
// the requirement as `code:laa-verify` when nothing is left to a person; anything
// a person must look at reaches Monet with the sealed evidence in the packet.
//
// The child process keeps the Bridge event loop free (checks may run minutes) and
// is the same CLI a person can run by hand. Evidence is written under
// <stateDir>/evidence/<sessionId>/<contentHash>.json. Switch: one word in
// <stateDir>/verify-gate.mode (`on` | `off`, default on).

import { spawn } from 'node:child_process';
import { existsSync, mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, isAbsolute, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { fromAcceptance, MECHANICAL, verifySeal } from './laa-verify.mjs';

export const CODE_VERIFIER = 'code:laa-verify';
export const GATE_HANDLER = 'verify';
const CLI = join(dirname(fileURLToPath(import.meta.url)), '..', '..', 'bin', 'laa-verify');
const DEFAULT_TIMEOUT_MS = 30 * 60_000;
// Consecutive code reworks on one requirement before Monet decides instead.
export const MAX_CODE_REWORK = 2;
const OUTPUT_CHARS = 1200;
// The only variables a check sees: no Bridge, Monet, 1Password or provider credentials
// (acceptance commands are written by Monet and the flow, but they still run unattended).
const ENV_ALLOW = ['PATH', 'HOME', 'USER', 'LOGNAME', 'SHELL', 'LANG', 'LC_ALL', 'LC_CTYPE', 'TMPDIR', 'TZ'];
export function minimalEnv(source = process.env) {
  const out = {};
  for (const key of ENV_ALLOW) if (typeof source[key] === 'string') out[key] = source[key];
  const homeBin = `${out.HOME || homedir()}/.local/bin`;
  const parts = [homeBin, ...(out.PATH ? out.PATH.split(':') : []), '/opt/homebrew/bin', '/usr/local/bin', '/usr/bin', '/bin'].filter(Boolean);
  out.PATH = [...new Set(parts)].join(':');
  out.LAA_VERIFY_GATE = '1';
  return out;
}
// Credential-shaped strings never travel back to a session in a rework message.
const SECRET_RE = /(?:\b(?:sk|pk|rk|ghp|gho|ghs|github_pat|xox[abpr]|AKIA|AIza|ya29|op)[-_][A-Za-z0-9_\-]{12,}|\bBearer\s+[A-Za-z0-9._\-]{12,})/g;
export const redact = (text) => String(text ?? '').replace(SECRET_RE, '[redacted]');

// The checks laa-verify can run for a requirement: typed mechanical items, or a
// legacy free-form `check` that is a runnable shell command (prose becomes human_visual).
export function gateChecks(requirement, { home = homedir(), env = minimalEnv(), repo = null, cwd = null } = {}) {
  if (!requirement || ['completed'].includes(requirement.status) || requirement.withdrawnAt) return [];
  const items = Array.isArray(requirement.acceptance) ? requirement.acceptance : [];
  const defaultCwd = isAbsolute(requirement.verifyCwd ?? '') ? requirement.verifyCwd
    : isAbsolute(cwd ?? '') ? cwd
    : (isAbsolute(repo ?? '') && existsSync(repo)) ? repo
    : home;
  const checks = [];
  for (const item of items) {
    let check;
    try { check = fromAcceptance(item, { env }); } catch { continue; }
    if (!isAbsolute(check.cwd ?? '')) check.cwd = defaultCwd;
    checks.push(check);
  }
  return checks.some((check) => MECHANICAL.includes(check.type)) ? checks : [];
}

export function gateEnabled(stateDir) {
  try { return readFileSync(join(stateDir, 'verify-gate.mode'), 'utf8').trim() !== 'off'; } catch { return true; }
}

const clip = (text, chars) => { const all = [...redact(text)]; return all.length > chars ? `${all.slice(0, chars).join('')}…` : all.join(''); };

// What the session reads when its return failed mechanically.
export function reworkText(evidence) {
  const failed = evidence.checks.filter((r) => MECHANICAL.includes(r.type) && r.status !== 'passed');
  const lines = [
    'laa-verify (Bridge) ran the acceptance checks of this requirement after your return. These mechanical checks did not pass:',
    ...failed.map((r) => `- ${r.id} [${r.type}] ${r.status}${r.exitCode !== undefined && r.exitCode !== null ? ` exit=${r.exitCode}` : ''}${r.reason ? ` (${r.reason})` : ''}${r.text ? ` — ${clip(r.text, 200)}` : ''}\n${r.output ? clip(r.output, OUTPUT_CHARS).split('\n').map((l) => `    ${l}`).join('\n') : ''}`),
    `Evidence: ${evidence.contentHash}. Fix the cause, re-run the same checks yourself, then return a new Handoff Slip.`,
  ];
  return lines.join('\n');
}

export function verificationSummary(evidence, path) {
  return {
    verdict: evidence.verdict, by: CODE_VERIFIER, contentHash: evidence.contentHash, path,
    passed: evidence.summary.passed, failed: evidence.summary.failed, errors: evidence.summary.errors, deferred: evidence.summary.deferred,
    finishedAt: evidence.finishedAt,
  };
}

// Runs one laa-verify child for a spec and resolves to the sealed evidence (or throws).
export function createVerifyRunner({ stateDir, spawnFn = spawn, node = process.execPath, cli = CLI, timeoutMs = DEFAULT_TIMEOUT_MS, env = minimalEnv() } = {}) {
  return ({ checks, sessionId, requirementId, projectId }) => new Promise((resolve, reject) => {
    const dir = join(stateDir, 'evidence', sessionId ?? 'unknown');
    mkdirSync(dir, { recursive: true, mode: 0o700 });
    const tag = `${Date.now()}-${process.pid}`;
    const spec = join(dir, `.spec-${tag}.json`);
    const out = join(dir, `.run-${tag}.json`);
    writeFileSync(spec, JSON.stringify({ checks }), { mode: 0o600 });
    const args = [cli, 'run', '--spec', spec, '--out', out, '--cwd', checks[0]?.cwd ?? homedir(),
      ...(requirementId ? ['--requirement', requirementId] : []), ...(projectId ? ['--project', projectId] : []), ...(sessionId ? ['--session', sessionId] : [])];
    let child;
    try { child = spawnFn(node, args, { env, stdio: ['ignore', 'ignore', 'pipe'] }); } catch (error) { reject(error); return; }
    let stderr = '';
    child.stderr?.on?.('data', (chunk) => { stderr = clip(stderr + chunk, 2000); });
    const timer = setTimeout(() => { try { child.kill('SIGTERM'); } catch { /* already gone */ } }, timeoutMs);
    timer.unref?.();
    child.on('error', (error) => { clearTimeout(timer); rmSync(spec, { force: true }); reject(error); });
    child.on('close', (code) => {
      clearTimeout(timer);
      rmSync(spec, { force: true });
      if (![0, 1, 2].includes(code)) { reject(new Error(`laa-verify exit ${code}: ${stderr}`)); return; }
      try {
        const evidence = JSON.parse(readFileSync(out, 'utf8'));
        if (!verifySeal(evidence).hashOk) throw new Error('evidence seal mismatch');
        const path = join(dir, `${evidence.contentHash}.json`);
        renameSync(out, path);
        resolve({ evidence, path });
      } catch (error) { reject(error); }
    });
  });
}
