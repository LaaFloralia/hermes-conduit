#if LAA_BUILD
import LAAKit
import SwiftUI
import UIKit
import XCTest
@testable import Conduit

@MainActor
final class LAAOwnerCollapsibleTextTests: XCTestCase {
    private let sampleLongJapanese = """
    先ほど音声入力でお伝えした件ですが、まずデザインシステムの余白とタイポグラフィを確認して、そのうえで送信メッセージは1〜2行に折りたたんで表示しつつ、裏側の履歴や検索やコピーは全文がそのまま残るようにしてください。さらにiPhoneとMacの両方でライト・ダーク・Dynamic Typeを確認したうえで、Drive動画の全画面クラッシュも直してリリースまでお願いします。
    """

    private let sampleShortJapanese = "了解です。そのまま進めてください。"

    func testPicturesParticipateInDisclosureEvenWithoutProse() {
        for long in [false, true] {
            for count in [0, 1, 4] {
                let inline = !long && count == 0
                for open in [false, true, false] {
                    XCTAssertEqual(LAAOwnerMessageCollapse.presentation(longText: long, imageCount: count, expanded: open),
                                   inline ? .inline : (open ? .expanded : .collapsed))
                }
            }
        }
    }

    func testAllStaffAndDirectPictureDisclosureSnapshots() throws {
        let suite = "owner-picture-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults, loadSavedConnection: false, clearSessionPresentationCache: {},
                             sessionPresentationCache: SessionPresentationCache(defaults: defaults))
        let refs = (1...4).map { "@file:/fixture/example-\($0).png" }.joined(separator: "\n")
        let parsed = GroupMessageParts(refs)
        XCTAssertEqual(parsed.files.filter { $0.kind == .image }.count, 4)
        for (kind, text) in [("only", ""), ("short", "Compare"), ("long", sampleLongJapanese)] {
            let message = ChatMessage(id: "direct", role: .user, content: text, timestamp: "1", attachments: parsed.files)
            XCTAssertEqual(LAAEmployeeChatPreview.renderable([message]).map(\.id), [message.id])
            for room in [false, true] {
                let id = room ? "all-staff" : message.id
                let key = LAAOwnerMessageCollapse.disclosureKey(for: id)
                let disclosure = ChatRowDisclosure()
                var heights: [CGFloat] = []
                let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                let previousWindow = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
                let scene = previousWindow?.windowScene ?? scenes.first
                for (step, open) in [false, true, false].enumerated() {
                    disclosure.willToggle(key, to: open)
                    let content = Group {
                        if room {
                            GroupUserBubble(text: refs + "\n" + text, members: [], timestamp: nil,
                                            disclosureID: id) { EmptyView() }
                        } else {
                            UserMessageContent(message: message, gatewayResolver: nil,
                                               sizeCategory: .large, chatTextSize: .default)
                        }
                    }
                    .frame(width: 350).fixedSize(horizontal: false, vertical: true)
                    .environment(\.chatRowDisclosure, disclosure).environmentObject(state)
                    let host = UIHostingController(rootView: content)
                    host.safeAreaRegions = []
                    let window = scene.map { UIWindow(windowScene: $0) }
                    if let window {
                        window.frame = CGRect(x: 0, y: 0, width: 350, height: 1200)
                        window.rootViewController = host
                        window.makeKeyAndVisible()
                        host.view.setNeedsLayout()
                        host.view.layoutIfNeeded()
                    }
                    defer {
                        if let window {
                            window.isHidden = true
                            window.rootViewController = nil
                            previousWindow?.makeKeyAndVisible()
                        }
                    }
                    let fit = host.sizeThatFits(in: CGSize(width: 350, height: 4000))
                    heights.append(fit.height)
                    host.view.frame = CGRect(origin: .zero, size: fit)
                    host.view.layoutIfNeeded()
                    let image = UIGraphicsImageRenderer(size: fit).image { ctx in host.view.layer.render(in: ctx.cgContext) }
                    let shot = XCTAttachment(image: image)
                    shot.name = "\(id)-pictures-\(kind)-\(step)"
                    shot.lifetime = .keepAlways
                    add(shot)
                }
                XCTAssertEqual(heights[0], heights[2], accuracy: 1)
                // GroupUserBubble adds the 50pt LAATranscriptOwnerTurn header and 30pt LAAMessageActionBar
                // around the collapsed bubble, while leaked photo rows add hundreds of points.
                let maxCollapsedHeight: CGFloat = room ? 185 : 150
                XCTAssertLessThan(heights[0], maxCollapsedHeight, "No photo or loading row can leak out of the summary")
                XCTAssertGreaterThan(heights[1], heights[0] + 80, "Expanding must build the four picture rows")
                XCTAssertEqual(message.attachments, parsed.files)
                XCTAssertEqual(message.content, text)
            }
        }
    }

    func testShortOneAndTwoLineMessagesDoNotCollapse() {
        let font = ChatTypography.font(for: .body, appearance: LAAReadingStyle.reading(.default))
        let width: CGFloat = 260

        let oneLine = OwnerVerbatimText.attributed(sampleShortJapanese, font: font, color: .label)
        let oneMeasurement = LAAOwnerMessageCollapse.measure(attributed: oneLine, font: font, textColor: .label, maxWidth: width)
        XCTAssertFalse(oneMeasurement.exceedsPreview, "1-line sent message must not show collapse chrome")
        XCTAssertNil(oneMeasurement.collapsedPreview)

        let twoLines = OwnerVerbatimText.attributed("1行目のメッセージ\n2行目のメッセージ", font: font, color: .label)
        let twoMeasurement = LAAOwnerMessageCollapse.measure(attributed: twoLines, font: font, textColor: .label, maxWidth: width)
        XCTAssertFalse(twoMeasurement.exceedsPreview, "2-line sent message must not show collapse chrome")
        XCTAssertNil(twoMeasurement.collapsedPreview)
    }

    func testLongOrMultiLineMessagesCollapseToTwoLinesWithEllipsis() {
        let font = ChatTypography.font(for: .body, appearance: LAAReadingStyle.reading(.default))
        let width: CGFloat = 260

        let threeExplicit = OwnerVerbatimText.attributed("1行目\n2行目\n3行目", font: font, color: .label)
        let threeMeasurement = LAAOwnerMessageCollapse.measure(attributed: threeExplicit, font: font, textColor: .label, maxWidth: width)
        XCTAssertTrue(threeMeasurement.exceedsPreview, "3 explicit lines must collapse")
        let threePreview = try? XCTUnwrap(threeMeasurement.collapsedPreview)
        XCTAssertTrue(threePreview?.string.hasSuffix("…") == true)
        XCTAssertFalse(threePreview?.string.contains("3行目") == true)

        let blankSeparated = OwnerVerbatimText.attributed("了解です。\n\n次にこの3点も確認してください。", font: font, color: .label)
        let blankMeasurement = LAAOwnerMessageCollapse.measure(attributed: blankSeparated, font: font, textColor: .label, maxWidth: width)
        XCTAssertTrue(blankMeasurement.exceedsPreview, "Blank-line separated 3-line message must collapse")
        XCTAssertTrue(blankMeasurement.collapsedPreview?.string.hasSuffix("…") == true)

        let longAttr = OwnerVerbatimText.attributed(sampleLongJapanese, font: font, color: .label)
        let longMeasurement = LAAOwnerMessageCollapse.measure(attributed: longAttr, font: font, textColor: .label, maxWidth: width)
        XCTAssertTrue(longMeasurement.exceedsPreview, "Long voice dictation must collapse")
        let preview = try? XCTUnwrap(longMeasurement.collapsedPreview)
        XCTAssertTrue(preview?.string.hasSuffix("…") == true)
        XCTAssertLessThan(preview?.length ?? Int.max, longAttr.length)

        // The generated collapsed preview itself must strictly fit within 2 lines.
        if let preview {
            let recheck = LAAOwnerMessageCollapse.measure(attributed: preview, font: font, textColor: .label, maxWidth: width)
            XCTAssertFalse(recheck.exceedsPreview, "Collapsed preview with ellipsis must never spill onto a 3rd line")
        }
    }

    func testMentionMarkdownRendersCleanlyInCollapsedPreview() {
        let font = ChatTypography.font(for: .body, appearance: LAAReadingStyle.reading(.default))
        let width: CGFloat = 240
        let mentionPrompt = "[@Monet](conduit-mention://staff/monet) " + sampleLongJapanese
        let attributed = OwnerVerbatimText.attributed(mentionPrompt, font: font, color: .label)
        let measurement = LAAOwnerMessageCollapse.measure(attributed: attributed, font: font, textColor: .label, maxWidth: width)
        XCTAssertTrue(measurement.exceedsPreview)
        let previewString = measurement.collapsedPreview?.string ?? ""
        XCTAssertTrue(previewString.contains("@Monet"))
        XCTAssertFalse(previewString.contains("conduit-mention://"), "Raw mention URL must never leak into collapsed preview")
    }

    func testDynamicTypeIncreasesLineWrappingAndTriggersCollapse() {
        let sample = "通常は二行に収まる文ですが文字を大きくすると三行になります。"

        let standardFont = ChatTypography.font(
            for: .body,
            appearance: LAAReadingStyle.reading(.default),
            environmentCategory: .large
        )
        #if targetEnvironment(macCatalyst)
        let width: CGFloat = 360
        let scaledFont = ChatTypography.font(
            for: .body,
            appearance: LAAReadingStyle.reading(ChatTextAppearance(size: .largest, style: .standard))
        )
        #else
        let width: CGFloat = 275
        let scaledFont = ChatTypography.font(
            for: .body,
            appearance: LAAReadingStyle.reading(.default),
            environmentCategory: .accessibilityExtraExtraLarge
        )
        #endif
        XCTAssertGreaterThan(scaledFont.pointSize, standardFont.pointSize)

        XCTAssertFalse(
            LAAOwnerMessageCollapse.exceedsPreviewLines(text: sample, font: standardFont, maxWidth: width),
            "Message fitting within 2 lines at default size should not collapse"
        )
        XCTAssertTrue(
            LAAOwnerMessageCollapse.exceedsPreviewLines(text: sample, font: scaledFont, maxWidth: width),
            "Scaled/Dynamic Type size must collapse messages that wrap past 2 lines"
        )
    }

    func testDisclosurePersistenceAndMessageBubbleEquatableUnchanged() {
        let disclosure = ChatRowDisclosure()
        let key = LAAOwnerMessageCollapse.disclosureKey(for: "msg-42")
        XCTAssertFalse(disclosure.isExpanded(key, default: false))

        disclosure.willToggle(key, to: true)
        XCTAssertTrue(disclosure.isExpanded(key, default: false))

        disclosure.willToggle(key, to: false)
        XCTAssertFalse(disclosure.isExpanded(key, default: false))

        // Full message text remains intact and UserMessageContent Equatable gate is preserved.
        let message = ChatMessage(id: "msg-42", role: .user, content: sampleLongJapanese, timestamp: "2026-12-12T07:34:00Z")
        let a = UserMessageContent(message: message, gatewayResolver: nil, sizeCategory: .large, chatTextSize: .default)
        let b = UserMessageContent(message: message, gatewayResolver: nil, sizeCategory: .large, chatTextSize: .default)
        XCTAssertEqual(a, b)
        XCTAssertEqual(message.content, sampleLongJapanese)
    }

    func testMeasurementCachePreservesLinksAndAttributesAcrossRepeatedCalls() throws {
        let font = ChatTypography.font(for: .body, appearance: LAAReadingStyle.reading(.default))
        let width: CGFloat = 240
        let url = try XCTUnwrap(URL(string: "https://example.com/report"))
        let prompt = "https://example.com/report " + sampleLongJapanese
        let attributed = OwnerVerbatimText.attributed(prompt, font: font, color: .label)

        let first = LAAOwnerMessageCollapse.measure(attributed: attributed, font: font, textColor: .label, maxWidth: width)
        let second = LAAOwnerMessageCollapse.measure(attributed: attributed, font: font, textColor: .label, maxWidth: width)

        XCTAssertTrue(first.exceedsPreview)
        XCTAssertTrue(second.exceedsPreview)
        let firstPreview = try XCTUnwrap(first.collapsedPreview)
        let secondPreview = try XCTUnwrap(second.collapsedPreview)
        XCTAssertEqual(firstPreview.string, secondPreview.string)
        let linkAttr = secondPreview.attribute(.link, at: 0, effectiveRange: nil) as? URL
        XCTAssertEqual(linkAttr, url)
    }

    func testCaptureLightAndDarkChatAndWorkSessionPreviews() throws {
        guard let dir = ProcessInfo.processInfo.environment["LAA_COLLAPSIBLE_SHOT_DIR"], !dir.isEmpty else {
            return
        }
        let outputDir = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        let disclosure = ChatRowDisclosure()
        disclosure.willToggle(LAAOwnerMessageCollapse.disclosureKey(for: "chat-u3-expanded"), to: true)
        disclosure.willToggle(LAAOwnerMessageCollapse.disclosureKey(for: "work:s-shot:w-u3-expanded"), to: true)

        let bridge = LAABridgeSession(statusForTesting: .paired)

        let prefix = ProcessInfo.processInfo.environment["LAA_COLLAPSIBLE_SHOT_PREFIX"] ?? "after-"
        for style in [UIUserInterfaceStyle.light, .dark] {
            let suffix = style == .dark ? "dark" : "light"

            // 1. Chat preview: short 1-line, long default-collapsed, long expanded, AI reply
            let chatView = VStack(alignment: .leading, spacing: LAATranscriptMetrics.rowGap) {
                LAATranscriptOwnerTurn(continues: false, timestamp: "2026-12-12T07:30:00Z") {
                    LAAOwnerCollapsibleText(
                        text: sampleShortJapanese,
                        disclosureID: "chat-u1-short",
                        accessibilityPrefix: "chat.message.user"
                    )
                    .laaTranscriptOwnerBubble()
                }
                LAATranscriptOwnerTurn(continues: true, timestamp: "2026-12-12T07:31:00Z") {
                    LAAOwnerCollapsibleText(
                        text: sampleLongJapanese,
                        disclosureID: "chat-u2-collapsed",
                        accessibilityPrefix: "chat.message.user"
                    )
                    .laaTranscriptOwnerBubble()
                }
                LAATranscriptAgentTurn(name: "Monet", continues: false, role: "秘書", timestamp: "2026-12-12T07:32:00Z") {
                    LAASourceAvatarTile(symbolName: "sparkles")
                } content: {
                    MarkdownText(source: "承知しました。送信メッセージはデフォルトで1〜2行に折りたたみつつ、全文は履歴・検索・コピーにそのまま保持します。")
                }
                LAATranscriptOwnerTurn(continues: false, timestamp: "2026-12-12T07:33:00Z") {
                    LAAOwnerCollapsibleText(
                        text: sampleLongJapanese,
                        disclosureID: "chat-u3-expanded",
                        accessibilityPrefix: "chat.message.user"
                    )
                    .laaTranscriptOwnerBubble()
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .padding(.top, 48)
            .environment(\.chatRowDisclosure, disclosure)
            .environment(\.chatTextSize, LAAReadingStyle.reading(.default))

            try capture(chatView, bridge: bridge, style: style, name: "\(prefix)chat-collapsible-\(suffix)", to: outputDir.appendingPathComponent("\(prefix)chat-collapsible-\(suffix).png"))

            // 2. Work Session preview: short prompt, long default-collapsed prompt, AI reply, long expanded prompt
            let workMessages: [LAAWorkConversationMessage] = [
                .init(id: "w-u1-short", role: "user", text: "ビルド状況を確認してください。", timestamp: "2026-12-12T07:30:00Z"),
                .init(id: "w-u2-collapsed", role: "user", text: sampleLongJapanese, timestamp: "2026-12-12T07:31:00Z"),
                .init(id: "w-a1", role: "assistant", text: "原因を特定しました。Drive動画の全画面遷移でコンテキストを非同期参照していた箇所を同期読み取りに修正し、回帰テストを追加しました。", timestamp: "2026-12-12T07:32:00Z"),
                .init(id: "w-u3-expanded", role: "user", text: sampleLongJapanese, timestamp: "2026-12-12T07:33:00Z"),
            ]
            let workView = VStack(alignment: .leading, spacing: LAATranscriptMetrics.rowGap) {
                ForEach(workMessages, id: \.id) { message in
                    LAAWorkMessageRow(
                        message: message,
                        sessionID: "s-shot",
                        agentName: "Gemini 4 Neon · High",
                        continues: false,
                        responseSize: ChatTypography.defaultSize.rawValue,
                        onQuote: { _ in }
                    )
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, LAASpacing.horizontal)
            .padding(.top, 48)
            .environment(\.chatRowDisclosure, disclosure)

            try capture(workView, bridge: bridge, style: style, name: "\(prefix)work-collapsible-\(suffix)", to: outputDir.appendingPathComponent("\(prefix)work-collapsible-\(suffix).png"))
        }
    }

    private func capture<V: View>(_ view: V, bridge: LAABridgeSession, style: UIUserInterfaceStyle, name: String, to url: URL) throws {
        let screen = ZStack {
            LAAColor.background.ignoresSafeArea()
            view
        }
        .environmentObject(bridge)
        .environment(\.locale, Locale(identifier: "ja_JP"))
        .preferredColorScheme(style == .dark ? .dark : .light)

        let host = UIHostingController(rootView: screen)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let previous = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
        let size = CGSize(width: 440, height: 956)
        let window: UIWindow
        if let scene = previous?.windowScene ?? scenes.first {
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(origin: .zero, size: size)
        } else {
            window = UIWindow(frame: CGRect(origin: .zero, size: size))
        }
        window.traitOverrides.horizontalSizeClass = .compact
        window.traitOverrides.verticalSizeClass = .regular
        window.traitOverrides.userInterfaceStyle = style
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        host.view.layoutIfNeeded()

        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        try XCTUnwrap(image.pngData()).write(to: url)
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
#endif
