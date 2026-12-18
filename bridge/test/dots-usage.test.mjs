import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { mkdirSync, mkdtempSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import {
  DEFAULT_DOTS_SUBAGENTS,
  DEFAULT_DOTS_TIER,
  buildDotsUsageReport,
  dotsStatusOf,
  normalizeDotsUsage,
  parseDotsUsage,
  readDotsLiveStatus,
} from '../src/dots-usage.mjs';
import { dotsCommand } from '../src/cli-dots.mjs';
import { createDotsUsageRoutes } from '../src/routes/dots-usage.mjs';
import { createProjectStore } from '../src/routes/projects.mjs';
import { openRequirementsSummary } from '../src/routes/project-requirements.mjs';
import { createSessionStore } from '../src/sessions/store.mjs';
import { buildWorkPulse } from '../src/sessions/work-pulse.mjs';

const ISO = '2026-12-14T07:20:00.000Z';

test('existing wave identity survives an effort change; new legacy starts and relabeling fail closed', () => {
  for (const legacyTier of ['astra-6.3-persistent', 'astra-6.3-ultra']) {
    const old = { status: 'running', waveId: 'legacy-wave', tier: legacyTier, subagents: 6, startedAt: ISO };
    assert.equal(normalizeDotsUsage({ dotsUsage: old }).tier, old.tier);
    assert.equal(normalizeDotsUsage({ dotsUsage: { waveId: 'unknown' } }).tier, null);
    const used = parseDotsUsage({ status: 'used', sequence: 57, handoffPath: '/tmp/prev' }, ISO, old);
    assert.equal(used.tier, old.tier);
    assert.equal(parseDotsUsage({ status: 'used', tier: old.tier }, ISO, used).tier, old.tier);
    for (const invalid of [old, { ...old, waveId: 'new' }, { status: 'used', waveId: 'new', tier: old.tier },
      { ...old, status: 'used', tier: DEFAULT_DOTS_TIER }, { status: 'running', waveId: old.waveId }]) {
      assert.throws(() => parseDotsUsage(invalid, ISO, used), /no tier downgrade/);
    }
    assert.throws(() => parseDotsUsage(old, ISO), /no tier downgrade/);
    const next = parseDotsUsage({ status: 'running', waveId: 'fresh-wave' }, ISO, used);
    assert.equal(next.tier, 'astra-6.2-ultra');
    assert.equal(next.handoffPath, null);
    assert.equal(next.sequence, null);
    assert.throws(() => parseDotsUsage({ status: 'used', tier: old.tier }, ISO, next), /no tier downgrade/);
  }
});

test('parseDotsUsage enforces the Ultra plan, subagents=6, and valid status transitions', () => {
  const running = parseDotsUsage({ status: 'running', waveId: 'dots-auto-req_000000000001-ab12cd34' }, ISO);
  assert.equal(running.status, 'running');
  assert.equal(running.tier, DEFAULT_DOTS_TIER);
  assert.equal(running.subagents, DEFAULT_DOTS_SUBAGENTS);
  assert.equal(running.startedAt, ISO);
  assert.equal(running.completedAt, null);

  const used = parseDotsUsage({
    status: 'used',
    waveId: 'dots-auto-req_000000000001-ab12cd34',
    handoffPath: '/Users/laa/.local/state/laa-dots-autopilot/handoffs/brief.md',
    verifiedUrls: 8,
    totalUrls: 10,
    sequence: 58,
  }, '2026-12-14T07:35:00.000Z', running);
  assert.equal(used.status, 'used');
  assert.equal(used.startedAt, ISO);
  assert.equal(used.completedAt, '2026-12-14T07:35:00.000Z');
  assert.equal(used.verifiedUrls, 8);
  assert.equal(used.sequence, 58);

  const excl = parseDotsUsage({ status: 'excluded_confidential', reason: 'accounting' }, ISO);
  assert.equal(excl.status, 'excluded_confidential');
  assert.equal(excl.reason, 'accounting');

  assert.throws(() => parseDotsUsage({ status: 'running' }, ISO), /waveId is required/);
  assert.throws(() => parseDotsUsage({ status: 'running', waveId: 'w1-ok', tier: 'fast' }, ISO), /no tier downgrade/);
  assert.throws(() => parseDotsUsage({ status: 'running', waveId: 'w1-ok', subagents: 3 }, ISO), /must be fixed at 6/);
  assert.throws(() => parseDotsUsage({ status: 'unknown' }, ISO), /unused, running, used or excluded_confidential/);
  assert.throws(() => parseDotsUsage({ status: 'unused', secretLeak: 'nope' }, ISO), /unsupported field/);
});

test('laa-bridge dots CLI marks requirement, syncs linked active sessions, and reports unified status', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-dots-cli-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const nowMs = Date.parse(ISO);
  writeFileSync(join(dir, 'projects.json'), JSON.stringify({
    schema: 3,
    projects: {
      prj_e5895b351848: {
        id: 'prj_e5895b351848',
        name: 'Trading',
        nameSource: 'owner',
        version: 1,
        createdAt: ISO,
        updatedAt: ISO,
        files: [],
        requirements: [
          {
            id: 'req_0ee7699ba3d1',
            title: 'Gazania multi-horizon research',
            status: 'in_progress',
            source: 'owner',
            sessionIds: ['ses_0000000000000001'],
            order: 0,
            updatedAt: ISO,
          },
          {
            id: 'req_000000000002',
            title: 'Private tax filing check',
            status: 'not_started',
            source: 'owner',
            sessionIds: [],
            order: 1,
            updatedAt: ISO,
          },
        ],
      },
    },
  }));
  writeFileSync(join(dir, 'sessions.json'), JSON.stringify({
    schema: 1,
    sessions: {
      ses_0000000000000001: {
        id: 'ses_0000000000000001',
        name: 'Trading｜Research',
        projectId: 'prj_e5895b351848',
        phase: 'running',
        version: 1,
        createdAt: ISO,
        updatedAt: ISO,
        delegate: { sessionId: '11111111-1111-1111-1111-111111111111' },
      },
    },
    streams: {},
  }));

  const lines = [];
  const origLog = console.log;
  console.log = (line) => lines.push(line);
  t.after(() => { console.log = origLog; });

  const rcMark = await dotsCommand(
    ['mark-req', 'Trading', 'req_0ee7699ba3d1'],
    {
      status: 'running',
      'wave-id': 'dots-auto-req_0ee7699ba3d1-a1b2c3d4',
      tier: 'astra-6.2-ultra',
      subagents: '6',
      'sync-sessions': true,
      json: true,
    },
    { stateDir: dir, now: () => nowMs },
  );
  assert.equal(rcMark, 0);
  const marked = JSON.parse(lines.at(-1));
  assert.equal(marked.ok, true);
  assert.equal(marked.data.dotsStatus, 'running');
  assert.equal(marked.data.dotsUsage.tier, 'astra-6.2-ultra');
  assert.deepEqual(marked.data.syncedSessionIds, ['ses_0000000000000001']);

  const rcMarkSes = await dotsCommand(
    ['mark-session', 'ses_0000000000000001'],
    {
      status: 'running',
      'wave-id': 'dots-auto-req_0ee7699ba3d1-a1b2c3d4',
      tier: 'astra-6.2-ultra',
      subagents: '6',
      json: true,
    },
    { stateDir: dir, now: () => nowMs },
  );
  assert.equal(rcMarkSes, 0);
  const markedSes = JSON.parse(lines.at(-1));
  assert.equal(markedSes.ok, true);
  assert.equal(markedSes.data.dotsUsage.tier, 'astra-6.2-ultra');

  const rcExcl = await dotsCommand(
    ['mark-req', 'prj_e5895b351848', 'req_000000000002'],
    { status: 'excluded_confidential', reason: 'accounting', json: true },
    { stateDir: dir, now: () => nowMs },
  );
  assert.equal(rcExcl, 0);

  const rcStatus = await dotsCommand(['status'], { json: true }, { stateDir: dir, now: () => nowMs });
  assert.equal(rcStatus, 0);
  const report = JSON.parse(lines.at(-1)).data;
  assert.equal(report.tier, 'astra-6.2-ultra');
  assert.equal(report.reasoningEffort, 'ultra');
  assert.equal(report.subagents, 6);
  assert.deepEqual(report.requirements.byDotsStatus, {
    unused: 0,
    running: 1,
    used: 0,
    excluded_confidential: 1,
  });
  assert.deepEqual(report.sessions.byDotsStatus, {
    unused: 0,
    running: 1,
    used: 0,
    excluded_confidential: 0,
  });

  // Also verify openRequirementsSummary exposes dotsStatus and byDotsStatus
  const projectStore = createProjectStore({ file: join(dir, 'projects.json') });
  const openSummary = openRequirementsSummary(projectStore.list());
  assert.equal(openSummary.byDotsStatus.running, 1);
  assert.equal(openSummary.byDotsStatus.excluded_confidential, 1);
  assert.equal(openSummary.items[0].dotsStatus, 'running');

  // Verify work-pulse exposes per-session dotsStatus, dotsWaveId and aggregate counts
  const sessionStore = createSessionStore({ file: join(dir, 'sessions.json') });
  const pulse = buildWorkPulse(sessionStore.all(), { projects: projectStore.list(), now: () => nowMs });
  assert.equal(pulse.dots.running, 1);
  assert.equal(pulse.active[0].dotsStatus, 'running');
  assert.equal(pulse.active[0].dotsWaveId, 'dots-auto-req_0ee7699ba3d1-a1b2c3d4');
});

test('HTTP /v1/dots/usage GET and POST read and update requirement/session dotsUsage', () => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-dots-http-'));
  try {
    const nowMs = Date.parse(ISO);
    const projectStore = createProjectStore({ file: join(dir, 'projects.json'), now: () => nowMs });
    const sessionStore = createSessionStore({ file: join(dir, 'sessions.json'), now: () => nowMs });
    projectStore.mutate((all) => {
      all.prj_e5895b351848 = {
        id: 'prj_e5895b351848',
        name: 'Trading',
        nameSource: 'owner',
        version: 1,
        createdAt: ISO,
        updatedAt: ISO,
        requirements: [{ id: 'req_aaaaaaaaaaaa', title: 'Alpha', status: 'in_progress', source: 'ai', sessionIds: ['ses_aaaaaaaaaaaaaaaa'], order: 0, updatedAt: ISO }],
      };
    });
    sessionStore.create({
      record: {
        id: 'ses_aaaaaaaaaaaaaaaa',
        name: 'Trading｜Alpha',
        projectId: 'prj_e5895b351848',
        phase: 'running',
        version: 1,
        createdAt: ISO,
        updatedAt: ISO,
      },
    });
    const routes = createDotsUsageRoutes({ projectStore, sessionStore, now: () => nowMs });
    const getRoute = routes.find((r) => r.method === 'GET' && r.path === '/v1/dots/usage');
    const postRoute = routes.find((r) => r.method === 'POST' && r.path === '/v1/dots/usage');

    const before = getRoute.handler({ req: { url: '/v1/dots/usage' } });
    assert.equal(before.status, 200);
    assert.equal(before.data.requirements.byDotsStatus.unused, 1);

    const postRes = postRoute.handler({
      rawBody: Buffer.from(JSON.stringify({
        projectId: 'prj_e5895b351848',
        requirementId: 'req_aaaaaaaaaaaa',
        syncSessions: true,
        dotsUsage: { status: 'used', waveId: 'dots-auto-req_aaaaaaaaaaaa-1234', verifiedUrls: 5, totalUrls: 6, sequence: 60 },
      })),
    });
    assert.equal(postRes.status, 200);
    assert.equal(postRes.data.dotsStatus, 'used');
    assert.deepEqual(postRes.data.syncedSessionIds, ['ses_aaaaaaaaaaaaaaaa']);

    const after = getRoute.handler({ req: { url: '/v1/dots/usage?projectId=prj_e5895b351848' } });
    assert.equal(after.data.requirements.byDotsStatus.used, 1);
    assert.equal(after.data.sessions.byDotsStatus.used, 1);
    assert.equal(dotsStatusOf(sessionStore.get('ses_aaaaaaaaaaaaaaaa')), 'used');
    // A late link inherits the existing requirement's effort from the store, not a new request.
    projectStore.mutate((all) => {
      const item = all.prj_e5895b351848.requirements[0];
      item.dotsUsage = { status: 'running', tier: 'astra-6.3-persistent', waveId: 'old-wave', subagents: 6, startedAt: ISO };
    });
    const close = postRoute.handler({ rawBody: Buffer.from(JSON.stringify({
      projectId: 'prj_e5895b351848', requirementId: 'req_aaaaaaaaaaaa', syncSessions: true,
      dotsUsage: { status: 'used', waveId: 'old-wave', sequence: 61 },
    })) });
    assert.equal(close.data.dotsUsage.tier, 'astra-6.3-persistent');
    assert.deepEqual(sessionStore.get('ses_aaaaaaaaaaaaaaaa').dotsUsage, close.data.dotsUsage);
    assert.throws(() => postRoute.handler({ rawBody: Buffer.from(JSON.stringify({
      sessionId: 'ses_aaaaaaaaaaaaaaaa', dotsUsage: { status: 'running', waveId: 'old-wave' },
    })) }), /no tier downgrade/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('importDirectory preserves dotsUsage across compacted archived rows with zero rewrite storm', () => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-dots-sync-'));
  try {
    const file = join(dir, 'sessions.json');
    const oldMs = Date.parse('2026-12-01T00:00:00.000Z');
    const nowMs = Date.parse(ISO);
    const store = createSessionStore({ file, now: () => nowMs });
    const usage = parseDotsUsage({
      status: 'used',
      waveId: 'dots-auto-req_111111111111-abcd',
      verifiedUrls: 4,
      totalUrls: 4,
    }, '2026-12-01T00:10:00.000Z');
    store.create({
      record: {
        id: 'ses_bbbbbbbbbbbbbbbb',
        name: 'Archived Dots Session',
        projectId: 'prj_e5895b351848',
        phase: 'closed',
        archivedAt: new Date(oldMs).toISOString(),
        daemonArchivedAt: new Date(oldMs).toISOString(),
        version: 1,
        createdAt: new Date(oldMs).toISOString(),
        updatedAt: new Date(oldMs).toISOString(),
        dotsUsage: usage,
      },
    });
    const dirRow = {
      id: 'ses_bbbbbbbbbbbbbbbb',
      name: 'Archived Dots Session',
      projectId: 'prj_e5895b351848',
      phase: 'closed',
      daemonArchivedAt: new Date(oldMs).toISOString(),
      sourceUpdatedAt: new Date(oldMs).toISOString(),
    };
    store.importDirectory([dirRow]);
    const mtimeAfterFirst = statSync(file).mtimeMs;
    const eventsAfterFirst = store.headSeq('ses_bbbbbbbbbbbbbbbb');
    const transitionsSecond = store.importDirectory([dirRow]);
    const mtimeAfterSecond = statSync(file).mtimeMs;
    const eventsAfterSecond = store.headSeq('ses_bbbbbbbbbbbbbbbb');

    assert.equal(transitionsSecond.length, 0);
    assert.equal(eventsAfterSecond, eventsAfterFirst);
    assert.equal(mtimeAfterSecond, mtimeAfterFirst);
    assert.equal(dotsStatusOf(store.get('ses_bbbbbbbbbbbbbbbb')), 'used');
    assert.equal(store.get('ses_bbbbbbbbbbbbbbbb').dotsUsage.waveId, 'dots-auto-req_111111111111-abcd');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('buildDotsUsageReport defaults untouched open requirements and active sessions to unused', () => {
  const report = buildDotsUsageReport({
    projects: [{
      id: 'prj_e5895b351848',
      name: 'Trading',
      requirements: [{ id: 'req_111111111111', title: 'Untouched', status: 'not_started', sessionIds: [] }],
    }],
    sessions: [{
      id: 'ses_1111111111111111',
      name: 'Untouched Session',
      projectId: 'prj_e5895b351848',
      phase: 'running',
      updatedAt: ISO,
    }],
    now: () => Date.parse(ISO),
  });
  assert.equal(report.requirements.byDotsStatus.unused, 1);
  assert.equal(report.requirements.items[0].dotsStatus, 'unused');
  assert.equal(report.sessions.byDotsStatus.unused, 1);
  assert.equal(report.sessions.items[0].dotsStatus, 'unused');
});

test('readDotsLiveStatus and GET /api/dots expose 2-account live status, lease, harvest, and ignore pre-submit lock_busy', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-dots-live-'));
  try {
    const dualDir = join(dir, 'dual');
    const apDir = join(dir, 'autopilot');
    const gzFile = join(dir, 'gazania.json');
    mkdirSync(dualDir, { recursive: true });
    mkdirSync(apDir, { recursive: true });
    const nowMs = Date.parse('2026-12-18T00:00:00.000Z');
    const nowSec = nowMs / 1000;
    writeFileSync(join(dualDir, 'status.json'), JSON.stringify({ ok: true, at: '2026-12-18T00:00:00Z', plus: { action: 'reserved_for_interactive_session' } }));
    writeFileSync(join(dualDir, 'plus_state.json'), JSON.stringify({ activeWave: null, lastAction: 'collected:w1', lastTickAt: '2026-12-18T00:00:00Z', completed: [{ id: '1' }], timedOut: [] }));
    writeFileSync(join(dualDir, 'pro_queue.json'), JSON.stringify({ items: [{ status: 'pending' }, { status: 'completed' }] }));
    writeFileSync(join(dualDir, 'plus_queue.json'), JSON.stringify({ items: [{ status: 'pending' }] }));
    writeFileSync(join(dualDir, 'adviser_queue.json'), JSON.stringify({ items: [] }));
    writeFileSync(join(dualDir, 'slot_lease.json'), JSON.stringify({ seat: 'plus', sessionId: 'ses_live1', acquiredAt: '2026-12-17T23:55:00Z', expiresAt: '2026-12-18T00:10:00Z', expiresEpoch: nowSec + 600 }));
    writeFileSync(join(dualDir, 'harvest_index.json'), JSON.stringify({ updatedAt: '2026-12-18T00:00:00Z', pendingCount: 3, proPendingCount: 2, plusPendingCount: 1, importedCount: 10, lastBatchId: 'resume-1', lastHarvestAt: '2026-12-17T23:50:00Z', hasLatestStaging: true }));
    writeFileSync(join(apDir, 'state.json'), JSON.stringify({ activeWave: { waveId: 'wave-pro-1', targetId: 'req_1', projectId: 'prj_edfcedd0785c', startedAt: '2026-12-17T23:58:00Z' }, lastAction: 'dispatched:wave-pro-1', lastTickAt: '2026-12-17T23:59:00Z', completed: [{}, {}] }));
    writeFileSync(gzFile, JSON.stringify({ ultra_pending_collect: null, unconfirmed_pending: { ultra: { error: 'autopilot_lock_busy' } } }));

    const snap = readDotsLiveStatus({ dualStateDir: dualDir, autopilotStateDir: apDir, gazaniaStateFile: gzFile, now: () => nowMs });
    assert.equal(snap.schema, 'laa.dots-live-status.v1');
    assert.equal(snap.degraded, false);
    assert.equal(snap.slotAllocation.mode, '1_interactive_1_prequeued');
    assert.equal(snap.interactiveLease.active, true);
    assert.equal(snap.interactiveLease.sessionId, 'ses_live1');
    assert.equal(snap.interactiveLease.remainingSeconds, 600);
    assert.equal(snap.plus.role, 'interactive_reserved');
    assert.equal(snap.plus.gazaniaPendingUltra, false);
    assert.equal(snap.pro.activeWaveId, 'wave-pro-1');
    assert.equal(snap.pro.queueCounts.pending, 1);
    assert.equal(snap.harvest.pendingCount, 3);
    assert.equal(JSON.stringify(snap).includes(dir), false, 'must not expose host filesystem paths');

    // Dual-auth rejects unauthenticated callers and accepts Monet bearer token.
    const token = 'test-monet-token-value';
    const tokenHash = createHash('sha256').update(token).digest('hex');
    const projectStore = createProjectStore({ file: join(dir, 'projects.json'), now: () => nowMs });
    const sessionStore = createSessionStore({ file: join(dir, 'sessions.json'), now: () => nowMs });
    const routes = createDotsUsageRoutes({
      projectStore,
      sessionStore,
      tokenHash,
      dotsOptions: { dualStateDir: dualDir, autopilotStateDir: apDir, gazaniaStateFile: gzFile },
      now: () => nowMs,
    });
    const apiRoute = routes.find((r) => r.method === 'GET' && r.path === '/api/dots');
    const v1Route = routes.find((r) => r.method === 'GET' && r.path === '/v1/dots/status');
    assert.ok(apiRoute && v1Route);
    assert.throws(() => apiRoute.handler({ req: { headers: {} } }), (err) => err?.status === 401);
    const res = apiRoute.handler({ req: { headers: { authorization: `Bearer ${token}` } } });
    assert.equal(res.status, 200);
    assert.equal(res.data.pro.activeWaveId, 'wave-pro-1');
    assert.equal(v1Route.handler({ req: { headers: { authorization: `Bearer ${token}` } } }).data.harvest.pendingCount, 3);

    // Pre-submit refusal substrings also keep gazaniaPendingUltra=false.
    for (const preSubmitErr of [
      'destination_or_digest_mismatch: preview changed',
      'Refused: preview digest or destination seat changed',
      'public context refused before submit',
      'dots_paused: emergency stop',
    ]) {
      writeFileSync(gzFile, JSON.stringify({ unconfirmed_pending: { ultra: { error: preSubmitErr } } }));
      const nonUncertain = readDotsLiveStatus({ dualStateDir: dualDir, autopilotStateDir: apDir, gazaniaStateFile: gzFile, now: () => nowMs });
      assert.equal(nonUncertain.plus.gazaniaPendingUltra, false, `expected false for pre-submit error: ${preSubmitErr}`);
    }

    // Real uncertain post-submit error still sets gazaniaPendingUltra=true; expired lease turns inactive.
    writeFileSync(gzFile, JSON.stringify({ unconfirmed_pending: { ultra: { error: 'dot_submit_unconfirmed' } } }));
    const later = readDotsLiveStatus({ dualStateDir: dualDir, autopilotStateDir: apDir, gazaniaStateFile: gzFile, now: () => nowMs + 700_000 });
    assert.equal(later.interactiveLease.active, false);
    assert.equal(later.plus.role, 'interactive');
    assert.equal(later.plus.gazaniaPendingUltra, true);

    // Missing state files report degraded=true cleanly.
    const deg = readDotsLiveStatus({ dualStateDir: join(dir, 'missing1'), autopilotStateDir: join(dir, 'missing2'), gazaniaStateFile: join(dir, 'missing3'), now: () => nowMs });
    assert.equal(deg.degraded, true);
    assert.ok(deg.missingFiles.length >= 3);

    // CLI `dots live --json`
    const prevDual = process.env.LAA_DOTS_DUAL_STATE_DIR;
    const prevAp = process.env.LAA_DOTS_AUTOPILOT_STATE_DIR;
    const prevGz = process.env.LAA_DOTS_GAZANIA_STATE_FILE;
    process.env.LAA_DOTS_DUAL_STATE_DIR = dualDir;
    process.env.LAA_DOTS_AUTOPILOT_STATE_DIR = apDir;
    process.env.LAA_DOTS_GAZANIA_STATE_FILE = gzFile;
    const logs = [];
    const origLog = console.log;
    console.log = (s) => logs.push(s);
    try {
      const rc = await dotsCommand(['live'], { json: true }, { stateDir: dir, now: () => nowMs });
      assert.equal(rc, 0);
      const parsed = JSON.parse(logs[0]);
      assert.equal(parsed.ok, true);
      assert.equal(parsed.data.pro.activeWaveId, 'wave-pro-1');
    } finally {
      console.log = origLog;
      if (prevDual === undefined) delete process.env.LAA_DOTS_DUAL_STATE_DIR; else process.env.LAA_DOTS_DUAL_STATE_DIR = prevDual;
      if (prevAp === undefined) delete process.env.LAA_DOTS_AUTOPILOT_STATE_DIR; else process.env.LAA_DOTS_AUTOPILOT_STATE_DIR = prevAp;
      if (prevGz === undefined) delete process.env.LAA_DOTS_GAZANIA_STATE_FILE; else process.env.LAA_DOTS_GAZANIA_STATE_FILE = prevGz;
    }
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

