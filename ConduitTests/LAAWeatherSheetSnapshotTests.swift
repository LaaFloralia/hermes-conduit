#if LAA_BUILD && DEBUG
import LAAKit
import SwiftUI
import XCTest
@testable import Conduit

@MainActor
final class LAAWeatherSheetSnapshotTests: XCTestCase {
    func testFiveThemesAt390() throws {
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-26T05:00:00Z"))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        defer { previous?.makeKeyAndVisible() }
        // An optional public WeatherKit attribution fixture only. Never use
        // the app group's actual weather, mutate preferences or start a fetch.
        let url = Bundle(for: Self.self).url(forResource: "fukuoka-weather-attribution-v1", withExtension: "json")
        let store = LAAFukuokaWeatherStore(directory: url?.deletingLastPathComponent())
        XCTAssertEqual(LAAThemeSets.all.count, 5)
        for theme in LAAThemeSets.all {
            for dark in [false, true] {
                let view = LAAFukuokaWeatherSheet(snapshotAt: date, store: store)
                    .environment(\.locale, Locale(identifier: "ja_JP"))
                    .environment(\.horizontalSizeClass, .compact)
                    .environment(\.laaPalette, LAAPalette(theme: theme, dark: dark))
                    .environment(\.colorScheme, dark ? .dark : .light)
                let host = UIHostingController(rootView: view)
                let window = UIWindow(windowScene: scene)
                let frame = CGRect(x: 0, y: 0, width: 390, height: 844)
                window.frame = frame
                window.traitOverrides.horizontalSizeClass = .compact
                window.traitOverrides.userInterfaceStyle = dark ? .dark : .light
                let root = UIViewController()
                window.rootViewController = root
                root.addChild(host)
                root.view.addSubview(host.view)
                host.view.frame = frame
                host.didMove(toParent: root)
                window.makeKeyAndVisible()
                defer { window.isHidden = true; window.rootViewController = nil }
                RunLoop.current.run(until: Date().addingTimeInterval(0.45))
                XCTAssertEqual(host.view.bounds.size, frame.size)
                let renderer = UIGraphicsImageRenderer(bounds: frame)
                let image = renderer.image { _ in
                    XCTAssertTrue(host.view.drawHierarchy(in: frame, afterScreenUpdates: true))
                }
                let shot = XCTAttachment(data: try XCTUnwrap(image.pngData()), uniformTypeIdentifier: "public.png")
                shot.name = "weather-\(theme.id)-\(dark ? "dark" : "light").png"
                shot.lifetime = .keepAlways
                add(shot)
            }
        }
    }
}
#endif
