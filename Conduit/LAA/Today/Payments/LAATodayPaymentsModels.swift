#if LAA_BUILD
import Foundation
import LAAKit

// MARK: - Recurring Payment & Subscription Models (fup_b7accf1be938)

enum LAAPaymentSource: String, Codable, Hashable, Sendable {
    case ledger
    case personal

    var title: String {
        switch self {
        case .ledger: LAACopy.Today.companySource
        case .personal: LAACopy.Today.personalSource
        }
    }

    var jaTitle: String { title }
}

enum LAAPaymentCadence: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case monthly
    case yearly
    case quarterly
    case weekly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .monthly: LAACopy.Today.monthly
        case .yearly: LAACopy.Today.yearly
        case .quarterly: LAACopy.Today.quarterly
        case .weekly: LAACopy.Today.weekly
        }
    }

    var jaTitle: String { title }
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

    var title: String {
        switch self {
        case .ai: LAACopy.Today.categoryAI
        case .cloud: LAACopy.Today.categoryCloud
        case .dev: LAACopy.Today.categoryDev
        case .media: LAACopy.Today.categoryMedia
        case .productivity: LAACopy.Today.categoryTools
        case .telecom: LAACopy.Today.categoryTelecom
        case .finance: LAACopy.Today.categoryFinance
        case .other: LAACopy.Today.categoryOther
        }
    }

    var jaTitle: String { title }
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

struct LAAPaymentPriceChange: Codable, Hashable, Sendable {
    struct Price: Codable, Hashable, Sendable {
        let name: String
        let plan: String
        let amount: Double?
        let currency: String
        let billingYen: Int?
        let monthlyYen: Int?
        let note: String
    }

    let effectiveMonth: String
    let before: Price
    let after: Price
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
    var priceChange: LAAPaymentPriceChange? = nil

    func priced(in monthKey: String) -> Self {
        guard let priceChange else { return self }
        let price = monthKey < priceChange.effectiveMonth ? priceChange.before : priceChange.after
        return Self(
            id: id, source: source, editable: editable, name: price.name, plan: price.plan,
            category: category, iconKey: iconKey, amount: price.amount, currency: price.currency,
            billingYen: price.billingYen, monthlyYen: price.monthlyYen, cadence: cadence,
            billingDay: billingDay, billingMonth: billingMonth, nextDate: nextDate, status: status,
            note: price.note, attention: attention, priceChange: priceChange
        )
    }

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

struct LAAPaymentsLocalState: Codable, Sendable {
    let items: [LAARecurringPayment]
    let paidOverrides: [String: Bool]
    let ratesDate: String?
    let ledgerError: String?
}

struct LAAPaymentPatchPayload: Encodable, Sendable {
    var name: String?
    var plan: String?
    var amount: Double?
    var clearAmount: Bool = false
    var currency: String?
    var cadence: String?
    var billingDay: Int?
    var clearBillingDay: Bool = false
    var billingMonth: Int?
    var clearBillingMonth: Bool = false
    var category: String?
    var iconKey: String?
    var note: String?
    var month: String?
    var paid: Bool?

    private enum CodingKeys: String, CodingKey {
        case name, plan, amount, currency, cadence, billingDay, billingMonth, category, iconKey, note, month, paid
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encodeIfPresent(plan, forKey: .plan)
        if clearAmount {
            try container.encodeNil(forKey: .amount)
        } else {
            try container.encodeIfPresent(amount, forKey: .amount)
        }
        try container.encodeIfPresent(currency, forKey: .currency)
        try container.encodeIfPresent(cadence, forKey: .cadence)
        if clearBillingDay {
            try container.encodeNil(forKey: .billingDay)
        } else {
            try container.encodeIfPresent(billingDay, forKey: .billingDay)
        }
        if clearBillingMonth {
            try container.encodeNil(forKey: .billingMonth)
        } else {
            try container.encodeIfPresent(billingMonth, forKey: .billingMonth)
        }
        try container.encodeIfPresent(category, forKey: .category)
        try container.encodeIfPresent(iconKey, forKey: .iconKey)
        try container.encodeIfPresent(note, forKey: .note)
        try container.encodeIfPresent(month, forKey: .month)
        try container.encodeIfPresent(paid, forKey: .paid)
    }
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

// MARK: - Official Service Brand Asset Descriptor (Zero Text Monograms, fup_6da932e87865)

struct LAAPaymentGlyph: Equatable, Sendable {
    let iconKey: String
    /// Official vector asset name in `assets/laa/LAAAccent.xcassets`, or nil for generic SF Symbol fallback.
    let assetName: String?
    /// Clean fallback SF Symbol for unknown custom services (never text monograms).
    let symbol: String
    let usesAccent: Bool

    static let selectableKeys: [String] = [
        "claude", "chatgpt", "google", "gemini", "github", "cloudflare", "onepassword",
        "tradingview", "x", "youtube", "spotify", "apple", "softbank",
        "vercel", "supabase", "linear", "notion", "netflix", "amazon",
        "adobe", "figma", "discord", "slack", "creditcard",
    ]

    /// Resolves any payment service to its official Asset Catalog brand mark.
    /// Also infers from service `name` if `iconKey` is empty or generic `"creditcard"`.
    static func descriptor(for key: String, name: String) -> LAAPaymentGlyph {
        let normalizedKey = resolvedKey(from: key, name: name)
        switch normalizedKey {
        case "claude":
            return .init(iconKey: "claude", assetName: "LAAClaudeMark", symbol: "sparkles", usesAccent: true)
        case "chatgpt", "openai":
            return .init(iconKey: "chatgpt", assetName: "LAAOpenAIMark", symbol: "bubble.left.and.text.bubble.right", usesAccent: false)
        case "gemini":
            return .init(iconKey: "gemini", assetName: "LAAGeminiMark", symbol: "sparkles", usesAccent: true)
        case "google":
            return .init(iconKey: "google", assetName: "LAAGoogleMark", symbol: "globe", usesAccent: false)
        case "youtube":
            return .init(iconKey: "youtube", assetName: "LAAYouTubeMark", symbol: "play.rectangle.fill", usesAccent: false)
        case "github":
            return .init(iconKey: "github", assetName: "LAAGitHubMark", symbol: "chevron.left.forwardslash.chevron.right", usesAccent: false)
        case "cloudflare":
            return .init(iconKey: "cloudflare", assetName: "LAACloudflareMark", symbol: "cloud.fill", usesAccent: false)
        case "onepassword":
            return .init(iconKey: "onepassword", assetName: "LAAOnePasswordMark", symbol: "key.fill", usesAccent: false)
        case "tradingview":
            return .init(iconKey: "tradingview", assetName: "LAATradingViewMark", symbol: "chart.xyaxis.line", usesAccent: false)
        case "x":
            return .init(iconKey: "x", assetName: "LAAXMark", symbol: "xmark", usesAccent: false)
        case "spotify":
            return .init(iconKey: "spotify", assetName: "LAASpotifyMark", symbol: "waveform", usesAccent: false)
        case "apple":
            return .init(iconKey: "apple", assetName: "LAAAppleMark", symbol: "apple.logo", usesAccent: false)
        case "softbank":
            return .init(iconKey: "softbank", assetName: "LAASoftBankMark", symbol: "antenna.radiowaves.left.and.right", usesAccent: false)
        case "vercel":
            return .init(iconKey: "vercel", assetName: "LAAVercelMark", symbol: "triangle.fill", usesAccent: false)
        case "supabase":
            return .init(iconKey: "supabase", assetName: "LAASupabaseMark", symbol: "bolt.fill", usesAccent: false)
        case "linear":
            return .init(iconKey: "linear", assetName: "LAALinearMark", symbol: "circle.dashed", usesAccent: false)
        case "notion":
            return .init(iconKey: "notion", assetName: "LAANotionMark", symbol: "doc.text.fill", usesAccent: false)
        case "netflix":
            return .init(iconKey: "netflix", assetName: "LAANetflixMark", symbol: "film.fill", usesAccent: false)
        case "amazon":
            return .init(iconKey: "amazon", assetName: "LAAAmazonMark", symbol: "shippingbox.fill", usesAccent: false)
        case "adobe":
            return .init(iconKey: "adobe", assetName: "LAAAdobeMark", symbol: "paintbrush.fill", usesAccent: false)
        case "figma":
            return .init(iconKey: "figma", assetName: "LAAFigmaMark", symbol: "square.on.circle", usesAccent: false)
        case "discord":
            return .init(iconKey: "discord", assetName: "LAADiscordMark", symbol: "bubble.left.and.bubble.right.fill", usesAccent: false)
        case "slack":
            return .init(iconKey: "slack", assetName: "LAASlackMark", symbol: "number", usesAccent: false)
        case "devin":
            return .init(iconKey: "devin", assetName: "LAADevinMark", symbol: "cpu.fill", usesAccent: false)
        case "opencode":
            return .init(iconKey: "opencode", assetName: nil, symbol: "terminal.fill", usesAccent: true)
        default:
            return .init(iconKey: "creditcard", assetName: nil, symbol: "creditcard", usesAccent: false)
        }
    }

    private static func resolvedKey(from rawKey: String, name: String) -> String {
        let lower = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !lower.isEmpty && lower != "creditcard" && lower != "unknown" {
            return lower
        }
        let hay = name.lowercased()
        let rules: [(String, [String])] = [
            ("onepassword", ["1password", "onepassword"]),
            ("tradingview", ["tradingview"]),
            ("cloudflare", ["cloudflare", "registrar", "dns"]),
            ("claude", ["claude", "anthropic"]),
            ("chatgpt", ["chatgpt", "openai"]),
            ("gemini", ["gemini"]),
            ("google", ["google", "workspace", "ultra"]),
            ("youtube", ["youtube"]),
            ("github", ["github"]),
            ("opencode", ["opencode"]),
            ("x", ["x.com", "twitter", "x premium", "xプレミアム"]),
            ("spotify", ["spotify"]),
            ("apple", ["apple", "icloud"]),
            ("softbank", ["softbank", "ソフトバンク"]),
            ("vercel", ["vercel"]),
            ("supabase", ["supabase"]),
            ("linear", ["linear"]),
            ("notion", ["notion"]),
            ("netflix", ["netflix"]),
            ("amazon", ["amazon", "prime", "aws"]),
            ("adobe", ["adobe"]),
            ("figma", ["figma"]),
            ("discord", ["discord"]),
            ("slack", ["slack"]),
        ]
        for (key, needles) in rules where needles.contains(where: { hay.contains($0) }) {
            return key
        }
        return lower.isEmpty ? "creditcard" : lower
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
    static let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Tokyo") ?? .current
        cal.firstWeekday = 2 // Monday-first, matching CollectUI & reference screenshot
        return cal
    }()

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

    private static let hiddenCancellingIDs: Set<String> = [
        "contract:devin",
        "contract:framer-f1",
    ]

    /// Defense-in-depth client filter matching Bridge `isHiddenCancellingPayment` (fup_d1124ca84cf3):
    /// hides Devin Pro, Framer F1, and cancelled plans from active display.
    /// OpenCode Go was re-enabled per owner directive req_03244cc7f070 (2026-12-16).
    static func isHiddenCancellingService(_ item: LAARecurringPayment) -> Bool {
        let lowerID = item.id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if hiddenCancellingIDs.contains(lowerID) { return true }
        let hay = "\(lowerID) \(item.name) \(item.plan)".lowercased()
        if hay.contains("devin") || hay.contains("framer f1") || hay.contains("framer-f1") {
            return true
        }
        let planOrNote = "\(item.plan) \(item.note)".lowercased()
        if planOrNote.contains("解約済") || planOrNote.contains("解約予定") {
            return true
        }
        return false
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

        for base in items where base.status == "active" && !isHiddenCancellingService(base) {
            let item = base.priced(in: key)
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
        let negative = amount < 0
        let digits = String(amount.magnitude)
        guard digits.count > 3 else {
            return negative ? "-¥\(digits)" : "¥\(digits)"
        }
        var grouped = ""
        grouped.reserveCapacity(digits.count + (digits.count - 1) / 3 + (negative ? 2 : 1))
        if negative { grouped.append("-") }
        grouped.append("¥")
        let firstGroup = digits.count % 3
        for (index, ch) in digits.enumerated() {
            if index > 0 && (index - firstGroup) % 3 == 0 {
                grouped.append(",")
            }
            grouped.append(ch)
        }
        return grouped
    }

    static func formatOriginalCurrency(amount: Double?, currency: LAAPaymentCurrency) -> String? {
        guard let amount, currency != .jpy else { return nil }
        return String(format: "%@%.2f", currency.symbol, amount)
    }

    static func weekdayLabel(
        year: Int,
        month: Int,
        day: Int,
        cal: Calendar = calendar,
        language: AppLanguage = AppLanguage.current
    ) -> String {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        guard let date = cal.date(from: comps) else { return "" }
        let idx = cal.component(.weekday, from: date) - 1
        let locale = LAATodayMonthAccessibility.effectiveLocale(for: language)
        if locale.language.languageCode?.identifier == "ja" {
            let symbols = ["日", "月", "火", "水", "木", "金", "土"]
            guard symbols.indices.contains(idx) else { return "" }
            return "\(symbols[idx])曜"
        }
        var localizedCalendar = Calendar(identifier: .gregorian)
        localizedCalendar.locale = locale
        localizedCalendar.timeZone = cal.timeZone
        let symbols = localizedCalendar.shortWeekdaySymbols
        guard symbols.indices.contains(idx) else { return "" }
        return symbols[idx]
    }
}
#endif
