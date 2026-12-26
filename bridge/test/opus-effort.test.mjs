import assert from 'node:assert/strict';
import test from 'node:test';
import { readFileSync } from 'node:fs';
import { gradeSession, planRoute } from '../src/sessions/auto-router.mjs';
import { routePackageProfile } from '../src/flow/routing.mjs';
import { loadFlowConfig } from '../src/flow/config.mjs';
import { sessionOptionsFrom } from '../src/sessions/options.mjs';

const base = '/Users/laa/hq/harness/';
const AFTER_WINDOW = Date.parse('2026-12-28T00:00:00Z');
test.beforeEach(t => { t.mock.method(Date, 'now', () => AFTER_WINDOW); });
const registry = JSON.parse(readFileSync(base + 'models.json', 'utf8'));
for (const [label, googleState, gptState, opusFallback] of [
  ['healthy', 'healthy', 'healthy', false],
  ['google-only exhausted', 'exhausted', 'healthy', false],
  ['exhausted', 'exhausted', 'exhausted', true],
]) {
  test('Opus 5.6 design and effort policy on ' + label, (t) => {
    const oldGoogle = process.env.LAA_GOOGLE_STATE;
    const oldGpt = process.env.LAA_GPT_STATE;
    process.env.LAA_GOOGLE_STATE = googleState;
    process.env.LAA_GPT_STATE = gptState;
    t.after(() => {
      if (oldGoogle === undefined) delete process.env.LAA_GOOGLE_STATE; else process.env.LAA_GOOGLE_STATE = oldGoogle;
      if (oldGpt === undefined) delete process.env.LAA_GPT_STATE; else process.env.LAA_GPT_STATE = oldGpt;
    });
    const normal = opusFallback ? 'opus-medium' : 'neon-high';
    const flow = loadFlowConfig({ file: base + 'requirement-flow.json', apiOverride: false, claudeMax: true, now: AFTER_WINDOW });
    assert.equal(flow.implementation.defaultProfile, 'neon-high');
    assert.deepEqual(flow.implementation.allowedProfiles, ['neon-high', 'neon-xhigh']);
    assert.equal(sessionOptionsFrom(registry).defaultProfile, 'neon-high');
    for (const [prompt, expected] of [
      ['通常の実装', normal], ['カレンダーのUIデザイン', 'opus-medium'],
      ['3D制作', 'opus-medium'], ['重要ではない3D制作', 'opus-medium'],
      ['難しい3D制作', 'opus-high'], ['重要な3D制作', 'opus-xhigh'], ['最重要3D制作 Max', 'opus-xhigh'],
      ['GazaniaのUIデザイン', 'opus-xhigh'], ['Gazania', opusFallback ? 'opus-xhigh' : 'neon-xhigh'],
    ]) {
      const grade = gradeSession({ prompt });
      const route = planRoute(grade, { registry, now: AFTER_WINDOW });
      const elevated = grade.important3D || grade.domain === 'trading' || ['Hard', 'Critical'].includes(grade.tier);
      assert.equal(route.profile, elevated ? 'neon-xhigh' : 'neon-high', prompt);
      assert.equal(route.fallback, null);
      if (grade.domain === 'design' || grade.threeD) {
        const child = planRoute(grade, { registry, isChild: true, parentProvider: 'antigravity', now: AFTER_WINDOW });
        assert.equal(child.profile?.replace('opus-56-', 'opus-'), expected, prompt);
      }
      const pkg = routePackageProfile({ title: prompt, profile: 'opus-max' }, { ...flow.implementation, now: AFTER_WINDOW });
      assert.equal(pkg.profile, /Gazania|難しい/.test(prompt) ? 'neon-xhigh' : 'neon-high', prompt);
    }
  });
}
