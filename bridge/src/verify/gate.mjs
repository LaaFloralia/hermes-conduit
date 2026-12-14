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

import { execFile, spawn, spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, readdirSync, readFileSync, renameSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { basename, dirname, isAbsolute, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  CHECK_TYPES,
  extractFirstCommandWord,
  fromAcceptance,
  isExecutableRegularFile,
  MECHANICAL,
  SHELL_BUILTINS,
  verifySeal,
} from './laa-verify.mjs';

export const CODE_VERIFIER = 'code:laa-verify';
export const GATE_HANDLER = 'verify';
const CLI = join(dirname(fileURLToPath(import.meta.url)), '..', '..', 'bin', 'laa-verify');
const DEFAULT_TIMEOUT_MS = 30 * 60_000;
const PROBE_TIMEOUT_MS = 5_000;
const SHELL_BUILTIN_SET = new Set(SHELL_BUILTINS);
// Consecutive code reworks on one requirement before Monet decides instead.
export const MAX_CODE_REWORK = 2;
const OUTPUT_CHARS = 1200;
// The only variables a check sees: no Bridge, Monet, 1Password or provider credentials
// (acceptance commands are written by Monet and the flow, but they still run unattended).
const ENV_ALLOW = ['PATH', 'HOME', 'USER', 'LOGNAME', 'SHELL', 'LANG', 'LC_ALL', 'LC_CTYPE', 'TMPDIR', 'TZ'];
export function minimalEnv(source = process.env) {
  const out = {};
  for (const key of ENV_ALLOW) if (typeof source[key] === 'string') out[key] = source[key];
  const sysBins = new Set(['/usr/bin', '/bin', '/usr/sbin', '/sbin']);
  const caller = out.PATH ? out.PATH.split(':').filter(Boolean) : [];
  const custom = caller.filter((p) => !sysBins.has(p));
  const parts = [
    ...(out.HOME ? [`${out.HOME.replace(/\/+$/, '')}/.local/bin`] : []),
    ...custom,
    '/opt/homebrew/bin',
    '/usr/local/bin',
    ...caller,
    '/usr/bin',
    '/bin',
    '/usr/sbin',
    '/sbin',
  ].filter(Boolean);
  out.PATH = [...new Set(parts)].join(':');
  out.LAA_VERIFY_GATE = '1';
  return out;
}
// Credential-shaped strings never travel back to a session in a rework message.
const SECRET_RE = /(?:\b(?:sk|pk|rk|ghp|gho|ghs|github_pat|xox[abpr]|AKIA|AIza|ya29|op)[-_][A-Za-z0-9_\-]{12,}|\bBearer\s+[A-Za-z0-9._\-]{12,})/g;
export const redact = (text) => String(text ?? '').replace(SECRET_RE, '[redacted]');

function isExistingDir(path) {
  if (typeof path !== 'string' || !isAbsolute(path)) return false;
  try { return statSync(path).isDirectory(); } catch { return false; }
}

function isExactCaseEntry(target) {
  const name = basename(target);
  if (!name || name === '.' || name === '..') return true;
  try { return readdirSync(dirname(target)).includes(name); } catch { return true; }
}

function resolveExecutableOnPath(word, env, cwd) {
  const pathStr = typeof env?.PATH === 'string' ? env.PATH : '';
  if (!pathStr) return null;
  for (const dir of pathStr.split(':')) {
    if (!dir) continue;
    const candidate = join(dir, word);
    if (isExecutableRegularFile(candidate, { cwd, env })) return candidate;
  }
  return null;
}

function execProbeAsync(execFileFn, cmd, args, { cwd, env }) {
  return new Promise((resolve) => {
    try {
      execFileFn(cmd, args, { cwd, env, encoding: 'utf8', timeout: PROBE_TIMEOUT_MS }, (error, stdout, stderr) => {
        if (!error) {
          resolve({ status: 0, stdout: stdout ?? '', stderr: stderr ?? '', error: null });
          return;
        }
        if (typeof error.code === 'number') {
          resolve({ status: error.code, stdout: stdout ?? '', stderr: stderr ?? '', error: null });
          return;
        }
        resolve({ status: null, stdout: stdout ?? '', stderr: stderr ?? '', error });
      });
    } catch (error) {
      resolve({ status: null, stdout: '', stderr: '', error });
    }
  });
}

// Environment probes for legacy string command candidates:
// (a) `/bin/sh -n -c <run>` must exit 0, else human (shell_syntax);
// (b) first command word after leading `!` and VAR=value assignments must be a
//     shell keyword/builtin, an executable regular file (when containing '/'),
//     or resolve via `command -v` in the gate env, else human (first_word_not_executable).
// If a probe itself cannot run, keep the check as a command.
export function probeCommandCheck(run, { cwd = homedir(), env = minimalEnv(), probe = spawnSync } = {}) {
  const runProbe = (cmd, args, probeEnv) => {
    try {
      return probe(cmd, args, { cwd, env: probeEnv, encoding: 'utf8', timeout: PROBE_TIMEOUT_MS });
    } catch {
      return null;
    }
  };
  const syntax = runProbe('/bin/sh', ['-n', '-c', run], env);
  if (!syntax || syntax.error || syntax.status === null || syntax.status === undefined) {
    return { ok: true, reason: null };
  }
  if (syntax.status !== 0) return { ok: false, reason: 'shell_syntax' };

  const { word, extraPaths } = extractFirstCommandWord(run);
  if (!word) return { ok: false, reason: 'first_word_not_executable' };
  if (SHELL_BUILTIN_SET.has(word)) return { ok: true, reason: null };
  if (word.includes('/')) {
    return isExecutableRegularFile(word, { cwd, env })
      ? { ok: true, reason: null }
      : { ok: false, reason: 'first_word_not_executable' };
  }

  const probeEnv = extraPaths.length
    ? { ...env, PATH: [...extraPaths, env?.PATH].filter(Boolean).join(':') }
    : env;
  if (probe === spawnSync && resolveExecutableOnPath(word, probeEnv, cwd)) {
    return { ok: true, reason: null };
  }
  const lookup = runProbe('/bin/sh', ['-c', 'command -v -- "$1"', '_', word], probeEnv);
  if (!lookup || lookup.error || lookup.status === null || lookup.status === undefined) {
    return { ok: true, reason: null };
  }
  if (lookup.status !== 0) return { ok: false, reason: 'first_word_not_executable' };
  const resolved = String(lookup.stdout ?? '').trim();
  if (resolved.startsWith('/') && !isExactCaseEntry(resolved)) {
    return { ok: false, reason: 'first_word_not_executable' };
  }
  return { ok: true, reason: null };
}

export async function probeCommandCheckAsync(run, { cwd = homedir(), env = minimalEnv(), execFileFn = execFile } = {}) {
  const syntax = await execProbeAsync(execFileFn, '/bin/sh', ['-n', '-c', run], { cwd, env });
  if (!syntax || syntax.error || syntax.status === null || syntax.status === undefined) {
    return { ok: true, reason: null };
  }
  if (syntax.status !== 0) return { ok: false, reason: 'shell_syntax' };

  const { word, extraPaths } = extractFirstCommandWord(run);
  if (!word) return { ok: false, reason: 'first_word_not_executable' };
  if (SHELL_BUILTIN_SET.has(word)) return { ok: true, reason: null };
  if (word.includes('/')) {
    return isExecutableRegularFile(word, { cwd, env })
      ? { ok: true, reason: null }
      : { ok: false, reason: 'first_word_not_executable' };
  }

  const probeEnv = extraPaths.length
    ? { ...env, PATH: [...extraPaths, env?.PATH].filter(Boolean).join(':') }
    : env;
  if (execFileFn === execFile && resolveExecutableOnPath(word, probeEnv, cwd)) {
    return { ok: true, reason: null };
  }
  const lookup = await execProbeAsync(execFileFn, '/bin/sh', ['-c', 'command -v -- "$1"', '_', word], { cwd, env: probeEnv });
  if (!lookup || lookup.error || lookup.status === null || lookup.status === undefined) {
    return { ok: true, reason: null };
  }
  if (lookup.status !== 0) return { ok: false, reason: 'first_word_not_executable' };
  const resolved = String(lookup.stdout ?? '').trim();
  if (resolved.startsWith('/') && !isExactCaseEntry(resolved)) {
    return { ok: false, reason: 'first_word_not_executable' };
  }
  return { ok: true, reason: null };
}

// Fast pure-JS lexical pre-check (zero subprocesses): returns true iff the
// requirement holds at least one typed mechanical item or legacy command candidate.
export function hasGateCandidate(requirement) {
  if (!requirement || ['completed'].includes(requirement.status) || requirement.withdrawnAt) return false;
  const items = Array.isArray(requirement.acceptance) ? requirement.acceptance : [];
  for (const item of items) {
    try {
      const check = fromAcceptance(item);
      if (MECHANICAL.includes(check.type)) return true;
    } catch { /* ignore malformed item */ }
  }
  return false;
}

// The checks laa-verify can run for a requirement: typed mechanical items, or a
// legacy free-form `check` that passes lexical and environment probes (prose
// and non-executable strings become human_visual with deferReason).
export function gateChecks(requirement, options = {}) {
  const { home = homedir(), cwd = null, repo = null, env = minimalEnv(), probe = spawnSync } = options ?? {};
  if (!requirement || ['completed'].includes(requirement.status) || requirement.withdrawnAt) return [];
  const items = Array.isArray(requirement.acceptance) ? requirement.acceptance : [];
  const defaultCwd = isAbsolute(requirement.verifyCwd ?? '') ? requirement.verifyCwd
    : isExistingDir(cwd) ? cwd
    : isExistingDir(repo) ? repo
    : home;
  const checks = [];
  for (const item of items) {
    const isTyped = Boolean(item && CHECK_TYPES.includes(item.type));
    let check;
    try { check = fromAcceptance(item); } catch { continue; }
    if (!isAbsolute(check.cwd ?? '')) check.cwd = defaultCwd;
    if (!isTyped && check.type === 'command') {
      const probed = probeCommandCheck(check.run, { cwd: check.cwd, env, probe });
      if (!probed.ok) {
        check = {
          id: check.id,
          type: 'human_visual',
          text: check.text ?? null,
          check: check.run,
          deferReason: probed.reason,
          cwd: check.cwd,
        };
      }
    }
    checks.push(check);
  }
  return checks.some((check) => MECHANICAL.includes(check.type)) ? checks : [];
}

// Non-blocking async equivalent of `gateChecks` used on the live Bridge event loop.
export async function gateChecksAsync(requirement, options = {}) {
  const { home = homedir(), cwd = null, repo = null, env = minimalEnv(), execFileFn = execFile } = options ?? {};
  if (!requirement || ['completed'].includes(requirement.status) || requirement.withdrawnAt) return [];
  const items = Array.isArray(requirement.acceptance) ? requirement.acceptance : [];
  const defaultCwd = isAbsolute(requirement.verifyCwd ?? '') ? requirement.verifyCwd
    : isExistingDir(cwd) ? cwd
    : isExistingDir(repo) ? repo
    : home;
  const checks = [];
  for (const item of items) {
    const isTyped = Boolean(item && CHECK_TYPES.includes(item.type));
    let check;
    try { check = fromAcceptance(item); } catch { continue; }
    if (!isAbsolute(check.cwd ?? '')) check.cwd = defaultCwd;
    if (!isTyped && check.type === 'command') {
      const probed = await probeCommandCheckAsync(check.run, { cwd: check.cwd, env, execFileFn });
      if (!probed.ok) {
        check = {
          id: check.id,
          type: 'human_visual',
          text: check.text ?? null,
          check: check.run,
          deferReason: probed.reason,
          cwd: check.cwd,
        };
      }
    }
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
    ...failed.map((r) => {
      const harnessNote = (r.exitCode === 126 || r.exitCode === 127)
        ? ' — the harness could not run this command (not found / not executable)'
        : '';
      const header = `- ${r.id} [${r.type}] ${r.status}${r.exitCode !== undefined && r.exitCode !== null ? ` exit=${r.exitCode}` : ''}${r.reason ? ` (${r.reason})` : ''}${harnessNote}${r.text ? ` — ${clip(r.text, 200)}` : ''}`;
      const body = r.output ? `\n${clip(r.output, OUTPUT_CHARS).split('\n').map((l) => `    ${l}`).join('\n')}` : '';
      return `${header}${body}`;
    }),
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
