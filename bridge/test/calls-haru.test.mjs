import assert from 'node:assert/strict';
import { test } from 'node:test';
import { mkdtempSync, writeFileSync, rmSync } from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { startBridge } from './helpers.mjs';

// Old client headers + an old promoted host + a ready adapter must never
// recreate a dial path (not even a read-only probe or an automatic grant).
test('legacy requests cannot start, probe, mutate or obtain a grant', async t => {
  const dir = mkdtempSync(join(tmpdir(), 'retired-calls-'));
  t.after(() => rmSync(dir, { force: true, recursive: true }));
  const file = join(dir, 'calls.json');
  writeFileSync(file, JSON.stringify({ order: ['haru_live', 'local_live'],
    haru_live: { enabled: true, promoted: true, autoStart: true, backend: 'modal' },
    local_live: { enabled: true }, gemini_live: { enabled: false } }));
  let calls = 0;
  const adapter = new Proxy({}, { get: () => async () => { calls++; return { available: true, state: 'ready' }; } });
  const bridge = await startBridge({ calls: { file, hermesEnvFile: join(dir, 'absent') }, haruCalls: { adapter } });
  t.after(bridge.close);
  const token = await bridge.token();
  for (const choice of ['on', 'off', 'unset']) {
    const response = await bridge.request('/v1/calls/engine', { token, headers: { 'x-laa-haru-opt-in': choice } });
    assert.equal(response.status, 200);
    assert.equal(response.body.data.engine, 'local_live');
    assert.doesNotMatch(JSON.stringify(response.body), /haru|modal|relay|promoted|autoStart/i);
  }
  for (const [method, action] of [['GET', 'status'], ['POST', 'start'], ['POST', 'connect'], ['POST', 'stop']]) {
    const r = await bridge.request(`/v1/calls/haru/${action}`, { method, token });
    assert.equal(r.status, 404);
  }
  assert.equal(calls, 0);
});
