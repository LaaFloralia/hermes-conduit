// Standing subscription matrix. Worker/adviser columns are recommendations,
// not permission to spawn; the parent transport and quota rules still apply.
import { appendFileSync, mkdirSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join } from 'node:path';
import { BridgeError } from '../errors.mjs';
import {
  claudeMaxEnabled,
  claudeMaxEnabledFromFile,
  isClaudeSubscriptionProfile,
  readModelsRegistry,
} from './options.mjs';

export const TIERS = Object.freeze(['S', 'M', 'L', 'Hard', 'Critical']);
export const ROUTE_POLICY = 'bridge-subscriptions-v1';
const routes = {
  architecture: ['O1/-/-', 'O1/W1/N2', 'N2/W2/O2', 'N3/W3/A1', 'N3/W3/A1'],
  implementation: ['O1/-/-', 'O1/W1/-', 'N2/W2/O2', 'N3/W3/A1', 'N3/W3/A1'],
  design: ['O1/-/-', 'N2/O1/-', 'N2/O1/A1', 'N3/O1/A1', 'N3/O1/A1'],
  japanese: ['H0/-/-', 'H2/W1/-', 'N2/W2/O1', 'N3/W2/A1', 'N3/W3/A1'],
  research: ['H1/-/-', 'N1/W1/-', 'N2/W2/O1', 'N3/W3/A1', 'N3/W3/A1'],
  security: ['S1/-/-', 'O1/W1/N2', 'N2/W2/O2', 'N3/W3/A1', 'N3/W3/A1'],
  routine: ['C/-/-', 'H1/-/-', 'H2/-/-', 'N2/W2/A1', 'N3/W3/A1'],
};
const PROFILES_BASE = {
  H0: 'hydrogen-low', H1: 'hydrogen-medium', H2: 'hydrogen-high',
  N1: 'neon-medium', N2: 'neon-high', N3: 'neon-xhigh',
  W1: 'W1', W2: 'W2', W3: 'W3', C: 'code', '-': null,
};
const AGY_FIRST = { O1: 'agy-opus-medium', O2: 'agy-opus-high' };

function resolveRegistryAndSwitch({ claudeMax, registry, modelsFile } = {}) {
  const reg = registry !== undefined
    ? registry
    : (modelsFile ? readModelsRegistry({ file: modelsFile }) : readModelsRegistry());
  if (typeof claudeMax === 'boolean') return { claudeMax, registry: reg };
  if (reg) return { claudeMax: claudeMaxEnabled(reg), registry: reg };
  return { claudeMax: claudeMaxEnabledFromFile(modelsFile ? { file: modelsFile } : undefined), registry: null };
}

function pickNonClaude(candidates, fallbackValue) {
  for (const id of candidates) {
    if (typeof id === 'string' && id && !isClaudeSubscriptionProfile(id)) return id;
  }
  return fallbackValue;
}

function seatsFor({ claudeMax, registry }) {
  if (!claudeMax) {
    const adviseSeat = pickNonClaude([
      ...(Array.isArray(registry?.workLedger?.advise) ? registry.workLedger.advise : []),
      registry?.workLedger?.singleShot,
    ], 'neon-xhigh');
    const quotaFallbackSeat = pickNonClaude([
      registry?.dispatch?.quotaFallback?.byPool?.['google-ai-ultra']?.profile,
      registry?.dispatch?.quotaFallback?.profile,
    ], 'hydrogen-high');
    const profiles = {
      ...PROFILES_BASE,
      O1: AGY_FIRST.O1,
      O2: AGY_FIRST.O2,
      S1: quotaFallbackSeat,
      A1: adviseSeat,
    };
    const fallback = {
      H0: null,
      H1: null,
      H2: null,
      N1: quotaFallbackSeat,
      N2: quotaFallbackSeat,
      N3: quotaFallbackSeat,
      O1: quotaFallbackSeat,
      O2: 'neon-high',
      S1: null,
    };
    const advisorOf = (code) => {
      if (code === '-') return null;
      if (code === 'N2') return 'neon-high';
      if (code === 'A1' || code === 'O1' || code === 'O2') return adviseSeat;
      return profiles[code] ?? null;
    };
    return { profiles, fallback, advisorOf, quotaFallbackSeat };
  }
  const agySub = registry?.dispatch?.preFlightGate?.agy3pClaudeSubstitute ?? {};
  const o1 = agySub['agy-opus-medium'] ?? registry?.dispatch?.parentDefaults?.claude ?? 'opus-medium';
  const o2 = agySub['agy-opus-high'] ?? registry?.dispatch?.quotaFallback?.byPool?.['google-ai-ultra']?.profile ?? 'opus-high';
  const s1 = agySub['agy-sonnet-medium'] ?? 'sonnet-medium';
  const s2 = agySub['agy-sonnet-high'] ?? 'sonnet-high';
  const a1 = (Array.isArray(registry?.workLedger?.advise) ? registry.workLedger.advise.find((id) => id.startsWith('mythos-')) : null)
    ?? registry?.workLedger?.singleShot
    ?? 'mythos-high';
  const profiles = { ...PROFILES_BASE, O1: o1, O2: o2, S1: s1, A1: a1 };
  const fallback = {
    H0: s1, H1: s1, H2: s2,
    N1: o1, N2: o2, N3: o2,
    O1: 'neon-medium', O2: 'neon-high', S1: 'hydrogen-medium',
  };
  const advisorOf = (code) => profiles[code] ?? null;
  return { profiles, fallback, advisorOf, o1, o2 };
}
// Standing guard sentences ("Do not ... bypass ... authentication", "…は禁止") name risks
// the task must avoid; they are not the task's risk and must not raise its tier.
const GUARD_SENTENCE = /(?:^|(?<=[.。\n]))\s*(?:do not|don't|never|must not)\b[^.。\n]*[.。]?|[^.。\n]*(?:禁止|しないこと|触らない)[^.。\n]*[.。]?/giu;
const withoutGuards = (value) => value.replace(GUARD_SENTENCE, ' ');
const domainSignals = {
  security: /security|threat|credential|permission|セキュリティ|権限|認証|脆弱性/iu,
  design: /visual|design (?:a |the )?(?:logo|layout|ui)|branding|typography|logo|illustration|見た目|デザイン|ロゴ|配色|ブランド|キービジュアル|\b3d\b/iu,
  architecture: /architecture|architectural|data model|system design|設計|アーキテクチャ/iu,
  implementation: /code|implement|test|bug|refactor|build|\.swift\b|\.mjs\b|\.py\b|実装|修正|不具合|テスト/iu,
  research: /research|investigat|compare|citations?|調査|比較|出典|文献|分析/iu,
  japanese: /japanese|翻訳|文章|原稿|推敲|校正|日本語/iu,
  routine: /\b(?:routine|cron|heartbeat|daily check)\b|定期|日次|巡回/iu,
};
const riskSignals = {
  auth: /authenticat|access control|security boundary|credential|privilege|passkey|権限|認証|秘密/iu,
  money: /billing|contract|charge|payment|課金|契約|支払/iu,
  trade: /real[- ]money|live trading|実口座|実売買/iu,
  external_send: /public(?:ation| send)|publish|egress|external send|社外|外部送信|公開/iu,
  delete: /irreversib|permanent(?:ly)? delet|不可逆|復元不能/iu,
};

export function gradeSession({ prompt, purpose, completion, scope, requirement, files = [] }) {
  const text = withoutGuards([requirement?.title, requirement?.details, purpose, scope, completion, prompt].filter((x) => typeof x === 'string').join('\n'));
  const domain = Object.keys(domainSignals).find((key) => domainSignals[key].test(text)) ?? (/[ぁ-んァ-ン一-龯]/u.test(text) ? 'japanese' : 'implementation');
  const paths = new Set(text.match(/[\w.-]+\.(?:swift|mjs|ts|tsx|js|py|json|ya?ml|sql|md)\b/g) ?? []);
  const surfaces = Math.max(1, paths.size + files.length);
  const migration = /\b(?:migrat\w+|cross[- ]repo|multi[- ]repo)\b|移行/iu.test(text);
  const ambiguous = /\b(?:ambiguous|unclear|investigate|end.to.end)\b|未確定|曖昧/iu.test(text);
  const risk = Object.keys(riskSignals).filter((key) => riskSignals[key].test(text));
  const majorDesign = domain === 'design' && /ブランド刷新|全社リブランディング|キービジュアル|PR動画|受賞作品|\b(?:rebrand|3d|key[- ]?visual)\b/iu.test(text);
  const score = Math.min(4, Number(surfaces > 1) + Number(surfaces > 3) + Number(migration) + Number(ambiguous || risk.includes('delete')));
  // Risk words keep the Hard (3) floor for non-design domains (preserving A1 adviser + N3 on security/auth/money/delete
  // implementation), while ordinary design/UI tweaks stay at their scope score unless major-brand/3D markers apply.
  const riskFloor = risk.length ? (domain === 'design' ? 0 : 3) : 0;
  const designFloor = majorDesign ? 3 : 0;
  const criticalFloor = /multi[- ]system outage|全体障害/iu.test(text) || (risk.includes('delete') && surfaces > 3) ? 4 : 0;
  const tier = TIERS[Math.max(score, riskFloor, designFloor, criticalFloor)];
  return { tier, domain, risk, surfaces: Math.min(surfaces, 9), migration, ambiguous };
}

export function planRoute({ tier, domain }, { isChild = false, parentProvider, role, claudeMax, registry, modelsFile } = {}) {
  const cell = routes[domain]?.[TIERS.indexOf(tier)];
  if (!cell) throw new TypeError('invalid auto-route grade');
  const resolved = resolveRegistryAndSwitch({ claudeMax, registry, modelsFile });
  const seats = seatsFor(resolved);
  const [parent, worker, advisor] = cell.split('/');
  if (domain === 'routine' && (parent === 'C' || TIERS.indexOf(tier) >= 3)) {
    return { hold: parent === 'C' ? 'routine_code_only' : 'routine_parent_review', worker: null, advisor: null };
  }
  if (isChild) {
    const nativeClaude = resolved.claudeMax && parentProvider === 'claude';
    const nativeGoogle = ['antigravity', 'laa-agy'].includes(parentProvider);
    const visual = domain === 'design';
    if ((!nativeClaude && !nativeGoogle) || role === 'advisor') return { hold: 'child_transport_unavailable' };
    if (visual) {
      const hardVisual = TIERS.indexOf(tier) >= 3;
      return { profile: nativeClaude ? (hardVisual ? seats.o2 : seats.o1) : (hardVisual ? 'neon-xhigh' : 'neon-high'), fallback: null, worker: null, advisor: null };
    }
    const hard = TIERS.indexOf(tier) >= 3;
    if (nativeClaude) return { profile: hard ? seats.o2 : seats.o1, fallback: null, worker: null, advisor: null };
    if (!resolved.claudeMax) {
      return { profile: hard ? AGY_FIRST.O2 : AGY_FIRST.O1, fallback: hard ? 'neon-high' : seats.quotaFallbackSeat, worker: null, advisor: null };
    }
    return { profile: hard ? AGY_FIRST.O2 : AGY_FIRST.O1, fallback: hard ? seats.o2 : seats.o1, worker: null, advisor: null };
  }
  // Opus parents spend Antigravity 3p first; quota fallback is the Claude plan when claudeMax is on,
  // or Hydrogen/Neon when claudeMax is off.
  if (AGY_FIRST[parent]) {
    return {
      profile: AGY_FIRST[parent],
      fallback: resolved.claudeMax ? seats.profiles[parent] : seats.fallback[parent],
      worker: seats.profiles[worker],
      advisor: seats.advisorOf(advisor),
    };
  }
  return {
    profile: seats.profiles[parent],
    fallback: domain === 'design' ? null : seats.fallback[parent],
    worker: seats.profiles[worker],
    advisor: seats.advisorOf(advisor),
  };
}

export const FLOW_GRADE_QUESTIONS = Object.freeze({
  tier: { type: 'choice', instructions: 'Estimate task difficulty from these features.', criteria: {
    S: 'One bounded surface.', M: 'Several simple changes.', L: 'Coordinated changes.', Hard: 'Protected or complex boundary.', Critical: 'Broad, irreversible or outage risk.',
  } },
  risk: { type: 'choice', instructions: 'Identify the strongest additional risk, or none.', criteria: {
    none: 'No additional risk.', auth: 'Credentials or privilege.', money: 'Financial effects.', trade: 'Live trading.',
    external_send: 'Public or external transfer.', delete: 'Irreversible deletion.',
  } },
});

async function d1Grade(input) {
  const { decide } = await import(process.env.LAA_D1_CLIENT_PATH || '/Users/laa/dev/laa-jev/d1_harness/client.mjs');
  return decide(input);
}

const FLOW_GRADE_SHADOW_LOG = join(homedir(), '.local/state/laa-jev/flow-grade-shadow.jsonl');

function recordFlowGradeShadow(entry) {
  if (process.env.NODE_TEST_CONTEXT) return;
  try {
    mkdirSync(dirname(FLOW_GRADE_SHADOW_LOG), { recursive: true });
    appendFileSync(FLOW_GRADE_SHADOW_LOG, `${JSON.stringify(entry)}\n`);
  } catch { /* record-only: a lost line never affects routing */ }
}

// D1 flow-grade is record-only shadow (hq/harness/d1-purposes.json: mode shadow, recordOnly,
// mayGate false, "never raise tiers"). Even with LAA_BRIDGE_D1_FLOW_GRADE=1 the deterministic
// floor is returned unchanged; D1's suggestion only goes to the shadow log (synthetic features).
export async function raiseGrade(floor, { decider, timeoutMs = 1500, record = recordFlowGradeShadow, now = Date.now } = {}) {
  const send = decider ?? (process.env.LAA_BRIDGE_D1_FLOW_GRADE === '1' && !process.env.NODE_TEST_CONTEXT ? d1Grade : null);
  if (!send) return floor;
  let timer;
  const started = now();
  let suggestion = { tier: null, risk: null, reason: 'no_answer' };
  try {
    const decision = await Promise.race([
      Promise.resolve().then(() => send({ purpose: 'flow-grade', state: { ...floor }, questions: FLOW_GRADE_QUESTIONS,
        dataClass: 'synthetic', timeoutMs: Math.max(1, timeoutMs - 50), deadlineMs: Math.max(1, timeoutMs - 100) })),
      new Promise((resolve) => { timer = setTimeout(resolve, timeoutMs); }),
    ]);
    if (decision === undefined) suggestion = { tier: null, risk: null, reason: 'timeout' };
    else if (decision?.provider !== 'd1' || decision.model !== 'd1.2-ultra') suggestion = { tier: null, risk: null, reason: 'provider_mismatch' };
    else {
      const valid = (item) => typeof item?.confidence === 'number' && item.confidence >= 0.85 && item.confidence <= 1;
      const { tier, risk } = decision.answers ?? {};
      const hint = valid(tier) ? TIERS.indexOf(tier.choice) : -1;
      if (hint < 0 || !valid(risk) || (risk.choice !== 'none' && !Object.hasOwn(riskSignals, risk.choice))) {
        suggestion = { tier: null, risk: null, reason: 'low_confidence' };
      } else {
        const add = risk.choice === 'none' ? null : risk.choice;
        suggestion = { tier: TIERS[Math.max(TIERS.indexOf(floor.tier), hint, add ? 2 : 0)], risk: add, reason: 'ok' };
      }
    }
  } catch {
    suggestion = { tier: null, risk: null, reason: 'error' };
  } finally { clearTimeout(timer); }
  try {
    record({ at: Math.floor(now() / 1000), purpose: 'flow-grade', mode: 'shadow', recordOnly: true, mayGate: false,
      applied: false, floorTier: floor.tier, floorRisk: [...(floor.risk ?? [])],
      suggestedTier: suggestion.tier, suggestedRisk: suggestion.risk, reason: suggestion.reason, ms: Math.max(0, now() - started) });
  } catch { /* record-only */ }
  return floor;
}

const STANDING_ALL_RE = /^(?:(?:neon|hydrogen|opus|sonnet)-(?:low|medium|high|xhigh)|agy-opus-(?:medium|high)|mythos-high)$/;
const STANDING_CLAUDE_OFF_RE = /^(?:(?:neon|hydrogen)-(?:low|medium|high|xhigh)|agy-opus-(?:medium|high))$/;
export function isStandingProfile(id, opts = {}) {
  if (typeof id !== 'string') return false;
  const { claudeMax } = resolveRegistryAndSwitch(opts);
  return (claudeMax ? STANDING_ALL_RE : STANDING_CLAUDE_OFF_RE).test(id);
}
const EXHAUSTION = new Set(['agy_gemini_exhausted', 'agy_3p_exhausted', 'claude_below_reserve', 'claude_hold_active']);
const receivedQuotaSignal = (v) => v?.raw?.schema === 'laa.quota-gate.v1' && EXHAUSTION.has(v.reason);

export async function admitRoute(plan, { check, offered, quotaError }) {
  if (plan.hold) throw new BridgeError(409, plan.hold, 'automatic launch held for parent review');
  const first = offered(plan.profile);
  // Antigravity 3p Opus is preferred, not required: when this Mac does not offer it,
  // the Claude-plan fallback is the same model and is admitted through the gate as usual.
  if (!first && plan.profile.startsWith('agy-opus-') && plan.fallback && offered(plan.fallback)) {
    const alternate = await check(plan.fallback);
    if (alternate?.decision !== 'allow') throw quotaError(alternate ?? {});
    return { offered: offered(plan.fallback), substitution: { requestedProfile: plan.profile, resolvedProfile: plan.fallback,
      reason: 'agy_3p_not_offered', resetsAt: null } };
  }
  if (!first) throw quotaError({ reason: 'auto_route_not_offered' });
  const verdict = await check(plan.profile);
  if (verdict?.decision === 'allow') return { offered: first };
  if (!plan.fallback || !receivedQuotaSignal(verdict) || !offered(plan.fallback)) throw quotaError(verdict ?? {});
  const alternate = await check(plan.fallback);
  if (alternate?.decision !== 'allow') throw quotaError(alternate ?? {});
  return { offered: offered(plan.fallback), substitution: { requestedProfile: plan.profile, resolvedProfile: plan.fallback,
    reason: verdict.reason ?? null, resetsAt: verdict.resetsAt ?? null } };
}
