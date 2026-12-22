// The fixed texts the requirement flow sends to models. AI-to-AI text is
// English and structured (hq/tools/AI-OPERATING-MODEL.md); what reaches the
// owner — requirement titles, acceptance items, decision options, report lines —
// stays Japanese. Every template is a pure function of the flow record, so a
// retried step sends byte-identical text and the session layer's request
// digest recognises it as the same request.

import { DESIGN_SCHEMA, detectStaffConflicts, isNearDuplicateText, isUngroundedEvidence, isVagueAcceptance } from './parse.mjs';
import { formatKnownFailures } from './failure-index.mjs';
import { formatMultiStageGuidance } from './verify-stages.mjs';
import { XHIGH_REASONS } from './routing.mjs';
import { claudeMaxEnabledFromFile, isClaudeSubscriptionProfile } from '../sessions/options.mjs';

const clip = (value, chars) => { const all = [...String(value ?? '')]; return all.length > chars ? `${all.slice(0, chars - 1).join('')}…` : all.join(''); };
const block = (value) => String(value ?? '').trim() || '(none)';
// Cut on a character boundary so the text stays inside a byte limit (the session layer counts bytes).
export function clipBytes(value, maxBytes) {
  const text = String(value ?? '');
  if (Buffer.byteLength(text) <= maxBytes) return text;
  let out = '', size = 0;
  for (const ch of text) {
    const add = Buffer.byteLength(ch);
    if (size + add > maxBytes - 3) break;
    out += ch; size += add;
  }
  return `${out}…`;
}
const PROMPT_BYTES = 15_500, FIELD_BYTES = 1_900;

export function staffPrompt({ member, flow }) {
  const { request, size, risk } = flow;
  const details = member.titleOnly ? '(withheld: you receive the title only)' : block(clipBytes(request.details, 6000));
  return [
    `You are consulted as ${member.name} (${member.role}) on one owner requirement, before it is designed. Answer from your specialty only: ${member.lens || 'your role'}.`,
    'This is a single reply. Do not start work, do not dispatch anything, do not ask the owner. If you lack a fact, mark it UNVERIFIED.',
    '',
    `REQUIREMENT TITLE: ${clip(request.title, 600)}`,
    `DETAILS: ${details}`,
    `SIZE: ${size}   RISK FLAGS: ${risk.length ? risk.join(', ') : 'none'}`,
    request.repo ? `TARGET: ${request.repo}` : null,
    '',
    'Reply with exactly these fields, one per line, nothing before or after:',
    'POSITION: <go | change | stop — one sentence from your specialty; say "disagree with <who>: <what>" when you disagree>',
    'EVIDENCE: <facts you checked, with source; mark UNVERIFIED>',
    'SCOPE: <what must be inside and what must stay outside this requirement, from your specialty>',
    'RISK: <the main risk and how it would show>',
    'ALTERNATIVE: <a concrete alternative, or none>',
    'ASK: <one question for the chair, or none>',
    'ACCEPTANCE:',
    '- <an observable result that proves the requirement is met, in Japanese, one line>',
    '- <up to four more, each checkable by a command or by looking at something>',
  ].filter((line) => line !== null).join('\n');
}

function staffDigest(flow, maxBytes = 3200) {
  const rows = (flow.staff ?? []).filter((row) => row.state === 'done');
  if (!rows.length) return '(no staff contribution was returned)';
  const conflicts = detectStaffConflicts(rows);
  const header = conflicts.hasConflict
    ? `[CONFLICT DETECTED: ${[
      conflicts.stopRoles.length ? `stop=${conflicts.stopRoles.join(',')}` : null,
      conflicts.disagreePairs.length ? `disagree=${conflicts.disagreePairs.map((p) => `${p.from}->${p.with ?? 'peer'}`).join(',')}` : null,
    ].filter(Boolean).join('; ')} — resolve the trade-off explicitly; do not adopt all conflicting sides verbatim]`
    : null;
  // Every returned role must be visible: the parser requires a decision for each
  // one. Never spend the whole digest on the first long reply.
  const prefix = header ? `${header}\n` : '';
  const perRole = Math.floor((maxBytes - Buffer.byteLength(prefix) - rows.length + 1) / rows.length);
  const body = rows.map((row) => {
    const ev = String(row.evidence ?? '').trim();
    const ungrounded = isUngroundedEvidence(ev);
    const evLine = ev
      ? `  evidence${ungrounded ? ' [UNGROUNDED]' : ''}: ${ev}`
      : '  evidence: (not provided — verify before adopting)';
    const detail = [
      `- ${row.role}: ${block(row.position)}`,
      evLine,
      row.scope ? `  scope: ${row.scope}` : null,
      row.risk ? `  risk: ${row.risk}` : null,
      row.alternative && !/^none$/i.test(row.alternative) ? `  alternative: ${row.alternative}` : null,
      row.ask && !/^none$/i.test(row.ask) ? `  ask: ${row.ask}` : null,
      ...(row.acceptance ?? []).map((line) => `  acceptance: ${line}`),
    ].filter(Boolean).join('\n');
    if (Buffer.byteLength(detail) <= perRole) return detail;
    const share = Math.floor(perRole / 3);
    return clipBytes([`- ${row.role}: ${clipBytes(block(row.position), share)}`,
      clipBytes(evLine, share), `  risk: ${row.risk || '—'}`].join('\n'), perRole);
  }).join('\n');
  return prefix + body;
}

const designExample = (profiles, roles) => JSON.stringify({
  schema: DESIGN_SCHEMA, summary: '≤600 chars, Japanese',
  staffSynthesis: roles.map(role => ({ role, decision: 'adopted | modified | rejected', rationale: 'trade-off rationale & scope dedupe' })),
  requirements: [{ title: 'the owner\'s words for requirement 0; a new Japanese title for any added one', details: 'what will be true when done (Japanese)',
    acceptance: [{ id: 'a1', text: 'observable result (Japanese, ≤300 bytes)', check: 'one shell command that exits 0 when met (abs paths or cd /abs/dir && ...; no prose/arrows), or "LOOK: <what to inspect>" (≤600 bytes)' }] }],
  packages: [{ id: 'wp1', requirement: 0, title: '対象｜作業', profile: profiles.join(' | '), xhighReason: `only with neon-xhigh: ${XHIGH_REASONS.join(' | ')}`, repo: '/Users/laa/dev/<repo> or null', owns: ['path/**'], after: [],
    purpose: 'why this package exists', completion: 'the done condition', scope: 'inputs, what may and may not be touched',
    verification: 'the checks the session must run before returning', prompt: 'goal, essential context, hard limits, and done checks (ordered steps only for limited seats)' }],
  risks: ['…'], ownerDecisions: [{ title: '日本語', summary: '日本語', options: ['案A', '案B'], recommended: 0, impact: '【必ず社長：本人の物理操作】…' }],
}, null, 1);

function buildAdvisorProfileRuleLine({ profiles, defaultProfile, claudeMaxActive }) {
  if (claudeMaxActive && ['neon-high', 'opus-medium', 'opus-high'].includes(defaultProfile) && profiles.includes('opus-xhigh'))
    return `- "profile" is one of: ${profiles.join(', ')}. Default ${defaultProfile}. Use Neon for orchestration when available. Use Opus 5.6 for all design including 3D and during Google exhaustion. Medium normally, High for hard work, XHigh for Gazania-level work and important 3D. Max is manual only. DS1214 works on eligible subtasks only.`;
  if (profiles.length === 1 && defaultProfile === 'pi-gpt-6.3-astra-high' && profiles[0] === defaultProfile)
    return `- "profile" is one of: ${defaultProfile}. Default ${defaultProfile}. Use an Astra High parent. DS1214 is for attached public workers only. Require evidence of the actual outcome, not just file presence.`;
  const simpleSeat = profiles.includes('hydrogen-high') ? 'hydrogen-high' : (profiles.includes('hydrogen-medium') ? 'hydrogen-medium' : defaultProfile);
  if (profiles.includes('pi-gpt-6.3-astra-high')) {
    const studio = profiles.includes('pi-gpt-6.3-astra-max')
      ? ' Reserve pi-gpt-6.3-astra-max (advisers, Iris design/critique, Astrantia, 3D/video, hard architecture, trading, critical verification) and pi-gpt-6.3-astra-high (worker implementation/debugging/review) for subagents rather than parent packages.'
      : '';
    return `- "profile" is one of: ${profiles.join(', ')}. Default ${defaultProfile}. ALL parent packages (including Astrantia/Iris, design, implementation, trading, security, and orchestration) default to Neon (${defaultProfile} for M; neon-xhigh for L/XL/Astrantia/hard architecture; routed to Pi Neon primary).${studio} Simple chores -> ${simpleSeat}. Leave delegation entirely to each parent. No Claude, other GPT models or Dots auto-routing.`;
  }
  const draftingSeat = defaultProfile;
  const mythosClause = claudeMaxActive
    ? ', mythos-high only when explicitly requested as a manual single-shot adviser on non-confidential high-stakes design/architecture (CVP boundary, no substitute)'
    : '';
  return `- "profile" is one of: ${profiles.join(', ')}. Default ${defaultProfile}. Parent package profiles stay strictly non-DSH and Gemini-only (under temporary Gemini API override use pi-api-neon-high / pi-api-hydrogen-high; otherwise ordinary coding, wiring, UI implementation from an existing spec, verification, ops and large multi-part work -> ${defaultProfile} (default); neon-xhigh ONLY for visual design/Studio/image/motion, genuinely hard optimization or architecture, or when the owner asked for XHigh in words, and such a package must set "xhighReason" to one of ${XHIGH_REASONS.join(', ')} and name it in its title or purpose (the Bridge seat gate moves an unjustified neon-xhigh to ${defaultProfile}); simple/light (docs, ledger, records, settings, renames, small well-specified fixes) -> ${simpleSeat}, Japanese drafting -> ${draftingSeat}${mythosClause}). Implementation parents may spawn child-only SWE-2.1 (swe-high) + DSH (deepseek-flash-high, LAA_DSH_TOOLS_PROFILE=worker, non-private tasks only; never dsh-refuseless, never DSH parents or flow packages, never retired seats).`;
}

// Owner 2026-12-09: a Gemini 4 Neon package is briefed by outcome (goal, owned scope, hard limits,
// observable completion), not by a step list; limited seats keep explicit steps. Built from the
// allowed profiles so a claudeMax=off prompt never names a Claude-subscription id. The Neon
// autonomy line itself is added once by the HQ delegation layer (personal_agent_bridge.mjs).
function buildPackagePromptStyleLine(profiles) {
  const neon = profiles.filter((id) => /^(?:pi-api-)?neon-/.test(id));
  if (!neon.length) return null;
  const limited = profiles.filter((id) => /^(?:hydrogen-|pi-api-hydrogen-)/.test(id));
  return `- Package "prompt" by seat (owner 2026-12-09): for ${neon.join(' / ')} state the goal, owned scope, hard limits (safety, billing and laa-quota-gate, trading, secrets) and the observable completion and checks only; no step-by-step recipe or wording, the concrete design and steps are Neon's.${limited.length ? ` For ${limited.join(' / ')} keep explicit ordered steps.` : ''} Every seat keeps its owned files, acceptance checks and the hand-off slip.`;
}

// Unhobbling (2026-12-10): frontier high-effort models receive goals, reasons, hard boundaries,
// and completion checks without micro-step recipes, effort boosters, reasoning scaffolds, or
// forced sub-agent splits. Built strictly from `profiles` so claudeMax=off never names a
// Claude-subscription id.
function buildUnhobblingRuleLine(profiles) {
  const frontier = profiles.filter((id) => /^(?:(?:pi-api-)?neon-|pi-gpt-6\.3-astra-|mythos-)/.test(id));
  if (!frontier.length) return null;
  return `- Harness unhobbling (${frontier.join(' / ')}): avoid micro-step recipes, effort boosters (IMPORTANT/MUST/CRITICAL), scripted reasoning tags, forced sub-agent splits, or intermediate review loops; state goals, reasons, hard limits, and completion checks, letting seat effort drive rigor.`;
}

export function advisorTask({ flow, config }) {
  const { request, size, risk } = flow;
  const rawProfiles = config.implementation.allowedProfiles;
  const claudeMaxFlag = typeof config?.claudeMax === 'boolean' ? config.claudeMax : claudeMaxEnabledFromFile();
  const profiles = claudeMaxFlag ? rawProfiles : rawProfiles.filter((id) => !isClaudeSubscriptionProfile(id));
  const claudeMaxActive = claudeMaxFlag && (
    profiles.some((id) => isClaudeSubscriptionProfile(id))
    || (config.advisorProfiles ?? []).some((entry) => isClaudeSubscriptionProfile(entry?.profile))
  );
  const defaultProfile = claudeMaxFlag || !isClaudeSubscriptionProfile(config.implementation.defaultProfile)
    ? config.implementation.defaultProfile
    : (profiles.includes('neon-high') ? 'neon-high' : profiles[0]);
  const withOwnerText = Boolean(request.ownerText && request.ownerText !== request.details);
  const build = (parts) => [
    'You are the design adviser for one owner requirement. Produce the design that implementation sessions will be dispatched from. Read what you need (repositories, project rules, existing code) before deciding; do not implement, do not dispatch, do not edit files.',
    '',
    `REQUIREMENT TITLE (the owner's words, keep them as requirement 0's title): ${clip(request.title, 600)}`,
    `DETAILS: ${block(parts.details)}`,
    withOwnerText ? `OWNER TEXT (verbatim): ${parts.ownerText}` : null,
    `SIZE: ${size}   RISK FLAGS: ${risk.length ? risk.join(', ') : 'none'}`,
    request.repo ? `TARGET: ${request.repo}` : null,
    '',
    'STAFF CONTRIBUTIONS (critically evaluate — NEVER rubber-stamp or concatenate staff opinions verbatim; deduplicate overlapping scope and record Adopted / Modified / Rejected with concrete trade-off rationale per returned role in "staffSynthesis"):',
    parts.staff,
    '',
    'RULES',
    `- Split the work into 1–8 packages that can each be given to one implementation session. Each package names the files it owns; two packages never own the same file. Use "after" for real dependencies only.`,
    `- Staff opinion gate: when staff contributions are present, drop duplicates, vague criteria, or scope creep, and emit one distinct "staffSynthesis" entry per returned role (decision: adopted | modified | rejected, concrete trade-off rationale — no hollow "採用"/"OK"). Resolve stop/disagree conflicts explicitly (never mark both opposing sides adopted) and reject or narrow UNVERIFIED/ungrounded claims.`,
    buildAdvisorProfileRuleLine({ profiles, defaultProfile, claudeMaxActive }),
    buildPackagePromptStyleLine(profiles),
    buildUnhobblingRuleLine(profiles),
    '- Every requirement carries 1–12 acceptance items (≤600 bytes each for "check"): an observable result (Japanese) plus "check", which must be EITHER one read-only, deterministic shell command that exits 0 from /Users/laa exactly when the item holds (absolute paths or `cd /abs/dir && ...`; no prose, no expected-output notes, no arrows; assert with `test`, `grep -q`, `!`; runs unattended via `/bin/sh` with a minimal env, no secrets, no SSH agent; use `~/.local/state/laa-app-gate/<app>/<sha>.json` not mutating `laa-app-gate post`, `colab sessions` without `--json`, `/opt/homebrew/bin/python3` for `hq/harness`, `/Users/laa/hq/harness/hermes-python` for `hermes-pi-provider`, `env -u LAA_BRIDGE_STATE_DIR` for Bridge tests, process-scoped `lsof` e.g. `python|hermes` on `:9120`, and staged evidence instead of volatile live disk checks) OR a sentence starting with `LOOK:` describing what a person must inspect (or left empty / null).',
    '- ownerDecisions (2–6 options, one recommended) is ONLY for the four owner-only kinds — marked 【必ず社長：本人の物理操作】, 【必ず社長：本人認証】 (ONLY truly non-delegable auth: hardware security key, biometric without password fallback, KYC/ID, voice call, 1Password 30-day master password, personal-vault-only; NEVER passkeys/login/TOTP/mail/iPhone SMS or push solvable via 1Password Agents, laa-mail-code, or laa-phone), 【必ず社長：実口座の売買開始】 or 【必ず社長：最終採用】 — or for a new billing/contract/external publish/irreversible deletion action marked with its kind (e.g. 【必ず社長：課金】, 【必ず社長：契約】, 【必ず社長：公開】, 【必ず社長：削除】). Every other choice (design, technical or audio-source selection, parameters, verification start, implementation approach) you must decide yourself from the staff contributions and best practice and record under risks or in the package prompt; do not raise it in ownerDecisions.',
    '- Trading: never design order placement, modification or live-account switches. Secrets: never put one in a prompt.',
    '',
    `End your reply with exactly one fenced json block of schema ${DESIGN_SCHEMA}, shaped like this:`,
    '```json',
    designExample(profiles, (flow.staff ?? []).filter(row => row.state === 'done').map(row => row.role)),
    '```',
  ].filter((line) => line !== null).join('\n');
  let parts = { details: clipBytes(request.details, 4500), ownerText: withOwnerText ? clipBytes(request.ownerText, 2000) : '', staff: staffDigest(flow) };
  let prompt = build(parts);
  // The rules and the schema example are the contract: when the request, the owner's text and the
  // staff digest together overflow the budget, shrink those three proportionally instead of
  // letting the final clip cut the example and its closing fence.
  const over = Buffer.byteLength(prompt) - PROMPT_BYTES;
  if (over > 0) {
    const sizes = Object.fromEntries(Object.entries(parts).map(([key, value]) => [key, Buffer.byteLength(value)]));
    const total = sizes.details + sizes.ownerText + sizes.staff;
    const keep = Math.max(0, total - over - 64) / Math.max(1, total);
    parts = Object.fromEntries(Object.entries(parts).map(([key, value]) => {
      const budget = Math.floor(sizes[key] * keep);
      return [key, key === 'staff' ? staffDigest(flow, budget) : clipBytes(value, budget)];
    }));
    prompt = build(parts);
  }
  return {
    purpose: 'Design one owner requirement: requirements with acceptance criteria and implementation packages.',
    completion: `The reply ends with one valid ${DESIGN_SCHEMA} JSON block. Nothing is implemented or dispatched.`,
    scope: 'Read-only investigation of the target. No file edits, no sessions, no messages to the owner.',
    returnTo: 'The Bridge requirement flow (it parses the JSON block).',
    prompt: clipBytes(prompt, PROMPT_BYTES),
  };
}

// Sent once when the adviser's reply could not be parsed.
export function advisorRepair(error, staffRoles = []) {
  const code = String(error ?? '');
  let hint = '';
  if (code === 'staff_synthesis_required' || code.startsWith('staff_synthesis_missing_roles:') || code.startsWith('staff_synthesis_duplicate_role:')) {
    hint = ' Emit exactly one distinct staffSynthesis entry per returned role with decision (adopted | modified | rejected) and a concrete trade-off rationale.';
  } else if (code.startsWith('staff_synthesis_rationale_shallow:')) {
    hint = ' Replace hollow rubber-stamp rationales ("採用"/"OK") with concrete trade-off, scope, or deduplication reasoning.';
  } else if (code === 'staff_synthesis_conflict_unresolved') {
    hint = ' Staff positions conflicted (stop/disagree): decide the trade-off and mark at least one opposing role modified or rejected with rationale instead of adopting every conflicting side.';
  } else if (code.startsWith('staff_synthesis_ungrounded_adoption:')) {
    hint = ' That role gave UNVERIFIED/ungrounded evidence: reject unverified claims or mark modified with a concrete verification step / caveat in rationale.';
  } else if (code.includes('_acceptance_vague:')) {
    hint = ' Replace vague acceptance text (e.g. "問題なく動作する"/"適切に対応する") with a concrete, observable, testable result and shell check or LOOK: instruction.';
  } else if (code.includes('_acceptance_duplicate:')) {
    hint = ' Deduplicate overlapping acceptance items within the same requirement instead of concatenating staff bullets.';
  } else if (code === 'requirements_count_invalid' || code === 'design_block_missing') {
    hint = ` Use a \`\`\`json fence containing schema ${DESIGN_SCHEMA} with requirements: [{title, details, acceptance:[{id, text, check}]}] (1–6 requirement objects). Do not put acceptance items directly under requirements; when there is one requirement, wrap its acceptance list in that single object.`;
  } else if (code.startsWith('package_') || code === 'packages_count_invalid') {
    hint = ' Each packages[] item needs id, requirement (integer index into requirements), title, profile, repo, owns (array of paths), after, purpose, completion, scope, and prompt.';
  }
  const required = staffRoles.length ? ` Required staffSynthesis roles (one each): ${staffRoles.join(', ')}.` : '';
  return `Your reply could not be used: ${error}.${hint}${required} Reply again with exactly one fenced json block of schema ${DESIGN_SCHEMA} as specified in the task, and nothing after it.`;
}

// The brief of one implementation session: task, inputs, owned files, done
// condition, verification and return format (hq/tools/PERSONAL-AGENT.md fields).
export function packageTask({ pkg, design, requirement, decisions = [], knownFailures = [], candidates = [], config = null, claudeMax }) {
  const claudeMaxActive = typeof claudeMax === 'boolean'
    ? claudeMax
    : (typeof config?.claudeMax === 'boolean' ? config.claudeMax : claudeMaxEnabledFromFile());
  const acceptance = (requirement?.acceptance ?? []).map((item) => `- ${item.id}: ${item.text}${item.check ? ` — check: ${item.check}` : ''}`).join('\n');
  const answered = decisions.filter((item) => item.answer).map((item) => `- ${item.title}: ${item.answer}`).join('\n');
  const knownBlock = formatKnownFailures(knownFailures);
  const synthesisLines = (Array.isArray(design?.staffSynthesis) ? design.staffSynthesis : [])
    .map((entry) => `- ${entry.role} [${entry.decision}]: ${clip(entry.rationale, 200)}`)
    .join('\n');
  const prompt = [
    `TASK: ${pkg.title}`,
    block(pkg.prompt),
    '',
    'INPUTS',
    `- Requirement: ${clip(requirement?.title ?? '', 600)}`,
    design?.summary ? `- Design summary: ${design.summary}` : null,
    synthesisLines ? `- Staff triage (follow Adopted/Modified; do NOT re-introduce Rejected scope):\n${synthesisLines}` : null,
    pkg.repo ? `- Repository: ${pkg.repo} (use this absolute path; the working directory is /Users/laa)` : null,
    pkg.after?.length ? `- ${candidates.length ? 'Dependencies' : 'Depends on packages already verified'}: ${pkg.after.join(', ')}` : null,
    candidates.length ? `- Isolated inputs (not verified delivery): ${candidates.map(({ id, hash }) => `${id}@${hash}`).join(', ')}. Confirm each exact artifact before integrating. Check every acceptance item and surface against the final result.` : null,
    answered ? `- Decisions already made:\n${answered}` : null,
    knownBlock ? `\n${knownBlock}` : null,
    '',
    'OWNED FILES (edit nothing else; if another file must change, make the smallest edit and say so in CHANGED)',
    ...(pkg.owns?.length ? pkg.owns.map((path) => `- ${path}`) : ['- (none named: stay inside the task\'s target)']),
    '',
    `DONE CONDITION: ${block(pkg.completion)}`,
    acceptance ? `ACCEPTANCE ITEMS THIS WORK IS CHECKED AGAINST\n${acceptance}` : null,
    `VERIFICATION YOU MUST RUN BEFORE RETURNING: ${block(pkg.verification || 'Run the acceptance checks you can run and state each outcome.')}`,
    '',
    'SEAT & DISPATCH POLICY (enforced by laa-quota-gate)',
    '- Work directly when you can; spawn subagents only when independent context, capability, or selective review justifies the split.',
    claudeMaxActive
      ? '- Resolve child seats via `hq/harness/models.py --resolve <role>` and verify live headroom with `laa-quota-gate` before spawning (enforce Rule G and active concurrency caps; never spawn forbidden parent seats or retired providers). Read back provider, model, and effort of every start.'
      : '- Resolve child seats via `hq/harness/models.py --resolve <role>` and verify live headroom with `laa-quota-gate` before spawning (standing Antigravity / allowed pool seats only; never spawn forbidden parent seats or retired providers). Read back provider, model, and effort of every start.',
    claudeMaxActive && typeof pkg.profile === 'string' && pkg.profile.startsWith('mythos-') ? '- CVP boundary (manual advisory seat): content is retained and monitored (no secrets, personal/private data or out-of-scope Brain); quota closed = stop and report without switching model; pixels come from Studio/Astrantia routes and the real export is inspected.' : null,
    '',
    'RETURN FORMAT — end your last message with the Work PROTOCOL Handoff Slip (RESULT / REQUEST / CHANGED / VERIFIED / RESIDUAL / NEEDS_OWNER / MEMORY, plus optional ARTIFACTS / FRICTION). RESULT is your claim; Monet/Reviewer verifies CHANGED and VERIFIED against the real thing.',
  ].filter((line) => line !== null).join('\n');
  return {
    purpose: clipBytes(pkg.purpose, FIELD_BYTES), completion: clipBytes(pkg.completion, FIELD_BYTES), scope: clipBytes(pkg.scope, FIELD_BYTES),
    returnTo: 'Monet through the Bridge inbox: finish your turn with the hand-off slip; do not message the owner.',
    prompt: clipBytes(prompt, PROMPT_BYTES),
  };
}

// The design used when no adviser is consulted (size S without a risk flag):
// critically filters, deduplicates, checks evidence/conflicts, and records explicit
// staffSynthesis instead of concatenating every staff bullet verbatim.
export function synthesizeDesign({ flow, config }) {
  const doneStaff = (flow.staff ?? []).filter((row) => row.state === 'done');
  const conflicts = detectStaffConflicts(doneStaff);
  const keptBullets = [];
  const staffSynthesis = [];
  const riskNotes = [];
  const rawRisks = [];
  const synthesizedNotes = [];

  const pushRisk = (role, text) => {
    const clean = String(text ?? '').trim();
    if (!clean || /^(none|なし)$/i.test(clean)) return;
    if (rawRisks.some((prev) => isNearDuplicateText(prev, clean))) return;
    if (riskNotes.length < 8) {
      rawRisks.push(clean);
      riskNotes.push(clip(`${role}: ${clean}`, 300));
    }
  };

  for (const row of doneStaff) {
    const rawBullets = Array.isArray(row.acceptance) ? row.acceptance : [];
    const pos = String(row.position ?? '').trim();
    const isStop = /^stop\b/i.test(pos);
    const hasDisagree = /\bdisagree\b/i.test(pos);
    const ungrounded = isUngroundedEvidence(row.evidence);
    let keptForRole = 0;
    let droppedDup = 0;
    let droppedVague = 0;
    let droppedUngrounded = 0;

    for (const raw of rawBullets) {
      const text = String(raw ?? '').trim();
      if (!text) continue;
      if (isVagueAcceptance(text) || [...text].length < 4) {
        droppedVague += 1;
        continue;
      }
      // Do not import new acceptance criteria verbatim from an ungrounded/speculative
      // proposal or a pure stop-only objection when the role provided no verified facts.
      if (ungrounded) {
        droppedUngrounded += 1;
        continue;
      }
      const isDup = keptBullets.some((prev) => isNearDuplicateText(prev, text));
      if (isDup) {
        droppedDup += 1;
        continue;
      }
      if (keptBullets.length < 12) {
        keptBullets.push(text);
        keptForRole += 1;
      } else {
        droppedDup += 1;
      }
    }

    pushRisk(row.role, row.risk);
    if (isStop) pushRisk(row.role, `stop concern (${clip(pos, 140)})`);
    if (hasDisagree) pushRisk(row.role, `conflict (${clip(pos, 140)})`);
    if (ungrounded) pushRisk(row.role, `unverified evidence (${clip(String(row.evidence ?? '').trim(), 120)})`);

    let decision = 'adopted';
    const reasons = [];
    if (isStop) {
      decision = keptForRole > 0 ? 'modified' : 'rejected';
      reasons.push(keptForRole > 0
        ? `constrained scope with ${keptForRole} guardrail item(s) and logged stop concern to risks (${clip(pos, 100)})`
        : `stop concern logged to risks (${clip(pos, 120)})`);
      if (droppedDup) reasons.push(`deduplicated ${droppedDup}`);
      if (droppedVague) reasons.push(`filtered ${droppedVague} vague`);
      if (droppedUngrounded) reasons.push(`dropped ${droppedUngrounded} ungrounded item(s)`);
    } else if (ungrounded) {
      decision = 'rejected';
      reasons.push(`ungrounded/unverified evidence (${clip(String(row.evidence ?? '').trim(), 80)})`);
      if (droppedUngrounded) reasons.push(`dropped ${droppedUngrounded} unverified item(s)`);
      if (droppedVague) reasons.push(`filtered ${droppedVague} vague`);
    } else if (keptForRole === 0 && rawBullets.length > 0) {
      decision = 'rejected';
      if (droppedDup) reasons.push(`${droppedDup} duplicate acceptance item(s) dropped`);
      if (droppedVague) reasons.push(`${droppedVague} vague/non-observable item(s) dropped`);
    } else if (hasDisagree || droppedDup > 0 || droppedVague > 0) {
      decision = 'modified';
      if (hasDisagree) reasons.push(`resolved disagreement (${clip(pos, 100)})`);
      if (keptForRole > 0) reasons.push(`kept ${keptForRole} checkable item(s)`);
      if (droppedDup) reasons.push(`deduplicated ${droppedDup}`);
      if (droppedVague) reasons.push(`filtered ${droppedVague} vague`);
    } else if (conflicts.hasConflict && conflicts.conflictRoles.includes(String(row.role ?? '').toLowerCase())) {
      decision = 'modified';
      reasons.push(keptForRole > 0
        ? `reconciled conflict; kept ${keptForRole} verifiable item(s) within narrow scope`
        : 'reconciled conflict without expanding scope');
    } else {
      reasons.push(keptForRole > 0 ? `adopted ${keptForRole} concrete acceptance item(s)` : 'adopted scope/risk input without expanding scope');
    }

    const rationale = clip(reasons.join('; '), 300);
    staffSynthesis.push({ role: row.role, decision, rationale });
    if (decision !== 'rejected') {
      const detail = [row.scope, row.risk].filter((v) => v && !/^(none|なし)$/i.test(String(v).trim())).join(' / ');
      if (detail) synthesizedNotes.push(`- ${row.role} [${decision}]: ${clip(detail, 260)}`);
    } else {
      synthesizedNotes.push(`- ${row.role} [rejected]: ${clip(rationale, 220)}`);
    }
  }

  const acceptance = (keptBullets.length ? keptBullets : ['依頼した結果が実物で確認できる']).map((text, index) => ({ id: `a${index + 1}`, text, check: null }));
  const notes = synthesizedNotes.join('\n');
  const { request } = flow;
  return {
    schema: DESIGN_SCHEMA, summary: clip(request.title, 600),
    requirements: [{ title: request.title, details: request.details ?? null, acceptance }],
    packages: [{ id: 'wp1', requirement: 0, title: clip(request.title, 60), profile: config.implementation.defaultProfile, requestedProfile: null,
      repo: request.repo ?? null, owns: [], after: [],
      purpose: clip(request.title, 600), completion: 'Every acceptance item listed in the brief is met and checked.',
      scope: 'Only what the requirement names. Stop and report in NEEDS_OWNER if it needs money, a contract, deletion, publishing or the owner\'s own operation.',
      verification: '', prompt: clipBytes([request.details || request.title, notes ? `\nFiltered staff synthesis:\n${notes}` : ''].join(''), 6000) }],
    risks: riskNotes, ownerDecisions: [], staffSynthesis,
  };
}

export function reworkPrompt({ followup, knownFailures = [] }) {
  const base = String(followup ?? '').trim();
  const knownBlock = formatKnownFailures(knownFailures);
  if (!knownBlock) return base;
  return base ? `${base}\n\n${knownBlock}` : knownBlock;
}

// The bounded contract of one verification turn: evidence in, verdict JSON out.
export function verifyPrompt({ event, packet, multiStage = null }) {
  const acceptance = (packet.acceptance ?? []).map((item) => `- ${item.id} [${item.status}]: ${item.text}${item.check ? ` — check: ${item.check}` : ''}`).join('\n');
  const subject = event.kind.startsWith('session.') ? [
    `SESSION: ${packet.session?.id ?? event.sessionId} "${clip(packet.title, 120)}" phase=${packet.session?.phase ?? packet.phase ?? '?'} origin=${event.origin ?? '?'}`,
    packet.requirement ? `REQUIREMENT: ${packet.requirement.id} ${clip(packet.requirement.title, 300)}` : 'REQUIREMENT: (none linked)',
    packet.package ? `PACKAGE: ${packet.package.id} — done condition: ${clip(packet.package.completion, 600)} — rework so far: ${packet.package.rework}` : null,
    packet.integrationTarget ? `CANDIDATE: ${packet.integrationTarget} handles integration. For an independently checked isolated candidate only, use {"verdict":"candidate_ready","note":"<Japanese>","stages":{...}}. No acceptance or report. Supply all three stages, including observed stage2 evidence with the candidate hash first. This is not final verification.` : null,
    packet.candidateInputs?.length ? `INTEGRATION: Verify actual integration and every acceptance item and surface. Include each exact input identifier in stages.stage2.checkedItems: ${packet.candidateInputs.map(({ id, hash }) => `${id}@${hash}`).join(', ')}. No candidate-only verdict for final delivery.` : null,
    packet.verification?.state === 'sibling_scope'
      ? 'GATE NOTE (sibling_scope): Other packages of this requirement are still open, so mechanical failures on requirement-wide checks may belong to sibling packages. Judge this package against its own completion condition rather than failing it for sibling items.'
      : null,
    acceptance ? `ACCEPTANCE\n${acceptance}` : null,
    `HAND-OFF SLIP (${packet.slipPresent ? `claims ${packet.claimedResult}` : 'missing'})`,
    ...Object.entries(packet.slip ?? {}).map(([key, value]) => `${key}: ${block(value)}`),
    packet.unavailable ? `LAST MESSAGE: unavailable (${packet.unavailable}) — read it with the session tools before deciding.` : `LAST MESSAGE (${packet.lastMessageChars} chars, tail):\n${block(packet.lastMessage)}`,
  ] : [
    `SUBJECT: ${clip(packet.title, 200)}`,
    `FACTS: ${JSON.stringify(Object.fromEntries(Object.entries(packet).filter(([key]) => !['title'].includes(key)))).slice(0, 2500)}`,
  ];
  const stageBlock = multiStage?.enabled ? formatMultiStageGuidance(multiStage) : null;
  return [
    `You are Monet verifying one inbox event (${event.id}, ${event.kind}). Decide from evidence, not from the session's claim.`,
    'Verification scope: obtain primary evidence cleanly within the job budget by batching read-only checks. Allowed: run acceptance checks, read changed files/diffs, inspect this session\'s conversation. Forbidden: laa-orchestrate mark, service control, anything outside this event\'s session or requirement, placing or changing orders.',
    '',
    ...subject.filter((line) => line !== null),
    ...(stageBlock ? ['', stageBlock] : []),
    '',
    'Answer by running exactly one command with a JSON file:',
    `  laa-bridge monet ack ${event.id} --verdict-file <path>`,
    'VERDICT JSON',
    `{"verdict": "verified | rework | needs_owner${packet.integrationTarget ? ' | candidate_ready' : ''}${packet.packageCheckFor || packet.reviewRecheckFor ? '' : ' | not_mine | noted'}",`,
    ' "acceptance": [{"id": "a1", "status": "passed | failed", "note": "一行・200字以内"}],',
    ' "note": "一行・200字以内・日本語（改行不可・要件の確認メモになる）",',
    ' "followup": "rework の時だけ: セッションへ送る具体的な直し（English可・6000 UTF-8 bytes以内）",',
    ' "residualDisposition": [{"item": "残件(300 UTF-8 bytes以内)", "action": "finding | requirement | rework | decision | drop", "ref": "任意(200 UTF-8 bytes以内)"}],',
    ' "decision": {"title": "…", "summary": "…", "options": ["…", "…"], "recommended": 0, "impact": "【必ず社長：本人の物理操作】… / 【必ず社長：本人認証】… / 【必ず社長：実口座の売買開始】… / 【必ず社長：最終採用】… / 【必ず社長：課金】…"},',
    ' "report": {"result": "…", "verification": "…", "residual": "…"}}',
    '- Field limits: "note" and each "acceptance[].note" must be single-line and <=200 chars (no newlines); each "stages.stage1/2/3" text field (evidence/command/note/basis) must be <=600 UTF-8 bytes (~200 Japanese chars); "residualDisposition[].action" must be one of finding|requirement|rework|decision|drop.',
    '- verified: every acceptance item is listed as passed and you checked CHANGED/VERIFIED against the real thing. "note" is required.',
    '- rework: something concrete is wrong or unchecked; "followup" is required. After the rework limit the Bridge raises a 【任せられる】 decision instead.',
    '- needs_owner: ONLY for the four owner-only kinds — marked 【必ず社長：本人の物理操作】, 【必ず社長：本人認証】, 【必ず社長：実口座の売買開始】 or 【必ず社長：最終採用】 — or for a new billing/contract/external publish/irreversible deletion action marked with its kind; "decision" is required. For every other choice (design, technical or audio-source selection, parameters, verification start, implementation approach), decide yourself and choose verified or rework instead of raising a board item.',
    packet.packageCheckFor ? '- This is a package recheck. Note-only verdicts do not resolve it.'
      : packet.reviewRecheckFor ? '- This is a review recheck for an awaiting_review session previously closed as noted. Resolve it with verified, rework, or needs_owner.'
      : '- not_mine / noted: nothing to verify (not a requirement of yours, or information only).',
  ].join('\n');
}
