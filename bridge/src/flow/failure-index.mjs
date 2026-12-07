// Thin, bounded ETRIEL-derived failure index for the requirement flow.
// Records normalized causes with factual preconditions, refutation observations,
// and evidence pointers under the Bridge state directory. Never stores secrets
// or owner prose, never modifies prompts/config/code/limits, blocks only
// identical retries (same package + same signature + unchanged preconditions),
// and emits improvement proposals only to the existing findings store.

import { createHash, randomBytes } from 'node:crypto';
import { join } from 'node:path';
import { createJsonFile } from '../routes/state-file.mjs';
import { SHIPPED_LIMITS } from './config.mjs';

const DAY_MS = 86_400_000;
const MAX_BY_PACKAGE = 24;
const MAX_PRECONDITIONS = 8;
const MAX_PRECONDITION_CHARS = 120;
const MAX_SIGNATURE_CHARS = 160;
const MAX_REFUTATION_CHARS = 240;
const MAX_EVIDENCE_CHARS = 240;

const SECRET_PATTERNS = [
  /-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----/g,
  /\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}(?:\.[A-Za-z0-9_-]*)?/g,
  /\b(?:sk|pk|rk|ghp|gho|ghs|github_pat|xox[abpr]|AKIA|AIza|ya29|op|ops)[-_][A-Za-z0-9_.-]{8,}/g,
  /\b(?:Bearer|Basic)\s+[A-Za-z0-9._~+/=-]{8,}/gi,
  /\b(?:token|password|passwd|secret|api[_-]?key|auth(?:orization)?)\s*[:=]\s*[^\s,;'"`]+/gi,
];

const clip = (value, max) => {
  const chars = [...String(value ?? '')];
  return chars.length > max ? `${chars.slice(0, max - 1).join('')}…` : chars.join('');
};

const sha16 = (value) => createHash('sha256').update(String(value ?? ''), 'utf8').digest('hex').slice(0, 16);

function scrubForbidden(text, forbidTexts = []) {
  let out = String(text ?? '');
  for (const raw of Array.isArray(forbidTexts) ? forbidTexts : []) {
    if (typeof raw !== 'string') continue;
    const candidates = [raw.trim(), ...raw.split(/\r?\n/).map((line) => line.trim())];
    for (const needle of candidates) {
      if ([...needle].length < 4) continue;
      if (out.includes(needle)) out = out.split(needle).join('[omitted]');
    }
  }
  return out;
}

export function sanitizeFailureText(value, { forbidTexts = [], maxChars = 240 } = {}) {
  let out = String(value ?? '').replace(/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/g, ' ');
  for (const re of SECRET_PATTERNS) out = out.replace(re, '[redacted]');
  out = scrubForbidden(out, forbidTexts);
  out = out.replace(/\s+/gu, ' ').trim();
  return clip(out, maxChars);
}

export function normalizeSignature(raw, { forbidTexts = [] } = {}) {
  let out = sanitizeFailureText(raw, { forbidTexts, maxChars: 400 });
  if (!out) return 'unknown_failure';
  out = out
    .replace(/\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})/gi, '<ts>')
    .replace(/\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b/gi, '<uuid>')
    .replace(/\b(?:flw|ses|evt|dec|req|prj|fai|fnd)_[0-9a-f]{8,24}\b/gi, '<id>')
    .replace(/\b[0-9a-f]{12,64}\b/gi, '<hex>')
    .replace(/(?:\/(?:var\/folders|tmp|private\/tmp)[^\s:,;)]*)/gi, '<tmp>')
    .replace(/\/Users\/[^/\s]+\//g, '~/')
    .replace(/:\d{4,5}\b/g, ':<port>')
    .replace(/\bline\s+\d+\b/gi, 'line <n>')
    .replace(/\bpid[=:\s]+\d+\b/gi, 'pid=<n>')
    .toLowerCase()
    .replace(/\s+/gu, ' ')
    .trim();
  return clip(out || 'unknown_failure', MAX_SIGNATURE_CHARS);
}

export function normalizePreconditions(raw, { forbidTexts = [] } = {}) {
  const items = [];
  const push = (entry) => {
    const clean = sanitizeFailureText(entry, { forbidTexts, maxChars: MAX_PRECONDITION_CHARS });
    if (clean) items.push(clean);
  };
  if (typeof raw === 'string') {
    for (const part of raw.split(/[;\n]/)) push(part);
  } else if (Array.isArray(raw)) {
    for (const part of raw) {
      if (part != null) push(part);
    }
  } else if (raw && typeof raw === 'object') {
    for (const [key, val] of Object.entries(raw).sort(([a], [b]) => a.localeCompare(b))) {
      if (val === undefined || val === null || val === '') continue;
      const rendered = Array.isArray(val) ? val.map(String).join(',') : String(val);
      push(`${key}=${rendered}`);
    }
  }
  const unique = [...new Set(items)].sort();
  return unique.slice(0, MAX_PRECONDITIONS);
}

export function hashPreconditions(preconditions) {
  return sha16(JSON.stringify(Array.isArray(preconditions) ? preconditions : normalizePreconditions(preconditions)));
}

function normalizeRepo(repo) {
  if (typeof repo !== 'string') return null;
  const clean = repo.trim();
  if (!clean || !clean.startsWith('/') || clean.includes('\0') || clean.split('/').includes('..')) return null;
  return clip(clean, 240);
}

function clampLimits(limits = {}) {
  const shipped = SHIPPED_LIMITS.failureIndex;
  const bound = (val, ceiling, min) => (Number.isInteger(val) && val >= min ? Math.min(val, ceiling) : ceiling);
  return {
    maxEntries: bound(limits.maxEntries, shipped.maxEntries, 1),
    maxAgeDays: bound(limits.maxAgeDays, shipped.maxAgeDays, 1),
    maxPerPrompt: bound(limits.maxPerPrompt, shipped.maxPerPrompt, 0),
  };
}

export function formatKnownFailures(entries = [], { max = SHIPPED_LIMITS.failureIndex.maxPerPrompt } = {}) {
  const cap = Math.min(Number.isInteger(max) && max >= 0 ? max : SHIPPED_LIMITS.failureIndex.maxPerPrompt, SHIPPED_LIMITS.failureIndex.maxPerPrompt);
  const rows = (Array.isArray(entries) ? entries : []).slice(0, cap);
  if (!rows.length) return '';
  const lines = [
    'KNOWN FAILURES (do not repeat unchanged; refute preconditions before proceeding)',
    ...rows.map((entry) => {
      const pre = Array.isArray(entry.preconditions) && entry.preconditions.length
        ? entry.preconditions.join('; ')
        : '(none recorded)';
      return `- known failure: ${entry.signature} | precondition: ${pre} | how to refute: ${entry.refutation}${entry.evidence ? ` [evidence: ${entry.evidence}]` : ''}`;
    }),
  ];
  return lines.join('\n');
}

// Classifies a failure row into its aggregated cause category.
export function causeCategoryOf({ signature = '', kind = '' } = {}) {
  const sig = String(signature ?? '').toLowerCase();
  if (sig.startsWith('verify_stages_missing:')) return 'verify_stages';
  if (sig.startsWith('laa-verify:')) {
    const parts = sig.slice('laa-verify:'.length).split('|');
    const isVerifyEnv = parts.some((part) => (
      part.includes('exit=126:')
      || part.includes('exit=127:')
      || (part.includes(':error:') && /\bspawn\b/.test(part.slice(part.indexOf(':error:') + ':error:'.length)))
    ));
    return isVerifyEnv ? 'verify_env' : 'verify_checks';
  }
  void kind;
  return 'rework';
}

// Maps only systemic categories to a single aggregated Findings requestId.
// Package-level categories (verify_checks, rework) return null: they stay in
// flow-failure-index.json, KNOWN FAILURES prompts, and identical-retry checks.
export function proposalKeyOf(entry) {
  const category = causeCategoryOf(entry ?? {});
  if (category === 'verify_env') return 'flow-failure-proposal:verify-env';
  if (category === 'verify_stages') return 'flow-failure-proposal:verify-stages';
  return null;
}

export function failureProposalKey(entry) {
  return proposalKeyOf(entry);
}

const PROPOSAL_TITLES = Object.freeze({
  verify_env: '検証コマンド実行不能の再発（機械照合）',
  verify_stages: '多段検証の記録漏れ再発（要件フロー）',
});

// Writes an aggregated improvement proposal to the existing findings store once
// fresh rows of the same systemic category accumulate causeCount >= 2.
// Never modifies prompts, config, code or limits, and ignores pre-migration rows
// that carry no causeCount.
export function proposeImprovement({ entry, entries, findingStore } = {}) {
  if (!entry || !findingStore || typeof findingStore.add !== 'function') return null;
  const requestId = proposalKeyOf(entry);
  if (!requestId) return null;
  const category = causeCategoryOf(entry);
  const pool = Array.isArray(entries) ? entries : [entry];
  const rows = pool.filter((row) => (
    row
    && Number.isInteger(row.causeCount)
    && row.causeCount >= 1
    && (row.cause ?? causeCategoryOf(row)) === category
  ));
  const totalOccurrences = rows.reduce((sum, row) => sum + row.causeCount, 0);
  if (totalOccurrences < 2) return null;

  const sortedRows = [...rows].sort((a, b) => (Date.parse(b.at) || 0) - (Date.parse(a.at) || 0));
  const latest = sortedRows[0] ?? entry;

  const flowIds = new Set();
  const targets = [];
  const seenTargets = new Set();
  const addTarget = (repo, pkgId) => {
    const r = typeof repo === 'string' && repo.trim() ? repo.trim().replace(/^\/Users\/[^/]+\//, '~/') : null;
    const p = typeof pkgId === 'string' && pkgId.trim() ? pkgId.trim() : null;
    const label = r && p ? `${r}#${p}` : (r || p);
    if (label && !seenTargets.has(label)) {
      seenTargets.add(label);
      targets.push(label);
    }
  };
  const exitCounts = new Map();
  let firstMs = Infinity;
  let lastMs = -Infinity;
  let firstAt = null;
  let lastAt = null;

  for (const row of sortedRows) {
    if (typeof row.flowId === 'string' && row.flowId.trim()) flowIds.add(row.flowId.trim());
    const bpEntries = Object.entries(row.byPackage ?? {});
    if (bpEntries.length) {
      for (const [pkgKey, meta] of bpEntries) {
        if (typeof meta?.flowId === 'string' && meta.flowId.trim()) flowIds.add(meta.flowId.trim());
        addTarget(row.repo, pkgKey);
      }
    } else {
      addTarget(row.repo, row.packageId);
    }
    const sig = String(row.signature ?? '');
    const seenExits = new Set();
    for (const match of sig.matchAll(/exit=(\d+)/g)) seenExits.add(`exit=${match[1]}`);
    if (!seenExits.size && /:error:[^|]*\bspawn\b/i.test(sig)) seenExits.add('spawn');
    for (const code of seenExits) exitCounts.set(code, (exitCounts.get(code) ?? 0) + row.causeCount);

    const f = row.firstAt ?? row.at;
    const fMs = Date.parse(f);
    if (Number.isFinite(fMs) && fMs < firstMs) { firstMs = fMs; firstAt = f; }
    const l = row.at;
    const lMs = Date.parse(l);
    if (Number.isFinite(lMs) && lMs > lastMs) { lastMs = lMs; lastAt = l; }
  }

  const targetSummary = targets.slice(0, 5).join(', ') || '記録なし';
  const topExits = [...exitCounts.entries()]
    .sort((a, b) => (b[1] - a[1]) || a[0].localeCompare(b[0]))
    .slice(0, 4)
    .map(([code, count]) => `${code}(${count})`)
    .join(', ') || '該当なし';
  const span = `${firstAt ?? '不明'}〜${lastAt ?? '不明'}`;
  const title = clip(PROPOSAL_TITLES[category] ?? '検証失敗の再発（機械照合）', 40);
  const found = category === 'verify_env'
    ? clip(
      `機械照合の実行不能（${category}）が計${totalOccurrences}回・${flowIds.size}フロー（${sortedRows.length}署名）で再発しています。対象: ${targetSummary}。主な終了コード: ${topExits}。期間: ${span}。`,
      600,
    )
    : clip(
      `多段検証の記録漏れ（${category}）が計${totalOccurrences}回・${flowIds.size}フロー（${sortedRows.length}署名）で再発しています。対象: ${targetSummary}。期間: ${span}。`,
      600,
    );
  const latestEvidence = latest.evidence || 'unpointed';
  const evidence = clip(
    `flow-failure-index.json category=${category} rows=${sortedRows.length} total=${totalOccurrences} latest=${latest.id} evidence=${latestEvidence}`,
    1200,
  );
  const plan = category === 'verify_env'
    ? clip(
      `証跡（${latest.id} / ${latestEvidence}）を起点に、機械照合ゲート（bridge/src/verify/gate.mjs・laa-verify.mjs）の実行PATH、受入checkのコマンド判定、既定cwdの解決を点検し、実行不能の環境要因を是正します。`,
      1200,
    )
    : clip(
      `証跡（${latest.id} / ${latestEvidence}）を起点に、多段検証の判定入力と422差し戻し経路（bridge/src/flow/verify-stages.mjs・pipeline.mjs）を点検し、記録漏れの発生要因を是正します。`,
      1200,
    );
  return findingStore.add({
    requestId,
    title,
    found,
    evidence,
    plan,
    effort: 'small',
    source: { sessionId: null, name: '要件フロー｜失敗索引' },
  });
}

export function createFailureIndex({ dir, file = null, now = () => Date.now(), limits = {} } = {}) {
  const target = file ?? join(dir, 'flow-failure-index.json');
  const store = createJsonFile({
    file: target,
    schema: 1,
    initial: () => ({ entries: [] }),
  });

  function pruneEntries(entries, activeLimits) {
    const cfg = clampLimits(activeLimits);
    const cutoff = now() - cfg.maxAgeDays * DAY_MS;
    const fresh = (Array.isArray(entries) ? entries : [])
      .filter((row) => row && typeof row.signature === 'string' && Number.isFinite(Date.parse(row.at)) && Date.parse(row.at) >= cutoff)
      .sort((a, b) => Date.parse(b.at) - Date.parse(a.at));
    return fresh.slice(0, cfg.maxEntries);
  }

  function record({
    flowId = null,
    packageId = null,
    repo = null,
    kind = 'rework',
    signature,
    preconditions = [],
    refutation = '',
    evidence = '',
    ownerTexts = [],
    limits: callLimits = limits,
  } = {}) {
    const normSig = normalizeSignature(signature, { forbidTexts: ownerTexts });
    const sigKey = sha16(normSig);
    const normPre = normalizePreconditions(preconditions, { forbidTexts: ownerTexts });
    const preHash = hashPreconditions(normPre);
    const normRefute = sanitizeFailureText(refutation || 'Observe passing check or changed precondition before retrying.', {
      forbidTexts: ownerTexts,
      maxChars: MAX_REFUTATION_CHARS,
    });
    const normEvidence = sanitizeFailureText(evidence || (flowId ? `flow:${flowId}` : 'unpointed'), {
      forbidTexts: ownerTexts,
      maxChars: MAX_EVIDENCE_CHARS,
    });
    const normRepo = normalizeRepo(repo);
    const cleanPkg = typeof packageId === 'string' && packageId.trim() ? clip(packageId.trim(), 48) : null;
    const cleanFlow = typeof flowId === 'string' && flowId.trim() ? clip(flowId.trim(), 48) : null;
    const resolvedKind = kind || 'rework';
    const cause = causeCategoryOf({ signature: normSig, kind: resolvedKind });
    const at = new Date(now()).toISOString();

    return store.mutate((doc) => {
      doc.entries = pruneEntries(doc.entries, callLimits);
      const existing = doc.entries.find((row) => row.signature === normSig);
      if (existing) {
        existing.at = at;
        existing.count = (existing.count ?? 1) + 1;
        existing.cause = cause;
        existing.causeCount = Number.isInteger(existing.causeCount) && existing.causeCount >= 1
          ? existing.causeCount + 1
          : 1;
        existing.flowId = cleanFlow ?? existing.flowId;
        existing.packageId = cleanPkg ?? existing.packageId;
        existing.repo = normRepo ?? existing.repo;
        existing.kind = resolvedKind || existing.kind;
        existing.preconditions = normPre;
        existing.preconditionHash = preHash;
        existing.refutation = normRefute;
        existing.evidence = normEvidence;
        existing.byPackage = { ...(existing.byPackage ?? {}) };
        if (cleanPkg) {
          existing.byPackage[cleanPkg] = { preconditionHash: preHash, at, flowId: cleanFlow };
          const keys = Object.keys(existing.byPackage);
          if (keys.length > MAX_BY_PACKAGE) {
            keys.sort((a, b) => Date.parse(existing.byPackage[a].at) - Date.parse(existing.byPackage[b].at));
            for (const drop of keys.slice(0, keys.length - MAX_BY_PACKAGE)) delete existing.byPackage[drop];
          }
        }
        doc.entries = pruneEntries(doc.entries, callLimits);
        return { entry: structuredClone(existing), deduplicated: true };
      }
      const entry = {
        id: `fai_${randomBytes(8).toString('hex')}`,
        at,
        firstAt: at,
        count: 1,
        cause,
        causeCount: 1,
        flowId: cleanFlow,
        packageId: cleanPkg,
        repo: normRepo,
        kind: resolvedKind,
        signature: normSig,
        signatureKey: sigKey,
        preconditions: normPre,
        preconditionHash: preHash,
        refutation: normRefute,
        evidence: normEvidence,
        byPackage: cleanPkg ? { [cleanPkg]: { preconditionHash: preHash, at, flowId: cleanFlow } } : {},
      };
      doc.entries.unshift(entry);
      doc.entries = pruneEntries(doc.entries, callLimits);
      return { entry: structuredClone(entry), deduplicated: false };
    });
  }

  function list({ limits: callLimits = limits } = {}) {
    return structuredClone(pruneEntries(store.read().entries, callLimits));
  }

  function match({ repo = null, packageId = null, flowId = null, limit = null, limits: callLimits = limits } = {}) {
    const cfg = clampLimits(callLimits);
    const cap = Math.min(Number.isInteger(limit) && limit >= 0 ? limit : cfg.maxPerPrompt, cfg.maxPerPrompt, SHIPPED_LIMITS.failureIndex.maxPerPrompt);
    if (cap <= 0) return [];
    const normRepo = normalizeRepo(repo);
    const cleanPkg = typeof packageId === 'string' && packageId.trim() ? packageId.trim() : null;
    const cleanFlow = typeof flowId === 'string' && flowId.trim() ? flowId.trim() : null;
    const entries = pruneEntries(store.read().entries, callLimits);
    const scored = [];
    for (const entry of entries) {
      const samePkg = Boolean(cleanPkg && (entry.packageId === cleanPkg || Object.hasOwn(entry.byPackage ?? {}, cleanPkg)));
      const sameRepo = Boolean(normRepo && entry.repo === normRepo);
      const sameFlow = Boolean(cleanFlow && entry.flowId === cleanFlow);
      if (!samePkg && !sameRepo && !sameFlow) continue;
      const score = (samePkg && sameRepo ? 4 : 0) + (samePkg ? 2 : 0) + (sameRepo ? 1 : 0) + (sameFlow ? 1 : 0);
      scored.push({ entry, score, atMs: Date.parse(entry.at) || 0 });
    }
    scored.sort((a, b) => (b.score - a.score) || (b.atMs - a.atMs));
    return structuredClone(scored.slice(0, cap).map((item) => item.entry));
  }

  // Blocks ONLY an identical retry: same package + same normalized signature + unchanged preconditions.
  function checkRetry({ packageId = null, signature, preconditions = [], ownerTexts = [], limits: callLimits = limits } = {}) {
    const normSig = normalizeSignature(signature, { forbidTexts: ownerTexts });
    const normPre = normalizePreconditions(preconditions, { forbidTexts: ownerTexts });
    const preHash = hashPreconditions(normPre);
    const cleanPkg = typeof packageId === 'string' && packageId.trim() ? packageId.trim() : null;
    const entries = pruneEntries(store.read().entries, callLimits);
    const entry = entries.find((row) => row.signature === normSig) ?? null;
    if (!entry) {
      return { block: false, reason: 'new_signature', signature: normSig, preconditions: normPre, preconditionHash: preHash, entry: null };
    }
    if (!cleanPkg) {
      return { block: false, reason: 'no_package', signature: normSig, preconditions: normPre, preconditionHash: preHash, entry: structuredClone(entry) };
    }
    const pkgState = entry.byPackage?.[cleanPkg] ?? (entry.packageId === cleanPkg ? { preconditionHash: entry.preconditionHash } : null);
    if (!pkgState) {
      return { block: false, reason: 'different_package', signature: normSig, preconditions: normPre, preconditionHash: preHash, entry: structuredClone(entry) };
    }
    if (pkgState.preconditionHash === preHash) {
      return { block: true, reason: 'identical_retry', signature: normSig, preconditions: normPre, preconditionHash: preHash, entry: structuredClone(entry) };
    }
    return { block: false, reason: 'preconditions_changed', signature: normSig, preconditions: normPre, preconditionHash: preHash, entry: structuredClone(entry) };
  }

  return {
    file: store.file,
    record,
    list,
    match,
    checkRetry,
  };
}
