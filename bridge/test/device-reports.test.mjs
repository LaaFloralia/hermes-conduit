import test from 'node:test';
import assert from 'node:assert/strict';
import { readdirSync, readFileSync, statSync } from 'node:fs';
import { join } from 'node:path';
import { startBridge } from './helpers.mjs';

const crash = (n) => ({ timeStampBegin: '2026-11-15 07:59:00', crashDiagnostics: [{ callStackTree: { n }, diagnosticMetaData: { exceptionType: 1 } }] });
const report = (n, extra = {}) => ({ kind: 'diagnostics', name: `diagnostics-1-2-${n}.json`, appVersion: '1.0 (2611150800)', payload: crash(n), ...extra });

test('device reports: a diagnostic is kept once per device, 0600, newest kept', async (t) => {
  const api = await startBridge();
  t.after(() => api.close());
  const token = await api.token(['sessions:read', 'sessions:write']);

  const first = await api.request('/v1/device-reports', { method: 'POST', token, body: report(1) });
  assert.equal(first.status, 201);
  assert.equal(first.body.data.stored, true);
  const again = await api.request('/v1/device-reports', { method: 'POST', token, body: report(1) });
  assert.deepEqual([again.status, again.body.data.stored, again.body.data.id], [200, false, first.body.data.id]);

  const root = join(api.stateDir, 'device-reports');
  const [deviceDir] = readdirSync(root);
  assert.match(deviceDir, /^dev_[0-9a-f]+$/);
  const files = readdirSync(join(root, deviceDir));
  assert.deepEqual(files, [`${first.body.data.id}.json`]);
  const file = join(root, deviceDir, files[0]);
  assert.equal(statSync(file).mode & 0o777, 0o600);
  const saved = JSON.parse(readFileSync(file, 'utf8'));
  assert.equal(saved.deviceId, deviceDir);
  assert.equal(saved.appVersion, '1.0 (2611150800)');
  assert.deepEqual(saved.payload, crash(1));
  assert.equal(saved.kind, 'diagnostics');
  const metrics = await api.request('/v1/device-reports', { method: 'POST', token, body: report(9, { kind: 'metrics', name: 'metrics-1-2-9.json' }) });
  assert.equal(metrics.status, 201);
});

test('device reports: bad bodies, scope and authentication', async (t) => {
  const api = await startBridge();
  t.after(() => api.close());
  const token = await api.token(['sessions:read', 'sessions:write']);
  const readOnly = await api.token(['sessions:read']);
  for (const [body, code] of [
    [report(2, { kind: 'logs' }), 'kind_invalid'],
    [report(2, { name: '../x.json' }), 'name_invalid'],
    [report(2, { appVersion: 'a/b' }), 'app_version_invalid'],
    [report(2, { payload: [1] }), 'payload_invalid'],
  ]) {
    const response = await api.request('/v1/device-reports', { method: 'POST', token, body });
    assert.deepEqual([response.status, response.body.error.code], [400, code]);
  }
  assert.equal((await api.request('/v1/device-reports', { method: 'POST', token: readOnly, body: report(3) })).status, 403);
  assert.equal((await api.request('/v1/device-reports', { method: 'POST', body: report(3) })).status, 401);
});

test('device reports: separate retention buckets keep diagnostics and MetricKit metrics under >60 mixed telemetry uploads and retries', async (t) => {
  let clock = Date.parse('2026-12-16T00:00:00Z');
  const api = await startBridge({ now: () => clock });
  t.after(() => api.close());
  const token = await api.token(['sessions:read', 'sessions:write']);

  const diagIds = [];
  for (let i = 0; i < 10; i += 1) {
    clock += 1000;
    const res = await api.request('/v1/device-reports', {
      method: 'POST', token,
      body: { kind: 'diagnostics', name: `diagnostics-1-2-${i}.json`, appVersion: '0.1.15 (2612160000)', payload: { diag: i } },
    });
    assert.equal(res.status, 201);
    diagIds.push(res.body.data.id);
  }
  const metricIds = [];
  for (let i = 0; i < 10; i += 1) {
    clock += 1000;
    const res = await api.request('/v1/device-reports', {
      method: 'POST', token,
      body: { kind: 'metrics', name: `metrics-1-2-${i}.json`, appVersion: '0.1.15 (2612160000)', payload: { mk: i } },
    });
    assert.equal(res.status, 201);
    metricIds.push(res.body.data.id);
  }
  const telemetryIds = [];
  for (let i = 0; i < 75; i += 1) {
    clock += 1000;
    const name = i % 2 === 0 ? 'metrics-ws-ring-v1.json' : 'metrics-chat-turn-v1.json';
    const body = { kind: 'metrics', name, appVersion: '0.1.15 (2612160000)', payload: { seq: i, kind: name } };
    const res = await api.request('/v1/device-reports', { method: 'POST', token, body });
    assert.equal(res.status, 201);
    telemetryIds.push(res.body.data.id);
    if (i < 5) {
      const retry = await api.request('/v1/device-reports', { method: 'POST', token, body });
      assert.deepEqual([retry.status, retry.body.data.stored], [200, false]);
    }
  }

  const root = join(api.stateDir, 'device-reports');
  const [deviceDir] = readdirSync(root);
  const keptFiles = new Set(readdirSync(join(root, deviceDir)));
  assert.equal(keptFiles.size, 80, '10 diagnostics + 10 MetricKit metrics + 60 telemetry cap');
  for (const id of diagIds) assert.ok(keptFiles.has(`${id}.json`), `diagnostic ${id} must not be evicted by telemetry`);
  for (const id of metricIds) assert.ok(keptFiles.has(`${id}.json`), `MetricKit metric ${id} must not be evicted by telemetry`);
  // Retry of oldest surviving diagnostic still deduplicates cleanly.
  const diagRetry = await api.request('/v1/device-reports', {
    method: 'POST', token,
    body: { kind: 'diagnostics', name: 'diagnostics-1-2-0.json', appVersion: '0.1.15 (2612160000)', payload: { diag: 0 } },
  });
  assert.deepEqual([diagRetry.status, diagRetry.body.data.stored], [200, false]);
});
