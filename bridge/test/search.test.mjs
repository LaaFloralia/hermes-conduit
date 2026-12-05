import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, mkdirSync, writeFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { normalizeJa, tokenizeQuery, parseShortRef, makeSnippet } from '../src/search/normalize.mjs';
import { isInternalText } from '../src/search/internal-filter.mjs';
import { createSearchIndex, searchBrainOwner } from '../src/search/index.mjs';
import { createSearchService } from '../src/search/service.mjs';
import { createSearchRoutes } from '../src/routes/search.mjs';
import { createBrainVault } from '../src/brain/vault.mjs';
import { createBridge } from '../src/http.mjs';
import { createStore } from '../src/store.mjs';
import { hashToken } from '../src/auth.mjs';

function tmp() {
  return mkdtempSync(join(tmpdir(), 'laa-search-test-'));
}

function memoryPolicy() {
  return {
    zones: [
      { zone: 'inbox', prefix: 'Inbox', default: false, jev: false },
      { zone: 'memory', prefix: 'Memory', default: true, jev: true },
    ],
    root_zone: { zone: 'root', default: true, jev: true },
    guide_zone: { zone: 'guide', default: true, jev: true },
    unclassified_zone: { zone: 'unclassified', default: false, jev: false },
  };
}

test('normalizeJa folds Japanese and tokenize/short refs follow the contract', () => {
  assert.equal(normalizeJa(' ＳＥＲＶＥＲ　ぱすわーどー '), 'server パスワードー');
  assert.equal(normalizeJa('スクリンショット', { stripProlonged: true }), 'スクリンショット');
  assert.equal(normalizeJa('パスワードー', { stripProlonged: true }), 'パスワド');
  assert.deepEqual(tokenizeQuery('alpha "two words"　beta'), ['alpha', 'two words', 'beta']);
  assert.equal(parseShortRef('Ｔ－０１２'), 'T12');
  assert.equal(parseShortRef('t12'), 'T12');
  assert.equal(parseShortRef('x12'), null);
});

test('internal filter covers machine turns and structured result slips', () => {
  assert.equal(isInternalText('[LAA-internal] secret'), true);
  assert.equal(isInternalText('Client request ID: laa-bridge-99'), true);
  assert.equal(isInternalText('Origin / owner: laa-bridge (session s)'), true);
  assert.equal(isInternalText('{"schema":"laa.design.v1"}'), true);
  assert.equal(isInternalText('RESULT: done\nREQUEST: x\nCHANGED: y'), true);
  assert.equal(isInternalText('hidden', { displayKind: 'monet_inbox' }), true);
  assert.equal(isInternalText('ordinary body', { audience: 'internal' }), true);
  assert.equal(isInternalText('Request: 通常のメモ without result'), false);
  assert.equal(isInternalText('社長への通常の返答です'), false);
  const snippet = makeSnippet('visible hit\nRESULT: done\nREQUEST: hidden', 'visible', 180, isInternalText);
  assert.equal(snippet.includes('RESULT'), false);
});

test('sqlite index handles trigram, loose prolonged sound, short refs, and incremental sync', () => {
  const dir = tmp();
  try {
    const index = createSearchIndex({ dbPath: join(dir, 'search.sqlite') });
    const docs = [
      { id: 's1', domain: 'session', title: 'スクリンショットの手順', body: '画面収録と注釈', link: 'laa://work/sessions/s1', ref: 'S12', mtimeMs: 1, sizeBytes: 1 },
      { id: 'd1', domain: 'doc', title: '税務メモ', body: '確定申告の準備', link: 'laa://brain/x', mtimeMs: 2, sizeBytes: 2 },
      { id: 'r1', domain: 'doc', title: 'restricted note', body: 'hidden zone', link: 'laa://brain/r', restricted: true, mtimeMs: 3, sizeBytes: 3 },
    ];
    assert.deepEqual(index.syncSource('fixture', docs), { scanned: 3, changed: 3, removed: 0 });
    assert.deepEqual(index.syncSource('fixture', docs), { scanned: 3, changed: 0, removed: 0 });
    assert.equal(index.search({ query: 'スクリーンショット' })[0]?.id, 's1');
    assert.equal(index.search({ query: 'スクリンショット' })[0]?.id, 's1');
    assert.equal(index.search({ query: '税' })[0]?.id, 'd1');
    assert.equal(index.search({ query: 'Ｓ－０１２' })[0]?.id, 's1');
    assert.equal(index.search({ query: 'hidden' }).length, 0);
    assert.equal(index.search({ query: 'hidden', includeRestricted: true })[0]?.id, 'r1');
    index.close();
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('machine-only lines are neither indexed nor returned as owner-search evidence', () => {
  const dir = tmp();
  try {
    const index = createSearchIndex({ dbPath: join(dir, 'search.sqlite') });
    index.syncSource('fixture', [
      { id: 'visible', domain: 'doc', title: 'ordinary', body: 'RESULT: done\nREQUEST: hidden\nvisible evidence', link: 'laa://brain/v', mtimeMs: 1, sizeBytes: 1 },
    ]);
    assert.equal(index.search({ query: 'hidden' }).length, 0);
    assert.equal(index.search({ query: 'visible' })[0]?.snippet.includes('RESULT'), false);
    index.close();
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('brain owner lexical search can return fifty hits without judging relevance', () => {
  const dir = tmp();
  try {
    const root = join(dir, 'brain');
    mkdirSync(join(root, 'Memory'), { recursive: true });
    for (let n = 1; n <= 15; n += 1) {
      writeFileSync(join(root, 'Memory', `note-${n}.md`), `# note ${n}\n【記入】 owner fact ${n}\n`);
    }
    const policy = memoryPolicy();
    const vault = createBrainVault({ root, policy, createPrefixes: ['Memory'] });
    const hits = searchBrainOwner({ query: '記入', k: 50, vault, policy });
    assert.equal(hits.length, 15);
    assert.equal(hits.every((hit) => hit.relevanceStatus === 'unjudged' && hit.lines === null), true);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('service merges work/docs, separates drive accounts, and degrades remote failures', async () => {
  const dir = tmp();
  try {
    const brain = join(dir, 'brain');
    mkdirSync(join(brain, 'Memory'), { recursive: true });
    writeFileSync(join(brain, 'Memory', 'note.md'), '# Search design\n統合検索の設計\n');
    const service = createSearchService({
      storeDir: dir,
      brainRoot: brain,
      policyFile: join(dir, 'missing-policy.json'),
      readSessions: () => [{ id: 'ses_0123456789abcdef', name: 'Search implementation', phase: 'active', updatedAt: '2026-11-29T00:00:00Z' }],
      readStudio: async () => [{ id: 'fixture-work', title: 'Search artwork', updatedAt: '2026-11-29T00:00:00Z' }],
      readDrive: async ({ account }) => {
        if (account === 'ultra') throw new Error('offline');
        return [{ id: 'drive-1', name: 'Search asset', kind: 'file', modifiedAt: '2026-11-29T00:00:00Z' }];
      },
    });
    // Missing policy keeps Brain private rather than accidentally indexing it.
    const result = await service.search({ query: 'Search', limit: 5 });
    assert.equal(result.groups.some((group) => group.domain === 'session'), true);
    assert.equal(result.groups.some((group) => group.domain === 'drive_workspace'), true);
    assert.equal(result.groups.some((group) => group.domain === 'drive_ultra'), false);
    const studio = result.groups.find((group) => group.domain === 'studio');
    assert.equal(studio?.label, 'Astrantia');
    assert.equal(studio?.items[0]?.link, 'laa://studio/fixture-work');
    assert.deepEqual(result.degradedDomains, ['drive_ultra']);
    service.close();
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('service indexes default Brain notes and hides restricted notes without owner scope', async () => {
  const dir = tmp();
  try {
    const brain = join(dir, 'brain');
    mkdirSync(join(brain, 'Memory'), { recursive: true });
    mkdirSync(join(brain, 'Inbox'), { recursive: true });
    writeFileSync(join(brain, 'Memory', 'design.md'), '# Search design\n統合検索の設計\n');
    writeFileSync(join(brain, 'Inbox', 'restricted.md'), '# Search restricted\n制限付き検索\n');
    const policyFile = join(dir, 'policy.json');
    writeFileSync(policyFile, JSON.stringify(memoryPolicy()));
    const service = createSearchService({ storeDir: dir, brainRoot: brain, policyFile });
    const visible = await service.search({ query: '検索', domains: ['doc'], limit: 10 });
    assert.equal(visible.groups[0].items.some((item) => item.title === 'Search design'), true);
    assert.equal(visible.groups[0].items.some((item) => item.title === 'Search restricted'), false);
    const owner = await service.search({ query: '検索', domains: ['doc'], limit: 10, includeRestricted: true });
    assert.equal(owner.groups[0].items.some((item) => item.title === 'Search restricted'), true);
    service.close();
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('search route validates query/domain/scope and returns the service envelope', async () => {
  const service = {
    search: async (input) => ({ query: input.query, normalizedQuery: input.query, tookMs: 1, groups: [], degradedDomains: [], alstroemeriaUrl: null }),
    spotlight: async ({ limit }) => ({ items: [{ id: 's1', limit }], updatedAt: '2026-11-29T00:00:00.000Z' }),
    readHqDoc: (id) => (id === 'bf_aHEvcmVhZG1lLm1k' ? { id, path: 'hq/readme.md', title: 'Readme', text: 'HQ text' } : null),
  };
  const routes = createSearchRoutes({ service });
  const searchRoute = routes.find((r) => r.path === '/v1/search');
  const spotlightRoute = routes.find((r) => r.path === '/v1/search/spotlight');
  const docRoute = routes.find((r) => r.path === '/v1/search/doc');
  const good = await searchRoute.handler({
    req: { url: '/v1/search?q=design&limit=5&domains=staff,chat,session,doc' },
    device: { scopes: ['sessions:read'] },
  });
  assert.equal(good.status, 200);
  assert.equal(good.data.query, 'design');
  await assert.rejects(() => searchRoute.handler({ req: { url: '/v1/search?q=' }, device: { scopes: [] } }), (error) => error.code === 'query_invalid');
  await assert.rejects(() => searchRoute.handler({ req: { url: '/v1/search?q=x&domains=nope' }, device: { scopes: [] } }), (error) => error.code === 'domain_invalid');
  await assert.rejects(() => searchRoute.handler({ req: { url: '/v1/search?q=x&includeRestricted=1' }, device: { scopes: [] } }), (error) => error.code === 'scope_required');
  const owner = await searchRoute.handler({ req: { url: '/v1/search?q=x&includeRestricted=1' }, device: { scopes: ['brain:owner'] } });
  assert.equal(owner.status, 200);
  assert.equal((await spotlightRoute.handler({ req: { url: '/v1/search/spotlight?limit=10' }, device: { scopes: ['sessions:read'] } })).data.items.length, 1);
  assert.equal((await docRoute.handler({ req: { url: '/v1/search/doc?id=bf_aHEvcmVhZG1lLm1k' }, device: { scopes: ['sessions:read'] } })).data.title, 'Readme');
  assert.throws(() => docRoute.handler({ req: { url: '/v1/search/doc?id=bad' }, device: { scopes: ['sessions:read'] } }), (error) => error.code === 'doc_id_invalid');
});

test('http handler wires unified search, spotlight, hq docs, owner brain FTS5, and lab lane isolation', async () => {
  const dir = tmp();
  const cleanupFns = [];
  try {
    const brain = join(dir, 'brain');
    const hq = join(dir, 'hq');
    mkdirSync(join(brain, 'Memory'), { recursive: true });
    mkdirSync(join(brain, 'Inbox'), { recursive: true });
    mkdirSync(join(hq, 'tools'), { recursive: true });
    writeFileSync(join(brain, 'Memory', 'searchable.md'), '# Searchable Note\nローカル外に共有できる設計\n【記入】 未記入\n');
    writeFileSync(join(brain, 'Inbox', 'private.md'), '# Private Draft\n極秘の限定メモ\n');
    writeFileSync(join(hq, 'tools', 'GUIDE.md'), '# Guide\nLAA運用マニュアル\n');
    const policyFile = join(dir, 'policy.json');
    writeFileSync(policyFile, JSON.stringify(memoryPolicy()));
    writeFileSync(join(dir, 'owner-tasks.json'), JSON.stringify({
      schema: 1, initialized: true, createdAt: '2026-11-29T00:00:00Z', updatedAt: '2026-11-29T00:00:00Z',
      tasks: { 'task-1': { id: 'task-1', title: '統合検索のリリース確認', status: 'todo', updatedAt: '2026-11-29T01:00:00Z' } },
      operations: {}, tombstones: {}, imports: {}, linearMap: {},
    }));
    const token = 'test-token-search-123';
    const store = createStore({ dir });
    store.mutate((state) => {
      state.devices.dev1 = { id: 'dev1', tokenHash: hashToken(token), scopes: ['sessions:read', 'brain:read', 'brain:owner'], revokedAt: null };
    });
    const bridge = createBridge({
      store,
      drive: null,
      routeOptions: {
        brain: { vaultRoot: brain, policyFile, gates: { git: async () => ({}), disk: async () => ({}), sync: async () => ({}) } },
        search: { hqRoot: hq, alstroemeriaUrl: 'https://alstroemeria.invalid' },
        sessions: { live: false, registerCleanup: (fn) => cleanupFns.push(fn) },
        usage: { capacitySource: { read: () => [], close() {} } },
        routines: { read: async () => ({ data: [] }) },
        staff: { path: join(dir, 'roster.yaml') },
        calls: { file: join(dir, 'staff-call-engine.json'), hermesEnvFile: join(dir, 'hermes-personal.env.tpl') },
        campaigns: { command: [process.execPath, '-e', 'process.exit(1)'] },
      },
    });
    const addr = await bridge.listen({ port: 0, host: '127.0.0.1' });
    const invoke = async (path) => {
      const response = await fetch(`http://127.0.0.1:${addr.port}${path}`, {
        headers: { authorization: `Bearer ${token}` },
      });
      return { status: response.status, body: await response.json() };
    };
    try {
      const res1 = await invoke('/v1/search?q=' + encodeURIComponent('マニュアル'));
      assert.equal(res1.status, 200);
      assert.equal(res1.body.data.alstroemeriaUrl, 'https://alstroemeria.invalid');
      const hqItem = res1.body.data.groups.find((g) => g.domain === 'doc')?.items.find((i) => i.title === 'Guide');
      assert.ok(hqItem);
      assert.equal(hqItem.link.startsWith('laa://search/doc/bf_'), true);
      const hqDocId = hqItem.link.split('/').pop();
      const docRes = await invoke(`/v1/search/doc?id=${hqDocId}`);
      assert.equal(docRes.status, 200);
      assert.equal(docRes.body.data.path, 'hq/tools/GUIDE.md');

      const brainRes = await invoke('/v1/brain/search?audience=owner&k=50&q=' + encodeURIComponent('【記入】'));
      assert.equal(brainRes.status, 200);
      assert.equal(brainRes.body.data.results.some((r) => r.path === 'Memory/searchable.md'), true);

      const spotRes = await invoke('/v1/search/spotlight?limit=50');
      assert.equal(spotRes.status, 200);
      assert.equal(spotRes.body.data.items.some((i) => i.domain === 'task'), true);
    } finally {
      await bridge.close();
      for (const fn of cleanupFns) fn();
    }
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('search index and spotlight guard out-of-range timestamps and self-heal unsafe 64-bit mtime_ms rows', async () => {
  const dir = tmp();
  try {
    const dbPath = join(dir, 'search-index.sqlite');
    // Seed a legacy DB containing an unsafe 64-bit mtime_ms (exceeding Number.MAX_SAFE_INTEGER)
    // and an out-of-range updated_at_ms (> 8.64e15 ms), which previously caused HTTP 500 RangeError.
    const seeded = createSearchIndex({ dbPath });
    seeded.db.exec(`
      INSERT INTO docs (
        id, domain, title, subtitle, ref, link, updated_at_ms, local_only, restricted,
        source_kind, mtime_ms, size_bytes, norm_title, norm_body, body_preview
      ) VALUES
        ('studio:legacy-unsafe', 'studio', 'Legacy Studio', '', NULL, 'laa://studio/legacy', 0, 0, 0, 'work', 710641263837063936, 10, 'legacy studio', 'legacy', 'legacy'),
        ('doc:bad-date', 'doc', 'Bad Date Doc', 'Memory/bad.md', NULL, 'laa://brain/bad', 9000000000000000, 0, 0, 'brain', 100, 10, 'bad date doc', 'bad', 'bad');
    `);
    seeded.close();

    // Opening the index must self-heal unsafe rows so syncSource/spotlightItems/search never throw RangeError.
    const index = createSearchIndex({ dbPath });
    assert.deepEqual(
      index.syncSource('work', [
        { id: 'task:good', domain: 'task', title: 'Valid Task', body: 'ok', link: 'laa://work/tasks/1', updatedAtMs: 1796452625233, mtimeMs: 1796452625233, sizeBytes: 2 },
        { id: 'doc:overflow-ts', domain: 'doc', title: 'Overflow Timestamp', body: 'safe body', link: 'laa://brain/overflow', updatedAtMs: 9e15, mtimeMs: 9e18, sizeBytes: 9 },
      ]),
      { scanned: 2, changed: 2, removed: 0 },
    );
    const spot = index.spotlightItems({ limit: 50 });
    const overflow = spot.find((item) => item.id === 'doc:overflow-ts');
    assert.ok(overflow);
    assert.equal(overflow.updatedAt, null);
    assert.equal(index.search({ query: 'Overflow' })[0]?.updatedAt, null);
    index.close();

    // Studio items with missing updatedAt must hash to a safe JS integer mtime_ms and survive repeated sync + spotlight.
    const service = createSearchService({
      storeDir: dir,
      readStudio: async () => [
        { id: 'studio-no-ts-1', title: 'Studio Work Alpha' },
        { id: 'studio-no-ts-2', title: 'Studio Work Beta' },
        { id: 'studio-no-ts-3', title: 'Studio Work Gamma' },
      ],
      readSessions: () => [{ id: 'ses_bad', name: 'Bad Date Session', updatedAt: 9_000_000_000_000_000 }],
    });
    const first = await service.spotlight({ limit: 50 });
    assert.equal(first.items.some((item) => item.id === 'session:ses_bad' && item.updatedAt === null), true);
    await service.sync({ force: true });
    const second = await service.spotlight({ limit: 50 });
    assert.equal(second.items.some((item) => item.id === 'session:ses_bad'), true);
    service.close();
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
