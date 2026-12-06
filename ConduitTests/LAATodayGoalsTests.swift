#if LAA_BUILD
import LAAKit
import SwiftUI
import UIKit
import XCTest
@testable import Conduit

final class LAATodayGoalsTests: XCTestCase {
    func testTolerantDecodingHidesUnknownStatusAndHorizon() throws {
        let json = """
        {
          "revision": "rev123",
          "profitTarget": { "month": "2026-12", "targetYen": 300000, "realizedYen": 120000, "realizedState": "provisional" },
          "goals": [
            {
              "id": "g-short-1",
              "title": "短期の目標",
              "successCriteria": "完了条件",
              "targetDate": "2027-01-15",
              "status": "adopted",
              "horizon": "short",
              "horizonSource": "derived",
              "overdue": false,
              "progress": { "done": 1, "total": 2 },
              "milestones": [
                { "id": "m-1", "title": "節目1", "targetDate": "2026-12-20", "done": true, "overdue": false },
                { "id": "m-2", "title": "節目2", "targetDate": "2027-01-10", "done": false, "overdue": false }
              ]
            },
            {
              "id": "g-future-status",
              "title": "未知ステータス",
              "successCriteria": "条件",
              "status": "archived_future",
              "horizon": "mid",
              "horizonSource": "explicit",
              "overdue": false,
              "milestones": []
            },
            {
              "id": "g-future-horizon",
              "title": "未知区分",
              "successCriteria": "条件",
              "status": "adopted",
              "horizon": "decade",
              "horizonSource": "explicit",
              "overdue": false,
              "milestones": []
            }
          ],
          "capabilities": { "writable": true, "reason": null }
        }
        """
        let payload = try JSONDecoder().decode(LAATodayGoalsPayload.self, from: Data(json.utf8))
        XCTAssertEqual(payload.revision, "rev123")
        XCTAssertEqual(payload.profitTarget?.targetYen, 300_000)
        XCTAssertEqual(payload.profitTarget?.isProvisional, true)
        XCTAssertEqual(payload.profitTarget?.progressRatio ?? -1, 0.4, accuracy: 0.001)
        XCTAssertEqual(payload.goals.count, 3)

        let visible = payload.goals.filter(\.isVisible)
        XCTAssertEqual(visible.map(\.id), ["g-short-1"])
        XCTAssertEqual(visible.first?.progressLabel, "1/2")
    }

    func testGoalIDValidationMatchesSchemaRules() {
        XCTAssertTrue(LAATodayGoal.validID("g-short-1"))
        XCTAssertTrue(LAATodayGoal.validID("revenue2026"))
        XCTAssertFalse(LAATodayGoal.validID(""))
        XCTAssertFalse(LAATodayGoal.validID("../escape"))
        XCTAssertFalse(LAATodayGoal.validID("UPPERCASE"))
        XCTAssertFalse(LAATodayGoal.validID("has space"))
    }

    @MainActor func testStoreCanCreateHonorsPhaseAndWritability() {
        let store = LAATodayGoalsStore()
        XCTAssertFalse(store.canCreate)

        let roPayload = LAATodayGoalsPayload(
            revision: "r1",
            profitTarget: nil,
            goals: [],
            capabilities: .init(writable: false, reason: "plan_unsupported_shape")
        )
        store.setForTesting(roPayload, phase: .loaded)
        XCTAssertFalse(store.canCreate)

        let rwPayload = LAATodayGoalsPayload(
            revision: "r2",
            profitTarget: nil,
            goals: [
                LAATodayGoal(id: "g-1", title: "テスト", successCriteria: "条件", status: .adopted, horizon: .short),
                LAATodayGoal(id: "g-2", title: "完了", successCriteria: "条件", status: .completed, horizon: .short),
            ],
            capabilities: .init(writable: true, reason: nil)
        )
        store.setForTesting(rwPayload, phase: .loaded)
        XCTAssertTrue(store.canCreate)
        XCTAssertEqual(store.openCount(for: .short), 1)
        XCTAssertEqual(store.goals(for: .short).count, 2)
        XCTAssertEqual(store.goals(for: .mid).count, 0)
    }

    @MainActor func testEncodeCreateAndPatchPayloadsIncludeBaseRevisionAndNullSemantics() throws {
        let draft = LAATodayGoalDraft(
            title: "  月次粗利目標  ",
            successCriteria: "  粗利30万円達成  ",
            targetDate: "2027-02-28",
            horizon: .short,
            status: .adopted,
            note: "メモ"
        )
        let createData = try LAATodayGoalsStore.encodeCreateBody(draft, baseRevision: "abc123")
        let createObj = try XCTUnwrap(JSONSerialization.jsonObject(with: createData) as? [String: Any])
        XCTAssertEqual(createObj["title"] as? String, "月次粗利目標")
        XCTAssertEqual(createObj["successCriteria"] as? String, "粗利30万円達成")
        XCTAssertEqual(createObj["baseRevision"] as? String, "abc123")
        XCTAssertEqual(createObj["horizon"] as? String, "short")

        let patch = LAATodayGoalPatch(targetDate: .some(nil), horizon: .some(nil), status: .completed, note: .some(nil))
        let patchData = try LAATodayGoalsStore.encodePatchBody(patch, baseRevision: "abc123")
        let patchObj = try XCTUnwrap(JSONSerialization.jsonObject(with: patchData) as? [String: Any])
        XCTAssertTrue(patchObj["targetDate"] is NSNull)
        XCTAssertTrue(patchObj["horizon"] is NSNull)
        XCTAssertTrue(patchObj["note"] is NSNull)
        XCTAssertEqual(patchObj["status"] as? String, "completed")
    }

    func testTimelineLayoutMapsGoalsAndMilestonesChronologically() {
        let goals = [
            LAATodayGoal(
                id: "g-overdue",
                title: "期限超過の目標",
                successCriteria: "条件",
                targetDate: "2026-11-30",
                status: .adopted,
                horizon: .short,
                horizonSource: "derived",
                overdue: true,
                progress: .init(done: 1, total: 2),
                milestones: [
                    .init(id: "m-1", title: "完了済み節目", targetDate: "2026-11-20", done: true, overdue: false),
                    .init(id: "m-2", title: "超過節目", targetDate: "2026-11-30", done: false, overdue: true),
                ]
            ),
            LAATodayGoal(
                id: "g-short",
                title: "今月の目標",
                successCriteria: "条件",
                targetDate: "2026-12-20",
                status: .adopted,
                horizon: .long,
                horizonSource: "explicit",
                overdue: false,
                progress: .init(done: 1, total: 2),
                milestones: [
                    .init(id: "m-3", title: "前半", targetDate: "2026-12-10", done: true, overdue: false),
                    .init(id: "m-4", title: "後半", targetDate: "2026-12-18", done: false, overdue: false),
                ]
            ),
            LAATodayGoal(
                id: "g-mid",
                title: "半年先の目標",
                successCriteria: "条件",
                targetDate: "2027-06-30",
                status: .adopted,
                horizon: .mid,
                horizonSource: "derived"
            ),
            LAATodayGoal(
                id: "g-long",
                title: "3年先の目標",
                successCriteria: "条件",
                targetDate: "2029-12-01",
                status: .draft,
                horizon: .long,
                horizonSource: "derived"
            ),
            LAATodayGoal(
                id: "g-anytime",
                title: "期限未設定の目標",
                successCriteria: "条件",
                targetDate: nil,
                status: .adopted,
                horizon: .long,
                horizonSource: "derived"
            ),
            LAATodayGoal(
                id: "g-done",
                title: "達成済みの目標",
                successCriteria: "条件",
                targetDate: "2026-11-01",
                status: .completed,
                horizon: .short,
                horizonSource: "derived"
            ),
        ]

        let result = LAATodayGoalsTimelineLayout.layout(
            today: "2026-12-07",
            goals: goals.map(\.timelineInput),
            metrics: .phone
        )

        XCTAssertEqual(result.overdue.map(\.id), ["g-overdue"])
        XCTAssertEqual(result.overdue.first?.nextMilestone?.isOverdue, true)
        XCTAssertEqual(result.anytime.map(\.id), ["g-anytime"])
        XCTAssertEqual(result.done.map(\.id), ["g-done"])
        XCTAssertEqual(result.orderedGoalIDs, ["g-overdue", "g-short", "g-mid", "g-long", "g-anytime", "g-done"])

        let shortGoal = result.bands.first { $0.band == .short }?.rows.compactMap { item -> LAATodayGoalsTimelineLayout.GoalRow? in
            if case .goal(let row) = item { return row }
            return nil
        }.first
        XCTAssertEqual(shortGoal?.id, "g-short")
        XCTAssertEqual(shortGoal?.explicitHorizonTag, .long)
        XCTAssertEqual(shortGoal?.milestoneNodes.count, 2)
        XCTAssertEqual(shortGoal?.nextMilestone?.id, "m-4")
    }

    @MainActor func testGoalsAndProposalsSnapshotsAtOwnerSize() throws {
        let day = LAATodayCalendar(eventsForTesting: [])
        let goalsStore = LAATodayGoalsStore()
        goalsStore.setForTesting(
            LAATodayGoalsPayload(
                revision: "rev-snap",
                profitTarget: .init(month: "2026-12", targetYen: 300_000, realizedYen: 128_400, realizedState: "provisional"),
                goals: [
                    LAATodayGoal(
                        id: "g-rev-2026",
                        title: "月次確定粗利 30万円の安定達成",
                        successCriteria: "AI実行費・手数料控除後の事業口座確定粗利で30万円以上を2か月連続達成",
                        targetDate: "2027-01-31",
                        status: .adopted,
                        horizon: .short,
                        horizonSource: "explicit",
                        overdue: false,
                        progress: .init(done: 1, total: 2),
                        milestones: [
                            .init(id: "m-1", title: "Note有料記事3本公開", targetDate: "2026-12-20", done: true, overdue: false),
                            .init(id: "m-2", title: "LP受託の継続案件を2件獲得", targetDate: "2027-01-15", done: false, overdue: false),
                        ]
                    ),
                    LAATodayGoal(
                        id: "g-brand-v6",
                        title: "LaaFloralia ブランド標本と名刺v6確定",
                        successCriteria: "Magnolia標本帳から全社資料と名刺正本を一元参照できる状態",
                        targetDate: "2027-06-30",
                        status: .adopted,
                        horizon: .mid,
                        horizonSource: "derived",
                        overdue: false,
                        milestones: []
                    ),
                ],
                capabilities: .init(writable: true, reason: nil)
            ),
            phase: .loaded
        )

        let proposalBoard = LAAToolProposalBoard()
        proposalBoard.setForTesting([
            LAAToolProposal(
                id: "tpr_snap_01",
                title: "動画書き出し用の軽量ローカルCLI導入",
                targetApp: "business",
                targetAppLabel: "Magnolia",
                tool: .init(name: "MediaTrim CLI", vendor: "Open Source", url: "https://example.com/mediatrim"),
                pricingType: .free,
                cost: nil,
                expectedOutcome: "SNS短尺動画の無音カットを自動化し、編集時間を週2時間短縮します。",
                rationale: "無料かつローカル完結で秘密情報が外部に出ないため安全に導入できます。",
                effort: .small,
                requiresOwnerPurchaseApproval: false
            ),
            LAAToolProposal(
                id: "tpr_snap_02",
                title: "請求・入金照合の自動連携プラン追加",
                targetApp: "business",
                targetAppLabel: "Magnolia",
                tool: .init(name: "InvoiceSync Pro", vendor: "Example Cloud", url: "https://example.com/invoicesync"),
                pricingType: .paid,
                cost: .init(amount: 2980, currency: "JPY", period: "month", taxIncluded: true),
                expectedOutcome: "確定粗利台帳の入金確認を日次自動化し、月次締めの手作業を削減します。",
                rationale: "有料契約のため、費用承認後に本番アカウントを接続します。",
                effort: .medium,
                requiresOwnerPurchaseApproval: true
            ),
        ], phase: .loaded)

        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let previous = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
        let scene = try XCTUnwrap(previous?.windowScene ?? scenes.first)
        let insets = previous?.safeAreaInsets ?? .zero
        let glassTabs = LAATab.destinations.map { LAAGlassTab($0, title: $0.title, icon: $0.icon) }
        let outDir = ProcessInfo.processInfo.environment["LAA_SNAPSHOT_OUT_DIR"]

        let views: [(String, LAATab, AnyView)] = [
            ("today-goals", .today, AnyView(LAATodayView(snapshot: day, section: .goals, goalsSnapshot: goalsStore))),
            ("work-proposals", .work, AnyView(LAAToolProposalBoardView(board: proposalBoard))),
        ]

        for (name, tab, view) in views {
            for style in [UIUserInterfaceStyle.light, .dark] {
                let root = NavigationStack { view }
                    .environment(\.laaTabBarVisible, true)
                    .laaGlassTabBar(glassTabs, selection: .constant(tab), isExpanded: .constant(false),
                                    isHidden: false, app: .owner(version: "")) {
                        EmptyView()
                    }
                    .environmentObject(LAABridgeSession(statusForTesting: .paired))
                    .environment(\.laaDesktop, false)
                    .environment(\.locale, Locale(identifier: "ja_JP"))
                    .preferredColorScheme(style == .dark ? .dark : .light)
                let host = UIHostingController(rootView: root)
                let window = UIWindow(windowScene: scene)
                window.frame = CGRect(x: 0, y: 0, width: 440 + insets.left + insets.right, height: 956)
                window.traitOverrides.horizontalSizeClass = .compact
                window.traitOverrides.userInterfaceStyle = style
                window.rootViewController = host
                window.makeKeyAndVisible()
                defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
                RunLoop.current.run(until: Date().addingTimeInterval(0.3))
                host.view.layoutIfNeeded()
                let format = UIGraphicsImageRendererFormat(); format.scale = 3; format.opaque = true
                let rendered = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                    XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
                }
                let crop = CGRect(x: host.view.safeAreaInsets.left * 3, y: 0, width: 1320, height: 2868)
                let cgImage = try XCTUnwrap(rendered.cgImage?.cropping(to: crop))
                let image = UIImage(cgImage: cgImage, scale: 3, orientation: .up)
                XCTAssertEqual(image.size, CGSize(width: 440, height: 956))
                if let outDir, !outDir.isEmpty, let png = image.pngData() {
                    let styleName = style == .dark ? "dark" : "light"
                    let url = URL(fileURLWithPath: outDir).appendingPathComponent("after-iphone-\(name)-\(styleName).png")
                    try png.write(to: url, options: .atomic)
                }
            }
        }
    }
}
#endif
