#if LAA_BUILD
import SwiftUI
import XCTest
@testable import Conduit

/// The decision body's readable block structure and the small inline Markdown subset.
@MainActor
final class LAADecisionFormattingTests: XCTestCase {
    func testBlankLinesAndSingleLinesBecomeParagraphBlocks() {
        let formatted = LAADecisionTextFormatter.format("第一段です。\n第二段です。\n\n第三段です。")
        XCTAssertEqual(formatted.blocks, [
            .paragraph("第一段です。"),
            .paragraph("第二段です。"),
            .paragraph("第三段です。"),
        ])
        XCTAssertTrue(formatted.technicalDetails.isEmpty)
    }

    func testNewlineAndInlineBulletMarkersBecomeItems() {
        let multiline = LAADecisionTextFormatter.format("導入します。\n- 公開する\n• 保留する\n・ 後で決める")
        XCTAssertEqual(multiline.blocks, [
            .paragraph("導入します。"),
            .bulletItem("公開する"),
            .bulletItem("保留する"),
            .bulletItem("後で決める"),
        ])

        let inline = LAADecisionTextFormatter.format("確認しました。 - 公開する - 保留する")
        XCTAssertEqual(inline.blocks, [
            .paragraph("確認しました。"),
            .bulletItem("公開する"),
            .bulletItem("保留する"),
        ])
    }

    func testLegacyInlineNumberedWallOfTextSplitsAfterJapaneseSentenceEnds() {
        let wall = "現在の確認結果です。1. 既存の行を隠します。2. Chatへの導線を追加します。3. 結果を親へ返します。"
        let formatted = LAADecisionTextFormatter.format(wall)
        XCTAssertEqual(formatted.blocks, [
            .paragraph("現在の確認結果です。"),
            .numberedItem(number: "1", text: "既存の行を隠します。"),
            .numberedItem(number: "2", text: "Chatへの導線を追加します。"),
            .numberedItem(number: "3", text: "結果を親へ返します。"),
        ])
    }

    func testFullWidthAndParenthesizedNumberMarkersAreReadAsNumbers() {
        let formatted = LAADecisionTextFormatter.format("次の通りです。 1． 公開する。2、 保留する。3) 後で決める")
        XCTAssertEqual(formatted.blocks, [
            .paragraph("次の通りです。"),
            .numberedItem(number: "1", text: "公開する。"),
            .numberedItem(number: "2", text: "保留する。"),
            .numberedItem(number: "3", text: "後で決める"),
        ])
    }

    func testInlineMarkdownBoldCodeAndMarkdownLinks() {
        let url = URL(string: "https://platform.claude.com/settings/billing")!
        let segments = LAADecisionTextFormatter.inlineSegments(in:
            "**重要** に `laa-bridge decide` を使い、[設定画面](https://platform.claude.com/settings/billing) を開く")
        XCTAssertEqual(segments, [
            .bold("重要"),
            .text(" に "),
            .code("laa-bridge decide"),
            .text(" を使い、"),
            .link(label: "設定画面（platform.claude.com）", url: url),
            .text(" を開く"),
        ])
        XCTAssertFalse(segments.contains { segment in
            if case .code(let value) = segment { return value.contains("`") }
            return false
        })
    }

    func testMarkdownLinkLabelsCannotHideTheirTarget() {
        let url = URL(string: "https://evil.example/login")!
        for label in ["apple.com", "https://apple.com", "www.apple.com", "Apple ID (appleid.apple.com)", "apple．com",
                      "ａｐｐｌｅ.ｃｏｍ", "apple。com", "apple｡com", "apple\u{200B}com", "設定\u{202E}moc.elppa", "Apple\u{2066}ID",
                      "アップル.コム"] {
            XCTAssertEqual(LAADecisionTextFormatter.inlineSegments(in: "[\(label)](https://evil.example/login)"),
                           [.link(label: "evil.example/login", url: url)], label)
        }
        XCTAssertEqual(LAADecisionTextFormatter.inlineSegments(in: "[Apple ID設定](https://www.evil.example/login)"),
                       [.link(label: "Apple ID設定（evil.example）", url: URL(string: "https://www.evil.example/login")!)])
        XCTAssertFalse(LAADecisionTextFormatter.looksLikeAddress("設定画面"))
        XCTAssertFalse(LAADecisionTextFormatter.looksLikeAddress("v2.0 の手順"))
        XCTAssertFalse(LAADecisionTextFormatter.looksLikeAddress("手順を見る。"))
        let reversed = URL(string: "https://evil.example/%E2%80%AEmoc.elppa")!
        XCTAssertFalse(LAADecisionTextFormatter.compactLinkLabel(for: reversed).unicodeScalars.contains("\u{202E}"))
        let encodedHost = URL(string: "https://evil%E2%80%AE.example/x")!
        XCTAssertEqual(LAADecisionTextFormatter.markdownLinkLabel("設定", for: encodedHost), "設定（evil%E2%80%AE.example）")
    }

    func testCompactLabelsNeverShortenTheHost() {
        let host = "appleid.apple.com.secure-account-verification-center-login-now.evil.example"
        let long = URL(string: "https://\(host)/very/long/path/that/keeps/going/and/going/past/the/limit?x=1")!
        XCTAssertEqual(LAADecisionTextFormatter.compactLinkLabel(for: long), host + "/…")
        let path = URL(string: "https://example.com/" + String(repeating: "abcdefghij/", count: 10) + "final.pdf")!
        let label = LAADecisionTextFormatter.compactLinkLabel(for: path)
        XCTAssertTrue(label.hasPrefix("example.com/abcdefghij/"), label)
        XCTAssertTrue(label.hasSuffix("final.pdf"), label)
        XCTAssertEqual(label.count, 72)
    }

    func testBareURLsUseCompactLabelsAndKeepTheFullURL() {
        let url = URL(string: "https://platform.claude.com/settings/billing")!
        let segments = LAADecisionTextFormatter.inlineSegments(in: "支払いは https://platform.claude.com/settings/billing です")
        XCTAssertEqual(segments, [
            .text("支払いは "),
            .link(label: "platform.claude.com/settings/billing", url: url),
            .text(" です"),
        ])
    }

    func testBareURLQueryIsKeptWhenCompactAndTrailingPunctuationStaysText() {
        let url = URL(string: "https://example.com/a?b=1")!
        let segments = LAADecisionTextFormatter.inlineSegments(in: "表は https://example.com/a?b=1。")
        XCTAssertEqual(segments, [
            .text("表は "),
            .link(label: "example.com/a?b=1", url: url),
            .text("。"),
        ])
    }

    func testParentheticalReferencesAndStandaloneLocalPathsMoveToTechnicalDetails() {
        let formatted = LAADecisionTextFormatter.format(
            "実装済みです。(詳細: /Users/laa/work/result.md) 次の確認です。（詳細: OWNER-OAUTH-STEPS.md）\nログは /Volumes/Data/verify.log にあります。")
        XCTAssertEqual(formatted.technicalDetails, [
            "/Users/laa/work/result.md",
            "OWNER-OAUTH-STEPS.md",
            "/Volumes/Data/verify.log",
        ])
        let visible = formatted.blocks.map(\.text).joined(separator: "\n")
        XCTAssertFalse(visible.contains("/Users/laa"))
        XCTAssertFalse(visible.contains("/Volumes/Data"))
        XCTAssertFalse(visible.contains("OWNER-OAUTH-STEPS.md"))
        XCTAssertTrue(visible.contains("実装済みです。"))
        XCTAssertTrue(visible.contains("次の確認です。"))
    }

    func testBareURLPathsAreNotTreatedAsLocalPaths() {
        let formatted = LAADecisionTextFormatter.format("例は https://example.com/Users/laa/file.md です。")
        XCTAssertTrue(formatted.technicalDetails.isEmpty)
        XCTAssertEqual(formatted.blocks, [.paragraph("例は https://example.com/Users/laa/file.md です。")])
    }

    func testEmptyTextHasNoBlocksDetailsOrSegmentsAndTheViewStillBuilds() {
        let formatted = LAADecisionTextFormatter.format("")
        XCTAssertTrue(formatted.blocks.isEmpty)
        XCTAssertTrue(formatted.technicalDetails.isEmpty)
        XCTAssertTrue(LAADecisionTextFormatter.inlineSegments(in: "").isEmpty)
        _ = LAADecisionFormattedBody(text: "")
    }

    func testDecisionBoardHortensiaDriveLinksAreParsedAndOpenedInApp() throws {
        let rawDrive = "hortensia://drive?account=workspace&id=1AbCdefGhIjKlMnOpQrStUvWxYz&kind=file"
        let driveURL = try XCTUnwrap(URL(string: rawDrive))

        // Bare, backtick-wrapped, and Markdown Drive links all become tappable .link segments (fup_3189b3346eb2).
        let bareSegments = LAADecisionTextFormatter.inlineSegments(in: "資料は \(rawDrive)。")
        XCTAssertEqual(bareSegments, [
            .text("資料は "),
            .link(label: "Drive（workspace）を開く ↗", url: driveURL),
            .text("。"),
        ])

        let backtickSegments = LAADecisionTextFormatter.inlineSegments(in: "確認先: `\(rawDrive)`")
        XCTAssertEqual(backtickSegments, [
            .text("確認先: "),
            .link(label: "Drive（workspace）を開く ↗", url: driveURL),
        ])

        let mdSegments = LAADecisionTextFormatter.inlineSegments(in: "[確認ファイル](\(rawDrive))")
        XCTAssertEqual(mdSegments, [
            .link(label: "確認ファイル（drive）", url: driveURL),
        ])

        // LAADecisionLinks detects both hortensia://drive and https:// URLs and attaches `.link` attributes.
        let mixed = "Drive: \(rawDrive) / Web: https://example.com/spec。"
        let detected = LAADecisionLinks.urls(in: mixed)
        XCTAssertEqual(detected, [driveURL, URL(string: "https://example.com/spec")!])
        let attributed = LAADecisionLinks.attributed(mixed)
        let linkedURLs = attributed.runs.compactMap(\.link)
        XCTAssertEqual(linkedURLs, [driveURL, URL(string: "https://example.com/spec")!])

        // Opening a hortensia://drive URL routes via LAAWorkLinkRequest and invokes onAppLink to dismiss modal sheets.
        var page: LAADecisionBrowserPage? = nil
        var dismissed = false
        let binding = Binding(get: { page }, set: { page = $0 })
        _ = LAADecisionLinkOpener.open(driveURL, page: binding, onAppLink: { dismissed = true })
        XCTAssertTrue(dismissed)
        XCTAssertEqual(LAAWorkLinkRequest.shared.driveLink?.itemID, "1AbCdefGhIjKlMnOpQrStUvWxYz")
        XCTAssertEqual(LAAWorkLinkRequest.shared.driveLink?.account?.rawValue, "workspace")
        XCTAssertNil(page)
    }
}
#endif
