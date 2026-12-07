import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createJsonFile } from '../src/routes/state-file.mjs';
import { createStateFile, resolveDbMode } from '../src/store/sqlite-store.mjs';
import { openBridgeDb, setEnforceCascade } from '../src/store/bridge-db.mjs';
import { AREAS, areaForFile } from '../src/store/areas.mjs';
import { compareShadow, documentHash, mirrorDocument, rebuildDocument } from '../src/store/mirror.mjs';
import { importState } from '../src/store/importer.mjs';

const tempDir = () => mkdtempSync(join(tmpdir(), 'bridge-db-'));
const area = (name) => AREAS.find((a) => a.area === name);
const count = (db, sql, ...args) => db.prepare(sql).get(...args).n;

function projectsDoc() {
  return {
    schema: 2,
    projects: {
      prj_a: { id: 'prj_a', name: 'A', version: 1, requirements: [
        { id: 'req_1', title: 'one', status: 'awaiting_decision', note: 'waits on dec_00000000000000aa', order: 1 },
        { id: 'req_2', title: 'two', status: 'completed', verifiedBy: null, order: 2,
          acceptance: [{ id: 'a1', text: 'tests', check: 'true', status: 'passed', note: null, checkedAt: null }, { id: 'a2', text: 'looks right', check: null, status: 'open' }] },
      ] },
      prj_b: { id: 'prj_b', name: 'B', archivedAt: '2026-11-23T00:00:00.000Z', version: 1 },
    },
  };
}
const decisionsDoc = (status = 'open') => ({ schema: 1, records: [{ id: 'dec_00000000000000aa', status, title: 't', createdAt: 'x', updatedAt: 'x' }], operations: {}, notifications: {} });

test('mode resolution defaults to off and off returns the plain createJsonFile interface', () => {
  assert.equal(resolveDbMode({}), 'off');
  assert.equal(resolveDbMode({ LAA_BRIDGE_DB_MODE: 'bogus' }), 'off');
  assert.equal(resolveDbMode({ LAA_BRIDGE_DB_MODE: 'shadow' }), 'shadow');
  const dir = tempDir();
  try {
    assert.equal(resolveDbMode({}, dir), 'off');
    writeFileSync(join(dir, 'bridge-db.mode'), 'dual\n');
    assert.equal(resolveDbMode({}, dir), 'dual');
    assert.equal(resolveDbMode({ LAA_BRIDGE_DB_MODE: 'off' }, dir), 'off', 'the environment wins');
    writeFileSync(join(dir, 'bridge-db.mode'), 'garbage');
    assert.equal(resolveDbMode({}, dir), 'off');
    rmSync(join(dir, 'bridge-db.mode'));
    const store = createStateFile({ file: join(dir, 'projects.json'), env: {} });
    const plain = createJsonFile({ file: join(dir, 'other.json') });
    assert.deepEqual(Object.keys(store).sort(), Object.keys(plain).sort());
    assert.equal(store.mirrorStatus, undefined);
    // Unknown files are never mirrored, whatever the mode.
    assert.equal(createStateFile({ file: join(dir, 'state-unknown.json'), mode: 'dual' }).mirrorStatus, undefined);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('dual-write mirrors every committed write, honours skipWrite and keeps JSON the source of truth', () => {
  const dir = tempDir();
  try {
    const file = join(dir, 'all-staff-followups.json');
    const store = createStateFile({ file, schema: 1, initial: () => ({ items: [] }), mode: 'dual', mirrorDelayMs: 0 });
    store.mutate((doc) => { doc.items.push({ id: 'fup_1', status: 'waiting', trigger: { type: 'session_completed', sessionIds: ['ses_1'] } }); });
    store.mutate((doc, { skipWrite }) => { doc.items[0].status = 'ready'; skipWrite(); });
    const db = openBridgeDb(join(dir, 'bridge.db'));
    assert.equal(count(db, `SELECT count(*) AS n FROM followups WHERE id = 'fup_1' AND status = 'waiting'`), 1);
    assert.equal(store.mirrorStatus().mirrors, 1, 'skipWrite must not mirror');
    store.mutate((doc) => { doc.items[0].status = 'ready'; });
    assert.equal(count(db, `SELECT count(*) AS n FROM followups WHERE status = 'ready'`), 1);
    assert.equal(count(db, `SELECT count(*) AS n FROM state_events WHERE entity = 'followups' AND op = 'update'`), 1);
    store.mutate((doc) => { doc.items = []; });
    assert.equal(count(db, 'SELECT count(*) AS n FROM followups'), 0);
    assert.equal(count(db, `SELECT count(*) AS n FROM state_events WHERE op = 'delete'`), 1);
    assert.deepEqual(JSON.parse(readFileSync(file, 'utf8')).items, []);
    db.close();
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('a broken bridge.db never fails the JSON write', () => {
  const dir = tempDir();
  try {
    writeFileSync(join(dir, 'bridge.db'), 'not a database');
    const lines = [];
    const store = createStateFile({ file: join(dir, 'decisions.json'), initial: () => ({ records: [] }), mode: 'dual', mirrorDelayMs: 0, log: (l) => lines.push(l) });
    store.mutate((doc) => { doc.records.push({ id: 'dec_00000000000000aa', status: 'open' }); });
    assert.equal(JSON.parse(readFileSync(join(dir, 'decisions.json'), 'utf8')).records.length, 1);
    assert.equal(store.mirrorStatus().errors, 1);
    assert.equal(lines.length, 1);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('CHECK rejects a withdrawn awaiting_decision requirement; the rest mirrors and the reject is listed', () => {
  const db = openBridgeDb(':memory:');
  const doc = projectsDoc();
  doc.projects.prj_a.requirements.push({ id: 'req_3', title: 'bad', status: 'awaiting_decision', withdrawnAt: '2026-11-30T00:00:00.000Z', order: 3 });
  const stats = mirrorDocument(db, area('projects'), doc);
  assert.equal(stats.rejected, 1);
  assert.match(stats.rejects[0].reason, /withdrawn_not_awaiting|status = 'awaiting_decision'/);
  assert.equal(count(db, 'SELECT count(*) AS n FROM requirements'), 2);
  assert.equal(count(db, `SELECT count(*) AS n FROM mirror_rejects WHERE entity_id = 'req_3'`), 1);
  assert.throws(() => db.prepare(`INSERT INTO requirements (id, project_id, status, withdrawn_at, ord, doc) VALUES ('x', 'prj_a', 'awaiting_decision', 'now', 0, '{}')`).run(), /CHECK constraint failed/);
  assert.throws(() => db.prepare(`INSERT INTO requirements (id, project_id, status, ord, doc) VALUES ('y', 'prj_a', 'withdrawn', 0, '{}')`).run(), /CHECK constraint failed/);
  // Fixing the record clears the reject on the next pass.
  doc.projects.prj_a.requirements[2].status = 'in_progress';
  mirrorDocument(db, area('projects'), doc);
  assert.equal(count(db, 'SELECT count(*) AS n FROM mirror_rejects'), 0);
  db.close();
});

test('acceptance checks and decision links are indexed from requirement records', () => {
  const db = openBridgeDb(':memory:');
  mirrorDocument(db, area('projects'), projectsDoc());
  const checks = db.prepare('SELECT check_id, type, command, expect_exit FROM acceptance_checks ORDER BY check_id').all().map((r) => ({ ...r }));
  assert.deepEqual(checks, [
    { check_id: 'a1', type: 'command', command: 'true', expect_exit: 0 },
    { check_id: 'a2', type: 'human_visual', command: null, expect_exit: null },
  ]);
  assert.equal(count(db, `SELECT count(*) AS n FROM decision_links WHERE decision_id = 'dec_00000000000000aa' AND requirement_id = 'req_1'`), 1);
  db.close();
});

test('closing a decision records the stranded requirement; with enforce_cascade it moves on in the same transaction', () => {
  const db = openBridgeDb(':memory:');
  mirrorDocument(db, area('projects'), projectsDoc());
  mirrorDocument(db, area('decisions'), decisionsDoc('open'));
  assert.equal(count(db, 'SELECT count(*) AS n FROM v_stale_awaiting_decision'), 0, 'an open decision still blocks it');
  mirrorDocument(db, area('decisions'), decisionsDoc('answered'));
  assert.equal(count(db, `SELECT count(*) AS n FROM state_events WHERE op = 'invariant' AND entity_id = 'req_1'`), 1);
  assert.equal(db.prepare(`SELECT status FROM requirements WHERE id = 'req_1'`).get().status, 'awaiting_decision', 'shadow phase only records');
  assert.equal(count(db, 'SELECT count(*) AS n FROM v_stale_awaiting_decision'), 1);

  setEnforceCascade(db, true);
  mirrorDocument(db, area('decisions'), decisionsDoc('open'));
  mirrorDocument(db, area('decisions'), decisionsDoc('withdrawn'));
  const row = db.prepare(`SELECT status, doc, doc_hash FROM requirements WHERE id = 'req_1'`).get();
  assert.equal(row.status, 'in_progress');
  assert.equal(JSON.parse(row.doc).status, 'in_progress');
  assert.equal(row.doc_hash, null, 'the next JSON mirror rewrites the row');
  assert.equal(count(db, `SELECT count(*) AS n FROM state_events WHERE op = 'cascade' AND entity_id = 'req_1'`), 1);
  db.close();
});

test('state_events is append-only', () => {
  const db = openBridgeDb(':memory:');
  mirrorDocument(db, area('decisions'), decisionsDoc());
  assert.throws(() => db.exec(`UPDATE state_events SET op = 'delete'`), /append-only/);
  assert.throws(() => db.exec('DELETE FROM state_events'), /append-only/);
  db.close();
});

test('every area round-trips: rebuild from rows equals the JSON document and an unchanged pass writes nothing', () => {
  const db = openBridgeDb(':memory:');
  const docs = {
    projects: projectsDoc(),
    decisions: decisionsDoc('answered'),
    followups: { schema: 1, items: [{ id: 'fup_1', status: 'waiting', trigger: { type: 'manual' } }], intake: { m: { text: 'x' } }, intakeSince: 'z' },
    inbox: { schema: 1, since: 's', events: [{ id: 'evt_000000000001', kind: 'session.returned', state: 'acked', sessionId: 'ses_aa', verdict: { verdict: 'verified', by: 'monet' } }] },
    flows: { schema: 1, flows: { flw_1: { id: 'flw_1', state: 'reported', projectId: 'prj_a' } } },
    sessions: { schema: 3, sessions: { ses_aa: { id: 'ses_aa', phase: 'awaiting_review', daemonStatus: 'idle', delegate: { sessionId: '01A2-UUID' } } }, streams: { ses_aa: { lastSeq: 4, events: [] } } },
  };
  for (const a of AREAS) {
    mirrorDocument(db, a, docs[a.area]);
    assert.equal(documentHash(rebuildDocument(db, a)), documentHash(docs[a.area]), a.area);
    assert.equal(compareShadow(db, a, docs[a.area]).match, true, a.area);
    const again = mirrorDocument(db, a, docs[a.area]);
    assert.equal(again.inserted + again.updated + again.deleted, 0, `${a.area} unchanged pass`);
  }
  assert.equal(db.prepare('SELECT delegate_session_id AS d FROM sessions').get().d, '01a2-uuid');
  assert.equal(count(db, 'SELECT count(*) AS n FROM v_idle_verified_sessions'), 1);
  // A divergent JSON document is reported once per distinct pair of hashes.
  const changed = structuredClone(docs.flows);
  changed.flows.flw_1.state = 'failed';
  assert.equal(compareShadow(db, area('flows'), changed).match, false);
  compareShadow(db, area('flows'), changed);
  assert.equal(count(db, `SELECT count(*) AS n FROM state_events WHERE op = 'shadow_mismatch'`), 1);
  db.close();
});

test('duplicate and missing ids are rejected instead of silently merged', () => {
  const db = openBridgeDb(':memory:');
  const stats = mirrorDocument(db, area('decisions'), { schema: 1, records: [{ id: 'dec_1', status: 'open' }, { id: 'dec_1', status: 'answered' }, { status: 'open' }] });
  assert.deepEqual(stats.rejects.map((r) => r.reason).sort(), ['duplicate_id', 'missing_id']);
  assert.equal(db.prepare('SELECT status FROM decisions').get().status, 'open');
  db.close();
});

test('shadow mode compares reads against bridge.db and records a mismatch after an out-of-band JSON edit', () => {
  const dir = tempDir();
  try {
    const file = join(dir, 'requirement-flows.json');
    const store = createStateFile({ file, initial: () => ({ flows: {} }), mode: 'shadow', mirrorDelayMs: 0, shadowIntervalMs: 0 });
    store.mutate((doc) => { doc.flows.flw_1 = { id: 'flw_1', state: 'intake' }; });
    store.readView();
    assert.equal(store.mirrorStatus().lastShadow.match, true);
    // Another writer (or a hand edit) bypasses the mirror.
    const doc = JSON.parse(readFileSync(file, 'utf8'));
    doc.flows.flw_1.state = 'failed';
    writeFileSync(file, JSON.stringify(doc));
    store.readView();
    assert.equal(store.mirrorStatus().lastShadow.match, false);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('coalesced mirroring reads the newest file when the timer fires', async () => {
  const dir = tempDir();
  try {
    const store = createStateFile({ file: join(dir, 'monet-inbox.json'), initial: () => ({ since: 's', events: [] }), mode: 'dual', mirrorDelayMs: 5 });
    for (let i = 0; i < 5; i += 1) store.mutate((doc) => { doc.events.push({ id: `evt_00000000000${i}`, kind: 'session.returned', state: 'new' }); });
    await new Promise((resolve) => setTimeout(resolve, 30));
    assert.equal(store.mirrorStatus().mirrors, 1);
    const db = openBridgeDb(join(dir, 'bridge.db'));
    assert.equal(count(db, 'SELECT count(*) AS n FROM inbox_events'), 5);
    db.close();
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('importer reports counts, round-trip results and the cleansing list without touching the JSON copy', () => {
  const dir = tempDir();
  try {
    const stateDir = join(dir, 'state');
    const planDir = join(dir, 'plans');
    const doc = projectsDoc();
    doc.projects.prj_a.requirements.push({ id: 'req_3', title: 'withdrawn but waiting', status: 'awaiting_decision', withdrawnAt: 'w', order: 3 });
    doc.projects.prj_c = { id: 'prj_c', name: 'C5検証プロジェクト（使い捨て）', archivedAt: 'a', requirements: [{ id: 'req_9', status: 'in_progress', withdrawnAt: 'w', order: 1 }] };
    const files = {
      'projects.json': doc,
      'decisions.json': decisionsDoc('answered'),
      'all-staff-followups.json': { schema: 1, items: [{ id: 'fup_1', status: 'waiting', trigger: { type: 'session_completed', sessionIds: ['01A2-UUID'] } }] },
      'monet-inbox.json': { schema: 1, since: 's', events: [{ id: 'evt_000000000001', kind: 'session.returned', state: 'acked', sessionId: 'ses_aa', verdict: { verdict: 'verified' } }] },
      'sessions.json': { schema: 3, sessions: { ses_aa: { id: 'ses_aa', phase: 'awaiting_review', daemonStatus: 'idle', delegate: { sessionId: '01A2-UUID' } } }, streams: {} },
    };
    mkdirSync(stateDir, { recursive: true });
    mkdirSync(planDir, { recursive: true });
    for (const [name, value] of Object.entries(files)) writeFileSync(join(stateDir, name), JSON.stringify(value));
    writeFileSync(join(planDir, 'p.json'), JSON.stringify({ plan: {}, tasks: { t1: { status: 'error', sessionId: 's', sessionStatus: 'closed' }, t2: { status: 'done' } } }));
    const before = readFileSync(join(stateDir, 'projects.json'), 'utf8');
    const report = importState({ stateDir, dbPath: join(dir, 'bridge.db'), orchestrateDir: planDir });
    assert.equal(readFileSync(join(stateDir, 'projects.json'), 'utf8'), before);
    assert.equal(report.counts.requirements, 3);
    assert.equal(report.counts.mirror_rejects, 1);
    const issues = report.cleansing.map((row) => `${row.issue}:${row.id}`).sort();
    assert.deepEqual(issues, [
      'awaiting_decision_with_withdrawnAt:req_3',
      'awaiting_decision_without_open_decision:req_1',
      'disposable_project_open:prj_c',
      'followup_blocked_on_idle_verified_session:fup_1',
      'orchestrate_task_error:p/t1',
    ]);
    assert.ok(report.cleansing.every((row) => row.applied === false));
    assert.deepEqual(report.shadow.find((s) => s.area === 'decisions').match, true);
    assert.equal(report.areas.find((a) => a.area === 'requirement-flows' || a.file === 'requirement-flows.json').missing, true);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('areaForFile maps only the six mirrored state files', () => {
  assert.deepEqual(AREAS.map((a) => a.file), ['projects.json', 'decisions.json', 'all-staff-followups.json', 'monet-inbox.json', 'requirement-flows.json', 'sessions.json']);
  assert.equal(areaForFile('/x/y/sessions.json').area, 'sessions');
  assert.equal(areaForFile('/x/y/state.json'), null);
});

test('an area written before the mirror was enabled is seeded on first read', () => {
  const dir = tempDir();
  try {
    const file = join(dir, 'requirement-flows.json');
    writeFileSync(file, JSON.stringify({ schema: 1, flows: { flw_1: { id: 'flw_1', state: 'reported' } } }));
    const store = createStateFile({ file, initial: () => ({ flows: {} }), mode: 'dual', mirrorDelayMs: 0 });
    store.readView();
    store.readView();
    assert.equal(store.mirrorStatus().mirrors, 1);
    const db = openBridgeDb(join(dir, 'bridge.db'));
    assert.equal(count(db, 'SELECT count(*) AS n FROM flows'), 1);
    assert.equal(db.prepare('PRAGMA wal_autocheckpoint').get().wal_autocheckpoint, 1000);
    assert.equal(db.prepare('PRAGMA journal_size_limit').get().journal_size_limit, 16777216);
    db.close();
  } finally { rmSync(dir, { recursive: true, force: true }); }
});
