// Shared by automatic Session grading and adviser-generated implementation packages.
export const STUDIO_PROFILE = 'pi-gpt-6.3-astra-max';
export const isStudioProduction = (text) => /Astrantia|アストランティア|\bIris\b.*(?:design|critique|デザイン|講評)|(?:PR|解説)動画|動画(?:編集|生成|学習)|3D(?:制作|作成|生成|デザイン|モデリング)|\b(?:3d (?:design|model(?:l?ing)?|production)|video (?:editing|generation|learning))\b/iu.test(text);
export const isFixedWorkProfile = (id) => /^(?:pi-(?:gpt-|neon-|hydrogen-)|dots-)/u.test(id);
