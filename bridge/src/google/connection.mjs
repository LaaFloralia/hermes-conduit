// Google credentials (client_id, client_secret, refresh_token) are read at
// runtime from the owner's existing wrapper; they are never cached to disk,
// logged, or returned. Short-lived OAuth access tokens are cached in memory and
// in a mode-0600 file in the state directory so Bridge restarts avoid cold OAuth
// round-trips.
import { execFile } from 'node:child_process';
import { createHash } from 'node:crypto';
import { chmodSync, closeSync, mkdirSync, openSync, readFileSync, renameSync, writeSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { resolveStateDir } from '../config.mjs';
import { BridgeError } from '../errors.mjs';
import { assertTestStateDir, laneEnabled } from '../lane/guard.mjs';

export const DEFAULT_CREDENTIAL_HELPER = '/Users/laa/.config/laa/google-calendar-credential.sh';
const HELPER_TIMEOUT_MS = 10_000;
const HELPER_MAX_BUFFER = 16 * 1024;
const REQUEST_TIMEOUT_MS = 12_000;
const TOKEN_SKEW_MS = 60_000;

const failure = (code, message, retryable = false) => new BridgeError(503, code, message, { retryable });
const unavailable = () => failure('calendar_not_configured', 'Google Calendar credentials are unavailable');
const nonEmpty = (value) => (typeof value === 'string' && value.trim() !== '' ? value : null);
const invalidGrantError = (area) => failure(
  `${area}_invalid_grant`,
  `Google ${area === 'drive' ? 'Drive' : 'Calendar'} authorization expired or revoked (invalid_grant; re-authorize if Testing-mode 7-day expiry elapsed)`,
  false,
);

// Executes the helper directly: no shell, no arguments, bounded output. The
// helper's stdout is a secret and stderr is discarded, so neither can reach a
// log or an API error.
export function readCredentialViaHelper(
  helper = DEFAULT_CREDENTIAL_HELPER,
  { timeoutMs = HELPER_TIMEOUT_MS, execFileImpl = execFile } = {},
) {
  return new Promise((resolve, reject) => {
    execFileImpl(helper, [], { timeout: timeoutMs, maxBuffer: HELPER_MAX_BUFFER }, (error, stdout) => {
      if (error) {
        reject(unavailable());
        return;
      }
      let parsed;
      try {
        parsed = JSON.parse(stdout);
      } catch {
        reject(unavailable());
        return;
      }
      if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
        reject(unavailable());
        return;
      }
      resolve(parsed);
    });
  });
}

export function createGoogleConnection({
  env = process.env,
  fetchImpl = fetch,
  helper = DEFAULT_CREDENTIAL_HELPER,
  readCredential = () => readCredentialViaHelper(helper),
  now = Date.now,
  stateDir,
  tokenCacheFile,
  cacheKey,
} = {}) {
  let cachedToken = null;
  let pendingRefresh = null;
  let pendingCredential = null;

  const cacheFile = (() => {
    const resolvedKey = cacheKey !== undefined
      ? cacheKey
      : (helper === DEFAULT_CREDENTIAL_HELPER
        ? 'default'
        : `helper-${createHash('sha256').update(String(helper), 'utf8').digest('hex').slice(0, 12)}`);
    const safeKey = typeof resolvedKey === 'string' && /^[a-z0-9_-]{1,32}$/i.test(resolvedKey) ? resolvedKey : 'default';
    const filename = safeKey === 'default' ? 'google-token-cache.json' : `google-token-cache-${safeKey}.json`;
    if (typeof tokenCacheFile === 'string' && tokenCacheFile.trim() !== '') {
      const target = resolve(tokenCacheFile.trim());
      assertTestStateDir(dirname(target), env, [target]);
      return target;
    }
    if (typeof stateDir === 'string' && stateDir.trim() !== '') {
      const target = join(resolve(stateDir.trim()), filename);
      assertTestStateDir(dirname(target), env, [target]);
      return target;
    }
    if (nonEmpty(env.LAA_BRIDGE_STATE_DIR)) {
      const target = join(resolve(env.LAA_BRIDGE_STATE_DIR), filename);
      assertTestStateDir(dirname(target), env, [target]);
      return target;
    }
    if (process.env.NODE_TEST_CONTEXT === undefined && !laneEnabled(env)) {
      return join(resolveStateDir(env), filename);
    }
    return null;
  })();

  function sourceHash() {
    const envClientId = nonEmpty(env.LAA_GOOGLE_CALENDAR_CLIENT_ID);
    const envClientSecret = nonEmpty(env.LAA_GOOGLE_CALENDAR_CLIENT_SECRET);
    const envRefreshToken = nonEmpty(env.LAA_GOOGLE_CALENDAR_REFRESH_TOKEN);
    const calendarOverride = nonEmpty(env.LAA_GOOGLE_CALENDAR_ID) ?? '';
    const raw = (envClientId && envClientSecret && envRefreshToken)
      ? `env:${envClientId}\0${envRefreshToken}\0${calendarOverride}`
      : `helper:${helper}\0${calendarOverride}`;
    return createHash('sha256').update(raw, 'utf8').digest('hex');
  }

  function readDiskCache() {
    if (!cacheFile) return null;
    try {
      const parsed = JSON.parse(readFileSync(cacheFile, 'utf8'));
      if (!parsed || typeof parsed !== 'object' || parsed.schema !== 1 || parsed.sourceHash !== sourceHash()) return null;
      return parsed;
    } catch {
      return null;
    }
  }

  function writeDiskCache(update) {
    if (!cacheFile) return;
    try {
      const existing = readDiskCache() ?? { schema: 1, sourceHash: sourceHash(), shared: null, scoped: {} };
      const next = {
        schema: 1,
        sourceHash: sourceHash(),
        shared: existing.shared ?? null,
        scoped: existing.scoped && typeof existing.scoped === 'object' ? { ...existing.scoped } : {},
      };
      update(next);
      const dir = dirname(cacheFile);
      mkdirSync(dir, { recursive: true, mode: 0o700 });
      const tmp = `${cacheFile}.${process.pid}.${Math.random().toString(16).slice(2)}.tmp`;
      const fd = openSync(tmp, 'wx', 0o600);
      try {
        writeSync(fd, `${JSON.stringify(next)}\n`, 0, 'utf8');
      } finally {
        closeSync(fd);
      }
      renameSync(tmp, cacheFile);
      chmodSync(cacheFile, 0o600);
    } catch {
      // Disk token caching is strictly best-effort; never fail a Google call.
    }
  }

  function credential() {
    if (pendingCredential) return pendingCredential;
    pendingCredential = (async () => {
      try {
        const envClientId = nonEmpty(env.LAA_GOOGLE_CALENDAR_CLIENT_ID);
        const envClientSecret = nonEmpty(env.LAA_GOOGLE_CALENDAR_CLIENT_SECRET);
        const envRefreshToken = nonEmpty(env.LAA_GOOGLE_CALENDAR_REFRESH_TOKEN);
        let clientId;
        let clientSecret;
        let refreshToken;
        let helperCalendarId = null;
        if (envClientId && envClientSecret && envRefreshToken) {
          // Explicit test override; all three values must be present.
          clientId = envClientId;
          clientSecret = envClientSecret;
          refreshToken = envRefreshToken;
        } else {
          let value;
          try {
            value = await readCredential();
          } catch {
            throw unavailable();
          }
          if (!value || typeof value !== 'object' || Array.isArray(value)) throw unavailable();
          clientId = nonEmpty(value.client_id);
          clientSecret = nonEmpty(value.client_secret);
          refreshToken = nonEmpty(value.refresh_token);
          if (!clientId || !clientSecret || !refreshToken) throw unavailable();
          if (value.calendar_id != null && typeof value.calendar_id !== 'string') throw unavailable();
          helperCalendarId = nonEmpty(value.calendar_id);
        }
        return {
          clientId,
          clientSecret,
          refreshToken,
          calendarId: nonEmpty(env.LAA_GOOGLE_CALENDAR_ID) ?? helperCalendarId ?? 'primary',
        };
      } finally {
        pendingCredential = null;
      }
    })();
    return pendingCredential;
  }

  const request = async (signal, url, options, area = 'calendar') => {
    try {
      return await fetchImpl(url, { ...options, signal, redirect: 'manual' });
    } catch {
      throw failure(`${area}_unavailable`, `Google ${area} could not be reached`, true);
    }
  };

  const json = async (response, area = 'calendar') => {
    try {
      return await response.json();
    } catch {
      throw failure(`${area}_invalid_response`, `Google ${area} returned an invalid response`, true);
    }
  };

  async function refresh() {
    const { clientId, clientSecret, refreshToken, calendarId } = await credential();
    const auth = await request(AbortSignal.timeout(REQUEST_TIMEOUT_MS), 'https://oauth2.googleapis.com/token', {
      method: 'POST', headers: { 'content-type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams({ client_id: clientId, client_secret: clientSecret,
        refresh_token: refreshToken, grant_type: 'refresh_token' }),
    });
    if (!auth.ok) {
      const errBody = auth.status < 500 && auth.status !== 429 ? await auth.json().catch(() => null) : null;
      if (errBody?.error === 'invalid_grant') throw invalidGrantError('calendar');
      throw failure(auth.status >= 500 || auth.status === 429 ? 'calendar_unavailable' : 'calendar_auth_required',
        'Google Calendar authorization could not be refreshed', auth.status >= 500 || auth.status === 429);
    }
    const token = await json(auth);
    if (typeof token?.access_token !== 'string' || !token.access_token) {
      throw failure('calendar_invalid_response', 'Google Calendar returned an invalid response');
    }
    const expiresIn = Number(token.expires_in);
    const lifetimeMs = Number.isFinite(expiresIn) && expiresIn > 0 ? expiresIn * 1000 : 300_000;
    cachedToken = {
      value: token.access_token,
      calendarId,
      expiresAt: now() + Math.max(0, lifetimeMs - TOKEN_SKEW_MS),
    };
    writeDiskCache((data) => { data.shared = cachedToken; });
    return cachedToken;
  }

  function triggerBackgroundSharedRefresh() {
    if (laneEnabled(env) || process.env.NODE_TEST_CONTEXT !== undefined) return;
    if (pendingRefresh) return;
    pendingRefresh = refresh().catch(() => null).finally(() => {
      pendingRefresh = null;
    });
  }

  function sharedAccessToken() {
    const refreshAheadMs = 10 * 60_000;
    if (cachedToken && now() < cachedToken.expiresAt) {
      if (now() + refreshAheadMs >= cachedToken.expiresAt) triggerBackgroundSharedRefresh();
      return Promise.resolve(cachedToken);
    }
    const disk = readDiskCache()?.shared;
    if (disk && typeof disk.value === 'string' && disk.value && Number.isFinite(disk.expiresAt) && now() < disk.expiresAt) {
      cachedToken = { value: disk.value, calendarId: nonEmpty(disk.calendarId) ?? 'primary', expiresAt: disk.expiresAt };
      if (now() + refreshAheadMs >= cachedToken.expiresAt) triggerBackgroundSharedRefresh();
      return Promise.resolve(cachedToken);
    }
    if (!pendingRefresh) {
      pendingRefresh = (async () => {
        try {
          return await refresh();
        } finally {
          pendingRefresh = null;
        }
      })();
    }
    return pendingRefresh;
  }

  // A token narrowed to one scope, for a client that talks to Google itself
  // (Drive playback). Google issues it from the same refresh token only when
  // that scope was granted; anything wider than the one scope is refused.
  const scopedTokens = new Map();
  const pendingScoped = new Map();
  async function refreshScoped(scope) {
    const { clientId, clientSecret, refreshToken } = await credential();
    const auth = await request(AbortSignal.timeout(REQUEST_TIMEOUT_MS), 'https://oauth2.googleapis.com/token', {
      method: 'POST', headers: { 'content-type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams({ client_id: clientId, client_secret: clientSecret,
        refresh_token: refreshToken, grant_type: 'refresh_token', scope }),
    }, 'drive');
    if (!auth.ok) {
      const errBody = auth.status < 500 && auth.status !== 429 ? await auth.json().catch(() => null) : null;
      if (errBody?.error === 'invalid_grant') throw invalidGrantError('drive');
      throw failure(auth.status >= 500 || auth.status === 429 ? 'drive_unavailable' : 'drive_auth_required',
        'Google Drive authorization could not be refreshed', auth.status >= 500 || auth.status === 429);
    }
    const token = await json(auth, 'drive');
    const granted = typeof token?.scope === 'string' ? token.scope.trim().split(/\s+/) : [];
    if (typeof token?.access_token !== 'string' || !token.access_token || granted.length !== 1 || granted[0] !== scope) {
      throw failure('drive_scope_unavailable', 'Google Drive did not issue a token limited to the requested scope');
    }
    const expiresIn = Number(token.expires_in);
    const lifetimeMs = Number.isFinite(expiresIn) && expiresIn > 0 ? expiresIn * 1000 : 300_000;
    const value = { value: token.access_token, expiresAt: now() + Math.max(0, lifetimeMs - TOKEN_SKEW_MS) };
    scopedTokens.set(scope, value);
    writeDiskCache((data) => { data.scoped[scope] = value; });
    return value;
  }
  function triggerBackgroundScopedRefresh(scope) {
    if (laneEnabled(env) || process.env.NODE_TEST_CONTEXT !== undefined) return;
    if (pendingScoped.has(scope)) return;
    const job = refreshScoped(scope).catch(() => null).finally(() => pendingScoped.delete(scope));
    pendingScoped.set(scope, job);
  }
  function scopedAccessToken(scope, { minValidityMs = 10 * 60_000 } = {}) {
    const refreshAheadMs = minValidityMs + 10 * 60_000;
    const cached = scopedTokens.get(scope);
    if (cached && now() + minValidityMs < cached.expiresAt) {
      if (now() + refreshAheadMs >= cached.expiresAt) triggerBackgroundScopedRefresh(scope);
      return Promise.resolve(cached);
    }
    const disk = readDiskCache()?.scoped?.[scope];
    if (disk && typeof disk.value === 'string' && disk.value && Number.isFinite(disk.expiresAt) && now() + minValidityMs < disk.expiresAt) {
      const entry = { value: disk.value, expiresAt: disk.expiresAt };
      scopedTokens.set(scope, entry);
      if (now() + refreshAheadMs >= entry.expiresAt) triggerBackgroundScopedRefresh(scope);
      return Promise.resolve(entry);
    }
    if (!pendingScoped.has(scope)) {
      pendingScoped.set(scope, refreshScoped(scope).finally(() => pendingScoped.delete(scope)));
    }
    return pendingScoped.get(scope);
  }

  async function accessToken(area = 'calendar') {
    try { return await sharedAccessToken(); }
    catch (error) {
      if (area !== 'calendar' && error instanceof BridgeError && error.code?.startsWith('calendar_')) {
        throw new BridgeError(error.status, error.code.replace('calendar_', `${area}_`),
          error.code === 'calendar_invalid_grant' ? invalidGrantError(area).message : `Google ${area} connection failed`,
          { retryable: error.retryable });
      }
      throw error;
    }
  }
  function targetURL(value) {
    let target;
    try { target = new URL(value); } catch { }
    if (!target || target.protocol !== 'https:' || target.port || target.username || target.password ||
      !['www.googleapis.com', 'content.googleapis.com', 'drive.usercontent.google.com',
        'lh3.googleusercontent.com','lh4.googleusercontent.com','lh5.googleusercontent.com','lh6.googleusercontent.com'].includes(target.hostname)) {
      throw new BridgeError(400, 'google_url_invalid', 'Unsupported Google request target');
    }
    return target;
  }
  return {
    accessToken,
    scopedAccessToken,
    async request(url, options = {}, area = 'calendar') {
      let target = targetURL(url);
      const { scope, ...fetchOptions } = options;
      const token = scope ? await scopedAccessToken(scope) : await accessToken(area);
      const signal = fetchOptions.signal ?? AbortSignal.timeout(REQUEST_TIMEOUT_MS);
      const method = fetchOptions.method ?? 'GET';
      let response;
      for (let hop = 0; hop <= 3; hop++) {
        response = await request(signal, target, { ...fetchOptions, method,
          headers: { ...fetchOptions.headers, authorization: `Bearer ${token.value}` } }, area);
        // Resumable uploads use 308 as an acknowledgement, never a redirect.
        if (![301,302,303,307].includes(response.status)) break;
        const location = response.headers.get('location');
        await response.body?.cancel().catch(() => {});
        if (!['GET','HEAD'].includes(method) || !location || hop === 3) {
          throw failure(`${area}_invalid_response`, `Google ${area} redirect could not be followed`);
        }
        let next;
        try { next = new URL(location, target); } catch { }
        target = targetURL(next);
      }
      if (!response.ok && response.status !== 308 && response.status !== 416) {
        if (response.status === 401) {
          if (scope && scopedTokens.get(scope) === token) {
            scopedTokens.delete(scope);
            writeDiskCache((data) => { delete data.scoped[scope]; });
          } else if (!scope && cachedToken === token) {
            cachedToken = null;
            writeDiskCache((data) => { data.shared = null; });
          }
        }
        const conflict = [409,412].includes(response.status);
        const code = response.status === 401 ? `${area}_auth_required`
          : response.status === 403 ? `${area}_access_denied`
            : response.status === 404 ? `${area}_not_found`
              : conflict ? `${area}_conflict` : `${area}_unavailable`;
        const status = conflict ? 409 : [404,410].includes(response.status) ? response.status : 503;
        throw new BridgeError(status, code, `Google ${area} request failed`,
          { retryable: response.status === 429 || response.status >= 500 });
      }
      return response;
    },
    json,
  };
}

// Production Calendar and Drive share the same refresh and in-memory token.
export const googleConnection = createGoogleConnection();
