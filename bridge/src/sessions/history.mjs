import { connectDaemon } from './daemon.mjs';
import { BridgeError } from '../errors.mjs';
import { splitLocalImages } from './local-images.mjs';

const DELIVERY_PREAMBLE = /^(?:Origin \/ owner: laa-bridge\n[\s\S]*?\n\n|Working directory: [^\n]* — use this absolute path[^\n]*\n\n)\n*/;
const WRAPPER_TAG_SOURCE = '(?:orchestrator_preset|project_instructions|project_files|initial_instruction|paseo-system|session[_ ]interaction)';
const WRAPPER_TAG_PATTERN = new RegExp(`<(\\/?)(${WRAPPER_TAG_SOURCE})(?:\\s[^>]*)?>`, 'gi');
const TRAILING_WRAPPER_CLOSE = new RegExp(`<\\/(${WRAPPER_TAG_SOURCE})>[ \\t\\n]*$`, 'i');
const USER_REQUEST_TAG = /<(\/?)(user_request|USER_REQUEST)>/g;

function stripLeadingWrapper(text) {
  WRAPPER_TAG_PATTERN.lastIndex = 0;
  const open = WRAPPER_TAG_PATTERN.exec(text);
  if (!open || open.index !== 0 || open[1] !== '') return text;
  const tagName = open[2].toLowerCase();
  let depth = 1;
  let match;
  while ((match = WRAPPER_TAG_PATTERN.exec(text)) !== null) {
    if (match[2].toLowerCase() !== tagName) continue;
    depth += match[1] === '' ? 1 : -1;
    if (depth === 0) {
      const end = match.index + match[0].length;
      const boundary = text.slice(end).match(/^[ \t]*(?:\n+|$)/);
      return boundary ? text.slice(end + boundary[0].length) : text;
    }
  }
  return text;
}

function stripTrailingWrapper(text) {
  const closeMatch = text.match(TRAILING_WRAPPER_CLOSE);
  if (!closeMatch) return text;
  const targetTag = closeMatch[1].toLowerCase();
  const closeStart = text.length - closeMatch[0].length;
  const stack = [];
  WRAPPER_TAG_PATTERN.lastIndex = 0;
  let match;
  while ((match = WRAPPER_TAG_PATTERN.exec(text)) !== null && match.index < closeStart) {
    if (match[2].toLowerCase() !== targetTag) continue;
    if (match[1] === '') stack.push(match.index);
    else if (stack.length > 0) stack.pop();
  }
  if (stack.length === 0) return text;
  const openStart = stack.pop();
  const before = text.slice(0, openStart);
  if (before === '') return '';
  if (!/\n+[ \t]*$/.test(before)) return text;
  return before.replace(/\n+[ \t]*$/, '');
}

function unwrapUserRequest(text) {
  const outer = text.trim();
  const open = outer.match(/^<(user_request|USER_REQUEST)>/);
  if (!open) return text;
  const tag = open[1];
  const close = `</${tag}>`;
  if (!outer.endsWith(close)) return text;
  USER_REQUEST_TAG.lastIndex = 0;
  let depth = 0;
  let match;
  while ((match = USER_REQUEST_TAG.exec(outer)) !== null) {
    if (match[2] !== tag) continue;
    depth += match[1] === '' ? 1 : -1;
    if (depth === 0 && match.index + match[0].length !== outer.length) return text;
  }
  if (depth !== 0) return text;
  let inner = outer.slice(open[0].length, outer.length - close.length);
  if (inner.startsWith('\n')) inner = inner.slice(1);
  if (inner.endsWith('\n')) inner = inner.slice(0, -1);
  return inner;
}

// The owner sees what they typed, not the context the Bridge delivered with it.
// Only the first message can carry that context, so later ones are shown verbatim.
export function ownerText(text) {
  if (typeof text !== 'string') return text;
  let current = text;
  for (;;) {
    let next = current.replace(DELIVERY_PREAMBLE, '');
    next = stripLeadingWrapper(next);
    next = stripTrailingWrapper(next);
    next = unwrapUserRequest(next);
    if (next === current) break;
    current = next;
  }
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
