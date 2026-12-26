#if LAA_BUILD
import Foundation

/// One build lane at the bottom of Usage (2026-12-26): Xcode Cloud's monthly
/// 25-hour allowance and Grok Build Mac VM's share of the weekly Grok quota.
/// Bridge sends each as a standard quota item whose `value` is the percent
/// remaining. A missing, unavailable, out-of-range or past-reset reading is
/// unknown, never 0.
struct LAABuildMeterRow: Equatable, Identifiable {
    enum Basis: Equatable { case calibrated, estimate }

    /// The Bridge item id (`provider.xcode-cloud.quota`, ...).
    let id: String
    let name: String
    /// Share left of the current window (0...100); nil when unknown.
    let remainingPercent: Double?
    let resetsAt: Date?
    /// Calibrated against the source or estimated; nil when Bridge does not say.
    let basis: Basis?
    /// When the source was calibrated or the quota read (`detail.buildObservedAt`).
    let basisObservedAt: Date?
    /// Xcode Cloud only: minutes of the 25-hour month, from the percentage.
    let usedMinutes: Int?
    let remainingMinutes: Int?
    /// Grok Build Mac VM only: the additional usage text (`$0`, or 「未取得」).
    let additionalText: String?
    let additionalObservedAt: Date?
    /// Why the share is unknown (「更新待ち」…); nil when known or for a plain failed read.
    let unreadLabel: String?
    /// Whether Bridge listed the item at all.
    let isReported: Bool

    var isKnown: Bool { remainingPercent != nil }
    var usedPercent: Double? { remainingPercent.map { 100 - $0 } }
    /// The meter counts up: what has been used of the window.
    var usedFraction: Double? { usedPercent.map { min(max($0 / 100, 0), 1) } }
}

enum LAABuildMeterModel {
    static let xcodeCloudID = "provider.xcode-cloud.quota"
    static let grokBuildVMID = "provider.grok-build-vm.quota"
    /// Xcode Cloud's free allowance per month (25 compute hours).
    static let xcodeCloudMonthlyMinutes = 25 * 60

    /// Code-owned order and names; feed labels are not shown and no other
    /// provider (retired ones included) joins this section.
    static let slots: [(id: String, name: String)] = [
        (xcodeCloudID, "Xcode Cloud"),
        (grokBuildVMID, "Grok Build Mac VM"),
    ]

    static func rows(_ items: [LAAUsageItem], now: Date) -> [LAABuildMeterRow] {
        slots.map { slot in
            row(id: slot.id, name: slot.name, item: items.first { $0.id == slot.id && $0.kind == "quota" }, now: now)
        }
    }

    static func row(id: String, name: String, item: LAAUsageItem?, now: Date) -> LAABuildMeterRow {
        let reset = LAAUsageItem.date(item?.detail?.windows?.first?.resetsAt)
        let resetPassed = reset.map { !(now < $0) } ?? false
        let remaining: Double? = {
            guard let value = item?.availableValue, value.isFinite, (0...100).contains(value), !resetPassed else { return nil }
            return value
        }()
        let estimated = item?.detail?.buildEstimated?.value ?? (item?.estimated == true ? true : nil)
        let isXcodeCloud = id == xcodeCloudID
        let remainingMinutes = isXcodeCloud ? remaining.map { Int((Double(xcodeCloudMonthlyMinutes) * $0 / 100).rounded()) } : nil
        let unread: String? = {
            guard item != nil, remaining == nil else { return nil }
            if item?.availableValue != nil, resetPassed { return "更新待ち" }
            return LAAUsageCardModel.unreadLabel(item)
        }()
        return LAABuildMeterRow(
            id: id,
            name: name,
            remainingPercent: remaining,
            resetsAt: remaining == nil ? nil : reset,
            basis: estimated.map { $0 ? .estimate : .calibrated },
            basisObservedAt: LAAUsageItem.date(item?.detail?.buildObservedAt?.value),
            usedMinutes: remainingMinutes.map { xcodeCloudMonthlyMinutes - $0 },
            remainingMinutes: remainingMinutes,
            additionalText: id == grokBuildVMID && item != nil ? additionalText(item?.detail?.additionalUsageUsd?.value) : nil,
            additionalObservedAt: LAAUsageItem.date(item?.detail?.additionalObservedAt?.value),
            unreadLabel: unread,
            isReported: item != nil
        )
    }

    /// Missing spend is not a measured zero, and a non-zero charge must be visible.
    static func additionalText(_ value: Double?) -> String {
        guard let value, value.isFinite, value >= 0 else { return LAAWidgetUsageBuilder.notFetched }
        return value == 0 ? "$0" : LAAUsageMoney.text(value, locale: Locale(identifier: "en_US"))
    }

    /// `21h 15m`, `45m`, `25h`.
    static func duration(minutes: Int) -> String {
        let total = max(0, minutes)
        let hours = total / 60, rest = total % 60
        if hours == 0 { return "\(rest)m" }
        return rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
    }

    static let japan: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return calendar
    }()

    /// A time in JST with its zone named: `1/1 0:00 JST`.
    static func jst(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.calendar = japan
        formatter.timeZone = japan.timeZone
        formatter.dateFormat = "M/d H:mm"
        return formatter.string(from: date) + " JST"
    }

    /// The value beside the name: Xcode Cloud's hours left, Grok's weekly share used.
    static func result(_ row: LAABuildMeterRow) -> String? {
        if let minutes = row.remainingMinutes { return duration(minutes: minutes) + " Left" }
        if let used = row.usedPercent { return "Used " + LAAEmployeeUsageText.percent(used) }
        return nil
    }

    /// The lines under the meter.
    static func noteLines(_ row: LAABuildMeterRow) -> [String] {
        var lines: [String] = []
        if row.id == xcodeCloudID, let used = row.usedMinutes, let percent = row.usedPercent {
            lines.append("Used \(duration(minutes: used)) / \(duration(minutes: xcodeCloudMonthlyMinutes)) · \(LAAEmployeeUsageText.percent(percent))")
        } else if row.id == grokBuildVMID, row.isKnown {
            lines.append("Shared weekly")
        }
        if !row.isKnown {
            lines.append(row.unreadLabel ?? LAAWidgetUsageBuilder.notFetched)
        }
        var timing: [String] = []
        if let reset = row.resetsAt { timing.append("Reset " + jst(reset)) }
        if let basis = basisText(row) { timing.append(basis) }
        if !timing.isEmpty { lines.append(timing.joined(separator: " · ")) }
        if let additional = row.additionalText {
            let stamp = row.additionalObservedAt.map { " · " + jst($0) } ?? ""
            lines.append("Additional " + additional + stamp)
        }
        return lines
    }

    /// `Calibrated 12/26 22:10 JST`, `Estimate 12/26 22:10 JST`, or the word alone.
    static func basisText(_ row: LAABuildMeterRow) -> String? {
        guard row.isReported, let basis = row.basis else { return nil }
        let word = basis == .calibrated ? "Calibrated" : "Estimate"
        return row.basisObservedAt.map { word + " " + jst($0) } ?? word
    }
}
#endif
