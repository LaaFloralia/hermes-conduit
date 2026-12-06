// HTTP surface of the requirement flow and Monet's inbox.
//
// Everything that starts, withdraws, claims or decides is Monet-only: the same
// bearer the completion report uses (routes/monet.mjs), never a paired device's
// token and never a Work session's. Paired devices may read flows.
//
//   POST /v1/flows                                   start a flow (one tool call from Monet's chat turn)
//   POST /v1/flows/{id}/withdraw                     stop a flow
//   POST /v1/flows/{id}/packages/{pkg}/resolve       reopen or waive a stopped package
//   GET  /v1/flows, GET /v1/flows/{id}               read (device, sessions:read)
//   POST /v1/monet/inbox/claim              lease events for one verification turn, with evidence
//   POST /v1/monet/inbox/{evt}/ack          apply a verdict
//   POST /v1/monet/inbox/replay             offer one session's return again (verification replay)
//   POST /v1/monet/digest                   the ≤600-character digest for Monet's owner turn

import { badRequest, notFound } from '../errors.mjs';
import { monetAuthorizer } from './monet.mjs';
import { parseObjectBody } from './state-file.mjs';

const FLOW = /^\/v1\/flows\/(flw_[0-9a-f]{12})$/;

export function flowRoutes({ pipeline, flows, inbox, tokenHash }) {
  const authorize = monetAuthorizer(tokenHash);
  const only = (body, allowed) => {
    if (Object.keys(body).some((key) => !allowed.includes(key))) throw badRequest('payload_invalid', `expected fields: ${allowed.join(', ')}`);
    return body;
  };
  const monet = (path, handler, { pattern = null, bodyLimit = 16_384 } = {}) => ({
    method: 'POST', ...(pattern ? { pattern } : { path }), auth: false, bodyLimit,
    handler: async ({ req, rawBody, params }) => {
      const caller = authorize(req);
      return handler({ caller, body: parseObjectBody(rawBody), params });
    },
  });
  const read = (id) => { const flow = flows.get(id); if (!flow) throw notFound('flow not found'); return flow; };
  return [
    monet('/v1/flows', async ({ body }) => {
      const { flow, created } = await pipeline.start(body);
      return { status: created ? 201 : 200, data: { flow: pipeline.summary(flow), created } };
    }, { bodyLimit: 32_768 }),
    monet(null, async ({ body, params }) => {
      only(body, ['withRequirements', 'detachRequirements']);
      if (body.withRequirements === true && body.detachRequirements === true) {
        throw badRequest('payload_invalid', 'withRequirements and detachRequirements are mutually exclusive');
      }
      const result = await pipeline.withdraw(params[0], {
        withRequirements: body.withRequirements === true,
        detachRequirements: body.detachRequirements === true,
      });
      return {
        status: 200,
        data: {
          flow: pipeline.summary(result.flow),
          withdrawn: result.withdrawn,
          stopped: result.stopped ?? [],
          ...(result.withdrawnRequirements ? { withdrawnRequirements: result.withdrawnRequirements } : {}),
          ...(result.detachedRequirements ? { detachedRequirements: result.detachedRequirements } : {}),
        },
      };
    }, { pattern: /^\/v1\/flows\/(flw_[0-9a-f]{12})\/withdraw$/ }),
    monet(null, async ({ caller, body, params }) => {
      only(body, ['action', 'note']);
      return { status: 200, data: await pipeline.resolvePackage(params[0], params[1], { action: body.action, note: body.note, by: 'monet', caller }) };
    }, { pattern: /^\/v1\/flows\/(flw_[0-9a-f]{12})\/packages\/([A-Za-z0-9_-]{1,24})\/resolve$/ }),
    { method: 'GET', path: '/v1/flows', auth: true, scope: 'sessions:read', handler: ({ req }) => {
      const query = new URL(req.url, 'http://localhost').searchParams;
      const items = flows.list({ state: query.get('state'), projectId: query.get('projectId'), open: query.get('open') === '1' }).map(pipeline.summary);
      return { status: 200, data: { items } };
    } },
    { method: 'GET', pattern: FLOW, auth: true, scope: 'sessions:read', handler: ({ params }) => ({ status: 200, data: { flow: read(params[0]) } }) },
    monet('/v1/monet/inbox/claim', async ({ caller, body }) => {
      only(body, ['limit', 'ids']);
      if (body.limit !== undefined && !Number.isInteger(body.limit)) throw badRequest('payload_invalid', 'limit is an integer');
      if (body.ids !== undefined) {
        if (!Array.isArray(body.ids) || body.ids.length > 20 || body.ids.some((id) => typeof id !== 'string')) {
          throw badRequest('payload_invalid', 'ids must be an array of up to 20 event IDs');
        }
      }
      return { status: 200, data: await pipeline.claim({ limit: body.limit ?? (body.ids ? body.ids.length : 3), ids: body.ids ?? null, caller }) };
    }),
    monet(null, async ({ caller, body, params }) => ({ status: 200, data: await pipeline.applyVerdict(params[0], body, { caller }) }),
      { pattern: /^\/v1\/monet\/inbox\/(evt_[0-9a-f]{12})\/ack$/, bodyLimit: 32_768 }),
    monet('/v1/monet/inbox/replay', async ({ body }) => {
      only(body, ['sessionId']);
      if (typeof body.sessionId !== 'string') throw badRequest('payload_invalid', 'sessionId is required');
      return { status: 201, data: { event: pipeline.replay(body.sessionId) } };
    }),
    monet('/v1/monet/digest', async ({ caller }) => {
      const reports = await pipeline.settle({ caller });
      return { status: 200, data: { text: pipeline.digest(), counts: inbox.counts(), reports } };
    }),
  ];
}
