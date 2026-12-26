#if LAA_BUILD
import Foundation
import Combine

struct LAAEmployeeCallContext: Equatable {
    let id: UUID
    let profile: String
    let name: String
    let conversationID: String?

    init(id: UUID = UUID(), profile: String, name: String, conversationID: String?) {
        self.id = id
        self.profile = profile
        self.name = name
        self.conversationID = conversationID
    }
}

enum LAAEmployeeCallPhase: Equatable {
    case connecting, reconnecting, connected, ending, ended, failed(String)

    var isOngoing: Bool {
        switch self {
        case .connecting, .reconnecting, .connected, .ending: return true
        case .ended, .failed: return false
        }
    }
}

enum LAAEmployeeCallActivity: Equatable {
    case ready, listening, thinking
}

struct LAAEmployeeCallSnapshot: Equatable {
    let context: LAAEmployeeCallContext
    var phase: LAAEmployeeCallPhase
    var connectedAt: Date? = nil
    var muted = false
    var microphoneMode: LiveMicrophoneMode? = nil
    var speaker = false
    /// Native calls use the system route picker instead of the app's speaker toggle.
    var usesSystemRoutePicker = false
    /// nil means the active voice engine has no measured level available.
    var audioLevel: Float? = nil
    /// The employee is talking now; only the live engines report this.
    var speaking = false
    var activity: LAAEmployeeCallActivity = .ready
    /// Active call route surfaced on the call screen (Local Live or Gemini Live).
    var routeLabel: String? = nil
    /// A server may not apply the requested voice; do not hide that fact.
    var voiceNote: String? = nil
    /// Classified failure cause when `phase` is `.failed`.
    var failure: LAACallFailureCause? = nil
}

/// The adapter follows the existing voice and CallKit path; it must report
/// confirmed state rather than pretending a control succeeded.
@MainActor
protocol LAAEmployeeCallControlling: AnyObject {
    var unavailableReason: String? { get }
    var onUpdate: ((LAAEmployeeCallSnapshot) -> Void)? { get set }
    func requiredConsent(for context: LAAEmployeeCallContext) -> LiveVoiceModeName?
    func grantConsent(_ mode: LiveVoiceModeName)
    func start(_ context: LAAEmployeeCallContext)
    func setMuted(_ muted: Bool)
    func setMicrophoneMode(_ mode: LiveMicrophoneMode)
    func setSpeaker(_ speaker: Bool)
    func end()
}

extension LAAEmployeeCallControlling {
    func setMicrophoneMode(_ mode: LiveMicrophoneMode) {}
    func requiredConsent(for context: LAAEmployeeCallContext) -> LiveVoiceModeName? { nil }
    func grantConsent(_ mode: LiveVoiceModeName) {}
}

struct LAAEmployeeCallConsent: Identifiable {
    let id = UUID()
    let mode: LiveVoiceModeName
}

enum LAAHoldInputSource: Hashable {
    case gesture, key, accessibility
}

enum LAAHoldGateAction: Equatable {
    case none, engage, release
}

/// Deterministic hold-to-talk gate shared by the call and chat input controls.
/// It tracks every active press source so interleaved finger/key input keeps
/// the microphone open until the last source releases, and drops stale
/// releases from an earlier call or a cancelled hold.
struct LAAHoldInputGate {
    private(set) var callID: UUID?
    private var sources: Set<LAAHoldInputSource> = []
    private var confirmedHeld = false

    mutating func reset() { self = Self() }

    mutating func begin(callID: UUID, source: LAAHoldInputSource,
                        snapshot: LAAEmployeeCallSnapshot, sceneActive: Bool) -> LAAHoldGateAction {
        guard sceneActive, snapshot.context.id == callID, snapshot.phase == .connected,
              !snapshot.muted, let mode = snapshot.microphoneMode, mode != .handsFree else {
            return .none
        }
        if self.callID != callID {
            reset()
            self.callID = callID
        }
        let first = sources.isEmpty
        if mode == .held { confirmedHeld = true }
        sources.insert(source)
        return first && mode == .waiting ? .engage : .none
    }

    mutating func end(callID: UUID, source: LAAHoldInputSource) -> LAAHoldGateAction {
        guard self.callID == callID, sources.remove(source) != nil, sources.isEmpty else { return .none }
        confirmedHeld = false
        return .release
    }

    mutating func cancel(callID: UUID? = nil) -> LAAHoldGateAction {
        if let callID, self.callID != callID { return .none }
        guard !sources.isEmpty else { return .none }
        sources.removeAll()
        confirmedHeld = false
        return .release
    }

    mutating func sync(snapshot: LAAEmployeeCallSnapshot?, sceneActive: Bool) -> LAAHoldGateAction {
        guard let snapshot else { return cancel() }
        if self.callID != snapshot.context.id {
            reset()
            callID = snapshot.context.id
            return .none
        }
        if snapshot.microphoneMode == .held { confirmedHeld = true }
        let canHold = sceneActive && snapshot.phase == .connected && !snapshot.muted
            && snapshot.microphoneMode != nil && snapshot.microphoneMode != .handsFree
        if !canHold { return cancel() }
        if confirmedHeld && snapshot.microphoneMode != .held { return cancel() }
        return .none
    }
}

@MainActor
final class LAAEmployeeCallCoordinator: ObservableObject {
    @Published private(set) var snapshot: LAAEmployeeCallSnapshot? {
        didSet { LAAStaffCallActivityController.shared.follow(snapshot) }
    }
    @Published var isShowingCall = false
    @Published var consentRequest: LAAEmployeeCallConsent?
    private var pendingContext: LAAEmployeeCallContext?
    private var consentAccepted = false
    private var retryTask: Task<Void, Never>?
    private var minimizeObservation: AnyCancellable?
    private var holdGate = LAAHoldInputGate()
    var retryWaitTimeout: TimeInterval = 3
    var retryPollInterval: Duration = .milliseconds(50)
    let control: LAAEmployeeCallControlling

    init(control: LAAEmployeeCallControlling) {
        self.control = control
        control.onUpdate = { [weak self] update in self?.receive(update) }
        if let voiceControl = control as? LAAEmployeeVoiceControl {
            voiceControl.onMinimizeRequested = { [weak self] in self?.showChat() }
        }
    }

    deinit {
        Task { @MainActor in
            let active = AppStateRuntimeRegistry.shared.existing?.hasActiveVoiceCallEngine ?? false
            LAAStaffCallActivityController.shared.reconcile(hasActiveCall: active)
        }
    }

    var unavailableReason: String? { control.unavailableReason }

    func bindVoiceControl(_ appState: AppState) {
        minimizeObservation = appState.$laaMinimizeCallRequest.dropFirst().sink { [weak self] _ in
            self?.showChat()
        }
        guard let voiceControl = control as? LAAEmployeeVoiceControl else { return }
        objectWillChange.send()
        voiceControl.bind(appState)
    }

    /// Existing voice entry points retain their engine and CallKit ownership;
    /// only their phone presentation is adopted by the LAA call screen.
    func adoptVoiceIfNeeded(_ appState: AppState) {
        guard snapshot == nil, consentRequest == nil,
              let voiceControl = control as? LAAEmployeeVoiceControl else { return }
        minimizeObservation = appState.$laaMinimizeCallRequest.dropFirst().sink { [weak self] _ in
            self?.showChat()
        }
        voiceControl.bind(appState)
        let thread = appState.voiceBackgroundJobSupervisor.liveThread
        let identity = Self.existingIdentity(activeProfile: appState.activeVoiceCallProfile,
                                             conversationProfile: appState.conversationIdentityProfile,
                                             conversationID: appState.activeSessionId,
                                             employeeProfile: appState.laaStaffCallPlan?.profile,
                                             isClassic: appState.showVoiceSheet, thread: thread)
        let profile = identity.profile
        let name = LAAStaff(profile: profile)?.name
            ?? (profile == "default" ? LAACopy.agent : appState.profileDisplayName(profile))
        let context = LAAEmployeeCallContext(profile: profile, name: name, conversationID: identity.conversationID)
        holdGate.reset()
        snapshot = LAAEmployeeCallSnapshot(context: context, phase: .connecting)
        isShowingCall = true
        if !voiceControl.adopt(context) {
            snapshot = nil
            isShowingCall = false
        }
    }

    static func existingIdentity(activeProfile: String, conversationProfile: String, conversationID: String?,
                                 employeeProfile: String?, isClassic: Bool,
                                 thread: VoiceThreadTarget?) -> (profile: String, conversationID: String?) {
        let profile = employeeProfile ?? thread?.profile ?? (isClassic ? conversationProfile : activeProfile)
        if let thread {
            let id = conversationID.flatMap { thread.owns(sessionID: $0) ? $0 : nil }
                ?? thread.storedSessionID ?? thread.runtimeSessionID
            return (profile, id)
        }
        return (profile, isClassic ? conversationID : nil)
    }

    /// Every employee chat call button uses the same identity and call surface.
    @discardableResult
    func startEmployeeConversation(_ appState: AppState) -> Bool {
        let profile = appState.conversationIdentityProfile
        guard let employee = LAAStaff(profile: profile), employee.supportsCalls else { return false }
        if let context = snapshot?.context, context.profile == profile,
           context.conversationID == appState.activeSessionId {
            showCall()
        } else {
            guard appState.laaStaffCallPlan == nil else { return false }
            start(profile: profile, name: employee.name, conversationID: appState.activeSessionId)
        }
        return true
    }

    func start(profile: String, name: String, conversationID: String?) {
        guard control.unavailableReason == nil, snapshot == nil,
              consentRequest == nil, pendingContext == nil else { return }
        let context = LAAEmployeeCallContext(profile: profile, name: name, conversationID: conversationID)
        if let mode = control.requiredConsent(for: context) {
            pendingContext = context
            consentRequest = LAAEmployeeCallConsent(mode: mode)
            return
        }
        start(context)
    }

    func answerConsent(_ allowed: Bool) {
        guard let request = consentRequest, pendingContext != nil else { return }
        consentAccepted = allowed
        if allowed { control.grantConsent(request.mode) }
        consentRequest = nil
    }

    func consentDidDismiss() {
        let context = consentAccepted ? pendingContext : nil
        pendingContext = nil
        consentAccepted = false
        consentRequest = nil
        if let context { start(context) }
    }

    private func start(_ context: LAAEmployeeCallContext) {
        // Another entry point may have started while consent was on screen.
        guard control.unavailableReason == nil, snapshot == nil else { return }
        holdGate.reset()
        snapshot = LAAEmployeeCallSnapshot(context: context, phase: .connecting)
        isShowingCall = true
        control.start(context)
    }

    func receive(_ update: LAAEmployeeCallSnapshot) {
        // A late callback from a previous call must not replace the current one.
        guard let current = snapshot, update.context.id == current.context.id else { return }
        // Once ending starts, a delayed connection or level callback must not
        // resurrect the call. The adapter can still report end or failure.
        if case .ending = current.phase {
            switch update.phase {
            case .ending, .ended, .failed: break
            case .connecting, .reconnecting, .connected: return
            }
        }
        if case .failed = current.phase {
            switch update.phase {
            case .ended, .failed: break
            case .connecting, .reconnecting, .connected, .ending: return
            }
        }
        if case .ended = update.phase {
            applyHold(holdGate.sync(snapshot: nil, sceneActive: true))
            snapshot = nil
            isShowingCall = false
        } else {
            snapshot = update
            applyHold(holdGate.sync(snapshot: update, sceneActive: true))
        }
    }

    func setMicrophoneMode(_ next: LiveMicrophoneMode, callID: UUID) {
        guard let snapshot, snapshot.context.id == callID, let mode = snapshot.microphoneMode,
              mode.permits(next, ready: snapshot.phase == .connected, muted: snapshot.muted) else { return }
        control.setMicrophoneMode(next)
    }

    func holdDown(_ source: LAAHoldInputSource, callID: UUID, sceneActive: Bool = true) {
        guard let snapshot, snapshot.context.id == callID else { return }
        applyHold(holdGate.begin(callID: callID, source: source, snapshot: snapshot, sceneActive: sceneActive))
    }

    func holdUp(_ source: LAAHoldInputSource, callID: UUID) {
        applyHold(holdGate.end(callID: callID, source: source))
    }

    func cancelHold(callID: UUID? = nil) {
        let action = holdGate.cancel(callID: callID)
        if action == .release {
            applyHold(action)
        } else if let snapshot, snapshot.microphoneMode == .held,
                  callID == nil || snapshot.context.id == callID {
            control.setMicrophoneMode(.waiting)
        }
    }

    private func applyHold(_ action: LAAHoldGateAction) {
        switch action {
        case .none:
            break
        case .engage:
            guard let snapshot, snapshot.context.id == holdGate.callID else { return }
            setMicrophoneMode(.held, callID: snapshot.context.id)
        case .release:
            guard let snapshot, snapshot.context.id == holdGate.callID,
                  snapshot.microphoneMode == .held || snapshot.microphoneMode == .waiting else { return }
            control.setMicrophoneMode(.waiting)
        }
    }

    func showChat() {
        cancelHold()
        isShowingCall = false
    }
    func showCall() {
        guard let snapshot else { return }
        cancelHold(callID: snapshot.context.id)
        isShowingCall = true
    }
    func toggleMute() { if let snapshot { control.setMuted(!snapshot.muted) } }
    func toggleSpeaker() { if let snapshot { control.setSpeaker(!snapshot.speaker) } }

    /// One-tap retry from a retryable failure: keeps the same employee and conversation,
    /// publishes `.connecting` with a fresh context first so the old `.ended` is ignored,
    /// tears down the previous attempt, waits up to 3 s for availability, and starts directly
    /// without prompting for consent a second time.
    func retry() {
        guard snapshot?.failure?.retryable == true else { return }
        restartFailedCall()
    }

    // The Mac may resolve a different engine after the cached preflight.
    // Answer on the active call surface, never behind its full-screen cover.
    func missingConsent(for call: LAAEmployeeCallSnapshot) -> LiveVoiceModeName? {
        guard case .failed = call.phase, call.failure == .consentNeeded,
              snapshot?.context.id == call.context.id else { return nil }
        return control.requiredConsent(for: call.context)
    }

    func allowAndReconnect(_ mode: LiveVoiceModeName, for call: LAAEmployeeCallSnapshot) {
        guard missingConsent(for: call) == mode else { return }
        control.grantConsent(mode)
        guard control.requiredConsent(for: call.context) == nil else { return }
        restartFailedCall()
    }

    private func restartFailedCall() {
        guard let current = snapshot,
              case .failed = current.phase,
              consentRequest == nil,
              pendingContext == nil else { return }
        let next = LAAEmployeeCallContext(
            profile: current.context.profile,
            name: current.context.name,
            conversationID: current.context.conversationID
        )
        retryTask?.cancel()
        retryTask = nil
        holdGate.reset()
        snapshot = LAAEmployeeCallSnapshot(context: next, phase: .connecting)
        isShowingCall = true
        control.end()
        if control.unavailableReason == nil {
            control.start(next)
            return
        }
        let timeout = retryWaitTimeout
        let poll = retryPollInterval
        retryTask = Task { @MainActor [weak self] in
            let start = ContinuousClock.now
            let limit = Duration.seconds(timeout)
            while !Task.isCancelled {
                guard let self, self.snapshot?.context.id == next.id else { return }
                if self.control.unavailableReason == nil {
                    self.retryTask = nil
                    self.control.start(next)
                    return
                }
                if !(start.duration(to: .now) < limit) {
                    self.retryTask = nil
                    let cause: LAACallFailureCause = .busy
                    self.snapshot = LAAEmployeeCallSnapshot(
                        context: next,
                        phase: .failed(cause.message),
                        failure: cause
                    )
                    return
                }
                do {
                    try await Task.sleep(for: poll)
                } catch {
                    return
                }
            }
        }
    }

    func end() {
        guard let snapshot else { return }
        cancelHold(callID: snapshot.context.id)
        if let retryTask {
            retryTask.cancel()
            self.retryTask = nil
            control.end()
            self.snapshot = nil
            isShowingCall = false
            return
        }
        if case .ending = snapshot.phase { return }
        if case .failed = snapshot.phase {
            control.end()
            self.snapshot = nil
            isShowingCall = false
        } else {
            self.snapshot?.phase = .ending
            control.end()
        }
    }
}
#endif
