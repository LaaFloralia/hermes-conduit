#if LAA_BUILD && DEBUG
import LAAKit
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

    func testDriveAndAtelierOverhaulQAScreenshots() throws {
        defer {
            LAADriveData.snapshotFixture = nil
            LAAStudioData.snapshotFixture = nil
            LAAStudioData.fixtureRecords = [:]
        }
        let bridge = LAABridgeSession(statusForTesting: .unpaired)
        let qaDir = ProcessInfo.processInfo.environment["LAA_QA_SHOTS_OUT"]
        let glassTabs: [LAAGlassTab<String>] = [
            LAAGlassTab("chats", title: "Chat", icon: .chat),
            LAAGlassTab("today", title: "Today", icon: .today),
            LAAGlassTab("brain", title: "Doc", icon: .doc),
            LAAGlassTab("studio", title: "Astrantia", icon: .studio),
            LAAGlassTab("work", title: "Work", icon: .work),
        ]
        let pickerSnapshot = LAAAtelierEnginePickerSnapshot(
            title: "生成モデル",
            isCached: false,
            sections: [
                .init(
                    id: "google-ultra",
                    headerTitle: "Google AI Ultra（定額プラン）",
                    title: "Google AI Ultra（おまかせ・標準）",
                    subtitle: "定額内・高速｜自然な写真やイラスト全般の第一選択",
                    readiness: "ready",
                    statusText: "利用可能",
                    balanceText: nil,
                    footerNote: nil,
                    selectable: true,
                    isDefaultSelected: true,
                    models: [
                        .init(
                            id: "google-ultra:nano-banana",
                            title: "Nano Banana（Gemini 標準画像）",
                            subtitle: "高速で自然な光・質感。日常の画像生成の第一選択（定額内）",
                            isSelectable: false,
                            isCurrent: false,
                            onSelect: {}
                        )
                    ],
                    onSelectEngine: {}
                ),
                .init(
                    id: "colab-ultra",
                    headerTitle: "Colab Ultra（専用GPU・CU消費）",
                    title: "Colab Ultra（専用GPU・画像）",
                    subtitle: "Colab無料枠CU・L4 GPU｜細密アートや自由表現向け",
                    readiness: "ready",
                    statusText: "利用可能",
                    balanceText: "2,647.5 CU · 現在",
                    footerNote: nil,
                    selectable: true,
                    isDefaultSelected: false,
                    models: [
                        .init(
                            id: "colab-ultra:chroma1-hd",
                            title: "Chroma1-HD（高精細オープン画像）",
                            subtitle: "細密な描写・構図や表現の自由度が高いアート向け（Colab GPU）",
                            isSelectable: true,
                            isCurrent: false,
                            onSelect: {}
                        )
                    ],
                    onSelectEngine: {}
                ),
            ]
        )

        for style in [UIUserInterfaceStyle.light, .dark] {
            let suffix = style == .dark ? "dark" : "light"
            LAADriveData.snapshotFixture = "reorg"
            LAAStudioData.snapshotFixture = "atelier"

            // 1. Drive with Search under internal tabs, dynamic dropdowns, 確定版/最新版, and Glass Tab Bar intact
            let driveImg = try capture("qa-drive-dropdowns", style, bridge, exportDir: qaDir, exportName: "drive-dropdowns-\(suffix).png") {
                AnyView(
                    LAAAssetsView(onRequestSettings: {}, initialSection: .drive)
                        .environment(\.laaTabBarVisible, true)
                        .laaGlassTabBar(glassTabs, selection: .constant("studio"), isExpanded: .constant(false), isHidden: false, app: .owner(version: "")) {
                            EmptyView()
                        }
                )
            }
            XCTAssertEqual(driveImg.size.width, 440)

            // 1b. Drive Search focused (simulated keyboard-keep active) proving bottom Glass Tab Bar remains visible
            let driveSearchImg = try capture("qa-drive-search-focused", style, bridge, exportDir: qaDir, exportName: "drive-search-focused-\(suffix).png") {
                AnyView(
                    LAADriveSearchFocusedQAHost(glassTabs: glassTabs)
                        .environment(\.laaTabBarVisible, true)
                )
            }
            XCTAssertEqual(driveSearchImg.size.width, 440)

            // 2. Atelier with large Iris Hero + ambient aura + Recent <= 2 + clear model button + Glass Tab Bar
            let atelierImg = try capture("qa-atelier-iris-hero", style, bridge, exportDir: qaDir, exportName: "atelier-iris-hero-\(suffix).png") {
                AnyView(
                    LAAAssetsView(onRequestSettings: {}, initialSection: .atelier)
                        .environment(\.laaTabBarVisible, true)
                        .laaGlassTabBar(glassTabs, selection: .constant("studio"), isExpanded: .constant(false), isHidden: false, app: .owner(version: "")) {
                            EmptyView()
                        }
                )
            }
            XCTAssertEqual(atelierImg.size.width, 440)

            // 3. Atelier Generation Model picker sheet (human-clear Japanese titles & best-for subtitles)
            let pickerImg = try capture("qa-atelier-model-picker", style, bridge, exportDir: qaDir, exportName: "atelier-model-picker-\(suffix).png") {
                AnyView(LAAAtelierEnginePickerSheet(snapshot: pickerSnapshot) {})
            }
            XCTAssertEqual(pickerImg.size.width, 440)
        }
    }

    @discardableResult
    private func capture(_ name: String, _ style: UIUserInterfaceStyle, _ bridge: LAABridgeSession,
                         viewport: CGSize = CGSize(width: 440, height: 956),
                         exportDir: String? = nil, exportName: String? = nil,
                         content: () -> AnyView) throws -> UIImage {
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
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        host.view.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let rendered = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        let crop = CGRect(x: host.view.safeAreaInsets.left, y: 0, width: width, height: height)
        let cgImage = try XCTUnwrap(rendered.cgImage?.cropping(to: crop))
        XCTAssertEqual(cgImage.width, Int(width)); XCTAssertEqual(cgImage.height, Int(height))
        let image = UIImage(cgImage: cgImage)
        if let exportDir, !exportDir.isEmpty, let exportName, let png = image.pngData() {
            let dirURL = URL(fileURLWithPath: exportDir, isDirectory: true)
            try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            try png.write(to: dirURL.appendingPathComponent(exportName))
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = "studio-\(name)-\(style == .dark ? "dark" : "light")-\(Int(width))x\(Int(height))"
        attachment.lifetime = .keepAlways
        add(attachment)
        return image
    }
}

@MainActor
private struct LAADriveSearchFocusedQAHost: View {
    let glassTabs: [LAAGlassTab<String>]
    @State private var query = "Surgical"
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LAAStudioTabChrome(section: .constant(.drive), canReload: true, driveIsGrid: true, showsDriveLayoutToggle: true, onToggleDriveLayout: {}, reload: {})
            VStack(alignment: .leading, spacing: LAASpacing.x4) {
                LAASearchField(placeholder: LAACopy.chatsSearch, text: $query, identifier: "laa.drive.browser.search", focus: $focused, showsDismissWhenFocused: true)
                    .laaTabBarKeepsVisibleDuringKeyboard(true)
                HStack(spacing: LAASpace.s12) {
                    Image(systemName: "play.rectangle")
                        .font(.system(size: LAAIconSize.default))
                        .foregroundStyle(LAAColor.link)
                    Text(verbatim: "LAA-HP-PR-Surgical-20261205-4K.mp4")
                        .laaTextStyle(.body)
                        .foregroundStyle(LAAColor.text)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, LAASpace.s12)
                .overlay(alignment: .bottom) { LAAListDivider() }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, LAASpacing.horizontal)
            .padding(.top, LAASpacing.x3)
        }
        .background(LAAColor.background.ignoresSafeArea())
        .laaTabBarKeepsVisibleDuringKeyboard(true)
        .laaTabBarClearance(true)
        .laaGlassTabBar(glassTabs, selection: .constant("studio"), isExpanded: .constant(false), isHidden: false, app: .owner(version: "")) {
            EmptyView()
        }
        .onAppear { focused = true }
    }
}
#endif
