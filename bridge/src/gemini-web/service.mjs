// Gemini Web Chat Projects (Ultra1 interactive) and Async Delegation (Ultra2
// routines/Session sub-tasks) backed by the single serialized `laa-gemini-task`
// queue. Strictly non-confidential / public-only with mechanical fail-closed
// guards, static role partitioning, pre-limit stops, and zero cross-account
// failover or unverified auto-writeback.

import { execFile } from 'node:child_process';
import { randomBytes, randomUUID } from 'node:crypto';
import { chmodSync, existsSync, mkdirSync, readdirSync, readFileSync, statSync, unlinkSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { promisify } from 'node:util';
import { BridgeError, badRequest, conflict, markBeforeWrite, notFound } from '../errors.mjs';
import { createJsonFile } from '../routes/state-file.mjs';

const execFileAsync = promisify(execFile);

export const SURFACES = new Set(['chat', 'task']);
export const MODELS = new Set(['carbon', 'neon', 'hydrogen']);
export const THINKING_LEVELS = new Set(['low', 'standard', 'high']);

export const STATIC_ROLES = Object.freeze({
  ultra1: Object.freeze({
    accountId: 'ultra1',
    role: 'interactive_chat_project',
    budgetPct: 90,
    priority: 'interactive',
  }),
  ultra2: Object.freeze({
    accountId: 'ultra2',
    role: 'routines_and_session_delegation',
    budgetPct: 80,
    priority: 'batch',
  }),
});

export const ULTRA2_DELEGATION_KINDS = new Set([
  'session-subtask',
  'deep-research',
  'oss-trial',
  'public-collect',
  'parallel-generation',
  'public-draft',
  'discovery-eval',
  'notebook-ingest',
  'visual-qa-public',
  'nightly-research',
]);

export const UNVERIFIED_PROVENANCE = Object.freeze({
  unverified: true,
  untrustedExternalOutput: true,
  writebackAllowed: false,
  reviewRequired: true,
  writebackPolicy: 'review_required_no_auto_apply',
});

const DEFAULT_CLI_BIN = join(homedir(), '.local', 'bin', 'laa-gemini-task');
const DEFAULT_GEMINI_STATE_DIR = join(homedir(), '.local', 'state', 'laa-gemini-task');
const USAGE_FRESH_MS = 45 * 60 * 1000;
const JOB_ID_RE = /^[A-Za-z0-9._-]{4,120}$/;
const MAX_NAME_CHARS = 80;
const MAX_INSTRUCTIONS_CHARS = 3000;
const MAX_MESSAGE_CHARS = 8000;

// Defense-in-depth Layer 1 mechanical confidentiality guard (Layer 2 runs inside
// `laa-gemini-task enqueue` -> Python `gate_prompt` + `gemini_context.audit_text`).
// Findings report only safe rule codes, never echoing matched input text.
const CONFIDENTIAL_RULES = [
  ['secret_token', /(?:sk-[A-Za-z0-9_-]{20,}|gh[pousr]_[A-Za-z0-9_]{20,}|AIza[0-9A-Za-z_-]{30,}|-----BEGIN [A-Z ]*PRIVATE KEY-----|Bearer\s+[A-Za-z0-9._-]{20,})/i],
  ['credential_store', /(?:\b1Password\b|op:\/\/|\bkeychain\b|\.config\/laa\/|\.ssh\/|\.local\/state\/laa-)/i],
  ['brain_or_private_note', /(?:\/Users\/laa\/Brain|\bBrain\/(?:Personal|Company|Knowledge|Memory|Trading|Guide|Inbox|old|daily journal)|\bMemory\/(?:decisions|lessons)\.md|daily journal\/|SESSION-HANDOFF|\bSOUL\.md\b|hq\/(?:owner|security|INBOX)\/|hq\/roles\/CFO)/i],
  ['accounting_or_finance', /(?:\bfreee\b|仕訳|決算書|確定申告|源泉徴収|給与明細|マイナンバー|会計帳簿|勘定科目|試算表|銀行口座|通帳|クレジットカード|カード番号|残高明細)/i],
  ['trading_or_broker', /(?:\bMT5\b|\bMetaTrader\b|\bExness\b|\bJ82\b|口座番号|証拠金|建玉|約定履歴|損益明細|\bholdout\b|\bsealed\b|dev\/journal|Triteleia|Gazania|\bday_scalp\b|\bea-bridge\b)/i],
  ['private_code_or_infra', /(?:\/Users\/laa\/dev\/|\/Users\/laa\/hq\/|\bhermes-conduit\b|\blaa-bridge\b|\blaa-hortensia\b|\blaa-jev\b|\bPAW258GB42\b|\bcom\.laa-inc\b|\bLAA_BRIDGE_URL\b|\.ts\.net\b|work-engine\.json)/i],
  ['email_address', /\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b/],
  ['phone_number', /(?:\+?81[-\s]?\d{1,4}[-\s]?\d{2,4}[-\s]?\d{3,4}|0[789]0[-\s]?\d{4}[-\s]?\d{4})/],
];

export function checkConfidentialText(text) {
  const s = typeof text === 'string' ? text : '';
  const findings = [];
  for (const [rule, rx] of CONFIDENTIAL_RULES) {
    if (rx.test(s)) findings.push(rule);
  }
  return { ok: findings.length === 0, findings };
}

function nowIso() {
  return new Date().toISOString();
}

function normalizeSurface(value, fallback = 'chat') {
  const v = value === undefined || value === null || value === '' ? fallback : String(value).trim().toLowerCase();
  if (!SURFACES.has(v)) throw markBeforeWrite(badRequest('invalid_surface', 'surface must be chat or task'));
  return v;
}

function normalizeModel(value, fallback = 'carbon') {
  const v = value === undefined || value === null || value === '' ? fallback : String(value).trim().toLowerCase();
  if (!MODELS.has(v)) throw markBeforeWrite(badRequest('invalid_model', 'model must be carbon, neon, or hydrogen'));
  return v;
}

function normalizeThinking(value, surface, model, fallback = 'high') {
  if (surface !== 'chat') return null;
  if (value === undefined || value === null || value === '') {
    return model === 'carbon' ? fallback : 'standard';
  }
  let v = String(value).trim().toLowerCase();
  if (v === 'max' || v === 'xhigh') v = 'high';
  if (v === 'medium' || v === 'default' || v === 'normal') v = 'standard';
  if (!THINKING_LEVELS.has(v)) {
    throw markBeforeWrite(badRequest('invalid_thinking', 'thinking must be low, standard, or high'));
  }
  return v;
}

function normalizeName(value) {
  const s = typeof value === 'string' ? value.trim() : '';
  if (!s) throw markBeforeWrite(badRequest('name_required', 'project name is required'));
  if (s.length > MAX_NAME_CHARS) throw markBeforeWrite(badRequest('name_too_long', `project name max ${MAX_NAME_CHARS} chars`));
  const gate = checkConfidentialText(s);
  if (!gate.ok) {
    throw markBeforeWrite(new BridgeError(422, 'confidential_content_blocked', '非機密ガードにより保存できません（公開・非機密の名称のみ設定できます）。', {
      details: { findings: gate.findings },
    }));
  }
  return s;
}

function normalizeInstructions(value) {
  const s = typeof value === 'string' ? value.trim() : '';
  if (s.length > MAX_INSTRUCTIONS_CHARS) {
    throw markBeforeWrite(badRequest('instructions_too_long', `instructions max ${MAX_INSTRUCTIONS_CHARS} chars`));
  }
  if (s) {
    const gate = checkConfidentialText(s);
    if (!gate.ok) {
      throw markBeforeWrite(new BridgeError(422, 'confidential_content_blocked', '非機密ガードにより保存できません（Brain・秘密・口座・取引・社内コードはGemini Webへ送れません）。', {
        details: { findings: gate.findings },
      }));
    }
  }
  return s;
}

function seedDocument() {
  const created = nowIso();
  return {
    schema: 1,
    projects: [
      {
        id: 'instant',
        name: 'Instant',
        instructions: '',
        surface: 'chat',
        model: 'carbon',
        thinking: 'high',
        accountId: 'ultra1',
        nonConfidentialOnly: true,
        geminiThreadUrl: null,
        createdAt: created,
        updatedAt: created,
        messages: [],
        pendingTurn: null,
      },
    ],
  };
}

function readUsageFile(geminiStateDir) {
  const path = join(geminiStateDir, 'usage.json');
  try {
    const raw = JSON.parse(readFileSync(path, 'utf8'));
    if (raw && typeof raw === 'object' && raw.accounts && typeof raw.accounts === 'object') {
      return raw.accounts;
    }
  } catch {
    // Missing or unreadable usage cache degrades cleanly.
  }
  return {};
}

function summarizeAccountUsage(rawAccounts, accountId) {
  const roleInfo = STATIC_ROLES[accountId];
  const snap = rawAccounts?.[accountId] ?? null;
  const checkedAt = typeof snap?.checkedAt === 'string' ? snap.checkedAt : null;
  const checkedMs = checkedAt ? Date.parse(checkedAt) : NaN;
  const fresh = Number.isFinite(checkedMs) && (Date.now() - checkedMs) <= USAGE_FRESH_MS;
  const fiveHourPct = typeof snap?.fiveHour?.usedPercent === 'number' ? snap.fiveHour.usedPercent : null;
  const weeklyPct = typeof snap?.weekly?.usedPercent === 'number' ? snap.weekly.usedPercent : null;
  const fiveHourResetsAt = typeof snap?.fiveHour?.resetsAt === 'string' ? snap.fiveHour.resetsAt : null;
  const weeklyResetsAt = typeof snap?.weekly?.resetsAt === 'string' ? snap.weekly.resetsAt : null;
  const fiveHourPastReset = fiveHourResetsAt ? Date.parse(fiveHourResetsAt) <= Date.now() : false;
  const weeklyPastReset = weeklyResetsAt ? Date.parse(weeklyResetsAt) <= Date.now() : false;
  const effectiveFresh = fresh && !fiveHourPastReset && !weeklyPastReset;
  const maxPct = Math.max(fiveHourPct ?? -1, weeklyPct ?? -1);
  const preLimitReached = effectiveFresh && maxPct >= roleInfo.budgetPct;
  return {
    accountId,
    role: roleInfo.role,
    priority: roleInfo.priority,
    budgetPct: roleInfo.budgetPct,
    autoFailover: false,
    plan: snap?.plan ?? null,
    checkedAt,
    fresh: effectiveFresh,
    fiveHour: snap?.fiveHour ? {
      usedPercent: fiveHourPct,
      resets: snap.fiveHour.resets ?? null,
      resetsAt: fiveHourResetsAt,
    } : null,
    weekly: snap?.weekly ? {
      usedPercent: weeklyPct,
      resets: snap.weekly.resets ?? null,
      resetsAt: weeklyResetsAt,
    } : null,
    preLimitReached,
  };
}

function readQueueJobRecord(queueDir, jobId) {
  if (!JOB_ID_RE.test(jobId) || jobId.includes('..')) return null;
  for (const bucket of ['done', 'running', 'submitted', 'pending']) {
    const file = join(queueDir, bucket, `${jobId}.json`);
    if (existsSync(file)) {
      try {
        const rec = JSON.parse(readFileSync(file, 'utf8'));
        return { bucket, rec };
      } catch {
        return null;
      }
    }
  }
  return null;
}

function safeJobSummary(rec, bucket, includeResponse = false) {
  const res = rec?.result && typeof rec.result === 'object' ? rec.result : {};
  let status = bucket;
  if (bucket === 'pending') status = 'queued';
  else if (bucket === 'done') {
    const rc = Number(rec.rc ?? 1);
    if (rc === 0 && res.ok === true) status = 'ready';
    else if (rc === 4 || res.error === 'budget_limit_reached' || res.error === 'usage_limit_reached' || res.state === 'limit') status = 'limit_reached';
    else if (rc === 3 || res.state === 'needs_attention') status = 'needs_attention';
    else if (rc === 2 || res.error === 'gate_refused' || res.error === 'account_role_mismatch') status = 'refused';
    else if (rc === 5) status = 'timeout';
    else status = 'failed';
  }
  let responseText = null;
  if (includeResponse && status === 'ready' && typeof res.responseFile === 'string' && existsSync(res.responseFile)) {
    try {
      responseText = readFileSync(res.responseFile, 'utf8').trim();
    } catch {
      responseText = null;
    }
  }
  return {
    jobId: rec?.jobId ?? null,
    status,
    ready: status === 'ready',
    terminal: bucket === 'done',
    accountId: rec?.account ?? res.accountId ?? null,
    role: rec?.role ?? (STATIC_ROLES[rec?.account ?? res.accountId]?.role ?? null),
    priority: rec?.priority ?? null,
    kind: rec?.kind ?? res?.submitted?.kind ?? null,
    dataClass: rec?.dataClass ?? res?.submitted?.dataClass ?? null,
    surface: rec?.surface ?? res.surface ?? res?.submitted?.surface ?? null,
    model: rec?.model ?? res.model ?? res?.submitted?.model ?? null,
    thinking: rec?.thinking ?? res.thinking ?? res?.submitted?.thinking ?? null,
    threadUrl: res.thread ?? rec?.thread ?? null,
    budgetPct: rec?.budgetPct ?? null,
    metadata: rec?.metadata ?? {},
    createdAt: rec?.createdAt ?? null,
    submittedAt: rec?.submittedAt ?? res.submittedAt ?? res?.submitted?.submittedAt ?? null,
    finishedAt: rec?.finishedAt ?? null,
    error: bucket === 'done' ? (res.error ?? null) : null,
    message: bucket === 'done' ? (res.message ?? res.next ?? null) : null,
    resetsAt: res?.fiveHour?.resetsAt ?? res?.weekly?.resetsAt ?? null,
    responseFile: bucket === 'done' ? (res.responseFile ?? null) : null,
    responseSha256: bucket === 'done' ? (res.responseSha256 ?? null) : null,
    ...(includeResponse ? { response: responseText } : {}),
    ...UNVERIFIED_PROVENANCE,
  };
}

function listQueueBucketCountsAndItems(queueDir, { account = 'all', limit = 30 } = {}) {
  const counts = { queued: 0, submitted: 0, running: 0, done: 0 };
  const items = [];
  const buckets = [
    ['running', 'running'],
    ['submitted', 'submitted'],
    ['pending', 'queued'],
    ['done', 'done'],
  ];
  for (const [bucket, countKey] of buckets) {
    const dir = join(queueDir, bucket);
    if (!existsSync(dir)) continue;
    let names = [];
    try {
      names = readdirSync(dir).filter((f) => f.endsWith('.json'));
    } catch {
      continue;
    }
    const ordered = names
      .map((name) => {
        const full = join(dir, name);
        let mtimeMs = 0;
        try { mtimeMs = statSync(full).mtimeMs; } catch { /* ignore */ }
        return { full, mtimeMs };
      })
      .sort((a, b) => (bucket === 'done' ? b.mtimeMs - a.mtimeMs : a.mtimeMs - b.mtimeMs));
    for (const { full } of ordered) {
      let rec;
      try {
        rec = JSON.parse(readFileSync(full, 'utf8'));
      } catch {
        continue;
      }
      const view = safeJobSummary(rec, bucket, false);
      if (account !== 'all' && view.accountId !== account) continue;
      counts[countKey] += 1;
      if (items.length < limit) items.push(view);
    }
  }
  return { counts, items };
}

async function defaultCliEnqueue({
  cliBin,
  queueDir,
  prompt,
  kind,
  dataClass,
  account,
  surface,
  model,
  thinking,
  thread,
  budgetPct,
  metadata,
  tmpDir,
}) {
  mkdirSync(tmpDir, { recursive: true, mode: 0o700 });
  const promptFile = join(tmpDir, `prompt-${Date.now()}-${randomBytes(4).toString('hex')}.txt`);
  writeFileSync(promptFile, prompt, { encoding: 'utf8', mode: 0o600 });
  try {
    chmodSync(promptFile, 0o600);
  } catch { /* ignore */ }
  const args = [
    'enqueue',
    '--prompt-file', promptFile,
    '--data-class', dataClass,
    '--kind', kind,
    '--account', account,
    '--surface', surface,
    '--model', model,
    '--budget-pct', String(budgetPct),
    '--queue-dir', queueDir,
  ];
  if (thinking) args.push('--thinking', thinking);
  if (thread) args.push('--thread', thread);
  if (metadata?.projectId) args.push('--project-id', String(metadata.projectId));
  if (metadata?.turnId) args.push('--turn-id', String(metadata.turnId));
  if (metadata?.sessionId) args.push('--session-id', String(metadata.sessionId));
  if (metadata?.routineId) args.push('--routine-id', String(metadata.routineId));
  if (metadata?.label) args.push('--label', String(metadata.label));

  try {
    const { stdout } = await execFileAsync(cliBin, args, { timeout: 20_000, maxBuffer: 2 * 1024 * 1024 });
    return { exitCode: 0, payload: JSON.parse(stdout || '{}') };
  } catch (err) {
    const raw = typeof err?.stdout === 'string' ? err.stdout.trim() : '';
    let parsed = {};
    if (raw) {
      try { parsed = JSON.parse(raw); } catch { /* ignore */ }
    }
    return {
      exitCode: typeof err?.code === 'number' ? err.code : 1,
      payload: parsed,
    };
  } finally {
    try { unlinkSync(promptFile); } catch { /* ignore */ }
  }
}

export function createGeminiWebService({
  stateDir,
  geminiStateDir = DEFAULT_GEMINI_STATE_DIR,
  queueDir = join(geminiStateDir, 'queue'),
  cliBin = DEFAULT_CLI_BIN,
  enqueueRunner = null,
} = {}) {
  const file = createJsonFile({
    file: join(stateDir, 'chat-projects.json'),
    schema: 1,
    initial: seedDocument,
  });
  const tmpDir = join(stateDir, 'gemini-web-tmp');

  function usageSummary() {
    const raw = readUsageFile(geminiStateDir);
    return {
      ultra1: summarizeAccountUsage(raw, 'ultra1'),
      ultra2: summarizeAccountUsage(raw, 'ultra2'),
    };
  }

  function status() {
    const accounts = usageSummary();
    const queue = listQueueBucketCountsAndItems(queueDir, { account: 'all', limit: 20 });
    return {
      autoFailover: false,
      serializedQueue: true,
      accounts,
      queue: queue.counts,
      recentJobs: queue.items,
    };
  }

  function reconcileProjectInDoc(project) {
    const pending = project.pendingTurn;
    if (!pending || !pending.jobId) return false;
    if (['limit_reached', 'needs_attention', 'refused', 'timeout', 'failed'].includes(pending.status)) {
      return false;
    }
    const found = readQueueJobRecord(queueDir, pending.jobId);
    if (!found) return false;
    const summary = safeJobSummary(found.rec, found.bucket, true);
    if (found.bucket !== 'done') {
      const nextStatus = summary.status;
      const nextThread = summary.threadUrl || pending.threadUrl || null;
      if (pending.status !== nextStatus || pending.threadUrl !== nextThread) {
        pending.status = nextStatus;
        pending.threadUrl = nextThread;
        pending.updatedAt = nowIso();
        return true;
      }
      return false;
    }
    if (summary.status === 'ready' && typeof summary.response === 'string' && summary.response.length > 0) {
      const replyAt = summary.finishedAt || nowIso();
      project.messages.push({
        id: `msg_${randomUUID().replace(/-/g, '').slice(0, 16)}`,
        role: 'assistant',
        text: summary.response,
        createdAt: replyAt,
        surface: summary.surface || pending.surface || project.surface,
        model: summary.model || pending.model || project.model,
        thinking: summary.thinking ?? pending.thinking ?? null,
        accountId: 'ultra1',
        threadUrl: summary.threadUrl || project.geminiThreadUrl || null,
        ...UNVERIFIED_PROVENANCE,
      });
      if (summary.threadUrl) project.geminiThreadUrl = summary.threadUrl;
      project.pendingTurn = null;
      project.updatedAt = replyAt;
      return true;
    }
    // Terminal non-ready state (limit_reached / needs_attention / refused / timeout / failed)
    pending.status = summary.status;
    pending.error = summary.error;
    pending.message = summary.message;
    pending.resetsAt = summary.resetsAt;
    if (summary.threadUrl) pending.threadUrl = summary.threadUrl;
    pending.updatedAt = summary.finishedAt || nowIso();
    project.updatedAt = pending.updatedAt;
    return true;
  }

  function reconcileAll() {
    let changed = false;
    const doc = file.read();
    for (const p of doc.projects ?? []) {
      if (p.pendingTurn && !['limit_reached', 'needs_attention', 'refused', 'timeout', 'failed'].includes(p.pendingTurn.status)) {
        const found = readQueueJobRecord(queueDir, p.pendingTurn.jobId);
        if (found && (found.bucket === 'done' || found.bucket !== p.pendingTurn.status)) {
          changed = true;
          break;
        }
      }
    }
    if (!changed) return doc;
    return file.mutate((draft) => {
      for (const p of draft.projects ?? []) {
        reconcileProjectInDoc(p);
      }
      return draft;
    });
  }

  function listProjects() {
    const doc = reconcileAll();
    const accounts = usageSummary();
    const projects = [...(doc.projects ?? [])].sort((a, b) => {
      if (a.id === 'instant') return -1;
      if (b.id === 'instant') return 1;
      return String(b.updatedAt || '').localeCompare(String(a.updatedAt || ''));
    });
    return {
      projects,
      ultra1: accounts.ultra1,
      autoFailover: false,
      nonConfidentialOnly: true,
    };
  }

  function getProject(id) {
    const doc = reconcileAll();
    const project = (doc.projects ?? []).find((p) => p.id === id);
    if (!project) throw notFound('chat project not found');
    const accounts = usageSummary();
    return { project, ultra1: accounts.ultra1, autoFailover: false };
  }

  function createProject(body = {}) {
    if (body.account && body.account !== 'ultra1') {
      throw markBeforeWrite(badRequest('account_role_mismatch', 'Chat Projects are statically pinned to ultra1 (no cross-account routing).'));
    }
    const name = normalizeName(body.name);
    const instructions = normalizeInstructions(body.instructions ?? '');
    const surface = normalizeSurface(body.surface, 'chat');
    const model = normalizeModel(body.model, 'carbon');
    const thinking = normalizeThinking(body.thinking, surface, model, 'high');
    const ts = nowIso();
    const project = {
      id: `cp_${randomUUID().replace(/-/g, '').slice(0, 14)}`,
      name,
      instructions,
      surface,
      model,
      thinking,
      accountId: 'ultra1',
      nonConfidentialOnly: true,
      geminiThreadUrl: null,
      createdAt: ts,
      updatedAt: ts,
      messages: [],
      pendingTurn: null,
    };
    file.mutate((draft) => {
      draft.projects = Array.isArray(draft.projects) ? draft.projects : [];
      draft.projects.push(project);
      return project;
    });
    return { project, ultra1: usageSummary().ultra1 };
  }

  function updateProject(id, body = {}) {
    if (body.account && body.account !== 'ultra1') {
      throw markBeforeWrite(badRequest('account_role_mismatch', 'Chat Projects are statically pinned to ultra1.'));
    }
    const existing = (file.read().projects ?? []).find((p) => p.id === id);
    if (!existing) throw markBeforeWrite(notFound('chat project not found'));
    const nextName = body.name !== undefined ? normalizeName(body.name) : existing.name;
    const nextInstructions = body.instructions !== undefined ? normalizeInstructions(body.instructions) : existing.instructions;
    const nextSurface = body.surface !== undefined ? normalizeSurface(body.surface, existing.surface) : existing.surface;
    const nextModel = body.model !== undefined ? normalizeModel(body.model, existing.model) : existing.model;
    const nextThinking = normalizeThinking(
      body.thinking !== undefined ? body.thinking : existing.thinking,
      nextSurface,
      nextModel,
      'high',
    );
    const updated = file.mutate((draft) => {
      const target = (draft.projects ?? []).find((p) => p.id === id);
      if (!target) throw notFound('chat project not found');
      const surfaceChanged = target.surface !== nextSurface;
      target.name = nextName;
      target.instructions = nextInstructions;
      target.surface = nextSurface;
      target.model = nextModel;
      target.thinking = nextThinking;
      // Switching between Chat and Task/VM starts a clean Gemini thread on the next turn.
      if (surfaceChanged) target.geminiThreadUrl = null;
      target.updatedAt = nowIso();
      return target;
    });
    return { project: updated, ultra1: usageSummary().ultra1 };
  }

  function deleteProject(id) {
    if (id === 'instant') {
      throw markBeforeWrite(conflict('cannot_delete_default_project', 'Default Instant project cannot be deleted; use reset-thread instead.'));
    }
    const existing = (file.read().projects ?? []).find((p) => p.id === id);
    if (!existing) throw markBeforeWrite(notFound('chat project not found'));
    if (existing.pendingTurn && ['queued', 'running', 'submitted'].includes(existing.pendingTurn.status)) {
      throw markBeforeWrite(conflict('turn_in_progress', 'Wait for the active Gemini Web turn to finish before deleting this project.'));
    }
    file.mutate((draft) => {
      draft.projects = (draft.projects ?? []).filter((p) => p.id !== id);
      return true;
    });
    return { deleted: true, id };
  }

  function resetThread(id, { clearMessages = false } = {}) {
    const existing = (file.read().projects ?? []).find((p) => p.id === id);
    if (!existing) throw markBeforeWrite(notFound('chat project not found'));
    if (existing.pendingTurn && ['queued', 'running', 'submitted'].includes(existing.pendingTurn.status)) {
      throw markBeforeWrite(conflict('turn_in_progress', 'A Gemini Web turn is currently active for this project.'));
    }
    const updated = file.mutate((draft) => {
      const target = (draft.projects ?? []).find((p) => p.id === id);
      if (!target) throw notFound('chat project not found');
      target.geminiThreadUrl = null;
      target.pendingTurn = null;
      if (clearMessages) target.messages = [];
      target.updatedAt = nowIso();
      return target;
    });
    return { project: updated, ultra1: usageSummary().ultra1 };
  }

  function dismissPending(id) {
    const existing = (file.read().projects ?? []).find((p) => p.id === id);
    if (!existing) throw markBeforeWrite(notFound('chat project not found'));
    if (!existing.pendingTurn) return { project: existing, draftText: null, ultra1: usageSummary().ultra1 };
    if (['queued', 'running', 'submitted'].includes(existing.pendingTurn.status)) {
      throw markBeforeWrite(conflict('turn_in_progress', 'Cannot dismiss an actively queued or running turn.'));
    }
    let draftText = null;
    const updated = file.mutate((draft) => {
      const target = (draft.projects ?? []).find((p) => p.id === id);
      if (!target) throw notFound('chat project not found');
      const userId = target.pendingTurn?.userMessageId;
      if (userId) {
        const idx = target.messages.findIndex((m) => m.id === userId);
        if (idx >= 0) {
          draftText = target.messages[idx].text;
          target.messages.splice(idx, 1);
        }
      }
      target.pendingTurn = null;
      target.updatedAt = nowIso();
      return target;
    });
    return { project: updated, draftText, ultra1: usageSummary().ultra1 };
  }

  async function sendMessage(id, body = {}) {
    if (body.account && body.account !== 'ultra1') {
      throw markBeforeWrite(badRequest('account_role_mismatch', 'Chat Projects are statically pinned to ultra1 (autoFailover=false).'));
    }
    const doc = reconcileAll();
    const project = (doc.projects ?? []).find((p) => p.id === id);
    if (!project) throw markBeforeWrite(notFound('chat project not found'));
    if (project.pendingTurn) {
      throw markBeforeWrite(conflict('turn_pending', 'A previous turn is still pending or awaiting recovery on this project.'));
    }

    const text = typeof body.text === 'string' ? body.text.trim() : '';
    if (!text) throw markBeforeWrite(badRequest('message_empty', 'message text is required'));
    if (text.length > MAX_MESSAGE_CHARS) {
      throw markBeforeWrite(badRequest('message_too_long', `message max ${MAX_MESSAGE_CHARS} chars`));
    }

    const surface = body.surface !== undefined ? normalizeSurface(body.surface, project.surface) : project.surface;
    const model = body.model !== undefined ? normalizeModel(body.model, project.model) : project.model;
    const thinking = normalizeThinking(
      body.thinking !== undefined ? body.thinking : project.thinking,
      surface,
      model,
      'high',
    );
    const useThread = surface === project.surface ? project.geminiThreadUrl : null;

    // Layer 1 fail-closed confidentiality check on both instructions & user message.
    const effectivePrompt = (!useThread && project.instructions)
      ? `[Project context]\n${project.instructions}\n\n[Request]\n${text}`
      : text;
    const gate = checkConfidentialText(effectivePrompt);
    if (!gate.ok) {
      throw markBeforeWrite(new BridgeError(422, 'confidential_content_blocked', '非機密ガードにより送信をブロックしました（Brain・秘密・口座・取引・社内コードはGemini Webへ送れません）。', {
        details: { findings: gate.findings },
      }));
    }

    // Fast pre-limit guard on fresh Ultra1 cache (zero cross-account failover!).
    const ultra1 = usageSummary().ultra1;
    if (ultra1.preLimitReached) {
      throw markBeforeWrite(new BridgeError(429, 'ultra_limit_reached', 'Ultra1の上限保護（90%）に達しました。リセット後に再実行してください（Ultra2への自動切替は行いません）。', {
        retryable: true,
        details: {
          accountId: 'ultra1',
          budgetPct: STATIC_ROLES.ultra1.budgetPct,
          autoFailover: false,
          fiveHour: ultra1.fiveHour,
          weekly: ultra1.weekly,
        },
      }));
    }

    const turnId = `turn_${randomUUID().replace(/-/g, '').slice(0, 14)}`;
    const userMsgId = `msg_${randomUUID().replace(/-/g, '').slice(0, 16)}`;
    const runner = enqueueRunner || defaultCliEnqueue;
    const { exitCode, payload } = await runner({
      cliBin,
      queueDir,
      prompt: effectivePrompt,
      kind: 'chat-project',
      dataClass: 'public',
      account: 'ultra1',
      surface,
      model,
      thinking,
      thread: useThread,
      budgetPct: STATIC_ROLES.ultra1.budgetPct,
      metadata: { projectId: id, turnId },
      tmpDir,
    });

    if (exitCode === 2 || payload?.error === 'gate_refused') {
      throw markBeforeWrite(new BridgeError(422, 'confidential_content_blocked', '非機密ガードにより送信をブロックしました（公開・非機密データのみ利用できます）。', {
        details: { findings: payload?.findings ?? [] },
      }));
    }
    if (exitCode === 4 || payload?.error === 'budget_limit_reached' || payload?.error === 'usage_limit_reached') {
      throw markBeforeWrite(new BridgeError(429, 'ultra_limit_reached', 'Ultra1の上限保護（90%）に達しました。リセット後に再実行してください（Ultra2への自動切替は行いません）。', {
        retryable: true,
        details: {
          accountId: 'ultra1',
          budgetPct: STATIC_ROLES.ultra1.budgetPct,
          autoFailover: false,
          fiveHour: payload?.fiveHour ?? ultra1.fiveHour,
          weekly: payload?.weekly ?? ultra1.weekly,
        },
      }));
    }
    if (exitCode !== 0 || !payload?.ok || !payload?.jobId) {
      throw new BridgeError(503, 'gemini_web_enqueue_failed', payload?.message || 'Gemini Web queue unavailable', {
        retryable: true,
      });
    }

    const ts = nowIso();
    const userMessage = {
      id: userMsgId,
      role: 'user',
      text,
      createdAt: ts,
      surface,
      model,
      thinking,
      accountId: 'ultra1',
    };
    const pendingTurn = {
      turnId,
      jobId: payload.jobId,
      userMessageId: userMsgId,
      status: 'queued',
      surface,
      model,
      thinking,
      accountId: 'ultra1',
      threadUrl: useThread,
      createdAt: ts,
      updatedAt: ts,
      error: null,
      message: null,
      resetsAt: null,
    };

    const updated = file.mutate((draft) => {
      const target = (draft.projects ?? []).find((p) => p.id === id);
      if (!target) throw notFound('chat project not found');
      target.surface = surface;
      target.model = model;
      target.thinking = thinking;
      if (surface !== project.surface) target.geminiThreadUrl = null;
      target.messages.push(userMessage);
      target.pendingTurn = pendingTurn;
      target.updatedAt = ts;
      return target;
    });

    return {
      project: updated,
      turn: pendingTurn,
      job: {
        jobId: payload.jobId,
        status: 'queued',
        accountId: 'ultra1',
        role: STATIC_ROLES.ultra1.role,
        surface,
        model,
        thinking,
        budgetPct: STATIC_ROLES.ultra1.budgetPct,
        ...UNVERIFIED_PROVENANCE,
      },
      ultra1,
    };
  }

  // Ultra2 async delegations (scheduled routines & Work Session sub-tasks) ----
  function listDelegations({ limit = 30 } = {}) {
    const accounts = usageSummary();
    const { counts, items } = listQueueBucketCountsAndItems(queueDir, { account: 'ultra2', limit });
    return {
      accountId: 'ultra2',
      role: STATIC_ROLES.ultra2.role,
      autoFailover: false,
      ultra2: accounts.ultra2,
      counts,
      delegations: items,
    };
  }

  function getDelegation(jobId) {
    if (!JOB_ID_RE.test(jobId) || jobId.includes('..')) {
      throw badRequest('invalid_job_id', 'invalid delegation jobId');
    }
    const found = readQueueJobRecord(queueDir, jobId);
    if (!found) throw notFound('delegation job not found');
    const summary = safeJobSummary(found.rec, found.bucket, true);
    if (summary.accountId && summary.accountId !== 'ultra2') {
      throw notFound('delegation job not found');
    }
    return { delegation: summary };
  }

  async function createDelegation(body = {}) {
    if (body.account && body.account !== 'ultra2') {
      throw markBeforeWrite(badRequest('account_role_mismatch', 'Async routine/session delegations are statically pinned to ultra2 (autoFailover=false).'));
    }
    const kind = typeof body.kind === 'string' && body.kind.trim() ? body.kind.trim() : 'session-subtask';
    if (!ULTRA2_DELEGATION_KINDS.has(kind)) {
      throw markBeforeWrite(badRequest('invalid_delegation_kind', `kind must be an ultra2 batch/session kind (got ${kind})`));
    }
    const dataClass = typeof body.dataClass === 'string' && body.dataClass.trim() ? body.dataClass.trim() : 'public';
    if (dataClass !== 'public' && dataClass !== 'synthetic') {
      throw markBeforeWrite(new BridgeError(422, 'confidential_content_blocked', 'Ultra2 delegations only accept public or synthetic dataClass.'));
    }
    const prompt = typeof body.prompt === 'string' ? body.prompt.trim() : '';
    if (!prompt) throw markBeforeWrite(badRequest('prompt_required', 'prompt is required'));
    if (prompt.length > MAX_MESSAGE_CHARS) {
      throw markBeforeWrite(badRequest('prompt_too_long', `prompt max ${MAX_MESSAGE_CHARS} chars`));
    }

    const gate = checkConfidentialText(prompt);
    if (!gate.ok) {
      throw markBeforeWrite(new BridgeError(422, 'confidential_content_blocked', 'Confidential content blocked by mechanical non-confidential guard.', {
        details: { findings: gate.findings },
      }));
    }

    const surface = normalizeSurface(body.surface, 'task');
    const model = normalizeModel(body.model, 'carbon');
    const thinking = normalizeThinking(body.thinking, surface, model, 'high');
    const budgetPct = body.budgetPct !== undefined ? Number(body.budgetPct) : STATIC_ROLES.ultra2.budgetPct;
    if (!Number.isInteger(budgetPct) || budgetPct < 1 || budgetPct > STATIC_ROLES.ultra2.budgetPct) {
      throw markBeforeWrite(badRequest('invalid_budget_pct', `budgetPct for ultra2 must be an integer between 1 and ${STATIC_ROLES.ultra2.budgetPct}`));
    }

    const ultra2 = usageSummary().ultra2;
    if (ultra2.fresh) {
      const usedMax = Math.max(ultra2.fiveHour?.usedPercent ?? -1, ultra2.weekly?.usedPercent ?? -1);
      if (usedMax >= budgetPct) {
        throw markBeforeWrite(new BridgeError(429, 'ultra_limit_reached', 'Ultra2 pre-limit guard reached; never failing over to Ultra1.', {
          retryable: true,
          details: {
            accountId: 'ultra2',
            budgetPct,
            autoFailover: false,
            fiveHour: ultra2.fiveHour,
            weekly: ultra2.weekly,
          },
        }));
      }
    }

    const runner = enqueueRunner || defaultCliEnqueue;
    const { exitCode, payload } = await runner({
      cliBin,
      queueDir,
      prompt,
      kind,
      dataClass,
      account: 'ultra2',
      surface,
      model,
      thinking,
      thread: null,
      budgetPct,
      metadata: {
        sessionId: typeof body.sessionId === 'string' ? body.sessionId.slice(0, 80) : undefined,
        routineId: typeof body.routineId === 'string' ? body.routineId.slice(0, 80) : undefined,
        label: typeof body.label === 'string' ? body.label.slice(0, 80) : undefined,
      },
      tmpDir,
    });

    if (exitCode === 2 || payload?.error === 'gate_refused') {
      throw markBeforeWrite(new BridgeError(422, 'confidential_content_blocked', 'Prompt refused by mechanical confidentiality gate.', {
        details: { findings: payload?.findings ?? [] },
      }));
    }
    if (exitCode === 4 || payload?.error === 'budget_limit_reached' || payload?.error === 'usage_limit_reached') {
      throw markBeforeWrite(new BridgeError(429, 'ultra_limit_reached', 'Ultra2 pre-limit guard reached; never failing over to Ultra1.', {
        retryable: true,
        details: {
          accountId: 'ultra2',
          budgetPct,
          autoFailover: false,
          fiveHour: payload?.fiveHour ?? ultra2.fiveHour,
          weekly: payload?.weekly ?? ultra2.weekly,
        },
      }));
    }
    if (exitCode !== 0 || !payload?.ok || !payload?.jobId) {
      throw new BridgeError(503, 'gemini_web_enqueue_failed', payload?.message || 'Gemini Web queue unavailable', {
        retryable: true,
      });
    }

    return {
      delegation: {
        jobId: payload.jobId,
        status: 'queued',
        ready: false,
        terminal: false,
        accountId: 'ultra2',
        role: STATIC_ROLES.ultra2.role,
        priority: 'batch',
        kind,
        dataClass,
        surface,
        model,
        thinking,
        budgetPct,
        createdAt: payload.createdAt ?? nowIso(),
        collectUrl: `/v1/gemini-web/delegations/${payload.jobId}`,
        ...UNVERIFIED_PROVENANCE,
      },
      ultra2,
    };
  }

  return {
    status,
    listProjects,
    getProject,
    createProject,
    updateProject,
    deleteProject,
    resetThread,
    dismissPending,
    sendMessage,
    listDelegations,
    getDelegation,
    createDelegation,
  };
}
