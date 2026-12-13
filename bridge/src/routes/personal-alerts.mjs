// HTTP endpoints for Bridge's proactive personal mail & Vercel/infra alert watcher.

import { BridgeError, badRequest } from '../errors.mjs';
import { parseObjectBody } from './state-file.mjs';

export function personalAlertRoutes({ watcher } = {}) {
  return [
    {
      method: 'GET',
      path: '/v1/alerts/personal',
      auth: true,
      scope: 'sessions:read',
      handler: () => ({ status: 200, data: watcher.status() }),
    },
    {
      method: 'POST',
      path: '/v1/alerts/personal/scan',
      auth: true,
      scope: 'sessions:write',
      bodyLimit: 4096,
      handler: async ({ rawBody }) => {
        const body = parseObjectBody(rawBody);
        const allowed = new Set(['dryRun', 'includeVercel', 'lookbackMinutes']);
        if (Object.keys(body).some((k) => !allowed.has(k))) {
          throw badRequest('payload_invalid', 'expected dryRun, includeVercel, or lookbackMinutes');
        }
        const dryRun = body.dryRun === true;
        const includeVercel = body.includeVercel !== false;
        let lookbackMinutes = null;
        if (body.lookbackMinutes !== undefined && body.lookbackMinutes !== null) {
          const n = Number(body.lookbackMinutes);
          if (!Number.isFinite(n) || n <= 0 || n > 14 * 24 * 60) {
            throw badRequest('payload_invalid', 'lookbackMinutes must be 1..20160');
          }
          lookbackMinutes = n;
        }
        if (typeof watcher.scanAll === 'function') {
          const scanRes = await watcher.scanAll({ dryRun, includeVercel, lookbackMinutes });
          return {
            status: 200,
            data: {
              dryRun,
              ...scanRes,
              status: watcher.status(),
            },
          };
        }
        const mail = await watcher.scanMail({ dryRun, lookbackMinutes });
        const vercel = includeVercel ? await watcher.scanVercel({ dryRun }) : null;
        return {
          status: 200,
          data: {
            dryRun,
            mail,
            ...(vercel ? { vercel } : {}),
            status: watcher.status(),
          },
        };
      },
    },
    {
      method: 'POST',
      path: '/v1/alerts/personal/{id}/ack',
      pattern: /^\/v1\/alerts\/personal\/([A-Za-z0-9_-]{4,64})\/ack$/,
      auth: true,
      scope: 'sessions:write',
      handler: async ({ params }) => {
        const alert = await watcher.acknowledge(params[0]);
        if (!alert) throw new BridgeError(404, 'alert_not_found', 'alert not found');
        return { status: 200, data: { alert } };
      },
    },
  ];
}
