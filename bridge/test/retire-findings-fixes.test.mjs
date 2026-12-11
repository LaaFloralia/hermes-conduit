import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { createProjectStore } from '../src/routes/projects.mjs';
import { createFlowRequirements } from '../src/flow/requirements.mjs';
import { detectReportDebt } from '../src/all-staff-report-debt.mjs';
import { createDecisionStore } from '../src/decisions/store.mjs';
import { createMonetInbox } from '../src/monet/inbox.mjs';
import { createFlowStore } from '../src/flow/store.mjs';
import { createFlowPipeline } from '../src/flow/pipeline.mjs';
import { loadFlowConfig } from '../src/flow/config.mjs';
import { BridgeError } from '../src/errors.mjs';

test('requirements.forSession prioritizes open/incomplete requirements over completed ones on the same session', (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-req-forsession-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const now = () => Date.parse('2026-12-12T00:00:00Z');
  const projects = createProjectStore({ file: join(dir, 'projects.json'), now });
  projects.mutate((all) => {
    all.prj_1 = {
      id: 'prj_1', name: 'Test', nameSource: 'owner', version: 1,
      createdAt: '2026-12-12T00:00:00.000Z', updatedAt: '2026-12-12T00:00:00.000Z',
      requirements: [
        { id: 'req_done', title: 'Done req', status: 'completed', sessionIds: ['ses_shared'], order: 0 },
        { id: 'req_open', title: 'Open req', status: 'in_progress', sessionIds: ['ses_shared'], order: 1 },
      ],
    };
  });
  const reqs = createFlowRequirements({ projects, now });
  assert.equal(reqs.forSession('prj_1', 'ses_shared')?.id, 'req_open');
  // Falls back to completed requirement if all linked requirements are closed.
  reqs.update('prj_1', 'req_open', { status: 'completed' }, 'monet');
  assert.equal(reqs.forSession('prj_1', 'ses_shared')?.id, 'req_done');
});

test('all-staff-report-debt treats waiting_capacity and queued sessions as running, not returned', () => {
  const nowMs = Date.parse('2026-12-12T01:00:00Z');
  const sessionIndex = new Map([
    ['ses_cap', { id: 'ses_cap', phase: 'waiting_capacity', updatedAt: '2026-12-12T00:55:00Z' }],
    ['ses_q', { id: 'ses_q', phase: 'queued', updatedAt: '2026-12-12T00:55:00Z' }],
  ]);
  const result = detectReportDebt({
    items: [
      {
        id: 'fup_cap',
        kind: 'request',
        status: 'in_progress',
        createdAt: '2026-12-12T00:00:00Z',
        linkedSessionId: 'ses_cap',
        linkedSessionIds: ['ses_cap'],
      },
      {
        id: 'fup_q',
        kind: 'request',
        status: 'in_progress',
        createdAt: '2026-12-12T00:00:00Z',
        linkedSessionId: 'ses_q',
        linkedSessionIds: ['ses_q'],
      },
    ],
    sessionIndex,
    projectsById: new Map(),
    nowMs,
  });
  assert.equal(result.work.length, 2);
  assert.ok(result.work.every((w) => w.work.state === 'running'));
  assert.equal(result.debt.entries.length, 0);
});

test('pipeline consumeRaised falls back to Monet inbox when forwardTo session is archived or send throws agent_archived', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-consume-raised-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  let clock = Date.parse('2026-12-12T00:00:00Z');
  const now = () => clock;
  const P = 'prj_000000000001';
  const R = 'req_000000000001';
  const S = 'ses_0000000000000001';
  const projects = createProjectStore({ file: join(dir, 'projects.json'), now });
  projects.mutate((all) => {
    all[P] = {
      id: P, name: 'P', nameSource: 'owner', version: 1,
      createdAt: new Date(clock).toISOString(), updatedAt: new Date(clock).toISOString(),
      requirements: [{ id: R, title: 'R', status: 'awaiting_decision', sessionIds: [S], order: 0 }],
    };
  });
  const sessionStore = {
    get: (id) => (id === S ? { id: S, projectId: P, archivedAt: null } : null),
    all: () => [{ id: S, projectId: P, archivedAt: null }],
  };
  const decisionStore = createDecisionStore({ dir, now });
  const inbox = createMonetInbox({ dir, now });
  const flows = createFlowStore({ dir, now });
  const requirements = createFlowRequirements({ projects, now });
  const runners = {
    async send() { throw new BridgeError(409, 'agent_archived', 'archived'); },
  };
  const pipeline = createFlowPipeline({
    flows, inbox, requirements, projects, sessionStore, decisionStore, runners,
    config: () => loadFlowConfig({ apiOverride: false }), now,
  });

  const { decision } = decisionStore.add({
    requestId: 'req-dec-archived',
    title: '確認事項',
    summary: '方向を選択してください',
    options: [{ label: '案A', recommended: true }, { label: '案B' }],
    impact: '【必ず社長：方針】',
  });
  // Seed the inbox event that originally raised this decision with forwardTo: S
  const raisedEv = inbox.offer({
    kind: 'session.returned', key: `${S}:1`, handler: 'monet',
    sessionId: S, projectId: P, requirementId: R,
    origin: 'laa-bridge', packet: { forwardTo: S },
  }).event;
  inbox.annotate(raisedEv.id, { decisionId: decision.id, packet: { forwardTo: S } });
  inbox.ack(raisedEv.id, { verdict: 'needs_owner', note: 'raised' }, { by: 'monet' });

  clock += 1000;
  decisionStore.reserve(decision.id, 'owner-device', { requestId: 'owner-k1', optionIndex: 0 });
  clock += 1000;
  pipeline.scan();
  await pipeline.consume();

  const updated = decisionStore.get(decision.id);
  assert.equal(updated.delivery.state, 'delivered');
  const fallback = inbox.list({ limit: 50 }).find((e) => e.key === `${decision.id}:fallback`);
  assert.ok(fallback, 'fallback monet inbox event must be created');
  assert.equal(fallback.handler, 'monet');
  assert.equal(fallback.packet.fallbackReason, 'agent_archived');
  assert.equal(fallback.packet.originalSessionId, S);
  assert.equal(requirements.get(P, R)?.status, 'in_progress');
});
