#if LAA_BUILD && LAA_WIDGET_TEST && DEBUG
import SwiftUI
import UIKit
import WidgetKit
import XCTest
@testable import Conduit

/// Captures of the v2 Usage screen (three provider cards) and the medium
/// widget's six rows, light and dark, at the owner's iPhone and at the
/// smallest supported medium family. Set `LAA_USAGE_SHOT_DIR` (as
/// `TEST_RUNNER_LAA_USAGE_SHOT_DIR`) to also write the PNGs there.
@MainActor
final class LAAUsageV2SnapshotTests: XCTestCase {
    private typealias F = LAAUsageFixtures
    private let now = LAAUsageFixtures.now

    static let proMaxMedium = CGSize(width: 364, height: 170)
    /// The smallest medium family on an iPhone that runs iOS 27.
    static let compactMedium = CGSize(width: 329, height: 155)

    private func entry(_ items: [LAAUsageItem]?, date: Date? = nil, previous: WidgetUsageSnapshot? = nil) -> LAAEmployeeWidgetEntry {
        let usage = items.map { LAAWidgetUsageBuilder.make(items: $0, receivedAt: now, previous: previous) }
        let snapshot = WidgetSnapshot(appLanguage: "ja", currentWorkspaceID: nil, workspaces: []).withUsage(usage)
        return LAAEmployeeWidgetEntry.make(employee: .monet, snapshot: snapshot, date: date ?? now)
    }

    func testMediumWidgetDrawsAllFourRows() throws {
        let live = entry(try F.multiUltraItems())
        XCTAssertEqual(live.usage?.meters.map(\.label), ["AI Ultra 5h", "AI Ultra 7d", "AI Ultra 2 5h", "AI Ultra 2 7d"])
        for (size, tag) in [(Self.proMaxMedium, "364x170"), (Self.compactMedium, "329x155")] {
            for style in [UIUserInterfaceStyle.light, .dark] {
                let name = "v2-widget-\(tag)-\(style == .dark ? "dark" : "light")"
                XCTAssertEqual(try render(live, size: size, style: style, name: name).rows, 4, name)
            }
        }
        try render(live, size: Self.proMaxMedium, style: .light, mode: .accented, name: "v2-widget-364x170-tinted")
        // An unread Ultra2 and a Google with no account in use keep their rows.
        let unknown = entry(try F.multiUltraItems(ultraActive: false, ultra2Available: false))
        for style in [UIUserInterfaceStyle.light, .dark] {
            let name = "v2-widget-unknown-329x155-\(style == .dark ? "dark" : "light")"
            XCTAssertEqual(try render(unknown, size: Self.compactMedium, style: style, name: name).rows, 4, name)
        }
        // Low shares: caution (18%) and critical (6%, 0%) bars across Light, Dark, and Tinted/Monochrome modes.
        var lowRows = F.multiUltraRows()
        lowRows[1] = F.google("ultra", active: false, fiveHour: 18, weekly: 6)
        lowRows[2] = F.google("ultra2", active: true, fiveHour: 0, weekly: 24)
        let low = entry(try F.decode(lowRows))
        for (size, tag) in [(Self.proMaxMedium, "364x170"), (Self.compactMedium, "329x155")] {
            for style in [UIUserInterfaceStyle.light, .dark] {
                try render(low, size: size, style: style, name: "v2-widget-low-\(tag)-\(style == .dark ? "dark" : "light")")
            }
        }
        try render(low, size: Self.proMaxMedium, style: .light, mode: .accented, name: "v2-widget-low-364x170-tinted")
        try render(low, size: Self.proMaxMedium, style: .dark, mode: .vibrant, name: "v2-widget-low-364x170-vibrant")
        // No snapshot at all: four empty tracks.
        XCTAssertEqual(try render(entry(nil), size: Self.compactMedium, style: .light, name: "v2-widget-empty-329x155").rows, 4)
    }

    /// Larger text shortens and drops the reset time first; only then do rows
    /// give way: both accounts' five-hour readings together, never a week.
    func testLargerTextDropsFiveHourRowsFirst() throws {
        let live = entry(try F.multiUltraItems())
        for (size, tag) in [(Self.proMaxMedium, "364x170"), (Self.compactMedium, "329x155")] {
            var previous = 4
            for type in [DynamicTypeSize.large, .xLarge, .xxLarge, .xxxLarge, .accessibility1, .accessibility3] {
                let name = "v2-type-\(tag)-\(type)"
                let rows = try XCTUnwrap(try render(live, size: size, style: .light, dynamicTypeSize: type, name: name).rows, name)
                XCTAssertLessThanOrEqual(rows, previous, name)
                XCTAssertTrue(rows == 5 || rows == 3, "the 5h rows give way together: \(name)")
                previous = rows
            }
            XCTAssertEqual(try render(live, size: size, style: .light, dynamicTypeSize: .large, name: "v2-type-\(tag)-default").rows, 5)
        }
        XCTAssertEqual(LAAWidgetUsageColumn.rows(dropping: 1).map(\.label), ["AI Ultra 7d", "AI Ultra 2 7d", "ChatGPT Pro 7d"])
        XCTAssertEqual(LAAWidgetUsageColumn.candidates.map { $0.rows.count }.max(), 5)
        XCTAssertEqual(LAAWidgetUsageColumn.candidates.map { $0.rows.count }.min(), 3)
        // The account's mark stands on its first row only (owner, 2026-11-28).
        let rows = LAAWidgetUsageBuilder.widgetRows
        XCTAssertEqual(rows.indices.map { LAAWidgetUsageColumn.opensProvider(rows, at: $0) }, [true, false, true, false, true])
        let dropped = LAAWidgetUsageColumn.rows(dropping: 1)
        XCTAssertEqual(dropped.indices.map { LAAWidgetUsageColumn.opensProvider(dropped, at: $0) }, [true, true, true])
    }

    func testMultiUltraMediumWidgetDrawsSymmetricWeeklyRowsAndNeverDropsWeekly() throws {
        let multi = entry(try F.multiUltraItems())
        let rows = LAAWidgetUsageBuilder.widgetRows(for: multi.usage)
        XCTAssertEqual(rows.map(\.label), ["AI Ultra 5h", "AI Ultra 7d", "AI Ultra 2 5h", "AI Ultra 2 7d", "ChatGPT Pro 7d"])
        XCTAssertEqual(rows.indices.map { LAAWidgetUsageColumn.opensProvider(rows, at: $0) }, [true, false, true, false, true])
        let dropped = LAAWidgetUsageColumn.rows(dropping: 1, for: multi.usage)
        XCTAssertEqual(dropped.map(\.label), ["AI Ultra 7d", "AI Ultra 2 7d", "ChatGPT Pro 7d"])
        XCTAssertEqual(dropped.indices.map { LAAWidgetUsageColumn.opensProvider(dropped, at: $0) }, [true, true, true])

        for (size, tag) in [(CGSize(width: 377, height: 175), "377x175"), (Self.proMaxMedium, "364x170"), (Self.compactMedium, "329x155")] {
            for type in [DynamicTypeSize.large, .xLarge, .xxLarge, .accessibility3] {
                for style in [UIUserInterfaceStyle.light, .dark] {
                    let name = "v2-multi-ultra-\(tag)-\(type)-\(style == .dark ? "dark" : "light")"
                    let count = try XCTUnwrap(try render(multi, size: size, style: style, dynamicTypeSize: type, name: name).rows, name)
                    XCTAssertTrue(count == 5 || count == 3, "all weekly rows stay; the 5h rows go together: \(name)")
                    if type == .large { XCTAssertEqual(count, 5, name) }
                }
            }
        }
        try render(multi, size: Self.proMaxMedium, style: .light, mode: .accented, name: "v2-multi-ultra-364x170-tinted")
        try render(multi, size: Self.proMaxMedium, style: .dark, mode: .accented, name: "v2-multi-ultra-364x170-dark-tinted")
    }

    /// The timeline has an entry at AI Ultra's five-hour reset; from then the
    /// 5h row is unknown while the weekly row keeps its number.
    func testTimelineHandlesFiveHourResetAndExpiry() throws {
        // XCTest can construct all test cases long before this method runs.
        // Match the timeline's wall clock at execution, not discovery time.
        let age = Date().timeIntervalSince(now).rounded(.down)
        let timelineStart = now.addingTimeInterval(age)
        let fiveHourReset = timelineStart.addingTimeInterval(1800)
        let items = try F.decode([
            F.quota("google-ai-pro-ultra", label: "Google Ultra", windows: [
                F.window("5時間", 80, minutes: 300, reset: age + 1800),
                F.window("週間", 49, minutes: 10_080, reset: age + 4 * 86_400)
            ], observed: age - 60, group: "google-ai-pro", active: true)
        ])
        let usage = LAAWidgetUsageBuilder.make(items: items, receivedAt: timelineStart)
        let snapshot = WidgetSnapshot(appLanguage: "ja", currentWorkspaceID: nil, workspaces: []).withUsage(usage)
        let timeline = LAAEmployeeTimelineProvider.makeTimeline(configuration: LAAEmployeeWidgetIntent(), snapshot: snapshot)
        let entries = timeline.entries
        let atReset = try XCTUnwrap(entries.first { abs($0.date.timeIntervalSince(fiveHourReset)) < 0.5 }, "an entry at the 5h reset")
        let fiveHour = atReset.usage?.meters.first { $0.id == "provider.google-ai-pro.quota.session" }
        let weekly = atReset.usage?.meters.first { $0.id == "provider.google-ai-pro.quota.weekly" }
        XCTAssertNotNil(LAAWidgetUsageColumn.shown(fiveHour, at: fiveHourReset.addingTimeInterval(-1)))
        XCTAssertNil(LAAWidgetUsageColumn.shown(fiveHour, at: atReset.date))
        XCTAssertEqual(LAAWidgetUsageColumn.shown(weekly, at: atReset.date)?.amount, 49)
        // The freshness deadline (observed + 10 minutes) also has an entry.
        let freshnessDeadline = timelineStart.addingTimeInterval(540)
        XCTAssertTrue(entries.contains { abs($0.date.timeIntervalSince(freshnessDeadline)) < 0.5 })
        try render(atReset, size: Self.compactMedium, style: .light, name: "v2-widget-after-5h-reset", renderedAt: atReset.date)
    }

    // MARK: App screen

    func testUsageCardsLightAndDark() async throws {
        let key = "laa.usage.expandedGroups"
        let saved = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }
        // AI Ultra (Others) cards open by default (2026-12-11); none closed here.
        let collapsedKey = "laa.usage.collapsedGroups"
        let savedCollapsed = UserDefaults.standard.object(forKey: collapsedKey)
        defer { UserDefaults.standard.set(savedCollapsed, forKey: collapsedKey) }
        UserDefaults.standard.set("", forKey: collapsedKey)
        let cases: [(String, [LAAUsageItem], String)] = [
            ("normal", try F.items(), ""),
            ("multi-ultra", try F.multiUltraItems(ultraActive: true, ultra2Active: false), ""),
            ("multi-ultra2-active", try F.multiUltraItems(ultraActive: false, ultra2Active: true), ""),
            ("multi-ultra-others-open", try F.multiUltraItems() + F.decode(F.benefitRows(seat: 1) + F.benefitRows(seat: 2, flow: nil, apiCredit: nil)),
             "provider.google-ai-ultra-others,provider.google-ai-ultra2-others"),
            ("google-open", try F.items(), "provider.google-ai-pro"),
            ("muse-open", try F.items(), "provider.muse"),
            ("others-open", try F.items(), "others"),
            ("unknown", try F.items(fable: nil, googleActive: [:]), ""),
            ("empty", [], ""),
        ]
        for (name, items, open) in cases {
            UserDefaults.standard.set(open, forKey: key)
            for style in [UIUserInterfaceStyle.light, .dark] {
                let state = LAAUsageState(widgetStore: nil)
                await state.refreshUsage({ items }, now: { self.now })
                try captureScreen(state: state, style: style, name: "v2-usage-\(name)-\(style == .dark ? "dark" : "light")")
            }
        }
        UserDefaults.standard.set("", forKey: key)
        let state = LAAUsageState(widgetStore: nil)
        let items = try F.items()
        await state.refreshUsage({ items }, now: { self.now })
        try captureScreen(state: state, style: .light, name: "v2-usage-accessibility", dynamicTypeSize: .accessibility2)
    }

    func testUsagePiGoogleStatusCardLightAndDark() async throws {
        let collapsedKey = "laa.usage.collapsedGroups"
        let savedCollapsed = UserDefaults.standard.object(forKey: collapsedKey)
        defer { UserDefaults.standard.set(savedCollapsed, forKey: collapsedKey) }
        UserDefaults.standard.set("", forKey: collapsedKey)

        let exhaustedRow: [String: Any] = [
            "id": "provider.pi-google.status",
            "kind": "status",
            "label": "Pi Google",
            "value": 0,
            "unit": "count",
            "source": "codexbar-usage-proxy",
            "observedAt": F.iso(-60),
            "availability": "available",
            "stale": false,
            "estimated": false,
            "expired": false,
            "detail": [
                "sourceKind": "pi-google-pool",
                "status": "exhausted",
                "reasonCode": "monthly_third_party_allowance_exhausted",
                "fallbackProvider": "antigravity",
                "fallbackActive": true,
                "fallbackAvailable": true,
                "activeSessions": 0,
                "maxConcurrent": 6,
                "concurrencyCap": 0,
                "perAccountCap": 3,
                "availableSlots": 0,
                "resetsAt": F.iso(19 * 86_400),
                "meterAvailable": false,
                "freshUntil": F.iso(540),
                "accounts": [
                    [
                        "id": "ultra", "label": "AI Ultra", "state": "exhausted",
                        "signedIn": true, "ready": false, "activeSessions": 0, "perAccountCap": 3,
                        "cooldownUntil": F.iso(19 * 86_400), "cooldownKind": "quota_exhausted",
                        "cooldownReason": "monthly_third_party_allowance_exhausted",
                    ],
                    [
                        "id": "ultra2", "label": "AI Ultra 2", "state": "exhausted",
                        "signedIn": true, "ready": false, "activeSessions": 0, "perAccountCap": 3,
                        "cooldownUntil": F.iso(19 * 86_400), "cooldownKind": "quota_exhausted",
                        "cooldownReason": "monthly_third_party_allowance_exhausted",
                    ],
                ],
            ],
        ]
        let items = try F.multiUltraItems() + F.decode([exhaustedRow])
        for style in [UIUserInterfaceStyle.light, .dark] {
            let state = LAAUsageState(widgetStore: nil)
            await state.refreshUsage({ items }, now: { self.now })
            try captureScreen(state: state, style: style, name: "after-usage-pi-google-\(style == .dark ? "dark" : "light")")
        }
    }

    func testUsageTopTokenHeroAndUnifiedColabLightAndDark() async throws {
        let collapsedKey = "laa.usage.collapsedGroups"
        let savedCollapsed = UserDefaults.standard.object(forKey: collapsedKey)
        defer { UserDefaults.standard.set(savedCollapsed, forKey: collapsedKey) }
        UserDefaults.standard.set("", forKey: collapsedKey)

        let colabStatusRow: [String: Any] = [
            "id": "provider.colab.status", "kind": "status", "source": "bridge-haru",
            "label": "Colab", "unit": "count", "value": 1, "availability": "available",
            "stale": false, "estimated": false, "expired": false, "observedAt": F.iso(0),
            "detail": ["status": "ready", "gpu": "L4", "haruModel": "haru-4b", "activeAccount": "ultra1",
                       "monthCU": 88.3, "monthlyCapCU": 3800.0, "freshUntil": F.iso(150)] as [String: Any],
        ]
        let items = try F.multiUltraItems() + F.decode([colabStatusRow] + F.benefitRows(seat: 1, colab: 2557.66) + F.benefitRows(seat: 2, colab: 2617.52))
        let historyJSON = """
        {
          "status": "ready", "asOf": 1797165850, "stale": false, "coverage": ["observed"],
          "total": {"total": 82573305404, "display": "825.73億トークン", "first": "2026-03-22"},
          "providers": [
            {"id": "claude", "usage": {"total": 25495583804, "display": "254.96億トークン", "first": "2026-03-22"}},
            {"id": "gpt", "usage": {"total": 35129438935, "display": "351.29億トークン", "first": "2026-05-17"}},
            {"id": "googlePro", "usage": {"total": 1568720871, "display": "15.69億トークン", "first": "2026-11-23"}},
            {"id": "googleUltra", "usage": {"total": 20379561794, "display": "203.80億トークン", "first": "2026-11-28"}}
          ],
          "periods": {
            "year": [{"start": "2026-01-01", "total": {"total": 82573305404, "display": "825.73億トークン", "first": "2026-03-22"}, "providers": []}],
            "month": [{"start": "2026-12-01", "total": {"total": 27439286762, "display": "274.39億トークン", "first": "2026-12-01"}, "providers": []}],
            "week": [{"start": "2026-12-07", "total": {"total": 13164000000, "display": "131.64億トークン", "first": "2026-12-07"}, "providers": []}]
          },
          "unplaced": {"week": 0, "month": 0, "year": 0}
        }
        """
        let history = try JSONDecoder().decode(LAATokenHistory.self, from: Data(historyJSON.utf8))
        let bridge = LAABridgeSession(statusForTesting: .paired)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let state = LAAUsageState(widgetStore: nil)
            await state.refreshUsage({ items }, now: { self.now })
            let screen = NavigationStack {
                LAAUsageView(snapshotState: state, snapshotHistory: history, snapshotDate: self.now)
            }
            .environmentObject(bridge)
            .environment(\.locale, Locale(identifier: "ja_JP"))
            .preferredColorScheme(style == .dark ? .dark : .light)
            try draw(screen, size: CGSize(width: 440, height: 1220), style: style, scale: 2,
                     name: "after-usage-top-tokens-colab-iphone-\(style == .dark ? "dark" : "light")", compact: true)
            try draw(screen, size: CGSize(width: 960, height: 1120), style: style, scale: 2,
                     name: "after-usage-top-tokens-colab-mac-\(style == .dark ? "dark" : "light")", compact: false)
        }
    }

    func testUsageOnHoldCollapsedAndExpandedLightAndDark() async throws {
        let key = "laa.usage.expandedGroups"
        let saved = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }
        UserDefaults.standard.set("", forKey: key)
        let items = try F.items()
        let state = LAAUsageState(widgetStore: nil)
        await state.refreshUsage({ items }, now: { self.now })
        for expanded in [false, true] {
            for style in [UIUserInterfaceStyle.light, .dark] {
                let tag = "\(expanded ? "expanded" : "collapsed")-\(style == .dark ? "dark" : "light")"
                let bridge = LAABridgeSession(statusForTesting: .paired)
                let screen = NavigationStack {
                    LAAUsageView(snapshotState: state, onHoldInitiallyExpanded: expanded)
                }
                .environmentObject(bridge)
                .environment(\.locale, Locale(identifier: "ja_JP"))
                .preferredColorScheme(style == .dark ? .dark : .light)
                let height: CGFloat = expanded ? 1960 : 1260
                try draw(screen, size: CGSize(width: 440, height: height), style: style, scale: 2,
                         name: "v2-usage-onhold-\(tag)", compact: true)
            }
        }
    }

    // MARK: Rendering

    private final class RowsBox: @unchecked Sendable { var value: Int? }

    private func write(_ png: Data, _ name: String) {
        if let directory = ProcessInfo.processInfo.environment["LAA_USAGE_SHOT_DIR"], !directory.isEmpty {
            try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            try? png.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
        }
    }

    @discardableResult
    private func render(_ entry: LAAEmployeeWidgetEntry, size: CGSize, style: UIUserInterfaceStyle,
                        mode: WidgetRenderingMode = .fullColor, dynamicTypeSize: DynamicTypeSize = .large,
                        name: String, renderedAt: Date? = nil) throws -> (png: Data, rows: Int?) {
        let box = RowsBox()
        let widget = LAAEmployeeWidgetView(entry: entry, familyOverride: .systemMedium, renderingModeOverride: mode,
                                           renderedAtOverride: renderedAt ?? entry.date)
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: LAARadius.photo))
            .environment(\.dynamicTypeSize, dynamicTypeSize)
            .onPreferenceChange(LAAWidgetUsageRowsKey.self) { box.value = $0 }
        // WidgetKit draws the container background (`LAAColor.surface`);
        // a hosting controller does not, so the capture lays it underneath.
        let screen = widget
            .background(LAAColor.surface)
            .clipShape(RoundedRectangle(cornerRadius: LAARadius.photo))
            .preferredColorScheme(style == .dark ? .dark : .light)
            .frame(width: size.width, height: size.height)
            .ignoresSafeArea()
        let png = try draw(screen, size: size, style: style, scale: 3, name: name)
        return (png, box.value)
    }

    private func captureScreen(state: LAAUsageState, style: UIUserInterfaceStyle, name: String,
                               dynamicTypeSize: DynamicTypeSize = .large) throws {
        let bridge = LAABridgeSession(statusForTesting: .paired)
        let screen = NavigationStack { LAAUsageView(snapshotState: state) }.environmentObject(bridge)
            .environment(\.locale, Locale(identifier: "ja_JP"))
            .environment(\.dynamicTypeSize, dynamicTypeSize)
            .preferredColorScheme(style == .dark ? .dark : .light)
        try draw(screen, size: CGSize(width: 440, height: 956), style: style, scale: 1, name: name, compact: true)
    }

    @discardableResult
    private func draw<Content: View>(_ view: Content, size: CGSize, style: UIUserInterfaceStyle, scale: CGFloat,
                                     name: String, compact: Bool = false) throws -> Data {
        let host = UIHostingController(rootView: view)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let previous = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
        let scene = try XCTUnwrap(previous?.windowScene ?? scenes.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        if compact {
            window.traitOverrides.horizontalSizeClass = .compact
            window.traitOverrides.verticalSizeClass = .regular
        }
        window.traitOverrides.userInterfaceStyle = style
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        host.view.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        let format = UIGraphicsImageRendererFormat(); format.scale = scale; format.opaque = true
        // 8-bit sRGB, the form `laa-design check` reads.
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let png = try XCTUnwrap(image.pngData())
        write(png, name)
        return png
    }
}
#endif
