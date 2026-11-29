#if LAA_BUILD && DEBUG && canImport(UIKit)
import SwiftUI
import XCTest
@testable import Conduit

@MainActor
final class LAASearchSnapshotTests: XCTestCase {
    private let canvas = CGRect(x: 0, y: 0, width: 440, height: 956)

    func testUnifiedSearchStatesLightAndDark() throws {
        let states: [(String, LAASearchViewState)] = [
            ("empty", .empty), ("typing", .typing), ("results", .results),
            ("no-results", .noResults), ("offline", .offline), ("error", .error("fixture error")),
        ]
        for (name, state) in states {
            for style in [UIUserInterfaceStyle.light, .dark] {
                let image = try capture(state: state, style: style)
                XCTAssertEqual(image.size, canvas.size, "\(name) \(style)")
                XCTAssertTrue(hasVisibleContent(image), "\(name) \(style) must not be blank")
                let attachment = XCTAttachment(image: image)
                attachment.name = "unified-search-\(name)-440x956-\(style == .dark ? "dark" : "light")"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }

    private func capture(state: LAASearchViewState, style: UIUserInterfaceStyle) throws -> UIImage {
        let suite = "LAASearchSnapshotTests.\(UUID().uuidString)"
        let fixture = LAABackgroundFixture(defaultsSuiteName: suite)
        fixture.state.themePreference = style == .dark ? .dark : .light
        let bridge = LAABridgeSession(statusForTesting: .paired)
        let view = LAAUnifiedSearchView.previewForSnapshot(state: state)
            .environmentObject(fixture.state)
            .environmentObject(bridge)
            .environment(\.locale, Locale(identifier: "ja"))
            .preferredColorScheme(style == .dark ? .dark : .light)
        let host = UIHostingController(rootView: view)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = canvas
        window.traitOverrides.horizontalSizeClass = .compact
        window.traitOverrides.verticalSizeClass = .regular
        window.traitOverrides.userInterfaceStyle = style
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(host.view.bounds.size, canvas.size)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = true
        return UIGraphicsImageRenderer(bounds: canvas, format: format).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: canvas, afterScreenUpdates: true))
        }
    }

    private func hasVisibleContent(_ image: UIImage) -> Bool {
        guard let data = image.pngData() else { return false }
        return data.count > 20_000
    }
}
#endif
