#if LAA_BUILD
import XCTest
@testable import Conduit

final class LAATodayAlignmentTests: XCTestCase {
    func testAllSixCategoriesExposeNaturalJapaneseTitles() {
        XCTAssertEqual(
            LAATodayAlignmentCategory.allCases.map(\.titleJa),
            ["計画", "ルーティン", "目標", "マインド", "原則", "経験"]
        )
        XCTAssertEqual(
            LAATodayAlignmentStatus.allCases.map(\.labelJa),
            ["確定", "草案", "保留", "完了"]
        )
    }

    func testDeepLinkCategoryResolution() {
        XCTAssertEqual(LAATodayAlignmentCategory.category(for: URL(string: "laa://today/plan")), .plan)
        XCTAssertEqual(LAATodayAlignmentCategory.category(for: URL(string: "laa://today/mind")), .mind)
        XCTAssertEqual(LAATodayAlignmentCategory.category(for: URL(string: "laa://today/principle")), .principle)
        XCTAssertEqual(LAATodayAlignmentCategory.category(for: URL(string: "laa://today/experience")), .experience)
        XCTAssertEqual(LAATodayAlignmentCategory.category(for: URL(string: "laa://focus/plan")), .plan)
        XCTAssertEqual(LAATodayAlignmentCategory.category(for: URL(string: "hortensia://focus/mind")), .mind)
        XCTAssertEqual(LAATodayAlignmentCategory.category(for: URL(string: "laa://focus/principle")), .principle)
        XCTAssertEqual(LAATodayAlignmentCategory.category(for: URL(string: "laa://focus/experience")), .experience)
        XCTAssertEqual(
            LAATodayAlignmentCategory.category(for: URL(string: "laa://today/alignment?category=principle")),
            .principle
        )
        XCTAssertEqual(
            LAATodayAlignmentCategory.category(for: URL(string: "laa://focus/alignment?category=principle")),
            .principle
        )
        XCTAssertEqual(
            LAATodayAlignmentCategory.category(for: URL(string: "laa://today/alignment/experience")),
            .experience
        )
        XCTAssertEqual(
            LAATodayAlignmentCategory.category(for: URL(string: "hortensia://focus/align/experience")),
            .experience
        )
        XCTAssertNil(LAATodayAlignmentCategory.category(for: URL(string: "laa://today/schedule")))
        XCTAssertNil(LAATodayAlignmentCategory.category(for: URL(string: "laa://focus/goals")))
        XCTAssertNil(LAATodayAlignmentCategory.category(for: URL(string: "https://focus/mind")))
    }

    func testPayloadDecodingAndChronologicalPlanOrdering() throws {
        let json = """
        {
          "schema": "laa.owner-alignment.v1",
          "revision": "aln_1234567890abcdef",
          "updatedAt": "2026-12-17T11:40:00Z",
          "today": "2026-12-17",
          "capabilities": { "writable": true, "brainSync": true },
          "summary": { "total": 4, "adopted": 2, "draft": 1, "completed": 1 },
          "categories": [
            {
              "id": "plan",
              "titleJa": "計画",
              "subtitleJa": "時系列で進めるやること",
              "shortEn": "Plan",
              "notePath": "Personal/計画.md",
              "noteStatus": "draft",
              "lastConfirmedAt": "2026-12-17",
              "counts": { "total": 3, "adopted": 2, "draft": 0, "paused": 0, "completed": 1 }
            }
          ],
          "items": [
            {
              "id": "aln_plan_done",
              "category": "plan",
              "titleJa": "旧Brain退避",
              "bodyJa": "スナップショット完了",
              "status": "completed",
              "statusLabelJa": "完了",
              "targetDate": "2026-12-17",
              "timeframeJa": "2026年12月",
              "order": 10,
              "origin": "alignment",
              "editable": true,
              "overdue": false
            },
            {
              "id": "aln_plan_feb",
              "category": "plan",
              "titleJa": "法人口座開設",
              "bodyJa": "登記後に申請する",
              "summaryEn": "Open corporate bank account",
              "status": "adopted",
              "statusLabelJa": "確定",
              "targetDate": "2027-02-15",
              "timeframeJa": "2027年2月",
              "order": 20,
              "origin": "alignment",
              "editable": true,
              "overdue": false
            },
            {
              "id": "aln_plan_dec",
              "category": "plan",
              "titleJa": "定款確定",
              "bodyJa": "法人形態と設立日を確定",
              "status": "adopted",
              "statusLabelJa": "確定",
              "targetDate": "2026-12-25",
              "timeframeJa": "2026年12月",
              "order": 30,
              "origin": "alignment",
              "editable": true,
              "overdue": false
            },
            {
              "id": "aln_unknown_cat",
              "category": "future_category",
              "titleJa": "未知カテゴリ",
              "bodyJa": "非表示",
              "status": "adopted",
              "statusLabelJa": "確定",
              "order": 10,
              "origin": "alignment",
              "editable": true,
              "overdue": false
            }
          ]
        }
        """
        let payload = try JSONDecoder().decode(LAATodayAlignmentPayload.self, from: Data(json.utf8))
        XCTAssertEqual(payload.schema, "laa.owner-alignment.v1")
        XCTAssertEqual(payload.categories.first?.titleJa, "計画")

        let sortedPlans = LAATodayAlignmentCopy.sortedItems(payload.items, for: .plan)
        XCTAssertEqual(sortedPlans.map(\.id), ["aln_plan_dec", "aln_plan_feb", "aln_plan_done"])
        XCTAssertFalse(payload.items.last!.isVisible)
    }

    func testDraftValidationAndJSONEncoding() throws {
        var draft = LAATodayAlignmentDraft(category: .plan)
        XCTAssertFalse(draft.isValid)
        draft.titleJa = "時系列テスト"
        draft.targetDate = "not-a-date"
        XCTAssertFalse(draft.isValid)
        draft.targetDate = "2026-12-31"
        draft.timeframeJa = "2026年12月"
        draft.summaryEn = "Chronological test step"
        XCTAssertTrue(draft.isValid)

        let data = try LAATodayAlignmentStore.encodeCreateBody(draft, baseRevision: "aln_rev1")
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(obj["category"] as? String, "plan")
        XCTAssertEqual(obj["titleJa"] as? String, "時系列テスト")
        XCTAssertEqual(obj["bodyJa"] as? String, "時系列テスト")
        XCTAssertEqual(obj["targetDate"] as? String, "2026-12-31")
        XCTAssertEqual(obj["summaryEn"] as? String, "Chronological test step")
        XCTAssertEqual(obj["baseRevision"] as? String, "aln_rev1")

        XCTAssertTrue(LAATodayAlignmentItem.validID("aln_plan_12345abcde"))
        XCTAssertTrue(LAATodayAlignmentItem.validID("draft_mind_0123456789"))
        XCTAssertFalse(LAATodayAlignmentItem.validID("../etc/passwd"))
        XCTAssertFalse(LAATodayAlignmentItem.validID(""))
    }
}
#endif
