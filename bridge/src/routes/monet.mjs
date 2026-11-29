import { createHash, timingSafeEqual } from 'node:crypto';
import { parseBearer } from '../auth.mjs';
import { BridgeError, badRequest } from '../errors.mjs';
import { parseObjectBody } from './state-file.mjs';

// Separate from paired-device authorization. Provision only into the trusted
// Monet runner, never into a Work launch environment, brief or tool result.
const MONET = Object.freeze({ kind: 'monet' });
export const resolveMonetTrigger = (caller) => caller === MONET ? MONET : null;

// The one check every Monet-only route uses (the completion report, the inbox, the requirement flow).
export function monetAuthorizer(tokenHash) {
  const expected = typeof tokenHash === 'string' && /^[a-f0-9]{64}$/i.test(tokenHash) ? Buffer.from(tokenHash, 'hex') : null;
  return (req) => {
    const token = parseBearer(req.headers.authorization);
    if (!expected || !token || !timingSafeEqual(expected, createHash('sha256').update(token).digest())) {
      throw new BridgeError(403, 'monet_caller_required', 'Monet の確認済み経路から実行してください。');
    }
    return MONET;
  };
}

export function monetRoutes({ reporter, proactive = null, tokenHash }) {
  const authorize = monetAuthorizer(tokenHash);
  return [
    { method: 'POST', path: '/v1/monet/completion-report', auth: false, bodyLimit: 4096, handler: async ({ req, rawBody }) => {
      const caller = authorize(req);
      const body = parseObjectBody(rawBody);
      if (Object.keys(body).some((key) => !['projectId', 'requestId'].includes(key))) {
        throw badRequest('payload_invalid', 'expected projectId and requestId');
      }
      const data = await reporter({ caller, ...body });
      if (['duplicate', 'muted'].includes(data.reason) || data.sent || data.queued) return { status: data.queued ? 202 : 200, data };
      throw new BridgeError(data.reason === 'report_ledger_full' ? 503 : 409, data.reason ?? 'report_unavailable', '完了報告の条件がそろっていません。');
    } },
    { method: 'POST', path: '/v1/monet/proactive', auth: false, bodyLimit: 8192, handler: async ({ req, rawBody }) => {
      const caller = authorize(req);
      if (!proactive) throw new BridgeError(503, 'proactive_unavailable', '能動通知の出口が設定されていません。');
      const body = parseObjectBody(rawBody);
      if (Object.keys(body).some((key) => !['topic', 'subjectKey', 'title', 'body', 'deepLink'].includes(key))) {
        throw badRequest('payload_invalid', 'expected topic, subjectKey, title, body, deepLink');
      }
      const data = await proactive({ caller, ...body });
      if (data.reason === 'caller_unauthorized') {
        throw new BridgeError(403, 'monet_caller_required', 'Monet の確認済み経路から実行してください。');
      }
      if (data.sent || data.queued || data.suppressed || ['muted', 'blocked_by_policy'].includes(data.reason)) {
        return { status: data.queued ? 202 : 200, data };
      }
      throw new BridgeError(503, data.reason ?? 'proactive_unavailable', '能動通知を送出できませんでした。');
    } },
  ];
}
