// Polls staff Hermes profile SQLite transcripts (read-only) for profiles not
// paired to the local Hortensia relay (e.g. laa-cto, laa-cpo, laa-cso on
// push.milim.dev) and dispatches owner-facing staff.message pushes via
// Bridge's single notifyOwner egress.

import { existsSync, readFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { createJsonFile } from '../routes/state-file.mjs';
import { resolveStateDir } from '../config.mjs';

const DEFAULT_ROSTER = '/Users/laa/hq/roles/roster.yaml';
const DEFAULT_LOCAL_RELAYS = Object.freeze([
  'mac-mini.tailc9b8e7.ts.net',
  'mac-mini.tailc9b8e7.ts.net:9443',
  '127.0.0.1',
  'localhost',
]);
const FALLBACK_STAFF = Object.freeze([
  { profile: 'laa-cmo', name: 'Flora' },
  { profile: 'laa-cfo', name: 'Morgan' },
  { profile: 'laa-cpo', name: 'Kepler' },
  { profile: 'laa-cto', name: 'Ada' },
  { profile: 'laa-clo', name: 'Solon' },
  { profile: 'laa-cso', name: 'Talos' },
  { profile: 'laa-design', name: 'Iris' },
  { profile: 'laa-researcher', name: 'Fermi' },
  { profile: 'laa-reviewer', name: 'Veritas' },
  { profile: 'laa-argus', name: 'Argus' },
  { profile: 'laa-cro', name: 'Shannon' },
]);
const SILENT_CONTENT = /^(?:NO_REPLY|HEARTBEAT_OK|SILENT|\[silent\]|\[System:|\[Cron job)/iu;
const EXCLUDED_DISPLAY_KINDS = new Set(['internal_notification', 'failed_turn', 'silent', 'hidden']);

export function isLocalRelay(relayUrl, localHosts = DEFAULT_LOCAL_RELAYS) {
  if (typeof relayUrl !== 'string' || !relayUrl.trim()) return false;
  try {
    const parsed = new URL(relayUrl.trim());
    const allowed = new Set(localHosts);
    return allowed.has(parsed.host) || allowed.has(parsed.hostname);
  } catch {
    return false;
  }
}

function readRelayUrl(pushConfigPath) {
  if (!existsSync(pushConfigPath)) return null;
  try {
    const parsed = JSON.parse(readFileSync(pushConfigPath, 'utf8'));
    // Read ONLY relay_url metadata; never inspect or retain credential/e2e fields.
    return typeof parsed?.relay_url === 'string' && parsed.relay_url.trim() ? parsed.relay_url.trim() : null;
  } catch {
    return null;
  }
}

export function loadStaffProfiles(rosterFile = DEFAULT_ROSTER) {
  if (!rosterFile || !existsSync(rosterFile)) return [...FALLBACK_STAFF];
  try {
    const text = readFileSync(rosterFile, 'utf8');
    const list = [];
    let inRoles = false;
    let current = null;
    for (const line of text.split(/\r?\n/)) {
      if (!inRoles) {
        inRoles = /^roles:[ \t]*(?:#.*)?$/.test(line);
        continue;
      }
      if (/^[^\s#]/.test(line)) break;
      const id = /^  - id: ([a-z][a-z0-9_-]*)[ \t]*(?:#.*)?$/.exec(line)?.[1];
      if (line.startsWith('  - ')) {
        current = id ? { id, profile: `laa-${id}`, name: id, status: null } : null;
        if (current) list.push(current);
      } else if (current) {
        const name = /^    name:[ \t]*([^#]+?)[ \t]*(?:#.*)?$/.exec(line)?.[1]?.trim();
        if (name) current.name = name;
        const status = /^    status:[ \t]*([^#]+?)[ \t]*(?:#.*)?$/.exec(line)?.[1]?.trim();
        if (status) current.status = status;
      }
    }
    const filtered = list.filter((row) => row.profile !== 'laa-monet' && row.status !== 'internal');
    return filtered.length ? filtered.map(({ profile, name }) => ({ profile, name })) : [...FALLBACK_STAFF];
  } catch {
    return [...FALLBACK_STAFF];
  }
}

function normalizeStaffProfiles(staffProfiles, rosterFile) {
  if (!staffProfiles) return loadStaffProfiles(rosterFile);
  if (Array.isArray(staffProfiles)) {
    return staffProfiles.map((item) => (typeof item === 'string'
      ? { profile: item, name: item }
      : { profile: item.profile, name: item.name || item.profile }));
  }
  return Object.entries(staffProfiles).map(([profile, name]) => ({ profile, name: name || profile }));
}

function formatPreview(content, max = 160) {
  const clean = String(content ?? '').replace(/\s+/gu, ' ').trim();
  if (!clean || SILENT_CONTENT.test(clean)) return null;
  const chars = [...clean];
  return chars.length > max ? `${chars.slice(0, max - 1).join('')}…` : clean;
}

export function createStaffMessageNotifier({
  stateDir = resolveStateDir(),
  profilesDir = join(homedir(), '.hermes', 'profiles'),
  rosterFile = DEFAULT_ROSTER,
  staffProfiles = null,
  localRelays = DEFAULT_LOCAL_RELAYS,
  notify,
  now = () => Date.now(),
  log = null,
} = {}) {
  if (typeof notify !== 'function') throw new TypeError('notify is required');
  const cursorFile = createJsonFile({
    file: join(stateDir, 'staff-push-cursor.json'),
    schema: 1,
    initial: () => ({ initializedAt: Math.floor(now() / 1000), profiles: {} }),
  });

  function ensureCursor(profile, db) {
    const current = cursorFile.read();
    if (current.profiles?.[profile]) return current.profiles[profile];
    const initTs = Number.isFinite(current.initializedAt) ? current.initializedAt : now() / 1000;
    const row = db.prepare('SELECT COALESCE(MAX(id), 0) AS maxId FROM messages WHERE timestamp <= ?').get(initTs);
    const baseline = { lastTimestamp: initTs, lastId: Number(row?.maxId ?? 0) };
    cursorFile.mutate((doc) => {
      doc.initializedAt ??= initTs;
      doc.profiles ??= {};
      doc.profiles[profile] ??= baseline;
    });
    return baseline;
  }

  async function pollProfile({ profile, name }) {
    if (!profile || profile === 'laa-monet') return { skipped: 'monet' };
    const profileDir = join(profilesDir, profile);
    const relayUrl = readRelayUrl(join(profileDir, 'conduit-push.json'));
    if (isLocalRelay(relayUrl, localRelays)) return { skipped: 'local_relay' };

    const dbPath = join(profileDir, 'state.db');
    if (!existsSync(dbPath)) return { skipped: 'no_db' };

    let db;
    let cursor;
    let rows = [];
    try {
      db = new DatabaseSync(dbPath, { readOnly: true });
      cursor = ensureCursor(profile, db);
      rows = db.prepare(`
        SELECT m.id, m.session_id, m.role, m.content, m.display_kind, m.timestamp,
               s.source, s.title, s.archived, s.hidden, s.model_config
        FROM messages m
        JOIN sessions s ON s.id = m.session_id
        WHERE m.role = 'assistant'
          AND m.content IS NOT NULL
          AND trim(m.content) <> ''
          AND s.source IN ('desktop', 'chat')
          AND coalesce(s.archived, 0) = 0
          AND coalesce(s.hidden, 0) = 0
          AND coalesce(s.title, '') <> 'Bot Chat'
          AND coalesce(s.title, '') NOT LIKE '試験｜%'
          AND (m.timestamp > ? OR (m.timestamp = ? AND m.id > ?))
        ORDER BY m.timestamp ASC, m.id ASC
        LIMIT 100
      `).all(cursor.lastTimestamp, cursor.lastTimestamp, cursor.lastId);
    } catch {
      log?.({ level: 'warn', event: 'staff_messages_db_unreadable', profile });
      return { skipped: 'db_unreadable' };
    } finally {
      try { db?.close(); } catch { /* ignore */ }
    }

    let sent = 0;
    let nextTs = cursor.lastTimestamp;
    let nextId = cursor.lastId;
    for (const row of rows) {
      let delegated = false;
      if (row.model_config) {
        try {
          delegated = JSON.parse(row.model_config)?._delegate_from != null;
        } catch { /* non-JSON config is not delegated */ }
      }
      const displayKind = typeof row.display_kind === 'string' ? row.display_kind.trim() : '';
      const preview = (!delegated && !EXCLUDED_DISPLAY_KINDS.has(displayKind)) ? formatPreview(row.content) : null;
      if (preview) {
        try {
          await notify({
            kind: 'staff.message',
            title: String(name || profile).slice(0, 120),
            body: preview,
            deepLink: `laa://chat/${profile}`,
            dedupeKey: `staff.msg:${profile}:${row.session_id}:${row.id}`,
            meta: { staff: profile, sessionId: String(row.session_id) },
          });
          sent += 1;
        } catch {
          break;
        }
      }
      nextTs = Number(row.timestamp);
      nextId = Number(row.id);
    }
    if (nextTs !== cursor.lastTimestamp || nextId !== cursor.lastId) {
      cursorFile.mutate((doc) => {
        doc.profiles ??= {};
        doc.profiles[profile] = { lastTimestamp: nextTs, lastId: nextId };
      });
    }
    return { sent };
  }

  let running = null;
  async function poll() {
    if (running) return running;
    running = (async () => {
      const profiles = normalizeStaffProfiles(staffProfiles, rosterFile);
      const results = {};
      for (const entry of profiles) {
        results[entry.profile] = await pollProfile(entry);
      }
      return results;
    })().finally(() => { running = null; });
    return running;
  }

  return {
    poll,
    cursorFile: cursorFile.file,
  };
}
