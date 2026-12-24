// Multi-stage verification guard for the requirement flow.
// Stage 1: existing laa-verify gate (or explicit automated check evidence).
// Stage 2: original-question match against observed results (never session summary alone).
// Stage 3: independent verifier model family from the implementing profile
//          (selecting between verifier.route and verifier.fallbackRoute; if neither
//          differs, requiring a deterministic command check stated in the note).

import { evaluateSurfaceTruth, extractRequiredSurfaces } from './surface-truth.mjs';

const clip = (value, max) => {
  const chars = [...String(value ?? '')];
  return chars.length > max ? `${chars.slice(0, max - 1).join('')}…` : chars.join('');
};

const DETERMINISTIC_NOTE_RE = /同系統|別系統不可|決定論|コマンド(?:確認|検証|チェック)|deterministic|same[- ]family/i;
const NON_BINDING_GATE_STATES = new Set(['advisory', 'check_unrunnable', 'sibling_scope']);

// Classifies an LAA profile name into its underlying model family.
// Antigravity 3p Claude routes (agy-opus-*, agy-sonnet-*) share the anthropic
// family with direct Claude routes (opus-*, sonnet-*, mythos-*).
export function modelFamily(profile) {
  if (typeof profile !== 'string') return null;
  const p = profile.trim().toLowerCase();
  if (!p) return null;
  if (/^(?:agy-)?(?:opus|sonnet|mythos|haiku|claude)(?:[-_.]|$)|^pi-claude(?:[-_.]|$)/.test(p)) return 'anthropic';
  if (/^(?:agy-)?(?:neon|helium|hydrogen|gemini)(?:[-_.]|$)|^pi-(?:api-)?(?:neon|helium|hydrogen|gemini)(?:[-_.]|$)/.test(p)) return 'google';
  if (/^(?:pi-)?(?:gpt|codex|astra|sol|luna|terra|openai)(?:[-_.]|$)/.test(p)) return 'openai';
  if (/^(?:deepseek|dsh)(?:[-_.]|$)|^pi-(?:opencode-go|opengateway|deepinfra|fireworks)(?:[-_.]|$)/.test(p)) return 'deepseek';
  if (/^(?:swe|devin)(?:[-_.]|$)/.test(p)) return 'devin';
  if (/^lab(?:[-_.]|$)/.test(p)) return 'lab';
  return null;
}

// Chooses between verifier.route and verifier.fallbackRoute so the verifier
// runs on a different model family from the package's implementing profile.
// When neither route differs, signals that a deterministic command check is required.
export function selectVerifierRoute({ implementingProfile = null, verifierConfig = {} } = {}) {
  const implProfile = typeof implementingProfile === 'string' && implementingProfile.trim() ? implementingProfile.trim() : null;
  const implFamily = modelFamily(implProfile);
  const candidates = [verifierConfig?.route, verifierConfig?.fallbackRoute]
    .filter((value) => typeof value === 'string' && value.trim())
    .map((value) => value.trim());

  if (implFamily !== null) {
    for (const candidate of candidates) {
      const fam = modelFamily(candidate);
      if (fam !== null && fam !== implFamily) {
        return {
          route: candidate,
          verifierFamily: fam,
          implementingProfile: implProfile,
          implementingFamily: implFamily,
          independent: true,
          requiresDeterministicCheck: false,
          reason: 'independent_family',
        };
      }
    }
  }

  const fallback = candidates[0] ?? null;
  return {
    route: fallback,
    verifierFamily: modelFamily(fallback),
    implementingProfile: implProfile,
    implementingFamily: implFamily,
    independent: false,
    requiresDeterministicCheck: true,
    reason: implFamily === null ? 'implementing_family_unknown' : 'same_family_requires_deterministic_check',
  };
}

export function extractOriginalItems({ flow = null, requirement = null, event = null, followups = null, session = null } = {}) {
  const items = [];
  const push = (text) => {
    const clean = typeof text === 'string' ? text.replace(/\s+/gu, ' ').trim() : '';
    if (clean && !items.includes(clean)) items.push(clip(clean, 300));
  };
  const allFollowups = [
    ...(Array.isArray(followups) ? followups : []),
    ...(Array.isArray(event?.packet?.linkedFollowups) ? event.packet.linkedFollowups : []),
  ];
  for (const fup of allFollowups) {
    if (!fup || typeof fup !== 'object') continue;
    for (const oi of fup.ownerItems ?? []) push(oi?.text);
    if (!fup.ownerItems?.length) {
      push(fup.instruction);
      push(fup.title);
    }
  }
  if (typeof flow?.request?.ownerText === 'string' && flow.request.ownerText.trim()) {
    for (const line of flow.request.ownerText.split(/\r?\n/)) {
      const stripped = line.replace(/^\s*(?:[-*・]|\d+[.)．])\s*/u, '').trim();
      if (stripped) push(stripped);
    }
  }
  for (const acc of requirement?.acceptance ?? []) {
    push(acc?.text);
  }
  if (!items.length) {
    push(flow?.request?.title ?? requirement?.title ?? session?.name ?? event?.packet?.session?.name ?? '');
  }
  return items.slice(0, 12);
}

function evaluateStage1({ verdict, event }) {
  const gate = event?.packet?.verification ?? null;
  if (gate && !NON_BINDING_GATE_STATES.has(gate.state)) {
    const hasFailures = gate.verdict === 'rework'
      || (Array.isArray(gate.failed) && gate.failed.length > 0)
      || (Array.isArray(gate.errors) && gate.errors.length > 0);
    if (hasFailures) {
      return { ok: false, source: 'laa-verify', reason: 'laa_verify_failed', contentHash: gate.contentHash ?? null };
    }
    if (gate.verdict === 'passed' || gate.state === 'stage1_passed' || gate.state === 'needs_human') {
      return { ok: true, source: 'laa-verify', reason: 'laa_verify_passed', contentHash: gate.contentHash ?? null };
    }
  }
  const s1 = verdict?.stages?.stage1 ?? null;
  if (!s1 || s1.status !== 'passed') {
    return { ok: false, source: 'verdict', reason: 'stage1_not_passed' };
  }
  const evidence = typeof s1.evidence === 'string' ? s1.evidence.trim() : '';
  const command = typeof s1.command === 'string' ? s1.command.trim() : '';
  if (!evidence && !command) {
    return { ok: false, source: 'verdict', reason: 'stage1_evidence_missing' };
  }
  return { ok: true, source: 'verdict', reason: 'stage1_recorded', evidence: clip(evidence || command, 200) };
}

function checkObservedItems(verdict) {
  const s2 = verdict?.stages?.stage2 ?? null;
  if (!s2 || s2.status !== 'passed') {
    return { ok: false, reason: 'stage2_not_passed' };
  }
  if (s2.basis === 'summary' || s2.basis === 'summary_only') {
    return { ok: false, reason: 'stage2_summary_only_forbidden' };
  }
  const evidence = typeof s2.evidence === 'string' ? s2.evidence.trim() : '';
  if (!evidence) {
    return { ok: false, reason: 'stage2_observed_evidence_missing' };
  }
  const checkedItems = Array.isArray(s2.checkedItems) ? s2.checkedItems : [];
  if (!checkedItems.length) {
    return { ok: false, reason: 'stage2_checked_items_missing' };
  }
  for (const item of checkedItems) {
    if (typeof item === 'string') {
      if (!item.trim()) return { ok: false, reason: 'stage2_checked_item_empty' };
    } else if (item && typeof item === 'object') {
      if (item.status === 'failed' || item.status === 'unmet') {
        return { ok: false, reason: 'stage2_unmet_item' };
      }
    } else {
      return { ok: false, reason: 'stage2_checked_item_invalid' };
    }
  }
  return { ok: true, checkedCount: checkedItems.length, evidence: clip(evidence, 200) };
}

// An isolated artifact can be handed to an integration package before release.
// This does not verify a requested surface or pass any acceptance criterion.
export function checkCandidateTransfer({ verdict, event, pkg, verifierConfig }) {
  const stage1 = evaluateStage1({ verdict, event });
  if (!stage1.ok) return stage1;
  const stage2 = checkObservedItems(verdict);
  if (!stage2.ok) return stage2;
  const hash = candidateHash(stage2.evidence);
  if (!hash) return { ok: false, reason: 'candidate_hash_required' };
  const selection = selectVerifierRoute({ implementingProfile: pkg.effectiveProfile ?? pkg.profile, verifierConfig });
  const stage3 = evaluateStage3({ verdict, selection, stage1 });
  if (!stage3.ok) return stage3;
  return { ok: true, hash, stage1, stage2, stage3 };
}

// Pass only the digest (never free text from an inbox receipt) to a worker.
export function candidateHash(evidence) {
  const tokens = String(evidence ?? '').toLowerCase().match(/\b(?:[\da-f]{64}|[\da-f]{7,40})\b/g) ?? [];
  // A dated branch (e.g. feature-20261213=<SHA>) is not an artifact identifier.
  return tokens.find((t) => t.length === 40 || t.length === 64)
    ?? tokens.find((t) => /[a-f]/.test(t) && /\d/.test(t)) ?? null;
}

function evaluateStage2({ verdict, flow = null, pkg = null, requirement = null, event = null, followups = null, session = null }) {
  const observed = checkObservedItems(verdict);
  if (!observed.ok) return observed;
  const originalItems = extractOriginalItems({ flow, requirement, event, followups, session });
  const surfaceTruth = evaluateSurfaceTruth({
    originalTexts: originalItems,
    verdict,
    requirement,
    pkg,
    packageCount: flow?.packages?.length ?? null,
  });
  if (!surfaceTruth.ok) {
    return {
      ok: false,
      reason: surfaceTruth.failures[0]?.code ?? 'surface_truth_mismatch',
      surfaceTruth,
    };
  }
  return {
    ok: true,
    reason: 'stage2_recorded',
    checkedCount: observed.checkedCount,
    evidence: observed.evidence,
    surfaceTruth,
  };
}

function evaluateStage3({ verdict, selection, stage1 }) {
  const s3 = verdict?.stages?.stage3 ?? null;
  if (!s3 || s3.status !== 'passed') {
    return { ok: false, reason: 'stage3_not_passed', expectedRoute: selection.route };
  }
  const declaredRoute = typeof s3.verifierRoute === 'string' && s3.verifierRoute.trim() ? s3.verifierRoute.trim() : null;
  const declaredFamily = modelFamily(declaredRoute);
  const implFamily = selection.implementingFamily;

  if (declaredFamily !== null && implFamily !== null && declaredFamily !== implFamily) {
    return {
      ok: true,
      reason: 'independent_family_verified',
      verifierRoute: declaredRoute,
      verifierFamily: declaredFamily,
      implementingFamily: implFamily,
      deterministicFallback: false,
    };
  }

  // An independent route was available in config, yet verifier used same/unknown family.
  if (!selection.requiresDeterministicCheck) {
    return {
      ok: false,
      reason: 'verifier_same_family_as_implementer',
      verifierRoute: declaredRoute,
      verifierFamily: declaredFamily,
      implementingFamily: implFamily,
      expectedRoute: selection.route,
    };
  }

  // Neither verifier.route nor verifier.fallbackRoute differs from implementing family:
  // require a deterministic command check AND explicit disclosure in the verdict note.
  const hasDeterministic = (s3.deterministicCheck === true && typeof s3.command === 'string' && s3.command.trim().length > 0)
    || (s3.deterministicCheck === true && stage1.ok && stage1.source === 'laa-verify');
  const noteBlob = [verdict?.note, s3.note].filter((v) => typeof v === 'string').join(' ');
  const hasNoteDisclosure = DETERMINISTIC_NOTE_RE.test(noteBlob);
  if (!hasDeterministic) {
    return { ok: false, reason: 'stage3_deterministic_check_required', verifierRoute: declaredRoute, implementingFamily: implFamily };
  }
  if (!hasNoteDisclosure) {
    return { ok: false, reason: 'stage3_deterministic_note_required', verifierRoute: declaredRoute, implementingFamily: implFamily };
  }
  return {
    ok: true,
    reason: 'same_family_deterministic_verified',
    verifierRoute: declaredRoute,
    verifierFamily: declaredFamily,
    implementingFamily: implFamily,
    deterministicFallback: true,
  };
}

// Evaluates all 3 verification stages for a 'verified' verdict.
// Accepts verified ONLY when Stage 1, Stage 2, and Stage 3 all pass.
export function evaluateVerificationStages({
  verdict,
  event = null,
  flow = null,
  pkg = null,
  requirement = null,
  followups = null,
  session = null,
  verifierConfig = {},
} = {}) {
  const implementingProfile = pkg?.effectiveProfile ?? pkg?.profile ?? session?.profile ?? null;
  const selection = selectVerifierRoute({ implementingProfile, verifierConfig });
  const stage1 = evaluateStage1({ verdict, event });
  const stage2 = evaluateStage2({ verdict, flow, pkg, requirement, event, followups, session });
  const stage3 = evaluateStage3({ verdict, selection, stage1 });

  const missing = [];
  const reasons = {};
  if (!stage1.ok) { missing.push('stage1_laa_verify'); reasons.stage1_laa_verify = stage1.reason; }
  if (!stage2.ok) { missing.push('stage2_original_question_match'); reasons.stage2_original_question_match = stage2.reason; }
  if (!stage3.ok) { missing.push('stage3_independent_lineage'); reasons.stage3_independent_lineage = stage3.reason; }

  return {
    ok: missing.length === 0,
    missing,
    reasons,
    selection,
    stages: { stage1, stage2, stage3 },
  };
}

export function missingStagesMessage(evaluation) {
  const list = (evaluation?.missing ?? []).map((stage) => {
    const reason = evaluation?.reasons?.[stage] ?? 'missing';
    return `${stage} (${reason})`;
  });
  const routeHint = evaluation?.selection?.independent
    ? ` Required independent verifier route: ${evaluation.selection.route} (different family from ${evaluation.selection.implementingProfile}).`
    : ' No distinct model family is available: run a deterministic command check and record it in both stage3 and note.';
  return `Multi-stage verification incomplete — cannot accept verified. Missing stage(s): ${list.join(', ')}.${routeHint} Complete all 3 stages and resubmit the same event with stages; if stage1 is laa_verify_failed choose rework with a concrete followup or needs_owner.`;
}

export function formatMultiStageGuidance({ selection, originalItems = [], gate = null, pkg = null, packageCount = null } = {}) {
  let stage1Line;
  if (gate && NON_BINDING_GATE_STATES.has(gate.state)) {
    const passedIds = Array.isArray(gate.passed) && gate.passed.length ? gate.passed.join(', ') : 'none';
    const failedIds = [...(Array.isArray(gate.failed) ? gate.failed : []), ...(Array.isArray(gate.errors) ? gate.errors : [])];
    const failedText = failedIds.length ? failedIds.join(', ') : 'none';
    const pendingText = Array.isArray(gate.pendingPackages) && gate.pendingPackages.length
      ? `; pendingPackages=[${gate.pendingPackages.join(', ')}]`
      : '';
    stage1Line = `- Stage 1 (laa-verify / automated checks): Gate packet is non-binding (state=${gate.state}${pendingText}; passed=[${passedIds}]; failed=[${failedText}]; contentHash=${gate.contentHash ?? 'none'}). Run this package's own automated checks and record stage1.status="passed" with concrete command/evidence.`;
  } else if (gate?.verdict === 'passed' || gate?.state === 'stage1_passed' || gate?.state === 'needs_human') {
    stage1Line = `- Stage 1 (laa-verify / automated checks): PASSED via laa-verify (${gate.contentHash ?? 'sealed'})`;
  } else {
    stage1Line = '- Stage 1 (laa-verify / automated checks): Record stage1.status="passed" with concrete automated check command/evidence.';
  }
  const requiredSurfaces = extractRequiredSurfaces({ originalTexts: originalItems, pkg, packageCount });
  const surfaceLines = requiredSurfaces.length
    ? [
        `- Surface-Truth Gate (mandatory on requested user-visible surfaces — backend/code/curl-200 or wrong-subpage proof is auto-rejected): ${requiredSurfaces.map((s) => s.label).join('; ')}.`,
      ]
    : [];
  const lines = [
    'MULTI-STAGE VERIFICATION (all 3 stages required to accept verdict="verified"; missing any stage returns 422 verification_stages_missing and leaves the event claimed for resubmission):',
    stage1Line,
    '- Stage 2 (original-question match): Verify EACH verbatim owner item below against observed artifacts/outputs, NOT against the session\'s summary. Record stage2.status="passed", checkedItems, and observed evidence.',
    ...surfaceLines,
    ...(originalItems.length ? originalItems.map((item, i) => `    ${i + 1}. ${item}`) : ['    (check requirement title and every acceptance item against observed artifacts)']),
    selection?.independent
      ? `- Stage 3 (independent lineage): Package implemented by ${selection.implementingProfile} (${selection.implementingFamily}). Use independent verifier route "${selection.route}" (${selection.verifierFamily}) and record stage3.verifierRoute="${selection.route}".`
      : `- Stage 3 (independent lineage): Neither verifier.route nor verifier.fallbackRoute differs from ${selection?.implementingProfile ?? 'unknown'}. Run a deterministic command check, set stage3.deterministicCheck=true + stage3.command, and state the deterministic same-family check in "note".`,
    'Include "stages": {"stage1": {"status": "passed", "evidence": "…"}, "stage2": {"status": "passed", "checkedItems": ["…"], "evidence": "…"}, "stage3": {"status": "passed", "verifierRoute": "…", "deterministicCheck": false}} in the verdict JSON.',
  ];
  return lines.join('\n');
}
