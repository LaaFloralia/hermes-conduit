// Deterministic seat gate for requirement-flow packages (owner policy 2026-12-06).
// The design adviser proposes a profile per package; this gate is the last word
// before a package is stored and again right before it is dispatched, so queued
// packages pick up the rule too. Explicit Pi choices, the temporary Gemini API
// override and recorded dispatch fallbacks are preserved.

import { claudeMaxEnabledFromFile, isClaudeSubscriptionProfile } from '../sessions/options.mjs';
import { isStudioProduction, is3D, important3D, googleExhausted } from '../sessions/assignment.mjs';

export const XHIGH_REASONS = Object.freeze(['visual-design', 'hard-optimization', 'owner-explicit']);

const VISUAL = /デザイン|見た目|ビジュアル|ブランド|配色|タイポ|書体|ロゴ|モーション|アニメ|Studio|Astrantia|3D|立体|動画|映像|写真|画像|イラスト|審美|ミニゲーム|\b(?:visual|design|branding|motion|animation|typography|illustration)\b/iu;
const HARD = /最適化|高速化|性能|パフォーマンス|低遅延|アーキテクチャ|全面設計|再設計|並行制御|競合状態|デッドロック|\b(?:optimi[sz]\w*|performance|latency|architecture|concurrency|race condition|deadlock)\b/iu;
const OWNER_XHIGH = /x\s?high|エックスハイ/iu;
const LIGHT = /文書|ドキュメント|記録|台帳|一覧|棚卸|整理|文言|改名|リンク|メモ|静穏|正本|置換|明記|README|\b(?:docs?|follow-?ups?|triage|config)\b|設定/iu;
const HEAVY = /実装|移行|統合|配信|実機|基盤|ランタイム|リファクタ|ガード|パイプライン|自動|監査|検証|アプリ|UI|画面|ゲーム|ビルド|音声|通話|\b(?:runtime|refactor|build|implement\w*)\b/iu;

const OWNER_OPUS_MAX = /opus[\s-]*max|オパス[\s・]*マックス/iu;
const RETIRED_OPUS_OR_SONNET_RE = /^(?:agy-)?(?:opus|sonnet)-/i;

const text = (...parts) => parts.filter((part) => typeof part === 'string' && part).join('\n');

export function ownerAskedXhigh(request = {}) {
  // The owner's own words only: the design brief and policy text quote profile ids.
  return OWNER_XHIGH.test(text(request.ownerText, request.title));
}

export function ownerAskedOpusMax(request = {}) {
  return OWNER_OPUS_MAX.test(text(request.ownerText, request.title));
}

function opusMaxJustified(pkg, request) {
  if (ownerAskedOpusMax(request)) return 'owner-explicit';
  const own = text(pkg.title, pkg.purpose);
  if (HARD.test(own) || HEAVY.test(own)) return 'heavy-seat';
  return null;
}

function xhighJustified(pkg, request) {
  if (ownerAskedXhigh(request)) return 'owner-explicit';
  if (VISUAL.test(pkg.title ?? '')) return 'visual-design';
  if (HARD.test(pkg.title ?? '')) return 'hard-optimization';
  // An adviser may state the reason; it must be corroborated by the package's own words.
  const stated = XHIGH_REASONS.includes(pkg.xhighReason) ? pkg.xhighReason : null;
  const own = text(pkg.title, pkg.purpose);
  if (stated === 'visual-design' && VISUAL.test(own)) return stated;
  if (stated === 'hard-optimization' && HARD.test(own)) return stated;
  return null;
}

export function isLightPackage(pkg) {
  const title = pkg.title ?? '';
  return LIGHT.test(title) && !HEAVY.test(title) && !VISUAL.test(title) && !HARD.test(title);
}

// Returns { profile, rule, from } — `rule` is null when the profile is unchanged.
export function routePackageProfile(pkg, { request = {}, size = null, allowedProfiles = null, apiOverride = false, synthesized = false, claudeMax, modelsFile } = {}) {
  const from = pkg?.profile;
  const keep = { profile: from, rule: null, from };
  if (allowedProfiles?.length === 1 && allowedProfiles[0] === 'pi-gpt-6.3-astra-high')
    return from === allowedProfiles[0] ? keep : { profile: allowedProfiles[0], rule: 'astra_parent', from };
  if (typeof from !== 'string' || !from) return keep;
  const claudeMaxActive = typeof claudeMax === 'boolean'
    ? claudeMax
    : claudeMaxEnabledFromFile(modelsFile ? { file: modelsFile } : undefined);
  if (claudeMaxActive && !apiOverride && allowedProfiles?.includes('opus-high') && allowedProfiles.includes('opus-xhigh')) {
    const topic = text(pkg.title, pkg.purpose, request.title, request.details);
    const visual = is3D(topic) || /UI|UX|デザイン|visual design/iu.test(topic) || isStudioProduction(topic) || VISUAL.test(topic);
    const critical = size === 'XL' || ownerAskedXhigh(request) || /Gazania|Triteleia|トレード|自動売買|trading/iu.test(topic);
    const hard = size === 'L' || /難所|難しい|複雑|全面刷新|\bcomplex\b/iu.test(topic);
    const interim = googleExhausted({ enabled: true, activation: 'other_meters_exhausted' });
    const profile = visual || interim
      ? (important3D(topic) || critical ? 'opus-xhigh' : hard ? 'opus-high' : 'opus-medium')
      : (critical || hard ? 'neon-xhigh' : 'neon-high');
    if (allowedProfiles.includes(profile)) return profile === from ? keep : { profile, rule: visual || interim ? 'claude_work' : 'neon_parent', from };
  }
  // Flow packages can contain saved or agent-proposed seats from before the manual-only cap.
  if (claudeMaxActive && ['opus-max', 'opus-56-max'].includes(from) && allowedProfiles?.includes('opus-xhigh')) {
    return { profile: 'opus-xhigh', rule: 'opus_max_manual_only', from };
  }
  if (apiOverride || pkg.profileFallback) return keep;
  if (from === 'pi-gpt-6.3-astra-max' || from === 'pi-gpt-6.3-astra-high') {
    const allowedAstraSub = (id) => !RETIRED_OPUS_OR_SONNET_RE.test(id)
      && (claudeMaxActive || !isClaudeSubscriptionProfile(id))
      && (!Array.isArray(allowedProfiles) || allowedProfiles.includes(id));
    const pickNeon = (...candidates) => candidates.find((id) => allowedAstraSub(id)) ?? null;
    const norm = typeof size === 'string' ? size.trim().toUpperCase() : null;
    const ownerXh = ownerAskedXhigh(request);
    const bodyText = text(pkg.title, pkg.purpose);
    const wantXhigh = from === 'pi-gpt-6.3-astra-max'
      && (ownerXh || (norm !== 'S' && norm !== 'M' && (isStudioProduction(bodyText) || VISUAL.test(bodyText) || HARD.test(bodyText) || norm === 'L')));
    const target = wantXhigh ? pickNeon('neon-xhigh', 'neon-high') : pickNeon('neon-high', 'neon-xhigh');
    if (target) return { profile: target, rule: 'parent_orchestrator_neon_only', from };
    return keep;
  }
  if (from.startsWith('pi-')) return keep;
  if (claudeMaxActive && from.startsWith('mythos-')) return keep;
  const allowed = (id) => !RETIRED_OPUS_OR_SONNET_RE.test(id)
    && (claudeMaxActive || !isClaudeSubscriptionProfile(id))
    && (!Array.isArray(allowedProfiles) || allowedProfiles.includes(id));
  const firstAllowed = (...candidates) => candidates.find((id) => allowed(id)) ?? null;
  const move = (profile, rule) => (profile && allowed(profile) && profile !== from ? { profile, rule, from } : keep);
  const normSize = typeof size === 'string' ? size.trim().toUpperCase() : null;
  const ownerXhigh = ownerAskedXhigh(request);
  const simpleTarget = firstAllowed('helium-high', 'helium-medium', 'hydrogen-high', 'hydrogen-medium', 'neon-high');
  const work = text(pkg.title, pkg.purpose);
  // Owner 2026-12-12: ALL parent flow packages (including Astrantia/Iris, Studio, 3D, video,
  // trading, and implementation) default to Neon (Pi Google primary via quota-gate), reserving
  // GPT-6.3 Astra (high/max) for advisers and high-leverage subagents.
  if (/^(?:neon|helium|hydrogen)-/.test(from)) {
    if (isStudioProduction(work)) {
      const studioTarget = (!ownerXhigh && (normSize === 'S' || normSize === 'M'))
        ? firstAllowed('neon-high', 'neon-xhigh')
        : firstAllowed('neon-xhigh', 'neon-high');
      return move(studioTarget, 'studio_neon_parent');
    }
    if (/統括|日本語|文案|執筆|文章|コピーライティング|原稿|orchestrat|copywriting/iu.test(work)) {
      return move(ownerXhigh ? 'neon-xhigh' : 'neon-high', 'neon_writing_coordination');
    }
  }
  if (!claudeMaxActive && from.startsWith('mythos-')) {
    return move(firstAllowed('neon-xhigh', 'neon-high', 'helium-high', 'hydrogen-high'), 'claude_max_off');
  }
  // Owner 2026-12-11: Claude Opus/Sonnet (direct and Antigravity 3p) are retired from active flow routing.
  if (RETIRED_OPUS_OR_SONNET_RE.test(from)) {
    const retireRule = claudeMaxActive ? 'opus_retired' : 'claude_max_off';
    if (from === 'opus-max') {
      if (!ownerXhigh && normSize === 'S') return move(simpleTarget, retireRule);
      if (!ownerXhigh && normSize === 'M') return move(firstAllowed('neon-high', 'helium-high', 'hydrogen-high'), retireRule);
      const reason = opusMaxJustified(pkg, request);
      return move(reason ? firstAllowed('neon-xhigh', 'neon-high', 'helium-high', 'hydrogen-high') : firstAllowed('neon-high', 'helium-high', 'hydrogen-high'), retireRule);
    }
    if (from === 'opus-high' || from === 'agy-opus-high' || from === 'sonnet-high' || from === 'agy-sonnet-high') {
      return move(firstAllowed('neon-high', 'helium-high', 'hydrogen-high'), retireRule);
    }
    return move(simpleTarget, retireRule);
  }
  if (from === 'neon-xhigh') {
    if (!ownerXhigh && normSize === 'S') return move(simpleTarget, 'small_size_caps_xhigh');
    if (!ownerXhigh && normSize === 'M') return move(firstAllowed('neon-high', 'helium-high', 'hydrogen-high'), 'medium_size_caps_xhigh');
    const reason = xhighJustified(pkg, request);
    return reason ? { ...keep, reason } : move('neon-high', 'xhigh_unjustified');
  }
  if (from === 'neon-high') {
    if (!ownerXhigh && normSize === 'S' && !HEAVY.test(pkg.title ?? '')) {
      return move(simpleTarget, 'small_flow_to_hydrogen');
    }
    if (synthesized && !VISUAL.test(pkg.title ?? '') && !HARD.test(pkg.title ?? '') && !ownerXhigh) {
      return move(simpleTarget, 'small_flow_to_hydrogen');
    }
    if (isLightPackage(pkg)) {
      return move(simpleTarget, 'light_to_hydrogen');
    }
  }
  return keep;
}
