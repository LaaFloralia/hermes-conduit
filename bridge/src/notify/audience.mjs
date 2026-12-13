// Single audience classifier for Bridge notifications and Monet inbox events.
// Strict 5-category allowlist (owner directive 2026-12-07, fail-closed):
// ONLY (1) All Staff, (2) Routine (定期実行), (3) Decision Board (owner-only),
// (4) Calendar Events, and (5) Atelier Deliverable Completion may notify the owner.

import { decisionCategory } from '../decisions/store.mjs';

export const OWNER_CHAT_KINDS = Object.freeze([
  'all.staff',
  'all_staff',
  'routine.report',
  'routine',
  'decision.new',
  'decision.failed',
  'calendar',
  'atelier.completed',
]);

// Operational Monet proactive alerts explicitly permitted to reach the owner.
// Generic `monet.proactive` (without an allowlisted topic) remains fail-closed.
export const PROACTIVE_ALLOWED_TOPICS = Object.freeze(new Set([
  'owner_decision_stale',
  'quota_exhausted',
  'missed_execution',
]));

// Routine TestFlight / Mac app release confirmations must never post to All Staff
// (owner directive 2026-12-13); route only to non-All-Staff archival/routines channels.
export const RELEASE_NOTICE_RE = /(?:(?:TestFlight版|Mac版)(?:（[^）]{1,40}）)?(?:と(?:TestFlight版|Mac版)(?:（[^）]{1,40}）)?)?で配信を確認しました|\bis\s+now\s+(?:available|ready)\s+to\s+test\b|\bhas\s+completed\s+processing\b|アプリ配信の完了を確認しました|テストの準備ができました)/iu;

export function isReleaseDeliveryNotice(event) {
  if (!event || typeof event !== 'object') return false;
  const topic = typeof event.topic === 'string' ? event.topic.trim().toLowerCase() : '';
  const category = typeof event.category === 'string' ? event.category.trim().toLowerCase() : '';
  const dedupeKey = typeof event.dedupeKey === 'string' ? event.dedupeKey.trim().toLowerCase() : '';
  if (topic === 'release' || category === 'app_release' || dedupeKey.startsWith('release:')) {
    return true;
  }
  const title = typeof event.title === 'string' ? event.title : '';
  const body = typeof event.body === 'string' ? event.body : '';
  return RELEASE_NOTICE_RE.test(body) || RELEASE_NOTICE_RE.test(title);
}

const INTERNAL_EXACT_KINDS = new Set([
  'monet.inbox',
  'monet.report',
  'monet.proactive',
  'staff.message',
  'task',
  'flow.step',
  'finding.delegated',
  'engine.notice',
  'agent-notification',
  'monet.proposal',
  'decision.opened',
  'decision.answered',
]);

const SESSION_INTERNAL_KINDS = new Set([
  'session.returned',
  'session.finished',
  'session.error',
  'session.stalled',
  'session.question',
  'session.approval',
  'session.dispatch',
  'session.handoff',
]);

function resolveDecisionCategory(event) {
  const escalated = event?.escalation?.by === 'monet' && typeof event.escalation.kind === 'string' && Boolean(event.escalation.kind.trim());
  const hasImpact = typeof event?.impact === 'string';
  const hasCategory = typeof event?.category === 'string';
  if (hasImpact) {
    const derived = escalated ? 'owner' : decisionCategory(event.impact).category;
    if (hasCategory && event.category !== derived) return 'unmarked';
    return derived;
  }
  if (escalated) return hasCategory && event.category !== 'owner' ? 'unmarked' : 'owner';
  return hasCategory ? event.category : 'unmarked';
}

export function classifyAudience(event) {
  const kind = typeof event?.kind === 'string' ? event.kind : '';
  if (!kind) return { audience: 'internal', notify: false, reason: 'unknown_kind' };

  if (kind === 'all.staff' || kind === 'all_staff'
    || (kind === 'staff.chat' && (event?.allStaff === true || event?.group === 'all-staff'))) {
    if (isReleaseDeliveryNotice(event)) {
      return { audience: 'internal', notify: false, reason: 'release_notice_disallowed_in_all_staff' };
    }
    return { audience: 'owner_chat', notify: true, reason: 'all_staff' };
  }
  if (kind === 'routine.report' || kind === 'routine') {
    return { audience: 'owner_chat', notify: true, reason: 'routine_report' };
  }
  if (kind === 'calendar') {
    return { audience: 'owner_chat', notify: true, reason: 'owner_calendar' };
  }
  if (kind === 'atelier.completed') {
    return { audience: 'owner_chat', notify: true, reason: 'atelier_completed' };
  }
  if (kind === 'decision.new' || kind === 'decision.failed') {
    const category = resolveDecisionCategory(event);
    if (category === 'owner') {
      return { audience: 'owner_chat', notify: true, reason: 'owner_decision' };
    }
    if (category === 'delegable') {
      return { audience: 'internal', notify: false, reason: 'delegable_decision' };
    }
    return { audience: 'internal', notify: false, reason: 'unmarked_decision' };
  }
  if (kind === 'monet.proactive') {
    const topic = typeof event?.topic === 'string' ? event.topic.trim() : '';
    if (topic && PROACTIVE_ALLOWED_TOPICS.has(topic)) {
      return { audience: 'owner_chat', notify: true, reason: `monet_proactive:${topic}` };
    }
    return { audience: 'internal', notify: false, reason: 'internal_event' };
  }
  if (SESSION_INTERNAL_KINDS.has(kind) || kind.startsWith('session.')) {
    return { audience: 'internal', notify: false, reason: 'session_internal' };
  }
  if (INTERNAL_EXACT_KINDS.has(kind) || kind === 'staff.chat') {
    return { audience: 'internal', notify: false, reason: 'internal_event' };
  }
  return { audience: 'internal', notify: false, reason: 'unknown_kind' };
}
