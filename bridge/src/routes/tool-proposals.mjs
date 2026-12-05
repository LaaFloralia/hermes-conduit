// /v1/tool-proposals — Non-interrupting tool adoption proposals (free & paid)
// shared across Hortensia Work › Decisions › Proposals and Magnolia › Offers.

import { parseObjectBody } from './state-file.mjs';

const ITEM = /^\/v1\/tool-proposals\/(tpr_[0-9a-f]{16})$/;
const ACTION = /^\/v1\/tool-proposals\/(tpr_[0-9a-f]{16})\/(adopt|defer|dismiss)$/;

function ownerActor(device) {
  return { kind: 'owner', deviceId: device?.id ?? null, deviceName: device?.name ?? null };
}

export function createToolProposalRoutes({ service }) {
  return [
    {
      method: 'GET',
      path: '/v1/tool-proposals',
      auth: true,
      scope: 'sessions:read',
      handler: ({ req }) => {
        const url = new URL(req.url ?? '/', 'http://127.0.0.1');
        return {
          status: 200,
          data: service.list({
            status: url.searchParams.get('status') ?? 'active',
            targetApp: url.searchParams.get('targetApp') || null,
          }),
        };
      },
    },
    {
      method: 'GET',
      path: '/v1/tool-proposals/{id}',
      pattern: ITEM,
      auth: true,
      scope: 'sessions:read',
      handler: ({ params }) => ({
        status: 200,
        data: service.get(params[0]),
      }),
    },
    {
      method: 'POST',
      path: '/v1/tool-proposals/{id}/{action}',
      pattern: ACTION,
      auth: true,
      scope: 'sessions:write',
      idempotent: true,
      handler: ({ params, rawBody, device }) => {
        const [id, action] = params;
        const body = parseObjectBody(rawBody);
        const actor = ownerActor(device);
        const data = action === 'adopt'
          ? service.adopt(id, body, actor)
          : action === 'defer'
            ? service.defer(id, body, actor)
            : service.dismiss(id, body, actor);
        return { status: 200, data };
      },
    },
  ];
}
