import assert from 'node:assert/strict';
import { chmodSync, mkdirSync, mkdtempSync, renameSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import {
  BUILD_ENV_SCHEMA,
  MAX_XCC_LEDGER_BYTES,
  buildEnvEtag,
  createBuildEnvReader,
} from '../src/sessions/build-env.mjs';
import { startBridge } from './helpers.mjs';

const BASE_MS = Date.parse('2026-12-20T08:00:00.000Z');
const iso = (ms) => new Date(ms).toISOString();

function atomicWriteJson(filePath, value) {
  const tmp = `${filePath}.${process.pid}.${Math.random().toString(16).slice(2)}.tmp`;
  writeFileSync(tmp, JSON.stringify(value), { mode: 0o600 });
  renameSync(tmp, filePath);
}

function makeXccLedger(runs = {}) {
  return {
    schema: 'laa.xcc-ledger.v1',
    runs,
  };
}

function makeGrokLedger(receipts = []) {
  return {
    schema: 'laa.grok-mac-vm-ledger.v1',
    receipts,
  };
}

function makeGrokActive(leases = []) {
  return {
    schema: 'laa.grok-mac-vm-active.v1',
    leases,
  };
}

async function setupRig(t, { startMs = BASE_MS, configureSupervisor = true } = {}) {
  let clock = startMs;
  const now = () => clock;
  const api = await startBridge({
    now,
    supervisorFile: configureSupervisor ? (dir) => join(dir, 'laa-orchestrate', 'supervisor-status.json') : null,
  });
  t.after(() => api.close());

  const xccDir = join(api.dir, 'laa-xcc');
  mkdirSync(xccDir, { recursive: true, mode: 0o700 });
  const token = await api.token(['sessions:read']);

  return {
    api,
    token,
    xccDir,
    getNow: () => clock,
    advance: (ms) => { clock += ms; },
    writeXcc: (doc) => atomicWriteJson(join(xccDir, 'ledger.json'), doc),
    writeGrokLedger: (doc) => atomicWriteJson(join(xccDir, 'grok-vm-ledger.json'), doc),
    writeGrokActive: (doc) => atomicWriteJson(join(xccDir, 'grok-vm-active.json'), doc),
    get: (headers = {}) => api.request('/v1/sessions/build-env', { token, headers }),
  };
}

test('GET /v1/sessions/build-env enforces auth, sessions:read scope, read-only methods, and unconfigured isolation', async (t) => {
  const { api, get } = await setupRig(t, { configureSupervisor: false });

  assert.equal((await api.request('/v1/sessions/build-env')).status, 401);
  const wrongScope = await api.token(['projects:read']);
  assert.equal((await api.request('/v1/sessions/build-env', { token: wrongScope })).status, 403);
  const writeToken = await api.token(['sessions:read', 'sessions:write']);
  assert.equal((await api.request('/v1/sessions/build-env', { method: 'POST', token: writeToken, body: {} })).status, 405);
  assert.equal((await api.request('/v1/sessions/build-env', { method: 'DELETE', token: writeToken })).status, 405);

  const res = await get();
  assert.equal(res.status, 200);
  assert.equal(res.body.data.schema, BUILD_ENV_SCHEMA);
  assert.equal(res.body.data.xcodeCloud.state, 'unavailable');
  assert.equal(res.body.data.xcodeCloud.reason, 'source_unconfigured');
  assert.equal(res.body.data.grokMacVm.state, 'unavailable');
  assert.equal(res.body.data.grokMacVm.reason, 'source_unconfigured');
  assert.equal(res.body.data.macMini.state, 'unavailable');
});

test('reports idle Xcode Cloud and Grok VM with budget breakdown and emits stable weak ETag / 304', async (t) => {
  const rig = await setupRig(t);
  rig.writeXcc(makeXccLedger({
    'run-1': {
      app: 'hortensia',
      kind: 'testflight',
      executionProgress: 'COMPLETE',
      completionStatus: 'SUCCEEDED',
      month: '2026-12',
      computeMinutes: 662.8,
      createdDate: iso(BASE_MS - 3_600_000),
      finishedDate: iso(BASE_MS - 1_800_000),
    },
    'run-2': {
      app: 'notes',
      kind: 'capture',
      executionProgress: 'COMPLETE',
      completionStatus: 'SUCCEEDED',
      month: '2026-12',
      computeMinutes: 564.91,
      createdDate: iso(BASE_MS - 7_200_000),
      finishedDate: iso(BASE_MS - 5_400_000),
    },
  }));
  rig.writeGrokLedger(makeGrokLedger([
    {
      app: 'public-fixture',
      kind: 'public-fixture',
      status: 'SUCCEEDED',
      recordedAt: iso(BASE_MS - 600_000),
      runUrl: 'https://cursor.com/agents/bc-secret-should-not-leak',
      poolUsage: 'Premium 1% weekly included usage; Additional usage $0.00',
    },
  ]));

  const r1 = await rig.get();
  assert.equal(r1.status, 200);
  const etag1 = r1.headers.get('etag');
  assert.ok(etag1 && etag1.startsWith('W/"'));
  assert.equal(etag1, buildEnvEtag(r1.body.data));

  const xc = r1.body.data.xcodeCloud;
  assert.equal(xc.state, 'idle');
  assert.equal(xc.runningCount, 0);
  assert.equal(xc.queuedCount, 0);
  assert.equal(xc.releaseAvailable, true);
  assert.equal(xc.budget.measuredMinutes, 1227.71);
  assert.equal(xc.budget.releaseMinutes, 662.8);
  assert.equal(xc.budget.nonReleaseMinutes, 564.91);
  assert.equal(xc.budget.remainingFreeMinutes, 272.29);
  assert.equal(xc.budget.releaseOnlyDefault, true);
  assert.equal(xc.lastRun.app, 'hortensia');

  const gvm = r1.body.data.grokMacVm;
  assert.equal(gvm.state, 'idle');
  assert.equal(gvm.activeCount, 0);
  assert.equal(gvm.totalReceipts, 1);
  assert.equal(gvm.poolUsedPct, 1);
  assert.equal(gvm.githubAppAuthorized, false);
  assert.equal(gvm.publicReposOnly, true);

  // Privacy: runUrl must never appear on the wire.
  assert.equal(JSON.stringify(r1.body).includes('cursor.com'), false);
  assert.equal(JSON.stringify(r1.body).includes('bc-secret'), false);

  // Time advances without file changes -> 304 Not Modified!
  rig.advance(10_000);
  const r2 = await rig.get({ 'if-none-match': etag1 });
  assert.equal(r2.status, 304);
});

test('tracks parallel active runs, queued runs, stuck watchdog state, and Grok VM lease expiry', async (t) => {
  const rig = await setupRig(t);
  rig.writeXcc(makeXccLedger({
    'run-active': {
      app: 'hortensia',
      kind: 'testflight',
      executionProgress: 'RUNNING',
      month: '2026-12',
      createdDate: iso(BASE_MS - 300_000),
      startedDate: iso(BASE_MS - 240_000),
    },
    'run-queued': {
      app: 'notes',
      kind: 'archive-ios',
      executionProgress: 'PENDING',
      month: '2026-12',
      createdDate: iso(BASE_MS - 60_000),
    },
  }));
  rig.writeGrokLedger(makeGrokLedger([]));
  rig.writeGrokActive(makeGrokActive([
    {
      leaseId: 'gvm-lease-1',
      app: 'hortensia',
      kind: 'sim-capture',
      fixtureRepro: false,
      startedAt: iso(BASE_MS - 120_000),
      expiresAt: iso(BASE_MS + 60_000),
    },
    {
      leaseId: 'gvm-lease-2',
      app: 'alstroemeria',
      kind: 'sim-test',
      fixtureRepro: true,
      startedAt: iso(BASE_MS - 60_000),
      expiresAt: iso(BASE_MS + 180_000),
    },
    {
      leaseId: 'gvm-lease-expired',
      app: 'gazania',
      kind: 'sim-capture',
      fixtureRepro: true,
      startedAt: iso(BASE_MS - 7_200_000),
      expiresAt: iso(BASE_MS - 1_000),
    },
  ]));

  const r1 = await rig.get();
  assert.equal(r1.status, 200);
  const etag1 = r1.headers.get('etag');
  assert.equal(r1.body.data.xcodeCloud.state, 'running');
  assert.equal(r1.body.data.xcodeCloud.runningCount, 1);
  assert.equal(r1.body.data.xcodeCloud.queuedCount, 1);
  assert.equal(r1.body.data.xcodeCloud.budget.effectiveRemainingFreeMinutes, 1380);
  assert.equal(r1.body.data.grokMacVm.state, 'running');
  assert.equal(r1.body.data.grokMacVm.activeCount, 2);
  assert.equal(r1.body.data.grokMacVm.activeJobs[0].app, 'alstroemeria');

  // Advance past gvm-lease-1 expiry -> activeCount drops to 1 and ETag flips to 200.
  rig.advance(90_000);
  const r2 = await rig.get({ 'if-none-match': etag1 });
  assert.equal(r2.status, 200);
  assert.equal(r2.body.data.grokMacVm.activeCount, 1);
  assert.notEqual(r2.headers.get('etag'), etag1);

  // Advance past 150m watchdog limit -> Xcode Cloud reports stale (run_stuck).
  rig.advance(160 * 60_000);
  const r3 = await rig.get();
  assert.equal(r3.body.data.xcodeCloud.state, 'stale');
  assert.equal(r3.body.data.xcodeCloud.reason, 'run_stuck');
  assert.equal(r3.body.data.grokMacVm.state, 'idle');
});

test('fails closed on corrupt, symlinked, oversized, and denied files and reads Mac mini holder safely', async (t) => {
  const dir = join(await (async () => {
    const { mkdtempSync } = await import('node:fs');
    const { tmpdir } = await import('node:os');
    return mkdtempSync(join(tmpdir(), 'laa-build-env-unit-'));
  })());
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const xccDir = join(dir, 'laa-xcc');
  const slotDir = join(dir, 'slots');
  mkdirSync(xccDir, { recursive: true });
  mkdirSync(slotDir, { recursive: true });

  writeFileSync(join(xccDir, 'ledger.json'), '{not-json');
  const target = join(dir, 'secret.json');
  writeFileSync(target, JSON.stringify(makeGrokLedger([])));
  symlinkSync(target, join(xccDir, 'grok-vm-ledger.json'));
  writeFileSync(join(slotDir, 'holder.json'), JSON.stringify({
    pid: 4242,
    priority: 'release',
    label: 'hortensia-testflight',
    startedAt: BASE_MS / 1000,
  }));

  let alive = true;
  const read = createBuildEnvReader({
    xccStateDir: xccDir,
    buildSlotDir: slotDir,
    isPidAlive: () => alive,
    now: () => BASE_MS,
  });

  const s1 = await read();
  assert.equal(s1.xcodeCloud.state, 'unavailable');
  assert.equal(s1.xcodeCloud.reason, 'corrupt_json');
  assert.equal(s1.grokMacVm.state, 'unavailable');
  assert.equal(s1.grokMacVm.reason, 'symlink_rejected');
  assert.equal(s1.macMini.state, 'running');
  assert.equal(s1.macMini.holder.priority, 'release');
  assert.equal(s1.macMini.holder.label, 'hortensia-testflight');

  alive = false;
  const s2 = await read();
  assert.equal(s2.macMini.state, 'idle');
  assert.equal(s2.macMini.holder, null);

  // Corrupt active lease file fails closed even when grok ledger is valid.
  const grokValid = makeGrokLedger([]);
  rmSync(join(xccDir, 'grok-vm-ledger.json'));
  writeFileSync(join(xccDir, 'grok-vm-ledger.json'), JSON.stringify(grokValid));
  writeFileSync(join(xccDir, 'grok-vm-active.json'), '{bad');
  const s3 = await read();
  assert.equal(s3.grokMacVm.state, 'unavailable');
  assert.equal(s3.grokMacVm.reason, 'corrupt_json');

  // Oversized file is rejected before full read.
  writeFileSync(join(xccDir, 'ledger.json'), ' '.repeat(MAX_XCC_LEDGER_BYTES + 8));
  const s4 = await read();
  assert.equal(s4.xcodeCloud.state, 'unavailable');
  assert.equal(s4.xcodeCloud.reason, 'file_too_large');

  // Unreadable (chmod 000) file fails closed if non-root.
  if (process.getuid?.() !== 0) {
    writeFileSync(join(xccDir, 'ledger.json'), JSON.stringify(makeXccLedger({})));
    chmodSync(join(xccDir, 'ledger.json'), 0o000);
    t.after(() => { try { chmodSync(join(xccDir, 'ledger.json'), 0o600); } catch {} });
    const s5 = await read();
    assert.equal(s5.xcodeCloud.state, 'unavailable');
    assert.equal(s5.xcodeCloud.reason, 'permission_denied');
  }
});

test('reports capped when Xcode Cloud monthly free tier is exhausted', async (t) => {
  const rig = await setupRig(t);
  rig.writeXcc(makeXccLedger({
    'run-big': {
      app: 'hortensia',
      kind: 'testflight',
      executionProgress: 'COMPLETE',
      completionStatus: 'SUCCEEDED',
      month: '2026-12',
      computeMinutes: 1500,
      createdDate: iso(BASE_MS - 3_600_000),
      finishedDate: iso(BASE_MS - 600_000),
    },
  }));
  rig.writeGrokLedger(makeGrokLedger([]));

  const res = await rig.get();
  assert.equal(res.status, 200);
  assert.equal(res.body.data.xcodeCloud.state, 'capped');
  assert.equal(res.body.data.xcodeCloud.releaseAvailable, false);
  assert.equal(res.body.data.xcodeCloud.budget.remainingFreeMinutes, 0);
});

test('reads Grok VM GitHub App authorization dynamically from xcode-cloud.json (J37)', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-build-env-cfg-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const xccDir = join(dir, 'xcc');
  const slotDir = join(dir, 'slot');
  mkdirSync(xccDir, { recursive: true });
  mkdirSync(slotDir, { recursive: true });
  writeFileSync(join(xccDir, 'ledger.json'), JSON.stringify(makeXccLedger({})));
  writeFileSync(join(xccDir, 'grok-vm-ledger.json'), JSON.stringify(makeGrokLedger([])));
  const cfgPath = join(dir, 'xcode-cloud.json');
  writeFileSync(cfgPath, JSON.stringify({
    schema: 'laa.xcode-cloud-config.v2',
    grokMacVm: {
      githubApp: {
        authorized: true,
        selectedRepositories: ['LaaFloralia/dev', 'LaaFloralia/journal'],
      },
    },
  }));

  const read = createBuildEnvReader({
    xccStateDir: xccDir,
    buildSlotDir: slotDir,
    xccConfigFile: cfgPath,
    now: () => BASE_MS,
  });

  const s1 = await read();
  assert.equal(s1.grokMacVm.githubAppAuthorized, true);
  assert.equal(s1.grokMacVm.publicReposOnly, false);
  assert.equal(s1.parallelPolicy.privateDevLane, 'grok_mac_vm');

  // Empty selectedRepositories or authorized=false fails closed to mac_mini.
  writeFileSync(cfgPath, JSON.stringify({
    schema: 'laa.xcode-cloud-config.v2',
    grokMacVm: {
      githubApp: {
        authorized: true,
        selectedRepositories: [],
      },
    },
  }));
  const s2 = await read();
  assert.equal(s2.grokMacVm.githubAppAuthorized, false);
  assert.equal(s2.grokMacVm.publicReposOnly, true);
  assert.equal(s2.parallelPolicy.privateDevLane, 'mac_mini');
  assert.notEqual(buildEnvEtag(s1), buildEnvEtag(s2));
});
