// Standing subscription matrix. Worker/adviser columns are recommendations,
// not permission to spawn; the parent transport and quota rules still apply.
import { BridgeError } from '../errors.mjs';

export const TIERS = Object.freeze(['S', 'M', 'L', 'Hard', 'Critical']);
export const ROUTE_POLICY = 'bridge-subscriptions-v1';
const routes = {
  architecture: ['O1/-/-', 'O1/W1/N2', 'N2/W2/O2', 'N3/W3/A1', 'N3/W3/A1'],
  implementation: ['O1/-/-', 'O1/W1/-', 'N2/W2/O2', 'N3/W3/A1', 'N3/W3/A1'],
  design: ['N3/-/-', 'N3/O1/-', 'N3/O1/A1', 'N3/O1/A1', 'N3/O1/A1'],
  japanese: ['H0/-/-', 'H2/W1/-', 'N2/W2/O1', 'N3/W2/A1', 'N3/W3/A1'],
  research: ['H1/-/-', 'N1/W1/-', 'N2/W2/O1', 'N3/W3/A1', 'N3/W3/A1'],
  security: ['S1/-/-', 'O1/W1/N2', 'N2/W2/O2', 'N3/W3/A1', 'N3/W3/A1'],
  routine: ['C/-/-', 'H1/-/-', 'H2/-/-', 'N2/W2/A1', 'N3/W3/A1'],
};
const profiles = { H0: 'hydrogen-low', H1: 'hydrogen-medium', H2: 'hydrogen-high', N1: 'neon-medium',
  N2: 'neon-high', N3: 'neon-xhigh', O1: 'opus-medium', O2: 'opus-high', S1: 'sonnet-medium',
  A1: 'mythos-high', W1: 'W1', W2: 'W2', W3: 'W3', C: 'code', '-': null };
const fallback = { H0: 'sonnet-medium', H1: 'sonnet-medium', H2: 'sonnet-high', N1: 'opus-medium',
  N2: 'opus-high', N3: 'opus-high', O1: 'neon-medium', O2: 'neon-high', S1: 'hydrogen-medium' };
const AGY_FIRST = { O1: 'agy-opus-medium', O2: 'agy-opus-high' };
// Standing guard sentences ("Do not ... bypass ... authentication", "…は禁止") name risks
// the task must avoid; they are not the task's risk and must not raise its tier.
const GUARD_SENTENCE = /(?:^|(?<=[.。\n]))\s*(?:do not|don't|never|must not)\b[^.。\n]*[.。]?|[^.。\n]*(?:禁止|しないこと|触らない)[^.。\n]*[.。]?/giu;
const withoutGuards = (value) => value.replace(GUARD_SENTENCE, ' ');
const domainSignals = {
  security: /security|threat|credential|permission|セキュリティ|権限|認証|脆弱性/iu,
  design: /visual|design (?:a |the )?(?:logo|layout|ui)|branding|typography|logo|illustration|見た目|デザイン|ロゴ|配色/iu,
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
  const score = Math.min(4, Number(surfaces > 1) + Number(surfaces > 3) + Number(migration) + Number(ambiguous || risk.includes('delete')));
  const tier = TIERS[Math.max(score, risk.length ? 3 : 0, /multi[- ]system outage|全体障害/iu.test(text) || (risk.includes('delete') && surfaces > 3) ? 4 : 0)];
  return { tier, domain, risk, surfaces: Math.min(surfaces, 9), migration, ambiguous };
}

export function planRoute({ tier, domain }, { isChild = false, parentProvider, role } = {}) {
  const cell = routes[domain]?.[TIERS.indexOf(tier)];
  if (!cell) throw new TypeError('invalid auto-route grade');
  const [parent, worker, advisor] = cell.split('/');
  if (domain === 'routine' && (parent === 'C' || TIERS.indexOf(tier) >= 3)) {
    return { hold: parent === 'C' ? 'routine_code_only' : 'routine_parent_review', worker: null, advisor: null };
  }
  if (isChild) {
    const nativeClaude = parentProvider === 'claude';
    const nativeGoogle = ['antigravity', 'laa-agy'].includes(parentProvider);
    const visual = domain === 'design';
    if ((!nativeClaude && !nativeGoogle) || role === 'advisor') return { hold: 'child_transport_unavailable' };
    if (visual) return { profile: nativeClaude ? 'opus-high' : 'neon-xhigh', fallback: null, worker: null, advisor: null };
    const hard = TIERS.indexOf(tier) >= 3;
    if (nativeClaude) return { profile: hard ? 'opus-high' : 'opus-medium', fallback: null, worker: null, advisor: null };
    return { profile: hard ? 'agy-opus-high' : 'agy-opus-medium', fallback: hard ? 'opus-high' : 'opus-medium', worker: null, advisor: null };
  }
  // Opus parents spend Antigravity 3p first; the Claude plan is the quota fallback (owner 2026-12-06).
  if (AGY_FIRST[parent]) return { profile: AGY_FIRST[parent], fallback: profiles[parent], worker: profiles[worker], advisor: profiles[advisor] };
  return { profile: profiles[parent], fallback: domain === 'design' ? null : fallback[parent], worker: profiles[worker], advisor: profiles[advisor] };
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

export async function raiseGrade(floor, { decider, timeoutMs = 1500 } = {}) {
  const send = decider ?? (process.env.LAA_BRIDGE_D1_FLOW_GRADE === '1' && !process.env.NODE_TEST_CONTEXT ? d1Grade : null);
  if (!send) return floor;
  let timer;
  try {
    const decision = await Promise.race([
      Promise.resolve().then(() => send({ purpose: 'flow-grade', state: { ...floor }, questions: FLOW_GRADE_QUESTIONS,
        dataClass: 'synthetic', timeoutMs: Math.max(1, timeoutMs - 50), deadlineMs: Math.max(1, timeoutMs - 100) })),
      new Promise((resolve) => { timer = setTimeout(resolve, timeoutMs); }),
    ]);
    if (decision?.provider !== 'd1' || decision.model !== 'd1.2-ultra') return floor;
    const valid = (item) => typeof item?.confidence === 'number' && item.confidence >= 0.85 && item.confidence <= 1;
    const { tier, risk } = decision.answers ?? {};
    const hint = valid(tier) ? TIERS.indexOf(tier.choice) : -1;
    if (hint < 0 || !valid(risk) || (risk.choice !== 'none' && !Object.hasOwn(riskSignals, risk.choice))) return floor;
    const add = risk.choice === 'none' ? null : risk.choice;
    return { ...floor, tier: TIERS[Math.max(TIERS.indexOf(floor.tier), hint, add ? 3 : 0)],
      risk: add ? [...new Set([...floor.risk, add])] : floor.risk };
  } catch { return floor; } finally { clearTimeout(timer); }
}

export const isStandingProfile = (id) => /^(?:(?:neon|hydrogen|opus|sonnet)-(?:low|medium|high|xhigh)|agy-opus-(?:medium|high)|mythos-high)$/.test(id);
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
