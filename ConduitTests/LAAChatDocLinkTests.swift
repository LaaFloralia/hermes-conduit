#if LAA_BUILD
import XCTest
import UIKit
@testable import Conduit

/// Chat → Doc file links (LAAChatDocLinks, owner 2026-12-04): which links
/// open a Brain/HQ note in Doc, what stays out, how chat text is linked and
/// drawn, and where Doc reads the note.
@MainActor
final class LAAChatDocLinkTests: XCTestCase {
    private func target(_ path: String) -> LAADocTarget? { LAAChatDocLinks.target(forPath: path) }

    // MARK: Recognition

    func testRecognizesManagedBrainAndHQPaths() {
        XCTAssertEqual(LAAChatDocLinks.target(for: URL(string: "file:///Users/laa/Brain/Inbox/Harness%E8%AA%BF%E6%9F%BB.md")!),
                       LAADocTarget(root: .brain, path: "Inbox/Harness調査.md", anchor: nil))
        XCTAssertEqual(target("file:///Users/laa/Brain/Inbox/Harness調査.md"), LAADocTarget(root: .brain, path: "Inbox/Harness調査.md", anchor: nil))
        XCTAssertEqual(target("/Users/laa/hq/tools/APP-RELEASE.md"), LAADocTarget(root: .hq, path: "tools/APP-RELEASE.md", anchor: nil))
        XCTAssertEqual(target("Brain/Memory/decisions.md#tools"), LAADocTarget(root: .brain, path: "Memory/decisions.md", anchor: "tools"))
        XCTAssertEqual(target("HQ/tools/RUNTIME.md"), LAADocTarget(root: .hq, path: "tools/RUNTIME.md", anchor: nil))
        XCTAssertEqual(target("~/Brain/a.md")?.root, .brain)
        XCTAssertEqual(LAAChatDocLinks.target(for: URL(string: "Brain/a.md#%E7%B5%90%E8%AB%96")!)?.anchor, "結論")
        XCTAssertEqual(LAAChatDocLinks.target(for: URL(string: "conduit://file?path=Brain/Inbox/a.md")!)?.path, "Inbox/a.md",
                       "The chat's own path link for a Brain note opens Doc, not the Folder tab")
        XCTAssertNil(LAAChatDocLinks.target(for: URL(string: "file:///Users/laa/Brain/a.md#L42")!)?.anchor, "A line is not a heading")
    }

    func testRejectsTraversalHiddenAndUnmanagedPaths() {
        let refused = [
            "Brain/../hq/secret.md", "Brain/./a.md", "Brain//a.md", "Brain/.obsidian/a.md", "HQ/.git/config.md",
            "Brain/%2E%2E/hq/a.md", "/Users/laa/../laa/Brain/a.md", "/etc/Brain/a.md", "/private/var/Brain/a.md",
            "/Users/laa/dev/Brain/a.md", "dev/Brain/a.md", "Inbox/a.md", "Brain", "Brain/", "Brain/a.png", "Brain/.md",
            "Brain/a\\b.md", "Brain/a\u{0}.md",
        ]
        for path in refused { XCTAssertNil(target(path), path) }
        XCTAssertNil(LAAChatDocLinks.target(for: URL(string: "file://evil.example/Users/laa/Brain/a.md")!), "A file URL on another host")
        XCTAssertNil(LAAChatDocLinks.target(for: URL(string: "laa://doc?root=brain&path=../hq/a.md")!))
        XCTAssertNil(LAAChatDocLinks.target(for: URL(string: "laa://doc?root=etc&path=a.md")!))
        XCTAssertNil(LAAChatDocLinks.target(for: URL(string: "conduit://file?path=src/README.md")!), "Other paths keep the Folder tab")
    }

    func testExternalURLsPassThrough() {
        for raw in ["https://example.com/Brain/a.md", "http://example.com/hq/a.md", "mailto:a@example.com",
                    "https://drive.google.com/file/d/1AbCdEfGhIjKlMnOp/view"] {
            XCTAssertNil(LAAChatDocLinks.target(for: URL(string: raw)!), raw)
        }
    }

    func testLinkRoundTripsThroughItsURL() throws {
        let original = LAADocTarget(root: .hq, path: "tools/A B+C 調査.md", anchor: "節 1")
        let url = try XCTUnwrap(LAAChatDocLinks.url(for: original))
        XCTAssertEqual(url.scheme, "laa")
        XCTAssertEqual(url.host, "doc")
        XCTAssertEqual(LAAChatDocLinks.target(for: url), original)
    }

    // MARK: Chat text

    func testFindsPathsInJapaneseProse() {
        func found(_ text: String) -> [String] {
            let ns = text as NSString
            return LAAChatDocLinks.matches(in: text).map { ns.substring(with: $0.range) }
        }
        XCTAssertEqual(found("詳細はBrain/Inbox/Harness調査.mdにあります"), ["Brain/Inbox/Harness調査.md"])
        XCTAssertEqual(found("see /Users/laa/hq/tools/APP-RELEASE.md#配信、と"), ["/Users/laa/hq/tools/APP-RELEASE.md#配信"])
        XCTAssertEqual(found("「HQ/AGENTS.md」を見て"), ["HQ/AGENTS.md"])
        XCTAssertEqual(found("file:///Users/laa/Brain/a.md."), ["file:///Users/laa/Brain/a.md"])
        XCTAssertEqual(found("dev/Brain/a.md, myBrain/a.md, @Ada"), [])
    }

    func testLinkifiedKeepsCodeLinksAndMentions() {
        let text = """
        @Ada see Brain/Inbox/Harness調査.md#結論 and `HQ/tools/RUNTIME.md` and [notes](Brain/Memory/decisions.md) and [web](https://example.com/Brain/a.md)
        ```
        Brain/a.md
        ```
        """
        let lines = LAAChatDocLinks.linkified(text).components(separatedBy: "\n")
        XCTAssertTrue(lines[0].hasPrefix("@Ada see [`Harness調査.md › 結論`](laa://doc?root=brain&path=Inbox/Harness"), lines[0])
        XCTAssertTrue(lines[0].contains("[`RUNTIME.md`](laa://doc?root=hq&path=tools/RUNTIME.md)"), lines[0])
        XCTAssertTrue(lines[0].contains("[notes](laa://doc?root=brain&path=Memory/decisions.md)"), lines[0])
        XCTAssertTrue(lines[0].contains("[web](https://example.com/Brain/a.md)"), "A web page stays a web link")
        XCTAssertEqual(lines[2], "Brain/a.md", "Fenced code stays as written")
        XCTAssertEqual(LAAChatDocLinks.linkified("@Ada おはようございます"), "@Ada おはようございます")
    }

    func testChatPresentationLinksNotesInOneToOneAndGroups() {
        let message = ChatMessage(id: "m1", role: .assistant, content: "Brain/Inbox/Harness調査.md にまとめました", timestamp: "1")
        let solo = LAAGroupChatMentions.presenting(message, group: nil).content
        XCTAssertTrue(solo.hasPrefix("[`Harness調査.md`](laa://doc?root=brain&path="), solo)

        let group = LAAGroup(id: LAAGroup.allStaffID, kind: .allStaff, name: "All Staff",
                             members: LAAGroup.eligible.map(LAAGroup.profile), main: LAAGroup.monet,
                             context: "", sessionID: "s-all")
        let linked = LAAGroupChatMentions.linkingMarkdown("@Iris HQ/design/DESIGN.md を確認してください", group: group)
        XCTAssertTrue(linked.contains("[`DESIGN.md`](laa://doc?root=hq&path=design/DESIGN.md)"), linked)
        XCTAssertTrue(linked.contains("[@Iris](conduit-mention://agent?"), "Mentions keep their own links")
    }

    // MARK: Drawing

    func testDocLinksTakeUnderlineAndStaffMentionsStayPlain() throws {
        let markdown = LAAChatDocLinks.linkified("Brain/a.md と [Argus](conduit-mention://staff?p=laa-argus) と [web](https://example.com)")
        let attributed = try AttributedString(markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        let bridged = SelectableTextView.bridge(attributed, defaultFont: .systemFont(ofSize: 16), defaultColor: .label, linkColor: .systemTeal)
        let decorated = LAAFileLinks.decorated(bridged, color: .systemTeal)
        var docUnderlined = false
        var staffLinked = false
        var webKept = false
        decorated.enumerateAttributes(in: NSRange(location: 0, length: decorated.length)) { attributes, range, _ in
            let text = (decorated.string as NSString).substring(with: range)
            if let url = attributes[LAAChatDocLinks.attribute] as? URL, LAAChatDocLinks.target(for: url) != nil, !text.isEmpty {
                docUnderlined = docUnderlined || (attributes[.underlineStyle] as? Int) == NSUnderlineStyle.single.rawValue
                XCTAssertNil(attributes[.link], "A Doc link draws its own underline, outside the text view's link style")
            }
            if let url = attributes[.link] as? URL, url.scheme == "https" {
                webKept = true
                XCTAssertNil(attributes[.underlineStyle], "A web link keeps the link style")
            }
            if text.contains("Argus") {
                staffLinked = staffLinked || attributes[.link] != nil || attributes[.underlineStyle] != nil
            }
        }
        XCTAssertTrue(docUnderlined, "A Doc link draws a 1 px underline")
        XCTAssertTrue(webKept, "The web page stays a link")
        XCTAssertFalse(staffLinked, "A staff mention is not a link and has no underline")
    }

    // MARK: Opening in Doc

    func testRouterHandsTheTargetToDoc() {
        let router = LAASearchRouter()
        router.isPresented = true
        let target = LAADocTarget(root: .brain, path: "Inbox/a.md", anchor: "結論")
        router.openDoc(target)
        XCTAssertEqual(router.pendingDocTarget, target)
        XCTAssertFalse(router.isPresented, "Search closes so Doc shows")
    }

    func testNotesHandoffMapsDocAndBrainLinksToLaaNotes() throws {
        let target = LAADocTarget(root: .hq, path: "tools/a+b.md", anchor: "概要")
        let mapped = try XCTUnwrap(LAANotesHandoff.url(for: target))
        XCTAssertEqual(mapped.scheme, "laanotes")
        XCTAssertEqual(mapped.host, "doc")
        XCTAssertEqual(mapped.fragment?.removingPercentEncoding ?? mapped.fragment, "概要")
        XCTAssertTrue(mapped.absoluteString.contains("a%2Bb.md"))

        XCTAssertEqual(LAANotesHandoff.url(for: URL(string: "laa://doc")!)?.absoluteString, "laanotes://doc")
        XCTAssertEqual(LAANotesHandoff.url(for: URL(string: "hortensia://doc?root=hq&path=AGENTS.md")!)?.absoluteString,
                       "laanotes://doc?root=hq&path=AGENTS.md")
        XCTAssertEqual(LAANotesHandoff.url(for: URL(string: "hortensia://brain/Inbox/x.md")!)?.absoluteString,
                       "laanotes://doc?root=brain&path=Inbox/x.md")
        XCTAssertEqual(LAANotesHandoff.url(for: URL(string: "laa://brain/bf_YWJj")!)?.absoluteString,
                       "laanotes://brain/bf_YWJj")
        XCTAssertEqual(LAANotesHandoff.url(for: URL(string: "hortensia://daily")!)?.absoluteString, "laanotes://daily")
        XCTAssertEqual(LAANotesHandoff.url(for: URL(string: "laa://tasks")!)?.absoluteString, "laanotes://tasks")
        XCTAssertEqual(LAANotesHandoff.url(for: URL(string: "hortensia://tasks?new=1")!)?.absoluteString, "laanotes://tasks?new=1")
        XCTAssertEqual(LAANotesHandoff.url(for: URL(string: "laa://tasks/BUS-642")!)?.absoluteString, "laanotes://tasks/BUS-642")
        XCTAssertEqual(LAANotesHandoff.url(for: URL(string: "laa://work/tasks")!)?.absoluteString, "laanotes://tasks")
        XCTAssertEqual(LAANotesHandoff.url(for: URL(string: "hortensia://work/tasks/linear%3ABUS-123")!)?.absoluteString,
                       "laanotes://tasks/linear:BUS-123")
        XCTAssertNil(LAANotesHandoff.url(for: URL(string: "laa://work/tasks/a/b")!))
        XCTAssertNil(LAANotesHandoff.url(for: URL(string: "laa://work/tasks/..")!))
        XCTAssertNil(LAANotesHandoff.url(for: URL(string: "hortensia://work/sessions/s1")!))
        XCTAssertNil(LAANotesHandoff.url(for: URL(string: "https://example.com")!))
    }

    func testResolutionPicksWhereDocReadsTheNote() {
        let brain = LAADocTarget(root: .brain, path: "Inbox/a.md", anchor: nil)
        let hq = LAADocTarget(root: .hq, path: "tools/b.md", anchor: nil)
        XCTAssertEqual(LAAChatDocLinks.resolve(brain, usesLocal: false, localRootName: nil, canSwitchLocation: false,
                                               remoteAvailable: true) { _ in false }, .note(path: "Inbox/a.md"))
        XCTAssertEqual(LAAChatDocLinks.resolve(hq, usesLocal: false, localRootName: nil, canSwitchLocation: false,
                                               remoteAvailable: true) { _ in false }, .remoteHQ(path: "tools/b.md"))
        XCTAssertEqual(LAAChatDocLinks.resolve(hq, usesLocal: false, localRootName: nil, canSwitchLocation: false,
                                               remoteAvailable: false) { _ in false }, .unavailable)
        XCTAssertEqual(LAAChatDocLinks.resolve(brain, usesLocal: true, localRootName: "LAA", canSwitchLocation: false,
                                               remoteAvailable: true) { $0 == "Brain/Inbox/a.md" }, .note(path: "Brain/Inbox/a.md"))
        XCTAssertEqual(LAAChatDocLinks.resolve(hq, usesLocal: true, localRootName: "LAA", canSwitchLocation: false,
                                               remoteAvailable: true) { $0 == "hq/tools/b.md" }, .note(path: "hq/tools/b.md"))
        XCTAssertEqual(LAAChatDocLinks.resolve(hq, usesLocal: true, localRootName: "hq", canSwitchLocation: true,
                                               remoteAvailable: true) { $0 == "tools/b.md" }, .note(path: "tools/b.md"))
        XCTAssertEqual(LAAChatDocLinks.resolve(hq, usesLocal: true, localRootName: "Brain", canSwitchLocation: true,
                                               remoteAvailable: true) { _ in false }, .switchLocation(.hq, path: "tools/b.md"))
        XCTAssertEqual(LAAChatDocLinks.resolve(brain, usesLocal: true, localRootName: "Brain", canSwitchLocation: true,
                                               remoteAvailable: true) { _ in false }, .unavailable, "A missing note in its own root")
    }

    func testRemoteHQReferenceUsesTheBridgeHQDocumentID() {
        let reference = LAABrainReference(remoteHQPath: "tools/APP-RELEASE.md", anchor: "配信")
        XCTAssertTrue(reference.isRemoteHQ)
        XCTAssertEqual(reference.anchor, "配信")
        let encoded = String(reference.id.dropFirst(3)).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let padded = encoded + String(repeating: "=", count: (4 - encoded.count % 4) % 4)
        XCTAssertEqual(Data(base64Encoded: padded).flatMap { String(data: $0, encoding: .utf8) }, "hq/tools/APP-RELEASE.md")
        XCTAssertFalse(LAABrainReference(path: "tools/APP-RELEASE.md", includeInbox: true).isRemoteHQ)
    }

    func testHeadingOffsetFindsTheHeadingLine() {
        let text = "# T\n\n```\n## 結論\n```\n## 結論\n本文"
        XCTAssertEqual(LAAChatDocLinks.headingOffset(in: text, anchor: "結論"), 19, "The heading outside the fence")
        XCTAssertNil(LAAChatDocLinks.headingOffset(in: text, anchor: "なし"))
    }

    // MARK: Touch

    func testTapBandIsAtLeast44PointsAndOnlyForDocLinks() throws {
        let line = CGRect(x: 10, y: 10, width: 80, height: 20)
        let doc = try XCTUnwrap(LAAChatDocLinks.url(for: LAADocTarget(root: .brain, path: "a.md", anchor: nil)))
        XCTAssertGreaterThanOrEqual(LAAChatDocLinks.touchArea(line).height, 44)
        XCTAssertEqual(LAAChatDocLinks.url(near: CGPoint(x: 50, y: -1), links: [(line, doc)]), doc, "Above the glyphs, within the band")
        XCTAssertEqual(LAAChatDocLinks.url(near: CGPoint(x: 50, y: 20), links: [(line, doc)]), doc, "On the glyphs")
        XCTAssertNil(LAAChatDocLinks.url(near: CGPoint(x: 50, y: 60), links: [(line, doc)]))
        XCTAssertNil(LAAChatDocLinks.url(near: CGPoint(x: 50, y: -1), links: [(line, URL(string: "https://example.com")!)]),
                     "A web link keeps its own target")
    }

    // MARK: Work deep links

    func testWorkDeepLinksAreLinkifiedAndValidatedInChat() {
        let bareSession = "進捗はこちら laa://work/sessions/ses_0123456789abcdef を確認。"
        XCTAssertEqual(
            LAAChatLinks.linkified(bareSession),
            "進捗はこちら [`Work Session`](laa://work/sessions/ses_0123456789abcdef) を確認。"
        )
        let markdown = "詳細は [配信セッション](laa://work/sessions/ses_0123456789abcdef) と `laa://work/decisions/dec_0123456789abcdef`"
        XCTAssertEqual(
            LAAChatLinks.linkified(markdown),
            "詳細は [配信セッション](laa://work/sessions/ses_0123456789abcdef) と [`判断ボード`](laa://work/decisions/dec_0123456789abcdef)"
        )
        let fenced = "```\nlaa://work/sessions/ses_0123456789abcdef\n```"
        XCTAssertEqual(LAAChatLinks.linkified(fenced), fenced)
        XCTAssertNil(LAAChatWorkLinks.url("laa://work/unknown/bad"))
        XCTAssertNotNil(LAAChatWorkLinks.url("hortensia://work/projects/prj_0123456789ab"))
    }
}
#endif
