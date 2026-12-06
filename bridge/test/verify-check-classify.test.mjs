import { test } from 'node:test';
import assert from 'node:assert/strict';
import { gateChecks, minimalEnv } from '../src/verify/gate.mjs';
import { fromAcceptance, isRunnableCommand } from '../src/verify/laa-verify.mjs';

test('verify check classification table (real evidence-derived cases)', () => {
  const env = minimalEnv({ HOME: '/Users/laa', PATH: '/usr/bin:/bin' });

  const runnable = [
    'true',
    'test -d bridge',
    "grep -q '古' /etc/hosts",
    'cd /Users/laa/dev/hermes-conduit && git status --short',
    'ENV_FLAG=1 test -f /etc/hosts',
    '/bin/sh -c "exit 0"',
  ];
  for (const cmd of runnable) {
    assert.equal(isRunnableCommand(cmd, { env }), true, `expected command: ${cmd}`);
    assert.equal(fromAcceptance({ id: 'c1', check: cmd }, { env }).type, 'command', cmd);
  }

  const nonRunnable = [
    '',
    '   ',
    'LOOK: All Staffヘッダーに社員名と役職が表示されている',
    '記述を読む',
    'Inspect the report and confirm',
    'Confirm visually on iPhone 375pt width',
    'laa-offload verify <theme> --target ultra',
    'bridge/src/flow/requirement-flow.json',
    'for p in a; do echo (broken',
    'nonexistent_command_xyz_12345 --flag',
  ];
  for (const prose of nonRunnable) {
    assert.equal(isRunnableCommand(prose, { env }), false, `expected human_visual: ${prose}`);
    assert.equal(fromAcceptance({ id: 'c2', check: prose }, { env }).type, 'human_visual', prose);
  }
});

test('gateChecks honors explicit cwd and classifies mixed prose/command acceptance items', () => {
  const checks = gateChecks({
    status: 'in_progress',
    acceptance: [
      { id: 'a1', check: 'test -d bridge' },
      { id: 'a2', check: '記述を読む' },
      { id: 'a3', check: 'Inspect the report and confirm' },
      { id: 'a4', check: "grep -q '古' /etc/hosts" },
      { id: 'a5', check: 'LOOK: 実画面で表示を確認' },
    ],
  }, { cwd: '/Users/laa/dev/hermes-conduit' });

  assert.deepEqual(
    checks.map((c) => c.type),
    ['command', 'human_visual', 'human_visual', 'command', 'human_visual'],
  );
  assert.equal(checks[0].cwd, '/Users/laa/dev/hermes-conduit');
});
