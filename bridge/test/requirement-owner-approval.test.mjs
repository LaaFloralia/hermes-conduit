import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { execFile, spawnSync } from 'node:child_process';
import { promisify } from 'node:util';
import { fileURLToPath } from 'node:url';
import test from 'node:test';

const execFileAsync = promisify(execFile);
import { startBridge } from './helpers.mjs';
import {
  assertOwnerApprovalUnlocked,
  changeRequirement,
  isOwnerApprovalBlocked,
  projectRequirements,
} from '../src/routes/project-requirements.mjs';
import { createFlowPipeline } from '../src/flow/pipeline.mjs';
import { createFlowStore } from '../src/flow/store.mjs';
import { createFlowRequirements } from '../src/flow/requirements.mjs';
import { createMonetInbox } from '../src/monet/inbox.mjs';
import { createProjectStore } from '../src/routes/projects.mjs';
import { createSessionStore } from '../src/sessions/store.mjs';
import { createDecisionStore } from '../src/decisions/store.mjs';

const BIN = fileURLToPath(new URL('../src/cli.mjs', import.meta.url));
const MONET_TOKEN = 'A'.repeat(43);
const MONET_TOKEN_HASH = createHash('sha256').update(MONET_TOKEN).digest('hex');

function rpc(stateDir, payload) {
  const res = spawnSync(process.execPath, [BIN, 'projects', 'rpc'], {
    input: JSON.stringify(payload),
    encoding: 'utf8',
    env: { ...process.env, LAA_BRIDGE_STATE_DIR: stateDir },
  });
  return { status: res.status, body: JSON.parse(res.stdout) };
}

async function cli(stateDir, args, extraEnv = {}) {
  try {
    const { stdout } = await execFileAsync(process.execPath, [BIN, ...args], {
      encoding: 'utf8',
      env: { ...process.env, LAA_BRIDGE_STATE_DIR: stateDir, ...extraEnv },
    });
    return { status: 0, body: JSON.parse(stdout) };
  } catch (err) {
    return { status: err.code ?? 1, body: JSON.parse(err.stdout) };
  }
}

function fakeAdapter() {
  let seq = 0;
  return {
    origin: 'laa-bridge',
    calls: [],
    async create(spec) {
      seq += 1;
      this.calls.push(spec);
      return {
        sessionId: `00000000-0000-4000-8000-${String(seq).padStart(12, '0')}`,
        requested: { provider: 'antigravity', model: 'gemini-4-neon', effort: 'high' },
      };
    },
  };
}

async function boot(t) {
  const adapter = fakeAdapter();
  const api = await startBridge({
    monet: { tokenHash: MONET_TOKEN_HASH },
    sessions: {
      adapter,
      quotaGate: () => ({ decision: 'allow' }),
      options: () => ({
        defaultProfile: 'neon-high',
        profiles: [{ id: 'neon-high', provider: 'antigravity', model: 'gemini-4-neon', effort: 'high', available: true }],
      }),
    },
    flow: {
      config: {
        tickMs: 60_000, retryMs: 60_000, maxRunningPackages: 1, maxRework: 1,
        staff: { rosterFile: '/nonexistent', min: 0, max: 0, timeoutMs: 1000, outputLimitBytes: 4096, hermesBin: '/nonexistent' },
        advisor: { enabled: false, order: [] },
        implementation: { defaultProfile: 'neon-high', allowedProfiles: ['neon-high'] },
        session: { mode: 'bypass' },
        inbox: { leaseMs: 60_000, maxAttempts: 2, verifyOrigins: ['hermes-conduit'], offerOpenDecisions: false },
      },
      oneshot: async () => ({ state: 'absent', text: '', reason: 'dry', ms: 0 }),
    },
  });
  t.after(() => api.close());
  const token = await api.token();
  const port = new URL(api.base).port;
  return { api, token, adapter, port };
}

async function monetFetch(api, path, body, token = MONET_TOKEN) {
  const res = await fetch(`${api.base}${path}`, {
    method: 'POST',
    headers: {
      ...(token ? { authorization: `Bearer ${token}` } : {}),
      'content-type': 'application/json',
    },
    body: JSON.stringify(body),
  });
  return { status: res.status, body: await res.json() };
}

test('Path 1 & 2: locked requirement blocks all start entrypoints and rejects AI unlock attempts', async (t) => {
  const { api, token, adapter, port } = await boot(t);

  const created = await api.request('/v1/projects', {
    method: 'POST', token, key: 'p-1', body: { name: 'Studio｜承認ロック試験' },
  });
  assert.equal(created.status, 201);
  const project = created.body.data;

  // Owner adds requirement (default unlocked / backward compatible)
  const added = await api.request(`/v1/projects/${project.id}/requirements`, {
    method: 'POST', token, key: 'r-add-1',
    headers: { 'if-match': project.etag },
    body: { title: 'HP改善とPR動画組込', source: 'owner', requestId: 'req-hp-pr-1' },
  });
  assert.equal(added.status, 201);
  const reqRow = added.body.data.requirements[0];
  assert.equal(isOwnerApprovalBlocked(reqRow), false);

  // AI agent CAN lock a requirement via projects rpc (author='agent')
  const locked = rpc(api.stateDir, {
    op: 'requirement_update',
    project: project.id,
    requirementId: reqRow.id,
    etag: added.body.data.etag,
    body: { requiresOwnerApproval: true, approvalReason: '他の残要件を先に完了してから着手する' },
  });
  assert.equal(locked.status, 0);
  assert.equal(locked.body.ok, true);
  const lockedReq = locked.body.data.requirements[0];
  assert.equal(lockedReq.requiresOwnerApproval, true);
  assert.equal(lockedReq.ownerApprovalState, 'pending');
  assert.equal(lockedReq.ownerApprovedAt, null);
  assert.equal(lockedReq.approvalReason, '他の残要件を先に完了してから着手する');
  const lockedEtag = locked.body.data.etag;

  // Path 1a: personal-agent prepare is hard-blocked (403 owner_approval_required)
  const prep = rpc(api.stateDir, {
    op: 'prepare', project: project.id, requirementId: reqRow.id, prompt: 'start work',
  });
  assert.notEqual(prep.status, 0);
  assert.equal(prep.body.ok, false);
  assert.equal(prep.body.error, 'owner_approval_required');
  assert.equal(prep.body.status, 403);
  assert.equal(prep.body.details.requirementId, reqRow.id);

  // Path 1b: POST /v1/sessions linked to requirementId is hard-blocked (403 owner_approval_required)
  const sesRes = await api.request('/v1/sessions', {
    method: 'POST', token, key: 's-block-1',
    body: {
      requestId: 'ses-block-1',
      projectId: project.id,
      requirementId: reqRow.id,
      profile: 'neon-high',
      prompt: 'start session for locked requirement',
    },
  });
  assert.equal(sesRes.status, 403);
  assert.equal(sesRes.body.error.code, 'owner_approval_required');
  assert.equal(sesRes.body.error.details.requirementId, reqRow.id);
  assert.equal(adapter.calls.length, 0, 'no Work session may be spawned when locked');

  // Path 1c: POST /v1/flows with explicit requirementId is hard-blocked (403)
  const flowById = await monetFetch(api, '/v1/flows', {
    projectId: project.id,
    requirementId: reqRow.id,
    requestId: 'flw-req-by-id',
    title: '別タイトルでもID一致で停止',
    size: 'S',
    dryStaff: true,
  });
  assert.equal(flowById.status, 403);
  assert.equal(flowById.body.error.code, 'owner_approval_required');

  // Path 1d: POST /v1/flows matching locked requirement requestId or title (without requirementId) is hard-blocked (403)
  const flowByTitle = await monetFetch(api, '/v1/flows', {
    projectId: project.id,
    requestId: 'flw-req-by-title',
    title: 'HP改善とPR動画組込',
    size: 'S',
    dryStaff: true,
  });
  assert.equal(flowByTitle.status, 403);
  assert.equal(flowByTitle.body.error.code, 'owner_approval_required');

  const flowByReqId = await monetFetch(api, '/v1/flows', {
    projectId: project.id,
    requestId: 'req-hp-pr-1',
    title: '別名で依頼IDが同じ',
    size: 'S',
    dryStaff: true,
  });
  assert.equal(flowByReqId.status, 403);
  assert.equal(flowByReqId.body.error.code, 'owner_approval_required');

  // Path 1e: AI agent trying to transition locked requirement to in_progress is blocked (403)
  const startStatus = rpc(api.stateDir, {
    op: 'requirement_update', project: project.id, requirementId: reqRow.id, etag: lockedEtag,
    body: { status: 'in_progress' },
  });
  assert.equal(startStatus.body.ok, false);
  assert.equal(startStatus.body.error, 'owner_approval_required');

  // Path 2a: AI agent trying to clear requiresOwnerApproval / self-approve / withdraw is rejected (403)
  for (const badBody of [
    { requiresOwnerApproval: false },
    { ownerApprovalState: 'approved' },
    { ownerApprovalState: 'none' },
    { ownerApprovedAt: '2026-12-02T00:00:00.000Z' },
    { ownerApprovedBy: 'owner' },
    { ownerApprovalNote: 'self approved' },
  ]) {
    const attempt = rpc(api.stateDir, {
      op: 'requirement_update', project: project.id, requirementId: reqRow.id, etag: lockedEtag,
      body: badBody,
    });
    assert.equal(attempt.body.ok, false, `must reject ${JSON.stringify(badBody)}`);
    assert.equal(attempt.body.error, 'owner_approval_unlock_forbidden');
    assert.equal(attempt.body.status, 403);
  }

  const withdrawAttempt = rpc(api.stateDir, {
    op: 'requirement_withdraw', project: project.id, requirementId: reqRow.id, etag: lockedEtag,
    body: { reason: 'ロック回避で取下げ' },
  });
  assert.equal(withdrawAttempt.body.ok, false);
  assert.equal(withdrawAttempt.body.error, 'requirement_withdraw_forbidden');

  // Path 2b: Path B monet endpoint refuses missing/wrong Monet token AND refuses empty ownerInstruction
  const noToken = await monetFetch(api, `/v1/monet/projects/${project.id}/requirements/${reqRow.id}/owner-approval`, {
    action: 'approve', ownerInstruction: '社長指示：承認',
  }, null);
  assert.equal(noToken.status, 403);
  assert.equal(noToken.body.error.code, 'monet_caller_required');

  const noInstr = await monetFetch(api, `/v1/monet/projects/${project.id}/requirements/${reqRow.id}/owner-approval`, {
    action: 'approve', ownerInstruction: '   ',
  });
  assert.equal(noInstr.status, 400);
  assert.equal(noInstr.body.error.code, 'owner_instruction_required');

  // CLI approve without LAA_BRIDGE_MONET_TOKEN fails with 403 monet_caller_required
  const cliNoCred = await cli(api.stateDir, [
    'projects', 'approve', project.id, reqRow.id, '--owner-instruction', '社長指示：着手許可', '--json',
  ], { LAA_BRIDGE_PORT: String(port), LAA_BRIDGE_MONET_TOKEN: '' });
  assert.notEqual(cliNoCred.status, 0);
  assert.equal(cliNoCred.body.error, 'monet_caller_required');
});

test('Path 3: owner approval via Path A (UI device) and Path B (Monet owner instruction) unlocks start and logs audit', async (t) => {
  const { api, token, adapter, port } = await boot(t);

  const created = await api.request('/v1/projects', {
    method: 'POST', token, key: 'p-3', body: { name: 'Gazania｜承認解除試験' },
  });
  const project = created.body.data;

  const added = await api.request(`/v1/projects/${project.id}/requirements`, {
    method: 'POST', token, key: 'r-add-3',
    headers: { 'if-match': project.etag },
    body: { title: 'Gazania実戦仕上げ', source: 'owner', requiresOwnerApproval: true, approvalReason: '他要件を先に完了' },
  });
  assert.equal(added.status, 201);
  const reqRow = added.body.data.requirements[0];
  assert.equal(isOwnerApprovalBlocked(reqRow), true);

  // Path A: Owner directly approves from Hortensia UI (paired device endpoint)
  const approvedA = await api.request(`/v1/projects/${project.id}/requirements/${reqRow.id}/approval`, {
    method: 'POST', token, key: 'r-approve-a',
    headers: { 'if-match': added.body.data.etag },
    body: { action: 'approve', reason: 'Hortensia UIから承認' },
  });
  assert.equal(approvedA.status, 200);
  const afterA = approvedA.body.data.requirements[0];
  assert.equal(afterA.requiresOwnerApproval, true);
  assert.equal(afterA.ownerApprovalState, 'approved');
  assert.ok(afterA.ownerApprovedAt);
  assert.equal(isOwnerApprovalBlocked(afterA), false);

  // Now prepare & session create SUCCEED!
  const prepA = rpc(api.stateDir, {
    op: 'prepare', project: project.id, requirementId: reqRow.id, prompt: 'proceed after approval',
  });
  assert.equal(prepA.status, 0);
  assert.equal(prepA.body.ok, true);

  const sesA = await api.request('/v1/sessions', {
    method: 'POST', token, key: 's-ok-a',
    body: {
      requestId: 'ses-ok-a', projectId: project.id, requirementId: reqRow.id,
      profile: 'neon-high', prompt: 'run approved requirement',
    },
  });
  assert.equal(sesA.status, 201);
  assert.equal(adapter.calls.length, 1);

  // Re-lock via CLI `projects lock` -> blocked again!
  const relocked = await cli(api.stateDir, ['projects', 'lock', project.id, reqRow.id, '--reason', '再停止', '--json']);
  assert.equal(relocked.status, 0);
  assert.equal(relocked.body.data.requirements[0].ownerApprovalState, 'pending');
  const blockedAgain = rpc(api.stateDir, {
    op: 'prepare', project: project.id, requirementId: reqRow.id, prompt: 'blocked again',
  });
  assert.equal(blockedAgain.body.ok, false);
  assert.equal(blockedAgain.body.error, 'owner_approval_required');

  // Path B: Explicit owner instruction via Monet-authenticated endpoint / CLI
  const approvedB = await cli(api.stateDir, [
    'projects', 'approve', project.id, reqRow.id,
    '--owner-instruction', '2026-12-02 社長明示指示：Gazaniaの着手ロックを解除して進めてよい',
    '--json',
  ], { LAA_BRIDGE_PORT: String(port), LAA_BRIDGE_MONET_TOKEN: MONET_TOKEN });
  assert.equal(approvedB.status, 0);
  assert.equal(approvedB.body.ok, true);
  assert.equal(approvedB.body.data.auditLogged, true);
  assert.equal(approvedB.body.data.requirement.ownerApprovalState, 'approved');
  assert.equal(approvedB.body.data.requirement.ownerApprovedBy, 'owner_instruction');

  // Now flow start succeeds!
  const flowOk = await monetFetch(api, '/v1/flows', {
    projectId: project.id,
    requirementId: reqRow.id,
    requestId: 'flw-ok-b',
    title: 'Gazania実戦仕上げ',
    size: 'S',
    dryStaff: true,
  });
  assert.equal(flowOk.status, 201);

  // Verify audit log persisted both Path A and Path B entries
  const auditLines = readFileSync(join(api.stateDir, 'owner-approval-audit.jsonl'), 'utf8')
    .trim().split('\n').map((l) => JSON.parse(l));
  assert.ok(auditLines.some((e) => e.route === 'owner_device_approval' && e.after.ownerApprovalState === 'approved'));
  assert.ok(auditLines.some((e) => e.route === 'monet_owner_instruction' && e.ownerInstruction.includes('社長明示指示')));
});

test('Path 4: existing unlocked requirements remain fully backward-compatible and unaffected', async (t) => {
  const { api, token, adapter } = await boot(t);

  const created = await api.request('/v1/projects', {
    method: 'POST', token, key: 'p-4', body: { name: '通常プロジェクト' },
  });
  const project = created.body.data;
  const added = await api.request(`/v1/projects/${project.id}/requirements`, {
    method: 'POST', token, key: 'r-add-4',
    headers: { 'if-match': project.etag },
    body: { title: '通常の要件（ロックなし）', source: 'owner' },
  });
  assert.equal(added.status, 201);
  const reqRow = added.body.data.requirements[0];
  assert.equal(reqRow.requiresOwnerApproval, undefined);
  assert.equal(isOwnerApprovalBlocked(reqRow), false);
  assert.doesNotThrow(() => assertOwnerApprovalUnlocked(reqRow));

  // prepare succeeds
  const prep = rpc(api.stateDir, {
    op: 'prepare', project: project.id, requirementId: reqRow.id, prompt: 'ordinary work',
  });
  assert.equal(prep.status, 0);
  assert.equal(prep.body.ok, true);

  // session create succeeds
  const ses = await api.request('/v1/sessions', {
    method: 'POST', token, key: 's-ok-4',
    body: {
      requestId: 'ses-ok-4', projectId: project.id, requirementId: reqRow.id,
      profile: 'neon-high', prompt: 'ordinary session',
    },
  });
  assert.equal(ses.status, 201);
  assert.equal(adapter.calls.length, 1);

  // agent status update succeeds
  const upd = rpc(api.stateDir, {
    op: 'requirement_update', project: project.id, requirementId: reqRow.id,
    etag: added.body.data.etag, body: { status: 'in_progress' },
  });
  assert.equal(upd.status, 0);
  assert.equal(upd.body.data.requirements[0].status, 'in_progress');
});

test('In-flight flow package dispatch is hard-blocked if requirement is locked before dispatch', async (t) => {
  const dir = (await boot(t)).api.stateDir;
  const projects = createProjectStore({ file: join(dir, 'projects.json') });
  const flows = createFlowStore({ dir });
  const inbox = createMonetInbox({ dir });
  const requirements = createFlowRequirements({ projects });
  const sessionStore = createSessionStore({ file: join(dir, 'sessions.json') });
  const decisionStore = createDecisionStore({ dir });

  const iso = new Date().toISOString();
  projects.mutate((all) => {
    all.prj_111111111111 = {
      id: 'prj_111111111111', name: 'P', nameSource: 'owner', version: 1, createdAt: iso, updatedAt: iso, requirements: [],
    };
  });
  const reqRow = requirements.add('prj_111111111111', {
    title: '途中でロックされる要件', source: 'owner', requiresOwnerApproval: true, approvalReason: '途中停止',
  }, 'bridge');

  let startedSessions = 0;
  const pipeline = createFlowPipeline({
    flows, inbox, requirements, projects, sessionStore, decisionStore,
    runners: {
      runStaff: async () => ({ state: 'absent', reason: 'dry', ms: 0 }),
      startSession: async () => { startedSessions += 1; return { sessionId: 'ses_0000000000000001' }; },
      lastReply: async () => '',
      send: async () => {},
      stop: async () => {},
    },
    config: () => ({
      tickMs: 60_000, retryMs: 60_000, maxRunningPackages: 1, maxRework: 1,
      staff: { rosterFile: '/nonexistent', min: 0, max: 0, timeoutMs: 1000, outputLimitBytes: 4096, hermesBin: '/nonexistent' },
      advisor: { enabled: false, order: [] },
      implementation: { defaultProfile: 'opus-high', allowedProfiles: ['opus-high'] },
      session: { mode: 'bypass' },
      inbox: { leaseMs: 60_000, maxAttempts: 2, verifyOrigins: [], offerOpenDecisions: false },
    }),
  });

  // Simulate an existing flow that reached 'dispatching' right as the requirement became locked
  const { flow } = flows.create({
    projectId: 'prj_111111111111', requestId: 'inflight-1', size: 'S', risk: [], dryStaff: true,
    request: { title: '途中でロックされる要件', details: null, ownerText: null, repo: null, refs: [] },
  });
  flows.advance(flow.id, 'intake', 'dispatching', {
    requirementIds: [reqRow.id],
    design: { schema: 'v1', summary: 's', risks: [], source: 'synthesized' },
    packages: [{
      id: 'wp1', requirementId: reqRow.id, title: '実装', profile: 'opus-high', repo: null, owns: [], after: [],
      purpose: 'p', completion: 'c', scope: 's', verification: '', prompt: 'run', task: null, sessionId: null, state: 'waiting', rework: 0, startedAt: null,
    }],
  });

  await pipeline.run(flow.id);
  const after = flows.get(flow.id);
  assert.equal(startedSessions, 0, 'locked requirement must prevent package session dispatch');
  assert.equal(after.state, 'failed');
  assert.equal(after.failure.code, 'owner_approval_required');
});
