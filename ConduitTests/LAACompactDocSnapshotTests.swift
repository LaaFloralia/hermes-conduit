#if LAA_BUILD && DEBUG
import LAAKit
import SwiftUI
import XCTest
@testable import Conduit

@MainActor
final class LAACompactDocSnapshotTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("doc-snapshot-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Brain/Company"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Brain/Inbox"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("HQ/tools"), withIntermediateDirectories: true)
        try Data("# Start\n\nBrain note.\n".utf8).write(to: root.appendingPathComponent("Brain/Company/Start.md"))
        try Data("# Memo\n\nInbox note.\n".utf8).write(to: root.appendingPathComponent("Brain/Inbox/Memo.md"))
        try Data("# Rules\n\nHQ note.\n".utf8).write(to: root.appendingPathComponent("HQ/tools/USE.md"))
    }

    override func tearDownWithError() throws {
        LAABrainLocalVault.snapshotFixtureRoot = nil
        try? FileManager.default.removeItem(at: root)
    }

    func testDocHomeAndRenameAtOwnerSizeLightAndDark() throws {
        LAABrainLocalVault.snapshotFixtureRoot = root
        defer { LAABrainLocalVault.snapshotFixtureRoot = nil }
        let bridge = LAABridgeSession(statusForTesting: .unpaired)
        let renameTarget = LAABrainItemTarget.folder(path: "Brain/Company", name: "Company")

        for style in [UIUserInterfaceStyle.light, .dark] {
            let lightDark = style == .dark ? "dark" : "light"
            try capture("doc-home-\(lightDark)", style, bridge) {
                AnyView(LAABrainView(onRequestSettings: {}).environment(\.laaDesktop, false))
            }
            try capture("doc-rename-\(lightDark)", style, bridge) {
                AnyView(LAABrainRenameView(root: root, rootName: "LAA", target: renameTarget) { _ in }
                    .environment(\.laaDesktop, false))
            }
            try capture("doc-brain-folder-\(lightDark)", style, bridge) {
                AnyView(NavigationStack {
                    ZStack {
                        LAAColor.background.ignoresSafeArea()
                        VStack(alignment: .leading, spacing: LAASpacing.x2) {
                            LAABrainDesktopBreadcrumb(folder: "Brain/Company", rootName: "Doc") { _ in }
                            HStack(spacing: LAASpacing.x3) {
                                Image(systemName: "folder").foregroundStyle(LAAColor.link)
                                Text(verbatim: "Subfolder").laaTextStyle(.body).foregroundStyle(LAAColor.text)
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.forward")
                                    .font(.system(size: LAAType.canvas.label, weight: .semibold))
                                    .foregroundStyle(LAAColor.secondaryText)
                            }
                            .frame(maxWidth: .infinity, minHeight: LAACanvas.iphone.rowMinHeight, alignment: .leading)
                            .overlay(alignment: .bottom) { Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule) }
                            HStack(alignment: .top, spacing: LAASpacing.x4) {
                                Image(systemName: "doc.text").foregroundStyle(LAAColor.link)
                                Text(verbatim: "Start").laaTextStyle(.body).foregroundStyle(LAAColor.text)
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, LAASpacing.x2)
                            .frame(maxWidth: .infinity, minHeight: LAACanvas.iphone.rowMinHeight, alignment: .leading)
                            .overlay(alignment: .bottom) { Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule) }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, LAACanvas.iphone.margin)
                        .padding(.vertical, LAASpacing.x2)
                    }
                    .toolbar {
                        if #available(iOS 26.0, *) {
                            ToolbarItem(placement: .topBarLeading) {
                                LAADocBackButton(title: "Brain") {}
                            }
                            .sharedBackgroundVisibility(.hidden)
                            ToolbarItem(placement: .topBarTrailing) {
                                LAACompactGlassIcon(icon: .new, systemName: "plus", tint: LAAColor.link)
                            }
                            .sharedBackgroundVisibility(.hidden)
                        } else {
                            ToolbarItem(placement: .topBarLeading) {
                                LAADocBackButton(title: "Brain") {}
                            }
                            ToolbarItem(placement: .topBarTrailing) {
                                LAACompactGlassIcon(icon: .new, systemName: "plus", tint: LAAColor.link)
                            }
                        }
                    }
                }.environment(\.laaDesktop, false))
            }
        }
    }

    private func capture(_ name: String, _ style: UIUserInterfaceStyle, _ bridge: LAABridgeSession,
                         content: () -> AnyView) throws {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let previous = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
        let scene = try XCTUnwrap(previous?.windowScene ?? scenes.first)
        let insets = previous?.safeAreaInsets ?? .zero
        let host = UIHostingController(rootView: content()
            .environmentObject(bridge)
            .preferredColorScheme(style == .dark ? .dark : .light))
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 440 + insets.left + insets.right, height: 956)
        window.traitOverrides.horizontalSizeClass = .compact
        window.traitOverrides.verticalSizeClass = .regular
        window.traitOverrides.userInterfaceStyle = style
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        RunLoop.current.run(until: Date().addingTimeInterval(1.2))
        host.view.layoutIfNeeded()
        XCTAssertEqual(window.bounds.width - host.view.safeAreaInsets.left - host.view.safeAreaInsets.right, 440, accuracy: 0.5)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = true
        let rendered = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        let crop = CGRect(x: host.view.safeAreaInsets.left * 3, y: 0, width: 1320, height: 2868)
        let cgImage = try XCTUnwrap(rendered.cgImage?.cropping(to: crop))
        let image = UIImage(cgImage: cgImage, scale: 3, orientation: .up)
        XCTAssertEqual(image.size, CGSize(width: 440, height: 956))
        if let dir = ProcessInfo.processInfo.environment["LAA_DOC_SNAPSHOT_DIR"], !dir.isEmpty {
            let folder = URL(fileURLWithPath: dir, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if let png = image.pngData() {
                try png.write(to: folder.appendingPathComponent("after-\(name).png"))
            }
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = "\(name)-440x956"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
#endif
