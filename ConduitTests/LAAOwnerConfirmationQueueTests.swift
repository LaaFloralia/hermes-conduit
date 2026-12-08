#if LAA_BUILD && DEBUG
import XCTest
@testable import Conduit

/// All Staff bottom-bar presence dots (`依頼一覧` / `送信予約`) and decision `relatedFollowups`.
/// The redundant `社長確認` bottom-bar button was removed (owner, 2026-12-08):
/// owner decisions stay on Decision Board, while approval-locked active followups
/// (`着手承認`) stay visible, badged, and actionable inside `依頼一覧`.
final class LAAOwnerConfirmationQueueTests: XCTestCase {
    private func followup(
        _ id: String,
        status: LAAAllStaffFollowupStatus,
        updatedAt: String = "2026-12-06T09:00:00Z",
        locked: Bool = false,
        blocked: Bool = false,
        completionDelivery: String? = nil,
        attentionLevel: String? = nil,
        needsOwnerAttention: Bool? = nil
    ) -> LAAAllStaffFollowup {
        LAAAllStaffFollowup(
            id: id,
            title: "依頼 \(id)",
            instruction: "作業",
            updatedAt: updatedAt,
            status: status,
            requiresOwnerApproval: locked,
            ownerApprovalBlocked: blocked,
            completionDelivery: completionDelivery,
            attentionLevel: attentionLevel,
            needsOwnerAttention: needsOwnerAttention
        )
    }

    // MARK: - relatedFollowups

    func testRelatedFollowupsDecodedWhenPresent() throws {
        let json = #"""
        {"kind":"board","id":"dec_0123456789abcdef","title":"配色の決定","summary":"A/B",
         "category":"owner",
         "relatedFollowups":[
           {"id":"fup_111111111111","title":"【All Staff】 LP改修","status":"ready"},
           {"id":"fup_222222222222","title":"配信準備","status":"waiting"},
           {"id":"fup_333333333333","title":"三件目"}
         ]}
        """#
        let item = try JSONDecoder().decode(LAADecision.self, from: Data(json.utf8))
        XCTAssertEqual(item.relatedFollowups.map(\.id), ["fup_111111111111", "fup_222222222222", "fup_333333333333"])
        XCTAssertEqual(item.relatedFollowups[0].status, "ready")
        XCTAssertNil(item.relatedFollowups[2].status)
    }

    func testRelatedFollowupsAbsentOnOlderBridgeIsEmpty() throws {
        let json = #"{"kind":"board","id":"dec_0123456789abcdef","title":"配色の決定","summary":"A/B","category":"owner"}"#
        let item = try JSONDecoder().decode(LAADecision.self, from: Data(json.utf8))
        XCTAssertTrue(item.relatedFollowups.isEmpty)
        XCTAssertTrue(item.needsOwner)
    }

    func testRelatedFollowupsMalformedDoesNotDropTheDecision() throws {
        let json = #"{"kind":"board","id":"dec_0123456789abcdef","title":"配色の決定","category":"owner","relatedFollowups":"bad"}"#
        let item = try JSONDecoder().decode(LAADecision.self, from: Data(json.utf8))
        XCTAssertTrue(item.relatedFollowups.isEmpty)
    }

    // MARK: - Composer dots

    func testComposerDotTruthTable() {
        let inProgress = followup("fup_p", status: .inProgress)
        let waiting = followup("fup_w", status: .waiting)
        let pendingOwner = followup("fup_o", status: .completedPendingOwner, completionDelivery: "quiet", attentionLevel: "none")
        let locked = followup("fup_l", status: .ready, locked: true)
        let lockedDone = followup("fup_ld", status: .completed, locked: true)
        let lockedCancelled = followup("fup_lc", status: .cancelled, locked: true)

        // 依頼一覧: unconfirmed completion reports OR active approval-locked followups,
        // never ordinary unlocked in-progress/waiting work or closed locked items.
        XCTAssertFalse(LAAAllStaffComposerBadges.followupDot(items: []))
        XCTAssertFalse(LAAAllStaffComposerBadges.followupDot(items: [inProgress, waiting]))
        XCTAssertFalse(LAAAllStaffComposerBadges.followupDot(items: [lockedDone, lockedCancelled]))
        XCTAssertTrue(LAAAllStaffComposerBadges.followupDot(items: [pendingOwner]))
        XCTAssertTrue(LAAAllStaffComposerBadges.followupDot(items: [inProgress, pendingOwner]))
        XCTAssertTrue(LAAAllStaffComposerBadges.followupDot(items: [inProgress, locked]))

        // 送信予約: at least one queued stock item.
        XCTAssertFalse(LAAAllStaffComposerBadges.stockDot(items: []))
        XCTAssertFalse(LAAAllStaffComposerBadges.stockDot(items: [stockItem("s1", state: .dispatching)]))
        XCTAssertTrue(LAAAllStaffComposerBadges.stockDot(items: [stockItem("s1", state: .dispatching), stockItem("s2", state: .queued)]))
    }

    func testDotClearsOnceItemsResolve() {
        var approved = followup("fup_l", status: .ready, locked: true)
        XCTAssertTrue(LAAAllStaffComposerBadges.followupDot(items: [approved]))
        approved.status = .triggered
        approved.requiresOwnerApproval = false
        XCTAssertFalse(LAAAllStaffComposerBadges.followupDot(items: [approved]))

        var confirmed = followup("fup_c", status: .completedPendingOwner)
        XCTAssertTrue(LAAAllStaffComposerBadges.followupDot(items: [confirmed]))
        confirmed.status = .completed
        XCTAssertFalse(LAAAllStaffComposerBadges.followupDot(items: [confirmed]))
    }

    private func stockItem(_ id: String, state: LAAGroupStockItem.State) -> LAAGroupStockItem {
        LAAGroupStockItem(id: id, clientItemID: "c-\(id)", text: "本文", laaAddressee: "laa-monet",
                          createdAt: Date(timeIntervalSince1970: 1_800_000_000), state: state, attempts: 0)
    }
}
#endif
