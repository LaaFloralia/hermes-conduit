#if LAA_BUILD
import Foundation

// MARK: - Today › Align Models (req_bfc1cb0df0bf)
// Mirrors Bridge `/v1/owner-alignment` (`laa.owner-alignment.v1`):
// Brain structured storage (Agent-optimized) rendered in natural Japanese for the owner.

enum LAATodayAlignmentCategory: String, CaseIterable, Identifiable, Codable, Sendable {
    case plan
    case routine
    case goal
    case mind
    case principle
    case experience

    var id: String { rawValue }

    /// Natural Japanese category title displayed in Hortensia.
    var titleJa: String {
        switch self {
        case .plan: "計画"
        case .routine: "ルーティン"
        case .goal: "目標"
        case .mind: "マインド"
        case .principle: "原則"
        case .experience: "経験"
        }
    }

    var subtitleJa: String {
        switch self {
        case .plan: "時系列で進めるやること"
        case .routine: "日々の習慣と行動リズム"
        case .goal: "到達点と達成条件"
        case .mind: "考え方と立て直し方"
        case .principle: "判断基準と価値観"
        case .experience: "経歴・強み・学び"
        }
    }

    var shortEn: String {
        switch self {
        case .plan: "Plan"
        case .routine: "Routine"
        case .goal: "Goal"
        case .mind: "Mind"
        case .principle: "Principle"
        case .experience: "Experience"
        }
    }

    var accessibilityIdentifier: String {
        "laa.today.alignment.category." + rawValue
    }

    /// Resolves `laa://focus/plan`, `laa://focus/mind`, `laa://focus/alignment?category=principle`,
    /// and legacy `laa://today/...` / `hortensia://today/...` aliases.
    static func category(for url: URL?) -> LAATodayAlignmentCategory? {
        guard let url,
              let scheme = url.scheme?.lowercased(), scheme == "laa" || scheme == "hortensia",
              let host = url.host?.lowercased(), host == "today" || host == "focus" else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard let first = parts.first?.lowercased() else { return nil }
        switch first {
        case "plan": return .plan
        case "mind", "mindset": return .mind
        case "principle", "principles": return .principle
        case "experience", "career": return .experience
        case "alignment", "align", "axis", "core":
            if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let raw = comps.queryItems?.first(where: { $0.name == "category" })?.value?.lowercased(),
               let matched = LAATodayAlignmentCategory(rawValue: raw) {
                return matched
            }
            if parts.count > 1, let matched = LAATodayAlignmentCategory(rawValue: parts[1].lowercased()) {
                return matched
            }
            return .plan
        default:
            return nil
        }
    }
}

enum LAATodayAlignmentStatus: String, CaseIterable, Identifiable, Codable, Sendable {
    case adopted
    case draft
    case paused
    case completed

    var id: String { rawValue }

    var labelJa: String {
        switch self {
        case .adopted: "確定"
        case .draft: "草案"
        case .paused: "保留"
        case .completed: "完了"
        }
    }

    var symbol: String {
        switch self {
        case .adopted: "●"
        case .draft: "○"
        case .paused: "□"
        case .completed: "✓"
        }
    }
}

enum LAATodayAlignmentOrigin: String, Decodable, Equatable, Sendable {
    case alignment
    case habits
    case planYAML = "plan_yaml"
    case brainDraft = "brain_draft"

    var labelJa: String {
        switch self {
        case .alignment: "壁打ち確定・管理"
        case .habits: "Routine正本"
        case .planYAML: "目標正本"
        case .brainDraft: "Brain草案"
        }
    }
}

struct LAATodayAlignmentItem: Identifiable, Decodable, Equatable, Sendable {
    let id: String
    let category: LAATodayAlignmentCategory?
    let titleJa: String
    let bodyJa: String
    let detailJa: String?
    let summaryEn: String?
    let agentDirectives: [String]
    let status: LAATodayAlignmentStatus?
    let statusLabelJa: String
    /// ISO YYYY-MM-DD kept strictly as text; never compared as Date.
    let targetDate: String?
    let timeframeJa: String?
    let order: Int
    let priority: Int?
    let tags: [String]
    let linkedGoalId: String?
    let linkedHabitId: String?
    let confirmedAt: String?
    let confirmedBy: String?
    let sourceNote: String?
    let origin: LAATodayAlignmentOrigin
    let editable: Bool
    let overdue: Bool
    let updatedAt: String?

    init(
        id: String,
        category: LAATodayAlignmentCategory?,
        titleJa: String,
        bodyJa: String,
        detailJa: String? = nil,
        summaryEn: String? = nil,
        agentDirectives: [String] = [],
        status: LAATodayAlignmentStatus? = .draft,
        statusLabelJa: String? = nil,
        targetDate: String? = nil,
        timeframeJa: String? = nil,
        order: Int = 100,
        priority: Int? = nil,
        tags: [String] = [],
        linkedGoalId: String? = nil,
        linkedHabitId: String? = nil,
        confirmedAt: String? = nil,
        confirmedBy: String? = nil,
        sourceNote: String? = nil,
        origin: LAATodayAlignmentOrigin = .alignment,
        editable: Bool = true,
        overdue: Bool = false,
        updatedAt: String? = nil
    ) {
        self.id = id
        self.category = category
        self.titleJa = titleJa
        self.bodyJa = bodyJa
        self.detailJa = detailJa
        self.summaryEn = summaryEn
        self.agentDirectives = agentDirectives
        self.status = status
        self.statusLabelJa = statusLabelJa ?? status?.labelJa ?? "草案"
        self.targetDate = targetDate
        self.timeframeJa = timeframeJa
        self.order = order
        self.priority = priority
        self.tags = tags
        self.linkedGoalId = linkedGoalId
        self.linkedHabitId = linkedHabitId
        self.confirmedAt = confirmedAt
        self.confirmedBy = confirmedBy
        self.sourceNote = sourceNote
        self.origin = origin
        self.editable = editable
        self.overdue = overdue
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        let rawCat = try? c.decodeIfPresent(String.self, forKey: .category)
        category = rawCat.flatMap(LAATodayAlignmentCategory.init(rawValue:))
        titleJa = try c.decode(String.self, forKey: .titleJa)
        bodyJa = (try? c.decodeIfPresent(String.self, forKey: .bodyJa)) ?? titleJa
        detailJa = try? c.decodeIfPresent(String.self, forKey: .detailJa)
        summaryEn = try? c.decodeIfPresent(String.self, forKey: .summaryEn)
        agentDirectives = (try? c.decodeIfPresent([String].self, forKey: .agentDirectives)) ?? []
        let rawStatus = try? c.decodeIfPresent(String.self, forKey: .status)
        status = rawStatus.flatMap(LAATodayAlignmentStatus.init(rawValue:))
        statusLabelJa = (try? c.decodeIfPresent(String.self, forKey: .statusLabelJa))
            ?? status?.labelJa
            ?? "草案"
        targetDate = try? c.decodeIfPresent(String.self, forKey: .targetDate)
        timeframeJa = try? c.decodeIfPresent(String.self, forKey: .timeframeJa)
        order = (try? c.decodeIfPresent(Int.self, forKey: .order)) ?? 100
        priority = try? c.decodeIfPresent(Int.self, forKey: .priority)
        tags = (try? c.decodeIfPresent([String].self, forKey: .tags)) ?? []
        linkedGoalId = try? c.decodeIfPresent(String.self, forKey: .linkedGoalId)
        linkedHabitId = try? c.decodeIfPresent(String.self, forKey: .linkedHabitId)
        confirmedAt = try? c.decodeIfPresent(String.self, forKey: .confirmedAt)
        confirmedBy = try? c.decodeIfPresent(String.self, forKey: .confirmedBy)
        sourceNote = try? c.decodeIfPresent(String.self, forKey: .sourceNote)
        let rawOrigin = try? c.decodeIfPresent(String.self, forKey: .origin)
        origin = rawOrigin.flatMap(LAATodayAlignmentOrigin.init(rawValue:)) ?? .alignment
        editable = (try? c.decodeIfPresent(Bool.self, forKey: .editable)) ?? true
        overdue = (try? c.decodeIfPresent(Bool.self, forKey: .overdue)) ?? false
        updatedAt = try? c.decodeIfPresent(String.self, forKey: .updatedAt)
    }

    private enum CodingKeys: String, CodingKey {
        case id, category, titleJa, bodyJa, detailJa, summaryEn, agentDirectives
        case status, statusLabelJa, targetDate, timeframeJa, order, priority, tags
        case linkedGoalId, linkedHabitId, confirmedAt, confirmedBy, sourceNote
        case origin, editable, overdue, updatedAt
    }

    static func validID(_ id: String) -> Bool {
        id.range(of: #"^[a-z0-9][a-z0-9_-]{0,79}$"#, options: .regularExpression) != nil
    }

    var isVisible: Bool {
        category != nil && status != nil
    }

    var displayWhenJa: String? {
        if let tf = timeframeJa?.trimmingCharacters(in: .whitespacesAndNewlines), !tf.isEmpty {
            return tf
        }
        if let td = targetDate?.trimmingCharacters(in: .whitespacesAndNewlines), !td.isEmpty {
            return td
        }
        return nil
    }

    var statusSymbol: String {
        status?.symbol ?? "○"
    }
}

struct LAATodayAlignmentCategoryCounts: Decodable, Equatable, Sendable {
    let total: Int
    let adopted: Int
    let draft: Int
    let paused: Int
    let completed: Int
}

struct LAATodayAlignmentCategoryMeta: Identifiable, Decodable, Equatable, Sendable {
    let id: String
    let titleJa: String
    let subtitleJa: String
    let shortEn: String
    let notePath: String
    let noteStatus: String
    let lastConfirmedAt: String?
    let counts: LAATodayAlignmentCategoryCounts

    var category: LAATodayAlignmentCategory? {
        LAATodayAlignmentCategory(rawValue: id)
    }

    var noteStatusJa: String {
        switch noteStatus {
        case "adopted": "採用済み"
        case "draft": "草案"
        case "unfilled": "未記入"
        case "missing": "未作成"
        default: "未確認"
        }
    }
}

struct LAATodayAlignmentCapabilities: Decodable, Equatable, Sendable {
    let writable: Bool
    let brainSync: Bool
}

struct LAATodayAlignmentSummary: Decodable, Equatable, Sendable {
    let total: Int
    let adopted: Int
    let draft: Int
    let completed: Int
}

struct LAATodayAlignmentPayload: Decodable, Equatable, Sendable {
    let schema: String
    let revision: String
    let updatedAt: String
    let today: String
    let capabilities: LAATodayAlignmentCapabilities
    let summary: LAATodayAlignmentSummary
    let categories: [LAATodayAlignmentCategoryMeta]
    let items: [LAATodayAlignmentItem]
}

struct LAATodayAlignmentDraft: Equatable, Sendable {
    var category: LAATodayAlignmentCategory = .plan
    var titleJa: String = ""
    var bodyJa: String = ""
    var detailJa: String = ""
    var summaryEn: String = ""
    var timeframeJa: String = ""
    var targetDate: String = ""
    var status: LAATodayAlignmentStatus = .adopted

    var isValid: Bool {
        let t = titleJa.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        let d = targetDate.trimmingCharacters(in: .whitespacesAndNewlines)
        if !d.isEmpty && !Self.isValidISODate(d) { return false }
        return true
    }

    static func isValidISODate(_ value: String) -> Bool {
        value.range(of: #"^\d{4}-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])$"#, options: .regularExpression) != nil
    }
}

struct LAATodayAlignmentPatch: Equatable, Sendable {
    var category: LAATodayAlignmentCategory?
    var titleJa: String?
    var bodyJa: String?
    var detailJa: String??
    var summaryEn: String??
    var timeframeJa: String??
    var targetDate: String??
    var status: LAATodayAlignmentStatus?
}

enum LAATodayAlignmentCopy {
    static let unsupported = "Bridgeの更新が必要です"
    static let unsupportedDetail = "Mac miniのBridgeを再起動して最新版の壁打ち同期を有効にしてください。"
    static let loadFailed = "読み込みに失敗しました"
    static let unpairedDetail = "Macと接続すると、Monetとの壁打ちで決めた計画・ルーティン・目標・マインド・原則・経験が日本語で同期されます。"
    static let chooseItem = "項目を選択してください"
    static let emptyDetail = "右上の＋から追加するか、Monetとの壁打ちで確定するとここに日本語で反映されます。"
    static let adoptAction = "確定にする"
    static let markComplete = "完了にする"
    static let markReopen = "未完了に戻す"
    static let openRoutineTab = "Routineを開く"
    static let openGoalsTab = "Goalsを開く"
    static let deleteConfirmTitle = "この項目を削除しますか？"
    static let deleteConfirmBody = "Brainの同期データから削除されます。"
    static let agentSummaryHeading = "Agent Summary (EN)"
    static let noteSourceLabel = "Brain同期先"
    static let statusAdoptedHint = "確定済み"
    static let statusDraftHint = "草案・未確定"

    static func actionError(_ error: Error) -> String {
        if let http = error as? LAABridgeHTTPError {
            if let message = http.message, !message.isEmpty { return message }
            return "通信エラー（\(http.status)）が発生しました。"
        }
        if let bridgeError = error as? LAABridgeError {
            return bridgeError.japaneseText
        }
        return "保存に失敗しました。時間をおいて再試行してください。"
    }

    /// Chronological comparator for Plan items (ISO text comparison only; never Date <= / >=).
    static func sortedItems(_ items: [LAATodayAlignmentItem], for category: LAATodayAlignmentCategory) -> [LAATodayAlignmentItem] {
        let filtered = items.filter { $0.category == category && $0.isVisible }
        if category == .plan {
            return filtered.sorted { a, b in
                let aDone = a.status == .completed
                let bDone = b.status == .completed
                if aDone != bDone { return !aDone }
                if !aDone {
                    let aDate = a.targetDate ?? ""
                    let bDate = b.targetDate ?? ""
                    if !aDate.isEmpty && !bDate.isEmpty && aDate != bDate {
                        return aDate < bDate
                    }
                    if aDate.isEmpty != bDate.isEmpty {
                        return !aDate.isEmpty
                    }
                } else if let ad = a.targetDate, let bd = b.targetDate, ad != bd {
                    return ad > bd
                }
                if a.order != b.order { return a.order < b.order }
                return a.id < b.id
            }
        }
        func rank(_ s: LAATodayAlignmentStatus?) -> Int {
            switch s {
            case .adopted: 0
            case .draft: 1
            case .paused: 2
            case .completed: 3
            case nil: 9
            }
        }
        return filtered.sorted { a, b in
            let ra = rank(a.status)
            let rb = rank(b.status)
            if ra != rb { return ra < rb }
            if a.order != b.order { return a.order < b.order }
            return a.id < b.id
        }
    }
}
#endif
