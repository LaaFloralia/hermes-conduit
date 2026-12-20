import assert from 'node:assert/strict';
import test from 'node:test';

import { evaluateSurfaceTruth, extractRequiredSurfaces } from '../src/flow/surface-truth.mjs';
import { evaluateVerificationStages } from '../src/flow/verify-stages.mjs';

const FULL_TEXTS = [
  'Hortensia｜5タブ追加・社員電話TTS/STT設定とHaru撤去・Dots稼働表示・保留6件完遂',
  '社員電話の音声実行基盤を修復する。Xcode CloudからiPhone内部TestFlightへ配信し、同一製品コードの署名・公証済みMac版をMac miniに導入する。',
  '統合版がXcode Cloud経由で内部TestFlightに配信され、同一製品コードのMac署名版がMac miniに導入され、保留6件の証跡が揃う。',
];

const WP2_HOST_PKG = {
  id: 'wp2',
  profile: 'pi-gpt-6.3-astra-max',
  effectiveProfile: 'pi-gpt-6.3-astra-max',
  title: '社員電話｜音声実行基盤と通話ツール経路の修復',
  purpose: 'Hard voice-runtime architecture and latency optimization: make local speech selections effective and distinguish real tool failures from budget, timeout and routing failures.',
  completion: 'A bounded local contract exposes capabilities, configured and effective engines, readiness and safe update results. Authorized tool-capable phone turns return verified results or actionable failures; restricted routes stay isolated. Host evidence supports a4–a5.',
  scope: 'Only the named HQ speech and phone-tool integration sources and tests. Reuse the existing voice-tts.json configuration mechanism and speech shim rather than creating a separate settings database. Keep the provider wrapper, agent-control policy, permission decisions, staff identity, model registry and unrelated host configuration untouched.',
  verification: 'Run targeted HQ tests with /opt/homebrew/bin/python3 and isolated runtime fixtures. Prove both STT and TTS backends with synthetic input, unavailable assets, configuration overrides, active-call changes and concurrent updates. Record tool admission, actual invocation, receipt, interruption, timeout, oversized result, duplicate-ID and denied-operation cases without content or credentials.',
  prompt: 'Own the host side of a4–a5. Deliver a compatible local interface for validated settings and effective-runtime readback, with safe next-call activation and no cross-staff voice leakage. Diagnose VOICE_RETRY and on_pre_tool_call from evidence rather than removing limits. Permit existing authorized handoffs through an eligible trusted execution path only; Ember and uncensored restrictions, explicit approvals, request identity and refusal semantics remain intact.',
  owns: [
    '/Users/laa/hq/harness/hermes-personal-voice.py',
    '/Users/laa/hq/harness/speech_to_speech_voice_shim.py',
    '/Users/laa/hq/harness/staff_voice_settings.py',
    '/Users/laa/hq/harness/hermes-laa-context/__init__.py',
  ],
};

const WP8_RELEASE_PKG = {
  id: 'wp8',
  profile: 'pi-gpt-6.3-astra-max',
  effectiveProfile: 'pi-gpt-6.3-astra-max',
  title: 'Hortensia｜6要件検収・統合試験・Xcode CloudとMac配信',
  purpose: 'Hard integration and release assurance: verify the six original deferred requirements, prevent cross-feature regressions and deliver one traceable product revision to both platforms.',
  completion: 'a12 and integrated a1–a10 pass, with a per-requirement evidence matrix.',
  scope: 'Own integration evidence, release execution and handoff documents. Integrate only reviewed package-owned commits; no competing changes to feature files.',
  verification: 'Verify Bridge reload/stability, Xcode Cloud source SHA and build-number headroom, ASC build/version and internal group state, Mac Developer ID signature, notarization, staple, Gatekeeper, installed fingerprint and saved post-gate JSON.',
  prompt: 'Deliver a single integrated release under PROJECT-RULES.md and HQ APP-RELEASE.md. Deliver iPhone internal TestFlight first and the corresponding signed, notarized Mac mini build; do not claim physical iPhone installation without evidence.',
  owns: ['/Users/laa/hq/logs/release-evidence.md'],
};

const UI_PKG = {
  id: 'wp4',
  title: 'Work Sessions｜Dots 2席の使用者・対象・稼働状態表示',
  purpose: 'Reveal both Dots seats and their actual assignments.',
  completion: 'a6 passes on iPhone and Mac with an authenticated metadata-only read, source timestamps, bounded refresh, independent failure handling and accurate multi-seat attribution.',
  scope: 'Own a dedicated sessions:read route and both Sessions views.',
  verification: 'Confirm source-to-display latency and no sensitive payloads.',
  prompt: 'Deliver a compact, always-visible two-seat status area in both sessions views.',
  owns: ['/Users/laa/dev/hermes-conduit/bridge/src/routes/sessions.mjs'],
};

const FULL_VERIFIED_VERDICT = {
  verdict: 'verified',
  note: 'iPhone TestFlight build 2612182321 を ASC VALID で確認し、Mac mini 署名・公証済み導入版の一致を laa-app-gate post で確認',
  stages: {
    stage1: { status: 'passed', evidence: 'npm test passed' },
    stage2: {
      status: 'passed',
      evidence: 'iPhone TestFlight build 2612182321 / ASC VALID と Mac mini 導入版 cdhash 一致を laa-app-gate post で確認',
      checkedItems: ['iPhone TestFlight build', 'Mac mini 導入版一致'],
    },
    stage3: { status: 'passed', verifierRoute: 'neon-high', deterministicCheck: false },
  },
};

test('package-scoped Surface-Truth fails closed to full surfaces when packageCount is omitted or non-finite', () => {
  const omitted = extractRequiredSurfaces({ originalTexts: FULL_TEXTS, pkg: WP2_HOST_PKG });
  assert.deepEqual(omitted.map((s) => s.surface).sort(), ['ios_testflight', 'mac_app']);

  const nullCount = extractRequiredSurfaces({ originalTexts: FULL_TEXTS, pkg: WP2_HOST_PKG, packageCount: null });
  assert.deepEqual(nullCount.map((s) => s.surface).sort(), ['ios_testflight', 'mac_app']);
});

test('package-scoped Surface-Truth requires parent iOS/Mac surfaces only from the release package, not a host-only package (wp2)', () => {
  const hostRequired = extractRequiredSurfaces({ originalTexts: FULL_TEXTS, pkg: WP2_HOST_PKG, packageCount: 2 });
  assert.deepEqual(hostRequired, []);

  const releaseRequired = extractRequiredSurfaces({ originalTexts: FULL_TEXTS, pkg: WP8_RELEASE_PKG, packageCount: 2 });
  assert.deepEqual(releaseRequired.map((s) => s.surface).sort(), ['ios_testflight', 'mac_app']);

  const hostEval = evaluateSurfaceTruth({
    originalTexts: FULL_TEXTS,
    evidenceTexts: ['hq host tests 247 OK; loopback synthetic STT/TTS verified'],
    pkg: WP2_HOST_PKG,
    packageCount: 2,
  });
  assert.equal(hostEval.ok, true);
  assert.deepEqual(hostEval.required, []);

  const releaseHostOnly = evaluateSurfaceTruth({
    originalTexts: FULL_TEXTS,
    evidenceTexts: ['hq host tests 247 OK; loopback synthetic STT/TTS verified'],
    pkg: WP8_RELEASE_PKG,
    packageCount: 2,
  });
  assert.equal(releaseHostOnly.ok, false);
  assert.deepEqual(releaseHostOnly.failures.map((f) => f.code), ['surface_truth_ios_unverified', 'surface_truth_mac_unverified']);

  const releaseVerified = evaluateSurfaceTruth({
    originalTexts: FULL_TEXTS,
    verdict: FULL_VERIFIED_VERDICT,
    evidenceTexts: [],
    pkg: WP8_RELEASE_PKG,
    packageCount: 2,
  });
  assert.equal(releaseVerified.ok, true);
});

test('package-scoped Surface-Truth ignores bare platform mentions without delivery responsibility and keeps non-package and single-package behavior', () => {
  assert.deepEqual(extractRequiredSurfaces({ originalTexts: FULL_TEXTS, pkg: UI_PKG, packageCount: 2 }), []);

  const noPkg = evaluateSurfaceTruth({
    originalTexts: FULL_TEXTS,
    evidenceTexts: ['hq host tests 247 OK; loopback synthetic STT/TTS verified'],
  });
  assert.equal(noPkg.ok, false);
  assert.deepEqual(noPkg.required.map((s) => s.surface).sort(), ['ios_testflight', 'mac_app']);

  const singlePackage = evaluateSurfaceTruth({
    originalTexts: FULL_TEXTS,
    evidenceTexts: ['hq host tests 247 OK; loopback synthetic STT/TTS verified'],
    pkg: WP2_HOST_PKG,
    packageCount: 1,
  });
  assert.equal(singlePackage.ok, false);
  assert.deepEqual(singlePackage.required.map((s) => s.surface).sort(), ['ios_testflight', 'mac_app']);
});

test('package-scoped Surface-Truth assigns web surfaces to the deploying package, not a design-only sibling', () => {
  const webTexts = [
    'HP本番｜トップページにAwwwards参考の3Dアートセクションを追加',
    'www.laa-inc.com のトップページ（/）へ3D WebGLアートを追加して公開する',
  ];
  const designPkg = {
    id: 'wp1',
    title: 'HPデザイン｜トップページ3Dアート設計',
    purpose: 'Design the top-page 3D art section.',
    completion: 'Design spec and component captures are delivered.',
    scope: 'Own design tokens and static component fixtures only; do not deploy the live site.',
    verification: 'Compare 390 and 1440 screenshots.',
    prompt: 'Deliver the 3D art component design and hand off implementation.',
    owns: ['/Users/laa/dev/hp/components/Hero.tsx'],
  };
  const deployPkg = {
    id: 'wp2',
    title: 'HP公開｜トップページ3D刷新',
    purpose: 'Deploy the new HP top page.',
    completion: 'www.laa-inc.com のトップページを3D WebGLアートで更新して公開する。',
    scope: 'Own production deploy and rendered verification for HP本番.',
    verification: 'Verify the live root route rendered output.',
    prompt: 'Deploy the updated top page to HP本番.',
    owns: ['/Users/laa/dev/hp'],
  };

  assert.deepEqual(extractRequiredSurfaces({ originalTexts: webTexts, pkg: designPkg, packageCount: 2 }), []);
  const deployRequired = extractRequiredSurfaces({ originalTexts: webTexts, pkg: deployPkg, packageCount: 2 });
  assert.ok(deployRequired.some((s) => s.surface === 'web_top_route'));
  assert.ok(deployRequired.some((s) => s.surface === 'web_visual_asset'));
});

test('evaluateVerificationStages scopes stage2 Surface-Truth to the package while keeping all three stages', () => {
  const flow = { packages: [WP2_HOST_PKG, WP8_RELEASE_PKG] };
  const requirement = {
    title: FULL_TEXTS[0],
    details: FULL_TEXTS[1],
    acceptance: [{ id: 'a12', text: FULL_TEXTS[2], status: 'open' }],
  };
  const hostVerdict = {
    verdict: 'verified',
    note: 'ホスト側の音声設定・通話経路テスト247件とloopbackを確認',
    stages: {
      stage1: { status: 'passed', evidence: 'unittest passed' },
      stage2: { status: 'passed', evidence: 'hq host tests 247 OK and loopback verified', checkedItems: ['a4', 'a5'] },
      stage3: { status: 'passed', verifierRoute: 'neon-high', deterministicCheck: false },
    },
  };
  const verifierConfig = { profile: 'laa-reviewer', route: 'pi-gpt-6.3-astra-high', fallbackRoute: 'neon-high' };

  const hostStages = evaluateVerificationStages({
    verdict: hostVerdict,
    flow,
    pkg: WP2_HOST_PKG,
    requirement,
    verifierConfig,
  });
  assert.equal(hostStages.ok, true);
  assert.equal(hostStages.stages.stage2.ok, true);
  assert.equal(hostStages.stages.stage2.surfaceTruth.ok, true);
  assert.deepEqual(hostStages.stages.stage2.surfaceTruth.required, []);

  const releaseStages = evaluateVerificationStages({
    verdict: hostVerdict,
    flow,
    pkg: WP8_RELEASE_PKG,
    requirement,
    verifierConfig,
  });
  assert.equal(releaseStages.ok, false);
  assert.equal(releaseStages.stages.stage2.ok, false);
  assert.equal(releaseStages.stages.stage2.reason, 'surface_truth_ios_unverified');
});


test('package-label governance references do not demand sibling iOS/Mac delivery proof while direct delivery still does', () => {
  const governanceDetails = 'flw_5826f624ba5cの停止中wp2（ses_9a858d3c4e27b92a）を承認・前進させ、wp3（a3–a5 UI/Bridge）とwp8（a12 iOS TestFlight・Mac配信）を開始可能にする。bridge/src/flow/surface-truth.mjsのパッケージ単位スコープ判定を修正し、models.json employees.voice（pi-muse-ember-1.1-go-high）のtool strippingとvoice_bench.py:137のdriftを解消する。検証条件: フロー状態wp2=done/wp3=ready、surface-truth単体テスト通過、音声設定でtool利用可能な通話モデル確認。';
  assert.deepEqual(extractRequiredSurfaces({ originalTexts: [governanceDetails] }), []);
  const governanceEval = evaluateSurfaceTruth({
    originalTexts: [governanceDetails],
    evidenceTexts: ['commits pushed to origin/master; 118 flow/surface tests passed; voice_chat uses DeepSeek-V4.1-Flash-1214 medium with tools'],
  });
  assert.equal(governanceEval.ok, true);
  assert.deepEqual(governanceEval.required, []);

  const direct = extractRequiredSurfaces({ originalTexts: ['iPhone TestFlightへ配信してMac版も導入して'] });
  assert.deepEqual(direct.map((s) => s.surface).sort(), ['ios_testflight', 'mac_app']);

  const mixed = extractRequiredSurfaces({ originalTexts: ['wp8（a12 iOS TestFlight・Mac配信）を開始可能にし、iPhone TestFlightへ配信して'] });
  assert.deepEqual(mixed.map((s) => s.surface), ['ios_testflight']);
});
