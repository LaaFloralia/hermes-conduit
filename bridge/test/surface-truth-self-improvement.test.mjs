import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, statSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

import { createAllStaffFollowupStore } from '../src/all-staff-followups.mjs';
import { detectOwnerCorrection, stripReplyQuote } from '../src/all-staff-intake.mjs';
import { createDecisionStore } from '../src/decisions/store.mjs';
import { createFlowPipeline } from '../src/flow/pipeline.mjs';
import { createFlowStore } from '../src/flow/store.mjs';
import { evaluateSurfaceTruth, extractRequestedSurfaces } from '../src/flow/surface-truth.mjs';
import { createMonetInbox } from '../src/monet/inbox.mjs';
import { evaluateCompletion, isVerified } from '../src/notify/completion-report.mjs';
import { createProjectStore } from '../src/routes/projects.mjs';
import { changeRequirement } from '../src/routes/project-requirements.mjs';
import { createSessionStore } from '../src/sessions/store.mjs';
import { createReviewerStateReader } from '../src/sessions/reviewer-state.mjs';

function makeTmp(t) {
  const dir = mkdtempSync(join(tmpdir(), 'laa-surface-truth-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
}

function buildFlowHarness(t, { projectId = 'prj_111111111111', reqTitle, reqDetails, ownerText }) {
  const dir = makeTmp(t);
  let clock = Date.parse('2026-12-13T00:00:00.000Z');
  const now = () => clock;
  const iso = () => new Date(clock).toISOString();

  const sessionStore = createSessionStore({ file: join(dir, 'sessions.json'), now });
  const decisionStore = createDecisionStore({ dir, now });
  const inbox = createMonetInbox({ dir, now });
  const flows = createFlowStore({ dir, now });
  const projects = createProjectStore({ file: join(dir, 'projects.json'), now });

  projects.mutate((all) => {
    all[projectId] = {
      id: projectId,
      name: 'HP本番',
      nameSource: 'owner',
      version: 1,
      createdAt: iso(),
      updatedAt: iso(),
      requirements: [
        {
          id: 'req_aaaaaaaaaaaa',
          title: reqTitle,
          details: reqDetails,
          source: 'owner',
          status: 'in_progress',
          order: 0,
          sessionIds: ['ses_00000000000000aa'],
          acceptance: [{ id: 'a1', text: reqTitle, status: 'open', note: null, checkedAt: null }],
          updatedAt: iso(),
        },
      ],
    };
  });

  const requirements = {
    get(pid, rid) {
      return (projects.get(pid)?.requirements ?? []).find((r) => r.id === rid) ?? null;
    },
    list(pid) {
      return (projects.get(pid)?.requirements ?? []).filter((r) => !r.withdrawnAt);
    },
    forSession(pid, sid) {
      return (projects.get(pid)?.requirements ?? []).find((r) => (r.sessionIds ?? []).includes(sid)) ?? null;
    },
    update(pid, rid, body, author = 'monet') {
      projects.mutate((all) => {
        const p = all[pid];
        if (!p) throw new Error('project_not_found');
        changeRequirement(p, { action: 'update', id: rid, body, iso: iso(), belongs: () => true, author });
      });
      return this.get(pid, rid);
    },
  };

  sessionStore.create({
    record: {
      id: 'ses_00000000000000aa',
      requestId: 'req-hp-1',
      projectId,
      name: reqTitle,
      profile: 'pi-gpt-6.3-astra-max',
      phase: 'awaiting_review',
      version: 1,
      favorite: false,
      archivedAt: null,
      daemonArchivedAt: null,
      daemonDeletedAt: null,
      createdAt: iso(),
      updatedAt: iso(),
    },
  });

  const sent = [];
  const runners = {
    async send(payload) {
      sent.push(payload);
      return { ok: true };
    },
    async lastReply() {
      return 'RESULT: done\nCHANGED: backend generator updated\nVERIFIED: curl 200\nRESIDUAL: none\nNEEDS_OWNER: none';
    },
  };

  const { flow } = flows.create({
    projectId,
    requestId: 'req-hp-surface-1',
    size: 'M',
    risk: [],
    request: { title: reqTitle, details: reqDetails, ownerText },
  });
  flows.update(flow.id, (draft) => {
    draft.state = 'verifying';
    draft.requirementIds = ['req_aaaaaaaaaaaa'];
    draft.packages = [
      {
        id: 'p1',
        requirementId: 'req_aaaaaaaaaaaa',
        title: reqTitle,
        profile: 'pi-gpt-6.3-astra-max',
        effectiveProfile: 'pi-gpt-6.3-astra-max',
        state: 'returned',
        rework: 0,
        sessionId: 'ses_00000000000000aa',
        returnedAt: iso(),
      },
    ];
  });

  const pipeline = createFlowPipeline({
    flows,
    inbox,
    sessionStore,
    decisionStore,
    requirements,
    runners,
    now,
    config: () => ({
      maxRunningPackages: 5,
      maxRework: 2,
      inbox: { leaseMs: 600000, maxAttempts: 3, verifyOrigins: ['hermes-conduit'] },
      verifier: { profile: 'laa-reviewer', route: 'pi-gpt-6.3-astra-high', fallbackRoute: 'neon-high' },
      guards: {
        failureIndex: { enabled: false, maxEntries: 200, maxAgeDays: 30, maxPerPrompt: 3 },
        multiStageVerify: { enabled: true },
        limits: { maxRunningPackages: 5, maxRework: 2, maxWaitMinutes: 60, scope: 'owned-files-only', permissions: 'unchanged' },
      },
    }),
  });

  const { event } = inbox.offer({
    kind: 'session.returned',
    key: 'ses_00000000000000aa:ret:1',
    handler: 'monet',
    flowId: flow.id,
    projectId,
    packageId: 'p1',
    requirementId: 'req_aaaaaaaaaaaa',
    sessionId: 'ses_00000000000000aa',
    packet: { session: { id: 'ses_00000000000000aa', name: reqTitle } },
  });

  return { dir, clock, now, iso, sessionStore, inbox, flows, projects, requirements, pipeline, sent, flowId: flow.id, eventId: event.id, projectId };
}

test('Surface-Truth Gate rejects deliberate backend-only HP postcard fake completion and triggers automatic rework', async (t) => {
  const h = buildFlowHarness(t, {
    reqTitle: 'HP本番｜Nano Banana 3でポストカード見本画像を刷新',
    reqDetails: 'www.laa-inc.com トップページのポストカード見本画像を実際に刷新する',
    ownerText: 'しかもHP ポストカードも更新するって言ってたよな、旧見本画像のままじゃなくトップ本番を刷新して',
  });

  // Inject deliberate backend-only fake completion (engine/text/curl 200 only — exact failure from 2026-12-13).
  const res = await h.pipeline.applyVerdict(h.eventId, {
    verdict: 'verified',
    by: 'reviewer',
    note: 'バックエンドの生成エンジンと文言を更新し、git sha と curl 200 を確認しました',
    acceptance: [{ id: 'a1', status: 'passed', note: '生成エンジン更新済み' }],
    stages: {
      stage1: { status: 'passed', evidence: 'npm test passed' },
      stage2: {
        status: 'passed',
        evidence: 'dev/hp master SHA と curl https://www.laa-inc.com 200 を確認、生成エンジンと文言を更新',
        checkedItems: ['生成エンジン更新', 'curl 200'],
      },
      stage3: { status: 'passed', verifierRoute: 'neon-high', deterministicCheck: false },
    },
  });

  assert.equal(res.applied, 'rework', 'fake backend-only verified MUST be converted into rework');
  assert.equal(res.rejectedVerified, true);
  assert.equal(res.reason, 'surface_truth_mismatch');
  assert.ok(res.surfaceTruth.failures.some((f) => f.code === 'surface_truth_backend_only'));

  // Rework prompt was actually sent to the session with verbatim surface mismatch reason.
  assert.equal(h.sent.length, 1);
  assert.match(h.sent[0].text, /SURFACE-TRUTH VERIFICATION REJECTED/);
  assert.match(h.sent[0].text, /surface_truth_backend_only/);
  assert.match(h.sent[0].text, /Live HP root route/);

  // Requirement MUST stay in_progress (never completed) and package rework count incremented.
  const req = h.requirements.get(h.projectId, 'req_aaaaaaaaaaaa');
  assert.equal(req.status, 'in_progress');
  const flow = h.flows.get(h.flowId);
  assert.equal(flow.packages[0].state, 'running');
  assert.equal(flow.packages[0].rework, 1);

  // Completion reporter refuses to emit report for the unverified requirement.
  assert.equal(isVerified(req), false);
});

test('Surface-Truth Gate rejects subpage-only (/design) Awwwards 3D art completion for root `/` and passes with real `/` proof', async (t) => {
  const h = buildFlowHarness(t, {
    reqTitle: 'HP本番｜トップページにAwwwards参考の3Dアートセクションを追加',
    reqDetails: 'www.laa-inc.com のトップページ（/）へ3D WebGLアートを追加',
    ownerText: 'HPにawwards参考に3Dアート追加するって言ってたよな、トップページに表示して',
  });

  // Deliberate wrong-surface fake completion: only /design verified, not /.
  const rejected = await h.pipeline.applyVerdict(h.eventId, {
    verdict: 'verified',
    by: 'reviewer',
    note: '下層 /design に3Dキャンバスを追加して目視確認しました',
    acceptance: [{ id: 'a1', status: 'passed', note: '/design で表示確認' }],
    stages: {
      stage1: { status: 'passed', evidence: 'npm run build passed' },
      stage2: {
        status: 'passed',
        evidence: '下層 /design に3Dキャンバスを追加してスクリーンショット確認済み',
        checkedItems: ['/design の3D描画'],
      },
      stage3: { status: 'passed', verifierRoute: 'neon-high', deterministicCheck: false },
    },
  });

  assert.equal(rejected.applied, 'rework');
  assert.equal(rejected.rejectedVerified, true);
  assert.ok(rejected.surfaceTruth.failures.some((f) => f.code === 'surface_truth_subpage_only'));
  assert.equal(h.sent.length, 1);
  assert.equal(h.requirements.get(h.projectId, 'req_aaaaaaaaaaaa').status, 'in_progress');

  // Now simulate real reworked return WITH actual `/` live rendered visual proof.
  h.flows.setPackage(h.flowId, 'p1', (draft) => { draft.state = 'returned'; });
  const { event: ev2 } = h.inbox.offer({
    kind: 'session.returned',
    key: 'ses_00000000000000aa:ret:2',
    handler: 'monet',
    flowId: h.flowId,
    projectId: h.projectId,
    packageId: 'p1',
    requirementId: 'req_aaaaaaaaaaaa',
    sessionId: 'ses_00000000000000aa',
    packet: { session: { id: 'ses_00000000000000aa', name: 'HP本番｜トップページにAwwwards参考の3Dアートセクションを追加' } },
  });

  const passed = await h.pipeline.applyVerdict(ev2.id, {
    verdict: 'verified',
    by: 'reviewer',
    note: '本番トップ https://www.laa-inc.com/ の実画面で3D WebGLアート描画を目視確認済み',
    acceptance: [{ id: 'a1', status: 'passed', note: 'トップページ / の実画面3D描画を確認' }],
    surfaceProof: [
      {
        surface: 'web_top_route',
        route: '/',
        url: 'https://www.laa-inc.com/',
        observed: 'トップページ / の実画面で3D WebGL canvas描画をPC(1440px)とiPhone(390px)のスクリーンショットで目視確認',
        artifact: '/Users/laa/work/hp-proof/home-3d-1440.png',
        verifiedBy: 'reviewer',
      },
      {
        surface: 'web_visual_asset',
        route: '/',
        url: 'https://www.laa-inc.com/',
        observed: 'WebGL 3Dアート実画面描画と新見本画像を確認',
        artifact: '/Users/laa/work/hp-proof/home-3d-390.png',
        verifiedBy: 'reviewer',
      },
    ],
    stages: {
      stage1: { status: 'passed', evidence: 'npm run build && playwright home check passed' },
      stage2: {
        status: 'passed',
        evidence: 'https://www.laa-inc.com/ トップページ実画面で3D WebGL canvasの描画をスクリーンショット目視確認',
        checkedItems: ['https://www.laa-inc.com/ トップページ3Dアート実画面表示'],
      },
      stage3: { status: 'passed', verifierRoute: 'neon-high', deterministicCheck: false },
    },
  });

  assert.equal(passed.applied, 'verified');
  assert.equal(passed.requirement, 'completed');
  const completedReq = h.requirements.get(h.projectId, 'req_aaaaaaaaaaaa');
  assert.equal(completedReq.status, 'completed');
  assert.equal(isVerified(completedReq), true);
});

test('Surface-Truth Gate rejects Mac-only fake completion when iPhone TestFlight was requested', () => {
  const evalBad = evaluateSurfaceTruth({
    originalTexts: ['Hortensia All Staffの12社員3DアイコンスワイプをiPhone最優先でTestFlight配信して'],
    evidenceTexts: ['Mac mini版のみビルドしてローカル起動確認しました。git push済み。'],
  });
  assert.equal(evalBad.ok, false);
  assert.equal(evalBad.failures[0].code, 'surface_truth_device_mismatch');

  const evalGood = evaluateSurfaceTruth({
    originalTexts: ['Hortensia All Staffの12社員3DアイコンスワイプをiPhone最優先でTestFlight配信して'],
    evidenceTexts: ['iPhone TestFlight build 2612130645 を testflight.sh で配信し、ASC VALID / IN_BETA_TESTING を laa-app-gate post で確認済み。'],
  });
  assert.equal(evalGood.ok, true);
});

test('offerSession routes unlinked successor (`｜後継`) and user-visible surface sessions to monet verification instead of digest', (t) => {
  const dir = makeTmp(t);
  const now = () => Date.parse('2026-12-13T00:00:00.000Z');
  const sessionStore = createSessionStore({ file: join(dir, 'sessions.json'), now });
  const decisionStore = createDecisionStore({ dir, now });
  const inbox = createMonetInbox({ dir, now });
  const flows = createFlowStore({ dir, now });
  const pipeline = createFlowPipeline({
    flows,
    inbox,
    sessionStore,
    decisionStore,
    requirements: { get: () => null, list: () => [], forSession: () => null, update: () => {} },
    runners: {},
    now,
    config: () => ({
      inbox: { leaseMs: 600000, maxAttempts: 3, verifyOrigins: ['hermes-conduit'] },
      guards: { failureIndex: { enabled: false }, multiStageVerify: { enabled: false }, limits: {} },
    }),
  });

  pipeline.onTransition({
    previous: 'running',
    current: {
      id: 'ses_00000000000000bb',
      name: 'HP本番｜ポストカード刷新｜後継',
      phase: 'awaiting_review',
      version: 2,
      updatedAt: '2026-12-13T00:00:00.000Z',
      attentionTimestamp: '2026-12-13T00:00:00.000Z',
    },
    child: false,
    labels: null,
  });
  const evSucc = inbox.list({ limit: 10 }).find((e) => e.sessionId === 'ses_00000000000000bb');
  assert.ok(evSucc);
  assert.equal(evSucc.handler, 'monet', 'unlinked successor session MUST NOT silently degrade to digest');

  pipeline.onTransition({
    previous: 'running',
    current: {
      id: 'ses_00000000000000cc',
      name: 'メモ整理',
      phase: 'awaiting_review',
      version: 2,
      updatedAt: '2026-12-13T00:00:00.000Z',
      attentionTimestamp: '2026-12-13T00:00:00.000Z',
    },
    child: false,
    labels: null,
  });
  const evBenign = inbox.list({ limit: 10 }).find((e) => e.sessionId === 'ses_00000000000000cc');
  assert.ok(evBenign);
  assert.equal(evBenign.handler, 'digest');
});

test('Chat↔Session Self-Improvement Loop detects quoted owner corrections, blocks closing without rule/test + independent verify, and uses Projects as sole SSOT', (t) => {
  const dir = makeTmp(t);
  const clock = Date.parse('2026-12-13T00:00:00.000Z');
  const now = () => clock;
  const iso = new Date(clock).toISOString();

  // 1. Unwrap [Replying to your earlier message] and classify defect root cause.
  const quotedCorrection = '[Replying to your earlier message]\n> 告。社長、本番を確認しました。\n\nというかそういうのってあり得ない(レビューとかで絶対に気づかないといけない)\nのでHortensiaのchatとsession間の仕組みの問題が最優先でSession作成せないかんってわからんの？';
  assert.equal(stripReplyQuote(quotedCorrection).startsWith('というかそういうのってあり得ない'), true);
  const det1 = detectOwnerCorrection(quotedCorrection);
  assert.ok(det1?.matched);
  assert.equal(det1.rootCauseClass, 'surface_verification_miss');

  const det2 = detectOwnerCorrection('また会話が抜けてる\n後スワイプだけでastraつかうのしかもmaxとかもったいなさすぎ');
  assert.ok(det2?.matched);
  assert.equal(det2.rootCauseClass, 'conversation_drop');

  const det3 = detectOwnerCorrection('なんで何回いってもHortensiaのやつが完成線のかが全く分からん。\n自己改善の仕組みが全くできてないやろ？');
  assert.ok(det3?.matched);
  assert.equal(det3.rootCauseClass, 'self_improvement_gap');

  // 2. Follow-up intake refuses closing owner correction as `none`, attaches defectLoop metadata, and blocks closing without prevention + independent verification.
  const fups = createAllStaffFollowupStore({ file: join(dir, 'followups.json'), now });
  const msg = { uid: 'b91fb332bbd64aab84945592ac15f0e0', text: quotedCorrection };

  assert.throws(
    () => fups.recordIntake(msg, [{ index: 1, action: 'none', reason: '雑談' }]),
    (err) => err.code === 'correction_needs_remediation',
  );

  const intake = fups.recordIntake(msg, [{ index: 1, action: 'new', title: 'Chat↔Session検収漏れの抜本修正' }]);
  const fupId = intake.created[0].id;
  assert.equal(intake.created[0].defectLoop.isOwnerCorrection, true);
  assert.equal(intake.created[0].defectLoop.rootCauseClass, 'surface_verification_miss');

  // Cannot reportDone without antiRecurrenceRule/regressionTest + independentVerifiedBy.
  assert.throws(
    () => fups.reportDone(fupId, {
      completionSummary: 'Chat↔Session間の検収ゲートを修正しました',
      itemChecks: [{ index: 1, evidence: 'Bridge Surface-Truth Gate と回帰テストを実装して実画面と動作確認を実施済み' }],
      quiet: true,
    }),
    (err) => err.code === 'defect_loop_prevention_required',
  );

  assert.throws(
    () => fups.reportDone(fupId, {
      completionSummary: 'Chat↔Session間の検収ゲートを修正しました',
      itemChecks: [{ index: 1, evidence: 'Bridge Surface-Truth Gate と回帰テストを実装して実画面と動作確認を実施済み' }],
      regressionTest: 'bridge/test/surface-truth-self-improvement.test.mjs',
      quiet: true,
    }),
    (err) => err.code === 'defect_loop_independent_verify_required',
  );

  // Also test Project requirement closure gate directly (Projects as sole SSOT).
  const projects = createProjectStore({ file: join(dir, 'projects.json'), now });
  projects.mutate((all) => {
    all.prj_222222222222 = {
      id: 'prj_222222222222',
      name: 'Hortensia',
      nameSource: 'owner',
      version: 1,
      createdAt: iso,
      updatedAt: iso,
      requirements: [],
    };
  });
  let reqId;
  projects.mutate((all) => {
    changeRequirement(all.prj_222222222222, {
      action: 'add',
      body: {
        title: 'Chat↔Session自己改善ループの閉ループ化',
        source: 'owner',
        defectLoop: intake.created[0].defectLoop,
      },
      iso,
      belongs: () => true,
      author: 'monet',
    });
    reqId = all.prj_222222222222.requirements[0].id;
  });

  // Closing without prevention fails.
  assert.throws(() => {
    projects.mutate((all) => {
      changeRequirement(all.prj_222222222222, {
        action: 'update',
        id: reqId,
        body: { status: 'completed', verifiedBy: 'monet', note: '修正完了' },
        iso,
        belongs: () => true,
        author: 'monet',
      });
    });
  }, (err) => err.code === 'defect_loop_prevention_required');

  // Closing WITH durable regressionTest AND independent reviewer passes.
  projects.mutate((all) => {
    changeRequirement(all.prj_222222222222, {
      action: 'update',
      id: reqId,
      body: {
        status: 'completed',
        verifiedBy: 'reviewer',
        note: 'Veritas独立検収と回帰テスト合格を確認',
        defectLoop: {
          ...intake.created[0].defectLoop,
          antiRecurrenceRule: 'Surface-Truth Gate blocks backend-only/subpage-only completion',
          regressionTest: 'bridge/test/surface-truth-self-improvement.test.mjs',
          independentVerifiedBy: 'reviewer',
        },
      },
      iso,
      belongs: () => true,
      author: 'monet',
    });
  });

  const finalReq = projects.get('prj_222222222222').requirements[0];
  assert.equal(finalReq.status, 'completed');
  assert.equal(isVerified(finalReq), true);
  assert.equal(evaluateCompletion({ project: projects.get('prj_222222222222'), requestId: 'req-self-imp-1' }).ready, false);
});

test('Session archive drain reconciles legacy daemonArchivedAt/daemonDeletedAt tombstones without bulk-archiving live sessions or touching pinned rows (zero-rewrite idempotent)', (t) => {
  const dir = makeTmp(t);
  const file = join(dir, 'sessions.json');
  const now = () => Date.parse('2026-12-13T06:00:00.000Z');
  const store = createSessionStore({ file, now });

  const makeRow = (id, extra = {}) => ({
    id,
    requestId: `req-${id}`,
    phase: 'awaiting_review',
    version: 1,
    favorite: false,
    archivedAt: null,
    daemonArchivedAt: null,
    daemonDeletedAt: null,
    createdAt: '2026-11-01T00:00:00.000Z',
    updatedAt: '2026-11-02T00:00:00.000Z',
    ...extra,
  });

  // 1. Legacy Paseo archived ghost stuck in awaiting_review (unpinned) -> MUST reconcile.
  store.create({ record: makeRow('ses_0000000000000001', { daemonArchivedAt: '2026-11-03T00:00:00.000Z' }) });
  // 2. Legacy Paseo deleted ghost stuck in awaiting_review (unpinned) -> MUST reconcile.
  store.create({ record: makeRow('ses_0000000000000002', { daemonDeletedAt: '2026-12-10T00:00:00.000Z' }) });
  // 3. Pinned legacy row -> MUST NEVER be auto-archived or mutated.
  store.create({ record: makeRow('ses_0000000000000003', { daemonArchivedAt: '2026-11-03T00:00:00.000Z', favorite: true }) });
  // 4. Live unpinned awaiting_review session -> MUST NOT be bulk-archived without Veritas review!
  store.create({ record: makeRow('ses_0000000000000004') });
  // 5. Live pinned awaiting_review session -> MUST stay protected!
  store.create({ record: makeRow('ses_0000000000000005', { favorite: true }) });

  // Create runs prune() on subsequent creates; check explicit reconcileDaemonTombstones() too.
  const firstRun = store.reconcileDaemonTombstones();
  const s1 = store.get('ses_0000000000000001');
  const s2 = store.get('ses_0000000000000002');
  const s3 = store.get('ses_0000000000000003');
  const s4 = store.get('ses_0000000000000004');
  const s5 = store.get('ses_0000000000000005');

  assert.equal(s1.phase, 'closed');
  assert.equal(s1.archivedAt, '2026-11-03T00:00:00.000Z');
  assert.equal(s2.phase, 'closed');
  assert.equal(s2.archivedAt, '2026-12-10T00:00:00.000Z');
  assert.equal(s3.favorite, true);
  assert.equal(s3.archivedAt, null, 'pinned row MUST NEVER be auto-archived');
  assert.equal(s4.phase, 'awaiting_review', 'live unpinned awaiting_review MUST NOT be bulk-archived');
  assert.equal(s4.archivedAt, null);
  assert.equal(s5.favorite, true);
  assert.equal(s5.archivedAt, null);

  const summary = store.backlogSummary();
  assert.equal(summary.liveAwaitingReviewUnpinned, 1);
  assert.equal(summary.liveAwaitingReviewPinned, 1);
  assert.equal(summary.legacyDaemonTombstoneAwaitingReview, 1); // the pinned legacy row only
  assert.equal(summary.pinnedProtected, 1);

  // Zero-rewrite idempotency: second reconcile does 0 writes and leaves mtime identical.
  const mtimeBefore = statSync(file).mtimeMs;
  const secondRun = store.reconcileDaemonTombstones();
  assert.equal(secondRun.reconciled, 0);
  assert.equal(firstRun.reconciled >= 0, true);
  assert.equal(statSync(file).mtimeMs, mtimeBefore, 'idempotent second reconcile MUST NOT rewrite sessions.json');
});

test('Real-time Reviewer (Veritas) state projects queued, verifying, rework, verified, and summary counts for Hortensia UI', async (t) => {
  const h = buildFlowHarness(t, {
    reqTitle: 'HP本番｜トップページにAwwwards参考の3Dアートセクションを追加',
    reqDetails: 'www.laa-inc.com のトップページ（/）へ3D WebGLアートを追加',
    ownerText: 'HPトップにAwwwards参考の3Dアートを追加して',
  });
  const reader = createReviewerStateReader({ inbox: h.inbox, flows: h.flows, projects: h.projects });
  const row = h.sessionStore.get('ses_00000000000000aa');

  // 1. Newly returned event -> queued for Veritas review.
  const queued = reader.forSession(row);
  assert.equal(queued.reviewer, 'Veritas');
  assert.equal(queued.status, 'queued');

  // 2. A claim alone cannot prove Veritas is running; require a current lease.
  h.inbox.claim({ limit: 1 });
  assert.equal(reader.forSession(row).status, 'queued');
  const leased = { ...row, updatedAt: '2026-11-01T00:00:00Z', delegateSessionId: 'work-1' };
  const current = reader.snapshot(new Map([['work-1', leased.updatedAt]]));
  const verifying = current.forSession(leased);
  assert.equal(current.forSession({ ...leased, updatedAt: '2026-11-01T01:00:00Z' }).status, 'queued');
  assert.equal(current.forSession({ ...leased, favorite: true }), null);
  assert.equal(current.forSession({ ...leased, stopRequestedAt: leased.updatedAt }), null);
  assert.equal(verifying.status, 'verifying');
  assert.equal(verifying.stage, 'Veritas検収中');

  // 3. Fake subpage-only completion rejected to rework -> reviewer status shows rework + failedCodes.
  await h.pipeline.applyVerdict(h.eventId, {
    verdict: 'verified',
    by: 'reviewer',
    note: '下層 /design で3D確認しました',
    acceptance: [{ id: 'a1', status: 'passed', note: '/design 表示' }],
    stages: {
      stage1: { status: 'passed', evidence: 'build ok' },
      stage2: { status: 'passed', evidence: '下層 /design のスクリーンショット確認', checkedItems: ['/design 確認'] },
      stage3: { status: 'passed', verifierRoute: 'neon-high', deterministicCheck: false },
    },
  });
  const reworked = reader.forSession(row);
  assert.equal(reworked.status, 'rework');
  assert.equal(reworked.reworkCount, 1);
  assert.equal(reworked.surfaceTruth?.ok, false);
  assert.ok(reworked.surfaceTruth?.failedCodes.includes('surface_truth_subpage_only'));

  // 4. Real `/` proof accepted -> reviewer status shows verified with evidence & summary count.
  h.flows.setPackage(h.flowId, 'p1', (draft) => { draft.state = 'returned'; });
  const { event: ev2 } = h.inbox.offer({
    kind: 'session.returned',
    key: 'ses_00000000000000aa:ret:real',
    handler: 'monet',
    flowId: h.flowId,
    projectId: h.projectId,
    packageId: 'p1',
    requirementId: 'req_aaaaaaaaaaaa',
    sessionId: 'ses_00000000000000aa',
    packet: { session: { id: 'ses_00000000000000aa', name: row.name } },
  });
  await h.pipeline.applyVerdict(ev2.id, {
    verdict: 'verified',
    by: 'reviewer',
    note: '本番トップ https://www.laa-inc.com/ の実画面3D描画を目視確認',
    acceptance: [{ id: 'a1', status: 'passed', note: 'トップ / 3D表示確認' }],
    stages: {
      stage1: { status: 'passed', evidence: 'build ok' },
      stage2: { status: 'passed', evidence: 'https://www.laa-inc.com/ トップページ実画面でWebGL 3Dアートを目視確認', checkedItems: ['トップ / 3D描画確認'] },
      stage3: { status: 'passed', verifierRoute: 'neon-high', deterministicCheck: false },
    },
  });
  const snap = reader.snapshot();
  const verified = snap.forSession(row);
  assert.equal(verified.status, 'verified');
  assert.equal(verified.verifierBy, 'reviewer');
  assert.match(verified.evidence, /laa-inc\.com/);
  assert.equal(verified.surfaceTruth?.ok, true);
  const summary = snap.summarize([{ ...row, reviewer: verified }]);
  assert.equal(summary.verified, 1);
});
