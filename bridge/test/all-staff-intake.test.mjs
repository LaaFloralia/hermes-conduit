import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { createAllStaffFollowupStore } from '../src/all-staff-followups.mjs';
import { followupsCommand } from '../src/cli-followups.mjs';
import { ownerTextFromRow, splitOwnerItems } from '../src/all-staff-intake.mjs';

const SESSION = '20261202_100914_8144ae';
const BASE_S = Date.parse('2026-12-04T13:00:00Z') / 1000;
const GROUP_PREFIX = '[LAAグループ「All Staff」での発言です。参加: Monet（秘書・統括）。議長はMonet。]\n[議長ルール: 社長はiPhoneで読む。]';

function uid(n) {
  return n.toString(16).padStart(32, '0');
}

function fakeHermes() {
  const root = mkdtempSync(join(tmpdir(), 'laa-intake-hermes-'));
  mkdirSync(join(root, 'profiles', 'laa-monet'), { recursive: true });
  writeFileSync(join(root, 'laa-groups.json'), JSON.stringify({
    version: 1,
    groups: [{ id: 'all-staff', name: 'All Staff', session_id: SESSION }],
    direct: {},
  }));
  const db = new DatabaseSync(join(root, 'profiles', 'laa-monet', 'state.db'));
  db.exec(`CREATE TABLE messages (id INTEGER PRIMARY KEY, session_id TEXT, role TEXT, content TEXT,
    timestamp REAL, display_kind TEXT, display_metadata TEXT, message_uid TEXT, active INTEGER DEFAULT 1)`);
  const insert = db.prepare(`INSERT INTO messages (session_id, role, content, timestamp, display_kind, display_metadata, message_uid)
    VALUES (?, ?, ?, ?, ?, ?, ?)`);
  const add = ({ role = 'user', content, at, kind = null, meta = null, id = null, session = SESSION }) =>
    insert.run(session, role, content, BASE_S + at, kind, meta ? JSON.stringify(meta) : null, id);
  return { root, db, add, close: () => { db.close(); rmSync(root, { recursive: true, force: true }); } };
}

function cli(stateDir, hermesRoot, nowMs = (BASE_S + 3600) * 1000) {
  return async (args) => {
    let out = '';
    const code = await followupsCommand([...args, '--json'], {
      stateDir,
      hermesRoot,
      now: () => nowMs,
      out: (chunk) => { out += String(chunk); },
      errOut: () => {},
    });
    return { code, json: out.trim() ? JSON.parse(out.trim()) : null };
  };
}

test('splitOwnerItems keeps every owner bullet verbatim and never merges them', () => {
  const items = splitOwnerItems('全要件が完了したら下記を進めて\n・PI経由のGPTサブスクを再度追加して。\n（アカウントはworkspace）\n・Apple純正メモの未着手要件を確認\n3. 価格は1.5倍まで');
  assert.deepEqual(items.map((item) => item.text), [
    '全要件が完了したら下記を進めて',
    '・PI経由のGPTサブスクを再度追加して。\n（アカウントはworkspace）',
    '・Apple純正メモの未着手要件を確認',
    '3. 価格は1.5倍まで',
  ]);
  assert.deepEqual(splitOwnerItems('うん。それをやるのはもちろんのこと、\n全部必要なやつはやって').length, 1);
  assert.equal(splitOwnerItems('-30%の件は1.5倍で').length, 1);
  assert.deepEqual(splitOwnerItems('①A\n②B\n- C').map((item) => item.index), [1, 2, 3]);
});

test('ownerTextFromRow unwraps a mid-turn (steer) message and skips system rows', () => {
  assert.equal(ownerTextFromRow({
    content: '[OUT-OF-BAND USER MESSAGE — a direct message from the user]\nあと、Gazaniaも直して\n[/OUT-OF-BAND USER MESSAGE]',
    displayKind: 'steer',
  }), 'あと、Gazaniaも直して');
  assert.equal(ownerTextFromRow({ content: '[CONTEXT COMPACTION — REFERENCE ONLY] summary' }), null);
  assert.equal(ownerTextFromRow({ content: '[Cron job "x" report]', displayKind: 'internal_notification' }), null);
  assert.equal(ownerTextFromRow({ content: '引継ぎ', displayMetadata: '{"completion_note":["x"]}' }), null);
  const multimodal = `\u0000json:${JSON.stringify([{ type: 'text', text: `${GROUP_PREFIX}\n表セルが見切れてる` }, { type: 'image_url', image_url: { url: 'data:' } }])}`;
  assert.equal(ownerTextFromRow({ content: multimodal }), '表セルが見切れてる\n[image]');
});

test('(a) a multi-bullet owner message is recorded 1 item : 1 follow-up with the verbatim text', async () => {
  const hermes = fakeHermes();
  const stateDir = mkdtempSync(join(tmpdir(), 'laa-intake-state-'));
  try {
    hermes.add({ content: '全要件が完了したら下記を進めて\n・Docの初期表示にInboxも表示する\n・Sessionでスワイプで元画面に戻れるようにする', at: 10, id: uid(1) });
    const run = cli(stateDir, hermes.root);

    const pending = await run(['intake', 'pending']);
    assert.equal(pending.code, 0);
    assert.equal(pending.json.data.count, 1);
    assert.equal(pending.json.data.pending[0].items.length, 3);

    // Leaving an item out (the old "vague bundle") is refused.
    const partial = await run(['intake', 'record', uid(1), '--item', '2=new:Doc初期表示にInbox']);
    assert.equal(partial.code, 1);
    assert.equal(partial.json.error, 'intake_items_uncovered');
    assert.deepEqual(partial.json.details.uncovered.map((item) => item.index), [1, 3]);

    const recorded = await run(['intake', 'record', uid(1),
      '--item', '1=none:前置き（下記2件の実行条件）',
      '--item', '2=new:Doc初期表示にInbox',
      '--item', '3=new']);
    assert.equal(recorded.code, 0, JSON.stringify(recorded.json));
    const created = recorded.json.data.created;
    assert.equal(created.length, 2);
    assert.equal(created[0].instruction, '・Docの初期表示にInboxも表示する');
    assert.deepEqual(created[0].ownerItems, [{ messageUid: uid(1), itemIndex: 2, text: '・Docの初期表示にInboxも表示する' }]);
    assert.equal(created[1].title, 'Sessionでスワイプで元画面に戻れるようにする');
    assert.equal(created[1].source, 'owner');

    const again = await run(['intake', 'pending']);
    assert.equal(again.json.data.count, 0);
    const dup = await run(['intake', 'record', uid(1), '--none', 'dup']);
    assert.equal(dup.json.error, 'intake_exists');
  } finally {
    hermes.close();
    rmSync(stateDir, { recursive: true, force: true });
  }
});

test('(b) an owner message left by an interrupted turn and a burst message are surfaced until recorded', async () => {
  const hermes = fakeHermes();
  const stateDir = mkdtempSync(join(tmpdir(), 'laa-intake-state-'));
  try {
    hermes.add({ content: 'Docの初期表示でInboxも表示して', at: 0, id: uid(10) });
    hermes.add({ role: 'assistant', content: 'Operation interrupted: waiting for model response (120s).', at: 5, id: uid(11) });
    hermes.add({ content: '[OUT-OF-BAND USER MESSAGE — a direct message from the user]\nあとSessionのスワイプバックも\n[/OUT-OF-BAND USER MESSAGE]', at: 6, kind: 'steer', id: uid(12) });
    hermes.add({ content: 'Findingsって今も出る？', at: 30, id: uid(13) });
    // Compaction re-inserts the same message (same uid) wrapped in the group prefix.
    hermes.add({ content: `\u0000json:${JSON.stringify([{ type: 'text', text: `${GROUP_PREFIX}\nDocの初期表示でInboxも表示して` }])}`, at: 40, id: uid(10) });
    hermes.add({ content: '[CONTEXT COMPACTION — REFERENCE ONLY] earlier turns', at: 41, id: uid(14) });
    hermes.add({ content: '【依頼一覧からの実行指示】既存の依頼', at: 42, id: uid(15) });
    hermes.add({ content: '他の会話', at: 43, id: uid(16), session: 'other' });
    const run = cli(stateDir, hermes.root);

    const pending = await run(['intake', 'pending']);
    assert.deepEqual(pending.json.data.pending.map((m) => m.uid), [uid(10), uid(12), uid(13)]);
    assert.equal(pending.json.data.pending[0].text, 'Docの初期表示でInboxも表示して');
    assert.equal(pending.json.data.pending[1].steer, true);
    assert.equal(pending.json.data.pending[1].text, 'あとSessionのスワイプバックも');

    // Only messages old enough for the supervisor's recovery pass.
    const aged = await cli(stateDir, hermes.root, (BASE_S + 30 + 60) * 1000)(['intake', 'pending', '--min-age', '600']);
    assert.deepEqual(aged.json.data.pending.map((m) => m.uid), []);

    // A baseline hides older messages from the guard; --since still reaches them.
    assert.equal((await run(['intake', 'baseline', '--since', new Date((BASE_S + 20) * 1000).toISOString()])).code, 0);
    assert.deepEqual((await run(['intake', 'pending'])).json.data.pending.map((m) => m.uid), [uid(13)]);
    const back = await run(['intake', 'pending', '--since', '2026-12-04T00:00:00+09:00']);
    assert.deepEqual(back.json.data.pending.map((m) => m.uid), [uid(10), uid(12), uid(13)]);
    assert.equal((await run(['intake', 'pending', '--since', 'yesterday'])).json.error, 'payload_invalid');
    assert.equal((await run(['intake', 'baseline', '--since', '2026-12-04T00:00:00+09:00'])).code, 0);

    assert.equal((await run(['intake', 'record', uid(10), '--item', '1=new'])).code, 0);
    assert.equal((await run(['intake', 'record', uid(13), '--none', '質問に回答済み'])).code, 0);
    const left = await run(['intake', 'pending']);
    assert.deepEqual(left.json.data.pending.map((m) => m.uid), [uid(12)]);
  } finally {
    hermes.close();
    rmSync(stateDir, { recursive: true, force: true });
  }
});

test('(c) completion is checked item by item against the verbatim owner words', async () => {
  const hermes = fakeHermes();
  const stateDir = mkdtempSync(join(tmpdir(), 'laa-intake-state-'));
  try {
    hermes.add({ content: 'Docの初期表示でDaily NoteとBrainとHQだけでなくInboxも表示する', at: 0, id: uid(20) });
    hermes.add({ content: 'できてない。確実に伝えた', at: 60, id: uid(21) });
    const run = cli(stateDir, hermes.root);
    const first = await run(['intake', 'record', uid(20), '--item', '1=new:Doc初期表示にInbox']);
    const fid = first.json.data.created[0].id;

    // A worker's summary alone does not close it.
    const bare = await run(['report-done', fid, '--summary', 'Doc改修完了']);
    assert.equal(bare.code, 5);
    assert.equal(bare.json.error, 'owner_items_unverified');
    assert.equal(bare.json.details.missing[0].text, 'Docの初期表示でDaily NoteとBrainとHQだけでなくInboxも表示する');
    const viaUpdate = await run(['update', fid, '--status', 'completed_pending_owner']);
    assert.equal(viaUpdate.json.error, 'owner_items_unverified');

    const done = await run(['report-done', fid, '--summary', 'Doc改修完了', '--check', '1=Inbox row shown first in DocRootView (commit abc123, build 2612041)']);
    assert.equal(done.code, 0, JSON.stringify(done.json));
    assert.equal(done.json.data.item.status, 'completed_pending_owner');
    assert.equal(done.json.data.item.ownerItemChecks[0].text, 'Docの初期表示でDaily NoteとBrainとHQだけでなくInboxも表示する');

    // The owner repeating it ("できてない") links to the same item and reopens the done claim.
    const repeat = await run(['intake', 'record', uid(21), '--item', `1=link:${fid}`]);
    assert.equal(repeat.code, 0, JSON.stringify(repeat.json));
    const reopened = repeat.json.data.linked[0];
    assert.equal(reopened.status, 'in_progress');
    assert.equal(reopened.ownerItems.length, 2);
    assert.deepEqual(reopened.ownerItemChecks, []);

    const copied = await run(['report-done', fid, '--summary', '完了',
      '--check', '1=same evidence for both items', '--check', '2=same evidence for both items']);
    assert.equal(copied.json.error, 'owner_items_unverified');
    const unknown = await run(['report-done', fid, '--summary', '完了', '--check', '3=no such item exists']);
    assert.equal(unknown.json.error, 'payload_invalid');
    const ok = await run(['report-done', fid, '--summary', '完了',
      '--check', '1=Inbox row visible on cold launch (TestFlight 2612042)',
      '--check', '2=re-verified on Mac build 2612042 after the owner report']);
    assert.equal(ok.code, 0, JSON.stringify(ok.json));
  } finally {
    hermes.close();
    rmSync(stateDir, { recursive: true, force: true });
  }
});

test('legacy follow-ups without owner items keep the summary-only report-done', () => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-intake-legacy-'));
  try {
    const store = createAllStaffFollowupStore({ file: join(dir, 'all-staff-followups.json') });
    const item = store.create({ title: '旧形式', instruction: '旧来の依頼' }, { defaultSource: 'monet' });
    assert.deepEqual(item.ownerItems, []);
    const done = store.reportDone(item.id, { completionSummary: '完了しました' });
    assert.equal(done.status, 'completed_pending_owner');
    assert.throws(
      () => store.create({ title: 'x', instruction: 'y', status: 'completed_pending_owner', ownerItems: [{ text: '原文' }] }),
      (error) => error.code === 'owner_items_unverified',
    );
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
