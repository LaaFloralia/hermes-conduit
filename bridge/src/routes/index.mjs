// Registration point for the Bridge's business route modules.
//
// `http.mjs` imports this file once and knows nothing about projects,
// workspaces, sessions or later areas: each area owns its handlers, validation,
// storage and tests, and appends a single line to `businessRoutes`. That keeps
// parallel work on the same router to one import plus one spread.
//
// A route descriptor is:
//   { method, path | pattern, auth, scope?, idempotent?, handler(ctx) }
// `path` is an exact match, `pattern` is an anchored RegExp whose capture
// groups arrive as the handler's `params` array (same shape as drive.mjs).
// Handlers return `{status, data, headers?}` or throw a BridgeError.

import { homedir } from 'node:os';
import { join } from 'node:path';
import { closeSharedDbs } from '../store/sqlite-store.mjs';
import { notificationRoutes } from './notifications.mjs';
import { messageStampRoutes } from './message-stamps.mjs';
import { notifyOwner, flushOwnerNotifications } from '../notify/index.mjs';
import { daemonAdapter } from '../sessions/daemon.mjs';
import { personalAgentAdapter } from '../sessions/adapter.mjs';
import { createSessionService } from '../sessions/service.mjs';
import { createSessionStore } from '../sessions/store.mjs';
import { resolveModelsFile, sessionOptionsReader, sharedProviderAvailability } from '../sessions/options.mjs';
import { createProjectRoutes, createProjectStore, DEFAULT_PROJECT_ID } from './projects.mjs';
import { assignSessionProject, projectSessionViews } from '../sessions/projects.mjs';
import { createSessionRoutes } from './sessions.mjs';
import { createReviewerStateReader } from '../sessions/reviewer-state.mjs';
import { buildLifecycleContextMap, reconcileSessions, sessionDisposition } from '../sessions/lifecycle.mjs';
import { isPinnedLabel } from '../sessions/pin-guard.mjs';
import { createWorkspaceRoutes, createWorkspaceStore, workspaceServiceFromOptions } from './workspaces.mjs';
import { taskRoutes } from './tasks.mjs';
import { personalTaskRoutes } from './personal-tasks.mjs';
import { linearOwnerTaskRoutes } from './linear-owner-tasks.mjs';
import { createLinearOwnerTaskSource } from '../tasks/linear-owner.mjs';
import { createTaskRunStore, createTaskDispatchService, taskCleanup } from '../tasks/dispatch.mjs';
import { skillRoutes } from './skills.mjs';
import { ownerTaskRoutes } from './owner-tasks.mjs';
import { habitRoutes } from './habits.mjs';
import { paymentRoutes } from './payments.mjs';
import { createPaymentService } from '../payments.mjs';
import { ownerRoutineRoutes } from './owner-routines.mjs';
import { createOwnerGoalService } from '../owner-goals.mjs';
import { ownerGoalRoutes } from './owner-goals.mjs';
import { ownerAlignmentRoutes } from './owner-alignment.mjs';
import { createToolProposalStore } from '../tool-proposals/store.mjs';
import { createToolProposalService } from '../tool-proposals/service.mjs';
import { createToolProposalRoutes } from './tool-proposals.mjs';
import { createBusinessService } from '../business/service.mjs';
import { createBusinessRoutes } from './business.mjs';
import { createOwnerTaskStore } from '../tasks/owner-store.mjs';
import { createOwnerTaskService } from '../tasks/owner-service.mjs';
import { brainRoutes } from './brain.mjs';
import { usageRoutes } from './usage.mjs';
import { createGeminiWebService } from '../gemini-web/service.mjs';
import { geminiWebRoutes } from './gemini-web.mjs';
import { laneUsageRoutes } from '../lane/usage.mjs';
import { studioRoutes } from './studio.mjs';
import { createGoogleCalendar } from '../calendar/google.mjs';
import { createCalendarReminders } from '../calendar/reminders.mjs';
import { calendarRoutes } from './calendar.mjs';
import { routineRoutes } from './routines.mjs';
import { staffRoutes } from './staff.mjs';
import { callEngineRoutes, localPrewarmRoute } from './calls.mjs';
import { createUltra2Usage } from '../sessions/ultra2-usage.mjs';
import { createColabUsageProbe } from './calls-haru.mjs';
import { staffVoiceSettingsRoutes } from './calls-voice-settings.mjs';
import { instructionRoutes } from './instructions.mjs';
import { voiceRoutes } from './voice.mjs';
import { voiceLeaseRoutes } from './voice-lease.mjs';
import { deviceRoutes } from './devices.mjs';
import { createDecisionStore } from '../decisions/store.mjs';
import { createDecisionService, isWaiting, mayDeliverDecisionNotice, onDecisionBoard } from '../decisions/service.mjs';
import { createDecisionBadgePublisher } from '../decisions/badge.mjs';
import { createDecisionRoutes } from './decisions.mjs';
import { createFindingStore } from '../findings/store.mjs';
import { createFindingService } from '../findings/service.mjs';
import { createFindingRoutes } from './findings.mjs';
import { monetRoutes, resolveMonetTrigger } from './monet.mjs';
import { collectVerifiedSessionIds, createAllStaffFollowupStore } from '../all-staff-followups.mjs';
import { createAllStaffFollowupRoutes } from './all-staff-followups.mjs';
import { createCompletionReporter } from '../notify/completion-report.mjs';
import { createProactiveNotifier } from '../notify/proactive.mjs';
import { createStaffMessageNotifier } from '../notify/staff-messages.mjs';
import { createPersonalAlertWatcher, createPythonProjectionPersonalAlerts } from '../notify/personal-alerts.mjs';
import { personalAlertRoutes } from './personal-alerts.mjs';
import { groupHandoffRoutes } from './group-handoff.mjs';
import {
  createExternalAgentInboundRoutes,
  createExternalAgentInboundService,
} from './external-agent-inbound.mjs';
import { resolveProactiveLimits, resolveProactiveMode } from '../config.mjs';
import { createMonetFlow } from '../flow/wire.mjs';
import { createRefService } from '../refs/service.mjs';
import { projectRefItem, sessionRefItem } from '../refs/items.mjs';
import { refRoutes } from '../refs/routes.mjs';
import { ownerProfileRoutes } from './owner-profile.mjs';
import { createPhoneUse } from '../phone-use/service.mjs';
import { phoneUseRoutes } from '../phone-use/routes.mjs';
import { deviceReportRoutes } from './device-reports.mjs';
import { signpostRoutes } from './signposts.mjs';
import { campaignRoutes } from './campaigns.mjs';
import { createReadCache } from '../cache.mjs';
import { resolveBrainPolicyPath, resolveBrainRoot } from '../config.mjs';
import { createSearchService } from '../search/service.mjs';
import { createSearchRoutes } from './search.mjs';
import { createStudioBackend } from '../studio/backend.mjs';
import { createWorkPulseWriter } from '../sessions/work-pulse.mjs';
import { createDotsUsageRoutes } from './dots-usage.mjs';
import { workBgmRoutes } from './bgm.mjs';

export function businessRoutes({ store, now = () => Date.now(), options = {}, lane = null } = {}) {
  // A requirement completed anywhere (Monet, laa-verify, the owner) evaluates follow-up triggers
  // at once instead of waiting for the supervisor's 120 s tick (Harness 1-3).
  let followupTimer = null;
  let pendingCompletedIds = [];
  const evaluateFollowupsSoon = (ids = []) => {
    if (Array.isArray(ids)) for (const id of ids) if (id) pendingCompletedIds.push(id);
    if (followupTimer) return;
    followupTimer = setTimeout(() => {
      followupTimer = null;
      const completedIds = pendingCompletedIds;
      pendingCompletedIds = [];
      try {
        const projectsById = new Map((projectStore.listView ? projectStore.listView() : projectStore.list()).map((project) => [project.id, project]));
        const sessionsById = new Map(sessionStore.all().map((session) => [session.id, session]));
        const evaluation = followupStore.evaluate({ nowMs: now(), projectsById, sessionsById, completedSessionIds: [], verifiedSessionIds: verifiedSessionIds() });
        if (evaluation?.transitions?.length) {
          monetFlow?.wakeSupervisor?.({ id: evaluation.transitions[0]?.id ?? null, kind: 'followup.ready' });
        } else if (completedIds.length) {
          monetFlow?.wakeSupervisor?.({ id: completedIds[0], kind: 'requirement.completed' });
        }
      } catch {
        if (completedIds.length) {
          try { monetFlow?.wakeSupervisor?.({ id: completedIds[0], kind: 'requirement.completed' }); } catch { /* safety net */ }
        }
      }
    }, 500);
    followupTimer.unref?.();
  };
  const projectStore = createProjectStore({
    file: `${store.dir}/projects.json`,
    now,
    onRequirementCompleted: evaluateFollowupsSoon,
    onRequirementCreated: (ids) => {
      if (ids?.length) monetFlow?.wakeSupervisor?.({ id: ids[0], kind: 'requirement.created' });
    },
  });
  const followupStore = options.followups?.store ?? createAllStaffFollowupStore({
    file: `${store.dir}/all-staff-followups.json`,
    now,
    replyResolver: options.followups?.replyResolver ?? null,
  });
  const evaluateFollowupsOnTransition = (transition) => {
    try {
      const current = transition?.current ?? transition;
      if (!current || typeof current !== 'object') return;
      const terminal = current.phase === 'closed' || current.phase === 'completed'
        || Boolean(current.archivedAt || current.daemonArchivedAt || current.daemonDeletedAt);
      // An idle return can already be verified (a verdict that arrived before the phase change).
      const idle = current.phase === 'awaiting_review' || current.phase === 'stopped' || current.daemonStatus === 'idle';
      if (!terminal && !idle) return;
      const projectsById = new Map((projectStore.listView ? projectStore.listView() : projectStore.list()).map((project) => [project.id, project]));
      const sessionsById = new Map(sessionStore.all().map((session) => [session.id, session]));
      const completedSessionIds = terminal ? [current.id, current.delegate?.sessionId].filter(Boolean) : [];
      const evaluation = followupStore.evaluate({ nowMs: now(), projectsById, sessionsById, completedSessionIds, verifiedSessionIds: verifiedSessionIds() });
      if (evaluation?.transitions?.length) {
        monetFlow?.wakeSupervisor?.({ id: evaluation.transitions[0]?.id ?? null, kind: 'followup.ready' });
      }
    } catch { /* Never let follow-up evaluation interfere with session transitions. */ }
  };
  const workspaceStore = createWorkspaceStore({ file: `${store.dir}/workspaces.json`, now });
  const workspaceOptions = options.workspaces ?? {};
  // Sessions resolve their cwd through the same inventory the workspace
  // endpoints use, so a session can never point outside the allowlisted roots.
  const workspaceService = workspaceOptions.service ?? workspaceServiceFromOptions({ now, ...workspaceOptions });
  const sessionOptions = options.sessions ?? {};
  // One registry per state directory. An injected instance lets a test drive
  // observation directly; the server-owned one reconciles itself in live mode.
  const refs = options.refs ?? createRefService({
    file: `${store.dir}/refs.json`,
    now,
    live: sessionOptions.live === true,
    log: options.log ?? null,
  });

  const sessionStore = createSessionStore({
    file: `${store.dir}/sessions.json`,
    now,
    retentionMs: sessionOptions.eventRetentionMs,
  });
  if (sessionStore.all().some((row) => !row.projectId)) {
    projectStore.ensureDefault();
    sessionStore.backfillProjects(DEFAULT_PROJECT_ID);
  }
  if (sessionOptions.live === true && !lane) {
    const workPulse = createWorkPulseWriter({
      file: `${store.dir}/work-pulse.json`,
      readSessions: () => sessionStore.all(),
      readProjects: () => (projectStore.listView ? projectStore.listView() : projectStore.list()),
      refs: (kind, key) => refs.refFor(kind, key),
      now,
    });
    const unsubPulse = sessionStore.subscribe(() => workPulse.schedule());
    workPulse.writeNow({ force: true });
    sessionOptions.registerCleanup?.(() => {
      unsubPulse?.();
      workPulse.close();
    });
  }
  const daemon = sessionOptions.daemon ?? (sessionOptions.live ? daemonAdapter({ now }) : null);
  const availability = sessionOptions.availability ?? (sessionOptions.live && !sessionOptions.options ? sharedProviderAvailability() : null);
  const sessionChoices = sessionOptions.options ?? sessionOptionsReader({ file: sessionOptions.modelsFile ?? resolveModelsFile(),
    requirePicker: sessionOptions.live === true, availability });
  let sessionService;
  let monetFlow = null;
  const verifiedSessionIds = () => {
    try {
      return collectVerifiedSessionIds({ inboxEvents: monetFlow?.inbox?.list({ kind: 'session.returned', state: 'acked', limit: 500 }) ?? [] });
    } catch {
      return [];
    }
  };
  const decisionsOptions = options.decisions ?? {};
  const decisionStore = decisionsOptions.store ?? createDecisionStore({ dir: store.dir, now });
  const badgePublisher = !sessionOptions.service && sessionOptions.live && !lane && process.env.NODE_TEST_CONTEXT === undefined
    ? createDecisionBadgePublisher({ store: decisionStore, now }) : null;
  const decisions = decisionsOptions.service ?? createDecisionService({
    refs: (kind, key) => refs.refFor(kind, key), observeRefs: () => refs.observeSource('decision'), log: options.log,
    refreshBadge: badgePublisher?.refresh,
    onDecisionEvent: (ev) => {
      if (ev?.kind === 'decision.opened' || ev?.kind === 'decision.answered') {
        monetFlow?.wakeSupervisor?.({ id: ev.id ?? null, kind: ev.kind });
      }
    },
    immediateSync: decisionsOptions.immediateSync ?? (!sessionOptions.service && sessionOptions.live === true),
    settledDecisions: (records) => monetFlow?.pipeline.settledDecisions(records) ?? null,
    ...decisionsOptions, store: decisionStore, sessionStore,
    sessions: { syncDaemon: () => sessionService.syncDaemon(), invalidateSync: () => sessionService.invalidateSync(), decision: (id) => sessionService.decision(id) }, daemon, now,
  });
  sessionService = sessionOptions.service ?? createSessionService({
    ...sessionOptions,
    sessionStore,
    choices: sessionChoices,
    daemon,
    decisions,
    onTransition: (transition) => {
      monetFlow?.onTransition(transition);
      evaluateFollowupsOnTransition(transition);
    },
    retentionMs: sessionOptions.eventRetentionMs,
    adapter: sessionOptions.adapter ?? personalAgentAdapter(),
    findWorkspace: sessionOptions.findWorkspace ?? ((id) => workspaceService.find(id)),
    findProject: sessionOptions.findProject ?? ((id) => projectStore.get(id)),
    defaultProject: () => projectStore.ensureDefault(),
    activeProjectIds: () => new Set((projectStore.listView ? projectStore.listView() : projectStore.list()).filter((row) => !row.archivedAt).map((row) => row.id)),
    moveProject: (input) => assignSessionProject({ projects: projectStore, sessionStore, ...input }),
    resolveProjectInstructions: sessionOptions.resolveProjectInstructions
      ?? ((project) => projectStore.instructionsFor(project)),
    resolveProjectFiles: sessionOptions.resolveProjectFiles ?? ((project) => projectStore.filesFor(project)),
    now,
  });

  refs.registerSource('session', () => sessionService.visibleRecords()
    .map((record) => sessionRefItem(record, refs.refFor)));
  refs.registerSource('project', () => (projectStore.listView ? projectStore.listView() : projectStore.list())
    .filter((project) => !project.archivedAt)
    .map(projectRefItem));
  // Keep J stable while an item is open, needs delivery, or has a Monet
  // answer the owner can still change.
  const readDecisionRecords = () => (decisionStore.allView ? decisionStore.allView() : decisionStore.all());
  refs.registerSource('decision', () => readDecisionRecords()
    .filter((d) => onDecisionBoard(d, now()))
    .map((d) => ({ key: d.id, title: d.title, createdAt: d.createdAt, external: { sessionId: d.source?.sessionId ?? null } })));

  const findingStore = createFindingStore({ dir: store.dir, now });
  const findings = createFindingService({ store: findingStore, refFor: refs.refFor, observe: refs.observe });
  if (sessionOptions.live || lane) {
    const periodically = (fn, interval) => {
      const tick = () => { try { fn(); } catch { /* A later pass retries local maintenance. */ } };
      tick();
      const timer = setInterval(tick, interval);
      timer.unref();
      sessionOptions.registerCleanup?.(() => clearInterval(timer));
    };
    periodically(findings.reconcile, 1000);
    periodically(findingStore.sweep, 60_000);
  }

  if (!sessionOptions.service && sessionOptions.live) {
    if (badgePublisher) {
      const stopBadges = badgePublisher.start();
      sessionOptions.registerCleanup?.(stopBadges);
    }
    const timer = setInterval(() => { sessionService.syncDaemon().catch(() => {}); }, 5000);
    timer.unref();
    sessionOptions.registerCleanup?.(() => clearInterval(timer));
    sessionService.syncDaemon().catch(() => {});
    const decisionSync = setInterval(() => {
      decisions.sync().catch(() => {});
      decisions.applyAutoRecommend?.().catch(() => {});
    }, 5_000);
    decisionSync.unref();
    sessionOptions.registerCleanup?.(() => clearInterval(decisionSync));
    decisions.sync().catch(() => {});
    decisions.applyAutoRecommend?.().catch(() => {});
    // Fixed 5-category notification allowlist (owner 2026-12-07): 1:1 staff message polling
    // stays disabled in production (explicit options.staffMessages remains available for tests).
    if (!lane && options.staffMessages) {
      const staffNotifier = createStaffMessageNotifier({
        stateDir: store.dir,
        notify: options.staffMessages?.notify ?? notifyOwner,
        rosterFile: options.staff?.path,
        now,
        log: options.log ?? null,
        ...options.staffMessages,
      });
      const pollStaff = () => { staffNotifier.poll().catch(() => {}); };
      const staffTimer = setInterval(pollStaff, 8_000);
      staffTimer.unref();
      sessionOptions.registerCleanup?.(() => clearInterval(staffTimer));
      pollStaff();
    }
    const flushOwner = sessionOptions.flushOwnerNotifications ?? flushOwnerNotifications;
    const flushIntervalMs = sessionOptions.ownerNotificationFlushIntervalMs ?? 30_000;
    const delivery = setInterval(() => {
      flushOwner((kind, link, meta) => mayDeliverDecisionNotice(kind, link, decisionStore, meta)).catch(() => {});
    }, flushIntervalMs);
    delivery.unref();
    sessionOptions.registerCleanup?.(() => clearInterval(delivery));
    // Answers held for a busy conversation go out when its turn ends, and
    // survive a restart: the first pass runs now.
    const held = () => { decisions.deliverWaiting?.().catch(() => {}); };
    const waiting = setInterval(held, 5000);
    waiting.unref();
    sessionOptions.registerCleanup?.(() => clearInterval(waiting));
    held();
  }

  const ownerTasks = options.ownerTasks ?? {};
  const ownerTaskStore = ownerTasks.store
    ?? createOwnerTaskStore({ dir: ownerTasks.dir ?? store.dir, now, lockTimeoutMs: ownerTasks.lockTimeoutMs });
  const ownerTaskService = ownerTasks.service ?? createOwnerTaskService({ store: ownerTaskStore, now });

  const calendarOptions = options.calendar ?? {};
  const calendarService = lane ? null : calendarOptions.service ?? createGoogleCalendar();
  // Opt-in until the parent has completed Google consent and notification setup.
  if (!lane && (calendarOptions.remindersEnabled ?? process.env.LAA_GOOGLE_REMINDERS_ENABLED === '1')) {
    const reminders = createCalendarReminders({ service: calendarService, now,
      file: `${store.dir}/calendar-reminders.json`, ...calendarOptions.reminders });
    const tick = () => { reminders.tick().catch(() => {}); };
    tick(); // Catch up once at startup, rather than waiting for the first interval.
    const timer = setInterval(tick, 30_000);
    timer.unref();
    calendarOptions.registerCleanup?.(() => clearInterval(timer));
  }

  sessionOptions.registerCleanup?.(() => {
    if (followupTimer) { clearTimeout(followupTimer); followupTimer = null; pendingCompletedIds = []; }
    refs.stop();
  });
  if (sessionOptions.live === true && !lane) {
    sessionOptions.registerCleanup?.(() => { void closeSharedDbs(); });
  }
  // The follow-up queue's timer belongs to the session service; a closed server
  // must not leave it ticking.
  if (!sessionOptions.service) sessionOptions.registerCleanup?.(() => sessionService.close?.());

  const linearOptions = options.linearOwnerTasks ?? {};
  const linearTasks = lane ? null : linearOptions.source ?? createLinearOwnerTaskSource();
  const taskDispatch = lane ? null : linearOptions.dispatch ?? createTaskDispatchService({
    ...linearOptions, store: linearOptions.runStore ?? createTaskRunStore({ dir: store.dir, now }), tasks: linearTasks,
    sessions: sessionService, sessionStore, decisionStore, sessionOptions: sessionChoices, refs, daemon, now,
    cleanup: linearOptions.cleanup ?? (() => taskCleanup({ log: options.log })), log: options.log,
  });
  if (sessionOptions.live) {
    const tick = () => { taskDispatch.tick().catch(() => {}); };
    const timer = setInterval(tick, 30_000); timer.unref(); tick();
    sessionOptions.registerCleanup?.(() => clearInterval(timer));
  }

  const reportOptions = options.monet ?? {};
  const liveReports = !lane && sessionOptions.live === true;
  const monetNotify = reportOptions.notify ?? (liveReports ? notifyOwner : sessionOptions.notify ?? (() => ({ delivered: false, reason: 'not_configured' })));
  const report = createCompletionReporter({
    notify: monetNotify,
    readProject: async (id) => { await sessionService.syncDaemon(); return projectStore.get(id); },
    readOpenDecisions: () => readDecisionRecords(), readSessions: () => sessionStore.all(), resolveCaller: resolveMonetTrigger,
    deliveryFile: `${store.dir}/monet-report-delivery.json`,
    now,
    nightBehavior: reportOptions.reportNightBehavior ?? reportOptions.proactiveNightBehavior,
    deliveryLimits: reportOptions.reportDeliveryLimits,
    log: options.log ?? null,
  });
  const proactive = reportOptions.proactive ?? createProactiveNotifier({
    notify: monetNotify,
    file: `${store.dir}/monet-proactive.json`,
    now,
    mode: reportOptions.proactiveMode ?? (() => resolveProactiveMode()),
    nightBehavior: reportOptions.proactiveNightBehavior,
    limits: reportOptions.proactiveLimits ?? resolveProactiveLimits(),
    resolveCaller: resolveMonetTrigger,
  });
  if (sessionOptions.live && typeof proactive.flush === 'function') {
    const proactiveFlush = setInterval(() => { proactive.flush().catch(() => {}); }, 30_000);
    proactiveFlush.unref();
    sessionOptions.registerCleanup?.(() => clearInterval(proactiveFlush));
  }
  const usePythonProjection = !lane
    && sessionOptions.live === true
    && !options.personalAlerts?.watcher
    && !options.personalAlerts?.readMailHeaders
    && !options.personalAlerts?.readVercel
    && options.personalAlerts?.useJsPoller !== true;
  const personalAlerts = lane ? null : (
    options.personalAlerts?.watcher
    ?? (usePythonProjection
      ? createPythonProjectionPersonalAlerts({
        now,
        log: options.log ?? null,
        ...(options.personalAlerts ?? {}),
      })
      : createPersonalAlertWatcher({
        stateDir: store.dir,
        notify: options.personalAlerts?.notify ?? (liveReports ? notifyOwner : null),
        now,
        log: options.log ?? null,
        ...(options.personalAlerts ?? {}),
      }))
  );
  if (!lane && !usePythonProjection && sessionOptions.live && !sessionOptions.service && personalAlerts && options.personalAlerts?.autoStart !== false) {
    personalAlerts.start(sessionOptions.registerCleanup);
  }
  const monetTokenHash = reportOptions.tokenHash ?? (liveReports ? process.env.LAA_BRIDGE_MONET_TOKEN_SHA256 : null);
  // Monet's inbox and the requirement flow (owner requirement → staff → adviser → sessions → verdict → report).
  if (!lane) {
    monetFlow = createMonetFlow({ dir: store.dir, now, options: { live: liveReports, ...(options.flow ?? {}) }, projects: projectStore, sessionStore,
      sessions: () => sessionService, decisionStore, decisions, findingStore, followupStore, reporter: report, tokenHash: monetTokenHash, log: options.log ?? null });
    if (liveReports && !sessionOptions.service) monetFlow.start(sessionOptions.registerCleanup);
  }
  const searchOptions = options.search ?? {};
  const liveRemoteReaders = !lane && sessionOptions.live === true;
  const cachedLinearTasks = liveRemoteReaders && linearTasks
    ? createReadCache({
      read: async () => { try { return await linearTasks.listOwnerTasks({ status: 'open' }); } catch { return []; } },
      freshMs: 60_000, waitMs: 150, firstWaitMs: 150, cooldownMs: 30_000, fallbackOn: () => true, now,
    })
    : null;
  const cachedCalendar = liveRemoteReaders && calendarService
    ? createReadCache({
      read: async () => {
        try {
          const range = { start: new Date(now() - 7 * 86_400_000).toISOString(), end: new Date(now() + 60 * 86_400_000).toISOString() };
          return (await calendarService.list(range))?.items ?? [];
        } catch { return []; }
      },
      freshMs: 120_000, waitMs: 150, firstWaitMs: 150, cooldownMs: 30_000, fallbackOn: () => true, now,
    })
    : null;
  const studioSearchBackend = liveRemoteReaders ? (options.studio?.backend ?? createStudioBackend()) : null;
  const cachedStudio = studioSearchBackend
    ? createReadCache({
      read: async () => { try { return (await studioSearchBackend.snapshot())?.projects ?? []; } catch { return []; } },
      freshMs: 120_000, waitMs: 150, firstWaitMs: 150, cooldownMs: 30_000, fallbackOn: () => true, now,
    })
    : null;

  const searchService = createSearchService({
    storeDir: searchOptions.storeDir ?? store.dir,
    brainRoot: lane ? null : (options.brain?.vaultRoot ?? resolveBrainRoot()),
    policyFile: lane ? null : (options.brain?.policyFile ?? resolveBrainPolicyPath()),
    hqRoot: lane ? null : (searchOptions.hqRoot ?? join(homedir(), 'hq')),
    readSessions: searchOptions.readSessions ?? (() => sessionService.visibleRecords()),
    readDecisions: searchOptions.readDecisions ?? (() => readDecisionRecords()),
    readProjects: searchOptions.readProjects ?? (() => (projectStore.listView ? projectStore.listView() : projectStore.list()).filter((row) => !row.archivedAt)),
    readFindings: searchOptions.readFindings ?? (() => findingStore.all()),
    readOwnerTasks: searchOptions.readOwnerTasks ?? (() => {
      try { return Object.values(ownerTaskStore.readOptional()?.tasks ?? {}); } catch { return []; }
    }),
    readLinearTasks: searchOptions.readLinearTasks ?? (cachedLinearTasks ? async () => (await cachedLinearTasks.get()).value ?? [] : null),
    readCalendar: searchOptions.readCalendar ?? (cachedCalendar ? async () => (await cachedCalendar.get()).value ?? [] : null),
    readStudio: searchOptions.readStudio ?? (cachedStudio ? async () => (await cachedStudio.get()).value ?? [] : null),
    readDrive: lane || !options.driveAdapter
      ? null
      : searchOptions.readDrive ?? (({ account, query, limit }) => options.driveAdapter.forAccount(account).list({ query, pageSize: limit, view: 'my' })),
    refs,
    lane,
    now,
    alstroemeriaUrl: searchOptions.alstroemeriaUrl ?? (process.env.LAA_ALSTROEMERIA_URL || null),
  });
  sessionOptions.registerCleanup?.(() => searchService.close());

  const retainedUsage = options.supervisorFile && !process.env.NODE_TEST_CONTEXT ? createUltra2Usage({ now }) : null;
  const colabUsage = lane ? null : (options.haruCalls?.adapter ?? createColabUsageProbe(options.haruCalls));
  const paymentService = options.payments?.service ?? createPaymentService({
    dir: store.dir,
    now,
    readLedgerContracts: options.payments?.readLedgerContracts ?? null,
  });
  const builtStaffRoutes = staffRoutes({ ...options.staff, log: options.log, lane });
  const builtUsageRoutes = !lane
    ? usageRoutes({
      retainedUsage,
      haruAdapter: sessionOptions.live === true ? colabUsage : null,
      collectMacBook: sessionOptions.live === true,
      routineFile: `${store.dir}/usage-routine.json`,
      ...(options.usage ?? {}),
      now,
    })
    : [];

  let businessService = null;
  const ownerGoalOptions = options.ownerGoals ?? {};
  const ownerGoalService = ownerGoalOptions.service ?? createOwnerGoalService({
    dir: store.dir,
    now,
    ...ownerGoalOptions,
    getRealizedProfit: ownerGoalOptions.getRealizedProfit
      ?? ((month) => (businessService ? businessService.getRealizedProfitSummary(month) : null)),
  });

  const toolProposalOptions = options.toolProposals ?? {};
  const toolProposalStore = toolProposalOptions.store ?? createToolProposalStore({ dir: store.dir, now });
  const toolProposalService = toolProposalOptions.service ?? createToolProposalService({ store: toolProposalStore });

  const businessOptions = options.business ?? {};
  businessService = businessOptions.service ?? createBusinessService({
    dir: store.dir,
    now,
    decisions,
    readLedgerContracts: businessOptions.readLedgerContracts ?? (() => paymentService.ledgerContracts()),
    readUsageSnapshot: businessOptions.readUsageSnapshot
      ?? (builtUsageRoutes[0] ? async () => (await builtUsageRoutes[0].handler())?.data ?? null : null),
    readProfitTarget: businessOptions.readProfitTarget ?? ((month) => ownerGoalService.getProfitTarget(month)),
    readStaff: businessOptions.readStaff ?? (async () => (await builtStaffRoutes[0].handler())?.data?.staff ?? []),
    readProjectRunningSessions: businessOptions.readProjectRunningSessions ?? ((projectId) => sessionStore.all()
      .filter((row) => row.projectId === projectId
        && !row.daemonDeletedAt
        && !row.routine
        && !(row.archivedAt ?? row.daemonArchivedAt)
        && ['running', 'created'].includes(row.phase))
      .length),
    policyPath: businessOptions.policyPath ?? null,
  });

  if (sessionOptions.live || lane) {
    const periodically = (fn, interval) => {
      const tick = () => { try { fn(); } catch { /* Local maintenance retries on the next tick. */ } };
      tick();
      const timer = setInterval(tick, interval);
      timer.unref();
      sessionOptions.registerCleanup?.(() => clearInterval(timer));
    };
    periodically(() => toolProposalService.sweep(), 60_000);
    periodically(() => businessService.sweep(), 60_000);
  }
  if (sessionOptions.live && !lane) {
    const sampleUltra = () => { businessService.recordUltraSample().catch(() => {}); };
    sampleUltra();
    const ultraTimer = setInterval(sampleUltra, 30 * 60_000);
    ultraTimer.unref();
    sessionOptions.registerCleanup?.(() => clearInterval(ultraTimer));
  }

  const archiveFollowupSessions = async (closedItems, reason = 'followup_closed') => {
    if (!Array.isArray(closedItems) || closedItems.length === 0 || typeof sessionService?.updateSession !== 'function') return 0;
    const candidateKeys = new Set();
    for (const item of closedItems) {
      if (!item || typeof item !== 'object') continue;
      if (typeof item.linkedSessionId === 'string' && item.linkedSessionId.trim()) candidateKeys.add(item.linkedSessionId.trim().toLowerCase());
      if (Array.isArray(item.linkedSessionIds)) {
        for (const sid of item.linkedSessionIds) {
          if (typeof sid === 'string' && sid.trim()) candidateKeys.add(sid.trim().toLowerCase());
        }
      }
    }
    if (candidateKeys.size === 0) return 0;

    // Protect sessions still referenced by any other active (non-closed) follow-up.
    const protectedKeys = new Set();
    const OPEN_STATUSES = new Set(['waiting', 'ready', 'in_progress', 'triggered']);
    for (const item of (followupStore.allView ? followupStore.allView() : followupStore.all())) {
      if (!item || !OPEN_STATUSES.has(item.status)) continue;
      for (const sid of [item.linkedSessionId, ...(Array.isArray(item.linkedSessionIds) ? item.linkedSessionIds : [])]) {
        if (typeof sid === 'string' && sid.trim()) protectedKeys.add(sid.trim().toLowerCase());
      }
    }
    // Protect sessions owned by an open requirement flow (advisor or busy package).
    for (const flow of monetFlow?.flows?.list({ open: true }) ?? []) {
      if (flow.advisor?.sessionId && flow.advisor.state === 'running') protectedKeys.add(flow.advisor.sessionId.toLowerCase());
      for (const pkg of flow.packages ?? []) {
        if (pkg?.sessionId && ['running', 'returned', 'blocked'].includes(pkg.state)) {
          protectedKeys.add(pkg.sessionId.toLowerCase());
        }
      }
    }
    // Protect sessions with unacked Monet inbox events awaiting verification.
    for (const state of ['new', 'claimed']) {
      for (const ev of monetFlow?.inbox?.list({ state, limit: 200 }) ?? []) {
        if (typeof ev?.sessionId === 'string' && ev.sessionId) protectedKeys.add(ev.sessionId.toLowerCase());
      }
    }

    const lifecycleCtx = buildLifecycleContextMap({
      sessionStore,
      projectStore,
      followupStore,
      decisions,
      flows: monetFlow?.flows ?? null,
      inbox: monetFlow?.inbox ?? null,
    });
    let archived = 0;
    for (const row of sessionStore.all()) {
      if (!row || row.archivedAt || row.daemonArchivedAt || row.daemonDeletedAt) continue;
      const sid = String(row.id ?? '').toLowerCase();
      const did = String(row.delegate?.sessionId ?? '').toLowerCase();
      if (!candidateKeys.has(sid) && !(did && candidateKeys.has(did))) continue;
      if (protectedKeys.has(sid) || (did && protectedKeys.has(did))) continue;
      if (row.favorite === true || isPinnedLabel(row.labels)) {
        try { options.log?.({ level: 'info', event: 'followup_session_auto_archive_blocked', sessionId: row.id, reason, gate: 'pinned' }); } catch { /* ignore */ }
        continue;
      }
      // A follow-up receipt does not certify the Session's deliverables.
      const disp = sessionDisposition(row, lifecycleCtx.forSession(row));
      if (disp.action !== 'archive') {
        try { options.log?.({ level: 'info', event: 'followup_session_auto_archive_blocked', sessionId: row.id, reason, gate: disp.reason }); } catch { /* ignore */ }
        continue;
      }
      try {
        await sessionService.updateSession({ id: row.id, body: { archived: true }, owner: false });
        archived += 1;
        try { options.log?.({ level: 'info', event: 'followup_session_auto_archived', sessionId: row.id, reason }); } catch { /* ignore */ }
      } catch {
        // Best effort: never fail follow-up closure if daemon archive is unavailable.
      }
    }
    return archived;
  };

  const routes = [
    ...monetRoutes({ reporter: report, proactive, tokenHash: monetTokenHash }),
    ...createAllStaffFollowupRoutes({
      followups: followupStore,
      deviceStore: store,
      onDeviceAuth: options.onDeviceAuth ?? null,
      projectStore,
      sessionStore,
      tokenHash: monetTokenHash,
      proactive,
      verifiedSessionIds,
      archiveFollowupSessions,
      ...(options.followups?.latestRowId ? { latestRowId: options.followups.latestRowId } : {}),
      now,
    }),
    ...(monetFlow?.routes ?? []),
    ...notificationRoutes({ file: `${store.dir}/notification-preferences.json`, now }),
    ...messageStampRoutes({ dir: store.dir, now }),
    ...createDecisionRoutes({ service: decisions }),
    ...createFindingRoutes({ service: findings }),
    ...createToolProposalRoutes({ service: toolProposalService }),
    ...createSearchRoutes({ service: searchService }),
    ...(!lane ? [
      ...taskRoutes({ ...(options.tasks ?? {}), now }),
      ...linearOwnerTaskRoutes({ ...linearOptions, source: linearTasks, dispatch: taskDispatch, refs }),
      ...personalTaskRoutes({ ...(options.tasks ?? {}), store, now }),
    ] : []),
    ...skillRoutes({ ...(options.skills ?? {}), refs }),
    ...builtStaffRoutes,
    ...callEngineRoutes({
      ...options.calls,
      log: options.log,
      lane,
    }),
    ...(!lane ? [localPrewarmRoute(options.calls)] : []),
    ...(!lane ? staffVoiceSettingsRoutes(options.calls) : []),
    ...ownerTaskRoutes({ service: ownerTaskService }),
    ...habitRoutes({ dir: store.dir, now, ...options.habits }),
    ...paymentRoutes({ dir: store.dir, now, ...options.payments, service: paymentService }),
    ...ownerRoutineRoutes({ dir: store.dir, now, ...options.ownerRoutines }),
    ...ownerGoalRoutes({ service: ownerGoalService }),
    ...ownerAlignmentRoutes({ dir: store.dir, now, ...(options.ownerAlignment ?? {}) }),
    ...createBusinessRoutes({ service: businessService }),
    ...(!lane ? brainRoutes({
      store,
      now,
      options: {
        ...(options.brain ?? {}),
        ...(!options.brain?.ownerSearch ? { ownerSearch: ({ query, k, policy }) => searchService.searchBrainOwner({ query, k, policy }) } : {}),
      },
    }) : []),
    ...createProjectRoutes({ projects: projectStore, now, refs, choices: sessionChoices,
      monetTokenHash,
      onRequirementApprovalChange: ({ projectId, requirementId, blocked }) => followupStore.syncRequirementApproval({ projectId, requirementId, blocked }),
      projectSessions: (id) => projectSessionViews(sessionStore, id,
        readDecisionRecords().filter((row) => row.status === 'open' || isWaiting(row)
          || (row.status === 'answered' && row.delivery?.state === 'failed'))),
      sessionMembership: () => new Map(sessionStore.all().map((row) => [row.id, row.projectId])),
    }),
    ...createWorkspaceRoutes({
      workspaceStore,
      service: workspaceService,
      findProject: (id) => projectStore.get(id),
      now,
      ...workspaceOptions,
    }),
    ...createSessionRoutes({
      sessions: sessionService,
      supervisorFile: options.supervisorFile,
      retainedUsage,
      buildEnv: options.buildEnv ?? null,
      colabStatus: options.colabStatus ?? null,
      googlePools: options.googlePools ?? null,
      refs,
      sessionOptions: sessionChoices,
      refreshProviders: availability?.refresh,
      daemon,
      reviewerState: monetFlow ? createReviewerStateReader({
        inbox: monetFlow.inbox,
        flows: monetFlow.flows,
        projects: projectStore,
      }) : null,
      now,
    }),
    ...createDotsUsageRoutes({
      projectStore,
      sessionStore,
      deviceStore: store,
      tokenHash: monetTokenHash,
      onDeviceAuth: options.onDeviceAuth ?? null,
      dotsOptions: options.dots ?? {},
      now,
    }),
    {
      method: 'GET',
      path: '/v1/sessions/reconcile',
      auth: true,
      scope: 'sessions:read',
      handler: () => ({
        status: 200,
        data: {
          schema: 'laa.sessions-reconcile.v1',
          generatedAt: new Date(now()).toISOString(),
          items: reconcileSessions({
            sessionStore,
            projectStore,
            followupStore,
            decisions,
            flows: monetFlow?.flows ?? null,
            inbox: monetFlow?.inbox ?? null,
            now,
          }),
        },
      }),
    },
    ...(lane ? laneUsageRoutes(lane, store.dir, now) : []),
    ...(!lane ? [
      ...builtUsageRoutes,
      ...geminiWebRoutes(
        options.geminiWeb?.service ?? createGeminiWebService({
          stateDir: store.dir,
          ...(options.geminiWeb ?? {}),
        }),
      ),
      ...studioRoutes({
        store,
        now,
        notify: options.studio?.notify ?? (liveReports ? notifyOwner : null),
        snapshotFreshMs: sessionOptions.live === true ? 3000 : 0,
        registerCleanup: sessionOptions.registerCleanup,
        ...options.studio,
      }),
      ...routineRoutes({ ...(options.routines ?? {}), refs }),
      ...calendarRoutes({ ...calendarOptions, service: calendarService }),
      // Disabled in production pending independent review; explicit injection is for tests.
      ...(options.instructions?.enabled === true
        ? instructionRoutes({ backupDir: `${store.dir}/instruction-backups`, ...options.instructions })
        : []),
      ...voiceRoutes(options.voice ?? {}), ...voiceLeaseRoutes(options.voiceLease),
      ...campaignRoutes(options.campaigns ?? {}),
      ...groupHandoffRoutes({ dir: store.dir, now, ...(options.groupHandoff ?? {}) }),
      ...createExternalAgentInboundRoutes({
        service: options.externalInbound?.service ?? createExternalAgentInboundService({
          dir: store.dir,
          now,
          limits: options.externalInbound?.limits,
          notify: options.externalInbound?.notify ?? (liveReports ? notifyOwner : null),
          log: options.log ?? null,
        }),
        deviceStore: store,
        onDeviceAuth: options.onDeviceAuth ?? null,
        tokenHash: monetTokenHash,
      }),
      ...(personalAlerts ? personalAlertRoutes({ watcher: personalAlerts }) : []),
    ] : []),
    ...deviceRoutes({ store, now }),
    ...refRoutes({ refs }),
    ...ownerProfileRoutes({ dir: store.dir }),
    ...workBgmRoutes(options.bgm ?? {}),
    ...deviceReportRoutes({ dir: store.dir, now }),
    ...signpostRoutes({ dir: store.dir, now }),
    ...phoneUseRoutes({ service: options.phoneUse?.service ?? createPhoneUse({ dir: store.dir, now, devices: (id) => (store.readView ? store.readView() : store.read()).devices?.[id] ?? null }) }),
  ];
  // Start after every factory has registered its source: the first live pass
  // must cover all five kinds, not only sessions and projects.
  refs.start();
  return routes;
}
