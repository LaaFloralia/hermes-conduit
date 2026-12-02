#if LAA_BUILD && DEBUG
import XCTest
@testable import Conduit

/// Verifies All Staff-only follow-up queue gating, Bridge JSON backward
/// compatibility, badge count rules, lock state, and zero-emoji UI labels.
final class LAAAllStaffFollowupTests: XCTestCase {
    func testOnlyAllStaffGroupShowsFollowupQueue() {
        let allStaff = LAAGroup(
            id: LAAGroup.allStaffID,
            kind: .allStaff,
            name: "All Staff",
            members: [LAAGroup.monet, "laa-cto"],
            main: LAAGroup.monet,
            context: "",
            sessionID: "ses-all-staff"
        )
        let routines = LAAGroup(
            id: LAAGroup.routinesID,
            kind: .routines,
            name: "定期実行",
            members: [LAAGroup.monet],
            main: LAAGroup.monet,
            context: "",
            sessionID: "ses-routines"
        )
        let custom = LAAGroup(
            id: "grp-design",
            kind: .custom,
            name: "Design",
            members: [LAAGroup.monet, "laa-cso"],
            main: LAAGroup.monet,
            context: "",
            sessionID: "ses-design"
        )

        XCTAssertTrue(allStaff.isAllStaff)
        XCTAssertFalse(routines.isAllStaff)
        XCTAssertFalse(custom.isAllStaff)
    }

    func testDecodesFullAndLegacyPayloadsWithActiveCounts() throws {
        let json = #"""
        {
          "items": [
            {
              "id": "fup_0123456789ab",
              "title": "Gazania着手の確認",
              "instruction": "基盤整備が終わったらGazaniaを進める",
              "source": "monet",
              "createdAt": "2026-12-02T00:00:00Z",
              "updatedAt": "2026-12-02T00:10:00Z",
              "trigger": {
                "type": "project_requirements_completed",
                "projectId": "prj_000000000001",
                "requirementIds": ["req_000000000001"],
                "conditionText": "基盤整備が完了したら"
              },
              "target": {
                "projectId": "prj_000000000001",
                "requirementId": "req_000000000002",
                "assignTo": "laa-monet"
              },
              "status": "ready",
              "requiresOwnerApproval": true,
              "ownerApprovalBlocked": true,
              "ownerApprovalLockSource": "requirement_lock",
              "ownerApprovalReason": "社長承認後に着手",
              "linkedProjectName": "Gazania Project",
              "linkedRequirementTitle": "Gazania着手"
            },
            {
              "id": "fup_0123456789ac",
              "title": "最小項目"
            },
            {
              "id": "fup_0123456789ad",
              "title": "完了済項目",
              "status": "completed"
            }
          ]
        }
        """#

        let decoded = try JSONDecoder().decode(LAAAllStaffFollowupAPI.ListResponse.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.items.count, 3)
        XCTAssertEqual(LAAAllStaffFollowupAPI.activeCount(in: decoded.items), 2)

        let first = decoded.items[0]
        XCTAssertEqual(first.status, .ready)
        XCTAssertEqual(first.trigger.type, .projectRequirementsCompleted)
        XCTAssertTrue(first.isApprovalLocked)
        XCTAssertEqual(first.linkedContextSummary, "Gazania Project / Gazania着手")

        let legacy = decoded.items[1]
        XCTAssertEqual(legacy.status, .waiting)
        XCTAssertEqual(legacy.trigger.type, .manual)
        XCTAssertFalse(legacy.isApprovalLocked)

        let done = decoded.items[2]
        XCTAssertTrue(done.status.isHistory)
        XCTAssertFalse(done.status.isActive)
    }

    func testCopyAndBadgesContainNoRawEmoji() {
        let texts = [
            LAACopy.AllStaffFollowups.title,
            LAACopy.AllStaffFollowups.buttonLabel,
            LAACopy.AllStaffFollowups.tabActive,
            LAACopy.AllStaffFollowups.tabHistory,
            LAACopy.AllStaffFollowups.runNow,
            LAACopy.AllStaffFollowups.lockBadge,
            LAACopy.AllStaffFollowups.add,
            LAACopy.AllStaffFollowups.edit,
            LAACopy.AllStaffFollowups.cancelItem,
            LAACopy.AllStaffFollowups.deleteItem,
        ] + LAAAllStaffFollowupTriggerType.allCases.map(\.japaneseBadge)
          + LAAAllStaffFollowupStatus.allCases.map(\.japaneseLabel)

        for text in texts {
            XCTAssertFalse(
                text.unicodeScalars.contains { $0.properties.isEmojiPresentation },
                "Raw emoji is forbidden in UI controls: \(text)"
            )
        }
    }

    func testFallbackHandoffMessageIncludesTitleInstructionAndCondition() {
        let item = LAAAllStaffFollowup(
            id: "fup_abcdef012345",
            title: "リリース確認",
            instruction: "Harness最適化の統合後に配信する",
            trigger: .init(type: .sessionCompleted, sessionIds: ["01a23214-8993-8c0d-ba49-5b463827aff1"], conditionText: "01a23214完了後")
        )
        let message = LAAAllStaffFollowupAPI.fallbackHandoffMessage(for: item)
        XCTAssertTrue(message.contains("リリース確認"))
        XCTAssertTrue(message.contains("Harness最適化の統合後に配信する"))
        XCTAssertTrue(message.contains("01a23214完了後"))
    }

    func testDecodesPendingOwnerCompletionSummaryAndConcisePreview() throws {
        let json = #"""
        {
          "items": [
            {
              "id": "fup_999999999991",
              "title": "All StaffのThinking修正",
              "summary": "2時間Thinkingのまま固まるバグ修正",
              "instruction": "再接続後にThinkingが残らないようにする",
              "status": "completed_pending_owner",
              "completionSummary": "切断・再開時にグループ発言者状態を自動クリアし、3端末へ配信済みです。",
              "verifiedArtifacts": ["hermes-conduit@master", "TestFlight"],
              "linkedModel": "gemini-4-neon",
              "linkedEffort": "xhigh"
            },
            {
              "id": "fup_999999999992",
              "title": "Wave 2推進",
              "status": "in_progress",
              "instruction": "残要件を順次完了する"
            }
          ]
        }
        """#
        let decoded = try JSONDecoder().decode(LAAAllStaffFollowupAPI.ListResponse.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.items.count, 2)
        XCTAssertEqual(LAAAllStaffFollowupAPI.activeCount(in: decoded.items), 2)
        XCTAssertEqual(LAAAllStaffFollowupAPI.pendingOwnerCount(in: decoded.items), 1)
        XCTAssertEqual(decoded.items[0].status, .completedPendingOwner)
        XCTAssertEqual(decoded.items[0].concisePreview, "切断・再開時にグループ発言者状態を自動クリアし、3端末へ配信済みです。")
        XCTAssertEqual(decoded.items[0].verifiedArtifacts, ["hermes-conduit@master", "TestFlight"])
        XCTAssertEqual(decoded.items[0].modelEffortLabel, "Gemini 4 Neon · xhigh")
        XCTAssertEqual(decoded.items[1].status, .inProgress)
    }

    func testRotationHandoffHiddenAndLiveSpeakerScopedToSession() {
        XCTAssertTrue(LAAChatVisibility.isInternalText(
            "[Cron job \"Monet｜前の会話からの引継ぎ\" report: shown in the chat, no reply asked for]\n\n前の会話は保管しました。",
            displayKind: "internal_notification"
        ))
        XCTAssertTrue(LAAChatVisibility.isInternalText(
            "[Cron job \"Monet｜会話の切替\" report: shown in the chat, no reply asked for]\n\nこの会話は保管しました。",
            displayKind: "internal_notification"
        ))
        XCTAssertFalse(LAAChatVisibility.isInternalText(
            "前の会話からの引継ぎについて確認しました",
            displayKind: nil
        ))
    }

    @MainActor
    func testGroupStoreLiveSpeakerClearsOnAbandonAndRespectsSessionScope() {
        let store = LAAGroupsStore(defaults: UserDefaults(suiteName: "LAAAllStaffFollowupTests.\(UUID().uuidString)")!)
        store.noteSpeaker("laa-monet", sessionID: "ses-old")
        store.turnStarted(sessionID: "ses-old")
        XCTAssertEqual(store.liveSpeaker(forSessionIDs: ["ses-old"]), "laa-monet")
        XCTAssertNil(store.liveSpeaker(forSessionIDs: ["ses-new"]))
        store.turnAbandoned()
        XCTAssertNil(store.liveSpeaker)
        XCTAssertNil(store.liveTurnStartedAt)
        XCTAssertNil(store.liveSessionID)
    }
}
#endif
