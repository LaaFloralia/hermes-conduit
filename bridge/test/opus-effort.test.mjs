import assert from 'node:assert/strict';
import test from 'node:test';
import { readFileSync } from 'node:fs';
import { gradeSession, planRoute } from '../src/sessions/auto-router.mjs';
import { routePackageProfile } from '../src/flow/routing.mjs';
import { loadFlowConfig } from '../src/flow/config.mjs';
import { sessionOptionsFrom } from '../src/sessions/options.mjs';

const base = '/Users/laa/hq/harness/';
const registry = JSON.parse(readFileSync(base + 'models.json', 'utf8'));
for (const state of ['healthy', 'exhausted']) {
  test('Opus 5.6 design and effort policy on ' + state, (t) => {
    const old = process.env.LAA_GOOGLE_STATE;
    process.env.LAA_GOOGLE_STATE = state;
    t.after(() => { if (old === undefined) delete process.env.LAA_GOOGLE_STATE; else process.env.LAA_GOOGLE_STATE = old; });
    const normal = state === 'healthy' ? 'neon-high' : 'opus-medium';
    const flow = loadFlowConfig({ file: base + 'requirement-flow.json', apiOverride: false, claudeMax: true });
    assert.equal(flow.implementation.defaultProfile, normal);
    assert.ok([normal, 'pi-' + normal].includes(sessionOptionsFrom(registry).defaultProfile));
    for (const [prompt, expected] of [
      ['通常の実装', normal], ['カレンダーのUIデザイン', 'opus-medium'],
      ['3D制作', 'opus-medium'], ['重要ではない3D制作', 'opus-medium'],
      ['難しい3D制作', 'opus-high'], ['重要な3D制作', 'opus-xhigh'], ['最重要3D制作 Max', 'opus-xhigh'],
      ['GazaniaのUIデザイン', 'opus-xhigh'], ['Gazania', state === 'healthy' ? 'neon-xhigh' : 'opus-xhigh'],
    ]) {
      const grade = gradeSession({ prompt });
      const route = planRoute(grade, { registry });
      assert.equal(route.profile?.replace('opus-56-', 'opus-'), expected, prompt);
      const pkg = routePackageProfile({ title: prompt, profile: 'opus-max' }, flow.implementation);
      assert.equal(pkg.profile, expected, prompt);
    }
  });
}
