// The design adviser proposes a package; only this gate assigns its Work parent.
// Apply at design and dispatch, including saved packages and prior fallback records.
export const FLOW_PARENTS = Object.freeze(['neon-high', 'neon-xhigh']);
export const XHIGH_REASONS = Object.freeze(['visual-design', 'hard-optimization', 'owner-explicit']);

const HARD = /最適化|高速化|低遅延|並行制御|競合状態|デッドロック|全面再設計|難所|難しい|複雑|全面刷新|Gazania|Triteleia|トレード|自動売買|\b(?:optimi[sz]\w*|performance|latency|architecture|concurrency|race condition|deadlock|complex|trading)\b/iu;
const OWNER_XHIGH = /x\s?high|エックスハイ/iu;
const text = (...parts) => parts.filter(part => typeof part === 'string' && part).join('\n');

export function ownerAskedXhigh(request = {}) {
  // Details and generated briefs often quote profile IDs, so do not infer owner intent from them.
  return OWNER_XHIGH.test(text(request.ownerText, request.title));
}

export function routePackageProfile(pkg, { request = {}, size = null, allowedProfiles = FLOW_PARENTS } = {}) {
  const from = pkg?.profile;
  const elevated = ownerAskedXhigh(request) || ['L', 'XL'].includes(String(size).trim().toUpperCase())
    || HARD.test(text(pkg?.title, pkg?.purpose, request.title));
  const profile = elevated && allowedProfiles?.includes('neon-xhigh') ? 'neon-xhigh' : 'neon-high';
  const rule = profile === from ? null : from === 'neon-xhigh' ? 'xhigh_unjustified' : 'neon_parent';
  return { profile, rule, from };
}
