// The real Bridge stores mirror into bridge.db when LAA_BRIDGE_DB_MODE is set,
// and stay JSON-only when it is not.
import test from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { existsSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createProjectStore } from '../src/routes/projects.mjs';
import { projectRequirements } from '../src/routes/project-requirements.mjs';
import { createMonetInbox } from '../src/monet/inbox.mjs';
import { createAllStaffFollowupStore } from '../src/all-staff-followups.mjs';
import { createFlowStore } from '../src/flow/store.mjs';
import { createDecisionStore } from '../src/decisions/store.mjs';
import { createSessionStore } from '../src/sessions/store.mjs';
import { openBridgeDb } from '../src/store/bridge-db.mjs';
import { AREAS } from '../src/store/areas.mjs';
import { mirrorDocument } from '../src/store/mirror.mjs';
import { closeSharedDbs } from '../src/store/sqlite-store.mjs';

function withEnv(t, values) {
  const saved = Object.fromEntries(Object.keys(values).map((key) => [key, process.env[key]]));
  Object.assign(process.env, values);
  t.after(() => {
    for (const [key, value] of Object.entries(saved)) {
      if (value === undefined) delete process.env[key]; else process.env[key] = value;
    }
  });
}

test('stores stay JSON-only without LAA_BRIDGE_DB_MODE', (t) => {
  withEnv(t, { LAA_BRIDGE_DB_MODE: '' });
  delete process.env.LAA_BRIDGE_DB_MODE;
  const dir = mkdtempSync(join(tmpdir(), 'bridge-db-wiring-'));
  try {
    createProjectStore({ file: join(dir, 'projects.json') }).ensureDefault();
    assert.equal(existsSync(join(dir, 'bridge.db')), false);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('projects, inbox and follow-up stores mirror their writes in dual mode', (t) => {
  withEnv(t, { LAA_BRIDGE_DB_MODE: 'dual', LAA_BRIDGE_DB_MIRROR_DELAY_MS: '0' });
  const dir = mkdtempSync(join(tmpdir(), 'bridge-db-wiring-'));
  try {
    const projects = createProjectStore({ file: join(dir, 'projects.json') });
    projects.ensureDefault();
    projects.mutate((all) => {
      all.prj_000000000000.requirements = [{ id: 'req_000000000001', title: 't', details: '', source: 'owner', status: 'awaiting_decision', sessionIds: [], order: 1, updatedAt: 'x' }];
    });
    const inbox = createMonetInbox({ dir });
    inbox.offer({ kind: 'decision.answered', key: 'k1', decisionId: 'dec_00000000000000aa', handler: 'pipeline' });
    const followups = createAllStaffFollowupStore({ file: join(dir, 'all-staff-followups.json') });
    followups.mutate((doc) => { doc.items.push({ id: 'fup_000000000001', status: 'waiting', trigger: { type: 'manual' } }); });
    // Constructing the remaining stores must work in dual mode too.
    createFlowStore({ dir }).list();
    createDecisionStore({ dir });
    createSessionStore({ file: join(dir, 'sessions.json') }).all();

    const db = openBridgeDb(join(dir, 'bridge.db'));
    const n = (sql) => db.prepare(sql).get().n;
    assert.equal(n(`SELECT count(*) AS n FROM projects WHERE id = 'prj_000000000000'`), 1);
    assert.equal(n(`SELECT count(*) AS n FROM requirements WHERE status = 'awaiting_decision'`), 1);
    assert.equal(n('SELECT count(*) AS n FROM inbox_events'), 1);
    assert.equal(n('SELECT count(*) AS n FROM followups'), 1);
    assert.equal(n(`SELECT count(*) AS n FROM area_meta`), 3);
    assert.ok(n(`SELECT count(*) AS n FROM state_events WHERE op = 'insert'`) >= 4);
    db.close();
    // JSON remains the source of truth and is written as before.
    assert.equal(JSON.parse(readFileSync(join(dir, 'projects.json'), 'utf8')).projects.prj_000000000000.requirements.length, 1);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('short-lived Bridge CLI commands mirror dual-mode writes before exit without env delay override', () => {
  const dir = mkdtempSync(join(tmpdir(), 'bridge-db-cli-sync-'));
  const cliPath = join(dirname(fileURLToPath(import.meta.url)), '..', 'src', 'cli.mjs');
  try {
    writeFileSync(join(dir, 'bridge-db.mode'), 'dual\n', 'utf8');
    const env = { ...process.env, LAA_BRIDGE_STATE_DIR: dir };
    delete env.LAA_BRIDGE_DB_MODE;
    delete env.LAA_BRIDGE_DB_MIRROR_DELAY_MS;
    delete env.NODE_TEST_CONTEXT;
    delete env.LAA_LANE_ID;

    const created = JSON.parse(execFileSync(process.execPath, [cliPath, 'projects', 'rpc'], {
      env,
      encoding: 'utf8',
      input: JSON.stringify({
        op: 'create',
        body: { name: 'CLIミラー確認', instructions: '同期ミラーの確認' },
      }),
    }));
    const projectId = created.data.id;
    execFileSync(process.execPath, [cliPath, 'projects', 'rpc'], {
      env,
      encoding: 'utf8',
      input: JSON.stringify({
        op: 'requirement_add',
        project: projectId,
        etag: `"${created.data.version}"`,
        body: {
          title: 'CLI同期ミラーの要件確認',
          details: '短命CLIの終了前にbridge.dbへ反映されることを確認',
          source: 'owner',
        },
      }),
    });
    execFileSync(process.execPath, [
      cliPath, 'followups', 'add',
      '--title', 'CLI sync mirror regression check',
      '--instruction', 'Verify synchronous dual-mode mirror before exit',
      '--trigger', 'manual',
      '--json',
    ], { env, encoding: 'utf8' });

    const db = openBridgeDb(join(dir, 'bridge.db'));
    const projectsCount = db.prepare('SELECT count(*) AS n FROM projects').get().n;
    const reqCount = db.prepare('SELECT count(*) AS n FROM requirements').get().n;
    const followupsCount = db.prepare('SELECT count(*) AS n FROM followups').get().n;
    db.close();
    assert.ok(projectsCount >= 1, 'projects table must be mirrored before CLI exits');
    assert.equal(reqCount, 1, 'requirements table must reflect CLI write synchronously before exit');
    assert.equal(followupsCount, 1, 'followups table must reflect CLI write synchronously before exit');
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('createProjectStore idempotently normalizes legacy withdrawn awaiting_decision rows and clears mirror_rejects', async (t) => {
  withEnv(t, { LAA_BRIDGE_DB_MODE: 'dual', LAA_BRIDGE_DB_MIRROR_DELAY_MS: '0' });
  const dir = mkdtempSync(join(tmpdir(), 'bridge-db-withdrawn-norm-'));
  const file = join(dir, 'projects.json');
  const dbPath = join(dir, 'bridge.db');
  const projectsArea = AREAS.find((a) => a.area === 'projects');
  const legacyDoc = {
    schema: 3,
    projects: {
      prj_840cf609a123: {
        id: 'prj_840cf609a123',
        name: 'Studio',
        version: 329,
        createdAt: '2026-11-01T00:00:00.000Z',
        updatedAt: '2026-12-20T05:51:43.430Z',
        requirements: [
          {
            id: 'req_53df5232b8ef',
            title: 'Legacy withdrawn awaiting #1',
            source: 'owner',
            status: 'awaiting_decision',
            sessionIds: [],
            order: 46,
            updatedAt: '2026-12-09T23:55:12.479Z',
            withdrawnAt: '2026-12-09T23:55:12.479Z',
          },
          {
            id: 'req_aaaa00000001',
            title: 'Active awaiting_decision stays awaiting_decision',
            source: 'owner',
            status: 'awaiting_decision',
            sessionIds: [],
            order: 47,
            updatedAt: '2026-12-20T01:00:00.000Z',
          },
        ],
      },
      prj_edfcedd0785c: {
        id: 'prj_edfcedd0785c',
        name: 'ハーネス',
        version: 1702,
        createdAt: '2026-11-01T00:00:00.000Z',
        updatedAt: '2026-12-20T05:48:18.254Z',
        requirements: [
          {
            id: 'req_1f3e8e8b0654',
            title: 'Legacy withdrawn awaiting #2',
            source: 'owner',
            status: 'awaiting_decision',
            sessionIds: [],
            order: 25,
            updatedAt: '2026-12-12T10:53:23.517Z',
            withdrawnAt: '2026-12-12T10:53:23.517Z',
          },
          {
            id: 'req_8181a9a1edca',
            title: 'Legacy withdrawn awaiting #3',
            source: 'ai',
            status: 'awaiting_decision',
            sessionIds: [],
            order: 36,
            updatedAt: '2026-12-12T21:51:05.951Z',
            withdrawnAt: '2026-12-12T21:51:05.951Z',
          },
          {
            id: 'req_bbbb00000002',
            title: 'Withdrawn completed stays completed',
            source: 'owner',
            status: 'completed',
            sessionIds: [],
            order: 37,
            updatedAt: '2026-12-12T00:00:00.000Z',
            withdrawnAt: '2026-12-12T00:00:00.000Z',
          },
          {
            id: 'req_bbbb00000003',
            title: 'Withdrawn not_started stays not_started',
            source: 'owner',
            status: 'not_started',
            sessionIds: [],
            order: 38,
            updatedAt: '2026-12-12T00:00:00.000Z',
            withdrawnAt: '2026-12-12T00:00:00.000Z',
          },
        ],
      },
      prj_111111111111: {
        id: 'prj_111111111111',
        name: 'Unrelated',
        version: 7,
        createdAt: '2026-11-01T00:00:00.000Z',
        updatedAt: '2026-12-15T00:00:00.000Z',
        requirements: [
          {
            id: 'req_cccc00000004',
            title: 'Unrelated active requirement',
            source: 'owner',
            status: 'not_started',
            sessionIds: [],
            order: 0,
            updatedAt: '2026-12-15T00:00:00.000Z',
          },
        ],
      },
    },
  };
  try {
    writeFileSync(file, `${JSON.stringify(legacyDoc, null, 2)}\n`, { mode: 0o600 });
    // Seed bridge.db before reload to reproduce the 3 live check:withdrawn_not_awaiting rejects.
    const seedDb = openBridgeDb(dbPath);
    const seedStats = mirrorDocument(seedDb, projectsArea, legacyDoc, { file, force: true });
    assert.equal(seedStats.rejected, 3);
    assert.equal(seedDb.prepare(`SELECT count(*) AS n FROM mirror_rejects WHERE reason = 'check:withdrawn_not_awaiting'`).get().n, 3);
    seedDb.close();

    // First store boot normalizes the 3 legacy rows and clears mirror_rejects.
    const store = createProjectStore({ file });
    const rawAfter = JSON.parse(readFileSync(file, 'utf8'));
    const byId = (pid, rid) => rawAfter.projects[pid].requirements.find((r) => r.id === rid);

    assert.equal(byId('prj_840cf609a123', 'req_53df5232b8ef').status, 'in_progress');
    assert.equal(byId('prj_840cf609a123', 'req_53df5232b8ef').withdrawnAt, '2026-12-09T23:55:12.479Z');
    assert.equal(byId('prj_840cf609a123', 'req_53df5232b8ef').updatedAt, '2026-12-09T23:55:12.479Z');

    assert.equal(byId('prj_edfcedd0785c', 'req_1f3e8e8b0654').status, 'in_progress');
    assert.equal(byId('prj_edfcedd0785c', 'req_1f3e8e8b0654').withdrawnAt, '2026-12-12T10:53:23.517Z');
    assert.equal(byId('prj_edfcedd0785c', 'req_1f3e8e8b0654').updatedAt, '2026-12-12T10:53:23.517Z');

    assert.equal(byId('prj_edfcedd0785c', 'req_8181a9a1edca').status, 'in_progress');
    assert.equal(byId('prj_edfcedd0785c', 'req_8181a9a1edca').withdrawnAt, '2026-12-12T21:51:05.951Z');
    assert.equal(byId('prj_edfcedd0785c', 'req_8181a9a1edca').updatedAt, '2026-12-12T21:51:05.951Z');

    // Unrelated rows, statuses, and project versions remain untouched.
    assert.equal(byId('prj_840cf609a123', 'req_aaaa00000001').status, 'awaiting_decision');
    assert.equal(byId('prj_edfcedd0785c', 'req_bbbb00000002').status, 'completed');
    assert.equal(byId('prj_edfcedd0785c', 'req_bbbb00000003').status, 'not_started');
    assert.deepEqual(rawAfter.projects.prj_111111111111, legacyDoc.projects.prj_111111111111);
    assert.equal(rawAfter.projects.prj_840cf609a123.version, 329);
    assert.equal(rawAfter.projects.prj_edfcedd0785c.version, 1702);

    // projectRequirements() continues to filter out !item.withdrawnAt.
    assert.deepEqual(projectRequirements(store.get('prj_840cf609a123')).map((r) => r.id), ['req_aaaa00000001']);
    assert.deepEqual(projectRequirements(store.get('prj_edfcedd0785c')), []);

    const db = openBridgeDb(dbPath, { readOnly: true });
    assert.equal(db.prepare(`SELECT count(*) AS n FROM mirror_rejects WHERE reason = 'check:withdrawn_not_awaiting'`).get().n, 0);
    assert.equal(db.prepare('SELECT count(*) AS n FROM mirror_rejects').get().n, 0);
    const mirroredRows = db.prepare(`SELECT project_id, id, status, withdrawn_at FROM requirements WHERE id IN ('req_53df5232b8ef', 'req_1f3e8e8b0654', 'req_8181a9a1edca') ORDER BY id`).all();
    assert.deepEqual(mirroredRows.map((r) => ({ ...r })), [
      { project_id: 'prj_edfcedd0785c', id: 'req_1f3e8e8b0654', status: 'in_progress', withdrawn_at: '2026-12-12T10:53:23.517Z' },
      { project_id: 'prj_840cf609a123', id: 'req_53df5232b8ef', status: 'in_progress', withdrawn_at: '2026-12-09T23:55:12.479Z' },
      { project_id: 'prj_edfcedd0785c', id: 'req_8181a9a1edca', status: 'in_progress', withdrawn_at: '2026-12-12T21:51:05.951Z' },
    ]);
    const eventsAfterFirst = db.prepare('SELECT count(*) AS n FROM state_events').get().n;
    db.close();

    // Repeated store construction is strictly idempotent (no rewrite, no new state events).
    const mtimeAfterFirst = statSync(file).mtimeMs;
    const rawSnapshot = readFileSync(file, 'utf8');
    createProjectStore({ file });
    assert.equal(statSync(file).mtimeMs, mtimeAfterFirst);
    assert.equal(readFileSync(file, 'utf8'), rawSnapshot);
    const dbCheck = openBridgeDb(dbPath, { readOnly: true });
    assert.equal(dbCheck.prepare('SELECT count(*) AS n FROM state_events').get().n, eventsAfterFirst);
    dbCheck.close();

    // projects.mutate() also enforces the invariant on direct mutations and respects skipWrite.
    store.mutate((all, { skipWrite }) => {
      all.prj_840cf609a123.requirements[1].withdrawnAt = '2026-12-20T06:00:00.000Z';
      skipWrite();
    });
    assert.equal(statSync(file).mtimeMs, mtimeAfterFirst);

    store.mutate((all) => {
      all.prj_840cf609a123.requirements[1].withdrawnAt = '2026-12-20T06:00:00.000Z';
    });
    const afterMutate = JSON.parse(readFileSync(file, 'utf8')).projects.prj_840cf609a123.requirements[1];
    assert.equal(afterMutate.status, 'in_progress');
    assert.equal(afterMutate.withdrawnAt, '2026-12-20T06:00:00.000Z');
    const dbFinal = openBridgeDb(dbPath, { readOnly: true });
    assert.equal(dbFinal.prepare('SELECT count(*) AS n FROM mirror_rejects').get().n, 0);
    dbFinal.close();
  } finally {
    await closeSharedDbs();
    rmSync(dir, { recursive: true, force: true });
  }
});

test('createProjectStore legacy schema 2 upgrade also normalizes withdrawn awaiting_decision rows', () => {
  const dir = mkdtempSync(join(tmpdir(), 'bridge-schema2-withdrawn-'));
  const file = join(dir, 'projects.json');
  try {
    writeFileSync(file, JSON.stringify({
      schema: 2,
      projects: {
        prj_222222222222: {
          id: 'prj_222222222222',
          name: 'Legacy2',
          version: 1,
          createdAt: '2026-11-01T00:00:00.000Z',
          updatedAt: '2026-11-01T00:00:00.000Z',
          requirements: [
            { id: 'req_222222222222', title: 'Old', source: 'owner', status: 'awaiting_decision', withdrawnAt: '2026-11-02T00:00:00.000Z', sessionIds: [], order: 0, updatedAt: '2026-11-02T00:00:00.000Z' },
          ],
        },
      },
    }), { mode: 0o600 });
    createProjectStore({ file });
    const upgraded = JSON.parse(readFileSync(file, 'utf8'));
    assert.equal(upgraded.schema, 3);
    assert.equal(upgraded.projects.prj_222222222222.requirements[0].status, 'in_progress');
    assert.equal(upgraded.projects.prj_222222222222.requirements[0].withdrawnAt, '2026-11-02T00:00:00.000Z');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
