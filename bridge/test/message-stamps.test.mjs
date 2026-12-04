import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, statSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createMessageStampStore, normalizeEmoji, STAMPS_PER_ROW } from '../src/message-stamps.mjs';
import { startBridge } from './helpers.mjs';

const dirFor = (t) => { const dir = mkdtempSync(join(tmpdir(), 'laa-stamps-')); t.after(() => rmSync(dir, { recursive: true, force: true })); return dir; };
const emojis = (r) => r.stamps.map((s) => s.emoji);

test('stamps: several per reply, each toggled on its own, kept across a new store (reload)', (t) => {
  const dir = dirFor(t);
  let clock = 1_000_000;
  const store = createMessageStampStore({ dir, now: () => clock });
  assert.deepEqual(store.list('monet'), { profile: 'monet', rows: {} });
  assert.deepEqual(emojis(store.toggle({ profile: 'monet', rowId: 42, body: { emoji: '❤️', on: true } })), ['❤️']);
  clock += 1000;
  assert.deepEqual(emojis(store.toggle({ profile: 'monet', rowId: 42, body: { emoji: '🎉', on: true } })), ['❤️', '🎉']);
  assert.deepEqual(emojis(store.toggle({ profile: 'monet', rowId: 42, body: { emoji: '👍', on: true } })), ['❤️', '🎉', '👍']);
  // A retried "on" changes nothing.
  assert.deepEqual(emojis(store.toggle({ profile: 'monet', rowId: 42, body: { emoji: '👍', on: true } })), ['❤️', '🎉', '👍']);
  assert.deepEqual(emojis(store.toggle({ profile: 'monet', rowId: 42, body: { emoji: '🎉', on: false } })), ['❤️', '👍']);
  assert.equal(statSync(store.file).mode & 0o777, 0o600);

  const reloaded = createMessageStampStore({ dir, now: () => clock });
  const rows = reloaded.list('monet').rows;
  assert.deepEqual(rows['42'].map((s) => s.emoji), ['❤️', '👍']);
  assert.equal(rows['42'][0].at, 1000);
  // Profiles do not share rows.
  assert.deepEqual(reloaded.list('ada').rows, {});
});

test('stamps: a legacy Hermes 👍 is carried over by seed, and re-tapping it removes it', (t) => {
  const store = createMessageStampStore({ dir: dirFor(t), now: () => 5000 });
  // First stamp on a row that only had Hermes' single 👍.
  assert.deepEqual(emojis(store.toggle({ profile: 'monet', rowId: 7, body: { emoji: '😂', on: true, seed: ['👍'] } })), ['👍', '😂']);
  // Seed is ignored once the row has a record.
  assert.deepEqual(emojis(store.toggle({ profile: 'monet', rowId: 7, body: { emoji: '👍', on: false, seed: ['👍'] } })), ['😂']);
  assert.deepEqual(emojis(store.toggle({ profile: 'monet', rowId: 7, body: { emoji: '😂', on: false, seed: ['👍'] } })), []);
  // An emptied row stays recorded, so the app does not fall back to the old 👍.
  assert.deepEqual(store.list('monet').rows, { 7: [] });
  // Removing the legacy 👍 directly on an unrecorded row.
  assert.deepEqual(emojis(store.toggle({ profile: 'monet', rowId: 8, body: { emoji: '👍', on: false, seed: ['👍'] } })), []);
});

test('stamps: validation, per-row cap and per-profile pruning', (t) => {
  const store = createMessageStampStore({ dir: dirFor(t), now: () => 1 });
  assert.equal(normalizeEmoji(' 👍 '), '👍');
  assert.equal(normalizeEmoji('👨‍👩‍👧'), '👨‍👩‍👧');
  assert.equal(normalizeEmoji('ab'), null);
  assert.equal(normalizeEmoji(''), null);
  const bad = (args) => assert.throws(() => store.toggle(args), (e) => e.status === 400);
  bad({ profile: '../x', rowId: 1, body: { emoji: '👍', on: true } });
  bad({ profile: 'monet', rowId: 0, body: { emoji: '👍', on: true } });
  bad({ profile: 'monet', rowId: '1.5', body: { emoji: '👍', on: true } });
  bad({ profile: 'monet', rowId: 1, body: { emoji: 'good', on: true } });
  bad({ profile: 'monet', rowId: 1, body: { emoji: '👍' } });
  bad({ profile: 'monet', rowId: 1, body: { emoji: '👍', on: true, seed: 'x' } });
  bad({ profile: 'monet', rowId: 1, body: { emoji: '👍', on: true, extra: 1 } });
  assert.throws(() => store.list('a b'), (e) => e.status === 400);

  const pool = [...'😀😁😂🤣😃😄😅😆😉😊😋😎😍😘🥰😗😙😚🙂🤗🤩🤔🤨😐😑'];
  for (const e of pool.slice(0, STAMPS_PER_ROW)) store.toggle({ profile: 'monet', rowId: 1, body: { emoji: e, on: true } });
  assert.throws(() => store.toggle({ profile: 'monet', rowId: 1, body: { emoji: pool[STAMPS_PER_ROW], on: true } }),
    (e) => e.code === 'message_stamps_full');

  let clock = 10;
  const ROWS_PER_PROFILE = 20;
  const pruned = createMessageStampStore({ dir: dirFor(t), now: () => clock, rowsPerProfile: ROWS_PER_PROFILE });
  for (let row = 1; row <= ROWS_PER_PROFILE + 2; row++) { clock += 1; pruned.toggle({ profile: 'p', rowId: row, body: { emoji: '👍', on: true } }); }
  const rows = pruned.list('p').rows;
  assert.equal(Object.keys(rows).length, ROWS_PER_PROFILE);
  assert.equal(rows['1'], undefined);
  assert.equal(rows['2'], undefined);
  assert.ok(rows[String(ROWS_PER_PROFILE + 2)]);
});

test('stamps API: scopes, toggle and read back over HTTP, survives a Bridge restart', async (t) => {
  const bridge = await startBridge();
  t.after(() => bridge.close());
  const token = await bridge.token();
  assert.equal((await bridge.request('/v1/message-stamps?profile=monet')).status, 401);
  const put = (row, body) => bridge.request(`/v1/message-stamps/monet/${row}`, { method: 'PUT', token, body });
  let res = await put(11, { emoji: '👍', on: true });
  assert.equal(res.status, 200);
  assert.deepEqual(emojis(res.body.data), ['👍']);
  res = await put(11, { emoji: '🙏', on: true });
  assert.deepEqual(emojis(res.body.data), ['👍', '🙏']);
  assert.equal(res.body.data.rowId, 11);
  assert.equal((await put('abc', { emoji: '👍', on: true })).status, 400);
  await bridge.restart();
  res = await bridge.request('/v1/message-stamps?profile=monet', { token });
  assert.equal(res.status, 200);
  assert.deepEqual(res.body.data.rows['11'].map((s) => s.emoji), ['👍', '🙏']);
  const readOnly = await bridge.token(['sessions:read']);
  assert.equal((await bridge.request('/v1/message-stamps/monet/11', { method: 'PUT', token: readOnly, body: { emoji: '👍', on: false } })).status, 403);
});
