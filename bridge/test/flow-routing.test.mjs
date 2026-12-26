import test from 'node:test';
import assert from 'node:assert/strict';
import { ownerAskedXhigh, routePackageProfile } from '../src/flow/routing.mjs';
import { parseDesign } from '../src/flow/parse.mjs';
import { loadFlowConfig, validateFlowConfig } from '../src/flow/config.mjs';

const allowedProfiles = ['neon-high', 'neon-xhigh'];
const AFTER_WINDOW = Date.parse('2026-12-27T00:00:00Z');
const stale = ['opus-medium', 'opus-high', 'opus-max', 'opus-xhigh', 'mythos-high', 'agy-opus-medium', 'sonnet-high',
  'hydrogen-high', 'helium-high', 'pi-gpt-6.3-astra-high', 'pi-gpt-6.3-astra-xhigh', 'pi-api-neon-high',
  'pi-neon-high', 'carbon-high', 'preset-uncensored-abliterated', 'unknown'];

test('Flow configuration rejects non-Neon parents even under overrides and Google depletion', t => {
  const base = loadFlowConfig({ file: '/nonexistent', apiOverride: false, now: AFTER_WINDOW });
  const prev = process.env.LAA_GOOGLE_STATE;
  t.after(() => { if (prev === undefined) delete process.env.LAA_GOOGLE_STATE; else process.env.LAA_GOOGLE_STATE = prev; });
  process.env.LAA_GOOGLE_STATE = 'exhausted';
  for (const apiOverride of [false, true]) {
    assert.deepEqual(validateFlowConfig(base, { apiOverride, now: AFTER_WINDOW }).implementation, { defaultProfile: 'neon-high', allowedProfiles });
    for (const profile of stale) {
      assert.throws(() => validateFlowConfig({ ...base, implementation: { defaultProfile: 'neon-high', allowedProfiles: [...allowedProfiles, profile] } }, { apiOverride, now: AFTER_WINDOW }), /implementation_allowedProfiles_invalid/);
    }
  }
});

test('stale profiles, recorded fallbacks, API overrides and proposed effort never override the package gate', () => {
  for (const profile of [...allowedProfiles, ...stale, undefined]) {
    for (const [size, expected] of [['S', 'neon-high'], ['M', 'neon-high'], ['L', 'neon-xhigh'], ['XL', 'neon-xhigh']]) {
      const pkg = { profile, title: 'Studio｜デザイン修正', profileFallback: { from: 'opus-high' } };
      const opts = { size, apiOverride: true, claudeMax: true, allowedProfiles: [...allowedProfiles, ...stale], now: AFTER_WINDOW };
      const routed = routePackageProfile(pkg, opts);
      assert.equal(routed.profile, expected, `${profile} ${size}`);
      assert.equal(routed.from, profile);
      assert.equal(routePackageProfile({ ...pkg, profile: routed.profile }, opts).rule, null);
    }
  }
  assert.equal(routePackageProfile({ profile: 'carbon-high' }, { allowedProfiles: ['carbon-high'], now: AFTER_WINDOW }).profile, 'neon-high');
  assert.equal(routePackageProfile({ title: '起動の低遅延最適化' }, { size: 'M', now: AFTER_WINDOW }).profile, 'neon-xhigh');
  assert.equal(routePackageProfile({}, { request: { ownerText: 'XHigh' }, size: 'S', now: AFTER_WINDOW }).profile, 'neon-xhigh');
  assert.equal(ownerAskedXhigh({ title: 'x', details: 'policy mentions neon-xhigh' }), false);
});

test('parseDesign keeps a valid xhighReason and drops an unknown one', () => {
  const block = (reason) => ['```json', JSON.stringify({ schema: 'laa.design.v1', summary: 's',
    requirements: [{ title: 't', acceptance: [{ id: 'a1', text: 'x' }] }],
    packages: [{ id: 'wp1', requirement: 0, title: 'HP｜デザイン刷新', profile: 'neon-xhigh', xhighReason: reason, purpose: 'p', completion: 'c', scope: 's', prompt: 'do' }] }), '```'].join('\n');
  assert.equal(parseDesign(block('visual-design'), { allowedProfiles, defaultProfile: 'neon-high' }).design.packages[0].xhighReason, 'visual-design');
  assert.equal(parseDesign(block('because'), { allowedProfiles, defaultProfile: 'neon-high' }).design.packages[0].xhighReason, undefined);
});
