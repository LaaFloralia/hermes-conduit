// Small shared helpers for route modules: request bodies and per-area state
// files. Kept apart from `store.mjs` so a business area never has to touch the
// device/idempotency state to add its own data.

import { chmodSync, close, closeSync, fsync, fsyncSync, mkdirSync, open, openSync, readFileSync, renameSync, rmSync, statSync, writeSync } from 'node:fs';
import { dirname } from 'node:path';
import { badRequest } from '../errors.mjs';
import { assertTestStateDir } from '../lane/guard.mjs';

export function parseObjectBody(raw) {
  if (raw === undefined || raw.length === 0) return {};
  let parsed;
  try {
    parsed = JSON.parse(raw.toString('utf8'));
  } catch {
    throw badRequest('payload_invalid', 'request body is not valid JSON');
  }
  if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
    throw badRequest('payload_invalid', 'request body must be a JSON object');
  }
  return parsed;
}

export class StateFileError extends Error {
  constructor(code, message) {
    super(message);
    this.name = 'StateFileError';
    this.code = code;
  }
}

export const SKIP_WRITE = Symbol('skipWrite');

export function skipWrite(value) {
  return { [SKIP_WRITE]: true, value };
}

function statKey(st) {
  return `${st.mtimeMs}:${st.size}:${st.ino}`;
}

// Single-concurrency coalesced background fsync queue on the libuv worker pool.
// On macOS APFS, `fsyncSync` issues `fcntl(fd, F_FULLFSYNC)` (full NVMe controller
// cache barrier), which blocks the calling thread for 5–88 s under heavy VM swap.
// Running at most one background `fsync` worker at a time keeps 3 of Node's 4
// libuv threads free for async I/O while keeping the HTTP event loop unblocked.
const pendingAsyncFsyncFiles = new Set();
const pendingAsyncFsyncWaiters = [];
let asyncFsyncRunning = false;

function notifyAsyncFsyncIdle() {
  if (asyncFsyncRunning || pendingAsyncFsyncFiles.size > 0) return;
  for (const resolve of pendingAsyncFsyncWaiters.splice(0)) resolve();
}

function drainAsyncFsyncQueue() {
  if (asyncFsyncRunning || pendingAsyncFsyncFiles.size === 0) {
    notifyAsyncFsyncIdle();
    return;
  }
  const next = pendingAsyncFsyncFiles.values().next();
  if (next.done) {
    notifyAsyncFsyncIdle();
    return;
  }
  const target = next.value;
  pendingAsyncFsyncFiles.delete(target);
  asyncFsyncRunning = true;
  open(target, 'r', (openErr, fd) => {
    if (openErr) {
      asyncFsyncRunning = false;
      drainAsyncFsyncQueue();
      return;
    }
    fsync(fd, () => {
      close(fd, () => {
        asyncFsyncRunning = false;
        drainAsyncFsyncQueue();
      });
    });
  });
}

export function scheduleAsyncFsync(filePath) {
  pendingAsyncFsyncFiles.add(filePath);
  drainAsyncFsyncQueue();
}

export function flushAsyncFsyncQueue() {
  if (!asyncFsyncRunning && pendingAsyncFsyncFiles.size === 0) return Promise.resolve();
  return new Promise((resolve) => {
    pendingAsyncFsyncWaiters.push(resolve);
  });
}

// One JSON document per area, cached in memory by stat key (mtimeMs + size + ino)
// and replaced atomically with an exclusive lock on writes. Corrupt files are never
// reset silently: the caller surfaces 500 and the operator has to look, because a
// lost project or workspace record is an authorization-relevant loss of identity.
export function createJsonFile({
  file,
  schema = 1,
  initial = () => ({}),
  migrate = (doc) => doc,
  compact = false,
  cache: useCache = true,
  fsync: fsyncOption = undefined,
}) {
  const fsyncMode = fsyncOption === undefined
    ? (useCache === false ? 'sync' : 'async')
    : (fsyncOption === true ? 'sync' : (fsyncOption === false ? 'none' : fsyncOption));
  const dir = dirname(file);
  const lockFile = `${file}.lock`;
  assertTestStateDir(dir, process.env, [file, lockFile]);
  // In-process listeners for "this document was written", tagged with the
  // record the write belonged to. A long-poll waits on this instead of
  // re-reading the file on a timer. Only this process's writes are announced; a
  // write from another process is still seen on the next read.
  const listeners = new Set();
  let cache = null;

  function announce(tag) {
    for (const listener of [...listeners]) {
      try {
        listener(tag);
      } catch {
        // A listener must never fail the write it is watching.
      }
    }
  }

  function ensureDir() {
    mkdirSync(dir, { recursive: true, mode: 0o700 });
    try {
      chmodSync(dir, 0o700);
    } catch {
      // Pre-existing directory owned by the user may refuse chmod.
    }
  }

  function read({ clone = true } = {}) {
    let st;
    try {
      st = statSync(file);
    } catch (err) {
      if (err.code === 'ENOENT') {
        cache = null;
        return { schema, ...initial() };
      }
      throw new StateFileError('state_unreadable', `cannot read ${file}: ${err.code}`);
    }
    const key = statKey(st);
    if (!useCache || !cache || cache.key !== key) {
      let raw;
      try {
        raw = readFileSync(file, 'utf8');
      } catch (err) {
        if (err.code === 'ENOENT') {
          cache = null;
          return { schema, ...initial() };
        }
        throw new StateFileError('state_unreadable', `cannot read ${file}: ${err.code}`);
      }
      let parsed;
      try {
        parsed = JSON.parse(raw);
      } catch {
        throw new StateFileError('state_corrupt', `state file is not valid JSON: ${file}`);
      }
      if (parsed?.schema !== schema) parsed = migrate(parsed);
      if (!parsed || typeof parsed !== 'object' || parsed.schema !== schema) {
        throw new StateFileError('state_corrupt', `unsupported state schema in ${file}`);
      }
      if (useCache) cache = { key, doc: parsed };
      else return parsed;
    }
    return clone ? structuredClone(cache.doc) : cache.doc;
  }

  function readView() {
    return read({ clone: false });
  }

  function write(state, { owned = false } = {}) {
    ensureDir();
    const tmp = `${file}.${process.pid}.${Math.random().toString(16).slice(2)}.tmp`;
    const serialized = compact ? `${JSON.stringify(state)}\n` : `${JSON.stringify(state, null, 2)}\n`;
    const fd = openSync(tmp, 'wx', 0o600);
    try {
      writeSync(fd, serialized, 0, 'utf8');
      if (fsyncMode === 'sync') fsyncSync(fd);
    } finally {
      closeSync(fd);
    }
    renameSync(tmp, file);
    if (fsyncMode === 'async' && (process.env.NODE_TEST_CONTEXT === undefined || fsyncOption === 'async')) {
      scheduleAsyncFsync(file);
    }
    if (useCache) {
      try {
        const st = statSync(file);
        cache = { key: statKey(st), doc: owned ? state : structuredClone(state) };
      } catch {
        cache = null;
      }
    }
  }

  function withLock(fn) {
    ensureDir();
    const deadline = Date.now() + 2000;
    for (;;) {
      try {
        const fd = openSync(lockFile, 'wx', 0o600);
        try {
          return fn();
        } finally {
          closeSync(fd);
          rmSync(lockFile, { force: true });
        }
      } catch (err) {
        if (err.code !== 'EEXIST') throw err;
        try {
          if (Date.now() - statSync(lockFile).mtimeMs > 10_000) {
            rmSync(lockFile, { force: true });
            continue;
          }
        } catch {
          continue;
        }
        if (Date.now() > deadline) {
          throw new StateFileError('state_locked', `state lock is held: ${lockFile}`);
        }
        Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 5);
      }
    }
  }

  return {
    file,
    read,
    readView,
    // `tag` names the record the write belongs to (`null` when it can be any),
    // so a waiter for one record is not woken by another one's writes.
    mutate(fn, { tag = null } = {}) {
      return withLock(() => {
        const state = read({ clone: true });
        let shouldWrite = true;
        const raw = fn(state, { skipWrite() { shouldWrite = false; } });
        const hasSentinel = raw !== null && typeof raw === 'object' && Object.hasOwn(raw, SKIP_WRITE);
        if (hasSentinel) shouldWrite = false;
        const result = hasSentinel ? raw.value : raw;
        if (shouldWrite) {
          write(state, { owned: true });
          announce(tag);
          if (result !== null && typeof result === 'object') {
            try {
              return structuredClone(result);
            } catch {
              return result;
            }
          }
        }
        return result;
      });
    },
    // Listen for writes made through this instance. Returns the unsubscribe.
    subscribe(listener) {
      listeners.add(listener);
      return () => {
        listeners.delete(listener);
      };
    },
  };
}
