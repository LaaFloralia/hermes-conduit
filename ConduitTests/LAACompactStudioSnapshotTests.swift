#if LAA_BUILD && DEBUG
import SwiftUI
import XCTest
@testable import Conduit

@MainActor
final class LAACompactStudioSnapshotTests: XCTestCase {
    /// The create screen's composer reads AppState for its dictation button.
    private lazy var appState = AppState(defaults: UserDefaults(suiteName: "LAACompactStudioSnapshotTests")!,
                                         loadSavedConnection: false)

    func testScreensAtOwnerSizeLightAndDark() throws {
        defer { LAAStudioData.snapshotFixture = nil; LAAStudioData.fixtureRecords = [:] }
        let bridge = LAABridgeSession(statusForTesting: .unpaired)
        let normal = try LAAStudioData.sample("normal")
        let project = try XCTUnwrap(normal.projects.first)
        let record = try XCTUnwrap(normal.requests.first)
        for style in [UIUserInterfaceStyle.light, .dark] {
            LAAStudioData.snapshotFixture = "normal"
            try capture("list-after", style, bridge) { AnyView(LAAAssetsView(onRequestSettings: {}, initialSection: .atelier)) }
            try capture("detail-after", style, bridge) { AnyView(LAAStudioWorkView(project: project)) }
            try capture("request-inline-after", style, bridge) {
                AnyView(LAAStudioCreateView(snapshot: normal, initialProject: project, inline: true)
                    .padding(.horizontal, LAASpacing.horizontal))
            }
            try capture("progress-after", style, bridge) { AnyView(LAAStudioRequestView(initial: record, initialProject: project, snapshot: normal, atelierBlocked: false, onAtelierRevision: { _ in })) }
            try capture("image", style, bridge) { AnyView(LAAStudioImageView(name: "Cover", path: nil)) }
            let path = "/v1/studio/media/\(project.id)/\(String(repeating: "a", count: 64)).mp4"
            let asset = LAAStudioAsset(id: "video1", name: "Film", kind: "video", url: nil, poster: nil, unavailable: nil, previewOnly: nil)
            try capture("player", style, bridge) { AnyView(LAAStudioPlayerView(asset: asset, path: path)) }
            for mode in ["empty", "disconnected", "offline", "error", "unpaired"] {
                LAAStudioData.snapshotFixture = mode
                try capture("works-\(mode)", style, bridge) { AnyView(LAAStudioHomeView(section: .constant(.works))) }
            }
            for mode in ["unsupported", "long"] {
                LAAStudioData.snapshotFixture = mode
                let fixture = try LAAStudioData.sample(mode)
                let sample = try XCTUnwrap(fixture.requests.first)
                try capture("request-\(mode)", style, bridge) { AnyView(LAAStudioRequestView(initial: sample, initialProject: fixture.projects.first, snapshot: fixture, atelierBlocked: false, onAtelierRevision: { _ in })) }
            }
        }
    }

    func testV2ScreensAtOwnerSizeLightAndDark() throws {
        defer { LAAStudioData.snapshotFixture = nil }
        LAAStudioData.snapshotFixture = "v2"
        let bridge = LAABridgeSession(statusForTesting: .unpaired)
        let snapshot = try LAAStudioData.sample("v2")
        let project = try XCTUnwrap(snapshot.projects.first)
        for style in [UIUserInterfaceStyle.light, .dark] {
            LAAStudioData.snapshotFixture = "v2-completed"
            try capture("review-list-after", style, bridge) { AnyView(LAAStudioHomeView(section: .constant(.works))) }
            LAAStudioData.snapshotFixture = "v2"
            try capture("v2-works", style, bridge) { AnyView(LAAStudioHomeView(section: .constant(.works))) }
            try capture("v2-drive", style, bridge) { AnyView(LAAAssetsView(onRequestSettings: {}, initialSection: .drive)) }
            try capture("work-review-after", style, bridge) { AnyView(LAAStudioWorkView(project: project, snapshot: snapshot)) }
            try capture("v2-review", style, bridge) {
                AnyView(LAAStudioReviewView(snapshot: snapshot, project: project, target: .project,
                                            targetName: project.title, revision: project.revision, reviews: []))
            }
        }
    }

    func testAtelierFixturesAtOwnerAndCompactWidths() throws {
        defer { LAAStudioData.snapshotFixture = nil; LAAStudioData.fixtureRecords = [:] }
        let bridge = LAABridgeSession(statusForTesting: .unpaired)
        for viewport in [CGSize(width: 440, height: 956), CGSize(width: 390, height: 844)] {
            for style in [UIUserInterfaceStyle.light, .dark] {
                for mode in ["atelier", "atelier-empty"] {
                    LAAStudioData.snapshotFixture = mode
                    try capture(mode, style, bridge, viewport: viewport) {
                        AnyView(LAAStudioHomeView(section: .constant(.atelier)))
                    }
                }
            }
        }
    }

    private func capture(_ name: String, _ style: UIUserInterfaceStyle, _ bridge: LAABridgeSession,
                         viewport: CGSize = CGSize(width: 440, height: 956), content: () -> AnyView) throws {
        let width = viewport.width, height = viewport.height
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let previous = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
        let scene = try XCTUnwrap(previous?.windowScene ?? scenes.first)
        let insets = previous?.safeAreaInsets ?? .zero
        let host = UIHostingController(rootView: NavigationStack { content() }
            .environmentObject(bridge).environmentObject(appState).preferredColorScheme(style == .dark ? .dark : .light))
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width + insets.left + insets.right, height: height)
        window.traitOverrides.horizontalSizeClass = .compact
        window.traitOverrides.verticalSizeClass = .regular
        window.traitOverrides.userInterfaceStyle = style
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        host.view.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        let rendered = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        let crop = CGRect(x: host.view.safeAreaInsets.left, y: 0, width: width, height: height)
        let cgImage = try XCTUnwrap(rendered.cgImage?.cropping(to: crop))
        XCTAssertEqual(cgImage.width, Int(width)); XCTAssertEqual(cgImage.height, Int(height))
        let attachment = XCTAttachment(image: UIImage(cgImage: cgImage))
        attachment.name = "studio-\(name)-\(style == .dark ? "dark" : "light")-\(Int(width))x\(Int(height))"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
#endif
