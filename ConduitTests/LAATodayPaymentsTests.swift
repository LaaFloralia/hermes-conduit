#if LAA_BUILD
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
}
#endif
