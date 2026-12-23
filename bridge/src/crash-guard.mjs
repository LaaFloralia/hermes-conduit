// Keeps one dying socket from ending the whole Bridge.
//
// Two layers:
//  1. tolerateSocketTosErrors: removes a known Node 24 crash at its source.
//  2. installCrashGuard: the last resort for socket teardown errors that reach
//     the process unheard. Everything else still ends the process as before, so
//     launchd restarts it and the stack stays in the error log.

import { Socket } from 'node:net';
import { inspect } from 'node:util';

const TOS_SYSCALL = 'setTypeOfService';

// Node 24's bundled undici sets the IP type of service on every request, from
// inside the socket's own 'connect'/'secureConnect' event. When the peer has
// already reset the connection, macOS answers EINVAL and Node throws it where no
// fetch() caller can catch it. The value is only a routing hint (Node itself
// ignores the failure on Windows), so the write goes on: a dead socket then
// fails as an ordinary fetch rejection. Argument errors still throw.
export function tolerateSocketTosErrors(proto = Socket.prototype) {
  const original = proto.setTypeOfService;
  if (typeof original !== 'function' || original.laaTolerant) return false;
  function setTypeOfService(tos) {
    try {
      return original.call(this, tos);
    } catch (error) {
      if (error?.syscall !== TOS_SYSCALL) throw error;
      return this;
    }
  }
  setTypeOfService.laaTolerant = true;
  proto.setTypeOfService = setTypeOfService;
  return true;
}

// The complete list of errors the process survives. Each one says that a peer or
// a caller went away, never that Bridge state is wrong.
export function teardownErrorKind(error) {
  if (error === null || typeof error !== 'object') return null;
  if (error.name === 'AbortError') return 'aborted';
  if (error.code === 'EPIPE' && error.syscall === 'write') return 'epipe';
  if (error.code === 'ECONNRESET') return 'connection_reset';
  if (error.code === 'EINVAL' && error.syscall === TOS_SYSCALL) return 'socket_tos';
  return null;
}

const LOG_WINDOW_MS = 60_000;
const LOG_LIMIT = 20;
const FRAME_LIMIT = 8;

// Frames only: a message is free text the thrower controls.
const framesOf = (error) => String(error?.stack ?? '').split('\n')
  .map((line) => line.trim()).filter((line) => line.startsWith('at ')).slice(0, FRAME_LIMIT);

// Install only once the Bridge is listening: a failure before that is a startup
// failure and must end the process. An unhandled rejection arrives here too,
// with origin 'unhandledRejection'.
export function installCrashGuard({ target = process, write = (line) => process.stderr.write(line),
  exit = (code) => process.exit(code), now = Date.now, logStreams = [process.stdout, process.stderr] } = {}) {
  let windowStart = -Infinity;
  let logged = 0;
  let suppressed = 0;
  const emit = (line) => { try { write(line); } catch { /* A broken log must not become the crash. */ } };
  const onUncaught = (error, origin) => {
    const kind = teardownErrorKind(error);
    if (kind === null) {
      emit(`${JSON.stringify({ event: 'fatal', code: 'uncaught_exception', origin })}\n${inspect(error)}\n`);
      exit(1);
      return;
    }
    // Bounded, so an error that repeats cannot fill the log.
    if (now() - windowStart >= LOG_WINDOW_MS) { windowStart = now(); logged = 0; }
    if (logged >= LOG_LIMIT) { suppressed += 1; return; }
    logged += 1;
    const skipped = suppressed;
    suppressed = 0;
    emit(`${JSON.stringify({ ts: new Date(now()).toISOString(), level: 'error', event: 'socket_teardown_unhandled',
      kind, origin, code: typeof error.code === 'string' ? error.code : null, syscall: error.syscall ?? null,
      stack: framesOf(error), ...(skipped > 0 ? { suppressed: skipped } : {}) })}\n`);
  };
  // Losing the reader of its own output is not a peer going away: a lab Bridge
  // whose launcher died must still end instead of living on unseen.
  const onLogLost = () => exit(1);
  target.on('uncaughtException', onUncaught);
  for (const stream of logStreams) stream.on('error', onLogLost);
  return () => {
    target.off('uncaughtException', onUncaught);
    for (const stream of logStreams) stream.off('error', onLogLost);
  };
}
