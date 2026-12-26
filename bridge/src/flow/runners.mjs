// The flow's two ways of asking a model: a staff one-shot (`hermes -p <profile>
// -z <prompt>`, the staff member's own Chat profile answering once, no session
// kept) and Work sessions for the adviser and the implementation packages.
//
// Sessions go through the Bridge's own session service, so they are ordinary
// rows of the Project: idempotent per requestId, visible in the app and
// reported back through the same phase changes as any other session.

import { spawn } from 'node:child_process';
import { existsSync, readFileSync } from 'node:fs';
import { parseMeetingReply } from './parse.mjs';
import { activeFlowParents } from './routing.mjs';

// The Bridge runs under launchd with PATH=/usr/bin:/bin:/usr/sbin:/sbin, so the
// binary is always an absolute path from the configuration. The staff member's
// own tools still need the user-level bin directories on PATH.
const TOOL_PATH = ['/Users/laa/.local/bin', '/opt/homebrew/bin'];
const FALLBACK_PATH = ['/usr/bin', '/bin', '/usr/sbin', '/sbin'];
function pathWithTools(value) {
  const parts = typeof value === 'string' ? value.split(':').filter(Boolean) : [];
  const base = parts.length ? parts : FALLBACK_PATH;
  const missing = TOOL_PATH.filter((entry) => !base.includes(entry));
  return [...missing, ...base].join(':');
}

export function runHermesOneshot({ bin, profile, prompt, timeoutMs, outputLimitBytes = 65_536, toolsets = null, modelArgs = [], spawnImpl = spawn, env = process.env }) {
  return new Promise((resolve) => {
    const started = Date.now();
    const done = (state, text = '', reason = null) => resolve({ state, text, reason, ms: Date.now() - started });
    if (!bin || !existsSync(bin)) { done('absent', '', 'hermes_missing'); return; }
    let child;
    try {
      child = spawnImpl(bin, ['-p', profile, ...modelArgs, ...(toolsets ? ['-t', toolsets] : []), '-z', prompt], { stdio: ['ignore', 'pipe', 'pipe'], env: { ...env, HOME: env.HOME, PATH: pathWithTools(env.PATH) } });
    } catch { done('absent', '', 'spawn_failed'); return; }
    let out = '', size = 0, settled = false;
    const finish = (state, reason) => { if (settled) return; settled = true; clearTimeout(timer); done(state, out, reason); };
    const timer = timeoutMs > 0 ? setTimeout(() => { child.kill('SIGKILL'); finish('timeout', 'timeout'); }, timeoutMs) : null;
    child.stdout.on('data', (chunk) => {
      size += chunk.length;
      if (size <= outputLimitBytes) out += chunk;
      else if (!settled) { child.kill('SIGKILL'); finish('done', 'output_truncated'); }
    });
    // Drained and dropped: a provider error on stderr is not staff input.
    child.stderr.on('data', () => {});
    child.on('error', () => finish('absent', 'spawn_failed'));
    child.on('close', (code) => finish(code === 0 && out.trim() ? 'done' : 'absent', code === 0 ? 'empty_reply' : `exit_${code}`));
  });
}

const NON_GATE = /abliterated|uncensored|refuseless|colab|kimi/i;
const DEFENSIVE_ROUTE = ['--provider', 'laa-agy', '-m', 'gemini-4-neon', '--reasoning', 'high'];
function readModels() {
  try { return JSON.parse(readFileSync('/Users/laa/hq/harness/models.json', 'utf8')); } catch { return null; }
}

const CAPACITY_NOTICE_RE = /^\s*\[Notice\]\s*Waiting for Mac mini capacity\b/i;

export function createRunners({ config, sessions, attach = null, oneshot = runHermesOneshot, models = readModels, now = () => Date.now() }) {
  return {
    // One staff member's contribution. Never throws: an unusable reply is an
    // absent member, and the flow goes on with the others.
    async runStaff({ member, prompt }) {
      const cfg = config().staff;
      const table = models();
      const assigned = table?.employees?.profiles?.[member.profile]?.profile ?? member.profile;
      const model = table?.profiles?.[assigned];
      const protect = !table || member.profile === 'laa-cso' || member.gate === false || model?.gate === false
        || [member.profile, assigned, model?.provider, model?.model].some((value) => NON_GATE.test(value ?? ''));
      const result = await oneshot({ bin: cfg.hermesBin, profile: member.profile, prompt, timeoutMs: cfg.timeoutMs,
        outputLimitBytes: cfg.outputLimitBytes, toolsets: cfg.toolsets, ...(protect ? { modelArgs: DEFENSIVE_ROUTE } : {}) });
      if (result.state !== 'done') return { state: result.state, reason: result.reason, ms: result.ms };
      const parsed = parseMeetingReply(result.text);
      if (!parsed.ok) return { state: 'absent', reason: 'reply_unparsed', ms: result.ms };
      return { state: 'done', reason: result.reason === 'output_truncated' ? result.reason : null, ms: result.ms, ...parsed.reply };
    },
    // Start (or find again) a Work session of the flow. `requestId` makes a
    // retried step reconcile with the session it already started.
    async startSession({ requestId, projectId, requirementId = null, profile, name, task, launchRole = null }) {
      const parents = activeFlowParents({ registry: models(), now: now() });
      if (launchRole !== 'advisor' && !parents.includes(profile)) throw new Error('model_choice_invalid');
      const { session, created } = await sessions.createSession({ deviceId: 'requirement-flow', flow: true, launchRole, body: {
        requestId, projectId, ...(requirementId ? { requirementId } : {}), profile, name, mode: config().session.mode,
        prompt: task.prompt, purpose: task.purpose, completion: task.completion, scope: task.scope, returnTo: task.returnTo,
      } });
      if (requirementId && attach) attach({ projectId, sessionId: session.id, requirementId });
      return { sessionId: session.id, session, created };
    },
    async lastReply(sessionId) {
      const page = await sessions.conversation(sessionId, { limit: 50 });
      for (let i = page.items.length - 1; i >= 0; i -= 1) {
        const text = page.items[i]?.text;
        if (page.items[i]?.role === 'assistant' && typeof text === 'string' && text.trim() && !CAPACITY_NOTICE_RE.test(text.trim())) {
          return text;
        }
      }
      return '';
    },
    async observeStatus(sessionId) {
      if (typeof sessions.observe !== 'function') return null;
      try {
        const res = await sessions.observe(sessionId, { force: true });
        return res?.available ? res.status : null;
      } catch {
        return null;
      }
    },
    async send({ sessionId, messageId, text }) {
      return sessions.sendMessage({ id: sessionId, source: 'flow', body: { message: text, messageId, delivery: 'now' } });
    },
    async stop(sessionId) {
      return sessions.stopSession(sessionId);
    },
    async archive(sessionId) {
      if (typeof sessions.updateSession !== 'function') return null;
      return sessions.updateSession({ id: sessionId, body: { archived: true }, owner: false });
    },
  };
}
