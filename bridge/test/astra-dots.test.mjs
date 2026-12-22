import assert from 'node:assert/strict';
import test from 'node:test';
import { gradeSession, planRoute } from '../src/sessions/auto-router.mjs';
import { sessionOptionsFrom } from '../src/sessions/options.mjs';
import { routePackageProfile } from '../src/flow/routing.mjs';
import { createSessionService } from '../src/sessions/service.mjs';
import { createSessionStore } from '../src/sessions/store.mjs';
import { existsSync, mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const profile = 'pi-gpt-6.3-astra-high';
const registry = {
  profiles: {
    ...Object.fromEntries(['high', 'xhigh'].map(e => [`pi-gpt-6.3-astra-${e}`, { pool: 'chatgpt-sub', harness: 'pi', model: 'gpt-6.3-astra', effort: e }])),
    'helium-high': { pool: 'google-ai-ultra', harness: 'antigravity', model: 'gemini-4-helium', effort: 'high' },
    'carbon-high': { pool: 'google-ai-ultra', harness: 'antigravity', model: 'gemini-4-carbon', effort: 'high' },
  },
  pools: { 'chatgpt-sub': { status: 'active' }, 'google-ai-ultra': { status: 'active' } }, availability: { claudeMax: { enabled: false } },
};

test('Neon parents, Astra review and unavailable Iris subscription', () => {
  for (const prompt of ['実装とデバッグ', '原稿の推敲', '全体の統括', '台帳整理']) {
    const route = planRoute(gradeSession({ prompt }), { registry });
    assert.equal(route.profile, 'neon-high', prompt);
    assert.equal(route.preset, 'preset-neon-ds1214');
    assert.equal(route.fallback, null);
  }
  assert.equal(planRoute(gradeSession({ prompt: 'コードレビュー' }), { registry }).profile, profile);
  assert.equal(planRoute(gradeSession({ prompt: 'トレード分析' }), { registry }).profile, 'neon-xhigh');
  for (const prompt of ['動画学習', '3Dデザイン', 'Astrantia｜Iris強化とデザイン刷新']) {
    assert.equal(planRoute(gradeSession({ prompt }), { registry }).hold, 'studio_route_unavailable');
  }
  const withDsWorker = {
    ...registry,
    profiles: {
      ...registry.profiles,
      'pi-deepinfra-deepseek-flash-high': { pool: 'deepinfra-credit', harness: 'pi-deepinfra', model: 'deepseek-ai/DeepSeek-V4.1-Flash-1214', effort: 'high' },
      'pi-deepinfra-deepseek-flash-max': { pool: 'deepinfra-credit', harness: 'pi-deepinfra', model: 'deepseek-ai/DeepSeek-V4.1-Flash-1214', effort: 'max' },
    },
  };
  assert.equal(planRoute(gradeSession({ prompt: '実装とデバッグ' }), { registry: withDsWorker }).worker, 'pi-deepinfra-deepseek-flash-high');
  assert.equal(planRoute(gradeSession({ prompt: '3Dデザイン' }), { registry: withDsWorker }).hold, 'studio_route_unavailable');
  assert.equal(planRoute(gradeSession({ prompt: 'Astrantia｜3Dデザイン刷新' }), { registry }).hold, 'studio_route_unavailable');
  // Owner 2026-12-21: Astra is Design/Review/Adviser ONLY; implementation children use DS1214 High/Max.
  for (const [role, level] of [['advisor', 'xhigh'], ['adviser', 'xhigh']]) {
    assert.equal(planRoute({ domain: 'implementation', tier: 'M' }, { registry, isChild: true, role, parentProvider: 'pi-google' }).profile, `pi-gpt-6.3-astra-${level}`);
  }
  assert.equal(planRoute({ domain: 'implementation', tier: 'M' }, { registry: withDsWorker, isChild: true, role: 'worker', parentProvider: 'pi-google' }).profile, 'pi-deepinfra-deepseek-flash-high');
  assert.equal(planRoute({ domain: 'implementation', tier: 'Hard' }, { registry: withDsWorker, isChild: true, role: 'worker', parentProvider: 'pi-google' }).profile, 'pi-deepinfra-deepseek-flash-high');
  assert.equal(planRoute(gradeSession({ prompt: 'Astrantiaで動画編集' }), { registry, isChild: true, role: 'worker', parentProvider: 'pi-google' }).hold, 'studio_route_unavailable');
  assert.equal(planRoute(gradeSession({ prompt: 'review' }), { registry, isChild: true, role: 'reviewer', parentProvider: 'pi-google' }).profile, profile);
  assert.equal(planRoute(gradeSession({ prompt: 'review' }), { registry, isChild: true, role: 'reviewer', parentProvider: 'pi' }).profile, profile);
  assert.notEqual(planRoute(gradeSession({ prompt: 'review' }), { registry: { ...registry, pools: {} } }).profile, profile);
  assert.equal(typeof sessionOptionsFrom, 'function');
});

test('Neon launches general work and Studio holds without an Opus subscription', async t => {
  const dir = mkdtempSync(join(tmpdir(), 'astra-admission-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const profiles = [
    ...Object.entries(registry.profiles).filter(([id]) => id.startsWith('pi-gpt-6.3-astra-')).map(([id, p]) => ({ id, ...p, provider: 'pi' })),
    { id: 'helium-high', provider: 'antigravity', model: 'gemini-4-helium', effort: 'high' },
    { id: 'pi-helium-high', provider: 'pi-google', model: 'gemini-4-helium', effort: 'high' },
    { id: 'neon-high', provider: 'antigravity', model: 'gemini-4-neon', effort: 'high' },
    { id: 'neon-xhigh', provider: 'antigravity', model: 'gemini-4-neon', effort: 'xhigh' },
    { id: 'pi-neon-high', provider: 'pi-google', model: 'gemini-4-neon', effort: 'high' },
    { id: 'pi-neon-xhigh', provider: 'pi-google', model: 'gemini-4-neon', effort: 'xhigh' },
  ];
  const launches = [];
  const piPrimaryRegistry = {
    ...registry,
    availability: { ...registry.availability, piGoogle: { enabled: true } },
    dispatch: { googleRoute: { parent: 'pi-google' } },
  };
  const service = createSessionService({ homeCwd: dir, sessionStore: createSessionStore({ file: join(dir, 'sessions.json') }),
    choices: Object.assign(() => ({ profiles, switchProfiles: profiles }), { registry: () => piPrimaryRegistry }),
    quotaGate: async ({ profile: reqProfile }) => (
      reqProfile === 'helium-high' ? { decision: 'substitute', profile: 'pi-helium-high', reason: 'google_route_pi_primary' }
        : reqProfile === 'neon-high' ? { decision: 'substitute', profile: 'pi-neon-high', reason: 'google_route_pi_primary' }
          : reqProfile === 'neon-xhigh' ? { decision: 'substitute', profile: 'pi-neon-xhigh', reason: 'google_route_pi_primary' }
            : { decision: 'allow', profile: reqProfile }
    ),
    adapter: { create: async ({ profile }) => {
      launches.push(profile);
      return { sessionId: `work-${launches.length}`, requested: { ...profiles.find(p => p.id === profile), profile } };
    } },
  });
  const allowedProfiles = [...Object.keys(registry.profiles), 'neon-high', 'neon-xhigh'];
  for (const [prompt, expectedLaunch, expectedFlow] of [
    ['実装とデバッグ', 'pi-neon-high', null],
    ['セキュリティ監査', 'pi-neon-high', 'neon-high'],
    ['トレード分析', 'pi-neon-xhigh', null],
  ]) {
    const result = await service.createSession({ deviceId: 'test-owner', owner: true,
      body: { requestId: `neon-parent-${launches.length}`, prompt } });
    assert.equal(result.session.profile, expectedLaunch);
    if (expectedFlow) {
      assert.equal(routePackageProfile({ title: prompt, profile: 'neon-high' }, { allowedProfiles, claudeMax: false }).profile, expectedFlow);
    }
  }
  assert.deepEqual(launches, ['pi-neon-high', 'pi-neon-high', 'pi-neon-xhigh']);
  // Studio/Iris subagent still holds when Opus is unavailable.
  assert.equal(
    planRoute(gradeSession({ prompt: '動画編集' }), { registry: { ...registry, pools: {} }, isChild: true, parentProvider: 'pi-google' }).hold,
    'studio_route_unavailable',
  );
});

test('Dots → Routines is retired from Hortensia: no /v1/routines/dots route is mounted', () => {
  assert.equal(existsSync(new URL('../src/routes/dots-routines.mjs', import.meta.url)), false);
  const index = readFileSync(new URL('../src/routes/index.mjs', import.meta.url), 'utf8');
  assert.ok(!/routines\/dots|dotsRoutine/u.test(index));
});
