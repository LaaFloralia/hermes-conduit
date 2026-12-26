// The design adviser proposes a package; only this gate assigns its Work parent.
// Apply at design and dispatch, including saved packages and prior fallback records.
import { astraParentWindow } from '../sessions/work-parents.mjs';

export const FLOW_PARENTS = Object.freeze(['neon-high', 'neon-xhigh']);
export const ASTRA_FLOW_PARENTS = Object.freeze(['pi-gpt-6.3-astra-high', 'pi-gpt-6.3-astra-xhigh']);
export const XHIGH_REASONS = Object.freeze(['visual-design', 'hard-optimization', 'owner-explicit']);

const HARD = /最適化|高速化|低遅延|並行制御|競合状態|デッドロック|全面再設計|難所|難しい|複雑|全面刷新|Gazania|Triteleia|トレード|自動売買|\b(?:optimi[sz]\w*|performance|latency|architecture|concurrency|race condition|deadlock|complex|trading)\b/iu;
const TRADING = /\b(?:gazania|triteleia|trading|backtest)\b|トレード|売買|相場分析|取引検証/iu;
const DESIGN = /Astrantia|動画|モーション|映像|動画学習|\b(?:UI|UX|video|motion|studio)\b|visual|design (?:a |the )?(?:logo|layout|ui)|branding|typography|logo|illustration|見た目|デザイン|ロゴ|配色|ブランド|キービジュアル|\b3d\b/iu;
const OWNER_XHIGH = /x\s?high|エックスハイ/iu;
const EXTREME = /全面再設計|大規模障害復旧|クリティカル.*根治|zero.?day|production.?outage/iu;
const text = (...parts) => parts.filter(part => typeof part === 'string' && part).join('\n');

export function activeFlowParents({ registry, now } = {}) {
  const window = astraParentWindow(registry, now);
  if (!window) return FLOW_PARENTS;
  const allowed = window.allowedParents ?? [];
  const astra = ASTRA_FLOW_PARENTS.filter((id) => allowed.includes(id));
  return Object.freeze([...astra, ...FLOW_PARENTS]);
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
  const astraAllowed = window && parents.includes(astraHigh) && parents.includes(astraXhigh);
  if (astraAllowed) {
    // Explicit important/pinned owners keep Carbon/Neon during the window.
    if (from === 'carbon-high' && parents.includes('carbon-high')) return { profile: 'carbon-high', rule: null, from };
    const explicitImportant = (ownerAskedXhigh(request) || pkg?.xhighReason === 'owner-explicit' || EXTREME.test(body))
      && parents.includes('neon-xhigh');
    if (explicitImportant) {
      return { profile: 'neon-xhigh', rule: from === 'neon-xhigh' ? null : 'neon_parent', from };
    }
    const profile = (trading || design) ? astraXhigh : astraHigh;
    const rule = profile === from ? null : 'astra_parent_window';
    return { profile, rule, from };
  }
  const profile = elevated && parents?.includes('neon-xhigh') ? 'neon-xhigh' : 'neon-high';
  const rule = profile === from ? null : from === 'neon-xhigh' ? 'xhigh_unjustified' : 'neon_parent';
  return { profile, rule, from };
}
