import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createOwnerRoutineService, parseOwnerHabitsYaml, serializeOwnerHabitsYaml } from '../src/owner-routines.mjs';
import { startBridge } from './helpers.mjs';

const dirFor = (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-owner-routines-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
};

const SAMPLE_YAML = `# 正本: 社長の習慣
schemaVersion: 1
scheduleLabel: 平日・出勤日
rest:
  fromHabitId: h-sleep
  toHabitId: h-wake-light
habits:
  - id: h-wake-light
    period: 起床後
    time: "06:30"
    name: 起床・光・水
    action: 同じ時刻に起きる。カーテンを開けて外の光を浴び、水500mlを飲む
    firstStep: 時刻どおりに起きて水を1杯飲む
    goalId: g-foundation
    status: adopted
  - id: h-sleep
    period: 就寝前
    time: "23:00"
    name: 就寝
    action: 23:00に消灯する
    firstStep: 消灯する
    goalId: g-foundation
    status: adopted
  - id: h-week-workout
    period: 週3回
    time: null
    name: 筋トレ
    action: 自重サーキット20分
    firstStep: 7分だけ行う
    goalId: g-foundation
    status: draft
`;

test('owner-routines: parses, round-trips YAML losslessly, and matches real Alstroemeria habits.yaml if present', () => {
  const parsed = parseOwnerHabitsYaml(SAMPLE_YAML);
  assert.equal(parsed.schemaVersion, 1);
  assert.equal(parsed.scheduleLabel, '平日・出勤日');
  assert.deepEqual(parsed.rest, { fromHabitId: 'h-sleep', toHabitId: 'h-wake-light' });
  assert.equal(parsed.habits.length, 3);
  assert.equal(parsed.habits[0].time, '06:30');
  assert.equal(parsed.habits[2].time, null);
  assert.equal(parsed.habits[2].status, 'draft');

  const serialized = serializeOwnerHabitsYaml(parsed);
  const reparsed = parseOwnerHabitsYaml(serialized);
  assert.deepEqual(reparsed.habits, parsed.habits);
  assert.deepEqual(reparsed.rest, parsed.rest);
  assert.equal(reparsed.scheduleLabel, parsed.scheduleLabel);

  const realPath = '/Users/laa/hq/owner/habits.yaml';
  if (existsSync(realPath)) {
    const realRaw = readFileSync(realPath, 'utf8');
    const realParsed = parseOwnerHabitsYaml(realRaw);
    assert.ok(realParsed.habits.length >= 10);
    const realReparsed = parseOwnerHabitsYaml(serializeOwnerHabitsYaml(realParsed));
    assert.deepEqual(realReparsed.habits, realParsed.habits);
    assert.deepEqual(realReparsed.rest, realParsed.rest);
  }
});

test('owner-routines: CRUD, reorder, daily checkoffs, and YAML write-back', (t) => {
  const dir = dirFor(t);
  const habitsFile = join(dir, 'habits.yaml');
  writeFileSync(habitsFile, SAMPLE_YAML, 'utf8');
  const service = createOwnerRoutineService({
    dir,
    habitsFile,
    now: () => Date.parse('2026-12-05T00:00:00Z'),
  });

  const initial = service.list({ date: '2026-12-05' });
  assert.equal(initial.date, '2026-12-05');
  assert.equal(initial.items.length, 3);
  assert.deepEqual(initial.progress, { done: 0, total: 3 });

  // Create new custom routine item.
  const created = service.create({
    body: {
      period: '午前',
      time: '08:15',
      name: '読書15分',
      action: '技術書を15分読む',
      firstStep: '1ページ開く',
      status: 'adopted',
    },
  });
  assert.match(created.id, /^h-/);
  assert.equal(created.time, '08:15');

  // Edit routine item.
  const edited = service.update({
    id: created.id,
    body: { name: '読書20分', time: '08:30', status: 'paused' },
  });
  assert.equal(edited.name, '読書20分');
  assert.equal(edited.time, '08:30');
  assert.equal(edited.status, 'paused');

  // Checkoff daily completion.
  const afterCheck = service.check({ id: 'h-wake-light', date: '2026-12-05', body: { done: true } });
  assert.deepEqual(afterCheck.checkedIds, ['h-wake-light']);
  // Paused item is excluded from active progress total.
  assert.deepEqual(afterCheck.progress, { done: 1, total: 3 });
  assert.equal(statSync(service.checksFile).mode & 0o777, 0o600);

  // Reorder and update scheduleLabel.
  const reordered = service.reorder({
    body: {
      scheduleLabel: '休日・集中日',
      ids: [created.id, 'h-wake-light', 'h-sleep', 'h-week-workout'],
    },
  });
  assert.equal(reordered.scheduleLabel, '休日・集中日');
  assert.equal(reordered.items[0].id, created.id);

  // Verify YAML file on disk reflects all mutations cleanly.
  const onDisk = parseOwnerHabitsYaml(readFileSync(habitsFile, 'utf8'));
  assert.equal(onDisk.scheduleLabel, '休日・集中日');
  assert.equal(onDisk.habits[0].id, created.id);

  // Delete removes item from YAML and checkoffs.
  const removed = service.remove({ id: created.id });
  assert.equal(removed.deleted, true);
  assert.equal(service.list({ date: '2026-12-05' }).items.length, 3);
});

test('owner-routines API: scopes, CRUD, reorder, and daily checkoff over HTTP', async (t) => {
  const dir = dirFor(t);
  const habitsFile = join(dir, 'habits.yaml');
  writeFileSync(habitsFile, SAMPLE_YAML, 'utf8');
  const bridge = await startBridge({ ownerRoutines: { habitsFile } });
  t.after(() => bridge.close());

  const token = await bridge.token();
  assert.equal((await bridge.request('/v1/owner-routines')).status, 401);

  const getRes = await bridge.request('/v1/owner-routines?date=2026-12-05', { token });
  assert.equal(getRes.status, 200);
  assert.equal(getRes.body.data.items.length, 3);

  const createRes = await bridge.request('/v1/owner-routines', {
    method: 'POST',
    token,
    body: { period: '昼', time: '12:15', name: '散歩', action: '外を10分歩く', firstStep: '靴を履く' },
  });
  assert.equal(createRes.status, 201);
  const newId = createRes.body.data.id;

  const checkRes = await bridge.request(`/v1/owner-routines/${encodeURIComponent(newId)}/check/2026-12-05`, {
    method: 'PUT',
    token,
    body: { done: true },
  });
  assert.equal(checkRes.status, 200);
  assert.ok(checkRes.body.data.checkedIds.includes(newId));

  const readOnly = await bridge.token(['tasks:read']);
  assert.equal((await bridge.request('/v1/owner-routines', { method: 'POST', token: readOnly, body: { period: '朝', name: 'X', action: 'Y' } })).status, 403);
  assert.equal((await bridge.request(`/v1/owner-routines/${encodeURIComponent(newId)}`, { method: 'DELETE', token })).status, 200);
});

test('owner-routines: tag-based fixed routines CRUD, durations, and weekday habits.yaml isolation', async (t) => {
  const dir = dirFor(t);
  const habitsFile = join(dir, 'habits.yaml');
  writeFileSync(habitsFile, SAMPLE_YAML, 'utf8');
  const bridge = await startBridge({ ownerRoutines: { habitsFile } });
  t.after(() => bridge.close());

  const token = await bridge.token();
  const weekday = await bridge.request('/v1/owner-routines', { token });
  assert.equal(weekday.status, 200);
  assert.equal(weekday.body.data.activeTagId, 'weekday');
  assert.deepEqual(weekday.body.data.tags.map((tag) => tag.name), ['平日', '休日', '祝日']);

  // Create custom tag and add a timed block with durationMinutes.
  const createdTag = await bridge.request('/v1/owner-routines/tags', {
    method: 'POST',
    token,
    body: { name: '出張日' },
  });
  assert.equal(createdTag.status, 201);
  const customTagId = createdTag.body.data.activeTagId;
  assert.equal(createdTag.body.data.items.length, 0);

  const added = await bridge.request(`/v1/owner-routines?tag=${encodeURIComponent(customTagId)}`, {
    method: 'POST',
    token,
    body: { period: '午前', time: '07:00', durationMinutes: 45, name: 'ホテル朝食', action: 'タンパク質中心' },
  });
  assert.equal(added.status, 201);
  assert.equal(added.body.data.durationMinutes, 45);

  const fetched = await bridge.request(`/v1/owner-routines?tag=${encodeURIComponent(customTagId)}`, { token });
  assert.equal(fetched.status, 200);
  assert.equal(fetched.body.data.items.length, 1);
  assert.equal(fetched.body.data.items[0].durationMinutes, 45);

  // Weekday habits.yaml remains strictly untouched by custom tag edits.
  const yamlAfter = parseOwnerHabitsYaml(readFileSync(habitsFile, 'utf8'));
  assert.equal(yamlAfter.habits.length, 3);

  // Rename and delete custom tag cleanly; weekday tag cannot be deleted.
  const renamed = await bridge.request(`/v1/owner-routines/tags/${encodeURIComponent(customTagId)}`, {
    method: 'PATCH',
    token,
    body: { name: '遠征日' },
  });
  assert.equal(renamed.status, 200);
  assert.equal(renamed.body.data.tags.find((tag) => tag.id === customTagId).name, '遠征日');

  assert.equal((await bridge.request('/v1/owner-routines/tags/weekday', { method: 'DELETE', token })).status, 400);
  const deleted = await bridge.request(`/v1/owner-routines/tags/${encodeURIComponent(customTagId)}`, {
    method: 'DELETE',
    token,
  });
  assert.equal(deleted.status, 200);
  assert.equal(deleted.body.data.activeTagId, 'weekday');
});

test('owner-routines: stat-cached habits.yaml picks up external edits and clears weekday durationMinutes cleanly', async (t) => {
  const dir = dirFor(t);
  const habitsFile = join(dir, 'habits.yaml');
  writeFileSync(habitsFile, SAMPLE_YAML, 'utf8');
  const service = createOwnerRoutineService({
    dir,
    habitsFile,
    now: () => Date.parse('2026-12-17T00:00:00Z'),
  });

  const initial = service.list({ date: '2026-12-17' });
  assert.equal(initial.items.length, 3);

  // Set and then clear durationMinutes on a weekday item.
  const withDur = service.update({ id: 'h-wake-light', body: { durationMinutes: 30 } });
  assert.equal(withDur.durationMinutes, 30);
  const clearedDur = service.update({ id: 'h-wake-light', body: { time: '', durationMinutes: null } });
  assert.equal(clearedDur.time, null);
  assert.equal(clearedDur.durationMinutes, null);

  // External file update (different size/mtime) invalidates cached parse immediately.
  const externalUpdated = SAMPLE_YAML + [
    '  - id: h-external-sync',
    '    period: 夜',
    '    time: "22:30"',
    '    name: 振り返り',
    '    action: 1行メモ',
    '    firstStep: null',
    '    goalId: null',
    '    status: adopted',
    '',
  ].join('\n');
  writeFileSync(habitsFile, externalUpdated, 'utf8');
  const afterExternal = service.list({ date: '2026-12-17' });
  assert.equal(afterExternal.items.some((item) => item.id === 'h-external-sync'), true);
});
