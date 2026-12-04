// All Staff owner-message intake: reads the owner's verbatim All Staff messages from
// Monet's Hermes conversation store and splits each into its bullet items, so every
// item is recorded 1:1 (new follow-up, link to an existing one, or an explicit
// "no action" reason) instead of being paraphrased into a vague bundle or lost when
// Monet's turn is interrupted or the owner sends several messages in a burst.
//
// The Hermes conversation store is read read-only. Its row ids change when a
// conversation is compacted, so a message is identified by `message_uid`, and its
// text comes from the earliest row carrying that uid (the original, before the
// group prefix and multimodal re-encoding added by compaction).

import { existsSync, readFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join, resolve } from 'node:path';

export const MESSAGE_UID = /^[0-9a-f]{32}$/;
// Intake starts with messages from this instant: older history is not backfilled
// into Monet's turns (it was triaged by hand when this guard shipped).
export const INTAKE_FLOOR_ISO = '2026-12-04T00:00:00+09:00';
export const INTAKE_LOOKBACK_MS = 3 * 24 * 60 * 60 * 1000;
export const ALL_STAFF_GROUP_ID = 'all-staff';
export const MAX_OWNER_ITEMS = 30;
const MAX_ITEM_BYTES = 4096;
const MAX_MESSAGE_BYTES = 8192;
const MAX_SCAN_ROWS = 2000;

const BULLET = /^\s*(?:[・•●○◦▪■□◆◇＊*]|[-‐–—](?=\s)|(?:\d{1,2}|[０-９]{1,2})[.)．）、](?!\d)|[①-⑳]|[（(](?:\d{1,2}|[０-９]{1,2})[)）])\s*/u;
const OUT_OF_BAND = /^\[OUT-OF-BAND USER MESSAGE[^\]]*\]\s*\n?([\s\S]*?)\n?\[\/OUT-OF-BAND USER MESSAGE\]\s*$/u;
const SYSTEM_PREFIXES = ['[CONTEXT COMPACTION', '[IMPORTANT:', '[Cron job ', '[SYSTEM', '[LAA intake guard'];
const NON_OWNER_META = ['completion_note', 'conduit_cron_report', 'laa_rotation_handoff', 'laa_rotation_pointer', 'laa_rotation_previous'];
// The app's own hand-off of an existing Request List item (buildAllStaffHandoffMessage).
const HANDOFF_PREFIX = '【依頼一覧から';

export function resolveHermesRoot(env = process.env) {
  return env.LAA_HERMES_ROOT ? resolve(env.LAA_HERMES_ROOT) : join(homedir(), '.hermes');
}

function truncateBytes(text, maxBytes) {
  if (Buffer.byteLength(text, 'utf8') <= maxBytes) return text;
  let out = '';
  for (const ch of text) {
    if (Buffer.byteLength(out + ch, 'utf8') > maxBytes - 3) break;
    out += ch;
  }
  return `${out}…`;
}

export function decodeContent(raw) {
  if (typeof raw !== 'string') return '';
  if (!raw.startsWith('\u0000json:')) return raw;
  try {
    const parts = JSON.parse(raw.slice(6));
    if (!Array.isArray(parts)) return '';
    return parts.map((part) => {
      if (typeof part === 'string') return part;
      if (part && typeof part === 'object' && typeof part.text === 'string') return part.text;
      if (part && typeof part === 'object' && /image/.test(String(part.type ?? ''))) return '[image]';
      return '';
    }).filter(Boolean).join('\n');
  } catch {
    return '';
  }
}

function stripGroupPrefix(text) {
  const lines = text.split('\n');
  while (lines.length && /^\[(?:LAAグループ|議長ルール)/u.test(lines[0].trim())) lines.shift();
  return lines.join('\n');
}

function parseMeta(raw) {
  if (!raw || typeof raw !== 'string') return {};
  try {
    const value = JSON.parse(raw);
    return value && typeof value === 'object' && !Array.isArray(value) ? value : {};
  } catch {
    return {};
  }
}

// The owner's own words in one stored user row, or null when the row is not an
// owner message (compaction summary, cron report, rotation note, system notice).
export function ownerTextFromRow({ content, displayKind = null, displayMetadata = null }) {
  if (displayKind && displayKind !== 'steer') return null;
  const meta = typeof displayMetadata === 'string' ? parseMeta(displayMetadata) : (displayMetadata ?? {});
  if (NON_OWNER_META.some((key) => key in meta)) return null;
  let text = stripGroupPrefix(decodeContent(content)).trim();
  const oob = OUT_OF_BAND.exec(text);
  if (oob) text = oob[1].trim();
  else if (displayKind === 'steer' && text.startsWith('[OUT-OF-BAND')) return null;
  if (SYSTEM_PREFIXES.some((prefix) => text.startsWith(prefix))) return null;
  // A guard notice Hermes folded into the same stored message is not the owner's text.
  return text.split('\n[LAA intake guard]')[0].trimEnd();
}

// Split one owner message into its items. Each bullet (・, -, 1., ①, …) starts an
// item and its following plain lines continue it; text before the first bullet is
// an item of its own (it may hold a request, and an explicit "none" costs one flag).
export function splitOwnerItems(text) {
  const clean = typeof text === 'string' ? text.replace(/\r\n?/g, '\n').trim() : '';
  if (!clean) return [{ index: 1, text: '' }];
  const lines = clean.split('\n');
  if (!lines.some((line) => BULLET.test(line) && line.replace(BULLET, '').trim())) {
    return [{ index: 1, text: truncateBytes(clean, MAX_ITEM_BYTES) }];
  }
  const items = [];
  let current = null;
  for (const line of lines) {
    if (BULLET.test(line) && line.replace(BULLET, '').trim()) {
      current = [line.trim()];
      items.push(current);
    } else if (current) {
      current.push(line.trimEnd());
    } else if (line.trim()) {
      if (!items.length) items.push([]);
      items[0].push(line.trimEnd());
    }
  }
  const texts = items.map((parts) => parts.join('\n').trim()).filter(Boolean);
  if (texts.length > MAX_OWNER_ITEMS) {
    const head = texts.slice(0, MAX_OWNER_ITEMS - 1);
    head.push(texts.slice(MAX_OWNER_ITEMS - 1).join('\n'));
    return head.map((item, i) => ({ index: i + 1, text: truncateBytes(item, MAX_ITEM_BYTES) }));
  }
  return texts.map((item, i) => ({ index: i + 1, text: truncateBytes(item, MAX_ITEM_BYTES) }));
}

export function allStaffSessionId(root) {
  try {
    const registry = JSON.parse(readFileSync(join(root, 'laa-groups.json'), 'utf8'));
    const group = (registry?.groups ?? []).find((g) => g?.id === ALL_STAFF_GROUP_ID);
    return typeof group?.session_id === 'string' && group.session_id ? group.session_id : null;
  } catch {
    return null;
  }
}

async function openDatabase(path) {
  const { DatabaseSync } = await import('node:sqlite');
  return new DatabaseSync(path, { readOnly: true });
}

// The owner's All Staff messages since `sinceMs`, oldest first. Returns [] when the
// Hermes store or the All Staff conversation does not exist (fresh lane, tests).
// A compaction copy re-inserted after `sinceMs` does not bring an older message back:
// the window applies to the message's first row.
export async function readAllStaffOwnerMessages({ root = resolveHermesRoot(), sinceMs, sessionId = null } = {}) {
  const sid = sessionId ?? allStaffSessionId(root);
  const dbPath = join(root, 'profiles', 'laa-monet', 'state.db');
  if (!sid || !existsSync(dbPath)) return [];
  const db = await openDatabase(dbPath);
  try {
    const rows = db.prepare(`
      SELECT m.id AS id, m.message_uid AS uid, m.content AS content, m.timestamp AS ts,
             m.display_kind AS kind, m.display_metadata AS meta
        FROM messages m
        JOIN (SELECT message_uid, MIN(id) AS first_id FROM messages
               WHERE session_id = ? AND role = 'user' AND message_uid IN (
                 SELECT message_uid FROM messages
                  WHERE session_id = ? AND role = 'user' AND message_uid IS NOT NULL AND timestamp >= ?)
               GROUP BY message_uid) f ON f.first_id = m.id
       WHERE m.timestamp >= ?
       ORDER BY m.id ASC LIMIT ${MAX_SCAN_ROWS}`).all(sid, sid, sinceMs / 1000, sinceMs / 1000);
    const out = [];
    for (const row of rows) {
      if (!MESSAGE_UID.test(String(row.uid ?? ''))) continue;
      const text = ownerTextFromRow({ content: row.content, displayKind: row.kind, displayMetadata: row.meta });
      if (text === null) continue;
      const meta = parseMeta(row.meta);
      out.push({
        uid: row.uid,
        rowId: Number(row.id),
        receivedAt: new Date(Number(row.ts) * 1000).toISOString(),
        text: truncateBytes(text, MAX_MESSAGE_BYTES),
        steer: row.kind === 'steer',
        stockItemId: typeof meta.laa_stock_item === 'string' ? meta.laa_stock_item : null,
        handoff: text.startsWith(HANDOFF_PREFIX),
      });
    }
    return out;
  } finally {
    db.close();
  }
}

// The start of the intake window: the configured baseline (or an explicit --since),
// never before the floor and never more than the lookback ago.
export function intakeSinceMs(doc, nowMs) {
  const floor = Date.parse(INTAKE_FLOOR_ISO);
  const configured = Date.parse(doc?.intakeSince ?? '');
  return Math.max(floor, Number.isFinite(configured) ? configured : floor, nowMs - INTAKE_LOOKBACK_MS);
}

// Owner messages that have no intake record. The app's own Request List hand-offs
// are already tied to their item and never count.
export function pendingIntake(messages, intake = {}) {
  return messages
    .filter((message) => !message.handoff && !intake?.[message.uid])
    .map((message) => ({ ...message, items: splitOwnerItems(message.text) }));
}
