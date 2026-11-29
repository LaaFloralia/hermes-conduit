// Contract tests for passive installed-build reporting (req_3cd6d6d09f28):
// POST /v1/devices/build, GET /v1/devices/build, GET /v1/me, and
// `laa-bridge devices [--json]` readback on Mac mini without iPhone Use.

import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { revokeDevice } from '../src/pairing.mjs';
import { startBridge } from './helpers.mjs';

const cliPath = fileURLToPath(new URL('../src/cli.mjs', import.meta.url));

function runDevicesCli(stateDir, args = ['devices', '--json']) {
  const result = spawnSync(process.execPath, [cliPath, ...args], {
    env: { ...process.env, LAA_BRIDGE_STATE_DIR: stateDir },
    encoding: 'utf8',
  });
  assert.equal(result.status, 0, `laa-bridge ${args.join(' ')} failed: ${result.stderr}`);
  return result.stdout;
}

test('POST /v1/devices/build records installed build, survives restart, and reads back via CLI', async (t) => {
  let clock = Date.parse('2026-11-29T15:00:00.000Z');
  const api = await startBridge({ now: () => clock });
  t.after(() => api.close());

  const paired = await api.pair({ name: 'iPhone 16 Pro Max' });
  const enrolled = await api.request('/v1/devices/enroll', {
    method: 'POST',
    body: { code: paired.code, name: 'iPhone 16 Pro Max', platform: 'ios' },
  });
  assert.equal(enrolled.status, 201);
  const { deviceId, token } = enrolled.body.data;

  // Before any report, installedBuild is null on both GET /v1/devices/build and GET /v1/me.
  const initial = await api.request('/v1/devices/build', { token });
  assert.equal(initial.status, 200);
  assert.deepEqual(initial.body.data, { deviceId, installedBuild: null });
  const initialMe = await api.request('/v1/me', { token });
  assert.equal(initialMe.body.data.installedBuild, null);

  // First passive report on launch.
  const first = await api.request('/v1/devices/build', {
    method: 'POST',
    token,
    body: {
      build: '2611292100',
      version: '0.1.15',
      bundleId: 'com.laa-inc.laa',
      platform: 'ios',
      osVersion: 'iOS 27.0',
      trigger: 'launch',
    },
  });
  assert.equal(first.status, 200);
  assert.equal(first.body.data.deviceId, deviceId);
  assert.deepEqual(first.body.data.installedBuild, {
    build: '2611292100',
    version: '0.1.15',
    bundleId: 'com.laa-inc.laa',
    platform: 'ios',
    osVersion: 'iOS 27.0',
    trigger: 'launch',
    firstSeenAt: '2026-11-29T15:00:00.000Z',
    reportedAt: '2026-11-29T15:00:00.000Z',
  });

  // Same build reported again on foreground keeps firstSeenAt and advances reportedAt.
  clock += 10 * 60 * 1000;
  const second = await api.request('/v1/devices/build', {
    method: 'POST',
    token,
    body: {
      build: '2611292100',
      version: '0.1.15',
      bundleId: 'com.laa-inc.laa',
      osVersion: 'iOS 27.0',
      trigger: 'foreground',
    },
  });
  assert.equal(second.status, 200);
  assert.equal(second.body.data.installedBuild.firstSeenAt, '2026-11-29T15:00:00.000Z');
  assert.equal(second.body.data.installedBuild.reportedAt, '2026-11-29T15:10:00.000Z');
  assert.equal(second.body.data.installedBuild.platform, 'ios');
  assert.equal(second.body.data.installedBuild.trigger, 'foreground');

  // Upgraded build resets firstSeenAt.
  clock += 30 * 60 * 1000;
  const upgraded = await api.request('/v1/devices/build', {
    method: 'POST',
    token,
    body: {
      build: '2611300015',
      version: '0.1.15',
      bundleId: 'com.laa-inc.laa',
      platform: 'ios',
      trigger: 'background',
    },
  });
  assert.equal(upgraded.status, 200);
  assert.equal(upgraded.body.data.installedBuild.build, '2611300015');
  assert.equal(upgraded.body.data.installedBuild.firstSeenAt, '2026-11-29T15:40:00.000Z');
  assert.equal(upgraded.body.data.installedBuild.reportedAt, '2026-11-29T15:40:00.000Z');

  // Survives a Bridge restart and is readable from GET /v1/devices/build, GET /v1/me, and CLI.
  await api.restart();
  const readBack = await api.request('/v1/devices/build', { token });
  assert.equal(readBack.status, 200);
  assert.equal(readBack.body.data.installedBuild.build, '2611300015');
  const meAfter = await api.request('/v1/me', { token });
  assert.equal(meAfter.body.data.installedBuild.build, '2611300015');

  const cliJson = JSON.parse(runDevicesCli(api.stateDir, ['devices', '--json']));
  assert.equal(cliJson.length, 1);
  assert.equal(cliJson[0].id, deviceId);
  assert.equal(cliJson[0].installedBuild.build, '2611300015');
  assert.equal(cliJson[0].installedBuild.version, '0.1.15');

  const cliText = runDevicesCli(api.stateDir, ['devices']);
  assert.match(cliText, /build\s+0\.1\.15 \(2611300015\)\s+platform=ios\s+reported 2026-11-29T15:40:00\.000Z/);
});

test('POST /v1/devices/build isolates devices, enforces auth/revocation, and rejects invalid payloads', async (t) => {
  const api = await startBridge();
  t.after(() => api.close());

  const phonePair = await api.pair({ name: 'iPhone' });
  const macPair = await api.pair({ name: 'MacBook' });
  const phone = (await api.request('/v1/devices/enroll', { method: 'POST', body: { code: phonePair.code, name: 'iPhone', platform: 'ios' } })).body.data;
  const mac = (await api.request('/v1/devices/enroll', { method: 'POST', body: { code: macPair.code, name: 'MacBook', platform: 'macos' } })).body.data;

  // Device A reporting never modifies Device B.
  assert.equal((await api.request('/v1/devices/build', { method: 'POST', token: phone.token, body: { build: '2611292100', platform: 'ios' } })).status, 200);
  assert.equal((await api.request('/v1/devices/build', { method: 'POST', token: mac.token, body: { build: '2611292144', platform: 'macos' } })).status, 200);
  assert.equal((await api.request('/v1/devices/build', { token: phone.token })).body.data.installedBuild.build, '2611292100');
  assert.equal((await api.request('/v1/devices/build', { token: mac.token })).body.data.installedBuild.build, '2611292144');

  // Unauthenticated and revoked tokens are rejected.
  assert.equal((await api.request('/v1/devices/build', { method: 'POST', body: { build: '2611292100' } })).status, 401);
  assert.equal((await api.request('/v1/devices/build')).status, 401);

  revokeDevice(api.store, { target: phone.deviceId, reason: 'test' });
  const revokedRes = await api.request('/v1/devices/build', { method: 'POST', token: phone.token, body: { build: '2611292100' } });
  assert.equal(revokedRes.status, 401);
  assert.equal(revokedRes.body.error.code, 'token_revoked');

  // Validation errors.
  for (const [body, expectedCode] of [
    [{}, 'build_invalid'],
    [{ build: '' }, 'build_invalid'],
    [{ build: '../etc' }, 'build_invalid'],
    [{ build: '2611292100', version: 'bad version!' }, 'version_invalid'],
    [{ build: '2611292100', bundleId: 'bad/bundle' }, 'bundle_id_invalid'],
    [{ build: '2611292100', platform: 'android' }, 'platform_invalid'],
    [{ build: '2611292100', osVersion: 'iOS\n27' }, 'os_version_invalid'],
    [{ build: '2611292100', trigger: 'exploit' }, 'trigger_invalid'],
  ]) {
    const res = await api.request('/v1/devices/build', { method: 'POST', token: mac.token, body });
    assert.deepEqual([res.status, res.body.error.code], [400, expectedCode]);
  }
});
