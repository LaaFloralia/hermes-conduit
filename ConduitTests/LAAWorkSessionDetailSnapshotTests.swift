#if LAA_BUILD && DEBUG
import SwiftUI
import UIKit
import XCTest
@testable import Conduit

/// 440 × 956 pt light and dark captures of the Work session detail's first
/// frame with a seeded session. The Bridge has no credentials, so the header,
/// composer and transcript loading state render without any network read.
@MainActor
final class LAAWorkSessionDetailSnapshotTests: XCTestCase {
    private func session() throws -> LAAWorkSession {
        let json = """
        {"id":"ses_fixture_detail","name":"HP｜公開準備","requestId":"req_fixture","workspaceId":"ws_fixture",
         "profile":"laa-worker","phase":"running","ref":"S12","createdAt":"2026-12-19T00:00:00.000Z",
         "updatedAt":"2026-12-19T00:05:00.000Z"}
        """
        return try JSONDecoder().decode(LAAWorkSession.self, from: Data(json.utf8))
    }

    func testDetailLightAndDark() throws {
        let seed = try session()
        for style in [UIUserInterfaceStyle.light, .dark] {
            let suffix = style == .dark ? "dark" : "light"
            let view = NavigationStack {
                LAAWorkSessionDetail(
                    id: seed.id,
                    projects: [],
                    workspaces: [],
                    drafts: LAAWorkDrafts.makeStore(fileURL: tempFile()),
                    seed: seed
                )
            }
            try capture(view, style: style, name: "work-session-detail-\(suffix)")
        }
    }

    func testRecoveryTextActionsKeepTheTouchTarget() {
        let minimum = LAASpacing.minimumTouchTarget - 0.5
        for role in [LAAType.TextRole.note, .secondary, .body] {
            for title in ["Resend", "Withdraw to Draft", "Reconnect", "OK"] {
                let view = LAAWorkTextAction(title: title) {}
                    .laaTextStyle(role)
                    .environment(\.locale, Locale(identifier: "ja_JP"))
                let size = UIHostingController(rootView: view)
                    .sizeThatFits(in: CGSize(width: 440 - 2 * LAASpacing.horizontal, height: 1_000))
                XCTAssertGreaterThanOrEqual(size.width, minimum, "\(role) \(title) width")
                XCTAssertGreaterThanOrEqual(size.height, minimum, "\(role) \(title) height")
            }
        }
    }

    private func tempFile() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("laa-work-detail-snapshot-\(UUID().uuidString).json")
    }

    private func capture<V: View>(_ view: V, style: UIUserInterfaceStyle, name: String, settle: TimeInterval = 0.5) throws {
        let bridge = LAABridgeSession(statusForTesting: .paired)
        let screen = view.environmentObject(bridge)
            .environment(\.locale, Locale(identifier: "ja_JP"))
            .environment(\.laaDesktop, false)
            .environment(\.laaTabActive, true)
            .preferredColorScheme(style == .dark ? .dark : .light)
        let host = UIHostingController(rootView: screen)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let previous = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
        let scene = try XCTUnwrap(previous?.windowScene ?? scenes.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 440, height: 956)
        window.traitOverrides.horizontalSizeClass = .compact
        window.traitOverrides.verticalSizeClass = .regular
        window.traitOverrides.userInterfaceStyle = style
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        host.view.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(settle))
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        XCTAssertEqual(image.cgImage?.width, 440)
        XCTAssertEqual(image.cgImage?.height, 956)
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["LAA_CAPTURE_SHOTS_DIR"], !dir.isEmpty,
           let png = image.pngData() {
            let outURL = URL(fileURLWithPath: dir).appendingPathComponent("\(name).png")
            try? png.write(to: outURL, options: .atomic)
        }
    }
}
#endif
