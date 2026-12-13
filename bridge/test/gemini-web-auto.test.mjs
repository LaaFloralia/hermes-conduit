import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { autoRoute } from '../src/gemini-web/auto-route.mjs';
import { createGeminiWebService } from '../src/gemini-web/service.mjs';

function choice(choice, ...others) {
  return { type: 'choice', choice, confidence: 0.97,
    probabilities: { [choice]: 0.98, ...Object.fromEntries(others.map(o => [o, 0.02 / others.length])) } };
}
function judgment() {
  return { provider: 'd1', answers: { surface: choice('chat', 'task'), model: choice('neon', 'carbon', 'hydrogen'),
    effort: choice('standard', 'low', 'high') } };
}
function fixture(t, decide) {
  const root = mkdtempSync(join(tmpdir(), 'project-route-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const queueDir = join(root, 'queue');
  const calls = [];
  const open = () => createGeminiWebService({ stateDir: root, geminiStateDir: root, queueDir, decide,
    enqueueRunner: async req => {
      calls.push(req);
      return { exitCode: 0, payload: { ok: true, jobId: `job_${calls.length}` } };
    } });
  function complete() {
    const jobId = `job_${calls.length}`;
    const { surface, model, thinking, account } = calls.at(-1);
    mkdirSync(join(queueDir, 'done'), { recursive: true });
    const responseFile = join(root, `${jobId}.md`);
    writeFileSync(responseFile, 'Example');
    writeFileSync(join(queueDir, 'done', `${jobId}.json`), JSON.stringify({ jobId, surface, model, thinking, account, rc: 0,
      result: { ok: true, state: 'ready', thread: `https://gemini.google.com/u/1/app/111122223333444${calls.length}`, responseFile } }));
  }
  return { root, calls, open, complete };
}

test('one-time starter migration preserves legacy content and respects deletion, rename and name collisions', t => {
  const { root, open } = fixture(t);
  const file = join(root, 'chat-projects.json');
  const legacy = { id: 'cp_existing', name: '技術リサーチ', instructions: 'owner instructions', messages: [], pendingTurn: null };
  writeFileSync(file, JSON.stringify({ schema: 1, projects: [legacy] }));
  const service = open();
  const first = service.listProjects().projects;
  assert.equal(first.length, 4);
  assert.deepEqual(first.find(p => p.id === legacy.id), legacy);
  assert.equal(first.filter(p => p.name === legacy.name).length, 1);
  service.updateProject('starter_market', { name: 'Custom', instructions: 'Different' });
  service.deleteProject('starter_writing');
  const saved = readFileSync(file, 'utf8');
  const next = open().listProjects().projects;
  assert.equal(next.length, 3);
  assert.equal(next.find(p => p.id === 'starter_market').instructions, 'Different');
  assert.ok(!next.some(p => p.id === 'starter_writing'));
  assert.equal(readFileSync(file, 'utf8'), saved);
});

test('classification sees synthetic features only; pending and completed turns preserve the route and manual defaults', async t => {
  const requests = [];
  const { calls, open, complete } = fixture(t, async req => { requests.push(req); return judgment(); });
  const service = open();
  service.updateProject('instant', { instructions: 'test-context-unique', autoRoute: true });
  await assert.rejects(service.sendMessage('instant', { text: 'Brain/Memory/example' }), { code: 'confidential_content_blocked' });
  assert.equal(requests.length, 0);
  const turn = service.sendMessage('instant', { text: 'prompt-unique' });
  await assert.rejects(service.sendMessage('instant', { text: 'duplicate' }), { code: 'turn_pending' });
  assert.throws(() => service.resetThread('instant'), { code: 'turn_pending' });
  const queued = await turn;
  assert.equal(requests.length, 1);
  assert.equal(requests[0].dataClass, 'synthetic');
  assert.ok(Object.values(requests[0].state).every(v => typeof v === 'boolean'));
  assert.doesNotMatch(JSON.stringify(requests[0]), /prompt-unique|test-context-unique|instant/);
  assert.equal(queued.project.pendingTurn.routeSource, 'd1');
  assert.equal(queued.project.model, 'carbon');
  assert.equal(queued.project.thinking, 'high');
  assert.equal(calls.length, 1);
  assert.equal(calls[0].account, 'ultra1');
  assert.equal(calls[0].budgetPct, 90);
  assert.equal(calls[0].model, 'neon');
  assert.equal(calls[0].thinking, 'standard');
  complete();
  const done = service.getProject('instant').project;
  assert.equal(done.messages.at(-1).routeSource, 'd1');
  assert.equal(done.messages.at(-1).writebackAllowed, false);
  assert.equal(done.messages.at(-1).model, 'neon');
  await service.sendMessage('instant', { text: 'continue', autoRoute: false, surface: 'chat', model: 'carbon', thinking: 'high' });
  assert.equal(requests.length, 1);
  assert.equal(calls[1].thread, done.geminiThreadUrl);
  assert.equal(calls[1].model, 'carbon');
});

test('Task has no invented effort; switching either way opens a new thread and resends instructions', async t => {
  const { calls, open, complete } = fixture(t, async () => null);
  const service = open();
  service.updateProject('instant', { instructions: 'Context marker', autoRoute: true });
  for (const text of ['競合を比較', 'Debian VM で実行して', '短く要約', 'もう一度']) {
    await service.sendMessage('instant', { text });
    complete();
    assert.equal(service.getProject('instant').project.pendingTurn, null);
  }
  assert.deepEqual(calls.map(c => [c.surface, c.model, c.thinking]), [
    ['chat', 'carbon', 'high'], ['task', 'carbon', null], ['chat', 'hydrogen', 'low'], ['chat', 'neon', 'standard'],
  ]);
  for (const c of calls.slice(0, 3)) {
    assert.equal(c.thread, null);
    assert.match(c.prompt, /Context marker/);
  }
  assert.ok(calls[3].thread.endsWith('3'));
  assert.equal(calls[3].prompt, 'もう一度');
});

test('experimental router fails closed on unavailable, malformed, low-confidence and ambiguous decisions', async () => {
  const fallback = { surface: 'chat', model: 'hydrogen', thinking: 'low', routeSource: 'rules' };
  for (const decide of [async () => null, async () => { throw Error('offline'); }, () => new Promise(() => {}),
    () => { const r = judgment(); r.answers.model.confidence = 0.84; return r; },
    () => { const r = judgment(); r.answers.model.choice = 'unlisted'; return r; },
    () => { const r = judgment(); r.answers.effort.probabilities = { low: 0.45, standard: 0.55, high: 0 }; return r; },
    () => { const r = judgment(); r.answers.surface = choice('task', 'chat'); return r; }]) {
    assert.deepEqual(await autoRoute('短く翻訳', { decide, timeoutMs: 5 }), fallback);
  }
  for (const text of ['Debian の VM とは？', 'Python を実行せずに説明だけ', 'Do not run this Linux command', 'VM で購入を実行して']) {
    assert.equal((await autoRoute(text)).surface, 'chat');
  }
});
