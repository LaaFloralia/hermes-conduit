#if LAA_BUILD
import Foundation

/// Values are already bucketed by the receipt's Japan date, never the device's time zone.
struct LAATokenHistory: Decodable {
    enum Interval: String, CaseIterable, Identifiable {
        case week = "Weekly", month = "Monthly", year = "Yearly"
        var id: String { rawValue }

        func label(_ start: String) -> String {
            let date = start.replacingOccurrences(of: "-", with: "/")
            switch self {
            case .week: return date + " 〜"
            case .month: return String(date.prefix(7))
            case .year: return String(date.prefix(4))
            }
        }
    }

    struct Intervals<T: Decodable>: Decodable {
        let week, month, year: T
        subscript(unit: Interval) -> T {
            switch unit {
            case .week: week
            case .month: month
            case .year: year
            }
        }
    }

    struct Amount: Decodable, Equatable {
        let total: Int64
        let input, output, totalOnly: Int64?
        let cacheRead, cacheWrite, reasoning: Int64?
        let display, first: String
        var from: String { first.replacingOccurrences(of: "-", with: "/") + " 〜" }
        var number: String { display.replacingOccurrences(of: "トークン", with: "") }
        var exact: String { total.formatted(.number.locale(Locale(identifier: "ja_JP"))) + "トークン" }
    }

    struct Provider: Decodable, Equatable, Identifiable {
        let id: String
        let usage: Amount?
        var name: String {
            switch id {
            case "claude": "Claude"
            case "gpt": "GPT"
            case "googlePro": "Google AI Pro"
            case "googleUltra": "Google AI Ultra"
            case "googleOther": "Antigravity（未分類）"
            case "geminiApi": "Gemini API"
            case "opengateway": "OpenGateway"
            case "deepinfra": "DeepInfra"
            case "opencode": "OpenCode"
            case "refuseless": "Refuseless"
            default: id
            }
        }
    }

    struct Period: Decodable, Equatable, Identifiable {
        let start: String
        let total: Amount
        let providers: [Provider]
        var id: String { start }
    }

    /// Top-level hero breakdown derived in Japan Standard Time without fabricating
    /// unobserved years (e.g. 2025 stays nil when no receipts exist).
    struct HeroMetric: Equatable, Identifiable {
        let id: String
        let label: String
        let amount: Amount?
        let interval: Interval
        var valueText: String { amount?.number ?? "記録なし" }
        var accessibilityValue: String { amount?.exact ?? "記録なし" }
    }

    struct HeroSummary: Equatable {
        let cumulative: Amount
        let metrics: [HeroMetric]
    }

    func heroSummary(now: Date = Date()) -> HeroSummary? {
        guard let total else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo") ?? .current
        let parts = calendar.dateComponents([.year, .month, .day, .weekday], from: now)
        let year = parts.year ?? 2026
        let month = parts.month ?? 1
        let currentYearStart = "\(year)-01-01"
        let lastYearStart = "\(year - 1)-01-01"
        let currentMonthStart = String(format: "%04d-%02d-01", year, month)
        // Monday start in JST matching usage-meters/token_history.py
        let weekday = parts.weekday ?? 2 // 1 = Sun, 2 = Mon ... 7 = Sat
        let daysSinceMonday = (weekday + 5) % 7
        let todayStart = calendar.startOfDay(for: now)
        let monday = calendar.date(byAdding: .day, value: -daysSinceMonday, to: todayStart) ?? todayStart
        let mParts = calendar.dateComponents([.year, .month, .day], from: monday)
        let currentWeekStart = String(format: "%04d-%02d-%02d", mParts.year ?? year, mParts.month ?? month, mParts.day ?? 1)

        let years = periods?.year ?? []
        let months = periods?.month ?? []
        let weeks = periods?.week ?? []

        let currentYear = years.first { $0.start == currentYearStart }?.total
        let lastYear = years.first { $0.start == lastYearStart }?.total
        let latestMonth = months.first
        let latestWeek = weeks.first

        let monthLabel: String
        if let latestMonth {
            if latestMonth.start == currentMonthStart {
                monthLabel = "今月 (\(month)月)"
            } else {
                monthLabel = Interval.month.label(latestMonth.start)
            }
        } else {
            monthLabel = "今月 (\(month)月)"
        }

        let weekLabel: String
        if let latestWeek {
            if latestWeek.start == currentWeekStart {
                weekLabel = "今週"
            } else {
                let suffix = latestWeek.start.count >= 10
                    ? String(latestWeek.start.dropFirst(5)).replacingOccurrences(of: "-", with: "/")
                    : latestWeek.start
                weekLabel = "週次 (\(suffix)〜)"
            }
        } else {
            weekLabel = "今週"
        }

        return HeroSummary(
            cumulative: total,
            metrics: [
                HeroMetric(id: "year-current", label: "今年 (\(year))", amount: currentYear, interval: .year),
                HeroMetric(id: "year-previous", label: "昨年 (\(year - 1))", amount: lastYear, interval: .year),
                HeroMetric(id: "month-latest", label: monthLabel, amount: latestMonth?.total, interval: .month),
                HeroMetric(id: "week-latest", label: weekLabel, amount: latestWeek?.total, interval: .week),
            ]
        )
    }

    let status: String
    let total: Amount?
    let providers: [Provider]?
    let periods: Intervals<[Period]>?
    let unplaced: Intervals<Int64>?
    let asOf: Int64?
    let coverage: [String]?
    let stale: Bool?

    var timestamp: String? {
        guard let asOf else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: "Asia/Tokyo")
        formatter.dateFormat = "yyyy/MM/dd HH:mm 'JST'"
        return formatter.string(from: Date(timeIntervalSince1970: Double(asOf)))
    }
}
#endif
