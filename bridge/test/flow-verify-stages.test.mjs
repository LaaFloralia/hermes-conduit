import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { loadFlowConfig } from '../src/flow/config.mjs';
import { parseVerdict } from '../src/flow/parse.mjs';
import { createFlowPipeline } from '../src/flow/pipeline.mjs';
import { createFlowRequirements } from '../src/flow/requirements.mjs';
import { createFlowStore } from '../src/flow/store.mjs';
import { candidateHash, evaluateVerificationStages, formatMultiStageGuidance, modelFamily, selectVerifierRoute } from '../src/flow/verify-stages.mjs';
import { createProjectStore } from '../src/routes/projects.mjs';
import { projectRequirements } from '../src/routes/project-requirements.mjs';
import { createDecisionStore } from '../src/decisions/store.mjs';
import { createMonetInbox } from '../src/monet/inbox.mjs';
import { runChecks } from '../src/verify/laa-verify.mjs';

const P = 'prj_aaaaaaaaaaaa';
const T0 = Date.parse('2026-12-06T01:00:00.000Z');
const AFTER_WINDOW = Date.parse('2026-12-27T00:00:00Z');
const MONET = { kind: 'monet' };
const ROSTER = `roles:
  - id: cto
    name: Ada
    company: { seat: member, work: [implementation], lens: "実現性" }
`;

test('candidate proof prefers the full artifact over a branch date, build or abbreviation', () => {
  const sha = 'd33c0e9eadf33b8fd0d3a78286e2d139362a6b43';
  const digest = createHash('sha256').update('fixture').digest('hex');
  assert.equal(candidateHash(`rev-parse laa/topic-20261213=${sha} (contentHash=${digest})`), sha);
  assert.equal(candidateHash(`base abc1234, artifact ${digest}`), digest);
  assert.equal(candidateHash('build 2612131234, tests 7/7'), null);
  assert.equal(candidateHash('branch-20261213: diff abc1234'), 'abc1234');
  assert.equal(candidateHash('release branch-20261213'), null);
});

function dirFor(t) {
  const dir = mkdtempSync(join(tmpdir(), 'flow-verify-stages-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
}

test('modelFamily & selectVerifierRoute: picks different model family from implementing profile and requires deterministic check when neither differs', () => {
  assert.equal(modelFamily('neon-high'), 'google');
  assert.equal(modelFamily('neon-xhigh'), 'google');
  assert.equal(modelFamily('hydrogen-high'), 'google');
  assert.equal(modelFamily('pi-api-neon-high'), 'google');
  assert.equal(modelFamily('opus-medium'), 'anthropic');
  assert.equal(modelFamily('agy-opus-medium'), 'anthropic');
  assert.equal(modelFamily('mythos-high'), 'anthropic');
  assert.equal(modelFamily('sonnet-high'), 'anthropic');
  assert.equal(modelFamily('lab-echo'), 'lab');
  assert.equal(modelFamily('mystery-route'), null);

  const verifierConfig = { profile: 'laa-monet', route: 'neon-high', fallbackRoute: 'opus-medium' };

  // Google implementer -> Anthropic verifier (fallbackRoute).
  const forNeon = selectVerifierRoute({ implementingProfile: 'neon-xhigh', verifierConfig });
  assert.equal(forNeon.route, 'opus-medium');
  assert.equal(forNeon.verifierFamily, 'anthropic');
  assert.equal(forNeon.implementingFamily, 'google');
  assert.equal(forNeon.independent, true);
  assert.equal(forNeon.requiresDeterministicCheck, false);

  // Anthropic implementer (even via agy-opus-medium or mythos-high) -> Google verifier (route).
  for (const claudeSeat of ['opus-medium', 'agy-opus-medium', 'mythos-high', 'sonnet-high']) {
    const sel = selectVerifierRoute({ implementingProfile: claudeSeat, verifierConfig });
    assert.equal(sel.route, 'neon-high', claudeSeat);
    assert.equal(sel.verifierFamily, 'google');
    assert.equal(sel.independent, true);
    assert.equal(sel.requiresDeterministicCheck, false);
  }

  // Neither verifier route differs -> requires deterministic command check.
  const sameOnly = selectVerifierRoute({
    implementingProfile: 'neon-xhigh',
    verifierConfig: { route: 'neon-high', fallbackRoute: 'hydrogen-high' },
  });
  assert.equal(sameOnly.independent, false);
  assert.equal(sameOnly.requiresDeterministicCheck, true);
  assert.equal(sameOnly.reason, 'same_family_requires_deterministic_check');
});

test('parseVerdict remains backwards-compatible and validates optional stages field', () => {
  const legacy = parseVerdict({ verdict: 'verified', note: '実物確認済み', acceptance: [{ id: 'a1', status: 'passed' }] });
  assert.equal(legacy.verdict, 'verified');
  assert.equal(legacy.stages, undefined);

  const staged = parseVerdict({
    verdict: 'verified',
    note: '全3段の検証を確認済み',
    acceptance: [{ id: 'a1', status: 'passed' }],
    stages: {
      stage1: { status: 'passed', evidence: 'npm test exit 0' },
      stage2: { status: 'passed', checkedItems: ['項目1を確認'], evidence: '実ファイル照合' },
      stage3: { status: 'passed', verifierRoute: 'opus-medium', deterministicCheck: false },
    },
  });
  assert.equal(staged.stages.stage3.verifierRoute, 'opus-medium');
  assert.throws(() => parseVerdict({ verdict: 'verified', note: '確認', stages: { stage4: { status: 'passed' } } }), /verdict_stages_invalid/);
  assert.throws(() => parseVerdict({ verdict: 'verified', note: '確認', stages: { stage1: { status: 'bogus' } } }), /verdict_stage1_invalid/);
});

test('evaluateVerificationStages: requires all 3 stages, rejects same-family when independent exists, allows same-family only with deterministic check + note', () => {
  const verifierConfig = { route: 'neon-high', fallbackRoute: 'opus-medium' };
  const pkg = { id: 'wp1', profile: 'neon-xhigh' };

  const fullVerdict = {
    verdict: 'verified',
    note: '全3段の検証で合格',
    stages: {
      stage1: { status: 'passed', evidence: 'node --test 合格' },
      stage2: { status: 'passed', checkedItems: ['要件Aの実物を確認'], evidence: 'git diff と出力を直接確認' },
      stage3: { status: 'passed', verifierRoute: 'opus-medium', deterministicCheck: false },
    },
  };
  assert.equal(evaluateVerificationStages({ verdict: fullVerdict, pkg, verifierConfig }).ok, true);

  // Missing stage 1 -> fails naming stage1_laa_verify.
  const noS1 = evaluateVerificationStages({
    verdict: { ...fullVerdict, stages: { stage2: fullVerdict.stages.stage2, stage3: fullVerdict.stages.stage3 } },
    pkg,
    verifierConfig,
  });
  assert.equal(noS1.ok, false);
  assert.deepEqual(noS1.missing, ['stage1_laa_verify']);

  // Stage 2 based only on summary -> fails naming stage2_original_question_match.
  const summaryS2 = evaluateVerificationStages({
    verdict: {
      ...fullVerdict,
      stages: { ...fullVerdict.stages, stage2: { status: 'passed', basis: 'summary', checkedItems: ['x'], evidence: 'summary said done' } },
    },
    pkg,
    verifierConfig,
  });
  assert.equal(summaryS2.ok, false);
  assert.deepEqual(summaryS2.missing, ['stage2_original_question_match']);

  // Stage 3 using same family (neon-high for neon-xhigh) when opus-medium is available -> rejected!
  const sameFam = evaluateVerificationStages({
    verdict: {
      ...fullVerdict,
      stages: { ...fullVerdict.stages, stage3: { status: 'passed', verifierRoute: 'neon-high' } },
    },
    pkg,
    verifierConfig,
  });
  assert.equal(sameFam.ok, false);
  assert.deepEqual(sameFam.missing, ['stage3_independent_lineage']);
  assert.equal(sameFam.reasons.stage3_independent_lineage, 'verifier_same_family_as_implementer');

  // When neither route differs, same-family requires deterministic command check AND disclosure in note.
  const googleOnly = { route: 'neon-high', fallbackRoute: 'hydrogen-high' };
  const noDet = evaluateVerificationStages({
    verdict: {
      ...fullVerdict,
      note: '確認済み',
      stages: { ...fullVerdict.stages, stage3: { status: 'passed', verifierRoute: 'neon-high', deterministicCheck: false } },
    },
    pkg,
    verifierConfig: googleOnly,
  });
  assert.equal(noDet.ok, false);
  assert.equal(noDet.reasons.stage3_independent_lineage, 'stage3_deterministic_check_required');

  const noNote = evaluateVerificationStages({
    verdict: {
      ...fullVerdict,
      note: '確認済み',
      stages: { ...fullVerdict.stages, stage3: { status: 'passed', verifierRoute: 'neon-high', deterministicCheck: true, command: 'npm test' } },
    },
    pkg,
    verifierConfig: googleOnly,
  });
  assert.equal(noNote.ok, false);
  assert.equal(noNote.reasons.stage3_independent_lineage, 'stage3_deterministic_note_required');

  const detOk = evaluateVerificationStages({
    verdict: {
      ...fullVerdict,
      note: '同系統のため決定論コマンド確認で検証済み',
      stages: { ...fullVerdict.stages, stage3: { status: 'passed', verifierRoute: 'neon-high', deterministicCheck: true, command: 'npm test' } },
    },
    pkg,
    verifierConfig: googleOnly,
  });
  assert.equal(detOk.ok, true);
  assert.equal(detOk.stages.stage3.deterministicFallback, true);
});

test('evaluateStage1 & formatMultiStageGuidance: advisory and check_unrunnable gate packets are non-binding and stage1 is evaluated from verdict.stages.stage1', () => {
  const verifierConfig = { route: 'neon-high', fallbackRoute: 'opus-medium' };
  const pkg = { id: 'wp1', profile: 'neon-xhigh' };
  const selection = selectVerifierRoute({ implementingProfile: pkg.profile, verifierConfig });

  for (const state of ['advisory', 'check_unrunnable']) {
    const gate = {
      state,
      verdict: 'rework',
      passed: ['a1'],
      failed: ['a2'],
      errors: [],
      contentHash: 'abc1234567890def',
      ...(state === 'advisory' ? { pendingPackages: ['wp2'] } : {}),
    };
    const event = { packet: { verification: gate } };

    // Without verdict.stages.stage1 -> fails with stage1_not_passed (NOT laa_verify_failed).
    const missingS1 = evaluateVerificationStages({
      verdict: {
        verdict: 'verified',
        note: '確認済み',
        stages: {
          stage2: { status: 'passed', checkedItems: ['項目1'], evidence: '実物確認' },
          stage3: { status: 'passed', verifierRoute: 'opus-medium' },
        },
      },
      event,
      pkg,
      verifierConfig,
    });
    assert.equal(missingS1.ok, false);
    assert.deepEqual(missingS1.missing, ['stage1_laa_verify']);
    assert.equal(missingS1.reasons.stage1_laa_verify, 'stage1_not_passed');

    // With verdict.stages.stage1 passed + evidence -> ACCEPTED despite non-binding gate rework!
    const passedS1 = evaluateVerificationStages({
      verdict: {
        verdict: 'verified',
        note: '全3段確認済み',
        stages: {
          stage1: { status: 'passed', evidence: 'node --test test/wp1.test.mjs exit 0' },
          stage2: { status: 'passed', checkedItems: ['項目1'], evidence: '実物確認' },
          stage3: { status: 'passed', verifierRoute: 'opus-medium' },
        },
      },
      event,
      pkg,
      verifierConfig,
    });
    assert.equal(passedS1.ok, true);
    assert.equal(passedS1.stages.stage1.source, 'verdict');
    assert.equal(passedS1.stages.stage1.reason, 'stage1_recorded');

    // Guidance tells Monet the gate is non-binding, lists passed/failed/contentHash, and does not say downgrades to rework.
    const guidance = formatMultiStageGuidance({ selection, originalItems: ['項目1'], gate });
    assert.ok(!guidance.includes('downgrades to rework'), 'guidance must not mention downgrade to rework');
    assert.ok(guidance.includes('422 verification_stages_missing'));
    assert.ok(guidance.includes(state));
    assert.ok(guidance.includes('a1') && guidance.includes('a2'));
    assert.ok(guidance.includes('abc1234567890def'));
    assert.match(guidance, /own automated checks/i);
    assert.match(guidance, /stage1/);
  }
});

test('pipeline integration: multiStageVerify hands back laa-verify stage1 pass, rejects missing stages with 422 without worker rework or index record, and accepts resubmission', async (t) => {
  const dir = dirFor(t);
  let clock = T0;
  const now = () => clock;
  const iso = () => new Date(clock).toISOString();
  writeFileSync(join(dir, 'roster.yaml'), ROSTER);
  writeFileSync(join(dir, 'override.json'), JSON.stringify({
    retryMs: 0,
    staff: { rosterFile: join(dir, 'roster.yaml') },
    verifier: { profile: 'laa-monet', route: 'neon-high', fallbackRoute: 'hydrogen-high' },
    guards: { failureIndex: { enabled: true }, multiStageVerify: { enabled: true } },
  }));
  const config = () => loadFlowConfig({ file: join(dir, 'override.json'), apiOverride: false, now: AFTER_WINDOW });
  const projects = createProjectStore({ file: join(dir, 'projects.json'), now });
  projects.mutate((all) => {
    all[P] = { id: P, name: '案件M', nameSource: 'owner', version: 1, createdAt: iso(), updatedAt: iso(), requirements: [] };
  });
  const rows = new Map();
  const sessionStore = { get: (id) => (rows.has(id) ? structuredClone(rows.get(id)) : null), all: () => [...rows.values()].map((r) => structuredClone(r)) };
  const decisionStore = createDecisionStore({ dir, now });
  const inbox = createMonetInbox({ dir, now });
  const flows = createFlowStore({ dir, now });
  const requirements = createFlowRequirements({ projects, now });
  const calls = { send: [] };
  const runners = {
    async runStaff() { return { state: 'done', ms: 1, position: 'go', evidence: '', risk: '', alternative: 'none', ask: 'none', scope: '', acceptance: ['テストが通る'] }; },
    async startSession(input) {
      const id = `ses_${createHash('sha256').update(input.requestId).digest('hex').slice(0, 16)}`;
      rows.set(id, { id, name: input.name, phase: 'running', projectId: input.projectId, profile: input.profile, delegate: { origin: 'laa-bridge', sessionId: `agent-${id}` }, attentionTimestamp: null });
      return { sessionId: id, created: true };
    },
    async lastReply() { return 'RESULT: done\nCHANGED: bridge/src/m.mjs — abc1234\nVERIFIED: true\nRESIDUAL: none\nNEEDS_OWNER: none'; },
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
    flows, inbox, requirements, projects, sessionStore, decisionStore, runners, config, verifyGate, now,
  });

  const { flow } = await pipeline.start({
    projectId: P,
    requestId: 'r-msv-1',
    title: '多段検証の動作を確認する',
    ownerText: '元の問い項目1: 出力に件数を含める\n元の問い項目2: 既存APIを壊さない',
    size: 'S',
    dryStaff: true,
  });
  await pipeline.idle();
  await pipeline.tick();
  await pipeline.idle();
  await pipeline.tick();
  await pipeline.idle();
  const reqId = flows.get(flow.id).requirementIds[0];
  requirements.update(P, reqId, { acceptance: [{ id: 'a1', text: '自動試験が通る', check: 'true', status: 'open' }] }, 'bridge');
  const sessionId = flows.get(flow.id).packages[0].sessionId;

  const fire = async () => {
    clock += 1000;
    const row = rows.get(sessionId);
    Object.assign(row, { phase: 'awaiting_review', attentionTimestamp: iso() });
    pipeline.onTransition({ previous: 'running', current: structuredClone(row) });
    await pipeline.idle();
  };

  // Stage 1 passes via laa-verify -> MUST hand back to Monet (not auto-complete) for Stages 2 & 3!
  await fire();
  assert.notEqual(projectRequirements(projects.get(P))[0].status, 'completed');
  const [turn1] = (await pipeline.claim({ caller: MONET })).events;
  assert.equal(turn1.packet.verification.state, 'stage1_passed');
  // A small flow starts on Hydrogen High (google), and Opus is retired so both verifier routes are Gemini (same-family deterministic check required).
  assert.equal(turn1.packet.multiStageVerify.selection.route, 'neon-high');
  assert.equal(turn1.packet.multiStageVerify.selection.independent, false);
  assert.ok(turn1.prompt.includes('MULTI-STAGE VERIFICATION'));
  assert.ok(!turn1.prompt.includes('downgrades to rework'));
  assert.ok(turn1.prompt.includes('元の問い項目1: 出力に件数を含める'));
  assert.ok(turn1.prompt.includes('stage3.deterministicCheck=true'));

  // Attempt verified without Stage 2/3 -> rejected back to Monet (422 verification_stages_missing)
  // WITHOUT sending a rework to the worker, incrementing pkg.rework, updating requirement, or recording failure index!
  await assert.rejects(
    () => pipeline.applyVerdict(turn1.id, {
      verdict: 'verified',
      note: '確認済み',
      acceptance: [{ id: 'a1', status: 'passed' }],
    }, { caller: MONET }),
    (err) => err?.status === 422
      && err?.code === 'verification_stages_missing'
      && err.message.includes('stage2_original_question_match')
      && err.message.includes('stage3_independent_lineage')
      && err.message.includes('resubmit the same event with stages')
      && err.message.includes('if stage1 is laa_verify_failed choose rework with a concrete followup or needs_owner')
      && Array.isArray(err.details?.missing)
      && err.details.missing.includes('stage2_original_question_match')
      && err.details.missing.includes('stage3_independent_lineage')
      && err.details.reasons?.stage2_original_question_match === 'stage2_not_passed'
      && err.details.reasons?.stage3_independent_lineage === 'stage3_not_passed',
  );
  assert.equal(calls.send.length, 0, 'missing verification stages must NOT send rework to the worker');
  assert.equal(flows.get(flow.id).packages[0].rework, 0, 'missing verification stages must NOT increment worker rework');
  assert.equal(flows.get(flow.id).packages[0].state, 'returned', 'package state must remain untouched');
  assert.equal(inbox.get(turn1.id).state, 'claimed', 'event must stay claimed for resubmission');
  assert.equal(pipeline.failureIndex.list().length, 0, 'missing stages must NOT record anything in failure index');
  assert.notEqual(projectRequirements(projects.get(P))[0].status, 'completed');

  // Monet resubmits the same claimed event with Stage 2 & Stage 3 (same-family deterministic check) recorded -> verified accepted!
  const okRes = await pipeline.applyVerdict(turn1.id, {
    verdict: 'verified',
    note: '3段の検証を完了（同系のため決定論コマンド試験で照合）',
    acceptance: [{ id: 'a1', status: 'passed', note: '合格' }],
    stages: {
      stage2: { status: 'passed', checkedItems: ['元の問い項目1: 出力に件数を含める', '元の問い項目2: 既存APIを壊さない'], evidence: '実ファイルと実行結果を確認' },
      stage3: { status: 'passed', verifierRoute: 'neon-high', deterministicCheck: true, command: 'node --test' },
    },
  }, { caller: MONET });
  assert.equal(okRes.applied, 'verified');
  assert.equal(okRes.requirement, 'completed');
  assert.equal(projectRequirements(projects.get(P))[0].status, 'completed');
  assert.equal(flows.get(flow.id).packages[0].state, 'verified');
  assert.equal(flows.get(flow.id).packages[0].verificationStages.stage1.source, 'laa-verify');
  assert.equal(flows.get(flow.id).packages[0].verificationStages.stage3.verifierFamily, 'google');
});
