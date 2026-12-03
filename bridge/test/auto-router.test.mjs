import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { TIERS, planRoute, gradeSession, raiseGrade, admitRoute, isStandingProfile } from '../src/sessions/auto-router.mjs';
import { quotaBlockedError } from '../src/sessions/quota-gate.mjs';
import { createSessionService } from '../src/sessions/service.mjs';
import { createSessionStore } from '../src/sessions/store.mjs';

const matrix = {
  architecture: ['hydrogen-medium', 'opus-medium', 'neon-high', 'neon-xhigh', 'neon-xhigh'],
  implementation: ['hydrogen-medium', 'opus-medium', 'neon-high', 'neon-xhigh', 'neon-xhigh'],
  design: ['opus-medium', 'opus-medium', 'opus-high', 'opus-high', 'opus-xhigh'],
  japanese: ['hydrogen-low', 'hydrogen-high', 'neon-high', 'neon-xhigh', 'neon-xhigh'],
  research: ['hydrogen-medium', 'neon-medium', 'neon-high', 'neon-xhigh', 'neon-xhigh'],
  security: ['sonnet-medium', 'opus-medium', 'neon-high', 'neon-xhigh', 'neon-xhigh'],
  routine: ['routine_code_only', 'hydrogen-medium', 'hydrogen-high', 'routine_parent_review', 'routine_parent_review'],
};

test('all 35 standing cells avoid retired providers, preserve visual lanes, and hold run-like complex routines', () => {
  for (const [domain, expected] of Object.entries(matrix)) {
    assert.deepEqual(TIERS.map((tier) => {
      const plan = planRoute({ domain, tier });
      if (plan.hold) return plan.hold;
      assert.ok(isStandingProfile(plan.profile));
      assert.ok(!plan.fallback || isStandingProfile(plan.fallback));
      assert.ok(!plan.advisor || isStandingProfile(plan.advisor));
      if (domain === 'design') assert.equal(plan.fallback, null);
      return plan.profile;
    }), expected);
  }
  assert.equal(planRoute({ tier: 'M', domain: 'design' }, { isChild: true, parentProvider: 'antigravity' }).hold, 'child_transport_unavailable');
  assert.equal(planRoute({ tier: 'L', domain: 'implementation' }, { isChild: true, parentProvider: 'claude' }).profile, 'sonnet-high');
  assert.equal(planRoute({ tier: 'L', domain: 'implementation' }, { isChild: true, parentProvider: 'pi-refuseless' }).hold, 'child_transport_unavailable');
});

test('deterministic grading distinguishes risk floor, multi-surface and domain; D1 sends features only and can only raise', async () => {
  assert.deepEqual(gradeSession({ prompt: 'patch x.swift' }), { tier: 'S', domain: 'implementation', risk: [], surfaces: 1, migration: false, ambiguous: false });
  assert.equal(gradeSession({ prompt: 'Architecture migration across a.py b.py c.py d.py' }).tier, 'Hard');
  const floor = gradeSession({ prompt: 'review credential access control for SECRET_PROJECT' });
  assert.equal(floor.tier, 'Hard');
  assert.equal(floor.domain, 'security');
  assert.deepEqual(floor.risk, ['auth']);
  const answer = ({ tier = 'S', risk = 'none', confidence = .9, model = 'd1.2-ultra' } = {}) => ({ provider: 'd1', model,
    answers: { tier: { choice: tier, confidence }, risk: { choice: risk, confidence } } });
  assert.deepEqual(await raiseGrade(floor, { decider: async (input) => {
    assert.deepEqual(input.state, floor);
    assert.doesNotMatch(JSON.stringify(input), /SECRET_PROJECT/);
    return answer();
  } }), floor);
  const raised = await raiseGrade(floor, { decider: async () => answer({ tier: 'Critical', risk: 'money' }) });
  assert.deepEqual([raised.tier, raised.risk], ['Critical', ['auth', 'money']]);
  for (const decider of [async () => answer({ tier: 'Critical', confidence: .84 }), async () => answer({ tier: 'Critical', model: 'bad' }),
    async () => { throw new Error('unavailable'); }, () => new Promise(() => {})]) {
    assert.deepEqual(await raiseGrade(floor, { decider, timeoutMs: 15 }), floor);
  }
});

test('one cross-subscription fallback checks the alternate independently; refusal, unknown and timeout never fall through', async () => {
  const plan = planRoute({ tier: 'Hard', domain: 'implementation' });
  const offered = (id) => ({ id });
  const raw = { schema: 'laa.quota-gate.v1' };
  const seen = [];
  const alternate = await admitRoute(plan, { offered, quotaError: quotaBlockedError, check: async (id) => {
    seen.push(id);
    return id === plan.profile ? { decision: 'substitute', profile: 'pi-api-neon-high', reason: 'agy_gemini_exhausted', raw } : { decision: 'allow' };
  } });
  assert.deepEqual(seen, ['neon-xhigh', 'opus-high']);
  assert.equal(alternate.offered.id, 'opus-high');
  assert.equal(alternate.substitution.requestedProfile, 'neon-xhigh');
  for (const reason of ['rule_g_violation', 'invalid_json', 'timeout_or_error', 'agy_gemini_unreadable', 'provider_refusal']) {
    const checked = [];
    await assert.rejects(admitRoute(plan, { offered, quotaError: quotaBlockedError, check: async (id) => {
      checked.push(id);
      return { decision: 'block', reason, raw };
    } }), { code: 'quota_exhausted' });
    assert.deepEqual(checked, ['neon-xhigh']);
  }
});

test('intake honors explicit pins and stored parent identity; automatic retry reuses the original admission', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'auto-route-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const profiles = [
    { id: 'hydrogen-medium', provider: 'antigravity', model: 'gemini-4-hydrogen', effort: 'medium' },
    { id: 'sonnet-medium', provider: 'claude', model: 'claude-sonnet-5-5', effort: 'medium' },
    { id: 'opus-medium', provider: 'claude', model: 'claude-opus-5-5', effort: 'medium' },
  ];
  const checked = [], launched = [];
  const pin = { id: 'project-one', defaultProfile: 'opus-medium' };
  const service = createSessionService({ homeCwd: dir,
    sessionStore: createSessionStore({ file: join(dir, 'sessions.json') }),
    findProject: (id) => id === pin.id ? pin : null,
    choices: () => ({ profiles, switchProfiles: profiles }),
    quotaGate: async (settings) => { checked.push(settings); return { decision: 'allow' }; },
    adapter: { supportsParent: true, create: async (request) => {
      launched.push(request);
      return { sessionId: `work-${launched.length}`, requested: { ...profiles.find((choice) => choice.id === request.profile), profile: request.profile } };
    } },
  });
  const create = (body) => service.createSession({ body: { prompt: 'patch x.mjs', ...body }, deviceId: 'test-owner', owner: true });
  const unpinned = await create({ requestId: 'first' });
  assert.equal(unpinned.session.profile, 'hydrogen-medium');
  assert.equal(unpinned.session.autoRoute.tier, 'S');
  assert.equal((await create({ requestId: 'first' })).created, false);
  await assert.rejects(create({ requestId: 'first', profile: 'hydrogen-medium' }), { code: 'request_id_conflict' });
  const parent = await create({ requestId: 'project-parent', projectId: pin.id });
  assert.equal(parent.session.profile, 'opus-medium');
  assert.equal(parent.session.autoRoute, undefined);
  const explicit = await create({ requestId: 'explicit', profile: 'sonnet-medium' });
  assert.equal(explicit.session.profile, 'sonnet-medium');
  const child = await create({ requestId: 'child', parentId: parent.session.id, profile: 'sonnet-medium' });
  assert.equal(child.session.parentId, parent.session.id);
  assert.deepEqual(checked.at(-1), { profile: 'sonnet-medium', role: 'coding-child', isChild: true, parentProvider: 'claude', parentAgentId: 'work-2' });
  assert.equal(launched.at(-1).parentAgentId, 'work-2');
});
