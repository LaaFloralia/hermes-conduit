// /v1/dots/usage — Read and update internal per-requirement & per-session Dots usage state.

import { authenticate, hasScope } from '../auth.mjs';
import { BridgeError, badRequest, notFound } from '../errors.mjs';
import { buildDotsUsageReport, dotsStatusOf, normalizeDotsUsage, parseDotsUsage, readDotsLiveStatus } from '../dots-usage.mjs';
import { monetAuthorizer } from './monet.mjs';
import { changeRequirement, REQUIREMENT_ID } from './project-requirements.mjs';
import { parseObjectBody } from './state-file.mjs';
import { SESSION_ID_PATTERN } from '../sessions/store.mjs';

const PROJECT_ID = /^prj_[0-9a-f]{12}$/;

export function createDotsUsageRoutes({
  projectStore,
  sessionStore,
  deviceStore = null,
  tokenHash = null,
  onDeviceAuth = null,
  dotsOptions = {},
  now = () => Date.now(),
}) {
  const checkMonet = tokenHash ? monetAuthorizer(tokenHash) : null;
  const dualAuth = Boolean(deviceStore || tokenHash);
  function requireReadAuth(req) {
    if (!dualAuth) return;
    const authHeader = req?.headers?.authorization;
    if (typeof authHeader !== 'string' || !authHeader.trim()) {
      throw new BridgeError(401, 'unauthenticated', 'Bearer token is required');
    }
    if (checkMonet) {
      try {
        checkMonet(req);
        return;
      } catch {
        // Fall through to paired device auth.
      }
    }
    if (!deviceStore) throw new BridgeError(401, 'invalid_token', 'token is not recognised');
    const auth = authenticate(deviceStore.readView ? deviceStore.readView() : deviceStore.read(), authHeader);
    if (auth.reason === 'missing') throw new BridgeError(401, 'unauthenticated', 'Bearer token is required');
    if (auth.reason === 'invalid_token') throw new BridgeError(401, 'invalid_token', 'token is not recognised');
    if (auth.reason === 'token_revoked') throw new BridgeError(401, 'token_revoked', 'device has been revoked');
    onDeviceAuth?.(auth.device);
    if (!hasScope(auth.device, 'sessions:read')) {
      throw new BridgeError(403, 'insufficient_scope', 'device is missing scope sessions:read');
    }
  }
  function getLiveStatus({ req }) {
    requireReadAuth(req);
    const data = readDotsLiveStatus({
      ...dotsOptions,
      projects: projectStore.list(),
      sessions: sessionStore.all(),
      now,
    });
    return { status: 200, data };
  }
  function getUsage({ req }) {
    const url = new URL(req?.url ?? '/', 'http://127.0.0.1');
    const projectId = url.searchParams.get('projectId') || null;
    if (projectId && !PROJECT_ID.test(projectId)) {
      throw badRequest('payload_invalid', 'projectId must match prj_<12 hex>');
    }
    const includeArchived = url.searchParams.get('all') === 'true' || url.searchParams.get('includeArchived') === 'true';
    const data = buildDotsUsageReport({
      projects: projectStore.list(),
      sessions: sessionStore.all(),
      projectId,
      includeArchived,
      now,
    });
    return { status: 200, data };
  }

  function postUsage({ rawBody }) {
    const body = parseObjectBody(rawBody);
    const iso = new Date(now()).toISOString();
    const { projectId, requirementId, sessionId, syncSessions = false, dotsUsage } = body;
    if (dotsUsage === undefined) {
      throw badRequest('payload_invalid', 'dotsUsage is required');
    }
    if (requirementId !== undefined) {
      if (typeof projectId !== 'string' || !PROJECT_ID.test(projectId)) {
        throw badRequest('payload_invalid', 'projectId is required when updating requirement dotsUsage');
      }
      if (typeof requirementId !== 'string' || !REQUIREMENT_ID.test(requirementId)) {
        throw badRequest('payload_invalid', 'requirementId must match req_<12 hex>');
      }
      let updatedReq = null;
      projectStore.mutate((all, controls) => {
        const record = all[projectId];
        if (!record) throw notFound('project not found');
        const changed = changeRequirement(record, {
          action: 'update',
          id: requirementId,
          body: { dotsUsage },
          iso,
          belongs: () => true,
          author: 'agent',
        });
        updatedReq = (record.requirements ?? []).find((row) => row.id === requirementId) ?? null;
        if (changed) {
          record.version += 1;
          record.updatedAt = iso;
        } else {
          controls.skipWrite();
        }
        return record;
      });
      const syncedSessionIds = [];
      if (syncSessions === true && Array.isArray(updatedReq?.sessionIds)) {
        for (const sid of updatedReq.sessionIds) {
          const row = sessionStore.get(sid);
          if (!row || row.daemonDeletedAt || row.archivedAt || row.daemonArchivedAt) continue;
          // Mirror the validated requirement, including the original effort on late links.
          const nextUsage = normalizeDotsUsage(updatedReq);
          sessionStore.update(sid, (current) => {
            if (JSON.stringify(current.dotsUsage ?? null) === JSON.stringify(nextUsage)) return [];
            current.dotsUsage = nextUsage;
            return [{
              type: 'session.dots',
              payload: {
                status: nextUsage?.status ?? 'unused',
                waveId: nextUsage?.waveId ?? null,
                tier: nextUsage?.tier ?? null,
                subagents: nextUsage?.subagents ?? null,
              },
            }];
          }, { skipIfUnchanged: true });
          syncedSessionIds.push(sid);
        }
      }
      return {
        status: 200,
        data: {
          target: 'requirement',
          projectId,
          requirementId,
          dotsStatus: dotsStatusOf(updatedReq),
          dotsUsage: normalizeDotsUsage(updatedReq),
          syncedSessionIds,
        },
      };
    }

    if (sessionId !== undefined) {
      if (typeof sessionId !== 'string' || !SESSION_ID_PATTERN.test(sessionId)) {
        throw badRequest('payload_invalid', 'sessionId must match ses_<16 hex>');
      }
      const existing = sessionStore.get(sessionId);
      if (!existing || existing.daemonDeletedAt) throw notFound('session not found');
      const nextUsage = parseDotsUsage(dotsUsage, iso, existing.dotsUsage ?? null);
      const updated = sessionStore.update(sessionId, (current) => {
        if (JSON.stringify(current.dotsUsage ?? null) === JSON.stringify(nextUsage)) return [];
        current.dotsUsage = nextUsage;
        return [{
          type: 'session.dots',
          payload: {
            status: nextUsage?.status ?? 'unused',
            waveId: nextUsage?.waveId ?? null,
            tier: nextUsage?.tier ?? null,
            subagents: nextUsage?.subagents ?? null,
          },
        }];
      }, { skipIfUnchanged: true });
      const finalRow = updated?.record ?? existing;
      return {
        status: 200,
        data: {
          target: 'session',
          sessionId,
          dotsStatus: dotsStatusOf(finalRow),
          dotsUsage: normalizeDotsUsage(finalRow),
        },
      };
    }

    throw badRequest('payload_invalid', 'specify either projectId+requirementId or sessionId');
  }

  return [
    { method: 'GET', path: '/api/dots', auth: !dualAuth, ...(dualAuth ? {} : { scope: 'sessions:read' }), handler: getLiveStatus },
    { method: 'GET', path: '/v1/dots/status', auth: !dualAuth, ...(dualAuth ? {} : { scope: 'sessions:read' }), handler: getLiveStatus },
    { method: 'GET', path: '/v1/dots/usage', auth: true, scope: 'sessions:read', handler: getUsage },
    { method: 'POST', path: '/v1/dots/usage', auth: true, scope: 'sessions:write', idempotent: true, handler: postUsage },
  ];
}
