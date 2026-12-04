import { BridgeError } from '../errors.mjs';
import { createMessageStampStore } from '../message-stamps.mjs';
import { parseObjectBody } from './state-file.mjs';

// The owner's multi-stamp reactions on chat replies (`src/message-stamps.mjs`).
// An explicit `on` makes a retried PUT land on the same state, so no
// Idempotency-Key is required.
export function messageStampRoutes({ dir, now, store } = {}) {
  const stamps = store ?? createMessageStampStore({ dir, now });
  const decode = (value) => {
    try { return decodeURIComponent(value); } catch { throw new BridgeError(400, 'message_stamps_invalid', 'path is invalid'); }
  };
  return [
    { method: 'GET', path: '/v1/message-stamps', auth: true, scope: 'sessions:read', handler: ({ req }) => {
      const profile = new URL(req.url ?? '/', 'http://127.0.0.1').searchParams.get('profile');
      return { status: 200, data: stamps.list(profile) };
    } },
    { method: 'PUT', path: '/v1/message-stamps/{profile}/{rowId}', pattern: /^\/v1\/message-stamps\/([^/]+)\/([^/]+)$/,
      auth: true, scope: 'sessions:write', additionalScopes: ['sessions:read'], handler: ({ params, rawBody }) => ({
        status: 200, data: stamps.toggle({ profile: decode(params[0]), rowId: decode(params[1]), body: parseObjectBody(rawBody) }),
      }) },
  ];
}
