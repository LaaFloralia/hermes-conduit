// Autonomous workstream action gate (SPEC §3.3.6).
// Safe internal actions return 200 `allowed`. Gated external/money/contract/delete/trade
// actions call `decisions.add(...)` in-process and return 202 `awaiting_decision`.
// Bridge contains NO executor (I-06).

import { createHash, randomBytes } from 'node:crypto';
import { badRequest, BridgeError, conflict } from '../errors.mjs';
import { assertOwnerSurface } from '../owner-surface.mjs';
import { assertNoOwnerCliOr1PasswordDump } from '../decisions/service.mjs';

const DAY = 86_400_000;
const APPROVAL_TTL_MS = 7 * DAY;

export const SAFE_ACTION_TYPES = new Set([
  'internal_research',
  'internal_draft',
  'internal_analysis',
  'internal_asset_generation',
]);

export const GATED_ACTION_MAP = Object.freeze({
  external_publish: Object.freeze({
    label: '社外公開',
    impactPrefix: '【必ず社長：社外公開】',
    impactNote: '社外へコンテンツを公開します。公開後の取り消しは完全に行えない場合があります。',
  }),
  external_send: Object.freeze({
    label: '社外送信',
    impactPrefix: '【必ず社長：社外送信】',
    impactNote: '社外の相手先へメッセージまたはメールを送信します。',
  }),
  sns_post: Object.freeze({
    label: 'SNS投稿',
    impactPrefix: '【必ず社長：SNS投稿の公開】',
    impactNote: '公式SNSアカウントへ投稿を公開します。',
  }),
  billing_purchase: Object.freeze({
    label: '購入・課金',
    impactPrefix: '【必ず社長：購入・課金】',
    impactNote: '事業口座からの支払い・課金が発生します。',
  }),
  contract: Object.freeze({
    label: '契約',
    impactPrefix: '【必ず社長：契約】',
    impactNote: '法的な契約の締結・更新を行います。',
  }),
  irreversible_delete: Object.freeze({
    label: '不可逆な削除',
    impactPrefix: '【必ず社長：不可逆な削除】',
    impactNote: '復元できないデータまたはアカウントの削除を行います。',
  }),
  trade_execution: Object.freeze({
    label: '実口座の売買',
    impactPrefix: '【必ず社長：実口座の売買】',
    impactNote: '実口座での売買・注文操作に関わります。',
  }),
});

export const ACTION_ID = /^bac_[0-9a-f]{16}$/;
const CURRENCIES = new Set(['JPY', 'USD']);
const PERIODS = new Set(['once', 'month', 'year', 'usage']);

function truncateChars(str, max) {
  const chars = [...String(str ?? '')];
  return chars.length <= max ? chars.join('') : `${chars.slice(0, Math.max(0, max - 1)).join('')}…`;
}

function validateText(value, field, max, { oneLine = true } = {}) {
  const invalid = oneLine ? /[\p{Cc}\p{Zl}\p{Zp}]/u : /[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f]/u;
  if (typeof value !== 'string' || invalid.test(value) || !value.trim() || [...value.trim()].length > max) {
    throw badRequest('business_invalid', `${field}は${max}文字以内${oneLine ? 'の1行' : ''}で入力してください。`);
  }
  return value.trim();
}

function validateCost(actionType, cost) {
  const needsCost = actionType === 'billing_purchase' || actionType === 'contract';
  if (cost === undefined || cost === null) {
    if (needsCost) throw badRequest('business_invalid', `${actionType}には金額（cost）の指定が必須です。`);
    return null;
  }
  if (typeof cost !== 'object' || Array.isArray(cost)) {
    throw badRequest('business_invalid', 'costはオブジェクトで指定してください。');
  }
  const amount = Number(cost.amount);
  if (!Number.isFinite(amount) || amount <= 0 || amount > 1e9) {
    throw badRequest('business_invalid', 'cost.amountは0より大きく10億以下の数値で指定してください。');
  }
  const currency = String(cost.currency ?? '').toUpperCase();
  if (!CURRENCIES.has(currency)) throw badRequest('business_invalid', 'cost.currencyはJPYまたはUSDを指定してください。');
  const period = String(cost.period ?? '');
  if (!PERIODS.has(period)) throw badRequest('business_invalid', 'cost.periodはonce・month・year・usageのいずれかです。');
  return { amount, currency, period };
}

function requestFingerprint(workstreamId, actionType, summary, target) {
  return createHash('sha256')
    .update(JSON.stringify({ workstreamId, actionType, summary, target: target ?? null }))
    .digest('hex');
}

export function resolveActionFromDecision(action, decisionRecord, nowMs) {
  if (!action || action.status === 'allowed' || action.status === 'executed' || action.status === 'failed' || action.status === 'cancelled') {
    return action;
  }
  if (action.status === 'approved') {
    if (action.resolvedAt && nowMs - Date.parse(action.resolvedAt) >= APPROVAL_TTL_MS) {
      return { ...action, status: 'expired' };
    }
    return action;
  }
  if (action.status !== 'awaiting_decision' || !decisionRecord) return action;

  if (decisionRecord.status === 'open') return action;
  const resolvedAt = decisionRecord.answer?.answeredAt ?? decisionRecord.withdrawnAt ?? new Date(nowMs).toISOString();
  if (decisionRecord.status === 'answered') {
    if (decisionRecord.answer?.optionIndex === 0) {
      const next = { ...action, status: 'approved', resolvedAt, conditions: null };
      if (nowMs - Date.parse(resolvedAt) >= APPROVAL_TTL_MS) next.status = 'expired';
      return next;
    }
    if (decisionRecord.answer?.optionIndex === 1) {
      return { ...action, status: 'declined', resolvedAt, conditions: null };
    }
    return {
      ...action,
      status: 'declined',
      resolvedAt,
      conditions: decisionRecord.answer?.note ?? decisionRecord.answer?.otherText ?? decisionRecord.answer?.detail ?? '自由記述の条件あり（再申請が必要）',
    };
  }
  if (decisionRecord.status === 'withdrawn') {
    return { ...action, status: 'declined', resolvedAt, conditions: null };
  }
  return action;
}

export function createActionGate({ actionsFile, decisions, getWorkstreamAndCompliance, getAwaitingCap, now = () => Date.now() }) {
  function previewNext(row, nowMs) {
    if (!row?.decisionId || !decisions) return row;
    let dec = null;
    try {
      dec = decisions.get(row.decisionId);
    } catch {
      dec = null;
    }
    return resolveActionFromDecision(row, dec, nowMs);
  }

  function syncRecord(row, nowMs) {
    const next = previewNext(row, nowMs);
    if (next !== row) {
      Object.assign(row, next);
      return { row, changed: true };
    }
    return { row, changed: false };
  }

  return {
    sweep() {
      const nowMs = now();
      const view = actionsFile.readView();
      if (Array.isArray(view?.actions) && !view.actions.some((row) => previewNext(row, nowMs) !== row)) {
        return;
      }
      actionsFile.mutate((doc, ctx) => {
        let dirty = false;
        if (!Array.isArray(doc.actions)) {
          doc.actions = [];
          dirty = true;
        }
        for (const row of doc.actions) {
          if (syncRecord(row, nowMs).changed) dirty = true;
        }
        if (!dirty) ctx.skipWrite();
      });
    },

    listAwaiting() {
      const nowMs = now();
      const doc = actionsFile.read();
      const rows = Array.isArray(doc.actions) ? doc.actions : [];
      const out = [];
      for (const raw of rows) {
        const { row: synced } = syncRecord({ ...raw }, nowMs);
        if (synced.status === 'awaiting_decision' && synced.decisionId) {
          out.push({
            actionId: synced.id,
            decisionId: synced.decisionId,
            workstreamId: synced.workstreamId,
            actionType: synced.actionType,
            title: synced.title,
            createdAt: synced.createdAt,
          });
        }
      }
      return out;
    },

    listForWorkstream(workstreamId) {
      const nowMs = now();
      const doc = actionsFile.read();
      const rows = Array.isArray(doc.actions) ? doc.actions : [];
      return rows
        .filter((r) => r.workstreamId === workstreamId)
        .map((r) => syncRecord({ ...r }, nowMs).row)
        .sort((a, b) => Date.parse(b.createdAt) - Date.parse(a.createdAt));
    },

    get(actionId) {
      if (typeof actionId !== 'string' || !ACTION_ID.test(actionId)) {
        throw new BridgeError(404, 'action_not_found', 'アクション要求が見つかりません。');
      }
      const nowMs = now();
      const view = actionsFile.readView();
      const viewRow = Array.isArray(view?.actions) ? view.actions.find((r) => r.id === actionId) : null;
      if (!viewRow) throw new BridgeError(404, 'action_not_found', 'アクション要求が見つかりません。');
      if (previewNext(viewRow, nowMs) === viewRow) return structuredClone(viewRow);
      return actionsFile.mutate((doc, ctx) => {
        const rows = Array.isArray(doc.actions) ? doc.actions : [];
        const row = rows.find((r) => r.id === actionId);
        if (!row) throw new BridgeError(404, 'action_not_found', 'アクション要求が見つかりません。');
        const { changed } = syncRecord(row, nowMs);
        if (!changed) ctx.skipWrite();
        return structuredClone(row);
      });
    },

    request({ workstreamId, body, actor }) {
      const actionType = String(body?.actionType ?? '');
      const isSafe = SAFE_ACTION_TYPES.has(actionType);
      const gatedSpec = Object.hasOwn(GATED_ACTION_MAP, actionType) ? GATED_ACTION_MAP[actionType] : null;
      if (!isSafe && !gatedSpec) {
        throw badRequest('action_type_invalid', `未知のactionTypeです: ${actionType}`);
      }

      const title = validateText(body.title, 'title', 40);
      const summary = validateText(body.summary, 'summary', 400, { oneLine: false });
      const cost = validateCost(actionType, body.cost);
      const complianceEnabling = body.complianceEnabling === true;
      const requestId = typeof body.requestId === 'string' && body.requestId.trim()
        ? validateText(body.requestId, 'requestId', 200)
        : `req_${randomBytes(8).toString('hex')}`;
      const target = body.target && typeof body.target === 'object' && !Array.isArray(body.target)
        ? {
          kind: typeof body.target.kind === 'string' ? body.target.kind.trim().slice(0, 40) : 'other',
          label: typeof body.target.label === 'string' ? body.target.label.trim().slice(0, 120) : '',
        }
        : null;

      assertOwnerSurface(title, 'title');
      assertOwnerSurface(summary, 'summary');
      assertNoOwnerCliOr1PasswordDump({ title, summary, impact: '', options: [] });

      const { workstream, compliance } = getWorkstreamAndCompliance(workstreamId);

      // Safe internal actions execute without Decision Board interruption
      if (isSafe) {
        const nowMs = now();
        const stamp = new Date(nowMs).toISOString();
        const action = actionsFile.mutate((doc) => {
          if (!Array.isArray(doc.actions)) doc.actions = [];
          const byReq = doc.actions.find((r) => r.requestId === requestId);
          if (byReq) return structuredClone(byReq);
          const created = {
            id: `bac_${randomBytes(8).toString('hex')}`,
            workstreamId: workstream.id,
            actionType,
            title,
            summary,
            target,
            cost,
            complianceEnabling: false,
            status: 'allowed',
            decisionId: null,
            requestId,
            fingerprint: requestFingerprint(workstream.id, actionType, summary, target),
            actor: actor ?? null,
            createdAt: stamp,
            resolvedAt: stamp,
            conditions: null,
            completion: null,
          };
          doc.actions.push(created);
          return structuredClone(created);
        });
        return { status: 200, action };
      }

      // Gated action flow (SPEC §3.3.6)
      if (actionType !== 'trade_execution' && compliance.liveLaunchBlocked && !complianceEnabling) {
        throw new BridgeError(409, 'live_launch_blocked', 'コンプライアンス要件が未完了のため外部実行の承認申請はできません。', {
          details: { blocking: compliance.blocking },
        });
      }

      if (!decisions || typeof decisions.add !== 'function') {
        throw new BridgeError(503, 'business_unavailable', '判断ボードが利用できないため承認申請を作成できません。', { retryable: true });
      }

      const nowMs = now();
      const fp = requestFingerprint(workstream.id, actionType, summary, target);
      const cap = typeof getAwaitingCap === 'function' ? getAwaitingCap() : 10;

      const action = actionsFile.mutate((doc) => {
        if (!Array.isArray(doc.actions)) doc.actions = [];
        for (const row of doc.actions) syncRecord(row, nowMs);

        const byReq = doc.actions.find((r) => r.requestId === requestId);
        if (byReq) return structuredClone(byReq);

        const openDup = doc.actions.find((r) => r.status === 'awaiting_decision' && r.fingerprint === fp);
        if (openDup) return structuredClone(openDup);

        const awaitingCount = doc.actions.filter((r) => r.status === 'awaiting_decision').length;
        if (awaitingCount >= cap) {
          throw new BridgeError(429, 'business_decisions_full', `事業アクションの承認待ち件数が上限（${cap}件）に達しています。`);
        }

        const actionId = `bac_${randomBytes(8).toString('hex')}`;
        const decisionTitle = truncateChars(`${workstream.name}｜${gatedSpec.label}の承認`, 60);
        const prefix = complianceEnabling ? '【コンプライアンス対応】' : '';
        const costLine = cost ? `金額: ${cost.currency} ${cost.amount.toLocaleString('en-US')}（${cost.period}）` : null;
        const targetLine = target ? `対象: ${target.kind}${target.label ? ` (${target.label})` : ''}` : null;
        const compLine = compliance.liveLaunchBlocked
          ? `コンプライアンス状態: 未完了（残: ${compliance.blocking.join(', ')}）`
          : 'コンプライアンス状態: 完了済み';
        const fullSummary = truncateChars(
          [`${prefix}${summary}`, targetLine, costLine, `事業: ${workstream.name}`, compLine].filter(Boolean).join('\n'),
          600,
        );

        const added = decisions.add(
          {
            requestId: `biz:${actionId}`,
            title: decisionTitle,
            summary: fullSummary,
            options: [
              { label: '承認する', detail: '記載の内容と金額の範囲で実行する' },
              { label: '見送る', detail: '実行しない' },
            ],
            allowOther: true,
            impact: `${gatedSpec.impactPrefix}${gatedSpec.impactNote}`,
            source: {
              paseoAgentId: actor?.sessionId ?? null,
              name: actor?.name ?? null,
            },
          },
          [],
          { author: 'agent' },
        );
        const decisionId = added?.decision?.id ?? added?.id ?? null;

        const stamp = new Date(nowMs).toISOString();
        const created = {
          id: actionId,
          workstreamId: workstream.id,
          actionType,
          title,
          summary,
          target,
          cost,
          complianceEnabling,
          status: 'awaiting_decision',
          decisionId,
          requestId,
          fingerprint: fp,
          actor: actor ?? null,
          createdAt: stamp,
          resolvedAt: null,
          conditions: null,
          completion: null,
        };
        doc.actions.push(created);
        return structuredClone(created);
      });

      return { status: 202, action };
    },

    complete({ actionId, body }) {
      if (typeof actionId !== 'string' || !ACTION_ID.test(actionId)) {
        throw new BridgeError(404, 'action_not_found', 'アクション要求が見つかりません。');
      }
      const result = String(body?.result ?? '');
      if (!['executed', 'failed', 'cancelled'].includes(result)) {
        throw badRequest('business_invalid', 'resultはexecuted・failed・cancelledのいずれかです。');
      }
      const evidence = body?.evidence === undefined || body?.evidence === null || String(body.evidence).trim() === ''
        ? null
        : validateText(body.evidence, 'evidence', 300, { oneLine: false });

      const nowMs = now();
      return actionsFile.mutate((doc) => {
        const rows = Array.isArray(doc.actions) ? doc.actions : [];
        const row = rows.find((r) => r.id === actionId);
        if (!row) throw new BridgeError(404, 'action_not_found', 'アクション要求が見つかりません。');
        syncRecord(row, nowMs);
        if (row.completion) return structuredClone(row);
        if (row.status !== 'approved' && row.status !== 'allowed') {
          throw conflict('action_closed', `現在の状態（${row.status}）では完了報告できません。`);
        }
        const stamp = new Date(nowMs).toISOString();
        row.status = result;
        row.completion = { result, evidence, at: stamp };
        return structuredClone(row);
      });
    },
  };
}
