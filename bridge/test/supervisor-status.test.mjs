import assert from 'node:assert/strict';
import { symlinkSync, unlinkSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { test } from 'node:test';
import { startBridge } from './helpers.mjs';
import { activeReviewVersions } from '../src/supervisor-status.mjs';

const checked = Date.parse('2026-11-26T10:30:00Z');
const deadline = Date.parse('2026-11-26T10:35:00Z');
const secret = 'test-private-text';
const fixture = (status = 'ok') => ({
  schema: 'laa.supervisor-status.v1',
  checkedAt: '2026-11-26T10:30:00+00:00',
  nextCheckBy: '2026-11-26T10:35:00Z',
  status,
  tickDurationMs: 2840,
  inspectP95Ms: 620.5,
  vmPressureLevel: 1,
  counts: { runningAll: 6, stalled: 0, readyPending: -1, needsJudgement: secret, extra: secret },
  sla: { breaches: [secret] },
  cronLintWarnings: [{ jobId: secret }],
  actionsThisTick: [secret],
  reason: secret,
  lastJudgementModel: secret,
});

async function rig(t, now = () => checked) {
  const api = await startBridge({ now, supervisorFile: (dir) => join(dir, 'supervisor-status.json') });
  t.after(() => api.close());
  return { api, path: join(api.dir, 'supervisor-status.json') };
}

test('reviewer exposes audited improvement counts separately, never raw notes or malformed rollups', async (t) => {
  const { api } = await rig(t);
  const token = await api.token(['sessions:read']);
  const snapshot = { candidateCount: 7, pendingCount: 1, knowledgeCount: 3, promotedCount: 2,
    regressionPreventedCount: 1, latestRevision: 'a'.repeat(40), latestPromotedAt: new Date(checked).toISOString() };
  const read = async (extra) => {
    writeFileSync(join(api.dir, 'reviewer-status.json'), JSON.stringify({ schema: 'laa.reviewer-status.v1',
      gate: 'ready', open: 2, deferred: 1, checkedAt: new Date(checked).toISOString(),
      selfImprovement: { ...snapshot, note: secret, ...extra } }));
    return (await api.request('/v1/sessions/reviewer', { token })).body.data.selfImprovement;
  };
  assert.deepEqual(await read({}), snapshot);
  assert.equal(await read({ regressionPreventedCount: 7 }), null);
  assert.equal(await read({ latestRevision: secret }), null);
});

test('Reviewer reports actual work, not just an idle supervisor or a successful CLI exit', async (t) => {
  let now = checked;
  const { api, path } = await rig(t, () => now);
  const file = join(api.dir, 'reviewer-status.json');
  const url = '/v1/sessions/reviewer';
  const token = await api.token(['sessions:read']);
  const read = async () => (await api.request(url, { token })).body.data;
  assert.equal((await api.request(url)).status, 401);
  assert.equal((await api.request(url, { token: await api.token(['projects:read']) })).status, 403);
  writeFileSync(path, JSON.stringify(fixture()));
  assert.deepEqual(await read(), { state: 'unavailable', events: [] });
  const at = new Date(checked).toISOString();
  const data = { schema: 'laa.reviewer-status.v1', gate: 'ready', checkedAt: at, open: 2, deferred: 1,
    packet: secret, events: [{ kind: 'finished', at, count: 1, stdout: secret }, { kind: secret, at, count: 1 }] };
  const save = (patch) => writeFileSync(file, JSON.stringify({ ...data, ...patch }));
  save({});
  assert.deepEqual(await read(), { state: 'queued', checkedAt: at, open: 2, deferred: 1,
    events: [{ kind: 'finished', at, count: 1 }] });
  save({ events: undefined }); // First periodic scan precedes the first worker event.
  assert.deepEqual(await read(), { state: 'queued', checkedAt: at, open: 2, deferred: 1, events: [] });
  save({ open: 0, deferred: 0 });
  assert.equal((await read()).state, 'idle');
  save({ deferred: 2 });
  assert.equal((await read()).state, 'deferred');
  for (const gate of ['disabled', 'limited', 'unavailable']) {
    save({ gate });
    assert.equal((await read()).state, gate);
  }
  save({ workerUntil: new Date(deadline).toISOString(), batchSize: 1, lastArchivedAt: at, versions: { [secret]: at } });
  assert.equal((await activeReviewVersions(path, () => now)).get(secret), at);
  const running = await read();
  assert.equal(running.state, 'running');
  assert.equal(running.batchSize, 1);
  assert.equal(running.lastArchivedAt, at);
  assert.equal(JSON.stringify(running).includes(secret), false);
  now = deadline;
  assert.equal((await activeReviewVersions(path, () => now)).size, 0);
  assert.equal((await read()).state, 'stale');
  assert.equal((await read()).open, undefined);
  now += 20 * 60_000;
  save({});
  assert.equal((await read()).state, 'stale');
  for (const invalid of [{ checkedAt: secret }, { deferred: 3 }, { gate: secret }, { open: -1 }]) {
    save(invalid);
    assert.deepEqual(await read(), { state: 'unavailable', events: [] });
  }
  save({});
  unlinkSync(file);
  symlinkSync(path, file);
  assert.equal((await read()).state, 'unavailable');
});

test('status requires an authorized device and keeps public health unchanged', async (t) => {
  const { api, path } = await rig(t);
  writeFileSync(path, JSON.stringify(fixture()));
  const narrow = await api.token(['sessions:read']);
  assert.equal((await api.request('/v1/status')).status, 401);
  assert.equal((await api.request('/v1/status', { token: narrow })).status, 403);
  const health = await api.request('/v1/health');
  assert.equal(health.status, 200);
  assert.deepEqual(Object.keys(health.body.data).sort(), ['uptimeSeconds', 'version']);
});

test('status projects safe metrics, reports a writer stall, and becomes stale only after the deadline', async (t) => {
  let now = deadline;
  const { api, path } = await rig(t, () => now);
  const token = await api.token();
  writeFileSync(path, JSON.stringify(fixture()));
  const res = await api.request('/v1/status', { token });
  assert.equal(res.status, 200);
  assert.equal(res.headers.get('cache-control'), 'no-store');
  assert.deepEqual(res.body.data.supervisor, {
    status: 'ok', checkedAt: '2026-11-26T10:30:00.000Z', nextCheckBy: '2026-11-26T10:35:00.000Z',
    tickDurationMs: 2840, inspectP95Ms: 620.5, vmPressureLevel: 1,
    counts: { runningAll: 6, stalled: 0 }, slaBreachCount: 1, cronLintWarningCount: 1,
  });
  assert.equal(JSON.stringify(res.body).includes(secret), false);
  writeFileSync(path, JSON.stringify(fixture('stalled')));
  assert.equal((await api.request('/v1/status', { token })).body.data.supervisor.status, 'stalled');
  now++;
  assert.equal((await api.request('/v1/status', { token })).body.data.supervisor.status, 'stale');
});

test('status keeps degraded supervisor visible through its deadline with a safe reason', async (t) => {
  let now = deadline;
  const { api, path } = await rig(t, () => now);
  const token = await api.token();
  const reason = 'judgement_worker_error,swap_saturated';
  writeFileSync(path, JSON.stringify({ ...fixture('degraded'), reason }));
  const read = async () => {
    const res = await api.request('/v1/status', { token });
    assert.equal(res.status, 200);
    const { status, reason: safeReason } = res.body.data.supervisor;
    return { status, reason: safeReason };
  };
  assert.deepEqual(await read(), { status: 'degraded', reason });
  now++;
  assert.deepEqual(await read(), { status: 'stale', reason });
});

test('status omits invalid supervisor reason without hiding degraded status', async (t) => {
  const { api, path } = await rig(t);
  const token = await api.token();
  const read = async (reason) => {
    writeFileSync(path, JSON.stringify({ ...fixture('degraded'), reason }));
    const response = await api.request('/v1/status', { token });
    assert.equal(response.status, 200);
    assert.equal(response.body.data.supervisor.status, 'degraded');
    return response.body.data.supervisor.reason;
  };
  const reason = 'a'.repeat(200);
  assert.equal(await read(reason), reason);
  for (const value of [null, 1, reason + 'a', secret, 'UPPER', 'a,,b', 'a\n']) {
    assert.equal(await read(value), undefined);
  }
});

test('status rejects incomplete, invalid and reversed supervisor timestamps without failing the endpoint', async (t) => {
  const { api, path } = await rig(t);
  const token = await api.token();
  const { checkedAt, nextCheckBy, ...raw } = fixture();
  for (const timing of [{}, { checkedAt }, { nextCheckBy },
    { checkedAt, nextCheckBy: 'not-a-timestamp' },
    { checkedAt: '2026-02-30T10:30:00Z', nextCheckBy },
    { checkedAt, nextCheckBy: '2026-11-26T24:00:00Z' },
    { checkedAt, nextCheckBy: '2026-11-26T11:00:00+01:00' },
    { checkedAt: '2026-11-26T10:35:00.0009Z', nextCheckBy: '2026-11-26T11:35:00.0001+01:00' }]) {
    writeFileSync(path, JSON.stringify({ ...raw, ...timing }));
    const res = await api.request('/v1/status', { token });
    assert.equal(res.status, 200);
    assert.deepEqual(res.body.data.supervisor, { status: 'missing' }, JSON.stringify(timing));
  }
});

test('status bounds supervisor precision and checks the normalized UTC year', async (t) => {
  const { api, path } = await rig(t);
  const token = await api.token();
  const statusFor = async (timing) => {
    writeFileSync(path, JSON.stringify({ ...fixture(), ...timing }));
    const res = await api.request('/v1/status', { token });
    assert.equal(res.status, 200);
    return res.body.data.supervisor.status;
  };
  const invalid = {
    'overprecision in checkedAt': { checkedAt: '2026-11-26T10:30:00.1234567890Z' },
    'long fraction in nextCheckBy': { nextCheckBy: `2026-11-26T10:35:00.${'0'.repeat(16_384)}1Z` },
    'UTC underflow': { checkedAt: '0001-01-01T00:00:00+01:00' },
    'UTC overflow': { nextCheckBy: '9999-12-31T23:59:59-01:00' },
    'unrepresentable local year': { checkedAt: '0000-12-31T23:59:59-01:00' },
  };
  for (const [name, timing] of Object.entries(invalid)) assert.equal(await statusFor(timing), 'missing', name);
  assert.equal(await statusFor({ checkedAt: '2026-11-26T10:35:00.1234Z',
    nextCheckBy: '2026-11-26T11:35:00.123400000+01:00' }), 'ok');
  assert.equal(await statusFor({ checkedAt: '0001-01-01T00:00:00Z',
    nextCheckBy: '9999-12-31T23:59:59Z' }), 'ok');
});

test('status projects swapUsedPct, notStartedEligible, and staleInProgress from counts or top-level fields', async (t) => {
  const { api, path } = await rig(t);
  const token = await api.token();
  writeFileSync(path, JSON.stringify({
    ...fixture('ok'),
    swapUsedPct: 55.3,
    notStartedEligible: 7,
    staleAudit: { staleCount: 2, checkedInProgress: 40 },
    counts: { runningAll: 4, stalled: 0, memoryPending: 0 },
  }));
  const res = await api.request('/v1/status', { token });
  assert.equal(res.status, 200);
  assert.equal(res.body.data.supervisor.swapUsedPct, 55.3);
  assert.deepEqual(res.body.data.supervisor.counts, {
    runningAll: 4,
    stalled: 0,
    memoryPending: 0,
    notStartedEligible: 7,
    staleInProgress: 2,
  });
});

test('missing, malformed, oversized or symlinked status is not reported as healthy', async (t) => {
  const { api, path } = await rig(t);
  const token = await api.token();
  const assertMissing = async () => {
    const res = await api.request('/v1/status', { token });
    assert.equal(res.status, 200);
    assert.deepEqual(res.body.data.supervisor, { status: 'missing' });
  };
  await assertMissing();
  for (const content of ['{', JSON.stringify(fixture('future')), JSON.stringify({ ...fixture(), nextCheckBy: secret }),
    ' '.repeat(256 * 1024 + 1)]) {
    writeFileSync(path, content);
    await assertMissing();
  }
  unlinkSync(path);
  const target = join(api.dir, 'other.json');
  writeFileSync(target, JSON.stringify(fixture()));
  symlinkSync(target, path);
  await assertMissing();
});

test('reviewer exposes validated closure/retry breakdown without mislabeling unknown or leaking extra fields', async (t) => {
  const { api } = await rig(t);
  const path = join(api.dir, 'reviewer-status.json');
  const token = await api.token(['sessions:read']);
  const url = '/v1/sessions/reviewer';
  const at = new Date(checked).toISOString();
  const base = { schema: 'laa.reviewer-status.v1', gate: 'ready', checkedAt: at, open: 5, deferred: 3, events: [] };
  const save = (patch) => writeFileSync(path, JSON.stringify({ ...base, ...patch }));
  const read = async () => (await api.request(url, { token })).body.data;

  // Legacy v1 without breakdown: state preserved, fields absent (unknown, not retry).
  save({});
  let data = await read();
  assert.equal(data.state, 'queued');
  assert.equal(data.open, 5);
  assert.equal(data.deferred, 3);
  assert.equal('closurePending' in data, false);
  assert.equal('retryPending' in data, false);

  // Valid mixed breakdown.
  save({ closurePending: 2, retryPending: 1 });
  data = await read();
  assert.equal(data.state, 'queued');
  assert.equal(data.closurePending, 2);
  assert.equal(data.retryPending, 1);

  // Deferred state with known breakdown and zeros.
  save({ open: 3, deferred: 3, closurePending: 3, retryPending: 0 });
  data = await read();
  assert.equal(data.state, 'deferred');
  assert.equal(data.closurePending, 3);
  assert.equal(data.retryPending, 0);

  // Invalid values are omitted, state preserved, no secret leak.
  for (const invalid of [
    { closurePending: -1, retryPending: 1 },
    { closurePending: 1.5, retryPending: 1 },
    { closurePending: secret, retryPending: 1 },
    { closurePending: 4, retryPending: 0 },
    { closurePending: 2, retryPending: 2 },
    { closurePending: 2, retryPending: secret },
  ]) {
    save({ open: 5, deferred: 3, ...invalid });
    data = await read();
    assert.equal(data.state, 'queued');
    assert.equal(data.open, 5);
    assert.equal(data.deferred, 3);
    assert.equal(JSON.stringify(data).includes(secret), false);
  }
  save({ open: 5, deferred: 3, closurePending: 2, retryPending: 2 }); // sum 4 > 3 -> both omitted
  data = await read();
  assert.equal('closurePending' in data, false);
  assert.equal('retryPending' in data, false);
  save({ open: 5, deferred: 3, closurePending: 2, retryPending: secret }); // valid closure kept, invalid retry omitted
  data = await read();
  assert.equal(data.closurePending, 2);
  assert.equal('retryPending' in data, false);
  save({ open: 5, deferred: 3, closurePending: 4, retryPending: 1 }); // closure > deferred omitted, retry kept
  data = await read();
  assert.equal('closurePending' in data, false);
  assert.equal(data.retryPending, 1);

  // Extra fields never copied.
  save({ open: 5, deferred: 3, closurePending: 2, retryPending: 1, closureNote: secret, retryNote: secret });
  data = await read();
  assert.equal(JSON.stringify(data).includes(secret), false);

  // Gate limited exposes breakdown; disabled/unavailable omit open/deferred/breakdown.
  save({ gate: 'limited', open: 5, deferred: 3, closurePending: 2, retryPending: 1 });
  data = await read();
  assert.equal(data.state, 'limited');
  assert.equal(data.closurePending, 2);
  assert.equal(data.retryPending, 1);
  save({ gate: 'disabled', open: 5, deferred: 3, closurePending: 2, retryPending: 1 });
  data = await read();
  assert.equal(data.state, 'disabled');
  assert.equal('closurePending' in data, false);
  assert.equal('retryPending' in data, false);

  // Stale omits breakdown.
  save({ checkedAt: new Date(checked - 16 * 60_000).toISOString(), open: 5, deferred: 3, closurePending: 2, retryPending: 1 });
  data = await read();
  assert.equal(data.state, 'stale');
  assert.equal('closurePending' in data, false);
  assert.equal('retryPending' in data, false);
});

test('reviewer breakdown respects lease, ETag revalidation, and privacy', async (t) => {
  let now = checked;
  const { api } = await rig(t, () => now);
  const path = join(api.dir, 'reviewer-status.json');
  const token = await api.token(['sessions:read']);
  const url = '/v1/sessions/reviewer';
  const at = new Date(checked).toISOString();
  const base = { schema: 'laa.reviewer-status.v1', gate: 'ready', checkedAt: at, open: 4, deferred: 2,
    workerUntil: new Date(deadline).toISOString(), batchSize: 1, events: [] };
  writeFileSync(path, JSON.stringify({ ...base, closurePending: 1, retryPending: 1 }));
  const first = await api.request(url, { token });
  assert.equal(first.status, 200);
  assert.equal(first.body.data.state, 'running');
  assert.equal(first.body.data.closurePending, 1);
  assert.equal(first.body.data.retryPending, 1);
  const tag = first.headers.get('etag');
  const same = await api.request(url, { token, headers: { 'if-none-match': tag } });
  assert.equal(same.status, 304);
  writeFileSync(path, JSON.stringify({ ...base, closurePending: 2, retryPending: 0 }));
  const changed = await api.request(url, { token, headers: { 'if-none-match': tag } });
  assert.equal(changed.status, 200);
  assert.equal(changed.body.data.closurePending, 2);
  assert.equal(changed.body.data.retryPending, 0);
  assert.notEqual(changed.headers.get('etag'), tag);
  // Lease expiry -> stale, breakdown omitted.
  now = deadline;
  const stale = await api.request(url, { token });
  assert.equal(stale.body.data.state, 'stale');
  assert.equal('closurePending' in stale.body.data, false);
  assert.equal('retryPending' in stale.body.data, false);
});
