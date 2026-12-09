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
        let live = entry(try F.items())
        XCTAssertEqual(live.usage?.meters.map(\.label), ["Claude Ultra 7d", "Claude Ultra Mythos", "AI Ultra 5h", "AI Ultra 7d"])
        for (size, tag) in [(Self.proMaxMedium, "364x170"), (Self.compactMedium, "329x155")] {
            for style in [UIUserInterfaceStyle.light, .dark] {
                let name = "v2-widget-\(tag)-\(style == .dark ? "dark" : "light")"
                XCTAssertEqual(try render(live, size: size, style: style, name: name).rows, 4, name)
            }
        }
        try render(live, size: Self.proMaxMedium, style: .light, mode: .accented, name: "v2-widget-364x170-tinted")
        // Unknown Fable and a Google with no account in use keep their rows.
        let unknown = entry(try F.items(fable: nil, googleActive: [:]))
        for style in [UIUserInterfaceStyle.light, .dark] {
            let name = "v2-widget-unknown-329x155-\(style == .dark ? "dark" : "light")"
            XCTAssertEqual(try render(unknown, size: Self.compactMedium, style: style, name: name).rows, 4, name)
        }
        // Low shares: caution (18%) and critical (6%, 0%) bars across Light, Dark, and Tinted/Monochrome modes.
        var lowRows = F.rows(fable: F.fable(0.0))
        if var claudeDetail = lowRows[2]["detail"] as? [String: Any],
           var windows = claudeDetail["windows"] as? [[String: Any]], windows.count >= 2 {
            windows[0]["remainingPercent"] = 18.0
            windows[1]["remainingPercent"] = 6.0
            claudeDetail["windows"] = windows
            lowRows[2]["detail"] = claudeDetail
        }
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

    /// Larger text shortens and drops the reset time first; only then does a
    /// row give way, the five-hour reading before Fable or Google's week.
    func testLargerTextDropsFiveHourRowsFirst() throws {
        let live = entry(try F.items())
        for (size, tag) in [(Self.proMaxMedium, "364x170"), (Self.compactMedium, "329x155")] {
            var previous = 4
            for type in [DynamicTypeSize.large, .xLarge, .xxLarge, .xxxLarge, .accessibility1, .accessibility3] {
                let name = "v2-type-\(tag)-\(type)"
                let rows = try XCTUnwrap(try render(live, size: size, style: .light, dynamicTypeSize: type, name: name).rows, name)
                XCTAssertLessThanOrEqual(rows, previous, name)
                XCTAssertGreaterThanOrEqual(rows, 1, name)
                previous = rows
            }
            XCTAssertEqual(try render(live, size: size, style: .light, dynamicTypeSize: .large, name: "v2-type-\(tag)-default").rows, 4)
        }
        XCTAssertEqual(LAAWidgetUsageColumn.rows(dropping: 1).map(\.label), ["Claude Ultra 7d", "Claude Ultra Mythos", "AI Ultra 7d"])
        XCTAssertEqual(LAAWidgetUsageColumn.rows(dropping: 2).map(\.label), ["Claude Ultra 7d", "AI Ultra 7d"])
        // The provider's mark stands on its first row only (owner, 2026-11-28).
        let rows = LAAWidgetUsageBuilder.widgetRows
        XCTAssertEqual(rows.indices.map { LAAWidgetUsageColumn.opensProvider(rows, at: $0) }, [true, false, true, false])
        let dropped = LAAWidgetUsageColumn.rows(dropping: 1)
        XCTAssertEqual(dropped.indices.map { LAAWidgetUsageColumn.opensProvider(dropped, at: $0) }, [true, false, true])
    }

    func testMultiUltraMediumWidgetDrawsSymmetricWeeklyRowsAndNeverDropsWeekly() throws {
        let multi = entry(try F.multiUltraItems())
        let rows = LAAWidgetUsageBuilder.widgetRows(for: multi.usage)
        XCTAssertEqual(rows.map(\.label), ["Claude Ultra 7d", "Claude Ultra Mythos", "AI Ultra 7d", "AI Ultra 2 7d"])
        XCTAssertEqual(rows.indices.map { LAAWidgetUsageColumn.opensProvider(rows, at: $0) }, [true, false, true, true])
        let dropped = LAAWidgetUsageColumn.rows(dropping: 1, for: multi.usage)
        XCTAssertEqual(dropped.map(\.label), ["Claude Ultra 7d", "AI Ultra 7d", "AI Ultra 2 7d"])
        XCTAssertEqual(dropped.indices.map { LAAWidgetUsageColumn.opensProvider(dropped, at: $0) }, [true, true, true])

        for (size, tag) in [(CGSize(width: 377, height: 175), "377x175"), (Self.proMaxMedium, "364x170"), (Self.compactMedium, "329x155")] {
            for type in [DynamicTypeSize.large, .xLarge, .xxLarge, .accessibility3] {
                for style in [UIUserInterfaceStyle.light, .dark] {
                    let name = "v2-multi-ultra-\(tag)-\(type)-\(style == .dark ? "dark" : "light")"
                    let count = try XCTUnwrap(try render(multi, size: size, style: style, dynamicTypeSize: type, name: name).rows, name)
                    XCTAssertGreaterThanOrEqual(count, 3, "all three weekly rows must stay visible: \(name)")
                    if type == .large { XCTAssertEqual(count, 4, name) }
                }
            }
        }
        try render(multi, size: Self.proMaxMedium, style: .light, mode: .accented, name: "v2-multi-ultra-364x170-tinted")
        try render(multi, size: Self.proMaxMedium, style: .dark, mode: .accented, name: "v2-multi-ultra-364x170-dark-tinted")
    }

    /// The timeline has an entry at Fable's reset; from then the Fable row
    /// is unknown while the other Claude rows keep their numbers.
    func testTimelineHandlesFableResetAndExpiry() throws {
        // XCTest can construct all test cases long before this method runs.
        // Match the timeline's wall clock at execution, not discovery time.
        let age = Date().timeIntervalSince(now).rounded(.down)
        let timelineStart = now.addingTimeInterval(age)
        let fableReset = timelineStart.addingTimeInterval(1800)
        let items = try F.decode([
            F.quota("claude", label: "Claude", windows: [
                F.window("Session", 80, minutes: 300, reset: age + 7200),
                F.window("Weekly", 49, minutes: 10_080, reset: age + 4 * 86_400)
            ], fable: F.fable(32.0, reset: age + 1800), observed: age - 60)
        ])
        let usage = LAAWidgetUsageBuilder.make(items: items, receivedAt: timelineStart)
        let snapshot = WidgetSnapshot(appLanguage: "ja", currentWorkspaceID: nil, workspaces: []).withUsage(usage)
        let timeline = LAAEmployeeTimelineProvider.makeTimeline(configuration: LAAEmployeeWidgetIntent(), snapshot: snapshot)
        let entries = timeline.entries
        let atReset = try XCTUnwrap(entries.first { abs($0.date.timeIntervalSince(fableReset)) < 0.5 }, "an entry at Fable's reset")
        let fable = atReset.usage?.meters.first { $0.id == "provider.claude.quota.fable" }
        let weekly = atReset.usage?.meters.first { $0.id == "provider.claude.quota.weekly" }
        XCTAssertNotNil(LAAWidgetUsageColumn.shown(fable, at: fableReset.addingTimeInterval(-1)))
        XCTAssertNil(LAAWidgetUsageColumn.shown(fable, at: atReset.date))
        XCTAssertEqual(LAAWidgetUsageColumn.shown(weekly, at: atReset.date)?.amount, 49)
        // The freshness deadline (observed + 10 minutes) also has an entry.
        let freshnessDeadline = timelineStart.addingTimeInterval(540)
        XCTAssertTrue(entries.contains { abs($0.date.timeIntervalSince(freshnessDeadline)) < 0.5 })
        try render(atReset, size: Self.compactMedium, style: .light, name: "v2-widget-after-fable-reset", renderedAt: atReset.date)
    }

    // MARK: App screen

    func testUsageCardsLightAndDark() async throws {
        let key = "laa.usage.expandedGroups"
        let saved = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }
        let cases: [(String, [LAAUsageItem], String)] = [
            ("normal", try F.items(), ""),
            ("multi-ultra", try F.multiUltraItems(ultraActive: true, ultra2Active: false), ""),
            ("multi-ultra2-active", try F.multiUltraItems(ultraActive: false, ultra2Active: true), ""),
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
                let height: CGFloat = expanded ? 1680 : 1260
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
