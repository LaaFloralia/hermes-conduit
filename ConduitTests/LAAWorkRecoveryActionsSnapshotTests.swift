#if LAA_BUILD && DEBUG
import SwiftUI
import UIKit
import XCTest
@testable import Conduit

/// 440 × 956 pt light and dark captures of a Work session's held follow-ups:
/// a failed one (Resend and Withdraw to Draft) and one waiting for the engine
/// (Withdraw to Draft only). It uses only types that predate the 44 pt touch
/// targets for the recovery actions, so the same file captures the before and
/// after states from either commit, and it records each row's height.
@MainActor
final class LAAWorkRecoveryActionsSnapshotTests: XCTestCase {
    private var failed: LAAWorkSession.Queue.Item {
        LAAWorkSession.Queue.Item(id: "held_fixture_failed", status: "failed",
                                  text: "公開前に、トップの見出しと料金表の表記ゆれを直してください。",
                                  error: "engine_timeout")
    }

    private var waiting: LAAWorkSession.Queue.Item {
        LAAWorkSession.Queue.Item(id: "held_fixture_waiting", reason: "engine_unreachable",
                                  text: "終わったら変更点を3行でまとめてください。")
    }

    func testHeldFollowUpActionsLightAndDark() throws {
        let width = 440 - 2 * LAASpacing.horizontal
        for (name, item) in [("failed", failed), ("waiting", waiting)] {
            let row = LAAWorkHeldMessageRow(item: item, busy: false, resend: {}, withdraw: {})
                .frame(width: width)
                .environment(\.locale, Locale(identifier: "ja_JP"))
            let height = UIHostingController(rootView: row)
                .sizeThatFits(in: CGSize(width: width, height: 1_000)).height
            XCTAssertGreaterThan(height, 0, "\(name) row has a height")
            let note = XCTAttachment(string: "held-\(name)-row-height: \(height)")
            note.name = "held-\(name)-row-height"
            note.lifetime = .keepAlways
            add(note)
            print("LAA_WORK_HELD_ROW_HEIGHT \(name) \(height)")
        }
        for style in [UIUserInterfaceStyle.light, .dark] {
            let suffix = style == .dark ? "dark" : "light"
            let page = ScrollView {
                VStack(alignment: .leading, spacing: LAASpacing.x4) {
                    LAAWorkHeldMessageRow(item: failed, busy: false, resend: {}, withdraw: {})
                    LAAWorkHeldMessageRow(item: waiting, busy: false, resend: {}, withdraw: {})
                }
                .padding(.horizontal, LAASpacing.horizontal)
                .padding(.top, LAASpacing.section)
            }
            .background(LAAColor.background)
            try capture(page, style: style, name: "work-held-recovery-actions-\(suffix)")
        }
    }

    private func capture<V: View>(_ view: V, style: UIUserInterfaceStyle, name: String, settle: TimeInterval = 0.5) throws {
        let screen = view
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
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"), options: .atomic)
        }
    }
}
#endif
