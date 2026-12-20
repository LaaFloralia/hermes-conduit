import { connectDaemon } from './daemon.mjs';
import { BridgeError } from '../errors.mjs';
import { splitLocalImages } from './local-images.mjs';

const DELIVERY_PREAMBLE = /^(?:Origin \/ owner: laa-bridge\n[\s\S]*?\n\n|Working directory: [^\n]* — use this absolute path[^\n]*\n\n)\n*/;
const WRAPPER_TAG_SOURCE = '(?:orchestrator_preset|project_instructions|project_files|initial_instruction|paseo-system|session[_ ]interaction)';
const WRAPPER_TAG_PATTERN = new RegExp(`<(?:(${WRAPPER_TAG_SOURCE})(?:\\s[^>]*)?|\\/(${WRAPPER_TAG_SOURCE}))>`, 'gi');
const TRAILING_WRAPPER_CLOSE = new RegExp(`<\\/(${WRAPPER_TAG_SOURCE})>[ \\t\\n]*$`, 'i');
const ENVELOPE_TAG_SOURCE = '(?:user_request|session[_ ]interaction)';
const ENVELOPE_OPEN = new RegExp(`^<(${ENVELOPE_TAG_SOURCE})(?:\\s[^<>]*)?>`, 'i');
const ENVELOPE_TAG_PATTERN = new RegExp(`<(?:(${ENVELOPE_TAG_SOURCE})(?:\\s[^<>]*)?|\\/(${ENVELOPE_TAG_SOURCE}))>`, 'gi');

function normalizeNewlines(text) {
  return text.includes('\r\n') ? text.replace(/\r\n/g, '\n') : text;
}

function stripLeadingWrapper(text) {
  WRAPPER_TAG_PATTERN.lastIndex = 0;
  const open = WRAPPER_TAG_PATTERN.exec(text);
  if (!open || open.index !== 0 || !open[1]) return text;
  const tagName = open[1].toLowerCase();
  // An enclosing <session_interaction>...</session_interaction> envelope is
  // unwrapped rather than discarded when it wraps the whole remaining prompt.
  const isSessionEnvelope = tagName === 'session_interaction' || tagName === 'session interaction';
  let depth = 1;
  let match;
  while ((match = WRAPPER_TAG_PATTERN.exec(text)) !== null) {
    const matchName = (match[1] ?? match[2]).toLowerCase();
    if (matchName !== tagName) continue;
    depth += match[1] ? 1 : -1;
    if (depth === 0) {
      const end = match.index + match[0].length;
      const tail = text.slice(end);
      if (isSessionEnvelope && tail.trim() === '') return text;
      const boundary = tail.match(/^[ \t]*(?:\n+|$)/);
      return boundary ? text.slice(end + boundary[0].length) : text;
    }
  }
  return text;
}

function stripTrailingWrapper(text) {
  const closeMatch = text.match(TRAILING_WRAPPER_CLOSE);
  if (!closeMatch) return text;
  const targetTag = closeMatch[1].toLowerCase();
  const isSessionEnvelope = targetTag === 'session_interaction' || targetTag === 'session interaction';
  const closeStart = text.length - closeMatch[0].length;
  const stack = [];
  WRAPPER_TAG_PATTERN.lastIndex = 0;
  let match;
  while ((match = WRAPPER_TAG_PATTERN.exec(text)) !== null && match.index < closeStart) {
    const matchName = (match[1] ?? match[2]).toLowerCase();
    if (matchName !== targetTag) continue;
    if (match[1]) stack.push(match.index);
    else if (stack.length > 0) stack.pop();
  }
  if (stack.length === 0) return text;
  const openStart = stack.pop();
  const before = text.slice(0, openStart);
  if (isSessionEnvelope && before.trim() === '') return text;
  if (before === '') return '';
  if (!/\n+[ \t]*$/.test(before)) return text;
  return before.replace(/\n+[ \t]*$/, '');
}

function unwrapEnvelope(text) {
  const outer = text.trim();
  const open = outer.match(ENVELOPE_OPEN);
  if (!open) return text;
  const openName = open[1];
  const tagName = openName.toLowerCase();
  const isUserRequest = tagName === 'user_request';
  const closePattern = new RegExp(`</(${ENVELOPE_TAG_SOURCE})>$`, 'i');
  const closeMatch = outer.match(closePattern);
  if (!closeMatch) return text;
  if (isUserRequest ? closeMatch[1] !== openName : closeMatch[1].toLowerCase() !== tagName) return text;
  ENVELOPE_TAG_PATTERN.lastIndex = 0;
  let depth = 0;
  let match;
  while ((match = ENVELOPE_TAG_PATTERN.exec(outer)) !== null) {
    const rawName = match[1] ?? match[2];
    if (isUserRequest ? rawName !== openName : rawName.toLowerCase() !== tagName) continue;
    depth += match[1] ? 1 : -1;
    if (depth === 0 && match.index + match[0].length !== outer.length) return text;
  }
  if (depth !== 0) return text;
  let inner = outer.slice(open[0].length, outer.length - closeMatch[0].length);
  if (inner.startsWith('\n')) inner = inner.slice(1);
  if (inner.endsWith('\n')) inner = inner.slice(0, -1);
  return inner;
}

// The owner sees what they typed, not the context the Bridge delivered with it.
// Only the first message can carry that context, so later ones are shown verbatim.
export function ownerText(text) {
  if (typeof text !== 'string') return text;
  const normalized = normalizeNewlines(text);
  let current = normalized;
  for (;;) {
    let next = current.replace(DELIVERY_PREAMBLE, '');
    next = stripLeadingWrapper(next);
    next = stripTrailingWrapper(next);
    next = unwrapEnvelope(next);
    if (next === current) break;
    current = next;
  }
  if (current === normalized) return text;
  return current.trim() ? current : text;
}

// The messages the owner wrote or received, plus whether the agent is
// compacting right now. Tool calls and model reasoning never leave the daemon
// through this endpoint: the app shows that work as one status line.
export async function readConversation(agentId, connect = connectDaemon) {
  let client;
  try {
    client = await connect();
    const page = await client.fetchAgentTimeline(agentId, {
      direction: 'tail', limit: 0, projection: 'projected', timeout: 15_000,
    });
    if (page.agentId !== agentId || page.error || !Array.isArray(page.entries)) throw new Error('invalid timeline');
    const firstUser = page.entries.find((entry) => entry?.item?.type === 'user_message' && typeof entry.item.text === 'string');
    // A compaction is current only while it is the newest thing the daemon
    // reported; one left unfinished by an earlier turn is history.
    const newest = page.entries.at(-1)?.item;
    const compacting = newest?.type === 'compaction' && newest.status !== 'completed';
    const items = page.entries.flatMap((entry, index) => {
      const item = entry?.item;
      if (!['user_message', 'assistant_message'].includes(item?.type) || typeof item.text !== 'string') return [];
      // A local picture is shown as an image, not as its markdown placeholder;
      // the service registers only paths that pass the attachment boundary.
      const { text, paths } = splitLocalImages(entry === firstUser ? ownerText(item.text) : item.text);
      return [{
        id: item.clientMessageId ?? item.messageId ?? `${index}`,
        role: item.type === 'user_message' ? 'user' : 'assistant',
        text,
        timestamp: entry.timestamp ?? null,
        ...(paths.length > 0 ? { localImages: paths } : {}),
      }];
    });
    return { items, compacting };
  } catch {
    throw new BridgeError(503, 'conversation_unavailable', 'conversation history is unavailable', { retryable: true });
  } finally {
    if (client) await client.close().catch(() => {});
  }
}
