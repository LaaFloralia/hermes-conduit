import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { TIERS, planRoute as resolvePlan, gradeSession, raiseGrade, admitRoute, isStandingProfile } from '../src/sessions/auto-router.mjs';
// The Google-only matrix must still work when Astra is not contracted.
// The mixed subscription matrix is exercised by astra-dots.test.mjs.
const googleOnly = { availability: { claudeMax: { enabled: false } }, pools: {} };
const planRoute = (grade, options = {}) => resolvePlan(grade, { registry: googleOnly, ...options });
import { checkQuotaGate, quotaBlockedError } from '../src/sessions/quota-gate.mjs';
import { createSessionService } from '../src/sessions/service.mjs';
import { createSessionStore } from '../src/sessions/store.mjs';

const matrix = {
  architecture: ['hydrogen-high', 'hydrogen-high', 'neon-high', 'neon-xhigh', 'neon-xhigh'],
  implementation: ['hydrogen-high', 'hydrogen-high', 'neon-high', 'neon-xhigh', 'neon-xhigh'],
  design: ['hydrogen-high', 'neon-high', 'neon-high', 'neon-xhigh', 'neon-xhigh'],
  japanese: ['hydrogen-low', 'hydrogen-high', 'neon-high', 'neon-xhigh', 'neon-xhigh'],
  research: ['hydrogen-medium', 'neon-medium', 'neon-high', 'neon-xhigh', 'neon-xhigh'],
  security: ['hydrogen-medium', 'hydrogen-high', 'neon-high', 'neon-xhigh', 'neon-xhigh'],
  routine: ['routine_code_only', 'hydrogen-medium', 'hydrogen-high', 'routine_parent_review', 'routine_parent_review'],
};

const advisorMatrix = {
  architecture: [null, 'neon-high', 'neon-xhigh', 'neon-xhigh', 'neon-xhigh'],
  implementation: [null, null, 'neon-xhigh', 'neon-xhigh', 'neon-xhigh'],
  design: [null, null, 'neon-xhigh', 'neon-xhigh', 'neon-xhigh'],
  japanese: [null, null, 'neon-xhigh', 'neon-xhigh', 'neon-xhigh'],
  research: [null, null, 'neon-xhigh', 'neon-xhigh', 'neon-xhigh'],
  security: [null, 'neon-high', 'neon-xhigh', 'neon-xhigh', 'neon-xhigh'],
  routine: [null, null, null, null, null],
};

test('all 35 standing cells match the 2026-12-11 Opus-free matrix, preserve visual lanes, and hold run-like complex routines', () => {
  for (const [domain, expected] of Object.entries(matrix)) {
    assert.deepEqual(TIERS.map((tier) => {
      const plan = planRoute({ domain, tier });
      if (plan.hold) return plan.hold;
      assert.ok(isStandingProfile(plan.profile));
      assert.ok(!plan.fallback || isStandingProfile(plan.fallback));
      assert.ok(!plan.advisor || isStandingProfile(plan.advisor) || plan.advisor === 'mythos-high');
      if (domain === 'design' && tier !== 'S') assert.equal(plan.fallback, null);
      return plan.profile;
    }), expected);
    assert.deepEqual(TIERS.map((tier) => planRoute({ domain, tier }).advisor), advisorMatrix[domain]);
  }
  // Children under Claude parent hold (Opus retired + Rule G); children under Antigravity stay on Neon/Hydrogen.
  for (const tier of TIERS) {
    const hardVisual = TIERS.indexOf(tier) >= 3;
    assert.equal(planRoute({ tier, domain: 'design' }, { isChild: true, parentProvider: 'claude' }).hold, 'child_transport_unavailable');
    for (const parentProvider of ['antigravity', 'laa-agy']) {
      assert.deepEqual(planRoute({ tier, domain: 'design' }, { isChild: true, parentProvider }), { profile: hardVisual ? 'neon-xhigh' : 'neon-high', fallback: null, worker: null, advisor: null });
    }
  }
  for (const tier of ['S', 'M', 'L']) {
    assert.equal(planRoute({ tier, domain: 'implementation' }, { isChild: true, parentProvider: 'claude' }).hold, 'child_transport_unavailable');
    assert.deepEqual(planRoute({ tier, domain: 'implementation' }, { isChild: true, parentProvider: 'antigravity' }), { profile: 'hydrogen-high', fallback: 'hydrogen-medium', worker: null, advisor: null });
  }
  for (const tier of ['Hard', 'Critical']) {
    assert.equal(planRoute({ tier, domain: 'implementation' }, { isChild: true, parentProvider: 'claude' }).hold, 'child_transport_unavailable');
    assert.deepEqual(planRoute({ tier, domain: 'implementation' }, { isChild: true, parentProvider: 'laa-agy' }), { profile: 'neon-high', fallback: 'hydrogen-high', worker: null, advisor: null });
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
  const answer = ({ tier = 'S', risk = 'none', confidence = .9, model = 'd1.3-ultra' } = {}) => ({ provider: 'd1', model,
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
    [async () => answer({ tier: 'Critical', model: 'd1.2-ultra' }), 'provider_mismatch'],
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
      decider: async () => ({ provider: 'd1', model: 'd1.3-ultra',
        answers: { tier: { choice: 'Critical', confidence: 1 }, risk: { choice: 'trade', confidence: 1 } } }) });
    assert.deepEqual([result.tier, result.risk], ['S', []]);
    assert.equal(records[0].suggestedTier, 'Critical');
    assert.equal(records[0].applied, false);
  } finally {
    if (saved === undefined) delete process.env.LAA_BRIDGE_D1_FLOW_GRADE; else process.env.LAA_BRIDGE_D1_FLOW_GRADE = saved;
  }
});

test('one fallback checks the alternate independently; refusal, unknown and timeout never fall through', async () => {
  const plan = planRoute({ tier: 'Hard', domain: 'implementation' });
  const offered = (id) => ({ id });
  const raw = { schema: 'laa.quota-gate.v1' };
  const seen = [];
  const alternate = await admitRoute(plan, { offered, quotaError: quotaBlockedError, check: async (id) => {
    seen.push(id);
    return id === plan.profile ? { decision: 'substitute', profile: 'pi-api-neon-high', reason: 'agy_gemini_exhausted', raw } : { decision: 'allow' };
  } });
  assert.deepEqual(seen, ['neon-xhigh', 'hydrogen-high']);
  assert.equal(alternate.offered.id, 'hydrogen-high');
  assert.equal(alternate.substitution.requestedProfile, 'neon-xhigh');
  for (const reason of ['rule_g_violation', 'invalid_json', 'timeout_or_error', 'agy_gemini_unreadable', 'provider_refusal']) {
    const checked = [];
    await assert.rejects(admitRoute(plan, { offered, quotaError: quotaBlockedError, check: async (id) => {
      checked.push(id);
      return { decision: 'block', reason, raw };
    } }), { code: 'quota_exhausted' });
    assert.deepEqual(checked, ['neon-xhigh']);
  }

  // Google-parent non-visual child uses Hydrogen/Neon fallback (never Claude Opus).
  for (const [tier, primary, fb] of [['M', 'hydrogen-high', 'hydrogen-medium'], ['Hard', 'neon-high', 'hydrogen-high']]) {
    const childPlan = planRoute({ tier, domain: 'implementation' }, { isChild: true, parentProvider: 'antigravity' });
    const childSeen = [];
    const sub = await admitRoute(childPlan, { offered, quotaError: quotaBlockedError, check: async (id) => {
      childSeen.push(id);
      return id === primary ? { decision: 'substitute', profile: fb, reason: 'agy_gemini_exhausted', raw } : { decision: 'allow' };
    } });
    assert.deepEqual(childSeen, [primary, fb]);
    assert.equal(sub.offered.id, fb);
    assert.deepEqual(sub.substitution, { requestedProfile: primary, resolvedProfile: fb, reason: 'agy_gemini_exhausted', resetsAt: null });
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
    choices: Object.assign(() => ({ profiles, switchProfiles: profiles }), { registry: () => googleOnly }),
    quotaGate: async (settings) => { checked.push(settings); return { decision: 'allow' }; },
    adapter: { supportsParent: true, create: async (request) => {
      launched.push(request);
      return { sessionId: `work-${launched.length}`, requested: { ...profiles.find((choice) => choice.id === request.profile), profile: request.profile } };
    } },
  });
  const create = (body) => service.createSession({ body: { prompt: 'patch x.mjs', ...body }, deviceId: 'test-owner', owner: true });
  const unpinned = await create({ requestId: 'first' });
  // hydrogen-high is preferred for S implementation; when only hydrogen-medium is offered, fallback admits hydrogen-medium.
  assert.equal(unpinned.session.profile, 'hydrogen-medium');
  assert.equal(unpinned.session.autoRoute.tier, 'S');
  assert.equal(unpinned.session.quotaSubstitution.requestedProfile, 'hydrogen-high');
  assert.equal(unpinned.session.quotaSubstitution.resolvedProfile, 'hydrogen-medium');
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

test('Simple tasks route to Hydrogen High with Hydrogen Medium fallback; guard sentences do not raise the tier', async () => {
  assert.deepEqual(planRoute({ tier: 'S', domain: 'implementation' }), { profile: 'hydrogen-high', fallback: 'hydrogen-medium', worker: null, advisor: null });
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
  assert.equal(planRoute(uiBilling).profile, 'hydrogen-high');
  // Explicit major brand / 3D / PR video design still escalates to Hard -> neon-xhigh.
  const uiMajor = gradeSession({ prompt: 'LAA全社リブランディングと3Dキービジュアルの方向づけ' });
  assert.equal(uiMajor.domain, 'design');
  assert.equal(uiMajor.tier, 'Hard');
  assert.equal(planRoute(uiMajor).hold, 'studio_route_unavailable');
  const offered = (id) => ({ id, provider: 'antigravity' });
  const open = await admitRoute(planRoute({ tier: 'S', domain: 'implementation' }), { check: async () => ({ decision: 'allow' }), offered, quotaError: quotaBlockedError });
  assert.equal(open.offered.id, 'hydrogen-high');
  assert.equal(open.substitution, undefined);
  const closed = await admitRoute(planRoute({ tier: 'S', domain: 'implementation' }), { offered, quotaError: quotaBlockedError,
    check: async (id) => (id === 'hydrogen-high' ? { decision: 'block', reason: 'agy_gemini_exhausted', raw: { schema: 'laa.quota-gate.v1' } } : { decision: 'allow' }) });
  assert.equal(closed.offered.id, 'hydrogen-medium');
  assert.equal(closed.substitution.reason, 'agy_gemini_exhausted');
});

test('Pi Google primary routing admits google_route_pi_primary substitution and flags confidential sessions', async () => {
  const { isStandingProfile, isConfidentialSession } = await import('../src/sessions/auto-router.mjs');
  const piReg = { availability: { piGoogle: { enabled: true }, claudeMax: { enabled: true } }, dispatch: { googleRoute: { parent: 'pi-google', child: 'pi-google', routine: 'pi-google' } } };
  const agyReg = { availability: { piGoogle: { enabled: true }, claudeMax: { enabled: true } }, dispatch: { googleRoute: { parent: 'antigravity', child: 'antigravity', routine: 'antigravity' } } };
  assert.equal(isStandingProfile('pi-neon-high', { registry: piReg }), true);
  assert.equal(isStandingProfile('pi-neon-xhigh', { registry: piReg }), true);
  assert.equal(isStandingProfile('pi-hydrogen-high', { registry: piReg }), true);
  assert.equal(isStandingProfile('pi-neon-high', { registry: agyReg }), false);

  assert.equal(isConfidentialSession({ prompt: 'Update /Users/laa/Brain/Memory/decisions.md' }), true);
  assert.equal(isConfidentialSession({ scope: 'hq/owner/profile.md' }), true);
  assert.equal(isConfidentialSession({ purpose: 'Monthly CFO tax reconciliation (確定申告)' }), true);
  assert.equal(isConfidentialSession({ prompt: 'Refactor bridge routing. Never touch Brain/ or credentials.' }), false);

  const offered = (id) => ({ id, provider: id.startsWith('pi-') ? 'pi-google' : 'antigravity' });
  const piPlan = planRoute({ tier: 'M', domain: 'implementation' });
  const admitted = await admitRoute(piPlan, {
    offered,
    quotaError: quotaBlockedError,
    check: async () => ({
      decision: 'substitute',
      profile: 'pi-hydrogen-high',
      reason: 'google_route_pi_primary',
      raw: { schema: 'laa.quota-gate.v1' },
    }),
  });
  assert.equal(admitted.offered.id, 'pi-hydrogen-high');
  assert.equal(admitted.substitution.reason, 'google_route_pi_primary');
});

test('Bridge service and personalAgentAdapter propagate confidential flag and advisor role downstream', async (t) => {
  const { personalAgentAdapter } = await import('../src/sessions/adapter.mjs');
  const cliPayloads = [];
  const pa = personalAgentAdapter({
    bin: '/fake/laa-personal-agent',
    run: async ({ input }) => {
      cliPayloads.push(input);
      return { stdout: JSON.stringify({ ok: true, sessionId: 'ag-conf-1', requested: { provider: 'antigravity', model: 'gemini-4-neon', effort: 'high' } }), stderr: '' };
    },
  });
  await pa.create({
    requestId: 'req-conf',
    profile: 'neon-high',
    cwd: '/Users/laa',
    task: { purpose: 'CFO', completion: 'done', scope: 'cfo/', returnTo: 'owner', prompt: 'Check freee close' },
    title: 'CFO｜締め',
    confidential: true,
    role: 'advisor',
  });
  assert.equal(cliPayloads.at(-1).confidential, true);
  assert.equal(cliPayloads.at(-1).role, 'advisor');

  await pa.create({
    requestId: 'req-plain',
    profile: 'pi-neon-high',
    cwd: '/Users/laa',
    task: { purpose: 'code', completion: 'done', scope: 'dev/', returnTo: 'owner', prompt: 'Fix test' },
    title: 'Dev｜修正',
  });
  assert.equal('confidential' in cliPayloads.at(-1), false);
  assert.equal('role' in cliPayloads.at(-1), false);

  // End-to-end through createSession: confidential session passes confidential: true to both quotaGate and adapter.create.
  const dir = mkdtempSync(join(tmpdir(), 'auto-route-conf-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const profiles = [
    { id: 'neon-high', provider: 'antigravity', model: 'gemini-4-neon', effort: 'high' },
    { id: 'neon-xhigh', provider: 'antigravity', model: 'gemini-4-neon', effort: 'xhigh' },
  ];
  const checked = [];
  const launched = [];
  const service = createSessionService({
    homeCwd: dir,
    sessionStore: createSessionStore({ file: join(dir, 'sessions.json') }),
    choices: () => ({ profiles, switchProfiles: profiles }),
    quotaGate: async (req) => { checked.push(req); return { decision: 'allow', profile: req.profile }; },
    adapter: {
      supportsParent: true,
      create: async (args) => {
        launched.push(args);
        return { sessionId: `work-${launched.length}`, requested: { ...profiles.find((p) => p.id === args.profile), profile: args.profile } };
      },
    },
  });
  await service.createSession({ body: { requestId: 'conf-session-1', profile: 'neon-high', prompt: 'Update /Users/laa/Brain/Memory/decisions.md' }, deviceId: 'test-owner', owner: true });
  assert.equal(checked.at(-1).confidential, true);
  assert.equal(launched.at(-1).confidential, true);

  await service.createSession({ body: { requestId: 'adv-session-1', profile: 'neon-xhigh', prompt: 'Review architecture' }, deviceId: 'test-owner', owner: true, launchRole: 'advisor' });
  assert.equal(checked.at(-1).role, 'advisor');
  assert.equal(launched.at(-1).role, 'advisor');
});

test('generic Google uses Pi first; exhausted or capped Pi Google switches cleanly to matching Antigravity while Astra stays fixed', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'auto-route-pi-mandatory-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const profiles = [
    { id: 'pi-neon-high', provider: 'pi-google', model: 'gemini-4-neon', effort: 'high', manual: true },
    { id: 'neon-high', provider: 'antigravity', model: 'gemini-4-neon', effort: 'high' },
    { id: 'pi-gpt-6.3-astra-high', provider: 'pi', model: 'gpt-6.3-astra', effort: 'high', manual: true },
  ];
  const launched = [];
  let piExhausted = false;
  const service = createSessionService({
    homeCwd: dir,
    sessionStore: createSessionStore({ file: join(dir, 'sessions.json') }),
    choices: () => ({ profiles, switchProfiles: profiles }),
    quotaGate: async (req) => {
      if (!piExhausted && req.profile === 'neon-high') {
        return {
          decision: 'substitute',
          profile: 'pi-neon-high',
          reason: 'google_route_pi_primary',
          resolved: { provider: 'pi-google', model: 'gemini-4-neon', effort: 'high', profile: 'pi-neon-high' },
        };
      }
      if (piExhausted && req.profile === 'pi-neon-high') {
        return {
          decision: 'substitute',
          profile: 'neon-high',
          reason: 'pi_google_exhausted',
          resolved: { provider: 'antigravity', model: 'gemini-4-neon', effort: 'high', profile: 'neon-high' },
        };
      }
      if (req.profile === 'pi-gpt-6.3-astra-high') {
        return {
          decision: 'substitute',
          profile: 'neon-high',
          reason: 'chatgpt_sub_exhausted',
          resolved: { provider: 'antigravity', model: 'gemini-4-neon', effort: 'high', profile: 'neon-high' },
        };
      }
      return { decision: 'allow', profile: req.profile };
    },
    adapter: {
      supportsParent: true,
      create: async (args) => {
        launched.push(args.profile);
        return { sessionId: `work-${launched.length}`, requested: { ...profiles.find((p) => p.id === args.profile), profile: args.profile } };
      },
    },
  });

  // Even a pinned / owner-specified neon-high (like hermes-conduit fup_*) must route to pi-neon-high while Pi is open.
  const s1 = await service.createSession({
    body: { requestId: 'fup_pi_primary', profile: 'neon-high', prompt: 'Update /Users/laa/hq/tools/inventory.yaml' },
    deviceId: 'test-owner',
    owner: true,
  });
  assert.equal(s1.session.profile, 'pi-neon-high');
  assert.equal(launched.at(-1), 'pi-neon-high');

  // Exhausted / concurrency-capped pi-neon-high seamlessly substitutes to exact matching Antigravity neon-high.
  piExhausted = true;
  const s2 = await service.createSession({
    body: { requestId: 'fup_pi_exhausted', profile: 'pi-neon-high', prompt: 'Continue task' },
    deviceId: 'test-owner',
    owner: true,
  });
  assert.equal(s2.session.profile, 'neon-high');
  assert.deepEqual(launched, ['pi-neon-high', 'neon-high']);
  const routed = await admitRoute({ profile: 'pi-neon-high', fallback: 'neon-high' }, {
    offered: id => profiles.find(p => p.id === id), quotaError: quotaBlockedError,
    check: async () => ({ decision: 'substitute', reason: 'pi_google_exhausted', profile: 'neon-high' }),
  });
  assert.equal(routed.offered.id, 'neon-high');
  assert.equal(routed.substitution.reason, 'pi_google_exhausted');

  // Astra (pi ChatGPT Pro) remains strictly fixed and never substitutes.
  await assert.rejects(service.createSession({
    body: { requestId: 'fup_astra_exhausted', profile: 'pi-gpt-6.3-astra-high', prompt: 'Continue task' },
    deviceId: 'test-owner',
    owner: true,
  }), { code: 'quota_exhausted' });
});

test('planRoute treats pi-google and laa-pi parents as native Google for child dispatch', () => {
  for (const parentProvider of ['pi-google', 'laa-pi', 'antigravity', 'laa-agy']) {
    const child = planRoute({ tier: 'M', domain: 'implementation' }, { isChild: true, parentProvider });
    assert.equal(child.hold, undefined, `parentProvider=${parentProvider} should not hold child`);
    assert.equal(child.profile, 'hydrogen-high', `parentProvider=${parentProvider}`);
    const visualHard = planRoute({ tier: 'Hard', domain: 'design' }, { isChild: true, parentProvider });
    assert.equal(visualHard.hold, undefined, `parentProvider=${parentProvider} visual`);
    assert.equal(visualHard.profile, 'neon-xhigh', `parentProvider=${parentProvider} visual`);
  }
  const claudeChild = planRoute({ tier: 'M', domain: 'implementation' }, { isChild: true, parentProvider: 'claude' });
  assert.equal(claudeChild.hold, 'child_transport_unavailable');
});

test('2026-12-13 parent Neon guard: non-owner parent Astra redirects to Neon (pi-google primary), while advisor keeps Astra XHigh', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'bridge-parent-neon-guard-'));
  const profiles = [
    { id: 'pi-neon-xhigh', provider: 'pi-google', model: 'gemini-4-neon', effort: 'xhigh', manual: true },
    { id: 'pi-neon-high', provider: 'pi-google', model: 'gemini-4-neon', effort: 'high', manual: true },
    { id: 'neon-xhigh', provider: 'antigravity', model: 'gemini-4-neon', effort: 'xhigh' },
    { id: 'neon-high', provider: 'antigravity', model: 'gemini-4-neon', effort: 'high' },
    { id: 'pi-gpt-6.3-astra-xhigh', provider: 'pi', model: 'gpt-6.3-astra', effort: 'xhigh' },
    { id: 'pi-gpt-6.3-astra-high', provider: 'pi', model: 'gpt-6.3-astra', effort: 'high' },
  ];
  const launched = [];
  const gateSeen = [];
  const service = createSessionService({
    homeCwd: dir,
    sessionStore: createSessionStore({ file: join(dir, 'sessions.json') }),
    choices: () => ({ profiles, switchProfiles: profiles }),
    quotaGate: async (req) => {
      gateSeen.push(req);
      if (req.profile === 'neon-xhigh') {
        return { decision: 'substitute', profile: 'pi-neon-xhigh', reason: 'google_route_pi_primary',
          resolved: { provider: 'pi-google', model: 'gemini-4-neon', effort: 'xhigh', profile: 'pi-neon-xhigh' } };
      }
      return { decision: 'allow', profile: req.profile };
    },
    adapter: {
      supportsParent: true,
      create: async (args) => {
        launched.push(args.profile);
        return { sessionId: `work-${launched.length}`, requested: { ...profiles.find((p) => p.id === args.profile), profile: args.profile } };
      },
    },
  });

  // 1. Non-owner flow/agent parent requesting pi-gpt-6.3-astra-xhigh redirects to Neon -> pi-neon-xhigh
  const sParent = await service.createSession({
    body: { requestId: 'flow_parent_astra', profile: 'pi-gpt-6.3-astra-xhigh', prompt: 'Implement feature' },
    deviceId: 'requirement-flow',
    flow: true,
  });
  assert.equal(sParent.session.profile, 'neon-high');
  assert.equal(launched.at(-1), 'neon-high');
  assert.equal(sParent.session.quotaSubstitution?.reason, 'parent_orchestrator_neon_only');

  // 2. Flow advisor requesting pi-gpt-6.3-astra-xhigh keeps Astra XHigh untouched
  const sAdv = await service.createSession({
    body: { requestId: 'flow_advisor_astra', profile: 'pi-gpt-6.3-astra-xhigh', prompt: 'Design review' },
    deviceId: 'requirement-flow',
    flow: true,
    launchRole: 'advisor',
  });
  assert.equal(sAdv.session.profile, 'pi-gpt-6.3-astra-xhigh');
  assert.equal(launched.at(-1), 'pi-gpt-6.3-astra-xhigh');
  assert.equal(gateSeen.at(-1).role, 'advisor');

  // 3. Explicit manual owner selection requesting pi-gpt-6.3-astra-high passes manual=true and NEVER substitutes to Neon
  const sOwner = await service.createSession({
    body: { requestId: 'owner_manual_astra', profile: 'pi-gpt-6.3-astra-high', prompt: 'Spend remaining 2% quota' },
    deviceId: 'owner-iphone',
    owner: true,
  });
  assert.equal(sOwner.session.profile, 'pi-gpt-6.3-astra-high');
  assert.equal(launched.at(-1), 'pi-gpt-6.3-astra-high');
  assert.equal(sOwner.session.quotaSubstitution, undefined);
  assert.equal(gateSeen.at(-1).manual, true);
});

test('bridge quotaGate forwards --manual when manual=true and omits it otherwise', async () => {
  const seen = [];
  const exec = (bin, args) => {
    seen.push(args);
    return { status: 0, stdout: JSON.stringify({ schema: 'laa.quota-gate.v1', decision: 'allow', resolved: { profile: 'pi-gpt-6.3-astra-high' } }) };
  };
  await checkQuotaGate({ profile: 'pi-gpt-6.3-astra-high', manual: true, spawnSyncImpl: exec });
  assert.ok(seen.at(-1).includes('--manual'));
  await checkQuotaGate({ profile: 'pi-gpt-6.3-astra-high', manual: false, spawnSyncImpl: exec });
  assert.ok(!seen.at(-1).includes('--manual'));
});
