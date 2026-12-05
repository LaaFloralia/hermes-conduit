#if LAA_BUILD
import Foundation
import SwiftUI
import LAAKit
import WidgetKit

enum LAAWidgetUsageBuilder {
    /// One ordered list for the app's Usage screen: every service is a card
    /// in this order (owner, 2026-11-29: no folded 「Others」 any more), then
    /// Storage. Only Claude Ultra and AI Ultra reach the widget. Codex and
    /// GPT API left on 2026-11-28 (D-42); DeepSeek API, Venice and Liquid AI
    /// left the screen on 2026-11-29.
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
        Slot(provider: "claude", name: claudeName, reading: .weeklyQuota, showsInWidget: true),
        // AI Ultra (owner, 2026-11-29): the Ultra account on top, then the
        // pool's Pro1・Pro2・Pro3 when opened, with the Antigravity mark.
        Slot(provider: googleGroup, name: aiUltraName, reading: .accountGroup, showsInWidget: true),
        // The subscription's extras with a meter: the API development
        // credit, prepaid balance and month spend, Flow, Flow Music, Colab
        // and storage (hq/harness/benefits.json through the feed).
        Slot(provider: benefitsGroup, name: aiUltraOthersName, reading: .benefits, showsInWidget: false),
        // ChatGPT subscription via Pi OAuth (On Hold / pending cancellation, 2026-12-05).
        Slot(provider: "codex", name: chatGPTName, reading: .weeklyQuota, showsInWidget: false, isOnHold: true),
        // Muse1・Muse2・Muse3 (2026-11-26): app only.
        Slot(provider: "muse", name: "Muse", reading: .accountGroup, showsInWidget: false),
        // OpenCode Go (On Hold / pending cancellation, 2026-12-05).
        Slot(provider: "opencode-go", name: "OpenCode", reading: .weeklyQuota, showsInWidget: false, isOnHold: true),
        // Magnific removed completely from Usage on 2026-12-05 (fup_24642ce99de6).
        Slot(provider: "claude-api", name: "Claude API", reading: .balance, showsInWidget: false),
        // Refuseless /v1/credits balance (On Hold / pending cancellation, 2026-12-05).
        Slot(provider: "refuseless", name: "Refuseless", reading: .balance, showsInWidget: false, isOnHold: true),
    ]

    /// The subscription meters' names (owner, 2026-11-29): no account name
    /// and no 「Gemini」 anywhere on the screen or the widget.
    static let claudeName = "Claude Ultra"
    static let chatGPTName = "ChatGPT (Pi)"
    static let aiUltraName = "AI Ultra"
    static let aiUltraOthersName = "AI Ultra (Others)"
    /// What a reading with no usable value says, on the cards and the
    /// widget: never a 0% (2026-11-28).
    static let notFetched = "未取得"

    static var widgetSlots: [Slot] { slots.filter(\.showsInWidget) }
    static var cardSlots: [Slot] { slots }
    static var activeCardSlots: [Slot] { slots.filter { !$0.isOnHold } }
    static var onHoldCardSlots: [Slot] { slots.filter(\.isOnHold) }

    /// The Google group's accounts in display order with their names: the
    /// Ultra account, then the pool accounts sub2・sub3・sub4 as Pro1・Pro2・Pro3.
    static let googleAccounts: [(id: String, name: String)] = [
        ("provider.google-ai-pro-ultra.quota", aiUltraName),
        ("provider.google-ai-pro-sub2.quota", "Pro1"),
        ("provider.google-ai-pro-sub3.quota", "Pro2"),
        ("provider.google-ai-pro-sub4.quota", "Pro3"),
    ]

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

    /// One fixed widget row. Its meter id is stable across builds: the two
    /// weekly ids are the ones the seven-row widget wrote, so a snapshot saved
    /// before this build still fills Claude 7d.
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

    /// The widget's rows in the owner's order (2026-11-25): Claude Ultra 5h /
    /// 7d / Mythos, AI Ultra 5h / 7d, each provider named on its first row.
    static let widgetRows: [Row] = [
        Row(provider: "claude", name: claudeName, period: .fiveHour),
        Row(provider: "claude", name: claudeName, period: .weekly),
        Row(provider: "claude", name: claudeName, period: .fable),
        Row(provider: googleGroup, name: aiUltraName, period: .fiveHour),
        Row(provider: googleGroup, name: aiUltraName, period: .weekly),
    ]

    /// Which rows give way when the column has no room for all: the
    /// five-hour readings, then Mythos. The two weekly rows never do, so
    /// Claude Ultra and AI Ultra are both on every widget (owner, 2026-11-29).
    static let dropOrder: [String] = [widgetRows[3].id, widgetRows[0].id, widgetRows[2].id]

    /// The snapshot keeps the weekly readings first, so a reader that knows
    /// one row per provider (the previous widget binary during an update)
    /// meets Claude's weekly value before anything else.
    static let snapshotOrder: [Row] = widgetRows.filter { $0.period == .weekly }
        + widgetRows.filter { $0.period != .weekly }

    /// The snapshot's meters the widget draws, in widget order. Rows saved by
    /// an older build that no longer have a place (OpenCode, the balances, a
    /// retired provider) never render; a missing row is unknown.
    static func widgetMeters(_ snapshot: WidgetUsageSnapshot?) -> [WidgetUsageMeter] {
        guard let snapshot else { return [] }
        return widgetRows.compactMap { row in snapshot.meters.first { $0.id == row.id } }
    }

    static func make(items: [LAAUsageItem], receivedAt: Date = Date(), previous: WidgetUsageSnapshot? = nil) -> WidgetUsageSnapshot {
        let feed = items.filter { $0.source == "codexbar-usage-proxy" }
        let meters = snapshotOrder.compactMap { row -> WidgetUsageMeter? in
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
        if row.provider == googleGroup {
            // The Ultra account, as the card's top rows: the widget and the
            // screen read the same item.
            guard let ultra = ultraAccount(feed) else { return .unanswered(reported: false) }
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

    /// The AI Ultra account's own quota item (never a pool account).
    static func ultraAccount(_ items: [LAAUsageItem]) -> LAAUsageItem? {
        items.first { $0.id == googleAccounts[0].id && $0.kind == "quota" }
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

/// Use the kit bar for ordinary remaining fractions. Its static counterpart
/// uses the same tokens for WidgetKit, and for capacity where the bar fills
/// toward used space but colour describes remaining space.
struct LAAUsageMeterTrack: View {
    let fraction: Double?
    var level: LAAMeterLevel? = nil
    var animates = true
    var renderingMode: WidgetRenderingMode? = nil
    @Environment(\.laaPalette) private var palette
    @Environment(\.widgetRenderingMode) private var environmentRenderingMode

    static let height = LAAComponentToken.Meter.barHeight
    static let caution = LAAColor.caution

    var body: some View {
        let finite = fraction.flatMap { $0.isFinite ? min(max(0, $0), 1) : nil }
        let mode = renderingMode ?? environmentRenderingMode
        Group {
            if animates && level == nil && mode == .fullColor {
                LAAKit.LAAUsageBar(remaining: finite)
            } else {
                let paint = Paint(mode: mode, level: level ?? LAAMeterLevel(remaining: finite), palette: palette)
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(paint.track)
                        if let finite, finite > 0 {
                            Rectangle().fill(paint.fill)
                                // Keep a 2pt sliver for a known positive reading.
                                .frame(width: max(proxy.size.width * finite, min(2, proxy.size.width)))
                                .widgetAccentable()
                        }
                    }
                }
                .frame(height: Self.height)
            }
        }
        .accessibilityHidden(true)
    }
}

extension LAAUsageMeterTrack {
    /// Track and fill for a rendering mode. On tinted and clear Home Screens
    /// (`accented`) WidgetKit keeps only each view's opacity, and in
    /// `vibrant` (StandBy, the lock screen, a Mac desktop in the background)
    /// only its brightness; an opaque track in its own colour then read the
    /// same as the fill, so every bar looked full. Outside full colour the
    /// track is a faint white and the fill solid white in the accent group.
    struct Paint {
        let track: Color
        let fill: Color

        static let tintedTrackOpacity = 0.28

        init(mode: WidgetRenderingMode, level: LAAMeterLevel, palette: LAAPalette? = nil) {
            if mode == .fullColor {
                if let palette {
                    track = palette.rule
                    fill = palette.meter(level)
                } else {
                    // Default adaptive colors when no resolved Kit palette is supplied.
                    track = LAAColor.separator
                    switch level {
                    case .normal: fill = LAAColor.link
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
