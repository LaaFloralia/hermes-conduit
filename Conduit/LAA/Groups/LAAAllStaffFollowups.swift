#if LAA_BUILD
import Foundation

/// Wait / trigger condition kind for an All Staff deferred follow-up item.
enum LAAAllStaffFollowupTriggerType: String, CaseIterable, Codable, Hashable, Identifiable {
    case sessionCompleted = "session_completed"
    case projectRequirementsCompleted = "project_requirements_completed"
    case allPendingExcept = "all_pending_except"
    case time = "time"
    case manual = "manual"
    case unknown = "unknown"

    var id: String { rawValue }

    /// Choices offered to the owner when adding or editing an item.
    static let editableCases: [Self] = [
        .sessionCompleted,
        .projectRequirementsCompleted,
        .allPendingExcept,
        .time,
        .manual,
    ]

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "session_completed": self = .sessionCompleted
        case "project_requirements_completed", "requirements_completed": self = .projectRequirementsCompleted
        case "all_pending_except": self = .allPendingExcept
        case "time", "scheduled_time": self = .time
        case "manual", "manual_after_note": self = .manual
        default: self = .unknown
        }
    }

    var japaneseBadge: String {
        switch self {
        case .sessionCompleted: return "セッション完了待ち"
        case .projectRequirementsCompleted: return "要件完了待ち"
        case .allPendingExcept: return "他要件完了待ち"
        case .time: return "時刻指定"
        case .manual: return "手動確認"
        case .unknown: return "条件待ち"
        }
    }

    var symbolName: String {
        switch self {
        case .sessionCompleted: return "terminal"
        case .projectRequirementsCompleted: return "checklist"
        case .allPendingExcept: return "tray.full"
        case .time: return "calendar.badge.clock"
        case .manual: return "hand.raised"
        case .unknown: return "clock"
        }
    }
}

/// Lifecycle state of an All Staff deferred follow-up item.
enum LAAAllStaffFollowupStatus: String, CaseIterable, Codable, Hashable {
    case waiting
    case ready
    case triggered
    case completed
    case cancelled
    case unknown

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: raw) ?? .unknown
    }

    var isActive: Bool { self == .waiting || self == .ready }
    var isHistory: Bool { self == .triggered || self == .completed || self == .cancelled }

    var japaneseLabel: String {
        switch self {
        case .waiting: return "待機中"
        case .ready: return "準備完了"
        case .triggered: return "引渡し済"
        case .completed: return "完了"
        case .cancelled: return "取消"
        case .unknown: return "確認中"
        }
    }

    var symbolName: String {
        switch self {
        case .waiting: return "clock"
        case .ready: return "checkmark.circle.fill"
        case .triggered: return "paperplane.fill"
        case .completed: return "checkmark.circle"
        case .cancelled: return "xmark.circle"
        case .unknown: return "questionmark.circle"
        }
    }
}

struct LAAAllStaffFollowupTrigger: Codable, Equatable, Hashable {
    var type: LAAAllStaffFollowupTriggerType
    var sessionIds: [String]
    var projectId: String?
    var requirementIds: [String]
    var afterAt: String?
    var conditionText: String

    enum CodingKeys: String, CodingKey {
        case type, sessionIds, projectId, requirementIds, afterAt, conditionText
    }

    init(
        type: LAAAllStaffFollowupTriggerType = .manual,
        sessionIds: [String] = [],
        projectId: String? = nil,
        requirementIds: [String] = [],
        afterAt: String? = nil,
        conditionText: String = ""
    ) {
        self.type = type
        self.sessionIds = sessionIds
        self.projectId = projectId
        self.requirementIds = requirementIds
        self.afterAt = afterAt
        self.conditionText = conditionText
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        type = (try? box.decodeIfPresent(LAAAllStaffFollowupTriggerType.self, forKey: .type)) ?? .manual
        sessionIds = (try? box.decodeIfPresent([String].self, forKey: .sessionIds)) ?? []
        projectId = try? box.decodeIfPresent(String.self, forKey: .projectId)
        requirementIds = (try? box.decodeIfPresent([String].self, forKey: .requirementIds)) ?? []
        afterAt = try? box.decodeIfPresent(String.self, forKey: .afterAt)
        conditionText = (try? box.decodeIfPresent(String.self, forKey: .conditionText)) ?? ""
    }
}

struct LAAAllStaffFollowupTarget: Codable, Equatable, Hashable {
    var projectId: String?
    var requirementId: String?
    var assignTo: String?

    enum CodingKeys: String, CodingKey {
        case projectId, requirementId, assignTo
    }

    init(projectId: String? = nil, requirementId: String? = nil, assignTo: String? = nil) {
        self.projectId = projectId
        self.requirementId = requirementId
        self.assignTo = assignTo
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        projectId = try? box.decodeIfPresent(String.self, forKey: .projectId)
        requirementId = try? box.decodeIfPresent(String.self, forKey: .requirementId)
        assignTo = try? box.decodeIfPresent(String.self, forKey: .assignTo)
    }
}

struct LAAAllStaffFollowup: Identifiable, Codable, Equatable, Hashable {
    let id: String
    var title: String
    var instruction: String
    var source: String
    var createdAt: String
    var updatedAt: String
    var trigger: LAAAllStaffFollowupTrigger
    var target: LAAAllStaffFollowupTarget
    var status: LAAAllStaffFollowupStatus
    var requiresOwnerApproval: Bool
    var ownerApprovalBlocked: Bool
    var ownerApprovalLockSource: String?
    var ownerApprovalReason: String?
    var linkedProjectName: String?
    var linkedRequirementTitle: String?
    var linkedRequirementTitles: [String]
    var linkedSessionNames: [String]
    var readyAt: String?
    var triggeredAt: String?
    var triggeredBy: String?
    var completedAt: String?
    var cancelledAt: String?
    var triggerReason: String?

    enum CodingKeys: String, CodingKey {
        case id, title, instruction, source, createdAt, updatedAt, trigger, target, status
        case requiresOwnerApproval, ownerApprovalBlocked, ownerApprovalLockSource, ownerApprovalReason
        case linkedProjectName, linkedRequirementTitle, linkedRequirementTitles, linkedSessionNames
        case readyAt, triggeredAt, triggeredBy, completedAt, cancelledAt, triggerReason
    }

    init(
        id: String,
        title: String,
        instruction: String,
        source: String = "owner",
        createdAt: String = "",
        updatedAt: String = "",
        trigger: LAAAllStaffFollowupTrigger = .init(),
        target: LAAAllStaffFollowupTarget = .init(),
        status: LAAAllStaffFollowupStatus = .waiting,
        requiresOwnerApproval: Bool = false,
        ownerApprovalBlocked: Bool = false,
        ownerApprovalLockSource: String? = nil,
        ownerApprovalReason: String? = nil,
        linkedProjectName: String? = nil,
        linkedRequirementTitle: String? = nil,
        linkedRequirementTitles: [String] = [],
        linkedSessionNames: [String] = [],
        readyAt: String? = nil,
        triggeredAt: String? = nil,
        triggeredBy: String? = nil,
        completedAt: String? = nil,
        cancelledAt: String? = nil,
        triggerReason: String? = nil
    ) {
        self.id = id
        self.title = title
        self.instruction = instruction
        self.source = source
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.trigger = trigger
        self.target = target
        self.status = status
        self.requiresOwnerApproval = requiresOwnerApproval
        self.ownerApprovalBlocked = ownerApprovalBlocked
        self.ownerApprovalLockSource = ownerApprovalLockSource
        self.ownerApprovalReason = ownerApprovalReason
        self.linkedProjectName = linkedProjectName
        self.linkedRequirementTitle = linkedRequirementTitle
        self.linkedRequirementTitles = linkedRequirementTitles
        self.linkedSessionNames = linkedSessionNames
        self.readyAt = readyAt
        self.triggeredAt = triggeredAt
        self.triggeredBy = triggeredBy
        self.completedAt = completedAt
        self.cancelledAt = cancelledAt
        self.triggerReason = triggerReason
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        id = try box.decode(String.self, forKey: .id)
        title = try box.decode(String.self, forKey: .title)
        instruction = (try? box.decodeIfPresent(String.self, forKey: .instruction)) ?? ""
        source = (try? box.decodeIfPresent(String.self, forKey: .source)) ?? "owner"
        createdAt = (try? box.decodeIfPresent(String.self, forKey: .createdAt)) ?? ""
        updatedAt = (try? box.decodeIfPresent(String.self, forKey: .updatedAt)) ?? ""
        trigger = (try? box.decodeIfPresent(LAAAllStaffFollowupTrigger.self, forKey: .trigger)) ?? .init()
        target = (try? box.decodeIfPresent(LAAAllStaffFollowupTarget.self, forKey: .target)) ?? .init()
        status = (try? box.decodeIfPresent(LAAAllStaffFollowupStatus.self, forKey: .status)) ?? .waiting
        requiresOwnerApproval = (try? box.decodeIfPresent(Bool.self, forKey: .requiresOwnerApproval)) ?? false
        ownerApprovalBlocked = (try? box.decodeIfPresent(Bool.self, forKey: .ownerApprovalBlocked)) ?? requiresOwnerApproval
        ownerApprovalLockSource = try? box.decodeIfPresent(String.self, forKey: .ownerApprovalLockSource)
        ownerApprovalReason = try? box.decodeIfPresent(String.self, forKey: .ownerApprovalReason)
        linkedProjectName = try? box.decodeIfPresent(String.self, forKey: .linkedProjectName)
        linkedRequirementTitle = try? box.decodeIfPresent(String.self, forKey: .linkedRequirementTitle)
        linkedRequirementTitles = (try? box.decodeIfPresent([String].self, forKey: .linkedRequirementTitles)) ?? []
        linkedSessionNames = (try? box.decodeIfPresent([String].self, forKey: .linkedSessionNames)) ?? []
        readyAt = try? box.decodeIfPresent(String.self, forKey: .readyAt)
        triggeredAt = try? box.decodeIfPresent(String.self, forKey: .triggeredAt)
        triggeredBy = try? box.decodeIfPresent(String.self, forKey: .triggeredBy)
        completedAt = try? box.decodeIfPresent(String.self, forKey: .completedAt)
        cancelledAt = try? box.decodeIfPresent(String.self, forKey: .cancelledAt)
        triggerReason = try? box.decodeIfPresent(String.self, forKey: .triggerReason)
    }

    var isApprovalLocked: Bool { ownerApprovalBlocked || requiresOwnerApproval }

    /// Concise linked context label (project / requirement / session) if present.
    var linkedContextSummary: String? {
        var parts: [String] = []
        if let project = linkedProjectName, !project.isEmpty { parts.append(project) }
        if let req = linkedRequirementTitle, !req.isEmpty { parts.append(req) }
        else if !linkedSessionNames.isEmpty {
            parts.append(linkedSessionNames.prefix(2).joined(separator: "・"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " / ")
    }

    var historyTimestamp: String? {
        switch status {
        case .completed: return completedAt ?? updatedAt
        case .cancelled: return cancelledAt ?? updatedAt
        case .triggered: return triggeredAt ?? updatedAt
        default: return updatedAt
        }
    }
}

struct LAAAllStaffFollowupCounts: Codable, Equatable {
    var total: Int
    var active: Int
    var waiting: Int
    var ready: Int
    var history: Int

    static let empty = Self(total: 0, active: 0, waiting: 0, ready: 0, history: 0)
}

enum LAAAllStaffFollowupAPI {
    static let basePath = "/v1/monet/all-staff/followups"
    static func itemPath(_ id: String) -> String { "\(basePath)/\(id)" }
    static func triggerPath(_ id: String) -> String { "\(basePath)/\(id)/trigger" }

    struct ListResponse: Decodable {
        let items: [LAAAllStaffFollowup]
        let counts: LAAAllStaffFollowupCounts?
    }

    struct ItemResponse: Decodable {
        let item: LAAAllStaffFollowup
    }

    struct DeleteResponse: Decodable {
        let deleted: Bool
        let id: String
    }

    struct TriggerRequest: Encodable {
        let ownerConfirmed: Bool
        let reason: String?
    }

    struct TriggerResponse: Decodable {
        let item: LAAAllStaffFollowup
        let handoffMessage: String
    }

    struct WritePayload: Encodable {
        let title: String
        let instruction: String
        let source: String?
        let trigger: LAAAllStaffFollowupTrigger
        let target: LAAAllStaffFollowupTarget
        let requiresOwnerApproval: Bool
    }

    struct StatusPatch: Encodable {
        let status: String
    }

    static func fallbackHandoffMessage(for item: LAAAllStaffFollowup) -> String {
        var lines = [
            "【待機キューからの実行指示】\(item.title)",
            "内容: \(item.instruction)",
        ]
        if !item.trigger.conditionText.isEmpty {
            lines.append("待機条件: \(item.trigger.conditionText)")
        }
        return lines.joined(separator: "\n")
    }

    static func activeCount(in items: [LAAAllStaffFollowup]) -> Int {
        items.filter(\.status.isActive).count
    }

    static func formattedTimestamp(_ iso: String?) -> String? {
        guard let iso, !iso.isEmpty else { return nil }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let parsed = parser.date(from: iso) ?? ISO8601DateFormatter().date(from: iso)
        guard let date = parsed else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateFormat = "M/d HH:mm"
        return formatter.string(from: date)
    }

    static func errorMessage(_ error: Error) -> String {
        if let http = error as? LAABridgeHTTPError {
            if http.status == 404 {
                return "MacのBridge更新後に待機キューを利用できます。"
            }
            if http.code == "owner_approval_required" {
                return "社長承認ロック中のため確認が必要です。"
            }
            if http.code == "owner_approval_unlock_forbidden" {
                return "対象要件が社長承認ロック中のため解除できません。"
            }
            if let message = http.message, !message.isEmpty {
                return message
            }
            return http.legacyError.japaneseText
        }
        if let bridgeError = error as? LAABridgeError {
            return bridgeError.japaneseText
        }
        return "待機キューを更新できませんでした。Macとの接続を確認して再試行してください。"
    }
}

/// Shared store backing the All Staff clock/queue button badge and sheet.
/// Uses the existing `LAABridgeSession` — never opens a second Bridge client.
@MainActor
final class LAAAllStaffFollowupsStore: ObservableObject {
    static let shared = LAAAllStaffFollowupsStore()

    @Published private(set) var items: [LAAAllStaffFollowup] = []
    @Published private(set) var loading = false
    @Published private(set) var saving = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var unavailableOnBridge = false

    private var lastLoadedAt: Date?

    var activeItems: [LAAAllStaffFollowup] {
        items.filter(\.status.isActive)
    }

    var readyItems: [LAAAllStaffFollowup] {
        items.filter { $0.status == .ready }
    }

    var waitingItems: [LAAAllStaffFollowup] {
        items.filter { $0.status == .waiting }
    }

    var historyItems: [LAAAllStaffFollowup] {
        items.filter(\.status.isHistory)
    }

    var activeCount: Int {
        LAAAllStaffFollowupAPI.activeCount(in: items)
    }

    func refreshIfStale(_ bridge: LAABridgeSession, maxAge: TimeInterval = 20) async {
        if let lastLoadedAt, Date().timeIntervalSince(lastLoadedAt) < maxAge, !items.isEmpty {
            return
        }
        await refresh(bridge)
    }

    func refresh(_ bridge: LAABridgeSession) async {
        guard bridge.status == .paired else { return }
        loading = true
        defer { loading = false }
        do {
            let response: LAABridgeResponse<LAAAllStaffFollowupAPI.ListResponse> = try await bridge.request(
                method: "GET",
                path: LAAAllStaffFollowupAPI.basePath,
                timeout: 15
            )
            items = response.data.items
            errorMessage = nil
            unavailableOnBridge = false
            lastLoadedAt = Date()
        } catch let http as LAABridgeHTTPError where http.status == 404 {
            unavailableOnBridge = true
            errorMessage = LAAAllStaffFollowupAPI.errorMessage(http)
        } catch {
            errorMessage = LAAAllStaffFollowupAPI.errorMessage(error)
        }
    }

    @discardableResult
    func save(
        _ bridge: LAABridgeSession,
        editingID: String?,
        payload: LAAAllStaffFollowupAPI.WritePayload
    ) async throws -> LAAAllStaffFollowup {
        saving = true
        defer { saving = false }
        let body = try JSONEncoder().encode(payload)
        let method = editingID == nil ? "POST" : "PATCH"
        let path = editingID.map(LAAAllStaffFollowupAPI.itemPath) ?? LAAAllStaffFollowupAPI.basePath
        let response: LAABridgeResponse<LAAAllStaffFollowupAPI.ItemResponse> = try await bridge.request(
            method: method,
            path: path,
            jsonBody: body,
            timeout: 20
        )
        upsert(response.data.item)
        errorMessage = nil
        return response.data.item
    }

    func trigger(
        _ bridge: LAABridgeSession,
        id: String,
        ownerConfirmed: Bool
    ) async throws -> LAAAllStaffFollowupAPI.TriggerResponse {
        saving = true
        defer { saving = false }
        let body = try JSONEncoder().encode(
            LAAAllStaffFollowupAPI.TriggerRequest(ownerConfirmed: ownerConfirmed, reason: nil)
        )
        let response: LAABridgeResponse<LAAAllStaffFollowupAPI.TriggerResponse> = try await bridge.request(
            method: "POST",
            path: LAAAllStaffFollowupAPI.triggerPath(id),
            jsonBody: body,
            timeout: 20
        )
        upsert(response.data.item)
        errorMessage = nil
        return response.data
    }

    func cancel(_ bridge: LAABridgeSession, id: String) async throws {
        saving = true
        defer { saving = false }
        let body = try JSONEncoder().encode(LAAAllStaffFollowupAPI.StatusPatch(status: "cancelled"))
        let response: LAABridgeResponse<LAAAllStaffFollowupAPI.ItemResponse> = try await bridge.request(
            method: "PATCH",
            path: LAAAllStaffFollowupAPI.itemPath(id),
            jsonBody: body,
            timeout: 20
        )
        upsert(response.data.item)
        errorMessage = nil
    }

    func delete(_ bridge: LAABridgeSession, id: String) async throws {
        saving = true
        defer { saving = false }
        let _: LAABridgeResponse<LAAAllStaffFollowupAPI.DeleteResponse> = try await bridge.request(
            method: "DELETE",
            path: LAAAllStaffFollowupAPI.itemPath(id),
            timeout: 20
        )
        items.removeAll { $0.id == id }
        errorMessage = nil
    }

    private func upsert(_ item: LAAAllStaffFollowup) {
        if let idx = items.firstIndex(where: { $0.id == item.id }) {
            items[idx] = item
        } else {
            items.insert(item, at: 0)
        }
    }
}
#endif
