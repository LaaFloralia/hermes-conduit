import assert from 'node:assert/strict';
import http from 'node:http';
import test from 'node:test';
import { gunzipSync } from 'node:zlib';

import { GZIP_MIN_BYTES, acceptsGzip } from '../src/http.mjs';
import { startBridge } from './helpers.mjs';

function rawRequest(baseUrl, path, headers = {}) {
  const url = new URL(path, baseUrl);
  return new Promise((resolve, reject) => {
    const req = http.request(
      {
        hostname: url.hostname,
        port: Number(url.port),
        path: `${url.pathname}${url.search}`,
        method: 'GET',
        headers,
      },
      (res) => {
        const chunks = [];
        res.on('data', (chunk) => chunks.push(chunk));
        res.on('end', () => {
          resolve({
            status: res.statusCode,
            headers: res.headers,
            raw: Buffer.concat(chunks),
          });
        });
      },
    );
    req.on('error', reject);
    req.end();
  });
}

test('GZIP_MIN_BYTES is 1024', () => {
  assert.equal(GZIP_MIN_BYTES, 1024);
});

test('acceptsGzip follows RFC 9110 q-values, whitespace, x-gzip and wildcard precedence', () => {
  const mk = (value) => ({ headers: value === undefined ? {} : { 'accept-encoding': value } });
  assert.equal(acceptsGzip(null), false);
  assert.equal(acceptsGzip(mk(undefined)), false);
  assert.equal(acceptsGzip(mk('')), false);
  assert.equal(acceptsGzip(mk('   ')), false);
  assert.equal(acceptsGzip(mk('br, deflate')), false);
  assert.equal(acceptsGzip(mk('gzip')), true);
  assert.equal(acceptsGzip(mk('GZIP')), true);
  assert.equal(acceptsGzip(mk('x-gzip')), true);
  assert.equal(acceptsGzip(mk('br, gzip')), true);
  assert.equal(acceptsGzip(mk('gzip ;q=0.5')), true);
  assert.equal(acceptsGzip(mk('gzip; q=1.000')), true);
  assert.equal(acceptsGzip(mk('gzip;q=0')), false);
  assert.equal(acceptsGzip(mk('x-gzip;q=0')), false);
  assert.equal(acceptsGzip(mk('*')), true);
  assert.equal(acceptsGzip(mk('*;q=0')), false);
  // Explicit gzip;q=0 MUST override wildcard *
  assert.equal(acceptsGzip(mk('gzip;q=0, *;q=1')), false);
  assert.equal(acceptsGzip(mk('*;q=1, x-gzip;q=0')), false);
  // Malformed q is ignored rather than treated as positive
  assert.equal(acceptsGzip(mk('gzip;q=abc')), false);
  assert.equal(acceptsGzip(mk('gzip;q=-1')), false);
  assert.equal(acceptsGzip(mk('gzip;q=2')), false);
});

test('Bridge HTTP compresses JSON >= 1 KiB with gzip, sets Vary on plain/gzip/304, and skips gzip on 304', async (t) => {
  const bigInstructions = 'Hortensia project specification block. '.repeat(60);
  const srv = await startBridge();
  t.after(() => srv.close());
  const bearer = await srv.token();

  const created = await srv.request('/v1/projects', {
    method: 'POST',
    token: bearer,
    key: 'gzip-vary-project-1',
    body: { name: 'Gzip Test', instructions: bigInstructions },
  });
  assert.equal(created.status, 201);
  const projectId = created.body.data.id;

  // 1. Small JSON (< 1 KiB) stays uncompressed even when gzip is accepted, with Vary: accept-encoding
  const small = await rawRequest(srv.base, '/v1/health', { 'accept-encoding': 'gzip' });
  assert.equal(small.status, 200);
  assert.equal(small.headers['content-encoding'], undefined);
  assert.match(String(small.headers.vary ?? ''), /accept-encoding/i);
  assert.equal(Number(small.headers['content-length']), small.raw.length);
  assert.ok(small.raw.length < GZIP_MIN_BYTES);
  const healthJson = JSON.parse(small.raw.toString('utf8'));
  assert.equal(typeof healthJson.data.version, 'string');
  assert.equal(typeof healthJson.requestId, 'string');

  // 2. Large JSON (>= 1 KiB) is gzip-compressed when accepted
  const compressed = await rawRequest(srv.base, `/v1/projects/${projectId}`, {
    authorization: `Bearer ${bearer}`,
    'accept-encoding': 'gzip, deflate',
  });
  assert.equal(compressed.status, 200);
  assert.equal(compressed.headers['content-encoding'], 'gzip');
  assert.match(String(compressed.headers.vary ?? ''), /accept-encoding/i);
  assert.equal(Number(compressed.headers['content-length']), compressed.raw.length);
  const etag = compressed.headers.etag;
  assert.ok(typeof etag === 'string' && etag.startsWith('W/"'), `expected weak etag, got ${etag}`);
  const inflated = gunzipSync(compressed.raw);
  assert.ok(inflated.length >= GZIP_MIN_BYTES);
  assert.ok(compressed.raw.length < inflated.length, 'gzip payload should shrink repetitive JSON');
  const parsed = JSON.parse(inflated.toString('utf8'));
  assert.equal(parsed.data.instructions, bigInstructions);

  // 3. Large JSON stays plain when gzip is rejected via gzip;q=0, *;q=1, still with Vary
  const plainRejected = await rawRequest(srv.base, `/v1/projects/${projectId}`, {
    authorization: `Bearer ${bearer}`,
    'accept-encoding': 'gzip;q=0, *;q=1',
  });
  assert.equal(plainRejected.status, 200);
  assert.equal(plainRejected.headers['content-encoding'], undefined);
  assert.match(String(plainRejected.headers.vary ?? ''), /accept-encoding/i);
  assert.equal(Number(plainRejected.headers['content-length']), plainRejected.raw.length);
  assert.equal(JSON.parse(plainRejected.raw.toString('utf8')).data.instructions, bigInstructions);

  // 4. Conditional If-None-Match with Accept-Encoding: gzip returns 304, empty body, no content-encoding, keeps Vary + ETag
  const notModified = await rawRequest(srv.base, `/v1/projects/${projectId}`, {
    authorization: `Bearer ${bearer}`,
    'accept-encoding': 'gzip',
    'if-none-match': etag,
  });
  assert.equal(notModified.status, 304);
  assert.equal(notModified.raw.length, 0);
  assert.equal(notModified.headers['content-encoding'], undefined);
  assert.equal(notModified.headers['content-length'], undefined);
  assert.equal(notModified.headers.etag, etag);
  assert.match(String(notModified.headers.vary ?? ''), /accept-encoding/i);
});
