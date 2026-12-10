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
  architecture: ['agy-opus-medium', 'agy-opus-medium', 'neon-high', 'neon-xhigh', 'neon-xhigh'],
  implementation: ['agy-opus-medium', 'agy-opus-medium', 'neon-high', 'neon-xhigh', 'neon-xhigh'],
  design: ['agy-opus-medium', 'neon-high', 'neon-high', 'neon-xhigh', 'neon-xhigh'],
  japanese: ['hydrogen-low', 'hydrogen-high', 'neon-high', 'neon-xhigh', 'neon-xhigh'],
  research: ['hydrogen-medium', 'neon-medium', 'neon-high', 'neon-xhigh', 'neon-xhigh'],
  security: ['sonnet-medium', 'agy-opus-medium', 'neon-high', 'neon-xhigh', 'neon-xhigh'],
  routine: ['routine_code_only', 'hydrogen-medium', 'hydrogen-high', 'routine_parent_review', 'routine_parent_review'],
};

const advisorMatrix = {
  architecture: [null, 'neon-high', 'opus-high', 'mythos-high', 'mythos-high'],
  implementation: [null, null, 'opus-high', 'mythos-high', 'mythos-high'],
  design: [null, null, 'mythos-high', 'mythos-high', 'mythos-high'],
  japanese: [null, null, 'opus-medium', 'mythos-high', 'mythos-high'],
  research: [null, null, 'opus-medium', 'mythos-high', 'mythos-high'],
  security: [null, 'neon-high', 'opus-high', 'mythos-high', 'mythos-high'],
  routine: [null, null, null, null, null],
};

test('all 35 standing cells match the 2026-12-06 matrix, preserve visual lanes, and hold run-like complex routines', () => {
  for (const [domain, expected] of Object.entries(matrix)) {
    assert.deepEqual(TIERS.map((tier) => {
      const plan = planRoute({ domain, tier });
      if (plan.hold) return plan.hold;
      assert.ok(isStandingProfile(plan.profile));
      assert.ok(!plan.fallback || isStandingProfile(plan.fallback));
      assert.ok(!plan.advisor || isStandingProfile(plan.advisor));
      if (domain === 'design' && tier !== 'S') assert.equal(plan.fallback, null);
      return plan.profile;
    }), expected);
    assert.deepEqual(TIERS.map((tier) => planRoute({ domain, tier }).advisor), advisorMatrix[domain]);
  }
  // Visual children follow difficulty tier: S/M/L -> opus-medium / neon-high; Hard/Critical -> opus-high / neon-xhigh.
  for (const tier of TIERS) {
    const hardVisual = TIERS.indexOf(tier) >= 3;
    assert.deepEqual(planRoute({ tier, domain: 'design' }, { isChild: true, parentProvider: 'claude' }), { profile: hardVisual ? 'opus-high' : 'opus-medium', fallback: null, worker: null, advisor: null });
    for (const parentProvider of ['antigravity', 'laa-agy']) {
      assert.deepEqual(planRoute({ tier, domain: 'design' }, { isChild: true, parentProvider }), { profile: hardVisual ? 'neon-xhigh' : 'neon-high', fallback: null, worker: null, advisor: null });
    }
  }
  // Non-visual children: Opus Medium (Hard+ -> High) under Claude; agy-opus -> opus fallback under Google.
  for (const tier of ['S', 'M', 'L']) {
    assert.deepEqual(planRoute({ tier, domain: 'implementation' }, { isChild: true, parentProvider: 'claude' }), { profile: 'opus-medium', fallback: null, worker: null, advisor: null });
    assert.deepEqual(planRoute({ tier, domain: 'implementation' }, { isChild: true, parentProvider: 'antigravity' }), { profile: 'agy-opus-medium', fallback: 'opus-medium', worker: null, advisor: null });
  }
  for (const tier of ['Hard', 'Critical']) {
    assert.deepEqual(planRoute({ tier, domain: 'implementation' }, { isChild: true, parentProvider: 'claude' }), { profile: 'opus-high', fallback: null, worker: null, advisor: null });
    assert.deepEqual(planRoute({ tier, domain: 'implementation' }, { isChild: true, parentProvider: 'laa-agy' }), { profile: 'agy-opus-high', fallback: 'opus-high', worker: null, advisor: null });
  }
  assert.equal(planRoute({ tier: 'L', domain: 'implementation' }, { isChild: true, parentProvider: 'claude', role: 'advisor' }).hold, 'child_transport_unavailable');
  assert.equal(planRoute({ tier: 'L', domain: 'design' }, { isChild: true, parentProvider: 'antigravity', role: 'advisor' }).hold, 'child_transport_unavailable');
  assert.equal(planRoute({ tier: 'L', domain: 'implementation' }, { isChild: true, parentProvider: 'pi-refuseless' }).hold, 'child_transport_unavailable');
});

test('every domain x tier x (parent, Claude child, Google child) never yields Mythos or manual profiles as profile or fallback', () => {
  const manualBlocked = new Set(['mythos-high', 'opus-xhigh', 'neon-orchestrator']);
  const modes = [
    {},
    { isChild: true, parentProvider: 'claude' },
    { isChild: true, parentProvider: 'antigravity' },
    { isChild: true, parentProvider: 'laa-agy' },
  ];
  for (const domain of Object.keys(matrix)) {
    for (const tier of TIERS) {
      for (const opts of modes) {
        const plan = planRoute({ domain, tier }, opts);
        if (plan.hold) continue;
        assert.ok(isStandingProfile(plan.profile), `${domain}/${tier} profile=${plan.profile}`);
        assert.ok(!plan.profile.startsWith('mythos-'), `${domain}/${tier} yielded Mythos profile`);
        assert.ok(!manualBlocked.has(plan.profile), `${domain}/${tier} yielded manual profile ${plan.profile}`);
        if (plan.fallback) {
          assert.ok(isStandingProfile(plan.fallback), `${domain}/${tier} fallback=${plan.fallback}`);
          assert.ok(!plan.fallback.startsWith('mythos-'), `${domain}/${tier} yielded Mythos fallback`);
          assert.ok(!manualBlocked.has(plan.fallback), `${domain}/${tier} yielded manual fallback ${plan.fallback}`);
        }
      }
    }
  }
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
  // flow-grade is record-only shadow (d1-purposes.json): a confident D1 answer is logged, never applied.
  const records = [];
  const kept = await raiseGrade(floor, { decider: async () => answer({ tier: 'Critical', risk: 'money' }), record: (e) => records.push(e) });
  assert.deepEqual(kept, floor);
  assert.equal(kept, floor, 'the deterministic floor object is returned as is');
  assert.equal(records.length, 1);
  assert.deepEqual({ ...records[0], at: 0, ms: 0 }, { at: 0, ms: 0, purpose: 'flow-grade', mode: 'shadow', recordOnly: true,
    mayGate: false, applied: false, floorTier: 'Hard', floorRisk: ['auth'], suggestedTier: 'Critical', suggestedRisk: 'money', reason: 'ok' });
  assert.doesNotMatch(JSON.stringify(records), /SECRET_PROJECT|credential/);
  for (const [decider, reason] of [[async () => answer({ tier: 'Critical', confidence: .84 }), 'low_confidence'],
    [async () => answer({ tier: 'Critical', model: 'bad' }), 'provider_mismatch'],
    [async () => { throw new Error('unavailable'); }, 'error'], [() => new Promise(() => {}), 'timeout']]) {
    const seen = [];
    assert.deepEqual(await raiseGrade(floor, { decider, timeoutMs: 15, record: (e) => seen.push(e) }), floor);
    assert.equal(seen[0].reason, reason);
    assert.equal(seen[0].suggestedTier, null);
  }
  // A failing recorder never changes the route either.
  assert.deepEqual(await raiseGrade(floor, { decider: async () => answer({ tier: 'Critical' }), record: () => { throw new Error('disk'); } }), floor);
});

test('LAA_BRIDGE_D1_FLOW_GRADE=1 never overrides tier or risk (record-only shadow)', async () => {
  const saved = process.env.LAA_BRIDGE_D1_FLOW_GRADE;
  process.env.LAA_BRIDGE_D1_FLOW_GRADE = '1';
  try {
    const floor = gradeSession({ prompt: 'patch x.swift' });
    const records = [];
    const result = await raiseGrade(floor, { record: (e) => records.push(e),
      decider: async () => ({ provider: 'd1', model: 'd1.2-ultra',
        answers: { tier: { choice: 'Critical', confidence: 1 }, risk: { choice: 'trade', confidence: 1 } } }) });
    assert.deepEqual([result.tier, result.risk], ['S', []]);
    assert.equal(records[0].suggestedTier, 'Critical');
    assert.equal(records[0].applied, false);
  } finally {
    if (saved === undefined) delete process.env.LAA_BRIDGE_D1_FLOW_GRADE; else process.env.LAA_BRIDGE_D1_FLOW_GRADE = saved;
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

  // Google-parent non-visual child takes the Claude-subscription fallback on agy_3p_exhausted.
  for (const [tier, primary, fb] of [['M', 'agy-opus-medium', 'opus-medium'], ['Hard', 'agy-opus-high', 'opus-high']]) {
    const childPlan = planRoute({ tier, domain: 'implementation' }, { isChild: true, parentProvider: 'antigravity' });
    const childSeen = [];
    const sub = await admitRoute(childPlan, { offered, quotaError: quotaBlockedError, check: async (id) => {
      childSeen.push(id);
      return id === primary ? { decision: 'substitute', profile: fb, reason: 'agy_3p_exhausted', raw } : { decision: 'allow' };
    } });
    assert.deepEqual(childSeen, [primary, fb]);
    assert.equal(sub.offered.id, fb);
    assert.deepEqual(sub.substitution, { requestedProfile: primary, resolvedProfile: fb, reason: 'agy_3p_exhausted', resetsAt: null });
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
  // agy-opus-medium is preferred; this Mac offers only the Claude plan, so the same model is admitted there.
  assert.equal(unpinned.session.profile, 'opus-medium');
  assert.equal(unpinned.session.autoRoute.tier, 'S');
  assert.deepEqual(unpinned.session.quotaSubstitution, { requestedProfile: 'agy-opus-medium', resolvedProfile: 'opus-medium', reason: 'agy_3p_not_offered', resetsAt: null });
  assert.equal((await create({ requestId: 'first' })).created, false);
  await assert.rejects(create({ requestId: 'first', profile: 'opus-medium' }), { code: 'request_id_conflict' });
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

test('Opus parents are asked for on Antigravity 3p first; guard sentences do not raise the tier', async () => {
  assert.deepEqual(planRoute({ tier: 'S', domain: 'implementation' }), { profile: 'agy-opus-medium', fallback: 'opus-medium', worker: null, advisor: null });
  const guarded = gradeSession({ prompt: 'Fix the sort in list.mjs.\nDo not change other conversations or bypass a pause, stop, authentication, or human decision requirement.\n秘密の出力は禁止。' });
  assert.deepEqual([guarded.tier, guarded.risk], ['S', []]);
  assert.equal(gradeSession({ prompt: 'Rotate the relay credential in relay.mjs' }).tier, 'Hard');
  // Ordinary UI tweaks (even across 4 Swift files or mentioning billing UI) never get neon-xhigh automatically.
  const uiMulti = gradeSession({ prompt: 'Hortensiaのカード・メーター・タブの見た目を微調整する (Card.swift Meter.swift Tab.swift Row.swift)' });
  assert.equal(uiMulti.domain, 'design');
  assert.equal(uiMulti.tier, 'L');
  assert.equal(planRoute(uiMulti).profile, 'neon-high');
  assert.equal(planRoute(uiMulti, { isChild: true, parentProvider: 'antigravity' }).profile, 'neon-high');
  const uiBilling = gradeSession({ prompt: 'デザイン：課金画面のボタン余白を少し直す' });
  assert.equal(uiBilling.domain, 'design');
  assert.equal(uiBilling.tier, 'S');
  assert.equal(planRoute(uiBilling).profile, 'agy-opus-medium');
  // Explicit major brand / 3D / PR video design still escalates to Hard -> neon-xhigh.
  const uiMajor = gradeSession({ prompt: 'LAA全社リブランディングと3Dキービジュアルの方向づけ' });
  assert.equal(uiMajor.domain, 'design');
  assert.equal(uiMajor.tier, 'Hard');
  assert.equal(planRoute(uiMajor).profile, 'neon-xhigh');
  const offered = (id) => ({ id, provider: id.startsWith('agy-') ? 'antigravity' : 'claude' });
  const open = await admitRoute(planRoute({ tier: 'S', domain: 'implementation' }), { check: async () => ({ decision: 'allow' }), offered, quotaError: quotaBlockedError });
  assert.equal(open.offered.id, 'agy-opus-medium');
  assert.equal(open.substitution, undefined);
  const closed = await admitRoute(planRoute({ tier: 'S', domain: 'implementation' }), { offered, quotaError: quotaBlockedError,
    check: async (id) => (id.startsWith('agy-') ? { decision: 'block', reason: 'agy_3p_exhausted', raw: { schema: 'laa.quota-gate.v1' } } : { decision: 'allow' }) });
  assert.equal(closed.offered.id, 'opus-medium');
  assert.equal(closed.substitution.reason, 'agy_3p_exhausted');
});
