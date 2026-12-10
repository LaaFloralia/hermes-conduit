import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { isOpenRequirement, openRequirementsSummary } from '../src/routes/project-requirements.mjs';
import { projectsCommand } from '../src/cli-projects.mjs';

const req = (id, status, extra = {}) => ({ id, title: id, status, order: 0, sessionIds: [], ...extra });

test('a withdrawn requirement is never open, whatever status it kept', () => {
  assert.equal(isOpenRequirement(req('req_000000000001', 'in_progress')), true);
  assert.equal(isOpenRequirement(req('req_000000000002', 'in_progress', { withdrawnAt: '2026-12-09T00:00:00Z' })), false);
  assert.equal(isOpenRequirement(req('req_000000000003', 'not_started', { withdrawnAt: '2026-12-09T00:00:00Z' })), false);
  assert.equal(isOpenRequirement(req('req_000000000004', 'completed')), false);
  assert.equal(isOpenRequirement(null), false);
});

test('open summary excludes withdrawn and completed rows and archived projects unless asked', () => {
  const projects = [
    { id: 'prj_000000000001', name: 'A', requirements: [
      req('req_00000000000a', 'in_progress'),
      req('req_00000000000b', 'in_progress', { withdrawnAt: '2026-12-09T00:00:00Z' }),
      req('req_00000000000c', 'completed'),
      req('req_00000000000d', 'awaiting_decision'),
    ] },
    { id: 'prj_000000000002', name: 'B', archivedAt: '2026-12-01T00:00:00Z', requirements: [req('req_00000000000e', 'not_started')] },
  ];
  const summary = openRequirementsSummary(projects);
  assert.equal(summary.open, 2);
  assert.deepEqual(summary.byStatus, { in_progress: 1, awaiting_decision: 1 });
  assert.equal(summary.withdrawnExcluded, 1);
  assert.deepEqual(summary.items.map((row) => row.id), ['req_00000000000a', 'req_00000000000d']);
  assert.equal(openRequirementsSummary(projects, { includeArchived: true }).open, 3);
});

test('laa-bridge projects open reads the store and reports withdrawn exclusions', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-open-reqs-'));
  const now = '2026-12-10T00:00:00.000Z';
  writeFileSync(join(dir, 'projects.json'), JSON.stringify({ schema: 3, projects: {
    prj_000000000001: { id: 'prj_000000000001', name: 'A', nameSource: 'owner', version: 1, createdAt: now, updatedAt: now, files: [],
      requirements: [req('req_00000000000a', 'not_started', { createdAt: now, updatedAt: now }),
        req('req_00000000000b', 'in_progress', { createdAt: now, updatedAt: now, withdrawnAt: now })] },
  } }));
  const lines = [];
  const original = console.log;
  console.log = (line) => lines.push(line);
  t.after(() => { console.log = original; });
  assert.equal(await projectsCommand(['open'], { json: true }, { stateDir: dir }), 0);
  const { data } = JSON.parse(lines.at(-1));
  assert.equal(data.open, 1);
  assert.equal(data.withdrawnExcluded, 1);
  assert.equal(data.items[0].id, 'req_00000000000a');
});
