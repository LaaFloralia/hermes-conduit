#if LAA_BUILD
import LAAKit
import SwiftUI
import UIKit
import XCTest
@testable import Conduit

final class LAAChatDigestTests: XCTestCase {

    /// Each notice reads on its own surface; the label still names it.
    func testEachNoticeReadsOnItsOwnSurface() {
        XCTAssertEqual(LAAChatDigestCardModel.Kind.reply.readingTone, .reply)
        XCTAssertEqual(LAAChatDigestCardModel.Kind.completionReport.readingTone, .completion)
        XCTAssertEqual(LAAChatDigestCardModel.Kind.recoveryAlert.readingTone, .completion)
        XCTAssertEqual(LAAChatDigestCardModel.Kind.importantAlert.readingTone, .urgent)
    }

    func testBatchCompletionReportBecomesStructuredCardAndStripsTechnicalNoise() {
        let raw = """
        検証済みの完了項目（5件）をお届けします。

        - **Campanula初回アプリ遷移の最小化・Strata×Colab Qwen(通常/無検閲)×Pi×無検閲Mo**: Campanula初回アプリ遷移の最小化（Campanula TestFlight 2026121306・Mac 2612140201）、Strata×Colab Qwen 4（通常/無検閲）×Pi×無検閲Monet統合基盤（hq@aa630f58・work-engine e07a9398 pi-colab-llm available=true）、通常Chatでの標準Colab Qwen 4（laa-colab-open-llm-qwen4-std）選択開放と無検閲ColabモデルのMonet（無検閲）専用隔離（0b99a34c4・a73ea7f48、C
        - **Monet通話無応答・全社員Session権限・Colab A100土日6-24/平日予定とUsage表示/活**: Monet通話応答・Haru状態修正（hq@3fc0310a・7cc1f8100）、全12社員へのSession/ref閲覧権限付与（test_hermes_laa_context 67/67合格）、Colab A100土日06-24/平日3枠スケジュール稼働（test_colab_haru_runtime 43/43合格）とUsage画面Colab/Token表示（8f7da9852）
        - **Gazania iOS/スマホ/PCのUI抜本改善（上部黒Gazania調整/PC撤去・上下重複排除とLiqu**: Gazania iOS/PWA/PCのUI抜本改善（上部Gazania表記の位置調整とPC撤去、上下重複排除とLiquid Glass下部バーへの統合）をtrading-bot@12be2f3aff909b7899c394a57f00704e5183e1c0
        - **HortensiaのChat・Session文字サイズ拡大の即時原状復帰**: Hortensia Chat・Session文字サイズの1.0x既定原状復帰（777aa6912、ChatTypographyTests 3/3合格）
        - **Carbon統括：OpenCode高速サブエージェント＆Veritas検収アーカイブ**: Carbon統括3階層モデル配分（hq@aa630f58..4ac53126、reviewer-status.json gate=ready）
        """
        var msg = ChatMessage(id: "batch-1", role: .assistant, content: raw, timestamp: "2026-12-14T02:34:00Z")
        msg.laaSourceKind = .workReport
        msg.laaOwnerNote = true

        guard case .card(let model) = LAAChatDigest.presentation(for: msg) else {
            return XCTFail("Expected completion report card")
        }
        XCTAssertEqual(model.kind, .completionReport)
        XCTAssertEqual(model.trailMeta, "5件")
        XCTAssertEqual(model.items.count, 5)
        XCTAssertEqual(model.initialVisibleItemCount, 3)

        let combinedVisible = model.items.map { $0.title + " " + ($0.summary ?? "") }.joined(separator: "\n")
        XCTAssertFalse(combinedVisible.contains("hq@aa630f58"), "Commit ref must be stripped from primary view")
        XCTAssertFalse(combinedVisible.contains("available=true"), "Internal flag must be stripped from primary view")
        XCTAssertFalse(combinedVisible.contains("laa-colab-open-llm-qwen4-std"), "Internal slug must be stripped")
        XCTAssertFalse(combinedVisible.contains("12be2f3aff909b7899c394a57f00704e5183e1c0"), "Full SHA must be stripped")
        XCTAssertFalse(combinedVisible.contains("test_hermes_laa_context"), "Raw test name must be stripped")
        XCTAssertFalse(combinedVisible.contains("gate=ready"), "Key=value flag must be stripped")
        XCTAssertFalse(combinedVisible.contains("2026121306"), "Raw build number must move to technical disclosure")

        // Verify metadata tags distilled from builds & tests
        XCTAssertTrue(model.items[0].metaTags.contains("iPhone"))
        XCTAssertTrue(model.items[0].metaTags.contains("Mac"))
        XCTAssertTrue(model.items[1].metaTags.contains("テスト合格"))

        // Verify raw details preserved in secondary disclosure
        XCTAssertFalse(model.technicalDetails.isEmpty)
        XCTAssertEqual(model.rawMarkdown, raw)
    }

    func testSingleWorkReportStripsProjectIDAndLocalPaths() {
        let raw = "解。Hortensia（prj_d82f97da13e4）の残要件を完遂し、iPhone TestFlight 2612140828・Mac Catalyst 2612140905 配信および独立検収を実物照合しました（未完了要件0件）。"
        var msg = ChatMessage(id: "single-1", role: .assistant, content: raw, timestamp: "")
        msg.laaSourceKind = .workReport
        msg.laaOwnerNote = true

        guard case .card(let model) = LAAChatDigest.presentation(for: msg) else {
            return XCTFail("Expected single completion report card")
        }
        XCTAssertEqual(model.kind, .completionReport)
        XCTAssertEqual(model.items.count, 1)
        let primary = model.items[0].title + " " + (model.items[0].summary ?? "")
        XCTAssertFalse(primary.contains("prj_d82f97da13e4"))
        XCTAssertFalse(primary.contains("2612140828"))
        XCTAssertTrue(model.items[0].metaTags.contains("iPhone"))
        XCTAssertTrue(model.items[0].metaTags.contains("Mac"))
        XCTAssertTrue(model.technicalDetails.contains(where: { $0.value.contains("prj_d82f97da13e4") }))
    }

    func testProactiveImportantSubsidyAlertParsesDeadlineAndLink() {
        let raw = """
        【重要】令和8年度先端医療機器アクセラレーションプロジェクト補助事業(新規)｜上限1億円(補助対象経費の3分の2以内)｜締切 2026-12-17
        理由: 締切2026-12-17・見込み100,000,000円、新着・見込み100,000,000円
        https://jgrants-portal.go.jp/subsidy/a0WfQ000003l0m2UAA
        （包括事前承認に基づき判断ボードは起票しません。重要案件の共有のみ）
        """
        var msg = ChatMessage(id: "alert-1", role: .assistant, content: raw, timestamp: "")
        msg.laaSourceKind = .proactiveAlert
        msg.laaOwnerNote = true

        guard case .card(let model) = LAAChatDigest.presentation(for: msg) else {
            return XCTFail("Expected important alert card")
        }
        XCTAssertEqual(model.kind, .importantAlert)
        XCTAssertEqual(model.trailMeta, "締切 12/17")
        XCTAssertEqual(model.items.count, 1)
        XCTAssertTrue(model.items[0].title.contains("先端医療機器アクセラレーション"))
        XCTAssertEqual(model.items[0].links.first?.url.absoluteString, "https://jgrants-portal.go.jp/subsidy/a0WfQ000003l0m2UAA")
        XCTAssertEqual(model.items[0].links.first?.label, "jgrants-portal.go.jp")
        XCTAssertFalse((model.items[0].summary ?? "").contains("包括事前承認"))
    }

    func testRecoveryProactiveAlertParsesCleanly() {
        let raw = """
        【復旧｜Gazania】
        ・対象：gazania
        ・内容：Gazania の状態が正常へ復旧しました(詳細は機密保護のため省略)。
        ・検知：2026-12-14 08:16 JST
        ・次の対応：追加対応は不要です。
        """
        var msg = ChatMessage(id: "rec-1", role: .assistant, content: raw, timestamp: "")
        msg.laaSourceKind = .proactiveAlert

        guard case .card(let model) = LAAChatDigest.presentation(for: msg) else {
            return XCTFail("Expected recovery alert card")
        }
        XCTAssertEqual(model.kind, .recoveryAlert)
        XCTAssertEqual(model.trailMeta, "2026-12-14 08:16")
        XCTAssertEqual(model.items.first?.title, "Gazania（復旧）")
        XCTAssertEqual(model.items.first?.metaTags, ["追加対応は不要です。"])
    }

    func testConversationalReplyWithEmbeddedCompletionReportKeepsProsePlainAndIsolatesReportCard() {
        let raw = """
        是。ご指定の3階層配分と Web 版 Gemini・個体名：Dots の適材適所活用で全プロジェクトを100%まで完遂する自動起動計画を登録しました（個体名：Gemini 4 Carbon は上流仕様の上限が High のため偽装せず **Carbon High**＋個体名：**Gemini 4 Neon XHigh** とし、Google AI Ultra 経由の個体名：Claude Opus 5.5 を誤遮断していた旧解約ガードの解除も基盤段へ組み込み済みです）。

        進行中のエンジン切替（残り2件の完了待ち）が開通し次第、電話 A100 実疎通と Colab 無検閲 LLM 確保を皮切りに、大規模（個体名：Gazania・個体名：Hortensia）を Carbon High＋Neon XHigh、中規模を Neon＋個体名：Muse Ember 1.1、小規模を Opus 5.5＋個体名：DeepSeek V4.1 Flash、公開深層調査を Web 版 Gemini と個体名：Dots（6並列 Astra）で並列完遂します。

        社長の物理操作が必要な判断ボード1件（iPhone への TalosRouteV2 導入）を除き追加操作は不要であり、エンジン切替後の本稼働結果と各プロジェクトの実物検収・100%達成を確認し次第 All Staff へご報告します。検証済みの完了報告をお届けします：Devin経路(Fable 5.2/Astra 6.3)追加・簡易親Opus 5.5再開・S29助言子連携（S29/S3

        Devin ACP経路(Fable 5.2/Astra 6.3)追加と簡易親Opus 5.5設定・助言連携をhq/harness/models.jsonとmodels.pyで反映しました。
        """
        var msg = ChatMessage(id: "dense-1", role: .assistant, content: raw, timestamp: "")
        msg.laaSpeaker = "laa-monet"

        guard case .proseWithEmbeddedCard(let prose, let model) = LAAChatDigest.presentation(for: msg) else {
            return XCTFail("Expected proseWithEmbeddedCard so conversational prose stays plain and trailing report is isolated")
        }
        XCTAssertTrue(prose.contains("個体名：Dots"), "Must preserve owner-approved Monet SOUL speech style untouched")
        XCTAssertTrue(prose.contains("All Staff へご報告します。"), "Must preserve full conversational prose without truncation")
        XCTAssertFalse(prose.contains("検証済みの完了報告をお届けします"), "Embedded report header must split out of prose")
        XCTAssertEqual(model.kind, .completionReport)
        XCTAssertEqual(model.items.count, 1)
        XCTAssertTrue(model.technicalDetails.contains(where: { $0.value.contains("models.json") }))
    }

    func testAllStaffRepliesWithMarkdownTablesAndLongProseBecomeExpandableReplyCards() {
        let tableReply = """
        是。**個体名：Colab** の通話利用を即時停止して **ローカルライブ** へ切り替え、ご指示の2件を進める **個体名：Gemini 4 Neon（High / XHigh）＋ 個体名：Muse Ember 1.1（子）** のSessionをそれぞれ起動しました。

        | 対象 | 対応状況 |
        |---|---|
        | **通話のColab停止・切替** | **完了**（稼働中のHaruセッション撤収・定期起動停止・ローカルライブ優先へ切替済み） |
        | **All Staff 発言カード改善** | **起動済み**（社長発言が見づらくなるカード圧縮を解消し、iPhone優先で修正） |
        | **無料GPU（Haru）試験・ローカルLLM比較** | **起動済み**（従量課金OFF・1Password保存・ローカルLLM安定化比較） |

        ### 無料枠GPUの事前調査（重要点）
        - **Modal（Starter・月$30無料枠）**：予算上限設定は可能ですが、**公式仕様上クレジットカード等の支払い方法の事前登録が必須**です。
        - **カード不要候補**：**Lightning AI** や **Hugging Face ZeroGPU** が該当します。

        課金やカード入力・本人認証が必須となる箇所は勝手に入力せず手前で止め、判断ボードでお知らせします。
        """
        var monetReply = ChatMessage(id: "allstaff-table-1", role: .assistant, content: tableReply, timestamp: "")
        monetReply.laaSpeaker = "laa-monet"
        guard case .card(let monetCard) = LAAChatDigest.presentation(for: monetReply) else {
            return XCTFail("Expected expandable ordinary reply card for structured All Staff reply")
        }
        XCTAssertEqual(monetCard.kind, .reply)
        XCTAssertEqual(monetCard.kind.eyebrow, "SUMMARY")
        XCTAssertTrue(monetCard.headline?.hasPrefix("是。個体名：Colab") == true,
                      "Brief acknowledgement opener should stay paired with the first conclusion sentence")
        XCTAssertEqual(monetCard.items.count, 2)
        XCTAssertNil(monetCard.trailMeta)
        XCTAssertEqual(monetCard.rawMarkdown, tableReply, "Full Markdown including table must be preserved verbatim")
        XCTAssertNil(LAAChatDigest.listPreview(for: tableReply))

        // Long multi-sentence coordination messages become expandable reply cards without stripping identifiers.
        let coordText = "@Ada @Veritas 通話中の社長からの確認指示です。16:15に起動したDots常時稼働の仕組み（ses_0000000000000001）の現状を確認してください。要件が unused=4 / running=1（req_000000000001） / used=4 となっています。"
        var coordination = ChatMessage(
            id: "allstaff-coord-1",
            role: .assistant,
            content: coordText,
            timestamp: ""
        )
        coordination.laaSpeaker = "laa-monet"
        guard case .card(let coordCard) = LAAChatDigest.presentation(for: coordination) else {
            return XCTFail("Expected expandable reply card for long coordination message")
        }
        XCTAssertEqual(coordCard.kind, .reply)
        XCTAssertEqual(coordCard.headline, "@Ada @Veritas 通話中の社長からの確認指示です。")
        XCTAssertEqual(coordCard.rawMarkdown, coordText)

        // Owner messages must never be cardified even if they contain report phrases.
        let ownerMessage = ChatMessage(
            id: "owner-1",
            role: .user,
            content: "検証済みの完了項目（3件）をお届けします。All Staffでの会話で私が指示したときの文言がカード形式になって見づらいので直してください。",
            timestamp: ""
        )
        XCTAssertEqual(LAAChatDigest.presentation(for: ownerMessage), .plain)
    }

    func testShortCleanWorkReportAndTableWorkReportStayPlain() {
        var shortReport = ChatMessage(
            id: "short-work-report",
            role: .assistant,
            content: "解。DotsのAstra 6.3（6並列）常時連続オーケストレーションの復旧と公開限定ゲートの正常稼働を確認しました。",
            timestamp: ""
        )
        shortReport.laaSourceKind = .workReport
        XCTAssertEqual(LAAChatDigest.presentation(for: shortReport), .plain)

        var tableReport = ChatMessage(
            id: "table-work-report",
            role: .assistant,
            content: """
            解。対象2件の対応を完了しました。

            | 対象 | 状態 |
            |---|---|
            | 項目A | 完了 |
            | 項目B | 完了 |
            """,
            timestamp: ""
        )
        tableReport.laaSourceKind = .workReport
        XCTAssertEqual(LAAChatDigest.presentation(for: tableReport), .plain)
    }

    func testEmergencyBannerAlertParsesAsImportantAlertCard() {
        let raw = """
        【緊急アラート｜Gazania】
        ・対象：gazania
        ・内容：配信監視で遅延を検知しました。
        ・検知：2026-12-14 14:49 JST
        """
        var msg = ChatMessage(id: "emergency-1", role: .assistant, content: raw, timestamp: "")
        msg.laaSourceKind = .proactiveAlert

        guard case .card(let model) = LAAChatDigest.presentation(for: msg) else {
            return XCTFail("Expected emergency banner alert card")
        }
        XCTAssertEqual(model.kind, .importantAlert)
        XCTAssertEqual(model.trailMeta, "2026-12-14 14:49")
        XCTAssertEqual(model.items.first?.title, "Gazania（緊急アラート）")
    }

    func testShortConciseRepliesAndStreamingStayPlainWhileStructuredRepliesCardify() {
        let shortReply = ChatMessage(id: "p1", role: .assistant, content: "是。承知しました。本日中に確認して報告します。", timestamp: "")
        XCTAssertEqual(LAAChatDigest.presentation(for: shortReply), .plain)

        let discussionRaw = """
        Gazaniaでは単日のデモ成績で優位性を測れないため、**明日の実口座移行は見送るべき**です、社長。未検証のまま実資金を入れれば、滑りや連敗で口座を削るだけです。

        本日は執行の監査に絞り、実口座は次の3条件が揃ってから開けます。

        - **本日の合否**：損益ではなく、単一レーンでの損切り同時装着と約定滑りの確認
        - **手法の条件**：固定手法で未知期間・費用2倍の期待値プラスと前向き20件以上の一致
        - **開始の関門**：本番データの利用許諾、残高5%以下の損失上限設定、社長ご本人の有効化操作
        """
        var specialistDiscussion = ChatMessage(
            id: "p2",
            role: .assistant,
            content: discussionRaw,
            timestamp: ""
        )
        specialistDiscussion.laaSpeaker = "laa-argus"
        guard case .card(let discussionCard) = LAAChatDigest.presentation(for: specialistDiscussion) else {
            return XCTFail("Expected expandable reply card for structured specialist discussion")
        }
        XCTAssertEqual(discussionCard.kind, .reply)
        XCTAssertEqual(discussionCard.items.count, 3)
        XCTAssertNil(discussionCard.trailMeta)
        XCTAssertEqual(discussionCard.rawMarkdown, discussionRaw)

        let codeRaw = """
        # 今日の進め方

        優先することを3つにまとめました。

        ```
        next_step: review
        ```
        """
        let richFixtureWithCode = ChatMessage(
            id: "p3",
            role: .assistant,
            content: codeRaw,
            timestamp: ""
        )
        guard case .card(let codeCard) = LAAChatDigest.presentation(for: richFixtureWithCode) else {
            return XCTFail("Expected expandable reply card for reply containing prose and fenced code")
        }
        XCTAssertEqual(codeCard.kind, .reply)
        XCTAssertNil(codeCard.trailMeta)
        XCTAssertEqual(codeCard.rawMarkdown, codeRaw)

        let streamingPartial = ChatMessage(
            id: "p4",
            role: .partial,
            content: "検証済みの完了項目（2件）をお届けします。\n\n- **項目A**: テスト中",
            timestamp: ""
        )
        XCTAssertEqual(LAAChatDigest.presentation(for: streamingPartial), .plain)
    }

    func testChatListPreviewCondensesCompletionReportsWithoutBreakingFileLinks() {
        let report = """
        検証済みの完了項目（3件）をお届けします。

        - **Campanula初回アプリ遷移の最小化**: Campanula TestFlight 2026121306 配信完了（hq@aa630f58）
        - **Monet通話修正**: テスト 43/43合格
        - **Usage画面表示修正**: 完了
        """
        let preview = LAAChatsPreviewText.readable(report)
        XCTAssertEqual(preview, "完了報告（3件）：Campanula初回アプリ遷移の最小化")
        XCTAssertFalse(preview.contains("hq@aa630f58"))

        // Plain file path preview behavior must remain unchanged.
        XCTAssertEqual(LAAChatsPreviewText.readable("結果は /Users/laa/work/x/RESULT.md:12 です"), "結果は RESULT.md:12 です")
    }

    func testNumberedSectionWorkReportSplitsIntoHeadlineAndSectionItems() {
        let raw = """
        告。GazaniaのJ19判断ボード説明とExnessデモ口座277949676の試験起動を検証完了しました。

        1. J19判断ボード（dec_a92b2dcf24b178d6）の意味

        公式厳格検証で採用戦略が0件のため、実口座は引き続き非稼働です。完了済みの基盤実装・検証（req_0ee7699ba3d1）をここで区切り判断待ちです。

        2. 本日のデモ試験起動（口座277949676）

        Exness-MT5Trial5でdemo試験を起動し、LaunchAgent稼働（pid 555/99810/47573）とEA接続正常（connected=true/algo=true）を確認しました。

        3. 明日の本口座について

        実口座はarmed=false・LIVE_EXECUTION_DISABLED=trueで未武装のまま維持しており、自動で本口座が動くことはありません。
        """
        var msg = ChatMessage(id: "numbered-report", role: .assistant, content: raw, timestamp: "")
        msg.laaSourceKind = .workReport
        msg.laaOwnerNote = true

        guard case .card(let model) = LAAChatDigest.presentation(for: msg) else {
            return XCTFail("Expected structured completion report card")
        }
        XCTAssertEqual(model.kind, .completionReport)
        XCTAssertEqual(model.trailMeta, "3項目")
        XCTAssertEqual(model.items.count, 3)
        XCTAssertNotNil(model.headline)

        let visible = ([model.headline ?? ""] + model.items.flatMap { [$0.title, $0.summary ?? ""] }).joined(separator: "\n")
        XCTAssertFalse(visible.contains("dec_a92b2dcf24b178d6"))
        XCTAssertFalse(visible.contains("req_0ee7699ba3d1"))
        XCTAssertFalse(visible.contains("555/99810/47573"))
        XCTAssertFalse(visible.contains("connected=true"))
        XCTAssertFalse(visible.contains("LIVE_EXECUTION_DISABLED=true"))
        XCTAssertTrue(model.technicalDetails.contains(where: { $0.value.contains("dec_a92b2dcf24b178d6") }))
        XCTAssertTrue(model.technicalDetails.contains(where: { $0.value.contains("LIVE_EXECUTION_DISABLED=true") }))
    }

    @MainActor
    func testChatDigestCardLightAndDarkSnapshots() throws {
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
            "No UIWindowScene available for snapshot rendering"
        )
        let shotsDir = ProcessInfo.processInfo.environment["LAA_WRITE_SHOTS_DIR"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let shotsDir {
            try? FileManager.default.createDirectory(at: shotsDir, withIntermediateDirectories: true)
        }

        let batchRaw = """
        検証済みの完了項目（5件）をお届けします。

        - **Campanula初回アプリ遷移の最小化・Strata×Colab Qwen(通常/無検閲)×Pi×無検閲Mo**: Campanula初回アプリ遷移の最小化（Campanula TestFlight 2026121306・Mac 2612140201）、Strata×Colab Qwen 4（通常/無検閲）×Pi×無検閲Monet統合基盤（hq@aa630f58・work-engine e07a9398 pi-colab-llm available=true）、通常Chatでの標準Colab Qwen 4（laa-colab-open-llm-qwen4-std）選択開放と無検閲ColabモデルのMonet（無検閲）専用隔離（0b99a34c4・a73ea7f48、C
        - **Monet通話無応答・全社員Session権限・Colab A100土日6-24/平日予定とUsage表示/活**: Monet通話応答・Haru状態修正（hq@3fc0310a・7cc1f8100）、全12社員へのSession/ref閲覧権限付与（test_hermes_laa_context 67/67合格）、Colab A100土日06-24/平日3枠スケジュール稼働（test_colab_haru_runtime 43/43合格）とUsage画面Colab/Token表示（8f7da9852）
        - **Gazania iOS/スマホ/PCのUI抜本改善（上部黒Gazania調整/PC撤去・上下重複排除とLiqu**: Gazania iOS/PWA/PCのUI抜本改善（上部Gazania表記の位置調整とPC撤去、上下重複排除とLiquid Glass下部バーへの統合）をtrading-bot@12be2f3aff909b7899c394a57f00704e5183e1c0
        - **HortensiaのChat・Session文字サイズ拡大の即時原状復帰**: Hortensia Chat・Session文字サイズの1.0x既定原状復帰（777aa6912、ChatTypographyTests 3/3合格）
        - **Carbon統括：OpenCode高速サブエージェント＆Veritas検収アーカイブ**: Carbon統括3階層モデル配分（hq@aa630f58..4ac53126、reviewer-status.json gate=ready）
        """
        var batchMsg = ChatMessage(id: "snap-batch", role: .assistant, content: batchRaw, timestamp: "2026-12-14T02:34:00Z")
        batchMsg.laaSourceKind = .workReport
        batchMsg.laaOwnerNote = true
        guard case .card(let batchModel) = LAAChatDigest.presentation(for: batchMsg) else {
            return XCTFail("Expected batch report card")
        }

        let alertRaw = """
        【重要】令和8年度先端医療機器アクセラレーションプロジェクト補助事業(新規)｜上限1億円(補助対象経費の3分の2以内)｜締切 2026-12-17
        理由: 締切2026-12-17・見込み100,000,000円、新着
        https://jgrants-portal.go.jp/subsidy/a0WfQ000003l0m2UAA
        （包括事前承認に基づき判断ボードは起票しません。重要案件の共有のみ）
        """
        var alertMsg = ChatMessage(id: "snap-alert", role: .assistant, content: alertRaw, timestamp: "2026-12-14T03:00:00Z")
        alertMsg.laaSourceKind = .proactiveAlert
        guard case .card(let alertModel) = LAAChatDigest.presentation(for: alertMsg) else {
            return XCTFail("Expected alert card")
        }

        let replyRaw = """
        結論として、Chatの返信は最初から全文を表示し、ヘッダーから要約へ折りたためます。

        - 返信カードは既定で全文を開いた状態
        - ヘッダーのCollapseで要約に折りたためる
        - 社長の依頼文は従来のカード表示のまま
        """
        let replyMsg = ChatMessage(id: "snap-reply", role: .assistant, content: replyRaw, timestamp: "2026-12-14T03:10:00Z")
        guard case .card(let replyModel) = LAAChatDigest.presentation(for: replyMsg) else {
            return XCTFail("Expected reply card")
        }
        XCTAssertEqual(replyModel.kind, .reply)
        XCTAssertNil(replyModel.trailMeta)
        XCTAssertTrue(LAAChatDigestCard.defaultDetailsExpanded(replyModel))
        XCTAssertTrue(LAAChatDigestCard.canToggleDetailsInHeader(replyModel))
        XCTAssertFalse(LAAChatDigestCard.showsFooter(replyModel))

        let author = LAASender.Author(
            profile: "laa-monet",
            name: "Monet",
            role: "秘書・統括",
            avatarName: "Monet",
            sourceKind: .workReport,
            isNeutral: false
        )

        func capture(name: String, style: UIUserInterfaceStyle) throws {
            let previous = scene.windows.first(where: \.isKeyWindow)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 440, height: 956)
            window.traitOverrides.horizontalSizeClass = .compact
            window.traitOverrides.userInterfaceStyle = style
            let view = ScrollView {
                VStack(alignment: .leading, spacing: LAASpace.s24) {
                    LAATranscriptAgentTurn(
                        name: author.name,
                        continues: false,
                        role: author.role,
                        sourceKind: .workReport,
                        timestamp: batchMsg.timestamp,
                        avatarSize: LAATranscriptMetrics.speakerAvatar
                    ) {
                        LAATranscriptAvatar(author: author, size: LAATranscriptMetrics.speakerAvatar)
                    } content: {
                        LAAChatDigestCard(messageID: batchMsg.id, model: batchModel)
                    }

                    LAATranscriptAgentTurn(
                        name: author.name,
                        continues: false,
                        role: author.role,
                        sourceKind: .proactiveAlert,
                        timestamp: alertMsg.timestamp,
                        avatarSize: LAATranscriptMetrics.speakerAvatar
                    ) {
                        LAATranscriptAvatar(author: author, size: LAATranscriptMetrics.speakerAvatar)
                    } content: {
                        LAAChatDigestCard(messageID: alertMsg.id, model: alertModel)
                    }
                }
                .padding(.horizontal, LAASpace.s24)
                .padding(.vertical, LAASpace.s24)
            }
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

        func captureReply(name: String, style: UIUserInterfaceStyle) throws {
            let previous = scene.windows.first(where: \.isKeyWindow)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 440, height: 956)
            window.traitOverrides.horizontalSizeClass = .compact
            window.traitOverrides.userInterfaceStyle = style
            let view = ScrollView {
                LAAChatDigestCard(messageID: replyMsg.id, model: replyModel)
                    .padding(.horizontal, LAASpace.s24)
                    .padding(.vertical, LAASpace.s24)
            }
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

        try capture(name: "after-chat-digest-light", style: .light)
        try capture(name: "after-chat-digest-dark", style: .dark)
        try captureReply(name: "after-chat-reply-expanded-light", style: .light)
        try captureReply(name: "after-chat-reply-expanded-dark", style: .dark)
    }
}
#endif
