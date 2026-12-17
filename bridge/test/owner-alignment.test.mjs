import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import {
  ALIGNMENT_CATEGORIES,
  createOwnerAlignmentService,
  extractBrainDraftPreviews,
} from '../src/owner-alignment.mjs';
import { alignmentCommand } from '../src/cli-alignment.mjs';
import { startBridge } from './helpers.mjs';

const SAMPLE_PLAN_YAML = `schemaVersion: 1
year: 2026
vision:
  year: 2031
  text: テストビジョン
  status: draft
goals:
  - id: g-incorporate
    title: 2026年内：法人化
    successCriteria: 法人の登記が済んでいる
    targetDate: 2026-12-31
    status: draft
    note: 形態と設立日は社長が決める
milestones:
  - id: m-inc-1
    goalId: g-incorporate
    title: 定款の確定
    targetDate: 2026-12-20
`;

const SAMPLE_HABITS_YAML = `schemaVersion: 1
scheduleLabel: 平日
habits:
  - id: h-wake-light
    period: 起床後
    time: "06:30"
    name: 起床・光・水
    action: 同じ時刻に起きて光を浴び、水を飲む
    firstStep: 水を1杯飲む
    goalId: g-incorporate
    status: adopted
`;

const SAMPLE_PLAN_MD = `状態: 草案
最終確認: 2026-12-17

社長のメモ本文（絶対に消してはならない）。

## 確定・同期項目（Monet壁打ち連携）

<!-- alignment:begin -->
_初期状態_
<!-- alignment:end -->

## 社長が書く所

- 【記入】直近の計画
`;

const SAMPLE_GOAL_MD = `状態: 草案
最終確認: 2026-11-11

## 2026年内

- [ ] 法人化
- [ ] ハーネスの完成
`;

const SAMPLE_MIND_MD = `状態: 草案
最終確認: 2026-11-11

## 考え方

1. **結果は急がない。行動は急ぐ。** 焦って取り返そうとせず、今日の一手をやる。
2. **続けることは、意志ではなく仕組み。** 環境設計を先にする。
`;

const SAMPLE_PRINCIPLE_MD = `状態: 草案
最終確認: 2026-11-11

## 価値観の順位

| 順位 | 価値観 | 意味 | 問い |
|---|---|---|---|
| 土台 | 健康と身体 | 睡眠と歩行が判断力の土台 | 今日、身体に投資したか |
| 1 | 規律は仕組みで | 意志に頼らない | 環境で解決できないか |
`;

const SAMPLE_EXPERIENCE_MD = `状態: 草案
最終確認: 2026-11-19

## 年表

| 時期 | 出来事 | 確度 |
|---|---|---|
| 現職（SES） | C#の開発エンジニアとして設計〜指導まで担当 | 本人 |
| 2026年11月 | Mac miniを拠点にAI社員体制を構築 | 本人 |
`;

function makeFixture(t) {
  const dir = mkdtempSync(join(tmpdir(), 'laa-owner-alignment-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const brainRoot = join(dir, 'Brain');
  const personalDir = join(brainRoot, 'Personal');
  mkdirSync(personalDir, { recursive: true });
  writeFileSync(join(personalDir, '計画.md'), SAMPLE_PLAN_MD, 'utf8');
  writeFileSync(join(personalDir, '目標.md'), SAMPLE_GOAL_MD, 'utf8');
  writeFileSync(join(personalDir, 'マインドセット.md'), SAMPLE_MIND_MD, 'utf8');
  writeFileSync(join(personalDir, '原則.md'), SAMPLE_PRINCIPLE_MD, 'utf8');
  writeFileSync(join(personalDir, '経歴.md'), SAMPLE_EXPERIENCE_MD, 'utf8');
  writeFileSync(join(personalDir, '習慣.md'), '状態: 草案\n最終確認: 2026-11-11\n\n社長の習慣メモ。\n', 'utf8');

  const habitsFile = join(dir, 'habits.yaml');
  const planFile = join(dir, 'plan.yaml');
  writeFileSync(habitsFile, SAMPLE_HABITS_YAML, 'utf8');
  writeFileSync(planFile, SAMPLE_PLAN_YAML, 'utf8');
  const alignmentFile = join(personalDir, 'alignment.json');
  const now = () => Date.parse('2026-12-17T03:00:00Z'); // 2026-12-17 JST
  return { dir, brainRoot, alignmentFile, habitsFile, planFile, now };
}

test('owner-alignment: merges all 6 categories in Japanese with non-destructive Brain draft previews', (t) => {
  const fx = makeFixture(t);
  const service = createOwnerAlignmentService(fx);
  const snap = service.list();

  assert.equal(snap.schema, 'laa.owner-alignment.v1');
  assert.deepEqual(
    snap.categories.map((c) => c.id),
    ALIGNMENT_CATEGORIES.map((c) => c.id),
  );
  assert.deepEqual(
    snap.categories.map((c) => c.titleJa),
    ['計画', 'ルーティン', '目標', 'マインド', '原則', '経験'],
  );

  // Every category has live or draft items in Japanese
  for (const cat of ALIGNMENT_CATEGORIES) {
    const items = snap.items.filter((i) => i.category === cat.id);
    assert.ok(items.length >= 1, `expected >=1 item for ${cat.id}`);
    assert.ok(items.every((i) => typeof i.titleJa === 'string' && i.titleJa.length > 0));
  }

  // Routine live-merged from habits.yaml and Goal live-merged from plan.yaml
  const routineItem = snap.items.find((i) => i.id === 'habit_h-wake-light');
  assert.equal(routineItem.titleJa, '起床・光・水');
  assert.equal(routineItem.timeframeJa, '起床後 06:30');
  assert.equal(routineItem.status, 'adopted');

  const goalItem = snap.items.find((i) => i.id === 'goal_g-incorporate');
  assert.equal(goalItem.titleJa, '2026年内：法人化');
  assert.equal(goalItem.targetDate, '2026-12-31');
  assert.match(goalItem.detailJa, /定款の確定/);

  // Draft previews parsed cleanly
  const previews = extractBrainDraftPreviews(fx.brainRoot);
  assert.ok(previews.some((p) => p.category === 'mind' && p.titleJa.includes('結果は急がない')));
  assert.ok(previews.some((p) => p.category === 'principle' && p.titleJa === '土台｜健康と身体'));
  assert.ok(previews.some((p) => p.category === 'experience' && p.titleJa === '現職（SES）'));
});

test('owner-alignment: chronological Plan ordering, Brain Markdown managed-block sync, and owner prose preservation', (t) => {
  const fx = makeFixture(t);
  const service = createOwnerAlignmentService(fx);

  // Add out-of-order chronological Plan items
  service.create({
    body: {
      id: 'aln_plan_feb',
      category: 'plan',
      titleJa: '2月の法人口座開設',
      bodyJa: '登記完了後に法人口座を申請する。',
      summaryEn: 'Open corporate bank account in Feb',
      agentDirectives: ['verify corporate registry certificate first'],
      targetDate: '2027-02-15',
      timeframeJa: '2027年2月',
      status: 'adopted',
    },
    actor: { kind: 'owner' },
  });
  service.create({
    body: {
      id: 'aln_plan_dec',
      category: 'plan',
      titleJa: '定款の最終確認',
      bodyJa: '株式会社か合同会社かを確定して定款を作成する。',
      summaryEn: 'Finalize articles of incorporation',
      targetDate: '2026-12-22',
      timeframeJa: '2026年12月',
      status: 'adopted',
    },
    actor: { kind: 'owner' },
  });
  service.create({
    body: {
      id: 'aln_plan_done',
      category: 'plan',
      titleJa: '旧Brainのスナップショット退避',
      bodyJa: 'バックアップ作成済み。',
      targetDate: '2026-12-17',
      timeframeJa: '2026年12月',
      status: 'completed',
    },
    actor: { kind: 'owner' },
  });

  const planOnly = service.list({ category: 'plan' });
  const persistedPlanIds = planOnly.items.filter((i) => i.origin === 'alignment').map((i) => i.id);
  // Open dated items strictly ascending, completed item last
  assert.deepEqual(persistedPlanIds, ['aln_plan_dec', 'aln_plan_feb', 'aln_plan_done']);

  // Verify Brain Markdown managed block synced WITHOUT erasing owner prose
  const planMd = readFileSync(join(fx.brainRoot, 'Personal', '計画.md'), 'utf8');
  assert.match(planMd, /社長のメモ本文（絶対に消してはならない）。/);
  assert.match(planMd, /- 【記入】直近の計画/);
  assert.match(planMd, /定款の最終確認/);
  assert.match(planMd, /en: Open corporate bank account in Feb/);
  assert.match(planMd, /Agent directives: verify corporate registry certificate first/);
});

test('owner-alignment: promoting Brain draft preview, agent adoption guard, secret rejection, and HTTP + CLI end-to-end', async (t) => {
  const fx = makeFixture(t);
  const service = createOwnerAlignmentService(fx);

  // Agent cannot adopt without confirmedBy='owner'
  assert.throws(() => {
    service.create({
      body: {
        category: 'principle',
        titleJa: '無断確定テスト',
        bodyJa: '合意なし',
        status: 'adopted',
      },
      actor: { kind: 'agent', name: 'Monet' },
    });
  }, /owner_confirmation_required|社長合意/);

  // Secret rejection
  assert.throws(() => {
    service.create({
      body: {
        category: 'mind',
        titleJa: '秘密混入テスト',
        bodyJa: 'token sk-1234567890abcdefghijklmno',
      },
      actor: { kind: 'owner' },
    });
  }, /秘密情報/);

  // Promote a Brain draft preview to adopted via update
  const initial = service.list({ category: 'mind' });
  const draftItem = initial.items.find((i) => i.origin === 'brain_draft');
  assert.ok(draftItem);
  const promoted = service.update({
    itemId: draftItem.id,
    body: { status: 'adopted', summaryEn: 'Act fast, stay patient on outcomes' },
    actor: { kind: 'owner' },
  });
  assert.ok(!promoted.items.some((i) => i.id === draftItem.id));
  const adoptedMind = promoted.items.find((i) => i.category === 'mind' && i.status === 'adopted');
  assert.ok(adoptedMind);
  assert.equal(adoptedMind.summaryEn, 'Act fast, stay patient on outcomes');

  // Verify Brain Personal/マインドセット.md preserved original prose and appended managed block
  const mindMd = readFileSync(join(fx.brainRoot, 'Personal', 'マインドセット.md'), 'utf8');
  assert.match(mindMd, /## 考え方/);
  assert.match(mindMd, /<!-- alignment:begin -->/);
  assert.match(mindMd, /en: Act fast, stay patient on outcomes/);

  // CLI round-trip (Monet sparring flow)
  let out = '';
  const codeAdd = await alignmentCommand(
    ['add'],
    {
      category: 'experience',
      'title-ja': 'AI社員組織の立ち上げ経験',
      'body-ja': 'Mac mini常駐基盤で複数AI社員とアプリ群を構築した。',
      'summary-en': 'Built AI-staffed company infrastructure on Mac mini',
      directive: ['reference when drafting founder profile'],
      'timeframe-ja': '2026年11月〜',
      status: 'adopted',
      'confirmed-by': 'owner',
      json: true,
    },
    { service, write: (s) => { out += s; }, writeErr: () => {} },
  );
  assert.equal(codeAdd, 0);
  const parsedCli = JSON.parse(out);
  assert.equal(parsedCli.ok, true);
  assert.ok(parsedCli.data.items.some((i) => i.titleJa === 'AI社員組織の立ち上げ経験' && i.status === 'adopted'));

  // HTTP end-to-end test via startBridge
  const bridge = await startBridge({
    ownerAlignment: {
      brainRoot: fx.brainRoot,
      alignmentFile: fx.alignmentFile,
      habitsFile: fx.habitsFile,
      planFile: fx.planFile,
      now: fx.now,
    },
  });
  t.after(() => bridge.close());
  const token = await bridge.token();

  const getRes = await bridge.request('/v1/owner-alignment', { token });
  assert.equal(getRes.status, 200);
  assert.equal(getRes.body.data.categories.length, 6);
  assert.ok(getRes.body.data.items.some((i) => i.titleJa === 'AI社員組織の立ち上げ経験'));

  const postRes = await bridge.request('/v1/owner-alignment/items', {
    method: 'POST',
    token,
    key: 'idem-align-create-1',
    body: {
      category: 'plan',
      titleJa: 'Hortensia実機で日本語表示を確認',
      bodyJa: '計画・ルーティン・目標・マインド・原則・経験の6軸を確認する。',
      targetDate: '2026-12-20',
      timeframeJa: '2026年12月',
      status: 'adopted',
    },
  });
  assert.equal(postRes.status, 201);
  const created = postRes.body.data.items.find((i) => i.titleJa === 'Hortensia実機で日本語表示を確認');
  assert.ok(created);

  // Idempotent replay does not duplicate
  const replayRes = await bridge.request('/v1/owner-alignment/items', {
    method: 'POST',
    token,
    key: 'idem-align-create-1',
    body: {
      category: 'plan',
      titleJa: 'Hortensia実機で日本語表示を確認',
      bodyJa: '計画・ルーティン・目標・マインド・原則・経験の6軸を確認する。',
      targetDate: '2026-12-20',
      timeframeJa: '2026年12月',
      status: 'adopted',
    },
  });
  assert.equal(replayRes.status, 201);
  assert.equal(replayRes.body.data.items.filter((i) => i.titleJa === 'Hortensia実機で日本語表示を確認').length, 1);

  const patchRes = await bridge.request(`/v1/owner-alignment/items/${created.id}`, {
    method: 'PATCH',
    token,
    body: { status: 'completed', baseRevision: postRes.body.data.revision },
  });
  assert.equal(patchRes.status, 200);
  assert.equal(patchRes.body.data.items.find((i) => i.id === created.id).status, 'completed');

  const delRes = await bridge.request(`/v1/owner-alignment/items/${created.id}?baseRevision=${patchRes.body.data.revision}`, {
    method: 'DELETE',
    token,
  });
  assert.equal(delRes.status, 200);
  assert.ok(!delRes.body.data.items.some((i) => i.id === created.id));

  // Scope check
  const roToken = await bridge.token(['sessions:read']);
  const forbidden = await bridge.request('/v1/owner-alignment', { token: roToken });
  assert.equal(forbidden.status, 403);

  // Sync endpoint
  const syncRes = await bridge.request('/v1/owner-alignment/sync', { method: 'POST', token });
  assert.equal(syncRes.status, 200);
  assert.ok(Array.isArray(syncRes.body.data.synced));
});

test('owner-alignment: draft dismissal, syncOwner write-through, and CLI adopt/sync', async (t) => {
  const fx = makeFixture(t);
  const service = createOwnerAlignmentService(fx);

  // Dismiss a draft preview and confirm it stays hidden
  const initial = service.list({ category: 'principle' });
  const draft = initial.items.find((i) => i.origin === 'brain_draft');
  assert.ok(draft);
  const afterDismiss = service.remove({ itemId: draft.id });
  assert.ok(!afterDismiss.items.some((i) => i.id === draft.id));

  // Create goal with syncOwner: true -> writes to plan.yaml and links goalId
  const syncedSnap = service.create({
    body: {
      category: 'goal',
      titleJa: '壁打ち連携テスト目標',
      bodyJa: 'Hortensiaで日本語表示が確認できる',
      targetDate: '2027-03-31',
      timeframeJa: '2027年Q1',
      status: 'adopted',
      syncOwner: true,
    },
    actor: { kind: 'owner' },
  });
  const linkedGoal = syncedSnap.items.find((i) => i.titleJa === '壁打ち連携テスト目標');
  assert.ok(linkedGoal?.linkedGoalId);
  assert.match(readFileSync(fx.planFile, 'utf8'), /壁打ち連携テスト目標/);

  // CLI add draft -> adopt with --confirmed-by owner -> sync
  let out1 = '';
  assert.equal(
    await alignmentCommand(
      ['add'],
      {
        id: 'aln_plan_cli1',
        category: 'plan',
        'title-ja': '壁打ちから計画追加',
        'body-ja': '時系列の最初のステップを確定する。',
        'summary-en': 'First chronological step from sparring',
        'target-date': '2026-12-25',
        'timeframe-ja': '2026年12月',
        json: true,
      },
      { service, write: (s) => { out1 += s; }, writeErr: () => {} },
    ),
    0,
  );
  assert.equal(JSON.parse(out1).ok, true);

  let out2 = '';
  assert.equal(
    await alignmentCommand(
      ['adopt', 'aln_plan_cli1'],
      { 'confirmed-by': 'owner', json: true },
      { service, write: (s) => { out2 += s; }, writeErr: () => {} },
    ),
    0,
  );
  const adopted = JSON.parse(out2).data.items.find((i) => i.id === 'aln_plan_cli1');
  assert.equal(adopted.status, 'adopted');
  assert.equal(adopted.confirmedBy, 'owner');

  let out3 = '';
  assert.equal(
    await alignmentCommand(['sync'], { json: true }, { service, write: (s) => { out3 += s; }, writeErr: () => {} }),
    0,
  );
  assert.equal(JSON.parse(out3).ok, true);
});
