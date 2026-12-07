#if LAA_BUILD
import XCTest
@testable import Conduit

@MainActor
final class LAAChatVisibilityFilterTests: XCTestCase {
    private func sessionID(_ link: String, _ meta: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: meta, options: [.sortedKeys])
        let encoded = data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "laa-bridge:\(link)#\(encoded)"
    }

    // MARK: - Audience & Offline Cache Decoding

    func testMessageNormalizerDecodesAudienceAndPreservesUntaggedLegacyRows() {
        let payload: [AnyCodable] = [
            .object([
                "id": .string("m1"),
                "role": .string("user"),
                "content": .string("明日の会議の資料をまとめて"),
                "timestamp": .string("2026-11-29T09:00:00Z"),
            ]),
            .object([
                "id": .string("m2"),
                "role": .string("assistant"),
                "content": .string("承知しました。要点を整理します。"),
                "timestamp": .string("2026-11-29T09:01:00Z"),
                "audience": .string("owner_chat"),
            ]),
            .object([
                "id": .string("m3"),
                "role": .string("user"),
                "content": .string("internal top-level tagged"),
                "timestamp": .string("2026-11-29T09:02:00Z"),
                "audience": .string("internal"),
            ]),
            .object([
                "id": .string("m4"),
                "role": .string("assistant"),
                "content": .string("internal metadata tagged"),
                "timestamp": .string("2026-11-29T09:03:00Z"),
                "metadata": .object(["audience": .string("internal")]),
            ]),
            .object([
                "id": .string("m5"),
                "role": .string("user"),
                "content": .string("session return payload"),
                "timestamp": .string("2026-11-29T09:04:00Z"),
                "display_kind": .string("session_return"),
            ]),
        ]

        let normalized = MessageNormalizer.normalizeMessages(payload)
        XCTAssertEqual(normalized.count, 5)
        XCTAssertNil(normalized[0].audience)
        XCTAssertEqual(normalized[1].audience, "owner_chat")
        XCTAssertEqual(normalized[2].audience, "internal")
        XCTAssertEqual(normalized[3].audience, "internal")
        XCTAssertEqual(normalized[4].displayKind, "session_return")

        let visible = normalized.filter(LAAChatVisibility.shows)
        XCTAssertEqual(visible.map(\.id), ["m1", "m2"])
    }

    func testOfflineCachedMessageBackwardCompatibleDecodeAndAudienceRoundTrip() throws {
        let legacyJSON = Data("""
        {
          "id": "legacy-1",
          "role": "assistant",
          "content": "旧履歴の返答です。",
          "timestamp": "2026-11-20T10:00:00Z"
        }
        """.utf8)
        let decodedLegacy = try JSONDecoder().decode(OfflineCachedMessage.self, from: legacyJSON)
        XCTAssertNil(decodedLegacy.audience)
        XCTAssertTrue(LAAChatVisibility.shows(decodedLegacy.chatMessage))

        let internalMessage = ChatMessage(
            id: "int-1",
            role: .assistant,
            content: "Bridge return payload",
            timestamp: "2026-11-29T10:00:00Z",
            displayKind: "monet_inbox",
            audience: "internal"
        )
        let cached = try XCTUnwrap(OfflineCachedMessage(internalMessage))
        let encoded = try JSONEncoder().encode(cached)
        let roundTripped = try JSONDecoder().decode(OfflineCachedMessage.self, from: encoded)
        XCTAssertEqual(roundTripped.audience, "internal")
        XCTAssertEqual(roundTripped.displayKind, "monet_inbox")
        XCTAssertFalse(LAAChatVisibility.shows(roundTripped.chatMessage))
    }

    // MARK: - Internal Visibility Filter across Chat, Search, and Previews

    func testChatInChatSearchAndOpeningPreviewHideInternalRowsWhilePreservingLegacyHistory() {
        let legacyMessages: [ChatMessage] = [
            ChatMessage(id: "u1", role: .user, content: "今日の予定と優先課題を教えて", timestamp: "1"),
            ChatMessage(id: "a1", role: .assistant, content: "午前は定例、午後は提案書のレビューです。", timestamp: "2"),
            ChatMessage(id: "u2", role: .user, content: "Result: プレゼンは無事に終わりました", timestamp: "3"),
            ChatMessage(id: "a2", role: .assistant, content: "お疲れさまでした。次のアクションをまとめます。", timestamp: "4"),
        ]

        let internalMessages: [ChatMessage] = [
            ChatMessage(id: "i-aud", role: .assistant, content: "Tagged internal body", timestamp: "5", audience: "internal"),
            ChatMessage(id: "i-dk-1", role: .assistant, content: "kind internal", timestamp: "6", displayKind: "internal"),
            ChatMessage(id: "i-dk-2", role: .system, content: "kind internal_notification", timestamp: "7", displayKind: "internal_notification"),
            ChatMessage(id: "i-dk-3", role: .assistant, content: "kind session_return", timestamp: "8", displayKind: "session_return"),
            ChatMessage(id: "i-dk-4", role: .user, content: "kind monet_inbox", timestamp: "9", displayKind: "monet_inbox"),
            ChatMessage(id: "i-dk-5", role: .user, content: "kind session_dispatch", timestamp: "10", displayKind: "session_dispatch"),
            ChatMessage(id: "i-dk-6", role: .user, content: "kind supervisor_job", timestamp: "11", displayKind: "supervisor_job"),
            ChatMessage(
                id: "i-slip",
                role: .assistant,
                content: "RESULT: done\nREQUEST: Build filter\nCHANGED: Models.swift\nVERIFIED: pre gate\nRESIDUAL: none\nNEEDS_OWNER: none",
                timestamp: "12"
            ),
            ChatMessage(
                id: "i-dispatch-1",
                role: .user,
                content: "Origin / owner: laa-bridge\nClient request ID: laa-bridge-abc123\nPurpose: Run package",
                timestamp: "13"
            ),
            ChatMessage(
                id: "i-dispatch-2",
                role: .user,
                content: "Client request ID: laa-bridge-deadbeef\nExecute check",
                timestamp: "14"
            ),
            ChatMessage(
                id: "i-sup-1",
                role: .user,
                content: "You are Monet running an autonomous supervisor job turn.",
                timestamp: "15"
            ),
            ChatMessage(
                id: "i-sup-2",
                role: .user,
                content: "## Event Packet\n{\"events\":[]}",
                timestamp: "16"
            ),
            ChatMessage(id: "i-m1", role: .user, content: "[LAA-INTERNAL] sync", timestamp: "17"),
            ChatMessage(id: "i-m2", role: .user, content: "[monet-inbox] session done", timestamp: "18"),
            ChatMessage(id: "i-m3", role: .assistant, content: "[session-return] completed", timestamp: "19"),
            ChatMessage(id: "i-m4", role: .user, content: "[session-dispatch] start", timestamp: "20"),
            ChatMessage(id: "i-json-1", role: .assistant, content: "{\"schema\":\"laa.design.v1\",\"status\":\"ok\"}", timestamp: "21"),
            ChatMessage(id: "i-json-2", role: .assistant, content: "{\"kind\": \"session.returned\", \"id\": \"ses_1\"}", timestamp: "22"),
        ]

        let combined = legacyMessages + internalMessages
        let originalSnapshot = combined

        // Chat transcript visibility
        let visibleTranscript = combined.filter(LAAChatVisibility.shows)
        XCTAssertEqual(visibleTranscript.map(\.id), legacyMessages.map(\.id))
        XCTAssertEqual(visibleTranscript.count, legacyMessages.count)

        // Zero deletion / mutation of legacy history
        XCTAssertEqual(combined, originalSnapshot)

        // Opening preview renderable filter
        let previewRows = LAAEmployeeChatPreview.renderable(combined)
        XCTAssertEqual(previewRows.map(\.id), legacyMessages.map(\.id))

        // In-chat search hides internal envelopes and finds legacy messages
        let internalSearchHits = combined.filter {
            LAAChatVisibility.shows($0) && $0.content.localizedCaseInsensitiveContains("RESULT:")
        }
        XCTAssertEqual(internalSearchHits.map(\.id), ["u2"])

        let bridgeSearchHits = combined.filter {
            LAAChatVisibility.shows($0) && $0.content.localizedCaseInsensitiveContains("laa-bridge")
        }
        XCTAssertTrue(bridgeSearchHits.isEmpty)
    }

    func testChatListPreviewSkipsInternalTurnsAndFallsBackToPriorOwnerOrStaffMessage() throws {
        let messages: [ChatMessage] = [
            ChatMessage(id: "u1", role: .user, content: "午後のスケジュール確認して", timestamp: "1"),
            ChatMessage(id: "a1", role: .assistant, content: "14時からデザイン確認があります。", timestamp: "2"),
            ChatMessage(id: "i1", role: .assistant, content: "RESULT: done\nCHANGED: foo\nVERIFIED: ok", timestamp: "3"),
            ChatMessage(id: "i2", role: .user, content: "Origin / owner: laa-bridge\nClient request ID: laa-bridge-1", timestamp: "4"),
            ChatMessage(id: "i3", role: .assistant, content: "tagged", timestamp: "5", audience: "internal"),
            ChatMessage(id: "i4", role: .assistant, content: "inbox row", timestamp: "6", displayKind: "monet_inbox"),
        ]

        XCTAssertFalse(LAAChatsPreview.shows(role: .assistant, content: "tagged", displayKind: nil, audience: "internal"))
        XCTAssertFalse(LAAChatsPreview.shows(role: .assistant, content: "normal", displayKind: "session_return", audience: nil))
        XCTAssertTrue(LAAChatsPreview.shows(role: .assistant, content: "14時からデザイン確認があります。", displayKind: nil, audience: nil))

        let latestLive = LAAChatsPreview.latest(messages)
        XCTAssertEqual(latestLive?.id, "a1")

        let cachedRows = try messages.map { try XCTUnwrap(OfflineCachedMessage($0)) }
        let latestCached = LAAChatsPreview.latest(cachedRows)
        XCTAssertEqual(latestCached?.id, "a1")

        // Even if an internal message is passed directly to choose(), it falls back to cached/roster.
        let fallbackToCached = LAAChatsPreview.choose(
            live: messages[2],
            cached: latestCached,
            roster: "[monet-inbox] return"
        )
        XCTAssertEqual(fallbackToCached?.text, "14時からデザイン確認があります。")
        XCTAssertEqual(fallbackToCached?.timestamp, "2")

        // Roster internal strings are rejected.
        XCTAssertNil(LAAChatsPreview.choose(
            live: nil,
            cached: nil,
            roster: "RESULT: done CHANGED: Models.swift"
        ))
        XCTAssertNil(LAAChatsPreview.choose(
            live: nil,
            cached: nil,
            roster: "You are Monet running an autonomous supervisor job turn"
        ))
    }

    func testSessionContentSearchDropsInternalHitsAndKeepsLegacyHits() {
        let response: [String: Any] = [
            "results": [
                [
                    "session_id": "ses-legacy",
                    "title": "資金繰り相談",
                    "snippet": "今月の>>>キャッシュフロー<<<を確認しました",
                    "last_active": 1700000001,
                    "archived": false,
                ],
                [
                    "session_id": "ses-slip",
                    "title": "Work slip",
                    "snippet": ">>>RESULT:<<< done CHANGED: Models.swift VERIFIED: pass",
                    "last_active": 1700000002,
                    "archived": false,
                ],
                [
                    "session_id": "ses-title-internal",
                    "title": "[monet-inbox] session returned",
                    "snippet": ">>>status<<< ok",
                    "last_active": 1700000003,
                    "archived": false,
                ],
                [
                    "session_id": "ses-audience",
                    "title": "Internal row",
                    "snippet": ">>>normal<<< text",
                    "audience": "internal",
                    "last_active": 1700000004,
                    "archived": false,
                ],
                [
                    "session_id": "ses-json",
                    "title": "Control JSON",
                    "snippet": "{\"schema\":\"laa.design.v1\",\"kind\":\">>>session.returned<<<\"}",
                    "last_active": 1700000005,
                    "archived": false,
                ],
            ],
        ]

        let hits = SessionContentSearch.hits(from: response, query: "キャッシュフロー")
        XCTAssertEqual(hits?.map(\.sessionID), ["ses-legacy"])

        // Direct rows() call also drops any pre-constructed internal hit.
        let directHits = [
            SessionContentSearchHit(
                sessionID: "ses-ok",
                lineageRootID: nil,
                title: "通常の会話",
                snippet: SessionSearchSnippet.parse("会議メモを共有します", query: "会議"),
                lastActive: 1700000010,
                isArchived: false
            ),
            SessionContentSearchHit(
                sessionID: "ses-bad",
                lineageRootID: nil,
                title: "Dispatch",
                snippet: SessionSearchSnippet.parse("Origin / owner: laa-bridge", query: "laa-bridge"),
                lastActive: 1700000011,
                isArchived: false
            ),
        ]
        let rows = SessionContentSearch.rows(hits: directHits, listed: [], known: [])
        XCTAssertEqual(rows.map(\.hit.sessionID), ["ses-ok"])
    }

    // MARK: - Deep Links, Notification Art & Settings

    func testChatDecisionAndProjectDeepLinkRouting() throws {
        let request = LAAWorkLinkRequest()

        XCTAssertTrue(request.open(try XCTUnwrap(URL(string: "laa://chat/laa-monet"))))
        XCTAssertEqual(request.chatProfileTarget, "laa-monet")
        XCTAssertNil(request.decisionTarget)
        XCTAssertNil(request.projectTarget)

        XCTAssertTrue(request.open(try XCTUnwrap(URL(string: "laa://chat/laa-cto"))))
        XCTAssertEqual(request.chatProfileTarget, "laa-cto")

        // Malformed or non-staff profile does not produce a chat target.
        XCTAssertTrue(request.open(try XCTUnwrap(URL(string: "laa://chat/invalid_user"))))
        XCTAssertNil(request.chatProfileTarget)

        XCTAssertTrue(request.open(try XCTUnwrap(URL(string: "laa://chat/laa-cto/extra"))))
        XCTAssertNil(request.chatProfileTarget)

        // Decision deep link remains intact.
        XCTAssertTrue(request.open(try XCTUnwrap(URL(string: "laa://work/decisions/dec_0123456789abcdef"))))
        XCTAssertTrue(request.decisionsLink)
        XCTAssertEqual(request.decisionTarget, "dec_0123456789abcdef")
        XCTAssertNil(request.chatProfileTarget)

        // Project deep link remains intact.
        XCTAssertTrue(request.open(try XCTUnwrap(URL(string: "laa://work/projects/prj_0123456789ab"))))
        XCTAssertEqual(request.projectTarget, "prj_0123456789ab")
        XCTAssertNil(request.chatProfileTarget)
    }

    func testNotificationStaffArtAndMetaResolveProactiveAndStaffChat() {
        XCTAssertEqual(LAANotificationStaffArt.staff(kind: "monet.proactive", profile: "laa-cto", staffHint: "laa-cto"), .monet)
        XCTAssertEqual(LAANotificationStaffArt.staff(kind: "monet.proactive", profile: nil, staffHint: nil), .monet)

        XCTAssertEqual(LAANotificationStaffArt.staff(kind: "staff.chat", profile: "laa-monet", staffHint: "laa-cto"), .cto)
        XCTAssertEqual(LAANotificationStaffArt.staff(kind: "staff.chat", profile: "laa-cfo", staffHint: nil), .cfo)
        XCTAssertEqual(LAANotificationStaffArt.staff(kind: "staff.message", profile: "laa-cio", staffHint: nil), .cio)
        XCTAssertEqual(LAANotificationStaffArt.staff(kind: "staff.message", profile: nil, staffHint: "laa-argus"), .argus)
        XCTAssertNil(LAANotificationStaffArt.staff(kind: "staff.chat", profile: nil, staffHint: nil))

        let chatMeta = LAANotificationMeta.parse(sessionID("laa://chat/laa-cto", ["v": 1, "k": "staff.chat"]))
        XCTAssertEqual(chatMeta?.kind, "staff.chat")
        XCTAssertEqual(chatMeta?.staff, "laa-cto")
        XCTAssertEqual(LAANotificationStaffArt.staff(kind: chatMeta?.kind, profile: nil, staffHint: chatMeta?.staff), .cto)

        let proactiveMeta = LAANotificationMeta.parse(sessionID("laa://chat/laa-monet", ["v": 1, "k": "monet.proactive"]))
        XCTAssertEqual(proactiveMeta?.kind, "monet.proactive")
        XCTAssertEqual(LAANotificationStaffArt.staff(kind: proactiveMeta?.kind, profile: nil, staffHint: proactiveMeta?.staff), .monet)
    }

    func testNotificationSettingsExposeFixedFiveCategoriesWithNeedsMacSupport() throws {
        XCTAssertEqual(LAAWorkNotificationPreferences.kinds.map(\.id), ["all_staff", "routine", "decision", "calendar", "atelier"])

        let allStaff = try XCTUnwrap(LAAWorkNotificationPreferences.kinds.first { $0.id == "all_staff" })
        XCTAssertEqual(allStaff.title, "All Staff")
        XCTAssertTrue(allStaff.needsMacSupport)
        XCTAssertTrue(allStaff.canTurnOff)

        let routine = try XCTUnwrap(LAAWorkNotificationPreferences.kinds.first { $0.id == "routine" })
        XCTAssertEqual(routine.title, "定期実行")
        XCTAssertTrue(routine.needsMacSupport)
        XCTAssertTrue(routine.canTurnOff)

        let atelier = try XCTUnwrap(LAAWorkNotificationPreferences.kinds.first { $0.id == "atelier" })
        XCTAssertEqual(atelier.title, "Atelier依頼完成")
        XCTAssertTrue(atelier.needsMacSupport)
        XCTAssertTrue(atelier.canTurnOff)

        // Older Bridge without all_staff/routine/atelier hides those rows cleanly.
        let legacy = LAAWorkNotificationPreferences(kinds: [
            "decision": .alert, "calendar": .alert,
        ])
        XCTAssertFalse(legacy.shownKinds.contains { ["all_staff", "routine", "atelier"].contains($0.id) })
        XCTAssertFalse(legacy.canChange("all_staff", to: .quiet))
        XCTAssertFalse(legacy.canChange("atelier", to: .off))
    }

    func testCronReportOwnerNotesRemainVisibleWhileInternalEnvelopesStayHidden() {
        let visibleOwnerNote = ChatMessage(
            id: "owner-note-1",
            role: .user,
            content: "[Cron job \"PR動画・Studio成果物リンク速報\" report: shown in the chat, no reply asked for]\n\nPR動画のリンクをまとめました。",
            timestamp: "23",
            displayKind: "internal_notification"
        )
        XCTAssertTrue(LAAChatVisibility.shows(visibleOwnerNote))

        let markedInternalBody = ChatMessage(
            id: "owner-note-int",
            role: .user,
            content: "[Cron job \"Internal\" report: shown in the chat, no reply asked for]\n\n[laa-internal] hidden",
            timestamp: "24",
            displayKind: "internal_notification"
        )
        XCTAssertFalse(LAAChatVisibility.shows(markedInternalBody))

        let markedAudience = ChatMessage(
            id: "owner-note-aud",
            role: .user,
            content: "[Cron job \"Internal\" report: shown in the chat, no reply asked for]\n\nHidden body",
            timestamp: "25",
            displayKind: "internal_notification",
            audience: "internal"
        )
        XCTAssertFalse(LAAChatVisibility.shows(markedAudience))

        let driveMeta = LAANotificationMeta.parse(
            sessionID("hortensia://drive?account=workspace&id=folder123&kind=folder", ["v": 1, "k": "monet.proactive"])
        )
        XCTAssertEqual(driveMeta?.kind, "monet.proactive")
        XCTAssertEqual(driveMeta?.link, "hortensia://drive?account=workspace&id=folder123&kind=folder")

        // Pre-verification Session relay cards (`Monet｜Sessionからの報告` / `Monetの照合前`)
        // are hidden from All Staff even when wrapped in a cron report envelope.
        let rawSessionRelay = ChatMessage(
            id: "session-relay-1",
            role: .user,
            content: "[Cron job \"Monet｜Sessionからの報告\" report: shown in the chat, no reply asked for]\n\nSessionから1件の報告が届きました（Monetの照合前）。\n\n・完了：Gazania｜Neon親（S102）",
            timestamp: "26",
            displayKind: "internal_notification"
        )
        XCTAssertFalse(LAAChatVisibility.shows(rawSessionRelay))

        let verifiedResultNote = ChatMessage(
            id: "monet-result-1",
            role: .user,
            content: "[Cron job \"Monet｜依頼結果\" report: shown in the chat, no reply asked for]\n\nStudio 0.15.9の反映を実物照合で確認しました。",
            timestamp: "27",
            displayKind: "internal_notification"
        )
        XCTAssertTrue(LAAChatVisibility.shows(verifiedResultNote))

        // Normal dialogue mentioning these phrases stays visible.
        let ownerComplaint = ChatMessage(
            id: "owner-msg-1",
            role: .user,
            content: "Sessionからの報告（Monetの照合前）がAll Staffに表示されています。直して。",
            timestamp: "28"
        )
        XCTAssertTrue(LAAChatVisibility.shows(ownerComplaint))

        // Decision board / proactive alert / work report owner-notes remain visible with attribution intact.
        var decisionBoardAlert = ChatMessage(
            id: "db-alert-1",
            role: .assistant,
            content: "「【必ず社長：本人認証】Chrome再サインイン」が60分以上確認待ちです。判断ボードから回答してください。",
            timestamp: "29"
        )
        decisionBoardAlert.laaSourceKind = .decisionBoard
        decisionBoardAlert.laaOwnerNote = true
        XCTAssertTrue(LAAChatVisibility.shows(decisionBoardAlert))

        // Compaction can strip display_kind from rotation handoff cron envelopes; still keep them hidden.
        let strippedRotationHandoff = ChatMessage(
            id: "stripped-handoff",
            role: .user,
            content: "[Cron job \"Monet｜前の会話からの引継ぎ\" report: shown in the chat, no reply asked for]\n\n1. いま進めていること",
            timestamp: "30",
            displayKind: nil
        )
        XCTAssertFalse(LAAChatVisibility.shows(strippedRotationHandoff))
    }

    func testAllStaffHidesSystemAndBackgroundProcessMessagesWhileKeepingOwnerAndStaff() {
        let allStaff = LAAGroup(
            id: LAAGroup.allStaffID,
            kind: .allStaff,
            name: "All Staff",
            members: LAAGroup.eligible.map(LAAGroup.profile),
            main: LAAGroup.monet,
            context: "",
            sessionID: "session-all-staff"
        )
        let routines = LAAGroup(
            id: LAAGroup.routinesID,
            kind: .routines,
            name: "定期実行",
            members: [LAAGroup.monet],
            main: LAAGroup.monet,
            context: "",
            sessionID: "session-routines"
        )

        let bgProcess = ChatMessage(
            id: "bg-1",
            role: .system,
            content: "Background Process Finished: set -e AUTH_FILE=/Users/laa/.local/share/laa-work/pi/agent/auth.json",
            timestamp: "1",
            displayKind: "process_complete"
        )
        let bgNoKind = ChatMessage(
            id: "bg-2",
            role: .user,
            content: "[IMPORTANT: Background process proc_123 has finished.]",
            timestamp: "2"
        )
        let systemCard = ChatMessage(
            id: "sys-1",
            role: .system,
            content: "接続状態が更新されました",
            timestamp: "3"
        )
        var systemNotice = ChatMessage(
            id: "sys-2",
            role: .assistant,
            content: "システム内部状態通知",
            timestamp: "4"
        )
        systemNotice.laaSourceKind = .systemNotice

        let ownerMsg = ChatMessage(id: "u-1", role: .user, content: "@Argus 相場確認して", timestamp: "5")
        var staffMsg = ChatMessage(id: "a-1", role: .assistant, content: "了解しました。", timestamp: "6")
        staffMsg.laaSpeaker = "laa-argus"

        XCTAssertFalse(LAAChatVisibility.shows(bgProcess))
        XCTAssertFalse(LAAChatVisibility.shows(bgProcess, inGroup: allStaff))
        XCTAssertFalse(LAAChatVisibility.shows(bgNoKind, inGroup: allStaff))
        XCTAssertFalse(LAAChatVisibility.shows(systemCard, inGroup: allStaff))
        XCTAssertFalse(LAAChatVisibility.shows(systemNotice, inGroup: allStaff))
        XCTAssertTrue(LAAChatVisibility.shows(ownerMsg, inGroup: allStaff))
        XCTAssertTrue(LAAChatVisibility.shows(staffMsg, inGroup: allStaff))
        // Routines channel still displays system/routine notices when needed.
        XCTAssertTrue(LAAChatVisibility.shows(systemCard, inGroup: routines))
    }
}
#endif
