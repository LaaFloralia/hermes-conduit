#if LAA_BUILD
import Foundation

// MARK: - Today › Goals Models (owner 2026-12-05, fup_75f517321672)

enum LAATodayGoalHorizon: String, CaseIterable, Identifiable, Sendable {
    case short
    case mid
    case long

    var id: String { rawValue }

    var title: String {
        switch self {
        case .short: LAACopy.Today.horizonShort
        case .mid: LAACopy.Today.horizonMid
        case .long: LAACopy.Today.horizonLong
        }
    }

    var timelineBand: LAATodayGoalsTimelineBand {
        switch self {
        case .short: .short
        case .mid: .mid
        case .long: .long
        }
    }
}

enum LAATodayGoalStatus: String, CaseIterable, Identifiable, Sendable {
    case draft
    case adopted
    case paused
    case completed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .draft: LAACopy.Today.draft
        case .adopted: LAACopy.Today.adopted
        case .paused: LAACopy.Today.paused
        case .completed: LAACopy.Today.completed
        }
    }

    var timelineStatus: LAATodayGoalsTimelineStatus {
        switch self {
        case .draft: .draft
        case .adopted: .adopted
        case .paused: .paused
        case .completed: .completed
        }
    }
}

struct LAATodayMilestone: Identifiable, Decodable, Equatable, Sendable {
    let id: String
    let title: String
    let targetDate: String?
    let done: Bool
    let overdue: Bool

    init(id: String, title: String, targetDate: String? = nil, done: Bool = false, overdue: Bool = false) {
        self.id = id
        self.title = title
        self.targetDate = targetDate
        self.done = done
        self.overdue = overdue
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        targetDate = try c.decodeIfPresent(String.self, forKey: .targetDate)
        done = (try? c.decodeIfPresent(Bool.self, forKey: .done)) ?? false
        overdue = (try? c.decodeIfPresent(Bool.self, forKey: .overdue)) ?? false
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, targetDate, done, overdue
    }
}

struct LAATodayGoal: Identifiable, Decodable, Equatable, Sendable {
    struct Progress: Decodable, Equatable, Sendable {
        let done: Int
        let total: Int
    }

    let id: String
    let title: String
    let successCriteria: String
    /// ISO YYYY-MM-DD kept strictly as text; never compared as Date.
    let targetDate: String?
    /// Nil for an unknown status from a newer Bridge; such rows stay hidden.
    let status: LAATodayGoalStatus?
    let note: String?
    /// Nil for an unknown horizon from a newer Bridge; such rows stay hidden.
    let horizon: LAATodayGoalHorizon?
    let horizonSource: String
    let overdue: Bool
    let progress: Progress?
    let milestones: [LAATodayMilestone]

    init(
        id: String,
        title: String,
        successCriteria: String,
        targetDate: String? = nil,
        status: LAATodayGoalStatus? = .adopted,
        note: String? = nil,
        horizon: LAATodayGoalHorizon? = .short,
        horizonSource: String = "derived",
        overdue: Bool = false,
        progress: Progress? = nil,
        milestones: [LAATodayMilestone] = []
    ) {
        self.id = id
        self.title = title
        self.successCriteria = successCriteria
        self.targetDate = targetDate
        self.status = status
        self.note = note
        self.horizon = horizon
        self.horizonSource = horizonSource
        self.overdue = overdue
        self.progress = progress
        self.milestones = milestones
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        successCriteria = (try? c.decodeIfPresent(String.self, forKey: .successCriteria)) ?? ""
        targetDate = try c.decodeIfPresent(String.self, forKey: .targetDate)
        status = (try? c.decodeIfPresent(String.self, forKey: .status)).flatMap { $0.flatMap(LAATodayGoalStatus.init(rawValue:)) }
        note = try c.decodeIfPresent(String.self, forKey: .note)
        horizon = (try? c.decodeIfPresent(String.self, forKey: .horizon)).flatMap { $0.flatMap(LAATodayGoalHorizon.init(rawValue:)) }
        horizonSource = (try? c.decodeIfPresent(String.self, forKey: .horizonSource)) ?? "derived"
        overdue = (try? c.decodeIfPresent(Bool.self, forKey: .overdue)) ?? false
        progress = try? c.decodeIfPresent(Progress.self, forKey: .progress)
        milestones = (try? c.decodeIfPresent([LAATodayMilestone].self, forKey: .milestones)) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, successCriteria, targetDate, status, note, horizon, horizonSource, overdue, progress, milestones
    }

    /// Only IDs allowed by Bridge/planSchema are interpolated into URL paths.
    static func validID(_ id: String) -> Bool {
        id.range(of: #"^[a-z0-9][a-z0-9-]{0,79}$"#, options: .regularExpression) != nil
    }

    var isVisible: Bool {
        status != nil && horizon != nil
    }

    var isOpen: Bool {
        status != nil && status != .completed
    }

    var statusSymbol: String {
        switch status {
        case .adopted: "●"
        case .draft: "○"
        case .paused: "□"
        case .completed: "✓"
        case nil: ""
        }
    }

    var progressLabel: String? {
        guard let progress, progress.total > 0 else { return nil }
        return "\(progress.done)/\(progress.total)"
    }

    var timelineInput: LAATodayGoalsTimelineGoalInput {
        LAATodayGoalsTimelineGoalInput(
            id: id,
            title: title,
            targetDate: targetDate,
            status: (status ?? .adopted).timelineStatus,
            horizon: horizon?.timelineBand,
            explicitHorizon: horizonSource == "explicit",
            milestones: milestones.map {
                LAATodayGoalsTimelineMilestoneInput(
                    id: $0.id,
                    title: $0.title,
                    targetDate: $0.targetDate,
                    done: $0.done
                )
            }
        )
    }
}

struct LAATodayProfitTarget: Decodable, Equatable, Sendable {
    let month: String
    let targetYen: Int?
    let goalId: String?
    let realizedYen: Int?
    let realizedState: String?

    init(month: String, targetYen: Int?, goalId: String? = nil, realizedYen: Int? = nil, realizedState: String? = nil) {
        self.month = month
        self.targetYen = targetYen
        self.goalId = goalId
        self.realizedYen = realizedYen
        self.realizedState = realizedState
    }

    var progressRatio: Double? {
        guard let target = targetYen, target > 0, let realized = realizedYen else { return nil }
        return min(max(Double(realized) / Double(target), 0), 1)
    }

    var isProvisional: Bool {
        realizedState == "provisional"
    }
}

struct LAATodayGoalsPayload: Decodable, Equatable, Sendable {
    struct Capabilities: Decodable, Equatable, Sendable {
        let writable: Bool
        let reason: String?
    }

    let revision: String
    let profitTarget: LAATodayProfitTarget?
    let goals: [LAATodayGoal]
    let capabilities: Capabilities

    init(revision: String, profitTarget: LAATodayProfitTarget?, goals: [LAATodayGoal], capabilities: Capabilities) {
        self.revision = revision
        self.profitTarget = profitTarget
        self.goals = goals
        self.capabilities = capabilities
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        revision = (try? c.decodeIfPresent(String.self, forKey: .revision)) ?? ""
        profitTarget = try? c.decodeIfPresent(LAATodayProfitTarget.self, forKey: .profitTarget)
        goals = (try? c.decodeIfPresent([LAATodayGoal].self, forKey: .goals)) ?? []
        capabilities = (try? c.decodeIfPresent(Capabilities.self, forKey: .capabilities))
            ?? Capabilities(writable: true, reason: nil)
    }

    private enum CodingKeys: String, CodingKey {
        case revision, profitTarget, goals, capabilities
    }
}

// MARK: - Write Payloads

struct LAATodayGoalDraft: Equatable, Sendable {
    var title: String
    var successCriteria: String
    var targetDate: String?
    /// Nil lets Bridge derive horizon from targetDate.
    var horizon: LAATodayGoalHorizon?
    var status: LAATodayGoalStatus
    var note: String?

    var isValid: Bool {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let c = successCriteria.trimmingCharacters(in: .whitespacesAndNewlines)
        return !t.isEmpty && t.count <= 320 && !c.isEmpty && c.count <= 320
    }
}

struct LAATodayGoalPatch: Equatable, Sendable {
    var title: String?
    var successCriteria: String?
    /// Nested optional: `.some(nil)` clears targetDate; `.none` omits it.
    var targetDate: String??
    /// Nested optional: `.some(nil)` reverts horizon to Auto; `.none` omits it.
    var horizon: LAATodayGoalHorizon??
    var status: LAATodayGoalStatus?
    /// Nested optional: `.some(nil)` clears note; `.none` omits it.
    var note: String??
}

// MARK: - Formatting & Japanese Content Copy

enum LAATodayGoalsCopy {
    private static func isJapanese(_ language: AppLanguage) -> Bool {
        LAATodayMonthAccessibility.effectiveLocale(for: language).language.languageCode?.identifier == "ja"
    }

    static var emptyDetail: String { emptyDetail(language: AppLanguage.current) }
    static func emptyDetail(language: AppLanguage) -> String {
        isJapanese(language) ? "右上の＋から目標を追加できます。" : "Tap + in the top right to add a goal."
    }

    static var unsupported: String { unsupported(language: AppLanguage.current) }
    static func unsupported(language: AppLanguage) -> String {
        isJapanese(language) ? "Macのアップデート待ちです" : "Waiting for Mac update"
    }

    static var unsupportedDetail: String { unsupportedDetail(language: AppLanguage.current) }
    static func unsupportedDetail(language: AppLanguage) -> String {
        isJapanese(language)
            ? "目標を使うには、MacのLAAアプリを最新にしてください。"
            : "Update the LAA app on your Mac to use Goals."
    }

    static var loadFailed: String { loadFailed(language: AppLanguage.current) }
    static func loadFailed(language: AppLanguage) -> String {
        isJapanese(language) ? "目標を読み込めませんでした。" : "Couldn't load goals."
    }

    static var readOnlyNote: String { readOnlyNote(language: AppLanguage.current) }
    static func readOnlyNote(language: AppLanguage) -> String {
        isJapanese(language)
            ? "plan.yamlの書式が自動更新対象外のため、閲覧のみ可能です。"
            : "plan.yaml uses a format outside automatic updates, so Goals is read-only."
    }

    static var conflictReloaded: String { conflictReloaded(language: AppLanguage.current) }
    static func conflictReloaded(language: AppLanguage) -> String {
        isJapanese(language)
            ? "別の場所で更新されました。最新を読み込みました。"
            : "Updated elsewhere. Reloaded the latest version."
    }

    static var chooseGoal: String { chooseGoal(language: AppLanguage.current) }
    static func chooseGoal(language: AppLanguage) -> String {
        isJapanese(language) ? "目標を選んでください" : "Select a goal"
    }

    static var deleteConfirmTitle: String { deleteConfirmTitle(language: AppLanguage.current) }
    static func deleteConfirmTitle(language: AppLanguage) -> String {
        isJapanese(language) ? "この目標を削除しますか？" : "Delete this goal?"
    }

    static var deleteConfirmMessage: String { deleteConfirmMessage(language: AppLanguage.current) }
    static func deleteConfirmMessage(language: AppLanguage) -> String {
        isJapanese(language)
            ? "関連する節目もあわせて削除されます。"
            : "Related milestones will also be deleted."
    }

    static var noMilestones: String { noMilestones(language: AppLanguage.current) }
    static func noMilestones(language: AppLanguage) -> String {
        isJapanese(language) ? "節目はまだ登録されていません。" : "No milestones added yet."
    }

    static var noTargetSet: String { noTargetSet(language: AppLanguage.current) }
    static func noTargetSet(language: AppLanguage) -> String {
        isJapanese(language) ? "未設定" : "Unset"
    }

    static var provisionalHint: String { provisionalHint(language: AppLanguage.current) }
    static func provisionalHint(language: AppLanguage) -> String {
        isJapanese(language)
            ? "暫定値（未確定エントリを含む）"
            : "Provisional (includes unconfirmed entries)"
    }

    static var profitTargetHelp: String { profitTargetHelp(language: AppLanguage.current) }
    static func profitTargetHelp(language: AppLanguage) -> String {
        isJapanese(language)
            ? "今月の事業粗利目標（円）を設定します。空欄にすると解除されます。"
            : "Set this month's gross profit target (JPY). Leave blank to clear."
    }

    static var unpairedPromptDetail: String { unpairedPromptDetail(language: AppLanguage.current) }
    static func unpairedPromptDetail(language: AppLanguage) -> String {
        isJapanese(language) ? "設定からMacに接続してください" : "Connect to your Mac from Settings."
    }

    // Short UI words for the Goals chronological timeline (SPEC.md section E)
    static let overdueHeading = "Overdue"
    static let anytimeHeading = "Anytime"
    static let nextLabel = "Next"
    static let expandLabel = "Expand"
    static let collapseLabel = "Collapse"
    static let jumpLabel = "Jump"

    static func bandTitle(_ band: LAATodayGoalsTimelineBand) -> String {
        switch band {
        case .short: LAACopy.Today.horizonShort
        case .mid: LAACopy.Today.horizonMid
        case .long: LAACopy.Today.horizonLong
        }
    }

    static func statusAccessibilityLabel(_ status: LAATodayGoalsTimelineStatus) -> String {
        switch status {
        case .adopted: LAACopy.Today.adopted
        case .draft: LAACopy.Today.draft
        case .paused: LAACopy.Today.paused
        case .completed: LAACopy.Today.completed
        }
    }

    static func formatYen(_ amount: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "ja_JP")
        let absText = formatter.string(from: NSNumber(value: abs(amount))) ?? "\(abs(amount))"
        return amount < 0 ? "-¥\(absText)" : "¥\(absText)"
    }

    static func shortDateLabel(_ iso: String?) -> String? {
        guard let iso, !iso.isEmpty else { return nil }
        let parts = iso.split(separator: "-")
        guard parts.count == 3, let month = Int(parts[1]), let day = Int(parts[2]) else { return iso }
        return "\(month)/\(day)"
    }

    static func actionError(_ error: Error, language: AppLanguage = AppLanguage.current) -> String {
        let japanese = isJapanese(language)
        if let http = error as? LAABridgeHTTPError {
            if let serverMsg = http.message, !serverMsg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return serverMsg
            }
            if http.code == "plan_conflict" { return conflictReloaded(language: language) }
            if http.status == 404 || http.status == 405 { return unsupportedDetail(language: language) }
            return japanese ? LAAWorkHTTP.message(http) : actionErrorFallback(language: language)
        }
        if let bridgeError = error as? LAABridgeError {
            return japanese ? bridgeError.japaneseText : englishBridgeErrorText(bridgeError)
        }
        return actionErrorFallback(language: language)
    }

    private static func actionErrorFallback(language: AppLanguage) -> String {
        isJapanese(language)
            ? "保存の結果を確認できません。読み直してください。"
            : "Couldn't confirm the save result. Please reload."
    }

    private static func englishBridgeErrorText(_ error: LAABridgeError) -> String {
        switch error {
        case .invalidAddress: return "Enter the Tailscale HTTPS address."
        case .networkUnreachable: return "Can't reach your Mac. Check Tailscale and the Mac connection."
        case .timeout: return "Your Mac timed out. Try again in a moment."
        case .tlsFailed: return "Couldn't verify a secure connection. Check the address and certificate."
        case .invalidResponse: return "Your Mac's response format doesn't match. Update the Mac app and try again."
        #if DEBUG
        case .laneMismatch: return "Couldn't verify the test lane address."
        #endif
        case .keychain: return "Couldn't save or read the connection on this device."
        case .revoked: return "This device's connection has expired. Connect again with a new code."
        case .unauthorized: return "Couldn't authenticate. Check the code's expiry and entry."
        case .forbidden: return "This device doesn't have the required permission."
        case .conflict: return "The operation conflicted. Check the current state."
        case .expired: return "The fetch position expired. Load again."
        case .rateLimited: return "Too many attempts. Try again later."
        case .unavailable: return "The Mac service is unavailable."
        case .other(503, "paseo_unavailable"): return "Can't connect to Mac Work."
        case .other: return "Your Mac didn't accept the request. Check the connection and try again."
        }
    }
}
#endif
