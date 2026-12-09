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
            LAACopy.AllStaffFollowups.pendingAttentionSection,
            LAACopy.AllStaffFollowups.pendingQuietSection,
            LAACopy.AllStaffFollowups.quietCompletedNote,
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

    func testPresentationStripsBoilerplateAndRawHashesAndGroupsDeliverables() {
        let item = LAAAllStaffFollowup(
            id: "fup_112233445566",
            title: "Wave 2A：Hortensia Doc画面改修（req_37b0e2b4109f）",
            summary: "Doc画面の構成と編集操作を刷新",
            instruction: "社長指摘（2026-12-04）：Doc画面を直す",
            status: .completedPendingOwner,
            linkedModel: "gemini-4-neon",
            linkedEffort: "xhigh",
            completionSummary: "「統括｜Iris・Brain・HQ強化」の成果物を実物確認しました。5リポジトリ(hq@1484e072,dev@8b35673d,Brain@3089ae3)同期・Brain提案書実在を確認。",
            verifiedArtifacts: [
                "hermes-conduit:9f3d18146d3593cf2ec2f62b81470b6ba96675da",
                "hq@1484e072",
                "testflight:2612040340:f335519c-c259-47d1-ad2e-66e646b3df8a",
                "mac:2612040340:cdhash=9bbbaa66a1f07019a2f131a15eadf6aa23d8409b",
                "hortensia://drive/open?id=abc123",
            ]
        )

        XCTAssertEqual(item.displayTitle, "Wave 2A：Hortensia Doc画面改修")
        XCTAssertFalse(item.concisePreview.contains("成果物を実物確認しました"))
        XCTAssertFalse(item.concisePreview.contains("1484e072"))
        XCTAssertFalse(item.modelEffortLabel?.contains("Optional(") ?? true)
        XCTAssertTrue(item.canOwnerClose)

        let deliverables = item.humanDeliverables
        XCTAssertTrue(deliverables.contains { $0.kind == .link && $0.url?.absoluteString == "hortensia://drive/open?id=abc123" })
        XCTAssertTrue(deliverables.contains { $0.kind == .release && $0.title.contains("TestFlight") && ($0.detail?.contains("2612040340") ?? false) })
        XCTAssertTrue(deliverables.contains { $0.kind == .release && $0.title.contains("Mac") && ($0.detail?.contains("2612040340") ?? false) })
        // Multiple repo@SHA entries collapse into a single readable code update entry
        let codeDeliverables = deliverables.filter { $0.kind == .code }
        XCTAssertEqual(codeDeliverables.count, 1)
        XCTAssertTrue(codeDeliverables[0].detail?.contains("Hortensia") ?? false)
        XCTAssertFalse(codeDeliverables[0].detail?.contains("9f3d1814") ?? true)
    }

    func testPresentationPrefersJapaneseSummaryOverLongEnglishTicketAndSupportsDirectCloseOnInProgress() {
        let englishCompleted = LAAAllStaffFollowup(
            id: "fup_223344556677",
            title: "Gazania全面改修",
            summary: "AI自動売買を維持しつつTradingView級の裁量分析UIへ刷新",
            instruction: "Run full Gazania overhaul...",
            status: .completedPendingOwner,
            completionSummary: "Completed Gazania full design and UI overhaul across macOS and iOS with TradingView-grade charts and zero regressions across 84 unit tests.",
            verifiedArtifacts: []
        )
        XCTAssertEqual(englishCompleted.concisePreview, "AI自動売買を維持しつつTradingView級の裁量分析UIへ刷新")
        XCTAssertFalse(englishCompleted.humanDeliverables.isEmpty)

        let active = LAAAllStaffFollowup(
            id: "fup_334455667788",
            title: "進行中の依頼",
            summary: "UI刷新を実装中",
            instruction: "UI刷新を進める",
            status: .inProgress
        )
        XCTAssertTrue(active.canOwnerClose)

        let closed = LAAAllStaffFollowup(
            id: "fup_445566778899",
            title: "完了済みの依頼",
            instruction: "完了済み",
            status: .completed
        )
        XCTAssertFalse(closed.canOwnerClose)
    }

    /// T33: Optional report-debt, awaiting-answer, promise, work, and counts fields decode
    /// without adding new status enum values so shipped builds stay 100% compatible.
    func testDecodesReportDebtAndAwaitingAnswerOptionalFields() throws {
        let json = #"""
        {
          "items": [
            {
              "id": "fup_aaaa11112222",
              "kind": "question",
              "reportState": "awaiting_answer",
              "title": "今のビルド番号いくつ？",
              "instruction": "今のビルド番号いくつ？",
              "status": "in_progress",
              "ownerReply": null,
              "pendingReport": null,
              "promise": null,
              "work": { "state": "none", "verdict": null, "at": null, "eventId": null, "sessionId": null }
            },
            {
              "id": "fup_bbbb33334444",
              "kind": "promise",
              "reportState": "awaiting_answer",
              "title": "確認して報告します",
              "instruction": "メモリ使用量を確認して報告します。",
              "status": "in_progress",
              "promise": { "replyUid": "000000000000000000000000000000ab", "ownerMessageUid": "000000000000000000000000000000aa", "text": "確認して報告します", "at": "2026-12-05T10:00:00Z" }
            },
            {
              "id": "fup_cccc55556666",
              "kind": "request",
              "reportState": "reported",
              "title": "UI修正完了",
              "instruction": "All Staff UI修正",
              "status": "completed_pending_owner",
              "ownerReply": { "kind": "note", "messageUid": "000000000000000000000000000000cd", "noteKey": "laa-owner-note:evt_1", "at": "2026-12-05T10:05:00Z", "recordedAt": "2026-12-05T10:05:01Z", "recordedBy": "monet" }
            }
          ],
          "counts": {
            "total": 3,
            "active": 3,
            "waiting": 0,
            "ready": 0,
            "inProgress": 2,
            "pendingOwner": 1,
            "completed": 0,
            "history": 0,
            "awaitingAnswer": 2,
            "reportDebt": 2
          }
        }
        """#
        let decoded = try JSONDecoder().decode(LAAAllStaffFollowupAPI.ListResponse.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.items.count, 3)
        let q = decoded.items[0]
        XCTAssertEqual(q.status, .inProgress)
        XCTAssertTrue(q.status.isActive)
        XCTAssertEqual(q.kind, "question")
        XCTAssertEqual(q.reportState, "awaiting_answer")
        XCTAssertTrue(q.isAwaitingAnswer)
        XCTAssertEqual(q.displayStatusLabel, "回答待ち")

        let p = decoded.items[1]
        XCTAssertEqual(p.status, .inProgress)
        XCTAssertTrue(p.status.isActive)
        XCTAssertEqual(p.kind, "promise")
        XCTAssertTrue(p.isAwaitingAnswer)
        XCTAssertEqual(p.displayStatusLabel, "報告待ち")

        let r = decoded.items[2]
        XCTAssertEqual(r.status, .completedPendingOwner)
        XCTAssertFalse(r.isAwaitingAnswer)
        XCTAssertEqual(r.displayStatusLabel, LAAAllStaffFollowupStatus.completedPendingOwner.japaneseLabel)
    }

    func testPendingOwnerOrderingAndAttentionPartitionKeepsAttentionAboveQuiet() throws {
        let json = #"""
        {
          "items": [
            {
              "id": "fup_quiet0000001",
              "title": "定型修正（最新）",
              "instruction": "定型テスト修正",
              "status": "completed_pending_owner",
              "updatedAt": "2026-12-05T15:00:00Z",
              "reportState": "recorded_quiet",
              "completionDelivery": "quiet",
              "attentionLevel": "none",
              "needsOwnerAttention": false
            },
            {
              "id": "fup_deliv0000002",
              "title": "資料ドラフト提出",
              "instruction": "資料作成",
              "status": "completed_pending_owner",
              "updatedAt": "2026-12-05T12:00:00Z",
              "reportState": "reported",
              "completionDelivery": "excerpt",
              "attentionLevel": "deliverable",
              "needsOwnerAttention": true
            },
            {
              "id": "fup_resid0000003",
              "title": "残件あり修正",
              "instruction": "一部未完了の修正",
              "status": "completed_pending_owner",
              "updatedAt": "2026-12-05T11:00:00Z",
              "reportState": "reported",
              "completionDelivery": "excerpt",
              "attentionLevel": "residual",
              "needsOwnerAttention": true
            },
            {
              "id": "fup_owner0000004",
              "title": "配色選択の確認",
              "instruction": "配色A/B確認",
              "status": "completed_pending_owner",
              "updatedAt": "2026-12-05T10:00:00Z",
              "reportState": "reported",
              "completionDelivery": "excerpt",
              "attentionLevel": "needs_owner",
              "needsOwnerAttention": true
            }
          ],
          "counts": {
            "total": 4,
            "active": 4,
            "pendingOwner": 4,
            "attentionPending": 3,
            "quietPending": 1
          }
        }
        """#
        let decoded = try JSONDecoder().decode(LAAAllStaffFollowupAPI.ListResponse.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.counts?.attentionPending, 3)
        XCTAssertEqual(decoded.counts?.quietPending, 1)

        let sorted = LAAAllStaffFollowupAPI.sortedPendingOwner(decoded.items)
        XCTAssertEqual(
            sorted.map(\.id),
            ["fup_owner0000004", "fup_resid0000003", "fup_deliv0000002", "fup_quiet0000001"]
        )

        let partitioned = LAAAllStaffFollowupAPI.partitionPendingOwner(decoded.items)
        XCTAssertEqual(partitioned.attention.map(\.id), ["fup_owner0000004", "fup_resid0000003", "fup_deliv0000002"])
        XCTAssertEqual(partitioned.quiet.map(\.id), ["fup_quiet0000001"])

        XCTAssertEqual(sorted[0].displayStatusLabel, "要確認")
        XCTAssertEqual(sorted[1].displayStatusLabel, "残件あり")
        XCTAssertEqual(sorted[2].displayStatusLabel, "成果物あり")
        XCTAssertEqual(sorted[3].displayStatusLabel, "一覧記録済")
        XCTAssertTrue(sorted[3].isQuietCompletion)
        XCTAssertFalse(sorted[3].requiresAttentionInList)

        // Completion reports keep the Request List dot on regardless of quiet/attention state.
        XCTAssertTrue(LAAAllStaffComposerBadges.followupDot(items: decoded.items))
        XCTAssertTrue(LAAAllStaffComposerBadges.followupDot(items: [sorted[3]]))
    }

    func testRequestListDotIgnoresInProgressWork() {
        let inProgress = LAAAllStaffFollowup(id: "fup_prog0000001", title: "進行中", instruction: "作業", status: .inProgress)
        let waiting = LAAAllStaffFollowup(id: "fup_wait0000002", title: "待機", instruction: "作業", status: .waiting)
        XCTAssertFalse(LAAAllStaffComposerBadges.followupDot(items: []))
        XCTAssertFalse(LAAAllStaffComposerBadges.followupDot(items: [inProgress, waiting]))
        XCTAssertEqual(
            LAACopy.AllStaffFollowups.activeBadgeValue(active: 2, pendingOwner: 0),
            "2件進行中",
            "VoiceOver still reads the in-progress count while no dot is shown"
        )
    }

    func testLinkedSessionPhaseDecodingAndURL() throws {
        let json = #"""
        {
          "id": "fup_aabbccddeeff",
          "title": "テスト作業",
          "instruction": "実行",
          "status": "in_progress",
          "linkedSessionId": "ses_0123456789abcdef",
          "linkedSessionName": "設計セッション",
          "linkedSessionPhase": "awaiting_decision",
          "linkedSessionUpdatedAt": "2026-12-09T01:00:00.000Z"
        }
        """#
        let item = try JSONDecoder().decode(LAAAllStaffFollowup.self, from: Data(json.utf8))
        XCTAssertEqual(item.linkedSessionPhase, "awaiting_decision")
        XCTAssertEqual(item.linkedSessionPhaseLabel, "Work判断待ち")
        XCTAssertEqual(item.linkedSessionURL?.absoluteString, "laa://work/sessions/ses_0123456789abcdef")

        let legacyJSON = #"{"id":"fup_112233445566","title":"旧形式","instruction":"x","status":"in_progress"}"#
        let legacy = try JSONDecoder().decode(LAAAllStaffFollowup.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(legacy.linkedSessionPhase)
        XCTAssertNil(legacy.linkedSessionPhaseLabel)
        XCTAssertNil(legacy.linkedSessionURL)
    }
}
#endif
