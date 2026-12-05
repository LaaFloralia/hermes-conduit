import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import {
  addMonthsIso,
  createOwnerGoalService,
  deriveHorizon,
  parseOwnerPlanYaml,
  serializeOwnerPlanYaml,
} from '../src/owner-goals.mjs';
import { goalsCommand } from '../src/cli-goals.mjs';
import { startBridge } from './helpers.mjs';

const SAMPLE_PLAN = `# 期日つきの目標と節目の一覧（テスト用）
schemaVersion: 1
year: 2026
vision:
  year: 2031
  text: テスト用の長期ビジョン
  status: draft
goals:
  - id: g-short-1
    title: 短期テスト目標
    successCriteria: テスト条件を満たしている
    targetDate: 2026-12-31
    status: draft
    note: 補足メモあり
  - id: g-mid-1
    title: 中期テスト目標
    successCriteria: 半年以内に完了
    targetDate: 2027-06-30
    status: adopted
  - id: g-long-1
    title: 長期テスト目標
    successCriteria: 期限未定の長期基盤
    targetDate: null
    status: paused
milestones:
  - id: m-short-a
    goalId: g-short-1
    title: 節目A
    targetDate: 2026-12-20
  - id: m-mid-a
    goalId: g-mid-1
    title: 節目B
    targetDate: null
`;

const SAMPLE_HABITS = `schemaVersion: 1
scheduleLabel: 平日
habits:
  - id: h-linked
    period: 朝
    time: "07:00"
    name: 朝ルーティン
    action: 確認する
    firstStep: 開く
    goalId: g-long-1
    status: adopted
`;

const SAMPLE_SKILLS = `schemaVersion: 2
skills:
  - id: s-linked
    kind: capability
    name: テストスキル
    summary: 説明
    status: draft
    goalId: g-mid-1
    milestoneId: m-mid-a
`;

function makeFixture(t, { planText = SAMPLE_PLAN, habitsText = SAMPLE_HABITS, skillsText = SAMPLE_SKILLS } = {}) {
  const dir = mkdtempSync(join(tmpdir(), 'laa-owner-goals-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const planFile = join(dir, 'plan.yaml');
  const habitsFile = join(dir, 'habits.yaml');
  const skillsFile = join(dir, 'skills.yaml');
  writeFileSync(planFile, planText, 'utf8');
  if (habitsText !== null) writeFileSync(habitsFile, habitsText, 'utf8');
  if (skillsText !== null) writeFileSync(skillsFile, skillsText, 'utf8');
  return { dir, planFile, habitsFile, skillsFile };
}

test('owner-goals: byte-identical round-trip, scalar quoting, and unsupported shape read-only', () => {
  const parsed = parseOwnerPlanYaml(SAMPLE_PLAN);
  assert.equal(parsed.supported, true);
  assert.equal(serializeOwnerPlanYaml(parsed.plan), SAMPLE_PLAN);

  // Quoting tricky strings (numeric, boolean, indicator-leading, colon-space)
  const mutated = structuredClone(parsed.plan);
  mutated.goals.push({
    id: 'g-quote-check',
    title: '2026: true - [確認]',
    successCriteria: 'null',
    targetDate: null,
    status: 'draft',
  });
  const text = serializeOwnerPlanYaml(mutated);
  assert.ok(!text.includes('note: null'));
  const reparsed = parseOwnerPlanYaml(text);
  assert.equal(reparsed.supported, true);
  const added = reparsed.plan.goals.find((g) => g.id === 'g-quote-check');
  assert.equal(added.title, '2026: true - [確認]');
  assert.equal(added.successCriteria, 'null');
  assert.equal(added.targetDate, null);
  assert.equal(added.note, undefined);

  // Unsupported YAML features fall back to unsupported (read-only)
  assert.equal(parseOwnerPlanYaml('schemaVersion: 1\nyear: 2026\nvision: null\ngoals:\n\t- id: bad\nmilestones: []\n').supported, false);
  assert.equal(parseOwnerPlanYaml('schemaVersion: 1\nyear: 2026\nvision: null\ngoals: []\n# mid comment\nmilestones: []\n').supported, false);
  assert.equal(parseOwnerPlanYaml('schemaVersion: 1\nyear: 2026\nvision: null\nextraKey: 1\ngoals: []\nmilestones: []\n').supported, false);
});

test('owner-goals: horizon derivation at 3- and 12-month boundaries with month-end clamping', () => {
  assert.equal(addMonthsIso('2026-11-30', 3), '2027-02-28');
  assert.equal(addMonthsIso('2027-11-30', 3), '2028-02-29'); // leap year
  assert.equal(deriveHorizon('2026-12-01', '2026-12-05'), 'short'); // overdue
  assert.equal(deriveHorizon('2027-03-05', '2026-12-05'), 'short'); // exact +3m
  assert.equal(deriveHorizon('2027-03-06', '2026-12-05'), 'mid');
  assert.equal(deriveHorizon('2027-12-05', '2026-12-05'), 'mid'); // exact +12m
  assert.equal(deriveHorizon('2027-12-06', '2026-12-05'), 'long');
  assert.equal(deriveHorizon(null, '2026-12-05'), 'long');
});

test('owner-goals: CRUD, sidecar horizon/milestones/profitTarget, reference guards, and agent CLI boundaries', async (t) => {
  const { dir, planFile, habitsFile, skillsFile } = makeFixture(t);
  const fixedNow = () => Date.parse('2026-12-05T03:00:00.000Z'); // 2026-12-05 12:00 JST
  const owner = { kind: 'owner', deviceId: 'dev_1', deviceName: 'iPhone' };
  const agent = { kind: 'agent', sessionId: 'ses_1', name: 'Monet' };
  const svc = createOwnerGoalService({
    dir,
    now: fixedNow,
    planFile,
    habitsFile,
    skillsFile,
    getRealizedProfit: () => ({ realizedYen: 128400, realizedState: 'provisional' }),
  });

  const initial = svc.list();
  assert.equal(initial.goals.length, 3);
  assert.equal(initial.goals[0].horizon, 'short');
  assert.equal(initial.goals[1].horizon, 'mid');
  assert.equal(initial.goals[2].horizon, 'long');
  assert.equal(initial.goals[2].links.habits, 1);
  assert.equal(initial.goals[1].links.skills, 1);
  assert.equal(initial.profitTarget.realizedYen, 128400);
  // Plan file remains byte-identical on read
  assert.equal(readFileSync(planFile, 'utf8'), SAMPLE_PLAN);

  // Agent CLI restrictions
  const agentDraft = svc.create({
    body: { id: 'g-agent-draft', title: 'AI提案の草案', successCriteria: '検証が完了する', horizon: 'mid' },
    actor: agent,
  });
  const created = agentDraft.goals.find((g) => g.id === 'g-agent-draft');
  assert.equal(created.status, 'draft');
  assert.equal(created.horizon, 'mid');
  assert.equal(created.horizonSource, 'explicit');

  assert.throws(() => svc.create({ body: { title: '不正採用', successCriteria: '条件', status: 'adopted' }, actor: agent }), /owner_device_required|社長の端末/);
  assert.throws(() => svc.update({ goalId: 'g-agent-draft', body: { status: 'adopted' }, actor: agent }), /社長の端末/);
  assert.throws(() => svc.update({ goalId: 'g-agent-draft', body: { targetDate: '2027-01-01' }, actor: agent }), /社長の端末/);
  assert.throws(() => svc.update({ goalId: 'g-mid-1', body: { title: '改変' }, actor: agent }), /社長の端末/);
  assert.throws(() => svc.remove({ goalId: 'g-agent-draft', actor: agent }), /社長の端末/);
  assert.throws(() => svc.setProfitTarget({ month: '2026-12', body: { targetYen: 300000 }, actor: agent }), /社長の端末/);

  // Secret & URL rejection
  assert.throws(() => svc.create({ body: { title: 'https://evil.example', successCriteria: '条件' }, actor: owner }), /goal_invalid|320文字/);
  assert.throws(() => svc.create({ body: { title: '鍵 sk-1234567890abcdefghij12345', successCriteria: '条件' }, actor: owner }), /goal_invalid|320文字/);

  // Reference protection on delete
  assert.throws(() => svc.remove({ goalId: 'g-long-1', actor: owner }), (err) => err.code === 'goal_in_use');
  assert.throws(() => svc.removeMilestone({ milestoneId: 'm-mid-a', actor: owner }), (err) => err.code === 'milestone_in_use');

  // Owner updates milestone done (sidecar only) & profit target
  const msDone = svc.updateMilestone({ milestoneId: 'm-short-a', body: { done: true }, actor: owner });
  assert.equal(msDone.goals.find((g) => g.id === 'g-short-1').progress.done, 1);

  const ptSet = svc.setProfitTarget({ month: '2026-12', body: { targetYen: 300000, goalId: 'g-short-1' }, actor: owner });
  assert.equal(ptSet.profitTarget.targetYen, 300000);
  assert.equal(ptSet.profitTarget.goalId, 'g-short-1');

  // baseRevision conflict check
  assert.throws(() => svc.update({ goalId: 'g-short-1', body: { title: '競合', baseRevision: '0000000000000000' }, actor: owner }), (err) => err.code === 'plan_conflict');

  // Owner deletes unreferenced goal & cascades own milestones + prunes meta
  const afterDel = svc.remove({ goalId: 'g-short-1', actor: owner });
  assert.equal(afterDel.goals.some((g) => g.id === 'g-short-1'), false);
  assert.equal(afterDel.profitTarget.goalId, null);

  // CLI smoke
  let out = '';
  const rc = await goalsCommand(['list'], { json: true }, { service: svc, write: (s) => { out += s; }, writeErr: () => {} });
  assert.equal(rc, 0);
  assert.equal(JSON.parse(out).ok, true);
});

test('owner-goals: crash between plan write and meta update leaves valid plan', (t) => {
  const { dir, planFile, habitsFile, skillsFile } = makeFixture(t);
  const owner = { kind: 'owner', deviceId: 'dev_1', deviceName: 'iPhone' };
  const svc = createOwnerGoalService({
    dir,
    planFile,
    habitsFile,
    skillsFile,
    onAfterPlanWrite: () => { throw new Error('simulated_crash'); },
  });
  assert.throws(() => svc.create({ body: { id: 'g-crash-test', title: 'クラッシュ耐性', successCriteria: '検証OK', horizon: 'short' }, actor: owner }), /simulated_crash/);
  const parsed = parseOwnerPlanYaml(readFileSync(planFile, 'utf8'));
  assert.equal(parsed.supported, true);
  assert.ok(parsed.plan.goals.some((g) => g.id === 'g-crash-test'));
});

test('owner-goals: HTTP routes enforce scopes, idempotency, and round-trip CRUD', async (t) => {
  const { dir, planFile, habitsFile, skillsFile } = makeFixture(t);
  const bridge = await startBridge({
    ownerGoals: { planFile, habitsFile, skillsFile },
  });
  t.after(() => bridge.close());

  const token = await bridge.token();

  const listRes = await bridge.request('/v1/owner-goals', { token });
  assert.equal(listRes.status, 200);
  assert.equal(listRes.body.data.goals.length, 3);

  const createRes = await bridge.request('/v1/owner-goals', {
    method: 'POST',
    token,
    key: 'goal-create-1',
    body: { title: 'HTTP作成目標', successCriteria: 'HTTP経由で作成', targetDate: '2027-01-20', horizon: 'short' },
  });
  assert.equal(createRes.status, 201);
  const created = createRes.body.data.goals.find((g) => g.title === 'HTTP作成目標');
  assert.ok(created);
  assert.equal(created.status, 'adopted');

  // Idempotent replay returns same result without duplicate
  const replayRes = await bridge.request('/v1/owner-goals', {
    method: 'POST',
    token,
    key: 'goal-create-1',
    body: { title: 'HTTP作成目標', successCriteria: 'HTTP経由で作成', targetDate: '2027-01-20', horizon: 'short' },
  });
  assert.equal(replayRes.status, 201);
  assert.equal(replayRes.body.data.goals.filter((g) => g.title === 'HTTP作成目標').length, 1);

  const ptRes = await bridge.request('/v1/owner-goals/profit-target/2026-12', {
    method: 'PUT',
    token,
    body: { targetYen: 500000, goalId: created.id },
  });
  assert.equal(ptRes.status, 200);
  assert.equal(ptRes.body.data.profitTarget.targetYen, 500000);

  // Insufficient scope refused
  const roToken = await bridge.token(['sessions:read']);
  const forbidden = await bridge.request('/v1/owner-goals', { token: roToken });
  assert.equal(forbidden.status, 403);
});
