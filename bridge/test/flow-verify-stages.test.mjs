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
import { evaluateVerificationStages, modelFamily, selectVerifierRoute } from '../src/flow/verify-stages.mjs';
import { createProjectStore } from '../src/routes/projects.mjs';
import { projectRequirements } from '../src/routes/project-requirements.mjs';
import { createDecisionStore } from '../src/decisions/store.mjs';
import { createMonetInbox } from '../src/monet/inbox.mjs';
import { runChecks } from '../src/verify/laa-verify.mjs';

const P = 'prj_aaaaaaaaaaaa';
const T0 = Date.parse('2026-12-06T01:00:00.000Z');
const MONET = { kind: 'monet' };
const ROSTER = `roles:
  - id: cto
    name: Ada
    company: { seat: member, work: [implementation], lens: "実現性" }
`;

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

test('pipeline integration: multiStageVerify hands back laa-verify stage1 pass, downgrades missing stage to rework, accepts only when all 3 stages pass', async (t) => {
  const dir = dirFor(t);
  let clock = T0;
  const now = () => clock;
  const iso = () => new Date(clock).toISOString();
  writeFileSync(join(dir, 'roster.yaml'), ROSTER);
  writeFileSync(join(dir, 'override.json'), JSON.stringify({
    retryMs: 0,
    staff: { rosterFile: join(dir, 'roster.yaml') },
    verifier: { profile: 'laa-monet', route: 'neon-high', fallbackRoute: 'opus-medium' },
    guards: { multiStageVerify: { enabled: true } },
  }));
  const config = () => loadFlowConfig({ file: join(dir, 'override.json'), apiOverride: false });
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
  // A small flow starts on Antigravity 3p Opus (seat gate), so the cross-family verifier is Neon High.
  assert.equal(turn1.packet.multiStageVerify.selection.route, 'neon-high');
  assert.ok(turn1.prompt.includes('MULTI-STAGE VERIFICATION'));
  assert.ok(turn1.prompt.includes('元の問い項目1: 出力に件数を含める'));
  assert.ok(turn1.prompt.includes('neon-high'));

  // Attempt verified without Stage 2/3 -> rejected back to Monet (422 verification_stages_missing)
  // WITHOUT sending a bogus rework to the worker session or incrementing pkg.rework!
  await assert.rejects(
    () => pipeline.applyVerdict(turn1.id, {
      verdict: 'verified',
      note: '確認済み',
      acceptance: [{ id: 'a1', status: 'passed' }],
    }, { caller: MONET }),
    (err) => err?.status === 422 && err?.code === 'verification_stages_missing'
      && err.message.includes('stage2_original_question_match')
      && err.message.includes('stage3_independent_lineage'),
  );
  assert.equal(calls.send.length, 0, 'missing verification stages must NOT send rework to the worker');
  assert.equal(flows.get(flow.id).packages[0].rework, 0, 'missing verification stages must NOT increment worker rework');
  assert.notEqual(projectRequirements(projects.get(P))[0].status, 'completed');

  // Monet resubmits the same claimed event with Stage 2 & Stage 3 recorded -> verified accepted!
  const okRes = await pipeline.applyVerdict(turn1.id, {
    verdict: 'verified',
    note: '3段の検証を完了',
    acceptance: [{ id: 'a1', status: 'passed', note: '合格' }],
    stages: {
      stage2: { status: 'passed', checkedItems: ['元の問い項目1: 出力に件数を含める', '元の問い項目2: 既存APIを壊さない'], evidence: '実ファイルと実行結果を確認' },
      stage3: { status: 'passed', verifierRoute: 'neon-high' },
    },
  }, { caller: MONET });
  assert.equal(okRes.applied, 'verified');
  assert.equal(okRes.requirement, 'completed');
  assert.equal(projectRequirements(projects.get(P))[0].status, 'completed');
  assert.equal(flows.get(flow.id).packages[0].state, 'verified');
  assert.equal(flows.get(flow.id).packages[0].verificationStages.stage1.source, 'laa-verify');
  assert.equal(flows.get(flow.id).packages[0].verificationStages.stage3.verifierFamily, 'google');
});
