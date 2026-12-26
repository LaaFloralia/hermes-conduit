#if LAA_BUILD && LAA_WIDGET_TEST
import SwiftUI
import UIKit
import WidgetKit
import XCTest
@testable import Conduit

@MainActor
final class LAAUsageWidgetSnapshotTests: XCTestCase {
    func testOldWidgetSnapshotDoesNotDisplayRetiredProviders() {
        let now = Date()
        let meters = ["fal", "deepseek", "jev", "google-cloud", "google-flow", "claude", "google-ai-pro"].map { id in
            WidgetUsageMeter(id: "provider.\(id).quota.weekly", label: id, unit: .percent, amount: 42,
                observedAt: now, freshUntil: now.addingTimeInterval(600), resetsAt: nil, stale: false, retained: false)
        }
        let usage = WidgetUsageSnapshot(meters: meters, checkedAt: now)
        let snapshot = WidgetSnapshot(appLanguage: "en", currentWorkspaceID: nil, workspaces: []).withUsage(usage)
        let entry = LAAEmployeeWidgetEntry.make(employee: .monet, snapshot: snapshot, date: now)
        // Claude Max returned to the widget (2026-12-22): AI Ultra and Claude Max stay; the retired providers do not.
        XCTAssertEqual(entry.usage?.meters.map(\.id), ["provider.google-ai-pro.quota.weekly", "provider.claude.quota.weekly"])
    }

    func testLateRenderingKeepsHistoricalNumberAndElapsedTime() {
        let observed = Date(timeIntervalSince1970: 1_000)
        let meter = WidgetUsageMeter(id: "late", label: "Claude Weekly", unit: .percent, amount: 42,
            observedAt: observed, freshUntil: observed.addingTimeInterval(600), resetsAt: nil, stale: false, retained: false)
        XCTAssertFalse(LAAEmployeeWidgetView.isPast(meter, entryDate: observed, renderedAt: observed.addingTimeInterval(599)))
        XCTAssertTrue(LAAEmployeeWidgetView.isPast(meter, entryDate: observed, renderedAt: observed.addingTimeInterval(600)))
        XCTAssertTrue(LAAEmployeeWidgetView.isPast(meter, entryDate: observed.addingTimeInterval(600), renderedAt: observed))
        XCTAssertTrue(meter.hasRecordedValue(at: observed.addingTimeInterval(86400)))
        XCTAssertEqual(LAAEmployeeWidgetView.displayValue(meter, entryDate: observed, renderedAt: observed.addingTimeInterval(599)), "42%")
        XCTAssertEqual(LAAEmployeeWidgetView.displayValue(meter, entryDate: observed, renderedAt: observed.addingTimeInterval(600)), "42% · 10m Ago")
        XCTAssertEqual(LAAEmployeeWidgetView.displayValue(meter.lastKnown(label: meter.label), entryDate: observed, renderedAt: observed), "42% · Just Now")
        XCTAssertTrue(LAAEmployeeWidgetView.timeText(observed, at: observed.addingTimeInterval(86400)).contains("時点"))
        let future = WidgetUsageMeter(id: "future", label: "Claude Weekly", unit: .percent, amount: 42,
            observedAt: observed.addingTimeInterval(121), freshUntil: nil, resetsAt: nil, stale: false, retained: false)
        XCTAssertTrue(LAAEmployeeWidgetView.isPast(future, entryDate: observed, renderedAt: observed.addingTimeInterval(2)))
        XCTAssertFalse(future.hasRecordedValue(at: observed))
    }

    func testThirtyMinuteOutageKeepsNumbersAndResetHistory() throws {
        let observed = Date(timeIntervalSince1970: 1000)
        let stale = WidgetUsageMeter(id: "provider.claude.quota.weekly", label: "Claude", unit: .percent, amount: 42,
            observedAt: observed, freshUntil: observed.addingTimeInterval(600), resetsAt: observed.addingTimeInterval(2000), stale: false, retained: false)
        XCTAssertEqual(LAAEmployeeWidgetView.displayValue(stale, entryDate: observed, renderedAt: observed.addingTimeInterval(1800)), "42% · 30m Ago")
        XCTAssertEqual(LAAEmployeeWidgetView.displayValue(stale, entryDate: observed, renderedAt: observed.addingTimeInterval(2000)), "42% · 33m Ago · Reset")
        XCTAssertEqual(LAAEmployeeWidgetView.displayValue(.missing(id: "missing", label: "Missing"), entryDate: observed, renderedAt: observed), "Unknown")
        for style in [UIUserInterfaceStyle.light, .dark] {
            try capture(style: style, mode: .fullColor, name: "medium-outage-30m-\(style == .dark ? "dark" : "light")",
                        now: observed, renderedAtOffset: 1800)
        }
    }

    /// The widget draws no age (owner, 2026-11-12: no 「6日前」), so a value
    /// past its freshness looks like the fresh one, whether the entry was
    /// drawn late or is the expiry entry; VoiceOver's value keeps the age.
    func testLateAndExpiredEntriesDrawNoAgeNote() throws {
        let now = Date(timeIntervalSince1970: 1_793_456_040)
        let fresh = try capture(style: .light, mode: .fullColor, name: "medium-before-expiry", now: now)
        let late = try capture(style: .light, mode: .fullColor, name: "medium-late-draw", now: now, renderedAtOffset: 600)
        let expired = try capture(style: .light, mode: .fullColor, name: "medium-expiry-entry", expired: true, now: now, renderedAtOffset: 600)
        XCTAssertEqual(late, fresh)
        XCTAssertEqual(late, expired)
    }
    func testMediumLightDarkAndTinted() throws {
        try capture(style: .light, mode: .fullColor, name: "medium-light")
        try capture(style: .dark, mode: .fullColor, name: "medium-dark")
        try capture(style: .light, mode: .accented, name: "medium-tinted")
        try capture(style: .light, mode: .fullColor, name: "medium-expired-light", expired: true)
        try capture(style: .dark, mode: .fullColor, name: "medium-expired-dark", expired: true)
        try capture(style: .light, mode: .fullColor, name: "medium-unset-light", unset: true)
        try capture(style: .dark, mode: .fullColor, name: "medium-unset-dark", unset: true)
        try capture(style: .light, mode: .fullColor, name: "medium-stale-light", stale: true)
        try capture(style: .light, mode: .fullColor, name: "medium-stale-older-light", stale: true, checkedAtOffset: -86_400)
        try capture(style: .dark, mode: .fullColor, name: "medium-stale-dark", stale: true)
        try capture(style: .light, mode: .accented, name: "medium-stale-tinted", stale: true)
        try capture(style: .light, mode: .fullColor, name: "medium-no-quota-light", otherOnly: true)
        try capture(style: .dark, mode: .fullColor, name: "medium-no-quota-dark", otherOnly: true)
        try capture(style: .light, mode: .accented, name: "medium-no-quota-tinted", otherOnly: true)
        try capture(style: .light, mode: .fullColor, name: "medium-accessibility-light", dynamicTypeSize: .accessibility3)
        try capture(style: .dark, mode: .fullColor, name: "medium-accessibility-dark", dynamicTypeSize: .accessibility3)
        try capture(style: .light, mode: .accented, name: "medium-accessibility-tinted", dynamicTypeSize: .accessibility3)
        try capture(style: .light, mode: .fullColor, name: "medium-stale-accessibility-light", stale: true, dynamicTypeSize: .accessibility3)
        try capture(style: .dark, mode: .fullColor, name: "medium-stale-accessibility-dark", stale: true, dynamicTypeSize: .accessibility3)
        try capture(style: .light, mode: .accented, name: "medium-stale-accessibility-tinted", stale: true, dynamicTypeSize: .accessibility3)
        try capture(style: .light, mode: .fullColor, name: "medium-stale-older-accessibility-light", stale: true, dynamicTypeSize: .accessibility3, checkedAtOffset: -370 * 86_400)
        try capture(style: .dark, mode: .fullColor, name: "medium-stale-older-accessibility-dark", stale: true, dynamicTypeSize: .accessibility3, checkedAtOffset: -370 * 86_400)
        try capture(style: .light, mode: .accented, name: "medium-stale-older-accessibility-tinted", stale: true, dynamicTypeSize: .accessibility3, checkedAtOffset: -370 * 86_400)
        try capture(style: .light, mode: .fullColor, name: "medium-no-quota-accessibility-light", otherOnly: true, dynamicTypeSize: .accessibility3)
        try capture(style: .dark, mode: .fullColor, name: "medium-no-quota-accessibility-dark", otherOnly: true, dynamicTypeSize: .accessibility3)
        try capture(style: .light, mode: .accented, name: "medium-no-quota-accessibility-tinted", otherOnly: true, dynamicTypeSize: .accessibility3)
        try capture(style: .light, mode: .fullColor, name: "medium-no-quota-older-accessibility-light", otherOnly: true, dynamicTypeSize: .accessibility3, checkedAtOffset: -370 * 86_400)
        try capture(style: .dark, mode: .fullColor, name: "medium-no-quota-older-accessibility-dark", otherOnly: true, dynamicTypeSize: .accessibility3, checkedAtOffset: -370 * 86_400)
        try capture(style: .light, mode: .accented, name: "medium-no-quota-older-accessibility-tinted", otherOnly: true, dynamicTypeSize: .accessibility3, checkedAtOffset: -370 * 86_400)
        try capture(style: .light, mode: .fullColor, name: "medium-stale-accessibility5-light", stale: true, dynamicTypeSize: .accessibility5)
        try capture(style: .dark, mode: .fullColor, name: "medium-stale-accessibility5-dark", stale: true, dynamicTypeSize: .accessibility5)
        try capture(style: .light, mode: .accented, name: "medium-stale-accessibility5-tinted", stale: true, dynamicTypeSize: .accessibility5)
        try capture(style: .light, mode: .fullColor, name: "medium-stale-older-accessibility5-light", stale: true, dynamicTypeSize: .accessibility5, checkedAtOffset: -370 * 86_400)
        try capture(style: .dark, mode: .fullColor, name: "medium-stale-older-accessibility5-dark", stale: true, dynamicTypeSize: .accessibility5, checkedAtOffset: -370 * 86_400)
        try capture(style: .light, mode: .accented, name: "medium-stale-older-accessibility5-tinted", stale: true, dynamicTypeSize: .accessibility5, checkedAtOffset: -370 * 86_400)
        try capture(style: .light, mode: .fullColor, name: "medium-no-quota-accessibility5-light", otherOnly: true, dynamicTypeSize: .accessibility5)
        try capture(style: .dark, mode: .fullColor, name: "medium-no-quota-accessibility5-dark", otherOnly: true, dynamicTypeSize: .accessibility5)
        try capture(style: .light, mode: .accented, name: "medium-no-quota-accessibility5-tinted", otherOnly: true, dynamicTypeSize: .accessibility5)
        try capture(style: .light, mode: .fullColor, name: "medium-no-quota-older-accessibility5-light", otherOnly: true, dynamicTypeSize: .accessibility5, checkedAtOffset: -370 * 86_400)
        try capture(style: .dark, mode: .fullColor, name: "medium-no-quota-older-accessibility5-dark", otherOnly: true, dynamicTypeSize: .accessibility5, checkedAtOffset: -370 * 86_400)
        try capture(style: .light, mode: .accented, name: "medium-no-quota-older-accessibility5-tinted", otherOnly: true, dynamicTypeSize: .accessibility5, checkedAtOffset: -370 * 86_400)
    }

    func testHistoricalWidgetOnWallpaperLightDarkAndTinted() throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            for mode in [WidgetRenderingMode.fullColor, .accented] {
                let name = "wallpaper-\(style == .dark ? "dark" : "light")-\(mode == .fullColor ? "color" : "tinted")"
                try capture(style: style, mode: mode, name: name, expired: true, wallpaper: true)
            }
        }
    }

    func testMediumWidgetRendersSelectedEmployee() throws {
        let now = Date(timeIntervalSince1970: 1_793_456_040)
        let monet = try capture(style: .light, mode: .fullColor, name: "medium-monet", now: now, employee: .monet)
        let argus = try capture(style: .light, mode: .fullColor, name: "medium-argus", now: now, employee: .argus)
        XCTAssertNotEqual(monet, argus, "The selected employee must change the medium widget's appearance")
    }

    func testMonetVariantsOnWallpaperLightAndDark() throws {
        let now = Date(timeIntervalSince1970: 1_793_456_040)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let appearance = style == .dark ? "dark" : "light"
            let monet = try capture(style: style, mode: .fullColor, name: "monet-\(appearance)",
                                    now: now, wallpaper: true, employee: .monet)
            let uncensored = try capture(style: style, mode: .fullColor, name: "monet-uncensored-\(appearance)",
                                         now: now, wallpaper: true, employee: .monetUncensored)
            XCTAssertNotEqual(monet, uncensored, "Employee variants must render differently")
        }
    }

    func testMediumOnWallpaperLightAndDark() throws {
        try capture(style: .light, mode: .fullColor, name: "medium-wallpaper-light-color", wallpaper: true)
        try capture(style: .dark, mode: .fullColor, name: "medium-wallpaper-dark-color", wallpaper: true)
    }

    func testSmallActionsOnWallpaperLightDarkAndTinted() throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            for mode in [WidgetRenderingMode.fullColor, .accented] {
                let name = "small-wallpaper-\(style == .dark ? "dark" : "light")-\(mode == .fullColor ? "color" : "tinted")"
                try capture(style: style, mode: mode, name: name, wallpaper: true, small: true)
            }
        }
    }

    func testAccessibility5MatchesAccessibility3() throws {
        let now = Date(timeIntervalSince1970: 1_793_456_040)
        let appearances: [(String, UIUserInterfaceStyle, WidgetRenderingMode)] = [
            ("light", .light, .fullColor), ("dark", .dark, .fullColor), ("tinted", .light, .accented)
        ]
        for (name, style, mode) in appearances {
            for otherOnly in [false, true] {
                let state = otherOnly ? "no-quota" : "stale"
                let reference = try capture(style: style, mode: mode, name: "compare-\(state)-\(name)-ax3",
                    stale: !otherOnly, otherOnly: otherOnly, dynamicTypeSize: .accessibility3, now: now)
                let maximum = try capture(style: style, mode: mode, name: "compare-\(state)-\(name)-ax5",
                    stale: !otherOnly, otherOnly: otherOnly, dynamicTypeSize: .accessibility5, now: now)
                XCTAssertEqual(maximum, reference, "\(state), \(name)")
            }
        }
    }

    // MARK: The six rows at real medium sizes

    /// Bridge's /v1/usage items as the live feed produced them on 2026-11-11,
    /// before Fable and Google reached the feed (spend and balances included:
    /// none of them reaches the widget).
    static let liveNow = LAAUsageItem.date("2026-11-11T22:45:00Z")!
    static let liveItemsJSON = """
    [
    {"id":"provider.codex.quota","kind":"quota","label":"Codex","value":0,"unit":"percent","source":"codexbar-usage-proxy","observedAt":"2026-11-11T22:41:02Z","availability":"available","stale":false,"estimated":false,"expired":false,"detail":{"windows":[{"label":"Weekly","remainingPercent":0,"resetsAt":"2026-11-12T14:16:02Z","windowMinutes":10080}],"freshUntil":"2026-11-11T22:51:02.000Z"}},
    {"id":"provider.opencode-go.quota","kind":"quota","label":"OpenCode","value":15,"unit":"percent","source":"codexbar-usage-proxy","observedAt":"2026-11-11T22:40:57Z","availability":"available","stale":false,"estimated":false,"expired":false,"detail":{"windows":[{"label":"5時間","remainingPercent":100,"resetsAt":"2026-11-11T23:01:02Z","windowMinutes":300},{"label":"週間","remainingPercent":72,"resetsAt":"2026-11-15T23:59:59Z","windowMinutes":10080},{"label":"月間","remainingPercent":15,"resetsAt":"2026-11-25T08:42:44Z","windowMinutes":43200}],"freshUntil":"2026-11-11T22:50:57.000Z"}},
    {"id":"provider.claude.quota","kind":"quota","label":"Claude","value":82,"unit":"percent","source":"codexbar-usage-proxy","observedAt":"2026-11-11T22:41:22Z","availability":"available","stale":false,"estimated":false,"expired":false,"detail":{"windows":[{"label":"Session","remainingPercent":84,"resetsAt":"2026-11-12T00:50:00Z","windowMinutes":300},{"label":"Weekly","remainingPercent":82,"resetsAt":"2026-11-18T09:00:00Z","windowMinutes":10080}],"freshUntil":"2026-11-11T22:51:22.000Z"}},
    {"id":"provider.magnific.credits","kind":"balance","label":"Magnific","value":220523,"unit":"credits","source":"codexbar-usage-proxy","observedAt":"2026-11-11T22:39:25Z","availability":"available","stale":false,"estimated":false,"expired":false,"detail":{"creditUnit":"AI credits","grantedAmount":240000,"freshUntil":"2026-11-11T22:49:25.000Z"}},
    {"id":"provider.openai-api.balance","kind":"balance","label":"GPT API","value":0,"unit":"usd","source":"codexbar-usage-proxy","observedAt":"2026-11-05T14:24:00Z","availability":"available","stale":false,"estimated":false,"expired":false,"detail":{"sourceKind":"verified","currency":"USD"}},
    {"id":"provider.openai-api.cost-month","kind":"cost","label":"GPT API","value":1.203968,"unit":"usd","source":"codexbar-usage-proxy","observedAt":"2026-11-11T22:41:32Z","availability":"available","stale":false,"estimated":false,"expired":false,"detail":{"sourceLag":"undisclosed","periodTimezone":"UTC","freshUntil":"2026-11-11T22:51:32.000Z"}},
    {"id":"provider.claude-api.balance","kind":"balance","label":"Claude API","value":-0.19,"unit":"usd","source":"codexbar-usage-proxy","observedAt":"2026-11-05T14:24:00Z","availability":"available","stale":false,"estimated":false,"expired":false,"detail":{"sourceKind":"verified","currency":"USD"}},
    {"id":"provider.claude-api.cost-month","kind":"cost","label":"Claude API","value":82.7940326,"unit":"usd","source":"codexbar-usage-proxy","observedAt":"2026-11-11T22:41:32Z","availability":"available","stale":false,"estimated":false,"expired":false,"detail":{"sourceLag":"typical-5m","periodTimezone":"UTC","freshUntil":"2026-11-11T22:51:32.000Z"}},
    {"id":"provider.liquid.usage","kind":"usage","label":"Liquid AI","value":123,"unit":"tokens","source":"codexbar-usage-proxy","observedAt":"2026-11-11T22:41:32Z","availability":"available","stale":false,"estimated":false,"expired":false,"detail":{"recordedCostUsd":1.31}}
    ]
    """

    static func liveItems() throws -> [LAAUsageItem] {
        try JSONDecoder().decode([LAAUsageItem].self, from: Data(liveItemsJSON.utf8))
    }

    /// The 2026-11-11 feed had no AI Ultra reading; ChatGPT Pro 7d (restored
    /// 2026-12-12) and Claude Max 5h / 7d (returned 2026-12-22) reach the
    /// widget.
    static let ownerRows: [String] = ["ChatGPT Pro 7d", "Claude Max 5h", "Claude Max 7d"]
    /// iPhone Pro Max and the smallest current iPhone, medium family.
    static let proMaxMedium = CGSize(width: 364, height: 170)
    static let compactMedium = CGSize(width: 329, height: 155)

    func testMediumWeatherPreservesUsageAndTimelineLinks() throws {
        XCTAssertEqual(LAAWidgetPeek.weatherSymbol("sun.max.fill"), "sun.max")
        XCTAssertEqual(LAAWidgetPeek.weatherSymbol("cloud.rain"), "cloud.rain")
        XCTAssertEqual(LAAWidgetPeek.weatherSymbol("unknown.forecast.fill"), "unknown.forecast.fill")
        XCTAssertEqual(LAAWidgetPeek.mediumWeatherSize, 16)
        let usage = LAAWidgetUsageBuilder.make(items: try Self.liveItems(), receivedAt: Self.liveNow)
        let snapshot = WidgetSnapshot(appLanguage: "ja", currentWorkspaceID: nil, workspaces: []).withUsage(usage)
        let timeline = LAAEmployeeTimelineProvider.makeTimeline(configuration: .init(), snapshot: snapshot, weather: .preview)
        let entry = try XCTUnwrap(timeline.entries.first)
        XCTAssertGreaterThan(timeline.entries.count, 1)
        for tick in timeline.entries {
            XCTAssertEqual(tick.weather?.reading.symbolName, LAAFukuokaWeather.Reading.placeholder.symbolName)
            XCTAssertEqual(tick.weather?.legalURL, LAAFukuokaWeather.attributionFallbackURL)
            XCTAssertEqual(tick.defaultLink(for: .systemMedium).action, .usage)
            XCTAssertEqual(tick.chat.url, entry.chat.url)
            XCTAssertEqual(tick.call.url, entry.call.url)
        }
        let route = LAAWorkLinkRequest()
        XCTAssertTrue(route.open(LAAEmployeeWidgetEntry.weatherURL))
        XCTAssertTrue(route.isWeatherLink)
        XCTAssertEqual(route.claim("app.shell.weather"), LAAEmployeeWidgetEntry.weatherURL)
        XCTAssertNil(route.claim("app.shell.weather"))
        let offline = LAAEmployeeWidgetEntry.make(employee: .monet, snapshot: snapshot, date: entry.date)
        XCTAssertNil(offline.weather)
        for (size, type, style) in [(Self.proMaxMedium, DynamicTypeSize.large, UIUserInterfaceStyle.light),
                                    (Self.compactMedium, .accessibility3, .dark)] {
            let name = "medium-weather-\(Int(size.width))"
            let before = try render(offline, size: size, style: style, dynamicTypeSize: type, name: name + "-missing")
            let after = try render(entry, size: size, style: style, dynamicTypeSize: type, name: name)
            XCTAssertEqual(try XCTUnwrap(after.rows), try XCTUnwrap(before.rows))
            XCTAssertNotEqual(after.png, before.png)
        }
    }

    func testMediumShortcutsPreserveUsageAndOpenSessionsListOnce() throws {
        XCTAssertEqual(LAAWidgetPeek.iconSize, 20, "The small family retains its original glyphs")
        XCTAssertEqual(LAAWidgetPeek.mediumIconSize, 18)
        XCTAssertEqual(LAAWidgetPeek.target, 44)
        for size in [Self.proMaxMedium, Self.compactMedium] {
            let divider = (size.width - 25) * 0.46 + 24
            let row = LAAWidgetPeek.MediumRow(width: divider)
            XCTAssertGreaterThanOrEqual(row.slot, 44)
            XCTAssertLessThanOrEqual(row.slot * 4, divider + 1 + 12, "Links must stop before the usage column")
            for index in 0..<4 {
                let centre = (CGFloat(index) + 0.5) * row.slot + row.offset(index)
                let original = 4 + (CGFloat(index) + 0.5) * (divider - 8) / 4
                XCTAssertEqual(centre, original, accuracy: 0.01)
            }
        }
        let usage = LAAWidgetUsageBuilder.make(items: try Self.liveItems(), receivedAt: Self.liveNow)
        let snapshot = WidgetSnapshot(appLanguage: "ja", currentWorkspaceID: nil, workspaces: []).withUsage(usage)
        let timeline = LAAEmployeeTimelineProvider.makeTimeline(configuration: .init(), snapshot: snapshot)
        let entry = try XCTUnwrap(timeline.entries.first)
        XCTAssertGreaterThan(timeline.entries.count, 1)
        for tick in timeline.entries {
            XCTAssertEqual(tick.defaultLink(for: .systemMedium).action, .usage)
            XCTAssertEqual(tick.chat.url, entry.chat.url)
            XCTAssertEqual(tick.call.url, entry.call.url)
        }
        let route = LAAWorkLinkRequest()
        XCTAssertTrue(route.open(LAAEmployeeWidgetEntry.sessionsURL))
        XCTAssertTrue(route.sessionsListLink)
        XCTAssertNil(route.sessionTarget)
        XCTAssertEqual(route.claim("work.hub"), LAAEmployeeWidgetEntry.sessionsURL)
        XCTAssertNil(route.claim("work.hub"))
        XCTAssertNotNil(route.claim("work.phone.sessions"))
        XCTAssertNil(route.claim("work.phone.sessions"))
        XCTAssertTrue(route.open(LAAEmployeeWidgetEntry.sessionsURL))
        XCTAssertNotNil(route.claim("work.phone.sessions"))
        let alternate = LAAEmployeeWidgetEntry.make(employee: .cro, snapshot: snapshot, date: entry.date)
        for (size, type, style) in [(Self.proMaxMedium, DynamicTypeSize.large, UIUserInterfaceStyle.light),
                                    (Self.compactMedium, .accessibility3, .dark)] {
            let name = "medium-shortcuts-\(Int(size.width))"
            let before = try render(alternate, size: size, style: style, dynamicTypeSize: type, name: name + "-alternate")
            let after = try render(entry, size: size, style: style, dynamicTypeSize: type, name: name)
            XCTAssertEqual(try XCTUnwrap(after.rows), try XCTUnwrap(before.rows))
            XCTAssertNotEqual(after.png, before.png)
        }
    }

    func testLiveFeedDrawsAllSixRowsOnAProMax() throws {
        let usage = LAAWidgetUsageBuilder.make(items: try Self.liveItems(), receivedAt: Self.liveNow)
        let entry = LAAEmployeeWidgetEntry.make(employee: .monet,
            snapshot: WidgetSnapshot(appLanguage: "ja", currentWorkspaceID: nil, workspaces: []).withUsage(usage),
            date: Self.liveNow)
        // Google had no reading then (ChatGPT Pro restored 2026-12-12, Claude Max returned 2026-12-22):
        // the four AI Ultra rows are empty tracks, ChatGPT Pro 7d and Claude Max 5h / 7d draw their live values.
        // Seven rows cannot fit at the default text size, so the five-hour rows give way together and the four weekly rows stay.
        XCTAssertEqual(entry.usage?.meters.map(\.label), Self.ownerRows)
        for (size, tag) in [(Self.proMaxMedium, "364x170"), (Self.compactMedium, "329x155")] {
            for style in [UIUserInterfaceStyle.light, .dark] {
                let name = "live-\(tag)-\(style == .dark ? "dark" : "light")"
                let rows = try render(entry, size: size, style: style, name: name).rows
                XCTAssertEqual(rows, 4, name)
            }
        }
        try render(entry, size: Self.proMaxMedium, style: .light, mode: .accented, name: "live-364x170-tinted")
        // Every employee shares the column, whatever their mascot and colour.
        for employee in [LAAWidgetEmployee.monetUncensored, .argus, .cfo, .cto] {
            let other = LAAEmployeeWidgetEntry.make(employee: employee,
                snapshot: WidgetSnapshot(appLanguage: "ja", currentWorkspaceID: nil, workspaces: []).withUsage(usage),
                date: Self.liveNow)
            for style in [UIUserInterfaceStyle.light, .dark] {
                let name = "employee-\(employee.rawValue)-364x170-\(style == .dark ? "dark" : "light")"
                XCTAssertEqual(try render(other, size: Self.proMaxMedium, style: style, name: name).rows, 4, name)
            }
            let compact = "employee-\(employee.rawValue)-329x155-light"
            XCTAssertEqual(try render(other, size: Self.compactMedium, style: .light, name: compact).rows, 4, compact)
        }
    }

    /// With no reading at all the rows keep their places as empty tracks; the
    /// four weekly rows fit at the default text size.
    func testSixRowsWithoutReadings() throws {
        let usage = LAAWidgetUsageBuilder.make(items: [], receivedAt: Self.liveNow)
        XCTAssertTrue(usage.meters.isEmpty)
        let entry = LAAEmployeeWidgetEntry.make(employee: .monet,
            snapshot: WidgetSnapshot(appLanguage: "ja", currentWorkspaceID: nil, workspaces: []).withUsage(usage),
            date: Self.liveNow)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let name = "missing-364x170-\(style == .dark ? "dark" : "light")"
            XCTAssertEqual(try render(entry, size: Self.proMaxMedium, style: style, name: name).rows, 4, name)
        }
    }

    /// Larger text drops rows from the bottom, never squeezes them together,
    /// and still draws at least the heading.
    func testLargerTextDropsRowsFromTheBottom() throws {
        let usage = LAAWidgetUsageBuilder.make(items: try Self.liveItems(), receivedAt: Self.liveNow)
        let entry = LAAEmployeeWidgetEntry.make(employee: .monet,
            snapshot: WidgetSnapshot(appLanguage: "ja", currentWorkspaceID: nil, workspaces: []).withUsage(usage),
            date: Self.liveNow)
        var previous = 6
        for (size, tag) in [(Self.proMaxMedium, "364x170"), (Self.compactMedium, "329x155")] {
            previous = 6
            for type in [DynamicTypeSize.large, .xLarge, .xxLarge, .xxxLarge, .accessibility1, .accessibility3] {
                let name = "type-\(tag)-\(type)"
                let rows = try XCTUnwrap(try render(entry, size: size, style: .light, dynamicTypeSize: type, name: name).rows, name)
                XCTAssertLessThanOrEqual(rows, previous, name)
                previous = rows
            }
        }
    }

    // MARK: The owner's feed of 2026-11-29 (Claude Ultra and AI Ultra)

    /// /v1/usage items shaped from the live feed of 2026-11-29 06:37 JST,
    /// when the owner's widget showed Claude Ultra 7d, Mythos and 「+3」.
    static let ownerNow = LAAUsageItem.date("2026-11-28T21:38:00Z")!
    static let ownerItemsJSON = """
    [
    {"id":"provider.claude.quota","kind":"quota","label":"Claude","value":10,"unit":"percent","source":"codexbar-usage-proxy","observedAt":"2026-11-28T21:37:19Z","availability":"available","stale":false,"estimated":false,"expired":false,"detail":{"windows":[{"label":"Session","remainingPercent":10,"resetsAt":null,"windowMinutes":300},{"label":"Weekly","remainingPercent":10,"resetsAt":"2026-12-02T09:00:00Z","windowMinutes":10080}],"fableWeekly":{"id":"claude-weekly-scoped-fable","label":"Fable","windowMinutes":10080,"remainingPercent":0,"resetsAt":"2026-12-02T09:00:00Z"},"freshUntil":"2026-11-28T21:47:19Z"}},
    {"id":"provider.google-ai-pro-sub2.quota","kind":"quota","label":"Google Sub2","value":0,"unit":"percent","source":"codexbar-usage-proxy","observedAt":"2026-11-28T21:34:02Z","availability":"available","stale":false,"estimated":false,"expired":false,"group":"google-ai-pro","groupName":"Google AI","active":false,"detail":{"windows":[{"label":"5時間","remainingPercent":100,"resetsAt":null,"windowMinutes":300},{"label":"週間","remainingPercent":0,"resetsAt":"2026-12-03T11:22:12Z","windowMinutes":10080}],"freshUntil":"2026-11-28T21:44:02Z"}},
    {"id":"provider.google-ai-pro-ultra.quota","kind":"quota","label":"Google AI Ultra","value":98.3,"unit":"percent","source":"codexbar-usage-proxy","observedAt":"2026-11-28T21:34:02Z","availability":"available","stale":false,"estimated":false,"expired":false,"group":"google-ai-pro","groupName":"Google AI","active":true,"detail":{"windows":[{"label":"5時間","remainingPercent":99.3,"resetsAt":"2026-11-29T02:26:52Z","windowMinutes":300},{"label":"週間","remainingPercent":98.3,"resetsAt":"2026-12-05T11:23:43Z","windowMinutes":10080}],"freshUntil":"2026-11-28T21:44:02Z"}}
    ]
    """

    static func ownerEntry() throws -> LAAEmployeeWidgetEntry {
        let items = try JSONDecoder().decode([LAAUsageItem].self, from: Data(ownerItemsJSON.utf8))
        let usage = LAAWidgetUsageBuilder.make(items: items, receivedAt: ownerNow)
        return LAAEmployeeWidgetEntry.make(employee: .cro,
            snapshot: WidgetSnapshot(appLanguage: "ja", currentWorkspaceID: nil, workspaces: []).withUsage(usage),
            date: ownerNow)
    }

    /// AI Ultra and AI Ultra 2 are on the medium widget at every text size up
    /// to its cap, on the Pro Max and the smallest iPhone, and AI Ultra reads
    /// the Ultra account (the card's top rows), not a pool account. Claude Max
    /// returned to the widget (2026-12-22) with both windows. With
    /// `LAA_WIDGET_SHOT_DIR` the renders are written there.
    func testOwnerFeedShowsBothUltraAccountsAtEveryTextSize() throws {
        let entry = try Self.ownerEntry()
        XCTAssertEqual(entry.usage?.meters.map(\.label), ["AI Ultra 5h", "AI Ultra 7d", "Claude Max 5h", "Claude Max 7d"])
        XCTAssertEqual(entry.usage?.meters.map(\.remainingPercent), [99.3, 98.3, 10, 10])
        // The owner's widget measured 377 × 175 pt on 2026-11-29's screenshot.
        for (size, tag) in [(CGSize(width: 377, height: 175), "377x175"), (Self.proMaxMedium, "364x170"), (Self.compactMedium, "329x155")] {
            for type in [DynamicTypeSize.large, .xLarge, .xxLarge, .accessibility3] {
                for style in [UIUserInterfaceStyle.light, .dark] {
                    let name = "owner-medium-\(tag)-\(type)-\(style == .dark ? "dark" : "light")"
                    let rows = try XCTUnwrap(try render(entry, size: size, style: style, dynamicTypeSize: type, name: name).rows, name)
                    XCTAssertGreaterThanOrEqual(rows, 4, name)
                    if type == .large { XCTAssertEqual(rows, 4, name) }
                }
            }
        }
        try render(entry, size: Self.proMaxMedium, style: .dark, mode: .accented, name: "owner-medium-364x170-tinted")
        for (label, family, size) in Self.peekSizes where family != .systemMedium {
            try peek(employee: .cro, family: family, size: size, style: .dark, now: Self.ownerNow, name: "owner-\(label)")
        }
    }

    /// Whatever layout wins, all active weekly rows (AI Ultra, AI Ultra 2, ChatGPT Pro, Claude Max) are in it.
    func testWeeklyRowsNeverGiveWay() {
        let weekly = LAAWidgetUsageBuilder.widgetRows.filter { $0.period == .weekly }.map(\.id)
        XCTAssertEqual(weekly, [
            "provider.google-ai-pro.quota.weekly",
            "provider.google-ai-pro-ultra2.quota.weekly",
            "provider.codex.quota.weekly",
            "provider.claude.quota.weekly",
        ])
        for candidate in LAAWidgetUsageColumn.candidates {
            XCTAssertTrue(weekly.allSatisfy { id in candidate.rows.contains { $0.id == id } })
        }
        XCTAssertEqual(LAAWidgetUsageColumn.candidates.last?.form, .tight)
    }

    func testMultiUltraWeeklyRowsNeverGiveWayAndFitEverySize() throws {
        let multiItemsJSON = """
        [
        {"id":"provider.claude.quota","kind":"quota","label":"Claude","value":49,"unit":"percent","source":"codexbar-usage-proxy","observedAt":"2026-11-28T21:37:19Z","availability":"available","stale":false,"estimated":false,"expired":false,"detail":{"windows":[{"label":"Session","remainingPercent":80,"resetsAt":null,"windowMinutes":300},{"label":"Weekly","remainingPercent":49,"resetsAt":"2026-12-02T09:00:00Z","windowMinutes":10080}],"fableWeekly":{"id":"claude-weekly-scoped-fable","label":"Fable","windowMinutes":10080,"remainingPercent":32,"resetsAt":"2026-12-02T09:00:00Z"},"freshUntil":"2026-11-28T21:47:19Z"}},
        {"id":"provider.codex.quota","kind":"quota","label":"ChatGPT Pro","value":92,"unit":"percent","source":"codexbar-usage-proxy","observedAt":"2026-11-28T21:34:02Z","availability":"available","stale":false,"estimated":false,"expired":false,"detail":{"windows":[{"label":"Weekly","remainingPercent":92,"resetsAt":"2026-12-05T11:23:43Z","windowMinutes":10080}],"freshUntil":"2026-11-28T21:44:02Z"}},
        {"id":"provider.google-ai-pro-ultra.quota","kind":"quota","label":"Google AI Ultra","value":88,"unit":"percent","source":"codexbar-usage-proxy","observedAt":"2026-11-28T21:34:02Z","availability":"available","stale":false,"estimated":false,"expired":false,"group":"google-ai-pro","groupName":"Google AI","active":true,"detail":{"windows":[{"label":"5時間","remainingPercent":91,"resetsAt":"2026-11-29T02:26:52Z","windowMinutes":300},{"label":"週間","remainingPercent":88,"resetsAt":"2026-12-05T11:23:43Z","windowMinutes":10080}],"freshUntil":"2026-11-28T21:44:02Z"}},
        {"id":"provider.google-ai-pro-ultra2.quota","kind":"quota","label":"Google AI Ultra 2","value":62,"unit":"percent","source":"codexbar-usage-proxy","observedAt":"2026-11-28T21:34:02Z","availability":"available","stale":false,"estimated":false,"expired":false,"group":"google-ai-pro","groupName":"Google AI","active":false,"detail":{"windows":[{"label":"5時間","remainingPercent":74,"resetsAt":"2026-11-29T02:26:52Z","windowMinutes":300},{"label":"週間","remainingPercent":62,"resetsAt":"2026-12-05T11:23:43Z","windowMinutes":10080}],"freshUntil":"2026-11-28T21:44:02Z"}}
        ]
        """
        let items = try JSONDecoder().decode([LAAUsageItem].self, from: Data(multiItemsJSON.utf8))
        let usage = LAAWidgetUsageBuilder.make(items: items, receivedAt: Self.ownerNow)
        let entry = LAAEmployeeWidgetEntry.make(employee: .monet,
            snapshot: WidgetSnapshot(appLanguage: "ja", currentWorkspaceID: nil, workspaces: []).withUsage(usage),
            date: Self.ownerNow)
        let weekly = LAAWidgetUsageBuilder.widgetRows(for: entry.usage).filter { $0.period == .weekly }.map(\.id)
        XCTAssertEqual(weekly, [
            "provider.google-ai-pro.quota.weekly",
            "provider.google-ai-pro-ultra2.quota.weekly",
            "provider.codex.quota.weekly",
            "provider.claude.quota.weekly",
        ])
        for candidate in LAAWidgetUsageColumn.candidates(for: entry.usage) {
            XCTAssertTrue(weekly.allSatisfy { id in candidate.rows.contains { $0.id == id } })
        }
        for (size, tag) in [(CGSize(width: 377, height: 175), "377x175"), (Self.proMaxMedium, "364x170"), (Self.compactMedium, "329x155")] {
            for type in [DynamicTypeSize.large, .xLarge, .xxLarge, .accessibility3] {
                for style in [UIUserInterfaceStyle.light, .dark] {
                    let name = "multi-ultra-medium-\(tag)-\(type)-\(style == .dark ? "dark" : "light")"
                    let rows = try XCTUnwrap(try render(entry, size: size, style: style, dynamicTypeSize: type, name: name).rows, name)
                    XCTAssertTrue(rows == 7 || rows == 4, "the 5h rows give way together: \(name)")
                    if type == .large { XCTAssertEqual(rows, 4, name) }
                }
            }
        }
        try render(entry, size: Self.proMaxMedium, style: .dark, mode: .accented, name: "multi-ultra-medium-364x170-tinted")
    }

    // MARK: Direction B 「のぞくモネ」 at true size (proposals/B)

    static let peekSizes: [(String, WidgetFamily, CGSize)] = [
        ("small", .systemSmall, CGSize(width: 170, height: 170)),
        ("medium-usage", .systemMedium, proMaxMedium),
        ("rect", .accessoryRectangular, CGSize(width: 172, height: 76)),
        ("circ", .accessoryCircular, CGSize(width: 76, height: 76)),
    ]

    /// Every family for every employee: the peek must draw each hero, and
    /// Monet（無検閲） (no Call) must differ from Monet.
    func testPeekDrawsEveryEmployeeInEveryFamily() throws {
        let now = Date(timeIntervalSince1970: 1_793_456_040)
        for (label, family, size) in Self.peekSizes {
            var shots: [LAAWidgetEmployee: Data] = [:]
            for employee in LAAWidgetEmployee.allCases {
                for style in [UIUserInterfaceStyle.light, .dark] {
                    let name = "B-\(label)-\(employee.rawValue)-\(style == .dark ? "dark" : "light")"
                    let png = try peek(employee: employee, family: family, size: size, style: style, now: now, name: name)
                    if style == .light { shots[employee] = png }
                }
            }
            XCTAssertEqual(Set(shots.values).count, LAAWidgetEmployee.allCases.count, "\(label): each employee draws its own hero")
        }
    }

    /// StandBy removes the background and the cropping edge with it, so the
    /// small widget shows the employee whole.
    func testStandByShowsTheWholeEmployee() throws {
        let now = Date(timeIntervalSince1970: 1_793_456_040)
        let size = CGSize(width: 170, height: 170)
        let home = try peek(employee: .monet, family: .systemSmall, size: size, style: .dark, now: now, name: "B-small-home-dark")
        let standBy = try peek(employee: .monet, family: .systemSmall, size: size, style: .dark, now: now,
                               showsBackground: false, name: "B-standby-dark")
        XCTAssertNotEqual(home, standBy)
    }

    /// The label and name stop growing at xxLarge, so the peek keeps its
    /// layout at the largest accessibility sizes.
    func testPeekTextStopsAtItsCap() throws {
        let now = Date(timeIntervalSince1970: 1_793_456_040)
        for (label, family, size) in Self.peekSizes where family != .accessoryCircular {
            let cap = try peek(employee: .monet, family: family, size: size, style: .light, now: now,
                               dynamicTypeSize: .xxLarge, name: "B-\(label)-xxl")
            let maximum = try peek(employee: .monet, family: family, size: size, style: .light, now: now,
                                   dynamicTypeSize: .accessibility5, name: "B-\(label)-ax5")
            try assertPeekMatchesCap(cap, maximum, label)
        }
    }

    /// The Floralia glyphs are drawn by a `Canvas` whose edge antialiasing can
    /// differ by one 8-bit step between two renders of the same layout. The cap
    /// is about layout, so allow that noise and fail on any real change.
    private func assertPeekMatchesCap(_ cap: Data, _ maximum: Data, _ label: String) throws {
        if cap == maximum { return }
        let a = try rgbaBytes(try XCTUnwrap(UIImage(data: cap), label))
        let b = try rgbaBytes(try XCTUnwrap(UIImage(data: maximum), label))
        XCTAssertEqual(a.width, b.width, label)
        XCTAssertEqual(a.height, b.height, label)
        guard a.width == b.width, a.height == b.height else { return }
        var differing = 0
        var worst = 0
        for i in stride(from: 0, to: a.bytes.count, by: 4) {
            var delta = 0
            for c in 0..<4 { delta = max(delta, abs(Int(a.bytes[i + c]) - Int(b.bytes[i + c]))) }
            if delta > 0 { differing += 1; worst = max(worst, delta) }
        }
        XCTAssertLessThanOrEqual(worst, 1, "\(label): the cap must not change the layout")
        XCTAssertLessThanOrEqual(differing, 64, "\(label): only glyph edge antialiasing may differ")
    }

    private func rgbaBytes(_ image: UIImage) throws -> (width: Int, height: Int, bytes: [UInt8]) {
        let cg = try XCTUnwrap(image.cgImage)
        let width = cg.width, height = cg.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let space = CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        let ok: Bool = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                          bitmapInfo: info) else { return false }
            context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        XCTAssertTrue(ok, "could not decode the peek image")
        return (width, height, bytes)
    }

    func testPeekTintedHomeScreen() throws {
        let now = Date(timeIntervalSince1970: 1_793_456_040)
        for (label, family, size) in Self.peekSizes.prefix(2) {
            try peek(employee: .monet, family: family, size: size, style: .dark, mode: .accented, now: now, name: "B-\(label)-tinted")
        }
    }

    /// One family at its true size, @3x, the widget's own background only;
    /// with `LAA_WIDGET_SHOT_DIR` set the PNG is also written there.
    @discardableResult
    private func peek(employee: LAAWidgetEmployee, family: WidgetFamily, size: CGSize, style: UIUserInterfaceStyle,
                      mode: WidgetRenderingMode = .fullColor, now: Date, showsBackground: Bool = true,
                      dynamicTypeSize: DynamicTypeSize = .large, name: String) throws -> Data {
        let rows: [(String, Double)] = [("codex.quota.weekly", 66), ("google-ai-pro-ultra2.quota.session", 49),
                                        ("google-ai-pro-ultra2.quota.weekly", 49),
                                        ("google-ai-pro.quota.session", 83), ("google-ai-pro.quota.weekly", 18)]
        let meters = rows.map { id, amount in
            WidgetUsageMeter(id: "provider.\(id)", label: id, unit: .percent, amount: amount, observedAt: now,
                freshUntil: now.addingTimeInterval(1200), resetsAt: now.addingTimeInterval(86_400), stale: false, retained: false)
        }
        let snapshot = WidgetSnapshot(appLanguage: "ja", currentWorkspaceID: nil, workspaces: [])
            .withUsage(WidgetUsageSnapshot(meters: meters, checkedAt: now))
        let entry = LAAEmployeeWidgetEntry.make(employee: employee, snapshot: snapshot, date: now)
        let accessory = family == .accessoryRectangular || family == .accessoryCircular
        let widget = LAAEmployeeWidgetView(entry: entry, familyOverride: family, renderingModeOverride: mode,
                                           renderedAtOverride: now, showsBackgroundOverride: showsBackground)
            .frame(width: size.width, height: size.height)
            // laa-design:allow hard-colour Synthetic StandBy/accessory widget test backing.
            .background { if showsBackground && !accessory { LAAColor.surface } else { Color.black } }
            .clipShape(family == .accessoryCircular ? AnyShape(Circle())
                       : AnyShape(RoundedRectangle(cornerRadius: accessory ? 12 : LAARadius.photo, style: .continuous)))
            .environment(\.dynamicTypeSize, dynamicTypeSize)
            .preferredColorScheme(style == .dark || accessory ? .dark : .light)
        // laa-design:allow hard-colour Synthetic snapshot test canvas backdrop.
        let screen = widget.frame(width: size.width, height: size.height).background(Color.black).ignoresSafeArea()
        let host = UIHostingController(rootView: screen)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let previous = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
        let scene = try XCTUnwrap(previous?.windowScene ?? scenes.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.traitOverrides.userInterfaceStyle = style == .dark || accessory ? .dark : .light
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        host.view.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        let format = UIGraphicsImageRendererFormat(); format.scale = 3
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let png = try XCTUnwrap(image.pngData())
        if let directory = ProcessInfo.processInfo.environment["LAA_WIDGET_SHOT_DIR"], !directory.isEmpty {
            try? png.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
        }
        return png
    }

    private final class RowsBox: @unchecked Sendable { var value: Int? }

    @discardableResult
    private func render(_ entry: LAAEmployeeWidgetEntry, size: CGSize, style: UIUserInterfaceStyle,
                        mode: WidgetRenderingMode = .fullColor, dynamicTypeSize: DynamicTypeSize = .large,
                        name: String) throws -> (png: Data, rows: Int?) {
        let box = RowsBox()
        let widget = LAAEmployeeWidgetView(entry: entry, familyOverride: .systemMedium, renderingModeOverride: mode,
                                           renderedAtOverride: entry.date)
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: LAARadius.photo))
            .environment(\.dynamicTypeSize, dynamicTypeSize)
            .onPreferenceChange(LAAWidgetUsageRowsKey.self) { box.value = $0 }
        let screen = widget
            // laa-design:allow hard-colour Synthetic widget snapshot surface backdrop.
            .background(style == .dark ? Color.black.opacity(0.88) : Color.white.opacity(0.88))
            .clipShape(RoundedRectangle(cornerRadius: LAARadius.photo))
            .preferredColorScheme(style == .dark ? .dark : .light)
            .frame(width: size.width, height: size.height)
            .ignoresSafeArea()
        let host = UIHostingController(rootView: screen)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let previous = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
        let scene = try XCTUnwrap(previous?.windowScene ?? scenes.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.traitOverrides.userInterfaceStyle = style
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        host.view.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        let format = UIGraphicsImageRendererFormat(); format.scale = 3
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let png = try XCTUnwrap(image.pngData())
        if let directory = ProcessInfo.processInfo.environment["LAA_WIDGET_SHOT_DIR"], !directory.isEmpty {
            try? png.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
        }
        return (png, box.value)
    }

    @discardableResult
    private func capture(style: UIUserInterfaceStyle, mode: WidgetRenderingMode, name: String,
                         stale: Bool = false, otherOnly: Bool = false, expired: Bool = false, unset: Bool = false,
                         dynamicTypeSize: DynamicTypeSize = .large,
                         checkedAtOffset: TimeInterval = 0, now: Date = Date(), renderedAtOffset: TimeInterval = 0, wallpaper: Bool = false, small: Bool = false,
                         employee: LAAWidgetEmployee = .monet) throws -> Data {
        let rows: [(String, String, WidgetUsageMeter.Unit, Double)] = [
            ("codex.quota.weekly", "Codex Weekly", .percent, 35),
            ("opencode-go.quota.weekly", "OpenCode Weekly", .percent, 72),
            ("google-ai-pro.quota.weekly", "AI Ultra 7d", .percent, 12),
            ("google-ai-pro-ultra2.quota.weekly", "AI Ultra 2 7d", .percent, 64),
            ("google-ai-pro-ultra2.quota.session", "AI Ultra 2 5h", .percent, 81),
            ("magnific.credits", "Magnific", .credits, 236025),
            ("openai-api.balance", "GPT API", .usd, 4.5),
            ("claude-api.balance", "Claude API", .usd, 17.25),
            ("liquid.usage", "Liquid AI", .usd, 1.31),
        ]
        let meters = rows.enumerated().map { index, row in
            WidgetUsageMeter(id: "provider.\(row.0)", label: row.1, unit: row.2, amount: row.3,
                observedAt: now, freshUntil: now.addingTimeInterval(1200), resetsAt: now.addingTimeInterval(3600),
                stale: stale && index != 1, retained: stale && index == 1)
        }
        let usage = WidgetUsageSnapshot(meters: otherOnly ? [] : meters,
            checkedAt: now.addingTimeInterval(checkedAtOffset), hasOtherUsage: otherOnly)
        let snapshot = WidgetSnapshot(appLanguage: "ja", currentWorkspaceID: nil, workspaces: []).withUsage(unset ? nil : usage)
        let entry = LAAEmployeeWidgetEntry.make(employee: employee, snapshot: snapshot,
                                                date: expired ? now.addingTimeInterval(600) : now)
        let widget = LAAEmployeeWidgetView(entry: entry, familyOverride: small ? .systemSmall : .systemMedium, renderingModeOverride: mode, renderedAtOverride: now.addingTimeInterval(renderedAtOffset))
            .frame(width: small ? 169 : 360, height: 169)
            .clipShape(RoundedRectangle(cornerRadius: LAARadius.photo))
            .preferredColorScheme(style == .dark ? .dark : .light)
            .environment(\.dynamicTypeSize, dynamicTypeSize)
            .ignoresSafeArea()
        let screen = ZStack {
            if wallpaper {
                // laa-design:allow gradient Synthetic iOS Home Screen wallpaper fixture for widget contrast snapshots.
                LinearGradient(colors: [.indigo, .teal, .orange.opacity(0.6)], startPoint: .topLeading, endPoint: .bottomTrailing)
                // laa-design:allow hard-colour Synthetic wallpaper bokeh circle fixture.
                Circle().fill(.white.opacity(0.18)).frame(width: 280).offset(x: -140, y: 100)
                // laa-design:allow pill Synthetic wallpaper bokeh pill fixture.
                Capsule().fill(.black.opacity(0.2)).rotationEffect(.degrees(-35)).offset(x: 180) // laa-design:allow hard-colour Synthetic wallpaper bokeh pill fixture.
            }
            // laa-design:allow hard-colour Synthetic widget snapshot surface backdrop.
            widget.background(style == .dark ? Color.black.opacity(0.88) : Color.white.opacity(0.88))
                .clipShape(RoundedRectangle(cornerRadius: LAARadius.photo))
        }.frame(width: wallpaper ? 440 : 360, height: wallpaper ? 956 : 169)
            .ignoresSafeArea()
        let host = UIHostingController(rootView: screen)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let previous = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
        let scene = try XCTUnwrap(previous?.windowScene ?? scenes.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: wallpaper ? 440 : 360, height: wallpaper ? 956 : 169)
        window.traitOverrides.userInterfaceStyle = style
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        host.view.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        let format = UIGraphicsImageRendererFormat(); format.scale = wallpaper ? 1 : 3
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        return try XCTUnwrap(image.pngData())
    }
}
#endif
