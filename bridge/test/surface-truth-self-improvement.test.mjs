import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

import { createAllStaffFollowupStore, syncTargetRequirementFromFollowup } from '../src/all-staff-followups.mjs';
import { detectOwnerCorrection, ownerTextFromRow, stripReplyQuote } from '../src/all-staff-intake.mjs';
import { followupsCommand } from '../src/cli-followups.mjs';
import { createDecisionStore } from '../src/decisions/store.mjs';
import { createFlowPipeline } from '../src/flow/pipeline.mjs';
import { createFlowStore } from '../src/flow/store.mjs';
import { evaluateSurfaceTruth, extractRequestedSurfaces, stripQuotedReplyBlock } from '../src/flow/surface-truth.mjs';
import { createMonetInbox } from '../src/monet/inbox.mjs';
import { evaluateCompletion, isVerified } from '../src/notify/completion-report.mjs';
import { createProjectStore } from '../src/routes/projects.mjs';
import { changeRequirement } from '../src/routes/project-requirements.mjs';
import { createSessionStore } from '../src/sessions/store.mjs';
import { createReviewerStateReader } from '../src/sessions/reviewer-state.mjs';
import { openBridgeDb } from '../src/store/bridge-db.mjs';
import { AREAS } from '../src/store/areas.mjs';
import { mirrorDocument } from '../src/store/mirror.mjs';

function makeTmp(t) {
  const dir = mkdtempSync(join(tmpdir(), 'laa-surface-truth-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
}

function buildFlowHarness(t, { projectId = 'prj_111111111111', reqTitle, reqDetails, ownerText, packages = null, packageId = 'p1' }) {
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
    const basePackages = packages ?? [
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
    draft.packages = basePackages.map((pkg) => ({
      requirementId: 'req_aaaaaaaaaaaa',
      returnedAt: iso(),
      ...pkg,
    }));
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
    packageId,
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

test('Classifier prevents polite 〜なんですけど...〜ない false positives, preserves [Replying to my earlier message] self-quotes, and filters [System: rows', () => {
  // Real production false positives from 2026-12-13 (fup_ef4baf4c9a11 & fup_cb4ad6a40f31) MUST NOT trigger defectLoop.
  const polite1 = '先ほどのカムパニュラの件なんですけど、ウィスパーラージが早いのでそれでいいんじゃないかなというふうに思ってます。音声認識として追加してほしいです。';
  const polite2 = '了解です、それでお願いします。もし今のアストラだったらできるかもしれないなっていう相談なんですけど、初回タップ遷移を最小化できないかなと。';
  assert.equal(detectOwnerCorrection(polite1), null, 'polite 〜なんですけど...〜ない must not falsely trigger defectLoop');
  assert.equal(detectOwnerCorrection(polite2), null, 'polite 相談なんですけど...できないかな must not falsely trigger defectLoop');

  // Real production self-quoted re-assertion (fup_13707628885f) MUST preserve owner's own quoted defect & surface.
  const selfQuoted = '[Replying to my earlier message]\n> なんで何回いってもHortensiaのやつが完成線のかが全く分からん。\n> 自己改善の仕組みが全くできてないやろ？\n> iPhone TestFlightで配信して\n\nここら辺も';
  const unwrapped = stripReplyQuote(selfQuoted);
  assert.match(unwrapped, /自己改善の仕組みが全くできてない/);
  assert.match(unwrapped, /ここら辺も/);
  const det = detectOwnerCorrection(selfQuoted);
  assert.ok(det?.matched, 'self-quoted owner defect must still be detected');
  assert.equal(det.rootCauseClass, 'self_improvement_gap');
  assert.match(stripQuotedReplyBlock(selfQuoted), /iPhone TestFlight/);
  const surfaces = extractRequestedSurfaces([selfQuoted]);
  assert.ok(surfaces.some((s) => s.surface === 'ios_testflight'), 'self-quoted surface directive must retain ios_testflight');

  // Title-case Hermes runtime system rows MUST be ignored by intake.
  assert.equal(ownerTextFromRow({
    content: '[System: The active model for this chat has changed to gemini-4-neon via provider laa-agy.]',
  }), null);
});

test('Work UUID session sync, non-flow Surface-Truth enforcement, Veritas independent verify propagation, and CLI defect-loop closure work end-to-end', async (t) => {
  const dir = makeTmp(t);
  const nowMs = Date.parse('2026-12-13T04:00:00.000Z');
  const now = () => nowMs;
  const iso = new Date(nowMs).toISOString();
  const projectId = 'prj_d82f97da13e4';
  const workUuid = '01a26da0-95cd-8e15-86cb-67d3f2d21cb1';
  const bridgeSid = 'ses_1d56ef3c7cef8aa2';

  const projects = createProjectStore({ file: join(dir, 'projects.json'), now });
  const sessions = createSessionStore({ file: join(dir, 'sessions.json'), now });
  const decisions = createDecisionStore({ dir, now });
  const inbox = createMonetInbox({ dir, now });
  const flows = createFlowStore({ dir, now });
  const followups = createAllStaffFollowupStore({ file: join(dir, 'all-staff-followups.json'), now });

  projects.mutate((all) => {
    all[projectId] = {
      id: projectId,
      name: 'Hortensia',
      nameSource: 'owner',
      version: 1,
      createdAt: iso,
      updatedAt: iso,
      requirements: [
        {
          id: 'req_6fd26eaf76e3',
          title: 'Hortensia未完・HPトップのポストカード刷新と自己改善',
          details: 'HPトップのポストカード見本画像を刷新してiPhone TestFlightで配信して。何回いってもできてない。',
          source: 'owner',
          status: 'not_started',
          order: 0,
          sessionIds: [],
          acceptance: [{ id: 'ac_1', text: 'HPトップのポストカード刷新とiPhone TestFlight配信', status: 'open', origin: 'owner', note: null, checkedAt: null }],
          updatedAt: iso,
        },
      ],
    };
  });

  sessions.create({
    record: {
      id: bridgeSid,
      requestId: 'fup_test_1',
      projectId,
      name: 'Hortensia｜自己改善とHPポストカード修正',
      profile: 'neon-xhigh',
      phase: 'awaiting_review',
      version: 1,
      favorite: false,
      delegate: { sessionId: workUuid },
      archivedAt: null,
      daemonArchivedAt: null,
      daemonDeletedAt: null,
      createdAt: iso,
      updatedAt: iso,
    },
  });

  // 1. Intake creates defectLoop followup; linking a Work UUID (not ses_...) syncs Bridge ses_... AND defectLoop into Projects immediately.
  const intake = followups.recordIntake(
    { uid: '6171321f4da34060ac35e4c63b54cb71', text: '何回いってもHPトップのポストカード更新ができてないしiPhone TestFlightにも反映されてない' },
    [{ index: 1, action: 'new', title: 'HPポストカード刷新とiPhone配信の是正' }],
    { status: 'in_progress' },
  );
  const fupId = intake.created[0].id;
  const updatedFup = followups.update(fupId, {
    target: { projectId, requirementId: 'req_6fd26eaf76e3' },
    linkedSessionId: workUuid,
  }, { callerKind: 'monet' });
  assert.equal(updatedFup.defectLoop.remediationSessionId, workUuid, 'update() must populate defectLoop.remediationSessionId');

  const syncRes = syncTargetRequirementFromFollowup(updatedFup, { projectStore: projects, sessionStore: sessions, callerKind: 'monet', now });
  assert.equal(syncRes.synced, true);
  const syncedReq = projects.get(projectId).requirements[0];
  assert.deepEqual(syncedReq.sessionIds, [bridgeSid], 'Work agent UUID must resolve to Bridge ses_... in req.sessionIds');
  assert.equal(syncedReq.status, 'in_progress');
  assert.equal(syncedReq.defectLoop?.isOwnerCorrection, true, 'defectLoop must propagate to Projects while in_progress');

  // 2. Non-flow standalone session return via offerSession() binds BOTH followupId AND requirementId, and runs Surface-Truth Gate!
  const requirements = {
    get: (pid, rid) => (projects.get(pid)?.requirements ?? []).find((r) => r.id === rid) ?? null,
    list: (pid) => (projects.get(pid)?.requirements ?? []).filter((r) => !r.withdrawnAt),
    forSession: (pid, sid) => (projects.get(pid)?.requirements ?? []).find((r) => (r.sessionIds ?? []).includes(sid)) ?? null,
    update: (pid, rid, body, author = 'monet') => {
      projects.mutate((all) => {
        changeRequirement(all[pid], { action: 'update', id: rid, body, iso, belongs: () => true, author });
      });
      return (projects.get(pid)?.requirements ?? []).find((r) => r.id === rid) ?? null;
    },
  };
  const sent = [];
  const pipeline = createFlowPipeline({
    flows,
    inbox,
    sessionStore: sessions,
    decisionStore: decisions,
    followupStore: followups,
    requirements,
    runners: {
      send: async (payload) => { sent.push(payload); return { ok: true }; },
      lastReply: async () => 'RESULT: done\nCHANGED: backend updated\nVERIFIED: curl 200\nRESIDUAL: none\nNEEDS_OWNER: none',
    },
    now,
    config: () => ({
      inbox: { leaseMs: 600000, maxAttempts: 3, verifyOrigins: ['hermes-conduit'] },
      verifier: { profile: 'laa-reviewer', route: 'pi-gpt-6.3-astra-max', fallbackRoute: 'neon-xhigh' },
      guards: { failureIndex: { enabled: false }, multiStageVerify: { enabled: true }, limits: {} },
    }),
  });

  // Simulate session return even if req.sessionIds hadn't matched (matched via followupStore).
  pipeline.onTransition({
    previous: 'running',
    current: sessions.get(bridgeSid),
    child: false,
    labels: null,
  });
  const ev = inbox.list({ limit: 10 }).find((e) => e.sessionId === bridgeSid);
  assert.ok(ev);
  assert.equal(ev.followupId, fupId);
  assert.equal(ev.requirementId, 'req_6fd26eaf76e3', 'offerSession must populate requirementId from matched followup');

  // Fake backend-only completion MUST be caught by Surface-Truth Gate even on non-flow standalone sessions!
  const fakeRes = await pipeline.applyVerdict(ev.id, {
    verdict: 'verified',
    by: 'reviewer',
    note: 'バックエンドの生成エンジンを更新してcurl 200を確認しました',
    stages: {
      stage1: { status: 'passed', evidence: 'npm test passed' },
      stage2: { status: 'passed', evidence: 'curl 200 と git sha を確認', checkedItems: ['curl 200'] },
      stage3: { status: 'passed', verifierRoute: 'pi-gpt-6.3-astra-max', deterministicCheck: false },
    },
  });
  assert.equal(fakeRes.applied, 'rework');
  assert.equal(fakeRes.reason, 'surface_truth_mismatch');
  assert.equal(sent.length, 1);

  // Real surface-verified Veritas review records independentVerifiedBy='reviewer' on BOTH followup & requirement without 422 deadlock (holding req at in_progress until prevention rule/test is supplied).
  const { event: ev2 } = inbox.offer({
    kind: 'session.returned',
    key: `${bridgeSid}:ret:real`,
    handler: 'monet',
    projectId,
    requirementId: 'req_6fd26eaf76e3',
    followupId: fupId,
    sessionId: bridgeSid,
    packet: { session: { id: bridgeSid, name: 'Hortensia｜自己改善とHPポストカード修正' } },
  });
  const realVerdict = await pipeline.applyVerdict(ev2.id, {
    verdict: 'verified',
    by: 'reviewer',
    note: '本番トップ https://www.laa-inc.com/ の新見本画像目視とiPhone TestFlight build 2612131400を確認',
    stages: {
      stage1: { status: 'passed', evidence: 'npm test passed' },
      stage2: {
        status: 'passed',
        evidence: 'https://www.laa-inc.com/ トップページ実画面で新見本画像をスクリーンショット目視確認、iPhone TestFlight build 2612131400 を ASC VALID で確認',
        checkedItems: ['トップ / ポストカード実画像', 'iPhone TestFlight build 2612131400'],
      },
      stage3: { status: 'passed', verifierRoute: 'pi-gpt-6.3-astra-max', deterministicCheck: false },
    },
  });
  assert.equal(realVerdict.applied, 'verified');
  assert.equal(realVerdict.requirement, 'pending_defect_prevention');
  assert.equal(followups.get(fupId).defectLoop.independentVerifiedBy, 'reviewer');
  assert.equal(projects.get(projectId).requirements[0].defectLoop.independentVerifiedBy, 'reviewer');

  // 3. CLI `followups report-done` now accepts --anti-recurrence-rule, --regression-test, --independent-verified-by, --surface-proof,
  //    AND reconciles synthetic origin='owner' ac_1 so the Project requirement transitions cleanly to `completed`!
  let stdout = '';
  const rc = await followupsCommand([
    'report-done', fupId,
    '--summary', 'HPトップ見本画像刷新とiPhone TestFlight build 2612131400を確認済み',
    '--quiet',
    '--check', '1=https://www.laa-inc.com/ トップページ実画面で新見本画像をスクリーンショット目視確認し、iPhone TestFlight build 2612131400 を ASC VALID で確認',
    '--regression-test', 'bridge/test/surface-truth-self-improvement.test.mjs',
    '--anti-recurrence-rule', 'Non-flow followup sessions enforce Surface-Truth Gate and sync Work UUIDs to Projects',
    '--independent-verified-by', 'reviewer',
    '--surface-proof', JSON.stringify({ surface: 'ios_testflight', build: '2612131400', observed: 'ASC VALID IN_BETA_TESTING', verifiedBy: 'reviewer' }),
    '--json',
  ], { stateDir: dir, now, out: (s) => { stdout += s; }, errOut: () => {} });
  assert.equal(rc, 0, stdout);
  const finalReq = projects.get(projectId).requirements[0];
  assert.equal(finalReq.status, 'completed', 'synthetic owner ac_1 must reconcile after verified report-done + surfaceProof + defectLoop');
  assert.equal(finalReq.acceptance[0].status, 'passed');
  assert.equal(finalReq.verifiedBy, 'reviewer');
  assert.equal(finalReq.defectLoop.regressionTest, 'bridge/test/surface-truth-self-improvement.test.mjs');
});

test('Withdrawing an awaiting_decision requirement clears status out of awaiting_decision so bridge.db mirrors with 0 rejects', () => {
  const project = {
    id: 'prj_a',
    name: 'Harness',
    version: 1,
    requirements: [
      { id: 'req_111111111111', title: 'Stale decision req', source: 'owner', status: 'awaiting_decision', order: 0, sessionIds: [], updatedAt: '2026-12-12T00:00:00.000Z' },
    ],
  };
  changeRequirement(project, {
    action: 'withdraw',
    id: 'req_111111111111',
    body: { reason: 'Superseded by owner instruction' },
    iso: '2026-12-13T04:00:00.000Z',
    belongs: () => true,
    author: 'monet',
  });
  assert.equal(project.requirements[0].status, 'in_progress');
  assert.equal(project.requirements[0].withdrawnAt, '2026-12-13T04:00:00.000Z');

  const db = openBridgeDb(':memory:');
  const projectsArea = AREAS.find((a) => a.area === 'projects');
  const stats = mirrorDocument(db, projectsArea, { schema: 1, projects: { prj_a: project } });
  assert.equal(stats.rejected, 0, 'withdrawn awaiting_decision requirement must mirror with 0 rejects');
  db.close();
});

test('Surface extraction ignores filesystem/tool-call paths but keeps real HP requests', () => {
  const leaked = [
    'fup_ba34496b4a48 の報告に漏れた道具出力: /Users/laa/dev/hp/components/Hero.tsx を参照',
    '{"tool":"read","path":"/Users/laa/dev/hp/components"}',
    '`/tmp/hp/leaked.json` と dev/hp/Hero.tsx',
    '/Users/laa/dev/hp/design/about を読んだだけの漏れ',
    '「dev/hp/Hero.tsx」と（dev/hp/components）の差分を確認',
    'dev/hpを更新するための内部ログ出力',
    '[Replying to your earlier message]\n> <persisted-output>\n> 274|  /Users/laa/dev/hp top: [\'app\', \'components\']\n> {"matches_text": "/Users/laa/dev/hp/components/StaffOfficeSection.tsx\\n  38: const x = 1;"}\n\nAll StaffにACP内部プロンプトが漏洩表示されるバグを直して',
    '274|  /Users/laa/dev/hp top: [\'app\', \'components\']\n{"matches_text": "/Users/laa/dev/hp/components/StaffOfficeSection.tsx\\n  38: const x = 1;"}',
  ];
  for (const text of leaked) {
    const surfaces = extractRequestedSurfaces([text]);
    assert.deepEqual(surfaces.filter((s) => s.surface.startsWith('web_')), [], text);
  }
  const ev = evaluateSurfaceTruth({ originalTexts: leaked, evidenceTexts: ['git sha abc123'] });
  assert.equal(ev.ok, true);
  assert.deepEqual(ev.required, []);

  // Real owner requests about HP / laa-inc.com / top page stay strictly enforced.
  assert.ok(extractRequestedSurfaces(['HPを更新して']).some((s) => s.surface === 'web_top_route'));
  assert.ok(extractRequestedSurfaces(['HPのトップページを更新して']).some((s) => s.surface === 'web_top_route'));
  assert.ok(extractRequestedSurfaces(['HP/トップページの見た目を直して']).some((s) => s.surface === 'web_top_route'));
  assert.ok(extractRequestedSurfaces(['www.laa-inc.com のポストカードを刷新して']).some((s) => s.surface === 'web_top_route'));
  assert.ok(extractRequestedSurfaces(['HP本番の /design ページを直して']).some((s) => s.surface === 'web_explicit_route' && s.expectedRoute === '/design'));
});

test('Pipeline verified verdict clips legacy >1000B followup defectLoop.originalOwnerQuote before updating requirement', async (t) => {
  const dir = makeTmp(t);
  const nowMs = Date.parse('2026-12-13T15:00:00.000Z');
  const now = () => nowMs;
  const iso = new Date(nowMs).toISOString();
  const projectId = 'prj_d82f97da13e4';
  const reqId = 'req_777788889999';
  const bridgeSid = 'ses_abcdef1234567890';

  const projects = createProjectStore({ file: join(dir, 'projects.json'), now });
  const sessions = createSessionStore({ file: join(dir, 'sessions.json'), now });
  const decisions = createDecisionStore({ dir, now });
  const inbox = createMonetInbox({ dir, now });
  const flows = createFlowStore({ dir, now });
  const followups = createAllStaffFollowupStore({ file: join(dir, 'all-staff-followups.json'), now });

  projects.mutate((all) => {
    all[projectId] = {
      id: projectId,
      name: 'Hortensia',
      nameSource: 'owner',
      version: 1,
      createdAt: iso,
      updatedAt: iso,
      requirements: [
        {
          id: reqId,
          title: 'Bridge 内部不具合修正',
          details: '内部ロジックの不具合を直す',
          source: 'owner',
          status: 'in_progress',
          order: 0,
          sessionIds: [bridgeSid],
          acceptance: [{ id: 'ac_1', text: '回帰テスト通過', status: 'open', origin: 'owner', note: null, checkedAt: null }],
          updatedAt: iso,
        },
      ],
    };
  });
  sessions.create({
    record: {
      id: bridgeSid,
      requestId: 'req_legacy_clip_test',
      projectId,
      name: 'Bridge｜レガシー長文引用クリップ検証',
      profile: 'neon-high',
      phase: 'awaiting_review',
      version: 1,
      favorite: false,
      archivedAt: null,
      daemonArchivedAt: null,
      daemonDeletedAt: null,
      createdAt: iso,
      updatedAt: iso,
    },
  });

  const legacyQuote = `まだ直ってない。${'長い日本語の指摘テキストが続きます。'.repeat(60)}`;
  assert.ok(Buffer.byteLength(legacyQuote, 'utf8') > 1500);
  const fup = followups.create({
    title: 'レガシー長文引用テスト',
    instruction: legacyQuote,
    trigger: { type: 'manual' },
    target: { projectId, requirementId: reqId },
    linkedSessionId: bridgeSid,
    status: 'in_progress',
  }, { callerKind: 'monet' });
  const fupPath = join(dir, 'all-staff-followups.json');
  const rawFupDoc = JSON.parse(readFileSync(fupPath, 'utf8'));
  rawFupDoc.items[0].defectLoop = {
    isOwnerCorrection: true,
    rootCauseClass: 'general_defect',
    originalOwnerQuote: legacyQuote,
    sourceMessageUid: 'c'.repeat(32),
    remediationSessionId: bridgeSid,
    antiRecurrenceRule: 'clip defectLoop.originalOwnerQuote <= 1000B',
    regressionTest: 'bridge/test/surface-truth-self-improvement.test.mjs',
    independentVerifiedBy: null,
  };
  writeFileSync(fupPath, JSON.stringify(rawFupDoc, null, 2));

  const requirements = {
    get: (pid, rid) => (projects.get(pid)?.requirements ?? []).find((r) => r.id === rid) ?? null,
    list: (pid) => (projects.get(pid)?.requirements ?? []).filter((r) => !r.withdrawnAt),
    forSession: (pid, sid) => (projects.get(pid)?.requirements ?? []).find((r) => (r.sessionIds ?? []).includes(sid)) ?? null,
    update: (pid, rid, body, author = 'monet') => {
      projects.mutate((all) => {
        changeRequirement(all[pid], { action: 'update', id: rid, body, iso, belongs: () => true, author });
      });
      return (projects.get(pid)?.requirements ?? []).find((r) => r.id === rid) ?? null;
    },
  };
  const pipeline = createFlowPipeline({
    flows,
    inbox,
    sessionStore: sessions,
    decisionStore: decisions,
    followupStore: followups,
    requirements,
    runners: {
      send: async () => ({ ok: true }),
      lastReply: async () => 'RESULT: done',
    },
    now,
    config: () => ({
      inbox: { leaseMs: 600000, maxAttempts: 3, verifyOrigins: ['hermes-conduit'] },
      verifier: { profile: 'laa-reviewer', route: 'pi-gpt-6.3-astra-max', fallbackRoute: 'neon-xhigh' },
      guards: { failureIndex: { enabled: false }, multiStageVerify: { enabled: true }, limits: {} },
    }),
  });

  const { event } = inbox.offer({
    kind: 'session.returned',
    key: `${bridgeSid}:legacy-quote:1`,
    sessionId: bridgeSid,
    projectId,
    requirementId: reqId,
    followupId: fup.id,
    origin: 'hermes-conduit',
    packet: { session: { id: bridgeSid, name: 'Bridge｜レガシー長文引用クリップ検証' } },
  });
  const res = await pipeline.applyVerdict(event.id, {
    verdict: 'verified',
    by: 'reviewer',
    note: 'UTF-8 1000Bクリップと回帰テスト通過を確認',
    acceptance: [{ id: 'ac_1', status: 'passed', note: 'テスト通過' }],
    stages: {
      stage1: { status: 'passed', evidence: 'node --test passed' },
      stage2: { status: 'passed', evidence: 'verified <= 1000B UTF-8 clip', checkedItems: ['ac_1'] },
      stage3: { status: 'passed', verifierRoute: 'pi-gpt-6.3-astra-max', deterministicCheck: false },
    },
  });
  assert.equal(res.applied, 'verified');
  assert.equal(res.requirement, 'completed');
  const updatedReq = requirements.get(projectId, reqId);
  assert.ok(updatedReq.defectLoop?.originalOwnerQuote);
  assert.ok(Buffer.byteLength(updatedReq.defectLoop.originalOwnerQuote, 'utf8') <= 1000);
  assert.ok(updatedReq.defectLoop.originalOwnerQuote.endsWith('…'));
});

test('Surface extraction ignores reference-only PR video mentions but still requires drive_video for video deliverables', () => {
  const refOnly = extractRequestedSurfaces([
    'Gazania｜iOS・PCチャートUI刷新\n5. QT等の手法インジケーター（Gazania PR動画で提示した表現含む）を表示可能にする。iPhone TestFlight最優先→Mac配信。',
  ]);
  assert.ok(!refOnly.some((s) => s.surface === 'drive_video'), `unexpected drive_video: ${JSON.stringify(refOnly)}`);
  assert.ok(refOnly.some((s) => s.surface === 'ios_testflight'));
  assert.ok(refOnly.some((s) => s.surface === 'mac_app'));

  const deliverable = extractRequestedSurfaces([
    'Gazania PR動画を制作してWorkspace DriveへMP4納品し、実動画を直接視聴確認する。',
  ]);
  assert.ok(deliverable.some((s) => s.surface === 'drive_video'));
});

test('DRIVE_VIDEO_RE ignores technical/non-video hortensia://drive URI references while enforcing genuine video deliveries (req_0376b7591386, req_9f9b90483195)', () => {
  // Exact production false positive from req_9f9b90483195 (memory_hygiene.py URI handling & near_duplicate guard).
  const reqMemoryHygiene = {
    title: 'memory_hygiene.py｜hortensia://リンク誤検知（missing_link）と別作品定型文のnear_duplicate誤検知修正',
    details: 'laa-console integrity selfAudit P2（memory-hygiene 6件：Brain/Memory/decisions-tools.md:119,121,122 の missing_link×3 および near_duplicate×3）の未担当残件引継ぎ。\n1) missing_link誤検知（3件）：decisions-tools.md:119,121,122 のリンクはいずれも hq/AGENTS.md 所定の有効な hortensia://drive?account=ultra&id=...&kind=file URI だが、hq/harness/memory_hygiene.py:_target_exists()（133行目）が http:// / https:// / mailto: / # のみスキップしており、dev/inventory/collector/integrity.ts と違ってカスタムURIスキームをローカル欠損ファイル扱いしている。\n2) near_duplicate誤検知（3組）：119行目（J67『Astrantia Launch』30秒）・121行目（J18『LAA Brand Film』28秒）・122行目（J17『The Escape Artist』24秒）は3作品それぞれの別決定・別Drive ID。\n3) hq/harness/test_memory_hygiene.py に回帰テストを追加し通過させ、laa-harness-audit 再実行後に上記6件のP2警告が解消されること。',
  };
  assert.deepEqual(extractRequestedSurfaces([reqMemoryHygiene.title, reqMemoryHygiene.details]), []);
  const hygieneEval = evaluateSurfaceTruth({
    requirement: reqMemoryHygiene,
    evidenceTexts: ['hq master 56e0c068; test_memory_hygiene 7/7 PASS; test_harness_audit 2/2 PASS; laa-harness-audit --probe memory_hygiene --no-write --json -> ok:true, totalProposals:0'],
  });
  assert.equal(hygieneEval.ok, true);
  assert.deepEqual(hygieneEval.required, []);

  // Other technical/spec/non-video hortensia://drive URI references do not require video proof.
  const nonVideoCases = [
    'HortensiaのChat・All Staffでhortensia://drive直リンクがリンク化されない不具合の修正',
    'Verify memory_hygiene.py accepts hortensia://drive?account=ultra&id=abc123456&kind=file URIs in unit tests.',
    '仕様書 hortensia://drive?account=workspace&id=abc123456&kind=file の整合性を確認する。',
    'Check Drive folder link hortensia://drive?account=workspace&id=folder1234&kind=folder parser rules.',
  ];
  for (const text of nonVideoCases) {
    const surfaces = extractRequestedSurfaces([text]);
    assert.ok(!surfaces.some((s) => s.surface === 'drive_video'), `unexpected drive_video for: ${text} -> ${JSON.stringify(surfaces)}`);
  }

  // Genuine intro/promo/brand video deliveries (JP & EN, with or without hortensia://drive) still require drive_video proof.
  const genuineVideoCases = [
    'LAA紹介動画を制作してDriveへ納品し、再生確認する。',
    'ブランドPR動画を hortensia://drive?account=ultra&id=abc123456&kind=file へ格納して提出する。',
    '動画を hortensia://drive?account=workspace&id=abc123456&kind=file にアップロードして確認する。',
    'Produce the intro video and deliver it to Google Drive.',
    'Upload the promo video to hortensia://drive?account=ultra&id=abc123456&kind=file and verify playback.',
    'Export the video to MP4 and upload to Drive.',
  ];
  for (const text of genuineVideoCases) {
    const surfaces = extractRequestedSurfaces([text]);
    assert.ok(surfaces.some((s) => s.surface === 'drive_video'), `missing drive_video for: ${text} -> ${JSON.stringify(surfaces)}`);
    const rejected = evaluateSurfaceTruth({
      originalTexts: [text],
      evidenceTexts: ['unit test PASS and commit pushed to master'],
    });
    assert.equal(rejected.ok, false, `video delivery without proof must fail: ${text}`);
    assert.equal(rejected.failures[0]?.code, 'surface_truth_video_unverified');
    const accepted = evaluateSurfaceTruth({
      originalTexts: [text],
      evidenceTexts: ['実動画再生確認済・Drive納品リンク hortensia://drive?account=ultra&id=1cr1z44jWQ54OrTM5M5v0PMZ2LkIaYcWl&kind=file'],
    });
    assert.equal(accepted.ok, true, `video delivery with valid proof must pass: ${text}`);
  }

  // Exact req_0376b7591386 self-referential meta-spec (follow-up sentence uses 証明必須を維持 / 回帰試験)
  // must not self-deadlock on drive_video, while mixed delivery imperatives remain enforced.
  const reqSelfMeta = {
    title: 'Surface Truth｜技術文中のDrive URIを動画納品と誤判定しない',
    details: 'hermes-conduitのsurface-truth.mjsで、memory_hygiene.pyのhortensia://drive URI処理試験がdrive_videoに分類される事象を修正。技術参照のみのケースは動画証明不要、実際の紹介動画のDrive納品は証明必須を維持し、両経路を回帰試験する。修正後にreq_9f9b90483195の受入を再検証する。',
  };
  assert.deepEqual(extractRequestedSurfaces([reqSelfMeta.title, reqSelfMeta.details]), []);
  assert.equal(evaluateSurfaceTruth({
    requirement: reqSelfMeta,
    evidenceTexts: ['master pushed; 124/124 pass; smoke:stability 8/8 PASS'],
  }).ok, true);

  const mixedMetaWithDelivery = extractRequestedSurfaces([
    'surface-truth.mjsの誤判定を修正する。証明必須を維持し、実際の紹介動画をDriveへ納品する。',
  ]);
  assert.ok(mixedMetaWithDelivery.some((s) => s.surface === 'drive_video'), `mixed delivery imperative must keep drive_video: ${JSON.stringify(mixedMetaWithDelivery)}`);
});

test('MAC_APP_RE ignores bare Mac mini execution-host/non-app references while enforcing real Mac app delivery requirements', () => {
  // Exact production false positive from Session 01a2741b (req_4e9eae2bedf6) + other non-app Mac mini / Catalyst / web-.app texts.
  const nonAppCases = [
    'ローカルLLM夜間再測（gemma-4-e4b / Qwen3.5-9B）とColab空き枠best-windows確定\n(1) /Users/laa/work/haru-free-gpu-20261214/bench_local_llm.py を用いて gemma-4-e4b-it-4bit と Qwen3.5-9B-MLX-4bit をMac miniで取得・実測し、local_live共存性を比較する。(2) laa-colab-probe best-windows --json で最適時間帯を確定する。',
    'hq Python/MLXベンチマーク・CLI・プローブをMac miniで実行してログへ追記する',
    'Mac mini上のLAA本番Hermes（v0.22.2）をv1.0.0へ安全にアップデートする',
    'Drive活用によるMac mini容量の最適化と内蔵SSD空き確保',
    'Mac miniの開発フォルダ・状態領域のSpotlight除外設定の適用・負荷確認',
    'Mac miniローカルLLMはCampanula Haasのみとし、重み0Bを維持する',
    'Mac miniでFirewall有効・Stealth on、nodeの非loopback待受0件を確認する',
    'Mac Catalyst ユニットテスト（ConduitTests）失敗5スイートを修正してlaa-app-gate preを通す',
    'MacBookビルド並列活用で未完iOS案件のxcodebuildを高速化する',
    'beautifuldecks.app や flowmusic.app や preview.vercel.app を参考にデザイン案を整理する',
    'console.log(m.APP.name) と /Applications/Xcode.app/Contents/Developer/usr/bin/python3 の出力を確認する',
  ];
  for (const text of nonAppCases) {
    const surfaces = extractRequestedSurfaces([text]);
    assert.ok(!surfaces.some((s) => s.surface === 'mac_app'), `unexpected mac_app for non-app case: ${text} -> ${JSON.stringify(surfaces)}`);
  }

  // Non-app bare Mac mini requirement passes evaluateSurfaceTruth with standard CLI/test/git evidence (no surface_truth_mac_unverified).
  const benchEval = evaluateSurfaceTruth({
    originalTexts: [nonAppCases[0]],
    evidenceTexts: ['bench_local_llm.py 実測追記・hq inventory:check・unittest・laa-console integrity 通過、master push 済み'],
  });
  assert.equal(benchEval.ok, true, `bare Mac mini benchmark must not fail Surface-Truth: ${JSON.stringify(benchEval)}`);
  assert.deepEqual(benchEval.required, []);

  // iPhone-only TestFlight built on Mac mini as host must require ios_testflight ONLY (not mac_app).
  const iosHostedOnMini = extractRequestedSurfaces([
    'Magnolia｜iPhone向けTestFlightアプリの構築・配信。Mac mini単独で署名・アーカイブ・TestFlightアップロードを行う。',
  ]);
  assert.ok(iosHostedOnMini.some((s) => s.surface === 'ios_testflight'));
  assert.ok(!iosHostedOnMini.some((s) => s.surface === 'mac_app'), `iPhone-only build hosted on Mac mini must not require mac_app: ${JSON.stringify(iosHostedOnMini)}`);

  // Explicit Mac exclusion still prevents mac_app.
  const excluded = extractRequestedSurfaces(['Macは不要、iPhone TestFlightのみ配信して']);
  assert.ok(excluded.some((s) => s.surface === 'ios_testflight'));
  assert.ok(!excluded.some((s) => s.surface === 'mac_app'));

  // Real Mac app delivery/build/install/signing/notarization/placement/.app requirements MUST trigger mac_app.
  const realMacAppCases = [
    'Hortensia｜変更をiPhone TestFlight最優先でMac miniへ配信・導入版照合する',
    'Campanula｜検証のうえMac mini・MacBookへ配信・導入照合まで完結させる',
    'Triteleia｜ウィジェット修正をlaa-app-gate preおよびTestFlight・Mac mini配信まで検証する',
    'HortensiaのMac版を配信して導入版を確認する',
    'Mac版Hortensiaをビルドして配信する',
    'Mac版アプリ配信・ビルド・導入照合まで完遂する',
    'Mac Catalyst版配信（scripts/laa/mac-release.sh）とlaa-app-gate postを通す',
    'Gazania｜iPhone・Mac全面デザイン改修と両Mac配信',
    'Astrantia｜Developer ID署名済み0.15.31 .app再パッケージとMac mini反映',
    'Gazania｜Gazania.dmg公証（2f11c44b）の完了確認とstaple',
    'laa-mac-place --apply で /Applications/LAA.app を配置して verify_mac_release.py を通す',
    'Mac mini の /Applications/LAA.app を最新版へ差し替える',
    'iPhone TestFlightとMac miniにも配信して導入版を照合する',
    'Deliver Hortensia build to TestFlight, Mac mini and MacBook',
  ];
  for (const text of realMacAppCases) {
    const surfaces = extractRequestedSurfaces([text]);
    assert.ok(surfaces.some((s) => s.surface === 'mac_app'), `expected mac_app for real Mac app case: ${text} -> ${JSON.stringify(surfaces)}`);
  }

  // Real Mac app delivery requirement MUST still reject code/test-only proof with surface_truth_mac_unverified, and pass with signed/notarized Mac readback.
  const macReq = 'Campanula｜修正をMac mini・MacBookへ配信・導入照合まで完結させる';
  const unverified = evaluateSurfaceTruth({
    originalTexts: [macReq],
    evidenceTexts: ['unit test passed and pushed to master'],
  });
  assert.equal(unverified.ok, false);
  assert.equal(unverified.failures[0].code, 'surface_truth_mac_unverified');

  const verified = evaluateSurfaceTruth({
    originalTexts: [macReq],
    evidenceTexts: ['Developer ID署名・公証済み LAA Voice.app を laa-mac-place で Mac mini へ配置し verify_mac_release.py と laa-app-gate post を通過'],
  });
  assert.equal(verified.ok, true);
});

test('Mac delivery exclusions apply only to the excluded phrase, not other delivery requests', () => {
  for (const text of [
    'Mac配信は対象外。',
    '実アプリ配信・TestFlightアップロード・Mac配信は対象外。',
    'Mac版の配信は不要。',
    'Mac miniへの配信を除く。',
  ]) {
    const result = evaluateSurfaceTruth({ originalTexts: [text], evidenceTexts: ['unit tests passed'] });
    assert.deepEqual(result.required, [], text);
    assert.equal(result.ok, true, text);
  }
  const iosOnly = extractRequestedSurfaces(['Mac配信は対象外。iPhone TestFlightへ配信する。']);
  assert.deepEqual(iosOnly.map((s) => s.surface), ['ios_testflight']);

  for (const text of [
    'Mac配信は対象外だが、Mac miniへ配信する。',
    'Mac版を配信する。別アプリのMac配信は対象外。',
    'Macは不要、ただしMac miniへ配信する。',
    'Mac配信は対象外ではない。',
    'Mac配信は対象外にしない。',
  ]) {
    const result = evaluateSurfaceTruth({ originalTexts: [text], evidenceTexts: ['unit tests passed'] });
    assert.equal(result.ok, false, text);
    assert.ok(result.failures.some((f) => f.code === 'surface_truth_mac_unverified'), text);
  }
});

test('Surface-Truth meta-specification sentences about surface-truth.mjs regexes/tests do not self-deadlock while mixed delivery requests stay enforced', () => {
  // Exact req_c790353428f4 Bridge meta-requirement must NOT self-trigger mac_app.
  const bridgeMetaReq = {
    title: 'Bridge｜surface-truth.mjs の MAC_APP_RE による bare Mac mini 誤判定修正',
    details: 'Session 01a2741b-3b71-8d6a-88f6-c264b79e4ccb（req_4e9eae2bedf6）の独立検収で確定した Bridge 不具合の修正。/Users/laa/dev/hermes-conduit/bridge/src/flow/surface-truth.mjs:54 の MAC_APP_RE が単体の「Mac mini」記述（例：Mac miniで取得・実測）に一致し、非アプリ要件（hq Python/MLXベンチマーク・CLI・プローブ等）へ surface: mac_app を誤付与して surface_truth_mac_unverified で誤ブロックする。修正内容：(1) MAC_APP_RE を .app・Mac版アプリ配信/ビルド/導入/署名/公証/laa-mac-place 等と結び付く表現に厳格化し、ハードウェア実行先としての bare Mac mini 記述では mac_app を要求しないようにする（一方で Hortensia/Campanula/Triteleia 等の実際の Mac アプリ配信・導入要件は確実に捕捉維持）。(2) surface-truth の既存テストおよび bare Mac mini 非アプリ要件（誤検知しない）＋ Mac アプリ配信要件（捕捉する）の回帰テストを追加して通過確認し、dev/hermes-conduit の master へ統合・push・Bridge 実適用を確認する。',
  };
  assert.deepEqual(extractRequestedSurfaces([bridgeMetaReq.title, bridgeMetaReq.details]), []);
  const bridgeMetaEval = evaluateSurfaceTruth({
    requirement: bridgeMetaReq,
    evidenceTexts: ['surface-truth-self-improvement.test.mjs 15/15 PASS, npm test PASS, master push, laa-service-reload com.laa.bridge ok, smoke:stability 8/8 PASS'],
  });
  assert.equal(bridgeMetaEval.ok, true);
  assert.deepEqual(bridgeMetaEval.required, []);

  // Other surface-truth.mjs regex/test specs (EN/JP) do not self-trigger.
  assert.deepEqual(extractRequestedSurfaces([
    'Tighten surface-truth.mjs MAC_APP_RE regex false-positive matching on bare Mac mini while preserving .app / notarization / laa-mac-place regression tests.',
  ]), []);
  assert.deepEqual(extractRequestedSurfaces([
    'Bridge｜surface-truth.mjs の HP_SITE_RE と IOS_TESTFLIGHT_RE の誤検知修正。HP本番 や iPhone TestFlight を捕捉維持する回帰テストを追加する。',
  ]), []);

  // Anti-bypass guard: mixed requests that ALSO request real surface delivery MUST keep full enforcement!
  const mixedMultiJp = extractRequestedSurfaces([
    'surface-truth.mjs の MAC_APP_RE を厳格化して回帰テストを追加する。あわせて Hortensia を iPhone TestFlight と Mac mini へ配信する。',
  ]);
  assert.ok(mixedMultiJp.some((s) => s.surface === 'ios_testflight'), `mixed JP multi-sentence must require ios_testflight: ${JSON.stringify(mixedMultiJp)}`);
  assert.ok(mixedMultiJp.some((s) => s.surface === 'mac_app'), `mixed JP multi-sentence must require mac_app: ${JSON.stringify(mixedMultiJp)}`);

  const mixedSingleJp = extractRequestedSurfaces([
    'Surface-Truth の誤判定を修正して、Hortensia を iPhone TestFlight と Mac mini へ配信して',
  ]);
  assert.ok(mixedSingleJp.some((s) => s.surface === 'ios_testflight'), `mixed JP single-sentence must require ios_testflight: ${JSON.stringify(mixedSingleJp)}`);
  assert.ok(mixedSingleJp.some((s) => s.surface === 'mac_app'), `mixed JP single-sentence must require mac_app: ${JSON.stringify(mixedSingleJp)}`);

  const mixedMultiEn = extractRequestedSurfaces([
    'Fix surface-truth.mjs MAC_APP_RE false positive. Deliver Hortensia build to TestFlight, Mac mini and MacBook.',
  ]);
  assert.ok(mixedMultiEn.some((s) => s.surface === 'ios_testflight'));
  assert.ok(mixedMultiEn.some((s) => s.surface === 'mac_app'));

  const mixedSingleEn = extractRequestedSurfaces([
    'Fix surface-truth.mjs MAC_APP_RE false positive and deliver Hortensia build to Mac mini.',
  ]);
  assert.ok(mixedSingleEn.some((s) => s.surface === 'mac_app'), `mixed EN single-sentence must require mac_app: ${JSON.stringify(mixedSingleEn)}`);

  const mixedHp = extractRequestedSurfaces([
    'surface-truth.mjs の HP_SITE_RE の誤判定修正と回帰テスト追加。あわせて HP本番トップのポストカード見本画像を刷新する。',
  ]);
  assert.ok(mixedHp.some((s) => s.surface === 'web_top_route'));
  assert.ok(mixedHp.some((s) => s.surface === 'web_visual_asset'));

  // Exact req_c91ca960858c and req_8db0523db7e5 meta-requirements do not self-deadlock.
  const reqIosMeta = {
    title: 'Bridge｜surface-truth.mjs の IOS_TESTFLIGHT_RE がファイル名 ios-use-*.json 等で誤判定する不具合の修正',
    details: 'Session 01a27e0a-7908-8892-885e-b3cb29f9b47a（req_120ec02df2ad）の独立検収で確定した Bridge surface-truth.mjs の誤判定修正（6回連続 surface_truth_rejected_to_rework）。/Users/laa/dev/hermes-conduit/bridge/src/flow/surface-truth.mjs:53 の IOS_TESTFLIGHT_RE に iOS 前後の境界条件（(?<![\\w/-])・(?![\\w/-]) 等）がなく、131-154行の stripFilesystemPaths もスラッシュ無しの単体ファイル名（全角括弧内の ios-use-20261212-antigravity.json）を除去しないため、非対象要件でも surface_truth_ios_unverified が誤付与される。修正内容：(1) surface-truth.mjs の IOS_TESTFLIGHT_RE に語境界・パス境界を追加して英数字・ハイフン・スラッシュ隣接の ios 部分一致を誤検知しないよう厳格化し（独立した iOS・iOS版・配信・優先・最優先・ビルド・iPhone・TestFlight の捕捉は維持）、必要に応じて stripFilesystemPaths でもスラッシュ無しの既知拡張子ファイル名トークンを除外する。(2) surface-truth.mjs の既存テストに加え、ios-use-20261212-antigravity.json や一般英単語内の ios 部分一致で誤検知しないケースと、iOS版・TestFlight・iPhone の正当なケースを捕捉維持する回帰テストを追加する。',
  };
  assert.deepEqual(extractRequestedSurfaces([reqIosMeta.title, reqIosMeta.details]), []);

  const reqHpMeta = {
    title: 'Bridge｜surface-truth.mjs の HP_SITE_RE・HP_ROOT_INTENT_RE によるサブドメイン誤判定修正',
    details: '独立検収（Session 01a27e0a-8cca-815b-849d-8818b537ef1a / req_650a05246f9a）で実物再現した誤判定の修正。surface-truth.mjs の HP_SITE_RE（L49）および HP_ROOT_INTENT_RE（L50）にドメイン前後の境界制約がないため、console.laa-inc.com 等の非HPサブドメインやメールアドレス表記に (?:www\\.)?laa-inc\\.com が誤一致し、ROOT_ROUTE_PROOF_RE（L90）との非対称性により退役・404戻し案件で web_top_route を誤判定する。surface-truth.mjs の HP_SITE_RE・HP_ROOT_INTENT_RE を厳格化して非HPサブドメインやメール表記・後方拡張ドメインを誤判定しないようにし、laa-inc.com・www.laa-inc.com・明示的なHP表現の捕捉は維持する。完了条件：dev/hermes-conduit/bridge/src/flow/surface-truth.mjs を修正し、console.laa-inc.com 等の非HPサブドメイン文面と user@laa-inc.com で extractRequestedSurfaces が web_top_route を要求しないこと、および laa-inc.com・www.laa-inc.com は引き続き捕捉することの回帰テストを surface-truth-self-improvement.test.mjs に追加してテスト合格すること。',
  };
  assert.deepEqual(extractRequestedSurfaces([reqHpMeta.title, reqHpMeta.details]), []);

  // Exact req_66494ca2e744 (project_delivery.py / review_gap / native_delivery_evidence_missing meta-spec)
  // must NOT self-trigger ios_testflight or mac_app.
  const reqProjectDeliveryMeta = {
    title: 'project_delivery.pyのNATIVE判定で読み取り専用の現状確認や他アプリ言及を誤爆しないよう修正',
    details: 'hq/harness/orch/project_delivery.py の review_gap() が、Hortensiaプロジェクト（prj_d82f97da13e4）上の読み取り専用ステータス確認要件 req_de8209380ac6（Session 01a28afc-35e6-8632-8e43-92a13053cbbc / fup_e68f3476a214、完了・検収済み）内の他アプリ言及（Campanula TestFlight未配信の確認・どうなっていますか）に NATIVE 正規表現で誤反応し、native_delivery_evidence_missing で検収アーカイブを3回連続阻害している。検証条件: 1) 配信命令を含まない読み取り専用確認・質問要件や他アプリ（Campanula等）への言及で review_gap() が None を返すよう修正し回帰テストを追加、2) 真の自アプリiOS/TestFlight/Mac配信要件では引き続き native_delivery_evidence_missing を検出、3) python3 -m unittest test_project_delivery 通過と 01a28afc-35e6-8632-8e43-92a13053cbbc の review_gap が None になることを確認。',
  };
  assert.deepEqual(extractRequestedSurfaces([reqProjectDeliveryMeta.title, reqProjectDeliveryMeta.details]), []);
  const projectDeliveryEval = evaluateSurfaceTruth({
    requirement: reqProjectDeliveryMeta,
    evidenceTexts: ['hq d6033a17 committed and pushed; python3 -m unittest test_project_delivery PASS; review_gap(01a28afc-35e6-8632-8e43-92a13053cbbc) == None'],
  });
  assert.equal(projectDeliveryEval.ok, true);
  assert.deepEqual(projectDeliveryEval.required, []);

  // Split-sentence Japanese and English project_delivery.py / review_gap meta-specs also return [].
  assert.deepEqual(extractRequestedSurfaces([
    'project_delivery.py の _requires_native_delivery が Campanula TestFlight の現状確認に誤反応する。真の自アプリ iOS/TestFlight/Mac配信要件では引き続き native_delivery_evidence_missing を検出。python3 -m unittest test_project_delivery の通過を確認する。',
  ]), []);
  assert.deepEqual(extractRequestedSurfaces([
    'Fix project_delivery.py review_gap() false positive on read-only status checks and Campanula TestFlight mentions. Keep native_delivery_evidence_missing detection for genuine self-app iOS/TestFlight/Mac delivery requirements and verify unittest test_project_delivery returns None.',
  ]), []);

  // Anti-bypass: genuine delivery requests, mixed project_delivery + delivery imperatives,
  // and real failure reports mentioning native_delivery_evidence_missing MUST keep full enforcement.
  const mixedProjDeliverySingleJp = extractRequestedSurfaces([
    'project_delivery.py の review_gap() 誤反応を修正して、Hortensia を iPhone TestFlight と Mac mini へ配信して',
  ]);
  assert.ok(mixedProjDeliverySingleJp.some((s) => s.surface === 'ios_testflight'), `mixed JP single-sentence must require ios_testflight: ${JSON.stringify(mixedProjDeliverySingleJp)}`);
  assert.ok(mixedProjDeliverySingleJp.some((s) => s.surface === 'mac_app'), `mixed JP single-sentence must require mac_app: ${JSON.stringify(mixedProjDeliverySingleJp)}`);

  const mixedProjDeliveryMultiJp = extractRequestedSurfaces([
    'project_delivery.py の review_gap() の誤爆を修正して回帰テストを追加する。あわせて Hortensia を iPhone TestFlight と Mac mini へ配信する。',
  ]);
  assert.ok(mixedProjDeliveryMultiJp.some((s) => s.surface === 'ios_testflight'));
  assert.ok(mixedProjDeliveryMultiJp.some((s) => s.surface === 'mac_app'));

  const mixedProjDeliveryEn = extractRequestedSurfaces([
    'Fix project_delivery.py review_gap() false positive and deliver Hortensia build to TestFlight and Mac mini.',
  ]);
  assert.ok(mixedProjDeliveryEn.some((s) => s.surface === 'ios_testflight'), `mixed EN single-sentence must require ios_testflight: ${JSON.stringify(mixedProjDeliveryEn)}`);
  assert.ok(mixedProjDeliveryEn.some((s) => s.surface === 'mac_app'), `mixed EN single-sentence must require mac_app: ${JSON.stringify(mixedProjDeliveryEn)}`);

  const realFailureMention = extractRequestedSurfaces([
    'Hortensia のリリースが native_delivery_evidence_missing で停止しているため、iPhone TestFlight と Mac版の配信証跡を確認して完了する',
  ]);
  assert.ok(realFailureMention.some((s) => s.surface === 'ios_testflight'), `real failure report must keep ios_testflight: ${JSON.stringify(realFailureMention)}`);
  assert.ok(realFailureMention.some((s) => s.surface === 'mac_app'), `real failure report must keep mac_app: ${JSON.stringify(realFailureMention)}`);

  const genuineSelfApp = extractRequestedSurfaces([
    'Hortensia｜自アプリ iOS・TestFlight・Mac配信要件を完了して導入版照合する',
  ]);
  assert.ok(genuineSelfApp.some((s) => s.surface === 'ios_testflight'));
  assert.ok(genuineSelfApp.some((s) => s.surface === 'mac_app'));
});

test('IOS_TESTFLIGHT_RE and stripFilesystemPaths ignore ios substrings in filenames/tokens/English words while enforcing real iOS/iPhone/TestFlight requests (req_c91ca960858c)', () => {
  const nonIosCases = [
    'monid実行ゲート証跡JSON（ios-use-20261212-antigravity.json）をdevへ反映する',
    'ios-use-20261212-antigravity.json を確認してアーカイブする',
    '（ios-use-20261212-antigravity.json）と（ios.json）を配置',
    'app.ios.ts と config.ios の差分を整理する',
    'ios-use スキル定義を点検してドキュメントを更新する',
    'my-ios-runner と dev/ios/config と /ios と ios_testflight の参照を整理する',
    'Compare studios, scenarios, ratios, portfolios, radios, axios, bios, kiosk, and helios telemetry.',
  ];
  for (const text of nonIosCases) {
    const surfaces = extractRequestedSurfaces([text]);
    assert.ok(!surfaces.some((s) => s.surface === 'ios_testflight'), `unexpected ios_testflight for non-iOS case: ${text} -> ${JSON.stringify(surfaces)}`);
  }

  // Real production false-positive case passes evaluateSurfaceTruth with standard git/JSON evidence (no surface_truth_ios_unverified).
  const evClean = evaluateSurfaceTruth({
    originalTexts: ['monid実行ゲート証跡JSON（ios-use-20261212-antigravity.json）をdevへ反映する'],
    evidenceTexts: ['証跡JSON反映済み・npm test PASS・master push 済み'],
  });
  assert.equal(evClean.ok, true, `slashless ios filename must not fail Surface-Truth: ${JSON.stringify(evClean)}`);
  assert.deepEqual(evClean.required, []);

  // Legitimate iOS / iPhone / TestFlight directives MUST still trigger ios_testflight.
  const realIosCases = [
    'Hortensia を iOS 向けにビルドして配信する',
    'Build and ship the app for iOS.',
    'iOS版の表示崩れを修正する',
    'iOS配信を完了して導入版を照合する',
    'iOS優先で修正を反映する',
    'iOS最優先でビルドを進める',
    'iOSビルド（261216）を作成する',
    'iOS版261216を確認する',
    '（iOS版）のレイアウトを調整する',
    'Gazania｜iOS・PCチャートUI刷新',
    '未完iOS案件のビルドを通す',
    'iPhone版の通知バグを修正する',
    'iPhone最優先で配信して',
    'iPhone実機で導入版を確認する',
    'TestFlightへアップロードして確認する',
    'テストフライト配信を完了する',
  ];
  for (const text of realIosCases) {
    const surfaces = extractRequestedSurfaces([text]);
    assert.ok(surfaces.some((s) => s.surface === 'ios_testflight'), `expected ios_testflight for real iOS case: ${text} -> ${JSON.stringify(surfaces)}`);
  }

  // Real iOS requirement still rejects code-only proof with surface_truth_ios_unverified and passes with TestFlight readback.
  const iosUnverified = evaluateSurfaceTruth({
    originalTexts: ['iOS版の通知設定バグを修正する'],
    evidenceTexts: ['unit test passed and pushed to master'],
  });
  assert.equal(iosUnverified.ok, false);
  assert.equal(iosUnverified.failures[0].code, 'surface_truth_ios_unverified');

  const iosVerified = evaluateSurfaceTruth({
    originalTexts: ['iOS版の通知設定バグを修正する'],
    evidenceTexts: ['iPhone TestFlight build 2612161409 を testflight.sh で配信し、ASC VALID を laa-app-gate post で確認済み'],
  });
  assert.equal(iosVerified.ok, true);
});

test('HP_SITE_RE and HP_ROOT_INTENT_RE reject non-HP subdomains, emails, and extended domains while keeping laa-inc.com / www.laa-inc.com / HP enforcement (req_8db0523db7e5)', () => {
  // Exact production false positive (req_650a05246f9a) + subdomains, emails, extended domains, slashless hp filenames.
  const nonHpCases = [
    'Alstroemeria｜console.laa-inc.com実配信と台帳・public-site記述の不整合解消\n1) hq/tools/inventory.yaml・hq/tools/INVENTORY.md・dev/inventory/public-site/cloudflare.config.ts は https://console.laa-inc.com/ を2026-11-27にWorker版 9f0a3852 で公開停止（全URL 404・domains: []）と記載しているが、実測では curl -sI https://console.laa-inc.com/ が HTTP/2 200 を返している。',
    'console.laa-inc.com の404戻しと台帳整合を完了する',
    'https://console.laa-inc.com/ のステータスを404へ戻す',
    'https://api.laa-inc.com/v1/health の応答ヘッダを確認する',
    'staging.laa-inc.com/ のDNSレコードを整理する',
    'https://sub.www.laa-inc.com/ の証明書を更新する',
    'user@laa-inc.com 宛の転送設定を確認する',
    'floralia@laa-inc.com と mailto:user@laa-inc.com と admin@www.laa-inc.com のエイリアスを確認する',
    'my-laa-inc.com と fakelaa-inc.com のドメイン監視設定を確認する',
    'laa-inc.com.jp と www.laa-inc.com.example.org と laa-inc.company を除外リストへ追加する',
    'laa-inc.com-staging と laa-inc.com_old と laa-inc.com.staging.workers.dev の設定を整理する',
    '（hp.json）と（hp-config.yaml）のフォーマットを確認する',
  ];
  for (const text of nonHpCases) {
    const surfaces = extractRequestedSurfaces([text]);
    assert.ok(!surfaces.some((s) => s.surface === 'web_top_route'), `unexpected web_top_route for non-HP case: ${text} -> ${JSON.stringify(surfaces)}`);
  }

  // Real production console.laa-inc.com retirement requirement passes evaluateSurfaceTruth with CLI/curl/inventory proof.
  const consoleEval = evaluateSurfaceTruth({
    originalTexts: [nonHpCases[0]],
    evidenceTexts: ['curl -sI https://console.laa-inc.com/ が 404、inventory:check と laa-console integrity 通過'],
  });
  assert.equal(consoleEval.ok, true, `console.laa-inc.com retirement must not fail Surface-Truth: ${JSON.stringify(consoleEval)}`);
  assert.deepEqual(consoleEval.required, []);

  // Legitimate laa-inc.com / www.laa-inc.com / explicit HP directives MUST still trigger web_top_route.
  const realHpCases = [
    'laa-inc.com の表示を更新する',
    'https://laa-inc.com/ のトップ文言を修正する',
    'https://laa-inc.com を確認して修正する',
    'Check live layout on laa-inc.com.',
    'www.laa-inc.com のポストカードを刷新する',
    'https://www.laa-inc.com/ を実画面確認する',
    '（https://www.laa-inc.com/）のダークモードを修正する',
    'Verify hero rendering on www.laa-inc.com.',
    'HPを更新して',
    'HP本番のレイアウトを直す',
    'ホームページの表記を更新する',
    '自社サイトの会社概要を更新する',
    '公式サイトのヘッダーを直す',
    'トップページの余白を調整する',
  ];
  for (const text of realHpCases) {
    const surfaces = extractRequestedSurfaces([text]);
    assert.ok(surfaces.some((s) => s.surface === 'web_top_route'), `expected web_top_route for real HP case: ${text} -> ${JSON.stringify(surfaces)}`);
  }

  // Real laa-inc.com request still rejects backend/curl-200-only proof and passes with rendered `/` proof.
  const hpRejected = evaluateSurfaceTruth({
    originalTexts: ['https://www.laa-inc.com/ のファーストビューを更新する'],
    evidenceTexts: ['git push と curl 200 を確認済み'],
  });
  assert.equal(hpRejected.ok, false);
  assert.equal(hpRejected.failures[0].code, 'surface_truth_backend_only');

  const hpAccepted = evaluateSurfaceTruth({
    originalTexts: ['https://www.laa-inc.com/ のファーストビューを更新する'],
    evidenceTexts: ['https://www.laa-inc.com/ の実画面をPC(1440x900)とiPhone(390x844)のスクリーンショットで目視確認済み'],
  });
  assert.equal(hpAccepted.ok, true);
});

test('IOS_TESTFLIGHT_RE ignores hq contract/config/deferred TestFlight clauses while keeping active delivery enforced (req_124d573a77ab)', () => {
  const nonDeliveryCases = [
    'Harness｜Xcode Cloud TestFlight配布契約・Colab定期スイープ・Dots Reddit対応\n(1) Xcode Cloud TestFlight契約不整合: hq/harness/xcode-cloud/xcode-cloud.json（L101/220/305/390/472）と test_xcc.py:133 が buildDistributionAudience=INTERNAL_ONLY のため asc_readback.mjs:71 の契約と衝突（ローカル ios-testflight.sh で Gazania 2612162130 / Triteleia 40 を APP_STORE_ELIGIBLE 配信済）。APP_STORE_ELIGIBLE への整合・テスト更新、および次回 laa-xcc --kind testflight 前の ASC Xcode Cloud Build Number 引上げ。',
    'Harness｜ASC Xcode Cloud Build Number引上げ・hq文書整合・surface-truth修正\n次回 laa-xcc --kind testflight 前に Build Number を単調増加へ更新。アプリ変更ゼロ（changes=same）のまま重複バイナリは上げず、次回実リリース時に f95abe41 後の laa-xcc --kind testflight が通ることを1回確認する。hq/tools/APP-RELEASE.md:71 の旧 INTERNAL_ONLY 記述を更新する。',
    'TestFlightワークフロー設定を APP_STORE_ELIGIBLE へ揃えて laa-xcc workflow apply gazania --kind testflight を実行する',
    'hq/tools/APP-RELEASE.md の TestFlight の仕様・記述を現行へ更新する',
    '次回TestFlight配信前にビルド番号を確認する（TestFlightバイナリは上げない）',
    'Update Xcode Cloud TestFlight distribution contract and workflow config; before the next `laa-xcc --kind testflight` bump build numbers and do NOT upload duplicate TestFlight binaries.',
    'Do not upload duplicate binaries to TestFlight while changes=same.',
    'iOS配信契約を整理し、iOSシミュレーター不使用のポリシーを維持する',
  ];
  for (const text of nonDeliveryCases) {
    const surfaces = extractRequestedSurfaces([text]);
    assert.ok(!surfaces.some((s) => s.surface === 'ios_testflight'), `unexpected ios_testflight for non-delivery case: ${text} -> ${JSON.stringify(surfaces)}`);
  }

  const hqEval = evaluateSurfaceTruth({
    originalTexts: [nonDeliveryCases[0]],
    evidenceTexts: ['hq f95abe41 committed and unittest passed'],
  });
  assert.equal(hqEval.ok, true, `hq contract requirement must not fail Surface-Truth: ${JSON.stringify(hqEval)}`);
  assert.deepEqual(hqEval.required, []);

  // Anti-bypass: active TestFlight delivery or mixed contract + delivery requests stay enforced.
  const activeDeliveryCases = [
    'TestFlightへ配信して',
    'laa-xcc start gazania --kind testflight を実行する',
    'TestFlight配布契約を更新し、HortensiaをiPhone TestFlightへ配信する',
    'Update TestFlight contract and deliver Hortensia build to TestFlight.',
  ];
  for (const text of activeDeliveryCases) {
    const surfaces = extractRequestedSurfaces([text]);
    assert.ok(surfaces.some((s) => s.surface === 'ios_testflight'), `expected ios_testflight for active delivery case: ${text} -> ${JSON.stringify(surfaces)}`);
  }
});

test('Simulator repairs and ASC number preparation before resumption are not iOS deliveries', () => {
  const repair = 'Grok Build Mac VM の iOS 27.2 Simulator (iPhone 16 Pro Max) 向け ExampleUITests 6件修正';
  const prepare = 'Xcode Cloud TestFlight 再開前に Example の ASC Next Build Number を 123 超へ引き上げる';
  const compare = 'Example の TestFlight ビルド番号 123 が ASC Xcode Cloud の Next Build Number (99) を上回っているため、';
  const requirement = {
    title: 'Simulator UITest修正と再開前のビルド番号引上げ',
    details: `${repair}と、${prepare}事前作業。iOS Simulator・iPhone言及が残り、` +
      '「Xcode Cloud TestFlight 再開前に」「Next Build Number を <数値> 超へ引き上げ」を捕捉できない。' +
      '実アプリ配信・TestFlightアップロード・Mac配信は対象外。',
  };
  for (const details of [
    repair, prepare, requirement.details, `${repair}。${compare}${prepare}。`,
    'iPhone 16 Pro SimulatorでUITestsを修正する。',
    'iOS Simulator（iPhone 16）で再検証する。',
  ]) {
    const result = evaluateSurfaceTruth({ requirement: { ...requirement, details } });
    assert.deepEqual(result.required, [], details);
    assert.equal(result.ok, true, details);
  }
  for (const details of [
    'iOS版を配信する。', 'TestFlightを再開する。', 'TestFlightへアップロードする。',
    `${repair}後、iPhoneへ配信する。`, `iPhoneへ配信し、${repair}。`,
    'iOS Simulator（その後TestFlightへ配信する）で確認する。',
    `${prepare}。続いてTestFlightへ配信する。`, `${prepare}と同時に配信する。`,
    `${prepare}。そのまま配信を実施する。`, `${prepare}。その後テスターへ配信を開始する。`,
    `${requirement.details}iOS版を配信する。`, `${requirement.details}laa-xcc start example --kind testflight`,
  ]) {
    const result = evaluateSurfaceTruth({ requirement: { ...requirement, details }, evidenceTexts: ['unit tests passed'] });
    assert.deepEqual(result.required.map((s) => s.surface), ['ios_testflight'], details);
    assert.equal(result.failures[0]?.code, 'surface_truth_ios_unverified', details);
  }
  const macOnly = extractRequestedSurfaces([`${repair}。${prepare}。Mac版を配信する。`]);
  assert.deepEqual(macOnly.map((s) => s.surface), ['mac_app']);
});

test('TestFlight number and history checks do not require a delivery receipt', () => {
  for (const text of [
    'TestFlight番号の照合。ビルド起動は禁止',
    '最新TestFlight番号超過と作業起因のビルド・配信がないことを履歴で確認する',
    'iPhone TestFlightの最新ビルド番号をASCで照合する。新規ビルドは禁止。',
    'TestFlightの配信履歴を読み取り専用で確認する',
    'TestFlight番号と新たに配信していないことを履歴で確認する',
    'TestFlightの配信状況を確認してください（ビルドや配信はしない）',
    'TestFlightの現在のバージョン・ビルド番号を確認してほしい',
    'TestFlightの配信済みビルド番号をASCと照合する（読取専用）',
    'Verify the latest TestFlight build number from history. Do not start a build.',
    'Read-only check of the latest TestFlight build number without uploading',
  ]) {
    assert.deepEqual(extractRequestedSurfaces([text]), [], text);
    assert.equal(evaluateSurfaceTruth({ originalTexts: [text] }).ok, true, text);
  }
  const macOnly = extractRequestedSurfaces(['TestFlight番号を確認してからMac版を配信して']);
  assert.deepEqual(macOnly.map((s) => s.surface), ['mac_app']);
});

test('TestFlight delivery still requires proof alone or alongside a read-only check', () => {
  for (const originalTexts of [
    ['TestFlightへ配信して'],
    ['TestFlight番号を上げて配信してから確認する'],
    ['TestFlight番号を照合後に配信して'],
    ['TestFlight番号を照合し、新しいビルドを配信して'],
    ['TestFlightの配信状況を確認し、新ビルドをアップロードしてください'],
    ['TestFlightの現在のバージョン・ビルド番号を確認し、更新版をリリースしてください'],
    ['TestFlight番号の照合。既存ビルドを配信して'],
    ['Check the TestFlight build number and upload the new build.'],
    ['Read-only check of the latest TestFlight build number, then ship a new build.'],
    ['TestFlight番号を照合し、HortensiaをTestFlightへ配信して'],
    ['TestFlightへアップロードして。TestFlightのビルド履歴を確認する'],
    ['TestFlight番号の照合。ビルド起動は禁止', '既存ビルドをTestFlightに配信する'],
    ['Check the TestFlight build number and upload the new build to TestFlight.'],
  ]) {
    assert.deepEqual(extractRequestedSurfaces(originalTexts).map((s) => s.surface), ['ios_testflight'], originalTexts.join('\n'));
    const verdict = evaluateSurfaceTruth({ originalTexts, evidenceTexts: ['unit tests passed'] });
    assert.equal(verdict.failures[0]?.code, 'surface_truth_ios_unverified', originalTexts.join('\n'));
  }
});

test('evaluateSurfaceTruth rawEvidence reads top-level verdict.evidence and verdict.checkedItems while ignoring failed/unmet items (req_124d573a77ab)', () => {
  const iosReq = ['Hortensia を iPhone TestFlight へ配信して'];

  // Top-level verdict.evidence satisfies ios_testflight when carrying concrete ASC/TestFlight proof.
  const viaTopEvidence = evaluateSurfaceTruth({
    originalTexts: iosReq,
    verdict: {
      note: '検証完了',
      evidence: 'ASC readback: build 2612161409 VALID / IN_BETA_TESTING',
    },
  });
  assert.equal(viaTopEvidence.ok, true, `expected top-level verdict.evidence to pass: ${JSON.stringify(viaTopEvidence)}`);

  // Top-level verdict.checkedItems (string & passed object) satisfies ios_testflight.
  const viaCheckedStr = evaluateSurfaceTruth({
    originalTexts: iosReq,
    verdict: {
      note: '検証完了',
      checkedItems: ['TestFlight build 2612161409 IN_BETA_TESTING confirmed'],
    },
  });
  assert.equal(viaCheckedStr.ok, true);

  const viaCheckedObj = evaluateSurfaceTruth({
    originalTexts: iosReq,
    verdict: {
      note: '検証完了',
      checkedItems: [{ item: 'ASC build 2612161409 VALID', status: 'passed' }],
    },
  });
  assert.equal(viaCheckedObj.ok, true);

  // Failed/unmet checkedItems entries MUST NOT satisfy Surface-Truth.
  const viaFailedObj = evaluateSurfaceTruth({
    originalTexts: iosReq,
    verdict: {
      note: '確認中',
      checkedItems: [
        { item: 'ASC build 2612161409 VALID', status: 'failed' },
        { item: 'TestFlight IN_BETA_TESTING', status: 'unmet' },
      ],
    },
  });
  assert.equal(viaFailedObj.ok, false);
  assert.equal(viaFailedObj.failures[0].code, 'surface_truth_ios_unverified');

  // Backend-only top-level verdict.evidence still fails both iOS and HP root gates.
  const iosBackendOnly = evaluateSurfaceTruth({
    originalTexts: iosReq,
    verdict: {
      note: 'テスト完了',
      evidence: 'unit test passed and pushed to master',
    },
  });
  assert.equal(iosBackendOnly.ok, false);
  assert.equal(iosBackendOnly.failures[0].code, 'surface_truth_ios_unverified');

  const hpBackendOnly = evaluateSurfaceTruth({
    originalTexts: ['https://www.laa-inc.com/ のトップを更新する'],
    verdict: {
      note: '確認済み',
      evidence: 'git push と curl 200 を確認済み',
    },
  });
  assert.equal(hpBackendOnly.ok, false);
  assert.equal(hpBackendOnly.failures[0].code, 'surface_truth_backend_only');
});

test('Drive-only prototype requests (Astrantia S122) do not trigger live HP/iOS/Mac deployment gates unless deploy imperative is present', () => {
  const s122Title = 'Colab・AI Ultra 2垢(Flow等)・Muse Video2・Maps MCPフル活用によるAstrantia強化（Shannon基準3D社員+モーション・会社アイコン/ヘッダー・HP 3D・iOS 3Dエフェクト試作のDrive格納）';
  const s122Details = [
    '他にもHPの3D強化とかも色々あるやろ',
    'というか後IOSアプリの細かいデザインで3D含めたエフェクト・素材とかも作らんと。',
    '一々判断ボードに投げなくて良いから、Driveに各試作(3D、動画、画像、資料etc…)をあとで教えて',
  ].join('\n');

  assert.deepEqual(extractRequestedSurfaces([s122Title]), []);
  assert.deepEqual(extractRequestedSurfaces([s122Details]), []);
  assert.deepEqual(extractRequestedSurfaces([s122Title, s122Details]), []);
  assert.deepEqual(extractRequestedSurfaces(['Drive-only prototypes for HP 3D hero and iOS animations; save prototypes to Drive.']), []);
  assert.deepEqual(extractRequestedSurfaces(['MacアプリのUIプロトタイプをDrive保存する']), []);

  const s122Eval = evaluateSurfaceTruth({
    originalTexts: [s122Title, s122Details],
    evidenceTexts: ['Astrantia強化試作154件(SHA256一致)・Drive格納リンク hortensia://drive?account=workspace&id=abc123&kind=file'],
  });
  assert.equal(s122Eval.ok, true, `Drive-only prototype must pass Surface-Truth: ${JSON.stringify(s122Eval)}`);

  // Mixed prototype + explicit live deployment MUST remain enforced.
  const mixedHp = extractRequestedSurfaces(['HP 3D試作のDrive格納と、HP本番(www.laa-inc.com)のトップページを更新して']);
  assert.ok(mixedHp.some((s) => s.surface === 'web_top_route'));
  assert.ok(mixedHp.some((s) => s.surface === 'web_visual_asset'));
  assert.ok(!mixedHp.some((s) => s.surface === 'ios_testflight'));

  const mixedIos = extractRequestedSurfaces(['iOS 3Dエフェクト試作のDrive格納に加えて、HortensiaをTestFlightへ配信して']);
  assert.ok(mixedIos.some((s) => s.surface === 'ios_testflight'));

  // Reference-only video mentions ("YouTubeの動画", "Gazania PR動画") do not demand MP4 deliverable.
  assert.deepEqual(extractRequestedSurfaces(['YouTubeの動画のUI参考をもとにレイアウトを整理する']), []);
});

test('pipeline deduplicates identical surface_truth_rejected_to_rework dispatches on standalone sessions', async (t) => {
  const dir = makeTmp(t);
  const clock = Date.parse('2026-12-17T00:00:00.000Z');
  const now = () => clock;
  const iso = () => new Date(clock).toISOString();
  const projectId = 'prj_222222222222';
  const sessionStore = createSessionStore({ file: join(dir, 'sessions.json'), now });
  const decisionStore = createDecisionStore({ dir, now });
  const inbox = createMonetInbox({ dir, now });
  const flows = createFlowStore({ dir, now });
  const projects = createProjectStore({ file: join(dir, 'projects.json'), now });
  projects.mutate((all) => {
    all[projectId] = {
      id: projectId, name: 'HP本番', nameSource: 'owner', version: 1, createdAt: iso(), updatedAt: iso(),
      requirements: [{
        id: 'req_bbbbbbbbbbbb', title: 'HP本番のトップページを更新して', details: 'www.laa-inc.com を更新',
        source: 'owner', status: 'in_progress', order: 0, sessionIds: ['ses_00000000000000bb'],
        acceptance: [{ id: 'a1', text: 'HP本番更新', status: 'open', note: null, checkedAt: null }], updatedAt: iso(),
      }],
    };
  });
  const requirements = {
    get: (pid, rid) => (projects.get(pid)?.requirements ?? []).find((r) => r.id === rid) ?? null,
    list: (pid) => (projects.get(pid)?.requirements ?? []).filter((r) => !r.withdrawnAt),
    forSession: (pid, sid) => (projects.get(pid)?.requirements ?? []).find((r) => (r.sessionIds ?? []).includes(sid)) ?? null,
    update: () => null,
  };
  sessionStore.create({
    record: {
      id: 'ses_00000000000000bb', requestId: 'req-standalone-1', projectId, name: 'HP本番更新',
      profile: 'neon-xhigh', phase: 'awaiting_review', version: 1, favorite: false,
      archivedAt: null, daemonArchivedAt: null, daemonDeletedAt: null, createdAt: iso(), updatedAt: iso(),
    },
  });
  const sent = [];
  const reports = [];
  const pipeline = createFlowPipeline({
    flows, inbox, sessionStore, decisionStore, requirements,
    log: (entry) => reports.push(entry),
    runners: {
      async send(payload) { sent.push(payload); return { ok: true }; },
      async lastReply() { return 'RESULT: blocked\nCHANGED: none\nRESIDUAL: surface_truth_mismatch\nNEEDS_OWNER: none'; },
    },
    now,
    config: () => ({
      maxRunningPackages: 5, maxRework: 2,
      inbox: { leaseMs: 600000, maxAttempts: 3, verifyOrigins: ['hermes-conduit'] },
      verifier: { profile: 'laa-reviewer', route: 'pi-gpt-6.3-astra-high', fallbackRoute: 'neon-xhigh' },
      guards: {
        failureIndex: { enabled: false, maxEntries: 200, maxAgeDays: 30, maxPerPrompt: 3 },
        multiStageVerify: { enabled: false },
        limits: { maxRunningPackages: 5, maxRework: 2, maxWaitMinutes: 60, scope: 'owned-files-only', permissions: 'unchanged' },
      },
    }),
  });
  const ev1 = inbox.offer({
    kind: 'session.returned', key: 'ses_00000000000000bb:ret:1', handler: 'monet',
    projectId, requirementId: 'req_bbbbbbbbbbbb', sessionId: 'ses_00000000000000bb',
    packet: { session: { id: 'ses_00000000000000bb', name: 'HP本番更新' } },
  }).event;
  const first = await pipeline.applyVerdict(ev1.id, { verdict: 'verified', by: 'monet', note: 'git sha と curl 200 のみ確認' });
  assert.equal(first.applied, 'rework');
  assert.equal(sent.length, 1);

  const ev2 = inbox.offer({
    kind: 'session.returned', key: 'ses_00000000000000bb:ret:2', handler: 'monet',
    projectId, requirementId: 'req_bbbbbbbbbbbb', sessionId: 'ses_00000000000000bb',
    packet: { session: { id: 'ses_00000000000000bb', name: 'HP本番更新' } },
  }).event;
  await assert.rejects(
    () => pipeline.applyVerdict(ev2.id, { verdict: 'verified', by: 'monet', note: 'git sha と curl 200 のみ確認' }),
    (err) => err.status === 422 && err.code === 'surface_truth_mismatch' && err.details?.duplicateReworkSuppressed === true && err.details?.priorEventId === ev1.id,
  );
  assert.equal(sent.length, 1, 'identical repeat surface-truth rework must NOT be dispatched again');
  assert.ok(reports.some((r) => r.event === 'surface_truth_rework_deduped'));
});


test('package-scoped Surface-Truth lets a host-only wp2 package verify without sibling iPhone/Mac release proof while the release package still requires it', async (t) => {
  const reqTitle = 'Hortensia｜5タブ追加・社員電話TTS/STT設定とHaru撤去・Dots稼働表示・保留6件完遂';
  const reqDetails = '社員電話の音声実行基盤を修復する。Xcode CloudからiPhone内部TestFlightへ配信し、同一製品コードの署名・公証済みMac版をMac miniに導入する。';
  const ownerText = '電話の設定とTTS/STTを直して、最後にTestFlightとMac版を配信して';
  const hostPackage = {
    id: 'wp2',
    title: '社員電話｜音声実行基盤と通話ツール経路の修復',
    profile: 'pi-gpt-6.3-astra-max',
    effectiveProfile: 'pi-gpt-6.3-astra-max',
    state: 'returned',
    rework: 0,
    sessionId: 'ses_00000000000000aa',
    purpose: 'Hard voice-runtime architecture: make local speech selections effective and distinguish real tool failures.',
    completion: 'Host evidence supports a4–a5; restricted routes stay isolated.',
    scope: 'Only the named HQ speech and phone-tool integration sources and tests; keep model registry untouched.',
    verification: 'Run targeted HQ tests with /opt/homebrew/bin/python3 and isolated runtime fixtures.',
    prompt: 'Own the host side of a4–a5. Diagnose VOICE_RETRY and on_pre_tool_call from evidence.',
    owns: ['/Users/laa/hq/harness/staff_voice_settings.py', '/Users/laa/hq/harness/hermes-laa-context/__init__.py'],
  };
  const releasePackage = {
    id: 'wp8',
    title: 'Hortensia｜6要件検収・統合試験・Xcode CloudとMac配信',
    profile: 'pi-gpt-6.3-astra-max',
    effectiveProfile: 'pi-gpt-6.3-astra-max',
    state: 'blocked',
    after: ['wp2'],
    rework: 0,
    sessionId: 'ses_00000000000000bb',
    purpose: 'Deliver one traceable product revision to both platforms.',
    completion: 'a12 and integrated a1–a10 pass.',
    scope: 'Own integration evidence, release execution and handoff documents.',
    verification: 'Verify Xcode Cloud source SHA, ASC build/version and Mac Developer ID signature, notarization and installed fingerprint.',
    prompt: 'Deliver iPhone internal TestFlight first and the corresponding signed, notarized Mac mini build.',
    owns: ['/Users/laa/hq/logs/release-evidence.md'],
  };
  const h = buildFlowHarness(t, {
    reqTitle, reqDetails, ownerText,
    packageId: 'wp2',
    packages: [hostPackage, releasePackage],
  });

  const verified = await h.pipeline.applyVerdict(h.eventId, {
    verdict: 'verified',
    by: 'reviewer',
    note: 'ホスト側の音声設定・通話経路テスト247件とloopbackを確認',
    acceptance: [{ id: 'a1', status: 'passed', note: 'host tests 247 OK' }],
    stages: {
      stage1: { status: 'passed', evidence: 'unittest passed' },
      stage2: { status: 'passed', evidence: 'hq host tests 247 OK and loopback verified', checkedItems: ['a4', 'a5'] },
      stage3: { status: 'passed', verifierRoute: 'neon-high', deterministicCheck: false },
    },
  });
  assert.equal(verified.applied, 'verified');
  assert.notEqual(verified.rejectedVerified, true);
  assert.equal(verified.reason, undefined);
});

test('Surface-Truth strips compound TestFlight non-delivery exclusions and pre-gate-only iOS build checks while keeping active delivery enforced (req_093f8991cc09)', () => {
  // Negative regression cases: compound exclusions & pre-gate-scoped iOS build checks must NOT trigger ios_testflight.
  const nonDeliveryCases = [
    'TestFlight配信・実機依頼は対象外',
    'TestFlight配信・実機確認は不要',
    'TestFlight配信・実機テスト・署名確認は対象外',
    'TestFlight配信や実機依頼は対象外',
    'TestFlight配信と実機確認は不要',
    'TestFlight配信および実機依頼は除く',
    'TestFlight配信/実機依頼は対象外',
    'TestFlight配信・実機依頼（req_051b9a76075f）は対象外',
    'iPhone TestFlight配信・実機依頼は対象外',
    'iPhone・TestFlight配信・実機依頼は対象外',
    'TestFlightの配信・実機依頼は対象外',
    'TestFlightバイナリ・ビルドは上げない',
    'TestFlight配信・実機依頼も対象外',
    'pre-gateのiOSビルド確認のみ',
    'pre-gate限定のiOSビルド確認（CODE_SIGNING_ALLOWED=NO）',
    'pre-gate（iOSビルド）を通過させる',
    'pre-gate（laa-app-gate pre・iOSビルド・Macテスト）を通す',
    'pre-gate（CODE_SIGNING_ALLOWED=NO）のiOSビルド確認',
    'laa-app-gate pre hortensia --src /Users/laa/work/wt の iOSビルドを確認する',
    'iOSビルド（pre-gateのみ）の検証',
    'iOSビルド確認（pre-gate限定）',
    'iOSビルド（CODE_SIGNING_ALLOWED=NO）の疎通確認',
    'iOSビルドのpre-gate確認',
    'iOSビルドはpre-gateのみ',
    'iOSビルド（pre-gateのみ・TestFlight配信は対象外）',
    'pre-gate-only iOS build check',
    'iOS build check (pre-gate only)',
    'Hortensia｜pre-gate（iOSビルド）のみ実施。TestFlight配信・実機依頼は対象外。',
    'laa-app-gate pre hortensia の generic iOS Release build を確認する。TestFlight配信・実機依頼は対象外。',
    'preゲート限定の「iOSビルド」確認',
    'preゲート限定のiOSビルド確認',
    'pre限定iOSビルド確認',
    '既存ログと対象リビジョン・実行順を照合し、免除や記録の手修正なしに正規手順でiOSビルドを含むpre全項目の合格と判定を確認する。TestFlight配信・実機依頼は対象外。',
    'Bridge｜surface-truth.mjs のpre限定iOSビルド・複合除外語（TestFlight配信・実機依頼は対象外）誤判定修正と回帰試験\nbridge/src/flow/surface-truth.mjs の2箇所で、配信対象外・pre限定の要件（req_fb1161575a95）に対して surface_truth_ios_unverified が誤発火する。(1) 163行目 IOS_TESTFLIGHT_NON_DELIVERY_RE が「TestFlight配信・実機依頼は対象外」のように配信と対象外の間に「・実機依頼」等の複合語が入ると除去できない。(2) 68行目 IOS_TESTFLIGHT_RE がpreゲート限定の「iOSビルド」確認でも無条件に ios_testflight を要求する。修正要件：配信要求（TestFlightへ配信して / laa-xcc start --kind testflight 等）の証明必須を維持したまま、複合除外表現とpreゲート限定のiOSビルド確認だけを判定対象外とし、bridge/test/surface-truth-self-improvement.test.mjs に陽性（配信要求は引き続き拒否）・陰性（除外語・pre限定iOSビルド確認は非誤発火）の回帰試験を追加する。アプリ配信・post（req_051b9a76075f）は対象外。',
  ];
  for (const text of nonDeliveryCases) {
    const surfaces = extractRequestedSurfaces([text]);
    assert.ok(
      !surfaces.some((s) => s.surface === 'ios_testflight'),
      `unexpected ios_testflight for non-delivery/pre-gate case: ${text} -> ${JSON.stringify(surfaces)}`,
    );
    const ev = evaluateSurfaceTruth({
      originalTexts: [text],
      evidenceTexts: ['laa-app-gate pre hortensia exited 0; unit tests passed'],
    });
    assert.equal(ev.ok, true, `expected ok=true for non-delivery/pre-gate case: ${text} -> ${JSON.stringify(ev)}`);
  }

  // Compound exclusion mentioning Mac delivery must still NOT trigger ios_testflight.
  const macCompoundSurfaces = extractRequestedSurfaces(['TestFlight配信・実機テスト・Mac配信は対象外']);
  assert.ok(!macCompoundSurfaces.some((s) => s.surface === 'ios_testflight'));

  // Positive regression cases: real delivery requests (alone or paired with exclusions/pre-gate checks) MUST stay rejected when unverified.
  const activeDeliveryCases = [
    'TestFlightへ配信して',
    'TestFlight配信を行う',
    'laa-xcc start hortensia --kind testflight',
    'TestFlight配信・実機依頼は対象外。TestFlightへ配信して',
    'TestFlight配信・実機依頼は対象外だが、HortensiaをTestFlightへ配信する',
    'TestFlight配信・実機依頼は対象外、ただしlaa-xcc start hortensia --kind testflightを実行する',
    'TestFlightへ配信して、実機依頼は対象外',
    'TestFlight配信を行い、実機依頼は対象外',
    'TestFlight配信は不要、ではなくTestFlightへ配信して',
    'TestFlight配信、別件は実施し、TestFlightへアップロードして、実機依頼は対象外',
    'pre-gateのiOSビルドを通し、TestFlightへ配信して',
    'pre-gate（iOSビルド）の後、laa-xcc start hortensia --kind testflight を実行する',
    'pre-gate後のiOSビルド（261216）を作成する',
    'pre-gateなしのiOSビルドを配信する',
    'iOSビルド（pre-gate通過後にTestFlightへ配信する）',
    'iOSビルド（261216）を作成する',
    'pre-gateのiOSビルド確認とiOS版261216の配信を完了する',
    'iOSビルド（pre-gate）の後、TestFlightへ配信して',
    'preゲート後のiOSビルド（261216）を作成する',
    'preゲートなしのiOSビルドを配信する',
    'pre全項目合格後のiOSビルド（261216）を作成する',
    'iOSビルドを含むpre全項目を通し、TestFlightへ配信して',
    'surface-truth.mjs の回帰テスト（例：テストケース）を追加して、iPhone TestFlightへ配信して',
    'surface-truth.mjsを直し、追加作業（TestFlightへ配信して）を完了する',
  ];
  for (const text of activeDeliveryCases) {
    const surfaces = extractRequestedSurfaces([text]);
    assert.ok(
      surfaces.some((s) => s.surface === 'ios_testflight'),
      `expected ios_testflight for active delivery case: ${text} -> ${JSON.stringify(surfaces)}`,
    );
    const ev = evaluateSurfaceTruth({
      originalTexts: [text],
      evidenceTexts: ['laa-app-gate pre hortensia exited 0; unit tests passed'],
    });
    assert.equal(ev.ok, false, `expected ok=false for unverified active delivery: ${text}`);
    assert.equal(ev.failures[0]?.code, 'surface_truth_ios_unverified', text);
  }
});

test('Surface-Truth excludes iPhone Use / iphone-use / iphoneuse / laa-phone CLI & workflow requests while preserving explicit and mixed iOS delivery (req_2b43ba076080, req_efd18a5cd3c3)', () => {
  // Exact verbatim req_efd18a5cd3c3 requirement fields and session title.
  const reqEfd = {
    id: 'req_efd18a5cd3c3',
    title: 'iPhone Use｜本日昼の携帯回線成功Sessionの経路解析・保存と携帯回線対応デフォルト化',
    details: 'あ、あと今日12：30〜13：30の間に、\niphoneuse使ったSessionを特定して。\nなぜかというと、\nまさかの電話回線でそとにいたのですが、\nIphone Useできてました。\nやり方を保存してIphoneUseのデフォルトとして(電話回線でも使えるように)',
    acceptance: [
      {
        id: 'ac_1',
        text: 'あ、あと今日12：30〜13：30の間に、\niphoneuse使ったSessionを特定して。\nなぜかというと、\nまさかの電話回線でそとにいたのですが、\nIphone Useできてました。\nやり方を保存してIphoneUseのデフォルトとして(電話回線でも使える…',
        status: 'passed',
        note: '12:30-13:30携帯回線Session(01a296cf/pu_4a5fddd5856adcfc)特定・hq/logs保存、WAKE_PATHS/--fast既定化・laa-nav 526cf1d13cdfca4a配備・unittest 85件OKを確認。',
      },
    ],
  };
  assert.deepEqual(extractRequestedSurfaces([reqEfd.title, reqEfd.details, reqEfd.acceptance[0].text]), []);
  assert.deepEqual(extractRequestedSurfaces(['iPhone Use｜携帯回線での成功経路保存と電話回線対応デフォルト化']), []);
  const reqEfdEval = evaluateSurfaceTruth({
    originalTexts: [reqEfd.acceptance[0].text],
    requirement: reqEfd,
    evidenceTexts: [
      'hq/logs/2026-12-21-iphone-use-cellular-default.md records 01a296cf & pu_4a5fddd5856adcfc/pu_52462d6a4a15b4b8; laa-phone -> release 526cf1d13cdfca4a with WAKE_PATHS and --fast default; unittest 85 passed',
    ],
  });
  assert.equal(reqEfdEval.ok, true, `req_efd18a5cd3c3 must not require ios_testflight: ${JSON.stringify(reqEfdEval)}`);
  assert.deepEqual(reqEfdEval.required, []);

  // Casing/spacing/punctuation variants of iPhone Use and laa-phone CLI/workflow-only mentions.
  const cliOnlyCases = [
    'iPhone Useのやり方を保存してデフォルト化する',
    'Iphone Useで電話回線から接続できていたSessionを特定する',
    'iphone use の設定を確認する',
    'IPHONE USE ワークフローを更新する',
    'iPhone  Use\tのデフォルト設定を保存する',
    'iPhone　Use の携帯回線手順を整理する',
    'iphoneuse使ったSessionを特定してやり方を保存',
    'IphoneUseのデフォルトとして保存する',
    'iPhoneUse の手順を更新する',
    'iphone-useのCLI手順を保存する',
    'iPhone-Use スキルを更新してドキュメントに記録する',
    'iPhone_use の設定を確認する',
    '.agents/skills/iphone-use の記述を携帯回線対応に更新する',
    'my-iphone-use と iphone-use-20261221 の参照を整理する',
    'iPhoneユースのデフォルト手順を保存する',
    'laa-phone CLI で携帯回線接続の経路を確認して保存する',
    'laa-phone で iPhone へ接続する手順をデフォルト化する',
    'laa-phone の CLI から iPhone の画面操作手順を保存する',
    'iPhone Use（laa-phone）で携帯回線でも使えるようにする',
    'laa-phone unlock --device iPhone16-ProMax --fast の手順を保存する',
  ];
  for (const text of cliOnlyCases) {
    const surfaces = extractRequestedSurfaces([text]);
    assert.ok(
      !surfaces.some((s) => s.surface === 'ios_testflight'),
      `unexpected ios_testflight for CLI/workflow-only case: ${text} -> ${JSON.stringify(surfaces)}`,
    );
    const ev = evaluateSurfaceTruth({
      originalTexts: [text],
      evidenceTexts: ['hq/logs saved; laa-nav deployed; unittest 85 passed'],
    });
    assert.equal(ev.ok, true, `expected ok=true for CLI/workflow-only case: ${text} -> ${JSON.stringify(ev)}`);
  }

  // Standalone explicit iOS/iPhone app build & TestFlight delivery requests MUST remain enforced.
  const explicitDeliveryCases = [
    'TestFlightへ配信して',
    'HortensiaをiPhone TestFlightへ配信して',
    'iPhone版の通知バグを修正して配信する',
    'iPhone最優先でビルドして配信する',
    'iPhone実機で導入版を確認する',
    'iOSビルド（261221）を作成してTestFlightへアップロードする',
    'laa-xcc start hortensia --kind testflight',
    'iPhone uses TestFlight for internal builds',
    'iPhone user settings crash fix and build',
  ];
  for (const text of explicitDeliveryCases) {
    const surfaces = extractRequestedSurfaces([text]);
    assert.ok(
      surfaces.some((s) => s.surface === 'ios_testflight'),
      `expected ios_testflight for explicit delivery case: ${text} -> ${JSON.stringify(surfaces)}`,
    );
    const ev = evaluateSurfaceTruth({
      originalTexts: [text],
      evidenceTexts: ['hq/logs saved; laa-nav deployed; unittest 85 passed'],
    });
    assert.equal(ev.ok, false, `expected ok=false for unverified explicit delivery: ${text}`);
    assert.equal(ev.failures[0]?.code, 'surface_truth_ios_unverified', text);
  }

  // Mixed CLI + explicit iOS/TestFlight delivery requests MUST keep ios_testflight enforcement.
  const mixedCases = [
    'iPhone Useの手順を保存して、HortensiaをTestFlightへ配信して',
    'iphone-useとlaa-phoneのデフォルトを更新し、iOS版もビルドする',
    'Iphone Useの携帯回線手順を保存。あわせてiPhoneアプリをTestFlightへアップロードする',
    'iPhone Useで画面確認しつつ、iPhone版の修正を配信する',
    'laa-phone CLIでiPhoneを解錠し、HortensiaをTestFlightへ配信する',
    'laa-phoneでiPhoneへ接続する手順を保存する。iPhoneへ新しいビルドも配信する。',
    'iPhone UseアプリをTestFlightへ配信して',
    'iPhone Useの手順を保存して、iPhoneでビルドして配信して',
    'iPhone Useは不要、TestFlightへ配信して',
    'Update iphone-use workflow and ship the Hortensia build to TestFlight.',
    'iPhone Useを使ってiPhoneのTestFlight配信を完了する',
    'laa-phone の接続手順を保存して、iPhoneの修正版をビルドする',
  ];
  for (const text of mixedCases) {
    const surfaces = extractRequestedSurfaces([text]);
    assert.ok(
      surfaces.some((s) => s.surface === 'ios_testflight'),
      `expected ios_testflight for mixed CLI + delivery case: ${text} -> ${JSON.stringify(surfaces)}`,
    );
    const evUnverified = evaluateSurfaceTruth({
      originalTexts: [text],
      evidenceTexts: ['hq/logs saved; laa-nav deployed; unittest 85 passed'],
    });
    assert.equal(evUnverified.ok, false, `expected ok=false for unverified mixed case: ${text}`);
    assert.equal(evUnverified.failures[0]?.code, 'surface_truth_ios_unverified', text);

    const evVerified = evaluateSurfaceTruth({
      originalTexts: [text],
      evidenceTexts: ['iPhone TestFlight build 2612212030 を testflight.sh で配信し、ASC VALID を laa-app-gate post で確認済み'],
    });
    assert.equal(evVerified.ok, true, `expected ok=true for verified mixed case: ${text} -> ${JSON.stringify(evVerified)}`);
  }

  // Prototype-storage + iPhone Use mention must not trigger live ios_testflight deploy gate.
  assert.deepEqual(
    extractRequestedSurfaces(['iPhone Useの試作手順をDrive格納する']),
    [],
  );
  // Mixed prototype-storage + explicit TestFlight deploy still requires ios_testflight.
  assert.ok(
    extractRequestedSurfaces(['iPhone Useの試作手順をDrive格納し、HortensiaをTestFlightへ配信する'])
      .some((s) => s.surface === 'ios_testflight'),
  );
});

test('Surface-Truth rejects katakana/compound words ending in トップ or ルート while preserving genuine web root-route requests (req_478c6db105e2, req_5ec3662f53c8)', () => {
  // Exact verbatim req_5ec3662f53c8 title, details, note, and saved TestFlight surfaceProof.
  const req5ec = {
    id: 'req_5ec3662f53c8',
    title: 'Hortensia｜Todayの曜日・月見出し・超過件数の多言語化とMac Catalyst回帰検証',
    details: 'TodayのiPhone月表示の固定Sun〜Satと+N、ヘッダー・年表示・デスクトップの月見出し、Paymentsの固定Mon〜Sunをアプリ言語に照らして点検し、未対応箇所を修正する。曜日の開始順を維持し、日英fixtureの表示・省略・読み上げと0/1/複数件を比較する。Mac Catalyst対象でLAAMacCatalystTests.testTodayMonthVoiceOverEventCountsFollowAppLanguageを実行し結果を記録する。iOS試験で代替しない。実行前にXcode Cloud無料枠を再確認し、枠不足時は承認済みのオフロード環境を使い、無承認の課金を行わない。',
    note: '実物確認済（master dab004156・日英PNG8枚・実Mac Catalyst XCTest 3/3・TestFlight 2612211522 VALID・XCC 0分）。デスクトップ表記のsurface-truth誤判定修正待ち。',
    surfaceProof: [
      {
        surface: 'ios_testflight',
        observed: 'Hortensia iPhone版 TestFlight 0.1.15 build 2612211522 (commit dbb84909a864eb613d2f0329f5c00b354f2e328b containing dab004156bd75ea76643d79e4e678c5e57f28135, App Store Connect 0bc4a9d1-c033-43b6-973b-99c06c8d9737 VALID / APP_STORE_ELIGIBLE / IN_BETA_TESTING in LAA Internal)',
        artifact: '/Users/laa/.local/state/laa-app-gate/hortensia/receipts/dbb84909a864eb613d2f0329f5c00b354f2e328b-ios.json',
        device: 'iphone',
        build: '2612211522',
        verifiedBy: 'monet',
      },
    ],
  };
  const req5ecSurfaces = extractRequestedSurfaces([req5ec.title, req5ec.details]);
  assert.ok(
    !req5ecSurfaces.some((s) => s.surface === 'web_top_route'),
    `req_5ec3662f53c8 must not trigger web_top_route: ${JSON.stringify(req5ecSurfaces)}`,
  );
  assert.ok(
    req5ecSurfaces.some((s) => s.surface === 'ios_testflight'),
    `req_5ec3662f53c8 must keep ios_testflight requirement: ${JSON.stringify(req5ecSurfaces)}`,
  );
  const req5ecEval = evaluateSurfaceTruth({
    requirement: req5ec,
    surfaceProof: req5ec.surfaceProof,
  });
  assert.equal(req5ecEval.ok, true, `req_5ec3662f53c8 must pass with saved TestFlight proof: ${JSON.stringify(req5ecEval)}`);
  assert.deepEqual(req5ecEval.failures, []);
  assert.deepEqual(req5ecEval.passed, [{ surface: 'ios_testflight', via: 'structured_proof' }]);

  // Compound words ending in トップ / ルート and non-root path prefixes MUST NOT trigger web_top_route.
  const negativeCases = [
    'デスクトップの月見出しを多言語化する',
    'デスクトップ画面のレイアウトを調整する',
    'デスクトップに通知バナーを表示する',
    'デスクトップへウィンドウを戻す',
    'デスクトップ本体の設定を見直す',
    'デスクトップページの表示を切り替える',
    'ラップトップ',
    'ラップトップのバッテリー表示を修正する',
    'ラップトップ画面の余白を整える',
    'カウンタートップの見た目を調整する',
    'ｶｳﾝﾀｰトップの余白を確認する',
    'ﾍﾞﾝﾁトップ画面を検証する',
    'ノンストップに同期処理を実行する',
    'ページトップへ戻るボタンを直す',
    'desktop-トップの余白を修正する',
    'desk_トップ画面を直す',
    'サブルート / の応答を確認する',
    'ルート /design のレイアウトを確認する',
    'dev/HP本番の台帳を確認する',
    'myHPトップの配色を確認する',
    'dev/HPトップのレイアウトを直す',
  ];
  for (const text of negativeCases) {
    const surfaces = extractRequestedSurfaces([text]);
    assert.ok(
      !surfaces.some((s) => s.surface === 'web_top_route'),
      `unexpected web_top_route for compound/non-root case: ${text} -> ${JSON.stringify(surfaces)}`,
    );
  }
  assert.ok(
    extractRequestedSurfaces(['ルート /design のレイアウトを確認する'])
      .some((s) => s.surface === 'web_explicit_route' && s.expectedRoute === '/design'),
  );

  // Genuine web root / top-page expressions MUST still require web_top_route.
  const positiveCases = [
    'トップページを更新して',
    'トップ画面の余白を直す',
    'トップに表示する文言を修正する',
    'トップへ戻る導線を直す',
    'トップの見出しを修正する',
    'トップ本体を差し替える',
    'HP・トップ画面を更新して',
    'HP/トップページの見た目を直して',
    'HPトップに3Dアートを追加する',
    'HP本番のレイアウトを直す',
    'HP本番トップの文言を更新する',
    'ホームページを更新する',
    'ルート / を確認する',
    'ルート/の表示を実画面確認する',
    'laa-inc.com/ を実画面確認する',
    'https://www.laa-inc.com/ を確認する',
    'デスクトップの月見出しを修正し、トップ画面の文言も更新する',
  ];
  for (const text of positiveCases) {
    const surfaces = extractRequestedSurfaces([text]);
    assert.ok(
      surfaces.some((s) => s.surface === 'web_top_route'),
      `expected web_top_route for web root case: ${text} -> ${JSON.stringify(surfaces)}`,
    );
    const ev = evaluateSurfaceTruth({
      originalTexts: [text],
      evidenceTexts: ['git commit abc123 pushed; unit tests passed'],
    });
    assert.equal(ev.ok, false, `expected ok=false for unverified web root case: ${text}`);
    assert.ok(
      ev.failures.some((f) => f.surface === 'web_top_route'),
      `expected web_top_route failure for unverified web root case: ${text} -> ${JSON.stringify(ev)}`,
    );
  }

  // Compound デスクトップページ表示確認 MUST NOT satisfy web_top_route proof either.
  const fakeProofEval = evaluateSurfaceTruth({
    originalTexts: ['トップページを更新して'],
    evidenceTexts: ['デスクトップページ表示確認済み'],
  });
  assert.equal(fakeProofEval.ok, false, `fake compound proof must not satisfy web_top_route: ${JSON.stringify(fakeProofEval)}`);
  assert.equal(fakeProofEval.failures[0]?.code, 'surface_truth_missing_proof');
});

test('Surface-Truth does not self-deadlock on req_2b43ba076080 title/details (negated 誤認しない & meta spec) while preserving genuine and mixed delivery', () => {
  const req2b = {
    id: 'req_2b43ba076080',
    title: 'Bridge検収｜iPhone UseのCLI作業をiOS配信と誤認しない',
    details: 'surface-truth の判定を修正し、iPhone Use／iphone-use のCLI・手順のみの依頼で ios_testflight が発生せず、明示したiOSアプリ配信や混在依頼では配信証跡を要求することを回帰試験で確認する。req_efd18a5cd3c3 を元の依頼文で再判定し、実機操作・不要なビルドなしに検収結果を記録する。',
  };
  assert.deepEqual(extractRequestedSurfaces([req2b.title]), []);
  assert.deepEqual(extractRequestedSurfaces([req2b.details]), []);
  assert.deepEqual(extractRequestedSurfaces([req2b.title, req2b.details]), []);
  const eval2b = evaluateSurfaceTruth({
    originalTexts: [req2b.title],
    requirement: req2b,
    evidenceTexts: ['3c09f0a25 merged to master; 1885/1885 tests pass; laa-service-reload com.laa.bridge ok; smoke:stability 8/8 PASS'],
  });
  assert.equal(eval2b.ok, true, `req_2b43ba076080 must not self-trigger ios_testflight: ${JSON.stringify(eval2b)}`);
  assert.deepEqual(eval2b.required, []);

  // Other negated misclassification variants also return [].
  for (const text of [
    'iPhone UseのCLI作業をiOSアプリ配信と誤認しない',
    'iOS配信と誤認せずCLI手順のみ完了する',
    'TestFlight配信と誤判定しないようにする',
    'iOSビルドと誤検知しない',
    'iPhone版配信と誤検出しない',
  ]) {
    assert.deepEqual(extractRequestedSurfaces([text]), [], text);
  }

  // Genuine and mixed requests remain strictly enforced (no false negatives).
  for (const text of [
    'Bridge検収｜HortensiaをiPhone TestFlightへ配信して',
    'Bridge検収｜HortensiaのiPhone版表示を一致確認する',
    'Bridge検収｜iPhone UseのCLI作業をiOS配信と誤認しない。あわせてHortensiaをTestFlightへ配信して',
    'iOS配信と誤認しない、ただしHortensiaをTestFlightへ配信して',
    'iOS配信と誤認したため、iPhone TestFlightへ配信する',
    'HortensiaのiOS配信を完了し、誤認しないことを確認する',
    'iPhone UseのCLI作業をiOS配信と誤認しない。iOS配信は別途行う',
  ]) {
    assert.ok(
      extractRequestedSurfaces([text]).some((s) => s.surface === 'ios_testflight'),
      `expected ios_testflight for genuine/mixed case: ${text}`,
    );
  }
});

test('Surface-Truth ignores quoted continuous-improvement iPhone session title in schedule/model/quota inquiries while keeping genuine iOS delivery enforced (fup_78100f722cbd)', () => {
  const ownerItem1 = '継続改善｜iPhone版の調査と改善\n\nというかこのSession毎日見るけどなんなん\nOpasのMax使うほどではない気がするんやけど。Google AiUltraの減りが早いのもこれが影響してない？\nまずなんで毎日やってるんかと、\n重要じゃないなら普通にNeon H+DS1214くらいにしとこや';
  const ownerItem2 = '[Replying to your earlier message]\n> 解。毎日出るのは定期実行で自動的に立ち上げているからです。\n\n減らして。\nあと、全体的に(今みたいにAIUltraがない時は)適切はMEにエスカレーションする仕組みにもしといてね';
  const surfaces = extractRequestedSurfaces([
    '継続改善の定期実行をNeon High＋DS1214へ軽量化',
    ownerItem1,
    ownerItem2,
  ]);
  assert.deepEqual(surfaces, [], `schedule/model inquiry must not require ios_testflight: ${JSON.stringify(surfaces)}`);

  const ev = evaluateSurfaceTruth({
    originalTexts: ['継続改善の定期実行をNeon High＋DS1214へ軽量化', ownerItem1, ownerItem2],
    evidenceTexts: ['hq master a56b9186/90b99da0/abef63dd: preset-neon-ds1214 weekly schedule and claudeWork escalation verified'],
  });
  assert.equal(ev.ok, true, `expected ok=true for schedule/model inquiry: ${JSON.stringify(ev)}`);

  // Real continuous-improvement iPhone session or mixed delivery request still requires ios_testflight.
  for (const text of [
    '継続改善｜iPhone版の調査と改善',
    '継続改善｜iPhone版の調査と改善：iPhone版Chatの崩れを直して',
    '継続改善｜iPhone版の調査と改善のSessionはNeon Highにして。あとHortensiaをTestFlightへ配信して',
  ]) {
    assert.ok(
      extractRequestedSurfaces([text]).some((s) => s.surface === 'ios_testflight'),
      `expected ios_testflight for genuine/mixed loop case: ${text}`,
    );
  }
});

test('Surface-Truth treats TestFlight delivery-judgment code fixes and fixture verification as non-delivery while enforcing real and mixed delivery (req_70356535fd19, req_4e7540b042d7)', () => {
  const title = 'Alstroemeria｜TestFlight配信判定を実際のグループ紐付けと内部状態の読戻しに修正';
  const details = 'apple/scripts/ios-testflight-asc.mjs の publish で全ビルド対象でも未紐付けなら対象ビルドのみ1回POSTし、既存リンクにはPOSTしない。409・422を成否の根拠とせず、実際の紐付けと IN_BETA_TESTING の両方を読み戻した場合のみ成功とする。READY単独・未紐付け・競合・タイムアウトを含むfixtureで検証する。実配信や旧ビルド再配信は行わない。';

  // Exact production requirement (title+details, title only, details only) must not demand ios_testflight.
  assert.deepEqual(extractRequestedSurfaces([title, details]), [], 'req_4e7540b042d7 title+details must not require ios_testflight');
  assert.deepEqual(extractRequestedSurfaces([title]), []);
  assert.deepEqual(extractRequestedSurfaces([details]), []);

  const nonDeliveryCases = [
    'TestFlight配信判定を修正する',
    'TestFlight配信の成否判定を修正する',
    'TestFlightの配信判定ロジックを修正する',
    'iOS配信ロジックを修正する',
    'TestFlight配信は行わない',
    'TestFlightへ配信は行わない',
    'TestFlight配信を行わない',
    '実配信や旧ビルド再配信は行わない',
    'TestFlight配信判定を修正する。実配信は行わない。',
  ];
  for (const text of nonDeliveryCases) {
    assert.deepEqual(extractRequestedSurfaces([text]), [], `unexpected surface for non-delivery case: ${text}`);
  }

  const fixed = evaluateSurfaceTruth({
    originalTexts: [title, details],
    evidenceTexts: ['unit tests passed: 409/422 fixtures and IN_BETA_TESTING readback verified; no delivery executed'],
  });
  assert.equal(fixed.ok, true, `fixture/code-fix requirement must not fail Surface-Truth: ${JSON.stringify(fixed)}`);
  assert.deepEqual(fixed.required, []);

  // Negative controls: real TestFlight delivery requests still require ios_testflight.
  for (const text of [
    'TestFlight配信を行う',
    'AlstroemeriaをTestFlightへ配信して',
    'TestFlightへ配信する。旧ビルド再配信は行わない。',
    'TestFlight配信の検証をして',
    'iOSビルド修正して配信確認',
  ]) {
    assert.deepEqual(extractRequestedSurfaces([text]).map((s) => s.surface), ['ios_testflight'], text);
  }

  // Negative controls: mixed logic-fix + real delivery still require ios_testflight.
  const mixedCases = [
    ['TestFlight配信判定を修正して実配信も行う'],
    ['TestFlight配信判定を修正し、そのままビルドして配信して'],
    ['TestFlight配信判定を修正後に配信する'],
    ['配信判定を修正し、TestFlightへ配信して'],
    [title, details, 'TestFlight配信判定を修正して実配信も行う'],
    ['TestFlight配信判定を修正する。実配信は行わない。HortensiaをTestFlightへ配信して'],
    ['実配信は行わない。AlstroemeriaをTestFlightへ配信して'],
  ];
  for (const originalTexts of mixedCases) {
    assert.deepEqual(
      extractRequestedSurfaces(originalTexts).map((s) => s.surface),
      ['ios_testflight'],
      `mixed code-fix + delivery must require ios_testflight: ${originalTexts.join('\n')}`,
    );
    const verdict = evaluateSurfaceTruth({ originalTexts, evidenceTexts: ['unit tests passed'] });
    assert.equal(verdict.ok, false);
    assert.equal(verdict.failures[0]?.code, 'surface_truth_ios_unverified');
  }

  // Logic-fix + unrelated Mac delivery must require only mac_app (not ios_testflight).
  assert.deepEqual(
    extractRequestedSurfaces(['TestFlight配信判定を修正する。実配信は行わない。', 'Mac版を配信して']).map((s) => s.surface),
    ['mac_app'],
  );
});

test('Surface-Truth keeps J31 read-only TestFlight build-number verification non-delivery and preserves mixed delivery enforcement (req_d154a43c9c76, req_83635901fdde)', () => {
  const readOnlyCases = [
    ['J31｜TestFlightビルド番号の読取専用照合', 'TestFlight番号の照合。ビルド起動は禁止'],
    ['TestFlight番号の照合。ビルド起動は禁止'],
    ['最新TestFlight番号超過と作業起因のビルド・配信がないことを履歴で確認する'],
    ['TestFlightの配信済みビルド番号をASCと照合する（読取専用）'],
  ];
  for (const originalTexts of readOnlyCases) {
    assert.deepEqual(extractRequestedSurfaces(originalTexts), [], `read-only J31 check must not require ios_testflight: ${originalTexts.join('\n')}`);
    assert.equal(evaluateSurfaceTruth({ originalTexts }).ok, true);
  }

  const readOnly = evaluateSurfaceTruth({
    originalTexts: readOnlyCases[0],
    evidenceTexts: ['ASC read-only lookup: latest build number compared; no build started'],
  });
  assert.equal(readOnly.ok, true);
  assert.deepEqual(readOnly.required, []);

  // Mixed edge cases: read-only check + separate positive delivery imperative must still require ios_testflight.
  for (const originalTexts of [
    ['TestFlight番号の照合。ビルド起動は禁止', '既存ビルドをTestFlightに配信する'],
    ['TestFlight番号の照合。ビルド起動は禁止', '実配信も行う'],
    ['TestFlight番号を照合後に配信して'],
  ]) {
    assert.deepEqual(extractRequestedSurfaces(originalTexts).map((s) => s.surface), ['ios_testflight'], originalTexts.join('\n'));
  }

  // Read-only check plus unrelated Mac delivery still requires only mac_app.
  assert.deepEqual(
    extractRequestedSurfaces(['TestFlight番号の照合。ビルド起動は禁止', 'Mac版を配信して']).map((s) => s.surface),
    ['mac_app'],
  );
});
