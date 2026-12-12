import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash, randomBytes } from 'node:crypto';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { startBridge } from './helpers.mjs';
import {
  createAllStaffFollowupStore,
  decorateFollowup,
  evaluateFollowupTriggers,
  resolveOwnerApprovalLock,
} from '../src/all-staff-followups.mjs';
import { followupsCommand } from '../src/cli-followups.mjs';
import { createProjectStore } from '../src/routes/projects.mjs';
import { ownerMessageSha256 } from '../src/all-staff-intake.mjs';

function makeMonetToken() {
  const token = randomBytes(32).toString('base64url');
  const hash = createHash('sha256').update(token, 'utf8').digest('hex');
  return { token, hash };
}

test('evaluateFollowupTriggers handles all trigger types and preserves owner-approval locks', () => {
  const nowMs = Date.parse('2026-12-02T10:00:00Z');
  const projectsById = new Map([
    ['prj_000000000001', {
      id: 'prj_000000000001',
      name: 'Hortensia',
      requirements: [
        { id: 'req_000000000001', title: 'R1', status: 'completed', order: 0 },
        { id: 'req_000000000002', title: 'R2', status: 'completed', order: 1 },
        {
          id: 'req_000000000003',
          title: 'Gazania Lock',
          status: 'not_started',
          order: 2,
          requiresOwnerApproval: true,
          ownerApprovalState: 'pending',
          ownerApprovedAt: null,
          approvalReason: '他の残要件を先に完了してから着手する',
        },
      ],
    }],
    ['prj_000000000002', {
      id: 'prj_000000000002',
      name: 'Other',
      requirements: [
        { id: 'req_000000000010', title: 'Open Req', status: 'in_progress', order: 0 },
      ],
    }],
  ]);

  const sessionsById = new Map([
    ['ses_0000000000000001', {
      id: 'ses_0000000000000001',
      phase: 'awaiting_review',
      delegate: { sessionId: '01a23214-8993-8c0d-ba49-5b463827aff1' },
    }],
    ['ses_0000000000000002', {
      id: 'ses_0000000000000002',
      phase: 'closed',
      archivedAt: '2026-12-02T09:50:00Z',
    }],
  ]);

  const items = [
    {
      id: 'fup_000000000001',
      title: 'Session UUID awaiting_review only',
      instruction: 'Merge after 01a23214',
      status: 'waiting',
      requiresOwnerApproval: false,
      trigger: { type: 'session_completed', sessionIds: ['01a23214-8993-8c0d-ba49-5b463827aff1'], conditionText: '01a23214完了後' },
      target: {},
    },
    {
      id: 'fup_000000000002',
      title: 'Closed session',
      instruction: 'Follow up closed session',
      status: 'waiting',
      requiresOwnerApproval: false,
      trigger: { type: 'session_completed', sessionIds: ['ses_0000000000000002'], conditionText: 'S2完了後' },
      target: {},
    },
    {
      id: 'fup_000000000003',
      title: 'All pending except locked target',
      instruction: 'Start Gazania after R1+R2 finish',
      status: 'waiting',
      requiresOwnerApproval: false,
      trigger: { type: 'all_pending_except', projectId: 'prj_000000000001', requirementIds: [], conditionText: '他要件完了後' },
      target: { projectId: 'prj_000000000001', requirementId: 'req_000000000003' },
    },
    {
      id: 'fup_000000000004',
      title: 'Project requirements completed',
      instruction: 'Deploy after R1 and R2',
      status: 'waiting',
      requiresOwnerApproval: false,
      trigger: { type: 'project_requirements_completed', projectId: 'prj_000000000001', requirementIds: ['req_000000000001', 'req_000000000002'], conditionText: 'R1/R2完了後' },
      target: {},
    },
    {
      id: 'fup_000000000005',
      title: 'Scheduled time reached',
      instruction: 'Check evening report',
      status: 'waiting',
      requiresOwnerApproval: false,
      trigger: { type: 'time', afterAt: '2026-12-02T09:30:00Z', conditionText: '18:30 JST以降' },
      target: {},
    },
    {
      id: 'fup_000000000006',
      title: 'Scheduled time future',
      instruction: 'Future task',
      status: 'waiting',
      requiresOwnerApproval: false,
      trigger: { type: 'time', afterAt: '2026-12-02T12:00:00Z', conditionText: '21:00 JST以降' },
      target: {},
    },
    {
      id: 'fup_000000000007',
      title: 'Manual only',
      instruction: 'Wait for owner nod',
      status: 'waiting',
      requiresOwnerApproval: false,
      trigger: { type: 'manual', conditionText: '手動確認' },
      target: {},
    },
  ];

  const result = evaluateFollowupTriggers(items, { nowMs, projectsById, sessionsById });

  // awaiting_review alone is NOT treated as verified completion by default
  assert.equal(result.waiting.some((w) => w.id === 'fup_000000000001'), true);
  assert.equal(result.waiting.some((w) => w.id === 'fup_000000000006'), true);
  assert.equal(result.waiting.some((w) => w.id === 'fup_000000000007'), true);

  // 4 items transitioned to ready: closed session, all_pending_except (locked!), project_reqs, time reached
  const transitionedIds = result.transitions.map((t) => t.id).sort();
  assert.deepEqual(transitionedIds, [
    'fup_000000000002',
    'fup_000000000003',
    'fup_000000000004',
    'fup_000000000005',
  ]);

  const lockedTransition = result.transitions.find((t) => t.id === 'fup_000000000003');
  assert.equal(lockedTransition.to, 'ready');
  assert.equal(lockedTransition.canAutoStart, false);
  assert.equal(lockedTransition.requiresOwnerConfirmation, true);
  assert.equal(lockedTransition.notificationKind, 'ready_for_owner_confirmation');
  assert.equal(lockedTransition.lock.blocked, true);
  assert.equal(lockedTransition.lock.source, 'requirement_lock');

  const unlockedTransition = result.transitions.find((t) => t.id === 'fup_000000000002');
  assert.equal(unlockedTransition.canAutoStart, true);
  assert.equal(unlockedTransition.requiresOwnerConfirmation, false);

  // Explicit completedSessionIds marks the UUID session completed
  const secondPass = evaluateFollowupTriggers([items[0]], {
    nowMs,
    projectsById,
    sessionsById,
    completedSessionIds: ['01a23214-8993-8c0d-ba49-5b463827aff1'],
  });
  assert.equal(secondPass.transitions.length, 1);
  assert.equal(secondPass.transitions[0].id, 'fup_000000000001');
});

test('HTTP CRUD, dual auth (owner device + Monet token), persistence across restart, and owner-approval lock enforcement', async () => {
  const monet = makeMonetToken();
  const sentNotices = [];
  let clockMs = Date.parse('2026-12-02T09:00:00Z');
  const bridge = await startBridge({
    now: () => clockMs,
    monet: {
      tokenHash: monet.hash,
      proactiveMode: () => 'live',
      proactiveNightBehavior: () => 'quiet',
      notify: async (payload) => {
        sentNotices.push(payload);
        return { delivered: true };
      },
    },
  });

  try {
    const ownerToken = await bridge.token(['sessions:read', 'sessions:write']);
    const readOnlyToken = await bridge.token(['sessions:read']);

    // Unauthenticated rejected
    const unauth = await bridge.request('/v1/monet/all-staff/followups');
    assert.equal(unauth.status, 401);

    // Insufficient scope rejected on POST
    const forbidden = await bridge.request('/v1/monet/all-staff/followups', {
      method: 'POST',
      token: readOnlyToken,
      body: { title: 'Test', instruction: 'Do X' },
    });
    assert.equal(forbidden.status, 403);
    assert.equal(forbidden.body.error.code, 'insufficient_scope');

    // Create a Project with one completed requirement and one owner-approval locked requirement
    const createdProject = await bridge.request('/v1/projects', {
      method: 'POST',
      token: ownerToken,
      key: 'prj-create-1',
      body: { name: 'Gazania Project' },
    });
    assert.equal(createdProject.status, 201);
    const projectId = createdProject.body.data.id;
    let projectEtag = createdProject.body.data.etag;

    const addReq1 = await bridge.request(`/v1/projects/${projectId}/requirements`, {
      method: 'POST',
      token: ownerToken,
      key: 'req-add-1',
      headers: { 'if-match': projectEtag },
      body: { title: '基盤整備', source: 'owner' },
    });
    assert.equal(addReq1.status, 201);
    const req1Id = addReq1.body.data.requirements[0].id;
    projectEtag = addReq1.body.data.etag;

    const addReq2 = await bridge.request(`/v1/projects/${projectId}/requirements`, {
      method: 'POST',
      token: ownerToken,
      key: 'req-add-2',
      headers: { 'if-match': projectEtag },
      body: { title: 'Gazania着手', source: 'owner', requiresOwnerApproval: true, approvalReason: '社長承認後に着手' },
    });
    assert.equal(addReq2.status, 201);
    const req2Id = addReq2.body.data.requirements[1].id;
    projectEtag = addReq2.body.data.etag;

    // Monet creates a follow-up item linked to locked req2 waiting on req1
    const createdFollowup = await bridge.request('/v1/monet/all-staff/followups', {
      method: 'POST',
      token: monet.token,
      body: {
        title: 'Gazania着手の確認',
        instruction: '基盤整備が終わったらGazania着手を進めてほしい',
        trigger: {
          type: 'project_requirements_completed',
          projectId,
          requirementIds: [req1Id],
          conditionText: '基盤整備が完了したら',
        },
        target: {
          projectId,
          requirementId: req2Id,
          assignTo: 'laa-monet',
        },
      },
    });
    assert.equal(createdFollowup.status, 201);
    const fup = createdFollowup.body.data.item;
    assert.match(fup.id, /^fup_[0-9a-f]{12}$/);
    assert.equal(fup.source, 'monet');
    assert.equal(fup.status, 'waiting');
    assert.equal(fup.requiresOwnerApproval, true);
    assert.equal(fup.ownerApprovalBlocked, true);
    assert.equal(fup.ownerApprovalLockSource, 'requirement_lock');
    assert.equal(fup.linkedProjectName, 'Gazania Project');
    assert.equal(fup.linkedRequirementTitle, 'Gazania着手');

    // Persistence across Bridge restart
    await bridge.restart();
    const listedAfterRestart = await bridge.request('/v1/monet/all-staff/followups', { token: ownerToken });
    assert.equal(listedAfterRestart.status, 200);
    assert.equal(listedAfterRestart.body.data.items.length, 1);
    assert.equal(listedAfterRestart.body.data.counts.active, 1);
    assert.equal(listedAfterRestart.body.data.counts.waiting, 1);

    // Monet cannot unlock requiresOwnerApproval
    const unlockAttempt = await bridge.request(`/v1/monet/all-staff/followups/${fup.id}`, {
      method: 'PATCH',
      token: monet.token,
      body: { requiresOwnerApproval: false },
    });
    assert.equal(unlockAttempt.status, 403);
    assert.equal(unlockAttempt.body.error.code, 'owner_approval_unlock_forbidden');

    // Complete req1, then evaluate follow-ups via Monet with notify: true
    const completeReq1 = await bridge.request(`/v1/projects/${projectId}/requirements/${req1Id}`, {
      method: 'PATCH',
      token: ownerToken,
      key: 'req-done-1',
      headers: { 'if-match': projectEtag },
      body: { status: 'completed' },
    });
    assert.equal(completeReq1.status, 200);

    const evaluated = await bridge.request('/v1/monet/all-staff/followups/evaluate', {
      method: 'POST',
      token: monet.token,
      body: { notify: true },
    });
    assert.equal(evaluated.status, 200);
    assert.equal(evaluated.body.data.transitions.length, 1);
    assert.equal(evaluated.body.data.transitions[0].to, 'ready');
    assert.equal(evaluated.body.data.transitions[0].canAutoStart, false);
    assert.equal(evaluated.body.data.transitions[0].requiresOwnerConfirmation, true);
    assert.equal(sentNotices.length, 1);
    assert.equal(sentNotices[0].deepLink, 'laa://chat/all-staff');

    // Monet MUST be blocked from auto-triggering a locked follow-up
    const monetTrigger = await bridge.request(`/v1/monet/all-staff/followups/${fup.id}/trigger`, {
      method: 'POST',
      token: monet.token,
      body: {},
    });
    assert.equal(monetTrigger.status, 403);
    assert.equal(monetTrigger.body.error.code, 'owner_approval_required');

    // Owner device without ownerConfirmed also gets 403 so UI prompts explicitly
    const ownerUnconfirmed = await bridge.request(`/v1/monet/all-staff/followups/${fup.id}/trigger`, {
      method: 'POST',
      token: ownerToken,
      body: {},
    });
    assert.equal(ownerUnconfirmed.status, 403);
    assert.equal(ownerUnconfirmed.body.error.code, 'owner_approval_required');

    // Owner device WITH ownerConfirmed: true hands off to All Staff while keeping project requirement lock intact
    const ownerConfirmed = await bridge.request(`/v1/monet/all-staff/followups/${fup.id}/trigger`, {
      method: 'POST',
      token: ownerToken,
      body: { ownerConfirmed: true },
    });
    assert.equal(ownerConfirmed.status, 200);
    assert.equal(ownerConfirmed.body.data.item.status, 'triggered');
    assert.match(ownerConfirmed.body.data.handoffMessage, /Gazania着手の確認/);

    // Underlying Project requirement lock in projects.json is STILL locked!
    const projectAfter = await bridge.request(`/v1/projects/${projectId}`, { token: ownerToken });
    const req2After = projectAfter.body.data.requirements.find((r) => r.id === req2Id);
    assert.equal(req2After.requiresOwnerApproval, true);
    assert.equal(req2After.ownerApprovalState, 'pending');

    // Delete item cleanly
    const deleted = await bridge.request(`/v1/monet/all-staff/followups/${fup.id}`, {
      method: 'DELETE',
      token: ownerToken,
    });
    assert.equal(deleted.status, 200);
    assert.equal(deleted.body.data.deleted, true);
  } finally {
    await bridge.close();
  }
});

test('CLI `laa-bridge followups` supports add, list, evaluate, lock protection, complete, and delete', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-followups-cli-'));
  const replyResolver = ({ noteKey, messageUid }) => {
    if (noteKey === 'laa-owner-note:evt_cli_ok') {
      return { kind: 'note', messageUid: 'a'.repeat(32), noteKey, at: '2026-12-02T10:05:00Z' };
    }
    if (messageUid) return { kind: 'turn', messageUid, noteKey: null, at: '2026-12-02T10:05:00Z' };
    return null;
  };
  const runCli = async (args, nowMs = Date.parse('2026-12-02T10:00:00Z')) => {
    let out = '';
    const code = await followupsCommand(args, {
      stateDir: dir,
      now: () => nowMs,
      replyResolver,
      out: (chunk) => { out += String(chunk); },
      errOut: () => {},
    });
    return { code, json: out.trim() ? JSON.parse(out.trim()) : null };
  };

  try {
    // Seed a locked project requirement to verify CLI lock enforcement
    const projects = createProjectStore({ file: join(dir, 'projects.json') });
    projects.mutate((all) => {
      all.prj_111111111111 = {
        id: 'prj_111111111111',
        name: 'Test Project',
        version: 1,
        requirements: [
          {
            id: 'req_111111111111',
            title: 'Locked Req',
            status: 'not_started',
            order: 0,
            requiresOwnerApproval: true,
            ownerApprovalState: 'pending',
            ownerApprovedAt: null,
          },
        ],
      };
    });

    const added = await runCli([
      'add',
      '--title', '承認ロック付きフォローアップ',
      '--instruction', '01a23214が終わったら確認する',
      '--trigger-type', 'session_completed',
      '--session', '01a23214-8993-8c0d-ba49-5b463827aff1',
      '--condition', 'Harness最適化完了後',
      '--target-project', 'prj_111111111111',
      '--target-requirement', 'req_111111111111',
      '--json',
    ]);
    assert.equal(added.code, 0);
    assert.equal(added.json.ok, true);
    const id = added.json.data.item.id;
    assert.equal(added.json.data.item.ownerApprovalBlocked, true);

    // Evaluate with completed session transitions waiting -> ready (NOT triggered)
    const evaluated = await runCli([
      'evaluate',
      '--completed-session', '01a23214-8993-8c0d-ba49-5b463827aff1',
      '--json',
    ]);
    assert.equal(evaluated.code, 0);
    assert.equal(evaluated.json.data.transitions.length, 1);
    assert.equal(evaluated.json.data.transitions[0].requiresOwnerConfirmation, true);

    // CLI trigger MUST fail with 403 (exit code 4) on locked item
    const triggered = await runCli(['trigger', id, '--json']);
    assert.equal(triggered.code, 4);
    assert.equal(triggered.json.ok, false);
    assert.equal(triggered.json.error, 'owner_approval_required');

    // Unlocked follow-up triggers cleanly
    const unlocked = await runCli([
      'add',
      '--title', '通常フォローアップ',
      '--instruction', '確認メール下書きを作る',
      '--trigger-type', 'manual',
      '--json',
    ]);
    assert.equal(unlocked.code, 0);
    const unlockedId = unlocked.json.data.item.id;

    const trigOk = await runCli(['trigger', unlockedId, '--json']);
    assert.equal(trigOk.code, 0);
    assert.equal(trigOk.json.data.item.status, 'triggered');

    // I1 return gate: completing without an owner-facing reply fails with 409 (exit code 5)
    const blockedDone = await runCli(['complete', unlockedId, '--summary', 'メール下書きを保存済み', '--json']);
    assert.equal(blockedDone.code, 5);
    assert.equal(blockedDone.json.error, 'owner_reply_missing');

    const completed = await runCli([
      'complete', unlockedId,
      '--summary', 'メール下書きを保存済み',
      '--reply-key', 'laa-owner-note:evt_cli_ok',
      '--artifact', 'mail-draft:123',
      '--json',
    ]);
    assert.equal(completed.code, 0);
    assert.equal(completed.json.data.item.status, 'completed_pending_owner');
    assert.equal(completed.json.data.item.completionSummary, 'メール下書きを保存済み');
    assert.deepEqual(completed.json.data.item.verifiedArtifacts, ['mail-draft:123']);
    assert.equal(completed.json.data.item.ownerReply.kind, 'note');

    // Monet CLI cannot self-confirm final completion without --owner-confirmed
    const monetConfirmDenied = await runCli(['confirm', unlockedId, '--json']);
    assert.equal(monetConfirmDenied.code, 4);
    assert.equal(monetConfirmDenied.json.error, 'owner_confirmation_required');

    // Owner confirmation transitions completed_pending_owner -> completed
    const confirmed = await runCli(['confirm', unlockedId, '--owner-confirmed', '--json']);
    assert.equal(confirmed.code, 0);
    assert.equal(confirmed.json.data.item.status, 'completed');
    assert.ok(confirmed.json.data.item.ownerConfirmedAt);

    const listedActive = await runCli(['list', '--json']);
    assert.equal(listedActive.code, 0);
    assert.equal(listedActive.json.data.items.length, 1);
    assert.equal(listedActive.json.data.counts.active, 1);
    assert.equal(listedActive.json.data.counts.history, 1);

    const deleted = await runCli(['delete', id, '--json']);
    assert.equal(deleted.code, 0);
    assert.equal(deleted.json.data.deleted, true);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('HTTP owner-only final completion lifecycle: report-done -> confirm (owner only) -> reopen', async () => {
  const monet = makeMonetToken();
  const bridge = await startBridge({
    now: () => Date.parse('2026-12-02T13:00:00Z'),
    monet: { tokenHash: monet.hash },
    followups: {
      replyResolver: ({ noteKey }) => (noteKey === 'laa-owner-note:evt_http_ok'
        ? { kind: 'note', messageUid: 'b'.repeat(32), noteKey, at: '2026-12-02T13:05:00Z' }
        : null),
    },
  });
  try {
    const ownerToken = await bridge.token(['sessions:read', 'sessions:write']);
    const created = await bridge.request('/v1/monet/all-staff/followups', {
      method: 'POST',
      token: monet.token,
      body: {
        title: 'All Staff依頼一覧のUI改善',
        summary: 'チャットに埋もれず完了確認できる一覧へ刷新',
        instruction: 'All Staffで指示した内容を一覧化し、完了後に簡潔な完了内容を出して社長が最終完了する。',
        status: 'in_progress',
        linkedModel: 'gemini-4-neon',
        linkedEffort: 'xhigh',
      },
    });
    assert.equal(created.status, 201);
    const id = created.body.data.item.id;
    assert.equal(created.body.data.item.status, 'in_progress');
    assert.equal(created.body.data.item.linkedModel, 'gemini-4-neon');

    // Monet cannot set status=completed directly via PATCH
    const patchDenied = await bridge.request(`/v1/monet/all-staff/followups/${id}`, {
      method: 'PATCH',
      token: monet.token,
      body: { status: 'completed' },
    });
    assert.equal(patchDenied.status, 403);
    assert.equal(patchDenied.body.error.code, 'owner_confirmation_required');

    // I1: Monet report-done without a verified reply is blocked with 409 owner_reply_missing
    const reportBlocked = await bridge.request(`/v1/monet/all-staff/followups/${id}/report-done`, {
      method: 'POST',
      token: monet.token,
      body: { completionSummary: '完了報告のみ' },
    });
    assert.equal(reportBlocked.status, 409);
    assert.equal(reportBlocked.body.error.code, 'owner_reply_missing');

    // Monet reports work done with verified reply -> completed_pending_owner
    const reported = await bridge.request(`/v1/monet/all-staff/followups/${id}/report-done`, {
      method: 'POST',
      token: monet.token,
      body: {
        completionSummary: 'Bridge API・Hortensia UI・テストを反映し3端末配信済みです。',
        verifiedArtifacts: ['hermes-conduit@master', 'TestFlight'],
        reply: { noteKey: 'laa-owner-note:evt_http_ok' },
      },
    });
    assert.equal(reported.status, 200);
    assert.equal(reported.body.data.item.status, 'completed_pending_owner');
    assert.equal(reported.body.data.item.completionSummary, 'Bridge API・Hortensia UI・テストを反映し3端末配信済みです。');
    assert.deepEqual(reported.body.data.item.verifiedArtifacts, ['hermes-conduit@master', 'TestFlight']);
    assert.equal(reported.body.data.item.ownerReply.kind, 'note');

    // Counts reflect pendingOwner = 1
    const listed = await bridge.request('/v1/monet/all-staff/followups', { token: ownerToken });
    assert.equal(listed.body.data.counts.pendingOwner, 1);
    assert.equal(listed.body.data.counts.active, 1);

    // Monet cannot call /confirm
    const monetConfirm = await bridge.request(`/v1/monet/all-staff/followups/${id}/confirm`, {
      method: 'POST',
      token: monet.token,
      body: {},
    });
    assert.equal(monetConfirm.status, 403);
    assert.equal(monetConfirm.body.error.code, 'owner_confirmation_required');

    // Owner confirms final completion -> completed
    const ownerConfirm = await bridge.request(`/v1/monet/all-staff/followups/${id}/confirm`, {
      method: 'POST',
      token: ownerToken,
      body: {},
    });
    assert.equal(ownerConfirm.status, 200);
    assert.equal(ownerConfirm.body.data.item.status, 'completed');
    assert.ok(ownerConfirm.body.data.item.ownerConfirmedAt);

    // Owner can reopen with follow-up note
    const reopened = await bridge.request(`/v1/monet/all-staff/followups/${id}/reopen`, {
      method: 'POST',
      token: ownerToken,
      body: { note: 'ボタンの余白だけもう少し詰めて' },
    });
    assert.equal(reopened.status, 200);
    assert.equal(reopened.body.data.item.status, 'in_progress');
    assert.equal(reopened.body.data.item.reopenNote, 'ボタンの余白だけもう少し詰めて');
    assert.match(reopened.body.data.handoffMessage, /ボタンの余白だけもう少し詰めて/);
  } finally {
    await bridge.close();
  }
});

test('resolveOwnerApprovalLock clears block when target requirement is owner-approved', () => {
  const projects = {
    prj_222222222222: {
      id: 'prj_222222222222',
      requirements: [
        {
          id: 'req_222222222222',
          title: 'Approved Req',
          status: 'not_started',
          order: 0,
          requiresOwnerApproval: true,
          ownerApprovalState: 'approved',
          ownerApprovedAt: '2026-12-02T09:00:00Z',
        },
      ],
    },
  };
  const item = {
    id: 'fup_222222222222',
    requiresOwnerApproval: false,
    target: { projectId: 'prj_222222222222', requirementId: 'req_222222222222' },
  };
  const lock = resolveOwnerApprovalLock(item, projects);
  assert.equal(lock.blocked, false);
});

test('store backward compatibility reads items missing optional fields', () => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-followups-compat-'));
  try {
    const store = createAllStaffFollowupStore({ file: join(dir, 'all-staff-followups.json') });
    const created = store.create({
      title: 'Minimal item',
      instruction: 'Just do Y',
    });
    assert.equal(created.trigger.type, 'manual');
    assert.equal(created.target.projectId, null);
    assert.equal(created.requiresOwnerApproval, false);
    assert.equal(store.get(created.id).title, 'Minimal item');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('Path A and Path B project requirement unlock/approve/lock synchronize linked All Staff follow-ups', async () => {
  const monet = makeMonetToken();
  const bridge = await startBridge({
    now: () => Date.parse('2026-12-02T14:00:00Z'),
    monet: { tokenHash: monet.hash },
  });
  try {
    const ownerToken = await bridge.token(['sessions:read', 'sessions:write']);
    const createdProject = await bridge.request('/v1/projects', {
      method: 'POST',
      token: ownerToken,
      key: 'prj-sync-1',
      body: { name: 'Wave 3 Sync Project' },
    });
    assert.equal(createdProject.status, 201);
    const projectId = createdProject.body.data.id;
    let projectEtag = createdProject.body.data.etag;

    const addedReq = await bridge.request(`/v1/projects/${projectId}/requirements`, {
      method: 'POST',
      token: ownerToken,
      key: 'req-sync-1',
      headers: { 'if-match': projectEtag },
      body: { title: 'Wave 3 Gazania仕上げ', source: 'owner', requiresOwnerApproval: true, approvalReason: 'Wave 2完了後に着手' },
    });
    assert.equal(addedReq.status, 201);
    const reqId = addedReq.body.data.requirements[0].id;
    projectEtag = addedReq.body.data.etag;

    // Create linked follow-up (auto-locked) and an unlinked locked follow-up (must stay locked).
    const linked = await bridge.request('/v1/monet/all-staff/followups', {
      method: 'POST',
      token: monet.token,
      body: {
        title: 'Wave 3 フォローアップ',
        instruction: 'Gazania仕上げを開始する',
        target: { projectId, requirementId: reqId, assignTo: 'laa-monet' },
      },
    });
    assert.equal(linked.status, 201);
    const linkedId = linked.body.data.item.id;
    assert.equal(linked.body.data.item.requiresOwnerApproval, true);
    assert.equal(linked.body.data.item.ownerApprovalBlocked, true);

    const unlinked = await bridge.request('/v1/monet/all-staff/followups', {
      method: 'POST',
      token: monet.token,
      body: {
        title: '別件のロック付きフォローアップ',
        instruction: '別途確認後に実行',
        requiresOwnerApproval: true,
      },
    });
    assert.equal(unlinked.status, 201);
    const unlinkedId = unlinked.body.data.item.id;

    // Monet trigger is blocked before unlock.
    const blockedTrigger = await bridge.request(`/v1/monet/all-staff/followups/${linkedId}/trigger`, {
      method: 'POST',
      token: monet.token,
      body: {},
    });
    assert.equal(blockedTrigger.status, 403);
    assert.equal(blockedTrigger.body.error.code, 'owner_approval_required');

    // Path B unlock via Monet token + explicit ownerInstruction unlocks both requirement and linked follow-up.
    const unlocked = await bridge.request(`/v1/monet/projects/${projectId}/requirements/${reqId}/owner-approval`, {
      method: 'POST',
      token: monet.token,
      body: {
        action: 'unlock',
        ownerInstruction: '2026-12-02 社長明示指示：Wave 3ロック解除して着手してよい',
      },
    });
    assert.equal(unlocked.status, 200);
    assert.equal(unlocked.body.data.requirement.requiresOwnerApproval, false);
    assert.equal(unlocked.body.data.requirement.ownerApprovalState, 'none');
    assert.deepEqual(unlocked.body.data.syncedFollowupIds, [linkedId]);

    const linkedAfterUnlock = await bridge.request(`/v1/monet/all-staff/followups/${linkedId}`, { token: monet.token });
    assert.equal(linkedAfterUnlock.status, 200);
    assert.equal(linkedAfterUnlock.body.data.item.requiresOwnerApproval, false);
    assert.equal(linkedAfterUnlock.body.data.item.ownerApprovalBlocked, false);

    // Monet can now trigger the linked follow-up.
    const triggered = await bridge.request(`/v1/monet/all-staff/followups/${linkedId}/trigger`, {
      method: 'POST',
      token: monet.token,
      body: {},
    });
    assert.equal(triggered.status, 200);
    assert.equal(triggered.body.data.item.status, 'triggered');

    // Unlinked follow-up remains locked and blocked.
    const unlinkedCheck = await bridge.request(`/v1/monet/all-staff/followups/${unlinkedId}/trigger`, {
      method: 'POST',
      token: monet.token,
      body: {},
    });
    assert.equal(unlinkedCheck.status, 403);
    assert.equal(unlinkedCheck.body.error.code, 'owner_approval_required');

    // Path B re-lock re-locks the linked follow-up; Path A owner device approve unlocks it again.
    const relocked = await bridge.request(`/v1/monet/projects/${projectId}/requirements/${reqId}/owner-approval`, {
      method: 'POST',
      token: monet.token,
      body: { action: 'lock', reason: '一時再停止' },
    });
    assert.equal(relocked.status, 200);
    assert.deepEqual(relocked.body.data.syncedFollowupIds, [linkedId]);
    projectEtag = relocked.body.data.project.etag;

    const linkedAfterRelock = await bridge.request(`/v1/monet/all-staff/followups/${linkedId}`, { token: monet.token });
    assert.equal(linkedAfterRelock.body.data.item.requiresOwnerApproval, true);
    assert.equal(linkedAfterRelock.body.data.item.ownerApprovalBlocked, true);

    const approvedA = await bridge.request(`/v1/projects/${projectId}/requirements/${reqId}/approval`, {
      method: 'POST',
      token: ownerToken,
      key: 'req-sync-approve-a',
      headers: { 'if-match': projectEtag },
      body: { action: 'approve', reason: 'UIから承認' },
    });
    assert.equal(approvedA.status, 200);

    const linkedAfterApproveA = await bridge.request(`/v1/monet/all-staff/followups/${linkedId}`, { token: monet.token });
    assert.equal(linkedAfterApproveA.body.data.item.requiresOwnerApproval, false);
    assert.equal(linkedAfterApproveA.body.data.item.ownerApprovalBlocked, false);
  } finally {
    await bridge.close();
  }
});

test('Owner direct close of active items (in_progress/waiting/ready) and atomic bulk confirm of completed_pending_owner', async () => {
  const monet = makeMonetToken();
  const bridge = await startBridge({
    now: () => Date.parse('2026-12-04T00:00:00Z'),
    monet: { tokenHash: monet.hash },
    followups: {
      replyResolver: ({ noteKey }) => (noteKey ? { kind: 'note', messageUid: 'c'.repeat(32), noteKey, at: '2026-12-04T00:01:00Z' } : null),
    },
  });
  try {
    const ownerToken = await bridge.token(['sessions:read', 'sessions:write']);

    const mk = async (title, status) => {
      const res = await bridge.request('/v1/monet/all-staff/followups', {
        method: 'POST',
        token: monet.token,
        body: { title, instruction: `${title}の指示`, status: status === 'completed_pending_owner' ? 'in_progress' : status },
      });
      assert.equal(res.status, 201);
      assert.ok(res.body.data.counts);
      if (status === 'completed_pending_owner') {
        const done = await bridge.request(`/v1/monet/all-staff/followups/${res.body.data.item.id}/report-done`, {
          method: 'POST',
          token: monet.token,
          body: { completionSummary: `${title}完了`, reply: { noteKey: `laa-owner-note:${res.body.data.item.id}` } },
        });
        assert.equal(done.status, 200);
        return done.body.data.item;
      }
      return res.body.data.item;
    };

    const p1 = await mk('確認待ち1', 'completed_pending_owner');
    const p2 = await mk('確認待ち2', 'completed_pending_owner');
    const active1 = await mk('進行中1', 'in_progress');
    const active2 = await mk('待機中1', 'waiting');
    const active3 = await mk('着手待ち1', 'ready');

    // Monet cannot call confirm-bulk
    const monetBulk = await bridge.request('/v1/monet/all-staff/followups/confirm-bulk', {
      method: 'POST',
      token: monet.token,
      body: {},
    });
    assert.equal(monetBulk.status, 403);
    assert.equal(monetBulk.body.error.code, 'owner_confirmation_required');

    // Invalid status filter rejected
    const badStatus = await bridge.request('/v1/monet/all-staff/followups/confirm-bulk', {
      method: 'POST',
      token: ownerToken,
      body: { status: 'in_progress' },
    });
    assert.equal(badStatus.status, 400);
    assert.equal(badStatus.body.error.code, 'payload_invalid');

    // Owner bulk-confirms completed_pending_owner items; in_progress/waiting/ready remain untouched
    const bulkRes = await bridge.request('/v1/monet/all-staff/followups/confirm-bulk', {
      method: 'POST',
      token: ownerToken,
      body: { status: 'completed_pending_owner' },
    });
    assert.equal(bulkRes.status, 200);
    assert.deepEqual([...bulkRes.body.data.confirmedIds].sort(), [p1.id, p2.id].sort());
    assert.equal(bulkRes.body.data.counts.pendingOwner, 0);
    assert.equal(bulkRes.body.data.counts.completed, 2);
    assert.equal(bulkRes.body.data.counts.active, 3);

    // Owner can directly close an in_progress item via POST /:id/confirm
    const directConfirm = await bridge.request(`/v1/monet/all-staff/followups/${active1.id}/confirm`, {
      method: 'POST',
      token: ownerToken,
      body: {},
    });
    assert.equal(directConfirm.status, 200);
    assert.equal(directConfirm.body.data.item.status, 'completed');
    assert.ok(directConfirm.body.data.item.ownerConfirmedAt);
    assert.equal(directConfirm.body.data.counts.completed, 3);
    assert.equal(directConfirm.body.data.counts.active, 2);

    // Owner can directly close a waiting item via PATCH status=completed
    const patchComplete = await bridge.request(`/v1/monet/all-staff/followups/${active2.id}`, {
      method: 'PATCH',
      token: ownerToken,
      body: { status: 'completed' },
    });
    assert.equal(patchComplete.status, 200);
    assert.equal(patchComplete.body.data.item.status, 'completed');
    assert.ok(patchComplete.body.data.item.ownerConfirmedAt);
    assert.equal(patchComplete.body.data.counts.completed, 4);
    assert.equal(patchComplete.body.data.counts.active, 1);

    // Owner can cancel a ready item via PATCH status=cancelled
    const patchCancel = await bridge.request(`/v1/monet/all-staff/followups/${active3.id}`, {
      method: 'PATCH',
      token: ownerToken,
      body: { status: 'cancelled' },
    });
    assert.equal(patchCancel.status, 200);
    assert.equal(patchCancel.body.data.item.status, 'cancelled');
    assert.equal(patchCancel.body.data.counts.active, 0);
    assert.equal(patchCancel.body.data.counts.history, 5);
  } finally {
    await bridge.close();
  }
});

test('all-staff followups pre-indexed session lookup matches direct lookup across large session stores', async () => {
  const { indexSessions, decorateFollowup } = await import('../src/all-staff-followups.mjs');
  const sessions = [];
  for (let i = 0; i < 400; i += 1) {
    sessions.push({
      id: `ses_${i.toString(16).padStart(16, '0')}`,
      name: `Session ${i}`,
      phase: i % 2 === 0 ? 'completed' : 'working',
      delegate: i === 250 ? { sessionId: '11111111-2222-3333-4444-555555555555' } : undefined,
    });
  }
  const sessionsById = new Map(sessions.map((s) => [s.id, s]));
  const sessionIndex = indexSessions(sessionsById);

  const item = {
    id: 'fup_0123456789abcdef',
    title: 'All Staff index test',
    instruction: 'Verify session decoration',
    status: 'in_progress',
    requiresOwnerApproval: false,
    trigger: {
      type: 'session_completed',
      sessionIds: [sessions[42].id, '11111111-2222-3333-4444-555555555555'],
      requirementIds: [],
    },
    target: {},
    linkedSessionId: sessions[250].id,
  };

  const withPrebuilt = decorateFollowup(item, { sessionIndex });
  const withoutPrebuilt = decorateFollowup(item, { sessionsById });
  assert.deepEqual(withPrebuilt, withoutPrebuilt);
  assert.deepEqual(withPrebuilt.linkedSessionNames, ['Session 42', 'Session 250']);
  assert.equal(withPrebuilt.linkedSessionName, 'Session 250');
});

test('all-staff followups preserve linkedSessionIds history and support linkedRequestId + target update via CLI', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-fup-link-'));
  try {
    const { followupsCommand } = await import('../src/cli-followups.mjs');
    const projectStore = createProjectStore({ file: join(dir, 'projects.json') });
    const proj = { id: 'prj_840cf609a123', name: 'Studio', version: 1, requirements: [] };
    projectStore.mutate((all) => { all[proj.id] = proj; });

    const runCli = async (argv) => {
      let stdout = '';
      let stderr = '';
      const code = await followupsCommand(argv, {
        stateDir: dir,
        out: (t) => { stdout += t; },
        errOut: (t) => { stderr += t; },
      });
      return { code, json: stdout ? JSON.parse(stdout) : null, stderr };
    };

    const oldSid = '01a241fa-0fe7-8f20-ab8a-07356a6cc74d';
    const redoSid = '01a2433e-8d90-8189-a956-44c4f917ecfd';
    const added = await runCli([
      'add',
      '--title', 'PR動画最新版',
      '--instruction', 'PR動画を作成',
      '--status', 'in_progress',
      '--linked-session', oldSid,
      '--json',
    ]);
    assert.equal(added.code, 0);
    const fid = added.json.data.item.id;
    assert.deepEqual(added.json.data.item.linkedSessionIds, [oldSid]);

    const updated = await runCli([
      'update', fid,
      '--linked-session', redoSid,
      '--linked-request', 'pr-video-redo-stash-filmgrab-20261205',
      '--linked-model', 'gemini-4-neon',
      '--linked-effort', 'xhigh',
      '--target-project', proj.id,
      '--json',
    ]);
    assert.equal(updated.code, 0);
    const item = updated.json.data.item;
    assert.equal(item.linkedSessionId, redoSid);
    assert.deepEqual(item.linkedSessionIds, [oldSid, redoSid]);
    assert.equal(item.linkedRequestId, 'pr-video-redo-stash-filmgrab-20261205');
    assert.equal(item.target.projectId, proj.id);
    assert.equal(item.linkedProjectName, 'Studio');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('T9-T17: return gate, reply verification, pendingReport promotion/expiry, replyFloor, reopen clear, question/promise close, legacy compat', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-followups-return-gate-'));
  let clock = Date.parse('2026-12-05T10:00:00Z');
  const iso = (ms) => new Date(ms).toISOString();
  const knownReplies = new Map([
    ['note:laa-owner-note:evt_good', { kind: 'note', messageUid: '1'.repeat(32), noteKey: 'laa-owner-note:evt_good', at: iso(clock + 60_000) }],
    ['note:laa-owner-note:evt_old', { kind: 'note', messageUid: '2'.repeat(32), noteKey: 'laa-owner-note:evt_old', at: iso(clock - 60_000) }],
    ['note:laa-owner-note:evt_reopen', { kind: 'note', messageUid: '3'.repeat(32), noteKey: 'laa-owner-note:evt_reopen', at: iso(clock + 120_000) }],
  ]);
  const replyResolver = ({ noteKey, messageUid }) => {
    if (noteKey && knownReplies.has(`note:${noteKey}`)) return knownReplies.get(`note:${noteKey}`);
    if (messageUid && knownReplies.has(`uid:${messageUid}`)) return knownReplies.get(`uid:${messageUid}`);
    return null;
  };
  try {
    const store = createAllStaffFollowupStore({
      file: join(dir, 'all-staff-followups.json'),
      now: () => clock,
      replyResolver,
    });

    // T9: reportDone, update, create to completed_pending_owner without reply => 409 owner_reply_missing
    assert.throws(
      () => store.create({ title: '無報告作成', instruction: 'テスト', status: 'completed_pending_owner' }, { defaultSource: 'monet', callerKind: 'monet' }),
      (e) => e.status === 409 && e.code === 'owner_reply_missing',
    );
    const req = store.create({ title: 'テスト依頼', instruction: '作業実行', status: 'in_progress' }, { defaultSource: 'monet', callerKind: 'monet' });
    assert.throws(
      () => store.reportDone(req.id, { completionSummary: '完了しました', callerKind: 'monet' }),
      (e) => e.status === 409 && e.code === 'owner_reply_missing',
    );
    assert.throws(
      () => store.update(req.id, { status: 'completed_pending_owner' }, { callerKind: 'monet' }),
      (e) => e.status === 409 && e.code === 'owner_reply_missing',
    );

    // T10: unknown reply key => owner_reply_unverified; verified key => passes with kind='note'
    assert.throws(
      () => store.reportDone(req.id, { completionSummary: '完了', reply: { noteKey: 'laa-owner-note:unknown' }, callerKind: 'monet' }),
      (e) => e.status === 409 && e.code === 'owner_reply_unverified',
    );
    // T13: stale reply predating createdAt => owner_reply_stale
    assert.throws(
      () => store.reportDone(req.id, { completionSummary: '完了', reply: { noteKey: 'laa-owner-note:evt_old' }, callerKind: 'monet' }),
      (e) => e.status === 409 && e.code === 'owner_reply_stale',
    );
    const done = store.reportDone(req.id, { completionSummary: '完了しました', reply: { noteKey: 'laa-owner-note:evt_good' }, callerKind: 'monet' });
    assert.equal(done.status, 'completed_pending_owner');
    assert.equal(done.ownerReply.kind, 'note');
    assert.equal(done.ownerReply.noteKey, 'laa-owner-note:evt_good');

    // T14: reopen clears ownerReply; older reply is now stale against reopenedAt
    clock += 90_000;
    const reopened = store.reopen(req.id, { note: '追加修正', callerKind: 'owner' });
    assert.equal(reopened.item.ownerReply, null);
    assert.throws(
      () => store.reportDone(req.id, { completionSummary: '再完了', reply: { noteKey: 'laa-owner-note:evt_good' }, callerKind: 'monet' }),
      (e) => e.status === 409 && e.code === 'owner_reply_stale',
    );
    const reDone = store.reportDone(req.id, { completionSummary: '再完了', reply: { noteKey: 'laa-owner-note:evt_reopen' }, callerKind: 'monet' });
    assert.equal(reDone.status, 'completed_pending_owner');

    // T11: ownerItems + reply interaction
    const withItems = store.create({
      title: '原文あり依頼',
      instruction: '項目A',
      status: 'in_progress',
      ownerItems: [{ messageUid: 'a'.repeat(32), itemIndex: 1, text: '項目Aを直す' }],
    }, { defaultSource: 'owner', callerKind: 'monet' });
    knownReplies.set('note:laa-owner-note:evt_items', { kind: 'note', messageUid: '4'.repeat(32), noteKey: 'laa-owner-note:evt_items', at: iso(clock + 10_000) });
    assert.throws(
      () => store.reportDone(withItems.id, { completionSummary: '完了', reply: { noteKey: 'laa-owner-note:evt_items' }, callerKind: 'monet' }),
      (e) => e.status === 409 && e.code === 'owner_items_unverified',
    );
    assert.throws(
      () => store.reportDone(withItems.id, { completionSummary: '完了', itemChecks: [{ index: 1, evidence: '実物確認済み commit abc' }], callerKind: 'monet' }),
      (e) => e.status === 409 && e.code === 'owner_reply_missing',
    );
    const bothPass = store.reportDone(withItems.id, {
      completionSummary: '完了',
      itemChecks: [{ index: 1, evidence: '実物確認済み commit abc' }],
      reply: { noteKey: 'laa-owner-note:evt_items' },
      callerKind: 'monet',
    });
    assert.equal(bothPass.status, 'completed_pending_owner');

    // T12: --reply-turn stores pendingReport, sweep promotes on later settled Monet row; expires after 15m without one
    const turnItem = store.create({ title: 'ターン報告', instruction: '同ターンで報告', status: 'in_progress' }, { defaultSource: 'monet', callerKind: 'monet' });
    const pending = store.reportDone(turnItem.id, {
      completionSummary: '同ターンで報告完了',
      reply: { turn: true, afterRowId: 10 },
      callerKind: 'monet',
    });
    assert.equal(pending.status, 'in_progress');
    assert.equal(pending.pendingReport.afterRowId, 10);
    const promoted = store.sweep({
      assistantRows: [{ uid: '5'.repeat(32), rowId: 12, at: iso(clock + 20_000), author: 'monet', wrap: false, settled: true, mentionsStaff: false, noteKeys: [], text: '完了しました' }],
      nowMs: clock + 30_000,
    });
    assert.deepEqual(promoted.promotedIds, [turnItem.id]);
    assert.equal(store.get(turnItem.id).status, 'completed_pending_owner');
    assert.equal(store.get(turnItem.id).ownerReply.kind, 'turn');

    const expireItem = store.create({ title: 'ターン失効', instruction: '無返答で失効', status: 'in_progress' }, { defaultSource: 'monet', callerKind: 'monet' });
    store.recordReply(expireItem.id, { turn: true, afterRowId: 20, callerKind: 'monet' });
    const expired = store.sweep({ assistantRows: [], nowMs: clock + 16 * 60_000 });
    assert.deepEqual(expired.expiredPendingIds, [expireItem.id]);
    assert.equal(store.get(expireItem.id).pendingReport, null);

    // T15: owner confirm succeeds without prior reply and stamps ownerReply.kind='owner'
    const ownerClose = store.create({ title: '社長直閉じ', instruction: '確認済み', status: 'in_progress' }, { defaultSource: 'monet', callerKind: 'monet' });
    const confirmed = store.confirm(ownerClose.id, { callerKind: 'owner', confirmedBy: 'iPhone' });
    assert.equal(confirmed.status, 'completed');
    assert.equal(confirmed.ownerReply.kind, 'owner');

    // T16: question/promise + recordReply closes directly as completedBy='reply'; request stays active
    const qItem = store.create({ title: '質問項目', instruction: '今の状態は？', kind: 'question', status: 'in_progress' }, { defaultSource: 'owner', callerKind: 'monet' });
    const rItem = store.create({ title: '依頼項目', instruction: '作業を進める', kind: 'request', status: 'in_progress' }, { defaultSource: 'owner', callerKind: 'monet' });
    knownReplies.set('note:laa-owner-note:evt_q', { kind: 'note', messageUid: '6'.repeat(32), noteKey: 'laa-owner-note:evt_q', at: iso(clock + 10_000) });
    const qReplied = store.recordReply(qItem.id, { noteKey: 'laa-owner-note:evt_q', callerKind: 'monet' });
    assert.equal(qReplied.status, 'completed');
    assert.equal(qReplied.completedBy, 'reply');
    assert.equal(qReplied.ownerConfirmedAt, null);
    const rReplied = store.recordReply(rItem.id, { noteKey: 'laa-owner-note:evt_q', callerKind: 'monet' });
    assert.equal(rReplied.status, 'in_progress');
    assert.equal(rReplied.ownerReply.noteKey, 'laa-owner-note:evt_q');

    // T17: legacy doc without new fields loads cleanly and decorates kind='request'
    const legacyDir = mkdtempSync(join(tmpdir(), 'laa-followups-legacy-'));
    try {
      const legacyStore = createAllStaffFollowupStore({ file: join(legacyDir, 'all-staff-followups.json'), now: () => clock });
      legacyStore.mutate((doc) => {
        doc.items.push({
          id: 'fup_abcdef123456',
          title: '旧データ',
          instruction: '旧仕様',
          source: 'monet',
          status: 'completed_pending_owner',
          createdAt: iso(clock - 3600_000),
          updatedAt: iso(clock - 1800_000),
          trigger: { type: 'manual' },
          target: {},
        });
      });
      const loaded = decorateFollowup(legacyStore.get('fup_abcdef123456'));
      assert.equal(loaded.kind, 'request');
      assert.equal(legacyStore.counts().pendingOwner, 1);
      assert.equal(legacyStore.confirm('fup_abcdef123456', { callerKind: 'owner' }).status, 'completed');
    } finally {
      rmSync(legacyDir, { recursive: true, force: true });
    }
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('Ada & Merlin quiet completion: enforces --check, blocks question/promise, orders attention above quiet via HTTP & CLI', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-followups-quiet-'));
  let clock = Date.parse('2026-12-05T14:00:00Z');
  const iso = (ms) => new Date(ms).toISOString();
  const knownReplies = new Map([
    ['note:laa-owner-note:evt_att_owner', { kind: 'note', messageUid: 'a'.repeat(32), noteKey: 'laa-owner-note:evt_att_owner', at: iso(clock + 10_000) }],
    ['note:laa-owner-note:evt_att_res', { kind: 'note', messageUid: 'b'.repeat(32), noteKey: 'laa-owner-note:evt_att_res', at: iso(clock + 20_000) }],
    ['note:laa-owner-note:evt_att_deliv', { kind: 'note', messageUid: 'c'.repeat(32), noteKey: 'laa-owner-note:evt_att_deliv', at: iso(clock + 30_000) }],
  ]);
  const replyResolver = ({ noteKey }) => (noteKey ? knownReplies.get(`note:${noteKey}`) ?? null : null);
  try {
    const runCli = async (argv) => {
      let stdout = '';
      let stderr = '';
      const code = await followupsCommand(argv, {
        stateDir: dir,
        now: () => clock,
        replyResolver,
        out: (t) => { stdout += t; },
        errOut: (t) => { stderr += t; },
      });
      return { code, json: stdout ? JSON.parse(stdout) : null, stderr };
    };

    const store = createAllStaffFollowupStore({
      file: join(dir, 'all-staff-followups.json'),
      now: () => clock,
      replyResolver,
    });

    // 1. Request with verbatim ownerItems: --quiet MUST still enforce --check
    const reqWithItems = store.create({
      title: '定型修正（原文あり）',
      instruction: 'バグを直す',
      status: 'in_progress',
      ownerItems: [{ messageUid: 'd'.repeat(32), itemIndex: 1, text: '定型バグを直してテストを通して' }],
    }, { defaultSource: 'owner', callerKind: 'monet' });

    const quietNoCheck = await runCli([
      'report-done', reqWithItems.id,
      '--quiet',
      '--summary', 'テスト42件合格・master反映済み。',
      '--json',
    ]);
    assert.equal(quietNoCheck.code, 5);
    assert.equal(quietNoCheck.json.error, 'owner_items_unverified');

    // Conflicting --quiet + --reply-key rejected with 400 payload_invalid
    const quietConflict = await runCli([
      'report-done', reqWithItems.id,
      '--quiet',
      '--reply-key', 'laa-owner-note:evt_att_owner',
      '--summary', '競合テスト',
      '--check', '1=commit 1234567 and 42/42 tests green',
      '--json',
    ]);
    assert.equal(quietConflict.code, 1);
    assert.equal(quietConflict.json.error, 'payload_invalid');

    // Valid --quiet + --check succeeds -> completed_pending_owner, completionDelivery='quiet', reportState='recorded_quiet'
    clock += 60_000;
    const quietOk = await runCli([
      'report-done', reqWithItems.id,
      '--quiet',
      '--summary', 'テスト42件合格・残件なし。',
      '--check', '1=commit 1234567 merged to master; 42/42 tests passed',
      '--json',
    ]);
    assert.equal(quietOk.code, 0);
    assert.equal(quietOk.json.data.item.status, 'completed_pending_owner');
    assert.equal(quietOk.json.data.item.completionDelivery, 'quiet');
    assert.equal(quietOk.json.data.item.attentionLevel, 'none');
    assert.equal(quietOk.json.data.item.needsOwnerAttention, false);
    assert.equal(quietOk.json.data.item.ownerReply.kind, 'quiet');
    assert.equal(quietOk.json.data.item.ownerReply.channel, 'followups_list');
    assert.equal(quietOk.json.data.item.reportState, 'recorded_quiet');

    // 2. question & promise CANNOT be closed with --quiet (criterion (d) requires All Staff chat answer)
    const qItem = store.create({ title: '社長質問', instruction: '今の状況は？', kind: 'question', status: 'in_progress' }, { defaultSource: 'owner', callerKind: 'monet' });
    const pItem = store.create({ title: '後ほど報告', instruction: '調べて報告します', kind: 'promise', status: 'in_progress' }, { defaultSource: 'monet', callerKind: 'monet' });
    const qQuiet = await runCli(['report-done', qItem.id, '--quiet', '--summary', '確認しました', '--json']);
    assert.equal(qQuiet.code, 5);
    assert.equal(qQuiet.json.error, 'owner_reply_missing');
    const pQuiet = await runCli(['report-done', pItem.id, '--quiet', '--summary', '確認しました', '--json']);
    assert.equal(pQuiet.code, 5);
    assert.equal(pQuiet.json.error, 'owner_reply_missing');

    // 3. HTTP API ordering: needs_owner > residual > deliverable > quiet even when quiet is newest!
    const monet = makeMonetToken();
    const bridge = await startBridge({
      monet: { tokenHash: monet.hash },
      followups: {
        replyResolver: ({ noteKey }) => (noteKey ? { kind: 'note', messageUid: 'e'.repeat(32), noteKey, at: new Date(Date.now() + 60_000).toISOString() } : null),
      },
    });
    try {
      const ownerToken = await bridge.token(['sessions:read', 'sessions:write']);
      const mkReq = async (title, attentionLevel, opts = {}) => {
        const res = await bridge.request('/v1/monet/all-staff/followups', {
          method: 'POST',
          token: monet.token,
          body: { title, instruction: `${title}の作業`, status: 'in_progress', ...(opts.requiresOwnerApproval ? { requiresOwnerApproval: true } : {}) },
        });
        assert.equal(res.status, 201);
        return res.body.data.item;
      };
      const itemDeliverable = await mkReq('資料ドラフト', 'deliverable');
      const itemResidual = await mkReq('残件あり修正', 'residual');
      const itemNeedsOwner = await mkReq('配色最終判断', 'needs_owner', { requiresOwnerApproval: true });
      const itemQuietNewest = await mkReq('定型ログ整理（最新）', 'none');

      // Close deliverable, residual, needs_owner with verified chat excerpt via Monet token
      for (const [it, att, summary] of [
        [itemDeliverable, 'deliverable', '初稿をDriveへ格納しました hortensia://drive?account=workspace&id=abc&kind=file'],
        [itemResidual, 'residual', '本体修正済み。残件あり: MacBook同期のみ後日対応。'],
        [itemNeedsOwner, 'needs_owner', '配色案A/Bの社長確認をお願いします。'],
      ]) {
        const r = await bridge.request(`/v1/monet/all-staff/followups/${it.id}/report-done`, {
          method: 'POST',
          token: monet.token,
          body: {
            completionSummary: summary,
            attentionLevel: att,
            reply: { noteKey: `laa-owner-note:${it.id}` },
          },
        });
        assert.equal(r.status, 200);
        assert.equal(r.body.data.item.completionDelivery, 'excerpt');
      }
      // Wait 5ms so quiet item has strictly newer updatedAt
      await new Promise((r) => setTimeout(r, 10));
      const quietHttp = await bridge.request(`/v1/monet/all-staff/followups/${itemQuietNewest.id}/report-done`, {
        method: 'POST',
        token: monet.token,
        body: { completionSummary: '定型修正完了・残件なし。', quiet: true },
      });
      assert.equal(quietHttp.status, 200);
      assert.equal(quietHttp.body.data.item.completionDelivery, 'quiet');
      assert.equal(quietHttp.body.data.item.reportState, 'recorded_quiet');

      const listed = await bridge.request('/v1/monet/all-staff/followups?status=completed_pending_owner', {
        method: 'GET',
        token: ownerToken,
      });
      assert.equal(listed.status, 200);
      assert.deepEqual(
        listed.body.data.items.map((x) => x.id),
        [itemNeedsOwner.id, itemResidual.id, itemDeliverable.id, itemQuietNewest.id],
      );
      assert.equal(listed.body.data.counts.pendingOwner, 4);
      assert.equal(listed.body.data.counts.attentionPending, 3);
      assert.equal(listed.body.data.counts.quietPending, 1);
      assert.equal(listed.body.data.counts.reportDebt, 0);
    } finally {
      await bridge.close();
    }
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('closed history items are losslessly archived when hot cap is reached so intakes never fail until active cap', async () => {
  const { readFileSync } = await import('node:fs');
  const dir = mkdtempSync(join(tmpdir(), 'laa-fup-archive-'));
  try {
    let clockMs = Date.parse('2026-12-07T00:00:00Z');
    const file = join(dir, 'all-staff-followups.json');
    const archiveFile = join(dir, 'all-staff-followups-archive.jsonl');
    const store = createAllStaffFollowupStore({
      file,
      archiveFile,
      now: () => { clockMs += 1000; return clockMs; },
      maxItems: 4,
      maxActiveItems: 5,
    });

    // Create 4 items; close 2 of them (oldest completed, second cancelled) and keep 2 active.
    const a1 = store.create({ title: 'Closed oldest', instruction: 'old done', status: 'in_progress' });
    const a2 = store.create({ title: 'Cancelled second', instruction: 'old cancel', status: 'in_progress' });
    const a3 = store.create({ title: 'Active 1', instruction: 'stay 1', status: 'in_progress' });
    const a4 = store.create({ title: 'Active 2', instruction: 'stay 2', status: 'in_progress' });
    store.confirm(a1.id, { callerKind: 'owner' });
    store.update(a2.id, { status: 'cancelled' }, { callerKind: 'owner' });
    assert.equal(store.all().length, 4);

    // Recording a new owner intake must archive the oldest closed item rather than throwing 409 followup_limit_reached.
    const rec = store.recordIntake(
      { uid: 'd2a67ed77de448eeb26b40dcbce8d533', rowId: 101, receivedAt: '2026-12-07T00:01:00Z', text: '新しい依頼です' },
      [{ index: 1, action: 'new', title: 'New intake 1' }],
      { status: 'in_progress' },
    );
    assert.equal(rec.created.length, 1);
    assert.equal(store.all().length, 4);
    assert.equal(store.get(a1.id), null, 'oldest closed item moved out of hot store');
    assert.ok(store.get(a2.id), 'newer closed item retained until needed');
    assert.ok(store.get(a3.id) && store.get(a4.id), 'active items untouched');

    // Adding 2 more active items archives a2 and still succeeds up to maxActiveItems=5 (beyond maxItems=4).
    const a5 = store.create({ title: 'Active 4', instruction: 'stay 4', status: 'in_progress' });
    const a6 = store.create({ title: 'Active 5', instruction: 'stay 5', status: 'in_progress' });
    assert.ok(a5.id && a6.id);
    assert.equal(store.all().length, 5);
    assert.equal(store.get(a2.id), null);

    // Archive file contains both closed items losslessly in oldest-first order.
    const archivedLines = readFileSync(archiveFile, 'utf8').trim().split('\n').map((line) => JSON.parse(line));
    assert.deepEqual(archivedLines.map((row) => row.item.id), [a1.id, a2.id]);
    assert.equal(archivedLines[0].item.status, 'completed');
    assert.equal(archivedLines[1].item.status, 'cancelled');

    // Once active items themselves hit maxActiveItems=5, both create and recordIntake throw 409 followup_limit_reached.
    assert.throws(
      () => store.create({ title: 'Active 6', instruction: 'over cap', status: 'in_progress' }),
      (err) => err?.status === 409 && err?.code === 'followup_limit_reached',
    );
    assert.throws(
      () => store.recordIntake(
        { uid: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', rowId: 102, receivedAt: '2026-12-07T00:02:00Z', text: '上限超過テスト' },
        [{ index: 1, action: 'new', title: 'Over cap intake' }],
        { status: 'in_progress' },
      ),
      (err) => err?.status === 409 && err?.code === 'followup_limit_reached',
    );
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('owner confirmation trigger/reopen clears requiresOwnerApproval and list supports ETag 304 caching', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-fup-confirm-etag-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const bridge = await startBridge({ stateDir: dir });
  t.after(() => bridge.close());
  const token = await bridge.token(['sessions:read', 'sessions:write']);

  const created = await bridge.request('/v1/monet/all-staff/followups', {
    method: 'POST',
    token,
    body: {
      title: '社長確認テスト案件',
      instruction: '確認後に進める',
      requiresOwnerApproval: true,
    },
  });
  assert.equal(created.status, 201, JSON.stringify(created.body));
  const id = created.body.data.item.id;
  assert.equal(created.body.data.item.requiresOwnerApproval, true);
  assert.equal(created.body.data.item.ownerApprovalBlocked, true);

  // GET /v1/monet/all-staff/followups returns ETag and 304 on matching If-None-Match.
  const list1 = await bridge.request('/v1/monet/all-staff/followups', { token });
  assert.equal(list1.status, 200);
  const etag1 = list1.headers?.etag ?? list1.headers?.get?.('etag');
  assert.ok(etag1 && etag1.startsWith('"'), `ETag header must be set: ${JSON.stringify(list1.headers)}`);
  const list304 = await bridge.request('/v1/monet/all-staff/followups', {
    token,
    headers: { 'if-none-match': etag1 },
  });
  assert.equal(list304.status, 304);

  // Owner-confirmed trigger clears requiresOwnerApproval and unblocks the item.
  const triggered = await bridge.request(`/v1/monet/all-staff/followups/${id}/trigger`, {
    method: 'POST',
    token,
    body: { ownerConfirmed: true },
  });
  assert.equal(triggered.status, 200, JSON.stringify(triggered.body));
  assert.equal(triggered.body.data.item.requiresOwnerApproval, false);
  assert.equal(triggered.body.data.item.ownerApprovalBlocked, false);
  assert.ok(triggered.body.data.item.ownerConfirmedAt);
  assert.ok(typeof triggered.body.data.handoffMessage === 'string' && triggered.body.data.handoffMessage.length > 0);

  // After mutation, previous ETag returns 200 with a fresh ETag.
  const list2 = await bridge.request('/v1/monet/all-staff/followups', {
    token,
    headers: { 'if-none-match': etag1 },
  });
  assert.equal(list2.status, 200);
  const etag2 = list2.headers?.etag ?? list2.headers?.get?.('etag');
  assert.notEqual(etag2, etag1);

  // Reopen with owner note also clears requiresOwnerApproval on a waiting confirmation item.
  const created2 = await bridge.request('/v1/monet/all-staff/followups', {
    method: 'POST',
    token,
    body: {
      title: '差し戻しテスト案件',
      instruction: '案を見直す',
      requiresOwnerApproval: true,
    },
  });
  assert.equal(created2.status, 201);
  const id2 = created2.body.data.item.id;
  const reopened = await bridge.request(`/v1/monet/all-staff/followups/${id2}/reopen`, {
    method: 'POST',
    token,
    body: { note: '案Bでやり直して', status: 'in_progress' },
  });
  assert.equal(reopened.status, 200);
  assert.equal(reopened.body.data.item.requiresOwnerApproval, false);
  assert.equal(reopened.body.data.item.ownerApprovalBlocked, false);
  assert.equal(reopened.body.data.item.status, 'in_progress');
});

test('HTTP authorized intake reconciliation: dual auth, 1-item migration, idempotent replay, concurrency conflict, mid-flight atomicity, unverified completion block, and restart persistence', async (t) => {
  const monet = makeMonetToken();
  const nowMs = Date.parse('2026-12-12T14:00:00Z');
  const receiptUid = '919473ec1fc64295b182399d6575d6a9';
  const msg10 = [
    'https://x.com/example/status/1',
    'CampanulaのGoogle TranslateとTPC撤去を直してください。',
    'チャットの自己改善を直してください。',
    'NeonとAstra最大エフォート100並列とコンソール反映をお願いします。',
    'Sessionの大量残留を整理してください。',
    '無限閲覧モデル接続を直してください。',
    'Gazaniaを完成させてください。\n対象アプリのアイコンをリキッドガラス対応で判断ボードへ上げてください。',
    '動画も参考リンクを学習して高クオリティにしてください。\nHortensiaにリキッドガラスのアニメーションを加えてください。',
    'X・YouTube・Reddit・Noteを深層リサーチしてHarnessを組み替えてください。',
    'チャット・Session・HQ・Brain・AGENTS・スキル定期実行・モデルフォート・電話・Campanulaを整えてください。\nxcode cloud・colab・dots・gemini taskで並行高速化してください。',
  ].join('\n\n');
  const sha = ownerMessageSha256(msg10);

  const bridge = await startBridge({
    now: () => nowMs,
    monet: { tokenHash: monet.hash },
    followups: {
      replyResolver: ({ noteKey }) => (noteKey === 'laa-owner-note:evt_all_done'
        ? { kind: 'note', messageUid: 'a'.repeat(32), noteKey, at: '2026-12-12T14:05:00Z' }
        : null),
    },
  });
  t.after(() => bridge.close());

  // Seed existing 1-item intake receipt + linked follow-up with existing links & checks inside bridge.stateDir.
  const seededFollowups = createAllStaffFollowupStore({
    file: join(bridge.stateDir, 'all-staff-followups.json'),
    now: () => nowMs,
  });
  const seededRec = seededFollowups.recordIntake(
    { uid: receiptUid, rowId: 147104, receivedAt: '2026-12-12T13:19:01.454Z', text: msg10 },
    [{ index: 1, action: 'new', title: '既存1件受付タイトル' }],
    { status: 'in_progress', linkedSessionId: '01a26a76-aa93-8102-bca2-be715a8ae26e' },
  );
  const fupId = seededRec.created[0].id;
  seededFollowups.mutate((doc) => {
    const it = doc.items.find((row) => row.id === fupId);
    it.ownerItemChecks = [{ index: 1, evidence: 'existing owner check preserved', checkedAt: '2026-12-12T13:40:00Z', checkedBy: 'monet' }];
    it.requiresOwnerApproval = true;
    it.target = { projectId: 'prj_edfcedd0785c', requirementId: 'req_d04a0de03823', assignTo: null };
  });

  // Seed Projects with both legacy & integrated requirements (one owner-approval locked, one AC still open).
  const seededProjects = createProjectStore({ file: join(bridge.stateDir, 'projects.json'), now: () => nowMs });
  const iso = new Date(nowMs).toISOString();
  seededProjects.mutate((all) => {
    all.prj_edfcedd0785c = {
      id: 'prj_edfcedd0785c',
      name: 'ハーネス',
      version: 1,
      createdAt: iso,
      updatedAt: iso,
      requirements: [
        {
          id: 'req_d04a0de03823',
          title: '既存統合受付要件',
          status: 'in_progress',
          order: 0,
          acceptance: [{ id: 'ac_1', text: '既存受入', status: 'open', origin: 'owner' }],
          createdAt: iso,
          updatedAt: iso,
        },
        {
          id: 'req_8b6183d4c969',
          title: '受付整合',
          status: 'in_progress',
          order: 1,
          acceptance: [
            { id: 'a1', text: 'a1', status: 'passed' },
            { id: 'a2', text: 'a2', status: 'open' },
          ],
          createdAt: iso,
          updatedAt: iso,
        },
        {
          id: 'req_4bdde8877aff',
          title: 'アイコンと映像（承認ロック中）',
          status: 'not_started',
          order: 2,
          requiresOwnerApproval: true,
          ownerApprovalState: 'pending',
          approvalReason: '最終見た目承認待ち',
          acceptance: [
            { id: 'i1', text: 'icons', status: 'passed' },
            { id: 'v1', text: 'video', status: 'passed' },
          ],
          createdAt: iso,
          updatedAt: iso,
        },
      ],
    };
  });
  await bridge.restart();

  const ownerReadToken = await bridge.token(['sessions:read']);
  const ownerWriteToken = await bridge.token(['sessions:read', 'sessions:write']);

  // Auth boundaries: 401 unauth, 403 read-only scope on reconcile.
  assert.equal((await bridge.request(`/v1/monet/all-staff/intake/${receiptUid}`)).status, 401);
  assert.equal((await bridge.request(`/v1/monet/all-staff/intake/${receiptUid}/reconcile`, {
    method: 'POST', token: ownerReadToken, body: {},
  })).status, 403);

  const mkSpans = (noteSuffix = '') => ({
    1: [{ refId: '1a', clause: `Video ref link${noteSuffix}`, projectId: 'prj_edfcedd0785c', requirementId: 'req_4bdde8877aff', acceptanceIds: ['v1'], owner: 'wp8:film' }],
    2: [{ refId: '2a', clause: 'Campanula translate + TPC', projectId: 'prj_edfcedd0785c', requirementId: 'req_8b6183d4c969', acceptanceIds: ['a1'], owner: 'wp1:bridge' }],
    3: [{ refId: '3a', clause: 'Chat self-improvement', projectId: 'prj_edfcedd0785c', requirementId: 'req_8b6183d4c969', acceptanceIds: ['a1'], owner: 'wp1:bridge' }],
    4: [{ refId: '4a', clause: 'Max effort + console', projectId: 'prj_edfcedd0785c', requirementId: 'req_8b6183d4c969', acceptanceIds: ['a1'], owner: 'wp1:bridge' }],
    5: [{ refId: '5a', clause: 'Session cleanup', projectId: 'prj_edfcedd0785c', requirementId: 'req_8b6183d4c969', acceptanceIds: ['a2'], existingRequirementIds: ['req_d04a0de03823'], owner: 'wp1:bridge' }],
    6: [{ refId: '6a', clause: 'Uncensored model route', projectId: 'prj_edfcedd0785c', requirementId: 'req_8b6183d4c969', acceptanceIds: ['a1'], owner: 'wp1:bridge' }],
    7: [
      { refId: '7a', clause: 'Gazania trading', verbatimExcerpt: 'Gazaniaを完成させてください。', projectId: 'prj_edfcedd0785c', requirementId: 'req_8b6183d4c969', acceptanceIds: ['a1'], owner: 'wp1:bridge' },
      { refId: '7b', clause: 'Liquid Glass app icons', verbatimExcerpt: '対象アプリのアイコンをリキッドガラス対応で判断ボードへ上げてください。', projectId: 'prj_edfcedd0785c', requirementId: 'req_4bdde8877aff', acceptanceIds: ['i1'], owner: 'wp7:icons' },
    ],
    8: [
      { refId: '8a', clause: 'Reference video upgrade', verbatimExcerpt: '動画も参考リンクを学習して高クオリティにしてください。', projectId: 'prj_edfcedd0785c', requirementId: 'req_4bdde8877aff', acceptanceIds: ['v1'], owner: 'wp8:film' },
      { refId: '8b', clause: 'Hortensia Liquid Glass motion', verbatimExcerpt: 'Hortensiaにリキッドガラスのアニメーションを加えてください。', projectId: 'prj_edfcedd0785c', requirementId: 'req_8b6183d4c969', acceptanceIds: ['a1'], owner: 'wp1:bridge' },
    ],
    9: [{ refId: '9a', clause: 'Deep research + Harness rebuild', projectId: 'prj_edfcedd0785c', requirementId: 'req_8b6183d4c969', acceptanceIds: ['a1'], owner: 'wp1:bridge' }],
    10: [
      { refId: '10a', clause: 'Chat/Session/HQ/Brain/AGENTS/Skills/ModelFort/Voice/Campanula', projectId: 'prj_edfcedd0785c', requirementId: 'req_8b6183d4c969', acceptanceIds: ['a1'], owner: 'wp1:bridge' },
      { refId: '10b', clause: 'Offload compute paths', verbatimExcerpt: 'xcode cloud・colab・dots・gemini taskで並行高速化してください。', projectId: 'prj_edfcedd0785c', requirementId: 'req_8b6183d4c969', acceptanceIds: ['a2'], owner: 'wp1:bridge' },
    ],
  });

  const payload1 = {
    uid: receiptUid,
    sha256: sha,
    primaryFollowupId: fupId,
    legacyProjectId: 'prj_edfcedd0785c',
    legacyRequirementId: 'req_d04a0de03823',
    flowId: 'flw_ee7a26b868a6',
    nightCutoffAt: '2026-12-12T23:59:59+09:00',
    spans: mkSpans(),
  };

  // Initial reconcile via Monet token.
  const first = await bridge.request(`/v1/monet/all-staff/intake/${receiptUid}/reconcile`, {
    method: 'POST', token: monet.token, body: payload1,
  });
  assert.equal(first.status, 200, JSON.stringify(first.body));
  assert.equal(first.body.data.created, true);
  assert.equal(first.body.data.changed, true);
  assert.equal(first.body.data.revision, 1);
  assert.equal(first.body.data.coverage.spanCount, 10);
  assert.equal(first.body.data.coverage.complete, false);
  assert.equal(first.body.data.coverage.unverifiedCount, 2); // 5a and 10b both depend on open AC a2

  // Verify original receipt, existing owner checks, links, and approval locks are intact.
  const fupAfter = await bridge.request(`/v1/monet/all-staff/followups/${fupId}`, { token: ownerReadToken });
  assert.equal(fupAfter.status, 200);
  assert.equal(fupAfter.body.data.item.ownerItems.length, 1);
  assert.equal(fupAfter.body.data.item.ownerItemChecks.length, 1);
  assert.equal(fupAfter.body.data.item.linkedSessionId, '01a26a76-aa93-8102-bca2-be715a8ae26e');
  assert.equal(fupAfter.body.data.item.requiresOwnerApproval, true);
  assert.equal(fupAfter.body.data.item.intakeReconciliation.revision, 1);
  assert.equal(fupAfter.body.data.item.intakeReconciliation.complete, false);

  // Idempotent replay: identical payload returns 200 idempotent=true, changed=false, same revision, 1 history entry.
  const replay = await bridge.request(`/v1/monet/all-staff/intake/${receiptUid}/reconcile`, {
    method: 'POST', token: monet.token, body: payload1,
  });
  assert.equal(replay.status, 200);
  assert.equal(replay.body.data.idempotent, true);
  assert.equal(replay.body.data.changed, false);
  assert.equal(replay.body.data.revision, 1);
  assert.equal(replay.body.data.reconciliation.history.length, 1);

  // Concurrent / conflicting update without expectedRevision fails with 409 reconciliation_conflict.
  const payload2 = { ...payload1, spans: mkSpans(' (v2)') };
  const conflictNoRev = await bridge.request(`/v1/monet/all-staff/intake/${receiptUid}/reconcile`, {
    method: 'POST', token: monet.token, body: payload2,
  });
  assert.equal(conflictNoRev.status, 409);
  assert.equal(conflictNoRev.body.error.code, 'reconciliation_conflict');

  // Update with matching If-Match: "1" advances revision to 2; stale rival with If-Match: "1" then fails with 409.
  const updated = await bridge.request(`/v1/monet/all-staff/intake/${receiptUid}/reconcile`, {
    method: 'POST', token: ownerWriteToken, headers: { 'if-match': '"1"' }, body: payload2,
  });
  assert.equal(updated.status, 200);
  assert.equal(updated.body.data.revision, 2);
  const staleRival = await bridge.request(`/v1/monet/all-staff/intake/${receiptUid}/reconcile`, {
    method: 'POST', token: monet.token, headers: { 'if-match': '"1"' }, body: { ...payload1, spans: mkSpans(' (rival)') },
  });
  assert.equal(staleRival.status, 409);
  assert.equal(staleRival.body.error.code, 'reconciliation_conflict');

  // Mid-flight failure (unknown AC) leaves revision=2 untouched.
  const badPayload = structuredClone(payload2);
  badPayload.spans[1][0].acceptanceIds = ['nonexistent_ac'];
  const badRes = await bridge.request(`/v1/monet/all-staff/intake/${receiptUid}/reconcile`, {
    method: 'POST', token: monet.token, headers: { 'if-match': '"2"' }, body: badPayload,
  });
  assert.equal(badRes.status, 400);
  assert.equal(badRes.body.error.code, 'acceptance_id_unknown');

  // Persist across Bridge restart.
  await bridge.restart();
  const afterRestart = await bridge.request(`/v1/monet/all-staff/intake/${receiptUid}`, { token: ownerReadToken });
  assert.equal(afterRestart.status, 200);
  assert.equal(afterRestart.body.data.sha256, sha);
  assert.equal(afterRestart.body.data.spanCount, 10);
  assert.equal(afterRestart.body.data.reconciliation.revision, 2);
  assert.equal(afterRestart.body.data.reconciliation.history.length, 2);
  assert.equal(afterRestart.body.data.coverage.complete, false);

  // Cannot report-done or PATCH to completed_pending_owner while 1 AC (a2) remains open.
  const blockedDone = await bridge.request(`/v1/monet/all-staff/followups/${fupId}/report-done`, {
    method: 'POST',
    token: monet.token,
    body: {
      completionSummary: '一括完了試行',
      itemChecks: [{ index: 1, evidence: 'verified 10 spans check' }],
      reply: { noteKey: 'laa-owner-note:evt_all_done' },
    },
  });
  assert.equal(blockedDone.status, 409);
  assert.equal(blockedDone.body.error.code, 'reconciliation_unverified');

  const blockedPatch = await bridge.request(`/v1/monet/all-staff/followups/${fupId}`, {
    method: 'PATCH',
    token: monet.token,
    body: { status: 'completed_pending_owner' },
  });
  assert.equal(blockedPatch.status, 409);
  assert.equal(blockedPatch.body.error.code, 'reconciliation_unverified');

  // Pass a2 on project requirement -> now report-done succeeds!
  const prjGet = await bridge.request('/v1/projects/prj_edfcedd0785c', { token: ownerReadToken });
  const reqEtag = prjGet.body.data.etag ?? prjGet.headers.get('etag');
  const acceptRes = await bridge.request('/v1/monet/projects/prj_edfcedd0785c/requirements/req_8b6183d4c969/acceptance', {
    method: 'POST',
    token: monet.token,
    headers: { 'if-match': reqEtag },
    body: { acceptance: [{ id: 'a2', status: 'passed', note: '独立検収済み' }] },
  });
  assert.equal(acceptRes.status, 200, JSON.stringify(acceptRes.body));

  const doneOk = await bridge.request(`/v1/monet/all-staff/followups/${fupId}/report-done`, {
    method: 'POST',
    token: monet.token,
    body: {
      completionSummary: '全10段落・複合項目の独立検収完了',
      itemChecks: [{ index: 1, evidence: 'all 10 spans and compound items verified' }],
      reply: { noteKey: 'laa-owner-note:evt_all_done' },
    },
  });
  assert.equal(doneOk.status, 200, JSON.stringify(doneOk.body));
  assert.equal(doneOk.body.data.item.status, 'completed_pending_owner');
});
