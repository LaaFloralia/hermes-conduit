// Gemini Web Async Delegation (Ultra2 routines & Work Session sub-tasks) backed
// by the single serialized `laa-gemini-task` queue. Strictly non-confidential /
// public-only with mechanical fail-closed guards, static role partitioning,
// pre-limit stops, and zero cross-account failover or unverified auto-writeback.
// Chat Projects (Ultra1 interactive UI/routes) were retired on 2026-12-14.

import { execFile } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { chmodSync, existsSync, mkdirSync, readdirSync, readFileSync, statSync, unlinkSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { promisify } from 'node:util';
import { BridgeError, badRequest, markBeforeWrite, notFound } from '../errors.mjs';

const execFileAsync = promisify(execFile);

export const SURFACES = new Set(['chat', 'task']);
export const MODELS = new Set(['carbon', 'neon', 'hydrogen']);
export const THINKING_LEVELS = new Set(['low', 'standard', 'high']);

export const STATIC_ROLES = Object.freeze({
  ultra1: Object.freeze({
    accountId: 'ultra1',
    role: 'primary_active',
    budgetPct: 100,
    priority: 'interactive',
  }),
  ultra2: Object.freeze({
    accountId: 'ultra2',
    role: 'standby_zero_consumption_reserve',
    budgetPct: 0,
    priority: 'standby',
  }),
});

const ULTRA2_OPT_IN_BUDGET_PCT = 80;
const DEFAULT_POLICY_FILE = '/Users/laa/hq/harness/web-gemini-dots-policy.json';

export function ultra2EnabledByPolicy(env = process.env) {
  const file = env.LAA_WEB_GEMINI_POLICY_FILE || DEFAULT_POLICY_FILE;
  if (!existsSync(file)) return false;
  try {
    const pol = JSON.parse(readFileSync(file, 'utf8'));
    const ar = pol?.accountRouting;
    if (!ar || typeof ar !== 'object') return false;
    if (ar.ultra2Enabled === false) return false;
    if (['0', 'false', 'no', 'off'].includes(env.LAA_GEMINI_ULTRA2_ENABLED?.toLowerCase())) return false;
    if (ar.routingMode === 'primary_then_fallback_on_fresh_confirmed_exhaustion') {
      return ar.ultra2Enabled === true && ar.fallbackAccount === 'ultra2';
    }
    if (String(ar.batchAccount || '').trim().toLowerCase() === 'ultra1') return false;
    return ar.ultra2Enabled === true;
  } catch {
    return false;
  }
}

function roleInfoFor(accountId, env = process.env) {
  const base = STATIC_ROLES[accountId];
  if (accountId === 'ultra2' && ultra2EnabledByPolicy(env)) {
    return { ...base, role: 'routines_and_session_delegation', budgetPct: ULTRA2_OPT_IN_BUDGET_PCT, priority: 'batch', locked: false };
  }
  return { ...base, locked: accountId === 'ultra2' };
}

export const ULTRA2_DELEGATION_KINDS = new Set([
  'session-subtask',
  'session-adviser',
  'ja-routine',
  'task-media',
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

const ownerThreadRegex = (acct) => (acct === 'ultra1'
  ? /^https:\/\/gemini\.google\.com\/u\/1\/app\/[0-9a-f]{12,32}$/
  : /^https:\/\/gemini\.google\.com\/u\/2\/app\/[0-9a-f]{12,32}$/);
const DEFAULT_PRIORITY_FILE = join(homedir(), '.local', 'state', 'laa-usage', 'account-priority.json');

export function resolveActiveGeminiWebAccount(env = process.env, now = new Date(), state = DEFAULT_GEMINI_STATE_DIR) {
  // ultra1 is the default/fallback active account. ultra2 is only routed when
  // explicitly enabled in both policy (accountRouting.ultra2Enabled) and priority.
  if (!ultra2EnabledByPolicy(env)) return 'ultra1';
  const file = env.LAA_ACCOUNT_PRIORITY_FILE || (env.NODE_TEST_CONTEXT ? null : DEFAULT_PRIORITY_FILE);
  if (!file || !existsSync(file)) return 'ultra1';
  try {
    const doc = JSON.parse(readFileSync(file, 'utf8'));
    const google = doc?.google;
    if (!google || typeof google !== 'object') return 'ultra1';
    const jstDay = new Intl.DateTimeFormat('en-CA', { timeZone: 'Asia/Tokyo' }).format(now);
    const ultra2End = google.accounts?.ultra2;
    const ultra2Active = Object.hasOwn(google.accounts ?? {}, 'ultra2') && (!ultra2End || jstDay < ultra2End);
    const exclusion = google.excluded?.ultra2;
    if (!ultra2Active || (exclusion && !(Date.parse(exclusion) <= now.getTime()))) return 'ultra1';
    const policy = JSON.parse(readFileSync(env.LAA_WEB_GEMINI_POLICY_FILE || DEFAULT_POLICY_FILE, 'utf8')).accountRouting;
    if (policy.routingMode === 'primary_then_fallback_on_fresh_confirmed_exhaustion') {
      // New jobs only. Never replay a submitted job or infer exhaustion from an error.
      const first = readUsageFile(state).ultra1;
      const age = now.getTime() - Date.parse(first?.checkedAt);
      if (!(age >= -300_000 && age <= (policy.freshSeconds ?? 2700) * 1000)) return 'ultra1';
      const exhausted = [first.fiveHour, first.weekly].some((meter) => meter?.usedPercent === 100
        && (!meter.resetsAt || Date.parse(meter.resetsAt) > now.getTime()));
      return exhausted ? 'ultra2' : 'ultra1';
    }
    let choice = google.preferred;
    const special = google.dates?.[jstDay];
    if (special && google.changedOn !== jstDay) choice = special;
    return choice === 'ultra2' && ultra2Active ? 'ultra2' : 'ultra1';
  } catch {
    return 'ultra1';
  }
}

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
const MAX_MESSAGE_CHARS = 8000;

// Defense-in-depth Layer 1 mechanical confidentiality guard (Layer 2 runs inside
// `laa-gemini-task delegate` -> Python `gate_prompt` + `gemini_context.audit_text`).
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

function normalizeSurface(value, fallback = 'task') {
  const v = value === undefined || value === null || value === '' ? fallback : String(value).trim().toLowerCase();
  if (!SURFACES.has(v)) throw markBeforeWrite(badRequest('invalid_surface', 'surface must be chat or task'));
  return v;
}

// Carbon only when the caller names it (2026-12-23). Same defaults as laa-gemini-task.
function normalizeModel(value, fallback = 'neon') {
  const v = value === undefined || value === null || value === '' ? fallback : String(value).trim().toLowerCase();
  if (!MODELS.has(v)) throw markBeforeWrite(badRequest('invalid_model', 'model must be carbon, neon, or hydrogen'));
  return v;
}

function normalizeThinking(value, surface, model, fallback = 'high') {
  if (surface !== 'chat') return null;
  if (value === undefined || value === null || value === '') {
    return model === 'hydrogen' ? 'standard' : fallback;
  }
  let v = String(value).trim().toLowerCase();
  if (v === 'medium' || v === 'default' || v === 'normal') v = 'standard';
  if (!THINKING_LEVELS.has(v)) {
    throw markBeforeWrite(badRequest('invalid_thinking', 'thinking must be low, standard, or high (Gemini Web does not support xhigh/max)'));
  }
  return v;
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
  const roleInfo = roleInfoFor(accountId);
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
  const preLimitReached = roleInfo.locked ? true : (effectiveFresh && maxPct >= roleInfo.budgetPct);
  return {
    accountId,
    role: roleInfo.role,
    priority: roleInfo.priority,
    budgetPct: roleInfo.budgetPct,
    locked: roleInfo.locked,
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
    role: rec?.role ?? (roleInfoFor(rec?.account ?? res.accountId)?.role ?? null),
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
    kind !== 'owner-fallback' ? 'delegate' : 'enqueue',
    '--prompt-file', promptFile,
    '--data-class', dataClass,
    '--kind', kind,
    ...(kind !== 'owner-fallback' ? [] : ['--account', account]),
    '--surface', surface,
    '--model', model,
    '--budget-pct', String(budgetPct),
    '--queue-dir', queueDir,
  ];
  if (thinking) args.push('--thinking', thinking);
  if (thread) args.push('--thread', thread);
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
  const tmpDir = join(stateDir, 'gemini-web-tmp');
  const activeAccount = () => resolveActiveGeminiWebAccount(process.env, new Date(), geminiStateDir);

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
      autoFailover: false, // No replay after submission.
      serializedQueue: true,
      activeAccount: activeAccount(),
      ultra2Enabled: ultra2EnabledByPolicy(),
      accounts,
      queue: queue.counts,
      recentJobs: queue.items,
    };
  }

  // Active Ultra async delegations (scheduled routines & Work Session sub-tasks) ----
  function listDelegations({ limit = 30 } = {}) {
    const activeAcct = activeAccount();
    const accounts = usageSummary();
    const { counts, items } = listQueueBucketCountsAndItems(queueDir, { account: activeAcct, limit });
    return {
      accountId: activeAcct,
      role: roleInfoFor(activeAcct).role,
      autoFailover: false,
      ultra2: accounts[activeAcct],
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
    const activeAcct = activeAccount();
    if (summary.accountId && summary.accountId !== activeAcct) {
      throw notFound('delegation job not found');
    }
    return { delegation: summary };
  }

  async function createDelegation(body = {}) {
    const activeAcct = activeAccount();
    if (body.account && body.account !== activeAcct) {
      throw markBeforeWrite(badRequest('account_role_mismatch', `Async routine/session delegations are statically pinned to ${activeAcct} (autoFailover=false).`));
    }
    const kind = typeof body.kind === 'string' && body.kind.trim() ? body.kind.trim() : 'session-subtask';
    if (!ULTRA2_DELEGATION_KINDS.has(kind)) {
      throw markBeforeWrite(badRequest('invalid_delegation_kind', `kind must be an ultra2 batch/session kind (got ${kind})`));
    }
    const dataClass = typeof body.dataClass === 'string' && body.dataClass.trim() ? body.dataClass.trim() : 'public';
    if (dataClass !== 'public' && dataClass !== 'synthetic') {
      throw markBeforeWrite(new BridgeError(422, 'confidential_content_blocked', 'Ultra2 delegations only accept public or synthetic dataClass.'));
    }
    if (body.sessionId !== undefined && (typeof body.sessionId !== 'string' || !/^[A-Za-z0-9][A-Za-z0-9_-]{0,79}$/.test(body.sessionId))) {
      throw markBeforeWrite(badRequest('invalid_session_id', 'Expected a Work session identifier.'));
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

    const surface = normalizeSurface(body.surface);
    const model = normalizeModel(body.model);
    const thinking = normalizeThinking(body.thinking, surface, model, 'high');
    const roleInfo = roleInfoFor(activeAcct);
    const maxBudget = roleInfo.budgetPct;
    const budgetPct = body.budgetPct !== undefined ? Number(body.budgetPct) : roleInfo.budgetPct;
    if (!Number.isInteger(budgetPct) || budgetPct < 1 || budgetPct > maxBudget) {
      throw markBeforeWrite(badRequest('invalid_budget_pct', `budgetPct for ${activeAcct} must be an integer between 1 and ${maxBudget}`));
    }

    const acctUsage = usageSummary()[activeAcct];
    if (acctUsage.fresh) {
      const usedMax = Math.max(acctUsage.fiveHour?.usedPercent ?? -1, acctUsage.weekly?.usedPercent ?? -1);
      if (usedMax >= budgetPct) {
        throw markBeforeWrite(new BridgeError(429, 'ultra_limit_reached', `${activeAcct} pre-limit guard reached; no cross-account failover.`, {
          retryable: true,
          details: {
            accountId: activeAcct,
            budgetPct,
            autoFailover: false,
            fiveHour: acctUsage.fiveHour,
            weekly: acctUsage.weekly,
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
      account: activeAcct,
      surface,
      model,
      thinking,
      thread: null,
      budgetPct,
      metadata: {
        sessionId: body.sessionId,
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
      throw markBeforeWrite(new BridgeError(429, 'ultra_limit_reached', `${activeAcct} pre-limit guard reached; no cross-account failover.`, {
        retryable: true,
        details: {
          accountId: activeAcct,
          budgetPct,
          autoFailover: false,
          fiveHour: payload?.fiveHour ?? acctUsage.fiveHour,
          weekly: payload?.weekly ?? acctUsage.weekly,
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
        accountId: activeAcct,
        role: roleInfo.role,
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
      ultra2: acctUsage,
    };
  }

  // Ultra2 instant owner public Q&A / brainstorming fallback (primary meter exhaustion) ----
  function getOwnerFallback(jobId) {
    if (!JOB_ID_RE.test(jobId) || jobId.includes('..')) {
      throw badRequest('invalid_job_id', 'invalid fallback jobId');
    }
    const found = readQueueJobRecord(queueDir, jobId);
    if (!found) throw notFound('fallback job not found');
    const summary = safeJobSummary(found.rec, found.bucket, true);
    if (summary.accountId && !['ultra1', 'ultra2'].includes(summary.accountId)) {
      throw notFound('fallback job not found');
    }
    if (summary.kind && summary.kind !== 'owner-fallback') {
      throw notFound('fallback job not found');
    }
    return { fallback: summary };
  }

  async function createOwnerFallback(body = {}) {
    const activeAcct = activeAccount();
    if (body.account && body.account !== activeAcct) {
      throw markBeforeWrite(badRequest('account_role_mismatch', `Owner instant fallback is statically pinned to ${activeAcct} (autoFailover=false).`));
    }
    const dataClass = typeof body.dataClass === 'string' && body.dataClass.trim() ? body.dataClass.trim() : 'public';
    if (dataClass !== 'public' && dataClass !== 'synthetic') {
      throw markBeforeWrite(new BridgeError(422, 'confidential_content_blocked', 'Owner Web Gemini fallback only accepts public or synthetic dataClass.'));
    }
    const prompt = typeof body.prompt === 'string' ? body.prompt.trim() : '';
    if (!prompt) throw markBeforeWrite(badRequest('prompt_required', 'prompt is required'));
    if (prompt.length > MAX_MESSAGE_CHARS) {
      throw markBeforeWrite(badRequest('prompt_too_long', `prompt max ${MAX_MESSAGE_CHARS} chars`));
    }
    let threadUrl = null;
    if (body.threadUrl !== undefined && body.threadUrl !== null && body.threadUrl !== '') {
      const candidate = String(body.threadUrl).trim().split('?')[0].split('#')[0];
      if (!ownerThreadRegex(activeAcct).test(candidate)) {
        throw markBeforeWrite(badRequest('invalid_thread_url', `threadUrl must be an ${activeAcct} thread URL`));
      }
      threadUrl = candidate;
    }

    const gate = checkConfidentialText(prompt);
    if (!gate.ok) {
      throw markBeforeWrite(new BridgeError(422, 'confidential_content_blocked', 'Confidential content blocked by mechanical non-confidential guard.', {
        details: { findings: gate.findings },
      }));
    }

    const surface = normalizeSurface(body.surface);
    const model = normalizeModel(body.model);
    const thinking = normalizeThinking(body.thinking, surface, model, 'high');
    const roleInfo = roleInfoFor(activeAcct);
    const maxBudget = roleInfo.budgetPct;
    const budgetPct = body.budgetPct !== undefined ? Number(body.budgetPct) : roleInfo.budgetPct;
    if (!Number.isInteger(budgetPct) || budgetPct < 1 || budgetPct > maxBudget) {
      throw markBeforeWrite(badRequest('invalid_budget_pct', `budgetPct for ${activeAcct} must be an integer between 1 and ${maxBudget}`));
    }

    const acctUsage = usageSummary()[activeAcct];
    if (acctUsage.fresh) {
      const usedMax = Math.max(acctUsage.fiveHour?.usedPercent ?? -1, acctUsage.weekly?.usedPercent ?? -1);
      if (usedMax >= budgetPct) {
        throw markBeforeWrite(new BridgeError(429, 'ultra_limit_reached', `${activeAcct} pre-limit guard reached; no account failover.`, {
          retryable: true,
          details: {
            accountId: activeAcct,
            budgetPct,
            autoFailover: false,
            fiveHour: acctUsage.fiveHour,
            weekly: acctUsage.weekly,
          },
        }));
      }
    }

    const runner = enqueueRunner || defaultCliEnqueue;
    const { exitCode, payload } = await runner({
      cliBin,
      queueDir,
      prompt,
      kind: 'owner-fallback',
      dataClass,
      account: activeAcct,
      surface,
      model,
      thinking,
      thread: threadUrl,
      budgetPct,
      metadata: {
        label: typeof body.label === 'string' ? body.label.slice(0, 80) : 'owner-instant-fallback',
      },
      tmpDir,
    });

    if (exitCode === 2 || payload?.error === 'gate_refused') {
      throw markBeforeWrite(new BridgeError(422, 'confidential_content_blocked', 'Prompt refused by mechanical confidentiality gate.', {
        details: { findings: payload?.findings ?? [] },
      }));
    }
    if (exitCode === 4 || payload?.error === 'budget_limit_reached' || payload?.error === 'usage_limit_reached') {
      throw markBeforeWrite(new BridgeError(429, 'ultra_limit_reached', `${activeAcct} pre-limit guard reached; no account failover.`, {
        retryable: true,
        details: {
          accountId: activeAcct,
          budgetPct,
          autoFailover: false,
          fiveHour: payload?.fiveHour ?? acctUsage.fiveHour,
          weekly: payload?.weekly ?? acctUsage.weekly,
        },
      }));
    }
    if (exitCode !== 0 || !payload?.ok || !payload?.jobId) {
      throw new BridgeError(503, 'gemini_web_enqueue_failed', payload?.message || 'Gemini Web queue unavailable', {
        retryable: true,
      });
    }

    return {
      fallback: {
        jobId: payload.jobId,
        status: 'queued',
        ready: false,
        terminal: false,
        accountId: activeAcct,
        role: roleInfo.role,
        priority: 'interactive',
        kind: 'owner-fallback',
        dataClass,
        surface,
        model,
        thinking,
        threadUrl,
        budgetPct,
        createdAt: payload.createdAt ?? nowIso(),
        collectUrl: `/v1/gemini-web/owner-fallback/${payload.jobId}`,
        ...UNVERIFIED_PROVENANCE,
      },
      ultra2: acctUsage,
    };
  }

  return {
    status,
    listDelegations,
    getDelegation,
    createDelegation,
    getOwnerFallback,
    createOwnerFallback,
  };
}
