#if LAA_BUILD
import Foundation
import Combine
import os
/// Owns only a read-only preview. Live connection/profile state is never
/// changed just to show a cached conversation for another employee.
@MainActor
final class LAAEmployeeChatPreview: ObservableObject {
    @Published private(set) var presentation: OfflineChatPresentation?
    @Published private(set) var failure: String?
    private(set) var recoversAfterTransportLoss = false
    @Published var queuedSend: PendingComposerSend?
    private(set) var workspace: WidgetWorkspaceID?
    private(set) var preferredSessionID: String?
    var queueTargetSessionID: String? {
        guard let workspace else { return nil }
        if let presentation, presentation.dashboardID == workspace.dashboardID, presentation.profile == workspace.profile,
           let cachedID = presentation.composerSessionID { return cachedID }
        return preferredSessionID
    }

    func canQueue(_ text: String, isComposing: Bool) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let target = queueTargetSessionID, !target.isEmpty,
              target != ComposerDraftKey.newConversationSessionID else { return false }
        return (failure == nil || recoversAfterTransportLoss) && queuedSend == nil && !isComposing && !text.isEmpty
            && AppState.parseSlashCommand(text) == nil
    }
    private var generation = 0
    private var read: Task<Void, Never>?
    /// This open's phase timings (D-25); nil between opens.
    private(set) var metrics: LAAEmployeeOpenMetrics?
    /// How the next open is counted (AppState sets it from the scene).
    var nextScenario: LAAEmployeeOpenMetrics.Scenario = .cold
    var networkClass: @MainActor () -> LAAEmployeeOpenMetrics.NetworkClass = { .wifi }

    /// The rows the opening screen draws, exactly: the owner's and the
    /// employee's visible turns with something to read, hiding internal
    /// Session/Bridge rows via `LAAChatVisibility.shows`. Its empty check
    /// (the 132 pt avatar) uses the same list, so system, tool, and internal
    /// rows can never hide the avatar and leave the body blank (D-25).
    nonisolated static func renderable(_ messages: [ChatMessage]) -> [ChatMessage] {
        messages.filter { message in
            switch message.role {
            case .user, .assistant, .partial:
                return LAAChatVisibility.shows(message)
                    && (!message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || (message.role == .user && message.attachments?.isEmpty == false))
            default:
                return false
            }
        }
    }

    struct WarmKey: Hashable {
        let dashboardID: UUID
        let profile: String
        let sessionID: String?
    }

    /// Copies read ahead for the staff, so a tap shows one at once (D-25).
    /// Keyed per `(dashboardID, profile, sessionID)` in `warmedBySession` so
    /// Monet's Direct, All Staff, and 定期実行 never clobber each other, with
    /// `warmed` as the per-workspace fallback.
    private(set) static var warmed: [WidgetWorkspaceID: OfflineChatPresentation] = [:]
    private(set) static var warmedBySession: [WarmKey: OfflineChatPresentation] = [:]
    private static var warming: Task<Void, Never>?

    /// Reads every seated employee's copy for `dashboardID` off the main
    /// actor (launch, and each return to the app).
    static func prewarm(dashboardID: UUID, directory: URL,
                        preferredSessionID: @escaping (String) -> String? = { _ in nil }) {
        let profiles = LAAStaff.allCases.map { "laa-\($0.rawValue)" }
        let preferred = Dictionary(uniqueKeysWithValues: profiles.map { ($0, preferredSessionID($0)) })
        warming?.cancel()
        warming = Task {
            let loaded = await Task.detached(priority: .utility) {
                var copies: [WidgetWorkspaceID: OfflineChatPresentation] = [:]
                var bySession: [WarmKey: OfflineChatPresentation] = [:]
                let store = OfflineChatCacheStore(directory: directory)
                for profile in profiles {
                    if Task.isCancelled { break }
                    let workspace = WidgetWorkspaceID(dashboardID: dashboardID, profile: profile)
                    let preferredID = preferred[profile] ?? nil
                    if let copy = LAAEmployeeChatPreview.load(workspace: workspace, directory: directory,
                                       preferredSessionID: preferredID) {
                        copies[workspace] = copy
                        if let sid = copy.displayedSessionID {
                            bySession[WarmKey(dashboardID: dashboardID, profile: profile, sessionID: sid)] = copy
                        }
                    }
                    if let snapshot = store.load(dashboardID: dashboardID, profile: profile) {
                        for entry in snapshot.transcripts {
                            if Task.isCancelled { break }
                            let key = WarmKey(dashboardID: dashboardID, profile: profile, sessionID: entry.sessionID)
                            if bySession[key] != nil { continue }
                            if let copy = LAAEmployeeChatPreview.load(workspace: workspace, directory: directory,
                                                                      preferredSessionID: entry.sessionID),
                               copy.displayedSessionID == entry.sessionID {
                                bySession[key] = copy
                            }
                        }
                    }
                }
                return (copies, bySession)
            }.value
            guard !Task.isCancelled else { return }
            warmed = warmed.filter { $0.key.dashboardID != dashboardID }.merging(loaded.0) { $1 }
            warmedBySession = warmedBySession.filter { $0.key.dashboardID != dashboardID }.merging(loaded.1) { $1 }
        }
    }

    static func forgetWarmed() {
        warming?.cancel()
        warming = nil
        warmed = [:]
        warmedBySession = [:]
    }

    func noteComposerEditable() {
        metrics?.mark(.composerEditable)
    }

    /// A connection step on the way (the connection timeline's labels).
    func noteConnectionStep(_ label: String) {
        guard let phase = LAAEmployeeOpenMetrics.phase(forConnectionStep: label) else { return }
        metrics?.mark(phase)
    }

    func noteModelInfo() {
        metrics?.mark(.modelInfo)
    }

    private func finishMetrics(_ outcome: WidgetLaunchOutcome?) {
        guard var metrics, !metrics.isFinished else { return }
        let name: String
        switch outcome {
        case .handled: name = "handled"
        case .failed: name = "failed"
        case .superseded: name = "superseded"
        case .deferred: name = "deferred"
        case nil: name = "ended"
        }
        metrics.finish(outcome: name)
        self.metrics = metrics
        LAAEmployeeOpenMetrics.latest = metrics
        LAAEmployeeOpenMetrics.log.notice("\(metrics.summary, privacy: .public)")
        onMetricsFinished?(metrics)
    }

    var onMetricsFinished: (@MainActor (LAAEmployeeOpenMetrics) -> Void)?
    private static let log = OSLog(subsystem: "com.laa.performance", category: .pointsOfInterest)
    private var interval: OSSignpostID?

    // A cold ticket, profile catalog and native history resume share the
    // same bounded launch budget; eight seconds cancelled healthy 5G opens.
    static let timeout: Duration = WidgetLaunchCoordinator.launchTimeout
    static let unavailable = "Macの会話サービスから応答がありません。接続を確認して再試行してください。"

    func begin(workspace: WidgetWorkspaceID, directory: URL, preferredSessionID: String?) {
        if self.workspace != workspace || self.preferredSessionID != preferredSessionID { clear() }
        self.workspace = workspace
        self.preferredSessionID = preferredSessionID
        recoversAfterTransportLoss = false
        failure = nil
        if interval == nil {
            let interval = OSSignpostID(log: Self.log)
            self.interval = interval
            os_signpost(.begin, log: Self.log, name: "EmployeeConversationOpen", signpostID: interval)
            metrics = LAAEmployeeOpenMetrics(scenario: nextScenario, networkClass: networkClass())
            nextScenario = .switch
        }
        // Retry the transport without flashing away this employee's copy or
        // moving a reserved send to the new-chat draft while disk is read.
        guard presentation == nil, read == nil else { return }
        // A copy read ahead shows in this same frame; the read below still
        // replaces it with the newest one on disk.
        let sessionWarm = preferredSessionID.flatMap {
            Self.warmedBySession[WarmKey(dashboardID: workspace.dashboardID, profile: workspace.profile, sessionID: $0)]
        }
        if let warm = sessionWarm ?? Self.warmed[workspace],
           Self.acceptsWarmCopy(warm, preferredSessionID: preferredSessionID) {
            presentation = warm
            metrics?.mark(.cachedTranscript)
            if let interval {
                os_signpost(.event, log: Self.log, name: "EmployeeCachedTranscriptReady", signpostID: interval)
            }
        }
        let generation = generation
        read = Task { [weak self] in
            let presentation = await Task.detached(priority: .userInitiated) {
                Self.load(workspace: workspace, directory: directory, preferredSessionID: preferredSessionID)
            }.value
            guard let self, !Task.isCancelled, self.generation == generation else { return }
            self.read = nil
            if let presentation {
                let first = self.presentation == nil
                if self.presentation != presentation { self.presentation = presentation }
                if let sid = presentation.displayedSessionID ?? preferredSessionID {
                    Self.warmedBySession[WarmKey(dashboardID: workspace.dashboardID, profile: workspace.profile, sessionID: sid)] = presentation
                }
                if preferredSessionID == nil || Self.warmed[workspace] == nil {
                    Self.warmed[workspace] = presentation
                }
                if first {
                    self.metrics?.mark(.cachedTranscript)
                    if let interval = self.interval {
                        os_signpost(.event, log: Self.log, name: "EmployeeCachedTranscriptReady", signpostID: interval)
                    }
                }
            }
        }
    }

    func noteLiveReady() {
        metrics?.mark(.liveReady)
        if let interval {
            os_signpost(.event, log: Self.log, name: "EmployeeLiveChatReady", signpostID: interval)
        }
    }

    func finish(_ outcome: WidgetLaunchOutcome?, recoversAfterTransportLoss: Bool = false) {
        finishMetrics(outcome)
        if let interval {
            os_signpost(.end, log: Self.log, name: "EmployeeConversationOpen", signpostID: interval)
            self.interval = nil
        }
        if case .failed(let reason) = outcome {
            // Keep the employee and their copy on screen. Clearing it would
            // expose the previous employee's still-connected conversation.
            self.recoversAfterTransportLoss = recoversAfterTransportLoss
            failure = reason
        } else {
            clear()
        }
    }

    /// The socket dropped after this open had already failed: the next
    /// connection opens it again.
    func noteTransportLost() {
        if failure != nil { recoversAfterTransportLoss = true }
    }

    func clear() {
        finishMetrics(nil)
        metrics = nil
        if let interval {
            os_signpost(.end, log: Self.log, name: "EmployeeConversationOpen", signpostID: interval)
            self.interval = nil
        }
        generation &+= 1
        read?.cancel()
        read = nil
        workspace = nil
        preferredSessionID = nil
        presentation = nil
        recoversAfterTransportLoss = false
        failure = nil
    }

    /// Whether a copy read ahead may show for `preferredSessionID`: it is
    /// that chat's copy, or the chat has no copy of its own, so the read
    /// below falls back to the last chat (`load`) the same way. Rejecting
    /// it there left the opening frame empty until the read finished.
    nonisolated static func acceptsWarmCopy(_ warm: OfflineChatPresentation, preferredSessionID: String?) -> Bool {
        guard let preferredSessionID else { return true }
        return warm.composerSessionID == preferredSessionID
            || warm.snapshot.transcript(for: preferredSessionID) == nil
    }

    nonisolated static func load(workspace: WidgetWorkspaceID, directory: URL,
                                 preferredSessionID: String?) -> OfflineChatPresentation? {
        let log = OSLog(subsystem: "com.laa.performance", category: .pointsOfInterest)
        let signpost = OSSignpostID(log: log)
        os_signpost(.begin, log: log, name: "EmployeeCachedTranscript", signpostID: signpost)
        defer { os_signpost(.end, log: log, name: "EmployeeCachedTranscript", signpostID: signpost) }
        let store = OfflineChatCacheStore(directory: directory)
        guard let snapshot = store.load(dashboardID: workspace.dashboardID, profile: workspace.profile) else { return nil }
        // A dashboard employee chat must not substitute a bot/cron transcript
        // or the `定期実行` routines channel for a generic Monet fallback.
        let chatSessions = snapshot.sessions.filter { $0.source == .chat }
        let chatIDs = Set(chatSessions.map(\.id))
        let nonRoutineChatIDs = Set(
            chatSessions.filter {
                !LAACopy.Groups.isRoutinesTitle($0.title)
            }.map(\.id)
        )
        let allowedIDs: Set<String> = {
            if let preferredSessionID, chatIDs.contains(preferredSessionID) { return chatIDs }
            return nonRoutineChatIDs.isEmpty ? chatIDs : nonRoutineChatIDs
        }()
        let candidates = [preferredSessionID, snapshot.lastSessionID].compactMap { $0 }
            + snapshot.transcripts.map(\.sessionID)
        var fallback: OfflineCachedTranscript?
        for candidate in candidates where allowedIDs.contains(candidate) && snapshot.transcript(for: candidate) != nil {
            guard let transcript = store.loadTranscript(candidate, dashboardID: workspace.dashboardID, profile: workspace.profile) else { continue }
            if preferredSessionID == candidate || !Self.renderable(transcript.messages.map(\.chatMessage)).isEmpty {
                return TranscriptPerf.withoutRecording {
                    OfflineChatPresentation(dashboardID: workspace.dashboardID, profile: workspace.profile,
                                            snapshot: snapshot, displayedTranscript: transcript)
                }
            }
            if fallback == nil { fallback = transcript }
        }
        guard let transcript = fallback else { return nil }
        return TranscriptPerf.withoutRecording {
            OfflineChatPresentation(dashboardID: workspace.dashboardID, profile: workspace.profile,
                                    snapshot: snapshot, displayedTranscript: transcript)
        }
    }
}
#endif
