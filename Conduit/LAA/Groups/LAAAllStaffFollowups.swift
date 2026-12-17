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

/// Lifecycle state of an All Staff owner request / deferred follow-up item.
enum LAAAllStaffFollowupStatus: String, CaseIterable, Codable, Hashable {
    case waiting
    case ready
    case inProgress = "in_progress"
    case triggered
    case completedPendingOwner = "completed_pending_owner"
    case completed
    case cancelled
    case unknown

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: raw) ?? .unknown
    }

    var isActive: Bool {
        switch self {
        case .waiting, .ready, .inProgress, .triggered, .completedPendingOwner:
            return true
        case .completed, .cancelled, .unknown:
            return false
        }
    }

    var isHistory: Bool { self == .completed || self == .cancelled }

    /// Active and not yet reported done: the work itself is still open.
    /// Equals `isActive` minus `completedPendingOwner`.
    var isOpenWork: Bool {
        switch self {
        case .waiting, .ready, .inProgress, .triggered:
            return true
        case .completedPendingOwner, .completed, .cancelled, .unknown:
            return false
        }
    }

    var japaneseLabel: String {
        switch self {
        case .completedPendingOwner: return "確認待ち"
        case .inProgress: return "対応中"
        case .triggered: return "対応中"
        case .ready: return "着手待ち"
        case .waiting: return "待機中"
        case .completed: return "完了"
        case .cancelled: return "取消"
        case .unknown: return "確認中"
        }
    }

    var symbolName: String {
        switch self {
        case .completedPendingOwner: return "checkmark.seal.fill"
        case .inProgress: return "bolt.circle.fill"
        case .triggered: return "paperplane.fill"
        case .ready: return "sparkles"
        case .waiting: return "clock"
        case .completed: return "checkmark.circle.fill"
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
    var summary: String?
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
    var linkedSessionId: String?
    var linkedSessionName: String?
    var linkedSessionPhase: String?
    var linkedSessionUpdatedAt: String?
    var linkedModel: String?
    var linkedEffort: String?
    var completionSummary: String?
    var verifiedArtifacts: [String]
    var reportedDoneAt: String?
    var reportedDoneBy: String?
    var ownerConfirmedAt: String?
    var ownerConfirmedBy: String?
    var reopenNote: String?
    var reopenedAt: String?
    var readyAt: String?
    var triggeredAt: String?
    var triggeredBy: String?
    var completedAt: String?
    var cancelledAt: String?
    var triggerReason: String?
    var kind: String?
    var reportState: String?
    var completionDelivery: String?
    var attentionLevel: String?
    var needsOwnerAttention: Bool?

    enum CodingKeys: String, CodingKey {
        case id, title, summary, instruction, source, createdAt, updatedAt, trigger, target, status
        case requiresOwnerApproval, ownerApprovalBlocked, ownerApprovalLockSource, ownerApprovalReason
        case linkedProjectName, linkedRequirementTitle, linkedRequirementTitles, linkedSessionNames
        case linkedSessionId, linkedSessionName, linkedSessionPhase, linkedSessionUpdatedAt, linkedModel, linkedEffort
        case completionSummary, verifiedArtifacts, reportedDoneAt, reportedDoneBy
        case ownerConfirmedAt, ownerConfirmedBy, reopenNote, reopenedAt
        case readyAt, triggeredAt, triggeredBy, completedAt, cancelledAt, triggerReason
        case kind, reportState, completionDelivery, attentionLevel, needsOwnerAttention
    }

    init(
        id: String,
        title: String,
        summary: String? = nil,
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
        linkedSessionId: String? = nil,
        linkedSessionName: String? = nil,
        linkedSessionPhase: String? = nil,
        linkedSessionUpdatedAt: String? = nil,
        linkedModel: String? = nil,
        linkedEffort: String? = nil,
        completionSummary: String? = nil,
        verifiedArtifacts: [String] = [],
        reportedDoneAt: String? = nil,
        reportedDoneBy: String? = nil,
        ownerConfirmedAt: String? = nil,
        ownerConfirmedBy: String? = nil,
        reopenNote: String? = nil,
        reopenedAt: String? = nil,
        readyAt: String? = nil,
        triggeredAt: String? = nil,
        triggeredBy: String? = nil,
        completedAt: String? = nil,
        cancelledAt: String? = nil,
        triggerReason: String? = nil,
        kind: String? = nil,
        reportState: String? = nil,
        completionDelivery: String? = nil,
        attentionLevel: String? = nil,
        needsOwnerAttention: Bool? = nil
    ) {
        self.id = id
        self.title = title
        self.summary = summary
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
        self.linkedSessionId = linkedSessionId
        self.linkedSessionName = linkedSessionName
        self.linkedSessionPhase = linkedSessionPhase
        self.linkedSessionUpdatedAt = linkedSessionUpdatedAt
        self.linkedModel = linkedModel
        self.linkedEffort = linkedEffort
        self.completionSummary = completionSummary
        self.verifiedArtifacts = verifiedArtifacts
        self.reportedDoneAt = reportedDoneAt
        self.reportedDoneBy = reportedDoneBy
        self.ownerConfirmedAt = ownerConfirmedAt
        self.ownerConfirmedBy = ownerConfirmedBy
        self.reopenNote = reopenNote
        self.reopenedAt = reopenedAt
        self.readyAt = readyAt
        self.triggeredAt = triggeredAt
        self.triggeredBy = triggeredBy
        self.completedAt = completedAt
        self.cancelledAt = cancelledAt
        self.triggerReason = triggerReason
        self.kind = kind
        self.reportState = reportState
        self.completionDelivery = completionDelivery
        self.attentionLevel = attentionLevel
        self.needsOwnerAttention = needsOwnerAttention
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        id = try box.decode(String.self, forKey: .id)
        title = try box.decode(String.self, forKey: .title)
        summary = try? box.decodeIfPresent(String.self, forKey: .summary)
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
        linkedSessionId = try? box.decodeIfPresent(String.self, forKey: .linkedSessionId)
        linkedSessionName = try? box.decodeIfPresent(String.self, forKey: .linkedSessionName)
        linkedSessionPhase = try? box.decodeIfPresent(String.self, forKey: .linkedSessionPhase)
        linkedSessionUpdatedAt = try? box.decodeIfPresent(String.self, forKey: .linkedSessionUpdatedAt)
        linkedModel = try? box.decodeIfPresent(String.self, forKey: .linkedModel)
        linkedEffort = try? box.decodeIfPresent(String.self, forKey: .linkedEffort)
        completionSummary = try? box.decodeIfPresent(String.self, forKey: .completionSummary)
        verifiedArtifacts = (try? box.decodeIfPresent([String].self, forKey: .verifiedArtifacts)) ?? []
        reportedDoneAt = try? box.decodeIfPresent(String.self, forKey: .reportedDoneAt)
        reportedDoneBy = try? box.decodeIfPresent(String.self, forKey: .reportedDoneBy)
        ownerConfirmedAt = try? box.decodeIfPresent(String.self, forKey: .ownerConfirmedAt)
        ownerConfirmedBy = try? box.decodeIfPresent(String.self, forKey: .ownerConfirmedBy)
        reopenNote = try? box.decodeIfPresent(String.self, forKey: .reopenNote)
        reopenedAt = try? box.decodeIfPresent(String.self, forKey: .reopenedAt)
        readyAt = try? box.decodeIfPresent(String.self, forKey: .readyAt)
        triggeredAt = try? box.decodeIfPresent(String.self, forKey: .triggeredAt)
        triggeredBy = try? box.decodeIfPresent(String.self, forKey: .triggeredBy)
        completedAt = try? box.decodeIfPresent(String.self, forKey: .completedAt)
        cancelledAt = try? box.decodeIfPresent(String.self, forKey: .cancelledAt)
        triggerReason = try? box.decodeIfPresent(String.self, forKey: .triggerReason)
        kind = try? box.decodeIfPresent(String.self, forKey: .kind)
        reportState = try? box.decodeIfPresent(String.self, forKey: .reportState)
        completionDelivery = try? box.decodeIfPresent(String.self, forKey: .completionDelivery)
        attentionLevel = try? box.decodeIfPresent(String.self, forKey: .attentionLevel)
        needsOwnerAttention = try? box.decodeIfPresent(Bool.self, forKey: .needsOwnerAttention)
    }

    var isAwaitingAnswer: Bool {
        status == .inProgress && (reportState == "awaiting_answer" || kind == "question" || kind == "promise")
    }

    /// Validated Work Session deep link when this follow-up is backed by a Work Session.
    var linkedSessionURL: URL? {
        guard let raw = linkedSessionId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              raw.range(of: "^[A-Za-z0-9_-]{1,200}$", options: .regularExpression) != nil else { return nil }
        return URL(string: "laa://work/sessions/\(raw)")
    }

    /// Concise Japanese status label for the live linked Work Session phase, if known.
    var linkedSessionPhaseLabel: String? {
        guard let phase = linkedSessionPhase?.trimmingCharacters(in: .whitespacesAndNewlines), !phase.isEmpty else {
            return nil
        }
        switch phase {
        case "running", "starting", "created": return "Work実行中"
        case "awaiting_decision": return "Work判断待ち"
        case "awaiting_review": return "Work照合待ち"
        case "error", "blocked": return "Work要確認"
        case "stopped", "stop_unconfirmed": return "Work停止中"
        case "completed", "closed": return "Work完了"
        default: return nil
        }
    }

    var isQuietCompletion: Bool {
        completionDelivery == "quiet" || reportState == "recorded_quiet"
    }

    var effectiveAttentionLevel: String {
        if let level = attentionLevel, level == "needs_owner" || level == "residual" || level == "deliverable" {
            return level
        }
        if isApprovalLocked { return "needs_owner" }
        if let note = reopenNote?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
            let reopened = reopenedAt ?? ""
            let reported = reportedDoneAt ?? ""
            if reported.isEmpty || reopened > reported {
                return "residual"
            }
        }
        return "none"
    }

    var requiresAttentionInList: Bool {
        effectiveAttentionLevel != "none" || needsOwnerAttention == true || completionDelivery == "excerpt"
    }

    var attentionPriorityRank: Int {
        switch effectiveAttentionLevel {
        case "needs_owner": return 0
        case "residual": return 1
        case "deliverable": return 2
        default:
            if completionDelivery == "excerpt" { return 3 }
            if isQuietCompletion { return 5 }
            return 4
        }
    }

    var displayStatusLabel: String {
        if reportState == "awaiting_answer" {
            return kind == "promise" ? "報告待ち" : "回答待ち"
        }
        if reportState == "report_due" { return "報告待ち" }
        if status == .completedPendingOwner {
            switch effectiveAttentionLevel {
            case "needs_owner": return "要確認"
            case "residual": return "残件あり"
            case "deliverable": return "成果物あり"
            default:
                if isQuietCompletion { return "一覧記録済" }
                return status.japaneseLabel
            }
        }
        return status.japaneseLabel
    }

    var isApprovalLocked: Bool { ownerApprovalBlocked || requiresOwnerApproval }

    /// Primary concise preview line shown on the request list row.
    /// Keeps backward compatibility for tests while `LAAAllStaffFollowupPresentation`
    /// strips internal boilerplate, git hashes, and raw IDs for the redesigned UI.
    var concisePreview: String {
        LAAAllStaffFollowupPresentation.rowHighlight(for: self)
    }

    /// Clean title for list display without raw internal requirement/followup IDs.
    var displayTitle: String {
        LAAAllStaffFollowupPresentation.cleanTitle(title)
    }

    /// Concise 2-4 line summary shown at the top of the detail sheet.
    var conciseDetailSummary: String {
        LAAAllStaffFollowupPresentation.detailSummary(for: self)
    }

    /// Human-readable deliverable cards shown in the detail sheet.
    var humanDeliverables: [LAAAllStaffDeliverable] {
        LAAAllStaffFollowupPresentation.deliverables(for: self)
    }

    /// True when the owner can close/confirm this request as completed.
    var canOwnerClose: Bool {
        status.isActive
    }

    /// Concise execution model + effort label when recorded (unwrapped safely; never `Optional(...)`).
    var modelEffortLabel: String? {
        guard let model = linkedModel?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty else { return nil }
        let readable = LAAModelCapsule.readableName(model) ?? model
        if let effort = linkedEffort?.trimmingCharacters(in: .whitespacesAndNewlines), !effort.isEmpty {
            return "\(readable) · \(effort)"
        }
        return readable
    }

    /// Concise linked context label (project / requirement / session) if present.
    var linkedContextSummary: String? {
        var parts: [String] = []
        if let project = linkedProjectName, !project.isEmpty { parts.append(project) }
        if let req = linkedRequirementTitle, !req.isEmpty { parts.append(req) }
        else if let sessionName = linkedSessionName, !sessionName.isEmpty { parts.append(sessionName) }
        else if !linkedSessionNames.isEmpty {
            parts.append(linkedSessionNames.prefix(2).joined(separator: "・"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " / ")
    }

    var historyTimestamp: String? {
        switch status {
        case .completed: return ownerConfirmedAt ?? completedAt ?? updatedAt
        case .completedPendingOwner: return reportedDoneAt ?? updatedAt
        case .cancelled: return cancelledAt ?? updatedAt
        case .inProgress, .triggered: return triggeredAt ?? updatedAt
        default: return updatedAt
        }
    }
}

struct LAAAllStaffFollowupCounts: Codable, Equatable {
    var total: Int
    var active: Int
    var waiting: Int
    var ready: Int
    var inProgress: Int
    var pendingOwner: Int
    var attentionPending: Int
    var quietPending: Int
    var completed: Int
    var history: Int

    init(
        total: Int = 0,
        active: Int = 0,
        waiting: Int = 0,
        ready: Int = 0,
        inProgress: Int = 0,
        pendingOwner: Int = 0,
        attentionPending: Int = 0,
        quietPending: Int = 0,
        completed: Int = 0,
        history: Int = 0
    ) {
        self.total = total
        self.active = active
        self.waiting = waiting
        self.ready = ready
        self.inProgress = inProgress
        self.pendingOwner = pendingOwner
        self.attentionPending = attentionPending
        self.quietPending = quietPending
        self.completed = completed
        self.history = history
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        total = (try? box.decodeIfPresent(Int.self, forKey: .total)) ?? 0
        active = (try? box.decodeIfPresent(Int.self, forKey: .active)) ?? 0
        waiting = (try? box.decodeIfPresent(Int.self, forKey: .waiting)) ?? 0
        ready = (try? box.decodeIfPresent(Int.self, forKey: .ready)) ?? 0
        inProgress = (try? box.decodeIfPresent(Int.self, forKey: .inProgress)) ?? 0
        pendingOwner = (try? box.decodeIfPresent(Int.self, forKey: .pendingOwner)) ?? 0
        attentionPending = (try? box.decodeIfPresent(Int.self, forKey: .attentionPending)) ?? 0
        quietPending = (try? box.decodeIfPresent(Int.self, forKey: .quietPending)) ?? 0
        completed = (try? box.decodeIfPresent(Int.self, forKey: .completed)) ?? 0
        history = (try? box.decodeIfPresent(Int.self, forKey: .history)) ?? 0
    }

    static let empty = Self()
}

/// Presence of the right-top dot on the All Staff composer buttons
/// (`依頼一覧` / `送信予約`). Each is a yes/no: the buttons show no count
/// (owner, 2026-12-06); spoken counts stay on accessibilityValue.
/// The redundant `社長確認` bottom-bar button was removed (owner, 2026-12-08):
/// decisions live in Decision Board, and approval-locked followups stay
/// visible, badged, and actionable in `依頼一覧`.
enum LAAAllStaffComposerBadges {
    /// At least one completion report the owner has not confirmed yet, OR an
    /// active followup stopped behind an owner approval lock (`着手承認`).
    /// Regular in-progress / waiting requests alone never show the dot.
    static func followupDot(items: [LAAAllStaffFollowup]) -> Bool {
        LAAAllStaffFollowupAPI.pendingOwnerCount(in: items) > 0
            || items.contains { $0.status.isOpenWork && $0.isApprovalLocked }
    }

    /// At least one stocked message still queued to send. Sent items leave the
    /// snapshot; an item already dispatching is on its way and shows none.
    static func stockDot(items: [LAAGroupStockItem]) -> Bool {
        items.contains { $0.state == .queued }
    }
}

enum LAAAllStaffFollowupAPI {
    static let basePath = "/v1/monet/all-staff/followups"
    static let confirmBulkPath = "\(basePath)/confirm-bulk"
    static func itemPath(_ id: String) -> String { "\(basePath)/\(id)" }
    static func triggerPath(_ id: String) -> String { "\(basePath)/\(id)/trigger" }
    static func confirmPath(_ id: String) -> String { "\(basePath)/\(id)/confirm" }
    static func reopenPath(_ id: String) -> String { "\(basePath)/\(id)/reopen" }

    struct ListResponse: Decodable {
        let items: [LAAAllStaffFollowup]
        let counts: LAAAllStaffFollowupCounts?
    }

    struct ItemResponse: Decodable {
        let item: LAAAllStaffFollowup
        let counts: LAAAllStaffFollowupCounts?
    }

    struct DeleteResponse: Decodable {
        let deleted: Bool
        let id: String
        let counts: LAAAllStaffFollowupCounts?
    }

    struct BulkConfirmRequest: Encodable {
        let ids: [String]?
        let status: String?
    }

    struct BulkConfirmResponse: Decodable {
        let confirmedIds: [String]
        let items: [LAAAllStaffFollowup]
        let counts: LAAAllStaffFollowupCounts?
    }

    struct TriggerRequest: Encodable {
        let ownerConfirmed: Bool
        let reason: String?
    }

    struct TriggerResponse: Decodable {
        let item: LAAAllStaffFollowup
        let handoffMessage: String
        let counts: LAAAllStaffFollowupCounts?
    }

    struct ReopenRequest: Encodable {
        let note: String?
        let status: String
    }

    struct ReopenResponse: Decodable {
        let item: LAAAllStaffFollowup
        let handoffMessage: String
        let counts: LAAAllStaffFollowupCounts?
    }

    struct WritePayload: Encodable {
        let title: String
        let summary: String?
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
            "【依頼一覧からの実行指示】\(item.title)",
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

    static func pendingOwnerCount(in items: [LAAAllStaffFollowup]) -> Int {
        items.filter { $0.status == .completedPendingOwner }.count
    }

    static func sortedPendingOwner(_ items: [LAAAllStaffFollowup]) -> [LAAAllStaffFollowup] {
        items
            .filter { $0.status == .completedPendingOwner }
            .sorted { lhs, rhs in
                if lhs.attentionPriorityRank != rhs.attentionPriorityRank {
                    return lhs.attentionPriorityRank < rhs.attentionPriorityRank
                }
                if lhs.updatedAt != rhs.updatedAt {
                    return lhs.updatedAt > rhs.updatedAt
                }
                return lhs.id < rhs.id
            }
    }

    static func partitionPendingOwner(
        _ items: [LAAAllStaffFollowup]
    ) -> (attention: [LAAAllStaffFollowup], quiet: [LAAAllStaffFollowup]) {
        let sorted = sortedPendingOwner(items)
        let quiet = sorted.filter { $0.isQuietCompletion && $0.effectiveAttentionLevel == "none" }
        let attention = sorted.filter { !$0.isQuietCompletion || $0.effectiveAttentionLevel != "none" }
        return (attention: attention, quiet: quiet)
    }

    static let timestampParserFractional: ISO8601DateFormatter = {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return parser
    }()

    static let timestampParserBasic: ISO8601DateFormatter = {
        ISO8601DateFormatter()
    }()

    static let displayDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateFormat = "M/d HH:mm"
        return formatter
    }()

    static let shortDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateFormat = "M/d"
        return formatter
    }()

    static func formattedTimestamp(_ iso: String?) -> String? {
        guard let iso, !iso.isEmpty else { return nil }
        let parsed = timestampParserFractional.date(from: iso) ?? timestampParserBasic.date(from: iso)
        guard let date = parsed else { return nil }
        return displayDateFormatter.string(from: date)
    }

    static func formattedShortDate(_ iso: String?) -> String? {
        guard let iso, !iso.isEmpty else { return nil }
        let parsed = timestampParserFractional.date(from: iso) ?? timestampParserBasic.date(from: iso)
        guard let date = parsed else { return nil }
        return shortDateFormatter.string(from: date)
    }

    static func errorMessage(_ error: Error) -> String {
        if let http = error as? LAABridgeHTTPError {
            if http.status == 404 {
                return "MacのBridge更新後に依頼一覧の操作を利用できます。"
            }
            if http.code == "owner_approval_required" {
                return "社長承認ロック中のため確認が必要です。"
            }
            if http.code == "owner_approval_unlock_forbidden" {
                return "対象要件が社長承認ロック中のため解除できません。"
            }
            if http.code == "owner_confirmation_required" {
                return "この端末の権限では完了確定できません。Bridge接続を確認してください。"
            }
            if let message = http.message, !message.isEmpty {
                return message
            }
            return http.legacyError.japaneseText
        }
        if let bridgeError = error as? LAABridgeError {
            return bridgeError.japaneseText
        }
        return "依頼一覧を更新できませんでした。Macとの接続を確認して再試行してください。"
    }
}

/// A human-readable deliverable card shown in the All Staff request detail sheet.
struct LAAAllStaffDeliverable: Identifiable, Equatable, Hashable {
    enum Kind: Equatable, Hashable {
        case link
        case release
        case document
        case code
        case verification
        case highlight
    }

    let id: String
    let kind: Kind
    let symbolName: String
    let title: String
    let detail: String?
    let url: URL?
}

/// Pure, pre-compiled formatter that converts raw follow-up records (including
/// long English return tickets, Monet verification prefixes, and raw git SHAs)
/// into concise, scannable Japanese summaries and human-readable deliverables.
enum LAAAllStaffFollowupPresentation {
    private static let regexTitleRawID = try! NSRegularExpression(
        pattern: #"[（(]\s*(?:req_[0-9a-f]{12}|fup_[0-9a-f]{12}|ses_[0-9a-f]{16})\s*[）)]"#,
        options: [.caseInsensitive]
    )
    private static let regexVerifiedPrefix = try! NSRegularExpression(
        pattern: #"^「[^」]{1,180}」の成果物を実物確認しました[。．.]?\s*"#
    )
    private static let regexOwnerDirectivePrefix = try! NSRegularExpression(
        pattern: #"^社長指摘[（(][^）)]{1,140}[）)][：:]\s*"#
    )
    private static let regexParenHashList = try! NSRegularExpression(
        pattern: #"[（(][^）)]{0,240}(?:[@:=][0-9a-f]{7,40}|\b(?=[0-9a-f]*[a-f])[0-9a-f]{7,40}\b)[^）)]{0,240}[）)]"#,
        options: [.caseInsensitive]
    )
    private static let regexRepoHashToken = try! NSRegularExpression(
        pattern: #"\b(?:git:)?(?:LaaFloralia/)?(?:[\w.-]+/)?[\w.-]+[@:=][0-9a-f]{7,40}\b|\bcommit\s+[0-9a-f]{7,40}\b"#,
        options: [.caseInsensitive]
    )
    private static let regexBareHash = try! NSRegularExpression(
        pattern: #"\b(?=[0-9a-f]*[a-f])[0-9a-f]{10,40}\b"#,
        options: [.caseInsensitive]
    )
    private static let regexInternalID = try! NSRegularExpression(
        pattern: #"\b(?:fup|req|prj)_[0-9a-f]{12}\b|\bses_[0-9a-f]{16}\b|\b[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\b"#,
        options: [.caseInsensitive]
    )
    private static let regexAbsolutePath = try! NSRegularExpression(
        pattern: #"/Users/[^\s,、。）)]+"#
    )
    private static let regexURL = try! NSRegularExpression(
        pattern: #"(?:hortensia|laa|https)://[^\s,、。）)>」『』"']+"#,
        options: [.caseInsensitive]
    )
    private static let regexTestFlightBuild = try! NSRegularExpression(
        pattern: #"testflight(?:[^0-9\n]{0,20}|\s+\d+\.\d+(?:\.\d+)?[^0-9\n]{0,8})(\d{8,12})"#,
        options: [.caseInsensitive]
    )
    private static let regexMacBuild = try! NSRegularExpression(
        pattern: #"(?:mac(?:both|\s*mini・macbook|\s*版|\s*配布)?|laa\s*voice)(?:[^0-9\n]{0,24}|\s+\d+\.\d+(?:\.\d+)?[^0-9\n]{0,8})(\d{8,12})"#,
        options: [.caseInsensitive]
    )
    private static let regexRepoMention = try! NSRegularExpression(
        pattern: #"(?:git:)?(?:LaaFloralia/)?(?:/Users/laa/)?(?:dev/)?(hermes-conduit|trading-bot|voice-input|studio|journal|inventory|laa-brand-system|laa-kit(?:-[\w.]+)?|codex-skills|hq|brain|dev)(?:[@:=][0-9a-f]{6,40}|:master=|\s+master|\s+commit|\([0-9a-f]{7,})"#,
        options: [.caseInsensitive]
    )
    private static let regexTestScore = try! NSRegularExpression(
        pattern: #"(\d{1,4})\s*/\s*(\d{1,4})\s*(?:PASS|合格|テスト|tests?)"#,
        options: [.caseInsensitive]
    )
    private static let regexWhitespace = try! NSRegularExpression(
        pattern: #"\s+"#
    )

    private static let genericTriggerNote = "社長の指示・確認後に実行"

    static func cleanTitle(_ raw: String) -> String {
        let stripped = replace(regexTitleRawID, in: raw, with: "")
        return collapseSpaces(stripped)
    }

    static func rowHighlight(for item: LAAAllStaffFollowup) -> String {
        if item.status == .completedPendingOwner || item.status == .completed {
            if let done = item.completionSummary?.trimmingCharacters(in: .whitespacesAndNewlines), !done.isEmpty {
                let cleanedDone = cleanHumanProse(done)
                if !isMostlyEnglish(cleanedDone), !cleanedDone.isEmpty {
                    return truncate(firstSentence(cleanedDone), maxLength: 92)
                }
                if let brief = item.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !brief.isEmpty {
                    let cleanedBrief = cleanHumanProse(brief)
                    if !isMostlyEnglish(cleanedBrief), !cleanedBrief.isEmpty {
                        return truncate(firstSentence(cleanedBrief), maxLength: 92)
                    }
                }
                if !cleanedDone.isEmpty {
                    return truncate(firstSentence(cleanedDone), maxLength: 92)
                }
            }
        }

        if let brief = item.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !brief.isEmpty {
            let cleanedBrief = cleanHumanProse(brief)
            if !cleanedBrief.isEmpty {
                return truncate(firstSentence(cleanedBrief), maxLength: 92)
            }
        }

        if (item.status == .waiting || item.status == .ready),
           !item.trigger.conditionText.isEmpty,
           item.trigger.conditionText != genericTriggerNote {
            return truncate(cleanHumanProse(item.trigger.conditionText), maxLength: 92)
        }

        let cleanedInstruction = cleanHumanProse(item.instruction)
        return truncate(firstSentence(cleanedInstruction), maxLength: 92)
    }

    static func detailSummary(for item: LAAAllStaffFollowup) -> String {
        let hasCompletion = !(item.completionSummary?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        if item.status == .completedPendingOwner || item.status == .completed || hasCompletion {
            if let done = item.completionSummary?.trimmingCharacters(in: .whitespacesAndNewlines), !done.isEmpty {
                let cleanedDone = cleanHumanProse(done)
                if !isMostlyEnglish(cleanedDone), !cleanedDone.isEmpty {
                    return truncate(cleanedDone, maxLength: 240)
                }
                if let brief = item.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !brief.isEmpty {
                    let cleanedBrief = cleanHumanProse(brief)
                    if !isMostlyEnglish(cleanedBrief), !cleanedBrief.isEmpty {
                        return truncate(cleanedBrief, maxLength: 240)
                    }
                }
                if !cleanedDone.isEmpty {
                    return truncate(cleanedDone, maxLength: 240)
                }
            }
        }

        if let brief = item.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !brief.isEmpty {
            let cleanedBrief = cleanHumanProse(brief)
            if !cleanedBrief.isEmpty {
                return truncate(cleanedBrief, maxLength: 240)
            }
        }

        let cleanedInstruction = cleanHumanProse(item.instruction)
        return truncate(cleanedInstruction, maxLength: 240)
    }

    static func deliverables(for item: LAAAllStaffFollowup) -> [LAAAllStaffDeliverable] {
        var result: [LAAAllStaffDeliverable] = []
        var seenIDs = Set<String>()
        var repoNames: [String] = []
        var seenRepos = Set<String>()
        var repoRefCount = 0
        var hasTestFlight = false
        var hasMacRelease = false
        var hasVerification = false

        func appendUnique(_ deliverable: LAAAllStaffDeliverable) {
            guard !seenIDs.contains(deliverable.id) else { return }
            seenIDs.insert(deliverable.id)
            result.append(deliverable)
        }

        func recordRepo(_ rawSlug: String) {
            let display = friendlyRepoName(rawSlug)
            if !seenRepos.contains(display) {
                seenRepos.insert(display)
                repoNames.append(display)
            }
        }

        // 1. Parse explicit verifiedArtifacts first.
        for rawArtifact in item.verifiedArtifacts {
            let artifact = rawArtifact.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !artifact.isEmpty else { continue }

            // Skip bare internal project/requirement refs from top deliverable cards (preserved in technical details).
            if artifact.hasPrefix("prj_") && artifact.contains("/req_") {
                continue
            }

            // Clickable deep links / URLs.
            if let url = extractFirstURL(in: artifact) {
                let label = friendlyURLLabel(url)
                appendUnique(LAAAllStaffDeliverable(
                    id: "link:\(url.absoluteString)",
                    kind: .link,
                    symbolName: "arrow.up.right.square",
                    title: label.title,
                    detail: label.detail,
                    url: url
                ))
                continue
            }

            // iPhone TestFlight release.
            if artifact.localizedCaseInsensitiveContains("testflight") {
                hasTestFlight = true
                let build = firstCapture(regexTestFlightBuild, in: artifact)
                appendUnique(LAAAllStaffDeliverable(
                    id: "release:testflight",
                    kind: .release,
                    symbolName: "iphone",
                    title: "iPhone TestFlight 配信済み",
                    detail: build.map { "ビルド \($0)" },
                    url: nil
                ))
                continue
            }

            // Mac release.
            let lower = artifact.lowercased()
            if lower.hasPrefix("mac:") || lower.hasPrefix("macboth:") || lower.contains("mac mini") || lower.contains("macbook") {
                hasMacRelease = true
                let build = firstCapture(regexMacBuild, in: artifact)
                appendUnique(LAAAllStaffDeliverable(
                    id: "release:mac",
                    kind: .release,
                    symbolName: "laptopcomputer",
                    title: "Mac 配布・照合済み",
                    detail: build.map { "ビルド \($0)" },
                    url: nil
                ))
                continue
            }

            // Git / repository commit references -> group cleanly instead of raw SHA walls.
            let matchedRepos = allCaptures(regexRepoMention, in: artifact)
            if !matchedRepos.isEmpty {
                for slug in matchedRepos { recordRepo(slug) }
                repoRefCount += 1
                // Also extract notable markdown/doc paths if parenthesized inside the artifact.
                if let docNote = extractDocPathNote(in: artifact) {
                    appendUnique(LAAAllStaffDeliverable(
                        id: "doc:\(docNote)",
                        kind: .document,
                        symbolName: "doc.text",
                        title: "資料・手順を更新",
                        detail: docNote,
                        url: nil
                    ))
                }
                continue
            }

            // Document / file deliverable (non-SHA path).
            if artifact.hasSuffix(".md") || artifact.hasSuffix(".pdf") || artifact.hasSuffix(".html") || artifact.hasPrefix("work/") {
                let name = (artifact as NSString).lastPathComponent
                appendUnique(LAAAllStaffDeliverable(
                    id: "doc:\(name)",
                    kind: .document,
                    symbolName: "doc.text",
                    title: name,
                    detail: artifact.replacingOccurrences(of: "/Users/laa/", with: ""),
                    url: nil
                ))
                continue
            }

            // Verification / test / runtime evidence.
            if lower.contains("pass") || lower.contains("mismatch 0") || lower.contains("ok")
                || lower.contains("msg=") || lower.contains("test") || artifact.contains("合格") || artifact.contains("稼働") {
                hasVerification = true
                let detail = friendlyVerificationNote(artifact)
                appendUnique(LAAAllStaffDeliverable(
                    id: "verify:\(detail)",
                    kind: .verification,
                    symbolName: "checkmark.shield",
                    title: "検証・実稼働を確認",
                    detail: detail,
                    url: nil
                ))
                continue
            }

            let cleanText = cleanHumanProse(artifact)
            if !cleanText.isEmpty {
                appendUnique(LAAAllStaffDeliverable(
                    id: "item:\(cleanText)",
                    kind: .highlight,
                    symbolName: "checkmark.circle",
                    title: truncate(cleanText, maxLength: 72),
                    detail: nil,
                    url: nil
                ))
            }
        }

        // 2. Supplement from completionSummary so items with empty verifiedArtifacts
        //    still present concise, concrete deliverables at a glance.
        if let done = item.completionSummary?.trimmingCharacters(in: .whitespacesAndNewlines), !done.isEmpty {
            if let url = extractFirstURL(in: done) {
                let label = friendlyURLLabel(url)
                appendUnique(LAAAllStaffDeliverable(
                    id: "link:\(url.absoluteString)",
                    kind: .link,
                    symbolName: "arrow.up.right.square",
                    title: label.title,
                    detail: label.detail,
                    url: url
                ))
            }
            if !hasTestFlight, done.localizedCaseInsensitiveContains("testflight") {
                hasTestFlight = true
                let build = firstCapture(regexTestFlightBuild, in: done)
                appendUnique(LAAAllStaffDeliverable(
                    id: "release:testflight",
                    kind: .release,
                    symbolName: "iphone",
                    title: "iPhone TestFlight 配信済み",
                    detail: build.map { "ビルド \($0)" },
                    url: nil
                ))
            }
            if !hasMacRelease,
               (done.contains("3端末配信") || done.contains("Mac mini・MacBook") || done.contains("Mac両端末") || done.contains("両Mac") || done.contains("Mac版配布")) {
                hasMacRelease = true
                let build = firstCapture(regexMacBuild, in: done)
                appendUnique(LAAAllStaffDeliverable(
                    id: "release:mac",
                    kind: .release,
                    symbolName: "laptopcomputer",
                    title: done.contains("3端末配信") ? "iPhone・両Macへ3端末配信済み" : "Mac 配布・照合済み",
                    detail: build.map { "ビルド \($0)" },
                    url: nil
                ))
            }
            if repoNames.isEmpty {
                let foundRepos = allCaptures(regexRepoMention, in: done)
                for slug in foundRepos { recordRepo(slug) }
                repoRefCount = max(repoRefCount, repoNames.count)
            }
            if !hasVerification {
                if let score = extractTestScore(in: done) {
                    hasVerification = true
                    appendUnique(LAAAllStaffDeliverable(
                        id: "verify:\(score)",
                        kind: .verification,
                        symbolName: "checkmark.shield",
                        title: "テスト・検証に合格",
                        detail: score,
                        url: nil
                    ))
                } else if done.contains("稼働") || done.contains("確認済み") || done.contains("mismatch 0") || done.contains("合格") {
                    hasVerification = true
                    appendUnique(LAAAllStaffDeliverable(
                        id: "verify:runtime",
                        kind: .verification,
                        symbolName: "checkmark.shield",
                        title: "実稼働・実物照合を確認",
                        detail: nil,
                        url: nil
                    ))
                }
            }
            if done.contains("Brain提案書") {
                appendUnique(LAAAllStaffDeliverable(
                    id: "doc:brain-proposal",
                    kind: .document,
                    symbolName: "doc.text",
                    title: "Brain 提案書を反映",
                    detail: nil,
                    url: nil
                ))
            }
        }

        // Emit one grouped repository update row if any code/config repos were updated.
        if !repoNames.isEmpty {
            let repoList = repoNames.prefix(5).joined(separator: "・")
            let suffix = repoNames.count > 5 ? " ほか" : ""
            let detail = repoRefCount > 1 ? "\(repoList)\(suffix)（\(max(repoRefCount, repoNames.count))件の反映）" : "\(repoList)\(suffix)"
            appendUnique(LAAAllStaffDeliverable(
                id: "code:repos",
                kind: .code,
                symbolName: "chevron.left.forwardslash.chevron.right",
                title: "コード・設定を反映",
                detail: detail,
                url: nil
            ))
        }

        // 3. Guaranteed fallback for completed/pending items with no structured tokens:
        //    distill 1-2 clean highlight bullets from the cleaned summary.
        if result.isEmpty, item.status == .completedPendingOwner || item.status == .completed {
            let source = detailSummary(for: item)
            let clauses = source
                .components(separatedBy: CharacterSet(charactersIn: "。\n"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            for clause in clauses.prefix(2) {
                appendUnique(LAAAllStaffDeliverable(
                    id: "highlight:\(clause)",
                    kind: .highlight,
                    symbolName: "checkmark.circle",
                    title: truncate(clause, maxLength: 84),
                    detail: nil,
                    url: nil
                ))
            }
        }

        return Array(result.prefix(6))
    }

    static func hasTechnicalDetails(for item: LAAAllStaffFollowup) -> Bool {
        !item.verifiedArtifacts.isEmpty
            || item.linkedSessionId != nil
            || item.linkedContextSummary != nil
            || item.modelEffortLabel != nil
            || !item.instruction.isEmpty
            || !(item.completionSummary?.isEmpty ?? true)
    }

    // MARK: - Private helpers

    static func cleanHumanProse(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        text = replace(regexVerifiedPrefix, in: text, with: "")
        text = replace(regexOwnerDirectivePrefix, in: text, with: "")
        text = replace(regexParenHashList, in: text, with: "")
        text = replace(regexRepoHashToken, in: text, with: "")
        text = replace(regexAbsolutePath, in: text, with: "")
        text = replace(regexInternalID, in: text, with: "")
        text = replace(regexBareHash, in: text, with: "")
        text = text.replacingOccurrences(of: "()", with: "")
        text = text.replacingOccurrences(of: "（）", with: "")
        while text.contains("・・") {
            text = text.replacingOccurrences(of: "・・", with: "・")
        }
        text = collapseSpaces(text)
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: " ・、,.:：-"))
        return text
    }

    private static func isMostlyEnglish(_ text: String) -> Bool {
        var asciiLetters = 0
        var japaneseChars = 0
        for scalar in text.unicodeScalars {
            if (scalar.value >= 0x41 && scalar.value <= 0x5A) || (scalar.value >= 0x61 && scalar.value <= 0x7A) {
                asciiLetters += 1
            } else if (scalar.value >= 0x3040 && scalar.value <= 0x30FF) || (scalar.value >= 0x4E00 && scalar.value <= 0x9FFF) {
                japaneseChars += 1
            }
        }
        let total = asciiLetters + japaneseChars
        guard total >= 24 else { return false }
        return Double(asciiLetters) / Double(total) > 0.72 && japaneseChars < 8
    }

    private static func firstSentence(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        if let idx = text.firstIndex(where: { $0 == "。" || $0 == "\n" }) {
            let end = text[idx] == "。" ? text.index(after: idx) : idx
            let sentence = String(text[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            if sentence.count >= 12 { return sentence }
        }
        return text
    }

    private static func truncate(_ text: String, maxLength: Int) -> String {
        guard text.count > maxLength else { return text }
        let idx = text.index(text.startIndex, offsetBy: maxLength)
        return String(text[..<idx]).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    private static func collapseSpaces(_ text: String) -> String {
        replace(regexWhitespace, in: text, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func replace(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }

    private static func firstCapture(_ regex: NSRegularExpression, in text: String) -> String? {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges > 1,
              let capture = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[capture])
    }

    private static func allCaptures(_ regex: NSRegularExpression, in text: String) -> [String] {
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, options: [], range: range).compactMap { match in
            guard match.numberOfRanges > 1, let capture = Range(match.range(at: 1), in: text) else { return nil }
            return String(text[capture])
        }
    }

    private static func extractFirstURL(in text: String) -> URL? {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regexURL.firstMatch(in: text, options: [], range: range),
              let matchRange = Range(match.range, in: text) else { return nil }
        let candidate = String(text[matchRange]).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:)）"))
        return URL(string: candidate)
    }

    private static func friendlyURLLabel(_ url: URL) -> (title: String, detail: String?) {
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "laanotes" {
            let detail = url.path.isEmpty || url.path == "/" ? nil : url.path
            return ("Freesia で開く", detail)
        }
        if scheme == "hortensia" || scheme == "laa" {
            let host = url.host?.lowercased() ?? ""
            switch host {
            case "drive", "assets": return ("Drive ファイルを開く", url.path.isEmpty ? nil : url.path)
            case "brain", "doc", "tasks": return ("Freesia で開く", url.path.isEmpty || url.path == "/" ? nil : url.path)
            case "work":
                if url.pathComponents.dropFirst().first == "tasks" {
                    return ("Freesia で開く", url.path)
                }
                return ("Work 画面を開く", url.path.isEmpty ? nil : url.path)
            case "chat": return ("チャットを開く", url.path.isEmpty ? nil : url.path)
            default: return ("アプリ内で開く", url.absoluteString)
            }
        }
        let host = url.host ?? url.absoluteString
        let path = url.path == "/" ? nil : url.path
        return (host, path)
    }

    private static func friendlyRepoName(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower.hasPrefix("laa-kit") || lower == "laa-brand-system" { return "LAAKit" }
        switch lower {
        case "hermes-conduit": return "Hortensia"
        case "laa-notes": return "Freesia"
        case "trading-bot": return "Gazania"
        case "voice-input": return "Campanula"
        case "studio": return "Astrantia"
        case "journal": return "Triteleia"
        case "inventory": return "Alstroemeria"
        case "codex-skills": return "スキル"
        case "hq": return "HQ"
        case "brain": return "Brain"
        case "dev": return "共通基盤"
        default: return raw
        }
    }

    private static func extractDocPathNote(in artifact: String) -> String? {
        guard let start = artifact.firstIndex(of: "("), let end = artifact.lastIndex(of: ")"), start < end else { return nil }
        let inside = String(artifact[artifact.index(after: start)..<end])
            .replacingOccurrences(of: "/Users/laa/", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !inside.isEmpty, inside.contains(".md") || inside.contains("skills") else { return nil }
        return truncate(inside, maxLength: 68)
    }

    private static func friendlyVerificationNote(_ artifact: String) -> String {
        if let score = extractTestScore(in: artifact) { return score }
        if artifact.localizedCaseInsensitiveContains("mismatch 0") { return "定期実行・設定の不整合 0件" }
        if artifact.localizedCaseInsensitiveContains("all staff msg=") { return "All Staff への自動報告を確認" }
        return truncate(cleanHumanProse(artifact), maxLength: 68)
    }

    private static func extractTestScore(in text: String) -> String? {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regexTestScore.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges > 2,
              let passed = Range(match.range(at: 1), in: text),
              let total = Range(match.range(at: 2), in: text) else { return nil }
        return "テスト \(text[passed])/\(text[total]) 合格"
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
    @Published private(set) var readIsStale = false
    @Published private(set) var unavailableOnBridge = false

    private var lastLoadedAt: Date?
    private var lastETag: String?
    private var inFlightRefreshTask: Task<Void, Never>?

    var activeItems: [LAAAllStaffFollowup] {
        items.filter(\.status.isActive)
    }

    var pendingOwnerItems: [LAAAllStaffFollowup] {
        LAAAllStaffFollowupAPI.sortedPendingOwner(items)
    }

    var pendingAttentionItems: [LAAAllStaffFollowup] {
        LAAAllStaffFollowupAPI.partitionPendingOwner(items).attention
    }

    var pendingQuietItems: [LAAAllStaffFollowup] {
        LAAAllStaffFollowupAPI.partitionPendingOwner(items).quiet
    }

    var inProgressItems: [LAAAllStaffFollowup] {
        items.filter { $0.status == .inProgress || $0.status == .triggered }
    }

    var readyItems: [LAAAllStaffFollowup] {
        items.filter { $0.status == .ready }
    }

    var waitingItems: [LAAAllStaffFollowup] {
        items.filter { $0.status == .waiting }
    }

    /// All non-pending-owner active requests (in_progress, triggered, ready, waiting)
    /// shown together in the `進行中` tab in priority order.
    var workingItems: [LAAAllStaffFollowup] {
        inProgressItems + readyItems + waitingItems
    }

    var historyItems: [LAAAllStaffFollowup] {
        items.filter(\.status.isHistory)
    }

    var activeCount: Int {
        LAAAllStaffFollowupAPI.activeCount(in: items)
    }

    var pendingOwnerCount: Int {
        LAAAllStaffFollowupAPI.pendingOwnerCount(in: items)
    }

    func item(id: String) -> LAAAllStaffFollowup? {
        items.first { $0.id == id }
    }

    func refreshIfStale(_ bridge: LAABridgeSession, maxAge: TimeInterval = 20) async {
        if let lastLoadedAt, Date().timeIntervalSince(lastLoadedAt) < maxAge, !items.isEmpty {
            return
        }
        await refresh(bridge)
    }

    func refresh(_ bridge: LAABridgeSession) async {
        guard bridge.status == .paired else { return }
        if let existing = inFlightRefreshTask {
            await existing.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            self.loading = true
            defer { self.loading = false }
            do {
                let ifNoneMatch = self.items.isEmpty ? nil : self.lastETag
                let response: LAABridgeResponse<LAAAllStaffFollowupAPI.ListResponse> = try await bridge.request(
                    method: "GET",
                    path: LAAAllStaffFollowupAPI.basePath,
                    ifNoneMatch: ifNoneMatch,
                    timeout: 15
                )
                self.items = response.data.items
                self.lastETag = response.etag
                self.errorMessage = nil
                self.readIsStale = false
                self.unavailableOnBridge = false
                self.lastLoadedAt = Date()
            } catch is CancellationError {
                return
            } catch let http as LAABridgeHTTPError where http.status == 304 && !self.items.isEmpty {
                if let tag = http.currentETag { self.lastETag = tag }
                self.errorMessage = nil
                self.readIsStale = false
                self.unavailableOnBridge = false
                self.lastLoadedAt = Date()
            } catch let http as LAABridgeHTTPError where http.status == 404 {
                self.unavailableOnBridge = true
                self.readIsStale = false
                self.errorMessage = LAAAllStaffFollowupAPI.errorMessage(http)
            } catch {
                self.readIsStale = (error as? LAABridgeError)?.isConnectionInterrupted == true
                self.errorMessage = LAAAllStaffFollowupAPI.errorMessage(error)
            }
        }
        inFlightRefreshTask = task
        await task.value
        if inFlightRefreshTask == task {
            inFlightRefreshTask = nil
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

    @discardableResult
    func confirm(_ bridge: LAABridgeSession, id: String) async throws -> LAAAllStaffFollowup {
        saving = true
        defer { saving = false }
        let response: LAABridgeResponse<LAAAllStaffFollowupAPI.ItemResponse> = try await bridge.request(
            method: "POST",
            path: LAAAllStaffFollowupAPI.confirmPath(id),
            jsonBody: Data("{}".utf8),
            timeout: 20
        )
        upsert(response.data.item)
        errorMessage = nil
        return response.data.item
    }

    /// Safely confirms all `completed_pending_owner` items in one atomic Bridge call,
    /// with a graceful sequential fallback if running against a pre-bulk Bridge.
    @discardableResult
    func confirmAllPendingOwner(_ bridge: LAABridgeSession) async throws -> [String] {
        let pendingIDs = pendingOwnerItems.map(\.id)
        guard !pendingIDs.isEmpty else { return [] }
        saving = true
        defer { saving = false }
        let payload = try JSONEncoder().encode(
            LAAAllStaffFollowupAPI.BulkConfirmRequest(ids: nil, status: "completed_pending_owner")
        )
        do {
            let response: LAABridgeResponse<LAAAllStaffFollowupAPI.BulkConfirmResponse> = try await bridge.request(
                method: "POST",
                path: LAAAllStaffFollowupAPI.confirmBulkPath,
                jsonBody: payload,
                timeout: 25
            )
            for updated in response.data.items {
                upsert(updated)
            }
            errorMessage = nil
            return response.data.confirmedIds
        } catch let http as LAABridgeHTTPError where http.status == 404 {
            var confirmed: [String] = []
            for id in pendingIDs {
                let response: LAABridgeResponse<LAAAllStaffFollowupAPI.ItemResponse> = try await bridge.request(
                    method: "POST",
                    path: LAAAllStaffFollowupAPI.confirmPath(id),
                    jsonBody: Data("{}".utf8),
                    timeout: 20
                )
                upsert(response.data.item)
                confirmed.append(id)
            }
            errorMessage = nil
            return confirmed
        }
    }

    func reopen(
        _ bridge: LAABridgeSession,
        id: String,
        note: String?
    ) async throws -> LAAAllStaffFollowupAPI.ReopenResponse {
        saving = true
        defer { saving = false }
        let cleanNote = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = try JSONEncoder().encode(
            LAAAllStaffFollowupAPI.ReopenRequest(
                note: (cleanNote?.isEmpty == false) ? cleanNote : nil,
                status: "in_progress"
            )
        )
        let response: LAABridgeResponse<LAAAllStaffFollowupAPI.ReopenResponse> = try await bridge.request(
            method: "POST",
            path: LAAAllStaffFollowupAPI.reopenPath(id),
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
        lastETag = nil
        errorMessage = nil
    }

    private func upsert(_ item: LAAAllStaffFollowup) {
        lastETag = nil
        if let idx = items.firstIndex(where: { $0.id == item.id }) {
            items[idx] = item
        } else {
            items.insert(item, at: 0)
        }
    }
}
#endif
