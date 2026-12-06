// Single audience classifier for Bridge notifications and Monet inbox events.
// Strict allowlist (fail-closed): only owner-facing chat, owner-only decisions
// (synchronously derived via decisionCategory), Monet reports/proactive notices,
// calendar reminders and owner tasks may notify the owner.

import { decisionCategory } from '../decisions/store.mjs';

export const OWNER_CHAT_KINDS = Object.freeze([
  'staff.chat',
  'staff.message',
  'decision.new',
  'decision.failed',
  'monet.report',
  'monet.proactive',
  'calendar',
  'task',
]);

const INTERNAL_EXACT_KINDS = new Set([
  'monet.inbox',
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

  if (kind === 'staff.chat' || kind === 'staff.message') {
    return { audience: 'owner_chat', notify: true, reason: 'staff_chat' };
  }
  if (kind === 'monet.report') {
    return { audience: 'owner_chat', notify: true, reason: 'monet_report' };
  }
  if (kind === 'monet.proactive') {
    return { audience: 'owner_chat', notify: true, reason: 'monet_proactive' };
  }
  if (kind === 'calendar') {
    return { audience: 'owner_chat', notify: true, reason: 'owner_calendar' };
  }
  if (kind === 'task') {
    return { audience: 'owner_chat', notify: true, reason: 'owner_task' };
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
  if (SESSION_INTERNAL_KINDS.has(kind) || kind.startsWith('session.')) {
    return { audience: 'internal', notify: false, reason: 'session_internal' };
  }
  if (INTERNAL_EXACT_KINDS.has(kind)) {
    return { audience: 'internal', notify: false, reason: 'internal_event' };
  }
  return { audience: 'internal', notify: false, reason: 'unknown_kind' };
}
