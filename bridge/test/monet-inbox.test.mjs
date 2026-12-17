import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, statSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { KEEP_MS, createMonetInbox, monetDigest } from '../src/monet/inbox.mjs';
import { decisionEvents, findingEvents, sessionEvent, sessionOrigin } from '../src/monet/events.mjs';
import { lastAssistantText, packetFor } from '../src/monet/evidence.mjs';
import { createDecisionStore } from '../src/decisions/store.mjs';
import { createFlowPipeline } from '../src/flow/pipeline.mjs';
import { createFlowRequirements } from '../src/flow/requirements.mjs';
import { createFlowStore } from '../src/flow/store.mjs';
import { loadFlowConfig } from '../src/flow/config.mjs';
import { createProjectStore } from '../src/routes/projects.mjs';

const T0 = Date.parse('2026-11-28T09:00:00.000Z');
function harness(t, options = {}) {
  const dir = mkdtempSync(join(tmpdir(), 'monet-inbox-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const clock = { now: T0 };
  const make = () => createMonetInbox({ dir, now: () => clock.now, ...options });
  return { dir, clock, inbox: make(), reopen: make };
}
const returned = (n, extra = {}) => ({ kind: 'session.returned', key: `ses_${String(n).padStart(16, '0')}:session.returned:t${n}`,
  sessionId: `ses_${String(n).padStart(16, '0')}`, origin: 'laa-bridge', packet: { title: `作業${n}` }, ...extra });

test('one event per key, kept across a restart', (t) => {
  const h = harness(t);
  const first = h.inbox.offer(returned(1));
  assert.equal(first.created, true);
  assert.match(first.event.id, /^evt_[0-9a-f]{12}$/);
  assert.equal(first.event.audience, 'internal');
  assert.equal(first.event.state, 'new');
  assert.equal(h.inbox.offer(returned(1, { packet: { title: '別の文面' } })).created, false);
  const again = h.reopen();
  assert.equal(again.offer(returned(1)).event.id, first.event.id);
  assert.equal(again.get(first.event.id).audience, 'internal');
  assert.deepEqual(again.counts(), { new: 1, claimed: 0, acked: 0, failed: 0 });
  assert.throws(() => h.inbox.offer({ kind: 'session.exploded', key: 'k' }), /known kind/);
});

test('a claim leases an event to one turn; an expired lease is offered again', (t) => {
  const h = harness(t, { leaseMs: 600_000 });
  h.inbox.offer(returned(1));
  h.inbox.offer(returned(2));
  h.inbox.offer(returned(3, { handler: 'digest' }));
  h.inbox.offer(returned(4, { handler: 'pipeline' }));
  const first = h.inbox.claim({ limit: 5 });
  assert.deepEqual(first.events.map((event) => event.packet.title), ['作業1', '作業2']);
  assert.ok(first.events.every((event) => event.state === 'claimed' && event.attempts === 1));
  assert.deepEqual(h.inbox.claim({ limit: 5 }).events, []);
  h.clock.now += 600_001;
  assert.deepEqual(h.inbox.claim({ limit: 1 }).events.map((event) => [event.packet.title, event.attempts]), [['作業1', 2]]);
  // Digest-only events are records: born acknowledged, never claimed.
  assert.equal(h.inbox.list({ handler: 'digest' })[0].state, 'acked');
  assert.equal(h.inbox.claim({ handler: 'pipeline' }).events.length, 1);
});

test('an event nobody answers is offered three times, then fails and is reported exactly once', (t) => {
  const h = harness(t, { leaseMs: 1000, maxAttempts: 3 });
  const { event } = h.inbox.offer(returned(1));
  for (let attempt = 1; attempt <= 3; attempt += 1) {
    const { events, exhausted } = h.inbox.claim();
    assert.equal(events[0].attempts, attempt);
    assert.deepEqual(exhausted, []);
    h.clock.now += 1001;
  }
  const last = h.inbox.claim();
  assert.deepEqual(last.events, []);
  assert.deepEqual(last.exhausted.map((row) => [row.id, row.state, row.error]), [[event.id, 'failed', 'verification_unanswered']]);
  assert.deepEqual(h.inbox.claim(), { events: [], exhausted: [] });
  // Re-armed by a decision, it is offered from the start again.
  assert.equal(h.inbox.rearm(event.id).state, 'new');
  assert.equal(h.inbox.claim().events[0].attempts, 1);
});

test('a verdict closes an event; the same verdict replays, a different one is refused', (t) => {
  const h = harness(t);
  const { event } = h.inbox.offer(returned(1));
  h.inbox.claim();
  const verdict = { verdict: 'verified', note: '実物を確認' };
  const acked = h.inbox.ack(event.id, verdict);
  assert.equal(acked.event.state, 'acked');
  assert.deepEqual(acked.event.verdict, { ...verdict, by: 'monet' });
  assert.equal(h.inbox.ack(event.id, verdict).replayed, true);
  assert.throws(() => h.inbox.ack(event.id, { verdict: 'rework' }), /already has a verdict/);
  assert.throws(() => h.inbox.ack('evt_ffffffffffff', verdict), /not found/);
  const other = h.inbox.offer(returned(2)).event;
  h.inbox.claim();
  assert.equal(h.inbox.release(other.id, { refund: true }).attempts, 0);
  assert.equal(h.inbox.fail(other.id, 'boom').state, 'failed');
  assert.throws(() => h.inbox.ack(other.id, verdict), /re-arm/);
});

test('session events: every origin, but not children, routines, archived rows or a session waiting on the board', () => {
  const row = (extra = {}) => ({ id: 'ses_00000000000000aa', name: 'Bridge｜件数', phase: 'awaiting_review', attentionTimestamp: '2026-11-28T09:00:00Z', projectId: 'prj_aaaaaaaaaaaa',
    delegate: { sessionId: 'agent-1' }, source: 'paseo', ...extra });
  const event = sessionEvent({ previous: 'running', current: row() });
  assert.equal(event.kind, 'session.returned');
  assert.equal(event.audience, 'internal');
  assert.equal(event.key, 'ses_00000000000000aa:session.returned:2026-11-28T09:00:00Z');
  assert.equal(event.origin, 'work');
  const errEvent = sessionEvent({ previous: 'running', current: row({ phase: 'error' }) });
  assert.equal(errEvent.kind, 'session.error');
  assert.equal(errEvent.audience, 'internal');
  assert.equal(sessionEvent({ previous: 'awaiting_review', current: row({ attentionReason: 'finished' }) }).kind, 'session.returned');
  assert.equal(sessionEvent({ previous: 'awaiting_review', current: row() }), null);
  assert.equal(sessionEvent({ current: row(), reconciled: true }).kind, 'session.returned');
  assert.equal(sessionEvent({ previous: 'running', current: row({ phase: 'running' }) }), null);
  for (const skipped of [{ parentId: 'ses_00000000000000bb' }, { routine: 'nightly' }, { archivedAt: 'x' }, { daemonArchivedAt: 'x' }, { daemonDeletedAt: 'x' }]) {
    assert.equal(sessionEvent({ previous: 'running', current: row(skipped) }), null);
  }
  assert.equal(sessionEvent({ previous: 'running', current: row(), child: true }), null);
  assert.equal(sessionEvent({ previous: 'running', current: row(), hasOpenDecision: true }), null);
  assert.equal(sessionEvent({ previous: 'running', current: row({ phase: 'error' }), hasOpenDecision: true }).kind, 'session.error');
  assert.equal(sessionOrigin(row({ delegate: { origin: 'laa-bridge', sessionId: 'a' } })), 'laa-bridge');
  assert.equal(sessionOrigin(row(), { 'laa.personal_agent': 'worker' }), 'hermes-conduit');
  assert.equal(sessionOrigin(row({ source: 'bridge' })), 'laa-bridge');
});

test('decision and finding events: stored answers reach Monet, delivered ones are digest-only, history is skipped', () => {
  const since = '2026-11-28T09:00:00.000Z';
  const answered = (id, state, extra = {}) => ({ id: `dec_${id.repeat(16)}`, status: 'answered', title: `判断${id}`, summary: 's', category: 'delegable', createdAt: since,
    options: [{ label: '案A', recommended: true }, { label: '案B', recommended: false }], source: { paseoAgentId: state === 'stored' ? null : 'agent-1', sessionId: null },
    answer: { optionIndex: 0, label: '案A', note: null, answeredAt: '2026-11-28T09:05:00.000Z', answeredBy: 'owner' }, delivery: { state, attempts: 1 }, ...extra });
  const open = { ...answered('c', 'stored'), status: 'open', answer: null, delivery: null };
  const records = [answered('a', 'stored'), answered('b', 'delivered'), open, { ...open, id: `dec_${'d'.repeat(16)}`, category: 'owner' },
    answered('e', 'stored', { answer: { ...answered('e', 'stored').answer, answeredAt: '2026-11-27T00:00:00.000Z' } })];
  const events = decisionEvents(records, { since });
  assert.ok(events.every((event) => event.audience === 'internal'));
  assert.deepEqual(events.map((event) => [event.kind, event.handler, event.key]), [
    ['decision.answered', 'monet', `dec_${'a'.repeat(16)}:answer:1`], ['decision.answered', 'digest', `dec_${'b'.repeat(16)}:answer:1`], ['decision.opened', 'monet', `dec_${'c'.repeat(16)}:open`]]);
  const linked = decisionEvents(records, { since, link: (r) => (/^dec_[ac]+$/.test(r.id) ? { fields: { flowId: 'flw_000000000001' }, answered: 'pipeline', skipOpen: true } : null) });
  assert.deepEqual(linked.map((event) => [event.kind, event.handler, event.flowId ?? null]), [['decision.answered', 'pipeline', 'flw_000000000001'], ['decision.answered', 'digest', null]]);
  assert.equal(decisionEvents(records, { since, offerOpen: false }).some((event) => event.kind === 'decision.opened'), false);
  const findings = findingEvents([{ id: `fnd_${'1'.repeat(16)}`, status: 'delegated', pickup: null, delegatedAt: since, title: '気づき', found: 'f', plan: 'p', effort: 'small', source: { sessionId: null } },
    { id: `fnd_${'2'.repeat(16)}`, status: 'delegated', pickup: { at: since, plan: 'x' }, delegatedAt: since, title: '着手済み', source: {} },
    { id: `fnd_${'3'.repeat(16)}`, status: 'open', pickup: null, delegatedAt: null, title: '未委譲', source: {} }], { since });
  assert.ok(findings.every((event) => event.audience === 'internal'));
  assert.deepEqual(findings.map((event) => [event.kind, event.key, event.packet.title]), [['finding.delegated', `fnd_${'1'.repeat(16)}:delegated`, '気づき']]);
});

test('evidence packet: the slip as fields, the tail of the last reply, the acceptance list', () => {
  const event = { id: 'evt_000000000001', kind: 'session.returned', packet: { title: 'Bridge｜件数' } };
  const reply = `${'前置き'.repeat(3000)}\nRESULT: done\nCHANGED: x.mjs — abc\nVERIFIED: node --test — pass\nRESIDUAL: none\nNEEDS_OWNER: none`;
  const packet = packetFor({ event, session: { id: 'ses_00000000000000aa', name: 'Bridge｜件数', phase: 'awaiting_review' },
    requirement: { id: 'req_000000000001', title: '件数を出す', status: 'in_progress', acceptance: [{ id: 'a1', text: '件数が出る', check: '開く', status: 'open', note: null }] },
    pkg: { id: 'wp1', title: 'Bridge｜件数', task: { completion: 'done' }, owns: [], rework: 1 }, lastMessage: reply });
  assert.equal(packet.claimedResult, 'done');
  assert.equal(packet.slip.VERIFIED, 'node --test — pass');
  assert.deepEqual(packet.acceptance, [{ id: 'a1', text: '件数が出る', check: '開く', status: 'open' }]);
  assert.equal([...packet.lastMessage].length, 6001);
  assert.ok(packet.lastMessage.endsWith('NEEDS_OWNER: none'));
  assert.equal(packet.package.rework, 1);
  assert.equal(packetFor({ event, unavailable: 'conversation_unavailable' }).slipPresent, false);
  assert.equal(lastAssistantText([{ role: 'assistant', text: '古い' }, { role: 'user', text: '直して' }, { role: 'assistant', text: '新しい' }, { role: 'user', text: 'x' }]), '新しい');
});

test('digest stays within 600 characters and names what is waiting', (t) => {
  const h = harness(t);
  for (let n = 1; n <= 12; n += 1) h.inbox.offer(returned(n, { packet: { title: `とても長い作業の名前とても長い作業の名前とても長い作業の名前${n}` } }));
  const flows = Array.from({ length: 9 }, (_, n) => ({ id: `flw_${String(n).padStart(12, '0')}`, state: n === 0 ? 'reported' : 'verifying', request: { title: `要件${n}`.repeat(20) },
    packages: [{ state: 'verified' }, { state: 'running' }] }));
  const text = monetDigest({ events: h.inbox.list({ limit: 40 }), flows });
  assert.ok(monetDigest({ events: h.inbox.list({ limit: 40 }), flows }).length <= 600);
  assert.match(text, /^受信箱: 未照合12件 \/ 進行中の要件フロー8件/);
  assert.match(text, /照合中 1\/2/);
  assert.equal(monetDigest({}), '受信箱: 未照合0件 / 進行中の要件フロー0件');
});

test('offer supersedes older new session.returned for same session, reconcile clears stale items, and claim prioritizes hermes-conduit & flow events', (t) => {
  const h = harness(t);
  const sesA = `ses_${'a'.repeat(16)}`;
  const sesB = `ses_${'b'.repeat(16)}`;
  const sesC = `ses_${'c'.repeat(16)}`;

  // Offering a newer session.returned for sesA supersedes the earlier new one.
  const firstA = h.inbox.offer({ kind: 'session.returned', key: `${sesA}:ret:1`, sessionId: sesA, origin: 'work', packet: { title: 'A1' } }).event;
  h.clock.now += 1000;
  const secondA = h.inbox.offer({ kind: 'session.returned', key: `${sesA}:ret:2`, sessionId: sesA, origin: 'work', packet: { title: 'A2' } }).event;
  assert.equal(h.inbox.get(firstA.id).state, 'acked');
  assert.deepEqual(h.inbox.get(firstA.id).verdict, { verdict: 'noted', note: 'より新しい返却に統合', by: 'bridge' });
  assert.equal(h.inbox.get(secondA.id).state, 'new');

  // Reconcile closes stale decision.opened and archived session.returned.
  const decOpen = `dec_${'1'.repeat(16)}`;
  const decClosed = `dec_${'2'.repeat(16)}`;
  h.inbox.offer({ kind: 'decision.opened', key: `${decOpen}:open`, decisionId: decOpen, packet: { title: '未解決' } });
  h.inbox.offer({ kind: 'decision.opened', key: `${decClosed}:open`, decisionId: decClosed, packet: { title: '解決済み' } });
  h.inbox.offer({ kind: 'session.returned', key: `${sesB}:ret:1`, sessionId: sesB, origin: 'hermes-conduit', packet: { title: 'アーカイブ済み' } });

  const rec = h.inbox.reconcile({
    isDecisionOpen: (id) => id === decOpen,
    isSessionLive: (id) => id !== sesB,
  });
  assert.equal(rec.decisionsAcked, 1);
  assert.equal(rec.sessionsAcked, 1);

  // Claim prioritizes flow.step / decision.answered and hermes-conduit ahead of generic work returns.
  h.inbox.offer({ kind: 'session.returned', key: `${sesC}:ret:1`, sessionId: sesC, origin: 'hermes-conduit', packet: { title: 'Conduit依頼' } });
  h.inbox.offer({ kind: 'flow.step', key: 'flw_1:failed', flowId: 'flw_000000000001', packet: { title: 'フローステップ' } });
  h.inbox.offer({ kind: 'decision.answered', key: 'dec_ans:1', decisionId: decOpen, packet: { title: '判断回答' } });

  const claimed = h.inbox.claim({ limit: 5 });
  assert.deepEqual(claimed.events.map((e) => e.packet.title), ['フローステップ', '判断回答', 'Conduit依頼', '未解決', 'A2']);

  // Reconcile closes superseded historical failed session events once a newer event for that session is acked.
  const sesD = `ses_${'d'.repeat(16)}`;
  const oldFail = h.inbox.offer({ kind: 'session.returned', key: `${sesD}:ret:1`, sessionId: sesD, origin: 'hermes-conduit', packet: { title: '旧失敗' } }).event;
  h.inbox.fail(oldFail.id, 'verification_unanswered');
  h.clock.now += 2000;
  const newerOk = h.inbox.offer({ kind: 'session.returned', key: `${sesD}:ret:2`, sessionId: sesD, origin: 'hermes-conduit', packet: { title: '新成功' } }).event;
  h.inbox.ack(newerOk.id, { verdict: 'verified', note: '照合済み' });
  const rec2 = h.inbox.reconcile();
  assert.equal(rec2.coalesced, 1);
  assert.equal(h.inbox.get(oldFail.id).state, 'acked');
  assert.equal(h.inbox.get(oldFail.id).verdict.note, 'より新しい照合済み返却で解消');
});

test('pipeline scan & claim auto-reconcile stale inbox items and raiseUnverified skips decision.opened', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'monet-pipeline-rec-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  let clock = T0;
  const now = () => clock;
  const projects = createProjectStore({ file: join(dir, 'projects.json'), now });
  const flows = createFlowStore({ dir, now });
  const inbox = createMonetInbox({ dir, now, leaseMs: 1000, maxAttempts: 1 });
  const requirements = createFlowRequirements({ projects, now });
  const decisionStore = createDecisionStore({ dir, now });
  const sessionStore = {
    all: () => [{ id: `ses_${'a'.repeat(16)}`, name: 'Live', phase: 'awaiting_review' }, { id: `ses_${'b'.repeat(16)}`, name: 'Arch', archivedAt: '2026-11-28T00:00:00Z' }],
    get: (id) => sessionStore.all().find((r) => r.id === id) ?? null,
  };
  const pipeline = createFlowPipeline({
    flows,
    inbox,
    requirements,
    projects,
    sessionStore,
    decisionStore,
    runners: { startSession: async () => ({}), lastReply: async () => '', send: async () => ({}), stop: async () => {}, runStaff: async () => ({}) },
    config: () => loadFlowConfig({ file: join(dir, 'none.json') }),
    now,
  });

  // Add a decision, then withdraw it; offer a stale decision.opened and an archived session.returned.
  const dec = decisionStore.add({
    title: '取り下げられる判断', summary: '説明', impact: '【任せられる】テスト', requestId: 'r-dec',
    options: [{ label: 'A', recommended: true }, { label: 'B' }], source: {},
  }).decision;
  decisionStore.withdraw(dec.id, '解決');
  inbox.offer({ kind: 'decision.opened', key: `${dec.id}:open`, decisionId: dec.id, packet: { title: '解決済み判断' } });
  inbox.offer({ kind: 'session.returned', key: `ses_${'b'.repeat(16)}:ret:1`, sessionId: `ses_${'b'.repeat(16)}`, origin: 'work', packet: { title: '古い会話' } });

  // Also test that an exhausted decision.opened NEVER raises Monetが照合できなかった返却.
  const openDec = decisionStore.add({
    title: '未回答の判断', summary: '説明', impact: '【任せられる】テスト', requestId: 'r-open',
    options: [{ label: 'A', recommended: true }, { label: 'B' }], source: {},
  }).decision;
  const openEvt = inbox.offer({ kind: 'decision.opened', key: `${openDec.id}:open`, decisionId: openDec.id, packet: { title: '未回答' } }).event;

  pipeline.scan();
  assert.equal(inbox.get(openEvt.id).state, 'new');
  // First claim leases openEvt (attempts becomes 1 = maxAttempts), stale ones already auto-acked by scan/claim.
  const first = await pipeline.claim({ limit: 5 });
  assert.deepEqual(first.events.map((e) => e.id), [openEvt.id]);
  clock += 1001;
  // Second claim exhausts openEvt -> failed, but raiseUnverified returns null (no board item raised).
  const second = await pipeline.claim({ limit: 5 });
  assert.equal(second.exhausted.length, 1);
  assert.equal(second.exhausted[0].decisionId, null);
  assert.equal(decisionStore.all().filter((d) => d.title === 'Monetが照合できなかった返却').length, 0);
});

test('pipeline attaches active followupId on session return/scan and claim prioritizes followup returns', async (t) => {
  const { createAllStaffFollowupStore } = await import('../src/all-staff-followups.mjs');
  const dir = mkdtempSync(join(tmpdir(), 'monet-inbox-fup-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const now = () => Date.parse('2026-12-05T04:00:00.000Z');
  const inbox = createMonetInbox({ dir, now });
  const flows = createFlowStore({ dir, now });
  const projects = createProjectStore({ file: join(dir, 'projects.json'), now });
  const decisionStore = createDecisionStore({ dir, now });
  const followupStore = createAllStaffFollowupStore({ file: join(dir, 'all-staff-followups.json'), now });

  const oldUnlinkedSid = `ses_${'1'.repeat(16)}`;
  const redoBridgeSid = `ses_${'2'.repeat(16)}`;
  const redoWorkSid = '01a2433e-8d90-8189-a956-44c4f917ecfd';
  const sessionRows = [
    { id: oldUnlinkedSid, name: 'Unlinked old session', phase: 'awaiting_review' },
    { id: redoBridgeSid, name: 'PR動画刷新', phase: 'awaiting_review', delegate: { sessionId: redoWorkSid } },
  ];
  const sessionStore = {
    all: () => sessionRows,
    get: (id) => sessionRows.find((r) => r.id === id) ?? null,
  };

  const fup = followupStore.create({
    title: 'PR動画刷新',
    instruction: 'PRを再制作',
    status: 'in_progress',
    linkedSessionId: redoWorkSid,
  });

  // Unlinked older event offered first.
  const oldEvt = inbox.offer({
    kind: 'session.returned', key: `${oldUnlinkedSid}:ret:1`, sessionId: oldUnlinkedSid,
    origin: 'hermes-conduit', packet: { title: 'Unlinked old session' },
  }).event;

  const pipeline = createFlowPipeline({
    flows, inbox, requirements: createFlowRequirements({ projects, now }), projects,
    sessionStore, decisionStore, followupStore,
    runners: { startSession: async () => ({}), lastReply: async () => '', send: async () => ({}), stop: async () => {}, runStaff: async () => ({}) },
    config: () => loadFlowConfig({ file: join(dir, 'none.json') }),
    now,
  });

  // Followup-linked session returns later, gets followupId automatically, and jumps ahead on claim.
  const redoEvt = pipeline.onTransition({
    previous: 'running',
    current: { id: redoBridgeSid, name: 'PR動画刷新', phase: 'awaiting_review', delegate: { sessionId: redoWorkSid, origin: 'hermes-conduit' }, updatedAt: '2026-12-05T04:00:00.000Z' },
  });
  assert.equal(redoEvt.followupId, fup.id);

  const claimed = await pipeline.claim({ limit: 2 });
  assert.deepEqual(claimed.events.map((e) => e.id), [redoEvt.id, oldEvt.id]);
});

test('T24: claim({ids}) leases exact ids, ignores unknown/acked ids, and HTTP route rejects non-array ids', async (t) => {
  const h = harness(t);
  const e1 = h.inbox.offer(returned(1)).event;
  const e2 = h.inbox.offer(returned(2)).event;
  const e3 = h.inbox.offer(returned(3)).event;
  h.inbox.ack(e3.id, { verdict: 'noted', note: '済' });

  const claimed = h.inbox.claim({ ids: [e2.id, e3.id, 'evt_ffffffffffff'] });
  assert.deepEqual(claimed.events.map((e) => e.id), [e2.id]);
  assert.equal(h.inbox.get(e1.id).state, 'new');
  assert.equal(h.inbox.get(e2.id).state, 'claimed');

  const { flowRoutes } = await import('../src/routes/flow.mjs');
  const { createHash, randomBytes } = await import('node:crypto');
  const token = randomBytes(32).toString('base64url');
  const tokenHash = createHash('sha256').update(token).digest('hex');
  const routes = flowRoutes({
    pipeline: { claim: async () => ({ events: [], exhausted: [] }) },
    flows: { list: () => [], get: () => null },
    inbox: h.inbox,
    tokenHash,
  });
  const claimRoute = routes.find((r) => r.path === '/v1/monet/inbox/claim');
  await assert.rejects(
    () => claimRoute.handler({
      req: { headers: { authorization: `Bearer ${token}` } },
      rawBody: JSON.stringify({ ids: 'evt_000000000001' }),
      params: [],
    }),
    (err) => err.status === 400 && err.code === 'payload_invalid',
  );
});

test('reconcile auto-acks claimed session events belonging to archived sessions', (t) => {
  const h = harness(t);
  const archived = `ses_${'e'.repeat(16)}`;
  const live = `ses_${'f'.repeat(16)}`;
  const { event: claimedArchived } = h.inbox.offer({ kind: 'session.returned', key: `${archived}:ret:1`, sessionId: archived, origin: 'work', packet: { title: 'アーカイブ済み会話の返却' } });
  const { event: claimedLive } = h.inbox.offer({ kind: 'session.returned', key: `${live}:ret:1`, sessionId: live, origin: 'work', packet: { title: '生存中の会話' } });
  const claimed = h.inbox.claim({ limit: 10 });
  assert.deepEqual(claimed.events.map((e) => e.id).sort(), [claimedArchived.id, claimedLive.id].sort());
  assert.equal(h.inbox.get(claimedArchived.id).state, 'claimed');

  const rec = h.inbox.reconcile({ isSessionLive: (id) => id === live });
  assert.equal(rec.sessionsAcked, 1);
  assert.equal(h.inbox.get(claimedArchived.id).state, 'acked');
  assert.equal(h.inbox.get(claimedArchived.id).verdict.note, '対象会話はアーカイブ・削除済み');
  assert.equal(h.inbox.get(claimedLive.id).state, 'claimed', 'live claimed events must not be acked');

  // session.stalled for an archived session is cleaned up the same way.
  const { event: stalled } = h.inbox.offer({ kind: 'session.stalled', key: `${archived}:stalled:1`, sessionId: archived, origin: 'work', packet: { title: '停滞' } });
  assert.equal(h.inbox.reconcile({ isSessionLive: (id) => id === live }).sessionsAcked, 1);
  assert.equal(h.inbox.get(stalled.id).state, 'acked');
});

test('no-op duplicate offer, reconcile, claim and replayed ack skip disk writes and stay sub-second', (t) => {
  const h = harness(t);
  const { event } = h.inbox.offer(returned(1));
  h.inbox.claim({ limit: 1 });
  const verdict = { verdict: 'verified', note: '確認済み' };
  h.inbox.ack(event.id, verdict);

  const before = statSync(h.inbox.file);
  const started = Date.now();
  for (let i = 0; i < 300; i += 1) {
    assert.equal(h.inbox.offer(returned(1)).created, false);
  }
  assert.equal(h.inbox.reconcile({ isDecisionOpen: () => true, isSessionLive: () => true }).reconciled, 0);
  assert.deepEqual(h.inbox.claim({ limit: 5 }), { events: [], exhausted: [] });
  assert.equal(h.inbox.ack(event.id, verdict).replayed, true);
  const elapsedMs = Date.now() - started;

  const after = statSync(h.inbox.file);
  assert.equal(after.ino, before.ino, 'no-op inbox calls must not atomically rewrite monet-inbox.json');
  assert.equal(after.mtimeMs, before.mtimeMs, 'no-op inbox calls must not touch monet-inbox.json mtime');
  assert.ok(elapsedMs < 1000, `300 duplicate offers + no-op reconcile/claim took ${elapsedMs}ms`);
});

test('pruned terminal keys stay deduplicated in seenKeys across restarts with zero disk write, and decisionEvents skips expired answers', (t) => {
  const h = harness(t);
  const firstDecKey = `dec_${'1'.repeat(16)}:answer:1`;
  const first = h.inbox.offer({
    kind: 'decision.answered',
    key: firstDecKey,
    decisionId: `dec_${'1'.repeat(16)}`,
    handler: 'monet',
    origin: 'monet',
    packet: { title: '旧判断', delivery: 'stored' },
  });
  assert.equal(first.created, true);
  h.inbox.claim({ limit: 1 });
  h.inbox.ack(first.event.id, { verdict: 'noted', note: '確認済み' });

  // Push >400 terminal digest events so firstDecKey is evicted from `events` into `seenKeys`.
  for (let i = 0; i < 410; i += 1) {
    h.clock.now += 1000;
    h.inbox.offer({
      kind: 'decision.answered',
      key: `dec_${String(i + 2).padStart(16, '0')}:answer:1`,
      decisionId: `dec_${String(i + 2).padStart(16, '0')}`,
      handler: 'digest',
      origin: 'work',
      packet: { title: `d${i}`, delivery: 'delivered' },
    });
  }
  assert.equal(h.inbox.counts().acked, 400);

  const before = statSync(h.inbox.file);
  const replay = h.inbox.offer({
    kind: 'decision.answered',
    key: firstDecKey,
    decisionId: `dec_${'1'.repeat(16)}`,
    handler: 'monet',
    origin: 'monet',
    packet: { title: '旧判断', delivery: 'stored' },
  });
  assert.equal(replay.created, false, 'evicted terminal key must not be re-offered as new');
  assert.equal(replay.event.id, first.event.id);
  assert.equal(replay.event.state, 'acked');
  const after = statSync(h.inbox.file);
  assert.equal(after.ino, before.ino, 'seenKeys hit must not rewrite monet-inbox.json');
  assert.equal(after.mtimeMs, before.mtimeMs);

  // Persists across reopen.
  const reopened = h.reopen();
  assert.equal(reopened.offer({
    kind: 'decision.answered',
    key: firstDecKey,
    decisionId: `dec_${'1'.repeat(16)}`,
    handler: 'monet',
    packet: { title: '旧判断' },
  }).created, false);

  // decisionEvents skips answered decisions older than maxAgeMs while keeping recent and open ones.
  const nowMs = T0 + KEEP_MS + 3600_000;
  const oldAnswered = {
    id: `dec_${'a'.repeat(16)}`, status: 'answered', title: '古い回答', category: 'delegable',
    createdAt: new Date(T0).toISOString(), options: [{ label: 'A', recommended: true }],
    source: { sessionId: null, paseoAgentId: null },
    answer: { optionIndex: 0, label: 'A', answeredAt: new Date(T0).toISOString(), answeredBy: 'monet' },
    delivery: { state: 'stored', attempts: 1 },
  };
  const recentAnswered = {
    ...oldAnswered, id: `dec_${'b'.repeat(16)}`, title: '新しい回答',
    answer: { ...oldAnswered.answer, answeredAt: new Date(nowMs - 60_000).toISOString() },
  };
  const oldOpen = {
    ...oldAnswered, id: `dec_${'c'.repeat(16)}`, status: 'open', title: '古い未回答',
    answer: null, delivery: null,
  };
  const emitted = decisionEvents([oldAnswered, recentAnswered, oldOpen], {
    since: new Date(T0 - 1000).toISOString(),
    now: nowMs,
    maxAgeMs: KEEP_MS,
  });
  assert.deepEqual(emitted.map((e) => e.decisionId), [recentAnswered.id, oldOpen.id]);
});
