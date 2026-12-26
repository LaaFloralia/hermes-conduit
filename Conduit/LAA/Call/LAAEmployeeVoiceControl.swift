#if LAA_BUILD
import Combine
import Foundation

/// Reads the existing voice engines; it does not place calls or own audio.
struct LAAEmployeeVoiceStatus: Equatable {
    var phase: LAAEmployeeCallPhase
    var muted = false
    var microphoneMode: LiveMicrophoneMode? = nil
    var speaker = false
    var nativeRoute = false
    var level: Float?
    var speaking = false
    var activity: LAAEmployeeCallActivity = .ready
    var routeLabel: String? = nil
    var voiceNote: String? = nil
    var failure: LAACallFailureCause? = nil
    /// True when the underlying live controller is `.idle` without a scheduled start.
    var isUnscheduledIdle = false
}

enum LAAEmployeeVoiceReadiness: Equatable {
    case ready
    case notNeeded
    case notReady(LAACallFailureCause)
}

enum LAAEmployeeVoiceOpenResult {
    case opened(LAAEmployeeCallContext)
    case ended
    case failed
    case failedCause(LAACallFailureCause)
    /// The call cannot start, for a reason the owner can act on.
    case refused(String)
}

/// A narrow seam around AppState makes start/end races and recovery testable without CallKit.
@MainActor
struct LAAEmployeeVoiceHost {
    var unavailable: () -> String?
    var consent: (LAAEmployeeCallContext) -> LiveVoiceModeName?
    var grant: (LiveVoiceModeName) -> Void
    var open: (LAAEmployeeCallContext) async -> LAAEmployeeVoiceOpenResult
    /// Attach to a call opened by Siri, a widget, or the existing composer.
    var adopt: () -> Bool = { false }
    var status: () -> LAAEmployeeVoiceStatus
    var observe: (@escaping () -> Void) -> [AnyCancellable]
    var beginClassicListening: () -> Void
    var mute: (Bool) -> Void
    var microphoneMode: (LiveMicrophoneMode) -> Void = { _ in }
    var speaker: (Bool) -> Void
    var end: () -> Void
    /// Optional pre-open plan resolution run before Local Live readiness polling.
    var prepareOpen: (LAAEmployeeCallContext) async -> LAAEmployeeVoiceOpenResult? = { _ in nil }
    /// Releases a prepared plan when readiness fails before `open`.
    var clearPreparedOpen: () -> Void = {}
    /// Polls Local Live readiness (`app.localLiveClient.status()`). Returns `.notNeeded` for non-Local plans.
    var checkLocalReadiness: (LAAEmployeeCallContext) async -> LAAEmployeeVoiceReadiness = { _ in .notNeeded }
    /// Optional synchronous hook on the live Local Live controller's `$phase` so CallKit handoff can be pinned
    /// before `VoicePlacedCalls` observes `isLocalLiveActive == false`.
    var observeLocalLiveFailure: ((@escaping (LAACallFailureCause) -> Void) -> AnyCancellable?)? = nil
    /// Observes `AppState.laaMinimizeCallRequest` so opening a chat from a live call minimizes to the chat.
    var observeMinimize: ((@escaping () -> Void) -> AnyCancellable?)? = nil
    /// True when Local Live is the currently presented live controller.
    var isLocalLivePresented: () -> Bool = { false }
    /// Pins CallKit handoff if `voicePlacedCalls.canStartVoice(callStart)` still holds.
    var beginRestartHandoff: () -> Bool = { false }
    var endRestartHandoff: () -> Void = {}
    /// Restarts the shown Local Live controller in place after readiness returns.
    var restartLocalLive: (() async -> Bool)? = nil
    var noteVoiceStartFailed: () -> Void = {}
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var sleep: (TimeInterval) async throws -> Void = { seconds in
        let ms = max(1, Int((seconds * 1000).rounded()))
        try await Task.sleep(for: .milliseconds(ms))
    }
}

@MainActor
final class LAAEmployeeVoiceControl: LAAEmployeeCallControlling {
    /// Grace window after `open` during which an unscheduled `.idle` reports `.connecting`.
    static let openIdleGrace: TimeInterval = 2.0

    var onUpdate: ((LAAEmployeeCallSnapshot) -> Void)?
    var onMinimizeRequested: (() -> Void)?
    private var host: LAAEmployeeVoiceHost?
    private let policy: LAACallRecoveryPolicy
    private var context: LAAEmployeeCallContext?
    private var startTask: Task<Void, Never>?
    private var autoRestartTask: Task<Void, Never>?
    private var idleGraceTask: Task<Void, Never>?
    private var observations: [AnyCancellable] = []
    private var connectedAt: Date?
    private var callStartTime: TimeInterval?
    private var openedAt: TimeInterval?
    private var autoRestartsUsed = 0
    private var lastSnapshot: LAAEmployeeCallSnapshot?

    init(host: LAAEmployeeVoiceHost? = nil, policy: LAACallRecoveryPolicy = .default) {
        self.host = host
        self.policy = policy
    }

    func bind(_ appState: AppState) {
        guard context == nil else { return }
        host = .appState(appState)
        // The Mac's engine choice, read ahead so the consent question and
        // the voice picker already match the next call.
        Task { await LAAStaffCallEngineStore.shared.refresh() }
    }

    var unavailableReason: String? { host?.unavailable() ?? (host == nil ? "通話を準備中です" : nil) }

    func requiredConsent(for context: LAAEmployeeCallContext) -> LiveVoiceModeName? {
        host?.consent(context)
    }

    func grantConsent(_ mode: LiveVoiceModeName) { host?.grant(mode) }

    func start(_ context: LAAEmployeeCallContext) {
        guard let host, self.context == nil else { return }
        self.context = context
        connectedAt = nil
        callStartTime = host.now()
        openedAt = nil
        autoRestartsUsed = 0
        lastSnapshot = nil
        cancelRecoveryTasks()
        startTask = Task { [weak self] in
            guard let self else { return }
            if let early = await host.prepareOpen(context) {
                guard !Task.isCancelled, self.context?.id == context.id else { return }
                self.startTask = nil
                self.handleOpenFailure(early, host: host)
                return
            }
            guard !Task.isCancelled, self.context?.id == context.id else { return }

            let readiness = await self.waitForLocalReadiness(
                context: context,
                host: host,
                waitingPhase: .connecting
            )
            guard !Task.isCancelled, self.context?.id == context.id else { return }
            switch readiness {
            case .cancelled:
                self.startTask = nil
                host.clearPreparedOpen()
                self.finish()
                return
            case .failed(let cause):
                self.startTask = nil
                host.clearPreparedOpen()
                self.publishFailure(cause, status: host.status())
                return
            case .ready:
                break
            }

            let opened = await host.open(context)
            guard !Task.isCancelled, self.context?.id == context.id else { return }
            self.startTask = nil
            switch opened {
            case .ended, .failed, .failedCause, .refused:
                self.handleOpenFailure(opened, host: host)
                return
            case .opened(let openedContext):
                self.context = openedContext
                self.openedAt = host.now()
            }
            self.installObservations(host: host)
            // Classic normally starts from VoiceConversationSheet's task.
            // That sheet is hidden while the LAA call screen owns it.
            host.beginClassicListening()
            self.refresh()
        }
    }

    @discardableResult
    func adopt(_ context: LAAEmployeeCallContext) -> Bool {
        guard let host, self.context == nil, host.adopt() else { return false }
        self.context = context
        connectedAt = nil
        callStartTime = host.now()
        openedAt = nil
        autoRestartsUsed = 0
        lastSnapshot = nil
        cancelRecoveryTasks()
        installObservations(host: host)
        host.beginClassicListening()
        refresh()
        return true
    }

    func setMuted(_ muted: Bool) { host?.mute(muted) }
    func setMicrophoneMode(_ mode: LiveMicrophoneMode) {
        guard context != nil else { return }
        host?.microphoneMode(mode)
        // Publish the confirmed gate synchronously, even on a very short press.
        refresh()
    }
    func setSpeaker(_ speaker: Bool) { host?.speaker(speaker) }

    func end() {
        guard let context else { return }
        startTask?.cancel()
        startTask = nil
        cancelRecoveryTasks()
        host?.endRestartHandoff()
        // This is the same close path CallKit uses, including an open still
        // waiting for its audio. It never changes the audio session itself.
        host?.end()
        observations.removeAll()
        self.context = nil
        callStartTime = nil
        openedAt = nil
        autoRestartsUsed = 0
        lastSnapshot = nil
        onUpdate?(LAAEmployeeCallSnapshot(context: context, phase: .ended))
    }

    // MARK: - Recovery & Readiness

    private enum ReadinessOutcome {
        case ready
        case cancelled
        case failed(LAACallFailureCause)
    }

    private func waitForLocalReadiness(
        context: LAAEmployeeCallContext,
        host: LAAEmployeeVoiceHost,
        waitingPhase: LAAEmployeeCallPhase
    ) async -> ReadinessOutcome {
        let startTime = callStartTime ?? host.now()
        while !Task.isCancelled, self.context?.id == context.id {
            let readiness = await host.checkLocalReadiness(context)
            guard !Task.isCancelled, self.context?.id == context.id else { return .cancelled }
            switch readiness {
            case .ready, .notNeeded:
                return .ready
            case .notReady(let cause):
                let elapsed = max(0, host.now() - startTime)
                switch policy.next(elapsed: elapsed, cause: cause, autoRestartsUsed: autoRestartsUsed) {
                case .wait:
                    var status = host.status()
                    status.voiceNote = policy.connectingNote
                    status.failure = nil
                    publish(phase: waitingPhase, failure: nil, status: status)
                    let remaining = policy.startupBudget - elapsed
                    let delay = min(policy.pollInterval, max(0.05, remaining))
                    do {
                        try await host.sleep(delay)
                    } catch {
                        return .cancelled
                    }
                case .fail, .restart:
                    return .failed(cause)
                }
            }
        }
        return .cancelled
    }

    private func installObservations(host: LAAEmployeeVoiceHost) {
        var cancellables = host.observe { [weak self] in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        if let failureCancellable = host.observeLocalLiveFailure?({ [weak self] cause in
            self?.handleSynchronousLocalLiveFailure(cause)
        }) {
            cancellables.append(failureCancellable)
        }
        if let minimizeCancellable = host.observeMinimize?({ [weak self] in
            self?.onMinimizeRequested?()
        }) {
            cancellables.append(minimizeCancellable)
        }
        observations = cancellables
    }

    private func handleSynchronousLocalLiveFailure(_ cause: LAACallFailureCause) {
        _ = maybeStartAutoRestart(cause: cause)
    }

    /// Attempts one automatic in-place restart of Local Live when eligible.
    /// Returns true if an automatic restart was started (suppressing `.failed` publication).
    private func maybeStartAutoRestart(cause: LAACallFailureCause) -> Bool {
        guard let context, let host, autoRestartTask == nil else { return false }
        guard host.isLocalLivePresented(), host.restartLocalLive != nil else { return false }
        let startTime = callStartTime ?? host.now()
        let elapsed = max(0, host.now() - startTime)
        guard policy.next(
            elapsed: elapsed,
            cause: cause,
            autoRestartsUsed: autoRestartsUsed,
            afterControllerFailure: true
        ) == .restart else {
            return false
        }
        guard host.beginRestartHandoff() else { return false }

        autoRestartsUsed += 1
        idleGraceTask?.cancel()
        idleGraceTask = nil

        var reconnectingStatus = host.status()
        reconnectingStatus.voiceNote = policy.connectingNote
        reconnectingStatus.failure = nil
        publish(phase: .reconnecting, failure: nil, status: reconnectingStatus)

        let expectedID = context.id
        autoRestartTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.context?.id == expectedID {
                    self.autoRestartTask = nil
                }
            }
            let readiness = await self.waitForLocalReadiness(
                context: context,
                host: host,
                waitingPhase: .reconnecting
            )
            guard !Task.isCancelled, self.context?.id == expectedID else {
                host.endRestartHandoff()
                return
            }
            switch readiness {
            case .cancelled:
                host.endRestartHandoff()
                return
            case .failed(let finalCause):
                host.endRestartHandoff()
                if self.connectedAt == nil { host.noteVoiceStartFailed() }
                self.publishFailure(finalCause, status: host.status())
                return
            case .ready:
                break
            }

            let restarted = await host.restartLocalLive?() ?? false
            guard !Task.isCancelled, self.context?.id == expectedID else {
                host.endRestartHandoff()
                return
            }
            if !restarted {
                host.endRestartHandoff()
                if self.connectedAt == nil { host.noteVoiceStartFailed() }
            }
            self.autoRestartTask = nil
            self.refresh()
        }
        return true
    }

    private func handleOpenFailure(_ result: LAAEmployeeVoiceOpenResult, host: LAAEmployeeVoiceHost) {
        switch result {
        case .ended:
            finish()
        case .failed:
            publishFailure(.unknown, status: host.status())
        case .failedCause(let cause):
            publishFailure(cause, status: host.status())
        case .refused(let reason):
            let cause = LAACallFailureCause.classify(LAACallFailureInput(detail: reason))
            publishFailure(cause, status: host.status())
        case .opened:
            break
        }
    }

    private func cancelRecoveryTasks() {
        autoRestartTask?.cancel()
        autoRestartTask = nil
        idleGraceTask?.cancel()
        idleGraceTask = nil
    }

    private func scheduleIdleGraceExpiry(after delay: TimeInterval, contextID: UUID, host: LAAEmployeeVoiceHost) {
        guard idleGraceTask == nil else { return }
        idleGraceTask = Task { @MainActor [weak self] in
            do {
                try await host.sleep(max(0.05, delay))
            } catch {
                return
            }
            guard let self, !Task.isCancelled, self.context?.id == contextID else { return }
            self.idleGraceTask = nil
            self.refresh()
        }
    }

    // MARK: - Refresh & Publish

    private func refresh() {
        guard let context, let host else { return }
        let status = host.status()
        if case .ended = status.phase {
            if autoRestartTask != nil {
                autoRestartTask?.cancel()
                autoRestartTask = nil
                host.endRestartHandoff()
            }
            finish()
            return
        }

        // An unscheduled `.idle` within 2 s of open or during an automatic restart reports `.connecting`.
        if status.isUnscheduledIdle {
            if autoRestartTask != nil {
                var connectingStatus = status
                connectingStatus.failure = nil
                publish(phase: .connecting, failure: nil, status: connectingStatus)
                return
            }
            if let openedAt {
                let elapsedSinceOpen = max(0, host.now() - openedAt)
                if elapsedSinceOpen < Self.openIdleGrace {
                    var connectingStatus = status
                    connectingStatus.failure = nil
                    publish(phase: .connecting, failure: nil, status: connectingStatus)
                    scheduleIdleGraceExpiry(after: Self.openIdleGrace - elapsedSinceOpen, contextID: context.id, host: host)
                    return
                }
            }
        } else {
            idleGraceTask?.cancel()
            idleGraceTask = nil
        }

        if autoRestartTask != nil {
            var reconnectingStatus = status
            reconnectingStatus.voiceNote = policy.connectingNote
            reconnectingStatus.failure = nil
            publish(phase: .reconnecting, failure: nil, status: reconnectingStatus)
            return
        }

        if case .failed(let raw) = status.phase {
            let cause = status.failure ?? LAACallFailureCause.classify(LAACallFailureInput(detail: raw))
            if maybeStartAutoRestart(cause: cause) {
                return
            }
            publishFailure(cause, status: status)
            return
        }

        publish(phase: status.phase, failure: nil, status: status)
    }

    private func finish() {
        guard let context else { return }
        cancelRecoveryTasks()
        observations.removeAll()
        self.context = nil
        callStartTime = nil
        openedAt = nil
        autoRestartsUsed = 0
        lastSnapshot = nil
        onUpdate?(LAAEmployeeCallSnapshot(context: context, phase: .ended))
    }

    private func publishFailure(_ cause: LAACallFailureCause, status: LAAEmployeeVoiceStatus) {
        var failedStatus = status
        failedStatus.voiceNote = nil
        failedStatus.failure = cause
        publish(phase: .failed(cause.message), failure: cause, status: failedStatus)
    }

    private func publish(phase: LAAEmployeeCallPhase, failure: LAACallFailureCause?, status: LAAEmployeeVoiceStatus) {
        guard let context else { return }
        if case .connected = phase, connectedAt == nil { connectedAt = Date() }
        let next = LAAEmployeeCallSnapshot(
            context: context,
            phase: phase,
            connectedAt: connectedAt,
            muted: status.muted,
            microphoneMode: status.microphoneMode,
            speaker: status.speaker,
            usesSystemRoutePicker: status.nativeRoute,
            audioLevel: status.level,
            speaking: status.speaking,
            activity: status.activity,
            routeLabel: status.routeLabel,
            voiceNote: status.voiceNote,
            failure: failure
        )
        guard next != lastSnapshot else { return }
        lastSnapshot = next
        onUpdate?(next)
    }
}

private extension LAAEmployeeVoiceHost {
    static func appState(_ app: AppState) -> LAAEmployeeVoiceHost {
        let audio = VoiceAudioSessionCoordinator.shared
        var ownsVoiceStart = false
        var ownedPlan: LAAEmployeeCallPlan?
        var preparedPlan = false
        var capturedCallStart: VoicePlacedCalls.StartResult?
        var activeRestartHandoffID: UUID?

        return LAAEmployeeVoiceHost(
            unavailable: { [weak app] in
                guard let app else { return "通話を準備中です" }
                return app.isVoiceCallInProgress || app.laaStaffCallPlan != nil
                    ? "別の通話を終了してください" : nil
            },
            consent: { [weak app] context in
                // Isolated uncensored Monet is hard-pinned to Mac mini Local Live
                // (never Gemini Live), so it never prompts for Gemini Live consent.
                if LAAStaff(profile: context.profile) == .monetUncensored { return nil }
                // The engine the Mac chose last. Local Live sends nothing to a
                // third party, so it asks nothing.
                if LAAStaff(profile: context.profile) != nil {
                    let engine = ownedPlan?.engine ?? LAAStaffCallEngineStore.shared.engine
                    return mode(for: engine).flatMap { LiveVoiceProviderConsent.missing($0) }
                }
                guard let app, let engine = app.configuredLiveVoiceEngine(profile: app.activeProfile),
                      let mode = mode(for: engine) else { return nil }
                return LiveVoiceProviderConsent.missing(mode)
            },
            grant: { [weak app] in app?.setLiveVoiceConsent(true, for: $0) },
            open: { [weak app] context in
                guard let app else { return .failedCause(.unknown) }
                if !preparedPlan {
                    ownsVoiceStart = false
                    guard app.isConnected else { return .failedCause(.macUnreachable) }
                    guard !app.isVoiceCallInProgress, app.laaStaffCallPlan == nil else { return .failedCause(.busy) }
                    guard app.conversationIdentityProfile == context.profile,
                          app.activeSessionId == context.conversationID else { return .failedCause(.unknown) }
                    var employeePlan: LAAEmployeeCallPlan?
                    if LAAStaff(profile: context.profile)?.supportsCalls == true {
                        guard let route = await app.laaStaffCallRoute(profile: context.profile, surface: .phone) else {
                            return Task.isCancelled ? .ended : .failedCause(.noEngine)
                        }
                        guard !Task.isCancelled else { return .ended }
                        guard app.isConnected else { return .failedCause(.macUnreachable) }
                        guard !app.isVoiceCallInProgress, app.laaStaffCallPlan == nil else { return .failedCause(.busy) }
                        guard app.conversationIdentityProfile == context.profile,
                              app.activeSessionId == context.conversationID else { return .failedCause(.unknown) }
                        guard let plan = app.laaEmployeeCallPlan(profile: context.profile, route: route) else {
                            return .failedCause(.noEngine)
                        }
                        if let provider = mode(for: plan.engine), LiveVoiceProviderConsent.missing(provider) != nil {
                            return .failedCause(.consentNeeded)
                        }
                        employeePlan = plan
                    }
                    ownedPlan = employeePlan
                    ownsVoiceStart = true
                    app.laaStaffCallPlan = employeePlan
                } else {
                    preparedPlan = false
                    guard !Task.isCancelled else {
                        if let ownedPlan, app.laaStaffCallPlan?.id == ownedPlan.id { app.laaStaffCallPlan = nil }
                        return .ended
                    }
                    guard app.isConnected else {
                        if let ownedPlan, app.laaStaffCallPlan?.id == ownedPlan.id { app.laaStaffCallPlan = nil }
                        return .failedCause(.macUnreachable)
                    }
                    guard !app.isVoiceCallInProgress,
                          app.laaStaffCallPlan?.id == ownedPlan?.id,
                          app.conversationIdentityProfile == context.profile,
                          app.activeSessionId == context.conversationID else {
                        if let ownedPlan, app.laaStaffCallPlan?.id == ownedPlan.id { app.laaStaffCallPlan = nil }
                        return .failedCause(app.isVoiceCallInProgress ? .busy : .unknown)
                    }
                }

                let employeePlan = ownedPlan
                var nativeCallWasActive = false
                let nativeCallObservation = app.$isPlacedPhoneCallActive.sink { active in
                    if active { nativeCallWasActive = true }
                }
                defer { nativeCallObservation.cancel() }
                let started = await app.openVoiceConversation(PendingVoiceIntent(
                    profile: app.activeProfile, startsFreshConversation: false, source: .composer))
                if !started, app.laaStaffCallPlan?.id == employeePlan?.id { app.laaStaffCallPlan = nil }
                guard !Task.isCancelled else {
                    if app.laaStaffCallPlan?.id == employeePlan?.id { app.laaStaffCallPlan = nil }
                    return .ended
                }
                if !started, nativeCallWasActive, !app.isPlacedPhoneCallActive { return .ended }
                guard started, app.isVoiceCallScreenPresented,
                      app.conversationIdentityProfile == context.profile,
                      context.conversationID == nil || app.activeSessionId == context.conversationID else {
                    if started, app.isVoiceCallScreenPresented {
                        app.endVoiceForPlacedCall()
                        app.voicePlacedCalls.voiceChanged(running: false)
                    }
                    if app.laaStaffCallPlan?.id == employeePlan?.id { app.laaStaffCallPlan = nil }
                    return .failedCause(app.isConnected ? .unknown : .macUnreachable)
                }
                capturedCallStart = app.voicePlacedCalls.currentVoiceStart
                return .opened(LAAEmployeeCallContext(id: context.id, profile: context.profile, name: context.name,
                                                       conversationID: app.activeSessionId ?? context.conversationID))
            },
            adopt: { [weak app] in
                guard let app, app.isVoiceCallScreenPresented || app.minimisedLiveVoice != nil else { return false }
                ownsVoiceStart = true
                ownedPlan = app.laaStaffCallPlan
                capturedCallStart = app.voicePlacedCalls.currentVoiceStart
                return true
            },
            status: { [weak app] in
                guard let app else { return LAAEmployeeVoiceStatus(phase: .ended) }
                return status(app, audio: audio)
            },
            observe: { [weak app] changed in
                guard let app else { return [] }
                var result = [app.objectWillChange.sink { _ in changed() },
                              app.voiceConversationController.objectWillChange.sink { _ in changed() },
                              audio.objectWillChange.sink { _ in changed() }]
                if app.showGeminiLiveSheet || app.minimisedLiveVoice == .geminiLive || app.laaCallHandoff != nil {
                    result.append(app.geminiLiveController.objectWillChange.sink { _ in changed() })
                }
                if app.showQwenLiveSheet || app.minimisedLiveVoice == .qwenLive {
                    result.append(app.qwenLiveController.objectWillChange.sink { _ in changed() })
                }
                if app.showGPTLiveSheet || app.minimisedLiveVoice == .gptLive {
                    result.append(app.gptLiveController.objectWillChange.sink { _ in changed() })
                }
                if app.showGrokLiveSheet || app.minimisedLiveVoice == .grokLive {
                    result.append(app.grokLiveController.objectWillChange.sink { _ in changed() })
                }
                if app.showLocalLiveSheet || app.minimisedLiveVoice == .localLive || app.laaCallHandoff != nil {
                    result.append(app.localLiveController.objectWillChange.sink { _ in changed() })
                    result.append(app.localLiveTurns.activityChanged.sink { _ in changed() })
                }
                return result
            },
            beginClassicListening: { [weak app] in app?.startDeferredVoiceSheetAutoListen() },
            mute: { [weak app] in app?.setVoiceMutedForNativeCall($0) },
            microphoneMode: { [weak app] mode in
                guard let app else { return }
                if app.isLocalLiveActive {
                    app.localLiveController.setMicrophoneMode(mode)
                } else if app.isGPTLiveActive, app.gptLiveController.billing == .subscription {
                    app.gptLiveController.setMicrophoneMode(mode)
                }
            },
            speaker: { audio.setConversationSpeaker($0) },
            end: { [weak app] in
                preparedPlan = false
                capturedCallStart = nil
                if let app, let handoffID = activeRestartHandoffID {
                    activeRestartHandoffID = nil
                    if app.laaCallHandoff?.id == handoffID { app.clearLAACallHandoff() }
                } else {
                    activeRestartHandoffID = nil
                }
                guard let app, ownsVoiceStart else { return }
                ownsVoiceStart = false
                guard app.laaStaffCallPlan == nil || app.laaStaffCallPlan?.id == ownedPlan?.id else { return }
                app.endVoiceForPlacedCall()
                // A failed live call may no longer be active or scheduled,
                // but its presentation and context still need full teardown.
                if app.laaCallHandoff != nil { app.clearLAACallHandoff() }
                if app.showGeminiLiveSheet || app.minimisedLiveVoice == .geminiLive { app.closeGeminiLiveConversation() }
                if app.showQwenLiveSheet || app.minimisedLiveVoice == .qwenLive { app.closeQwenLiveConversation() }
                if app.showGPTLiveSheet || app.minimisedLiveVoice == .gptLive { app.closeGPTLiveConversation() }
                if app.showGrokLiveSheet || app.minimisedLiveVoice == .grokLive { app.closeGrokLiveConversation() }
                if app.showLocalLiveSheet || app.minimisedLiveVoice == .localLive { app.closeLocalLiveConversation() }
                app.voicePlacedCalls.voiceChanged(running: false)
                app.laaStaffCallPlan = nil
            },
            prepareOpen: { [weak app] context in
                ownsVoiceStart = false
                ownedPlan = nil
                preparedPlan = false
                capturedCallStart = nil
                activeRestartHandoffID = nil
                guard let app else { return .failedCause(.unknown) }
                guard app.isConnected else { return .failedCause(.macUnreachable) }
                guard !app.isVoiceCallInProgress, app.laaStaffCallPlan == nil else { return .failedCause(.busy) }
                guard app.conversationIdentityProfile == context.profile,
                      app.activeSessionId == context.conversationID else { return .failedCause(.unknown) }
                var employeePlan: LAAEmployeeCallPlan?
                if LAAStaff(profile: context.profile)?.supportsCalls == true {
                    guard let route = await app.laaStaffCallRoute(profile: context.profile, surface: .phone) else {
                        return Task.isCancelled ? .ended : .failedCause(.noEngine)
                    }
                    guard !Task.isCancelled else { return .ended }
                    guard app.isConnected else { return .failedCause(.macUnreachable) }
                    guard !app.isVoiceCallInProgress, app.laaStaffCallPlan == nil else { return .failedCause(.busy) }
                    guard app.conversationIdentityProfile == context.profile,
                          app.activeSessionId == context.conversationID else { return .failedCause(.unknown) }
                    guard let plan = app.laaEmployeeCallPlan(profile: context.profile, route: route) else {
                        return .failedCause(.noEngine)
                    }
                    if let provider = mode(for: plan.engine), LiveVoiceProviderConsent.missing(provider) != nil {
                        return .failedCause(.consentNeeded)
                    }
                    employeePlan = plan
                }
                ownedPlan = employeePlan
                ownsVoiceStart = true
                preparedPlan = true
                app.laaStaffCallPlan = employeePlan
                return nil
            },
            clearPreparedOpen: { [weak app] in
                preparedPlan = false
                guard let app else { return }
                if let ownedPlan, app.laaStaffCallPlan?.id == ownedPlan.id {
                    app.laaStaffCallPlan = nil
                }
                ownsVoiceStart = false
            },
            checkLocalReadiness: { [weak app] _ in
                guard let app else { return .notReady(.unknown) }
                let needsLocalLive: Bool
                if app.showLocalLiveSheet {
                    needsLocalLive = true
                } else if let plan = ownedPlan ?? app.laaStaffCallPlan {
                    // Gemini Live plans are never delayed by local speech startup.
                    needsLocalLive = plan.activeVoiceEngine == .localLive
                } else {
                    needsLocalLive = app.configuredLiveVoiceEngine(profile: app.activeProfile) == .localLive
                }
                guard needsLocalLive else { return .notNeeded }
                guard app.isConnected else { return .notReady(.macUnreachable) }
                do {
                    let voiceStatus = try await app.localLiveClient.status()
                    if voiceStatus.available {
                        if let plan = ownedPlan ?? app.laaStaffCallPlan, let staff = LAAStaff(profile: plan.profile),
                           let snapshot = try await LAAStaffCallEngineStore.shared.speechSnapshot(for: staff),
                           !snapshot.canStart(staff) {
                            return .notReady(snapshot.missing.contains(staff.rawValue) ? .missingVoice : .speechSettings)
                        }
                        app.recordRecentLAALocalLiveStatus(voiceStatus)
                        return .ready
                    }
                    app.clearRecentLAALocalLiveStatus()
                    if voiceStatus.pluginMissing { return .notReady(.noEngine) }
                    let cause = LAACallFailureCause.classify(LAACallFailureInput(
                        isAppConnected: app.isConnected,
                        pluginMissing: voiceStatus.pluginMissing,
                        isLocalLiveStatusUnavailable: true,
                        detail: voiceStatus.reason
                    ))
                    return .notReady(cause)
                } catch {
                    app.clearRecentLAALocalLiveStatus()
                    return .notReady(classifyAppError(error, isAppConnected: app.isConnected))
                }
            },
            observeLocalLiveFailure: { [weak app] onFailure in
                guard let app, app.showLocalLiveSheet || app.laaCallHandoff != nil else {
                    return nil
                }
                return app.localLiveController.$phase.dropFirst().sink { [weak app] newPhase in
                    guard let app, app.showLocalLiveSheet else { return }
                    guard case .failed(let raw) = newPhase else { return }
                    let cause = classifyLiveControllerFailure(
                        raw: raw,
                        hostIssue: app.localLiveController.hostIssue,
                        awaitingConsent: app.localLiveController.awaitingConsent,
                        isAppConnected: app.isConnected,
                        isLocalLive: true
                    )
                    onFailure(cause)
                }
            },
            observeMinimize: { [weak app] onMinimize in
                guard let app else { return nil }
                return app.$laaMinimizeCallRequest.dropFirst().sink { _ in
                    onMinimize()
                }
            },
            isLocalLivePresented: { [weak app] in
                guard let app else { return false }
                return app.showLocalLiveSheet
            },
            beginRestartHandoff: { [weak app] in
                guard let app, app.showLocalLiveSheet, app.laaCallHandoff == nil else {
                    return false
                }
                let callStart = capturedCallStart ?? app.voicePlacedCalls.currentVoiceStart
                guard app.voicePlacedCalls.canStartVoice(callStart) else { return false }
                let handoff = LAACallHandoff(
                    id: UUID(),
                    planID: app.laaStaffCallPlan?.id ?? ownedPlan?.id ?? UUID(),
                    callStart: callStart
                )
                activeRestartHandoffID = handoff.id
                app.laaCallHandoff = handoff
                return true
            },
            endRestartHandoff: { [weak app] in
                guard let app, let id = activeRestartHandoffID else {
                    activeRestartHandoffID = nil
                    return
                }
                activeRestartHandoffID = nil
                if app.laaCallHandoff?.id == id { app.clearLAACallHandoff() }
            },
            restartLocalLive: { [weak app] in
                guard let app, let handoffID = activeRestartHandoffID else { return false }
                defer {
                    if activeRestartHandoffID == handoffID { activeRestartHandoffID = nil }
                    if app.laaCallHandoff?.id == handoffID { app.clearLAACallHandoff() }
                }
                guard app.showLocalLiveSheet, app.isConnected,
                      app.laaCallHandoff?.id == handoffID else { return false }
                let callStart = app.laaCallHandoff?.callStart ?? capturedCallStart ?? app.voicePlacedCalls.currentVoiceStart
                guard app.voicePlacedCalls.canStartVoice(callStart) else { return false }
                app.localLiveController.installInitialWidgetCaptureAuthorization(
                    app.voicePlacedCalls.captureAuthorization(nil, for: callStart) { [weak app] in
                        app?.closeLocalLiveConversation()
                    }
                )
                await app.localLiveController.start(preservingHoldMode: true)
                return true
            },
            noteVoiceStartFailed: { [weak app] in
                app?.notePlacedCallVoiceStartFailed()
            }
        )
    }

    static func mode(for engine: VoiceCallEngine) -> LiveVoiceModeName? {
        switch engine {
        case .geminiLive: return .geminiLive
        case .qwenLive: return .qwenLive
        case .gptLive: return .gptLive
        case .grokLive: return .grokLive
        case .localLive: return .localLive
        }
    }

    static func classifyAppError(_ error: Error, isAppConnected: Bool) -> LAACallFailureCause {
        if let bridgeError = error as? DashboardTicketBridgeError {
            switch bridgeError {
            case .signInRequired:
                return .authRejected
            case .notReady, .answeredAfterSwitch:
                return .macUnreachable
            case .http(let status, let detail):
                return LAACallFailureCause.classify(LAACallFailureInput(
                    isAppConnected: isAppConnected,
                    httpStatus: status,
                    detail: detail
                ))
            case .requestFailed(let detail):
                return LAACallFailureCause.classify(LAACallFailureInput(
                    isAppConnected: isAppConnected,
                    detail: detail
                ))
            case .oversizedResponse:
                return .unknown
            }
        }
        if let localError = error as? LocalLiveClientError {
            switch localError {
            case .unavailable(let detail):
                return LAACallFailureCause.classify(LAACallFailureInput(
                    isAppConnected: isAppConnected,
                    isLocalLiveStatusUnavailable: true,
                    detail: detail
                ))
            case .socketUnavailable:
                return .serviceStarting
            }
        }
        if let staffError = error as? LAAStaffCallError {
            return staffError == .noEngine ? .noEngine : LAACallFailureCause.classify(LAACallFailureInput(
                isAppConnected: isAppConnected,
                detail: staffError.reason
            ))
        }
        if let voiceError = error as? VoiceAudioError {
            if case .microphonePermissionDenied = voiceError { return .microphoneDenied }
            return LAACallFailureCause.classify(LAACallFailureInput(
                isAppConnected: isAppConnected,
                detail: voiceError.localizedDescription
            ))
        }
        if let httpError = error as? LAABridgeHTTPError {
            return LAACallFailureCause.classify(LAACallFailureInput(
                isAppConnected: isAppConnected,
                httpStatus: httpError.status,
                errorCodeString: httpError.code,
                detail: httpError.message
            ))
        }
        if let bridgeError = error as? LAABridgeError {
            switch bridgeError {
            case .revoked, .unauthorized, .forbidden:
                return .authRejected
            case .conflict:
                return .busy
            case .networkUnreachable, .timeout:
                return .macUnreachable
            case .unavailable:
                return .serviceStarting
            case .rateLimited:
                return .rateLimited
            case .other(let status, let code):
                return LAACallFailureCause.classify(LAACallFailureInput(
                    isAppConnected: isAppConnected,
                    httpStatus: status,
                    errorCodeString: code
                ))
            default:
                return .unknown
            }
        }
        return LAACallFailureCause.classify(error: error, isAppConnected: isAppConnected)
    }

    static func classifyLiveControllerFailure(
        raw: String,
        hostIssue: LiveVoiceHostIssue?,
        awaitingConsent: LiveVoiceModeName?,
        isAppConnected: Bool,
        isLocalLive: Bool
    ) -> LAACallFailureCause {
        if awaitingConsent != nil { return .consentNeeded }
        if hostIssue == .pluginMissing { return .noEngine }
        // A missing approved reference is not a transient connection failure.
        // Don't spend a recovery attempt or move the call to another voice.
        if isLocalLive, raw == LocalLiveSession.slotUnavailable { return .missingVoice }
        return LAACallFailureCause.classify(LAACallFailureInput(
            isAppConnected: isAppConnected,
            pluginMissing: hostIssue == .pluginMissing,
            isLocalLiveStatusUnavailable: isLocalLive && hostIssue == .notSetUp,
            detail: raw
        ))
    }

    static func status(_ app: AppState, audio: VoiceAudioSessionCoordinator) -> LAAEmployeeVoiceStatus {
        let phase: LAAEmployeeCallPhase
        var failure: LAACallFailureCause? = nil
        var isUnscheduledIdle = false
        var level: Float?
        var speaking = false
        var activity: LAAEmployeeCallActivity = .ready
        var microphoneMode: LiveMicrophoneMode?
        var routeLabel: String? = Self.plannedRouteLabel(app.laaStaffCallPlan)
        var voiceNote: String?
        if app.laaCallHandoff != nil {
            phase = .reconnecting
        } else if app.showVoiceSheet {
            if case .failed(let raw) = app.voiceConversationController.state,
               !app.voiceConversationController.failedForAudioInterruption {
                let cause = LAACallFailureCause.classify(LAACallFailureInput(
                    isAppConnected: app.isConnected,
                    detail: raw
                ))
                phase = .failed(cause.message)
                failure = cause
            } else {
                phase = .connected
                level = Float(VoiceLevelMeterMath.displayFraction(forLevel: app.voiceConversationController.microphoneLevel))
            }
            if routeLabel == nil { routeLabel = LAACallRouteCopy.callRouteClassic }
        } else if app.showGeminiLiveSheet || app.minimisedLiveVoice == .geminiLive {
            let mapped = livePhase(
                app.geminiLiveController.phase,
                scheduled: app.hasScheduledLiveVoiceStart,
                hostIssue: app.geminiLiveController.hostIssue,
                awaitingConsent: app.geminiLiveController.awaitingConsent,
                isAppConnected: app.isConnected,
                isLocalLive: false
            )
            phase = mapped.phase
            failure = mapped.failure
            isUnscheduledIdle = mapped.unscheduledIdle
            speaking = app.geminiLiveController.phase == .speaking
            routeLabel = LAACallRouteCopy.callRouteGeminiLive
        } else if app.showQwenLiveSheet || app.minimisedLiveVoice == .qwenLive {
            let mapped = livePhase(
                app.qwenLiveController.phase,
                scheduled: app.hasScheduledLiveVoiceStart,
                hostIssue: app.qwenLiveController.hostIssue,
                awaitingConsent: app.qwenLiveController.awaitingConsent,
                isAppConnected: app.isConnected,
                isLocalLive: false
            )
            phase = mapped.phase
            failure = mapped.failure
            isUnscheduledIdle = mapped.unscheduledIdle
            speaking = app.qwenLiveController.phase == .speaking
        } else if app.showGPTLiveSheet || app.minimisedLiveVoice == .gptLive {
            let mapped = gptLivePhase(
                app.gptLiveController.phase,
                isReconnecting: app.gptLiveController.isReconnecting,
                scheduled: app.hasScheduledLiveVoiceStart,
                awaitingConsent: app.gptLiveController.awaitingConsent,
                isAppConnected: app.isConnected
            )
            phase = mapped.phase
            failure = mapped.failure
            isUnscheduledIdle = mapped.unscheduledIdle
            speaking = app.gptLiveController.phase == .speaking
            activity = app.gptLiveController.callActivity
            if app.gptLiveController.billing == .subscription { microphoneMode = app.gptLiveController.microphoneMode }
            if voiceNote == nil { voiceNote = app.gptLiveController.voiceNote }
            routeLabel = LAACallRouteCopy.callRouteGPTLiveAPI
        } else if app.showGrokLiveSheet || app.minimisedLiveVoice == .grokLive {
            let mapped = livePhase(
                app.grokLiveController.phase,
                scheduled: app.hasScheduledLiveVoiceStart,
                hostIssue: app.grokLiveController.hostIssue,
                awaitingConsent: app.grokLiveController.awaitingConsent,
                isAppConnected: app.isConnected,
                isLocalLive: false
            )
            phase = mapped.phase
            failure = mapped.failure
            isUnscheduledIdle = mapped.unscheduledIdle
            speaking = app.grokLiveController.phase == .speaking
        } else if app.showLocalLiveSheet || app.minimisedLiveVoice == .localLive {
            let mapped = livePhase(
                app.localLiveController.phase,
                scheduled: app.hasScheduledLiveVoiceStart,
                hostIssue: app.localLiveController.hostIssue,
                awaitingConsent: app.localLiveController.awaitingConsent,
                isAppConnected: app.isConnected,
                isLocalLive: true
            )
            phase = mapped.phase
            failure = mapped.failure
            isUnscheduledIdle = mapped.unscheduledIdle
            speaking = app.localLiveController.phase == .speaking
            microphoneMode = app.localLiveController.microphoneMode
            let turns = app.localLiveTurns
            if turns.isFollowingReply && !speaking { activity = .thinking }
            else if app.localLiveController.phase == .listening { activity = .listening }
            voiceNote = turns.allStaffOutcome?.line
            routeLabel = app.laaStaffCallPlan?.isIsolatedUncensoredCall == true
                ? LAACallRouteCopy.callRouteLocalLiveIsolated
                : LAACallRouteCopy.callRouteLocalLive
        } else {
            phase = .ended
        }
        return LAAEmployeeVoiceStatus(
            phase: phase,
            muted: app.nativeCallVoiceMuted ?? false,
            microphoneMode: microphoneMode,
            speaker: audio.conversationSpeakerChosen,
            nativeRoute: audio.isInNativeCall,
            level: level,
            speaking: speaking,
            activity: activity,
            routeLabel: routeLabel,
            voiceNote: voiceNote,
            failure: failure,
            isUnscheduledIdle: isUnscheduledIdle
        )
    }

    static func plannedRouteLabel(_ plan: LAAEmployeeCallPlan?) -> String? {
        guard let plan else { return nil }
        switch plan.activeVoiceEngine {
        case .localLive:
            return plan.isIsolatedUncensoredCall
                ? LAACallRouteCopy.callRouteLocalLiveIsolated
                : LAACallRouteCopy.callRouteLocalLive
        case .geminiLive:
            return LAACallRouteCopy.callRouteGeminiLive
        case .gptLive:
            return LAACallRouteCopy.callRouteGPTLiveAPI
        case .qwenLive, .grokLive, .none:
            return nil
        }
    }

    static func gptLivePhase(
        _ phase: GPTLiveConversationController.Phase,
        isReconnecting: Bool,
        scheduled: Bool,
        awaitingConsent: LiveVoiceModeName? = nil,
        isAppConnected: Bool = true
    ) -> (phase: LAAEmployeeCallPhase, failure: LAACallFailureCause?, unscheduledIdle: Bool) {
        switch phase {
        case .idle:
            if scheduled { return (.connecting, nil, false) }
            let cause: LAACallFailureCause = isAppConnected ? .unknown : .macUnreachable
            return (.failed(cause.message), cause, true)
        case .connecting:
            return (isReconnecting ? .reconnecting : .connecting, nil, false)
        case .listening, .speaking, .paused:
            return (isReconnecting ? .reconnecting : .connected, nil, false)
        case .ending:
            return (.ending, nil, false)
        case .failed(let raw):
            let cause = classifyLiveControllerFailure(
                raw: raw,
                hostIssue: nil,
                awaitingConsent: awaitingConsent,
                isAppConnected: isAppConnected,
                isLocalLive: false
            )
            return (.failed(cause.message), cause, false)
        }
    }

    static func livePhase(
        _ phase: GeminiLiveConversationController.Phase,
        scheduled: Bool,
        hostIssue: LiveVoiceHostIssue? = nil,
        awaitingConsent: LiveVoiceModeName? = nil,
        isAppConnected: Bool = true,
        isLocalLive: Bool = false
    ) -> (phase: LAAEmployeeCallPhase, failure: LAACallFailureCause?, unscheduledIdle: Bool) {
        switch phase {
        case .idle:
            if scheduled { return (.connecting, nil, false) }
            let cause: LAACallFailureCause = isAppConnected ? .unknown : .macUnreachable
            return (.failed(cause.message), cause, true)
        case .connecting:
            return (.connecting, nil, false)
        case .reconnecting:
            return (.reconnecting, nil, false)
        case .listening, .speaking, .paused:
            return (.connected, nil, false)
        case .ending:
            return (.ending, nil, false)
        case .failed(let raw):
            let cause = classifyLiveControllerFailure(
                raw: raw,
                hostIssue: hostIssue,
                awaitingConsent: awaitingConsent,
                isAppConnected: isAppConnected,
                isLocalLive: isLocalLive
            )
            return (.failed(cause.message), cause, false)
        }
    }
}
#endif
