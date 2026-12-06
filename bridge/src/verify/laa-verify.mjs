// laa-verify: the mechanical acceptance gate (Harness Phase 1-B, 1-3).
//
// Runs a requirement's acceptance checks with code, before Monet spends a turn:
//   command      — shell command; passes on the expected exit code (default 0)
//   file_exists  — path exists (optionally non-empty / min size / exact sha256)
//   ast_grep     — `ast-grep run --pattern … --json=compact`; passes on the
//                  expected match count ('none' by default: a forbidden pattern)
//   app_gate     — `laa-app-gate status|pre <app> --src <src>`; passes on exit 0
//   human_visual — never run by code; deferred to Monet / Iris
//
// The result is an evidence JSON (`verifiedBy: "code:laa-verify"`) with each
// check's exit code, output excerpt and artifact hashes, the git SHA of the
// target, and a content hash over the whole bundle (plus an HMAC when a key is
// supplied at run time). Verdict:
//   rework       — any mechanical check failed or errored (Monet is not woken)
//   needs_human  — every mechanical check passed, human_visual items remain
//   passed       — every check passed

import { spawnSync } from 'node:child_process';
import { createHash, createHmac } from 'node:crypto';
import { accessSync, constants, existsSync, readFileSync, statSync } from 'node:fs';
import { homedir } from 'node:os';
import { isAbsolute, resolve } from 'node:path';

export const EVIDENCE_SCHEMA = 1;
export const CHECK_TYPES = Object.freeze(['command', 'file_exists', 'ast_grep', 'app_gate', 'human_visual']);
export const MECHANICAL = Object.freeze(['command', 'file_exists', 'ast_grep', 'app_gate']);
const EXCERPT_CHARS = 2000;
const DEFAULT_TIMEOUT_MS = 10 * 60_000;

export const sha256 = (data) => createHash('sha256').update(data).digest('hex');

export function canonicalJson(value) {
  if (Array.isArray(value)) return `[${value.map(canonicalJson).join(',')}]`;
  if (value && typeof value === 'object') {
    return `{${Object.keys(value).filter((key) => value[key] !== undefined).sort()
      .map((key) => `${JSON.stringify(key)}:${canonicalJson(value[key])}`).join(',')}}`;
  }
  return JSON.stringify(value ?? null);
}

// Head and tail of long output: failures usually print their cause at the end.
export function excerpt(text, max = EXCERPT_CHARS) {
  const value = String(text ?? '');
  if (value.length <= max) return value;
  const half = Math.floor((max - 40) / 2);
  return `${value.slice(0, half)}\n…[${value.length - 2 * half} chars omitted]…\n${value.slice(-half)}`;
}

export function fileDigest(path) {
  try {
    const st = statSync(path);
    if (!st.isFile()) return { path, exists: true, bytes: st.size, sha256: null, kind: st.isDirectory() ? 'directory' : 'other' };
    return { path, exists: true, bytes: st.size, sha256: sha256(readFileSync(path)) };
  } catch {
    return { path, exists: false, bytes: null, sha256: null };
  }
}

export function gitState(cwd, run = spawnSync) {
  const git = (...args) => run('git', ['-C', cwd, ...args], { encoding: 'utf8', timeout: 10_000 });
  const head = git('rev-parse', 'HEAD');
  if (head.status !== 0) return { repo: null, sha: null, dirty: null };
  const top = git('rev-parse', '--show-toplevel');
  const status = git('status', '--porcelain', '--untracked-files=no');
  return { repo: top.status === 0 ? top.stdout.trim() : null, sha: head.stdout.trim(), dirty: status.status === 0 ? status.stdout.trim().length > 0 : null };
}

const JAPANESE_OUTSIDE_QUOTES_RE = /[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}ー々〆〇、。「」『』【】（）・：；！？]/u;
const PLACEHOLDER_TOKEN_RE = /<[A-Za-z][A-Za-z0-9_.-]{0,32}>/;
const ENV_ASSIGN_RE = /^[A-Za-z_][A-Za-z0-9_]*=(?:'[^']*'|"(?:\\.|[^"\\])*"|[^\s;|&]*)\s+/;
const CD_ABS_RE = /^cd\s+(?:'(\/[^']*)'|"(\/[^"]*)"|(\/\S+))\s*&&\s*/;

function stripQuoted(text) {
  let out = '';
  let i = 0;
  while (i < text.length) {
    const ch = text[i];
    if (ch === "'") {
      const end = text.indexOf("'", i + 1);
      if (end === -1) { out += text.slice(i); break; }
      i = end + 1;
      continue;
    }
    if (ch === '"') {
      let j = i + 1;
      while (j < text.length) {
        if (text[j] === '\\' && j + 1 < text.length) { j += 2; continue; }
        if (text[j] === '"') break;
        j += 1;
      }
      if (j >= text.length) { out += text.slice(i); break; }
      i = j + 1;
      continue;
    }
    out += ch;
    i += 1;
  }
  return out;
}

// A check string is runnable only when it has no Japanese outside quotes and its
// first word (after an optional `cd <abs> &&` and env assignments) is either an
// absolute executable file or resolved by `command -v`. Prose becomes human_visual.
export function isRunnableCommand(text, { env = process.env, run = spawnSync } = {}) {
  if (typeof text !== 'string') return false;
  const trimmed = text.trim();
  if (!trimmed) return false;
  if (/^LOOK:/i.test(trimmed)) return false;
  const unquoted = stripQuoted(trimmed);
  if (JAPANESE_OUTSIDE_QUOTES_RE.test(unquoted)) return false;
  if (PLACEHOLDER_TOKEN_RE.test(unquoted)) return false;
  let rest = trimmed;
  const extraPaths = [];
  const consumeEnvs = () => {
    while (ENV_ASSIGN_RE.test(rest)) {
      const match = ENV_ASSIGN_RE.exec(rest);
      const token = match[0].trim();
      if (token.startsWith('PATH=')) {
        const val = token.slice(5).replace(/^['"]|['"]$/g, '').replace(/\$PATH\b|\$\{PATH\}/g, '');
        if (val) extraPaths.push(val);
      }
      rest = rest.slice(match[0].length);
    }
  };
  consumeEnvs();
  const cdMatch = CD_ABS_RE.exec(rest);
  if (cdMatch) {
    rest = rest.slice(cdMatch[0].length);
    consumeEnvs();
  }
  const wordMatch = /^(?:'([^']*)'|"((?:\\.|[^"\\])*)"|([^\s;|&<>()]+))/.exec(rest);
  const firstWord = wordMatch ? (wordMatch[1] ?? wordMatch[2]?.replace(/\\(.)/g, '$1') ?? wordMatch[3] ?? '') : '';
  if (!firstWord) return false;
  const syntax = run('/bin/sh', ['-n', '-c', trimmed], { env, encoding: 'utf8', timeout: 5_000 });
  if (syntax.status !== 0) return false;
  if (firstWord.startsWith('/')) {
    try {
      const st = statSync(firstWord);
      if (!st.isFile()) return false;
      accessSync(firstWord, constants.X_OK);
      return true;
    } catch {
      return false;
    }
  }
  if (firstWord.includes('/')) return false;
  const homeBin = `${env?.HOME || homedir()}/.local/bin`;
  const searchPath = [...extraPaths, homeBin, env?.PATH, '/opt/homebrew/bin', '/usr/local/bin', '/usr/bin', '/bin'].filter(Boolean).join(':');
  const res = run('/bin/sh', ['-c', 'command -v -- "$1" >/dev/null 2>&1', '_', firstWord], {
    env: { ...env, PATH: searchPath },
    encoding: 'utf8',
    timeout: 5_000,
  });
  return res.status === 0;
}

// Map a stored acceptance item (projects.json today: {id, text, check, status})
// to a laa-verify check. Only runnable shell commands become `command`; prose or
// unresolvable check text becomes `human_visual` (deferred to Monet).
export function fromAcceptance(item, options = {}) {
  if (!item || typeof item.id !== 'string') throw new TypeError('acceptance item needs an id');
  if (CHECK_TYPES.includes(item.type)) return { ...item };
  if (typeof item.check === 'string' && item.check.trim() && isRunnableCommand(item.check, options)) {
    return { id: item.id, type: 'command', run: item.check, expectExit: 0, text: item.text ?? null };
  }
  return { id: item.id, type: 'human_visual', text: item.text ?? null };
}

function validate(check) {
  if (!check || typeof check.id !== 'string' || !/^[A-Za-z0-9_-]{1,24}$/.test(check.id)) throw new TypeError('each check needs an id of 1-24 letters, digits, _ or -');
  if (!CHECK_TYPES.includes(check.type)) throw new TypeError(`check ${check.id}: type must be one of ${CHECK_TYPES.join(', ')}`);
  if (check.type === 'command' && (typeof check.run !== 'string' || !check.run.trim())) throw new TypeError(`check ${check.id}: command needs run`);
  if (check.type === 'file_exists' && (typeof check.path !== 'string' || !check.path)) throw new TypeError(`check ${check.id}: file_exists needs path`);
  if (check.type === 'ast_grep' && (typeof check.pattern !== 'string' || typeof check.lang !== 'string')) throw new TypeError(`check ${check.id}: ast_grep needs pattern and lang`);
  if (check.type === 'app_gate' && (typeof check.app !== 'string' || typeof check.src !== 'string')) throw new TypeError(`check ${check.id}: app_gate needs app and src`);
}

function spawnResult(proc, started) {
  const timedOut = proc.error?.code === 'ETIMEDOUT' || proc.signal === 'SIGTERM' && proc.status === null;
  return {
    exitCode: proc.status,
    signal: proc.signal ?? null,
    timedOut,
    spawnError: proc.error && !timedOut ? String(proc.error.code ?? proc.error.message) : null,
    durationMs: Date.now() - started,
    stdout: proc.stdout ?? '',
    stderr: proc.stderr ?? '',
  };
}

function artifactsOf(check, cwd) {
  return (Array.isArray(check.artifacts) ? check.artifacts : []).map((path) => fileDigest(isAbsolute(path) ? path : resolve(cwd, path)));
}

function runCheck(check, { cwd, env, run, bins, timeoutMs }) {
  validate(check);
  const base = { id: check.id, type: check.type, text: check.text ?? null };
  const checkCwd = check.cwd ? resolve(cwd, check.cwd) : cwd;
  const timeout = Number.isInteger(check.timeoutMs) ? check.timeoutMs : timeoutMs;
  const started = Date.now();

  if (check.type === 'human_visual') return { ...base, status: 'deferred', reason: 'needs a person (Monet / Iris)', artifacts: artifactsOf(check, checkCwd) };

  if (check.type === 'file_exists') {
    const path = isAbsolute(check.path) ? check.path : resolve(checkCwd, check.path);
    const digest = fileDigest(path);
    const minBytes = Number.isInteger(check.minBytes) ? check.minBytes : (check.nonEmpty === false ? 0 : 1);
    const problems = [];
    if (!digest.exists) problems.push('missing');
    else if (digest.bytes !== null && digest.kind !== 'directory' && digest.bytes < minBytes) problems.push(`smaller than ${minBytes} bytes`);
    if (digest.exists && check.sha256 && digest.sha256 !== check.sha256) problems.push('sha256 differs');
    return { ...base, status: problems.length ? 'failed' : 'passed', durationMs: Date.now() - started, output: problems.join('; ') || 'ok', artifacts: [digest] };
  }

  let proc;
  let expected = check.expectExit ?? 0;
  if (check.type === 'command') {
    proc = spawnResult(run('/bin/sh', ['-c', check.run], { cwd: checkCwd, env, encoding: 'utf8', timeout, maxBuffer: 32 * 1024 * 1024 }), started);
  } else if (check.type === 'ast_grep') {
    const paths = Array.isArray(check.paths) && check.paths.length ? check.paths : ['.'];
    proc = spawnResult(run(bins.astGrep, ['run', '--pattern', check.pattern, '--lang', check.lang, '--json=compact', ...paths],
      { cwd: checkCwd, env, encoding: 'utf8', timeout, maxBuffer: 64 * 1024 * 1024 }), started);
    if (proc.exitCode === 0 || proc.exitCode === 1) {
      let matches;
      try { matches = JSON.parse(proc.stdout || '[]'); } catch { matches = null; }
      if (!Array.isArray(matches)) {
        return { ...base, status: 'error', exitCode: proc.exitCode, durationMs: proc.durationMs, output: excerpt(`unparseable ast-grep output\n${proc.stdout}\n${proc.stderr}`) };
      }
      const expect = check.expect ?? 'none';
      const ok = expect === 'none' ? matches.length === 0 : expect === 'some' ? matches.length > 0 : matches.length === Number(expect);
      const where = matches.slice(0, 20).map((m) => `${m.file}:${(m.range?.start?.line ?? 0) + 1}: ${String(m.lines ?? m.text ?? '').trim()}`).join('\n');
      return { ...base, status: ok ? 'passed' : 'failed', exitCode: proc.exitCode, matches: matches.length, expect, durationMs: proc.durationMs,
        output: excerpt(where || `${matches.length} matches`) };
    }
  } else if (check.type === 'app_gate') {
    // `status` reads the recorded verdict for the SHA; `pre` runs the gate (build slot, minutes).
    const stage = check.stage === 'pre' ? 'pre' : 'status';
    const args = [stage, check.app, '--src', check.src, ...(stage === 'status' && check.sha ? ['--sha', check.sha] : [])];
    proc = spawnResult(run(bins.appGate, args, { cwd: checkCwd, env, encoding: 'utf8', timeout: check.timeoutMs ?? 60 * 60_000, maxBuffer: 32 * 1024 * 1024 }), started);
    expected = 0;
  }

  const output = excerpt([proc.stdout, proc.stderr].filter(Boolean).join(proc.stdout && proc.stderr ? '\n--- stderr ---\n' : ''));
  if (proc.timedOut) return { ...base, status: 'error', reason: 'timeout', exitCode: proc.exitCode, durationMs: proc.durationMs, output };
  if (proc.spawnError) return { ...base, status: 'error', reason: `spawn:${proc.spawnError}`, exitCode: null, durationMs: proc.durationMs, output };
  return { ...base, status: proc.exitCode === expected ? 'passed' : 'failed', exitCode: proc.exitCode, expectExit: expected, durationMs: proc.durationMs,
    output, artifacts: artifactsOf(check, checkCwd) };
}

export function verdictOf(results) {
  if (results.some((r) => MECHANICAL.includes(r.type) && r.status !== 'passed')) return 'rework';
  if (results.some((r) => r.status === 'deferred')) return 'needs_human';
  return 'passed';
}

export function runChecks(checks, {
  cwd = process.cwd(),
  env = process.env,
  requirementId = null,
  projectId = null,
  sessionId = null,
  hmacKey = null,
  now = () => new Date(),
  run = spawnSync,
  bins = {},
  timeoutMs = DEFAULT_TIMEOUT_MS,
  stopOnFailure = false,
} = {}) {
  if (!Array.isArray(checks) || checks.length === 0) throw new TypeError('at least one check is required');
  const ids = checks.map((check) => check?.id);
  if (new Set(ids).size !== ids.length) throw new TypeError('check ids must be distinct');
  checks.forEach(validate);
  const resolvedBins = { astGrep: bins.astGrep ?? 'ast-grep', appGate: bins.appGate ?? 'laa-app-gate' };
  const startedAt = now().toISOString();
  const git = gitState(cwd, run);
  const results = [];
  for (const check of checks) {
    if (stopOnFailure && results.some((r) => MECHANICAL.includes(r.type) && r.status !== 'passed') && MECHANICAL.includes(check.type)) {
      results.push({ id: check.id, type: check.type, text: check.text ?? null, status: 'skipped', reason: 'an earlier mechanical check failed' });
      continue;
    }
    results.push(runCheck(check, { cwd, env, run, bins: resolvedBins, timeoutMs }));
  }
  const evidence = {
    schema: EVIDENCE_SCHEMA,
    verifiedBy: 'code:laa-verify',
    projectId,
    requirementId,
    sessionId,
    cwd,
    git,
    startedAt,
    finishedAt: now().toISOString(),
    verdict: verdictOf(results),
    summary: {
      mechanical: results.filter((r) => MECHANICAL.includes(r.type)).length,
      passed: results.filter((r) => r.status === 'passed').length,
      failed: results.filter((r) => r.status === 'failed').map((r) => r.id),
      errors: results.filter((r) => r.status === 'error').map((r) => r.id),
      deferred: results.filter((r) => r.status === 'deferred').map((r) => r.id),
    },
    checks: results,
  };
  return seal(evidence, hmacKey);
}

// contentHash covers every field except the hash and signature themselves, so
// any later edit of the bundle is detectable.
export function seal(evidence, hmacKey = null) {
  const { contentHash: _h, signature: _s, ...body } = evidence;
  const canonical = canonicalJson(body);
  return {
    ...body,
    contentHash: sha256(canonical),
    signature: hmacKey ? { alg: 'HMAC-SHA256', value: createHmac('sha256', hmacKey).update(canonical).digest('hex') } : null,
  };
}

export function verifySeal(evidence, hmacKey = null) {
  const resealed = seal(evidence, hmacKey);
  const hashOk = resealed.contentHash === evidence.contentHash;
  const signatureOk = hmacKey ? resealed.signature?.value === evidence.signature?.value : null;
  return { hashOk, signatureOk };
}

// What the requirement record keeps after a run: acceptance statuses updated
// from the evidence, and the completion fields only when nothing is left to a person.
export function acceptancePatch(acceptance, evidence, iso = evidence.finishedAt) {
  const byId = new Map(evidence.checks.map((r) => [r.id, r]));
  const next = acceptance.map((item) => {
    const r = byId.get(item.id);
    if (!r || r.status === 'deferred' || r.status === 'skipped') return item;
    const status = r.status === 'passed' ? 'passed' : 'failed';
    const note = `laa-verify ${r.status}${r.exitCode !== undefined && r.exitCode !== null ? ` exit=${r.exitCode}` : ''} ${evidence.contentHash.slice(0, 12)}`;
    return { ...item, status, note: note.slice(0, 200), checkedAt: iso };
  });
  return {
    acceptance: next,
    ...(evidence.verdict === 'passed' ? { status: 'completed', verifiedBy: 'code:laa-verify', note: `laa-verify passed ${evidence.contentHash.slice(0, 12)}` } : {}),
  };
}

export function loadSpec(path) {
  if (!existsSync(path)) throw new Error(`spec not found: ${path}`);
  const raw = JSON.parse(readFileSync(path, 'utf8'));
  const checks = Array.isArray(raw) ? raw : Array.isArray(raw.checks) ? raw.checks : Array.isArray(raw.acceptance) ? raw.acceptance.map(fromAcceptance) : null;
  if (!checks) throw new Error('spec must be an array of checks or {checks:[…]} or {acceptance:[…]}');
  return { checks: checks.map((c) => (CHECK_TYPES.includes(c.type) ? c : fromAcceptance(c))), meta: Array.isArray(raw) ? {} : raw };
}
