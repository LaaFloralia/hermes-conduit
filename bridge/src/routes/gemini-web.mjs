// REST endpoints for Gemini Web Chat Projects (Ultra1 interactive) and Async
// Delegations (Ultra2 routines & Work Session sub-tasks).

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
      path: '/v1/chat-projects',
      auth: true,
      scope: 'sessions:read',
      handler: () => ({ status: 200, data: service.listProjects() }),
    },
    {
      method: 'POST',
      path: '/v1/chat-projects',
      auth: true,
      scope: 'sessions:write',
      idempotent: true,
      handler: ({ rawBody }) => ({
        status: 201,
        data: service.createProject(parseObjectBody(rawBody)),
      }),
    },
    {
      method: 'GET',
      pattern: /^\/v1\/chat-projects\/([^/]+)$/,
      auth: true,
      scope: 'sessions:read',
      handler: ({ params }) => ({
        status: 200,
        data: service.getProject(decodeParam(params[0])),
      }),
    },
    {
      method: 'PATCH',
      pattern: /^\/v1\/chat-projects\/([^/]+)$/,
      auth: true,
      scope: 'sessions:write',
      idempotent: true,
      handler: ({ params, rawBody }) => ({
        status: 200,
        data: service.updateProject(decodeParam(params[0]), parseObjectBody(rawBody)),
      }),
    },
    {
      method: 'DELETE',
      pattern: /^\/v1\/chat-projects\/([^/]+)$/,
      auth: true,
      scope: 'sessions:write',
      idempotent: true,
      handler: ({ params }) => ({
        status: 200,
        data: service.deleteProject(decodeParam(params[0])),
      }),
    },
    {
      method: 'POST',
      pattern: /^\/v1\/chat-projects\/([^/]+)\/messages$/,
      auth: true,
      scope: 'sessions:write',
      idempotent: true,
      handler: async ({ params, rawBody }) => ({
        status: 202,
        data: await service.sendMessage(decodeParam(params[0]), parseObjectBody(rawBody)),
      }),
    },
    {
      method: 'POST',
      pattern: /^\/v1\/chat-projects\/([^/]+)\/reset-thread$/,
      auth: true,
      scope: 'sessions:write',
      idempotent: true,
      handler: ({ params, rawBody }) => {
        const body = parseObjectBody(rawBody);
        return {
          status: 200,
          data: service.resetThread(decodeParam(params[0]), { clearMessages: Boolean(body.clearMessages) }),
        };
      },
    },
    {
      method: 'POST',
      pattern: /^\/v1\/chat-projects\/([^/]+)\/dismiss-pending$/,
      auth: true,
      scope: 'sessions:write',
      idempotent: true,
      handler: ({ params }) => ({
        status: 200,
        data: service.dismissPending(decodeParam(params[0])),
      }),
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
  ];
}
