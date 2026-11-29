// Single authenticated proactive notification egress for Monet.
// Enforces owner-surface language, allowlisted deep links, and restart-safe
// persistent guardrails (deterministic hash dedupe, hourly cap, global &
// per-topic cooldowns, JST night quiet, shadow/off rollback modes).

import { createHash } from 'node:crypto';
import { join } from 'node:path';
import { createJsonFile } from '../routes/state-file.mjs';
import { resolveProactiveMode, resolveStateDir } from '../config.mjs';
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
  limits = {},
  resolveCaller = refuseAllCallers,
} = {}) {
  if (typeof notify !== 'function') throw new TypeError('notify is required');
  const cfg = { ...DEFAULT_PROACTIVE_LIMITS, ...limits };
  const retentionMs = Math.max(cfg.dedupeWindowMs, cfg.hourWindowMs, cfg.globalCooldownMs, cfg.topicCooldownMs);
  const state = createJsonFile({
    file,
    schema: 1,
    initial: () => ({ sent: [], suppressions: [] }),
  });

  const currentMode = () => {
    const raw = typeof mode === 'function' ? mode() : mode;
    return raw === 'live' || raw === 'shadow' || raw === 'off' ? raw : 'off';
  };

  function prune(doc, time) {
    doc.sent = Array.isArray(doc.sent)
      ? doc.sent.filter((entry) => entry && Number.isFinite(entry.at) && time - entry.at < retentionMs).slice(-cfg.maxSentRecords)
      : [];
    doc.suppressions = Array.isArray(doc.suppressions)
      ? doc.suppressions.slice(-cfg.maxSuppressions)
      : [];
  }

  function recordSuppression(doc, { at, hash, topic, reason }) {
    doc.suppressions.push({ at, hash, topic, reason });
    if (doc.suppressions.length > cfg.maxSuppressions) {
      doc.suppressions = doc.suppressions.slice(-cfg.maxSuppressions);
    }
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
    const reservationId = `${hash}:${time}:${Math.random().toString(16).slice(2, 10)}`;

    const decision = state.mutate((doc) => {
      prune(doc, time);
      if (activeMode === 'off') {
        recordSuppression(doc, { at, hash, topic: cleanTopic, reason: 'disabled' });
        return { allow: false, reason: 'disabled' };
      }
      if (isJstNightQuiet(time, cfg)) {
        recordSuppression(doc, { at, hash, topic: cleanTopic, reason: 'night_quiet' });
        return { allow: false, reason: 'night_quiet' };
      }
      if (doc.sent.some((entry) => entry.hash === hash && time - entry.at < cfg.dedupeWindowMs)) {
        recordSuppression(doc, { at, hash, topic: cleanTopic, reason: 'duplicate_hash' });
        return { allow: false, reason: 'duplicate_hash' };
      }
      const inHour = doc.sent.filter((entry) => time - entry.at < cfg.hourWindowMs);
      if (inHour.length >= cfg.maxPerHour) {
        recordSuppression(doc, { at, hash, topic: cleanTopic, reason: 'hourly_cap' });
        return { allow: false, reason: 'hourly_cap' };
      }
      const lastGlobal = doc.sent.at(-1);
      if (lastGlobal && time - lastGlobal.at < cfg.globalCooldownMs) {
        recordSuppression(doc, { at, hash, topic: cleanTopic, reason: 'cooldown' });
        return { allow: false, reason: 'cooldown' };
      }
      let lastTopic = null;
      for (let i = doc.sent.length - 1; i >= 0; i -= 1) {
        if (doc.sent[i].topic === cleanTopic) { lastTopic = doc.sent[i]; break; }
      }
      if (lastTopic && time - lastTopic.at < cfg.topicCooldownMs) {
        recordSuppression(doc, { at, hash, topic: cleanTopic, reason: 'cooldown' });
        return { allow: false, reason: 'cooldown' };
      }
      if (activeMode === 'shadow') {
        recordSuppression(doc, { at, hash, topic: cleanTopic, reason: 'shadow_mode' });
        return { allow: false, reason: 'shadow_mode' };
      }
      doc.sent.push({ at: time, iso: at, hash, topic: cleanTopic, subjectKey: cleanSubjectKey, reservationId });
      return { allow: true, reason: null };
    });

    if (!decision.allow) {
      return {
        sent: false,
        queued: false,
        suppressed: true,
        reason: decision.reason,
        hash,
        topic: cleanTopic,
        deepLink: cleanDeepLink,
        mode: activeMode,
      };
    }

    let result;
    try {
      result = await notify({
        kind: PROACTIVE_KIND,
        title: cleanTitle,
        body: cleanBody,
        deepLink: cleanDeepLink,
        dedupeKey: `${PROACTIVE_KIND}:${hash}:${time}`,
        meta: { topic: cleanTopic },
        author: 'agent',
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
        topic: cleanTopic,
        deepLink: cleanDeepLink,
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
      topic: cleanTopic,
      deepLink: cleanDeepLink,
      mode: activeMode,
    };
  }

  send.file = state.file;
  send.ledger = () => state.read();
  return send;
}
