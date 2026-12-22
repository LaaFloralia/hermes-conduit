// Shared by automatic Session grading and adviser-generated implementation packages.
export const STUDIO_PROFILE = 'pi-gpt-6.3-astra-xhigh';
export const isStudioProduction = (text) => /Astrantia|アストランティア|\bIris\b.*(?:design|critique|デザイン|講評)|(?:PR|解説)動画|動画(?:編集|生成|学習)|3D(?:制作|作成|生成|デザイン|モデリング)|\b(?:3d (?:design|model(?:l?ing)?|production)|video (?:editing|generation|learning))\b/iu.test(text);
// ChatGPT Pi Astra (retired Dots prefix) and owner-manual OpenCode Go DS1214 Fast / Ember 1.1 / Refuseless DS1214 Abliterated remain fixed (zero silent substitution); Pi Google (pi-neon-*, pi-hydrogen-*) overflows/fails over cleanly to Antigravity.
export const isFixedWorkProfile = (id) => /^(?:pi-gpt-|dots-|pi-deepseek-flash-fast-|pi-muse-ember-1\.1-go-|pi-deepseek-1214-abliterated-)/u.test(id);
