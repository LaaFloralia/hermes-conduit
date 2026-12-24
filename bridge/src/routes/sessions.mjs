// /v1/sessions — the Bridge's session API over the existing `laa-personal-agent`
// delegation path (docs/laa/BRIDGE.md sections 4, 5 and 9).
//
// The route module owns HTTP shapes only: query/body parsing, status codes and
// the long-poll loop is delegated to the service, which owns the session record
// and its event journal. Responses always carry the session's requested AND
// observed provider/model/effort; nothing here rewrites the requested profile.
//
// Events: `/events` is a long-poll (`wait` seconds, max 25) with `cursor` or
// `afterSeq`. `cursor` is the opaque value returned by create/list/detail and
// expires with the 24-hour journal; expiry or a pruned gap is a 410 so the
// client re-reads instead of assuming it saw everything.

import { sessionRefItem } from '../refs/items.mjs';
import { buildEnvEtag, createBuildEnvReader } from '../sessions/build-env.mjs';
import { colabStatusEtag, createColabStatusReader, sessionColabView } from '../sessions/colab-status.mjs';
import { createDotsActivityReader, dotsActivityEtag } from '../sessions/dots-activity.mjs';
import { createGooglePoolsReader, googlePoolsStableForEtag, resolveGooglePoolsDirs } from '../sessions/google-pools.mjs';
import { activeReviewVersions, readReviewerStatus } from '../supervisor-status.mjs';
import { conditionalJson, etagForJson } from './etag.mjs';
import { parseObjectBody } from './state-file.mjs';

// Each view's `events.cursor` stamps its issue time, so the raw body differs on
// every read and `GET /v1/sessions` never answered 304 (fnd_88ef440de326c92c:
// 179/179 polls 200). The ETag hashes the body without the cursors (their seq
// stays in `events.lastSeq`) plus the hour, so an unchanged list revalidates as
// 304 while a cached cursor is never more than about an hour older than a fresh
// one, far inside the 24-hour cursor retention.
export const SESSION_ETAG_BUCKET_MS = 60 * 60 * 1000;

// `observedAt` is the Bridge's own stamp of when it last asked the engine about
// a session, not a change in the session: the visible-row sync re-stamps a few
// rows on most passes, so even with the cursors out the list still answered
// 200 on 25 of 47 five-second samples (2026-12-11; the Mac mini's Work list
// read about 1,500 list pages an hour, every one 200, on a 12 GB MetricKit
// download day). No client shows it; the body keeps it, only the tag drops it.
function withoutPollStamps(view) {
  if (!view || typeof view !== 'object') return view;
  const { observedAt: _observedAt, ...rest } = view;
  if (rest.events && typeof rest.events === 'object') {
    const { cursor: _cursor, ...events } = rest.events;
    rest.events = events;
  }
  if (rest.observation && typeof rest.observation === 'object') {
    const { observedAt: _seen, ...observation } = rest.observation;
    rest.observation = observation;
  }
  return rest;
}

export function sessionsEtag(data, nowMs) {
  const stable = Array.isArray(data?.items) ? { ...data, items: data.items.map(withoutPollStamps) } : withoutPollStamps(data);
  return etagForJson({ body: stable, bucket: Math.floor(nowMs / SESSION_ETAG_BUCKET_MS) });
}

function etagProjection(value) {
  if (Array.isArray(value)) return value.map(etagProjection);
  if (value && typeof value === 'object') {
    const out = {};
    for (const [key, child] of Object.entries(value)) {
      if (key === 'observedAt') continue;
      if (key === 'balance' && typeof child === 'number' && Number.isFinite(child)) {
        out[key] = Math.round(child);
        continue;
      }
      if (key === 'rate' && typeof child === 'number' && Number.isFinite(child)) {
        out[key] = Math.round(child * 10) / 10;
        continue;
      }
      out[key] = etagProjection(child);
    }
    return out;
  }
  return value;
}

export function reviewerResponseEtag(data) {
  if (!data || typeof data !== 'object') return etagForJson(data);
  const stable = { ...data };
  if (stable.googlePools && typeof stable.googlePools === 'object') {
    stable.googlePools = googlePoolsStableForEtag(stable.googlePools);
  }
  return etagForJson(etagProjection(stable));
}

export function createSessionRoutes({ sessions, sessionOptions, refreshProviders, supervisorFile, retainedUsage = null, refs = null, daemon = null, reviewerState = null, dotsActivity = null, buildEnv = null, colabStatus = null, googlePools = null, now = () => Date.now() }) {
  const googlePoolsConfig = googlePools && typeof googlePools === 'object' && typeof googlePools.read !== 'function'
    ? googlePools : null;
  const readGooglePools = typeof googlePools === 'function'
    ? googlePools
    : (googlePools && typeof googlePools === 'object' && typeof googlePools.read === 'function'
      ? googlePools.read.bind(googlePools)
      : ((googlePoolsConfig || supervisorFile)
        ? createGooglePoolsReader({ supervisorFile, now, ...(googlePoolsConfig ?? {}) })
        : null));
  const googlePoolsDirs = resolveGooglePoolsDirs({ supervisorFile, ...(googlePoolsConfig ?? {}) });
  const includeGooglePools = Boolean(readGooglePools) && (typeof googlePools === 'function'
    || Boolean(googlePoolsConfig)
    || Boolean(googlePoolsDirs.agyStateDir || googlePoolsDirs.usageStateDir || googlePoolsDirs.colabStateDir
      || googlePoolsDirs.colabLlmStateDir || googlePoolsDirs.geminiTaskStateDir));
  const readDotsActivity = typeof dotsActivity === 'function'
    ? dotsActivity
    : createDotsActivityReader({ supervisorFile, sessions, refs, now, ...(dotsActivity && typeof dotsActivity === 'object' ? dotsActivity : {}) });
  const readBuildEnv = typeof buildEnv === 'function'
    ? buildEnv
    : createBuildEnvReader({ supervisorFile, now, ...(buildEnv && typeof buildEnv === 'object' ? buildEnv : {}) });
  const readColabStatus = typeof colabStatus === 'function'
    ? colabStatus
    : createColabStatusReader({ supervisorFile, now, ...(colabStatus && typeof colabStatus === 'object' ? colabStatus : {}) });
  async function colabForSession(session) {
    try {
      if (typeof readColabStatus.forSession === 'function') {
        return await readColabStatus.forSession(session);
      }
      const snapshot = await readColabStatus();
      return sessionColabView(session, snapshot);
    } catch {
      return null;
    }
  }
  function refItem(record) {
    return sessionRefItem(record, refs?.refFor);
  }
  function decorate(view, snap = null) {
    const withRef = refs ? { ...view, ref: refs.refFor('session', view.id) } : view;
    const reviewer = snap ? snap.forSession(withRef) : reviewerState?.forSession?.(withRef);
    return reviewer ? { ...withRef, reviewer } : withRef;
  }
  function assign(record) {
    if (!refs || !record) return;
    refs.assign('session', record.id, record.name, refItem(record).external);
  }
  // The local store is the complete live set (same visibility as the default
  // list), so a successful list request is also a safe release point.
  function observeVisible() {
    if (!refs || typeof sessions.visibleRecords !== 'function') return;
    try {
      refs.observe('session', sessions.visibleRecords().map(refItem));
    } catch {
      // Reconcile never fails the list response it decorates.
    }
  }
  async function list({ req }) {
    const url = new URL(req.url ?? '/', 'http://127.0.0.1');
    const page = await sessions.listSessions({
      limit: url.searchParams.get('limit'),
      cursor: url.searchParams.get('cursor'),
      projectId: url.searchParams.get('projectId'),
      workspaceId: url.searchParams.get('workspaceId'),
      parentId: url.searchParams.get('parentId'),
      requestId: url.searchParams.get('requestId'),
      phase: url.searchParams.get('phase'),
      archived: url.searchParams.get('archived'),
      includeArchived: url.searchParams.get('includeArchived'),
      scope: url.searchParams.get('scope'),
    });
    observeVisible();
    const snap = reviewerState?.snapshot?.(await activeReviewVersions(supervisorFile, now)) ?? null;
    const decoratedBase = sessions.views(page.items).map((item) => decorate(item, snap));
    const isOpenColabLlm = (item) => {
      const provider = item?.observed?.provider ?? item?.requested?.provider ?? null;
      if (provider !== 'pi-colab-llm') return false;
      if (item.archivedAt || item.daemonArchivedAt) return false;
      return !(typeof item.phase === 'string' && ['closed', 'stopped', 'retired'].includes(item.phase));
    };
    let colabSnapshot = null;
    if (decoratedBase.some(isOpenColabLlm)) {
      colabSnapshot = await readColabStatus().catch(() => null);
    }
    const decorated = colabSnapshot
      ? decoratedBase.map((item) => {
        if (!isOpenColabLlm(item)) return item;
        const colab = sessionColabView(item, colabSnapshot);
        return colab ? { ...item, colab } : item;
      })
      : decoratedBase;
    const reviewerSummary = snap ? snap.summarize(decorated) : null;
    const data = {
      items: decorated,
      ...(typeof page.total === 'number' ? { total: page.total } : {}),
      ...(typeof page.archivedTotal === 'number' ? { archivedTotal: page.archivedTotal } : {}),
      nextCursor: page.nextCursor,
      ...(reviewerSummary ? { reviewerSummary } : {}),
      ...(page.engine ? { engine: page.engine } : {}),
    };
    return conditionalJson(req, data, { etag: sessionsEtag(data, now()) });
  }

  async function create({ device, rawBody }) {
    const result = await sessions.createSession({ deviceId: device.id, body: parseObjectBody(rawBody), owner: true });
    assign(result.session);
    return { status: result.created ? 201 : 200, data: decorate(sessions.view(result.session)) };
  }

  async function detail({ req, params }) {
    const result = await sessions.getSession(params[0]);
    const [reviewVersions, colab] = await Promise.all([
      activeReviewVersions(supervisorFile, now),
      colabForSession(result.session),
    ]);
    const snap = reviewerState?.snapshot?.(reviewVersions);
    const data = {
      ...decorate(sessions.view(result.session), snap),
      observation: result.observation,
      ...(colab ? { colab } : {}),
    };
    return conditionalJson(req, data, { etag: sessionsEtag(data, now()) });
  }

  async function send({ req, params, rawBody }) {
    const result = await sessions.sendMessage({
      id: params[0],
      body: parseObjectBody(rawBody),
      key: req.headers['idempotency-key'],
      owner: true,
    });
    return { status: 202, data: { ...decorate(sessions.view(result.session)), queued: result.queued === true } };
  }

  async function update({ device, params, rawBody }) {
    const body = parseObjectBody(rawBody);
    const result = await sessions.updateSession({ id: params[0], body, owner: Boolean(device) });
    // Archive takes the children with it and restore brings one row back:
    // re-read the complete visible set so both are released/assigned now.
    if (body.archived !== undefined) observeVisible();
    return { status: 200, data: decorate(sessions.view(result.session)) };
  }

  async function decision({ params }) { return { status: 200, data: await sessions.decision(params[0]) }; }
  async function reply({ params, rawBody }) {
    const result = await sessions.reply({ id: params[0], body: parseObjectBody(rawBody) });
    return { status: 200, data: decorate(sessions.view(result.session)) };
  }

  async function options({ req } = {}) {
    const url = new URL(req?.url ?? '/', 'http://127.0.0.1');
    // Only explicit New Session refreshes wait for the coalesced engine probe.
    // Prefetches, Chat and launch validation keep the synchronous cache path.
    if (url.searchParams.get('refreshProviders') === 'true') await refreshProviders?.();
    const data = sessionOptions();
    if (data.models) {
      // Old clients also read this field for running Sessions and Chat. Never
      // reintroduce a hidden tier or effort through provider discovery.
      const byRoute = new Map();
      for (const { provider, model, efforts, defaultEffort, surfaces } of data.models) {
        if (!surfaces.includes('session')) continue;
        const key = JSON.stringify([provider, model]);
        if (!byRoute.has(key)) byRoute.set(key, { provider, model, efforts, defaultEffort });
      }
      return { status: 200, data: { ...data, efforts: [...byRoute.values()] } };
    }
    // Older, explicitly supplied option sources retain their original shape.
    if (url.searchParams.get('catalogOnly') === 'true') {
      return { status: 200, data: { ...data, efforts: [] } };
    }
    const providers = [...new Set(data.profiles.map((profile) => profile.provider))];
    const listed = typeof daemon?.efforts === 'function'
      ? await Promise.all(providers.map((provider) => daemon.efforts(provider)
        .then((rows) => rows.map((row) => ({ provider, model: row.model, efforts: row.efforts })))
        .catch(() => [])))
      : [];
    return { status: 200, data: { ...data, efforts: listed.flat() } };
  }

  async function stop({ params }) {
    const result = await sessions.stopSession(params[0]);
    return { status: 200, data: decorate(sessions.view(result.session)) };
  }

  async function resume({ device, req, params, rawBody }) {
    const result = await sessions.resumeSession({
      id: params[0],
      body: parseObjectBody(rawBody),
      key: req.headers['idempotency-key'],
      deviceId: device?.id,
      owner: Boolean(device),
    });
    assign(result.session);
    return {
      status: result.created ? 201 : 200,
      data: { ...decorate(sessions.view(result.session)), resumedFrom: result.resumedFrom },
    };
  }

  async function events({ req, res, params }) {
    const url = new URL(req.url ?? '/', 'http://127.0.0.1');
    const id = params[0];
    const page = await sessions.readEventPage({
      id,
      cursor: url.searchParams.get('cursor'),
      afterSeq: url.searchParams.get('afterSeq'),
      limit: url.searchParams.get('limit'),
      wait: url.searchParams.get('wait'),
      res,
    });
    // A closed socket must not be written to; the pipeline treats `undefined`
    // as "the handler ended the response itself".
    if (res.writableEnded || res.destroyed) return undefined;
    const nextSeq = page.page.items.at(-1)?.seq ?? page.startSeq;
    return {
      status: 200,
      data: {
        items: page.page.items,
        nextCursor: sessions.eventCursor(id, nextSeq),
        oldestSeq: page.page.oldestSeq,
        headSeq: page.page.headSeq,
        resyncRequired: Boolean(page.resync),
        resyncReason: page.resync,
      },
    };
  }

  async function artifacts({ params }) {
    const result = await sessions.listArtifacts(params[0]);
    return { status: 200, data: { items: result.items, nextCursor: null } };
  }

  async function initialInstruction({ params }) {
    return { status: 200, data: { instruction: await sessions.initialInstruction(params[0]) } };
  }

  async function conversation({ req, params }) {
    const url = new URL(req.url ?? '/', 'http://127.0.0.1');
    const data = await sessions.conversation(params[0], {
      limit: url.searchParams.get('limit'),
      before: url.searchParams.get('before'),
    });
    return conditionalJson(req, data);
  }

  return [
    { method: "POST", pattern: /^\/v1\/sessions\/(ses_[0-9a-f]{16})\/interrupt$/, auth: true, scope: "sessions:write", idempotent: true, handler: async ({ params }) => { const result = await sessions.interruptSession(params[0]); const data = sessions.view(result.session); const idempotencyData = Array.isArray(data?.dropped) ? { ...data, dropped: data.dropped.map(({ text: _t, ...rest }) => rest) } : data; return { status: 200, data, idempotencyData }; } },
    { method: 'GET', pattern: /^\/v1\/sessions\/(ses_[0-9a-f]{16})\/images\/([0-9a-f]{64})$/, auth: true, scope: 'sessions:read', handler: async ({ params }) => ({ status: 200, data: sessions.image(params[0], params[1]) }) },
    // `?path=` is a file a reply named; the service holds the boundary.
    { method: 'GET', pattern: /^\/v1\/sessions\/(ses_[0-9a-f]{16})\/files$/, auth: true, scope: 'sessions:read', handler: async ({ params, req }) => ({ status: 200, data: await sessions.file(params[0], new URL(req.url ?? '/', 'http://127.0.0.1').searchParams.get('path') ?? '') }) },
    { method: 'GET', pattern: /^\/v1\/sessions\/(ses_[0-9a-f]{16})\/decision$/, auth: true, scope: 'sessions:read', handler: decision },
    { method: 'POST', pattern: /^\/v1\/sessions\/(ses_[0-9a-f]{16})\/reply$/, auth: true, scope: 'sessions:write', idempotent: true, handler: reply },
    { method: 'POST', pattern: /^\/v1\/sessions\/(ses_[0-9a-f]{16})\/quick-reply$/, auth: true, scope: 'sessions:write', idempotent: true, handler: async ({ params, rawBody }) => ({ status: 200, data: await sessions.quickReply({ id: params[0], body: parseObjectBody(rawBody) }) }) },
    { method: 'GET', path: '/v1/sessions', auth: true, scope: 'sessions:read', handler: list },
    // Separate from list ETags: a review can start/finish without a row change.
    { method: 'GET', path: '/v1/sessions/reviewer', auth: true, scope: 'sessions:read',
      handler: async ({ req }) => {
        const [reviewer, retained] = await Promise.all([readReviewerStatus(supervisorFile, now), retainedUsage?.()]);
        let ultra2 = retained ?? null;
        let sessionAccountCounts = null;
        try {
          const counts = {};
          for (const record of sessions.visibleRecords?.() ?? []) {
            if (!record || record.archivedAt || record.daemonArchivedAt) continue;
            if (['closed', 'stopped', 'retired'].includes(record.phase)) continue;
            const raw = typeof record.account === 'string' ? record.account.trim() : '';
            if (!raw) continue;
            const account = raw === 'ultra' ? 'ultra1' : raw;
            if (!['ultra1', 'ultra2', 'sub4'].includes(account)) continue;
            counts[account] = (counts[account] ?? 0) + 1;
          }
          sessionAccountCounts = counts;
        } catch { sessionAccountCounts = {}; }
        const colabSnapshot = await readColabStatus().catch(() => null);
        const pools = readGooglePools
          ? await readGooglePools({ sessionAccountCounts, colabSnapshot, retainedUltra2: ultra2 }).catch(() => null)
          : null;
        const colabUltra2 = pools?.colab?.accounts?.ultra2 ?? null;
        if (!ultra2 && colabUltra2 && colabUltra2.active != null && colabUltra2.limit != null
          && colabUltra2.balance != null && colabUltra2.rate != null) {
          const observedMs = Date.parse(colabUltra2.updatedAt ?? '');
          ultra2 = {
            active: colabUltra2.active,
            limit: colabUltra2.limit,
            balance: colabUltra2.balance,
            rate: colabUltra2.rate,
            observedAt: Number.isFinite(observedMs) ? observedMs : now(),
          };
        }
        let reviews = [];
        if (reviewerState) {
          try {
            const snap = reviewerState.snapshot?.(await activeReviewVersions(supervisorFile, now)) ?? null;
            if (snap) {
              const records = sessions.visibleRecords?.() ?? [];
              const decorated = sessions.views(records).map((item) => decorate(item, snap));
              reviews = snap.listReviews(decorated, 8);
            }
          } catch { reviews = []; }
        }
        const payload = {
          ...reviewer,
          ...(ultra2 ? { ultra2 } : {}),
          ...(pools && includeGooglePools ? { googlePools: pools } : {}),
          ...(pools && includeGooglePools && pools.compute ? { compute: pools.compute } : {}),
          ...(reviews.length ? { reviews } : {}),
        };
        return conditionalJson(req, payload, { etag: reviewerResponseEtag(payload) });
      } },
    // Separate from list ETags: Dots seat activity changes independently of session rows.
    { method: 'GET', path: '/v1/sessions/dots', auth: true, scope: 'sessions:read',
      handler: async ({ req }) => {
        const data = await readDotsActivity();
        return conditionalJson(req, data, { etag: dotsActivityEtag(data) });
      } },
    // Separate from list ETags: live build environment lanes change independently of session rows.
    { method: 'GET', path: '/v1/sessions/build-env', auth: true, scope: 'sessions:read',
      handler: async ({ req }) => {
        const data = await readBuildEnv();
        return conditionalJson(req, data, { etag: buildEnvEtag(data) });
      } },
    // Separate from list ETags: live Colab allocation state changes independently of session rows.
    { method: 'GET', path: '/v1/sessions/colab', auth: true, scope: 'sessions:read',
      handler: async ({ req }) => {
        const data = await readColabStatus();
        return conditionalJson(req, data, { etag: colabStatusEtag(data) });
      } },
    // The delegation path could not be started at all (wrapper missing, spawn
    // refused, its state lock is busy, or its caller check timed out before any write), so nothing
    // ran: the same request and key may run again. Without the release a
    // create that met a busy Mac stayed "outcome unknown" for good.
    // A create that never finished (a timeout, a restart) is also run again
    // under the same key: the requestId in its body is deduplicated by the
    // session store and by the delegation path, so a second run returns the
    // same session rather than starting another.
    { method: 'POST', path: '/v1/sessions', auth: true, scope: 'sessions:write', idempotent: true, handler: create,
      bodyLimit: 6 * 1024 * 1024, // Four MiB of first-turn pictures, base64-encoded, plus the request.
      // A refusal (4xx: invalid choice, exhausted lane) or a delegation failure frees the key so the
      // app's retry runs again instead of meeting 409 idempotency_key_in_flight for a minute; the
      // requestId dedupe above keeps a re-run from starting a second session.
      releaseOnError: (error) => !['creation_outcome_unknown', 'request_id_conflict'].includes(error?.code) &&
        ((error?.status >= 400 && error?.status < 500) ||
          ['delegation_unavailable', 'delegation_busy', 'delegation_failed', 'engine_draining', 'paseo_unavailable'].includes(error?.code)), resumeUnresolved: true },
    { method: 'GET', pattern: /^\/v1\/sessions\/(ses_[0-9a-f]{16})$/, auth: true, scope: 'sessions:read', handler: detail },
    { method: 'PATCH', pattern: /^\/v1\/sessions\/(ses_[0-9a-f]{16})$/, auth: true, scope: 'sessions:write', idempotent: true, handler: update },
    { method: 'GET', path: '/v1/session-options', auth: true, scope: 'sessions:read', handler: options },
    { method: 'GET', pattern: /^\/v1\/sessions\/(ses_[0-9a-f]{16})\/initial-instruction$/, auth: true, scope: 'sessions:read', handler: initialInstruction },
    { method: 'GET', pattern: /^\/v1\/sessions\/(ses_[0-9a-f]{16})\/conversation$/, auth: true, scope: 'sessions:read', handler: conversation },
    {
      method: 'GET',
      pattern: /^\/v1\/sessions\/(ses_[0-9a-f]{16})\/events$/,
      auth: true,
      scope: 'sessions:read',
      handler: events,
    },
    {
      method: 'GET',
      pattern: /^\/v1\/sessions\/(ses_[0-9a-f]{16})\/artifacts$/,
      auth: true,
      scope: 'sessions:read',
      handler: artifacts,
    },
    {
      method: 'POST',
      pattern: /^\/v1\/sessions\/(ses_[0-9a-f]{16})\/messages$/,
      auth: true,
      scope: 'sessions:write',
      idempotent: true,
      bodyLimit: 6 * 1024 * 1024,
      handler: send,
      // A send that never finished (the engine dropped mid-call, a restart) is
      // run again under the same key: the outbox row and the engine's seen
      // message ids keep it to one delivery. Definite no-write 4xx refusals
      // release the key immediately.
      releaseOnError: (error) => !['send_outcome_unknown', 'message_id_conflict', 'idempotency_key_in_flight',
        'idempotency_outcome_unknown', 'idempotency_key_conflict'].includes(error?.code)
        && error?.status >= 400 && error?.status < 500,
      resumeUnresolved: true,
    },
    // Take back a held (queued or failed) follow-up; its text comes back for the draft.
    { method: 'DELETE', pattern: /^\/v1\/sessions\/(ses_[0-9a-f]{16})\/queue\/([A-Za-z0-9_.:-]{1,200})$/, auth: true, scope: 'sessions:write', idempotent: true,
      handler: async ({ params }) => { const result = sessions.withdrawQueued(params[0], params[1]); return { status: 200, data: { session: decorate(sessions.view(result.session)), text: result.text } }; } },
    {
      method: 'POST',
      pattern: /^\/v1\/sessions\/(ses_[0-9a-f]{16})\/stop$/,
      auth: true,
      scope: 'sessions:write',
      idempotent: true,
      handler: stop,
    },
    {
      method: 'POST',
      pattern: /^\/v1\/sessions\/(ses_[0-9a-f]{16})\/resume$/,
      auth: true,
      scope: 'sessions:write',
      idempotent: true,
      handler: resume,
      releaseOnError: (error) => !['creation_outcome_unknown', 'request_id_conflict'].includes(error?.code) &&
        ((error?.status >= 400 && error?.status < 500) ||
          ['delegation_unavailable', 'delegation_busy', 'delegation_failed', 'engine_draining', 'paseo_unavailable'].includes(error?.code)),
      resumeUnresolved: true,
    },
  ];
}
