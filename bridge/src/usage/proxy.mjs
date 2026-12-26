// /v1/usage items from the existing CodexBar usage proxy (docs/laa/USAGE.md).
//
// The proxy at 127.0.0.1:8081/widget is the single source of truth for quotas
// and balances, and the Bridge only re-shapes what that feed already displays
// (same display projection as the Console collector: code-owned ids, labels and
// units, no provider URL, cookie, raw error or billing payload passes through).
//
// A reading must be automatic, successful, and younger than ten minutes.
// Unknown, failed, expired, and manually checked values carry no numeric data.
// `clef` (proxy kind `status`) is the one provider left out: its reading is a
// text status, which none of the four v1 item kinds can carry. It is reported as
// an open item in bridge/README.md instead of being shown as a fake balance.

import { resolveUsageAutoStaleMs, resolveUsageFeedUrl } from '../config.mjs';
import {
  USAGE_SOURCE,
  availableItem,
  expiryTime,
  finiteNumber,
  isoTime,
  round,
  safeText,
  unavailableItem,
} from './items.mjs';

export const USAGE_FEED_VERSION = 1;
const GOOGLE_AI_PRO = Object.freeze({ id: 'google-ai-pro', name: 'Google AI' });
const ULTRA_PRIMARY_ID = 'google-ai-pro-ultra';
const ULTRA_PEER_RE = /^google-ai-pro-ultra([2-9]|[1-9]\d+)$/;
// Each additional Ultra account's metered extras (2026-12-09: `ultra2` → AI Ultra 2 (Others)).
const ULTRA_OTHERS_PEER_RE = /^google-ai-ultra([2-9]|[1-9]\d+)-others$/;
const MUSE = Object.freeze({ id: 'muse', name: 'Muse' });
const FABLE_ID = 'claude-weekly-scoped-fable';
const WEEKLY_MINUTES = 10080;
const TP_WINDOWS = Object.freeze({
  '3p-5h': { label: 'Claude (3p) 5h', minutes: 300 },
  '3p-weekly': { label: 'Claude (3p) 7d', minutes: WEEKLY_MINUTES },
});
// Automatic readings: CodexBar's (no source, `live`, `local`, `codexbar-cli`), the
// Antigravity pool's own `/usage` reading (`agy-usage`), the Muse resident's
// Usage-screen snapshot (`muse-usage`), and the local Pi Google pool status
// (`pi-google-pool`), all from usage-meters.
const AUTO_SOURCES = Object.freeze(['live', 'local', 'codexbar-cli', 'agy-usage', 'muse-usage', 'pi-google-pool']);
const PI_GOOGLE_ACCOUNT_ID_RE = /^ultra(?:[2-9]|[1-9]\d+)?$/;
const PI_GOOGLE_POOL_STATES = Object.freeze(['open', 'cooling', 'exhausted', 'auth_required', 'disabled']);
const PI_GOOGLE_ACCOUNT_STATES = Object.freeze(['open', 'at_cap', 'cooling', 'exhausted', 'auth_required']);
const PI_GOOGLE_COOLDOWN_KINDS = Object.freeze(['quota_exhausted', 'daily_quota', 'burst_429', 'overload_503']);
const PI_GOOGLE_REASONS = Object.freeze([
  'open',
  'monthly_third_party_allowance_exhausted',
  'daily_quota',
  'daily_limit',
  'quota_exhausted',
  'burst_rate_limit',
  'provider_overloaded',
  'pi_google_exhausted',
  'pi_google_not_signed_in',
  'pi_google_disabled',
  'pi_google_unreadable',
]);
// How old an observation may be while its producer still vouches for it in
// freshUntil. Muse's weekly Free allowance moves only when the harness spends
// it and the resident reads it around jobs, so usage-meters keeps a reading for
// 24 hours. The feed itself (fetchedAt, receipt) still expires after 10 minutes.
const OBSERVATION_LIMIT_MS = Object.freeze({ 'muse-usage': 24 * 60 * 60 * 1000 });

function observationLimit(row, autoStaleMs) {
  return row.freshUntil != null && Object.hasOwn(OBSERVATION_LIMIT_MS, row.source ?? '')
    ? Math.max(autoStaleMs, OBSERVATION_LIMIT_MS[row.source])
    : autoStaleMs;
}
const MAX_PROVIDERS = 32;
const MAX_WINDOWS = 32;
const MAX_COMPONENTS = 30;
const DEFAULT_MAX_BYTES = 512 * 1024;

// Fixed order, so the list is stable between polls and between providers that
// appear and disappear. Labels match the Console collector's code-owned names.
// The owner's priority (2026-11-05): the quotas, then the API balances and
// costs, and the recorded Liquid usage last. Jev, Google Cloud and Google Flow
// are retired: the proxy no longer reads them, and a cached row never brings
// them back. nanoGPT left on 2026-11-11 (the owner cancelled the plan): a row
// the proxy still sends is skipped like any other unknown provider.
// Codex and GPT API left on 2026-11-28 (GPT cancelled, D-42), skipped the same way.
//
// The API provider (Claude API) carries a balance item beside its cost items. It
// publishes no balance, so the item is the billing-page reading the proxy passes
// as `balance`, marked verified; the cost item stays an amount used.
export const USAGE_PROVIDERS = Object.freeze([
  { id: 'claude', label: 'Claude Max', kind: 'quota' },
  // ChatGPT Pro subscription via Pi / CodexBar OAuth (2026-12-12 owner restored to active Usage & Widget).
  { id: 'codex', label: 'ChatGPT Pro', kind: 'quota' },
  { id: 'codex-plus', label: 'ChatGPT Plus', kind: 'quota', optional: true },
  // Google AI Ultra + dynamic Ultra<N> peers (N >= 2):
  // Additional Ultra rows (`google-ai-pro-ultra2`, `ultra3`, ...) are inserted dynamically in
  // numeric order right after `google-ai-pro-ultra` with code-owned labels (`optional: true`).
  { id: ULTRA_PRIMARY_ID, label: 'Google AI Ultra', kind: 'quota', group: GOOGLE_AI_PRO.id, groupName: GOOGLE_AI_PRO.name },
  // Pi Google AI Ultra operational pool status (2026-12-13 owner fup_112a1779bc38):
  // Google does not expose a live percentage meter for third-party monthly allowance, so
  // this carries honest pool/cooldown/session/fallback status without fabricating percentages.
  { id: 'pi-google', label: 'Pi Google', kind: 'status', optional: true },
  // Muse (2026-12-07, owner): consolidated into one unified Muse entry.
  // Resolves from upstream `muse-*` rows (preferring the active available resident).
  { id: 'muse', label: 'Muse', kind: 'quota', group: MUSE.id, groupName: MUSE.name },
  // Magnific removed from Usage on 2026-12-05 (owner fup_24642ce99de6; Colab GPU + local upscaling cover all needs).
  { id: 'claude-api', label: 'Claude API', kind: 'balance' },
  { id: 'claude-api', label: 'Claude API', kind: 'cost', period: 'today' },
  { id: 'claude-api', label: 'Claude API', kind: 'cost', period: 'month' },
  // DeepSeek API and Liquid AI left Usage on 2026-11-29 (owner); usage-meters
  // still collects Liquid AI for the availability watch, and the Bridge skips it.
  { id: 'grok-bot', label: 'Grok Bot / Build', kind: 'quota' },
  // OpenGateway prepaid credit balance (/v1/credits periodic refresh; $10 prepaid, Auto Top-Up OFF, sionic-ai ZDR, 2026-12-24).
  { id: 'opengateway', label: 'OpenGateway', kind: 'balance' },
  // Refuseless (2026-12-14 owner): restored to active Usage list; reads live /v1/credits
  // when configured and reports honest `not_configured` (never zero) when key is absent.
  { id: 'refuseless', label: 'Refuseless', kind: 'balance' },
  { id: 'xcode-cloud', label: 'Xcode Cloud', kind: 'quota', optional: true },
  { id: 'grok-build-vm', label: 'Grok Build Mac VM', kind: 'quota', optional: true },
]);

const SHAPES = Object.freeze({
  quota: { itemKind: 'quota', unit: 'percent', suffix: 'quota' },
  balance: { itemKind: 'balance', unit: 'usd', suffix: 'balance' },
  unitCredits: { itemKind: 'balance', unit: 'credits', suffix: 'credits' },
  usage: { itemKind: 'usage', unit: 'tokens', suffix: 'usage' },
  cost: { itemKind: 'cost', unit: 'usd', suffix: 'cost' },
  status: { itemKind: 'status', unit: 'count', suffix: 'status' },
});

// AI Ultra (Others), 2026-11-29 / 2026-12-07: the subscription's metered extras, read once a day
// (06:00 JST) into hq/harness/benefits.json and passed by usage-meters as one
// `google-ai-ultra-others` row with `meters`. Prepaid and monthly cap were removed on 2026-12-07;
// Flow (25,000), Flow Music (30,000), and Colab (2,000 CU) expose canonical monthly maximums.
export const BENEFITS = Object.freeze({ id: 'google-ai-ultra-others', name: 'AI Ultra (Others)' });
// `google-ai-ultra<N>-others` (N >= 2): the same meters for each additional Ultra account, optional.
export function benefitsPeerSpec(id) {
  if (typeof id !== 'string') return null;
  const match = ULTRA_OTHERS_PEER_RE.exec(id);
  if (!match) return null;
  const index = Number(match[1]);
  return { index, id, name: `AI Ultra ${index} (Others)` };
}
const BENEFIT_METERS = Object.freeze([
  { key: 'api-credit', label: 'API credit', unit: 'jpy' },
  { key: 'flow', label: 'Flow', unit: 'credits', monthlyMax: 25_000 },
  { key: 'flow-music', label: 'Flow Music', unit: 'credits', monthlyMax: 30_000 },
  // Item units are a fixed set: Colab's compute units travel as a count named CU.
  { key: 'colab', label: 'Colab', unit: 'count', feedUnit: 'CU', creditUnit: 'CU', monthlyMax: 2_000 },
  { key: 'storage', label: 'Storage', unit: 'bytes' },
]);
const BENEFIT_MAX_AGE_MS = 8 * 24 * 60 * 60 * 1000;
// Code-owned reason codes usage-meters may attach to an unread meter (benefits.json `reason`).
// Only these travel, as `detail.reasonCode` (a string, never a number), so the app can say
// why a meter is empty (2026-12-11: Ultra 2's Flow waits on its terms, Flow Music is read on Ultra 1).
export const BENEFIT_REASON_CODES = Object.freeze([
  'flow_terms_pending', 'music_single_session', 'prepaid_not_enabled', 'console_signed_out',
  'gemini_web_refresh_pending',
]);
// Web Gemini (2026-12-11): the Gemini app's Task meter of each Ultra account, carried by usage-meters
// as the card's `geminiWeb` (laa-gemini-task's usage.json, re-read hourly and after each reset by the
// usage routine). Each window is its own percent-remaining quota item inside the AI Ultra (N) (Others)
// card. A reading older than its window allows, or past the reset it named, is not shown as a number:
// it waits for the next read (`gemini_web_refresh_pending`). A card without `geminiWeb` gets no item.
export const GEMINI_WEB_WINDOWS = Object.freeze([
  { id: '5h', key: 'gemini-web-5h', label: 'Gemini Web 5h', windowLabel: '5h', minutes: 300, maxAgeMs: 3 * 60 * 60 * 1000 },
  { id: 'weekly', key: 'gemini-web-weekly', label: 'Gemini Web 7d', windowLabel: '7d', minutes: WEEKLY_MINUTES,
    maxAgeMs: 26 * 60 * 60 * 1000 },
]);

function geminiWebItems(row, now, spec) {
  const web = row?.geminiWeb;
  if (!web || typeof web !== 'object' || Array.isArray(web)) return [];
  const checkedAt = isoTime(web.checkedAt);
  const windows = new Map();
  for (const entry of Array.isArray(web.windows) ? web.windows.slice(0, GEMINI_WEB_WINDOWS.length * 2) : []) {
    if (entry && typeof entry === 'object' && !Array.isArray(entry) && typeof entry.id === 'string') windows.set(entry.id, entry);
  }
  return GEMINI_WEB_WINDOWS.map((spec2) => {
    const base = {
      id: `provider.${spec.id}.${spec2.key}`, kind: 'quota', label: spec2.label, unit: 'percent',
      source: USAGE_SOURCE, group: spec.id, groupName: spec.name,
    };
    const entry = windows.get(spec2.id);
    const remaining = finiteNumber(entry?.remaining, { max: 100 });
    if (checkedAt === null || !entry || entry.windowMinutes !== spec2.minutes || remaining === null) {
      return unavailableItem({ ...base, reason: 'fetch_failed' });
    }
    const at = Date.parse(checkedAt);
    if (at > now + 120_000) return unavailableItem({ ...base, reason: 'fetch_failed' });
    const resetsAt = entry.resetsAt == null ? null : isoTime(entry.resetsAt);
    if (now - at >= spec2.maxAgeMs || (resetsAt !== null && Date.parse(resetsAt) <= now)) {
      const item = unavailableItem({ ...base, reason: 'freshness_unknown' });
      item.detail = { reasonCode: 'gemini_web_refresh_pending' };
      return item;
    }
    return availableItem({
      ...base, value: remaining, observedAt: checkedAt, stale: false, expired: false,
      detail: {
        sourceKind: 'gemini-web',
        windows: [{ label: spec2.windowLabel, remainingPercent: remaining, resetsAt, windowMinutes: spec2.minutes }],
      },
    });
  });
}

function benefitItems(row, now, spec = BENEFITS) {
  return [...benefitMeterItems(row, now, spec), ...geminiWebItems(row, now, spec)];
}

function benefitMeterItems(row, now, spec = BENEFITS) {
  const meters = new Map();
  for (const entry of Array.isArray(row?.meters) ? row.meters.slice(0, MAX_COMPONENTS) : []) {
    if (entry && typeof entry === 'object' && !Array.isArray(entry) && typeof entry.key === 'string') meters.set(entry.key, entry);
  }
  return BENEFIT_METERS.map((meter) => {
    const base = {
      id: `provider.${spec.id}.${meter.key}`, kind: 'balance', label: meter.label, unit: meter.unit,
      source: USAGE_SOURCE, group: spec.id, groupName: spec.name,
    };
    const entry = meters.get(meter.key);
    const amount = finiteNumber(entry?.amount);
    const fetchedAt = isoTime(entry?.fetchedAt);
    if (!entry || entry.status !== 'ok' || amount === null || fetchedAt === null || entry.unit !== (meter.feedUnit ?? meter.unit)) {
      const reason = ['auth_required', 'not_configured'].includes(entry?.status) ? entry.status : 'fetch_failed';
      const item = unavailableItem({ ...base, reason });
      if (entry?.status !== 'ok' && BENEFIT_REASON_CODES.includes(entry?.reason)) item.detail = { reasonCode: entry.reason };
      return item;
    }
    const at = Date.parse(fetchedAt);
    if (at > now + 120_000) return unavailableItem({ ...base, reason: 'fetch_failed' });
    if (now - at >= BENEFIT_MAX_AGE_MS) return unavailableItem({ ...base, reason: 'freshness_unknown' });
    const detail = { sourceKind: 'daily' };
    if (meter.creditUnit) detail.creditUnit = meter.creditUnit;
    const granted = finiteNumber(entry.grantedAmount) ?? (Number.isFinite(meter.monthlyMax) ? meter.monthlyMax : null);
    if (granted !== null && granted > 0) detail.grantedAmount = granted;
    const total = finiteNumber(entry.totalBytes);
    if (meter.unit === 'bytes') {
      if (total === null || total <= 0 || amount > total) return unavailableItem({ ...base, reason: 'fetch_failed' });
      detail.totalBytes = total;
    }
    const expiresAt = typeof entry.expiresOn === 'string' ? expiryTime(entry.expiresOn) : null;
    if (expiresAt !== null) detail.expiresOnUtc = entry.expiresOn;
    return availableItem({ ...base, value: amount, observedAt: fetchedAt, stale: false,
      expired: expiresAt !== null && now > expiresAt, detail });
  });
}

export class UsageFeedError extends Error {
  constructor(code) {
    super(`usage feed rejected: ${code}`);
    this.name = 'UsageFeedError';
    this.code = code;
  }
}

function shapeOf(provider) {
  return SHAPES[provider.kind];
}

function itemId(provider) {
  return `provider.${provider.id}.${shapeOf(provider).suffix}${provider.period ? `-${provider.period}` : ""}`;
}

function baseOf(provider) {
  return {
    id: itemId(provider),
    kind: shapeOf(provider).itemKind,
    label: provider.label,
    unit: shapeOf(provider).unit,
    source: USAGE_SOURCE,
    ...(provider.group ? { group: provider.group, groupName: provider.groupName } : {}),
  };
}

// The grouped rows say which account is in use, read or not; anything but a boolean is left out.
function withActive(item, provider, row) {
  if (provider.group && typeof row?.active === 'boolean') item.active = row.active;
  return item;
}

export function unavailableUsageItems(reason = 'fetch_failed') {
  return [
    ...USAGE_PROVIDERS
      .filter((provider) => !provider.optional)
      .map((provider) => unavailableItem({ ...baseOf(provider), reason })),
    ...benefitItems(null, Date.now()).map((item) => ({ ...item, nullReason: reason })),
  ];
}

export async function readUsageFeed({
  url = resolveUsageFeedUrl(),
  fetcher = fetch,
  timeoutMs = 5000,
  maxBytes = DEFAULT_MAX_BYTES,
  signal,
} = {}) {
  const controller = new AbortController();
  const abort = () => controller.abort();
  if (signal?.aborted) controller.abort();
  else signal?.addEventListener('abort', abort, { once: true });
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    const response = await fetcher(url, {
      redirect: 'error',
      signal: controller.signal,
      headers: { accept: 'application/json' },
    });
    if (!response.ok) throw new UsageFeedError('fetch_failed');
    const length = Number(response.headers?.get?.('content-length') ?? Number.NaN);
    if (Number.isFinite(length) && length > maxBytes) throw new UsageFeedError('fetch_failed');
    const text = await response.text();
    if (Buffer.byteLength(text, 'utf8') > maxBytes) throw new UsageFeedError('fetch_failed');
    let parsed;
    try {
      parsed = JSON.parse(text);
    } catch {
      throw new UsageFeedError('fetch_failed');
    }
    return parsed;
  } catch (error) {
    if (error instanceof UsageFeedError) throw error;
    // Timeouts, refused connections and TLS problems are one display state: the
    // proxy could not be read. The original message is never forwarded.
    throw new UsageFeedError('fetch_failed');
  } finally {
    clearTimeout(timer);
    signal?.removeEventListener('abort', abort);
  }
}

function normalizeWindows(row) {
  // Do not discard a bad ordinary window: it may be the limiting quota.
  for (const key of ['windows', 'extraWindows']) {
    if (row[key] !== undefined && (!Array.isArray(row[key]) || row[key].length > MAX_WINDOWS)) return null;
  }
  const raw = [...(Array.isArray(row.windows) ? row.windows : []), ...(Array.isArray(row.extraWindows) ? row.extraWindows : [])];
  const windows = [];
  for (const entry of raw) {
    if (!entry || typeof entry !== 'object' || Array.isArray(entry)) return null;
    // Also keep explicitly scoped entries from older feeds out of the ordinary quota.
    // Claude Max reports real session and weekly windows. Keep scoped limits separate.
    if (row.id === 'claude' && (entry.id === FABLE_ID || entry.scoped === true || entry.scope === 'model')) continue;
    const remaining = finiteNumber(entry.remaining, { max: 100 });
    if (remaining === null) return null;
    const window = {
      label: safeText(entry.label, 64) ?? `Window ${windows.length + 1}`,
      remainingPercent: remaining,
      resetsAt: isoTime(entry.resetsAt),
    };
    const minutes = finiteNumber(entry.windowMinutes, { min: 1 });
    if (minutes !== null) window.windowMinutes = minutes;
    if (!windows.some((old) => old.label === window.label && old.remainingPercent === window.remainingPercent
      && old.resetsAt === window.resetsAt && old.windowMinutes === window.windowMinutes)) windows.push(window);
  }
  return windows;
}

function normalizeFableWeekly(entry, now) {
  if (!entry || typeof entry !== 'object' || Array.isArray(entry)
      || entry.id !== FABLE_ID || entry.windowMinutes !== WEEKLY_MINUTES) return null;
  const remainingPercent = finiteNumber(entry.remaining, { max: 100 });
  const resetsAt = isoTime(entry.resetsAt);
  if (remainingPercent === null || resetsAt === null || Date.parse(resetsAt) <= now) return null;
  return { id: FABLE_ID, label: 'Fable', windowMinutes: WEEKLY_MINUTES, remainingPercent, resetsAt };
}

function normalizeThirdPartyWindows(entries, now) {
  if (!Array.isArray(entries)) return [];
  const out = [];
  const seen = new Set();
  for (const entry of entries) {
    if (!entry || typeof entry !== 'object' || Array.isArray(entry)) continue;
    const id = typeof entry.id === 'string' ? entry.id : null;
    const spec = id && Object.hasOwn(TP_WINDOWS, id) ? TP_WINDOWS[id] : null;
    if (!spec || seen.has(id) || entry.windowMinutes !== spec.minutes) continue;
    const remainingPercent = finiteNumber(entry.remaining, { max: 100 });
    if (remainingPercent === null) continue;
    let resetsAt = null;
    if (entry.resetsAt !== null && entry.resetsAt !== undefined) {
      resetsAt = isoTime(entry.resetsAt);
      if (resetsAt === null || Date.parse(resetsAt) <= now) continue;
    }
    seen.add(id);
    out.push({ id, label: spec.label, windowMinutes: spec.minutes, remainingPercent, resetsAt });
  }
  return out;
}

function normalizeComponents(row) {
  if (!Array.isArray(row.components)) return [];
  const components = [];
  for (const entry of row.components.slice(0, MAX_COMPONENTS)) {
    if (!entry || typeof entry !== 'object' || Array.isArray(entry)) continue;
    const amount = finiteNumber(entry.amount);
    if (amount === null) continue;
    const component = { kind: safeText(entry.kind, 32) ?? 'other', amount };
    const granted = finiteNumber(entry.grantedAmount);
    if (granted !== null) component.grantedAmount = granted;
    if (typeof entry.expiresOnUtc === 'string' && expiryTime(entry.expiresOnUtc) !== null) {
      component.expiresOnUtc = entry.expiresOnUtc;
    }
    components.push(component);
  }
  return components;
}

// A balance is expired when its own expiry has passed, or when every component
// that still holds something has expired (the `claude-api` shape: some credit
// lapsed, some did not, so the item is not called expired).
function balanceExpired(row, now) {
  const own = expiryTime(row.expiresOnUtc);
  if (own !== null && now > own) return true;
  if (!Array.isArray(row.components)) return false;
  const live = row.components.filter((entry) => entry && typeof entry === 'object'
    && finiteNumber(entry.amount) !== null && entry.amount > 0);
  if (live.length === 0) return false;
  return live.every((entry) => {
    const at = expiryTime(entry.expiresOnUtc);
    return at !== null && now > at;
  });
}

function isStale(row, feedFetchedAt, now, autoStaleMs, receivedAt = now) {
  const observed = isoTime(row.updatedAt);
  if (observed === null || Date.parse(observed) > Math.min(now, receivedAt) + 120_000) return true;
  if (row.source != null && ![...AUTO_SOURCES, 'verified'].includes(row.source)) return true;
  if (row.source === 'verified') return true;
  if (row.freshUntil != null && (isoTime(row.freshUntil) === null || Date.parse(row.freshUntil) <= now)) return true;
  if (feedFetchedAt !== null && now - Date.parse(feedFetchedAt) >= autoStaleMs) return true;
  return now - Date.parse(observed) >= observationLimit(row, autoStaleMs);
}

function observedAtOf(row, feedFetchedAt) {
  return isoTime(row.updatedAt);
}

function normalizeNestedPiGoogle(raw, providerId, now, piGoogleRow) {
  let accountId = null;
  if (providerId === ULTRA_PRIMARY_ID) {
    accountId = 'ultra';
  } else {
    const m = ULTRA_PEER_RE.exec(providerId);
    if (m) accountId = `ultra${m[1]}`;
  }
  if (!accountId) return null;

  let entry = raw && typeof raw === 'object' && !Array.isArray(raw) ? raw : null;
  let poolSource = entry;
  if (!entry && piGoogleRow && piGoogleRow.available === true && Array.isArray(piGoogleRow.accounts)) {
    const matched = piGoogleRow.accounts.find((a) => a && typeof a === 'object' && a.id === accountId);
    if (matched) {
      entry = matched;
      poolSource = piGoogleRow;
    }
  }
  if (!entry) return null;
  const id = typeof entry.id === 'string' ? entry.id.trim() : '';
  if (id !== accountId || !PI_GOOGLE_ACCOUNT_ID_RE.test(id)) return null;
  const state = typeof entry.state === 'string' && PI_GOOGLE_ACCOUNT_STATES.includes(entry.state) ? entry.state : null;
  if (state === null) return null;
  const freshUntil = entry.freshUntil == null ? (poolSource?.freshUntil == null ? null : isoTime(poolSource.freshUntil)) : isoTime(entry.freshUntil);
  if (freshUntil !== null && Date.parse(freshUntil) <= now) return null;
  const updatedAt = isoTime(entry.updatedAt ?? poolSource?.updatedAt);
  if (updatedAt !== null && (Date.parse(updatedAt) > now + 120_000 || now - Date.parse(updatedAt) >= 10 * 60 * 1000)) return null;

  const perAccountCap = Math.trunc(finiteNumber(entry.perAccountCap ?? poolSource?.perAccountCap, { min: 1, max: 64 }) ?? 3);
  const activeSessions = Math.trunc(finiteNumber(entry.activeSessions, { min: 0, max: 256 }) ?? 0);
  const cooldownUntil = entry.cooldownUntil == null ? null : isoTime(entry.cooldownUntil);
  const cooldownKind = typeof entry.cooldownKind === 'string' && PI_GOOGLE_COOLDOWN_KINDS.includes(entry.cooldownKind)
    ? entry.cooldownKind
    : null;
  const cooldownReason = typeof entry.cooldownReason === 'string' && PI_GOOGLE_REASONS.includes(entry.cooldownReason)
    ? entry.cooldownReason
    : null;
  const poolState = typeof poolSource?.poolState === 'string' && PI_GOOGLE_POOL_STATES.includes(poolSource.poolState)
    ? poolSource.poolState
    : null;
  const fallbackActive = poolSource?.fallbackActive === true;
  const fallbackProvider = fallbackActive && poolSource?.fallbackProvider === 'antigravity' ? 'antigravity' : null;
  const fallbackAvailable = typeof poolSource?.fallbackAvailable === 'boolean' ? poolSource.fallbackAvailable : null;
  return {
    id,
    label: piGoogleAccountLabel(id),
    state,
    signedIn: entry.signedIn === true,
    ready: entry.ready === true,
    activeSessions,
    perAccountCap,
    cooldownUntil,
    cooldownKind,
    cooldownReason,
    ...(poolState ? { poolState } : {}),
    fallbackProvider,
    fallbackActive,
    fallbackAvailable,
    meterAvailable: false,
    ...(updatedAt ? { updatedAt } : {}),
  };
}

function quotaItem(row, provider, context) {
  const windows = normalizeWindows(row);
  if (!windows || windows.length === 0) {
    return unavailableItem({ ...baseOf(provider), reason: 'fetch_failed' });
  }
  const binding = windows.reduce((lowest, window) => (
    window.remainingPercent < lowest.remainingPercent ? window : lowest
  ));
  const expired = binding.resetsAt !== null && Date.parse(binding.resetsAt) <= context.now;
  const detail = { windows };
  if (provider.id === 'xcode-cloud' || provider.id === 'grok-build-vm') {
    const observed = isoTime(row.observedAt);
    if (observed && Date.parse(observed) <= context.now) detail.buildObservedAt = observed;
    if (provider.id === 'xcode-cloud' && typeof row.estimated === 'boolean') detail.buildEstimated = row.estimated;
    if (provider.id === 'grok-build-vm') {
      const additional = finiteNumber(row.additionalUsageUsd);
      if (additional !== null) {
        detail.additionalUsageUsd = additional;
        const spendTime = isoTime(row.additionalObservedAt);
        if (spendTime && Date.parse(spendTime) <= context.now) detail.additionalObservedAt = spendTime;
      }
    }
  }
  if (provider.id === 'claude') {
    const fableWeekly = normalizeFableWeekly(row.fableWeekly, context.now);
    if (fableWeekly !== null) detail.fableWeekly = fableWeekly;
  }
  if (provider.group === GOOGLE_AI_PRO.id) {
    const thirdPartyWindows = normalizeThirdPartyWindows(row.thirdPartyWindows, context.now);
    if (thirdPartyWindows.length > 0) {
      detail.thirdPartyWindows = thirdPartyWindows;
      if (typeof row.active3p === 'boolean') detail.active3p = row.active3p;
    }
    const piGoogle = normalizeNestedPiGoogle(row.piGoogle, provider.id, context.now, context.piGoogleRow);
    if (piGoogle !== null) detail.piGoogle = piGoogle;
  }
  if (row.source === 'verified') detail.sourceKind = 'verified';
  const extraCredits = finiteNumber(row.credits?.remaining);
  const creditsTime = isoTime(row.credits?.updatedAt);
  if (extraCredits !== null && creditsTime !== null && Date.parse(creditsTime) <= Math.min(context.now, context.receivedAt) + 120_000 &&
      context.now - Date.parse(creditsTime) < context.autoStaleMs) {
    detail.credits = { remaining: extraCredits, updatedAt: creditsTime };
  }
  return availableItem({
    ...baseOf(provider),
    value: binding.remainingPercent,
    observedAt: observedAtOf(row, context.fetchedAt),
    stale: isStale(row, context.fetchedAt, context.now, context.autoStaleMs, context.receivedAt),
    expired,
    detail,
  });
}

// A billing page can read below zero: an unpaid balance is still the balance.
function confirmedBalanceItem(balance, provider, now) {
  const amount = finiteNumber(balance.amount, { min: Number.MIN_SAFE_INTEGER });
  const confirmedAt = isoTime(balance.confirmedAt);
  if (amount === null || confirmedAt === null) return unavailableItem({ ...baseOf(provider), unit: 'usd', reason: 'not_auto' });
  const detail = { sourceKind: 'verified', currency: 'USD' };
  // What the balance counts down from (its level after the last top-up), when
  // the proxy has seen one; without it the row draws no scale.
  const granted = finiteNumber(balance.grantedAmount);
  if (granted !== null && granted > 0) detail.grantedAmount = granted;
  // Credit that lapses on a date the billing page names: the day is shown,
  // and past it the balance no longer stands.
  const expiresAt = typeof balance.expiresOnUtc === 'string' ? expiryTime(balance.expiresOnUtc) : null;
  if (expiresAt !== null) detail.expiresOnUtc = balance.expiresOnUtc;
  return availableItem({ ...baseOf(provider), unit: 'usd', value: amount, observedAt: confirmedAt, stale: false,
    expired: expiresAt !== null && now > expiresAt, detail });
}

function balanceItem(row, provider, context) {
  const currency = row.currency === 'JPY' ? 'JPY' : row.currency === 'USD' ? 'USD' : null;
  const amount = finiteNumber(row.amount);
  const expired = balanceExpired(row, context.now);
  const base = { ...baseOf(provider), unit: currency === 'JPY' ? 'jpy' : 'usd' };
  if (amount === null) {
    // A row that carries no balance field at all is a provider that publishes
    // usage only: there is no automatic balance to read, so the item reports
    // `not_auto` rather than a failed read. The cost item for the same provider
    // stays an amount used and is never copied here.
    const reason = row.amount === undefined ? 'not_auto' : 'fetch_failed';
    return unavailableItem({ ...base, reason, expired });
  }
  const detail = {};
  if (row.source === 'verified') detail.sourceKind = 'verified';
  if (currency !== null) detail.currency = currency;
  for (const key of ['usd', 'monthlyRemainingPercent']) {
    const value = finiteNumber(row[key], { max: key === 'monthlyRemainingPercent' ? 100 : Number.MAX_SAFE_INTEGER });
    if (value !== null) detail[key] = value;
  }
  const granted = finiteNumber(row.grantedAmount);
  if (granted !== null && granted > 0) detail.grantedAmount = granted;
  const components = normalizeComponents(row);
  if (components.length > 0) detail.components = components;
  if (typeof row.expiresOnUtc === 'string' && expiryTime(row.expiresOnUtc) !== null) {
    detail.expiresOnUtc = row.expiresOnUtc;
  }
  return availableItem({
    ...base,
    value: amount,
    observedAt: observedAtOf(row, context.fetchedAt),
    stale: isStale(row, context.fetchedAt, context.now, context.autoStaleMs, context.receivedAt),
    expired,
    detail,
  });
}

function creditsItem(row, provider, context) {
  const remaining = finiteNumber(row.remaining);
  const expiresAt = expiryTime(row.expiresOnUtc);
  const expired = expiresAt !== null && context.now > expiresAt;
  if (remaining === null) {
    return unavailableItem({ ...baseOf(provider), reason: 'fetch_failed', expired });
  }
  const detail = {};
  if (row.source === 'verified') detail.sourceKind = 'verified';
  if (row.unit === 'AI credits' || row.unit === 'Flow credits') detail.creditUnit = row.unit;
  if (typeof row.expiresOnUtc === 'string' && expiryTime(row.expiresOnUtc) !== null) detail.expiresOnUtc = row.expiresOnUtc;
  const renewsAt = isoTime(row.renewsAt);
  if (renewsAt !== null) detail.renewsAt = renewsAt;
  for (const key of ['grantedAmount', 'monthlyGrantedAmount', 'dailyRemaining', 'dailyGrantedAmount', 'fallbackAiCredits']) {
    const value = finiteNumber(row[key]);
    if (value !== null) detail[key] = value;
  }
  return availableItem({
    ...baseOf(provider),
    value: remaining,
    observedAt: observedAtOf(row, context.fetchedAt),
    stale: isStale(row, context.fetchedAt, context.now, context.autoStaleMs, context.receivedAt),
    expired,
    detail,
  });
}

function recordedUsageItem(row, provider, context) {
  const recorded = row.recordedUsage;
  const input = finiteNumber(recorded?.inputTokens);
  const output = finiteNumber(recorded?.outputTokens);
  if (!recorded || typeof recorded !== 'object' || input === null || output === null) {
    return unavailableItem({ ...baseOf(provider), reason: 'fetch_failed' });
  }
  const startedAt = isoTime(recorded.startedAt);
  const lastRecordedAt = isoTime(recorded.lastRecordedAt);
  const span = startedAt !== null && lastRecordedAt !== null
    ? Date.parse(lastRecordedAt) - Date.parse(startedAt)
    : 0;
  const periodDays = Math.max(1, Math.ceil(span / (24 * 60 * 60 * 1000)));
  return availableItem({
    ...baseOf(provider),
    value: round(input + output, 0),
    observedAt: observedAtOf(row, context.fetchedAt),
    stale: isStale(row, context.fetchedAt, context.now, context.autoStaleMs, context.receivedAt),
    detail: {
      periodDays,
      recordedCostUsd: finiteNumber(recorded.costUsd),
      recordedRequestCount: finiteNumber(recorded.requestCount),
      lastRecordedAt,
      models: [{
        model: safeText(recorded.model, 64) ?? 'recorded-calls',
        inputTokens: input,
        outputTokens: output,
      }],
    },
  });
}

function costItem(row, provider, context) {
  const amount = finiteNumber(row[provider.period === 'today' ? 'todayAmount' : 'monthAmount']);
  const expectedLag = provider.id === 'claude-api' ? 'typical-5m' : 'undisclosed';
  if (amount === null || row.sourceLag !== expectedLag || row.periodTimezone !== 'UTC' || row.currency !== 'USD') {
    return unavailableItem({ ...baseOf(provider), reason: 'freshness_unknown' });
  }
  return availableItem({ ...baseOf(provider), value: amount,
    observedAt: observedAtOf(row, context.fetchedAt),
    detail: { sourceLag: expectedLag, periodTimezone: 'UTC' } });
}

function piGoogleAccountLabel(accountId) {
  return accountId === 'ultra' ? 'AI Ultra' : `AI Ultra ${accountId.slice(5)}`;
}

function statusItem(row, provider, context) {
  if (provider.id !== 'pi-google') {
    return unavailableItem({ ...baseOf(provider), reason: 'unsupported' });
  }
  const poolState = typeof row.poolState === 'string' && PI_GOOGLE_POOL_STATES.includes(row.poolState)
    ? row.poolState
    : null;
  if (poolState === null) {
    return unavailableItem({ ...baseOf(provider), reason: 'fetch_failed' });
  }
  const perAccountCap = finiteNumber(row.perAccountCap, { min: 1, max: 64 }) ?? 3;
  const maxConcurrent = finiteNumber(row.maxConcurrent, { min: perAccountCap, max: 256 }) ?? 6;
  const accounts = [];
  const seenAccountIds = new Set();
  for (const entry of Array.isArray(row.accounts) ? row.accounts.slice(0, 16) : []) {
    if (!entry || typeof entry !== 'object' || Array.isArray(entry)) continue;
    const id = typeof entry.id === 'string' ? entry.id.trim() : '';
    if (!PI_GOOGLE_ACCOUNT_ID_RE.test(id) || seenAccountIds.has(id)) continue;
    const state = typeof entry.state === 'string' && PI_GOOGLE_ACCOUNT_STATES.includes(entry.state)
      ? entry.state
      : null;
    if (state === null) continue;
    seenAccountIds.add(id);
    const activeSessions = Math.trunc(finiteNumber(entry.activeSessions, { min: 0, max: 256 }) ?? 0);
    const cap = Math.trunc(finiteNumber(entry.perAccountCap, { min: 1, max: 64 }) ?? perAccountCap);
    const cooldownUntil = entry.cooldownUntil == null ? null : isoTime(entry.cooldownUntil);
    const cooldownKind = typeof entry.cooldownKind === 'string' && PI_GOOGLE_COOLDOWN_KINDS.includes(entry.cooldownKind)
      ? entry.cooldownKind
      : null;
    const cooldownReason = typeof entry.cooldownReason === 'string' && PI_GOOGLE_REASONS.includes(entry.cooldownReason)
      ? entry.cooldownReason
      : null;
    accounts.push({
      id,
      label: piGoogleAccountLabel(id),
      state,
      signedIn: entry.signedIn === true,
      ready: entry.ready === true,
      activeSessions,
      perAccountCap: cap,
      cooldownUntil,
      cooldownKind,
      cooldownReason,
    });
  }
  const activeSessions = Math.trunc(
    finiteNumber(row.activeTotal, { min: 0, max: 512 })
      ?? accounts.reduce((sum, acct) => sum + acct.activeSessions, 0),
  );
  const concurrencyCap = Math.trunc(finiteNumber(row.concurrencyCap, { min: 0, max: 512 }) ?? 0);
  const availableSlots = Math.trunc(finiteNumber(row.availableSlots, { min: 0, max: 512 }) ?? 0);
  const activeAccount = typeof row.activeAccount === 'string' && PI_GOOGLE_ACCOUNT_ID_RE.test(row.activeAccount)
    ? row.activeAccount
    : null;
  const fallbackActive = row.fallbackActive === true;
  const fallbackProvider = fallbackActive && row.fallbackProvider === 'antigravity' ? 'antigravity' : null;
  const fallbackAvailable = typeof row.fallbackAvailable === 'boolean' ? row.fallbackAvailable : null;
  const resetsAt = row.resetsAt == null ? null : isoTime(row.resetsAt);
  const reasonCode = typeof row.reason === 'string' && PI_GOOGLE_REASONS.includes(row.reason)
    ? row.reason
    : null;

  const detail = {
    sourceKind: 'pi-google-pool',
    status: poolState,
    ...(reasonCode ? { reasonCode } : {}),
    activeAccount,
    fallbackProvider,
    fallbackActive,
    fallbackAvailable,
    activeSessions,
    maxConcurrent: Math.trunc(maxConcurrent),
    concurrencyCap,
    perAccountCap: Math.trunc(perAccountCap),
    availableSlots,
    resetsAt,
    meterAvailable: false,
    accounts,
  };
  return availableItem({
    ...baseOf(provider),
    value: activeSessions,
    observedAt: observedAtOf(row, context.fetchedAt),
    stale: isStale(row, context.fetchedAt, context.now, context.autoStaleMs, context.receivedAt),
    expired: false,
    detail,
  });
}

// Muse's signed-out account (`needs_owner_login`) is a sign-in to make, like any
// expired sign-in; every other unknown reason is a failed read.
function unavailableReason(reason, provider) {
  if (provider.group === MUSE.id && reason === 'needs_owner_login') return 'auth_required';
  return ['not_configured', 'auth_required', 'not_auto', 'freshness_unknown', 'fetch_failed'].includes(reason) ? reason : 'fetch_failed';
}

function itemFromRow(row, provider, context) {
  if (row.available !== true) {
    return unavailableItem({
      ...baseOf(provider),
      reason: unavailableReason(row.reason, provider),
      expired: provider.kind === 'balance' || provider.kind === 'unitCredits'
        ? balanceExpired(row, context.now)
        : false,
    });
  }
  switch (provider.kind) {
    case 'quota': return quotaItem(row, provider, context);
    case 'balance': return balanceItem(row, provider, context);
    case 'unitCredits': return creditsItem(row, provider, context);
    case 'usage': return recordedUsageItem(row, provider, context);
    case 'cost': return costItem(row, provider, context);
    case 'status': return statusItem(row, provider, context);
    default: return unavailableItem({ ...baseOf(provider), reason: 'unsupported' });
  }
}

function validateFeed(raw, now, receivedAt) {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) throw new UsageFeedError('invalid_feed');
  if (raw.version !== USAGE_FEED_VERSION) throw new UsageFeedError('invalid_version');
  if (raw.stale === true) throw new UsageFeedError('stale_feed');
  if (!Array.isArray(raw.providers) || raw.providers.length > MAX_PROVIDERS) {
    throw new UsageFeedError('invalid_providers');
  }
  const fetchedAt = isoTime(raw.fetchedAt);
  if (fetchedAt === null) throw new UsageFeedError('invalid_fetched_at');
  if (Date.parse(fetchedAt) > Math.min(now, receivedAt) + 120_000) throw new UsageFeedError('fetched_at_in_future');
  return fetchedAt;
}

function ultraPeerSpec(id) {
  if (typeof id !== 'string') return null;
  if (id === 'google-ai-pro-sub4') {
    return { index: Number.MAX_SAFE_INTEGER, provider: {
      id, label: 'Google AI Pro Sub4', kind: 'quota', group: GOOGLE_AI_PRO.id,
      groupName: GOOGLE_AI_PRO.name, optional: true,
    } };
  }
  const match = ULTRA_PEER_RE.exec(id);
  if (!match) return null;
  const index = Number(match[1]);
  return {
    index,
    provider: {
      id,
      label: `Google AI Ultra ${index}`,
      kind: 'quota',
      group: GOOGLE_AI_PRO.id,
      groupName: GOOGLE_AI_PRO.name,
      optional: true,
    },
  };
}

function selectUnifiedMuseRow(rows) {
  if (!rows.length) return null;
  return rows.find((r) => r.active === true && r.available === true)
    ?? rows.find((r) => r.available === true)
    ?? rows.find((r) => r.active === true)
    ?? rows.find((r) => r.id === 'muse' || r.id === 'muse-Muse1')
    ?? rows[0];
}

export function usageItemsFromFeed(raw, { now = Date.now(), receivedAt = now, observationAnchors = new Map(), autoStaleMs = resolveUsageAutoStaleMs() } = {}) {
  receivedAt = Math.min(receivedAt ?? now, now);
  const fetchedAt = validateFeed(raw, now, receivedAt);
  const byId = new Map();
  const museRows = [];
  const seenMuseIds = new Set();
  const ultraPeers = [];
  const benefitPeers = new Map();
  const seenBenefitPeers = new Set();
  for (const entry of raw.providers) {
    if (!entry || typeof entry !== 'object' || Array.isArray(entry)) throw new UsageFeedError('invalid_provider');
    const benefitPeer = benefitsPeerSpec(entry.id);
    if (benefitPeer) {
      if (seenBenefitPeers.has(benefitPeer.id)) throw new UsageFeedError('duplicate_provider');
      seenBenefitPeers.add(benefitPeer.id);
      if (entry.kind === 'benefits') benefitPeers.set(benefitPeer.id, { spec: benefitPeer, row: entry });
      continue;
    }
    if (entry.id === MUSE.id || (typeof entry.id === 'string' && entry.id.startsWith('muse-'))) {
      if (seenMuseIds.has(entry.id)) throw new UsageFeedError('duplicate_provider');
      seenMuseIds.add(entry.id);
      museRows.push(entry);
      continue;
    }
    let provider = USAGE_PROVIDERS.find((candidate) => candidate.id === entry.id);
    let peer = null;
    if (!provider) {
      peer = ultraPeerSpec(entry.id);
      provider = peer?.provider;
    }
    if (!provider) continue;
    if (byId.has(provider.id)) throw new UsageFeedError('duplicate_provider');
    byId.set(provider.id, entry);
    if (peer) ultraPeers.push(peer);
  }
  const unifiedMuse = selectUnifiedMuseRow(museRows);
  if (unifiedMuse) byId.set(MUSE.id, unifiedMuse);
  ultraPeers.sort((a, b) => a.index - b.index);
  const orderedProviders = [];
  for (const provider of USAGE_PROVIDERS) {
    const listed = provider.hideUnlessAvailable
      ? byId.get(provider.id)?.available === true
      : !provider.optional || byId.has(provider.id);
    if (listed) orderedProviders.push(provider);
    if (provider.id === ULTRA_PRIMARY_ID) {
      for (const peer of ultraPeers) orderedProviders.push(peer.provider);
    }
  }
  const autoLimit = Math.min(autoStaleMs, 10 * 60 * 1000);
  const benefits = raw.providers.find((entry) => entry?.id === BENEFITS.id && entry?.kind === 'benefits');
  return [
    ...orderedProviders
      .map((provider) => withActive(itemForProvider(provider), provider, byId.get(provider.id))),
    ...benefitItems(benefits, now),
    ...[...benefitPeers.values()]
      .sort((a, b) => a.spec.index - b.spec.index)
      .flatMap(({ spec, row }) => benefitItems(row, now, spec)),
  ];

  function itemForProvider(provider) {
    const row = byId.get(provider.id);
    if (!row) return unavailableItem({ ...baseOf(provider), reason: 'fetch_failed' });
    if (provider.kind === 'balance' && row.balance) return confirmedBalanceItem(row.balance, provider, now);
    const prior = observationAnchors.get(provider.id);
    const rowReceivedAt = prior?.observedAt === Date.parse(row.updatedAt) ? Math.min(prior.receivedAt, receivedAt) : receivedAt;
    const context = { now, fetchedAt, receivedAt: rowReceivedAt, autoStaleMs: autoLimit, piGoogleRow: byId.get('pi-google') ?? null };
    if (row.available === true && (isStale(row, fetchedAt, now, context.autoStaleMs, context.receivedAt) ||
        now - context.receivedAt >= context.autoStaleMs)) {
      return unavailableItem({ ...baseOf(provider), reason: row.source === 'verified' ? 'not_auto' : 'fetch_failed' });
    }
    const item = itemFromRow(row, provider, context);
    if (item.availability === 'available' && (item.stale || item.expired ||
        item.detail?.windows?.some((window) => window.resetsAt !== null && Date.parse(window.resetsAt) <= now))) {
      return unavailableItem({ ...baseOf(provider), reason: 'fetch_failed' });
    }
    // usage-meters/usage-proxy.py normalize() intentionally omits source for
    // ordinary CodexBar live rows; inventory/collector/usage.ts also supplies
    // live for them. Manual credit rows explicitly carry source: verified.
    // The raw /widget response has no row.fetchedAt.
    const source = row.source ?? 'live';
    if (item.availability === 'available' && AUTO_SOURCES.includes(source)) {
      const updated = isoTime(row.updatedAt);
      if (updated !== null && Date.parse(updated) <= Math.min(now, context.receivedAt) + 120_000) {
        item.detail ??= {};
        const deadline = Math.min(Date.parse(updated) + observationLimit(row, context.autoStaleMs), Date.parse(fetchedAt) + context.autoStaleMs,
          context.receivedAt + context.autoStaleMs,
          row.freshUntil == null ? Infinity : Date.parse(row.freshUntil));
        item.detail.freshUntil = new Date(deadline).toISOString();
      }
    }
    return item;
  }
}
