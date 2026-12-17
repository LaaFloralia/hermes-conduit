import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { projectsCommand } from '../src/cli-projects.mjs';
import {
  extractAreaAndSummary,
  extractDetailExcerpt,
  SPECIFICATION_MAX_BYTES,
  synthesizeProjectSpecification,
} from '../src/routes/project-specification.mjs';
import { createProjectStore } from '../src/routes/projects.mjs';
import { startBridge } from './helpers.mjs';

async function boot(t) {
  const api = await startBridge();
  t.after(() => api.close());
  const token = await api.token();
  return { api, token };
}

test('extractAreaAndSummary strips redundant project prefix and keeps distinct area prefixes', () => {
  assert.deepEqual(
    extractAreaAndSummary('Hortensia｜Taskを削除してFreesiaへ移管', 'Hortensia'),
    { area: null, summary: 'Taskを削除してFreesiaへ移管' },
  );
  assert.deepEqual(
    extractAreaAndSummary('Projects｜全Project内に最新仕様セクションを追加', 'Hortensia'),
    { area: 'Projects', summary: '全Project内に最新仕様セクションを追加' },
  );
  assert.deepEqual(
    extractAreaAndSummary('Console｜裏側と表側を完全分離する', 'Alstroemeria'),
    { area: null, summary: '裏側と表側を完全分離する' },
  );
  assert.deepEqual(
    extractAreaAndSummary('単体タイトルのみの仕様', 'Studio'),
    { area: null, summary: '単体タイトルのみの仕様' },
  );
});

test('extractDetailExcerpt cleans intake boilerplate and avoids duplicating title', () => {
  assert.equal(
    extractDetailExcerpt('原文（■依頼）：・未消化要件も含めて最新仕様を確認可能にする', 'Projects｜最新仕様セクション'),
    '未消化要件も含めて最新仕様を確認可能にする',
  );
  assert.equal(extractDetailExcerpt('同じ文言', '同じ文言'), null);
  assert.equal(extractDetailExcerpt('   \n  ', 'Title'), null);
});

test('project detail and /specification synthesize always-current specs across open and completed requirements without altering requirements', async (t) => {
  const { api, token } = await boot(t);
  const created = await api.request('/v1/projects', {
    method: 'POST',
    token,
    key: 'spec-create-1',
    body: {
      name: 'Hortensia',
      instructions: 'Hortensiaの会話、Work、予定、通話、通知とBridgeを扱う。\n\n社長の今回の依頼を優先し、正本に従う。',
    },
  });
  assert.equal(created.status, 201);
  let proj = created.body.data;
  assert.equal(proj.specification.counts.total, 0);
  assert.equal(proj.specification.sections.length, 0);
  assert.match(proj.specification.overview, /^Hortensiaの会話、Work/);

  // Add completed, in_progress, awaiting_decision, not_started, and withdrawn requirements
  const addReq = async (key, body) => {
    const res = await api.request(`/v1/projects/${proj.id}/requirements`, {
      method: 'POST',
      token,
      key,
      headers: { 'if-match': proj.etag },
      body,
    });
    assert.equal(res.status, 201);
    proj = res.body.data;
    return proj.requirements.at(-1);
  };

  const r1 = await addReq('spec-r1', {
    title: 'Hortensia｜福岡市の天気アイコンをChat上部とウィジェットへ表示',
    source: 'owner',
    status: 'completed',
  });
  const r2 = await addReq('spec-r2', {
    title: 'Projects｜全Project内に未消化要件も含めた最新「仕様」セクションを追加',
    details: '原文（■依頼）：・確認すればもうすでに指示した仕様かがわかるようにする',
    source: 'owner',
    status: 'in_progress',
  });
  const r3 = await addReq('spec-r3', {
    title: 'Plan｜CalendarとRoutineをHortensiaに維持・最適化する',
    source: 'owner',
    status: 'not_started',
  });
  const r4 = await addReq('spec-r4', {
    title: '取下げ予定の仮要件',
    source: 'ai',
    status: 'not_started',
  });

  // Withdraw r4; must be excluded from specification without deleting r1..r3
  const withdrew = await api.request(`/v1/projects/${proj.id}/requirements/${r4.id}`, {
    method: 'DELETE',
    token,
    key: 'spec-w4',
    headers: { 'if-match': proj.etag },
    body: { reason: '重複のため取下げ' },
  });
  assert.equal(withdrew.status, 200);
  proj = withdrew.body.data;

  // Verify existing requirement items remain completely intact (Invariant R1)
  assert.deepEqual(proj.requirements.map((r) => r.id), [r1.id, r2.id, r3.id]);
  assert.equal(proj.requirements[0].title, r1.title);
  assert.equal(proj.requirements[1].details, r2.details);

  // Verify synthesized specification on detail
  const spec = proj.specification;
  assert.deepEqual(spec.counts, {
    total: 3,
    open: 2,
    completed: 1,
    owner: 3,
    ai: 0,
    inProgress: 1,
    awaitingDecision: 0,
    notStarted: 1,
  });
  assert.equal(spec.sections.length, 2);
  assert.equal(spec.sections[0].kind, 'open');
  assert.equal(spec.sections[0].count, 2);
  // Newest-first ordering inside open section: r3 (order 2) before r2 (order 1)
  assert.deepEqual(spec.sections[0].items.map((item) => item.requirementId), [r3.id, r2.id]);
  assert.equal(spec.sections[0].items[0].area, 'Plan');
  assert.equal(spec.sections[0].items[1].area, 'Projects');
  assert.equal(spec.sections[0].items[1].detailExcerpt, '確認すればもうすでに指示した仕様かがわかるようにする');
  assert.equal(spec.sections[1].kind, 'implemented');
  assert.equal(spec.sections[1].items[0].requirementId, r1.id);
  assert.equal(spec.sections[1].items[0].area, null);
  assert.equal(spec.sections[1].items[0].summary, '福岡市の天気アイコンをChat上部とウィジェットへ表示');
  assert.equal(spec.markdown, undefined, 'detail response keeps payload lean without duplicating markdown');

  // Verify lightweight summary on list view
  const listRes = await api.request('/v1/projects', { token });
  assert.equal(listRes.status, 200);
  const listed = listRes.body.data.items.find((item) => item.id === proj.id);
  assert.equal(listed.specificationSummary.totalCount, 3);
  assert.equal(listed.specificationSummary.openCount, 2);
  assert.equal(listed.specificationSummary.completedCount, 1);
  assert.equal('specification' in listed, false, 'list must not embed full specification sections');

  // Verify dedicated GET /v1/projects/{id}/specification with markdown & 304 ETag
  const specRes = await api.request(`/v1/projects/${proj.id}/specification`, { token });
  assert.equal(specRes.status, 200);
  assert.equal(specRes.body.data.id, proj.id);
  assert.match(specRes.body.data.specification.markdown, /^# Hortensia 仕様/m);
  assert.match(specRes.body.data.specification.markdown, /未消化・反映予定の仕様（2件）/);
  assert.match(specRes.body.data.specification.markdown, /反映済みの仕様（1件）/);
  assert.match(specRes.body.data.specification.markdown, /\*\*Projects\*\*｜全Project内に未消化要件も含めた最新「仕様」セクションを追加/);
  const specEtag = specRes.headers.get('etag');
  assert.ok(specEtag);

  const notModified = await api.request(`/v1/projects/${proj.id}/specification`, {
    token,
    headers: { 'if-none-match': specEtag },
  });
  assert.equal(notModified.status, 304);

  // Completing r2 immediately refreshes specification and invalidates ETag
  const completedR2 = await api.request(`/v1/projects/${proj.id}/requirements/${r2.id}`, {
    method: 'PATCH',
    token,
    key: 'spec-complete-r2',
    headers: { 'if-match': proj.etag },
    body: { status: 'completed' },
  });
  assert.equal(completedR2.status, 200);
  assert.equal(completedR2.body.data.specification.counts.open, 1);
  assert.equal(completedR2.body.data.specification.counts.completed, 2);
  assert.notEqual(completedR2.body.data.specification.hash, spec.hash);

  const refreshed = await api.request(`/v1/projects/${proj.id}/specification`, {
    token,
    headers: { 'if-none-match': specEtag },
  });
  assert.equal(refreshed.status, 200);
  assert.equal(refreshed.body.data.specification.counts.open, 1);
});

test('PATCH /v1/projects/{id} updates and clears curated specification body with validation and tracks newer requirements', async (t) => {
  const { api, token } = await boot(t);
  const created = await api.request('/v1/projects', {
    method: 'POST',
    token,
    key: 'spec-body-create',
    body: {
      name: 'Freesia',
      specification: '独立メモ・社長タスク管理アプリ（iOS・Mac Catalyst）。\nBrain/HQのRead・Edit分離と社長タスク専用タブを持つ。',
    },
  });
  assert.equal(created.status, 201);
  let proj = created.body.data;
  assert.equal(proj.specification.version, 1);
  assert.match(proj.specification.body, /^独立メモ・社長タスク管理アプリ/);
  assert.equal(proj.specificationSummary.hasBody, true);
  assert.equal(proj.specificationSummary.version, 1);

  // Reject oversize specification body
  const tooBig = await api.request(`/v1/projects/${proj.id}`, {
    method: 'PATCH',
    token,
    key: 'spec-body-oversize',
    headers: { 'if-match': proj.etag },
    body: { specification: 'a'.repeat(SPECIFICATION_MAX_BYTES + 1) },
  });
  assert.equal(tooBig.status, 400);
  assert.equal(tooBig.body.error.code, 'payload_invalid');

  // Update body
  const patched = await api.request(`/v1/projects/${proj.id}`, {
    method: 'PATCH',
    token,
    key: 'spec-body-patch',
    headers: { 'if-match': proj.etag },
    body: { specification: '最新仕様概要: Read/Edit独立タブ + 社長タスク + アイデア管理。' },
  });
  assert.equal(patched.status, 200);
  proj = patched.body.data;
  assert.equal(proj.specification.version, 2);
  assert.equal(proj.specification.body, '最新仕様概要: Read/Edit独立タブ + 社長タスク + アイデア管理。');

  // Wait 2ms and add a requirement so newRequirementsSinceBody becomes 1
  await new Promise((resolve) => setTimeout(resolve, 5));
  const added = await api.request(`/v1/projects/${proj.id}/requirements`, {
    method: 'POST',
    token,
    key: 'spec-body-req',
    headers: { 'if-match': proj.etag },
    body: { title: 'Freesia｜旧BrainをSyncTrain連携追加', source: 'owner', status: 'not_started' },
  });
  assert.equal(added.status, 201);
  proj = added.body.data;
  assert.equal(proj.specification.newRequirementsSinceBody, 1);

  // Clear body with whitespace / null
  const cleared = await api.request(`/v1/projects/${proj.id}`, {
    method: 'PATCH',
    token,
    key: 'spec-body-clear',
    headers: { 'if-match': proj.etag },
    body: { specification: '   ' },
  });
  assert.equal(cleared.status, 200);
  assert.equal(cleared.body.data.specification.body, null);
  assert.equal(cleared.body.data.specification.version, 3);
  assert.equal(cleared.body.data.specificationSummary.hasBody, false);
});

test('CLI projects spec and spec set work end-to-end against project state', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-spec-cli-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));

  const store = createProjectStore({ file: join(dir, 'projects.json') });
  store.mutate((all) => {
    all.prj_aaaaaaaaaaaa = {
      id: 'prj_aaaaaaaaaaaa',
      name: 'Magnolia',
      nameSource: 'owner',
      instructions: 'Magnoliaは0→1ビジネス基盤を扱う。',
      requirements: [
        {
          id: 'req_111111111111',
          title: 'Magnolia｜campaignをHortensiaから完全移管',
          details: null,
          source: 'owner',
          status: 'not_started',
          sessionIds: [],
          order: 0,
          updatedAt: '2026-12-17T10:00:00.000Z',
        },
      ],
      version: 1,
      createdAt: '2026-12-17T09:00:00.000Z',
      updatedAt: '2026-12-17T10:00:00.000Z',
    };
  });

  const captured = [];
  const origLog = console.log;
  const origWrite = process.stdout.write.bind(process.stdout);
  t.after(() => {
    console.log = origLog;
    process.stdout.write = origWrite;
  });

  console.log = (line) => captured.push(String(line));
  assert.equal(await projectsCommand(['spec', 'set', 'Magnolia'], { text: 'Magnolia基本仕様', json: true }, { stateDir: dir }), 0);
  const setOut = JSON.parse(captured.pop());
  assert.equal(setOut.ok, true);
  assert.equal(setOut.data.specification.body, 'Magnolia基本仕様');

  assert.equal(await projectsCommand(['spec', 'Magnolia'], { json: true }, { stateDir: dir }), 0);
  const getOut = JSON.parse(captured.pop());
  assert.equal(getOut.ok, true);
  assert.equal(getOut.data.specification.counts.open, 1);
  assert.match(getOut.data.specification.markdown, /campaignをHortensiaから完全移管/);

  let md = '';
  process.stdout.write = (chunk) => { md += String(chunk); return true; };
  assert.equal(await projectsCommand(['spec', 'Magnolia'], { markdown: true }, { stateDir: dir }), 0);
  assert.match(md, /^# Magnolia 仕様/m);
  assert.match(md, /Magnolia基本仕様/);
});

test('synthesizeProjectSpecification is pure and never mutates input project or requirements', () => {
  const input = {
    id: 'prj_bbbbbbbbbbbb',
    name: 'Studio',
    instructions: 'Studio制作環境。',
    requirements: [
      { id: 'req_000000000001', title: 'Studio｜3D社員モーション', status: 'completed', source: 'owner', order: 0, updatedAt: '2026-12-16T00:00:00.000Z' },
      { id: 'req_000000000002', title: 'Atalanta｜Design principle統合', status: 'not_started', source: 'owner', order: 1, updatedAt: '2026-12-17T00:00:00.000Z' },
    ],
    updatedAt: '2026-12-17T00:00:00.000Z',
  };
  const before = JSON.stringify(input);
  const spec = synthesizeProjectSpecification(input, { includeMarkdown: true });
  assert.equal(JSON.stringify(input), before);
  assert.equal(spec.counts.total, 2);
  assert.equal(spec.counts.open, 1);
  assert.equal(spec.counts.completed, 1);
});
