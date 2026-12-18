#if LAA_BUILD
import Foundation

/// Retain CallKit ownership across Local Live recovery only.
struct LAACallHandoff: Equatable {
    let id: UUID
    let planID: UUID
    let callStart: VoicePlacedCalls.StartResult?
}

// Source compatibility with AppState's legacy stored properties. There is
// deliberately no provider API, audio device, grant, socket or dial path.
protocol HaruGrantProviding: AnyObject {}
protocol HaruRelaySocket: AnyObject {}
enum LAAHaruCloseReason { case userEnded }

@MainActor
private final class RetiredCall: GeminiLiveSessionControlling, GeminiLiveAudioInput, GeminiLiveAudioOutput {
    var onEvent: (@MainActor (GeminiLiveProtocol.ServerEvent) -> Void)?
    var onStateChange: (@MainActor (GeminiLiveSession.State) -> Void)?
    var onConnectionReplaced: (@MainActor () -> Void)?
    var onChunk: (@MainActor (Data) -> Void)?
    var onInterrupted: (@MainActor () -> Void)?
    let isReady = false
    let isPlaying = false
    func requestPermission() async -> Bool { false }
    func start() {}
    func stop() {}
    func interrupt() {}
    func setMuted(_ muted: Bool) {}
    func play(_ pcm: Data, sampleRate: Double) throws { throw CancellationError() }
    func send(_ message: LiveVoiceClientMessage, onSent: (@MainActor () -> Void)?, onFailure: (@MainActor () -> Void)?) { onFailure?() }
}

@MainActor
extension AppState {
    var isLAAHaruActive: Bool { false }

    func makeLAAHaruController() -> GeminiLiveConversationController {
        let inert = RetiredCall()
        return GeminiLiveConversationController(
            makeSession: { inert }, availability: { .unavailable(reason: nil) },
            tools: GeminiLiveToolBridge(supervisor: voiceBackgroundJobSupervisor, webSearch: nil, memory: nil,
                                        holdsJobCalls: false, opensChats: false),
            input: inert, output: inert, routePolicy: { .fullDuplex },
            endConversationPhrases: { [] }, openingPrompt: { nil })
    }

    func openLAAHaruCall(initialCaptureAuthorization: WidgetInitialCaptureAuthorization? = nil) -> Bool { false }

    func closeLAAHaruCall(reason: LAAHaruCloseReason) {
        stopLAAHaruCallForBoundary()
        clearLAACallHandoff()
    }

    func stopLAAHaruCallForBoundary() {
        laaHaruStartTask?.cancel()
        laaHaruStartTask = nil
        laaHaruStartToken = nil
        if laaHaruCallShown { laaHaruCallShown = false }
        if laaHaruFallbackNotice != nil { laaHaruFallbackNotice = nil }
        if activeVoiceCallScope?.isHaru == true { clearVoiceCallScope(isHaru: true) }
    }

    func clearLAACallHandoff() {
        laaCallHandoffCancellable?.cancel()
        laaCallHandoffCancellable = nil
        laaCallHandoffTimeoutTask?.cancel()
        laaCallHandoffTimeoutTask = nil
        if laaCallHandoff != nil { laaCallHandoff = nil }
    }
}
#endif
