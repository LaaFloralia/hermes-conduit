#if LAA_BUILD
import XCTest
import UIKit
@testable import Conduit

/// Chat → Drive direct links (LAAChatDriveLinks, 2026-12-08): a bare or
/// Markdown `hortensia://drive` / `laa://drive` address in a 1:1 Chat or All
/// Staff message is drawn as a link that keeps its account, id, path and kind,
/// and a tap hands it to the app's Drive, not to Google's web page.
@MainActor
final class LAAChatDriveLinkTests: XCTestCase {
    private let bare = "hortensia://drive?account=workspace&id=1AbCdEfGhIjK_lmn-OP&kind=file"
    private let laaBare = "laa://drive?account=personal&id=1ZyXwVuTsRq&path=LAA%2F%E8%B3%87%E6%96%99%2Fplan.pdf&kind=file"

    private func query(_ url: URL) -> [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    /// The single Markdown link a linkified text holds: label and destination.
    private func onlyLink(_ markdown: String, file: StaticString = #filePath, line: UInt = #line) -> (label: String, url: URL)? {
        let regex = try! NSRegularExpression(pattern: #"\[([^\]]*)\]\(([^)\s]+)\)"#)
        let ns = markdown as NSString
        let matches = regex.matches(in: markdown, range: NSRange(location: 0, length: ns.length))
        XCTAssertEqual(matches.count, 1, markdown, file: file, line: line)
        guard let match = matches.first, let url = URL(string: ns.substring(with: match.range(at: 2))) else { return nil }
        return (ns.substring(with: match.range(at: 1)), url)
    }

    // MARK: Linking

    func testBareHortensiaAndLaaDriveLinksKeepEveryParameter() throws {
        let hortensia = try XCTUnwrap(onlyLink(LAAChatDriveLinks.linkified("動画はこちら \(bare) です")))
        XCTAssertEqual(hortensia.label, "`Google Drive`")
        XCTAssertEqual(hortensia.url.scheme, "hortensia")
        XCTAssertEqual(query(hortensia.url), ["account": "workspace", "id": "1AbCdEfGhIjK_lmn-OP", "kind": "file"])

        let laa = try XCTUnwrap(onlyLink(LAAChatDriveLinks.linkified("資料：\(laaBare)。")))
        XCTAssertEqual(laa.label, "`plan.pdf`", "A link naming a path shows the file's name")
        XCTAssertEqual(laa.url.scheme, "laa")
        XCTAssertEqual(query(laa.url), ["account": "personal", "id": "1ZyXwVuTsRq", "path": "LAA/資料/plan.pdf", "kind": "file"])
        let link = try XCTUnwrap(LAADriveDeepLink(url: laa.url))
        XCTAssertEqual(link.account?.rawValue, "personal")
        XCTAssertEqual(link.itemID, "1ZyXwVuTsRq")
        XCTAssertEqual(link.path, "LAA/資料/plan.pdf")
        XCTAssertEqual(link.kind, .file)
    }

    func testTrailingPunctuationAndJapaneseProseStayOutOfTheAddress() throws {
        let linked = LAAChatDriveLinks.linkified("確認: \(bare).")
        XCTAssertTrue(linked.hasSuffix(").") , linked)
        let prose = try XCTUnwrap(onlyLink(LAAChatDriveLinks.linkified("\(bare)を開いてください")))
        XCTAssertEqual(query(prose.url)["kind"], "file")
        XCTAssertTrue(LAAChatDriveLinks.linkified("\(bare)を開いてください").hasSuffix("を開いてください"))
    }

    func testMarkdownDriveLinkKeepsItsLabelAndAddress() throws {
        let written = "[承認動画](\(bare)) を見てください"
        let markdown = try XCTUnwrap(onlyLink(LAAChatDriveLinks.linkified(written)))
        XCTAssertEqual(markdown.label, "承認動画")
        XCTAssertEqual(query(markdown.url), ["account": "workspace", "id": "1AbCdEfGhIjK_lmn-OP", "kind": "file"])

        // A raw Japanese path in the destination is encoded so the parser keeps the link.
        let raw = "[計画](hortensia://drive?account=workspace&path=LAA/資料/plan.pdf&kind=file)"
        let encoded = try XCTUnwrap(onlyLink(LAAChatDriveLinks.linkified(raw)))
        XCTAssertEqual(encoded.label, "計画")
        XCTAssertEqual(query(encoded.url)["path"], "LAA/資料/plan.pdf")
    }

    func testCodeFencesUnknownAddressesAndOtherLinksStayAsWritten() {
        let fenced = "```\n\(bare)\n```"
        XCTAssertEqual(LAAChatDriveLinks.linkified(fenced), fenced)
        let autolink = "<\(bare)>"
        XCTAssertEqual(LAAChatDriveLinks.linkified(autolink), autolink)
        for text in ["hortensia://drive?id=bad id", "hortensia://drive/elsewhere/x", "hortensia://work?id=12345",
                     "https://drive.google.com/file/d/1AbCdEfGhIjK/view", "[web](https://example.com)", "おはようございます"] {
            XCTAssertEqual(LAAChatDriveLinks.linkified(text), text)
        }
        XCTAssertTrue(LAAChatDriveLinks.linkified("`\(bare)`").hasPrefix("[`Google Drive`](hortensia://drive?"),
                      "A code span holding only a Drive address takes the link")
    }

    // MARK: Chat and All Staff

    func testOneToOneChatAndAllStaffLinkBareAndMarkdownDriveAddresses() throws {
        let text = "動画 \(bare) と [資料](\(laaBare)) と Brain/Inbox/a.md"
        let message = ChatMessage(id: "m1", role: .assistant, content: text, timestamp: "1")
        let solo = LAAGroupChatMentions.presenting(message, group: nil).content
        let group = LAAGroup(id: LAAGroup.allStaffID, kind: .allStaff, name: "All Staff",
                             members: LAAGroup.eligible.map(LAAGroup.profile), main: LAAGroup.monet,
                             context: "", sessionID: "s-all")
        let room = LAAGroupChatMentions.presenting(message, group: group).content
        let member = LAAChatLinks.linkified(GroupRoomMentions.linkingMarkdown(text, members: []))
        for linked in [solo, room, member] {
            XCTAssertTrue(linked.contains("[`Google Drive`](\(bare))"), linked)
            XCTAssertTrue(linked.contains("[資料](\(laaBare))"), linked)
            XCTAssertTrue(linked.contains("](laa://doc?root=brain&path=Inbox/a.md)"), "Doc links still apply: \(linked)")
        }
        let drivePath = "hortensia://drive?account=workspace&path=Brain/a.md&kind=file"
        let nested = LAAChatLinks.linkified("見て \(drivePath)")
        XCTAssertFalse(nested.contains("laa://doc"), "A Brain path inside a Drive address is not a Doc link: \(nested)")
    }

    // MARK: Drawing and opening

    func testDrawnDriveLinkIsATappableLinkThatOpensDriveInTheApp() throws {
        let markdown = LAAChatLinks.linkified("動画 \(bare) と [資料](\(laaBare))")
        let attributed = try AttributedString(markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        let bridged = SelectableTextView.bridge(attributed, defaultFont: .systemFont(ofSize: 16), defaultColor: .label, linkColor: .systemTeal)
        let decorated = LAAFileLinks.decorated(bridged, color: .systemTeal)
        var urls: [URL] = []
        decorated.enumerateAttribute(.link, in: NSRange(location: 0, length: decorated.length)) { value, range, _ in
            guard let url = (value as? URL) ?? (value as? String).flatMap(URL.init(string:)) else { return }
            if !urls.contains(url) { urls.append(url) }
            XCTAssertGreaterThan(range.length, 0)
        }
        XCTAssertEqual(urls.map(\.absoluteString), [bare, laaBare], "Both addresses stay links, as written")

        let request = LAAWorkLinkRequest.shared
        for url in urls {
            let before = request.generation
            XCTAssertTrue(request.open(url), "A tap is handled in the app, not by the system browser")
            XCTAssertEqual(request.generation, before &+ 1)
            XCTAssertEqual(request.url, url)
            let link = try XCTUnwrap(request.driveLink, "The shells switch to Drive and Drive opens the item")
            XCTAssertEqual(link, LAADriveDeepLink(url: url))
            XCTAssertNotNil(link.itemID)
            XCTAssertEqual(link.kind, .file)
        }
    }
}
#endif
