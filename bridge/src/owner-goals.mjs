// /v1/owner-goals — Single-source-of-truth goals & milestones synced with
// `hq/owner/plan.yaml` (strict `planSchema` in Alstroemeria `shared/owner.ts`),
// with non-schema tracking state (horizon, milestone done, monthly profit targets)
// stored in Bridge's `owner-goal-meta.json` sidecar (D-04).

import { createHash, randomBytes } from 'node:crypto';
import {
  chmodSync,
  closeSync,
  existsSync,
  fsyncSync,
  lstatSync,
  mkdirSync,
  openSync,
  readFileSync,
  realpathSync,
  renameSync,
  rmSync,
  writeSync,
} from 'node:fs';
import { basename, dirname, join } from 'node:path';
import { homedir } from 'node:os';
import { badRequest, BridgeError, conflict, notFound } from './errors.mjs';
import { createJsonFile } from './routes/state-file.mjs';

const META_SCHEMA = 1;
const MAX_GOALS = 100;
const MAX_MILESTONES = 250;
const MAX_PLAN_BYTES = 64 * 1024;
const ID_PATTERN = /^[a-z0-9][a-z0-9-]{0,79}$/;
const DATE_PATTERN = /^(\d{4})-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])$/;
const MONTH_PATTERN = /^\d{4}-(0[1-9]|1[0-2])$/;
const RESERVED_IDS = new Set(['milestones', 'profit-target', 'vision']);
const GOAL_STATUSES = new Set(['adopted', 'draft', 'paused', 'completed']);
const VISION_STATUSES = new Set(['adopted', 'draft', 'paused']);
const HORIZONS = new Set(['short', 'mid', 'long']);
const SAFE_LABEL_FORBIDDEN = /(?:https?:\/\/|file:\/\/|[\w.+-]+@[\w.-]+|\/(?:Users|home|var|tmp|opt|private)\/|~\/|[A-Za-z]:\\)/i;
const SECRET_PATTERNS = [
  /(?:sk-[A-Za-z0-9_-]{20,}|ghp_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|xox[baprs]-[A-Za-z0-9-]{10,}|AIza[0-9A-Za-z_-]{35}|AKIA[0-9A-Z]{16})/,
  /(?:-----BEGIN [A-Z0-9 ]+ PRIVATE KEY-----|Bearer\s+[A-Za-z0-9._~+/=-]{24,}|op:\/\/[^\s"'`]+)/,
];
const GOAL_KEYS = new Set(['id', 'title', 'successCriteria', 'targetDate', 'status', 'note']);
const MILESTONE_KEYS = new Set(['id', 'goalId', 'title', 'targetDate']);
const VISION_KEYS = new Set(['year', 'text', 'status']);
const TOP_KEYS = new Set(['schemaVersion', 'year', 'vision', 'goals', 'milestones']);

export function resolveOwnerPlanPath(env = process.env) {
  return env.LAA_OWNER_PLAN_PATH || join(homedir(), 'hq', 'owner', 'plan.yaml');
}

export function resolveOwnerHabitsPathForGoals(env = process.env) {
  return env.LAA_OWNER_HABITS_PATH || join(homedir(), 'hq', 'owner', 'habits.yaml');
}

export function resolveOwnerSkillsPath(env = process.env) {
  return env.LAA_OWNER_SKILLS_PATH || join(homedir(), 'hq', 'owner', 'skills.yaml');
}

export function todayJst(nowMs = Date.now()) {
  const jst = new Date(nowMs + 9 * 3_600_000);
  const y = jst.getUTCFullYear();
  const m = String(jst.getUTCMonth() + 1).padStart(2, '0');
  const d = String(jst.getUTCDate()).padStart(2, '0');
  return `${y}-${m}-${d}`;
}

export function monthJst(nowMs = Date.now()) {
  return todayJst(nowMs).slice(0, 7);
}

export function addMonthsIso(isoDate, months) {
  const m = DATE_PATTERN.exec(isoDate);
  if (!m) return isoDate;
  const year = Number(m[1]);
  const monthIdx = Number(m[2]) - 1;
  const day = Number(m[3]);
  const total = year * 12 + monthIdx + months;
  const targetYear = Math.floor(total / 12);
  const targetMonth = ((total % 12) + 12) % 12;
  const lastDay = new Date(Date.UTC(targetYear, targetMonth + 1, 0)).getUTCDate();
  const clamped = Math.min(day, lastDay);
  return `${String(targetYear).padStart(4, '0')}-${String(targetMonth + 1).padStart(2, '0')}-${String(clamped).padStart(2, '0')}`;
}

export function deriveHorizon(targetDate, todayIso) {
  if (!targetDate) return 'long';
  const shortCut = addMonthsIso(todayIso, 3);
  if (targetDate <= shortCut) return 'short';
  const midCut = addMonthsIso(todayIso, 12);
  if (targetDate <= midCut) return 'mid';
  return 'long';
}

export function isValidIsoDate(value) {
  if (typeof value !== 'string') return false;
  const m = DATE_PATTERN.exec(value);
  if (!m) return false;
  const y = Number(m[1]);
  const mo = Number(m[2]);
  const d = Number(m[3]);
  const probe = new Date(Date.UTC(y, mo - 1, d));
  return probe.getUTCFullYear() === y && probe.getUTCMonth() + 1 === mo && probe.getUTCDate() === d;
}

export function containsSecretText(text) {
  if (typeof text !== 'string') return false;
  return SECRET_PATTERNS.some((pattern) => pattern.test(text));
}

export function isSafePlanLabel(value) {
  if (typeof value !== 'string') return false;
  const trimmed = value.trim();
  if (!trimmed || [...trimmed].length > 320) return false;
  if (/[\x00-\x1f\x7f<>]/.test(trimmed)) return false;
  if (SAFE_LABEL_FORBIDDEN.test(trimmed)) return false;
  if (containsSecretText(trimmed)) return false;
  return true;
}

function validateLabel(value, field, { optional = false } = {}) {
  if (value === undefined || value === null) {
    if (optional) return null;
    throw badRequest('goal_invalid', `${field}を入力してください。`);
  }
  if (typeof value !== 'string') {
    throw badRequest('goal_invalid', `${field}は文字列で入力してください。`);
  }
  const trimmed = value.trim();
  if (!trimmed) {
    if (optional) return null;
    throw badRequest('goal_invalid', `${field}を入力してください。`);
  }
  if (!isSafePlanLabel(trimmed)) {
    throw badRequest('goal_invalid', `${field}は320文字以内で、制御文字・URL・パス・秘密情報を含めずに入力してください。`);
  }
  return trimmed;
}

function validateId(value, field) {
  if (typeof value !== 'string' || !ID_PATTERN.test(value) || RESERVED_IDS.has(value)) {
    throw badRequest('goal_invalid', `${field}の形式が正しくありません。`);
  }
  return value;
}

function validateTargetDate(value, field = 'targetDate') {
  if (value === undefined || value === null || value === '') return null;
  if (typeof value !== 'string' || !isValidIsoDate(value.trim())) {
    throw badRequest('goal_invalid', `${field}はYYYY-MM-DD形式で入力してください。`);
  }
  return value.trim();
}

function unquoteYamlScalar(raw) {
  const trimmed = raw.trim();
  if (trimmed === '' || trimmed === 'null' || trimmed === '~') return { value: null, quoted: false, raw: trimmed };
  if (trimmed.startsWith('"') && trimmed.endsWith('"') && trimmed.length >= 2) {
    try {
      return { value: JSON.parse(trimmed), quoted: true, raw: trimmed };
    } catch {
      return { unsupported: true };
    }
  }
  if (trimmed.startsWith("'") && trimmed.endsWith("'") && trimmed.length >= 2) {
    return { value: trimmed.slice(1, -1).replace(/''/g, "'"), quoted: true, raw: trimmed };
  }
  if (/^[&*!|>{[]/.test(trimmed)) return { unsupported: true };
  if (trimmed.includes(' #')) return { unsupported: true };
  return { value: trimmed, quoted: false, raw: trimmed };
}

function needsYamlQuoting(str) {
  if (str === '' || str === 'null' || str === '~' || str === 'true' || str === 'false') return true;
  if (/^[\s]|[\s]$/.test(str)) return true;
  if (/^[!&*|>?%@`"'[\]{},-]/.test(str)) return true;
  if (str.includes(': ') || str.includes(' #') || str.endsWith(':')) return true;
  if (/^[+-]?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?$/.test(str)) return true;
  return false;
}

function formatYamlScalar(value) {
  if (value === null || value === undefined) return 'null';
  const s = String(value);
  return needsYamlQuoting(s) ? JSON.stringify(s) : s;
}

/**
 * Parses `hq/owner/plan.yaml` under the strict editable profile (SPEC §3.1.3).
 * Returns `{ supported: true, plan }` or `{ supported: false, reason }` if the
 * file uses YAML features outside the lossless profile.
 */
export function parseOwnerPlanYaml(text) {
  const source = String(text ?? '');
  if (source.includes('\t')) return { supported: false, reason: 'tab_indentation' };
  const lines = source.replace(/\r\n/g, '\n').split('\n');
  const trailingNewline = source.endsWith('\n');
  const headerLines = [];
  let inHeader = true;
  const seenTopKeys = new Set();

  let schemaVersion = null;
  let year = null;
  let vision = null;
  let visionRawOrder = [];
  const goals = [];
  const milestones = [];

  let section = null; // 'vision' | 'goals' | 'milestones'
  let current = null;
  let currentKeys = null;

  for (let i = 0; i < lines.length; i += 1) {
    const line = lines[i];
    if (i === lines.length - 1 && line === '' && trailingNewline) continue;

    if (inHeader) {
      if (line.startsWith('#') || line.trim() === '') {
        headerLines.push(line);
        continue;
      }
      inHeader = false;
    }

    if (line.trim() === '') return { supported: false, reason: 'blank_line_in_body' };
    if (line.trim().startsWith('#')) return { supported: false, reason: 'inline_comment' };

    if (!line.startsWith(' ')) {
      current = null;
      currentKeys = null;
      const m = /^([A-Za-z0-9_]+):(.*)$/.exec(line);
      if (!m) return { supported: false, reason: 'unrecognized_top_line' };
      const key = m[1];
      const rest = m[2].trim();
      if (!TOP_KEYS.has(key) || seenTopKeys.has(key)) {
        return { supported: false, reason: `invalid_or_duplicate_top_key:${key}` };
      }
      seenTopKeys.add(key);

      if (key === 'schemaVersion') {
        const parsed = unquoteYamlScalar(rest);
        if (parsed.unsupported || parsed.quoted || !/^\d+$/.test(String(parsed.value))) {
          return { supported: false, reason: 'invalid_schemaVersion' };
        }
        schemaVersion = Number(parsed.value);
        section = null;
      } else if (key === 'year') {
        const parsed = unquoteYamlScalar(rest);
        if (parsed.unsupported || parsed.quoted || !/^\d{4}$/.test(String(parsed.value))) {
          return { supported: false, reason: 'invalid_year' };
        }
        year = Number(parsed.value);
        section = null;
      } else if (key === 'vision') {
        if (rest === 'null' || rest === '~') {
          vision = null;
          section = null;
        } else if (rest === '') {
          vision = {};
          visionRawOrder = [];
          section = 'vision';
        } else {
          return { supported: false, reason: 'invalid_vision_header' };
        }
      } else if (key === 'goals') {
        if (rest === '[]') {
          section = null;
        } else if (rest === '') {
          section = 'goals';
        } else {
          return { supported: false, reason: 'invalid_goals_header' };
        }
      } else if (key === 'milestones') {
        if (rest === '[]') {
          section = null;
        } else if (rest === '') {
          section = 'milestones';
        } else {
          return { supported: false, reason: 'invalid_milestones_header' };
        }
      }
      continue;
    }

    if (section === 'vision') {
      const m = /^  ([A-Za-z0-9_]+):(.*)$/.exec(line);
      if (!m) return { supported: false, reason: 'invalid_vision_field' };
      const k = m[1];
      if (!VISION_KEYS.has(k) || Object.hasOwn(vision, k)) {
        return { supported: false, reason: `invalid_vision_key:${k}` };
      }
      const parsed = unquoteYamlScalar(m[2]);
      if (parsed.unsupported) return { supported: false, reason: `unsupported_vision_scalar:${k}` };
      if (k === 'year') {
        if (parsed.quoted || !/^\d{4}$/.test(String(parsed.value))) return { supported: false, reason: 'invalid_vision_year' };
        vision.year = Number(parsed.value);
      } else {
        vision[k] = parsed.value;
      }
      visionRawOrder.push({ key: k, raw: parsed.raw });
      continue;
    }

    if (section === 'goals' || section === 'milestones') {
      const allowedKeys = section === 'goals' ? GOAL_KEYS : MILESTONE_KEYS;
      const itemStart = /^  - ([A-Za-z0-9_]+):(.*)$/.exec(line);
      if (itemStart) {
        const k = itemStart[1];
        if (!allowedKeys.has(k)) return { supported: false, reason: `unknown_key:${k}` };
        const parsed = unquoteYamlScalar(itemStart[2]);
        if (parsed.unsupported) return { supported: false, reason: `unsupported_scalar:${k}` };
        current = section === 'goals'
          ? { id: '', title: '', successCriteria: '', targetDate: null, status: 'draft', _keyOrder: [], _raw: {} }
          : { id: '', goalId: '', title: '', targetDate: null, _keyOrder: [], _raw: {} };
        currentKeys = new Set([k]);
        current[k] = parsed.value;
        current._keyOrder.push(k);
        current._raw[k] = parsed.raw;
        (section === 'goals' ? goals : milestones).push(current);
        continue;
      }
      const fieldMatch = /^    ([A-Za-z0-9_]+):(.*)$/.exec(line);
      if (fieldMatch && current && currentKeys) {
        const k = fieldMatch[1];
        if (!allowedKeys.has(k) || currentKeys.has(k)) return { supported: false, reason: `invalid_field:${k}` };
        const parsed = unquoteYamlScalar(fieldMatch[2]);
        if (parsed.unsupported) return { supported: false, reason: `unsupported_scalar:${k}` };
        currentKeys.add(k);
        current[k] = parsed.value;
        current._keyOrder.push(k);
        current._raw[k] = parsed.raw;
        continue;
      }
      return { supported: false, reason: 'invalid_sequence_line' };
    }

    return { supported: false, reason: 'unexpected_indented_line' };
  }

  if (schemaVersion !== 1 || !Number.isInteger(year) || !seenTopKeys.has('goals') || !seenTopKeys.has('milestones')) {
    return { supported: false, reason: 'missing_required_top_keys' };
  }

  return {
    supported: true,
    plan: {
      headerLines,
      trailingNewline,
      schemaVersion,
      year,
      vision: vision ? { ...vision, _rawOrder: visionRawOrder } : null,
      goals,
      milestones,
    },
  };
}

function validatePlanStructure(plan) {
  if (plan.schemaVersion !== 1) throw badRequest('goal_invalid', 'schemaVersionは1である必要があります。');
  if (!Number.isInteger(plan.year) || plan.year < 1900 || plan.year > 9999) {
    throw badRequest('goal_invalid', 'yearが不正です。');
  }
  if (plan.vision !== null) {
    if (!Number.isInteger(plan.vision.year) || plan.vision.year < 1900 || plan.vision.year > 9999) {
      throw badRequest('goal_invalid', 'vision.yearが不正です。');
    }
    validateLabel(plan.vision.text, 'vision.text');
    if (!VISION_STATUSES.has(plan.vision.status)) {
      throw badRequest('goal_invalid', 'vision.statusが不正です。');
    }
  }
  if (plan.goals.length > MAX_GOALS) {
    throw badRequest('goals_full', `目標は最大${MAX_GOALS}件までです。`);
  }
  if (plan.milestones.length > MAX_MILESTONES) {
    throw badRequest('milestones_full', `節目は最大${MAX_MILESTONES}件までです。`);
  }
  const goalIds = new Set();
  for (const g of plan.goals) {
    validateId(g.id, 'id');
    if (goalIds.has(g.id)) throw badRequest('goal_duplicate', `同じ目標ID（${g.id}）がすでに存在します。`);
    goalIds.add(g.id);
    validateLabel(g.title, 'title');
    validateLabel(g.successCriteria, 'successCriteria');
    validateTargetDate(g.targetDate, 'targetDate');
    if (!GOAL_STATUSES.has(g.status)) {
      throw badRequest('goal_invalid', 'statusはadopted・draft・paused・completedのいずれかです。');
    }
    if (g.note !== undefined && g.note !== null) {
      validateLabel(g.note, 'note');
    }
  }
  const milestoneIds = new Set();
  for (const m of plan.milestones) {
    validateId(m.id, 'id');
    if (milestoneIds.has(m.id)) throw badRequest('milestone_duplicate', `同じ節目ID（${m.id}）がすでに存在します。`);
    milestoneIds.add(m.id);
    validateId(m.goalId, 'goalId');
    if (!goalIds.has(m.goalId)) {
      throw badRequest('goal_invalid', `節目（${m.id}）の参照先目標（${m.goalId}）が存在しません。`);
    }
    validateLabel(m.title, 'title');
    validateTargetDate(m.targetDate, 'targetDate');
  }
}

export function serializeOwnerPlanYaml(plan) {
  const lines = [];
  if (Array.isArray(plan.headerLines) && plan.headerLines.length > 0) {
    for (const h of plan.headerLines) lines.push(h);
  }
  lines.push(`schemaVersion: ${plan.schemaVersion}`);
  lines.push(`year: ${plan.year}`);
  if (plan.vision === null) {
    lines.push('vision: null');
  } else {
    lines.push('vision:');
    const order = Array.isArray(plan.vision._rawOrder) && plan.vision._rawOrder.length > 0
      ? plan.vision._rawOrder.map((e) => e.key)
      : ['year', 'text', 'status'];
    const rawMap = Object.fromEntries((plan.vision._rawOrder ?? []).map((e) => [e.key, e.raw]));
    for (const k of order) {
      if (k === 'year') {
        lines.push(`  year: ${plan.vision.year}`);
      } else {
        const val = plan.vision[k];
        const raw = rawMap[k];
        const rendered = raw !== undefined && unquoteYamlScalar(raw).value === val ? raw : formatYamlScalar(val);
        lines.push(`  ${k}: ${rendered}`);
      }
    }
  }

  if (plan.goals.length === 0) {
    lines.push('goals: []');
  } else {
    lines.push('goals:');
    const canonicalGoalOrder = ['id', 'title', 'successCriteria', 'targetDate', 'status', 'note'];
    for (const g of plan.goals) {
      const order = Array.isArray(g._keyOrder) && g._keyOrder.length > 0
        ? [...g._keyOrder, ...canonicalGoalOrder.filter((k) => !g._keyOrder.includes(k))]
        : canonicalGoalOrder;
      let first = true;
      for (const k of order) {
        if (k === 'note' && (g.note === undefined || g.note === null || g.note === '')) continue;
        const val = k === 'targetDate' ? (g.targetDate ?? null) : g[k];
        const raw = g._raw?.[k];
        const rendered = raw !== undefined && unquoteYamlScalar(raw).value === val ? raw : formatYamlScalar(val);
        lines.push(`${first ? '  - ' : '    '}${k}: ${rendered}`);
        first = false;
      }
    }
  }

  if (plan.milestones.length === 0) {
    lines.push('milestones: []');
  } else {
    lines.push('milestones:');
    const canonicalMsOrder = ['id', 'goalId', 'title', 'targetDate'];
    for (const m of plan.milestones) {
      const order = Array.isArray(m._keyOrder) && m._keyOrder.length > 0
        ? [...m._keyOrder, ...canonicalMsOrder.filter((k) => !m._keyOrder.includes(k))]
        : canonicalMsOrder;
      let first = true;
      for (const k of order) {
        const val = k === 'targetDate' ? (m.targetDate ?? null) : m[k];
        const raw = m._raw?.[k];
        const rendered = raw !== undefined && unquoteYamlScalar(raw).value === val ? raw : formatYamlScalar(val);
        lines.push(`${first ? '  - ' : '    '}${k}: ${rendered}`);
        first = false;
      }
    }
  }

  return `${lines.join('\n')}${plan.trailingNewline !== false ? '\n' : ''}`;
}

function assertNoFileSymlink(filePath) {
  const info = lstatSync(filePath);
  if (!info.isFile()) throw new Error('not_regular_file');
  const realFile = realpathSync(filePath);
  const realParent = realpathSync(dirname(filePath));
  if (realFile !== join(realParent, basename(filePath))) throw new Error('symlink_rejected');
  return info;
}

function readRegularFileChecked(filePath) {
  const info = assertNoFileSymlink(filePath);
  if (info.size > MAX_PLAN_BYTES) throw new Error('plan_too_large');
  const bytes = readFileSync(filePath);
  if (bytes.byteLength > MAX_PLAN_BYTES) throw new Error('plan_too_large');
  const text = bytes.toString('utf8');
  return { bytes, text, mode: info.mode & 0o777 };
}

function atomicWriteText(filePath, content, mode = 0o644) {
  mkdirSync(dirname(filePath), { recursive: true });
  const tmp = `${filePath}.${process.pid}.${randomBytes(4).toString('hex')}.tmp`;
  let fd;
  try {
    fd = openSync(tmp, 'wx', mode);
    writeSync(fd, content, 0, 'utf8');
    fsyncSync(fd);
    closeSync(fd);
    fd = undefined;
    chmodSync(tmp, mode);
    renameSync(tmp, filePath);
  } catch (err) {
    if (fd !== undefined) {
      try { closeSync(fd); } catch {}
    }
    try { rmSync(tmp, { force: true }); } catch {}
    throw err;
  }
}

function scanYamlRefs(filePath) {
  if (!filePath || !existsSync(filePath)) return { readable: true, goalIds: new Map(), milestoneIds: new Map() };
  try {
    assertNoFileSymlink(filePath);
    const text = readFileSync(filePath, 'utf8');
    const goalIds = new Map();
    const milestoneIds = new Map();
    let currentId = null;
    for (const line of text.replace(/\r\n/g, '\n').split('\n')) {
      const idMatch = /^\s*-\s+id:\s*([a-z0-9][a-z0-9-]{0,79})\s*$/.exec(line);
      if (idMatch) {
        currentId = idMatch[1];
        continue;
      }
      const gMatch = /^\s+goalId:\s*([a-z0-9][a-z0-9-]{0,79})\s*$/.exec(line);
      if (gMatch) {
        const list = goalIds.get(gMatch[1]) ?? [];
        list.push(currentId ?? 'unknown');
        goalIds.set(gMatch[1], list);
      }
      const mMatch = /^\s+milestoneId:\s*([a-z0-9][a-z0-9-]{0,79})\s*$/.exec(line);
      if (mMatch) {
        const list = milestoneIds.get(mMatch[1]) ?? [];
        list.push(currentId ?? 'unknown');
        milestoneIds.set(mMatch[1], list);
      }
    }
    return { readable: true, goalIds, milestoneIds };
  } catch {
    return { readable: false };
  }
}

function hashRevision(bytes) {
  return createHash('sha256').update(bytes).digest('hex').slice(0, 16);
}

function requireOwnerActor(actor, actionDescription) {
  if (actor?.kind !== 'owner') {
    throw new BridgeError(403, 'owner_device_required', `${actionDescription}は社長の端末からのみ行えます。`);
  }
}

function ensureMetaShape(doc) {
  if (!doc || typeof doc !== 'object') return { goals: {}, milestones: {}, profitTargets: {} };
  if (!doc.goals || typeof doc.goals !== 'object') doc.goals = {};
  if (!doc.milestones || typeof doc.milestones !== 'object') doc.milestones = {};
  if (!doc.profitTargets || typeof doc.profitTargets !== 'object') doc.profitTargets = {};
  return doc;
}

function generateId(prefix, nowMs, existingSet) {
  const iso = todayJst(nowMs);
  const yymm = `${iso.slice(2, 4)}${iso.slice(5, 7)}`;
  for (let i = 0; i < 32; i += 1) {
    const candidate = `${prefix}-${yymm}-${randomBytes(2).toString('hex')}`;
    if (!existingSet.has(candidate)) return candidate;
  }
  return `${prefix}-${yymm}-${randomBytes(4).toString('hex')}`;
}

export function createOwnerGoalService({
  dir,
  now = () => Date.now(),
  planFile,
  habitsFile,
  skillsFile,
  getRealizedProfit = null,
  onAfterPlanWrite = null,
} = {}) {
  const targetPlanFile = planFile ?? resolveOwnerPlanPath();
  const targetHabitsFile = habitsFile ?? resolveOwnerHabitsPathForGoals();
  const targetSkillsFile = skillsFile ?? resolveOwnerSkillsPath();
  const meta = createJsonFile({
    file: join(dir, 'owner-goal-meta.json'),
    schema: META_SCHEMA,
    initial: () => ({ goals: {}, milestones: {}, profitTargets: {} }),
  });

  function readPlanState() {
    let raw;
    try {
      raw = readRegularFileChecked(targetPlanFile);
    } catch {
      return { ok: false, reason: 'goals_unavailable' };
    }
    if (containsSecretText(raw.text)) {
      return { ok: false, reason: 'goals_unavailable' };
    }
    const parsed = parseOwnerPlanYaml(raw.text);
    if (!parsed.supported) {
      return { ok: false, reason: 'plan_unsupported_shape', revision: hashRevision(raw.bytes) };
    }
    try {
      validatePlanStructure(parsed.plan);
    } catch {
      return { ok: false, reason: 'goals_unavailable' };
    }
    return { ok: true, plan: parsed.plan, bytes: raw.bytes, mode: raw.mode, revision: hashRevision(raw.bytes) };
  }

  function buildSnapshot(planState, metaDoc, { horizonFilter = 'all', statusFilter = 'all', month = null } = {}) {
    const nowMs = now();
    const today = todayJst(nowMs);
    const activeMonth = month && MONTH_PATTERN.test(month) ? month : monthJst(nowMs);
    const habitsRefs = scanYamlRefs(targetHabitsFile);
    const skillsRefs = scanYamlRefs(targetSkillsFile);
    const m = ensureMetaShape(metaDoc);

    const milestonesByGoal = new Map();
    for (const ms of planState.plan.milestones) {
      const msMeta = m.milestones[ms.id];
      const doneAt = typeof msMeta?.doneAt === 'string' ? msMeta.doneAt : null;
      const done = doneAt !== null;
      const overdue = Boolean(ms.targetDate && ms.targetDate < today && !done);
      const list = milestonesByGoal.get(ms.goalId) ?? [];
      list.push({
        id: ms.id,
        title: ms.title,
        targetDate: ms.targetDate ?? null,
        done,
        doneAt,
        overdue,
      });
      milestonesByGoal.set(ms.goalId, list);
    }

    const counts = { short: 0, mid: 0, long: 0, open: 0, completed: 0 };
    const allGoals = planState.plan.goals.map((g) => {
      const gMeta = m.goals[g.id];
      const explicitHorizon = gMeta && HORIZONS.has(gMeta.horizon) ? gMeta.horizon : null;
      const horizon = explicitHorizon ?? deriveHorizon(g.targetDate, today);
      const horizonSource = explicitHorizon ? 'explicit' : 'derived';
      const overdue = Boolean(g.targetDate && g.targetDate < today && g.status !== 'completed' && g.status !== 'paused');
      const msList = milestonesByGoal.get(g.id) ?? [];
      const progress = msList.length > 0 ? { done: msList.filter((x) => x.done).length, total: msList.length } : null;
      const habitCount = habitsRefs.readable ? (habitsRefs.goalIds.get(g.id)?.length ?? 0) : 0;
      const skillCount = skillsRefs.readable ? (skillsRefs.goalIds.get(g.id)?.length ?? 0) : 0;

      if (g.status === 'completed') counts.completed += 1;
      else counts.open += 1;
      counts[horizon] += 1;

      return {
        id: g.id,
        title: g.title,
        successCriteria: g.successCriteria,
        targetDate: g.targetDate ?? null,
        status: g.status,
        note: g.note ?? null,
        horizon,
        horizonSource,
        overdue,
        progress,
        links: { habits: habitCount, skills: skillCount },
        milestones: msList,
      };
    });

    const filteredGoals = allGoals.filter((g) => {
      if (horizonFilter && horizonFilter !== 'all' && g.horizon !== horizonFilter) return false;
      if (statusFilter === 'open' && g.status === 'completed') return false;
      if (statusFilter === 'completed' && g.status !== 'completed') return false;
      return true;
    });

    const pt = m.profitTargets[activeMonth] ?? null;
    let realizedYen = null;
    let realizedState = null;
    if (typeof getRealizedProfit === 'function') {
      try {
        const res = getRealizedProfit(activeMonth);
        if (res && typeof res === 'object') {
          realizedYen = typeof res.realizedYen === 'number' ? res.realizedYen : null;
          realizedState = typeof res.realizedState === 'string' ? res.realizedState : null;
        }
      } catch {
        realizedYen = null;
        realizedState = 'unavailable';
      }
    }

    return {
      revision: planState.revision,
      year: planState.plan.year,
      vision: planState.plan.vision
        ? { year: planState.plan.vision.year, text: planState.plan.vision.text, status: planState.plan.vision.status }
        : null,
      profitTarget: {
        month: activeMonth,
        targetYen: pt ? pt.targetYen : null,
        goalId: pt ? (pt.goalId ?? null) : null,
        realizedYen,
        realizedState,
      },
      goals: filteredGoals,
      counts,
      capabilities: { writable: true, reason: null },
      fetchedAt: new Date(nowMs).toISOString(),
    };
  }

  function pruneMetaOrphans(metaDoc, plan) {
    const m = ensureMetaShape(metaDoc);
    const goalIds = new Set(plan.goals.map((g) => g.id));
    const msIds = new Set(plan.milestones.map((x) => x.id));
    for (const id of Object.keys(m.goals)) {
      if (!goalIds.has(id)) delete m.goals[id];
    }
    for (const id of Object.keys(m.milestones)) {
      if (!msIds.has(id)) delete m.milestones[id];
    }
    for (const target of Object.values(m.profitTargets)) {
      if (target && target.goalId && !goalIds.has(target.goalId)) target.goalId = null;
    }
  }

  function mutatePlan({ baseRevision = null, editPlan, editMeta = null }) {
    return meta.mutate((metaDoc) => {
      ensureMetaShape(metaDoc);
      const current = readPlanState();
      if (!current.ok) {
        if (current.reason === 'plan_unsupported_shape') {
          throw conflict('plan_unsupported_shape', 'plan.yamlの書式が自動更新対象外のため、書き込みできません。');
        }
        throw new BridgeError(503, 'goals_unavailable', '目標ファイル（plan.yaml）を読み込めません。', { retryable: true });
      }
      if (baseRevision && baseRevision !== current.revision) {
        throw new BridgeError(409, 'plan_conflict', '別の場所で目標が更新されました。最新を読み込んでください。', {
          details: { snapshot: buildSnapshot(current, metaDoc) },
        });
      }

      const planCopy = structuredClone(current.plan);
      const result = editPlan(planCopy, metaDoc);
      validatePlanStructure(planCopy);

      const serialized = serializeOwnerPlanYaml(planCopy);
      if (Buffer.byteLength(serialized, 'utf8') > MAX_PLAN_BYTES) {
        throw badRequest('goal_invalid', 'plan.yamlのサイズが上限（64KiB）を超えます。');
      }
      if (containsSecretText(serialized)) {
        throw badRequest('goal_invalid', '秘密情報に見える文字列は保存できません。');
      }

      atomicWriteText(targetPlanFile, serialized, current.mode);

      // Step 6: read-back verification with restore on failure
      let verified;
      try {
        const readBack = readRegularFileChecked(targetPlanFile);
        const reparsed = parseOwnerPlanYaml(readBack.text);
        if (!reparsed.supported) throw new Error('reparse_unsupported');
        validatePlanStructure(reparsed.plan);
        verified = { ok: true, plan: reparsed.plan, bytes: readBack.bytes, mode: readBack.mode, revision: hashRevision(readBack.bytes) };
      } catch {
        try { atomicWriteText(targetPlanFile, current.bytes.toString('utf8'), current.mode); } catch {}
        throw new BridgeError(500, 'plan_write_verification_failed', 'plan.yamlの保存後検証に失敗したため元に戻しました。');
      }

      if (typeof onAfterPlanWrite === 'function') {
        onAfterPlanWrite(verified);
      }

      if (typeof editMeta === 'function') editMeta(metaDoc, result, verified.plan);
      pruneMetaOrphans(metaDoc, verified.plan);

      return buildSnapshot(verified, metaDoc);
    });
  }

  return {
    getProfitTarget(month = null) {
      const m = ensureMetaShape(meta.read());
      const activeMonth = month && MONTH_PATTERN.test(month) ? month : monthJst(now());
      const pt = m.profitTargets[activeMonth] ?? null;
      return { month: activeMonth, targetYen: pt ? pt.targetYen : null, goalId: pt ? (pt.goalId ?? null) : null };
    },

    list({ horizon = 'all', status = 'all', month = null } = {}) {
      if (horizon && horizon !== 'all' && !HORIZONS.has(horizon)) {
        throw badRequest('goal_invalid', 'horizonはshort・mid・long・allのいずれかを指定してください。');
      }
      if (status && !['open', 'completed', 'all'].includes(status)) {
        throw badRequest('goal_invalid', 'statusはopen・completed・allのいずれかを指定してください。');
      }
      const planState = readPlanState();
      if (!planState.ok) {
        if (planState.reason === 'plan_unsupported_shape') {
          return {
            revision: planState.revision ?? '',
            year: Number(todayJst(now()).slice(0, 4)),
            vision: null,
            profitTarget: { month: monthJst(now()), targetYen: null, goalId: null, realizedYen: null, realizedState: null },
            goals: [],
            counts: { short: 0, mid: 0, long: 0, open: 0, completed: 0 },
            capabilities: { writable: false, reason: 'plan_unsupported_shape' },
            fetchedAt: new Date(now()).toISOString(),
          };
        }
        throw new BridgeError(503, 'goals_unavailable', '目標ファイル（plan.yaml）を読み込めません。', { retryable: true });
      }
      return buildSnapshot(planState, meta.read(), { horizonFilter: horizon, statusFilter: status, month });
    },

    get(goalId) {
      validateId(goalId, 'id');
      const snap = this.list({ horizon: 'all', status: 'all' });
      const goal = snap.goals.find((g) => g.id === goalId);
      if (!goal) throw new BridgeError(404, 'goal_not_found', '目標が見つかりません。');
      return { goal, revision: snap.revision };
    },

    create({ body, actor }) {
      const isOwner = actor?.kind === 'owner';
      const title = validateLabel(body.title, 'title');
      const successCriteria = validateLabel(body.successCriteria, 'successCriteria');
      const targetDate = validateTargetDate(body.targetDate, 'targetDate');
      const note = body.note !== undefined && body.note !== null && String(body.note).trim() !== ''
        ? validateLabel(body.note, 'note')
        : null;
      const horizon = body.horizon !== undefined && body.horizon !== null && body.horizon !== ''
        ? String(body.horizon)
        : null;
      if (horizon !== null && !HORIZONS.has(horizon)) {
        throw badRequest('goal_invalid', 'horizonはshort・mid・longのいずれかを指定してください。');
      }

      let status;
      if (isOwner) {
        status = body.status !== undefined && body.status !== null ? String(body.status) : 'adopted';
        if (!['adopted', 'draft', 'paused'].includes(status)) {
          throw badRequest('goal_invalid', '新規作成時のstatusはadopted・draft・pausedのいずれかです。');
        }
      } else {
        if (body.status !== undefined && body.status !== null && body.status !== 'draft') {
          throw new BridgeError(403, 'owner_device_required', '草案以外のステータスで目標を作成できるのは社長の端末のみです。');
        }
        status = 'draft';
      }

      const customId = body.id !== undefined && body.id !== null && body.id !== '' ? validateId(body.id, 'id') : null;
      const baseRevision = typeof body.baseRevision === 'string' && body.baseRevision ? body.baseRevision : null;

      return mutatePlan({
        baseRevision,
        editPlan(plan) {
          if (plan.goals.length >= MAX_GOALS) {
            throw badRequest('goals_full', `目標は最大${MAX_GOALS}件までです。`);
          }
          const existing = new Set(plan.goals.map((g) => g.id));
          if (customId && existing.has(customId)) {
            throw badRequest('goal_duplicate', `同じ目標ID（${customId}）がすでに存在します。`);
          }
          const id = customId ?? generateId('g', now(), existing);
          const item = { id, title, successCriteria, targetDate, status };
          if (note !== null) item.note = note;
          plan.goals.push(item);
          return id;
        },
        editMeta(metaDoc, createdId) {
          if (horizon !== null) {
            metaDoc.goals[createdId] = { horizon, updatedAt: new Date(now()).toISOString() };
          }
        },
      });
    },

    update({ goalId, body, actor }) {
      validateId(goalId, 'id');
      const isOwner = actor?.kind === 'owner';
      const baseRevision = typeof body.baseRevision === 'string' && body.baseRevision ? body.baseRevision : null;

      if (!isOwner) {
        if (body.status !== undefined) requireOwnerActor(actor, '目標ステータスの変更');
        if (body.targetDate !== undefined) requireOwnerActor(actor, '目標期限の変更');
        if (body.horizon !== undefined) requireOwnerActor(actor, '目標区分の変更');
      }

      let nextHorizon = undefined;
      if (body.horizon !== undefined) {
        if (body.horizon === null || body.horizon === '') nextHorizon = null;
        else if (HORIZONS.has(String(body.horizon))) nextHorizon = String(body.horizon);
        else throw badRequest('goal_invalid', 'horizonはshort・mid・long・nullのいずれかです。');
      }

      return mutatePlan({
        baseRevision,
        editPlan(plan) {
          const goal = plan.goals.find((g) => g.id === goalId);
          if (!goal) throw new BridgeError(404, 'goal_not_found', '目標が見つかりません。');
          if (!isOwner && goal.status !== 'draft') {
            throw new BridgeError(403, 'owner_device_required', '採用済み・進行中の目標の編集は社長の端末からのみ行えます。');
          }
          if (body.title !== undefined) {
            goal.title = validateLabel(body.title, 'title');
            delete goal._raw?.title;
          }
          if (body.successCriteria !== undefined) {
            goal.successCriteria = validateLabel(body.successCriteria, 'successCriteria');
            delete goal._raw?.successCriteria;
          }
          if (body.targetDate !== undefined) {
            goal.targetDate = validateTargetDate(body.targetDate, 'targetDate');
            delete goal._raw?.targetDate;
          }
          if (body.status !== undefined) {
            const st = String(body.status);
            if (!GOAL_STATUSES.has(st)) {
              throw badRequest('goal_invalid', 'statusはadopted・draft・paused・completedのいずれかです。');
            }
            goal.status = st;
            delete goal._raw?.status;
          }
          if (body.note !== undefined) {
            if (body.note === null || String(body.note).trim() === '') {
              delete goal.note;
              delete goal._raw?.note;
            } else {
              goal.note = validateLabel(body.note, 'note');
              delete goal._raw?.note;
            }
          }
          return goalId;
        },
        editMeta(metaDoc) {
          if (nextHorizon === null) {
            delete metaDoc.goals[goalId];
          } else if (nextHorizon !== undefined) {
            metaDoc.goals[goalId] = { horizon: nextHorizon, updatedAt: new Date(now()).toISOString() };
          }
        },
      });
    },

    remove({ goalId, baseRevision = null, actor }) {
      validateId(goalId, 'id');
      requireOwnerActor(actor, '目標の削除');
      return mutatePlan({
        baseRevision,
        editPlan(plan) {
          const idx = plan.goals.findIndex((g) => g.id === goalId);
          if (idx < 0) throw new BridgeError(404, 'goal_not_found', '目標が見つかりません。');
          const habitsRefs = scanYamlRefs(targetHabitsFile);
          const skillsRefs = scanYamlRefs(targetSkillsFile);
          if (!habitsRefs.readable || !skillsRefs.readable) {
            throw new BridgeError(503, 'goals_refs_unavailable', '習慣・スキル台帳の参照を確認できないため削除できません。', { retryable: true });
          }
          const refList = [];
          for (const hid of habitsRefs.goalIds.get(goalId) ?? []) refList.push(`habit:${hid}`);
          for (const sid of skillsRefs.goalIds.get(goalId) ?? []) refList.push(`skill:${sid}`);
          const ownedMilestones = plan.milestones.filter((m) => m.goalId === goalId);
          for (const ms of ownedMilestones) {
            for (const sid of skillsRefs.milestoneIds.get(ms.id) ?? []) refList.push(`skill:${sid}`);
          }
          if (refList.length > 0) {
            throw new BridgeError(409, 'goal_in_use', '習慣またはスキルから参照されているため削除できません。', {
              details: { references: refList },
            });
          }
          plan.goals.splice(idx, 1);
          plan.milestones = plan.milestones.filter((m) => m.goalId !== goalId);
          return goalId;
        },
      });
    },

    addMilestone({ goalId, body, actor }) {
      validateId(goalId, 'goalId');
      const isOwner = actor?.kind === 'owner';
      const title = validateLabel(body.title, 'title');
      const targetDate = validateTargetDate(body.targetDate, 'targetDate');
      const customId = body.id !== undefined && body.id !== null && body.id !== '' ? validateId(body.id, 'id') : null;
      const baseRevision = typeof body.baseRevision === 'string' && body.baseRevision ? body.baseRevision : null;

      return mutatePlan({
        baseRevision,
        editPlan(plan) {
          const goal = plan.goals.find((g) => g.id === goalId);
          if (!goal) throw new BridgeError(404, 'goal_not_found', '目標が見つかりません。');
          if (!isOwner && goal.status !== 'draft') {
            throw new BridgeError(403, 'owner_device_required', '採用済み目標への節目追加は社長の端末からのみ行えます。');
          }
          if (plan.milestones.length >= MAX_MILESTONES) {
            throw badRequest('milestones_full', `節目は最大${MAX_MILESTONES}件までです。`);
          }
          const existing = new Set(plan.milestones.map((m) => m.id));
          if (customId && existing.has(customId)) {
            throw badRequest('milestone_duplicate', `同じ節目ID（${customId}）がすでに存在します。`);
          }
          const id = customId ?? generateId('m', now(), existing);
          plan.milestones.push({ id, goalId, title, targetDate });
          return id;
        },
      });
    },

    updateMilestone({ milestoneId, body, actor }) {
      validateId(milestoneId, 'milestoneId');
      const isOwner = actor?.kind === 'owner';
      const baseRevision = typeof body.baseRevision === 'string' && body.baseRevision ? body.baseRevision : null;
      const touchesPlan = body.title !== undefined || body.targetDate !== undefined;
      const touchesDone = body.done !== undefined;

      if (!isOwner) {
        if (touchesDone) requireOwnerActor(actor, '節目の達成切替');
        if (body.targetDate !== undefined) requireOwnerActor(actor, '節目の期限変更');
      }
      if (touchesDone && typeof body.done !== 'boolean') {
        throw badRequest('goal_invalid', 'doneはbooleanで指定してください。');
      }

      if (!touchesPlan && touchesDone) {
        return meta.mutate((metaDoc) => {
          ensureMetaShape(metaDoc);
          const current = readPlanState();
          if (!current.ok) {
            throw new BridgeError(503, 'goals_unavailable', '目標ファイル（plan.yaml）を読み込めません。', { retryable: true });
          }
          if (baseRevision && baseRevision !== current.revision) {
            throw new BridgeError(409, 'plan_conflict', '別の場所で目標が更新されました。最新を読み込んでください。', {
              details: { snapshot: buildSnapshot(current, metaDoc) },
            });
          }
          const ms = current.plan.milestones.find((m) => m.id === milestoneId);
          if (!ms) throw new BridgeError(404, 'milestone_not_found', '節目が見つかりません。');
          if (body.done) metaDoc.milestones[milestoneId] = { doneAt: new Date(now()).toISOString() };
          else delete metaDoc.milestones[milestoneId];
          return buildSnapshot(current, metaDoc);
        });
      }

      return mutatePlan({
        baseRevision,
        editPlan(plan) {
          const ms = plan.milestones.find((m) => m.id === milestoneId);
          if (!ms) throw new BridgeError(404, 'milestone_not_found', '節目が見つかりません。');
          const parentGoal = plan.goals.find((g) => g.id === ms.goalId);
          if (!isOwner && parentGoal?.status !== 'draft') {
            throw new BridgeError(403, 'owner_device_required', '採用済み目標の節目編集は社長の端末からのみ行えます。');
          }
          if (body.title !== undefined) {
            ms.title = validateLabel(body.title, 'title');
            delete ms._raw?.title;
          }
          if (body.targetDate !== undefined) {
            ms.targetDate = validateTargetDate(body.targetDate, 'targetDate');
            delete ms._raw?.targetDate;
          }
          return milestoneId;
        },
        editMeta(metaDoc) {
          if (touchesDone) {
            if (body.done) metaDoc.milestones[milestoneId] = { doneAt: new Date(now()).toISOString() };
            else delete metaDoc.milestones[milestoneId];
          }
        },
      });
    },

    removeMilestone({ milestoneId, baseRevision = null, actor }) {
      validateId(milestoneId, 'milestoneId');
      requireOwnerActor(actor, '節目の削除');
      return mutatePlan({
        baseRevision,
        editPlan(plan) {
          const idx = plan.milestones.findIndex((m) => m.id === milestoneId);
          if (idx < 0) throw new BridgeError(404, 'milestone_not_found', '節目が見つかりません。');
          const skillsRefs = scanYamlRefs(targetSkillsFile);
          if (!skillsRefs.readable) {
            throw new BridgeError(503, 'goals_refs_unavailable', 'スキル台帳の参照を確認できないため削除できません。', { retryable: true });
          }
          const refs = (skillsRefs.milestoneIds.get(milestoneId) ?? []).map((sid) => `skill:${sid}`);
          if (refs.length > 0) {
            throw new BridgeError(409, 'milestone_in_use', 'スキルから参照されているため削除できません。', {
              details: { references: refs },
            });
          }
          plan.milestones.splice(idx, 1);
          return milestoneId;
        },
      });
    },

    setProfitTarget({ month, body, actor }) {
      requireOwnerActor(actor, '月次利益目標の設定');
      if (typeof month !== 'string' || !MONTH_PATTERN.test(month)) {
        throw badRequest('goal_invalid', 'monthはYYYY-MM形式で指定してください。');
      }
      const rawTarget = body.targetYen;
      if (rawTarget !== null && (!Number.isInteger(rawTarget) || rawTarget < 0 || rawTarget > 1e12)) {
        throw badRequest('goal_invalid', 'targetYenは0以上1兆以下の整数またはnullで指定してください。');
      }
      const goalId = body.goalId !== undefined && body.goalId !== null && body.goalId !== ''
        ? validateId(body.goalId, 'goalId')
        : null;

      return meta.mutate((metaDoc) => {
        ensureMetaShape(metaDoc);
        const current = readPlanState();
        if (!current.ok) {
          throw new BridgeError(503, 'goals_unavailable', '目標ファイル（plan.yaml）を読み込めません。', { retryable: true });
        }
        if (goalId && !current.plan.goals.some((g) => g.id === goalId)) {
          throw new BridgeError(404, 'goal_not_found', '関連付ける目標が見つかりません。');
        }
        if (rawTarget === null) {
          delete metaDoc.profitTargets[month];
        } else {
          metaDoc.profitTargets[month] = { targetYen: rawTarget, goalId, setAt: new Date(now()).toISOString() };
        }
        return buildSnapshot(current, metaDoc, { month });
      });
    },
  };
}
