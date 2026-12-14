// Single authenticated proactive notification egress for Monet.
// Enforces owner-surface language, allowlisted deep links, and restart-safe
// persistent guardrails (deterministic hash dedupe, hourly cap, global &
// per-topic cooldowns, JST night quiet, shadow/off rollback modes).

import { createHash } from 'node:crypto';
import { join } from 'node:path';
import { createJsonFile } from '../routes/state-file.mjs';
import { resolveProactiveMode, resolveProactiveNightBehavior, resolveStateDir } from '../config.mjs';
import { badRequest } from '../errors.mjs';
import { assertOwnerSurface } from '../owner-surface.mjs';
import { refuseAllCallers } from './completion-report.mjs';

export const PROACTIVE_KIND = 'monet.proactive';
// Monet speaks to the owner in All Staff (2026-11-29), so a notice opens it.
export const DEFAULT_PROACTIVE_DEEP_LINK = 'laa://chat/all-staff';

export const DEFAULT_PROACTIVE_LIMITS = Object.freeze({
  dedupeWindowMs: 6 * 3600_000,
  maxPerHour: 4,
  hourWindowMs: 3600_000,
  globalCooldownMs: 15 * 60_000,
  topicCooldownMs: 30 * 60_000,
  nightStartHourJst: 22,
  nightEndHourJst: 7,
  maxSentRecords: 500,
  maxSuppressions: 500,
  maxDeferred: 50,
  deferredMaxAgeMs: 24 * 3600_000,
  // Cooldown/hourly_cap deferrals are ephemeral per-topic alerts: they go
  // stale after 30m (matching DEFAULT_EPHEMERAL_STALE_MS downstream) instead
  // of being resent hours later. night_quiet keeps deferredMaxAgeMs (24h).
  cooldownDeferredMaxAgeMs: 30 * 60_000,
});

const ALLOWED_DEEP_LINK = /^(?:laa:\/\/(?:work\/(?:decisions|projects)\/[A-Za-z0-9][A-Za-z0-9_-]{0,79}|chat\/[A-Za-z0-9][A-Za-z0-9._-]{0,79}|(?:drive|assets)(?:\/[A-Za-z0-9._/-]{0,120})?(?:\?[A-Za-z0-9_=&.%+-]{1,360})?)|hortensia:\/\/drive(?:\?[A-Za-z0-9_=&.%+-]{1,360})?)$/;
const CONTROL_CHARS = /[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/u;

export function proactiveHash({ topic, subjectKey = '', body }) {
  return createHash('sha256').update(`${topic}|${subjectKey}|${body}`, 'utf8').digest('hex');
}

export function isJstNightQuiet(timestampMs, { nightStartHourJst = 22, nightEndHourJst = 7 } = {}) {
  const jstHour = new Date(timestampMs + 9 * 3600_000).getUTCHours();
  if (nightStartHourJst > nightEndHourJst) {
    return jstHour >= nightStartHourJst || jstHour < nightEndHourJst;
  }
  return jstHour >= nightStartHourJst && jstHour < nightEndHourJst;
}

function validateDeepLink(value) {
  if (value === undefined || value === null || value === '') return DEFAULT_PROACTIVE_DEEP_LINK;
  if (typeof value !== 'string' || value.length > 400 || value.includes('..') || !ALLOWED_DEEP_LINK.test(value)) {
    throw badRequest('proactive_invalid', 'deepLink must target laa://chat/<profile|group>, laa://work/decisions/<id>, laa://work/projects/<id>, laa://drive|assets, or hortensia://drive');
  }
  return value;
}

function validateTopic(value) {
  if (typeof value !== 'string') throw badRequest('proactive_invalid', 'topic must be text');
  const clean = value.trim();
  if (!clean || [...clean].length > 80 || CONTROL_CHARS.test(clean)) {
    throw badRequest('proactive_invalid', 'topic must be 1..80 characters without control characters');
  }
  return clean;
}

function validateSubjectKey(value) {
  if (value === undefined || value === null) return '';
  if (typeof value !== 'string') throw badRequest('proactive_invalid', 'subjectKey must be text');
  const clean = value.trim();
  if ([...clean].length > 200 || CONTROL_CHARS.test(clean)) {
    throw badRequest('proactive_invalid', 'subjectKey must be <=200 characters without control characters');
  }
  return clean;
}

function validateText(value, field, max) {
  if (typeof value !== 'string') throw badRequest('proactive_invalid', `${field} must be text`);
  const clean = value.trim();
  if (!clean || [...clean].length > max) {
    throw badRequest('proactive_invalid', `${field} must be 1..${max} characters`);
  }
  return clean;
}

export function createProactiveNotifier({
  notify,
  file = join(resolveStateDir(), 'monet-proactive.json'),
  now = () => Date.now(),
  mode = () => resolveProactiveMode(),
  nightBehavior = () => resolveProactiveNightBehavior(),
  deferOnSuppress = true,
  limits = {},
  resolveCaller = refuseAllCallers,
} = {}) {
  if (typeof notify !== 'function') throw new TypeError('notify is required');
  const cfg = { ...DEFAULT_PROACTIVE_LIMITS, ...limits };
  const cooldownDeferredMaxAgeMs = Number.isFinite(cfg.cooldownDeferredMaxAgeMs) && cfg.cooldownDeferredMaxAgeMs > 0
    ? cfg.cooldownDeferredMaxAgeMs
    : DEFAULT_PROACTIVE_LIMITS.cooldownDeferredMaxAgeMs;
  const deferredMaxAgeMs = Number.isFinite(cfg.deferredMaxAgeMs) && cfg.deferredMaxAgeMs > 0
    ? cfg.deferredMaxAgeMs
    : DEFAULT_PROACTIVE_LIMITS.deferredMaxAgeMs;
  const retentionMs = Math.max(cfg.dedupeWindowMs, cfg.hourWindowMs, cfg.globalCooldownMs, cfg.topicCooldownMs);
  const state = createJsonFile({
    file,
    schema: 1,
    initial: () => ({ sent: [], suppressions: [], deferred: [] }),
  });

  const currentMode = () => {
    const raw = typeof mode === 'function' ? mode() : mode;
    return raw === 'live' || raw === 'shadow' || raw === 'off' ? raw : 'off';
  };

  const currentNightBehavior = () => {
    const raw = typeof nightBehavior === 'function' ? nightBehavior() : nightBehavior;
    return raw === 'quiet' ? 'quiet' : 'defer';
  };

  function needsPrune(doc, time) {
    if (!Array.isArray(doc?.sent) || !Array.isArray(doc?.suppressions) || !Array.isArray(doc?.deferred)) return true;
    if (doc.sent.length > cfg.maxSentRecords) return true;
    for (const entry of doc.sent) {
      if (!entry || !Number.isFinite(entry.at) || time - entry.at >= retentionMs) return true;
    }
    if (doc.suppressions.length > cfg.maxSuppressions) return true;
    if (doc.deferred.length > cfg.maxDeferred) return true;
    for (const entry of doc.deferred) {
      if (!entry || !Number.isFinite(entry.enqueuedAt)) return true;
      const maxAgeMs = entry.reason === 'night_quiet' ? deferredMaxAgeMs : cooldownDeferredMaxAgeMs;
      if (time - entry.enqueuedAt >= maxAgeMs) return true;
    }
    return false;
  }

  function prune(doc, time) {
    let changed = false;
    if (!Array.isArray(doc.sent)) {
      doc.sent = [];
      changed = true;
    } else {
      const beforeLen = doc.sent.length;
      const filtered = doc.sent.filter((entry) => entry && Number.isFinite(entry.at) && time - entry.at < retentionMs).slice(-cfg.maxSentRecords);
      if (filtered.length !== beforeLen) {
        doc.sent = filtered;
        changed = true;
      }
    }
    if (!Array.isArray(doc.suppressions)) {
      doc.suppressions = [];
      changed = true;
    } else if (doc.suppressions.length > cfg.maxSuppressions) {
      doc.suppressions = doc.suppressions.slice(-cfg.maxSuppressions);
      changed = true;
    }
    if (!Array.isArray(doc.deferred)) {
      doc.deferred = [];
      changed = true;
    } else {
      const beforeLen = doc.deferred.length;
      const filtered = doc.deferred.filter((entry) => {
        if (!entry || !Number.isFinite(entry.enqueuedAt)) return false;
        const maxAgeMs = entry.reason === 'night_quiet' ? deferredMaxAgeMs : cooldownDeferredMaxAgeMs;
        return time - entry.enqueuedAt < maxAgeMs;
      }).slice(-cfg.maxDeferred);
      if (filtered.length !== beforeLen) {
        doc.deferred = filtered;
        changed = true;
      }
    }
    return changed;
  }

  function recordSuppression(doc, { at, hash, topic, reason }) {
    doc.suppressions.push({ at, hash, topic, reason });
    if (doc.suppressions.length > cfg.maxSuppressions) {
      doc.suppressions = doc.suppressions.slice(-cfg.maxSuppressions);
    }
  }

  function enqueueDeferred(doc, item) {
    if (doc.deferred.some((entry) => entry.hash === item.hash)) return;
    // Ephemeral (non-night) alerts are per-topic snapshots: a newer snapshot
    // supersedes any older queued one for the same topic, preventing FIFO
    // pileup of stale alerts. night_quiet entries are never superseded.
    if (item.reason !== 'night_quiet') {
      doc.deferred = doc.deferred.filter(
        (entry) => !(entry.topic === item.topic && entry.reason !== 'night_quiet'),
      );
    }
    doc.deferred.push(item);
    if (doc.deferred.length > cfg.maxDeferred) {
      doc.deferred = doc.deferred.slice(-cfg.maxDeferred);
    }
  }

  function evaluateGuardrails(doc, { time, hash, topic, quietOnNight }) {
    const inNight = isJstNightQuiet(time, cfg);
    if (inNight && !quietOnNight) return { allow: false, reason: 'night_quiet' };
    if (doc.sent.some((entry) => entry.hash === hash && time - entry.at < cfg.dedupeWindowMs)) {
      return { allow: false, reason: 'duplicate_hash' };
    }
    const inHour = doc.sent.filter((entry) => time - entry.at < cfg.hourWindowMs);
    if (inHour.length >= cfg.maxPerHour) return { allow: false, reason: 'hourly_cap' };
    const lastGlobal = doc.sent.at(-1);
    if (lastGlobal && time - lastGlobal.at < cfg.globalCooldownMs) return { allow: false, reason: 'cooldown' };
    let lastTopic = null;
    for (let i = doc.sent.length - 1; i >= 0; i -= 1) {
      if (doc.sent[i].topic === topic) { lastTopic = doc.sent[i]; break; }
    }
    if (lastTopic && time - lastTopic.at < cfg.topicCooldownMs) return { allow: false, reason: 'cooldown' };
    return { allow: true, reason: null, level: inNight && quietOnNight ? 'quiet' : 'alert' };
  }

  async function deliverReserved({ hash, topic, title, body, deepLink, time, reservationId, activeMode, level, occurredAt, maxAgeMs }) {
    let result;
    try {
      result = await notify({
        kind: PROACTIVE_KIND,
        title,
        body,
        deepLink,
        dedupeKey: `${PROACTIVE_KIND}:${hash}:${time}`,
        meta: { topic },
        level,
        author: 'agent',
        // Forward the original occurrence time so the downstream ephemeral
        // stale check (DEFAULT_EPHEMERAL_STALE_MS = 30m for monet.proactive)
        // rejects deferred items that are already stale at delivery instead
        // of resending them as if fresh. Immediate sends pass `time` (age 0).
        // night_quiet overrides with maxAgeMs=deferredMaxAgeMs (24h) so an
        // intentionally overnight-deferred notice is not rejected as stale;
        // non-night deferrals omit maxAgeMs and use the downstream 30m window.
        occurredAt,
        maxAgeMs,
      });
    } catch (error) {
      state.mutate((doc) => {
        doc.sent = (doc.sent ?? []).filter((entry) => entry.reservationId !== reservationId);
      });
      throw error;
    }

    if (result?.delivered === true || result?.queued === true) {
      state.mutate((doc) => {
        const row = (doc.sent ?? []).find((entry) => entry.reservationId === reservationId);
        if (row) delete row.reservationId;
      });
      return {
        sent: result.delivered === true,
        queued: result.queued === true,
        suppressed: false,
        reason: result.reason ?? null,
        hash,
        topic,
        deepLink,
        mode: activeMode,
      };
    }

    state.mutate((doc) => {
      doc.sent = (doc.sent ?? []).filter((entry) => entry.reservationId !== reservationId);
    });
    return {
      sent: false,
      queued: false,
      suppressed: false,
      reason: result?.reason ?? 'delivery_unavailable',
      hash,
      topic,
      deepLink,
      mode: activeMode,
    };
  }

  async function send({ caller, topic, subjectKey = '', title, body, deepLink } = {}) {
    let identity = null;
    try { identity = await resolveCaller(caller); } catch { identity = null; }
    if (!identity || identity.kind !== 'monet' || identity.parentId) {
      return { sent: false, queued: false, suppressed: false, reason: 'caller_unauthorized' };
    }

    const cleanTopic = validateTopic(topic);
    const cleanSubjectKey = validateSubjectKey(subjectKey);
    const cleanTitle = validateText(title, 'title', 120);
    const cleanBody = validateText(body, 'body', 500);
    const cleanDeepLink = validateDeepLink(deepLink);
    assertOwnerSurface(cleanTitle, 'title');
    assertOwnerSurface(cleanBody, 'body');

    const hash = proactiveHash({ topic: cleanTopic, subjectKey: cleanSubjectKey, body: cleanBody });
    const time = now();
    const at = new Date(time).toISOString();
    const activeMode = currentMode();
    const quietOnNight = currentNightBehavior() === 'quiet';
    const reservationId = `${hash}:${time}:${Math.random().toString(16).slice(2, 10)}`;

    const decision = state.mutate((doc) => {
      prune(doc, time);
      if (activeMode === 'off') {
        recordSuppression(doc, { at, hash, topic: cleanTopic, reason: 'disabled' });
        return { allow: false, queued: false, reason: 'disabled' };
      }
      if (activeMode === 'shadow') {
        const sim = evaluateGuardrails(doc, { time, hash, topic: cleanTopic, quietOnNight });
        const reason = sim.allow ? 'shadow_mode' : sim.reason;
        recordSuppression(doc, { at, hash, topic: cleanTopic, reason });
        return { allow: false, queued: false, reason };
      }
      const guard = evaluateGuardrails(doc, { time, hash, topic: cleanTopic, quietOnNight });
      if (!guard.allow) {
        recordSuppression(doc, { at, hash, topic: cleanTopic, reason: guard.reason });
        const shouldDefer = deferOnSuppress !== false
          && (guard.reason === 'night_quiet' || guard.reason === 'cooldown' || guard.reason === 'hourly_cap');
        if (shouldDefer) {
          enqueueDeferred(doc, {
            at,
            enqueuedAt: time,
            hash,
            topic: cleanTopic,
            subjectKey: cleanSubjectKey,
            title: cleanTitle,
            body: cleanBody,
            deepLink: cleanDeepLink,
            reason: guard.reason,
          });
        }
        return { allow: false, queued: shouldDefer, reason: guard.reason };
      }
      doc.sent.push({ at: time, iso: at, hash, topic: cleanTopic, subjectKey: cleanSubjectKey, reservationId });
      return { allow: true, queued: false, reason: null, level: guard.level };
    });

    if (!decision.allow) {
      return {
        sent: false,
        queued: decision.queued === true,
        suppressed: true,
        reason: decision.reason,
        hash,
        topic: cleanTopic,
        deepLink: cleanDeepLink,
        mode: activeMode,
      };
    }

    return deliverReserved({
      hash,
      topic: cleanTopic,
      title: cleanTitle,
      body: cleanBody,
      deepLink: cleanDeepLink,
      time,
      reservationId,
      activeMode,
      level: decision.level,
      occurredAt: time,
    });
  }

  let flushing = null;
  async function flush() {
    if (flushing) return flushing;
    flushing = (async () => {
      const activeMode = currentMode();
      if (activeMode !== 'live') return { flushed: 0, remaining: state.readView().deferred?.length ?? 0 };
      const quietOnNight = currentNightBehavior() === 'quiet';
      let flushed = 0;
      while (true) {
        const time = now();
        const view = state.readView();
        if ((!Array.isArray(view?.deferred) || view.deferred.length === 0) && !needsPrune(view, time)) {
          break;
        }
        const at = new Date(time).toISOString();
        const reservationId = `flush:${time}:${Math.random().toString(16).slice(2, 10)}`;
        const claimed = state.mutate((doc, ctx) => {
          let dirty = prune(doc, time);
          const beforeLen = doc.deferred.length;
          const next = [];
          let picked = null;
          for (const item of doc.deferred) {
            if (picked) { next.push(item); continue; }
            const guard = evaluateGuardrails(doc, { time, hash: item.hash, topic: item.topic, quietOnNight });
            if (guard.allow) {
              picked = { item, level: guard.level };
            } else if (guard.reason !== 'duplicate_hash') {
              next.push(item);
            }
          }
          if (picked || next.length !== beforeLen) {
            doc.deferred = next;
            dirty = true;
          }
          if (!picked) {
            if (!dirty) ctx.skipWrite();
            return null;
          }
          doc.sent.push({
            at: time,
            iso: at,
            hash: picked.item.hash,
            topic: picked.item.topic,
            subjectKey: picked.item.subjectKey ?? '',
            reservationId,
          });
          return picked;
        });
        if (!claimed) break;
        const { item, level } = claimed;
        try {
          const isNightQuiet = item.reason === 'night_quiet';
          const res = await deliverReserved({
            hash: item.hash,
            topic: item.topic,
            title: item.title,
            body: item.body,
            deepLink: item.deepLink,
            time,
            reservationId,
            activeMode,
            level,
            occurredAt: Number.isFinite(item.enqueuedAt) ? item.enqueuedAt : item.occurredAt,
            maxAgeMs: isNightQuiet ? deferredMaxAgeMs : undefined,
          });
          if (res.sent || res.queued) {
            flushed += 1;
            continue;
          }
          // Downstream rejected it as stale (occurredAt older than the
          // ephemeral window): drop it rather than restoring/retrying.
          if (res.reason === 'stale_notification') continue;
        } catch { /* fall through and restore below */ }
        state.mutate((doc) => {
          const attempts = (item.attempts ?? 0) + 1;
          if (attempts < 5 && !doc.deferred.some((entry) => entry.hash === item.hash)) {
            doc.deferred.unshift({ ...item, attempts });
          }
        });
        break;
      }
      return { flushed, remaining: state.readView().deferred?.length ?? 0 };
    })();
    try { return await flushing; } finally { flushing = null; }
  }

  send.file = state.file;
  send.ledger = () => state.read();
  send.flush = flush;
  return send;
}
