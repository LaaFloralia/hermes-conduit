import test from 'node:test';
import assert from 'node:assert/strict';
import { EventEmitter } from 'node:events';
import { mkdtempSync, mkdirSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';

import { createDecisionStore } from '../src/decisions/store.mjs';
import { mayDeliverDecisionNotice } from '../src/decisions/service.mjs';
import { COMPACT_ARCHIVED_AFTER_MS, createSessionStore } from '../src/sessions/store.mjs';
import { createSessionService } from '../src/sessions/service.mjs';
import { createWorkPulseWriter, buildWorkPulse } from '../src/sessions/work-pulse.mjs';
import { decorateFollowup } from '../src/all-staff-followups.mjs';
import { createSupervisorWaker } from '../src/flow/wire.mjs';
import { createReadCache } from '../src/cache.mjs';
import { startBridge } from './helpers.mjs';

const deliverScript = fileURLToPath(new URL('../src/notify/deliver.py', import.meta.url));

function makeDir(t, prefix = 'laa-opt-') {
  const dir = mkdtempSync(join(tmpdir(), prefix));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
}

test('mayDeliverDecisionNotice drops closed/answered decisions and keeps only open or failed-delivery ones', (t) => {
  const dir = makeDir(t, 'dec-notice-');
  const store = createDecisionStore({ dir });
  const open = store.add({
    title: '未回答の社長判断',
    summary: '確認',
    options: [{ label: 'A' }, { label: 'B' }],
    impact: '【必ず社長：本人認証】確認',
    requestId: 'req-open',
  }).decision;
  const answered = store.add({
    title: '既に回答済みの社長判断',
    summary: '確認',
    options: [{ label: 'A' }, { label: 'B' }],
    impact: '【必ず社長：本人認証】確認',
    requestId: 'req-answered',
  }).decision;
  store.reserve(answered.id, 'dev_1', { optionIndex: 0, requestId: 'ans-1' });
  const withdrawn = store.add({
    title: '取り下げ済みの社長判断',
    summary: '確認',
    options: [{ label: 'A' }, { label: 'B' }],
    impact: '【必ず社長：本人認証】確認',
    requestId: 'req-withdrawn',
  }).decision;
  store.withdraw(withdrawn.id, 'owner_cancelled');

  assert.equal(mayDeliverDecisionNotice('decision.new', `laa-bridge:laa://work/decisions/${open.id}`, store), true);
  assert.equal(mayDeliverDecisionNotice('decision.failed', `laa-bridge:laa://work/decisions/${open.id}`, store), false);
  assert.equal(mayDeliverDecisionNotice('decision.new', `laa-bridge:laa://work/decisions/${answered.id}`, store), false);
  assert.equal(mayDeliverDecisionNotice('decision.failed', `laa-bridge:laa://work/decisions/${answered.id}`, store), false);
  assert.equal(mayDeliverDecisionNotice('decision.new', `laa-bridge:laa://work/decisions/${withdrawn.id}`, store), false);

  // A failed delivery still permits decision.failed (and never decision.new).
  const failedDeliv = store.add({
    title: '送信失敗の社長判断',
    summary: '確認',
    options: [{ label: 'A' }, { label: 'B' }],
    impact: '【必ず社長：本人認証】確認',
    source: { sessionId: 'ses_0123456789abcdef', paseoAgentId: 'agent-1' },
    requestId: 'req-failed',
  }).decision;
  const ansRes = store.reserve(failedDeliv.id, 'dev_1', { optionIndex: 0, requestId: 'ans-2' });
  store.settle(failedDeliv.id, ansRes.decision.delivery.messageId, 'failed', 'paseo_unavailable');
  assert.equal(mayDeliverDecisionNotice('decision.new', `laa-bridge:laa://work/decisions/${failedDeliv.id}`, store), false);
  assert.equal(mayDeliverDecisionNotice('decision.failed', `laa-bridge:laa://work/decisions/${failedDeliv.id}`, store), true);
});

test('deliver.py iterates paired_devices with for_device and surfaces specific RelayRejected reasons', (t) => {
  function runDeliver(mode) {
    const home = makeDir(t, 'deliver-py-');
    const root = join(home, '.local/share/hermes-agent');
    const plugin = join(home, '.hermes/plugins/conduit_push');
    mkdirSync(join(root, 'pm'), { recursive: true });
    mkdirSync(plugin, { recursive: true });
    writeFileSync(join(root, 'pm/__init__.py'), '');
    writeFileSync(join(root, 'pm/environments.py'), 'def activate_dependencies(_root):\n    pass\n');
    writeFileSync(join(plugin, 'client.py'), `from contextlib import contextmanager
class RelayRejected(RuntimeError):
    def __init__(self, status, edge_blocked=False):
        self.status = status
        self.edge_blocked = edge_blocked
_cur = None
@contextmanager
def for_device(dev):
    global _cur
    prev, _cur = _cur, dev
    try:
        yield
    finally:
        _cur = prev
def paired_devices():
    return [(None, {'relay_url': 'https://r.invalid', 'credential': 'c1'}),
            ('dev2', {'relay_url': 'https://r.invalid', 'credential': 'c2'})]
def load_state():
    return {'paired': True}
def send_now(payload, timeout=15):
    mode = ${JSON.stringify(mode)}
    if mode == 'all_401':
        raise RelayRejected(401)
    if mode == 'edge_blocked':
        raise RelayRejected(403, edge_blocked=True)
    if mode == 'second_succeeds':
        if _cur is None:
            raise RelayRejected(401)
        return {'delivered': True}
    return {'delivered': True}
`);
    const run = spawnSync('python3', ['-I', deliverScript], {
      env: { ...process.env, HOME: home },
      input: JSON.stringify({ type: 'response.ready', session_id: 'laa-bridge:laa://today' }),
      encoding: 'utf8',
      timeout: 10_000,
    });
    assert.equal(run.status, 0, run.stderr);
    return JSON.parse(run.stdout);
  }

  assert.deepEqual(runDeliver('all_401'), { delivered: false, reason: 'relay_rejected_401' });
  assert.deepEqual(runDeliver('edge_blocked'), { delivered: false, reason: 'relay_blocked' });
  assert.deepEqual(runDeliver('second_succeeds'), { delivered: true });
});

test('createReadCache invalidate() forces next get() to refresh while keeping last-good fallback', async () => {
  let clock = 1_000_000;
  let calls = 0;
  let fail = false;
  const cache = createReadCache({
    read: async () => {
      calls += 1;
      if (fail) {
        const err = new Error('offline');
        err.status = 503;
        throw err;
      }
      return { v: calls };
    },
    freshMs: 3000,
    waitMs: 500,
    now: () => clock,
  });

  assert.deepEqual((await cache.get()).value, { v: 1 });
  clock += 500;
  assert.deepEqual((await cache.get()).value, { v: 1 });
  assert.equal(calls, 1);

  cache.invalidate();
  assert.deepEqual((await cache.get()).value, { v: 2 });
  assert.equal(calls, 2);

  // Even after invalidate(), a 503 upstream failure still falls back to last good value.
  fail = true;
  cache.invalidate();
  const fallback = await cache.get();
  assert.deepEqual(fallback.value, { v: 2 });
  assert.equal(fallback.stale, true);
});

test('studioRoutes snapshotFreshMs caches reads and invalidates immediately after mutations', async (t) => {
  let snapReads = 0;
  let reviewCount = 0;
  const backend = {
    async snapshot() {
      snapReads += 1;
      return { online: true, accepting: true, lastSeen: null, projects: [], principles: [], requests: [], reviewCount };
    },
    async review() {
      reviewCount += 1;
      return { status: 201, data: { ok: true, id: `rev_${reviewCount}` } };
    },
  };
  const bridge = await startBridge({ studio: { backend, snapshotFreshMs: 3000 } });
  t.after(() => bridge.close());
  const token = await bridge.token(['studio:read', 'studio:request']);

  const first = await bridge.request('/v1/studio/snapshot', { token });
  assert.equal(first.status, 200);
  assert.equal(first.body.data.reviewCount, 0);
  const second = await bridge.request('/v1/studio/snapshot', { token });
  assert.equal(second.status, 200);
  assert.equal(snapReads, 1, 'second read within freshMs hits cache');

  const rev = await bridge.request('/v1/studio/reviews', {
    method: 'POST',
    token,
    headers: { 'idempotency-key': 'rev-key-1' },
    body: {
      id: '11111111-2222-4333-8444-555555555555',
      projectId: 'proj-1',
      revision: 1,
      target: { kind: 'page', id: 'page-1' },
      comment: 'ok',
    },
  });
  assert.equal(rev.status, 201);

  const third = await bridge.request('/v1/studio/snapshot', { token });
  assert.equal(third.status, 200);
  assert.equal(third.body.data.reviewCount, 1);
  assert.equal(snapReads, 2, 'review mutation invalidated snapshot cache');
});

test('COMPACT_ARCHIVED_AFTER_MS is 24h and double importDirectory preserves zero-rewrite invariant', (t) => {
  assert.equal(COMPACT_ARCHIVED_AFTER_MS, 24 * 60 * 60 * 1000);
  const dir = makeDir(t, 'compact-24h-');
  const file = join(dir, 'sessions.json');
  let clock = Date.parse('2026-12-09T00:00:00Z');
  const store = createSessionStore({ file, now: () => clock });
  const archivedAt = new Date(clock - 36 * 3600_000).toISOString();

  store.create({
    record: {
      id: 'ses_1111222233334444',
      name: 'archived-36h',
      phase: 'closed',
      projectId: 'prj_000000000001',
      archivedAt,
      daemonArchivedAt: archivedAt,
      initialInstruction: { text: 'x'.repeat(2000), source: 'Bridge' },
      outbox: [{ id: 'm1', status: 'sent', text: 'y'.repeat(1000) }],
      pending: { count: 0, hash: null, kinds: [] },
      result: 'z'.repeat(1500),
      updatedAt: archivedAt,
    },
  });

  // First directory sync compacts the 36h-old archived row.
  const row = {
    id: 'ses_1111222233334444',
    name: 'archived-36h',
    phase: 'closed',
    projectId: 'prj_000000000001',
    daemonArchivedAt: archivedAt,
    pending: { count: 0, hash: null, kinds: [] },
  };
  store.importDirectory([row]);
  const after1 = store.get('ses_1111222233334444');
  assert.equal(after1.initialInstruction, undefined);
  assert.equal(after1.outbox, undefined);
  assert.ok(after1.result.length <= 512);
  const mtime1 = statSync(file).mtimeMs;

  // Second identical directory sync MUST NOT rewrite sessions.json.
  clock += 5000;
  const transitions2 = store.importDirectory([row]);
  assert.deepEqual(transitions2, []);
  const mtime2 = statSync(file).mtimeMs;
  assert.equal(mtime2, mtime1, 'steady-state sync after 24h compaction must not rewrite sessions.json');
});

test('decorateFollowup exposes linkedSessionPhase and linkedSessionUpdatedAt', () => {
  const item = {
    id: 'fup_abcdef012345',
    title: '検証作業',
    status: 'in_progress',
    linkedSessionId: 'ses_aaaa1111bbbb2222',
    trigger: { type: 'manual', sessionIds: [], requirementIds: [] },
    target: {},
  };
  const sessionsById = new Map([
    ['ses_aaaa1111bbbb2222', {
      id: 'ses_aaaa1111bbbb2222',
      name: '設計セッション',
      phase: 'running',
      sourceUpdatedAt: '2026-12-09T00:10:00.000Z',
    }],
  ]);
  const decorated = decorateFollowup(item, { sessionsById });
  assert.equal(decorated.linkedSessionName, '設計セッション');
  assert.equal(decorated.linkedSessionPhase, 'running');
  assert.equal(decorated.linkedSessionUpdatedAt, '2026-12-09T00:10:00.000Z');
});

test('createWorkPulseWriter prioritizes awaiting_decision/running, skips archived, exports all live sessions with seat/project/repo metadata, and deduplicates unchanged writes', (t) => {
  const dir = makeDir(t, 'work-pulse-');
  const file = join(dir, 'work-pulse.json');
  let clock = Date.parse('2026-12-09T01:00:00Z');
  const projects = [
    { id: 'prj_hq0000000001', name: 'HQ基盤' },
    { id: 'prj_hc0000000002', name: 'Hortensia' },
  ];
  let rows = [
    {
      id: 'ses_0000000000000001',
      name: 'Hortensia｜稼働中',
      phase: 'running',
      projectId: 'prj_hc0000000002',
      cwd: '/Users/laa',
      observed: { provider: 'pi', model: 'gpt-6.3-astra', effort: 'max' },
      runtimeVerified: true,
      updatedAt: '2026-12-09T00:59:00Z',
    },
    {
      id: 'ses_0000000000000002',
      name: 'HQ｜判断待ち',
      phase: 'awaiting_decision',
      projectId: 'prj_hq0000000001',
      requested: { provider: 'antigravity', model: 'gemini-4-neon', effort: 'xhigh' },
      updatedAt: '2026-12-09T00:58:00Z',
    },
    { id: 'ses_0000000000000003', name: 'アーカイブ済', phase: 'closed', archivedAt: '2026-12-09T00:50:00Z', updatedAt: '2026-12-09T00:50:00Z' },
    { id: 'ses_0000000000000004', name: 'レビュー待ち', phase: 'awaiting_review', updatedAt: '2026-12-09T00:55:00Z' },
  ];
  const refs = (kind, id) => {
    if (kind === 'project') return id.endsWith('1') ? 'P1' : 'P2';
    return id.endsWith('2') ? 'S2' : (id.endsWith('1') ? 'S1' : 'S4');
  };
  const pulse = buildWorkPulse(rows, { refs, projects, now: () => clock });
  assert.equal(pulse.schema, 2);
  assert.equal(pulse.complete, true);
  assert.deepEqual(pulse.counts, { running: 1, queued: 0, awaitingDecision: 1, blocked: 0, review: 1, finishedRecent: 0 });
  assert.deepEqual(pulse.active.slice(0, 2).map((r) => r.id), ['ses_0000000000000002', 'ses_0000000000000001']);
  assert.equal(pulse.active[0].ref, 'S2');
  assert.equal(pulse.active[0].verified, false);
  assert.equal(pulse.active[0].model, 'gemini-4-neon');
  assert.equal(pulse.active[0].effort, 'xhigh');
  assert.equal(pulse.active[1].verified, true);
  assert.equal(pulse.active[1].projectName, 'Hortensia');
  assert.deepEqual(pulse.active[1].repos, ['hermes-conduit']);

  // Verify 30 concurrent live sessions are ALL exported without the old 8-item truncation.
  const many = Array.from({ length: 30 }, (_, idx) => ({
    id: `ses_${String(idx + 1).padStart(16, '0')}`,
    name: `HQ｜並列作業${idx + 1}`,
    phase: 'running',
    projectId: 'prj_hq0000000001',
    observed: { provider: 'antigravity', model: 'gemini-4-neon', effort: 'xhigh' },
    runtimeVerified: true,
    updatedAt: new Date(clock - idx * 1000).toISOString(),
  }));
  const pulse30 = buildWorkPulse(many, { refs: (_k, id) => `S${Number(id.slice(4))}`, projects, now: () => clock });
  assert.equal(pulse30.complete, true);
  assert.equal(pulse30.counts.running, 30);
  assert.equal(pulse30.active.length, 30);

  const writer = createWorkPulseWriter({ file, readSessions: () => rows, readProjects: () => projects, refs, now: () => clock, debounceMs: 0 });
  assert.equal(writer.writeNow(), true);
  assert.equal(writer.writeNow(), false, 'unchanged snapshot skips redundant disk write');
  const saved = JSON.parse(readFileSync(file, 'utf8'));
  assert.equal(saved.schema, 2);
  assert.equal(saved.active.length, 3);
  writer.close();
});

test('createSupervisorWaker debounces bursts and runs one follow-up pass if event arrives in-flight', async () => {
  let clock = 1_000_000;
  const children = [];
  const spawnFn = (cmd, args) => {
    const child = new EventEmitter();
    child.unref = () => {};
    child.cmd = cmd;
    child.args = args;
    children.push(child);
    return child;
  };
  const wake = createSupervisorWaker({ now: () => clock, minIntervalMs: 0, debounceMs: 25, spawnFn });
  assert.equal(wake({ id: 'evt_1', kind: 'session.returned' }), true);
  assert.equal(wake({ id: 'evt_2', kind: 'followup.ready' }), false);
  await new Promise((r) => setTimeout(r, 45));
  assert.equal(children.length, 1, 'burst coalesced into a single fast-wake spawn');
  assert.equal(children[0].args[2], 'fast-wake');

  // Event arriving while child 0 is still running queues one follow-up on exit.
  assert.equal(wake({ id: 'evt_3', kind: 'session.returned' }), true);
  await new Promise((r) => setTimeout(r, 45));
  assert.equal(children.length, 1, 'still in flight: no concurrent duplicate spawn');
  children[0].emit('exit', 0);
  assert.equal(children.length, 2, 'follow-up pass fires immediately once in-flight child exits');
  wake.close();
});

test('readEventPage pass 0 reuses fresh observationTtlMs cache instead of forcing a duplicate daemon status call', async (t) => {
  const dir = makeDir(t, 'event-cache-');
  const sessionStore = createSessionStore({ file: join(dir, 'sessions.json') });
  let statusCalls = 0;
  const daemon = {
    async list() { return []; },
    async status(agentId) {
      statusCalls += 1;
      return {
        id: agentId,
        status: 'running',
        activeTurn: true,
        updatedAt: new Date().toISOString(),
        pending: [],
      };
    },
  };
  const record = {
    id: 'ses_fedcba9876543210',
    name: 'obs-cache',
    phase: 'running',
    projectId: 'prj_000000000001',
    delegate: { kind: 'paseo', sessionId: 'agent-obs-1' },
    updatedAt: new Date().toISOString(),
  };
  sessionStore.create({ record });
  const service = createSessionService({
    sessionStore,
    daemon,
    adapter: {},
    findWorkspace: async () => null,
    notify: async () => {},
    observationTtlMs: 5_000,
  });

  await service.getSession(record.id);
  assert.equal(statusCalls, 1);
  await service.readEventPage({ id: record.id, afterSeq: 0, wait: 0 });
  assert.equal(statusCalls, 1, 'initial readEventPage pass reuses observationTtlMs cache');
});
