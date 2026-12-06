#if LAA_BUILD && DEBUG
import LAAKit
import SwiftUI
import UIKit
import XCTest
@testable import Conduit

/// 440 × 956 pt light and dark captures of the decision board: the list
/// (with the closed 回答済み of the last day), a detail, the empty board, an answer that did not arrive, an older Mac and
/// the short "sent" moment. Attachments are exported from the result bundle.
@MainActor
final class LAADecisionSnapshotTests: XCTestCase {
    private func iso(_ hours: Double) -> String {
        ISO8601DateFormatter().string(from: Date().addingTimeInterval(hours * 3600))
    }

    private var items: [LAADecision] {
        [
            LAADecision(id: "dec_0000000000000a01", ref: "J31", title: "HPの公開日を決める",
                        summary: "新しいHPは公開できる状態です。告知の準備に合わせて公開日を1つ選んでください。選んだ日に合わせて告知文と予約投稿を整えます。",
                        options: [.init(label: "11月15日（土）に公開", detail: "準備は完了。告知は前日に出します。", recommended: true),
                                  .init(label: "11月22日（土）に延期", detail: "写真を撮り直してから公開します。"),
                                  .init(label: "公開を保留する")],
                        impact: "公開日に合わせてSNSの告知予約が決まります。", deadline: iso(5),
                        source: .init(paseoAgentId: "a1", sessionId: nil, name: "HP｜公開準備"), sourceRef: "S12", createdAt: iso(-2), category: "owner"),
            LAADecision(id: "dec_0000000000000a02", ref: "J29", title: "名刺の紙を選ぶ", summary: "試し刷りの2種から選んでください。",
                        options: [.init(label: "マットな白", detail: "文字がくっきり読めます。", recommended: true),
                                  .init(label: "生成りの紙", detail: "柔らかい印象です。")],
                        deadline: iso(72), source: .init(paseoAgentId: "a2", sessionId: nil, name: "Studio｜名刺"), sourceRef: "S9", createdAt: iso(-5), category: "owner"),
            LAADecision(id: "dec_0000000000000a06", ref: "J30", title: "見本の撮影順を決める", summary: "作業順だけの判断です。",
                        options: [.init(label: "ライトから撮影", recommended: true)],
                        deadline: iso(120), source: .init(paseoAgentId: "a6", sessionId: nil, name: "画面の設計"), sourceRef: "S9", createdAt: iso(-6), category: "delegable"),
            undelivered,
            LAADecision(kind: .session, id: "ses_2222222222222222", title: "LAAアプリ｜通知の文面", summary: "どちらの文面にしますか？",
                        createdAt: iso(-30), sessionId: "ses_2222222222222222"),
            // Settled within the day: under the closed 回答済み.
            settled("dec_0000000000000a04", title: "検証の進め方を決める", label: "差分だけ検証する", by: "monet",
                    reason: "影響が小さく、戻せる範囲です", hours: -2),
            settled("dec_0000000000000a05", title: "保存先を決める", label: "Driveに保存", by: "owner", reason: nil, hours: -6),
        ]
    }

    private func settled(_ id: String, title: String, label: String, by: String, reason: String?, hours: Double) -> LAADecision {
        LAADecision(id: id, status: "answered", title: title, summary: "",
                    options: [.init(label: label, recommended: true)], createdAt: iso(hours - 1),
                    answer: .init(optionIndex: 0, label: label, note: nil, answeredAt: iso(hours), answeredBy: by, reason: reason),
                    delivery: .init(state: "delivered", attempts: 1, deliveredAt: iso(hours), error: nil),
                    category: by == "monet" ? "delegable" : "owner")
    }

    private var undelivered: LAADecision {
        LAADecision(id: "dec_0000000000000a03", status: "answered", title: "週報の送り先を決める", summary: "週報をどこへ送るかを決めます。",
                    options: [.init(label: "Driveに保存", recommended: true), .init(label: "メールの下書き")],
                    source: .init(paseoAgentId: "a3", sessionId: nil, name: "週報｜作成"), createdAt: iso(-20),
                    answer: .init(optionIndex: 0, label: "Driveに保存", note: nil, answeredAt: iso(-1)),
                    delivery: .init(state: "failed", attempts: 1, deliveredAt: nil, error: "agent_archived"))
    }

    func testBoardLightAndDark() throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let suffix = style == .dark ? "dark" : "light"
            let board = LAADecisionBoard()
            board.setForTesting(items)
            try capture(list(board), style: style, name: "decisions-list-\(suffix)")
            let empty = LAADecisionBoard()
            empty.setForTesting([])
            try capture(list(empty), style: style, name: "decisions-empty-\(suffix)")
            let old = LAADecisionBoard()
            old.setForTesting([], phase: .unsupported)
            try capture(list(old), style: style, name: "decisions-unsupported-\(suffix)")
            let offline = LAADecisionBoard()
            offline.setForTesting([], phase: .failed(LAABridgeError.networkUnreachable.japaneseText))
            try capture(list(offline), style: style, name: "decisions-offline-\(suffix)")
        }
    }

    func testDetailLightAndDark() throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let suffix = style == .dark ? "dark" : "light"
            let board = LAADecisionBoard()
            board.setForTesting(items)
            try capture(detail(items[0], board: board, preselected: nil), style: style, name: "decisions-detail-\(suffix)")
            try capture(detail(items[0], board: board, preselected: .option(0)), style: style, name: "decisions-detail-chosen-\(suffix)")
            try capture(detail(undelivered, board: board, preselected: nil), style: style, name: "decisions-undelivered-\(suffix)")
            try capture(NavigationStack { LAADecisionCelebration(stored: false) {} .background(LAAColor.background.ignoresSafeArea()) },
                        style: style, name: "decisions-sent-\(suffix)", settle: 1.0)
        }
    }

    func testWorkSubTabsAndJ4DecisionSheetLightAndDark() throws {
        let j4 = LAADecision(
            id: "dec_5332e6eb429563ad",
            title: "HP PR動画v2の確認・承認",
            summary: """
            HP PR動画v2の確認をお願いします。
            ・動画（最新版）：hortensia://drive?account=workspace&id=1kdPkFDutyfCWITBZMvU3ekZ2WomFbi-q&kind=file
            ・全34カット一覧：hortensia://drive?account=workspace&id=1p_-PPI2JDSrdNzli7mgDOj5t1zITKuhC&kind=file
            """,
            options: [
                .init(label: "社長確認OK（このまま確定・HP反映）", detail: "Driveの最新版で公開準備へ進みます。", recommended: true),
                .init(label: "カット差し替え・修正を依頼", detail: "修正点をコメントに書いてください。"),
                .init(label: "一旦保留して再検討する", detail: "別案と並べて判断します。"),
            ],
            impact: "確定した動画をLAA公式サイトのヒーローへ反映します。",
            deadline: iso(24),
            source: .init(paseoAgentId: "a4", sessionId: nil, name: "HP｜PR動画v2"),
            createdAt: iso(-1)
        )
        let board = LAADecisionBoard()
        board.setForTesting([j4])

        for style in [UIUserInterfaceStyle.light, .dark] {
            let suffix = style == .dark ? "dark" : "light"
            let workScreen = VStack(alignment: .leading, spacing: LAASpacing.x4) {
                LAAScreenHeader(title: "Work", identifier: "laa.work.title")
                    .padding(.horizontal, LAASpacing.horizontal)
                LAAGlassCluster(spacing: LAASpace.s12) {
                    VStack(alignment: .leading, spacing: LAASpace.s12) {
                        LAAWorkSectionSelector(selection: .constant(.projects), decisions: 3)
                        LAASearchField(placeholder: "Search", text: .constant(""), identifier: "laa.work.search", glass: true)
                    }
                }
                .padding(.horizontal, LAASpacing.horizontal)
                LAASegmentedControl(
                    values: LAAWorkHub.DecisionSection.allCases,
                    selection: .constant(LAAWorkHub.DecisionSection.decisions),
                    title: { $0.title },
                    identifier: { "work.decisions.tab.\($0.rawValue)" },
                    count: { $0 == .decisions ? 3 : nil }
                )
                .padding(.horizontal, LAASpacing.horizontal)
                Spacer()
            }
            .padding(.top, LAASpacing.x4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(LAAColor.background.ignoresSafeArea())
            .environment(\.laaDesktop, false)

            try capture(workScreen, style: style, name: "after-work-subtabs-\(suffix)")
            try capture(detail(j4, board: board, preselected: nil).environment(\.laaDesktop, false),
                        style: style, name: "after-decision-j4-\(suffix)")
        }
    }

    private func list(_ board: LAADecisionBoard) -> some View {
        NavigationStack {
            LAADecisionBoardView(board: board, drafts: LAAWorkDrafts.makeStore(fileURL: tempFile()), loadsOnAppear: false)
                .navigationTitle(Text(verbatim: "Work"))
                .navigationBarTitleDisplayMode(.large)
        }
    }

    private func detail(_ item: LAADecision, board: LAADecisionBoard, preselected: LAADecisionDetailView.Choice?) -> some View {
        NavigationStack {
            LAADecisionDetailView(item: item, board: board, drafts: LAAWorkDrafts.makeStore(fileURL: tempFile()), preselected: preselected)
        }
    }

    private func tempFile() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("laa-decision-snapshot-\(UUID().uuidString).json")
    }

    private func capture<V: View>(_ view: V, style: UIUserInterfaceStyle, name: String, settle: TimeInterval = 0.5) throws {
        let bridge = LAABridgeSession(statusForTesting: .paired)
        let screen = view.environmentObject(bridge)
            .environment(\.locale, Locale(identifier: "ja_JP"))
            .preferredColorScheme(style == .dark ? .dark : .light)
        let host = UIHostingController(rootView: screen)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let previous = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
        let scene = try XCTUnwrap(previous?.windowScene ?? scenes.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 440, height: 956)
        window.traitOverrides.horizontalSizeClass = .compact
        window.traitOverrides.verticalSizeClass = .regular
        window.traitOverrides.userInterfaceStyle = style
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        host.view.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(settle))
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        XCTAssertEqual(image.cgImage?.width, 440)
        XCTAssertEqual(image.cgImage?.height, 956)
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["LAA_CAPTURE_SHOTS_DIR"], !dir.isEmpty,
           let png = image.pngData() {
            let outURL = URL(fileURLWithPath: dir).appendingPathComponent("\(name).png")
            try? png.write(to: outURL, options: .atomic)
        }
    }
}
#endif
