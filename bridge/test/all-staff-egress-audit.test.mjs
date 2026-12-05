// All Staff egress audit (2026-12-06): the Bridge itself never writes automated
// reports into the All Staff group chat. Static checks over bridge/src only; no
// process, network or Bridge call is made.
//
// Findings recorded by this audit (master at the time of writing):
// - No module under bridge/src spawns or names `owner_note.py`. The only
//   `owner_note` text is `meta.laa_owner_note`, read (never written) by
//   all-staff-intake.mjs from Hermes' state.db opened `readOnly: true`.
// - No module calls `laa.groups.post` or any `groups.post`. The one group RPC
//   writer is cli-groups.mjs (`groups.${action}`, e.g. `laa-bridge groups send`),
//   imported only by the operator CLI cli.mjs and unreachable from the daemon
//   entry main.mjs: an explicit command, never an automated path.
// - The owner-initiated followup trigger/reopen (all-staff-followups.mjs,
//   buildAllStaffHandoffMessage) only returns `handoffMessage` to the
//   authenticated caller; the Bridge does not post it anywhere itself.
// - notify/proactive.mjs and notify/completion-report.mjs only call their
//   injected `notify` (notifyOwner -> notify/deliver.py -> Conduit
//   `client.send_now`, a push; no chat or state.db write).
// - The one Bridge-owned automated chat writer is routines/delivery.py, spawned
//   every 30 s by routines/work-reports.mjs:13 (started from main.mjs:56). It
//   writes scheduled-routine report notes only into the 定期実行 group
//   (delivery.py `routines_chat` -> laa_groups.routines_conversation, fails
//   closed) and never into All Staff. It is outside this package's scope and is
//   pinned below so a change toward All Staff fails this test.
import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs';
import { dirname, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const SRC = resolve(dirname(fileURLToPath(import.meta.url)), '../src');
const rel = (path) => relative(SRC, path);

function walk(dir) {
  return readdirSync(dir).flatMap((name) => {
    const path = join(dir, name);
    return statSync(path).isDirectory() ? walk(path) : [path];
  });
}
const FILES = walk(SRC).filter((path) => /\.(?:mjs|js|cjs|py|sh)$/.test(path));
const read = (path) => readFileSync(path, 'utf8');
const codeFiles = FILES.filter((path) => /\.(?:mjs|js|cjs)$/.test(path));

// Static + literal dynamic imports, resolved for relative specifiers only.
function importsOf(path) {
  const text = read(path);
  const specs = [
    ...text.matchAll(/\b(?:import|export)\s[^'"`;]*?\sfrom\s*['"]([^'"]+)['"]/g),
    ...text.matchAll(/\bimport\s*['"]([^'"]+)['"]/g),
    ...text.matchAll(/\bimport\(\s*['"]([^'"]+)['"]\s*\)/g),
  ].map((m) => m[1]);
  return specs.filter((s) => s.startsWith('.')).map((s) => resolve(dirname(path), s)).filter((p) => existsSync(p));
}
function reachableFrom(entry) {
  const seen = new Set(), queue = [entry];
  while (queue.length) {
    const next = queue.pop();
    if (seen.has(next)) continue;
    seen.add(next);
    queue.push(...importsOf(next));
  }
  return seen;
}

test('no module under bridge/src spawns or names owner_note.py', () => {
  const hits = FILES.filter((path) => /owner_note\.py/.test(read(path))).map(rel);
  assert.deepEqual(hits, []);
});

test('no module calls laa.groups.post or any groups.post method', () => {
  const hits = FILES.filter((path) => /\b(?:laa\.)?groups\.post\b/.test(read(path))).map(rel);
  assert.deepEqual(hits, []);
});

test('the only group RPC writer is the operator CLI, unreachable from the daemon entry', () => {
  const builders = codeFiles.filter((path) => /['"`]groups\.(?:\$\{|send|create|disband)/.test(read(path))).map(rel);
  assert.deepEqual(builders, ['cli-groups.mjs']);
  const importers = codeFiles.filter((path) => importsOf(path).includes(join(SRC, 'cli-groups.mjs'))).map(rel);
  assert.deepEqual(importers, ['cli.mjs']);
  const daemon = reachableFrom(join(SRC, 'main.mjs'));
  assert.ok(daemon.has(join(SRC, 'routes/index.mjs')), 'import graph sanity: the daemon reaches its routes');
  assert.equal(daemon.has(join(SRC, 'cli-groups.mjs')), false);
  assert.equal(daemon.has(join(SRC, 'cli.mjs')), false);
});

test('the followup trigger handoff only returns its message to the caller', () => {
  const users = codeFiles.filter((path) => /buildAllStaffHandoffMessage\(/.test(read(path))).map(rel);
  assert.deepEqual(users, ['all-staff-followups.mjs']);
  for (const file of ['all-staff-followups.mjs', 'routes/all-staff-followups.mjs']) {
    const text = read(join(SRC, file));
    assert.doesNotMatch(text, /node:child_process|\bfetch\(|\bspawn\(|\bexecFile\(/, file);
  }
  assert.match(read(join(SRC, 'routes/all-staff-followups.mjs')), /handoffMessage: result\.handoffMessage/);
});

test('notify/proactive.mjs and notify/completion-report.mjs only call notify', () => {
  const FORBIDDEN = /node:(?:child_process|net|http|https|sqlite|dgram|tls)|\bfetch\(|\bspawn(?:Sync)?\(|\bexecFile(?:Sync)?\(|DatabaseSync|cli-groups|groups\./;
  for (const file of ['notify/proactive.mjs', 'notify/completion-report.mjs']) {
    const text = read(join(SRC, file));
    assert.doesNotMatch(text, FORBIDDEN, file);
    assert.match(text, /await notify\(/, `${file} reaches the owner only through notify`);
    for (const dep of importsOf(join(SRC, file))) {
      assert.doesNotMatch(read(dep), /node:child_process|\bfetch\(|DatabaseSync\(/, `${file} -> ${rel(dep)}`);
    }
  }
});

test('the owner notifier is a push: deliver.py sends through Conduit and writes no chat', () => {
  const text = read(join(SRC, 'notify/deliver.py'));
  assert.match(text, /client\.send_now\(/);
  assert.doesNotMatch(text, /state\.db|write_(?:staff_)?note|append_completion_note|laa_groups|groups\./);
});

test('the only automated chat-note writer stays confined to 定期実行, never All Staff', () => {
  const writers = FILES.filter((path) => /write_staff_note|append_completion_note|INSERT INTO messages/.test(read(path))).map(rel).sort();
  assert.deepEqual(writers, ['routines/cron_note_compat.py', 'routines/delivery.py']);
  const delivery = read(join(SRC, 'routines/delivery.py'));
  assert.match(delivery, /return laa_groups\.routines_conversation\(\)/);
  assert.match(delivery, /def write_group_note\([^)]*chat_of=routines_chat/);
  // Group ids, not prose: the docstring itself says All Staff never gets routine cards.
  assert.doesNotMatch(delivery, /all[-_]staff|allStaff/i);
  assert.doesNotMatch(read(join(SRC, 'routines/cron_note_compat.py')), /all[-_]staff|allStaff/i);
  const spawners = codeFiles.filter((path) => /delivery\.py/.test(read(path))).map(rel);
  assert.deepEqual(spawners, ['routines/work-reports.mjs']);
});
