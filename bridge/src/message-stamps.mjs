// The owner's stamps on chat replies: several emoji per reply, each switched on
// and off on its own (owner, 2026-12-04: "いろんなアイコンをスタンプできるように").
//
// Hermes keeps one reaction per author per row (`message.react`, Tapback rules)
// and that store belongs to upstream Hermes, so the full set lives here, keyed
// by the Hermes profile that owns the row and the row's durable `messages.id`.
// The app still mirrors the newest stamp into Hermes, so the agent hears about
// it on the next turn and older clients keep showing one reaction.
//
// A row with no record here has never been stamped through this store: the app
// shows Hermes' own user reaction for it (a 👍 from before this change). The
// first toggle on such a row passes that reaction as `seed`, so the legacy mark
// is carried over instead of being lost. A record with an empty list means "the
// owner took every stamp off", which must not fall back to the legacy reaction.

import { join } from 'node:path';
import { badRequest } from './errors.mjs';
import { createJsonFile } from './routes/state-file.mjs';

const SCHEMA = 1;
/// Rows kept per profile; the oldest-touched fall off first.
export const ROWS_PER_PROFILE = 5000;
/// Distinct stamps one reply can hold.
export const STAMPS_PER_ROW = 24;
const PROFILE_PATTERN = /^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/;
const MAX_EMOJI_BYTES = 64;

export function normalizeEmoji(value) {
  if (typeof value !== 'string') return null;
  const emoji = value.trim();
  if (emoji === '' || Buffer.byteLength(emoji) > MAX_EMOJI_BYTES || /[\u0000-\u001f\u007f]/.test(emoji)) return null;
  // One grapheme: a stamp is one picture, not a sentence.
  const segments = [...new Intl.Segmenter(undefined, { granularity: 'grapheme' }).segment(emoji)];
  return segments.length === 1 ? emoji : null;
}

export function parseProfile(value) {
  return typeof value === 'string' && PROFILE_PATTERN.test(value) ? value : null;
}

export function parseRowId(value) {
  const text = String(value ?? '');
  if (!/^[1-9][0-9]{0,15}$/.test(text)) return null;
  const rowId = Number(text);
  return Number.isSafeInteger(rowId) ? rowId : null;
}

function validRow(row) {
  return row && typeof row === 'object' && Array.isArray(row.stamps)
    && row.stamps.every((s) => s && typeof s === 'object' && normalizeEmoji(s.emoji) === s.emoji && Number.isFinite(s.at));
}

export function createMessageStampStore({ dir, file = join(dir, 'message-stamps.json'), now = () => Date.now(), rowsPerProfile = ROWS_PER_PROFILE } = {}) {
  const state = createJsonFile({ file, schema: SCHEMA, initial: () => ({ profiles: {} }) });

  function rowsOf(doc, profile) {
    const rows = doc.profiles?.[profile];
    return rows && typeof rows === 'object' && !Array.isArray(rows) ? rows : {};
  }

  function view(rows) {
    const out = {};
    for (const [rowId, row] of Object.entries(rows)) {
      if (!validRow(row)) continue;
      out[rowId] = row.stamps.map(({ emoji, at }) => ({ emoji, at }));
    }
    return out;
  }

  return {
    file,
    /// Every stamped row of one profile: `{ "<rowId>": [{emoji, at}] }`.
    list(profile) {
      const name = parseProfile(profile);
      if (!name) throw badRequest('message_stamps_invalid', 'profile is invalid');
      return { profile: name, rows: view(rowsOf(state.read(), name)) };
    },
    /// Turns one stamp on or off and answers the row's whole list. `seed` is
    /// the row's Hermes user reaction, used only when the row has no record yet.
    toggle({ profile, rowId, body }) {
      const name = parseProfile(profile);
      const row = parseRowId(rowId);
      const emoji = normalizeEmoji(body?.emoji);
      const on = body?.on;
      const seed = body?.seed === undefined ? [] : body.seed;
      if (!name || !row || !emoji || typeof on !== 'boolean' || !Array.isArray(seed)
        || seed.length > STAMPS_PER_ROW || !seed.every((s) => normalizeEmoji(s) === s)
        || Object.keys(body).some((k) => !['emoji', 'on', 'seed'].includes(k))) {
        throw badRequest('message_stamps_invalid', 'スタンプの内容を確認してください。');
      }
      return state.mutate((doc) => {
        doc.profiles ??= {};
        const rows = doc.profiles[name] && typeof doc.profiles[name] === 'object' ? doc.profiles[name] : {};
        const key = String(row);
        const at = now() / 1000;
        const existing = validRow(rows[key]) ? rows[key].stamps : seed.map((s) => ({ emoji: s, at }));
        let stamps = existing.filter((s, i) => existing.findIndex((t) => t.emoji === s.emoji) === i);
        const has = stamps.some((s) => s.emoji === emoji);
        if (on && !has) {
          if (stamps.length >= STAMPS_PER_ROW) throw badRequest('message_stamps_full', 'これ以上スタンプを付けられません。');
          stamps = [...stamps, { emoji, at }];
        } else if (!on && has) {
          stamps = stamps.filter((s) => s.emoji !== emoji);
        }
        // Re-inserting moves the row to the newest end for pruning.
        delete rows[key];
        rows[key] = { stamps, updatedAt: at };
        const keys = Object.keys(rows);
        if (keys.length > rowsPerProfile) {
          const byAge = keys.sort((a, b) => (rows[a].updatedAt ?? 0) - (rows[b].updatedAt ?? 0));
          for (const old of byAge.slice(0, keys.length - rowsPerProfile)) delete rows[old];
        }
        doc.profiles[name] = rows;
        return { profile: name, rowId: row, stamps: stamps.map(({ emoji: e, at: t }) => ({ emoji: e, at: t })) };
      });
    },
  };
}
