#if LAA_BUILD
import LAAKit
import SwiftUI

/// Modular state boundary for the Today › 支払い (Subscriptions & Recurring Payments) internal tab
/// (`fup_b7accf1be938`). Reads company ledger + personal subscriptions from Bridge `/v1/payments`,
/// projects monthly icon calendars, and persists personal subscriptions and per-month paid/day settings.
@MainActor final class LAATodayPaymentsStore: ObservableObject {
    @Published private(set) var items: [LAARecurringPayment] = []
    @Published private(set) var paidOverrides: [String: Bool] = [:]
    @Published private(set) var ratesDate: String?
    @Published private(set) var ledgerError: String?
    @Published private(set) var isLoading = false
    @Published private(set) var isMutating = false
    @Published private(set) var errorMessage: String?

    @Published var displayYear: Int
    @Published var displayMonth: Int
    @Published var selectedDay: Int?
    @Published var isDayPanelOpen = false
    @Published var showAnnualOverview = false
    @Published var sortMode: LAAPaymentsSortMode = .byDate
    @Published var sourceFilter: LAAPaymentsSourceFilter = .all

    static let cacheTTL: TimeInterval = 60

    private struct SummaryCacheKey: Equatable {
        let dataRevision: Int
        let year: Int
        let month: Int
        let todayCode: Int
    }

    private struct AnnualCacheKey: Equatable {
        let dataRevision: Int
        let year: Int
        let todayCode: Int
    }

    private let todayProvider: () -> Date
    private var loadsStarted = 0
    private var dataRevision = 0
    private var cacheKey: String?
    private var lastFetchedAt: Date?
    private var lastFetchedRevision: Int?
    private var cachedSummaryKey: SummaryCacheKey?
    private var cachedSummary: LAAPaymentsMonthSummary?
    private var cachedAnnualKey: AnnualCacheKey?
    private var cachedAnnual: [LAAPaymentsYearMonthTotal]?

    var canCreate: Bool { true }

    nonisolated static func shouldApplyLoadResponse(
        loadID: Int,
        latestLoadID: Int,
        isCancelled: Bool
    ) -> Bool {
        !isCancelled && loadID == latestLoadID
    }

    nonisolated static func shouldFetch(
        hasLoaded: Bool,
        fetchedAt: Date?,
        fetchedRevision: Int?,
        bridgeRevision: Int,
        force: Bool,
        now: Date = Date(),
        ttl: TimeInterval = cacheTTL
    ) -> Bool {
        if force || !hasLoaded { return true }
        guard let fetchedAt, fetchedRevision == bridgeRevision else { return true }
        let elapsed = now.timeIntervalSince(fetchedAt)
        return elapsed < 0 || !(elapsed < ttl)
    }

    private func invalidateProjectionCache() {
        dataRevision &+= 1
        cachedSummaryKey = nil
        cachedSummary = nil
        cachedAnnualKey = nil
        cachedAnnual = nil
    }

    private func currentTodayCode(for date: Date) -> Int {
        let c = LAATodayPaymentsEngine.calendar.dateComponents([.year, .month, .day], from: date)
        return (c.year ?? 0) * 10_000 + (c.month ?? 0) * 100 + (c.day ?? 0)
    }

    private func saveLocal() {
        guard let cacheKey else { return }
        LAAGoogleCache.save(
            LAAPaymentsLocalState(
                items: items,
                paidOverrides: paidOverrides,
                ratesDate: ratesDate,
                ledgerError: ledgerError
            ),
            key: cacheKey
        )
    }

    init(todayProvider: @escaping () -> Date = { Date() }) {
        self.todayProvider = todayProvider
        let ym = LAATodayPaymentsEngine.yearMonth(from: todayProvider())
        self.displayYear = ym.year
        self.displayMonth = ym.month
        let day = LAATodayPaymentsEngine.calendar.component(.day, from: todayProvider())
        self.selectedDay = day
    }

    var currentMonthKey: String {
        LAATodayPaymentsEngine.monthKey(year: displayYear, month: displayMonth)
    }

    var summary: LAAPaymentsMonthSummary {
        let now = todayProvider()
        let key = SummaryCacheKey(
            dataRevision: dataRevision,
            year: displayYear,
            month: displayMonth,
            todayCode: currentTodayCode(for: now)
        )
        if cachedSummaryKey == key, let cached = cachedSummary {
            return cached
        }
        let computed = LAATodayPaymentsEngine.project(
            items: items,
            paidOverrides: paidOverrides,
            year: displayYear,
            month: displayMonth,
            today: now
        )
        cachedSummaryKey = key
        cachedSummary = computed
        return computed
    }

    var annualTotals: [LAAPaymentsYearMonthTotal] {
        let now = todayProvider()
        let key = AnnualCacheKey(
            dataRevision: dataRevision,
            year: displayYear,
            todayCode: currentTodayCode(for: now)
        )
        if cachedAnnualKey == key, let cached = cachedAnnual {
            return cached
        }
        let computed = LAATodayPaymentsEngine.annualTotals(
            items: items,
            paidOverrides: paidOverrides,
            year: displayYear,
            today: now
        )
        cachedAnnualKey = key
        cachedAnnual = computed
        return computed
    }

    var currentTodayDate: Date {
        todayProvider()
    }

    var isCurrentMonth: Bool {
        let ym = LAATodayPaymentsEngine.yearMonth(from: todayProvider())
        return ym.year == displayYear && ym.month == displayMonth
    }

    func toggleDayPanel(for day: Int) {
        if isDayPanelOpen && selectedDay == day {
            isDayPanelOpen = false
        } else {
            selectedDay = day
            isDayPanelOpen = true
        }
    }

    func moveMonth(by delta: Int) {
        let next = LAATodayPaymentsEngine.shiftMonth(year: displayYear, month: displayMonth, by: delta)
        displayYear = next.year
        displayMonth = next.month
        isDayPanelOpen = false
        let ym = LAATodayPaymentsEngine.yearMonth(from: todayProvider())
        if ym.year == next.year && ym.month == next.month {
            selectedDay = LAATodayPaymentsEngine.calendar.component(.day, from: todayProvider())
        } else {
            selectedDay = summary.scheduledByDay.keys.sorted().first
        }
    }

    func jumpToMonth(year: Int, month: Int) {
        displayYear = year
        displayMonth = month
        showAnnualOverview = false
        isDayPanelOpen = false
        let ym = LAATodayPaymentsEngine.yearMonth(from: todayProvider())
        if ym.year == year && ym.month == month {
            selectedDay = LAATodayPaymentsEngine.calendar.component(.day, from: todayProvider())
        } else {
            selectedDay = summary.scheduledByDay.keys.sorted().first
        }
    }

    func jumpToToday() {
        let now = todayProvider()
        let ym = LAATodayPaymentsEngine.yearMonth(from: now)
        displayYear = ym.year
        displayMonth = ym.month
        selectedDay = LAATodayPaymentsEngine.calendar.component(.day, from: now)
        showAnnualOverview = false
        isDayPanelOpen = false
    }

    func refresh(bridge: LAABridgeSession, force: Bool = false, now: Date = Date()) async {
        guard bridge.status == .paired, let deviceID = bridge.deviceID else {
            errorMessage = nil
            return
        }
        let identity = deviceID + ":payments"
        if cacheKey != identity {
            cacheKey = identity
            lastFetchedAt = nil
            lastFetchedRevision = nil
            if let cached = LAAGoogleCache.read(LAAPaymentsLocalState.self, key: identity) {
                items = cached.items
                paidOverrides = cached.paidOverrides
                ratesDate = cached.ratesDate
                ledgerError = cached.ledgerError
                invalidateProjectionCache()
            }
        }
        if errorMessage == nil,
           !Self.shouldFetch(
               hasLoaded: lastFetchedAt != nil,
               fetchedAt: lastFetchedAt,
               fetchedRevision: lastFetchedRevision,
               bridgeRevision: bridge.revision,
               force: force,
               now: now
           ) {
            return
        }
        loadsStarted += 1
        let start = loadsStarted
        isLoading = true
        errorMessage = nil
        defer {
            if start == loadsStarted { isLoading = false }
        }
        do {
            let path = "/v1/payments?month=\(currentMonthKey)"
            let response: LAAPaymentsListResponse = try await bridge.read(path)
            guard Self.shouldApplyLoadResponse(
                loadID: start,
                latestLoadID: loadsStarted,
                isCancelled: Task.isCancelled
            ) else { return }
            items = response.items
            paidOverrides = response.paidOverrides
            ratesDate = response.ratesDate
            ledgerError = response.ledgerError
            lastFetchedAt = now
            lastFetchedRevision = bridge.revision
            invalidateProjectionCache()
            saveLocal()
        } catch is CancellationError {
            return
        } catch {
            guard Self.shouldApplyLoadResponse(
                loadID: start,
                latestLoadID: loadsStarted,
                isCancelled: Task.isCancelled
            ) else { return }
            errorMessage = LAATodayPaymentsCopy.errorMessage(
                error,
                fallback: LAATodayPaymentsCopy.loadFailed(language: AppLanguage.current),
                language: AppLanguage.current
            )
        }
    }

    func createPayment(_ payload: LAAPaymentCreatePayload, bridge: LAABridgeSession) async -> Bool {
        guard bridge.status == .paired else {
            errorMessage = LAACopy.pairingTitle
            return false
        }
        isMutating = true
        errorMessage = nil
        defer { isMutating = false }
        do {
            let body = try JSONEncoder().encode(payload)
            let result: LAABridgeResponse<LAARecurringPayment> = try await bridge.request(
                method: "POST",
                path: "/v1/payments",
                jsonBody: body
            )
            items.append(result.data)
            invalidateProjectionCache()
            saveLocal()
            if let day = result.data.billingDay {
                selectedDay = day
            }
            return true
        } catch {
            errorMessage = LAATodayPaymentsCopy.errorMessage(
                error,
                fallback: LAATodayPaymentsCopy.saveFailed(language: AppLanguage.current),
                language: AppLanguage.current
            )
            return false
        }
    }

    func updatePayment(id: String, payload: LAAPaymentPatchPayload, bridge: LAABridgeSession) async -> Bool {
        guard bridge.status == .paired else { return false }
        isMutating = true
        errorMessage = nil
        defer { isMutating = false }
        do {
            let body = try JSONEncoder().encode(payload)
            let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
            let result: LAABridgeResponse<LAARecurringPayment> = try await bridge.request(
                method: "PATCH",
                path: "/v1/payments/\(encoded)",
                jsonBody: body
            )
            if let idx = items.firstIndex(where: { $0.id == id }) {
                items[idx] = result.data
            }
            if let paid = payload.paid, let month = payload.month {
                paidOverrides["\(id)|\(month)"] = paid
            }
            invalidateProjectionCache()
            saveLocal()
            return true
        } catch {
            errorMessage = LAATodayPaymentsCopy.errorMessage(
                error,
                fallback: LAATodayPaymentsCopy.updateFailed(language: AppLanguage.current),
                language: AppLanguage.current
            )
            return false
        }
    }

    func togglePaid(occurrence: LAAPaymentOccurrence, bridge: LAABridgeSession) async {
        guard bridge.status == .paired else { return }
        let nextPaid = !occurrence.isPaid
        let monthKey = LAATodayPaymentsEngine.monthKey(year: occurrence.year, month: occurrence.month)
        let overrideKey = "\(occurrence.payment.id)|\(monthKey)"
        let previous = paidOverrides[overrideKey]
        paidOverrides[overrideKey] = nextPaid
        invalidateProjectionCache()
        do {
            let payload = LAAPaymentPatchPayload(month: monthKey, paid: nextPaid)
            let body = try JSONEncoder().encode(payload)
            let encoded = occurrence.payment.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? occurrence.payment.id
            let _: LAABridgeResponse<LAAPaymentPaidResponse> = try await bridge.request(
                method: "PATCH",
                path: "/v1/payments/\(encoded)",
                jsonBody: body
            )
            saveLocal()
        } catch {
            if let previous {
                paidOverrides[overrideKey] = previous
            } else {
                paidOverrides.removeValue(forKey: overrideKey)
            }
            invalidateProjectionCache()
            errorMessage = LAATodayPaymentsCopy.errorMessage(
                error,
                fallback: LAATodayPaymentsCopy.statusUpdateFailed(language: AppLanguage.current),
                language: AppLanguage.current
            )
        }
    }

    func deletePayment(id: String, bridge: LAABridgeSession) async -> Bool {
        guard bridge.status == .paired else { return false }
        isMutating = true
        errorMessage = nil
        defer { isMutating = false }
        do {
            let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
            let _: LAABridgeResponse<LAAPaymentDeleteResponse> = try await bridge.request(
                method: "DELETE",
                path: "/v1/payments/\(encoded)"
            )
            items.removeAll { $0.id == id }
            paidOverrides = paidOverrides.filter { !$0.key.hasPrefix("\(id)|") }
            invalidateProjectionCache()
            saveLocal()
            return true
        } catch {
            errorMessage = LAATodayPaymentsCopy.errorMessage(
                error,
                fallback: LAATodayPaymentsCopy.deleteFailed(language: AppLanguage.current),
                language: AppLanguage.current
            )
            return false
        }
    }

    func reset() {
        loadsStarted += 1
        cacheKey = nil
        lastFetchedAt = nil
        lastFetchedRevision = nil
        items = []
        paidOverrides = [:]
        ratesDate = nil
        ledgerError = nil
        isLoading = false
        isMutating = false
        errorMessage = nil
        invalidateProjectionCache()
    }

    #if DEBUG
    func setForTesting(
        items: [LAARecurringPayment],
        paidOverrides: [String: Bool] = [:],
        year: Int? = nil,
        month: Int? = nil,
        selectedDay: Int? = nil,
        isDayPanelOpen: Bool = false
    ) {
        self.items = items
        self.paidOverrides = paidOverrides
        if let year { self.displayYear = year }
        if let month { self.displayMonth = month }
        if let selectedDay { self.selectedDay = selectedDay }
        self.isDayPanelOpen = isDayPanelOpen
        invalidateProjectionCache()
    }

    /// Rich sample recurring payments for DEBUG-only UI tests and snapshot captures (`-LAA_UI_TEST_TODAY_FIXTURE`).
    /// Never compiled into Release binaries.
    static func debugFixture(today: Date? = nil) -> LAATodayPaymentsStore {
        let anchorDate: Date = today ?? {
            var comps = DateComponents()
            comps.calendar = LAATodayPaymentsEngine.calendar
            comps.timeZone = TimeZone(identifier: "Asia/Tokyo")
            comps.year = 2026
            comps.month = 12
            comps.day = 17
            comps.hour = 9
            return comps.date ?? Date()
        }()
        let store = LAATodayPaymentsStore(todayProvider: { anchorDate })
        let items: [LAARecurringPayment] = [
            LAARecurringPayment(
                id: "pay_x_fixture", source: .personal, editable: true,
                name: "X Premium", plan: "Plus", category: "media", iconKey: "x",
                amount: 980, currency: "JPY", billingYen: 980, monthlyYen: 980,
                cadence: "monthly", billingDay: 4, billingMonth: nil,
                nextDate: nil, status: "active", note: "", attention: []
            ),
            LAARecurringPayment(
                id: "contract:cloudflare:laa-inc-registrar", source: .ledger, editable: false,
                name: "Cloudflare Registrar", plan: ".com", category: "cloud", iconKey: "cloudflare",
                amount: 5.16, currency: "USD", billingYen: 800, monthlyYen: 800,
                cadence: "monthly", billingDay: 11, billingMonth: nil,
                nextDate: nil, status: "active", note: "", attention: []
            ),
            LAARecurringPayment(
                id: "pay_yt_fixture", source: .personal, editable: true,
                name: "YouTube Premium", plan: "Personal", category: "media", iconKey: "youtube",
                amount: 1280, currency: "JPY", billingYen: 1280, monthlyYen: 1280,
                cadence: "monthly", billingDay: 11, billingMonth: nil,
                nextDate: nil, status: "active", note: "", attention: []
            ),
            LAARecurringPayment(
                id: "contract:onepassword", source: .ledger, editable: false,
                name: "1Password", plan: "Teams", category: "productivity", iconKey: "onepassword",
                amount: 3.40, currency: "USD", billingYen: 528, monthlyYen: 528,
                cadence: "monthly", billingDay: 11, billingMonth: nil,
                nextDate: nil, status: "active", note: "", attention: []
            ),
            LAARecurringPayment(
                id: "contract:claude-subscription", source: .ledger, editable: false,
                name: "Claude（Ultra）", plan: "Max 20x", category: "ai", iconKey: "claude",
                amount: 220, currency: "USD", billingYen: 34100, monthlyYen: 34100,
                cadence: "monthly", billingDay: 18, billingMonth: nil,
                nextDate: nil, status: "active", note: "", attention: []
            ),
            LAARecurringPayment(
                id: "contract:github", source: .ledger, editable: false,
                name: "GitHub", plan: "Team", category: "dev", iconKey: "github",
                amount: 19, currency: "USD", billingYen: 2945, monthlyYen: 2945,
                cadence: "monthly", billingDay: 21, billingMonth: nil,
                nextDate: nil, status: "active", note: "", attention: []
            ),
            LAARecurringPayment(
                id: "contract:chatgpt", source: .ledger, editable: false,
                name: "ChatGPT", plan: "Pro", category: "ai", iconKey: "chatgpt",
                amount: 20, currency: "USD", billingYen: 3100, monthlyYen: 3100,
                cadence: "monthly", billingDay: 21, billingMonth: nil,
                nextDate: nil, status: "active", note: "", attention: []
            ),
            LAARecurringPayment(
                id: "contract:google-ai-ultra", source: .ledger, editable: false,
                name: "Google AI Ultra", plan: "30 TB", category: "ai", iconKey: "google",
                amount: 32000, currency: "JPY", billingYen: 32000, monthlyYen: 32000,
                cadence: "monthly", billingDay: 24, billingMonth: nil,
                nextDate: nil, status: "active", note: "", attention: []
            ),
            LAARecurringPayment(
                id: "contract:softbank", source: .ledger, editable: false,
                name: "ソフトバンク", plan: "通信プラン", category: "telecom", iconKey: "softbank",
                amount: 10000, currency: "JPY", billingYen: 10000, monthlyYen: 10000,
                cadence: "monthly", billingDay: 28, billingMonth: nil,
                nextDate: nil, status: "active", note: "", attention: []
            ),
        ]
        store.setForTesting(items: items, paidOverrides: [:], year: 2026, month: 12, selectedDay: 17, isDayPanelOpen: false)
        return store
    }
    #endif
}

// MARK: - Today › 支払い Main View

enum LAATodayPaymentsCopy {
    private static func isJapanese(_ language: AppLanguage) -> Bool {
        LAATodayMonthAccessibility.effectiveLocale(for: language).language.languageCode?.identifier == "ja"
    }

    static func pairingBanner(language: AppLanguage = AppLanguage.current) -> String {
        isJapanese(language)
            ? "Macへ接続すると会社台帳と個人の定期支払いを同期します。"
            : "Connect to Mac to sync company ledger and personal recurring payments."
    }

    static func noPaymentsForDay(language: AppLanguage = AppLanguage.current) -> String {
        isJapanese(language) ? "この日の定期支払いはありません。" : "No recurring payments on this day."
    }

    static func noPaymentsForMonth(language: AppLanguage = AppLanguage.current) -> String {
        isJapanese(language)
            ? "この月に予定された定期支払いはありません。"
            : "No recurring payments scheduled this month."
    }

    static func desktopEmptyDetail(language: AppLanguage = AppLanguage.current) -> String {
        isJapanese(language)
            ? "左のカレンダーまたは一覧から定期支払いを選ぶと詳細を表示します。"
            : "Select a recurring payment from the calendar or list to view details."
    }

    static func deleteConfirmTitle(name: String, language: AppLanguage = AppLanguage.current) -> String {
        isJapanese(language) ? "「\(name)」を削除しますか？" : "Delete “\(name)”?"
    }

    static func serviceNamePlaceholder(language: AppLanguage = AppLanguage.current) -> String {
        isJapanese(language)
            ? "サービス名（例：YouTube Premium）"
            : "Service name (e.g., YouTube Premium)"
    }

    static func planPlaceholder(language: AppLanguage = AppLanguage.current) -> String {
        isJapanese(language) ? "プラン（任意）" : "Plan (optional)"
    }

    static func ledgerReadOnlyFooter(language: AppLanguage = AppLanguage.current) -> String {
        isJapanese(language)
            ? "会社台帳（Alstroemeria）の契約です。引き落とし日・金額メモのみアプリ側で上書き記録できます。"
            : "This contract is managed in the company ledger (Alstroemeria). Only the billing day, amount, and note can be overridden here."
    }

    static func billingDayPickerLabel(_ day: Int, language: AppLanguage = AppLanguage.current) -> String {
        let locale = LAATodayMonthAccessibility.effectiveLocale(for: language)
        if locale.language.languageCode?.identifier == "ja" {
            return "\(day)日"
        }
        let formatter = NumberFormatter()
        formatter.numberStyle = .ordinal
        formatter.locale = locale
        return formatter.string(from: NSNumber(value: day)) ?? "Day \(day)"
    }

    static func notePlaceholder(language: AppLanguage = AppLanguage.current) -> String {
        isJapanese(language) ? "メモ（任意）" : "Note (optional)"
    }

    static func loadFailed(language: AppLanguage = AppLanguage.current) -> String {
        isJapanese(language) ? "定期支払いを読み込めませんでした。" : "Couldn't load recurring payments."
    }

    static func saveFailed(language: AppLanguage = AppLanguage.current) -> String {
        isJapanese(language) ? "定期支払いを保存できませんでした。" : "Couldn't save the recurring payment."
    }

    static func updateFailed(language: AppLanguage = AppLanguage.current) -> String {
        isJapanese(language) ? "定期支払いを更新できませんでした。" : "Couldn't update the recurring payment."
    }

    static func statusUpdateFailed(language: AppLanguage = AppLanguage.current) -> String {
        isJapanese(language) ? "支払い状態を更新できませんでした。" : "Couldn't update the payment status."
    }

    static func deleteFailed(language: AppLanguage = AppLanguage.current) -> String {
        isJapanese(language) ? "削除できませんでした。" : "Couldn't delete it."
    }

    static func remainingThisMonth(language: AppLanguage = AppLanguage.current) -> String {
        isJapanese(language) ? "今月の残り" : "Remaining this month"
    }

    static func dueInMonth(_ month: Int, language: AppLanguage = AppLanguage.current) -> String {
        if isJapanese(language) {
            return "\(month)月の支払い予定"
        }
        let monthName = LAATodayMonthAccessibility.monthTitle(month: month, language: language, style: .full)
        return "Due in \(monthName)"
    }

    static func paymentsInMonth(_ month: Int, language: AppLanguage = AppLanguage.current) -> String {
        if isJapanese(language) {
            return "\(month)月の支払い"
        }
        let monthName = LAATodayMonthAccessibility.monthTitle(month: month, language: language, style: .full)
        return "Payments in \(monthName)"
    }

    static func relativeDayLabel(_ kind: LAAPaymentsRelativeDay, language: AppLanguage = AppLanguage.current) -> String {
        switch kind {
        case .today:
            return isJapanese(language) ? "今日" : "Today"
        case .tomorrow:
            return isJapanese(language) ? "明日" : "Tomorrow"
        case .yesterday:
            return isJapanese(language) ? "昨日" : "Yesterday"
        }
    }

    static func errorMessage(
        _ error: Error,
        fallback: String,
        language: AppLanguage = AppLanguage.current
    ) -> String {
        if isJapanese(language) {
            return (error as? LAABridgeError)?.japaneseText ?? fallback
        }
        if let bridgeError = error as? LAABridgeError {
            return englishBridgeErrorText(bridgeError)
        }
        return fallback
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

enum LAATodayPaymentsAccessibility {
    static func countLabel(_ count: Int, language: AppLanguage = AppLanguage.current) -> String {
        AppLocalization.string("\(count) payments", language: language)
    }

    static func monthDayLabel(
        year: Int,
        month: Int,
        day: Int,
        language: AppLanguage = AppLanguage.current,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        let locale = LAATodayMonthAccessibility.effectiveLocale(for: language)
        if locale.language.languageCode?.identifier == "ja" {
            return "\(month)月\(day)日"
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        guard let date = calendar.date(from: components) else {
            return "\(month)/\(day)"
        }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        return formatter.string(from: date)
    }

    /// Monday-first short weekday labels matching `LAATodayPaymentsEngine.mondayFirstOffset` (`0 = Mon ... 6 = Sun`).
    static func weekdaySymbols(language: AppLanguage = AppLanguage.current) -> [String] {
        let sundayFirst = LAATodayMonthAccessibility.weekdaySymbols(language: language)
        guard sundayFirst.count == 7 else { return sundayFirst }
        return Array(sundayFirst[1...]) + [sundayFirst[0]]
    }

    /// Monday-first full weekday labels for VoiceOver matching `weekdaySymbols(language:)`.
    static func weekdayAccessibilitySymbols(language: AppLanguage = AppLanguage.current) -> [String] {
        let sundayFirst = LAATodayMonthAccessibility.weekdayAccessibilitySymbols(language: language)
        guard sundayFirst.count == 7 else { return sundayFirst }
        return Array(sundayFirst[1...]) + [sundayFirst[0]]
    }

    static func periodTitle(
        year: Int,
        month: Int,
        showAnnual: Bool,
        language: AppLanguage = AppLanguage.current
    ) -> String {
        if showAnnual {
            return LAATodayMonthAccessibility.yearTitle(year, language: language)
        }
        return LAATodayMonthAccessibility.monthTitle(month: month, language: language, style: .full)
    }

    static func dayLabel(
        year: Int,
        month: Int,
        day: Int,
        paymentNames: [String],
        isToday: Bool,
        language: AppLanguage = AppLanguage.current,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        let locale = LAATodayMonthAccessibility.effectiveLocale(for: language)
        let isJapanese = locale.language.languageCode?.identifier == "ja"
        let dateText = monthDayLabel(year: year, month: month, day: day, language: language, timeZone: timeZone)
        let base = isToday
            ? AppLocalization.string("\(dateText), Today", language: language)
            : dateText
        if paymentNames.isEmpty {
            let none = AppLocalization.string("No payments", language: language)
            return isJapanese ? "\(base)、\(none)" : "\(base), \(none)"
        }
        let count = countLabel(paymentNames.count, language: language)
        let names = paymentNames.joined(separator: isJapanese ? "、" : ", ")
        return isJapanese ? "\(base)、\(count)（\(names)）" : "\(base), \(count) (\(names))"
    }
}

struct LAATodayPaymentsView: View {
    @ObservedObject var store: LAATodayPaymentsStore
    let createID: Int
    let onCreateConsumed: () -> Void
    let onConnect: () -> Void
    #if DEBUG
    var debugTurn: LAAPaymentsPageTurn? = nil
    var debugLeafSummary: LAAPaymentsMonthSummary? = nil
    var debugDetailProgress: Double? = nil
    #endif

    @EnvironmentObject private var bridge: LAABridgeSession
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    @Environment(\.laaDesktop) private var desktop
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion

    @State private var showCreateSheet = false
    @State private var editingPayment: LAARecurringPayment?
    @State private var inspectedOccurrence: LAAPaymentOccurrence?
    @State private var desktopSelectedID: String?
    @State private var userClearedSelection = false
    @State private var isUserScrolling = false
    @State private var highlightedDayFromScroll: Int?
    @State private var tileLiftTask: Task<Void, Never>?
    @FocusState private var listFocused: Bool

    nonisolated static func rowScrollID(_ occurrenceID: String) -> String {
        "laa.today.payments.row.\(occurrenceID)"
    }

    /// Menu bar commands for Plan › Payments on Mac: an open editor sheet, an
    /// in-flight load, or a read-only/unpaired payload must not leave ⌘⇧N or
    /// ⌘R acting behind it.
    nonisolated static func macCommands(
        paired: Bool,
        canCreate: Bool,
        loading: Bool,
        modalPresented: Bool = false,
        create: @escaping () -> Void,
        reload: @escaping () -> Void
    ) -> LAAMacSectionCommands {
        LAAMacSectionCommands(
            newTitle: LAACopy.Today.addPayment,
            newShortcut: "n",
            newModifiers: [.command, .shift],
            canCreate: paired && canCreate && !loading && !modalPresented,
            create: create,
            canReload: paired && !loading && !modalPresented,
            reload: reload
        )
    }

    var body: some View {
        let summary = store.summary
        let annualTotals: [LAAPaymentsYearMonthTotal] = store.showAnnualOverview ? store.annualTotals : []
        let occurrenceIDs = summary.occurrences.map(\.id)
        let preferredID = store.selectedDay.flatMap { summary.scheduledByDay[$0]?.first?.id }

        Group {
            if desktop {
                LAAMacListDetail(listWidth: 460) {
                    ScrollViewReader { scrollProxy in
                        ScrollView(.vertical) {
                            mainColumn(summary: summary, annualTotals: annualTotals)
                                .padding(.horizontal, LAASpacing.horizontal)
                                .padding(.vertical, LAASpace.s16)
                        }
                        .onChange(of: desktopSelectedID) { _, id in
                            guard let id else { return }
                            let still = reduceMotion || forceReduceMotion
                            withAnimation(LAAGlassMotion.spring(.snappy, reduceMotion: still)) {
                                scrollProxy.scrollTo(Self.rowScrollID(id))
                            }
                        }
                    }
                    .background(LAAColor.background)
                    .accessibilityIdentifier("laa.today.payments.desktop.list")
                    .focusable()
                    .focusEffectDisabled()
                    .focused($listFocused)
                    .onAppear { listFocused = true }
                    .onKeyPress(.upArrow) {
                        stepDesktopSelection(by: -1, occurrences: summary.occurrences)
                    }
                    .onKeyPress(.downArrow) {
                        stepDesktopSelection(by: 1, occurrences: summary.occurrences)
                    }
                    .onKeyPress(.return) {
                        guard let next = LAATodaySubtabDesktopSelection.returnSelection(
                            current: desktopSelectedID,
                            preferredID: preferredID,
                            navigableIDs: occurrenceIDs
                        ) else { return .ignored }
                        selectDesktopOccurrence(id: next, occurrences: summary.occurrences)
                        return .handled
                    }
                    .laaMacSectionCommands(Self.macCommands(
                        paired: bridge.status == .paired,
                        canCreate: store.canCreate,
                        loading: store.isLoading,
                        modalPresented: showCreateSheet || editingPayment != nil,
                        create: { showCreateSheet = true },
                        reload: { Task { await store.refresh(bridge: bridge, force: true) } }
                    ))
                } detail: {
                    desktopDetailPane(summary: summary)
                }
                .onKeyPress(.escape) {
                    guard desktopSelectedID != nil else { return .ignored }
                    userClearedSelection = true
                    desktopSelectedID = nil
                    return .handled
                }
            } else {
                phoneScrollColumn(summary: summary, annualTotals: annualTotals)
            }
        }
        .onDisappear {
            tileLiftTask?.cancel()
        }
        .onChange(of: occurrenceIDs, initial: true) { _, ids in
            guard desktop else { return }
            let reconciled = LAATodaySubtabDesktopSelection.reconcile(
                current: desktopSelectedID,
                availableIDs: ids,
                preferredID: preferredID,
                navigableIDs: ids,
                userCleared: userClearedSelection
            )
            if desktopSelectedID != reconciled {
                desktopSelectedID = reconciled
            }
        }
        .onChange(of: createID) { _, value in
            guard value > 0 else { return }
            onCreateConsumed()
            showCreateSheet = true
        }
        .sheet(isPresented: $showCreateSheet) {
            LAATodayPaymentEditorSheet(
                existing: nil,
                defaultDay: store.selectedDay,
                defaultMonth: store.displayMonth
            ) { payload in
                await store.createPayment(payload, bridge: bridge)
            } onPatch: { _, _ in
                false
            }
            .laaSheetSize(.form)
        }
        .sheet(item: $editingPayment) { payment in
            LAATodayPaymentEditorSheet(
                existing: payment,
                defaultDay: payment.billingDay ?? store.selectedDay,
                defaultMonth: payment.billingMonth ?? store.displayMonth
            ) { _ in
                false
            } onPatch: { id, patch in
                await store.updatePayment(id: id, payload: patch, bridge: bridge)
            }
            .laaSheetSize(.form)
        }
        .laaPhoneDetail(desktop: desktop, item: $inspectedOccurrence) { occurrence in
            LAATodayPaymentDetailSheet(
                occurrence: occurrence,
                onTogglePaid: {
                    Task {
                        await store.togglePaid(occurrence: occurrence, bridge: bridge)
                        inspectedOccurrence = nil
                    }
                },
                onEdit: {
                    let target = occurrence.payment
                    inspectedOccurrence = nil
                    editingPayment = target
                },
                onDelete: occurrence.payment.editable ? {
                    Task {
                        let ok = await store.deletePayment(id: occurrence.payment.id, bridge: bridge)
                        if ok { inspectedOccurrence = nil }
                    }
                } : nil
            )
            .laaSheetSize(.form)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.today.payments.root")
    }

    private func stepDesktopSelection(by delta: Int, occurrences: [LAAPaymentOccurrence]) -> KeyPress.Result {
        guard let next = LAATodaySubtabDesktopSelection.step(
            current: desktopSelectedID,
            navigableIDs: occurrences.map(\.id),
            delta: delta
        ) else { return .ignored }
        selectDesktopOccurrence(id: next, occurrences: occurrences)
        return .handled
    }

    private func selectDesktopOccurrence(id: String, occurrences: [LAAPaymentOccurrence]) {
        userClearedSelection = false
        desktopSelectedID = id
        if let day = occurrences.first(where: { $0.id == id })?.day {
            store.selectedDay = day
        }
    }

    // MARK: - Primary Column (Hero Total + Spiral Pad + Pinned Editorial List)

    @ViewBuilder
    private func phoneScrollColumn(
        summary: LAAPaymentsMonthSummary,
        annualTotals: [LAAPaymentsYearMonthTotal]
    ) -> some View {
        let baseScroll = ScrollView(.vertical) {
            mainColumn(summary: summary, annualTotals: annualTotals)
                .padding(.vertical, LAASpace.s12)
        }
        .scrollIndicators(.hidden)

        if #available(iOS 18.0, macOS 15.0, *) {
            baseScroll.onScrollPhaseChange { _, phase in
                isUserScrolling = phase == .interacting || phase == .decelerating
            }
        } else {
            baseScroll
        }
    }

    private func mainColumn(
        summary: LAAPaymentsMonthSummary,
        annualTotals: [LAAPaymentsYearMonthTotal]
    ) -> some View {
        let still = reduceMotion || forceReduceMotion
        let groups = LAAPaymentsCalendarGrid.groupAndSort(
            occurrences: summary.occurrences,
            sort: store.sortMode,
            filter: store.sourceFilter
        )
        let listTitle = groups.primaryIsPaidOnly ? LAACopy.Today.paid : LAACopy.Today.upcoming

        return LazyVStack(alignment: .leading, spacing: LAASpace.s24, pinnedViews: [.sectionHeaders]) {
            VStack(alignment: .leading, spacing: LAASpace.s16) {
                if bridge.status != .paired {
                    pairingBanner
                }

                if let error = store.errorMessage {
                    Text(verbatim: error)
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.attention)
                        .accessibilityIdentifier("laa.today.payments.error")
                }

                // Hero sits above the pad (.zIndex(2)) so turning calendar leaves pass cleanly behind
                // the static, immediately legible amount without obscuring figures.
                LAAPaymentsHero(
                    summary: summary,
                    annualTotals: annualTotals,
                    showAnnual: store.showAnnualOverview,
                    today: store.currentTodayDate,
                    language: appLanguage.selection,
                    onToggleAnnual: {
                        LAAGlassMotion.perform(.bar, reduceMotion: still) {
                            store.showAnnualOverview.toggle()
                        }
                    }
                )
                .zIndex(2)

                let annualSum = store.showAnnualOverview
                    ? annualTotals.reduce(0) { $0 + $1.totalYen }
                    : nil
                LAATodayRuledMetricsRow(
                    metrics: LAATodayExecutionFlowModel.paymentsMetrics(
                        summary: summary,
                        annualSum: annualSum,
                        showAnnual: store.showAnnualOverview
                    ),
                    identifier: "laa.today.payments.metrics"
                )

                calendarPad(summary: summary, annualTotals: annualTotals)
                    .zIndex(1)
            }

            Section {
                listSectionContent(summary: summary, groups: groups)
            } header: {
                LAAPaymentsListHeader(
                    title: listTitle,
                    unconfirmedCount: summary.unconfirmedCount,
                    sortMode: $store.sortMode,
                    sourceFilter: $store.sourceFilter,
                    desktop: desktop,
                    language: appLanguage.selection
                )
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("laa.today.payments.monthlyList")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func calendarPad(
        summary: LAAPaymentsMonthSummary,
        annualTotals: [LAAPaymentsYearMonthTotal]
    ) -> some View {
        #if DEBUG
        return LAAPaymentsPad(
            store: store,
            summary: summary,
            annualTotals: annualTotals,
            highlightedDayFromScroll: highlightedDayFromScroll,
            desktopSelectedID: desktopSelectedID,
            language: appLanguage.selection,
            onSelectOccurrence: selectOccurrence,
            onAddForDay: { showCreateSheet = true },
            debugTurn: debugTurn,
            debugLeafSummary: debugLeafSummary,
            debugDetailProgress: debugDetailProgress
        )
        #else
        return LAAPaymentsPad(
            store: store,
            summary: summary,
            annualTotals: annualTotals,
            highlightedDayFromScroll: highlightedDayFromScroll,
            desktopSelectedID: desktopSelectedID,
            language: appLanguage.selection,
            onSelectOccurrence: selectOccurrence,
            onAddForDay: { showCreateSheet = true }
        )
        #endif
    }

    @ViewBuilder
    private func listSectionContent(
        summary: LAAPaymentsMonthSummary,
        groups: LAAPaymentsListGroups
    ) -> some View {
        let still = reduceMotion || forceReduceMotion
        if summary.occurrences.isEmpty {
            VStack(alignment: .leading, spacing: LAASpace.s8) {
                if store.isLoading {
                    LAALoadingDots()
                } else {
                    Text(verbatim: LAATodayPaymentsCopy.noPaymentsForMonth(language: appLanguage.selection))
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.secondaryText)
                    Button {
                        showCreateSheet = true
                    } label: {
                        Text(verbatim: LAACopy.Today.addPayment)
                    }
                    .laaButton(.secondary)
                    .accessibilityIdentifier("laa.today.payments.emptyAdd")
                }
            }
            .padding(.vertical, LAASpace.s12)
        } else if groups.isEmpty {
            Text(verbatim: LAATodayPaymentsCopy.noPaymentsForMonth(language: appLanguage.selection))
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
                .padding(.vertical, LAASpace.s12)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(groups.primary) { occ in
                    LAAPaymentsListRow(
                        occurrence: occ,
                        today: store.currentTodayDate,
                        highlighted: desktop && desktopSelectedID == occ.id,
                        desktop: desktop,
                        language: appLanguage.selection,
                        isUserScrolling: isUserScrolling,
                        onTap: { selectOccurrence(occ) },
                        onScrollEnter: triggerTileLift
                    )
                    .id(Self.rowScrollID(occ.id))
                }

                if !groups.secondaryPaid.isEmpty {
                    Text(verbatim: LAACopy.Today.paid)
                        .laaTextStyle(.secondary)
                        .fontWeight(.semibold)
                        .foregroundStyle(LAAColor.secondaryText)
                        .padding(.top, LAASpace.s16)
                        .padding(.bottom, LAASpace.s4)

                    ForEach(groups.secondaryPaid) { occ in
                        LAAPaymentsListRow(
                            occurrence: occ,
                            today: store.currentTodayDate,
                            highlighted: desktop && desktopSelectedID == occ.id,
                            desktop: desktop,
                            language: appLanguage.selection,
                            isUserScrolling: isUserScrolling,
                            onTap: { selectOccurrence(occ) },
                            onScrollEnter: triggerTileLift
                        )
                        .id(Self.rowScrollID(occ.id))
                    }
                }
            }
            .animation(LAAGlassMotion.spring(.bar, reduceMotion: still), value: store.sortMode)
            .animation(LAAGlassMotion.spring(.bar, reduceMotion: still), value: store.sourceFilter)
        }
    }

    private func selectOccurrence(_ occ: LAAPaymentOccurrence) {
        if desktop {
            userClearedSelection = false
            desktopSelectedID = occ.id
        } else {
            inspectedOccurrence = occ
        }
        if let day = occ.day {
            store.selectedDay = day
        }
    }

    private func triggerTileLift(for day: Int) {
        guard !(reduceMotion || forceReduceMotion) else { return }
        tileLiftTask?.cancel()
        highlightedDayFromScroll = day
        tileLiftTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(260))
            guard !Task.isCancelled else { return }
            if highlightedDayFromScroll == day {
                highlightedDayFromScroll = nil
            }
        }
    }

    private var pairingBanner: some View {
        HStack(spacing: LAASpace.s12) {
            Text(verbatim: LAATodayPaymentsCopy.pairingBanner(language: appLanguage.selection))
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
            Spacer(minLength: LAASpace.s8)
            Button(action: onConnect) {
                Text(verbatim: LAACopy.pairingTitle)
            }
            .laaButton(.secondary)
            .accessibilityIdentifier("laa.today.payments.connect")
        }
        .padding(LAASpace.s12)
        .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous)
                .strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule)
        )
    }

    // MARK: - Desktop Detail Column

    @ViewBuilder
    private func desktopDetailPane(summary: LAAPaymentsMonthSummary) -> some View {
        let current = desktopSelectedID.flatMap { id in summary.occurrences.first { $0.id == id } }
        if let occ = current {
            ScrollView(.vertical) {
                LAATodayPaymentDetailContent(
                    occurrence: occ,
                    onTogglePaid: {
                        Task { await store.togglePaid(occurrence: occ, bridge: bridge) }
                    },
                    onEdit: {
                        editingPayment = occ.payment
                    },
                    onDelete: occ.payment.editable ? {
                        Task {
                            let ok = await store.deletePayment(id: occ.payment.id, bridge: bridge)
                            if ok {
                                userClearedSelection = false
                                desktopSelectedID = nil
                            }
                        }
                    } : nil
                )
                .frame(maxWidth: LAADesktopMetrics.documentWidth, alignment: .leading)
                .padding(LAASpace.s24)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .id(occ.id)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(LAAColor.background)
        } else {
            LAAMacEmptyDetail(
                symbol: "creditcard",
                title: LAACopy.Today.sectionPayments,
                message: LAATodayPaymentsCopy.desktopEmptyDetail(language: appLanguage.selection)
            )
            .background(LAAColor.background)
        }
    }
}

// MARK: - Official Brand Service Icon (Zero Text Monograms, fup_6da932e87865)

struct LAAPaymentServiceIcon: View {
    let iconKey: String
    let name: String
    let size: CGFloat

    var body: some View {
        let glyph = LAAPaymentGlyph.descriptor(for: iconKey, name: name)
        ZStack {
            if let assetName = glyph.assetName {
                Image(assetName)
                    .resizable()
                    .renderingMode(.original)
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size * 0.86, height: size * 0.86)
            } else {
                LAASymbol(glyph.symbol)
                    .font(.system(size: max(14, size * 0.58), weight: .regular))
                    .foregroundStyle(glyph.usesAccent ? LAAColor.link : LAAColor.secondaryText)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - Payment Detail Sheet & Content

private struct LAATodayPaymentDetailSheet: View {
    let occurrence: LAAPaymentOccurrence
    let onTogglePaid: () -> Void
    let onEdit: () -> Void
    let onDelete: (() -> Void)?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LAATodayPaymentDetailContent(
                    occurrence: occurrence,
                    onTogglePaid: onTogglePaid,
                    onEdit: onEdit,
                    onDelete: onDelete
                )
                .padding(LAASpace.s16)
            }
            .scrollIndicators(.hidden)
            .background(LAAColor.background.ignoresSafeArea())
            .navigationTitle(Text(verbatim: occurrence.payment.name))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String("Done")) { dismiss() }
                        .accessibilityIdentifier("laa.today.payments.detail.done")
                }
            }
        }
    }
}

private struct LAATodayPaymentDetailContent: View {
    @Environment(\.laaDesktop) private var desktop
    let occurrence: LAAPaymentOccurrence
    let onTogglePaid: () -> Void
    let onEdit: () -> Void
    let onDelete: (() -> Void)?
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    @State private var confirmDelete = false

    var body: some View {
        let item = occurrence.payment
        VStack(alignment: .leading, spacing: LAASpace.s16) {
            HStack(spacing: LAASpace.s12) {
                LAAPaymentServiceIcon(iconKey: item.iconKey, name: item.name, size: 36)
                    .frame(width: 48, height: 48)
                    .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: LAARadius.medium, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: LAARadius.medium, style: .continuous)
                            .strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule)
                    )
                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    Text(verbatim: item.name)
                        .laaTextStyle(.heading)
                        .foregroundStyle(LAAColor.text)
                    if !item.plan.isEmpty {
                        Text(verbatim: item.plan)
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.secondaryText)
                    }
                }
                Spacer(minLength: 0)
            }

            VStack(spacing: 0) {
                detailRow(label: LAACopy.Today.amount, value: occurrence.amountYen.map(LAATodayPaymentsEngine.formatYen) ?? LAACopy.Today.unconfirmed)
                if let orig = LAATodayPaymentsEngine.formatOriginalCurrency(amount: item.amount, currency: item.parsedCurrency) {
                    detailRow(label: LAACopy.Today.originalAmount, value: orig)
                }
                if let monthly = item.monthlyYen, item.parsedCadence != .monthly {
                    detailRow(label: LAACopy.Today.monthlyEquivalent, value: LAATodayPaymentsEngine.formatYen(monthly))
                }
                detailRow(label: LAACopy.Today.cycle, value: item.parsedCadence.title)
                detailRow(
                    label: LAACopy.Today.billingDay,
                    value: occurrence.day.map {
                        LAATodayPaymentsAccessibility.monthDayLabel(
                            year: occurrence.year,
                            month: occurrence.month,
                            day: $0,
                            language: appLanguage.selection,
                            timeZone: LAATodayPaymentsEngine.calendar.timeZone
                        )
                    } ?? LAACopy.Today.notSet
                )
                detailRow(label: LAACopy.Today.category, value: "\(item.source.title) · \(item.parsedCategory.title)")
                detailRow(label: LAACopy.Today.status, value: occurrence.isPaid ? "● \(LAACopy.Today.paid)" : "○ \(LAACopy.Today.upcoming)")
                if !item.note.isEmpty {
                    detailRow(label: LAACopy.Today.note, value: item.note)
                }
            }

            if !item.attention.isEmpty {
                Text(verbatim: "▲ \(item.attention.joined(separator: " / "))")
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.attention)
            }

            HStack(spacing: LAASpace.s12) {
                Button(action: onTogglePaid) {
                    Text(verbatim: occurrence.isPaid ? LAACopy.Today.markUpcoming : LAACopy.Today.markPaid)
                }
                .laaButton(.primary)
                .accessibilityIdentifier("laa.today.payments.detail.togglePaid")

                Button(action: onEdit) {
                    Text(verbatim: item.editable ? LAACopy.Today.edit : LAACopy.Today.adjust)
                }
                .laaButton(.secondary)
                .accessibilityIdentifier("laa.today.payments.detail.edit")
            }

            if onDelete != nil {
                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    Text(verbatim: LAACopy.Today.delete)
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.attention)
                        .frame(minHeight: desktop ? LAACanvas.mac.touchTarget : LAASpacing.minimumTouchTarget)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("laa.today.payments.detail.delete")
                .confirmationDialog(Text(verbatim: LAATodayPaymentsCopy.deleteConfirmTitle(name: item.name, language: appLanguage.selection)), isPresented: $confirmDelete, titleVisibility: .visible) {
                    Button(String(LAACopy.Today.delete), role: .destructive) { onDelete?() }
                    Button(String(LAACopy.cancel), role: .cancel) {}
                }
            }
        }
    }

    private func detailRow(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: LAASpace.s12) {
            Text(verbatim: label)
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
            Spacer(minLength: LAASpace.s8)
            Text(verbatim: value)
                .laaTextStyle(.body)
                .monospacedDigit()
                .foregroundStyle(LAAColor.text)
                .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, LAASpace.s8)
        .frame(minHeight: LAASpacing.minimumRowHeight)
        .overlay(alignment: .bottom) { Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule) }
    }
}

// MARK: - Create / Edit Payment Sheet

private struct LAATodayPaymentEditorSheet: View {
    @Environment(\.laaDesktop) private var desktop
    let existing: LAARecurringPayment?
    let onCreate: (LAAPaymentCreatePayload) async -> Bool
    let onPatch: (String, LAAPaymentPatchPayload) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    @State private var name: String
    @State private var plan: String
    @State private var amountText: String
    @State private var currency: LAAPaymentCurrency
    @State private var cadence: LAAPaymentCadence
    @State private var billingDay: Int
    @State private var hasBillingDay: Bool
    @State private var billingMonth: Int
    @State private var category: LAAPaymentCategory
    @State private var iconKey: String
    @State private var note: String
    @State private var saving = false

    private var isLedger: Bool { existing?.source == .ledger }

    init(
        existing: LAARecurringPayment?,
        defaultDay: Int?,
        defaultMonth: Int,
        onCreate: @escaping (LAAPaymentCreatePayload) async -> Bool,
        onPatch: @escaping (String, LAAPaymentPatchPayload) async -> Bool
    ) {
        self.existing = existing
        self.onCreate = onCreate
        self.onPatch = onPatch
        _name = State(initialValue: existing?.name ?? "")
        _plan = State(initialValue: existing?.plan ?? "")
        if let amt = existing?.amount {
            _amountText = State(initialValue: amt.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(amt)) : String(amt))
        } else {
            _amountText = State(initialValue: "")
        }
        _currency = State(initialValue: existing?.parsedCurrency ?? .jpy)
        _cadence = State(initialValue: existing?.parsedCadence ?? .monthly)
        _billingDay = State(initialValue: existing?.billingDay ?? defaultDay ?? 1)
        _hasBillingDay = State(initialValue: existing?.billingDay != nil || existing == nil)
        _billingMonth = State(initialValue: existing?.billingMonth ?? defaultMonth)
        _category = State(initialValue: existing?.parsedCategory ?? .other)
        _iconKey = State(initialValue: existing?.iconKey ?? "creditcard")
        _note = State(initialValue: existing?.note ?? "")
    }

    private var canSave: Bool {
        !saving && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                if !isLedger {
                    Section(header: Text(verbatim: LAACopy.Today.service)) {
                        TextField(String(LAATodayPaymentsCopy.serviceNamePlaceholder(language: appLanguage.selection)), text: $name)
                            .laaInputTextFont()
                            .accessibilityIdentifier("laa.today.payments.editor.name")
                        TextField(String(LAATodayPaymentsCopy.planPlaceholder(language: appLanguage.selection)), text: $plan)
                            .laaInputTextFont()
                        Picker(String(LAACopy.Today.category), selection: $category) {
                            ForEach(LAAPaymentCategory.allCases) { item in
                                Text(verbatim: item.title).tag(item)
                            }
                        }
                    }
                } else {
                    Section(footer: Text(verbatim: LAATodayPaymentsCopy.ledgerReadOnlyFooter(language: appLanguage.selection))) {
                        Text(verbatim: name).laaTextStyle(.body).fontWeight(.semibold)
                    }
                }

                Section(header: Text(verbatim: "\(LAACopy.Today.amount) & \(LAACopy.Today.cycle)")) {
                    HStack {
                        TextField(String(LAACopy.Today.amount), text: $amountText)
                            .laaInputTextFont()
                            .keyboardType(.decimalPad)
                            .accessibilityIdentifier("laa.today.payments.editor.amount")
                        Picker(String(LAACopy.Today.currency), selection: $currency) {
                            ForEach(LAAPaymentCurrency.allCases) { cur in
                                Text(verbatim: cur.rawValue).tag(cur)
                            }
                        }
                        .labelsHidden()
                    }
                    if !isLedger {
                        Picker(String(LAACopy.Today.cycle), selection: $cadence) {
                            ForEach(LAAPaymentCadence.allCases) { item in
                                Text(verbatim: item.title).tag(item)
                            }
                        }
                    }
                    Toggle(String(LAACopy.Today.billingDay), isOn: $hasBillingDay)
                        .toggleStyle(.laaLiquidGlass)
                    if hasBillingDay {
                        Picker(String(LAACopy.Today.billingDay), selection: $billingDay) {
                            ForEach(1...31, id: \.self) { day in
                                Text(verbatim: LAATodayPaymentsCopy.billingDayPickerLabel(day, language: appLanguage.selection)).tag(day)
                            }
                        }
                    }
                    if cadence == .yearly || cadence == .quarterly {
                        Picker(String(LAACopy.Today.billingMonth), selection: $billingMonth) {
                            ForEach(1...12, id: \.self) { m in
                                Text(verbatim: LAATodayMonthAccessibility.monthTitle(
                                    month: m,
                                    language: appLanguage.selection,
                                    style: .abbreviated
                                )).tag(m)
                            }
                        }
                    }
                }

                Section(header: Text(verbatim: LAACopy.Today.icon)) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: LAASpace.s8) {
                            ForEach(LAAPaymentGlyph.selectableKeys, id: \.self) { key in
                                Button {
                                    iconKey = key
                                } label: {
                                    LAAPaymentServiceIcon(iconKey: key, name: name, size: 28)
                                        .frame(width: desktop ? LAACanvas.mac.touchTarget : LAASpacing.minimumTouchTarget, height: desktop ? LAACanvas.mac.touchTarget : LAASpacing.minimumTouchTarget)
                                        .background(
                                            iconKey == key ? LAAColor.selectionFill : LAAColor.subtleSurface,
                                            in: RoundedRectangle(cornerRadius: LAARadius.medium, style: .continuous)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: LAARadius.medium, style: .continuous)
                                                .strokeBorder(iconKey == key ? LAAColor.link : LAAColor.separator, lineWidth: LAAStroke.rule)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, LAASpace.s4)
                    }
                }

                Section(header: Text(verbatim: LAACopy.Today.note)) {
                    TextField(String(LAATodayPaymentsCopy.notePlaceholder(language: appLanguage.selection)), text: $note)
                        .laaInputTextFont()
                }
            }
            .scrollIndicators(.hidden)
            .scrollContentBackground(.hidden)
            .background(LAAColor.background)
            .navigationTitle(Text(verbatim: existing == nil ? LAACopy.Today.addPayment : "Edit Payment"))
            .navigationBarTitleDisplayMode(.inline)
            .tint(LAAColor.link)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String("Cancel")) { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String("Save")) {
                        Task { await submit() }
                    }
                    .disabled(!canSave)
                    .accessibilityIdentifier("laa.today.payments.editor.save")
                }
            }
        }
    }

    @MainActor
    private func submit() async {
        saving = true
        defer { saving = false }
        let trimmedAmount = amountText.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedAmount = Double(trimmedAmount)
        let dayValue: Int? = hasBillingDay ? billingDay : nil
        let usesMonth = cadence == .yearly || cadence == .quarterly
        let monthValue: Int? = usesMonth ? billingMonth : nil
        let ok: Bool
        if let existing {
            var patch = LAAPaymentPatchPayload(
                amount: parsedAmount,
                clearAmount: trimmedAmount.isEmpty && existing.amount != nil,
                currency: currency.rawValue,
                billingDay: dayValue,
                clearBillingDay: !hasBillingDay,
                billingMonth: monthValue,
                clearBillingMonth: !usesMonth && existing.billingMonth != nil,
                category: category.rawValue,
                iconKey: iconKey,
                note: note.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            if existing.editable {
                patch.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                patch.plan = plan.trimmingCharacters(in: .whitespacesAndNewlines)
                patch.cadence = cadence.rawValue
            }
            ok = await onPatch(existing.id, patch)
        } else {
            let payload = LAAPaymentCreatePayload(
                name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                plan: plan.trimmingCharacters(in: .whitespacesAndNewlines),
                amount: parsedAmount,
                currency: currency.rawValue,
                cadence: cadence.rawValue,
                billingDay: dayValue,
                billingMonth: monthValue,
                category: category.rawValue,
                iconKey: iconKey,
                note: note.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            ok = await onCreate(payload)
        }
        if ok { dismiss() }
    }
}
#endif
