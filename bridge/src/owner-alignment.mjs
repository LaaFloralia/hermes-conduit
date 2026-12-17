// /v1/owner-alignment — Monet sparring -> Brain persistence -> Hortensia Japanese display
// for Routine, Goal, chronological Plan (計画：時系列やること), Mind, Principle, and Experience.
//
// Canonical structured store: `Brain/Personal/alignment.json` (schema laa.owner-alignment.v1).
// Projects managed blocks into `Brain/Personal/*.md` without ever overwriting owner prose,
// and live-merges Routine (`hq/owner/habits.yaml`), Goal (`hq/owner/plan.yaml`), and
// read-only Brain draft previews so Hortensia renders all 6 domains in natural Japanese.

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
import {
  containsSecretText,
  createOwnerGoalService,
  deriveHorizon,
  isValidIsoDate,
  parseOwnerPlanYaml,
  resolveOwnerPlanPath,
  todayJst,
} from './owner-goals.mjs';
import {
  createOwnerRoutineService,
  parseOwnerHabitsYaml,
  resolveOwnerHabitsPath,
} from './owner-routines.mjs';
import { resolveBrainRoot } from './config.mjs';

export const ALIGNMENT_SCHEMA = 'laa.owner-alignment.v1';
export const ALIGNMENT_SCHEMA_VERSION = 1;
const MAX_ITEMS = 300;
const MAX_STORE_BYTES = 512 * 1024;
const ID_PATTERN = /^[a-z0-9][a-z0-9_-]{0,79}$/;
const ALIGN_BEGIN = '<!-- alignment:begin -->';
const ALIGN_END = '<!-- alignment:end -->';
const VALID_STATUSES = new Set(['draft', 'adopted', 'paused', 'completed']);
const CONTROL_CHAR_PATTERN = /[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/;
const HORIZON_LABEL_JA = {
  short: '短期',
  mid: '中期',
  long: '長期',
};
const STATUS_LABEL_JA = {
  adopted: '確定',
  draft: '草案',
  paused: '保留',
  completed: '完了',
};

export const ALIGNMENT_CATEGORIES = [
  {
    id: 'plan',
    titleJa: '計画',
    subtitleJa: '時系列で進めるやること',
    shortEn: 'Plan',
    notePath: 'Personal/計画.md',
  },
  {
    id: 'routine',
    titleJa: 'ルーティン',
    subtitleJa: '日々の習慣と行動リズム',
    shortEn: 'Routine',
    notePath: 'Personal/習慣.md',
  },
  {
    id: 'goal',
    titleJa: '目標',
    subtitleJa: '到達点と達成条件',
    shortEn: 'Goal',
    notePath: 'Personal/目標.md',
  },
  {
    id: 'mind',
    titleJa: 'マインド',
    subtitleJa: '考え方と立て直し方',
    shortEn: 'Mind',
    notePath: 'Personal/マインドセット.md',
  },
  {
    id: 'principle',
    titleJa: '原則',
    subtitleJa: '判断基準と価値観',
    shortEn: 'Principle',
    notePath: 'Personal/原則.md',
  },
  {
    id: 'experience',
    titleJa: '経験',
    subtitleJa: '経歴・強み・学び',
    shortEn: 'Experience',
    notePath: 'Personal/経歴.md',
  },
];

const CATEGORY_MAP = new Map(ALIGNMENT_CATEGORIES.map((c) => [c.id, c]));

export function resolveOwnerAlignmentPath({ brainRoot = null, env = process.env } = {}) {
  if (env.LAA_OWNER_ALIGNMENT_PATH) return env.LAA_OWNER_ALIGNMENT_PATH;
  const root = brainRoot || resolveBrainRoot(env) || join(homedir(), 'Brain');
  return join(root, 'Personal', 'alignment.json');
}

function resolveMacNormalizedPath(root, relPath) {
  const direct = join(root, relPath);
  if (existsSync(direct)) return direct;
  const nfc = join(root, relPath.normalize('NFC'));
  if (existsSync(nfc)) return nfc;
  const nfd = join(root, relPath.normalize('NFD'));
  if (existsSync(nfd)) return nfd;
  return direct;
}

function assertSafeText(value, field, { required = false, maxLength = 800 } = {}) {
  if (value === undefined || value === null) {
    if (required) throw badRequest('alignment_invalid', `${field}を入力してください。`);
    return null;
  }
  if (typeof value !== 'string') {
    throw badRequest('alignment_invalid', `${field}は文字列で入力してください。`);
  }
  const trimmed = value.trim();
  if (!trimmed) {
    if (required) throw badRequest('alignment_invalid', `${field}を入力してください。`);
    return null;
  }
  if ([...trimmed].length > maxLength) {
    throw badRequest('alignment_invalid', `${field}は${maxLength}文字以内で入力してください。`);
  }
  if (CONTROL_CHAR_PATTERN.test(trimmed)) {
    throw badRequest('alignment_invalid', `${field}に制御文字は使えません。`);
  }
  if (containsSecretText(trimmed)) {
    throw badRequest('alignment_invalid', `${field}に秘密情報を含めることはできません。`);
  }
  return trimmed;
}

function validateCategory(raw, { allowAll = false } = {}) {
  const value = String(raw ?? '').trim().toLowerCase();
  if (allowAll && (!value || value === 'all')) return 'all';
  if (!CATEGORY_MAP.has(value)) {
    throw badRequest(
      'alignment_invalid',
      `categoryは ${ALIGNMENT_CATEGORIES.map((c) => c.id).join(' / ')} のいずれかを指定してください。`,
    );
  }
  return value;
}

function validateStatus(raw, fallback = 'draft') {
  if (raw === undefined || raw === null || raw === '') return fallback;
  const value = String(raw).trim().toLowerCase();
  if (!VALID_STATUSES.has(value)) {
    throw badRequest('alignment_invalid', 'statusは draft / adopted / paused / completed のいずれかを指定してください。');
  }
  return value;
}

function validateOptionalDate(raw, field = 'targetDate') {
  if (raw === undefined || raw === null || raw === '') return null;
  if (typeof raw !== 'string' || !isValidIsoDate(raw.trim())) {
    throw badRequest('alignment_invalid', `${field}は YYYY-MM-DD 形式で入力してください。`);
  }
  return raw.trim();
}

function validateStringList(raw, field, { maxItems = 12, maxLength = 200 } = {}) {
  if (raw === undefined || raw === null) return [];
  if (!Array.isArray(raw)) {
    throw badRequest('alignment_invalid', `${field}は配列で指定してください。`);
  }
  if (raw.length > maxItems) {
    throw badRequest('alignment_invalid', `${field}は${maxItems}件以内で指定してください。`);
  }
  const out = [];
  for (const entry of raw) {
    const clean = assertSafeText(entry, field, { required: false, maxLength });
    if (clean && !out.includes(clean)) out.push(clean);
  }
  return out;
}

function validateOrder(raw, fallback = 100) {
  if (raw === undefined || raw === null || raw === '') return fallback;
  const n = Number(raw);
  if (!Number.isFinite(n) || !Number.isInteger(n) || n < 0 || n > 100_000) {
    throw badRequest('alignment_invalid', 'orderは0〜100000の整数で指定してください。');
  }
  return n;
}

function validatePriority(raw) {
  if (raw === undefined || raw === null || raw === '') return null;
  const n = Number(raw);
  if (!Number.isFinite(n) || !Number.isInteger(n) || n < 1 || n > 99) {
    throw badRequest('alignment_invalid', 'priorityは1〜99の整数で指定してください。');
  }
  return n;
}

function validateItemId(raw) {
  if (typeof raw !== 'string' || !ID_PATTERN.test(raw)) {
    throw badRequest('alignment_invalid', '無効なIDです。');
  }
  return raw;
}

function atomicWriteFile(filePath, content, mode = 0o600) {
  const dir = dirname(filePath);
  mkdirSync(dir, { recursive: true, mode: 0o700 });
  if (existsSync(filePath)) {
    const st = lstatSync(filePath);
    if (st.isSymbolicLink()) {
      throw new BridgeError(500, 'alignment_symlink_refused', 'シンボリックリンク先へは書き込めません。');
    }
  }
  const tmp = join(dir, `.${basename(filePath)}.${process.pid}.${randomBytes(4).toString('hex')}.tmp`);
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
  chmodSync(filePath, mode);
}

function classifyNoteStatus(text) {
  const head = String(text ?? '').slice(0, 1500);
  const m = /(?:状態|status)\s*[:：]\s*([^\n]+)/i.exec(head);
  if (!m) return 'unmarked';
  const raw = m[1].trim();
  const lead = raw.split(/[（(。．\s]/, 1)[0].trim();
  for (const token of [lead, raw]) {
    const low = token.toLowerCase();
    if (token.includes('草案') || token.includes('暫定') || low.includes('draft')) return 'draft';
    if (token.includes('未記入') || low.includes('empty')) return 'unfilled';
    if (token.includes('採用済み') || low.includes('adopted')) return 'adopted';
  }
  return 'other';
}

function extractNoteCheckedDate(text) {
  const head = String(text ?? '').slice(0, 1500);
  const m = /最終確認\s*[:：]\s*([0-9]{4}-[0-9]{2}-[0-9]{2})/.exec(head);
  return m ? m[1] : null;
}

function draftId(category, key) {
  const digest = createHash('sha256').update(`${category}:${key}`).digest('hex').slice(0, 10);
  return `draft_${category}_${digest}`;
}

function readNoteTextSafe(brainRoot, relPath) {
  if (!brainRoot) return null;
  const full = resolveMacNormalizedPath(brainRoot, relPath);
  try {
    if (!existsSync(full)) return null;
    const st = lstatSync(full);
    if (st.isSymbolicLink() || !st.isFile()) return null;
    const realRoot = realpathSync(brainRoot);
    const realFile = realpathSync(full);
    if (!realFile.startsWith(`${realRoot}/`) && realFile !== realRoot) return null;
    return readFileSync(realFile, 'utf8');
  } catch {
    return null;
  }
}

function extractSection(markdown, headingText) {
  if (!markdown) return '';
  const lines = markdown.replace(/\r\n/g, '\n').split('\n');
  const out = [];
  let inside = false;
  for (const line of lines) {
    if (/^##\s+/.test(line)) {
      const title = line.replace(/^##\s+/, '').trim();
      if (inside) break;
      if (title === headingText) {
        inside = true;
        continue;
      }
    } else if (inside) {
      out.push(line);
    }
  }
  return out.join('\n');
}

function stripMarkdownInline(text) {
  return String(text ?? '')
    .replace(/\[([^\]]+)\]\([^)]+\)/g, '$1')
    .replace(/\*\*([^*]+)\*\*/g, '$1')
    .replace(/`([^`]+)`/g, '$1')
    .trim();
}

export function extractBrainDraftPreviews(brainRoot) {
  const previews = [];

  // 1. Chronological Plan preview from Personal/目標.md「2026年内」when not yet persisted
  const goalMd = readNoteTextSafe(brainRoot, 'Personal/目標.md');
  if (goalMd) {
    const yearSection = extractSection(goalMd, '2026年内');
    let idx = 0;
    for (const line of yearSection.split('\n')) {
      const m = /^\s*-\s+\[([ xX])\]\s+(.+)$/.exec(line);
      if (!m) continue;
      const done = m[1].toLowerCase() === 'x';
      const clean = stripMarkdownInline(m[2]);
      if (!clean) continue;
      idx += 1;
      previews.push({
        id: draftId('plan', clean),
        category: 'plan',
        titleJa: clean,
        bodyJa: 'Brain「目標」2026年内リストからの草案。Monetとの壁打ちで時期・順番・完了条件を確定できます。',
        detailJa: null,
        summaryEn: null,
        agentDirectives: [],
        status: done ? 'completed' : 'draft',
        statusLabelJa: done ? STATUS_LABEL_JA.completed : STATUS_LABEL_JA.draft,
        targetDate: '2026-12-31',
        timeframeJa: '2026年内',
        order: idx * 10,
        priority: idx,
        tags: ['draft-preview'],
        linkedGoalId: null,
        linkedHabitId: null,
        confirmedAt: null,
        confirmedBy: null,
        sourceNote: 'Personal/目標.md',
        origin: 'brain_draft',
        editable: true,
        updatedAt: null,
      });
    }
  }

  // 2. Mind preview from Personal/マインドセット.md「考え方」
  const mindMd = readNoteTextSafe(brainRoot, 'Personal/マインドセット.md');
  if (mindMd) {
    const thoughtSection = extractSection(mindMd, '考え方');
    let idx = 0;
    for (const line of thoughtSection.split('\n')) {
      const m = /^\s*\d+\.\s+\*\*([^*]+)\*\*\s*(.*)$/.exec(line);
      if (!m) continue;
      const titleJa = stripMarkdownInline(m[1]).replace(/[。．]$/, '');
      const bodyJa = stripMarkdownInline(m[2]);
      if (!titleJa) continue;
      idx += 1;
      previews.push({
        id: draftId('mind', titleJa),
        category: 'mind',
        titleJa,
        bodyJa: bodyJa || titleJa,
        detailJa: null,
        summaryEn: null,
        agentDirectives: [],
        status: 'draft',
        statusLabelJa: STATUS_LABEL_JA.draft,
        targetDate: null,
        timeframeJa: null,
        order: idx * 10,
        priority: idx,
        tags: ['draft-preview'],
        linkedGoalId: null,
        linkedHabitId: null,
        confirmedAt: null,
        confirmedBy: null,
        sourceNote: 'Personal/マインドセット.md',
        origin: 'brain_draft',
        editable: true,
        updatedAt: null,
      });
    }
  }

  // 3. Principle preview from Personal/原則.md「価値観の順位」
  const principleMd = readNoteTextSafe(brainRoot, 'Personal/原則.md');
  if (principleMd) {
    const valueSection = extractSection(principleMd, '価値観の順位');
    let idx = 0;
    for (const line of valueSection.split('\n')) {
      if (!line.trim().startsWith('|')) continue;
      const cells = line.split('|').slice(1, -1).map((c) => stripMarkdownInline(c));
      if (cells.length < 3) continue;
      if (cells[0] === '順位' || /^-+$/.test(cells[0])) continue;
      const [rank, name, meaning, question = ''] = cells;
      if (!name) continue;
      idx += 1;
      previews.push({
        id: draftId('principle', `${rank}:${name}`),
        category: 'principle',
        titleJa: `${rank}｜${name}`,
        bodyJa: meaning || name,
        detailJa: question ? `問い: ${question}` : null,
        summaryEn: null,
        agentDirectives: [],
        status: 'draft',
        statusLabelJa: STATUS_LABEL_JA.draft,
        targetDate: null,
        timeframeJa: rank,
        order: idx * 10,
        priority: idx,
        tags: ['draft-preview'],
        linkedGoalId: null,
        linkedHabitId: null,
        confirmedAt: null,
        confirmedBy: null,
        sourceNote: 'Personal/原則.md',
        origin: 'brain_draft',
        editable: true,
        updatedAt: null,
      });
    }
  }

  // 4. Experience preview from Personal/経歴.md「年表」
  const expMd = readNoteTextSafe(brainRoot, 'Personal/経歴.md');
  if (expMd) {
    const timelineSection = extractSection(expMd, '年表');
    let idx = 0;
    for (const line of timelineSection.split('\n')) {
      if (!line.trim().startsWith('|')) continue;
      const cells = line.split('|').slice(1, -1).map((c) => stripMarkdownInline(c));
      if (cells.length < 2) continue;
      if (cells[0] === '時期' || /^-+$/.test(cells[0])) continue;
      const [period, eventText, certainty = ''] = cells;
      if (!period || !eventText) continue;
      idx += 1;
      previews.push({
        id: draftId('experience', `${period}:${eventText.slice(0, 32)}`),
        category: 'experience',
        titleJa: period,
        bodyJa: eventText,
        detailJa: certainty ? `確度: ${certainty}` : null,
        summaryEn: null,
        agentDirectives: [],
        status: 'draft',
        statusLabelJa: STATUS_LABEL_JA.draft,
        targetDate: null,
        timeframeJa: period,
        order: idx * 10,
        priority: idx,
        tags: ['draft-preview'],
        linkedGoalId: null,
        linkedHabitId: null,
        confirmedAt: null,
        confirmedBy: null,
        sourceNote: 'Personal/経歴.md',
        origin: 'brain_draft',
        editable: true,
        updatedAt: null,
      });
    }
  }

  return previews;
}

function buildLiveRoutineItems(habitsFile) {
  if (!habitsFile || !existsSync(habitsFile)) return [];
  try {
    const doc = parseOwnerHabitsYaml(readFileSync(habitsFile, 'utf8'));
    return (doc.habits ?? []).map((h, idx) => ({
      id: `habit_${h.id}`,
      category: 'routine',
      titleJa: h.name,
      bodyJa: h.action || h.name,
      detailJa: h.firstStep ? `最初の一歩: ${h.firstStep}` : null,
      summaryEn: null,
      agentDirectives: [],
      status: VALID_STATUSES.has(h.status) ? h.status : 'adopted',
      statusLabelJa: STATUS_LABEL_JA[h.status] ?? STATUS_LABEL_JA.adopted,
      targetDate: null,
      timeframeJa: h.time ? `${h.period} ${h.time}` : (h.period || '随時'),
      order: (idx + 1) * 10,
      priority: null,
      tags: h.time ? ['timed'] : ['flexible'],
      linkedGoalId: h.goalId ?? null,
      linkedHabitId: h.id,
      confirmedAt: null,
      confirmedBy: h.status === 'adopted' ? 'owner' : null,
      sourceNote: 'Personal/習慣.md',
      origin: 'habits',
      editable: false,
      updatedAt: null,
    }));
  } catch {
    return [];
  }
}

function buildLiveGoalItems(planFile, todayIso) {
  if (!planFile || !existsSync(planFile)) return [];
  try {
    const parsed = parseOwnerPlanYaml(readFileSync(planFile, 'utf8'));
    const plan = parsed?.supported ? parsed.plan : null;
    if (!plan) return [];
    const milestonesByGoal = new Map();
    for (const ms of plan.milestones ?? []) {
      const list = milestonesByGoal.get(ms.goalId) ?? [];
      list.push(ms);
      milestonesByGoal.set(ms.goalId, list);
    }
    return (plan.goals ?? []).map((g, idx) => {
      const horizon = deriveHorizon(g.targetDate, todayIso);
      const msList = milestonesByGoal.get(g.id) ?? [];
      const detailParts = [];
      if (g.note) detailParts.push(g.note);
      if (msList.length > 0) {
        detailParts.push(`節目: ${msList.map((m) => m.title).join(' / ')}`);
      }
      return {
        id: `goal_${g.id}`,
        category: 'goal',
        titleJa: g.title,
        bodyJa: g.successCriteria || g.title,
        detailJa: detailParts.length ? detailParts.join('\n') : null,
        summaryEn: null,
        agentDirectives: [],
        status: VALID_STATUSES.has(g.status) ? g.status : 'draft',
        statusLabelJa: STATUS_LABEL_JA[g.status] ?? STATUS_LABEL_JA.draft,
        targetDate: g.targetDate ?? null,
        timeframeJa: g.targetDate ? `${g.targetDate}（${HORIZON_LABEL_JA[horizon]}）` : HORIZON_LABEL_JA[horizon],
        order: (idx + 1) * 10,
        priority: null,
        tags: [horizon],
        linkedGoalId: g.id,
        linkedHabitId: null,
        confirmedAt: null,
        confirmedBy: g.status === 'adopted' ? 'owner' : null,
        sourceNote: 'Personal/目標.md',
        origin: 'plan_yaml',
        editable: false,
        updatedAt: null,
      };
    });
  } catch {
    return [];
  }
}

function comparePlanChronological(a, b) {
  const aDone = a.status === 'completed';
  const bDone = b.status === 'completed';
  if (aDone !== bDone) return aDone ? 1 : -1;
  if (!aDone) {
    const aHasDate = Boolean(a.targetDate);
    const bHasDate = Boolean(b.targetDate);
    if (aHasDate && bHasDate && a.targetDate !== b.targetDate) {
      return a.targetDate < b.targetDate ? -1 : 1;
    }
    if (aHasDate !== bHasDate) return aHasDate ? -1 : 1;
  } else if (a.targetDate && b.targetDate && a.targetDate !== b.targetDate) {
    return a.targetDate > b.targetDate ? -1 : 1;
  }
  const orderDiff = (a.order ?? 100) - (b.order ?? 100);
  if (orderDiff !== 0) return orderDiff;
  return String(a.id).localeCompare(String(b.id));
}

function compareStandardOrder(a, b) {
  const statusRank = { adopted: 0, draft: 1, paused: 2, completed: 3 };
  const sDiff = (statusRank[a.status] ?? 9) - (statusRank[b.status] ?? 9);
  if (sDiff !== 0) return sDiff;
  const orderDiff = (a.order ?? 100) - (b.order ?? 100);
  if (orderDiff !== 0) return orderDiff;
  return String(a.id).localeCompare(String(b.id));
}

function sortItemsForCategory(category, items) {
  const copy = [...items];
  if (category === 'plan') {
    copy.sort(comparePlanChronological);
  } else {
    copy.sort(compareStandardOrder);
  }
  return copy;
}

function renderManagedBlock(category, items) {
  const sorted = sortItemsForCategory(category, items);
  if (sorted.length === 0) {
    return '_壁打ちで確定した項目はここに同期されます（未確定・0件）。_';
  }
  const lines = [];
  for (const item of sorted) {
    const badgeParts = [item.status];
    if (item.targetDate) badgeParts.push(item.targetDate);
    else if (item.timeframeJa) badgeParts.push(item.timeframeJa);
    if (item.summaryEn) badgeParts.push(`en: ${item.summaryEn}`);
    const prefix = category === 'plan'
      ? (item.status === 'completed' ? '- [x]' : '- [ ]')
      : '-';
    const timeTag = item.timeframeJa ? `（${item.timeframeJa}）` : (item.targetDate ? `（${item.targetDate}）` : '');
    const bodySuffix = item.bodyJa && item.bodyJa !== item.titleJa ? ` — ${item.bodyJa}` : '';
    lines.push(`${prefix} **${item.titleJa}**${timeTag}${bodySuffix} \`[${badgeParts.join(' | ')}]\``);
    if (item.detailJa) {
      lines.push(`  - 補足: ${item.detailJa.replace(/\n+/g, ' / ')}`);
    }
    if (Array.isArray(item.agentDirectives) && item.agentDirectives.length > 0) {
      lines.push(`  - Agent directives: ${item.agentDirectives.join('; ')}`);
    }
  }
  return lines.join('\n');
}

function updateNoteManagedBlock(notePath, category, items) {
  const blockContent = `${ALIGN_BEGIN}\n${renderManagedBlock(category, items)}\n${ALIGN_END}`;
  if (!existsSync(notePath)) {
    const meta = CATEGORY_MAP.get(category);
    const fresh = [
      `状態: 草案（Monet壁打ち連携ノート）`,
      `最終確認: ${todayJst()}`,
      '',
      `Summary (EN): Structured owner ${meta.shortEn.toLowerCase()} synchronized with Hortensia (Plan › Align).`,
      '',
      '## 確定・同期項目（Monet壁打ち連携）',
      '',
      blockContent,
      '',
    ].join('\n');
    atomicWriteFile(notePath, fresh, 0o644);
    return { path: notePath, updated: true, created: true };
  }

  const current = readFileSync(notePath, 'utf8');
  const startIdx = current.indexOf(ALIGN_BEGIN);
  const endIdx = current.indexOf(ALIGN_END);
  let next;
  if (startIdx >= 0 && endIdx > startIdx) {
    next = `${current.slice(0, startIdx)}${blockContent}${current.slice(endIdx + ALIGN_END.length)}`;
  } else {
    const sep = current.endsWith('\n') ? '\n' : '\n\n';
    next = `${current}${sep}## 確定・同期項目（Monet壁打ち連携）\n\n${blockContent}\n`;
  }
  if (next === current) {
    return { path: notePath, updated: false, created: false };
  }
  atomicWriteFile(notePath, next, 0o644);
  return { path: notePath, updated: true, created: false };
}

function defaultStoreDoc(nowIso) {
  const categories = {};
  for (const cat of ALIGNMENT_CATEGORIES) {
    categories[cat.id] = {
      notePath: cat.notePath,
      titleJa: cat.titleJa,
      subtitleJa: cat.subtitleJa,
      shortEn: cat.shortEn,
      lastConfirmedAt: null,
    };
  }
  return {
    schema: ALIGNMENT_SCHEMA,
    schemaVersion: ALIGNMENT_SCHEMA_VERSION,
    updatedAt: nowIso,
    categories,
    dismissedDraftIds: [],
    items: [],
  };
}

export function createOwnerAlignmentService({
  dir = null,
  brainRoot = null,
  alignmentFile = null,
  habitsFile = null,
  planFile = null,
  now = () => Date.now(),
} = {}) {
  const resolvedBrainRoot = brainRoot || resolveBrainRoot();
  const resolvedAlignmentFile = alignmentFile || resolveOwnerAlignmentPath({ brainRoot: resolvedBrainRoot });
  const resolvedHabitsFile = habitsFile || resolveOwnerHabitsPath();
  const resolvedPlanFile = planFile || resolveOwnerPlanPath();

  function readStore() {
    if (!existsSync(resolvedAlignmentFile)) {
      const doc = defaultStoreDoc(new Date(now()).toISOString());
      return { doc, revision: computeRevision(doc), exists: false };
    }
    const raw = readFileSync(resolvedAlignmentFile, 'utf8');
    if (Buffer.byteLength(raw, 'utf8') > MAX_STORE_BYTES) {
      throw new BridgeError(503, 'alignment_store_too_large', 'alignment.jsonが上限サイズを超えています。');
    }
    let parsed;
    try {
      parsed = JSON.parse(raw);
    } catch {
      throw new BridgeError(503, 'alignment_store_corrupt', 'alignment.jsonのJSON形式が不正です。');
    }
    if (!parsed || typeof parsed !== 'object' || !Array.isArray(parsed.items)) {
      throw new BridgeError(503, 'alignment_store_corrupt', 'alignment.jsonの構造が不正です。');
    }
    const doc = {
      schema: ALIGNMENT_SCHEMA,
      schemaVersion: ALIGNMENT_SCHEMA_VERSION,
      updatedAt: typeof parsed.updatedAt === 'string' ? parsed.updatedAt : new Date(now()).toISOString(),
      categories: parsed.categories && typeof parsed.categories === 'object' ? parsed.categories : defaultStoreDoc(new Date(now()).toISOString()).categories,
      dismissedDraftIds: Array.isArray(parsed.dismissedDraftIds) ? parsed.dismissedDraftIds.filter((x) => typeof x === 'string') : [],
      items: parsed.items.map(normalizeStoredItem).filter(Boolean),
    };
    return { doc, revision: computeRevision(doc), exists: true };
  }

  function normalizeStoredItem(raw) {
    if (!raw || typeof raw !== 'object') return null;
    if (!CATEGORY_MAP.has(raw.category)) return null;
    const status = VALID_STATUSES.has(raw.status) ? raw.status : 'draft';
    return {
      id: String(raw.id),
      category: raw.category,
      titleJa: String(raw.titleJa ?? ''),
      bodyJa: String(raw.bodyJa ?? raw.titleJa ?? ''),
      detailJa: typeof raw.detailJa === 'string' && raw.detailJa.trim() ? raw.detailJa.trim() : null,
      summaryEn: typeof raw.summaryEn === 'string' && raw.summaryEn.trim() ? raw.summaryEn.trim() : null,
      agentDirectives: Array.isArray(raw.agentDirectives) ? raw.agentDirectives.map(String) : [],
      status,
      targetDate: typeof raw.targetDate === 'string' && isValidIsoDate(raw.targetDate) ? raw.targetDate : null,
      timeframeJa: typeof raw.timeframeJa === 'string' && raw.timeframeJa.trim() ? raw.timeframeJa.trim() : null,
      order: Number.isInteger(raw.order) ? raw.order : 100,
      priority: Number.isInteger(raw.priority) ? raw.priority : null,
      tags: Array.isArray(raw.tags) ? raw.tags.map(String) : [],
      linkedGoalId: typeof raw.linkedGoalId === 'string' && raw.linkedGoalId ? raw.linkedGoalId : null,
      linkedHabitId: typeof raw.linkedHabitId === 'string' && raw.linkedHabitId ? raw.linkedHabitId : null,
      sourceDraftId: typeof raw.sourceDraftId === 'string' && raw.sourceDraftId ? raw.sourceDraftId : null,
      confirmedAt: typeof raw.confirmedAt === 'string' && isValidIsoDate(raw.confirmedAt) ? raw.confirmedAt : null,
      confirmedBy: raw.confirmedBy === 'owner' ? 'owner' : null,
      sourceNote: typeof raw.sourceNote === 'string' && raw.sourceNote ? raw.sourceNote : CATEGORY_MAP.get(raw.category).notePath,
      updatedAt: typeof raw.updatedAt === 'string' ? raw.updatedAt : null,
    };
  }

  function computeRevision(doc) {
    const hash = createHash('sha256')
      .update(JSON.stringify({ items: doc.items, dismissedDraftIds: doc.dismissedDraftIds }))
      .digest('hex')
      .slice(0, 16);
    return `aln_${hash}`;
  }

  function writeStore(doc) {
    doc.updatedAt = new Date(now()).toISOString();
    const serialized = `${JSON.stringify(doc, null, 2)}\n`;
    atomicWriteFile(resolvedAlignmentFile, serialized, 0o600);
  }

  function projectToBrainMarkdown(doc, touchedCategories = null) {
    if (!resolvedBrainRoot || !existsSync(resolvedBrainRoot)) return [];
    const results = [];
    const targets = touchedCategories
      ? ALIGNMENT_CATEGORIES.filter((c) => touchedCategories.includes(c.id))
      : ALIGNMENT_CATEGORIES;
    for (const cat of targets) {
      const catItems = doc.items.filter((it) => it.category === cat.id);
      if (catItems.length === 0 && cat.id !== 'plan') continue;
      const notePath = resolveMacNormalizedPath(resolvedBrainRoot, cat.notePath);
      results.push({
        category: cat.id,
        ...updateNoteManagedBlock(notePath, cat.id, catItems),
      });
    }
    return results;
  }

  function decorateItem(item, todayIso) {
    const status = VALID_STATUSES.has(item.status) ? item.status : 'draft';
    const overdue = Boolean(item.targetDate && status !== 'completed' && item.targetDate < todayIso);
    return {
      ...item,
      status,
      statusLabelJa: STATUS_LABEL_JA[status] ?? STATUS_LABEL_JA.draft,
      overdue,
      origin: item.origin ?? 'alignment',
      editable: item.editable ?? true,
    };
  }

  function buildMergedSnapshot({ category = 'all', status = 'all' } = {}) {
    const filterCategory = validateCategory(category, { allowAll: true });
    const filterStatus = status && status !== 'all' ? validateStatus(status) : 'all';
    const todayIso = todayJst(now());
    const { doc, revision } = readStore();

    const persistedItems = doc.items.map((item) => decorateItem({ ...item, origin: 'alignment', editable: true }, todayIso));
    const replacedDrafts = new Set([
      ...doc.dismissedDraftIds,
      ...doc.items.map((i) => i.sourceDraftId).filter(Boolean),
    ]);
    const linkedGoalIds = new Set(doc.items.map((i) => i.linkedGoalId).filter(Boolean));
    const linkedHabitIds = new Set(doc.items.map((i) => i.linkedHabitId).filter(Boolean));

    const liveRoutines = buildLiveRoutineItems(resolvedHabitsFile)
      .filter((item) => !linkedHabitIds.has(item.linkedHabitId))
      .map((item) => decorateItem(item, todayIso));
    const liveGoals = buildLiveGoalItems(resolvedPlanFile, todayIso)
      .filter((item) => !linkedGoalIds.has(item.linkedGoalId))
      .map((item) => decorateItem(item, todayIso));
    const draftPreviews = extractBrainDraftPreviews(resolvedBrainRoot)
      .filter((item) => !replacedDrafts.has(item.id))
      .map((item) => decorateItem(item, todayIso));

    const allByCategory = new Map(ALIGNMENT_CATEGORIES.map((c) => [c.id, []]));
    for (const item of [...persistedItems, ...liveRoutines, ...liveGoals, ...draftPreviews]) {
      const bucket = allByCategory.get(item.category);
      if (bucket) bucket.push(item);
    }

    const categoryMeta = [];
    const mergedItems = [];
    const byCategorySummary = {};
    let total = 0;
    let adopted = 0;
    let draft = 0;
    let completed = 0;

    for (const cat of ALIGNMENT_CATEGORIES) {
      const sorted = sortItemsForCategory(cat.id, allByCategory.get(cat.id) ?? []);
      const counts = {
        total: sorted.length,
        adopted: sorted.filter((i) => i.status === 'adopted').length,
        draft: sorted.filter((i) => i.status === 'draft').length,
        paused: sorted.filter((i) => i.status === 'paused').length,
        completed: sorted.filter((i) => i.status === 'completed').length,
      };
      byCategorySummary[cat.id] = counts;
      total += counts.total;
      adopted += counts.adopted;
      draft += counts.draft;
      completed += counts.completed;

      const noteText = readNoteTextSafe(resolvedBrainRoot, cat.notePath);
      const noteStatus = noteText ? classifyNoteStatus(noteText) : 'missing';
      const lastConfirmedAt = doc.categories?.[cat.id]?.lastConfirmedAt ?? extractNoteCheckedDate(noteText);

      categoryMeta.push({
        id: cat.id,
        titleJa: cat.titleJa,
        subtitleJa: cat.subtitleJa,
        shortEn: cat.shortEn,
        notePath: cat.notePath,
        noteStatus,
        lastConfirmedAt,
        counts,
      });

      if (filterCategory === 'all' || filterCategory === cat.id) {
        for (const item of sorted) {
          if (filterStatus === 'all' || item.status === filterStatus) {
            mergedItems.push(item);
          }
        }
      }
    }

    return {
      schema: ALIGNMENT_SCHEMA,
      revision,
      updatedAt: doc.updatedAt,
      today: todayIso,
      capabilities: {
        writable: true,
        brainSync: Boolean(resolvedBrainRoot && existsSync(resolvedBrainRoot)),
      },
      summary: {
        total,
        adopted,
        draft,
        completed,
        byCategory: byCategorySummary,
      },
      categories: categoryMeta,
      items: mergedItems,
    };
  }

  function maybeSyncOwnerYaml(item, body, actor) {
    if (!body.syncOwner || !dir) return;
    if (item.category === 'goal' && !item.linkedGoalId) {
      try {
        const goalService = createOwnerGoalService({
          dir,
          now,
          planFile: resolvedPlanFile,
          habitsFile: resolvedHabitsFile,
        });
        const res = goalService.create({
          body: {
            title: item.titleJa,
            successCriteria: item.bodyJa || item.titleJa,
            targetDate: item.targetDate ?? null,
            status: actor?.kind === 'owner' ? item.status : 'draft',
            note: item.detailJa ?? null,
          },
          actor: actor ?? { kind: 'agent' },
        });
        const created = res.goals.find((g) => g.title === item.titleJa);
        if (created) item.linkedGoalId = created.id;
      } catch {
        // Keep Brain persistence independent if plan.yaml schema rejects an optional field.
      }
    } else if (item.category === 'routine' && !item.linkedHabitId) {
      try {
        const routineService = createOwnerRoutineService({
          dir,
          now,
          habitsFile: resolvedHabitsFile,
        });
        const res = routineService.create({
          body: {
            name: item.titleJa,
            period: item.timeframeJa || '随時',
            action: item.bodyJa || item.titleJa,
            firstStep: item.detailJa || item.titleJa,
            status: item.status === 'adopted' ? 'adopted' : 'draft',
          },
        });
        const created = (res.items ?? []).find((r) => r.name === item.titleJa);
        if (created) item.linkedHabitId = created.id;
      } catch {
        // Keep Brain persistence independent if habits.yaml rejects an optional field.
      }
    }
  }

  function assertAgentAdoptionGuard(status, body, actor) {
    if (status === 'adopted' && actor?.kind === 'agent' && body.confirmedBy !== 'owner') {
      throw badRequest(
        'owner_confirmation_required',
        'エージェントから status=adopted へ確定するには社長合意の証跡（confirmedBy="owner"）が必要です。',
      );
    }
  }

  function createItem({ body = {}, actor = { kind: 'owner' } } = {}) {
    const { doc, revision } = readStore();
    if (body.baseRevision && body.baseRevision !== revision) {
      throw conflict('alignment_revision_conflict', '他の場所で更新されました。最新の状態を読み込んでください。');
    }
    if (doc.items.length >= MAX_ITEMS) {
      throw badRequest('alignment_limit_reached', `登録上限（${MAX_ITEMS}件）に達しています。`);
    }

    const category = validateCategory(body.category);
    const titleJa = assertSafeText(body.titleJa, 'タイトル（日本語）', { required: true, maxLength: 200 });
    const bodyJa = assertSafeText(body.bodyJa ?? titleJa, '内容（日本語）', { required: true, maxLength: 1000 });
    const detailJa = assertSafeText(body.detailJa, '補足（日本語）', { required: false, maxLength: 1000 });
    const summaryEn = assertSafeText(body.summaryEn, 'summaryEn', { required: false, maxLength: 320 });
    const agentDirectives = validateStringList(body.agentDirectives, 'agentDirectives');
    const status = validateStatus(body.status, actor?.kind === 'owner' ? 'adopted' : 'draft');
    assertAgentAdoptionGuard(status, body, actor);
    const targetDate = validateOptionalDate(body.targetDate, 'targetDate');
    const timeframeJa = assertSafeText(body.timeframeJa, '時期・区分', { required: false, maxLength: 80 });
    const order = validateOrder(body.order, (doc.items.filter((i) => i.category === category).length + 1) * 10);
    const priority = validatePriority(body.priority);
    const tags = validateStringList(body.tags, 'tags', { maxItems: 10, maxLength: 40 });
    const id = body.id ? validateItemId(body.id) : `aln_${category}_${randomBytes(5).toString('hex')}`;
    if (doc.items.some((i) => i.id === id)) {
      throw conflict('alignment_id_exists', `ID ${id} はすでに存在します。`);
    }

    const todayIso = todayJst(now());
    const confirmedByOwner = status === 'adopted' && (actor?.kind === 'owner' || body.confirmedBy === 'owner');
    const item = {
      id,
      category,
      titleJa,
      bodyJa,
      detailJa,
      summaryEn,
      agentDirectives,
      status,
      targetDate,
      timeframeJa,
      order,
      priority,
      tags,
      linkedGoalId: typeof body.linkedGoalId === 'string' && body.linkedGoalId.trim() ? body.linkedGoalId.trim() : null,
      linkedHabitId: typeof body.linkedHabitId === 'string' && body.linkedHabitId.trim() ? body.linkedHabitId.trim() : null,
      sourceDraftId: typeof body.sourceDraftId === 'string' && body.sourceDraftId.trim() ? body.sourceDraftId.trim() : null,
      confirmedAt: confirmedByOwner ? todayIso : null,
      confirmedBy: confirmedByOwner ? 'owner' : null,
      sourceNote: CATEGORY_MAP.get(category).notePath,
      updatedAt: new Date(now()).toISOString(),
    };

    maybeSyncOwnerYaml(item, body, actor);
    doc.items.push(item);
    if (confirmedByOwner && doc.categories?.[category]) {
      doc.categories[category].lastConfirmedAt = todayIso;
    }
    writeStore(doc);
    projectToBrainMarkdown(doc, [category]);
    return buildMergedSnapshot();
  }

  function updateItem({ itemId, body = {}, actor = { kind: 'owner' } } = {}) {
    validateItemId(itemId);
    const { doc, revision } = readStore();
    if (body.baseRevision && body.baseRevision !== revision) {
      throw conflict('alignment_revision_conflict', '他の場所で更新されました。最新の状態を読み込んでください。');
    }

    let existing = doc.items.find((i) => i.id === itemId);
    let promotedFromDraft = false;

    // Allow adopting or editing a Brain draft preview directly (promotes it cleanly into alignment.json)
    if (!existing && itemId.startsWith('draft_')) {
      const preview = extractBrainDraftPreviews(resolvedBrainRoot).find((p) => p.id === itemId);
      if (!preview) throw notFound('指定された項目が見つかりません。');
      existing = {
        id: `aln_${preview.category}_${randomBytes(5).toString('hex')}`,
        category: preview.category,
        titleJa: preview.titleJa,
        bodyJa: preview.bodyJa,
        detailJa: preview.detailJa,
        summaryEn: preview.summaryEn,
        agentDirectives: preview.agentDirectives,
        status: preview.status,
        targetDate: preview.targetDate,
        timeframeJa: preview.timeframeJa,
        order: preview.order,
        priority: preview.priority,
        tags: preview.tags.filter((t) => t !== 'draft-preview'),
        linkedGoalId: preview.linkedGoalId,
        linkedHabitId: preview.linkedHabitId,
        sourceDraftId: preview.id,
        confirmedAt: null,
        confirmedBy: null,
        sourceNote: CATEGORY_MAP.get(preview.category).notePath,
        updatedAt: new Date(now()).toISOString(),
      };
      promotedFromDraft = true;
    }

    if (!existing) throw notFound('指定された項目が見つかりません。');

    const prevCategory = existing.category;
    if (body.category !== undefined) {
      existing.category = validateCategory(body.category);
      existing.sourceNote = CATEGORY_MAP.get(existing.category).notePath;
    }
    if (body.titleJa !== undefined) {
      existing.titleJa = assertSafeText(body.titleJa, 'タイトル（日本語）', { required: true, maxLength: 200 });
    }
    if (body.bodyJa !== undefined) {
      existing.bodyJa = assertSafeText(body.bodyJa, '内容（日本語）', { required: true, maxLength: 1000 });
    }
    if (body.detailJa !== undefined) {
      existing.detailJa = assertSafeText(body.detailJa, '補足（日本語）', { required: false, maxLength: 1000 });
    }
    if (body.summaryEn !== undefined) {
      existing.summaryEn = assertSafeText(body.summaryEn, 'summaryEn', { required: false, maxLength: 320 });
    }
    if (body.agentDirectives !== undefined) {
      existing.agentDirectives = validateStringList(body.agentDirectives, 'agentDirectives');
    }
    if (body.status !== undefined) {
      const nextStatus = validateStatus(body.status);
      assertAgentAdoptionGuard(nextStatus, body, actor);
      existing.status = nextStatus;
      if (nextStatus === 'adopted' && (actor?.kind === 'owner' || body.confirmedBy === 'owner')) {
        const todayIso = todayJst(now());
        existing.confirmedAt = todayIso;
        existing.confirmedBy = 'owner';
        if (doc.categories?.[existing.category]) {
          doc.categories[existing.category].lastConfirmedAt = todayIso;
        }
      }
    }
    if (body.targetDate !== undefined) {
      existing.targetDate = validateOptionalDate(body.targetDate, 'targetDate');
    }
    if (body.timeframeJa !== undefined) {
      existing.timeframeJa = assertSafeText(body.timeframeJa, '時期・区分', { required: false, maxLength: 80 });
    }
    if (body.order !== undefined) {
      existing.order = validateOrder(body.order, existing.order);
    }
    if (body.priority !== undefined) {
      existing.priority = validatePriority(body.priority);
    }
    if (body.tags !== undefined) {
      existing.tags = validateStringList(body.tags, 'tags', { maxItems: 10, maxLength: 40 });
    }
    existing.updatedAt = new Date(now()).toISOString();

    if (promotedFromDraft) {
      doc.items.push(existing);
    }
    writeStore(doc);
    const touched = prevCategory === existing.category ? [existing.category] : [prevCategory, existing.category];
    projectToBrainMarkdown(doc, touched);
    return buildMergedSnapshot();
  }

  function removeItem({ itemId, baseRevision = null } = {}) {
    validateItemId(itemId);
    const { doc, revision } = readStore();
    if (baseRevision && baseRevision !== revision) {
      throw conflict('alignment_revision_conflict', '他の場所で更新されました。最新の状態を読み込んでください。');
    }
    if (itemId.startsWith('draft_')) {
      if (!doc.dismissedDraftIds.includes(itemId)) {
        doc.dismissedDraftIds.push(itemId);
      }
      writeStore(doc);
      return buildMergedSnapshot();
    }
    const idx = doc.items.findIndex((i) => i.id === itemId);
    if (idx < 0) throw notFound('指定された項目が見つかりません。');
    const [removed] = doc.items.splice(idx, 1);
    writeStore(doc);
    projectToBrainMarkdown(doc, [removed.category]);
    return buildMergedSnapshot();
  }

  function getItem(itemId) {
    validateItemId(itemId);
    const snap = buildMergedSnapshot();
    const found = snap.items.find((i) => i.id === itemId);
    if (!found) throw notFound('指定された項目が見つかりません。');
    return { item: found, revision: snap.revision };
  }

  function syncBrain() {
    const { doc } = readStore();
    const synced = projectToBrainMarkdown(doc);
    return {
      synced,
      snapshot: buildMergedSnapshot(),
    };
  }

  return {
    list: buildMergedSnapshot,
    get: getItem,
    create: createItem,
    update: updateItem,
    remove: removeItem,
    syncBrain,
  };
}
