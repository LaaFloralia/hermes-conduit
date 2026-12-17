import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createProjectRoutes, createProjectStore } from '../src/routes/projects.mjs';
import { changeRequirement, openRequirementsSummary, sequenceStateFor } from '../src/routes/project-requirements.mjs';
import { projectsCommand } from '../src/cli-projects.mjs';

function makeEnv() {
  const dir = mkdtempSync(join(tmpdir(), 'laa-seq-req-'));
  const projects = createProjectStore({ file: join(dir, 'projects.json') });
  const routes = createProjectRoutes({ projects });
  const call = (method, path, body, { etag, author = 'owner' } = {}) => {
    const route = routes.find((r) => r.method === method && (r.path === path || r.pattern?.test(path)));
    assert.ok(route, `route not found: ${method} ${path}`);
    return route.handler({
      params: route.pattern?.exec(path)?.slice(1) ?? [],
      author,
      rawBody: body === undefined ? undefined : Buffer.from(JSON.stringify(body)),
      req: { url: path, headers: etag ? { 'if-match': etag } : {} },
      device: { id: 'dev_test' },
    });
  };
  return { dir, projects, call, cleanup: () => rmSync(dir, { recursive: true, force: true }) };
}

test('afterRequirementIds, sequenceGroup, sequenceOrder validate cycles and project Veritas readiness', () => {
  const env = makeEnv();
  try {
    const created = env.call('POST', '/v1/projects', { name: 'ColabSeq' });
    const pid = created.data.id;
    let etag = created.headers.etag;

    const r1 = env.call('POST', `/v1/projects/${pid}/requirements`, {
      title: 'Step 1: D1 distillation',
      source: 'owner',
      sequenceGroup: 'colab-5-areas',
      sequenceOrder: 1,
    }, { etag });
    etag = r1.headers.etag;
    const req1Id = r1.data.requirements[0].id;
    assert.equal(r1.data.requirements[0].sequenceState.ready, true);
    assert.equal(r1.data.requirements[0].sequenceState.group, 'colab-5-areas');
    assert.equal(r1.data.requirements[0].sequenceState.order, 1);

    const r2 = env.call('POST', `/v1/projects/${pid}/requirements`, {
      title: 'Step 2: Campanula optimization',
      source: 'owner',
      afterRequirementIds: [req1Id],
      sequenceGroup: 'colab-5-areas',
      sequenceOrder: 2,
    }, { etag });
    etag = r2.headers.etag;
    const req2 = r2.data.requirements.find((r) => r.id !== req1Id);
    assert.equal(req2.sequenceState.ready, false);
    assert.deepEqual(req2.sequenceState.blockedBy, [req1Id]);
    assert.equal(req2.sequenceState.trigger, 'veritas_verified');
    assert.match(req2.sequenceState.label, /Veritas検収待ち/);
    assert.deepEqual(r2.data.sequenceSummary, { queued: 2, waitingPrereq: 1, ready: 1, groups: ['colab-5-areas'] });

    // Self-dependency rejected
    assert.throws(
      () => env.call('PATCH', `/v1/projects/${pid}/requirements/${req1Id}`, { afterRequirementIds: [req1Id] }, { etag }),
      (err) => err?.code === 'requirement_dependency_cycle' && err?.status === 400,
    );

    // 2-node cycle req1 -> req2 -> req1 rejected
    assert.throws(
      () => env.call('PATCH', `/v1/projects/${pid}/requirements/${req1Id}`, { afterRequirementIds: [req2.id] }, { etag }),
      (err) => err?.code === 'requirement_dependency_cycle' && err?.status === 409,
    );

    // Completing req1 WITHOUT verifiedBy (unverified) does NOT satisfy req2
    const unverifiedDone = env.call('PATCH', `/v1/projects/${pid}/requirements/${req1Id}`, { status: 'completed' }, { etag, author: 'owner' });
    etag = unverifiedDone.headers.etag;
    assert.equal(unverifiedDone.data.requirements.find((r) => r.id === req2.id).sequenceState.ready, false);

    // Completing req1 WITH Veritas verification (verifiedBy='reviewer' + note) DOES unlock req2
    const verifiedDone = env.call('PATCH', `/v1/projects/${pid}/requirements/${req1Id}`, {
      status: 'completed',
      verifiedBy: 'reviewer',
      note: 'Veritas independently verified Step 1 artifacts',
    }, { etag, author: 'monet' });
    const req2After = verifiedDone.data.requirements.find((r) => r.id === req2.id);
    assert.equal(req2After.sequenceState.ready, true);
    assert.deepEqual(req2After.sequenceState.blockedBy, []);
    assert.deepEqual(req2After.sequenceState.satisfiedBy, [req1Id]);
    assert.equal(req2After.sequenceState.label, '前提検収済み・実行可能');

    // openRequirementsSummary exposes sequenceState
    const summary = openRequirementsSummary(env.projects.list());
    const openReq2 = summary.items.find((i) => i.id === req2.id);
    assert.ok(openReq2);
    assert.deepEqual(openReq2.afterRequirementIds, [req1Id]);
    assert.equal(openReq2.sequenceGroup, 'colab-5-areas');
    assert.equal(openReq2.sequenceOrder, 2);
    assert.equal(openReq2.sequenceState.ready, true);
  } finally {
    env.cleanup();
  }
});

test('sequenceGroup active sibling holds step 2 even without explicit afterRequirementIds', () => {
  const project = {
    id: 'prj_aaaaaaaaaaaa',
    name: 'SeqProj',
    requirements: [
      { id: 'req_111111111111', title: 'Step 1', status: 'in_progress', sequenceGroup: 'grp-a', sequenceOrder: 1, sessionIds: ['ses_1111111111111111'] },
      { id: 'req_222222222222', title: 'Step 2', status: 'not_started', sequenceGroup: 'grp-a', sequenceOrder: 2, sessionIds: [] },
    ],
  };
  const st = sequenceStateFor(project.requirements[1], [project]);
  assert.equal(st.ready, false);
  assert.deepEqual(st.activeGroupSiblings, ['req_111111111111']);
  assert.match(st.label, /順番待機中/);
});

test('CLI projects req add --after/--sequence-group/--sequence-order and req depend update cleanly', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-seq-cli-'));
  const origLog = console.log;
  const lines = [];
  console.log = (line) => lines.push(line);
  try {
    const store = createProjectStore({ file: join(dir, 'projects.json') });
    store.ensureDefault();
    const rc1 = await projectsCommand(['req', 'add', 'prj_000000000000'], {
      title: 'First step',
      'sequence-group': 'chain-1',
      'sequence-order': '1',
      json: true,
    }, { stateDir: dir });
    assert.equal(rc1, 0);
    const out1 = JSON.parse(lines.pop());
    const req1Id = out1.data.requirement.id;
    assert.equal(out1.data.requirement.sequenceGroup, 'chain-1');
    assert.equal(out1.data.requirement.sequenceOrder, 1);

    const rc2 = await projectsCommand(['req', 'add', 'prj_000000000000'], {
      title: 'Second step',
      after: req1Id,
      'sequence-group': 'chain-1',
      'sequence-order': '2',
      json: true,
    }, { stateDir: dir });
    assert.equal(rc2, 0);
    const out2 = JSON.parse(lines.pop());
    const req2Id = out2.data.requirement.id;
    assert.deepEqual(out2.data.requirement.afterRequirementIds, [req1Id]);
    assert.equal(out2.data.requirement.sequenceState.ready, false);

    // Clear afterRequirementIds via req depend
    const rc3 = await projectsCommand(['req', 'depend', 'prj_000000000000', req2Id], {
      'clear-after': true,
      'sequence-order': '3',
      json: true,
    }, { stateDir: dir });
    assert.equal(rc3, 0);
    const out3 = JSON.parse(lines.pop());
    assert.deepEqual(out3.data.requirement.afterRequirementIds, []);
    assert.equal(out3.data.requirement.sequenceOrder, 3);
  } finally {
    console.log = origLog;
    rmSync(dir, { recursive: true, force: true });
  }
});
