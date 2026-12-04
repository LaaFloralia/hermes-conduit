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
const MAX_HABITS = 120;
const ID_PATTERN = /^[a-z0-9][a-z0-9-]{0,79}$/;
const TIME_PATTERN = /^(?:[01][0-9]|2[0-3]):[0-5][0-9]$/;
const DATE_PATTERN = /^\d{4}-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])$/;
const VALID_STATUSES = new Set(['adopted', 'draft', 'paused']);
const DEFAULT_HEADER = '# 正本: 社長の習慣（Alstroemeria Real › Habits・Day / Hortensia Today › ルーティン連動）。';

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

export function createOwnerRoutineService({
  dir,
  habitsFile = resolveOwnerHabitsPath(),
  checksFile = join(dir, 'owner-routine-checks.json'),
  now = () => Date.now(),
} = {}) {
  const checksState = createJsonFile({
    file: checksFile,
    schema: CHECKS_SCHEMA,
    initial: () => ({ days: {} }),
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

  function readDoc() {
    let raw;
    try {
      raw = readFileSync(habitsFile, 'utf8');
    } catch (err) {
      if (err?.code === 'ENOENT') {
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
    return parseOwnerHabitsYaml(raw);
  }

  function writeDoc(doc) {
    sanitizeRest(doc);
    atomicWriteText(habitsFile, serializeOwnerHabitsYaml(doc));
  }

  function buildResponse(doc, targetDate) {
    const checks = checksState.read();
    const dayMap = checks.days?.[targetDate] && typeof checks.days[targetDate] === 'object'
      ? checks.days[targetDate] : {};
    const checkedIds = Object.entries(dayMap)
      .filter(([, entry]) => entry && entry.done === true)
      .map(([id]) => id);
    const checkedSet = new Set(checkedIds);
    const activeItems = doc.habits.filter((h) => h.status !== 'paused');
    const doneCount = activeItems.filter((h) => checkedSet.has(h.id)).length;
    return {
      date: targetDate,
      scheduleLabel: doc.scheduleLabel ?? '平日・出勤日',
      rest: doc.rest ?? null,
      items: doc.habits,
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

    list({ date = null } = {}) {
      const targetDate = date && DATE_PATTERN.test(date) ? date : currentJstDate();
      const doc = readDoc();
      return buildResponse(doc, targetDate);
    },

    create({ body }) {
      const doc = readDoc();
      if (doc.habits.length >= MAX_HABITS) {
        throw badRequest('routines_full', `ルーティンは最大${MAX_HABITS}件までです。`);
      }
      const existingIds = new Set(doc.habits.map((h) => h.id));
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
      const item = {
        id,
        period: normalizeLabel(body.period, { required: true, field: 'period' }),
        time: normalizeTime(body.time),
        name: normalizeLabel(body.name, { required: true, field: 'name' }),
        action: normalizeLabel(body.action ?? body.name, { required: true, field: 'action' }),
        firstStep: normalizeLabel(body.firstStep, { required: false, field: 'firstStep' }),
        goalId: normalizeGoalId(body.goalId),
        status,
      };
      doc.habits.push(item);
      writeDoc(doc);
      return item;
    },

    update({ id, body }) {
      const doc = readDoc();
      if (id === '_meta') {
        if (body.scheduleLabel !== undefined) {
          doc.scheduleLabel = normalizeLabel(body.scheduleLabel, { required: false, field: 'scheduleLabel' });
        }
        writeDoc(doc);
        return buildResponse(doc, currentJstDate());
      }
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
      doc.habits[idx] = current;
      writeDoc(doc);
      return current;
    },

    reorder({ body }) {
      const doc = readDoc();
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
      return buildResponse(doc, currentJstDate());
    },

    remove({ id }) {
      const doc = readDoc();
      const before = doc.habits.length;
      doc.habits = doc.habits.filter((h) => h.id !== id);
      if (doc.habits.length === before) throw notFound('routine item not found');
      writeDoc(doc);
      checksState.mutate((state) => {
        state.days = state.days && typeof state.days === 'object' ? state.days : {};
        for (const dayMap of Object.values(state.days)) {
          if (dayMap && typeof dayMap === 'object') delete dayMap[id];
        }
      });
      return { id, deleted: true };
    },

    check({ id, date, body }) {
      if (!DATE_PATTERN.test(date)) throw badRequest('routine_invalid', 'date must be YYYY-MM-DD');
      if (typeof body.done !== 'boolean') throw badRequest('routine_invalid', 'done must be boolean');
      const doc = readDoc();
      if (!doc.habits.some((h) => h.id === id)) throw notFound('routine item not found');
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
      return buildResponse(doc, date);
    },
  };
}
