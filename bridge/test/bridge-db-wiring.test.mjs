// The real Bridge stores mirror into bridge.db when LAA_BRIDGE_DB_MODE is set,
// and stay JSON-only when it is not.
import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createProjectStore } from '../src/routes/projects.mjs';
import { createMonetInbox } from '../src/monet/inbox.mjs';
import { createAllStaffFollowupStore } from '../src/all-staff-followups.mjs';
import { createFlowStore } from '../src/flow/store.mjs';
import { createDecisionStore } from '../src/decisions/store.mjs';
import { createSessionStore } from '../src/sessions/store.mjs';
import { openBridgeDb } from '../src/store/bridge-db.mjs';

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
