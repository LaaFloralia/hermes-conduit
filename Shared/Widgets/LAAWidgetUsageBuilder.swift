#if LAA_BUILD
import Foundation
import SwiftUI
import LAAKit
import WidgetKit

enum LAAWidgetUsageBuilder {
    /// One ordered list for the app's Usage screen: every service is a card
    /// in this order (owner, 2026-11-29: no folded 「Others」 any more), then
    /// Storage, then the On Hold disclosure. Only AI Ultra's two accounts
    /// (Ultra1 and Ultra2) reach the widget (owner, 2026-12-09); Claude Ultra
    /// moved to On Hold and off the widget the same day. Codex and GPT API
    /// left on 2026-11-28 (D-42); DeepSeek API and Liquid AI left the screen
    /// on 2026-11-29.
    struct Slot {
        /// `accountGroup`: the rows whose `group` is `provider`, one per
        /// account, shown together. `benefits`: the AI Ultra subscription's
        /// metered extras, one row each (`provider.<group>.<key>`).
        enum Reading { case weeklyQuota, balance, credits, accountGroup, benefits }
        let provider: String
        let name: String
        let reading: Reading
        /// Whether the home-screen widget lists this provider.
        let showsInWidget: Bool
        /// Whether this provider is pending cancellation and folded into the
        /// Usage screen's bottom collapsed `On Hold` disclosure (2026-12-05).
        let isOnHold: Bool

        init(provider: String, name: String, reading: Reading, showsInWidget: Bool, isOnHold: Bool = false) {
            self.provider = provider
            self.name = name
            self.reading = reading
            self.showsInWidget = showsInWidget
            self.isOnHold = isOnHold
        }
    }

    static let slots: [Slot] = [
        // AI Ultra (owner, 2026-11-29): the Ultra account on top, then
        // AI Ultra 2 (2026-12-09) as its own card, with the Antigravity mark.
        Slot(provider: googleGroup, name: aiUltraName, reading: .accountGroup, showsInWidget: true),
        // ChatGPT Pro subscription (owner, 2026-12-12): restored to active Usage & Widget
        // alongside AI Ultra, reading weekly Pro quota via CodexBar OAuth.
        Slot(provider: "codex", name: chatGPTName, reading: .weeklyQuota, showsInWidget: true, isOnHold: false),
        Slot(provider: "codex-plus", name: "ChatGPT Plus", reading: .weeklyQuota, showsInWidget: false),
        // The subscription's extras with a meter: the API development
        // credit, Flow, Flow Music and storage (hq/harness/benefits.json through the feed),
        // one card per Ultra account: AI Ultra (Others), then AI Ultra 2 (Others).
        // Colab is shown in its dedicated Colab card, not inside Others (owner, 2026-12-14).
        Slot(provider: benefitsGroup, name: aiUltraOthersName, reading: .benefits, showsInWidget: false),
        // Unified Muse entry (owner, 2026-12-07): single consolidated weekly Free allowance card.
        Slot(provider: "muse", name: "Muse", reading: .weeklyQuota, showsInWidget: false),
        // DeepInfra prepaid credit balance (owner, 2026-12-18): active Usage card with periodic
        // /payment/checklist balance refresh ($20 prepaid, Auto Top-Up OFF).
        Slot(provider: "deepinfra", name: "DeepInfra", reading: .balance, showsInWidget: false, isOnHold: false),
        // Refuseless /v1/credits balance (owner, 2026-12-14): restored to active Usage;
        // renders an honest unconfigured state when no API key is configured.
        Slot(provider: "refuseless", name: "Refuseless", reading: .balance, showsInWidget: false, isOnHold: false),
        // Claude Ultra (owner, 2026-12-09): On Hold and off the widget.
        Slot(provider: "claude", name: claudeName, reading: .weeklyQuota, showsInWidget: false, isOnHold: true),
        // Claude API moved to On Hold (owner, 2026-12-07).
        Slot(provider: "claude-api", name: "Claude API", reading: .balance, showsInWidget: false, isOnHold: true),
        // OpenCode Go (owner, 2026-12-18): moved to On Hold in Model Selection and Usage.
        Slot(provider: "opencode-go", name: "OpenCode", reading: .weeklyQuota, showsInWidget: false, isOnHold: true),
    ]

    /// The subscription meters' names (owner, 2026-11-29): no account name
    /// and no 「Gemini」 anywhere on the screen or the widget.
    static let claudeName = "Claude Ultra"
    static let chatGPTName = "ChatGPT Pro"
    static let aiUltraName = "AI Ultra"
    static let aiUltraOthersName = "AI Ultra (Others)"
    /// What a reading with no usable value says, on the cards and the
    /// widget: never a 0% (2026-11-28).
    static let notFetched = "未取得"

    static var widgetSlots: [Slot] { slots.filter(\.showsInWidget) }
    static var cardSlots: [Slot] { slots }
    static var activeCardSlots: [Slot] { slots.filter { !$0.isOnHold } }
    static var onHoldCardSlots: [Slot] { slots.filter(\.isOnHold) }

    /// Primary Google AI Ultra item ID (`ultra`). Additional Ultra seats use
    /// `provider.google-ai-pro-ultra<N>.quota` (`N >= 2`).
    static let primaryUltraItemID = "provider.\(googleGroup)-ultra.quota"
    private static let googleItemPrefix = "provider.\(googleGroup)-"
    private static let googleItemSuffix = ".quota"

    /// Extracts `<aid>` from `provider.google-ai-pro-<aid>.quota` without regex compilation.
    static func googleAccountID(for itemID: String) -> String? {
        guard itemID.hasPrefix(googleItemPrefix), itemID.hasSuffix(googleItemSuffix),
              itemID.count > googleItemPrefix.count + googleItemSuffix.count else { return nil }
        return String(itemID.dropFirst(googleItemPrefix.count).dropLast(googleItemSuffix.count))
    }

    /// Parses a Google account ID into its 1-based Ultra seat number:
    /// `"ultra"` -> `1`, `"ultra<N>"` (`N >= 2`, ASCII digits without leading zero) -> `N`.
    static func ultraSeatNumber(forAccountID accountID: String) -> Int? {
        if accountID == "ultra" { return 1 }
        guard accountID.hasPrefix("ultra") else { return nil }
        let suffix = accountID.dropFirst("ultra".count)
        guard !suffix.isEmpty, suffix.first != "0",
              suffix.allSatisfy({ $0.isASCII && $0.isNumber }),
              let number = Int(suffix), number >= 2 else { return nil }
        return number
    }

    static func ultraSeatNumber(forItemID itemID: String) -> Int? {
        guard let aid = googleAccountID(for: itemID) else { return nil }
        return ultraSeatNumber(forAccountID: aid)
    }

    /// Maps a widget row / card provider ID to its 1-based Ultra seat number:
    /// `"google-ai-pro"` -> `1`, `"google-ai-pro-ultra2"` -> `2`.
    static func ultraSeatNumber(forWidgetProvider provider: String) -> Int? {
        if provider == googleGroup { return 1 }
        let prefix = "\(googleGroup)-"
        guard provider.hasPrefix(prefix) else { return nil }
        return ultraSeatNumber(forAccountID: String(provider.dropFirst(prefix.count)))
    }

    /// Extracts an additional Ultra seat (`>= 2`) from a `WidgetUsageMeter.id`
    /// such as `"provider.google-ai-pro-ultra2.quota.weekly"`.
    static func additionalUltraSeat(forMeterID meterID: String) -> Int? {
        let prefix = "provider.\(googleGroup)-"
        guard meterID.hasPrefix(prefix) else { return nil }
        let rest = meterID.dropFirst(prefix.count)
        guard let dot = rest.firstIndex(of: ".") else { return nil }
        guard let seat = ultraSeatNumber(forAccountID: String(rest[..<dot])), seat >= 2 else { return nil }
        return seat
    }

    static func isUltraAccount(_ item: LAAUsageItem) -> Bool {
        item.kind == "quota" && ultraSeatNumber(forItemID: item.id) != nil
    }

    /// Card and widget provider ID for an Ultra seat: seat 1 keeps `"google-ai-pro"`
    /// for existing snapshot/accessibility IDs; seat `N >= 2` uses `"google-ai-pro-ultra<N>"`.
    static func ultraProviderID(seat: Int) -> String {
        seat == 1 ? googleGroup : "\(googleGroup)-ultra\(seat)"
    }

    static func ultraDisplayName(seat: Int) -> String {
        seat == 1 ? aiUltraName : "\(aiUltraName) \(seat)"
    }

    /// The extras group for an Ultra seat: seat 1 keeps `google-ai-ultra-others`;
    /// seat `N >= 2` is `google-ai-ultra<N>-others` (2026-12-09: AI Ultra 2 (Others)).
    static func benefitsGroup(seat: Int) -> String {
        seat == 1 ? benefitsGroup : "google-ai-ultra\(seat)-others"
    }

    /// `google-ai-ultra-others` -> `1`, `google-ai-ultra<N>-others` (`N >= 2`) -> `N`.
    static func benefitsSeat(forGroup group: String) -> Int? {
        let prefix = "google-ai-ultra", suffix = "-others"
        guard group.hasPrefix(prefix), group.hasSuffix(suffix),
              group.count >= prefix.count + suffix.count else { return nil }
        let middle = group.dropFirst(prefix.count).dropLast(suffix.count)
        if middle.isEmpty { return 1 }
        guard middle.first != "0", middle.allSatisfy({ $0.isASCII && $0.isNumber }),
              let seat = Int(middle), seat >= 2 else { return nil }
        return seat
    }

    static func benefitsDisplayName(seat: Int) -> String {
        seat == 1 ? aiUltraOthersName : "\(ultraDisplayName(seat: seat)) (Others)"
    }

    /// Code-owned display name keyed strictly by item ID. Never exposes upstream
    /// feed labels, email addresses, or `"Gemini"`.
    static func googleAccountName(forItemID itemID: String) -> String? {
        guard let aid = googleAccountID(for: itemID) else { return nil }
        if let seat = ultraSeatNumber(forAccountID: aid) {
            return ultraDisplayName(seat: seat)
        }
        switch aid {
        case "sub2": return "Pro1"
        case "sub3": return "Pro2"
        case "sub4": return "Pro3"
        default: return nil
        }
    }

    /// Deterministic sort key for Google accounts:
    /// `ultra` (0), then `ultra2`, `ultra3`, ... numerically, then `sub2`/`sub3`/`sub4`,
    /// then any other by item ID.
    static func googleAccountSortKey(forItemID itemID: String) -> (Int, Int, String) {
        guard let aid = googleAccountID(for: itemID) else { return (2, 0, itemID) }
        if let seat = ultraSeatNumber(forAccountID: aid) {
            return (0, seat == 1 ? 0 : seat, itemID)
        }
        switch aid {
        case "sub2": return (1, 2, itemID)
        case "sub3": return (1, 3, itemID)
        case "sub4": return (1, 4, itemID)
        default: return (2, 0, itemID)
        }
    }

        // MARK: The widget's five readings

    /// Which quota window a reading is.
    enum Period: String, CaseIterable {
        case fiveHour, weekly, fable
        /// The period's short name, the same in every language (5h, 7d, Mythos).
        var abbreviation: String {
            switch self { case .fiveHour: "5h"; case .weekly: "7d"; case .fable: "Mythos" }
        }
        var minutes: Double { self == .fiveHour ? 300 : 10_080 }
    }

    /// One fixed widget row. Its meter id is stable across builds
    /// (`provider.<provider>.quota.<session|weekly|fable>`), so a snapshot an
    /// earlier build saved still fills the AI Ultra and AI Ultra 2 rows.
    struct Row: Equatable, Identifiable {
        let provider: String
        let name: String
        let period: Period
        var id: String {
            let suffix: String
            switch period { case .fiveHour: suffix = "session"; case .weekly: suffix = "weekly"; case .fable: suffix = "fable" }
            return "provider.\(provider).quota.\(suffix)"
        }
        var label: String { name + " " + period.abbreviation }
        /// Only the weekly readings carry a reset time in the widget.
        var showsReset: Bool { period != .fiveHour }
    }

    static let googleGroup = "google-ai-pro"
    static let benefitsGroup = "google-ai-ultra-others"

    /// The Ultra accounts the widget always lists (owner, 2026-12-09): Ultra1
    /// and Ultra2, used in that order. A third account the feed reports
    /// (`ultra3`, ...) is added after them.
    static let widgetUltraSeats = [1, 2]

    /// ChatGPT Pro's weekly reading on the widget (owner, 2026-12-12).
    static let chatGPTRows: [Row] = [
        Row(provider: "codex", name: chatGPTName, period: .weekly),
    ]

    /// The widget's rows in the owner's order (2026-12-12): AI Ultra 5h / 7d,
    /// AI Ultra 2 5h / 7d, ChatGPT Pro 7d. Claude Ultra stays On Hold.
    static let widgetRows: [Row] = ultraRows(seats: widgetUltraSeats) + chatGPTRows

    /// Which rows give way when the column has no room for all: the five-hour
    /// readings, all at once so both accounts keep the same rows. The weekly
    /// rows never drop.
    static let dropOrder: [String] = widgetRows.filter { $0.period == .fiveHour }.map(\.id)

    /// The snapshot keeps the weekly readings first, so a reader that knows
    /// one row per provider (the previous widget binary during an update)
    /// meets AI Ultra's weekly value before anything else.
    static let snapshotOrder: [Row] = weeklyFirst(widgetRows)

    /// An account's two rows, five-hour then weekly, side by side.
    private static func ultraRows(seats: [Int]) -> [Row] {
        seats.flatMap { seat in
            [Period.fiveHour, .weekly].map { Row(provider: ultraProviderID(seat: seat), name: ultraDisplayName(seat: seat), period: $0) }
        }
    }

    private static func weeklyFirst(_ rows: [Row]) -> [Row] {
        rows.filter { $0.period == .weekly } + rows.filter { $0.period != .weekly }
    }

    /// The seats the widget draws: Ultra1 and Ultra2 always, then any later
    /// seat in numeric order.
    private static func widgetSeats(adding seats: [Int]) -> [Int] {
        widgetUltraSeats + seats.filter { !widgetUltraSeats.contains($0) }.sorted()
    }

    /// Snapshot-aware widget rows: `widgetRows`, plus 5h / 7d for each later
    /// seat (`ultra3`, ...) the snapshot holds, followed by ChatGPT Pro 7d.
    static func widgetRows(for snapshot: WidgetUsageSnapshot?) -> [Row] {
        ultraRows(seats: widgetSeats(adding: additionalUltraSeats(in: snapshot))) + chatGPTRows
    }

    /// Snapshot-aware drop order: every drawn five-hour row, together.
    static func dropOrder(for snapshot: WidgetUsageSnapshot?) -> [String] {
        dropSteps(for: snapshot).flatMap { $0 }
    }

    /// The rows that give way together, step by step. One step: the
    /// five-hour readings of every account, so the column never shows one
    /// account's 5h without the other's.
    static func dropSteps(for snapshot: WidgetUsageSnapshot?) -> [[String]] {
        let fiveHour = widgetRows(for: snapshot).filter { $0.period == .fiveHour }.map(\.id)
        return fiveHour.isEmpty ? [] : [fiveHour]
    }

    static func additionalUltraSeats(in items: [LAAUsageItem]) -> [Int] {
        Array(Set(items.compactMap { item -> Int? in
            guard item.kind == "quota", let seat = ultraSeatNumber(forItemID: item.id), seat >= 2 else { return nil }
            return seat
        })).sorted()
    }

    static func additionalUltraSeats(in snapshot: WidgetUsageSnapshot?) -> [Int] {
        guard let snapshot else { return [] }
        return Array(Set(snapshot.meters.compactMap { additionalUltraSeat(forMeterID: $0.id) })).sorted()
    }

    private static func snapshotRows(extraUltraSeats: [Int]) -> [Row] {
        weeklyFirst(ultraRows(seats: widgetSeats(adding: extraUltraSeats)) + chatGPTRows)
    }

    /// The snapshot's meters the widget draws, in widget order. Rows saved by
    /// an older build that no longer have a place (Claude Ultra since
    /// 2026-12-09, OpenCode, the balances, a retired provider) never render;
    /// a missing row is unknown.
    static func widgetMeters(_ snapshot: WidgetUsageSnapshot?) -> [WidgetUsageMeter] {
        guard let snapshot else { return [] }
        return widgetRows(for: snapshot).compactMap { row in snapshot.meters.first { $0.id == row.id } }
    }

    static func make(items: [LAAUsageItem], receivedAt: Date = Date(), previous: WidgetUsageSnapshot? = nil) -> WidgetUsageSnapshot {
        let feed = items.filter { $0.source == "codexbar-usage-proxy" }
        let feedExtraSeats = additionalUltraSeats(in: feed)
        let extraSeats: [Int]
        if !feedExtraSeats.isEmpty {
            extraSeats = feedExtraSeats
        } else if feed.isEmpty {
            extraSeats = additionalUltraSeats(in: previous)
        } else {
            extraSeats = []
        }
        let meters = snapshotRows(extraUltraSeats: extraSeats).compactMap { row -> WidgetUsageMeter? in
            let reading = meter(for: row, feed: feed, receivedAt: receivedAt)
            let prior = previous?.meters.first { $0.id == row.id && $0.hasRecordedValue(at: receivedAt) }
            switch reading {
            case .value(let current):
                if let prior, let oldDate = prior.observedAt, let newDate = current.observedAt, newDate < oldDate {
                    return prior
                }
                return current
            case .unknown:
                // The provider answered but this reading is not usable now
                // (Fable expired, no account in use): unknown, never a
                // number carried over from an earlier answer.
                return .missing(id: row.id, label: row.label)
            case .unanswered(let reported):
                return prior?.lastKnown(label: row.label) ?? (reported ? .missing(id: row.id, label: row.label) : nil)
            }
        }
        // The feed can be cached even when the app has just contacted Bridge.
        // Only show a confirmation time if all displayed readings have one.
        let observations = meters.filter(\.available).compactMap(\.observedAt)
        let checkedAt = observations.isEmpty ? nil : observations.min()
        return WidgetUsageSnapshot(meters: meters, checkedAt: checkedAt)
    }

    private enum Reading {
        case value(WidgetUsageMeter)
        /// The provider's item is fresh but holds no usable reading here.
        case unknown
        /// The provider gave no fresh item; `reported` when it sent one at all.
        case unanswered(reported: Bool)
    }

    private static func meter(for row: Row, feed: [LAAUsageItem], receivedAt: Date) -> Reading {
        let item: LAAUsageItem
        if let seat = ultraSeatNumber(forWidgetProvider: row.provider) {
            // Each Ultra seat reads its own quota item keyed by account ID.
            guard let ultra = ultraAccount(feed, seat: seat) else { return .unanswered(reported: false) }
            item = ultra
        } else {
            guard let found = feed.first(where: { $0.id.hasPrefix("provider.\(row.provider).") && $0.kind == "quota" }) else {
                return .unanswered(reported: false)
            }
            item = found
        }
        guard item.availability == "available", LAAUsageItem.date(item.observedAt).map({
            !(receivedAt.addingTimeInterval(120) < $0)
        }) == true else { return .unanswered(reported: true) }
        let remaining: Double?
        let reset: String?
        switch row.period {
        case .fable:
            guard let fable = item.fableWeekly(at: receivedAt) else { return .unknown }
            remaining = fable.remainingPercent; reset = fable.resetsAt
        case .fiveHour, .weekly:
            // An item with no windows at all answered nothing.
            guard !item.ordinaryWindows.isEmpty else { return .unanswered(reported: true) }
            guard let window = item.ordinaryWindow(minutes: row.period.minutes) else { return .unknown }
            remaining = window.remainingPercent; reset = window.resetsAt
        }
        guard let remaining, remaining.isFinite, (0...100).contains(remaining) else { return .unknown }
        return .value(meter(id: row.id, label: row.label, amount: remaining, item: item,
                            resetsAt: LAAUsageItem.date(reset), receivedAt: receivedAt))
    }

    /// The primary AI Ultra account's own quota item (`ultra`, never a pool account).
    static func ultraAccount(_ items: [LAAUsageItem]) -> LAAUsageItem? {
        ultraAccount(items, seat: 1)
    }

    /// The quota item for a specific 1-based Ultra seat (`1` -> `ultra`, `2` -> `ultra2`, ...).
    static func ultraAccount(_ items: [LAAUsageItem], seat: Int) -> LAAUsageItem? {
        let targetID = seat == 1 ? primaryUltraItemID : "provider.\(googleGroup)-ultra\(seat).quota"
        return items.first { $0.id == targetID && $0.kind == "quota" }
    }

    /// All Google AI Ultra quota items sorted deterministically by seat number.
    static func ultraAccounts(_ items: [LAAUsageItem]) -> [LAAUsageItem] {
        items.filter(isUltraAccount)
            .sorted { googleAccountSortKey(forItemID: $0.id) < googleAccountSortKey(forItemID: $1.id) }
    }

    /// A group's account in use: the one row the feed marks active.
    /// None or several marked is ambiguous, so unknown; accounts are never
    /// averaged and the account's address never leaves the feed.
    static func activeAccount(_ accounts: [LAAUsageItem]) -> LAAUsageItem? {
        let active = accounts.filter { $0.active == true }
        return active.count == 1 ? active[0] : nil
    }

    private static func meter(id: String, label: String, amount: Double, item: LAAUsageItem,
                              resetsAt: Date?, receivedAt: Date) -> WidgetUsageMeter {
        let freshUntil = item.detail?.freshUntil
        let observed = LAAUsageItem.date(item.observedAt)
        // A provider can mark its source verified; the snapshot's `verified`
        // flag is reserved for USD balances, not its quota windows.
        let upstreamDeadline = LAAUsageItem.date(freshUntil)
        let limit = observed.map { min($0, item.freshnessAnchor ?? receivedAt, receivedAt).addingTimeInterval(10 * 60) }
        let deadline: Date?
        if freshUntil == nil {
            deadline = limit
        } else {
            deadline = upstreamDeadline.flatMap { upstream in limit.map { min($0, upstream) } }
        }
        return WidgetUsageMeter(id: id, label: label, unit: .percent, amount: amount,
                                observedAt: observed, freshUntil: deadline, resetsAt: resetsAt,
                                stale: item.stale || item.retainedReason != nil || (freshUntil != nil && deadline == nil),
                                retained: false, verified: false,
                                legacyFreshness: freshUntil == nil)
    }
}

// MARK: The Usage bar (app cards and widget)

typealias LAAUsageBarLevel = LAAMeterLevel

extension LAAMeterLevel {
    init(remainingPercent: Double?) {
        self.init(remaining: remainingPercent.map { $0 / 100 })
    }
}

/// Semantic color mode for segmented rectangular micro-block meters.
enum LAASegmentedMeterMode: Sendable {
    /// Higher fraction = healthier remaining quota/capacity (>=50% positive, >=25% accent, >=10% caution, <10% critical).
    case remaining
    /// Lower fraction = healthier used ratio (storage/memory: evaluates free = 1 - fraction).
    case used
    /// Higher fraction = closer to completion (>=70% positive, >=30% accent, >0% caution).
    case progress
}

/// Shared segmented rectangular micro-blocks meter (owner, 2026-12-07):
/// horizontally connected sharp rectangular blocks with consistent semantic color tiers.
/// Height stays <= 6pt per LAA design standard (`thick-meter` compliant, sharp square ends).
struct LAAUsageMeterTrack: View {
    let fraction: Double?
    var level: LAAMeterLevel? = nil
    var mode: LAASegmentedMeterMode = .remaining
    var animates = true
    var arrived: Bool? = nil
    var blockHeight: CGFloat = LAAUsageMeterTrack.height
    var renderingMode: WidgetRenderingMode? = nil
    @Environment(\.laaPalette) private var palette
    @Environment(\.widgetRenderingMode) private var environmentRenderingMode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var internalArrived = false

    static let height: CGFloat = 6
    static let blockGap: CGFloat = 2
    static let blockTargetWidth: CGFloat = 8
    static let minSegments = 10
    static let maxSegments = 28
    static let caution = LAAColor.caution

    static func segmentCount(for width: CGFloat) -> Int {
        guard width.isFinite, width > 0 else { return minSegments }
        let raw = Int(((width + blockGap) / (blockTargetWidth + blockGap)).rounded(.down))
        return min(maxSegments, max(minSegments, raw))
    }

    static func filledSegments(fraction: Double?, total: Int) -> Int {
        guard let fraction, fraction.isFinite, total > 0 else { return 0 }
        let clamped = min(max(0, fraction), 1)
        if clamped <= 0 { return 0 }
        return min(total, max(1, Int((clamped * Double(total)).rounded())))
    }

    static func tierColor(fraction: Double?, level: LAAMeterLevel?, mode: LAASegmentedMeterMode, palette: LAAPalette) -> Color {
        guard let fraction, fraction.isFinite else { return palette.rule }
        let clamped = min(max(0, fraction), 1)
        if let level {
            switch level {
            case .critical: return palette.critical
            case .caution: return palette.caution
            case .unknown: return palette.rule
            case .normal:
                switch mode {
                case .remaining: return clamped >= 0.50 ? palette.positive : palette.accent
                case .used: return (1 - clamped) >= 0.50 ? palette.positive : palette.accent
                case .progress: return clamped >= 0.70 ? palette.positive : palette.accent
                }
            }
        }
        switch mode {
        case .remaining:
            if clamped < 0.10 { return palette.critical }
            if clamped < 0.25 { return palette.caution }
            if clamped < 0.50 { return palette.accent }
            return palette.positive
        case .used:
            let free = 1 - clamped
            if free < 0.10 { return palette.critical }
            if free < 0.25 { return palette.caution }
            if free < 0.50 { return palette.accent }
            return palette.positive
        case .progress:
            if clamped <= 0 { return palette.rule }
            if clamped < 0.30 { return palette.caution }
            if clamped < 0.70 { return palette.accent }
            return palette.positive
        }
    }

    var body: some View {
        let finite = fraction.flatMap { $0.isFinite ? min(max(0, $0), 1) : nil }
        let widgetMode = renderingMode ?? environmentRenderingMode
        let isShown = arrived ?? (animates && !reduceMotion ? internalArrived : true)
        let displayedFraction = isShown ? finite : (finite == nil ? nil : 0)
        let paint = Paint(mode: widgetMode, fraction: finite, level: level, meterMode: mode, palette: palette)
        let clampedHeight = min(Self.height, max(4, blockHeight))

        GeometryReader { proxy in
            let total = Self.segmentCount(for: proxy.size.width)
            let filled = Self.filledSegments(fraction: displayedFraction, total: total)
            HStack(spacing: Self.blockGap) {
                ForEach(0..<total, id: \.self) { index in
                    let active = index < filled
                    Rectangle()
                        .fill(active ? paint.fill : paint.track)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .widgetAccentable(active)
                }
            }
        }
        .frame(height: clampedHeight)
        .onAppear {
            guard arrived == nil else { return }
            if animates && !reduceMotion {
                withAnimation(.spring(response: LAAMotionToken.soft.response,
                                      dampingFraction: LAAMotionToken.soft.damping)) {
                    internalArrived = true
                }
            } else {
                internalArrived = true
            }
        }
        .accessibilityHidden(true)
    }
}

extension LAAUsageMeterTrack {
    /// Track and fill for a rendering mode. Outside full colour (tinted/clear Home
    /// Screens, StandBy, Lock Screen) the unfilled blocks use faint white and filled
    /// blocks use solid white in the accent group.
    struct Paint {
        let track: Color
        let fill: Color

        static let tintedTrackOpacity = 0.28

        init(mode: WidgetRenderingMode, level: LAAMeterLevel, palette: LAAPalette? = nil) {
            self.init(mode: mode, fraction: nil, level: level, meterMode: .remaining, palette: palette)
        }

        init(mode: WidgetRenderingMode, fraction: Double?, level: LAAMeterLevel?,
             meterMode: LAASegmentedMeterMode = .remaining, palette: LAAPalette? = nil) {
            if mode == .fullColor {
                if let palette {
                    track = palette.rule
                    if let fraction {
                        fill = LAAUsageMeterTrack.tierColor(fraction: fraction, level: level, mode: meterMode, palette: palette)
                    } else if let level {
                        fill = palette.meter(level)
                    } else {
                        fill = palette.rule
                    }
                } else {
                    track = LAAColor.separator
                    let resolvedLevel = level ?? LAAMeterLevel(remaining: fraction)
                    switch resolvedLevel {
                    case .normal: fill = (fraction ?? 0) >= 0.50 ? LAAColor.positive : LAAColor.link
                    case .caution: fill = LAAUsageMeterTrack.caution
                    case .critical: fill = LAAColor.critical
                    case .unknown: fill = track
                    }
                }
            } else {
                // laa-design:allow hard-colour WidgetKit keeps only opacity (accented) or brightness (vibrant); white is the signal, not a colour
                track = Color.white.opacity(Self.tintedTrackOpacity)
                // laa-design:allow hard-colour same as the track above
                fill = Color.white
            }
        }
    }
}

/// Reset times on the cards and the widget: `11/25 18:00`, the time alone
/// when it is today, and a shorter form when room is short.
enum LAAUsageResetText {
    static func full(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        format(date, calendar.isDate(date, inSameDayAs: now) ? "H:mm" : "M/d H:mm", calendar: calendar)
    }

    /// Within a day the time, otherwise the date.
    static func short(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        format(date, date.timeIntervalSince(now) < 86_400 ? "H:mm" : "M/d", calendar: calendar)
    }

    private static func format(_ date: Date, _ pattern: String, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}
#endif
