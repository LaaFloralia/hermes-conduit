// HTTP contract for /v1/drive/files. The Drive adapter is a fake here, so the
// test pins the Bridge behaviour (status codes, headers, range relay,
// cancellation) without the owner's Drive or a Google credential.

import assert from 'node:assert/strict';
import { Readable } from 'node:stream';
import { after, before, describe, it } from 'node:test';
import { startBridge } from './helpers.mjs';
import { parseRange } from '../src/routes/drive.mjs';
import { driveItem } from '../src/drive/google.mjs';
class DriveNotConfiguredError extends Error { code = 'drive_not_configured'; }
class DriveExportTooLargeError extends Error { code = 'drive_export_too_large'; }

const VIDEO = Buffer.from(Array.from({ length: 4096 }, (_, i) => i % 251));

function folder(id, name, parents = []) {
  return { id, name, mimeType: 'application/vnd.google-apps.folder', kind: 'folder', size: null, modifiedAt: null, parents, downloadable: false, webViewLink: `https://drive.google.com/drive/folders/${id}` };
}

function file(id, name, body, mimeType = 'video/mp4') {
  return {
    id,
    name,
    mimeType,
    kind: 'file',
    size: body.length,
    modifiedAt: '2026-10-25T13:00:00.000Z',
    parents: [],
    downloadable: true,
    webViewLink: `https://drive.google.com/file/d/${id}/view`,
    body,
  };
}

const DOC = {
  id: 'doc_workspace_1',
  name: 'Drive運用ルール',
  mimeType: 'application/vnd.google-apps.document',
  kind: 'workspace_document',
  size: null,
  modifiedAt: '2026-10-20T00:00:00.000Z',
  parents: [],
  downloadable: false,
  exportFormats: ['application/pdf'],
  webViewLink: 'https://drive.google.com/file/d/doc_workspace_1/view',
};

// Emulates the two Drive API behaviours the route depends on: page tokens and
// files.get?alt=media answering the forwarded Range with 206/416.
function fakeDrive({ slow = false, unavailable = false } = {}) {
  const items = [
    folder('folder_root_1', 'Studio'),
    folder('folder_video_1', '会社資料', ['folder_root_1']),
    { ...file('file_video_1', 'PR動画.mp4', VIDEO), parents: ['folder_video_1'] },
    file('file_small_1', 'note.pdf', Buffer.from('%PDF-1.7 test')),
    DOC,
  ];
  const state = { opened: 0, destroyed: 0, aborted: 0, ranges: [] };
  return {
    state,
    async list({ query = '', folderId = null, pageSize = 50, pageToken = null }) {
      if (unavailable) throw new DriveNotConfiguredError();
      const offset = pageToken === null ? 0 : Number(pageToken.replace('tok-', ''));
      const filtered = items.filter((item) => {
        if (folderId !== null && (item.parents[0] ?? null) !== folderId) return false;
        return item.name.toLowerCase().includes(query.toLowerCase());
      });
      const page = filtered.slice(offset, offset + pageSize);
      const next = offset + page.length;
      return { items: page, nextPageToken: next < filtered.length ? `tok-${next}` : null };
    },
    async get(id) {
      if (unavailable) throw new DriveNotConfiguredError();
      const item = items.find((candidate) => candidate.id === id);
      if (!item) return null;
      const { body, ...publicItem } = item;
      return { item: publicItem, etag: `"${(item.size ?? 0).toString(16)}"` };
    },
    async open(id, { range = null, signal } = {}) {
      if (unavailable) throw new DriveNotConfiguredError();
      const item = items.find((candidate) => candidate.id === id);
      if (!item || item.kind !== 'file') return null;
      state.opened += 1;
      state.ranges.push(range);
      const size = item.body.length;
      const parsed = parseRange(range, size);
      const headers = new Headers({
        'content-type': item.mimeType,
        'accept-ranges': 'bytes',
        etag: `"${size.toString(16)}"`,
      });
      if (parsed.kind === 'unsatisfiable') {
        headers.set('content-range', `bytes */${size}`);
        return { status: 416, headers, stream: Readable.from([]) };
      }
      const start = parsed.kind === 'range' ? parsed.start : 0;
      const end = parsed.kind === 'range' ? parsed.end : size - 1;
      const body = item.body.subarray(start, end + 1);
      headers.set('content-length', String(body.length));
      if (parsed.kind === 'range') headers.set('content-range', `bytes ${start}-${end}/${size}`);
      signal?.addEventListener('abort', () => {
        state.aborted += 1;
      });
      const stream = slow
        ? new Readable({
            read() {
              setTimeout(() => this.push(body.subarray(0, 16)), 5);
            },
            destroy(error, callback) {
              state.destroyed += 1;
              callback(error);
            },
          })
        : Readable.from(body);
      return { status: parsed.kind === 'range' ? 206 : 200, headers, stream };
    },
  };
}

async function pairDevice(bridge, scopes) {
  const { code } = await bridge.pair(scopes ? { scopes } : {});
  const response = await bridge.enroll(code);
  assert.equal(response.status, 201);
  return response.body.data.token;
}

describe('drive list and metadata', () => {
  let bridge;
  let token;
  let drive;

  before(async () => {
    drive = fakeDrive();
    bridge = await startBridge({ drive });
    token = await pairDevice(bridge);
  });
  after(async () => bridge.close());

  it('maps Drive parents through metadata items', () => {
    const mapped = driveItem({
      id: 'file_parented_1', name: 'parented.pdf', mimeType: 'application/pdf',
      parents: ['folder_parent_1'], capabilities: { canDownload: true },
    });
    assert.deepEqual(mapped.parents, ['folder_parent_1']);
    assert.deepEqual(driveItem({ id: 'file_orphan_1', name: 'orphan.pdf', mimeType: 'application/pdf' }).parents, []);
  });

  it('requires a device token', async () => {
    const response = await bridge.request('/v1/drive/files');
    assert.equal(response.status, 401);
    assert.equal(response.body.error.code, 'unauthenticated');
  });

  it('requires media:read', async () => {
    const other = await pairDevice(bridge, ['sessions:read']);
    const response = await bridge.request('/v1/drive/files', { token: other });
    assert.equal(response.status, 403);
    assert.equal(response.body.error.code, 'insufficient_scope');
  });

  it('lists items with an opaque next cursor', async () => {
    const first = await bridge.request('/v1/drive/files?pageSize=2', { token });
    assert.equal(first.status, 200);
    assert.equal(first.body.data.items.length, 2);
    assert.equal(first.body.data.items[0].kind, 'folder');
    assert.ok(first.body.data.nextCursor);
    const seen = new Set(first.body.data.items.map((item) => item.id));
    let cursor = first.body.data.nextCursor;
    let pages = 1;
    while (cursor) {
      const page = await bridge.request(`/v1/drive/files?pageSize=2&cursor=${encodeURIComponent(cursor)}`, { token });
      assert.equal(page.status, 200);
      for (const item of page.body.data.items) seen.add(item.id);
      cursor = page.body.data.nextCursor;
      pages += 1;
      assert.ok(pages < 10, 'pagination must terminate');
    }
    assert.equal(seen.size, 5);
    assert.equal(pages, 3);
  });

  it('rejects a cursor that belongs to a different query', async () => {
    const first = await bridge.request('/v1/drive/files?pageSize=1', { token });
    const response = await bridge.request(
      `/v1/drive/files?pageSize=1&query=PR&cursor=${encodeURIComponent(first.body.data.nextCursor)}`,
      { token },
    );
    assert.equal(response.status, 400);
    assert.equal(response.body.error.code, 'cursor_invalid');
  });

  it('rejects a cursor older than 24 hours', async () => {
    const first = await bridge.request('/v1/drive/files?pageSize=1', { token });
    const decoded = JSON.parse(Buffer.from(first.body.data.nextCursor, 'base64url').toString('utf8'));
    const stale = Buffer.from(JSON.stringify({ ...decoded, t: decoded.t - 25 * 60 * 60 * 1000 })).toString('base64url');
    const response = await bridge.request(`/v1/drive/files?pageSize=1&cursor=${encodeURIComponent(stale)}`, { token });
    assert.equal(response.status, 410);
    assert.equal(response.body.error.code, 'cursor_expired');
  });

  it('searches by name and filters by folder', async () => {
    const search = await bridge.request('/v1/drive/files?query=pr%E5%8B%95%E7%94%BB', { token });
    assert.equal(search.status, 200);
    assert.deepEqual(search.body.data.items.map((item) => item.id), ['file_video_1']);
    const inFolder = await bridge.request('/v1/drive/files?folderId=folder_video_1', { token });
    assert.deepEqual(inFolder.body.data.items.map((item) => item.id), ['file_video_1']);
  });

  it('validates paging and ids', async () => {
    assert.equal((await bridge.request('/v1/drive/files?pageSize=0', { token })).status, 400);
    assert.equal((await bridge.request('/v1/drive/files?pageSize=201', { token })).status, 400);
    assert.equal((await bridge.request('/v1/drive/files?folderId=../etc', { token })).status, 400);
  });

  it('returns metadata, 404 outside the index, and distinguishes Workspace documents', async () => {
    const meta = await bridge.request('/v1/drive/files/file_video_1', { token });
    assert.equal(meta.status, 200);
    assert.equal(meta.body.data.mimeType, 'video/mp4');
    assert.equal(meta.body.data.size, VIDEO.length);
    assert.equal(meta.body.data.downloadable, true);

    const missing = await bridge.request('/v1/drive/files/file_unknown_1', { token });
    assert.equal(missing.status, 404);

    const doc = await bridge.request('/v1/drive/files/doc_workspace_1', { token });
    assert.equal(doc.status, 200);
    assert.equal(doc.body.data.kind, 'workspace_document');
    assert.equal(doc.body.data.downloadable, false);
    assert.deepEqual(doc.body.data.exportFormats, ['application/pdf']);
  });
});

describe('drive content and ranges', () => {
  let bridge;
  let token;
  let drive;

  before(async () => {
    drive = fakeDrive();
    bridge = await startBridge({ drive });
    token = await pairDevice(bridge);
  });
  after(async () => bridge.close());

  it('serves the whole file with MIME and length', async () => {
    const response = await fetch(`${bridge.base}/v1/drive/files/file_video_1/content`, {
      headers: { authorization: `Bearer ${token}` },
    });
    assert.equal(response.status, 200);
    assert.equal(response.headers.get('content-type'), 'video/mp4');
    assert.equal(response.headers.get('content-length'), String(VIDEO.length));
    assert.equal(response.headers.get('accept-ranges'), 'bytes');
    const body = Buffer.from(await response.arrayBuffer());
    assert.equal(body.length, VIDEO.length);
    assert.ok(body.equals(VIDEO));
  });

  it('forwards the Range header and relays 206 with Content-Range', async () => {
    const response = await fetch(`${bridge.base}/v1/drive/files/file_video_1/content`, {
      headers: { authorization: `Bearer ${token}`, range: 'bytes=2000-2999' },
    });
    assert.equal(response.status, 206);
    assert.equal(response.headers.get('content-range'), `bytes 2000-2999/${VIDEO.length}`);
    assert.equal(response.headers.get('content-length'), '1000');
    const body = Buffer.from(await response.arrayBuffer());
    assert.ok(body.equals(VIDEO.subarray(2000, 3000)));
    assert.equal(drive.state.ranges.at(-1), 'bytes=2000-2999', 'the client Range reaches the adapter unchanged');
  });

  it('supports open-ended and suffix ranges', async () => {
    const openEnded = await fetch(`${bridge.base}/v1/drive/files/file_video_1/content`, {
      headers: { authorization: `Bearer ${token}`, range: 'bytes=4000-' },
    });
    assert.equal(openEnded.status, 206);
    assert.equal(openEnded.headers.get('content-range'), `bytes 4000-${VIDEO.length - 1}/${VIDEO.length}`);
    assert.equal((await openEnded.arrayBuffer()).byteLength, VIDEO.length - 4000);

    const suffix = await fetch(`${bridge.base}/v1/drive/files/file_video_1/content`, {
      headers: { authorization: `Bearer ${token}`, range: 'bytes=-10' },
    });
    assert.equal(suffix.status, 206);
    assert.equal(suffix.headers.get('content-range'), `bytes ${VIDEO.length - 10}-${VIDEO.length - 1}/${VIDEO.length}`);
    assert.ok(Buffer.from(await suffix.arrayBuffer()).equals(VIDEO.subarray(-10)));
  });

  it('relays a 416 from Drive with its Content-Range', async () => {
    const response = await fetch(`${bridge.base}/v1/drive/files/file_video_1/content`, {
      headers: { authorization: `Bearer ${token}`, range: `bytes=${VIDEO.length + 10}-` },
    });
    assert.equal(response.status, 416);
    assert.equal(response.headers.get('content-range'), `bytes */${VIDEO.length}`);
    const body = await response.text();
    assert.equal(response.headers.get('content-length'), String(Buffer.byteLength(body)));
    assert.equal(JSON.parse(body).error.code, 'range_not_satisfiable');
  });

  it('answers HEAD from metadata without opening the media endpoint', async () => {
    const openedBefore = drive.state.opened;
    const response = await fetch(`${bridge.base}/v1/drive/files/file_video_1/content`, {
      method: 'HEAD',
      headers: { authorization: `Bearer ${token}`, range: 'bytes=0-99' },
    });
    assert.equal(response.status, 206);
    assert.equal(response.headers.get('content-length'), '100');
    assert.equal(response.headers.get('content-range'), `bytes 0-99/${VIDEO.length}`);
    assert.equal((await response.arrayBuffer()).byteLength, 0);
    assert.equal(drive.state.opened, openedBefore, 'HEAD must not open the media stream');

    const headFull = await fetch(`${bridge.base}/v1/drive/files/file_video_1/content`, {
      method: 'HEAD',
      headers: { authorization: `Bearer ${token}` },
    });
    assert.equal(headFull.status, 200);
    assert.equal(headFull.headers.get('content-length'), String(VIDEO.length));
  });

  it('refuses to stream a Workspace document and a folder', async () => {
    const doc = await bridge.request('/v1/drive/files/doc_workspace_1/content', { token });
    assert.equal(doc.status, 409);
    assert.equal(doc.body.error.code, 'export_required');
    assert.match(doc.body.error.message, /application\/pdf/);

    const folderResponse = await bridge.request('/v1/drive/files/folder_root_1/content', { token });
    assert.equal(folderResponse.status, 400);
    assert.equal(folderResponse.body.error.code, 'not_a_file');
  });

  it('handles an AbortError from a speculative stream before pipeline is attached', async () => {
    const adapter = fakeDrive();
    let aborts = 0, reads = 0;
    adapter.prepareContent = async (id, { signal }) => ({
      found: await adapter.get(id),
      opened: (() => {
        const stream = new Readable({ read() { reads++; } });
        signal.addEventListener('abort', () => {
          aborts++;
          stream.destroy(Object.assign(new Error('speculative stream aborted'), { name: 'AbortError' }));
        }, { once: true });
        return { stream, status: 206, headers: new Headers() };
      })(),
    });
    const isolated = await startBridge({ drive: adapter });
    try {
      const auth = await pairDevice(isolated);
      const response = await fetch(`${isolated.base}/v1/drive/files/file_video_1/content`, { headers: {
        authorization: `Bearer ${auth}`, range: 'bytes=0-9', 'x-laa-drive-version': '999',
      } });
      assert.equal(response.status, 409);
      await response.json();
      assert.equal(aborts, 1);
      assert.equal(reads, 0, 'version rejection happened before pipeline read');
      // An unhandled error would terminate the Bridge or fail the Node test.
      assert.equal((await isolated.request('/v1/health')).status, 200);
    } finally { await isolated.close(); }
  });

  it('hears an AbortError that the upstream emits after the pipeline is gone', async () => {
    const adapter = fakeDrive({ slow: true });
    const open = adapter.open;
    let late = 0;
    adapter.open = async (id, options) => {
      const opened = await open(id, options);
      options.signal.addEventListener('abort', () => setTimeout(() => {
        late += 1;
        opened.stream.emit('error', new DOMException('This operation was aborted', 'AbortError'));
      }, 30), { once: true });
      return opened;
    };
    const isolated = await startBridge({ drive: adapter });
    try {
      const auth = await pairDevice(isolated);
      const controller = new AbortController();
      const response = await fetch(`${isolated.base}/v1/drive/files/file_video_1/content`, {
        headers: { authorization: `Bearer ${auth}` }, signal: controller.signal,
      });
      await response.body.getReader().read();
      controller.abort();
      await new Promise((resolve) => setTimeout(resolve, 100));
      assert.equal(late, 1);
      assert.equal((await isolated.request('/v1/health')).status, 200);
    } finally { await isolated.close(); }
  });

  it('aborts the upstream request when the client disconnects', async () => {
    const slow = fakeDrive({ slow: true });
    const slowBridge = await startBridge({ drive: slow });
    const slowToken = await pairDevice(slowBridge);
    const controller = new AbortController();
    const response = await fetch(`${slowBridge.base}/v1/drive/files/file_video_1/content`, {
      headers: { authorization: `Bearer ${slowToken}` },
      signal: controller.signal,
    });
    assert.equal(response.status, 200);
    const reader = response.body.getReader();
    await reader.read();
    controller.abort();
    await new Promise((resolvePromise) => setTimeout(resolvePromise, 100));
    assert.equal(slow.state.destroyed, 1, 'the upstream stream must be destroyed on abort');
    assert.equal(slow.state.aborted, 1, 'the adapter signal must be aborted');
    // The server keeps serving other requests after a cancelled stream.
    const health = await slowBridge.request('/v1/health');
    assert.equal(health.status, 200);
    await slowBridge.close();
  });
});

describe('drive views and incomplete searches', () => {
  it('preserves an unknown completeness signal instead of reporting a complete search', async () => {
    const drive = fakeDrive();
    const list = drive.list;
    drive.list = async (options) => ({ ...(await list(options)),
      incompleteSearch: { my: false, shared: true, recent: undefined, starred: 'false' }[options.view] });
    const bridge = await startBridge({ drive });
    try {
      const token = await pairDevice(bridge);
      for (const [view, expected] of [['my', false], ['shared', true], ['recent', null], ['starred', null]]) {
        const response = await bridge.request(`/v1/drive/files?view=${view}`, { token });
        assert.equal(response.status, 200);
        assert.equal(response.body.data.incompleteSearch, expected);
      }
    } finally {
      await bridge.close();
    }
  });

  it('binds cursors to their view and preserves unqualified legacy cursors', async () => {
    const drive = fakeDrive();
    const list = drive.list;
    const calls = [];
    drive.list = async (options) => {
      calls.push(options);
      return { ...(await list(options)), incompleteSearch: options.view === 'shared' };
    };
    const bridge = await startBridge({ drive });
    try {
      const token = await pairDevice(bridge);
      const first = await bridge.request('/v1/drive/files?view=shared&pageSize=1', { token });
      assert.equal(first.status, 200);
      assert.equal(first.body.data.incompleteSearch, true);
      assert.equal(calls.at(-1).view, 'shared');
      const cursor = encodeURIComponent(first.body.data.nextCursor);
      assert.equal((await bridge.request(`/v1/drive/files?view=shared&pageSize=1&cursor=${cursor}`, { token })).status, 200);
      assert.equal((await bridge.request(`/v1/drive/files?view=my&pageSize=1&cursor=${cursor}`, { token })).status, 400);
      assert.equal((await bridge.request(`/v1/drive/files?pageSize=1&cursor=${cursor}`, { token })).status, 400);
      const legacy = await bridge.request('/v1/drive/files?pageSize=1', { token });
      assert.equal(legacy.body.data.incompleteSearch, false);
      assert.equal(calls.at(-1).view, null);
      assert.equal((await bridge.request(`/v1/drive/files?pageSize=1&cursor=${encodeURIComponent(legacy.body.data.nextCursor)}`,
        { token })).status, 200);
      assert.equal((await bridge.request('/v1/drive/files?view=unexpected', { token })).status, 400);
    } finally {
      await bridge.close();
    }
  });

  it('does not treat a shortcut as streamable bytes', async () => {
    const drive = fakeDrive();
    const get = drive.get;
    drive.get = async (id) => {
      const found = await get(id);
      return found ? { ...found, item: { ...found.item, kind: 'shortcut' } } : null;
    };
    const bridge = await startBridge({ drive });
    try {
      const token = await pairDevice(bridge);
      const response = await bridge.request('/v1/drive/files/file_video_1/content', { token });
      assert.equal(response.status, 409);
      assert.equal(response.body.error.code, 'shortcut_target_required');
      assert.equal(drive.state.opened, 0);
    } finally {
      await bridge.close();
    }
  });

  it('does not open media when Drive reports downloading is forbidden', async () => {
    const drive = fakeDrive();
    const get = drive.get;
    drive.get = async (id) => {
      const found = await get(id);
      return found ? { ...found, item: { ...found.item, downloadable: false } } : null;
    };
    const bridge = await startBridge({ drive });
    try {
      const token = await pairDevice(bridge);
      const response = await bridge.request('/v1/drive/files/file_video_1/content', { token });
      assert.equal(response.status, 403);
      assert.equal(response.body.error.code, 'download_forbidden');
      assert.equal(drive.state.opened, 0);
    } finally {
      await bridge.close();
    }
  });
});

describe('drive thumbnails', () => {
  it('requires media:read and returns bounded image bytes without upstream links', async () => {
    const drive = fakeDrive();
    const image = Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]);
    drive.thumbnail = async () => ({ mimeType: 'image/png', body: image });
    const bridge = await startBridge({ drive });
    try {
      const token = await pairDevice(bridge);
      const limitedToken = await pairDevice(bridge, ['sessions:read']);
      const url = `${bridge.base}/v1/drive/files/file_video_1/thumbnail`;
      assert.equal((await fetch(url)).status, 401);
      assert.equal((await fetch(url, { headers: { authorization: `Bearer ${limitedToken}` } })).status, 403);
      const response = await fetch(url, { headers: { authorization: `Bearer ${token}` } });
      assert.equal(response.status, 200);
      assert.equal(response.headers.get('content-type'), 'image/png');
      assert.equal(response.headers.get('cache-control'), 'private, no-store');
      assert.ok(Buffer.from(await response.arrayBuffer()).equals(image));
      drive.thumbnail = async () => null;
      assert.equal((await fetch(url, { headers: { authorization: `Bearer ${token}` } })).status, 404);
      drive.thumbnail = async () => ({ mimeType: 'text/html', body: image });
      assert.equal((await fetch(url, { headers: { authorization: `Bearer ${token}` } })).status, 503);
    } finally {
      await bridge.close();
    }
  });

  it('stops thumbnail work when the client disconnects', async () => {
    const drive = fakeDrive();
    let aborted = false;
    drive.thumbnail = async (_id, { signal }) => new Promise((_resolve, reject) => {
      signal.addEventListener('abort', () => {
        aborted = true;
        reject(Object.assign(new Error('cancelled'), { name: 'AbortError' }));
      }, { once: true });
    });
    const bridge = await startBridge({ drive });
    try {
      const token = await pairDevice(bridge);
      const controller = new AbortController();
      const pending = fetch(`${bridge.base}/v1/drive/files/file_video_1/thumbnail`, {
        headers: { authorization: `Bearer ${token}` }, signal: controller.signal,
      });
      await new Promise((resolve) => setTimeout(resolve, 50));
      controller.abort();
      await assert.rejects(pending, { name: 'AbortError' });
      await new Promise((resolve) => setTimeout(resolve, 50));
      assert.equal(aborted, true);
    } finally {
      await bridge.close();
    }
  });
});

describe('Drive Workspace PDF export', () => {
  const pdf = Buffer.from('%PDF-1.7\nsynthetic\n%%EOF\n');
  function exportDrive() {
    const state = { gets: 0, exports: 0, beforeVersion: '12', afterVersion: '12',
      beforePermission: true, afterPermission: true, body: pdf, error: null, mimeType: DOC.mimeType };
    return {
      state,
      async get(id) {
        if (id !== 'doc_workspace_1') return null;
        state.gets += 1;
        const first = state.gets % 2 === 1;
        return { item: { ...DOC, mimeType: state.mimeType, version: first ? state.beforeVersion : state.afterVersion,
          downloadable: first ? state.beforePermission : state.afterPermission } };
      },
      async exportPdf() {
        state.exports += 1;
        if (state.error) throw state.error;
        return { mimeType: 'application/pdf', body: state.body };
      },
    };
  }

  it('exports only authorized, stable Docs/Sheets/Slides PDFs and rejects Range', async () => {
    const drive = exportDrive();
    const bridge = await startBridge({ drive });
    try {
      const token = await pairDevice(bridge);
      const url = `${bridge.base}/v1/drive/files/doc_workspace_1/export?mimeType=application%2Fpdf`;
      const headers = { authorization: `Bearer ${token}` };
      assert.equal((await fetch(url)).status, 401);
      assert.equal((await fetch(url, { headers: { ...headers, range: 'bytes=0-1' } })).status, 400);
      assert.equal((await fetch(`${bridge.base}/v1/drive/files/doc_workspace_1/export?mimeType=text%2Fplain`, { headers })).status, 400);
      assert.equal(drive.state.exports, 0);
      const response = await fetch(url, { headers: { ...headers, 'x-laa-drive-version': '12' } });
      assert.equal(response.status, 200);
      assert.equal(response.headers.get('content-type'), 'application/pdf');
      assert.equal(response.headers.get('x-laa-drive-version'), '12');
      assert.equal(response.headers.get('cache-control'), 'private, no-store');
      assert.ok(Buffer.from(await response.arrayBuffer()).equals(pdf));
      assert.equal(drive.state.gets, 2);
      assert.equal(drive.state.exports, 1);
    } finally {
      await bridge.close();
    }
  });

  it('accepts Sheets and Slides while rejecting other Workspace types', async () => {
    for (const [mimeType, status] of [
      ['application/vnd.google-apps.spreadsheet', 200],
      ['application/vnd.google-apps.presentation', 200],
      ['application/vnd.google-apps.form', 409],
    ]) {
      const drive = exportDrive();
      drive.state.mimeType = mimeType;
      const bridge = await startBridge({ drive });
      try {
        const token = await pairDevice(bridge);
        const response = await fetch(`${bridge.base}/v1/drive/files/doc_workspace_1/export?mimeType=application%2Fpdf`,
          { headers: { authorization: `Bearer ${token}` } });
        assert.equal(response.status, status);
        await response.arrayBuffer();
        assert.equal(drive.state.exports, status === 200 ? 1 : 0);
      } finally {
        await bridge.close();
      }
    }
  });

  it('does not return partial output after a version or permission change', async () => {
    for (const [field, value, status, code] of [
      ['afterVersion', '13', 409, 'version_changed'],
      ['afterVersion', null, 409, 'version_unavailable'],
      ['afterPermission', false, 403, 'download_forbidden'],
    ]) {
      const drive = exportDrive();
      drive.state[field] = value;
      const bridge = await startBridge({ drive });
      try {
        const token = await pairDevice(bridge);
        const response = await bridge.request('/v1/drive/files/doc_workspace_1/export?mimeType=application%2Fpdf', { token });
        assert.equal(response.status, status);
        assert.equal(response.body.error.code, code);
        assert.equal(drive.state.exports, 1);
      } finally {
        await bridge.close();
      }
    }
  });

  it('fails closed for unknown permissions, stale versions, invalid PDFs and oversized exports', async () => {
    for (const [setup, headers, status, code, expectedExports] of [
      [{ beforePermission: null }, {}, 409, 'download_permission_unknown', 0],
      [{ beforePermission: false }, {}, 403, 'download_forbidden', 0],
      [{ beforeVersion: null }, {}, 409, 'version_unavailable', 0],
      [{}, { 'x-laa-drive-version': '11' }, 409, 'version_changed', 0],
      [{ body: Buffer.from('<html>') }, {}, 503, 'export_unavailable', 1],
      [{ error: new DriveExportTooLargeError() }, {}, 409, 'export_too_large', 1],
    ]) {
      const drive = exportDrive();
      Object.assign(drive.state, setup);
      const bridge = await startBridge({ drive });
      try {
        const token = await pairDevice(bridge);
        const response = await bridge.request('/v1/drive/files/doc_workspace_1/export?mimeType=application%2Fpdf', { token, headers });
        assert.equal(response.status, status);
        assert.equal(response.body.error.code, code);
        assert.equal(drive.state.exports, expectedExports);
      } finally {
        await bridge.close();
      }
    }
  });

  it('aborts an export if its client disconnects', async () => {
    const drive = exportDrive();
    let aborted = false;
    drive.exportPdf = async (_id, { signal }) => new Promise((_resolve, reject) => {
      signal.addEventListener('abort', () => {
        aborted = true;
        reject(Object.assign(new Error('cancelled'), { name: 'AbortError' }));
      }, { once: true });
    });
    const bridge = await startBridge({ drive });
    try {
      const token = await pairDevice(bridge);
      const controller = new AbortController();
      const pending = fetch(`${bridge.base}/v1/drive/files/doc_workspace_1/export?mimeType=application%2Fpdf`, {
        headers: { authorization: `Bearer ${token}` }, signal: controller.signal,
      });
      await new Promise((resolve) => setTimeout(resolve, 50));
      controller.abort();
      await assert.rejects(pending, { name: 'AbortError' });
      await new Promise((resolve) => setTimeout(resolve, 50));
      assert.equal(aborted, true);
    } finally {
      await bridge.close();
    }
  });
});

describe('drive configuration and failures', () => {
  it('reports an unconfigured Drive as 503 drive_not_configured', async () => {
    const bridge = await startBridge({ drive: null });
    const token = await pairDevice(bridge);
    const response = await bridge.request('/v1/drive/files', { token });
    assert.equal(response.status, 503);
    assert.equal(response.body.error.code, 'drive_not_configured');
    await bridge.close();
  });

  it('reports a missing Drive authorization as 503, not an empty list', async () => {
    const bridge = await startBridge({ drive: fakeDrive({ unavailable: true }) });
    const token = await pairDevice(bridge);
    const response = await bridge.request('/v1/drive/files', { token });
    assert.equal(response.status, 503);
    assert.equal(response.body.error.code, 'drive_not_configured');
    await bridge.close();
  });
});

describe('drive range version pinning', () => {
  it('exposes a decimal version and rejects changed, unavailable or malformed pins before media access', async () => {
    const drive = fakeDrive();
    let version = '9007199254740993'; // Larger than JS's exactly representable integer range.
    const get = drive.get;
    drive.get = async (id) => {
      const found = await get(id);
      return found ? { ...found, item: { ...found.item, version } } : null;
    };
    const bridge = await startBridge({ drive });
    try {
      const token = await pairDevice(bridge);
      const url = `${bridge.base}/v1/drive/files/file_video_1/content`;
      const headers = { authorization: `Bearer ${token}`, range: 'bytes=0-9' };
      const first = await fetch(url, { headers });
      assert.equal(first.status, 206);
      assert.equal(first.headers.get('x-laa-drive-version'), version);
      assert.equal((await first.arrayBuffer()).byteLength, 10);

      const pinned = await fetch(url, { headers: { ...headers, 'x-laa-drive-version': version } });
      assert.equal(pinned.status, 206);
      assert.equal(pinned.headers.get('x-laa-drive-version'), version);
      await pinned.arrayBuffer();
      const head = await fetch(url, { method: 'HEAD', headers: { ...headers, 'x-laa-drive-version': version } });
      assert.equal(head.status, 206);
      assert.equal(head.headers.get('x-laa-drive-version'), version);

      const opened = drive.state.opened;
      version = '9007199254740994';
      const changed = await fetch(url, { headers: { ...headers, 'x-laa-drive-version': '9007199254740993' } });
      assert.equal(changed.status, 409);
      assert.equal((await changed.json()).error.code, 'version_changed');
      assert.equal(drive.state.opened, opened);

      version = null;
      const unavailable = await fetch(url, { headers: { ...headers, 'x-laa-drive-version': '9007199254740993' } });
      assert.equal(unavailable.status, 409);
      assert.equal((await unavailable.json()).error.code, 'version_unavailable');
      assert.equal(drive.state.opened, opened);

      const invalid = await fetch(url, { headers: { ...headers, 'x-laa-drive-version': 'not-a-version' } });
      assert.equal(invalid.status, 400);
      assert.equal((await invalid.json()).error.code, 'version_invalid');
      assert.equal(drive.state.opened, opened);

      // Older clients that do not pin a version retain the existing behavior.
      const legacy = await fetch(url, { headers });
      assert.equal(legacy.status, 206);
      assert.equal(legacy.headers.get('x-laa-drive-version'), null);
      await legacy.arrayBuffer();
    } finally {
      await bridge.close();
    }
  });
});

describe('range parsing', () => {
  it('classifies headers', () => {
    assert.deepEqual(parseRange(undefined, 100), { kind: 'full' });
    assert.deepEqual(parseRange('bytes=0-9', 100), { kind: 'range', start: 0, end: 9 });
    assert.deepEqual(parseRange('bytes=90-', 100), { kind: 'range', start: 90, end: 99 });
    assert.deepEqual(parseRange('bytes=-10', 100), { kind: 'range', start: 90, end: 99 });
    assert.deepEqual(parseRange('bytes=0-1000', 100), { kind: 'range', start: 0, end: 99 });
    assert.deepEqual(parseRange('bytes=100-', 100), { kind: 'unsatisfiable' });
    assert.deepEqual(parseRange('bytes=-0', 100), { kind: 'unsatisfiable' });
    assert.deepEqual(parseRange('bytes=0-9,20-29', 100), { kind: 'ignore' });
    assert.deepEqual(parseRange('items=0-9', 100), { kind: 'ignore' });
    assert.deepEqual(parseRange('bytes=abc', 100), { kind: 'ignore' });
  });
});

describe('multi-account drive routing (workspace vs ultra)', () => {
  it('lists account status and enforces account isolation across endpoints, cursors, and uploads', async () => {
    const ws = fakeDrive();
    const ultraItems = [
      folder('ultra_root_1', 'LAA-Ultra'),
      { ...file('ultra_file_1', 'ultra-clip.mp4', Buffer.from('ULTRA-BYTES-12345')), parents: ['ultra_root_1'], version: '5' },
      { ...file('ultra_doc_1', 'ultra-doc', Buffer.from('%PDF-1.7\nultra\n%%EOF\n'), 'application/vnd.google-apps.document'),
        kind: 'workspace_document', exportFormats: ['application/pdf'], version: '3', downloadable: true },
    ];
    const ultraUploads = new Map();
    const wsUploads = new Map();
    const ultraAdapter = {
      async list({ pageSize = 50, pageToken = null }) {
        const offset = pageToken === null ? 0 : Number(pageToken.replace('u-', ''));
        const slice = ultraItems.slice(offset, offset + pageSize);
        const next = offset + slice.length;
        return { items: slice, nextPageToken: next < ultraItems.length ? `u-${next}` : null, incompleteSearch: false };
      },
      async get(id) {
        const found = ultraItems.find((candidate) => candidate.id === id);
        if (!found) return null;
        const { body, ...pub } = found;
        return { item: pub };
      },
      async open(id, { range }) {
        const found = ultraItems.find((candidate) => candidate.id === id);
        if (!found) return null;
        const parsed = parseRange(range, found.body.length);
        const start = parsed.kind === 'range' ? parsed.start : 0;
        const end = parsed.kind === 'range' ? parsed.end : found.body.length - 1;
        const chunk = found.body.subarray(start, end + 1);
        const headers = new Headers({ 'content-type': found.mimeType, 'accept-ranges': 'bytes', 'content-length': String(chunk.length) });
        if (parsed.kind === 'range') headers.set('content-range', `bytes ${start}-${end}/${found.body.length}`);
        return { status: parsed.kind === 'range' ? 206 : 200, headers, stream: Readable.from(chunk) };
      },
      async thumbnail(id) {
        return id === 'ultra_file_1' ? { mimeType: 'image/png', body: Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]) } : null;
      },
      async exportPdf(id) {
        return id === 'ultra_doc_1' ? { mimeType: 'application/pdf', body: Buffer.from('%PDF-1.7\nultra\n%%EOF\n') } : null;
      },
      async beginUpload({ name, size }) {
        const id = '11111111-1111-4111-8111-111111111111';
        ultraUploads.set(id, { name, size, offset: 0 });
        return { id, chunkSize: 256 * 1024 };
      },
      async uploadChunk({ id, offset, body }) {
        const st = ultraUploads.get(id);
        st.offset = offset + body.length;
        return { completed: st.offset === st.size, offset: st.offset };
      },
      async uploadStatus({ id }) {
        const st = ultraUploads.get(id);
        return { completed: st.offset === st.size, offset: st.offset };
      },
    };
    const wsWithUpload = {
      ...ws,
      async beginUpload({ name, size }) {
        const id = '22222222-2222-4222-8222-222222222222';
        wsUploads.set(id, { name, size, offset: 0 });
        return { id, chunkSize: 256 * 1024 };
      },
      async uploadChunk() { throw new Error('workspace must not receive ultra upload chunks'); },
      async uploadStatus() { throw new Error('workspace must not receive ultra upload status'); },
    };
    let quotaCalls = 0;
    const multiAdapter = {
      forAccount(account) {
        return account === 'ultra' ? ultraAdapter : wsWithUpload;
      },
      async listAccounts() {
        return [
          { id: 'workspace', name: 'Workspace', role: 'company', configured: true, status: 'connected', reason: null },
          { id: 'ultra', name: 'Ultra', role: 'personal', configured: true, status: 'connected', reason: null },
        ];
      },
      async quota(account) {
        quotaCalls += 1;
        const wsQuota = { account: 'workspace', name: 'Workspace', role: 'company', available: true, email: 'floralia@laa-inc.com', limitBytes: 30, usageBytes: 10, usageInDriveBytes: 9, usageInDriveTrashBytes: 1, freeBytes: 20 };
        const ultraQuota = { account: 'ultra', name: 'Ultra', role: 'personal', available: false, reason: 'drive_not_configured', email: null, limitBytes: null, usageBytes: null, usageInDriveBytes: null, usageInDriveTrashBytes: null, freeBytes: null };
        if (account === 'all') return { accounts: [wsQuota, ultraQuota] };
        return account === 'ultra' ? ultraQuota : wsQuota;
      },
    };

    const bridge = await startBridge({ drive: multiAdapter });
    try {
      const token = await pairDevice(bridge, ['media:read', 'media:write']);
      const noToken = await bridge.request('/v1/drive/accounts');
      assert.equal(noToken.status, 401);
      const readOnly = await pairDevice(bridge, ['brain:read']);
      assert.equal((await bridge.request('/v1/drive/accounts', { token: readOnly })).status, 403);
      assert.equal((await bridge.request('/v1/drive/quota', { token: readOnly })).status, 403);

      const accounts = await bridge.request('/v1/drive/accounts', { token });
      assert.equal(accounts.status, 200);
      assert.deepEqual(accounts.body.data.accounts.map((a) => a.id), ['workspace', 'ultra']);

      const quotaAll = await bridge.request('/v1/drive/quota?account=all', { token });
      assert.equal(quotaAll.status, 200);
      assert.equal(quotaAll.body.data.accounts[1].available, false);
      assert.equal(quotaAll.body.data.accounts[1].limitBytes, null);
      assert.equal((await bridge.request('/v1/drive/quota?account=bad', { token })).status, 400);
      assert.ok(quotaCalls >= 1);

      const wsPage = await bridge.request('/v1/drive/files?pageSize=1', { token });
      assert.equal(wsPage.status, 200);
      assert.equal(wsPage.body.data.items[0].id, 'folder_root_1');

      const ultraPage = await bridge.request('/v1/drive/files?account=ultra&pageSize=1', { token });
      assert.equal(ultraPage.status, 200);
      assert.equal(ultraPage.body.data.items[0].id, 'ultra_root_1');
      assert.equal((await bridge.request(`/v1/drive/files?account=ultra&pageSize=1&cursor=${encodeURIComponent(wsPage.body.data.nextCursor)}`, { token })).status, 400);
      assert.equal((await bridge.request(`/v1/drive/files?account=ultra&pageSize=1&cursor=${encodeURIComponent(ultraPage.body.data.nextCursor)}`, { token })).status, 200);
      assert.equal((await bridge.request('/v1/drive/files?account=unknown', { token })).status, 400);

      assert.equal((await bridge.request('/v1/drive/files/ultra_file_1', { token })).status, 404);
      assert.equal((await bridge.request('/v1/drive/files/ultra_file_1?account=ultra', { token })).status, 200);

      const rangeResp = await fetch(`${bridge.base}/v1/drive/files/ultra_file_1/content?account=ultra`, {
        headers: { authorization: `Bearer ${token}`, range: 'bytes=0-4' },
      });
      assert.equal(rangeResp.status, 206);
      assert.equal(await rangeResp.text(), 'ULTRA');

      const thumbResp = await fetch(`${bridge.base}/v1/drive/files/ultra_file_1/thumbnail?account=ultra`, {
        headers: { authorization: `Bearer ${token}` },
      });
      assert.equal(thumbResp.status, 200);

      const exportResp = await fetch(`${bridge.base}/v1/drive/files/ultra_doc_1/export?mimeType=application%2Fpdf&account=ultra`, {
        headers: { authorization: `Bearer ${token}` },
      });
      assert.equal(exportResp.status, 200);
      assert.equal(exportResp.headers.get('content-type'), 'application/pdf');
      assert.match(await exportResp.text(), /^%PDF-1\.7/);

      const conflict = await bridge.request('/v1/drive/uploads?account=workspace', {
        method: 'POST', token, key: 'up-conflict', body: { name: 'a.bin', mimeType: 'application/octet-stream', size: 4, account: 'ultra' },
      });
      assert.equal(conflict.status, 400);

      const started = await bridge.request('/v1/drive/uploads', {
        method: 'POST', token, key: 'up-ultra', body: { name: 'u.bin', mimeType: 'application/octet-stream', size: 4, account: 'ultra' },
      });
      assert.equal(started.status, 201);
      const uid = started.body.data.id;
      const crossChunk = await fetch(`${bridge.base}/v1/drive/uploads/${uid}/chunks/0?account=workspace`, {
        method: 'PUT',
        headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json', 'idempotency-key': 'up-cross' },
        body: Buffer.from('test'),
      });
      assert.equal(crossChunk.status, 409);
      assert.equal((await crossChunk.json()).error.code, 'upload_account_mismatch');

      const okChunk = await fetch(`${bridge.base}/v1/drive/uploads/${uid}/chunks/0`, {
        method: 'PUT',
        headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json', 'idempotency-key': 'up-ok' },
        body: Buffer.from('test'),
      });
      assert.equal(okChunk.status, 200);
      assert.equal((await okChunk.json()).data.completed, true);
      assert.equal((await bridge.request(`/v1/drive/uploads/${uid}`, { token })).body.data.completed, true);
      assert.equal((await bridge.request(`/v1/drive/uploads/${uid}?account=workspace`, { token })).status, 409);
    } finally {
      await bridge.close();
    }
  });
});

describe('drive folder metadata cache for deep-link ancestor resolution', () => {
  it('caches folder metadata per account, warms from listings, never caches files, and respects refresh=1 and TTL', async () => {
    let clock = 1_700_000_000_000;
    const gets = [];
    const wsFolders = {
      folder_root_1: folder('folder_root_1', 'Studio'),
      folder_leaf_1: folder('folder_leaf_1', '納品', ['folder_root_1']),
      file_video_1: { ...file('file_video_1', 'PR.mp4', VIDEO), parents: ['folder_leaf_1'] },
    };
    const ultraFolders = {
      folder_root_1: folder('folder_root_1', 'UltraStudio'),
    };
    const makeAdapter = (account, map) => ({
      async list() {
        return { items: Object.values(map).map(({ body: _b, ...pub }) => pub), nextPageToken: null, incompleteSearch: false };
      },
      async get(id) {
        gets.push(`${account}:${id}`);
        const item = map[id];
        if (!item) return null;
        const { body: _b, ...pub } = item;
        return { item: pub };
      },
      async open() { return null; },
    });
    const ws = makeAdapter('workspace', wsFolders);
    const ultra = makeAdapter('ultra', ultraFolders);
    const bridge = await startBridge({
      now: () => clock,
      drive: { ...ws, forAccount: (acct) => (acct === 'ultra' ? ultra : ws) },
    });
    try {
      const token = await pairDevice(bridge);
      // 1. Repeated folder metadata GET hits cache on the second request.
      assert.equal((await bridge.request('/v1/drive/files/folder_leaf_1', { token })).body.data.name, '納品');
      assert.equal((await bridge.request('/v1/drive/files/folder_leaf_1', { token })).body.data.name, '納品');
      assert.deepEqual(gets, ['workspace:folder_leaf_1']);

      // 2. Account isolation: ultra with same folder ID does NOT hit workspace cache.
      assert.equal((await bridge.request('/v1/drive/files/folder_root_1?account=ultra', { token })).body.data.name, 'UltraStudio');
      assert.equal((await bridge.request('/v1/drive/files/folder_root_1?account=workspace', { token })).body.data.name, 'Studio');
      assert.deepEqual(gets, ['workspace:folder_leaf_1', 'ultra:folder_root_1', 'workspace:folder_root_1']);

      // 3. Files are NEVER cached (permissions/versions must stay fresh).
      assert.equal((await bridge.request('/v1/drive/files/file_video_1', { token })).status, 200);
      assert.equal((await bridge.request('/v1/drive/files/file_video_1', { token })).status, 200);
      assert.equal(gets.filter((x) => x === 'workspace:file_video_1').length, 2);

      // 4. refresh=1 bypasses the folder cache; TTL expiry also re-fetches.
      const beforeRefresh = gets.length;
      assert.equal((await bridge.request('/v1/drive/files/folder_leaf_1?refresh=1', { token })).status, 200);
      assert.equal(gets.length, beforeRefresh + 1);

      clock += 6 * 60 * 1000;
      assert.equal((await bridge.request('/v1/drive/files/folder_leaf_1', { token })).status, 200);
      assert.equal(gets.length, beforeRefresh + 2);

      // 5. listFiles warms folder cache after TTL expiry so subsequent folder GET needs 0 adapter gets.
      clock += 6 * 60 * 1000;
      const beforeList = gets.length;
      assert.equal((await bridge.request('/v1/drive/files?account=workspace', { token })).status, 200);
      assert.equal((await bridge.request('/v1/drive/files/folder_root_1', { token })).body.data.name, 'Studio');
      assert.equal((await bridge.request('/v1/drive/files/folder_leaf_1', { token })).body.data.name, '納品');
      assert.equal(gets.length, beforeList);
    } finally {
      await bridge.close();
    }
  });
});
