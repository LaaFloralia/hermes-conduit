// Local operator commands use the same locked records and validators as HTTP.
// No app token, project body or attachment path is carried in argv.
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { setTimeout as sleep } from 'node:timers/promises';
import { resolveStateDir } from './config.mjs';
import { monetPost } from './cli-monet.mjs';
import { badRequest, conflict, notFound } from './errors.mjs';
import { createDecisionStore } from './decisions/store.mjs';
import { isWaiting } from './decisions/service.mjs';
import { createProjectRoutes, createProjectStore } from './routes/projects.mjs';
import { assertOwnerApprovalUnlocked, REQUIREMENT_ID, openRequirementsSummary, projectRequirements } from './routes/project-requirements.mjs';
import { sessionOptionsReader } from './sessions/options.mjs';
import { composePrompt } from './sessions/service.mjs';
import { createSessionStore, SESSION_ID_PATTERN } from './sessions/store.mjs';
import { assignSessionProject, projectSessionViews, resolveProject } from './sessions/projects.mjs';
import { kickSupervisorFastWake } from './flow/wire.mjs';

export const PROJECTS_USAGE = `laa-bridge projects assign <project name|id> <Work agent UUID|Bridge session ID> [--requirement <req_id>]
  laa-bridge projects req add <project name|id> --title <text> [--details <text>] [--reason <text>] [--source ai|owner] [--after <req_id,...>] [--sequence-group <name>] [--sequence-order <n>] [--json]
  laa-bridge projects req depend <project name|id> <req_id> [--after <req_id,...>|--clear-after] [--sequence-group <name>|--clear-sequence-group] [--sequence-order <n>|--clear-sequence-order] [--json]
  laa-bridge projects list|get [project] [--json]
  laa-bridge projects spec <project name|id> [--markdown] [--json]
  laa-bridge projects spec set <project name|id> [--file <md|->] [--text <text>] [--clear] [--json]
  laa-bridge projects open [--all] [--json]  open requirements (withdrawn and completed excluded; --all adds archived projects)
  laa-bridge projects lock <project name|id> <req_id> [--reason <text>] [--json]
  laa-bridge projects approve <project name|id> <req_id> --owner-instruction <text> [--unlock] [--json]  trusted Monet runner only
  laa-bridge projects unlock <project name|id> <req_id> --owner-instruction <text> [--json]  trusted Monet runner only
  laa-bridge projects accept <project name|id> <req_id> [--file <json|->] [--accept-all] [--complete] [--note <text>] [--verified-by <id>] [--json]  trusted Monet runner only
  laa-bridge projects withdraw <project name|id> <req_id> [--reason <text>] [--file <json|->] [--json]  trusted Monet runner only
  laa-bridge projects batch <project name|id> [--file <json|->] [--json]  trusted Monet runner only
  laa-bridge projects sessions [--json]      export Work session project membership
  laa-bridge projects report <project-id> --request-id <id> [--json]  trusted Monet runner only
  laa-bridge projects rpc                 read an internal project-tool request from stdin`;

const UUID = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i;

function sessionMembership(sessionStore) {
  const byAgent = new Map();
  const updated = (row) => row.sourceUpdatedAt || row.updatedAt || '';
  const rows = sessionStore.all().sort((a, b) => updated(a).localeCompare(updated(b)) || a.id.localeCompare(b.id));
  for (const row of rows) {
    const id = row.delegate?.sessionId;
    if (!UUID.test(id)) continue;
    const agentId = id.toLowerCase();
    byAgent.set(agentId, { agentId, sessionId: row.id, projectId: row.projectId ?? null });
  }
  return { items: [...byAgent.values()].sort((a, b) => a.agentId.localeCompare(b.agentId)) };
}

async function readInput() {
  const chunks = [];
  let bytes = 0;
  for await (const chunk of process.stdin) {
    bytes += chunk.length;
    if (bytes > 131072) throw badRequest('input_oversize', 'input exceeds 128 KiB');
    chunks.push(chunk);
  }
  try {
    const input = JSON.parse(Buffer.concat(chunks));
    if (input && typeof input === 'object' && !Array.isArray(input)) return input;
  } catch { /* Error contains no input. */ }
  throw badRequest('payload_invalid', 'expected a JSON object');
}

async function readJsonFileOrStdin(filePath, input) {
  if (filePath === undefined || filePath === '-') return await input();
  let raw;
  try { raw = readFileSync(filePath); } catch { throw badRequest('input_unreadable', 'the input file cannot be read'); }
  if (raw.length > 65_536) throw badRequest('payload_oversize', 'project input exceeds 64 KiB');
  try {
    const parsed = JSON.parse(raw);
    if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) return parsed;
  } catch { /* Error contains no input. */ }
  throw badRequest('payload_invalid', 'expected a JSON object');
}

async function readTextFileOrStdin(filePath) {
  if (filePath === '-') {
    const chunks = [];
    let bytes = 0;
    for await (const chunk of process.stdin) {
      bytes += chunk.length;
      if (bytes > 65_536) throw badRequest('payload_oversize', 'specification input exceeds 64 KiB');
      chunks.push(chunk);
    }
    return Buffer.concat(chunks).toString('utf8');
  }
  let raw;
  try { raw = readFileSync(filePath); } catch { throw badRequest('input_unreadable', 'the input file cannot be read'); }
  if (raw.length > 65_536) throw badRequest('payload_oversize', 'specification input exceeds 64 KiB');
  return raw.toString('utf8');
}

export async function projectsCommand(positional, flags, {
  stateDir = resolveStateDir(),
  input = readInput,
  post = monetPost,
  externalRetryAttempts = 30,
  externalRetryDelayMs = 500,
} = {}) {
  const [command, target, sessionId, extra] = positional;
  try {
    if (flags.help) { console.log(PROJECTS_USAGE); return 0; }
    const isReqDepend = (command === 'req' && target === 'depend') || command === 'req-depend';
    const isSpecSet = command === 'spec' && target === 'set';
    const isSpecGet = command === 'spec' && target !== 'set';
    if (!isReqDepend && extra !== undefined) throw badRequest('project_operation_invalid', PROJECTS_USAGE);
    if (command === 'report') {
      if (sessionId !== undefined || !/^prj_[0-9a-f]{12}$/.test(target ?? '') || typeof flags['request-id'] !== 'string'
        || Object.keys(flags).some((flag) => !['request-id', 'json'].includes(flag))) throw badRequest('project_operation_invalid', PROJECTS_USAGE);
      console.log(JSON.stringify({ ok: true, data: await post('/v1/monet/completion-report', { projectId: target, requestId: flags['request-id'] }) }));
      return 0;
    }
    if (command === 'approve' || command === 'unlock') {
      const allowed = command === 'approve' ? ['owner-instruction', 'unlock', 'json'] : ['owner-instruction', 'json'];
      if (!target || !REQUIREMENT_ID.test(sessionId ?? '') || typeof flags['owner-instruction'] !== 'string'
        || Object.keys(flags).some((flag) => !allowed.includes(flag))) throw badRequest('project_operation_invalid', PROJECTS_USAGE);
      const projects = createProjectStore({ file: join(stateDir, 'projects.json') });
      const project = resolveProject(projects, target);
      const action = command === 'unlock' || flags.unlock === true ? 'unlock' : 'approve';
      const data = await post(`/v1/monet/projects/${project.id}/requirements/${sessionId}/owner-approval`, {
        action,
        ownerInstruction: flags['owner-instruction'],
      });
      console.log(JSON.stringify({ ok: true, data }));
      return 0;
    }
    if (command === 'accept') {
      const allowed = ['file', 'accept-all', 'complete', 'note', 'verified-by', 'reason', 'json'];
      if (!target || !REQUIREMENT_ID.test(sessionId ?? '') || Object.keys(flags).some((flag) => !allowed.includes(flag))) {
        throw badRequest('project_operation_invalid', PROJECTS_USAGE);
      }
      const projects = createProjectStore({ file: join(stateDir, 'projects.json') });
      const project = resolveProject(projects, target);
      const body = flags.file !== undefined
        ? await readJsonFileOrStdin(flags.file, input)
        : {
          ...(flags['accept-all'] === true ? { acceptAll: true } : {}),
          ...(flags.complete === true ? { complete: true } : {}),
          ...(flags.note !== undefined ? { note: flags.note } : {}),
          ...(flags['verified-by'] !== undefined ? { verifiedBy: flags['verified-by'] } : {}),
          ...(flags.reason !== undefined ? { reason: flags.reason } : {}),
        };
      const data = await post(`/v1/monet/projects/${project.id}/requirements/${sessionId}/acceptance`, body);
      console.log(JSON.stringify({ ok: true, data }));
      return 0;
    }
    if (command === 'withdraw') {
      const allowed = ['file', 'reason', 'json'];
      if (!target || !REQUIREMENT_ID.test(sessionId ?? '') || Object.keys(flags).some((flag) => !allowed.includes(flag))) {
        throw badRequest('project_operation_invalid', PROJECTS_USAGE);
      }
      const projects = createProjectStore({ file: join(stateDir, 'projects.json') });
      const project = resolveProject(projects, target);
      const body = flags.file !== undefined
        ? await readJsonFileOrStdin(flags.file, input)
        : { ...(flags.reason !== undefined ? { reason: flags.reason } : {}) };
      const data = await post(`/v1/monet/projects/${project.id}/requirements/${sessionId}/withdraw`, body);
      console.log(JSON.stringify({ ok: true, data }));
      return 0;
    }
    if (command === 'batch') {
      const allowed = ['file', 'json'];
      if (!target || sessionId !== undefined || Object.keys(flags).some((flag) => !allowed.includes(flag))) {
        throw badRequest('project_operation_invalid', PROJECTS_USAGE);
      }
      const projects = createProjectStore({ file: join(stateDir, 'projects.json') });
      const project = resolveProject(projects, target);
      const body = await readJsonFileOrStdin(flags.file, input);
      const data = await post(`/v1/monet/projects/${project.id}/requirements/batch`, body);
      console.log(JSON.stringify({ ok: true, data }));
      return 0;
    }
    if (command === 'open') {
      if (target !== undefined || Object.keys(flags).some((flag) => !['all', 'json'].includes(flag))) {
        throw badRequest('project_operation_invalid', PROJECTS_USAGE);
      }
      const projects = createProjectStore({ file: join(stateDir, 'projects.json') });
      const summary = openRequirementsSummary(projects.list(), { includeArchived: flags.all === true });
      if (flags.json) console.log(JSON.stringify({ ok: true, data: summary }));
      else {
        console.log(`open ${summary.open} (withdrawn excluded ${summary.withdrawnExcluded})`);
        for (const row of summary.items) console.log(`${row.projectName ?? row.projectId}\t${row.id}\t${row.status}\t${row.dotsStatus}\t${row.title}`);
      }
      return 0;
    }
    const sessionStore = createSessionStore({ file: join(stateDir, 'sessions.json') });
    if (command === 'sessions') {
      if (target !== undefined || Object.keys(flags).some((flag) => flag !== 'json')) {
        throw badRequest('project_operation_invalid', PROJECTS_USAGE);
      }
      console.log(JSON.stringify({ ok: true, data: sessionMembership(sessionStore) }));
      return 0;
    }
    if (command === 'assign' && Object.keys(flags).some((flag) => !['requirement', 'json'].includes(flag))) {
      throw badRequest('project_operation_invalid', PROJECTS_USAGE);
    }
    const parseAfterFlag = (raw) => {
      if (typeof raw !== 'string') throw badRequest('payload_invalid', '--after must be comma-separated requirement IDs');
      const ids = raw.split(',').map((s) => s.trim()).filter(Boolean);
      if (!ids.length) throw badRequest('payload_invalid', '--after requires at least one requirement ID');
      return ids;
    };
    const parseSeqOrderFlag = (raw) => {
      const n = Number(raw);
      if (!Number.isInteger(n) || n < 1 || n > 1000) throw badRequest('payload_invalid', '--sequence-order must be an integer 1..1000');
      return n;
    };
    const isReqAdd = (command === 'req' && target === 'add') || command === 'req-add';
    if (isReqAdd) {
      const reqProject = command === 'req' ? sessionId : target;
      const reqExtra = command === 'req' ? extra : sessionId;
      const allowed = ['title', 'details', 'reason', 'source', 'after', 'sequence-group', 'sequence-order', 'json'];
      if (!reqProject || reqExtra !== undefined || typeof flags.title !== 'string' || !flags.title.trim()
        || Object.keys(flags).some((flag) => !allowed.includes(flag))) {
        throw badRequest('project_operation_invalid', PROJECTS_USAGE);
      }
    }
    if (isReqDepend) {
      const depProject = command === 'req' ? sessionId : target;
      const depReqId = command === 'req' ? extra : sessionId;
      const allowed = ['after', 'clear-after', 'sequence-group', 'clear-sequence-group', 'sequence-order', 'clear-sequence-order', 'json'];
      const hasMutation = ['after', 'clear-after', 'sequence-group', 'clear-sequence-group', 'sequence-order', 'clear-sequence-order'].some((k) => flags[k] !== undefined);
      if (!depProject || !REQUIREMENT_ID.test(depReqId ?? '') || !hasMutation
        || (flags.after !== undefined && flags['clear-after'])
        || (flags['sequence-group'] !== undefined && flags['clear-sequence-group'])
        || (flags['sequence-order'] !== undefined && flags['clear-sequence-order'])
        || Object.keys(flags).some((flag) => !allowed.includes(flag))) {
        throw badRequest('project_operation_invalid', PROJECTS_USAGE);
      }
    }
    if (isSpecGet) {
      const allowed = ['markdown', 'json'];
      if (!target || sessionId !== undefined || Object.keys(flags).some((flag) => !allowed.includes(flag))) {
        throw badRequest('project_operation_invalid', PROJECTS_USAGE);
      }
    }
    let specSetBody = null;
    if (isSpecSet) {
      const allowed = ['file', 'text', 'clear', 'json'];
      const modeCount = [flags.file !== undefined, flags.text !== undefined, flags.clear === true].filter(Boolean).length;
      if (!sessionId || modeCount !== 1 || Object.keys(flags).some((flag) => !allowed.includes(flag))) {
        throw badRequest('project_operation_invalid', PROJECTS_USAGE);
      }
      if (flags.clear === true) specSetBody = { specification: null };
      else if (flags.text !== undefined) specSetBody = { specification: String(flags.text) };
      else specSetBody = { specification: await readTextFileOrStdin(String(flags.file)) };
    }
    const request = command === 'rpc' ? await input()
      : isSpecGet ? { op: 'specification_get', project: target, markdown: flags.markdown === true }
      : isSpecSet ? { op: 'specification_set_cli', project: sessionId, body: specSetBody }
      : isReqAdd ? {
        op: 'req_add_cli',
        project: command === 'req' ? sessionId : target,
        body: {
          title: flags.title,
          source: flags.source ?? 'ai',
          status: 'not_started',
          ...(flags.details !== undefined ? { details: flags.details } : {}),
          ...(flags.reason !== undefined ? { reason: flags.reason } : {}),
          ...(flags.after !== undefined ? { afterRequirementIds: parseAfterFlag(flags.after) } : {}),
          ...(flags['sequence-group'] !== undefined ? { sequenceGroup: flags['sequence-group'] } : {}),
          ...(flags['sequence-order'] !== undefined ? { sequenceOrder: parseSeqOrderFlag(flags['sequence-order']) } : {}),
        },
      }
      : isReqDepend ? {
        op: 'req_depend_cli',
        project: command === 'req' ? sessionId : target,
        requirementId: command === 'req' ? extra : sessionId,
        body: {
          ...(flags.after !== undefined ? { afterRequirementIds: parseAfterFlag(flags.after) } : {}),
          ...(flags['clear-after'] === true ? { afterRequirementIds: [] } : {}),
          ...(flags['sequence-group'] !== undefined ? { sequenceGroup: flags['sequence-group'] } : {}),
          ...(flags['clear-sequence-group'] === true ? { sequenceGroup: null } : {}),
          ...(flags['sequence-order'] !== undefined ? { sequenceOrder: parseSeqOrderFlag(flags['sequence-order']) } : {}),
          ...(flags['clear-sequence-order'] === true ? { sequenceOrder: null } : {}),
        },
      }
      : command === 'assign' ? {
        op: 'assign',
        project: target,
        sessionId,
        ...(flags.requirement !== undefined ? { requirementId: flags.requirement } : {}),
      }
      : command === 'lock' ? { op: 'lock', project: target, requirementId: sessionId, reason: flags.reason }
      : { op: command, project: target, cursor: flags.cursor ?? null };
    const projects = createProjectStore({ file: join(stateDir, 'projects.json') });
    const decisions = createDecisionStore({ dir: stateDir });
    const routes = createProjectRoutes({ projects, choices: sessionOptionsReader(),
      projectSessions: (id) => projectSessionViews(sessionStore, id,
        decisions.all().filter((row) => row.status === 'open' || isWaiting(row) || (row.status === 'answered' && row.delivery?.state === 'failed'))),
      sessionMembership: () => new Map(sessionStore.all().map((row) => [row.id, row.projectId])),
    });
    const resolve = () => resolveProject(projects, request.project);
    const handle = (method, path, body) => {
      const route = routes.find((row) => row.method === method && (row.path === path || row.pattern?.test(path)));
      if (!route) throw badRequest('project_operation_invalid', 'unsupported project operation');
      const { status, data } = route.handler({ params: route.pattern?.exec(path).slice(1) ?? [], reuseName: true, internalFullSessions: command === 'rpc', author: 'agent',
        rawBody: body === undefined ? undefined : Buffer.from(JSON.stringify(body)),
        req: { url: `${path}${request.op === 'list' ? `?limit=25${request.cursor ? `&cursor=${encodeURIComponent(request.cursor)}` : ''}` : ''}`,
          headers: { 'if-match': request.etag } }, device: { id: 'local-operator' } });
      return { status, data };
    };
    const pathFor = () => `/v1/projects/${resolve().id}`;
    const requirementPath = () => {
      if (typeof request.requirementId !== 'string' || !REQUIREMENT_ID.test(request.requirementId)) {
        throw badRequest('requirement_invalid', 'specify a requirement ID');
      }
      return `${pathFor()}/requirements/${request.requirementId}`;
    };
    let result;
    switch (request.op) {
      case 'list': result = handle('GET', '/v1/projects'); break;
      case 'get': result = handle('GET', pathFor()); break;
      case 'specification_get': {
        result = handle('GET', `${pathFor()}/specification`);
        if (request.markdown === true && !flags.json) {
          process.stdout.write(result.data?.specification?.markdown ?? '');
          return 0;
        }
        break;
      }
      case 'specification_set_cli': {
        let res;
        for (let attempt = 0; attempt < 2; attempt += 1) {
          const project = resolve();
          request.etag = `"${project.version}"`;
          try {
            res = handle('PATCH', `/v1/projects/${project.id}`, request.body);
            break;
          } catch (err) {
            if (err?.status === 412 && attempt === 0) continue;
            throw err;
          }
        }
        result = {
          status: res.status,
          data: {
            projectId: res.data?.id ?? null,
            etag: res.data?.etag ?? null,
            specification: res.data?.specification ?? null,
          },
        };
        break;
      }
      case 'create': result = handle('POST', '/v1/projects', request.body); break;
      case 'update': result = handle('PATCH', pathFor(), request.body); break;
      case 'requirement_add': {
        result = handle('POST', `${pathFor()}/requirements`, request.body);
        const created = Array.isArray(result?.data?.requirements) ? result.data.requirements.at(-1) : null;
        if (created?.status === 'not_started') kickSupervisorFastWake({ stateDir, kind: 'requirement.created', id: created.id });
        break;
      }
      case 'req_add_cli': {
        let res;
        for (let attempt = 0; attempt < 2; attempt += 1) {
          const project = resolve();
          request.etag = `"${project.version}"`;
          try {
            res = handle('POST', `/v1/projects/${project.id}/requirements`, request.body);
            break;
          } catch (err) {
            if (err?.status === 412 && attempt === 0) continue;
            throw err;
          }
        }
        const added = Array.isArray(res?.data?.requirements) ? res.data.requirements.at(-1) : null;
        if (added?.status === 'not_started') kickSupervisorFastWake({ stateDir, kind: 'requirement.created', id: added.id });
        result = {
          status: res.status,
          data: {
            projectId: res.data?.id ?? null,
            etag: res.data?.etag ?? null,
            requirement: added ?? null,
          },
        };
        break;
      }
      case 'req_depend_cli': {
        let res;
        for (let attempt = 0; attempt < 2; attempt += 1) {
          const project = resolve();
          request.etag = `"${project.version}"`;
          try {
            res = handle('PATCH', `/v1/projects/${project.id}/requirements/${request.requirementId}`, request.body);
            break;
          } catch (err) {
            if (err?.status === 412 && attempt === 0) continue;
            throw err;
          }
        }
        const updatedReq = Array.isArray(res?.data?.requirements)
          ? res.data.requirements.find((r) => r.id === request.requirementId) ?? null
          : null;
        if (updatedReq?.status === 'not_started' && Array.isArray(request.body?.afterRequirementIds) && request.body.afterRequirementIds.length === 0) {
          kickSupervisorFastWake({ stateDir, kind: 'requirement.unblocked', id: updatedReq.id });
        }
        result = {
          status: res.status,
          data: {
            projectId: res.data?.id ?? null,
            etag: res.data?.etag ?? null,
            requirement: updatedReq,
          },
        };
        break;
      }
      case 'requirement_update': result = handle('PATCH', requirementPath(), request.body); break;
      case 'requirement_order': result = handle('PUT', `${pathFor()}/requirements/order`, request.body); break;
      case 'requirement_withdraw': result = handle('DELETE', requirementPath(), request.body); break;
      case 'lock': {
        if (typeof request.requirementId !== 'string' || !REQUIREMENT_ID.test(request.requirementId)) {
          throw badRequest('requirement_invalid', 'specify a requirement ID');
        }
        const project = resolve();
        request.etag = `"${project.version}"`;
        result = handle('PATCH', `/v1/projects/${project.id}/requirements/${request.requirementId}`, {
          requiresOwnerApproval: true,
          ...(request.reason !== undefined ? { approvalReason: request.reason } : {}),
        });
        break;
      }
      case 'prepare': {
        const project = resolve();
        if (project.archivedAt) throw conflict('project_archived', 'choose an active project');
        if (request.requirementId != null) {
          const reqRow = projectRequirements(project).find((row) => row.id === request.requirementId);
          if (!reqRow) throw notFound('requirement not found');
          assertOwnerApprovalUnlocked(reqRow);
        }
        if (typeof request.prompt !== 'string' || !request.prompt.trim() || Buffer.byteLength(request.prompt) > 8192) {
          throw badRequest('task_prompt_required', 'expected task prompt up to 8192 bytes');
        }
        const instructions = projects.instructionsFor(project);
        const files = projects.filesFor(project);
        const prompt = instructions || files.length ? composePrompt(project.id, instructions, files, request.prompt) : request.prompt;
        result = { data: { projectId: project.id, prompt } };
        break;
      }
      case 'assign': {
        const project = resolve();
        const external = typeof request.sessionId === 'string' && UUID.test(request.sessionId);
        if (!external && (typeof request.sessionId !== 'string' || !SESSION_ID_PATTERN.test(request.sessionId))) {
          throw badRequest('session_id_invalid', 'use a Work agent UUID or a Bridge session ID');
        }
        if (request.requirementId != null && (typeof request.requirementId !== 'string' || !REQUIREMENT_ID.test(request.requirementId))) {
          throw badRequest('requirement_invalid', 'specify a requirement ID');
        }
        const targetExternalId = external ? request.sessionId.toLowerCase() : null;
        const maxAttempts = external ? Math.max(0, Number(externalRetryAttempts) || 0) : 0;
        let row;
        for (let attempt = 0; attempt <= maxAttempts; attempt += 1) {
          row = external
            ? sessionStore.all().find((item) => item.delegate?.sessionId?.toLowerCase() === targetExternalId)
            : sessionStore.get(request.sessionId);
          if (row) break;
          if (attempt < maxAttempts && external) await sleep(externalRetryDelayMs);
        }
        if (!row) throw notFound('session not yet visible in Bridge; check it and retry assignment');
        const moved = assignSessionProject({ projects, sessionStore, projectId: project.id, sessionId: row.id,
          requirementId: request.requirementId ?? null });
        result = {
          data: {
            sessionId: moved.id,
            projectId: moved.projectId,
            name: moved.name,
            ...(request.requirementId ? { requirementId: request.requirementId } : {}),
          },
        };
        break;
      }
      default: throw badRequest('project_operation_invalid', PROJECTS_USAGE);
    }
    console.log(JSON.stringify({ ok: true, ...result }));
    return 0;
  } catch (error) {
    const safeCode = error.status === 404 ? 'project_or_session_not_found' : error.status ? error.code : 'projects_unavailable';
    const withDetail = [403, 409, 422].includes(error.status);
    console.log(JSON.stringify({
      ok: false,
      error: safeCode,
      ...(withDetail ? { status: error.status, message: error.message, ...(error.details ? { details: error.details } : {}) } : {}),
    }));
    return error.status === 404 ? 3 : error.status === 409 || error.status === 412 ? 4 : 1;
  }
}
