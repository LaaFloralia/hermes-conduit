#if LAA_BUILD
import Foundation
import LAAKit
import XCTest
@testable import Conduit

/// Hortensia Wave A1 (2026-11-25): Claude's Fable weekly quota as a separate
/// optional field, the Orca provider cards and the T3 six-row widget.
@MainActor
final class LAAUsageV2ModelTests: XCTestCase {
    private typealias F = LAAUsageFixtures
    private let now = LAAUsageFixtures.now

    private func claude(_ items: [LAAUsageItem]) throws -> LAAUsageItem {
        try XCTUnwrap(items.first { $0.id == "provider.claude.quota" })
    }

    // MARK: Wire model

    func testOldAndNewBridgeItemsDecode() throws {
        // A Bridge before 21ca970b sends no fableWeekly; the item is unchanged.
        let old = try claude(F.items(fable: nil))
        XCTAssertNil(old.detail?.fableWeekly)
        XCTAssertNil(old.fableWeekly(at: now))
        XCTAssertEqual(old.weeklyWindow?.remainingPercent, 49)
        // The live shape of 2026-11-25: Fable 32 beside an ordinary 49.
        let new = try claude(F.items())
        XCTAssertEqual(new.fableWeekly(at: now)?.remainingPercent, 32)
        XCTAssertEqual(new.fableWeekly(at: now)?.label, "Fable")
        XCTAssertEqual(new.detail?.windows?.count, 2, "Fable never joins the ordinary windows")
        XCTAssertEqual(new.weeklyWindow?.remainingPercent, 49)
        XCTAssertEqual(new.ordinaryWindow(minutes: 300)?.remainingPercent, 80)
        XCTAssertEqual(new.value, 49)
    }

    func testAMeasuredZeroFableStaysZero() throws {
        let item = try claude(F.items(fable: F.fable(0.0)))
        XCTAssertEqual(item.fableWeekly(at: now)?.remainingPercent, 0)
        XCTAssertEqual(item.weeklyWindow?.remainingPercent, 49)
    }

    /// Missing, malformed, expired or foreign Fable is unknown, and never
    /// costs the ordinary Claude item its decode or its numbers.
    func testABadFableIsUnknownAndLeavesClaudeIntact() throws {
        let cases: [(String, Any)] = [
            ("string", "broken"),
            ("number", 12),
            ("percent as text", F.fable("32")),
            ("over 100", F.fable(150.0)),
            ("negative", F.fable(-1.0)),
            ("expired", F.fable(20.0, reset: -60)),
            ("unparseable reset", ["id": LAAUsageItem.fableWindowID, "remainingPercent": 20, "resetsAt": "soon"]),
            ("other id", F.fable(20.0, id: "claude-weekly-scoped-other")),
            ("null", NSNull()),
        ]
        for (name, value) in cases {
            let items = try F.items(fable: value)
            let item = try claude(items)
            XCTAssertNil(item.fableWeekly(at: now), name)
            XCTAssertEqual(item.weeklyWindow?.remainingPercent, 49, name)
            XCTAssertEqual(items.count, 10, name)
        }
        // No reset at all is still a reading.
        XCTAssertEqual(try claude(F.items(fable: F.fable(40.0, reset: nil))).fableWeekly(at: now)?.remainingPercent, 40)
    }

    /// The app caches the last items in the App Group; a cached item keeps
    /// its Fable reading, and one cached before this build reads as before.
    func testCachedItemsRoundTrip() throws {
        let items = try F.items()
        let decoded = try JSONDecoder().decode([LAAUsageItem].self, from: JSONEncoder().encode(items))
        XCTAssertEqual(try claude(decoded).fableWeekly(at: now)?.remainingPercent, 32)
        let malformed = try F.items(fable: "broken")
        let again = try JSONDecoder().decode([LAAUsageItem].self, from: JSONEncoder().encode(malformed))
        XCTAssertNil(try claude(again).fableWeekly(at: now))
        XCTAssertEqual(try claude(again).weeklyWindow?.remainingPercent, 49)
    }

    // MARK: Fable never drives the headline, gauge or alerts

    func testFableNeverMovesTheWorkGauge() throws {
        let items = try F.items(fable: F.fable(0.0))
        // Active weekly quotas are Claude Max (49), ChatGPT Pro (66) and AI Ultra (88);
        // OpenCode Go (72) was removed from Usage on 2026-12-20 and Fable (0) never moves the needle.
        XCTAssertEqual(LAAUsageGauge.lowestWeeklyRemaining(items), 49)
        let withoutClaude = items.filter { !$0.id.hasPrefix("provider.claude.") }
        XCTAssertEqual(LAAUsageGauge.lowestWeeklyRemaining(withoutClaude), 66)
        let withoutClaudeAndCodex = withoutClaude.filter { !$0.id.hasPrefix("provider.codex.") }
        XCTAssertEqual(LAAUsageGauge.lowestWeeklyRemaining(withoutClaudeAndCodex), 88, "Removed OpenCode Go never moves the needle; the gauge reads AI Ultra")
        // The legacy pool accounts (sub2–sub4) stay out of Work's gauge.
        XCTAssertNil(LAAUsageGauge.lowestWeeklyRemaining(try F.decode(Array(F.rows()[4...6]))))
    }

    /// A Bridge that put the scoped window into the ordinary array, even
    /// first and with the same 10 080 minutes, still never answers as Weekly.
    func testAScopedWindowInTheOrdinaryListIsIgnored() throws {
        var rows = F.rows(fable: nil)
        var detail = try XCTUnwrap(rows[2]["detail"] as? [String: Any])
        var windows = try XCTUnwrap(detail["windows"] as? [[String: Any]])
        windows.insert(["id": LAAUsageItem.fableWindowID, "label": "Fable", "remainingPercent": 0,
                        "windowMinutes": 10_080, "resetsAt": F.iso(3600)], at: 0)
        windows.insert(["label": "Weekly", "remainingPercent": 1, "windowMinutes": 10_080, "scoped": true,
                        "resetsAt": F.iso(3600)], at: 0)
        detail["windows"] = windows
        rows[2]["detail"] = detail
        let items = try F.decode(rows)
        let item = try claude(items)
        XCTAssertEqual(item.ordinaryWindows.count, 2)
        XCTAssertEqual(item.weeklyWindow?.remainingPercent, 49)
        XCTAssertEqual(LAAUsageGauge.lowestWeeklyRemaining(items), 49, "Ordinary Claude Max weekly is 49; scoped windows and Fable are ignored")
        let widget = LAAWidgetUsageBuilder.make(items: items, receivedAt: now)
        XCTAssertEqual(widget.meters.first { $0.id == "provider.claude.quota.weekly" }?.remainingPercent, 49)
        XCTAssertNil(widget.meters.first { $0.id == "provider.claude.quota.fable" })
    }

    // MARK: Widget rows

    /// Owner, 2026-12-09 / 2026-12-20: the widget shows the two Ultra accounts
    /// (Ultra1 then Ultra2, 5h and 7d each), ChatGPT Pro 7d, and Claude Max 5h / 7d.
    func testTheWidgetHoldsBothUltraAccounts() throws {
        let usage = LAAWidgetUsageBuilder.make(items: try F.multiUltraItems(), receivedAt: now)
        let rows = LAAWidgetUsageBuilder.widgetMeters(usage)
        XCTAssertEqual(rows.map(\.label), ["AI Ultra 5h", "AI Ultra 7d", "AI Ultra 2 5h", "AI Ultra 2 7d"])
        XCTAssertEqual(rows.map(\.amount), [91, 88, 74, 62])
        XCTAssertTrue(rows.allSatisfy { $0.available && $0.hasRecordedValue(at: self.now) })
        // Weekly readings come first in the snapshot for an older reader.
        XCTAssertEqual(usage.meters.map(\.id), [
            "provider.google-ai-pro.quota.weekly",
            "provider.google-ai-pro-ultra2.quota.weekly",
            "provider.google-ai-pro.quota.session",
            "provider.google-ai-pro-ultra2.quota.session",
        ])
        XCTAssertFalse(usage.meters.contains { $0.id.hasPrefix("provider.claude.") })
        // Ultra2 keeps its rows before the feed reports it: unknown, never 0%.
        let ultra1Only = LAAWidgetUsageBuilder.make(items: try F.items(), receivedAt: now)
        XCTAssertEqual(LAAWidgetUsageBuilder.widgetRows(for: ultra1Only).map(\.label),
                       ["AI Ultra 5h", "AI Ultra 7d", "AI Ultra 2 5h", "AI Ultra 2 7d", "ChatGPT Pro 7d", "Claude Max 5h", "Claude Max 7d"])
        XCTAssertEqual(LAAWidgetUsageBuilder.widgetMeters(ultra1Only).map(\.label),
                       ["AI Ultra 5h", "AI Ultra 7d", "ChatGPT Pro 7d", "Claude Max 5h", "Claude Max 7d"])
    }

    /// Claude Max is active and still reads 7d and Mythos from the same feed;
    /// Claude API remains On Hold.
    func testOnHoldClaudeCardStillShowsMythos() throws {
        var rows = F.rows()
        var detail = try XCTUnwrap(rows[2]["detail"] as? [String: Any])
        detail["sourceKind"] = "verified"
        rows[2]["detail"] = detail
        let items = try F.decode(rows)
        let claude = LAAUsageCardModel.item("claude", in: items)
        let app = LAAUsageCardModel.windows(provider: "claude", item: claude, now: now)
        XCTAssertEqual(app.map(\.label), ["7d", "Mythos"])
        XCTAssertEqual(app.map(\.remainingPercent), [49, 32])
        let slot = try XCTUnwrap(LAAWidgetUsageBuilder.slots.first { $0.provider == "claude" })
        XCTAssertFalse(slot.isOnHold)
        XCTAssertTrue(slot.showsInWidget)
        let apiSlot = try XCTUnwrap(LAAWidgetUsageBuilder.slots.first { $0.provider == "claude-api" })
        XCTAssertTrue(apiSlot.isOnHold)
        XCTAssertFalse(apiSlot.showsInWidget)
    }

    /// Owner, 2026-12-18 / 2026-12-20: active services (AI Ultra, ChatGPT Pro,
    /// Claude Max, ChatGPT Plus, AI Ultra (Others), Muse, DeepInfra, Refuseless)
    /// render as active cards; Claude API folds into On Hold; OpenCode Go and
    /// retired providers stay out of Usage cards.
    func testEveryServiceIsACardAndTheRetiredOnesAreGone() {
        XCTAssertEqual(LAAWidgetUsageBuilder.widgetSlots.map(\.provider), ["google-ai-pro", "codex", "claude"])
        XCTAssertEqual(LAAWidgetUsageBuilder.cardSlots.map(\.name),
                       ["AI Ultra", "ChatGPT Pro", "Claude Max", "ChatGPT Plus", "AI Ultra (Others)", "Muse", "DeepInfra", "Refuseless", "Claude API"])
        XCTAssertEqual(LAAWidgetUsageBuilder.activeCardSlots.map(\.name),
                       ["AI Ultra", "ChatGPT Pro", "Claude Max", "ChatGPT Plus", "AI Ultra (Others)", "Muse", "DeepInfra", "Refuseless"])
        XCTAssertEqual(LAAWidgetUsageBuilder.onHoldCardSlots.map(\.provider),
                       ["claude-api"])
        XCTAssertEqual(LAAWidgetUsageBuilder.onHoldCardSlots.map(\.name),
                       ["Claude API"])
        XCTAssertEqual(LAAHeldServicesCopy.sectionTitle, "On Hold")
        XCTAssertFalse(LAAWidgetUsageBuilder.slots.contains { ["liquid", "deepseek", "magnific", "opencode-go"].contains($0.provider) })
        XCTAssertFalse(WidgetUsageSnapshot.shownProviders.contains("magnific"))
        XCTAssertFalse(WidgetUsageSnapshot.shownProviders.contains("opencode-go"))
        XCTAssertNil(LAAUsageGroup(id: "provider.magnific", label: "Magnific", items: []).serviceURL)
        XCTAssertFalse(LAAWidgetUsageBuilder.slots.contains { $0.name.contains("Gemini") || $0.name.contains("(laalabx)") })
        XCTAssertEqual(LAAWidgetUsageBuilder.widgetRows.map(\.label),
                       ["AI Ultra 5h", "AI Ultra 7d", "AI Ultra 2 5h", "AI Ultra 2 7d", "ChatGPT Pro 7d", "Claude Max 5h", "Claude Max 7d"])
        XCTAssertEqual(LAAWidgetUsageBuilder.dropOrder,
                       ["provider.google-ai-pro.quota.session", "provider.google-ai-pro-ultra2.quota.session", "provider.claude.quota.session"])
        XCTAssertEqual(LAAWidgetUsageBuilder.dropSteps(for: nil), [LAAWidgetUsageBuilder.dropOrder],
                       "all five-hour rows give way together")
    }

    func testUsageMarksIdentifyTheProviderNotTheModelsItRuns() {
        let expected = ["claude": "LAAClaudeMark", "google-ai-pro": "LAAAntigravityMark", "claude-api": "LAAClaudeMark",
                        "google-ai-ultra-others": "LAAAntigravityMark", "codex": "LAAOpenAIMark", "codex-plus": "LAAOpenAIMark"]
        let appMarks = LAAWidgetUsageBuilder.slots.reduce(into: [String: String]()) { result, slot in
            result[slot.provider] = LAAUsageProviderMark.asset(for: slot.provider)
        }
        XCTAssertEqual(appMarks, expected)
        XCTAssertEqual(LAAWidgetUsageBuilder.widgetRows.map { LAAUsageProviderMark.asset(for: $0.provider) },
                       ["LAAAntigravityMark", "LAAAntigravityMark", "LAAAntigravityMark", "LAAAntigravityMark",
                        "LAAOpenAIMark", "LAAClaudeMark", "LAAClaudeMark"])
        XCTAssertEqual(LAAUsageProviderMark.asset(for: "google-ai-pro-ultra2"), "LAAAntigravityMark")
        XCTAssertEqual(LAAUsageProviderMark.asset(for: "google-ai-pro-ultra3"), "LAAAntigravityMark")
        XCTAssertEqual(LAAUsageProviderMark.asset(for: "google-ai-ultra2-others"), "LAAAntigravityMark")
        XCTAssertNil(LAAUsageProviderMark.asset(for: "google-ai-ultra02-others"))
    }

    func testIDKeyedGoogleAccountNamingSortingAndMultiUltraSplitting() throws {
        // ID-keyed parsing (never positional, never upstream label/email/Gemini).
        XCTAssertEqual(LAAWidgetUsageBuilder.googleAccountName(forItemID: "provider.google-ai-pro-ultra.quota"), "AI Ultra")
        XCTAssertEqual(LAAWidgetUsageBuilder.googleAccountName(forItemID: "provider.google-ai-pro-ultra2.quota"), "AI Ultra 2")
        XCTAssertEqual(LAAWidgetUsageBuilder.googleAccountName(forItemID: "provider.google-ai-pro-ultra3.quota"), "AI Ultra 3")
        XCTAssertEqual(LAAWidgetUsageBuilder.googleAccountName(forItemID: "provider.google-ai-pro-ultra10.quota"), "AI Ultra 10")
        XCTAssertNil(LAAWidgetUsageBuilder.googleAccountName(forItemID: "provider.google-ai-pro-sub2.quota"))
        XCTAssertNil(LAAWidgetUsageBuilder.googleAccountName(forItemID: "provider.google-ai-pro-sub3.quota"))
        XCTAssertNil(LAAWidgetUsageBuilder.googleAccountName(forItemID: "provider.google-ai-pro-sub4.quota"))
        XCTAssertNil(LAAWidgetUsageBuilder.ultraSeatNumber(forAccountID: "ultra0"))
        XCTAssertNil(LAAWidgetUsageBuilder.ultraSeatNumber(forAccountID: "ultra1"))
        XCTAssertNil(LAAWidgetUsageBuilder.ultraSeatNumber(forAccountID: "ultra02"))
        XCTAssertNil(LAAWidgetUsageBuilder.ultraSeatNumber(forAccountID: "sub2"))

        // Deterministic sort order regardless of upstream array order.
        let shuffled = try F.decode([
            F.google("ultra10", active: false, fiveHour: 40, weekly: 50, label: "Gemini u10@example.com"),
            F.google("ultra2", active: true, fiveHour: 74, weekly: 62, label: "Gemini u2@example.com"),
            F.google("ultra", active: false, fiveHour: 91, weekly: 88, label: "Gemini u1@example.com"),
            F.google("ultra3", active: false, fiveHour: 55, weekly: 44, label: "Gemini u3@example.com"),
        ])
        let sorted = LAAUsageCardModel.accounts(shuffled)
        XCTAssertEqual(sorted.map(\.id), [
            "provider.google-ai-pro-ultra.quota",
            "provider.google-ai-pro-ultra2.quota",
            "provider.google-ai-pro-ultra3.quota",
            "provider.google-ai-pro-ultra10.quota",
        ])
        let names = sorted.map(LAAUsageCardModel.accountName)
        XCTAssertEqual(names, ["AI Ultra", "AI Ultra 2", "AI Ultra 3", "AI Ultra 10"])
        XCTAssertFalse(names.contains { $0.contains("@") || $0.contains("Gemini") })
        XCTAssertEqual(LAAUsageCardModel.ultraAccounts(sorted).map(\.id), [
            "provider.google-ai-pro-ultra.quota",
            "provider.google-ai-pro-ultra2.quota",
            "provider.google-ai-pro-ultra3.quota",
            "provider.google-ai-pro-ultra10.quota",
        ])
        XCTAssertEqual(LAAUsageCardModel.additionalUltraAccounts(sorted).map(\.id), [
            "provider.google-ai-pro-ultra2.quota",
            "provider.google-ai-pro-ultra3.quota",
            "provider.google-ai-pro-ultra10.quota",
        ])
        XCTAssertTrue(LAAUsageCardModel.poolAccounts(sorted).isEmpty)
        XCTAssertEqual(LAAUsageCardModel.cardProviderID(for: sorted[0]), "google-ai-pro")
        XCTAssertEqual(LAAUsageCardModel.cardProviderID(for: sorted[1]), "google-ai-pro-ultra2")

        // Without legacy Pro rows, poolAccounts is empty so primary AI Ultra has no disclosure chevron.
        let cleanMulti = LAAUsageCardModel.accounts(try F.multiUltraItems(ultraActive: false, ultra2Active: true))
        XCTAssertTrue(LAAUsageCardModel.poolAccounts(cleanMulti).isEmpty)
        XCTAssertEqual(LAAUsageCardModel.ultraAccounts(cleanMulti).map(LAAUsageCardModel.accountName), ["AI Ultra", "AI Ultra 2"])
        XCTAssertEqual(LAAUsageCardModel.displayedAccount(cleanMulti, provider: "google-ai-pro")?.id,
                       "provider.google-ai-pro-ultra.quota")
        XCTAssertEqual(LAAUsageCardModel.displayedAccount(cleanMulti, provider: "google-ai-pro")?.active, false)
        let extra = try XCTUnwrap(LAAUsageCardModel.additionalUltraAccounts(cleanMulti).first)
        XCTAssertEqual(extra.id, "provider.google-ai-pro-ultra2.quota")
        XCTAssertEqual(extra.active, true)
        XCTAssertEqual(LAAUsageCardModel.ultraPriorityLabel(for: cleanMulti[0], in: cleanMulti), "#1")
        XCTAssertEqual(LAAUsageCardModel.ultraPriorityLabel(for: extra, in: cleanMulti), "#2")
        XCTAssertEqual(LAAUsageCardModel.activeStatusLabel(for: cleanMulti[0]), nil)
        XCTAssertEqual(LAAUsageCardModel.activeStatusLabel(for: extra), "Active")

        // Single Ultra seat omits priority number; active3p surfaces "3p Active" only when Gemini uses another seat.
        let singleUltra = try F.decode([F.google("ultra", active: true, fiveHour: 90, weekly: 80)])
        XCTAssertNil(LAAUsageCardModel.ultraPriorityLabel(for: singleUltra.first, in: singleUltra))
        XCTAssertEqual(LAAUsageCardModel.activeStatusLabel(for: singleUltra.first), "Active")
        var splitRow = F.google("ultra", active: false, fiveHour: 90, weekly: 80)
        var splitDetail = try XCTUnwrap(splitRow["detail"] as? [String: Any])
        splitDetail["active3p"] = true
        splitRow["detail"] = splitDetail
        let splitUltra = try XCTUnwrap(try F.decode([splitRow]).first)
        XCTAssertEqual(splitUltra.detail?.active3p, true)
        XCTAssertEqual(LAAUsageCardModel.activeStatusLabel(for: splitUltra), "3p Active")

        let extraWindows = LAAUsageCardModel.windows(provider: LAAUsageCardModel.cardProviderID(for: extra), item: extra, now: now)
        XCTAssertEqual(extraWindows.map(\.label), ["5h", "7d", "Claude (3p) 5h", "Claude (3p) 7d"])
        XCTAssertEqual(extraWindows.map(\.remainingPercent), [74, 62, 84, 79.5])

        // Unavailable ultra2 renders unknown windows, never 0%.
        let unavailMulti = LAAUsageCardModel.accounts(try F.multiUltraItems(ultra2Available: false))
        let unavailExtra = try XCTUnwrap(LAAUsageCardModel.additionalUltraAccounts(unavailMulti).first)
        let unavailWindows = LAAUsageCardModel.windows(provider: LAAUsageCardModel.cardProviderID(for: unavailExtra),
                                                       item: unavailExtra, now: now)
        XCTAssertEqual(unavailWindows.map(\.label), ["5h", "7d"])
        XCTAssertEqual(unavailWindows.map(\.remainingPercent), [nil, nil])
    }

    func testMultiUltraWidgetLayoutAndScalability() throws {
        // Two Ultra seats: the snapshot keeps weekly meters first and builds 7d
        // and 5h for both seats; the widget draws each account's 5h then 7d,
        // and every 5h row gives way together.
        let usage = LAAWidgetUsageBuilder.make(items: try F.multiUltraItems(), receivedAt: now)
        XCTAssertEqual(usage.meters.map(\.label), ["AI Ultra 7d", "AI Ultra 2 7d", "AI Ultra 5h", "AI Ultra 2 5h"])
        let widgetRows = LAAWidgetUsageBuilder.widgetRows(for: usage)
        XCTAssertEqual(widgetRows.map(\.label), ["AI Ultra 5h", "AI Ultra 7d", "AI Ultra 2 5h", "AI Ultra 2 7d", "ChatGPT Pro 7d", "Claude Max 5h", "Claude Max 7d"])
        XCTAssertEqual(widgetRows.map(\.provider), ["google-ai-pro", "google-ai-pro", "google-ai-pro-ultra2", "google-ai-pro-ultra2", "codex", "claude", "claude"])
        XCTAssertEqual(LAAWidgetUsageBuilder.dropSteps(for: usage),
                       [["provider.google-ai-pro.quota.session", "provider.google-ai-pro-ultra2.quota.session", "provider.claude.quota.session"]])

        let shown = LAAWidgetUsageBuilder.widgetMeters(usage)
        XCTAssertEqual(shown.map(\.remainingPercent), [91, 88, 74, 62])

        // Encoded snapshot never leaks email addresses or "Gemini".
        let encoded = String(decoding: try JSONEncoder().encode(usage), as: UTF8.self)
        XCTAssertFalse(encoded.contains("@"))
        XCTAssertFalse(encoded.contains("Gemini"))

        // Offline outage retains ultra2's last-known reading.
        let retained = LAAWidgetUsageBuilder.make(items: [], receivedAt: now.addingTimeInterval(300), previous: usage)
        XCTAssertEqual(LAAWidgetUsageBuilder.widgetMeters(retained).map(\.id), [
            "provider.google-ai-pro.quota.session",
            "provider.google-ai-pro.quota.weekly",
            "provider.google-ai-pro-ultra2.quota.session",
            "provider.google-ai-pro-ultra2.quota.weekly",
        ])
        XCTAssertTrue(LAAWidgetUsageBuilder.widgetMeters(retained).allSatisfy(\.retained))

        // A third Ultra seat joins after the first two without hardcoding.
        let triple = LAAWidgetUsageBuilder.make(items: try F.multiUltraItems(includeUltra3: true), receivedAt: now)
        XCTAssertEqual(LAAWidgetUsageBuilder.widgetRows(for: triple).map(\.label), [
            "AI Ultra 5h", "AI Ultra 7d", "AI Ultra 2 5h", "AI Ultra 2 7d", "AI Ultra 3 5h", "AI Ultra 3 7d", "ChatGPT Pro 7d", "Claude Max 5h", "Claude Max 7d"
        ])
        XCTAssertEqual(LAAWidgetUsageBuilder.widgetMeters(triple).map(\.remainingPercent), [91, 88, 74, 62, 55, 44])
        XCTAssertEqual(LAAWidgetUsageBuilder.dropOrder(for: triple), [
            "provider.google-ai-pro.quota.session", "provider.google-ai-pro-ultra2.quota.session",
            "provider.google-ai-pro-ultra3.quota.session", "provider.claude.quota.session",
        ])
    }

    func testAZeroFableStillLeavesOrdinaryClaudeAlone() throws {
        let item = LAAUsageCardModel.item("claude", in: try F.items(fable: F.fable(0.0)))
        let windows = LAAUsageCardModel.windows(provider: "claude", item: item, now: now)
        XCTAssertEqual(windows.map(\.remainingPercent), [49, 0])
        XCTAssertEqual(LAAUsageBarLevel(remainingPercent: 0), .critical)
    }

    /// AI Ultra reads the Ultra account, whichever account the pool uses
    /// (owner, 2026-11-29: the widget and the card's top rows are the same
    /// item). Accounts are never averaged and no address is carried.
    func testAIUltraReadsTheUltraAccountWhicheverIsInUse() throws {
        func google(_ active: [String: Bool]) throws -> [Double?] {
            let rows = LAAWidgetUsageBuilder.widgetMeters(LAAWidgetUsageBuilder.make(items: try F.items(googleActive: active), receivedAt: now))
            return ["provider.google-ai-pro.quota.session", "provider.google-ai-pro.quota.weekly"].map { id in
                rows.first { $0.id == id }?.remainingPercent
            }
        }
        XCTAssertEqual(try google(["sub2": true]), [91, 88])
        XCTAssertEqual(try google(["ultra": true]), [91, 88])
        XCTAssertEqual(try google([:]), [91, 88], "no account in use")
        let allRows: [[String: Any]] = F.rows()
        let filteredRows: [[String: Any]] = allRows.filter { ($0["id"] as? String) != "provider.google-ai-pro-ultra.quota" }
        let noUltra = try F.decode(filteredRows)
        let rows = LAAWidgetUsageBuilder.widgetMeters(LAAWidgetUsageBuilder.make(items: noUltra, receivedAt: now))
        XCTAssertNil(rows.first { $0.id == "provider.google-ai-pro.quota.weekly" }, "no Ultra reading is unknown, never a pool account's")
        let usage = LAAWidgetUsageBuilder.make(items: try F.items(), receivedAt: now)
        let encoded = String(decoding: try JSONEncoder().encode(usage), as: UTF8.self)
        XCTAssertFalse(encoded.contains("@"))
        XCTAssertFalse(encoded.contains("Sub2"))
        XCTAssertFalse(encoded.contains("Gemini"))
    }

    func testOldSnapshotsDecodeAndReprojectOntoTheUltraRows() throws {
        // A snapshot the seven-row widget saved (2026-11-24).
        let json = """
        {"meters":[
         {"id":"provider.codex.quota.weekly","label":"Codex","unit":"percent","amount":35,"available":true,"observedAt":785000000,"freshUntil":785000600,"stale":false,"retained":false},
         {"id":"provider.opencode-go.quota.weekly","label":"OpenCode","unit":"percent","amount":72,"available":true,"observedAt":785000000,"stale":false,"retained":false},
         {"id":"provider.claude.quota.weekly","label":"Claude","remainingPercent":12,"stale":false},
         {"id":"provider.magnific.credits","label":"Magnific","unit":"credits","amount":236025,"available":true,"observedAt":785000000,"stale":false,"retained":false,"granted":240000},
         {"id":"provider.deepseek.balance","label":"DeepSeek API","unit":"usd","amount":9,"available":true,"observedAt":785000000,"stale":false,"retained":false}
        ],"checkedAt":785000000}
        """
        let old = try JSONDecoder().decode(WidgetUsageSnapshot.self, from: Data(json.utf8))
        // OpenCode, Magnific and DeepSeek API stay out of the widget; active
        // ChatGPT Pro (codex) and Claude Max weekly rows keep their place.
        XCTAssertEqual(LAAWidgetUsageBuilder.widgetMeters(old).map(\.id), [
            "provider.codex.quota.weekly",
            "provider.claude.quota.weekly",
        ])
        // A snapshot with Ultra1/Ultra2 and Claude weekly + Fable keeps the
        // Ultra and Claude weekly rows while dropping Fable.
        func meter(_ id: String, _ amount: Double) -> WidgetUsageMeter {
            WidgetUsageMeter(id: id, label: id, unit: .percent, amount: amount, observedAt: now.addingTimeInterval(-60),
                             freshUntil: now.addingTimeInterval(540), resetsAt: nil, stale: false, retained: false)
        }
        let multi = WidgetUsageSnapshot(meters: [
            meter("provider.claude.quota.weekly", 49), meter("provider.google-ai-pro.quota.weekly", 88),
            meter("provider.google-ai-pro-ultra2.quota.weekly", 62), meter("provider.claude.quota.fable", 32),
            meter("provider.google-ai-pro.quota.session", 91), meter("provider.google-ai-pro-ultra2.quota.session", 74),
        ], checkedAt: now)
        XCTAssertEqual(LAAWidgetUsageBuilder.widgetMeters(multi).map(\.amount), [91, 88, 74, 62, 49])
        // The new snapshot reads back unchanged.
        let new = LAAWidgetUsageBuilder.make(items: try F.multiUltraItems(), receivedAt: now)
        let decoded = try JSONDecoder().decode(WidgetUsageSnapshot.self, from: JSONEncoder().encode(new))
        XCTAssertEqual(decoded, new)
        // An old snapshot as `previous` carries active widget rows forward while
        // the feed gives no fresh answer.
        let carried = LAAWidgetUsageBuilder.make(items: [], receivedAt: now, previous: WidgetUsageSnapshot(meters: [
            WidgetUsageMeter(id: "provider.claude.quota.weekly", label: "Claude Max 7d", unit: .percent, amount: 12,
                             observedAt: now.addingTimeInterval(-600), freshUntil: now, resetsAt: nil, stale: false, retained: false),
            WidgetUsageMeter(id: "provider.google-ai-pro-ultra2.quota.weekly", label: "AI Ultra 2 7d", unit: .percent, amount: 62,
                             observedAt: now.addingTimeInterval(-600), freshUntil: now, resetsAt: nil, stale: false, retained: false),
        ], checkedAt: now))
        XCTAssertEqual(carried.meters.map(\.id), [
            "provider.google-ai-pro-ultra2.quota.weekly",
            "provider.claude.quota.weekly",
        ])
        XCTAssertEqual(carried.meters.first?.retained, true)
    }

    /// When Ultra2 answers without its 5h window, the old 5h number is not
    /// kept; when Ultra2 does not answer, its last readings are kept, marked past.
    func testRetentionOnlyCoversAnUnansweredProvider() throws {
        let first = LAAWidgetUsageBuilder.make(items: try F.multiUltraItems(), receivedAt: now)
        let later = now.addingTimeInterval(60)
        var rows = F.multiUltraRows()
        rows[2] = F.quota("google-ai-pro-ultra2", label: "Google Ultra2",
                          windows: [F.window("週間", 60, minutes: 10_080, reset: 3 * 86_400)],
                          group: "google-ai-pro", active: false)
        let noFiveHour = LAAWidgetUsageBuilder.make(items: try F.decode(rows), receivedAt: later, previous: first)
        let fiveHour = try XCTUnwrap(noFiveHour.meters.first { $0.id == "provider.google-ai-pro-ultra2.quota.session" })
        XCTAssertFalse(fiveHour.available)
        let failed = LAAWidgetUsageBuilder.make(items: try F.multiUltraItems(ultra2Available: false), receivedAt: later, previous: first)
        let kept = failed.meters.filter { $0.id.hasPrefix("provider.google-ai-pro-ultra2.") }
        XCTAssertEqual(kept.map(\.amount).sorted(), [62, 74])
        XCTAssertTrue(kept.allSatisfy(\.retained))
    }

    func testBarThresholds() {
        XCTAssertEqual([nil, 100, 25, 24.9, 10, 9.99, 0].map(LAAUsageBarLevel.init(remainingPercent:)),
                       [.unknown, .normal, .normal, .caution, .caution, .critical, .critical])
        XCTAssertEqual(LAAUsageBarLevel(remainingPercent: .nan), .unknown)
    }

    // MARK: Cards

    /// AI Ultra (Others): every metered extra keeps its row; a value comes
    /// with its fetch time, the month spend reads against its cap, and an
    /// unknown one reads 「未取得」 over an empty bar, never 0.
    func testBenefitRows() throws {
        func row(_ key: String, _ value: Double?, unit: String, detail: [String: Any] = [:]) -> [String: Any] {
            var item: [String: Any] = ["id": "provider.google-ai-ultra-others.\(key)", "kind": "balance", "label": key,
                "unit": unit, "source": "codexbar-usage-proxy", "observedAt": F.iso(-3600),
                "availability": value == nil ? "unavailable" : "available", "stale": false, "estimated": false,
                "expired": false, "group": "google-ai-ultra-others", "groupName": "AI Ultra (Others)", "detail": detail]
            item["value"] = value ?? NSNull()
            if value == nil { item["nullReason"] = "auth_required" }
            return item
        }
        let items = try F.decode([
            row("api-credit", 17358.03, unit: "jpy", detail: ["grantedAmount": 17393, "expiresOnUtc": "2027-10-14"]),
            row("month-spend", 3000, unit: "jpy", detail: ["grantedAmount": 15000]),
            row("flow", 18000, unit: "credits", detail: ["grantedAmount": 25000]),
            row("flow-music", nil, unit: "credits"),
            ["id": "provider.google-ai-ultra-others.colab", "kind": "balance", "label": "colab",
             "unit": "CU", "source": "codexbar-usage-proxy", "observedAt": F.iso(-110_000),
             "availability": "available", "stale": false, "estimated": false, "expired": false,
             "group": "google-ai-ultra-others", "groupName": "AI Ultra (Others)", "value": 1500, "detail": ["grantedAmount": 2000]],
            ["id": "provider.google-ai-ultra-others.prepaid", "kind": "balance", "label": "prepaid",
             "unit": "jpy", "source": "codexbar-usage-proxy", "observedAt": F.iso(-90_000),
             "availability": "available", "stale": false, "estimated": false, "expired": false,
             "group": "google-ai-ultra-others", "groupName": "AI Ultra (Others)", "value": 800, "detail": [:]],
        ])
        let rows = LAAUsageCardModel.benefits(items, now: now)
        XCTAssertEqual(rows.map(\.label), ["API credit", "Flow", "Flow Music", "Colab", "Storage"])
        XCTAssertTrue(LAAUsageCardModel.additionalBenefitSeats(items).isEmpty)
        XCTAssertEqual(rows[0].amount, "¥17,358")
        XCTAssertEqual(try XCTUnwrap(rows[0].fraction), 17358.03 / 17393, accuracy: 0.0001)
        XCTAssertEqual(rows[0].note, "Expires 2027/10/14 · 1h Ago")
        XCTAssertFalse(rows[0].isStale)
        XCTAssertEqual(rows[1].amount, "18,000 / 25,000 credits")
        XCTAssertEqual(try XCTUnwrap(rows[1].fraction), 18000.0 / 25000.0, accuracy: 0.0001)
        XCTAssertEqual(rows[3].amount, "1,500 / 2,000 CU")
        XCTAssertEqual(try XCTUnwrap(rows[3].fraction), 1500.0 / 2000.0, accuracy: 0.0001)
        XCTAssertTrue(rows[3].isStale, "a daily reading that missed the next run (30h) stands out as stale")
        XCTAssertEqual(rows[3].note, "Stale · 1d Ago")
        XCTAssertEqual(LAACapacityBytes.text(30e12), "30 TB", "Google One sells decimal terabytes")
        XCTAssertEqual(LAACapacityBytes.text(0.52e9), "520 MB")
        XCTAssertEqual(LAACapacityBytes.text(1e30), LAAWidgetUsageBuilder.notFetched, "a value past Int64 never traps")
        for unknown in [rows[2], rows[4]] {
            XCTAssertNil(unknown.amount); XCTAssertNil(unknown.fraction); XCTAssertFalse(unknown.isKnown)
        }
    }

    /// Magnific, Claude API and Refuseless are cards with one amount.
    func testAmountCards() throws {
        let items = try F.decode([
            ["id": "provider.claude-api.balance", "kind": "balance", "label": "Claude API", "value": 160.24, "unit": "usd",
             "source": "codexbar-usage-proxy", "observedAt": F.iso(-86_400 * 15), "availability": "available",
             "stale": false, "estimated": false, "expired": false,
             "detail": ["sourceKind": "verified", "grantedAmount": 160.25, "expiresOnUtc": "2099-12-13"]],
            ["id": "provider.refuseless.balance", "kind": "balance", "label": "Refuseless", "value": NSNull(), "unit": "usd",
             "source": "codexbar-usage-proxy", "observedAt": NSNull(), "availability": "unavailable",
             "stale": false, "estimated": false, "expired": false, "nullReason": "not_configured"],
        ])
        let claudeAPI = LAAUsageCardModel.amount(provider: "claude-api", items: items, now: now)
        XCTAssertEqual(claudeAPI.amount, "$160.24")
        XCTAssertEqual(claudeAPI.note, "Expires 2099/12/13")
        let refuseless = LAAUsageCardModel.amount(provider: "refuseless", items: items, now: now)
        XCTAssertNil(refuseless.amount, "unconfigured Refuseless is unknown, never $0")
        XCTAssertEqual(refuseless.unreadLabel, "未設定")
        XCTAssertEqual(refuseless.note, "APIキー未設定（設定後に残高を表示）")
        XCTAssertEqual(LAAUsageGroup.billingURL(for: "provider.refuseless.balance")?.absoluteString,
                       "https://refuseless.com/console/billing")
        XCTAssertEqual(LAAUsageCardModel.fetched(items[0], now: now), "15d Ago")

        // Configured Refuseless balance renders cleanly when an API key is restored later.
        let configuredItems = try F.decode([
            ["id": "provider.refuseless.balance", "kind": "balance", "label": "Refuseless", "value": 12.50, "unit": "usd",
             "source": "codexbar-usage-proxy", "observedAt": F.iso(-120), "availability": "available",
             "stale": false, "estimated": false, "expired": false,
             "detail": ["sourceKind": "live", "grantedAmount": 20.0]],
        ])
        let configuredRefuseless = LAAUsageCardModel.amount(provider: "refuseless", items: configuredItems, now: now)
        XCTAssertEqual(configuredRefuseless.amount, "$12.50")
        XCTAssertEqual(try XCTUnwrap(configuredRefuseless.amountFraction), 0.625, accuracy: 0.001)
        XCTAssertNil(configuredRefuseless.unreadLabel)

        // Active DeepInfra prepaid balance ($20.00 grant, periodic /payment/checklist fetch, Auto Top-Up OFF).
        let deepinfraItems = try F.decode([
            ["id": "provider.deepinfra.balance", "kind": "balance", "label": "DeepInfra", "value": 9.52, "unit": "usd",
             "source": "codexbar-usage-proxy", "observedAt": F.iso(-60), "availability": "available",
             "stale": false, "estimated": false, "expired": false,
             "detail": ["sourceKind": "live", "grantedAmount": 20.0]],
        ])
        let deepinfra = LAAUsageCardModel.amount(provider: "deepinfra", items: deepinfraItems, now: now)
        XCTAssertEqual(deepinfra.amount, "$9.52")
        XCTAssertEqual(try XCTUnwrap(deepinfra.amountFraction), 0.476, accuracy: 0.001)
        XCTAssertNil(deepinfra.unreadLabel)

        let deepinfraDown = try F.decode([
            ["id": "provider.deepinfra.balance", "kind": "balance", "label": "DeepInfra", "value": NSNull(), "unit": "usd",
             "source": "codexbar-usage-proxy", "observedAt": NSNull(), "availability": "unavailable",
             "stale": false, "estimated": false, "expired": false, "nullReason": "fetch_failed"],
        ])
        let deepinfraUnavailable = LAAUsageCardModel.amount(provider: "deepinfra", items: deepinfraDown, now: now)
        XCTAssertNil(deepinfraUnavailable.amount, "unavailable DeepInfra balance is unknown, never $0")
    }

    func testCardWindows() throws {
        let items = try F.items()
        let codex = LAAUsageCardModel.windows(provider: "codex", item: LAAUsageCardModel.item("codex", in: items), now: now)
        XCTAssertEqual(codex.map(\.label), ["7d"], "only the windows Codex reports")
        let claude = LAAUsageCardModel.windows(provider: "claude", item: LAAUsageCardModel.item("claude", in: items), now: now)
        XCTAssertEqual(claude.map(\.label), ["7d", "Mythos"])
        XCTAssertEqual(claude.map(\.remainingPercent), [49, 32])
        let noFable = LAAUsageCardModel.windows(provider: "claude", item: LAAUsageCardModel.item("claude", in: try F.items(fable: nil)), now: now)
        XCTAssertEqual(noFable.map(\.remainingPercent), [49, nil], "Fable keeps its place, unknown")
        let missing = LAAUsageCardModel.windows(provider: "codex", item: nil, now: now)
        XCTAssertEqual(missing.map(\.label), ["5h", "7d"])
        XCTAssertTrue(missing.allSatisfy { $0.remainingPercent == nil && $0.resetsAt == nil })
        // Past its reset a window is unknown, not its old share.
        let afterReset = LAAUsageCardModel.windows(provider: "claude", item: LAAUsageCardModel.item("claude", in: items),
                                                   now: now.addingTimeInterval(5 * 86_400))
        XCTAssertNil(afterReset[0].remainingPercent)
        XCTAssertNil(afterReset[1].remainingPercent)
        // AI Ultra: legacy Pro accounts (sub2-4) are retired and never appear in poolAccounts.
        let accounts = LAAUsageCardModel.accounts(items)
        let top = try XCTUnwrap(LAAUsageCardModel.displayedAccount(accounts, provider: "google-ai-pro"))
        XCTAssertEqual(top.id, "provider.google-ai-pro-ultra.quota")
        XCTAssertEqual(LAAUsageCardModel.windows(provider: "google-ai-pro", item: top, now: now).map(\.remainingPercent), [91, 88])
        XCTAssertTrue(LAAUsageCardModel.poolAccounts(accounts).isEmpty)
        // The widget's AI Ultra rows read the same account as the card's top.
        let widget = LAAWidgetUsageBuilder.make(items: items, receivedAt: now).meters
        XCTAssertEqual(widget.first { $0.id == "provider.google-ai-pro.quota.weekly" }?.remainingPercent, 88)
        // OpenCode: 5h, 7d and Monthly, unknown when not reported.
        let openCode = LAAUsageCardModel.windows(provider: "opencode-go", item: LAAUsageCardModel.item("opencode-go", in: items), now: now)
        XCTAssertEqual(openCode.map(\.label), ["5h", "7d", "Monthly"])
        XCTAssertEqual(openCode.map(\.remainingPercent), [nil, 72, nil])
    }

    func testGoogleThirdPartyWindowsDecodeOnUltraAndProAndRejectMalformedOrForeign() throws {
        let rows: [[String: Any]] = [
            F.google("ultra", active: false, fiveHour: 63.6, weekly: 66.9, thirdParty: F.thirdParty(98.8, 99.4)),
            F.google("sub2", active: false, fiveHour: 0, weekly: 0, thirdParty: F.thirdParty(88.2, 94.1, fiveReset: nil)),
            F.google("sub3", active: false, fiveHour: 0, weekly: 0, thirdParty: "broken"),
            F.google("sub4", active: false, fiveHour: 100, weekly: 90, thirdParty: F.thirdParty(nil, 0)),
            F.quota("claude", label: "Claude", windows: [F.window("Session", 80, minutes: 300)], thirdParty: F.thirdParty(50, 50)),
        ]
        let items = try F.decode(rows)
        let ultra = try XCTUnwrap(items.first { $0.id == "provider.google-ai-pro-ultra.quota" })
        let sub2 = try XCTUnwrap(items.first { $0.id == "provider.google-ai-pro-sub2.quota" })
        let sub3 = try XCTUnwrap(items.first { $0.id == "provider.google-ai-pro-sub3.quota" })
        let sub4 = try XCTUnwrap(items.first { $0.id == "provider.google-ai-pro-sub4.quota" })
        let claudeItem = try claude(items)
        XCTAssertEqual(ultra.thirdPartyWindows(at: now).map(\.remainingPercent), [98.8, 99.4])
        XCTAssertEqual(LAAUsageCardModel.windows(provider: "google-ai-pro", item: sub2, now: now).map(\.label),
                       ["5h", "7d", "Claude (3p) 5h", "Claude (3p) 7d"])
        XCTAssertEqual(LAAUsageCardModel.windows(provider: "google-ai-pro", item: sub2, now: now).map(\.remainingPercent),
                       [0, 0, 88.2, 94.1])
        XCTAssertEqual(LAAUsageCardModel.windows(provider: "google-ai-pro", item: sub4, now: now).map(\.label),
                       ["5h", "7d", "Claude (3p) 7d"],
                       "disabled/absent 3p-5h omits cleanly instead of synthesizing 未取得")
        XCTAssertEqual(LAAUsageCardModel.windows(provider: "google-ai-pro", item: sub4, now: now).map(\.remainingPercent),
                       [100, 90, 0])
        XCTAssertTrue(sub3.thirdPartyWindows(at: now).isEmpty)
        XCTAssertTrue(claudeItem.thirdPartyWindows(at: now).isEmpty)
        // Round-trip through JSON coding preserves thirdPartyWindows, and widget slots stay unchanged.
        let recoded = try JSONDecoder().decode([LAAUsageItem].self, from: JSONEncoder().encode(items))
        XCTAssertEqual(recoded[1].thirdPartyWindows(at: now).map(\.remainingPercent), [88.2, 94.1])
        XCTAssertEqual(LAAWidgetUsageBuilder.widgetSlots.map(\.provider), ["google-ai-pro", "codex", "claude"])
    }

    /// AI Ultra 2 (Others) (2026-12-09 / 2026-12-14): the second account's extras are their
    /// own card after AI Ultra (Others), read from `google-ai-ultra2-others` only; Colab is
    /// omitted from AI Ultra (Others) because Colab has its own dedicated card.
    func testEachUltraAccountHasItsOwnOthersCard() throws {
        let items = try F.decode(F.benefitRows(seat: 1) + F.benefitRows(seat: 2, flow: nil, apiCredit: nil))
        XCTAssertEqual(LAAUsageCardModel.additionalBenefitSeats(items), [2])
        XCTAssertEqual(LAAWidgetUsageBuilder.benefitsGroup(seat: 2), "google-ai-ultra2-others")
        XCTAssertEqual(LAAWidgetUsageBuilder.benefitsDisplayName(seat: 2), "AI Ultra 2 (Others)")
        XCTAssertEqual(LAAWidgetUsageBuilder.benefitsSeat(forGroup: "google-ai-ultra-others"), 1)
        XCTAssertEqual(LAAWidgetUsageBuilder.benefitsSeat(forGroup: "google-ai-ultra10-others"), 10)
        for bad in ["google-ai-ultra1-others", "google-ai-ultra02-others", "google-ai-ultrax-others", "google-ai-pro"] {
            XCTAssertNil(LAAWidgetUsageBuilder.benefitsSeat(forGroup: bad), bad)
        }
        let first = LAAUsageCardModel.benefits(items, now: now)
        let second = LAAUsageCardModel.benefits(items, now: now, group: "google-ai-ultra2-others")
        XCTAssertEqual(first.map(\.label), ["API credit", "Flow", "Flow Music", "Storage"])
        XCTAssertEqual(first.map(\.label), second.map(\.label))
        XCTAssertFalse(first.contains { $0.id == "colab" || $0.label == "Colab" })
        XCTAssertEqual(first.prefix(3).map(\.amount), ["¥17,358", "18,000 / 25,000 credits", nil])
        XCTAssertEqual(second.prefix(3).map(\.amount), [nil, nil, nil])
        XCTAssertTrue([first[3], second[3]].allSatisfy { $0.amount?.hasPrefix("Free ") == true })
        // Without any second account's extras, only the first card stands.
        XCTAssertTrue(LAAUsageCardModel.additionalBenefitSeats(try F.decode(F.benefitRows(seat: 1))).isEmpty)
    }

    /// Owner 2026-12-11 (「flowとかUltra2はusageにない」): every AI Ultra (Others)
    /// card opens by default so Flow and Colab of both accounts are on screen,
    /// and an unread Flow says why (Bridge's code-owned reason) under 「Unknown」.
    func testOthersCardsOpenByDefaultAndUnreadFlowSaysWhy() throws {
        let ultra1 = "provider.google-ai-ultra-others", ultra2 = "provider.google-ai-ultra2-others"
        XCTAssertTrue(LAAUsageCardModel.benefitsOpen(ultra1, collapsed: ""))
        XCTAssertTrue(LAAUsageCardModel.benefitsOpen(ultra2, collapsed: ""))
        let closed = LAAUsageCardModel.toggledBenefits(ultra2, collapsed: "")
        XCTAssertEqual(closed, ultra2)
        XCTAssertFalse(LAAUsageCardModel.benefitsOpen(ultra2, collapsed: closed))
        XCTAssertTrue(LAAUsageCardModel.benefitsOpen(ultra1, collapsed: closed), "closing one card leaves the other open")
        XCTAssertEqual(LAAUsageCardModel.toggledBenefits(ultra2, collapsed: closed), "")

        var rows = F.benefitRows(seat: 2, flow: nil, apiCredit: 15921)
        rows[1]["nullReason"] = "auth_required"
        rows[1]["detail"] = ["reasonCode": "flow_terms_pending"]
        rows[2]["detail"] = ["reasonCode": "music_single_session"]
        let items = try F.decode(F.benefitRows(seat: 1) + rows)
        XCTAssertEqual(items.first { $0.id == "provider.google-ai-ultra2-others.flow" }?.detail?.reasonCode, "flow_terms_pending")
        let second = LAAUsageCardModel.benefits(items, now: now, group: "google-ai-ultra2-others")
        XCTAssertNil(second[1].amount, "an unread Flow is unknown, never 0")
        XCTAssertEqual(second[1].note, "Flowの利用規約に未同意（このアカウントで同意後に計測）")
        XCTAssertEqual(second[2].note, "AI Ultra側で計測（ブラウザで1アカウントのみ）")
        let first = LAAUsageCardModel.benefits(items, now: now)
        XCTAssertEqual(first[1].amount, "18,000 / 25,000 credits")
        XCTAssertEqual(first[2].note, "未設定", "without a reason code the null reason speaks")
        XCTAssertFalse(first[1].note?.contains("未同意") ?? false, "a read value carries no hint")
    }

    /// Owner 2026-12-11 (「Stale」「未取得」が残る): a reading taken after 06:00 is not
    /// stale before the next morning's run, and an unread extra with a known reason says it.
    func testDailyReadingsStayCurrentUntilTheNextRunAndUnreadValuesNameTheirReason() throws {
        var rows = F.benefitRows(seat: 2, flow: nil)
        rows[0]["observedAt"] = F.iso(-25 * 3600)  // read 06:38 yesterday, today's run is due
        rows[1]["nullReason"] = "auth_required"
        rows[1]["detail"] = ["reasonCode": "flow_terms_pending"]
        rows[2]["detail"] = ["reasonCode": "music_single_session"]
        let second = LAAUsageCardModel.benefits(try F.decode(rows), now: now, group: "google-ai-ultra2-others")
        XCTAssertFalse(second[0].isStale)
        XCTAssertFalse(second[0].note?.contains(LAACopy.Usage.stale) ?? false)
        XCTAssertEqual(second[1].unreadLabel, "規約同意待ち")
        XCTAssertEqual(second[2].unreadLabel, "Ultra 1で計測")
        XCTAssertNil(second[0].unreadLabel, "a read value has no unread label")
        let plain = LAAUsageCardModel.benefits(try F.decode(F.benefitRows(seat: 1)), now: now)
        XCTAssertEqual(plain[2].unreadLabel, "未設定")
        XCTAssertEqual(LAAUsageCardModel.unreadLabel(try F.decode([F.benefitRows(seat: 1)[2].merging(
            ["nullReason": "fetch_failed"]) { $1 }]).first), nil, "a plain failed read keeps 「未取得」")
    }

    /// Web Gemini (2026-12-11): each AI Ultra (N) (Others) card ends with its own
    /// account's Gemini app Task meter, 5h and 7d, remaining with the reset time.
    func testWebGeminiRowsSitInEachUltraOthersCard() throws {
        func web(_ seat: Int, _ key: String, _ value: Double?, reset: TimeInterval?, reason: String? = nil) -> [String: Any] {
            let group = seat == 1 ? "google-ai-ultra-others" : "google-ai-ultra\(seat)-others"
            var item: [String: Any] = ["id": "provider.\(group).\(key)", "kind": "quota", "label": key, "unit": "percent",
                "source": "codexbar-usage-proxy", "observedAt": value == nil ? NSNull() : F.iso(-600),
                "availability": value == nil ? "unavailable" : "available", "stale": false, "estimated": false,
                "expired": false, "group": group, "groupName": "x", "value": value ?? NSNull()]
            if let value {
                item["detail"] = ["sourceKind": "gemini-web", "windows": [["label": key.hasSuffix("5h") ? "5h" : "7d",
                    "remainingPercent": value, "resetsAt": reset.map { F.iso($0) as Any } ?? NSNull(),
                    "windowMinutes": key.hasSuffix("5h") ? 300 : 10080]]]
            } else {
                item["nullReason"] = "freshness_unknown"
                item["detail"] = ["reasonCode": (reason as Any?) ?? NSNull()]
            }
            return item
        }
        let items = try F.decode(F.benefitRows(seat: 1) + F.benefitRows(seat: 2) + [
            web(1, "gemini-web-5h", 99, reset: 3600), web(1, "gemini-web-weekly", 100, reset: 2 * 86_400),
            web(2, "gemini-web-5h", nil, reset: nil, reason: "gemini_web_refresh_pending"),
            web(2, "gemini-web-weekly", 63, reset: -60),
        ])
        let first = LAAUsageCardModel.benefits(items, now: now)
        XCTAssertEqual(first.map(\.label), ["API credit", "Flow", "Flow Music", "Storage", "Gemini Web 5h", "Gemini Web 7d"])
        XCTAssertEqual(first[4].remainingPercent, 99)
        XCTAssertEqual(first[4].resetsAt, LAAUsageItem.date(F.iso(3600)))
        XCTAssertEqual(first[5].remainingPercent, 100)
        let second = LAAUsageCardModel.benefits(items, now: now, group: "google-ai-ultra2-others")
        XCTAssertNil(second[4].remainingPercent, "a reading waiting for its refresh is never a stale number")
        XCTAssertEqual(second[4].unreadLabel, "更新待ち")
        XCTAssertEqual(second[4].note, LAAUsageCardModel.geminiWebRefreshHint)
        XCTAssertNil(second[5].remainingPercent, "a window whose reset passed since the read waits too")
        XCTAssertEqual(second[5].unreadLabel, "更新待ち")
        let without = LAAUsageCardModel.benefits(try F.decode(F.benefitRows(seat: 1)), now: now)
        XCTAssertEqual(without.count, 4, "a feed without Web Gemini adds no 「未取得」 rows and omits Colab")
    }

    /// ChatGPT (Pi) and Refuseless stopped reading (2026-12-11): their On Hold cards
    /// stand only while the feed lists them, never as a permanent 「未取得」.
    func testOnHoldCardsStandOnlyWhileTheFeedListsThem() throws {
        let items = try F.items()
        let listed = LAAUsageCardModel.listedOnHoldSlots(items).map(\.provider)
        for provider in listed {
            XCTAssertTrue(items.contains { $0.id.hasPrefix("provider.\(provider).") }, provider)
        }
        let withoutHeld = items.filter { !$0.id.hasPrefix("provider.codex.") && !$0.id.hasPrefix("provider.refuseless.") }
        let shown = LAAUsageCardModel.listedOnHoldSlots(withoutHeld).map(\.provider)
        XCTAssertFalse(shown.contains("codex"))
        XCTAssertFalse(shown.contains("refuseless"))
        XCTAssertEqual(shown, LAAWidgetUsageBuilder.onHoldCardSlots.map(\.provider).filter { provider in
            withoutHeld.contains { $0.id.hasPrefix("provider.\(provider).") }
        })
    }

    /// Muse (2026-11-26): the three Free accounts the harness switches
    /// between, each with its weekly allowance; an unread or signed-out
    /// account reads unknown, never 0, and the widget keeps its six rows.
    func testMuseCardConsolidatesToSingleUnifiedEntry() throws {
        let items = try F.items()
        let selected = try XCTUnwrap(LAAUsageCardModel.item("muse", in: items))
        XCTAssertEqual(selected.label, "Muse1")
        let shown = LAAUsageCardModel.windows(provider: "muse", item: selected, now: now)
        XCTAssertEqual(shown.map(\.label), ["7d"])
        XCTAssertEqual(shown.map(\.remainingPercent), [94])
        XCTAssertNil(shown[0].resetsAt, "Muse names a day, not a time: no reset is made up")
        // Unified bridge row `provider.muse.quota` also resolves directly.
        let unified = try F.decode([F.quota("muse", label: "Muse", windows: [F.window("週間", 82, minutes: 10_080, reset: nil)])])
        XCTAssertEqual(LAAUsageCardModel.item("muse", in: unified)?.id, "provider.muse.quota")
        XCTAssertEqual(LAAUsageCardModel.windows(provider: "muse", item: unified.first, now: now).map(\.remainingPercent), [82])
        XCTAssertFalse(LAAWidgetUsageBuilder.widgetSlots.contains { $0.provider == "muse" })
        XCTAssertNil(LAAUsageGauge.lowestWeeklyRemaining(unified), "Muse does not move Work's gauge")
    }

    func testResetText() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let base = LAAUsageItem.date("2026-11-25T00:00:00Z")! // 09:00 JST
        XCTAssertEqual(LAAUsageResetText.full(base.addingTimeInterval(9 * 3600), now: base, calendar: calendar), "18:00")
        XCTAssertEqual(LAAUsageResetText.full(base.addingTimeInterval(3 * 86_400), now: base, calendar: calendar), "11/28 9:00")
        XCTAssertEqual(LAAUsageResetText.short(base.addingTimeInterval(20 * 3600), now: base, calendar: calendar), "5:00")
        XCTAssertEqual(LAAUsageResetText.short(base.addingTimeInterval(3 * 86_400), now: base, calendar: calendar), "11/28")
    }

    // MARK: Banned copy

    static let banned = ["取得" + "できません", "最終" + "取得", "に" + "戻る"]

    func testNoBannedCopyInAnyUsageText() throws {
        var texts = [LAAUsageProblem.failed, .bridge(.unavailable), .bridge(.networkUnreachable), .bridge(.forbidden),
                  .bridge(.unauthorized), .bridge(.revoked)].map(\.japaneseText)
        texts += [LAAWidgetUsageBuilder.aiUltraOthersName, LAACopy.Usage.accounts, LAACopy.Usage.updated, LAACopy.Usage.lapsed]
        let reset = now.addingTimeInterval(3600)
        texts += [LAAUsageResetText.full(reset, now: now), LAAUsageResetText.short(reset, now: now)]
        for text in texts { for word in Self.banned { XCTAssertFalse(text.contains(word), "\(text) contains \(word)") } }
    }

    /// The Usage sources this lane owns carry none of the banned words.
    func testNoBannedCopyInTheUsageSources() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let files = ["Conduit/LAA/Usage/LAAUsageView.swift", "Conduit/LAA/Usage/LAAUsageCards.swift",
                     "Conduit/LAA/Usage/LAAUsageState.swift", "Conduit/LAA/Usage/LAAUsageModels.swift",
                     "Conduit/LAA/Design/LAAOnHoldSection.swift",
                     "Shared/Widgets/LAAWidgetUsageBuilder.swift", "Shared/Widgets/LAAUsageReading.swift",
                     "ConduitWidgets/LAA/LAAEmployeeWidgetViews.swift"]
        for file in files {
            guard let text = try? String(contentsOf: root.appendingPathComponent(file), encoding: .utf8) else {
                throw XCTSkip("sources are not readable from this test host")
            }
            for word in Self.banned { XCTAssertFalse(text.contains(word), "\(file) contains \(word)") }
        }
    }

    /// Owner 2026-12-05: Medium Usage widget must not render ▲ (`LAAShape.attention`)
    /// and scales its numeric display down to ~11pt with a smaller % unit while leaving
    /// main-app `LAAComponentToken.ProviderCard.windowValue` untouched.
    func testWidgetNumericScaleDecoupledFromAppAndNoWarningTriangle() throws {
        XCTAssertEqual(LAAComponentToken.ProviderCard.windowValue, 13, "main app card value size stays untouched")
        #if LAA_WIDGET_TEST
        XCTAssertEqual(LAAWidgetUsageColumn.widgetReadingBaseSize, 11)
        XCTAssertLessThan(LAAWidgetUsageColumn.widgetReadingBaseSize, LAAComponentToken.ProviderCard.windowValue)
        XCTAssertLessThan(LAAWidgetUsageColumn.widgetPercentBaseSize, LAAWidgetUsageColumn.widgetReadingBaseSize)
        XCTAssertLessThan(LAAWidgetUsageColumn.widgetValueColumnWidth, 36)
        #endif
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let widgetSource = root.appendingPathComponent("ConduitWidgets/LAA/LAAEmployeeWidgetViews.swift")
        if let text = try? String(contentsOf: widgetSource, encoding: .utf8) {
            XCTAssertFalse(text.contains("LAAShape.attention"), "widget must not render warning triangle")
            XCTAssertFalse(text.contains("Text(verbatim: \"▲"), "widget must not render literal ▲")
        }
    }

    func testColabReadyWarmingAndExpiredSnapshot() throws {
        XCTAssertNil(LAAColabDisplay(items: [], now: now))
        let row: [String: Any] = [
            "id": "provider.colab.status", "kind": "status", "source": "bridge-haru",
            "label": "Colab", "unit": "count", "value": 1, "availability": "available",
            "stale": false, "estimated": false, "expired": false, "observedAt": F.iso(0),
            "detail": ["status": "ready", "gpu": "A100", "haruModel": "haru-122b", "activeAccount": "ultra2",
                       "monthCU": 12.5, "monthlyCapCU": 3800, "freshUntil": F.iso(30)] as [String: Any],
        ]
        let items = try F.decode([row])
        let live = try XCTUnwrap(LAAColabDisplay(items: items, now: now))
        XCTAssertEqual(live.runtime, "Haru 122B · A100 · Ultra 2")
        XCTAssertNil(live.usage, "Haru monthly usage line removed (owner 2026-12-14)")
        let old = try XCTUnwrap(LAAColabDisplay(items: items, now: now.addingTimeInterval(31)))
        XCTAssertNil(old.runtime)
        XCTAssertNil(old.usage)
        var warming = row
        warming["detail"] = ["status": "starting", "gpu": "L4"]
        warming["value"] = 0
        XCTAssertEqual(LAAColabDisplay(items: try F.decode([warming]), now: now)?.runtime, "Haru · L4")
    }

    // MARK: Pi Google AI Ultra operational status (2026-12-13)

    private func piGoogleRow(
        status: String = "exhausted",
        reasonCode: String? = "monthly_third_party_allowance_exhausted",
        fallbackActive: Bool = true,
        fallbackAvailable: Bool? = true,
        activeSessions: Int = 0,
        concurrencyCap: Int = 0,
        resetsAt: TimeInterval? = 3600,
        accounts: [[String: Any]]? = nil,
        available: Bool = true
    ) -> [String: Any] {
        var row: [String: Any] = [
            "id": "provider.pi-google.status",
            "kind": "status",
            "label": "Pi Google",
            "unit": "count",
            "source": "codexbar-usage-proxy",
            "stale": false,
            "estimated": false,
            "expired": false,
        ]
        if available {
            var detail: [String: Any] = [
                "sourceKind": "pi-google-pool",
                "status": status,
                "fallbackActive": fallbackActive,
                "activeSessions": activeSessions,
                "maxConcurrent": 6,
                "concurrencyCap": concurrencyCap,
                "perAccountCap": 3,
                "availableSlots": max(0, concurrencyCap - activeSessions),
                "meterAvailable": false,
                "freshUntil": F.iso(540),
            ]
            if let reasonCode { detail["reasonCode"] = reasonCode }
            if fallbackActive { detail["fallbackProvider"] = "antigravity" }
            if let fallbackAvailable { detail["fallbackAvailable"] = fallbackAvailable }
            if let resetsAt { detail["resetsAt"] = F.iso(resetsAt) }
            if let accounts { detail["accounts"] = accounts }
            row["value"] = Double(activeSessions)
            row["observedAt"] = F.iso(-60)
            row["availability"] = "available"
            row["detail"] = detail
        } else {
            row["value"] = NSNull()
            row["observedAt"] = NSNull()
            row["availability"] = "unavailable"
            row["nullReason"] = "fetch_failed"
        }
        return row
    }

    func testPiGoogleExhaustedDisplaysFallbackResetAndHonestNoMeterNote() throws {
        let accounts: [[String: Any]] = [
            [
                "id": "ultra", "label": "AI Ultra", "state": "exhausted",
                "signedIn": true, "ready": false, "activeSessions": 0, "perAccountCap": 3,
                "cooldownUntil": F.iso(3600), "cooldownKind": "quota_exhausted",
                "cooldownReason": "monthly_third_party_allowance_exhausted",
            ],
            [
                "id": "ultra2", "label": "AI Ultra 2", "state": "exhausted",
                "signedIn": true, "ready": false, "activeSessions": 0, "perAccountCap": 3,
                "cooldownUntil": F.iso(3600), "cooldownKind": "quota_exhausted",
                "cooldownReason": "monthly_third_party_allowance_exhausted",
            ],
        ]
        let items = try F.decode([piGoogleRow(accounts: accounts)])
        let display = try XCTUnwrap(LAAUsageCardModel.piGoogleStatus(in: items, now: now))
        XCTAssertEqual(display.badgeText, "上限到達")
        XCTAssertEqual(display.tone, .critical)
        XCTAssertEqual(display.fallbackText, "Antigravity へ自動フォールバック中")
        XCTAssertEqual(display.summaryText, "月次サードパーティ枠到達")
        XCTAssertNotNil(display.resetsAt)
        XCTAssertEqual(display.meterNote, "残量% APIなし（状態・実行枠・解除予定を表示）")
        XCTAssertEqual(display.accounts.map(\.label), ["AI Ultra", "AI Ultra 2"])
        XCTAssertEqual(display.accounts.map(\.stateText), ["上限到達", "上限到達"])
        XCTAssertEqual(display.accounts.map(\.sessionsText), ["実行 0/3", "実行 0/3"])
        XCTAssertEqual(LAAUsageProviderMark.asset(for: "pi-google"), "LAAPiMark")
        // Pi Google status never drives Work's weekly percentage gauge or widget slots.
        XCTAssertNil(LAAUsageGauge.lowestWeeklyRemaining(items))
    }

    func testPiGoogleOpenActiveSessionsAndPastResetTransitionsCleanly() throws {
        let openAccounts: [[String: Any]] = [
            [
                "id": "ultra", "label": "AI Ultra", "state": "open",
                "signedIn": true, "ready": true, "activeSessions": 2, "perAccountCap": 3,
            ],
            [
                "id": "ultra2", "label": "AI Ultra 2", "state": "open",
                "signedIn": true, "ready": true, "activeSessions": 0, "perAccountCap": 3,
            ],
        ]
        let openItems = try F.decode([piGoogleRow(
            status: "open", reasonCode: "open", fallbackActive: false,
            activeSessions: 2, concurrencyCap: 6, resetsAt: nil, accounts: openAccounts
        )])
        let openDisplay = try XCTUnwrap(LAAUsageCardModel.piGoogleStatus(in: openItems, now: now))
        XCTAssertEqual(openDisplay.badgeText, "稼働中")
        XCTAssertEqual(openDisplay.tone, .active)
        XCTAssertNil(openDisplay.fallbackText)
        XCTAssertEqual(openDisplay.summaryText, "Pi Google 優先ルート稼働中 · 実行 2/6枠")
        XCTAssertEqual(openDisplay.accounts.map(\.stateText), ["使用中", "稼働可能"])
        XCTAssertEqual(openDisplay.accounts.map(\.sessionsText), ["実行 2/3", "実行 0/3"])

        // When a recorded cooldown timestamp has already passed against `now`, surface 解除確認中 instead of expired reset.
        let expiredAccounts: [[String: Any]] = [
            [
                "id": "ultra", "label": "AI Ultra", "state": "exhausted",
                "signedIn": true, "ready": false, "activeSessions": 0, "perAccountCap": 3,
                "cooldownUntil": F.iso(-120), "cooldownKind": "quota_exhausted",
                "cooldownReason": "monthly_third_party_allowance_exhausted",
            ],
        ]
        let expiredItems = try F.decode([piGoogleRow(resetsAt: -120, accounts: expiredAccounts)])
        let expiredDisplay = try XCTUnwrap(LAAUsageCardModel.piGoogleStatus(in: expiredItems, now: now))
        XCTAssertEqual(expiredDisplay.badgeText, "解除確認中")
        XCTAssertEqual(expiredDisplay.tone, .caution)
        XCTAssertNil(expiredDisplay.resetsAt)
        XCTAssertEqual(expiredDisplay.accounts.first?.stateText, "解除確認中")
        XCTAssertNil(expiredDisplay.accounts.first?.resetsAt)

        // Older Bridges without provider.pi-google.status return nil cleanly.
        XCTAssertNil(LAAUsageCardModel.piGoogleStatus(in: try F.multiUltraItems(), now: now))

        // Nested per-Ultra Pi Google status (owner 2026-12-14): reads directly from
        // item.detail.piGoogle or falls back to matching seat in provider.pi-google.status.
        var nestedUltraRows = F.multiUltraRows()
        var u1Detail = try XCTUnwrap(nestedUltraRows[1]["detail"] as? [String: Any])
        u1Detail["piGoogle"] = [
            "id": "ultra", "label": "AI Ultra", "state": "open",
            "signedIn": true, "ready": true, "activeSessions": 2, "perAccountCap": 3,
            "fallbackActive": false, "meterAvailable": false, "updatedAt": F.iso(-30),
        ] as [String: Any]
        nestedUltraRows[1]["detail"] = u1Detail
        var u2Detail = try XCTUnwrap(nestedUltraRows[2]["detail"] as? [String: Any])
        u2Detail["piGoogle"] = [
            "id": "ultra2", "label": "AI Ultra 2", "state": "exhausted",
            "signedIn": true, "ready": false, "activeSessions": 0, "perAccountCap": 3,
            "cooldownUntil": F.iso(3600), "cooldownKind": "quota_exhausted",
            "cooldownReason": "monthly_third_party_allowance_exhausted",
            "fallbackActive": true, "fallbackAvailable": true, "meterAvailable": false, "updatedAt": F.iso(-30),
        ] as [String: Any]
        nestedUltraRows[2]["detail"] = u2Detail
        let nestedItems = try F.decode(nestedUltraRows)
        let seat1 = try XCTUnwrap(LAAUsageCardModel.piGoogleSeat(seat: 1, item: nestedItems[1], items: nestedItems, now: now))
        XCTAssertEqual(seat1.id, "ultra")
        XCTAssertEqual(seat1.stateText, "使用中")
        XCTAssertEqual(seat1.tone, .active)
        XCTAssertEqual(seat1.sessionsText, "実行 2/3")
        XCTAssertNil(seat1.fallbackText)
        XCTAssertEqual(seat1.meterNote, "残量% APIなし")

        let seat2 = try XCTUnwrap(LAAUsageCardModel.piGoogleSeat(seat: 2, item: nestedItems[2], items: nestedItems, now: now))
        XCTAssertEqual(seat2.id, "ultra2")
        XCTAssertEqual(seat2.stateText, "上限到達")
        XCTAssertEqual(seat2.tone, .critical)
        XCTAssertEqual(seat2.sessionsText, "実行 0/3")
        XCTAssertEqual(seat2.fallbackText, "Antigravity へ自動フォールバック中")
        XCTAssertEqual(seat2.cooldownNote, "月次サードパーティ枠到達")
        XCTAssertNotNil(seat2.resetsAt)

        // Fallback to legacy provider.pi-google.status when detail.piGoogle is absent.
        let legacyCombined = try F.multiUltraItems() + openItems
        let legacySeat2 = try XCTUnwrap(LAAUsageCardModel.piGoogleSeat(seat: 2, item: legacyCombined[2], items: legacyCombined, now: now))
        XCTAssertEqual(legacySeat2.stateText, "稼働可能")
        XCTAssertEqual(legacySeat2.sessionsText, "実行 0/3")

        // Without any Pi Google source, returns nil cleanly.
        let bareUltras = try F.multiUltraItems()
        XCTAssertNil(LAAUsageCardModel.piGoogleSeat(seat: 1, item: bareUltras[1], items: bareUltras, now: now))
    }

    // MARK: Unified Colab meter card & Top Token Hero (2026-12-13 / 2026-12-14)

    func testColabUnifiedMeterCardBuildsUltraWindowsWithoutHaruMonthlyQuota() throws {
        let statusRow: [String: Any] = [
            "id": "provider.colab.status", "kind": "status", "source": "bridge-haru",
            "label": "Colab", "unit": "count", "value": 1, "availability": "available",
            "stale": false, "estimated": false, "expired": false, "observedAt": F.iso(0),
            "detail": ["status": "ready", "gpu": "A100", "haruModel": "haru-122b", "activeAccount": "ultra1",
                       "monthCU": 380.0, "monthlyCapCU": 3800.0, "freshUntil": F.iso(60)] as [String: Any],
        ]
        let items = try F.decode([statusRow] + F.benefitRows(seat: 1, colab: 1500) + F.benefitRows(seat: 2, colab: 2617.52))
        let display = try XCTUnwrap(LAAColabDisplay(items: items, now: now))
        XCTAssertEqual(display.connection, "接続中")
        XCTAssertEqual(display.tone, .active)
        XCTAssertEqual(display.runtime, "Haru 122B · A100 · Ultra 1")
        XCTAssertNil(display.usage)
        XCTAssertEqual(display.windows.map(\.id), ["colab.ultra1", "colab.ultra2"])
        XCTAssertEqual(display.windows[0].label, "Ultra 1 CU")
        XCTAssertEqual(display.windows[0].amount, "1,500 CU")
        XCTAssertEqual(try XCTUnwrap(display.windows[0].fraction), 0.75, accuracy: 0.001)
        XCTAssertEqual(display.windows[1].label, "Ultra 2 CU")
        XCTAssertEqual(try XCTUnwrap(display.windows[1].fraction), 1.0, accuracy: 0.001)
        XCTAssertFalse(display.windows.contains { $0.id == "colab.haru" || $0.label.contains("Haru") })
        XCTAssertEqual(LAAUsageProviderMark.symbol(for: "colab"), "cpu")

        // Stale Colab status clears live runtime while retaining available Ultra CU bars.
        let stale = try XCTUnwrap(LAAColabDisplay(items: items, now: now.addingTimeInterval(61)))
        XCTAssertEqual(stale.tone, .muted)
        XCTAssertNil(stale.runtime)
        XCTAssertEqual(stale.windows.map(\.id), ["colab.ultra1", "colab.ultra2"])
    }

    func testTokenHistoryHeroSummaryReflectsCurrentAndMissingLastYear() throws {
        let json = """
        {
          "status": "ready",
          "asOf": 1797165850,
          "stale": false,
          "coverage": ["observed"],
          "total": {"total": 82573305404, "display": "825.73億トークン", "first": "2026-03-22"},
          "providers": [
            {"id": "claude", "usage": {"total": 25495583804, "display": "254.96億トークン", "first": "2026-03-22"}}
          ],
          "periods": {
            "year": [
              {"start": "2026-01-01", "total": {"total": 82573305404, "display": "825.73億トークン", "first": "2026-03-22"}, "providers": []}
            ],
            "month": [
              {"start": "2026-12-01", "total": {"total": 27439286762, "display": "274.39億トークン", "first": "2026-12-01"}, "providers": []}
            ],
            "week": [
              {"start": "2026-12-07", "total": {"total": 13164000000, "display": "131.64億トークン", "first": "2026-12-07"}, "providers": []}
            ]
          },
          "unplaced": {"week": 0, "month": 0, "year": 0}
        }
        """
        let history = try JSONDecoder().decode(LAATokenHistory.self, from: Data(json.utf8))
        let fixedNow = try XCTUnwrap(LAAUsageItem.date("2026-12-13T13:00:00Z")) // 2026-12-13 22:00 JST (Sunday)
        let hero = try XCTUnwrap(history.heroSummary(now: fixedNow))
        XCTAssertEqual(hero.cumulative.number, "825.73億")
        XCTAssertEqual(hero.cumulative.from, "2026/03/22 〜")
        XCTAssertEqual(hero.metrics.map(\.label), ["今年 (2026)", "昨年 (2025)", "今月 (12月)", "今週"])
        XCTAssertEqual(hero.metrics[0].valueText, "825.73億")
        XCTAssertNil(hero.metrics[1].amount, "Unobserved 2025 must remain nil, never fabricated")
        XCTAssertEqual(hero.metrics[1].valueText, "記録なし")
        XCTAssertEqual(hero.metrics[2].valueText, "274.39億")
        XCTAssertEqual(hero.metrics[3].valueText, "131.64億")
    }
}
#endif
