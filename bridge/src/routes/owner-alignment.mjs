// /v1/owner-alignment — Monet sparring -> Brain persistence -> Hortensia Japanese display
// for Routine, Goal, chronological Plan (計画：時系列やること), Mind, Principle, and Experience.

import { badRequest } from '../errors.mjs';
import { createOwnerAlignmentService } from '../owner-alignment.mjs';
import { parseObjectBody } from './state-file.mjs';

const ITEM_PATTERN = /^\/v1\/owner-alignment\/items\/([^/]+)$/;

function decodeParam(raw) {
  try {
    return decodeURIComponent(raw);
  } catch {
    throw badRequest('alignment_invalid', '無効なIDです。');
  }
}

function queryParam(req, name) {
  const url = new URL(req.url ?? '/', 'http://127.0.0.1');
  return url.searchParams.get(name);
}

function ownerActor(device) {
  return { kind: 'owner', deviceId: device?.id ?? null, deviceName: device?.name ?? null };
}

export function ownerAlignmentRoutes({
  dir,
  brainRoot,
  alignmentFile,
  habitsFile,
  planFile,
  now = () => Date.now(),
  service = null,
} = {}) {
  const alignment = service ?? createOwnerAlignmentService({
    dir,
    brainRoot,
    alignmentFile,
    habitsFile,
    planFile,
    now,
  });

  return [
    {
      method: 'GET',
      path: '/v1/owner-alignment',
      auth: true,
      scope: 'tasks:read',
      handler: ({ req }) => ({
        status: 200,
        data: alignment.list({
          category: queryParam(req, 'category') ?? 'all',
          status: queryParam(req, 'status') ?? 'all',
        }),
      }),
    },
    {
      method: 'POST',
      path: '/v1/owner-alignment/items',
      auth: true,
      scope: 'tasks:write',
      additionalScopes: ['tasks:read'],
      idempotent: true,
      handler: ({ rawBody, device }) => ({
        status: 201,
        data: alignment.create({
          body: parseObjectBody(rawBody),
          actor: ownerActor(device),
        }),
      }),
    },
    {
      method: 'PATCH',
      path: '/v1/owner-alignment/items/{itemId}',
      pattern: ITEM_PATTERN,
      auth: true,
      scope: 'tasks:write',
      additionalScopes: ['tasks:read'],
      handler: ({ params, rawBody, device }) => ({
        status: 200,
        data: alignment.update({
          itemId: decodeParam(params[0]),
          body: parseObjectBody(rawBody),
          actor: ownerActor(device),
        }),
      }),
    },
    {
      method: 'DELETE',
      path: '/v1/owner-alignment/items/{itemId}',
      pattern: ITEM_PATTERN,
      auth: true,
      scope: 'tasks:write',
      additionalScopes: ['tasks:read'],
      handler: ({ params, req }) => ({
        status: 200,
        data: alignment.remove({
          itemId: decodeParam(params[0]),
          baseRevision: queryParam(req, 'baseRevision'),
        }),
      }),
    },
    {
      method: 'POST',
      path: '/v1/owner-alignment/sync',
      auth: true,
      scope: 'tasks:write',
      additionalScopes: ['tasks:read'],
      handler: () => ({
        status: 200,
        data: alignment.syncBrain(),
      }),
    },
  ];
}
