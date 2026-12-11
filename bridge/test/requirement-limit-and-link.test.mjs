import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { createProjectStore } from '../src/routes/projects.mjs';
import {
  MAX_OPEN_REQUIREMENTS,
  changeRequirement,
  isOpenRequirement,
  projectRequirements,
} from '../src/routes/project-requirements.mjs';
import { followupsCommand } from '../src/cli-followups.mjs';
import { createAllStaffFollowupStore } from '../src/all-staff-followups.mjs';

const SESSION = '20261202_100914_8144ae';
const BASE_S = Date.parse('2026-12-11T00:00:00Z') / 1000;

function makeHermes(dir) {
  mkdirSync(join(dir, 'profiles', 'laa-monet'), { recursive: true });
  writeFileSync(join(dir, 'laa-groups.json'), JSON.stringify({
    version: 1,
    groups: [{ id: 'all-staff', name: 'All Staff', session_id: SESSION }],
    direct: {},
  }));
  const db = new DatabaseSync(join(dir, 'profiles', 'laa-monet', 'state.db'));
  db.exec(`CREATE TABLE messages (id INTEGER PRIMARY KEY, session_id TEXT, role TEXT, content TEXT,
    timestamp REAL, display_kind TEXT, display_metadata TEXT, finish_reason TEXT, message_uid TEXT, active INTEGER DEFAULT 1)`);
  const insert = db.prepare(`INSERT INTO messages (session_id, role, content, timestamp, display_kind, display_metadata, finish_reason, message_uid)
    VALUES (?, ?, ?, ?, ?, ?, ?, ?)`);
  return {
    add({ content, at, uid }) {
      insert.run(SESSION, 'user', content, BASE_S + at, null, null, null, uid);
    },
    close() { db.close(); },
  };
}

function makeProject(totalCompleted, totalWithdrawn, totalOpen) {
  const requirements = [];
  let idx = 0;
  for (let i = 0; i < totalCompleted; i += 1) {
    requirements.push({
      id: `req_${String(idx).padStart(12, '0')}`,
      title: `完了要件${i}`,
      details: null,
      source: 'owner',
      status: 'completed',
      sessionIds: [],
      order: idx,
      updatedAt: '2026-12-10T00:00:00.000Z',
    });
    idx += 1;
  }
  for (let i = 0; i < totalWithdrawn; i += 1) {
    requirements.push({
      id: `req_${String(idx).padStart(12, '0')}`,
      title: `取下げ要件${i}`,
      details: null,
      source: 'owner',
      status: 'not_started',
      withdrawnAt: '2026-12-10T00:00:00.000Z',
      sessionIds: [],
      order: idx,
      updatedAt: '2026-12-10T00:00:00.000Z',
    });
    idx += 1;
  }
  for (let i = 0; i < totalOpen; i += 1) {
    requirements.push({
      id: `req_${String(idx).padStart(12, '0')}`,
      title: `未完了要件${i}`,
      details: null,
      source: 'owner',
      status: 'not_started',
      sessionIds: [],
      order: idx,
      updatedAt: '2026-12-10T00:00:00.000Z',
    });
    idx += 1;
  }
  return {
    id: 'prj_edfcedd0785c',
    name: 'ハーネス',
    version: 10,
    requirements,
    requirementDenominatorLog: [],
    createdAt: '2026-12-01T00:00:00.000Z',
    updatedAt: '2026-12-10T00:00:00.000Z',
  };
}

test('requirement_limit caps open requirements (200), allowing completed+withdrawn history beyond 200 without altering progress ratio', () => {
  const project = makeProject(175, 19, 6); // 200 total, 6 open (matches live Harness project)
  assert.equal(project.requirements.length, 200);
  const beforeActive = projectRequirements(project);
  const beforeCompleted = beforeActive.filter((r) => r.status === 'completed').length;
  assert.equal(beforeCompleted, 175);
  assert.equal(beforeActive.length, 181);

  const ok = changeRequirement(project, {
    action: 'add',
    body: { title: '201件目の新規要件', details: '完了履歴が200件でも追加できること', source: 'owner' },
    iso: '2026-12-11T00:00:00.000Z',
    belongs: () => true,
    author: 'monet',
  });
  assert.equal(ok, true);
  assert.equal(project.requirements.length, 201);

  const afterActive = projectRequirements(project);
  const afterCompleted = afterActive.filter((r) => r.status === 'completed').length;
  assert.equal(afterCompleted, 175);
  assert.equal(afterActive.length, 182);
  assert.equal(afterActive.filter(isOpenRequirement).length, 7);
  assert.equal(afterActive.at(-1).order, beforeActive.at(-1).order + 1);
});

test('requirement_limit rejects adding when open requirements reach MAX_OPEN_REQUIREMENTS (200)', () => {
  const full = makeProject(5, 3, MAX_OPEN_REQUIREMENTS);
  assert.throws(
    () => changeRequirement(full, {
      action: 'add',
      body: { title: '上限超過の未完了要件', source: 'owner' },
      iso: '2026-12-11T00:00:00.000Z',
      belongs: () => true,
      author: 'monet',
    }),
    (err) => err?.code === 'requirement_limit' && err?.status === 409,
  );
});

test('intake record isolates project link errors, exits 0, and link-projects is idempotent without resurrecting withdrawn requestIds', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'bridge-req-limit-'));
  const hermesDir = join(dir, 'hermes');
  const stateDir = join(dir, 'state');
  const hermes = makeHermes(dir);
  try {
    const projectStore = createProjectStore({ file: join(stateDir, 'projects.json') });
    projectStore.mutate((all) => {
      // Harness project at 200 open requirements -> forces 409 requirement_limit
      all.prj_edfcedd0785c = makeProject(0, 0, MAX_OPEN_REQUIREMENTS);
      // Hortensia project open -> succeeds
      all.prj_d82f97da13e4 = {
        id: 'prj_d82f97da13e4',
        name: 'Hortensia',
        version: 1,
        requirements: [],
        requirementDenominatorLog: [],
        createdAt: '2026-12-01T00:00:00.000Z',
        updatedAt: '2026-12-10T00:00:00.000Z',
      };
    });

    const msgUid = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    hermes.add({ content: '1. ハーネス設定を最適化して\n2. Hortensiaのチャット同期を直して', at: 10, uid: msgUid });

    const runCli = async (argv) => {
      let stdout = '';
      let stderr = '';
      const code = await followupsCommand(argv, {
        stateDir,
        hermesRoot: dir,
        now: () => (BASE_S + 30) * 1000,
        out: (s) => { stdout += s; },
        errOut: (s) => { stderr += s; },
      });
      return { code, json: stdout ? JSON.parse(stdout) : null, stderr };
    };

    // 1) intake record succeeds (exit 0) even when Harness fails with requirement_limit; Hortensia still links!
    const rec = await runCli([
      'intake', 'record', msgUid,
      '--item', '1=new:ハーネス設定を最適化して',
      '--item', '2=new:Hortensiaのチャット同期を直して',
      '--json',
    ]);
    assert.equal(rec.code, 0, rec.stderr);
    assert.equal(rec.json.ok, true);
    assert.equal(rec.json.data.created.length, 2);
    assert.equal(rec.json.data.projectLinks.length, 1);
    assert.equal(rec.json.data.projectLinks[0].projectId, 'prj_d82f97da13e4');
    assert.equal(rec.json.data.projectLinkErrors.length, 1);
    assert.equal(rec.json.data.projectLinkErrors[0].code, 'requirement_limit');
    assert.equal(rec.json.data.projectLinkErrors[0].projectId, 'prj_edfcedd0785c');

    // 2) Free one slot in Harness (complete one requirement), then run link-projects twice -> idempotent!
    projectStore.mutate((all) => {
      all.prj_edfcedd0785c.requirements[0].status = 'completed';
    });
    const link1 = await runCli(['link-projects', '--json']);
    assert.equal(link1.code, 0, link1.stderr);
    assert.equal(link1.json.data.projectLinks.length, 1);
    assert.equal(link1.json.data.projectLinks[0].projectId, 'prj_edfcedd0785c');
    assert.equal(link1.json.data.projectLinkErrors.length, 0);

    const reqId = link1.json.data.projectLinks[0].requirementId;
    const link2 = await runCli(['link-projects', '--json']);
    assert.equal(link2.code, 0);
    assert.equal(link2.json.data.scanned, 0);
    assert.equal(link2.json.data.projectLinks.length, 0);

    // 3) If owner withdraws the linked requirement AND followup loses its target, link-projects MUST NOT resurrect it!
    const fupStore = createAllStaffFollowupStore({ file: join(stateDir, 'all-staff-followups.json') });
    const fupId = link1.json.data.projectLinks[0].followupId;
    projectStore.mutate((all) => {
      const r = all.prj_edfcedd0785c.requirements.find((x) => x.id === reqId);
      r.withdrawnAt = '2026-12-11T01:00:00.000Z';
    });
    fupStore.mutate((doc) => {
      const f = doc.items.find((x) => x.id === fupId);
      f.target = null;
    });
    const countBefore = projectStore.get('prj_edfcedd0785c').requirements.length;
    const link3 = await runCli(['link-projects', '--json']);
    assert.equal(link3.code, 0);
    assert.equal(link3.json.data.projectLinks.length, 0);
    assert.equal(link3.json.data.skippedWithdrawn.length, 1);
    assert.equal(link3.json.data.skippedWithdrawn[0].requirementId, reqId);
    assert.equal(projectStore.get('prj_edfcedd0785c').requirements.length, countBefore);
  } finally {
    hermes.close();
    rmSync(dir, { recursive: true, force: true });
    rmSync(hermesDir, { recursive: true, force: true });
  }
});
