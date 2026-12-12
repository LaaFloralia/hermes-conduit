import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createHash, randomBytes } from 'node:crypto';
import { readFileSync, statSync } from 'node:fs';
import { join } from 'node:path';
import { startBridge } from './helpers.mjs';
import { createProjectStore } from '../src/routes/projects.mjs';
import { changeRequirement, projectRequirements } from '../src/routes/project-requirements.mjs';
import { projectsCommand } from '../src/cli-projects.mjs';

const FLOW_A = 'flw_111111111111';
const FLOW_B = 'flw_222222222222';
const iso = '2026-12-12T00:00:00.000Z';

async function boot(t) {
  const monetToken = randomBytes(32).toString('base64url');
  const monetTokenHash = createHash('sha256').update(monetToken, 'utf8').digest('hex');
  const api = await startBridge({ monet: { tokenHash: monetTokenHash } });
  t.after(() => api.close());
  return { api, monetToken };
}

async function monetFetch(baseUrl, path, { token, body } = {}) {
  const res = await fetch(`${baseUrl}${path}`, {
    method: 'POST',
    headers: {
      ...(token ? { authorization: `Bearer ${token}` } : {}),
      'content-type': 'application/json',
    },
    body: JSON.stringify(body),
  });
  return { status: res.status, body: await res.json() };
}

function seedProject(stateDir) {
  const store = createProjectStore({ file: join(stateDir, 'projects.json') });
  const projectId = 'prj_aaaaaaaaaaaa';
  let rAcceptId;
  let rMultiId;
  let rDupId;
  let rLockedAcceptId;
  let rLockedWithdrawId;
  store.mutate((all) => {
    all[projectId] = {
      id: projectId,
      name: 'ハーネス',
      nameSource: 'owner',
      version: 1,
      createdAt: iso,
      updatedAt: iso,
      requirements: [],
    };
    const record = all[projectId];
    changeRequirement(record, {
      action: 'add',
      author: 'bridge',
      iso,
      belongs: () => true,
      body: {
        title: 'ac_1付き単体受入要件',
        source: 'ai',
        flowId: FLOW_A,
        acceptance: [{ id: 'ac_1', text: 'テスト全通過を確認する', check: 'node --test', origin: 'owner' }],
      },
    });
    rAcceptId = projectRequirements(record).at(-1).id;

    changeRequirement(record, {
      action: 'add',
      author: 'bridge',
      iso,
      belongs: () => true,
      body: {
        title: '複数受入条件付き要件',
        source: 'ai',
        flowId: FLOW_A,
        acceptance: [
          { id: 'ac_1', text: '境界条件1を確認する', check: 'test 1' },
          { id: 'ac_2', text: '境界条件2を確認する', check: 'test 2' },
        ],
      },
    });
    rMultiId = projectRequirements(record).at(-1).id;

    changeRequirement(record, {
      action: 'add',
      author: 'bridge',
      iso,
      belongs: () => true,
      body: {
        title: '重複フロー要件',
        source: 'ai',
        flowId: FLOW_B,
        acceptance: [{ id: 'ac_1', text: '重複のため取下げ対象' }],
      },
    });
    rDupId = projectRequirements(record).at(-1).id;

    changeRequirement(record, {
      action: 'add',
      author: 'bridge',
      iso,
      belongs: () => true,
      body: {
        title: '社長承認ロック付き受入要件',
        source: 'owner',
        flowId: FLOW_A,
        requiresOwnerApproval: true,
        approvalReason: '社長確認後に着手',
        acceptance: [{ id: 'ac_1', text: 'ロック解除後に確認する' }],
      },
    });
    rLockedAcceptId = projectRequirements(record).at(-1).id;

    changeRequirement(record, {
      action: 'add',
      author: 'bridge',
      iso,
      belongs: () => true,
      body: {
        title: '社長承認ロック付き重複候補',
        source: 'owner',
        flowId: FLOW_B,
        requiresOwnerApproval: true,
        approvalReason: '社長承認必須',
        acceptance: [{ id: 'ac_1', text: 'ロック中は取下げ不可' }],
      },
    });
    rLockedWithdrawId = projectRequirements(record).at(-1).id;
    return record;
  });
  return { projectId, rAcceptId, rMultiId, rDupId, rLockedAcceptId, rLockedWithdrawId };
}

async function runProjectsCli(args, flags, { stateDir, stdinPayload, env = {} }) {
  const prevLog = console.log;
  const lines = [];
  console.log = (...parts) => lines.push(parts.join(' '));
  const savedEnv = {};
  for (const [k, v] of Object.entries(env)) {
    savedEnv[k] = process.env[k];
    if (v === undefined) delete process.env[k];
    else process.env[k] = v;
  }
  try {
    const code = await projectsCommand(args, flags, {
      stateDir,
      input: async () => stdinPayload,
    });
    return { code, output: lines.length ? JSON.parse(lines.at(-1)) : null };
  } finally {
    console.log = prevLog;
    for (const [k, v] of Object.entries(savedEnv)) {
      if (v === undefined) delete process.env[k];
      else process.env[k] = v;
    }
  }
}

test('R1+R2: single Monet acceptance pass/complete and withdraw work with 0600 audit log and preserve token & rpc boundaries', async (t) => {
  const { api, monetToken } = await boot(t);
  const { projectId, rAcceptId, rMultiId, rDupId, rLockedAcceptId, rLockedWithdrawId } = seedProject(api.stateDir);
  const wrongToken = randomBytes(32).toString('base64url');

  // Unauthenticated and wrong-token calls fail closed with 403 monet_caller_required.
  for (const path of [
    `/v1/monet/projects/${projectId}/requirements/${rAcceptId}/acceptance`,
    `/v1/monet/projects/${projectId}/requirements/${rDupId}/withdraw`,
    `/v1/monet/projects/${projectId}/requirements/batch`,
  ]) {
    const noAuth = await monetFetch(api.base, path, { body: { acceptAll: true } });
    assert.equal(noAuth.status, 403);
    assert.equal(noAuth.body.error.code, 'monet_caller_required');

    const badAuth = await monetFetch(api.base, path, {
      token: wrongToken,
      body: { acceptAll: true },
    });
    assert.equal(badAuth.status, 403);
    assert.equal(badAuth.body.error.code, 'monet_caller_required');
  }

  // projects rpc stays fixed at author:'agent' and still rejects acceptance writes and flow withdrawals.
  const store = createProjectStore({ file: join(api.stateDir, 'projects.json') });
  const rpcAccept = await runProjectsCli(['rpc'], {}, {
    stateDir: api.stateDir,
    stdinPayload: {
      op: 'requirement_update',
      project: projectId,
      requirementId: rAcceptId,
      etag: `"${store.get(projectId).version}"`,
      body: { acceptance: [{ id: 'ac_1', text: '偽装', status: 'passed' }] },
    },
  });
  assert.equal(rpcAccept.code, 1);
  assert.equal(rpcAccept.output.error, 'requirement_design_forbidden');

  const rpcWithdraw = await runProjectsCli(['rpc'], {}, {
    stateDir: api.stateDir,
    stdinPayload: {
      op: 'requirement_withdraw',
      project: projectId,
      requirementId: rDupId,
      etag: `"${store.get(projectId).version}"`,
      body: { reason: '重複のため取下げ' },
    },
  });
  assert.equal(rpcWithdraw.code, 1);
  assert.equal(rpcWithdraw.output.error, 'requirement_withdraw_forbidden');

  // Unknown acceptance id fails closed with 400 acceptance_id_unknown.
  const unknownId = await monetFetch(api.base, `/v1/monet/projects/${projectId}/requirements/${rAcceptId}/acceptance`, {
    token: monetToken,
    body: { acceptance: [{ id: 'ac_99', status: 'passed' }] },
  });
  assert.equal(unknownId.status, 400);
  assert.equal(unknownId.body.error.code, 'acceptance_id_unknown');

  // Partial pass with complete:true fails with 422 acceptance_open (ac_2 still open).
  const partialComplete = await monetFetch(api.base, `/v1/monet/projects/${projectId}/requirements/${rMultiId}/acceptance`, {
    token: monetToken,
    body: {
      acceptance: [{ id: 'ac_1', status: 'passed', note: 'ac_1確認済み' }],
      complete: true,
      note: '完了試行',
    },
  });
  assert.equal(partialComplete.status, 422);
  assert.equal(partialComplete.body.error.code, 'acceptance_open');
  assert.deepEqual(partialComplete.body.error.details.open, ['ac_2']);

  // complete:true without note fails with 422 requirement_verification_required.
  const missingNote = await monetFetch(api.base, `/v1/monet/projects/${projectId}/requirements/${rAcceptId}/acceptance`, {
    token: monetToken,
    body: { acceptAll: true, complete: true },
  });
  assert.equal(missingNote.status, 422);
  assert.equal(missingNote.body.error.code, 'requirement_verification_required');

  // Single acceptance pass + complete succeeds and preserves existing text/check/origin.
  const passed = await monetFetch(api.base, `/v1/monet/projects/${projectId}/requirements/${rAcceptId}/acceptance`, {
    token: monetToken,
    body: {
      acceptance: [{ id: 'ac_1', status: 'passed', note: 'テスト全通過を確認済み' }],
      complete: true,
      note: '実物とテスト全通過を確認済み',
    },
  });
  assert.equal(passed.status, 200);
  assert.equal(passed.body.data.auditLogged, true);
  assert.equal(passed.body.data.requirement.status, 'completed');
  assert.equal(passed.body.data.requirement.verifiedBy, 'monet');
  assert.equal(passed.body.data.requirement.acceptance[0].status, 'passed');
  assert.equal(passed.body.data.requirement.acceptance[0].text, 'テスト全通過を確認する');
  assert.equal(passed.body.data.requirement.acceptance[0].check, 'node --test');
  assert.equal(passed.body.data.requirement.acceptance[0].origin, 'owner');

  // Non-locked duplicate flow/acceptance requirement withdrawal succeeds via Monet route.
  const withdrawn = await monetFetch(api.base, `/v1/monet/projects/${projectId}/requirements/${rDupId}/withdraw`, {
    token: monetToken,
    body: { reason: '重複要件のため取下げ' },
  });
  assert.equal(withdrawn.status, 200);
  assert.equal(withdrawn.body.data.requirementId, rDupId);
  assert.equal(withdrawn.body.data.auditLogged, true);
  assert.ok(!withdrawn.body.data.project.requirements.some((r) => r.id === rDupId));

  // Owner-approval-locked requirements remain strictly protected.
  const lockedAccept = await monetFetch(api.base, `/v1/monet/projects/${projectId}/requirements/${rLockedAcceptId}/acceptance`, {
    token: monetToken,
    body: { acceptAll: true, complete: true, note: '勝手に完了試行' },
  });
  assert.equal(lockedAccept.status, 403);
  assert.equal(lockedAccept.body.error.code, 'owner_approval_required');

  const lockedSmuggle = await monetFetch(api.base, `/v1/monet/projects/${projectId}/requirements/${rLockedAcceptId}/acceptance`, {
    token: monetToken,
    body: { acceptAll: true, requiresOwnerApproval: false },
  });
  assert.equal(lockedSmuggle.status, 403);
  assert.equal(lockedSmuggle.body.error.code, 'owner_approval_unlock_forbidden');

  const lockedWithdraw = await monetFetch(api.base, `/v1/monet/projects/${projectId}/requirements/${rLockedWithdrawId}/withdraw`, {
    token: monetToken,
    body: { reason: 'ロック済み取下げ試行' },
  });
  assert.equal(lockedWithdraw.status, 403);
  assert.equal(lockedWithdraw.body.error.code, 'requirement_withdraw_forbidden');

  // Verify 0600 audit log and zero token leakage.
  const auditPath = join(api.stateDir, 'monet-requirement-audit.jsonl');
  assert.equal(statSync(auditPath).mode & 0o777, 0o600);
  const rawAudit = readFileSync(auditPath, 'utf8');
  assert.ok(!rawAudit.includes(monetToken), 'audit log must never contain Monet bearer token');
  const entries = rawAudit.trim().split('\n').map((line) => JSON.parse(line));
  assert.equal(entries.length, 2);
  assert.equal(entries[0].route, 'monet_requirement_acceptance');
  assert.equal(entries[0].requirementId, rAcceptId);
  assert.equal(entries[1].route, 'monet_requirement_withdraw');
  assert.equal(entries[1].requirementId, rDupId);
});

test('R1+R2: batch route enforces atomic rollback on owner-locked item, supports non-atomic partial results, and CLI honors token', async (t) => {
  const { api, monetToken } = await boot(t);
  const { projectId, rAcceptId, rMultiId, rDupId, rLockedAcceptId, rLockedWithdrawId } = seedProject(api.stateDir);
  const port = new URL(api.base).port;

  // Atomic batch (default) rolls back completely if any item is owner-locked.
  const atomicFail = await monetFetch(api.base, `/v1/monet/projects/${projectId}/requirements/batch`, {
    token: monetToken,
    body: {
      operations: [
        { op: 'accept', requirementId: rAcceptId, acceptAll: true, complete: true, note: '一括完了確認済み' },
        { op: 'withdraw', requirementId: rLockedWithdrawId, reason: 'ロック済み取下げ試行' },
      ],
    },
  });
  assert.equal(atomicFail.status, 403);
  assert.equal(atomicFail.body.error.code, 'requirement_withdraw_forbidden');
  assert.equal(atomicFail.body.error.details.requirementId, rLockedWithdrawId);

  // Confirm rAcceptId was NOT mutated because atomic rollback happened.
  const afterRollback = createProjectStore({ file: join(api.stateDir, 'projects.json') }).get(projectId);
  const stillOpen = projectRequirements(afterRollback).find((r) => r.id === rAcceptId);
  assert.equal(stillOpen.status, 'not_started');
  assert.equal(stillOpen.acceptance[0].status, 'open');

  // Batch with approval-lock field smuggled into an item fails with 403 owner_approval_unlock_forbidden.
  const batchSmuggle = await monetFetch(api.base, `/v1/monet/projects/${projectId}/requirements/batch`, {
    token: monetToken,
    body: {
      operations: [
        { op: 'accept', requirementId: rLockedAcceptId, acceptAll: true, ownerApprovalState: 'approved' },
      ],
    },
  });
  assert.equal(batchSmuggle.status, 403);
  assert.equal(batchSmuggle.body.error.code, 'owner_approval_unlock_forbidden');

  // CLI without LAA_BRIDGE_MONET_TOKEN fails with 403 monet_caller_required.
  const cliNoToken = await runProjectsCli(['batch', projectId], { file: '-', json: true }, {
    stateDir: api.stateDir,
    stdinPayload: { operations: [{ op: 'accept', requirementId: rAcceptId, acceptAll: true }] },
    env: { LAA_BRIDGE_PORT: port, LAA_BRIDGE_MONET_TOKEN: undefined },
  });
  assert.equal(cliNoToken.code, 1);
  assert.equal(cliNoToken.output.error, 'monet_caller_required');

  // CLI batch with valid token executes accept + withdraw together atomically.
  const cliBatch = await runProjectsCli(['batch', 'ハーネス'], { file: '-', json: true }, {
    stateDir: api.stateDir,
    stdinPayload: {
      operations: [
        { op: 'accept', requirementId: rAcceptId, acceptAll: true, complete: true, note: 'ac_1一括承認・完了確認済み' },
        { op: 'withdraw', requirementId: rDupId, reason: '重複要件のため一括取下げ' },
      ],
    },
    env: { LAA_BRIDGE_PORT: port, LAA_BRIDGE_MONET_TOKEN: monetToken },
  });
  assert.equal(cliBatch.code, 0);
  assert.equal(cliBatch.output.ok, true);
  assert.equal(cliBatch.output.data.succeededCount, 2);
  assert.equal(cliBatch.output.data.failedCount, 0);
  assert.equal(cliBatch.output.data.auditLogged, true);

  // Non-atomic batch applies valid item while returning 403 for locked item without leaking secrets.
  const partialBatch = await monetFetch(api.base, `/v1/monet/projects/${projectId}/requirements/batch`, {
    token: monetToken,
    body: {
      atomic: false,
      operations: [
        { op: 'accept', requirementId: rMultiId, acceptAll: true, complete: true, note: '全受入条件通過を確認済み' },
        { op: 'accept', requirementId: rLockedAcceptId, acceptAll: true, complete: true, note: 'ロック済みは拒否' },
      ],
    },
  });
  assert.equal(partialBatch.status, 200);
  assert.equal(partialBatch.body.data.succeededCount, 1);
  assert.equal(partialBatch.body.data.failedCount, 1);
  assert.equal(partialBatch.body.data.results[0].ok, true);
  assert.equal(partialBatch.body.data.results[0].status, 'completed');
  assert.equal(partialBatch.body.data.results[1].ok, false);
  assert.equal(partialBatch.body.data.results[1].status, 403);
  assert.equal(partialBatch.body.data.results[1].error, 'owner_approval_required');
  assert.ok(!JSON.stringify(partialBatch.body).includes(monetToken));

  // Verify audit file mode & entries.
  const auditPath = join(api.stateDir, 'monet-requirement-audit.jsonl');
  assert.equal(statSync(auditPath).mode & 0o777, 0o600);
  const entries = readFileSync(auditPath, 'utf8').trim().split('\n').map((line) => JSON.parse(line));
  assert.equal(entries.length, 3);
  assert.ok(entries.every((e) => typeof e.batchId === 'string' && e.batchId.startsWith('bat_')));
});

test('R1+R2: CLI single accept and withdraw commands enforce Monet token and work via flags and stdin', async (t) => {
  const { api, monetToken } = await boot(t);
  const { projectId, rAcceptId, rDupId } = seedProject(api.stateDir);
  const port = new URL(api.base).port;

  // Missing token rejected with monet_caller_required for both accept and withdraw.
  const noTokAccept = await runProjectsCli(['accept', projectId, rAcceptId], { 'accept-all': true, complete: true, note: '確認済み', json: true }, {
    stateDir: api.stateDir,
    env: { LAA_BRIDGE_PORT: port, LAA_BRIDGE_MONET_TOKEN: undefined },
  });
  assert.equal(noTokAccept.code, 1);
  assert.equal(noTokAccept.output.error, 'monet_caller_required');

  const noTokWithdraw = await runProjectsCli(['withdraw', projectId, rDupId], { reason: '重複取下げ', json: true }, {
    stateDir: api.stateDir,
    env: { LAA_BRIDGE_PORT: port, LAA_BRIDGE_MONET_TOKEN: undefined },
  });
  assert.equal(noTokWithdraw.code, 1);
  assert.equal(noTokWithdraw.output.error, 'monet_caller_required');

  // With valid token: single accept via flags succeeds.
  const okAccept = await runProjectsCli(['accept', projectId, rAcceptId], { 'accept-all': true, complete: true, note: 'CLI単体確認済み', json: true }, {
    stateDir: api.stateDir,
    env: { LAA_BRIDGE_PORT: port, LAA_BRIDGE_MONET_TOKEN: monetToken },
  });
  assert.equal(okAccept.code, 0);
  assert.equal(okAccept.output.ok, true);
  assert.equal(okAccept.output.data.requirement.status, 'completed');

  // With valid token: single withdraw via --file - stdin succeeds.
  const okWithdraw = await runProjectsCli(['withdraw', projectId, rDupId], { file: '-', json: true }, {
    stateDir: api.stateDir,
    stdinPayload: { reason: '重複フロー要件をCLIで取下げ' },
    env: { LAA_BRIDGE_PORT: port, LAA_BRIDGE_MONET_TOKEN: monetToken },
  });
  assert.equal(okWithdraw.code, 0);
  assert.equal(okWithdraw.output.ok, true);
  assert.equal(okWithdraw.output.data.requirementId, rDupId);
});
