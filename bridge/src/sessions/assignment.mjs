// Shared by automatic Session grading and adviser-generated implementation packages.
import { readFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';

// Read the same hysteresis receipt used by Monet. The plan being installed does not activate it.
export function googleExhausted(plan, env = process.env) {
  if (!plan?.enabled) return false;
  if (plan.activation !== 'google_exhausted') return !plan.activation;
  if (['healthy', 'exhausted'].includes(env.LAA_GOOGLE_STATE)) return env.LAA_GOOGLE_STATE === 'exhausted';
  try {
    const dir = env.LAA_HERMES_QUOTA_STATE || join(homedir(), '.local/state/laa-hermes-quota');
    return JSON.parse(readFileSync(join(dir, 'google-state.json'), 'utf8')).state === 'exhausted';
  } catch { return false; }
}

export const is3D = text => /3[DＤ]|３[DＤ]|三次元|立体造形|モデリング|Blender|RealityKit|SceneKit|\.usdz\b|\.glb\b/iu.test(text);
export const important3D = text => is3D(text)
  && !/重要で(?:は)?ない|重要ではなく|Max(?:は)?(?:不要|禁止)|not (?:critical|important)/iu.test(text)
  && /最重要|重要(?:な|度が高い)?[ 　]*(?:[3３][DＤ]|立体|モデリング)|(?:[3３][DＤ]|立体|モデリング).{0,12}(?:が重要|は重要|本番品質|最高品質|最終納品)|\b(?:important|critical|hero|flagship|production[- ]quality)\s+3d\b/iu.test(text);
export const STUDIO_PROFILE = 'opus-medium';
export const isStudioProduction = (text) => /Astrantia|アストランティア|\bIris\b.*(?:design|critique|デザイン|講評)|(?:PR|解説)動画|動画(?:編集|生成|学習)|3D(?:制作|作成|生成|デザイン|モデリング)|\b(?:3d (?:design|model(?:l?ing)?|production)|video (?:editing|generation|learning))\b/iu.test(text);
// ChatGPT Pi Astra (retired Dots prefix) and owner-manual OpenCode Go DS1214 Fast / Ember 1.1 / Refuseless DS1214 Abliterated remain fixed (zero silent substitution); Pi Google (pi-neon-*, pi-hydrogen-*) overflows/fails over cleanly to Antigravity.
export const isFixedWorkProfile = (id) => /^(?:pi-gpt-|dots-|pi-deepseek-flash-fast-|pi-muse-ember-1\.1-go-|pi-deepseek-1214-abliterated-)/u.test(id);
