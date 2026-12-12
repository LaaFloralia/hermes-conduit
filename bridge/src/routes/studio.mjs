import { randomUUID } from 'node:crypto';
import { pipeline } from 'node:stream/promises';
import { Transform } from 'node:stream';
import { createLastGood, createReadCache } from '../cache.mjs';
import { BridgeError } from '../errors.mjs';
import { createStudioBackend } from '../studio/backend.mjs';
import { createStudioQueue } from '../studio/queue.mjs';
import { parseBody, validateAction, validateRequest, validateReview } from '../studio/validation.mjs';
import { conditionalJson, etagForJson } from './etag.mjs';

const UUID = '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}';
const mediaPattern = /^\/v1\/studio\/media\/([a-zA-Z0-9-]{1,100})\/([a-f0-9]{64}\.(?:jpg|png|webp|mp4|mp3|glb|pdf|usdz))$/;
const requestPattern = new RegExp(`^/v1/studio/requests/(${UUID})$`);
const projectPattern = /^\/v1\/studio\/projects\/([a-zA-Z0-9-]{1,100})$/;
const MEDIA_TYPES = { jpg: 'image/jpeg', png: 'image/png', webp: 'image/webp', mp4: 'video/mp4', mp3: 'audio/mpeg', glb: 'model/gltf-binary', pdf: 'application/pdf', usdz: 'model/vnd.usdz+zip' };
const MIB = 1024 * 1024;

// Curated, secret-free Japanese Atelier status messages authored by Astrantia.
// Any unrecognized failure text (for example from older builds or raw provider
// diagnostics) is replaced with ATELIER_FALLBACK_FAILURE_TEXT.
const ATELIER_PUBLIC_FAILURE_TEXTS = new Set([
  '生成枠または利用制限に達しました。時間をおいて確認してください',
  'MacのAstrantiaにChrome・アクセシビリティ権限がありません。Colab Ultraを選ぶか、Macで権限を確認してください',
  'Chromeの生成画面を利用できません。Macで接続を確認してください',
  '画像を生成できませんでした（テキスト応答のみ）。被写体や雰囲気を具体的に書くと生成しやすくなります',
  '生成ポリシーによりこの内容は画像化できませんでした。表現を変えてお試しください',
  'Macの空き容量が不足しているためColab生成を開始できません。空き容量を確保してからお試しください',
  'Colabを利用できません。Macで接続と計算環境を確認してください',
  '生成の確認がタイムアウトしました',
  '有料API不使用を確認できなかったため、素材を取り込みませんでした',
  '制作に失敗しました。Macで実行状況を確認してください',
  'この作品の画像または動画を選んでください',
  '画像は2K・4K、動画は4K・8Kを選んでください',
  '制作を停止しました',
  'Colab計算の終了を確認しました',
  '停止を要求しましたが、Colab計算の終了を確認できません。Macで確認してください',
  'Mac側の実行が中断しました。保存済みの作品と実行状況を確認してください',
  '依頼の開始を5分間確認できなかったため停止しました',
]);
const ATELIER_FALLBACK_FAILURE_TEXT = '制作を完了できませんでした。再試行する前にMacのAstrantiaで保存済みの出力を確認してください。';

// Older Astrantia builds can put arbitrary provider diagnostics in a report.
// Forward only allowlisted curated Atelier failure messages and job ordering fields.
function publicRecord(record) {
  if (!record?.request?.generate || !record.report) return record;
  const { id, bootId, sequence, status, revision } = record.report;
  const phase = record.status === 'running' && status === 'running' &&
    record.report.text === '検証済みの素材を取り込んでいます' ? 'importing' : undefined;
  let text = '';
  if (record.status === 'failed' || record.status === 'interrupted' || record.status === 'stopped') {
    if (typeof record.report.text === 'string' && ATELIER_PUBLIC_FAILURE_TEXTS.has(record.report.text)) {
      text = record.report.text;
    } else if (record.status === 'failed' || record.status === 'interrupted') {
      text = ATELIER_FALLBACK_FAILURE_TEXT;
    }
  }
  return { ...record, report: { id, bootId, sequence, status, revision, text, approvals: [], ...(phase ? { phase } : {}) } };
}

function validateAnswer(action, record) {
  const approval = record?.report?.approvals?.find((item) => item.id === action.approvalId);
  if (!approval || record.status !== 'approval') throw new BridgeError(409, 'studio_approval_changed', 'The question is no longer current');
  if (!approval.supported) throw new BridgeError(409, 'studio_approval_on_mac', 'This question must be handled on the Mac');
  if (action.persist && !approval.allowSession) throw new BridgeError(400, 'studio_payload_invalid', 'This question does not permit session persistence');
  const fields = Array.isArray(approval.fields) ? approval.fields : [];
  if (Object.keys(action.content).some((name) => !fields.some((field) => field.name === name))) {
    throw new BridgeError(400, 'studio_payload_invalid', 'Unknown question field');
  }
  if (!action.accept) return;
  for (const field of fields) {
    const value = action.content[field.name];
    if (value === undefined || value === '') {
      if (field.required) throw new BridgeError(400, 'studio_payload_invalid', 'A required answer is missing');
      continue;
    }
    const valid = (field.type === 'string' && typeof value === 'string') ||
      (field.type === 'number' && typeof value === 'number' && Number.isFinite(value)) ||
      (field.type === 'integer' && Number.isSafeInteger(value)) ||
      (field.type === 'boolean' && typeof value === 'boolean');
    if (!valid || (Array.isArray(field.options) && !field.options.includes(String(value)))) {
      throw new BridgeError(400, 'studio_payload_invalid', 'Answer does not match the question');
    }
  }
}

// Strip per-read/heartbeat timestamps that move on every Studio poll without
// changing anything rendered in Hortensia (parity with LAAStudioSnapshot.sameContent).
function stableAtelierForEtag(atelier) {
  if (!atelier || typeof atelier !== 'object' || Array.isArray(atelier)) return atelier;
  const next = { ...atelier };
  if (Array.isArray(atelier.providers)) {
    next.providers = atelier.providers.map((provider) => {
      if (!provider || typeof provider !== 'object' || Array.isArray(provider)) return provider;
      const { checkedAt: _checkedAt, ...stableProvider } = provider;
      return stableProvider;
    });
  }
  if (Array.isArray(atelier.media)) {
    next.media = atelier.media.map((item) => {
      if (!item || typeof item !== 'object' || Array.isArray(item) || !Array.isArray(item.engines)) return item;
      return {
        ...item,
        engines: item.engines.map((engine) => {
          if (!engine || typeof engine !== 'object' || Array.isArray(engine)) return engine;
          const { checkedAt: _checkedAt, cost, ...stableEngine } = engine;
          if (cost && typeof cost === 'object' && !Array.isArray(cost)) {
            const { balanceAt: _balanceAt, ...stableCost } = cost;
            return { ...stableEngine, cost: stableCost };
          }
          return cost === undefined ? stableEngine : { ...stableEngine, cost };
        }),
      };
    });
  }
  return next;
}

export function studioSnapshotEtag(data) {
  if (!data || typeof data !== 'object' || Array.isArray(data)) return etagForJson(data);
  const { fetchedAt: _fetchedAt, lastSeen: _lastSeen, atelier, ...rest } = data;
  const stable = atelier === undefined ? rest : { ...rest, atelier: stableAtelierForEtag(atelier) };
  return etagForJson(stable);
}

export function studioRoutes({ store, backend = createStudioBackend(), now = () => Date.now(),
  queueIntervalMs = 30_000, notify = null, atelierPollMs = 15_000, snapshotFreshMs = 0, registerCleanup } = {}) {
  const queue = createStudioQueue({ store, backend, now, intervalMs: queueIntervalMs, registerCleanup });
  // Reads must not wait on a slow or absent Studio: the last good answer is
  // served with `fetchedAt`, and one refresh runs behind it.
  const snapshots = createReadCache({ read: () => backend.snapshot(), freshMs: snapshotFreshMs, waitMs: 3500, cooldownMs: 5000, now });
  const catalogs = createLastGood({ now });
  const iso = (ms) => new Date(ms).toISOString();

  // Track active Atelier requests so completion fires one allowlisted `atelier.completed` push.
  const ACTIVE_ATELIER_STATUSES = new Set(['bridge_waiting', 'accepted', 'running', 'importing']);
  const DONE_ATELIER_STATUSES = new Set(['completed', 'done']);
  const TERMINAL_ATELIER_STATUSES = new Set(['completed', 'done', 'failed', 'stopped', 'interrupted', 'expired']);
  const trackedAtelier = new Map();
  let atelierTimer = null;

  function ensureAtelierPolling() {
    if (!notify || atelierTimer || trackedAtelier.size === 0) return;
    atelierTimer = setInterval(async () => {
      if (trackedAtelier.size === 0) {
        clearInterval(atelierTimer);
        atelierTimer = null;
        return;
      }
      try {
        const snap = await backend.snapshot();
        if (Array.isArray(snap?.requests)) observeAtelierRecords(snap.requests);
      } catch { /* retry on next tick */ }
    }, atelierPollMs);
    atelierTimer.unref();
  }

  registerCleanup?.(() => {
    if (atelierTimer) {
      clearInterval(atelierTimer);
      atelierTimer = null;
    }
  });

  function atelierLabel(record) {
    const prompt = typeof record?.request?.prompt === 'string' ? record.request.prompt.trim() : '';
    if (!prompt) return 'Atelierの制作依頼が完成しました。';
    const clean = prompt.replace(/\s+/gu, ' ');
    return clean.length > 80 ? `${clean.slice(0, 79)}…` : clean;
  }

  function observeAtelierRecords(records) {
    if (!notify || !Array.isArray(records)) return;
    for (const entry of records) {
      const id = entry?.request?.id;
      if (typeof id !== 'string' || !id) continue;
      const isAtelier = Boolean(entry?.request?.fromAtelier || entry?.request?.generate);
      if (!isAtelier) continue;
      if (ACTIVE_ATELIER_STATUSES.has(entry.status)) {
        if (!trackedAtelier.has(id)) {
          trackedAtelier.set(id, { body: atelierLabel(entry) });
        }
      } else if (DONE_ATELIER_STATUSES.has(entry.status) && trackedAtelier.has(id)) {
        const meta = trackedAtelier.get(id);
        trackedAtelier.delete(id);
        Promise.resolve(notify({
          kind: 'atelier.completed',
          title: 'Atelier依頼が完成しました',
          body: meta?.body || atelierLabel(entry),
          deepLink: 'laa://assets',
          dedupeKey: `atelier.completed:${id}`,
        })).catch(() => {});
      } else if (TERMINAL_ATELIER_STATUSES.has(entry.status)) {
        trackedAtelier.delete(id);
      }
    }
    if (trackedAtelier.size > 0) ensureAtelierPolling();
    else if (atelierTimer) { clearInterval(atelierTimer); atelierTimer = null; }
  }

  async function snapshot({ req, device }) {
    const { value, fetchedAt, stale, error } = await snapshots.get();
    // The first answer decides the shape; a cached one is marked, never reshaped.
    const pending = queue.all(device.id);
    if (fetchedAt === null && pending.length) {
      const data = { online: false, accepting: false, projects: [], principles: [], requests: pending };
      return conditionalJson(req, data, { etag: studioSnapshotEtag(data) });
    }
    if (fetchedAt === null) throw new BridgeError(503, 'studio_not_connected', 'Studio is not connected on the Mac', { retryable: true });
    if (value === null || typeof value !== 'object' || Array.isArray(value)) {
      throw new BridgeError(502, 'studio_response_invalid', 'Studio returned an invalid snapshot');
    }
    const remote = Array.isArray(value.requests) ? value.requests : [];
    observeAtelierRecords([...pending, ...remote]);
    const ids = new Set(pending.map((entry) => entry.request.id));
    const requests = [...pending, ...remote.filter((entry) => !ids.has(entry?.request?.id)).map(publicRecord)];
    const offline = stale && error?.code === 'studio_not_connected';
    const data = { ...value, requests, ...(offline ? { online: false, accepting: false } : {}),
      fetchedAt: iso(fetchedAt), ...(stale ? { stale: true } : {}) };
    return conditionalJson(req, data, { etag: studioSnapshotEtag(data) });
  }
  async function catalog({ req, res, requestId }) {
    const ifNoneMatch = req.headers['if-none-match'];
    if (ifNoneMatch !== undefined && (typeof ifNoneMatch !== 'string' || ifNoneMatch.length > 1024)) {
      throw new BridgeError(400, 'studio_payload_invalid', 'Invalid If-None-Match header');
    }
    let result;
    try { result = await backend.catalog(ifNoneMatch); }
    catch (error) {
      const cached = catalogs.fallback(error);
      return { status: 200, data: { ...cached.value.data, fetchedAt: iso(cached.fetchedAt), stale: true }, headers: { etag: cached.value.etag } };
    }
    if (typeof result.etag !== 'string' || !result.etag || result.etag.length > 1024 ||
        (result.status === 304 ? !ifNoneMatch : result.status !== 200)) {
      throw new BridgeError(502, 'studio_response_invalid', 'Studio returned an invalid catalog response');
    }
    const headers = { etag: result.etag };
    if (result.status === 304) {
      res.writeHead(304, { 'cache-control': 'no-store', 'x-content-type-options': 'nosniff', 'x-request-id': requestId, ...headers });
      res.end();
      return;
    }
    catalogs.accept({ data: result.data, etag: result.etag });
    const { fetchedAt } = catalogs.peek();
    return { status: 200, data: { ...result.data, fetchedAt: iso(fetchedAt) }, headers };
  }
  async function project({ params }) { return { status: 200, data: await backend.project(params[0]) }; }
  async function review({ rawBody }) {
    const result = await backend.review(validateReview(parseBody(rawBody)));
    if (result.status !== 200 && result.status !== 201) {
      throw new BridgeError(502, 'studio_response_invalid', 'Studio returned an invalid review response');
    }
    snapshots.invalidate();
    return result;
  }
  async function getRequest({ params, device }) {
    return { status: 200, data: publicRecord(queue.get(params[0], device.id) ?? await backend.getRequest(params[0])) };
  }
  async function createRequest({ rawBody, device }) {
    const body = validateRequest(parseBody(rawBody));
    const queued = queue.replay(body, device.id);
    if (queued) {
      observeAtelierRecords([queued]);
      return { status: 202, data: queued };
    }
    try {
      const created = publicRecord(await backend.createRequest(body));
      observeAtelierRecords([created]);
      snapshots.invalidate();
      return { status: 202, data: created };
    } catch (error) {
      if (error instanceof BridgeError && error.status === 409 && error.code === 'studio_work_busy') {
        try {
          const enqueued = queue.enqueue(body, device.id);
          observeAtelierRecords([enqueued]);
          snapshots.invalidate();
          return { status: 202, data: enqueued };
        }
        catch (queueError) {
          if (queueError instanceof BridgeError) throw queueError;
          throw new BridgeError(503, 'studio_queue_unavailable', 'Bridge could not save the request queue');
        }
      }
      throw error;
    }
  }
  async function replayRequest({ rawBody, device }) {
    // A replay confirms the original mutation but must report current state.
    const body = validateRequest(parseBody(rawBody));
    try { return publicRecord(queue.replay(body, device.id) ?? await backend.getRequest(body.id)); }
    catch (error) {
      if (error instanceof BridgeError && error.code === 'studio_not_connected') {
        throw new BridgeError(503, error.code, 'The request was accepted earlier, but its current status is unavailable; check it with GET when Studio reconnects', { retryable: true });
      }
      throw error;
    }
  }
  async function action({ rawBody, device }) {
    const body = validateAction(parseBody(rawBody));
    if (body.action === 'stop') {
      const stopped = queue.stop(body.id, device.id);
      if (stopped) {
        snapshots.invalidate();
        return { status: 200, data: stopped };
      }
    }
    if (body.action === 'answer') validateAnswer(body, await backend.getRequest(body.id));
    const result = publicRecord(await backend.action(body));
    snapshots.invalidate();
    return { status: 200, data: result };
  }
  async function replayAction({ rawBody, device }) {
    const { id } = validateAction(parseBody(rawBody));
    try { return publicRecord(queue.get(id, device.id) ?? await backend.getRequest(id)); }
    catch (error) {
      if (error instanceof BridgeError && error.code === 'studio_not_connected') {
        throw new BridgeError(503, error.code, 'The action was accepted earlier, but its current status is unavailable; check it with GET when Studio reconnects', { retryable: true });
      }
      throw error;
    }
  }
  async function media({ req, res, requestId, params }) {
    const abort = new AbortController();
    const onClose = () => { if (!res.writableEnded) abort.abort(); };
    res.on('close', onClose);
    let upstream;
    try {
      upstream = await backend.media(`/api/studio/media/${params[0]}/${params[1]}`,
        { method: 'GET', range: req.headers.range, signal: abort.signal });
      const status = upstream.statusCode;
      if (status === 416) {
        const headers = { 'content-type': 'application/json', 'accept-ranges': 'bytes', 'cache-control': 'no-store', 'x-request-id': requestId };
        if (upstream.headers['content-range']) headers['content-range'] = upstream.headers['content-range'];
        upstream.resume();
        res.writeHead(416, headers); res.end(JSON.stringify({ error: { code: 'range_not_satisfiable', message: 'Requested range is outside the media', retryable: false }, requestId }));
        return;
      }
      if (status !== 200 && status !== 206) {
        upstream.resume();
        throw new BridgeError(status === 404 ? 404 : 503, status === 404 ? 'studio_media_not_found' : 'studio_not_connected', 'Studio media is unavailable');
      }
      const lengthHeader = upstream.headers['content-length'];
      const length = typeof lengthHeader === 'string' && /^\d+$/.test(lengthHeader) ? Number(lengthHeader) : NaN;
      const contentRange = upstream.headers['content-range'];
      const totalMatch = typeof contentRange === 'string' ? /^bytes (\d+)-(\d+)\/(\d+)$/.exec(contentRange) : null;
      const total = status === 206 && totalMatch ? Number(totalMatch[3]) : length;
      const start = totalMatch ? Number(totalMatch[1]) : 0;
      const end = totalMatch ? Number(totalMatch[2]) : 0;
      const extension = params[1].split('.').pop();
      // Converted audio/video previews may be larger than the original limit.
      const maxMedia = (extension === 'mp4' || extension === 'mp3' ? 256 : 128) * MIB;
      const contentType = String(upstream.headers['content-type'] ?? '').split(';', 1)[0].trim().toLowerCase();
      if (!Number.isSafeInteger(length) || length < 0 || !Number.isSafeInteger(total) || total > maxMedia ||
          contentType !== MEDIA_TYPES[extension] ||
          (status === 200 && contentRange !== undefined) ||
          (status === 206 && (!totalMatch || !Number.isSafeInteger(start) || !Number.isSafeInteger(end) ||
            end < start || end >= total || end - start + 1 !== length))) {
        upstream.destroy(); throw new BridgeError(502, 'studio_media_invalid', 'Studio media exceeds the limit or has invalid headers');
      }
      const headers = { 'cache-control': 'no-store', 'x-content-type-options': 'nosniff', 'x-request-id': requestId };
      for (const name of ['content-type', 'content-length', 'content-range', 'accept-ranges', 'etag', 'last-modified']) {
        if (upstream.headers[name] !== undefined) headers[name] = upstream.headers[name];
      }
      res.writeHead(status, headers);
      if (req.method === 'HEAD') { upstream.destroy(); res.end(); return; }
      let bytes = 0;
      const bounded = new Transform({ transform(chunk, _encoding, done) {
        bytes += chunk.length;
        done(bytes > length ? new Error('media length exceeded') : null, chunk);
      } });
      await pipeline(upstream, bounded, res, { signal: abort.signal });
    } catch (error) {
      if (res.headersSent) { if (!res.writableEnded) res.destroy(); return; }
      if (error?.name === 'AbortError') return;
      throw error;
    } finally { res.off('close', onClose); }
  }
  return [
    { method: 'GET', path: '/v1/studio/snapshot', auth: true, scope: 'studio:read', handler: snapshot },
    { method: 'GET', path: '/v1/studio/catalog', auth: true, scope: 'studio:read', handler: catalog },
    { method: 'GET', pattern: projectPattern, auth: true, scope: 'studio:read', handler: project },
    { method: 'POST', path: '/v1/studio/reviews', auth: true, scope: 'studio:request', idempotent: true, bodyLimit: 1024 * 1024,
      handler: review, replayStatus: 200, releaseOnError: (error) => error.status === 400 && error.code === 'studio_payload_invalid' },
    { method: 'GET', path: '/v1/studio/request-id', auth: true, scope: 'studio:request', handler: () => ({ status: 200, data: { id: randomUUID() } }) },
    { method: 'GET', pattern: requestPattern, auth: true, scope: 'studio:read', handler: getRequest },
    { method: 'POST', path: '/v1/studio/requests', auth: true, scope: 'studio:request', idempotent: true, bodyLimit: 1024 * 1024, handler: createRequest, replay: replayRequest,
      releaseOnError: (error) => error.code === 'studio_queue_full' },
    { method: 'POST', path: '/v1/studio/action', auth: true, scope: 'studio:request', idempotent: true, bodyLimit: 1024 * 1024, handler: action, replay: replayAction,
      releaseOnError: (error) => error.code === 'studio_queue_dispatching' },
    { method: 'GET', pattern: mediaPattern, auth: true, scope: 'studio:read', handler: media },
    { method: 'HEAD', pattern: mediaPattern, auth: true, scope: 'studio:read', handler: media },
  ];
}
