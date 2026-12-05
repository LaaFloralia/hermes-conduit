// Morgan's legal & tax compliance guardrail matrix (SPEC §3.3.3).
// `liveLaunchBlocked` is always computed dynamically and never persisted (I-07).

import { badRequest, BridgeError } from '../errors.mjs';
import { isValidIsoDate } from '../owner-goals.mjs';

export const VERTICALS = Object.freeze([
  'trading_mentorship',
  'resale',
  'info_product_note',
  'sns_video',
  'client_design_dev',
  'other',
]);

export const VALID_VERTICALS = new Set(VERTICALS);

export const COMPLIANCE_MATRIX = Object.freeze({
  trading_mentorship: Object.freeze(['investment_advice_law', 'tokushoho_notice', 'tax_pro_review']),
  resale: Object.freeze(['secondhand_dealer_license', 'inventory_accounting', 'tax_pro_review']),
  info_product_note: Object.freeze(['tokushoho_notice', 'tax_pro_review']),
  sns_video: Object.freeze(['disclosure_ad_label', 'copyright_clearance']),
  client_design_dev: Object.freeze(['contract_terms', 'invoice_tax']),
  other: Object.freeze(['vertical_classification_review', 'tax_pro_review']),
});

export const GATE_LABELS = Object.freeze({
  investment_advice_law: '投資助言規制（金融商品取引法）の該当性確認',
  tokushoho_notice: '特定商取引法に基づく表記',
  tax_pro_review: '税理士等の専門家レビュー',
  secondhand_dealer_license: '古物商許可',
  inventory_accounting: '在庫・棚卸の会計処理',
  disclosure_ad_label: '広告・PR表記',
  copyright_clearance: '著作権・素材の権利確認',
  contract_terms: '契約条件（業務委託契約）',
  invoice_tax: '請求書・消費税（インボイス）対応',
  vertical_classification_review: '事業区分と必要な許認可の確認',
});

export const EVIDENCE_KINDS = new Set([
  'professional_opinion',
  'license',
  'published_page',
  'contract',
  'internal_checklist',
  'other',
]);

const PROFESSIONAL_ONLY_GATES = new Set([
  'tax_pro_review',
  'investment_advice_law',
  'vertical_classification_review',
]);

const LICENSE_ONLY_GATES = new Set(['secondhand_dealer_license']);

export function requiredGatesFor(vertical, extraGates = {}) {
  const base = COMPLIANCE_MATRIX[vertical];
  if (!base) return [];
  const extra = Array.isArray(extraGates?.[vertical]) ? extraGates[vertical] : [];
  return [...new Set([...base, ...extra])];
}

export function effectiveGateStatus(record, todayIso) {
  if (!record || !record.status) return 'not_started';
  if (record.status === 'cleared' && typeof record.expiresOn === 'string' && record.expiresOn < todayIso) {
    return 'expired';
  }
  return record.status;
}

export function evaluateCompliance(workstream, extraGates, todayIso) {
  if (!workstream || !Object.hasOwn(COMPLIANCE_MATRIX, workstream.vertical)) {
    return {
      liveLaunchBlocked: true,
      cleared: 0,
      required: 1,
      blocking: ['unknown_vertical'],
      gates: [],
    };
  }

  const reqIds = requiredGatesFor(workstream.vertical, extraGates);
  const stored = workstream.gates && typeof workstream.gates === 'object' ? workstream.gates : {};
  const gates = reqIds.map((id) => {
    const rec = stored[id] ?? null;
    const eff = effectiveGateStatus(rec, todayIso);
    return {
      id,
      label: GATE_LABELS[id] ?? id,
      status: rec?.status ?? 'not_started',
      effectiveStatus: eff,
      evidence: rec?.evidence ?? null,
      expiresOn: rec?.expiresOn ?? null,
      updatedAt: rec?.updatedAt ?? null,
    };
  });

  const blocking = gates.filter((g) => g.effectiveStatus !== 'cleared').map((g) => g.id);
  const cleared = gates.length - blocking.length;
  return {
    liveLaunchBlocked: blocking.length > 0,
    cleared,
    required: gates.length,
    blocking,
    gates,
  };
}

export function validateGateEvidence(gateId, evidence, todayIso, { requireComplete = false } = {}) {
  if (evidence === undefined || evidence === null) {
    if (requireComplete) throw badRequest('business_invalid', 'ゲート完了には証跡（evidence）が必要です。');
    return null;
  }
  if (typeof evidence !== 'object' || Array.isArray(evidence)) {
    throw badRequest('business_invalid', 'evidenceはオブジェクトで指定してください。');
  }
  const kind = String(evidence.kind ?? '');
  if (!EVIDENCE_KINDS.has(kind)) {
    throw badRequest('business_invalid', 'evidence.kindが不正です。');
  }
  if (requireComplete) {
    if (PROFESSIONAL_ONLY_GATES.has(gateId) && kind !== 'professional_opinion') {
      throw badRequest('business_invalid', `${GATE_LABELS[gateId] ?? gateId}の完了にはprofessional_opinion証跡が必要です。`);
    }
    if (LICENSE_ONLY_GATES.has(gateId) && kind !== 'license') {
      throw badRequest('business_invalid', `${GATE_LABELS[gateId] ?? gateId}の完了にはlicense証跡が必要です。`);
    }
  }
  const ref = typeof evidence.ref === 'string' ? evidence.ref.trim() : '';
  const reviewedBy = typeof evidence.reviewedBy === 'string' ? evidence.reviewedBy.trim() : '';
  const reviewedOn = typeof evidence.reviewedOn === 'string' ? evidence.reviewedOn.trim() : '';
  const note = evidence.note === undefined || evidence.note === null || String(evidence.note).trim() === ''
    ? null
    : String(evidence.note).trim();

  if (requireComplete) {
    if (!ref || [...ref].length > 160) throw badRequest('business_invalid', 'evidence.refは1〜160文字で入力してください。');
    if (!reviewedBy || [...reviewedBy].length > 80) throw badRequest('business_invalid', 'evidence.reviewedByは1〜80文字で入力してください。');
    if (!isValidIsoDate(reviewedOn) || reviewedOn > todayIso) {
      throw badRequest('business_invalid', 'evidence.reviewedOnは本日以前のYYYY-MM-DD形式で入力してください。');
    }
  } else {
    if (ref && [...ref].length > 160) throw badRequest('business_invalid', 'evidence.refは160文字以内で入力してください。');
    if (reviewedBy && [...reviewedBy].length > 80) throw badRequest('business_invalid', 'evidence.reviewedByは80文字以内で入力してください。');
    if (reviewedOn && (!isValidIsoDate(reviewedOn) || reviewedOn > todayIso)) {
      throw badRequest('business_invalid', 'evidence.reviewedOnは本日以前のYYYY-MM-DD形式で入力してください。');
    }
  }
  if (note && [...note].length > 300) {
    throw badRequest('business_invalid', 'evidence.noteは300文字以内で入力してください。');
  }

  return {
    kind,
    ref: ref || null,
    reviewedBy: reviewedBy || null,
    reviewedOn: reviewedOn || null,
    note,
  };
}

export function assertGateRequired(workstream, gateId, extraGates) {
  const required = requiredGatesFor(workstream.vertical, extraGates);
  if (!required.includes(gateId)) {
    throw new BridgeError(404, 'gate_not_required', `この事業区分ではゲート「${gateId}」は対象外です。`);
  }
}
