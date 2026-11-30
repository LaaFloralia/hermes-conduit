import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { homedir } from 'node:os';
import { geminiApiOverrideActive, mapGeminiApiProfile } from '../src/sessions/gemini-api-override.mjs';
import { sessionOptionsFrom } from '../src/sessions/options.mjs';
import { validateFlowConfig } from '../src/flow/config.mjs';

test('geminiApiOverrideActive and mapGeminiApiProfile map Neon/Hydrogen cleanly', () => {
  assert.equal(geminiApiOverrideActive({ LAA_GEMINI_API_OVERRIDE: '1' }), true);
  assert.equal(geminiApiOverrideActive({ LAA_GEMINI_API_OVERRIDE: '0' }), false);
  assert.equal(mapGeminiApiProfile('neon-high'), 'pi-api-neon-high');
  assert.equal(mapGeminiApiProfile('neon-xhigh'), 'pi-api-neon-high');
  assert.equal(mapGeminiApiProfile('hydrogen-medium'), 'pi-api-hydrogen-high');
  assert.equal(mapGeminiApiProfile('agy-opus-high', { includeAgy3p: true }), 'pi-api-hydrogen-high');
  assert.equal(mapGeminiApiProfile('swe-high'), 'swe-high');
  assert.equal(mapGeminiApiProfile('deepseek-flash-high'), 'deepseek-flash-high');
});

test('sessionOptionsFrom selects pi-api-neon-high as defaultProfile during temporary API override', () => {
  const table = JSON.parse(readFileSync(join(homedir(), 'hq', 'harness', 'models.json'), 'utf8'));
  const prev = process.env.LAA_GEMINI_API_OVERRIDE;
  try {
    process.env.LAA_GEMINI_API_OVERRIDE = '1';
    const opts = sessionOptionsFrom(table);
    assert.equal(opts.defaultProfile, 'pi-api-neon-high');
    process.env.LAA_GEMINI_API_OVERRIDE = '0';
    const normal = sessionOptionsFrom(table);
    assert.equal(normal.defaultProfile, table.picker.defaultProfile);
  } finally {
    if (prev === undefined) delete process.env.LAA_GEMINI_API_OVERRIDE;
    else process.env.LAA_GEMINI_API_OVERRIDE = prev;
  }
});

test('validateFlowConfig maps Neon/Hydrogen/3p to Pi Gemini API during override while still blocking DeepSeek and GPT', () => {
  const raw = {
    advisorProfiles: [
      { profile: 'mythos-high', enabled: false, reason: 'claude hold' },
      { profile: 'neon-high', enabled: true },
    ],
    advisorWhen: { minSize: 'L', risk: ['architecture'] },
    implementation: {
      defaultProfile: 'agy-opus-high',
      allowedProfiles: ['agy-opus-high', 'neon-high', 'hydrogen-high'],
    },
    verifier: { profile: 'laa-monet', route: 'neon-high', fallbackRoute: 'opus-medium' },
  };
  const cfg = validateFlowConfig(raw, { apiOverride: true });
  assert.equal(cfg.advisorProfiles[1].profile, 'pi-api-neon-high');
  assert.equal(cfg.implementation.defaultProfile, 'pi-api-hydrogen-high');
  assert.deepEqual(cfg.implementation.allowedProfiles, ['pi-api-hydrogen-high', 'pi-api-neon-high']);
  assert.equal(cfg.verifier.route, 'pi-api-neon-high');

  assert.throws(() => validateFlowConfig({
    ...raw,
    implementation: { defaultProfile: 'deepseek-flash-high', allowedProfiles: ['deepseek-flash-high'] },
  }, { apiOverride: true }), /implementation_allowedProfiles_invalid/);
});
