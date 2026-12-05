// /v1/business/* — Business & Revenue Integrated Hub API (SPEC §3.3.2).

import { badRequest } from '../errors.mjs';
import { parseObjectBody } from './state-file.mjs';

const WS_ITEM = /^\/v1\/business\/workstreams\/(bws_[0-9a-f]{12})$/;
const WS_GO_LIVE = /^\/v1\/business\/workstreams\/(bws_[0-9a-f]{12})\/go-live$/;
const WS_REQ_ACTION = /^\/v1\/business\/workstreams\/(bws_[0-9a-f]{12})\/request-action$/;
const WS_GATE_CLEAR = /^\/v1\/business\/workstreams\/(bws_[0-9a-f]{12})\/compliance\/([a-z0-9_]+)\/clear$/;
const WS_GATE_PUT = /^\/v1\/business\/workstreams\/(bws_[0-9a-f]{12})\/compliance\/([a-z0-9_]+)$/;
const ACTION_ITEM = /^\/v1\/business\/actions\/(bac_[0-9a-f]{16})$/;
const ACTION_COMPLETE = /^\/v1\/business\/actions\/(bac_[0-9a-f]{16})\/complete$/;
const LEDGER_ITEM = /^\/v1\/business\/ledger\/(ble_[0-9a-f]{16})$/;
const LEDGER_CONFIRM = /^\/v1\/business\/ledger\/(ble_[0-9a-f]{16})\/confirm$/;
const LEDGER_VOID = /^\/v1\/business\/ledger\/(ble_[0-9a-f]{16})\/void$/;
const ALLOC_MONTH = /^\/v1\/business\/runtime-allocation\/(\d{4}-(?:0[1-9]|1[0-2]))$/;

function ownerActor(device) {
  return { kind: 'owner', deviceId: device?.id ?? null, deviceName: device?.name ?? null };
}

function query(req, name) {
  const url = new URL(req.url ?? '/', 'http://127.0.0.1');
  return url.searchParams.get(name);
}

export function createBusinessRoutes({ service }) {
  return [
    {
      method: 'GET',
      path: '/v1/business/overview',
      auth: true,
      scope: 'business:read',
      handler: async ({ req }) => ({
        status: 200,
        data: await service.overview({ month: query(req, 'month') }),
      }),
    },
    {
      method: 'GET',
      path: '/v1/business/workstreams',
      auth: true,
      scope: 'business:read',
      handler: async ({ req }) => ({
        status: 200,
        data: await service.listWorkstreams({
          stage: query(req, 'stage') || null,
          vertical: query(req, 'vertical') || null,
          month: query(req, 'month') || null,
        }),
      }),
    },
    {
      method: 'POST',
      path: '/v1/business/workstreams',
      auth: true,
      scope: 'business:write',
      idempotent: true,
      handler: async ({ rawBody }) => ({
        status: 201,
        data: await service.createWorkstream({ body: parseObjectBody(rawBody) }),
      }),
    },
    {
      method: 'POST',
      path: '/v1/business/workstreams/{id}/compliance/{gateId}/clear',
      pattern: WS_GATE_CLEAR,
      auth: true,
      scope: 'business:approve',
      idempotent: true,
      handler: async ({ params, rawBody, device }) => ({
        status: 200,
        data: await service.clearComplianceGate({
          id: params[0],
          gateId: params[1],
          body: parseObjectBody(rawBody),
          actor: ownerActor(device),
        }),
      }),
    },
    {
      method: 'PUT',
      path: '/v1/business/workstreams/{id}/compliance/{gateId}',
      pattern: WS_GATE_PUT,
      auth: true,
      scope: 'business:write',
      handler: async ({ params, rawBody, device }) => ({
        status: 200,
        data: await service.updateComplianceGate({
          id: params[0],
          gateId: params[1],
          body: parseObjectBody(rawBody),
          actor: ownerActor(device),
        }),
      }),
    },
    {
      method: 'POST',
      path: '/v1/business/workstreams/{id}/go-live',
      pattern: WS_GO_LIVE,
      auth: true,
      scope: 'business:approve',
      idempotent: true,
      handler: async ({ params, device }) => ({
        status: 200,
        data: await service.goLive({ id: params[0], actor: ownerActor(device) }),
      }),
    },
    {
      method: 'POST',
      path: '/v1/business/workstreams/{id}/request-action',
      pattern: WS_REQ_ACTION,
      auth: true,
      scope: 'business:write',
      idempotent: true,
      handler: ({ params, rawBody, device }) => {
        const res = service.requestAction({
          workstreamId: params[0],
          body: parseObjectBody(rawBody),
          actor: ownerActor(device),
        });
        return { status: res.status, data: { action: res.action } };
      },
    },
    {
      method: 'GET',
      path: '/v1/business/workstreams/{id}',
      pattern: WS_ITEM,
      auth: true,
      scope: 'business:read',
      handler: async ({ params, req }) => ({
        status: 200,
        data: await service.getWorkstream(params[0], { month: query(req, 'month') || null }),
      }),
    },
    {
      method: 'PATCH',
      path: '/v1/business/workstreams/{id}',
      pattern: WS_ITEM,
      auth: true,
      scope: 'business:write',
      handler: async ({ params, rawBody }) => ({
        status: 200,
        data: await service.updateWorkstream({ id: params[0], body: parseObjectBody(rawBody) }),
      }),
    },
    {
      method: 'POST',
      path: '/v1/business/actions/{id}/complete',
      pattern: ACTION_COMPLETE,
      auth: true,
      scope: 'business:write',
      idempotent: true,
      handler: ({ params, rawBody }) => ({
        status: 200,
        data: service.completeAction({ actionId: params[0], body: parseObjectBody(rawBody) }),
      }),
    },
    {
      method: 'GET',
      path: '/v1/business/actions/{id}',
      pattern: ACTION_ITEM,
      auth: true,
      scope: 'business:read',
      handler: ({ params }) => ({
        status: 200,
        data: service.getAction(params[0]),
      }),
    },
    {
      method: 'GET',
      path: '/v1/business/ledger',
      auth: true,
      scope: 'business:read',
      handler: ({ req }) => ({
        status: 200,
        data: service.listLedger({
          month: query(req, 'month') || null,
          workstream: query(req, 'workstream') || null,
          basis: query(req, 'basis') || null,
          limit: query(req, 'limit') || 100,
        }),
      }),
    },
    {
      method: 'POST',
      path: '/v1/business/ledger',
      auth: true,
      scope: 'business:write',
      idempotent: true,
      handler: ({ rawBody, device }) => ({
        status: 201,
        data: service.addLedgerEntry({ body: parseObjectBody(rawBody), actor: ownerActor(device) }),
      }),
    },
    {
      method: 'POST',
      path: '/v1/business/ledger/{id}/confirm',
      pattern: LEDGER_CONFIRM,
      auth: true,
      scope: 'business:approve',
      idempotent: true,
      handler: ({ params, device }) => ({
        status: 200,
        data: service.confirmLedgerEntry({ id: params[0], actor: ownerActor(device) }),
      }),
    },
    {
      method: 'POST',
      path: '/v1/business/ledger/{id}/void',
      pattern: LEDGER_VOID,
      auth: true,
      scope: 'business:write',
      idempotent: true,
      handler: ({ params, rawBody, device }) => ({
        status: 200,
        data: service.voidLedgerEntry({ id: params[0], body: parseObjectBody(rawBody), actor: ownerActor(device) }),
      }),
    },
    {
      method: 'PATCH',
      path: '/v1/business/ledger/{id}',
      pattern: LEDGER_ITEM,
      auth: true,
      scope: 'business:write',
      handler: ({ params, rawBody }) => ({
        status: 200,
        data: service.updateLedgerEntry({ id: params[0], body: parseObjectBody(rawBody) }),
      }),
    },
    {
      method: 'GET',
      path: '/v1/business/runtime-allocation/{month}',
      pattern: ALLOC_MONTH,
      auth: true,
      scope: 'business:read',
      handler: ({ params }) => ({
        status: 200,
        data: service.getRuntimeAllocation(params[0]),
      }),
    },
    {
      method: 'PUT',
      path: '/v1/business/runtime-allocation/{month}',
      pattern: ALLOC_MONTH,
      auth: true,
      scope: 'business:write',
      handler: ({ params, rawBody, device }) => ({
        status: 200,
        data: service.setRuntimeAllocation({ month: params[0], body: parseObjectBody(rawBody), actor: ownerActor(device) }),
      }),
    },
  ];
}
