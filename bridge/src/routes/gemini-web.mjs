// REST endpoints for Gemini Web status and Async Delegations (Ultra2 routines &
// Work Session sub-tasks). Chat Projects (/v1/chat-projects) were retired on 2026-12-14.

import { badRequest } from '../errors.mjs';
import { parseObjectBody } from './state-file.mjs';

function decodeParam(raw, code = 'invalid_id') {
  try {
    const value = decodeURIComponent(raw);
    if (!value || value.includes('/') || value.includes('..')) {
      throw badRequest(code, 'invalid identifier');
    }
    return value;
  } catch (err) {
    if (err?.name === 'BridgeError') throw err;
    throw badRequest(code, 'malformed identifier');
  }
}

export function geminiWebRoutes(service) {
  return [
    {
      method: 'GET',
      path: '/v1/gemini-web/status',
      auth: true,
      scope: 'sessions:read',
      handler: () => ({ status: 200, data: service.status() }),
    },
    {
      method: 'GET',
      path: '/v1/gemini-web/delegations',
      auth: true,
      scope: 'sessions:read',
      handler: ({ url }) => {
        const rawLimit = Number(url?.searchParams?.get('limit') || 30);
        const limit = Number.isFinite(rawLimit) && rawLimit > 0 ? Math.min(100, Math.floor(rawLimit)) : 30;
        return { status: 200, data: service.listDelegations({ limit }) };
      },
    },
    {
      method: 'POST',
      path: '/v1/gemini-web/delegations',
      auth: true,
      scope: 'sessions:write',
      idempotent: true,
      handler: async ({ rawBody }) => ({
        status: 202,
        data: await service.createDelegation(parseObjectBody(rawBody)),
      }),
    },
    {
      method: 'GET',
      pattern: /^\/v1\/gemini-web\/delegations\/([^/]+)$/,
      auth: true,
      scope: 'sessions:read',
      handler: ({ params }) => ({
        status: 200,
        data: service.getDelegation(decodeParam(params[0], 'invalid_job_id')),
      }),
    },
    {
      method: 'POST',
      path: '/v1/gemini-web/owner-fallback',
      auth: true,
      scope: 'sessions:write',
      idempotent: true,
      handler: async ({ rawBody }) => ({
        status: 202,
        data: await service.createOwnerFallback(parseObjectBody(rawBody)),
      }),
    },
    {
      method: 'GET',
      pattern: /^\/v1\/gemini-web\/owner-fallback\/([^/]+)$/,
      auth: true,
      scope: 'sessions:read',
      handler: ({ params }) => ({
        status: 200,
        data: service.getOwnerFallback(decodeParam(params[0], 'invalid_job_id')),
      }),
    },
  ];
}
