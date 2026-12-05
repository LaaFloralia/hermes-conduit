#if LAA_BUILD && DEBUG
import XCTest
@testable import Conduit

/// 社長確認 holds only work stopped on the owner: unanswered owner decisions and
/// approval-locked active requests. Completion confirmation stays in 依頼一覧
/// (owner, 2026-12-06). Also covers the composer dot truth table and the
/// decision's optional `relatedFollowups`.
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

    private func decision(_ id: String, category: String?, answered: Bool = false) -> LAADecision {
        LAADecision(
            id: id,
            title: "判断 \(id)",
            summary: "要点",
            answer: answered ? .init(optionIndex: 0, label: "A", note: nil, answeredAt: "2026-12-06T08:00:00Z") : nil,
            category: category
        )
    }

    // MARK: - Followups

    func testCompletionPendingOwnerNeverEntersWhateverItsAttention() {
        let quiet = followup("fup_q", status: .completedPendingOwner, completionDelivery: "quiet", attentionLevel: "none")
        let loud = followup("fup_l", status: .completedPendingOwner, completionDelivery: "excerpt",
                            attentionLevel: "none", needsOwnerAttention: true)
        let needsOwner = followup("fup_n", status: .completedPendingOwner, attentionLevel: "needs_owner")
        let residual = followup("fup_r", status: .completedPendingOwner, attentionLevel: "residual")
        let deliverable = followup("fup_d", status: .completedPendingOwner, attentionLevel: "deliverable")
        // Even an approval lock left on a completed report does not bring it here.
        let lockedDone = followup("fup_x", status: .completedPendingOwner, locked: true, blocked: true)
        let all = [quiet, loud, needsOwner, residual, deliverable, lockedDone]

        XCTAssertTrue(LAAOwnerConfirmationQueue.pendingFollowups(in: all).isEmpty)
        XCTAssertTrue(LAAOwnerConfirmationQueue.items(decisions: [], followups: all).isEmpty)
    }

    func testActiveApprovalLockedIncludedNewestFirstThenID() {
        let older = followup("fup_a", status: .ready, updatedAt: "2026-12-06T08:00:00Z", locked: true)
        let newer = followup("fup_b", status: .waiting, updatedAt: "2026-12-06T10:00:00Z", blocked: true)
        let tieB = followup("fup_d", status: .inProgress, updatedAt: "2026-12-06T09:00:00Z", locked: true)
        let tieA = followup("fup_c", status: .triggered, updatedAt: "2026-12-06T09:00:00Z", locked: true)
        let unlocked = followup("fup_e", status: .inProgress)

        XCTAssertEqual(
            LAAOwnerConfirmationQueue.pendingFollowups(in: [older, tieB, unlocked, newer, tieA]).map(\.id),
            ["fup_b", "fup_c", "fup_d", "fup_a"]
        )
    }

    func testInactiveAndCancelledExcluded() {
        let done = followup("fup_done", status: .completed, locked: true)
        let cancelled = followup("fup_cxl", status: .cancelled, locked: true, blocked: true)
        let unknown = followup("fup_unk", status: .unknown, locked: true)
        XCTAssertTrue(LAAOwnerConfirmationQueue.pendingFollowups(in: [done, cancelled, unknown]).isEmpty)
    }

    // MARK: - Decisions

    func testNeedsOwnerDecisionsIncludedAndMonetQueueExcluded() {
        let owner = decision("dec_owner", category: "owner")
        let uncategorized = decision("dec_none", category: nil)
        let delegable = decision("dec_deleg", category: "delegable")
        let unmarked = decision("dec_unmark", category: "unmarked")
        let answered = decision("dec_done", category: "owner", answered: true)
        let locked = followup("fup_lock", status: .ready, locked: true)
        let done = followup("fup_done", status: .completedPendingOwner, attentionLevel: "deliverable")

        let queue = LAAOwnerConfirmationQueue.items(
            decisions: [owner, delegable, uncategorized, unmarked, answered],
            followups: [done, locked]
        )
        XCTAssertEqual(queue.map(\.id), ["decision:dec_owner", "decision:dec_none", "followup:fup_lock"])
        XCTAssertEqual(queue.last?.sourceBadge, LAACopy.OwnerConfirmation.sourceApprovalLock)
    }

    func testNextIDUnchanged() {
        let queue: [LAAOwnerConfirmationItem] = [
            .decision(decision("dec_1", category: "owner")),
            .followup(followup("fup_2", status: .ready, locked: true)),
            .followup(followup("fup_3", status: .ready, locked: true)),
        ]
        XCTAssertEqual(LAAOwnerConfirmationQueue.nextID(after: "decision:dec_1", in: queue), "followup:fup_2")
        XCTAssertEqual(LAAOwnerConfirmationQueue.nextID(after: "followup:fup_3", in: queue), "followup:fup_2")
        XCTAssertEqual(LAAOwnerConfirmationQueue.nextID(after: "missing", in: queue), "decision:dec_1")
        XCTAssertNil(LAAOwnerConfirmationQueue.nextID(after: "decision:dec_1", in: [queue[0]]))
        XCTAssertNil(LAAOwnerConfirmationQueue.nextID(after: "missing", in: []))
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

        let titles = LAAOwnerConfirmationQueue.relatedTitles(for: item)
        XCTAssertEqual(titles.count, 2, "The card shows at most two titles")
        XCTAssertEqual(titles[0], LAAAllStaffFollowupPresentation.cleanTitle("【All Staff】 LP改修"))
        XCTAssertEqual(titles[1], LAAAllStaffFollowupPresentation.cleanTitle("配信準備"))
    }

    func testRelatedFollowupsAbsentOnOlderBridgeIsEmpty() throws {
        let json = #"{"kind":"board","id":"dec_0123456789abcdef","title":"配色の決定","summary":"A/B","category":"owner"}"#
        let item = try JSONDecoder().decode(LAADecision.self, from: Data(json.utf8))
        XCTAssertTrue(item.relatedFollowups.isEmpty)
        XCTAssertTrue(LAAOwnerConfirmationQueue.relatedTitles(for: item).isEmpty)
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

        // 依頼一覧: only an unconfirmed completion report, never in-progress alone.
        XCTAssertFalse(LAAAllStaffComposerBadges.followupDot(items: []))
        XCTAssertFalse(LAAAllStaffComposerBadges.followupDot(items: [inProgress, waiting, locked]))
        XCTAssertTrue(LAAAllStaffComposerBadges.followupDot(items: [pendingOwner]))
        XCTAssertTrue(LAAAllStaffComposerBadges.followupDot(items: [inProgress, pendingOwner]))

        // 社長確認: the queue is non-empty.
        XCTAssertFalse(LAAAllStaffComposerBadges.ownerConfirmDot(decisions: [], followups: []))
        XCTAssertFalse(LAAAllStaffComposerBadges.ownerConfirmDot(
            decisions: [decision("dec_d", category: "delegable")],
            followups: [pendingOwner, inProgress]
        ))
        XCTAssertTrue(LAAAllStaffComposerBadges.ownerConfirmDot(decisions: [decision("dec_o", category: "owner")], followups: []))
        XCTAssertTrue(LAAAllStaffComposerBadges.ownerConfirmDot(decisions: [], followups: [locked]))

        // 送信予約: at least one queued stock item.
        XCTAssertFalse(LAAAllStaffComposerBadges.stockDot(items: []))
        XCTAssertFalse(LAAAllStaffComposerBadges.stockDot(items: [stockItem("s1", state: .dispatching)]))
        XCTAssertTrue(LAAAllStaffComposerBadges.stockDot(items: [stockItem("s1", state: .dispatching), stockItem("s2", state: .queued)]))
    }

    func testDotClearsOnceTheLastItemIsAnswered() {
        let open = decision("dec_o", category: "owner")
        let answered = decision("dec_o", category: "owner", answered: true)
        XCTAssertTrue(LAAAllStaffComposerBadges.ownerConfirmDot(decisions: [open], followups: []))
        XCTAssertFalse(LAAAllStaffComposerBadges.ownerConfirmDot(decisions: [answered], followups: []))

        var approved = followup("fup_l", status: .ready, locked: true)
        XCTAssertTrue(LAAAllStaffComposerBadges.ownerConfirmDot(decisions: [], followups: [approved]))
        approved.status = .triggered
        approved.requiresOwnerApproval = false
        XCTAssertFalse(LAAAllStaffComposerBadges.ownerConfirmDot(decisions: [], followups: [approved]))

        var confirmed = followup("fup_c", status: .completedPendingOwner)
        XCTAssertTrue(LAAAllStaffComposerBadges.followupDot(items: [confirmed]))
        confirmed.status = .completed
        XCTAssertFalse(LAAAllStaffComposerBadges.followupDot(items: [confirmed]))
    }

    func testOwnerConfirmCopy() {
        XCTAssertEqual(LAACopy.OwnerConfirmation.buttonHint, "社長の判断・承認待ちで止まっている依頼を確認します")
        XCTAssertEqual(LAACopy.OwnerConfirmation.emptyNote, "社長の判断待ちで止まっている依頼はありません。完了の確認は依頼一覧で行います。")
        XCTAssertEqual(LAACopy.OwnerConfirmation.badgeValue(0), "確認待ちなし")
        XCTAssertEqual(LAACopy.OwnerConfirmation.badgeValue(3), "社長確認待ち3件")
    }

    private func stockItem(_ id: String, state: LAAGroupStockItem.State) -> LAAGroupStockItem {
        LAAGroupStockItem(id: id, clientItemID: "c-\(id)", text: "本文", laaAddressee: "laa-monet",
                          createdAt: Date(timeIntervalSince1970: 1_800_000_000), state: state, attempts: 0)
    }
}
#endif
