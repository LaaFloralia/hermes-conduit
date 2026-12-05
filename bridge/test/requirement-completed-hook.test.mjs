// Event-driven follow-up triggers (Harness 1-3): the project store reports
// requirements a write completed, after the write, exactly once.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createProjectStore } from '../src/routes/projects.mjs';

const P = 'prj_aaaaaaaaaaaa';
const tick = () => new Promise((resolve) => setImmediate(resolve));

test('a write that completes a requirement calls the hook with its id', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'req-hook-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const seen = [];
  const store = createProjectStore({ file: join(dir, 'projects.json'), onRequirementCompleted: (ids) => seen.push(ids) });
  const iso = new Date().toISOString();
  store.mutate((all) => { all[P] = { id: P, name: 'A', nameSource: 'owner', version: 1, createdAt: iso, updatedAt: iso,
    requirements: [{ id: 'req_aaaaaaaaaaa1', status: 'in_progress' }, { id: 'req_aaaaaaaaaaa2', status: 'completed' }] }; });
  await tick();
  assert.deepEqual(seen, [['req_aaaaaaaaaaa2']]);
  store.mutate((all) => { all[P].requirements[0].status = 'completed'; });
  await tick();
  assert.deepEqual(seen, [['req_aaaaaaaaaaa2'], ['req_aaaaaaaaaaa1']]);
  store.mutate((all) => { all[P].name = 'B'; });
  await tick();
  assert.equal(seen.length, 2, 'no completion, no call');
});

test('a throwing hook never fails the write', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'req-hook-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const store = createProjectStore({ file: join(dir, 'projects.json'), onRequirementCompleted: () => { throw new Error('boom'); } });
  const iso = new Date().toISOString();
  store.mutate((all) => { all[P] = { id: P, name: 'A', nameSource: 'owner', version: 1, createdAt: iso, updatedAt: iso, requirements: [{ id: 'req_aaaaaaaaaaa1', status: 'completed' }] }; });
  await tick();
  assert.equal(store.get(P).name, 'A');
});
