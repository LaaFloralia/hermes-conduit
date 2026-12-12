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

test('Neon, Hydrogen and Astra are selected for distinct tasks; no implicit Dots', () => {
  for (const [prompt, expected] of Object.entries({ '実装とデバッグ': profile, 'コードレビュー': profile,
    '動画学習': 'pi-gpt-6.3-astra-max', '3Dデザイン': 'pi-gpt-6.3-astra-max', 'トレード分析': 'pi-gpt-6.3-astra-max', '原稿の推敲': 'neon-high',
    '全体の統括': 'neon-high', '台帳整理': 'hydrogen-high' })) {
    const route = planRoute(gradeSession({ prompt }), { registry });
    assert.equal(route.profile, expected, prompt);
    assert.equal(route.worker, null);
  }
  for (const [role, level] of [['advisor', 'max'], ['adviser', 'max'], ['worker', 'high']]) {
    assert.equal(planRoute({ domain: 'implementation', tier: 'M' }, { registry, isChild: true, role, parentProvider: 'pi' }).profile, `pi-gpt-6.3-astra-${level}`);
  }
  assert.equal(planRoute(gradeSession({ prompt: 'review' }), { registry, isChild: true, role: 'reviewer', parentProvider: 'pi' }).profile, 'neon-xhigh');
  assert.notEqual(planRoute(gradeSession({ prompt: 'review' }), { registry: { ...registry, pools: {} } }).profile, profile);
  assert.equal(typeof sessionOptionsFrom, 'function');
});

test('Astra is admissible end to end and Studio production holds when Max is unavailable', async t => {
  const dir = mkdtempSync(join(tmpdir(), 'astra-admission-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const profiles = Object.entries(registry.profiles).map(([id, p]) => ({ id, ...p, provider: 'pi' }));
  const launches = [];
  const service = createSessionService({ homeCwd: dir, sessionStore: createSessionStore({ file: join(dir, 'sessions.json') }),
    choices: Object.assign(() => ({ profiles, switchProfiles: profiles }), { registry: () => registry }),
    quotaGate: async ({ profile }) => ({ decision: 'allow', profile }),
    adapter: { create: async ({ profile }) => {
      launches.push(profile);
      return { sessionId: `work-${launches.length}`, requested: { ...profiles.find(p => p.id === profile), profile } };
    } },
  });
  const max = 'pi-gpt-6.3-astra-max';
  const allowedProfiles = [...Object.keys(registry.profiles), 'neon-high'];
  for (const [prompt, expected] of [['実装とデバッグ', profile], ['Astrantiaで動画編集', max]]) {
    const result = await service.createSession({ deviceId: 'test-owner', owner: true,
      body: { requestId: `astra-auto-${launches.length}`, prompt } });
    assert.equal(result.session.profile, expected);
    assert.equal(routePackageProfile({ title: prompt, profile: 'neon-high' }, { allowedProfiles, claudeMax: false }).profile, expected);
  }
  assert.deepEqual(launches, [profile, max]);
  profiles.pop();
  await assert.rejects(service.createSession({ deviceId: 'test-owner', owner: true,
    body: { requestId: 'astra-hold-3', prompt: '動画生成' } }), { code: 'quota_exhausted' });
  assert.equal(launches.length, 2);
  assert.equal(planRoute(gradeSession({ prompt: '動画編集' }), { registry: { ...registry, pools: {} } }).hold, 'studio_route_unavailable');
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
