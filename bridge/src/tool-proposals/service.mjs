import { BridgeError, badRequest } from '../errors.mjs';
import { assertOwnerSurface } from '../owner-surface.mjs';
import { assertNoOwnerCliOr1PasswordDump } from '../decisions/service.mjs';
import { targetAppLabel, VALID_TARGET_APPS } from '../business/brand.mjs';

const LIST_STATUSES = new Set(['active', 'open', 'deferred', 'adopted', 'done', 'all']);

function decorate(row) {
  const { requestId: _hidden, ...rest } = row;
  return {
    ...rest,
    requiresOwnerPurchaseApproval: row.pricingType !== 'free',
    targetAppLabel: targetAppLabel(row.targetApp),
  };
}

export function createToolProposalService({ store }) {
  return {
    sweep: () => store.sweep(),

    add(body, { author = 'agent' } = {}) {
      if (author === 'agent') {
        assertOwnerSurface(body?.title, 'title');
        assertOwnerSurface(body?.expectedOutcome, 'expectedOutcome');
        assertOwnerSurface(body?.rationale, 'rationale');
        if (body?.evidence) assertOwnerSurface(body.evidence, 'evidence');
        assertNoOwnerCliOr1PasswordDump({
          title: body?.title ?? '',
          summary: `${body?.expectedOutcome ?? ''}\n${body?.rationale ?? ''}\n${body?.evidence ?? ''}`,
          impact: '',
          options: [],
        });
      }
      return decorate(store.add(body));
    },

    list({ status = 'active', targetApp = null } = {}) {
      const st = status || 'active';
      if (!LIST_STATUSES.has(st)) {
        throw badRequest('proposal_invalid', 'statusはactive・open・deferred・adopted・done・allのいずれかです。');
      }
      if (targetApp && !VALID_TARGET_APPS.has(targetApp)) {
        throw badRequest('proposal_invalid', 'targetAppが不正です。');
      }

      const rows = store.all();
      const counts = { open: 0, deferred: 0, adopted: 0, done: 0 };
      for (const r of rows) {
        if (targetApp && r.targetApp !== targetApp) continue;
        if (Object.hasOwn(counts, r.status)) counts[r.status] += 1;
      }

      const filtered = rows
        .filter((r) => {
          if (targetApp && r.targetApp !== targetApp) return false;
          if (st === 'all') return true;
          if (st === 'active') return r.status === 'open' || r.status === 'deferred' || r.status === 'adopted';
          return r.status === st;
        })
        .sort((a, b) => Date.parse(b.createdAt) - Date.parse(a.createdAt))
        .map(decorate);

      return { items: filtered, counts, nextCursor: null };
    },

    get(id) {
      return { proposal: decorate(store.get(id)) };
    },

    adopt(id, body, actor) {
      return { proposal: decorate(store.adopt(id, body, actor)) };
    },

    defer(id, body, actor) {
      return { proposal: decorate(store.defer(id, body, actor)) };
    },

    dismiss(id, body, actor) {
      return { proposal: decorate(store.dismiss(id, body, actor)) };
    },

    pickup(id, plan) {
      return { proposal: decorate(store.pickup(id, plan)) };
    },

    done(id, result) {
      return { proposal: decorate(store.done(id, result)) };
    },

    purchaseCheck(id, { amount, currency, period }) {
      const row = store.get(id);
      const amt = Number(amount);
      const cur = String(currency ?? '').toUpperCase();
      const per = String(period ?? '');
      if (!Number.isFinite(amt) || amt <= 0) {
        throw badRequest('proposal_invalid', 'amountは正の数で指定してください。');
      }
      if (row.pricingType === 'free') {
        return { allowed: true, reason: 'free_tool', proposalId: row.id };
      }
      if (row.purchase?.state !== 'approved' || !row.purchase?.approvedCost) {
        return {
          allowed: false,
          reason: 'purchase_not_approved',
          proposalId: row.id,
          purchaseState: row.purchase?.state ?? 'approval_required',
        };
      }
      const approved = row.purchase.approvedCost;
      if (approved.currency !== cur || approved.period !== per) {
        return {
          allowed: false,
          reason: 'currency_or_period_mismatch',
          proposalId: row.id,
          approvedCost: approved,
        };
      }
      if (amt > approved.amount) {
        return {
          allowed: false,
          reason: 'amount_exceeds_approved',
          proposalId: row.id,
          approvedCost: approved,
          requestedAmount: amt,
        };
      }
      return {
        allowed: true,
        reason: 'within_approved_cost',
        proposalId: row.id,
        approvedCost: approved,
        approvedAt: row.purchase.approvedAt,
        approvedBy: row.purchase.approvedBy,
      };
    },
  };
}
