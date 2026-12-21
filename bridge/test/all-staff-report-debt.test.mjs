import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createAllStaffFollowupStore, indexSessions } from '../src/all-staff-followups.mjs';
import { detectOwnerConfirmation, detectUnactionedAdoption, isQuestion } from '../src/all-staff-intake.mjs';
import {
  DEFAULT_DEBT_THRESHOLDS,
  attentionRank,
  deriveAttentionLevel,
  deriveReportState,
  detectReportDebt,
} from '../src/all-staff-report-debt.mjs';

const T0 = Date.parse('2026-12-05T10:00:00Z');
const MIN = 60_000;
const HOUR = 60 * MIN;
const iso = (ms) => new Date(ms).toISOString();
const uid = (n) => n.toString(16).padStart(32, '0');

function baseItem(overrides = {}) {
  return {
    id: 'fup_000000000001',
    kind: 'request',
    title: 'テスト項目',
    instruction: '詳細',
    status: 'in_progress',
    createdAt: iso(T0),
    updatedAt: iso(T0),
    ownerItems: [],
    ownerItemChecks: [],
    ownerReply: null,
    pendingReport: null,
    promise: null,
    work: null,
    linkedSessionId: null,
    linkedSessionIds: [],
    ...overrides,
  };
}

test('T18: each debt class triggers at threshold and not 1s before', () => {
  // 1. unanswered (question, +15m)
  const qItem = baseItem({ id: 'fup_000000000001', kind: 'question', createdAt: iso(T0), updatedAt: iso(T0) });
  const beforeQ = detectReportDebt({ items: [qItem], nowMs: T0 + DEFAULT_DEBT_THRESHOLDS.unansweredDueMs - 1000 });
  assert.equal(beforeQ.debt.entries.length, 1);
  assert.equal(beforeQ.debt.entries[0].class, 'unanswered');
  assert.equal(beforeQ.debt.entries[0].due, false);
  const atQ = detectReportDebt({ items: [qItem], nowMs: T0 + DEFAULT_DEBT_THRESHOLDS.unansweredDueMs });
  assert.equal(atQ.debt.entries[0].due, true);

  // 2. promise_open (unlinked +3h; linked verified +10m)
  const pItem = baseItem({
    id: 'fup_000000000002',
    kind: 'promise',
    promise: { replyUid: uid(10), ownerMessageUid: uid(9), text: '確認して報告します', at: iso(T0) },
  });
  const beforeP = detectReportDebt({ items: [pItem], nowMs: T0 + DEFAULT_DEBT_THRESHOLDS.promiseNoWorkDueMs - 1000 });
  assert.equal(beforeP.debt.entries[0].class, 'promise_open');
  assert.equal(beforeP.debt.entries[0].due, false);
  const atP = detectReportDebt({ items: [pItem], nowMs: T0 + DEFAULT_DEBT_THRESHOLDS.promiseNoWorkDueMs });
  assert.equal(atP.debt.entries[0].due, true);

  const pVerified = baseItem({
    id: 'fup_000000000003',
    kind: 'promise',
    linkedSessionId: 'ses_0000000000000001',
    promise: { replyUid: uid(11), ownerMessageUid: uid(9), text: '確認して報告します', at: iso(T0) },
  });
  const pvEvents = [{
    id: 'evt_000000000001',
    kind: 'session.returned',
    state: 'acked',
    sessionId: 'ses_0000000000000001',
    ackedAt: iso(T0 + 5 * MIN),
    verdict: { verdict: 'verified', note: 'OK' },
  }];
  const pvSessions = indexSessions(new Map([['ses_0000000000000001', { id: 'ses_0000000000000001', phase: 'awaiting_review' }]]));
  const beforePV = detectReportDebt({ items: [pVerified], inboxEvents: pvEvents, sessionIndex: pvSessions, nowMs: T0 + 5 * MIN + DEFAULT_DEBT_THRESHOLDS.promiseWithWorkDueMs - 1000 });
  assert.equal(beforePV.debt.entries[0].due, false);
  const atPV = detectReportDebt({ items: [pVerified], inboxEvents: pvEvents, sessionIndex: pvSessions, nowMs: T0 + 5 * MIN + DEFAULT_DEBT_THRESHOLDS.promiseWithWorkDueMs });
  assert.equal(atPV.debt.entries[0].due, true);

  // 3. verified_unreported (request, work verified/archived, !hasReply, +10m)
  const vuItem = baseItem({
    id: 'fup_000000000004',
    kind: 'request',
    linkedSessionId: 'ses_0000000000000002',
  });
  const vuEvents = [{
    id: 'evt_000000000002',
    kind: 'session.returned',
    state: 'acked',
    sessionId: 'ses_0000000000000002',
    ackedAt: iso(T0),
    verdict: { verdict: 'verified', note: 'OK' },
  }];
  const vuSessions = indexSessions(new Map([['ses_0000000000000002', { id: 'ses_0000000000000002', phase: 'awaiting_review' }]]));
  const beforeVU = detectReportDebt({ items: [vuItem], inboxEvents: vuEvents, sessionIndex: vuSessions, nowMs: T0 + DEFAULT_DEBT_THRESHOLDS.verifiedUnreportedDueMs - 1000 });
  assert.equal(beforeVU.debt.entries[0].class, 'verified_unreported');
  assert.equal(beforeVU.debt.entries[0].due, false);
  const atVU = detectReportDebt({ items: [vuItem], inboxEvents: vuEvents, sessionIndex: vuSessions, nowMs: T0 + DEFAULT_DEBT_THRESHOLDS.verifiedUnreportedDueMs });
  assert.equal(atVU.debt.entries[0].due, true);

  // 4. unclosed (request, hasReply, work verified/archived/none, +10m from recordedAt)
  const ucItem = baseItem({
    id: 'fup_000000000005',
    kind: 'request',
    linkedSessionId: 'ses_0000000000000003',
    ownerReply: { kind: 'note', messageUid: uid(20), noteKey: 'laa-owner-note:evt_1', at: iso(T0 + MIN), recordedAt: iso(T0 + 2 * MIN), recordedBy: 'monet' },
  });
  const ucEvents = [{
    id: 'evt_000000000003',
    kind: 'session.returned',
    state: 'acked',
    sessionId: 'ses_0000000000000003',
    ackedAt: iso(T0),
    verdict: { verdict: 'verified', note: 'OK' },
  }];
  const ucSessions = indexSessions(new Map([['ses_0000000000000003', { id: 'ses_0000000000000003', phase: 'awaiting_review' }]]));
  const beforeUC = detectReportDebt({ items: [ucItem], inboxEvents: ucEvents, sessionIndex: ucSessions, nowMs: T0 + 2 * MIN + DEFAULT_DEBT_THRESHOLDS.unclosedDueMs - 1000 });
  assert.equal(beforeUC.debt.entries[0].class, 'unclosed');
  assert.equal(beforeUC.debt.entries[0].due, false);
  const atUC = detectReportDebt({ items: [ucItem], inboxEvents: ucEvents, sessionIndex: ucSessions, nowMs: T0 + 2 * MIN + DEFAULT_DEBT_THRESHOLDS.unclosedDueMs });
  assert.equal(atUC.debt.entries[0].due, true);

  // 5. unlinked_active (no linked session, !hasReply, +2h)
  const ulItem = baseItem({ id: 'fup_000000000006', kind: 'request', updatedAt: iso(T0) });
  const beforeUL = detectReportDebt({ items: [ulItem], nowMs: T0 + DEFAULT_DEBT_THRESHOLDS.unlinkedActiveDueMs - 1000 });
  assert.equal(beforeUL.debt.entries[0].class, 'unlinked_active');
  assert.equal(beforeUL.debt.entries[0].due, false);
  const atUL = detectReportDebt({ items: [ulItem], nowMs: T0 + DEFAULT_DEBT_THRESHOLDS.unlinkedActiveDueMs });
  assert.equal(atUL.debt.entries[0].due, true);
});

test('T19 & T20: 1:N shared session verified -> all 4 items verified; archived with noted only -> archived + verified_unreported', () => {
  const sesVerified = 'ses_aaaaaaaaaaaaaaaa';
  const sesArchived = 'ses_bbbbbbbbbbbbbbbb';
  const workUuid = '01a2433e-8d90-8189-a956-44c4f917ecfd';
  const sessionsById = new Map([
    [sesVerified, { id: sesVerified, phase: 'awaiting_review', delegate: { sessionId: workUuid } }],
    [sesArchived, { id: sesArchived, phase: 'closed', daemonArchivedAt: iso(T0 + 5 * MIN) }],
  ]);
  const sessionIndex = indexSessions(sessionsById);

  const fourItems = [1, 2, 3, 4].map((n) => baseItem({
    id: `fup_00000000000${n}`,
    linkedSessionId: n % 2 === 0 ? workUuid : sesVerified,
    linkedSessionIds: [n % 2 === 0 ? workUuid : sesVerified],
  }));
  const inboxEvents = [
    {
      id: 'evt_111111111111',
      kind: 'session.returned',
      state: 'acked',
      sessionId: sesVerified,
      ackedAt: iso(T0 + 10 * MIN),
      verdict: { verdict: 'verified', note: '照合済み' },
    },
    {
      id: 'evt_222222222222',
      kind: 'session.returned',
      state: 'acked',
      sessionId: sesArchived,
      ackedAt: iso(T0 + 6 * MIN),
      verdict: { verdict: 'noted', note: '対象会話はアーカイブ・削除済み' },
    },
  ];

  // T19: all 4 followups sharing one verified session become work.state='verified'
  const res19 = detectReportDebt({ items: fourItems, inboxEvents, sessionIndex, nowMs: T0 + 25 * MIN });
  assert.equal(res19.work.length, 4);
  assert.ok(res19.work.every((w) => w.work.state === 'verified' && w.work.eventId === 'evt_111111111111'));
  assert.equal(res19.debt.entries.length, 4);
  assert.ok(res19.debt.entries.every((e) => e.class === 'verified_unreported' && e.due === true));

  // T20: shared session archived with 'noted' only -> archived + verified_unreported
  const archivedItems = [5, 6].map((n) => baseItem({
    id: `fup_00000000000${n}`,
    linkedSessionId: sesArchived,
    linkedSessionIds: [sesArchived],
  }));
  const res20 = detectReportDebt({ items: archivedItems, inboxEvents, sessionIndex, nowMs: T0 + 20 * MIN });
  assert.equal(res20.work.length, 2);
  assert.ok(res20.work.every((w) => w.work.state === 'archived'));
  assert.equal(res20.debt.entries.length, 2);
  assert.ok(res20.debt.entries.every((e) => e.class === 'verified_unreported' && e.due === true));
});

test('T21: sweep auto-binds active item when laa-owner-note:<evt> exists in assistant rows', () => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-debt-autobind-'));
  try {
    let clock = T0;
    const store = createAllStaffFollowupStore({ file: join(dir, 'all-staff-followups.json'), now: () => clock });
    const item = store.create({
      title: 'テスト自動紐付け',
      instruction: '作業を報告',
      status: 'in_progress',
      linkedSessionId: 'ses_cccccccccccccccc',
    }, { defaultSource: 'monet', callerKind: 'monet' });

    const inboxEvents = [{
      id: 'evt_aaaaaaaaaaaa',
      kind: 'session.returned',
      state: 'acked',
      sessionId: 'ses_cccccccccccccccc',
      ackedAt: iso(T0 + 5 * MIN),
      verdict: { verdict: 'verified', note: 'OK' },
    }];
    const assistantRows = [{
      uid: uid(50),
      rowId: 50,
      at: iso(T0 + 6 * MIN),
      author: 'note',
      wrap: false,
      settled: true,
      mentionsStaff: false,
      noteKeys: ['laa-owner-note:evt_aaaaaaaaaaaa'],
      text: '完了報告',
    }];
    clock = T0 + 20 * MIN;
    const swept = store.sweep({
      inboxEvents,
      assistantRows,
      sessionsById: new Map([['ses_cccccccccccccccc', { id: 'ses_cccccccccccccccc', phase: 'awaiting_review' }]]),
      nowMs: clock,
    });
    assert.deepEqual(swept.boundIds, [item.id]);
    const updated = store.get(item.id);
    assert.equal(updated.ownerReply.kind, 'note');
    assert.equal(updated.ownerReply.noteKey, 'laa-owner-note:evt_aaaaaaaaaaaa');
    assert.equal(updated.work.state, 'verified');
    // Since it is still in_progress with ownerReply, it becomes unclosed debt (due after +10m from recordedAt).
    assert.equal(swept.debt.entries[0].class, 'unclosed');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('T22 & T23: orphan promise creates 1 item, covered creates 0, idempotent re-sweep writes nothing, debt capped at 50 with total', () => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-debt-promise-'));
  try {
    let clock = T0;
    const store = createAllStaffFollowupStore({ file: join(dir, 'all-staff-followups.json'), now: () => clock });
    // Create an active item covering owner message uid(100)
    const coveredRec = store.recordIntake(
      { uid: uid(100), rowId: 10, receivedAt: iso(T0), text: 'UIを修正して' },
      [{ index: 1, action: 'new', title: 'UI修正' }],
      { callerKind: 'monet', status: 'in_progress' },
    );
    assert.equal(coveredRec.created.length, 1);

    const ownerMessages = [
      { uid: uid(100), rowId: 10, receivedAt: iso(T0), text: 'UIを修正して' },
      { uid: uid(101), rowId: 20, receivedAt: iso(T0 + 2 * MIN), text: 'サーバーのメモリ使用量も見ておいて' },
    ];
    const assistantRows = [
      // Covered promise (preceded by uid(100) which has an active followup)
      { uid: uid(200), rowId: 11, at: iso(T0 + MIN), author: 'monet', wrap: false, settled: true, mentionsStaff: false, noteKeys: [], text: '承知しました。修正完了次第ご報告します。' },
      // Orphan promise (preceded by uid(101) which has NO active followup)
      { uid: uid(201), rowId: 21, at: iso(T0 + 3 * MIN), author: 'monet', wrap: false, settled: true, mentionsStaff: false, noteKeys: [], text: 'メモリ使用量を確認して報告します。' },
    ];

    clock = T0 + 10 * MIN;
    const s1 = store.sweep({ ownerMessages, assistantRows, nowMs: clock });
    assert.equal(s1.wrote, true);
    assert.equal(s1.createdIds.length, 1);
    const createdPromise = store.get(s1.createdIds[0]);
    assert.equal(createdPromise.kind, 'promise');
    assert.equal(createdPromise.promise.replyUid, uid(201));
    assert.equal(createdPromise.promise.ownerMessageUid, uid(101));

    // T23: second sweep with same inputs creates nothing and skips write!
    const s2 = store.sweep({ ownerMessages, assistantRows, nowMs: clock + 1000 });
    assert.equal(s2.createdIds.length, 0);
    assert.equal(s2.wrote, false);

    // Debt entries capped at 50 while total reflects full count
    const manyItems = Array.from({ length: 65 }, (_, i) => baseItem({
      id: `fup_${String(i + 1).padStart(12, '0')}`,
      kind: 'question',
      createdAt: iso(T0 - (i + 1) * MIN),
      updatedAt: iso(T0 - (i + 1) * MIN),
    }));
    const capped = detectReportDebt({ items: manyItems, nowMs: T0 + 2 * HOUR });
    assert.equal(capped.debt.total, 65);
    assert.equal(capped.debt.dueCount, 65);
    assert.equal(capped.debt.entries.length, 50);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('T24: quiet report-done with --check closes verified_unreported debt with zero false positives and preserves attention ranking', () => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-debt-quiet-'));
  try {
    let clock = T0;
    const store = createAllStaffFollowupStore({ file: join(dir, 'all-staff-followups.json'), now: () => clock });
    const item = store.create({
      title: '定型テスト修正',
      instruction: 'テスト修正してpush',
      status: 'in_progress',
      linkedSessionId: 'ses_dddddddddddddddd',
      ownerItems: [{ messageUid: uid(70), itemIndex: 1, text: 'テスト修正してmasterへpushして' }],
    }, { defaultSource: 'owner', callerKind: 'monet' });

    const inboxEvents = [{
      id: 'evt_quiet_debt_1',
      kind: 'session.returned',
      state: 'acked',
      sessionId: 'ses_dddddddddddddddd',
      ackedAt: iso(T0 + 5 * MIN),
      verdict: { verdict: 'verified', note: 'テスト合格・masterへpush確認済み。残件なし。' },
    }];
    const sessionsById = new Map([['ses_dddddddddddddddd', { id: 'ses_dddddddddddddddd', phase: 'awaiting_review' }]]);

    // Before report-done: verified_unreported debt is due and specifies closureMode='list_quiet_or_excerpt'
    clock = T0 + 20 * MIN;
    const before = store.sweep({ inboxEvents, sessionsById, nowMs: clock });
    assert.equal(before.debt.dueCount, 1);
    assert.equal(before.debt.entries[0].class, 'verified_unreported');
    assert.equal(before.debt.entries[0].closureMode, 'list_quiet_or_excerpt');
    assert.equal(store.counts().reportDebt, 1);

    // Close quietly with physical evidence --check (NO All Staff chat post!)
    const closed = store.reportDone(item.id, {
      completionSummary: 'テスト全件合格・master反映確認済み。残件なし。',
      itemChecks: [{ index: 1, evidence: 'commit abc1234 on origin/master; 50/50 tests green' }],
      quiet: true,
      callerKind: 'monet',
    });
    assert.equal(closed.status, 'completed_pending_owner');
    assert.equal(closed.completionDelivery, 'quiet');
    assert.equal(deriveReportState(closed), 'recorded_quiet');
    assert.equal(deriveAttentionLevel(closed), 'none');

    // Sweep after quiet closure -> ZERO debt, ZERO false-positive alerts!
    clock = T0 + 35 * MIN;
    const after = store.sweep({ inboxEvents, sessionsById, nowMs: clock });
    assert.equal(after.debt.total, 0);
    assert.equal(after.debt.dueCount, 0);
    assert.equal(store.counts().reportDebt, 0);
    assert.equal(store.counts().quietPending, 1);
    assert.equal(store.counts().attentionPending, 0);

    // Reopen clears quiet delivery and elevates to residual attention
    clock = T0 + 40 * MIN;
    const reopened = store.reopen(item.id, { note: '追加ケースも修正して', callerKind: 'owner' });
    assert.equal(reopened.item.completionDelivery, null);
    assert.equal(reopened.item.ownerReply, null);
    assert.equal(deriveAttentionLevel(reopened.item), 'residual');

    // Attention ranking check: needs_owner < residual < deliverable < excerpt < legacy < quiet
    const ranks = [
      attentionRank(baseItem({ attentionLevel: 'needs_owner' })),
      attentionRank(baseItem({ attentionLevel: 'residual' })),
      attentionRank(baseItem({ attentionLevel: 'deliverable' })),
      attentionRank(baseItem({ completionDelivery: 'excerpt' })),
      attentionRank(baseItem({})),
      attentionRank(baseItem({ completionDelivery: 'quiet' })),
    ];
    assert.deepEqual(ranks, [0, 1, 2, 3, 4, 5]);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('detectOwnerConfirmation distinguishes real confirmation asks from negated cues and polite closers', () => {
  assert.ok(detectOwnerConfirmation('以下の3案のうち、案Aで進めてよろしいでしょうか？'));
  assert.ok(detectOwnerConfirmation('サプリの4枠案を整理しました。この内容で登録してよいですか？'));
  assert.ok(detectOwnerConfirmation('公開前にご確認・ご承認をお願いします。'));
  assert.ok(detectOwnerConfirmation('社長のご判断待ちとして保留しています。'));
  assert.equal(detectOwnerConfirmation('社長の確認は不要です。そのまま進めます。'), null);
  assert.equal(detectOwnerConfirmation('完了しました。他に気になる点はありますか？'), null);
  assert.equal(detectOwnerConfirmation('```\n進めてよろしいでしょうか？\n```\n完了しました。'), null);
  assert.equal(detectOwnerConfirmation('> 進めてよろしいでしょうか？\n対応済みです。'), null);
});

test('sweep does NOT auto-lock Monet confirmation questions by default, while still clearing pre-existing confirmation locks on owner reply', () => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-confirm-'));
  try {
    let clock = T0;
    const store = createAllStaffFollowupStore({ file: join(dir, 'followups.json'), now: () => clock });
    const ownerMsg1 = { uid: uid(201), rowId: 100, receivedAt: iso(T0), text: 'Dan Koeの3案を提案して' };
    const monetAsk = {
      uid: uid(202),
      rowId: 101,
      at: iso(T0 + MIN),
      atMs: T0 + MIN,
      author: 'monet',
      settled: true,
      mentionsStaff: false,
      text: '3案をまとめました。案1（朝の要約配信）で進めてよろしいでしょうか？',
    };
    const res1 = store.sweep({ ownerMessages: [ownerMsg1], assistantRows: [monetAsk], nowMs: T0 + 2 * MIN });
    assert.equal(res1.createdIds.length, 0, 'owner 2026-12-18: never auto-create requiresOwnerApproval locks on agent questions');
    assert.equal(store.list().length, 0);

    // Even a Monet reply quoting a confirmation phrase (fup_d1d0efbba785 regression) creates zero locks.
    const quotedAsk = {
      uid: uid(204),
      rowId: 102,
      at: iso(T0 + 3 * MIN),
      atMs: T0 + 3 * MIN,
      author: 'monet',
      settled: true,
      mentionsStaff: false,
      text: '過去の会話末尾の「〜で進めてよろしいですか」が自動登録されていました。',
    };
    const resQ = store.sweep({ ownerMessages: [ownerMsg1], assistantRows: [monetAsk, quotedAsk], nowMs: T0 + 4 * MIN });
    assert.equal(resQ.createdIds.length, 0);

    // Pre-existing legacy auto-confirmation item is still cleared when the owner replies.
    const legacy = store.create({
      kind: 'request',
      title: '旧自動確認待ち',
      instruction: '案1で進めてよろしいでしょうか？',
      status: 'waiting',
      requiresOwnerApproval: true,
      attentionLevel: 'needs_owner',
    }, { callerKind: 'monet' });
    // Attach legacy confirmation metadata directly on the fixture file.
    const rawPath = join(dir, 'followups.json');
    const doc = JSON.parse(readFileSync(rawPath, 'utf8'));
    doc.items.find((it) => it.id === legacy.id).confirmation = { replyUid: monetAsk.uid, ownerMessageUid: ownerMsg1.uid, text: monetAsk.text, at: monetAsk.at };
    writeFileSync(rawPath, JSON.stringify(doc, null, 2));
    const store2 = createAllStaffFollowupStore({ file: rawPath, now: () => clock });

    const ownerReply = { uid: uid(203), rowId: 105, receivedAt: iso(T0 + 10 * MIN), text: '案1で進めて' };
    const res3 = store2.sweep({
      ownerMessages: [ownerMsg1, ownerReply],
      assistantRows: [monetAsk],
      nowMs: T0 + 11 * MIN,
    });
    assert.deepEqual(res3.clearedConfirmations, [legacy.id]);
    const after = store2.list().find((it) => it.id === legacy.id);
    assert.equal(after.requiresOwnerApproval, false);
    assert.equal(after.status, 'completed');
    assert.equal(after.completedBy, 'owner_reply');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('detectReportDebt keeps explicit autoLockConfirmations=true opt-in gated away from unrelated multi-item request batches', () => {
  const ownerMsg1 = { uid: uid(211), rowId: 200, receivedAt: iso(T0), text: '料金プランの構成を確認して' };
  const monetAsk = {
    uid: uid(212),
    rowId: 201,
    at: iso(T0 + MIN),
    atMs: T0 + MIN,
    author: 'monet',
    settled: true,
    mentionsStaff: false,
    text: '案1で進めてよろしいでしょうか？',
  };
  const offPlan = detectReportDebt({ ownerMessages: [ownerMsg1], assistantRows: [monetAsk], nowMs: T0 + 2 * MIN });
  assert.equal(offPlan.create.length, 0);

  const onPlan = detectReportDebt({
    ownerMessages: [ownerMsg1],
    assistantRows: [monetAsk],
    nowMs: T0 + 2 * MIN,
    autoLockConfirmations: true,
  });
  assert.equal(onPlan.create.length, 1);
  assert.equal(onPlan.create[0].requiresOwnerApproval, true);
  assert.equal(onPlan.create[0].status, 'waiting');

  const unrelatedBatch = {
    uid: uid(213),
    rowId: 205,
    receivedAt: iso(T0 + 10 * MIN),
    text: 'Hortensiaの改修依頼です。\n・タイトル位置を揃える\n・検索バーの高さを縮める\n・通知を5種類に固定する',
  };
  const existingItem = baseItem({
    id: 'fup_111111111111',
    status: 'waiting',
    requiresOwnerApproval: true,
    confirmation: onPlan.create[0].confirmation,
  });
  const keepPlan = detectReportDebt({
    items: [existingItem],
    ownerMessages: [ownerMsg1, unrelatedBatch],
    assistantRows: [monetAsk],
    nowMs: T0 + 11 * MIN,
  });
  assert.deepEqual(keepPlan.clearConfirmations, []);
});

test('isQuestion ignores query-string ? inside URLs while still detecting real questions with URLs', () => {
  assert.equal(
    isQuestion('・Todayというタブ名はもう合ってないとおもうかえて。\nhttps://x.com/uiuxjosh/status/2126924686856511723/photo/1?a=TsvduSxv5Mq8U3itmqI&s=46'),
    false,
  );
  assert.equal(
    isQuestion('https://x.com/foo/status/123?a=1&s=46 これって導入できますか？'),
    true,
  );
  assert.equal(
    isQuestion('この件どうなってますか'),
    true,
  );
});

test('sweep auto-retires open duplicate promises covered by sibling follow-ups and skips completed owner UIDs', () => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-promise-retire-'));
  try {
    let clock = T0;
    const store = createAllStaffFollowupStore({ file: join(dir, 'followups.json'), now: () => clock });

    // 1. Promise auto-created before intake recorded the real request for uid(301)
    const ownerMsg = { uid: uid(301), rowId: 10, receivedAt: iso(T0), text: '仕様を反映して' };
    const monetReply = {
      uid: uid(302),
      rowId: 11,
      at: iso(T0 + MIN),
      author: 'monet',
      settled: true,
      text: '検証と照合が終わり次第、依頼一覧へ記録してご報告します。',
    };
    const s1 = store.sweep({ ownerMessages: [ownerMsg], assistantRows: [monetReply], nowMs: T0 + 2 * MIN });
    assert.equal(s1.createdIds.length, 1);
    const promiseId = s1.createdIds[0];
    assert.equal(store.get(promiseId).kind, 'promise');
    assert.equal(store.get(promiseId).status, 'in_progress');

    // 2. Real request follow-up is recorded for the same owner message UID -> next sweep auto-retires the zombie promise
    const req = store.create({
      title: '仕様の反映',
      instruction: '仕様を反映して',
      status: 'in_progress',
      ownerItems: [{ messageUid: uid(301), itemIndex: 1, text: '仕様を反映して' }],
    }, { defaultSource: 'owner', callerKind: 'monet' });

    const s2 = store.sweep({ ownerMessages: [ownerMsg], assistantRows: [monetReply], nowMs: T0 + 4 * HOUR });
    assert.deepEqual(s2.retiredPromiseIds, [promiseId]);
    const retired = store.get(promiseId);
    assert.equal(retired.status, 'cancelled');
    assert.equal(retired.triggerReason, `superseded_by_followup:${req.id}`);
    assert.equal(s2.debt.entries.some((e) => e.followupId === promiseId), false);

    // 3. Completed owner message UID must not spawn a new zombie promise on sweep
    const doneReq = store.create({
      title: '完了済み依頼',
      instruction: '直して',
      status: 'in_progress',
      ownerItems: [{ messageUid: uid(303), itemIndex: 1, text: '直して' }],
    }, { defaultSource: 'owner', callerKind: 'monet' });
    store.update(doneReq.id, { status: 'completed' }, { callerKind: 'owner' });

    const doneOwnerMsg = { uid: uid(303), rowId: 20, receivedAt: iso(T0 + 5 * MIN), text: '直して' };
    const doneReply = {
      uid: uid(304),
      rowId: 21,
      at: iso(T0 + 6 * MIN),
      author: 'monet',
      settled: true,
      text: '完了次第ご報告します。',
    };
    const s3 = store.sweep({
      ownerMessages: [ownerMsg, doneOwnerMsg],
      assistantRows: [monetReply, doneReply],
      nowMs: T0 + 5 * HOUR,
    });
    assert.equal(s3.createdIds.length, 0);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('update allows reclassifying a URL-only misclassified question to request, but rejects real questions', () => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-reclassify-'));
  try {
    const store = createAllStaffFollowupStore({ file: join(dir, 'followups.json'), now: () => T0 });
    const fakeQ = store.create({
      kind: 'question',
      title: 'URL付き依頼',
      instruction: 'タブ名を変えて。\nhttps://x.com/uiuxjosh/status/123?a=1&s=46',
      status: 'in_progress',
      ownerItems: [{ messageUid: uid(401), itemIndex: 1, text: 'タブ名を変えて。\nhttps://x.com/uiuxjosh/status/123?a=1&s=46' }],
    }, { defaultSource: 'owner', callerKind: 'monet' });

    const fixed = store.update(fakeQ.id, { kind: 'request' }, { callerKind: 'monet' });
    assert.equal(fixed.kind, 'request');

    const realQ = store.create({
      kind: 'question',
      title: '本物の質問',
      instruction: '今の状況はどうなっていますか？',
      status: 'in_progress',
      ownerItems: [{ messageUid: uid(402), itemIndex: 1, text: '今の状況はどうなっていますか？' }],
    }, { defaultSource: 'owner', callerKind: 'monet' });

    assert.throws(
      () => store.update(realQ.id, { kind: 'request' }, { callerKind: 'monet' }),
      /cannot reclassify an actual question/,
    );
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('detectUnactionedAdoption catches prose-only recommendations while ignoring dispatched and rejected replies', () => {
  // Positive unactioned cases (actual historical drop patterns)
  const hit1 = detectUnactionedAdoption('是。国立国会図書館が公開したNDLOCR-Liteで、LAAのローカル前処理ツールとして十分に使えます。');
  assert.equal(hit1?.matched, true);
  const hit2 = detectUnactionedAdoption('解。Googleの新音声認識2種は個体名：Campanula の高精度枠として極めて有力です。');
  assert.equal(hit2?.matched, true);
  const hit3 = detectUnactionedAdoption('告。Adaの案を精査し、開発・状態領域を個体名：Spotlight から除外する方針を確定しました。');
  assert.equal(hit3?.matched, true);
  const hit4 = detectUnactionedAdoption('告。この最小構成で既存ハーネスの改修へ組み込みます。');
  assert.equal(hit4?.matched, true);

  // Already dispatched -> must NOT trigger
  assert.equal(detectUnactionedAdoption('是。十分に使えます。直ちにpi-googleのSessionを起動しました（ses_1234567890ab）。'), null);
  assert.equal(detectUnactionedAdoption('告。要件フローへ登録し、稼働中です。導入方針を確定しました。'), null);
  assert.equal(detectUnactionedAdoption('解。Firecrawl Localは12月4日に導入済みで、十分に使えます。'), null);

  // Rejected / deferred -> must NOT trigger
  assert.equal(detectUnactionedAdoption('否。OpenShellの導入は見送ります。'), null);
  assert.equal(detectUnactionedAdoption('解。Turnstoneは乗り換えは不要です。'), null);
  assert.equal(detectUnactionedAdoption('解。Sunra Clubは現時点では保留、極めて有力ですが見送り。'), null);
});

test('unactioned_adoption auto-creates fast-track follow-up (5 min SLA) and is idempotent across sweeps', () => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-debt-adopt-'));
  try {
    let clock = T0;
    const store = createAllStaffFollowupStore({ file: join(dir, 'all-staff-followups.json'), now: () => clock });
    const ownerMessages = [
      { uid: uid(501), rowId: 10, receivedAt: iso(T0), text: 'https://x.com/sakai_seven/status/123 これ使える？' },
      { uid: uid(502), rowId: 20, receivedAt: iso(T0 + MIN), text: 'https://x.com/sora_biz/status/456 これどう？' },
    ];
    const assistantRows = [
      // Unactioned adoption -> should auto-create a fast-track request!
      { uid: uid(601), rowId: 11, at: iso(T0 + MIN), author: 'monet', wrap: false, settled: true, mentionsStaff: false, noteKeys: [], text: '是。NDLOCR-Liteで、LAAのローカル前処理ツールとして十分に使えます。' },
      // Explicit rejection -> must NOT auto-create!
      { uid: uid(602), rowId: 21, at: iso(T0 + 2 * MIN), author: 'monet', wrap: false, settled: true, mentionsStaff: false, noteKeys: [], text: '否。Mac miniへの導入は見送ります。' },
    ];

    clock = T0 + 3 * MIN;
    const s1 = store.sweep({ ownerMessages, assistantRows, nowMs: clock });
    assert.equal(s1.wrote, true);
    assert.equal(s1.createdIds.length, 1);
    const created = store.get(s1.createdIds[0]);
    assert.equal(created.kind, 'request');
    assert.equal(created.adoption?.replyUid, uid(601));
    assert.equal(created.adoption?.ownerMessageUid, uid(501));

    // Not due yet at +3m (since reply at +1m, SLA is 5m -> due at +6m)
    assert.equal(s1.debt.dueCount, 0);
    assert.equal(s1.debt.entries[0]?.class, 'unactioned_adoption');

    // Due at +6m (5m after reply)
    clock = T0 + 6 * MIN;
    const s2 = store.sweep({ ownerMessages, assistantRows, nowMs: clock });
    assert.equal(s2.createdIds.length, 0);
    assert.equal(s2.debt.dueCount, 1);
    assert.equal(s2.debt.entries[0]?.class, 'unactioned_adoption');
    assert.equal(s2.debt.entries[0]?.due, true);

    // Once linked to a pi-google Session, debt clears immediately!
    store.update(created.id, { linkedSessionId: 'ses_aaaaaaaaaaaaaaaa' }, { callerKind: 'monet' });
    const s3 = store.sweep({ ownerMessages, assistantRows, nowMs: clock + MIN });
    assert.equal(s3.debt.dueCount, 0);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('deriveAttentionLevel classifies both Hortensia Ultra Drive links and live LAA HTTPS URLs as deliverable', async () => {
  const { deriveAttentionLevel } = await import('../src/all-staff-report-debt.mjs');
  assert.equal(
    deriveAttentionLevel({ completionSummary: 'Magnolia LPを公開しました。 https://magnolia.laa-inc.com/lp' }),
    'deliverable',
  );
  assert.equal(
    deriveAttentionLevel({ verifiedArtifacts: ['hortensia://drive?account=ultra&id=1AbCdEfGhIjKlMnOp&kind=file'] }),
    'deliverable',
  );
});
