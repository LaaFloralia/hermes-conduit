// The Bridge must outlive a dying socket and must not outlive its own bugs.
// The kernel and process cases run in child processes: an uncaught error there
// ends the child, exactly as it ended the launchd service.

import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { EventEmitter } from 'node:events';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { installCrashGuard, teardownErrorKind, tolerateSocketTosErrors } from '../src/crash-guard.mjs';
import { LANE_HEADER } from '../src/lane/guard.mjs';
import { runGptLiveApiExchange } from '../src/routes/calls.mjs';
import { createGoogleConnection } from '../src/google/connection.mjs';
import { createGoogleDrive } from '../src/drive/google.mjs';
import { startBridge } from './helpers.mjs';

const src = new URL('../src/', import.meta.url);
const main = fileURLToPath(new URL('main.mjs', src));
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const systemError = (code, syscall) => Object.assign(new Error(`${syscall} ${code}`), { code, syscall });
const abortError = () => new DOMException('This operation was aborted', 'AbortError');

// Resolves with the exit code and both outputs of `node -e <code>`.
function runNode(code, { timeoutMs = 30_000 } = {}) {
  return new Promise((resolve, reject) => {
    const child = spawn(process.execPath, ['--input-type=module', '-e', code], { stdio: ['ignore', 'pipe', 'pipe'] });
    let stdout = '', stderr = '';
    const timer = setTimeout(() => child.kill('SIGKILL'), timeoutMs);
    child.stdout.on('data', (chunk) => { stdout += chunk; });
    child.stderr.on('data', (chunk) => { stderr += chunk; });
    child.on('error', reject);
    child.on('close', (exitCode, signal) => { clearTimeout(timer); resolve({ exitCode, signal, stdout, stderr }); });
  });
}

test('only a departed peer or caller counts as a teardown error', () => {
  assert.equal(teardownErrorKind(abortError()), 'aborted');
  assert.equal(teardownErrorKind(Object.assign(new Error('x'), { name: 'AbortError', code: 'ABORT_ERR' })), 'aborted');
  assert.equal(teardownErrorKind(systemError('EPIPE', 'write')), 'epipe');
  assert.equal(teardownErrorKind(systemError('ECONNRESET', 'read')), 'connection_reset');
  assert.equal(teardownErrorKind(systemError('EINVAL', 'setTypeOfService')), 'socket_tos');
  for (const error of [new TypeError('x is not a function'), systemError('EINVAL', 'open'), systemError('EADDRINUSE', 'listen'),
    systemError('ENOSPC', 'write'), systemError('EMFILE', 'open'), new RangeError('stack'), new DOMException('late', 'TimeoutError'),
    'EPIPE', null, undefined]) {
    assert.equal(teardownErrorKind(error), null, String(error));
  }
});

test('a refused type-of-service hint is dropped; a wrong argument still throws', () => {
  let failure = systemError('EINVAL', 'setTypeOfService');
  const seen = [];
  const proto = { setTypeOfService(tos) { seen.push(tos); if (failure) throw failure; return this; } };
  assert.equal(tolerateSocketTosErrors(proto), true);
  assert.equal(tolerateSocketTosErrors(proto), false, 'a second install does not wrap again');
  assert.equal(proto.setTypeOfService(0), proto);
  failure = Object.assign(new TypeError('tos'), { code: 'ERR_INVALID_ARG_TYPE' });
  assert.throws(() => proto.setTypeOfService('x'), { code: 'ERR_INVALID_ARG_TYPE' });
  assert.deepEqual(seen, [0, 'x']);
  assert.equal(tolerateSocketTosErrors({}), false, 'a Node without the call is left alone');
});

test('fetch rejects instead of ending the process when the peer resets before the request is written', async () => {
  // The peer resets while this event loop is still inside the connect event, so
  // macOS refuses setsockopt(IP_TOS) with EINVAL: the production crash.
  const result = await runNode(`
    import net from 'node:net';
    import { Worker } from 'node:worker_threads';
    import { tolerateSocketTosErrors } from ${JSON.stringify(new URL('crash-guard.mjs', src).href)};
    tolerateSocketTosErrors();
    const worker = new Worker(\`
      import net from 'node:net'; import { parentPort } from 'node:worker_threads';
      const server = net.createServer((c) => { c.on('error', () => {}); setTimeout(() => c.resetAndDestroy(), 3); });
      server.listen(0, '127.0.0.1', () => parentPort.postMessage(server.address().port));\`, { eval: true });
    const port = await new Promise((resolve) => worker.once('message', resolve));
    const connect = net.Socket.prototype.connect;
    net.Socket.prototype.connect = function (...args) {
      this.prependOnceListener('connect', () => { const end = Date.now() + 12; while (Date.now() < end); });
      return connect.apply(this, args);
    };
    let rejected = 0;
    for (let i = 0; i < 30; i += 1) await fetch('http://127.0.0.1:' + port + '/').catch(() => { rejected += 1; });
    console.log(rejected);
    process.exit(0);`);
  assert.equal(result.exitCode, 0, result.stderr);
  assert.equal(result.stdout.trim(), '30');
});

test('an engine connection that breaks mid-write fails its call and is replaced', async () => {
  // The client of Work engine release 503e39a3: readline repeats its input's
  // error, and nobody listens on the Interface. The throw also cancels the
  // socket's 'close', so the call ends by its own time limit.
  const result = await runNode(`
    import { createInterface } from 'node:readline';
    import { PassThrough } from 'node:stream';
    import { installCrashGuard } from ${JSON.stringify(new URL('crash-guard.mjs', src).href)};
    import { daemonAdapter } from ${JSON.stringify(new URL('sessions/daemon.mjs', src).href)};
    installCrashGuard();
    let connects = 0;
    const connect = async () => {
      const broken = (connects += 1) === 1;
      const conn = new PassThrough();
      createInterface({ input: conn });
      const client = { isConnected: true, close: async () => { client.isConnected = false; },
        fetchAgent: ({ agentId }) => broken ? new Promise((_, reject) => {
          setTimeout(() => reject(new Error('rpc_timeout')), 50);
          conn.destroy(Object.assign(new Error('write EPIPE'), { code: 'EPIPE', syscall: 'write', errno: -32 }));
        }) : Promise.resolve({ agent: { id: agentId } }) };
      return client;
    };
    const daemon = daemonAdapter({ connect });
    const first = await daemon.exists('a').catch((error) => error.status + ' ' + error.code);
    const second = await daemon.exists('a');
    console.log(JSON.stringify({ first, second, connects }));
    process.exit(0);`);
  assert.equal(result.exitCode, 0, result.stderr);
  assert.deepEqual(JSON.parse(result.stdout), { first: '503 paseo_unavailable', second: true, connects: 2 });
  const entry = JSON.parse(result.stderr.trim());
  assert.deepEqual([entry.event, entry.kind, entry.origin, entry.code, entry.syscall],
    ['socket_teardown_unhandled', 'epipe', 'uncaughtException', 'EPIPE', 'write']);
  assert.ok(entry.stack.length > 0 && entry.stack.every((line) => line.startsWith('at ')));
});

test('a genuine bug still ends the process with its stack', async () => {
  const install = `import { installCrashGuard } from ${JSON.stringify(new URL('crash-guard.mjs', src).href)}; installCrashGuard(); setInterval(() => {}, 1000);`;
  for (const [code, origin] of [
    ['setImmediate(() => { undefined.missing; });', 'uncaughtException'],
    ['void Promise.reject(new TypeError("undefined.missing"));', 'unhandledRejection'],
  ]) {
    const result = await runNode(`${install}\n${code}`);
    assert.equal(result.exitCode, 1, result.stderr);
    const [first, ...rest] = result.stderr.split('\n');
    assert.deepEqual(JSON.parse(first), { event: 'fatal', code: 'uncaught_exception', origin });
    assert.match(rest.join('\n'), /TypeError: .*missing[\s\S]*\n\s+at /);
  }
});

test('repeated teardown errors stay bounded in the log, and a lost log reader ends the process', () => {
  const target = new EventEmitter(), stdout = new EventEmitter();
  const lines = [], exits = [];
  let at = 1_000_000;
  const uninstall = installCrashGuard({ target, logStreams: [stdout], write: (line) => lines.push(JSON.parse(line)),
    exit: (code) => exits.push(code), now: () => at });
  for (let i = 0; i < 50; i += 1) target.emit('uncaughtException', systemError('ECONNRESET', 'read'), 'uncaughtException');
  assert.equal(lines.length, 20);
  at += 60_000;
  target.emit('uncaughtException', systemError('ECONNRESET', 'read'), 'uncaughtException');
  assert.equal(lines.at(-1).suppressed, 30);
  assert.deepEqual(exits, []);
  stdout.emit('error', systemError('EPIPE', 'write'));
  assert.deepEqual(exits, [1]);
  uninstall();
  assert.equal(target.listenerCount('uncaughtException') + stdout.listenerCount('error'), 0);
});

test('the running Bridge installs the guard: it survives an aborted stream and dies of a bug', async (t) => {
  const root = mkdtempSync(join(tmpdir(), 'laa-lane-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  for (const child of ['home', 'tmp', 'brain', 'sink']) mkdirSync(join(root, child), { mode: 0o700 });
  // Signals stand in for the two kinds of error; the Bridge itself is unmodified.
  const hook = join(root, 'hook.mjs');
  writeFileSync(hook, `import { Readable } from 'node:stream';
    process.on('SIGUSR2', () => new Readable({ read() {} }).destroy(new DOMException('This operation was aborted', 'AbortError')));
    process.on('SIGHUP', () => { throw new TypeError('a real bug'); });`);
  const env = { HOME: join(root, 'home'), TMPDIR: join(root, 'tmp'), PATH: `${dirname(process.execPath)}:/usr/bin:/bin`,
    LAA_LANE_ID: 'lane-guard', LAA_LANE_ROOT: root, LAA_BRIDGE_STATE_DIR: join(root, 'state'), LAA_BRIDGE_PORT: '0',
    LAA_BRIDGE_BRAIN_ROOT: join(root, 'brain') };
  const proc = spawn(process.execPath, ['--import', hook, main, 'serve'], { env, stdio: ['ignore', 'pipe', 'pipe'] });
  const closed = new Promise((resolve) => proc.once('close', resolve));
  t.after(async () => { proc.kill('SIGKILL'); await closed; });
  let stdout = '', stderr = '';
  proc.stdout.on('data', (chunk) => { stdout += chunk; });
  proc.stderr.on('data', (chunk) => { stderr += chunk; });
  const until = async (probe, what) => {
    for (let i = 0; i < 600; i += 1) {
      const value = probe();
      if (value) return value;
      assert.equal(proc.exitCode, null, `${what}: ${stderr}`);
      await sleep(50);
    }
    return assert.fail(`${what}: ${stderr}`);
  };
  const port = await until(() => /"event":"listening".*?"port":(\d+)/.exec(stdout)?.[1], 'the lane Bridge never listened');
  proc.kill('SIGUSR2');
  await until(() => stderr.includes('"kind":"aborted"'), 'the aborted stream was not reported');
  const health = await fetch(`http://127.0.0.1:${port}/v1/health`, { headers: { [LANE_HEADER]: 'lane-guard' } });
  assert.equal(health.status, 200);
  proc.kill('SIGHUP');
  assert.equal(await closed, 1);
  assert.match(stderr, /TypeError: a real bug/);
});

test('a GPT Live helper that exits without reading its input is a failed exchange, not a broken pipe', async () => {
  const result = await runGptLiveApiExchange({ sdp: 'v=0\r\n'.repeat(200_000), session: {} }, { opRunBatch: '/usr/bin/true', template: 'unused' });
  assert.deepEqual([result.ok, result.code], [false, 'exchange_failed']);
  await sleep(50);
});

test('the real Drive adapter survives a client that leaves during a download, a range read or an export', async (t) => {
  // Google is a local server that sends the head and a first chunk, then stalls.
  const waiting = [];
  const item = (id, extra) => ({ id, name: `${id}.bin`, mimeType: 'video/mp4', size: '4194304', version: '7', capabilities: { canDownload: true }, ...extra });
  const google = createServer((req, res) => {
    const url = new URL(req.url, 'http://google.test');
    if (url.pathname === '/token') return void res.end(JSON.stringify({ access_token: 'tok', expires_in: 3599 }));
    const id = /\/files\/([^/]+)/.exec(url.pathname)?.[1];
    if (url.searchParams.get('alt') === 'media' || url.pathname.endsWith('/export')) {
      res.writeHead(req.headers.range ? 206 : 200, { 'content-type': 'application/pdf' });
      res.write('%PDF-'.padEnd(1024, '0'));
      waiting.push(res);
      return undefined;
    }
    return void res.end(JSON.stringify(item(id, id === 'doc_1' ? { mimeType: 'application/vnd.google-apps.document', size: undefined } : {})));
  });
  await new Promise((resolve) => google.listen(0, '127.0.0.1', resolve));
  t.after(() => { google.closeAllConnections(); google.close(); });
  const base = `http://127.0.0.1:${google.address().port}`;
  const connection = createGoogleConnection({
    env: { LAA_GOOGLE_CALENDAR_CLIENT_ID: 'id', LAA_GOOGLE_CALENDAR_CLIENT_SECRET: 'secret', LAA_GOOGLE_CALENDAR_REFRESH_TOKEN: 'refresh' },
    readCredential: async () => { throw new Error('unused'); },
    fetchImpl: (url, options) => {
      const to = new URL(url);
      return fetch(to.hostname === 'oauth2.googleapis.com' ? `${base}/token` : `${base}${to.pathname}${to.search}`, options);
    },
  });
  const bridge = await startBridge({ drive: createGoogleDrive({ connection, ultraConnection: null }) });
  t.after(() => bridge.close());
  const token = await bridge.token();
  for (const [path, headers] of [
    ['video_1/content', {}], ['video_1/content', { range: 'bytes=0-262143' }], ['doc_1/export?mimeType=application%2Fpdf', {}],
  ]) {
    // At once (often before the stream exists), and once Google's bytes flow.
    for (const delayMs of [0, 5, 60]) {
      const served = waiting.length;
      const leave = new AbortController();
      const pending = fetch(`${bridge.base}/v1/drive/files/${path}`, { headers: { authorization: `Bearer ${token}`, ...headers }, signal: leave.signal })
        .then((response) => response.arrayBuffer()).catch((error) => error);
      if (delayMs === 60) for (let i = 0; i < 200 && waiting.length === served; i += 1) await sleep(10);
      await sleep(delayMs);
      leave.abort();
      assert.equal((await pending).name, 'AbortError', `${path} after ${delayMs} ms`);
    }
  }
  await sleep(50);
  assert.ok(waiting.length >= 3, 'Google was reached for each kind of read');
  // An unhandled 'error' would have ended this process.
  assert.equal((await bridge.request('/v1/health')).status, 200);
});
