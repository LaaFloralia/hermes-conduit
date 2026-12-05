#if LAA_BUILD && DEBUG
import SwiftUI
import UIKit
import XCTest
@testable import Conduit

@MainActor
final class LAAConversationHeaderSnapshotTests: XCTestCase {
    func testConnectingLabelRequiresTheCurrentWaitToHaveElapsed() {
        let waiting = LAAConnectionWait.connecting
        let fired = LAAConnectionWait.Key(scope: "first", target: waiting)
        XCTAssertEqual(LAAConnectionWait.delay, .milliseconds(500))
        XCTAssertEqual(LAAConnectionWait.words(waiting, scope: "first", fired: nil), "")
        XCTAssertEqual(LAAConnectionWait.words(waiting, scope: "first", fired: fired), waiting)
        XCTAssertEqual(LAAConnectionWait.words("", scope: "first", fired: fired), "")
        XCTAssertEqual(LAAConnectionWait.words(waiting, scope: "second", fired: fired), "")
    }

    /// fup_2c0cb486111b (owner, 2026-12-06): an idle All Staff pill says only
    /// "All Staff"; a call, a wait or a stall still says so, and a custom
    /// group keeps its addressee and member count.
    func testAllStaffPillDropsIdleSubtitleButKeepsStatus() {
        XCTAssertNil(LAAGroupHeader.subtitle(status: "", isAllStaff: true, addresseeName: "Monet", memberCount: 9))
        for status in ["On Call", "Check Call", LAAConnectionWait.connecting, "Macに接続できません"] {
            XCTAssertEqual(LAAGroupHeader.subtitle(status: status, isAllStaff: true, addresseeName: "Monet", memberCount: 9),
                           status)
            XCTAssertEqual(LAAGroupHeader.subtitle(status: status, isAllStaff: false, addresseeName: "Ada", memberCount: 3),
                           status)
        }
        XCTAssertEqual(LAAGroupHeader.subtitle(status: "", isAllStaff: false, addresseeName: "Ada", memberCount: 3),
                       "@Ada · 3人")
    }

    /// fup_ec38831f0c3d (owner, 2026-12-06): the 3D rises above the control
    /// row, but no further than the transparent top of its frame, so the
    /// art itself never climbs past the controls' top into the status bar,
    /// Dynamic Island or the Mac's window edge.
    func testHeadingRisesAboveTheControlRowWithinTheArtsTopMargin() {
        let lift = LAAConversationHeaderLayout.topLift
        XCTAssertGreaterThan(lift, 0)
        XCTAssertEqual(LAAConversationHeaderLayout.topOverlap, LAAConversationHeaderLayout.controlHeight + lift)
        for size in [LAAConversationHeaderLayout.mascotSize, LAAConversationHeaderLayout.compactMascotSize] {
            XCTAssertLessThanOrEqual(lift, size * 0.2, "art starts about a quarter down its \(size) pt frame")
        }
        #if targetEnvironment(macCatalyst)
        XCTAssertEqual(lift, 8)
        #else
        XCTAssertEqual(lift, 14)
        #endif
    }

    /// The All Staff heading as Chat lays it out on iPhone: a bar over the
    /// content, pulled up over the Back and Call row by `topOverlap`, idle
    /// (one-line pill) and on a call (status kept), at 375 and 440 pt,
    /// default and accessibility text, light and dark. Each image is attached
    /// and, with LAA_WRITE_SHOTS_DIR, written as after-*.png.
    func testAllStaffHeadingRaisedAndOneLineLightAndDark() throws {
        let defaults = makeScratchDefaults("HeaderLiftSnapshots")
        let appState = AppState(defaults: defaults, loadSavedConnection: false, clearSessionPresentationCache: {},
                                sessionPresentationCache: SessionPresentationCache(defaults: defaults))
        let allStaff = LAAGroup(id: LAAGroup.allStaffID, kind: .allStaff, name: "All Staff",
                                members: LAAGroup.eligible.map(LAAGroup.profile), main: LAAGroup.monet,
                                context: "", sessionID: "ses-header-lift-snapshot")
        let shotsDir = ProcessInfo.processInfo.environment["LAA_WRITE_SHOTS_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        for width: CGFloat in [375, 440] {
            for size in [DynamicTypeSize.large, .accessibility3] {
                for dark in [false, true] {
                    for status in ["", "On Call"] {
                        let name = "after-allstaff-\(Int(width))-\(size.isAccessibilitySize ? "accessibility" : "normal")"
                            + "-\(dark ? "dark" : "light")\(status.isEmpty ? "" : "-oncall")"
                        let screen = NavigationStack {
                            LAAColor.background.ignoresSafeArea()
                                .navigationBarTitleDisplayMode(.inline)
                                .toolbar {
                                    ToolbarItem(placement: .topBarLeading) {
                                        Button {} label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                                    }
                                    ToolbarItem(placement: .topBarTrailing) {
                                        LAAConversationControls { LAAEmployeeCallButton(reason: nil) {} }
                                    }
                                }
                                .safeAreaInset(edge: .top, spacing: 0) {
                                    LAAGroupHeader(group: allStaff, status: status, isObscured: true,
                                                   compact: size.isAccessibilitySize)
                                        .frame(maxWidth: LAAConversationHeaderLayout.nameWidth(screenWidth: width))
                                        .frame(maxWidth: .infinity)
                                        .padding(.top, -LAAConversationHeaderLayout.topOverlap)
                                }
                        }
                        .environmentObject(appState)
                        .environment(\.dynamicTypeSize, size)
                        .preferredColorScheme(dark ? .dark : .light)
                        try render(screen, width: width, height: 320, dark: dark, name: name, shotsDir: shotsDir)
                    }
                }
            }
        }
    }

    private func render<V: View>(_ view: V, width: CGFloat, height: CGFloat, dark: Bool, name: String,
                                 shotsDir: URL?) throws {
        let host = UIHostingController(rootView: view)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let previous = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
        let scene = try XCTUnwrap(previous?.windowScene ?? scenes.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: height)
        window.traitOverrides.horizontalSizeClass = .compact
        window.traitOverrides.userInterfaceStyle = dark ? .dark : .light
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        host.view.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        let format = UIGraphicsImageRendererFormat(); format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        if let shotsDir, let data = image.pngData() {
            try? FileManager.default.createDirectory(at: shotsDir, withIntermediateDirectories: true)
            try data.write(to: shotsDir.appendingPathComponent("\(name).png"))
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testNarrowNamesAndDynamicTypeLightAndDark() throws {
        for width: CGFloat in [375, 440] {
            for size in [DynamicTypeSize.large, .accessibility3] {
                for dark in [false, true] {
                    try capture(width: width, size: size, dark: dark)
                }
            }
        }
    }

    private func capture(width: CGFloat, size: DynamicTypeSize, dark: Bool) throws {
        let available = try XCTUnwrap(LAAConversationHeaderLayout.nameWidth(screenWidth: width))
        XCTAssertLessThanOrEqual(available + 2 * LAAConversationHeaderLayout.sideReserve, width)
        XCTAssertGreaterThanOrEqual(LAAConversationHeaderLayout.controlHeight, 44)
        let screen = NavigationStack {
            LAAColor.background.ignoresSafeArea()
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {} label: {
                            Image(systemName: "chevron.left").frame(width: 44, height: 44)
                        }.accessibilityLabel(Text(verbatim: LAACopy.back))
                    }
                    ToolbarItem(placement: .principal) {
                        LAAEmployeeHeader(profile: "laa-monet-uncensored", name: "Monet（無検閲）",
                                          status: "", isObscured: true,
                                          compact: available < 140 || size.isAccessibilitySize)
                            .frame(maxWidth: available)
                            .frame(minHeight: 44)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        LAAConversationControls {
                            LAAEmployeeCallButton(reason: nil) {}
                        }
                    }
                }
        }
        .environment(\.dynamicTypeSize, size)
        .preferredColorScheme(dark ? .dark : .light)
        let host = UIHostingController(rootView: screen)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let previous = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
        let scene = try XCTUnwrap(previous?.windowScene ?? scenes.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: 956)
        window.traitOverrides.horizontalSizeClass = .compact
        window.traitOverrides.userInterfaceStyle = dark ? .dark : .light
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        host.view.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = "header-\(Int(width))-\(size.isAccessibilitySize ? "accessibility" : "normal")-\(dark ? "dark" : "light")"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
#endif
