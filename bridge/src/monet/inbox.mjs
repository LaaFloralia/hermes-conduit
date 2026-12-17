// Monet's inbox: the one durable queue for everything Monet must react to —
// session returns and errors of every origin, decision-board answers, delegated
// findings and the requirement flow's own steps.
//
// It replaces four disjoint paths that each dropped events (a wake gate that
// saw only one origin, answers stored without an agent to deliver to, pushes
// that reached devices but never Monet). An event is offered once per `key`,
// leased to one verification turn at a time, and either acknowledged with a
// verdict or — after `maxAttempts` leases — marked failed so the caller raises
// a single decision-board item instead of looping.
//
// `handler` says who consumes an event:
//   monet    — claimed by Monet's verification turn (`claim` → `ack`)
//   pipeline — consumed by Bridge code (adviser returns, the flow's decisions)
//   digest   — recorded for the digest only; no turn is spent on it

import { randomBytes } from 'node:crypto';
import { join } from 'node:path';
import { createStateFile } from '../store/sqlite-store.mjs';
import { BridgeError, conflict, notFound } from '../errors.mjs';
import { classifyAudience } from '../notify/audience.mjs';

export const EVENT_ID = /^evt_[0-9a-f]{12}$/;
export const EVENT_KINDS = ['session.returned', 'session.error', 'session.stalled', 'decision.answered', 'decision.opened',
  'finding.delegated', 'engine.notice', 'flow.step'];
const HANDLERS = ['monet', 'pipeline', 'digest'];
const TERMINAL = ['acked', 'failed'];
const KEEP_TERMINAL = 400;
export const KEEP_MS = 14 * 86400_000;
const KEEP_SEEN_KEYS = 4000;

const idOrNull = (value, pattern) => (typeof value === 'string' && pattern.test(value) ? value : null);
const claimPriority = (event) => {
  if (event.kind === 'flow.step' || event.kind === 'decision.answered' || event.followupId) return 0;
  if (event.origin === 'hermes-conduit' || event.flowId || event.requirementId) return 1;
  if (event.kind === 'finding.delegated' || (event.origin && event.origin !== 'work')) return 2;
  if (event.kind === 'decision.opened') return 3;
  return 4;
};

export function createMonetInbox({ dir, now = () => Date.now(), leaseMs = 600_000, maxAttempts = 3 }) {
  const stamp = () => new Date(now()).toISOString();
  const file = createStateFile({ file: join(dir, 'monet-inbox.json'), initial: () => ({ since: stamp(), events: [] }) });

  function access(fn) {
    try { return fn(); } catch (error) {
      if (error instanceof BridgeError) throw error;
      throw new BridgeError(503, 'monet_inbox_unavailable', 'Monet の受信箱を読み書きできません。', { retryable: true });
    }
  }
  function needsPrune(doc, time = now()) {
    const events = Array.isArray(doc?.events) ? doc.events : [];
    let terminalCount = 0;
    for (const event of events) {
      if (!TERMINAL.includes(event.state)) continue;
      terminalCount += 1;
      if (terminalCount > KEEP_TERMINAL || time - Date.parse(event.at) > KEEP_MS) return true;
    }
    const seen = doc?.seenKeys;
    if (seen && typeof seen === 'object') {
      const entries = Object.entries(seen);
      if (entries.length > KEEP_SEEN_KEYS) return true;
      for (const [, meta] of entries) {
        const ts = Date.parse(typeof meta === 'string' ? meta : meta?.at ?? '');
        if (!Number.isFinite(ts) || time - ts > KEEP_MS) return true;
      }
    }
    return false;
  }
  function seenStub(key, meta, input, handler) {
    const at = typeof meta === 'string' ? meta : (meta?.at || stamp());
    const id = typeof meta === 'object' && typeof meta?.id === 'string' ? meta.id : null;
    const state = typeof meta === 'object' && meta?.state === 'failed' ? 'failed' : 'acked';
    return {
      id, key, kind: input.kind, handler, state, at, ackedAt: at,
      claimedAt: null, attempts: 0, verdict: state === 'acked' ? { verdict: 'noted', by: 'bridge' } : null,
      error: null, packet: {},
    };
  }
  function prune(doc) {
    const time = now();
    let changed = false;
    const terminal = doc.events.filter((event) => TERMINAL.includes(event.state)).sort((a, b) => b.at.localeCompare(a.at));
    const drop = new Set(terminal.filter((event, index) => index >= KEEP_TERMINAL || time - Date.parse(event.at) > KEEP_MS).map((event) => event.id));
    if (drop.size) {
      for (const event of doc.events) {
        if (!drop.has(event.id) || !event.key) continue;
        const at = event.ackedAt || event.at;
        const ts = Date.parse(at);
        if (Number.isFinite(ts) && time - ts <= KEEP_MS) {
          doc.seenKeys ??= {};
          doc.seenKeys[event.key] = { id: event.id, at, ...(event.state === 'failed' ? { state: 'failed' } : {}) };
        }
      }
      doc.events = doc.events.filter((event) => !drop.has(event.id));
      changed = true;
    }
    if (doc.seenKeys && typeof doc.seenKeys === 'object') {
      const live = [];
      for (const [k, meta] of Object.entries(doc.seenKeys)) {
        const at = typeof meta === 'string' ? meta : meta?.at ?? '';
        const ts = Date.parse(at);
        if (!Number.isFinite(ts) || time - ts > KEEP_MS) {
          delete doc.seenKeys[k];
          changed = true;
        } else {
          live.push([k, ts]);
        }
      }
      if (live.length > KEEP_SEEN_KEYS) {
        live.sort((a, b) => a[1] - b[1]);
        for (let i = 0; i < live.length - KEEP_SEEN_KEYS; i += 1) {
          delete doc.seenKeys[live[i][0]];
        }
        changed = true;
      }
      if (Object.keys(doc.seenKeys).length === 0) {
        delete doc.seenKeys;
        changed = true;
      }
    }
    return changed;
  }
  const read = () => access(() => { const doc = file.read(); doc.events ??= []; return doc; });
  const readView = () => access(() => file.readView());
  const mutate = (fn) => access(() => file.mutate((doc, ctx) => {
    let dirty = false;
    if (!Array.isArray(doc.events)) { doc.events = []; dirty = true; }
    if (!doc.since) { doc.since = stamp(); dirty = true; }
    const out = fn(doc, { markDirty() { dirty = true; } });
    if (prune(doc)) dirty = true;
    if (!dirty) ctx.skipWrite();
    return structuredClone(out);
  }));
  function find(doc, id) {
    const event = doc.events.find((row) => row.id === id);
    if (!event) throw notFound('inbox event not found');
    return event;
  }
  const leaseOpen = (event) => event.state === 'claimed' && now() - Date.parse(event.claimedAt) < leaseMs;

  return {
    file: file.file,
    // Events older than this are history from before the inbox existed; scanners skip them.
    since: () => readView()?.since ?? stamp(),
    // Idempotent per `key`: a second offer of the same fact returns the first event.
    offer(input) {
      if (!input || !EVENT_KINDS.includes(input.kind) || typeof input.key !== 'string' || !input.key || input.key.length > 300) {
        throw new BridgeError(400, 'monet_event_invalid', 'an inbox event needs a known kind and a key');
      }
      const handler = HANDLERS.includes(input.handler) ? input.handler : 'monet';
      // Fast read-only duplicate check avoids lock + multi-hundred-KB clone/JSON.stringify/fsync storms
      // when periodic scans re-offer hundreds of already-recorded decision events on every tick.
      const view = readView();
      if (Array.isArray(view?.events) && view.since) {
        const fastExisting = view.events.find((row) => row.key === input.key);
        if (fastExisting) return { event: structuredClone(fastExisting), created: false };
        const fastSeen = view.seenKeys && Object.prototype.hasOwnProperty.call(view.seenKeys, input.key) ? view.seenKeys[input.key] : null;
        if (fastSeen) {
          const ts = Date.parse(typeof fastSeen === 'string' ? fastSeen : fastSeen?.at ?? '');
          if (Number.isFinite(ts) && now() - ts <= KEEP_MS) {
            return { event: seenStub(input.key, fastSeen, input, handler), created: false };
          }
        }
      }
      return mutate((doc, { markDirty }) => {
        const existing = doc.events.find((row) => row.key === input.key);
        if (existing) return { event: existing, created: false };
        const seen = doc.seenKeys && Object.prototype.hasOwnProperty.call(doc.seenKeys, input.key) ? doc.seenKeys[input.key] : null;
        if (seen) {
          const ts = Date.parse(typeof seen === 'string' ? seen : seen?.at ?? '');
          if (Number.isFinite(ts) && now() - ts <= KEEP_MS) {
            return { event: seenStub(input.key, seen, input, handler), created: false };
          }
        }
        const sessionId = idOrNull(input.sessionId, /^ses_[0-9a-f]{6,40}$/);
        if (input.kind === 'session.returned' && sessionId && handler === 'monet') {
          const ackedAt = stamp();
          for (const row of doc.events) {
            if (row.kind === 'session.returned' && row.handler === 'monet' && row.sessionId === sessionId && row.state === 'new') {
              Object.assign(row, {
                state: 'acked',
                verdict: { verdict: 'noted', note: 'より新しい返却に統合', by: 'bridge' },
                ackedAt,
                claimedAt: null,
                error: null,
              });
            }
          }
        }
        const event = {
          id: `evt_${randomBytes(6).toString('hex')}`, kind: input.kind, audience: classifyAudience({ kind: input.kind, category: input.category, impact: input.impact }).audience, key: input.key, at: stamp(), handler,
          flowId: idOrNull(input.flowId, /^flw_[0-9a-f]{12}$/), projectId: idOrNull(input.projectId, /^prj_[0-9a-f]{12}$/),
          requirementId: idOrNull(input.requirementId, /^req_[0-9a-f]{12}$/), followupId: idOrNull(input.followupId, /^fup_[0-9a-f]{12}$/), packageId: typeof input.packageId === 'string' ? input.packageId.slice(0, 24) : null,
          sessionId, decisionId: idOrNull(input.decisionId, /^dec_[0-9a-f]{16}$/),
          findingId: idOrNull(input.findingId, /^fnd_[0-9a-f]{16}$/), origin: typeof input.origin === 'string' ? input.origin.slice(0, 40) : null,
          packet: input.packet && typeof input.packet === 'object' ? structuredClone(input.packet) : {},
          // A digest-only event is a record, not work: it is born acknowledged.
          state: handler === 'digest' ? 'acked' : 'new', claimedAt: null, attempts: 0, verdict: handler === 'digest' ? { verdict: 'noted', by: 'bridge' } : null,
          ackedAt: handler === 'digest' ? stamp() : null, error: null,
        };
        doc.events.push(event);
        markDirty();
        return { event, created: true };
      });
    },
    reconcile({ isDecisionOpen = null, isSessionLive = null, isSessionStillStalled = null } = {}) {
      const view = readView();
      if (Array.isArray(view?.events) && view.since
        && !view.events.some((event) => event.state !== 'acked')
        && !needsPrune(view)) {
        return { reconciled: 0, decisionsAcked: 0, coalesced: 0, sessionsAcked: 0 };
      }
      return mutate((doc, { markDirty }) => {
        const ackedAt = stamp();
        let decisionsAcked = 0;
        let coalesced = 0;
        let sessionsAcked = 0;
        const ackNote = (event, note) => {
          markDirty();
          Object.assign(event, { state: 'acked', verdict: { verdict: 'noted', note, by: 'bridge' }, ackedAt, claimedAt: null, error: null });
        };
        if (typeof isDecisionOpen === 'function') {
          for (const event of doc.events) {
            if (event.state !== 'new' || event.kind !== 'decision.opened') continue;
            if (!event.decisionId || !isDecisionOpen(event.decisionId)) {
              ackNote(event, '判断が既に解決済み');
              decisionsAcked += 1;
            }
          }
        }
        const bySession = new Map();
        doc.events.forEach((event, index) => {
          if (event.state !== 'new' || !['session.returned', 'session.stalled'].includes(event.kind) || !event.sessionId) return;
          const groupKey = `${event.handler}:${event.kind}:${event.sessionId}`;
          const list = bySession.get(groupKey) ?? [];
          list.push({ event, index, ts: Date.parse(event.at) || 0 });
          bySession.set(groupKey, list);
        });
        for (const list of bySession.values()) {
          if (list.length <= 1) continue;
          list.sort((a, b) => (a.ts - b.ts) || (a.index - b.index));
          for (let i = 0; i < list.length - 1; i += 1) {
            ackNote(list[i].event, 'より新しい返却に統合');
            coalesced += 1;
          }
        }
        if (typeof isSessionLive === 'function') {
          for (const event of doc.events) {
            // `claimed` included: a claimed event whose session is archived/deleted
            // can never be answered (no live session to verify against) and would
            // otherwise stay stuck in `claimed` forever.
            if (!['new', 'claimed', 'failed'].includes(event.state) || !['session.returned', 'session.error', 'session.stalled'].includes(event.kind) || !event.sessionId) continue;
            if (!isSessionLive(event.sessionId)) {
              ackNote(event, '対象会話はアーカイブ・削除済み');
              sessionsAcked += 1;
            }
          }
        }
        if (typeof isSessionStillStalled === 'function') {
          for (const event of doc.events) {
            if (!['new', 'claimed', 'failed'].includes(event.state) || event.kind !== 'session.stalled' || !event.sessionId) continue;
            if (!isSessionStillStalled(event.sessionId, event)) {
              ackNote(event, '対象会話の滞留が解消');
              sessionsAcked += 1;
            }
          }
        }
        // A historical failed session event superseded by a newer acked event of the same
        // session is already resolved; close it so monetDigest and proactive alerts stay accurate.
        const newestAckedBySession = new Map();
        for (const event of doc.events) {
          if (event.state !== 'acked' || !event.sessionId || !['session.returned', 'session.error'].includes(event.kind)) continue;
          const groupKey = `${event.handler}:${event.sessionId}`;
          const ts = Date.parse(event.at) || 0;
          if (ts > (newestAckedBySession.get(groupKey) ?? 0)) newestAckedBySession.set(groupKey, ts);
        }
        for (const event of doc.events) {
          if (event.state !== 'failed' || !event.sessionId || !['session.returned', 'session.error'].includes(event.kind)) continue;
          const groupKey = `${event.handler}:${event.sessionId}`;
          const newerTs = newestAckedBySession.get(groupKey) ?? 0;
          if (newerTs > (Date.parse(event.at) || 0)) {
            ackNote(event, 'より新しい照合済み返却で解消');
            coalesced += 1;
          }
        }
        return { reconciled: decisionsAcked + coalesced + sessionsAcked, decisionsAcked, coalesced, sessionsAcked };
      });
    },
    // Lease up to `limit` events to one verification turn. An event whose lease
    // expired is offered again; after `maxAttempts` it fails and is returned in
    // `exhausted` exactly once so the caller can raise one decision-board item.
    claim({ limit = 3, handler = 'monet', ids = null } = {}) {
      const requestedIds = Array.isArray(ids) ? ids.filter((id) => typeof id === 'string' && EVENT_ID.test(id)) : null;
      const idOrder = requestedIds ? new Map(requestedIds.map((id, idx) => [id, idx])) : null;
      const defaultSize = idOrder ? Math.max(idOrder.size, 1) : 3;
      const size = Math.min(Math.max(Number.isInteger(limit) ? limit : defaultSize, 1), 10);
      const view = readView();
      if (Array.isArray(view?.events) && view.since && !needsPrune(view)) {
        const hasClaimable = view.events.some((event) => (!idOrder || idOrder.has(event.id))
          && event.handler === handler
          && (event.state === 'new' || (event.state === 'claimed' && !leaseOpen(event))));
        if (!hasClaimable) return { events: [], exhausted: [] };
      }
      return mutate((doc, { markDirty }) => {
        const events = [], exhausted = [], candidates = [];
        doc.events.forEach((event, index) => {
          if (idOrder && !idOrder.has(event.id)) return;
          if (event.handler !== handler || !(event.state === 'new' || (event.state === 'claimed' && !leaseOpen(event)))) return;
          if (event.attempts >= maxAttempts) {
            Object.assign(event, { state: 'failed', error: 'verification_unanswered', claimedAt: null, ackedAt: stamp() });
            exhausted.push(event);
            markDirty();
            return;
          }
          candidates.push({ event, index, priority: idOrder ? idOrder.get(event.id) : claimPriority(event) });
        });
        candidates.sort((a, b) => (a.priority - b.priority) || (a.index - b.index));
        for (const { event } of candidates) {
          if (events.length >= size) break;
          Object.assign(event, { state: 'claimed', claimedAt: stamp(), attempts: event.attempts + 1 });
          events.push(event);
          markDirty();
        }
        return { events, exhausted };
      });
    },
    // Replaying the same verdict is a no-op; a different one on a closed event is refused.
    ack(id, verdict, { by = 'monet' } = {}) {
      return mutate((doc, { markDirty }) => {
        const event = find(doc, id);
        const next = { ...verdict, by };
        if (event.state === 'acked') {
          if (JSON.stringify(event.verdict) === JSON.stringify(next)) return { event, replayed: true };
          throw conflict('monet_event_closed', 'the event already has a verdict');
        }
        if (event.state === 'failed') throw conflict('monet_event_closed', 'the event already failed; re-arm it first');
        Object.assign(event, { state: 'acked', verdict: next, ackedAt: stamp(), claimedAt: null, error: null });
        markDirty();
        return { event, replayed: false };
      });
    },
    fail(id, code) {
      return mutate((doc, { markDirty }) => {
        const event = find(doc, id);
        if (!TERMINAL.includes(event.state)) {
          Object.assign(event, { state: 'failed', error: String(code).slice(0, 80), ackedAt: stamp(), claimedAt: null });
          markDirty();
        }
        return event;
      });
    },
    // Give a claimed event back without spending one of its attempts (the turn
    // could not start, or its verdict was refused and it may answer again).
    release(id, { refund = false } = {}) {
      return mutate((doc, { markDirty }) => {
        const event = find(doc, id);
        if (event.state === 'claimed') {
          Object.assign(event, { state: 'new', claimedAt: null, attempts: Math.max(0, event.attempts - (refund ? 1 : 0)) });
          markDirty();
        }
        return event;
      });
    },
    // A failed event the owner or Monet chose to look at again.
    rearm(id) {
      return mutate((doc, { markDirty }) => {
        const event = find(doc, id);
        if (event.state === 'failed') {
          Object.assign(event, { state: 'new', attempts: 0, error: null, ackedAt: null, claimedAt: null });
          if (event.key && doc.seenKeys && Object.prototype.hasOwnProperty.call(doc.seenKeys, event.key)) {
            delete doc.seenKeys[event.key];
          }
          markDirty();
        }
        return event;
      });
    },
    annotate(id, patch) {
      return mutate((doc, { markDirty }) => {
        const event = find(doc, id);
        for (const key of ['flowId', 'projectId', 'requirementId', 'followupId', 'packageId', 'decisionId', 'handler']) {
          if (patch[key] !== undefined && event[key] !== patch[key]) {
            event[key] = patch[key];
            markDirty();
          }
        }
        if (patch.packet) {
          event.packet = { ...event.packet, ...structuredClone(patch.packet) };
          markDirty();
        }
        return event;
      });
    },
    get: (id) => structuredClone(find(read(), id)),
    list({ state = null, kind = null, handler = null, limit = 50 } = {}) {
      return structuredClone(read().events.filter((event) => (!state || event.state === state) && (!kind || event.kind === kind)
        && (!handler || event.handler === handler)).slice(-Math.min(Math.max(limit, 1), 500)));
    },
    counts() {
      const out = { new: 0, claimed: 0, acked: 0, failed: 0 };
      for (const event of read().events) out[event.state] = (out[event.state] ?? 0) + 1;
      return out;
    },
  };
}

const KIND_LABEL = { 'session.returned': '戻り', 'session.error': 'エラー', 'session.stalled': '停滞', 'decision.answered': '回答', 'decision.opened': '判断待ち',
  'finding.delegated': '気づき', 'engine.notice': '通知', 'flow.step': 'フロー' };
const FLOW_LABEL = { intake: '受付', expanding: '社員の検討', advising: '設計の助言', designed: '設計済み', dispatching: '実装へ派遣', verifying: '照合中',
  awaiting_decision: '判断待ち', reported: '報告済み', failed: '停止', withdrawn: '取下げ' };

// At most `limit` characters: the open flows by state and the newest events,
// so Monet's owner turn knows what came back without a tool call.
export function monetDigest({ events = [], flows = [], limit = 600 } = {}) {
  const open = flows.filter((flow) => !['reported', 'withdrawn'].includes(flow.state));
  const waiting = events.filter((event) => event.handler === 'monet' && ['new', 'claimed'].includes(event.state)).length;
  const failed = events.filter((event) => event.state === 'failed').length;
  const lines = [`受信箱: 未照合${waiting}件${failed ? `・照合できず${failed}件` : ''} / 進行中の要件フロー${open.length}件`];
  for (const flow of open.slice(-6)) {
    const packages = flow.packages ?? [];
    const done = packages.filter((item) => item.state === 'verified').length;
    lines.push(`- ${flow.id.slice(4, 10)} ${FLOW_LABEL[flow.state] ?? flow.state}${packages.length ? ` ${done}/${packages.length}` : ''}: ${[...String(flow.request?.title ?? '')].slice(0, 28).join('')}`);
  }
  for (const event of events.slice(-5).reverse()) {
    const verdict = event.verdict?.verdict ? `→${event.verdict.verdict}` : event.state === 'failed' ? '→照合できず' : '';
    lines.push(`· ${event.at.slice(5, 16).replace('T', ' ')} ${KIND_LABEL[event.kind] ?? event.kind}${verdict} ${[...String(event.packet?.title ?? '')].slice(0, 26).join('')}`.trimEnd());
  }
  let text = '';
  for (const line of lines) {
    if ([...text].length + [...line].length + 1 > limit) break;
    text += (text ? '\n' : '') + line;
  }
  return text;
}
