#if LAA_BUILD
import Foundation

// MARK: - Work › Decisions › Proposals Models (owner 2026-12-05, fup_75f517321672)

struct LAAToolProposal: Identifiable, Decodable, Equatable, Sendable {
    enum Status: String, Codable, Sendable {
        case open
        case deferred
        case adopted
        case done
        case dismissed
    }

    enum PricingType: String, Codable, Sendable {
        case free
        case paid
        case freemium
        case usage
    }

    enum Effort: String, Codable, Sendable {
        case small
        case medium
        case large
    }

    struct Tool: Codable, Equatable, Sendable {
        let name: String
        let vendor: String?
        let url: String?

        var safeHTTPSURL: URL? {
            guard let raw = url?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let parsed = URL(string: raw),
                  parsed.scheme?.lowercased() == "https",
                  parsed.host != nil else { return nil }
            return parsed
        }
    }

    struct Cost: Codable, Equatable, Sendable {
        let amount: Double
        let currency: String
        let period: String
        let taxIncluded: Bool?
        let note: String?

        init(amount: Double, currency: String, period: String, taxIncluded: Bool? = nil, note: String? = nil) {
            self.amount = amount
            self.currency = currency
            self.period = period
            self.taxIncluded = taxIncluded
            self.note = note
        }
    }

    struct Purchase: Codable, Equatable, Sendable {
        let state: String
        let approvedAt: String?
        let approvedCost: Cost?
    }

    enum ApprovalDialogMode: Equatable, Sendable {
        case freeImmediate
        case paidWithCost(Cost)
        case freemiumOrUsageWithCost(Cost)
        case nonFreeWithoutCost
    }

    let id: String
    /// Short proposal reference (e.g. `T08`), omitted when the Bridge does not send one.
    let ref: String?
    /// Nil for an unknown status from a newer Bridge; hidden from lists.
    let status: Status?
    let title: String
    let targetApp: String
    let targetAppLabel: String
    let tool: Tool
    /// Nil for an unknown pricingType; treated fail-closed as paid.
    let pricingType: PricingType?
    let cost: Cost?
    let expectedOutcome: String
    let rationale: String
    let evidence: String?
    let effort: Effort?
    let requiresOwnerPurchaseApproval: Bool
    let purchase: Purchase?
    let deferUntil: String?
    let createdAt: String?

    init(
        id: String,
        status: Status? = .open,
        title: String,
        targetApp: String = "business",
        targetAppLabel: String = "Magnolia",
        tool: Tool,
        pricingType: PricingType? = .free,
        cost: Cost? = nil,
        expectedOutcome: String = "",
        rationale: String = "",
        evidence: String? = nil,
        effort: Effort? = .small,
        requiresOwnerPurchaseApproval: Bool = false,
        purchase: Purchase? = nil,
        deferUntil: String? = nil,
        createdAt: String? = nil,
        ref: String? = nil
    ) {
        self.id = id
        self.ref = ref
        self.status = status
        self.title = title
        self.targetApp = targetApp
        self.targetAppLabel = targetAppLabel
        self.tool = tool
        self.pricingType = pricingType
        self.cost = cost
        self.expectedOutcome = expectedOutcome
        self.rationale = rationale
        self.evidence = evidence
        self.effort = effort
        self.requiresOwnerPurchaseApproval = requiresOwnerPurchaseApproval
        self.purchase = purchase
        self.deferUntil = deferUntil
        self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        ref = try? c.decodeIfPresent(String.self, forKey: .ref)
        status = (try? c.decodeIfPresent(String.self, forKey: .status)).flatMap { $0.flatMap(Status.init(rawValue:)) }
        title = try c.decode(String.self, forKey: .title)
        targetApp = (try? c.decodeIfPresent(String.self, forKey: .targetApp)) ?? "company"
        targetAppLabel = (try? c.decodeIfPresent(String.self, forKey: .targetAppLabel)) ?? targetApp
        tool = (try? c.decode(Tool.self, forKey: .tool)) ?? Tool(name: title, vendor: nil, url: nil)
        pricingType = (try? c.decodeIfPresent(String.self, forKey: .pricingType)).flatMap { $0.flatMap(PricingType.init(rawValue:)) }
        cost = try? c.decodeIfPresent(Cost.self, forKey: .cost)
        expectedOutcome = (try? c.decodeIfPresent(String.self, forKey: .expectedOutcome)) ?? ""
        rationale = (try? c.decodeIfPresent(String.self, forKey: .rationale)) ?? ""
        evidence = try? c.decodeIfPresent(String.self, forKey: .evidence)
        effort = (try? c.decodeIfPresent(String.self, forKey: .effort)).flatMap { $0.flatMap(Effort.init(rawValue:)) }
        // Fail closed if flag is absent: unknown defaults to requiring approval.
        requiresOwnerPurchaseApproval = (try? c.decodeIfPresent(Bool.self, forKey: .requiresOwnerPurchaseApproval)) ?? true
        purchase = try? c.decodeIfPresent(Purchase.self, forKey: .purchase)
        deferUntil = try? c.decodeIfPresent(String.self, forKey: .deferUntil)
        createdAt = try? c.decodeIfPresent(String.self, forKey: .createdAt)
    }

    private enum CodingKeys: String, CodingKey {
        case id, ref, status, title, targetApp, targetAppLabel, tool, pricingType, cost
        case expectedOutcome, rationale, evidence, effort, requiresOwnerPurchaseApproval
        case purchase, deferUntil, createdAt
    }

    static func validID(_ id: String) -> Bool {
        id.range(of: #"^tpr_[0-9a-f]{16}$"#, options: .regularExpression) != nil
    }

    /// Fail-closed client boundary (SPEC §4.2.3): unknown or missing pricingType is treated as paid.
    var needsPurchaseConfirmation: Bool {
        requiresOwnerPurchaseApproval || pricingType != .free
    }

    var approvalDialogMode: ApprovalDialogMode {
        if !needsPurchaseConfirmation { return .freeImmediate }
        guard let cost else { return .nonFreeWithoutCost }
        if pricingType == .freemium || pricingType == .usage {
            return .freemiumOrUsageWithCost(cost)
        }
        return .paidWithCost(cost)
    }

    var isOpen: Bool { status == .open }
    var isActionable: Bool { status == .open || status == .deferred }
    var listed: Bool { status == .open || status == .deferred || status == .adopted || status == .done }

    var statusSymbol: String {
        switch status {
        case .open: "○"
        case .deferred: "□"
        case .adopted, .done: "●"
        case .dismissed, nil: ""
        }
    }

    /// Encodes the exact POST /v1/tool-proposals/{id}/adopt body obeying §4.2.4.
    static func adoptRequestBody(for proposal: LAAToolProposal, purchaseApproved: Bool) throws -> Data {
        if !proposal.needsPurchaseConfirmation {
            return Data("{}".utf8)
        }
        if purchaseApproved {
            guard let cost = proposal.cost else {
                throw LAABridgeError.invalidResponse
            }
            let payload: [String: Any] = [
                "purchaseApproved": true,
                "approvedCost": [
                    "amount": cost.amount,
                    "currency": cost.currency,
                    "period": cost.period,
                ],
            ]
            return try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        }
        let payload: [String: Any] = ["purchaseApproved": false]
        return try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }
}

struct LAAToolProposalPage: Decodable, Equatable, Sendable {
    struct Counts: Decodable, Equatable, Sendable {
        let open: Int
        let deferred: Int
        let adopted: Int
        let done: Int
    }

    let items: [LAAToolProposal]
    let counts: Counts?
}

struct LAAToolProposalResult: Decodable, Equatable, Sendable {
    let proposal: LAAToolProposal
}

enum LAAToolProposalFilter: String, CaseIterable, Identifiable, Sendable {
    case open
    case deferred
    case adopted

    var id: String { rawValue }

    var title: String {
        switch self {
        case .open: LAAToolProposalCopy.filterOpen
        case .deferred: LAAToolProposalCopy.filterDeferred
        case .adopted: LAAToolProposalCopy.filterAdopted
        }
    }

    func matches(_ item: LAAToolProposal) -> Bool {
        switch self {
        case .open: item.status == .open
        case .deferred: item.status == .deferred
        case .adopted: item.status == .adopted || item.status == .done
        }
    }
}

enum LAAToolProposalOrder {
    /// Newest first by ISO-8601 timestamp string (avoids Date comparison operators).
    static func sorted(_ items: [LAAToolProposal]) -> [LAAToolProposal] {
        items.enumerated().sorted { lhs, rhs in
            let a = lhs.element.createdAt ?? ""
            let b = rhs.element.createdAt ?? ""
            if a != b { return a > b }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }
}

enum LAAToolProposalCopy {
    // Short English UI labels
    static let section = "Proposals"
    static let filterOpen = "Open"
    static let filterDeferred = "Deferred"
    static let filterAdopted = "Adopted"
    static let adopt = "Adopt"
    static let deferAction = "Defer"
    static let dismiss = "Dismiss"
    static let approvePurchase = "Approve Purchase"
    static let adoptWithoutPurchase = "Adopt Without Purchase"
    static let cancel = "Cancel"
    static let tool = "Tool"
    static let cost = "Cost"
    static let outcome = "Outcome"
    static let why = "Why"
    static let evidence = "Evidence"
    static let effort = "Effort"
    static let noProposals = "No Proposals"

    // Japanese content, status, and boundary messages (SPEC §4.2.4)
    static let unsupported = "Macのアップデート待ちです"
    static let unsupportedDetail = "ツール導入提案を使うには、MacのLAAアプリを最新にしてください。"
    static let loadFailed = "ツール導入提案を読み込めませんでした。"
    static let chooseProposal = "ツール導入提案を選んでください"
    static let costMismatchReloaded = "内容が更新されました。金額を確認してください。"
    static let missingCostNote = "金額が未確定のため、購入の承認はできません。"
    static let purchaseNotApprovedStatus = "購入は未承認（無料の範囲で導入）"
    static let confirmPurchaseTitle = "有料契約の承認"
    static let deferLater2Weeks = "2週間後に再表示"
    static let deferNoDate = "期限なしで保留"

    static func pricingBadge(_ pricing: LAAToolProposal.PricingType?) -> String {
        switch pricing {
        case .free: "Free"
        case .paid: "Paid"
        case .freemium: "Freemium"
        case .usage: "Usage"
        case nil: "Paid"
        }
    }

    static func formatCost(_ cost: LAAToolProposal.Cost?) -> String? {
        guard let cost else { return nil }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US")
        formatter.maximumFractionDigits = cost.currency.uppercased() == "JPY" ? 0 : 2
        let num = formatter.string(from: NSNumber(value: cost.amount)) ?? "\(cost.amount)"
        let symbol = cost.currency.uppercased() == "JPY" ? "¥" : (cost.currency.uppercased() == "USD" ? "$" : "\(cost.currency.uppercased()) ")
        let periodSuffix: String
        switch cost.period {
        case "month": periodSuffix = " / month"
        case "year": periodSuffix = " / year"
        case "once": periodSuffix = " once"
        case "usage": periodSuffix = " usage"
        default: periodSuffix = ""
        }
        return "\(symbol)\(num)\(periodSuffix)"
    }

    static func formatCostJapanese(_ cost: LAAToolProposal.Cost) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.maximumFractionDigits = cost.currency.uppercased() == "JPY" ? 0 : 2
        let num = formatter.string(from: NSNumber(value: cost.amount)) ?? "\(cost.amount)"
        let symbol = cost.currency.uppercased() == "JPY" ? "¥" : (cost.currency.uppercased() == "USD" ? "$" : "\(cost.currency.uppercased()) ")
        let periodJa: String
        switch cost.period {
        case "month": periodJa = " / 月"
        case "year": periodJa = " / 年"
        case "once": periodJa = "（買い切り）"
        case "usage": periodJa = "（従量）"
        default: periodJa = ""
        }
        return "\(symbol)\(num)\(periodJa)"
    }

    static func paidConfirmationMessage(toolName: String, cost: LAAToolProposal.Cost) -> String {
        "有料の契約を承認しますか。\n\(toolName) — \(formatCostJapanese(cost))。承認すると、この金額の範囲でMonetが契約の手続きを進めます。金額や条件が変わる場合は、判断ボードで改めて確認します。"
    }

    static func purchaseStateLabel(_ proposal: LAAToolProposal) -> String? {
        guard proposal.status == .adopted || proposal.status == .done else { return nil }
        guard proposal.pricingType != .free else { return nil }
        if proposal.purchase?.state == "approved", let approvedCost = proposal.purchase?.approvedCost ?? proposal.cost {
            return "購入承認済み（\(formatCostJapanese(approvedCost))まで）"
        }
        if proposal.purchase?.state == "not_approved" {
            return purchaseNotApprovedStatus
        }
        return nil
    }

    static func effortText(_ effort: LAAToolProposal.Effort?) -> String? {
        switch effort {
        case .small: "小"
        case .medium: "中"
        case .large: "大"
        case nil: nil
        }
    }

    static func subtitle(_ item: LAAToolProposal) -> String {
        var parts = [item.targetAppLabel, pricingBadge(item.pricingType)]
        if item.status == .deferred, let until = item.deferUntil, !until.isEmpty {
            parts.append(until)
        }
        return parts.joined(separator: " · ")
    }

    /// Card cost string matching SPEC.md §A (`無料`, `月額 ¥1,200`, `年額 ¥12,000`, `¥5,000（買い切り）`, `従量`).
    static func cardCostText(_ item: LAAToolProposal) -> String {
        if item.pricingType == .free { return "無料" }
        guard let cost = item.cost else { return "金額未確定" }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.maximumFractionDigits = cost.currency.uppercased() == "JPY" ? 0 : 2
        let num = formatter.string(from: NSNumber(value: cost.amount)) ?? "\(cost.amount)"
        let symbol = cost.currency.uppercased() == "JPY" ? "¥" : (cost.currency.uppercased() == "USD" ? "$" : "\(cost.currency.uppercased()) ")
        switch cost.period {
        case "month": return "月額 \(symbol)\(num)"
        case "year": return "年額 \(symbol)\(num)"
        case "once": return "\(symbol)\(num)（買い切り）"
        case "usage": return "\(symbol)\(num)（従量）"
        default: return "\(symbol)\(num)"
        }
    }

    static func accessibilityLabel(_ item: LAAToolProposal, now: Date = Date()) -> String {
        var parts = ["提案"]
        if let ref = LAAWorkRef.display(item.ref) { parts.append(ref) }
        parts.append(pricingBadge(item.pricingType))
        parts.append(item.title)
        parts.append("費用 \(cardCostText(item))")
        if let deadline = LAADecisionCardMetrics.deadlineText(isoDate: item.deferUntil, now: now) {
            parts.append(deadline)
        }
        parts.append(item.targetAppLabel)
        if let purchase = purchaseStateLabel(item) { parts.append(purchase) }
        return parts.joined(separator: "、")
    }

    static func actionError(_ error: Error) -> String {
        if let http = error as? LAABridgeHTTPError {
            if http.code == "proposal_cost_mismatch" { return costMismatchReloaded }
            if let serverMsg = http.message, !serverMsg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return serverMsg
            }
            if http.status == 404 || http.status == 405 { return unsupportedDetail }
            return LAAWorkHTTP.message(http)
        }
        if let bridgeError = error as? LAABridgeError {
            return bridgeError.japaneseText
        }
        return "送信の結果を確認できません。読み直してください。"
    }
}
#endif
