#if LAA_BUILD
import XCTest
import SwiftUI
import UIKit
@testable import Conduit

/// Copying several lines of a Session reply keeps every line (owner,
/// 2026-12-11: 「Sessionのチャット内容を複数行選択してコピーしようとすると、
/// 2行目が消える」). The Session transcript now joins prose runs as Chat does,
/// so lines 1–3 of a reply sit in one text view, and a selection that still
/// crosses views is copied whole by the coordinator.
@MainActor
final class LAAWorkSelectionCopyTests: XCTestCase {
    /// A typical Work reply: a lead line, then two list lines, one naming a Mac path.
    private let reply = "1行目の説明です。\n\n- 2行目 /Users/laa/work/a.swift を更新\n- 3行目の結論"

    func testSessionTranscriptJoinsProseRunsLikeChat() {
        XCTAssertTrue(LAAWorkTranscriptSelection.joinsProseRuns)
        let blocks = MarkdownParser.parse(reply)
        XCTAssertEqual(MarkdownProseRun.ranges(in: blocks), [0..<blocks.count],
                       "the lead paragraph and both list lines share one text view")
    }

    func testSelectingThreeLinesOfAJoinedReplyCopiesLineTwo() throws {
        let source = LAAFileLinks.linkified(reply) { LAAFileLinks.workLink($0, cwd: "/Users/laa/work") }
        let blocks = MarkdownParser.parse(source)
        let run = try XCTUnwrap(MarkdownProseRun.ranges(in: blocks).first)
        let joined = MarkdownProseRun.attributedText(
            for: blocks[run], references: .empty, foregroundStyle: LAAColor.text,
            usesAccentSurface: false, chatTextSize: .default, usesLAARichContentStyle: true
        )
        // As drawn: the file link gains its glyph, which copies as nothing.
        let drawn = LAAFileLinks.decorated(joined, color: .systemBlue)
        let textView = UITextView()
        textView.attributedText = drawn
        let shown = drawn.string as NSString
        let start = shown.range(of: "1行目").location
        let end = NSMaxRange(shown.range(of: "3行目の結論"))
        textView.selectedRange = NSRange(location: start, length: end - start)

        let copied = try XCTUnwrap(MarkdownProseRun.copiedSelection(in: textView)?.string)
        let lines = copied.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 3, copied)
        XCTAssertEqual(lines.first, "1行目の説明です。")
        XCTAssertTrue(lines[1].hasPrefix("• 2行目 "), copied)
        XCTAssertTrue(lines[1].contains("a.swift"), "line 2 keeps its path text: \(copied)")
        XCTAssertFalse(lines[1].contains("\u{FFFC}"), "the file glyph copies as nothing")
        XCTAssertEqual(lines.last, "• 3行目の結論")
    }

    func testCrossBlockSelectionCopiesTheMiddleLine() throws {
        // A reply whose lines are separate views (a code block keeps its own).
        let blocks = MarkdownParser.parse("1行目\n\n2行目\n\n```\n3行目\n```")
        let descriptors = MarkdownSelectionSegmentPlan.descriptors(for: blocks)
        XCTAssertEqual(descriptors.map(\.id), ["block-0", "block-1", "block-2-code"])
        let coordinator = MarkdownSelectionCoordinator()
        coordinator.replaceSegments(descriptors, revision: "work-three-lines")
        for (descriptor, text) in zip(descriptors, ["1行目", "2行目", "3行目"]) {
            let textView = SelectableTextView.makeTextView()
            textView.attributedText = NSAttributedString(string: text)
            coordinator.register(descriptor: descriptor, textView: textView)
        }

        let copied = coordinator.copiedAttributedText(
            from: MarkdownSelectionEndpoint(segmentID: "block-0", offset: 0),
            to: MarkdownSelectionEndpoint(segmentID: "block-2-code", offset: 3)
        )
        XCTAssertEqual(copied.string, "1行目\n\n2行目\n\n3行目")
    }
}
#endif
