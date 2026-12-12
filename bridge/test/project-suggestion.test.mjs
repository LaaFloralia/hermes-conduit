import assert from 'node:assert/strict';
import test from 'node:test';
import { startBridge } from './helpers.mjs';
import { createProjectStore } from '../src/routes/projects.mjs';
import { resolveProject } from '../src/sessions/projects.mjs';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { suggestProject } from '../src/sessions/project-suggestion.mjs';

test('legacy app display alias honors owner renames and old links', t => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-project-brand-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const store = createProjectStore({ file: join(dir, 'projects.json') });
  const id = 'prj_683aa8941a91';
  store.mutate(records => { records[id] = { id, name: 'Console', nameSource: 'owner' }; });
  assert.equal(store.get(id).name, 'Alstroemeria');
  assert.equal(resolveProject(store, 'Console').id, id);
  assert.equal(resolveProject(store, 'Alstroemeria').nameSource, 'owner');
  store.mutate(records => { records[id].name = 'Custom'; });
  assert.equal(store.get(id).name, 'Custom');
  assert.throws(() => resolveProject(store, 'Console'));
});

const projects = ['Hortensia', 'Console', 'Magnolia', 'Trading', 'ハーネス'].map((name, id) => ({ id: `p${id}`, name, instructions: 'private instruction' }));
const result = (choice, confidence = 0.92) => ({ provider: 'd1', model: 'd1.3-ultra', answers: { project: { choice, confidence } } });

test('explicit project, renamed aliases, archived, ambiguous, exact custom names, sensitive and unknown stay local', async () => {
  let called = 0;
  const decide = () => { called++; };
  for (const [prompt, expected] of [['Ｈｏｒｔｅｎｓｉａを更新', 'p0'], ['コンソール', 'p1'], ['Alstroemeriaのメニュー', 'p1'],
    ['MagnoliaとHortensia', null], ['myconsole', null], ['取引口座のバックテスト', 'p3'], ['改善して', null]]) {
    assert.equal(await suggestProject(prompt, projects, { decide }), expected);
  }
  assert.equal(await suggestProject('Magnolia', [{ ...projects[2], archivedAt: 'then' }], { decide }), null);
  assert.equal(await suggestProject('改善 (a+b)', [{ id: 'custom', name: '(a+b)' }], { decide }), 'custom');
  assert.equal(called, 0);
});

test('decision input is bounded, no request text or company data, no unlisted or weak guesses', async () => {
  const prompt = 'note記事について private-information';
  let captured;
  assert.equal(await suggestProject(prompt, projects, { decide: async (input) => { captured = input; return result('business'); } }), 'p2');
  assert.deepEqual(captured.state, { topics: ['note記事'] });
  assert.doesNotMatch(JSON.stringify(captured), /private|について|Magnolia|p2|Hortensia/);
  for (const bad of [result('unknown'), result('workspace'), result('business', 0.84), result('business', 2),
    { ...result('business'), model: 'd1.2-ultra' }, { ...result('business'), provider: 'other' }]) {
    assert.equal(await suggestProject(prompt, projects, { decide: () => bad }), null);
  }
  assert.equal(await suggestProject('note記事とチャット履歴', projects, { decide: () => result('business') }), 'p2');
  assert.equal(await suggestProject('note記事とチャット履歴', projects, { decide: async () => { throw Error(); } }), null);
  assert.equal(await suggestProject(prompt, projects, { decide: () => new Promise(() => {}), timeoutMs: 10 }), 'p2');
});

test('paired POST suggests a live ID without changing instructions, creating a session or requiring a write key', async t => {
  const api = await startBridge(); t.after(() => api.close());
  const token = await api.token();
  const path = '/v1/projects/suggest';
  const body = { prompt: 'Magnoliaを直して' };
  const post = (body) => api.request(path, { method: 'POST', token, body });
  assert.equal((await api.request(path, { method: 'POST', body })).status, 401);
  assert.equal((await post({ prompt: '' })).status, 400);
  const created = await api.request('/v1/projects', { method: 'POST', token, key: 'k-p-s', body: { name: 'Magnolia', instructions: 'unchanged' } });
  const id = created.body.data.id;
  const get = () => api.request(`/v1/projects/${id}`, { token });
  const before = (await get()).body.data;
  assert.deepEqual((await post(body)).body.data, { projectId: id });
  assert.deepEqual((await post({ prompt: 'no match here' })).body.data, { projectId: null });
  assert.deepEqual((await get()).body.data, before);
});
