import test from 'node:test';
import assert from 'node:assert/strict';
import { isLightPackage, ownerAskedXhigh, routePackageProfile } from '../src/flow/routing.mjs';
import { parseDesign } from '../src/flow/parse.mjs';

const ALLOWED = ['neon-high', 'neon-xhigh', 'opus-medium', 'opus-high', 'opus-max', 'mythos-high', 'agy-opus-medium', 'agy-opus-high', 'sonnet-high', 'sonnet-medium', 'hydrogen-high', 'hydrogen-medium'];
const route = (pkg, extra = {}) => routePackageProfile(pkg, { allowedProfiles: ALLOWED, request: { title: '要件' }, claudeMax: true, ...extra });

// Titles and adviser picks taken from flows designed on 2026-12-05/06 (flw_12b06abcec8d, flw_8473727babf4,
// flw_82dde88c685b, flw_d49f5ff24829, flw_65ca78d002c9, flw_96122c2a3b2f), before -> after.
const matrix = [
  // standard engineering / UI implementation / verification -> neon-high
  ['neon-xhigh', 'Hortensia Work｜判断系4面のカード化', 'neon-high', 'xhigh_unjustified'],
  ['neon-xhigh', 'Hortensia｜Todayタブ改名と予定・ルーティンの1日表示刷新', 'neon-high', 'xhigh_unjustified'],
  ['neon-xhigh', 'Hortensia｜目標の時系列タイムライン化', 'neon-high', 'xhigh_unjustified'],
  ['neon-xhigh', 'Hortensia｜プロフィールカードのLofi BGM再生・音声排他・配信', 'neon-high', 'xhigh_unjustified'],
  ['neon-xhigh', 'Bridge要件フロー｜失敗索引・多段検証・完了報告の抑止と再送一本化', 'neon-high', 'xhigh_unjustified'],
  ['neon-xhigh', 'HQ判断境界｜厳格4種の徹底とsupervisor反映', 'neon-high', 'xhigh_unjustified'],
  ['neon-xhigh', 'Haruランタイム｜許可台帳ガード・Drive経由ステージ・社員別ペルソナ・CU上限', 'neon-high', 'xhigh_unjustified'],
  ['neon-high', '実機検証｜A100 Haru-122Bの9スロット切替・停止スクラブ・本番昇格・台帳', 'neon-high', null],
  ['neon-high', '確認点監査｜漏れゼロ台帳・Session一覧・依頼紐づけ', 'neon-high', null],
  // visual design / motion / hard optimization -> neon-xhigh stays
  ['neon-xhigh', 'HP｜Logos / AI / Arc / Floralia 系統ブロックのデザイン刷新', 'neon-xhigh', null],
  ['neon-xhigh', 'HP｜3写真撤去と古典人物彫刻3点によるSection 02再編成', 'neon-xhigh', null],
  ['neon-xhigh', 'HP｜鯉の金魚すくい風ミニゲーム（刷新ブランチへ合流）', 'neon-xhigh', null],
  ['neon-xhigh', 'PR動画v4｜原版の背景色付き文字を復元し4Kマスター・配信用を書き出して比較QA', 'neon-xhigh', null],
  ['neon-xhigh', 'Haru-122B｜Drive＋Colab＋Cloudflare低遅延最適化構成', 'neon-xhigh', null],
  // simple/light -> Hydrogen High; legacy Opus/Sonnet -> Neon/Hydrogen (Opus retired 2026-12-11)
  ['neon-high', 'HQモデル正本｜Opus 5.5 Highサブ主力化', 'hydrogen-high', 'light_to_hydrogen'],
  ['neon-high', 'HQ文書・Brain｜新モデル方針の置換とMythos境界の明記', 'hydrogen-high', 'light_to_hydrogen'],
  ['opus-high', 'hq監督｜All Staff自動投稿の遮断と正本同期', 'neon-high', 'opus_retired'],
  ['opus-high', 'Hortensia Work｜プロジェクト行の進捗メーター', 'neon-high', 'opus_retired'],
  ['opus-medium', '統合｜人間取引ガードの実機読取検証・台帳・記録', 'hydrogen-high', 'opus_retired'],
  ['agy-opus-medium', 'Hortensia Work｜タスク一覧の不要箇所削除とジャンル語の更新', 'hydrogen-high', 'opus_retired'],
  // manual / special seats are never touched
  ['mythos-high', 'Hortensia｜UI刷新のデザイン仕様とデザイン基準の例外', 'mythos-high', null],
  ['hydrogen-high', '社員音声｜Drive原本から30秒以下の9参照を切り出しUltra Driveへ鏡像', 'hydrogen-high', null],
];

test('seat gate: sample packages route to the 2026-12-06 tiers (before -> after)', () => {
  for (const [from, title, to, rule] of matrix) {
    const out = route({ title, profile: from });
    assert.deepEqual([out.profile, out.rule], [to, rule], title);
    assert.ok(!out.profile.startsWith('mythos-') || from.startsWith('mythos-'), 'never seats Mythos');
  }
});

test('seat gate: xhigh needs a corroborated reason or the owner asking for it in words', () => {
  const pkg = { title: 'Hortensia Work｜判断系4面のカード化', profile: 'neon-xhigh', purpose: 'デザイン仕様（wp1）に沿ったカードの見た目と余白を作る' };
  assert.equal(route(pkg).profile, 'neon-high');
  assert.equal(route({ ...pkg, xhighReason: 'visual-design' }).profile, 'neon-xhigh');
  assert.equal(route({ ...pkg, xhighReason: 'hard-optimization' }).profile, 'neon-high', 'reason without matching words');
  assert.equal(route(pkg, { request: { title: '判断系4面のカード化', ownerText: 'これはNeon XHighでやって' } }).profile, 'neon-xhigh');
  assert.equal(ownerAskedXhigh({ title: 'x', details: 'policy text mentions neon-xhigh' }), false, 'details are not the owner\'s words');
});

test('seat gate: stands aside for override, Mythos, dispatch fallbacks and unknown profiles', () => {
  assert.equal(route({ title: 'HQ文書｜記録', profile: 'pi-api-neon-high' }).rule, null);
  assert.equal(route({ title: 'HQ文書｜記録', profile: 'neon-high' }, { apiOverride: true }).rule, null);
  assert.equal(route({ title: 'Bridge｜統合', profile: 'neon-xhigh', profileFallback: { from: 'agy-opus-high' } }).rule, null);
  assert.deepEqual(route({ title: 'HQ文書｜記録', profile: 'opus-high' }, { allowedProfiles: ['neon-high', 'hydrogen-high'] }), { profile: 'neon-high', rule: 'opus_retired', from: 'opus-high' });
});

test('seat gate: a flow too small for the adviser starts on hydrogen-high unless visual or hard', () => {
  assert.equal(route({ title: 'Local Live通話｜9名別音声切替の修正', profile: 'neon-high' }, { synthesized: true }).profile, 'hydrogen-high');
  assert.equal(route({ title: 'Hortensia Chat｜3Dアイコン上部引き上げ', profile: 'neon-high' }, { synthesized: true }).profile, 'neon-high');
  assert.equal(route({ title: '起動の低遅延最適化', profile: 'neon-high' }, { synthesized: true }).profile, 'neon-high');
  assert.equal(isLightPackage({ title: 'Bridge｜統合と配信の台帳' }), false);
});

test('parseDesign keeps a valid xhighReason and drops an unknown one', () => {
  const block = (reason) => ['```json', JSON.stringify({ schema: 'laa.design.v1', summary: 's',
    requirements: [{ title: 't', acceptance: [{ id: 'a1', text: 'x' }] }],
    packages: [{ id: 'wp1', requirement: 0, title: 'HP｜デザイン刷新', profile: 'neon-xhigh', xhighReason: reason, purpose: 'p', completion: 'c', scope: 's', prompt: 'do' }] }), '```'].join('\n');
  assert.equal(parseDesign(block('visual-design'), { allowedProfiles: ALLOWED, defaultProfile: 'neon-high' }).design.packages[0].xhighReason, 'visual-design');
  assert.equal(parseDesign(block('because'), { allowedProfiles: ALLOWED, defaultProfile: 'neon-high' }).design.packages[0].xhighReason, undefined);
});

test('seat gate: retired opus-max remaps to Neon/Hydrogen and size clamp applies to neon-xhigh at S/M', () => {
  assert.equal(route({ title: 'Bridge｜並行制御アーキテクチャ再設計', profile: 'opus-max' }).profile, 'neon-xhigh');
  assert.equal(route({ title: 'HQ文書｜文言整理', profile: 'opus-max' }).profile, 'neon-high');
  // Size clamp applies to neon-xhigh at S/M unless owner explicitly asked.
  assert.equal(route({ title: 'HP｜デザイン刷新', profile: 'neon-xhigh' }, { size: 'S' }).profile, 'hydrogen-high');
  assert.equal(route({ title: 'HP｜デザイン刷新', profile: 'neon-xhigh' }, { size: 'M' }).profile, 'neon-high');
  assert.equal(route({ title: 'Bridge｜並行制御アーキテクチャ再設計', profile: 'opus-max' }, { size: 'S' }).profile, 'hydrogen-high');
  assert.equal(route({ title: 'Bridge｜並行制御アーキテクチャ再設計', profile: 'opus-max' }, { size: 'M' }).profile, 'neon-high');
});

test('seat gate (2026-12-13): parent flow packages never launch on pi-gpt-6.3-astra-max/high and redirect to Neon', () => {
  const allowedWithAstra = ['neon-high', 'neon-xhigh', 'pi-gpt-6.3-astra-high', 'pi-gpt-6.3-astra-max', 'hydrogen-high'];
  assert.deepEqual(
    routePackageProfile({ title: 'Hortensia｜デザイン刷新', profile: 'pi-gpt-6.3-astra-max' }, { allowedProfiles: allowedWithAstra, claudeMax: false }),
    { profile: 'neon-xhigh', rule: 'parent_orchestrator_neon_only', from: 'pi-gpt-6.3-astra-max' },
  );
  assert.deepEqual(
    routePackageProfile({ title: 'Hortensia｜Usage内部タブ実装', profile: 'pi-gpt-6.3-astra-max' }, { allowedProfiles: allowedWithAstra, size: 'M', claudeMax: false }),
    { profile: 'neon-high', rule: 'parent_orchestrator_neon_only', from: 'pi-gpt-6.3-astra-max' },
  );
  assert.deepEqual(
    routePackageProfile({ title: 'Bridge｜バグ修正', profile: 'pi-gpt-6.3-astra-high' }, { allowedProfiles: allowedWithAstra, claudeMax: false }),
    { profile: 'neon-high', rule: 'parent_orchestrator_neon_only', from: 'pi-gpt-6.3-astra-high' },
  );
  // Explicit pi-neon-high stays untouched
  assert.equal(
    routePackageProfile({ title: 'Bridge｜バグ修正', profile: 'pi-neon-high' }, { allowedProfiles: ['pi-neon-high', 'neon-high'], claudeMax: false }).rule,
    null,
  );
});
