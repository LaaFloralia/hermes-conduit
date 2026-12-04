#if LAA_BUILD
import XCTest
import SwiftUI
import UIKit
@testable import Conduit

/// Renders a staff reply's stamp row, action bar and stamp palette at the
/// owner's 440 pt width, light and dark, for the before/after record of a
/// change to them (kept as the result bundle's attachments).
@MainActor
final class LAAStampShotTests: XCTestCase {

    static let stamps = ["👍", "🙏", "🎉"]

    @ViewBuilder
    static func reply(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: title).font(.caption).foregroundStyle(LAAColor.secondaryText)
            Text(verbatim: "Ada：本日の検証結果をまとめました。残件は2件です。").foregroundStyle(LAAColor.text)
        }
    }

    static var reactions: [MessageReaction] {
        [MessageReaction(emoji: "✅", author: "agent", at: 1)]
            + stamps.map { MessageReaction(emoji: $0, author: "user", at: 2) }
    }

    @ViewBuilder
    static var allStaff: some View {
        VStack(alignment: .leading, spacing: 6) {
            reply("All Staff")
            MessageReactionChips(reactions: reactions, agentName: "Ada", onToggle: { _ in })
            LAAMessageActionBar(text: "x", onQuote: nil, onReply: {}, onReact: { _ in },
                                selectedStamps: stamps, multiStamp: true, wideTargets: true)
            LAAStampPalette(selected: stamps, onToggle: { _ in }, onAdd: {})
                .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: LAARadius.card))
        }
    }

    @ViewBuilder
    static var direct: some View {
        VStack(alignment: .leading, spacing: 6) {
            reply("1:1 Chat")
            MessageReactionChips(reactions: reactions, agentName: "Ada", onToggle: { _ in })
            LAAMessageActionBar(text: "x", onQuote: nil, onReply: {}, onReact: { _ in },
                                liked: true, onLike: {}, onRead: {}, selectedStamps: stamps, multiStamp: true)
        }
    }

    func testStaffReplyShots() throws {
        try shoot(VStack(alignment: .leading, spacing: 28) { Self.allStaff; Self.direct }, name: "after-staff-reply")
    }

    func shoot(_ content: some View, name: String) throws {
        for style in [ColorScheme.light, .dark] {
            let view = content
                .padding(20)
                .frame(width: 440, alignment: .leading)
                .background(LAAColor.background)
                .environment(\.colorScheme, style)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 3
            let image = try XCTUnwrap(renderer.uiImage, "the reply must render")
            XCTAssertEqual(image.size.width, 440, accuracy: 0.5)
            XCTAssertGreaterThan(image.size.height, 120)
            let file = "\(name)-\(style == .dark ? "dark" : "light").png"
            let attachment = XCTAttachment(image: image)
            attachment.name = file
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
}
#endif
