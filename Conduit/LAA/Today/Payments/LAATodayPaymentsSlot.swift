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
    @Published var showAnnualOverview = false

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

    var isCurrentMonth: Bool {
        let ym = LAATodayPaymentsEngine.yearMonth(from: todayProvider())
        return ym.year == displayYear && ym.month == displayMonth
    }

    func moveMonth(by delta: Int) {
        let next = LAATodayPaymentsEngine.shiftMonth(year: displayYear, month: displayMonth, by: delta)
        displayYear = next.year
        displayMonth = next.month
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
    func setForTesting(items: [LAARecurringPayment], paidOverrides: [String: Bool] = [:], year: Int? = nil, month: Int? = nil, selectedDay: Int? = nil) {
        self.items = items
        self.paidOverrides = paidOverrides
        if let year { self.displayYear = year }
        if let month { self.displayMonth = month }
        if let selectedDay { self.selectedDay = selectedDay }
        invalidateProjectionCache()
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

    @EnvironmentObject private var bridge: LAABridgeSession
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    @Environment(\.laaDesktop) private var desktop
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @ScaledMetric(relativeTo: .title2) private var heroTotalSize: CGFloat = 32
    @ScaledMetric(relativeTo: .title3) private var monthTitleSize: CGFloat = 22

    @State private var showCreateSheet = false
    @State private var editingPayment: LAARecurringPayment?
    @State private var inspectedOccurrence: LAAPaymentOccurrence?
    @State private var desktopSelectedID: String?
    @State private var userClearedSelection = false
    @FocusState private var listFocused: Bool

    private let gridColumns = Array(repeating: GridItem(.flexible(), spacing: LAASpace.s8), count: 7)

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
                ScrollView(.vertical) {
                    mainColumn(summary: summary, annualTotals: annualTotals)
                        .padding(.vertical, LAASpace.s12)
                }
                .scrollIndicators(.hidden)
            }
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

    // MARK: - Primary Column (Hero Total + Icon Calendar + Selected Day + Default Monthly List)

    private func mainColumn(
        summary: LAAPaymentsMonthSummary,
        annualTotals: [LAAPaymentsYearMonthTotal]
    ) -> some View {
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

            monthHeaderAndTotals(summary: summary, annualTotals: annualTotals)

            if store.showAnnualOverview {
                annualOverviewCard(months: annualTotals)
            } else {
                iconCalendarCard(summary: summary)
                selectedDaySection(summary: summary)
            }

            monthlySummaryList(summary: summary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

    private func monthHeaderAndTotals(
        summary: LAAPaymentsMonthSummary,
        annualTotals: [LAAPaymentsYearMonthTotal]
    ) -> some View {
        VStack(alignment: .leading, spacing: LAASpace.s12) {
            HStack(alignment: .center, spacing: LAASpace.s8) {
                HStack(spacing: LAASpace.s4) {
                    Text(verbatim: LAATodayPaymentsAccessibility.periodTitle(
                        year: store.displayYear,
                        month: store.displayMonth,
                        showAnnual: store.showAnnualOverview,
                        language: appLanguage.selection
                    ))
                        .font(LAAType.display(desktop ? monthTitleSize * LAAType.platformScale : monthTitleSize))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(LAAColor.text)
                        .accessibilityIdentifier("laa.today.payments.monthTitle")
                    if !store.showAnnualOverview {
                        Text(verbatim: "\(store.displayYear)")
                            .laaTextStyle(.secondary)
                            .monospacedDigit()
                            .foregroundStyle(LAAColor.secondaryText)
                    }
                }

                Spacer(minLength: LAASpace.s8)

                if !store.isCurrentMonth {
                    Button {
                        store.jumpToToday()
                    } label: {
                        Text(verbatim: LAACopy.Today.thisMonth)
                            .laaTextStyle(.note)
                            .fontWeight(.semibold)
                            .foregroundStyle(LAAColor.link)
                            .padding(.horizontal, LAASpace.s8)
                            .frame(minHeight: desktop ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("laa.today.payments.today")
                }

                HStack(spacing: LAASpace.s4) {
                    Button {
                        if store.showAnnualOverview {
                            store.displayYear -= 1
                        } else {
                            store.moveMonth(by: -1)
                        }
                    } label: {
                        Image(systemName: "arrow.left")
                            .renderingMode(.template)
                            .resizable()
                            .scaledToFit()
                            .fontWeight(.regular)
                            .frame(width: LAAIconSize.inline * LAAType.platformScale,
                                   height: LAAIconSize.inline * LAAType.platformScale)
                            .foregroundStyle(LAAColor.text)
                            .frame(minWidth: desktop ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea,
                                   minHeight: desktop ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: AppLocalization.string("Previous", language: appLanguage.selection)))
                    .accessibilityIdentifier("laa.today.payments.prev")

                    Button {
                        if store.showAnnualOverview {
                            store.displayYear += 1
                        } else {
                            store.moveMonth(by: 1)
                        }
                    } label: {
                        Image(systemName: "arrow.right")
                            .renderingMode(.template)
                            .resizable()
                            .scaledToFit()
                            .fontWeight(.regular)
                            .frame(width: LAAIconSize.inline * LAAType.platformScale,
                                   height: LAAIconSize.inline * LAAType.platformScale)
                            .foregroundStyle(LAAColor.text)
                            .frame(minWidth: desktop ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea,
                                   minHeight: desktop ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: AppLocalization.string("Next", language: appLanguage.selection)))
                    .accessibilityIdentifier("laa.today.payments.next")
                }

                Button {
                    let still = reduceMotion || forceReduceMotion
                    if still {
                        store.showAnnualOverview.toggle()
                    } else {
                        withAnimation(LAAGlassMotion.spring(.bar, reduceMotion: still)) {
                            store.showAnnualOverview.toggle()
                        }
                    }
                } label: {
                    Text(verbatim: store.showAnnualOverview ? LAACopy.Today.monthLabel : LAACopy.Today.yearLabel)
                        .laaTextStyle(.secondary)
                        .fontWeight(.semibold)
                        .foregroundStyle(store.showAnnualOverview ? LAAColor.filledButtonText : LAAColor.text)
                        .padding(.horizontal, LAASpace.s12)
                        .frame(minWidth: desktop ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea,
                               minHeight: desktop ? LAAControl.Mac.secondary.height : 32)
                        .background(
                            store.showAnnualOverview ? LAAColor.link : LAAColor.subtleSurface,
                            in: RoundedRectangle(cornerRadius: LAARadius.medium, style: .continuous)
                        )
                        .frame(minHeight: desktop ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: store.showAnnualOverview ? LAACopy.Today.monthLabel : LAACopy.Today.yearLabel))
                .accessibilityIdentifier("laa.today.payments.periodToggle")
            }

            // Hero summary row (mirrors screenshot: count, large total on left, upcoming/paid on right)
            let annualSum = store.showAnnualOverview ? annualTotals.reduce(0) { $0 + $1.totalYen } : 0
            HStack(alignment: .firstTextBaseline, spacing: LAASpace.s12) {
                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    Text(verbatim: store.showAnnualOverview ? LAACopy.Today.annualTotal : LAATodayPaymentsAccessibility.countLabel(summary.itemCount, language: appLanguage.selection))
                        .laaTextStyle(.note)
                        .monospacedDigit()
                        .foregroundStyle(LAAColor.secondaryText)
                        .accessibilityIdentifier("laa.today.payments.count")
                    Text(verbatim: LAATodayPaymentsEngine.formatYen(store.showAnnualOverview ? annualSum : summary.totalYen))
                        .font(LAAType.display(desktop ? heroTotalSize * LAAType.platformScale : heroTotalSize))
                        .monospacedDigit()
                        .foregroundStyle(LAAColor.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .accessibilityIdentifier("laa.today.payments.monthlyTotal")
                }

                Spacer(minLength: LAASpace.s8)

                VStack(alignment: .trailing, spacing: LAASpace.s4) {
                    if store.showAnnualOverview {
                        Text(verbatim: "\(LAACopy.Today.monthlyAverage) \(LAATodayPaymentsEngine.formatYen(annualSum / 12))")
                            .laaTextStyle(.secondary)
                            .monospacedDigit()
                            .foregroundStyle(LAAColor.secondaryText)
                    } else {
                        Text(verbatim: "\(LAACopy.Today.upcoming) \(LAATodayPaymentsEngine.formatYen(summary.upcomingYen))")
                            .laaTextStyle(.secondary)
                            .monospacedDigit()
                            .foregroundStyle(LAAColor.link)
                            .accessibilityIdentifier("laa.today.payments.upcomingTotal")
                        Text(verbatim: "\(LAACopy.Today.paid) \(LAATodayPaymentsEngine.formatYen(summary.paidYen))")
                            .laaTextStyle(.note)
                            .monospacedDigit()
                            .foregroundStyle(LAAColor.secondaryText)
                            .accessibilityIdentifier("laa.today.payments.paidTotal")
                    }
                }
            }
        }
        .padding(.vertical, LAASpace.s8)
        .overlay(alignment: .bottom) { Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule) }
    }

    // MARK: - Icon Calendar Grid

    private func iconCalendarCard(summary: LAAPaymentsMonthSummary) -> some View {
        VStack(alignment: .leading, spacing: LAASpace.s12) {
            let weekdayShort = LAATodayPaymentsAccessibility.weekdaySymbols(language: appLanguage.selection)
            let weekdayFull = LAATodayPaymentsAccessibility.weekdayAccessibilitySymbols(language: appLanguage.selection)
            LazyVGrid(columns: gridColumns, spacing: LAASpace.s8) {
                ForEach(Array(weekdayShort.enumerated()), id: \.offset) { index, label in
                    Text(verbatim: label)
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.secondaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel(Text(verbatim: weekdayFull.indices.contains(index) ? weekdayFull[index] : label))
                }
            }

            LazyVGrid(columns: gridColumns, spacing: LAASpace.s8) {
                ForEach(summary.cells) { cell in
                    calendarDayCell(cell)
                }
            }
        }
        .padding(LAASpace.s12)
        .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous)
                .strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.today.payments.calendar")
    }

    @ViewBuilder
    private func calendarDayCell(_ cell: LAAPaymentsDayCell) -> some View {
        if let day = cell.day {
            let isSelected = store.selectedDay == day
            let count = cell.occurrences.count
            Button {
                let still = reduceMotion || forceReduceMotion
                if still {
                    store.selectedDay = day
                } else {
                    withAnimation(LAAGlassMotion.spring(.week, reduceMotion: still)) {
                        store.selectedDay = day
                    }
                }
                if desktop, let first = cell.occurrences.first {
                    userClearedSelection = false
                    desktopSelectedID = first.id
                }
            } label: {
                VStack(spacing: LAASpace.s4) {
                    ZStack {
                        if count > 1 {
                            // Stacked back-card peek for multi-payment days (inspired by screenshot)
                            RoundedRectangle(cornerRadius: LAARadius.medium, style: .continuous)
                                .fill(LAAColor.subtleSurface)
                                .overlay(
                                    RoundedRectangle(cornerRadius: LAARadius.medium, style: .continuous)
                                        .strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule)
                                )
                                .rotationEffect(.degrees(-6))
                                .offset(x: -2, y: -2)
                        }

                        RoundedRectangle(cornerRadius: LAARadius.medium, style: .continuous)
                            .fill(cellBackground(hasItems: count > 0, isSelected: isSelected, isToday: cell.isToday))
                            .overlay(
                                RoundedRectangle(cornerRadius: LAARadius.medium, style: .continuous)
                                    .strokeBorder(
                                        isSelected ? LAAColor.link : (count > 0 ? LAAColor.separator : Color.clear),
                                        lineWidth: isSelected ? LAAStroke.ruleStrong : LAAStroke.rule
                                    )
                            )

                        if let first = cell.occurrences.first {
                            LAAPaymentServiceIcon(
                                iconKey: first.payment.iconKey,
                                name: first.payment.name,
                                size: desktop ? 22 : 24
                            )
                            .overlay(alignment: .topTrailing) {
                                if count > 1 {
                                    LAANotificationBadge(count: count, size: .compact, separationRing: true)
                                        .offset(x: 8, y: -8)
                                }
                            }
                        } else {
                            Text(verbatim: "\(day)")
                                .laaTextStyle(.secondary)
                                .monospacedDigit()
                                .fontWeight(cell.isToday || isSelected ? .semibold : .regular)
                                .foregroundStyle(cell.isToday || isSelected ? LAAColor.link : LAAColor.secondaryText)
                        }
                    }
                    .frame(height: desktop ? 38 : 42)

                    // Crisp bottom accent bar for today / selected date (mirrors reference screenshot)
                    Rectangle()
                        .fill(isSelected ? LAAColor.link : (cell.isToday ? LAAColor.attention : Color.clear))
                        .frame(width: 16, height: 3)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: desktop ? LAACanvas.mac.touchTarget : LAASpacing.minimumTouchTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: dayAccessibilityLabel(day: day, occurrences: cell.occurrences, isToday: cell.isToday)))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityIdentifier("laa.today.payments.day.\(day)")
        } else {
            Color.clear
                .frame(height: desktop ? 44 : 48)
                .accessibilityHidden(true)
        }
    }

    private func cellBackground(hasItems: Bool, isSelected: Bool, isToday: Bool) -> Color {
        if isSelected { return LAAColor.selectionFill }
        if hasItems { return LAAColor.background }
        if isToday { return LAAColor.selectionFill.opacity(0.6) }
        return LAAColor.subtleSurface
    }

    private func dayAccessibilityLabel(day: Int, occurrences: [LAAPaymentOccurrence], isToday: Bool) -> String {
        LAATodayPaymentsAccessibility.dayLabel(
            year: store.displayYear,
            month: store.displayMonth,
            day: day,
            paymentNames: occurrences.map(\.payment.name),
            isToday: isToday,
            language: appLanguage.selection
        )
    }

    // MARK: - Selected Day Detail Section

    @ViewBuilder
    private func selectedDaySection(summary: LAAPaymentsMonthSummary) -> some View {
        if let day = store.selectedDay {
            let dayItems = summary.scheduledByDay[day] ?? []
            let dayTotal = dayItems.compactMap(\.amountYen).reduce(0, +)
            let weekday = LAATodayPaymentsEngine.weekdayLabel(year: summary.year, month: summary.month, day: day, language: appLanguage.selection)
            let dateText = LAATodayPaymentsAccessibility.monthDayLabel(
                year: summary.year,
                month: summary.month,
                day: day,
                language: appLanguage.selection,
                timeZone: LAATodayPaymentsEngine.calendar.timeZone
            )
            let isToday = summary.cells.first(where: { $0.day == day })?.isToday ?? false

            VStack(alignment: .leading, spacing: LAASpace.s8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: "\(dateText) \(weekday)" + (isToday ? " · \(LAACopy.Today.todayBadge)" : ""))
                        .laaTextStyle(.body)
                        .fontWeight(.semibold)
                        .foregroundStyle(LAAColor.text)
                        .accessibilityIdentifier("laa.today.payments.selectedDayTitle")
                    Spacer(minLength: LAASpace.s8)
                    if !dayItems.isEmpty {
                        Text(verbatim: LAATodayPaymentsEngine.formatYen(dayTotal))
                            .laaTextStyle(.secondary)
                            .monospacedDigit()
                            .fontWeight(.semibold)
                            .foregroundStyle(LAAColor.text)
                    }
                }

                if dayItems.isEmpty {
                    HStack {
                        Text(verbatim: LAATodayPaymentsCopy.noPaymentsForDay(language: appLanguage.selection))
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.secondaryText)
                        Spacer(minLength: LAASpace.s8)
                        Button {
                            showCreateSheet = true
                        } label: {
                            Text(verbatim: LAACopy.Today.add)
                                .laaTextStyle(.secondary)
                                .fontWeight(.semibold)
                                .foregroundStyle(LAAColor.link)
                                .frame(minHeight: desktop ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("laa.today.payments.dayAdd")
                    }
                    .padding(.vertical, LAASpace.s8)
                    .overlay(alignment: .bottom) { Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule) }
                } else {
                    VStack(spacing: LAASpace.s8) {
                        ForEach(dayItems) { occ in
                            paymentTicketRow(occ, highlighted: desktop && desktopSelectedID == occ.id)
                        }
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("laa.today.payments.selectedDay")
        }
    }

    // MARK: - Annual Overview Card

    private func annualOverviewCard(months: [LAAPaymentsYearMonthTotal]) -> some View {
        let maxTotal = max(months.map(\.totalYen).max() ?? 1, 1)
        return VStack(alignment: .leading, spacing: LAASpace.s8) {
            ForEach(months) { row in
                Button {
                    store.jumpToMonth(year: store.displayYear, month: row.month)
                } label: {
                    HStack(spacing: LAASpace.s12) {
                        Text(verbatim: LAATodayMonthAccessibility.monthTitle(
                            month: row.month,
                            language: appLanguage.selection,
                            style: .abbreviated
                        ))
                            .laaTextStyle(.body)
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .foregroundStyle(LAAColor.text)
                            .frame(width: 44, alignment: .leading)

                        GeometryReader { proxy in
                            let ratio = CGFloat(row.totalYen) / CGFloat(maxTotal)
                            ZStack(alignment: .leading) {
                                Rectangle()
                                    .fill(LAAColor.separator)
                                    .frame(height: LAAStroke.rule)
                                Rectangle()
                                    .fill(LAAColor.link)
                                    .frame(width: max(row.totalYen > 0 ? 4 : 0, proxy.size.width * ratio), height: 4)
                            }
                            .frame(maxHeight: .infinity, alignment: .center)
                        }
                        .frame(height: 20)

                        Text(verbatim: LAATodayPaymentsEngine.formatYen(row.totalYen))
                            .laaTextStyle(.secondary)
                            .monospacedDigit()
                            .foregroundStyle(LAAColor.text)
                            .frame(minWidth: 76, alignment: .trailing)
                    }
                    .frame(minHeight: LAASpacing.minimumRowHeight)
                    .contentShape(Rectangle())
                    .overlay(alignment: .bottom) { Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule) }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("laa.today.payments.annual.\(row.month)")
            }
        }
        .padding(.vertical, LAASpace.s8)
        .overlay(alignment: .bottom) { Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule) }
    }

    // MARK: - Default Monthly Breakdown & Full List

    private func monthlySummaryList(summary: LAAPaymentsMonthSummary) -> some View {
        VStack(alignment: .leading, spacing: LAASpace.s8) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: "\(LAACopy.Today.sectionPayments) · \(LAATodayMonthAccessibility.monthTitle(month: summary.month, language: appLanguage.selection, style: .abbreviated))")
                    .laaTextStyle(.body)
                    .fontWeight(.semibold)
                    .foregroundStyle(LAAColor.text)
                Spacer(minLength: LAASpace.s8)
                Text(verbatim: LAATodayPaymentsAccessibility.countLabel(summary.itemCount, language: appLanguage.selection))
                    .laaTextStyle(.note)
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.secondaryText)
            }

            HStack(spacing: LAASpace.s8) {
                Text(verbatim: "\(LAACopy.Today.paid) \(LAATodayPaymentsEngine.formatYen(summary.paidYen))")
                    .laaTextStyle(.note)
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.secondaryText)
                Text(verbatim: "·")
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.secondaryText)
                Text(verbatim: "\(LAACopy.Today.upcoming) \(LAATodayPaymentsEngine.formatYen(summary.upcomingYen))")
                    .laaTextStyle(.note)
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.link)
                if summary.unconfirmedCount > 0 {
                    Text(verbatim: "· ▲ \(LAACopy.Today.unconfirmed) \(summary.unconfirmedCount)")
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.attention)
                }
            }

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
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(summary.occurrences) { occ in
                        paymentTicketRow(occ, highlighted: desktop && desktopSelectedID == occ.id)
                            .id(Self.rowScrollID(occ.id))
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.today.payments.monthlyList")
    }

    private func paymentTicketRow(_ occ: LAAPaymentOccurrence, highlighted: Bool) -> some View {
        Button {
            if desktop {
                userClearedSelection = false
                desktopSelectedID = occ.id
            } else {
                inspectedOccurrence = occ
            }
            if let day = occ.day {
                store.selectedDay = day
            }
        } label: {
            HStack(spacing: LAASpace.s12) {
                LAAPaymentServiceIcon(
                    iconKey: occ.payment.iconKey,
                    name: occ.payment.name,
                    size: 26
                )
                .frame(width: 32, height: 32)

                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    HStack(spacing: LAASpace.s8) {
                        Text(verbatim: occ.payment.name)
                            .laaTextStyle(.body)
                            .fontWeight(.medium)
                            .foregroundStyle(LAAColor.text)
                            .lineLimit(1)
                        Text(verbatim: occ.payment.source.title)
                            .laaTextStyle(.note)
                            .foregroundStyle(LAAColor.secondaryText)
                    }

                    HStack(spacing: LAASpace.s8) {
                        if let day = occ.day {
                            let wd = LAATodayPaymentsEngine.weekdayLabel(year: occ.year, month: occ.month, day: day, language: appLanguage.selection)
                            let dateText = LAATodayPaymentsAccessibility.monthDayLabel(
                                year: occ.year,
                                month: occ.month,
                                day: day,
                                language: appLanguage.selection,
                                timeZone: LAATodayPaymentsEngine.calendar.timeZone
                            )
                            Text(verbatim: "\(dateText) \(wd)")
                                .laaTextStyle(.note)
                                .monospacedDigit()
                                .foregroundStyle(LAAColor.secondaryText)
                        } else {
                            Text(verbatim: LAACopy.Today.notSet)
                                .laaTextStyle(.note)
                                .foregroundStyle(LAAColor.attention)
                        }
                        Text(verbatim: occ.isPaid ? "● \(LAACopy.Today.paid)" : "○ \(LAACopy.Today.upcoming)")
                            .laaTextStyle(.note)
                            .foregroundStyle(occ.isPaid ? LAAColor.secondaryText : LAAColor.link)
                    }
                }

                Spacer(minLength: LAASpace.s8)

                VStack(alignment: .trailing, spacing: LAASpace.s4) {
                    if let yen = occ.amountYen {
                        Text(verbatim: LAATodayPaymentsEngine.formatYen(yen))
                            .laaTextStyle(.body)
                            .fontWeight(.semibold)
                            .monospacedDigit()
                            .foregroundStyle(LAAColor.text)
                    } else {
                        Text(verbatim: LAACopy.Today.unconfirmed)
                            .laaTextStyle(.note)
                            .foregroundStyle(LAAColor.attention)
                    }
                    if let orig = LAATodayPaymentsEngine.formatOriginalCurrency(amount: occ.payment.amount, currency: occ.payment.parsedCurrency) {
                        Text(verbatim: orig)
                            .laaTextStyle(.note)
                            .monospacedDigit()
                            .foregroundStyle(LAAColor.secondaryText)
                    }
                }
            }
            .padding(.horizontal, highlighted ? LAASpace.s8 : 0)
            .padding(.vertical, LAASpace.s12)
            .frame(minHeight: LAACanvas.iphone.rowTwoLine, alignment: .leading)
            .background(
                highlighted ? LAAColor.selectionFill : Color.clear,
                in: RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous)
            )
            .overlay(alignment: .bottom) { Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule) }
            .contentShape(Rectangle())
        }
        .buttonStyle(LAATactilePressButtonStyle())
        .accessibilityIdentifier("laa.today.payments.item.\(occ.payment.id)")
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
                Image(systemName: glyph.symbol)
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
