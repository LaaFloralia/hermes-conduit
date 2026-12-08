#if LAA_BUILD
import Combine
import Foundation
import OSLog

private let laaWorkSubmissionLog = Logger(subsystem: "com.laa.hortensia", category: "WorkSubmission")

enum LAAWorkSubmissionAction: Equatable {
    case create
    case followUp
    case resume
}

enum LAAWorkSubmissionPhase: Equatable {
    case submitting
    case reconciling
}

/// Classified client/server failure for Session creation and in-Session prompt sends.
/// Preserves the exact failure class (decode vs timeout vs transport vs HTTP vs cancel)
/// instead of collapsing everything into a generic unconfirmed error.
enum LAAWorkSubmissionFailure: Equatable {
    case definiteRefusal(LAABridgeHTTPError)
    case decodeMismatch(status: Int, requestId: String?, summary: String)
    case timeout(seconds: TimeInterval)
    case connectionLost(code: Int)
    case networkUnreachable(code: Int?)
    case serverError(LAABridgeHTTPError)
    case cancelled
    case authOrConfig(LAABridgeError)
    case other

    static func classify(_ error: Error) -> Self {
        if let detailed = error as? LAABridgeDetailedError {
            switch detailed.kind {
            case .decodeMismatch(let status, let requestId, let summary):
                return .decodeMismatch(status: status, requestId: requestId, summary: summary)
            case .timeout(let seconds):
                return .timeout(seconds: seconds)
            case .connectionLost(let code):
                return .connectionLost(code: code)
            case .networkUnreachable(let code):
                return .networkUnreachable(code: code)
            case .invalidHTTPResponse:
                return .decodeMismatch(status: 0, requestId: nil, summary: "non-HTTP response")
            }
        }
        if let http = error as? LAABridgeHTTPError {
            return LAAWorkHTTP.outcomeUnknown(http) ? .serverError(http) : .definiteRefusal(http)
        }
        if error is CancellationError {
            return .cancelled
        }
        if let bridge = error as? LAABridgeError {
            switch bridge {
            case .invalidResponse:
                return .decodeMismatch(status: 0, requestId: nil, summary: "invalidResponse")
            case .networkUnreachable:
                return .networkUnreachable(code: nil)
            case .timeout:
                return .timeout(seconds: 20)
            case .unavailable, .other(503, _):
                return .connectionLost(code: 503)
            default:
                return .authOrConfig(bridge)
            }
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cancelled:
                return .cancelled
            case .timedOut:
                return .timeout(seconds: 90)
            case .networkConnectionLost, .cannotLoadFromNetwork:
                return .connectionLost(code: urlError.code.rawValue)
            default:
                return .networkUnreachable(code: urlError.code.rawValue)
            }
        }
        return .other
    }

    /// True when the Bridge may already have accepted the request and read-only
    /// reconciliation should run before reporting an unconfirmed outcome.
    var shouldAutoReconcile: Bool {
        switch self {
        case .decodeMismatch, .timeout, .connectionLost, .networkUnreachable, .serverError, .cancelled, .other:
            return true
        case .definiteRefusal, .authOrConfig:
            return false
        }
    }

    var diagnosticTag: String {
        switch self {
        case .definiteRefusal(let http): return "refusal:\(http.status):\(http.code ?? "-")"
        case .decodeMismatch(let status, _, let summary): return "decode:\(status):\(summary)"
        case .timeout(let seconds): return "timeout:\(Int(seconds))s"
        case .connectionLost(let code): return "connection_lost:\(code)"
        case .networkUnreachable(let code): return "unreachable:\(code.map(String.init) ?? "-")"
        case .serverError(let http): return "server:\(http.status):\(http.code ?? "-")"
        case .cancelled: return "cancelled"
        case .authOrConfig(let err): return "auth_or_config:\(err)"
        case .other: return "other"
        }
    }

    func userMessage(for action: LAAWorkSubmissionAction) -> String {
        switch self {
        case .definiteRefusal(let http), .serverError(let http):
            return LAAWorkHTTP.message(http)
        case .decodeMismatch:
            return "Macの応答形式を読み取れませんでした。Macの記録を確認して同じIDで再試行できます。"
        case .timeout:
            return "Macからの応答が時間切れになりました。Macの記録を確認して同じIDで再試行できます。"
        case .connectionLost:
            return "通信が途中で切れました。Macの記録を確認して同じIDで再試行できます。"
        case .networkUnreachable:
            return LAABridgeError.networkUnreachable.japaneseText
        case .cancelled:
            return "通信が中断されました。Macの記録を確認して同じIDで再試行できます。"
        case .authOrConfig(let err):
            return err.japaneseText
        case .other:
            switch action {
            case .create: return "開始結果を確認できませんでした。"
            case .followUp: return "送信結果を確認できませんでした。"
            case .resume: return "後継セッションを確認できませんでした。"
            }
        }
    }
}

struct LAAWorkSessionSubmissionTransport {
    let writeSession: @MainActor (_ path: String, _ body: Data, _ key: LAABridgeIdempotencyKey) async throws -> LAAWorkSession
    let findByRequestID: @MainActor (_ requestID: String) async throws -> [LAAWorkSession]
    let readSession: @MainActor (_ sessionID: String) async throws -> LAAWorkSession
    let sleep: @MainActor (_ milliseconds: UInt64) async -> Void

    static let reconcileReadTimeout: TimeInterval = 35

    @MainActor static func live(_ bridge: LAABridgeSession) -> Self {
        Self(
            writeSession: { path, body, key in
                try await LAAWorkHTTP.writeDetailed(bridge, path: path, body: body, key: key)
            },
            // Reconcile reads keep the exact failure class: a slow answer is a
            // timeout, not "Macに届きません" (2026-12-08). They get a longer
            // budget than the 20 s default because they decide whether to retry.
            findByRequestID: { requestID in
                let path = LAAWorkPresentation.path("/v1/sessions", query: [URLQueryItem(name: "requestId", value: requestID)])
                let page: LAABridgeResponse<LAAWorkPage<LAAWorkSession>> = try await bridge.requestDetailed(
                    method: "GET", path: path, timeout: Self.reconcileReadTimeout)
                return page.data.items
            },
            readSession: { sessionID in
                let session: LAABridgeResponse<LAAWorkSession> = try await bridge.requestDetailed(
                    method: "GET", path: "/v1/sessions/\(sessionID)", timeout: Self.reconcileReadTimeout)
                return session.data
            },
            sleep: { ms in
                guard ms > 0 else { return }
                try? await Task.sleep(for: .milliseconds(Int(ms)))
            }
        )
    }
}

/// View-independent coordinator that owns in-flight Work session creations and
/// in-session prompt sends so SwiftUI sheet/view dismissal never aborts an
/// accepted POST, and ambiguous failures automatically reconcile read-only
/// against the Bridge before surfacing an unconfirmed state.
@MainActor
final class LAAWorkSessionSubmissionCoordinator: ObservableObject {
    static let shared = LAAWorkSessionSubmissionCoordinator()
    nonisolated static let defaultReconcileDelaysMs: [UInt64] = [0, 450, 1000]
    /// Backoff for a manual "確認・同じ依頼を再試行" whose read-only check fails
    /// on the network: one dropped or slow read must not leave it unconfirmed.
    nonisolated static let defaultPreCheckRetryDelaysMs: [UInt64] = [0, 1200, 3000]
    var preCheckRetryDelaysMs: [UInt64] = defaultPreCheckRetryDelaysMs

    enum CreateOutcome {
        case confirmed(LAAWorkSession, reconciled: Bool)
        case rejected(LAABridgeHTTPError, message: String, restoredDraft: Bool)
        case unconfirmed(LAAWorkSubmissionFailure, message: String)
        case localFailure(String)
    }

    enum MessageOutcome {
        case confirmed(LAAWorkSession, mode: LAAWorkMessageForm.Mode, heldEngineDown: Bool, reconciled: Bool)
        case rejected(LAABridgeHTTPError, message: String, restoredDraft: Bool)
        case unconfirmed(LAAWorkSubmissionFailure, message: String)
        case localFailure(String)
    }

    private struct CreateRequestIdentity: Decodable {
        let requestId: String
    }

    @Published private(set) var phases: [UUID: LAAWorkSubmissionPhase] = [:]
    private var createTasks: [UUID: Task<CreateOutcome, Never>] = [:]
    private var messageTasks: [UUID: Task<MessageOutcome, Never>] = [:]

    func phase(for submissionID: UUID) -> LAAWorkSubmissionPhase? {
        phases[submissionID]
    }

    func hasActivePhase(for ids: [UUID]) -> LAAWorkSubmissionPhase? {
        for id in ids {
            if let phase = phases[id] { return phase }
        }
        return nil
    }

    /// Deterministically checks whether the Bridge already accepted a follow-up
    /// `messageId` (either already delivered in `recentSentMessageIds` or held
    /// in `queue.items`) from a read-only `GET /v1/sessions/:id` snapshot.
    static func isMessageAccepted(_ messageId: String, in session: LAAWorkSession) -> (accepted: Bool, heldEngineDown: Bool) {
        if let row = session.queue?.items?.first(where: { $0.id == messageId }) {
            return (true, row.reason == "engine_unreachable")
        }
        if session.recentSentMessageIds?.contains(messageId) == true {
            return (true, false)
        }
        return (false, false)
    }

    // MARK: - New Session Creation

    func submitCreate(
        _ item: ComposerDraftStore.Submission,
        drafts: ComposerDraftStore,
        transport: LAAWorkSessionSubmissionTransport,
        reconcileDelaysMs: [UInt64] = defaultReconcileDelaysMs
    ) async -> CreateOutcome {
        if let existing = createTasks[item.id] {
            return await existing.value
        }
        let task = Task { @MainActor [weak self] () -> CreateOutcome in
            guard let self else { return .localFailure("開始処理を継続できませんでした。") }
            defer {
                self.phases.removeValue(forKey: item.id)
                self.createTasks.removeValue(forKey: item.id)
            }
            return await self.runCreate(item, drafts: drafts, transport: transport,
                                        reconcileFirst: false, reconcileDelaysMs: reconcileDelaysMs)
        }
        createTasks[item.id] = task
        return await task.value
    }

    func reconcileCreate(
        _ item: ComposerDraftStore.Submission,
        drafts: ComposerDraftStore,
        transport: LAAWorkSessionSubmissionTransport,
        reconcileDelaysMs: [UInt64] = defaultReconcileDelaysMs
    ) async -> CreateOutcome {
        if let existing = createTasks[item.id] {
            return await existing.value
        }
        let task = Task { @MainActor [weak self] () -> CreateOutcome in
            guard let self else { return .localFailure("開始確認を継続できませんでした。") }
            defer {
                self.phases.removeValue(forKey: item.id)
                self.createTasks.removeValue(forKey: item.id)
            }
            return await self.runCreate(item, drafts: drafts, transport: transport,
                                        reconcileFirst: true, reconcileDelaysMs: reconcileDelaysMs)
        }
        createTasks[item.id] = task
        return await task.value
    }

    /// What sheet-open reconciliation does with one persisted unknown launch.
    enum PersistedLaunchVerdict: Equatable {
        /// The Bridge recorded it (running, stopped or archived): clear it quietly.
        case finish
        /// Still undecided: the owner can confirm, retry or discard it.
        case keep
        /// Can never be confirmed or retried: clear it so it does not stay forever.
        case drop
    }

    enum PersistedLaunchLookup: Equatable { case found, notFound, failed }

    /// `lookup` is nil when the saved request cannot be read back at all. A
    /// launch the Bridge never recorded stays only while it can still be
    /// retried; an offline lookup never clears anything.
    nonisolated static func persistedLaunchVerdict(_ lookup: PersistedLaunchLookup?, canRepeat: Bool) -> PersistedLaunchVerdict {
        switch lookup {
        case nil: return .drop
        case .found: return .finish
        case .failed: return .keep
        case .notFound: return canRepeat ? .keep : .drop
        }
    }

    /// Quietly checks persisted unknown launch submissions on sheet open. Any
    /// request already created on the Bridge (including one stopped or
    /// archived since) is finished and cleared without firing any POST or
    /// hijacking the current draft; one that can never be confirmed or
    /// retried is dropped (2026-12-07: a launch card stayed on top for good).
    @discardableResult
    func reconcilePersistedLaunches(
        key: ComposerDraftKey,
        drafts: ComposerDraftStore,
        transport: LAAWorkSessionSubmissionTransport,
        now: Date = Date()
    ) async -> [LAAWorkSession] {
        let items = LAAWorkDrafts.unknownPendingAll(drafts, key: key)
        var resolved: [LAAWorkSession] = []
        for item in items {
            // A transferred (quarantined) record is never looked up or dropped here.
            guard createTasks[item.id] == nil, item.personalOrigin == nil else { continue }
            var lookup: PersistedLaunchLookup?
            var found: LAAWorkSession?
            if let (body, _) = LAAWorkDrafts.originalRequest(item),
               let identity = try? JSONDecoder().decode(CreateRequestIdentity.self, from: body) {
                do {
                    found = try await lookupCreatedSession(requestID: identity.requestId, transport: transport)
                    lookup = found == nil ? .notFound : .found
                } catch {
                    lookup = .failed
                }
            }
            // The owner may have retried or discarded it while the lookup ran.
            guard createTasks[item.id] == nil, drafts.submissions.contains(where: { $0.id == item.id }) else { continue }
            switch Self.persistedLaunchVerdict(lookup, canRepeat: LAAWorkDrafts.canRepeat(item, now: now)) {
            case .finish:
                if drafts.finishSubmission(item.id, restoring: false), let found { resolved.append(found) }
            case .drop:
                laaWorkSubmissionLog.info("Dropped an unrecoverable unknown launch")
                drafts.finishSubmission(item.id, restoring: false)
            case .keep:
                break
            }
        }
        return resolved
    }

    /// The owner discards an unconfirmed launch: only the local record goes.
    /// Nothing is sent, and a session the Bridge may hold stays in its list.
    @discardableResult
    func discardLaunch(_ item: ComposerDraftStore.Submission, drafts: ComposerDraftStore) -> Bool {
        guard createTasks[item.id] == nil, !drafts.isSubmissionActive(item.id) else { return false }
        return drafts.finishSubmission(item.id, restoring: false)
    }

    private func runCreate(
        _ item: ComposerDraftStore.Submission,
        drafts: ComposerDraftStore,
        transport: LAAWorkSessionSubmissionTransport,
        reconcileFirst: Bool,
        reconcileDelaysMs: [UInt64]
    ) async -> CreateOutcome {
        guard let (body, key) = LAAWorkDrafts.request(item),
              let identity = try? JSONDecoder().decode(CreateRequestIdentity.self, from: body) else {
            return .localFailure("開始要求の記録を読み取れません。")
        }
        drafts.markSubmissionActive(item.id)

        if reconcileFirst {
            phases[item.id] = .reconciling
            do {
                if let found = try await retryingTransient(transport: transport, {
                    try await self.lookupCreatedSession(requestID: identity.requestId, transport: transport)
                }) {
                    guard drafts.finishSubmission(item.id, restoring: false) else {
                        return .localFailure("開始結果を端末に保存できません。")
                    }
                    return .confirmed(found, reconciled: true)
                }
            } catch {
                let failure = LAAWorkSubmissionFailure.classify(error)
                laaWorkSubmissionLog.error("Create pre-check reconcile failed: \(failure.diagnosticTag, privacy: .public)")
                drafts.markSubmissionUnknown(item.id)
                return .unconfirmed(failure, message: failure.userMessage(for: .create))
            }
        }

        guard LAAWorkDrafts.canRepeat(item) else {
            drafts.markSubmissionUnknown(item.id)
            return .localFailure(LAAWorkDrafts.expiredMessage)
        }

        phases[item.id] = .submitting
        do {
            let result = try await transport.writeSession("/v1/sessions", body, key)
            guard drafts.finishSubmission(item.id, restoring: false) else {
                return .localFailure("開始結果を端末に保存できません。")
            }
            return .confirmed(result, reconciled: false)
        } catch {
            let failure = LAAWorkSubmissionFailure.classify(error)
            laaWorkSubmissionLog.warning("Create POST failed: \(failure.diagnosticTag, privacy: .public)")
            if case .definiteRefusal(let http) = failure {
                let restored = drafts.finishSubmission(item.id, restoring: true)
                return .rejected(http, message: failure.userMessage(for: .create), restoredDraft: restored)
            }
            if failure.shouldAutoReconcile {
                phases[item.id] = .reconciling
                if let found = await pollCreatedSession(requestID: identity.requestId, transport: transport, delaysMs: reconcileDelaysMs) {
                    laaWorkSubmissionLog.info("Create auto-reconciled after \(failure.diagnosticTag, privacy: .public)")
                    guard drafts.finishSubmission(item.id, restoring: false) else {
                        return .localFailure("開始結果を端末に保存できません。")
                    }
                    return .confirmed(found, reconciled: true)
                }
            }
            drafts.markSubmissionUnknown(item.id)
            return .unconfirmed(failure, message: failure.userMessage(for: .create))
        }
    }

    /// Runs a read-only check again after a network-class failure (timeout,
    /// dropped connection, unreachable, 5xx). A refusal, an auth problem or a
    /// cancellation is final at once; the last error is rethrown.
    private func retryingTransient<T>(
        transport: LAAWorkSessionSubmissionTransport,
        _ read: () async throws -> T
    ) async throws -> T {
        var lastError: Error = CancellationError()
        for delay in preCheckRetryDelaysMs.isEmpty ? [0] : preCheckRetryDelaysMs {
            await transport.sleep(delay)
            if Task.isCancelled { throw CancellationError() }
            do {
                return try await read()
            } catch {
                lastError = error
                switch LAAWorkSubmissionFailure.classify(error) {
                case .timeout, .connectionLost, .networkUnreachable, .serverError:
                    continue
                default:
                    throw error
                }
            }
        }
        throw lastError
    }

    private func lookupCreatedSession(requestID: String, transport: LAAWorkSessionSubmissionTransport) async throws -> LAAWorkSession? {
        let items = try await transport.findByRequestID(requestID)
        guard items.count == 1, items[0].requestId == requestID else { return nil }
        return items[0]
    }

    private func pollCreatedSession(
        requestID: String,
        transport: LAAWorkSessionSubmissionTransport,
        delaysMs: [UInt64]
    ) async -> LAAWorkSession? {
        for delay in delaysMs {
            await transport.sleep(delay)
            if let found = try? await lookupCreatedSession(requestID: requestID, transport: transport) {
                return found
            }
        }
        return nil
    }

    // MARK: - In-Session Follow-up & Resume

    func submitMessage(
        _ item: ComposerDraftStore.Submission,
        sessionID: String,
        drafts: ComposerDraftStore,
        transport: LAAWorkSessionSubmissionTransport,
        reconcileDelaysMs: [UInt64] = defaultReconcileDelaysMs
    ) async -> MessageOutcome {
        if let existing = messageTasks[item.id] {
            return await existing.value
        }
        let task = Task { @MainActor [weak self] () -> MessageOutcome in
            guard let self else { return .localFailure("送信処理を継続できませんでした。") }
            defer {
                self.phases.removeValue(forKey: item.id)
                self.messageTasks.removeValue(forKey: item.id)
            }
            return await self.runMessage(item, sessionID: sessionID, drafts: drafts, transport: transport,
                                         reconcileFirst: false, allowResend: true, reconcileDelaysMs: reconcileDelaysMs)
        }
        messageTasks[item.id] = task
        return await task.value
    }

    /// Reconciles read-only first; for follow-up sends, replays the exact same
    /// idempotency key + messageId only when the Bridge has not recorded it.
    /// For resume checks (`allowResend: false`), performs read-only check only.
    func reconcileOrRetryMessage(
        _ item: ComposerDraftStore.Submission,
        sessionID: String,
        drafts: ComposerDraftStore,
        transport: LAAWorkSessionSubmissionTransport,
        allowResend: Bool,
        reconcileDelaysMs: [UInt64] = defaultReconcileDelaysMs
    ) async -> MessageOutcome {
        if let existing = messageTasks[item.id] {
            return await existing.value
        }
        let task = Task { @MainActor [weak self] () -> MessageOutcome in
            guard let self else { return .localFailure("送信確認を継続できませんでした。") }
            defer {
                self.phases.removeValue(forKey: item.id)
                self.messageTasks.removeValue(forKey: item.id)
            }
            return await self.runMessage(item, sessionID: sessionID, drafts: drafts, transport: transport,
                                         reconcileFirst: true, allowResend: allowResend, reconcileDelaysMs: reconcileDelaysMs)
        }
        messageTasks[item.id] = task
        return await task.value
    }

    /// Quietly confirms a persisted unknown message/resume on session open
    /// without firing any POST.
    func reconcilePersistedMessage(
        key: ComposerDraftKey,
        sessionID: String,
        drafts: ComposerDraftStore,
        transport: LAAWorkSessionSubmissionTransport
    ) async -> MessageOutcome? {
        guard let item = LAAWorkDrafts.unknownPending(drafts, key: key),
              messageTasks[item.id] == nil,
              let (body, _) = LAAWorkDrafts.request(item),
              let payload = try? JSONDecoder().decode(LAAWorkMessageForm.Payload.self, from: body) else { return nil }
        let mode: LAAWorkMessageForm.Mode = payload.requestId == nil ? .followUp : .resume
        switch mode {
        case .followUp:
            guard let messageId = payload.messageId, !messageId.isEmpty,
                  let session = try? await transport.readSession(sessionID) else { return nil }
            let check = Self.isMessageAccepted(messageId, in: session)
            guard check.accepted else { return nil }
            guard drafts.finishSubmission(item.id, restoring: false) else { return nil }
            return .confirmed(session, mode: .followUp, heldEngineDown: check.heldEngineDown, reconciled: true)
        case .resume:
            guard let requestID = payload.requestId,
                  let found = try? await lookupResumedSession(requestID: requestID, from: sessionID, transport: transport) else { return nil }
            guard drafts.finishSubmission(item.id, restoring: false) else { return nil }
            return .confirmed(found, mode: .resume, heldEngineDown: false, reconciled: true)
        }
    }

    private func runMessage(
        _ item: ComposerDraftStore.Submission,
        sessionID: String,
        drafts: ComposerDraftStore,
        transport: LAAWorkSessionSubmissionTransport,
        reconcileFirst: Bool,
        allowResend: Bool,
        reconcileDelaysMs: [UInt64]
    ) async -> MessageOutcome {
        guard let (body, key) = LAAWorkDrafts.request(item),
              let payload = try? JSONDecoder().decode(LAAWorkMessageForm.Payload.self, from: body) else {
            return .localFailure("送信記録を読み取れません。")
        }
        let mode: LAAWorkMessageForm.Mode = payload.requestId == nil ? .followUp : .resume
        let action: LAAWorkSubmissionAction = mode == .resume ? .resume : .followUp
        drafts.markSubmissionActive(item.id)

        if reconcileFirst {
            phases[item.id] = .reconciling
            do {
                if let confirmed = try await retryingTransient(transport: transport, {
                    try await self.checkMessageAcceptedOnce(payload: payload, mode: mode, sessionID: sessionID, transport: transport)
                }) {
                    guard drafts.finishSubmission(item.id, restoring: false) else {
                        return .localFailure(mode == .resume
                            ? "再開結果を端末に保存できません。"
                            : "送信結果を端末に保存できません。再送せず状態を確認してください。")
                    }
                    return .confirmed(confirmed.session, mode: mode, heldEngineDown: confirmed.heldEngineDown, reconciled: true)
                }
                if !allowResend {
                    drafts.markSubmissionUnknown(item.id)
                    return .localFailure("後継セッションをまだ確認できません。同じIDの記録を保持しています。")
                }
            } catch {
                let failure = LAAWorkSubmissionFailure.classify(error)
                laaWorkSubmissionLog.error("Message pre-check reconcile failed: \(failure.diagnosticTag, privacy: .public)")
                drafts.markSubmissionUnknown(item.id)
                return .unconfirmed(failure, message: failure.userMessage(for: action))
            }
        }

        guard LAAWorkDrafts.canRepeat(item) else {
            drafts.markSubmissionUnknown(item.id)
            return .localFailure(LAAWorkDrafts.expiredMessage)
        }

        phases[item.id] = .submitting
        let path = "/v1/sessions/\(sessionID)/\(mode == .resume ? "resume" : "messages")"
        do {
            let result = try await transport.writeSession(path, body, key)
            guard drafts.finishSubmission(item.id, restoring: false) else {
                return .localFailure(mode == .resume
                    ? "再開結果を端末に保存できません。"
                    : "送信結果を端末に保存できません。再送せず状態を確認してください。")
            }
            var heldEngineDown = false
            if mode == .followUp, result.queued == true, let sentID = payload.messageId {
                let row = result.queue?.items?.first { $0.id == sentID }
                heldEngineDown = row?.reason == "engine_unreachable"
            }
            return .confirmed(result, mode: mode, heldEngineDown: heldEngineDown, reconciled: false)
        } catch {
            let failure = LAAWorkSubmissionFailure.classify(error)
            laaWorkSubmissionLog.warning("Message POST failed (\(mode == .resume ? "resume" : "followUp", privacy: .public)): \(failure.diagnosticTag, privacy: .public)")
            if case .definiteRefusal(let http) = failure {
                let restored = drafts.finishSubmission(item.id, restoring: true)
                return .rejected(http, message: failure.userMessage(for: action), restoredDraft: restored)
            }
            if failure.shouldAutoReconcile {
                phases[item.id] = .reconciling
                if let confirmed = await pollMessageAccepted(payload: payload, mode: mode, sessionID: sessionID,
                                                             transport: transport, delaysMs: reconcileDelaysMs) {
                    laaWorkSubmissionLog.info("Message auto-reconciled after \(failure.diagnosticTag, privacy: .public)")
                    guard drafts.finishSubmission(item.id, restoring: false) else {
                        return .localFailure(mode == .resume
                            ? "再開結果を端末に保存できません。"
                            : "送信結果を端末に保存できません。再送せず状態を確認してください。")
                    }
                    return .confirmed(confirmed.session, mode: mode, heldEngineDown: confirmed.heldEngineDown, reconciled: true)
                }
            }
            drafts.markSubmissionUnknown(item.id)
            return .unconfirmed(failure, message: failure.userMessage(for: action))
        }
    }

    private func checkMessageAcceptedOnce(
        payload: LAAWorkMessageForm.Payload,
        mode: LAAWorkMessageForm.Mode,
        sessionID: String,
        transport: LAAWorkSessionSubmissionTransport
    ) async throws -> (session: LAAWorkSession, heldEngineDown: Bool)? {
        switch mode {
        case .followUp:
            guard let messageId = payload.messageId, !messageId.isEmpty else { return nil }
            let session = try await transport.readSession(sessionID)
            let check = Self.isMessageAccepted(messageId, in: session)
            return check.accepted ? (session, check.heldEngineDown) : nil
        case .resume:
            guard let requestID = payload.requestId, !requestID.isEmpty else { return nil }
            guard let found = try await lookupResumedSession(requestID: requestID, from: sessionID, transport: transport) else {
                return nil
            }
            return (found, false)
        }
    }

    private func lookupResumedSession(
        requestID: String,
        from sessionID: String,
        transport: LAAWorkSessionSubmissionTransport
    ) async throws -> LAAWorkSession? {
        let items = try await transport.findByRequestID(requestID)
        guard items.count == 1, items[0].requestId == requestID, items[0].resumedFrom == sessionID else {
            return nil
        }
        return items[0]
    }

    private func pollMessageAccepted(
        payload: LAAWorkMessageForm.Payload,
        mode: LAAWorkMessageForm.Mode,
        sessionID: String,
        transport: LAAWorkSessionSubmissionTransport,
        delaysMs: [UInt64]
    ) async -> (session: LAAWorkSession, heldEngineDown: Bool)? {
        for delay in delaysMs {
            await transport.sleep(delay)
            if let confirmed = try? await checkMessageAcceptedOnce(payload: payload, mode: mode, sessionID: sessionID, transport: transport) {
                return confirmed
            }
        }
        return nil
    }
}
#endif
