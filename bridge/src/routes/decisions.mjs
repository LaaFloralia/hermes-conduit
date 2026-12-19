import { badRequest } from '../errors.mjs';
import { imageNotFound } from '../decisions/images.mjs';
import { conditionalJson, etagForJson } from './etag.mjs';
import { parseObjectBody } from './state-file.mjs';

export function createDecisionRoutes({ service }) {
  return [
    { method: 'GET', path: '/v1/decisions', auth: true, scope: 'sessions:read', handler: async ({ req }) => {
      const queryIndex = req.url.indexOf('?');
      const params = queryIndex === -1 ? new URLSearchParams() : new URLSearchParams(req.url.slice(queryIndex + 1));
      const audienceParams = params.getAll('audience');
      if (audienceParams.length > 1) throw badRequest('decision_invalid', 'audience must be owner or all');
      const audience = audienceParams.length === 0 ? 'owner' : audienceParams[0];
      if (audience !== 'owner' && audience !== 'all') throw badRequest('decision_invalid', 'audience must be owner or all');
      const data = await service.list({ audience });
      const { fetchedAt: _fetchedAt, ...stable } = data;
      return conditionalJson(req, data, { etag: etagForJson({ audience, ...stable }) });
    } },
    { method: 'GET', path: '/v1/decisions/auto-recommend', auth: true, scope: 'sessions:read',
      handler: () => ({ status: 200, data: service.autoRecommendState() }) },
    { method: 'PUT', path: '/v1/decisions/auto-recommend', auth: true, scope: 'sessions:write', idempotent: true,
      handler: async ({ rawBody }) => ({ status: 200, data: await service.setAutoRecommend(parseObjectBody(rawBody).enabled) }) },
    { method: 'GET', pattern: /^\/v1\/decisions\/(dec_[0-9a-f]{16})$/, auth: true, scope: 'sessions:read', handler: ({ params }) => ({ status: 200, data: service.get(params[0]) }) },
    { method: 'GET', pattern: /^\/v1\/decisions\/(dec_[0-9a-f]{16})\/images\/(img_[0-9a-f]{12})$/, auth: true, scope: 'sessions:read',
      handler: ({ req, params: [id, imgId] }) => {
        // The router normalizes dot segments first; reject aliases of the image path.
        const [path] = req.url.split('?', 1);
        if (path !== `/v1/decisions/${id}/images/${imgId}`) throw imageNotFound();
        const size = new URLSearchParams(req.url.slice(path.length)).get('size');
        const { bytes, etag, ...meta } = service.image(id, imgId, size);
        const headers = { etag };
        const matches = req.headers['if-none-match']?.split(',').some((tag) => tag.trim() === '*' || tag.trim().replace(/^W\//, '') === etag);
        return matches ? { status: 304, headers } : { status: 200, headers, data: { ...meta, etag, data: bytes.toString('base64') } };
      } },
    ...['answer', 'retry'].map((action) => ({ method: 'POST', pattern: new RegExp(`^/v1/decisions/(dec_[0-9a-f]{16})/${action}$`), auth: true, scope: 'sessions:write', idempotent: true,
      handler: async ({ params, device, rawBody }) => ({ status: 200, data: await service.answer({ id: params[0], deviceId: device.id, body: parseObjectBody(rawBody), retry: action === 'retry' }) }) })),
    { method: 'POST', pattern: /^\/v1\/decisions\/(dec_[0-9a-f]{16})\/dismiss$/, auth: true, scope: 'sessions:write', idempotent: true,
      handler: async ({ params, device, rawBody }) => {
        const body = parseObjectBody(rawBody);
        if (body.requestId == null) throw badRequest('decision_invalid', 'requestId must be text');
        return { status: 200, data: service.dismiss({ id: params[0], deviceId: device.id, body }) };
      } },
  ];
}
