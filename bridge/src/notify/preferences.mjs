import { join } from 'node:path';
import { createJsonFile } from '../routes/state-file.mjs';
import { resolveStateDir } from '../config.mjs';
import { badRequest } from '../errors.mjs';
import { PROACTIVE_ALLOWED_TOPICS } from './audience.mjs';
// Fixed 5-category notification allowlist (owner directives 2026-12-07 & 2026-12-13 fup_c941dc5b30dd):
// 1) All Staff (real-time high-signal alerts + chat, push ON),
// 2) Routine (定期実行: separate from All Staff; filtered actionable routine summaries push ON by default,
//    with JST 22:00-07:00 non-failure runs delivered passively; owner can switch to quiet/off anytime),
// 3) Decision Board (判断ボード, unmutable),
// 4) Calendar Events (カレンダー予定),
// 5) Atelier Deliverable Completion (Atelier依頼完成).
export const DEFAULT_KINDS = Object.freeze({
  all_staff: 'alert',
  routine: 'alert',
  decision: 'alert',
  calendar: 'alert',
  atelier: 'alert',
});
const LEGACY_KEYS = new Set(['question', 'approval', 'error', 'finished', 'report', 'proactive', 'staff', 'task']);
const SCHEMA = 1;
const validLevels = (v) => ['alert', 'quiet', 'off'].includes(v);
const validKinds = (kinds) => kinds && typeof kinds === 'object' && !Array.isArray(kinds)
  && Object.entries(kinds).every(([k, v]) => Object.hasOwn(DEFAULT_KINDS, k) && validLevels(v)
    && (k !== 'decision' || v !== 'off'));

function sanitizeStoredKinds(kinds) {
  if (!kinds || typeof kinds !== 'object' || Array.isArray(kinds)) return null;
  const out = {};
  for (const [k, v] of Object.entries(kinds)) {
    if (Object.hasOwn(DEFAULT_KINDS, k)) {
      if (!validLevels(v) || (k === 'decision' && v === 'off')) return null;
      out[k] = v;
    } else if (!LEGACY_KEYS.has(k) || !validLevels(v)) {
      return null;
    }
  }
  return out;
}

function migratePreferences(doc) {
  if (!doc || typeof doc !== 'object' || Array.isArray(doc)
    || (doc.schema !== undefined && doc.schema !== SCHEMA)
    || Object.keys(doc).some((k) => !['schema', 'kinds', 'updatedAt', 'updatedBy', 'finishedUpdatedBy', 'finishedDefaultMigratedAt'].includes(k))
    || !(doc.updatedAt === null || (typeof doc.updatedAt === 'string' && Number.isFinite(Date.parse(doc.updatedAt))))) return doc;
  const cleaned = sanitizeStoredKinds(doc.kinds);
  if (!cleaned) return doc;
  return { ...doc, kinds: cleaned, schema: SCHEMA };
}

export function createNotificationPreferences({ file = join(resolveStateDir(), 'notification-preferences.json'), now = () => Date.now() } = {}) {
  const state = createJsonFile({ file, schema: SCHEMA, migrate: migratePreferences,
    initial: () => ({ kinds: {}, updatedAt: null }) });
  const view = (s) => {
    const cleaned = sanitizeStoredKinds(s.kinds);
    if (!cleaned) throw new Error('invalid notification preferences');
    return { kinds: { ...DEFAULT_KINDS, ...cleaned }, updatedAt: s.updatedAt };
  };
  return {
    get() {
      return view(state.read());
    },
    update(body) {
      const kinds = body?.kinds;
      if (!validKinds(kinds) || Object.keys(body).some((k) => k !== 'kinds'))
        throw badRequest('notification_preferences_invalid', '通知設定を確認してください。');
      return state.mutate((s) => {
        const cleaned = sanitizeStoredKinds(s.kinds);
        if (!cleaned) throw new Error('invalid notification preferences');
        s.kinds = { ...cleaned, ...kinds };
        s.updatedAt = new Date(now()).toISOString();
        return view(s);
      });
    },
  };
}
export function notificationLevel(kind, preferences, topic = null) {
  if (kind === 'monet.proactive') {
    const cleanTopic = typeof topic === 'string' ? topic.trim() : '';
    if (!cleanTopic || !PROACTIVE_ALLOWED_TOPICS.has(cleanTopic)) return 'off';
    const prefKey = cleanTopic === 'owner_decision_stale' ? 'decision' : 'all_staff';
    return preferences.get().kinds[prefKey];
  }
  const key = {
    'all.staff': 'all_staff',
    all_staff: 'all_staff',
    'staff.chat': 'all_staff',
    'routine.report': 'routine',
    routine: 'routine',
    'decision.new': 'decision',
    'decision.failed': 'decision',
    calendar: 'calendar',
    'atelier.completed': 'atelier',
  }[kind];
  return key ? preferences.get().kinds[key] : 'off';
}
