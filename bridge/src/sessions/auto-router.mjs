// Standing subscription matrix. Worker/adviser columns are recommendations,
// not permission to spawn; the parent transport and quota rules still apply.
import { appendFileSync, mkdirSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join } from 'node:path';
import { BridgeError } from '../errors.mjs';
import { isFixedWorkProfile, isStudioProduction, is3D, important3D } from './assignment.mjs';
import { astraParentWindow, sameNeonTransport, validParentPreset } from './work-parents.mjs';
import {
  claudeMaxEnabled,
  claudeMaxEnabledFromFile,
  isClaudeSubscriptionProfile,
  readModelsRegistry,
} from './options.mjs';

export const TIERS = Object.freeze(['S', 'M', 'L', 'Hard', 'Critical']);
export const ROUTE_POLICY = 'bridge-subscriptions-v3';
const ASTRA = 'pi-gpt-6.3-astra-high';
const ASTRA_XHIGH = 'pi-gpt-6.3-astra-xhigh';
const SPECIALIST = new Set(['design', 'implementation', 'architecture', 'security', 'review', 'trading']);
function hasClaudeWorkers(registry) {
  return registry?.dispatch?.claudeAgents?.['design-worker.md'] === 'opus-medium'
    || registry?.dispatch?.claudeWork?.enabled === true;
}
function hasAstra(registry, id) {
  const entry = registry?.profiles?.[id];
  return registry?.pools?.['chatgpt-sub']?.status === 'active' && entry?.pool === 'chatgpt-sub'
    && entry.harness === 'pi' && entry.model === 'gpt-6.3-astra' && !entry.manual;
}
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
  // Owner 2026-12-11: Claude Opus/Sonnet retired from active routing; all automatic seats run on
  // Google AI Ultra (Neon High/XHigh, Hydrogen High/Medium). Mythos 5.2 High remains manual adviser (A1)
  // while availability.claudeMax is enabled, else neon-xhigh.
  const quotaFallbackSeat = pickNonClaude([
    registry?.dispatch?.quotaFallback?.byPool?.['google-ai-ultra']?.profile,
    registry?.dispatch?.quotaFallback?.profile,
  ], 'hydrogen-high');
  const adviseSeat = claudeMax
    ? ((Array.isArray(registry?.workLedger?.advise) ? registry.workLedger.advise.find((id) => id.startsWith('mythos-')) : null)
      ?? registry?.workLedger?.singleShot
      ?? 'mythos-high')
    : pickNonClaude([
      ...(Array.isArray(registry?.workLedger?.advise) ? registry.workLedger.advise : []),
      registry?.workLedger?.singleShot,
    ], 'neon-xhigh');
  const profiles = {
    ...PROFILES_BASE,
    O1: 'hydrogen-high',
    O2: 'neon-high',
    S1: 'hydrogen-medium',
    A1: adviseSeat,
  };
  const fallback = {
    H0: null,
    H1: null,
    H2: null,
    N1: quotaFallbackSeat,
    N2: quotaFallbackSeat,
    N3: quotaFallbackSeat,
    O1: 'hydrogen-medium',
    O2: quotaFallbackSeat,
    S1: null,
  };
  const advisorOf = (code) => {
    if (code === '-') return null;
    if (code === 'N2') return 'neon-high';
    if (code === 'A1') return adviseSeat;
    if (code === 'O1' || code === 'O2') return 'neon-xhigh';
    return profiles[code] ?? null;
  };
  return { profiles, fallback, advisorOf, quotaFallbackSeat };
}
// Standing guard sentences ("Do not ... bypass ... authentication", "…は禁止") name risks
// the task must avoid; they are not the task's risk and must not raise its tier.
const GUARD_SENTENCE = /(?:^|(?<=[.。\n]))\s*(?:do not|don't|never|must not)\b[^.。\n]*[.。]?|[^.。\n]*(?:禁止|しないこと|触らない)[^.。\n]*[.。]?/giu;
const withoutGuards = (value) => value.replace(GUARD_SENTENCE, ' ');
const domainSignals = {
  trading: /\b(?:gazania|triteleia|trading|backtest)\b|トレード|売買|相場分析|取引検証/iu,
  security: /security|threat|credential|permission|セキュリティ|権限|認証|脆弱性/iu,
  review: /\b(?:review|audit)\b|レビュー|コード監査|検収/iu,
  orchestration: /\borchestrat\w*|統括|社員調整|タスク分担/iu,
  design: /Astrantia|動画|モーション|映像|動画学習|\b(?:UI|UX|video|motion|studio)\b|visual|design (?:a |the )?(?:logo|layout|ui)|branding|typography|logo|illustration|見た目|デザイン|ロゴ|配色|ブランド|キービジュアル|\b3d\b/iu,
  architecture: /architecture|architectural|data model|system design|設計|アーキテクチャ/iu,
  writing: /執筆|原稿|推敲|校正|記事作成|文章作成|ライティング|copywriting/iu,
  implementation: /code|implement|test|bug|refactor|build|\.swift\b|\.mjs\b|\.py\b|実装|不具合|テスト|バグ|デバッグ|リファクタ/iu,
  chore: /誤字|脱字|ファイル整理|台帳整理|リネーム|\btypos?\b/iu,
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
  const majorDesign = domain === 'design' && /ブランド刷新|全社リブランディング|キービジュアル|PR動画|受賞作品|\b(?:rebrand|key[- ]?visual)\b/iu.test(text);
  const score = Math.min(4, Number(surfaces > 1) + Number(surfaces > 3) + Number(migration) + Number(ambiguous || risk.includes('delete')));
  // Risk words keep the Hard (3) floor for non-design domains (preserving A1 adviser + N3 on security/auth/money/delete
  // implementation), while ordinary design/UI tweaks stay at their scope score unless major-brand/3D markers apply.
  const riskFloor = risk.length
    ? (domain === 'design' ? 0 : (domain === 'security' || risk.includes('trade') || (risk.includes('delete') && surfaces > 1) || (risk.includes('auth') && surfaces > 2) ? 3 : 2))
    : 0;
  const designFloor = majorDesign || /難所|難しい|複雑|全面刷新|\b(?:hard|complex)\b/iu.test(text) ? 3 : 0;
  const criticalFloor = /multi[- ]system outage|全体障害|最難関|Gazania|Triteleia/iu.test(text) || (risk.includes('delete') && surfaces > 3) ? 4 : 0;
  const tier = TIERS[Math.max(score, riskFloor, designFloor, criticalFloor)];
  return { tier, domain, risk, surfaces: Math.min(surfaces, 9), migration, ambiguous,
    ...(is3D(text) ? { threeD: true } : {}),
    ...(important3D(text) ? { important3D: true } : {}),
    ...((isStudioProduction(text) || (domain !== 'design' && domainSignals.design.test(text))) ? { studio: true } : {}) };
}

export function planRoute({ tier, domain, threeD = false, important3D: important = false, studio = false }, { isChild = false, parentProvider, role, claudeMax, registry, modelsFile, now } = {}) {
  const baseline = ({ trading: 'architecture', review: 'implementation', orchestration: 'japanese', writing: 'japanese', chore: 'japanese' })[domain] ?? domain;
  const cell = routes[baseline]?.[TIERS.indexOf(tier)];
  if (!cell) throw new TypeError('invalid auto-route grade');
  const resolved = resolveRegistryAndSwitch({ claudeMax, registry, modelsFile });
  const nowMs = now ?? Date.now();
  const astraWindow = astraParentWindow(resolved.registry, nowMs);
  const claudePreserved = astraWindow?.claudePreserved === true;
  const windowParent = (key, fallback) => {
    const allowed = astraWindow?.allowedParents ?? [];
    const wanted = astraWindow?.[key] ?? fallback;
    if (allowed.includes(wanted)) return wanted;
    if (allowed.includes(fallback)) return fallback;
    return allowed[0] ?? null;
  };
  const seats = seatsFor(resolved);
  const hardTask = TIERS.indexOf(tier) >= 3;
  const nativeGoogleOrPi = ['pi', 'antigravity', 'laa-agy', 'pi-google', 'laa-pi'].includes(parentProvider);
  const advising = role === 'advisor' || role === 'adviser';
  const astraActive = hasAstra(resolved.registry, ASTRA) || hasAstra(resolved.registry, ASTRA_XHIGH);
  const dsRoute = resolved.registry?.dispatch?.deepseekRoute ?? {};
  const dsPrimary = dsRoute.primary === 'pi-opengateway'
    ? 'pi-opengateway'
    : dsRoute.primary === 'pi-fireworks' ? 'pi-fireworks' : 'pi-deepinfra';
  const dsPrimaryProfiles = dsRoute.profiles?.[dsPrimary] ?? {};
  const santaCutoffMs = Date.parse(dsRoute.santaHardCutoffUtc ?? '2026-12-27T14:45:00Z');
  const santaOpen = !Number.isFinite(santaCutoffMs) || nowMs < santaCutoffMs;
  const pickDs = (effort) => {
    const maxForbidden = resolved.registry?.dispatch?.effortRules?.maxForbidden === true;
    const nativeEffort = (!maxForbidden && effort === 'max') ? 'max' : effort === 'medium' ? 'medium' : 'high';
    if (dsPrimary === 'pi-opengateway') {
      const ogPref = santaOpen
        ? (dsPrimaryProfiles?.[nativeEffort] ?? `pi-opengateway-deepseek-flash-santa-${nativeEffort}`)
        : (dsPrimaryProfiles?.[nativeEffort === 'medium' ? 'ecoMedium' : 'ecoHigh'] ?? `pi-opengateway-deepseek-flash-eco-${nativeEffort}`);
      if (ogPref && resolved.registry?.profiles?.[ogPref]) return ogPref;
      const ecoFallback = `pi-opengateway-deepseek-flash-eco-${nativeEffort}`;
      if (resolved.registry?.profiles?.[ecoFallback]) return ecoFallback;
      // Retired Fireworks/DeepInfra routes are never fallbacks while OpenGateway is primary.
      return null;
    }
    const preferred = dsPrimaryProfiles?.[nativeEffort];
    if (preferred && resolved.registry?.profiles?.[preferred]) return preferred;
    const fw = `pi-fireworks-deepseek-flash-${nativeEffort}`;
    const di = `pi-deepinfra-deepseek-flash-${nativeEffort}`;
    if (dsPrimary === 'pi-fireworks' && resolved.registry?.profiles?.[fw]) return fw;
    if (resolved.registry?.profiles?.[di]) return di;
    return resolved.registry?.profiles?.['pi-deepinfra-deepseek-flash-high'] ? 'pi-deepinfra-deepseek-flash-high' : null;
  };
  const maxWork = resolved.registry?.dispatch?.claudeWork;
  const isReviewRole = ['review', 'reviewer'].includes(role) || (domain === 'review' && !advising && !studio && !threeD);
  const gateRole = advising || isReviewRole || ['critical_implementation', 'important_implementation'].includes(role);
  const visual = !gateRole && (studio || domain === 'design' || threeD);
  const critical = domain === 'trading' || tier === 'Critical';
  const hard = hardTask || tier === 'L' || domain === 'security';
  // A design/review topic does not turn a Work parent into a specialist. Quota
  // exhaustion holds the launch, never changes the parent to another subscription.
  if (!isChild && !advising) {
    if (domain === 'routine') {
      if (tier === 'S' || hardTask) return { hold: tier === 'S' ? 'routine_code_only' : 'routine_parent_review', worker: null, advisor: null };
      return { profile: astraWindow ? windowParent('parentDefault', ASTRA) : 'neon-high', fallback: null, worker: null, advisor: null };
    }
    if (astraWindow) {
      const trading = domain === 'trading';
      const design = domain === 'design' || studio || threeD;
      const profile = trading ? windowParent('parentTrading', ASTRA_XHIGH)
        : design ? windowParent('parentDesign', ASTRA_XHIGH)
        : (tier === 'L' || hardTask) && astraWindow.parentLarge ? windowParent('parentLarge', ASTRA)
        : windowParent('parentDefault', ASTRA);
      return { profile, fallback: null, worker: pickDs('high'), advisor: null };
    }
    const elevated = critical || hardTask || important;
    const profile = elevated ? 'neon-xhigh' : 'neon-high';
    const preset = elevated ? 'preset-neon-astra-helium' : tier === 'S' ? 'preset-helium-ds1214' : 'preset-neon-ds1214';
    const spec = resolved.registry?.orchestratorPresets?.find(p => p.id === preset);
    return { profile, fallback: null, worker: pickDs('high'),
      advisor: elevated && hasAstra(resolved.registry, ASTRA_XHIGH) ? ASTRA_XHIGH : null,
      ...(validParentPreset(spec) ? { preset } : {}) };
  }
  if (astraWindow) {
    const designReview = isReviewRole && (domain === 'design' || studio || threeD);
    if ((isChild && visual) || designReview) {
      const profile = windowParent(designReview ? 'designReview' : 'designSpecialist', ASTRA_XHIGH);
      if (profile) return { profile, fallback: null, worker: null, advisor: null };
    }
  }
  if (visual && !maxWork && (astraActive || studio || threeD)) return { hold: 'studio_route_unavailable' };
  if (maxWork && domain !== 'routine' && visual) {
    const hold = 'studio_route_unavailable';
    if (!resolved.claudeMax || !hasClaudeWorkers(resolved.registry)) return { hold };
    const effort = (visual && threeD && important) || critical ? 'xhigh' : hard ? 'high' : 'medium';
    const special = visual && effort === 'xhigh';
    const profile = special ? `opus-56-${effort}` : `opus-${effort}`;
    // Child eligibility must not depend on a removed parent preset.
    const seat = resolved.registry.profiles?.[profile];
    if (!isStandingProfile(profile, { ...resolved, now: nowMs }) || seat?.harness !== 'claude' || seat.manual
      || seat.model !== 'claude-opus-5-6' || seat.effort !== effort || seat.pool !== 'claude-ultra') return { hold };
    return { profile, fallback: null, worker: null, advisor: null };
  }
  if (gateRole && (astraActive || astraWindow)) {
    // Owner 2026-12-24: Veritas review/RSI is strictly Astra High across all tiers; Adviser/critical_implementation allow XHigh.
    const profile = isReviewRole ? ASTRA : (hard || advising || role === 'critical_implementation' ? ASTRA_XHIGH : ASTRA);
    if (!hasAstra(resolved.registry, profile) && !(astraWindow && astraWindow.allowedParents.includes(profile))) return { hold: 'advisor_route_unavailable' };
    return { profile, fallback: null, worker: null, advisor: null };
  }
  if (isChild) {
    if (parentProvider === 'claude' && resolved.claudeMax && hasClaudeWorkers(resolved.registry)) {
      const profile = pickDs(hard || critical ? 'high' : 'medium');
      return profile ? { profile, fallback: null, worker: null, advisor: null } : { hold: 'child_transport_unavailable' };
    }
    if (gateRole && !astraActive && maxWork) return { hold: 'advisor_route_unavailable' };
    const dsChild = nativeGoogleOrPi && !gateRole && !visual && astraActive ? pickDs('high') : null;
    if (dsChild) {
      return { profile: dsChild, fallback: null, worker: null, advisor: null };
    }
  }
  const [parent, worker, advisor] = cell.split('/');
  if (domain === 'routine' && (parent === 'C' || TIERS.indexOf(tier) >= 3)) {
    return { hold: parent === 'C' ? 'routine_code_only' : 'routine_parent_review', worker: null, advisor: null };
  }
  if (isChild) {
    const nativeGoogle = ['pi', 'antigravity', 'laa-agy', 'pi-google', 'laa-pi'].includes(parentProvider);
    const visual = domain === 'design';
    // Rule G: Claude/DSH parents cannot auto-spawn Antigravity children (and Claude Opus/Sonnet are retired).
    if (!nativeGoogle || role === 'advisor') return { hold: 'child_transport_unavailable' };
    const hard = TIERS.indexOf(tier) >= 3;
    if (visual) {
      return { profile: hard ? 'neon-xhigh' : 'neon-high', fallback: null, worker: null, advisor: null };
    }
    return { profile: hard ? 'neon-high' : 'hydrogen-high', fallback: hard ? seats.quotaFallbackSeat : 'hydrogen-medium', worker: null, advisor: null };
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
    else if (decision?.provider !== 'd1' || decision.model !== 'd1.3-ultra') suggestion = { tier: null, risk: null, reason: 'provider_mismatch' };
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

const STANDING_ALL_RE = /^(?:(?:neon|helium|hydrogen)-(?:low|medium|high|xhigh)|mythos-high)$/;
const STANDING_CLAUDE_OFF_RE = /^(?:(?:neon|helium|hydrogen)-(?:low|medium|high|xhigh))$/;
const STANDING_PI_GOOGLE_RE = /^pi-(?:neon-(?:high|xhigh)|(?:helium|hydrogen)-high)$/;
const CONFIDENTIAL_PATH_RE = /(?:^|[\s/'"`])(?:Brain\/|hq\/owner\b|hq\/roles\/CFO\b|cfo\/|dev\/journal\b|dev\/trading-bot\b|1password\b|op:\/\/)/i;
const CONFIDENTIAL_TOPIC_RE = /\b(?:mt5|triteleia|gazania|freee|kaonavi|king of time|credential|passkey)\b|確定申告|税務|会計|決算|口座監視|実口座|個人資産|社長メモ/iu;

export function isPiGooglePrimary(registry) {
  const reg = registry === undefined ? resolveRegistryAndSwitch({}).registry : registry;
  if (!reg || typeof reg !== 'object') return false;
  if (reg?.availability?.piGoogle?.enabled !== true) return false;
  const gr = reg?.dispatch?.googleRoute ?? {};
  return gr.mandatoryAllRoutes === true || gr.parent === 'pi-google' || gr.child === 'pi-google';
}

export function isPiGoogleMandatory(registry) {
  const reg = registry === undefined ? resolveRegistryAndSwitch({}).registry : registry;
  return reg?.availability?.piGoogle?.enabled === true
    && reg?.dispatch?.googleRoute?.mandatoryAllRoutes === true;
}

export function isConfidentialSession({ body = {}, prompt = '', purpose = '', scope = '', requirement = null, project = null, workspace = null } = {}) {
  if (body?.confidential === true) return true;
  if (typeof workspace?.path === 'string' && CONFIDENTIAL_PATH_RE.test(workspace.path)) return true;
  const text = withoutGuards([
    project?.name,
    requirement?.title,
    requirement?.details,
    body?.name,
    purpose,
    scope,
  ].filter((x) => typeof x === 'string' && x.trim()).join('\n'));
  if (CONFIDENTIAL_PATH_RE.test(text) || CONFIDENTIAL_TOPIC_RE.test(text)) return true;
  const plain = withoutGuards(typeof prompt === 'string' ? prompt : '');
  return CONFIDENTIAL_PATH_RE.test(plain);
}

export function isStandingProfile(id, opts = {}) {
  if (typeof id !== 'string') return false;
  const { claudeMax, registry } = resolveRegistryAndSwitch(opts);
  const astraWindow = astraParentWindow(registry, opts.now);
  if (astraWindow && astraWindow.claudePreserved === true) {
    if (isClaudeSubscriptionProfile(id, registry) || /^(?:opus|sonnet|mythos)-/i.test(id)) return false;
    if (astraWindow.allowedParents.includes(id)) {
      const seat = registry?.profiles?.[id];
      if (seat) return registry?.pools?.['chatgpt-sub']?.status === 'active' && seat.pool === 'chatgpt-sub'
        && seat.harness === 'pi' && seat.model === 'gpt-6.3-astra'
        && ['high', 'xhigh'].includes(seat.effort) && seat.effort !== 'max' && !seat.manual;
      return hasAstra(registry, id);
    }
  }
  if ([ASTRA, ASTRA_XHIGH].includes(id)) return hasAstra(registry, id);
  if (id === 'opus-max' || id === 'opus-56-max') return false;
  if (registry?.profiles?.[id]?.effort === 'max') return false;
  if (claudeMax && hasClaudeWorkers(registry) && id === 'opus-56-xhigh') {
    const seat = registry.profiles?.[id];
    return seat?.harness === 'claude' && seat.model === 'claude-opus-5-6'
      && seat.pool === 'claude-ultra' && !seat.manual && id === `opus-56-${seat.effort}`;
  }
  if (claudeMax && hasClaudeWorkers(registry) && /^opus-(medium|high|55-high|xhigh)$/.test(id)) return true;
  if ((claudeMax ? STANDING_ALL_RE : STANDING_CLAUDE_OFF_RE).test(id)) return true;
  return isPiGooglePrimary(registry) && STANDING_PI_GOOGLE_RE.test(id);
}
const EXHAUSTION = new Set([
  'agy_gemini_exhausted', 'agy_3p_exhausted', 'claude_below_reserve', 'claude_hold_active',
  'pi_google_exhausted', 'pi_google_concurrency_cap', 'confidential_route_antigravity',
]);
const GOOGLE_TRANSPORT_SUB_REASONS = new Set([
  'google_route_pi_primary', 'pi_google_exhausted', 'pi_google_concurrency_cap', 'confidential_route_antigravity',
]);
const receivedQuotaSignal = (v) => v?.raw?.schema === 'laa.quota-gate.v1' && EXHAUSTION.has(v.reason);

export async function admitRoute(plan, { check, offered, quotaError, workParent = true }) {
  if (plan.hold) throw new BridgeError(409, plan.hold, 'automatic launch held for parent review');
  const first = offered(plan.profile);
  if (!first) {
    if (!workParent && !isFixedWorkProfile(plan.profile) && plan.fallback && offered(plan.fallback)) {
      const alternate = await check(plan.fallback);
      if (alternate?.decision !== 'allow') throw quotaError(alternate ?? {});
      return { offered: offered(plan.fallback), substitution: { requestedProfile: plan.profile, resolvedProfile: plan.fallback, reason: 'primary_not_offered', resetsAt: null } };
    }
    throw quotaError({ reason: 'auto_route_not_offered' });
  }
  const verdict = await check(plan.profile);
  if (verdict?.decision === 'allow') return { offered: first };
  if (isFixedWorkProfile(plan.profile)) throw quotaError(verdict ?? {});
  if (verdict?.decision === 'substitute'
    && GOOGLE_TRANSPORT_SUB_REASONS.has(verdict.reason)
    && verdict.profile && verdict.profile !== plan.profile) {
    const sub = offered(verdict.profile);
    if (sub && (!workParent || sameNeonTransport(plan.profile, sub, verdict.reason))) {
      return {
        offered: sub,
        substitution: verdict.substitution ?? {
          requestedProfile: plan.profile,
          resolvedProfile: verdict.profile,
          reason: verdict.reason ?? null,
          resetsAt: verdict.resetsAt ?? null,
        },
      };
    }
  }
  if (workParent || !plan.fallback || !receivedQuotaSignal(verdict) || !offered(plan.fallback)) throw quotaError(verdict ?? {});
  const alternate = await check(plan.fallback);
  if (alternate?.decision !== 'allow') throw quotaError(alternate ?? {});
  return { offered: offered(plan.fallback), substitution: { requestedProfile: plan.profile, resolvedProfile: plan.fallback,
    reason: verdict.reason ?? null, resetsAt: verdict.resetsAt ?? null } };
}
