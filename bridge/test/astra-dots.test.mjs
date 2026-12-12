import assert from 'node:assert/strict';
import test from 'node:test';
import { dotsRoutineRoutes } from '../src/routes/dots-routines.mjs';
import { gradeSession, planRoute } from '../src/sessions/auto-router.mjs';
import { sessionOptionsFrom } from '../src/sessions/options.mjs';
import { routePackageProfile } from '../src/flow/routing.mjs';
import { createSessionService } from '../src/sessions/service.mjs';
import { createSessionStore } from '../src/sessions/store.mjs';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const profile = 'pi-gpt-6.3-astra-high';
const registry = {
  profiles: Object.fromEntries(['high', 'max'].map(e => [`pi-gpt-6.3-astra-${e}`, { pool: 'chatgpt-sub', harness: 'pi', model: 'gpt-6.3-astra', effort: e }])),
  pools: { 'chatgpt-sub': { status: 'active' } }, availability: { claudeMax: { enabled: false } },
};

test('Parent sessions default to Neon (Astrantia/Iris included); Astra High/Max reserved for subagents; no implicit Dots', () => {
  // Owner 2026-12-12: ALL parent sessions default to Neon (pi-neon-xhigh / pi-neon-high via Pi Google primary),
  // never forcing Astra onto the parent; chores stay hydrogen-high.
  for (const [prompt, expected] of Object.entries({
    '実装とデバッグ': 'neon-high',
    'コードレビュー': 'neon-high',
    '動画学習': 'neon-high',
    '3Dデザイン': 'neon-xhigh',
    'Astrantia｜Iris強化とWeb・映像・iPhoneアプリのデザイン刷新 3D': 'neon-xhigh',
    'トレード分析': 'neon-high',
    '原稿の推敲': 'neon-high',
    '全体の統括': 'neon-high',
    '台帳整理': 'hydrogen-high',
  })) {
    const route = planRoute(gradeSession({ prompt }), { registry });
    assert.equal(route.profile, expected, prompt);
    assert.equal(route.worker, null);
  }
  assert.equal(planRoute(gradeSession({ prompt: 'Astrantiaで動画編集' }), { registry }).advisor, 'pi-gpt-6.3-astra-max');
  // Subagents under native Google/Pi parents use strictly 2-choice Astra High/Max (or independent Neon reviewer for Pi parents).
  for (const [role, level] of [['advisor', 'max'], ['adviser', 'max'], ['worker', 'high']]) {
    assert.equal(planRoute({ domain: 'implementation', tier: 'M' }, { registry, isChild: true, role, parentProvider: 'pi-google' }).profile, `pi-gpt-6.3-astra-${level}`);
  }
  assert.equal(planRoute(gradeSession({ prompt: 'Astrantiaで動画編集' }), { registry, isChild: true, role: 'worker', parentProvider: 'pi-google' }).profile, 'pi-gpt-6.3-astra-max');
  assert.equal(planRoute(gradeSession({ prompt: 'review' }), { registry, isChild: true, role: 'reviewer', parentProvider: 'pi-google' }).profile, profile);
  assert.equal(planRoute(gradeSession({ prompt: 'review' }), { registry, isChild: true, role: 'reviewer', parentProvider: 'pi' }).profile, 'neon-xhigh');
  assert.notEqual(planRoute(gradeSession({ prompt: 'review' }), { registry: { ...registry, pools: {} } }).profile, profile);
  assert.equal(typeof sessionOptionsFrom, 'function');
});

test('Parent Astrantia/Iris launches on Pi Neon while Studio subagent holds when Astra Max is unavailable', async t => {
  const dir = mkdtempSync(join(tmpdir(), 'astra-admission-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const profiles = [
    ...Object.entries(registry.profiles).map(([id, p]) => ({ id, ...p, provider: 'pi' })),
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
      reqProfile === 'neon-high' ? { decision: 'substitute', profile: 'pi-neon-high', reason: 'google_route_pi_primary' }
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
    ['実装とデバッグ', 'pi-neon-high', 'neon-high'],
    ['Astrantiaで3D動画編集', 'pi-neon-xhigh', 'neon-xhigh'],
  ]) {
    const result = await service.createSession({ deviceId: 'test-owner', owner: true,
      body: { requestId: `neon-parent-${launches.length}`, prompt } });
    assert.equal(result.session.profile, expectedLaunch);
    assert.equal(routePackageProfile({ title: prompt, profile: 'neon-high' }, { allowedProfiles, claudeMax: false }).profile, expectedFlow);
  }
  assert.deepEqual(launches, ['pi-neon-high', 'pi-neon-xhigh']);
  // Studio/Iris subagent still holds when Astra Max is unavailable.
  assert.equal(
    planRoute(gradeSession({ prompt: '動画編集' }), { registry: { ...registry, pools: {} }, isChild: true, parentProvider: 'pi-google' }).hold,
    'studio_route_unavailable',
  );
});

test('Dots schedules use Work; no ambient context, duplicates, unrelated job mutation or offline delivery', async () => {
  const store = [{ id: '00000000', name: 'other', prompt: 'protected', target: { config: { provider: 'pi' } } }];
  let online = true;
  const engine = { listJobs: async () => store, listProviders: async () => [{ id: 'dots', available: online }],
    getJob: async id => store.find(j => j.id === id), createJob: async j => store.push({ ...j, status: 'active' }),
    pauseJob: async id => { store.find(j => j.id === id).status = 'paused'; },
    resumeJob: async id => { store.find(j => j.id === id).status = 'active'; } };
  const routes = dotsRoutineRoutes({ connect: async () => ({ engine, close: async () => {} }) });
  assert.ok(routes.every(r => r.auth));
  assert.equal(routes[1].scope, 'sessions:write');
  const post = body => routes[1].handler({ device: { id: 'fixture' }, rawBody: Buffer.from(JSON.stringify(body)) });
  const request = { name: 'test', prompt: 'Summarize public reports.', time: '09:05', weekdays: true };
  for (const patch of [{ prompt: '機密' }, { time: '25:20' }, { config: {} }, { id: '00000000' }]) await assert.rejects(post({ ...request, ...patch }));
  await assert.rejects(post({ id: '00000000', active: false }));
  await post(request);
  const reply = await post(request);
  assert.equal(store.length, 2);
  assert.equal(store[1].cadence.expression, '5 9 * * 1-5');
  assert.equal(store[1].target.config.provider, 'dots');
  assert.equal(store[1].prompt, request.prompt);
  assert.equal(reply.data.items.length, 1);
  assert.ok(!JSON.stringify(reply).includes(request.prompt));
  online = false;
  const id = store[1].id;
  await post({ id, active: false });
  await assert.rejects(post({ id, active: true }));
  await assert.rejects(post({ ...request, time: '08:00' }));
  assert.equal(store[1].status, 'paused');
  assert.equal(store.length, 2);
});
