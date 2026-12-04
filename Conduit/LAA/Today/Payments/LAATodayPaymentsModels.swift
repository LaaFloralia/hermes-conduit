#if LAA_BUILD
import Foundation
import LAAKit

// MARK: - Recurring Payment & Subscription Models (fup_b7accf1be938)

enum LAAPaymentSource: String, Codable, Hashable, Sendable {
    case ledger
    case personal

    var jaTitle: String {
        switch self {
        case .ledger: "会社台帳"
        case .personal: "個人"
        }
    }
}

enum LAAPaymentCadence: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case monthly
    case yearly
    case quarterly
    case weekly

    var id: String { rawValue }

    var jaTitle: String {
        switch self {
        case .monthly: "毎月"
        case .yearly: "毎年"
        case .quarterly: "3か月"
        case .weekly: "毎週"
        }
    }
}

enum LAAPaymentCategory: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case ai
    case cloud
    case dev
    case media
    case productivity
    case telecom
    case finance
    case other

    var id: String { rawValue }

    var jaTitle: String {
        switch self {
        case .ai: "AI"
        case .cloud: "クラウド"
        case .dev: "開発"
        case .media: "メディア"
        case .productivity: "仕事道具"
        case .telecom: "通信"
        case .finance: "金融"
        case .other: "その他"
        }
    }
}

enum LAAPaymentCurrency: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case jpy = "JPY"
    case usd = "USD"
    case eur = "EUR"
    case gbp = "GBP"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .jpy: "¥"
        case .usd: "$"
        case .eur: "€"
        case .gbp: "£"
        }
    }
}

struct LAARecurringPayment: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let source: LAAPaymentSource
    let editable: Bool
    let name: String
    let plan: String
    let category: String
    let iconKey: String
    let amount: Double?
    let currency: String
    let billingYen: Int?
    let monthlyYen: Int?
    let cadence: String
    let billingDay: Int?
    let billingMonth: Int?
    let nextDate: String?
    let status: String
    let note: String
    let attention: [String]

    var parsedCadence: LAAPaymentCadence { LAAPaymentCadence(rawValue: cadence) ?? .monthly }
    var parsedCategory: LAAPaymentCategory { LAAPaymentCategory(rawValue: category) ?? .other }
    var parsedCurrency: LAAPaymentCurrency { LAAPaymentCurrency(rawValue: currency.uppercased()) ?? .jpy }

    /// Effective JPY amount billed when an occurrence lands in a month.
    var effectiveBillingYen: Int? {
        if let billingYen { return billingYen }
        if parsedCurrency == .jpy, let amount { return Int(amount.rounded()) }
        return monthlyYen
    }

    var isAmountUnconfirmed: Bool {
        effectiveBillingYen == nil
    }
}

struct LAAPaymentsListResponse: Decodable, Sendable {
    let month: String
    let ratesDate: String?
    let usdJpyRate: Double?
    let ledgerError: String?
    let items: [LAARecurringPayment]
    let paidOverrides: [String: Bool]
}

struct LAAPaymentCreatePayload: Encodable, Sendable {
    let name: String
    let plan: String
    let amount: Double?
    let currency: String
    let cadence: String
    let billingDay: Int?
    let billingMonth: Int?
    let category: String
    let iconKey: String
    let note: String
}

struct LAAPaymentPatchPayload: Encodable, Sendable {
    var name: String?
    var plan: String?
    var amount: Double?
    var currency: String?
    var cadence: String?
    var billingDay: Int?
    var billingMonth: Int?
    var category: String?
    var iconKey: String?
    var note: String?
    var month: String?
    var paid: Bool?
}

struct LAAPaymentPaidResponse: Decodable, Sendable {
    let id: String
    let month: String
    let paid: Bool
}

struct LAAPaymentDeleteResponse: Decodable, Sendable {
    let id: String
    let deleted: Bool
}

// MARK: - Service Visual Glyph Descriptor (Strictly LAA Tokens, Zero Emoji)

struct LAAPaymentGlyph: Equatable, Sendable {
    let iconKey: String
    let symbol: String
    let monogram: String?
    let usesAccent: Bool

    static let selectableKeys: [String] = [
        "claude", "chatgpt", "google", "github", "cloudflare", "onepassword",
        "tradingview", "x", "youtube", "spotify", "apple", "softbank",
        "opencode", "devin", "vercel", "supabase", "linear", "notion",
        "netflix", "amazon", "creditcard",
    ]

    static func descriptor(for key: String, name: String) -> LAAPaymentGlyph {
        switch key.lowercased() {
        case "claude": return .init(iconKey: "claude", symbol: "sparkles", monogram: "Cl", usesAccent: true)
        case "chatgpt", "openai": return .init(iconKey: "chatgpt", symbol: "bubble.left.and.text.bubble.right", monogram: "AI", usesAccent: true)
        case "google": return .init(iconKey: "google", symbol: "globe", monogram: "G", usesAccent: true)
        case "youtube": return .init(iconKey: "youtube", symbol: "play.rectangle.fill", monogram: nil, usesAccent: false)
        case "github": return .init(iconKey: "github", symbol: "chevron.left.forwardslash.chevron.right", monogram: "GH", usesAccent: false)
        case "cloudflare": return .init(iconKey: "cloudflare", symbol: "cloud.fill", monogram: "CF", usesAccent: true)
        case "onepassword": return .init(iconKey: "onepassword", symbol: "key.fill", monogram: "1P", usesAccent: true)
        case "tradingview": return .init(iconKey: "tradingview", symbol: "chart.xyaxis.line", monogram: "TV", usesAccent: true)
        case "x": return .init(iconKey: "x", symbol: "xmark", monogram: "X", usesAccent: false)
        case "spotify": return .init(iconKey: "spotify", symbol: "waveform", monogram: nil, usesAccent: true)
        case "apple": return .init(iconKey: "apple", symbol: "apple.logo", monogram: nil, usesAccent: false)
        case "softbank": return .init(iconKey: "softbank", symbol: "antenna.radiowaves.left.and.right", monogram: "SB", usesAccent: false)
        case "opencode": return .init(iconKey: "opencode", symbol: "terminal.fill", monogram: "OC", usesAccent: true)
        case "devin": return .init(iconKey: "devin", symbol: "cpu.fill", monogram: "Dv", usesAccent: true)
        case "vercel": return .init(iconKey: "vercel", symbol: "triangle.fill", monogram: nil, usesAccent: false)
        case "supabase": return .init(iconKey: "supabase", symbol: "bolt.fill", monogram: "SB", usesAccent: true)
        case "linear": return .init(iconKey: "linear", symbol: "circle.dashed", monogram: "Ln", usesAccent: false)
        case "notion": return .init(iconKey: "notion", symbol: "doc.text.fill", monogram: "N", usesAccent: false)
        case "netflix": return .init(iconKey: "netflix", symbol: "film.fill", monogram: "N", usesAccent: false)
        case "amazon": return .init(iconKey: "amazon", symbol: "shippingbox.fill", monogram: "Az", usesAccent: false)
        default:
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let initial = trimmed.first.map { String($0).uppercased() }
            return .init(iconKey: "creditcard", symbol: "creditcard", monogram: initial, usesAccent: false)
        }
    }
}

// MARK: - Calendar Projection & Summary Engine

struct LAAPaymentOccurrence: Identifiable, Hashable, Sendable {
    let id: String
    let payment: LAARecurringPayment
    let year: Int
    let month: Int
    /// Nil when the payment recurs this month (e.g. monthly ledger item) without a fixed day yet.
    let day: Int?
    let amountYen: Int?
    let isPaid: Bool
}

struct LAAPaymentsDayCell: Identifiable, Hashable, Sendable {
    let id: String
    /// Nil for leading/trailing blank cells in the Monday-first grid.
    let day: Int?
    let isToday: Bool
    let occurrences: [LAAPaymentOccurrence]
}

struct LAAPaymentsMonthSummary: Equatable, Sendable {
    let year: Int
    let month: Int
    let monthKey: String
    let occurrences: [LAAPaymentOccurrence]
    let scheduledByDay: [Int: [LAAPaymentOccurrence]]
    let unscheduled: [LAAPaymentOccurrence]
    let totalYen: Int
    let paidYen: Int
    let upcomingYen: Int
    let unconfirmedCount: Int
    let cells: [LAAPaymentsDayCell]

    var itemCount: Int { occurrences.count }
}

struct LAAPaymentsYearMonthTotal: Identifiable, Equatable, Sendable {
    let month: Int
    let totalYen: Int
    let count: Int
    var id: Int { month }
}

enum LAATodayPaymentsEngine {
    static var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Tokyo") ?? .current
        cal.firstWeekday = 2 // Monday-first, matching CollectUI & reference screenshot
        return cal
    }

    static func monthKey(year: Int, month: Int) -> String {
        String(format: "%04d-%02d", year, month)
    }

    static func yearMonth(from date: Date, cal: Calendar = calendar) -> (year: Int, month: Int) {
        let comps = cal.dateComponents([.year, .month], from: date)
        return (comps.year ?? 2026, comps.month ?? 1)
    }

    static func daysInMonth(year: Int, month: Int, cal: Calendar = calendar) -> Int {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = 1
        guard let date = cal.date(from: comps),
              let range = cal.range(of: .day, in: .month, for: date) else { return 30 }
        return range.count
    }

    /// 0 = Monday ... 6 = Sunday.
    static func mondayFirstOffset(year: Int, month: Int, cal: Calendar = calendar) -> Int {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = 1
        guard let date = cal.date(from: comps) else { return 0 }
        let weekday = cal.component(.weekday, from: date) // 1 = Sun, 2 = Mon, ..., 7 = Sat
        return (weekday + 5) % 7
    }

    static func shiftMonth(year: Int, month: Int, by delta: Int) -> (year: Int, month: Int) {
        let total = year * 12 + (month - 1) + delta
        let nextYear = Int(floor(Double(total) / 12.0))
        let nextMonth = ((total % 12) + 12) % 12 + 1
        return (nextYear, nextMonth)
    }

    /// Projects recurring payments onto `(year, month)`.
    /// Uses integer YMD comparisons only (never `Date <=` or `Date >=`).
    static func project(
        items: [LAARecurringPayment],
        paidOverrides: [String: Bool],
        year: Int,
        month: Int,
        today: Date = Date(),
        cal: Calendar = calendar
    ) -> LAAPaymentsMonthSummary {
        let key = monthKey(year: year, month: month)
        let daysCount = daysInMonth(year: year, month: month, cal: cal)
        let todayComps = cal.dateComponents([.year, .month, .day], from: today)
        let todayCode = (todayComps.year ?? 0) * 10_000 + (todayComps.month ?? 0) * 100 + (todayComps.day ?? 0)
        let todayYear = todayComps.year ?? 0
        let todayMonth = todayComps.month ?? 0
        let todayDay = todayComps.day ?? 0

        var occurrences: [LAAPaymentOccurrence] = []

        for item in items where item.status == "active" {
            let cadence = item.parsedCadence
            let matchesMonth: Bool
            switch cadence {
            case .monthly, .weekly:
                matchesMonth = true
            case .yearly:
                if let bm = item.billingMonth {
                    matchesMonth = bm == month
                } else {
                    matchesMonth = false
                }
            case .quarterly:
                if let bm = item.billingMonth {
                    matchesMonth = ((month - bm) % 3 + 3) % 3 == 0
                } else {
                    matchesMonth = true
                }
            }
            guard matchesMonth else { continue }

            let overrideKey = "\(item.id)|\(key)"
            let overridePaid = paidOverrides[overrideKey]

            if cadence == .weekly, let anchorDay = item.billingDay {
                let firstDay = min(max(anchorDay, 1), 7)
                var d = firstDay
                while d <= daysCount {
                    let occCode = year * 10_000 + month * 100 + d
                    let isPaid = overridePaid ?? (occCode < todayCode)
                    occurrences.append(LAAPaymentOccurrence(
                        id: "\(item.id):\(key):\(d)",
                        payment: item,
                        year: year,
                        month: month,
                        day: d,
                        amountYen: item.effectiveBillingYen,
                        isPaid: isPaid
                    ))
                    d += 7
                }
            } else {
                let clampedDay = item.billingDay.map { min(max($0, 1), daysCount) }
                let isPaid: Bool
                if let overridePaid {
                    isPaid = overridePaid
                } else if let d = clampedDay {
                    let occCode = year * 10_000 + month * 100 + d
                    isPaid = occCode < todayCode
                } else {
                    // Unscheduled monthly item: only past months default to paid.
                    let targetYM = year * 100 + month
                    let todayYM = todayYear * 100 + todayMonth
                    isPaid = targetYM < todayYM
                }
                occurrences.append(LAAPaymentOccurrence(
                    id: "\(item.id):\(key):\(clampedDay.map(String.init) ?? "unscheduled")",
                    payment: item,
                    year: year,
                    month: month,
                    day: clampedDay,
                    amountYen: item.effectiveBillingYen,
                    isPaid: isPaid
                ))
            }
        }

        occurrences.sort { lhs, rhs in
            let ld = lhs.day ?? 99
            let rd = rhs.day ?? 99
            if ld != rd { return ld < rd }
            let ly = lhs.amountYen ?? -1
            let ry = rhs.amountYen ?? -1
            if ly != ry { return ly > ry }
            return lhs.payment.name.localizedStandardCompare(rhs.payment.name) == .orderedAscending
        }

        var byDay: [Int: [LAAPaymentOccurrence]] = [:]
        var unscheduled: [LAAPaymentOccurrence] = []
        var totalYen = 0
        var paidYen = 0
        var upcomingYen = 0
        var unconfirmedCount = 0

        for occ in occurrences {
            if let d = occ.day {
                byDay[d, default: []].append(occ)
            } else {
                unscheduled.append(occ)
            }
            if let yen = occ.amountYen {
                totalYen += yen
                if occ.isPaid {
                    paidYen += yen
                } else {
                    upcomingYen += yen
                }
            } else {
                unconfirmedCount += 1
            }
        }

        let leadingBlanks = mondayFirstOffset(year: year, month: month, cal: cal)
        var cells: [LAAPaymentsDayCell] = []
        for idx in 0..<leadingBlanks {
            cells.append(LAAPaymentsDayCell(id: "blank-lead-\(idx)", day: nil, isToday: false, occurrences: []))
        }
        for d in 1...daysCount {
            let isToday = year == todayYear && month == todayMonth && d == todayDay
            cells.append(LAAPaymentsDayCell(id: "day-\(key)-\(d)", day: d, isToday: isToday, occurrences: byDay[d] ?? []))
        }
        let remainder = cells.count % 7
        if remainder > 0 {
            for idx in 0..<(7 - remainder) {
                cells.append(LAAPaymentsDayCell(id: "blank-trail-\(idx)", day: nil, isToday: false, occurrences: []))
            }
        }

        return LAAPaymentsMonthSummary(
            year: year,
            month: month,
            monthKey: key,
            occurrences: occurrences,
            scheduledByDay: byDay,
            unscheduled: unscheduled,
            totalYen: totalYen,
            paidYen: paidYen,
            upcomingYen: upcomingYen,
            unconfirmedCount: unconfirmedCount,
            cells: cells
        )
    }

    static func annualTotals(
        items: [LAARecurringPayment],
        paidOverrides: [String: Bool],
        year: Int,
        today: Date = Date(),
        cal: Calendar = calendar
    ) -> [LAAPaymentsYearMonthTotal] {
        (1...12).map { m in
            let summary = project(items: items, paidOverrides: paidOverrides, year: year, month: m, today: today, cal: cal)
            return LAAPaymentsYearMonthTotal(month: m, totalYen: summary.totalYen, count: summary.itemCount)
        }
    }

    static func formatYen(_ amount: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "ja_JP")
        let body = formatter.string(from: NSNumber(value: amount)) ?? String(amount)
        return "¥\(body)"
    }

    static func formatOriginalCurrency(amount: Double?, currency: LAAPaymentCurrency) -> String? {
        guard let amount, currency != .jpy else { return nil }
        return String(format: "%@%.2f", currency.symbol, amount)
    }

    static func weekdayLabel(year: Int, month: Int, day: Int, cal: Calendar = calendar) -> String {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        guard let date = cal.date(from: comps) else { return "" }
        let symbols = ["日", "月", "火", "水", "木", "金", "土"]
        let idx = cal.component(.weekday, from: date) - 1
        guard symbols.indices.contains(idx) else { return "" }
        return "\(symbols[idx])曜"
    }
}
#endif
