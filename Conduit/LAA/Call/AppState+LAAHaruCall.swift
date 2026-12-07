#if LAA_BUILD
import Combine
import Foundation
import OSLog

private let haruCallLogger = Logger(subsystem: "com.laa.hortensia", category: "HaruCall")

/// Bridges a synchronous Haru failure -> fallback engine handoff so `VoicePlacedCalls`
/// never tears down CallKit during the engine swap (Mythos B15).
struct LAACallHandoff: Equatable {
    let id: UUID
    let planID: UUID
    let callStart: VoicePlacedCalls.StartResult?
}

enum LAAHaruCloseReason {
    case userEnded
    case boundary
    case fallback
}

/// Inert job supervisor for Haru calls: guarantees Haru never reads or triggers
/// Hermes background jobs, attached chats, host tools, or callback watches.
@MainActor
private final class HaruInertJobSupervisor: GeminiLiveJobSupervising {
    var jobs: [VoiceBackgroundJob] { [] }
    var listedJobs: [VoiceBackgroundJob] { [] }
    var liveThread: VoiceThreadTarget? { nil }

    func startJob(instructions: String, profile: String?, joinsCall: Bool, onJobCreated: (@MainActor (UUID) -> Void)?) async -> String {
        "Not available on this call."
    }
    func statusSummary() -> String { "" }
    func cancelAll() async -> String { "" }
    func cancel(jobID: UUID) async -> String? { nil }
    func markOutcomeDelivered(jobID: UUID) {}
    func holdOutcome(jobID: UUID) {}
    func takePendingNoticeForJob() -> (notice: VoiceBackgroundJobNotice, jobID: UUID)? { nil }
    func returnUndeliveredNotice(jobID: UUID) {}
    func noticeSent(jobID: UUID) {}
    func startThreadTurn(request: String) -> (jobID: UUID?, refusal: String?) { (nil, "Not available on this call.") }
    func namesOtherProfile(_ instructions: String) -> Bool { false }
    func lastThreadReply() async -> String? { nil }
    @discardableResult
    func showOnScreen(title: String, markdown: String, cards: [[String: Any]]) -> VoiceScreenCard? { nil }
    func takePendingChatContext() -> String? { nil }
}

@MainActor
extension AppState {
    var isLAAHaruActive: Bool {
        (laaHaruControllerCreated && laaHaruController.isActive) || (laaHaruCallShown && laaHaruStartTask != nil)
    }

    func makeLAAHaruController() -> GeminiLiveConversationController {
        // Mandatory AEC on every route so full-duplex speaker barge-in works cleanly without feedback.
        let audio = LiveVoiceAudioSelector(
            wantsEchoCancellation: { true },
            makeStandard: { [weak self] in
                let echo = EchoCancellingLiveVoiceAudio(outputSampleRate: HaruLiveProtocol.outputSampleRate)
                self?.laaHaruAudioRetained = echo
                return (echo.input, echo.output)
            },
            makeEchoCancelling: { [weak self] in
                let echo = EchoCancellingLiveVoiceAudio(outputSampleRate: HaruLiveProtocol.outputSampleRate)
                self?.laaHaruAudioRetained = echo
                return (echo.input, echo.output)
            }
        )
        let controller = GeminiLiveConversationController(
            makeSession: { [weak self] in
                let provider = self?.laaHaruGrantProvider ?? HaruBridgeGrantClient()
                let socketFactory = self?.laaHaruSocketFactory ?? { URLSessionHaruRelaySocket(url: $0, token: $1) }
                let voiceSlot = self?.laaStaffCallPlan?.voiceSlot
                let requireStaffVoice = LAAStaffCallEngineStore.shared.config.haruRequireStaffVoice
                let session = HaruLiveSession(
                    grantProvider: provider,
                    allowedRelayHosts: { LAAStaffCallEngineStore.shared.config.haruRelayHosts },
                    voiceSlot: voiceSlot,
                    requireStaffVoice: requireStaffVoice,
                    makeSocket: socketFactory
                )
                session.onFatalFailure = { [weak self] kind in
                    self?.laaHaruCallFailed(kind)
                }
                session.onTrace = { LiveCallTrace.shared.note($0) }
                return session
            },
            availability: { .available(model: "haru") },
            tools: GeminiLiveToolBridge(
                supervisor: HaruInertJobSupervisor(),
                webSearch: nil,
                memory: nil,
                holdsJobCalls: false,
                opensChats: false
            ),
            input: audio.input,
            output: audio.output,
            routePolicy: { .fullDuplex },
            endConversationPhrases: { [] },
            openingPrompt: { nil }
        )
        controller.onEndConversation = { [weak self] in
            self?.closeLAAHaruCall(reason: .userEnded)
        }
        controller.startsMuted = { [weak self] in
            self?.hermesCallStartsMuted ?? false
        }
        controller.traceName = "Haru Live"
        return controller
    }

    /// Starts a Haru full-duplex employee call under strict non-confidential / non-recording guardrails.
    /// Never calls `beginVoiceCallRecording` or attaches to `voiceBackgroundJobSupervisor`.
    @discardableResult
    func openLAAHaruCall(initialCaptureAuthorization: WidgetInitialCaptureAuthorization? = nil) -> Bool {
        guard isConnected else { return false }
        stopOtherVoiceModesBeforeLAAHaru()
        showSidebar = false
        laaHaruFallbackNotice = nil
        laaHaruCallShown = true
        if !laaHaruController.isActive || activeVoiceCallScope?.isHaru != true {
            captureVoiceCallScope(engine: nil, isHaru: true)
        }
        if !laaHaruController.isActive {
            let callStart = voicePlacedCalls.currentVoiceStart
            let startToken = UUID()
            laaHaruStartToken = startToken
            laaHaruController.installInitialWidgetCaptureAuthorization(
                voicePlacedCalls.captureAuthorization(initialCaptureAuthorization, for: callStart) { [weak self] in
                    guard let self, self.laaHaruStartToken == startToken else { return }
                    self.laaHaruStartTask?.cancel()
                    self.laaHaruStartTask = nil
                    self.laaHaruStartToken = nil
                }
            )
            CarPlayVoiceCoordinator.shared.conversationStartingOnPhone(in: self)
            laaHaruStartTask?.cancel()
            laaHaruStartTask = Task { @MainActor [weak self] in
                guard let self, self.laaHaruStartToken == startToken, self.laaHaruCallShown else { return }
                await self.laaHaruController.start()
                if self.laaHaruStartToken == startToken {
                    self.laaHaruStartTask = nil
                    self.laaHaruStartToken = nil
                }
            }
        }
        return true
    }

    func closeLAAHaruCall(reason: LAAHaruCloseReason) {
        laaHaruStartTask?.cancel()
        laaHaruStartTask = nil
        laaHaruStartToken = nil
        if laaHaruControllerCreated {
            laaHaruController.stop()
        }
        laaHaruCallShown = false
        if reason != .fallback {
            clearLAACallHandoff()
            laaHaruFallbackNotice = nil
            if laaStaffCallPlan?.isHaru == true {
                laaStaffCallPlan = nil
            }
            clearVoiceCallScope(isHaru: true)
            LAAStaffCallActivityController.shared.reconcile(hasActiveCall: hasActiveVoiceCallEngine)
        }
    }

    /// Boundary teardown (disconnect, sign-out, profile switch, or another voice mode taking over).
    func stopLAAHaruCallForBoundary() {
        guard laaHaruCallShown || isLAAHaruActive || laaCallHandoff != nil else { return }
        closeLAAHaruCall(reason: .boundary)
    }

    /// Synchronous MainActor fallback from Haru to the plan's standard phone engine
    /// (`local_live` or `gemini_live`), preserving CallKit ownership via `laaCallHandoff`.
    func laaHaruCallFailed(_ kind: HaruFailureKind) {
        guard laaHaruCallShown || isLAAHaruActive else { return }
        guard laaCallHandoff == nil else { return }
        guard let plan = laaStaffCallPlan, plan.isHaru else {
            closeLAAHaruCall(reason: .userEnded)
            return
        }

        if kind != .busy {
            laaHaruOptInStore.recordFailureCooldown()
        }

        let fallbackEngine = plan.haruFallbackEngine
        let savedVoice = fallbackEngine.flatMap {
            LAAEmployeeCallVoice.saved(in: loadVoiceProfilePreferences(profile: plan.profile), engine: $0)
        }
        guard let fallbackPlan = plan.fallingBackFromHaru(savedVoice: savedVoice) else {
            haruCallLogger.notice("Haru call failed (\(String(describing: kind), privacy: .public)) with no fallback engine")
            closeLAAHaruCall(reason: .userEnded)
            return
        }

        // Pin CallKit before tearing down Haru so VoicePlacedCalls never hangs up across the swap (B15).
        let callStart = voicePlacedCalls.currentVoiceStart
        let handoff = LAACallHandoff(id: UUID(), planID: plan.id, callStart: callStart)
        laaCallHandoff = handoff
        switch kind {
        case .busy:
            laaHaruFallbackNotice = LAAHaruCopy.busyBanner
        case .voiceSlotUnavailable:
            laaHaruFallbackNotice = LAAHaruCopy.voiceSlotUnavailableBanner
        case .unavailable, .badGrant, .handshakeTimeout, .authRejected, .connectionLost, .sessionExpired:
            laaHaruFallbackNotice = LAAHaruCopy.fallbackBanner
        }
        haruCallLogger.notice("Haru failed (\(String(describing: kind), privacy: .public)); falling back to \(fallbackPlan.engine.rawValue, privacy: .public)")

        closeLAAHaruCall(reason: .fallback)

        // If CallKit already ended the call while Haru was failing, do not start fallback.
        if let callStart = handoff.callStart, !voicePlacedCalls.canStartVoice(callStart) {
            clearLAACallHandoff()
            laaStaffCallPlan = nil
            clearVoiceCallScope(isHaru: true)
            LAAStaffCallActivityController.shared.reconcile(hasActiveCall: hasActiveVoiceCallEngine)
            return
        }

        laaStaffCallPlan = fallbackPlan
        captureVoiceCallScope(engine: fallbackPlan.engine, isHaru: false, profile: fallbackPlan.profile, dashboardID: fallbackPlan.dashboardID)
        let thread: VoiceThreadTarget? = (fallbackPlan.profile == activeProfile) ? liveVoiceThreadForOpenChat() : nil
        let opened: Bool
        switch fallbackPlan.engine {
        case .localLive:
            opened = openLocalLiveConversation(attachingTo: thread)
        case .geminiLive:
            opened = openGeminiLiveConversation(attachingTo: thread)
        case .qwenLive, .gptLive, .grokLive:
            opened = false
        }

        guard opened else {
            clearLAACallHandoff()
            laaStaffCallPlan = nil
            clearVoiceCallScope(engine: fallbackPlan.engine)
            notePlacedCallVoiceStartFailed()
            LAAStaffCallActivityController.shared.reconcile(hasActiveCall: hasActiveVoiceCallEngine)
            return
        }

        monitorLAACallHandoffCompletion(handoff: handoff, fallbackEngine: fallbackPlan.engine)
    }

    private func monitorLAACallHandoffCompletion(handoff: LAACallHandoff, fallbackEngine: VoiceCallEngine) {
        laaCallHandoffCancellable?.cancel()
        laaCallHandoffTimeoutTask?.cancel()

        let controller: GeminiLiveConversationController = (fallbackEngine == .geminiLive)
            ? geminiLiveController
            : localLiveController

        if controller.phase != .idle {
            clearLAACallHandoff()
            return
        }

        laaCallHandoffCancellable = controller.$phase.sink { [weak self] phase in
            guard let self, self.laaCallHandoff?.id == handoff.id else { return }
            if phase != .idle {
                self.clearLAACallHandoff()
            }
        }
        laaCallHandoffTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard let self, !Task.isCancelled, self.laaCallHandoff?.id == handoff.id else { return }
            self.clearLAACallHandoff()
        }
    }

    /// One-shot background start request when Haru is eligible, stopped, and `autoStart` is enabled.
    /// Records auto-start cooldown synchronously before spawning so rapid calls never double-start.
    @discardableResult
    func requestLAAHaruAutoStartIfNeeded(
        cooldown: Duration = LAAHaruOptInStore.defaultAutoStartCooldown
    ) -> Task<Void, Never>? {
        guard !laaHaruOptInStore.isAutoStartCoolingDown else { return nil }
        laaHaruOptInStore.recordAutoStartCooldown(duration: cooldown)
        let provider = laaHaruGrantProvider ?? HaruBridgeGrantClient()
        let optIn = laaHaruOptInStore
        return Task { @MainActor in
            do {
                let result = try await provider.requestStart()
                haruCallLogger.notice("Haru auto-start requested (state: \(result.state, privacy: .public))")
            } catch let httpError as LAABridgeHTTPError where httpError.status == 429 || httpError.code == "haru_cu_cap" {
                optIn.recordFailureCooldown()
                haruCallLogger.notice("Haru auto-start blocked by CU cap")
            } catch let bridgeError as LAABridgeError {
                switch bridgeError {
                case .rateLimited:
                    optIn.recordFailureCooldown()
                    haruCallLogger.notice("Haru auto-start blocked by CU cap")
                case .other(let status, let code) where status == 429 || code == "haru_cu_cap":
                    optIn.recordFailureCooldown()
                    haruCallLogger.notice("Haru auto-start blocked by CU cap")
                default:
                    haruCallLogger.notice("Haru auto-start failed")
                }
            } catch {
                haruCallLogger.notice("Haru auto-start failed")
            }
        }
    }

    func clearLAACallHandoff() {
        laaCallHandoffCancellable?.cancel()
        laaCallHandoffCancellable = nil
        laaCallHandoffTimeoutTask?.cancel()
        laaCallHandoffTimeoutTask = nil
        if laaCallHandoff != nil {
            laaCallHandoff = nil
        }
    }
}
#endif
