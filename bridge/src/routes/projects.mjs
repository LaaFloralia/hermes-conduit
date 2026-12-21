// /v1/projects — a project is a genre (topic) with shared instructions.
//
// Separation from workspaces is deliberate: a project carries no path, branch
// or repo. A session picks one project and one workspace independently, which
// is what lets the same genre run in `/Users/laa/dev/x` or a worktree without
// the two identities drifting apart.
//
// Instructions (BRIDGE.md §9): the owner edits one shared instruction body per
// project from the phone, and every session started in that project receives
// it. The body is stored here, in the Bridge's 0600 state file, with a
// monotonic `instructionVersion`, a `sha256:` hash of the body and the last ten
// revisions (body, hash, version, time) so two devices can compare and restore
// instead of silently overwriting each other. Events and logs carry only the
// version and hash, never the body.
//
// Inline bodies only: the Bridge never reads an instruction file. A path would
// turn `sessions:write` into a read of any file the Bridge process can open
// (`.git/config`, `.env`) and would need a second, weaker copy of the Brain's
// path rules; agents already read a repo's AGENTS.md / PROJECT-RULES.md
// themselves. `instructionRef` is therefore refused on write
// (400 `instruction_ref_unsupported`). Records written before this decision may
// still carry a ref: it is returned as legacy metadata, is never read and never
// applied, and a PATCH with `instructionRef: null` clears it.
//
// Naming: `nameSource` records who named the project. `owner` means a human
// (or the owner's explicit instruction) chose the name and an automatic name
// can never replace it; `auto` marks a generated name that may be recomputed.

import { createHash, randomBytes } from 'node:crypto';
import { appendFileSync, chmodSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { badRequest, BridgeError, conflict, markBeforeWrite, notFound } from '../errors.mjs';
import { parseCursor, parseLimit, encodeCursor } from './pagination.mjs';
import { parseObjectBody, SKIP_WRITE } from './state-file.mjs';
import { createStateFile } from '../store/sqlite-store.mjs';
import { projectRefItem } from '../refs/items.mjs';
import { conditionalJson } from './etag.mjs';

import { APPROVAL_FIELDS, assertOwnerApprovalUnlocked, changeRequirement, isOpenRequirement, isOwnerApprovalBlocked, isVerifier, mergeAcceptanceUpdates, parseProgressNote, projectRequirements, REQUIREMENT_ID, sequenceStateFor, summarizeSequenceStates, validVerificationNote } from './project-requirements.mjs';
import { parseSpecificationBody, summarizeProjectSpecification, synthesizeProjectSpecification } from './project-specification.mjs';
import { dotsStatusOf, normalizeDotsUsage, summarizeDotsStatuses } from '../dots-usage.mjs';
import { monetAuthorizer } from './monet.mjs';
import { assertOwnerSurface } from '../owner-surface.mjs';
import { suggestProject } from '../sessions/project-suggestion.mjs';

const PROJECT_SCHEMA = 3;
export const DEFAULT_PROJECT_ID = 'prj_000000000000';
const NAME_MAX = 80;
const INSTRUCTIONS_MAX_BYTES = 32 * 1024;
const INSTRUCTION_HISTORY_LIMIT = 10;
const INSTRUCTION_TAG = 'project_instructions';
const NAME_SOURCES = new Set(['owner', 'auto']);
const FILE_NAME_MAX = 120;
const FILE_MAX_BYTES = 5 * 1024 * 1024;
const FILES_PER_PROJECT = 20;
// APFS allows 255 UTF-8 bytes per path component. `storedFileName` keeps the
// stored basename within that; the display name itself keeps its length.

// --- store ------------------------------------------------------------------

// Requirement IDs currently completed in a projects map (raw rows, including withdrawn ones).
function completedRequirementIds(projects) {
  const out = new Set();
  for (const project of Object.values(projects ?? {})) for (const row of project?.requirements ?? []) if (row?.status === 'completed' && row.id) out.add(row.id);
  return out;
}

function notStartedRequirementIds(projects) {
  const out = new Set();
  for (const project of Object.values(projects ?? {})) for (const row of project?.requirements ?? []) if (row?.status === 'not_started' && !row.withdrawnAt && row.id) out.add(row.id);
  return out;
}

function isWithdrawnAwaiting(item) {
  return Boolean(item) && typeof item === 'object' && Boolean(item.withdrawnAt) && item.status === 'awaiting_decision';
}

export function hasWithdrawnAwaitingRequirements(projects) {
  for (const project of Object.values(projects ?? {})) {
    if (!project || typeof project !== 'object' || !Array.isArray(project.requirements)) continue;
    if (project.requirements.some(isWithdrawnAwaiting)) return true;
  }
  return false;
}

// Legacy withdrawn requirements written before withdrawal cleared `awaiting_decision`
// violate bridge.db's `withdrawn_not_awaiting` CHECK and are unreachable via
// projectRequirements() (`!item.withdrawnAt`). Normalize status to `in_progress`
// idempotently while preserving `withdrawnAt` and all unrelated records.
export function normalizeWithdrawnAwaitingRequirements(projects) {
  let normalized = 0;
  for (const project of Object.values(projects ?? {})) {
    if (!project || typeof project !== 'object' || !Array.isArray(project.requirements)) continue;
    for (const item of project.requirements) {
      if (!isWithdrawnAwaiting(item)) continue;
      item.status = 'in_progress';
      normalized += 1;
    }
  }
  return normalized;
}

// `onRequirementCompleted(ids)` and `onRequirementCreated(ids)` run after a write that
// changed requirements (event-driven triggers); they never run inside the file lock or fail a write.
export function createProjectStore({ file, now = () => Date.now(), onRequirementCompleted = null, onRequirementCreated = null }) {
  const state = createStateFile({ file, schema: PROJECT_SCHEMA, initial: () => ({ projects: {} }), migrate: upgradeProjectRecord });
  migrateLegacyProjects(file, state);

  function all() {
    return state.read().projects ?? {};
  }

  return {
    file,
    get(id) {
      const raw = (state.readView().projects ?? {})[id];
      return raw ? (displayed(structuredClone(raw)) ?? null) : null;
    },
    getView(id) {
      const raw = (state.readView().projects ?? {})[id];
      return raw ? (displayed(raw) ?? null) : null;
    },
    list() {
      return Object.values(all()).map(displayed);
    },
    listView() {
      return Object.values(state.readView().projects ?? {}).map(displayed);
    },
    ensureDefault() {
      const existing = (state.readView().projects ?? {})[DEFAULT_PROJECT_ID];
      if (existing) return structuredClone(existing);
      return state.mutate(({ projects }) => {
        const iso = new Date(now()).toISOString();
        return projects[DEFAULT_PROJECT_ID] ??= {
          id: DEFAULT_PROJECT_ID, name: '未分類', nameSource: 'owner',
          version: 1, createdAt: iso, updatedAt: iso,
        };
      });
    },
    // Reference files (like Claude Projects knowledge) live next to the state
    // file; sessions get their paths, never their bytes.
    filesDir: join(dirname(file), 'project-files'),
    filesFor(project) {
      return (project?.files ?? []).map((item) => ({ name: item.name, path: item.path, sha256: item.sha256 }));
    },
    mutate(fn) {
      let completed = [];
      let created = [];
      let skipped = false;
      const out = state.mutate((doc, controls) => {
        doc.projects ??= {};
        const beforeCompleted = onRequirementCompleted ? completedRequirementIds(doc.projects) : null;
        const beforeCreated = onRequirementCreated ? notStartedRequirementIds(doc.projects) : null;
        const result = fn(doc.projects, {
          skipWrite() {
            skipped = true;
            controls.skipWrite();
          },
        });
        if (result !== null && typeof result === 'object' && Object.hasOwn(result, SKIP_WRITE)) skipped = true;
        if (!skipped) {
          normalizeWithdrawnAwaitingRequirements(doc.projects);
          if (beforeCompleted) completed = [...completedRequirementIds(doc.projects)].filter((id) => !beforeCompleted.has(id));
          if (beforeCreated) created = [...notStartedRequirementIds(doc.projects)].filter((id) => !beforeCreated.has(id));
        }
        return result;
      });
      if (!skipped && completed.length) queueMicrotask(() => { try { onRequirementCompleted(completed); } catch { /* never fails a write */ } });
      if (!skipped && created.length) queueMicrotask(() => { try { onRequirementCreated(created); } catch { /* never fails a write */ } });
      return out;
    },
    // The instructions a session must apply: the stored body only. A legacy
    // `instructionRef` is metadata and is deliberately not read.
    instructionsFor(project) {
      if (!project) return null;
      if (typeof project.instructions === 'string' && project.instructions.trim() !== '') {
        return {
          body: project.instructions,
          hash: hashBody(project.instructions),
          version: project.instructionVersion ?? 0,
          source: 'body',
        };
      }
      return null;
    },
    now,
  };
}

// Projects written before the body was stored (schema 1) kept only a hash over
// a reference plus a hash of text the Bridge never kept, so the body cannot be
// re-derived. They are converted once: identity, name and reference survive as
// metadata, the instruction body starts empty and the app re-saves it from the
// phone.
function migrateLegacyProjects(file, state) {
  let raw;
  try {
    raw = readFileSync(file, 'utf8');
  } catch {
    return; // no state yet
  }
  let doc;
  try {
    doc = JSON.parse(raw);
  } catch {
    return; // createJsonFile reports corruption with the operator-facing error
  }
  if (!doc || typeof doc !== 'object') return;
  const needsSchemaUpgrade = [1, 2].includes(doc.schema);
  const needsWithdrawnNormalization = doc.schema === PROJECT_SCHEMA && hasWithdrawnAwaitingRequirements(doc.projects);
  if (!needsSchemaUpgrade && !needsWithdrawnNormalization) return;
  state.mutate((current, controls) => {
    const normalized = normalizeWithdrawnAwaitingRequirements(current.projects);
    if (!needsSchemaUpgrade && normalized === 0) controls.skipWrite();
  });
}

function upgradeProjectRecord(legacy) {
  if (![1, 2].includes(legacy?.schema)) return legacy;
  const projects = legacy.projects ?? {};
  if (legacy.schema === 1) for (const record of Object.values(projects)) {
    Object.assign(record, {
      instructionRef: record.instructionRef ?? null, instructions: null,
      instructionVersion: record.instructionVersion ?? 0, instructionHash: null, instructionHistory: [],
    });
    delete record.instructionTextHash;
  }
  normalizeWithdrawnAwaitingRequirements(projects);
  return { ...legacy, schema: PROJECT_SCHEMA, projects };
}

// --- routes -----------------------------------------------------------------

export function createProjectRoutes({ projects, now = () => Date.now(), refs = null, choices = () => ({ profiles: [] }),
  projectSessions = () => [], sessionMembership = () => new Map(), monetTokenHash = null, onRequirementApprovalChange = null,
}) {
  const releasesReservation = (error) => error?.writeStarted === false;
  const authorizeMonet = monetAuthorizer(monetTokenHash);
  const auditFile = projects.file ? join(dirname(projects.file), 'owner-approval-audit.jsonl') : null;
  const monetAuditFile = projects.file ? join(dirname(projects.file), 'monet-requirement-audit.jsonl') : null;
  function writeAuditLine(file, entry) {
    if (!file) return;
    try {
      mkdirSync(dirname(file), { recursive: true, mode: 0o700 });
      appendFileSync(file, `${JSON.stringify(entry)}\n`, { mode: 0o600 });
      chmodSync(file, 0o600);
    } catch { /* Best effort; state write already committed. */ }
  }
  const writeApprovalAudit = (entry) => writeAuditLine(auditFile, entry);
  const writeMonetRequirementAudit = (entry) => writeAuditLine(monetAuditFile, entry);
  const requirementSnapshot = (row) => row ? {
    status: row.status ?? null,
    flowId: row.flowId ?? null,
    requiresOwnerApproval: row.requiresOwnerApproval === true,
    ownerApprovalState: row.ownerApprovalState ?? (row.requiresOwnerApproval === true ? 'pending' : 'none'),
    acceptance: Array.isArray(row.acceptance)
      ? row.acceptance.map((item) => ({ id: item.id, status: item.status }))
      : [],
    verifiedBy: row.verifiedBy ?? null,
    verifiedAt: row.verifiedAt ?? null,
  } : null;
  const approvalSnapshot = (row) => row ? {
    requiresOwnerApproval: row.requiresOwnerApproval === true,
    ownerApprovalState: row.ownerApprovalState ?? (row.requiresOwnerApproval === true ? 'pending' : 'none'),
    ownerApprovedAt: row.ownerApprovedAt ?? null,
    ownerApprovedBy: row.ownerApprovedBy ?? null,
    ownerApprovalNote: row.ownerApprovalNote ?? null,
    approvalReason: row.approvalReason ?? null,
  } : null;

  function parseDefaultProfile(value) {
    if (value === undefined || value === null) return null;
    const catalog = choices();
    if (typeof value !== 'string' || !(catalog.switchProfiles ?? catalog.profiles).some((item) => item.id === value)) {
      throw badRequest('model_choice_invalid', 'choose a listed project default profile');
    }
    return value;
  }

  function decorate(item) {
    return refs ? { ...item, ref: refs.refFor('project', item.id) } : item;
  }
  function assign(project) {
    if (!refs || !project) return;
    refs.assign('project', project.id, project.name, projectRefItem(project).external);
  }
  function observeVisible() {
    if (!refs) return;
    try {
      refs.observe('project', projects.list().filter((project) => !project.archivedAt).map(projectRefItem));
    } catch {
      // Reconcile never fails the list response it decorates.
    }
  }

  function requireProject(id) {
    const project = projects.get(id);
    if (!project) throw notFound('project not found');
    return project;
  }

  function detail(project, internal = false) {
    const allProjects = projects.listView();
    return {
      ...view(project, allProjects),
      instructions: project.instructions ?? null,
      specification: synthesizeProjectSpecification(project, { includeMarkdown: false }),
      requirementDenominatorLog: project.requirementDenominatorLog ?? [],
      requirements: projectRequirements(project).map(({ evidence, ...row }) => {
        const sequenceState = sequenceStateFor(row, allProjects);
        return {
          ...(internal ? { ...row, evidence } : row),
          dotsStatus: dotsStatusOf(row),
          dotsUsage: normalizeDotsUsage(row),
          ...(sequenceState ? { sequenceState } : {}),
        };
      }),
      files: (project.files ?? []).map(({ id, name, size, mimeType, sha256, createdAt }) => ({ id, name, size, mimeType, sha256, createdAt })),
    };
  }

  function specification({ params, req }) {
    const project = requireProject(params[0]);
    const data = decorate({
      id: project.id,
      name: displayed(project).name,
      version: project.version,
      etag: etagFor(project.version),
      specification: synthesizeProjectSpecification(project, { includeMarkdown: true }),
    });
    const fingerprint = createHash('sha256').update(JSON.stringify(data)).digest('hex').slice(0, 24);
    const etag = `W/"${project.version}-${fingerprint}"`;
    const match = req?.headers?.['if-none-match'];
    if (typeof match === 'string' && match.split(',').some((tag) => tag.trim() === '*' || tag.trim().replace(/^W\//, '') === etag.slice(2))) {
      return { status: 304, headers: { etag } };
    }
    return { status: 200, data, headers: { etag } };
  }

  function mismatch(project) {
    return new BridgeError(412, 'version_mismatch', `project is at version ${project.version}; read it again before updating`, {
      details: {
        current: {
          id: project.id,
          version: project.version,
          etag: etagFor(project.version),
          instructionVersion: project.instructionVersion ?? 0,
          instructionHash: project.instructionHash ?? null,
          instructionRef: project.instructionRef ?? null,
          instructions: project.instructions ?? null,
          defaultProfile: project.defaultProfile ?? null,
          progressNote: project.progressNote ?? null,
          requirements: projectRequirements(project).map(({ evidence, ...row }) => row),
        },
      },
    });
  }

  async function suggest({ rawBody }) {
    const { prompt } = parseObjectBody(rawBody);
    if (typeof prompt !== 'string' || !prompt.trim() || Buffer.byteLength(prompt) > 128 * 1024) {
      throw badRequest('payload_invalid', 'expected a non-empty prompt up to 128 KiB');
    }
    const projectId = await suggestProject(prompt, projects.list());
    const current = projectId && projects.get(projectId);
    return { status: 200, data: { projectId: current && !current.archivedAt ? current.id : null } };
  }

  function list({ req }) {
    const url = new URL(req.url ?? '/', 'http://127.0.0.1');
    const limit = parseLimit(url.searchParams.get('limit'));
    const offset = parseCursor(url.searchParams.get('cursor'));
    const archivedOnly = url.searchParams.get('archived') === 'only';
    const allProjects = projects.list();
    const items = allProjects
      .filter((project) => Boolean(project.archivedAt) === archivedOnly)
      .sort((a, b) => (a.updatedAt === b.updatedAt ? a.id.localeCompare(b.id) : b.updatedAt.localeCompare(a.updatedAt)))
      .map((project) => view(project, allProjects));
    const page = items.slice(offset, offset + limit);
    observeVisible();
    return conditionalJson(req, {
      items: page.map(decorate),
      nextCursor: offset + limit < items.length ? encodeCursor(offset + limit) : null,
    });
  }

  function get({ params, req, internalFullSessions = false }) {
    const project = requireProject(params[0]);
    const data = decorate({ ...detail(project, internalFullSessions), ...sessionPage(projectSessions(project.id), req?.url, internalFullSessions, project.id) });
    // The body carries the document version for writes. The response tag also
    // tracks this page, membership, and live Session summaries for polling.
    const fingerprint = createHash('sha256').update(JSON.stringify(data)).digest('hex').slice(0, 24);
    const etag = `W/"${project.version}-${fingerprint}"`;
    const match = req?.headers?.['if-none-match'];
    if (typeof match === 'string' && match.split(',').some((tag) => tag.trim() === '*' || tag.trim().replace(/^W\//, '') === etag.slice(2))) {
      return { status: 304, headers: { etag } };
    }
    return { status: 200, data, headers: { etag } };
  }

  function versions({ params }) {
    const project = requireProject(params[0]);
    const items = [...(project.instructionHistory ?? [])].reverse();
    return { status: 200, data: { items, nextCursor: null } };
  }

  function create({ device, rawBody, reuseName = false, author = 'owner' }) {
    let name;
    let nameSource;
    let instructions;
    let instructionHash;
    let specificationBody;
    let specificationHash;
    let defaultProfile;
    let progressNote;
    try {
      const body = parseObjectBody(rawBody);
      name = parseName(body.name, { required: true });
      nameSource = author === 'agent' ? 'auto' : parseNameSource(body.nameSource);
      if (author === 'agent') assertOwnerSurface(name, 'name');
      rejectInstructionRef(body);
      instructions = parseInstructions(body.instructions);
      instructionHash = instructions === null ? null : hashBody(instructions);
      specificationBody = parseSpecificationBody(body.specification);
      specificationHash = specificationBody === null ? null : hashBody(specificationBody);
      defaultProfile = parseDefaultProfile(body.defaultProfile);
      progressNote = parseProgressNote(body.progressNote ?? null);
    } catch (error) {
      throw markBeforeWrite(error);
    }
    const t = now();
    const iso = new Date(t).toISOString();

    let reused = false;
    const project = projects.mutate((all) => {
      if (reuseName) {
        const matches = Object.values(all).filter((item) => !item.archivedAt && (item.name === name || displayed(item).name === name));
        if (matches.length > 1) throw conflict('project_ambiguous', 'several active projects use this name; use the ID');
        if (matches.length === 1) { reused = true; return matches[0]; }
      }
      let id;
      do {
        id = `prj_${randomBytes(6).toString('hex')}`;
      } while (all[id]);
      const record = {
        id,
        name,
        nameSource,
        defaultProfile,
        progressNote,
        instructionRef: null,
        instructions,
        instructionHash,
        instructionVersion: instructionHash === null ? 0 : 1,
        instructionHistory: instructionHash === null
          ? []
          : [{ version: 1, hash: instructionHash, body: instructions, updatedAt: iso }],
        ...(specificationBody !== null ? {
          specification: specificationBody,
          specificationHash,
          specificationVersion: 1,
          specificationUpdatedAt: iso,
        } : {}),
        version: 1,
        createdAt: iso,
        updatedAt: iso,
        createdBy: device?.id ?? null,
      };
      all[id] = record;
      return record;
    });

    assign(project);
    return { status: reused ? 200 : 201, data: decorate({ ...detail(project), ...sessionPage(reused ? projectSessions(project.id) : []) }),
      headers: { etag: etagFor(project.version) } };
  }

  function patch({ device, rawBody, params, req, author = 'owner' }) {
    let current;
    let expected;
    let name;
    let nameSource;
    let nextInstructions;
    let refCleared;
    let instructionsChanged;
    let nextHash;
    let nextSpecification;
    let specificationChanged;
    let nextSpecHash;
    let archivedChanged;
    let nextArchivedAt;
    let nextDefaultProfile;
    let nextProgressNote;
    let changed;
    let iso;
    try {
      current = requireProject(params[0]);
      expected = requireIfMatch(req.headers['if-match'], current, mismatch);
      const body = parseObjectBody(rawBody);
      iso = new Date(now()).toISOString();

      const requested = body.name !== undefined || body.nameSource !== undefined
        || body.instructionRef !== undefined || body.instructions !== undefined || body.specification !== undefined
        || body.archived !== undefined || body.defaultProfile !== undefined || body.progressNote !== undefined;
      if (!requested) throw badRequest('payload_invalid', 'no supported change was requested');

      name = body.name === undefined ? undefined : parseName(body.name, { required: true });
      if (body.nameSource !== undefined && name === undefined) {
        throw badRequest('payload_invalid', 'nameSource is only meaningful together with name');
      }
      nameSource = body.nameSource === undefined ? undefined : parseNameSource(body.nameSource);
      if (name !== undefined && author === 'agent') { assertOwnerSurface(name, 'name'); nameSource = 'auto'; }
      if (name !== undefined && current.nameSource === 'owner' && nameSource === 'auto') {
        // Owner-given names always win: an automatic rename is refused, not
        // silently ignored, so the caller cannot believe it succeeded.
        throw conflict('name_source_locked', 'the project name was chosen by the owner and cannot be replaced automatically');
      }

      // `instructionRef: null` is the only accepted ref value: it clears legacy
      // metadata written before refs were refused. Any other value is refused.
      // Saving a body also drops the legacy ref, so a record never shows both.
      rejectInstructionRef(body);
      nextInstructions = body.instructions === undefined
        ? (current.instructions ?? null)
        : parseInstructions(body.instructions);
      refCleared = (current.instructionRef ?? null) !== null
        && (body.instructionRef === null || nextInstructions !== null);

      instructionsChanged = nextInstructions !== (current.instructions ?? null);
      nextHash = instructionsChanged
        ? (nextInstructions === null ? null : hashBody(nextInstructions))
        : (current.instructionHash ?? null);
      nextSpecification = body.specification === undefined
        ? (current.specification ?? null)
        : parseSpecificationBody(body.specification);
      specificationChanged = nextSpecification !== (current.specification ?? null);
      nextSpecHash = specificationChanged
        ? (nextSpecification === null ? null : hashBody(nextSpecification))
        : (current.specificationHash ?? null);
      const identityChanged = name !== undefined && name !== current.name;

      // A PATCH that names fields identical to the stored state is accepted as a
      // no-op: the caller read the current version, and nothing is bumped.
      if (body.archived !== undefined && typeof body.archived !== 'boolean') {
        throw badRequest('payload_invalid', 'archived must be a boolean');
      }
      archivedChanged = body.archived !== undefined && body.archived !== Boolean(current.archivedAt);
      nextArchivedAt = body.archived ? iso : null;
      if (current.id === DEFAULT_PROJECT_ID && (archivedChanged || identityChanged)) {
        throw conflict('project_reserved', 'the default project cannot be renamed or archived');
      }
      nextProgressNote = body.progressNote === undefined ? current.progressNote ?? null : parseProgressNote(body.progressNote);
      nextDefaultProfile = body.defaultProfile === undefined ? (current.defaultProfile ?? null) : parseDefaultProfile(body.defaultProfile);
      changed = identityChanged || instructionsChanged || specificationChanged || refCleared || archivedChanged
        || nextDefaultProfile !== (current.defaultProfile ?? null) || nextProgressNote !== (current.progressNote ?? null);
    } catch (error) {
      throw markBeforeWrite(error);
    }

    let updated;
    try {
      updated = projects.mutate((all) => {
        const record = all[current.id];
        if (!record || record.version !== expected) throw mismatch(record ?? current);
        if (!changed) return record;
        if (name !== undefined) {
          record.name = name;
          record.nameSource = nameSource ?? 'owner';
        }
        record.defaultProfile = nextDefaultProfile;
        record.progressNote = nextProgressNote;
        if (refCleared) record.instructionRef = null;
        if (archivedChanged) record.archivedAt = nextArchivedAt;
        record.instructions = nextInstructions;
        if (instructionsChanged) {
          record.instructionVersion = (record.instructionVersion ?? 0) + 1;
          record.instructionHash = nextHash;
          record.instructionHistory = [
            ...(record.instructionHistory ?? []),
            {
              version: record.instructionVersion,
              hash: nextHash,
              body: nextInstructions,
              updatedAt: iso,
            },
          ].slice(-INSTRUCTION_HISTORY_LIMIT);
        }
        if (specificationChanged) {
          record.specification = nextSpecification;
          record.specificationVersion = (record.specificationVersion ?? 0) + 1;
          record.specificationHash = nextSpecHash;
          record.specificationUpdatedAt = iso;
        }
        record.version += 1;
        record.updatedAt = iso;
        record.updatedBy = device?.id ?? null;
        return record;
      });
    } catch (error) {
      // The callback throws before the state file is replaced, so a version
      // mismatch wrote nothing.
      if (error?.status === 412) throw markBeforeWrite(error);
      throw error;
    }

    if (archivedChanged) observeVisible();
    return { status: 200, data: decorate(detail(updated)), headers: { etag: etagFor(updated.version) } };
  }

  function requirement(action) {
    return ({ device, rawBody, params, req, internalFullSessions = false, author = 'owner' }) => {
      let updated;
      let auditEntry = null;
      let approvalSync = null;
      try {
        const current = requireProject(params[0]);
        const expected = requireIfMatch(req.headers['if-match'], current, mismatch);
        const body = parseObjectBody(rawBody);
        const iso = new Date(now()).toISOString();
        const changeBody = action === 'approval' && body.approvedBy === undefined
          ? { ...body, approvedBy: device?.id ?? author }
          : body;
        updated = projects.mutate((all) => {
          const record = all[current.id];
          if (!record || record.version !== expected) throw mismatch(record ?? current);
          if (record.archivedAt) throw conflict('project_archived', 'restore the project before changing requirements');
          const beforeRow = params[1] ? projectRequirements(record).find((row) => row.id === params[1]) : null;
          const before = approvalSnapshot(beforeRow);
          const membership = sessionMembership();
          if (changeRequirement(record, { action, id: params[1], body: changeBody, iso, author, belongs: (id) => membership.get(id) === record.id })) {
            record.version += 1;
            record.updatedAt = iso;
            record.updatedBy = device?.id ?? null;
            const afterRow = params[1]
              ? projectRequirements(record).find((row) => row.id === params[1])
              : action === 'add' ? projectRequirements(record).at(-1) : null;
            const after = approvalSnapshot(afterRow);
            if (afterRow && JSON.stringify(before) !== JSON.stringify(after)) {
              auditEntry = {
                at: iso,
                projectId: record.id,
                requirementId: afterRow.id,
                route: action === 'approval' ? 'owner_device_approval' : `requirement_${action}`,
                author,
                by: device?.id ?? author,
                before,
                after,
              };
            }
          }
          if (author === 'owner' && params[1] && (action === 'approval' || auditEntry)) {
            const syncRow = projectRequirements(record).find((row) => row.id === params[1]);
            if (syncRow) {
              approvalSync = {
                projectId: record.id,
                requirementId: syncRow.id,
                blocked: isOwnerApprovalBlocked(syncRow),
                action: action === 'approval' ? body.action : null,
              };
            }
          }
          return record;
        });
      } catch (error) {
        if (error instanceof BridgeError) throw markBeforeWrite(error);
        throw error;
      }
      if (auditEntry) writeApprovalAudit(auditEntry);
      if (approvalSync && typeof onRequirementApprovalChange === 'function') {
        try { onRequirementApprovalChange(approvalSync); } catch { /* Best effort; project mutation already committed. */ }
      }
      return { status: action === 'add' ? 201 : 200, data: decorate({ ...detail(updated, internalFullSessions), ...sessionPage(projectSessions(updated.id), undefined, internalFullSessions) }),
        headers: { etag: etagFor(updated.version) } };
    };
  }

  // Path B: explicit owner-instruction unlock/approval via the trusted Monet credential.
  // Autonomous AI calls to generic requirement_update remain hard-blocked (403); this route
  // requires both the Monet bearer token AND an explicit ownerInstruction audit reason.
  function monetOwnerApproval({ req, rawBody, params }) {
    authorizeMonet(req);
    let updated;
    let updatedRow;
    let auditEntry = null;
    try {
      const current = requireProject(params[0]);
      const body = parseObjectBody(rawBody);
      const allowedKeys = ['action', 'ownerInstruction', 'reason'];
      if (!Object.keys(body).length || Object.keys(body).some((key) => !allowedKeys.includes(key))) {
        throw badRequest('payload_invalid', `expected fields: ${allowedKeys.join(', ')}`);
      }
      if (!['approve', 'unlock', 'lock'].includes(body.action)) {
        throw badRequest('payload_invalid', 'action must be approve, unlock or lock');
      }
      const ownerInstruction = typeof body.ownerInstruction === 'string' ? body.ownerInstruction.trim() : '';
      if (['approve', 'unlock'].includes(body.action) && (ownerInstruction.length < 4 || Buffer.byteLength(ownerInstruction) > 600 || ownerInstruction.includes('\0'))) {
        throw badRequest('owner_instruction_required', 'explicit ownerInstruction (4-600 bytes) is required to approve or unlock a requirement');
      }
      const iso = new Date(now()).toISOString();
      const changeBody = {
        action: body.action,
        approvedBy: 'owner_instruction',
        ...(ownerInstruction ? { ownerInstruction } : {}),
        ...(body.reason !== undefined ? { reason: body.reason } : {}),
      };
      updated = projects.mutate((all) => {
        const record = all[current.id];
        if (!record) throw notFound('project not found');
        if (record.archivedAt) throw conflict('project_archived', 'restore the project before changing requirements');
        const beforeRow = projectRequirements(record).find((row) => row.id === params[1]);
        const before = approvalSnapshot(beforeRow);
        if (changeRequirement(record, { action: 'approval', id: params[1], body: changeBody, iso, author: 'owner_instruction', belongs: () => true })) {
          record.version += 1;
          record.updatedAt = iso;
          record.updatedBy = 'owner_instruction';
        }
        updatedRow = projectRequirements(record).find((row) => row.id === params[1]);
        const after = approvalSnapshot(updatedRow);
        auditEntry = {
          at: iso,
          projectId: record.id,
          requirementId: params[1],
          route: 'monet_owner_instruction',
          action: body.action,
          author: 'owner_instruction',
          by: 'owner_instruction',
          ownerInstruction: ownerInstruction || null,
          reason: typeof body.reason === 'string' ? body.reason : null,
          before,
          after,
        };
        return record;
      });
    } catch (error) {
      if (error instanceof BridgeError) throw markBeforeWrite(error);
      throw error;
    }
    if (auditEntry) writeApprovalAudit(auditEntry);
    let syncedFollowupIds = [];
    if (updatedRow && typeof onRequirementApprovalChange === 'function') {
      try {
        const synced = onRequirementApprovalChange({
          projectId: updated.id,
          requirementId: updatedRow.id,
          blocked: isOwnerApprovalBlocked(updatedRow),
          action: auditEntry?.action ?? null,
        });
        if (Array.isArray(synced)) syncedFollowupIds = synced;
      } catch { /* Best effort; project mutation already committed. */ }
    }
    return {
      status: 200,
      data: {
        project: decorate(detail(updated)),
        requirement: updatedRow,
        auditLogged: true,
        ...(syncedFollowupIds.length ? { syncedFollowupIds } : {}),
      },
      headers: { etag: etagFor(updated.version) },
    };
  }

  function rejectApprovalLockFields(body) {
    if (body && typeof body === 'object' && APPROVAL_FIELDS.some((key) => body[key] !== undefined)) {
      throw new BridgeError(
        403,
        'owner_approval_unlock_forbidden',
        'only the owner or an explicit owner-authorized approval path may approve or unlock a locked requirement',
      );
    }
  }

  function applyMonetAcceptOp(record, { requirementId, body, iso, membership }) {
    rejectApprovalLockFields(body);
    const allowedKeys = ['acceptance', 'acceptAll', 'complete', 'verifiedBy', 'note', 'details', 'evidence', 'deliverables', 'requestId', 'reason'];
    if (!Object.keys(body).length || Object.keys(body).some((key) => !allowedKeys.includes(key))) {
      throw badRequest('payload_invalid', `expected fields: ${allowedKeys.join(', ')}`);
    }
    if (body.acceptAll !== true && body.acceptance === undefined) {
      throw badRequest('payload_invalid', 'acceptance or acceptAll:true is required');
    }
    if (body.complete !== undefined && typeof body.complete !== 'boolean') {
      throw badRequest('payload_invalid', 'complete must be a boolean');
    }
    if (body.reason !== undefined && body.reason !== null) {
      if (typeof body.reason !== 'string' || !body.reason.trim() || Buffer.byteLength(body.reason, 'utf8') > 600 || body.reason.includes('\0')) {
        throw badRequest('payload_invalid', 'reason must be text up to 600 bytes');
      }
    }
    if (body.note !== undefined && body.note !== null) {
      if (!validVerificationNote(body.note)) {
        throw new BridgeError(422, 'requirement_note_invalid', 'note must be a single line of at most 200 characters');
      }
      assertOwnerSurface(body.note, 'note');
    }
    if (Array.isArray(body.acceptance)) {
      for (const entry of body.acceptance) {
        if (entry && typeof entry === 'object' && typeof entry.note === 'string' && entry.note.trim()) {
          assertOwnerSurface(entry.note, 'note');
        }
      }
    }
    if (typeof body.details === 'string' && body.details.trim()) {
      assertOwnerSurface(body.details, 'details');
    }
    const beforeRow = projectRequirements(record).find((row) => row.id === requirementId);
    if (!beforeRow) throw notFound('requirement not found');
    assertOwnerApprovalUnlocked(beforeRow);
    const before = requirementSnapshot(beforeRow);
    const mergedAcceptance = mergeAcceptanceUpdates(beforeRow.acceptance, {
      acceptance: body.acceptance,
      acceptAll: body.acceptAll === true,
      defaultNote: body.note ?? null,
      iso,
    });
    if (mergedAcceptance === null) {
      if (beforeRow.flowId) {
        throw new BridgeError(422, 'acceptance_missing', 'flow requirements need acceptance items before completion');
      }
      throw badRequest('acceptance_empty', 'requirement has no acceptance items to pass');
    }
    const updateBody = { acceptance: mergedAcceptance };
    if (body.complete === true) {
      const verifiedBy = body.verifiedBy ?? 'monet';
      if (!isVerifier(verifiedBy)) {
        throw new BridgeError(422, 'requirement_verifier_invalid', 'verifiedBy must be monet, reviewer or a Bridge session ID');
      }
      if (!validVerificationNote(body.note)) {
        throw new BridgeError(422, 'requirement_verification_required', 'completed requires verifiedBy and note');
      }
      updateBody.status = 'completed';
      updateBody.verifiedBy = verifiedBy;
      updateBody.note = body.note;
    } else {
      if (body.verifiedBy !== undefined) updateBody.verifiedBy = body.verifiedBy;
      if (body.note !== undefined) updateBody.note = body.note;
    }
    for (const key of ['details', 'evidence', 'deliverables', 'requestId']) {
      if (body[key] !== undefined) updateBody[key] = body[key];
    }
    const changed = changeRequirement(record, {
      action: 'update',
      id: requirementId,
      body: updateBody,
      iso,
      author: 'monet',
      belongs: (id) => membership.get(id) === record.id,
    });
    const afterRow = projectRequirements(record).find((row) => row.id === requirementId);
    return {
      changed,
      requirement: structuredClone(afterRow),
      audit: {
        at: iso,
        projectId: record.id,
        requirementId,
        route: 'monet_requirement_acceptance',
        author: 'monet',
        complete: body.complete === true,
        reason: typeof body.reason === 'string' ? body.reason.trim() : null,
        before,
        after: requirementSnapshot(afterRow),
      },
    };
  }

  function applyMonetWithdrawOp(record, { requirementId, body, iso, membership }) {
    rejectApprovalLockFields(body);
    const allowedKeys = ['reason'];
    if (!Object.keys(body).length || Object.keys(body).some((key) => !allowedKeys.includes(key))) {
      throw badRequest('payload_invalid', 'expected field: reason');
    }
    if (typeof body.reason !== 'string' || !body.reason.trim() || Buffer.byteLength(body.reason, 'utf8') > 800 || body.reason.includes('\0')) {
      throw badRequest('payload_invalid', 'reason must be non-empty text up to 800 bytes');
    }
    const reason = body.reason.trim();
    assertOwnerSurface(reason, 'reason');
    const beforeRow = projectRequirements(record).find((row) => row.id === requirementId);
    if (!beforeRow) throw notFound('requirement not found');
    const before = requirementSnapshot(beforeRow);
    const changed = changeRequirement(record, {
      action: 'withdraw',
      id: requirementId,
      body: { reason },
      iso,
      author: 'monet',
      belongs: (id) => membership.get(id) === record.id,
    });
    return {
      changed,
      requirementId,
      withdrawnAt: iso,
      audit: {
        at: iso,
        projectId: record.id,
        requirementId,
        route: 'monet_requirement_withdraw',
        author: 'monet',
        reason,
        before,
        after: { status: 'withdrawn', withdrawnAt: iso },
      },
    };
  }

  // Trusted Monet-only single acceptance pass/completion route.
  function monetRequirementAcceptance({ req, rawBody, params }) {
    authorizeMonet(req);
    let updated;
    let outcome;
    try {
      const current = requireProject(params[0]);
      const body = parseObjectBody(rawBody);
      const iso = new Date(now()).toISOString();
      const membership = sessionMembership();
      updated = projects.mutate((all) => {
        const record = all[current.id];
        if (!record) throw notFound('project not found');
        if (record.archivedAt) throw conflict('project_archived', 'restore the project before changing requirements');
        outcome = applyMonetAcceptOp(record, { requirementId: params[1], body, iso, membership });
        if (outcome.changed) {
          record.version += 1;
          record.updatedAt = iso;
          record.updatedBy = 'monet';
        }
        return record;
      });
    } catch (error) {
      if (error instanceof BridgeError) throw markBeforeWrite(error);
      throw error;
    }
    writeMonetRequirementAudit(outcome.audit);
    return {
      status: 200,
      data: {
        project: decorate(detail(updated)),
        requirement: outcome.requirement,
        changed: outcome.changed,
        auditLogged: true,
      },
      headers: { etag: etagFor(updated.version) },
    };
  }

  // Trusted Monet-only single non-locked duplicate/flow/acceptance withdrawal route.
  function monetRequirementWithdraw({ req, rawBody, params }) {
    authorizeMonet(req);
    let updated;
    let outcome;
    try {
      const current = requireProject(params[0]);
      const body = parseObjectBody(rawBody);
      const iso = new Date(now()).toISOString();
      const membership = sessionMembership();
      updated = projects.mutate((all) => {
        const record = all[current.id];
        if (!record) throw notFound('project not found');
        if (record.archivedAt) throw conflict('project_archived', 'restore the project before changing requirements');
        outcome = applyMonetWithdrawOp(record, { requirementId: params[1], body, iso, membership });
        if (outcome.changed) {
          record.version += 1;
          record.updatedAt = iso;
          record.updatedBy = 'monet';
        }
        return record;
      });
    } catch (error) {
      if (error instanceof BridgeError) throw markBeforeWrite(error);
      throw error;
    }
    writeMonetRequirementAudit(outcome.audit);
    return {
      status: 200,
      data: {
        project: decorate(detail(updated)),
        requirementId: outcome.requirementId,
        withdrawnAt: outcome.withdrawnAt,
        changed: outcome.changed,
        auditLogged: true,
      },
      headers: { etag: etagFor(updated.version) },
    };
  }

  // Trusted Monet-only batch acceptance/withdrawal route (atomic by default).
  function monetRequirementBatch({ req, rawBody, params }) {
    authorizeMonet(req);
    let updated;
    let batchId;
    let atomic;
    let results = [];
    const auditEntries = [];
    try {
      const current = requireProject(params[0]);
      const body = parseObjectBody(rawBody);
      rejectApprovalLockFields(body);
      const allowedTop = ['operations', 'atomic'];
      if (!Object.keys(body).length || Object.keys(body).some((key) => !allowedTop.includes(key))) {
        throw badRequest('payload_invalid', 'expected fields: operations, optional atomic');
      }
      atomic = body.atomic === undefined ? true : body.atomic;
      if (typeof atomic !== 'boolean') throw badRequest('payload_invalid', 'atomic must be a boolean');
      if (!Array.isArray(body.operations) || !body.operations.length || body.operations.length > 50) {
        throw badRequest('payload_invalid', 'operations must be a non-empty array of 1-50 items');
      }
      const seenReqIds = new Set();
      const normalized = body.operations.map((rawOp, index) => {
        if (!rawOp || typeof rawOp !== 'object' || Array.isArray(rawOp)) {
          throw badRequest('payload_invalid', `operation[${index}] must be an object`);
        }
        rejectApprovalLockFields(rawOp);
        const { op, requirementId, ...opBody } = rawOp;
        if (!['accept', 'withdraw'].includes(op)) {
          throw badRequest('payload_invalid', `operation[${index}].op must be accept or withdraw`);
        }
        if (typeof requirementId !== 'string' || !REQUIREMENT_ID.test(requirementId)) {
          throw badRequest('payload_invalid', `operation[${index}].requirementId is invalid`);
        }
        if (seenReqIds.has(requirementId)) {
          throw badRequest('payload_invalid', `duplicate requirementId in batch: ${requirementId}`);
        }
        seenReqIds.add(requirementId);
        return { index, op, requirementId, body: opBody };
      });

      const iso = new Date(now()).toISOString();
      batchId = `bat_${randomBytes(6).toString('hex')}`;
      const membership = sessionMembership();
      updated = projects.mutate((all) => {
        const record = all[current.id];
        if (!record) throw notFound('project not found');
        if (record.archivedAt) throw conflict('project_archived', 'restore the project before changing requirements');
        let anyChanged = false;
        if (atomic) {
          const working = structuredClone(record);
          const stagedResults = [];
          const stagedAudits = [];
          for (const item of normalized) {
            try {
              const out = item.op === 'accept'
                ? applyMonetAcceptOp(working, { requirementId: item.requirementId, body: item.body, iso, membership })
                : applyMonetWithdrawOp(working, { requirementId: item.requirementId, body: item.body, iso, membership });
              if (out.changed) anyChanged = true;
              stagedAudits.push({ ...out.audit, batchId, batchIndex: item.index, atomic: true });
              stagedResults.push({
                index: item.index,
                op: item.op,
                requirementId: item.requirementId,
                ok: true,
                changed: out.changed,
                ...(item.op === 'accept' ? { status: out.requirement?.status ?? null } : { withdrawnAt: out.withdrawnAt }),
              });
            } catch (error) {
              if (error instanceof BridgeError) {
                throw new BridgeError(error.status, error.code, error.message, {
                  retryable: error.retryable,
                  details: { ...(error.details ?? {}), index: item.index, op: item.op, requirementId: item.requirementId },
                });
              }
              throw error;
            }
          }
          record.requirements = working.requirements;
          if (working.requirementDenominatorLog !== undefined) {
            record.requirementDenominatorLog = working.requirementDenominatorLog;
          }
          results = stagedResults;
          auditEntries.push(...stagedAudits);
        } else {
          for (const item of normalized) {
            const working = structuredClone(record);
            try {
              const out = item.op === 'accept'
                ? applyMonetAcceptOp(working, { requirementId: item.requirementId, body: item.body, iso, membership })
                : applyMonetWithdrawOp(working, { requirementId: item.requirementId, body: item.body, iso, membership });
              record.requirements = working.requirements;
              if (working.requirementDenominatorLog !== undefined) {
                record.requirementDenominatorLog = working.requirementDenominatorLog;
              }
              if (out.changed) anyChanged = true;
              auditEntries.push({ ...out.audit, batchId, batchIndex: item.index, atomic: false });
              results.push({
                index: item.index,
                op: item.op,
                requirementId: item.requirementId,
                ok: true,
                changed: out.changed,
                ...(item.op === 'accept' ? { status: out.requirement?.status ?? null } : { withdrawnAt: out.withdrawnAt }),
              });
            } catch (error) {
              if (!(error instanceof BridgeError)) throw error;
              results.push({
                index: item.index,
                op: item.op,
                requirementId: item.requirementId,
                ok: false,
                status: error.status,
                error: error.code,
                message: error.message,
                ...(error.details ? { details: error.details } : {}),
              });
            }
          }
        }
        if (anyChanged) {
          record.version += 1;
          record.updatedAt = iso;
          record.updatedBy = 'monet';
        }
        return record;
      });
    } catch (error) {
      if (error instanceof BridgeError) throw markBeforeWrite(error);
      throw error;
    }
    for (const entry of auditEntries) writeMonetRequirementAudit(entry);
    const succeededCount = results.filter((row) => row.ok).length;
    const failedCount = results.length - succeededCount;
    const changedCount = results.filter((row) => row.ok && row.changed).length;
    return {
      status: 200,
      data: {
        project: decorate(detail(updated)),
        batchId,
        atomic,
        total: results.length,
        succeededCount,
        failedCount,
        changedCount,
        results,
        auditLogged: auditEntries.length > 0,
      },
      headers: { etag: etagFor(updated.version) },
    };
  }

  function addFile({ device, rawBody, params }) {
    let current;
    let name;
    let bytes;
    let mimeType;
    try {
      current = requireProject(params[0]);
      const body = parseObjectBody(rawBody);
      name = parseFileName(body.name);
      bytes = parseFileContent(body.contentBase64);
      mimeType = body.mimeType === undefined || body.mimeType === null ? null : parseMimeType(body.mimeType);
      if ((current.files ?? []).length >= FILES_PER_PROJECT) {
        throw conflict('file_limit_reached', `a project holds at most ${FILES_PER_PROJECT} files`);
      }
    } catch (error) {
      throw markBeforeWrite(error);
    }
    const id = `file_${randomBytes(6).toString('hex')}`;
    const dir = join(projects.filesDir, current.id);
    const stored = storedFileName(id, name);
    if (stored === `${id}-` || Buffer.byteLength(stored, 'utf8') > 255) {
      // A defensive 4xx: the shortener above makes this unreachable, but a
      // filesystem limit must never become an unexplained 500.
      throw markBeforeWrite(badRequest('file_name_too_long', 'name is too long to store on this Mac'));
    }
    const path = join(dir, stored);
    mkdirSync(dir, { recursive: true, mode: 0o700 });
    chmodSync(projects.filesDir, 0o700);
    chmodSync(dir, 0o700);
    writeFileSync(path, bytes, { mode: 0o600, flag: 'wx' });
    const iso = new Date(now()).toISOString();
    let updated;
    try {
      updated = projects.mutate((all) => {
        const record = all[current.id];
        if (!record) throw notFound('project not found');
        if ((record.files ?? []).length >= FILES_PER_PROJECT) {
          throw conflict('file_limit_reached', `a project holds at most ${FILES_PER_PROJECT} files`);
        }
        record.files = [...(record.files ?? []), {
          id,
          name,
          size: bytes.length,
          mimeType,
          sha256: `sha256:${createHash('sha256').update(bytes).digest('hex')}`,
          path,
          createdAt: iso,
        }];
        record.version += 1;
        record.updatedAt = iso;
        record.updatedBy = device?.id ?? null;
        return record;
      });
    } catch (err) {
      rmSync(path, { force: true });
      throw err;
    }
    return { status: 201, data: decorate(detail(updated)), headers: { etag: etagFor(updated.version) } };
  }

  function removeFile({ device, params }) {
    let current;
    let entry;
    try {
      current = requireProject(params[0]);
      entry = (current.files ?? []).find((item) => item.id === params[1]);
      if (!entry) throw notFound('file not found');
    } catch (error) {
      throw markBeforeWrite(error);
    }
    const iso = new Date(now()).toISOString();
    const updated = projects.mutate((all) => {
      const record = all[current.id];
      if (!record) throw notFound('project not found');
      record.files = (record.files ?? []).filter((item) => item.id !== entry.id);
      record.version += 1;
      record.updatedAt = iso;
      record.updatedBy = device?.id ?? null;
      return record;
    });
    rmSync(entry.path, { force: true });
    return { status: 200, data: decorate(detail(updated)), headers: { etag: etagFor(updated.version) } };
  }

  return [
    ...[
      ['POST', /^\/v1\/projects\/(prj_[0-9a-f]{12})\/requirements$/, 'add'],
      ['PUT', /^\/v1\/projects\/(prj_[0-9a-f]{12})\/requirements\/order$/, 'order'],
      ['PATCH', /^\/v1\/projects\/(prj_[0-9a-f]{12})\/requirements\/(req_[0-9a-f]{12})$/, 'update'],
      ['POST', /^\/v1\/projects\/(prj_[0-9a-f]{12})\/requirements\/(req_[0-9a-f]{12})\/approval$/, 'approval'],
      ['DELETE', /^\/v1\/projects\/(prj_[0-9a-f]{12})\/requirements\/(req_[0-9a-f]{12})$/, 'withdraw'],
    ].map(([method, pattern, action]) => ({ method, pattern, auth: true, scope: 'sessions:write',
      idempotent: true, handler: requirement(action), releaseOnError: releasesReservation })),
    {
      method: 'POST',
      pattern: /^\/v1\/monet\/projects\/(prj_[0-9a-f]{12})\/requirements\/(req_[0-9a-f]{12})\/owner-approval$/,
      auth: false,
      bodyLimit: 8192,
      handler: monetOwnerApproval,
    },
    {
      method: 'POST',
      pattern: /^\/v1\/monet\/projects\/(prj_[0-9a-f]{12})\/requirements\/(req_[0-9a-f]{12})\/acceptance$/,
      auth: false,
      bodyLimit: 16384,
      handler: monetRequirementAcceptance,
    },
    {
      method: 'POST',
      pattern: /^\/v1\/monet\/projects\/(prj_[0-9a-f]{12})\/requirements\/(req_[0-9a-f]{12})\/withdraw$/,
      auth: false,
      bodyLimit: 8192,
      handler: monetRequirementWithdraw,
    },
    {
      method: 'POST',
      pattern: /^\/v1\/monet\/projects\/(prj_[0-9a-f]{12})\/requirements\/batch$/,
      auth: false,
      bodyLimit: 65536,
      handler: monetRequirementBatch,
    },
    { method: 'GET', path: '/v1/projects', auth: true, scope: 'sessions:read', handler: list },
    { method: 'POST', path: '/v1/projects/suggest', auth: true, scope: 'sessions:write', idempotent: false, handler: suggest },
    {
      method: 'POST',
      pattern: /^\/v1\/projects\/(prj_[0-9a-f]{12})\/files$/,
      auth: true,
      scope: 'sessions:write',
      idempotent: true,
      bodyLimit: 8 * 1024 * 1024,
      handler: addFile,
      releaseOnError: releasesReservation,
    },
    {
      method: 'DELETE',
      pattern: /^\/v1\/projects\/(prj_[0-9a-f]{12})\/files\/(file_[0-9a-f]{12})$/,
      auth: true,
      scope: 'sessions:write',
      idempotent: true,
      handler: removeFile,
      releaseOnError: releasesReservation,
    },
    { method: 'POST', path: '/v1/projects', auth: true, scope: 'sessions:write', idempotent: true, bodyLimit: 128 * 1024, handler: create, releaseOnError: releasesReservation },
    { method: 'GET', pattern: /^\/v1\/projects\/(prj_[0-9a-f]{12})$/, auth: true, scope: 'sessions:read', handler: get },
    {
      method: 'GET',
      pattern: /^\/v1\/projects\/(prj_[0-9a-f]{12})\/specification$/,
      auth: true,
      scope: 'sessions:read',
      handler: specification,
    },
    {
      method: 'GET',
      pattern: /^\/v1\/projects\/(prj_[0-9a-f]{12})\/instructions\/versions$/,
      auth: true,
      scope: 'sessions:read',
      handler: versions,
    },
    { method: 'PATCH', pattern: /^\/v1\/projects\/(prj_[0-9a-f]{12})$/, auth: true, scope: 'sessions:write', idempotent: true, bodyLimit: 128 * 1024, handler: patch, releaseOnError: releasesReservation },
  ];
}

// --- projection ------------------------------------------------------------

// List view: no instruction body, so a phone listing many projects does not
// download every shared prompt. `GET /v1/projects/{id}` adds `instructions`.
// Display compatibility for the renamed app only. The owner's stored title,
// nameSource and rename protections do not change; custom names still win.
function displayed(project) {
  return project?.id === 'prj_683aa8941a91' && project.name === 'Console'
    ? { ...project, name: 'Alstroemeria' } : project;
}

function summarizeProjectDots(requirements) {
  const openSummary = summarizeDotsStatuses(requirements.filter(isOpenRequirement));
  const allSummary = summarizeDotsStatuses(requirements);
  return {
    unused: openSummary.unused,
    running: allSummary.running,
    used: allSummary.used,
    excluded_confidential: allSummary.excluded_confidential,
  };
}

function view(project, allProjects = null) {
  const requirements = projectRequirements(project);
  const completed = requirements.filter((item) => item.status === 'completed').length;
  const total = requirements.length;
  const dotsSummary = summarizeProjectDots(requirements);
  const seqProjects = allProjects ?? [project];
  const sequenceSummary = summarizeSequenceStates(requirements, seqProjects);
  const specificationSummary = summarizeProjectSpecification(project);
  return {
    progressNote: project.progressNote ?? null,
    requirementSummary: { completed, total, rate: total ? completed / total : null },
    specificationSummary,
    dotsSummary,
    ...(sequenceSummary.queued > 0 || sequenceSummary.groups.length > 0 ? { sequenceSummary } : {}),
    id: project.id,
    name: displayed(project).name,
    nameSource: project.nameSource,
    defaultProfile: project.defaultProfile ?? null,
    // Legacy metadata only (see the header). Null for every project written
    // after refs were refused.
    instructionRef: project.instructionRef ?? null,
    instructionHash: project.instructionHash ?? null,
    instructionVersion: project.instructionVersion ?? 0,
    fileCount: (project.files ?? []).length,
    version: project.version,
    etag: etagFor(project.version),
    createdAt: project.createdAt,
    updatedAt: project.updatedAt,
    archivedAt: project.archivedAt ?? null,
  };
}

function etagFor(version) {
  return `"${version}"`;
}

// --- validation ------------------------------------------------------------

function parseName(raw, { required }) {
  if (raw === undefined || raw === null) {
    if (required) throw badRequest('payload_invalid', 'name is required');
    return undefined;
  }
  if (typeof raw !== 'string') throw badRequest('payload_invalid', 'name must be a string');
  const name = raw.trim().replace(/\s+/g, ' ');
  if (name.length === 0 || name.length > NAME_MAX) {
    throw badRequest('payload_invalid', `name must be 1-${NAME_MAX} characters`);
  }
  if (/[\u0000-\u001f\u007f]/.test(name)) {
    throw badRequest('payload_invalid', 'name must not contain control characters');
  }
  return name;
}

function parseNameSource(raw) {
  if (raw === undefined || raw === null) return 'owner';
  if (!NAME_SOURCES.has(raw)) throw badRequest('payload_invalid', 'nameSource must be "owner" or "auto"');
  return raw;
}

// A ref would make the Bridge read an arbitrary file for any device allowed to
// write a project. Only `null` (clear legacy metadata) is accepted.
function rejectInstructionRef(body) {
  if (body.instructionRef === undefined || body.instructionRef === null) return;
  throw badRequest(
    'instruction_ref_unsupported',
    'instructionRef is not supported; store the instructions inline (agents read AGENTS.md / PROJECT-RULES.md themselves)',
  );
}

// The stored body. An empty or whitespace-only body clears the instructions;
// a body that closes the delimiter would let the text escape its block when a
// session is composed, so it is refused instead of silently rewritten.
function parseInstructions(raw) {
  if (raw === undefined || raw === null) return null;
  if (typeof raw !== 'string') throw badRequest('payload_invalid', 'instructions must be a string');
  if (raw.trim() === '') return null;
  if (Buffer.byteLength(raw, 'utf8') > INSTRUCTIONS_MAX_BYTES) {
    throw badRequest('payload_invalid', `instructions must be at most ${INSTRUCTIONS_MAX_BYTES} bytes`);
  }
  if (raw.includes('\u0000')) throw badRequest('payload_invalid', 'instructions must not contain NUL');
  if (new RegExp(`</${INSTRUCTION_TAG}`, 'i').test(raw)) {
    throw badRequest('payload_invalid', `instructions must not contain the </${INSTRUCTION_TAG}> delimiter`);
  }
  return raw;
}

function truncateUtf8(text, maxBytes) {
  if (maxBytes <= 0) return '';
  let out = '';
  let used = 0;
  for (const char of text) {
    const size = Buffer.byteLength(char, 'utf8');
    if (used + size > maxBytes) break;
    out += char;
    used += size;
  }
  return out;
}

// The on-disk basename, not the display name. It is NFC-normalised and cut on
// code-point boundaries so a 120-character Japanese name cannot exceed APFS's
// 255-byte component limit (`ENAMETOOLONG` -> 500). The extension is kept when
// it is small enough to be useful; `name` in the project record is unchanged.
export function storedFileName(id, name) {
  const prefix = `${id}-`;
  const budget = 255 - Buffer.byteLength(prefix, 'utf8');
  const normalized = name.normalize('NFC');
  if (Buffer.byteLength(normalized, 'utf8') <= budget) return `${prefix}${normalized}`;

  const dot = normalized.lastIndexOf('.');
  const extension = dot > 0 ? normalized.slice(dot) : '';
  const extensionBytes = Buffer.byteLength(extension, 'utf8');
  const keepExtension = extensionBytes > 0 && extensionBytes <= 32 && extensionBytes < budget;
  const base = keepExtension ? normalized.slice(0, dot) : normalized;
  const tail = keepExtension ? extension : '';
  return `${prefix}${truncateUtf8(base, budget - Buffer.byteLength(tail, 'utf8'))}${tail}`;
}

function parseFileName(raw) {
  if (typeof raw !== 'string') throw badRequest('payload_invalid', 'name is required');
  const name = raw.trim();
  if (name === '' || [...name].length > FILE_NAME_MAX || name === '.' || name === '..'
    || /[/\\\u0000-\u001f\u007f]/.test(name)) {
    throw badRequest('payload_invalid', `name must be 1-${FILE_NAME_MAX} characters without / \\ or control characters`);
  }
  return name;
}

function parseFileContent(raw) {
  if (typeof raw !== 'string' || raw === '' || !/^[A-Za-z0-9+/]+={0,2}$/.test(raw)) {
    throw badRequest('payload_invalid', 'contentBase64 must be non-empty base64');
  }
  const bytes = Buffer.from(raw, 'base64');
  if (bytes.length === 0) throw badRequest('payload_invalid', 'contentBase64 must not be empty');
  if (bytes.length > FILE_MAX_BYTES) throw badRequest('payload_too_large', `a file must be at most ${FILE_MAX_BYTES} bytes`);
  return bytes;
}

function parseMimeType(raw) {
  if (typeof raw !== 'string' || !/^[a-z0-9.+-]+\/[a-z0-9.+-]+$/i.test(raw) || raw.length > 100) {
    throw badRequest('payload_invalid', 'mimeType must look like type/subtype');
  }
  return raw.toLowerCase();
}

export function hashBody(body) {
  return `sha256:${createHash('sha256').update(body, 'utf8').digest('hex')}`;
}

function compareSessions(a, b) {
  return (b.updatedAt ?? '').localeCompare(a.updatedAt ?? '') || a.id.localeCompare(b.id);
}

function sessionPage(rows, url = '/', internalFull = false, projectId = null) {
  const active = rows.filter((row) => row.archivedAt == null);
  // `active` is every unarchived Session, not the ones working: the screen
  // shows running, awaiting the owner and waiting apart (BUS-508).
  const count = (status) => active.filter((row) => row.status === status).length;
  const sessionCounts = { active: active.length, archived: rows.length - active.length,
    running: count('running'), awaitingDecision: count('awaiting_decision'), waiting: count('waiting') };
  if (internalFull) return { sessions: rows, sessionCounts, nextSessionsCursor: null };
  const query = new URL(url, 'http://127.0.0.1').searchParams;
  const mode = query.get('sessions') ?? 'active';
  if (mode !== 'active' && mode !== 'all') throw badRequest('project_sessions_mode_invalid', 'sessions must be active or all');
  const requested = query.get('sessionsLimit') ?? '200';
  const limit = Number(requested);
  if (!/^[1-9][0-9]{0,2}$/.test(requested) || limit > 200) throw badRequest('project_sessions_limit_invalid', 'sessionsLimit must be 1–200');
  let candidates = (mode === 'active' ? active : rows).sort(compareSessions);
  const cursor = query.get('sessionsCursor');
  if (cursor !== null) {
    let from;
    try {
      if (!/^[a-zA-Z0-9_-]{1,180}$/.test(cursor)) throw new Error();
      from = JSON.parse(Buffer.from(cursor, 'base64url').toString('utf8'));
      if (from?.mode !== mode || from.projectId !== projectId || !/^ses_[0-9a-f]{16}$/.test(from.id) || typeof from.updatedAt !== 'string' || from.updatedAt.length > 32) throw new Error();
    } catch { throw badRequest('project_sessions_cursor_invalid', 'sessionsCursor must come from the same view'); }
    candidates = candidates.filter((row) => compareSessions(row, from) > 0);
  }
  const sessions = candidates.slice(0, limit);
  const last = sessions.at(-1);
  const nextSessionsCursor = candidates.length <= limit ? null : Buffer.from(JSON.stringify({ mode, projectId, id: last.id, updatedAt: last.updatedAt ?? '' })).toString('base64url');
  return { sessions, sessionCounts, nextSessionsCursor };
}

// If-Match is mandatory for updates so two devices cannot silently overwrite
// each other. `*` is accepted (resource exists), weak tags are compared by
// version value only. A mismatch returns the current side of the project so
// the app can show both versions and let the owner choose; it never merges.
function requireIfMatch(header, project, mismatch) {
  if (typeof header !== 'string' || header.trim() === '') {
    throw new BridgeError(428, 'precondition_required', 'If-Match header with the project version is required');
  }
  const tags = header.split(',').map((tag) => tag.trim()).filter(Boolean);
  if (tags.includes('*')) return project.version;
  for (const tag of tags) {
    const match = /^(?:W\/)?"?(\d+)(?:-[0-9a-f]{24})?"?$/.exec(tag);
    if (match && Number(match[1]) === project.version) return project.version;
  }
  throw mismatch(project);
}
