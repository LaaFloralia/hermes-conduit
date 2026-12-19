// Parsers for the three bounded texts a model returns into the requirement
// flow: a staff member's meeting reply, the adviser's design and a session's
// hand-off slip (hq/roles/PROTOCOL.md). Models produce the text; this module
// alone decides whether it is usable, so the pipeline never acts on prose.

import { XHIGH_REASONS } from './routing.mjs';

export const DESIGN_SCHEMA = 'laa.design.v1';
const SLIP_FIELDS = ['RESULT', 'CHANGED', 'VERIFIED', 'RESIDUAL', 'NEEDS_OWNER', 'MEMORY'];
const MEETING_FIELDS = ['POSITION', 'EVIDENCE', 'RISK', 'ALTERNATIVE', 'ASK'];
const MAX_PACKAGES = 8;
const MAX_REQUIREMENTS = 6;
const MAX_ACCEPTANCE = 12;
const MAX_STAFF_SYNTHESIS = 8;
const STAFF_DECISIONS = new Set(['adopted', 'modified', 'rejected']);
const PACKAGE_ID = /^[a-z][a-z0-9_-]{0,23}$/;

// Shared deterministic quality & triage helpers used across advisor design parsing
// and S-flow synthesis (no LLM). Keeps valid designs passing while blocking hollow
// rubber-stamping, uncritical concatenation, vague criteria, and unresolved conflicts.
const VAGUE_ACCEPTANCE_RE = /^(?:問題なく(?:動作する|動く|使える|完了する)?|正常に(?:動作する|動く)|うまく(?:動作する|動く)|ちゃんと(?:動作する|動く)|適切に(?:対応する|処理する|実装する|修正する)|よしなに(?:対応する|処理する)|良い感じに(?:仕上げる|する)|いい感じに(?:仕上げる|する)|きれいに(?:仕上げる|する)|高品質に(?:仕上げる|する)|改善する|最適化する|整理する|対応する|検討する|確認済み|完了している|対応完了|問題ない(?:こと)?|大丈夫(?:であること)?|works?\s*(?:fine|well|ok|properly)|looks?\s*good|lgtm|tbd|todo|n\/a|done|ok|completed?)(?:こと|である)?[。.]?$/iu;
const SHALLOW_RATIONALE_RE = /^(?:採用(?:する|した|済み)?|そのまま採用(?:する|した)?|修正採用|却下(?:する|した)?|問題なし|問題ない|特になし|なし|同意(?:する|した)?|了承|了解|異論なし|妥当|適切|ok|lgtm|adopted|modified|rejected|accepted|agreed|none|n\/a)[。.]?$/iu;
const UNGROUNDED_EVIDENCE_RE = /^(?:unverified|未確認|未検証|確認できていない|推測(?:のみ)?|根拠なし|裏付けなし|仮説(?:のみ)?|不明|none|なし)(?:[\s:：—\-。.,/()（）]*(?:unverified|未確認|未検証|推測|根拠なし|none|なし))*[。.]?$/iu;
const UNVERIFIED_PREFIX_RE = /^(?:unverified|未確認|未検証)\s*[:：—\-]/iu;
const VERIFIED_FACT_HINT_RE = /(?:\/[a-z0-9_.-]+|\.[a-z]{2,4}\b|L\d+|\b(?:git|node|npm|pytest|curl|grep|rg|test|commit|sha|http|https)\b|確認済み|実測|実物|ログ|テスト|コード|正本|仕様)/iu;
const CAVEAT_RATIONALE_RE = /(?:未確認|未検証|検証|確認|裏付け|実測|根拠|限定|縮小|前提|リスク|保留|除外|却下|修正|重複|unverified|verify|verified|evidence|caveat|risk|narrow|scope|dedup|reject|modif)/iu;
const DISAGREE_RE = /\bdisagree(?:\s+with\s+([a-z0-9_-]+))?/i;
const STOP_POS_RE = /^stop\b/i;
const GO_POS_RE = /^go\b/i;

export function normalizeSynthesisText(value) {
  return String(value ?? '')
    .normalize('NFKC')
    .replace(/[\s「」『』・、。,:：()（）\[\]—\-_/]/gu, '')
    .toLowerCase();
}

function charBigrams(text) {
  const chars = [...text];
  const counts = new Map();
  for (let i = 0; i < chars.length - 1; i += 1) {
    const bg = chars[i] + chars[i + 1];
    counts.set(bg, (counts.get(bg) ?? 0) + 1);
  }
  return counts;
}

export function bigramDice(a, b) {
  const lenA = [...a].length;
  const lenB = [...b].length;
  if (lenA < 2 || lenB < 2) return a === b ? 1 : 0;
  const bgA = charBigrams(a);
  const bgB = charBigrams(b);
  let overlap = 0;
  for (const [bg, countA] of bgA) {
    const countB = bgB.get(bg);
    if (countB) overlap += Math.min(countA, countB);
  }
  return (2 * overlap) / ((lenA - 1) + (lenB - 1));
}

export function isNearDuplicateText(a, b) {
  const na = normalizeSynthesisText(a);
  const nb = normalizeSynthesisText(b);
  if (!na || !nb) return false;
  if (na === nb) return true;
  const lenA = [...na].length;
  const lenB = [...nb].length;
  if (lenA >= 10 && lenB >= 10) {
    if (na.includes(nb) || nb.includes(na)) return true;
    if (bigramDice(na, nb) >= 0.78) return true;
  }
  return false;
}

export function isVagueAcceptance(text) {
  const clean = String(text ?? '').trim();
  if (!clean) return true;
  return VAGUE_ACCEPTANCE_RE.test(clean);
}

export function isShallowRationale(text) {
  const clean = String(text ?? '').trim();
  if (!clean) return true;
  if (SHALLOW_RATIONALE_RE.test(clean)) return true;
  return [...normalizeSynthesisText(clean)].length < 4;
}

// Returns true ONLY when evidence was explicitly supplied as unverified/speculative
// with no concrete verified fact alongside it (omitted/empty stays backward-compatible).
export function isUngroundedEvidence(evidence) {
  if (typeof evidence !== 'string') return false;
  const clean = evidence.trim();
  if (!clean) return false;
  if (UNGROUNDED_EVIDENCE_RE.test(clean)) return true;
  if (UNVERIFIED_PREFIX_RE.test(clean) && !VERIFIED_FACT_HINT_RE.test(clean)) return true;
  return false;
}

export function detectStaffConflicts(staff = []) {
  const done = (Array.isArray(staff) ? staff : []).filter((row) => row && row.state === 'done');
  const stopRoles = [];
  const goRoles = [];
  const disagreePairs = [];
  const conflictRoles = new Set();

  for (const row of done) {
    const role = String(row.role ?? '').trim().toLowerCase();
    if (!role) continue;
    const pos = String(row.position ?? '').trim();
    if (STOP_POS_RE.test(pos)) stopRoles.push(role);
    else if (GO_POS_RE.test(pos)) goRoles.push(role);
    const dis = DISAGREE_RE.exec(pos);
    if (dis) {
      const target = dis[1] ? dis[1].toLowerCase() : null;
      disagreePairs.push({ from: role, with: target });
      conflictRoles.add(role);
      if (target) conflictRoles.add(target);
    }
  }
  if (stopRoles.length > 0 && goRoles.length > 0) {
    for (const r of stopRoles) conflictRoles.add(r);
    for (const r of goRoles) conflictRoles.add(r);
  }
  const hasConflict = disagreePairs.length > 0 || (stopRoles.length > 0 && goRoles.length > 0) || stopRoles.length > 0;
  return { hasConflict, stopRoles, goRoles, disagreePairs, conflictRoles: [...conflictRoles] };
}

const bytes = (value) => Buffer.byteLength(value);
const clip = (value, chars) => { const all = [...value]; return all.length > chars ? `${all.slice(0, chars - 1).join('')}…` : value; };

const NONE_SLIP_LINE_RE = /^(?:none|n\/?a|nil|nothing|no|なし|特になし|該当なし|残件なし|不要|0|0件|-|—|resolved|all\s+resolved|解決済み|解消済み|対応済み)\.?$/iu;

export function isNoneSlipValue(value) {
  if (value == null) return true;
  const lines = String(value)
    .split(/\r?\n/)
    .map((line) => line.replace(/^\s*(?:[-*・]|\d+[.)])\s*/u, '').trim())
    .filter(Boolean);
  if (lines.length === 0) return true;
  return lines.every((line) => NONE_SLIP_LINE_RE.test(line));
}

// `FIELD: value` lines; a value runs until the next known field. Unknown text
// before the first field is ignored (a model's greeting is not data).
function labelled(text, names) {
  const out = {};
  if (typeof text !== 'string') return out;
  const pattern = new RegExp(`^\\s*(?:[-*]\\s*)?\\**(${names.join('|')})\\**\\s*[:：]\\s*`, 'u');
  let current = null;
  for (const line of text.split(/\r?\n/)) {
    const match = pattern.exec(line);
    if (match) {
      current = match[1];
      // The last occurrence wins: a session that corrects its slip is read as corrected.
      out[current] = line.slice(match[0].length).trim();
    } else if (current && line.trim() && !/^```/.test(line.trim())) {
      out[current] = `${out[current]}\n${line.trim()}`.trim();
    } else if (!line.trim()) {
      if (current && out[current]) current = null;
    }
  }
  return out;
}

// The hand-off slip. `result` is the session's own claim, never a verdict.
export function parseSlip(text) {
  const found = labelled(text, SLIP_FIELDS);
  const slip = Object.fromEntries(SLIP_FIELDS.filter((name) => name !== 'MEMORY').map((name) => [name, clip(found[name] ?? '', 1200)]));
  const result = /^(done|partial|blocked)\b/i.exec(slip.RESULT)?.[1].toLowerCase() ?? null;
  const hasResidual = Boolean(slip.RESIDUAL) && !isNoneSlipValue(slip.RESIDUAL);
  const needsOwner = Boolean(slip.NEEDS_OWNER) && !isNoneSlipValue(slip.NEEDS_OWNER);
  return { present: result !== null, result, slip, hasResidual, needsOwner };
}

// A staff member's contribution: the PROTOCOL meeting block plus what the
// requirement flow asks on top of it (scope and acceptance bullets).
export function parseMeetingReply(text) {
  const found = labelled(text, [...MEETING_FIELDS, 'SCOPE', 'ACCEPTANCE']);
  const acceptance = (found.ACCEPTANCE ?? '').split('\n').map((line) => line.replace(/^\s*(?:[-*・]|\d+[.)])\s*/u, '').trim())
    .filter((line) => line && !/^(none|なし)$/i.test(line)).map((line) => clip(line, 100)).slice(0, 6);
  const field = (name, chars) => clip(found[name] ?? '', chars);
  const reply = { position: field('POSITION', 400), evidence: field('EVIDENCE', 600), risk: field('RISK', 400),
    alternative: field('ALTERNATIVE', 400), ask: field('ASK', 300), scope: field('SCOPE', 400), acceptance };
  return { ok: Boolean(reply.position || reply.risk || acceptance.length), reply };
}

function lastFencedJson(text, marker) {
  if (typeof text !== 'string') return null;
  // Accept any fence language tag (`json`, `laa.design.v1`, empty): models sometimes
  // label the block with the schema name itself. The marker check below is the gate.
  const blocks = [...text.matchAll(/```[^\n]*\n([\s\S]*?)\n\s*```/g)].map((match) => match[1]);
  // A reply that is nothing but the object is accepted too.
  if (!blocks.length && text.trim().startsWith('{')) blocks.push(text.trim());
  for (const block of blocks.reverse()) {
    if (!block.includes(marker)) continue;
    try {
      const parsed = JSON.parse(block);
      if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) return parsed;
    } catch { /* The next block may be the valid one. */ }
  }
  return null;
}

const clipBytes = (value, maxBytes) => {
  let text = String(value ?? '');
  while (bytes(text) > maxBytes && text.length > 0) text = text.slice(0, Math.max(0, text.length - Math.max(1, Math.ceil((bytes(text) - maxBytes) / 4))));
  return text;
};
const str = (value, field, maxBytes, { optional = false } = {}) => {
  if (value == null || value === '') {
    if (optional) return '';
    throw new Error(`${field}_required`);
  }
  if (typeof value !== 'string' || value.includes('\0') || bytes(value) > maxBytes) throw new Error(`${field}_invalid`);
  return value.trim();
};

// The adviser's `laa.design.v1` block. Returns { ok, design } or { ok:false, error }
// with a short machine code the pipeline can send back once for a repair.
export function parseDesign(text, { allowedProfiles = null, defaultProfile = null, root = '/Users/laa', staffRoles = null, staff = null, requireStaffSynthesis = false, requestTitle = null, requestDetails = null } = {}) {
  const raw = lastFencedJson(text, DESIGN_SCHEMA);
  if (!raw || raw.schema !== DESIGN_SCHEMA) return { ok: false, error: 'design_block_missing' };
  try {
    // Repair the common single-requirement slip: the adviser puts the acceptance list
    // directly under `requirements` (items with text/check, no acceptance array).
    // That is one requirement whose acceptance items were flattened; wrap it instead
    // of failing the flow with requirements_count_invalid.
    let rawRequirements = raw.requirements;
    let coercedSingle = false;
    if (rawRequirements == null && Array.isArray(raw.acceptance)) rawRequirements = raw.acceptance;
    if (rawRequirements && typeof rawRequirements === 'object' && !Array.isArray(rawRequirements)) rawRequirements = [rawRequirements];
    if (Array.isArray(rawRequirements) && rawRequirements.length > 0
      && rawRequirements.every((item) => item && typeof item === 'object' && !Array.isArray(item) && !('acceptance' in item) && typeof item.text === 'string')) {
      if (rawRequirements.length > MAX_ACCEPTANCE) throw new Error('requirement_0_acceptance_count_invalid');
      const acceptance = rawRequirements.map((entry, at) => ({
        id: typeof entry.id === 'string' && /^[A-Za-z0-9_-]{1,24}$/.test(entry.id) ? entry.id : `a${at + 1}`,
        text: entry.text, check: entry.check ?? null,
      }));
      rawRequirements = [{ title: requestTitle || 'Owner requirement', details: requestDetails || null, acceptance }];
      coercedSingle = true;
    }
    if (Array.isArray(rawRequirements) && rawRequirements.length > 0
      && rawRequirements.every((item) => typeof item === 'string' && item.trim())) {
      rawRequirements = [{ title: requestTitle || 'Owner requirement', details: requestDetails || null,
        acceptance: rawRequirements.map((text, at) => ({ id: `a${at + 1}`, text, check: null })) }];
      coercedSingle = true;
    }
    if (!Array.isArray(rawRequirements) || rawRequirements.length < 1 || rawRequirements.length > MAX_REQUIREMENTS) throw new Error('requirements_count_invalid');
    const requirements = rawRequirements.map((item, index) => {
      if (!item || typeof item !== 'object') throw new Error('requirement_invalid');
      if (!Array.isArray(item.acceptance) || item.acceptance.length < 1 || item.acceptance.length > MAX_ACCEPTANCE) throw new Error(`requirement_${index}_acceptance_count_invalid`);
      const acceptance = item.acceptance.map((entry, at) => ({
        id: typeof entry?.id === 'string' && /^[A-Za-z0-9_-]{1,24}$/.test(entry.id) ? entry.id : `a${at + 1}`,
        text: str(entry?.text, 'acceptance_text', 300), check: str(entry?.check, 'acceptance_check', 600, { optional: true }) || null,
      }));
      if (new Set(acceptance.map((entry) => entry.id)).size !== acceptance.length) throw new Error('acceptance_ids_not_distinct');
      return { title: str(item.title, 'requirement_title', 600), details: str(item.details, 'requirement_details', 8192, { optional: true }) || null, acceptance };
    });
    if (!Array.isArray(raw.packages) || raw.packages.length < 1 || raw.packages.length > MAX_PACKAGES) throw new Error('packages_count_invalid');
    const packages = raw.packages.map((item) => {
      if (!item || typeof item !== 'object' || typeof item.id !== 'string' || !PACKAGE_ID.test(item.id)) throw new Error('package_id_invalid');
      const requirement = coercedSingle ? 0 : (item.requirement ?? 0);
      if (!Number.isInteger(requirement) || requirement < 0 || requirement >= requirements.length) throw new Error(`package_${item.id}_requirement_invalid`);
      // A model may not pick a route the registry does not offer to this flow:
      // an unknown or retired profile falls back to the configured default.
      const profile = allowedProfiles && !allowedProfiles.includes(item.profile) ? defaultProfile : (item.profile ?? defaultProfile);
      const repo = item.repo == null || item.repo === '' ? null : str(item.repo, 'package_repo', 400);
      if (repo !== null && !(repo === root || repo.startsWith(`${root}/`)) ) throw new Error(`package_${item.id}_repo_outside_root`);
      if (repo !== null && repo.split('/').includes('..')) throw new Error(`package_${item.id}_repo_invalid`);
      const owns = item.owns ?? item.paths ?? [];
      if (!Array.isArray(owns) || owns.length > 30 || !owns.every((entry) => typeof entry === 'string' && entry && bytes(entry) <= 300)) throw new Error(`package_${item.id}_owns_invalid`);
      const after = item.after ?? [];
      if (!Array.isArray(after) || !after.every((entry) => typeof entry === 'string')) throw new Error(`package_${item.id}_after_invalid`);
      const req = requirements[requirement];
      const acceptanceText = (req?.acceptance || []).map((entry) => entry.text).filter(Boolean).join(' / ');
      // Minimal package shapes from an otherwise valid design are repaired instead of failing:
      // derive purpose/completion/scope from the requirement, paths and prompt when omitted.
      const prompt = str(item.prompt, 'package_prompt', 12000);
      const purposeRaw = item.purpose ?? item.goal ?? item.objective
        ?? (req?.details || req?.title || prompt.slice(0, 1500) || `Package ${item.id}`);
      const completionRaw = item.completion
        ?? ((Array.isArray(item.acceptance) ? item.acceptance.join(' / ') : '') || acceptanceText || '要求の受入条件を満たし、検証結果を返す');
      const scopeRaw = item.scope ?? (owns.length ? `変更範囲: ${owns.join(', ')}` : 'owns に列挙した範囲のみ');
      const verificationRaw = item.verification ?? '関連テストとlaa-reviewerの検証を通す';
      return { id: item.id, requirement, title: str(item.title ?? item.id, 'package_title', 200), profile, requestedProfile: item.profile ?? null,
        ...(XHIGH_REASONS.includes(item.xhighReason) ? { xhighReason: item.xhighReason } : {}), repo, owns, after: [...new Set(after)],
        purpose: str(clipBytes(purposeRaw, 1500), 'package_purpose', 1500), completion: str(clipBytes(completionRaw, 1500), 'package_completion', 1500),
        scope: str(clipBytes(scopeRaw, 1500), 'package_scope', 1500), prompt,
        verification: str(clipBytes(verificationRaw, 1500), 'package_verification', 1500, { optional: true }) };
    });
    const ids = new Set(packages.map((item) => item.id));
    if (ids.size !== packages.length) throw new Error('package_ids_not_distinct');
    for (const item of packages) if (item.after.some((id) => !ids.has(id) || id === item.id)) throw new Error(`package_${item.id}_after_unknown`);
    if (hasCycle(packages)) throw new Error('package_order_cycle');
    for (const [index] of requirements.entries()) if (!packages.some((item) => item.requirement === index)) throw new Error(`requirement_${index}_has_no_package`);
    const ownerDecisions = (raw.ownerDecisions ?? []).slice(0, 4).map((item) => {
      if (typeof item === 'string') item = { title: clipBytes(item, 180), options: ['承認する', '保留する'], recommended: 0 };
      const options = Array.isArray(item?.options) ? item.options.map((option) => str(option, 'decision_option', 240)) : [];
      if (options.length < 2 || options.length > 6) throw new Error('decision_options_invalid');
      const recommended = Number.isInteger(item.recommended) && item.recommended >= 0 && item.recommended < options.length ? item.recommended : 0;
      return { title: str(clipBytes(item.title, 180), 'decision_title', 180), summary: str(item.summary, 'decision_summary', 1800, { optional: true }), options, recommended,
        impact: str(item.impact, 'decision_impact', 600, { optional: true }) };
    });
    const risks = (Array.isArray(raw.risks) ? raw.risks : []).filter((item) => typeof item === 'string' && item.trim()).slice(0, 8).map((item) => clip(item.trim(), 300));
    // Semantic acceptance quality gate (runs after structural checks to preserve structural error codes):
    // reject vague/non-observable criteria and duplicate/near-duplicate criteria within a requirement.
    requirements.forEach((reqItem, reqIndex) => {
      const seenTexts = [];
      for (const acc of reqItem.acceptance) {
        if (isVagueAcceptance(acc.text)) throw new Error(`requirement_${reqIndex}_acceptance_vague:${acc.id}`);
        if (seenTexts.some((prev) => isNearDuplicateText(prev, acc.text))) {
          throw new Error(`requirement_${reqIndex}_acceptance_duplicate:${acc.id}`);
        }
        seenTexts.push(acc.text);
      }
    });
    let staffSynthesis = [];
    if (raw.staffSynthesis !== undefined) {
      if (!Array.isArray(raw.staffSynthesis) || raw.staffSynthesis.length > MAX_STAFF_SYNTHESIS) throw new Error('staff_synthesis_invalid');
      const seenRoles = new Set();
      staffSynthesis = raw.staffSynthesis.map((entry) => {
        if (!entry || typeof entry !== 'object' || Array.isArray(entry)) throw new Error('staff_synthesis_entry_invalid');
        const role = str(entry.role, 'staff_synthesis_role', 40).toLowerCase();
        if (seenRoles.has(role)) throw new Error(`staff_synthesis_duplicate_role:${role}`);
        seenRoles.add(role);
        const decision = typeof entry.decision === 'string' ? entry.decision.trim().toLowerCase() : '';
        if (!STAFF_DECISIONS.has(decision)) throw new Error('staff_synthesis_decision_invalid');
        const rationale = str(clipBytes(entry.rationale, 400), 'staff_synthesis_rationale', 400);
        return { role, decision, rationale };
      });
    }
    const effectiveStaffRoles = Array.isArray(staffRoles) && staffRoles.length > 0
      ? staffRoles.map((r) => String(r).toLowerCase())
      : (Array.isArray(staff) ? staff.filter((row) => row?.state === 'done' && row.role).map((row) => String(row.role).toLowerCase()) : []);
    if (requireStaffSynthesis && effectiveStaffRoles.length > 0) {
      if (!staffSynthesis.length) throw new Error('staff_synthesis_required');
      const covered = new Set(staffSynthesis.map((entry) => entry.role));
      const missing = effectiveStaffRoles.filter((r) => !covered.has(r));
      if (missing.length) throw new Error(`staff_synthesis_missing_roles:${missing.join(',')}`);
      for (const entry of staffSynthesis) {
        if (isShallowRationale(entry.rationale)) throw new Error(`staff_synthesis_rationale_shallow:${entry.role}`);
      }
      if (Array.isArray(staff) && staff.length > 0) {
        const byRole = new Map(staffSynthesis.map((entry) => [entry.role, entry]));
        const conflicts = detectStaffConflicts(staff);
        if (conflicts.hasConflict && conflicts.conflictRoles.length >= 2) {
          const involved = conflicts.conflictRoles.map((role) => byRole.get(role)).filter(Boolean);
          if (involved.length >= 2 && involved.every((entry) => entry.decision === 'adopted')) {
            throw new Error('staff_synthesis_conflict_unresolved');
          }
        }
        for (const row of staff) {
          if (row?.state !== 'done' || !row.role) continue;
          const role = String(row.role).toLowerCase();
          const entry = byRole.get(role);
          if (!entry) continue;
          if (isUngroundedEvidence(row.evidence) && entry.decision === 'adopted' && !CAVEAT_RATIONALE_RE.test(entry.rationale)) {
            throw new Error(`staff_synthesis_ungrounded_adoption:${role}`);
          }
        }
      }
    }
    return { ok: true, design: { schema: DESIGN_SCHEMA, summary: clip(str(raw.summary, 'summary', 2400), 600), requirements, packages, risks, ownerDecisions, staffSynthesis } };
  } catch (error) {
    return { ok: false, error: String(error.message).slice(0, 80) };
  }
}

function hasCycle(packages) {
  const after = new Map(packages.map((item) => [item.id, item.after]));
  const state = new Map();
  const visit = (id) => {
    if (state.get(id) === 'done') return false;
    if (state.get(id) === 'open') return true;
    state.set(id, 'open');
    if ((after.get(id) ?? []).some(visit)) return true;
    state.set(id, 'done');
    return false;
  };
  return packages.some((item) => visit(item.id));
}

const VERDICTS = new Set(['verified', 'candidate_ready', 'rework', 'needs_owner', 'not_mine', 'noted']);
const VERDICT_FIELDS = new Set(['verdict', 'acceptance', 'note', 'followup', 'decision', 'report', 'stages', 'notifyOwner', 'deliverables', 'by', 'residualDisposition', 'ownerReport', 'knowledge', 'surfaceProof', 'autoRework']);
const RESIDUAL_ACTIONS = ['finding', 'requirement', 'rework', 'decision', 'drop'];

const verdictStr = (value, field, maxBytes) => {
  if (value == null || value === '') throw new Error(`${field}_required`);
  if (typeof value !== 'string') throw new Error(`${field}_invalid (expected string)`);
  if (value.includes('\0')) throw new Error(`${field}_invalid (NUL not allowed)`);
  const actual = bytes(value);
  if (actual > maxBytes) throw new Error(`${field}_invalid (max ${maxBytes} UTF-8 bytes, got ${actual})`);
  return value.trim();
};

const verdictSingleLineNote = (value, code, maxChars = 200) => {
  const text = String(value);
  if (!text.trim()) throw new Error(`${code} (non-empty single line required)`);
  if (/[\r\n\u2028\u2029\0]/u.test(text)) throw new Error(`${code} (must be single line, no newlines)`);
  const len = [...text].length;
  if (len > maxChars) throw new Error(`${code} (single line, 1..${maxChars} chars, got ${len})`);
  return text;
};

// Monet's verdict on one inbox event. Thrown codes are short and safe to show,
// keeping the exact machine token prefix followed by actionable schema detail.
export function parseVerdict(raw) {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw) || !VERDICTS.has(raw.verdict)) {
    throw new Error(`verdict_invalid (verdict must be one of ${[...VERDICTS].join('|')})`);
  }
  const unknownKeys = Object.keys(raw).filter((key) => !VERDICT_FIELDS.has(key));
  if (unknownKeys.length) throw new Error(`verdict_field_unknown (${unknownKeys.slice(0, 4).join(', ')})`);
  const note = raw.note == null ? null : verdictSingleLineNote(raw.note, 'verdict_note_invalid', 200);
  const acceptance = (raw.acceptance ?? []).map((item) => {
    if (!item || typeof item.id !== 'string' || !['passed', 'failed'].includes(item.status)) throw new Error('verdict_acceptance_invalid');
    const itemNote = item.note == null ? null : verdictSingleLineNote(item.note, 'verdict_acceptance_note_invalid', 200);
    return { id: item.id, status: item.status, note: itemNote };
  });
  if (raw.verdict === 'candidate_ready' && (!note || (raw.by != null && raw.by !== 'monet')
      || Object.keys(raw).some((key) => !['verdict', 'by', 'note', 'stages'].includes(key)))) {
    throw new Error('candidate_requires_package_evidence_only');
  }
  if (raw.verdict === 'verified') {
    if (!note) throw new Error('verdict_note_required');
    if (acceptance.some((item) => item.status === 'failed')) throw new Error('verdict_verified_with_failed_item');
  }
  const followup = raw.followup == null ? null : verdictStr(raw.followup, 'verdict_followup', 6000);
  if (raw.verdict === 'rework' && !followup) throw new Error('verdict_followup_required');
  let decision = null;
  if (raw.verdict === 'needs_owner') {
    const d = raw.decision;
    const options = Array.isArray(d?.options) ? d.options.map((option) => verdictStr(typeof option === 'string' ? option : option?.label, 'decision_option', 240)) : [];
    if (!d || options.length < 2 || options.length > 6) throw new Error('verdict_decision_required');
    decision = { title: verdictStr(d.title, 'decision_title', 180), summary: verdictStr(d.summary ?? note ?? d.title, 'decision_summary', 1800), options,
      recommended: Number.isInteger(d.recommended) && d.recommended >= 0 && d.recommended < options.length ? d.recommended : 0,
      impact: verdictStr(d.impact, 'decision_impact', 600) };
  }
  let stages = null;
  if (raw.stages !== undefined && raw.stages !== null) {
    if (typeof raw.stages !== 'object' || Array.isArray(raw.stages)) throw new Error('verdict_stages_invalid');
    if (Object.keys(raw.stages).some((key) => !['stage1', 'stage2', 'stage3'].includes(key))) throw new Error('verdict_stages_invalid');
    const parseStage = (s, name) => {
      if (s === undefined || s === null) return null;
      if (typeof s !== 'object' || Array.isArray(s)) throw new Error(`verdict_${name}_invalid`);
      if (s.status !== undefined && !['passed', 'failed', 'skipped'].includes(s.status)) throw new Error(`verdict_${name}_invalid`);
      const out = { status: s.status ?? null };
      for (const field of ['evidence', 'command', 'verifierRoute', 'implementingProfile', 'basis', 'note']) {
        if (s[field] !== undefined && s[field] !== null) out[field] = verdictStr(s[field], `verdict_${name}_${field}`, 600);
      }
      if (s.deterministicCheck !== undefined) {
        if (typeof s.deterministicCheck !== 'boolean') throw new Error(`verdict_${name}_invalid`);
        out.deterministicCheck = s.deterministicCheck;
      }
      if (s.checkedItems !== undefined) {
        if (!Array.isArray(s.checkedItems) || s.checkedItems.length > 24) throw new Error(`verdict_${name}_invalid`);
        out.checkedItems = s.checkedItems.map((item) => {
          if (typeof item === 'string') return str(item, `verdict_${name}_item`, 300);
          if (item && typeof item === 'object' && !Array.isArray(item)) {
            const label = str(item.item ?? item.text ?? item.id ?? '', `verdict_${name}_item`, 300);
            const st = item.status === undefined ? 'passed' : item.status;
            if (!['passed', 'failed', 'unmet'].includes(st)) throw new Error(`verdict_${name}_invalid`);
            return { item: label, status: st };
          }
          throw new Error(`verdict_${name}_invalid`);
        });
      }
      if (s.surfaceProof !== undefined && s.surfaceProof !== null) {
        if (!Array.isArray(s.surfaceProof) || s.surfaceProof.length > 12) throw new Error(`verdict_${name}_invalid`);
        out.surfaceProof = s.surfaceProof.map((entry) => {
          if (!entry || typeof entry !== 'object' || Array.isArray(entry)) throw new Error(`verdict_${name}_invalid`);
          return {
            surface: str(entry.surface, `verdict_${name}_surface`, 64),
            ...(entry.route != null ? { route: str(entry.route, `verdict_${name}_route`, 200) } : {}),
            ...(entry.url != null ? { url: str(entry.url, `verdict_${name}_url`, 400) } : {}),
            observed: str(entry.observed, `verdict_${name}_observed`, 600),
            ...(entry.artifact != null ? { artifact: str(entry.artifact, `verdict_${name}_artifact`, 400) } : {}),
            ...(entry.device != null ? { device: str(entry.device, `verdict_${name}_device`, 64) } : {}),
            ...(entry.build != null ? { build: str(entry.build, `verdict_${name}_build`, 120) } : {}),
            ...(entry.verifiedBy != null ? { verifiedBy: str(entry.verifiedBy, `verdict_${name}_verifiedBy`, 64) } : {}),
          };
        });
      }
      return out;
    };
    stages = {
      stage1: parseStage(raw.stages.stage1, 'stage1'),
      stage2: parseStage(raw.stages.stage2, 'stage2'),
      stage3: parseStage(raw.stages.stage3, 'stage3'),
    };
  }
  let notifyOwner = false;
  if (raw.notifyOwner !== undefined && raw.notifyOwner !== null) {
    if (typeof raw.notifyOwner !== 'boolean') throw new Error('verdict_notify_owner_invalid');
    notifyOwner = raw.notifyOwner;
  }
  let deliverables = null;
  if (raw.deliverables !== undefined && raw.deliverables !== null) {
    if (!Array.isArray(raw.deliverables) || raw.deliverables.length > 5) throw new Error('verdict_deliverables_invalid');
    deliverables = raw.deliverables.map((item) => str(item, 'verdict_deliverable', 512));
  }
  let by = null;
  if (raw.by !== undefined && raw.by !== null) {
    if (!['monet', 'reviewer'].includes(raw.by)) throw new Error('verdict_by_invalid');
    by = raw.by;
  }
  let residualDisposition = null;
  if (raw.residualDisposition !== undefined && raw.residualDisposition !== null) {
    if (!Array.isArray(raw.residualDisposition) || raw.residualDisposition.length > 12) {
      throw new Error('verdict_residual_disposition_invalid (expected array of at most 12 entries)');
    }
    residualDisposition = raw.residualDisposition.map((entry) => {
      if (!entry || typeof entry !== 'object' || Array.isArray(entry)) {
        throw new Error('verdict_residual_disposition_invalid (entry must be {item,action,ref?})');
      }
      const action = entry.action;
      if (!RESIDUAL_ACTIONS.includes(action)) {
        throw new Error(`verdict_residual_disposition_invalid (action must be ${RESIDUAL_ACTIONS.join('|')}, got ${String(action ?? '')})`);
      }
      return {
        item: verdictStr(entry.item, 'verdict_residual_item', 300),
        action,
        ...(entry.ref != null ? { ref: verdictStr(entry.ref, 'verdict_residual_ref', 200) } : {}),
      };
    });
  }
  let ownerReport = null;
  if (raw.ownerReport !== undefined && raw.ownerReport !== null) {
    ownerReport = str(raw.ownerReport, 'verdict_owner_report', 1200);
  }
  let knowledge = null;
  if (raw.knowledge !== undefined && raw.knowledge !== null) {
    if (!Array.isArray(raw.knowledge) || raw.knowledge.length > 10) throw new Error('verdict_knowledge_invalid');
    knowledge = raw.knowledge.map((item) => str(item, 'verdict_knowledge_item', 400));
  }
  let surfaceProof = null;
  if (raw.surfaceProof !== undefined && raw.surfaceProof !== null) {
    if (!Array.isArray(raw.surfaceProof) || raw.surfaceProof.length > 12) throw new Error('verdict_surface_proof_invalid');
    surfaceProof = raw.surfaceProof.map((entry) => {
      if (!entry || typeof entry !== 'object' || Array.isArray(entry)) throw new Error('verdict_surface_proof_invalid');
      return {
        surface: str(entry.surface, 'verdict_surface_proof_surface', 64),
        ...(entry.route != null ? { route: str(entry.route, 'verdict_surface_proof_route', 200) } : {}),
        ...(entry.url != null ? { url: str(entry.url, 'verdict_surface_proof_url', 400) } : {}),
        observed: str(entry.observed, 'verdict_surface_proof_observed', 600),
        ...(entry.artifact != null ? { artifact: str(entry.artifact, 'verdict_surface_proof_artifact', 400) } : {}),
        ...(entry.device != null ? { device: str(entry.device, 'verdict_surface_proof_device', 64) } : {}),
        ...(entry.build != null ? { build: str(entry.build, 'verdict_surface_proof_build', 120) } : {}),
        ...(entry.verifiedBy != null ? { verifiedBy: str(entry.verifiedBy, 'verdict_surface_proof_verifiedBy', 64) } : {}),
      };
    });
  }
  let autoRework = null;
  if (raw.autoRework !== undefined && raw.autoRework !== null) {
    if (typeof raw.autoRework !== 'boolean') throw new Error('verdict_auto_rework_invalid');
    autoRework = raw.autoRework;
  }
  // Three short lines for the single report to the owner; optional, used on the last verdict.
  const report = raw.report == null ? null : Object.fromEntries(['result', 'verification', 'residual'].map((key) => [key, clip(String(raw.report?.[key] ?? '').replace(/\s+/gu, ' ').trim(), 200)]));
  return {
    verdict: raw.verdict,
    acceptance,
    note,
    followup,
    decision,
    report,
    ...(stages ? { stages } : {}),
    ...(notifyOwner ? { notifyOwner: true } : {}),
    ...(deliverables && deliverables.length ? { deliverables } : {}),
    ...(by ? { by } : {}),
    ...(residualDisposition && residualDisposition.length ? { residualDisposition } : {}),
    ...(ownerReport ? { ownerReport } : {}),
    ...(knowledge && knowledge.length ? { knowledge } : {}),
    ...(surfaceProof && surfaceProof.length ? { surfaceProof } : {}),
    ...(autoRework !== null ? { autoRework } : {}),
  };
}
