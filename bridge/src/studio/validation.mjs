// The mobile intake's accepted subset. Keep in step with Studio's
// src/shared/mobile.ts; reject unknown keys rather than silently changing intent.
import { BridgeError } from '../errors.mjs';

const uuid = /^([0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}|00000000-0000-0000-0000-000000000000|ffffffff-ffff-ffff-ffff-ffffffffffff)$/i;
const entity = /^[a-zA-Z0-9-]{1,100}$/;
const object = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);
const exact = (v, required, optional = []) => object(v) && required.every((k) => Object.hasOwn(v, k)) &&
  Object.keys(v).every((k) => required.includes(k) || optional.includes(k));
const nonnegative = (v) => Number.isSafeInteger(v) && v >= 0;
const string = (v, max) => typeof v === 'string' && v.length <= max;
const invalid = () => { throw new BridgeError(400, 'studio_payload_invalid', 'Studio request does not match the intake contract'); };

export function validateRequest(value) {
  if (!exact(value, ['id', 'projectId', 'expectedRevision', 'prompt'], ['create', 'principle', 'generate']) ||
      typeof value.id !== 'string' || !uuid.test(value.id) || typeof value.projectId !== 'string' || !entity.test(value.projectId) || !nonnegative(value.expectedRevision) ||
      typeof value.prompt !== 'string') invalid();
  const { create, principle, generate, ...request } = value;
  if (create !== undefined && generate !== undefined) invalid();
  const prompt = value.prompt.trim();
  if (!prompt || prompt.length > (generate === undefined ? 10000 : 6000)) invalid();
  let normalizedGenerate;
  if (generate !== undefined) {
    if (!/^atelier-\d{6}$/.test(value.projectId)) invalid();
    if (!exact(generate, ['kind', 'provider'], ['aspect', 'stylePack', 'model', 'sourceAssetId', 'target'])) invalid();
    const { kind, provider, aspect, stylePack, model, sourceAssetId, target } = generate;
    const visualOptions = aspect !== undefined || stylePack !== undefined || model !== undefined;
    if (kind === 'image' || kind === 'video') {
      if (!['google-ultra', 'colab-ultra'].includes(provider) || sourceAssetId !== undefined || target !== undefined ||
          (aspect !== undefined && !['1:1', '4:5', '16:9', '9:16'].includes(aspect)) ||
          (stylePack !== undefined && (typeof stylePack !== 'string' || !/^[a-z0-9][a-z0-9-]{1,62}$/.test(stylePack))) ||
          (model !== undefined && (provider !== 'colab-ultra' || model !== (kind === 'image' ? 'chroma1-hd' : 'wan2.2-ti2v-5b')))) invalid();
    } else if (kind === 'audio') {
      if (provider !== 'google-ultra' || visualOptions || sourceAssetId !== undefined || target !== undefined) invalid();
    } else if (kind === 'upscale') {
      if (!['colab-ultra', 'local'].includes(provider) || visualOptions || typeof sourceAssetId !== 'string' ||
          !entity.test(sourceAssetId) || !['2k', '4k', '8k'].includes(target)) invalid();
    } else invalid();
    // Wire replay compares the validated bodies structurally. Never inject defaults.
    normalizedGenerate = Object.fromEntries(Object.entries(generate).filter(([, item]) => item !== undefined));
  }
  if (create !== undefined && (!exact(create, ['title'], ['intent']) ||
      typeof create.title !== 'string' || !create.title.trim() || create.title.trim().length > 300 ||
      (create.intent !== undefined && !['document', 'diagram', 'web'].includes(create.intent)) ||
      value.projectId !== value.id || value.expectedRevision !== 0)) invalid();
  if (principle !== undefined && (!exact(principle, ['id', 'version', 'revision']) ||
      typeof principle.id !== 'string' || !entity.test(principle.id) || !string(principle.version, 100) || !nonnegative(principle.revision))) invalid();
  return { ...request, prompt, ...(create === undefined ? {} : { create: { title: create.title.trim(),
    ...(create.intent === undefined ? {} : { intent: create.intent }) } }),
    ...(principle === undefined ? {} : { principle }), ...(normalizedGenerate === undefined ? {} : { generate: normalizedGenerate }) };
}

export function validateAction(value) {
  if (!object(value) || typeof value.id !== 'string' || !uuid.test(value.id)) invalid();
  if (value.action === 'resume' && exact(value, ['action', 'id'])) {
    throw new BridgeError(409, 'studio_resume_unsupported', 'Studio cannot resume; create a new request from the latest revision');
  }
  if (value.action === 'stop' && exact(value, ['action', 'id'])) return value;
  if (value.action !== 'answer' || !exact(value, ['action', 'id', 'approvalId', 'accept', 'content'], ['persist']) ||
      typeof value.approvalId !== 'string' || !uuid.test(value.approvalId) || typeof value.accept !== 'boolean' || !object(value.content) ||
      (value.persist !== undefined && typeof value.persist !== 'boolean')) invalid();
  if (!Object.entries(value.content).every(([key, item]) => key.length <= 100 &&
      ((typeof item === 'string' && item.length <= 4000) || typeof item === 'boolean' ||
       (typeof item === 'number' && Number.isFinite(item))))) invalid();
  return { ...value, persist: value.persist ?? false };
}

export function validateReview(value) {
  if (!exact(value, ['id', 'projectId', 'revision', 'target'], ['verdict', 'comment']) ||
      typeof value.id !== 'string' || !uuid.test(value.id) ||
      typeof value.projectId !== 'string' || !entity.test(value.projectId) || !nonnegative(value.revision)) invalid();
  const target = value.target;
  if (!object(target) || !(
    (target.kind === 'project' && exact(target, ['kind'])) ||
    (target.kind === 'page' && exact(target, ['kind', 'id']) && typeof target.id === 'string' && entity.test(target.id)) ||
    (target.kind === 'version' && exact(target, ['kind', 'id']) && typeof target.id === 'string' && /^[a-f0-9]{64}$/.test(target.id))
  )) invalid();
  const verdict = value.verdict ?? undefined;
  const comment = value.comment ?? undefined;
  if ((verdict !== undefined && !['adopt', 'revise', 'reject'].includes(verdict)) ||
      (comment !== undefined && !string(comment, 4000)) ||
      (verdict === undefined && (comment === undefined || !comment.trim()))) invalid();
  return { id: value.id, projectId: value.projectId, revision: value.revision, target,
    ...(verdict === undefined ? {} : { verdict }), ...(comment === undefined ? {} : { comment }) };
}

export function parseBody(raw) {
  try { return JSON.parse(raw.toString('utf8')); } catch { return invalid(); }
}
