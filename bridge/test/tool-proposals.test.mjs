import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createToolProposalStore } from '../src/tool-proposals/store.mjs';
import { createToolProposalService } from '../src/tool-proposals/service.mjs';
import { proposalsCommand } from '../src/cli-proposals.mjs';
import { startBridge } from './helpers.mjs';

function makeService(t, nowFn = () => Date.parse('2026-12-05T03:00:00.000Z')) {
  const dir = mkdtempSync(join(tmpdir(), 'laa-proposals-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const store = createToolProposalStore({ dir, now: nowFn });
  const service = createToolProposalService({ store });
  return { dir, store, service };
}

test('tool-proposals: paid proposal mentioning purchase/contract is accepted, and paid boundary 7-row matrix holds', (t) => {
  const nowMs = Date.parse('2026-12-05T03:00:00.000Z');
  const { service } = makeService(t, () => nowMs);
  const owner = { kind: 'owner', deviceId: 'dev_iphone', deviceName: 'iPhone' };
  const agent = { kind: 'agent', sessionId: 'ses_1', name: 'Monet' };

  // Paid proposal mentioning 購入 & 契約 succeeds (must NOT pass through findingNeedsOwner)
  const paid = service.add({
    requestId: 'req-paid-1',
    title: '動画予約投稿ツールを有料契約で導入',
    targetApp: 'business',
    tool: { name: 'SchedPro', vendor: 'Sched Inc.', url: 'https://example.com/pricing' },
    pricingType: 'paid',
    cost: { amount: 2980, currency: 'JPY', period: 'month', taxIncluded: true, note: null },
    expectedOutcome: '週3本の投稿作業が自動化され、月6時間の作業時間を削減できます。',
    rationale: '購入・契約により予約配信APIが開放され、事業ワークフローの品質が上がります。',
    evidence: '公式料金表を確認済み',
    effort: 'small',
    source: { sessionId: 'ses_1', name: 'Magnolia調査' },
  });
  assert.equal(paid.requiresOwnerPurchaseApproval, true);
  assert.equal(paid.targetAppLabel, 'Magnolia');
  assert.equal(paid.purchase.state, 'approval_required');
  assert.equal('requestId' in paid, false);

  // Row 2: non-free + CLI -> 403 owner_device_required
  assert.throws(() => service.adopt(paid.id, {}, agent), (err) => err.status === 403 && err.code === 'owner_device_required');

  // Row 3: non-free + owner + purchaseApproved absent -> 428 purchase_decision_required
  assert.throws(() => service.adopt(paid.id, {}, owner), (err) => err.status === 428 && err.code === 'purchase_decision_required');

  // Row 5: non-free + owner + mismatched approvedCost -> 409 proposal_cost_mismatch
  assert.throws(
    () => service.adopt(paid.id, { purchaseApproved: true, approvedCost: { amount: 1980, currency: 'JPY', period: 'month' } }, owner),
    (err) => err.status === 409 && err.code === 'proposal_cost_mismatch' && err.details.cost.amount === 2980,
  );

  // Row 4: non-free + owner + exact approvedCost -> adopted + purchase approved
  const adoptedPaid = service.adopt(
    paid.id,
    { purchaseApproved: true, approvedCost: { amount: 2980, currency: 'JPY', period: 'month' } },
    owner,
  ).proposal;
  assert.equal(adoptedPaid.status, 'adopted');
  assert.equal(adoptedPaid.purchase.state, 'approved');
  assert.equal(adoptedPaid.purchase.approvedBy.deviceId, 'dev_iphone');

  // purchase-check: at / under / over / currency mismatch
  assert.equal(service.purchaseCheck(paid.id, { amount: 2980, currency: 'JPY', period: 'month' }).allowed, true);
  assert.equal(service.purchaseCheck(paid.id, { amount: 2500, currency: 'JPY', period: 'month' }).allowed, true);
  assert.equal(service.purchaseCheck(paid.id, { amount: 2981, currency: 'JPY', period: 'month' }).allowed, false);
  assert.equal(service.purchaseCheck(paid.id, { amount: 20, currency: 'USD', period: 'month' }).allowed, false);

  // Row 1: free tool adopted by CLI or owner
  const free = service.add({
    requestId: 'req-free-1',
    title: '無料の指標データ取得ツール',
    targetApp: 'gazania',
    tool: { name: 'FreeFeed', vendor: null, url: 'https://example.org/free' },
    pricingType: 'free',
    cost: null,
    expectedOutcome: '日次検証のデータ取得が安定します。',
    rationale: '無料枠内で利用できます。',
    effort: 'small',
  });
  assert.equal(free.requiresOwnerPurchaseApproval, false);
  assert.equal(free.targetAppLabel, 'Gazania');
  const adoptedFree = service.adopt(free.id, {}, agent).proposal;
  assert.equal(adoptedFree.status, 'adopted');
  assert.equal(adoptedFree.purchase.state, 'not_required');

  // Row 6 & Row 7: freemium without cost -> purchaseApproved: true is 422; purchaseApproved: false succeeds
  const freemium = service.add({
    requestId: 'req-freemium-1',
    title: 'フリーミアム分析ツール',
    targetApp: 'business',
    tool: { name: 'MetricLite', vendor: null, url: null },
    pricingType: 'freemium',
    cost: null,
    expectedOutcome: 'SNS反応率を一覧で確認できます。',
    rationale: 'まずは無料枠で試せます。',
    effort: 'medium',
  });
  assert.throws(
    () => service.adopt(freemium.id, { purchaseApproved: true }, owner),
    (err) => err.status === 422 && err.code === 'cost_required_for_approval',
  );
  const adoptedNoPurchase = service.adopt(freemium.id, { purchaseApproved: false }, owner).proposal;
  assert.equal(adoptedNoPurchase.status, 'adopted');
  assert.equal(adoptedNoPurchase.purchase.state, 'not_approved');
  assert.equal(service.purchaseCheck(freemium.id, { amount: 1000, currency: 'JPY', period: 'month' }).allowed, false);
});

test('tool-proposals: defer auto-reopen, stale sweep, duplicate & recently-dismissed guards', (t) => {
  let clock = Date.parse('2026-12-05T03:00:00.000Z');
  const { service } = makeService(t, () => clock);
  const owner = { kind: 'owner', deviceId: 'dev_1', deviceName: 'iPhone' };

  const p1 = service.add({
    requestId: 'r1',
    title: '重複テストツール',
    targetApp: 'business',
    tool: { name: 'AlphaTool', vendor: null, url: null },
    pricingType: 'free',
    cost: null,
    expectedOutcome: '作業時間を短縮します。',
    rationale: '検証済みです。',
  });

  // Duplicate rejected (NFKC case-insensitive)
  assert.throws(() => service.add({
    requestId: 'r2',
    title: '別依頼だが重複ツール',
    targetApp: 'business',
    tool: { name: 'ａｌｐｈａｔｏｏｌ', vendor: null, url: null },
    pricingType: 'free',
    cost: null,
    expectedOutcome: '重複テスト。',
    rationale: '重複テスト。',
  }), (err) => err.code === 'proposal_duplicate');

  // Defer and auto-reopen on deferUntil
  const deferred = service.defer(p1.id, { until: '2026-12-20', note: '来週確認' }, owner).proposal;
  assert.equal(deferred.status, 'deferred');
  clock = Date.parse('2026-12-20T01:00:00.000Z');
  assert.equal(service.get(p1.id).proposal.status, 'open');

  // Dismiss blocks re-proposing for 90 days
  service.dismiss(p1.id, { reason: '今は不要' }, owner);
  assert.throws(() => service.add({
    requestId: 'r3',
    title: '見送り直後の再提案',
    targetApp: 'business',
    tool: { name: 'AlphaTool', vendor: null, url: null },
    pricingType: 'free',
    cost: null,
    expectedOutcome: '再提案。',
    rationale: '再提案。',
  }), (err) => err.code === 'proposal_recently_dismissed');

  // Stale sweep after 45 days
  const p2 = service.add({
    requestId: 'r4',
    title: '放置される提案',
    targetApp: 'hortensia',
    tool: { name: 'BetaTool', vendor: null, url: null },
    pricingType: 'free',
    cost: null,
    expectedOutcome: '通知整理。',
    rationale: '根拠あり。',
  });
  clock += 46 * 86_400_000;
  service.sweep();
  assert.equal(service.get(p2.id).proposal.status, 'dismissed');
});

test('tool-proposals: HTTP routes + CLI work end-to-end with zero notifications', async (t) => {
  const bridge = await startBridge();
  t.after(() => bridge.close());

  const token = await bridge.token();

  let out = '';
  const rc = await proposalsCommand(
    ['add'],
    {
      title: 'テスト提案の登録',
      app: 'business',
      tool: 'FlowHelper',
      pricing: 'paid',
      amount: '1500',
      currency: 'JPY',
      period: 'month',
      'tax-included': 'yes',
      outcome: '月5時間の編集作業を短縮します。',
      rationale: '既存の動画制作と相性が良いため。',
      'request-id': 'cli-http-1',
      json: true,
    },
    { dir: bridge.stateDir, write: (s) => { out += s; }, writeErr: () => {} },
  );
  assert.equal(rc, 0);
  const createdId = JSON.parse(out).data.proposal.id;

  const listRes = await bridge.request('/v1/tool-proposals', { token });
  assert.equal(listRes.status, 200);
  assert.equal(listRes.body.data.items.length, 1);
  assert.equal(listRes.body.data.counts.open, 1);

  const adoptRes = await bridge.request(`/v1/tool-proposals/${createdId}/adopt`, {
    method: 'POST',
    token,
    key: 'adopt-1',
    body: { purchaseApproved: true, approvedCost: { amount: 1500, currency: 'JPY', period: 'month' } },
  });
  assert.equal(adoptRes.status, 200);
  assert.equal(adoptRes.body.data.proposal.purchase.state, 'approved');
});
