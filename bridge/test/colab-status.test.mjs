import assert from 'node:assert/strict';
import { mkdirSync, renameSync, symlinkSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import test from 'node:test';
import {
  COLAB_STATUS_SCHEMA,
  DEFAULT_COLAB_STALE_MS,
  MAX_ACCOUNTS_BYTES,
  colabStatusEtag,
  createColabStatusReader,
  sessionColabView,
} from '../src/sessions/colab-status.mjs';
import { startBridge } from './helpers.mjs';

const BASE_MS = Date.parse('2026-12-20T13:30:00.000Z');
const iso = (ms) => new Date(ms).toISOString();

function atomicWriteJson(filePath, value) {
  const tmp = `${filePath}.${process.pid}.${Math.random().toString(16).slice(2)}.tmp`;
  writeFileSync(tmp, JSON.stringify(value), { mode: 0o600 });
  renameSync(tmp, filePath);
}

function makeAccountsSnapshot({
  updatedAtMs = BASE_MS - 60_000,
  u1Active = 2,
  u2Active = 3,
  u1Limit = 5,
  u2Limit = 5,
  combinedActive = u1Active + u2Active,
  combinedLimit = u1Limit + u2Limit,
} = {}) {
  return {
    schema: 'laa.colab-accounts.v1',
    updated_at_utc: iso(updatedAtMs),
    combined_active_assignments: combinedActive,
    combined_concurrency_limit: combinedLimit,
    combined_live_balance_cu: 4451.18,
    combined_monthly_cu_quota: 4000.0,
    prewarm_enabled: false,
    accounts: {
      ultra1: {
        id: 'ultra1',
        label: 'Colab-A (Ultra1)',
        status: 'ready',
        concurrency_limit: u1Limit,
        keyring_service: 'laa-secret-keyring-ultra1',
        ledger_path: '/Users/laa/work/colab-supercompute/cu-ledger.jsonl',
        oauth_ok: true,
        token_present: true,
        live_usage: { active_assignments: u1Active, balance: 2026.62, usage_rate: 2.43 },
      },
      ultra2: {
        id: 'ultra2',
        label: 'Colab-B (Ultra2)',
        status: 'ready',
        concurrency_limit: u2Limit,
        keyring_service: 'laa-secret-keyring-ultra2',
        ledger_path: '/Users/laa/.local/state/laa-colab/accounts/ultra2/cu-ledger.jsonl',
        oauth_ok: true,
        token_present: true,
        live_usage: { active_assignments: u2Active, balance: 2424.56, usage_rate: 1.84 },
      },
    },
  };
}

function makeLlmRuntimeSnapshot({
  stopped = false,
  gpu = 'CUDA0: NVIDIA L4, 580.82.07',
  account = 'ultra2',
  tunnelPid = 999999,
  watchdogPid = 999998,
  createdAtMs = BASE_MS - 120_000,
  leaseExpiresMs = null,
} = {}) {
  return {
    schema: 'laa.colab-llm-runtime-state.v1',
    stopped,
    account,
    tunnel_pid: tunnelPid,
    watchdog_pid: watchdogPid,
    created_at_utc: iso(createdAtMs),
    control_socket: '/Users/laa/.local/state/laa-colab-llm/tunnel.ctl',
    intent_lease_expires_epoch: leaseExpiresMs !== null ? leaseExpiresMs / 1000 : null,
    bootstrap: { cuda_device: gpu },
  };
}

function stubAdapter() {
  return {
    async create({ title }) {
      return {
        sessionId: 'ag_colab_test_1',
        name: title,
        observed: { provider: 'claude', model: 'claude-opus-5-5', effort: 'high' },
        runtimeVerified: true,
        phase: 'running',
        harness: 'claude-code',
      };
    },
    async status() {
      return {
        observed: { provider: 'claude', model: 'claude-opus-5-5', effort: 'high' },
        runtimeVerified: true,
        phase: 'running',
        harness: 'claude-code',
      };
    },
  };
}

async function setupRig(t, { startMs = BASE_MS, configureSupervisor = true, alivePids = new Set(), withAdapter = false } = {}) {
  let clock = startMs;
  const now = () => clock;
  const api = await startBridge({
    now,
    supervisorFile: configureSupervisor ? (dir) => join(dir, 'laa-orchestrate', 'supervisor-status.json') : null,
    colabStatus: configureSupervisor ? { isPidAlive: (pid) => alivePids.has(pid) } : null,
    sessions: withAdapter ? { adapter: stubAdapter() } : null,
  });
  t.after(() => api.close());

  const colabDir = join(api.dir, 'laa-colab');
  const colabLlmDir = join(api.dir, 'laa-colab-llm');
  mkdirSync(colabDir, { recursive: true, mode: 0o700 });
  mkdirSync(colabLlmDir, { recursive: true, mode: 0o700 });
  const token = await api.token(['sessions:read', 'sessions:write']);

  return {
    api,
    token,
    colabDir,
    colabLlmDir,
    advance(ms) { clock += ms; },
    setClock(ms) { clock = ms; },
    getClock() { return clock; },
  };
}

test('GET /v1/sessions/colab requires sessions:read auth', async (t) => {
  const { api } = await setupRig(t);
  const unauth = await api.request('/v1/sessions/colab');
  assert.equal(unauth.status, 401);
  const wrongScope = await api.token(['decisions:read']);
  const forbidden = await api.request('/v1/sessions/colab', { token: wrongScope });
  assert.equal(forbidden.status, 403);
});

test('unconfigured or missing accounts.json fails closed as unavailable (never fabricates active)', async (t) => {
  const unconfigured = await setupRig(t, { configureSupervisor: false });
  const res1 = await unconfigured.api.request('/v1/sessions/colab', { token: unconfigured.token });
  assert.equal(res1.status, 200);
  assert.equal(res1.body.data.schema, COLAB_STATUS_SCHEMA);
  assert.equal(res1.body.data.state, 'unavailable');
  assert.equal(res1.body.data.scope, 'unknown');
  assert.equal(res1.body.data.activeCount, null);
  assert.equal(res1.body.data.reason, 'source_unconfigured');

  const missing = await setupRig(t);
  const res2 = await missing.api.request('/v1/sessions/colab', { token: missing.token });
  assert.equal(res2.status, 200);
  assert.equal(res2.body.data.state, 'unavailable');
  assert.equal(res2.body.data.scope, 'unknown');
  assert.equal(res2.body.data.activeCount, null);
  assert.equal(res2.body.data.reason, 'state_missing');
});

test('fresh accounts.json exposes active/idle counts, strips secrets, and returns 304 on unchanged polls', async (t) => {
  const rig = await setupRig(t);
  atomicWriteJson(join(rig.colabDir, 'accounts.json'), makeAccountsSnapshot({ u1Active: 2, u2Active: 3 }));

  const r1 = await rig.api.request('/v1/sessions/colab', { token: rig.token });
  assert.equal(r1.status, 200);
  const d1 = r1.body.data;
  assert.equal(d1.state, 'active');
  assert.equal(d1.scope, 'account');
  assert.equal(d1.activeCount, 5);
  assert.equal(d1.concurrencyLimit, 10);
  assert.equal(d1.accounts.length, 2);
  assert.equal(d1.freshUntil, iso(BASE_MS - 60_000 + DEFAULT_COLAB_STALE_MS));

  // Privacy: never emit keyring services, local paths, tokens, or URLs.
  const serialized = JSON.stringify(d1);
  assert.equal(serialized.includes('keyring'), false);
  assert.equal(serialized.includes('/Users/'), false);
  assert.equal(serialized.includes('cu-ledger'), false);
  assert.equal(serialized.includes('token'), false);

  const etag1 = r1.headers.get('etag');
  assert.equal(etag1, colabStatusEtag(d1));

  // Advance wall clock within freshness window: ETag stays stable -> 304.
  rig.advance(12_000);
  const r2 = await rig.api.request('/v1/sessions/colab', {
    token: rig.token,
    headers: { 'if-none-match': etag1 },
  });
  assert.equal(r2.status, 304);

  // Transition to zero active -> idle (200 OK with new ETag).
  atomicWriteJson(join(rig.colabDir, 'accounts.json'), makeAccountsSnapshot({
    updatedAtMs: rig.getClock(),
    u1Active: 0,
    u2Active: 0,
  }));
  const r3 = await rig.api.request('/v1/sessions/colab', {
    token: rig.token,
    headers: { 'if-none-match': etag1 },
  });
  assert.equal(r3.status, 200);
  assert.equal(r3.body.data.state, 'idle');
  assert.equal(r3.body.data.scope, 'account');
  assert.equal(r3.body.data.activeCount, 0);
});

test('stale accounts.json transitions to stale and never fabricates active', async (t) => {
  const rig = await setupRig(t);
  atomicWriteJson(join(rig.colabDir, 'accounts.json'), makeAccountsSnapshot({
    updatedAtMs: BASE_MS - 60_000,
    u1Active: 2,
    u2Active: 3,
  }));

  const fresh = await rig.api.request('/v1/sessions/colab', { token: rig.token });
  assert.equal(fresh.body.data.state, 'active');
  assert.equal(fresh.body.data.activeCount, 5);

  // Move past stale window (30 min).
  rig.advance(DEFAULT_COLAB_STALE_MS + 1_000);
  const stale = await rig.api.request('/v1/sessions/colab', {
    token: rig.token,
    headers: { 'if-none-match': fresh.headers.get('etag') },
  });
  assert.equal(stale.status, 200);
  assert.equal(stale.body.data.state, 'stale');
  assert.equal(stale.body.data.scope, 'unknown');
  assert.equal(stale.body.data.activeCount, null);
  assert.equal(stale.body.data.freshUntil, null);
});

test('rejects symlinked, corrupt, and oversized accounts.json safely', async (t) => {
  const rig = await setupRig(t);
  const target = join(rig.api.dir, 'outside.json');
  atomicWriteJson(target, makeAccountsSnapshot());
  symlinkSync(target, join(rig.colabDir, 'accounts.json'));

  const symRes = await rig.api.request('/v1/sessions/colab', { token: rig.token });
  assert.equal(symRes.body.data.state, 'unavailable');
  assert.equal(symRes.body.data.reason, 'symlink_rejected');

  // Corrupt JSON
  atomicWriteJson(join(rig.colabDir, 'accounts.json'), { schema: 'wrong.v1' });
  const badSchema = await rig.api.request('/v1/sessions/colab', { token: rig.token });
  assert.equal(badSchema.body.data.state, 'unavailable');
  assert.equal(badSchema.body.data.reason, 'invalid_schema');

  // Oversized file
  writeFileSync(join(rig.colabDir, 'accounts.json'), 'x'.repeat(MAX_ACCOUNTS_BYTES + 10));
  const bigRes = await rig.api.request('/v1/sessions/colab', { token: rig.token });
  assert.equal(bigRes.body.data.state, 'unavailable');
  assert.equal(bigRes.body.data.reason, 'file_too_large');
});

test('sessionColabView distinguishes session-linked pi-colab-llm vs account-wide vs stopped/archived', async () => {
  const clock = BASE_MS;
  const alive = new Set([4242]);
  const reader = createColabStatusReader({
    colabStateDir: null,
    colabLlmStateDir: null,
    isPidAlive: (pid) => alive.has(pid),
    now: () => clock,
  });
  assert.equal(await reader.forSession({ phase: 'running', observed: { provider: 'claude' } }), null);

  const activeSnap = {
    state: 'active',
    scope: 'account',
    sourceStatus: 'ok',
    activeCount: 5,
    concurrencyLimit: 10,
    updatedAt: iso(BASE_MS - 60_000),
    freshUntil: iso(BASE_MS + 29 * 60_000),
    llmRuntime: {
      state: 'active',
      reason: null,
      gpu: 'L4',
      account: 'ultra2',
      updatedAt: iso(BASE_MS - 120_000),
      freshUntil: iso(BASE_MS + 10 * 60_000),
    },
  };

  // Non-Colab session gets honest account-wide view.
  const accountView = sessionColabView({ phase: 'running', observed: { provider: 'antigravity' } }, activeSnap);
  assert.deepEqual(accountView, {
    state: 'active',
    scope: 'account',
    activeCount: 5,
    concurrencyLimit: 10,
    gpu: null,
    account: null,
    ultra1Active: null,
    ultra2Active: null,
    updatedAt: activeSnap.updatedAt,
    freshUntil: activeSnap.freshUntil,
  });

  // Open pi-colab-llm session gets session-linked view with GPU.
  const linkedView = sessionColabView({ phase: 'running', observed: { provider: 'pi-colab-llm' } }, activeSnap);
  assert.deepEqual(linkedView, {
    state: 'active',
    scope: 'session',
    activeCount: 1,
    concurrencyLimit: 10,
    gpu: 'L4',
    account: 'ultra2',
    updatedAt: activeSnap.llmRuntime.updatedAt,
    freshUntil: activeSnap.llmRuntime.freshUntil,
  });

  // Open pi-colab-llm session with stopped runtime reports idle (never lies).
  const stoppedSnap = { ...activeSnap, llmRuntime: { state: 'idle', reason: null, gpu: null, account: null, updatedAt: iso(BASE_MS - 5000), freshUntil: null } };
  const stoppedView = sessionColabView({ phase: 'running', observed: { provider: 'pi-colab-llm' } }, stoppedSnap);
  assert.equal(stoppedView.state, 'idle');
  assert.equal(stoppedView.scope, 'session');
  assert.equal(stoppedView.activeCount, 0);
  assert.equal(stoppedView.account, null);

  // Account-wide view exposes per-account active assignments when present.
  const withAccounts = sessionColabView({ phase: 'running', observed: { provider: 'antigravity' } }, {
    ...activeSnap,
    accounts: [
      { id: 'ultra1', activeAssignments: 2 },
      { id: 'ultra2', activeAssignments: 3 },
    ],
  });
  assert.equal(withAccounts.account, null);
  assert.equal(withAccounts.ultra1Active, 2);
  assert.equal(withAccounts.ultra2Active, 3);

  // Archived pi-colab-llm session never claims session-linked active.
  const archivedView = sessionColabView({ phase: 'closed', archivedAt: iso(BASE_MS - 1000), observed: { provider: 'pi-colab-llm' } }, activeSnap);
  assert.equal(archivedView.scope, 'account');
});

test('GET /v1/sessions/:id attaches lightweight colab field while GET /v1/sessions list stays clean and ETag-stable', async (t) => {
  const rig = await setupRig(t, { alivePids: new Set([7777]), withAdapter: true });
  atomicWriteJson(join(rig.colabDir, 'accounts.json'), makeAccountsSnapshot({ u1Active: 1, u2Active: 2 }));
  atomicWriteJson(join(rig.colabLlmDir, 'runtime-state.json'), makeLlmRuntimeSnapshot({ stopped: false, tunnelPid: 7777 }));

  const created = await rig.api.request('/v1/sessions', {
    method: 'POST',
    token: rig.token,
    key: 'idem-colab-detail-1',
    body: { requestId: 'req-colab-detail-1', prompt: 'Check colab badge' },
  });
  assert.equal(created.status, 201);
  const id = created.body.data.id;

  // Detail attaches honest account-wide colab state.
  const d1 = await rig.api.request(`/v1/sessions/${id}`, { token: rig.token });
  assert.equal(d1.status, 200);
  assert.equal(d1.body.data.colab?.state, 'active');
  assert.equal(d1.body.data.colab?.scope, 'account');
  assert.equal(d1.body.data.colab?.activeCount, 3);
  assert.equal(d1.body.data.colab?.concurrencyLimit, 10);

  // Steady-state detail poll returns 304 Not Modified.
  rig.advance(10_000);
  const d2 = await rig.api.request(`/v1/sessions/${id}`, {
    token: rig.token,
    headers: { 'if-none-match': d1.headers.get('etag') },
  });
  assert.equal(d2.status, 304);

  // Session list omits colab so list ETag does not churn on account-wide VM counts.
  const list = await rig.api.request('/v1/sessions', { token: rig.token });
  assert.equal(list.status, 200);
  assert.equal(list.body.data.items[0].colab, undefined);
});
