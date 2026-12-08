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

    func testDecisionBoardHortensiaDriveLinksAreParsedAndOpenedInApp() async throws {
        let rawDrive = "hortensia://drive?account=workspace&id=1AbCdefGhIjKlMnOpQrStUvWxYz&kind=file"
        let folderRaw = "hortensia://drive?account=workspace&id=1FoLdErIdAbCdEfGhIjKlMnOpQr&kind=folder"
        let missingAccountRaw = "hortensia://drive?id=1AbCdefGhIjKlMnOpQrStUvWxYz&kind=file"
        let externalDriveRaw = "https://drive.google.com/file/d/1AbCdefGhIjKlMnOpQrStUvWxYz/view"
        let driveURL = try XCTUnwrap(URL(string: rawDrive))
        let folderURL = try XCTUnwrap(URL(string: folderRaw))
        let missingAccountURL = try XCTUnwrap(URL(string: missingAccountRaw))
        let externalDriveURL = try XCTUnwrap(URL(string: externalDriveRaw))

        // Bare, backtick-wrapped, and Markdown Drive file links distinguish direct files from folders.
        let bareSegments = LAADecisionTextFormatter.inlineSegments(in: "資料は \(rawDrive)。")
        XCTAssertEqual(bareSegments, [
            .text("資料は "),
            .link(label: "アプリ内で直接開く（workspace） ↗", url: driveURL),
            .text("。"),
        ])

        let backtickSegments = LAADecisionTextFormatter.inlineSegments(in: "確認先: `\(rawDrive)`")
        XCTAssertEqual(backtickSegments, [
            .text("確認先: "),
            .link(label: "アプリ内で直接開く（workspace） ↗", url: driveURL),
        ])

        let mdSegments = LAADecisionTextFormatter.inlineSegments(in: "[確認ファイル](\(rawDrive))")
        XCTAssertEqual(mdSegments, [
            .link(label: "確認ファイル ↗", url: driveURL),
        ])

        XCTAssertEqual(LAADecisionTextFormatter.compactLinkLabel(for: folderURL), "フォルダを開く（workspace） ↗")
        XCTAssertEqual(LAADecisionTextFormatter.markdownLinkLabel("フォルダ", for: folderURL), "フォルダ（drive）")
        // External Google Drive HTTPS links must never masquerade as in-app direct links.
        XCTAssertFalse(LAADecisionTextFormatter.compactLinkLabel(for: externalDriveURL).contains("アプリ内で直接開く"))
        XCTAssertTrue(LAADecisionTextFormatter.compactLinkLabel(for: externalDriveURL).hasPrefix("drive.google.com/"))
        XCTAssertEqual(LAADecisionTextFormatter.markdownLinkLabel("動画を見る", for: externalDriveURL), "動画を見る（drive.google.com）")

        // LAADecisionLinks detects both hortensia://drive and https:// URLs and attaches `.link` attributes.
        let mixed = "Drive: \(rawDrive) / Web: https://example.com/spec。"
        let detected = LAADecisionLinks.urls(in: mixed)
        XCTAssertEqual(detected, [driveURL, URL(string: "https://example.com/spec")!])
        let attributed = LAADecisionLinks.attributed(mixed)
        let linkedURLs = attributed.runs.compactMap(\.link)
        XCTAssertEqual(linkedURLs, [driveURL, URL(string: "https://example.com/spec")!])

        // Scheme-locked direct routing: validated hortensia://drive file invokes onDriveFile ONLY,
        // without dismissing the decision sheet or touching LAAWorkLinkRequest.
        var page: LAADecisionBrowserPage? = nil
        let binding = Binding(get: { page }, set: { page = $0 })
        let generationBeforeDirect = LAAWorkLinkRequest.shared.generation
        var directLink: LAADriveDeepLink? = nil
        var directURL: URL? = nil
        var dismissed = false
        _ = LAADecisionLinkOpener.open(
            driveURL,
            page: binding,
            onDriveFile: { link, url in directLink = link; directURL = url },
            onAppLink: { dismissed = true }
        )
        XCTAssertEqual(directLink?.itemID, "1AbCdefGhIjKlMnOpQrStUvWxYz")
        XCTAssertEqual(directLink?.account, .workspace)
        XCTAssertEqual(directURL, driveURL)
        XCTAssertFalse(dismissed, "Direct in-place Drive file preview must not dismiss the decision sheet")
        XCTAssertEqual(LAAWorkLinkRequest.shared.generation, generationBeforeDirect)
        XCTAssertNil(page)

        // Scheme-locked anti-spoofing: https://drive.google.com, missing account, and kind=folder
        // MUST NEVER invoke onDriveFile; kind=folder invokes onAppLink first, then schedules LAAWorkLinkRequest.
        for nonDirectURL in [externalDriveURL, missingAccountURL, folderURL] {
            var directCalled = false
            var appLinkCalled = false
            let genBefore = LAAWorkLinkRequest.shared.generation
            _ = LAADecisionLinkOpener.open(
                nonDirectURL,
                page: binding,
                onDriveFile: { _, _ in directCalled = true },
                onAppLink: { appLinkCalled = true }
            )
            XCTAssertFalse(directCalled, "onDriveFile must not fire for \(nonDirectURL.absoluteString)")
            XCTAssertTrue(appLinkCalled, "onAppLink must fire synchronously before deferred routing")
            XCTAssertEqual(LAAWorkLinkRequest.shared.generation, genBefore, "Work link open must defer to next main-actor tick")
            await Task.yield()
            XCTAssertEqual(LAAWorkLinkRequest.shared.generation, genBefore &+ 1)
        }
        XCTAssertEqual(LAAWorkLinkRequest.shared.driveLink?.itemID, "1FoLdErIdAbCdEfGhIjKlMnOpQr")
        XCTAssertEqual(LAAWorkLinkRequest.shared.driveLink?.kind, .folder)
        XCTAssertNil(page)
    }

    func testJ4BulletedSummaryHyphenAndUnderscoreDriveIDsAndMarkdownInOptionsAreClickable() throws {
        let videoRaw = "hortensia://drive?account=workspace&id=1kdPkFDutyfCWITBZMvU3ekZ2WomFbi-q&kind=file"
        let cutsPromptRaw = "hortensia://drive?account=workspace&id=1p_-PPI2JDSrdNzli7mgDOj5t1zITKuhC&kind=file"
        let cutsActualRaw = "hortensia://drive?account=workspace&id=1p_-PPI2JDSrdNzIi7mgDOj5t1zlTKuhC&kind=file"
        let videoURL = try XCTUnwrap(URL(string: videoRaw))
        let cutsPromptURL = try XCTUnwrap(URL(string: cutsPromptRaw))
        let cutsActualURL = try XCTUnwrap(URL(string: cutsActualRaw))

        // Exact bulleted Japanese summary shape from J4 (dec_5332e6eb429563ad), including trailing CJK prose immediately after URL.
        let summary = """
        HP PR動画v2の確認をお願いします。
        ・動画（最新版）：\(videoRaw)
        ・全34カット一覧：\(cutsPromptRaw)を確認してください
        ・実ID確認：\(cutsActualRaw)。
        """
        let formatted = LAADecisionTextFormatter.format(summary)
        let summaryLinks = formatted.blocks.flatMap { block in
            LAADecisionTextFormatter.inlineSegments(in: block.text).compactMap { segment -> URL? in
                if case .link(_, let url) = segment { return url }
                return nil
            }
        }
        XCTAssertEqual(summaryLinks, [videoURL, cutsPromptURL, cutsActualURL])

        // Trailing Japanese prose immediately after bare URL stays plain text (never swallowed into URL).
        let adjacentSegments = LAADecisionTextFormatter.inlineSegments(in: "一覧：\(cutsPromptRaw)を確認")
        XCTAssertEqual(adjacentSegments, [
            .text("一覧："),
            .link(label: "アプリ内で直接開く（workspace） ↗", url: cutsPromptURL),
            .text("を確認"),
        ])

        // LAADecisionLinks (options/impact/answerBlock) handles BOTH bare & Markdown hortensia:// and https:// URLs,
        // neutralizes spoofed labels, and plainDisplayText matches attributed visible string 1:1.
        let optionDetail = "動画: \(videoRaw) / [カット一覧](\(cutsPromptRaw)) / [仕様](https://example.com/spec)"
        let urls = LAADecisionLinks.urls(in: optionDetail)
        XCTAssertEqual(urls, [videoURL, cutsPromptURL, URL(string: "https://example.com/spec")!])
        let attributed = LAADecisionLinks.attributed(optionDetail)
        XCTAssertEqual(attributed.runs.compactMap(\.link), [videoURL, cutsPromptURL, URL(string: "https://example.com/spec")!])
        XCTAssertEqual(String(attributed.characters), LAADecisionLinks.plainDisplayText(optionDetail))
        XCTAssertTrue(LAADecisionLinks.plainDisplayText(optionDetail).contains("カット一覧 ↗"))
        XCTAssertFalse(LAADecisionLinks.plainDisplayText(optionDetail).contains("[カット一覧]"))

        // Spoofed Markdown label in LAADecisionLinks is neutralized.
        let spoofed = LAADecisionLinks.plainDisplayText("[apple.com](https://evil.example/phish)")
        XCTAssertEqual(spoofed, "evil.example/phish")
        let bidiSpoof = LAADecisionLinks.plainDisplayText("[動画\u{202E}確認](\(videoRaw))")
        XCTAssertEqual(bidiSpoof, "アプリ内で直接開く（workspace） ↗")
    }

    func testDriveFileLinksExtractionDeduplicatesAndEnforcesSchemeLock() {
        let valid1 = "hortensia://drive?account=workspace&id=1kdPkFDutyfCWITBZMvU3ekZ2WomFbi-q&kind=file"
        let valid1Dup = "laa://drive?account=workspace&id=1kdPkFDutyfCWITBZMvU3ekZ2WomFbi-q&kind=file"
        let valid2 = "laa://drive?account=ultra&id=1p_-PPI2JDSrdNzli7mgDOj5t1zITKuhC&kind=file"
        let valid3Spoof = "hortensia://drive?account=workspace&id=1SpoofLabelItemId12345&kind=file"
        let folder = "hortensia://drive?account=workspace&id=1FoLdEr1234567890&kind=folder"
        let missingAccount = "hortensia://drive?id=1NoAccount1234567890&kind=file"
        let external = "https://drive.google.com/file/d/1ExternalDrive12345/view"

        let text = """
        [PR動画v2](\(valid1))
        重複: \(valid1Dup)
        [Ultra動画](\(valid2))
        [drive.google.com](\(valid3Spoof))
        フォルダ: \(folder)
        欠落: \(missingAccount)
        外部: [外部動画](\(external))
        """

        let extracted = LAADecisionLinks.driveFileLinks(in: text)
        XCTAssertEqual(extracted.map(\.link.itemID), [
            "1kdPkFDutyfCWITBZMvU3ekZ2WomFbi-q",
            "1p_-PPI2JDSrdNzli7mgDOj5t1zITKuhC",
            "1SpoofLabelItemId12345",
        ])
        XCTAssertEqual(extracted.map(\.link.account), [.workspace, .ultra, .workspace])
        XCTAssertEqual(extracted[0].label, "PR動画v2")
        XCTAssertEqual(extracted[1].label, "Ultra動画")
        XCTAssertNil(extracted[2].label, "Address-like Markdown label must be neutralized")
    }

    func testDecisionCardCompactPreviewStripsRawDriveURIsAndKeepsCleanMarkdownLabels() {
        let bare = "PR動画v2を確認してください。\n動画：hortensia://drive?account=workspace&id=1kdPkFDutyfCWITBZMvU3ekZ2WomFbi-q&kind=file\nカット一覧：`laa://drive?account=ultra&id=1p_-PPI2JDSrdNzli7mgDOj5t1zITKuhC&kind=file`"
        let barePreview = LAADecisionCardMetrics.compactPreview(bare)
        XCTAssertNotNil(barePreview)
        XCTAssertFalse(barePreview?.contains("hortensia://") == true)
        XCTAssertFalse(barePreview?.contains("laa://") == true)
        XCTAssertTrue(barePreview?.contains("PR動画v2を確認してください。") == true)

        let markdown = "確認対象：[PR動画v2](hortensia://drive?account=workspace&id=1kdPkFDutyfCWITBZMvU3ekZ2WomFbi-q&kind=file) の最終チェック"
        XCTAssertEqual(LAADecisionCardMetrics.compactPreview(markdown), "確認対象：PR動画v2 の最終チェック")

        let spoofMarkdown = "確認：[apple.com](hortensia://drive?account=workspace&id=1kdPkFDutyfCWITBZMvU3ekZ2WomFbi-q&kind=file) の内容"
        XCTAssertEqual(LAADecisionCardMetrics.compactPreview(spoofMarkdown), "確認： の内容".replacingOccurrences(of: "  ", with: " "))
        XCTAssertFalse(LAADecisionCardMetrics.compactPreview(spoofMarkdown)?.contains("apple.com") == true)

        let onlyURI = "hortensia://drive?account=workspace&id=1kdPkFDutyfCWITBZMvU3ekZ2WomFbi-q&kind=file"
        XCTAssertNil(LAADecisionCardMetrics.compactPreview(onlyURI))
    }
}
#endif
