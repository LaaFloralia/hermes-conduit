#if LAA_BUILD && DEBUG
import SwiftUI
import UIKit
import XCTest
@testable import Conduit

/// Work's project screens at the owner's 440 × 956 pt, light and dark: the
/// list and every state of the detail, drawn from the same fixture the
/// screenshots use. Attachments are exported from the result bundle. The
/// largest Dynamic Type size is drawn for the list and the detail as well.
@MainActor
final class LAAWorkProjectSnapshotTests: XCTestCase {
    func testEveryStateLightAndDark() throws {
        for mode in LAAWorkProjectFixtureView.Mode.allCases {
            for style in [UIUserInterfaceStyle.light, .dark] {
                try capture(LAAWorkProjectFixtureView(state: mode), style: style,
                            name: "project-\(mode.rawValue)-\(style == .dark ? "dark" : "light")")
            }
        }
    }

    func testLargestTextSize() throws {
        for mode in [LAAWorkProjectFixtureView.Mode.list, .detail] {
            try capture(LAAWorkProjectFixtureView(state: mode), style: .light,
                        name: "project-\(mode.rawValue)-accessibility3", size: .accessibility3)
        }
    }

    /// The whole detail page, past the first screen: the finished group, the
    /// sessions with their children, the instructions and the files.
    func testDetailFullLength() throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let fixture = LAAWorkProjectFixtureView.projects[0]
            let page = LAAWorkProjectPage(project: fixture, detail: LAAWorkProjectSnapshot(fixture), sessions: LAAWorkProjectFixtureView.appSessions,
                                          options: LAAWorkProjectFixtureView.options, phase: .ready)
                .padding(.horizontal, LAASpacing.horizontal).padding(.vertical, LAASpacing.x4)
                .frame(width: 440)
                .background(LAAColor.background)
            let height = UIHostingController(rootView: page).sizeThatFits(in: CGSize(width: 440, height: 10_000)).height
            try capture(page, style: style, name: "project-detail-full-\(style == .dark ? "dark" : "light")",
                        height: ceil(height))
        }
    }

    /// SPEC § B: every row keeps the 60 pt minimum; rows with figures share one
    /// height whether in progress, at 0 or complete, and a long name stays one line.
    func testProjectRowsShareTheirHeight() {
        let rows = LAAWorkProjectFixtureView.projects
        func height(_ project: LAAWorkProject) -> CGFloat {
            UIHostingController(rootView: LAAWorkProjectRow(project: project).frame(width: 392))
                .sizeThatFits(in: CGSize(width: 392, height: 400)).height
        }
        let expectedMin = LAAType.canvas.rowTwoLine * LAAType.platformScale
        let inProgress = height(rows[0]), notStarted = height(rows[1]), complete = height(rows[2])
        let zero = height(rows[3]), unread = height(rows[4]), long = height(rows[5])
        for value in [inProgress, notStarted, complete, zero, unread, long] {
            XCTAssertGreaterThanOrEqual(value, expectedMin - 0.5)
        }
        XCTAssertEqual(notStarted, inProgress, accuracy: 1, "0 of N keeps the figures' line")
        XCTAssertEqual(complete, inProgress, accuracy: 1, "a complete row adds no line for its check")
        XCTAssertEqual(long, inProgress, accuracy: 1, "a long name truncates on one line")
        XCTAssertEqual(unread, zero, accuracy: 1, "no reading and zero requirements draw the same rule-only row")
        XCTAssertLessThanOrEqual(zero, inProgress + 0.5)
    }

    /// A short requirement stays on a single minimum-touch-target row, a long
    /// title wraps cleanly without clipping (8fbb35f080), and nothing of its
    /// detail (note, sessions) is drawn in the list row (owner, 2026-11-26).
    func testRequirementRowIsOneLine() {
        func height(_ title: String, details: String? = nil, sessions: [String] = []) -> CGFloat {
            let requirement = LAAWorkRequirement(id: "req_000000000001", title: title, details: details,
                                                 status: .inProgress, sessionIds: sessions, order: 0)
            let row = LAAWorkRequirementRow(requirement: requirement, setStatus: { _ in }, withdraw: {}, open: {})
                .frame(width: 440 - 2 * LAASpacing.horizontal)
            return UIHostingController(rootView: row).sizeThatFits(in: CGSize(width: 440, height: 1_000)).height
        }
        let longTitle = String(repeating: "プロジェクトを開いたら要件の完了と着手中が一目で分かる", count: 4)
        let short = height("要件")
        let longTitleOnly = height(longTitle)
        let longWithDetails = height(longTitle,
                                     details: String(repeating: "補足の説明。", count: 30), sessions: ["ses_1", "ses_2"])
        XCTAssertEqual(short, LAASpacing.minimumTouchTarget, accuracy: 1)
        XCTAssertGreaterThanOrEqual(longTitleOnly, short)
        XCTAssertEqual(longWithDetails, longTitleOnly, accuracy: 1, "a note and sessions add no lines")
    }

    private func capture<V: View>(_ view: V, style: UIUserInterfaceStyle, name: String,
                                  size: DynamicTypeSize = .large, height: CGFloat = 956) throws {
        let screen = view
            .environment(\.locale, Locale(identifier: "ja_JP"))
            .environment(\.dynamicTypeSize, size)
            .preferredColorScheme(style == .dark ? .dark : .light)
        let host = UIHostingController(rootView: screen)
        // A full-length page is not a screen: no bars, no safe area.
        if height != 956 { host.safeAreaRegions = [] }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let previous = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
        let scene = try XCTUnwrap(previous?.windowScene ?? scenes.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 440, height: height)
        window.traitOverrides.horizontalSizeClass = .compact
        window.traitOverrides.verticalSizeClass = .regular
        window.traitOverrides.userInterfaceStyle = style
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        host.view.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let format = UIGraphicsImageRendererFormat(); format.scale = 3; format.opaque = true
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
#endif
