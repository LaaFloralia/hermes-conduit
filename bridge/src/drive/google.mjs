import { Readable } from 'node:stream';
import { readFileSync, existsSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { createHash, randomUUID } from 'node:crypto';
import { BridgeError } from '../errors.mjs';
import { createGoogleConnection, googleConnection, readCredentialViaHelper } from '../google/connection.mjs';

const fields = 'id,name,mimeType,size,version,modifiedTime,parents,webViewLink,hasThumbnail,thumbnailLink,thumbnailVersion,capabilities(canDownload,canAddChildren),shortcutDetails,owners(displayName),videoMediaMetadata(durationMillis)';
const streamFields = 'id,name,mimeType,size,version,capabilities(canDownload)';
const api = 'https://www.googleapis.com/drive/v3';
export const DRIVE_READONLY_SCOPE = 'https://www.googleapis.com/auth/drive.readonly';
const folderType = 'application/vnd.google-apps.folder';
const rulesByteLimit = 256 * 1024;
const accountStatusTtlMs = 30_000;
const routingFile = join(homedir(), '.config/laa/ultra-drive-routing.json');
const routing = existsSync(routingFile) ? JSON.parse(readFileSync(routingFile, 'utf8')) : {};
const ultra2 = routing.primary === 'ultra2';
export const ULTRA_CREDENTIAL_HELPER = join(homedir(), '.config/laa',
  ultra2 ? 'google-ultra2-drive-credential.sh' : 'google-ultra-drive-credential.sh');
export const DRIVE_ACCOUNTS = [
  {
    id: 'workspace',
    name: 'Workspace',
    role: 'company',
    expectedEmail: 'floralia@laa-inc.com',
    ruleFolder: null,
    ruleNames: ['Drive運用ルール', 'Drive運用ルール.md'],
  },
  {
    id: 'ultra',
    name: ultra2 ? 'Ultra 2' : 'Ultra',
    role: 'personal',
    expectedEmail: routing.expectedEmail ?? 'laalabx@gmail.com',
    ruleFolder: ['LAA-Ultra', '00-Rules'],
    ruleNames: ['Ultra運用ルール', 'Ultra運用ルール.md'],
  },
];
const escapeQuery = value => value.replaceAll('\\', '\\\\').replaceAll("'", "\\'");
const fail = (code, message, status = 503) => new BridgeError(status, code, message);
const parseQuotaInt = value => {
  if (value === null || value === undefined || value === '') return null;
  const parsed = Number(value);
  return Number.isSafeInteger(parsed) && parsed >= 0 ? parsed : null;
};

export function matchesDriveAccount(email, expected) {
  if (typeof email !== 'string' || !email.trim() || typeof expected !== 'string') return false;
  const value = email.trim().toLowerCase();
  const target = expected.trim().toLowerCase();
  return target === (target.startsWith('sha256:')
    ? 'sha256:' + createHash('sha256').update(value).digest('hex') : value);
}

export function createUltraGoogleConnection({
  env = process.env,
  fetchImpl = fetch,
  helper = ULTRA_CREDENTIAL_HELPER,
  readCredential,
  now = Date.now,
} = {}) {
  // Never inherit Workspace LAA_GOOGLE_CALENDAR_* overrides into Ultra.
  const mappedEnv = {};
  if (env.LAA_GOOGLE_ULTRA_CLIENT_ID) mappedEnv.LAA_GOOGLE_CALENDAR_CLIENT_ID = env.LAA_GOOGLE_ULTRA_CLIENT_ID;
  if (env.LAA_GOOGLE_ULTRA_CLIENT_SECRET) mappedEnv.LAA_GOOGLE_CALENDAR_CLIENT_SECRET = env.LAA_GOOGLE_ULTRA_CLIENT_SECRET;
  if (env.LAA_GOOGLE_ULTRA_REFRESH_TOKEN) mappedEnv.LAA_GOOGLE_CALENDAR_REFRESH_TOKEN = env.LAA_GOOGLE_ULTRA_REFRESH_TOKEN;
  return createGoogleConnection({
    env: mappedEnv,
    fetchImpl,
    helper,
    readCredential: readCredential ?? (() => readCredentialViaHelper(helper)),
    now,
    cacheKey: ultra2 ? 'ultra2' : 'ultra',
  });
}

export function driveItem(f) {
  if (!f || typeof f.id !== 'string' || typeof f.name !== 'string' || typeof f.mimeType !== 'string') throw fail('drive_invalid_response', 'Invalid Google Drive file');
  const workspace = f.mimeType.startsWith('application/vnd.google-apps.') && ![folderType, 'application/vnd.google-apps.shortcut'].includes(f.mimeType);
  return { id: f.id, name: f.name, mimeType: f.mimeType,
    kind: f.mimeType === folderType ? 'folder' : f.mimeType === 'application/vnd.google-apps.shortcut' ? 'shortcut' : workspace ? 'workspace_document' : 'file',
    parents: Array.isArray(f.parents) ? f.parents : [],
    durationSeconds: Number(f.videoMediaMetadata?.durationMillis) > 0 ? Number(f.videoMediaMetadata.durationMillis) / 1000 : null,
    size: f.size == null ? null : Number(f.size), version: f.version ?? null, modifiedAt: f.modifiedTime ?? null,
    downloadable: f.capabilities?.canDownload ?? null, webViewLink: f.webViewLink ?? null,
    hasThumbnail: f.hasThumbnail ?? false, thumbnailVersion: f.thumbnailVersion ?? null,
    shortcut: f.shortcutDetails ? { targetId: f.shortcutDetails.targetId, targetMimeType: f.shortcutDetails.targetMimeType, requiresResourceKey: !!f.shortcutDetails.targetResourceKey } : null, owners: f.owners ?? [],
    exportFormats: workspace ? ['application/pdf'] : [], thumbnailLink: null };
}

function createAccountDrive({ connection, now = Date.now, studioRuleName, accountMeta }) {
  const uploads = new Map();
  const inflightGrants = new Map();
  let cachedStatus = null;
  const request = async (url, options = {}) => {
    try { return await connection.request(url, options, 'drive'); }
    catch (error) {
      // The shared connection invalidates a rejected access token. Retry reads
      // once with its refreshed token; never replay an upload or other write.
      if (error?.code !== 'drive_auth_required' || !['GET', 'HEAD'].includes(options.method ?? 'GET') || options.signal?.aborted) throw error;
      return connection.request(url, options, 'drive');
    }
  };
  const json = response => connection.json(response, 'drive');
  async function get(id, { signal, scope, fieldMask = fields } = {}) {
    const url = new URL(`${api}/files/${encodeURIComponent(id)}`);
    url.search = new URLSearchParams({ fields: fieldMask, supportsAllDrives: 'true' });
    const opts = scope ? { signal, scope } : { signal };
    return { item: driveItem(await json(await request(url, opts))) };
  }
  async function bounded(response, limit) {
    const parts = []; let size = 0;
    for await (const chunk of response.body) {
      size += chunk.length;
      if (size > limit) { await response.body.cancel?.().catch(() => {}); throw fail('drive_export_too_large', 'Google Drive response exceeds the size limit', 409); }
      parts.push(chunk);
    }
    return Buffer.concat(parts);
  }
  async function open(id, { range, signal } = {}) {
    const response = await request(`${api}/files/${encodeURIComponent(id)}?alt=media&supportsAllDrives=true`,
      { signal, headers: range ? { range } : {} });
    const stream = response.body ? Readable.fromWeb(response.body) : Readable.from([]);
    // Guard against unhandled 'error' (e.g. AbortError) emitted before pipeline() attaches a listener.
    stream.on('error', () => {});
    return { status: response.status, headers: response.headers, stream };
  }
  async function findRuleItem(parent, names, signal) {
    const url = new URL(`${api}/files`);
    const matchingNames = names.map(name => `name = '${escapeQuery(name)}'`).join(' or ');
    url.search = new URLSearchParams({
      q: `trashed = false and '${escapeQuery(parent)}' in parents and (${matchingNames})`,
      pageSize: '2', spaces: 'drive', fields: `files(${fields}),nextPageToken,incompleteSearch`,
    });
    const result = await json(await request(url, { signal }));
    if (!Array.isArray(result.files) || result.incompleteSearch || result.nextPageToken || result.files.length > 1) {
      throw fail('rules_ambiguous', 'Operating rules could not be uniquely identified', 409);
    }
    return result.files.length ? driveItem(result.files[0]) : null;
  }
  return {
    get,
    async quota({ signal } = {}) {
      const url = new URL(`${api}/about`);
      url.search = new URLSearchParams({ fields: 'user(emailAddress,displayName),storageQuota(limit,usage,usageInDrive,usageInDriveTrash)' });
      const about = await json(await request(url, { signal }));
      if (!about || typeof about !== 'object' || Array.isArray(about)) {
        throw fail('drive_invalid_response', 'Invalid Google Drive about response');
      }
      const email = typeof about.user?.emailAddress === 'string' && about.user.emailAddress.trim() !== ''
        ? about.user.emailAddress.trim() : null;
      if (accountMeta.expectedEmail && (email || ultra2 && accountMeta.id === 'ultra') && !matchesDriveAccount(email, accountMeta.expectedEmail)) {
        throw fail('drive_account_mismatch', 'Google Drive account does not match the configured account', 503);
      }
      const storage = about.storageQuota && typeof about.storageQuota === 'object' ? about.storageQuota : {};
      const limitBytes = parseQuotaInt(storage.limit);
      const usageBytes = parseQuotaInt(storage.usage);
      const usageInDriveBytes = parseQuotaInt(storage.usageInDrive);
      const usageInDriveTrashBytes = parseQuotaInt(storage.usageInDriveTrash);
      const freeBytes = limitBytes != null && usageBytes != null ? Math.max(0, limitBytes - usageBytes) : null;
      return {
        account: accountMeta.id,
        name: accountMeta.name,
        role: accountMeta.role,
        available: true,
        email,
        limitBytes,
        usageBytes,
        usageInDriveBytes,
        usageInDriveTrashBytes,
        freeBytes,
      };
    },
    async accountStatus({ refresh = false } = {}) {
      if (!refresh && cachedStatus && now() < cachedStatus.expiresAt) return cachedStatus.value;
      let value;
      try {
        await connection.accessToken('drive');
        value = { id: accountMeta.id, name: accountMeta.name, role: accountMeta.role, configured: true, status: 'connected', reason: null };
      } catch (error) {
        if (error?.code === 'drive_not_configured') {
          value = { id: accountMeta.id, name: accountMeta.name, role: accountMeta.role, configured: false, status: 'not_configured', reason: 'drive_not_configured' };
        } else if (error?.code === 'drive_auth_required' || error?.code === 'drive_invalid_grant') {
          value = { id: accountMeta.id, name: accountMeta.name, role: accountMeta.role, configured: true, status: 'auth_required', reason: error.code };
        } else {
          value = { id: accountMeta.id, name: accountMeta.name, role: accountMeta.role, configured: true, status: 'unavailable', reason: error?.code ?? 'drive_unavailable' };
        }
      }
      cachedStatus = { value, expiresAt: now() + accountStatusTtlMs };
      return value;
    },
    async operatingRules(surface, { signal } = {}) {
      const studio = surface === 'studio';
      let parentId = 'root';
      if (studio) {
        const folder = await findRuleItem('root', ['Studio'], signal);
        if (folder?.kind !== 'folder') return null;
        parentId = folder.id;
      } else if (Array.isArray(accountMeta.ruleFolder)) {
        for (const segment of accountMeta.ruleFolder) {
          const folder = await findRuleItem(parentId, [segment], signal);
          if (folder?.kind !== 'folder') return null;
          parentId = folder.id;
        }
      }
      const names = studio ? (studioRuleName.endsWith('.md') ? [studioRuleName] : [studioRuleName, `${studioRuleName}.md`])
        : accountMeta.ruleNames;
      const item = await findRuleItem(parentId, names, signal);
      if (!item) return null;
      if (item.downloadable !== true) throw fail('download_forbidden', 'Drive does not permit reading the rules', 403);
      const workspace = item.mimeType === 'application/vnd.google-apps.document';
      const rawMarkdown = item.kind === 'file' && item.name.endsWith('.md');
      if ((!workspace && !rawMarkdown) || typeof item.version !== 'string' || !/^\d{1,30}$/.test(item.version)) {
        throw fail('rules_unsupported', 'Operating rules must be a Google Doc or Markdown file', 409);
      }
      const file = `${api}/files/${encodeURIComponent(item.id)}`;
      const response = await request(workspace ? `${file}/export?mimeType=text%2Fmarkdown` : `${file}?alt=media`, { signal });
      if (workspace && response.headers.get('content-type')?.split(';')[0] !== 'text/markdown') {
        throw fail('rules_unsupported', 'Drive did not export Markdown', 409);
      }
      const body = await bounded(response, rulesByteLimit);
      const latest = await findRuleItem(parentId, names, signal);
      if (latest?.id !== item.id || latest.version !== item.version || latest.downloadable !== true) {
        throw fail('version_changed', 'The operating rules changed; reload to read the current version', 409);
      }
      try {
        const markdown = new TextDecoder('utf-8', { fatal: true }).decode(body);
        if (!markdown.trim() || markdown.includes('\0')) throw new Error('invalid Markdown');
        return { markdown };
      } catch { throw fail('rules_invalid', 'Operating rules are not UTF-8 Markdown', 409); }
    },
    // Start only a bounded range while checking fresh permissions/version.
    // Nothing is returned to the client until both requests have succeeded.
    async prepareContent(id, { range, signal } = {}) {
      const match = /^bytes=(\d+)-(\d+)$/.exec(range ?? '');
      if (!match || !Number.isSafeInteger(Number(match[2])) || Number(match[2]) < Number(match[1]) ||
        Number(match[2]) - Number(match[1]) >= 512 * 1024) throw fail('drive_invalid_range', 'Unbounded speculative range', 400);
      const abort = new AbortController();
      const combined = signal ? AbortSignal.any([signal, abort.signal]) : abort.signal;
      let opened;
      const media = open(id, { range, signal: combined }).then(value => {
        opened = value;
        if (combined.aborted) value.stream.destroy();
        return value;
      });
      try {
        const [found, result] = await Promise.all([get(id, { signal: combined }), media]);
        return { found, opened: result };
      } catch (error) {
        abort.abort();
        opened?.stream.destroy();
        throw error;
      }
    },
    async list({ query = '', folderId, pageSize = 50, pageToken, view = 'my', fileType = 'all', order = 'name', signal } = {}) {
      if (view === 'shared' && !folderId) {
        const url = new URL(`${api}/drives`);
        url.search = new URLSearchParams({ pageSize: String(pageSize), fields: 'drives(id,name),nextPageToken', ...(pageToken ? { pageToken } : {}) });
        const data = await json(await request(url, { signal }));
        if (!Array.isArray(data.drives)) throw fail('drive_invalid_response', 'Invalid shared drives');
        return { items: data.drives.filter(d => !query || d.name.toLowerCase().includes(query.toLowerCase()))
          .map(d => driveItem({ ...d, mimeType: folderType })), nextPageToken: data.nextPageToken, incompleteSearch: false };
      }
      const q = ['trashed = false'];
      if (folderId) q.push(`'${escapeQuery(folderId)}' in parents`);
      else if (view === 'sharedWithMe') q.push('sharedWithMe = true');
      else if (view === 'starred') q.push('starred = true');
      else if (view === 'my' && !query) q.push("'root' in parents");
      const mediaQueries = { video: "mimeType contains 'video/'", image: "mimeType contains 'image/'", document: "(mimeType contains 'application/' or mimeType contains 'text/') and mimeType != 'application/vnd.google-apps.folder' and mimeType != 'application/vnd.google-apps.shortcut'" };
      if (mediaQueries[fileType]) q.push(mediaQueries[fileType]);
      if (query) {
        const escaped = escapeQuery(query);
        q.push(`(name contains '${escaped}' or fullText contains '${escaped}')`);
      }
      // Google Drive v3 rejects orderBy whenever fullText terms are present (HTTP 403).
      const orderBy = query
        ? null
        : (order === 'recent' ? 'modifiedTime desc,name' : view === 'recent' ? 'viewedByMeTime desc,modifiedTime desc' : 'folder,name');
      const url = new URL(`${api}/files`);
      url.search = new URLSearchParams({ q: q.join(' and '), pageSize: String(pageSize), spaces: 'drive',
        supportsAllDrives: 'true', includeItemsFromAllDrives: 'true',
        ...(orderBy ? { orderBy } : {}),
        fields: `files(${fields}),nextPageToken,incompleteSearch`, ...(pageToken ? { pageToken } : {}) });
      const data = await json(await request(url, { signal }));
      if (!Array.isArray(data.files)) throw fail('drive_invalid_response', 'Invalid Google Drive listing');
      return { items: data.files.map(driveItem), nextPageToken: data.nextPageToken, incompleteSearch: data.incompleteSearch ?? false };
    },
    open,
    // Direct playback: the device fetches the media from Google itself with a
    // short-lived token limited to drive.readonly, so playback no longer runs
    // through this Mac. Metadata is read fresh using the same drive.readonly
    // token so a cold shared token never stalls playback startup on 1Password/OAuth.
    // Concurrent identical requests share one live metadata GET without letting
    // a single cancelled caller abort another active caller.
    async streamGrant(id, { signal } = {}) {
      if (typeof connection.scopedAccessToken !== 'function') throw fail('stream_unavailable', 'Direct Drive playback is unavailable');
      if (signal?.aborted) throw signal.reason ?? Object.assign(new Error('Aborted'), { name: 'AbortError' });
      let entry = inflightGrants.get(id);
      const cleanupEntry = (target) => {
        if (inflightGrants.get(id) === target) inflightGrants.delete(id);
      };
      if (entry) {
        entry.waiters += 1;
      } else {
        const controller = new AbortController();
        const upstreamSignal = AbortSignal.any([controller.signal, AbortSignal.timeout(20_000)]);
        const run = (async () => {
          await connection.scopedAccessToken(DRIVE_READONLY_SCOPE);
          const { item } = await get(id, { signal: upstreamSignal, scope: DRIVE_READONLY_SCOPE, fieldMask: streamFields });
          const token = await connection.scopedAccessToken(DRIVE_READONLY_SCOPE);
          return { item, url: `${api}/files/${encodeURIComponent(id)}?alt=media&supportsAllDrives=true`,
            token: token.value, expiresAt: token.expiresAt };
        })();
        const created = { promise: run, waiters: 1, controller };
        entry = created;
        inflightGrants.set(id, created);
        void run.then(() => cleanupEntry(created), () => cleanupEntry(created));
      }
      if (!signal) {
        try { return await entry.promise; }
        finally { entry.waiters = Math.max(0, entry.waiters - 1); }
      }
      return await new Promise((resolve, reject) => {
        let settled = false;
        const onAbort = () => {
          if (settled) return;
          settled = true;
          entry.waiters = Math.max(0, entry.waiters - 1);
          if (entry.waiters === 0) {
            cleanupEntry(entry);
            entry.controller.abort();
          }
          reject(signal.reason ?? Object.assign(new Error('Aborted'), { name: 'AbortError' }));
        };
        signal.addEventListener('abort', onAbort, { once: true });
        entry.promise.then(
          (value) => {
            if (settled) return;
            settled = true;
            signal.removeEventListener('abort', onAbort);
            entry.waiters = Math.max(0, entry.waiters - 1);
            resolve(value);
          },
          (error) => {
            if (settled) return;
            settled = true;
            signal.removeEventListener('abort', onAbort);
            entry.waiters = Math.max(0, entry.waiters - 1);
            reject(error);
          },
        );
      });
    },
    async exportPdf(id, { signal } = {}) {
      const response = await request(`${api}/files/${encodeURIComponent(id)}/export?mimeType=application%2Fpdf`, { signal });
      return { body: await bounded(response, 10_000_000), mimeType: 'application/pdf' };
    },
    async thumbnail(id, { signal } = {}) {
      const meta = await json(await request(`${api}/files/${encodeURIComponent(id)}?fields=thumbnailLink&supportsAllDrives=true`, { signal }));
      if (!meta.thumbnailLink) return null;
      const url = new URL(meta.thumbnailLink);
      // Only Google-issued image hosts, never a file's user-supplied link.
      if (url.protocol !== 'https:' || url.port || url.username || url.password ||
        !['lh3.googleusercontent.com', 'lh4.googleusercontent.com', 'lh5.googleusercontent.com', 'lh6.googleusercontent.com'].includes(url.hostname)) return null;
      url.pathname = url.pathname.replace(/=s\d+(?:-[a-z]+)?$/, "=s480");
      const response = await request(url, { signal });
      return { body: await bounded(response, 2 * 1024 * 1024), mimeType: response.headers.get('content-type')?.split(';')[0] };
    },
    async beginUpload({ name, mimeType, size, folderId, deviceId }) {
      for (const [id, value] of uploads) if (value.expires < now()) uploads.delete(id);
      if (uploads.size >= 16) throw fail('upload_busy', 'Too many uploads', 429);
      const url = new URL('https://www.googleapis.com/upload/drive/v3/files');
      url.search = new URLSearchParams({ uploadType: 'resumable', supportsAllDrives: 'true', fields });
      const response = await request(url, { method: 'POST', headers: { 'content-type': 'application/json',
        'x-upload-content-type': mimeType, 'x-upload-content-length': String(size) },
        body: JSON.stringify({ name, ...(folderId ? { parents: [folderId] } : {}) }) });
      const location = response.headers.get('location');
      let target; try { target = location && new URL(location); } catch { }
      if (!target || target.origin !== 'https://www.googleapis.com' || target.username || target.password || target.port || !target.pathname.startsWith('/upload/drive/')) throw fail('drive_invalid_response', 'Invalid upload response');
      const id = randomUUID();
      uploads.set(id, { location, deviceId, size, mimeType, offset: 0, expires: now() + 3600_000 });
      return { id, chunkSize: 4 * 1024 * 1024 };
    },
    async uploadStatus({ id, deviceId }) {
      const state = uploadState(id, deviceId);
      if (state.completed) return { completed: true, offset: state.size, item: state.item };
      if (state.inflight) throw fail('upload_busy', 'Upload chunk is already in flight', 409);
      state.inflight = true;
      try {
        const response = await request(state.location, { method: 'PUT', headers: {
          'content-range': `bytes */${state.size}`, 'content-length': '0' }, body: Buffer.alloc(0) });
        if (response.status === 308) {
          state.offset = acknowledgedOffset(response, state.size);
          return { completed: false, offset: state.offset };
        }
        return await completeUpload(state, response);
      } finally { state.inflight = false; }
    },
    async uploadChunk({ id, offset, body, deviceId }) {
      const state = uploadState(id, deviceId);
      if (state.completed) return { completed: true, offset: state.size, item: state.item };
      if (state.inflight) throw fail('upload_busy', 'Upload chunk is already in flight', 409);
      if (offset !== state.offset || !body.length || offset + body.length > state.size ||
        (offset + body.length < state.size && body.length % (256 * 1024) !== 0)) throw fail('upload_offset_invalid', 'Invalid upload offset', 409);
      state.inflight = true;
      try {
        const response = await request(state.location, { method: 'PUT', headers: { 'content-type': state.mimeType,
          'content-range': `bytes ${offset}-${offset + body.length - 1}/${state.size}` }, body });
        if (response.status === 308) {
          const next = acknowledgedOffset(response, state.size);
          if (next !== offset + body.length) throw fail('drive_invalid_response', 'Invalid upload acknowledgement');
          state.offset = next;
          return { completed: false, offset: state.offset };
        }
        return await completeUpload(state, response);
      } finally { state.inflight = false; }
    },
  };
  function uploadState(id, deviceId) {
    const state = uploads.get(id);
    if (!state || state.deviceId !== deviceId || state.expires < now()) throw fail('upload_expired', 'Upload expired; select the file again', 410);
    return state;
  }
  function acknowledgedOffset(response, size) {
    const range = response.headers.get('range');
    if (!range) return 0;
    const match = /^bytes=0-(\d+)$/.exec(range);
    const next = match ? Number(match[1]) + 1 : NaN;
    if (!Number.isSafeInteger(next) || next < 0 || next >= size) throw fail('drive_invalid_response', 'Invalid upload acknowledgement');
    return next;
  }
  async function completeUpload(state, response) {
    const item = driveItem(await json(response));
    state.completed = true; state.item = item; state.offset = state.size;
    return { completed: true, offset: state.size, item };
  }
}

export function createGoogleDrive({
  connection = googleConnection,
  ultraConnection,
  now = Date.now,
  studioRuleName = process.env.LAA_STUDIO_RULES_FILE_NAME || 'Studio運用ルール',
} = {}) {
  const workspaceMeta = DRIVE_ACCOUNTS[0];
  const ultraMeta = DRIVE_ACCOUNTS[1];
  const workspaceDrive = createAccountDrive({ connection, now, studioRuleName, accountMeta: workspaceMeta });
  // Only auto-wire the 1Password Ultra connection in production defaults so
  // unit tests passing a custom `connection` never invoke `op`.
  const effectiveUltraConnection = ultraConnection !== undefined
    ? ultraConnection
    : (connection === googleConnection ? createUltraGoogleConnection({ now }) : null);
  const ultraDrive = effectiveUltraConnection
    ? createAccountDrive({ connection: effectiveUltraConnection, now, studioRuleName, accountMeta: ultraMeta })
    : null;

  function forAccount(id = 'workspace') {
    if (id === 'workspace') return workspaceDrive;
    if (id === 'ultra') {
      if (!ultraDrive) throw fail('drive_not_configured', 'Ultra Google Drive is not connected', 503);
      return ultraDrive;
    }
    throw new BridgeError(400, 'account_invalid', 'unknown Drive account');
  }

  async function listAccounts({ refresh = false } = {}) {
    const [ws, ultra] = await Promise.all([
      workspaceDrive.accountStatus({ refresh }),
      ultraDrive
        ? ultraDrive.accountStatus({ refresh })
        : Promise.resolve({ id: ultraMeta.id, name: ultraMeta.name, role: ultraMeta.role, configured: false, status: 'not_configured', reason: 'drive_not_configured' }),
    ]);
    return [ws, ultra];
  }

  async function quotaOne(meta, driveAdapter, { signal } = {}) {
    if (!driveAdapter) {
      return {
        account: meta.id, name: meta.name, role: meta.role, available: false,
        reason: 'drive_not_configured', email: null, limitBytes: null, usageBytes: null,
        usageInDriveBytes: null, usageInDriveTrashBytes: null, freeBytes: null,
      };
    }
    try {
      return await driveAdapter.quota({ signal });
    } catch (error) {
      const code = error?.code ?? 'drive_unavailable';
      if (['drive_not_configured', 'drive_auth_required', 'drive_invalid_grant', 'drive_access_denied', 'drive_unavailable', 'drive_invalid_response', 'drive_account_mismatch'].includes(code)) {
        return {
          account: meta.id, name: meta.name, role: meta.role, available: false,
          reason: code, email: null, limitBytes: null, usageBytes: null,
          usageInDriveBytes: null, usageInDriveTrashBytes: null, freeBytes: null,
        };
      }
      throw error;
    }
  }

  async function quota(accountId = 'all', { signal } = {}) {
    if (accountId === 'all') {
      const [ws, ultra] = await Promise.all([
        quotaOne(workspaceMeta, workspaceDrive, { signal }),
        quotaOne(ultraMeta, ultraDrive, { signal }),
      ]);
      return { accounts: [ws, ultra] };
    }
    if (accountId === 'workspace') return quotaOne(workspaceMeta, workspaceDrive, { signal });
    if (accountId === 'ultra') return quotaOne(ultraMeta, ultraDrive, { signal });
    throw new BridgeError(400, 'account_invalid', 'unknown Drive account');
  }

  async function warmStreamTokens({ minValidityMs = 15 * 60_000 } = {}) {
    const targets = [connection, effectiveUltraConnection].filter(Boolean);
    const tasks = [];
    for (const conn of targets) {
      if (typeof conn.accessToken === 'function') {
        tasks.push(conn.accessToken('drive').catch(() => null));
      }
      if (typeof conn.scopedAccessToken === 'function') {
        tasks.push(conn.scopedAccessToken(DRIVE_READONLY_SCOPE, { minValidityMs }).catch(() => null));
      }
    }
    await Promise.all(tasks);
  }

  return {
    ...workspaceDrive,
    forAccount,
    listAccounts,
    quota,
    warmStreamTokens,
  };
}
