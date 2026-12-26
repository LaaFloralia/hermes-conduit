#if LAA_BUILD
import Foundation

struct LAAUsagePage: Codable {
    let items: [LAAUsageItem]
    let nextCursor: String?
}

struct LAAUsageItem: Codable, Identifiable {
    struct Window: Codable {
        let label: String
        let remainingPercent: Double?
        let resetsAt: String?
        let windowMinutes: Double?
        /// Optional on the wire: a newer Bridge may name a window and mark a
        /// model-scoped one. Older payloads carry neither.
        var id: String? = nil
        var scoped: Bool? = nil

        /// A general quota window: never a model-scoped one such as Fable,
        /// whichever array or duration it arrives with.
        var isOrdinary: Bool { scoped != true && id != LAAUsageItem.fableWindowID }
    }
    /// A model-scoped weekly window carried beside the ordinary ones
    /// (`detail.fableWeekly`). It never enters `windows`, so it cannot drive a
    /// headline, a gauge, an alert or task admission.
    struct ScopedWindow: Codable, Equatable {
        let id: String?
        let label: String?
        let windowMinutes: Double?
        let remainingPercent: Double?
        let resetsAt: String?
    }
    /// Decodes a value the feed may send malformed without failing the item
    /// around it: a bad optional field reads as absent.
    struct Lenient<Value: Codable>: Codable {
        let value: Value?
        init(_ value: Value?) { self.value = value }
        init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
        func encode(to encoder: Encoder) throws {
            if let value { try value.encode(to: encoder) } else {
                var container = encoder.singleValueContainer()
                try container.encodeNil()
            }
        }
    }
    struct Component: Codable {
        let kind: String
        let amount: Double
        let grantedAmount: Double?
        let expiresOnUtc: String?
    }
    struct Credits: Codable {
        let remaining: Double?
        let updatedAt: String?
    }
    struct RecordedUsage: Codable {
        let inputTokens: Double?
        let outputTokens: Double?
    }
    /// Per-account operational status for Pi Google AI Ultra (`provider.pi-google.status`
    /// or nested inside `provider.google-ai-pro-ultra[<N>].quota` `detail.piGoogle`).
    struct PiGoogleAccount: Codable, Equatable, Identifiable {
        let id: String
        let label: String?
        let state: String?
        let signedIn: Bool?
        let ready: Bool?
        let activeSessions: Int?
        let perAccountCap: Int?
        let cooldownUntil: String?
        let cooldownKind: String?
        let cooldownReason: String?
        var poolState: String? = nil
        var fallbackProvider: String? = nil
        var fallbackActive: Bool? = nil
        var fallbackAvailable: Bool? = nil
        var meterAvailable: Bool? = nil
        var updatedAt: String? = nil
    }
    struct Detail: Codable {
        let windows: [Window]?
        let sourceKind: String?
        let freshUntil: String?
        let credits: Credits?
        let components: [Component]?
        let currency: String?
        let creditUnit: String?
        let grantedAmount: Double?
        let monthlyGrantedAmount: Double?
        let dailyRemaining: Double?
        let dailyGrantedAmount: Double?
        let fallbackAiCredits: Double?
        let usd: Double?
        let monthlyRemainingPercent: Double?
        let recordedCostUsd: Double?
        let recordedRequestCount: Double?
        let lastRecordedAt: String?
        let models: [RecordedUsage]?
        let expiresOnUtc: String?
        let renewsAt: String?
        let sourceLag: String?
        let periodTimezone: String?
        let totalBytes: Double?
        let availableBytes: Double?
        let status: String?
        let warningFreeBytes: Double?
        let criticalFreeBytes: Double?
        /// Claude's Fable-only weekly quota. Absent from older Bridges and
        /// snapshots; a malformed value reads as absent.
        let fableWeekly: Lenient<ScopedWindow>?
        /// Antigravity 3p (Claude & GPT shared) 5h and 7d windows on Google AI rows.
        let thirdPartyWindows: Lenient<[ScopedWindow]>?
        /// Whether this Google AI Ultra seat is currently selected for Antigravity 3p routing.
        let active3p: Bool?
        /// Why an unread AI Ultra (Others) meter is empty, from Bridge's code-owned
        /// allowlist (`flow_terms_pending`, `music_single_session`, ...). Absent from older Bridges.
        var reasonCode: String? = nil
        /// Pi Google AI Ultra operational pool fields (`provider.pi-google.status`, 2026-12-13).
        var activeAccount: String? = nil
        var gpu: String? = nil
        var haruModel: String? = nil
        var monthCU: Double? = nil
        var monthlyCapCU: Double? = nil
        var fallbackProvider: String? = nil
        var fallbackActive: Bool? = nil
        var fallbackAvailable: Bool? = nil
        var activeSessions: Int? = nil
        var maxConcurrent: Int? = nil
        var concurrencyCap: Int? = nil
        var perAccountCap: Int? = nil
        var availableSlots: Int? = nil
        var resetsAt: String? = nil
        var meterAvailable: Bool? = nil
        var accounts: Lenient<[PiGoogleAccount]>? = nil
        /// Per-seat Pi Google status nested directly on `provider.google-ai-pro-ultra[<N>].quota` (2026-12-14).
        var piGoogle: Lenient<PiGoogleAccount>? = nil
        /// Build lanes (`provider.xcode-cloud.quota`, `provider.grok-build-vm.quota`,
        /// 2026-12-26): when the source calibrated or read the quota (ISO), whether
        /// the share is an estimate, and Grok Build Mac VM's actual additional usage
        /// in USD. Absent from older Bridges; a malformed value reads as absent.
        var buildObservedAt: Lenient<String>? = nil
        var buildEstimated: Lenient<Bool>? = nil
        var additionalUsageUsd: Lenient<Double>? = nil
        var additionalObservedAt: Lenient<String>? = nil
    }
    static let fableWindowID = "claude-weekly-scoped-fable"
    static let thirdPartyFiveHourID = "3p-5h"
    static let thirdPartyWeeklyID = "3p-weekly"

    let id: String
    let kind: String
    let label: String
    let value: Double?
    let unit: String
    let source: String
    let observedAt: String?
    let availability: String
    let stale: Bool
    let estimated: Bool
    let expired: Bool
    let nullReason: String?
    let detail: Detail?
    /// A code-owned group the row belongs to (`google-ai-pro`: one row per
    /// subscription account) and its name; nil for a standalone service.
    let group: String?
    let groupName: String?
    /// Whether this account is the one the group uses now; nil when unknown.
    var active: Bool?
    // Set locally on receipt; it is never decoded from the remote response.
    var freshnessAnchor: Date? = nil
    var retainedReason: String? = nil

    private enum CodingKeys: String, CodingKey {
        case id, kind, label, value, unit, source, observedAt, availability, stale, estimated, expired, nullReason, detail
        case group, groupName, active
    }

    var availableValue: Double? { availability == "available" ? value : nil }

    /// The general quota windows, in feed order. Model-scoped windows are
    /// never among them.
    var ordinaryWindows: [Window] { (detail?.windows ?? []).filter(\.isOrdinary) }

    /// The ordinary window of `minutes` (300: 5 hours, 10 080: 7 days), else
    /// the one the feed names that way when it reports no duration.
    func ordinaryWindow(minutes: Double) -> Window? {
        let windows = ordinaryWindows
        if let exact = windows.first(where: { $0.windowMinutes == minutes }) { return exact }
        return windows.first { window in
            guard window.windowMinutes == nil else { return false }
            return minutes == 10_080 ? LAAUsageLabel.isWeekly(window.label) : LAAUsageLabel.isFiveHour(window.label)
        }
    }

    /// The general weekly window: the 7-day quota when the feed names its
    /// duration, otherwise the window the feed itself calls Weekly. Fable
    /// never answers here, even with the same 10 080 minutes.
    var weeklyWindow: Window? { ordinaryWindow(minutes: 10_080) }

    /// Claude's Fable weekly reading when the feed sent a usable one: the
    /// right id, a finite share in 0...100 and a reset still ahead (a reset
    /// already passed, or none parseable when one is given, is unknown). A
    /// measured 0% stays 0%. Nil means unknown, never zero.
    func fableWeekly(at now: Date = Date()) -> ScopedWindow? {
        guard id.hasPrefix("provider.claude."), let fable = detail?.fableWeekly?.value,
              fable.id == Self.fableWindowID,
              let remaining = fable.remainingPercent, remaining.isFinite, (0...100).contains(remaining) else { return nil }
        if let reset = fable.resetsAt {
            guard let date = Self.date(reset), now < date else { return nil }
        }
        return fable
    }

    /// Antigravity 3p (Claude & GPT shared) 5h and 7d windows on Google AI Pro/Ultra rows.
    func thirdPartyWindows(at now: Date = Date()) -> [ScopedWindow] {
        guard group == "google-ai-pro", let rows = detail?.thirdPartyWindows?.value else { return [] }
        var byID: [String: ScopedWindow] = [:]
        for row in rows {
            guard row.id == Self.thirdPartyFiveHourID || row.id == Self.thirdPartyWeeklyID,
                  let id = row.id, byID[id] == nil,
                  let remaining = row.remainingPercent, remaining.isFinite, (0...100).contains(remaining) else { continue }
            if let reset = row.resetsAt {
                guard let date = Self.date(reset), now < date else { continue }
            }
            byID[id] = row
        }
        return [Self.thirdPartyFiveHourID, Self.thirdPartyWeeklyID].compactMap { byID[$0] }
    }

    static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    func isExpired(now: Date = Date()) -> Bool {
        if expired { return true }
        guard let expires = detail?.expiresOnUtc, expires.count == 10,
              let endOfDay = Self.date(expires + "T23:59:59Z") else { return false }
        return endOfDay < now
    }
}

enum LAAUsageFreshness {
    static func isStale(_ item: LAAUsageItem, at now: Date = Date()) -> Bool {
        if item.stale || item.retainedReason != nil { return true }
        guard let observed = LAAUsageItem.date(item.observedAt),
              !(min(item.freshnessAnchor ?? now, now).addingTimeInterval(120) < observed) else { return true }
        let routine = item.id.hasPrefix("capacity.macbook.") || (item.kind == "balance" && item.id.hasSuffix(".balance"))
        let limit = min(observed, item.freshnessAnchor ?? now, now).addingTimeInterval(routine ? 24 * 3600 : 10 * 60)
        if item.detail?.sourceKind == "verified" { return true }
        if let raw = item.detail?.freshUntil {
            guard let deadline = LAAUsageItem.date(raw) else { return true }
            return !(now < min(deadline, limit))
        }
        // Older Bridges do not supply freshUntil, but do send observedAt and stale.
        return !(now < limit)
    }

    static func windowExpired(_ window: LAAUsageItem.Window, at now: Date = Date()) -> Bool {
        LAAUsageItem.date(window.resetsAt).map { !(now < $0) } ?? false
    }

    static func outdated(_ text: String?, at now: Date = Date()) -> Bool {
        guard let date = LAAUsageItem.date(text) else { return true }
        return date > now.addingTimeInterval(120) || now.timeIntervalSince(date) >= 10 * 60
    }

    static func extraNeedsAttention(_ item: LAAUsageItem, at now: Date = Date()) -> Bool {
        if let credits = item.detail?.credits, outdated(credits.updatedAt, at: now) { return true }
        return false
    }

    static func reachedUTCDate(_ text: String?, at now: Date = Date()) -> Bool {
        guard let text, text.count == 10, let start = LAAUsageItem.date(text + "T00:00:00Z") else { return false }
        return !(now < start)
    }

    static func needsRenewal(_ item: LAAUsageItem, at now: Date = Date()) -> Bool {
        if extraNeedsAttention(item, at: now) { return true }
        if LAAUsageItem.date(item.detail?.renewsAt).map({ !(now < $0) }) == true { return true }
        if reachedUTCDate(item.detail?.expiresOnUtc, at: now) { return true }
        return (item.detail?.components ?? []).contains { $0.amount > 0 && reachedUTCDate($0.expiresOnUtc, at: now) }
    }

    /// Historical observations keep their number and receive an age label.
    static func isPast(_ item: LAAUsageItem, at now: Date = Date()) -> Bool {
        if isStale(item, at: now) { return true }
        if item.kind == "cost" {
            let lag: String
            if item.id.hasPrefix("provider.claude-api.") { lag = "typical-5m" }
            else if item.id.hasPrefix("provider.openai-api.") { lag = "undisclosed" }
            else { return true }
            if item.detail?.sourceLag != lag || item.detail?.periodTimezone != "UTC" { return true }
        }
        // A quota item's expired bit describes only its lowest remaining window.
        return item.kind != "quota" && (item.isExpired(now: now) || needsRenewal(item, at: now))
    }
}

/// What a meter's length means, for the app list and the widget alike. Quota
/// windows and granted credits count down, so a short bar is the warning;
/// storage counts up, so a long one is. Before 2026-11-11 every bar turned to
/// the attention colour at 90%, which painted a nearly full Magnific grant as
/// a problem and an empty Codex week as fine.
enum LAAUsageMeterRule {
    static let lowRemaining = 0.2
    static let highUse = 0.9

    static func needsAttention(_ fraction: Double, countsDown: Bool) -> Bool {
        guard fraction.isFinite else { return false }
        return countsDown ? fraction < lowRemaining : !(fraction < highUse)
    }

    /// The share of a grant still left, when the feed names the grant.
    static func grantFraction(remaining: Double?, granted: Double?) -> Double? {
        guard let remaining, let granted, remaining.isFinite, granted.isFinite, granted > 0 else { return nil }
        return min(max(remaining / granted, 0), 1)
    }

    /// The share of a money balance still left, counted from its level after
    /// the last top-up (`granted`). An empty or unpaid balance has nothing
    /// left whatever it was topped up to, so it is an empty meter, not a
    /// missing one (owner, 2026-11-12: the API rows draw a meter like the rest).
    static func balanceFraction(remaining: Double?, granted: Double?) -> Double? {
        guard let remaining, remaining.isFinite else { return nil }
        if !(remaining > 0) { return 0 }
        return grantFraction(remaining: remaining, granted: granted)
    }
}

/// One naming rule for the quota windows, shared by the app list and the widget.
enum LAAUsageLabel {
    static func isWeekly(_ label: String) -> Bool {
        ["weekly", "週間", "週次", "週刊", "ウィークリー", "7d"].contains(label.lowercased()) || label.hasPrefix("週次")
    }

    static func isFiveHour(_ label: String) -> Bool {
        ["session", "5時間", "5h", "5-hour", "5 hours"].contains(label.lowercased())
    }

    /// A duration the feed reports wins over the proxy's display name.
    static func window(_ window: LAAUsageItem.Window) -> String {
        if let minutes = window.windowMinutes {
            if minutes == 10_080 { return "Weekly" }
            if minutes == 43_200 { return "Monthly" }
        }
        if isFiveHour(window.label) { return "5h" }
        if isWeekly(window.label) { return "Weekly" }
        if ["monthly", "月間", "マンスリー"].contains(window.label.lowercased()) {
            return "Monthly"
        }
        return window.label
    }

    /// The short period name on the cards and the widget: 5h, 7d, Fable.
    static func period(_ window: LAAUsageItem.Window) -> String {
        if window.windowMinutes == 300 || (window.windowMinutes == nil && isFiveHour(window.label)) { return "5h" }
        if window.windowMinutes == 10_080 || (window.windowMinutes == nil && isWeekly(window.label)) { return "7d" }
        return Self.window(window)
    }
}

/// A historical observation keeps its timestamp; a fetch attempt never ages it forward.
enum LAAUsageAge {
    static func text(_ observed: Date, at now: Date) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(observed) / 60))
        if minutes == 0 { return "Just Now" }
        if minutes < 60 { return "\(minutes)m Ago" }
        if minutes < 1440 { return "\(minutes / 60)h Ago" }
        return "\(minutes / 1440)d Ago"
    }
}
#endif
