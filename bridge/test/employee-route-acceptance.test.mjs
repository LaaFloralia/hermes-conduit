import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { startBridge } from './helpers.mjs';
import { dotsRoutineRoutes } from '../src/routes/dots-routines.mjs';
import { gradeSession, planRoute } from '../src/sessions/auto-router.mjs';
import { sessionOptionsFrom } from '../src/sessions/options.mjs';
import { createSessionService } from '../src/sessions/service.mjs';
import { createSessionStore } from '../src/sessions/store.mjs';

const TWELVE_CSUITE_ROSTER = `version: 1
owner: 社長
roles:
  - id: monet
    name: Monet
    thinking: {"base": "解析中…", "alt": ["演算処理中…"]}
  - id: cto
    name: Ada
    thinking: {"base": "構造を観測中…", "alt": ["破綻点を検証中…"]}
  - id: cfo
    name: Morgan
    thinking: {"base": "帳尻を拝見中…", "alt": ["明細を照らし中…"]}
    confidential: true
  - id: cso
    name: Talos
    thinking: {"base": "脆い所を値踏み中…", "alt": ["権限の隙を睨み中…"]}
  - id: researcher
    name: Fermi
    thinking: {"base": "原典を味わい中…", "alt": ["反証の種を探索中…"]}
  - id: design
    name: Iris
    thinking: {"base": "実物を取材中…", "alt": ["余白を採寸中…"]}
  - id: reviewer
    name: Veritas
    thinking: {"base": "証拠の綻びを検分中…", "alt": ["受入条件を吟味中…"]}
  - id: argus
    name: Argus
    thinking: {"base": "間合いを静観中…", "alt": ["無効条件を査定中…"]}
  - id: cro
    name: Shannon
    thinking: {"base": "照準を合わせ中…", "alt": ["誤差を計測中…"]}
  - id: cmo
    name: Flora
    thinking: {"base": "魅せ方を見定め中…", "alt": ["反応の核を吟味中…"]}
  - id: cpo
    name: Kepler
    thinking: {"base": "最小要件を見通し中…", "alt": ["完了条件を仕立て中…"]}
  - id: clo
    name: Solon
    thinking: {"base": "条文の隙を精査中…", "alt": ["法的リスクを仕分け中…"]}
  - id: soap
    name: 薬用石鹸
    thinking: {"base": "泡立て中…", "alt": ["公開素材を整え中…"]}
`;

function buildAcceptanceRegistry({ claudeMaxEnabled = false, piGoogleEnabled = true } = {}) {
  return {
    schemaVersion: 1,
    availability: {
      claudeMax: { enabled: claudeMaxEnabled, harnesses: ['claude'] },
      piClaudeApi: { enabled: false, harnesses: ['pi-claude-api'] },
      googleAiUltra: { enabled: true, harnesses: ['antigravity'] },
      piGoogle: { enabled: piGoogleEnabled, harnesses: ['pi-google'] },
      piGeminiApi: { enabled: true, harnesses: ['pi-gemini-api'] },
    },
    pools: {
      'claude-ultra': { status: claudeMaxEnabled ? 'active' : 'on_hold' },
      'claude-api-credit': { status: 'on_hold' },
      'google-ai-ultra': { status: 'active' },
      'chatgpt-sub': { status: 'active' },
      'google-dev-credit': { status: 'active' },
      'colab-llm': { status: 'manual' },
      refuseless: { status: 'retired' },
    },
    dispatch: {
      parentDefaults: { antigravity: 'neon-high' },
      googleRoute: { parent: 'pi-google', child: 'pi-google', routine: 'pi-google', mandatoryAllRoutes: piGoogleEnabled },
    },
    employees: {
      providers: {
        antigravity: 'laa-agy',
        pi: 'laa-pi',
        'pi-google': 'laa-pi',
        'pi-gemini-api': 'laa-pi',
        'pi-colab-llm': 'laa-pi',
      },
    },
    models: {
      'gemini-4-neon': { label: 'Gemini 4 Neon', modelId: 'gemini-4-neon' },
      'gemini-4-hydrogen': { label: 'Gemini 4 Hydrogen', modelId: 'gemini-4-hydrogen' },
      'gpt-6.3-astra': { label: 'GPT-6.3 Astra', modelId: 'gpt-6.3-astra' },
      dots: { label: 'Dots', modelId: 'dots' },
      'colab-qwen4-huihui': { label: 'Huihui Qwen 4 Abliterated', modelId: 'laa-colab-open-llm-qwen4-huihui', uncensored: true },
      'colab-qwen4-ja': { label: 'Qwen 4 Uncensored ja-fixed', modelId: 'laa-colab-open-llm-qwen4-ja', uncensored: true, nonCommercial: true },
      'claude-opus-5-5': { label: 'Claude Opus 5.5', modelId: 'claude-opus-5-5' },
      'retired-refuseless': { label: 'Refuseless', modelId: 'refuseless-old', status: 'retired' },
    },
    profiles: {
      'neon-high': { pool: 'google-ai-ultra', harness: 'antigravity', model: 'gemini-4-neon', effort: 'high' },
      'neon-xhigh': { pool: 'google-ai-ultra', harness: 'antigravity', model: 'gemini-4-neon', effort: 'xhigh' },
      'hydrogen-medium': { pool: 'google-ai-ultra', harness: 'antigravity', model: 'gemini-4-hydrogen', effort: 'medium' },
      'hydrogen-high': { pool: 'google-ai-ultra', harness: 'antigravity', model: 'gemini-4-hydrogen', effort: 'high' },
      'pi-neon-high': { pool: 'google-ai-ultra', harness: 'pi-google', model: 'gemini-4-neon', effort: 'high', manual: true },
      'pi-neon-xhigh': { pool: 'google-ai-ultra', harness: 'pi-google', model: 'gemini-4-neon', effort: 'xhigh', manual: true },
      'pi-api-neon-high': { pool: 'google-dev-credit', harness: 'pi-gemini-api', model: 'gemini-4-neon', effort: 'high', manual: true },
      'pi-gpt-6.3-astra-low': { pool: 'chatgpt-sub', harness: 'pi', model: 'gpt-6.3-astra', effort: 'low' },
      'pi-gpt-6.3-astra-medium': { pool: 'chatgpt-sub', harness: 'pi', model: 'gpt-6.3-astra', effort: 'medium' },
      'pi-gpt-6.3-astra-high': { pool: 'chatgpt-sub', harness: 'pi', model: 'gpt-6.3-astra', effort: 'high' },
      'pi-gpt-6.3-astra-xhigh': { pool: 'chatgpt-sub', harness: 'pi', model: 'gpt-6.3-astra', effort: 'xhigh' },
      'pi-gpt-6.3-astra-max': { pool: 'chatgpt-sub', harness: 'pi', model: 'gpt-6.3-astra', effort: 'max' },
      'dots-max': { pool: 'chatgpt-sub', harness: 'dots', model: 'dots', effort: 'max', manual: true },
      'dots-high': { pool: 'chatgpt-sub', harness: 'dots', model: 'dots', effort: 'high', manual: true },
      'pi-colab-qwen4-huihui-medium': { pool: 'colab-llm', harness: 'pi-colab-llm', model: 'colab-qwen4-huihui', effort: 'medium', manual: true },
      'pi-colab-qwen4-huihui-high': { pool: 'colab-llm', harness: 'pi-colab-llm', model: 'colab-qwen4-huihui', effort: 'high', manual: true },
      'pi-colab-qwen4-ja-high': { pool: 'colab-llm', harness: 'pi-colab-llm', model: 'colab-qwen4-ja', effort: 'high', manual: true },
      'opus-high': { pool: 'claude-ultra', harness: 'claude', model: 'claude-opus-5-5', effort: 'high' },
      'refuseless-high': { pool: 'refuseless', harness: 'pi-refuseless', model: 'retired-refuseless', effort: 'high', manual: true },
    },
    entrances: [
      { kind: 'paseo', status: 'manual', paseo: { provider: 'pi-google', model: '{{id:gemini-4-neon}}' } },
      { kind: 'paseo', status: 'manual', paseo: { provider: 'pi-gemini-api', model: '{{id:gemini-4-neon}}' } },
      { kind: 'paseo', status: 'manual', paseo: { provider: 'dots', model: '{{id:dots}}', thinking: 'max' } },
      { kind: 'paseo', status: 'manual', paseo: { provider: 'pi-colab-llm', model: '{{id:colab-qwen4-huihui}}' } },
      { kind: 'paseo', status: 'manual', paseo: { provider: 'pi-colab-llm', model: '{{id:colab-qwen4-ja}}' } },
    ],
    picker: {
      defaultProfile: 'neon-high',
      harnesses: [
        { id: 'antigravity', name: 'Google AI Ultra', order: 1 },
        { id: 'pi', name: 'ChatGPT Pro (Pi)', order: 2 },
        { id: 'pi-google', name: 'Google AI Ultra (Pi)', order: 3 },
        { id: 'pi-gemini-api', name: 'Gemini API (Pi)', order: 4 },
        { id: 'pi-colab-llm', name: 'Colab Open-LLM', order: 5 },
        { id: 'dots', name: 'Dots', order: 6 },
        { id: 'hermes', name: 'Chat', order: 99 },
      ],
      models: [
        { harnessId: 'antigravity', model: 'gemini-4-neon', profiles: ['neon-high', 'neon-xhigh'], defaultEffort: 'high', surfaces: ['session', 'chat'] },
        { harnessId: 'antigravity', model: 'gemini-4-hydrogen', profiles: ['hydrogen-medium', 'hydrogen-high'], defaultEffort: 'high', surfaces: ['session', 'chat'] },
        { harnessId: 'pi-google', model: 'gemini-4-neon', profiles: ['pi-neon-high', 'pi-neon-xhigh'], defaultEffort: 'high', surfaces: ['session', 'chat'] },
        { harnessId: 'pi-gemini-api', model: 'gemini-4-neon', profiles: ['pi-api-neon-high'], defaultEffort: 'high', surfaces: ['session'] },
        { harnessId: 'pi', model: 'gpt-6.3-astra', profiles: ['pi-gpt-6.3-astra-low', 'pi-gpt-6.3-astra-medium', 'pi-gpt-6.3-astra-high', 'pi-gpt-6.3-astra-xhigh', 'pi-gpt-6.3-astra-max'], defaultEffort: 'high', surfaces: ['session', 'chat'] },
        { harnessId: 'pi-colab-llm', model: 'colab-qwen4-huihui', profiles: ['pi-colab-qwen4-huihui-medium', 'pi-colab-qwen4-huihui-high'], defaultEffort: 'medium', surfaces: ['session', 'chat'] },
        { harnessId: 'pi-colab-llm', model: 'colab-qwen4-ja', profiles: ['pi-colab-qwen4-ja-high'], defaultEffort: 'high', surfaces: ['session', 'chat'] },
        { harnessId: 'dots', model: 'dots', profiles: ['dots-max', 'dots-high'], defaultEffort: 'max', surfaces: ['session'] },
        { harnessId: 'antigravity', model: 'claude-opus-5-5', profiles: ['opus-high'], defaultEffort: 'high', surfaces: ['session', 'chat'] },
        { harnessId: 'pi-colab-llm', model: 'retired-refuseless', profiles: ['refuseless-high'], defaultEffort: 'high', surfaces: ['session', 'chat'] },
      ],
    },
  };
}

test('h1: staff route projects all 12 C-Suite employees + dispatch soap without leaking private fields', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-h1-staff-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const rosterPath = join(dir, 'roster.yaml');
  writeFileSync(rosterPath, TWELVE_CSUITE_ROSTER);

  const bridge = await startBridge({ staff: { path: rosterPath } });
  t.after(() => bridge.close());
  const token = await bridge.token(['sessions:read']);
  const res = await bridge.request('/v1/staff', { token });
  assert.equal(res.status, 200);
  const ids = res.body.data.staff.map((row) => row.id);
  assert.deepEqual(ids, [
    'monet', 'cto', 'cfo', 'cso', 'researcher', 'design',
    'reviewer', 'argus', 'cro', 'cmo', 'cpo', 'clo', 'soap',
  ]);
  for (const row of res.body.data.staff) {
    assert.equal(row.profile, `laa-${row.id}`);
    assert.equal(Object.hasOwn(row, 'confidential'), false);
    assert.ok(row.thinking?.base);
  }
});

test('h1: Astra enforces strict high/max 2-choice, Neon reaches xhigh, retired/disabled routes excluded, Dots & uncensored stay explicit', () => {
  const table = buildAcceptanceRegistry();
  const options = sessionOptionsFrom(table);

  // Astra strict 2-choice only: high and max; low/medium/xhigh must be rejected
  const astraProfiles = options.profiles.filter((p) => p.model === 'gpt-6.3-astra');
  assert.deepEqual(astraProfiles.map((p) => p.effort), ['high', 'max']);
  assert.ok(astraProfiles.every((p) => p.fast === true && p.provider === 'pi'));

  // Neon reaches supported max effort xhigh on both antigravity and pi-google
  const agyNeon = options.profiles.filter((p) => p.provider === 'antigravity' && p.model === 'gemini-4-neon');
  assert.deepEqual(agyNeon.map((p) => p.effort), ['high', 'xhigh']);
  const piNeon = options.profiles.filter((p) => p.provider === 'pi-google' && p.model === 'gemini-4-neon');
  assert.deepEqual(piNeon.map((p) => p.effort), ['high', 'xhigh']);

  // Claude disabled & retired Refuseless must not appear anywhere
  assert.equal(options.profiles.some((p) => p.provider === 'claude' || p.provider === 'pi-refuseless' || p.model.includes('opus') || p.model.includes('refuseless')), false);

  // Dots is strictly manual dots-max, non-confidential, non-metered, never default, never in switchProfiles
  const dotsProfiles = options.profiles.filter((p) => p.provider === 'dots');
  assert.deepEqual(dotsProfiles.map((p) => p.id), ['dots-max']);
  assert.equal(dotsProfiles[0].manual, true);
  assert.equal(dotsProfiles[0].nonConfidential, true);
  assert.equal(dotsProfiles[0].metered, false);
  assert.equal(options.switchProfiles.some((p) => p.provider === 'dots'), false);
  assert.notEqual(options.defaultProfile, 'dots-max');

  // Uncensored Colab routes stay manual + nonConfidential + uncensored and expose dedicated laa-monet-uncensored Chat rows
  const colabProfiles = options.profiles.filter((p) => p.provider === 'pi-colab-llm');
  assert.ok(colabProfiles.length >= 2);
  assert.ok(colabProfiles.every((p) => p.manual === true && p.nonConfidential === true && p.uncensored === true));
  const ja = colabProfiles.find((p) => p.id === 'pi-colab-qwen4-ja-high');
  assert.equal(ja?.nonCommercial, true);
  assert.ok(options.chat.models.some((m) => m.chatProvider === 'laa-monet-uncensored' && m.chatModel === 'laa-colab-open-llm-qwen4-huihui'));
});

test('h1: unreachable provider is never reported available, recovers cleanly, and missing options table fails closed with 503', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-h1-avail-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const modelsFile = join(dir, 'models.json');
  writeFileSync(modelsFile, JSON.stringify(buildAcceptanceRegistry()));

  // Provider availability explicitly marks disconnected/unauthenticated providers unavailable
  const downState = (provider) => (provider === 'pi-google'
    ? { available: false, reasonShort: 'クールダウン中', reason: 'cooldown: quota_exhausted' }
    : { available: true });
  const degraded = sessionOptionsFrom(buildAcceptanceRegistry(), downState);
  const piNeon = degraded.profiles.find((p) => p.id === 'pi-neon-high');
  assert.equal(piNeon.available, false);
  assert.equal(piNeon.unavailableReason, 'cooldown: quota_exhausted');
  assert.match(piNeon.label, /クールダウン中のため使えません/);
  // When pi-google is unavailable, defaultProfile falls back to antigravity neon-high rather than returning an unreachable default
  assert.equal(degraded.defaultProfile, 'neon-high');

  // Recovery: once pi-google returns available, pi-neon-high recovers cleanly
  const recovered = sessionOptionsFrom(buildAcceptanceRegistry(), () => ({ available: true }));
  const recoveredPiNeon = recovered.profiles.find((p) => p.id === 'pi-neon-high');
  assert.notEqual(recoveredPiNeon.available, false);
  assert.equal(recoveredPiNeon.unavailableReason, undefined);
  assert.doesNotMatch(recoveredPiNeon.label, /使えません/);
  assert.equal(recovered.defaultProfile, 'pi-neon-high');

  // HTTP endpoint fails closed (503 options_unavailable) when model table disappears
  const bridge = await startBridge({ sessions: { modelsFile } });
  t.after(() => bridge.close());
  const token = await bridge.token(['sessions:read']);
  const ok = await bridge.request('/v1/session-options', { token });
  assert.equal(ok.status, 200);
  rmSync(modelsFile);
  const failed = await bridge.request('/v1/session-options', { token });
  assert.equal(failed.status, 503);
  assert.equal(failed.body.error.code, 'options_unavailable');
});

test('h1: quota block, refusal non-fallback, Iris Astra Max hold, and Dots offline/confidential isolation', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-h1-service-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const table = buildAcceptanceRegistry();
  const opts = sessionOptionsFrom(table);
  const launched = [];

  // 1. Quota block must fail closed without invoking adapter or substituting to metered API / Dots
  const blockedService = createSessionService({
    homeCwd: dir,
    sessionStore: createSessionStore({ file: join(dir, 'sessions-blocked.json') }),
    choices: Object.assign(() => opts, { registry: () => table }),
    quotaGate: async () => ({ decision: 'block', reason: 'chatgpt_sub_hold', detail: 'Astra pool held until reset' }),
    adapter: { create: async (req) => { launched.push(req); return { sessionId: 'should-not-run' }; } },
  });
  await assert.rejects(
    blockedService.createSession({
      deviceId: 'h1-test',
      owner: true,
      body: { requestId: 'req-blocked-1', prompt: 'Design review', profile: 'pi-gpt-6.3-astra-max' },
    }),
    (err) => err.status === 429 || err.status === 503 || /hold|quota|blocked/i.test(`${err.code} ${err.message}`),
  );
  assert.equal(launched.length, 0);

  // 2. Provider refusal error must NEVER trigger a second attempt on a fallback model/provider
  const refusedAttempts = [];
  const refusalService = createSessionService({
    homeCwd: dir,
    sessionStore: createSessionStore({ file: join(dir, 'sessions-refusal.json') }),
    choices: Object.assign(() => opts, { registry: () => table }),
    quotaGate: async ({ profile }) => ({ decision: 'allow', profile }),
    adapter: {
      create: async (req) => {
        refusedAttempts.push(req.profile);
        const err = new Error('provider content_policy_blocked refusal');
        err.code = 'content_policy_blocked';
        throw err;
      },
    },
  });
  await assert.rejects(
    refusalService.createSession({
      deviceId: 'h1-test',
      owner: true,
      body: { requestId: 'req-refusal-1', prompt: 'Synthetic refusal probe', profile: 'neon-high' },
    }),
    /content_policy_blocked|refusal/i,
  );
  assert.deepEqual(refusedAttempts, ['neon-high']);

  // 3. Studio/Iris design child holds instead of silently downgrading when Astra Max pool is unavailable
  const noChatGptRegistry = { ...table, pools: { ...table.pools, 'chatgpt-sub': { status: 'on_hold' } } };
  const irisChild = planRoute(gradeSession({ prompt: 'Astrantiaで3Dデザインレビュー' }), {
    registry: noChatGptRegistry,
    isChild: true,
    role: 'worker',
    parentProvider: 'pi-google',
  });
  assert.equal(irisChild.hold, 'studio_route_unavailable');

  // 4. Dots routine boundary rejects confidential input and offline activation (never shows success when unreachable)
  let dotsOnline = false;
  const jobs = [];
  const routes = dotsRoutineRoutes({
    connect: async () => ({
      engine: {
        listJobs: async () => jobs,
        listProviders: async () => [{ id: 'dots', available: dotsOnline }],
        getJob: async (id) => jobs.find((j) => j.id === id),
        createJob: async (job) => { jobs.push({ ...job, id: `dots-${jobs.length + 1}`, status: 'active' }); },
        pauseJob: async () => {},
        resumeJob: async () => {},
      },
      close: async () => {},
    }),
  });
  const postDots = (body) => routes[1].handler({ device: { id: 'h1-test' }, rawBody: Buffer.from(JSON.stringify(body)) });
  await assert.rejects(postDots({ name: 'offline-check', prompt: 'Public summary', time: '09:00', weekdays: true }));
  dotsOnline = true;
  await assert.rejects(postDots({ name: 'secret-check', prompt: '機密の会計資料を要約', time: '09:00', weekdays: true }));
  assert.equal(jobs.length, 0);
});
