// LAA official Work BGM catalog & authenticated audio track streaming.
//
// Serves mastered focus BGM tracks described by `bgm-manifest.json` from the
// local Bridge data directory (`~/.local/share/laa-bridge/work-bgm` by default,
// with optional `LAA_WORK_BGM_DIR` override and auto-ingest fallback).
// Only tracks declared in the manifest whose resolved file stays strictly inside
// the manifest directory are served. Supports ETag/304 and HTTP byte Ranges so
// iPhone and Mac clients can cache locally and stream reliably.

import { createHash } from 'node:crypto';
import { createReadStream, existsSync, readFileSync, realpathSync, statSync } from 'node:fs';
import { homedir } from 'node:os';
import { extname, join, resolve, sep } from 'node:path';
import { BridgeError, badRequest } from '../errors.mjs';

const MANIFEST_PATH = '/v1/bgm/manifest';
const TRACK_PATTERN = /^\/v1\/bgm\/tracks\/([^/]+)$/;
const TRACK_ID_RE = /^[a-z0-9][a-z0-9._-]{0,79}$/;
const DEFAULT_GAIN_DB = -2.0;

const CONTENT_TYPES = {
  '.m4a': 'audio/mp4',
  '.mp4': 'audio/mp4',
  '.wav': 'audio/wav',
  '.mp3': 'audio/mpeg',
};

function defaultCandidateDirs() {
  const dirs = [];
  if (process.env.LAA_WORK_BGM_DIR) {
    dirs.push(process.env.LAA_WORK_BGM_DIR);
  }
  dirs.push(join(homedir(), '.local', 'share', 'laa-bridge', 'work-bgm'));
  dirs.push(join(homedir(), 'work', 'astrantia-3d-ultra-20261217', 'work-bgm'));
  return dirs;
}

function safeResolveTrackFile(rootRealPath, relativeName) {
  if (typeof relativeName !== 'string' || relativeName.trim() === '') return null;
  if (relativeName.includes('\0') || relativeName.startsWith('/') || relativeName.startsWith('\\')) return null;
  const candidate = resolve(rootRealPath, relativeName);
  if (candidate !== rootRealPath && !candidate.startsWith(rootRealPath + sep)) return null;
  if (!existsSync(candidate)) return null;
  let realCandidate;
  try {
    realCandidate = realpathSync(candidate);
  } catch {
    return null;
  }
  if (realCandidate !== rootRealPath && !realCandidate.startsWith(rootRealPath + sep)) return null;
  let stat;
  try {
    stat = statSync(realCandidate);
  } catch {
    return null;
  }
  if (!stat.isFile() || stat.size <= 0) return null;
  const ext = extname(realCandidate).toLowerCase();
  const contentType = CONTENT_TYPES[ext];
  if (!contentType) return null;
  return { filePath: realCandidate, sizeBytes: stat.size, mtimeMs: stat.mtimeMs, contentType };
}

function normalizeNumber(value, fallback = null) {
  return typeof value === 'number' && Number.isFinite(value) ? value : fallback;
}

function parseSingleByteRange(header, size) {
  if (!header) return null;
  const trimmed = String(header).trim();
  const match = /^bytes=(\d*)-(\d*)$/.exec(trimmed);
  if (!match) return { invalid: true };
  const [, rawStart, rawEnd] = match;
  if (rawStart === '' && rawEnd === '') return { invalid: true };
  if (rawStart === '') {
    const suffix = Number(rawEnd);
    if (!Number.isInteger(suffix) || suffix <= 0) return { invalid: true };
    const start = Math.max(0, size - suffix);
    return { start, end: size - 1 };
  }
  const start = Number(rawStart);
  const end = rawEnd === '' ? size - 1 : Math.min(Number(rawEnd), size - 1);
  if (!Number.isInteger(start) || !Number.isInteger(end) || start < 0 || start >= size || end < start) {
    return { invalid: true };
  }
  return { start, end };
}

function loadManifestCatalog(candidateDirs) {
  for (const rawDir of candidateDirs) {
    if (!rawDir) continue;
    const manifestFile = join(rawDir, 'bgm-manifest.json');
    if (!existsSync(manifestFile)) continue;
    let rootRealPath;
    let rawBytes;
    let parsed;
    try {
      rootRealPath = realpathSync(rawDir);
      rawBytes = readFileSync(manifestFile);
      parsed = JSON.parse(rawBytes.toString('utf8'));
    } catch {
      continue;
    }
    if (!parsed || typeof parsed !== 'object' || !Array.isArray(parsed.tracks)) continue;

    const tracks = [];
    const byId = new Map();
    for (const rawTrack of parsed.tracks) {
      if (!rawTrack || typeof rawTrack !== 'object') continue;
      const id = typeof rawTrack.id === 'string' ? rawTrack.id.trim() : '';
      if (!TRACK_ID_RE.test(id) || byId.has(id)) continue;
      const category = typeof rawTrack.category === 'string' ? rawTrack.category : 'work-bgm';
      if (category !== 'work-bgm') continue;
      const files = rawTrack.files && typeof rawTrack.files === 'object' ? rawTrack.files : {};
      // Prefer lightweight M4A (256 kbps AAC) for iPhone & Mac streaming/caching; fall back to WAV.
      const resolved = safeResolveTrackFile(rootRealPath, files.m4a) ?? safeResolveTrackFile(rootRealPath, files.wav);
      if (!resolved) continue;
      const isM4a = resolved.contentType === 'audio/mp4';
      const metrics = rawTrack.metrics && typeof rawTrack.metrics === 'object' ? rawTrack.metrics : {};
      const sha256 = isM4a
        ? (typeof metrics.sha256M4a === 'string' ? metrics.sha256M4a : null)
        : (typeof metrics.sha256Wav === 'string' ? metrics.sha256Wav : null);
      const trackMeta = {
        id,
        title: typeof rawTrack.title === 'string' && rawTrack.title.trim() ? rawTrack.title.trim() : id,
        titleJa: typeof rawTrack.titleJa === 'string' && rawTrack.titleJa.trim() ? rawTrack.titleJa.trim() : null,
        category,
        style: typeof rawTrack.style === 'string' ? rawTrack.style : 'dopamine-focus',
        bpm: normalizeNumber(rawTrack.bpm),
        key: typeof rawTrack.key === 'string' ? rawTrack.key : null,
        mood: typeof rawTrack.mood === 'string' ? rawTrack.mood : null,
        useCase: typeof rawTrack.useCase === 'string' ? rawTrack.useCase : null,
        durationSec: normalizeNumber(metrics.durationSec),
        recommendedPlaybackGainDb: normalizeNumber(rawTrack.recommendedPlaybackGainDb, DEFAULT_GAIN_DB),
        loopRecommended: rawTrack.loopRecommended !== false,
        loopSeamType: typeof rawTrack.loopSeamType === 'string' ? rawTrack.loopSeamType : 'seamless_groove_loop',
        contentType: resolved.contentType,
        sizeBytes: resolved.sizeBytes,
        sha256,
        streamPath: `/v1/bgm/tracks/${id}`,
      };
      tracks.push(trackMeta);
      byId.set(id, {
        meta: trackMeta,
        filePath: resolved.filePath,
        etag: sha256
          ? `"${sha256.slice(0, 32)}"`
          : `"${createHash('sha256').update(`${id}:${resolved.sizeBytes}:${Math.trunc(resolved.mtimeMs)}`).digest('hex').slice(0, 32)}"`,
      });
    }

    const payload = {
      schema: typeof parsed.schema === 'string' ? parsed.schema : 'laa.hortensia.work-bgm-manifest.v1',
      generatedAtUtc: typeof parsed.generatedAtUtc === 'string' ? parsed.generatedAtUtc : null,
      tracks,
    };
    const etag = `"${createHash('sha256').update(JSON.stringify(payload)).digest('hex').slice(0, 32)}"`;
    return { payload, etag, byId };
  }

  const empty = {
    schema: 'laa.hortensia.work-bgm-manifest.v1',
    generatedAtUtc: null,
    tracks: [],
  };
  return {
    payload: empty,
    etag: `"${createHash('sha256').update(JSON.stringify(empty)).digest('hex').slice(0, 32)}"`,
    byId: new Map(),
  };
}

export function workBgmRoutes({ bgmDir = null, fallbackDirs = null } = {}) {
  function resolveDirs() {
    if (bgmDir) return [bgmDir, ...(fallbackDirs ?? [])];
    if (fallbackDirs) return fallbackDirs;
    return defaultCandidateDirs();
  }

  function getManifest({ req, res, requestId }) {
    const catalog = loadManifestCatalog(resolveDirs());
    if (req.headers['if-none-match'] === catalog.etag) {
      res.writeHead(304, {
        etag: catalog.etag,
        'cache-control': 'no-store',
        'x-content-type-options': 'nosniff',
        'x-request-id': requestId,
      });
      res.end();
      return undefined;
    }
    return {
      status: 200,
      data: catalog.payload,
      headers: { etag: catalog.etag },
    };
  }

  function getTrack({ req, res, params, requestId }) {
    const rawId = decodeURIComponent(params[0] ?? '');
    if (!TRACK_ID_RE.test(rawId)) {
      throw badRequest('track_id_invalid', 'track id is invalid');
    }
    const catalog = loadManifestCatalog(resolveDirs());
    const entry = catalog.byId.get(rawId);
    if (!entry) {
      throw new BridgeError(404, 'bgm_track_not_found', 'work BGM track not found');
    }

    if (req.headers['if-none-match'] === entry.etag && !req.headers.range) {
      res.writeHead(304, {
        etag: entry.etag,
        'cache-control': 'private, max-age=86400',
        'x-content-type-options': 'nosniff',
        'x-request-id': requestId,
      });
      res.end();
      return undefined;
    }

    const totalSize = entry.meta.sizeBytes;
    const range = parseSingleByteRange(req.headers.range, totalSize);
    if (range?.invalid) {
      res.writeHead(416, {
        'content-type': 'application/json; charset=utf-8',
        'content-range': `bytes */${totalSize}`,
        'accept-ranges': 'bytes',
        'cache-control': 'no-store',
        'x-content-type-options': 'nosniff',
        'x-request-id': requestId,
      });
      res.end(JSON.stringify({
        error: { code: 'range_not_satisfiable', message: 'Requested range is outside the audio track', retryable: false },
        requestId,
      }));
      return undefined;
    }

    const start = range ? range.start : 0;
    const end = range ? range.end : totalSize - 1;
    const contentLength = end - start + 1;
    const headers = {
      'content-type': entry.meta.contentType,
      'content-length': String(contentLength),
      'accept-ranges': 'bytes',
      etag: entry.etag,
      'cache-control': 'private, max-age=86400',
      'x-content-type-options': 'nosniff',
      'x-request-id': requestId,
    };
    if (range) {
      headers['content-range'] = `bytes ${start}-${end}/${totalSize}`;
    }

    res.writeHead(range ? 206 : 200, headers);
    const stream = createReadStream(entry.filePath, { start, end });
    const cleanup = () => {
      if (!stream.destroyed) stream.destroy();
    };
    res.on('close', cleanup);
    stream.on('error', () => {
      if (!res.writableEnded) res.destroy();
    });
    stream.pipe(res);
    return undefined;
  }

  return [
    { method: 'GET', path: MANIFEST_PATH, auth: true, scope: 'sessions:read', handler: getManifest },
    { method: 'GET', pattern: TRACK_PATTERN, auth: true, scope: 'sessions:read', handler: getTrack },
  ];
}
