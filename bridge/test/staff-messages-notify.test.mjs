import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { createStaffMessageNotifier, isLocalRelay, loadStaffProfiles } from '../src/notify/staff-messages.mjs';

function setupEnv(t) {
  const root = mkdtempSync(join(tmpdir(), 'staff-msg-notify-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const stateDir = join(root, 'state');
  const profilesDir = join(root, 'profiles');
  mkdirSync(stateDir, { recursive: true });
  mkdirSync(profilesDir, { recursive: true });
  return { root, stateDir, profilesDir };
}

function createStaffDb(profilesDir, profile, relayUrl = null) {
  const dir = join(profilesDir, profile);
  mkdirSync(dir, { recursive: true });
  if (relayUrl !== null) {
    writeFileSync(join(dir, 'conduit-push.json'), JSON.stringify({ relay_url: relayUrl, credential: 'secret-never-read' }));
  }
  const dbPath = join(dir, 'state.db');
  const db = new DatabaseSync(dbPath);
  db.exec(`
    CREATE TABLE sessions (
      id TEXT PRIMARY KEY,
      source TEXT NOT NULL,
      title TEXT,
      model_config TEXT,
      archived INTEGER DEFAULT 0,
      hidden INTEGER DEFAULT 0
    );
    CREATE TABLE messages (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      session_id TEXT NOT NULL,
      role TEXT NOT NULL,
      content TEXT,
      display_kind TEXT,
      timestamp REAL NOT NULL
    );
  `);
  return {
    dbPath,
    insertSession(id, { source = 'desktop', title = null, modelConfig = null, archived = 0, hidden = 0 } = {}) {
      db.prepare('INSERT INTO sessions (id, source, title, model_config, archived, hidden) VALUES (?, ?, ?, ?, ?, ?)')
        .run(id, source, title, modelConfig, archived, hidden);
    },
    insertMessage(sessionId, role, content, timestamp, displayKind = null) {
      return db.prepare('INSERT INTO messages (session_id, role, content, display_kind, timestamp) VALUES (?, ?, ?, ?, ?)')
        .run(sessionId, role, content, displayKind, timestamp).lastInsertRowid;
    },
    close() { db.close(); },
  };
}

test('isLocalRelay identifies local Hortensia relays and allows external push.milim.dev', () => {
  assert.equal(isLocalRelay('https://mac-mini.tailc9b8e7.ts.net:9443'), true);
  assert.equal(isLocalRelay('http://127.0.0.1:9120'), true);
  assert.equal(isLocalRelay('https://push.milim.dev'), false);
  assert.equal(isLocalRelay(null), false);
});

test('staff-messages: initializes cursor at current time without replaying history, skips local relays & laa-monet, filters non-owner turns', async (t) => {
  const { stateDir, profilesDir } = setupEnv(t);
  let nowMs = 1_800_000_000_000; // 1,800,000,000s

  const cto = createStaffDb(profilesDir, 'laa-cto', 'https://push.milim.dev');
  const cpo = createStaffDb(profilesDir, 'laa-cpo', 'https://push.milim.dev');
  const cso = createStaffDb(profilesDir, 'laa-cso', 'https://push.milim.dev');
  const cfo = createStaffDb(profilesDir, 'laa-cfo', 'https://mac-mini.tailc9b8e7.ts.net:9443');
  const monet = createStaffDb(profilesDir, 'laa-monet', 'https://push.milim.dev'); // always skipped even if non-local
  t.after(() => { cto.close(); cpo.close(); cso.close(); cfo.close(); monet.close(); });

  // Historical messages before startup must NEVER replay.
  cto.insertSession('ses_cto_chat', { source: 'desktop' });
  cto.insertMessage('ses_cto_chat', 'assistant', '過去のメッセージです', 1_799_999_000);
  cfo.insertSession('ses_cfo_chat', { source: 'desktop' });
  monet.insertSession('ses_monet_chat', { source: 'desktop' });

  const sent = [];
  const staffProfiles = [
    { profile: 'laa-cto', name: 'Ada' },
    { profile: 'laa-cpo', name: 'Kepler' },
    { profile: 'laa-cso', name: 'Talos' },
    { profile: 'laa-cfo', name: 'Morgan' },
    { profile: 'laa-monet', name: 'Monet' },
  ];

  const notifier = createStaffMessageNotifier({
    stateDir,
    profilesDir,
    staffProfiles,
    notify: async (payload) => { sent.push(payload); return { delivered: true }; },
    now: () => nowMs,
  });

  // First poll initializes cursor; historical message is NOT sent.
  await notifier.poll();
  assert.equal(sent.length, 0);
  const cursorDoc = JSON.parse(readFileSync(notifier.cursorFile, 'utf8'));
  assert.equal(cursorDoc.profiles['laa-cto'].lastTimestamp, 1_800_000_000);

  // Add new messages after startup:
  nowMs += 5_000;
  const ts = nowMs / 1000;

  // 1) Valid owner Chat assistant reply from Ada (laa-cto) -> pushed (truncated to <= 160 chars)
  const longText = '設計案を確認しました。'.repeat(20);
  const msgCto = cto.insertMessage('ses_cto_chat', 'assistant', longText, ts);

  // 2) Internal/job/cron/silent/test turns in laa-cpo -> skipped
  cpo.insertSession('ses_cpo_cron', { source: 'cron' });
  cpo.insertMessage('ses_cpo_cron', 'assistant', '定期実行結果', ts);
  cpo.insertSession('ses_cpo_oneshot', { source: 'oneshot' });
  cpo.insertMessage('ses_cpo_oneshot', 'assistant', 'ワンショット応答', ts);
  cpo.insertSession('ses_cpo_bot', { source: 'desktop', title: 'Bot Chat' });
  cpo.insertMessage('ses_cpo_bot', 'assistant', 'Bot Chat応答', ts);
  cpo.insertSession('ses_cpo_test', { source: 'desktop', title: '試験｜テスト' });
  cpo.insertMessage('ses_cpo_test', 'assistant', '試験応答', ts);
  cpo.insertSession('ses_cpo_arch', { source: 'desktop', archived: 1 });
  cpo.insertMessage('ses_cpo_arch', 'assistant', '保管済み応答', ts);
  cpo.insertSession('ses_cpo_chat', { source: 'desktop' });
  cpo.insertMessage('ses_cpo_chat', 'user', '社長の発言', ts);
  cpo.insertMessage('ses_cpo_chat', 'assistant', 'NO_REPLY', ts);
  cpo.insertMessage('ses_cpo_chat', 'assistant', '失敗メッセージ', ts, 'failed_turn');
  const msgCpo = cpo.insertMessage('ses_cpo_chat', 'assistant', '段取りを整理しました。\n確認してください。', ts + 1);

  // 3) laa-cfo (local relay) and laa-monet -> skipped (zero duplicate pushes)
  cfo.insertMessage('ses_cfo_chat', 'assistant', '会計確認しました', ts);
  monet.insertMessage('ses_monet_chat', 'assistant', 'Monetの返答です', ts);

  // 4) laa-cso valid owner Chat message
  cso.insertSession('ses_cso_chat', { source: 'desktop' });
  const msgCso = cso.insertMessage('ses_cso_chat', 'assistant', 'セキュリティ点検を完了しました。', ts);

  await notifier.poll();
  assert.equal(sent.length, 3);

  assert.deepEqual(sent.map((n) => ({
    kind: n.kind,
    title: n.title,
    deepLink: n.deepLink,
    meta: n.meta,
  })), [
    { kind: 'staff.message', title: 'Ada', deepLink: 'laa://chat/laa-cto', meta: { staff: 'laa-cto', sessionId: 'ses_cto_chat' } },
    { kind: 'staff.message', title: 'Kepler', deepLink: 'laa://chat/laa-cpo', meta: { staff: 'laa-cpo', sessionId: 'ses_cpo_chat' } },
    { kind: 'staff.message', title: 'Talos', deepLink: 'laa://chat/laa-cso', meta: { staff: 'laa-cso', sessionId: 'ses_cso_chat' } },
  ]);
  assert.equal(sent[0].dedupeKey, `staff.msg:laa-cto:ses_cto_chat:${msgCto}`);
  assert.equal(sent[1].dedupeKey, `staff.msg:laa-cpo:ses_cpo_chat:${msgCpo}`);
  assert.equal(sent[2].dedupeKey, `staff.msg:laa-cso:ses_cso_chat:${msgCso}`);
  assert.ok([...sent[0].body].length <= 160);
  assert.equal(sent[1].body, '段取りを整理しました。 確認してください。');

  // Reopening notifier after restart does not replay any already-pushed message.
  const reopened = createStaffMessageNotifier({
    stateDir,
    profilesDir,
    staffProfiles,
    notify: async (payload) => { sent.push(payload); return { delivered: true }; },
    now: () => nowMs + 10_000,
  });
  await reopened.poll();
  assert.equal(sent.length, 3);
});

test('staff-messages: fallback staff includes all 11 non-Monet C-Suite members', () => {
  const fallback = loadStaffProfiles('/nonexistent-roster-for-test.yaml');
  assert.equal(fallback.length, 11);
  for (const expected of [
    { profile: 'laa-cmo', name: 'Flora' },
    { profile: 'laa-cpo', name: 'Kepler' },
    { profile: 'laa-clo', name: 'Solon' },
    { profile: 'laa-cro', name: 'Shannon' },
    { profile: 'laa-researcher', name: 'Fermi' },
    { profile: 'laa-design', name: 'Iris' },
    { profile: 'laa-reviewer', name: 'Veritas' },
  ]) {
    assert.ok(fallback.some((row) => row.profile === expected.profile && row.name === expected.name));
  }
});
