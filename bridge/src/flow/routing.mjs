// The design adviser proposes a package; only this gate assigns its Work parent.
// Apply at design and dispatch, including saved packages and prior fallback records.
import { astraParentWindow } from '../sessions/work-parents.mjs';

export const FLOW_PARENTS = Object.freeze(['neon-high', 'neon-xhigh']);
export const ASTRA_FLOW_PARENTS = Object.freeze(['pi-gpt-6.3-astra-high', 'pi-gpt-6.3-astra-xhigh']);
export const XHIGH_REASONS = Object.freeze(['visual-design', 'hard-optimization', 'owner-explicit']);

const HARD = /最適化|高速化|低遅延|並行制御|競合状態|デッドロック|全面再設計|難所|難しい|複雑|全面刷新|Gazania|Triteleia|トレード|自動売買|\b(?:optimi[sz]\w*|performance|latency|architecture|concurrency|race condition|deadlock|complex|trading)\b/iu;
const TRADING = /\b(?:gazania|triteleia|trading|backtest)\b|トレード|売買|相場分析|取引検証/iu;
const DESIGN = /Astrantia|\biris\b|動画|モーション|映像|動画学習|\b(?:UI|UX|video|motion|studio)\b|visual|design (?:a |the )?(?:logo|layout|ui)|branding|typography|logo|illustration|見た目|デザイン|ロゴ|配色|ブランド|キービジュアル|\b3d\b/iu;
const OWNER_XHIGH = /x\s?high|エックスハイ/iu;
const text = (...parts) => parts.filter(part => typeof part === 'string' && part).join('\n');

export function activeFlowParents({ registry, now } = {}) {
  const window = astraParentWindow(registry, now);
  if (!window) return FLOW_PARENTS;
  const allowed = window.allowedParents ?? [];
  const astra = ASTRA_FLOW_PARENTS.filter((id) => allowed.includes(id));
  return Object.freeze(astra);
}

export function ownerAskedXhigh(request = {}) {
  // Details and generated briefs often quote profile IDs, so do not infer owner intent from them.
  return OWNER_XHIGH.test(text(request.ownerText, request.title));
}

export function routePackageProfile(pkg, { request = {}, size = null, allowedProfiles, registry, now } = {}) {
  const from = pkg?.profile;
  const parents = allowedProfiles ?? activeFlowParents({ registry, now });
  const window = astraParentWindow(registry, now);
  const body = text(pkg?.title, pkg?.purpose, request.title);
  const trading = TRADING.test(body);
  const design = DESIGN.test(body);
  const elevated = ownerAskedXhigh(request) || ['L', 'XL'].includes(String(size).trim().toUpperCase())
    || HARD.test(body);
  const astraHigh = 'pi-gpt-6.3-astra-high';
  const astraXhigh = 'pi-gpt-6.3-astra-xhigh';
  if (window) {
    // Saved proposals and stale allowedProfiles cannot override the live window.
    const large = ['L', 'LARGE', 'XL', 'APEX'].includes(String(size ?? request.size).trim().toUpperCase());
    // Size alone cannot grant XHigh unless the active registry explicitly says so.
    const profile = (trading || design || (large && window.parentLarge === astraXhigh)) ? astraXhigh : astraHigh;
    const rule = profile === from ? null : 'astra_parent_window';
    return { profile, rule, from };
  }
  const profile = elevated && parents?.includes('neon-xhigh') ? 'neon-xhigh' : 'neon-high';
  const rule = profile === from ? null : from === 'neon-xhigh' ? 'xhigh_unjustified' : 'neon_parent';
  return { profile, rule, from };
}
