#if LAA_BUILD
import XCTest
@testable import Conduit

final class LAAToolProposalBoardTests: XCTestCase {
    func testFailClosedNeedsPurchaseConfirmationTruthTable() throws {
        let free = LAAToolProposal(
            id: "tpr_0000000000000001",
            title: "無料ツール",
            tool: .init(name: "FreeCLI", vendor: nil, url: "https://example.com"),
            pricingType: .free,
            cost: nil,
            requiresOwnerPurchaseApproval: false
        )
        XCTAssertFalse(free.needsPurchaseConfirmation)
        XCTAssertEqual(free.approvalDialogMode, .freeImmediate)

        let paidCost = LAAToolProposal.Cost(amount: 2980, currency: "JPY", period: "month", taxIncluded: true)
        let paid = LAAToolProposal(
            id: "tpr_0000000000000002",
            title: "有料ツール",
            tool: .init(name: "ProTool", vendor: "Vendor", url: "https://example.com"),
            pricingType: .paid,
            cost: paidCost,
            requiresOwnerPurchaseApproval: true
        )
        XCTAssertTrue(paid.needsPurchaseConfirmation)
        XCTAssertEqual(paid.approvalDialogMode, .paidWithCost(paidCost))

        let freemium = LAAToolProposal(
            id: "tpr_0000000000000003",
            title: "フリーミアム",
            tool: .init(name: "FlexTool", vendor: nil, url: nil),
            pricingType: .freemium,
            cost: paidCost,
            requiresOwnerPurchaseApproval: true
        )
        XCTAssertTrue(freemium.needsPurchaseConfirmation)
        XCTAssertEqual(freemium.approvalDialogMode, .freemiumOrUsageWithCost(paidCost))

        let nonFreeNoCost = LAAToolProposal(
            id: "tpr_0000000000000004",
            title: "金額未定",
            tool: .init(name: "UsageAPI", vendor: nil, url: nil),
            pricingType: .usage,
            cost: nil,
            requiresOwnerPurchaseApproval: true
        )
        XCTAssertTrue(nonFreeNoCost.needsPurchaseConfirmation)
        XCTAssertEqual(nonFreeNoCost.approvalDialogMode, .nonFreeWithoutCost)

        // Unknown pricingType from newer Bridge fails closed as needing purchase confirmation
        let unknownJSON = """
        {
          "id": "tpr_0000000000000005",
          "status": "open",
          "title": "未知課金モデル",
          "targetApp": "business",
          "targetAppLabel": "Magnolia",
          "tool": { "name": "NewPricing" },
          "pricingType": "enterprise_custom",
          "requiresOwnerPurchaseApproval": false,
          "expectedOutcome": "効果",
          "rationale": "理由"
        }
        """
        let unknown = try JSONDecoder().decode(LAAToolProposal.self, from: Data(unknownJSON.utf8))
        XCTAssertNil(unknown.pricingType)
        XCTAssertTrue(unknown.needsPurchaseConfirmation)
        XCTAssertEqual(unknown.approvalDialogMode, .nonFreeWithoutCost)
    }

    func testAdoptRequestBodiesMatchPaidBoundaryContract() throws {
        let free = LAAToolProposal(
            id: "tpr_0000000000000010",
            title: "無料",
            tool: .init(name: "FreeTool", vendor: nil, url: nil),
            pricingType: .free,
            cost: nil,
            requiresOwnerPurchaseApproval: false
        )
        XCTAssertEqual(String(data: try LAAToolProposal.adoptRequestBody(for: free, purchaseApproved: false), encoding: .utf8), "{}")

        let cost = LAAToolProposal.Cost(amount: 1500, currency: "JPY", period: "month")
        let paid = LAAToolProposal(
            id: "tpr_0000000000000011",
            title: "有料",
            tool: .init(name: "PaidTool", vendor: nil, url: nil),
            pricingType: .paid,
            cost: cost,
            requiresOwnerPurchaseApproval: true
        )
        let approvedData = try LAAToolProposal.adoptRequestBody(for: paid, purchaseApproved: true)
        let approvedObj = try XCTUnwrap(JSONSerialization.jsonObject(with: approvedData) as? [String: Any])
        XCTAssertEqual(approvedObj["purchaseApproved"] as? Bool, true)
        let approvedCost = try XCTUnwrap(approvedObj["approvedCost"] as? [String: Any])
        XCTAssertEqual(approvedCost["amount"] as? Double, 1500)
        XCTAssertEqual(approvedCost["currency"] as? String, "JPY")
        XCTAssertEqual(approvedCost["period"] as? String, "month")

        let unapprovedData = try LAAToolProposal.adoptRequestBody(for: paid, purchaseApproved: false)
        let unapprovedObj = try XCTUnwrap(JSONSerialization.jsonObject(with: unapprovedData) as? [String: Any])
        XCTAssertEqual(unapprovedObj["purchaseApproved"] as? Bool, false)
        XCTAssertNil(unapprovedObj["approvedCost"])
    }

    @MainActor func testOptimisticDismissAndRestorePreservesOrder() {
        let board = LAAToolProposalBoard()
        let p1 = LAAToolProposal(id: "tpr_0000000000000021", status: .open, title: "古", tool: .init(name: "A", vendor: nil, url: nil), createdAt: "2026-12-01T00:00:00Z")
        let p2 = LAAToolProposal(id: "tpr_0000000000000022", status: .open, title: "新", tool: .init(name: "B", vendor: nil, url: nil), createdAt: "2026-12-05T00:00:00Z")
        board.setForTesting([p1, p2])
        XCTAssertEqual(board.items.map(\.id), [p2.id, p1.id])
        XCTAssertEqual(board.openCount, 2)

        let snap = board.dismissLocallyForTesting(p2.id)
        XCTAssertEqual(board.items.map(\.id), [p1.id])
        XCTAssertEqual(board.openCount, 1)

        board.refuseDismissForTesting(p2.id, snapshot: snap)
        XCTAssertEqual(board.items.map(\.id), [p2.id, p1.id])
    }

    @MainActor func testProposalDeepLinkParsing() {
        let req = LAAWorkLinkRequest.shared
        let saved = req.url
        defer { req.url = saved }

        req.url = URL(string: "laa://work/decisions/proposals")
        XCTAssertTrue(req.decisionsLink)
        XCTAssertTrue(req.proposalsLink)
        XCTAssertNil(req.proposalTarget)
        XCTAssertNil(req.decisionTarget)

        req.url = URL(string: "laa://work/decisions/proposals/tpr_0123456789abcdef")
        XCTAssertTrue(req.proposalsLink)
        XCTAssertEqual(req.proposalTarget, "tpr_0123456789abcdef")
        XCTAssertNil(req.decisionTarget)

        req.url = URL(string: "laa://work/decisions/proposals/invalid")
        XCTAssertTrue(req.proposalsLink)
        XCTAssertNil(req.proposalTarget)
    }

    func testBoardReadsAlwaysIncludeProposalsOnDecisionsPages() {
        XCTAssertEqual(LAAWorkHub.DecisionSection.allCases.map(\.title), ["Decisions", "Proposals"])
        XCTAssertEqual(LAAWorkHub.DecisionSection.decisions.title(decisions: 2), "Decisions 2")
        XCTAssertEqual(LAAWorkHub.DecisionSection.proposals.title(decisions: 2, proposals: 3), "Proposals 3")
        XCTAssertEqual(LAAWorkHub.DecisionSection.proposals.title(decisions: 2, proposals: 0), "Proposals")
        XCTAssertEqual(LAAWorkHub.boardReads(section: .decisions, page: .decisions).proposals, true)
        XCTAssertEqual(LAAWorkHub.boardReads(section: .decisions, page: .proposals).proposals, true)
        XCTAssertEqual(LAAWorkHub.boardReads(section: .projects, page: .proposals).proposals, false)
    }

    @MainActor func testProposalCardMappingAndRefDecoding() throws {
        let json = """
        {
          "id": "tpr_0000000000000008",
          "ref": "T08",
          "status": "open",
          "title": "画面撮影の差分比較",
          "targetApp": "hortensia",
          "targetAppLabel": "Hortensia",
          "tool": { "name": "DiffSnap" },
          "pricingType": "paid",
          "cost": { "amount": 1200, "currency": "JPY", "period": "month" },
          "expectedOutcome": "見比べ時間を短縮できます。",
          "rationale": "根拠",
          "requiresOwnerPurchaseApproval": true,
          "deferUntil": "2026-12-20"
        }
        """
        let paid = try JSONDecoder().decode(LAAToolProposal.self, from: Data(json.utf8))
        XCTAssertEqual(paid.ref, "T08")
        XCTAssertEqual(LAAToolProposalCopy.cardCostText(paid), "月額 ¥1,200")
        XCTAssertEqual(LAAToolProposalBoardView.cardMarkShape(paid), .solidSquare)
        XCTAssertEqual(LAAToolProposalBoardView.cardTitleWeight(paid), .strong)
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-06T00:00:00Z"))
        XCTAssertEqual(LAAToolProposalBoardView.cardTrailingStatus(paid, now: now), .init(kind: .plain, text: "12月20日まで"))

        let deferred = LAAToolProposal(
            id: "tpr_0000000000000007", status: .deferred, title: "保留中",
            tool: .init(name: "FreeCLI", vendor: nil, url: nil), pricingType: .free
        )
        XCTAssertEqual(LAAToolProposalCopy.cardCostText(deferred), "無料")
        XCTAssertEqual(LAAToolProposalBoardView.cardMarkShape(deferred), .hollowSquare)
        XCTAssertEqual(LAAToolProposalBoardView.cardTitleWeight(deferred), .medium)

        let adopted = LAAToolProposal(
            id: "tpr_0000000000000006", status: .adopted, title: "採用済み",
            tool: .init(name: "Adopted", vendor: nil, url: nil), pricingType: .free
        )
        XCTAssertEqual(LAAToolProposalBoardView.cardMarkShape(adopted), .solidCircle)
        XCTAssertEqual(LAAToolProposalBoardView.cardTitleWeight(adopted), .regular)
        XCTAssertEqual(LAAToolProposalBoardView.cardTrailingStatus(adopted, now: now), .init(kind: .settled, text: "Adopted"))
    }
}
#endif
