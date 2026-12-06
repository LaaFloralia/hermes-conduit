import { test } from 'node:test';
import assert from 'node:assert/strict';
import { chmodSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { gateChecks, minimalEnv, probeCommandCheck } from '../src/verify/gate.mjs';
import { classifyAcceptanceCheck, fromAcceptance, isRunnableCommand, runChecks } from '../src/verify/laa-verify.mjs';

test('real evidence fixture table: prose/non-commands are deferred and real commands stay command', () => {
  const env = minimalEnv({ HOME: '/Users/laa', PATH: '/usr/bin:/bin:/usr/sbin:/sbin' });

  const mustDefer = [
    { check: 'a6と同じコマンドが終了コード0で、出力に', expectedReason: 'prose_outside_quotes' },
    { check: 'git diff master --stat に Package.resolved・新規依存の変更がないこと', expectedReason: 'prose_outside_quotes' },
    { check: 'npm run lint && npm run build の終了コード0', expectedReason: 'prose_outside_quotes' },
    { check: 'python3 /Users/laa/hq/harness/models.py --check  → どちらも models: OK', expectedReason: 'prose_outside_quotes' },
    { check: '*voice-after*.jsonl の heavy_request ケース全runで', expectedReason: 'prose_outside_quotes' },
    { check: 'Inspect /Users/laa/work/x/REPORT.md, comparison.json', expectedReason: 'first_word_not_executable' },
    { check: 'npm run -s test:atelier in /Users/laa/dev/hp (pass). lib/plates.ts: 3 slots', expectedReason: 'shell_syntax' },
    { check: '/Users/laa/hq/logs/build-route-20261206.md', expectedReason: 'first_word_not_executable' },
    { check: 'recovery/ledger.json', expectedReason: 'first_word_not_executable' },
    { check: 'LOOK: check the screen', expectedReason: 'marked_human' },
    { check: '目視: 画面を確認', expectedReason: 'marked_human' },
  ];

  const mustStayCommand = [
    'cd /Users/laa/dev/magnolia && pnpm test && pnpm typecheck',
    'test -s /tmp/x.json && ls /tmp/*.png | wc -l',
    "grep -n '古典彫刻' /Users/laa/dev/hp/PROJECT-RULES.md",
    'for r in /Users/laa/hq /Users/laa/dev; do git -C $r rev-parse HEAD; done',
    'U=https://example.invalid/x; curl -sI $U',
    '! grep -q forbidden /Users/laa/hq/AGENTS.md',
    'laa-app-gate status hortensia --src /Users/laa/dev/hermes-conduit',
  ];

  const acceptance = [
    ...mustDefer.map((row, idx) => ({ id: `d${idx + 1}`, text: `defer ${idx + 1}`, check: row.check })),
    ...mustStayCommand.map((cmd, idx) => ({ id: `c${idx + 1}`, text: `cmd ${idx + 1}`, check: cmd })),
  ];

  const checks = gateChecks({ status: 'in_progress', acceptance }, { cwd: '/Users/laa/dev/hermes-conduit', env });
  const byId = new Map(checks.map((c) => [c.id, c]));

  for (const [idx, row] of mustDefer.entries()) {
    const c = byId.get(`d${idx + 1}`);
    assert.equal(c.type, 'human_visual', `expected deferred human_visual for: ${row.check}`);
    assert.equal(c.deferReason, row.expectedReason, `unexpected deferReason for: ${row.check}`);
    assert.equal(c.check, row.check);
    assert.equal(isRunnableCommand(row.check, { env, cwd: '/Users/laa/dev/hermes-conduit' }), false, `isRunnableCommand false: ${row.check}`);
  }

  for (const [idx, cmd] of mustStayCommand.entries()) {
    const c = byId.get(`c${idx + 1}`);
    assert.equal(c.type, 'command', `expected command for: ${cmd}`);
    assert.equal(c.run, cmd);
    assert.equal(isRunnableCommand(cmd, { env, cwd: '/Users/laa/dev/hermes-conduit' }), true, `isRunnableCommand true: ${cmd}`);
  }
});

test('classifyAcceptanceCheck: pure lexical rules (LOOK:/目視:, quotes with escapes, arrows, CJK)', () => {
  assert.deepEqual(classifyAcceptanceCheck('LOOK: verify header'), { kind: 'human', reason: 'marked_human' });
  assert.deepEqual(classifyAcceptanceCheck('目視: レイアウトを確認'), { kind: 'human', reason: 'marked_human' });
  assert.deepEqual(classifyAcceptanceCheck('目視：全角コロンも対象'), { kind: 'human', reason: 'marked_human' });
  assert.deepEqual(classifyAcceptanceCheck('echo ok ⇒ 0'), { kind: 'human', reason: 'prose_outside_quotes' });
  assert.deepEqual(classifyAcceptanceCheck('echo ok → 0'), { kind: 'human', reason: 'prose_outside_quotes' });
  assert.deepEqual(classifyAcceptanceCheck('node -e "console.log(\\"日本語\\" + \'テスト\')"'), { kind: 'command', reason: null });
  assert.deepEqual(classifyAcceptanceCheck("grep -n '古典彫刻' /Users/laa/dev/hp/PROJECT-RULES.md"), { kind: 'command', reason: null });
  assert.deepEqual(classifyAcceptanceCheck(''), { kind: 'human', reason: 'empty' });
  assert.deepEqual(classifyAcceptanceCheck('   '), { kind: 'human', reason: 'empty' });

  const deferred = fromAcceptance({ id: 'h1', text: '表示確認', check: 'LOOK: 確認する' });
  assert.deepEqual(deferred, {
    id: 'h1',
    type: 'human_visual',
    text: '表示確認',
    check: 'LOOK: 確認する',
    deferReason: 'marked_human',
  });
});

test('gateChecks: injectable probe, relative executable files, probe failure fallback, and macOS exact-case guard', (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'verify-classify-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const execRel = 'run-check.sh';
  const nonExecRel = 'notes.md';
  writeFileSync(join(dir, execRel), '#!/bin/sh\nexit 0\n');
  chmodSync(join(dir, execRel), 0o755);
  writeFileSync(join(dir, nonExecRel), '# notes\n');

  // Relative executable regular file vs non-executable file resolved relative to check cwd.
  const checks = gateChecks({
    status: 'in_progress',
    acceptance: [
      { id: 'a1', check: `./${execRel}` },
      { id: 'a2', check: `./${nonExecRel}` },
      { id: 'a3', check: 'Open the PNGs in /tmp/shots' },
      { id: 'a4', check: 'Read /tmp/report.md and confirm' },
    ],
  }, { cwd: dir });
  assert.deepEqual(checks.map((c) => [c.id, c.type, c.deferReason ?? null]), [
    ['a1', 'command', null],
    ['a2', 'human_visual', 'first_word_not_executable'],
    ['a3', 'human_visual', 'first_word_not_executable'],
    ['a4', 'human_visual', 'first_word_not_executable'],
  ]);

  // If a probe itself cannot run (throws or returns spawn error), keep the check as a command.
  const brokenProbe = () => ({ status: null, error: new Error('EAGAIN') });
  const throwingProbe = () => { throw new Error('spawn unavailable'); };
  assert.deepEqual(probeCommandCheck('custom_cmd --ok', { cwd: dir, probe: brokenProbe }), { ok: true, reason: null });
  assert.deepEqual(probeCommandCheck('custom_cmd --ok', { cwd: dir, probe: throwingProbe }), { ok: true, reason: null });
  const kept = gateChecks({ status: 'in_progress', acceptance: [{ id: 'a1', check: 'custom_cmd --ok' }] }, { cwd: dir, probe: brokenProbe });
  assert.equal(kept.length, 1);
  assert.equal(kept[0].type, 'command');

  // All-deferred requirement returns [] so the mechanical gate stays out of the way.
  assert.deepEqual(gateChecks({
    status: 'in_progress',
    acceptance: [
      { id: 'a1', check: 'LOOK: check visually' },
      { id: 'a2', check: 'Inspect /tmp/x.md' },
    ],
  }, { cwd: dir }), []);

  // Deferred items retain their reason in sealed evidence.
  const mixed = gateChecks({
    status: 'in_progress',
    acceptance: [
      { id: 'a1', check: 'true' },
      { id: 'a2', check: 'Inspect /tmp/x.md' },
      { id: 'a3', check: 'LOOK: visually confirm' },
    ],
  }, { cwd: dir });
  const evidence = runChecks(mixed, { cwd: dir });
  assert.equal(evidence.verdict, 'needs_human');
  assert.equal(evidence.checks[1].status, 'deferred');
  assert.equal(evidence.checks[1].deferReason, 'first_word_not_executable');
  assert.match(evidence.checks[1].reason, /first_word_not_executable/);
  assert.equal(evidence.checks[2].status, 'deferred');
  assert.equal(evidence.checks[2].deferReason, 'marked_human');
  assert.match(evidence.checks[2].reason, /marked_human/);
});
