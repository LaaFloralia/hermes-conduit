// /v1/owner-routines — Custom daily routines synced with Alstroemeria (`hq/owner/habits.yaml`).

import { badRequest } from '../errors.mjs';
import { createOwnerRoutineService } from '../owner-routines.mjs';
import { parseObjectBody } from './state-file.mjs';

const ITEM_PATTERN = /^\/v1\/owner-routines\/([^/]+)$/;
const TAG_PATTERN = /^\/v1\/owner-routines\/tags\/([^/]+)$/;
const CHECK_PATTERN = /^\/v1\/owner-routines\/([^/]+)\/check\/([^/]+)$/;

function decodeParam(raw) {
  try { return decodeURIComponent(raw); } catch { throw badRequest('routine_invalid', 'invalid path parameter'); }
}

function tagParam(req) {
  const url = new URL(req.url ?? '/', 'http://127.0.0.1');
  return url.searchParams.get('tag');
}

export function ownerRoutineRoutes({ dir, now = () => Date.now(), habitsFile, checksFile, tagsFile, service = null } = {}) {
  const routines = service ?? createOwnerRoutineService({
    dir,
    now,
    ...(habitsFile ? { habitsFile } : {}),
    ...(checksFile ? { checksFile } : {}),
    ...(tagsFile ? { tagsFile } : {}),
  });
  return [
    {
      method: 'GET',
      path: '/v1/owner-routines',
      auth: true,
      scope: 'tasks:read',
      handler: ({ req }) => {
        const url = new URL(req.url ?? '/', 'http://127.0.0.1');
        return { status: 200, data: routines.list({ date: url.searchParams.get('date'), tag: url.searchParams.get('tag') }) };
      },
    },
    {
      method: 'POST',
      path: '/v1/owner-routines/tags',
      auth: true,
      scope: 'tasks:write',
      additionalScopes: ['tasks:read'],
      handler: ({ rawBody }) => ({
        status: 201,
        data: routines.createTag({ body: parseObjectBody(rawBody) }),
      }),
    },
    {
      method: 'PATCH',
      path: '/v1/owner-routines/tags/{tagId}',
      pattern: TAG_PATTERN,
      auth: true,
      scope: 'tasks:write',
      additionalScopes: ['tasks:read'],
      handler: ({ params, rawBody }) => ({
        status: 200,
        data: routines.updateTag({ tagId: decodeParam(params[0]), body: parseObjectBody(rawBody) }),
      }),
    },
    {
      method: 'DELETE',
      path: '/v1/owner-routines/tags/{tagId}',
      pattern: TAG_PATTERN,
      auth: true,
      scope: 'tasks:write',
      additionalScopes: ['tasks:read'],
      handler: ({ params }) => ({
        status: 200,
        data: routines.removeTag({ tagId: decodeParam(params[0]) }),
      }),
    },
    {
      method: 'POST',
      path: '/v1/owner-routines',
      auth: true,
      scope: 'tasks:write',
      additionalScopes: ['tasks:read'],
      handler: ({ req, rawBody }) => ({
        status: 201,
        data: routines.create({ body: parseObjectBody(rawBody), tag: tagParam(req) }),
      }),
    },
    {
      method: 'PUT',
      path: '/v1/owner-routines/order',
      auth: true,
      scope: 'tasks:write',
      additionalScopes: ['tasks:read'],
      handler: ({ req, rawBody }) => ({
        status: 200,
        data: routines.reorder({ body: parseObjectBody(rawBody), tag: tagParam(req) }),
      }),
    },
    {
      method: 'PUT',
      path: '/v1/owner-routines/{id}/check/{date}',
      pattern: CHECK_PATTERN,
      auth: true,
      scope: 'tasks:write',
      additionalScopes: ['tasks:read'],
      handler: ({ req, params, rawBody }) => ({
        status: 200,
        data: routines.check({
          id: decodeParam(params[0]),
          date: decodeParam(params[1]),
          body: parseObjectBody(rawBody),
          tag: tagParam(req),
        }),
      }),
    },
    {
      method: 'PATCH',
      path: '/v1/owner-routines/{id}',
      pattern: ITEM_PATTERN,
      auth: true,
      scope: 'tasks:write',
      additionalScopes: ['tasks:read'],
      handler: ({ req, params, rawBody }) => ({
        status: 200,
        data: routines.update({ id: decodeParam(params[0]), body: parseObjectBody(rawBody), tag: tagParam(req) }),
      }),
    },
    {
      method: 'DELETE',
      path: '/v1/owner-routines/{id}',
      pattern: ITEM_PATTERN,
      auth: true,
      scope: 'tasks:write',
      additionalScopes: ['tasks:read'],
      handler: ({ req, params }) => ({
        status: 200,
        data: routines.remove({ id: decodeParam(params[0]), tag: tagParam(req) }),
      }),
    },
  ];
}
