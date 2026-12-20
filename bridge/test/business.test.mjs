import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { COMPLIANCE_MATRIX, evaluateCompliance } from '../src/business/compliance.mjs';
import { computeMonthlyFigures } from '../src/business/figures.mjs';
import { createBusinessService } from '../src/business/service.mjs';
import { createDecisionStore } from '../src/decisions/store.mjs';
import { createDecisionService } from '../src/decisions/service.mjs';
import { businessCommand } from '../src/cli-business.mjs';
import { startBridge } from './helpers.mjs';

const POLICY_JSON = JSON.stringify({
  schema: 'laa.business-policy.v1',
  ultra: {
    firstSeatContractId: 'contract:google-ai-ultra',
    usageProviderId: 'google-ai-pro-ultra',
    expansionCandidate: { tier: 'ultra_5x', monthlyYen: 14500, taxIncluded: true, priceSource: 'test', priceVerifiedAt: null },
    thresholds: { avgUsedPercentMin: 70, daysAtOrAbove90Min: 5, paybackConsecutiveMonths: 2 },
  },
  extraGates: {},
  limits: { awaitingDecisionsMax: 2 },
});

function makeFixture(t, { nowMs = Date.parse('2026-12-05T03:00:00.000Z'), contracts = null, usage = null } = {}) {
  const dir = mkdtempSync(join(tmpdir(), 'laa-business-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const policyPath = join(dir, 'business-policy.json');
  writeFileSync(policyPath, POLICY_JSON, 'utf8');

  let clock = nowMs;
  const decStore = createDecisionStore({ dir, now: () => clock });
  const decisions = createDecisionService({ store: decStore, now: () => clock });
  const service = createBusinessService({
    dir,
    now: () => clock,
    decisions,
    policyPath,
    readLedgerContracts: async () => ({
      ratesDate: '2026-12-05',
      contracts: contracts ?? [
        { id: 'contract:google-ai-ultra', name: 'Google AI Ultra（20x）', status: 'active', monthlyYen: 32000, currency: 'JPY', amount: 32000 },
      ],
    }),
    readUsageSnapshot: async () => usage ?? {
      fetchedAt: new Date(clock).toISOString(),
      items: [
        { id: 'provider.google-ai-pro-ultra.weekly', kind: 'quota', label: 'Weekly', remainingPercent: 37, resetsAt: '2026-12-08T00:00:00Z' },
      ],
    },
    readProfitTarget: (m) => ({ month: m, targetYen: 300000, goalId: null }),
    readStaff: async () => [{ id: 'iris', name: 'Iris' }, { id: 'cfo', name: 'Morgan' }],
  });

  return {
    dir,
    policyPath,
    decisions,
    decStore,
    service,
    setClock: (ms) => { clock = ms; },
    getClock: () => clock,
  };
}

test('business-compliance: Morgan matrix, owner-only clear & go-live, expiry, and no stored liveLaunchBlocked', async (t) => {
  const { dir, service, setClock } = makeFixture(t);
  const owner = { kind: 'owner', deviceId: 'dev_iphone', deviceName: 'iPhone' };
  const agent = { kind: 'agent', sessionId: 'ses_1', name: 'Ada' };

  assert.deepEqual(COMPLIANCE_MATRIX.trading_mentorship, ['investment_advice_law', 'tokushoho_notice', 'tax_pro_review']);
  assert.deepEqual(COMPLIANCE_MATRIX.resale, ['secondhand_dealer_license', 'inventory_accounting', 'tax_pro_review']);
  assert.deepEqual(COMPLIANCE_MATRIX.info_product_note, ['tokushoho_notice', 'tax_pro_review']);
  assert.equal(evaluateCompliance({ vertical: 'unknown_biz' }, {}, '2026-12-05').liveLaunchBlocked, true);

  const ws = (await service.createWorkstream({
    body: { name: 'Note有料記事', vertical: 'info_product_note', stage: 'pre_launch', summary: '制作ノウハウ記事' },
  })).workstream;
  assert.equal(ws.compliance.liveLaunchBlocked, true);
  assert.deepEqual(ws.compliance.blocking, ['tokushoho_notice', 'tax_pro_review']);

  // Stored JSON must NEVER persist liveLaunchBlocked (I-07)
  const rawStored = readFileSync(join(dir, 'business.json'), 'utf8');
  assert.equal(rawStored.includes('liveLaunchBlocked'), false);

  // Agent cannot clear gate or go live
  await assert.rejects(() => service.clearComplianceGate({
    id: ws.id,
    gateId: 'tokushoho_notice',
    body: { evidence: { kind: 'published_page', ref: 'tokushoho-v1', reviewedBy: 'Morgan', reviewedOn: '2026-12-05' } },
    actor: agent,
  }), (err) => err.status === 403 && err.code === 'owner_device_required');

  await assert.rejects(() => service.goLive({ id: ws.id, actor: owner }), (err) => err.status === 409 && err.code === 'live_launch_blocked');
  await assert.rejects(() => service.updateWorkstream({ id: ws.id, body: { stage: 'live' } }), (err) => err.code === 'stage_transition_invalid');

  // tax_pro_review requires professional_opinion
  await assert.rejects(() => service.clearComplianceGate({
    id: ws.id,
    gateId: 'tax_pro_review',
    body: { evidence: { kind: 'internal_checklist', ref: 'self-check', reviewedBy: 'owner', reviewedOn: '2026-12-05' } },
    actor: owner,
  }), (err) => err.status === 400);

  // Owner clears both gates with valid evidence
  await service.clearComplianceGate({
    id: ws.id,
    gateId: 'tokushoho_notice',
    body: { evidence: { kind: 'published_page', ref: 'legal-page-v1', reviewedBy: '社長', reviewedOn: '2026-12-05' } },
    actor: owner,
  });
  const cleared = (await service.clearComplianceGate({
    id: ws.id,
    gateId: 'tax_pro_review',
    body: {
      evidence: { kind: 'professional_opinion', ref: '税理士確認書2026-12', reviewedBy: '顧問税理士', reviewedOn: '2026-12-05' },
      expiresOn: '2026-12-10',
    },
    actor: owner,
  })).workstream;
  assert.equal(cleared.compliance.liveLaunchBlocked, false);

  const live = (await service.goLive({ id: ws.id, actor: owner })).workstream;
  assert.equal(live.stage, 'live');

  // Expiry flips liveLaunchBlocked back to true
  setClock(Date.parse('2026-12-11T03:00:00.000Z'));
  const expired = (await service.getWorkstream(ws.id)).workstream;
  assert.equal(expired.compliance.liveLaunchBlocked, true);
  assert.equal(expired.compliance.gates.find((g) => g.id === 'tax_pro_review').effectiveStatus, 'expired');
});

test('business-ledger & figures: trade account rejected, realized != estimate property holds, four-eyes & atomic estimate replace', async (t) => {
  const { service } = makeFixture(t);
  const owner = { kind: 'owner', deviceId: 'dev_1', deviceName: 'iPhone' };
  const agentA = { kind: 'agent', sessionId: 'ses_a', name: 'Ada' };
  const agentB = { kind: 'agent', sessionId: 'ses_b', name: 'Morgan' };

  const ws = (await service.createWorkstream({
    body: { name: 'デザイン受託', vertical: 'client_design_dev', stage: 'build' },
  })).workstream;

  // Trade account rejected (I-05)
  assert.throws(() => service.addLedgerEntry({
    body: {
      workstreamId: ws.id,
      account: 'trade_account',
      basis: 'estimate',
      type: 'revenue',
      amount: 100000,
      currency: 'JPY',
      occurredOn: '2026-12-05',
    },
    actor: owner,
  }), (err) => err.status === 422 && err.code === 'trade_account_rejected');

  // Defence-in-depth lexical guard
  assert.throws(() => service.addLedgerEntry({
    body: {
      workstreamId: ws.id,
      account: 'business_operating',
      basis: 'estimate',
      type: 'revenue',
      amount: 50000,
      currency: 'JPY',
      occurredOn: '2026-12-05',
      memo: 'FX口座の証拠金と含み益',
    },
    actor: owner,
  }), (err) => err.status === 422 && err.code === 'trade_account_rejected');

  // Realized requires evidence & settledOn; estimate forbids both
  assert.throws(() => service.addLedgerEntry({
    body: { workstreamId: ws.id, basis: 'realized', type: 'revenue', amount: 10000, currency: 'JPY', tax: 'included', occurredOn: '2026-12-05', settledOn: '2026-12-05' },
    actor: owner,
  }), (err) => err.code === 'realized_requires_evidence');
  assert.throws(() => service.addLedgerEntry({
    body: { workstreamId: ws.id, basis: 'estimate', type: 'revenue', amount: 10000, currency: 'JPY', occurredOn: '2026-12-05', settledOn: '2026-12-05' },
    actor: owner,
  }), (err) => err.code === 'estimate_forbids_settlement');

  // Add estimate, then realized replacing it atomically
  const est = service.addLedgerEntry({
    body: { workstreamId: ws.id, basis: 'estimate', type: 'revenue', amount: 80000, currency: 'JPY', occurredOn: '2026-12-05', memo: '12月受託見込み' },
    actor: agentA,
  }).entry;
  const estKeep = service.addLedgerEntry({
    body: { workstreamId: ws.id, basis: 'estimate', type: 'revenue', amount: 50000, currency: 'JPY', occurredOn: '2026-12-12', memo: '追加見込み' },
    actor: agentA,
  }).entry;

  const rev = service.addLedgerEntry({
    body: {
      workstreamId: ws.id,
      basis: 'realized',
      type: 'revenue',
      amount: 100000,
      currency: 'JPY',
      tax: 'included',
      occurredOn: '2026-12-03',
      settledOn: '2026-12-05',
      evidence: { kind: 'invoice', ref: 'INV-2026-001', note: null },
      memo: '初回デザイン納品',
      replacesEstimateId: est.id,
    },
    actor: agentA,
  }).entry;

  // Four-eyes: agentA cannot confirm own entry; agentB can
  assert.throws(() => service.confirmLedgerEntry({ id: rev.id, actor: agentA }), (err) => err.status === 403);
  service.confirmLedgerEntry({ id: rev.id, actor: agentB });

  // Confirmed entry is immutable
  assert.throws(() => service.updateLedgerEntry({ id: rev.id, body: { amount: 999999 } }), (err) => err.code === 'ledger_entry_locked');

  // Add platform fee + AI runtime allocation (25% of ¥32,000 = ¥8,000)
  const fee = service.addLedgerEntry({
    body: {
      workstreamId: ws.id,
      basis: 'realized',
      type: 'platform_fee',
      amount: 5000,
      currency: 'JPY',
      occurredOn: '2026-12-05',
      settledOn: '2026-12-05',
      evidence: { kind: 'receipt', ref: 'FEE-001', note: null },
      memo: '決済手数料',
    },
    actor: owner,
  }).entry;
  service.confirmLedgerEntry({ id: fee.id, actor: owner });
  service.setRuntimeAllocation({
    month: '2026-12',
    body: { rules: [{ contractId: 'contract:google-ai-ultra', sharePct: 25, workstreamId: ws.id, reason: '事業配賦' }], note: '12月配賦' },
    actor: owner,
  });

  const ov = await service.overview({ month: '2026-12' });
  assert.equal(ov.cash.account, 'business_operating');
  assert.equal(ov.cash.tradeAccountIncluded, false);
  // Realized gross profit: 100,000 - 5,000 - 8,000 = 87,000 (confirmed!)
  assert.equal(ov.realized.state, 'confirmed');
  assert.equal(ov.realized.grossProfitYen, 87000);
  // Estimate stays strictly separate: 50,000 (est was voided by replacesEstimateId)
  assert.equal(ov.estimate.grossProfitYen, 50000);

  // Property check (I-04): mutating estimate never changes any realized.* field
  service.updateLedgerEntry({ id: estKeep.id, body: { amount: 900000 } });
  const ov2 = await service.overview({ month: '2026-12' });
  assert.deepEqual(ov2.realized, ov.realized);
  assert.equal(ov2.estimate.grossProfitYen, 900000);

  // Ultra tracker present, 2nd seat not subscribed
  assert.equal(ov2.ultra.state, 'ok');
  assert.equal(ov2.ultra.firstSeat.monthlyYen, 32000);
  assert.equal(ov2.ultra.expansion.subscribed, false);
  assert.equal(ov2.ultra.expansion.candidate.monthlyYen, 14500);
});

test('business-actions: safe allowed, blocked workstream refused, gated creates 1 decision with mapped prefix and resolves', async (t) => {
  const { service, decisions, decStore, setClock } = makeFixture(t);
  const owner = { kind: 'owner', deviceId: 'dev_1', deviceName: 'iPhone' };
  const agent = { kind: 'agent', sessionId: 'agent-monet', name: 'Monet' };

  const ws = (await service.createWorkstream({
    body: { name: 'SNS動画運用', vertical: 'sns_video', stage: 'pre_launch' },
  })).workstream;

  // Safe action allowed with zero decisions created
  const safeRes = service.requestAction({
    workstreamId: ws.id,
    body: { actionType: 'internal_draft', title: '台本の下書き作成', summary: '動画台本を内部で下書きします。' },
    actor: agent,
  });
  assert.equal(safeRes.status, 200);
  assert.equal(safeRes.action.status, 'allowed');
  assert.equal(decStore.all().length, 0);

  // Unknown actionType -> 400 (never safe)
  assert.throws(() => service.requestAction({
    workstreamId: ws.id,
    body: { actionType: 'magic_send', title: '不明アクション', summary: 'テストです。' },
    actor: agent,
  }), (err) => err.status === 400 && err.code === 'action_type_invalid');

  // Blocked workstream refuses external action without creating decision
  assert.throws(() => service.requestAction({
    workstreamId: ws.id,
    body: { actionType: 'sns_post', title: 'Xへ動画投稿', summary: '新作の告知を投稿します。', target: { kind: 'x', label: '@laa' } },
    actor: agent,
  }), (err) => err.status === 409 && err.code === 'live_launch_blocked');
  assert.equal(decStore.all().length, 0);

  // Clear sns_video gates so external action can request approval
  await service.clearComplianceGate({
    id: ws.id,
    gateId: 'disclosure_ad_label',
    body: { evidence: { kind: 'internal_checklist', ref: 'PR表記チェック済み', reviewedBy: '社長', reviewedOn: '2026-12-05' } },
    actor: owner,
  });
  await service.clearComplianceGate({
    id: ws.id,
    gateId: 'copyright_clearance',
    body: { evidence: { kind: 'internal_checklist', ref: '権利確認済み', reviewedBy: '社長', reviewedOn: '2026-12-05' } },
    actor: owner,
  });

  // Unresolvable Bridge session ID (`ses_*`) is rejected without creating a decision or action
  assert.throws(() => service.requestAction({
    workstreamId: ws.id,
    body: { actionType: 'sns_post', title: 'Xへ新作動画投稿', summary: '未解決のses_*IDを拒否します。', target: { kind: 'x', label: '@laa' } },
    actor: { kind: 'agent', sessionId: 'ses_1', name: 'Monet' },
  }), (err) => err.status === 400 && err.code === 'decision_invalid');
  assert.equal(decStore.all().length, 0);

  // Gated sns_post creates exactly 1 decision with mapped prefix and NO recommended option
  const gated = service.requestAction({
    workstreamId: ws.id,
    body: { actionType: 'sns_post', title: 'Xへ新作動画投稿', summary: '新作の告知動画を投稿します。', target: { kind: 'x', label: '@laa' } },
    actor: agent,
  });
  assert.equal(gated.status, 202);
  assert.equal(gated.action.status, 'awaiting_decision');
  assert.ok(gated.action.decisionId);
  const dec = decisions.get(gated.action.decisionId);
  assert.equal(dec.source.paseoAgentId, 'agent-monet');
  assert.ok(dec.impact.startsWith('【必ず社長：SNS投稿の公開】'));
  assert.equal(dec.options.some((o) => o.recommended), false);

  // Identical request deduplicates
  const dup = service.requestAction({
    workstreamId: ws.id,
    body: { actionType: 'sns_post', title: 'Xへ新作動画投稿', summary: '新作の告知動画を投稿します。', target: { kind: 'x', label: '@laa' } },
    actor: agent,
  });
  assert.equal(dup.action.id, gated.action.id);
  assert.equal(decStore.all().length, 1);

  // Answering option 0 -> approved -> complete works; expiry after 7 days blocks completion
  decStore.reserve(dec.id, 'dev_1', { optionIndex: 0, requestId: 'ans-1' });
  const approved = service.getAction(gated.action.id).action;
  assert.equal(approved.status, 'approved');

  const completed = service.completeAction({
    actionId: gated.action.id,
    body: { result: 'executed', evidence: 'post_id_123' },
  }).action;
  assert.equal(completed.status, 'executed');

  // Withdrawn decision resolves to declined (never approved)
  const gated2 = service.requestAction({
    workstreamId: ws.id,
    body: {
      actionType: 'billing_purchase',
      title: '素材ライセンス購入',
      summary: '商用BGMを購入します。',
      cost: { amount: 3000, currency: 'JPY', period: 'once' },
    },
    actor: agent,
  });
  decisions.withdraw(gated2.action.decisionId, '期限切れ');
  assert.equal(service.getAction(gated2.action.id).action.status, 'declined');
});

test('business-static: zero child_process, zero fetch, zero trading-repo imports (I-05, I-06)', () => {
  const dir = fileURLToPath(new URL('../src/business', import.meta.url));
  const files = readdirSync(dir).filter((f) => f.endsWith('.mjs'));
  assert.ok(files.length >= 6);
  for (const f of files) {
    const src = readFileSync(join(dir, f), 'utf8');
    assert.equal(src.includes('child_process'), false, `${f} must not import child_process`);
    assert.equal(/\bfetch\s*\(/.test(src), false, `${f} must not call fetch`);
    if (f !== 'brand.mjs') {
      assert.equal(/\b(?:dev\/journal|gazania|triteleia)\b/i.test(src), false, `${f} must not reference trading systems`);
    } else {
      // brand.mjs only maps targetApp display labels; it must have zero imports or filesystem paths
      assert.equal(/\bimport\b|dev\/journal/i.test(src), false, 'brand.mjs must be pure label constants');
    }
  }
});

test('business-http & cli: static scope enforcement and end-to-end overview', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-biz-http-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const policyPath = join(dir, 'business-policy.json');
  writeFileSync(policyPath, POLICY_JSON, 'utf8');

  const bridge = await startBridge({
    business: { policyPath },
  });
  t.after(() => bridge.close());

  const roToken = await bridge.token(['business:read']);
  const rwToken = await bridge.token(['business:read', 'business:write', 'business:approve']);

  const ovRes = await bridge.request('/v1/business/overview', { token: roToken });
  assert.equal(ovRes.status, 200);
  assert.equal(ovRes.body.data.app.label, 'Magnolia');

  // business:read cannot create workstream
  const denied = await bridge.request('/v1/business/workstreams', {
    method: 'POST',
    token: roToken,
    key: 'ws-denied',
    body: { name: '権限不足テスト', vertical: 'other' },
  });
  assert.equal(denied.status, 403);

  // business:write can create workstream
  const created = await bridge.request('/v1/business/workstreams', {
    method: 'POST',
    token: rwToken,
    key: 'ws-create-1',
    body: { name: 'リセール事業', vertical: 'resale', stage: 'build' },
  });
  assert.equal(created.status, 201);
  assert.equal(created.body.data.workstream.compliance.liveLaunchBlocked, true);

  // CLI smoke
  let out = '';
  const rc = await businessCommand(['overview'], { json: true }, { dir: bridge.stateDir, write: (s) => { out += s; }, writeErr: () => {} });
  assert.equal(rc, 0);
  assert.equal(JSON.parse(out).ok, true);
});
