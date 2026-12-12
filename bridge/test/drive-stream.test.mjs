// Direct Drive playback: the grant route and the scope-limited Google token.
import assert from 'node:assert/strict';
import { after, before, describe, it } from 'node:test';
import { startBridge } from './helpers.mjs';
import { createGoogleConnection } from '../src/google/connection.mjs';
import { createGoogleDrive } from '../src/drive/google.mjs';

const READONLY = 'https://www.googleapis.com/auth/drive.readonly';

function item(id, mimeType, extra = {}) {
  return { id, name: `${id}.bin`, mimeType, kind: 'file', size: 4096, parents: [], downloadable: true, version: '42', ...extra };
}

function fakeDrive({ grantURL = null, withGrant = true } = {}) {
  const items = [
    item('file_video_1', 'video/mp4'),
    item('file_audio_1', 'audio/mpeg'),
    item('file_pdf_1', 'application/pdf'),
    item('file_locked_1', 'video/mp4', { downloadable: false }),
    item('file_nosize_1', 'video/mp4', { size: null }),
  ];
  const drive = {
    async list() { return { items, nextPageToken: null }; },
    async get(id) {
      const found = items.find(candidate => candidate.id === id);
      return found ? { item: found } : null;
    },
    async open() { return null; },
  };
  if (withGrant) {
    drive.streamGrant = async (id) => {
      const found = items.find(candidate => candidate.id === id);
      return { item: found ?? null, url: grantURL ?? `https://www.googleapis.com/drive/v3/files/${id}?alt=media&supportsAllDrives=true`,
        token: 'ya29.readonly-test', expiresAt: Date.now() + 59 * 60_000 };
    };
  }
  return drive;
}

async function pairDevice(bridge) {
  const { code } = await bridge.pair({});
  const response = await bridge.enroll(code);
  assert.equal(response.status, 201);
  return response.body.data.token;
}

describe('drive direct playback grant', () => {
  let bridge;
  let token;
  before(async () => {
    bridge = await startBridge({ drive: fakeDrive() });
    token = await pairDevice(bridge);
  });
  after(async () => bridge.close());

  it('returns the Google media URL and a short-lived token, never cached', async () => {
    const response = await fetch(`${bridge.base}/v1/drive/files/file_video_1/stream`, { headers: { authorization: `Bearer ${token}` } });
    assert.equal(response.status, 200);
    assert.equal(response.headers.get('cache-control'), 'no-store');
    const { data } = await response.json();
    assert.equal(data.url, 'https://www.googleapis.com/drive/v3/files/file_video_1?alt=media&supportsAllDrives=true');
    assert.equal(data.token, 'ya29.readonly-test');
    assert.ok(data.expiresIn > 3000 && data.expiresIn <= 3600);
    assert.equal(data.size, 4096);
    assert.equal(data.mimeType, 'video/mp4');
    assert.equal(data.version, '42');
  });

  it('grants audio too', async () => {
    const response = await fetch(`${bridge.base}/v1/drive/files/file_audio_1/stream`, { headers: { authorization: `Bearer ${token}` } });
    assert.equal(response.status, 200);
  });

  it('refuses files that are not audio or video', async () => {
    const response = await fetch(`${bridge.base}/v1/drive/files/file_pdf_1/stream`, { headers: { authorization: `Bearer ${token}` } });
    assert.equal(response.status, 409);
    assert.equal((await response.json()).error.code, 'stream_unsupported');
  });

  it('refuses files Drive does not let us download', async () => {
    const response = await fetch(`${bridge.base}/v1/drive/files/file_locked_1/stream`, { headers: { authorization: `Bearer ${token}` } });
    assert.equal(response.status, 403);
    assert.equal((await response.json()).error.code, 'download_forbidden');
  });

  it('refuses a file without a reported size', async () => {
    const response = await fetch(`${bridge.base}/v1/drive/files/file_nosize_1/stream`, { headers: { authorization: `Bearer ${token}` } });
    assert.equal(response.status, 409);
  });

  it('checks the pinned version', async () => {
    const response = await fetch(`${bridge.base}/v1/drive/files/file_video_1/stream`,
      { headers: { authorization: `Bearer ${token}`, 'x-laa-drive-version': '41' } });
    assert.equal(response.status, 409);
    assert.equal((await response.json()).error.code, 'version_changed');
  });

  it('requires a paired device', async () => {
    const response = await fetch(`${bridge.base}/v1/drive/files/file_video_1/stream`);
    assert.equal(response.status, 401);
  });
});

describe('drive direct playback grant failures', () => {
  it('answers 503 when the adapter cannot grant', async () => {
    const bridge = await startBridge({ drive: fakeDrive({ withGrant: false }) });
    try {
      const token = await pairDevice(bridge);
      const response = await fetch(`${bridge.base}/v1/drive/files/file_video_1/stream`, { headers: { authorization: `Bearer ${token}` } });
      assert.equal(response.status, 503);
      assert.equal((await response.json()).error.code, 'stream_unavailable');
    } finally { await bridge.close(); }
  });

  it('never hands out a token for a URL outside the Drive API', async () => {
    const bridge = await startBridge({ drive: fakeDrive({ grantURL: 'https://evil.example/drive/v3/files/file_video_1' }) });
    try {
      const token = await pairDevice(bridge);
      const response = await fetch(`${bridge.base}/v1/drive/files/file_video_1/stream`, { headers: { authorization: `Bearer ${token}` } });
      assert.equal(response.status, 503);
      const body = await response.json();
      assert.equal(body.error.code, 'stream_unavailable');
      assert.ok(!JSON.stringify(body).includes('ya29'));
    } finally { await bridge.close(); }
  });
});

describe('scope-limited Google token', () => {
  const env = { LAA_GOOGLE_CALENDAR_CLIENT_ID: 'id', LAA_GOOGLE_CALENDAR_CLIENT_SECRET: 'secret', LAA_GOOGLE_CALENDAR_REFRESH_TOKEN: 'refresh' };
  function connectionWith(scope, calls) {
    const fetchImpl = async (url, options) => {
      calls.push(new URLSearchParams(String(options.body)));
      return new Response(JSON.stringify({ access_token: `token-${calls.length}`, scope, expires_in: 3599 }), { status: 200 });
    };
    return createGoogleConnection({ env, fetchImpl, readCredential: async () => { throw new Error('unused'); } });
  }

  it('asks Google for exactly the requested scope and reuses the token', async () => {
    const calls = [];
    const connection = connectionWith(READONLY, calls);
    const first = await connection.scopedAccessToken(READONLY);
    const second = await connection.scopedAccessToken(READONLY);
    assert.equal(first.value, 'token-1');
    assert.equal(second.value, 'token-1');
    assert.equal(calls.length, 1);
    assert.equal(calls[0].get('scope'), READONLY);
    assert.equal(calls[0].get('grant_type'), 'refresh_token');
  });

  it('refuses a token wider than the requested scope', async () => {
    const calls = [];
    const connection = connectionWith(`${READONLY} https://www.googleapis.com/auth/calendar.events`, calls);
    await assert.rejects(connection.scopedAccessToken(READONLY), error => error.code === 'drive_scope_unavailable');
  });

  it('warmStreamTokens pre-caches both shared and drive.readonly tokens so streamGrant avoids cold OAuth', async () => {
    const oauthCalls = [];
    const fetchImpl = async (url, options) => {
      if (String(url).startsWith('https://oauth2.googleapis.com/token')) {
        const params = new URLSearchParams(String(options.body));
        oauthCalls.push(params.get('scope') ?? 'shared');
        const requestedScope = params.get('scope');
        return new Response(JSON.stringify({
          access_token: `tok-${oauthCalls.length}`,
          ...(requestedScope ? { scope: requestedScope } : {}),
          expires_in: 3599,
        }), { status: 200 });
      }
      return new Response(JSON.stringify({
        id: 'file_video_warm',
        name: 'clip.mp4',
        mimeType: 'video/mp4',
        size: '2048',
        version: '7',
        capabilities: { canDownload: true },
      }), { status: 200, headers: { 'content-type': 'application/json' } });
    };
    const connection = createGoogleConnection({ env, fetchImpl, readCredential: async () => { throw new Error('unused'); } });
    const drive = createGoogleDrive({ connection, ultraConnection: null });
    await drive.warmStreamTokens();
    assert.deepEqual(oauthCalls.sort(), [READONLY, 'shared']);
    const beforeGrant = oauthCalls.length;
    const grant = await drive.streamGrant('file_video_warm');
    assert.equal(oauthCalls.length, beforeGrant, 'streamGrant hits warm cached tokens without extra OAuth round-trips');
    assert.equal(grant.item.id, 'file_video_warm');
    assert.ok(grant.token.startsWith('tok-'));
  });

  it('streamGrant reuses warm drive.readonly token for metadata even when shared token is cold', async () => {
    const oauthCalls = [];
    const seenAuth = [];
    const fetchImpl = async (url, options) => {
      if (String(url).startsWith('https://oauth2.googleapis.com/token')) {
        const params = new URLSearchParams(String(options.body));
        const requestedScope = params.get('scope');
        oauthCalls.push(requestedScope ?? 'shared');
        return new Response(JSON.stringify({
          access_token: requestedScope ? 'tok-readonly-1' : 'tok-shared-should-not-happen',
          ...(requestedScope ? { scope: requestedScope } : {}),
          expires_in: 3599,
        }), { status: 200 });
      }
      seenAuth.push(options.headers?.authorization);
      return new Response(JSON.stringify({
        id: 'file_video_cold_shared',
        name: 'clip.mp4',
        mimeType: 'video/mp4',
        size: '4096',
        version: '3',
        capabilities: { canDownload: true },
      }), { status: 200, headers: { 'content-type': 'application/json' } });
    };
    const connection = createGoogleConnection({ env, fetchImpl, readCredential: async () => { throw new Error('unused'); } });
    // Warm ONLY the scoped readonly token (simulating cold/missing shared token).
    await connection.scopedAccessToken(READONLY);
    assert.deepEqual(oauthCalls, [READONLY]);
    const drive = createGoogleDrive({ connection, ultraConnection: null });
    const grant = await drive.streamGrant('file_video_cold_shared');
    assert.deepEqual(oauthCalls, [READONLY], 'streamGrant must never trigger a cold shared OAuth refresh');
    assert.deepEqual(seenAuth, ['Bearer tok-readonly-1']);
    assert.equal(grant.token, 'tok-readonly-1');
    assert.equal(grant.item.id, 'file_video_cold_shared');
  });

  it('streamGrant refreshes a revoked scoped token on 401 and hands out the new token', async () => {
    let scopedCount = 0;
    let metaAttempts = 0;
    const fetchImpl = async (url, options) => {
      if (String(url).startsWith('https://oauth2.googleapis.com/token')) {
        const params = new URLSearchParams(String(options.body));
        const requestedScope = params.get('scope');
        scopedCount += 1;
        return new Response(JSON.stringify({
          access_token: `tok-ro-${scopedCount}`,
          scope: requestedScope,
          expires_in: 3599,
        }), { status: 200 });
      }
      metaAttempts += 1;
      if (metaAttempts === 1) return new Response('unauthorized', { status: 401 });
      return new Response(JSON.stringify({
        id: 'file_video_retry',
        name: 'clip.mp4',
        mimeType: 'video/mp4',
        size: '4096',
        version: '5',
        capabilities: { canDownload: true },
      }), { status: 200, headers: { 'content-type': 'application/json' } });
    };
    const connection = createGoogleConnection({ env, fetchImpl, readCredential: async () => { throw new Error('unused'); } });
    const drive = createGoogleDrive({ connection, ultraConnection: null });
    const grant = await drive.streamGrant('file_video_retry');
    assert.equal(metaAttempts, 2);
    assert.equal(scopedCount, 2);
    assert.equal(grant.token, 'tok-ro-2');
  });

  it('deduplicates concurrent credential helper calls during parallel warmStreamTokens', async () => {
    let credReads = 0;
    const readCredential = async () => {
      credReads += 1;
      await new Promise((resolve) => setTimeout(resolve, 20));
      return { client_id: 'id', client_secret: 'secret', refresh_token: 'refresh' };
    };
    const fetchImpl = async (url, options) => {
      const params = new URLSearchParams(String(options.body));
      const requestedScope = params.get('scope');
      return new Response(JSON.stringify({
        access_token: requestedScope ? 'tok-ro' : 'tok-shared',
        ...(requestedScope ? { scope: requestedScope } : {}),
        expires_in: 3599,
      }), { status: 200 });
    };
    const connection = createGoogleConnection({ env: {}, fetchImpl, readCredential });
    const drive = createGoogleDrive({ connection, ultraConnection: null });
    await drive.warmStreamTokens();
    assert.equal(credReads, 1, 'concurrent shared + scoped warmup shares a single credential helper read');
  });
  it('streamGrant requests only minimal metadata fields from Google Drive', async () => {
    const requestedUrls = [];
    const fetchImpl = async (url, options) => {
      if (String(url).startsWith('https://oauth2.googleapis.com/token')) {
        const params = new URLSearchParams(String(options.body));
        const requestedScope = params.get('scope');
        return new Response(JSON.stringify({
          access_token: 'tok-ro-lean',
          ...(requestedScope ? { scope: requestedScope } : {}),
          expires_in: 3599,
        }), { status: 200 });
      }
      requestedUrls.push(new URL(String(url)));
      return new Response(JSON.stringify({
        id: 'file_video_lean',
        name: 'lean.mp4',
        mimeType: 'video/mp4',
        size: '8192',
        version: '9',
        capabilities: { canDownload: true },
      }), { status: 200, headers: { 'content-type': 'application/json' } });
    };
    const connection = createGoogleConnection({ env, fetchImpl, readCredential: async () => { throw new Error('unused'); } });
    const drive = createGoogleDrive({ connection, ultraConnection: null });
    const grant = await drive.streamGrant('file_video_lean');
    assert.equal(grant.item.id, 'file_video_lean');
    assert.equal(requestedUrls.length, 1);
    const fieldsParam = requestedUrls[0].searchParams.get('fields') ?? '';
    assert.ok(fieldsParam.includes('capabilities(canDownload)'), 'must request download permission');
    assert.ok(fieldsParam.includes('size') && fieldsParam.includes('version') && fieldsParam.includes('mimeType'));
    assert.ok(!fieldsParam.includes('thumbnailLink'), 'streamGrant must not request unused thumbnailLink');
    assert.ok(!fieldsParam.includes('owners'), 'streamGrant must not request unused owners');
  });
  it('streamGrant coalesces concurrent requests and isolates single-caller cancellation', async () => {
    let metaCalls = 0;
    const fetchImpl = async (url, options) => {
      if (String(url).startsWith('https://oauth2.googleapis.com/token')) {
        return new Response(JSON.stringify({ access_token: 'tok-coal', scope: 'https://www.googleapis.com/auth/drive.readonly', expires_in: 3599 }), { status: 200 });
      }
      metaCalls += 1;
      await new Promise((resolve, reject) => {
        const t = setTimeout(resolve, 40);
        options?.signal?.addEventListener('abort', () => { clearTimeout(t); reject(new Error('upstream-aborted')); }, { once: true });
      });
      return new Response(JSON.stringify({
        id: 'file_video_coal',
        name: 'coal.mp4',
        mimeType: 'video/mp4',
        size: '8192',
        version: '4',
        capabilities: { canDownload: true },
      }), { status: 200, headers: { 'content-type': 'application/json' } });
    };
    const connection = createGoogleConnection({ env, fetchImpl, readCredential: async () => { throw new Error('unused'); } });
    const drive = createGoogleDrive({ connection, ultraConnection: null });
    const ac1 = new AbortController();
    const ac2 = new AbortController();
    const p1 = drive.streamGrant('file_video_coal', { signal: ac1.signal });
    const p2 = drive.streamGrant('file_video_coal', { signal: ac2.signal });
    ac1.abort(new Error('caller-1-cancelled'));
    await assert.rejects(p1, /caller-1-cancelled/);
    const g2 = await p2;
    assert.equal(g2.item.id, 'file_video_coal');
    assert.equal(metaCalls, 1, 'concurrent streamGrant calls must coalesce into one metadata GET');
  });
  it('streamGrant handles upstream rejection, all-caller cancellation, and immediate retry without unhandled rejection', async () => {
    const unhandled = [];
    const onUnhandled = (reason) => unhandled.push(reason);
    process.on('unhandledRejection', onUnhandled);
    try {
      let attempt = 0;
      let upstreamAborts = 0;
      const fetchImpl = async (url, options) => {
        if (String(url).startsWith('https://oauth2.googleapis.com/token')) {
          return new Response(JSON.stringify({ access_token: 'tok-edge', scope: 'https://www.googleapis.com/auth/drive.readonly', expires_in: 3599 }), { status: 200 });
        }
        attempt += 1;
        if (attempt === 1) {
          return new Response(JSON.stringify({ error: { message: 'backend down' } }), { status: 503 });
        }
        if (attempt === 2) {
          await new Promise((_resolve, reject) => {
            const t = setTimeout(() => reject(new Error('unexpected-timeout')), 2000);
            options?.signal?.addEventListener('abort', () => {
              clearTimeout(t);
              upstreamAborts += 1;
              reject(Object.assign(new Error('Aborted'), { name: 'AbortError' }));
            }, { once: true });
          });
        }
        return new Response(JSON.stringify({
          id: 'file_video_edge',
          name: 'edge.mp4',
          mimeType: 'video/mp4',
          size: '4096',
          version: '2',
          capabilities: { canDownload: true },
        }), { status: 200, headers: { 'content-type': 'application/json' } });
      };
      const connection = createGoogleConnection({ env, fetchImpl, readCredential: async () => { throw new Error('unused'); } });
      const drive = createGoogleDrive({ connection, ultraConnection: null });

      // 1. Upstream rejection must reject callers cleanly with zero unhandled rejection.
      await assert.rejects(drive.streamGrant('file_video_edge'));

      // 2. All callers cancelling must evict entry before aborting so immediate retry succeeds cleanly.
      const acA = new AbortController();
      const acB = new AbortController();
      const pA = drive.streamGrant('file_video_edge', { signal: acA.signal });
      const pB = drive.streamGrant('file_video_edge', { signal: acB.signal });
      await new Promise((r) => setTimeout(r, 15));
      acA.abort(new Error('cancel-A'));
      acB.abort(new Error('cancel-B'));
      await assert.rejects(pA, /cancel-A/);
      await assert.rejects(pB, /cancel-B/);

      // 3. Immediate same-ID retry must start a fresh request, not join the aborted one.
      const g3 = await drive.streamGrant('file_video_edge');
      assert.equal(g3.item.id, 'file_video_edge');
      await new Promise((r) => setTimeout(r, 20));
      assert.equal(upstreamAborts, 1, 'upstream must abort when last waiter cancels');
      assert.equal(unhandled.length, 0, `unexpected unhandled rejections: ${unhandled}`);
    } finally {
      process.off('unhandledRejection', onUnhandled);
    }
  });
});

describe('drive direct playback grant when Google refuses the token', () => {
  it('answers 503, never 401, so the device keeps its pairing', async () => {
    const drive = fakeDrive();
    drive.streamGrant = async () => { throw Object.assign(new Error('expired'), { code: 'drive_auth_required' }); };
    const bridge = await startBridge({ drive });
    try {
      const token = await pairDevice(bridge);
      const response = await fetch(`${bridge.base}/v1/drive/files/file_video_1/stream`, { headers: { authorization: `Bearer ${token}` } });
      assert.equal(response.status, 503);
      assert.equal((await response.json()).error.code, 'stream_unavailable');
    } finally { await bridge.close(); }
  });
});
