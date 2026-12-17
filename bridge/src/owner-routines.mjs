// Custom daily routines synced with Alstroemeria's single source of truth
// (`hq/owner/habits.yaml`) for Hortensia Today › ルーティン (fup_454d2876fd52).
//
// Reads & writes the exact schema validated by `dev/inventory/shared/owner.ts`
// (`habitsSchema`), while persisting daily completion checkoffs per JST date in
// Bridge state (`owner-routine-checks.json`, 0600).

import { randomBytes } from 'node:crypto';
import { chmodSync, closeSync, fsyncSync, mkdirSync, openSync, readFileSync, renameSync, rmSync, statSync, writeSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { homedir } from 'node:os';
import { badRequest, BridgeError, notFound } from './errors.mjs';
import { createJsonFile } from './routes/state-file.mjs';

const CHECKS_SCHEMA = 1;
const TAGS_SCHEMA = 1;
const MAX_HABITS = 120;
const MAX_TAGS = 24;
const WEEKDAY_TAG_ID = 'weekday';
const ID_PATTERN = /^[a-z0-9][a-z0-9-]{0,79}$/;
const TAG_ID_PATTERN = /^[a-z0-9][a-z0-9-]{0,47}$/;
const TIME_PATTERN = /^(?:[01][0-9]|2[0-3]):[0-5][0-9]$/;
const DATE_PATTERN = /^\d{4}-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])$/;
const VALID_STATUSES = new Set(['adopted', 'draft', 'paused']);
const DEFAULT_HEADER = '# 正本: 社長の習慣（Alstroemeria Real › Habits・Day / Hortensia Today › ルーティン連動）。';
const WEEKDAY_ONLY_IDS = new Set(['h-am-commute', 'h-am-work', 'h-eve-walk', 'h-weekday-english']);

export function resolveOwnerHabitsPath() {
  return process.env.LAA_OWNER_HABITS_PATH || join(homedir(), 'hq', 'owner', 'habits.yaml');
}

function unquoteYamlScalar(raw) {
  const trimmed = raw.trim();
  if (trimmed === '' || trimmed === 'null' || trimmed === '~') return null;
  if (trimmed.startsWith('"') && trimmed.endsWith('"') && trimmed.length >= 2) {
    try {
      return JSON.parse(trimmed);
    } catch {
      return trimmed.slice(1, -1);
    }
  }
  if (trimmed.startsWith("'") && trimmed.endsWith("'") && trimmed.length >= 2) {
    return trimmed.slice(1, -1).replace(/''/g, "'");
  }
  return trimmed;
}

function quoteYamlString(value, { forceQuote = false } = {}) {
  if (value === null || value === undefined) return 'null';
  const s = String(value);
  if (
    forceQuote
    || s === ''
    || s === 'null'
    || s === 'true'
    || s === 'false'
    || /^[\s]|[\s]$/.test(s)
    || /[:#\[\]{},&*?|<>=!%@`"'\\]/.test(s)
    || /^[-?0-9]/.test(s)
  ) {
    return JSON.stringify(s);
  }
  return s;
}

/// Parses `hq/owner/habits.yaml` into a structured object matching `owner.ts` `habitsSchema`.
export function parseOwnerHabitsYaml(text) {
  const lines = String(text ?? '').replace(/\r\n/g, '\n').split('\n');
  const headerLines = [];
  let inHeader = true;
  let schemaVersion = 1;
  let scheduleLabel = null;
  let rest = null;
  const habits = [];

  let section = null; // 'rest' | 'habits'
  let current = null;

  for (const line of lines) {
    if (inHeader && (line.startsWith('#') || line.trim() === '')) {
      if (line.startsWith('#')) headerLines.push(line);
      continue;
    }
    inHeader = false;
    if (line.trim() === '' || line.trim().startsWith('#')) continue;

    if (!line.startsWith(' ')) {
      current = null;
      const colonIdx = line.indexOf(':');
      if (colonIdx < 0) continue;
      const key = line.slice(0, colonIdx).trim();
      const val = line.slice(colonIdx + 1).trim();
      if (key === 'schemaVersion') {
        schemaVersion = Number(val) || 1;
        section = null;
      } else if (key === 'scheduleLabel') {
        scheduleLabel = unquoteYamlScalar(val);
        section = null;
      } else if (key === 'rest') {
        rest = {};
        section = 'rest';
      } else if (key === 'habits') {
        section = 'habits';
      } else {
        section = null;
      }
      continue;
    }

    if (section === 'rest') {
      const m = /^\s+([A-Za-z0-9_]+)\s*:\s*(.*)$/.exec(line);
      if (m && rest) rest[m[1]] = unquoteYamlScalar(m[2]);
      continue;
    }

    if (section === 'habits') {
      const itemStart = /^\s{2}-\s+([A-Za-z0-9_]+)\s*:\s*(.*)$/.exec(line);
      if (itemStart) {
        current = {
          id: '',
          period: '',
          time: null,
          name: '',
          action: '',
          firstStep: null,
          goalId: null,
          status: 'adopted',
        };
        current[itemStart[1]] = unquoteYamlScalar(itemStart[2]);
        habits.push(current);
        continue;
      }
      const fieldMatch = /^\s{4}([A-Za-z0-9_]+)\s*:\s*(.*)$/.exec(line);
      if (fieldMatch && current) {
        current[fieldMatch[1]] = unquoteYamlScalar(fieldMatch[2]);
      }
    }
  }

  if (rest && (!rest.fromHabitId || !rest.toHabitId)) rest = null;
  return {
    headerLines,
    schemaVersion,
    scheduleLabel,
    rest,
    habits,
  };
}

/// Serializes back to deterministic YAML matching `hq/owner/habits.yaml` and `owner.ts`.
export function serializeOwnerHabitsYaml(doc) {
  const out = [];
  const headers = Array.isArray(doc.headerLines) && doc.headerLines.length > 0
    ? doc.headerLines
    : [DEFAULT_HEADER];
  for (const h of headers) out.push(h);
  out.push(`schemaVersion: ${doc.schemaVersion ?? 1}`);
  out.push(`scheduleLabel: ${doc.scheduleLabel === null || doc.scheduleLabel === undefined ? 'null' : quoteYamlString(doc.scheduleLabel)}`);
  if (doc.rest && doc.rest.fromHabitId && doc.rest.toHabitId) {
    out.push('rest:');
    out.push(`  fromHabitId: ${quoteYamlString(doc.rest.fromHabitId)}`);
    out.push(`  toHabitId: ${quoteYamlString(doc.rest.toHabitId)}`);
  }
  out.push('habits:');
  for (const h of doc.habits ?? []) {
    out.push(`  - id: ${quoteYamlString(h.id)}`);
    out.push(`    period: ${quoteYamlString(h.period)}`);
    out.push(`    time: ${h.time ? quoteYamlString(h.time, { forceQuote: true }) : 'null'}`);
    out.push(`    name: ${quoteYamlString(h.name)}`);
    out.push(`    action: ${quoteYamlString(h.action)}`);
    out.push(`    firstStep: ${h.firstStep ? quoteYamlString(h.firstStep) : 'null'}`);
    out.push(`    goalId: ${h.goalId ? quoteYamlString(h.goalId) : 'null'}`);
    out.push(`    status: ${quoteYamlString(h.status ?? 'adopted')}`);
  }
  return `${out.join('\n')}\n`;
}

function normalizeLabel(value, { required = false, field = 'field' } = {}) {
  if (value === undefined || value === null) {
    if (required) throw badRequest('routine_invalid', `${field} is required`);
    return null;
  }
  if (typeof value !== 'string') throw badRequest('routine_invalid', `${field} must be a string`);
  const trimmed = value.trim();
  if (trimmed.length === 0) {
    if (required) throw badRequest('routine_invalid', `${field} must not be empty`);
    return null;
  }
  if (trimmed.length > 320) throw badRequest('routine_invalid', `${field} exceeds 320 characters`);
  if (/[\u0000-\u001f\u007f]/.test(trimmed)) throw badRequest('routine_invalid', `${field} contains control characters`);
  return trimmed;
}

function normalizeTime(value) {
  if (value === undefined || value === null || value === '') return null;
  if (typeof value !== 'string') throw badRequest('routine_invalid', 'time must be HH:MM or null');
  const trimmed = value.trim();
  if (trimmed === '') return null;
  if (!TIME_PATTERN.test(trimmed)) throw badRequest('routine_invalid', 'time must match HH:MM (00:00-23:59)');
  return trimmed;
}

function normalizeGoalId(value) {
  if (value === undefined || value === null || value === '') return null;
  if (typeof value !== 'string') throw badRequest('routine_invalid', 'goalId must be a valid id or null');
  const trimmed = value.trim();
  if (trimmed === '') return null;
  if (!ID_PATTERN.test(trimmed)) throw badRequest('routine_invalid', 'goalId is invalid');
  return trimmed;
}

function makeHabitId(name, existingIds) {
  const ascii = String(name ?? '')
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '')
    .slice(0, 28);
  const base = ascii ? `h-${ascii}` : 'h-custom';
  for (let i = 0; i < 20; i++) {
    const suffix = randomBytes(3).toString('hex');
    const candidate = `${base}-${suffix}`;
    if (ID_PATTERN.test(candidate) && !existingIds.has(candidate)) return candidate;
  }
  return `h-item-${randomBytes(5).toString('hex')}`;
}

function sanitizeRest(doc) {
  if (!doc.rest) return;
  const from = doc.habits.find((h) => h.id === doc.rest.fromHabitId)?.time;
  const to = doc.habits.find((h) => h.id === doc.rest.toHabitId)?.time;
  if (!from || !to || from === to) {
    doc.rest = null;
  }
}

function atomicWriteText(filePath, content) {
  mkdirSync(dirname(filePath), { recursive: true });
  let mode = 0o644;
  try { mode = statSync(filePath).mode & 0o777; } catch { /* new file */ }
  const tmp = `${filePath}.${process.pid}.${randomBytes(4).toString('hex')}.tmp`;
  const fd = openSync(tmp, 'wx', mode);
  try {
    writeSync(fd, content, 0, 'utf8');
    fsyncSync(fd);
  } catch (err) {
    closeSync(fd);
    rmSync(tmp, { force: true });
    throw err;
  }
  closeSync(fd);
  renameSync(tmp, filePath);
  try { chmodSync(filePath, mode); } catch { /* ignore */ }
}

function normalizeDurationMinutes(value) {
  if (value === undefined || value === null || value === '') return null;
  const n = Number(value);
  if (!Number.isInteger(n) || n < 5 || n > 720) {
    throw badRequest('routine_invalid', 'durationMinutes must be an integer between 5 and 720');
  }
  return n;
}

function makeTagId(name, existingIds) {
  const ascii = String(name ?? '')
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '')
    .slice(0, 24);
  const base = ascii ? `tag-${ascii}` : 'tag-custom';
  for (let i = 0; i < 20; i++) {
    const candidate = `${base}-${randomBytes(3).toString('hex')}`;
    if (TAG_ID_PATTERN.test(candidate) && !existingIds.has(candidate)) return candidate;
  }
  return `tag-${randomBytes(5).toString('hex')}`;
}

function seedNonWeekdayItems(weekdayItems, prefix) {
  const base = Array.isArray(weekdayItems) ? weekdayItems : [];
  const filtered = base.filter((h) => !WEEKDAY_ONLY_IDS.has(h.id));
  if (filtered.length === 0) {
    return [
      {
        id: `${prefix}-wake`,
        period: '起床後',
        time: '08:00',
        name: '起床・光・水',
        action: 'カーテンを開けて外の光を浴び、水を飲む',
        firstStep: '水を1杯飲む',
        goalId: null,
        status: 'adopted',
        durationMinutes: 30,
      },
      {
        id: `${prefix}-sleep`,
        period: '就寝前',
        time: '23:00',
        name: '就寝',
        action: '23:00に消灯する',
        firstStep: '消灯する',
        goalId: null,
        status: 'adopted',
        durationMinutes: 60,
      },
    ];
  }
  return filtered.map((h) => {
    let time = h.time;
    if (h.id === 'h-wake-light') time = '08:00';
    else if (h.id === 'h-wake-oath') time = '08:15';
    else if (h.id === 'h-wake-care') time = '08:25';
    else if (h.id === 'h-wake-one') time = '08:45';
    return {
      ...h,
      id: `${prefix}-${h.id.replace(/^h-/, '')}`.slice(0, 79),
      time,
      durationMinutes: null,
    };
  });
}

export function createOwnerRoutineService({
  dir,
  habitsFile = resolveOwnerHabitsPath(),
  checksFile = join(dir, 'owner-routine-checks.json'),
  tagsFile = join(dir, 'owner-routine-tags.json'),
  now = () => Date.now(),
} = {}) {
  const checksState = createJsonFile({
    file: checksFile,
    schema: CHECKS_SCHEMA,
    initial: () => ({ days: {} }),
  });
  const tagsState = createJsonFile({
    file: tagsFile,
    schema: TAGS_SCHEMA,
    initial: () => ({ tags: [], weekdayDurations: {} }),
  });

  function currentJstDate() {
    const parts = new Intl.DateTimeFormat('en-CA', {
      timeZone: 'Asia/Tokyo', year: 'numeric', month: '2-digit', day: '2-digit',
    }).formatToParts(new Date(now()));
    const y = parts.find((p) => p.type === 'year')?.value ?? '2026';
    const m = parts.find((p) => p.type === 'month')?.value ?? '01';
    const d = parts.find((p) => p.type === 'day')?.value ?? '01';
    return `${y}-${m}-${d}`;
  }

  let docCache = null;

  function cloneDoc(doc) {
    return {
      headerLines: [...doc.headerLines],
      schemaVersion: doc.schemaVersion,
      scheduleLabel: doc.scheduleLabel,
      rest: doc.rest ? { ...doc.rest } : null,
      habits: doc.habits.map((h) => ({ ...h })),
    };
  }

  function readDoc() {
    let st;
    try {
      st = statSync(habitsFile);
    } catch (err) {
      if (err?.code === 'ENOENT') {
        docCache = null;
        return {
          headerLines: [DEFAULT_HEADER],
          schemaVersion: 1,
          scheduleLabel: '平日・出勤日',
          rest: null,
          habits: [],
        };
      }
      throw new BridgeError(503, 'routines_unavailable', 'ルーティン正本を読み込めませんでした。', { retryable: true });
    }
    if (docCache && docCache.mtimeMs === st.mtimeMs && docCache.size === st.size) {
      return cloneDoc(docCache.doc);
    }
    let raw;
    try {
      raw = readFileSync(habitsFile, 'utf8');
    } catch (err) {
      if (err?.code === 'ENOENT') {
        docCache = null;
        return {
          headerLines: [DEFAULT_HEADER],
          schemaVersion: 1,
          scheduleLabel: '平日・出勤日',
          rest: null,
          habits: [],
        };
      }
      throw new BridgeError(503, 'routines_unavailable', 'ルーティン正本を読み込めませんでした。', { retryable: true });
    }
    const parsed = parseOwnerHabitsYaml(raw);
    docCache = { mtimeMs: st.mtimeMs, size: st.size, doc: cloneDoc(parsed) };
    return parsed;
  }

  function writeDoc(doc) {
    sanitizeRest(doc);
    atomicWriteText(habitsFile, serializeOwnerHabitsYaml(doc));
    try {
      const st = statSync(habitsFile);
      docCache = { mtimeMs: st.mtimeMs, size: st.size, doc: cloneDoc(doc) };
    } catch {
      docCache = null;
    }
  }

  function ensureTags(doc) {
    const current = tagsState.read();
    if (Array.isArray(current.tags) && current.tags.some((t) => t && t.id === WEEKDAY_TAG_ID)) {
      return current;
    }
    return tagsState.mutate((state) => {
      state.tags = Array.isArray(state.tags) ? state.tags : [];
      state.weekdayDurations = state.weekdayDurations && typeof state.weekdayDurations === 'object'
        ? state.weekdayDurations : {};
      if (!state.tags.some((t) => t && t.id === WEEKDAY_TAG_ID)) {
        state.tags.unshift({ id: WEEKDAY_TAG_ID, name: '平日', builtIn: true, items: null });
      }
      if (!state.tags.some((t) => t && t.id === 'holiday')) {
        state.tags.push({
          id: 'holiday',
          name: '休日',
          builtIn: true,
          items: seedNonWeekdayItems(doc.habits, 'hol'),
        });
      }
      if (!state.tags.some((t) => t && t.id === 'public-holiday')) {
        state.tags.push({
          id: 'public-holiday',
          name: '祝日',
          builtIn: true,
          items: seedNonWeekdayItems(doc.habits, 'pub'),
        });
      }
      return state;
    });
  }

  function resolveTagId(tag, tagStore) {
    if (!tag || tag === WEEKDAY_TAG_ID) return WEEKDAY_TAG_ID;
    const found = tagStore.tags.find((t) => t && t.id === tag);
    if (!found) throw notFound('routine tag not found');
    return found.id;
  }

  function itemsForTag(tagId, doc, tagStore) {
    if (tagId === WEEKDAY_TAG_ID) {
      const durations = tagStore.weekdayDurations && typeof tagStore.weekdayDurations === 'object'
        ? tagStore.weekdayDurations : {};
      return doc.habits.map((h) => ({
        ...h,
        durationMinutes: Number.isInteger(durations[h.id]) ? durations[h.id] : null,
      }));
    }
    const entry = tagStore.tags.find((t) => t && t.id === tagId);
    const list = Array.isArray(entry?.items) ? entry.items : [];
    return list.map((h) => ({
      ...h,
      durationMinutes: Number.isInteger(h.durationMinutes) ? h.durationMinutes : null,
    }));
  }

  function buildResponse(doc, targetDate, tagId = WEEKDAY_TAG_ID) {
    const tagStore = ensureTags(doc);
    const activeTagId = resolveTagId(tagId, tagStore);
    const items = itemsForTag(activeTagId, doc, tagStore);
    const activeTag = tagStore.tags.find((t) => t && t.id === activeTagId);
    const checks = checksState.read();
    const dayMap = checks.days?.[targetDate] && typeof checks.days[targetDate] === 'object'
      ? checks.days[targetDate] : {};
    const checkedIds = Object.entries(dayMap)
      .filter(([, entry]) => entry && entry.done === true)
      .map(([id]) => id);
    const checkedSet = new Set(checkedIds);
    const activeItems = items.filter((h) => h.status !== 'paused');
    const doneCount = activeItems.filter((h) => checkedSet.has(h.id)).length;
    const tags = tagStore.tags
      .filter((t) => t && typeof t.id === 'string')
      .map((t) => ({
        id: t.id,
        name: t.name,
        builtIn: Boolean(t.builtIn),
        itemCount: t.id === WEEKDAY_TAG_ID ? doc.habits.length : (Array.isArray(t.items) ? t.items.length : 0),
      }));
    return {
      date: targetDate,
      activeTagId,
      tags,
      scheduleLabel: activeTagId === WEEKDAY_TAG_ID ? (doc.scheduleLabel ?? activeTag?.name ?? '平日') : (activeTag?.name ?? activeTagId),
      rest: activeTagId === WEEKDAY_TAG_ID ? (doc.rest ?? null) : null,
      items,
      checkedIds,
      progress: {
        done: doneCount,
        total: activeItems.length,
      },
    };
  }

  return {
    habitsFile,
    checksFile,
    tagsFile,

    list({ date = null, tag = null } = {}) {
      const targetDate = date && DATE_PATTERN.test(date) ? date : currentJstDate();
      const doc = readDoc();
      return buildResponse(doc, targetDate, tag ?? WEEKDAY_TAG_ID);
    },

    createTag({ body }) {
      const doc = readDoc();
      const tagStore = ensureTags(doc);
      const name = normalizeLabel(body.name, { required: true, field: 'name' });
      if (tagStore.tags.length >= MAX_TAGS) {
        throw badRequest('routine_tags_full', `タグは最大${MAX_TAGS}件までです。`);
      }
      const existingIds = new Set(tagStore.tags.map((t) => t.id));
      const id = makeTagId(name, existingIds);
      let items = [];
      if (body.copyFromTagId) {
        const srcId = resolveTagId(String(body.copyFromTagId), tagStore);
        const srcItems = itemsForTag(srcId, doc, tagStore);
        items = srcItems.map((h) => ({
          ...h,
          id: makeHabitId(h.name, new Set()),
        }));
      }
      tagsState.mutate((state) => {
        state.tags.push({ id, name, builtIn: false, items });
      });
      return buildResponse(doc, currentJstDate(), id);
    },

    updateTag({ tagId, body }) {
      const doc = readDoc();
      const tagStore = ensureTags(doc);
      const resolved = resolveTagId(tagId, tagStore);
      const name = normalizeLabel(body.name, { required: true, field: 'name' });
      tagsState.mutate((state) => {
        const entry = state.tags.find((t) => t && t.id === resolved);
        if (!entry) throw notFound('routine tag not found');
        entry.name = name;
      });
      return buildResponse(doc, currentJstDate(), resolved);
    },

    removeTag({ tagId }) {
      const doc = readDoc();
      const tagStore = ensureTags(doc);
      const resolved = resolveTagId(tagId, tagStore);
      if (resolved === WEEKDAY_TAG_ID) {
        throw badRequest('routine_tag_protected', '「平日」タグは削除できません。');
      }
      tagsState.mutate((state) => {
        state.tags = state.tags.filter((t) => t && t.id !== resolved);
      });
      return buildResponse(doc, currentJstDate(), WEEKDAY_TAG_ID);
    },

    create({ body, tag = null }) {
      const doc = readDoc();
      const tagStore = ensureTags(doc);
      const tagId = resolveTagId(tag ?? body.tagId ?? WEEKDAY_TAG_ID, tagStore);
      const currentItems = itemsForTag(tagId, doc, tagStore);
      if (currentItems.length >= MAX_HABITS) {
        throw badRequest('routines_full', `ルーティンは最大${MAX_HABITS}件までです。`);
      }
      const existingIds = new Set(currentItems.map((h) => h.id));
      let id;
      if (body.id !== undefined && body.id !== null && body.id !== '') {
        if (typeof body.id !== 'string' || !ID_PATTERN.test(body.id.trim())) {
          throw badRequest('routine_invalid', 'id must match ^[a-z0-9][a-z0-9-]{0,79}$');
        }
        id = body.id.trim();
        if (existingIds.has(id)) throw badRequest('routine_duplicate', '同じIDのルーティンが既にあります。');
      } else {
        id = makeHabitId(body.name, existingIds);
      }
      const status = body.status === undefined ? 'adopted' : String(body.status);
      if (!VALID_STATUSES.has(status)) throw badRequest('routine_invalid', 'status must be adopted, draft, or paused');
      const durationMinutes = normalizeDurationMinutes(body.durationMinutes);
      const item = {
        id,
        period: normalizeLabel(body.period ?? '終日', { required: true, field: 'period' }),
        time: normalizeTime(body.time),
        name: normalizeLabel(body.name, { required: true, field: 'name' }),
        action: normalizeLabel(body.action ?? body.name, { required: true, field: 'action' }),
        firstStep: normalizeLabel(body.firstStep, { required: false, field: 'firstStep' }),
        goalId: normalizeGoalId(body.goalId),
        status,
      };
      if (tagId === WEEKDAY_TAG_ID) {
        doc.habits.push(item);
        writeDoc(doc);
        if (durationMinutes !== null) {
          tagsState.mutate((state) => {
            state.weekdayDurations = state.weekdayDurations && typeof state.weekdayDurations === 'object'
              ? state.weekdayDurations : {};
            state.weekdayDurations[id] = durationMinutes;
          });
        }
      } else {
        tagsState.mutate((state) => {
          const entry = state.tags.find((t) => t && t.id === tagId);
          if (!entry) throw notFound('routine tag not found');
          entry.items = Array.isArray(entry.items) ? entry.items : [];
          entry.items.push({ ...item, durationMinutes });
        });
      }
      return { ...item, durationMinutes };
    },

    update({ id, body, tag = null }) {
      const doc = readDoc();
      const tagStore = ensureTags(doc);
      const tagId = resolveTagId(tag ?? body.tagId ?? WEEKDAY_TAG_ID, tagStore);
      if (id === '_meta') {
        if (body.scheduleLabel !== undefined) {
          const label = normalizeLabel(body.scheduleLabel, { required: false, field: 'scheduleLabel' });
          if (tagId === WEEKDAY_TAG_ID) {
            doc.scheduleLabel = label;
            writeDoc(doc);
          } else if (label) {
            tagsState.mutate((state) => {
              const entry = state.tags.find((t) => t && t.id === tagId);
              if (entry) entry.name = label;
            });
          }
        }
        return buildResponse(doc, currentJstDate(), tagId);
      }

      if (tagId === WEEKDAY_TAG_ID) {
        const idx = doc.habits.findIndex((h) => h.id === id);
        if (idx < 0) throw notFound('routine item not found');
        const current = { ...doc.habits[idx] };
        if (body.period !== undefined) current.period = normalizeLabel(body.period, { required: true, field: 'period' });
        if (body.time !== undefined) current.time = normalizeTime(body.time);
        if (body.name !== undefined) current.name = normalizeLabel(body.name, { required: true, field: 'name' });
        if (body.action !== undefined) current.action = normalizeLabel(body.action, { required: true, field: 'action' });
        if (body.firstStep !== undefined) current.firstStep = normalizeLabel(body.firstStep, { required: false, field: 'firstStep' });
        if (body.goalId !== undefined) current.goalId = normalizeGoalId(body.goalId);
        if (body.status !== undefined) {
          if (!VALID_STATUSES.has(body.status)) throw badRequest('routine_invalid', 'status is invalid');
          current.status = body.status;
        }
        let durationMinutes = Number.isInteger(tagStore.weekdayDurations?.[id]) ? tagStore.weekdayDurations[id] : null;
        if (body.durationMinutes !== undefined) {
          durationMinutes = normalizeDurationMinutes(body.durationMinutes);
          tagsState.mutate((state) => {
            state.weekdayDurations = state.weekdayDurations && typeof state.weekdayDurations === 'object'
              ? state.weekdayDurations : {};
            if (durationMinutes === null) delete state.weekdayDurations[id];
            else state.weekdayDurations[id] = durationMinutes;
          });
        }
        doc.habits[idx] = current;
        writeDoc(doc);
        return { ...current, durationMinutes };
      }

      let updatedItem = null;
      tagsState.mutate((state) => {
        const entry = state.tags.find((t) => t && t.id === tagId);
        if (!entry || !Array.isArray(entry.items)) throw notFound('routine tag not found');
        const idx = entry.items.findIndex((h) => h.id === id);
        if (idx < 0) throw notFound('routine item not found');
        const current = { ...entry.items[idx] };
        if (body.period !== undefined) current.period = normalizeLabel(body.period, { required: true, field: 'period' });
        if (body.time !== undefined) current.time = normalizeTime(body.time);
        if (body.name !== undefined) current.name = normalizeLabel(body.name, { required: true, field: 'name' });
        if (body.action !== undefined) current.action = normalizeLabel(body.action, { required: true, field: 'action' });
        if (body.firstStep !== undefined) current.firstStep = normalizeLabel(body.firstStep, { required: false, field: 'firstStep' });
        if (body.goalId !== undefined) current.goalId = normalizeGoalId(body.goalId);
        if (body.status !== undefined) {
          if (!VALID_STATUSES.has(body.status)) throw badRequest('routine_invalid', 'status is invalid');
          current.status = body.status;
        }
        if (body.durationMinutes !== undefined) {
          current.durationMinutes = normalizeDurationMinutes(body.durationMinutes);
        }
        entry.items[idx] = current;
        updatedItem = current;
      });
      return updatedItem;
    },

    reorder({ body, tag = null }) {
      const doc = readDoc();
      const tagStore = ensureTags(doc);
      const tagId = resolveTagId(tag ?? body.tagId ?? WEEKDAY_TAG_ID, tagStore);
      if (tagId === WEEKDAY_TAG_ID) {
        if (body.scheduleLabel !== undefined) {
          doc.scheduleLabel = normalizeLabel(body.scheduleLabel, { required: false, field: 'scheduleLabel' });
        }
        if (body.ids !== undefined) {
          if (!Array.isArray(body.ids)) throw badRequest('routine_invalid', 'ids must be an array');
          const byId = new Map(doc.habits.map((h) => [h.id, h]));
          const seen = new Set();
          const ordered = [];
          for (const rawId of body.ids) {
            if (typeof rawId !== 'string' || !byId.has(rawId) || seen.has(rawId)) {
              throw badRequest('routine_invalid', 'ids must reference unique existing routine items');
            }
            seen.add(rawId);
            ordered.push(byId.get(rawId));
          }
          for (const h of doc.habits) {
            if (!seen.has(h.id)) ordered.push(h);
          }
          doc.habits = ordered;
        }
        writeDoc(doc);
      } else {
        tagsState.mutate((state) => {
          const entry = state.tags.find((t) => t && t.id === tagId);
          if (!entry) throw notFound('routine tag not found');
          if (body.scheduleLabel !== undefined) {
            const label = normalizeLabel(body.scheduleLabel, { required: false, field: 'scheduleLabel' });
            if (label) entry.name = label;
          }
          if (body.ids !== undefined) {
            if (!Array.isArray(body.ids)) throw badRequest('routine_invalid', 'ids must be an array');
            const items = Array.isArray(entry.items) ? entry.items : [];
            const byId = new Map(items.map((h) => [h.id, h]));
            const seen = new Set();
            const ordered = [];
            for (const rawId of body.ids) {
              if (typeof rawId !== 'string' || !byId.has(rawId) || seen.has(rawId)) {
                throw badRequest('routine_invalid', 'ids must reference unique existing routine items');
              }
              seen.add(rawId);
              ordered.push(byId.get(rawId));
            }
            for (const h of items) {
              if (!seen.has(h.id)) ordered.push(h);
            }
            entry.items = ordered;
          }
        });
      }
      return buildResponse(doc, currentJstDate(), tagId);
    },

    remove({ id, tag = null }) {
      const doc = readDoc();
      const tagStore = ensureTags(doc);
      const tagId = resolveTagId(tag ?? WEEKDAY_TAG_ID, tagStore);
      if (tagId === WEEKDAY_TAG_ID) {
        const before = doc.habits.length;
        doc.habits = doc.habits.filter((h) => h.id !== id);
        if (doc.habits.length === before) throw notFound('routine item not found');
        writeDoc(doc);
        tagsState.mutate((state) => {
          if (state.weekdayDurations && typeof state.weekdayDurations === 'object') {
            delete state.weekdayDurations[id];
          }
        });
      } else {
        tagsState.mutate((state) => {
          const entry = state.tags.find((t) => t && t.id === tagId);
          if (!entry || !Array.isArray(entry.items)) throw notFound('routine tag not found');
          const before = entry.items.length;
          entry.items = entry.items.filter((h) => h.id !== id);
          if (entry.items.length === before) throw notFound('routine item not found');
        });
      }
      checksState.mutate((state) => {
        state.days = state.days && typeof state.days === 'object' ? state.days : {};
        for (const dayMap of Object.values(state.days)) {
          if (dayMap && typeof dayMap === 'object') delete dayMap[id];
        }
      });
      return { id, deleted: true };
    },

    check({ id, date, body, tag = null }) {
      if (!DATE_PATTERN.test(date)) throw badRequest('routine_invalid', 'date must be YYYY-MM-DD');
      if (typeof body.done !== 'boolean') throw badRequest('routine_invalid', 'done must be boolean');
      const doc = readDoc();
      const tagStore = ensureTags(doc);
      const tagId = resolveTagId(tag ?? body.tagId ?? WEEKDAY_TAG_ID, tagStore);
      const items = itemsForTag(tagId, doc, tagStore);
      if (!items.some((h) => h.id === id)) throw notFound('routine item not found');
      const ts = new Date(now()).toISOString();
      checksState.mutate((state) => {
        state.days = state.days && typeof state.days === 'object' ? state.days : {};
        state.days[date] = state.days[date] && typeof state.days[date] === 'object' ? state.days[date] : {};
        if (body.done) {
          state.days[date][id] = { done: true, checkedAt: ts };
        } else {
          delete state.days[date][id];
        }
        // Keep last 180 distinct dates bounded.
        const keys = Object.keys(state.days).sort();
        if (keys.length > 180) {
          for (const old of keys.slice(0, keys.length - 180)) delete state.days[old];
        }
      });
      return buildResponse(doc, date, tagId);
    },
  };
}
