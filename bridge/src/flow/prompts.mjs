// The fixed texts the requirement flow sends to models. AI-to-AI text is
// English and structured (hq/tools/AI-OPERATING-MODEL.md); what reaches the
// owner — requirement titles, acceptance items, decision options, report lines —
// stays Japanese. Every template is a pure function of the flow record, so a
// retried step sends byte-identical text and the session layer's request
// digest recognises it as the same request.

import { DESIGN_SCHEMA } from './parse.mjs';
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

function staffDigest(flow) {
  const rows = (flow.staff ?? []).filter((row) => row.state === 'done');
  if (!rows.length) return '(no staff contribution was returned)';
  return rows.map((row) => [
    `- ${row.role}: ${block(row.position)}`,
    row.scope ? `  scope: ${row.scope}` : null,
    row.risk ? `  risk: ${row.risk}` : null,
    row.alternative && !/^none$/i.test(row.alternative) ? `  alternative: ${row.alternative}` : null,
    row.ask && !/^none$/i.test(row.ask) ? `  ask: ${row.ask}` : null,
    ...(row.acceptance ?? []).map((line) => `  acceptance: ${line}`),
  ].filter(Boolean).join('\n')).join('\n');
}

const designExample = (profiles) => JSON.stringify({
  schema: DESIGN_SCHEMA, summary: '≤600 chars, Japanese',
  staffSynthesis: [{ role: 'cto', decision: 'adopted | modified | rejected', rationale: 'trade-off rationale & scope dedupe' }],
  requirements: [{ title: 'the owner\'s words for requirement 0; a new Japanese title for any added one', details: 'what will be true when done (Japanese)',
    acceptance: [{ id: 'a1', text: 'observable result (Japanese, ≤300 bytes)', check: 'one shell command that exits 0 when met (abs paths or cd /abs/dir && ...; no prose/arrows), or "LOOK: <what to inspect>" (≤600 bytes)' }] }],
  packages: [{ id: 'wp1', requirement: 0, title: '対象｜作業', profile: profiles.join(' | '), xhighReason: `only with neon-xhigh: ${XHIGH_REASONS.join(' | ')}`, repo: '/Users/laa/dev/<repo> or null', owns: ['path/**'], after: [],
    purpose: 'why this package exists', completion: 'the done condition', scope: 'inputs, what may and may not be touched',
    verification: 'the checks the session must run before returning', prompt: 'the full task for the implementation session' }],
  risks: ['…'], ownerDecisions: [{ title: '日本語', summary: '日本語', options: ['案A', '案B'], recommended: 0, impact: '【必ず社長：本人の物理操作】…' }],
}, null, 1);

function buildAdvisorProfileRuleLine({ profiles, defaultProfile, claudeMaxActive }) {
  if (claudeMaxActive) {
    return `- "profile" is one of: ${profiles.join(', ')}. Default ${defaultProfile}. Parent package profiles stay strictly non-DSH (under temporary Gemini API override use pi-api-neon-high / pi-api-hydrogen-high; otherwise ordinary coding, wiring, UI implementation from an existing spec, verification, ops and large multi-part work -> neon-high (default); neon-xhigh ONLY for visual design/Studio/image/motion, genuinely hard optimization or architecture, or when the owner asked for XHigh in words, and such a package must set "xhighReason" to one of ${XHIGH_REASONS.join(', ')} and name it in its title or purpose (the Bridge seat gate moves an unjustified neon-xhigh to neon-high); heavy Claude-side architecture/implementation -> opus-max (via laa-quota-gate); simple/light (docs, ledger, records, settings, renames, small well-specified fixes) -> agy-opus-medium, agy-opus-high when the task needs care (always the agy-opus-* id, never opus-*: laa-quota-gate substitutes opus-medium / opus-high only when Antigravity 3p is closed, Hydrogen only when both are closed), Japanese drafting -> hydrogen-high, mythos-high only when the design states why the package is non-confidential hard design or important design direction (manual seat, CVP boundary, no substitute)). Implementation parents may spawn child-only SWE-2.1 (swe-high) + DSH (deepseek-flash-high, LAA_DSH_TOOLS_PROFILE=worker, non-private tasks only; never dsh-refuseless, never DSH parents or flow packages, never retired seats).`;
  }
  const hasAgyOpus = profiles.includes('agy-opus-medium') || profiles.includes('agy-opus-high');
  const simpleSeat = profiles.includes('agy-opus-medium')
    ? 'agy-opus-medium'
    : (profiles.includes('hydrogen-high') ? 'hydrogen-high' : defaultProfile);
  const careSeat = profiles.includes('agy-opus-high')
    ? 'agy-opus-high'
    : (profiles.includes('neon-high') ? 'neon-high' : defaultProfile);
  const draftingSeat = profiles.includes('hydrogen-high')
    ? 'hydrogen-high'
    : (profiles.includes('hydrogen-medium') ? 'hydrogen-medium' : defaultProfile);
  const simpleClause = hasAgyOpus
    ? `simple/light (docs, ledger, records, settings, renames, small well-specified fixes) -> ${simpleSeat}, ${careSeat} when the task needs care (laa-quota-gate substitutes Hydrogen when Antigravity 3p is closed)`
    : `simple/light (docs, ledger, records, settings, renames, small well-specified fixes) -> ${simpleSeat}, ${careSeat} when the task needs care`;
  return `- "profile" is one of: ${profiles.join(', ')}. Default ${defaultProfile}. Parent package profiles stay strictly non-DSH (under temporary Gemini API override use pi-api-neon-high / pi-api-hydrogen-high; otherwise ordinary coding, wiring, UI implementation from an existing spec, verification, ops and large multi-part work -> ${defaultProfile} (default); neon-xhigh ONLY for visual design/Studio/image/motion, genuinely hard optimization or architecture, or when the owner asked for XHigh in words, and such a package must set "xhighReason" to one of ${XHIGH_REASONS.join(', ')} and name it in its title or purpose (the Bridge seat gate moves an unjustified neon-xhigh to ${defaultProfile}); ${simpleClause}, Japanese drafting -> ${draftingSeat}). Implementation parents may spawn child-only SWE-2.1 (swe-high) + DSH (deepseek-flash-high, LAA_DSH_TOOLS_PROFILE=worker, non-private tasks only; never dsh-refuseless, never DSH parents or flow packages, never retired seats).`;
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
  const prompt = [
    'You are the design adviser for one owner requirement. Produce the design that implementation sessions will be dispatched from. Read what you need (repositories, project rules, existing code) before deciding; do not implement, do not dispatch, do not edit files.',
    '',
    `REQUIREMENT TITLE (the owner's words, keep them as requirement 0's title): ${clip(request.title, 600)}`,
    `DETAILS: ${block(clipBytes(request.details, 4500))}`,
    request.ownerText && request.ownerText !== request.details ? `OWNER TEXT (verbatim): ${clipBytes(request.ownerText, 2000)}` : null,
    `SIZE: ${size}   RISK FLAGS: ${risk.length ? risk.join(', ') : 'none'}`,
    request.repo ? `TARGET: ${request.repo}` : null,
    '',
    'STAFF CONTRIBUTIONS (critically evaluate — NEVER rubber-stamp or concatenate staff opinions verbatim; deduplicate overlapping scope and record Adopted / Modified / Rejected with concrete trade-off rationale per returned role in "staffSynthesis"):',
    clipBytes(staffDigest(flow), 3200),
    '',
    'RULES',
    `- Split the work into 1–8 packages that can each be given to one implementation session. Each package names the files it owns; two packages never own the same file. Use "after" for real dependencies only.`,
    `- Staff opinion gate: when staff contributions are present, critically weigh each role's position/scope/risk/acceptance, drop duplicates or unrequested scope creep, and emit one "staffSynthesis" entry per returned role (decision: adopted | modified | rejected, rationale: concrete trade-off). Never concatenate staff bullets raw.`,
    buildAdvisorProfileRuleLine({ profiles, defaultProfile, claudeMaxActive }),
    '- Every requirement carries 1–12 acceptance items (≤600 bytes each for "check"): an observable result (Japanese) plus "check", which must be EITHER one shell command that exits 0 from /Users/laa exactly when the item holds (absolute paths or `cd /abs/dir && ...`; no prose, no expected-output notes, no arrows; assert with `test`, `grep -q`, `!`; runs unattended via `/bin/sh` with a minimal env, no secrets, no SSH agent) OR a sentence starting with `LOOK:` describing what a person must inspect (or left empty / null).',
    '- ownerDecisions (2–6 options, one recommended) is ONLY for the four owner-only kinds — marked 【必ず社長：本人の物理操作】, 【必ず社長：本人認証】, 【必ず社長：実口座の売買開始】 or 【必ず社長：最終採用】 — or for a new billing/contract/external publish/irreversible deletion action marked with its kind (e.g. 【必ず社長：課金】, 【必ず社長：契約】, 【必ず社長：公開】, 【必ず社長：削除】). Every other choice (design, technical or audio-source selection, parameters, verification start, implementation approach) you must decide yourself from the staff contributions and best practice and record under risks or in the package prompt; do not raise it in ownerDecisions.',
    '- Trading: never design order placement, modification or live-account switches. Secrets: never put one in a prompt.',
    '',
    `End your reply with exactly one fenced json block of schema ${DESIGN_SCHEMA}, shaped like this:`,
    '```json',
    designExample(profiles),
    '```',
  ].filter((line) => line !== null).join('\n');
  return {
    purpose: 'Design one owner requirement: requirements with acceptance criteria and implementation packages.',
    completion: `The reply ends with one valid ${DESIGN_SCHEMA} JSON block. Nothing is implemented or dispatched.`,
    scope: 'Read-only investigation of the target. No file edits, no sessions, no messages to the owner.',
    returnTo: 'The Bridge requirement flow (it parses the JSON block).',
    prompt: clipBytes(prompt, PROMPT_BYTES),
  };
}

// Sent once when the adviser's reply could not be parsed.
export function advisorRepair(error) {
  return `Your reply could not be used: ${error}. Reply again with exactly one fenced json block of schema ${DESIGN_SCHEMA} as specified in the task, and nothing after it.`;
}

// The brief of one implementation session: task, inputs, owned files, done
// condition, verification and return format (hq/tools/PERSONAL-AGENT.md fields).
export function packageTask({ pkg, design, requirement, decisions = [], knownFailures = [], config = null, claudeMax }) {
  const claudeMaxActive = typeof claudeMax === 'boolean'
    ? claudeMax
    : (typeof config?.claudeMax === 'boolean' ? config.claudeMax : claudeMaxEnabledFromFile());
  const acceptance = (requirement?.acceptance ?? []).map((item) => `- ${item.id}: ${item.text}${item.check ? ` — check: ${item.check}` : ''}`).join('\n');
  const answered = decisions.filter((item) => item.answer).map((item) => `- ${item.title}: ${item.answer}`).join('\n');
  const knownBlock = formatKnownFailures(knownFailures);
  const prompt = [
    `TASK: ${pkg.title}`,
    block(pkg.prompt),
    '',
    'INPUTS',
    `- Requirement: ${clip(requirement?.title ?? '', 600)}`,
    design?.summary ? `- Design summary: ${design.summary}` : null,
    pkg.repo ? `- Repository: ${pkg.repo} (use this absolute path; the working directory is /Users/laa)` : null,
    pkg.after?.length ? `- Depends on packages already verified: ${pkg.after.join(', ')}` : null,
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
    'SESSION MODEL RULES (R1-R4, owner 2026-11-29; 2026-11-30 directive)',
    '- R1 / Child-only DSH: Parent Sessions and flow packages stay strictly non-DSH (never DeepSeek or dsh-refuseless). Implementation parents may spawn child-only DSH (deepseek-flash-high, opencode-go, LAA_DSH_TOOLS_PROFILE=worker, non-private tasks only); never dsh-refuseless for children.',
    '- R2: Neon/Hydrogen Sessions run on Antigravity subscription, or on Pi(API) (pi-api-neon-high / pi-api-hydrogen-high) only while owner temporary Gemini API override is active.',
    claudeMaxActive
      ? '- R3: Seat by difficulty with effort stated; fallback Claude <-> Google only (or Pi(API) when override active), never DeepSeek parent.'
      : '- R3: Seat by difficulty with effort stated; Antigravity (Neon/Hydrogen/3p) only (or Pi(API) when all subscriptions are exhausted or override active), never DeepSeek parent.',
    claudeMaxActive
      ? '- R4 / J57 (dec_329268062cd96875): Until 2026-12-08 PT (2026-12-09 17:00 JST), at most one SWE-2.1 child per Session (P0 priority, default High, global cap 2, overflow to Hydrogen/Antigravity 3p). After 2026-12-08 PT, mandatory SWE-2.1 retires (0 auto SWE-2.1): children default to Opus Medium (agy-opus-medium -> opus-medium -> Hydrogen via laa-quota-gate under Neon parents; opus-medium under Claude parents, Rule G), High only for hard subtasks, Neon XHigh for design ($0/day; Devin Pro manual-only through 12-27 then Free 12-28). Read back provider, model, effort of every start.'
      : '- R4 / J57 (dec_329268062cd96875): Until 2026-12-08 PT (2026-12-09 17:00 JST), at most one SWE-2.1 child per Session (P0 priority, default High, global cap 2, overflow to Hydrogen/Antigravity 3p). After 2026-12-08 PT, mandatory SWE-2.1 retires (0 auto SWE-2.1): children default to Antigravity 3p Opus Medium (agy-opus-medium -> hydrogen-high via laa-quota-gate), High (agy-opus-high -> neon-high) only for hard subtasks, Neon XHigh for design ($0/day; Devin Pro manual-only through 12-27 then Free 12-28). Read back provider, model, effort of every start.',
    claudeMaxActive && typeof pkg.profile === 'string' && pkg.profile.startsWith('mythos-') ? '- Mythos (CVP boundary): content is retained and monitored (no secrets, personal/private data or out-of-scope Brain); quota closed = stop and report without switching model; pixels come from Studio/Astrantia routes and the real export is inspected.' : null,
    '',
    'RETURN FORMAT — end your last message with this hand-off slip (hq/roles/PROTOCOL.md). RESULT is your claim; Monet verifies CHANGED and VERIFIED against the real thing.',
    'RESULT: done | partial | blocked',
    'CHANGED: <path or artifact — sha or version>',
    'VERIFIED: <check — command or observation — outcome; NOT RUN if not run>',
    'RESIDUAL: <what remains and the next step>',
    'NEEDS_OWNER: <class — question — options — recommended, or none>',
  ].filter((line) => line !== null).join('\n');
  return {
    purpose: clipBytes(pkg.purpose, FIELD_BYTES), completion: clipBytes(pkg.completion, FIELD_BYTES), scope: clipBytes(pkg.scope, FIELD_BYTES),
    returnTo: 'Monet through the Bridge inbox: finish your turn with the hand-off slip; do not message the owner.',
    prompt: clipBytes(prompt, PROMPT_BYTES),
  };
}

const VAGUE_ACCEPTANCE_RE = /^(?:問題なく動作する|適切に対応する|良い感じに仕上げる|正常に動く|うまく動く|ちゃんと動く|確認済み|完了している)[。.]?$/u;
const normBullet = (value) => String(value ?? '').normalize('NFKC').replace(/[\s「」『』・、。,:：()（）\[\]—\-]/gu, '').toLowerCase();

// The design used when no adviser is consulted (size S without a risk flag):
// critically filters, deduplicates, and records explicit staffSynthesis instead of
// concatenating every staff bullet verbatim.
export function synthesizeDesign({ flow, config }) {
  const doneStaff = (flow.staff ?? []).filter((row) => row.state === 'done');
  const seenBullets = new Set();
  const keptBullets = [];
  const staffSynthesis = [];
  const riskNotes = [];
  const seenRisks = new Set();
  const synthesizedNotes = [];

  for (const row of doneStaff) {
    const rawBullets = Array.isArray(row.acceptance) ? row.acceptance : [];
    let keptForRole = 0;
    let droppedDup = 0;
    let droppedVague = 0;
    for (const raw of rawBullets) {
      const text = String(raw ?? '').trim();
      if (!text) continue;
      if (VAGUE_ACCEPTANCE_RE.test(text) || [...text].length < 4) {
        droppedVague += 1;
        continue;
      }
      const norm = normBullet(text);
      const isDup = [...seenBullets].some((prev) => prev === norm || (norm.length >= 10 && prev.length >= 10 && (prev.includes(norm) || norm.includes(prev))));
      if (isDup) {
        droppedDup += 1;
        continue;
      }
      if (keptBullets.length < 12) {
        seenBullets.add(norm);
        keptBullets.push(text);
        keptForRole += 1;
      } else {
        droppedDup += 1;
      }
    }
    const riskText = String(row.risk ?? '').trim();
    if (riskText && !/^(none|なし)$/i.test(riskText)) {
      const normRisk = normBullet(riskText);
      if (!seenRisks.has(normRisk) && riskNotes.length < 8) {
        seenRisks.add(normRisk);
        riskNotes.push(clip(`${row.role}: ${riskText}`, 300));
      }
    }
    const pos = String(row.position ?? '').trim();
    const isStop = /^stop\b/i.test(pos);
    let decision = 'adopted';
    const reasons = [];
    if (isStop && keptForRole === 0) {
      decision = 'rejected';
      reasons.push(`stop concern logged to risks (${clip(pos, 120)})`);
    } else if (keptForRole === 0 && rawBullets.length > 0) {
      decision = 'rejected';
      if (droppedDup) reasons.push(`${droppedDup} duplicate acceptance item(s) dropped`);
      if (droppedVague) reasons.push(`${droppedVague} vague/non-observable item(s) dropped`);
    } else if (droppedDup > 0 || droppedVague > 0) {
      decision = 'modified';
      reasons.push(`kept ${keptForRole} checkable item(s)`);
      if (droppedDup) reasons.push(`deduplicated ${droppedDup}`);
      if (droppedVague) reasons.push(`filtered ${droppedVague} vague`);
    } else {
      reasons.push(keptForRole > 0 ? `adopted ${keptForRole} concrete acceptance item(s)` : 'adopted scope/risk input without expanding scope');
    }
    staffSynthesis.push({ role: row.role, decision, rationale: clip(reasons.join('; '), 300) });
    if (decision !== 'rejected') {
      const detail = [row.scope, row.risk].filter((v) => v && !/^(none|なし)$/i.test(String(v).trim())).join(' / ');
      if (detail) synthesizedNotes.push(`- ${row.role} [${decision}]: ${clip(detail, 260)}`);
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
    'Budget: at most 6 tool calls. Allowed: run an acceptance check, read one changed file or diff, read this session\'s conversation. Forbidden: laa-orchestrate mark, service control, anything outside this event\'s session or requirement, placing or changing orders.',
    '',
    ...subject.filter((line) => line !== null),
    ...(stageBlock ? ['', stageBlock] : []),
    '',
    'Answer by running exactly one command with a JSON file:',
    `  laa-bridge monet ack ${event.id} --verdict-file <path>`,
    'VERDICT JSON',
    '{"verdict": "verified | rework | needs_owner | not_mine | noted",',
    ' "acceptance": [{"id": "a1", "status": "passed | failed", "note": "一行・200字以内"}],',
    ' "note": "一行・200字以内・日本語（要件の確認メモになる）",',
    ' "followup": "rework の時だけ: セッションへ送る具体的な直し（English可）",',
    ' "decision": {"title": "…", "summary": "…", "options": ["…", "…"], "recommended": 0, "impact": "【必ず社長：本人の物理操作】… / 【必ず社長：本人認証】… / 【必ず社長：実口座の売買開始】… / 【必ず社長：最終採用】… / 【必ず社長：課金】…"},',
    ' "report": {"result": "…", "verification": "…", "residual": "…"}}',
    '- verified: every acceptance item is listed as passed and you checked CHANGED/VERIFIED against the real thing. "note" is required.',
    '- rework: something concrete is wrong or unchecked; "followup" is required. After the rework limit the Bridge raises a 【任せられる】 decision instead.',
    '- needs_owner: ONLY for the four owner-only kinds — marked 【必ず社長：本人の物理操作】, 【必ず社長：本人認証】, 【必ず社長：実口座の売買開始】 or 【必ず社長：最終採用】 — or for a new billing/contract/external publish/irreversible deletion action marked with its kind; "decision" is required. For every other choice (design, technical or audio-source selection, parameters, verification start, implementation approach), decide yourself and choose verified or rework instead of raising a board item.',
    '- not_mine / noted: nothing to verify (not a requirement of yours, or information only).',
  ].join('\n');
}
