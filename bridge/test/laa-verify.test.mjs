import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { chmodSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { acceptancePatch, excerpt, fromAcceptance, runChecks, seal, sha256, verdictOf, verifySeal } from '../src/verify/laa-verify.mjs';

const BIN = new URL('../bin/laa-verify', import.meta.url).pathname;

function repo() {
  const dir = mkdtempSync(join(tmpdir(), 'laa-verify-'));
  const git = (...args) => spawnSync('git', ['-C', dir, ...args], { encoding: 'utf8' });
  git('init', '-q');
  git('config', 'user.email', 'test@example.invalid');
  git('config', 'user.name', 'test');
  writeFileSync(join(dir, 'app.js'), 'export const a = 1;\nconsole.log(a);\n');
  writeFileSync(join(dir, 'report.json'), '{"ok":true}\n');
  git('add', '.');
  git('commit', '-q', '-m', 'init');
  return { dir, head: git('rev-parse', 'HEAD').stdout.trim() };
}

test('command checks pass on the expected exit code, record run (clipped to 600 chars) and output excerpt; git SHA and artifact hashes are recorded', () => {
  const { dir, head } = repo();
  try {
    const longCmd = `echo ${'x'.repeat(700)}`;
    const evidence = runChecks([
      { id: 'c1', type: 'command', run: 'echo hello; exit 0', artifacts: ['report.json'] },
      { id: 'c2', type: 'command', run: 'echo boom >&2; exit 3', expectExit: 3 },
      { id: 'c3', type: 'command', run: longCmd },
    ], { cwd: dir, requirementId: 'req_1', sessionId: 'ses_1' });
    assert.equal(evidence.verdict, 'passed');
    assert.equal(evidence.verifiedBy, 'code:laa-verify');
    assert.equal(evidence.git.sha, head);
    assert.equal(evidence.git.dirty, false);
    assert.equal(evidence.checks[0].exitCode, 0);
    assert.equal(evidence.checks[0].run, 'echo hello; exit 0');
    assert.match(evidence.checks[0].output, /hello/);
    assert.equal(evidence.checks[0].artifacts[0].sha256, sha256(readFileSync(join(dir, 'report.json'))));
    assert.equal(evidence.checks[1].run, 'echo boom >&2; exit 3');
    assert.match(evidence.checks[1].output, /boom/);
    assert.equal([...evidence.checks[2].run].length, 600);
    assert.ok(evidence.checks[2].run.endsWith('…'));
    assert.match(evidence.contentHash, /^[0-9a-f]{64}$/);
    assert.equal(verifySeal(evidence).hashOk, true);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('a failing mechanical check means rework; human_visual alone leaves needs_human', () => {
  const { dir } = repo();
  try {
    const failed = runChecks([{ id: 'c1', type: 'command', run: 'exit 1' }, { id: 'v1', type: 'human_visual', text: 'looks right' }], { cwd: dir });
    assert.equal(failed.verdict, 'rework');
    assert.deepEqual(failed.summary.failed, ['c1']);
    const human = runChecks([{ id: 'c1', type: 'command', run: 'true' }, { id: 'v1', type: 'human_visual' }], { cwd: dir });
    assert.equal(human.verdict, 'needs_human');
    assert.deepEqual(human.summary.deferred, ['v1']);
    const stopped = runChecks([{ id: 'c1', type: 'command', run: 'false' }, { id: 'c2', type: 'command', run: 'touch ran' }], { cwd: dir, stopOnFailure: true });
    assert.equal(stopped.checks[1].status, 'skipped');
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('file_exists checks presence, size and optional sha256', () => {
  const { dir } = repo();
  try {
    writeFileSync(join(dir, 'empty.txt'), '');
    const digest = sha256(readFileSync(join(dir, 'report.json')));
    const evidence = runChecks([
      { id: 'f1', type: 'file_exists', path: 'report.json', sha256: digest },
      { id: 'f2', type: 'file_exists', path: 'missing.txt' },
      { id: 'f3', type: 'file_exists', path: 'empty.txt' },
      { id: 'f4', type: 'file_exists', path: 'report.json', sha256: '0'.repeat(64) },
    ], { cwd: dir });
    assert.deepEqual(evidence.checks.map((c) => c.status), ['passed', 'failed', 'failed', 'failed']);
    assert.equal(evidence.checks[0].artifacts[0].sha256, digest);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('ast_grep counts matches with the real binary when installed, and through an injected runner otherwise', () => {
  const { dir } = repo();
  try {
    const installed = spawnSync('ast-grep', ['--version'], { encoding: 'utf8' }).status === 0;
    if (installed) {
      const evidence = runChecks([
        { id: 'g1', type: 'ast_grep', pattern: 'console.log($A)', lang: 'js', paths: ['app.js'], expect: 'none' },
        { id: 'g2', type: 'ast_grep', pattern: 'console.log($A)', lang: 'js', paths: ['app.js'], expect: 1 },
        { id: 'g3', type: 'ast_grep', pattern: 'debugger', lang: 'js', expect: 'none' },
      ], { cwd: dir });
      assert.deepEqual(evidence.checks.map((c) => [c.status, c.matches]), [['failed', 1], ['passed', 1], ['passed', 0]]);
      assert.match(evidence.checks[0].output, /app\.js:2: console\.log\(a\);/);
    }
    const fake = (cmd, args, opts) => (cmd === 'fake-sg'
      ? { status: 0, stdout: JSON.stringify([{ file: 'x.js', range: { start: { line: 0 } }, lines: 'x' }]), stderr: '' }
      : spawnSync(cmd, args, opts));
    const injected = runChecks([{ id: 'g1', type: 'ast_grep', pattern: 'x', lang: 'js', expect: 'some' }], { cwd: dir, run: fake, bins: { astGrep: 'fake-sg' } });
    assert.equal(injected.checks[0].status, 'passed');
    const missing = runChecks([{ id: 'g1', type: 'ast_grep', pattern: 'x', lang: 'js' }], { cwd: dir, bins: { astGrep: join(dir, 'no-such-binary') } });
    assert.equal(missing.checks[0].status, 'error');
    assert.equal(missing.verdict, 'rework');
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('app_gate runs laa-app-gate status for the SHA by default and judges by exit code', () => {
  const { dir, head } = repo();
  try {
    const gate = join(dir, 'fake-gate');
    writeFileSync(gate, '#!/bin/sh\necho "$@"\n[ "$1" = status ] && exit 0\nexit 5\n');
    chmodSync(gate, 0o755);
    const evidence = runChecks([
      { id: 'g1', type: 'app_gate', app: 'hortensia', src: dir, sha: head },
      { id: 'g2', type: 'app_gate', app: 'hortensia', src: dir, stage: 'pre' },
    ], { cwd: dir, bins: { appGate: gate } });
    assert.equal(evidence.checks[0].status, 'passed');
    assert.match(evidence.checks[0].output, new RegExp(`status hortensia --src .* --sha ${head}`));
    assert.equal(evidence.checks[1].status, 'failed');
    assert.equal(evidence.checks[1].exitCode, 5);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('timeouts are errors, not passes', () => {
  const { dir } = repo();
  try {
    const evidence = runChecks([{ id: 't1', type: 'command', run: 'sleep 5', timeoutMs: 200 }], { cwd: dir });
    assert.equal(evidence.checks[0].status, 'error');
    assert.equal(evidence.checks[0].reason, 'timeout');
    assert.equal(evidence.verdict, 'rework');
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('content hash and HMAC detect any edit of the evidence', () => {
  const { dir } = repo();
  try {
    const evidence = runChecks([{ id: 'c1', type: 'command', run: 'true' }], { cwd: dir, hmacKey: 'k' });
    assert.equal(evidence.signature.alg, 'HMAC-SHA256');
    assert.deepEqual(verifySeal(evidence, 'k'), { hashOk: true, signatureOk: true });
    const forged = { ...evidence, verdict: 'passed', checks: [{ ...evidence.checks[0], exitCode: 0, output: 'edited' }] };
    assert.equal(verifySeal(forged, 'k').hashOk, false);
    const resealedWithoutKey = seal(forged);
    assert.equal(verifySeal(resealedWithoutKey, 'k').signatureOk, false);
    // Key order does not change the hash.
    const reordered = Object.fromEntries(Object.entries(evidence).reverse());
    assert.equal(verifySeal(reordered, 'k').hashOk, true);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('legacy acceptance items map to command / human_visual and the patch completes only a passed run', () => {
  assert.deepEqual(fromAcceptance({ id: 'a1', text: 't', check: 'test -s x', status: 'open' }), { id: 'a1', type: 'command', run: 'test -s x', expectExit: 0, text: 't' });
  assert.deepEqual(fromAcceptance({ id: 'a2', text: 'looks right', check: null }), { id: 'a2', type: 'human_visual', text: 'looks right' });
  const acceptance = [{ id: 'a1', text: 't', check: 'true', status: 'open' }, { id: 'a2', text: 'v', check: null, status: 'open' }];
  const { dir } = repo();
  try {
    const evidence = runChecks(acceptance.map(fromAcceptance), { cwd: dir });
    const patch = acceptancePatch(acceptance, evidence);
    assert.equal(patch.acceptance[0].status, 'passed');
    assert.equal(patch.acceptance[1].status, 'open');
    assert.equal(patch.status, undefined, 'needs_human does not complete');
    const full = acceptancePatch([acceptance[0]], runChecks([fromAcceptance(acceptance[0])], { cwd: dir }));
    assert.equal(full.status, 'completed');
    assert.equal(full.verifiedBy, 'code:laa-verify');
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('verdict, excerpt and validation edge cases', () => {
  assert.equal(verdictOf([]), 'passed');
  assert.equal(excerpt('x'.repeat(5000)).length < 2100, true);
  assert.match(excerpt(`${'a'.repeat(3000)}TAIL`), /TAIL$/);
  assert.throws(() => runChecks([]), /at least one/);
  assert.throws(() => runChecks([{ id: 'a', type: 'command', run: 'true' }, { id: 'a', type: 'command', run: 'true' }]), /distinct/);
  assert.throws(() => runChecks([{ id: 'a', type: 'nope' }]), /type must be/);
});

test('CLI exit codes: 0 passed, 2 needs_human, 1 rework, 3 seal mismatch', () => {
  const { dir } = repo();
  try {
    const spec = (checks) => { const p = join(dir, `spec-${Math.random().toString(16).slice(2)}.json`); writeFileSync(p, JSON.stringify({ checks })); return p; };
    const run = (...args) => spawnSync(process.execPath, [BIN, ...args], { encoding: 'utf8', env: { ...process.env, LAA_VERIFY_HMAC_KEY: '' } });
    const out = join(dir, 'evidence.json');
    assert.equal(run('run', '--spec', spec([{ id: 'c1', type: 'command', run: 'true' }]), '--cwd', dir, '--out', out).status, 0);
    assert.equal(JSON.parse(readFileSync(out, 'utf8')).verdict, 'passed');
    assert.equal(run('check-seal', out).status, 0);
    const edited = JSON.parse(readFileSync(out, 'utf8'));
    edited.checks[0].exitCode = 9;
    writeFileSync(out, JSON.stringify(edited));
    assert.equal(run('check-seal', out).status, 3);
    assert.equal(run('run', '--spec', spec([{ id: 'v1', type: 'human_visual' }]), '--cwd', dir).status, 2);
    assert.equal(run('run', '--spec', spec([{ id: 'c1', type: 'command', run: 'false' }]), '--cwd', dir).status, 1);
    assert.equal(run('bogus').status, 64);
    const projects = join(dir, 'projects.json');
    writeFileSync(projects, JSON.stringify({ projects: { prj_a: { id: 'prj_a', requirements: [{ id: 'req_1', acceptance: [{ id: 'a1', text: 't', check: 'test -s report.json', status: 'open' }] }] } } }));
    const req = run('requirement', '--projects', projects, '--id', 'req_1', '--cwd', dir);
    assert.equal(req.status, 0);
    assert.equal(JSON.parse(req.stdout).verdict, 'passed');
  } finally { rmSync(dir, { recursive: true, force: true }); }
});
