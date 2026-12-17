import { createHash } from 'node:crypto';
import { badRequest } from '../errors.mjs';
import { isOpenRequirement, projectRequirements } from './project-requirements.mjs';

export const SPECIFICATION_MAX_BYTES = 32 * 1024;
const DETAIL_EXCERPT_MAX_CHARS = 160;
const OVERVIEW_MAX_CHARS = 280;

const STATUS_LABELS = {
  in_progress: '進行中',
  awaiting_decision: '判断待ち',
  not_started: '未着手',
  completed: '反映済',
};

export function parseSpecificationBody(raw) {
  if (raw === undefined || raw === null) return null;
  if (typeof raw !== 'string') throw badRequest('payload_invalid', 'specification must be a string');
  const trimmed = raw.trim();
  if (trimmed === '') return null;
  if (Buffer.byteLength(trimmed, 'utf8') > SPECIFICATION_MAX_BYTES) {
    throw badRequest('payload_invalid', `specification must be at most ${SPECIFICATION_MAX_BYTES} bytes`);
  }
  if (trimmed.includes('\u0000')) throw badRequest('payload_invalid', 'specification must not contain NUL');
  return trimmed;
}

function truncateChars(value, maxChars) {
  const chars = [...value];
  if (chars.length <= maxChars) return value;
  return `${chars.slice(0, Math.max(1, maxChars - 1)).join('').trimEnd()}…`;
}

function collapseWhitespace(value) {
  return value.replace(/\s+/g, ' ').trim();
}

function normalizeToken(value) {
  return String(value ?? '')
    .toLowerCase()
    .replace(/[\s・／/（）()【】「」\-_]+/g, '');
}

function isRedundantProjectPrefix(prefix, projectName) {
  const normPrefix = normalizeToken(prefix);
  const normProject = normalizeToken(projectName);
  if (!normPrefix || !normProject) return false;
  if (normPrefix === normProject) return true;
  if (normProject.includes(normPrefix) && normPrefix.length >= 3) return true;
  if (normProject === 'console' || normProject === 'alstroemeria') {
    return normPrefix === 'console' || normPrefix === 'alstroemeria' || normPrefix === 'コンソール';
  }
  if (normProject === 'journal' || normProject === 'triteleia') {
    return normPrefix === 'journal' || normPrefix === 'triteleia';
  }
  if (normProject === 'studio' || normProject === 'astrantia') {
    return normPrefix === 'studio' || normPrefix === 'astrantia';
  }
  if (normProject === 'ハーネス' || normProject === 'harness') {
    return normPrefix === 'ハーネス' || normPrefix === 'harness' || normPrefix === 'laaハーネス';
  }
  return false;
}

export function extractAreaAndSummary(rawTitle, projectName = '') {
  const cleaned = collapseWhitespace(String(rawTitle ?? ''));
  if (!cleaned) return { area: null, summary: '' };
  const match = /^([^｜|]{1,28})[｜|]\s*(.+)$/.exec(cleaned);
  if (!match) return { area: null, summary: cleaned };
  const prefix = match[1].trim();
  const rest = match[2].trim();
  if (!rest) return { area: null, summary: cleaned };
  if (isRedundantProjectPrefix(prefix, projectName)) {
    return { area: null, summary: rest };
  }
  return { area: prefix, summary: rest };
}

export function extractDetailExcerpt(rawDetails, rawTitle = '') {
  if (typeof rawDetails !== 'string') return null;
  let cleaned = rawDetails
    .replace(/^原文（■依頼）[:：]\s*[・\-*]?\s*/u, '')
    .replace(/^原文[:：]\s*[・\-*]?\s*/u, '')
    .replace(/^■依頼[:：]\s*[・\-*]?\s*/u, '');
  cleaned = collapseWhitespace(cleaned);
  if (!cleaned) return null;
  const titleClean = collapseWhitespace(String(rawTitle ?? ''));
  if (titleClean && (titleClean.includes(cleaned) || cleaned === titleClean)) return null;
  return truncateChars(cleaned, DETAIL_EXCERPT_MAX_CHARS);
}

export function extractInstructionScope(instructions) {
  if (typeof instructions !== 'string' || !instructions.trim()) return null;
  const paragraphs = instructions
    .split(/\n{2,}/)
    .map((part) => collapseWhitespace(part))
    .filter(Boolean)
    .filter((part) => !part.startsWith('社長の今回の依頼を優先し'));
  if (!paragraphs.length) return null;
  return truncateChars(paragraphs[0], OVERVIEW_MAX_CHARS);
}

function extractBodyOverview(body) {
  if (typeof body !== 'string' || !body.trim()) return null;
  const lines = body
    .split(/\r?\n/)
    .map((line) => line.trim())
    .filter((line) => line && !/^#{1,6}\s+/.test(line));
  if (!lines.length) return null;
  const cleaned = collapseWhitespace(lines[0].replace(/^[-*•・]\s+/, ''));
  return cleaned ? truncateChars(cleaned, OVERVIEW_MAX_CHARS) : null;
}

function latestIso(timestamps) {
  let best = null;
  let bestMs = -Infinity;
  for (const ts of timestamps) {
    if (typeof ts !== 'string' || !ts) continue;
    const ms = Date.parse(ts);
    if (!Number.isFinite(ms)) continue;
    if (bestMs < ms || (bestMs === ms && (best === null || best < ts))) {
      bestMs = ms;
      best = ts;
    }
  }
  return best;
}

function newestFirst(a, b) {
  const orderDiff = (b.order ?? 0) - (a.order ?? 0);
  if (orderDiff !== 0) return orderDiff;
  const timeDiff = (b.updatedAt ?? '').localeCompare(a.updatedAt ?? '');
  if (timeDiff !== 0) return timeDiff;
  return (b.id ?? '').localeCompare(a.id ?? '');
}

export function summarizeProjectSpecification(project) {
  const active = projectRequirements(project);
  let openCount = 0;
  let completedCount = 0;
  const timestamps = [project?.specificationUpdatedAt ?? null, project?.updatedAt ?? null];
  for (const req of active) {
    if (isOpenRequirement(req)) openCount += 1;
    else if (req.status === 'completed') completedCount += 1;
    if (req.updatedAt) timestamps.push(req.updatedAt);
  }
  const hasBody = typeof project?.specification === 'string' && project.specification.trim() !== '';
  return {
    hasBody,
    version: project?.specificationVersion ?? 0,
    updatedAt: latestIso(timestamps),
    totalCount: active.length,
    openCount,
    completedCount,
  };
}

export function renderSpecificationMarkdown(projectName, spec) {
  const lines = [`# ${projectName} 仕様`, ''];
  const c = spec.counts;
  const metaParts = [`伝達済み仕様: 全${c.total}件（未消化 ${c.open}件・反映済 ${c.completed}件）`];
  if (spec.updatedAt) metaParts.push(`最終更新: ${spec.updatedAt}`);
  lines.push(`> ${metaParts.join(' / ')}`, '');

  if (spec.body) {
    lines.push('## 概要・基本仕様', '', spec.body, '');
  } else if (spec.overview) {
    lines.push('## 概要', '', spec.overview, '');
  }

  for (const section of spec.sections) {
    lines.push(`## ${section.title}（${section.count}件）`, '');
    for (const item of section.items) {
      const statusTag = STATUS_LABELS[item.status] ?? item.status;
      const areaPrefix = item.area ? `**${item.area}**｜` : '';
      const checkbox = item.implemented ? '[x]' : '[ ]';
      lines.push(`- ${checkbox} [${statusTag}] ${areaPrefix}${item.summary}`);
      if (item.detailExcerpt) {
        lines.push(`  - 補足: ${item.detailExcerpt}`);
      }
    }
    lines.push('');
  }

  if (!spec.sections.length && !spec.body) {
    lines.push('伝達済みの仕様はまだ登録されていません。', '');
  }

  return `${lines.join('\n').trimEnd()}\n`;
}

export function synthesizeProjectSpecification(project, { includeMarkdown = false } = {}) {
  const projectName = project?.name ?? '';
  const active = projectRequirements(project);
  const openReqs = active.filter(isOpenRequirement).sort(newestFirst);
  const completedReqs = active.filter((req) => req.status === 'completed').sort(newestFirst);

  const toItem = (req) => {
    const { area, summary } = extractAreaAndSummary(req.title, projectName);
    const detailExcerpt = extractDetailExcerpt(req.details, req.title);
    return {
      requirementId: req.id,
      area,
      summary,
      detailExcerpt,
      status: req.status,
      implemented: req.status === 'completed',
      source: req.source ?? 'owner',
      order: req.order ?? 0,
      updatedAt: req.updatedAt ?? null,
    };
  };

  const openItems = openReqs.map(toItem);
  const completedItems = completedReqs.map(toItem);

  const sections = [];
  if (openItems.length) {
    sections.push({
      id: 'open',
      kind: 'open',
      title: '未消化・反映予定の仕様',
      count: openItems.length,
      items: openItems,
    });
  }
  if (completedItems.length) {
    sections.push({
      id: 'implemented',
      kind: 'implemented',
      title: '反映済みの仕様',
      count: completedItems.length,
      items: completedItems,
    });
  }

  let inProgress = 0;
  let awaitingDecision = 0;
  let notStarted = 0;
  for (const req of openReqs) {
    if (req.status === 'in_progress') inProgress += 1;
    else if (req.status === 'awaiting_decision') awaitingDecision += 1;
    else if (req.status === 'not_started') notStarted += 1;
  }

  let ownerCount = 0;
  let aiCount = 0;
  const timestamps = [project?.specificationUpdatedAt ?? null, project?.updatedAt ?? null];
  for (const req of active) {
    if ((req.source ?? 'owner') === 'ai') aiCount += 1;
    else ownerCount += 1;
    if (req.updatedAt) timestamps.push(req.updatedAt);
  }

  const body = typeof project?.specification === 'string' && project.specification.trim() !== ''
    ? project.specification.trim()
    : null;
  const version = project?.specificationVersion ?? 0;
  const bodyUpdatedAt = project?.specificationUpdatedAt ?? null;
  let newRequirementsSinceBody = 0;
  if (body && bodyUpdatedAt) {
    const bodyMs = Date.parse(bodyUpdatedAt);
    if (Number.isFinite(bodyMs)) {
      for (const req of active) {
        const reqMs = req.updatedAt ? Date.parse(req.updatedAt) : NaN;
        if (Number.isFinite(reqMs) && bodyMs < reqMs) newRequirementsSinceBody += 1;
      }
    }
  }

  const counts = {
    total: active.length,
    open: openItems.length,
    completed: completedItems.length,
    owner: ownerCount,
    ai: aiCount,
    inProgress,
    awaitingDecision,
    notStarted,
  };

  const overview = extractBodyOverview(body)
    ?? extractInstructionScope(project?.instructions)
    ?? (active.length > 0
      ? `伝達済みの仕様 ${active.length}件（未消化 ${openItems.length}件・反映済 ${completedItems.length}件）。`
      : null);

  const updatedAt = latestIso(timestamps);
  const fingerprintSource = JSON.stringify({ body, version, overview, counts, sections });
  const hash = `sha256:${createHash('sha256').update(fingerprintSource, 'utf8').digest('hex')}`;

  const spec = {
    body,
    version,
    hash,
    updatedAt,
    bodyUpdatedAt,
    newRequirementsSinceBody,
    overview,
    counts,
    sections,
  };

  if (includeMarkdown) {
    spec.markdown = renderSpecificationMarkdown(projectName, spec);
  }
  return spec;
}
