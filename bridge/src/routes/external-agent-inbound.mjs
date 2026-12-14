// Fail-closed inbound message & trigger route for standalone external personal agents
// (ChatGPT Dots, Muse, Mythos) into Hortensia All Staff.
//
// Design invariants (owner directive 2026-12-14, Talos boundary):
// 1. Standalone apps remain outside Hortensia (no picker/roster bloat).
// 2. Strict source allowlist (`dots`, `muse`, `mythos`) with explicit source badge
//    and untrusted-external-data framing (`untrustedExternalOutput: true`,
//    `writebackAllowed: false`, `autoTriggerAllowed: false`).
// 3. Fail-closed secret, PII, private-path, trading-order, local-URL, and release-notice
//    rejection (never auto-redacts and forwards; returns 422 without echoing secrets).
// 4. Multi-layer loop prevention: neutralizes all `@mentions` (`@Monet` -> `＠Monet`),
//    rejects echoed inbound/cron/internal/handoff-slip markers, and delivers strictly
//    with `noMentions: true` / `wakeAgent: false`.
// 5. Persistent deduplication (`externalId` + content hash) and per-source / global
//    rate limits + cooldowns so external agents can never flood All Staff.

import { createHash } from 'node:crypto';
import { isIP } from 'node:net';
import { join } from 'node:path';
import { authenticate, hasScope } from '../auth.mjs';
import { BridgeError, badRequest } from '../errors.mjs';
import { isReleaseDeliveryNotice } from '../notify/audience.mjs';
import { isJstNightQuiet } from '../notify/proactive.mjs';
import { monetAuthorizer } from './monet.mjs';
import { createJsonFile, parseObjectBody } from './state-file.mjs';

export const EXTERNAL_AGENT_SOURCES = Object.freeze(['dots', 'muse', 'mythos']);

export const SOURCE_LABELS = Object.freeze({
  dots: 'Dots（独立アプリ）',
  muse: 'Muse（独立アプリ）',
  mythos: 'Mythos（独立アプリ）',
});

export const DEFAULT_INBOUND_LIMITS = Object.freeze({
  perSourceCooldownMs: 60_000,
  perSourceMaxPerHour: 6,
  globalMaxPerHour: 12,
  hourWindowMs: 3600_000,
  externalIdDedupeMs: 7 * 86400_000,
  contentDedupeMs: 6 * 3600_000,
  maxRecords: 200,
  maxSuppressions: 200,
  nightStartHourJst: 22,
  nightEndHourJst: 7,
});

const EXTERNAL_ID_RE = /^[A-Za-z0-9._:-]{4,120}$/;
const CHANNEL_RE = /^[A-Za-z0-9._:-]{1,64}$/;
const CATEGORY_RE = /^[a-z][a-z0-9_-]{1,40}$/;
const ALLOWED_BODY_KEYS = new Set([
  'source',
  'externalId',
  'title',
  'body',
  'channel',
  'category',
  'urls',
  'occurredAt',
  'meta',
]);

const MAX_TITLE_CHARS = 100;
const MAX_BODY_CHARS = 1800;
const MAX_URLS = 5;
const MAX_URL_CHARS = 500;

const DROP_CTRL_RE = /[\p{Cc}\p{Cf}\p{Co}\p{Cs}\p{Zl}\p{Zp}]/gu;
const MENTION_RE = /(^|[^\w＠@])[@＠]([A-Za-z0-9_.-]{1,40}|Monet|Ada|Iris|Talos|Argus|Fermi|Shannon|Morgan|Veritas|Flora|Kepler|Solon|all|everyone|here)/giu;
const PUBLIC_SNOWFLAKE_URL_RE = /https:\/\/(?:www\.)?(?:x|twitter)\.com\/[A-Za-z0-9_]{1,15}\/status\/\d{15,20}\b/gi;

// Fail-closed secret, PII, private-path, and trading-execution rules (aligned with
// hq/harness/dots/public_research_pack.py & hq/harness/muse/muse_egress.py).
const SECURITY_BLOCK_PATTERNS = Object.freeze([
  ['secret_reference', /op:\/\//i],
  ['private_key', /-----BEGIN\s+[A-Z0-9 ]*PRIVATE KEY-----/],
  [
    'api_token',
    /(?<![A-Za-z0-9])(?:sk-(?:ant-|proj-)?[A-Za-z0-9_-]{16,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|lin_api_[A-Za-z0-9_-]{12,}|xox[abprs]-[A-Za-z0-9-]{10,}|AKIA[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{35}|ya29\.[0-9A-Za-z_-]{20,})/,
  ],
  ['bearer_token', /\bBearer\s+[A-Za-z0-9._~+/-]{16,}/i],
  ['jwt', /\beyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}/],
  ['credential_assignment', /[\w-]*(?:password|passwd|secret|token|api[_-]?key|private[_-]?key)\s*[:=]\s*\S+/i],
  ['private_path', /\/Users\/laa\/Brain|Brain\/(?:Memory|Personal|Inbox|Journal|Sources|Owner|CFO|Private)\b|hq\/owner|hq\/roles\/CFO|dev\/journal|\.env\b|1password/i],
  ['private_domain_term', /freee|実口座|口座残高|リアル口座|発注指示|注文執行|秘密鍵|個人情報|パスワード|機密情報|Exness\s*口座|MT5\s*ログイン/i],
  ['pii_email', /\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b/],
  ['pii_long_number', /(?<!\d)(?:\d[ -]?){12,19}(?!\d)/],
]);

// Loop / echo / internal-relay rejection rules.
const LOOP_BLOCK_PATTERNS = Object.freeze([
  ['inbound_echo_marker', /【外部エージェント受信｜|\[LAA-INBOUND-ECHO\]/u],
  ['cron_header_marker', /\[Cron job\s+"[^"]*"\s+report:/i],
  ['internal_relay_marker', /\[OUT-OF-BAND USER MESSAGE|\[laa-internal\]|\[monet-inbox\]|\[session-return\]|Sessionからの報告|monet_followup_unacked|session\.returned|monet-relay/i],
]);
const SLIP_RESULT_RE = /^RESULT:\s*(?:done|partial|blocked)\b/m;
const SLIP_FIELD_RE = /^(?:REQUEST|CHANGED|VERIFIED|RESIDUAL|NEEDS_OWNER):/m;

const AUTH_QUERY_KEYS = new Set([
  'token', 'access_token', 'id_token', 'refresh_token', 'key', 'api_key', 'apikey',
  'sig', 'signature', 'secret', 'auth', 'password', 'passwd', 'code', 'session', 'session_id',
  'x-amz-signature', 'x-amz-credential', 'x-goog-signature',
]);
const LOCAL_HOST_SUFFIXES = ['.local', '.localhost', '.internal', '.intranet', '.lan', '.home', '.home.arpa', '.corp', '.ts.net'];

function isPrivateOrLocalIp(host) {
  const clean = host.replace(/^\[|\]$/g, '');
  const version = isIP(clean);
  if (!version) return false;
  if (version === 4) {
    const parts = clean.split('.').map(Number);
    const [a, b] = parts;
    if (a === 10 || a === 127 || a === 0) return true;
    if (a === 169 && b === 254) return true;
    if (a === 172 && b >= 16 && b <= 31) return true;
    if (a === 192 && b === 168) return true;
    if (a === 100 && b >= 64 && b <= 127) return true; // CGNAT / Tailscale
    if (a >= 224) return true; // multicast/reserved
    return false;
  }
  const lower = clean.toLowerCase();
  return lower === '::1'
    || lower === '::'
    || lower.startsWith('fc')
    || lower.startsWith('fd')
    || lower.startsWith('fe80')
    || lower.startsWith('ff')
    || lower.startsWith('::ffff:');
}

export function validatePublicHttpsUrl(raw) {
  if (typeof raw !== 'string') return { ok: false, code: 'invalid_url', reason: 'URL must be a string' };
  const trimmed = raw.trim();
  if (!trimmed || trimmed.length > MAX_URL_CHARS) {
    return { ok: false, code: 'invalid_url', reason: 'URL length out of bounds' };
  }
  let parsed;
  try {
    parsed = new URL(trimmed);
  } catch {
    return { ok: false, code: 'invalid_url', reason: 'URL is malformed' };
  }
  if (parsed.protocol !== 'https:') {
    return { ok: false, code: 'non_https_url', reason: 'Only https:// URLs are permitted' };
  }
  if (parsed.username || parsed.password) {
    return { ok: false, code: 'auth_url', reason: 'Credentials in URL are rejected' };
  }
  const host = (parsed.hostname || '').toLowerCase().replace(/\.$/, '');
  if (!host || !host.includes('.') || host === 'localhost' || LOCAL_HOST_SUFFIXES.some((s) => host.endsWith(s)) || isPrivateOrLocalIp(host)) {
    return { ok: false, code: 'local_url', reason: 'Local or private network URLs are rejected' };
  }
  for (const key of parsed.searchParams.keys()) {
    if (AUTH_QUERY_KEYS.has(key.toLowerCase())) {
      return { ok: false, code: 'auth_url', reason: 'Signed/authenticated query parameters are rejected' };
    }
  }
  return { ok: true, url: parsed.toString() };
}

export function sanitizeInboundText(value, maxChars, { preserveNewlines = true } = {}) {
  const raw = String(value ?? '').normalize('NFKC');
  const lines = preserveNewlines ? raw.replace(/\r\n?/g, '\n').split('\n') : [raw];
  const cleanedLines = lines.map((line) => {
    let out = line
      .replace(DROP_CTRL_RE, ' ')
      .replace(/```+/g, '′′′')
      .replace(/[<>]/g, '')
      .replace(MENTION_RE, '$1＠$2');
    out = out.replace(/[ \t]+/g, ' ').trim();
    return out;
  });
  let joined = preserveNewlines
    ? cleanedLines.join('\n').replace(/\n{3,}/g, '\n\n').trim()
    : cleanedLines.join(' ').replace(/\s+/g, ' ').trim();
  const chars = [...joined];
  if (chars.length > maxChars) {
    joined = `${chars.slice(0, Math.max(1, maxChars - 1)).join('').trimEnd()}…`;
  }
  return joined;
}

export function validateInboundSecurity({ title, body, urls = [] }) {
  const combined = `${title || ''}\n${body || ''}`;

  for (const [code, re] of LOOP_BLOCK_PATTERNS) {
    if (re.test(combined)) {
      return { ok: false, code, reason: `loop_guard:${code}` };
    }
  }
  if (SLIP_RESULT_RE.test(combined) && SLIP_FIELD_RE.test(combined)) {
    return { ok: false, code: 'raw_handoff_slip', reason: 'loop_guard:raw_handoff_slip' };
  }
  if (isReleaseDeliveryNotice({ title, body })) {
    return { ok: false, code: 'release_notice_disallowed', reason: 'release_notice_disallowed_in_all_staff' };
  }

  for (const [code, re] of SECURITY_BLOCK_PATTERNS) {
    const target = code === 'pii_long_number'
      ? combined.replace(PUBLIC_SNOWFLAKE_URL_RE, 'https://x.com/status')
      : combined;
    if (re.test(target)) {
      return { ok: false, code, reason: `security_guard:${code}` };
    }
  }

  if (!Array.isArray(urls) || urls.length > MAX_URLS) {
    return { ok: false, code: 'urls_invalid', reason: `urls must be an array of at most ${MAX_URLS} public https URLs` };
  }
  const cleanUrls = [];
  for (const item of urls) {
    const check = validatePublicHttpsUrl(item);
    if (!check.ok) {
      return { ok: false, code: check.code, reason: `url_guard:${check.code}` };
    }
    if (!cleanUrls.includes(check.url)) cleanUrls.push(check.url);
  }
  return { ok: true, urls: cleanUrls };
}

export function formatInboundAllStaffMessage({ source, title, body, category = null, urls = [] }) {
  const label = SOURCE_LABELS[source] ?? source;
  const header = `【外部エージェント受信｜${label}】${title}`;
  const framing = category
    ? `（外部出力・未検証データ・種別:${category}｜自動実行・自動転送なし）`
    : '（外部出力・未検証データ｜自動実行・自動転送なし）';
  const sections = [`${header}\n${framing}`, body];
  if (Array.isArray(urls) && urls.length > 0) {
    sections.push(`参考URL:\n${urls.map((u) => `・${u}`).join('\n')}`);
  }
  return {
    title: `${label}｜${title}`.slice(0, 80),
    body: sections.join('\n\n'),
  };
}

export function computeInboundContentHash({ source, title, body }) {
  const normalized = `${source}|${title}|${body}`.replace(/\s+/g, ' ').trim();
  return createHash('sha256').update(normalized, 'utf8').digest('hex');
}

export function createExternalAgentInboundService({
  dir,
  now = () => Date.now(),
  limits = {},
  notify = null,
  log = null,
} = {}) {
  const cfg = { ...DEFAULT_INBOUND_LIMITS, ...limits };
  const retentionMs = Math.max(cfg.externalIdDedupeMs, cfg.contentDedupeMs, cfg.hourWindowMs, cfg.perSourceCooldownMs);
  const state = createJsonFile({
    file: join(dir, 'external-agent-inbound.json'),
    schema: 1,
    initial: () => ({ items: [], suppressions: [] }),
  });

  function prune(doc, time) {
    doc.items = Array.isArray(doc.items)
      ? doc.items.filter((row) => row && Number.isFinite(row.atMs) && time - row.atMs < retentionMs).slice(-cfg.maxRecords)
      : [];
    doc.suppressions = Array.isArray(doc.suppressions)
      ? doc.suppressions.slice(-cfg.maxSuppressions)
      : [];
  }

  function recordSuppression(doc, { at, source, externalId, reason }) {
    doc.suppressions.push({
      at,
      source: String(source || '').slice(0, 24),
      externalId: String(externalId || '').slice(0, 80),
      reason: String(reason || '').slice(0, 80),
    });
    if (doc.suppressions.length > cfg.maxSuppressions) {
      doc.suppressions = doc.suppressions.slice(-cfg.maxSuppressions);
    }
  }

  async function ingest(payload, { callerKind = 'monet' } = {}) {
    if (!payload || typeof payload !== 'object' || Array.isArray(payload)) {
      throw badRequest('payload_invalid', 'request body must be a JSON object');
    }
    if (Object.keys(payload).some((k) => !ALLOWED_BODY_KEYS.has(k))) {
      throw badRequest('payload_invalid', 'unexpected field in external agent inbound request');
    }

    const source = typeof payload.source === 'string' ? payload.source.trim().toLowerCase() : '';
    if (!EXTERNAL_AGENT_SOURCES.includes(source)) {
      throw badRequest('inbound_source_invalid', `source must be one of: ${EXTERNAL_AGENT_SOURCES.join(', ')}`);
    }

    const externalId = typeof payload.externalId === 'string' ? payload.externalId.trim() : '';
    if (!EXTERNAL_ID_RE.test(externalId)) {
      throw badRequest('inbound_external_id_invalid', 'externalId must be 4..120 chars of [A-Za-z0-9._:-]');
    }

    const channel = payload.channel === undefined || payload.channel === null
      ? 'default'
      : (typeof payload.channel === 'string' ? payload.channel.trim() : '');
    if (!CHANNEL_RE.test(channel)) {
      throw badRequest('inbound_channel_invalid', 'channel must be 1..64 chars of [A-Za-z0-9._:-]');
    }

    let category = null;
    if (payload.category !== undefined && payload.category !== null && payload.category !== '') {
      if (typeof payload.category !== 'string' || !CATEGORY_RE.test(payload.category.trim().toLowerCase())) {
        throw badRequest('inbound_category_invalid', 'category must be 2..41 lowercase identifier chars');
      }
      category = payload.category.trim().toLowerCase();
    }

    if (typeof payload.title !== 'string' || !payload.title.trim()) {
      throw badRequest('inbound_title_invalid', 'title must be non-empty text');
    }
    if (typeof payload.body !== 'string' || !payload.body.trim()) {
      throw badRequest('inbound_body_invalid', 'body must be non-empty text');
    }
    if (payload.meta !== undefined && (payload.meta === null || typeof payload.meta !== 'object' || Array.isArray(payload.meta))) {
      throw badRequest('inbound_meta_invalid', 'meta must be an object when supplied');
    }

    const rawUrls = payload.urls === undefined ? [] : payload.urls;
    const time = now();
    const at = new Date(time).toISOString();

    // Fail-closed security & loop validation BEFORE sanitization can mask offending markers.
    const secCheck = validateInboundSecurity({
      title: payload.title,
      body: payload.body,
      urls: rawUrls,
    });
    if (!secCheck.ok) {
      state.mutate((doc) => {
        prune(doc, time);
        recordSuppression(doc, { at, source, externalId, reason: secCheck.reason });
      });
      log?.({ level: 'warn', event: 'external_inbound_rejected', source, code: secCheck.code });
      throw new BridgeError(422, 'inbound_security_rejected', `外部エージェント入力を安全境界で拒否しました（${secCheck.code}）。`);
    }

    const cleanTitle = sanitizeInboundText(payload.title, MAX_TITLE_CHARS, { preserveNewlines: false });
    const cleanBody = sanitizeInboundText(payload.body, MAX_BODY_CHARS, { preserveNewlines: true });
    if (!cleanTitle || !cleanBody) {
      throw badRequest('inbound_empty_after_sanitize', 'title and body must remain non-empty after sanitization');
    }

    const noteKey = `ext:${source}:${externalId}`;
    const contentHash = computeInboundContentHash({ source, title: cleanTitle, body: cleanBody });
    const recordId = `inb_${createHash('sha256').update(noteKey, 'utf8').digest('hex').slice(0, 16)}`;
    const reservationId = `${recordId}:${time}:${Math.random().toString(16).slice(2, 10)}`;

    const gate = state.mutate((doc) => {
      prune(doc, time);
      const dupExt = doc.items.find((row) => row.noteKey === noteKey && time - row.atMs < cfg.externalIdDedupeMs);
      if (dupExt) {
        recordSuppression(doc, { at, source, externalId, reason: 'duplicate_external_id' });
        return { action: 'duplicate', reason: 'duplicate_external_id', existing: dupExt };
      }
      const dupContent = doc.items.find((row) => row.contentHash === contentHash && time - row.atMs < cfg.contentDedupeMs);
      if (dupContent) {
        recordSuppression(doc, { at, source, externalId, reason: 'duplicate_content' });
        return { action: 'duplicate', reason: 'duplicate_content', existing: dupContent };
      }

      const inHour = doc.items.filter((row) => time - row.atMs < cfg.hourWindowMs);
      if (inHour.length >= cfg.globalMaxPerHour) {
        const oldest = inHour[0]?.atMs ?? time;
        const retryAfterSec = Math.max(1, Math.ceil((oldest + cfg.hourWindowMs - time) / 1000));
        recordSuppression(doc, { at, source, externalId, reason: 'global_hourly_cap' });
        return { action: 'rate_limited', reason: 'global_hourly_cap', retryAfterSec };
      }

      const sourceInHour = inHour.filter((row) => row.source === source);
      if (sourceInHour.length >= cfg.perSourceMaxPerHour) {
        const oldest = sourceInHour[0]?.atMs ?? time;
        const retryAfterSec = Math.max(1, Math.ceil((oldest + cfg.hourWindowMs - time) / 1000));
        recordSuppression(doc, { at, source, externalId, reason: 'source_hourly_cap' });
        return { action: 'rate_limited', reason: 'source_hourly_cap', retryAfterSec };
      }

      let lastSource = null;
      for (let i = doc.items.length - 1; i >= 0; i -= 1) {
        if (doc.items[i].source === source) {
          lastSource = doc.items[i];
          break;
        }
      }
      if (lastSource && time - lastSource.atMs < cfg.perSourceCooldownMs) {
        const retryAfterSec = Math.max(1, Math.ceil((lastSource.atMs + cfg.perSourceCooldownMs - time) / 1000));
        recordSuppression(doc, { at, source, externalId, reason: 'source_cooldown' });
        return { action: 'rate_limited', reason: 'source_cooldown', retryAfterSec };
      }

      const entry = {
        id: recordId,
        noteKey,
        source,
        sourceLabel: SOURCE_LABELS[source],
        externalId,
        channel,
        category,
        title: cleanTitle,
        contentHash,
        urlCount: secCheck.urls.length,
        at,
        atMs: time,
        callerKind,
        untrustedExternalOutput: true,
        writebackAllowed: false,
        autoTriggerAllowed: false,
        loopGuarded: true,
        deliveryStatus: 'delivering',
        reservationId,
      };
      doc.items.push(entry);
      return { action: 'deliver', entry };
    });

    if (gate.action === 'duplicate') {
      return {
        status: 200,
        data: {
          accepted: false,
          duplicate: true,
          reason: gate.reason,
          id: gate.existing.id,
          noteKey: gate.existing.noteKey,
          source,
          externalId,
          targetGroup: 'all-staff',
        },
      };
    }

    if (gate.action === 'rate_limited') {
      return {
        status: 429,
        headers: { 'retry-after': String(gate.retryAfterSec) },
        data: {
          accepted: false,
          rateLimited: true,
          reason: gate.reason,
          retryAfterSec: gate.retryAfterSec,
          source,
          externalId,
        },
      };
    }

    const formatted = formatInboundAllStaffMessage({
      source,
      title: cleanTitle,
      body: cleanBody,
      category,
      urls: secCheck.urls,
    });
    const inNight = isJstNightQuiet(time, cfg);
    const pushLevel = inNight ? 'quiet' : 'alert';

    // Bridge obeys the All Staff egress boundary (all-staff-egress-audit.test.mjs):
    // Bridge never writes directly into All Staff chat; it validates, rate-limits,
    // deduplicates, sends the single authenticated push via `notify`, and returns
    // the gated `formattedTitle`/`formattedBody`/`noteKey` to the trusted caller.
    let pushResult = null;
    if (typeof notify === 'function') {
      try {
        pushResult = await notify({
          kind: 'all.staff',
          title: formatted.title.slice(0, 120),
          body: cleanBody.slice(0, 240),
          deepLink: 'laa://chat/all-staff',
          dedupeKey: `ext.inbound:${source}:${externalId}`,
          level: pushLevel,
          occurredAt: time,
          meta: {
            allStaff: true,
            externalSource: source,
            externalId,
          },
        });
      } catch {
        pushResult = { delivered: false, reason: 'push_exception' };
      }
    }

    state.mutate((doc) => {
      const row = (doc.items ?? []).find((item) => item.reservationId === reservationId);
      if (row) {
        delete row.reservationId;
        row.deliveryStatus = 'accepted';
        row.pushDelivered = pushResult?.delivered === true;
        row.pushLevel = pushLevel;
      }
    });

    log?.({ level: 'info', event: 'external_inbound_accepted', source, id: recordId });

    return {
      status: 201,
      data: {
        accepted: true,
        duplicate: false,
        id: recordId,
        noteKey,
        source,
        sourceLabel: SOURCE_LABELS[source],
        externalId,
        channel,
        category,
        targetGroup: 'all-staff',
        speaker: 'laa-monet',
        sourceKind: 'external_agent',
        noMentions: true,
        wakeAgent: false,
        untrustedExternalOutput: true,
        writebackAllowed: false,
        autoTriggerAllowed: false,
        formattedTitle: formatted.title,
        formattedBody: formatted.body,
        delivery: {
          push: pushResult,
          pushLevel,
        },
      },
    };
  }

  function status() {
    const time = now();
    const doc = state.read();
    const items = Array.isArray(doc.items) ? doc.items : [];
    const suppressions = Array.isArray(doc.suppressions) ? doc.suppressions : [];
    const inHour = items.filter((row) => row && Number.isFinite(row.atMs) && time - row.atMs < cfg.hourWindowMs);
    const bySourceInHour = Object.fromEntries(
      EXTERNAL_AGENT_SOURCES.map((src) => [src, inHour.filter((row) => row.source === src).length]),
    );
    return {
      schema: 'laa.external-agent-inbound.v1',
      targetGroup: 'all-staff',
      allowedSources: [...EXTERNAL_AGENT_SOURCES],
      limits: {
        perSourceCooldownMs: cfg.perSourceCooldownMs,
        perSourceMaxPerHour: cfg.perSourceMaxPerHour,
        globalMaxPerHour: cfg.globalMaxPerHour,
        externalIdDedupeMs: cfg.externalIdDedupeMs,
        contentDedupeMs: cfg.contentDedupeMs,
      },
      usage: {
        globalInHour: inHour.length,
        bySourceInHour,
        totalStored: items.length,
        recentSuppressions: suppressions.length,
      },
      recent: items.slice(-20).reverse().map(({ reservationId: _r, ...row }) => row),
      suppressions: suppressions.slice(-20).reverse(),
    };
  }

  return {
    file: state.file,
    ingest,
    status,
  };
}

function makeDualAuthorizer({ deviceStore, tokenHash, onDeviceAuth = null }) {
  const checkMonet = monetAuthorizer(tokenHash);
  return (req, { scope }) => {
    const authHeader = req.headers.authorization;
    if (typeof authHeader !== 'string' || !authHeader.trim()) {
      throw new BridgeError(401, 'unauthenticated', 'Bearer token is required');
    }
    try {
      const monetCaller = checkMonet(req);
      return { callerKind: 'monet', monetCaller, device: null };
    } catch {
      // Fall through to paired device auth.
    }
    if (!deviceStore) {
      throw new BridgeError(401, 'invalid_token', 'token is not recognised');
    }
    const auth = authenticate(deviceStore.read(), authHeader);
    if (auth.reason === 'missing') throw new BridgeError(401, 'unauthenticated', 'Bearer token is required');
    if (auth.reason === 'invalid_token') throw new BridgeError(401, 'invalid_token', 'token is not recognised');
    if (auth.reason === 'token_revoked') throw new BridgeError(401, 'token_revoked', 'device has been revoked');
    onDeviceAuth?.(auth.device);
    if (scope && !hasScope(auth.device, scope)) {
      throw new BridgeError(403, 'insufficient_scope', `device is missing scope ${scope}`);
    }
    return { callerKind: 'owner', monetCaller: null, device: auth.device };
  };
}

export function createExternalAgentInboundRoutes({
  service,
  deviceStore = null,
  onDeviceAuth = null,
  tokenHash = null,
} = {}) {
  const authorize = makeDualAuthorizer({ deviceStore, tokenHash, onDeviceAuth });
  return [
    {
      method: 'GET',
      path: '/v1/inbound/all-staff',
      auth: false,
      handler: ({ req }) => {
        authorize(req, { scope: 'sessions:read' });
        return { status: 200, data: service.status() };
      },
    },
    {
      method: 'POST',
      path: '/v1/inbound/all-staff',
      auth: false,
      bodyLimit: 16_384,
      handler: async ({ req, rawBody }) => {
        const caller = authorize(req, { scope: 'sessions:write' });
        const body = parseObjectBody(rawBody);
        return service.ingest(body, { callerKind: caller.callerKind });
      },
    },
  ];
}
