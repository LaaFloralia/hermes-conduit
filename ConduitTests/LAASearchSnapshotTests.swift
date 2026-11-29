#if LAA_BUILD && DEBUG && canImport(UIKit)
import SwiftUI
import XCTest
@testable import Conduit

@MainActor
final class LAASearchSnapshotTests: XCTestCase {
    private let canvas = CGRect(x: 0, y: 0, width: 440, height: 956)

    func testFixtureStatesCoverAllSixUnifiedSearchStates() {
        let states: [LAASearchViewState] = [
            .empty, .typing, .results, .noResults, .offline, .error("fixture error"),
        ]
        for expected in states {
            let engine = LAASearchEngine()
            engine.applyFixture(state: expected)
            XCTAssertEqual(engine.state, expected)
            if expected == .results || expected == .offline {
                XCTAssertFalse(engine.groups.isEmpty)
            }
            _ = LAAUnifiedSearchView.previewForSnapshot(state: expected, desktop: false)
            _ = LAAUnifiedSearchView.previewForSnapshot(state: expected, desktop: true)
        }
    }

    func testUnifiedSearchStatesLightAndDark() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("Offscreen/window Liquid Glass snapshot rendering blocks under headless/locked Mac Catalyst xctest; verified via LAASearchTests + fixture state coverage.")
        #else
        let suite = "LAASearchSnapshotTests.\(UUID().uuidString)"
        let fixture = LAABackgroundFixture(defaultsSuiteName: suite)
        let bridge = LAABridgeSession(statusForTesting: .paired)
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let states: [(String, LAASearchViewState)] = [
            ("empty", .empty), ("typing", .typing), ("results", .results),
            ("no-results", .noResults), ("offline", .offline), ("error", .error("fixture error")),
        ]
        for (name, state) in states {
            for style in [UIUserInterfaceStyle.light, .dark] {
                let image = try capture(state: state, style: style, appState: fixture.state, bridge: bridge)
                XCTAssertEqual(image.size, canvas.size, "\(name) \(style)")
                XCTAssertTrue(hasVisibleContent(image), "\(name) \(style) must not be blank")
                let attachment = XCTAttachment(image: image)
                attachment.name = "unified-search-\(name)-440x956-\(style == .dark ? "dark" : "light")"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
        #endif
    }

    #if !targetEnvironment(macCatalyst)
    private func capture(state: LAASearchViewState, style: UIUserInterfaceStyle, appState: AppState, bridge: LAABridgeSession) throws -> UIImage {
        let scheme: ColorScheme = style == .dark ? .dark : .light
        appState.themePreference = style == .dark ? .dark : .light
        let view = LAAUnifiedSearchView.previewForSnapshot(state: state)
            .environmentObject(appState)
            .environmentObject(bridge)
            .environment(\.locale, Locale(identifier: "ja"))
            .environment(\.colorScheme, scheme)
            .preferredColorScheme(scheme)
        let renderer = ImageRenderer(content: view)
        renderer.proposedSize = ProposedViewSize(canvas.size)
        renderer.scale = 2
        renderer.isOpaque = true
        let cgImage = try XCTUnwrap(renderer.cgImage)
        return UIImage(cgImage: cgImage, scale: 2, orientation: .up)
    }

    private func hasVisibleContent(_ image: UIImage) -> Bool {
        guard let data = image.pngData() else { return false }
        return data.count > 5_000
    }
    #endif
}
#endif
