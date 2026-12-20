import { createHash, randomBytes } from 'node:crypto';
import { join } from 'node:path';
import { readFileSync } from 'node:fs';
import { createStateFile } from '../store/sqlite-store.mjs';
import { BridgeError, badRequest, conflict, notFound } from '../errors.mjs';
import { createDecisionImages, DECISION_ID, IMAGE_ID, imageNotFound, validDecisionImages } from './images.mjs';
import { FLOW_SETTLED } from './settled.mjs';

const RETENTION = 30 * 86400_000;
const WAIT_FIELDS = ['waiting', 'waitingSince', 'holds'];
const POLICY_PATH = '/Users/laa/hq/harness/decision-policy.json';
const DEFAULT_OWNER_BOARD_GUARD_KINDS = Object.freeze(['money', 'publish', 'deletion', 'legal']);
const ORIGIN_PURPOSES = new Set(['design', 'verdict', 'unverified']);
const GONE_ERRORS = new Set(['agent_archived', 'not_found', 'invalid_target']);
export function text(value, field, max, { optional = false } = {}) {
  if (value == null && optional) return null;
  if (typeof value !== 'string') throw badRequest('decision_invalid', `${field} must be text`);
  const clean = value.replace(/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/gu, '').trim();
  if ((!clean && !optional) || [...clean].length > max) throw badRequest('decision_invalid', `${field} exceeds its limit or is empty`);
  return clean || null;
}
function oneLineText(value, field, max) {
  if (typeof value !== 'string') throw badRequest('decision_invalid', `${field} must be text`);
  if (/[\r\n\p{Zl}\p{Zp}]/u.test(value)) throw badRequest('decision_invalid', `${field} must be one line`);
  return text(value, field, max);
}
export function multilineText(value, field, max, { optional = false } = {}) {
  if (value == null && optional) return null;
  if (typeof value !== 'string') throw badRequest('decision_invalid', `${field} must be text`);
  const clean = value
    .replace(/\r\n?/g, '\n')
    .replace(/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f\p{Cf}\p{Zl}\p{Zp}]/gu, '')
    .split('\n')
    .map((line) => line.replace(/[ \t]+$/g, ''))
    .join('\n')
    .replace(/\n{3,}/g, '\n\n')
    .trim();
  if ((!clean && !optional) || [...clean].length > max) throw badRequest('decision_invalid', `${field} exceeds its limit or is empty`);
  return clean || null;
}
export const requestKey = (value) => text(value, 'requestId', 200);

// Single canonical classification table (fail-closed): on policy failure, every
// 【必ず社長：…】 stays with the owner and no downgrade rules apply.
export function loadDecisionPolicy(policyPath = POLICY_PATH) {
  try {
    const data = JSON.parse(readFileSync(policyPath, 'utf8'));
    if (data.schema !== 'laa.decision-policy.v1') throw new Error('schema');
    const compileEntries = (group, required) => {
      if (!group || typeof group !== 'object' || Array.isArray(group)) throw new Error('group');
      if (!required.every((key) => Object.hasOwn(group, key))) throw new Error('missing kinds');
      return Object.entries(group).map(([id, spec]) => {
        const patterns = spec?.patterns;
        if (!Array.isArray(patterns) || !patterns.length || patterns.some((p) => typeof p !== 'string' || !p)) throw new Error('patterns');
        return { id, pattern: new RegExp(`^(?:${id})$|${patterns.map((p) => `(?:${p})`).join('|')}`, 'iu') };
      });
    };
    const ownerEntries = compileEntries(data.ownerOnlyKinds, ['physical', 'auth', 'trade', 'productionAdoption']);
    const reviewEntries = compileEntries(data.monetReviewHighRiskKinds, ['money', 'publish', 'deletion', 'legal', 'scope']);
    const delegableEntries = compileEntries(data.delegableKinds, ['design']);
    const reviewById = new Map(reviewEntries.map((entry) => [entry.id, entry.pattern]));
    const rawGuards = data.ownerBoardGuardKinds;
    const validGuards = Array.isArray(rawGuards) && rawGuards.length > 0
      && rawGuards.every((id) => typeof id === 'string' && reviewById.has(id));
    const guardIds = validGuards ? rawGuards : DEFAULT_OWNER_BOARD_GUARD_KINDS;
    const compilePatternList = (list) => {
      if (!Array.isArray(list) || !list.length || list.some((p) => typeof p !== 'string' || !p)) throw new Error('guard_patterns');
      return list.map((p) => new RegExp(p, 'iu'));
    };
    const supGuards = data.supervisorOwnerGuards;
    const extraOwnerKinds = compilePatternList(supGuards?.extraOwnerKindPatterns);
    const publishPurchase = compilePatternList(
      (Array.isArray(supGuards?.publishPurchasePatterns) ? supGuards.publishPurchasePatterns : [])
        .filter((p) => p !== '【必ず社長：'),
    );
    return {
      owner: ownerEntries.map((entry) => entry.pattern),
      guard: guardIds.map((id) => reviewById.get(id)),
      review: reviewEntries.map((entry) => entry.pattern),
      delegable: delegableEntries.map((entry) => entry.pattern),
      extraOwnerKinds,
      publishPurchase,
    };
  } catch {
    return {
      owner: [/.+/u],
      guard: [],
      review: [],
      delegable: [],
      extraOwnerKinds: [/.+/u],
      publishPurchase: [/.+/u],
    };
  }
}
const POLICY = loadDecisionPolicy();
const OWNER_IMPACT_RE = /^【必ず社長：([^【】\p{Cc}\p{Cf}\p{Zl}\p{Zp}]+)】([\s\S]*)$/u;
const normalizeKind = (kind) => String(kind).normalize('NFKC').replace(/[\s・、,／/\p{Cf}]/gu, '');
const matchesKind = (group, kind) => group.some((pattern) => pattern.test(normalizeKind(kind)));
export const ownerOnlyKind = (kind) => matchesKind(POLICY.owner, kind);
export const monetReviewHighRiskKind = (kind) => matchesKind(POLICY.review, kind);
export const AUTO_RECOMMEND_REASON = 'おまかせ自動回答（推奨）';
const AUTO_RECOMMEND_SAFE_KINDS = /^(?:確認|判断|方針確認|進め方|confirm|confirmation|check)$/iu;
// Owner-authorized auto-recommend (2026-12-19): only open owner-board items that carry a
// single recommended option, an explicit safe confirmation kind, no images, and no
// owner-only / guard / high-risk / publish-purchase indicators. Fail-closed on anything unrecognized.
export function autoRecommendEligible(r) {
  if (!r || r.status !== 'open' || r.category !== 'owner') return false;
  if (r.escalation || r.highRisk === true) return false;
  if (Array.isArray(r.images) && r.images.length > 0) return false;
  const kind = r.ownerKind;
  if (typeof kind !== 'string' || !kind.trim()) return false;
  if (matchesKind(POLICY.owner, kind) || matchesKind(POLICY.guard, kind)
    || matchesKind(POLICY.review, kind) || matchesKind(POLICY.extraOwnerKinds, kind)) return false;
  if (!AUTO_RECOMMEND_SAFE_KINDS.test(normalizeKind(kind))) return false;
  const impactRest = parseOwnerImpact(r.impact)?.rest ?? '';
  const textFields = [
    r.title,
    r.summary,
    impactRest,
    ...(Array.isArray(r.options) ? r.options.flatMap((o) => [o?.label, o?.detail]) : []),
  ].filter((v) => typeof v === 'string' && v.trim());
  if (textFields.some((v) => POLICY.publishPurchase.some((pattern) => pattern.test(v)))) return false;
  return Array.isArray(r.options) && r.options.filter((o) => o.recommended === true).length === 1;
}
export function parseOwnerImpact(impact) {
  if (typeof impact !== 'string') return null;
  const match = OWNER_IMPACT_RE.exec(impact);
  const kind = match?.[1].trim() || '';
  return kind ? { kind, rest: match[2] } : null;
}
export function decisionCategory(impact, policy = POLICY) {
  const parsed = parseOwnerImpact(impact);
  if (parsed) {
    const { kind } = parsed;
    const highRisk = matchesKind(policy.review, kind);
    if (matchesKind(policy.owner, kind) || matchesKind(policy.guard, kind)) {
      return { category: 'owner', ownerKind: kind, ...(highRisk ? { highRisk: true } : {}) };
    }
    if (highRisk) return { category: 'delegable', ownerKind: kind, highRisk: true };
    return { category: matchesKind(policy.delegable, kind) ? 'delegable' : 'owner', ownerKind: kind };
  }
  return { category: typeof impact === 'string' && impact.startsWith('【任せられる】') ? 'delegable' : 'unmarked', ownerKind: null };
}

const derivedCategory = (r) => {
  const derived = decisionCategory(r.impact);
  if (r.escalation) {
    const highRisk = Boolean(derived.highRisk || monetReviewHighRiskKind(r.escalation.kind));
    return { ...derived, category: 'owner', ownerKind: r.escalation.kind, ...(highRisk ? { highRisk: true } : {}) };
  }
  return derived;
};

const categoryDiffers = (r) => {
  const next = derivedCategory(r);
  const nextHighRisk = next.highRisk === true;
  const curHighRisk = r.highRisk === true;
  return r.category !== next.category || r.ownerKind !== next.ownerKind || curHighRisk !== nextHighRisk || (!nextHighRisk && Object.hasOwn(r, 'highRisk'));
};

const withCategory = (r) => {
  delete r.highRisk;
  return Object.assign(r, derivedCategory(r));
};

const applyCategory = (r) => {
  if (!categoryDiffers(r)) return false;
  withCategory(r);
  return true;
};

function normalizeOrigin(origin) {
  if (origin == null) return null;
  if (typeof origin !== 'object' || Array.isArray(origin)) throw badRequest('decision_invalid', 'origin must be an object');
  if (Object.keys(origin).some((k) => !['kind', 'purpose', 'flowId', 'packageId'].includes(k))) {
    throw badRequest('decision_invalid', 'origin has unknown fields');
  }
  if (origin.kind !== 'flow') throw badRequest('decision_invalid', 'origin.kind must be flow');
  if (typeof origin.purpose !== 'string' || !ORIGIN_PURPOSES.has(origin.purpose)) {
    throw badRequest('decision_invalid', 'origin.purpose must be design, verdict or unverified');
  }
  const flowId = origin.flowId == null ? null : text(origin.flowId, 'origin.flowId', 80);
  const packageId = origin.packageId == null ? null : text(origin.packageId, 'origin.packageId', 80);
  return { kind: 'flow', purpose: origin.purpose, flowId, packageId };
}
// Monet's reason: one line, or two for a design choice (D-47: 「理由を2行で残す」).
function proxyReason(value) {
  if (typeof value !== 'string') throw badRequest('decision_invalid', 'reason must be text');
  const lines = value.split('\n');
  if (lines.length > 2 || lines.some((l) => /[\p{Cc}\p{Zl}\p{Zp}]/u.test(l))) throw badRequest('decision_invalid', 'reason must be one or two lines');
  const clean = lines.map((l) => text(l, 'reason', 200, { optional: lines.length > 1 })).filter(Boolean);
  if (!clean.length || [...clean.join('\n')].length > 200) throw badRequest('decision_invalid', 'reason exceeds its limit or is empty');
  return clean.join('\n');
}

const ANSWER_NOTE_LIMIT = 8000;
function answerNote(value) {
  if (value == null) return null;
  if (typeof value !== 'string') throw badRequest('decision_invalid', 'note must be text');
  if ([...value].length > ANSWER_NOTE_LIMIT) throw badRequest('decision_note_too_long', `回答は${ANSWER_NOTE_LIMIT}文字以内で入力してください。`);
  // Unlike titles, an answer is conversation text. Preserve whitespace,
  // paragraph breaks and emoji joiners; reject non-text control characters.
  if (/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f]/u.test(value)) throw badRequest('decision_invalid', '回答に使用できない制御文字があります。');
  return value.trim() ? value : null;
}

const optionOrder = (options) => options.map((_, i) => i).sort((a, b) => Number(options[b].recommended === true) - Number(options[a].recommended === true));

function input(body) {
  if (!body || typeof body !== 'object' || Array.isArray(body)) throw badRequest('decision_invalid', 'decision must be an object');
  if (!Array.isArray(body.options) || body.options.length < 2 || body.options.length > 6) throw badRequest('decision_invalid', 'choose 2..6 options');
  const options = body.options.map((o) => {
    if (!o || typeof o !== 'object' || Array.isArray(o) || (o.recommended !== undefined && typeof o.recommended !== 'boolean')) throw badRequest('decision_invalid', 'invalid option');
    return { label: text(o.label, 'label', 80), detail: multilineText(o.detail, 'detail', 200, { optional: true }), recommended: o.recommended === true };
  });
  if (options.filter((o) => o.recommended).length > 1) throw badRequest('decision_invalid', 'only one recommended option');
  if (body.allowOther !== undefined && typeof body.allowOther !== 'boolean') throw badRequest('decision_invalid', 'allowOther must be boolean');
  const deadline = text(body.deadline, 'deadline', 80, { optional: true });
  if (deadline && (!/^\d{4}-\d\d-\d\dT\d\d:\d\d(?::\d\d(?:\.\d{1,3})?)?(?:Z|[+-]\d\d:\d\d)$/.test(deadline) || !Number.isFinite(Date.parse(deadline)))) throw badRequest('decision_invalid', 'deadline must be ISO 8601');
  if (deadline) {
    const date = deadline.slice(0, 10);
    if (new Date(`${date}T00:00:00Z`).toISOString().slice(0, 10) !== date) throw badRequest('decision_invalid', 'deadline has an invalid date');
  }
  return {
    title: text(body.title, 'title', 60), summary: multilineText(body.summary, 'summary', 600),
    options: optionOrder(options).map((i) => options[i]), allowOther: body.allowOther !== false,
    impact: multilineText(body.impact, 'impact', 200, { optional: true }), deadline: deadline ? new Date(deadline).toISOString() : null,
    source: { paseoAgentId: text(body.source?.paseoAgentId, 'agent', 200, { optional: true }),
      sessionId: text(body.source?.sessionId, 'sessionId', 200, { optional: true }), name: text(body.source?.name, 'name', 200, { optional: true }) },
    requestId: requestKey(body.requestId),
  };
}

// The CLI and HTTP server open this same file. Every read-modify-write holds
// the shared state-file lock, including delivery reservations and deduplication.
export function createDecisionStore({ dir, now = () => Date.now() }) {
  const file = createStateFile({ file: join(dir, 'decisions.json'), initial: () => ({ records: [], operations: {}, notifications: {} }) });
  const images = createDecisionImages(dir);
  const stamp = () => new Date(now()).toISOString();
  const validTime = (v) => typeof v === 'string' && Number.isFinite(Date.parse(v));
  function validEscalation(e) {
    if (!e || typeof e !== 'object' || Array.isArray(e)) return false;
    const keys = Object.keys(e);
    if (keys.length !== 4 || !keys.every((k) => ['kind', 'reason', 'at', 'by'].includes(k))) return false;
    return text(e.kind, 'kind', 80) === e.kind
      && oneLineText(e.reason, 'reason', 200) === e.reason
      && validTime(e.at)
      && e.by === 'monet';
  }
  function validRecord(r) {
    try {
      if (!r || !DECISION_ID.test(r.id) || !['open', 'answered', 'withdrawn'].includes(r.status)
        || !validTime(r.createdAt) || !validTime(r.updatedAt) || (r.ref !== null && text(r.ref, 'ref', 80) !== r.ref)) return false;
      const normalized = input(r);
      if (Object.entries(normalized).some(([k, v]) => JSON.stringify(r[k]) !== JSON.stringify(v))) return false;
      if (r.images !== undefined && !validDecisionImages(r.images, r.options.length)) return false;
      if (r.escalation !== undefined && !validEscalation(r.escalation)) return false;
      if (r.origin !== undefined) {
        const normOrigin = normalizeOrigin(r.origin);
        if (!normOrigin || JSON.stringify(r.origin) !== JSON.stringify(normOrigin)) return false;
      }
      const expectedOwnerKind = r.escalation ? r.escalation.kind : decisionCategory(r.impact).ownerKind;
      if ((r.category !== undefined || r.ownerKind !== undefined) && r.ownerKind !== expectedOwnerKind) return false;
      // The stored category is re-derived on every read (withCategory). A value written under an older
      // owner-only list (e.g. 売買 filed as delegable before 45c34720c) is stale, not corruption: rejecting it
      // made the whole board answer decisions_store_unavailable (2026-11-28, dec_18266697192f64e8).
      if (r.category !== undefined && !['owner', 'delegable', 'unmarked'].includes(r.category)) return false;
      if (r.status !== 'answered') return r.answer === null && r.delivery === null && r.monetAnswer === undefined && r.overturned === undefined;
      const a = r.answer, d = r.delivery;
      if (r.overturned !== undefined && (r.overturned !== true || !validAnswer(r, r.monetAnswer) || r.monetAnswer.answeredBy !== 'monet' || a?.answeredBy !== 'owner')) return false;
      if (r.monetAnswer !== undefined && !r.overturned) return false;
      // A prior answer remains readable if its kind has since been tightened.
      // Current authority is enforced on new answers, not during schema validation.
      const isValidAnswerMessageId = (value, maxAttempt) => {
        if (typeof value !== 'string') return false;
        const prefix = `${r.id}:answer:`;
        if (!value.startsWith(prefix)) return false;
        const n = value.slice(prefix.length);
        return /^[1-9][0-9]*$/.test(n) && Number.isSafeInteger(Number(n)) && Number(n) <= maxAttempt;
      };
      if (r.previousAttempt !== undefined && (!r.overturned || !d?.waiting || !validTime(r.previousAttempt.at)
        || !isValidAnswerMessageId(r.previousAttempt.messageId, d.attempts - 1))) return false;
      if (!a || !d || !validTime(a.answeredAt) || !['pending', 'delivered', 'failed', 'stored', 'gone'].includes(d.state)
        || !Number.isSafeInteger(d.attempts) || d.attempts < 1 || !isValidAnswerMessageId(d.messageId, d.attempts)
        || (d.state === 'delivered' ? !validTime(d.deliveredAt) : d.deliveredAt !== null)
        || (['failed', 'gone'].includes(d.state) ? text(d.error, 'error', 80) !== d.error : d.error !== null)
        // `waiting` holds an accepted answer for a busy conversation; only a pending delivery may carry it.
        || (d.waiting !== undefined && (d.state !== 'pending' || d.waiting !== true))
        || (d.waitingSince !== undefined && (d.state !== 'pending' || !validTime(d.waitingSince)))
        || (d.holds !== undefined && (d.state !== 'pending' || !Number.isSafeInteger(d.holds) || d.holds < 1))
        || (d.exhausted !== undefined && (d.state !== 'failed' || d.exhausted !== true))) return false;
      return validAnswer(r, a);
    } catch { return false; }
  }
  function validAnswer(r, a) {
    if (!a || !validTime(a.answeredAt) || text(a.deviceId, 'deviceId', 200) !== a.deviceId || answerNote(a.note) !== a.note) return false;
    if (a.answeredBy === 'monet' ? proxyReason(a.reason) !== a.reason
      : (a.answeredBy !== undefined && a.answeredBy !== 'owner') || a.reason !== undefined) return false;
    return a.optionIndex === null ? r.allowOther && a.note === null && Boolean(a.label) && answerNote(a.label) === a.label
      : Number.isInteger(a.optionIndex) && r.options[a.optionIndex]?.label === a.label;
  }
  function checked(s) {
    if (!Array.isArray(s.records) || !s.operations || typeof s.operations !== 'object' || Array.isArray(s.operations)
      || !s.notifications || typeof s.notifications !== 'object' || Array.isArray(s.notifications)
      || s.records.some((r) => !validRecord(r)) || new Set(s.records.map((r) => r.id)).size !== s.records.length
      || Object.values(s.operations).some((op) => !op || typeof op.id !== 'string' || typeof op.digest !== 'string')
      || Object.values(s.notifications).some((keys) => !Array.isArray(keys) || keys.some((k) => typeof k !== 'string'))) {
      throw new Error('invalid decision state');
    }
    return s;
  }
  let validatedViewRef = null;
  function checkedView(s) {
    if (s === validatedViewRef) return s;
    checked(s);
    validatedViewRef = s;
    return s;
  }
  function access(fn) {
    try { return fn(); } catch (e) {
      if (e instanceof BridgeError) throw e;
      throw new BridgeError(503, 'decisions_store_unavailable', '判断の保存先を読み書きできません。', { retryable: true });
    }
  }
  function needsPrune(s, time = now()) {
    const kept = new Set();
    let droppedRecord = false;
    for (const r of s.records) {
      if (r.status === 'open' || time - Date.parse(r.updatedAt) < RETENTION) kept.add(r.id);
      else droppedRecord = true;
    }
    if (droppedRecord) return true;
    for (const op of Object.values(s.operations)) if (!kept.has(op.id)) return true;
    for (const id of Object.keys(s.notifications)) if (!kept.has(id)) return true;
    return false;
  }
  function prune(s, time = now()) {
    let changed = false;
    const beforeLen = s.records.length;
    s.records = s.records.filter((r) => r.status === 'open' || time - Date.parse(r.updatedAt) < RETENTION);
    if (s.records.length !== beforeLen) changed = true;
    const ids = new Set(s.records.map((r) => r.id));
    for (const [key, op] of Object.entries(s.operations)) {
      if (!ids.has(op.id)) {
        delete s.operations[key];
        changed = true;
      }
    }
    for (const id of Object.keys(s.notifications)) {
      if (!ids.has(id)) {
        delete s.notifications[id];
        changed = true;
      }
    }
    return changed;
  }
  // Older records have no category field. Re-read their original prefix instead of guessing.
  let cachedRecordsView = { rawView: null, nextExpiryMs: Infinity, records: null };
  function recordsView() {
    const view = checkedView(file.readView());
    const time = now();
    if (view === cachedRecordsView.rawView && time < cachedRecordsView.nextExpiryMs) {
      return cachedRecordsView.records;
    }
    let nextExpiryMs = Infinity;
    const records = [];
    for (const raw of view.records) {
      if (raw.status !== 'open') {
        const updatedMs = Date.parse(raw.updatedAt);
        if (!(time - updatedMs < RETENTION)) continue;
        const exp = updatedMs + RETENTION;
        if (exp < nextExpiryMs) nextExpiryMs = exp;
      }
      const copy = structuredClone(raw);
      withCategory(copy);
      records.push(copy);
    }
    cachedRecordsView = { rawView: view, nextExpiryMs, records };
    return records;
  }
  const read = () => {
    const view = checkedView(file.readView());
    const s = structuredClone(view);
    prune(s);
    s.records.forEach(withCategory);
    return s;
  };
  const mutate = (fn) => access(() => file.mutate((s, ctx) => {
    checked(s);
    let dirty = prune(s);
    for (const r of s.records) if (applyCategory(r)) dirty = true;
    const out = fn(s, { markDirty() { dirty = true; } });
    if (!dirty) ctx.skipWrite();
    return structuredClone(out);
  }));
  function find(s, id) {
    const r = s.records.find((r) => r.id === id || (r.ref && r.ref === id));
    if (!r) throw notFound('decision not found');
    return r;
  }
  function reserve(s, id, deviceId, body, retry, monetReason = null, { autoRecommend = false } = {}) {
    if (body.quick !== undefined && typeof body.quick !== 'boolean') throw badRequest('decision_invalid', 'quick must be boolean');
    const r = find(s, id);
    if (monetReason && (r.category === 'owner' || r.escalation) && !(autoRecommend && autoRecommendEligible(r))) throw conflict('decision_owner_only', 'この判断は社長だけが回答できます。');
    const key = monetReason ? JSON.stringify([autoRecommend ? 'auto' : 'monet', r.id, 'proxy']) : JSON.stringify([deviceId, requestKey(body.requestId)]);
    const note = retry ? null : answerNote(body.note);
    const optionIndex = body.optionIndex ?? null;
    const digest = createHash('sha256').update(JSON.stringify([r.id, retry, optionIndex, note, ...(monetReason ? [monetReason] : [])])).digest('hex');
    if (s.operations[key]) {
      if (s.operations[key].digest !== digest) throw conflict('decision_request_conflict', 'requestId was used for a different answer');
      return { decision: r, replayed: true };
    }
    if (retry) {
      if (r.status !== 'answered' || r.delivery?.state !== 'failed') throw conflict('decision_closed', 'only failed delivery can be retried');
    } else {
      const overturning = !monetReason && r.answer?.answeredBy === 'monet';
      if (r.status !== 'open' && !overturning) throw conflict('decision_closed', 'decision is already closed');
      if ((body.quick || monetReason) && r.deadline !== null && Date.parse(r.deadline) < now()) throw conflict('decision_expired', '回答期限を過ぎています。判断ボードで確認してください。');
      if (optionIndex === null ? (!r.allowOther || !note) : (!Number.isInteger(optionIndex) || optionIndex < 0 || optionIndex >= r.options.length)) throw badRequest('decision_invalid', 'choose an option or provide a free answer');
      if (overturning) {
        r.monetAnswer = r.answer;
        r.overturned = true;
        // Cancel a held proxy answer. If its send is already in flight, queue
        // the owner's answer behind it so an older answer cannot arrive last.
        if (r.delivery.state === 'pending' && !r.delivery.waiting) r.previousAttempt = { messageId: r.delivery.messageId, at: r.updatedAt };
      }
      r.answer = { optionIndex, label: optionIndex === null ? note : r.options[optionIndex].label, note: optionIndex === null ? null : note,
        answeredAt: stamp(), deviceId, answeredBy: monetReason ? 'monet' : 'owner', ...(monetReason ? { reason: monetReason } : {}) };
      r.status = 'answered';
    }
    const attempts = (r.delivery?.attempts ?? 0) + 1;
    r.delivery = { state: r.source.paseoAgentId ? 'pending' : 'stored', attempts, messageId: `${r.id}:answer:${attempts}`, deliveredAt: null, error: null,
      ...(r.previousAttempt ? { waiting: true, waitingSince: stamp() } : {}) };
    r.updatedAt = stamp();
    s.operations[key] = { id: r.id, digest };
    return { decision: r, replayed: false };
  }
  return {
    file: file.file,
    // `read()` already returns a fresh clone via `file.read()`, so no second structuredClone is needed.
    all: () => access(() => structuredClone(recordsView())),
    allView: () => access(() => recordsView()),
    expireAndReadOpen({ clone = true } = {}) {
      const due = (r) => r.status === 'open' && r.deadline !== null && Date.parse(r.deadline) <= now();
      const viewRecords = access(() => recordsView());
      if (!viewRecords.some(due)) return clone ? structuredClone(viewRecords) : viewRecords;
      return mutate((s, { markDirty }) => {
        for (const r of s.records.filter(due)) {
          r.status = 'withdrawn';
          r.withdrawReason = 'expired';
          r.updatedAt = stamp();
          markDirty();
        }
        return s.records;
      });
    },
    get: (id) => access(() => structuredClone(find({ records: recordsView() }, id))),
    image(id, imgId, size) {
      if (!DECISION_ID.test(id) || !IMAGE_ID.test(imgId)) throw imageNotFound();
      return access(() => images.read(recordsView().find((r) => r.id === id), imgId, size, now()));
    },
    add(body, imageInputs = [], { origin = null } = {}) {
      if (decisionCategory(body?.impact).category === 'unmarked') throw new BridgeError(428, 'decision_category_required',
        '影響の先頭に【必ず社長：種類】または【任せられる】を付けてください。社長だけが答えるのは本人の物理操作・本人認証・実口座の売買開始・最終見た目/採用承認と課金・契約・公開・削除・申告等で、デザイン案・範囲拡大を含むほかはMonetが回答します。');
      const value = withCategory(input(body));
      const cleanOrigin = normalizeOrigin(origin);
      const staged = access(() => images.stage(imageInputs, optionOrder(body.options)));
      try {
        return mutate((s, { markDirty }) => {
          const existing = s.records.find((r) => r.requestId === value.requestId && r.source.paseoAgentId === value.source.paseoAgentId);
          if (existing) return { decision: existing, replayed: true };
          // The same conversation asking again about the same subject replaces
          // its open ask instead of adding a second board item (2026-11-28).
          const superseded = value.source.paseoAgentId ? s.records.filter((r) => r.status === 'open'
            && r.source.paseoAgentId === value.source.paseoAgentId && r.title === value.title) : [];
          for (const r of superseded) { r.status = 'withdrawn'; r.updatedAt = stamp(); }
          const r = { id: `dec_${randomBytes(8).toString('hex')}`, ref: null, status: 'open', ...value,
            ...(cleanOrigin ? { origin: cleanOrigin } : {}),
            createdAt: stamp(), updatedAt: stamp(), answer: null, delivery: null };
          if (staged) {
            // Publish before the JSON write under the same lock. If that write
            // fails or is interrupted, sync can reclaim the unreferenced dir.
            staged.publish(r.id);
            r.images = staged.images;
          }
          s.records.push(r);
          markDirty();
          return { decision: r, replayed: false, ...(superseded.length ? { superseded: superseded.map((x) => x.id) } : {}) };
        });
      } finally { if (staged) access(staged.cleanup); }
    },
    // Tighten-only escalation by Monet onto an open board record: idempotent,
    // never removed, and causes category/ownerKind to derive as owner.
    escalate(id, { kind, reason } = {}) {
      const cleanKind = text(kind, 'kind', 80);
      const cleanReason = oneLineText(reason, 'reason', 200);
      return mutate((s, { markDirty }) => {
        const r = find(s, id);
        if (r.status !== 'open') throw conflict('decision_closed', 'only open decisions can be escalated');
        if (r.escalation) return { decision: r, replayed: true };
        r.escalation = { kind: cleanKind, reason: cleanReason, at: stamp(), by: 'monet' };
        withCategory(r);
        r.updatedAt = stamp();
        markDirty();
        return { decision: r, replayed: false };
      });
    },
    withdraw(id, reason, { ifOpen = false } = {}) {
      text(reason, 'reason', 200); // A reason is required; no extra conversation text is retained.
      return mutate((s, { markDirty }) => {
        const r = find(s, id);
        if (r.status === 'withdrawn' || (ifOpen && r.status !== 'open')) return r;
        if (r.status !== 'open') throw conflict('decision_closed', 'decision is already closed');
        r.status = 'withdrawn';
        r.updatedAt = stamp();
        markDirty();
        return r;
      });
    },
    // Open items whose requirement flow, package or requirement has settled
    // (settled.mjs). One write for the pass; anything no longer open is left as is.
    withdrawSettled(ids) {
      const due = new Set(ids);
      if (!due.size) return [];
      return mutate((s, { markDirty }) => s.records.filter((r) => due.has(r.id) && r.status === 'open').map((r) => {
        Object.assign(r, { status: 'withdrawn', withdrawReason: FLOW_SETTLED, updatedAt: stamp() });
        markDirty();
        return r.id;
      }));
    },
    // The conversation that asked is gone: its saved answer can never be
    // delivered, so it leaves the board and a retry is refused (owner, 2026-11-14).
    retire(id, reason, messageId) {
      text(reason, 'reason', 80);
      return mutate((s, { markDirty }) => {
        const r = find(s, id);
        const d = r.delivery;
        if (r.status !== 'answered' || d?.state !== 'failed' || (messageId && d.messageId !== messageId)) return r;
        delete d.exhausted;
        Object.assign(d, { state: 'gone', error: reason, deliveredAt: null });
        r.updatedAt = stamp();
        markDirty();
        return r;
      });
    },
    // Explicit dismissal of an answered decision whose delivery failed: keeps
    // the recorded answer in history while retiring it off the board (2026-12-10).
    dismiss(id, { deviceId = 'cli', requestId = null, reason = 'owner_dismissed' } = {}) {
      const cleanDevice = text(deviceId, 'deviceId', 200);
      const cleanReason = text(reason, 'reason', 80);
      const cleanReq = requestId == null ? null : requestKey(requestId);
      return mutate((s, { markDirty }) => {
        const r = find(s, id);
        const key = cleanReq == null ? null : JSON.stringify([cleanDevice, cleanReq]);
        const digest = cleanReq == null ? null : createHash('sha256').update(JSON.stringify(['dismiss', r.id, cleanReason])).digest('hex');
        if (key && s.operations[key]) {
          if (s.operations[key].digest !== digest) throw conflict('decision_request_conflict', 'requestId was used for a different action');
          return { decision: r, replayed: true };
        }
        if (r.status === 'answered' && r.delivery?.state === 'gone') {
          if (key) {
            s.operations[key] = { id: r.id, digest };
            markDirty();
          }
          return { decision: r, replayed: true };
        }
        if (r.status !== 'answered' || r.delivery?.state !== 'failed') {
          throw conflict('decision_closed', 'only answered decisions with failed delivery can be dismissed');
        }
        delete r.delivery.exhausted;
        Object.assign(r.delivery, { state: 'gone', error: cleanReason, deliveredAt: null });
        r.updatedAt = stamp();
        if (key) s.operations[key] = { id: r.id, digest };
        markDirty();
        return { decision: r, replayed: false };
      });
    },
    reserve: (id, deviceId, body, retry = false) => mutate((s, { markDirty }) => {
      const res = reserve(s, id, text(deviceId, 'deviceId', 200), body, retry);
      if (!res.replayed) markDirty();
      return res;
    }),
    reserveMonet: (id, body, reason) => mutate((s, { markDirty }) => {
      const res = reserve(s, id, 'monet', body, false, proxyReason(reason));
      if (!res.replayed) markDirty();
      return res;
    }),
    // Owner-authorized toggle: answers a safe owner-board item with its recommended option,
    // recorded as a Monet proxy answer the owner can still overturn.
    autoRecommend: (id, reason = AUTO_RECOMMEND_REASON) => mutate((s, { markDirty }) => {
      const r = find(s, id);
      if (!autoRecommendEligible(r)) throw conflict('decision_auto_recommend_ineligible', 'この判断は自動回答できません。');
      const optionIndex = r.options.findIndex((o) => o.recommended === true);
      const res = reserve(s, id, 'monet', { optionIndex, note: null }, false, proxyReason(reason), { autoRecommend: true });
      if (!res.replayed) markDirty();
      return res;
    }),
    // `queued`: the conversation accepted the answer into its queue behind a running turn.
    // `fromStored`: flow-owned delivery (source.paseoAgentId === null) confirmed after consumeDecision / consumeRaised.
    // `retire`: atomically transition a failed GONE_ERRORS delivery directly to `gone` in one locked write.
    settle(id, messageId, state, error = null, { queued = false, fromStored = false, exhausted = false, retire = false } = {}) {
      return mutate((s, { markDirty }) => {
        const r = find(s, id);
        if (r.previousAttempt?.messageId === messageId) {
          delete r.previousAttempt;
          markDirty();
        }
        const allowed = fromStored ? (r.delivery?.state === 'pending' || r.delivery?.state === 'stored') : r.delivery?.state === 'pending';
        if (r.delivery?.messageId !== messageId || !allowed) return r;
        delete r.previousAttempt;
        for (const key of WAIT_FIELDS) delete r.delivery[key];
        delete r.delivery.exhausted;
        const nextState = (retire && state === 'failed' && GONE_ERRORS.has(error)) ? 'gone' : state;
        Object.assign(r.delivery, { state: nextState, error, deliveredAt: nextState === 'delivered' ? stamp() : null,
          ...(nextState === 'delivered' && queued ? { queued: true } : {}),
          ...(nextState === 'failed' && exhausted ? { exhausted: true } : {}) });
        r.updatedAt = stamp();
        markDirty();
        return r;
      });
    },
    // The conversation is busy: keep the accepted answer and let the Bridge
    // deliver it, with the same message id, once that turn ends.
    hold(id, messageId) {
      return mutate((s, { markDirty }) => {
        const r = find(s, id);
        const d = r.delivery;
        if (r.previousAttempt?.messageId === messageId) {
          delete r.previousAttempt;
          markDirty();
        }
        if (d?.messageId !== messageId || d.state !== 'pending' || d.waiting) return r;
        Object.assign(d, { waiting: true, waitingSince: d.waitingSince ?? stamp(), holds: (d.holds ?? 0) + 1 });
        r.updatedAt = stamp();
        markDirty();
        return r;
      });
    },
    // Claim a waiting answer for one send. Only the claimant sends; a Bridge
    // that stops mid-send leaves a plain pending record, which is never resent.
    release(id, messageId) {
      return mutate((s, { markDirty }) => {
        const r = find(s, id);
        const d = r.delivery;
        if (d?.messageId !== messageId || d.state !== 'pending' || !d.waiting) return null;
        if (r.previousAttempt && now() - Date.parse(r.previousAttempt.at) <= 60_000) return null;
        delete r.previousAttempt;
        delete d.waiting;
        r.updatedAt = stamp();
        markDirty();
        return r;
      });
    },
    // Answers an earlier Bridge filed as failed because the conversation was busy.
    requeueBusy() {
      const isBusy = (r) => r.status === 'answered' && r.delivery?.state === 'failed' && r.delivery.error === 'session_busy' && r.source.paseoAgentId;
      const view = access(() => checkedView(file.readView()));
      if (!view.records.some(isBusy)) return [];
      return mutate((s, { markDirty }) => s.records.filter(isBusy)
        .map((r) => {
          delete r.delivery.exhausted;
          Object.assign(r.delivery, { state: 'pending', error: null, deliveredAt: null, waiting: true, waitingSince: stamp(), holds: 1 });
          r.updatedAt = stamp();
          markDirty();
          return r;
        }));
    },
    // Failed deliveries of Monet answers are hidden from the owner's board, so the
    // Bridge requeues non-gone failures through the bounded waiting path.
    requeueMonetFailed({ maxMs = 86_400_000, maxHolds = 50 } = {}) {
      const current = now();
      const isEligible = (r) => r.status === 'answered'
        && r.answer?.answeredBy === 'monet'
        && r.delivery?.state === 'failed'
        && !GONE_ERRORS.has(r.delivery.error)
        && r.delivery.error !== 'delivery_wait_expired'
        && !r.delivery.exhausted
        && Boolean(r.source.paseoAgentId)
        && r.delivery.attempts < maxHolds
        && current - Date.parse(r.answer.answeredAt) <= maxMs;
      const view = access(() => checkedView(file.readView()));
      if (!view.records.some(isEligible)) return [];
      return mutate((s, { markDirty }) => s.records.filter(isEligible)
        .map((r) => {
          const attempts = r.delivery.attempts + 1;
          delete r.delivery.exhausted;
          Object.assign(r.delivery, {
            state: 'pending',
            attempts,
            // Preserve the original messageId so daemon-side deduplication prevents
            // duplicate delivery on retries (especially after `delivery_unconfirmed`).
            messageId: r.delivery.messageId || `${r.id}:answer:${attempts}`,
            error: null,
            deliveredAt: null,
            waiting: true,
            waitingSince: r.answer.answeredAt,
            holds: attempts,
          });
          r.updatedAt = stamp();
          markDirty();
          return r;
        }));
    },
    notificationDone(id, key) { return access(() => Boolean(checkedView(file.readView()).notifications[id]?.includes(key))); },
    markNotification(id, key) {
      mutate((s, { markDirty }) => {
        const keys = s.notifications[id] ??= [];
        if (!keys.includes(key)) {
          keys.push(key);
          markDirty();
        }
      });
    },
    prune: () => access(() => {
      const time = now();
      const view = checkedView(file.readView());
      images.prune(view.records, time);
      if (!needsPrune(view, time) && !view.records.some(categoryDiffers)) return;
      file.mutate((s, ctx) => {
        checked(s);
        const nowTime = now();
        images.prune(s.records, nowTime);
        let dirty = prune(s, nowTime);
        for (const r of s.records) if (applyCategory(r)) dirty = true;
        if (!dirty) ctx.skipWrite();
      });
    }),
  };
}
