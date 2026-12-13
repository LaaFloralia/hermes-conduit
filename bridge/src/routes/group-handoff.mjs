// 1-on-1 staff chat/call handoff route: validates and formats a message from a
// 1:1 staff conversation into an All Staff handoff payload and returns
// `handoffMessage` to the authenticated Hortensia caller (mirroring
// `all-staff-followups.mjs` so Bridge itself never writes directly to All Staff).

import { createHash } from 'node:crypto';
import { join } from 'node:path';
import { badRequest } from '../errors.mjs';
import { createJsonFile, parseObjectBody } from './state-file.mjs';

export const STAFF_DISPLAY_NAMES = Object.freeze({
  'laa-monet': 'Monet',
  'laa-cmo': 'Flora',
  'laa-cfo': 'Morgan',
  'laa-cpo': 'Kepler',
  'laa-cto': 'Ada',
  'laa-clo': 'Solon',
  'laa-cso': 'Talos',
  'laa-design': 'Iris',
  'laa-researcher': 'Fermi',
  'laa-reviewer': 'Veritas',
  'laa-argus': 'Argus',
  'laa-cro': 'Shannon',
});

const MAX_TEXT_CHARS = 3000;
const MAX_NOTE_CHARS = 500;
const MAX_RECORDS = 50;
const MENTIONS_MONET = /(?:^|[\s「『（(・•\-])[@＠](?:monet|laa-monet|coo)\b/iu;

export function normalizeStaffProfile(profile) {
  if (typeof profile !== 'string') return null;
  const clean = profile.trim().toLowerCase();
  return Object.hasOwn(STAFF_DISPLAY_NAMES, clean) ? clean : null;
}

export function formatAllStaffHandoffMessage({
  fromProfile = 'laa-monet',
  text,
  note = '',
  mentionMonet = true,
} = {}) {
  const speaker = normalizeStaffProfile(fromProfile) ?? 'laa-monet';
  const staffName = STAFF_DISPLAY_NAMES[speaker] ?? speaker;
  const cleanText = String(text ?? '').trim();
  const cleanNote = String(note ?? '').trim();
  const shouldMentionMonet = Boolean(mentionMonet) && speaker !== 'laa-monet';

  const header = shouldMentionMonet
    ? (MENTIONS_MONET.test(cleanText)
      ? `【1対1会話（${staffName}）からの引き継ぎ】`
      : `@Monet 【1対1会話（${staffName}）からの引き継ぎ】`)
    : `【1対1会話（${staffName}）からの共有】`;

  const sections = [header];
  if (cleanNote) sections.push(cleanNote);
  sections.push(cleanText);

  return {
    speaker,
    staffName,
    mentionMonet: shouldMentionMonet,
    handoffMessage: sections.join('\n\n'),
  };
}

export function groupHandoffRoutes({ dir, now = () => Date.now() } = {}) {
  const state = dir
    ? createJsonFile({
        file: join(dir, 'all-staff-handoffs.json'),
        schema: 1,
        initial: () => ({ items: [] }),
      })
    : null;

  return [
    {
      method: 'POST',
      path: '/v1/groups/all-staff/handoff',
      auth: true,
      scope: 'sessions:write',
      idempotent: true,
      bodyLimit: 16_384,
      handler: ({ req, rawBody }) => {
        const body = parseObjectBody(rawBody);
        const allowed = new Set(['fromProfile', 'text', 'note', 'mentionMonet', 'sessionId', 'messageId']);
        if (Object.keys(body).some((k) => !allowed.has(k))) {
          throw badRequest('payload_invalid', 'unexpected field in all-staff handoff request');
        }

        const rawProfile = body.fromProfile === undefined ? 'laa-monet' : body.fromProfile;
        const fromProfile = normalizeStaffProfile(rawProfile);
        if (!fromProfile) {
          throw badRequest('handoff_profile_invalid', 'fromProfile must be a valid LAA staff profile');
        }

        if (typeof body.text !== 'string') {
          throw badRequest('handoff_text_invalid', 'text must be a non-empty string');
        }
        const cleanText = body.text.trim();
        if (!cleanText || [...cleanText].length > MAX_TEXT_CHARS) {
          throw badRequest('handoff_text_invalid', `text must be 1..${MAX_TEXT_CHARS} characters`);
        }

        let cleanNote = '';
        if (body.note !== undefined && body.note !== null) {
          if (typeof body.note !== 'string') {
            throw badRequest('handoff_note_invalid', 'note must be text');
          }
          cleanNote = body.note.trim();
          if ([...cleanNote].length > MAX_NOTE_CHARS) {
            throw badRequest('handoff_note_invalid', `note must be <=${MAX_NOTE_CHARS} characters`);
          }
        }

        const mentionMonet = body.mentionMonet === undefined ? true : Boolean(body.mentionMonet);
        const formatted = formatAllStaffHandoffMessage({
          fromProfile,
          text: cleanText,
          note: cleanNote,
          mentionMonet,
        });

        const idemHeader = typeof req.headers['idempotency-key'] === 'string' ? req.headers['idempotency-key'] : '';
        const sessionRef = typeof body.sessionId === 'string' ? body.sessionId.trim().slice(0, 80) : '';
        const messageRef = typeof body.messageId === 'string' ? body.messageId.trim().slice(0, 80) : '';
        const handoffId = `hnd_${createHash('sha256')
          .update(idemHeader || `${fromProfile}|${sessionRef}|${messageRef}|${formatted.handoffMessage}`, 'utf8')
          .digest('hex')
          .slice(0, 16)}`;

        if (state) {
          const at = new Date(now()).toISOString();
          state.mutate((doc) => {
            doc.items = Array.isArray(doc.items) ? doc.items : [];
            if (!doc.items.some((item) => item.id === handoffId)) {
              doc.items.push({
                id: handoffId,
                at,
                fromProfile: formatted.speaker,
                staffName: formatted.staffName,
                targetGroup: 'all-staff',
                mentionMonet: formatted.mentionMonet,
              });
              if (doc.items.length > MAX_RECORDS) {
                doc.items = doc.items.slice(-MAX_RECORDS);
              }
            }
          });
        }

        return {
          status: 201,
          data: {
            id: handoffId,
            targetGroup: 'all-staff',
            fromProfile: formatted.speaker,
            staffName: formatted.staffName,
            mentionMonet: formatted.mentionMonet,
            handoffMessage: formatted.handoffMessage,
          },
        };
      },
    },
  ];
}
