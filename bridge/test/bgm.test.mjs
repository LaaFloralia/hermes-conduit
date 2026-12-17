import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { mkdirSync, mkdtempSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { startBridge } from './helpers.mjs';

function makeAudioBytes(label, length = 1024) {
  const buf = Buffer.alloc(length);
  for (let i = 0; i < length; i++) {
    buf[i] = (label.charCodeAt(i % label.length) + i) & 0xff;
  }
  return buf;
}

function sha256Hex(buf) {
  return createHash('sha256').update(buf).digest('hex');
}

test('work BGM: manifest read, conditional 304, full download, byte Range 206, 416, and path traversal safety', async (t) => {
  const bgmDir = mkdtempSync(join(tmpdir(), 'laa-bgm-test-'));
  const outsideDir = mkdtempSync(join(tmpdir(), 'laa-bgm-outside-'));
  t.after(() => {
    rmSync(bgmDir, { recursive: true, force: true });
    rmSync(outsideDir, { recursive: true, force: true });
  });

  const audio1 = makeAudioBytes('warm-cadence', 2048);
  const sha1 = sha256Hex(audio1);
  writeFileSync(join(bgmDir, 'laa-work-01.m4a'), audio1);

  const outsideSecret = Buffer.from('secret-outside-audio');
  writeFileSync(join(outsideDir, 'escape.m4a'), outsideSecret);
  symlinkSync(join(outsideDir, 'escape.m4a'), join(bgmDir, 'symlink-escape.m4a'));

  const manifest = {
    schema: 'laa.hortensia.work-bgm-manifest.v1',
    generatedAtUtc: '2026-12-17T00:29:13Z',
    tracks: [
      {
        id: 'laa-work-01-warm-cadence',
        title: 'Warm Cadence',
        titleJa: '朝の歩調',
        category: 'work-bgm',
        style: 'dopamine-focus',
        bpm: 120,
        key: 'D Dorian',
        mood: 'Sunlit morning propulsion',
        useCase: 'Morning startup',
        loopRecommended: true,
        recommendedPlaybackGainDb: -2.0,
        loopSeamType: 'seamless_groove_loop',
        files: { m4a: 'laa-work-01.m4a' },
        metrics: { durationSec: 128.0, sha256M4a: sha1 },
      },
      {
        id: 'escape-traversal',
        title: 'Bad Traversal',
        category: 'work-bgm',
        files: { m4a: '../outside/escape.m4a' },
      },
      {
        id: 'escape-symlink',
        title: 'Bad Symlink',
        category: 'work-bgm',
        files: { m4a: 'symlink-escape.m4a' },
      },
      {
        id: 'video-track-ignored',
        title: 'Video Only',
        category: 'video-bgm',
        files: { m4a: 'laa-work-01.m4a' },
      },
    ],
  };
  writeFileSync(join(bgmDir, 'bgm-manifest.json'), JSON.stringify(manifest));

  const api = await startBridge({ bgm: { bgmDir } });
  t.after(() => api.close());
  const token = await api.token(['sessions:read']);

  // Manifest filters out traversal, symlink escapes, and non-work-bgm entries.
  const res = await api.request('/v1/bgm/manifest', { token });
  assert.equal(res.status, 200);
  assert.equal(res.body.data.schema, 'laa.hortensia.work-bgm-manifest.v1');
  assert.equal(res.body.data.tracks.length, 1);
  const track = res.body.data.tracks[0];
  assert.equal(track.id, 'laa-work-01-warm-cadence');
  assert.equal(track.title, 'Warm Cadence');
  assert.equal(track.titleJa, '朝の歩調');
  assert.equal(track.bpm, 120);
  assert.equal(track.recommendedPlaybackGainDb, -2.0);
  assert.equal(track.loopSeamType, 'seamless_groove_loop');
  assert.equal(track.contentType, 'audio/mp4');
  assert.equal(track.sizeBytes, audio1.length);
  assert.equal(track.sha256, sha1);
  assert.equal(track.streamPath, '/v1/bgm/tracks/laa-work-01-warm-cadence');
  const manifestEtag = res.headers.get('etag');
  assert.ok(manifestEtag);

  // Conditional 304 on manifest
  const unchanged = await fetch(`${api.base}/v1/bgm/manifest`, {
    headers: { authorization: `Bearer ${token}`, 'if-none-match': manifestEtag },
  });
  assert.equal(unchanged.status, 304);

  // Full audio track download
  const full = await fetch(`${api.base}/v1/bgm/tracks/laa-work-01-warm-cadence`, {
    headers: { authorization: `Bearer ${token}` },
  });
  assert.equal(full.status, 200);
  assert.equal(full.headers.get('content-type'), 'audio/mp4');
  assert.equal(full.headers.get('accept-ranges'), 'bytes');
  assert.equal(full.headers.get('content-length'), String(audio1.length));
  const fullBytes = Buffer.from(await full.arrayBuffer());
  assert.deepEqual(fullBytes, audio1);
  const trackEtag = full.headers.get('etag');
  assert.ok(trackEtag);

  // Conditional 304 on track
  const track304 = await fetch(`${api.base}/v1/bgm/tracks/laa-work-01-warm-cadence`, {
    headers: { authorization: `Bearer ${token}`, 'if-none-match': trackEtag },
  });
  assert.equal(track304.status, 304);

  // Byte Range 206
  const partial = await fetch(`${api.base}/v1/bgm/tracks/laa-work-01-warm-cadence`, {
    headers: { authorization: `Bearer ${token}`, range: 'bytes=100-199' },
  });
  assert.equal(partial.status, 206);
  assert.equal(partial.headers.get('content-range'), `bytes 100-199/${audio1.length}`);
  assert.equal(partial.headers.get('content-length'), '100');
  const partialBytes = Buffer.from(await partial.arrayBuffer());
  assert.deepEqual(partialBytes, audio1.subarray(100, 200));

  // Unsatisfiable Range 416
  const badRange = await fetch(`${api.base}/v1/bgm/tracks/laa-work-01-warm-cadence`, {
    headers: { authorization: `Bearer ${token}`, range: 'bytes=9999-10000' },
  });
  assert.equal(badRange.status, 416);

  // Blocked traversal/symlink/unknown tracks return 404 or 400
  const missing = await api.request('/v1/bgm/tracks/escape-symlink', { token });
  assert.equal(missing.status, 404);
  const badId = await api.request('/v1/bgm/tracks/..%2Fsecret', { token });
  assert.equal(badId.status, 400);
});

test('work BGM: missing manifest returns empty tracks cleanly and enforces auth/scope', async (t) => {
  const emptyDir = mkdtempSync(join(tmpdir(), 'laa-bgm-empty-'));
  t.after(() => rmSync(emptyDir, { recursive: true, force: true }));

  const api = await startBridge({ bgm: { bgmDir: emptyDir, fallbackDirs: [] } });
  t.after(() => api.close());

  const unauth = await api.request('/v1/bgm/manifest');
  assert.equal(unauth.status, 401);

  const wrongScope = await api.token(['tasks:read']);
  const forbidden = await api.request('/v1/bgm/manifest', { token: wrongScope });
  assert.equal(forbidden.status, 403);

  const token = await api.token(['sessions:read']);
  const res = await api.request('/v1/bgm/manifest', { token });
  assert.equal(res.status, 200);
  assert.deepEqual(res.body.data.tracks, []);
});
