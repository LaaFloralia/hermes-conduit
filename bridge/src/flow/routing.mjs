// Deterministic seat gate for requirement-flow packages (owner policy 2026-12-06).
// The design adviser proposes a profile per package; this gate is the last word
// before a package is stored and again right before it is dispatched, so queued
// packages pick up the rule too. It only ever moves a package to a cheaper or
// equal tier, never to Mythos, never away from a Mythos seat, and it leaves the
// temporary Gemini API override and dispatch fallbacks alone.
//
//   neon-xhigh   kept only for visual design / Studio / motion, hard optimization
//                or architecture, or an owner who asked for XHigh in words;
//                anything else becomes neon-high (the default parent).
//   opus-*       Claude subscription Opus is asked for as Antigravity 3p Opus
//                first (agy-opus-*); laa-quota-gate substitutes opus-* back when
//                3p is closed, so 3p headroom is spent before the Claude plan.
//   neon-high    a light package (docs, ledger, records, renames, settings) with
//                no implementation signal goes to agy-opus-medium.
//   synthesized  a flow small enough to skip the adviser is light by definition
//                and starts on agy-opus-medium unless it is visual or hard.

import { claudeMaxEnabledFromFile, isClaudeSubscriptionProfile } from '../sessions/options.mjs';

export const XHIGH_REASONS = Object.freeze(['visual-design', 'hard-optimization', 'owner-explicit']);

const VISUAL = /デザイン|見た目|ビジュアル|ブランド|配色|タイポ|書体|ロゴ|モーション|アニメ|Studio|Astrantia|3D|立体|動画|映像|写真|画像|イラスト|審美|ミニゲーム|\b(?:visual|design|branding|motion|animation|typography|illustration)\b/iu;
const HARD = /最適化|高速化|性能|パフォーマンス|低遅延|アーキテクチャ|全面設計|再設計|並行制御|競合状態|デッドロック|\b(?:optimi[sz]\w*|performance|latency|architecture|concurrency|race condition|deadlock)\b/iu;
const OWNER_XHIGH = /x\s?high|エックスハイ/iu;
const LIGHT = /文書|ドキュメント|記録|台帳|一覧|棚卸|整理|文言|改名|リンク|メモ|静穏|正本|置換|明記|README|\b(?:docs?|follow-?ups?|triage|config)\b|設定/iu;
const HEAVY = /実装|移行|統合|配信|実機|基盤|ランタイム|リファクタ|ガード|パイプライン|自動|監査|検証|アプリ|UI|画面|ゲーム|ビルド|音声|通話|\b(?:runtime|refactor|build|implement\w*)\b/iu;

const AGY_FIRST = Object.freeze({ 'opus-medium': 'agy-opus-medium', 'opus-high': 'agy-opus-high' });
const OWNER_OPUS_MAX = /opus[\s-]*max|オパス[\s・]*マックス/iu;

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
  if (typeof from !== 'string' || !from) return keep;
  const claudeMaxActive = typeof claudeMax === 'boolean'
    ? claudeMax
    : claudeMaxEnabledFromFile(modelsFile ? { file: modelsFile } : undefined);
  if (apiOverride || from.startsWith('pi-') || pkg.profileFallback) return keep;
  if (claudeMaxActive && from.startsWith('mythos-')) return keep;
  const allowed = (id) => (claudeMaxActive || !isClaudeSubscriptionProfile(id))
    && (!Array.isArray(allowedProfiles) || allowedProfiles.includes(id));
  const firstAllowed = (...candidates) => candidates.find((id) => allowed(id)) ?? null;
  const move = (profile, rule) => (profile && allowed(profile) && profile !== from ? { profile, rule, from } : keep);
  const normSize = typeof size === 'string' ? size.trim().toUpperCase() : null;
  const ownerXhigh = ownerAskedXhigh(request);
  const simpleTarget = claudeMaxActive ? firstAllowed('agy-opus-medium', 'hydrogen-high', 'neon-high') : firstAllowed('agy-opus-medium', 'hydrogen-high', 'hydrogen-medium', 'neon-high');
  if (!claudeMaxActive && isClaudeSubscriptionProfile(from)) {
    if (from.startsWith('mythos-')) {
      return move(firstAllowed('neon-xhigh', 'neon-high', 'hydrogen-high'), 'claude_max_off');
    }
    if (from === 'opus-max') {
      const reason = opusMaxJustified(pkg, request);
      if (reason) return move(firstAllowed('neon-xhigh', 'agy-opus-high', 'neon-high', 'hydrogen-high'), 'claude_max_off');
      const target = firstAllowed('agy-opus-high', 'neon-high', 'hydrogen-high');
      return move(target, target === 'agy-opus-high' ? 'opus_max_unjustified' : 'claude_max_off');
    }
    if (from === 'opus-high') {
      const target = firstAllowed('agy-opus-high', 'neon-high', 'hydrogen-high');
      return move(target, target === 'agy-opus-high' ? 'agy_3p_first' : 'claude_max_off');
    }
    if (from === 'opus-medium') {
      const target = firstAllowed('agy-opus-medium', 'hydrogen-high', 'hydrogen-medium', 'neon-high');
      return move(target, target === 'agy-opus-medium' ? 'agy_3p_first' : 'claude_max_off');
    }
    const target = firstAllowed('agy-opus-medium', 'hydrogen-high', 'hydrogen-medium', 'neon-high');
    return move(target, 'claude_max_off');
  }
  if (AGY_FIRST[from]) return move(AGY_FIRST[from], 'agy_3p_first');
  if (from === 'opus-max') {
    if (!ownerXhigh && normSize === 'S') return move(simpleTarget, 'small_size_caps_opus_max');
    if (!ownerXhigh && normSize === 'M') return move(firstAllowed('agy-opus-high', 'neon-high', 'opus-high', 'hydrogen-high'), 'medium_size_caps_opus_max');
    const reason = opusMaxJustified(pkg, request);
    return reason ? { ...keep, reason } : move('agy-opus-high', 'opus_max_unjustified');
  }
  if (from === 'neon-xhigh') {
    if (!ownerXhigh && normSize === 'S') return move(simpleTarget, 'small_size_caps_xhigh');
    if (!ownerXhigh && normSize === 'M') return move(firstAllowed('neon-high', 'hydrogen-high'), 'medium_size_caps_xhigh');
    const reason = xhighJustified(pkg, request);
    return reason ? { ...keep, reason } : move('neon-high', 'xhigh_unjustified');
  }
  if (from === 'neon-high') {
    if (!ownerXhigh && normSize === 'S' && !HEAVY.test(pkg.title ?? '')) {
      return move(simpleTarget, simpleTarget === 'agy-opus-medium' ? 'small_flow_to_opus' : 'small_flow_to_hydrogen');
    }
    if (synthesized && !VISUAL.test(pkg.title ?? '') && !HARD.test(pkg.title ?? '') && !ownerXhigh) {
      return move(simpleTarget, simpleTarget === 'agy-opus-medium' ? 'small_flow_to_opus' : 'small_flow_to_hydrogen');
    }
    if (isLightPackage(pkg)) {
      return move(simpleTarget, simpleTarget === 'agy-opus-medium' ? 'light_to_opus' : 'light_to_hydrogen');
    }
  }
  return keep;
}
