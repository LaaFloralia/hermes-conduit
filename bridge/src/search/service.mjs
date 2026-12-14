import { createHash } from 'node:crypto';
import { lstatSync, readFileSync, statSync } from 'node:fs';
import { readdir, stat } from 'node:fs/promises';
import { join, relative, resolve, sep } from 'node:path';
import { loadPolicy, zoneOf } from '../brain/policy.mjs';
import { fileId } from '../brain/vault.mjs';
import { createSearchIndex } from './index.mjs';
import { isInternalText } from './internal-filter.mjs';
import { normalizeJa } from './normalize.mjs';

export const SEARCH_DOMAINS = [
  'staff', 'chat', 'session', 'decision', 'project', 'task', 'doc', 'calendar', 'studio', 'drive_workspace', 'drive_ultra',
];
export const SEARCH_DOMAIN_LABELS = {
  staff: 'AI社員', chat: 'チャット', session: 'Session', decision: '判断', project: '案件', task: 'タスク', doc: 'Doc',
  calendar: '予定', studio: 'Astrantia', drive_workspace: 'Workspace Drive', drive_ultra: 'Ultra Drive',
};
const TRITELEIA_ROOT = '/Users/laa/dev/journal';
const SCAN_SKIP = new Set(['.git', '.obsidian', '.stfolder', '.stversions', '.trash', 'node_modules', 'DerivedData']);

function arrayOf(value) {
  if (Array.isArray(value)) return value;
  if (!value || typeof value !== 'object') return [];
  for (const key of ['items', 'results', 'sessions', 'decisions', 'projects', 'findings', 'tasks', 'events', 'works', 'files']) {
    if (Array.isArray(value[key])) return value[key];
  }
  return [];
}

function fingerprint(text) {
  const hash = createHash('sha256').update(String(text)).digest();
  // Keep within Number.MAX_SAFE_INTEGER (53 bits) so node:sqlite reads it back without RangeError.
  return (hash.readUInt32BE(0) & 0x1fffff) * 2 ** 32 + hash.readUInt32BE(4);
}

function millis(...values) {
  for (const value of values) {
    if (Number.isFinite(value)) return value;
    const parsed = Date.parse(value ?? '');
    if (Number.isFinite(parsed)) return parsed;
  }
  return 0;
}

function refOf(refs, kind, id) {
  try {
    const value = refs?.refFor?.(kind, id);
    return typeof value === 'string' && value !== '' ? value : null;
  } catch { return null; }
}

function clean(values) {
  return values.filter((value) => typeof value === 'string' && value.trim() !== '').join('\n').slice(0, 64 * 1024);
}

async function walkMarkdown(root) {
  if (!root) return [];
  const base = resolve(root);
  if (base === TRITELEIA_ROOT || base.startsWith(`${TRITELEIA_ROOT}${sep}`)) return [];
  const out = [];
  async function walk(dir, depth) {
    if (depth > 8 || out.length >= 4000) return;
    let entries;
    try { entries = await readdir(dir, { withFileTypes: true }); } catch { return; }
    const subdirs = [];
    const mdFiles = [];
    for (const entry of entries) {
      if (out.length >= 4000) return;
      if (entry.name.startsWith('.') || SCAN_SKIP.has(entry.name) || entry.isSymbolicLink()) continue;
      const absolute = join(dir, entry.name);
      if (entry.isDirectory()) { subdirs.push(absolute); continue; }
      if (!entry.isFile() || !entry.name.toLowerCase().endsWith('.md')) continue;
      const rel = relative(base, absolute).split(sep).join('/');
      if (rel.includes('sync-conflict-')) continue;
      mdFiles.push({ absolute, rel });
    }
    if (mdFiles.length > 0) {
      const stats = await Promise.all(mdFiles.map(async (item) => {
        try {
          const info = await stat(item.absolute);
          return { ...item, mtimeMs: Math.floor(info.mtimeMs), sizeBytes: info.size };
        } catch { return null; }
      }));
      for (const item of stats) {
        if (!item) continue;
        if (out.length >= 4000) break;
        out.push(item);
      }
    }
    for (const subdir of subdirs) {
      if (out.length >= 4000) break;
      await walk(subdir, depth + 1);
    }
  }
  await walk(base, 0);
  return out;
}

function readMarkdown(file, cache = null) {
  try {
    if (cache) {
      const held = cache.get(file.absolute);
      if (held && held.mtimeMs === file.mtimeMs && held.sizeBytes === file.sizeBytes) return held.body;
    }
    const info = statSync(file.absolute);
    if (info.size > 256 * 1024) return null;
    const body = readFileSync(file.absolute, 'utf8');
    cache?.set(file.absolute, { mtimeMs: file.mtimeMs, sizeBytes: file.sizeBytes, body });
    return body;
  } catch { return null; }
}

function titleOf(body, fallback) {
  const match = /^#\s+(.+?)\s*#*\s*$/m.exec(body ?? '');
  return match?.[1]?.trim() || fallback.replace(/\.md$/i, '');
}

function timeoutPromise(ms) {
  return new Promise((_, reject) => {
    const timer = setTimeout(() => reject(new Error('drive_search_timeout')), ms);
    timer.unref?.();
  });
}

export function createSearchService({
  storeDir,
  brainRoot = null,
  policyFile = null,
  hqRoot = null,
  readSessions = null,
  readDecisions = null,
  readProjects = null,
  readFindings = null,
  readOwnerTasks = null,
  readLinearTasks = null,
  readCalendar = null,
  readStudio = null,
  readDrive = null,
  refs = null,
  lane = null,
  now = () => Date.now(),
  alstroemeriaUrl = null,
  index = null,
  timeoutMs = 1500,
  docScanIntervalMs = 15_000,
  spotlightStaleMaxMs = Infinity,
} = {}) {
  const searchIndex = index ?? createSearchIndex({ dbPath: `${storeDir}/search-index.sqlite`, now });
  let policy = null;
  let policyError = null;
  if (!lane && brainRoot && policyFile) {
    try { policy = loadPolicy(policyFile); } catch (error) { policyError = error; }
  }
  let lastSync = null;
  let lastDocScan = null;
  let lastBrainSync = null;
  const markdownCache = new Map();
  let syncing = null;

  async function brainDocuments(activePolicy = policy) {
    if (lane || !brainRoot || !activePolicy || (!callerPolicyOverride(activePolicy) && policyError)) return [];
    const docs = [];
    for (const file of await walkMarkdown(brainRoot)) {
      const zone = zoneOf(activePolicy, file.rel);
      docs.push({
        id: `doc:${fileId(file.rel)}`,
        domain: 'doc',
        subtitle: file.rel,
        link: `laa://brain/${fileId(file.rel)}`,
        updatedAtMs: file.mtimeMs,
        localOnly: !zone.jev,
        restricted: !zone.default,
        mtimeMs: file.mtimeMs,
        sizeBytes: file.sizeBytes,
        loadDoc() {
          const body = readMarkdown(file, markdownCache);
          if (body === null) return null;
          return { title: titleOf(body, file.rel.split('/').pop() ?? file.rel), body };
        },
      });
    }
    return docs;
  }

  function callerPolicyOverride(activePolicy) {
    return activePolicy && activePolicy !== policy;
  }

  async function hqDocuments() {
    if (lane || !hqRoot) return [];
    const docs = [];
    for (const file of await walkMarkdown(hqRoot)) {
      const rel = `hq/${file.rel}`;
      docs.push({
        id: `doc:${fileId(rel)}`,
        domain: 'doc',
        subtitle: rel,
        link: `laa://search/doc/${fileId(rel)}`,
        updatedAtMs: file.mtimeMs,
        localOnly: false,
        restricted: false,
        mtimeMs: file.mtimeMs,
        sizeBytes: file.sizeBytes,
        loadDoc() {
          const body = readMarkdown(file, markdownCache);
          if (body === null) return null;
          return { title: titleOf(body, file.rel.split('/').pop() ?? file.rel), body };
        },
      });
    }
    return docs;
  }

  function workDocument({ domain, kind, id, title, subtitle, body, link, updatedAt, extra = '' }) {
    if (!id || !title) return null;
    const stamp = millis(updatedAt);
    const printableTitle = String(title).slice(0, 500);
    const printableSubtitle = String(subtitle ?? '').slice(0, 500);
    const sizeBytes = stamp > 0 ? Buffer.byteLength(`${printableTitle}\n${printableSubtitle}`) + String(body ?? '').length + String(extra ?? '').length : null;
    const fallbackBasis = stamp > 0 ? null : `${id}\n${printableTitle}\n${printableSubtitle}\n${body ?? ''}\n${extra ?? ''}`;
    return {
      id: `${domain}:${id}`,
      domain,
      title: printableTitle,
      subtitle: printableSubtitle,
      ref: refOf(refs, kind, id),
      link,
      updatedAtMs: stamp,
      localOnly: false,
      restricted: false,
      mtimeMs: stamp || fingerprint(fallbackBasis),
      sizeBytes: sizeBytes ?? Buffer.byteLength(fallbackBasis),
      loadDoc() {
        return { title: printableTitle, body: clean([body, extra]) };
      },
    };
  }

  async function readArray(reader) {
    if (typeof reader !== 'function') return [];
    try { return arrayOf(await reader()); } catch { return []; }
  }

  async function workDocuments() {
    const [
      sessionsRows,
      decisionsRows,
      projectsRows,
      findingsRows,
      ownerTaskRows,
      linearTaskRows,
      calendarRows,
      studioRows,
    ] = await Promise.all([
      readArray(readSessions),
      readArray(readDecisions),
      readArray(readProjects),
      readArray(readFindings),
      readArray(readOwnerTasks),
      readArray(readLinearTasks),
      readArray(readCalendar),
      readArray(readStudio),
    ]);
    const docs = [];
    for (const row of sessionsRows) {
      const id = row.id ?? row.sessionId;
      docs.push(workDocument({
        domain: 'session', kind: 'session', id,
        title: row.name ?? row.title ?? row.displayName,
        subtitle: [row.phase, row.model?.name ?? row.model].filter(Boolean).join(' · '),
        body: clean([row.name, row.title, row.summary, row.objective, row.lastMessage?.text, row.preview]),
        link: `laa://work/sessions/${id}`, updatedAt: row.updatedAt ?? row.lastActiveAt ?? row.createdAt,
      }));
    }
    for (const row of decisionsRows) {
      const id = row.id ?? row.decisionId;
      docs.push(workDocument({
        domain: 'decision', kind: 'decision', id,
        title: row.title ?? row.question ?? row.name,
        subtitle: row.status ?? row.kind ?? '',
        body: clean([row.title, row.question, row.summary, row.body, row.answer, ...(arrayOf(row.options).map((x) => x.title ?? x.label ?? x))]),
        link: `laa://work/decisions/${id}`, updatedAt: row.updatedAt ?? row.createdAt,
      }));
    }
    for (const row of projectsRows) {
      const id = row.id ?? row.projectId;
      const requirements = arrayOf(row.requirements).filter((req) => !req?.withdrawnAt).map((req) => clean([req.title, req.text, req.details]));
      docs.push(workDocument({
        domain: 'project', kind: 'project', id,
        title: row.name ?? row.title,
        subtitle: row.status ?? row.phase ?? '',
        body: clean([row.name, row.title, row.summary, row.description, ...requirements]),
        link: `laa://work/projects/${id}`, updatedAt: row.updatedAt ?? row.createdAt,
      }));
    }
    for (const row of findingsRows) {
      const id = row.id ?? row.findingId;
      docs.push(workDocument({
        domain: 'decision', kind: 'decision', id,
        title: row.title ?? row.name,
        subtitle: row.kind ?? row.status ?? '',
        body: clean([row.title, row.summary, row.body, row.text]),
        link: `laa://work/decisions/${id}`, updatedAt: row.updatedAt ?? row.createdAt,
      }));
    }
    for (const [taskRows, prefix] of [[ownerTaskRows, 'owner'], [linearTaskRows, 'linear']]) {
      for (const row of taskRows) {
        const id = row.id ?? row.identifier ?? row.taskId;
        docs.push(workDocument({
          domain: 'task', kind: 'task', id,
          title: row.title ?? row.name,
          subtitle: [prefix, row.status ?? row.state?.name ?? row.state].filter(Boolean).join(' · '),
          body: clean([row.title, row.name, row.description, row.body, row.notes]),
          link: `laa://work/tasks/${id}`, updatedAt: row.updatedAt ?? row.createdAt,
        }));
      }
    }
    for (const row of calendarRows) {
      const id = row.id ?? row.eventId;
      const calendar = row.calendarId ?? row.calendar ?? 'main';
      docs.push(workDocument({
        domain: 'calendar', kind: 'calendar', id,
        title: row.title ?? row.summary ?? row.name,
        subtitle: [row.calendarName ?? row.calendar, row.startAt ?? row.start].filter(Boolean).join(' · '),
        body: clean([row.title, row.summary, row.location, row.notes, row.description]),
        link: `laa://today/events/${encodeURIComponent(id)}?calendar=${encodeURIComponent(calendar)}`,
        updatedAt: row.updatedAt ?? row.startAt ?? row.start,
      }));
    }
    for (const row of studioRows) {
      const id = row.id ?? row.workId;
      docs.push(workDocument({
        domain: 'studio', kind: 'studio', id,
        title: row.title ?? row.name,
        subtitle: row.kind ?? row.type ?? '',
        body: clean([row.title, row.name, row.summary, row.description, row.prompt]),
        link: `laa://studio/${encodeURIComponent(id)}`, updatedAt: row.updatedAt ?? row.createdAt,
      }));
    }
    return docs.filter(Boolean);
  }

  async function sync({ force = false } = {}) {
    if (!force && lastSync !== null && now() - lastSync < 1000) return;
    if (syncing) return syncing;
    syncing = (async () => {
      const shouldScanDocs = force || lastDocScan === null || now() - lastDocScan >= docScanIntervalMs;
      const [brainDocs, hqDocs, workDocs] = await Promise.all([
        shouldScanDocs ? brainDocuments() : Promise.resolve(null),
        shouldScanDocs ? hqDocuments() : Promise.resolve(null),
        workDocuments(),
      ]);
      if (brainDocs !== null) {
        searchIndex.syncSource('brain', brainDocs);
        lastBrainSync = now();
      }
      if (hqDocs !== null) {
        searchIndex.syncSource('hq', hqDocs);
      }
      if (shouldScanDocs) lastDocScan = now();
      searchIndex.syncSource('work', workDocs);
      lastSync = now();
    })().finally(() => { syncing = null; });
    return syncing;
  }

  async function driveItems(account, query, limit) {
    if (lane || !readDrive) return { items: [], degraded: false };
    try {
      const call = typeof readDrive === 'function'
        ? readDrive({ account, query, q: query, limit, timeoutMs })
        : readDrive?.[account]?.({ query, q: query, limit, timeoutMs });
      const value = await Promise.race([Promise.resolve(call), timeoutPromise(timeoutMs)]);
      const rows = arrayOf(value).slice(0, limit).map((row) => {
        const id = row.id ?? row.fileId;
        if (!id) return null;
        return {
          id: `${account === 'ultra' ? 'drive_ultra' : 'drive_workspace'}:${id}`,
          domain: account === 'ultra' ? 'drive_ultra' : 'drive_workspace',
          title: row.name ?? row.title ?? id,
          subtitle: row.mimeType ?? row.kind ?? '',
          snippet: '',
          ref: null,
          link: `laa://drive?account=${account}&id=${encodeURIComponent(id)}&kind=${encodeURIComponent(row.kind ?? (row.mimeType?.includes('folder') ? 'folder' : 'file'))}`,
          updatedAt: row.modifiedAt ?? row.modifiedTime ?? null,
          localOnly: false,
          restricted: false,
          score: 40,
        };
      }).filter(Boolean);
      return { items: rows, degraded: false };
    } catch {
      return { items: [], degraded: true };
    }
  }

  function groupsFrom(items) {
    const by = new Map();
    for (const item of items) {
      if (isInternalText(`${item.title}\n${item.subtitle}\n${item.snippet}`)) continue;
      if (!by.has(item.domain)) by.set(item.domain, []);
      by.get(item.domain).push(item);
    }
    return SEARCH_DOMAINS.filter((domain) => by.has(domain)).map((domain) => {
      const rows = by.get(domain).sort((a, b) => b.score - a.score);
      return { domain, label: SEARCH_DOMAIN_LABELS[domain] ?? domain, total: rows.length, items: rows };
    });
  }

  async function search({ query, domains = null, limit = 5, includeRestricted = false } = {}) {
    await sync();
    const started = now();
    const q = String(query ?? '').trim();
    const wanted = domains && domains.length > 0 ? domains : null;
    const localDomains = wanted?.filter((domain) => !domain.startsWith('drive_')) ?? null;
    const local = searchIndex.search({
      query: q,
      domains: localDomains?.length ? localDomains : (wanted ? [] : null),
      limit: Math.max(limit * 4, limit),
      includeRestricted,
    });
    const driveDomains = (wanted ?? SEARCH_DOMAINS).filter((domain) => domain.startsWith('drive_'));
    const remote = [];
    const degradedDomains = [];
    await Promise.all(driveDomains.map(async (domain) => {
      const account = domain === 'drive_ultra' ? 'ultra' : 'workspace';
      const result = await driveItems(account, q, limit);
      if (result.degraded) degradedDomains.push(domain);
      remote.push(...result.items);
    }));
    const groupedLocal = groupsFrom(local).map((group) => ({ ...group, items: group.items.slice(0, limit) }));
    const groupedRemote = groupsFrom(remote).map((group) => ({ ...group, items: group.items.slice(0, limit) }));
    const merged = new Map();
    for (const group of [...groupedLocal, ...groupedRemote]) {
      if (!merged.has(group.domain)) merged.set(group.domain, group);
      else {
        const existing = merged.get(group.domain);
        existing.items.push(...group.items);
        existing.total += group.total;
      }
    }
    return {
      query: q,
      normalizedQuery: normalizeJa(q),
      tookMs: Math.max(0, now() - started),
      groups: SEARCH_DOMAINS.map((domain) => merged.get(domain)).filter(Boolean),
      degradedDomains,
      alstroemeriaUrl: alstroemeriaUrl ?? null,
    };
  }

  function readHqDoc(id) {
    if (lane || !hqRoot || typeof id !== 'string' || !/^bf_[A-Za-z0-9_-]{1,1600}$/.test(id)) return null;
    let decoded;
    try { decoded = Buffer.from(id.slice(3), 'base64url').toString('utf8'); } catch { return null; }
    if (!decoded.startsWith('hq/') || decoded.includes('\u0000')) return null;
    const rel = decoded.slice(3);
    if (!rel || rel.split('/').some((part) => part === '' || part === '.' || part === '..' || part.startsWith('.'))) return null;
    const base = resolve(hqRoot);
    const target = resolve(base, rel);
    if (!target.startsWith(`${base}${sep}`) || target === TRITELEIA_ROOT || target.startsWith(`${TRITELEIA_ROOT}${sep}`)) return null;
    try {
      const info = lstatSync(target);
      if (!info.isFile() || info.isSymbolicLink() || info.size > 256 * 1024) return null;
      const raw = readFileSync(target, 'utf8');
      const hasSlip = isInternalText(raw) && raw.includes('RESULT:');
      const visible = raw
        .split(/\r?\n/u)
        .filter((line) => !isInternalText(line) && !(hasSlip && /^\s*(RESULT|REQUEST|CHANGED|VERIFIED|RESIDUAL|NEEDS_OWNER|MEMORY):/i.test(line)))
        .join('\n');
      return { id, path: decoded, title: titleOf(visible, rel.split('/').pop() ?? rel), text: visible };
    } catch { return null; }
  }

  async function searchBrainOwner({ query, k = 50, policy: callerPolicy = null } = {}) {
    if (lane) return null;
    const activePolicy = callerPolicy ?? policy;
    if (!brainRoot || !activePolicy) return null;
    if (lastBrainSync === null || now() - lastBrainSync >= docScanIntervalMs || callerPolicyOverride(activePolicy)) {
      searchIndex.syncSource('brain', await brainDocuments(activePolicy));
      lastBrainSync = now();
    }
    return searchIndex.searchBrainDocs({ query, k, includeRestricted: true }).map((hit) => ({
      ...hit,
      zone: zoneOf(activePolicy, hit.path).zone,
    }));
  }

  async function spotlight({ limit = 150 } = {}) {
    const age = lastSync === null ? Infinity : now() - lastSync;
    if (age >= spotlightStaleMaxMs) {
      await sync();
    } else if (age >= 1000) {
      sync().catch(() => {});
    }
    return { items: searchIndex.spotlightItems({ limit }), updatedAt: new Date(now()).toISOString() };
  }

  function close() {
    searchIndex.close();
  }

  return { search, sync, searchBrainOwner, spotlight, readHqDoc, close, index: searchIndex };
}
