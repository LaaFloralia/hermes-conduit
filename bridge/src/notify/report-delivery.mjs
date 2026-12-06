// Delivery hardening for kind `monet.report`:
// - Applies the same JST night-quiet window (22:00-07:00) and nightBehavior
//   preference (`quiet` vs `defer`) as notify/proactive.mjs.
// - Suppresses and logs identical reports inside the dedupe window.
// - Routes every undelivered or night-deferred report through ONE existing
//   resend path (owner-notifications.json `pending` + existing notify.flush),
//   with zero new queues and zero new timers.
// - Does not change All Staff chat display (separate owner request).

import { createHash } from 'node:crypto';
import { createJsonFile } from '../routes/state-file.mjs';
import { resolveProactiveNightBehavior } from '../config.mjs';

const JST_OFFSET_MS = 9 * 3600_000;
const DAY_MS = 24 * 3600_000;
const NON_RETRYABLE = new Set(['duplicate', 'muted', 'blocked_by_policy', 'invalid_notification', 'report_ledger_full']);

// Same JST night-quiet window and 6h dedupe window as notify/proactive.mjs
// (kept cycle-free because proactive.mjs imports completion-report.mjs).
export const DEFAULT_REPORT_DELIVERY_LIMITS = Object.freeze({
  dedupeWindowMs: 6 * 3600_000,
  nightStartHourJst: 22,
  nightEndHourJst: 7,
  maxSentRecords: 500,
  maxSuppressions: 500,
});

export function isJstNightQuiet(timestampMs, {
  nightStartHourJst = DEFAULT_REPORT_DELIVERY_LIMITS.nightStartHourJst,
  nightEndHourJst = DEFAULT_REPORT_DELIVERY_LIMITS.nightEndHourJst,
} = {}) {
  const jstHour = new Date(timestampMs + JST_OFFSET_MS).getUTCHours();
  if (nightStartHourJst > nightEndHourJst) {
    return jstHour >= nightStartHourJst || jstHour < nightEndHourJst;
  }
  return jstHour >= nightStartHourJst && jstHour < nightEndHourJst;
}

export function reportContentHash(notification = {}) {
  const projectId = String(notification?.meta?.projectId ?? '');
  const requestId = String(notification?.meta?.requestId ?? '');
  const dedupeKey = String(notification?.dedupeKey ?? '');
  const title = String(notification?.title ?? '');
  const body = String(notification?.body ?? '');
  return createHash('sha256')
    .update(`monet.report|${projectId}|${requestId}|${dedupeKey}|${title}|${body}`, 'utf8')
    .digest('hex');
}

// Computes the UTC epoch ms for the next morning end of JST night-quiet (default 07:00 JST).
export function nextMorningJstMs(timestampMs, {
  nightStartHourJst = DEFAULT_REPORT_DELIVERY_LIMITS.nightStartHourJst,
  nightEndHourJst = DEFAULT_REPORT_DELIVERY_LIMITS.nightEndHourJst,
} = {}) {
  const jst = new Date(timestampMs + JST_OFFSET_MS);
  const hour = jst.getUTCHours();
  const todayMorning = Date.UTC(jst.getUTCFullYear(), jst.getUTCMonth(), jst.getUTCDate(), nightEndHourJst, 0, 0, 0) - JST_OFFSET_MS;
  if (nightStartHourJst > nightEndHourJst) {
    if (hour >= nightStartHourJst) return todayMorning + DAY_MS;
    if (hour < nightEndHourJst) return todayMorning;
    return timestampMs;
  }
  if (hour >= nightStartHourJst && hour < nightEndHourJst) return todayMorning;
  return timestampMs;
}

function createMemoryLedger() {
  let doc = { schema: 1, sent: [], suppressions: [] };
  return {
    file: null,
    read: () => structuredClone(doc),
    mutate: (fn) => {
      const next = structuredClone(doc);
      const out = fn(next);
      doc = next;
      return out;
    },
  };
}

export function createReportDelivery({
  notify,
  file = null,
  now = () => Date.now(),
  nightBehavior = () => resolveProactiveNightBehavior(),
  limits = {},
  log = null,
  resend = null,
} = {}) {
  if (typeof notify !== 'function') throw new TypeError('notify is required');
  const cfg = { ...DEFAULT_REPORT_DELIVERY_LIMITS, ...limits };
  const state = file
    ? createJsonFile({ file, schema: 1, initial: () => ({ sent: [], suppressions: [] }) })
    : createMemoryLedger();

  const currentNightBehavior = () => {
    const raw = typeof nightBehavior === 'function' ? nightBehavior() : nightBehavior;
    return raw === 'quiet' ? 'quiet' : 'defer';
  };

  const emit = (event, fields = {}) => {
    try { log?.({ level: 'info', event, ...fields }); } catch { /* Logging never blocks delivery. */ }
  };

  function prune(doc, time) {
    doc.sent = Array.isArray(doc.sent)
      ? doc.sent.filter((entry) => entry && Number.isFinite(entry.at) && time - entry.at < cfg.dedupeWindowMs).slice(-cfg.maxSentRecords)
      : [];
    doc.suppressions = Array.isArray(doc.suppressions)
      ? doc.suppressions.slice(-cfg.maxSuppressions)
      : [];
  }

  function recordSuppression(doc, entry) {
    doc.suppressions.push(entry);
    if (doc.suppressions.length > cfg.maxSuppressions) {
      doc.suppressions = doc.suppressions.slice(-cfg.maxSuppressions);
    }
  }

  async function deliver(notification) {
    const time = now();
    const at = new Date(time).toISOString();
    const hash = reportContentHash(notification);
    const projectId = notification?.meta?.projectId ?? null;
    const requestId = notification?.meta?.requestId ?? null;
    const dedupeKey = notification?.dedupeKey ?? null;

    // 1. Duplicate suppression inside window.
    const dup = state.mutate((doc) => {
      prune(doc, time);
      const seen = doc.sent.some((entry) => entry.hash === hash && time - entry.at < cfg.dedupeWindowMs);
      if (seen) {
        recordSuppression(doc, { at, hash, dedupeKey, projectId, requestId, reason: 'duplicate' });
        return true;
      }
      return false;
    });
    if (dup) {
      emit('completion_report_suppressed', { reason: 'duplicate', dedupeKey, projectId, requestId, hash });
      return { sent: false, queued: false, deferred: false, suppressed: true, reason: 'duplicate', dedupeKey, hash };
    }

    // 2. JST night-quiet check (22:00-07:00 JST).
    const inNight = isJstNightQuiet(time, cfg);
    const behavior = currentNightBehavior();

    if (inNight && behavior === 'defer') {
      const deliverAfter = nextMorningJstMs(time, cfg);
      state.mutate((doc) => {
        prune(doc, time);
        recordSuppression(doc, { at, hash, dedupeKey, projectId, requestId, reason: 'night_quiet', deliverAfter });
      });
      emit('completion_report_deferred', { reason: 'night_quiet', dedupeKey, projectId, requestId, hash, deliverAfter });

      // Route deferred report through the SINGLE resend path (never a second queue or timer).
      const payload = { ...notification, level: 'alert', deliverAfter };
      let res = null;
      let resendPath = 'none';
      if (typeof resend === 'function') {
        resendPath = 'custom';
        res = await resend(payload);
      } else if (notify.supportsDeferred === true) {
        resendPath = 'owner_notifications_pending';
        res = await notify(payload);
      } else {
        return { sent: false, queued: false, deferred: true, suppressed: true, reason: 'night_quiet', deliverAfter, resendPath, dedupeKey, hash };
      }

      if (res?.reason === 'duplicate') {
        state.mutate((doc) => {
          prune(doc, time);
          recordSuppression(doc, { at, hash, dedupeKey, projectId, requestId, reason: 'duplicate' });
        });
        emit('completion_report_suppressed', { reason: 'duplicate', dedupeKey, projectId, requestId, hash });
        return { sent: false, queued: false, deferred: false, suppressed: true, reason: 'duplicate', dedupeKey, hash };
      }
      if (NON_RETRYABLE.has(res?.reason)) {
        return { sent: false, queued: false, deferred: false, suppressed: true, reason: res.reason, dedupeKey, hash };
      }
      return {
        sent: false,
        queued: res?.queued !== false,
        deferred: true,
        suppressed: false,
        reason: 'night_quiet',
        deliverAfter,
        resendPath,
        dedupeKey,
        hash,
      };
    }

    // 3. Daytime alert or night quiet-level delivery.
    const level = inNight && behavior === 'quiet' ? 'quiet' : 'alert';
    const result = await notify({ ...notification, level });

    if (result?.delivered === true) {
      state.mutate((doc) => {
        prune(doc, time);
        doc.sent.push({ at: time, iso: at, hash, dedupeKey, projectId, requestId, level });
        if (doc.sent.length > cfg.maxSentRecords) doc.sent = doc.sent.slice(-cfg.maxSentRecords);
      });
      return {
        sent: true,
        queued: false,
        deferred: false,
        suppressed: false,
        level,
        reason: result.reason ?? null,
        dedupeKey,
        hash,
      };
    }

    if (result?.reason === 'duplicate') {
      state.mutate((doc) => {
        prune(doc, time);
        recordSuppression(doc, { at, hash, dedupeKey, projectId, requestId, reason: 'duplicate' });
      });
      emit('completion_report_suppressed', { reason: 'duplicate', dedupeKey, projectId, requestId, hash });
      return { sent: false, queued: false, deferred: false, suppressed: true, level, reason: 'duplicate', dedupeKey, hash };
    }

    if (result?.queued === true) {
      emit('completion_report_queued_for_resend', {
        reason: result.reason ?? 'delivery_unavailable',
        dedupeKey,
        projectId,
        requestId,
        resendPath: 'owner_notifications_pending',
      });
      return {
        sent: false,
        queued: true,
        deferred: false,
        suppressed: false,
        level,
        reason: result.reason ?? null,
        resendPath: 'owner_notifications_pending',
        dedupeKey,
        hash,
      };
    }

    if (!NON_RETRYABLE.has(result?.reason) && typeof resend === 'function') {
      await resend({ ...notification, level, reason: result?.reason ?? 'delivery_unavailable' });
      emit('completion_report_queued_for_resend', {
        reason: result?.reason ?? 'delivery_unavailable',
        dedupeKey,
        projectId,
        requestId,
        resendPath: 'custom',
      });
      return {
        sent: false,
        queued: true,
        deferred: false,
        suppressed: false,
        level,
        reason: result?.reason ?? 'delivery_unavailable',
        resendPath: 'custom',
        dedupeKey,
        hash,
      };
    }

    return {
      sent: false,
      queued: false,
      deferred: false,
      suppressed: ['muted', 'blocked_by_policy'].includes(result?.reason),
      level,
      reason: result?.reason ?? null,
      dedupeKey,
      hash,
    };
  }

  deliver.file = state.file;
  deliver.ledger = () => state.read();
  return deliver;
}
