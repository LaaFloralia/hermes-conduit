import assert from 'node:assert/strict';
import test from 'node:test';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { daemonAdapter, daemonSessionID, snapshot } from '../src/sessions/daemon.mjs';
import { createSessionService, sessionReadiness } from '../src/sessions/service.mjs';
import { createSessionStore } from '../src/sessions/store.mjs';
import { createRunners } from '../src/flow/runners.mjs';
import { startBridge } from './helpers.mjs';

test('D5: waiting_capacity maps to phase waiting_capacity and readiness waiting (not working), keeping composer enabled for owner-jump', async (t) => {
  const waitingObj = {
    reason: 'slots_full',
    detail: '5 running >= 5',
    since: '2026-12-10T10:34:30.452Z',
    position: 1,
    source: 'flow',
  };
  const agentRow = {
    id: 'agent-wait-1',
    title: 'Waiting task',
    provider: 'antigravity',
    model: 'gemini-4-neon',
    effectiveThinkingOptionId: 'high',
    createdAt: '2026-12-10T10:00:00.000Z',
    updatedAt: '2026-12-10T10:34:30.452Z',
    status: 'waiting_capacity',
    activeTurn: null,
    waiting: waitingObj,
    queued: 1,
    engine: 'laa-work',
    labels: {},
  };

  const snap = snapshot(agentRow, Date.parse('2026-12-10T10:35:00.000Z'));
  assert.equal(snap.phase, 'waiting_capacity');
  assert.equal(snap.daemonStatus, 'waiting_capacity');
  assert.deepEqual(snap.waiting, waitingObj);
  assert.equal(sessionReadiness(snap), 'waiting');
  assert.equal(sessionReadiness({ daemonStatus: 'running', activeTurn: true, phase: 'running' }), 'working');
  assert.equal(sessionReadiness({ daemonStatus: 'idle', activeTurn: false, phase: 'awaiting_review' }), 'ready');

  const calls = [];
  const client = {
    close: async () => {},
    getLastServerInfoMessage: () => ({ features: { agentThinkingUpdate: true } }),
    fetchWorkspaces: async () => ({ entries: [], pageInfo: { nextCursor: null } }),
    fetchAgents: async () => ({ entries: [{ agent: agentRow }], pageInfo: { nextCursor: null } }),
    fetchAgent: async ({ agentId }) => ({ agent: agentId === agentRow.id ? agentRow : null }),
    sendMessage: async (id, text, opts) => {
      calls.push({ op: 'send', id, text, opts });
      return { accepted: true, queued: false };
    },
    cancelAgent: async (id) => {
      calls.push({ op: 'cancel', id });
      agentRow.status = 'idle';
      agentRow.waiting = null;
      agentRow.queued = 0;
      return { ...agentRow, dropped: [] };
    },
  };
  const daemon = daemonAdapter({ connect: async () => client, now: () => Date.parse('2026-12-10T10:35:00.000Z') });
  const bridge = await startBridge({ sessions: { daemon, notify: async () => {}, outboxPollMs: 0 } });
  t.after(() => bridge.close());
  const token = await bridge.token();

  const listed = await bridge.request('/v1/sessions', { token });
  assert.equal(listed.status, 200);
  const item = listed.body.data.items[0];
  assert.equal(item.phase, 'waiting_capacity');
  assert.equal(item.daemonStatus, 'waiting_capacity');
  assert.equal(item.readiness, 'waiting');
  assert.deepEqual(item.waiting, waitingObj);
  assert.equal(item.queued, 1);

  // Owner sends while waiting_capacity: delivered directly with owner signature & source='bridge',
  // without cancelling the session (so engine #drain owner-jump runs it immediately).
  const sid = daemonSessionID(agentRow.id);
  const sent = await bridge.request(`/v1/sessions/${sid}/messages`, {
    method: 'POST',
    token,
    key: 'owner-jump-1',
    body: { message: '社長の優先メッセージ' },
  });
  assert.equal(sent.status, 202);
  assert.equal(sent.body.data.queued, false);
  assert.equal(calls.filter((c) => c.op === 'cancel').length, 0, 'waiting_capacity owner send does not cancel');
  const sendCall = calls.find((c) => c.op === 'send');
  assert.ok(sendCall);
  assert.equal(sendCall.text, '社長の優先メッセージ');
  assert.equal(sendCall.opts.source, 'bridge');
  assert.equal(sendCall.opts.origin?.kind, 'laa-bridge');
  assert.equal(sendCall.opts.interrupt, undefined);
});

test('D4: flow runner send propagates source: flow through Bridge service and daemon without owner signature', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'bridge-flow-source-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const agentRow = {
    id: 'agent-flow-1',
    title: 'Flow task',
    provider: 'antigravity',
    model: 'gemini-4-neon',
    createdAt: '2026-12-10T10:00:00.000Z',
    updatedAt: '2026-12-10T10:01:00.000Z',
    status: 'idle',
    activeTurn: null,
    engine: 'laa-work',
    labels: {},
  };
  const calls = [];
  const client = {
    close: async () => {},
    getLastServerInfoMessage: () => ({ features: {} }),
    fetchWorkspaces: async () => ({ entries: [], pageInfo: { nextCursor: null } }),
    fetchAgents: async () => ({ entries: [{ agent: agentRow }], pageInfo: { nextCursor: null } }),
    fetchAgent: async () => ({ agent: agentRow }),
    sendMessage: async (id, text, opts) => {
      calls.push({ id, text, opts });
      return { accepted: true, queued: false };
    },
  };
  const daemon = daemonAdapter({ connect: async () => client, now: () => Date.now() });
  const service = createSessionService({
    sessionStore: createSessionStore({ file: join(dir, 'sessions.json') }),
    daemon,
    adapter: {},
    findWorkspace: async () => null,
    notify: async () => {},
    outboxPollMs: 0,
  });
  t.after(() => service.close());
  await service.syncDaemon();
  const sid = daemonSessionID(agentRow.id);
  const runners = createRunners({ config: () => ({ session: { mode: 'bypass' } }), sessions: service });
  await runners.send({ sessionId: sid, messageId: 'flow-msg-1', text: 'Run npm test' });
  assert.equal(calls.length, 1);
  assert.equal(calls[0].opts.source, 'flow');
  assert.equal(calls[0].opts.origin, undefined);
});

test('D6: POST /v1/sessions/:id/interrupt surfaces dropped owner text on response without persisting text in sessions.json or event payload', async (t) => {
  const agentRow = {
    id: 'agent-int-1',
    title: 'Interrupt task',
    provider: 'claude',
    model: 'claude-opus-5-5',
    createdAt: '2026-12-10T10:00:00.000Z',
    updatedAt: '2026-12-10T10:01:00.000Z',
    status: 'running',
    activeTurn: { turnId: 't1', startedAt: '2026-12-10T10:01:00.000Z' },
    engine: 'laa-work',
    labels: {},
  };
  const droppedPayload = [
    { messageId: 'msg-auto', owner: false, acceptedAt: '2026-12-10T10:01:05.000Z' },
    { messageId: 'msg-owner', owner: true, text: '消さないでほしい社長の文章', acceptedAt: '2026-12-10T10:01:10.000Z' },
  ];
  const client = {
    close: async () => {},
    getLastServerInfoMessage: () => ({ features: {} }),
    fetchWorkspaces: async () => ({ entries: [], pageInfo: { nextCursor: null } }),
    fetchAgents: async () => ({ entries: [{ agent: agentRow }], pageInfo: { nextCursor: null } }),
    fetchAgent: async () => ({ agent: agentRow }),
    cancelAgent: async () => {
      agentRow.status = 'idle';
      agentRow.activeTurn = null;
      agentRow.waiting = null;
      agentRow.queued = 0;
      return { ...agentRow, dropped: droppedPayload };
    },
  };
  const daemon = daemonAdapter({ connect: async () => client, now: () => Date.now() });
  const bridge = await startBridge({ sessions: { daemon, notify: async () => {}, outboxPollMs: 0 } });
  t.after(() => bridge.close());
  const token = await bridge.token();

  await bridge.request('/v1/sessions', { token });
  const sid = daemonSessionID(agentRow.id);
  const res = await bridge.request(`/v1/sessions/${sid}/interrupt`, { method: 'POST', token, key: 'int-owner-1', body: {} });
  assert.equal(res.status, 200);
  assert.equal(res.body.data.phase, 'awaiting_review');
  assert.deepEqual(res.body.data.dropped, droppedPayload);

  // Subsequent GET /v1/sessions/:id does not carry stale transient dropped text.
  const detail = await bridge.request(`/v1/sessions/${sid}`, { token });
  assert.equal(detail.status, 200);
  assert.equal(detail.body.data.dropped, undefined);

  // Event journal records only messageId + owner flag, never message bodies.
  const events = await bridge.request(`/v1/sessions/${sid}/events?afterSeq=0`, { token });
  const interrupted = events.body.data.items.find((e) => e.type === 'session.interrupted');
  assert.ok(interrupted);
  assert.deepEqual(interrupted.payload.dropped, [
    { messageId: 'msg-auto', owner: false },
    { messageId: 'msg-owner', owner: true },
  ]);
  assert.doesNotMatch(JSON.stringify(interrupted), /消さないでほしい社長の文章/);
});
