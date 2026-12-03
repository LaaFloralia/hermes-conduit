#if LAA_BUILD
import XCTest
@testable import Conduit

/// A message sent just before the app stopped is settled, not re-offered,
/// when Hermes's saved conversation already holds it (2026-11-14 crash).
@MainActor
final class LAAUnknownDeliveryTests: XCTestCase {
    private func row(_ id: String, _ role: MessageRole, _ text: String) -> ChatMessage {
        ChatMessage(id: id, role: role, content: text, rawContent: nil, timestamp: "2026-11-14T21:48:43", author: nil, attachments: nil)
    }

    private let sent = "基本はOpasでやって、DotsのせっとあっぷだけMythosで続けて"

    func testTheNewestSavedOwnerRowWithTheSameWordsMeansItArrived() {
        let rows = [row("1", .user, "前の依頼"), row("2", .assistant, "是。"), row("3", .user, sent), row("4", .reasoning, "考え中")]
        XCTAssertTrue(LAAUnknownDelivery.landed(sent + "\n", messages: rows, durableIDs: ["1", "2", "3"]))
    }

    func testARowThatIsOnlyOnScreenProvesNothing() {
        // The optimistic bubble the app drew itself is not Hermes's copy.
        let rows = [row("1", .user, "前の依頼"), row("local-1", .user, sent)]
        XCTAssertFalse(LAAUnknownDelivery.landed(sent, messages: rows, durableIDs: ["1"]))
    }

    func testAShortOldMessageDoesNotCountWhenANewerOneFollows() {
        // "続けて" repeats by chance; without a reservation time only the
        // newest owner row can carry it.
        let rows = [row("1", .user, "続けて"), row("2", .assistant, "是。"), row("3", .user, "別の依頼")]
        XCTAssertFalse(LAAUnknownDelivery.landed("続けて", messages: rows, durableIDs: ["1", "2", "3"]))
    }

    func testALongMessageFollowedByLaterTurnsStillArrived() {
        // MacBook, 2026-11-15: the 20:11 message stayed "unconfirmed" while
        // later owner messages and background notices followed it.
        let rows = [row("1", .user, sent), row("2", .assistant, "是。"),
                    row("3", .user, "[IMPORTANT: Background process completed]"), row("4", .user, "別の依頼")]
        XCTAssertTrue(LAAUnknownDelivery.landed(sent, messages: rows, durableIDs: ["1", "2", "3", "4"]))
    }

    private func dated(_ id: String, _ text: String, _ stamp: String) -> ChatMessage {
        ChatMessage(id: id, role: .user, content: text, rawContent: nil, timestamp: stamp, author: nil, attachments: nil)
    }

    func testWithAReservationTimeAnySavedCopyAfterItArrived() {
        let reserved = MessageTimestampFormatter.date(from: "2026-11-14T11:11:50Z")!
        let rows = [dated("1", "続けて", "2026-11-14T11:11:56Z"), dated("2", "別の依頼", "2026-11-14T12:49:54Z")]
        XCTAssertTrue(LAAUnknownDelivery.landed("続けて", reservedAt: reserved, messages: rows, durableIDs: ["1", "2"]))
    }

    func testWithAReservationTimeACopyFromBeforeItProvesNothing() {
        // The same words sent an hour earlier are a different message.
        let reserved = MessageTimestampFormatter.date(from: "2026-11-14T12:48:40Z")!
        let rows = [dated("1", sent, "2026-11-14T11:11:56Z"), dated("2", "別の依頼", "2026-11-14T11:30:00Z")]
        XCTAssertFalse(LAAUnknownDelivery.landed(sent, reservedAt: reserved, messages: rows, durableIDs: ["1", "2"]))
    }

    func testANewReservationRecordsItsTime() {
        let store = ComposerDraftStore(capacity: 8, fileURL: nil)
        let key = ComposerDraftKey(profile: "laa-monet", sessionID: "s1", dashboardID: UUID())
        let item = ComposerDraftStore.Submission(id: UUID(), key: key, dashboardID: key.dashboardID!,
                                                 draft: ComposerDraft(text: sent, attachments: [], replyReference: nil),
                                                 pendingSendID: nil)
        let before = Date()
        XCTAssertTrue(store.beginSubmission(item, clearingDraft: true))
        store.markSubmissionUnknown(item.id)
        let stamp = try? XCTUnwrap(store.unknownSubmissions.first?.reservedAt)
        XCTAssertNotNil(stamp)
        XCTAssertGreaterThanOrEqual((stamp ?? .distantPast).timeIntervalSince(before), -1)
    }

    func testAQuotedReplyKeepsTheWordsAtItsEnd() {
        let rows = [row("1", .user, "> 引用した文\n\n" + sent)]
        XCTAssertTrue(LAAUnknownDelivery.landed(sent, messages: rows, durableIDs: ["1"]))
        XCTAssertFalse(LAAUnknownDelivery.landed("", messages: rows, durableIDs: ["1"]))
    }

    func testASettledSubmissionLeavesTheUnknownList() {
        let store = ComposerDraftStore(capacity: 8, fileURL: nil)
        let key = ComposerDraftKey(profile: "laa-monet", sessionID: "s1", dashboardID: UUID())
        let item = ComposerDraftStore.Submission(id: UUID(), key: key, dashboardID: key.dashboardID!,
                                                 draft: ComposerDraft(text: sent, attachments: [], replyReference: nil),
                                                 pendingSendID: nil)
        XCTAssertTrue(store.beginSubmission(item, clearingDraft: true))
        store.markSubmissionUnknown(item.id)
        XCTAssertEqual(store.unknownSubmissions.map(\.id), [item.id])
        XCTAssertTrue(store.finishSubmission(item.id, restoring: false))
        XCTAssertTrue(store.unknownSubmissions.isEmpty)
    }

    func testAlreadySentInCachedTranscriptDetectsDistinctiveAllStaffPromptAndIgnoresShortDrafts() {
        let oldPrompt = "ちょっとまだAIUrtraに余裕があるので、全要件が完了したら下記を進めて"
        let prefixed = "[LAAグループ「All Staff」での発言です。宛先: Monet][議長ルール: 通常返信]\n\n" + oldPrompt
        let rows = [
            row("1", .user, prefixed),
            row("2", .assistant, "承知しました。"),
            row("3", .user, "はい"),
        ]
        XCTAssertTrue(LAAUnknownDelivery.alreadySentInCachedTranscript(oldPrompt, messages: rows))
        XCTAssertTrue(LAAUnknownDelivery.landed(oldPrompt, messages: rows, durableIDs: ["1", "2", "3"]))
        // Short replies must not be spuriously pruned when user intentionally types them again.
        XCTAssertFalse(LAAUnknownDelivery.alreadySentInCachedTranscript("はい", messages: rows))
        XCTAssertFalse(LAAUnknownDelivery.alreadySentInCachedTranscript("まったく別の新しい依頼です、よろしくお願いします", messages: rows))
    }

    func testBeginSubmissionClearsEquivalentAliasKeysAtomically() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("drafts.json")
        let dashboardID = UUID()
        let durableKey = ComposerDraftKey(profile: "laa-monet", sessionID: "20261202_100914_8144ae", dashboardID: dashboardID)
        let runtimeKey = ComposerDraftKey(profile: "laa-monet", sessionID: "rt_allstaff_alias", dashboardID: dashboardID)
        let otherChatKey = ComposerDraftKey(profile: "laa-cto", sessionID: "other_session", dashboardID: dashboardID)

        let store = ComposerDraftStore(capacity: 12, fileURL: url)
        XCTAssertTrue(store.save(ComposerDraft(text: "stale pre-edit copy on durable key", attachments: []), for: durableKey))
        XCTAssertTrue(store.save(ComposerDraft(text: "final edited prompt on runtime key", attachments: []), for: runtimeKey))
        XCTAssertTrue(store.save(ComposerDraft(text: "unrelated draft for Ada", attachments: []), for: otherChatKey))

        let submission = ComposerDraftStore.Submission(
            id: UUID(),
            key: runtimeKey,
            dashboardID: dashboardID,
            draft: ComposerDraft(text: "final edited prompt on runtime key", attachments: []),
            pendingSendID: nil
        )
        XCTAssertTrue(store.beginSubmission(submission, clearingDraft: true, additionalClearedKeys: [durableKey]))
        XCTAssertTrue(store.finishSubmission(submission.id, restoring: false))

        let relaunched = ComposerDraftStore(capacity: 12, fileURL: url)
        XCTAssertFalse(relaunched.hasDraft(for: runtimeKey))
        XCTAssertFalse(relaunched.hasDraft(for: durableKey), "durable alias key must be cleared with runtime submission")
        XCTAssertEqual(relaunched.draft(for: otherChatKey).text, "unrelated draft for Ada", "other chats stay untouched")
    }
}
#endif
