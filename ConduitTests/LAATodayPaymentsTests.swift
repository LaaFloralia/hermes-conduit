#if LAA_BUILD
import LAAKit
import SwiftUI
#if !targetEnvironment(macCatalyst)
import UIKit
#endif
import XCTest
@testable import Conduit

final class LAATodayPaymentsTests: XCTestCase {
    private func jstDate(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var comps = DateComponents()
        comps.calendar = LAATodayPaymentsEngine.calendar
        comps.timeZone = TimeZone(identifier: "Asia/Tokyo")
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = 9
        return comps.date!
    }

    private func makePayment(
        id: String,
        name: String,
        source: LAAPaymentSource = .personal,
        amount: Double? = 1000,
        currency: String = "JPY",
        billingYen: Int? = 1000,
        monthlyYen: Int? = 1000,
        cadence: String = "monthly",
        billingDay: Int? = 5,
        billingMonth: Int? = nil,
        iconKey: String = "creditcard"
    ) -> LAARecurringPayment {
        LAARecurringPayment(
            id: id,
            source: source,
            editable: source == .personal,
            name: name,
            plan: "",
            category: "other",
            iconKey: iconKey,
            amount: amount,
            currency: currency,
            billingYen: billingYen,
            monthlyYen: monthlyYen,
            cadence: cadence,
            billingDay: billingDay,
            billingMonth: billingMonth,
            nextDate: nil,
            status: "active",
            note: "",
            attention: []
        )
    }

    func testMonthlyProjectionCalculatesPaidUpcomingAndStackedDays() {
        let items = [
            makePayment(id: "p1", name: "X Premium", billingYen: 980, billingDay: 4, iconKey: "x"),
            makePayment(id: "p2", name: "Cloudflare", source: .ledger, amount: 5, currency: "USD", billingYen: 800, monthlyYen: 800, billingDay: 11, iconKey: "cloudflare"),
            makePayment(id: "p3", name: "YouTube", billingYen: 1280, billingDay: 11, iconKey: "youtube"),
            makePayment(id: "p4", name: "1Password", source: .ledger, amount: 39.5, currency: "USD", billingYen: 6334, monthlyYen: 528, cadence: "yearly", billingDay: 12, billingMonth: 4, iconKey: "onepassword"),
            makePayment(id: "p5", name: "Claude Ultra", source: .ledger, amount: nil, currency: "USD", billingYen: nil, monthlyYen: nil, billingDay: nil, iconKey: "claude"),
        ]
        // Today is 2026-12-05 -> day 4 is paid, day 11 is upcoming, April yearly excluded, unscheduled Claude counted as unconfirmed.
        let summary = LAATodayPaymentsEngine.project(
            items: items,
            paidOverrides: [:],
            year: 2026,
            month: 12,
            today: jstDate(2026, 12, 5)
        )
        XCTAssertEqual(summary.itemCount, 4)
        XCTAssertEqual(summary.totalYen, 3060)
        XCTAssertEqual(summary.paidYen, 980)
        XCTAssertEqual(summary.upcomingYen, 2080)
        XCTAssertEqual(summary.unconfirmedCount, 1)
        XCTAssertEqual(summary.scheduledByDay[11]?.count, 2)
        XCTAssertEqual(summary.unscheduled.count, 1)

        // Override day 11 Cloudflare as paid.
        let overridden = LAATodayPaymentsEngine.project(
            items: items,
            paidOverrides: ["p2|2026-12": true],
            year: 2026,
            month: 12,
            today: jstDate(2026, 12, 5)
        )
        XCTAssertEqual(overridden.paidYen, 1780)
        XCTAssertEqual(overridden.upcomingYen, 1280)

        // April projection includes 1Password yearly payment.
        let april = LAATodayPaymentsEngine.project(
            items: items,
            paidOverrides: [:],
            year: 2027,
            month: 4,
            today: jstDate(2026, 12, 5)
        )
        XCTAssertTrue(april.occurrences.contains { $0.payment.id == "p4" && $0.day == 12 })
    }

    func testBillingDay31ClampsToFebruaryMonthEnd() {
        let items = [makePayment(id: "end", name: "MonthEnd", billingYen: 500, billingDay: 31)]
        let feb = LAATodayPaymentsEngine.project(
            items: items,
            paidOverrides: [:],
            year: 2027,
            month: 2,
            today: jstDate(2027, 2, 1)
        )
        XCTAssertEqual(feb.scheduledByDay[28]?.count, 1)
        XCTAssertEqual(feb.cells.count % 7, 0)
    }

    func testCachedRenewalPricingFollowsCalendarInBothDirections() throws {
        var item = makePayment(id: "contract:chatgpt", name: "ChatGPT", source: .ledger, billingDay: 12)
        item.priceChange = LAAPaymentPriceChange(
            effectiveMonth: "2027-01",
            before: .init(name: "Old", plan: "", amount: 30000, currency: "JPY",
                          billingYen: 30000, monthlyYen: 30000, note: "Scheduled"),
            after: .init(name: "New", plan: "", amount: 100, currency: "USD",
                         billingYen: 15500, monthlyYen: 15500, note: "")
        )
        let cached = try JSONDecoder().decode(LAARecurringPayment.self, from: JSONEncoder().encode(item))
        for (year, month, yen) in [(2027, 1, 15500), (2027, 2, 15500), (2026, 12, 30000)] {
            let summary = LAATodayPaymentsEngine.project(
                items: [cached], paidOverrides: [:], year: year, month: month
            )
            let occurrence = try XCTUnwrap(summary.scheduledByDay[12]?.first)
            XCTAssertEqual(occurrence.amountYen, yen)
            XCTAssertEqual(occurrence.payment.currency, year == 2026 ? "JPY" : "USD")
            XCTAssertEqual(occurrence.payment.name, year == 2026 ? "Old" : "New")
        }
        let totals = LAATodayPaymentsEngine.annualTotals(items: [cached], paidOverrides: [:], year: 2027)
        XCTAssertEqual(totals.map(\.totalYen), Array(repeating: 15500, count: 12))
    }

    func testAnnualTotalsAndFormatting() {
        let items = [
            makePayment(id: "m", name: "Monthly", billingYen: 1000, billingDay: 5),
            makePayment(id: "y", name: "Yearly", billingYen: 12000, cadence: "yearly", billingDay: 10, billingMonth: 4),
        ]
        let totals = LAATodayPaymentsEngine.annualTotals(items: items, paidOverrides: [:], year: 2027, today: jstDate(2026, 12, 5))
        XCTAssertEqual(totals.count, 12)
        XCTAssertEqual(totals.first(where: { $0.month == 4 })?.totalYen, 13000)
        XCTAssertEqual(totals.first(where: { $0.month == 5 })?.totalYen, 1000)
        XCTAssertEqual(LAATodayPaymentsEngine.formatYen(21131), "¥21,131")
        XCTAssertEqual(LAATodayPaymentsEngine.formatOriginalCurrency(amount: 5, currency: .usd), "$5.00")
        XCTAssertNil(LAATodayPaymentsEngine.formatOriginalCurrency(amount: 1000, currency: .jpy))
    }

    func testGlyphDescriptorsMatchMajorServicesWithOfficialAssets() {
        XCTAssertEqual(LAAPaymentGlyph.descriptor(for: "claude", name: "Claude").assetName, "LAAClaudeMark")
        XCTAssertEqual(LAAPaymentGlyph.descriptor(for: "cloudflare", name: "Cloudflare").assetName, "LAACloudflareMark")
        XCTAssertEqual(LAAPaymentGlyph.descriptor(for: "google", name: "Google AI Ultra").assetName, "LAAGoogleMark")
        XCTAssertEqual(LAAPaymentGlyph.descriptor(for: "x", name: "X").assetName, "LAAXMark")
        XCTAssertEqual(LAAPaymentGlyph.descriptor(for: "onepassword", name: "1Password").assetName, "LAAOnePasswordMark")
        XCTAssertEqual(LAAPaymentGlyph.descriptor(for: "softbank", name: "ソフトバンク").assetName, "LAASoftBankMark")
        // Name-based fallback resolves official brand mark even when iconKey is unknown/creditcard.
        XCTAssertEqual(LAAPaymentGlyph.descriptor(for: "unknown", name: "Netflix").assetName, "LAANetflixMark")
        XCTAssertEqual(LAAPaymentGlyph.descriptor(for: "creditcard", name: "Cloudflare Registrar").assetName, "LAACloudflareMark")
        // Unknown custom service falls back to generic creditcard SF Symbol (no text monogram).
        let custom = LAAPaymentGlyph.descriptor(for: "unknown", name: "Local Gym")
        XCTAssertNil(custom.assetName)
        XCTAssertEqual(custom.symbol, "creditcard")
        // Every selectable brand key except generic creditcard has an official asset.
        for key in LAAPaymentGlyph.selectableKeys where key != "creditcard" {
            XCTAssertNotNil(LAAPaymentGlyph.descriptor(for: key, name: key).assetName, "Missing asset for \(key)")
        }
    }

    func testProjectionHidesCancellingThisMonthServices() {
        let items = [
            makePayment(id: "contract:devin", name: "Devin Pro", source: .ledger, billingYen: 3100, billingDay: 27),
            makePayment(id: "contract:opencode-free", name: "OpenCode Go", source: .ledger, billingYen: 1550, billingDay: 26),
            makePayment(id: "pay_framer", name: "Framer F1", source: .personal, billingYen: 3000, billingDay: 15),
            makePayment(id: "contract:claude-subscription", name: "Claude（Ultra）", source: .ledger, billingYen: 34100, billingDay: 10, iconKey: "claude"),
        ]
        let summary = LAATodayPaymentsEngine.project(
            items: items,
            paidOverrides: [:],
            year: 2026,
            month: 12,
            today: jstDate(2026, 12, 5)
        )
        XCTAssertEqual(summary.itemCount, 2)
        XCTAssertEqual(Set(summary.occurrences.map(\.payment.id)), ["contract:claude-subscription", "contract:opencode-free"])
    }

    func testPatchPayloadExplicitNullsOpenCodeGlyphAndYenFormatting() throws {
        // Explicit clear flags emit JSON null instead of omitting keys.
        let patch = LAAPaymentPatchPayload(
            amount: nil,
            clearAmount: true,
            billingDay: nil,
            clearBillingDay: true,
            billingMonth: nil,
            clearBillingMonth: true
        )
        let data = try JSONEncoder().encode(patch)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertTrue(json["amount"] is NSNull)
        XCTAssertTrue(json["billingDay"] is NSNull)
        XCTAssertTrue(json["billingMonth"] is NSNull)

        // OpenCode Go maps to terminal symbol with accent tint without violating selectable asset invariants.
        let openCode = LAAPaymentGlyph.descriptor(for: "opencode", name: "OpenCode Go")
        XCTAssertEqual(openCode.iconKey, "opencode")
        XCTAssertEqual(openCode.symbol, "terminal.fill")
        XCTAssertTrue(openCode.usesAccent)
        XCTAssertEqual(LAAPaymentGlyph.descriptor(for: "creditcard", name: "OpenCode Go").iconKey, "opencode")

        // Fast integer yen formatter edge cases.
        XCTAssertEqual(LAATodayPaymentsEngine.formatYen(0), "¥0")
        XCTAssertEqual(LAATodayPaymentsEngine.formatYen(999), "¥999")
        XCTAssertEqual(LAATodayPaymentsEngine.formatYen(1000), "¥1,000")
        XCTAssertEqual(LAATodayPaymentsEngine.formatYen(1_234_567), "¥1,234,567")
        XCTAssertEqual(LAATodayPaymentsEngine.formatYen(-12_345), "-¥12,345")

        // Store fetch TTL skips redundant refreshes on same bridge revision.
        let t0 = Date(timeIntervalSince1970: 1_797_000_000)
        XCTAssertFalse(LAATodayPaymentsStore.shouldFetch(
            hasLoaded: true, fetchedAt: t0, fetchedRevision: 1, bridgeRevision: 1,
            force: false, now: t0.addingTimeInterval(59)
        ))
        XCTAssertTrue(LAATodayPaymentsStore.shouldFetch(
            hasLoaded: true, fetchedAt: t0, fetchedRevision: 1, bridgeRevision: 1,
            force: false, now: t0.addingTimeInterval(60)
        ))
        XCTAssertTrue(LAATodayPaymentsStore.shouldFetch(
            hasLoaded: true, fetchedAt: t0, fetchedRevision: 1, bridgeRevision: 1,
            force: true, now: t0.addingTimeInterval(5)
        ))
    }

    func testPaymentsCountAndDayAccessibilityFollowAppLanguage() throws {
        let tokyo = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))

        for (count, ja, en) in [(0, "0件", "0 payments"), (1, "1件", "1 payment"), (3, "3件", "3 payments")] {
            XCTAssertEqual(LAATodayPaymentsAccessibility.countLabel(count, language: .localization("ja")), ja)
            XCTAssertEqual(LAATodayPaymentsAccessibility.countLabel(count, language: .localization("en")), en)
        }

        XCTAssertEqual(
            LAATodayPaymentsAccessibility.dayLabel(year: 2026, month: 12, day: 21, paymentNames: [], isToday: false, language: .localization("ja"), timeZone: tokyo),
            "12月21日、支払いなし"
        )
        XCTAssertEqual(
            LAATodayPaymentsAccessibility.dayLabel(year: 2026, month: 12, day: 21, paymentNames: [], isToday: true, language: .localization("ja"), timeZone: tokyo),
            "12月21日・今日、支払いなし"
        )
        XCTAssertEqual(
            LAATodayPaymentsAccessibility.dayLabel(year: 2026, month: 12, day: 21, paymentNames: ["Claude"], isToday: false, language: .localization("ja"), timeZone: tokyo),
            "12月21日、1件（Claude）"
        )
        XCTAssertEqual(
            LAATodayPaymentsAccessibility.dayLabel(year: 2026, month: 12, day: 21, paymentNames: ["Claude", "ChatGPT"], isToday: true, language: .localization("ja"), timeZone: tokyo),
            "12月21日・今日、2件（Claude、ChatGPT）"
        )

        XCTAssertEqual(
            LAATodayPaymentsAccessibility.dayLabel(year: 2026, month: 12, day: 21, paymentNames: [], isToday: false, language: .localization("en"), timeZone: tokyo),
            "Dec 21, No payments"
        )
        XCTAssertEqual(
            LAATodayPaymentsAccessibility.dayLabel(year: 2026, month: 12, day: 21, paymentNames: [], isToday: true, language: .localization("en"), timeZone: tokyo),
            "Dec 21, Today, No payments"
        )
        XCTAssertEqual(
            LAATodayPaymentsAccessibility.dayLabel(year: 2026, month: 12, day: 21, paymentNames: ["Claude"], isToday: false, language: .localization("en"), timeZone: tokyo),
            "Dec 21, 1 payment (Claude)"
        )
        XCTAssertEqual(
            LAATodayPaymentsAccessibility.dayLabel(year: 2026, month: 12, day: 21, paymentNames: ["Claude", "ChatGPT"], isToday: true, language: .localization("en"), timeZone: tokyo),
            "Dec 21, Today, 2 payments (Claude, ChatGPT)"
        )

        for language in AppLanguage.selectable where language != .system {
            let emptyText = LAATodayPaymentsAccessibility.dayLabel(year: 2026, month: 12, day: 21, paymentNames: [], isToday: true, language: language, timeZone: tokyo)
            let countText = LAATodayPaymentsAccessibility.dayLabel(year: 2026, month: 12, day: 21, paymentNames: ["Claude", "ChatGPT"], isToday: false, language: language, timeZone: tokyo)
            for value in [emptyText, countText] {
                XCTAssertFalse(value.isEmpty, "Empty payments label for \(language.rawValue)")
                XCTAssertFalse(value.contains("%lld"), "Unformatted placeholder in \(language.rawValue): \(value)")
                XCTAssertFalse(value.contains("%@"), "Unformatted placeholder in \(language.rawValue): \(value)")
            }
        }
    }

    func testPaymentsCopyAndBillingDayFollowAppLanguage() {
        let ja = AppLanguage.localization("ja")
        let en = AppLanguage.localization("en")
        let japanesePattern = "\\p{sc=Han}|\\p{sc=Hiragana}|\\p{sc=Katakana}"

        func hasJapanese(_ value: String) -> Bool {
            value.range(of: japanesePattern, options: .regularExpression) != nil
        }

        // Japanese output stays byte-for-byte identical to the previous hardcoded copy.
        XCTAssertEqual(LAATodayPaymentsCopy.pairingBanner(language: ja), "Macへ接続すると会社台帳と個人の定期支払いを同期します。")
        XCTAssertEqual(LAATodayPaymentsCopy.noPaymentsForDay(language: ja), "この日の定期支払いはありません。")
        XCTAssertEqual(LAATodayPaymentsCopy.noPaymentsForMonth(language: ja), "この月に予定された定期支払いはありません。")
        XCTAssertEqual(LAATodayPaymentsCopy.desktopEmptyDetail(language: ja), "左のカレンダーまたは一覧から定期支払いを選ぶと詳細を表示します。")
        XCTAssertEqual(LAATodayPaymentsCopy.deleteConfirmTitle(name: "Claude", language: ja), "「Claude」を削除しますか？")
        XCTAssertEqual(LAATodayPaymentsCopy.serviceNamePlaceholder(language: ja), "サービス名（例：YouTube Premium）")
        XCTAssertEqual(LAATodayPaymentsCopy.planPlaceholder(language: ja), "プラン（任意）")
        XCTAssertEqual(LAATodayPaymentsCopy.ledgerReadOnlyFooter(language: ja), "会社台帳（Alstroemeria）の契約です。引き落とし日・金額メモのみアプリ側で上書き記録できます。")
        XCTAssertEqual(LAATodayPaymentsCopy.notePlaceholder(language: ja), "メモ（任意）")
        XCTAssertEqual(LAATodayPaymentsCopy.loadFailed(language: ja), "定期支払いを読み込めませんでした。")
        XCTAssertEqual(LAATodayPaymentsCopy.saveFailed(language: ja), "定期支払いを保存できませんでした。")
        XCTAssertEqual(LAATodayPaymentsCopy.updateFailed(language: ja), "定期支払いを更新できませんでした。")
        XCTAssertEqual(LAATodayPaymentsCopy.statusUpdateFailed(language: ja), "支払い状態を更新できませんでした。")
        XCTAssertEqual(LAATodayPaymentsCopy.deleteFailed(language: ja), "削除できませんでした。")
        for (day, expected) in [(1, "1日"), (2, "2日"), (3, "3日"), (21, "21日"), (31, "31日")] {
            XCTAssertEqual(LAATodayPaymentsCopy.billingDayPickerLabel(day, language: ja), expected)
        }

        // English copy is natural English and never contains Japanese characters.
        let englishValues: [(String, String)] = [
            (LAATodayPaymentsCopy.pairingBanner(language: en), "Connect to Mac to sync company ledger and personal recurring payments."),
            (LAATodayPaymentsCopy.noPaymentsForDay(language: en), "No recurring payments on this day."),
            (LAATodayPaymentsCopy.noPaymentsForMonth(language: en), "No recurring payments scheduled this month."),
            (LAATodayPaymentsCopy.desktopEmptyDetail(language: en), "Select a recurring payment from the calendar or list to view details."),
            (LAATodayPaymentsCopy.deleteConfirmTitle(name: "Claude", language: en), "Delete “Claude”?"),
            (LAATodayPaymentsCopy.serviceNamePlaceholder(language: en), "Service name (e.g., YouTube Premium)"),
            (LAATodayPaymentsCopy.planPlaceholder(language: en), "Plan (optional)"),
            (LAATodayPaymentsCopy.ledgerReadOnlyFooter(language: en), "This contract is managed in the company ledger (Alstroemeria). Only the billing day, amount, and note can be overridden here."),
            (LAATodayPaymentsCopy.notePlaceholder(language: en), "Note (optional)"),
            (LAATodayPaymentsCopy.loadFailed(language: en), "Couldn't load recurring payments."),
            (LAATodayPaymentsCopy.saveFailed(language: en), "Couldn't save the recurring payment."),
            (LAATodayPaymentsCopy.updateFailed(language: en), "Couldn't update the recurring payment."),
            (LAATodayPaymentsCopy.statusUpdateFailed(language: en), "Couldn't update the payment status."),
            (LAATodayPaymentsCopy.deleteFailed(language: en), "Couldn't delete it."),
        ]
        for (actual, expected) in englishValues {
            XCTAssertEqual(actual, expected)
            XCTAssertFalse(hasJapanese(actual), "Japanese characters leaked into English copy: \(actual)")
        }
        for (day, expected) in [(1, "1st"), (2, "2nd"), (3, "3rd"), (21, "21st"), (31, "31st")] {
            let label = LAATodayPaymentsCopy.billingDayPickerLabel(day, language: en)
            XCTAssertEqual(label, expected)
            XCTAssertFalse(hasJapanese(label), "Japanese characters leaked into English ordinal: \(label)")
        }

        // Error copy follows the language and keeps the Japanese bridge text for JA.
        XCTAssertEqual(
            LAATodayPaymentsCopy.errorMessage(LAABridgeError.timeout, fallback: "fallback", language: ja),
            LAABridgeError.timeout.japaneseText
        )
        XCTAssertEqual(
            LAATodayPaymentsCopy.errorMessage(LAABridgeError.timeout, fallback: "fallback", language: en),
            "Your Mac timed out. Try again in a moment."
        )
        XCTAssertEqual(
            LAATodayPaymentsCopy.errorMessage(NSError(domain: "test", code: 1), fallback: "fallback", language: ja),
            "fallback"
        )
        XCTAssertEqual(
            LAATodayPaymentsCopy.errorMessage(NSError(domain: "test", code: 1), fallback: "fallback", language: en),
            "fallback"
        )
        for error in [LAABridgeError.invalidAddress, .networkUnreachable, .timeout, .tlsFailed, .invalidResponse, .keychain, .revoked, .unauthorized, .forbidden, .conflict, .expired, .rateLimited, .unavailable, .other(status: 500, code: nil)] {
            let text = LAATodayPaymentsCopy.errorMessage(error, fallback: "fallback", language: en)
            XCTAssertFalse(text.isEmpty)
            XCTAssertFalse(hasJapanese(text), "Japanese characters leaked into English error copy: \(text)")
        }
    }

    // MARK: - Subscription Calendar Redesign & Liquid Glass Unit Tests

    func testPageTurnGeometryClampsTiltFlapAndRingsInFront() {
        let size = CGSize(width: 358, height: 316)
        let limit = LAAPaymentsPageTurn.flapLimit(roomAbove: 136, pageHeight: 316)
        XCTAssertLessThanOrEqual(limit, 136.0 / 316.0 + 0.0001)
        XCTAssertLessThanOrEqual(limit, 0.55)
        XCTAssertEqual(LAAPaymentsPageTurn.flapLimit(roomAbove: 500, pageHeight: 316), 0.55, accuracy: 0.0001)
        XCTAssertEqual(LAAPaymentsPageTurn.flapLimit(roomAbove: 100, pageHeight: 0), 0)

        // Resting at curl 0: fold sits at the foot of the page, no tilt, no flap.
        let rest = LAAPaymentsPageTurn(curl: 0, tuck: 0, flapLimit: limit)
        XCTAssertTrue(rest.isResting)
        XCTAssertFalse(rest.ringsInFront)
        XCTAssertEqual(rest.foldY(x: 0, in: size), size.height, accuracy: 0.001)
        XCTAssertEqual(rest.foldY(x: size.width, in: size), size.height, accuracy: 0.001)
        XCTAssertEqual(rest.flapHeight(in: size), 0, accuracy: 0.001)

        // Below pi * curlRadius (~0.2513), no underside back flap is exposed yet.
        let early = LAAPaymentsPageTurn(curl: 0.20, tuck: 0, flapLimit: limit)
        XCTAssertEqual(early.flapHeight(in: size), 0, accuracy: 0.001)
        // Right side leans slightly higher than left side mid-curl.
        XCTAssertLessThan(early.foldY(x: size.width, in: size), early.foldY(x: 0, in: size))

        // Mid-turn exposes underside flap, bounded by flapLimit.
        let mid = LAAPaymentsPageTurn(curl: 0.80, tuck: 0, flapLimit: limit)
        XCTAssertGreaterThan(mid.flapHeight(in: size), 0)
        XCTAssertLessThanOrEqual(mid.flapHeight(in: size), size.height * limit + 0.01)
        XCTAssertFalse(mid.ringsInFront)

        // Rings switch in front only once curl crosses 0.97; tuck 1 returns to rest.
        let nearTop = LAAPaymentsPageTurn(curl: 0.96, tuck: 0, flapLimit: limit)
        let atTop = LAAPaymentsPageTurn(curl: 0.98, tuck: 0, flapLimit: limit)
        XCTAssertFalse(nearTop.ringsInFront)
        XCTAssertTrue(atTop.ringsInFront)

        let tucked = LAAPaymentsPageTurn(curl: 1.04, tuck: 1.02, flapLimit: limit)
        XCTAssertTrue(tucked.isResting)
        XCTAssertEqual(tucked.clampedCurl, 1.0)
        XCTAssertEqual(tucked.clampedTuck, 1.0)
        XCTAssertEqual(tucked.foldY(x: 0, in: size), 0, accuracy: 0.001)
        XCTAssertEqual(tucked.foldY(x: size.width, in: size), 0, accuracy: 0.001)
        XCTAssertEqual(tucked.flapHeight(in: size), 0, accuracy: 0.001)

        // Negative overshoot clamps cleanly to 0.
        let neg = LAAPaymentsPageTurn(curl: -0.05, tuck: -0.02, flapLimit: limit)
        XCTAssertEqual(neg.clampedCurl, 0)
        XCTAssertEqual(neg.clampedTuck, 0)

        // Detail reveal expands to full width within spreadHeight (24pt) before text appears.
        let detailSize = CGSize(width: 334, height: 168)
        let cellRange = 190.0...238.0
        let atZero = LAAPaymentsDetailReveal.span(progress: 0, cell: cellRange, in: detailSize)
        XCTAssertEqual(atZero.lowerBound, cellRange.lowerBound, accuracy: 0.01)
        XCTAssertEqual(atZero.upperBound, cellRange.upperBound, accuracy: 0.01)
        let afterSpread = LAAPaymentsDetailReveal.span(progress: 0.25, cell: cellRange, in: detailSize)
        XCTAssertEqual(afterSpread.lowerBound, 0, accuracy: 0.01)
        XCTAssertEqual(afterSpread.upperBound, detailSize.width, accuracy: 0.01)
    }

    func testCalendarGridFillsOutsideMonthDaysAndMinimumFiveWeeks() {
        let dec2026 = LAATodayPaymentsEngine.project(items: [], paidOverrides: [:], year: 2026, month: 12, today: jstDate(2026, 12, 17))
        let decWeeks = LAAPaymentsCalendarGrid.weeks(from: dec2026)
        XCTAssertEqual(decWeeks.count, 5)
        XCTAssertEqual(decWeeks[0][0].day, 30)
        XCTAssertTrue(decWeeks[0][0].isOutsideMonth)
        XCTAssertEqual(decWeeks[0][1].day, 1)
        XCTAssertFalse(decWeeks[0][1].isOutsideMonth)
        XCTAssertEqual(decWeeks[4][4].day, 1)
        XCTAssertTrue(decWeeks[4][4].isOutsideMonth)
        XCTAssertEqual(decWeeks[4][6].day, 3)
        XCTAssertTrue(decWeeks[4][6].isOutsideMonth)

        let jan2027 = LAATodayPaymentsEngine.project(items: [], paidOverrides: [:], year: 2027, month: 1, today: jstDate(2026, 12, 17))
        let janWeeks = LAAPaymentsCalendarGrid.weeks(from: jan2027)
        XCTAssertEqual(janWeeks.count, 5)
        XCTAssertEqual(janWeeks[0][0...3].map(\.day), [28, 29, 30, 31])
        XCTAssertTrue(janWeeks[0][0...3].allSatisfy(\.isOutsideMonth))
        XCTAssertEqual(janWeeks[0][4].day, 1)
        XCTAssertFalse(janWeeks[0][4].isOutsideMonth)
        XCTAssertEqual(janWeeks[4][6].day, 31)
        XCTAssertFalse(janWeeks[4][6].isOutsideMonth)

        // February 2027 starts on Monday (4 natural weeks) and pads cleanly to 5 rows.
        let feb2027 = LAATodayPaymentsEngine.project(items: [], paidOverrides: [:], year: 2027, month: 2, today: jstDate(2026, 12, 17))
        let febWeeks = LAAPaymentsCalendarGrid.weeks(from: feb2027)
        XCTAssertEqual(febWeeks.count, 5)
        XCTAssertEqual(febWeeks[0][0].day, 1)
        XCTAssertEqual(febWeeks[3][6].day, 28)
        XCTAssertEqual(febWeeks[4].map(\.day), [1, 2, 3, 4, 5, 6, 7])
        XCTAssertTrue(febWeeks[4].allSatisfy(\.isOutsideMonth))

        // August 2027 starts on Sunday (6 weeks).
        let aug2027 = LAATodayPaymentsEngine.project(items: [], paidOverrides: [:], year: 2027, month: 8, today: jstDate(2026, 12, 17))
        let augWeeks = LAAPaymentsCalendarGrid.weeks(from: aug2027)
        XCTAssertEqual(augWeeks.count, 6)
    }

    func testSortAndFilterPreserveAllOccurrencesAndOrderUnscheduled() {
        let items = [
            makePayment(id: "p_paid", name: "X Premium", source: .personal, billingYen: 980, billingDay: 4),
            makePayment(id: "p_up_small", name: "Cloudflare", source: .ledger, billingYen: 800, billingDay: 18),
            makePayment(id: "p_up_big", name: "Claude Ultra", source: .ledger, billingYen: 34100, billingDay: 24),
            makePayment(id: "p_unset", name: "TBD Service", source: .personal, amount: nil, billingYen: nil, monthlyYen: nil, billingDay: nil),
        ]
        let summary = LAATodayPaymentsEngine.project(items: items, paidOverrides: [:], year: 2026, month: 12, today: jstDate(2026, 12, 17))

        let byDate = LAAPaymentsCalendarGrid.groupAndSort(occurrences: summary.occurrences, sort: .byDate, filter: .all)
        XCTAssertFalse(byDate.primaryIsPaidOnly)
        XCTAssertEqual(byDate.primary.map(\.payment.id), ["p_up_small", "p_up_big", "p_unset"])
        XCTAssertEqual(byDate.secondaryPaid.map(\.payment.id), ["p_paid"])
        XCTAssertEqual(byDate.primary.count + byDate.secondaryPaid.count, summary.occurrences.count)

        let byAmount = LAAPaymentsCalendarGrid.groupAndSort(occurrences: summary.occurrences, sort: .byAmount, filter: .all)
        XCTAssertEqual(byAmount.primary.map(\.payment.id), ["p_up_big", "p_paid", "p_up_small", "p_unset"])
        XCTAssertTrue(byAmount.secondaryPaid.isEmpty)

        let companyOnly = LAAPaymentsCalendarGrid.groupAndSort(occurrences: summary.occurrences, sort: .byDate, filter: .company)
        XCTAssertEqual(companyOnly.primary.map(\.payment.id), ["p_up_small", "p_up_big"])
        XCTAssertTrue(companyOnly.secondaryPaid.isEmpty)

        // Past month with only paid items promotes Paid as the sole primary section.
        let pastSummary = LAATodayPaymentsEngine.project(items: [items[0]], paidOverrides: [:], year: 2026, month: 11, today: jstDate(2026, 12, 17))
        let pastGrouped = LAAPaymentsCalendarGrid.groupAndSort(occurrences: pastSummary.occurrences, sort: .byDate, filter: .all)
        XCTAssertTrue(pastGrouped.primaryIsPaidOnly)
        XCTAssertEqual(pastGrouped.primary.count, 1)
        XCTAssertTrue(pastGrouped.secondaryPaid.isEmpty)
    }

    @MainActor
    func testHeroPeriodRelativeDayLocalizedCopyAndDayPanelLifecycle() {
        let today = jstDate(2026, 12, 17)
        XCTAssertEqual(LAAPaymentsCalendarGrid.heroPeriod(year: 2026, month: 12, showAnnual: false, today: today), .currentMonth)
        XCTAssertEqual(LAAPaymentsCalendarGrid.heroPeriod(year: 2027, month: 1, showAnnual: false, today: today), .futureMonth)
        XCTAssertEqual(LAAPaymentsCalendarGrid.heroPeriod(year: 2026, month: 11, showAnnual: false, today: today), .pastMonth)
        XCTAssertEqual(LAAPaymentsCalendarGrid.heroPeriod(year: 2026, month: 12, showAnnual: true, today: today), .annual)
        XCTAssertFalse(LAAPaymentsHero.rollsHeroDigits)

        XCTAssertEqual(LAAPaymentsCalendarGrid.relativeDay(year: 2026, month: 12, day: 16, today: today), .yesterday)
        XCTAssertEqual(LAAPaymentsCalendarGrid.relativeDay(year: 2026, month: 12, day: 17, today: today), .today)
        XCTAssertEqual(LAAPaymentsCalendarGrid.relativeDay(year: 2026, month: 12, day: 18, today: today), .tomorrow)
        XCTAssertNil(LAAPaymentsCalendarGrid.relativeDay(year: 2027, month: 1, day: 17, today: today))

        let ja = AppLanguage.localization("ja")
        let en = AppLanguage.localization("en")
        let japanesePattern = "\\p{sc=Han}|\\p{sc=Hiragana}|\\p{sc=Katakana}"
        XCTAssertEqual(LAATodayPaymentsCopy.remainingThisMonth(language: ja), "今月の残り")
        XCTAssertEqual(LAATodayPaymentsCopy.dueInMonth(1, language: ja), "1月の支払い予定")
        XCTAssertEqual(LAATodayPaymentsCopy.paymentsInMonth(11, language: ja), "11月の支払い")
        XCTAssertEqual(LAATodayPaymentsCopy.relativeDayLabel(.tomorrow, language: ja), "明日")

        let enStrings = [
            LAATodayPaymentsCopy.remainingThisMonth(language: en),
            LAATodayPaymentsCopy.dueInMonth(1, language: en),
            LAATodayPaymentsCopy.paymentsInMonth(11, language: en),
            LAATodayPaymentsCopy.relativeDayLabel(.today, language: en),
            LAATodayPaymentsCopy.relativeDayLabel(.tomorrow, language: en),
            LAATodayPaymentsCopy.relativeDayLabel(.yesterday, language: en),
        ]
        for value in enStrings {
            XCTAssertFalse(value.isEmpty)
            XCTAssertNil(value.range(of: japanesePattern, options: .regularExpression), "Japanese leaked into EN: \(value)")
        }

        let store = LAATodayPaymentsStore.debugFixture(today: today)
        XCTAssertFalse(store.isDayPanelOpen)
        store.toggleDayPanel(for: 11)
        XCTAssertTrue(store.isDayPanelOpen)
        XCTAssertEqual(store.selectedDay, 11)
        // Tapping the same day closes the panel.
        store.toggleDayPanel(for: 11)
        XCTAssertFalse(store.isDayPanelOpen)
        // Switching months always collapses an open panel.
        store.toggleDayPanel(for: 18)
        XCTAssertTrue(store.isDayPanelOpen)
        store.moveMonth(by: 1)
        XCTAssertFalse(store.isDayPanelOpen)
        XCTAssertEqual(store.displayYear, 2027)
        XCTAssertEqual(store.displayMonth, 1)
    }

    #if DEBUG && !targetEnvironment(macCatalyst)
    @MainActor
    func testSubscriptionCalendarLiquidGlassSnapshots() throws {
        let anchorDate = jstDate(2026, 12, 17)
        let previousLang = AppLanguageStore.shared.selection
        defer { AppLanguageStore.shared.select(previousLang) }

        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let previous = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
        let scene = try XCTUnwrap(previous?.windowScene ?? scenes.first)
        let insets = previous?.safeAreaInsets ?? .zero
        let glassTabs = LAATab.destinations.map { LAAGlassTab($0, title: $0.title, icon: $0.icon) }
        let outDir = ProcessInfo.processInfo.environment["LAA_SNAPSHOT_OUT_DIR"]

        let emptyCal = LAATodayCalendar(eventsForTesting: [])

        func renderShot(
            name: String,
            width: CGFloat,
            height: CGFloat,
            style: UIUserInterfaceStyle,
            language: AppLanguage = .localization("ja"),
            sizeCategory: UIContentSizeCategory = .large,
            reduceMotion: Bool = false,
            reduceTransparency: Bool = false,
            highContrast: Bool = false,
            view: AnyView
        ) throws {
            AppLanguageStore.shared.select(language)
            let localeID = language == .localization("en") ? "en_US" : "ja_JP"
            let wrapped = NavigationStack { view }
                .environment(\.laaTabBarVisible, true)
                .laaGlassTabBar(
                    glassTabs,
                    selection: .constant(.today),
                    isExpanded: .constant(false),
                    isHidden: false,
                    app: .owner(version: "")
                ) {
                    EmptyView()
                }
                .environmentObject(LAABridgeSession(statusForTesting: .paired))
                .environment(\.laaDesktop, false)
                .environment(\.locale, Locale(identifier: localeID))
                .environment(\.laaForceReduceMotion, reduceMotion)
                .environment(\.laaForceReduceTransparency, reduceTransparency)
                .environment(\.laaPalette, LAAPalette(theme: LAAThemeSets.set(id: nil), dark: style == .dark, increasedContrast: highContrast))
                .preferredColorScheme(style == .dark ? .dark : .light)

            let host = UIHostingController(rootView: wrapped)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: width + insets.left + insets.right, height: height)
            window.traitOverrides.horizontalSizeClass = .compact
            window.traitOverrides.verticalSizeClass = .regular
            window.traitOverrides.userInterfaceStyle = style
            window.traitOverrides.preferredContentSizeCategory = sizeCategory
            if highContrast {
                window.traitOverrides.accessibilityContrast = .high
            }
            window.rootViewController = host
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }

            RunLoop.current.run(until: Date().addingTimeInterval(0.35))
            host.view.layoutIfNeeded()
            let format = UIGraphicsImageRendererFormat()
            format.scale = 3
            format.opaque = true
            let rendered = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
            }
            let crop = CGRect(x: host.view.safeAreaInsets.left * 3, y: 0, width: width * 3, height: height * 3)
            let cgImage = try XCTUnwrap(rendered.cgImage?.cropping(to: crop))
            let image = UIImage(cgImage: cgImage, scale: 3, orientation: .up)
            XCTAssertEqual(image.size, CGSize(width: width, height: height))

            if let outDir, !outDir.isEmpty, let png = image.pngData() {
                try png.write(to: URL(fileURLWithPath: outDir).appendingPathComponent("\(name).png"), options: .atomic)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        // 1. Resting state at 390x844 (adopted Iris width) & 440x956 (iPhone 16 Pro Max), Light & Dark
        for style in [UIUserInterfaceStyle.light, .dark] {
            let suffix = style == .dark ? "dark" : "light"
            let restStore = LAATodayPaymentsStore.debugFixture(today: anchorDate)
            try renderShot(
                name: "subcal-390-rest-\(suffix)",
                width: 390, height: 844, style: style,
                view: AnyView(LAATodayView(snapshot: emptyCal, section: .payments, paymentsSnapshot: restStore))
            )
            try renderShot(
                name: "subcal-440-rest-\(suffix)",
                width: 440, height: 956, style: style,
                view: AnyView(LAATodayView(snapshot: emptyCal, section: .payments, paymentsSnapshot: restStore))
            )

            // 2. Future month (Jan 2027) showing [ This Month | < | > ] glass switcher
            let futureStore = LAATodayPaymentsStore.debugFixture(today: anchorDate)
            futureStore.moveMonth(by: 1)
            try renderShot(
                name: "subcal-390-next-\(suffix)",
                width: 390, height: 844, style: style,
                view: AnyView(LAATodayView(snapshot: emptyCal, section: .payments, paymentsSnapshot: futureStore))
            )

            // 3. Multi-subscription Day 11 (3 items: 2 icons + '+1') open anchored detail
            let openStore = LAATodayPaymentsStore.debugFixture(today: anchorDate)
            openStore.toggleDayPanel(for: 11)
            try renderShot(
                name: "subcal-390-open-multi-\(suffix)",
                width: 390, height: 844, style: style,
                view: AnyView(LAATodayView(snapshot: emptyCal, section: .payments, paymentsSnapshot: openStore))
            )
        }

        // 4. Empty day panel open & mid-reveal (progress 0.45) at 390pt
        let emptyDayStore = LAATodayPaymentsStore.debugFixture(today: anchorDate)
        emptyDayStore.toggleDayPanel(for: 9)
        try renderShot(
            name: "subcal-390-open-empty-light",
            width: 390, height: 844, style: .light,
            view: AnyView(LAATodayView(snapshot: emptyCal, section: .payments, paymentsSnapshot: emptyDayStore))
        )

        let midRevealStore = LAATodayPaymentsStore.debugFixture(today: anchorDate)
        midRevealStore.toggleDayPanel(for: 11)
        try renderShot(
            name: "subcal-390-reveal-mid-light",
            width: 390, height: 844, style: .light,
            view: AnyView(
                LAATodayPaymentsView(
                    store: midRevealStore, createID: 0, onCreateConsumed: {}, onConnect: {},
                    debugDetailProgress: 0.45
                )
                .padding(.horizontal, LAASpacing.horizontal)
                .background(LAAColor.background.ignoresSafeArea())
            )
        )

        // 5. Mid-page-turn frames (curl 0.63 light, curl 0.80 dark, tuck 0.05 light)
        let decSummary = LAATodayPaymentsStore.debugFixture(today: anchorDate).summary
        let janStore = LAATodayPaymentsStore.debugFixture(today: anchorDate)
        janStore.moveMonth(by: 1)
        let limit = LAAPaymentsPageTurn.flapLimit(roomAbove: 136, pageHeight: 316)
        for (label, turn, style) in [
            ("subcal-390-turn-curl63-light", LAAPaymentsPageTurn(curl: 0.63, tuck: 0, flapLimit: limit), UIUserInterfaceStyle.light),
            ("subcal-390-turn-curl80-dark", LAAPaymentsPageTurn(curl: 0.80, tuck: 0, flapLimit: limit), UIUserInterfaceStyle.dark),
            ("subcal-390-turn-tuck05-light", LAAPaymentsPageTurn(curl: 1.0, tuck: 0.05, flapLimit: limit), UIUserInterfaceStyle.light),
        ] {
            try renderShot(
                name: label,
                width: 390, height: 844, style: style,
                view: AnyView(
                    LAATodayPaymentsView(
                        store: janStore, createID: 0, onCreateConsumed: {}, onConnect: {},
                        debugTurn: turn, debugLeafSummary: decSummary
                    )
                    .padding(.horizontal, LAASpacing.horizontal)
                    .background(LAAColor.background.ignoresSafeArea())
                )
            )
        }

        // 6. Year overview (3x4 grid), English longest month (September 2027), and accessibility modes at 390pt
        let yearStore = LAATodayPaymentsStore.debugFixture(today: anchorDate)
        yearStore.showAnnualOverview = true
        try renderShot(
            name: "subcal-390-year-light",
            width: 390, height: 844, style: .light,
            view: AnyView(LAATodayView(snapshot: emptyCal, section: .payments, paymentsSnapshot: yearStore))
        )

        let septStore = LAATodayPaymentsStore.debugFixture(today: anchorDate)
        septStore.jumpToMonth(year: 2027, month: 9)
        try renderShot(
            name: "subcal-390-en-september-light",
            width: 390, height: 844, style: .light, language: .localization("en"),
            view: AnyView(LAATodayView(snapshot: emptyCal, section: .payments, paymentsSnapshot: septStore))
        )

        let axStore = LAATodayPaymentsStore.debugFixture(today: anchorDate)
        try renderShot(
            name: "subcal-390-ax5-light",
            width: 390, height: 844, style: .light, sizeCategory: .accessibilityExtraExtraExtraLarge,
            view: AnyView(LAATodayView(snapshot: emptyCal, section: .payments, paymentsSnapshot: axStore))
        )
        try renderShot(
            name: "subcal-390-reduce-motion-light",
            width: 390, height: 844, style: .light, reduceMotion: true,
            view: AnyView(LAATodayView(snapshot: emptyCal, section: .payments, paymentsSnapshot: axStore))
        )
        try renderShot(
            name: "subcal-390-reduce-transparency-light",
            width: 390, height: 844, style: .light, reduceTransparency: true,
            view: AnyView(LAATodayView(snapshot: emptyCal, section: .payments, paymentsSnapshot: axStore))
        )
        try renderShot(
            name: "subcal-390-high-contrast-light",
            width: 390, height: 844, style: .light, highContrast: true,
            view: AnyView(LAATodayView(snapshot: emptyCal, section: .payments, paymentsSnapshot: axStore))
        )
    }
    #endif
}
#endif
