// /v1/payments — Recurring payments & subscriptions (Today › 支払い, fup_b7accf1be938).

import { badRequest } from '../errors.mjs';
import { createPaymentService } from '../payments.mjs';
import { parseObjectBody } from './state-file.mjs';

const ITEM_PATTERN = /^\/v1\/payments\/([^/]+)$/;

function decodeId(raw) {
  try { return decodeURIComponent(raw); } catch { throw badRequest('payment_invalid', 'invalid payment id'); }
}

export function paymentRoutes({ dir, now = () => Date.now(), service = null, readLedgerContracts = null } = {}) {
  const payments = service ?? createPaymentService({ dir, now, readLedgerContracts });
  return [
    {
      method: 'GET',
      path: '/v1/payments',
      auth: true,
      scope: 'tasks:read',
      handler: async ({ req }) => {
        const url = new URL(req.url ?? '/', 'http://127.0.0.1');
        const month = url.searchParams.get('month');
        return { status: 200, data: await payments.list({ month }) };
      },
    },
    {
      method: 'POST',
      path: '/v1/payments',
      auth: true,
      scope: 'tasks:write',
      additionalScopes: ['tasks:read'],
      handler: async ({ rawBody }) => ({
        status: 201,
        data: await payments.create({ body: parseObjectBody(rawBody) }),
      }),
    },
    {
      method: 'PATCH',
      path: '/v1/payments/{id}',
      pattern: ITEM_PATTERN,
      auth: true,
      scope: 'tasks:write',
      additionalScopes: ['tasks:read'],
      handler: async ({ params, rawBody }) => ({
        status: 200,
        data: await payments.update({ id: decodeId(params[0]), body: parseObjectBody(rawBody) }),
      }),
    },
    {
      method: 'DELETE',
      path: '/v1/payments/{id}',
      pattern: ITEM_PATTERN,
      auth: true,
      scope: 'tasks:write',
      additionalScopes: ['tasks:read'],
      handler: ({ params }) => ({
        status: 200,
        data: payments.remove({ id: decodeId(params[0]) }),
      }),
    },
  ];
}
