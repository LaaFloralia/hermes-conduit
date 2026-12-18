#if LAA_BUILD
import LAAKit
import LAATokens
import SwiftUI
import UIKit
import XCTest
@testable import Conduit

final class LAAFocusTests: XCTestCase {
    func testFocusDefinesTwoSectionsDisjointFromPlan() {
        XCTAssertEqual(LAAFocusSection.allCases, [.goals, .alignment])
        XCTAssertEqual(LAAFocusSection.allCases.map(\.title), ["Goals", "Align"])
        XCTAssertEqual(
            LAAFocusSection.allCases.map(\.accessibilityIdentifier),
            ["laa.focus.section.goals", "laa.focus.section.alignment"]
        )
        XCTAssertEqual(LAATab.destinations, [.chats, .work, .today, .focus, .studio])
        XCTAssertEqual(LAATab.focus.title, "Focus")
        XCTAssertEqual(LAATab.focus.symbol, "star")
        XCTAssertEqual(LAATab.focus.icon, .favorite)

        // Every former Plan section (5 total) is reachable exactly once across Plan (3) and Focus (2).
        let planRaw = Set(LAATodaySection.allCases.map(\.rawValue))
        let focusRaw = Set(LAAFocusSection.allCases.map(\.rawValue))
        XCTAssertEqual(planRaw.count, 3)
        XCTAssertEqual(focusRaw.count, 2)
        XCTAssertTrue(planRaw.isDisjoint(with: focusRaw))
        XCTAssertEqual(planRaw.union(focusRaw), ["schedule", "payments", "routine", "goals", "alignment"])

        let planIDs = Set(LAATodaySection.allCases.map(\.accessibilityIdentifier))
        let focusIDs = Set(LAAFocusSection.allCases.map(\.accessibilityIdentifier))
        XCTAssertTrue(planIDs.isDisjoint(with: focusIDs))
    }

    func testFocusDeepLinkAndLegacyPlanAliasResolution() {
        let goalsURLs = [
            "laa://focus",
            "hortensia://focus",
            "LAA://FOCUS/",
            "laa://focus/goals",
            "hortensia://focus/goal",
            "laa://today/goals",
            "hortensia://today/goal",
            "HORTENSIA://TODAY/GOALS",
        ]
        for raw in goalsURLs {
            let url = URL(string: raw)!
            XCTAssertEqual(LAAFocusSection.section(for: url), .goals, raw)
            XCTAssertEqual(LAAFocusSection.destinationTab(for: url), .focus, raw)
        }

        let alignmentURLs = [
            "laa://focus/alignment",
            "hortensia://focus/align",
            "laa://focus/axis",
            "laa://focus/core",
            "laa://focus/plan",
            "laa://focus/mind",
            "laa://focus/mindset",
            "laa://focus/principle",
            "laa://focus/principles",
            "laa://focus/experience",
            "laa://focus/career",
            "laa://focus/alignment?category=principle",
            "laa://focus/alignment/experience",
            "laa://today/alignment",
            "laa://today/align",
            "laa://today/plan",
            "hortensia://today/mind",
            "laa://today/principle",
            "laa://today/experience",
            "laa://today/alignment?category=mind",
        ]
        for raw in alignmentURLs {
            let url = URL(string: raw)!
            XCTAssertEqual(LAAFocusSection.section(for: url), .alignment, raw)
            XCTAssertEqual(LAAFocusSection.destinationTab(for: url), .focus, raw)
        }

        let planURLs = [
            "laa://today",
            "hortensia://today",
            "laa://today/schedule",
            "laa://today/events/abc?calendar=primary",
            "laa://today/payments",
            "laa://today/subscriptions",
            "laa://today/routine",
            "laa://today/routines",
            "laa://today/habits",
        ]
        for raw in planURLs {
            let url = URL(string: raw)!
            XCTAssertNil(LAAFocusSection.section(for: url), raw)
            XCTAssertEqual(LAAFocusSection.destinationTab(for: url), .today, raw)
        }

        for raw in ["https://focus", "https://today/goals", "laa://work/sessions", "laa://chat/all-staff", "laa://doc"] {
            let url = URL(string: raw)!
            XCTAssertNil(LAAFocusSection.section(for: url), raw)
            XCTAssertNil(LAAFocusSection.destinationTab(for: url), raw)
        }
        XCTAssertNil(LAAFocusSection.section(for: nil))
    }

    func testFocusSectionSelectorDividerAndIndexInvariants() {
        let items = LAAFocusSection.allCases
        XCTAssertFalse(LAAFocusSectionSelector.showsDivider(before: 0, in: items, selection: .goals))
        XCTAssertFalse(LAAFocusSectionSelector.showsDivider(before: 1, in: items, selection: .goals))
        XCTAssertFalse(LAAFocusSectionSelector.showsDivider(before: 1, in: items, selection: .alignment))
        XCTAssertFalse(LAAFocusSectionSelector.showsDivider(before: 2, in: items, selection: .alignment))

        let width: CGFloat = 208
        XCTAssertEqual(LAAFocusSectionSelector.sectionIndex(atX: -12, trackWidth: width), 0)
        XCTAssertEqual(LAAFocusSectionSelector.sectionIndex(atX: 20, trackWidth: width), 0)
        XCTAssertEqual(LAAFocusSectionSelector.sectionIndex(atX: 160, trackWidth: width), 1)
        XCTAssertEqual(LAAFocusSectionSelector.sectionIndex(atX: 400, trackWidth: width), 1)
        XCTAssertEqual(LAAFocusSectionSelector.sectionIndex(atX: .nan, trackWidth: width), 0)
        XCTAssertEqual(LAAFocusSectionSelector.sectionIndex(atX: .infinity, trackWidth: width), 0)
        XCTAssertEqual(LAAFocusSectionSelector.sectionIndex(atX: 50, trackWidth: 0), 0)
    }

    @MainActor
    func testWorkLinkRequestIsolatesPlanAndFocusGenerationsAndClaims() throws {
        let route = LAAWorkLinkRequest()
        XCTAssertEqual(route.planGeneration, 0)
        XCTAssertEqual(route.focusGeneration, 0)

        XCTAssertTrue(route.open(try XCTUnwrap(URL(string: "laa://today/goals"))))
        XCTAssertEqual(route.planGeneration, 0)
        XCTAssertEqual(route.focusGeneration, route.generation)
        let firstFocus = route.focusGeneration
        XCTAssertNotNil(route.claim("focus.view"))
        XCTAssertNil(route.claim("focus.view"), "Claiming a Focus link must be single-shot")

        XCTAssertTrue(route.open(try XCTUnwrap(URL(string: "hortensia://focus/alignment?category=principle"))))
        XCTAssertEqual(route.planGeneration, 0)
        XCTAssertNotEqual(route.focusGeneration, firstFocus)
        let secondFocus = route.focusGeneration
        XCTAssertNotNil(route.claim("focus.view"))

        XCTAssertTrue(route.open(try XCTUnwrap(URL(string: "LAA://TODAY/events/ev1?calendar=primary"))))
        XCTAssertEqual(route.focusGeneration, secondFocus)
        XCTAssertEqual(route.planGeneration, route.generation)
        XCTAssertEqual(route.calendarEvent?.id, "ev1")
        XCTAssertEqual(route.calendarEvent?.calendarID, "primary")
        // Section and event consumers on Mac Plan must stay independent (ab26adacf).
        XCTAssertNotNil(route.claim("mac.plan.section"))
        XCTAssertNotNil(route.claim("mac.plan.event"))
        XCTAssertNil(route.claim("mac.plan.section"))
        XCTAssertNil(route.claim("mac.plan.event"))

        let lastPlan = route.planGeneration
        for planLink in ["laa://today/payments", "laa://today/routine"] {
            let before = route.planGeneration
            XCTAssertTrue(route.open(try XCTUnwrap(URL(string: planLink))))
            XCTAssertNotEqual(route.planGeneration, before, planLink)
            XCTAssertEqual(route.focusGeneration, secondFocus, planLink)
        }
        let afterPlan = route.planGeneration
        XCTAssertNotEqual(afterPlan, lastPlan)

        // Legacy retired habits path and non-app schemes bump neither Plan nor Focus.
        XCTAssertTrue(route.open(try XCTUnwrap(URL(string: "laa://today/habits"))))
        XCTAssertEqual(route.planGeneration, afterPlan)
        XCTAssertEqual(route.focusGeneration, secondFocus)

        XCTAssertFalse(route.open(try XCTUnwrap(URL(string: "https://focus/goals"))))
        XCTAssertEqual(route.planGeneration, afterPlan)
        XCTAssertEqual(route.focusGeneration, secondFocus)
    }

    @MainActor
    func testSearchRouterRoutesFocusPlanAndPreservesNotesHandoff() throws {
        let router = LAASearchRouter()
        let shared = LAAWorkLinkRequest.shared
        let previousURL = shared.url
        defer {
            shared.url = previousURL
            router.pendingNotesHandoffURL = nil
            router.pendingBrainPath = nil
            router.isPresented = false
        }

        for (raw, expected) in [
            ("laa://today/goals", LAATab.focus),
            ("laa://today/alignment?category=principle", LAATab.focus),
            ("hortensia://focus/goals", LAATab.focus),
            ("laa://focus/mind", LAATab.focus),
            ("laa://today/events/abc?calendar=primary", LAATab.today),
            ("laa://today/payments", LAATab.today),
            ("laa://today/routine", LAATab.today),
        ] {
            var opened: LAATab?
            router.isPresented = true
            XCTAssertTrue(router.handle(url: try XCTUnwrap(URL(string: raw)), openTab: { opened = $0 }), raw)
            XCTAssertEqual(opened, expected, raw)
            XCTAssertFalse(router.isPresented, raw)
            XCTAssertNil(router.pendingNotesHandoffURL, raw)
        }

        for notesLink in ["laa://doc", "laa://brain", "laa://tasks/LAA-1", "laa://work/tasks/LAA-1"] {
            var opened: LAATab?
            router.pendingNotesHandoffURL = nil
            XCTAssertTrue(router.handle(url: try XCTUnwrap(URL(string: notesLink)), openTab: { opened = $0 }), notesLink)
            XCTAssertNil(opened, "Notes handoff must not restore a Doc tab for \(notesLink)")
            XCTAssertEqual(router.pendingNotesHandoffURL?.scheme, LAANotesHandoff.scheme, notesLink)
        }

        var rejected: LAATab?
        XCTAssertFalse(router.handle(url: try XCTUnwrap(URL(string: "https://focus/goals")), openTab: { rejected = $0 }))
        XCTAssertNil(rejected)
    }

    func testAppShellRestoredTabAndNormalizedDestination() {
        XCTAssertEqual(LAAAppShell.normalizedDestination(.chats), .chats)
        XCTAssertEqual(LAAAppShell.normalizedDestination(.work), .work)
        XCTAssertEqual(LAAAppShell.normalizedDestination(.today), .today)
        XCTAssertEqual(LAAAppShell.normalizedDestination(.focus), .focus)
        XCTAssertEqual(LAAAppShell.normalizedDestination(.studio), .studio)
        XCTAssertEqual(LAAAppShell.normalizedDestination(.source), .studio)
        XCTAssertEqual(LAAAppShell.normalizedDestination(.brain), .chats)
        XCTAssertEqual(LAAAppShell.normalizedDestination(.usage), .chats)

        XCTAssertEqual(LAAAppShell.restoredTab(rawValue: "focus"), .focus)
        XCTAssertEqual(LAAAppShell.restoredTab(rawValue: "today"), .today)
        XCTAssertEqual(LAAAppShell.restoredTab(rawValue: "drive"), .studio)
        XCTAssertEqual(LAAAppShell.restoredTab(rawValue: "source"), .studio)
        XCTAssertEqual(LAAAppShell.restoredTab(rawValue: "brain"), .chats)
        XCTAssertEqual(LAAAppShell.restoredTab(rawValue: "doc"), .chats)
        XCTAssertEqual(LAAAppShell.restoredTab(rawValue: "usage"), .chats)
        XCTAssertEqual(LAAAppShell.restoredTab(rawValue: "unknown"), .chats)
    }

    @MainActor
    func testFocusRefreshKeyAndEdgeSwipeAndTabBarVisibilityScoping() {
        let inactive = LAAFocusRefreshKey(active: false, section: .goals, bridgeRevision: 1)
        let active = LAAFocusRefreshKey(active: true, section: .goals, bridgeRevision: 1)
        let align = LAAFocusRefreshKey(active: true, section: .alignment, bridgeRevision: 1)
        let nextRev = LAAFocusRefreshKey(active: true, section: .alignment, bridgeRevision: 2)
        XCTAssertNotEqual(inactive, active)
        XCTAssertNotEqual(active, align)
        XCTAssertNotEqual(align, nextRev)

        XCTAssertTrue(LAAFocusView.allowsSubTabEdgeSwipe(tabActive: true, desktop: false, behindSettingsCard: false, showPairing: false))
        XCTAssertFalse(LAAFocusView.allowsSubTabEdgeSwipe(tabActive: false, desktop: false, behindSettingsCard: false, showPairing: false))
        XCTAssertFalse(LAAFocusView.allowsSubTabEdgeSwipe(tabActive: true, desktop: true, behindSettingsCard: false, showPairing: false))
        XCTAssertFalse(LAAFocusView.allowsSubTabEdgeSwipe(tabActive: true, desktop: false, behindSettingsCard: true, showPairing: false))
        XCTAssertFalse(LAAFocusView.allowsSubTabEdgeSwipe(tabActive: true, desktop: false, behindSettingsCard: false, showPairing: true))

        XCTAssertGreaterThanOrEqual(LAATabBarToken.maxTabs, LAATab.destinations.count)
        let visibility = LAATabBarVisibility()
        let focusToken = UUID()
        let planToken = UUID()
        visibility.hide(focusToken, scope: .focus)
        XCTAssertTrue(visibility.isHidden(for: .focus))
        XCTAssertFalse(visibility.isHidden(for: .today))
        visibility.hide(planToken, scope: .today)
        visibility.show(focusToken)
        XCTAssertFalse(visibility.isHidden(for: .focus))
        XCTAssertTrue(visibility.isHidden(for: .today))
        visibility.show(planToken)
        XCTAssertFalse(visibility.isHidden(for: .today))
    }

    #if DEBUG && !targetEnvironment(macCatalyst)
    @MainActor
    func testFocusSnapshotsAtIPhone16ProMaxAndAccessibilityText() throws {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let previous = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
        let scene = try XCTUnwrap(previous?.windowScene ?? scenes.first)
        let insets = previous?.safeAreaInsets ?? .zero
        let glassTabs = LAATab.destinations.map { LAAGlassTab($0, title: $0.title, icon: $0.icon) }
        let outDir = ProcessInfo.processInfo.environment["LAA_SNAPSHOT_OUT_DIR"]

        let cases: [(String, LAAFocusSection, UIUserInterfaceStyle, UIContentSizeCategory)] = [
            ("focus-goals-light", .goals, .light, .large),
            ("focus-goals-dark", .goals, .dark, .large),
            ("focus-align-light", .alignment, .light, .large),
            ("focus-align-dark", .alignment, .dark, .large),
            ("focus-goals-ax5-light", .goals, .light, .accessibilityExtraExtraExtraLarge),
        ]

        for (name, section, style, sizeCategory) in cases {
            let root = NavigationStack {
                LAAFocusView(
                    section: section,
                    goalsSnapshot: LAAFocusView.debugGoalsFixture(),
                    alignmentSnapshot: LAAFocusView.debugAlignmentFixture()
                )
            }
            .environment(\.laaTabBarVisible, true)
            .laaGlassTabBar(glassTabs, selection: .constant(.focus), isExpanded: .constant(false),
                            isHidden: false, app: .owner(version: "")) {
                EmptyView()
            }
            .environmentObject(LAABridgeSession(statusForTesting: .paired))
            .environment(\.laaDesktop, false)
            .environment(\.locale, Locale(identifier: "ja_JP"))
            .preferredColorScheme(style == .dark ? .dark : .light)

            let host = UIHostingController(rootView: root)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 440 + insets.left + insets.right, height: 956)
            window.traitOverrides.horizontalSizeClass = .compact
            window.traitOverrides.userInterfaceStyle = style
            window.traitOverrides.preferredContentSizeCategory = sizeCategory
            window.rootViewController = host
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            host.view.layoutIfNeeded()
            let format = UIGraphicsImageRendererFormat()
            format.scale = 3
            format.opaque = true
            let rendered = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true), name)
            }
            let crop = CGRect(x: host.view.safeAreaInsets.left * 3, y: 0, width: 1320, height: 2868)
            let cgImage = try XCTUnwrap(rendered.cgImage?.cropping(to: crop), name)
            let image = UIImage(cgImage: cgImage, scale: 3, orientation: .up)
            XCTAssertEqual(image.size, CGSize(width: 440, height: 956), name)
            if let outDir, !outDir.isEmpty, let png = image.pngData() {
                try png.write(to: URL(fileURLWithPath: outDir).appendingPathComponent("after-iphone-\(name).png"), options: .atomic)
            }
        }
    }
    #endif
}
#endif
