#if LAA_BUILD && DEBUG && canImport(UIKit)
import LAAKit
import SwiftUI
import UIKit
import XCTest
@testable import Conduit

@MainActor
final class LAABGMCardSnapshotTests: XCTestCase {
    func testProfileSettingsCardIPhone440x956AndMacLightDarkSnapshots() throws {
        let suite = "LAABGMCardSnapshotTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let appState = AppState(
            defaults: defaults,
            loadSavedConnection: false,
            clearSessionPresentationCache: {},
            sessionPresentationCache: SessionPresentationCache(defaults: defaults)
        )
        let bridge = LAABridgeSession(statusForTesting: .paired, readCredentials: { nil })

        let session = BGMFakeVoiceAudioSession()
        let coordinator = VoiceAudioSessionCoordinator(session: session)
        let engine = FakeLAABGMPlaybackEngine()
        let nowPlaying = FakeLAABGMNowPlaying()
        let player = LAABGMPlayer(
            stations: LAABGMCatalog.stations,
            engine: engine,
            coordinator: coordinator,
            nowPlaying: nowPlaying,
            interruptionCenter: NotificationCenter(),
            resumeDebounce: .milliseconds(40),
            randomIndex: { _ in 0 }
        )
        // Render in the active playing state so station name, Next, and Stop are visible.
        player.toggle()
        engine.emit(.playing)
        defer { player.stop() }

        let outDir = ProcessInfo.processInfo.environment["LAA_BGM_SNAPSHOT_OUT_DIR"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let outDir {
            try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        }

        let specs: [(name: String, size: CGSize, cardWidth: CGFloat, showsMac: Bool, dark: Bool)] = [
            ("after-card-iphone-light", CGSize(width: 440, height: 956), 408, true, false),
            ("after-card-iphone-dark", CGSize(width: 440, height: 956), 408, true, true),
            ("after-card-mac-light", CGSize(width: 800, height: 600), 320, false, false),
            ("after-card-mac-dark", CGSize(width: 800, height: 600), 320, false, true),
        ]

        let theme = LAAAppTheme.store.theme
        for spec in specs {
            appState.themePreference = spec.dark ? .dark : .light
            let palette = LAAPalette(theme: theme, dark: spec.dark)
            let image = try renderCard(
                canvasSize: spec.size,
                cardWidth: spec.cardWidth,
                showsMac: spec.showsMac,
                palette: palette,
                appState: appState,
                bridge: bridge,
                player: player
            )
            XCTAssertEqual(Int(image.size.width), Int(spec.size.width), spec.name)
            XCTAssertEqual(Int(image.size.height), Int(spec.size.height), spec.name)
            let png = try XCTUnwrap(image.pngData(), "\(spec.name) png encoding failed")
            XCTAssertGreaterThan(png.count, 5_000, "\(spec.name) snapshot must not be blank")

            if let outDir {
                try png.write(to: outDir.appendingPathComponent("\(spec.name).png"))
            }

            let attachment = XCTAttachment(image: image)
            attachment.name = spec.name
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        // Also render idle and failed states on iPhone width to guard against state-specific layout bugs.
        player.stop()
        let idleImage = try renderCard(
            canvasSize: CGSize(width: 440, height: 956),
            cardWidth: 408,
            showsMac: true,
            palette: LAAPalette(theme: LAAThemeSets.set(id: nil), dark: false),
            appState: appState,
            bridge: bridge,
            player: player
        )
        XCTAssertGreaterThan(try XCTUnwrap(idleImage.pngData()).count, 5_000)

        engine.onLoad = { _, eng in eng.emit(.failed) }
        player.toggle()
        XCTAssertEqual(player.state, .failed)
        let failedImage = try renderCard(
            canvasSize: CGSize(width: 440, height: 956),
            cardWidth: 408,
            showsMac: true,
            palette: LAAPalette(theme: LAAThemeSets.set(id: nil), dark: true),
            appState: appState,
            bridge: bridge,
            player: player
        )
        XCTAssertGreaterThan(try XCTUnwrap(failedImage.pngData()).count, 5_000)
    }

    private func renderCard(
        canvasSize: CGSize,
        cardWidth: CGFloat,
        showsMac: Bool,
        palette: LAAPalette,
        appState: AppState,
        bridge: LAABridgeSession,
        player: LAABGMPlayer
    ) throws -> UIImage {
        let app = LAAAppIdentity.owner(version: "")
        let scheme: ColorScheme = palette.isDark ? .dark : .light
        let cardView = VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: LAASpace.s12) {
                Circle()
                    .fill(palette.wash)
                    .overlay(Circle().strokeBorder(palette.rule, lineWidth: LAAStroke.rule))
                    .overlay(
                        Text(verbatim: app.displayedInitial())
                            .laaFont(LAAPlatform.current.canvas.body, weight: .semibold)
                            .foregroundStyle(palette.text)
                    )
                    .frame(width: LAATabBarToken.Card.headerIcon, height: LAATabBarToken.Card.headerIcon)
                    .accessibilityHidden(true)
                LAAOwnerHeader(name: app.displayedOwnerName())
            }
            .padding(.bottom, LAASpace.s8)

            LAAAppSettingsCard(
                openSettings: {},
                showsMac: showsMac,
                showsSettingsEntry: !showsMac,
                bgm: player
            )
            if showsMac {
                LAASettingsCardDivider()
                LAASettingsCardEntry(action: {})
            }
        }
        .padding(LAATabBarToken.Card.padding)
        .frame(width: cardWidth)
        .background(
            RoundedRectangle(cornerRadius: LAATabBarToken.Card.radius, style: .continuous)
                .fill(palette.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: LAATabBarToken.Card.radius, style: .continuous)
                .strokeBorder(palette.rule, lineWidth: LAAStroke.rule)
        )

        let canvas = ZStack(alignment: showsMac ? .bottom : .center) {
            palette.bg
                .ignoresSafeArea()
            cardView
                .padding(.bottom, showsMac ? LAASpace.s32 : 0)
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
        .modifier(LAAAppThemeModifier())
        .environmentObject(appState)
        .environmentObject(bridge)
        .environment(\.laaPalette, palette)
        .environment(\.colorScheme, scheme)
        .preferredColorScheme(scheme)

        let style: UIUserInterfaceStyle = palette.isDark ? .dark : .light
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            let previous = scene.windows.first(where: \.isKeyWindow)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(origin: .zero, size: canvasSize)
            window.backgroundColor = UIColor(palette.bg)
            window.traitOverrides.horizontalSizeClass = showsMac ? .compact : .regular
            window.traitOverrides.userInterfaceStyle = style
            let host = UIHostingController(rootView: canvas)
            host.view.backgroundColor = UIColor(palette.bg)
            host.safeAreaRegions = []
            window.rootViewController = host
            window.makeKeyAndVisible()
            defer {
                window.isHidden = true
                window.rootViewController = nil
                previous?.makeKeyAndVisible()
            }
            window.layoutIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            format.opaque = true
            let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
            }
            return image
        }

        let renderer = ImageRenderer(content: canvas)
        renderer.proposedSize = ProposedViewSize(canvasSize)
        renderer.scale = 2
        renderer.isOpaque = true
        let cgImage = try XCTUnwrap(renderer.cgImage, "ImageRenderer failed to produce CGImage")
        return UIImage(cgImage: cgImage, scale: 2, orientation: .up)
    }
}
#endif
