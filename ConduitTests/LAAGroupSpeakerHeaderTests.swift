#if LAA_BUILD
import SwiftUI
import XCTest
@testable import Conduit

@MainActor
final class LAAGroupSpeakerHeaderTests: XCTestCase {
    private let monetIdentity = ConversationAgentIdentity.workspace(name: "Monet", photoURL: nil)
    private let ctoIdentity = ConversationAgentIdentity.workspace(name: "Ada", photoURL: nil)

    private var utcCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return cal
    }

    private func makeGroup(id: String = LAAGroup.allStaffID, kind: LAAGroup.Kind = .allStaff, main: String = LAAGroup.monet) -> LAAGroup {
        LAAGroup(
            id: id,
            kind: kind,
            name: id == LAAGroup.allStaffID ? "All Staff" : "Finance",
            members: LAAGroup.eligible.map(LAAGroup.profile),
            main: main,
            context: "",
            sessionID: "session-\(id)"
        )
    }

    private func makeAssistant(
        _ id: String,
        content: String = "返答",
        timestamp: String = "2026-11-30T03:00:00Z",
        speaker: String? = nil,
        speakerInvalid: Bool = false,
        sourceKind: LAAMessageSourceKind? = nil,
        ownerNote: Bool = false
    ) -> ChatMessage {
        var msg = ChatMessage(id: id, role: .assistant, content: content, timestamp: timestamp)
        msg.laaSpeaker = speaker
        msg.laaSpeakerInvalid = speakerInvalid
        msg.laaSourceKind = sourceKind
        msg.laaOwnerNote = ownerNote
        return msg
    }

    private func targets(for messages: [ChatMessage]) -> [ChatMessageScrollTarget] {
        var cache = ChatMessageScrollTargetCache()
        cache.update(for: messages)
        return cache.targets
    }

    // MARK: - Closed 12-staff allowlist & anti-spoofing

    func testClosedSevenStaffAllowlistAcceptsAllEligibleAndRejectsOthers() {
        let expected: Set<String> = [
            "laa-monet", "laa-cmo", "laa-cfo", "laa-cpo", "laa-cto", "laa-clo", "laa-cso",
            "laa-design", "laa-researcher", "laa-reviewer", "laa-argus", "laa-cro",
        ]
        XCTAssertEqual(LAAGroup.eligibleProfiles, expected)
        XCTAssertEqual(LAAGroup.eligibleProfiles.count, 12)

        for profile in expected {
            XCTAssertEqual(LAAGroup.validatedSpeaker(profile), profile)
            XCTAssertEqual(LAAGroup.validatedSpeaker("  \(profile.uppercased())  "), profile)
            let author = LAASender.author(
                speaker: profile,
                conversation: LAAGroup.monet,
                identity: monetIdentity,
                group: makeGroup()
            )
            XCTAssertEqual(author.profile, profile)
            XCTAssertFalse(author.isNeutral)
            XCTAssertNil(author.sourceKind)
        }

        for rejected in ["laa-monet-uncensored", "laa-fake", "someone-else", "admin"] {
            XCTAssertNil(LAAGroup.validatedSpeaker(rejected), "\(rejected) must not pass allowlist")
        }
    }

    func testAntiSpoofingNeverFallsBackToMonet() {
        let allStaff = makeGroup()
        let rawObj: [String: AnyCodable] = [
            "id": .string("spoof-1"),
            "role": .string("assistant"),
            "content": .string("なりすましテスト"),
            "timestamp": .string("2026-11-30T03:00:00Z"),
            "display_metadata": .object([
                "speaker": .string("laa-monet-uncensored"),
            ]),
        ]
        let normalized = MessageNormalizer.normalizeMessages([.object(rawObj)])
        XCTAssertEqual(normalized.count, 1)
        let msg = normalized[0]
        XCTAssertNil(msg.laaSpeaker)
        XCTAssertTrue(msg.laaSpeakerInvalid)

        let author = LAASender.author(
            speaker: msg.laaSpeaker,
            speakerInvalid: msg.laaSpeakerInvalid,
            sourceKind: msg.laaSourceKind,
            conversation: LAAGroup.monet,
            identity: monetIdentity,
            group: allStaff
        )
        XCTAssertNil(author.profile, "invalid speaker must NEVER fall back to Monet")
        XCTAssertTrue(author.isNeutral)
        XCTAssertEqual(author.name, LAASender.neutralSpeakerLabel)
        XCTAssertNil(author.role)

        // Direct caller passing an invalid speaker string also renders neutrally.
        let directAuthor = LAASender.author(
            speaker: "laa-unknown",
            conversation: LAAGroup.monet,
            identity: monetIdentity,
            group: allStaff
        )
        XCTAssertNil(directAuthor.profile)
        XCTAssertTrue(directAuthor.isNeutral)
        XCTAssertEqual(directAuthor.name, LAASender.neutralSpeakerLabel)

        // Non-string JSON speaker also marks invalid.
        let numericSpeakerObj: [String: AnyCodable] = [
            "id": .string("spoof-2"),
            "role": .string("assistant"),
            "content": .string("テスト"),
            "timestamp": .string("2026-11-30T03:00:00Z"),
            "display_metadata": .object([
                "speaker": .number(42),
            ]),
        ]
        let numericNormalized = MessageNormalizer.normalizeMessages([.object(numericSpeakerObj)])
        XCTAssertEqual(numericNormalized.count, 1)
        XCTAssertNil(numericNormalized[0].laaSpeaker)
        XCTAssertTrue(numericNormalized[0].laaSpeakerInvalid)
    }

    func testLegacyNilSpeakerResolvesMonetInAllStaffAndNeutralInCustomGroup() {
        let allStaff = makeGroup(id: LAAGroup.allStaffID, kind: .allStaff, main: LAAGroup.monet)
        let custom = makeGroup(id: "finance", kind: .custom, main: "laa-cfo")

        let allStaffAuthor = LAASender.author(
            speaker: nil,
            conversation: LAAGroup.monet,
            identity: monetIdentity,
            group: allStaff
        )
        XCTAssertEqual(allStaffAuthor.profile, LAAGroup.monet)
        XCTAssertEqual(allStaffAuthor.name, "Monet")
        XCTAssertFalse(allStaffAuthor.isNeutral)

        let customAuthor = LAASender.author(
            speaker: nil,
            conversation: LAAGroup.monet,
            identity: monetIdentity,
            group: custom
        )
        XCTAssertNil(customAuthor.profile)
        XCTAssertTrue(customAuthor.isNeutral)
        XCTAssertEqual(customAuthor.name, LAASender.neutralSpeakerLabel)

        let directAuthor = LAASender.author(
            speaker: nil,
            conversation: "laa-cto",
            identity: ctoIdentity,
            group: nil
        )
        XCTAssertEqual(directAuthor.profile, "laa-cto")
        XCTAssertFalse(directAuthor.isNeutral)
    }

    // MARK: - Closed source_kind enum & legacy proactive fallback

    func testSourceKindLabelsSymbolsAndAuthorResolution() {
        let cases: [(LAAMessageSourceKind, String, String, Bool)] = [
            (.decisionBoard, "判断ボード", "bell.badge", true),
            (.proactiveAlert, "通知", "bell", true),
            (.systemNotice, "システム通知", "info.circle", true),
            (.workReport, "完了報告", "checkmark.circle", false),
            (.routineReport, "定期実行", "clock", false),
        ]
        XCTAssertEqual(LAAMessageSourceKind.allCases.count, 5)
        let allStaff = makeGroup()
        for (kind, label, symbol, usesTile) in cases {
            XCTAssertEqual(kind.label, label)
            XCTAssertEqual(kind.symbolName, symbol)
            XCTAssertEqual(kind.usesSourceTile, usesTile)

            let author = LAASender.author(
                speaker: "laa-cfo",
                sourceKind: kind,
                conversation: LAAGroup.monet,
                identity: monetIdentity,
                group: allStaff
            )
            XCTAssertEqual(author.sourceKind, kind)
            if usesTile {
                XCTAssertNil(author.profile)
                XCTAssertEqual(author.name, label)
                XCTAssertNil(author.role)
                XCTAssertFalse(author.isNeutral)
            } else {
                XCTAssertEqual(author.profile, "laa-cfo")
                XCTAssertEqual(author.name, LAAChatPerson.name(LAAStaff.cfo.name))
                XCTAssertFalse(author.isNeutral)
            }
        }
    }

    func testLegacyProactiveClassificationWhenSourceKindIsAbsent() {
        let decisionRow: [String: AnyCodable] = [
            "id": .string("legacy-db"),
            "role": .string("assistant"),
            "content": .string("「【必ず社長：本人認証】Chrome再サインイン」が60分以上確認待ちです。判断ボードから回答してください。"),
            "timestamp": .string("2026-11-30T03:39:00Z"),
            "display_metadata": .object([
                "laa_owner_note": .bool(true),
                "completion_note": .array([.string("laa-owner-note:proactive-dec-123")]),
                "speaker": .string("laa-monet"),
            ]),
        ]
        let alertRow: [String: AnyCodable] = [
            "id": .string("legacy-alert"),
            "role": .string("assistant"),
            "content": .string("定期チェックで警告を検出しました。"),
            "timestamp": .string("2026-11-30T03:40:00Z"),
            "display_metadata": .object([
                "laa_owner_note": .bool(true),
                "completion_note": .string("laa-owner-note:proactive-health-456"),
            ]),
        ]
        let explicitSourceRow: [String: AnyCodable] = [
            "id": .string("explicit-report"),
            "role": .string("assistant"),
            "content": .string("判断ボードから回答してください（本文引用）"),
            "timestamp": .string("2026-11-30T03:41:00Z"),
            "display_metadata": .object([
                "laa_owner_note": .bool(true),
                "source_kind": .string("work_report"),
                "completion_note": .array([.string("laa-owner-note:proactive-ignored")]),
                "speaker": .string("laa-monet"),
            ]),
        ]
        let nonOwnerNoteRow: [String: AnyCodable] = [
            "id": .string("non-owner-note"),
            "role": .string("assistant"),
            "content": .string("判断ボードから回答してください"),
            "timestamp": .string("2026-11-30T03:42:00Z"),
            "display_metadata": .object([
                "laa_owner_note": .bool(false),
                "completion_note": .array([.string("laa-owner-note:proactive-ignored")]),
            ]),
        ]

        let normalized = MessageNormalizer.normalizeMessages([
            .object(decisionRow),
            .object(alertRow),
            .object(explicitSourceRow),
            .object(nonOwnerNoteRow),
        ])
        XCTAssertEqual(normalized.count, 4)

        XCTAssertEqual(normalized[0].laaSourceKind, .decisionBoard)
        XCTAssertTrue(normalized[0].laaOwnerNote)
        XCTAssertEqual(normalized[0].laaSpeaker, "laa-monet")

        XCTAssertEqual(normalized[1].laaSourceKind, .proactiveAlert)
        XCTAssertTrue(normalized[1].laaOwnerNote)
        XCTAssertNil(normalized[1].laaSpeaker)
        XCTAssertFalse(normalized[1].laaSpeakerInvalid)

        XCTAssertEqual(normalized[2].laaSourceKind, .workReport)
        XCTAssertTrue(normalized[2].laaOwnerNote)

        XCTAssertNil(normalized[3].laaSourceKind)
        XCTAssertFalse(normalized[3].laaOwnerNote)
    }

    // MARK: - Run collapsing breaks (time gap, day boundary, owner note, source kind, invalid speaker) & 1:1 conciseness

    func testGroupRunBreaksOnTimeGapDayBoundaryOwnerNoteSourceKindAndInvalidSpeaker() {
        let rows = [
            // 0: Monet ordinary at 23:55:00
            makeAssistant("m0", timestamp: "2026-11-29T23:55:00Z", speaker: "laa-monet"),
            // 1: Monet 2 minutes later (120s < 180s) -> continues
            makeAssistant("m1", timestamp: "2026-11-29T23:57:00Z", speaker: "laa-monet"),
            // 2: Monet exactly 180s later (23:59:59 vs 23:57:00 is 179s; use 180s across same day)
            makeAssistant("m2", timestamp: "2026-11-29T23:59:59Z", speaker: "laa-monet"),
            // 3: Day boundary (6 seconds later, next day 00:00:05) -> breaks!
            makeAssistant("m3", timestamp: "2026-11-30T00:00:05Z", speaker: "laa-monet"),
            // 4: Exact 180s gap in group (00:03:05) -> breaks!
            makeAssistant("m4", timestamp: "2026-11-30T00:03:05Z", speaker: "laa-monet"),
            // 5: Standalone laa_owner_note 10s later -> breaks!
            makeAssistant("m5", timestamp: "2026-11-30T00:03:15Z", speaker: "laa-monet", ownerNote: true),
            // 6: Ordinary Monet 10s after owner note -> breaks!
            makeAssistant("m6", timestamp: "2026-11-30T00:03:25Z", speaker: "laa-monet"),
            // 7: Decision Board alert 10s later -> breaks!
            makeAssistant("m7", timestamp: "2026-11-30T00:03:35Z", speaker: "laa-monet", sourceKind: .decisionBoard),
            // 8: Ordinary Monet 10s after decision board -> breaks (previous has non-nil laaSourceKind)!
            makeAssistant("m8", timestamp: "2026-11-30T00:03:45Z", speaker: "laa-monet"),
            // 9: Invalid speaker 10s later -> breaks!
            makeAssistant("m9", timestamp: "2026-11-30T00:03:55Z", speaker: nil, speakerInvalid: true),
            // 10: Ordinary Monet 10s after invalid speaker -> breaks!
            makeAssistant("m10", timestamp: "2026-11-30T00:04:05Z", speaker: "laa-monet"),
            // 11: Ordinary Monet 30s later -> continues!
            makeAssistant("m11", timestamp: "2026-11-30T00:04:35Z", speaker: "laa-monet"),
        ]
        let list = targets(for: rows)
        let results = list.map {
            LAASenderRun.continues($0, in: list, inGroup: true, groupMain: LAAGroup.monet, calendar: utcCalendar)
        }
        XCTAssertEqual(results, [
            false, // m0 first row
            true,  // m1 120s < 180s
            true,  // m2 179s < 180s
            false, // m3 day boundary
            false, // m4 exact 180s gap in group
            false, // m5 laaOwnerNote == true
            false, // m6 follows laaOwnerNote
            false, // m7 laaSourceKind == .decisionBoard
            false, // m8 follows laaSourceKind
            false, // m9 laaSpeakerInvalid == true
            false, // m10 follows laaSpeakerInvalid
            true,  // m11 30s < 180s
        ])
    }

    func testDirectChatRemainsConciseWithin900SecondsAndBreaksAt900Seconds() {
        let rows = [
            makeAssistant("d0", timestamp: "2026-11-30T03:00:00Z"),
            // 5 minutes later (300s): would break in group (>=180s), MUST stay concise in 1:1 (<900s)
            makeAssistant("d1", timestamp: "2026-11-30T03:05:00Z"),
            // 14m59s after d1 (899s < 900s): still concise in 1:1
            makeAssistant("d2", timestamp: "2026-11-30T03:19:59Z"),
            // Exact 15m00s after d2 (900s >= 900s): breaks in 1:1
            makeAssistant("d3", timestamp: "2026-11-30T03:34:59Z"),
        ]
        let list = targets(for: rows)
        let directResults = list.map {
            LAASenderRun.continues($0, in: list, inGroup: false, calendar: utcCalendar)
        }
        XCTAssertEqual(directResults, [false, true, true, false])
    }

    func testCustomGroupNilSpeakerDoesNotCollapseWithMonet() {
        let rows = [
            makeAssistant("c0", timestamp: "2026-11-30T03:00:00Z", speaker: nil),
            makeAssistant("c1", timestamp: "2026-11-30T03:00:10Z", speaker: "laa-monet"),
            makeAssistant("c2", timestamp: "2026-11-30T03:00:20Z", speaker: "laa-monet"),
        ]
        let list = targets(for: rows)
        let results = list.map {
            LAASenderRun.continues($0, in: list, inGroup: true, groupMain: "laa-cfo", calendar: utcCalendar)
        }
        XCTAssertEqual(results, [false, false, true])
    }

    // MARK: - Live streaming attribution & turnSettled()

    func testGroupsStoreLiveAttributionAndTurnSettledPreservesPendingNextTurn() {
        let defaults = UserDefaults(suiteName: "LAAGroupSpeakerHeaderTests.\(UUID().uuidString)")!
        let store = LAAGroupsStore(defaults: defaults)

        store.noteSpeaker("laa-cfo", sourceKind: .workReport, isOwnerNote: true)
        store.turnStarted(at: Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(store.liveSpeaker, "laa-cfo")
        XCTAssertEqual(store.liveSourceKind, .workReport)
        XCTAssertTrue(store.liveIsOwnerNote)
        XCTAssertFalse(store.liveSpeakerInvalid)

        // Next turn's speaker arrives before the previous turn drains.
        store.noteSpeaker("laa-cto", sourceKind: .decisionBoard, isOwnerNote: true)
        XCTAssertEqual(store.turnSettled(), "laa-cfo")
        XCTAssertNil(store.liveSpeaker)
        XCTAssertNil(store.liveSourceKind)
        XCTAssertFalse(store.liveIsOwnerNote)

        // Starting the queued turn promotes the pending attribution cleanly.
        store.turnStarted(at: Date(timeIntervalSince1970: 1_700_000_010))
        XCTAssertEqual(store.liveSpeaker, "laa-cto")
        XCTAssertEqual(store.liveSourceKind, .decisionBoard)
        XCTAssertTrue(store.liveIsOwnerNote)

        // Spoofed speaker marks liveSpeakerInvalid without setting liveSpeaker.
        store.noteSpeaker("laa-monet-uncensored")
        store.turnStarted()
        XCTAssertNil(store.liveSpeaker)
        XCTAssertTrue(store.liveSpeakerInvalid)

        store.turnAbandoned()
        XCTAssertNil(store.liveSpeaker)
        XCTAssertFalse(store.liveSpeakerInvalid)
    }

    func testStreamingContinuesMatchesSettledRunRules() {
        let prev = makeAssistant("p1", timestamp: "2026-11-30T03:00:00Z", speaker: "laa-cfo")
        let within = MessageTimestampFormatter.date(from: "2026-11-30T03:01:00Z")
        let beyond = MessageTimestampFormatter.date(from: "2026-11-30T03:03:00Z")

        let cfoLive = LAAGroupsStore.LiveTurnAttribution(speaker: "laa-cfo")
        XCTAssertTrue(LAASenderRun.streamingContinues(
            previous: prev, liveAttribution: cfoLive, startedAt: within,
            inGroup: true, groupMain: LAAGroup.monet, calendar: utcCalendar
        ))
        XCTAssertFalse(LAASenderRun.streamingContinues(
            previous: prev, liveAttribution: cfoLive, startedAt: beyond,
            inGroup: true, groupMain: LAAGroup.monet, calendar: utcCalendar
        ))

        let ownerNoteLive = LAAGroupsStore.LiveTurnAttribution(speaker: "laa-cfo", isOwnerNote: true)
        XCTAssertFalse(LAASenderRun.streamingContinues(
            previous: prev, liveAttribution: ownerNoteLive, startedAt: within,
            inGroup: true, groupMain: LAAGroup.monet, calendar: utcCalendar
        ))

        let decisionLive = LAAGroupsStore.LiveTurnAttribution(speaker: "laa-cfo", sourceKind: .decisionBoard)
        XCTAssertFalse(LAASenderRun.streamingContinues(
            previous: prev, liveAttribution: decisionLive, startedAt: within,
            inGroup: true, groupMain: LAAGroup.monet, calendar: utcCalendar
        ))

        let invalidLive = LAAGroupsStore.LiveTurnAttribution(speaker: nil, speakerInvalid: true)
        XCTAssertFalse(LAASenderRun.streamingContinues(
            previous: prev, liveAttribution: invalidLive, startedAt: within,
            inGroup: true, groupMain: LAAGroup.monet, calendar: utcCalendar
        ))
    }

    // MARK: - MessageBubble Equatable & OfflineCachedMessage round-trip

    func testMessageBubbleEquatableIncludesHeaderAndGroupContext() {
        let msg = makeAssistant("eq-1", speaker: "laa-cfo")
        let a = MessageBubble(message: msg, gatewayResolver: nil, laaSenderContinues: false, laaIsGroupChat: true, laaGroupMain: LAAGroup.monet)
        let b = MessageBubble(message: msg, gatewayResolver: nil, laaSenderContinues: true, laaIsGroupChat: true, laaGroupMain: LAAGroup.monet)
        let c = MessageBubble(message: msg, gatewayResolver: nil, laaSenderContinues: false, laaIsGroupChat: false, laaGroupMain: nil)
        let d = MessageBubble(message: msg, gatewayResolver: nil, laaSenderContinues: false, laaIsGroupChat: true, laaGroupMain: "laa-cfo")
        let same = MessageBubble(message: msg, gatewayResolver: nil, laaSenderContinues: false, laaIsGroupChat: true, laaGroupMain: LAAGroup.monet)

        XCTAssertEqual(a, same)
        XCTAssertNotEqual(a, b, "changing continues must invalidate MessageBubble.equatable()")
        XCTAssertNotEqual(a, c, "changing group mode must invalidate MessageBubble.equatable()")
        XCTAssertNotEqual(a, d, "changing group main must invalidate MessageBubble.equatable()")
    }

    func testOfflineCachedMessageRoundTripsAttributionAndDecodesLegacyJSON() throws {
        let original = makeAssistant(
            "off-1",
            content: "判断ボード通知",
            timestamp: "2026-11-30T03:39:00Z",
            speaker: "laa-cfo",
            speakerInvalid: false,
            sourceKind: .decisionBoard,
            ownerNote: true
        )
        let cached = try XCTUnwrap(OfflineCachedMessage(original))
        let encoded = try JSONEncoder().encode(cached)
        let decoded = try JSONDecoder().decode(OfflineCachedMessage.self, from: encoded)
        XCTAssertEqual(decoded.laaSpeaker, "laa-cfo")
        XCTAssertEqual(decoded.laaSourceKind, .decisionBoard)
        XCTAssertTrue(decoded.laaOwnerNote)
        XCTAssertFalse(decoded.laaSpeakerInvalid)

        let restored = decoded.chatMessage
        XCTAssertEqual(restored.laaSpeaker, "laa-cfo")
        XCTAssertEqual(restored.laaSourceKind, .decisionBoard)
        XCTAssertTrue(restored.laaOwnerNote)
        XCTAssertFalse(restored.laaSpeakerInvalid)

        // Invalid speaker flag round-trips too.
        let spoofed = makeAssistant("off-2", speaker: nil, speakerInvalid: true)
        let spoofedCached = try XCTUnwrap(OfflineCachedMessage(spoofed))
        let spoofedDecoded = try JSONDecoder().decode(OfflineCachedMessage.self, from: try JSONEncoder().encode(spoofedCached))
        XCTAssertNil(spoofedDecoded.chatMessage.laaSpeaker)
        XCTAssertTrue(spoofedDecoded.chatMessage.laaSpeakerInvalid)

        // Legacy JSON missing new additive fields decodes cleanly.
        let legacyJSON = Data("""
        {
          "id": "legacy-1",
          "role": "assistant",
          "content": "古いキャッシュ",
          "timestamp": "2026-11-29T12:00:00Z",
          "laaSpeaker": "laa-cto"
        }
        """.utf8)
        let legacyDecoded = try JSONDecoder().decode(OfflineCachedMessage.self, from: legacyJSON)
        XCTAssertEqual(legacyDecoded.laaSpeaker, "laa-cto")
        XCTAssertNil(legacyDecoded.laaSourceKind)
        XCTAssertFalse(legacyDecoded.laaOwnerNote)
        XCTAssertFalse(legacyDecoded.laaSpeakerInvalid)

        // Future unknown sourceKind degrades gracefully to nil instead of throwing.
        let futureJSON = Data("""
        {
          "id": "future-1",
          "role": "assistant",
          "content": "未知ソース",
          "timestamp": "2026-11-30T12:00:00Z",
          "laaSourceKind": "future_unknown_kind"
        }
        """.utf8)
        let futureDecoded = try JSONDecoder().decode(OfflineCachedMessage.self, from: futureJSON)
        XCTAssertNil(futureDecoded.laaSourceKind)
    }

    // MARK: - Local cached avatars for all 7 staff

    func testAllSevenStaffAvatarsResolveFromLocalCache() {
        for staff in LAAGroup.eligible where staff.hasAdoptedMascotAssets {
            let profile = LAAGroup.profile(staff)
            XCTAssertNotNil(
                LAAChatsAvatarCache.image(profile: profile),
                "Bundled local avatar must resolve via LAAChatsAvatarCache for \(profile)"
            )
        }
        for provisional in [LAAStaff.cmo, .cpo, .clo] {
            XCTAssertNil(LAAChatsAvatarCache.image(profile: LAAGroup.profile(provisional)))
        }
        // Non-staff / spoofed profiles must never resolve an avatar.
        XCTAssertNil(LAAChatsAvatarCache.image(profile: "laa-fake"))
        XCTAssertNil(LAAChatsAvatarCache.image(profile: "https://example.com/evil.png"))
        XCTAssertNil(LAAChatsAvatarCache.image(profile: "/etc/passwd"))
    }

    // MARK: - All Staff mentions, 3D icon role replacement, speaker inference, owner prefix & CJK bold

    func testAllStaffMentionLinkingReplacesParentheticalRolesAndAddsOwnerLeadingMention() {
        let allStaff = makeGroup()

        // @mention after Japanese punctuation and with trailing parenthetical role
        let linked = LAAGroupChatMentions.linkingMarkdown("承知しました、@Argus（トレードデスク）と「@Iris」に共有します。", group: allStaff)
        XCTAssertTrue(linked.contains("[@Argus](conduit-mention://agent?"), linked)
        XCTAssertTrue(linked.contains("[@Iris](conduit-mention://agent?"), linked)
        XCTAssertFalse(linked.contains("（トレードデスク）"), "Role prose should be replaced by 3D icon badge")

        // Bare staff name + parenthetical role prose becomes inline 3D mascot link
        let bareLinked = LAAGroupChatMentions.linkingMarkdown("Argus（トレードデスク）です。Iris（デザイン）にも確認します。Argus（2点）は別途。", group: allStaff)
        XCTAssertTrue(bareLinked.contains("[Argus](conduit-mention://staff?p=laa-argus)です。"), bareLinked)
        XCTAssertTrue(bareLinked.contains("[Iris](conduit-mention://staff?p=laa-design)にも確認します。"), bareLinked)
        XCTAssertFalse(bareLinked.contains("（トレードデスク）"), bareLinked)
        XCTAssertTrue(bareLinked.contains("Argus（2点）"), "Non-role parenthetical text must stay intact")

        // Unambiguous self-intro attributes to Argus instead of Monet when metadata speaker is nil
        let inferred = LAASender.author(
            speaker: nil,
            conversation: LAAGroup.monet,
            identity: monetIdentity,
            group: allStaff,
            content: "Argus（トレードデスク）です。本日の見通しです。"
        )
        XCTAssertEqual(inferred.profile, "laa-argus")
        XCTAssertEqual(inferred.name, "Argus")

        // Owner message in All Staff gets leading @mention + 3D icon without duplicating existing @mention
        var ownerToArgus = ChatMessage(id: "own-1", role: .user, content: "相場確認して", timestamp: "1")
        ownerToArgus.laaAddressee = "laa-argus"
        let presented = LAAGroupChatMentions.presenting(ownerToArgus, group: allStaff).content
        XCTAssertTrue(presented.hasPrefix("[@Argus](conduit-mention://agent?"), presented)
        XCTAssertTrue(presented.contains("相場確認して"), presented)

        var ownerAlreadyMentioned = ChatMessage(id: "own-2", role: .user, content: "@Argus 相場確認して", timestamp: "2")
        ownerAlreadyMentioned.laaAddressee = "laa-argus"
        let presentedNoDup = LAAGroupChatMentions.presenting(ownerAlreadyMentioned, group: allStaff).content
        XCTAssertEqual(presentedNoDup.components(separatedBy: "@Argus").count - 1, 1, presentedNoDup)
    }

    func testCJKBoldWithFullWidthParensRendersBoldWithoutLiteralAsterisks() {
        let source = "**そのまま進めると外れる条件（異論2点）**を置きます。"
        let parsed = InlineMarkdownContent.parseInlineMarkdown(source)
        let plain = String(parsed.characters)
        XCTAssertFalse(plain.contains("**"), "Bold markers must not render literally: \(plain)")
        XCTAssertFalse(plain.contains("\u{200B}"), "Zero-width helper characters must not leak into rendered text")
        XCTAssertEqual(plain, "そのまま進めると外れる条件（異論2点）を置きます。")
        let boldRuns = parsed.runs.filter { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
        XCTAssertFalse(boldRuns.isEmpty, "Bold span must carry stronglyEmphasized intent")
    }
}
#endif
