// Internal machine turns never become owner-facing search results, snippets
// or Spotlight rows. Keep the branch conditions in exact parity with
// LAASearchInternalFilter.swift.
const TOKENS = [
  '[laa-internal]',
  '[monet-inbox]',
  '[session-return]',
  '[session-dispatch]',
  '<laa-work-directive>',
  '</laa-work-directive>',
];
const SLIP_SECONDARY_KEYS = ['REQUEST:', 'CHANGED:', 'VERIFIED:', 'RESIDUAL:', 'NEEDS_OWNER:'];
const INTERNAL_KINDS = new Set([
  'internal',
  'hidden',
  'internal_notification',
  'laa_internal',
  'monet_inbox',
  'supervisor_prompt',
  'supervisor_job',
  'session_return',
  'session_dispatch',
]);

export function isInternalText(text, { displayKind, audience } = {}) {
  if (String(audience ?? '').trim().toLowerCase() === 'internal') return true;
  const kind = String(displayKind ?? '').trim().toLowerCase();
  if (INTERNAL_KINDS.has(kind)) return true;
  const body = String(text ?? '').trim();
  if (body === '') return false;
  const lower = body.toLowerCase();
  if (TOKENS.some((token) => lower.includes(token))) return true;
  if (body.includes('Origin / owner: laa-bridge') || body.includes('Client request ID: laa-bridge-')) return true;
  if (body.includes('You are Monet running an autonomous supervisor job turn') || body.includes('## Event Packet')) return true;
  if (body.includes('laa.design.v1') || body.includes('"kind":"session.returned"') || body.includes('"kind": "session.returned"')) return true;
  if (/^\s*<(system-reminder|supervisor|laa-supervisor)\b/im.test(body)) return true;
  if (/^\s*(supervisor prompt|session dispatch prompt|session return prompt):/im.test(lower)) return true;
  if (body.includes('RESULT:') && SLIP_SECONDARY_KEYS.some((key) => body.includes(key))) return true;
  return false;
}
