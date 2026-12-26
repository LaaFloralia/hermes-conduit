// Session service: the Bridge's own session identity, mapped onto the existing
// `laa-personal-agent` delegation path.
//
// Division of responsibility:
//   * the delegation path owns the agent: creation idempotency, requested vs
//     observed model/effort, pending approvals, stop confirmation.
//   * the Bridge owns the LAA session: a stable id derived from the client's
//     requestId, the parent/workspace/project links, an append-only event
//     journal with resume cursors, and the artifact view.
//
// Explicit owner and project profiles are pinned. Unpinned intake is graded
// and quota-checked before delegation; requested and observed routes stay distinct.
//
// Project instructions (BRIDGE.md §9) are applied here, once, at create time:
// the project's inline body is composed into a delimited block ahead of the
// owner's prompt, and only its version and hash are recorded on the session and
// its events. A retry of the same requestId after the instructions changed is
// therefore a conflict, not a second run under a prompt the owner never saw.
//
// The session's display name is also the Paseo agent title, so the daemon shows
// "対象｜作業" instead of "Origin / owner: laa-bridge". The title is not
// part of the request identity: renaming a session must not look like a new
// request.

import { createHash } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { homedir } from 'node:os';
import { signWorkOrigin } from './work-origin.mjs';
import { dirname, join } from 'node:path';
import { sessionImageStore } from './images.mjs';
import { readOwnerFile } from './owner-files.mjs';
import { BridgeError, badRequest, conflict, notFound } from '../errors.mjs';
import { assertOwnerApprovalUnlocked, projectRequirements, REQUIREMENT_ID } from '../routes/project-requirements.mjs';
import { encodeEventCursor, parseEventCursor } from './cursor.mjs';
import { DELEGATION_ORIGIN } from './adapter.mjs';
import { ownerText, readConversation } from './history.mjs';
import { readFirstPrompt } from './first-prompt.mjs';
import { settleLocalImages } from './local-images.mjs';
import { daemonSessionID, nonEmptyString, snapshot } from './daemon.mjs';
import { PIN_LABEL, collectPinnedSets, hasPinnedInTree, isPinnedLabel } from './pin-guard.mjs';
import { isSessionBusy } from './lifecycle.mjs';
import { pendingChanged } from './store.mjs';
import { KEEP_SENT, MAX_ATTEMPTS, MAX_QUEUED, nextQueued, outboxEntries, queuedEntries, readiness as outboxReadiness } from './outbox.mjs';
import { fastAvailable, fastValue, persistentValue, supportsPersistent } from './features.mjs';
import { attributeReplies, foldModelLog, lastModelChange, markOwnerChange } from './model-log.mjs';
import { dotsStatusOf, normalizeDotsUsage, parseDotsUsage } from '../dots-usage.mjs';
import { quickReply } from './quick-reply.mjs';
import { notifyOwner } from '../notify/index.mjs';
import { assertOwnerSurface, isOwnerSurface } from '../owner-surface.mjs';
import { createModelSwitcher, joinedHistory, actsFreely } from './model-switch.mjs';
import { geminiApiOverrideActive, mapGeminiApiProfile } from './gemini-api-override.mjs';
import { checkQuotaGate, quotaBlockedError } from './quota-gate.mjs';
import { isFixedWorkProfile } from './assignment.mjs';
import { isClaudeSubscriptionProfile, sessionOptionsReader } from './options.mjs';
import { astraParentWindow, matchesWorkParent, PUBLIC_PRESET, sameNeonTransport, validParentPreset } from './work-parents.mjs';
import { admitRoute, gradeSession, raiseGrade, planRoute, isStandingProfile, isPiGooglePrimary, isPiGoogleMandatory, isConfidentialSession, ROUTE_POLICY } from './auto-router.mjs';

// Kept exported from here for callers and tests that read a feature list
// without the service; the shapes themselves live in features.mjs.
export { fastValue } from './features.mjs';

function shouldFoldSessionModelLog({
  prevLog,
  observed,
  previousPhase,
  effectivePhase,
  daemonStatus,
  archived = false,
  updatedAt,
  nowMs,
}) {
  if (!observed || typeof observed.model !== 'string' || observed.model === '') return false;
  const lastSpan = Array.isArray(prevLog) ? prevLog.at(-1) : null;
  const sameHead = lastSpan && lastSpan.provider === (observed.provider ?? null) && lastSpan.model === observed.model;
  if (!sameHead) return true;
  if (previousPhase !== effectivePhase) return true;
  const lastToMs = Date.parse(lastSpan.to);
  const updatedMs = Date.parse(updatedAt ?? '');
  const isInactive = archived || daemonStatus === 'closed'
    || effectivePhase === 'stopped' || effectivePhase === 'closed';
  const isActivelyRunning = !isInactive
    && (daemonStatus === 'running' || effectivePhase === 'running' || effectivePhase === 'created');
  if (isActivelyRunning) {
    if (!Number.isFinite(lastToMs)) return true;
    return Math.floor(nowMs / 60_000) > Math.floor(lastToMs / 60_000);
  }
  if (Number.isFinite(updatedMs) && updatedMs > lastToMs) return true;
  return false;
}

// D5: map `waiting_capacity` (and capacity-held snapshots with no active turn) to `'waiting'`
// rather than `'working'`, so the composer stays enabled for owner-jump without interrupting.
export function sessionReadiness(status) {
  if (!status || typeof status !== 'object') return 'unknown';
  if (status.phase === 'awaiting_decision'
    || (Array.isArray(status.pending) && status.pending.length > 0)
    || (status.pending && typeof status.pending === 'object' && Number(status.pending.count) > 0)) {
    return 'decision';
  }
  if (status.activeTurn === true) return 'working';
  const state = typeof status.daemonStatus === 'string' ? status.daemonStatus.toLowerCase() : '';
  if (state === 'waiting_capacity'
    || status.phase === 'waiting_capacity'
    || (Boolean(status.waiting) && state !== 'running' && state !== 'initializing')) {
    return 'waiting';
  }
  return outboxReadiness(status);
}
export { sessionReadiness as readiness };

export const CHILD_NAME_PREFIX = '子｜';
const REQUEST_ID_PATTERN = /^[A-Za-z0-9._:-]{1,200}$/;
const PROFILE_PATTERN = /^[a-z0-9][a-z0-9._-]{0,63}$/;
const MAX_TEXT_BYTES = 16_384;
const MAX_NAME_LENGTH = 100;
const TITLE_MAX_BYTES = 200;
const MAX_ARTIFACT_BYTES = 64 * 1024;
const INSTRUCTION_TAG = 'project_instructions';
const FILES_TAG = 'project_files';
const DEFAULT_NAME_GRAPHEMES = 24;
// A session that starts in the owner's home folder instead of a repo or worktree.
export const HOME_WORKSPACE_ID = 'home';
const MODES = new Set(['bypass', 'default']);
// How long a new session is exempt from the "gone from Paseo" check: Paseo's
// directory can lag its own creation by a moment.
const DELETED_GRACE_MS = 2 * 60 * 1000;
const MAX_DELETED_CHECKS = 20;
// An unlisted agent that Paseo confirmed it still holds is not asked again
// for this long, so the same rows cannot take every sync's checks.
const PRESENT_RECHECK_MS = 10 * 60 * 1000;
const ROUTINE_LABEL = 'laa-cron';
// How often the regular sync also archives workspaces left behind by Paseo.
const TIDY_INTERVAL_MS = 5 * 60 * 1000;
export const SYNC_FRESH_MS = 2000;
export const SYNC_STALE_MAX_MS = 30_000;
export const SYNC_WAIT_BUDGET_MS = 1500;

const sha =(value) => createHash('sha256').update(value, 'utf8').digest('hex');
const count = (text) => [...text].length;

function defaultSessionLog() {
  if (process.env.LAA_BRIDGE_QUIET === '1' || process.env.NODE_TEST_CONTEXT !== undefined) return null;
  return (entry) => {
    try {
      process.stderr.write(`${JSON.stringify({ ts: new Date().toISOString(), ...entry })}\n`);
    } catch {
      // Telemetry logging must never break session operations.
    }
  };
}

export function createSessionService({
  sessionStore,
  adapter,
  daemon = null,
  notify = notifyOwner,
  decisions = null,
  // Told of every phase change a sync sees, whatever started the session (Monet's inbox).
  onTransition = null,
  history = readConversation,
  firstPrompt = readFirstPrompt,
  images = sessionImageStore(join(dirname(sessionStore.file), "session-images")),
  readOwner = readOwnerFile,
  choices = sessionOptionsReader(),
  modelSwitchOptions = {},
  findWorkspace,
  findProject = () => null,
  defaultProject = null,
  activeProjectIds = () => new Set(),
  moveProject = null,
  resolveProjectInstructions = () => null,
  resolveProjectFiles = () => [],
  homeCwd = homedir(),
  quotaGate = checkQuotaGate,
  flowGrader,
  now = () => Date.now(),
  retentionMs = 24 * 60 * 60 * 1000,
  pollMs = 2500,
  observationTtlMs = 1500,
  syncFreshMs = SYNC_FRESH_MS,
  syncStaleMaxMs = syncFreshMs > 0 ? SYNC_STALE_MAX_MS : 0,
  syncWaitBudgetMs = syncFreshMs > 0 ? SYNC_WAIT_BUDGET_MS : Infinity,
  // How often a held follow-up is offered to its session again. Each tick costs
  // nothing while nothing is queued (see flushQueues), so this stays short
  // enough that the owner sees their message go out right after the turn ends.
  outboxPollMs = 3000,
  sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms)),
  // Time kept back from a long-poll's wait for the last look at the delegation
  // path, so the reply lands inside the client's wait instead of after it.
  observeReserveMs = 120,
  log = defaultSessionLog(),
}) {
  function emitLog(entry) {
    if (typeof log !== 'function') return;
    try {
      log(entry);
    } catch {
      // Telemetry logging must never break session operations.
    }
  }
  // An observation cache keeps a detail read and an events long-poll from
  // spawning the delegation CLI twice in the same second. `observeInFlight`
  // coalesces concurrent observations for the same session onto one IPC call.
  const observations = new Map();
  const observeInFlight = new Map();
  // Coalesce concurrent `createSession` calls sharing the same deterministic
  // session id (`requestId`) across async adapter launches, and prevent
  // automated non-flow duplicate launches against an already-active requirement.
  const creatingSessions = new Map();
  const creatingByRequirement = new Map();
  const startedAt = now();
  try { sessionStore.reconcileDaemonTombstones?.(); } catch { /* Best-effort legacy tombstone reconcile. */ }
  const switcher = createModelSwitcher({ store: sessionStore, daemon, history, choices, now, sleep, ...modelSwitchOptions });
  // Effort Max is forbidden for every model (owner decision 2026-12-24);
  // only a Dots provider without maxForbidden could ever still use it.
  function maxEffortForbidden(provider) {
    let table = null;
    try {
      table = typeof choices.registry === 'function' ? choices.registry() : null;
    } catch {
      table = null;
    }
    return table?.dispatch?.effortRules?.maxForbidden === true || provider !== 'dots';
  }
  function assertMaxEffortAllowed(effort, provider) {
    if (typeof effort === 'string' && effort.trim().toLowerCase() === 'max' && maxEffortForbidden(provider)) {
      throw badRequest('effort_max_forbidden', 'Effort Max is forbidden; choose low, medium, high or xhigh');
    }
    return effort;
  }

  function sessionIdFor(requestId) {
    return `ses_${sha(`laa-bridge|${requestId}`).slice(0, 16)}`;
  }

  // Deterministic on purpose: a retry after an unknown outcome reaches the
  // delegation path with the same request id and gets the same agent back
  // instead of starting a second one.
  function delegateIdFor(requestId) {
    return `laa-bridge-${sha(requestId).slice(0, 40)}`;
  }

  function requireSession(id) {
    const record = sessionStore.get(id);
    if (!record) throw notFound('session not found');
    return record;
  }

  // The project's inline body, resolved once per create. A store error stops the
  // session instead of running it without the shared instructions.
  function resolveInstructions(project) {
    let resolved;
    try {
      resolved = resolveProjectInstructions(project);
    } catch (err) {
      if (err instanceof BridgeError && err.status >= 500) throw err;
      const code = err instanceof BridgeError ? err.code : 'instruction_unavailable';
      throw new BridgeError(409, code, 'the project instructions cannot be read; fix the project or skip them for this session');
    }
    if (!resolved) return null;
    if (new RegExp(`</${INSTRUCTION_TAG}`, 'i').test(resolved.body)) {
      throw new BridgeError(409, 'instruction_invalid', `the project instructions contain the </${INSTRUCTION_TAG}> delimiter`);
    }
    return resolved;
  }

  // `owner`: the request came from a paired device (a route), not from automation such as task
  // dispatch; only then does the first instruction carry the owner's mark (work-origin.mjs).
  async function createSession({ deviceId, body = {}, resumedFrom = null, owner = false, ownerName = owner, flow = false, launchRole = null }) {
    const requestId = parseRequestId(body.requestId);
    const prompt = asText(body.prompt, 'prompt', { verbatim: true });
    const pictures = parseImages(body.images);
    if (pictures?.length && (!owner || flow || resumedFrom || body.parentId != null)) {
      throw badRequest('payload_invalid', 'initial images require an owner-created Session');
    }
    const parentId = body.parentId == null ? null : parseSessionId(body.parentId);
    const parent = parentId ? sessionStore.get(parentId) : null;
    if (parentId && !parent) throw notFound('parent session not found');
    const workspaceId = body.workspaceId == null ? (parent?.workspaceId ?? HOME_WORKSPACE_ID)
      : body.workspaceId === HOME_WORKSPACE_ID ? HOME_WORKSPACE_ID : parseWorkspaceId(body.workspaceId);
    const mode = parseMode(body.mode);
    const fast = parseFast(body.fast);
    const persistent = body.persistent === undefined ? false : parseBoolean(body.persistent, 'persistent');
    if (persistent && (fast || body.effort !== undefined || body.profile == null)) {
      throw badRequest('persistent_unsupported', 'Persistent requires an explicit Astra profile, Fast off and no effort override');
    }
    if (body.effort !== undefined) assertMaxEffortAllowed(body.effort, null);
    const projectId = body.projectId === undefined || body.projectId === null
      ? null
      : asText(body.projectId, 'projectId', { max: 100 });
    const requirementId = body.requirementId === undefined || body.requirementId === null
      ? null
      : asText(body.requirementId, 'requirementId', { max: 40 });
    if (requirementId !== null) {
      if (!REQUIREMENT_ID.test(requirementId)) throw badRequest('payload_invalid', 'invalid requirementId');
      if (!projectId) throw badRequest('payload_invalid', 'requirementId requires projectId');
    }
    const applyProjectInstructions = parseApplyProjectInstructions(body);
    const id = sessionIdFor(requestId);

    // Resolve the project and its instructions before the request digest: a
    // retry of the same requestId after the owner edited the instructions must
    // be refused as a different request, not silently re-run under new text.
    if (parent && parent.workspaceId !== workspaceId) throw conflict('parent_workspace_mismatch', 'a child session belongs to its parent’s workspace');
    if (parent && projectId && parent.projectId !== projectId) throw conflict('parent_project_mismatch', 'a child session belongs to its parent’s project');
    const effectiveProjectId = projectId ?? parent?.projectId ?? null;
    const project = effectiveProjectId ? findProject(effectiveProjectId) : null;
    if (effectiveProjectId && !project) throw notFound('project not found');
    const requirement = requirementId ? projectRequirements(project).find((row) => row.id === requirementId) : null;
    if (requirementId && !requirement) throw notFound('requirement not found');
    const projectPin = body.profile == null ? project?.defaultProfile : null;
    let catalog;
    const launchChoices = () => catalog ??= choices();
    const existing = sessionStore.get(id);
    if (!existing && requirement) assertOwnerApprovalUnlocked(requirement);
    const instructions = project && applyProjectInstructions ? resolveInstructions(project) : null;
    const files = project ? (resolveProjectFiles(project) ?? []) : [];
    const automatic = !existing && body.profile == null && !projectPin;
    const isOwnerManualPick = Boolean(owner && !automatic && !flow && parent === null && body.profile != null);
    const pinned = Boolean(projectPin || (owner && body.profile != null) || resumedFrom);
    let profile = automatic ? null : parseProfile(body.profile ?? existing?.launchProfile ?? existing?.quotaSubstitution?.requestedProfile ?? existing?.profile ?? projectPin);
    const workParent = !parent && launchRole !== 'advisor';
    if (!workParent && !existing && !pinned && !automatic && geminiApiOverrideActive()) profile = mapGeminiApiProfile(profile, { includeAgy3p: true });
    const identityProfile = automatic || (body.profile == null && existing?.autoRoute) ? null : profile;

    // The request identity is bound to its content: the same requestId with a
    // different profile, workspace, parent, prompt or instruction version is a
    // conflict, not a silent reconcile. `legacyRequestDigest` is the same value
    // without the two instruction fields, which is what records created before
    // instructions were applied carry; an identical retry of one of those must
    // still reconcile instead of turning into a 409.
    const requestBody = {
      profile: identityProfile,
      ...(pictures?.length ? { imageDigest: sha(JSON.stringify(pictures)) } : {}),
      ...(persistent ? { persistent } : {}),
      workspaceId,
      parentId,
      projectId,
      prompt,
      purpose: body.purpose ?? null,
      completion: body.completion ?? null,
      scope: body.scope ?? null,
      returnTo: body.returnTo ?? null,
    };
    const requestDigest = sha(JSON.stringify({
      ...requestBody,
      instructionVersion: instructions?.version ?? null,
      instructionHash: instructions?.hash ?? null,
      mode,
      fast,
      files: files.map((file) => file.sha256).sort(),
    }));
    const legacyRequestDigest = sha(JSON.stringify(requestBody));

    if (existing) {
      assertSameRequest(existing, { profile, workspaceId, parentId, projectId, requestDigest, legacyRequestDigest });
      return { session: existing, created: false };
    }
    const inFlight = creatingSessions.get(id);
    if (inFlight) {
      assertSameRequest(inFlight.fingerprint, { profile, workspaceId, parentId, projectId, requestDigest, legacyRequestDigest });
      const settled = await inFlight.promise;
      return { session: sessionStore.get(id) ?? settled.session, created: false };
    }
    if (!owner && !flow && requirement) {
      const inFlightReqSid = creatingByRequirement.get(requirement.id);
      if (inFlightReqSid && inFlightReqSid !== id) {
        throw conflict('requirement_session_active', `requirement ${requirement.id} already has a session launch in progress`, {
          details: { requirementId: requirement.id, sessionId: inFlightReqSid },
        });
      }
      for (const sid of Array.isArray(requirement.sessionIds) ? requirement.sessionIds : []) {
        const activeRow = sessionStore.get(sid);
        if (!activeRow || activeRow.archivedAt || activeRow.daemonArchivedAt || activeRow.daemonDeletedAt) continue;
        if (['created', 'running', 'starting', 'waiting_capacity', 'awaiting_decision'].includes(activeRow.phase)
          && activeRow.daemonStatus !== 'idle' && activeRow.daemonStatus !== 'closed') {
          throw conflict('requirement_session_active', `requirement ${requirement.id} already has active session ${activeRow.id}`, {
            details: { requirementId: requirement.id, sessionId: activeRow.id, phase: activeRow.phase },
          });
        }
      }
    }
    if (project?.archivedAt) throw conflict('project_archived', 'choose an active project');

    const fingerprint = {
      launchProfile: profile,
      profile,
      workspaceId,
      parentId,
      launchProjectId: projectId,
      projectId,
      requestDigest,
    };
    const trackRequirement = !owner && !flow && requirement ? requirement.id : null;
    if (trackRequirement) creatingByRequirement.set(trackRequirement, id);
    const createPromise = (async () => {
    const workspace = workspaceId === HOME_WORKSPACE_ID ? { path: homeCwd } : await findWorkspace(workspaceId);
    if (!workspace) throw notFound('workspace not found under an allowlisted root');
    const parentProvider = parent?.modelCheck?.actual?.provider ?? parent?.observed?.provider ?? parent?.requested?.provider;
    const parentAgentId = parent?.delegate?.sessionId;
    const floor = automatic || parent ? gradeSession({ ...body, prompt, requirement, files }) : null;
    const role = launchRole === 'advisor' ? 'advisor' : parent ? (floor.domain === 'implementation' ? 'coding-child' : 'child') : 'parent';
    const confidential = isConfidentialSession({ body, prompt, purpose: body.purpose, scope: body.scope, requirement, project, workspace });
    const check = (profile, { preview = false } = {}) => typeof quotaGate === 'function' ? quotaGate({ profile, role, isChild: parent !== null,
      ...(confidential ? { confidential: true } : {}),
      ...(isOwnerManualPick ? { manual: true } : {}),
      ...(preview ? { preview: true } : {}),
      ...(parent ? { parentProvider, parentAgentId } : {}) }) : { decision: 'block', reason: 'gate_unavailable' };
    const options = launchChoices();
    const claudeMax = typeof choices.claudeMax === 'function' ? choices.claudeMax() : undefined;
    const registry = typeof choices.registry === 'function' ? choices.registry() : undefined;
    const nowMs = now();
    const astraWindow = astraParentWindow(registry, nowMs);
    const lookup = (id) => options.profiles.find((item) => item.id === id) ?? options.switchProfiles?.find((item) => item.id === id);
    const piGooglePrimary = isPiGooglePrimary(registry);
    const piGoogleMandatory = isPiGoogleMandatory(registry);
    const standingProviders = [
      ...(claudeMax === false ? [] : ['claude']),
      'antigravity', 'pi',
      ...(piGooglePrimary ? ['pi-google'] : []),
    ];
    const standingOffered = (id) => {
      const item = isStandingProfile(id, { claudeMax, registry, now: nowMs }) ? lookup(id) : null;
      return item?.available !== false && standingProviders.includes(item?.provider) ? item : null;
    };
    let autoRoute = null;
    let admission = null;
    if (automatic) {
      const grade = await raiseGrade(floor, { decider: flowGrader });
      const plan = planRoute(grade, { isChild: parent !== null, parentProvider, role, claudeMax, registry, now: nowMs });
      // A quota substitution may not widen a parent route, even with a stale gate.
      admission = await admitRoute(plan, { check, offered: standingOffered, quotaError: quotaBlockedError, workParent });
      profile = plan.profile;
      autoRoute = { ...grade, policy: ROUTE_POLICY, worker: plan.worker, advisor: plan.advisor, ...(plan.preset ? { preset: plan.preset } : {}) };
    }
    if (!workParent && !automatic && typeof profile === 'string' && !lookup(profile)) {
      const mapped = registry?.dispatch?.legacyPresetAliases?.[profile];
      if (typeof mapped === 'string' && (options.profiles.some((p) => p.id === mapped) || options.switchProfiles?.some((p) => p.id === mapped))) {
        profile = mapped;
      }
    }
    const launchProfileId = profile;
    const matchesProfile = (item) => item.id === profile;
    let offered;
    if (automatic) {
      offered = admission.offered;
    } else if (projectPin === profile || projectPin === body.profile) {
      offered = (options.switchProfiles ?? options.profiles).find(matchesProfile) ?? choices.retainedProfile?.(profile, { savedPin: true });
      if (!offered) throw conflict('project_default_unavailable', 'the project model is no longer offered; choose another model');
    } else {
      offered = options.profiles.find(matchesProfile) ?? options.switchProfiles?.find(matchesProfile);
      if (!offered && ((resumedFrom && requireSession(resumedFrom).profile === profile) || flow)) {
        offered = choices.retainedProfile?.(profile, { sameProfileResume: true });
      }
    }
    if (!offered) throw badRequest('model_choice_invalid', 'choose a listed Session profile');
    // Owner 2026-12-20 / 2026-12-24: resolve Orchestrator+Swarm preset (manual pick or automatic tier preset)
    // to its real underlying parent profile while preserving launchProfileId & preset contract.
    let presetSpec = null;
    if (offered.preset === true && typeof offered.presetParentProfile === 'string') {
      const targetPresetId = offered.presetId ?? offered.id;
      presetSpec = (Array.isArray(registry?.orchestratorPresets) ? registry.orchestratorPresets : [])
        .find((item) => item?.id === targetPresetId) ?? null;
      const realOffered = lookup(offered.presetParentProfile);
      if (!presetSpec || !realOffered) throw badRequest('model_choice_invalid', 'preset parent profile is unavailable');
      offered = realOffered;
      profile = realOffered.id;
    } else if (automatic && autoRoute?.preset) {
      presetSpec = (Array.isArray(registry?.orchestratorPresets) ? registry.orchestratorPresets : [])
        .find((item) => item?.id === autoRoute.preset) ?? null;
    }
    // Reject forbidden effort on the resolved seat before reporting eligibility.
    assertMaxEffortAllowed(offered.effort, offered.provider);
    const claudeSeat = ['claude', 'claude-api', 'pi-claude-api'].includes(offered.provider)
      || ['claude', 'claude-api', 'pi-claude-api'].includes(offered.harness)
      || isClaudeSubscriptionProfile(offered.id, registry)
      || /^(?:agy-)?(?:opus|sonnet|mythos)-/i.test(offered.id ?? '')
      || /claude-(?:opus|sonnet|mythos)/i.test(offered.model ?? '');
    if (astraWindow?.claudePreserved === true && !isOwnerManualPick
      && (workParent || parentId !== null) && claudeSeat) {
      throw conflict('claude_preserved_window', 'Claude Work and child sessions are preserved during the Astra parent window; use Astra or an explicit manual selection');
    }
    if (workParent) {
      const manualPublic = isOwnerManualPick && !resumedFrom && !confidential && body.profile === PUBLIC_PRESET;
      const seat = automatic ? lookup(profile) : offered;
      if (!matchesWorkParent(launchProfileId, seat, { registry, now: nowMs })
        || (seat.id === 'carbon-high' && !isOwnerManualPick)
        || (presetSpec && (!validParentPreset(presetSpec) || presetSpec.parentProfile !== seat.id))
        || (launchProfileId === PUBLIC_PRESET && (!manualPublic || presetSpec?.id !== PUBLIC_PRESET))) {
        if (projectPin) throw conflict('project_default_unavailable', 'choose an eligible Work parent for this project');
        throw badRequest('model_choice_invalid', 'choose an eligible Work parent profile');
      }
    }
    if (persistent && !supportsPersistent(offered.provider, offered.model)) {
      throw badRequest('persistent_unsupported', 'Persistent requires Pi GPT-6.3 Astra');
    }
    if (offered.available === false) {
      throw badRequest('model_choice_invalid', offered.usageNote ?? offered.unavailableReason ?? 'this provider cannot take a session now');
    }
    // Dots is retired from Hortensia (owner, 2026-12-14); ChatGPT.app uses the dots-bridge directly.
    if (offered.provider === 'dots') throw badRequest('model_choice_invalid', 'Dots is not offered in Hortensia');
    const isDsh = offered.provider === 'dsh';
    const isRefuseless = offered.provider === 'dsh-refuseless' || offered.provider === 'pi-refuseless';
    const isColabLlm = offered.provider === 'pi-colab-llm';
    const isManualGoSessionModel = offered.provider === 'pi-opencode-go'
      && ['deepseek-v4.1-flash-fast', 'muse-ember-1.1'].includes(offered.model);
    const isManualDeepInfraSessionModel = offered.provider === 'pi-deepinfra'
      && offered.model === 'deepseek-ai/DeepSeek-V4.1-Flash-1214';
    const isManualFireworksSessionModel = offered.provider === 'pi-fireworks'
      && ['accounts/fireworks/routers/deepseek-v4p1-flash-1214-ultrafast', 'accounts/fireworks/models/deepseek-v4p1-flash-1214'].includes(offered.model);
    const isManualOpenGatewaySessionModel = offered.provider === 'pi-opengateway'
      && ['deepseek/deepseek-v4.1-flash-santa', 'deepseek/deepseek-v4.1-flash-eco'].includes(offered.model);
    if (['pi-local', 'local', 'ollama-local', 'ollama', 'lmstudio'].includes(offered.provider)) {
      throw badRequest('model_choice_invalid', 'Mac mini local LLM routes are retired');
    }
    if (offered.provider === 'dsh-refuseless') {
      throw badRequest('model_choice_invalid', 'Refuseless on DSH is retired; use pi-refuseless (DS1214 Abliterated)');
    }
    if (isRefuseless && (flow || parentId !== null || !owner || confidential)) {
      throw badRequest('model_choice_invalid', 'uncensored routes (refuseless) are blocked for child, flow, non-owner, and confidential sessions');
    }
    if (isDsh && (flow || parentId === null)) {
      throw badRequest('model_choice_invalid', 'DSH is only allowed for non-flow subagent child sessions');
    }
    if (isColabLlm && (flow || parentId !== null || !owner)) {
      throw badRequest('model_choice_invalid', 'Colab Open-LLM (pi-colab-llm, public-data-only) is blocked for child, flow, and non-owner sessions');
    }
    if (isManualGoSessionModel && (flow || parentId !== null || !owner || confidential)) {
      throw badRequest('model_choice_invalid', 'DS1214 Fast and Ember 1.1 on pi-opencode-go require an explicit non-confidential owner Session');
    }
    const isDeepInfraAdvisor = launchRole === 'advisor' && offered.effort === 'high';
    if ((isManualOpenGatewaySessionModel || isManualDeepInfraSessionModel || isManualFireworksSessionModel) && (
      parentId !== null
        ? (flow || confidential)
        : (!isOwnerManualPick && !isDeepInfraAdvisor)
    )) {
      throw badRequest('model_choice_invalid', 'OpenGateway/ZDR DS1214 requires an explicit owner manual pick, a High advisor, or an attached public worker');
    }

    const isManualDevinCloud = offered.provider === 'devin-cloud';
    if (isManualDevinCloud && (flow || parentId !== null || !owner || confidential || !isOwnerManualPick)) {
      throw badRequest('model_choice_invalid', 'Devin Cloud (devin-cloud) requires an explicit non-confidential owner manual Session');
    }
    if (offered.model === 'claude-opus-5-6' && offered.effort === 'max' && !isOwnerManualPick) {
      throw badRequest('model_choice_invalid', 'Opus Max requires an explicit manual owner selection');
    }
    let effectiveProfile = automatic ? offered.id : profile;
    let quotaSubstitution = admission?.substitution ?? null;
    // Difficulty seat-gate for agent-initiated, non-flow, unpinned launches (parents AND children) that ask for
    // top-tier seats (neon-xhigh / opus-max): downgrade S/M (and ordinary non-Hard design L) unless the owner's own
    // requirement text explicitly asked for XHigh/Max (never trust agent-authored body.name / prompt).
    const maxWork = claudeMax && registry?.dispatch?.claudeWork?.enabled && registry.dispatch.claudeWork.surge;
    if (!automatic && !owner && !flow && !pinned && (!workParent || !presetSpec)
      && (effectiveProfile === 'neon-xhigh' || (effectiveProfile === 'opus-max' && !maxWork))) {
      const ownerAuthoredText = requirement?.source === 'owner'
        ? `${requirement?.title ?? ''}\n${requirement?.details ?? ''}`
        : '';
      const explicitTop = /x\s?high|エックスハイ|\bopus[- ]?max\b/iu.test(ownerAuthoredText);
      if (!explicitTop) {
        const g = gradeSession({ ...body, prompt, requirement, files });
        const tierIdx = ['S', 'M', 'L', 'Hard', 'Critical'].indexOf(g.tier);
        const capBelowTop = tierIdx >= 0 && (tierIdx < 2 || (tierIdx === 2 && g.domain === 'design'));
        if (capBelowTop) {
          const claudeChild = parent !== null && parentProvider === 'claude';
          const downgradedId = claudeChild
            ? null
            : !workParent && tierIdx === 0
              ? (standingOffered('helium-high') ? 'helium-high' : standingOffered('hydrogen-high') ? 'hydrogen-high' : 'neon-high')
              : 'neon-high';
          const downgradedOffered = downgradedId ? (standingOffered(downgradedId) ?? lookup(downgradedId)) : null;
          if (downgradedOffered && downgradedOffered.id !== effectiveProfile) {
            quotaSubstitution = {
              requestedProfile: effectiveProfile,
              resolvedProfile: downgradedOffered.id,
              reason: 'xhigh_downgraded_by_difficulty',
              detail: `difficulty tier ${g.tier} (${g.domain}) capped below ${effectiveProfile}`,
              resetsAt: null,
            };
            effectiveProfile = downgradedOffered.id;
            offered = downgradedOffered;
            profile = effectiveProfile;
          }
        }
      }
    }
    if (!automatic && !isColabLlm && !isRefuseless) {
      // Bridge pre-flight on pi-opencode-go must use preview=true so it does not consume the 3s
      // pacing timestamp before laa-work commits authoritative admission on the same create call.
      const verdict = await check(profile, { preview: offered.provider === 'pi-opencode-go' });
      if (verdict?.decision !== 'allow') {
        const piGoogleToAgy = verdict?.decision === 'substitute'
          && /^pi-(?:neon|helium|hydrogen)-/u.test(profile)
          && /^(?:neon|helium|hydrogen)-/u.test(verdict.profile ?? '');
        const piRouteSub = verdict?.decision === 'substitute'
          && ['google_route_pi_primary', 'pi_google_concurrency_cap', 'pi_google_exhausted', 'confidential_route_antigravity'].includes(verdict.reason)
          && (piGoogleMandatory || !pinned || piGoogleToAgy);
        const candidate = !isManualDeepInfraSessionModel && verdict?.decision === 'substitute'
          && !isFixedWorkProfile(profile) && (piRouteSub || piGoogleToAgy || (!pinned && !parent))
          && verdict.profile !== profile
          ? standingOffered(verdict.profile) : null;
        const subOffered = !workParent || sameNeonTransport(profile, candidate, verdict?.reason) ? candidate : null;
        // Never cross a subscription boundary through a generic preflight substitution.
        if (!subOffered || (subOffered.provider === 'claude' && offered.provider !== 'claude')) {
          throw quotaBlockedError(verdict ?? { reason: 'invalid_verdict' });
        }
        effectiveProfile = subOffered.id;
        offered = subOffered;
        quotaSubstitution = quotaSubstitution
          ? { ...quotaSubstitution, resolvedProfile: effectiveProfile, provider: verdict.resolved?.provider ?? subOffered.provider ?? null,
              model: verdict.resolved?.model ?? subOffered.model ?? null, effort: verdict.resolved?.effort ?? subOffered.effort ?? null,
              detail: verdict.detail ?? quotaSubstitution.detail, resetsAt: verdict.resetsAt ?? null }
          : (verdict.substitution ?? { requestedProfile: profile, resolvedProfile: effectiveProfile,
              reason: verdict.reason ?? null, detail: verdict.detail ?? null, resetsAt: verdict.resetsAt ?? null });
      }
    }
    if (workParent && !matchesWorkParent(presetSpec?.id ?? effectiveProfile, offered, { registry, now: nowMs })
      && !sameNeonTransport(profile, offered, quotaSubstitution?.reason)) {
      throw badRequest('model_choice_invalid', 'invalid resolved Work parent');
    }
    if (pictures?.length && (offered.provider === 'pi-colab-llm' || offered.provider === 'pi-refuseless')) {
      throw badRequest('model_choice_invalid', 'this provider accepts text only');
    }
    if (persistent && (effectiveProfile !== profile || !supportsPersistent(offered.provider, offered.model))) {
      throw conflict('persistent_unsupported', 'Persistent cannot substitute another route');
    }
    if (parent && adapter.supportsParent === false) {
      throw conflict('child_transport_unavailable', 'use the parent’s native Work subagent entry');
    }
    const membership = projectId ?? parent?.projectId ?? defaultProject?.()?.id ?? null;

    let name = body.name === undefined || body.name === null ? null : asText(body.name, 'name', { max: MAX_NAME_LENGTH });
    if (name !== null && !ownerName) assertOwnerSurface(name, 'name');
    const nameSource = name === null ? 'default' : ownerName ? 'owner' : 'agent';
    if (name === null) {
      const inferred = defaultName(prompt);
      name = (owner || isOwnerSurface(inferred) ? inferred : null) ?? `セッション ${id.slice(4, 10)}`;
    }
    if (parentId && !name.startsWith(CHILD_NAME_PREFIX)) name = `${CHILD_NAME_PREFIX}${name}`;

    // The delegation wrapper requires the task fields; a plain chat session
    // gets neutral defaults, an explicit body can describe the job properly.
    const plainPrompt = [body.purpose, body.completion, body.scope, body.returnTo].every((field) => field === undefined || field === null);
    const presetBlock = presetSpec?.prompt
      ? `<orchestrator_preset id="${presetSpec.id}">\n${presetSpec.prompt}\n</orchestrator_preset>`
      : null;
    const baseComposedPrompt = (instructions || files.length > 0)
      ? composePrompt(project.id, instructions, files, prompt)
      : (presetBlock ? `<user_request>\n${prompt}\n</user_request>` : prompt);
    const task = {
      purpose: asText(body.purpose ?? 'LAA Bridge session', 'purpose', { max: 2000 }),
      completion: asText(body.completion ?? 'Answer the request and leave the result for the Bridge to collect.', 'completion', { max: 2000 }),
      scope: asText(body.scope ?? 'Only the assigned workspace and task; do not touch other conversations.', 'scope', { max: 2000 }),
      returnTo: asText(body.returnTo ?? 'The requesting Bridge device', 'returnTo', { max: 2000 }),
      prompt: presetBlock ? `${presetBlock}\n\n${baseComposedPrompt}` : baseComposedPrompt,
    };

    // The Paseo agent title: the project is what the owner recognises in the
    // daemon, and the session name already carries the child prefix. It is not
    // part of the request identity (see the header comment). The wrapper takes
    // at most 200 UTF-8 bytes and refuses an empty title, so the composed value
    // is normalised and bounded here instead of failing as a 503 downstream.
    const title = sessionTitle(name);
    const delegateRequestId = delegateIdFor(requestId);
    const created = await adapter.create({
      requestId: delegateRequestId,
      profile: effectiveProfile,
      cwd: workspace.path,
      task,
      title,
      ...(parent ? { parentAgentId, parentProvider, role } : (role === 'advisor' ? { role } : {})),
      ...(confidential ? { confidential: true } : {}),
      ...(presetSpec ? { preset: presetSpec.id } : {}),
      ...(offered.provider === 'dsh' ? { env: { LAA_DSH_TOOLS_PROFILE: 'worker' } } : {}),
      ...(owner ? { ownerSignature: ownerSignatureFor(offered, task.prompt, prompt) } : {}),
      ...(pictures?.length ? { images: pictures } : {}),
      ...(mode === 'bypass' ? { mode } : {}),
      ...(fast ? { fast } : {}),
      ...(persistent ? { persistent } : {}),
      ...(plainPrompt ? { plainPrompt } : {}),
    });
    if (typeof created?.sessionId !== 'string' || created.sessionId === '') {
      throw new BridgeError(503, 'delegation_inconsistent', 'the delegation path returned no session id');
    }

    const requested = normalizeRequested(created.requested, { profile: effectiveProfile });
    const record = {
      id,
      requestId,
      requestDigest,
      parentId,
      projectId: membership,
      launchProjectId: projectId,
      workspaceId,
      cwd: workspace.path,
      name,
      nameSource,
      sentTitle: title,
      initialInstruction: { text: body.prompt, createdAt: new Date(now()).toISOString(), source: "Bridge" },
      profile: effectiveProfile,
      launchProfile: launchProfileId,
      ...(presetSpec ? { preset: presetSpec.id } : {}),
      ...(autoRoute ? { autoRoute } : {}),
      ...(quotaSubstitution ? { quotaSubstitution } : {}),
      mode,
      fast,
      persistent,
      favorite: false,
      archivedAt: null,
      instructionVersion: instructions?.version ?? null,
      instructionHash: instructions?.hash ?? null,
      instructionsApplied: instructions !== null,
      requested,
      observed: null,
      modelCheck: null,
      phase: 'created',
      daemonStatus: null,
      version: 1,
      delegate: {
        origin: adapter.origin ?? DELEGATION_ORIGIN,
        requestId: delegateRequestId,
        sessionId: created.sessionId,
      },
      resumedFrom,
      resumedTo: null,
      pending: null,
      result: null,
      stopRequestedAt: null,
      createdAt: new Date(now()).toISOString(),
      updatedAt: new Date(now()).toISOString(),
      observedAt: null,
      createdBy: deviceId ?? null,
      manualSession: Boolean(owner && !parentId && !flow && !resumedFrom && !/^orch-/.test(requestId)),
    };

    // Work gives the first turn this stable client message id. Never send a separate follow-up.
    if (pictures?.length) images.stage(id, `initial-${created.sessionId}`, pictures);
    const stored = sessionStore.create({
      record,
      events: [{
        type: 'session.created',
        payload: {
          name,
          profile: effectiveProfile,
          requested,
          ...(quotaSubstitution ? { quotaSubstitution } : {}),
          workspaceId,
          parentId,
          resumedFrom,
          delegateSessionId: created.sessionId,
          // Only the identity of the applied instructions: the body stays in
          // the project record and never enters the event journal.
          instructionVersion: instructions?.version ?? null,
          instructionHash: instructions?.hash ?? null,
        },
      }],
    });

    // Best effort: record the real provider/model/effort as soon as the agent
    // reports them. A failed observation must not fail the create.
    invalidateSync();
    await observe(stored.record.id).catch(() => null);
    return { session: sessionStore.get(stored.record.id) ?? stored.record, created: stored.created };
    })();
    creatingSessions.set(id, { fingerprint, promise: createPromise });
    try {
      return await createPromise;
    } finally {
      creatingSessions.delete(id);
      if (trackRequirement && creatingByRequirement.get(trackRequirement) === id) {
        creatingByRequirement.delete(trackRequirement);
      }
    }
  }

  // A missing directory row is not proof: Paseo's directory leaves out many
  // old archived agents it still holds (2026-11-09: 191 of 193 unlisted rows).
  // Only rows still shown are checked, since an archived row holds no number
  // and is already hidden; each is re-read, and only Paseo's own 404 marks it
  // gone. A daemon error is "unknown" and changes nothing. A session that just
  // started is exempt because the directory can lag it.
  const presentCheckedAt = new Map();
  async function markDeletedAgents(agents) {
    const listed = new Set(agents.map((agent) => agent.id));
    const cutoff = now() - DELETED_GRACE_MS;
    const candidates = sessionStore.all().filter((record) => {
      const agentId = record.delegate?.sessionId;
      if (typeof agentId !== 'string' || record.daemonDeletedAt) return false;
      if (record.archivedAt || record.daemonArchivedAt || listed.has(agentId)) return false;
      if (now() - (presentCheckedAt.get(agentId) ?? -Infinity) < PRESENT_RECHECK_MS) return false;
      const created = Date.parse(record.createdAt ?? '');
      return Number.isFinite(created) && created <= cutoff;
    }).slice(0, MAX_DELETED_CHECKS);
    for (const record of candidates) {
      let exists;
      try {
        exists = await daemon.exists(record.delegate.sessionId);
      } catch {
        continue;
      }
      if (exists) {
        presentCheckedAt.set(record.delegate.sessionId, now());
        continue;
      }
      const deletedAt = new Date(now()).toISOString();
      sessionStore.update(record.id, (current) => {
        if (current.daemonDeletedAt) return [];
        current.daemonDeletedAt = deletedAt;
        if (current.favorite !== true) {
          if (['starting', 'queued', 'running', 'awaiting_review', 'awaiting_decision'].includes(current.phase)) {
            current.phase = 'closed';
          }
          if (!current.archivedAt) {
            current.archivedAt = deletedAt;
            if (!current.archiveSource) current.archiveSource = 'daemon_reconciled';
          }
        }
        return [];
      });
    }
  }

  // Paseo keeps a workspace after its last conversation is archived, so the
  // two counts drift apart. Tidying is a background chore: it runs once per
  // five minutes from the regular sync, and its failure never stops the sync.
  let lastTidyAt = -Infinity;
  async function tidyWorkspaces() {
    if (typeof daemon?.tidyWorkspaces !== 'function') return;
    if (now() - lastTidyAt < TIDY_INTERVAL_MS) return;
    // Marked before the call so a daemon that keeps failing is not retried on
    // every five-second sync.
    lastTidyAt = now();
    const { pinnedWorkspaceIds, pinnedAgentIds } = collectPinnedSets(sessionStore.all());
    await daemon.tidyWorkspaces({ now: now(), protectedWorkspaceIds: pinnedWorkspaceIds, protectedAgentIds: pinnedAgentIds }).catch(() => {});
  }

  let lastSyncAt = -Infinity;
  let lastEngineError = null;
  let syncInFlight;
  function invalidateSync() {
    lastSyncAt = -Infinity;
  }
  async function syncDaemon({ force = false, syncDecisions = true } = {}) {
    if (syncDecisions) await decisions?.sync();
    if (!daemon) return;
    if (!force && now() - lastSyncAt < syncFreshMs) return;
    if (syncInFlight) return syncInFlight;
    syncInFlight = (async () => {
      await switcher.recover();
      // Paseo's pin belongs to the workspace. A failed read leaves every
      // local choice as it is rather than reading as "all unpinned".
      let agents;
      let workspaces;
      try {
        [agents, workspaces] = await Promise.all([
          daemon.list(),
          daemon.workspacePins().catch(() => null),
        ]);
      } catch (err) {
        if (err instanceof BridgeError && err.code === 'paseo_unavailable') {
          lastEngineError = { available: false, code: err.code };
        }
        throw err;
      }
      lastEngineError = null;
      const pins = workspaces && new Map(workspaces.map((row) => [row.id, row.pinnedAt != null]));
      const workspaceTitles = new Map((workspaces ?? []).map((row) => [row.id, row.title]));
      const parents = new Map();
      for (const a of agents) if (!a.labels?.['paseo.parent-agent-id']) parents.set(a.workspaceId, (parents.get(a.workspaceId) ?? 0) + 1);
      const routines = routineAgents(agents);
      // One read for the whole pass: each store read parses the full file, so
      // a read per agent made a sync cost seconds once the file grew.
      const stored = sessionStore.all();
      const storedById = new Map(stored.map((r) => [r.id, r]));
      const known = new Map(stored.flatMap((r) =>
        [...(r.delegateHistory ?? []), r.delegate, ...(r.modelSwitch ? [{ sessionId: r.modelSwitch.nextId }] : [])]
          .filter(Boolean).map((entry) => [entry.sessionId, r])));
      const ids = new Map(agents.map((a) => [a.id, known.get(a.id)?.id ?? daemonSessionID(a.id)]));
      const unknown = agents.filter((agent) => !known.get(agent.id)?.projectId);
      const projectIds = unknown.some((agent) => agent.labels?.['laa.bridge.project-id']) ? activeProjectIds() : new Set();
      const fallbackId = unknown.some((agent) => !projectIds.has(agent.labels?.['laa.bridge.project-id'])) ? defaultProject?.()?.id ?? null : null;
      const rows = agents.filter((a) => {
        const row = known.get(a.id);
        return row ? row.delegate?.sessionId === a.id && !switcher.isBusy(row.id)
          : !a.labels?.['laa.bridge.model-continuation'];
      }).map((a) => {
        const state = snapshot(a, now());
        const previous = known.get(a.id);
        const model = { provider: a.provider, model: a.model ?? null, effort: a.thinkingOptionId ?? a.effectiveThinkingOptionId ?? null };
        const workspaceId = previous?.workspaceId ?? a.workspaceId ?? HOME_WORKSPACE_ID;
        // A failed workspace read must not fall back to the agent's long prompt:
        // keep the title a previous successful read confirmed.
        const workspaceTitle = workspaceTitles.get(a.workspaceId) ?? previous?.workspaceTitle ?? null;
        const rootAgents = parents.get(a.workspaceId) ?? 0;
        // Paseo titles the workspace from the request but leaves the agent with
        // the title it was given, so the one parent in a workspace shows Paseo's
        // unless the agent named itself after a title the Bridge sent.
        const renamed = previous?.sentTitle !== undefined && previous.sentTitle !== a.title;
        const paseoTitle = !isNamedTitle(a.title) && !renamed && rootAgents === 1 && !a.labels?.['paseo.parent-agent-id'] ? workspaceTitle : null;
        const dirObs = state.modelCheck.observed;
        const keepVerified = !state.modelCheck.runtimeVerified
          && previous?.runtimeVerified === true
          && Boolean(dirObs && previous?.observed)
          && previous.observed.provider === dirObs.provider
          && previous.observed.model === dirObs.model
          && (dirObs.effort == null || dirObs.effort === previous.observed.effort);
        const mergedObserved = keepVerified && dirObs.effort == null && previous.observed.effort != null
          ? { ...dirObs, effort: previous.observed.effort }
          : dirObs;
        const mergedRuntimeVerified = Boolean(state.modelCheck.runtimeVerified || keepVerified);
        return { id: ids.get(a.id), requestId: `paseo-${a.id}`, source: previous ? (previous.source ?? 'bridge') : 'paseo',
          parentId: ids.get(a.labels?.['paseo.parent-agent-id']) ?? previous?.parentId ?? null,
          routine: routines.get(a.id) ?? null,
          projectId: previous?.projectId ?? (projectIds.has(a.labels?.['laa.bridge.project-id']) ? a.labels['laa.bridge.project-id'] : fallbackId), workspaceId, cwd: a.cwd,
          name: paseoTitle || a.title || '名称未設定', nameSource: 'agent', profile: previous?.profile ?? a.provider,
          // The detail read (applyObservation) uses the same two fields to reach
          // the same name, so a list row and its detail cannot disagree.
          workspaceTitle, workspaceRootCount: rootAgents,
          requested: model, observed: mergedObserved, phase: state.phase,
          // Which model was running when: the conversation names a reply only
          // from these spans (model-log.mjs). Idle/awaiting_review/error/stopped
          // sessions never rewrite sessions.json on periodic polls unless their
          // model, phase, or updatedAt changed; actively running sessions coalesce
          // heartbeat extensions onto shared wall-clock minute boundaries.
          modelLog: (() => {
            const prevLog = previous?.modelLog;
            const obs = mergedObserved;
            // Match store.mjs: a session with stopRequestedAt preserves previous.phase ('stopped')
            // even when the daemon reports 'closed'.
            const effectivePhase = previous?.stopRequestedAt ? previous.phase : state.phase;
            const nowMs = now();
            const shouldFold = shouldFoldSessionModelLog({
              prevLog,
              observed: obs,
              previousPhase: previous?.phase,
              effectivePhase,
              daemonStatus: a.status,
              archived: a.archivedAt != null || previous?.archivedAt != null,
              updatedAt: a.updatedAt,
              nowMs,
            });
            return shouldFold ? foldModelLog(prevLog, obs, new Date(nowMs).toISOString()) : prevLog;
          })(),
          pending: summarizePending(state.pending), runtimeVerified: mergedRuntimeVerified,
          permissionLevel: state.permissionLevel ?? previous?.permissionLevel ?? null,
          observedFast: fastValue(state.features), fastAvailable: fastAvailable(state.features),
          persistent: previous?.persistent === true || persistentValue(state.features),
          harness: state.harness ?? previous?.harness ?? null,
          account: state.account ?? previous?.account ?? null,
          supersededBy: state.supersededBy,
          successorOf: state.successorOf,
          lastErrorCode: state.lastErrorCode,
          waiting: state.waiting ?? null,
          queued: state.queued ?? 0,
          daemonStatus: a.status, // A pin promotes a row; an unpinned workspace says nothing, so a
          // favourite the owner set here survives a Paseo that has no pin yet.
          favorite: (pins?.get(a.workspaceId) === true || pins?.get(workspaceId) === true || isPinnedLabel(a.labels)) ? true : undefined, archivedAt: null, daemonArchivedAt: a.archivedAt ?? null,
          version: previous?.version ?? 1, delegate: { sessionId: a.id },
          createdAt: a.createdAt, updatedAt: a.updatedAt, sourceUpdatedAt: a.updatedAt,
          observedAt: new Date(now()).toISOString(), attentionTimestamp: a.attentionTimestamp ?? a.updatedAt, attentionReason: a.attentionReason, requiresAttention: a.requiresAttention };
      });
      const transitions = sessionStore.importDirectory(rows.filter((row) => {
        const current = storedById.get(row.id);
        return !switcher.isBusy(row.id) && (!current || current.delegate?.sessionId === row.delegate?.sessionId);
      }));
      // Only sessions born during this Bridge process are captured eagerly.
      // Old sessions are backfilled on demand without changing their names.
      for (const row of rows) {
        const createdAt = Date.parse(row.createdAt);
        if (row.archivedAt || row.daemonArchivedAt || row.daemonDeletedAt || storedById.get(row.id)?.initialInstruction || createdAt < startedAt || now() - createdAt > 600000) continue;
        try {
          await initialInstruction(row.id, { fromHistory: false });
        } catch { /* Recording must never prevent a conversation from continuing. */ }
      }
      await markDeletedAgents(agents);
      const children = new Set(agents.filter((a) => a.labels?.['paseo.parent-agent-id']).map((a) => ids.get(a.id)));
      for (const { previous, current } of transitions) {
        // Individual Work session transitions never push directly to the owner:
        // all session returns and errors route to Monet's inbox via onTransition.
        try { onTransition?.({ previous, current, child: Boolean(current.parentId) || children.has(current.id), labels: agents.find((a) => a.id === current.delegate?.sessionId)?.labels ?? null }); } catch { /* The inbox must never stop a sync. */ }
      }
      await tidyWorkspaces();
      lastSyncAt = now();
    })().finally(() => { syncInFlight = null; });
    return syncInFlight;
  }

  async function decision(id) {
    if (!daemon) throw new BridgeError(503, 'paseo_unavailable', 'Paseo decision support is unavailable');
    return daemon.decision(requireSession(id).delegate.sessionId);
  }
  async function reply({ id, body }) {
    if (!daemon) throw new BridgeError(503, 'paseo_unavailable', 'Paseo decision support is unavailable');
    await daemon.reply(requireSession(id).delegate.sessionId, body);
    invalidateSync();
    await observe(id, { force: true });
    return { session: requireSession(id) };
  }

  // The default list's live set without syncDaemon or pagination: the refs
  // reconcile needs a local, complete read, and the visibility rule must stay
  // the same one `listSessions` applies to an unfiltered list.
  function visibleRecords() {
    const allRecords = sessionStore.all();
    const supersededIds = supersededErrorRecordIds(allRecords);
    const byId = supersededIds.size > 0
      ? new Map(allRecords.map((record) => [record.id, record]))
      : null;
    return allRecords.filter((record) =>
      (daemon !== null || !isWorktree(record))
      && !record.daemonDeletedAt && !record.routine && !record.archivedAt && !record.daemonArchivedAt
      && !supersededIds.has(record.id)
      && !hasSupersededAncestorRecord(record, supersededIds, byId));
  }

  async function waitWithBudget(promise, budgetMs) {
    if (!Number.isFinite(budgetMs) || budgetMs <= 0) {
      await promise;
      return true;
    }
    let timer = null;
    const timeoutToken = Symbol('timeout');
    try {
      const winner = await Promise.race([
        promise.then(() => true),
        new Promise((resolve) => {
          timer = setTimeout(() => resolve(timeoutToken), budgetMs);
          timer.unref?.();
        }),
      ]);
      if (winner === timeoutToken) {
        promise.catch(() => {});
        return false;
      }
      return true;
    } finally {
      if (timer) clearTimeout(timer);
    }
  }

  async function listSessions(query = {}) {
    // An engine that is down or restarting must not blank the list: answer
    // with the stored rows and say they are the last confirmed state.
    let engine = null;
    // A requestId lookup (the app reconciling an unknown create) reads only
    // what createSession stored: a directory sync never sets a client's
    // requestId, so it would only make the app's check wait for it.
    if (!query.requestId) {
      if (!daemon) {
        await syncDaemon();
      } else {
        const age = now() - lastSyncAt;
        if (age >= syncFreshMs) {
          const pass = syncDaemon();
          if (age >= syncStaleMaxMs) {
            const hasCachedRows = sessionStore.all().length > 0;
            try {
              if (hasCachedRows && Number.isFinite(syncWaitBudgetMs)) {
                await waitWithBudget(pass, syncWaitBudgetMs);
              } else {
                await pass;
              }
            } catch (err) {
              if (!(err instanceof BridgeError && err.code === 'paseo_unavailable')) throw err;
              engine = { available: false, code: err.code };
            }
          } else {
            // Stale-while-revalidate window: serve cached rows immediately and
            // refresh once in the background so concurrent polls never pile up.
            pass.catch(() => {});
          }
        } else {
          await decisions?.sync();
        }
        if (!engine && lastEngineError) engine = lastEngineError;
      }
    }
    const limit = parseLimit(query.limit);
    const offset = parseOffset(query.cursor);
    const projectId = query.projectId ?? null;
    const workspaceId = query.workspaceId
      ? (query.workspaceId === HOME_WORKSPACE_ID ? HOME_WORKSPACE_ID : parseWorkspaceId(query.workspaceId))
      : null;
    const requestId = query.requestId ? parseRequestId(query.requestId) : null;
    const phase = query.phase ?? null;
    // The app's list hides archived sessions, the older worktree sessions and
    // scheduled runs; a requestId lookup (reconcile after an unknown outcome)
    // sees everything.
    const scopeAll = query.scope === 'all' || requestId !== null;
    const archivedOnly = query.archived === 'only';
    let parentId;
    if (query.parentId === 'root') parentId = null;
    else if (query.parentId !== undefined && query.parentId !== null && query.parentId !== '') parentId = parseSessionId(query.parentId);
    const includeArchivedChildren = typeof parentId === 'string' && !archivedOnly && (query.includeArchived === 'true' || query.includeArchived === true);

    const allRecords = sessionStore.all();
    const successorLookup = buildSuccessorLookup(allRecords);
    const supersededIds = (!scopeAll && !archivedOnly)
      ? supersededErrorRecordIds(allRecords, successorLookup)
      : null;
    const isVisibleInScope = (record) => !record.daemonDeletedAt && !record.routine && (daemon || !isWorktree(record));
    const isArchivedRecord = (record) => Boolean(record.archivedAt || record.daemonArchivedAt);
    const byId = (!scopeAll && !archivedOnly && (parentId === undefined || (supersededIds && supersededIds.size > 0)))
      ? new Map(allRecords.map((record) => [record.id, record]))
      : null;
    const activeTreeLookup = (!scopeAll && !archivedOnly && parentId === undefined) ? byId : null;
    const hasActiveVisibleRoot = (record) => {
      if (!activeTreeLookup || !record.parentId) return false;
      if (supersededIds?.has(record.id)) return false;
      let current = record;
      const seen = new Set([current.id]);
      while (current.parentId) {
        if (seen.has(current.parentId)) return false;
        seen.add(current.parentId);
        const parent = activeTreeLookup.get(current.parentId);
        if (!parent || !isVisibleInScope(parent) || supersededIds?.has(parent.id)) return false;
        current = parent;
      }
      return !isArchivedRecord(current) && !supersededIds?.has(current.id);
    };
    const hasSupersededAncestor = (record) => hasSupersededAncestorRecord(record, supersededIds, byId);

    const baseFiltered = allRecords
      .filter((record) => (projectId ? record.projectId === projectId : true))
      .filter((record) => (workspaceId ? record.workspaceId === workspaceId : true))
      .filter((record) => (requestId ? record.requestId === requestId : true))
      .filter((record) => (parentId === undefined ? true : (record.parentId ?? null) === parentId));

    const sortStamp = (record) => (archivedOnly
      ? (record.archivedAt ?? record.daemonArchivedAt ?? record.sourceUpdatedAt ?? record.updatedAt ?? '')
      : (record.sourceUpdatedAt ?? record.updatedAt ?? ''));

    const filtered = baseFiltered
      .filter((record) => (phase ? record.phase === phase : true))
      .filter((record) => scopeAll || (isVisibleInScope(record)
        && !supersededIds?.has(record.id)
        && !hasSupersededAncestor(record)
        && (includeArchivedChildren
          || isArchivedRecord(record) === archivedOnly
          || hasActiveVisibleRoot(record))))
      .sort((a, b) => sortStamp(b).localeCompare(sortStamp(a)) || a.id.localeCompare(b.id));

    const archivedTotal = scopeAll
      ? undefined
      : archivedOnly
        ? filtered.length
        : baseFiltered.reduce((count, record) => count + (
          isVisibleInScope(record) && Boolean(record.archivedAt || record.daemonArchivedAt) ? 1 : 0
        ), 0);

    const page = filtered.slice(offset, offset + limit);
    return {
      items: page,
      total: filtered.length,
      ...(archivedTotal !== undefined ? { archivedTotal } : {}),
      nextCursor: offset + limit < filtered.length ? encodeOffset(offset + limit) : null,
      ...(engine ? { engine } : {}),
    };
  }

  async function getSession(id) {
    const record = requireSession(id);
    const observation = await observe(id);
    // The observation may have rewritten the record; read it once for the row
    // and its timestamp instead of parsing the document twice more.
    const current = sessionStore.get(id) ?? record;
    return {
      session: current,
      observation: {
        available: observation.available,
        code: observation.code ?? null,
        observedAt: observation.observedAt ?? current.observedAt ?? null,
      },
    };
  }

  // Values known to be the conversation's real first instruction: the prompt
  // the Bridge started it with, Work's first-turn receipt, or the provider's
  // transcript. One taken from the daemon's timeline ("Work / recovered
  // history") may be a later follow-up and is corrected when a better source
  // is readable.
  const TRUSTED_INITIAL = new Set(['Bridge', 'Work', 'Work / transcript']);

  function cleanInstruction(entry) {
    if (!entry || typeof entry.text !== 'string') return entry;
    const text = ownerText(entry.text);
    return text === entry.text ? entry : { ...entry, text };
  }

  async function initialInstruction(id, { fromHistory = true } = {}) {
    const record = requireSession(id);
    if (record.initialInstruction && TRUSTED_INITIAL.has(record.initialInstruction.source)) return cleanInstruction(record.initialInstruction);
    let initial = null;
    // ACP can omit the initial user entry from its timeline. Its first-turn
    // local receipt is copied into the Bridge record once, before any switch.
    const agentId = record.delegateHistory?.[0]?.sessionId ?? record.delegate?.sessionId;
    if (/^[0-9a-f-]{36}$/.test(agentId ?? '')) {
      try {
        const directory = process.env.LAA_SESSION_NAMING_STATE ?? join(homedir(), '.local/state/laa-session-naming');
        const receipt = JSON.parse(await readFile(join(directory, 'instructions', `${agentId}.json`), 'utf8'));
        if (typeof receipt.text === 'string' && receipt.text.trim()) initial = { text: receipt.text, createdAt: record.createdAt, source: 'Work' };
      } catch { /* history remains available for other providers */ }
      if (!initial) {
        try {
          const found = await firstPrompt(agentId);
          const text = found && ownerText(found.text);
          if (text?.trim()) initial = { text, createdAt: found.createdAt ?? record.createdAt, source: 'Work / transcript' };
        } catch { /* the transcript is optional */ }
      }
    }
    if (initial) {
      sessionStore.update(id, (row) => {
        if (!row.initialInstruction || !TRUSTED_INITIAL.has(row.initialInstruction.source)) row.initialInstruction = initial;
        return [];
      });
      return cleanInstruction(sessionStore.get(id).initialInstruction);
    }
    // Nothing better than a value saved from the timeline before.
    if (record.initialInstruction) return cleanInstruction(record.initialInstruction);
    if (!fromHistory) return null;
    try {
      const { items } = await joinedHistory(record, history, sessionStore.file);
      // joinedHistory retains handoff snapshots and prefixes later delegates'
      // IDs. A surviving follow-up must not replace a missing first request.
      const laterPrefixes = record.delegateHistory?.length
        ? [...record.delegateHistory.slice(1), record.delegate].map((entry) => `${entry.sessionId}:`) : [];
      const first = items.find((item) => item.role === 'user' && typeof item.text === 'string' && item.text.trim()
        && !laterPrefixes.some((prefix) => item.id.startsWith(prefix)));
      // Shown, never saved: the timeline may start after the first turn.
      if (first) return cleanInstruction({ text: first.text, createdAt: first.timestamp ?? record.createdAt, source: 'Work / recovered history' });
    } catch { /* no historical record */ }
    return null;
  }

  // Without `limit` the whole conversation is returned, as older apps expect.
  // With it, the newest `limit` messages (or those just before `before`, a
  // message id) come back with `hasOlder`, so a long session opens on its
  // latest page and the app asks for older pages only when the owner does.
  async function conversation(id, { limit = null, before = null } = {}) {
    const record = requireSession(id);
    // Read the log after the history: an observation made while the history
    // was being read may close the span that covers its newest reply.
    const { items: read, compacting } = await joinedHistory(record, history, sessionStore.file);
    const attributed = attributeReplies(read, (sessionStore.get(id) ?? record).modelLog);
    const window = conversationWindow(attributed, { limit, before });
    const messages = window.messages;
    const references = images.references(id);
    // One batch for the whole page: a poll naming the same 215 pictures must
    // not open or rewrite the index 215 times.
    const paths = messages.flatMap((message) => (Array.isArray(message.localImages) ? message.localImages : []));
    const resolved = images.registerLocalBatch?.(id, paths) ?? [];
    let cursor = 0;
    const items = messages.map((message) => {
      const local = Array.isArray(message.localImages) ? message.localImages : [];
      const localIDs = local.map(() => resolved[cursor++] ?? null);
      const { localImages: _localImages, ...visible } = message;
      const text = settleLocalImages(visible.text, local, localIDs);
      const ids = [...new Set([...localIDs.filter(Boolean), ...(references[message.id] ?? [])])];
      return { ...visible, text, images: ids };
    });
    return { items, compacting: compacting === true, ...(window.paged ? { hasOlder: window.hasOlder } : {}) };
  }

  // --- follow-up queue ------------------------------------------------------
  //
  // A message the owner sends while the session is still working is recorded on
  // the session and delivered when the turn ends (outbox.mjs explains why it is
  // never handed to a working agent). Three things keep it honest:
  //   * the message id is stable per request, so a retry reconciles with the
  //     queued row instead of queueing the same text twice;
  //   * delivery re-reads Paseo's own status first, so a queue that drains after
  //     a restart still refuses to interrupt a turn;
  //   * a real send failure is counted and surfaced, never retried forever in
  //     silence.

  // Sessions with an unsent row. Kept in memory so the timer does not parse the
  // store every few seconds; rebuilt once per process to pick up a queue that
  // was written before a restart.
  const queuedSessions = new Set();
  let queueIndexRead = false;
  const flushing = new Set();

  function rememberQueue(id) {
    const record = sessionStore.get(id);
    if (queuedEntries(record).length > 0) queuedSessions.add(id);
    else queuedSessions.delete(id);
    return record;
  }

  // `count` stays the queued rows (older apps read only that). `items` also
  // lists failed rows, with the owner's own text, so a held or undeliverable
  // message stays visible after the page is reopened and can be withdrawn.
  function queueView(record) {
    const queued = queuedEntries(record);
    const held = outboxEntries(record).filter((entry) => entry?.status === 'queued' || entry?.status === 'failed');
    return {
      count: queued.length,
      failed: held.length - queued.length,
      items: held.map((entry) => ({
        id: entry.id,
        status: entry.status,
        reason: entry.reason ?? null,
        text: entry.text ?? null,
        chars: count(entry.text ?? ''),
        queuedAt: entry.queuedAt ?? null,
        attempts: entry.attempts ?? 0,
        error: entry.error ?? null,
      })),
    };
  }

  function sentMessageIds(record) {
    return outboxEntries(record)
      .filter((entry) => entry?.status === 'sent' && typeof entry.id === 'string' && entry.id.length > 0)
      .map((entry) => entry.id);
  }

  /// Take back a message that has not been delivered (queued or failed). The
  /// text is returned so the app can put it back into the draft.
  function withdrawQueued(id, messageId) {
    const record = requireSession(id);
    const entry = outboxEntries(record).find((row) => row?.id === messageId);
    if (!entry) throw notFound('message not found');
    if (entry.status === 'sent') throw conflict('message_sent', 'the message was already delivered');
    if (entry.status === 'queued' && flushing.has(id) && nextQueued(record)?.id === messageId) {
      throw conflict('queue_delivering', 'the message is being delivered now');
    }
    let text = entry.text ?? '';
    const updated = sessionStore.update(id, (current) => {
      const rows = outboxEntries(current);
      const index = rows.findIndex((row) => row?.id === messageId && (row.status === 'queued' || row.status === 'failed'));
      if (index < 0) return [];
      text = rows[index].text ?? text;
      rows.splice(index, 1);
      return [{ type: 'session.message.withdrawn', payload: { messageId, chars: count(text) } }];
    });
    if (updated?.events?.length) invalidateSync();
    const session = rememberQueue(id) ?? requireSession(id);
    return { session, text };
  }

  function unavailableTarget(record, status) {
    if (!record || record.daemonDeletedAt) return notFound('session not found');
    if (record.archivedAt || record.daemonArchivedAt || status?.archivedAt) {
      return conflict('agent_archived', 'restore the session before sending');
    }
    return null;
  }

  function followUpBlock(record, status) {
    const unavailable = unavailableTarget(record, status);
    if (unavailable) return unavailable;
    if (record.stopRequestedAt || record.phase === 'stopped' || record.phase === 'stop_unconfirmed') {
      return conflict('session_stopped', 'the session is stopped; resume it instead of sending');
    }
    return null;
  }

  function requireFollowUpTarget(id, status) {
    const record = requireSession(id);
    const blocked = followUpBlock(record, status);
    if (blocked) throw blocked;
    return record;
  }

  function enqueue(id, { messageId, text, reason = null, source = null, status }) {
    const current = requireFollowUpTarget(id, status);
    if (!outboxHas(current, messageId) && queuedEntries(current).length >= MAX_QUEUED) {
      throw new BridgeError(429, 'queue_full', `the session already holds ${MAX_QUEUED} unsent messages; let the current turn finish`);
    }
    const updated = sessionStore.update(id, (record) => {
      record.outbox = Array.isArray(record.outbox) ? record.outbox : [];
      if (outboxHas(record, messageId)) return [];
      record.outbox.push({
        id: messageId,
        text,
        status: 'queued',
        queuedAt: new Date(now()).toISOString(),
        attempts: 0,
        ...(reason ? { reason } : {}),
        ...(source ? { source } : {}),
      });
      return [{
        type: 'session.message.queued',
        payload: { messageId, chars: count(text), position: queuedEntries(record).length, ...(reason ? { reason } : {}) },
      }];
    });
    queuedSessions.add(id);
    invalidateSync();
    return updated?.record ?? requireSession(id);
  }

  function outboxHas(record, messageId) {
    return Array.isArray(record?.outbox) && record.outbox.some((entry) => entry?.id === messageId);
  }

  /// Record the delivery of one message: the turn it starts, the event the app
  /// reads, and the row that makes a retried request idempotent.
  function markSent(id, messageId, text, { queuedMs = null } = {}) {
    const updated = sessionStore.update(id, (record) => {
      const events = [];
      record.outbox = Array.isArray(record.outbox) ? record.outbox : [];
      const entry = record.outbox.find((row) => row.id === messageId);
      if (entry) {
        entry.status = 'sent';
        entry.sentAt = new Date(now()).toISOString();
        delete entry.error;
        delete entry.reason;
        if (queuedMs !== null) entry.queuedMs = queuedMs;
      } else {
        record.outbox.push({ id: messageId, text, status: 'sent', sentAt: new Date(now()).toISOString(), attempts: 0 });
      }
      const sent = record.outbox.filter((row) => row.status === 'sent');
      for (const old of sent.slice(0, Math.max(0, sent.length - KEEP_SENT))) {
        record.outbox.splice(record.outbox.indexOf(old), 1);
      }
      if (record.phase !== 'running') {
        events.push({ type: 'session.phase', payload: { phase: 'running', previous: record.phase, daemonStatus: record.daemonStatus } });
        record.phase = 'running';
      }
      events.push({ type: 'session.message.sent', payload: { messageId, chars: count(text ?? ''), ...(queuedMs !== null ? { queuedMs } : {}) } });
      return events;
    });
    invalidateSync();
    return rememberQueue(id) ?? updated?.record ?? requireSession(id);
  }

  function markQueuedReason(id, messageId, reason) {
    let changed = false;
    sessionStore.update(id, (record) => {
      const entry = Array.isArray(record.outbox) ? record.outbox.find((row) => row?.id === messageId) : null;
      if (!entry || entry.status !== 'queued' || entry.reason === reason) return [];
      entry.reason = reason;
      changed = true;
      return [];
    });
    if (changed) invalidateSync();
  }

  /// A send that really failed. "Still working" is not a failure and never
  /// reaches here, so the attempt count a stuck queue shows means something.
  function markAttempt(id, messageId, error) {
    sessionStore.update(id, (record) => {
      const entry = Array.isArray(record.outbox) ? record.outbox.find((row) => row.id === messageId) : null;
      if (!entry || entry.status !== 'queued') return [];
      entry.attempts = (entry.attempts ?? 0) + 1;
      entry.lastAttemptAt = new Date(now()).toISOString();
      entry.error = error;
      if (entry.attempts < MAX_ATTEMPTS) return [];
      entry.status = 'failed';
      return [{ type: 'session.message.queue_failed', payload: { messageId, attempts: entry.attempts, error } }];
    });
    invalidateSync();
  }

  /// The staged pictures of one message, read back from the session's own image
  /// index, so a queued message carries the same attachments as a direct send.
  function stagedImages(id, messageId) {
    const ids = images.references(id)?.[messageId] ?? [];
    return ids.map((imageId) => images.read(id, imageId));
  }

  // Messages a paired device sent to this process, by id and text digest. Only these carry the
  // owner's mark when delivered (work-origin.mjs); an entry read back from the state file after
  // a restart, or one written there by anything else, goes unmarked.
  const ownerMessages = new Map();
  const OWNER_MESSAGES_MAX = 2000;
  function rememberOwnerMessage(messageId, text) {
    ownerMessages.delete(messageId);
    ownerMessages.set(messageId, sha(text));
    while (ownerMessages.size > OWNER_MESSAGES_MAX) ownerMessages.delete(ownerMessages.keys().next().value);
  }

  async function deliver(record, entry, { force = true } = {}) {
    let activeRecord = record;
    if (daemon && geminiApiOverrideActive() && actsFreely(activeRecord) && !activeRecord.modelSwitch) {
      const obsProvider = activeRecord.observed?.provider ?? activeRecord.requested?.provider;
      const obsModel = activeRecord.observed?.model ?? activeRecord.requested?.model;
      const isAgyProvider = obsProvider === 'antigravity';
      const hasApiHelium = isAgyProvider && (choices()?.switchProfiles ?? choices()?.profiles ?? [])
        .some((p) => p?.provider === 'pi-gemini-api' && p?.model === 'gemini-helium' && p?.available !== false);
      const targetModel = isAgyProvider
        ? (obsModel === 'gemini-4-neon'
          ? 'gemini-4-neon'
          : obsModel === 'gemini-helium'
            ? 'gemini-helium'
            : obsModel === 'gemini-4-hydrogen'
              ? 'gemini-4-hydrogen'
              : (obsModel === 'claude-opus-5-5' || obsModel === 'claude-sonnet-5-5')
                ? (hasApiHelium ? 'gemini-helium' : 'gemini-4-hydrogen')
                : null)
        : null;
      if (targetModel) {
        try {
          const target = switcher.choice({ provider: 'pi-gemini-api', model: targetModel, effort: 'high' }, activeRecord);
          activeRecord = await switcher.switchProvider(activeRecord.id, target);
        } catch (err) {
          // If live continuation fails (e.g. active turn or unsupported), log structured telemetry and fall through rather than dropping the message.
          emitLog({
            level: 'warn',
            event: 'gemini_api_override_switch_failed',
            sessionId: activeRecord.id,
            delegateSessionId: activeRecord.delegate?.sessionId ?? null,
            fromProvider: obsProvider,
            fromModel: obsModel,
            targetProvider: 'pi-gemini-api',
            targetModel,
            errorCode: err instanceof BridgeError ? err.code : (typeof err?.code === 'string' ? err.code : 'switch_failed'),
            errorName: err?.name ?? 'Error',
            message: typeof err?.message === 'string' ? err.message.slice(0, 200) : String(err ?? 'unknown'),
          });
        }
      }
    }
    const owned = ownerMessages.get(entry.id) === sha(entry.text);
    const origin = owned ? signWorkOrigin({ agentId: activeRecord.delegate.sessionId, messageId: entry.id, text: entry.text }) : null;
    const source = typeof entry.source === 'string' && entry.source ? entry.source : (owned ? 'bridge' : null);
    if (daemon) {
      await daemon.send(activeRecord.delegate.sessionId, {
        text: entry.text,
        messageId: entry.id,
        images: stagedImages(activeRecord.id, entry.id),
        origin,
        ...(source ? { source } : {}),
        force,
      });
    } else {
      await adapter.send({ requestId: activeRecord.delegate.requestId, messageId: entry.id, text: entry.text, ...(origin ? { ownerSignature: origin } : {}), ...(source ? { source } : {}), force, interrupt: force });
    }
    ownerMessages.delete(entry.id);
  }

  // The owner's mark on a new session's first instruction (work-origin.mjs). It covers what the
  // owner typed (in its <user_request> block when project material comes first) as the tail
  // of the prompt: the delegation wrapper puts its brief before it and starts every session in
  // the home directory, with the wire provider and model of the profile.
  function ownerSignatureFor(offered, composed, typed) {
    const text = composed === typed ? typed : `<user_request>\n${typed}\n</user_request>`;
    if (!offered || !composed.endsWith(text)) return null;
    return signWorkOrigin({ text, tail: text.length,
      create: { provider: offered.provider, model: offered.model, cwd: homedir(), callerAgentId: null } });
  }

  /// Offer the oldest unsent message to its session. Returns without sending
  /// while the turn is still working, and the next tick tries again.
  async function flushQueue(id, { force = false } = {}) {
    if (flushing.has(id)) return;
    const known = sessionStore.get(id);
    if (!known || nextQueued(known) === null) {
      queuedSessions.delete(id);
      return;
    }
    flushing.add(id);
    try {
      for (;;) {
        const record = sessionStore.get(id);
        const entry = nextQueued(record);
        if (!entry) {
          queuedSessions.delete(id);
          return;
        }
        // An archived or stopped session must never restart behind the owner's back.
        if (followUpBlock(record)) return;
        let observation;
        try {
          observation = await observe(id, { force: true, flush: false });
        } catch {
          return;
        }
        const ready = sessionReadiness(observation.status);
        if (!observation.available || (ready !== 'ready' && ready !== 'waiting')) return;
        const current = sessionStore.get(id);
        if (followUpBlock(current, observation.status)) return;
        // The row may have been withdrawn while the status was read.
        if (nextQueued(current)?.id !== entry.id) continue;
        try {
          await deliver(current, entry, { force });
        } catch (err) {
          const code = err instanceof BridgeError ? err.code : 'send_failed';
          // The engine is down or draining: nothing was refused, so the row
          // keeps its attempts and is offered again when the engine answers.
          if (code === 'paseo_unavailable' || code === 'engine_draining') {
            markQueuedReason(id, entry.id, 'engine_unreachable');
            return;
          }
          // A session that stopped being eligible between read and send has not consumed an attempt.
          if (code === 'session_busy' || code === 'pending_decision_requires_reply') {
            await observe(id, { force: true }).catch(() => null);
            return;
          }
          if (code === 'agent_archived' || code === 'not_found' || code === 'session_stopped') return;
          markAttempt(id, entry.id, err instanceof BridgeError ? err.message : String(err?.message ?? err));
          return;
        }
        const queuedMs = Date.parse(entry.queuedAt ?? '');
        markSent(id, entry.id, entry.text, {
          queuedMs: Number.isFinite(queuedMs) ? Math.max(0, now() - queuedMs) : null,
        });
      }
    } finally {
      flushing.delete(id);
    }
  }

  async function flushQueues() {
    if (!queueIndexRead) {
      queueIndexRead = true;
      for (const record of sessionStore.all()) if (nextQueued(record) !== null) queuedSessions.add(record.id);
    }
    for (const id of [...queuedSessions]) {
      try {
        await flushQueue(id);
      } catch {
        // One session that cannot drain must not stop the others; the next tick
        // tries it again and the row stays visible.
      }
    }
  }

  const queueTimer = outboxPollMs > 0
    ? (() => {
      const timer = setInterval(() => { void flushQueues().catch(() => {}); }, outboxPollMs);
      timer.unref?.();
      return timer;
    })()
    : null;

  function close() {
    if (queueTimer) clearInterval(queueTimer);
  }

  /// Send now into a running turn. The message is written to the queue first,
  /// so a failed or unconfirmed interruption leaves it held, never lost; the
  /// turn is then interrupted (or delivered with immediate interrupt on adapters
  /// that handle interruption in `send`) and marked sent at once. The stable
  /// message id keeps a retry from delivering it twice.
  async function sendNow(id, { messageId, text, source = null }, status) {
    let session = enqueue(id, { messageId, text, reason: 'interrupt', source });
    // Work's atomic send preserves its queue. Explicit stop is a different operation.
    if (daemon ? status?.engine !== 'laa-work' : typeof adapter?.interrupt === 'function') {
      try {
        await interruptSession(id, { protectDecision: true });
      } catch (err) {
        const code = err instanceof BridgeError ? err.code : null;
        if (code === 'pending_decision_requires_reply') {
          await observe(id, { force: true }).catch(() => null);
        } else if (code === 'paseo_unavailable' || code === 'engine_draining' || code === 'delegation_unavailable') {
          markQueuedReason(id, messageId, 'engine_unreachable');
        }
        session = requireSession(id);
        return { session, queued: queuedEntries(session).some((row) => row.id === messageId) };
      }
      await flushQueue(id, { force: true }).catch(() => {});
      session = requireSession(id);
      return { session, queued: queuedEntries(session).some((row) => row.id === messageId) };
    }
    const current = requireFollowUpTarget(id);
    try {
      await deliver(current, { id: messageId, text, source }, { force: true });
    } catch (err) {
      const code = err instanceof BridgeError ? err.code : 'send_failed';
      if (code === 'pending_decision_requires_reply') {
        await observe(id, { force: true }).catch(() => null);
      } else if (code === 'session_stopped' || code === 'agent_archived' || code === 'not_found') {
        throw err;
      } else if (code === 'paseo_unavailable' || code === 'engine_draining' || code === 'delegation_unavailable') {
        // The engine did not accept the interrupt: replace the optimistic 'interrupt'
        // reason so clients do not show a false "force-sent" checkmark while held.
        markQueuedReason(id, messageId, 'engine_unreachable');
      } else if (!['session_busy', 'delegation_busy', 'delegation_timeout'].includes(code)) {
        markAttempt(id, messageId, err instanceof BridgeError ? err.message : String(err?.message ?? err));
      }
      session = requireSession(id);
      return { session, queued: queuedEntries(session).some((row) => row.id === messageId) };
    }
    session = markSent(id, messageId, text);
    return { session, queued: false };
  }

  async function sendMessage({ id, body = {}, key, owner = false, source = null }) {
    switcher.assertUnlocked(id);
    const record = requireFollowUpTarget(id);
    const text = asText(body.message ?? body.text, 'message', { verbatim: true });
    const messageId = body.messageId === undefined || body.messageId === null
      ? `msg_${sha(`${id}|${key ?? ''}`).slice(0, 24)}`
      : asText(body.messageId, 'messageId', { max: 200 });
    const effectiveSource = typeof source === 'string' && source ? source : (owner ? 'bridge' : null);

    // Force-send default: omitted, "now", and legacy "queue" all interrupt and
    // deliver immediately when no human decision gate is pending.
    const delivery = body.delivery === undefined || body.delivery === null ? 'now' : asText(body.delivery, 'delivery', { max: 10 });
    if (delivery !== 'now' && delivery !== 'queue') throw badRequest('payload_invalid', 'delivery is now or queue');
    const attachments = parseImages(body.images);
    // A retried request carries the same message id: it is already held or
    // already sent, and must not become a second turn.
    const held = Array.isArray(record.outbox) ? record.outbox.find((row) => row?.id === messageId) : null;
    // A held row keeps the pictures staged with its first send: a Resend (which
    // carries no images) or a request without images never restages them.
    if (!held && attachments?.length) images.stage(id, messageId, attachments);
    if (owner) rememberOwnerMessage(messageId, text);
    if (held?.status === 'failed') {
      // The owner sends an undeliverable message again: clear failure state and
      // immediately interrupt/deliver unless a genuine decision or engine outage holds it.
      const updated = sessionStore.update(id, (current) => {
        const entry = outboxEntries(current).find((row) => row?.id === messageId);
        if (!entry || entry.status !== 'failed') return [];
        entry.status = 'queued';
        entry.attempts = 0;
        entry.reason = 'retry';
        entry.queuedAt = new Date(now()).toISOString();
        if (effectiveSource) entry.source = effectiveSource;
        delete entry.error;
        return [{ type: 'session.message.queued', payload: { messageId, chars: count(entry.text ?? ''), reason: 'retry' } }];
      });
      const before = await observe(id, { force: true, flush: false }).catch((err) => ({ available: false, code: err instanceof BridgeError ? err.code : 'delegation_failed' }));
      if (before.code === 'not_found') throw notFound('session not found');
      const current = requireFollowUpTarget(id, before.status);
      const state = sessionReadiness(before.status);
      if (state === 'decision' || (daemon && before.available === false && ENGINE_DOWN.has(before.code))) {
        queuedSessions.add(id);
        return { session: updated?.record ?? requireSession(id), queued: true };
      }
      if (state === 'working') {
        queuedSessions.add(id);
        return sendNow(id, { messageId, text, source: effectiveSource }, before.status);
      }
      try {
        await deliver(current, { id: messageId, text, source: effectiveSource }, { force: true });
      } catch (err) {
        if (err instanceof BridgeError && err.code === 'pending_decision_requires_reply') {
          queuedSessions.add(id);
          await observe(id, { force: true, flush: false }).catch(() => null);
          return { session: requireSession(id), queued: true };
        }
        if (err instanceof BridgeError && err.code === 'session_busy') {
          queuedSessions.add(id);
          return sendNow(id, { messageId, text, source: effectiveSource }, before.status);
        }
        if (daemon && err instanceof BridgeError && (err.code === 'paseo_unavailable' || err.code === 'engine_draining')) {
          markQueuedReason(id, messageId, 'engine_unreachable');
          queuedSessions.add(id);
          return { session: requireSession(id), queued: true };
        }
        throw err;
      }
      return { session: markSent(id, messageId, text), queued: false };
    }
    if (held) return { session: record, queued: held.status === 'queued' };

    // Read the authoritative status before sending or interrupting a turn.
    const before = await observe(id, { force: true, flush: false }).catch((err) => ({ available: false, code: err instanceof BridgeError ? err.code : 'delegation_failed' }));
    const current = requireFollowUpTarget(id, before.status);
    if (before.code === 'not_found') throw notFound('session not found');
    const canHoldForDecision = owner || delivery === 'queue';
    const state = sessionReadiness(before.status);
    if (state === 'decision') {
      if (canHoldForDecision) return { session: enqueue(id, { messageId, text, source: effectiveSource }), queued: true };
      throw conflict('pending_decision_requires_reply', 'answer the pending decision first');
    }
    if (state === 'working') {
      return sendNow(id, { messageId, text, source: effectiveSource }, before.status);
    }
    // The Work engine is down or draining (a restart): hold the message on the
    // Mac and deliver it when the engine answers, instead of a 503 that left
    // it nowhere (2026-11-28 restart loop). The engine dedupes message ids.
    if (daemon && before.available === false && ENGINE_DOWN.has(before.code)) {
      return { session: enqueue(id, { messageId, text, reason: 'engine_unreachable', source: effectiveSource }), queued: true };
    }

    try {
      await deliver(current, { id: messageId, text, source: effectiveSource }, { force: true });
    } catch (err) {
      // A decision appeared after the preflight. Hold the text, never answer it.
      if (err instanceof BridgeError && err.code === 'pending_decision_requires_reply') {
        const observed = await observe(id, { force: true }).catch(() => null);
        if (canHoldForDecision) {
          if (observed?.code === 'not_found') throw notFound('session not found');
          return { session: enqueue(id, { messageId, text, source: effectiveSource, status: observed?.status }), queued: true };
        }
        throw err;
      }
      // The turn started between the read and the send: interrupt and deliver immediately.
      if (err instanceof BridgeError && err.code === 'session_busy') {
        return sendNow(id, { messageId, text, source: effectiveSource }, before.status);
      }
      if (daemon && err instanceof BridgeError && (err.code === 'paseo_unavailable' || err.code === 'engine_draining')) {
        return { session: enqueue(id, { messageId, text, reason: 'engine_unreachable', source: effectiveSource }), queued: true };
      }
      throw err;
    }
    return { session: markSent(id, messageId, text), queued: false };
  }

  // A session with everything started under it, parent first.
  function sessionTree(root) {
    const all = sessionStore.all();
    const tree = [root];
    for (const row of tree) tree.push(...all.filter((r) => r.parentId === row.id && !tree.includes(r)));
    return tree;
  }

  // Archive goes through Paseo, so both lists agree, and takes the session's
  // children with it; restoring brings back only the chosen row, because each
  // restored agent loads again in Paseo. Owner rename stays Bridge-side and
  // favourites mirror a Paseo workspace pin when one is available. None of
  // these actions stops a turn: the adapter refuses a tree with a turn running.
  async function updateSession({ id, body = {}, owner = body.archived === undefined }) {
    switcher.assertUnlocked(id);
    if (body.projectId !== undefined) {
      if (!moveProject || Object.keys(body).length !== 1 || typeof body.projectId !== 'string' || !/^prj_[0-9a-f]{12}$/.test(body.projectId)) {
        throw badRequest('payload_invalid', 'supply projectId alone as a valid project ID');
      }
      const moved = moveProject({ sessionId: id, projectId: body.projectId });
      invalidateSync();
      return { session: moved };
    }
    const existing = requireSession(id);
    const favorite = body.favorite === undefined ? undefined : parseBoolean(body.favorite, 'favorite');
    const archived = body.archived === undefined ? undefined : parseBoolean(body.archived, 'archived');
    const unpinForArchive = body.unpinForArchive === undefined ? false : parseBoolean(body.unpinForArchive, 'unpinForArchive');
    if (unpinForArchive && archived !== true) {
      throw badRequest('payload_invalid', 'unpinForArchive requires archived: true');
    }
    const name = body.name === undefined ? undefined : asText(body.name, 'name', { max: MAX_NAME_LENGTH });
    if (name !== undefined && !owner) assertOwnerSurface(name, 'name');
    const nameSource = owner ? 'owner' : 'agent';
    const effortMaxRequested = typeof body.effort === 'string' && body.effort.trim().toLowerCase() === 'max';
    const effort = body.effort === undefined ? undefined : (effortMaxRequested ? 'max' : parseEffort(body.effort));
    const fast = body.fast === undefined ? undefined : parseBoolean(body.fast, 'fast');
    const model = body.model === undefined ? undefined : parseModel(body.model);
    const hasDotsUsage = body.dotsUsage !== undefined;
    const nextDotsUsage = hasDotsUsage ? parseDotsUsage(body.dotsUsage, new Date(now()).toISOString(), existing.dotsUsage ?? null) : undefined;
    if (body.persistent !== undefined || (existing.persistent && [model, effort, fast].some(value => value !== undefined))) {
      throw conflict('persistent_fixed', 'Persistent is a creation setting; its model, reasoning and speed are fixed');
    }
    if (effortMaxRequested) {
      assertMaxEffortAllowed(effort, existing.observed?.provider ?? existing.requested?.provider ?? null);
    }
    if (favorite === undefined && archived === undefined && name === undefined && effort === undefined && fast === undefined
      && model === undefined && !hasDotsUsage) {
      throw badRequest('payload_invalid', 'favorite, archived, name, model, effort, fast or dotsUsage is required');
    }
    let effectiveModel = model;
    let effectiveEffort = effort;
    let effectiveProvider = body.provider;
    let switchQuotaSubstitution = null;
    let switchPresetSpec = null;
    if (body.provider !== undefined) {
      if (model === undefined) throw badRequest('payload_invalid', 'provider requires a model');
      let requestedTarget = switcher.choice(body, existing);
      if (requestedTarget.preset === true && typeof requestedTarget.presetParentProfile === 'string') {
        const reg = typeof choices.registry === 'function' ? choices.registry() : null;
        const targetPresetId = requestedTarget.presetId ?? requestedTarget.id;
        switchPresetSpec = (Array.isArray(reg?.orchestratorPresets) ? reg.orchestratorPresets : [])
          .find((item) => item?.id === targetPresetId) ?? null;
        const catalog = choices();
        const allCandidates = [...(catalog.switchProfiles ?? []), ...(catalog.profiles ?? [])];
        const realTarget = allCandidates.find((item) => item.id === requestedTarget.presetParentProfile && item.preset !== true);
        if (!switchPresetSpec || !realTarget) throw badRequest('model_choice_invalid', 'preset parent profile is unavailable');
        requestedTarget = realTarget;
        effectiveProvider = realTarget.provider;
        effectiveModel = realTarget.model;
        effectiveEffort = realTarget.effort;
      }
      if (requestedTarget.provider === 'dsh' && !existing.parentId) {
        throw badRequest('model_choice_invalid', 'DSH is only allowed for subagent child sessions');
      }
      if (requestedTarget.provider === 'pi-colab-llm' && (existing.parentId || !owner)) {
        throw badRequest('model_choice_invalid', 'Colab Open-LLM (pi-colab-llm, public-data-only) is blocked for child and non-owner sessions');
      }
      if (['pi-local', 'local', 'ollama-local', 'ollama', 'lmstudio'].includes(requestedTarget.provider)) {
        throw badRequest('model_choice_invalid', 'Mac mini local LLM routes are retired');
      }
      if (requestedTarget.provider === 'dsh-refuseless') {
        throw badRequest('model_choice_invalid', 'Refuseless on DSH is retired; use pi-refuseless (DS1214 Abliterated)');
      }
      const isRefuselessTarget = requestedTarget.provider === 'pi-refuseless';
      const existingConfidential = Boolean(existing.labels?.['laa.confidential'] === '1' || existing.labels?.['laa.confidential'] === true);
      if (isRefuselessTarget && (existing.parentId || !owner || existingConfidential)) {
        throw badRequest('model_choice_invalid', 'uncensored routes (refuseless) are blocked for child, non-owner, and confidential sessions');
      }
      if (requestedTarget.provider === 'pi-opencode-go'
        && ['deepseek-v4.1-flash-fast', 'muse-ember-1.1'].includes(requestedTarget.model)
        && (existing.parentId || !owner || existingConfidential)) {
        throw badRequest('model_choice_invalid', 'DS1214 Fast and Ember 1.1 on pi-opencode-go require an explicit non-confidential owner Session');
      }
      if (((requestedTarget.provider === 'pi-opengateway' && ['deepseek/deepseek-v4.1-flash-santa', 'deepseek/deepseek-v4.1-flash-eco'].includes(requestedTarget.model))
        || (requestedTarget.provider === 'pi-deepinfra' && requestedTarget.model === 'deepseek-ai/DeepSeek-V4.1-Flash-1214')
        || (requestedTarget.provider === 'pi-fireworks' && ['accounts/fireworks/routers/deepseek-v4p1-flash-1214-ultrafast', 'accounts/fireworks/models/deepseek-v4p1-flash-1214'].includes(requestedTarget.model)))
        && ((existing.parentId && existingConfidential) || (!owner && requestedTarget.effort !== 'high'))) {
        throw badRequest('model_choice_invalid', 'OpenGateway/ZDR DS1214 requires a High parent, manual pick or an attached public worker');
      }
      let target = requestedTarget;
      const currentProvider = existing.observed?.provider ?? existing.requested?.provider;
      const isColabTarget = target.provider === 'pi-colab-llm';
      if (target.provider !== currentProvider) {
        if (Object.keys(body).some((key) => !['provider', 'model', 'effort'].includes(key))) {
          throw badRequest('payload_invalid', 'a provider change must be saved separately');
        }
        if (decisions?.hasOpen(existing)) throw conflict('pending_decision_requires_reply', 'answer the pending decision before switching provider');
        const releaseSwitchLock = switcher.acquire(id);
        try {
          if (typeof quotaGate === 'function' && !isColabTarget && !isRefuselessTarget) {
            const parent = existing.parentId ? sessionStore.get(existing.parentId) : null;
            const parentProvider = parent?.observed?.provider ?? parent?.requested?.provider ?? null;
            const parentAgentId = parent?.delegate?.sessionId ?? null;
            const role = existing.parentId ? 'child' : 'parent';
            const confidential = Boolean(existing.labels?.['laa.confidential'] === '1' || existing.labels?.['laa.confidential'] === true);
            const verdict = await quotaGate({
              profile: target.id,
              role,
              isChild: Boolean(existing.parentId),
              ...(confidential ? { confidential: true } : {}),
              ...(owner ? { manual: true } : {}),
              ...(parent && parentProvider && parentAgentId ? { parentProvider, parentAgentId } : {}),
            });
            if (verdict?.decision !== 'allow') {
              const catalog = choices();
              const allCandidates = [...(catalog.switchProfiles ?? []), ...(catalog.profiles ?? [])];
              const lookupTarget = (pid) => allCandidates.find((item) => item.id === pid && item.available !== false) ?? null;
              const allowedSub = target.provider !== 'pi-opengateway' && target.provider !== 'pi-deepinfra' && target.provider !== 'pi-fireworks' && verdict?.decision === 'substitute'
                && (
                  (!owner && !existing.parentId && verdict.reason === 'parent_astra_redirect_neon' && /^(?:pi-)?neon-/u.test(verdict.profile ?? ''))
                  || (!owner && verdict.reason === 'chatgpt_sub_exhausted' && /^(?:pi-)?neon-/u.test(verdict.profile ?? ''))
                  || ['google_route_pi_primary', 'pi_google_concurrency_cap', 'pi_google_exhausted', 'confidential_route_antigravity'].includes(verdict.reason)
                )
                && verdict.profile !== target.id;
              const subTarget = allowedSub ? lookupTarget(verdict.profile) : null;
              if (!subTarget) throw quotaBlockedError(verdict ?? { reason: 'invalid_verdict' });
              switchQuotaSubstitution = verdict.substitution ?? {
                requestedProfile: target.id,
                resolvedProfile: subTarget.id,
                provider: subTarget.provider,
                model: subTarget.model,
                effort: subTarget.effort,
                reason: verdict.reason ?? null,
                detail: verdict.detail ?? null,
                resetsAt: verdict.resetsAt ?? null,
              };
              target = subTarget;
              effectiveProvider = target.provider;
              effectiveModel = target.model;
              effectiveEffort = target.effort;
            }
          }
          if (target.provider !== currentProvider) {
            await initialInstruction(id);
            const switched = await switcher.switchProvider(id, target, {
              owner,
              requestedTarget,
              quotaSubstitution: switchQuotaSubstitution,
              presetSpec: switchPresetSpec,
              lockHeld: true,
            });
            invalidateSync();
            return { session: switched };
          }
        } finally {
          releaseSwitchLock();
        }
      }
      if (switchQuotaSubstitution) {
        sessionStore.update(id, (row) => { row.quotaSubstitution = switchQuotaSubstitution; return []; });
      }
    }
    // The model goes first: an effort sent with it is the new model's option.
    if (effectiveModel !== undefined) {
      if (!daemon || typeof existing.delegate?.sessionId !== 'string') {
        throw new BridgeError(409, 'model_unsupported', 'the model can only be changed for a Paseo session');
      }
      if (existing.stopRequestedAt || ['stopped', 'stop_unconfirmed'].includes(existing.phase)) {
        throw conflict('session_stopped', 'the session is stopped; change the model after it is running again');
      }
      if (daemon.continuationSource) await daemon.continuationSource(existing.delegate.sessionId, { requireWorkspace: false, relatedIds: (existing.delegateHistory ?? []).map((entry) => entry.sessionId) });
      // The provider's read-back inside setModel is the proof it applied.
      const status = await daemon.setModel(existing.delegate.sessionId, effectiveModel);
      applyObservation(id, status);
      // The request stays as it was made (README: the requested model is never
      // rewritten); the owner's later choice is kept beside it, so the detail
      // compares the observation with what the owner last asked for.
      sessionStore.update(id, (row) => {
        row.ownerChanged = { ...(row.ownerChanged ?? {}), ...(effectiveProvider ? { provider: effectiveProvider } : {}), model: effectiveModel };
        if (switchPresetSpec?.id) row.preset = switchPresetSpec.id;
        else if (body.provider !== undefined) delete row.preset;
        // The switch the owner asked for is not a provider's own fallback.
        row.modelLog = markOwnerChange(row.modelLog, effectiveModel);
        return [];
      });
    }
    if (effectiveEffort !== undefined) {
      assertMaxEffortAllowed(effectiveEffort, effectiveProvider ?? existing.observed?.provider ?? existing.requested?.provider ?? null);
      if (!daemon || typeof existing.delegate?.sessionId !== 'string') {
        throw new BridgeError(409, 'effort_unsupported', 'effort can only be changed for a Paseo session');
      }
      if (existing.stopRequestedAt || ['stopped', 'stop_unconfirmed'].includes(existing.phase)) {
        throw conflict('session_stopped', 'the session is stopped; change effort after it is running again');
      }
      // Do it before any local field so a refused provider change cannot leave
      // a half-applied PATCH. The read-back inside setThinking is the proof.
      const status = await daemon.setThinking(existing.delegate.sessionId, effectiveEffort);
      applyObservation(id, status);
      sessionStore.update(id, (row) => {
        row.ownerChanged = { ...(row.ownerChanged ?? {}), effort: effectiveEffort };
        return [];
      });
    }
    if (fast !== undefined) {
      if (!daemon || typeof existing.delegate?.sessionId !== 'string') {
        throw new BridgeError(409, 'fast_unsupported', 'Fast can only be changed for a Paseo session');
      }
      if (existing.stopRequestedAt || ['stopped', 'stop_unconfirmed'].includes(existing.phase)) {
        throw conflict('session_stopped', 'the session is stopped; change Fast after it is running again');
      }
      // The provider's own read-back inside setFast is the proof it applied.
      const status = await daemon.setFast(existing.delegate.sessionId, fast);
      applyObservation(id, status);
    }
    // Unconditional pin invariant:
    // 1) Automated (non-owner) callers may NEVER unpin or archive a pinned session
    //    (even if they send `unpinForArchive: true`).
    // 2) Plain `{ archived: true }` or `{ archived: true, favorite: false }` on a
    //    pinned session (or tree containing one) is rejected.
    // 3) An explicit owner-confirmed `{ archived: true, unpinForArchive: true }`
    //    atomically verifies not-running, unpins the tree, and archives it.
    if (unpinForArchive && !owner) {
      throw conflict('session_pinned', 'automated callers cannot unpin or archive a pinned session');
    }
    if (favorite === false && !owner && (existing.favorite === true || isPinnedLabel(existing.labels))) {
      throw conflict('session_pinned', 'automated callers cannot unpin a pinned session');
    }
    const allRows = sessionStore.all();
    const { pinnedWorkspaceIds, pinnedAgentIds } = collectPinnedSets(allRows);
    const archiving = archived !== undefined && Boolean(existing.archivedAt || existing.daemonArchivedAt) !== archived;
    const tree = archived === true ? sessionTree(existing) : [existing];
    const ownerConfirmedUnpinArchive = owner === true && archived === true && unpinForArchive === true;
    const treeIds = new Set(tree.map((row) => row.id));
    const { pinnedWorkspaceIds: otherPinnedWorkspaceIds, pinnedAgentIds: otherPinnedAgentIds } = ownerConfirmedUnpinArchive
      ? collectPinnedSets(allRows.filter((row) => !treeIds.has(row.id)))
      : { pinnedWorkspaceIds, pinnedAgentIds };
    if (archived === true && !ownerConfirmedUnpinArchive) {
      if (existing.favorite === true || isPinnedLabel(existing.labels) || hasPinnedInTree(tree, { pinnedWorkspaceIds, pinnedAgentIds })) {
        throw conflict('session_pinned', 'a pinned session in this tree cannot be archived; unpin it explicitly first');
      }
    }
    if (archiving && archived && !owner && tree.some((row) => !row.archivedAt && !row.daemonArchivedAt && !row.daemonDeletedAt
      && (isSessionBusy(row) || row.paused || row.pausedAt || row.stopRequestedAt || ['paused', 'stop_unconfirmed'].includes(row.phase)
        || decisions?.hasOpen?.(row)))) {
      throw conflict('session_running', 'a Session or child is active, held, or waiting for a decision');
    }
    if (ownerConfirmedUnpinArchive) {
      if (tree.some((row) => row.workspaceId && otherPinnedWorkspaceIds.has(row.workspaceId))) {
        throw conflict('session_pinned', 'another pinned session outside this tree shares the workspace');
      }
    }
    // A workspace's pin is where Paseo keeps the same choice. Sessions in the
    // home workspace, and a daemon that is not connected, keep the Bridge-only
    // behaviour they had; we also mirror `laa.pinned` onto the Work agent itself
    // so home-workspace pins are enforced inside the Work engine too.
    const mirror = !ownerConfirmedUnpinArchive && favorite !== undefined && Boolean(existing.favorite) !== favorite
      && existing.workspaceId && existing.workspaceId !== HOME_WORKSPACE_ID ? favorite : null;
    if (archiving && daemon) {
      if (archived) {
        const delegateIds = tree.map((row) => row.delegate?.sessionId).filter(Boolean);
        await daemon.archive(delegateIds, {
          protectedWorkspaceIds: otherPinnedWorkspaceIds,
          protectedAgentIds: otherPinnedAgentIds,
          ...(ownerConfirmedUnpinArchive ? { allowUnpinAgentIds: new Set(delegateIds) } : {}),
        });
      } else if (existing.daemonArchivedAt) {
        await daemon.unarchive(existing.delegate.sessionId);
      }
    }
    const clearPinForArchive = (current) => {
      const events = [];
      if (current.favorite === true) {
        current.favorite = false;
        events.push({ type: 'session.favorite', payload: { favorite: false } });
      }
      if (current.labels && Object.prototype.hasOwnProperty.call(current.labels, PIN_LABEL)) {
        const nextLabels = { ...current.labels };
        delete nextLabels[PIN_LABEL];
        current.labels = nextLabels;
      }
      return events;
    };
    const setArchived = (current) => {
      const events = ownerConfirmedUnpinArchive ? clearPinForArchive(current) : [];
      if (Boolean(current.archivedAt || current.daemonArchivedAt) === archived) return events;
      current.archivedAt = archived ? new Date(now()).toISOString() : null;
      if (!archived) current.daemonArchivedAt = null;
      events.push({ type: 'session.archived', payload: { archived } });
      return events;
    };
    if (archiving) for (const row of tree.slice(1)) sessionStore.update(row.id, setArchived);
    const updated = sessionStore.update(id, (current) => {
      const events = [];
      if (!ownerConfirmedUnpinArchive && favorite !== undefined && Boolean(current.favorite) !== favorite) {
        current.favorite = favorite;
        events.push({ type: 'session.favorite', payload: { favorite } });
      }
      if (archiving) events.push(...setArchived(current));
      if (name !== undefined && (current.name !== name || current.nameSource !== nameSource)) {
        current.name = name;
        current.nameSource = nameSource;
        events.push({ type: 'session.renamed', payload: { name, nameSource } });
      }
      if (hasDotsUsage && JSON.stringify(current.dotsUsage ?? null) !== JSON.stringify(nextDotsUsage)) {
        current.dotsUsage = nextDotsUsage;
        events.push({
          type: 'session.dots',
          payload: {
            status: nextDotsUsage?.status ?? 'unused',
            waveId: nextDotsUsage?.waveId ?? null,
            tier: nextDotsUsage?.tier ?? null,
            subagents: nextDotsUsage?.subagents ?? null,
          },
        });
      }
      return events;
    });
    if (mirror !== null && daemon) {
      try {
        await daemon.setWorkspacePinned(existing.workspaceId, mirror);
      } catch {
        // The list must not claim a pin Paseo refused: put the row back.
        sessionStore.update(id, (row) => {
          if (Boolean(row.favorite) !== mirror) return [];
          row.favorite = !mirror;
          return [{ type: 'session.favorite', payload: { favorite: !mirror } }];
        });
        throw new BridgeError(503, 'paseo_unavailable', 'Paseo could not record the pin', { retryable: true });
      }
    }
    invalidateSync();
    if (!ownerConfirmedUnpinArchive && favorite !== undefined && Boolean(existing.favorite) !== favorite && daemon && typeof daemon.setAgentPinned === 'function' && existing.delegate?.sessionId) {
      await daemon.setAgentPinned(existing.delegate.sessionId, favorite).catch(() => {});
    }
    return { session: updated?.record ?? requireSession(id) };
  }

  async function interruptSession(id, { protectDecision = false } = {}) {
    switcher.assertUnlocked(id);
    const record = protectDecision ? requireFollowUpTarget(id) : requireSession(id);
    if (!daemon && typeof adapter?.interrupt !== 'function') {
      throw new BridgeError(503, 'paseo_unavailable', 'Paseo interruption is unavailable');
    }
    const result = daemon
      ? await daemon.stop(record.delegate.sessionId, { protectDecision })
      : await adapter.interrupt({ requestId: record.delegate.requestId, protectDecision });
    const dropped = Array.isArray(result?.dropped) ? result.dropped : [];
    const updated = sessionStore.update(id, (current) => {
      current.daemonStatus = result?.daemonStatus ?? current.daemonStatus;
      current.phase = 'awaiting_review';
      current.waiting = null;
      current.queued = 0;
      return [{
        type: 'session.interrupted',
        payload: {
          daemonStatus: current.daemonStatus,
          ...(dropped.length ? { dropped: dropped.map((item) => ({ messageId: item?.messageId ?? null, owner: item?.owner === true })) } : {}),
        },
      }];
    });
    observations.delete(id);
    invalidateSync();
    return { session: dropped.length ? { ...updated.record, dropped } : updated.record, dropped };
  }

  async function stopSession(id) {
    switcher.assertUnlocked(id);
    const record = requireSession(id);
    let result;
    try {
      result = record.source === 'paseo' && daemon ? await daemon.stop(record.delegate.sessionId) : await adapter.stop({ requestId: record.delegate.requestId });
    } catch (err) {
      if (err instanceof BridgeError && err.code === 'stop_unconfirmed') {
        sessionStore.update(id, (current) => {
          current.stopRequestedAt ??= new Date(now()).toISOString();
          if (current.phase === 'stop_unconfirmed') return [];
          current.phase = 'stop_unconfirmed';
          return [{ type: 'session.stop_unconfirmed', payload: { daemonStatus: current.daemonStatus } }];
        });
        invalidateSync();
      }
      throw err;
    }
    const updated = sessionStore.update(id, (current) => {
      current.stopRequestedAt ??= new Date(now()).toISOString();
      current.daemonStatus = result.daemonStatus ?? current.daemonStatus;
      if (current.phase === 'stopped') return [];
      current.phase = 'stopped';
      return [{ type: 'session.stopped', payload: { daemonStatus: current.daemonStatus } }];
    });
    invalidateSync();
    return { session: updated?.record ?? requireSession(id) };
  }

  // laa-personal-agent refuses `send` after a stop (`session_stopped`) and has
  // no resume operation, so a resume is a successor session through the same
  // create path: same profile, same workspace, linked by resumedFrom. Nothing
  // about a stopped agent is modified or restarted behind the wrapper's back.
  async function resumeSession({ id, body = {}, key, deviceId, owner = false }) {
    switcher.assertUnlocked(id);
    const original = requireSession(id);
    const unavailable = unavailableTarget(original);
    if (unavailable) throw unavailable;
    if (original.phase === 'stop_unconfirmed') {
      throw conflict('stop_unconfirmed', 'the earlier stop is not confirmed; reconcile before resuming');
    }
    if (original.phase !== 'stopped') {
      throw conflict('session_not_stopped', 'only a stopped session can be resumed');
    }
    const message = asText(body.message ?? body.prompt, 'message', { verbatim: true });
    const profile = body.profile === undefined || body.profile === null ? original.profile : parseProfile(body.profile);
    if (profile !== original.profile) {
      throw badRequest('model_change_rejected', 'resume must keep the original profile; create a new session to change it');
    }
    const requestId = body.requestId === undefined || body.requestId === null
      ? `resume-${original.id}-${sha(key ?? '').slice(0, 16)}`
      : parseRequestId(body.requestId);
    // A resume is a new attempt and needs its own identity; reusing the
    // original requestId would resolve back to the stopped session itself.
    if (requestId === original.requestId) {
      throw conflict('request_id_conflict', 'resume needs its own requestId');
    }

    const result = await createSession({
      deviceId,
      owner,
      resumedFrom: original.id,
      body: {
        requestId,
        profile,
        prompt: message,
        workspaceId: original.workspaceId,
        projectId: original.projectId,
        parentId: original.parentId,
        name: original.name,
        mode: MODES.has(original.mode) ? original.mode : 'default',
        fast: original.fast === true,
        ...(original.persistent ? { persistent: true } : {}),
      },
    });

    const successorId = result.session.id;
    if (original.resumedTo !== successorId) {
      sessionStore.update(id, (current) => {
        if (current.resumedTo === successorId) return [];
        current.resumedTo = successorId;
        return [{ type: 'session.resumed', payload: { successorId } }];
      });
    }
    return { session: sessionStore.get(successorId) ?? result.session, created: result.created, resumedFrom: id };
  }

  // The app's long-poll: hold the request until this session's journal grows,
  // and hand the page back as soon as it does. A pass costs one read of the
  // journal, and the delegation path is read once per poll interval instead of
  // once per pass, because a journal write is already the change that read
  // would have found.
  //
  // Resolves with why it stopped: `journal` when this process wrote the
  // session's record, `timeout` when the poll interval ran out, `closed` when
  // the client went away. A write from another process is not announced; the
  // timeout still covers it.
  function journalChanged(id, timeoutMs, res) {
    if (!(timeoutMs > 0)) return Promise.resolve('timeout');
    return new Promise((resolve) => {
      let finished = false;
      let timer = null;
      const onClose = () => finish('closed');
      const finish = (reason) => {
        if (finished) return;
        finished = true;
        clearTimeout(timer);
        unsubscribe();
        res?.off?.('close', onClose);
        resolve(reason);
      };
      const unsubscribe = sessionStore.subscribe((tag) => {
        // A directory sync may touch any session; a record write names one.
        if (tag === null || tag === id) finish('journal');
      });
      timer = setTimeout(() => finish('timeout'), timeoutMs);
      timer.unref?.();
      res?.once?.('close', onClose);
    });
  }

  async function readEventPage({ id, cursor, afterSeq, limit, wait, res }) {
    const first = sessionStore.eventPage(id, { afterSeq: 0, limit: 0 });
    if (!first) throw notFound('session not found');
    const record = first.record;
    const gapDetails = {
      oldestSeq: first.oldestSeq,
      headSeq: first.headSeq,
      cursor: eventCursor(id, first.headSeq),
    };
    let startSeq;
    try {
      startSeq = cursor === null || cursor === undefined
        ? parseAfterSeq(afterSeq)
        : parseEventCursor(cursor, { sessionId: id, now: now(), retentionMs });
    } catch (err) {
      if (err instanceof BridgeError && err.status === 410) {
        throw new BridgeError(410, err.code, err.message, { details: gapDetails });
      }
      throw err;
    }
    if (startSeq < first.oldestSeq - 1) {
      throw new BridgeError(
        410,
        'event_history_gap',
        'the journal no longer covers this cursor; re-read the session and its artifacts',
        { details: gapDetails },
      );
    }
    const pageLimit = parseEventLimit(limit);
    const waitSeconds = parseWait(wait);
    const deadline = Date.now() + waitSeconds * 1000;
    let resync = null;
    const closed = () => Boolean(res?.destroyed || res?.writableEnded);
    // Whether this pass may skip its look at the delegation path because the
    // wake-up was a journal write: that write is what the look would report.
    let journalFresh = false;
    let pass = 0;

    for (;;) {
      if (!journalFresh) {
        // Reuse the fresh observationTtlMs cache on the initial pass (often right after
        // GET /v1/sessions/:id) and force-observe on subsequent long-poll wakeups.
        const observation = await observe(id, { force: pass > 0 });
        if (!observation.available) resync = observation.code ?? 'delegation_unavailable';
      }
      pass += 1;
      journalFresh = false;
      const page = sessionStore.readEvents(id, { afterSeq: startSeq, limit: pageLimit });
      // A down delegation path cannot produce new events; waiting would only
      // repeat the same failure. Hand back what the journal has and let the
      // client resync.
      if (page.items.length > 0 || waitSeconds === 0 || resync !== null) {
        return { record: record.id, page, startSeq, resync };
      }
      if (closed() || Date.now() >= deadline) {
        return { record: record.id, page, startSeq, resync };
      }
      // Keep back enough time for the last look, so the reply lands inside the
      // client's wait instead of after an observation it must abandon.
      const remaining = deadline - Date.now();
      if (remaining <= observeReserveMs) {
        return { record: record.id, page, startSeq, resync };
      }
      const woke = await journalChanged(id, Math.min(pollMs, remaining - observeReserveMs), res);
      if (woke === 'closed') {
        return { record: record.id, page, startSeq, resync };
      }
      journalFresh = woke === 'journal';
    }
  }

  async function listArtifacts(id) {
    const record = requireSession(id);
    const observation = await observe(id, { force: true });
    const current = sessionStore.get(id) ?? record;
    const events = sessionStore.allEvents(id);
    const logText = events
      .map((event) => JSON.stringify({ seq: event.seq, type: event.type, version: event.version, occurredAt: event.occurredAt, payload: event.payload }))
      .join('\n');
    const items = [
      artifact(`${id}.log`, `${id}.events.jsonl`, 'log', logText === '' ? '' : `${logText}\n`, events.at(-1)?.occurredAt ?? current.updatedAt),
    ];
    if (observation.available) {
      const status = observation.status ?? {};
      if (typeof status.result?.text === 'string' && status.result.text !== '') {
        items.push(artifact(`${id}.result`, `${id}.result.md`, 'message', status.result.text, current.observedAt));
      }
      if (Array.isArray(status.pending) && status.pending.length > 0) {
        items.push(artifact(`${id}.pending`, `${id}.pending.json`, 'decision', `${JSON.stringify(status.pending, null, 2)}\n`, current.observedAt));
      }
    } else {
      items.push({
        id: `${id}.result`,
        name: `${id}.result.md`,
        type: 'message',
        size: null,
        truncated: false,
        content: null,
        available: false,
        reason: observation.code ?? 'delegation_unavailable',
        updatedAt: null,
      });
    }
    return { items };
  }

  // --- observation ---------------------------------------------------------

  async function observe(id, { force = false, flush = true } = {}) {
    if (switcher.isBusy(id)) return { available: false, code: 'model_switch_pending' };
    const cached = observations.get(id);
    if (!force && cached && Date.now() - cached.at < observationTtlMs) return cached.result;
    const existingFlight = observeInFlight.get(id);
    if (existingFlight) return existingFlight;
    const record = sessionStore.get(id);
    if (!record) return { available: false, code: 'session_not_found' };

    const flight = (async () => {
      let status;
      try {
        status = daemon ? await daemon.status(record.delegate.sessionId) : await adapter.status({ requestId: record.delegate.requestId });
      } catch (err) {
        const result = { available: false, code: err instanceof BridgeError ? err.code : 'delegation_failed' };
        observations.set(id, { at: Date.now(), result });
        return result;
      }

      if (switcher.isBusy(id) || sessionStore.get(id)?.delegate.sessionId !== record.delegate.sessionId) {
        return { available: false, code: 'model_switch_pending' };
      }
      const observedAt = applyObservation(id, status);
      const result = { available: true, status, observedAt };
      observations.set(id, { at: Date.now(), result });
      return result;
    })().finally(() => {
      if (observeInFlight.get(id) === flight) observeInFlight.delete(id);
    });
    observeInFlight.set(id, flight);
    const result = await flight;
    // A turn that just ended releases the owner's held follow-up now, on the
    // read the app is already making, instead of on the next timer tick. The
    // guard inside flushQueue keeps a nested read from draining twice.
    const ready = result.available ? sessionReadiness(result.status) : null;
    if (flush && result.available && queuedSessions.has(id) && (ready === 'ready' || ready === 'waiting')) {
      void flushQueue(id).catch(() => {});
    }
    return result;
  }

  function applyObservation(id, status) {
    const pending = summarizePending(status.pending);
    const result = summarizeResult(status.result);
    const stored = sessionStore.get(id);
    const phase = stored?.stopRequestedAt ? stored.phase : mapPhase(status);
    const observedAt = new Date(now()).toISOString();
    const updated = sessionStore.update(id, (record) => {
      const events = [];
      if (status.modelCheck) record.modelCheck = status.modelCheck;
      if (status.modelCheck?.observed) {
        record.observed = status.modelCheck.observed;
        record.runtimeVerified = status.modelCheck.runtimeVerified === true;
        const prevLog = record.modelLog;
        const obs = status.modelCheck.observed;
        const shouldFold = shouldFoldSessionModelLog({
          prevLog,
          observed: obs,
          previousPhase: record.phase,
          effectivePhase: phase,
          daemonStatus: status.daemonStatus,
          archived: record.archivedAt != null || record.daemonArchivedAt != null,
          updatedAt: status.updatedAt,
          nowMs: now(),
        });
        if (shouldFold) record.modelLog = foldModelLog(prevLog, obs, observedAt);
      }
      if (status.daemonStatus) record.daemonStatus = status.daemonStatus;
      if (Object.hasOwn(status, 'waiting')) record.waiting = status.waiting ?? null;
      if (Object.hasOwn(status, 'queued')) record.queued = Number.isInteger(status.queued) && status.queued > 0 ? status.queued : 0;
      if (typeof status.harness === 'string') record.harness = status.harness;
      if (typeof status.account === 'string' && status.account) record.account = status.account;
      if (Object.hasOwn(status, 'supersededBy')) record.supersededBy = nonEmptyString(status.supersededBy);
      if (Object.hasOwn(status, 'successorOf')) record.successorOf = nonEmptyString(status.successorOf);
      if (Object.hasOwn(status, 'lastErrorCode')) record.lastErrorCode = nonEmptyString(status.lastErrorCode);
      if (typeof status.permissionLevel === 'number') record.permissionLevel = status.permissionLevel;
      // A successful observation that does not report the provider toggle
      // clears the remembered value: "unknown now" must not stay "was on".
      // Sources that never report features (no key) and failed observations
      // leave it alone.
      if (Object.hasOwn(status, 'features')) {
        record.observedFast = fastValue(status.features);
        if (persistentValue(status.features)) record.persistent = true;
        // A read without a feature list (null) keeps the last confirmed answer.
        if (Array.isArray(status.features)) record.fastAvailable = fastAvailable(status.features);
      }
      // The list row and the detail header must show one name. Paseo names the
      // workspace from the request, so the single root agent in a workspace
      // takes that title; an agent that renamed itself (HQ PASEO-HERMES.md) or
      // the owner's own name wins. syncDaemon applies the same rule.
      const title = typeof status.title === 'string' ? status.title.trim() : '';
      const freshWorkspaceTitle = typeof status.workspaceTitle === 'string' ? status.workspaceTitle.trim() : '';
      // A workspace lookup that failed says nothing about the name. Keep the
      // last confirmed title instead of reverting to the agent's long prompt;
      // only a successful, non-empty read replaces it.
      if (freshWorkspaceTitle !== '') record.workspaceTitle = freshWorkspaceTitle;
      const workspaceTitle = freshWorkspaceTitle || record.workspaceTitle || '';
      const renamed = record.sentTitle !== undefined && record.sentTitle !== title;
      const useWorkspaceTitle = record.nameSource !== 'owner'
        && record.parentId == null
        && record.workspaceRootCount === 1
        && workspaceTitle !== ''
        && !renamed && !isNamedTitle(title);
      const nextName = useWorkspaceTitle ? workspaceTitle : title;
      if (nextName !== '' && nextName !== record.name && record.nameSource !== 'owner') {
        record.name = nextName.length > MAX_NAME_LENGTH ? [...nextName].slice(0, MAX_NAME_LENGTH).join('') : nextName;
        record.nameSource = 'agent';
        events.push({ type: 'session.renamed', payload: { name: record.name, nameSource: 'agent' } });
      }
      if (status.stopRequestedAt) record.stopRequestedAt = new Date(status.stopRequestedAt).toISOString();
      if (phase !== record.phase) {
        events.push({ type: 'session.phase', payload: { phase, previous: record.phase, daemonStatus: record.daemonStatus } });
        record.phase = phase;
      }
      if (pendingChanged(record.pending, pending)) {
        events.push({ type: 'session.pending', payload: { count: pending.count, kinds: pending.kinds } });
        record.pending = pending;
      }
      if (result && result.key !== record.result?.key) {
        events.push({ type: 'session.result', payload: { messageId: result.messageId, timestamp: result.timestamp, chars: result.chars, textHash: result.textHash } });
        record.result = result;
      }
      if (status.updatedAt) record.sourceUpdatedAt = status.updatedAt;
      record.observedAt = observedAt;
      return events;
    }, { skipIfUnchanged: true, touchUpdatedAt: false });
    if (updated?.events?.length) invalidateSync();
    return observedAt;
  }

  // `seqs` carries the journal positions already read for this request (see
  // `views`). Without it a single row reads the store once; a row must never
  // parse the whole 2.4 MB document twice, and a list must not do it per row.
  function view(record, seqs = null, successorLookup = null) {
    // Cursor helpers stay in one place: the route module parses what the
    // service issues.
    const seq = (seqs ?? sessionStore.seqInfo([record.id])).get(record.id)
      ?? { lastSeq: 0, oldestSeq: 1 };
    const lastSeq = seq.lastSeq;
    // The Work engine stores the subscription key even on Pi. Older sessions
    // have no harness. Prefer the current route over the launch provider and
    // leave the stored request and observations intact.
    const harness = typeof record.harness === 'string' ? record.harness.trim() || null : null;
    const claudeMax = (harness || record.observed?.provider || record.requested?.provider) === 'claude';
    const needsSuccessorCheck = Boolean(
      forwardSupersededBy(record) || reverseSuccessorOf(record) || isUsageLimitErrorRecord(record),
    );
    const resolvedSuccessorId = needsSuccessorCheck
      ? ((successorLookup ?? buildSuccessorLookup(sessionStore.all())).get(record.id) ?? null)
      : null;
    return {
      id: record.id,
      name: record.name,
      nameSource: record.nameSource ?? 'default',
      requestId: record.requestId,
      parentId: record.parentId ?? null,
      projectId: record.projectId ?? null,
      workspaceId: record.workspaceId,
      cwd: record.cwd,
      profile: record.profile,
      mode: MODES.has(record.mode) ? record.mode : 'default',
      fast: record.fast === true,
      ...(record.persistent ? { persistent: true } : {}),
      ...(record.labels?.['laa.confidential'] === '1' || record.labels?.['laa.confidential'] === true || record.confidential === true ? { confidential: true } : {}),
      favorite: record.favorite === true,
      archivedAt: record.archivedAt ?? record.daemonArchivedAt ?? null,
      worktree: isWorktree(record),
      instructionVersion: record.instructionVersion ?? null,
      instructionHash: record.instructionHash ?? null,
      instructionsApplied: record.instructionsApplied === true,
      requested: record.requested,
      observed: record.observed ?? null,
      // What the owner changed after the start ({model?, effort?}); null when
      // nothing was. `requested` keeps the original request.
      ownerChanged: record.ownerChanged ?? null,
      modelCheck: record.modelCheck ?? null,
      // The last model change the Bridge itself saw ({from, to, seenAt,
      // byOwner}); null when it has seen none.
      modelChange: lastModelChange(record.modelLog),
      runtimeVerified: record.runtimeVerified === true,
      // Only the provider's own toggle value is exposed; the Bridge's request
      // (`fast`) is not proof that Fast is on now.
      observedFast: typeof record.observedFast === 'boolean' ? record.observedFast : null,
      harness: claudeMax ? 'pi' : harness,
      // The subscription account chosen at Session start (e.g. Antigravity ultra/sub2-4).
      account: typeof record.account === 'string' ? record.account : null,
      dotsStatus: dotsStatusOf(record),
      dotsUsage: normalizeDotsUsage(record),
      // Offered only when the daemon advertises the operation and this session
      // runs through the daemon (the delegation adapter cannot change effort).
      capabilities: {
        effort: !record.persistent && daemon !== null && typeof record.delegate?.sessionId === 'string'
          && daemon.capabilities?.().effortUpdate === true,
        // The provider must have said it has a Fast setting; a session without
        // one is offered no switch rather than a 409 on tap.
        fast: !claudeMax && !record.persistent && daemon !== null && typeof record.delegate?.sessionId === 'string' && record.fastAvailable === true,
        // Same-provider and continuation capabilities are advertised separately.
        model: !record.persistent && daemon !== null && typeof record.delegate?.sessionId === 'string'
          && daemon.capabilities?.().modelUpdate === true,
        // A continuation starts without approval prompts; a session that asks first is not offered one.
        providerSwitch: daemon !== null && typeof record.delegate?.sessionId === 'string'
          && typeof daemon.startContinuation === 'function'
          && actsFreely(record),
      },
      modelSwitch: record.modelSwitch ? { phase: record.modelSwitch.phase, target: record.modelSwitch.target } : null,
      phase: record.phase,
      daemonStatus: record.daemonStatus ?? null,
      waiting: record.waiting ?? null,
      queued: Number.isInteger(record.queued) && record.queued > 0 ? record.queued : 0,
      readiness: sessionReadiness(record),
      ...(Array.isArray(record.dropped) ? { dropped: record.dropped } : {}),
      version: record.version,
      delegateSessionId: record.delegate?.sessionId ?? null,
      ...(resolvedSuccessorId ? { supersededBy: resolvedSuccessorId } : {}),
      resumedFrom: record.resumedFrom ?? null,
      resumedTo: record.resumedTo ?? null,
      pending: record.pending ?? null,
      // Follow-ups the owner has already sent that wait for the running turn to
      // end. The app shows them as 順番待ち so an accepted message never looks
      // lost while it is held.
      queue: queueView(record),
      // Recently delivered follow-up message IDs so clients can deterministically
      // confirm acceptance via read-only GET after a transport drop.
      recentSentMessageIds: sentMessageIds(record),
      result: record.result ?? null,
      stopRequestedAt: record.stopRequestedAt ?? null,
      createdAt: record.createdAt,
      updatedAt: record.sourceUpdatedAt ?? record.updatedAt,
      observedAt: record.observedAt ?? null,
      events: {
        lastSeq,
        oldestSeq: seq.oldestSeq,
        cursor: encodeEventCursor({ sessionId: record.id, seq: lastSeq, now: now() }),
      },
    };
  }

  // A page of rows with one journal read for all of them: the list cost no
  // longer grows with the row count's file parses.
  function views(records) {
    if (records.length === 0) return [];
    const seqs = sessionStore.seqInfo(records.map((record) => record.id));
    const successorLookup = buildSuccessorLookup(sessionStore.all());
    return records.map((record) => view(record, seqs, successorLookup));
  }

  // The route module owns the HTTP shape; the cursor stays opaque and is
  // always issued by this service so its retention window matches the journal.
  function eventCursor(id, seq) {
    return encodeEventCursor({ sessionId: id, seq, now: now() });
  }

  return {
    createSession,
    syncDaemon,
    invalidateSync,
    decision,
    reply,
    quickReply: ({ id, body }) => quickReply({ id, body, decision, reply }),
    listSessions,
    visibleRecords,
    getSession,
    conversation,
    initialInstruction,
    image: (id, imageID) => { requireSession(id); return images.read(id, imageID); },
    // A file this session's own conversation names on this Mac, inside the
    // owner-file boundary (owner-files.mjs). A path the conversation never
    // wrote, or one outside the boundary, reads as not found: the route is
    // for opening what a reply showed, not for browsing the Mac.
    file: async (id, path) => {
      const record = requireSession(id);
      if (typeof path !== 'string' || path.length < 2 || !path.startsWith('/')) throw notFound('file not found');
      const { items } = await joinedHistory(record, history, sessionStore.file);
      const forms = [path, encodeURI(path)];
      const named = items.some((item) => {
        const texts = [item?.text, ...(Array.isArray(item?.localImages) ? item.localImages : [])];
        return texts.some((text) => typeof text === 'string' && forms.some((form) => text.includes(form)));
      });
      if (!named) throw notFound('file not found');
      const file = readOwner(path);
      if (!file) throw notFound('file not found');
      return { name: file.name, mimeType: file.mimeType, size: file.size, data: file.data.toString('base64') };
    },
    sendMessage,
    updateSession,
    stopSession,
    interruptSession,
    resumeSession,
    readEventPage,
    listArtifacts,
    eventCursor,
    observe,
    view,
    views,
    sessionIdFor,
    // The queue is drained by the service's own timer; these let a caller (or a
    // test) drain it at a known moment instead of waiting for a tick.
    flushQueue,
    flushQueues,
    withdrawQueued,
    close,
  };
}

// --- pure helpers ----------------------------------------------------------

const USAGE_LIMIT_ERROR_CODE = 'usage_limit';

// A meter-hit error row is hidden only when a successor took over. Older rows
// carry the same pointer in labels instead of the persisted fields.
function forwardSupersededBy(record) {
  return nonEmptyString(record?.supersededBy)
    ?? nonEmptyString(record?.labels?.['laa.superseded-by']);
}

function reverseSuccessorOf(record) {
  return nonEmptyString(record?.successorOf)
    ?? nonEmptyString(record?.labels?.['laa.usage-limit-successor-of'])
    ?? nonEmptyString(record?.labels?.['laa.successor-of']);
}

function recordReferenceIds(record) {
  const ids = [];
  const id = nonEmptyString(record?.id);
  if (id) ids.push(id);
  const delegateId = nonEmptyString(record?.delegate?.sessionId);
  if (delegateId && delegateId !== id) ids.push(delegateId);
  return ids;
}

export function isUsageLimitErrorRecord(record) {
  if (!record || record.phase !== 'error') return false;
  const code = nonEmptyString(record.lastErrorCode) ?? nonEmptyString(record.lastError?.code);
  return code === USAGE_LIMIT_ERROR_CODE;
}

export function buildSuccessorLookup(records) {
  const list = Array.isArray(records) ? records : [];
  const byReference = new Map();
  for (const record of list) {
    for (const ref of recordReferenceIds(record)) {
      if (!byReference.has(ref)) byReference.set(ref, record);
    }
  }
  const lookup = new Map();
  for (const record of list) {
    if (!record?.id) continue;
    const forward = forwardSupersededBy(record);
    if (!forward) continue;
    const target = byReference.get(forward);
    if (target && target.id !== record.id) {
      lookup.set(record.id, target.id);
    }
  }
  for (const record of list) {
    if (!record?.id) continue;
    const predecessorRef = reverseSuccessorOf(record);
    if (!predecessorRef) continue;
    const predecessor = byReference.get(predecessorRef);
    if (predecessor && predecessor.id !== record.id && !lookup.has(predecessor.id)) {
      lookup.set(predecessor.id, record.id);
    }
  }
  return lookup;
}

export function supersededErrorRecordIds(records, successorLookup = null) {
  const list = Array.isArray(records) ? records : [];
  const lookup = successorLookup ?? buildSuccessorLookup(list);
  const superseded = new Set();
  for (const record of list) {
    if (record?.id && isUsageLimitErrorRecord(record) && lookup.has(record.id)) {
      superseded.add(record.id);
    }
  }
  return superseded;
}

function hasSupersededAncestorRecord(record, supersededIds, byId) {
  if (!supersededIds || supersededIds.size === 0 || !record?.parentId) return false;
  const seen = new Set([record.id]);
  let parentId = record.parentId;
  while (parentId) {
    if (seen.has(parentId)) return false;
    seen.add(parentId);
    if (supersededIds.has(parentId)) return true;
    parentId = byId?.get(parentId)?.parentId ?? null;
  }
  return false;
}

// The owner's override wins: `instructions: null` or
// `applyProjectInstructions: false` starts the session without the project
// body. Any other inline text is refused rather than silently ignored, so the
// app cannot believe it edited the project when it only changed one run.
function parseApplyProjectInstructions(body) {
  if (body.instructions !== undefined && body.instructions !== null) {
    throw badRequest('payload_invalid', 'inline instructions are not accepted on create; PATCH the project or pass instructions: null to skip');
  }
  if (body.applyProjectInstructions !== undefined && typeof body.applyProjectInstructions !== 'boolean') {
    throw badRequest('payload_invalid', 'applyProjectInstructions must be a boolean');
  }
  return body.applyProjectInstructions !== false && body.instructions !== null;
}

// laa-personal-agent rejects a title longer than 200 UTF-8 bytes or one that is
// empty after its own normalisation (`title_invalid`), and the Bridge has no
// mapping for that code, so a long project name would surface as a 503. Apply
// the same normalisation (control, format and whitespace runs become one space)
// and cut on *grapheme* boundaries: cutting per code point would leave a lone
// combining mark ("か" + U+3099 losing its dakuten) or half of a ZWJ emoji.
const TITLE_SEGMENTER = new Intl.Segmenter('ja', { granularity: 'grapheme' });

export function sessionTitle(raw) {
  // A ZWJ (U+200D) is a format character but it *joins* one grapheme; replacing
  // it with a space would split an emoji before the cut. Every other control,
  // format and whitespace run becomes one space.
  const oneLine = raw
    .replace(/[\p{Cc}\s]+/gu, ' ')
    .replace(/\p{Cf}/gu, (character) => (character === '\u200D' ? character : ' '))
    .replace(/\s+/gu, ' ')
    .trim();
  if (oneLine === '') throw badRequest('payload_invalid', 'the session title is empty after removing control characters');
  let title = '';
  for (const { segment } of TITLE_SEGMENTER.segment(oneLine)) {
    if (Buffer.byteLength(title + segment, 'utf8') > TITLE_MAX_BYTES) break;
    title += segment;
  }
  // A single grapheme can be larger than the whole budget (a base character
  // with many combining marks). Truncating to nothing would hand the wrapper an
  // empty title, which it rejects as `title_invalid` and the Bridge cannot map,
  // so refuse the request here with a 400 instead of a 503.
  if (title === '') throw badRequest('payload_invalid', `the session title does not fit in ${TITLE_MAX_BYTES} bytes`);
  return title;
}

// One clearly delimited block, version and hash on the header line, then the
// owner's own request. The body is the project's shared text verbatim; it was
// refused at write time (or is refused above) if it could close the delimiter.
export function composePrompt(projectId, instructions, files, prompt) {
  const blocks = [];
  if (instructions) {
    const header = `<${INSTRUCTION_TAG} project="${projectId}" version="${instructions.version}" hash="${instructions.hash}">`;
    blocks.push(`${header}\n${instructions.body}\n</${INSTRUCTION_TAG}>`);
  }
  if (files.length > 0) {
    // Paths only: the agent reads what it needs, so large files never inflate the prompt.
    const lines = files.map((file) => `- ${file.name}: ${file.path}`).join('\n');
    blocks.push(`<${FILES_TAG} project="${projectId}">\nProject reference files. Read them as needed.\n${lines}\n</${FILES_TAG}>`);
  }
  blocks.push(`<user_request>\n${prompt}\n</user_request>`);
  return blocks.join('\n\n');
}

// The prompt's first line, short enough for a list row, until the agent renames
// the session after its first answer.
// Recognised requests get a local title. Other subjects keep the provisional
// title until the first-turn naming hook asks that conversation to name itself.
function isNamedTitle(title) { return /^(?:子｜)?[^｜\n]+｜[^｜\n]+/.test(title ?? ""); }

export function defaultName(prompt) {
  if (/レートリミット.*解除|全セッション.*完了|全会話.*(?:完了|引継)/s.test(prompt)) return '統括｜全会話の引継ぎと完了';
  if (/journal|日誌/i.test(prompt) && /手法/.test(prompt)) return 'Journal｜手法の研究・図解とTradingView受入';
  if (/Monet|モネット/i.test(prompt) && /無検閲/.test(prompt)) return 'LAAアプリ｜Monet（無検閲）の会話作成を修復';
  if (/studio|PR動画/i.test(prompt) && /X|参考|収集/.test(prompt)) return 'Studio｜Xの参考収集とPR動画';
  const line = prompt.split('\n').map((item) => item.replace(/[\p{Cc}\p{Cf}\s]+/gu, ' ').trim()).find(Boolean);
  if (!line) return null;
  const graphemes = [...TITLE_SEGMENTER.segment(line)].map((item) => item.segment);
  return graphemes.length > DEFAULT_NAME_GRAPHEMES ? `${graphemes.slice(0, DEFAULT_NAME_GRAPHEMES).join('')}…` : line;
}

// Scheduled runs: hq/harness/paseo_job.py labels each one `laa-cron=<slot>`,
// and whatever such a run starts belongs to it. They stay out of Work, its
// short numbers and its notices while the jobs themselves run on (owner,
// 2026-11-09). Agent id -> the slot.
export function routineAgents(agents) {
  const routines = new Map(agents.filter((a) => a.labels?.[ROUTINE_LABEL]).map((a) => [a.id, a.labels[ROUTINE_LABEL]]));
  for (let grew = true; grew;) {
    grew = false;
    for (const a of agents) {
      const slot = routines.get(a.labels?.['paseo.parent-agent-id']);
      if (slot === undefined || routines.has(a.id)) continue;
      routines.set(a.id, slot);
      grew = true;
    }
  }
  return routines;
}

// A session working in a git worktree that the Work engine made (Paseo's or LAA Work's).
const WORKTREE_ROOTS = ['/.paseo/worktrees/', '/.local/share/laa-work/worktrees/'];

export function isWorktree(record) {
  return typeof record.cwd === 'string' && WORKTREE_ROOTS.some((root) => record.cwd.includes(root));
}

function parseMode(raw) {
  // Bypass is always an explicit request (the app sends it as its default).
  if (raw === undefined || raw === null) return 'default';
  if (!MODES.has(raw)) throw badRequest('payload_invalid', 'mode must be "bypass" or "default"');
  return raw;
}

function parseFast(raw) {
  if (raw === undefined || raw === null) return false;
  return parseBoolean(raw, 'fast');
}

function parseBoolean(raw, field) {
  if (typeof raw !== 'boolean') throw badRequest('payload_invalid', `${field} must be a boolean`);
  return raw;
}

// A Paseo thinking option id (`low`…`max`). The daemon validates it against the
// provider; this only keeps an arbitrary string out of the daemon request.
function parseEffort(raw) {
  if (typeof raw !== 'string' || !/^[a-z0-9][a-z0-9-]{0,31}$/.test(raw)) {
    throw badRequest('payload_invalid', 'effort must be a thinking option id');
  }
  return raw;
}

// A provider model id, as the model table writes it ("claude-opus-5-5",
// "gpt-6.1-sol", or a route such as '["opencode-go","deepseek-v4.1-flash"]').
function parseModel(raw) {
  if (typeof raw !== 'string' || raw.length < 1 || raw.length > 200 || !/^[\x21-\x7e]+$/.test(raw)) {
    throw badRequest('payload_invalid', 'model must be a provider model id');
  }
  return raw;
}

function parseRequestId(raw) {
  if (typeof raw !== 'string' || !REQUEST_ID_PATTERN.test(raw.trim())) {
    throw badRequest('payload_invalid', 'requestId must be 1-200 of A-Z a-z 0-9 . _ : -');
  }
  return raw.trim();
}

function parseProfile(raw) {
  if (typeof raw !== 'string' || !PROFILE_PATTERN.test(raw.trim())) {
    throw badRequest('payload_invalid', 'profile must be a configured profile name');
  }
  return raw.trim();
}

function parseWorkspaceId(raw) {
  if (typeof raw !== 'string' || !/^ws_[0-9a-f]{16}$/.test(raw)) {
    throw badRequest('payload_invalid', 'workspaceId must be an existing workspace id');
  }
  return raw;
}

function parseSessionId(raw) {
  if (typeof raw !== 'string' || !/^ses_[0-9a-f]{16}$/.test(raw)) {
    throw badRequest('payload_invalid', 'session id must look like ses_<16 hex>');
  }
  return raw;
}

// Observation codes that mean the Work engine itself did not answer or is draining.
const ENGINE_DOWN = new Set(['paseo_unavailable', 'delegation_failed', 'engine_draining']);

// `verbatim`: the owner's own words. Checked for content like any field, but
// passed on exactly as typed: every line break and blank line is part of the
// message (owner rule 2026-11-28: show and send what I sent, as I sent it).
function asText(raw, field, { max = MAX_TEXT_BYTES, verbatim = false } = {}) {
  if (typeof raw !== 'string') throw badRequest('payload_invalid', `${field} is required`);
  const value = verbatim ? raw : raw.trim();
  if (value.trim() === '') throw badRequest('payload_invalid', `${field} is required`);
  if (Buffer.byteLength(value) > max) throw badRequest('payload_too_large', `${field} exceeds ${max} bytes`);
  return value;
}

function parseLimit(raw) {
  if (raw === undefined || raw === null || raw === '') return 50;
  const limit = Number(raw);
  if (!Number.isInteger(limit) || limit < 1 || limit > 100) throw badRequest('limit_invalid', 'limit must be an integer between 1 and 100');
  return limit;
}

function parseOffset(raw) {
  if (raw === undefined || raw === null || raw === '') return 0;
  try {
    const parsed = JSON.parse(Buffer.from(raw, 'base64url').toString('utf8'));
    if (Number.isInteger(parsed?.offset) && parsed.offset >= 0) return parsed.offset;
  } catch {
    // fall through
  }
  throw badRequest('cursor_invalid', 'cursor is not recognised');
}

function encodeOffset(offset) {
  return Buffer.from(JSON.stringify({ offset }), 'utf8').toString('base64url');
}

function parseAfterSeq(raw) {
  if (raw === undefined || raw === null || raw === '') return 0;
  const value = Number(raw);
  if (!Number.isInteger(value) || value < 0) throw badRequest('payload_invalid', 'afterSeq must be a non-negative integer');
  return value;
}

function parseEventLimit(raw) {
  if (raw === undefined || raw === null || raw === '') return 100;
  const value = Number(raw);
  if (!Number.isInteger(value) || value < 1 || value > 200) throw badRequest('limit_invalid', 'limit must be an integer between 1 and 200');
  return value;
}

function parseWait(raw) {
  if (raw === undefined || raw === null || raw === '') return 0;
  const value = Number(raw);
  if (!Number.isInteger(value) || value < 0 || value > 25) throw badRequest('payload_invalid', 'wait must be an integer between 0 and 25 seconds');
  return value;
}

function assertSameRequest(record, { profile, workspaceId, parentId, projectId, requestDigest, legacyRequestDigest }) {
  const profileMatches = record.launchProfile === profile || record.profile === profile
    || (record.quotaSubstitution?.requestedProfile === profile);
  if (!profileMatches || record.workspaceId !== workspaceId
    || (record.parentId ?? null) !== parentId
    || (Object.hasOwn(record, 'launchProjectId') ? record.launchProjectId : record.projectId ?? null) !== projectId
    || (record.requestDigest !== requestDigest && record.requestDigest !== legacyRequestDigest)) {
    throw conflict('request_id_conflict', 'requestId was already used for a different session request');
  }
}

function normalizeRequested(requested, { profile }) {
  const value = requested && typeof requested === 'object' ? requested : {};
  return {
    profile: typeof value.profile === 'string' ? value.profile : profile,
    provider: typeof value.provider === 'string' ? value.provider : null,
    model: typeof value.model === 'string' ? value.model : null,
    effort: typeof value.effort === 'string' ? value.effort : null,
  };
}

function summarizePending(pending) {
  const list = Array.isArray(pending) ? pending : [];
  const ids = list.map((item) => item?.id).filter((id) => typeof id === 'string');
  const kinds = [...new Set(list.map((item) => item?.kind).filter((kind) => typeof kind === 'string'))].sort();
  return {
    hash: sha(JSON.stringify(list.map((item) => ({ id: item?.id ?? null, kind: item?.kind ?? null, name: item?.name ?? null })))),
    count: list.length,
    kinds,
    ids,
    ...(list.length ? { category: 'unmarked' } : {}),
  };
}

function summarizeResult(result) {
  if (!result || typeof result.text !== 'string' || result.text === '') return null;
  const key = result.messageId ? `id:${result.messageId}` : `t:${result.timestamp ?? ''}|c:${count(result.text)}`;
  return {
    key,
    messageId: result.messageId ?? null,
    timestamp: result.timestamp ?? null,
    chars: count(result.text),
    textHash: sha(result.text),
  };
}

function mapPhase(status) {
  switch (status.phase) {
    case 'stopped': return 'stopped';
    case 'stop_unconfirmed': return 'stop_unconfirmed';
    case 'awaiting_decision': return 'awaiting_decision';
    case 'waiting_capacity': return 'waiting_capacity';
    case 'error': return 'error';
    case 'closed': return 'closed';
    case 'awaiting_review':
      return (status.waiting || status.daemonStatus === 'waiting_capacity' || (status.daemonStatus === 'idle' && Number(status.queued) > 0)) ? 'waiting_capacity' : 'awaiting_review';
    default:
      if (status.waiting || status.daemonStatus === 'waiting_capacity' || (status.daemonStatus === 'idle' && Number(status.queued) > 0)) return 'waiting_capacity';
      return status.daemonStatus === 'idle' ? 'awaiting_review' : 'running';
  }
}

function artifact(id, name, type, text, updatedAt) {
  const bytes = Buffer.from(text, 'utf8');
  const truncated = bytes.length > MAX_ARTIFACT_BYTES;
  const content = truncated
    ? bytes.subarray(0, MAX_ARTIFACT_BYTES).toString('utf8').replace(/\uFFFD$/, '')
    : text;
  return {
    id,
    name,
    type,
    size: bytes.length,
    truncated,
    content,
    updatedAt: updatedAt ?? null,
  };
}


function parseImages(images) {
  if (images === undefined) return undefined;
  if (!Array.isArray(images) || images.length > 4) throw badRequest('payload_invalid', 'at most four images are supported');
  let bytes = 0;
  return images.map((image) => {
    if (!['image/jpeg', 'image/png', 'image/webp', 'image/gif'].includes(image?.mimeType)
      || typeof image.data !== 'string' || !image.data || Buffer.from(image.data, 'base64').toString('base64') !== image.data) throw badRequest('payload_invalid', 'invalid image');
    bytes += Buffer.byteLength(image.data, 'base64');
    if (bytes > 4 * 1024 * 1024) throw badRequest('payload_too_large', 'images must fit in four MiB');
    return { data: image.data, mimeType: image.mimeType };
  });
}

export const CONVERSATION_PAGE_MAX = 500;

// One page of a conversation, newest last. An unknown `before` is a cursor the
// conversation no longer has (a compaction rewrote it): 410, so the app reads
// the latest page again instead of showing a gap.
export function conversationWindow(messages, { limit = null, before = null } = {}) {
  if (limit === null || limit === undefined || limit === '') {
    if (before) throw new BridgeError(400, 'invalid_request', 'before requires limit');
    return { messages, paged: false, hasOlder: false };
  }
  const size = Number(limit);
  if (!Number.isInteger(size) || size < 1 || size > CONVERSATION_PAGE_MAX) {
    throw new BridgeError(400, 'invalid_request', `limit must be an integer from 1 to ${CONVERSATION_PAGE_MAX}`);
  }
  let end = messages.length;
  if (before) {
    end = messages.findIndex((message) => message.id === before);
    if (end < 0) throw new BridgeError(410, 'cursor_expired', 'the conversation no longer holds that message');
  }
  const start = Math.max(0, end - size);
  return { messages: messages.slice(start, end), paged: true, hasOlder: start > 0 };
}
