#if LAA_BUILD && DEBUG
import SwiftUI
import UIKit
import XCTest
@testable import Conduit

/// 440 × 956 pt light and dark captures of the chat composer's model and
/// effort capsules after the Chat Fast control was removed.
/// Attachments are exported from the result bundle.
@MainActor
final class LAAChatFastSnapshotTests: XCTestCase {
    func testComposerCapsulesLightAndDark() throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            try capture(gallery, style: style, name: "chat-composer-\(style == .dark ? "dark" : "light")")
        }
    }

    private func composer(_ model: String, _ provider: String, _ effort: String,
                          name: String? = nil, changing: Bool = false, running: Bool = false) -> some View {
        // The composer's controls row as ComposerBar lays it out: + at the
        // start, Send (Stop and Send while a reply runs) at the end, and the
        // capsules on their own line above them when their names need it.
        LAAComposerControlsRow {
            LAAGlassActionButton(systemImage: "photo", label: "写真", role: .neutral) {}
            LAAWrapRow {
                LAAModelEffortPickers(model: model, provider: provider, effort: effort, name: name,
                                      changingModel: changing, identifier: "snapshot") {
                    EmptyView()
                } effortMenu: {
                    EmptyView()
                }
            }
            HStack(spacing: LAASpacing.x2) {
                if running { LAAGlassActionButton(systemImage: "stop.fill", label: "停止", role: .stop) {} }
                LAAGlassActionButton(systemImage: "arrow.up", label: "送信") {}
            }
        }
    }

    private func row(_ title: String, _ content: some View) -> some View {
        VStack(alignment: .leading, spacing: LAASpacing.x2) {
            Text(verbatim: title).font(.caption).foregroundStyle(LAAColor.secondaryText)
            content
        }
    }

    private var gallery: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LAASpacing.x5) {
                row("Opus 5.5 · High", composer("claude-opus-5-5", "claude", "high"))
                row("Opus 5.5 · High・返信中", composer("claude-opus-5-5", "claude", "high", running: true))
                row("GPT 6.2 Astra · XHigh", composer("gpt-6.2-astra", "openai-codex", "xhigh"))
                row("Mythos 5.2 · Max", composer("claude-mythos-5-2", "claude", "max"))
                row("Mythos 5.2 · Ultra Code・返信中", composer("claude-mythos-5-2", "claude", "ultracode", running: true))
                row("DeepSeek · High・変更中", composer("deepseek-v4.1-flash", "laa-dsh", "high", changing: true))
            }
            .padding(LAASpacing.horizontal)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(LAAColor.background.ignoresSafeArea())
    }

    private func capture<V: View>(_ view: V, style: UIUserInterfaceStyle, settle: TimeInterval = 0.8, name: String) throws {
        let screen = view
            .environment(\.locale, Locale(identifier: "ja_JP"))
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
    }
}
#endif
