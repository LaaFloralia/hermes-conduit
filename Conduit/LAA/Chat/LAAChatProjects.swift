#if LAA_BUILD
import Foundation
import LAAKit
import Observation

/// Non-confidential Chat Project linked to Gemini Web (Ultra1 static partition)
/// through the LAA Bridge single serialized queue (`laa-gemini-task`).
struct LAAChatProject: Identifiable, Codable, Hashable {
    enum Surface: String, Codable, CaseIterable, Hashable {
        case chat
        case task

        var title: String {
            switch self {
            case .chat: return AppLocalization.string("Chat")
            case .task: return AppLocalization.string("Task / VM")
            }
        }

        var shortLabel: String {
            switch self {
            case .chat: return "Chat"
            case .task: return "Task VM"
            }
        }

        var symbol: String {
            switch self {
            case .chat: return "bubble.left.and.bubble.right"
            case .task: return "terminal"
            }
        }
    }

    enum Model: String, Codable, CaseIterable, Hashable {
        case carbon
        case neon
        case hydrogen

        var title: String {
            switch self {
            case .carbon: return AppLocalization.string("4 Carbon")
            case .neon: return AppLocalization.string("4 Neon")
            case .hydrogen: return AppLocalization.string("4 Hydrogen")
            }
        }

        var shortLabel: String {
            switch self {
            case .carbon: return "Carbon"
            case .neon: return "Neon"
            case .hydrogen: return "Hydrogen"
            }
        }

        var markIdentifier: String {
            "gemini-4-\(rawValue)"
        }
    }

    enum ThinkingLevel: String, Codable, CaseIterable, Hashable {
        case xhigh
        case high
        case standard
        case low

        // The browser adapter still speaks `standard` (Medium) and maps `xhigh`
        // to Gemini Web's maximum thinking level at the CLI boundary.
        var effort: String { self == .standard ? "medium" : rawValue }
        var title: String { LAAEffort.name(effort) ?? effort.capitalized }
        var shortLabel: String { title }
    }

    struct Message: Identifiable, Codable, Hashable {
        enum Role: String, Codable, Hashable { case user, assistant }
        let id: String
        let role: Role
        let text: String
        let createdAt: String
        let surface: Surface?
        let model: Model?
        let thinking: ThinkingLevel?
        let accountId: String?
        let threadUrl: String?
        let unverified: Bool?
        let writebackAllowed: Bool?

        var routeSource: String?
        var senderTitle: String {
            LAAChatProject.routeLabel(surface, model, thinking, routeSource)
        }
    }

    struct PendingTurn: Codable, Hashable {
        let turnId: String
        let jobId: String
        let userMessageId: String?
        let status: String
        let surface: Surface?
        let model: Model?
        let thinking: ThinkingLevel?
        let accountId: String?
        let threadUrl: String?
        let createdAt: String?
        let updatedAt: String?
        let error: String?
        let message: String?
        let resetsAt: String?
        var routeSource: String?
        var routeLabel: String { LAAChatProject.routeLabel(surface, model, thinking, routeSource) }

        var isActive: Bool {
            status == "queued" || status == "running" || status == "submitted"
        }
    }

    let id: String
    var name: String
    var instructions: String
    var surface: Surface
    var model: Model
    var thinking: ThinkingLevel?
    var accountId: String
    var nonConfidentialOnly: Bool
    var geminiThreadUrl: String?
    var createdAt: String
    var updatedAt: String
    var messages: [Message]
    var pendingTurn: PendingTurn?
    var autoRoute: Bool?

    static func routeLabel(_ surface: Surface?, _ model: Model?, _ thinking: ThinkingLevel?, _ source: String?) -> String {
        let mode = surface ?? .chat
        let auto = source == nil ? nil : (source == "rules" ? "Auto (Rules)" : "Auto")
        return [auto, mode.shortLabel, model?.title, mode == .chat ? thinking?.title : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }

    static let instantID = "instant"

    var isDefault: Bool { id == Self.instantID }

    var modeSummary: String {
        if autoRoute == true { return "Auto" }
        if surface == .task {
            return "Task VM · \(model.shortLabel)"
        }
        let think = (thinking ?? (model == .carbon ? .high : .standard)).shortLabel
        return "Chat · \(model.shortLabel) \(think)"
    }

    var previewText: String {
        if let pending = pendingTurn {
            switch pending.status {
            case "queued": return "待機中"
            case "running", "submitted": return "Gemini Web で生成中…"
            case "limit_reached": return "Ultra1 上限保護（リセット待ち）"
            case "needs_attention": return "Gemini Web の確認待ち"
            case "refused": return "送信を停止しました"
            default: return "実行エラー（下書き復元可）"
            }
        }
        if let last = messages.last {
            return last.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if !instructions.isEmpty {
            return instructions
        }
        return modeSummary
    }
}

struct LAAUltraAccountStatus: Codable, Hashable {
    struct MeterWindow: Codable, Hashable {
        let usedPercent: Int?
        let resets: String?
        let resetsAt: String?
    }

    let accountId: String
    let role: String
    let priority: String
    let budgetPct: Int
    let autoFailover: Bool
    let plan: String?
    let checkedAt: String?
    let fresh: Bool
    let fiveHour: MeterWindow?
    let weekly: MeterWindow?
    let preLimitReached: Bool

    /// Two queue classes, not a percentage or a claim about remaining quota.
    var queuePriority: Int? {
        switch priority {
        case "interactive": 2
        case "batch": 1
        default: nil
        }
    }

    var compactBadgeText: String? {
        guard let pct = fiveHour?.usedPercent else { return nil }
        return "Ultra1 5h \(pct)%"
    }
}

enum LAAChatProjectError: LocalizedError, Equatable {
    case confidentialBlocked(message: String, findings: [String])
    case ultraLimitReached(message: String, resets: String?)
    case notFound(String)
    case alreadySending
    case offline
    case server(String)

    private static let alreadySendingText = "送信中です。"

    var errorDescription: String? {
        switch self {
        case .confidentialBlocked(let msg, _): return msg
        case .ultraLimitReached(let msg, let resets):
            if let resets, !resets.isEmpty {
                return AppLocalization.string("\(msg)（リセット予定: \(resets)）")
            }
            return msg
        case .notFound(let msg):
            return msg
        case .alreadySending:
            return Self.alreadySendingText
        case .offline:
            return AppLocalization.string("Mac mini の Bridge に接続すると Gemini Web Projects が使えます。")
        case .server(let msg):
            return msg
        }
    }

    var isNotFound: Bool {
        if case .notFound = self { return true }
        return false
    }
}

// MARK: - Wire Envelopes

struct LAAChatProjectListPayload: Decodable {
    let projects: [LAAChatProject]
    let ultra1: LAAUltraAccountStatus?
    let autoFailover: Bool?
    let nonConfidentialOnly: Bool?
}

struct LAAChatProjectDetailPayload: Decodable {
    let project: LAAChatProject
    let ultra1: LAAUltraAccountStatus?
}

struct LAAChatProjectDismissPayload: Decodable {
    let project: LAAChatProject
    let draftText: String?
    let ultra1: LAAUltraAccountStatus?
}

struct LAAChatProjectDeletePayload: Decodable {
    let deleted: Bool
    let id: String
}

// MARK: - Transport Protocol & Bridge Implementation

protocol LAAChatProjectTransport: Sendable {
    func list() async throws -> LAAChatProjectListPayload
    func get(id: String) async throws -> LAAChatProjectDetailPayload
    func create(name: String, instructions: String, surface: LAAChatProject.Surface,
                model: LAAChatProject.Model, thinking: LAAChatProject.ThinkingLevel?, autoRoute: Bool) async throws -> LAAChatProjectDetailPayload
    func update(id: String, name: String?, instructions: String?, surface: LAAChatProject.Surface?,
                model: LAAChatProject.Model?, thinking: LAAChatProject.ThinkingLevel?, autoRoute: Bool?) async throws -> LAAChatProjectDetailPayload
    func delete(id: String) async throws
    func sendMessage(id: String, text: String, surface: LAAChatProject.Surface,
                     model: LAAChatProject.Model, thinking: LAAChatProject.ThinkingLevel?, autoRoute: Bool) async throws -> LAAChatProjectDetailPayload
    func resetThread(id: String, clearMessages: Bool) async throws -> LAAChatProjectDetailPayload
    func dismissPending(id: String) async throws -> LAAChatProjectDismissPayload
}

struct LAAChatProjectBridgeTransport: LAAChatProjectTransport {
    let session: LAABridgeSession

    private struct CreateBody: Encodable {
        let autoRoute: Bool
        let name: String
        let instructions: String
        let surface: String
        let model: String
        let thinking: String?
    }

    private struct UpdateBody: Encodable {
        let autoRoute: Bool?
        let name: String?
        let instructions: String?
        let surface: String?
        let model: String?
        let thinking: String?
    }

    private struct SendBody: Encodable {
        let autoRoute: Bool
        let text: String
        let surface: String
        let model: String
        let thinking: String?
    }

    private struct ResetBody: Encodable {
        let clearMessages: Bool
    }

    private func encodedID(_ id: String) -> String {
        id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
    }

    private func mapError(_ error: Error) -> Error {
        if let http = error as? LAABridgeHTTPError {
            if http.code == "confidential_content_blocked" {
                return LAAChatProjectError.confidentialBlocked(
                    message: "送信できない情報が含まれています。内容を確認してください。",
                    findings: []
                )
            }
            if http.code == "ultra_limit_reached" {
                var resets: String? = nil
                if case .object(let details) = http.details {
                    resets = details["fiveHour"]?.stringValue(forKey: "resets")
                        ?? details["weekly"]?.stringValue(forKey: "resets")
                }
                return LAAChatProjectError.ultraLimitReached(
                    message: http.message ?? "Ultra1の上限保護（90%）に達しました。Ultra2への自動切替は行いません。",
                    resets: resets
                )
            }
            if http.status == 404 {
                return LAAChatProjectError.notFound(http.message ?? "Project が見つかりません。")
            }
            if let msg = http.message, !msg.isEmpty {
                return LAAChatProjectError.server(msg)
            }
        }
        if let bridgeErr = error as? LAABridgeError {
            switch bridgeErr {
            case .networkUnreachable, .timeout, .unavailable:
                return LAAChatProjectError.offline
            default:
                return LAAChatProjectError.server(bridgeErr.japaneseText)
            }
        }
        return error
    }

    private func perform<T: Decodable>(_ type: T.Type = T.self, _ op: @escaping (LAABridgeClient, LAABridgeCredentials) async throws -> LAABridgeResponse<T>) async throws -> T {
        do {
            return try await session.withAuthenticatedClient { client, credentials in
                try await op(client, credentials).data
            }
        } catch {
            throw mapError(error)
        }
    }

    func list() async throws -> LAAChatProjectListPayload {
        try await perform(LAAChatProjectListPayload.self) { client, cred in
            try await client.request(method: "GET", path: "/v1/chat-projects", credentials: cred)
        }
    }

    func get(id: String) async throws -> LAAChatProjectDetailPayload {
        let eid = encodedID(id)
        return try await perform(LAAChatProjectDetailPayload.self) { client, cred in
            try await client.request(method: "GET", path: "/v1/chat-projects/\(eid)", credentials: cred)
        }
    }

    func create(name: String, instructions: String, surface: LAAChatProject.Surface,
                model: LAAChatProject.Model, thinking: LAAChatProject.ThinkingLevel?, autoRoute: Bool) async throws -> LAAChatProjectDetailPayload {
        let body = try JSONEncoder().encode(CreateBody(autoRoute: autoRoute,
            name: name, instructions: instructions, surface: surface.rawValue,
            model: model.rawValue, thinking: surface == .chat ? thinking?.rawValue : nil
        ))
        let key = LAABridgeIdempotencyKey()
        return try await perform(LAAChatProjectDetailPayload.self) { client, cred in
            try await client.request(method: "POST", path: "/v1/chat-projects", jsonBody: body, credentials: cred, idempotencyKey: key)
        }
    }

    func update(id: String, name: String?, instructions: String?, surface: LAAChatProject.Surface?,
                model: LAAChatProject.Model?, thinking: LAAChatProject.ThinkingLevel?, autoRoute: Bool?) async throws -> LAAChatProjectDetailPayload {
        let eid = encodedID(id)
        let body = try JSONEncoder().encode(UpdateBody(autoRoute: autoRoute,
            name: name, instructions: instructions, surface: surface?.rawValue,
            model: model?.rawValue, thinking: surface == .task ? nil : thinking?.rawValue
        ))
        let key = LAABridgeIdempotencyKey()
        return try await perform(LAAChatProjectDetailPayload.self) { client, cred in
            try await client.request(method: "PATCH", path: "/v1/chat-projects/\(eid)", jsonBody: body, credentials: cred, idempotencyKey: key)
        }
    }

    func delete(id: String) async throws {
        let eid = encodedID(id)
        let key = LAABridgeIdempotencyKey()
        _ = try await perform(LAAChatProjectDeletePayload.self) { client, cred in
            try await client.request(method: "DELETE", path: "/v1/chat-projects/\(eid)", credentials: cred, idempotencyKey: key)
        }
    }

    func sendMessage(id: String, text: String, surface: LAAChatProject.Surface,
                     model: LAAChatProject.Model, thinking: LAAChatProject.ThinkingLevel?, autoRoute: Bool) async throws -> LAAChatProjectDetailPayload {
        let eid = encodedID(id)
        let body = try JSONEncoder().encode(SendBody(autoRoute: autoRoute,
            text: text, surface: surface.rawValue, model: model.rawValue,
            thinking: surface == .chat ? thinking?.rawValue : nil
        ))
        let key = LAABridgeIdempotencyKey()
        return try await perform(LAAChatProjectDetailPayload.self) { client, cred in
            try await client.request(method: "POST", path: "/v1/chat-projects/\(eid)/messages", jsonBody: body, credentials: cred, idempotencyKey: key)
        }
    }

    func resetThread(id: String, clearMessages: Bool) async throws -> LAAChatProjectDetailPayload {
        let eid = encodedID(id)
        let body = try JSONEncoder().encode(ResetBody(clearMessages: clearMessages))
        let key = LAABridgeIdempotencyKey()
        return try await perform(LAAChatProjectDetailPayload.self) { client, cred in
            try await client.request(method: "POST", path: "/v1/chat-projects/\(eid)/reset-thread", jsonBody: body, credentials: cred, idempotencyKey: key)
        }
    }

    func dismissPending(id: String) async throws -> LAAChatProjectDismissPayload {
        let eid = encodedID(id)
        let key = LAABridgeIdempotencyKey()
        return try await perform(LAAChatProjectDismissPayload.self) { client, cred in
            try await client.request(method: "POST", path: "/v1/chat-projects/\(eid)/dismiss-pending", jsonBody: Data("{}".utf8), credentials: cred, idempotencyKey: key)
        }
    }
}

// MARK: - Store

@Observable @MainActor
final class LAAChatProjectStore {
    private(set) var projects: [LAAChatProject] = []
    private(set) var ultra1: LAAUltraAccountStatus?
    private(set) var isLoading = false
    private(set) var lastError: String?

    private var transport: (any LAAChatProjectTransport)?
    private let cacheURL: URL?
    private var revision: UInt64 = 0
    private var sends: Set<String> = []
    private var drafts: [String: String] = [:]
    private var desired: [String: LAAProjectSelection] = [:]
    private var chatEfforts: [String: LAAChatProject.ThinkingLevel] = [:]
    private var removedIDs: Set<String> = []
    private var removalEpochs: [String: UInt64] = [:]
    private(set) var selectionErrors: [String: String] = [:]

    func selection(for project: LAAChatProject) -> LAAProjectSelection {
        if let pending = desired[project.id] { return pending }
        var value = LAAProjectSelection(self.project(id: project.id) ?? project)
        if value.surface == .task, let effort = chatEfforts[project.id] { value.thinking = effort }
        return value
    }

    /// List, detail and editor reflect the same optimistic choice. The cache is
    /// still written only from confirmed Bridge replies, never speculative edits.
    var displayedProjects: [LAAChatProject] {
        guard !desired.isEmpty else { return projects }
        return projects.map { project in
            guard let value = desired[project.id] else { return project }
            var row = project
            row.surface = value.surface
            row.model = value.model
            row.thinking = value.wireEffort
            row.autoRoute = value.automatic
            return row
        }
    }

    func isSavingSelection(_ id: String) -> Bool { desired[id] != nil }
    func clearSelectionError(_ id: String) { selectionErrors[id] = nil }

    /// Serialize PATCH per project. Coalesce rapid taps without disabling the next
    /// selector. The writer belongs to the store, not the transient menu or sheet.
    func select(_ value: LAAProjectSelection, for id: String) {
        guard let current = project(id: id), !isSending(id), current.pendingTurn?.isActive != true,
              selection(for: current) != value else { return }
        let writing = desired[id] != nil
        desired[id] = value
        selectionErrors[id] = nil
        guard !writing else { return }
        Task {
            while let next = desired[id] {
                do {
                    let saved = try await update(id: id, surface: next.surface, model: next.model,
                                                 thinking: next.wireEffort, autoRoute: next.automatic)
                    guard next.matches(saved) else { throw LAAChatProjectError.server(LAAProjectSelection.unconfirmed) }
                    chatEfforts[id] = next.thinking
                } catch {
                    // A stale failure must not revert a more recent visible choice.
                    if desired[id] == next { selectionErrors[id] = error.localizedDescription }
                }
                if desired[id] == next { desired[id] = nil }
            }
        }
    }

    func draft(for id: String) -> String { drafts[id] ?? "" }
    func setDraft(_ text: String, for id: String) { drafts[id] = text.isEmpty ? nil : text }
    func isSending(_ id: String) -> Bool { sends.contains(id) }

    init(transport: (any LAAChatProjectTransport)? = nil, cacheURL: URL? = LAAChatProjectStore.defaultCacheURL) {
        self.transport = transport
        self.cacheURL = cacheURL
        loadCache()
    }

    func attach(bridge: LAABridgeSession) {
        guard transport == nil else { return }
        transport = LAAChatProjectBridgeTransport(session: bridge)
    }

    func project(id: String) -> LAAChatProject? {
        projects.first { $0.id == id }
    }

    func refresh() async {
        guard let transport else { return }
        guard !isLoading else { return }
        let start = revision
        isLoading = true
        defer { isLoading = false }
        do {
            let payload = try await transport.list()
            guard start == revision else { return }
            revision &+= 1
            let returnedIDs = Set(payload.projects.map(\.id))
            let vanishedIDs = Set(projects.map(\.id)).subtracting(returnedIDs)
            for id in vanishedIDs {
                removedIDs.insert(id)
                removalEpochs[id, default: 0] &+= 1
                desired[id] = nil
                chatEfforts[id] = nil
                selectionErrors[id] = nil
            }
            removedIDs.subtract(returnedIDs)
            projects = sorted(payload.projects)
            ultra1 = payload.ultra1
            lastError = nil
            saveCache()
        } catch {
            lastError = error.localizedDescription
        }
    }

    @discardableResult
    func refreshProject(id: String) async -> LAAChatProject? {
        guard let transport else { return project(id: id) }
        let start = revision
        let startEpoch = removalEpochs[id] ?? 0
        do {
            let payload = try await transport.get(id: id)
            guard start == revision,
                  !removedIDs.contains(id),
                  (removalEpochs[id] ?? 0) == startEpoch else {
                return project(id: id)
            }
            upsert(payload.project)
            if let u1 = payload.ultra1 { ultra1 = u1 }
            lastError = nil
            return payload.project
        } catch let error as LAAChatProjectError where error.isNotFound {
            markRemoved(id, clearDraft: false)
            lastError = error.localizedDescription
            return nil
        } catch {
            lastError = error.localizedDescription
            return project(id: id)
        }
    }

    @discardableResult
    func create(name: String, instructions: String, surface: LAAChatProject.Surface,
                model: LAAChatProject.Model, thinking: LAAChatProject.ThinkingLevel?, autoRoute: Bool = false) async throws -> LAAChatProject {
        guard let transport else { throw LAAChatProjectError.offline }
        let payload = try await transport.create(
            name: name, instructions: instructions, surface: surface, model: model, thinking: thinking, autoRoute: autoRoute
        )
        removedIDs.remove(payload.project.id)
        upsert(payload.project)
        if let u1 = payload.ultra1 { ultra1 = u1 }
        lastError = nil
        return payload.project
    }

    @discardableResult
    func update(id: String, name: String? = nil, instructions: String? = nil,
                surface: LAAChatProject.Surface? = nil, model: LAAChatProject.Model? = nil,
                thinking: LAAChatProject.ThinkingLevel? = nil, autoRoute: Bool? = nil) async throws -> LAAChatProject {
        guard let transport else { throw LAAChatProjectError.offline }
        guard !removedIDs.contains(id) else { throw LAAChatProjectError.notFound("Project が見つかりません。") }
        let startEpoch = removalEpochs[id] ?? 0
        do {
            let payload = try await transport.update(
                id: id, name: name, instructions: instructions, surface: surface, model: model, thinking: thinking, autoRoute: autoRoute
            )
            guard !removedIDs.contains(id), (removalEpochs[id] ?? 0) == startEpoch else {
                throw LAAChatProjectError.notFound("Project が見つかりません。")
            }
            upsert(payload.project)
            if let u1 = payload.ultra1 { ultra1 = u1 }
            lastError = nil
            return payload.project
        } catch let error as LAAChatProjectError where error.isNotFound {
            markRemoved(id, clearDraft: false)
            throw error
        }
    }

    func delete(id: String) async throws {
        guard let transport else { throw LAAChatProjectError.offline }
        do {
            try await transport.delete(id: id)
        } catch let error as LAAChatProjectError where error.isNotFound {
            // Already absent on the server: retire the local copy cleanly.
        }
        markRemoved(id, clearDraft: true)
    }

    @discardableResult
    func sendMessage(id: String, text: String, surface: LAAChatProject.Surface,
                     model: LAAChatProject.Model, thinking: LAAChatProject.ThinkingLevel?, autoRoute: Bool = false) async throws -> LAAChatProject {
        guard let transport else { throw LAAChatProjectError.offline }
        guard !removedIDs.contains(id), project(id: id) != nil else {
            throw LAAChatProjectError.notFound("Project が見つかりません。")
        }
        guard !isSavingSelection(id), project(id: id)?.pendingTurn == nil, sends.insert(id).inserted else {
            throw LAAChatProjectError.alreadySending
        }
        let startEpoch = removalEpochs[id] ?? 0
        defer { sends.remove(id) }
        do {
            let payload = try await transport.sendMessage(
                id: id, text: text, surface: surface, model: model, thinking: thinking, autoRoute: autoRoute
            )
            guard !removedIDs.contains(id), (removalEpochs[id] ?? 0) == startEpoch else {
                throw LAAChatProjectError.notFound("Project が見つかりません。")
            }
            upsert(payload.project)
            if let u1 = payload.ultra1 { ultra1 = u1 }
            lastError = nil
            return payload.project
        } catch let error as LAAChatProjectError where error.isNotFound {
            markRemoved(id, clearDraft: false)
            throw error
        }
    }

    @discardableResult
    func resetThread(id: String, clearMessages: Bool = false) async throws -> LAAChatProject {
        guard let transport else { throw LAAChatProjectError.offline }
        guard !removedIDs.contains(id) else { throw LAAChatProjectError.notFound("Project が見つかりません。") }
        let startEpoch = removalEpochs[id] ?? 0
        do {
            let payload = try await transport.resetThread(id: id, clearMessages: clearMessages)
            guard !removedIDs.contains(id), (removalEpochs[id] ?? 0) == startEpoch else {
                throw LAAChatProjectError.notFound("Project が見つかりません。")
            }
            upsert(payload.project)
            if let u1 = payload.ultra1 { ultra1 = u1 }
            return payload.project
        } catch let error as LAAChatProjectError where error.isNotFound {
            markRemoved(id, clearDraft: false)
            throw error
        }
    }

    func dismissPending(id: String) async throws -> (project: LAAChatProject, draftText: String?) {
        guard let transport else { throw LAAChatProjectError.offline }
        guard !removedIDs.contains(id) else { throw LAAChatProjectError.notFound("Project が見つかりません。") }
        let startEpoch = removalEpochs[id] ?? 0
        do {
            let payload = try await transport.dismissPending(id: id)
            guard !removedIDs.contains(id), (removalEpochs[id] ?? 0) == startEpoch else {
                throw LAAChatProjectError.notFound("Project が見つかりません。")
            }
            upsert(payload.project)
            if let u1 = payload.ultra1 { ultra1 = u1 }
            return (payload.project, payload.draftText)
        } catch let error as LAAChatProjectError where error.isNotFound {
            markRemoved(id, clearDraft: false)
            throw error
        }
    }

    private func markRemoved(_ id: String, clearDraft: Bool) {
        revision &+= 1
        removedIDs.insert(id)
        removalEpochs[id, default: 0] &+= 1
        desired[id] = nil
        chatEfforts[id] = nil
        selectionErrors[id] = nil
        if clearDraft { drafts[id] = nil }
        projects.removeAll { $0.id == id }
        saveCache()
    }

    // MARK: - Cache

    private func upsert(_ project: LAAChatProject) {
        revision &+= 1
        if let idx = projects.firstIndex(where: { $0.id == project.id }) {
            projects[idx] = project
        } else {
            projects.append(project)
        }
        projects = sorted(projects)
        saveCache()
    }

    private func sorted(_ list: [LAAChatProject]) -> [LAAChatProject] {
        list.sorted { a, b in
            if a.isDefault != b.isDefault { return a.isDefault }
            return a.updatedAt > b.updatedAt
        }
    }

    private struct CacheEnvelope: Codable {
        let projects: [LAAChatProject]
        let ultra1: LAAUltraAccountStatus?
    }

    private func loadCache() {
        guard let cacheURL, let data = try? Data(contentsOf: cacheURL),
              let envelope = try? JSONDecoder().decode(CacheEnvelope.self, from: data) else { return }
        projects = sorted(envelope.projects)
        ultra1 = envelope.ultra1
    }

    private func saveCache() {
        guard let cacheURL else { return }
        let dir = cacheURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(CacheEnvelope(projects: projects, ultra1: ultra1)) else { return }
        try? data.write(to: cacheURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    nonisolated static var defaultCacheURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("LAA", isDirectory: true)
            .appendingPathComponent("ChatProjectsCache.json")
    }
}

enum LAAChatProjectCopy {
    static let sectionTitle = "Projects"
    static let newProject = "新規プロジェクト"
    static let contextLabel = "プロジェクト指示"
    static let contextPlaceholder = "目的、参考にする資料、回答の形式など"
    static let composerPlaceholder = "メッセージ"
    static let unverifiedBadge = "未検証の外部出力"
    static let openInGemini = "Gemini で開く"
    static let restoreDraft = "下書きに戻す"
    static let refreshStatus = "状態を確認"
    static let newThread = "新しいスレッドで開始"
    static let clearAndNewThread = "履歴をクリアして新規開始"
    static let editProject = "プロジェクト設定"
    static let deleteProject = "プロジェクトを削除"
}
#endif
