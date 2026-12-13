import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { DatabaseSync } from 'node:sqlite';
import { createAllStaffFollowupStore, syncTargetRequirementFromFollowup } from '../src/all-staff-followups.mjs';
import { createProjectStore } from '../src/routes/projects.mjs';
import { changeRequirement, projectRequirements } from '../src/routes/project-requirements.mjs';
import { followupsCommand, linkFollowupsToProjects } from '../src/cli-followups.mjs';
import {
  detectOwnerCorrection,
  detectPromise,
  extractOwnerSpans,
  extractStaffSynthesisContext,
  isQuestion,
  ownerMessageSha256,
  ownerTextFromRow,
  readAllStaffAssistantRows,
  readAllStaffOwnerMessages,
  splitOwnerItems,
  verifyOwnerSpans,
} from '../src/all-staff-intake.mjs';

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
    timestamp REAL, display_kind TEXT, display_metadata TEXT, finish_reason TEXT, message_uid TEXT, active INTEGER DEFAULT 1)`);
  const insert = db.prepare(`INSERT INTO messages (session_id, role, content, timestamp, display_kind, display_metadata, finish_reason, message_uid)
    VALUES (?, ?, ?, ?, ?, ?, ?, ?)`);
  const add = ({ role = 'user', content, at, kind = null, meta = null, finish = null, id = null, session = SESSION }) =>
    insert.run(session, role, content, BASE_S + at, kind, meta ? JSON.stringify(meta) : null, finish, id);
  return { root, db, add, close: () => { db.close(); rmSync(root, { recursive: true, force: true }); } };
}

function cli(stateDir, hermesRoot, nowMs = (BASE_S + 3600) * 1000, extra = {}) {
  return async (args) => {
    let out = '';
    const code = await followupsCommand([...args, '--json'], {
      stateDir,
      hermesRoot,
      now: () => nowMs,
      out: (chunk) => { out += String(chunk); },
      errOut: () => {},
      ...extra,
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
  assert.equal(
    ownerTextFromRow({
      content: '[LAAグループ「All Staff」での発言です。]\n[このグループの前提: 設計相談]\n[専門の社員の判断が必要な時だけ]\n[議長ルール: 省略]\n・項目A\n・項目B',
    }),
    '・項目A\n・項目B',
  );
});

test('extractStaffSynthesisContext tracks staff speakers and chair_wrap synthesis boundary', () => {
  const rows = [
    { rowId: 11, author: 'monet', speaker: 'laa-monet', wrap: false, settled: true, text: '@Ada @Iris 意見をください' },
    { rowId: 12, author: 'staff', speaker: 'laa-cto', wrap: false, settled: true, text: '互換を保つべきです' },
    { rowId: 13, author: 'staff', speaker: 'laa-design', wrap: false, settled: true, text: '見出しを簡潔にします' },
  ];
  const unsynth = extractStaffSynthesisContext(rows, { ownerRowId: 10 });
  assert.deepEqual(unsynth.staffSpeakers, ['laa-cto', 'laa-design']);
  assert.equal(unsynth.hasChairWrap, false);
  assert.equal(unsynth.synthesized, false);

  const wrapped = extractStaffSynthesisContext([
    ...rows,
    { rowId: 14, author: 'monet', speaker: 'laa-monet', wrap: true, settled: true, text: 'Adaの互換維持を採用、Iris案は余白のみ修正採用します。' },
  ], { ownerRowId: 10 });
  assert.equal(wrapped.hasChairWrap, true);
  assert.equal(wrapped.synthesized, true);
  assert.equal(wrapped.chairWrapRow.rowId, 14);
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
    // R3: question-looking message cannot be closed with --none; must use answer or ask.
    const refusedNone = await run(['intake', 'record', uid(13), '--none', '質問に回答済み']);
    assert.equal(refusedNone.code, 1);
    assert.equal(refusedNone.json.error, 'question_needs_answer');
    assert.equal((await run(['intake', 'record', uid(13), '--item', '1=answer'])).code, 0);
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
    hermes.add({ role: 'assistant', content: 'Doc改修完了しました', at: 4000, meta: { completion_note: ['laa-owner-note:evt_doc1'] }, finish: 'stop', id: uid(22) });
    hermes.add({ content: 'できてない。確実に伝えた', at: 60, id: uid(21) });
    hermes.add({ role: 'assistant', content: '再確認して修正完了しました', at: 5000, meta: { completion_note: ['laa-owner-note:evt_doc2'] }, finish: 'stop', id: uid(23) });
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

    // Checks without a verified owner-facing reply are blocked by I1.
    const noReply = await run(['report-done', fid, '--summary', 'Doc改修完了', '--check', '1=Inbox row shown first in DocRootView (commit abc123, build 2612041)']);
    assert.equal(noReply.code, 5);
    assert.equal(noReply.json.error, 'owner_reply_missing');

    const done = await run([
      'report-done', fid,
      '--summary', 'Doc改修完了',
      '--reply-key', 'laa-owner-note:evt_doc1',
      '--check', '1=Inbox row shown first in DocRootView (commit abc123, build 2612041)',
    ]);
    assert.equal(done.code, 0, JSON.stringify(done.json));
    assert.equal(done.json.data.item.status, 'completed_pending_owner');
    assert.equal(done.json.data.item.ownerItemChecks[0].text, 'Docの初期表示でDaily NoteとBrainとHQだけでなくInboxも表示する');

    // The owner repeating it ("できてない") links to the same item and reopens the done claim (and clears ownerReply).
    const repeat = await run(['intake', 'record', uid(21), '--item', `1=link:${fid}`]);
    assert.equal(repeat.code, 0, JSON.stringify(repeat.json));
    const reopened = repeat.json.data.linked[0];
    assert.equal(reopened.status, 'in_progress');
    assert.equal(reopened.ownerItems.length, 2);
    assert.deepEqual(reopened.ownerItemChecks, []);
    assert.equal(reopened.ownerReply, null);

    const copied = await run(['report-done', fid, '--summary', '完了', '--reply-key', 'laa-owner-note:evt_doc2',
      '--check', '1=same evidence for both items', '--check', '2=same evidence for both items']);
    assert.equal(copied.json.error, 'owner_items_unverified');
    const unknown = await run(['report-done', fid, '--summary', '完了', '--reply-key', 'laa-owner-note:evt_doc2', '--check', '3=no such item exists']);
    assert.equal(unknown.json.error, 'payload_invalid');
    // Re-reporting "できてない" also activates defectLoop (cannot close again without prevention + independent verification).
    assert.equal(reopened.defectLoop?.isOwnerCorrection, true);
    const blockedNoRule = await run(['report-done', fid, '--summary', '完了', '--reply-key', 'laa-owner-note:evt_doc2',
      '--check', '1=Inbox row visible on cold launch (TestFlight 2612042)',
      '--check', '2=re-verified on Mac build 2612042 after the owner report']);
    assert.equal(blockedNoRule.json.error, 'defect_loop_prevention_required');
    const ok = await run(['report-done', fid, '--summary', '完了', '--reply-key', 'laa-owner-note:evt_doc2',
      '--check', '1=Inbox row visible on cold launch (TestFlight 2612042)',
      '--check', '2=re-verified on Mac build 2612042 after the owner report',
      '--regression-test', 'ConduitTests/DocRootViewTests.swift',
      '--independent-verified-by', 'reviewer']);
    assert.equal(ok.code, 0, JSON.stringify(ok.json));
  } finally {
    hermes.close();
    rmSync(stateDir, { recursive: true, force: true });
  }
});

test('legacy follow-ups without owner items still enforce owner reply on report-done', () => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-intake-legacy-'));
  const nowMs = Date.parse('2026-12-04T14:00:00Z');
  try {
    const store = createAllStaffFollowupStore({
      file: join(dir, 'all-staff-followups.json'),
      now: () => nowMs,
      replyResolver: ({ noteKey }) => (noteKey === 'laa-owner-note:legacy'
        ? { kind: 'note', messageUid: uid(99), noteKey, at: '2026-12-04T14:01:00Z' }
        : null),
    });
    const item = store.create({ title: '旧形式', instruction: '旧来の依頼' }, { defaultSource: 'monet', callerKind: 'monet' });
    assert.deepEqual(item.ownerItems, []);
    assert.throws(
      () => store.reportDone(item.id, { completionSummary: '完了しました', callerKind: 'monet' }),
      (error) => error.code === 'owner_reply_missing',
    );
    const done = store.reportDone(item.id, { completionSummary: '完了しました', reply: { noteKey: 'laa-owner-note:legacy' }, callerKind: 'monet' });
    assert.equal(done.status, 'completed_pending_owner');
    assert.throws(
      () => store.create({ title: 'x', instruction: 'y', status: 'completed_pending_owner', ownerItems: [{ text: '原文' }] }, { callerKind: 'monet' }),
      (error) => error.code === 'owner_items_unverified',
    );
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('T1-T7: interleaved question+request, answer resolution/escalation, @staff wait, burst, ask, and R3 question_needs_answer', async () => {
  const hermes = fakeHermes();
  const stateDir = mkdtempSync(join(tmpdir(), 'laa-intake-t1-t7-'));
  try {
    // T1: interleaved message (request, question, request)
    hermes.add({ content: '1. Docの初期表示にInboxを足して\n2. 今のビルド番号いくつ？\n3. 設定画面の文字も整えて', at: 0, id: uid(30) });
    const runAt = (offsetSec) => cli(stateDir, hermes.root, (BASE_S + offsetSec) * 1000);

    const rec1 = await runAt(10)(['intake', 'record', uid(30), '--item', '1=new:Doc Inbox', '--item', '2=answer', '--item', '3=new:設定文字']);
    assert.equal(rec1.code, 0, JSON.stringify(rec1.json));
    assert.equal(rec1.json.data.created.length, 2);
    assert.equal(rec1.json.data.record.answer.state, 'pending');

    // T3: only tool_calls / failed_turn past 10m -> escalates to ONE question item; re-sweep creates none
    hermes.add({ role: 'assistant', content: 'checking...', at: 30, finish: 'tool_calls', id: uid(31) });
    hermes.add({ role: 'assistant', content: 'failed', at: 40, kind: 'failed_turn', finish: 'stop', id: uid(32) });
    const sweepEsc = await runAt(700)(['sweep']);
    assert.equal(sweepEsc.code, 0, JSON.stringify(sweepEsc.json));
    assert.deepEqual(sweepEsc.json.data.escalatedAnswers, [uid(30)]);
    assert.equal(sweepEsc.json.data.createdIds.length, 1);
    const resweep = await runAt(720)(['sweep']);
    assert.equal(resweep.json.data.createdIds.length, 0);

    // T2: answer + later settled Monet row => resolved
    hermes.add({ content: '今のテスト通ってる？', at: 800, id: uid(40) });
    assert.equal((await runAt(810)(['intake', 'record', uid(40), '--item', '1=answer'])).code, 0);
    hermes.add({ role: 'assistant', content: 'はい、全件通っています。', at: 830, finish: 'stop', id: uid(41) });
    const sweepRes = await runAt(850)(['sweep']);
    assert.deepEqual(sweepRes.json.data.resolvedAnswers, [uid(40)]);

    // T4: native Monet reply @mentions staff => stays pending until staff or chair_wrap row arrives
    hermes.add({ content: 'デザインどうなってる？', at: 900, id: uid(50) });
    assert.equal((await runAt(910)(['intake', 'record', uid(50), '--item', '1=answer'])).code, 0);
    hermes.add({ role: 'assistant', content: '@Iris 確認をお願いします', at: 920, finish: 'stop', id: uid(51) });
    const sweepWait = await runAt(950)(['sweep']);
    assert.equal(sweepWait.json.data.resolvedAnswers.includes(uid(50)), false);
    hermes.add({ role: 'assistant', content: 'Irisです、完了しています。', at: 960, meta: { speaker: 'laa-design' }, finish: 'stop', id: uid(52) });
    const sweepAfterStaff = await runAt(970)(['sweep']);
    assert.equal(sweepAfterStaff.json.data.resolvedAnswers.includes(uid(50)), true);

    // T5: burst (owner A question, owner B message, then Monet reply) => A resolved by rowId order
    hermes.add({ content: '容量まだ余裕ある？', at: 1000, id: uid(60) });
    hermes.add({ content: 'ついでにログも見て', at: 1005, id: uid(61) });
    assert.equal((await runAt(1010)(['intake', 'record', uid(60), '--item', '1=answer'])).code, 0);
    hermes.add({ role: 'assistant', content: '容量は140GiB空きで十分です。', at: 1020, finish: 'stop', id: uid(62) });
    const sweepBurst = await runAt(1030)(['sweep']);
    assert.equal(sweepBurst.json.data.resolvedAnswers.includes(uid(60)), true);

    // T6: ask:title creates a question item immediately
    hermes.add({ content: '来月の請求金額を教えて', at: 1100, id: uid(70) });
    const askRes = await runAt(1110)(['intake', 'record', uid(70), '--item', '1=ask:来月の請求金額確認']);
    assert.equal(askRes.code, 0, JSON.stringify(askRes.json));
    assert.equal(askRes.json.data.created.length, 1);
    assert.equal(askRes.json.data.created[0].kind, 'question');
    assert.equal(askRes.json.data.created[0].reportState, 'awaiting_answer');
    assert.equal(askRes.json.data.created[0].title, '来月の請求金額確認');

    // T7: plain none passes; question-looking none fails with 400 question_needs_answer
    hermes.add({ content: '了解、ありがとう', at: 1200, id: uid(80) });
    assert.equal((await runAt(1210)(['intake', 'record', uid(80), '--none', '挨拶のみ'])).code, 0);
  } finally {
    hermes.close();
    rmSync(stateDir, { recursive: true, force: true });
  }
});

test('T8: shared question and promise fixture passes all positives and negatives', () => {
  const here = dirname(fileURLToPath(import.meta.url));
  const fixture = JSON.parse(readFileSync(join(here, 'fixtures', 'all-staff-question-promise.json'), 'utf8'));
  assert.ok(fixture.questions.positives.length >= 12);
  assert.ok(fixture.questions.negatives.length >= 8);
  assert.ok(fixture.promises.positives.length >= 12);
  assert.ok(fixture.promises.negatives.length >= 8);
  for (const s of fixture.questions.positives) assert.equal(isQuestion(s), true, `expected question positive: ${s}`);
  for (const s of fixture.questions.negatives) assert.equal(isQuestion(s), false, `expected question negative: ${s}`);
  for (const s of fixture.promises.positives) assert.ok(detectPromise(s), `expected promise positive: ${s}`);
  for (const s of fixture.promises.negatives) assert.equal(detectPromise(s), null, `expected promise negative: ${s}`);
});

test('extractOwnerSpans extracts 10 lossless paragraph spans without changing splitOwnerItems prose behavior', () => {
  const prose10 = [
    'https://x.com/example/status/1234567890',
    'Google TranslateとTPC撤去の理由を説明して直してください。',
    '今のチャットの自己改善をちゃんとしてください。',
    'NeonとAstraを最大エフォートで100稼働させてコンソールに反映してください。',
    'Sessionが大量に残っているので裏側を直してください。',
    '無限閲覧モデルも含めて接続を直してください。',
    'Gazaniaを今日中に完成させてください。\nそして6アプリ以外のアイコンをリキッドガラス対応にして判断ボードへ上げてください。',
    '動画も参考リンクを学習して高クオリティにしてください。\nHortensiaにはリキッドガラスのアニメーションを加えてください。',
    'X・YouTube・Reddit・Noteを深くリサーチしてHarnessを組み替えてください。',
    'チャットとSessionとHQナレッジ・Brain・AGENTS・スキル定期実行・モデルフォート・電話・Campanulaを今夜中に整えてください。\nxcode cloudやcolabやdotsやgemini taskを使ってください。',
  ].join('\n\n');

  // Prose without bullets remains ONE automatic intake item (not 10 automatic jobs).
  const autoItems = splitOwnerItems(prose10);
  assert.equal(autoItems.length, 1);
  assert.equal(autoItems[0].text, prose10);

  // Evidence spans are 10 exact lossless slices with compound line preservation on spans 7, 8, and 10.
  const digest = ownerMessageSha256(prose10);
  const verified = verifyOwnerSpans(prose10, { sha256: digest, expectedCount: 10 });
  assert.equal(verified.ok, true);
  assert.equal(verified.spanCount, 10);
  assert.equal(verified.spans[6].lineCount, 2);
  assert.equal(verified.spans[7].lineCount, 2);
  assert.equal(verified.spans[9].lineCount, 2);
  for (const span of verified.spans) {
    assert.equal(prose10.slice(span.start, span.end), span.text);
  }
  assert.equal(extractOwnerSpans(prose10).map((s) => s.text).join('\n\n'), prose10);

  // Tampering or hash mismatch is detected fail-closed.
  const badHash = verifyOwnerSpans(prose10, { sha256: '0'.repeat(64) });
  assert.equal(badHash.ok, false);
  assert.equal(badHash.mismatch, 'sha256_mismatch');
});

test('CLI intake reconcile migrates 1-item receipt losslessly, enforces idempotency/concurrency/atomicity, and blocks report-done while any AC is open', async () => {
  const hermes = fakeHermes();
  const stateDir = mkdtempSync(join(tmpdir(), 'laa-intake-reconcile-cli-'));
  try {
    const receiptUid = uid(919473);
    const prose3 = [
      'CampanulaにGoogle Translate実装とTPC撤去をしてください。',
      'Gazaniaを完成させてください。\nそして対象アプリのアイコンをリキッドガラス対応にして判断ボードへ上げてください。',
      'Session整理とチャット・Brain連携を今夜中に確認してください。',
    ].join('\n\n');
    const sha = ownerMessageSha256(prose3);

    hermes.add({ content: prose3, at: 0, id: receiptUid });
    hermes.add({ role: 'assistant', content: '全項目検証完了しました', at: 5000, meta: { completion_note: ['laa-owner-note:evt_rec_done'] }, finish: 'stop', id: uid(919474) });

    // Seed live projects (including one owner-approval locked requirement to prove locks are preserved).
    const projects = createProjectStore({ file: join(stateDir, 'projects.json') });
    const iso = '2026-12-12T13:00:00.000Z';
    projects.mutate((all) => {
      all.prj_111111111111 = {
        id: 'prj_111111111111',
        name: 'ハーネス',
        version: 1,
        requirements: [
          {
            id: 'req_111111111111',
            title: '統合要件A',
            status: 'in_progress',
            order: 0,
            acceptance: [
              { id: 'c1', text: 'Google Translate', status: 'passed' },
              { id: 'c2', text: 'TPC撤去', status: 'passed' },
              { id: 'a1', text: '受付整合', status: 'open' },
            ],
            createdAt: iso,
            updatedAt: iso,
          },
          {
            id: 'req_222222222222',
            title: '統合要件B（承認ロック中）',
            status: 'not_started',
            order: 1,
            requiresOwnerApproval: true,
            ownerApprovalState: 'pending',
            approvalReason: '最終採用は社長承認後に置換',
            acceptance: [
              { id: 'g1', text: 'Gazania統合', status: 'passed' },
              { id: 'i1', text: 'アイコン比較', status: 'passed' },
            ],
            createdAt: iso,
            updatedAt: iso,
          },
        ],
      };
      all.prj_333333333333 = {
        id: 'prj_333333333333',
        name: 'Trading',
        version: 1,
        requirements: [
          {
            id: 'req_333333333333',
            title: '既存Session検収要件',
            status: 'in_progress',
            order: 0,
            acceptance: [{ id: 'ac_1', text: '既存検収', status: 'open' }],
            createdAt: iso,
            updatedAt: iso,
          },
        ],
      };
    });

    const run = cli(stateDir, hermes.root);
    // 1. Existing 1-item intake receipt recorded as single item.
    const recorded = await run(['intake', 'record', receiptUid, '--item', '1=new:緊急総点検', '--status', 'in_progress']);
    assert.equal(recorded.code, 0, JSON.stringify(recorded.json));
    const fupId = recorded.json.data.created[0].id;
    const countBefore = (await run(['list', '--all'])).json.data.items.length;

    // Duplicate same-UID record still fails with intake_exists and adds zero follow-ups.
    const dupRecord = await run(['intake', 'record', receiptUid, '--item', '1=new:重複']);
    assert.equal(dupRecord.json.error, 'intake_exists');
    assert.equal((await run(['list', '--all'])).json.data.items.length, countBefore);

    // 2. Build compound-span reconciliation map (span 2 splits into 2a trading + 2b icons).
    const mapFile = join(stateDir, 'map.json');
    const validMap = {
      schema: 'laa.intake-reconciliation.v1',
      uid: receiptUid,
      sha256: sha,
      primaryFollowupId: fupId,
      flowId: 'flw_ee7a26b868a6',
      nightCutoffAt: '2026-12-12T23:59:59+09:00',
      spans: {
        1: [{
          refId: '1a',
          clause: 'Campanula Google Translate + TPC removal',
          verbatimExcerpt: 'CampanulaにGoogle Translate実装とTPC撤去をしてください。',
          projectId: 'prj_111111111111',
          requirementId: 'req_111111111111',
          acceptanceIds: ['c1', 'c2'],
          owner: 'wp3:campanula',
          stage: 'verified',
        }],
        2: [
          {
            refId: '2a',
            clause: 'Gazania completion',
            verbatimExcerpt: 'Gazaniaを完成させてください。',
            projectId: 'prj_111111111111',
            requirementId: 'req_222222222222',
            acceptanceIds: ['g1'],
            owner: 'wp6:gazania',
            stage: 'verified',
          },
          {
            refId: '2b',
            clause: 'Liquid Glass app icons to Decision Board',
            verbatimExcerpt: '対象アプリのアイコンをリキッドガラス対応にして判断ボードへ上げてください。',
            projectId: 'prj_111111111111',
            requirementId: 'req_222222222222',
            acceptanceIds: ['i1'],
            owner: 'wp7:iris-icons',
            stage: 'in_progress',
          },
        ],
        3: [{
          refId: '3a',
          clause: 'Session review backlog + chat/Brain linkage',
          projectId: 'prj_111111111111',
          requirementId: 'req_111111111111',
          acceptanceIds: ['a1'],
          existingRequirementIds: ['req_333333333333'],
          owner: 'wp1:bridge-intake',
          stage: 'in_progress',
          unmetReason: 'a1 open pending verification',
        }],
      },
    };

    // 3. Mid-flight failure: missing span 3 fails atomically without writing reconciliation.
    const incompleteFile = join(stateDir, 'bad-map.json');
    writeFileSync(incompleteFile, JSON.stringify({ ...validMap, spans: { 1: validMap.spans[1], 2: validMap.spans[2] } }));
    const missingSpan = await run(['intake', 'reconcile', receiptUid, '--file', incompleteFile]);
    assert.equal(missingSpan.code, 1);
    assert.equal(missingSpan.json.error, 'intake_spans_uncovered');
    assert.deepEqual(missingSpan.json.details.missingSpans, [3]);
    assert.equal((await run(['intake', 'show', receiptUid])).json.data.reconciliation, null);

    // 4. Hash mismatch fails closed.
    writeFileSync(incompleteFile, JSON.stringify({ ...validMap, sha256: 'f'.repeat(64) }));
    const hashBad = await run(['intake', 'reconcile', receiptUid, '--file', incompleteFile]);
    assert.equal(hashBad.code, 5);
    assert.equal(hashBad.json.error, 'intake_hash_mismatch');

    // 5. Duplicate conflicting owners on same (requirementId, acId) fails closed.
    const dupOwnerMap = structuredClone(validMap);
    dupOwnerMap.spans[3].push({
      refId: '3b',
      clause: 'Conflicting owner on c1',
      projectId: 'prj_111111111111',
      requirementId: 'req_111111111111',
      acceptanceIds: ['c1'],
      owner: 'wp9:conflict',
    });
    writeFileSync(incompleteFile, JSON.stringify(dupOwnerMap));
    const conflictOwner = await run(['intake', 'reconcile', receiptUid, '--file', incompleteFile]);
    assert.equal(conflictOwner.code, 5);
    assert.equal(conflictOwner.json.error, 'duplicate_owner_assignment');

    // 6. Apply valid reconciliation: creates revision 1, zero new follow-ups, preserves original & locks.
    writeFileSync(mapFile, JSON.stringify(validMap));
    const rec1 = await run(['intake', 'reconcile', receiptUid, '--file', mapFile]);
    assert.equal(rec1.code, 0, JSON.stringify(rec1.json));
    assert.equal(rec1.json.data.created, true);
    assert.equal(rec1.json.data.changed, true);
    assert.equal(rec1.json.data.revision, 1);
    assert.equal(rec1.json.data.coverage.complete, false);
    assert.equal(rec1.json.data.coverage.unverifiedCount, 1);
    assert.equal(rec1.json.data.coverage.ownerApprovalBlockedCount, 2);
    assert.equal((await run(['list', '--all'])).json.data.items.length, countBefore);
    // Locked project requirement stays locked.
    assert.equal(projects.get('prj_111111111111').requirements[1].ownerApprovalState, 'pending');

    // 7. Replaying identical map is an idempotent no-op (same revision, history len 1).
    const replay = await run(['intake', 'reconcile', receiptUid, '--file', mapFile]);
    assert.equal(replay.code, 0);
    assert.equal(replay.json.data.idempotent, true);
    assert.equal(replay.json.data.changed, false);
    assert.equal(replay.json.data.revision, 1);
    assert.equal(replay.json.data.reconciliation.history.length, 1);

    // 8. Non-identical edit without matching --expected-revision fails with 409 reconciliation_conflict.
    const editedMap = structuredClone(validMap);
    editedMap.spans[3][0].unmetReason = 'updated reason';
    writeFileSync(incompleteFile, JSON.stringify(editedMap));
    const staleEdit = await run(['intake', 'reconcile', receiptUid, '--file', incompleteFile]);
    assert.equal(staleEdit.code, 5);
    assert.equal(staleEdit.json.error, 'reconciliation_conflict');
    const okEdit = await run(['intake', 'reconcile', receiptUid, '--file', incompleteFile, '--expected-revision', '1']);
    assert.equal(okEdit.code, 0);
    assert.equal(okEdit.json.data.revision, 2);
    assert.equal(okEdit.json.data.reconciliation.history.length, 2);

    // 9. report-done is BLOCKED while even 1 reconciled AC (a1) remains open!
    const blockedDone = await run([
      'report-done', fupId,
      '--summary', '全部終わりました',
      '--reply-key', 'laa-owner-note:evt_rec_done',
      '--check', '1=verified all spans against live artifacts',
    ]);
    assert.equal(blockedDone.code, 5);
    assert.equal(blockedDone.json.error, 'reconciliation_unverified');
    assert.equal(blockedDone.json.details.unverified[0].refId, '3a');
    assert.deepEqual(blockedDone.json.details.unverified[0].openAcceptanceIds, ['a1']);

    // 10. Passing the final open AC allows report-done to succeed (with verbatim check + verified reply).
    projects.mutate((all) => {
      all.prj_111111111111.requirements[0].acceptance[2].status = 'passed';
    });
    const showComplete = await run(['intake', 'show', receiptUid]);
    assert.equal(showComplete.code, 0);
    assert.equal(showComplete.json.data.sha256, sha);
    assert.equal(showComplete.json.data.spanCount, 3);
    assert.equal(showComplete.json.data.coverage.complete, true);

    const allowedDone = await run([
      'report-done', fupId,
      '--summary', '全3段落・複合項目すべて独立検収済み',
      '--reply-key', 'laa-owner-note:evt_rec_done',
      '--check', '1=verified spans 1-3 including 2a/2b compound coverage',
    ]);
    assert.equal(allowedDone.code, 0, JSON.stringify(allowedDone.json));
    assert.equal(allowedDone.json.data.item.status, 'completed_pending_owner');
  } finally {
    hermes.close();
    rmSync(stateDir, { recursive: true, force: true });
  }
});

test('detectOwnerCorrection quote is UTF-8 byte-safe (<= 1000 bytes) and passes project defectLoop validation', () => {
  const long = `反映されてない。HPのトップページが全然違う状態のままだ。${'これは長い指摘文です。'.repeat(60)}`;
  assert.ok(Buffer.byteLength(long, 'utf8') > 1000, 'fixture must exceed 1000 UTF-8 bytes');
  const det = detectOwnerCorrection(long);
  assert.ok(det?.matched);
  assert.ok(Buffer.byteLength(det.originalOwnerQuote, 'utf8') <= 1000);

  const record = { id: 'prj_aaaaaaaaaaaa', requirements: [] };
  const iso = '2026-12-13T00:00:00.000Z';
  const change = (action, body, id) => changeRequirement(record, { action, body, iso, id, belongs: () => true, author: 'monet' });
  change('add', { title: '指摘対応', source: 'owner' });
  const [req] = projectRequirements(record);
  // The old 800-CHARACTER slice overflows the 1000-BYTE project cap and 422s.
  assert.throws(
    () => change('update', { defectLoop: { isOwnerCorrection: true, originalOwnerQuote: [...long].slice(0, 800).join('') } }, req.id),
    (error) => error.code === 'payload_invalid',
  );
  change('update', {
    defectLoop: {
      isOwnerCorrection: true,
      rootCauseClass: det.rootCauseClass,
      originalOwnerQuote: det.originalOwnerQuote,
      sourceMessageUid: 'a'.repeat(32),
    },
  }, req.id);
  assert.equal(projectRequirements(record)[0].defectLoop.originalOwnerQuote, det.originalOwnerQuote);
});

test('linkFollowupsToProjects and syncTargetRequirementFromFollowup clip legacy >1000B defectLoop.originalOwnerQuote UTF-8-safely', () => {
  const stateDir = mkdtempSync(join(tmpdir(), 'laa-legacy-quote-'));
  try {
    const nowMs = Date.parse('2026-12-13T14:00:00.000Z');
    const now = () => nowMs;
    const iso = new Date(nowMs).toISOString();
    const projectId = 'prj_d82f97da13e4';
    const projects = createProjectStore({ file: join(stateDir, 'projects.json'), now });
    projects.mutate((all) => {
      all[projectId] = {
        id: projectId,
        name: 'Hortensia',
        nameSource: 'owner',
        version: 1,
        createdAt: iso,
        updatedAt: iso,
        requirements: [],
      };
    });
    const store = createAllStaffFollowupStore({ file: join(stateDir, 'all-staff-followups.json'), now });
    const legacyQuote = `Hortensiaの修正がまだ完了していない。${'確認と追加要件の詳細です。'.repeat(60)}`;
    assert.ok(Buffer.byteLength(legacyQuote, 'utf8') > 1500, 'legacy quote must exceed 1000 UTF-8 bytes');

    const created = store.create({
      title: 'Hortensia 長文引用レガシーfollowup紐付け試験',
      instruction: legacyQuote,
      trigger: { type: 'manual' },
      status: 'in_progress',
    }, { callerKind: 'monet' });
    // Inject an unclipped legacy >1000B originalOwnerQuote directly into the store file.
    const rawDoc = JSON.parse(readFileSync(join(stateDir, 'all-staff-followups.json'), 'utf8'));
    rawDoc.items[0].defectLoop = {
      isOwnerCorrection: true,
      rootCauseClass: 'general_defect',
      originalOwnerQuote: legacyQuote,
      sourceMessageUid: 'b'.repeat(32),
      remediationSessionId: null,
      antiRecurrenceRule: null,
      regressionTest: null,
      independentVerifiedBy: null,
    };
    writeFileSync(join(stateDir, 'all-staff-followups.json'), JSON.stringify(rawDoc, null, 2));

    const legacyItem = store.get(created.id);
    assert.ok(Buffer.byteLength(legacyItem.defectLoop.originalOwnerQuote, 'utf8') > 1000);

    const lightContext = { projectsById: new Map([[projectId, projects.get(projectId)]]), sessionsById: new Map() };
    const linked = linkFollowupsToProjects({
      items: [legacyItem],
      store,
      stateDir,
      lightContext,
      getLightContext: () => lightContext,
      now,
    });
    assert.deepEqual(linked.projectLinkErrors, [], 'legacy >1000B originalOwnerQuote must not fail with payload_invalid');
    assert.equal(linked.projectLinks.length, 1);
    const reqId = linked.projectLinks[0].requirementId;
    const req = projectRequirements(projects.get(projectId)).find((r) => r.id === reqId);
    assert.ok(req?.defectLoop?.originalOwnerQuote);
    assert.ok(Buffer.byteLength(req.defectLoop.originalOwnerQuote, 'utf8') <= 1000);
    assert.ok(req.defectLoop.originalOwnerQuote.endsWith('…'));

    // syncTargetRequirementFromFollowup must also keep originalOwnerQuote <= 1000 UTF-8 bytes.
    const synced = syncTargetRequirementFromFollowup(store.get(created.id), { projectStore: projects, callerKind: 'monet', now });
    assert.ok(synced);
    const reqAfterSync = projectRequirements(projects.get(projectId)).find((r) => r.id === reqId);
    assert.ok(Buffer.byteLength(reqAfterSync.defectLoop.originalOwnerQuote, 'utf8') <= 1000);
  } finally {
    rmSync(stateDir, { recursive: true, force: true });
  }
});
