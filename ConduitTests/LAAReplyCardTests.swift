#if LAA_BUILD
import LAAKit
import SwiftUI
import UIKit
import XCTest
@testable import Conduit

/// Acceptance coverage for expandable reply cards:
/// consistent expandable reply cards across All Staff, Routines, and direct Chat,
/// lossless raw Markdown preservation across model styles, plain-text/attachment/link
/// retention, disclosure state persistence, offline restoration parity, and Routines naming.
final class LAAReplyCardTests: XCTestCase {

    // MARK: - Routines display name & legacy matching

    func testRoutinesDisplayNameAndLegacyTitleMatching() {
        XCTAssertEqual(LAACopy.Groups.routines, "Routines")
        XCTAssertEqual(LAACopy.Groups.legacyRoutinesTitle, "定期実行")
        XCTAssertTrue(LAACopy.Groups.fixed.contains("Routines"))
        XCTAssertTrue(LAACopy.Groups.isRoutinesTitle("Routines"))
        XCTAssertTrue(LAACopy.Groups.isRoutinesTitle("  routines  "))
        XCTAssertTrue(LAACopy.Groups.isRoutinesTitle("定期実行"))
        XCTAssertTrue(LAACopy.Groups.isRoutinesTitle(" 定期実行 "))
        XCTAssertFalse(LAACopy.Groups.isRoutinesTitle("All Staff"))
        XCTAssertFalse(LAACopy.Groups.isRoutinesTitle("定期実行メモ"))

        // Protocol ID and raw server name stay intact while displayName normalizes fixed groups.
        let legacyRoutines = LAAGroup(
            id: LAAGroup.routinesID,
            kind: .routines,
            name: "定期実行",
            members: [LAAGroup.monet],
            main: LAAGroup.monet,
            context: "",
            sessionID: "s-routines"
        )
        XCTAssertEqual(legacyRoutines.id, "routines")
        XCTAssertEqual(legacyRoutines.name, "定期実行")
        XCTAssertTrue(legacyRoutines.isRoutines)
        XCTAssertFalse(legacyRoutines.deletable)
        XCTAssertEqual(legacyRoutines.displayName, "Routines")
        XCTAssertEqual(
            LAAChatsGroupRow(group: legacyRoutines).name,
            "Routines"
        )

        let custom = LAAGroup(
            id: "custom-1",
            kind: .custom,
            name: "財務",
            members: [LAAGroup.monet, "laa-cfo"],
            main: "laa-cfo",
            context: "",
            sessionID: "s-custom"
        )
        XCTAssertEqual(custom.displayName, "財務")
        XCTAssertFalse(custom.isRoutines)

        // ChatResumeSessionResolver excludes both legacy and new Routines titles.
        let legacyRow = SessionSummary(
            id: "s-r1", alternateIds: [], title: "定期実行", model: "m", updatedLabel: "now",
            profile: LAAGroup.monet, source: .chat, isActive: false, isArchived: false, lineageRootId: nil
        )
        let newRow = SessionSummary(
            id: "s-r2", alternateIds: [], title: "Routines", model: "m", updatedLabel: "now",
            profile: LAAGroup.monet, source: .chat, isActive: false, isArchived: false, lineageRootId: nil
        )
        let normalRow = SessionSummary(
            id: "s-n1", alternateIds: [], title: "Monet｜個別", model: "m", updatedLabel: "now",
            profile: LAAGroup.monet, source: .chat, isActive: false, isArchived: false, lineageRootId: nil
        )
        XCTAssertTrue(ChatResumeSessionResolver.isRoutineContainer(legacyRow))
        XCTAssertTrue(ChatResumeSessionResolver.isRoutineContainer(newRow))
        XCTAssertFalse(ChatResumeSessionResolver.isRoutineContainer(normalRow))
        XCTAssertEqual(ChatResumeSessionResolver.latestChat(in: [legacyRow, newRow, normalRow])?.id, "s-n1")
    }

    // MARK: - Multi-model reply shapes & lossless raw preservation

    func testShortFlatPureCodeAndPureMediaStayPlain() {
        let samples = [
            "了解しました。",
            "置けます。空きは11.4 GiBで、書き出しは約0.9 GiBです。",
            "承知しました。\n\n明日確認します。",
            "```swift\nprint(\"hello\")\n```",
            "@image:/tmp/example.png",
            "MEDIA:/tmp/report.pdf",
            "[SILENT]",
            "   \n  ",
        ]
        for (idx, raw) in samples.enumerated() {
            let msg = ChatMessage(id: "plain-\(idx)", role: .assistant, content: raw, timestamp: "")
            XCTAssertEqual(LAAChatDigest.presentation(for: msg), .plain, "Expected plain for sample \(idx): \(raw)")
        }
    }

    func testSingleLongSentenceWithoutExtraDetailStaysPlain() {
        // 150-char single sentence fits under the 180-char headline limit with no trailing detail.
        let raw = "これは1文だけで完結する説明文であり、" + String(repeating: "確認済みの項目と", count: 15) + "問題ありません。"
        let msg = ChatMessage(id: "single-long", role: .assistant, content: raw, timestamp: "")
        XCTAssertGreaterThan(raw.count, 140)
        XCTAssertLessThan(raw.count, 180)
        XCTAssertEqual(LAAChatDigest.presentation(for: msg), .plain)
    }

    func testFailedTurnAndSystemNoticeNeverBecomeSummaryCard() {
        let longFailure = """
        安全確認のため、応答の表示を控えました。

        理由：モデル laa-agy/gpt-6.3-astra は利用できません。
        - 設定を確認してください
        - 別のモデルを選んで再送してください
        """
        let failed = ChatMessage(
            id: "failed-1",
            role: .assistant,
            content: longFailure,
            timestamp: "",
            displayKind: "failed_turn"
        )
        XCTAssertEqual(LAAChatDigest.presentation(for: failed), .plain)

        // Cache key must distinguish displayKind for the same message ID and content.
        let normalSameID = ChatMessage(
            id: "failed-1",
            role: .assistant,
            content: longFailure,
            timestamp: "",
            displayKind: nil
        )
        if case .card(let card) = LAAChatDigest.presentation(for: normalSameID) {
            XCTAssertEqual(card.kind, .reply)
        } else {
            XCTFail("Expected normal reply with same id/content to classify independently of failed_turn")
        }

        var notice = ChatMessage(id: "notice-1", role: .assistant, content: longFailure, timestamp: "")
        notice.laaSourceKind = .systemNotice
        XCTAssertEqual(LAAChatDigest.presentation(for: notice), .plain)
    }

    func testAstraNumberedStyleWithLinksAndOverflowItems() {
        let raw = """
        結論として、旧ルートの保存値を再開時に自動解除する修正が最小で安全です。

        1. **原因の切り分け**：再開時に保存済みのモデルと提供元の組み合わせを検証していませんでした。
        2. **修正範囲**：不整合時のみプロファイル既定へ戻し、保存済みメッセージは変更しません。
        3. **失敗表示**：接続中でも送信失敗バナーを会話単位で表示します。
        4. **検証**：隔離フィクスチャで再発防止を確認します（[設計メモ](https://example.com/design)）。

        資料は [成果物フォルダ](hortensia://drive?account=workspace&id=folder123&kind=folder) にあります。
        """
        let msg = ChatMessage(id: "astra-1", role: .assistant, content: raw, timestamp: "")
        guard case .card(let model) = LAAChatDigest.presentation(for: msg) else {
            return XCTFail("Expected reply card")
        }
        XCTAssertEqual(model.kind, .reply)
        XCTAssertEqual(model.headline, "結論として、旧ルートの保存値を再開時に自動解除する修正が最小で安全です。")
        XCTAssertEqual(model.items.count, 4)
        XCTAssertEqual(model.initialVisibleItemCount, 3)
        XCTAssertEqual(model.items[0].title, "1. 原因の切り分け")
        XCTAssertNil(model.trailMeta)
        // Both the prose Drive link and the 4th (initially hidden) item's link are lifted for reachability.
        let linkURLs = Set(model.links.map(\.url.absoluteString))
        XCTAssertTrue(linkURLs.contains("https://example.com/design"))
        XCTAssertTrue(linkURLs.contains("hortensia://drive?account=workspace&id=folder123&kind=folder"))
        XCTAssertEqual(model.rawMarkdown, raw)
    }

    func testDenseMultiSentenceProseDoesNotRewriteWordsOrDropNumbers() {
        let raw = "  確認しました。対象が に残っている訳ではなく、3件すべて0.4秒で失敗していました。数値は12.5%から4.0%へ低下しており、条件として再起動後の再検証が必要です。残りの詳細については会話の文脈と設定を保持したまま確認を進め、各モデルの出力形式が異なっても詳細やリンク https://example.com/report を失わずそのまま残します。  \n"
        let msg = ChatMessage(id: "neon-dense", role: .assistant, content: raw, timestamp: "")
        guard case .card(let model) = LAAChatDigest.presentation(for: msg) else {
            return XCTFail("Expected reply card for dense prose")
        }
        XCTAssertEqual(model.kind, .reply)
        // Must NOT apply report-only "が に" -> "が台帳に" rewrite.
        XCTAssertFalse(model.headline?.contains("台帳") == true)
        XCTAssertTrue(model.headline?.contains("0.4秒") == true)
        XCTAssertEqual(model.links.map(\.url.absoluteString), ["https://example.com/report"])
        // Exact sourceRaw (including leading/trailing whitespace) stays lossless.
        XCTAssertEqual(model.rawMarkdown, raw)
    }

    func testInlineMediaAttachmentsAndCodeRemainAccessibleAndLossless() {
        let raw = """
        スクリーンショットと再現コマンドを添付しました。

        - ライト・ダークの440×956で描画済み
        - 下部バナーのコントラストを確認済み

        ```bash
        pytest -q tests/tui_gateway/test_laa_monet_model_sync.py
        ```

        @image:/tmp/card-light.png
        @file:/tmp/report.md
        """
        let msg = ChatMessage(id: "media-code", role: .assistant, content: raw, timestamp: "")
        guard case .card(let model) = LAAChatDigest.presentation(for: msg) else {
            return XCTFail("Expected reply card")
        }
        XCTAssertEqual(model.kind, .reply)
        XCTAssertEqual(model.headline, "スクリーンショットと再現コマンドを添付しました。")
        XCTAssertNil(model.trailMeta)
        XCTAssertEqual(model.inlineMediaMarkdown, "@image:/tmp/card-light.png\n@file:/tmp/report.md")
        XCTAssertEqual(model.rawMarkdown, raw)
    }

    func testHeadingSectionsWithoutBulletsPreserveStructure() {
        let raw = """
        ### 1. 方針
        既存の開閉カードを拡張します。新しい報告系統は増やしません。

        ### 2. 影響範囲
        Chatの表示層と再開時のルート検証のみに限定します。
        """
        let msg = ChatMessage(id: "headings-1", role: .assistant, content: raw, timestamp: "")
        guard case .card(let model) = LAAChatDigest.presentation(for: msg) else {
            return XCTFail("Expected reply card")
        }
        XCTAssertEqual(model.kind, .reply)
        XCTAssertEqual(model.headline, "既存の開閉カードを拡張します。")
        XCTAssertEqual(model.items.count, 2)
        XCTAssertEqual(model.rawMarkdown, raw)
    }

    func testOfflineCacheRoundTripProducesIdenticalPresentation() throws {
        let raw = """
        再起動後も同じ開閉カードで復元できます。

        - 概要は先頭の結論
        - 詳細は元のMarkdown全文
        """
        var original = ChatMessage(id: "off-1", role: .assistant, content: raw, timestamp: "2026-12-18T00:00:00Z")
        original.laaSpeaker = "laa-cto"
        let cached = try XCTUnwrap(OfflineCachedMessage(original))
        let restored = cached.chatMessage
        XCTAssertEqual(LAAChatDigest.presentation(for: restored), LAAChatDigest.presentation(for: original))
        if case .card(let model) = LAAChatDigest.presentation(for: restored) {
            XCTAssertEqual(model.rawMarkdown, raw)
        } else {
            XCTFail("Expected reply card after offline round-trip")
        }
    }

    func testReplyCardsDefaultToFullTextWithHeaderToggleAndNoFooter() {
        let raw = """
        結論として、返信は最初から全文を表示します。

        - 既定は全文表示で、ヘッダーから要約へ折りたためる
        - 社長の依頼文カードは従来どおり
        """
        guard case .card(let reply) = LAAChatDigest.presentation(
            for: ChatMessage(id: "reply-open", role: .assistant, content: raw, timestamp: "")
        ) else {
            return XCTFail("Expected reply card")
        }
        XCTAssertEqual(reply.kind, .reply)
        XCTAssertNil(reply.trailMeta)
        XCTAssertTrue(LAAChatDigestCard.defaultDetailsExpanded(reply))
        XCTAssertTrue(LAAChatDigestCard.canToggleDetailsInHeader(reply))
        XCTAssertFalse(LAAChatDigestCard.showsFooter(reply))

        // Header state/action/accessibility copy for both disclosure states.
        XCTAssertEqual(LAAChatDigestCard.replyHeaderStateLabel(isExpanded: true), "FULL TEXT")
        XCTAssertEqual(LAAChatDigestCard.replyHeaderStateLabel(isExpanded: false), "SUMMARY")
        XCTAssertEqual(LAAChatDigestCard.replyHeaderActionLabel(isExpanded: true), "Collapse")
        XCTAssertEqual(LAAChatDigestCard.replyHeaderActionLabel(isExpanded: false), "Expand")
        XCTAssertEqual(LAAChatDigestCard.replyHeaderAccessibilityLabel(isExpanded: true), "Full reply")
        XCTAssertEqual(LAAChatDigestCard.replyHeaderAccessibilityLabel(isExpanded: false), "Reply summary")
        XCTAssertEqual(LAAChatDigestCard.replyHeaderAccessibilityHint(isExpanded: true), "Shows the summary.")
        XCTAssertEqual(LAAChatDigestCard.replyHeaderAccessibilityHint(isExpanded: false), "Shows the full reply.")

        let owner = ChatMessage(id: "owner-card", role: .user, content: "依頼文", timestamp: "")
        XCTAssertEqual(LAAChatDigest.presentation(for: owner), .plain,
                       "Owner request stays in the existing user message card, not the reply digest card")

        var report = ChatMessage(id: "report-card", role: .assistant, content: "検証済みの完了報告をお届けします：\n- 完了", timestamp: "")
        report.laaSourceKind = .workReport
        report.laaOwnerNote = true
        if case .card(let reportCard) = LAAChatDigest.presentation(for: report) {
            XCTAssertFalse(LAAChatDigestCard.defaultDetailsExpanded(reportCard))
            XCTAssertFalse(LAAChatDigestCard.canToggleDetailsInHeader(reportCard))
            XCTAssertTrue(LAAChatDigestCard.showsFooter(reportCard))
        } else {
            XCTFail("Expected completion report card")
        }
    }

    // MARK: - Disclosure persistence & conversation reset

    @MainActor
    func testChatRowDisclosurePersistsWithinConversationAndResetsOnSwitch() {
        var current = ChatScrollSessionIdentity(
            profile: "laa-cto",
            canonicalSessionID: "ada-1",
            equivalentSessionIDs: ["ada-1"],
            isReconciling: false,
            settledRevision: 1
        )
        let disclosure = ChatRowDisclosure()
        disclosure.currentConversation = { current }

        XCTAssertFalse(disclosure.isExpanded("digest-details:m1", default: false))
        disclosure.willToggle("digest-details:m1", to: true)
        disclosure.willToggle("cron-report:c1", to: true)
        XCTAssertTrue(disclosure.isExpanded("digest-details:m1", default: false))
        XCTAssertTrue(disclosure.isExpanded("cron-report:c1", default: false))

        // Equivalent session alias (e.g. runtime ID added alongside durable ID) retains state.
        current = ChatScrollSessionIdentity(
            profile: "laa-cto",
            canonicalSessionID: "ada-1",
            equivalentSessionIDs: ["ada-1", "rt-ada-1"],
            isReconciling: false,
            settledRevision: 2
        )
        XCTAssertTrue(disclosure.isExpanded("digest-details:m1", default: false))

        // Switching to another employee resets disclosure state.
        current = ChatScrollSessionIdentity(
            profile: "laa-design",
            canonicalSessionID: "iris-1",
            equivalentSessionIDs: ["iris-1"],
            isReconciling: false,
            settledRevision: 3
        )
        XCTAssertFalse(disclosure.isExpanded("digest-details:m1", default: false))
        XCTAssertFalse(disclosure.isExpanded("cron-report:c1", default: false))
    }

    @MainActor
    func testReplyDisclosureDefaultsExpandedAndExplicitSummaryWinsAcrossAliases() {
        var current = ChatScrollSessionIdentity(
            profile: "laa-cto",
            canonicalSessionID: "ada-1",
            equivalentSessionIDs: ["ada-1"],
            isReconciling: false,
            settledRevision: 1
        )
        let disclosure = ChatRowDisclosure()
        disclosure.currentConversation = { current }

        // Reply cards default to the full reply.
        XCTAssertTrue(disclosure.isExpanded("digest-details:m-reply", default: true))

        // An explicit collapse to summary wins over the default `true`.
        disclosure.willToggle("digest-details:m-reply", to: false)
        XCTAssertFalse(disclosure.isExpanded("digest-details:m-reply", default: true))

        // Equivalent session alias (runtime ID added alongside durable ID) retains the choice.
        current = ChatScrollSessionIdentity(
            profile: "laa-cto",
            canonicalSessionID: "ada-1",
            equivalentSessionIDs: ["ada-1", "rt-ada-1"],
            isReconciling: false,
            settledRevision: 2
        )
        XCTAssertFalse(disclosure.isExpanded("digest-details:m-reply", default: true))

        // Switching to another conversation resets back to the default `true`,
        // even when the message ID is reused.
        current = ChatScrollSessionIdentity(
            profile: "laa-design",
            canonicalSessionID: "iris-1",
            equivalentSessionIDs: ["iris-1"],
            isReconciling: false,
            settledRevision: 3
        )
        XCTAssertTrue(disclosure.isExpanded("digest-details:m-reply", default: true))
    }

    // MARK: - Rendered 440x956 light & dark snapshots (collapsed, expanded, failure banner)

    @MainActor
    func testReplyCardAndFailureBannerLightAndDarkSnapshots() throws {
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
            "No UIWindowScene available for snapshot rendering"
        )
        let shotsDir = ProcessInfo.processInfo.environment["LAA_WRITE_SHOTS_DIR"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let shotsDir {
            try? FileManager.default.createDirectory(at: shotsDir, withIntermediateDirectories: true)
        }

        let collapsedRaw = """
        結論として、旧ルートの保存値を再開時に自動解除する修正が最小で安全です。

        1. **原因の切り分け**：再開時に保存済みのモデルと提供元の組み合わせを検証していませんでした。
        2. **修正範囲**：不整合時のみプロファイル既定へ戻し、保存済みメッセージは変更しません。
        3. **失敗表示**：接続中でも送信失敗バナーを会話単位で表示します。
        4. **検証**：隔離フィクスチャで再発防止を確認します。

        資料は [成果物フォルダ](hortensia://drive?account=workspace&id=folder123&kind=folder) にあります。
        """
        let expandedRaw = """
        比較結果を表にまとめました。

        | 項目 | 状態 |
        |---|---|
        | Ada個別Chat | 復旧済み |
        | 開閉返信カード | 適用済み |

        ```bash
        pytest -q tests/tui_gateway/test_laa_monet_model_sync.py
        ```
        """
        guard case .card(let collapsedModel) = LAAChatDigest.presentation(
            for: ChatMessage(id: "reply-collapsed", role: .assistant, content: collapsedRaw, timestamp: "")
        ),
        case .card(let expandedModel) = LAAChatDigest.presentation(
            for: ChatMessage(id: "reply-expanded", role: .assistant, content: expandedRaw, timestamp: "")
        ) else {
            return XCTFail("Expected reply card models")
        }

        let disclosure = ChatRowDisclosure()
        // Reply cards default to the full reply, so seed an explicit collapse for the summary snapshot.
        disclosure.willToggle("digest-details:reply-collapsed", to: false)
        disclosure.willToggle("digest-details:reply-expanded", to: true)

        let ada = LAASender.Author(
            profile: "laa-cto",
            name: "Ada",
            role: "CTO",
            avatarName: "Ada",
            sourceKind: nil,
            isNeutral: false
        )

        func capture<V: View>(name: String, style: UIUserInterfaceStyle, @ViewBuilder content: () -> V) throws {
            let previous = scene.windows.first(where: \.isKeyWindow)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 440, height: 956)
            window.traitOverrides.horizontalSizeClass = .compact
            window.traitOverrides.userInterfaceStyle = style
            let view = ScrollView {
                VStack(alignment: .leading, spacing: LAASpace.s24) {
                    content()
                }
                .padding(.horizontal, LAASpace.s24)
                .padding(.vertical, LAASpace.s24)
            }
            .environment(\.chatRowDisclosure, disclosure)
            .background(LAAColor.background)
            .preferredColorScheme(style == .dark ? .dark : .light)

            window.rootViewController = UIHostingController(rootView: view)
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
            window.layoutIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.35))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
            }
            XCTAssertEqual(image.cgImage?.width, 440)
            XCTAssertEqual(image.cgImage?.height, 956)
            if let shotsDir, let data = image.pngData() {
                try data.write(to: shotsDir.appendingPathComponent("\(name).png"))
            }
        }

        for (suffix, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
            try capture(name: "after-reply-card-\(suffix)", style: style) {
                LAATranscriptAgentTurn(
                    name: ada.name,
                    continues: false,
                    role: ada.role,
                    sourceKind: nil,
                    timestamp: "2026-12-18T00:10:00Z",
                    avatarSize: LAATranscriptMetrics.speakerAvatar
                ) {
                    LAATranscriptAvatar(author: ada, size: LAATranscriptMetrics.speakerAvatar)
                } content: {
                    LAAChatDigestCard(messageID: "reply-collapsed", model: collapsedModel)
                }
            }
            try capture(name: "after-reply-expanded-banner-\(suffix)", style: style) {
                LAATranscriptAgentTurn(
                    name: ada.name,
                    continues: false,
                    role: ada.role,
                    sourceKind: nil,
                    timestamp: "2026-12-18T00:11:00Z",
                    avatarSize: LAATranscriptMetrics.speakerAvatar
                ) {
                    LAATranscriptAvatar(author: ada, size: LAATranscriptMetrics.speakerAvatar)
                } content: {
                    LAAChatDigestCard(messageID: "reply-expanded", model: expandedModel)
                }

                LAAChatTurnFailureBanner(
                    message: "そのモデルは今使えません。\n理由：laa-agy offers gemini-4-hydrogen, not 'gpt-6.3-astra'",
                    onDismiss: {}
                )
            }
        }
    }
}
#endif
