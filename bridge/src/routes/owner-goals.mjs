// /v1/owner-goals — Owner short/mid/long goals & monthly profit target synced
// with `hq/owner/plan.yaml` (strict `planSchema`) + Bridge sidecar.

import { badRequest } from '../errors.mjs';
import { createOwnerGoalService } from '../owner-goals.mjs';
import { parseObjectBody } from './state-file.mjs';

const GOAL_MILESTONES_PATTERN = /^\/v1\/owner-goals\/([^/]+)\/milestones$/;
const MILESTONE_ITEM_PATTERN = /^\/v1\/owner-goals\/milestones\/([^/]+)$/;
const PROFIT_TARGET_PATTERN = /^\/v1\/owner-goals\/profit-target\/([^/]+)$/;
const GOAL_ITEM_PATTERN = /^\/v1\/owner-goals\/([^/]+)$/;

function decodeParam(raw) {
  try {
    return decodeURIComponent(raw);
  } catch {
    throw badRequest('goal_invalid', '無効なIDです。');
  }
}

function ownerActor(device) {
  return { kind: 'owner', deviceId: device?.id ?? null, deviceName: device?.name ?? null };
}

function queryParam(req, name) {
  const url = new URL(req.url ?? '/', 'http://127.0.0.1');
  return url.searchParams.get(name);
}

export function ownerGoalRoutes({
  dir,
  now = () => Date.now(),
  planFile,
  habitsFile,
  skillsFile,
  getRealizedProfit = null,
  service = null,
} = {}) {
  const goals = service ?? createOwnerGoalService({
    dir,
    now,
    planFile,
    habitsFile,
    skillsFile,
    getRealizedProfit,
  });

  return [
    {
      method: 'GET',
      path: '/v1/owner-goals',
      auth: true,
      scope: 'tasks:read',
      handler: ({ req }) => ({
        status: 200,
        data: goals.list({
          horizon: queryParam(req, 'horizon') ?? 'all',
          status: queryParam(req, 'status') ?? 'all',
          month: queryParam(req, 'month'),
        }),
      }),
    },
    {
      method: 'POST',
      path: '/v1/owner-goals',
      auth: true,
      scope: 'tasks:write',
      additionalScopes: ['tasks:read'],
      idempotent: true,
      handler: ({ rawBody, device }) => ({
        status: 201,
        data: goals.create({ body: parseObjectBody(rawBody), actor: ownerActor(device) }),
      }),
    },
    {
      method: 'PUT',
      path: '/v1/owner-goals/profit-target/{month}',
      pattern: PROFIT_TARGET_PATTERN,
      auth: true,
      scope: 'tasks:write',
      additionalScopes: ['tasks:read'],
      handler: ({ params, rawBody, device }) => ({
        status: 200,
        data: goals.setProfitTarget({ month: decodeParam(params[0]), body: parseObjectBody(rawBody), actor: ownerActor(device) }),
      }),
    },
    {
      method: 'PATCH',
      path: '/v1/owner-goals/milestones/{milestoneId}',
      pattern: MILESTONE_ITEM_PATTERN,
      auth: true,
      scope: 'tasks:write',
      additionalScopes: ['tasks:read'],
      handler: ({ params, rawBody, device }) => ({
        status: 200,
        data: goals.updateMilestone({ milestoneId: decodeParam(params[0]), body: parseObjectBody(rawBody), actor: ownerActor(device) }),
      }),
    },
    {
      method: 'DELETE',
      path: '/v1/owner-goals/milestones/{milestoneId}',
      pattern: MILESTONE_ITEM_PATTERN,
      auth: true,
      scope: 'tasks:write',
      additionalScopes: ['tasks:read'],
      handler: ({ params, req, device }) => ({
        status: 200,
        data: goals.removeMilestone({
          milestoneId: decodeParam(params[0]),
          baseRevision: queryParam(req, 'baseRevision'),
          actor: ownerActor(device),
        }),
      }),
    },
    {
      method: 'POST',
      path: '/v1/owner-goals/{goalId}/milestones',
      pattern: GOAL_MILESTONES_PATTERN,
      auth: true,
      scope: 'tasks:write',
      additionalScopes: ['tasks:read'],
      idempotent: true,
      handler: ({ params, rawBody, device }) => ({
        status: 201,
        data: goals.addMilestone({ goalId: decodeParam(params[0]), body: parseObjectBody(rawBody), actor: ownerActor(device) }),
      }),
    },
    {
      method: 'PATCH',
      path: '/v1/owner-goals/{goalId}',
      pattern: GOAL_ITEM_PATTERN,
      auth: true,
      scope: 'tasks:write',
      additionalScopes: ['tasks:read'],
      handler: ({ params, rawBody, device }) => ({
        status: 200,
        data: goals.update({ goalId: decodeParam(params[0]), body: parseObjectBody(rawBody), actor: ownerActor(device) }),
      }),
    },
    {
      method: 'DELETE',
      path: '/v1/owner-goals/{goalId}',
      pattern: GOAL_ITEM_PATTERN,
      auth: true,
      scope: 'tasks:write',
      additionalScopes: ['tasks:read'],
      handler: ({ params, req, device }) => ({
        status: 200,
        data: goals.remove({
          goalId: decodeParam(params[0]),
          baseRevision: queryParam(req, 'baseRevision'),
          actor: ownerActor(device),
        }),
      }),
    },
  ];
}
