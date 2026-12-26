import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { clampFlowLimits, loadFlowConfig, SHIPPED_LIMITS, validateFlowConfig } from '../src/flow/config.mjs';
import {
  causeCategoryOf,
  createFailureIndex,
  formatKnownFailures,
  normalizePreconditions,
  normalizeSignature,
  proposalKeyOf,
  proposeImprovement,
} from '../src/flow/failure-index.mjs';
import { createFlowPipeline } from '../src/flow/pipeline.mjs';
import { createFlowRequirements } from '../src/flow/requirements.mjs';
import { createFlowStore } from '../src/flow/store.mjs';
import { createProjectStore } from '../src/routes/projects.mjs';
import { createDecisionStore } from '../src/decisions/store.mjs';
import { createDecisionService } from '../src/decisions/service.mjs';
import { createFindingStore } from '../src/findings/store.mjs';
import { createMonetInbox } from '../src/monet/inbox.mjs';
import { runChecks } from '../src/verify/laa-verify.mjs';

const P = 'prj_aaaaaaaaaaaa';
const T0 = Date.parse('2026-12-06T01:00:00.000Z'); // 10:00 JST
const AFTER_WINDOW = Date.parse('2026-12-27T00:00:00Z');
const MONET = { kind: 'monet' };
const ROSTER = `roles:
  - id: cto
    name: Ada
    company: { seat: member, work: [implementation], lens: "実現性" }
`;

function dirFor(t) {
  const dir = mkdtempSync(join(tmpdir(), 'flow-failure-index-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
}

test('failure index: records structured entry with preconditions/refutation, deduplicates by normalized signature, bounds count and age', (t) => {
  const dir = dirFor(t);
  let clock = T0;
  const now = () => clock;
  const idx = createFailureIndex({ dir, now, limits: { maxEntries: 3, maxAgeDays: 5, maxPerPrompt: 3 } });

  const first = idx.record({
    flowId: 'flw_000000000001',
    packageId: 'wp1',
    repo: '/Users/laa/dev/hermes-conduit',
    kind: 'rework',
    signature: 'Error at 2026-12-06T01:02:03Z in /tmp/run-abc123/test.mjs line 42 on port :54321 id flw_1234567890ab',
    preconditions: { profile: 'neon-high', changed: 'bridge/src/a.mjs — deadbeef1234' },
    refutation: 'Run node --test test/a.test.mjs with exit 0.',
    evidence: 'event:evt_000000000001',
  });
  assert.equal(first.deduplicated, false);
  assert.match(first.entry.id, /^fai_[0-9a-f]{16}$/);
  assert.equal(first.entry.count, 1);
  assert.equal(first.entry.packageId, 'wp1');
  assert.equal(first.entry.repo, '/Users/laa/dev/hermes-conduit');
  assert.ok(first.entry.preconditions.length >= 2);
  assert.ok(first.entry.refutation.includes('exit 0'));
  assert.equal(first.entry.evidence, 'event:evt_000000000001');
  assert.equal(statSync(idx.file).mode & 0o777, 0o600);

  // Same underlying cause with different timestamp/line/temp dir/port deduplicates into 1 row.
  clock += 60_000;
  const second = idx.record({
    flowId: 'flw_000000000002',
    packageId: 'wp1',
    repo: '/Users/laa/dev/hermes-conduit',
    kind: 'rework',
    signature: 'Error at 2026-12-06T02:03:04Z in /tmp/run-xyz999/test.mjs line 99 on port :54999 id flw_abcdefabcdef',
    preconditions: { profile: 'neon-high', changed: 'bridge/src/a.mjs — deadbeef1234' },
    refutation: 'Run node --test test/a.test.mjs with exit 0.',
    evidence: 'event:evt_000000000002',
  });
  assert.equal(second.deduplicated, true);
  assert.equal(second.entry.id, first.entry.id);
  assert.equal(second.entry.count, 2);
  assert.equal(idx.list().length, 1);

  // Count bound: adding 3 more distinct signatures keeps only newest 3 (maxEntries=3).
  for (let i = 1; i <= 3; i += 1) {
    clock += 60_000;
    idx.record({
      flowId: `flw_00000000001${i}`,
      packageId: `wp${i}`,
      repo: '/Users/laa/dev/hermes-conduit',
      signature: `distinct_cause_${i}`,
      preconditions: [`state=${i}`],
      refutation: `check ${i} passes`,
      evidence: `event:evt_00000000001${i}`,
    });
  }
  assert.equal(idx.list().length, 3);
  assert.deepEqual(idx.list().map((e) => e.signature), ['distinct_cause_3', 'distinct_cause_2', 'distinct_cause_1']);

  // Age bound: advancing 6 days (> maxAgeDays 5) prunes stale entries.
  clock += 6 * 86_400_000;
  assert.equal(idx.list().length, 0);
});

test('failure index: strips secrets and owner text from all stored fields', (t) => {
  const dir = dirFor(t);
  const idx = createFailureIndex({ dir, now: () => T0 });
  const ownerSecretTitle = '社長の秘密案件タイトルXYZ';
  const ownerBody = '社長のプライベートメモ詳細999';
  const res = idx.record({
    flowId: 'flw_000000000001',
    packageId: 'wp1',
    repo: '/Users/laa/dev/hermes-conduit',
    signature: `failed token=supersecret123 sk-live-abcdefgh12345678 Bearer abcdefghijklmnop ${ownerSecretTitle}`,
    preconditions: [`note=${ownerBody}`, 'api_key=my_secret_key_999', 'profile=neon-high'],
    refutation: `recheck after removing ghp_1234567890abcdef123456 and ${ownerSecretTitle}`,
    evidence: 'event:evt_111111111111 token=leaked_value',
    ownerTexts: [ownerSecretTitle, ownerBody],
  });
  const disk = readFileSync(idx.file, 'utf8');
  for (const forbidden of ['supersecret123', 'sk-live-abcdefgh12345678', 'abcdefghijklmnop', 'my_secret_key_999', 'ghp_1234567890abcdef123456', 'leaked_value', ownerSecretTitle, ownerBody]) {
    assert.ok(!disk.includes(forbidden), `must not persist ${forbidden}`);
  }
  assert.ok(res.entry.preconditions.includes('profile=neon-high'));
  assert.ok(normalizeSignature('Bearer abcdefghijklmnop').includes('[redacted]'));
  assert.equal(normalizePreconditions({ b: '2', a: '1' }).join(','), 'a=1,b=2');
});

test('failure index: checkRetry blocks ONLY identical retry (same package + same signature + unchanged preconditions)', (t) => {
  const dir = dirFor(t);
  let clock = T0;
  const idx = createFailureIndex({ dir, now: () => clock });
  const base = {
    flowId: 'flw_000000000001',
    packageId: 'wp1',
    repo: '/Users/laa/dev/hermes-conduit',
    signature: 'rework:a1:missing null guard',
    preconditions: { profile: 'neon-high', changed: 'bridge/src/x.mjs — 1111111' },
    refutation: 'a1 passes with null guard test',
    evidence: 'event:evt_000000000001',
  };

  // Before recording: allowed.
  assert.equal(idx.checkRetry(base).block, false);
  idx.record(base);

  // Exact same package + same signature + unchanged preconditions: BLOCKED.
  const identical = idx.checkRetry(base);
  assert.equal(identical.block, true);
  assert.equal(identical.reason, 'identical_retry');

  // Preconditions changed (worker committed a new SHA): ALLOWED.
  const changedPre = idx.checkRetry({ ...base, preconditions: { profile: 'neon-high', changed: 'bridge/src/x.mjs — 2222222' } });
  assert.equal(changedPre.block, false);
  assert.equal(changedPre.reason, 'preconditions_changed');

  // Different package: ALLOWED.
  const diffPkg = idx.checkRetry({ ...base, packageId: 'wp2' });
  assert.equal(diffPkg.block, false);
  assert.equal(diffPkg.reason, 'different_package');

  // Different signature: ALLOWED.
  const diffSig = idx.checkRetry({ ...base, signature: 'rework:a2:timeout' });
  assert.equal(diffSig.block, false);
  assert.equal(diffSig.reason, 'new_signature');

  // At most 3 matching entries formatted as known failure / precondition / how to refute.
  for (let i = 1; i <= 5; i += 1) {
    clock += 1000;
    idx.record({
      flowId: 'flw_000000000001',
      packageId: 'wp1',
      repo: '/Users/laa/dev/hermes-conduit',
      signature: `cause_${i}`,
      preconditions: [`pre=${i}`],
      refutation: `refute_${i}`,
      evidence: `event:evt_00000000000${i}`,
    });
  }
  const matched = idx.match({ repo: '/Users/laa/dev/hermes-conduit', packageId: 'wp1', limit: 10 });
  assert.equal(matched.length, 3);
  const block = formatKnownFailures(matched);
  assert.ok(block.includes('known failure:'));
  assert.ok(block.includes('precondition:'));
  assert.ok(block.includes('how to refute:'));
  assert.equal(block.split('\n- known failure:').length - 1, 3);

  // Proposal writes only systemic categories (verify_env / verify_stages) once fresh causeCount >= 2,
  // while ordinary rework and verify_checks entries return null and never create Findings cards.
  const findingStore = createFindingStore({ dir, now: () => clock });
  assert.equal(proposeImprovement({ entry: matched[0], entries: idx.list(), findingStore }), null);
  assert.equal(findingStore.all().length, 0);
  const envEntry = { ...matched[0], kind: 'verify_gate', cause: 'verify_env', causeCount: 1, signature: 'laa-verify:a1:command:failed:exit=127:', evidence: 'verify:aaaa1111' };
  const envEntry2 = { ...matched[0], id: 'fai_2', packageId: 'wp2', flowId: 'flw_000000000002', kind: 'verify_gate', cause: 'verify_env', causeCount: 1, signature: 'laa-verify:d4:command:failed:exit=126:|d5:command:failed:exit=1:', evidence: 'verify:bbbb2222' };
  assert.equal(proposeImprovement({ entry: envEntry, entries: [envEntry], findingStore }), null, 'single occurrence (<2) must not open a card');
  const prop1 = proposeImprovement({ entry: envEntry2, entries: [envEntry, envEntry2], findingStore });
  const prop2 = proposeImprovement({ entry: envEntry2, entries: [envEntry, envEntry2], findingStore });
  assert.equal(prop1.id, prop2.id);
  assert.equal(prop1.requestId, 'flow-failure-proposal:verify-env');
  assert.equal(prop1.title, '検証コマンド実行不能の再発（機械照合）');
  assert.equal(findingStore.all().length, 1);
  assert.ok(prop1.evidence.includes('flow-failure-index.json'));
  assert.ok(prop1.plan.includes('PATH'));
});

test('failure index aggregation: 6 distinct exit=127/126/spawn signatures across packages & flows produce 1 card and keep all raw rows; legacy rows excluded; exit=1/rework produce none; done/dismissed cools down', (t) => {
  const dir = dirFor(t);
  let clock = T0;
  const now = () => clock;
  const idx = createFailureIndex({ dir, now });
  const findingStore = createFindingStore({ dir, now });

  // Category & proposalKey classification checks.
  assert.equal(causeCategoryOf({ signature: 'laa-verify:a1:command:failed:exit=127:', kind: 'verify_gate' }), 'verify_env');
  assert.equal(causeCategoryOf({ signature: 'laa-verify:d4:command:failed:exit=126:|d5:command:failed:exit=1:', kind: 'verify_gate' }), 'verify_env');
  assert.equal(causeCategoryOf({ signature: 'laa-verify:a3:command:error:exit=:spawn:ENOENT', kind: 'verify_gate' }), 'verify_env');
  assert.equal(causeCategoryOf({ signature: 'verify_stages_missing:stage2_original_question_match', kind: 'rework' }), 'verify_stages');
  assert.equal(causeCategoryOf({ signature: 'laa-verify:a1:command:failed:exit=1:', kind: 'verify_gate' }), 'verify_checks');
  assert.equal(causeCategoryOf({ signature: 'laa-verify:a1:command:error:exit=:timeout', kind: 'verify_gate' }), 'verify_checks');
  assert.equal(causeCategoryOf({ signature: 'rework:a5:x', kind: 'rework' }), 'rework');
  assert.equal(causeCategoryOf({ signature: 'dispatch:quota_exhausted', kind: 'package_failed' }), 'rework');

  assert.equal(proposalKeyOf({ signature: 'laa-verify:a1:command:failed:exit=127:', kind: 'verify_gate' }), 'flow-failure-proposal:verify-env');
  assert.equal(proposalKeyOf({ signature: 'verify_stages_missing:stage3_independent_lineage', kind: 'rework' }), 'flow-failure-proposal:verify-stages');
  assert.equal(proposalKeyOf({ signature: 'laa-verify:a1:command:failed:exit=1:', kind: 'verify_gate' }), null);
  assert.equal(proposalKeyOf({ signature: 'rework:a5:x', kind: 'rework' }), null);
  assert.equal(proposalKeyOf({ signature: 'dispatch:quota_exhausted', kind: 'package_failed' }), null);
  assert.equal(proposalKeyOf({ signature: 'flow_failed:design:design_block_missing', kind: 'package_failed' }), null);

  // Seed 2 legacy pre-migration rows (no cause, no causeCount) directly on disk.
  const legacyAt = new Date(T0 - 60_000).toISOString();
  writeFileSync(idx.file, JSON.stringify({
    schema: 1,
    entries: [
      {
        id: 'fai_0000000000000001', at: legacyAt, firstAt: legacyAt, count: 5,
        flowId: 'flw_legacy000001', packageId: 'wp0', repo: '/Users/laa/dev/legacy-repo',
        kind: 'verify_gate', signature: 'laa-verify:legacy1:command:failed:exit=127:',
        signatureKey: 'aaaa000000000001', preconditions: ['profile=neon-high'],
        preconditionHash: '1111111111111111', refutation: 'pass', evidence: 'verify:legacy1', byPackage: {},
      },
      {
        id: 'fai_0000000000000002', at: legacyAt, firstAt: legacyAt, count: 4,
        flowId: 'flw_legacy000002', packageId: 'wp0', repo: '/Users/laa/dev/legacy-repo',
        kind: 'verify_gate', signature: 'laa-verify:legacy2:command:failed:exit=126:',
        signatureKey: 'aaaa000000000002', preconditions: ['profile=neon-high'],
        preconditionHash: '2222222222222222', refutation: 'pass', evidence: 'verify:legacy2', byPackage: {},
      },
    ],
  }));

  // First fresh verify_env row -> causeCount=1, legacy rows excluded -> summed causeCount=1 < 2 -> NO card!
  const firstFresh = idx.record({
    flowId: 'flw_000000000101', packageId: 'wp1', repo: '/Users/laa/dev/repo-a',
    kind: 'verify_gate', signature: 'laa-verify:c1:command:failed:exit=127:',
    preconditions: ['profile=neon-high'], refutation: 'fix path', evidence: 'verify:hash1',
  });
  assert.equal(firstFresh.entry.cause, 'verify_env');
  assert.equal(firstFresh.entry.causeCount, 1);
  assert.equal(proposeImprovement({ entry: firstFresh.entry, entries: idx.list(), findingStore }), null);
  assert.equal(findingStore.all().length, 0);

  // Record 5 more distinct verify_env signatures across different packages, repos, and flows (total 6 fresh rows).
  const moreSpecs = [
    { flowId: 'flw_000000000102', packageId: 'wp2', repo: '/Users/laa/dev/repo-b', signature: 'laa-verify:c2:command:failed:exit=126:', evidence: 'verify:hash2' },
    { flowId: 'flw_000000000103', packageId: 'wp3', repo: '/Users/laa/dev/repo-c', signature: 'laa-verify:c3:command:failed:exit=127:|c4:command:failed:exit=1:', evidence: 'verify:hash3' },
    { flowId: 'flw_000000000104', packageId: 'wp4', repo: '/Users/laa/dev/repo-d', signature: 'laa-verify:c5:command:error:exit=:spawn:ENOENT', evidence: 'verify:hash4' },
    { flowId: 'flw_000000000105', packageId: 'wp5', repo: '/Users/laa/dev/repo-e', signature: 'laa-verify:c6:command:failed:exit=127:', evidence: 'verify:hash5' },
    { flowId: 'flw_000000000106', packageId: 'wp6', repo: '/Users/laa/dev/repo-f', signature: 'laa-verify:c7:command:failed:exit=126:', evidence: 'verify:hash6' },
  ];
  let latestEntry = firstFresh.entry;
  for (const spec of moreSpecs) {
    clock += 60_000;
    const rec = idx.record({ ...spec, kind: 'verify_gate', preconditions: ['profile=opus-high'], refutation: 'fix path' });
    assert.equal(rec.entry.cause, 'verify_env');
    assert.equal(rec.entry.causeCount, 1);
    latestEntry = rec.entry;
    proposeImprovement({ entry: rec.entry, entries: idx.list(), findingStore });
  }

  // Also record exit=1-only and rework rows (must produce NO cards).
  clock += 60_000;
  const checkFail = idx.record({
    flowId: 'flw_000000000201', packageId: 'wp1', repo: '/Users/laa/dev/repo-a',
    kind: 'verify_gate', signature: 'laa-verify:a1:command:failed:exit=1:',
    preconditions: ['profile=neon-high'], refutation: 'pass test', evidence: 'verify:exit1',
  });
  assert.equal(checkFail.entry.cause, 'verify_checks');
  assert.equal(proposeImprovement({ entry: checkFail.entry, entries: idx.list(), findingStore }), null);

  const reworkRow = idx.record({
    flowId: 'flw_000000000202', packageId: 'wp2', repo: '/Users/laa/dev/repo-b',
    kind: 'rework', signature: 'rework:a2:assertion failed',
    preconditions: ['profile=neon-high'], refutation: 'fix assertion', evidence: 'event:evt_1',
  });
  assert.equal(reworkRow.entry.cause, 'rework');
  assert.equal(proposeImprovement({ entry: reworkRow.entry, entries: idx.list(), findingStore }), null);

  // All 10 raw rows (2 legacy + 6 verify_env + 1 verify_checks + 1 rework) are preserved intact!
  const allRows = idx.list();
  assert.equal(allRows.length, 10);
  const untouchedLegacy = allRows.find((r) => r.id === 'fai_0000000000000001');
  assert.equal(untouchedLegacy.cause, undefined);
  assert.equal(untouchedLegacy.causeCount, undefined);
  assert.equal(untouchedLegacy.count, 5);

  // Updating a legacy row for the first time starts its causeCount at 1 (not count + 1), then increments to 2.
  clock += 60_000;
  const updatedLegacy1 = idx.record({
    flowId: 'flw_000000000301', packageId: 'wp9', repo: '/Users/laa/dev/legacy-repo',
    kind: 'verify_gate', signature: 'laa-verify:legacy1:command:failed:exit=127:',
    preconditions: ['profile=neon-high'], refutation: 'pass', evidence: 'verify:legacy-upd1',
  });
  assert.equal(updatedLegacy1.entry.count, 6);
  assert.equal(updatedLegacy1.entry.cause, 'verify_env');
  assert.equal(updatedLegacy1.entry.causeCount, 1);

  clock += 60_000;
  const updatedLegacy2 = idx.record({
    flowId: 'flw_000000000302', packageId: 'wp9', repo: '/Users/laa/dev/legacy-repo',
    kind: 'verify_gate', signature: 'laa-verify:legacy1:command:failed:exit=127:',
    preconditions: ['profile=neon-high'], refutation: 'pass', evidence: 'verify:legacy-upd2',
  });
  assert.equal(updatedLegacy2.entry.count, 7);
  assert.equal(updatedLegacy2.entry.causeCount, 2);

  // Exactly ONE aggregated Finding card exists!
  const cards = findingStore.all();
  assert.equal(cards.length, 1);
  const [card] = cards;
  assert.equal(card.requestId, 'flow-failure-proposal:verify-env');
  assert.equal(card.title, '検証コマンド実行不能の再発（機械照合）');
  assert.ok([...card.title].length <= 40);
  assert.ok([...card.found].length <= 600);
  assert.ok([...card.evidence].length <= 1200);
  assert.ok([...card.plan].length <= 1200);
  assert.match(card.found, /計6回/);
  assert.match(card.found, /6フロー/);
  assert.ok(card.found.includes('exit=127'));
  assert.ok(card.evidence.includes('flow-failure-index.json'));
  assert.ok(card.evidence.includes('verify_env'));
  assert.ok(card.evidence.includes(latestEntry.id));
  assert.ok(card.evidence.includes('verify:hash6'));
  assert.ok(card.plan.includes('PATH') && card.plan.includes('cwd'));

  // Dismissing the card acts as cool-down: further verify_env records do NOT reopen it until pruned.
  findingStore.dismiss(card.id);
  const afterDismiss = proposeImprovement({ entry: updatedLegacy2.entry, entries: idx.list(), findingStore });
  assert.equal(afterDismiss.id, card.id);
  assert.equal(afterDismiss.status, 'dismissed');
  assert.equal(findingStore.all().length, 1);
});

test('config guards (d3): shipped defaults are disabled with fixed limits; overrides exceeding limits are clamped to shipped values', (t) => {
  const dir = dirFor(t);
  const shipped = loadFlowConfig({ file: '/nonexistent/requirement-flow.json', apiOverride: false, now: AFTER_WINDOW });
  assert.equal(shipped.maxRunningPackages, 5);
  assert.equal(shipped.maxRework, 2);
  assert.deepEqual(shipped.guards, {
    failureIndex: { enabled: false, maxEntries: 200, maxAgeDays: 30, maxPerPrompt: 3 },
    multiStageVerify: { enabled: false },
    limits: { maxRunningPackages: 5, maxRework: 2, maxWaitMinutes: 60, scope: 'owned-files-only', permissions: 'unchanged' },
  });

  // Attempt to raise every limit above shipped values -> all clamped, enabled toggles honored.
  const file = join(dir, 'override.json');
  writeFileSync(file, JSON.stringify({
    maxRunningPackages: 40,
    maxRework: 12,
    guards: {
      failureIndex: { enabled: true, maxEntries: 9999, maxAgeDays: 365, maxPerPrompt: 25 },
      multiStageVerify: { enabled: true },
      limits: { maxRunningPackages: 40, maxRework: 9, maxWaitMinutes: 999, scope: 'repo-wide', permissions: 'elevated' },
    },
  }));
  const clamped = loadFlowConfig({ file, apiOverride: false, now: AFTER_WINDOW });
  assert.deepEqual(clamped.problems, []);
  assert.equal(clamped.maxRunningPackages, 5);
  assert.equal(clamped.maxRework, 2);
  assert.equal(clamped.guards.failureIndex.enabled, true);
  assert.equal(clamped.guards.failureIndex.maxEntries, SHIPPED_LIMITS.failureIndex.maxEntries);
  assert.equal(clamped.guards.failureIndex.maxAgeDays, SHIPPED_LIMITS.failureIndex.maxAgeDays);
  assert.equal(clamped.guards.failureIndex.maxPerPrompt, SHIPPED_LIMITS.failureIndex.maxPerPrompt);
  assert.equal(clamped.guards.multiStageVerify.enabled, true);
  assert.deepEqual(clamped.guards.limits, {
    maxRunningPackages: 5,
    maxRework: 2,
    maxWaitMinutes: 60,
    scope: 'owned-files-only',
    permissions: 'unchanged',
  });

  // Lowering limits below shipped ceiling still works.
  writeFileSync(file, JSON.stringify({ maxRunningPackages: 2, maxRework: 1, guards: { limits: { maxWaitMinutes: 20 } } }));
  const lowered = loadFlowConfig({ file, apiOverride: false, now: AFTER_WINDOW });
  assert.equal(lowered.maxRunningPackages, 2);
  assert.equal(lowered.maxRework, 1);
  assert.equal(lowered.guards.limits.maxWaitMinutes, 20);

  // Unknown guards key is rejected by validateFlowConfig.
  assert.throws(() => validateFlowConfig({ ...shipped, guards: { unknownFlag: true } }, { apiOverride: false, now: AFTER_WINDOW }), /unknown_guards_key/);

  // Runtime/model clamping helper never raises limits.
  assert.deepEqual(clampFlowLimits({ maxRunningPackages: 40, maxRework: 99, maxWaitMinutes: 500, scope: 'all', permissions: 'root' }), {
    maxRunningPackages: 5,
    maxRework: 2,
    maxWaitMinutes: 60,
    scope: 'owned-files-only',
    permissions: 'unchanged',
  });
});

test('pipeline integration: failureIndex injects known failures on dispatch/rework, blocks identical retry via decision board, allows changed precondition, and proposes to findings', async (t) => {
  const dir = dirFor(t);
  let clock = T0;
  const now = () => clock;
  const iso = () => new Date(clock).toISOString();
  writeFileSync(join(dir, 'roster.yaml'), ROSTER);
  writeFileSync(join(dir, 'override.json'), JSON.stringify({
    retryMs: 0,
    staff: { rosterFile: join(dir, 'roster.yaml') },
    guards: { failureIndex: { enabled: true } },
  }));
  const config = () => loadFlowConfig({ file: join(dir, 'override.json'), apiOverride: false, now: AFTER_WINDOW });
  const projects = createProjectStore({ file: join(dir, 'projects.json'), now });
  projects.mutate((all) => {
    all[P] = { id: P, name: '案件A', nameSource: 'owner', version: 1, createdAt: iso(), updatedAt: iso(), requirements: [] };
  });
  const rows = new Map();
  const sessionStore = { get: (id) => (rows.has(id) ? structuredClone(rows.get(id)) : null), all: () => [...rows.values()].map((r) => structuredClone(r)) };
  const decisionStore = createDecisionStore({ dir, now });
  const decisions = createDecisionService({ store: decisionStore, sessionStore, notify: null, now });
  const findingStore = createFindingStore({ dir, now });
  const inbox = createMonetInbox({ dir, now });
  const flows = createFlowStore({ dir, now });
  const requirements = createFlowRequirements({ projects, now });
  const calls = { start: [], send: [] };
  const replies = new Map();
  const runners = {
    async runStaff({ member }) {
      return { state: 'done', ms: 5, position: 'go', evidence: '', risk: '', alternative: 'none', ask: 'none', scope: '', acceptance: [`${member.role}が確認できる`] };
    },
    async startSession(input) {
      calls.start.push(structuredClone(input));
      const id = `ses_${createHash('sha256').update(input.requestId).digest('hex').slice(0, 16)}`;
      rows.set(id, { id, name: input.name, phase: 'running', projectId: input.projectId, profile: input.profile, delegate: { origin: 'laa-bridge', sessionId: `agent-${id}` }, attentionTimestamp: null });
      return { sessionId: id, created: true };
    },
    async lastReply(id) { return replies.get(id) ?? ''; },
    async send(input) { calls.send.push(input); return { queued: false }; },
    async stop() {},
  };

  const pipeline = createFlowPipeline({
    flows, inbox, requirements, projects, sessionStore, decisionStore, decisions, findingStore, runners, config, now,
  });

  // Seed one historical failure for this repo so dispatch prompt includes it.
  pipeline.failureIndex.record({
    flowId: 'flw_000000000000',
    packageId: 'wp0',
    repo: '/Users/laa/dev/hermes-conduit',
    signature: 'historical_lint_failure',
    preconditions: ['profile=neon-high'],
    refutation: 'eslint passes with zero warnings',
    evidence: 'event:evt_000000000000',
  });

  const { flow } = await pipeline.start({
    projectId: P,
    requestId: 'r-fi-1',
    title: '失敗索引の統合確認',
    details: '社長の元メモ（索引に残さない）',
    ownerText: '社長の元メモ（索引に残さない）',
    repo: '/Users/laa/dev/hermes-conduit',
    size: 'S',
    dryStaff: true,
  });
  await pipeline.idle();
  await pipeline.tick();
  await pipeline.idle();
  await pipeline.tick();
  await pipeline.idle();

  assert.equal(calls.start.length, 1);
  assert.ok(calls.start[0].task.prompt.includes('known failure: historical_lint_failure'));
  assert.ok(calls.start[0].task.prompt.includes('how to refute: eslint passes'));

  const sessionId = flows.get(flow.id).packages[0].sessionId;
  const triggerReturn = (changedSha) => {
    clock += 1000;
    const row = rows.get(sessionId);
    Object.assign(row, { phase: 'awaiting_review', attentionTimestamp: iso() });
    replies.set(sessionId, `RESULT: done\nCHANGED: bridge/src/x.mjs — ${changedSha}\nVERIFIED: node --test\nRESIDUAL: none\nNEEDS_OWNER: none`);
    return pipeline.onTransition({ previous: 'running', current: structuredClone(row) });
  };

  // First rework -> allowed, recorded in failure index, sent with known failures block.
  triggerReturn('aaa1111');
  let [turn] = (await pipeline.claim({ caller: MONET })).events;
  const rw1 = await pipeline.applyVerdict(turn.id, {
    verdict: 'rework',
    note: 'テスト失敗を修正してください',
    acceptance: [{ id: 'a1', status: 'failed', note: '失敗' }],
    followup: 'Fix failing assertion in test/x.test.mjs',
  }, { caller: MONET });
  assert.equal(rw1.applied, 'rework');
  assert.equal(calls.send.length, 1);
  assert.ok(calls.send[0].text.includes('KNOWN FAILURES'));

  // Second rework with IDENTICAL signature and UNCHANGED CHANGED SHA -> blocked! Does NOT resend; escalates to decision board + proposes to findings.
  triggerReturn('aaa1111');
  [turn] = (await pipeline.claim({ caller: MONET })).events;
  const rw2 = await pipeline.applyVerdict(turn.id, {
    verdict: 'rework',
    note: '同じ失敗が残っています',
    acceptance: [{ id: 'a1', status: 'failed', note: '失敗' }],
    followup: 'Fix failing assertion in test/x.test.mjs',
  }, { caller: MONET });
  assert.equal(rw2.applied, 'needs_owner');
  assert.equal(rw2.escalated, 'identical_retry');
  assert.equal(calls.send.length, 1, 'identical retry must not resend follow-up');
  assert.ok(rw2.decisionId);
  assert.equal(decisionStore.get(rw2.decisionId).category, 'delegable');
  assert.equal(flows.get(flow.id).state, 'awaiting_decision');
  assert.equal(findingStore.all().length, 0, 'ordinary rework must not spam findings store');
  assert.ok(!readFileSync(pipeline.failureIndex.file, 'utf8').includes('社長の元メモ'));

  // Answer decision to resume package, then return with CHANGED precondition -> retry IS allowed!
  await decisions.answerAsMonet({ id: rw2.decisionId, body: { optionIndex: 0 }, reason: '前提変更後に再試行' });
  await pipeline.tick();
  await pipeline.idle();
  triggerReturn('bbb2222');
  [turn] = (await pipeline.claim({ caller: MONET })).events;
  // Drain decision.opened if present
  let sessionTurn = turn;
  if (sessionTurn.kind !== 'session.returned') {
    await pipeline.applyVerdict(sessionTurn.id, { verdict: 'noted', note: '処理済み' }, { caller: MONET });
    [sessionTurn] = (await pipeline.claim({ caller: MONET })).events;
  }
  const rw3 = await pipeline.applyVerdict(sessionTurn.id, {
    verdict: 'rework',
    note: '新しい変更後の再指摘',
    acceptance: [{ id: 'a1', status: 'failed', note: 'まだ失敗' }],
    followup: 'Fix failing assertion in test/x.test.mjs',
  }, { caller: MONET });
  assert.equal(rw3.applied, 'rework', 'changed precondition must allow retry');
  assert.equal(calls.send.length, 3, '1 rework + 1 decision answer + 1 allowed rework after precondition change');
});

test('pipeline laa-verify gate: records failure and blocks identical mechanical retry via decision board', async (t) => {
  const dir = dirFor(t);
  let clock = T0;
  const now = () => clock;
  const iso = () => new Date(clock).toISOString();
  writeFileSync(join(dir, 'roster.yaml'), ROSTER);
  writeFileSync(join(dir, 'override.json'), JSON.stringify({
    retryMs: 0,
    staff: { rosterFile: join(dir, 'roster.yaml') },
    guards: { failureIndex: { enabled: true } },
  }));
  const config = () => loadFlowConfig({ file: join(dir, 'override.json'), apiOverride: false, now: AFTER_WINDOW });
  const projects = createProjectStore({ file: join(dir, 'projects.json'), now });
  projects.mutate((all) => {
    all[P] = { id: P, name: '案件V', nameSource: 'owner', version: 1, createdAt: iso(), updatedAt: iso(), requirements: [] };
  });
  const rows = new Map();
  const sessionStore = { get: (id) => (rows.has(id) ? structuredClone(rows.get(id)) : null), all: () => [...rows.values()].map((r) => structuredClone(r)) };
  const decisionStore = createDecisionStore({ dir, now });
  const findingStore = createFindingStore({ dir, now });
  const inbox = createMonetInbox({ dir, now });
  const flows = createFlowStore({ dir, now });
  const requirements = createFlowRequirements({ projects, now });
  const calls = { send: [] };
  const runners = {
    async runStaff() { return { state: 'done', ms: 1, position: 'go', evidence: '', risk: '', alternative: 'none', ask: 'none', scope: '', acceptance: ['テスト合格'] }; },
    async startSession(input) {
      const id = `ses_${createHash('sha256').update(input.requestId).digest('hex').slice(0, 16)}`;
      rows.set(id, { id, name: input.name, phase: 'running', projectId: input.projectId, profile: input.profile, delegate: { origin: 'laa-bridge', sessionId: `agent-${id}` }, attentionTimestamp: null });
      return { sessionId: id, created: true };
    },
    async lastReply() { return 'RESULT: done\nCHANGED: bridge/src/v.mjs — same123\nVERIFIED: test\nRESIDUAL: none\nNEEDS_OWNER: none'; },
    async send(input) { calls.send.push(input); return { queued: false }; },
    async stop() {},
  };
  const verifyGate = {
    enabled: () => true,
    run: async ({ checks, sessionId, requirementId, projectId }) => {
      const evidence = runChecks(checks, { cwd: dir, sessionId, requirementId, projectId });
      return { evidence, path: join(dir, `${evidence.contentHash}.json`) };
    },
  };
  const pipeline = createFlowPipeline({
    flows, inbox, requirements, projects, sessionStore, decisionStore, findingStore, runners, config, verifyGate, now,
  });

  const { flow } = await pipeline.start({ projectId: P, requestId: 'r-vg-1', title: '機械検証の同一再送抑止', size: 'S', dryStaff: true });
  await pipeline.idle();
  await pipeline.tick();
  await pipeline.idle();
  await pipeline.tick();
  await pipeline.idle();
  const reqId = flows.get(flow.id).requirementIds[0];
  requirements.update(P, reqId, { acceptance: [{ id: 'a1', text: '自動試験が通る', check: 'exit 3', status: 'open' }] }, 'bridge');
  const sessionId = flows.get(flow.id).packages[0].sessionId;

  const fire = async () => {
    clock += 1000;
    const row = rows.get(sessionId);
    Object.assign(row, { phase: 'awaiting_review', attentionTimestamp: iso() });
    pipeline.onTransition({ previous: 'running', current: structuredClone(row) });
    await pipeline.idle();
  };

  await fire();
  assert.equal(calls.send.length, 1, 'first laa-verify rework sends normally');
  assert.equal(pipeline.failureIndex.list().length, 1);

  await fire();
  assert.equal(calls.send.length, 1, 'identical second laa-verify failure must not resend');
  assert.equal(flows.get(flow.id).state, 'awaiting_decision');
  assert.equal(decisionStore.all().filter((d) => d.status === 'open').length, 1);
  assert.equal(findingStore.all().length, 0, 'identical-retry raises decision board item without creating a Findings card');
});
