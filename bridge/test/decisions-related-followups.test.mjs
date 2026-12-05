// wp3 (2026-12-06): every decision item from list and status carries
// relatedFollowups — the active All Staff requests its asking conversation
// holds up. Pure unit tests over temporary files; never the production Bridge.
import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createDecisionService, RELATED_FOLLOWUPS_MAX } from '../src/decisions/service.mjs';

const SES = 'ses_0123456789abcdef';
const OTHER_SES = 'ses_fedcba9876543210';
const AGENT = '4F6A1C2E-9B3D-4E5F-8A7B-1C2D3E4F5A6B';
const REQUEST = 'laa-bridge-request-42';

function decision(id, source, extra = {}) {
  return { id, status: 'open', title: `判断 ${id}`, summary: 's', options: [{ label: 'A' }, { label: 'B' }], category: 'owner',
    source: { sessionId: null, paseoAgentId: null, name: null, ...source }, createdAt: '2026-12-06T00:00:00.000Z', deadline: null, requestId: 'req', ...extra };
}

function followup(id, status, link, extra = {}) {
  return { id, status, title: `依頼 ${id}`, instruction: '秘密の指示本文', summary: '要約', linkedSessionId: null, linkedSessionIds: [],
    linkedRequestId: null, target: { projectId: null, requirementId: null, assignTo: null }, updatedAt: '2026-12-06T00:00:00.000Z', ...link, ...extra };
}

function setup({ decisions, followups, sessions = [], followupsRaw = null }) {
  const dir = mkdtempSync(join(tmpdir(), 'laa-dec-related-'));
  const file = join(dir, 'all-staff-followups.json');
  if (followupsRaw !== null) writeFileSync(file, followupsRaw);
  else if (followups) writeFileSync(file, JSON.stringify({ schema: 1, items: followups }));
  const store = {
    file: join(dir, 'decisions.json'),
    all: () => structuredClone(decisions),
    get: (id) => structuredClone(decisions.find((r) => r.id === id)),
  };
  let sessionReads = 0;
  const sessionStore = { all: () => { sessionReads++; return structuredClone(sessions); } };
  const service = createDecisionService({ store, sessionStore, notify: null });
  return { service, dir, sessionReads: () => sessionReads, cleanup: () => rmSync(dir, { recursive: true, force: true }) };
}

const relatedOf = async (service, id) => (await service.list({ local: true })).items.find((i) => i.id === id)?.relatedFollowups;

test('matches a followup linked to the decision source session (linkedSessionId or linkedSessionIds)', async (t) => {
  const ctx = setup({
    decisions: [decision('dec_0000000000000001', { sessionId: SES })],
    followups: [
      followup('fup_000000000001', 'in_progress', { linkedSessionId: SES }),
      followup('fup_000000000002', 'waiting', { linkedSessionIds: [OTHER_SES, SES] }),
      followup('fup_000000000003', 'ready', { linkedSessionId: OTHER_SES }),
    ],
  });
  t.after(ctx.cleanup);
  const related = await relatedOf(ctx.service, 'dec_0000000000000001');
  assert.deepEqual(related, [
    { id: 'fup_000000000001', title: '依頼 fup_000000000001', status: 'in_progress' },
    { id: 'fup_000000000002', title: '依頼 fup_000000000002', status: 'waiting' },
  ]);
  // Status (get) carries the same additive field, and only id/title/status.
  const status = ctx.service.get('dec_0000000000000001');
  assert.deepEqual(status.relatedFollowups, related);
  for (const item of related) assert.deepEqual(Object.keys(item).sort(), ['id', 'status', 'title']);
  assert.equal(JSON.stringify(status).includes('秘密の指示本文'), false);
});

test('matches the Work agent id from the sessions store delegate or source.paseoAgentId, case-insensitively', async (t) => {
  const ctx = setup({
    decisions: [
      decision('dec_0000000000000001', { sessionId: SES }),
      decision('dec_0000000000000002', { sessionId: null, paseoAgentId: AGENT.toLowerCase() }),
    ],
    sessions: [{ id: SES, name: 'S', delegate: { sessionId: AGENT.toLowerCase() } }],
    followups: [followup('fup_00000000000a', 'triggered', { linkedSessionIds: [AGENT] })],
  });
  t.after(ctx.cleanup);
  const expected = [{ id: 'fup_00000000000a', title: '依頼 fup_00000000000a', status: 'triggered' }];
  assert.deepEqual(await relatedOf(ctx.service, 'dec_0000000000000001'), expected, 'via sessions store delegate.sessionId');
  assert.deepEqual(await relatedOf(ctx.service, 'dec_0000000000000002'), expected, 'via source.paseoAgentId');
});

test('matches linkedRequestId or target.requirementId against the session requestId', async (t) => {
  const ctx = setup({
    decisions: [decision('dec_0000000000000001', { sessionId: SES })],
    sessions: [{ id: SES, name: 'S', requestId: REQUEST, delegate: { sessionId: 'laa-bridge-x' } }],
    followups: [
      followup('fup_0000000000b1', 'ready', { linkedRequestId: REQUEST }),
      followup('fup_0000000000b2', 'waiting', { target: { projectId: 'prj_000000000001', requirementId: REQUEST, assignTo: null } }),
      followup('fup_0000000000b3', 'ready', { linkedRequestId: 'another-request' }),
    ],
  });
  t.after(ctx.cleanup);
  assert.deepEqual((await relatedOf(ctx.service, 'dec_0000000000000001')).map((f) => f.id), ['fup_0000000000b1', 'fup_0000000000b2']);
});

test('excludes completed, pending-owner, cancelled and unknown statuses', async (t) => {
  const ctx = setup({
    decisions: [decision('dec_0000000000000001', { sessionId: SES })],
    followups: ['completed_pending_owner', 'completed', 'cancelled', 'archived', 'in_progress']
      .map((status, i) => followup(`fup_00000000000${i}`, status, { linkedSessionId: SES })),
  });
  t.after(ctx.cleanup);
  assert.deepEqual(await relatedOf(ctx.service, 'dec_0000000000000001'), [{ id: 'fup_000000000004', title: '依頼 fup_000000000004', status: 'in_progress' }]);
});

test(`caps at ${RELATED_FOLLOWUPS_MAX}, ordered like the followups list, and cleans titles`, async (t) => {
  const ctx = setup({
    decisions: [decision('dec_0000000000000001', { sessionId: SES })],
    followups: [
      followup('fup_000000000001', 'waiting', { linkedSessionId: SES }),
      followup('fup_000000000002', 'in_progress', { linkedSessionId: SES }, { title: '  改行\nあり\tの   題名  ' }),
      followup('fup_000000000003', 'ready', { linkedSessionId: SES }),
      followup('fup_000000000004', 'triggered', { linkedSessionId: SES }),
      followup('fup_000000000005', 'ready', { linkedSessionId: SES }, { title: '   ' }),
    ],
  });
  t.after(ctx.cleanup);
  const related = await relatedOf(ctx.service, 'dec_0000000000000001');
  assert.equal(related.length, RELATED_FOLLOWUPS_MAX);
  assert.deepEqual(related.map((f) => f.id), ['fup_000000000003', 'fup_000000000002', 'fup_000000000004']);
  assert.equal(related[1].title, '改行 あり の 題名');
});

test('session-kind items carry relatedFollowups too; an unlinked decision gets []', async (t) => {
  const ctx = setup({
    decisions: [decision('dec_0000000000000001', { sessionId: OTHER_SES })],
    sessions: [{ id: SES, name: 'native', phase: 'awaiting_decision', createdAt: '2026-12-06T00:00:00.000Z', delegate: { sessionId: AGENT } }],
    followups: [followup('fup_000000000001', 'in_progress', { linkedSessionId: AGENT.toLowerCase() })],
  });
  t.after(ctx.cleanup);
  const { items } = await ctx.service.list({ local: true });
  assert.deepEqual(items.find((i) => i.kind === 'session').relatedFollowups.map((f) => f.id), ['fup_000000000001']);
  assert.deepEqual(items.find((i) => i.kind === 'board').relatedFollowups, []);
});

test('an unreadable, corrupt or missing followups store yields [] and never fails the decision read', async (t) => {
  for (const [label, opts] of [['corrupt', { followupsRaw: '{not json' }], ['wrong schema', { followupsRaw: '{"schema":99,"items":[]}' }], ['missing', {}]]) {
    const ctx = setup({ decisions: [decision('dec_0000000000000001', { sessionId: SES })], ...opts });
    t.after(ctx.cleanup);
    const { items } = await ctx.service.list({ local: true });
    assert.deepEqual(items[0].relatedFollowups, [], label);
    assert.deepEqual(ctx.service.get('dec_0000000000000001').relatedFollowups, [], label);
  }
  // A store without a backing file (no derivable path) behaves the same.
  const records = [decision('dec_0000000000000001', { sessionId: SES })];
  const service = createDecisionService({ store: { all: () => records, get: () => records[0] }, notify: null });
  assert.deepEqual((await service.list({ local: true })).items[0].relatedFollowups, []);
  assert.deepEqual(service.get('dec_0000000000000001').relatedFollowups, []);
});

test('reads the sessions store once per list call regardless of decision count', async (t) => {
  const ctx = setup({
    decisions: Array.from({ length: 8 }, (_, i) => decision(`dec_000000000000000${i}`, { sessionId: SES })),
    sessions: [{ id: SES, name: 'S', requestId: REQUEST }],
    followups: [followup('fup_000000000001', 'ready', { linkedRequestId: REQUEST })],
  });
  t.after(ctx.cleanup);
  const { items } = await ctx.service.list({ local: true });
  assert.equal(items.length, 8);
  for (const item of items) assert.equal(item.relatedFollowups.length, 1);
  // One read for the related index and one for the native-request loop that list already had.
  assert.equal(ctx.sessionReads(), 2);
});
