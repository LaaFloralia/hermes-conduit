import { randomBytes } from 'node:crypto';
import { join } from 'node:path';
import { createJsonFile } from '../routes/state-file.mjs';
import { BridgeError, badRequest, conflict } from '../errors.mjs';
import { VALID_TARGET_APPS } from '../business/brand.mjs';
import { isValidIsoDate, todayJst } from '../owner-goals.mjs';

export const PROPOSAL_ID = /^tpr_[0-9a-f]{16}$/;
const DAY = 86_400_000;
const MAX_OPEN_DEFERRED = 30;
const STALE_OPEN_DAYS = 45;
const DISMISSED_KEEP_DAYS = 90;
const DONE_KEEP_DAYS = 400;
const RECENTLY_DISMISSED_DAYS = 90;
const DEFAULT_DEFER_DAYS = 30;
const MAX_DEFER_DAYS = 180;

const STATUSES = new Set(['open', 'deferred', 'adopted', 'done', 'dismissed']);
const PRICING_TYPES = new Set(['free', 'paid', 'freemium', 'usage']);
const CURRENCIES = new Set(['JPY', 'USD']);
const PERIODS = new Set(['month', 'year', 'once', 'usage']);
const EFFORTS = new Set(['small', 'medium', 'large']);
const STALE_REASON = '45日動きがないため自動見送り';

function validateText(value, field, max, { optional = false, oneLine = true } = {}) {
  if (value === undefined || value === null || (optional && typeof value === 'string' && value.trim() === '')) {
    if (optional) return null;
    throw badRequest('proposal_invalid', `${field}を入力してください。`);
  }
  const invalid = oneLine ? /[\p{Cc}\p{Zl}\p{Zp}]/u : /[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f]/u;
  if (typeof value !== 'string' || invalid.test(value) || !value.trim() || [...value.trim()].length > max) {
    throw badRequest('proposal_invalid', `${field}: ${max}文字以内${oneLine ? 'の1行' : ''}で入力してください。`);
  }
  return value.trim();
}

function validateUrl(raw) {
  if (raw === undefined || raw === null || raw === '') return null;
  if (typeof raw !== 'string' || raw.length > 300) {
    throw badRequest('proposal_invalid', 'tool.urlは300文字以内のhttps URLで指定してください。');
  }
  let parsed;
  try {
    parsed = new URL(raw.trim());
  } catch {
    throw badRequest('proposal_invalid', 'tool.urlの形式が正しくありません。');
  }
  if (parsed.protocol !== 'https:') {
    throw badRequest('proposal_invalid', 'tool.urlはhttpsのみ許可されます。');
  }
  const host = parsed.hostname.toLowerCase();
  if (host === 'localhost' || host.endsWith('.local') || /^\d+\.\d+\.\d+\.\d+$/.test(host) || host.includes(':')) {
    throw badRequest('proposal_invalid', 'tool.urlにローカル・IPアドレスは指定できません。');
  }
  return parsed.toString();
}

function validateCost(pricingType, cost) {
  if (pricingType === 'free') {
    if (cost !== undefined && cost !== null) {
      throw badRequest('proposal_invalid', '無料ツール（free）にcostは指定できません。');
    }
    return null;
  }
  if (cost === undefined || cost === null) {
    if (pricingType === 'paid') {
      throw badRequest('proposal_invalid', '有料ツール（paid）はcostが必須です。');
    }
    return null;
  }
  if (typeof cost !== 'object' || Array.isArray(cost)) {
    throw badRequest('proposal_invalid', 'costはオブジェクトで指定してください。');
  }
  const amount = Number(cost.amount);
  if (!Number.isFinite(amount) || amount <= 0 || amount > 1e9) {
    throw badRequest('proposal_invalid', 'cost.amountは0より大きく10億以下の数値で指定してください。');
  }
  const currency = String(cost.currency ?? '').toUpperCase();
  if (!CURRENCIES.has(currency)) {
    throw badRequest('proposal_invalid', 'cost.currencyはJPYまたはUSDを指定してください。');
  }
  const period = String(cost.period ?? '');
  if (!PERIODS.has(period)) {
    throw badRequest('proposal_invalid', 'cost.periodはmonth・year・once・usageのいずれかです。');
  }
  let taxIncluded = null;
  if (cost.taxIncluded !== undefined && cost.taxIncluded !== null) {
    if (typeof cost.taxIncluded !== 'boolean') {
      throw badRequest('proposal_invalid', 'cost.taxIncludedは真偽値またはnullで指定してください。');
    }
    taxIncluded = cost.taxIncluded;
  }
  const note = validateText(cost.note, 'cost.note', 200, { optional: true });
  return { amount, currency, period, taxIncluded, note };
}

function normalizedToolKey(targetApp, toolName) {
  return `${targetApp}::${String(toolName ?? '').normalize('NFKC').trim().toLowerCase()}`;
}

function addDaysIso(isoDate, days) {
  const ms = Date.parse(`${isoDate}T00:00:00Z`) + days * DAY;
  return new Date(ms).toISOString().slice(0, 10);
}

function costMatches(a, b) {
  if (!a || !b) return false;
  return Number(a.amount) === Number(b.amount)
    && String(a.currency).toUpperCase() === String(b.currency).toUpperCase()
    && String(a.period) === String(b.period);
}

export function createToolProposalStore({ dir, now = () => Date.now() }) {
  const file = createJsonFile({
    file: join(dir, 'tool-proposals.json'),
    schema: 1,
    initial: () => ({ records: [] }),
  });
  const unavailable = () => new BridgeError(503, 'proposals_store_unavailable', 'ツール提案の保存先を読み書きできません。', { retryable: true });
  const missing = () => new BridgeError(404, 'proposal_not_found', 'ツール提案が見つかりません。');

  function readRows(doc) {
    if (!doc || !Array.isArray(doc.records)) throw unavailable();
    return doc.records;
  }

  function applyLifecycle(doc, atMs) {
    const rows = readRows(doc);
    const today = todayJst(atMs);
    const stamp = new Date(atMs).toISOString();
    let changed = false;

    for (const row of rows) {
      if (row.status === 'deferred' && typeof row.deferUntil === 'string' && row.deferUntil <= today) {
        row.status = 'open';
        row.deferUntil = null;
        row.updatedAt = stamp;
        changed = true;
      } else if (row.status === 'open' && atMs - Date.parse(row.updatedAt) >= STALE_OPEN_DAYS * DAY) {
        row.status = 'dismissed';
        row.dismissedBy = 'stale';
        row.dismissedAt = stamp;
        row.result = STALE_REASON;
        row.updatedAt = stamp;
        changed = true;
      }
    }

    const retained = rows.filter((row) => {
      if (row.status === 'dismissed' && row.dismissedAt && atMs - Date.parse(row.dismissedAt) >= DISMISSED_KEEP_DAYS * DAY) {
        changed = true;
        return false;
      }
      if (row.status === 'done' && row.doneAt && atMs - Date.parse(row.doneAt) >= DONE_KEEP_DAYS * DAY) {
        changed = true;
        return false;
      }
      return true;
    });
    if (retained.length !== rows.length) doc.records = retained;
    return changed;
  }

  function needsLifecycle(doc, atMs) {
    const rows = readRows(doc);
    const today = todayJst(atMs);
    for (const row of rows) {
      if (row.status === 'deferred' && typeof row.deferUntil === 'string' && row.deferUntil <= today) return true;
      if (row.status === 'open' && atMs - Date.parse(row.updatedAt) >= STALE_OPEN_DAYS * DAY) return true;
      if (row.status === 'dismissed' && row.dismissedAt && atMs - Date.parse(row.dismissedAt) >= DISMISSED_KEEP_DAYS * DAY) return true;
      if (row.status === 'done' && row.doneAt && atMs - Date.parse(row.doneAt) >= DONE_KEEP_DAYS * DAY) return true;
    }
    return false;
  }

  function mutate(fn) {
    try {
      return file.mutate((doc, ctx) => {
        const lifecycleChanged = applyLifecycle(doc, now());
        return fn(readRows(doc), { lifecycleChanged, skipWrite: ctx.skipWrite });
      });
    } catch (error) {
      if (error instanceof BridgeError) throw error;
      throw unavailable();
    }
  }

  function all() {
    let view;
    try {
      view = file.readView();
    } catch {
      throw unavailable();
    }
    if (needsLifecycle(view, now())) {
      return mutate((rows, { lifecycleChanged, skipWrite }) => {
        if (!lifecycleChanged) skipWrite();
        return structuredClone(rows);
      });
    }
    return structuredClone(readRows(view));
  }

  return {
    all,

    sweep() {
      let view;
      try {
        view = file.readView();
      } catch {
        throw unavailable();
      }
      if (!needsLifecycle(view, now())) return;
      mutate((_rows, { lifecycleChanged, skipWrite }) => {
        if (!lifecycleChanged) skipWrite();
      });
    },

    get(id) {
      if (typeof id !== 'string' || !PROPOSAL_ID.test(id)) throw missing();
      const row = all().find((r) => r.id === id);
      if (!row) throw missing();
      return row;
    },

    add(body) {
      const requestId = validateText(body.requestId, 'requestId', 200);
      const title = validateText(body.title, 'title', 60);
      const targetApp = String(body.targetApp ?? '').trim();
      if (!VALID_TARGET_APPS.has(targetApp)) {
        throw badRequest('proposal_invalid', 'targetAppが不正です。');
      }
      if (!body.tool || typeof body.tool !== 'object') {
        throw badRequest('proposal_invalid', 'toolを指定してください。');
      }
      const tool = {
        name: validateText(body.tool.name, 'tool.name', 80),
        vendor: validateText(body.tool.vendor, 'tool.vendor', 80, { optional: true }),
        url: validateUrl(body.tool.url),
      };
      const pricingType = String(body.pricingType ?? '');
      if (!PRICING_TYPES.has(pricingType)) {
        throw badRequest('proposal_invalid', 'pricingTypeはfree・paid・freemium・usageのいずれかです。');
      }
      const cost = validateCost(pricingType, body.cost);
      const expectedOutcome = validateText(body.expectedOutcome, 'expectedOutcome', 600, { oneLine: false });
      const rationale = validateText(body.rationale, 'rationale', 1200, { oneLine: false });
      const evidence = validateText(body.evidence, 'evidence', 1200, { optional: true, oneLine: false });
      const effort = String(body.effort ?? 'small');
      if (!EFFORTS.has(effort)) {
        throw badRequest('proposal_invalid', 'effortはsmall・medium・largeのいずれかです。');
      }
      const source = {
        sessionId: validateText(body.source?.sessionId, 'source.sessionId', 200, { optional: true }),
        name: validateText(body.source?.name, 'source.name', 200, { optional: true }),
      };

      return mutate((rows) => {
        const byReq = rows.find((r) => r.requestId === requestId);
        if (byReq) return structuredClone(byReq);

        const atMs = now();
        const key = normalizedToolKey(targetApp, tool.name);

        const dup = rows.find((r) => ['open', 'deferred', 'adopted'].includes(r.status) && normalizedToolKey(r.targetApp, r.tool?.name) === key);
        if (dup) {
          throw new BridgeError(409, 'proposal_duplicate', '同じ対象アプリ・ツールの提案がすでに登録されています。', {
            details: { id: dup.id },
          });
        }

        const recentDismiss = rows.find(
          (r) => r.status === 'dismissed'
            && r.dismissedBy === 'owner'
            && r.dismissedAt
            && atMs - Date.parse(r.dismissedAt) < RECENTLY_DISMISSED_DAYS * DAY
            && normalizedToolKey(r.targetApp, r.tool?.name) === key,
        );
        if (recentDismiss) {
          throw new BridgeError(409, 'proposal_recently_dismissed', '同じツール提案は90日以内に社長が見送っています。', {
            details: { id: recentDismiss.id },
          });
        }

        const activeCount = rows.filter((r) => r.status === 'open' || r.status === 'deferred').length;
        if (activeCount >= MAX_OPEN_DEFERRED) {
          throw conflict('proposals_full', `未決のツール提案が上限（${MAX_OPEN_DEFERRED}件）に達しています。`);
        }

        const stamp = new Date(atMs).toISOString();
        const record = {
          id: `tpr_${randomBytes(8).toString('hex')}`,
          status: 'open',
          title,
          targetApp,
          tool,
          pricingType,
          cost,
          expectedOutcome,
          rationale,
          evidence,
          effort,
          purchase: {
            state: pricingType === 'free' ? 'not_required' : 'approval_required',
            approvedCost: null,
            approvedAt: null,
            approvedBy: null,
          },
          decision: null,
          deferUntil: null,
          pickup: null,
          result: null,
          source,
          requestId,
          createdAt: stamp,
          updatedAt: stamp,
          dismissedAt: null,
          dismissedBy: null,
          doneAt: null,
        };
        rows.push(record);
        return structuredClone(record);
      });
    },

    adopt(id, body = {}, actor) {
      if (typeof id !== 'string' || !PROPOSAL_ID.test(id)) throw missing();
      const note = validateText(body.note, 'note', 200, { optional: true });
      const isOwner = actor?.kind === 'owner';

      return mutate((rows) => {
        const row = rows.find((r) => r.id === id);
        if (!row) throw missing();
        if (!['open', 'deferred'].includes(row.status)) {
          throw conflict('proposal_closed', 'このツール提案はすでに確定済みです。');
        }
        const stamp = new Date(now()).toISOString();
        const isFree = row.pricingType === 'free';

        if (isFree) {
          row.status = 'adopted';
          row.deferUntil = null;
          row.purchase = { state: 'not_required', approvedCost: null, approvedAt: null, approvedBy: null };
          row.decision = {
            by: isOwner ? 'owner' : 'relay',
            actorName: isOwner ? (actor.deviceName ?? 'owner') : (actor?.name ?? 'agent'),
            at: stamp,
            note,
          };
          row.updatedAt = stamp;
          return structuredClone(row);
        }

        // Non-free deterministic paid boundary (SPEC §3.2.3)
        if (!isOwner) {
          throw new BridgeError(403, 'owner_device_required', '有料・従量ツールの採用は社長の端末からのみ行えます。');
        }
        if (typeof body.purchaseApproved !== 'boolean') {
          throw new BridgeError(428, 'purchase_decision_required', '有料ツールの購入承認有無（purchaseApproved）を指定してください。');
        }
        if (body.purchaseApproved === true) {
          if (!row.cost) {
            throw new BridgeError(422, 'cost_required_for_approval', '金額が未確定の提案は購入承認できません。');
          }
          if (!costMatches(body.approvedCost, row.cost)) {
            throw new BridgeError(409, 'proposal_cost_mismatch', '表示金額と保存金額が一致しません。内容を確認してください。', {
              details: { cost: row.cost },
            });
          }
          row.purchase = {
            state: 'approved',
            approvedCost: { amount: row.cost.amount, currency: row.cost.currency, period: row.cost.period },
            approvedAt: stamp,
            approvedBy: { deviceId: actor.deviceId ?? null, deviceName: actor.deviceName ?? null },
          };
        } else {
          row.purchase = {
            state: 'not_approved',
            approvedCost: null,
            approvedAt: null,
            approvedBy: null,
          };
        }

        row.status = 'adopted';
        row.deferUntil = null;
        row.decision = {
          by: 'owner',
          actorName: actor.deviceName ?? 'owner',
          at: stamp,
          note,
        };
        row.updatedAt = stamp;
        return structuredClone(row);
      });
    },

    defer(id, body = {}, actor) {
      if (typeof id !== 'string' || !PROPOSAL_ID.test(id)) throw missing();
      const note = validateText(body.note, 'note', 200, { optional: true });
      const isOwner = actor?.kind === 'owner';

      return mutate((rows) => {
        const row = rows.find((r) => r.id === id);
        if (!row) throw missing();
        if (!['open', 'deferred'].includes(row.status)) {
          throw conflict('proposal_closed', 'このツール提案はすでに確定済みです。');
        }
        const atMs = now();
        const today = todayJst(atMs);
        let until;
        if (body.until !== undefined && body.until !== null && body.until !== '') {
          if (typeof body.until !== 'string' || !isValidIsoDate(body.until)) {
            throw badRequest('proposal_invalid', 'untilはYYYY-MM-DD形式で指定してください。');
          }
          const maxUntil = addDaysIso(today, MAX_DEFER_DAYS);
          if (body.until <= today || body.until > maxUntil) {
            throw badRequest('proposal_invalid', `untilは明日〜${MAX_DEFER_DAYS}日以内で指定してください。`);
          }
          until = body.until;
        } else {
          until = addDaysIso(today, DEFAULT_DEFER_DAYS);
        }

        const stamp = new Date(atMs).toISOString();
        row.status = 'deferred';
        row.deferUntil = until;
        row.decision = {
          by: isOwner ? 'owner' : 'relay',
          actorName: isOwner ? (actor.deviceName ?? 'owner') : (actor?.name ?? 'agent'),
          at: stamp,
          note,
        };
        row.updatedAt = stamp;
        return structuredClone(row);
      });
    },

    dismiss(id, body = {}, actor) {
      if (typeof id !== 'string' || !PROPOSAL_ID.test(id)) throw missing();
      const reason = validateText(body.reason, 'reason', 200, { optional: true });
      const isOwner = actor?.kind === 'owner';

      return mutate((rows) => {
        const row = rows.find((r) => r.id === id);
        if (!row) throw missing();
        if (!['open', 'deferred'].includes(row.status)) {
          throw conflict('proposal_closed', 'このツール提案はすでに確定済みです。');
        }
        const stamp = new Date(now()).toISOString();
        row.status = 'dismissed';
        row.deferUntil = null;
        row.dismissedAt = stamp;
        row.dismissedBy = isOwner ? 'owner' : 'relay';
        row.result = reason;
        row.decision = {
          by: isOwner ? 'owner' : 'relay',
          actorName: isOwner ? (actor.deviceName ?? 'owner') : (actor?.name ?? 'agent'),
          at: stamp,
          note: reason,
        };
        row.updatedAt = stamp;
        return structuredClone(row);
      });
    },

    pickup(id, planId) {
      if (typeof id !== 'string' || !PROPOSAL_ID.test(id)) throw missing();
      const plan = validateText(planId, 'plan', 200);
      return mutate((rows) => {
        const row = rows.find((r) => r.id === id);
        if (!row) throw missing();
        if (row.status !== 'adopted') throw conflict('proposal_closed', '採用済みの提案のみ引き取れます。');
        if (row.pickup?.plan === plan) return structuredClone(row);
        if (row.pickup) throw conflict('proposal_closed', 'この提案はすでに別の計画へ引き取られています。');
        const stamp = new Date(now()).toISOString();
        row.pickup = { plan, at: stamp };
        row.updatedAt = stamp;
        return structuredClone(row);
      });
    },

    done(id, result) {
      if (typeof id !== 'string' || !PROPOSAL_ID.test(id)) throw missing();
      const message = validateText(result, 'result', 200);
      return mutate((rows) => {
        const row = rows.find((r) => r.id === id);
        if (!row) throw missing();
        if (row.status !== 'adopted') throw conflict('proposal_closed', '採用済みの提案のみ完了にできます。');
        const stamp = new Date(now()).toISOString();
        row.status = 'done';
        row.result = message;
        row.doneAt = stamp;
        row.updatedAt = stamp;
        return structuredClone(row);
      });
    },
  };
}
