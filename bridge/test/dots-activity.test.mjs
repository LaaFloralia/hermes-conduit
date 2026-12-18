import assert from 'node:assert/strict';
import { chmodSync, mkdirSync, mkdtempSync, renameSync, rmSync, symlinkSync, unlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import {
  DEFAULT_PLUS_STALE_AFTER_MS,
  DEFAULT_PRO_STALE_AFTER_MS,
  DEFAULT_SUBMIT_CONFIRM_GRACE_MS,
  DOTS_ACTIVITY_SCHEMA,
  MAX_STATE_BYTES,
  createDotsActivityReader,
  dotsActivityEtag,
} from '../src/sessions/dots-activity.mjs';
import { createRefService } from '../src/refs/service.mjs';
import { startBridge } from './helpers.mjs';

const BASE_MS = Date.parse('2026-12-18T01:00:00.000Z');
const iso = (ms) => new Date(ms).toISOString();

function atomicWriteJson(filePath, value) {
  const tmp = `${filePath}.${process.pid}.${Math.random().toString(16).slice(2)}.tmp`;
  writeFileSync(tmp, JSON.stringify(value), { mode: 0o600 });
  renameSync(tmp, filePath);
}

function makeProState(nowMs, patch = {}) {
  return {
    schema: 'laa.dots-autopilot.v1',
    tier: 'astra-6.2-ultra',
    subagents: 6,
    activeWave: null,
    completed: [],
    timedOut: [],
    lastTickAt: iso(nowMs),
    lastAction: 'idle_no_eligible_candidates',
    lastError: null,
    ...patch,
  };
}

function makePlusState(nowMs, patch = {}) {
  return {
    schema: 'laa.dots-dual-ops-state.v1',
    seat: 'plus',
    activeWave: null,
    completed: [],
    timedOut: [],
    lastTickAt: iso(nowMs),
    lastAction: 'idle_no_plus_items',
    lastError: null,
    lastInspectAt: nowMs / 1000,
    ...patch,
  };
}

function makeQueue(items = []) {
  return {
    schema: 'laa.dots-dual-queue.v1',
    nextSeq: items.length + 1,
    items,
  };
}

function makeStatus(nowMs, plusPatch = {}) {
  return {
    ok: true,
    at: iso(nowMs),
    dryRun: false,
    plus: { ok: true, action: 'idle_no_plus_items', events: [], ...plusPatch },
  };
}

async function setupRig(t, { startMs = BASE_MS, visibleRecords = [], projects = [], daemon = null, configureSupervisor = true } = {}) {
  let clock = startMs;
  const now = () => clock;
  let refsInstance = null;
  const api = await startBridge({
    now,
    supervisorFile: configureSupervisor ? (dir) => join(dir, 'laa-orchestrate', 'supervisor-status.json') : null,
    refs: (stateDir) => {
      refsInstance = createRefService({ file: join(stateDir, 'refs.json'), now });
      if (visibleRecords.length > 0) {
        refsInstance.observe('session', visibleRecords.map((r) => ({ key: r.id, title: r.name, createdAt: r.createdAt ?? iso(startMs) })));
      }
      if (projects.length > 0) {
        refsInstance.observe('project', projects.map((p) => ({ key: p.id, title: p.name, createdAt: p.createdAt ?? iso(startMs) })));
      }
      return refsInstance;
    },
    ...(daemon ? { sessions: { daemon } } : {}),
  });
  t.after(() => api.close());

  const autopilotDir = join(api.dir, 'laa-dots-autopilot');
  const dualDir = join(api.dir, 'laa-dots-dual');
  mkdirSync(autopilotDir, { recursive: true, mode: 0o700 });
  mkdirSync(dualDir, { recursive: true, mode: 0o700 });

  const token = await api.token(['sessions:read']);
  return {
    api,
    token,
    autopilotDir,
    dualDir,
    refs: refsInstance,
    getNow: () => clock,
    setNow: (ms) => { clock = ms; },
    advance: (ms) => { clock += ms; },
    writePro: (doc) => atomicWriteJson(join(autopilotDir, 'state.json'), doc),
    writePlus: (doc) => atomicWriteJson(join(dualDir, 'plus_state.json'), doc),
    writeStatus: (doc) => atomicWriteJson(join(dualDir, 'status.json'), doc),
    writeProQueue: (items) => atomicWriteJson(join(dualDir, 'pro_queue.json'), makeQueue(items)),
    writePlusQueue: (items) => atomicWriteJson(join(dualDir, 'plus_queue.json'), makeQueue(items)),
    writeAdviserQueue: (items) => atomicWriteJson(join(dualDir, 'adviser_queue.json'), makeQueue(items)),
    writeLease: (doc) => atomicWriteJson(join(dualDir, 'slot_lease.json'), doc),
    get: (headers = {}) => api.request('/v1/sessions/dots', { token, headers }),
  };
}

function seatById(body, seat) {
  return body.data.seats.find((s) => s.seat === seat);
}

test('GET /v1/sessions/dots enforces auth, sessions:read scope, read-only method, and isolated unconfigured default', async (t) => {
  const { api, get } = await setupRig(t, { configureSupervisor: false });

  assert.equal((await api.request('/v1/sessions/dots')).status, 401);
  const wrongScope = await api.token(['projects:read']);
  assert.equal((await api.request('/v1/sessions/dots', { token: wrongScope })).status, 403);
  const writeToken = await api.token(['sessions:read', 'sessions:write']);
  assert.equal((await api.request('/v1/sessions/dots', { method: 'POST', token: writeToken, body: {} })).status, 405);
  assert.equal((await api.request('/v1/sessions/dots', { method: 'DELETE', token: writeToken })).status, 405);

  const res = await get();
  assert.equal(res.status, 200);
  assert.equal(res.body.data.schema, DOTS_ACTIVITY_SCHEMA);
  assert.deepEqual(res.body.data.seats.map((s) => [s.seat, s.name, s.state, s.reason]), [
    ['pro', 'Monet', 'unavailable', 'source_unconfigured'],
    ['plus', 'Monet Plus', 'unavailable', 'source_unconfigured'],
  ]);

  // A supervisorFile not placed inside `laa-orchestrate/` (e.g. a sibling test tmp file)
  // must stay unconfigured rather than scanning the parent directory.
  const other = await startBridge({ now: () => BASE_MS, supervisorFile: (dir) => join(dir, 'supervisor-status.json') });
  t.after(() => other.close());
  const otherToken = await other.token(['sessions:read']);
  const otherRes = await other.request('/v1/sessions/dots', { token: otherToken });
  assert.equal(otherRes.status, 200);
  assert.equal(seatById(otherRes.body, 'pro').reason, 'source_unconfigured');
  assert.equal(seatById(otherRes.body, 'plus').reason, 'source_unconfigured');
});

test('simultaneous Pro and Plus activity attributes verified caller, linked sessions, adviser queue, and ranks evidence above guesses', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-dots-unit-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const autopilotDir = join(dir, 'laa-dots-autopilot');
  const dualDir = join(dir, 'laa-dots-dual');
  mkdirSync(autopilotDir, { recursive: true });
  mkdirSync(dualDir, { recursive: true });

  const sesPro = 'ses_1111111111111111';
  const sesPlus = 'ses_2222222222222222';
  const sesWave = 'ses_3333333333333333';
  const prjA = 'prj_aaaaaaaaaaaa';
  const prjB = 'prj_bbbbbbbbbbbb';

  let clock = BASE_MS;
  const refs = createRefService({ file: join(dir, 'refs.json'), now: () => clock });
  refs.observe('session', [
    { key: sesPro, title: 'Hortensia｜Dots表示', createdAt: iso(BASE_MS - 30_000) },
    { key: sesPlus, title: 'Bridge｜ETag最適化', createdAt: iso(BASE_MS - 20_000) },
    { key: sesWave, title: 'Work｜Wave紐付け', createdAt: iso(BASE_MS - 10_000) },
  ]);
  refs.observe('project', [
    { key: prjA, title: 'Hortensia', createdAt: iso(BASE_MS - 60_000) },
    { key: prjB, title: 'Bridge', createdAt: iso(BASE_MS - 50_000) },
  ]);

  let visibleCalls = 0;
  const fakeSessions = {
    visibleRecords() {
      visibleCalls += 1;
      const rows = [
        { id: sesPro, name: 'Hortensia｜Dots表示', projectId: prjA },
        { id: sesPlus, name: 'Bridge｜ETag最適化', projectId: prjB },
        { id: sesWave, name: 'Work｜Wave紐付け', projectId: prjB, dotsUsage: { status: 'running', waveId: 'dots-auto-linked-wave' } },
      ];
      for (let i = 0; i < 400; i += 1) {
        rows.push({ id: `ses_${(0x1000000000000000n + BigInt(i)).toString(16)}`, name: `Row ${i}`, projectId: prjA });
      }
      return rows;
    },
  };

  const read = createDotsActivityReader({
    autopilotStateDir: autopilotDir,
    dualStateDir: dualDir,
    sessions: fakeSessions,
    refs,
    now: () => clock,
  });

  // Idle seats must make ZERO session store reads.
  atomicWriteJson(join(autopilotDir, 'state.json'), makeProState(clock));
  atomicWriteJson(join(dualDir, 'plus_state.json'), makePlusState(clock));
  const idleSnap = await read();
  assert.equal(visibleCalls, 0);
  assert.equal(idleSnap.seats[0].state, 'idle');
  assert.equal(idleSnap.seats[0].caller.kind, 'unassigned');
  assert.equal(idleSnap.seats[1].state, 'idle');
  assert.equal(idleSnap.seats[1].caller.kind, 'unassigned');

  // Simultaneous Pro (explicit verified employee + linked session) and Plus (adviser queue linked session).
  atomicWriteJson(join(autopilotDir, 'state.json'), makeProState(clock, {
    lastAction: 'running:dots-auto-pro-1',
    activeWave: {
      waveId: 'dots-auto-pro-1',
      targetKind: 'session',
      targetId: sesPro,
      projectId: prjA,
      projectName: 'Stale Name Should Lose To Ref',
      callerProfile: 'laa-cto',
      startedAt: iso(clock - 15_000),
      lastCheckedAt: iso(clock - 2_000),
      requestedSubagents: 6,
      submitReceipt: { ok: true },
    },
  }));
  atomicWriteJson(join(dualDir, 'plus_state.json'), makePlusState(clock, {
    lastAction: 'dispatched:Adv-22222222',
    activeWave: {
      id: 'adv_22222222',
      sourceKind: 'adviser',
      kind: 'adviser',
      waveId: 'Adv-22222222',
      projectId: prjB,
      startedAt: iso(clock - 10_000),
      subagents: 6,
    },
  }));
  atomicWriteJson(join(dualDir, 'adviser_queue.json'), makeQueue([
    { id: 'adv_22222222', waveId: 'Adv-22222222', kind: 'adviser', status: 'running', sessionId: sesPlus, projectId: prjB, question: 'SECRET_PROMPT_DO_NOT_SHOW' },
    { id: 'adv_33333333', waveId: 'Adv-33333333', kind: 'adviser', status: 'pending', sessionId: sesPro, projectId: prjA, question: 'ANOTHER_SECRET_PROMPT' },
  ]));
  atomicWriteJson(join(dualDir, 'plus_queue.json'), makeQueue([
    { id: 'proq_1', waveId: 'Proq-1', kind: 'proactive', status: 'pending', question: 'Q1' },
    { id: 'proq_2', waveId: 'Proq-2', kind: 'proactive', status: 'blocked_after', question: 'Q2' },
  ]));
  atomicWriteJson(join(dualDir, 'pro_queue.json'), makeQueue(
    Array.from({ length: 150 }, (_, i) => ({
      id: `proq_p_${i}`,
      waveId: `dots-auto-q-${i}`,
      kind: 'proactive',
      status: i < 5 ? 'pending' : 'completed',
      question: `Prompt text ${i}`,
    })),
  ));

  // Concurrent single-flight calls should coalesce into a single visibleRecords() scan.
  const results = await Promise.all(Array.from({ length: 8 }, () => read()));
  assert.equal(visibleCalls, 1);
  const snap = results[0];
  const [pro, plus] = snap.seats;

  assert.equal(pro.state, 'running');
  assert.equal(pro.workKind, 'session');
  assert.equal(pro.evidence, 'linked_session');
  assert.deepEqual(pro.caller, { kind: 'employee', profile: 'laa-cto', name: 'Ada', verified: true });
  assert.deepEqual(pro.target.session, { id: sesPro, ref: 'S1', title: 'Hortensia｜Dots表示', verified: true });
  assert.deepEqual(pro.target.project, { id: prjA, ref: 'P1', name: 'Hortensia' });
  assert.equal(pro.subagents, 6);
  assert.deepEqual(pro.queue, { status: 'ok', pending: 5, blocked: 0, adviserPending: null });

  assert.equal(plus.state, 'running');
  assert.equal(plus.workKind, 'adviser');
  assert.equal(plus.evidence, 'linked_session');
  assert.equal(plus.caller.kind, 'session');
  assert.equal(plus.caller.verified, true);
  assert.equal(plus.caller.name, 'S2');
  assert.deepEqual(plus.target.session, { id: sesPlus, ref: 'S2', title: 'Bridge｜ETag最適化', verified: true });
  assert.deepEqual(plus.queue, { status: 'ok', pending: 2, blocked: 1, adviserPending: 1 });

  // Unverified caller object is ignored; linked session via dotsUsage.waveId still wins.
  atomicWriteJson(join(autopilotDir, 'state.json'), makeProState(clock, {
    lastAction: 'waiting:dots-auto-linked-wave',
    activeWave: {
      waveId: 'dots-auto-linked-wave',
      targetKind: 'requirement',
      targetId: 'req_1234567890ab',
      caller: { profile: 'laa-cto', verified: false },
      startedAt: iso(clock - 30_000),
    },
  }));
  const snap2 = await read();
  assert.equal(snap2.seats[0].state, 'waiting');
  assert.equal(snap2.seats[0].reason, 'awaiting_delivery');
  assert.equal(snap2.seats[0].caller.kind, 'session');
  assert.equal(snap2.seats[0].caller.name, 'S3');
  assert.equal(snap2.seats[0].target.requirementId, 'req_1234567890ab');
  assert.equal(snap2.seats[0].evidence, 'linked_session');

  // Unknown session ID stays unverified with null title and explicit unknown caller.
  atomicWriteJson(join(autopilotDir, 'state.json'), makeProState(clock, {
    lastAction: 'running:dots-auto-anon',
    activeWave: {
      waveId: 'dots-auto-anon',
      targetKind: 'unknown_kind',
      originSessionId: 'ses_deadbeefdeadbeef',
      caller: 'spoofed-owner',
      startedAt: iso(clock - 5_000),
    },
  }));
  const snap3 = await read();
  assert.equal(snap3.seats[0].caller.kind, 'unknown');
  assert.equal(snap3.seats[0].caller.verified, false);
  assert.deepEqual(snap3.seats[0].target.session, { id: 'ses_deadbeefdeadbeef', ref: null, title: null, verified: false });
});

test('routines and scoped mail watch sanitize account identifiers, Gmail data, prompts, URLs, paths, and secrets', async (t) => {
  const rig = await setupRig(t);
  const secrets = [
    'acct_fixture_999',
    'acct_fixture_pro',
    'LAA-Fixture-Label',
    'user-fixture@example.invalid',
    'handle_fixture',
    'example.invalid',
    'https://chat.example.invalid/dots/private-id',
    '/Users/fixture/private/handoff.md',
    '~/secret/token.txt',
    'sk-fixture-secret-1234567890',
    'ghp_FixtureSecretToken123456',
    'op://Vault/Item/password',
    'TOP_SECRET_PROMPT_BODY',
    'PRIVATE_EMAIL_SUBJECT',
    'RAW_EXCEPTION_PATH_LEAK',
  ];

  rig.writePro(makeProState(rig.getNow(), {
    lastAction: 'running:dots-auto-gmw-1',
    lastError: { at: iso(rig.getNow() - 10_000), code: 'err', message: 'RAW_EXCEPTION_PATH_LEAK /Users/fixture/private/handoff.md' },
    activeWave: {
      waveId: 'dots-auto-gmw-1',
      targetKind: 'dual_ops',
      dualOpsKind: 'routine',
      bucket: 'dual_ops_routine',
      routineId: 'gmail-connector-acct_fixture_pro-watch',
      mode: 'gmail_label_watch',
      privateDataException: 'gmail_label_watch',
      accountKey: 'acct_fixture_pro',
      allowedLabel: 'LAA-Fixture-Label',
      handle: '@handle_fixture',
      emailDomain: 'example.invalid',
      projectId: 'prj_1234567890ab',
      projectName: 'user-fixture@example.invalid',
      publicTitle: 'Routine gmail-connector-acct_fixture_pro-watch PRIVATE_EMAIL_SUBJECT',
      publicSummary: 'TOP_SECRET_PROMPT_BODY sk-fixture-secret-1234567890',
      briefPath: '/Users/fixture/private/handoff.md',
      instructionPlanPath: '~/secret/token.txt',
      pinnedUrl: 'https://chat.example.invalid/dots/private-id',
      startedAt: iso(rig.getNow() - 10_000),
      submitReceipt: { ok: true, account: 'acct_fixture_pro', token: 'ghp_FixtureSecretToken123456' },
    },
  }));
  rig.writePlus(makePlusState(rig.getNow(), {
    lastAction: 'dispatched:Rtn-2',
    activeWave: {
      waveId: 'Rtn-2',
      kind: 'routine',
      routineId: 'gmail-status-acct_fixture_999-public',
      accountKey: 'acct_fixture_999',
      question: 'TOP_SECRET_PROMPT_BODY op://Vault/Item/password',
      publicTitle: 'Status acct_fixture_999',
      startedAt: iso(rig.getNow() - 5_000),
    },
  }));
  rig.writeProQueue([
    { id: 'rtn_1', waveId: 'dots-auto-gmw-1', kind: 'routine', status: 'running', question: 'TOP_SECRET_PROMPT_BODY', routineId: 'gmail-connector-acct_fixture_pro-watch', accountKey: 'acct_fixture_pro', allowedLabel: 'LAA-Fixture-Label' },
  ]);

  const res = await rig.get();
  assert.equal(res.status, 200);
  const wire = JSON.stringify(res.body);
  for (const needle of secrets) {
    assert.equal(wire.includes(needle), false, `wire payload leaked sensitive marker: ${needle}`);
  }
  assert.equal(wire.toLowerCase().includes('gmail'), false, 'wire payload must not leak Gmail identifier');

  const pro = seatById(res.body, 'pro');
  const plus = seatById(res.body, 'plus');
  assert.equal(pro.workKind, 'routine');
  assert.equal(pro.caller.kind, 'routine');
  assert.deepEqual(pro.target.routine, { id: 'mail-watch', label: 'Mail check', scoped: true });
  assert.equal(pro.target.project, null);
  assert.deepEqual(plus.target.routine, { id: 'mail-service-status', label: 'Service status', scoped: false });

  // Allowlisted public routine preserves label; unknown routine collapses to generic label.
  rig.writePro(makeProState(rig.getNow(), {
    lastAction: 'running:dots-auto-rtn-3',
    activeWave: { waveId: 'dots-auto-rtn-3', routineId: 'model-catalog-watch-public', startedAt: iso(rig.getNow()) },
  }));
  rig.writePlus(makePlusState(rig.getNow(), {
    lastAction: 'dispatched:Rtn-4',
    activeWave: { waveId: 'Rtn-4', routineId: 'unlisted-custom-acct_fixture_999', startedAt: iso(rig.getNow()) },
  }));
  const res2 = await rig.get();
  assert.deepEqual(seatById(res2.body, 'pro').target.routine, { id: 'model-catalog-watch-public', label: 'Model catalog watch', scoped: false });
  assert.deepEqual(seatById(res2.body, 'plus').target.routine, { id: 'routine', label: 'Routine', scoped: false });
  assert.equal(JSON.stringify(res2.body).includes('acct_fixture_999'), false);
});

test('external busy, interactive lease, status.json freshness, and submission uncertainty never report idle', async (t) => {
  const sesLease = 'ses_4444444444444444';
  const rig = await setupRig(t);

  // External pending collect in status.json keeps Plus non-idle even when plus_state.activeWave is null.
  rig.writePro(makeProState(rig.getNow(), { lastAction: 'ui_busy_external' }));
  rig.writePlus(makePlusState(rig.getNow(), { lastAction: 'collected:Proq-prev' }));
  rig.writeStatus(makeStatus(rig.getNow(), { action: 'skipped_gazania_pending' }));
  let res = await rig.get();
  assert.equal(seatById(res.body, 'pro').state, 'busy_external');
  assert.equal(seatById(res.body, 'pro').caller.kind, 'unknown');
  assert.equal(seatById(res.body, 'plus').state, 'busy_external');
  assert.equal(seatById(res.body, 'plus').reason, 'external_pending_collect');
  assert.equal(seatById(res.body, 'plus').caller.kind, 'unknown');

  // Unverified Plus UI check maps to unavailable.
  rig.writeStatus(makeStatus(rig.getNow(), { action: 'skipped_plus_busy', uiState: { checked: false, busy: false } }));
  res = await rig.get();
  assert.equal(seatById(res.body, 'plus').state, 'unavailable');
  assert.equal(seatById(res.body, 'plus').reason, 'ui_unverified');

  // Fresh idle status.json clears a sticky `plus_ui_busy_or_unverified` in plus_state.json.
  rig.writePlus(makePlusState(rig.getNow(), { lastAction: 'plus_ui_busy_or_unverified' }));
  rig.writeStatus(makeStatus(rig.getNow(), { action: 'idle_no_plus_items' }));
  res = await rig.get();
  assert.equal(seatById(res.body, 'plus').state, 'idle');

  // Active slot lease marks Plus reserved instead of idle; expiry returns to idle.
  rig.writeLease({ seat: 'plus', sessionId: sesLease, expiresEpoch: (rig.getNow() + 60_000) / 1000, acquiredAt: iso(rig.getNow() - 5_000) });
  res = await rig.get();
  assert.equal(seatById(res.body, 'plus').state, 'reserved');
  assert.equal(seatById(res.body, 'plus').reason, 'interactive_lease');
  assert.equal(seatById(res.body, 'plus').evidence, 'lease');
  assert.equal(seatById(res.body, 'plus').target.session.id, sesLease);
  rig.advance(65_000);
  rig.writePlus(makePlusState(rig.getNow(), { lastAction: 'idle_no_plus_items' }));
  rig.writeStatus(makeStatus(rig.getNow(), { action: 'idle_no_plus_items' }));
  res = await rig.get();
  assert.equal(seatById(res.body, 'plus').state, 'idle');

  // Stale status.json (from an earlier tick) does not override newer plus_state.lastAction.
  const olderStatusMs = rig.getNow() - 60_000;
  rig.writeStatus(makeStatus(olderStatusMs, { action: 'idle_no_plus_items' }));
  rig.writePlus(makePlusState(rig.getNow(), { lastAction: 'plus_ui_busy_or_unverified' }));
  res = await rig.get();
  assert.equal(seatById(res.body, 'plus').state, 'busy_external');

  // Submission uncertainty: `submitting:` within grace -> `submitting`; after grace -> `submission_uncertain`.
  const submitStart = rig.getNow();
  rig.writePro(makeProState(submitStart, {
    lastAction: 'submitting:dots-auto-sub-1',
    activeWave: { waveId: 'dots-auto-sub-1', submissionUncertain: true, startedAt: iso(submitStart) },
  }));
  rig.writePlus(makePlusState(submitStart, {
    lastAction: 'awaiting_submit_review:Adv-sub-2',
    activeWave: { waveId: 'Adv-sub-2', submissionUncertain: true, startedAt: iso(submitStart) },
  }));
  rig.writeStatus(makeStatus(submitStart, { ok: false, action: 'plus_awaiting_submit_review' }));
  res = await rig.get();
  assert.equal(seatById(res.body, 'pro').state, 'submitting');
  assert.equal(seatById(res.body, 'pro').submissionUncertain, true);
  assert.equal(seatById(res.body, 'plus').state, 'submission_uncertain');
  assert.equal(seatById(res.body, 'plus').submissionUncertain, true);

  rig.advance(DEFAULT_SUBMIT_CONFIRM_GRACE_MS + 1_000);
  res = await rig.get();
  assert.equal(seatById(res.body, 'pro').state, 'submission_uncertain');

  // Queue item marked `awaiting_submit_review` while activeWave is null still prevents `idle`.
  rig.writePro(makeProState(rig.getNow(), { lastAction: 'collected:dots-auto-old', activeWave: null }));
  rig.writeProQueue([{ id: 'proq_u', waveId: 'dots-auto-u', kind: 'proactive', status: 'awaiting_submit_review', updatedAt: iso(rig.getNow()) }]);
  res = await rig.get();
  assert.equal(seatById(res.body, 'pro').state, 'submission_uncertain');
  assert.equal(seatById(res.body, 'pro').evidence, 'queue_item');
});

test('staleness transitions break ETag while steady-state polls return 304 without altering GET /v1/sessions ETag', async (t) => {
  let daemonListCalls = 0;
  const daemon = {
    list: async () => { daemonListCalls += 1; return []; },
    workspacePins: async () => [],
    capabilities: () => ({ effortUpdate: false, modelUpdate: false }),
    tidyWorkspaces: async () => ({ archived: [], skipped: 0 }),
  };
  const rig = await setupRig(t, { daemon });
  rig.writePro(makeProState(rig.getNow(), {
    lastAction: 'running:dots-auto-1',
    activeWave: { waveId: 'dots-auto-1', targetKind: 'catalog', startedAt: iso(rig.getNow()) },
  }));
  rig.writePlus(makePlusState(rig.getNow()));

  const sessions1 = await rig.api.request('/v1/sessions', { token: rig.token });
  assert.equal(sessions1.status, 200);
  const sessionsEtag = sessions1.headers.get('etag');
  assert.ok(sessionsEtag);
  const daemonCallsAfterList = daemonListCalls;

  const r1 = await rig.get();
  assert.equal(r1.status, 200);
  const etag1 = r1.headers.get('etag');
  assert.ok(etag1);
  assert.equal(etag1, dotsActivityEtag(r1.body.data));
  assert.equal(seatById(r1.body, 'pro').state, 'running');
  assert.equal(seatById(r1.body, 'plus').state, 'idle');
  assert.equal(daemonListCalls, daemonCallsAfterList, 'reading Dots must not call daemon.list()');

  // Advancing 10 s within freshness window yields 304 despite observedAt moving forward.
  rig.advance(10_000);
  const r2 = await rig.get({ 'if-none-match': etag1 });
  assert.equal(r2.status, 304);
  assert.equal(r2.headers.get('etag'), etag1);

  // Updating Dots state does NOT invalidate GET /v1/sessions ETag.
  rig.writePro(makeProState(rig.getNow(), { lastAction: 'idle_no_eligible_candidates', activeWave: null }));
  const sessions2 = await rig.api.request('/v1/sessions', { token: rig.token, headers: { 'if-none-match': sessionsEtag } });
  assert.equal(sessions2.status, 304);

  // Fresh Dots write is reflected immediately (latency check) with a new ETag.
  const t0 = performance.now();
  const r3 = await rig.get({ 'if-none-match': etag1 });
  const elapsedMs = performance.now() - t0;
  assert.equal(r3.status, 200);
  assert.ok(elapsedMs < 500, `expected fast bounded read, got ${elapsedMs}ms`);
  assert.notEqual(r3.headers.get('etag'), etag1);
  assert.equal(seatById(r3.body, 'pro').state, 'idle');
  const etag3 = r3.headers.get('etag');

  // Advance past Pro stale window (420 s) while still inside Plus stale window (600 s).
  rig.advance(DEFAULT_PRO_STALE_AFTER_MS + 1_000);
  const r4 = await rig.get({ 'if-none-match': etag3 });
  assert.equal(r4.status, 200);
  assert.equal(seatById(r4.body, 'pro').state, 'stale');
  assert.equal(seatById(r4.body, 'pro').source.stale, true);
  assert.equal(seatById(r4.body, 'pro').lastKnownState, 'idle');
  assert.equal(seatById(r4.body, 'plus').state, 'idle');

  // Advance past Plus stale window too.
  rig.advance(DEFAULT_PLUS_STALE_AFTER_MS);
  const r5 = await rig.get();
  assert.equal(seatById(r5.body, 'plus').state, 'stale');
  assert.equal(seatById(r5.body, 'plus').reason, 'tick_stale');
});

test('missing files, corrupt inputs, symlinks, size cap, future timestamps, and permission denial fail independently per seat', async (t) => {
  const rig = await setupRig(t);
  const proFile = join(rig.autopilotDir, 'state.json');
  const plusFile = join(rig.dualDir, 'plus_state.json');

  // Missing Pro, healthy Plus.
  rig.writePlus(makePlusState(rig.getNow()));
  let res = await rig.get();
  assert.equal(seatById(res.body, 'pro').state, 'unavailable');
  assert.equal(seatById(res.body, 'pro').reason, 'state_missing');
  assert.equal(seatById(res.body, 'plus').state, 'idle');

  // Corrupt JSON, bad schema, invalid activeWave, missing/future timestamp on Pro.
  writeFileSync(proFile, '{not valid json');
  assert.equal(seatById((await rig.get()).body, 'pro').reason, 'corrupt_json');

  rig.writePro({ schema: 'wrong.v1', lastTickAt: iso(rig.getNow()) });
  assert.equal(seatById((await rig.get()).body, 'pro').reason, 'invalid_schema');

  rig.writePro(makeProState(rig.getNow(), { activeWave: { noWaveId: true } }));
  assert.equal(seatById((await rig.get()).body, 'pro').reason, 'invalid_schema');

  rig.writePro(makeProState(rig.getNow(), { lastTickAt: null }));
  assert.equal(seatById((await rig.get()).body, 'pro').reason, 'missing_timestamp');

  rig.writePro(makeProState(rig.getNow() + 120_000));
  assert.equal(seatById((await rig.get()).body, 'pro').reason, 'invalid_timestamp');

  // Symlink rejected.
  const target = join(rig.api.dir, 'real-state.json');
  writeFileSync(target, JSON.stringify(makeProState(rig.getNow())));
  unlinkSync(proFile);
  symlinkSync(target, proFile);
  assert.equal(seatById((await rig.get()).body, 'pro').reason, 'symlink_rejected');
  unlinkSync(proFile);

  // Oversized file rejected before JSON.parse.
  writeFileSync(proFile, 'x'.repeat(MAX_STATE_BYTES + 16));
  assert.equal(seatById((await rig.get()).body, 'pro').reason, 'file_too_large');

  // Corrupt queue prevents false `idle` with null count, while active wave stays running with degraded queue status.
  rig.writePro(makeProState(rig.getNow()));
  writeFileSync(join(rig.dualDir, 'pro_queue.json'), '{bad');
  res = await rig.get();
  assert.equal(seatById(res.body, 'pro').state, 'unavailable');
  assert.equal(seatById(res.body, 'pro').reason, 'queue_corrupt');
  assert.equal(seatById(res.body, 'pro').queue.pending, null);

  rig.writePro(makeProState(rig.getNow(), {
    lastAction: 'running:dots-auto-active',
    activeWave: { waveId: 'dots-auto-active', startedAt: iso(rig.getNow()) },
  }));
  res = await rig.get();
  assert.equal(seatById(res.body, 'pro').state, 'running');
  assert.equal(seatById(res.body, 'pro').queue.status, 'corrupt');
  assert.equal(seatById(res.body, 'pro').queue.pending, null);

  // Scheduler errors are never reported as idle.
  rig.writeProQueue([]);
  rig.writePro(makeProState(rig.getNow(), { lastAction: 'error:bridge_down', lastError: { code: 'bridge_down', message: 'internal detail' } }));
  res = await rig.get();
  assert.equal(seatById(res.body, 'pro').state, 'unavailable');
  assert.equal(seatById(res.body, 'pro').reason, 'scheduler_error');
  assert.equal(JSON.stringify(res.body).includes('internal detail'), false);

  // Restore Pro, then deny permission on Plus (non-root) and verify independent recovery.
  rig.writePro(makeProState(rig.getNow()));
  if (typeof process.getuid === 'function' && process.getuid() !== 0) {
    chmodSync(plusFile, 0o000);
    try {
      res = await rig.get();
      assert.equal(seatById(res.body, 'pro').state, 'idle');
      assert.equal(seatById(res.body, 'plus').state, 'unavailable');
      assert.equal(seatById(res.body, 'plus').reason, 'permission_denied');
      assert.equal(seatById(res.body, 'plus').source.status, 'permission_denied');
    } finally {
      chmodSync(plusFile, 0o600);
    }
    res = await rig.get();
    assert.equal(seatById(res.body, 'plus').state, 'idle');
  }

  // Corrupt status.json while Plus activeWave is null prevents false idle.
  writeFileSync(join(rig.dualDir, 'status.json'), '{broken');
  res = await rig.get();
  assert.equal(seatById(res.body, 'plus').state, 'unavailable');
  assert.equal(seatById(res.body, 'plus').reason, 'corrupt_json');

  // plus_inspect_error while Plus activeWave is present keeps assignment but reports unavailable.
  rig.writePlus(makePlusState(rig.getNow(), {
    lastAction: 'dispatched:Adv-err-1',
    activeWave: { waveId: 'Adv-err-1', kind: 'adviser', startedAt: iso(rig.getNow() - 5_000) },
  }));
  rig.writeStatus(makeStatus(rig.getNow(), { ok: false, action: 'plus_inspect_error', error: 'RAW_INSPECT_FAIL' }));
  res = await rig.get();
  assert.equal(seatById(res.body, 'plus').state, 'unavailable');
  assert.equal(seatById(res.body, 'plus').lastKnownState, 'running');
  assert.equal(seatById(res.body, 'plus').reason, 'inspect_error');
  assert.equal(seatById(res.body, 'plus').waveId, 'Adv-err-1');
  assert.equal(JSON.stringify(res.body).includes('RAW_INSPECT_FAIL'), false);

  // Stale seat that was submission_uncertain retains submissionUncertain flag and lastKnownState.
  const subMs = rig.getNow();
  rig.writePro(makeProState(subMs, {
    lastAction: 'awaiting_submit_review:dots-auto-stuck',
    activeWave: { waveId: 'dots-auto-stuck', submissionUncertain: true, startedAt: iso(subMs) },
  }));
  rig.advance(DEFAULT_PRO_STALE_AFTER_MS + 1_000);
  res = await rig.get();
  assert.equal(seatById(res.body, 'pro').state, 'stale');
  assert.equal(seatById(res.body, 'pro').lastKnownState, 'submission_uncertain');
  assert.equal(seatById(res.body, 'pro').submissionUncertain, true);

  // Partial configuration (autopilotStateDir only) keeps Pro healthy with unconfigured queue.
  const partialRead = createDotsActivityReader({ autopilotStateDir: rig.autopilotDir, now: rig.getNow });
  rig.writePro(makeProState(rig.getNow()));
  const partial = await partialRead();
  assert.equal(partial.seats[0].state, 'idle');
  assert.equal(partial.seats[0].queue.status, 'unconfigured');
  assert.equal(partial.seats[1].state, 'unavailable');
  assert.equal(partial.seats[1].reason, 'source_unconfigured');

  // Symlinked state directory is rejected.
  const realDir = mkdtempSync(join(tmpdir(), 'laa-dots-real-'));
  const linkDir = join(rig.api.dir, 'laa-dots-link');
  t.after(() => rmSync(realDir, { recursive: true, force: true }));
  symlinkSync(realDir, linkDir);
  const linkRead = createDotsActivityReader({ autopilotStateDir: linkDir, now: rig.getNow });
  const linkSnap = await linkRead();
  assert.equal(linkSnap.seats[0].state, 'unavailable');
  assert.equal(linkSnap.seats[0].reason, 'symlink_rejected');
});
