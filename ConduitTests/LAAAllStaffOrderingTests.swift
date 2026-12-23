#if LAA_BUILD
import XCTest
@testable import Conduit

@MainActor
final class LAAAllStaffOrderingTests: XCTestCase {
    func testStaleCompactionClonedReplyAfterNewerOwnerMessageIsRepositionedChronologically() {
        // Reproduces the 2026-12-21 All Staff regression:
        // row 238263 (19:35:33 user) followed by cloned stale row 238304 (18:54:09 assistant).
        let t1854: Double = 1797846849.566 // 2026-12-21 18:54:09 JST
        let t1902: Double = 1797847359.0   // 2026-12-21 19:02:39 JST
        let t1935: Double = 1797849333.0   // 2026-12-21 19:35:33 JST

        let rows: [[String: Any]] = [
            ["id": 238133, "role": "user", "content": "19:02 owner message", "timestamp": t1902],
            ["id": 238263, "role": "user", "content": "19:35 owner message", "timestamp": t1935],
            [
                "id": 238304,
                "role": "assistant",
                "content": "18:54 stale owner note",
                "timestamp": t1854,
                "message_uid": "e7771adf833b4572b92964ce67db85f0",
                "display_metadata": [
                    "speaker": "laa-monet",
                    "laa_group": "all-staff",
                    "laa_owner_note": true,
                    "completion_note": ["laa-owner-note:answer:a656021a"]
                ]
            ]
        ]

        let normalized = MessageNormalizer.normalizeMessages(rows.map(AnyCodable.from))
        XCTAssertEqual(normalized.map(\.content), [
            "18:54 stale owner note",
            "19:02 owner message",
            "19:35 owner message",
        ])
    }

    func testDuplicateMessageUidAndCompletionNoteClonesAreSuppressedKeepingEarliest() {
        let t1854: Double = 1797846849.566
        let t1935: Double = 1797849333.0

        let rows: [[String: Any]] = [
            [
                "id": 237106,
                "role": "assistant",
                "content": "18:54 reply",
                "timestamp": t1854,
                "message_uid": "e7771adf833b4572b92964ce67db85f0",
                "display_metadata": [
                    "speaker": "laa-monet",
                    "laa_group": "all-staff",
                    "laa_owner_note": true,
                    "completion_note": ["laa-owner-note:answer:a656021a"]
                ]
            ],
            ["id": 238263, "role": "user", "content": "19:35 owner message", "timestamp": t1935],
            [
                "id": 238304,
                "role": "assistant",
                "content": "18:54 reply",
                "timestamp": t1854,
                "message_uid": "e7771adf833b4572b92964ce67db85f0",
                "display_metadata": [
                    "speaker": "laa-monet",
                    "laa_group": "all-staff",
                    "laa_owner_note": true,
                    "completion_note": ["laa-owner-note:answer:a656021a"]
                ]
            ]
        ]

        let normalized = MessageNormalizer.normalizeMessages(rows.map(AnyCodable.from))
        XCTAssertEqual(normalized.map { Int(Double($0.id) ?? -1) }, [237106, 238263])
        XCTAssertEqual(normalized.map(\.content), ["18:54 reply", "19:35 owner message"])
    }

    func testDuplicateCompletionNoteWithoutMessageUidSuppressesLaterClone() {
        let t1854: Double = 1797846849.566
        let t1935: Double = 1797849333.0

        let rows: [[String: Any]] = [
            [
                "id": "237106",
                "role": "assistant",
                "content": "18:54 completion note",
                "timestamp": t1854,
                "display_metadata": [
                    "completion_note": ["laa-owner-note:answer:a656021a"]
                ]
            ],
            ["id": "238263", "role": "user", "content": "19:35 owner message", "timestamp": t1935],
            [
                "id": "238304",
                "role": "assistant",
                "content": "18:54 completion note",
                "timestamp": t1854,
                "display_metadata": [
                    "completion_note": ["laa-owner-note:answer:a656021a"]
                ]
            ]
        ]

        let normalized = MessageNormalizer.normalizeMessages(rows.map(AnyCodable.from))
        XCTAssertEqual(normalized.map(\.id), ["237106", "238263"])
        XCTAssertEqual(normalized.map(\.content), ["18:54 completion note", "19:35 owner message"])
    }

    func testNormalChronologicalOrderAndSyntheticTimestampsRemainUntouched() {
        let rows: [[String: Any]] = [
            ["id": 1, "role": "user", "content": "first", "timestamp": "t"],
            ["id": 2, "role": "assistant", "content": "second", "timestamp": "t"],
            ["id": 3, "role": "user", "content": "third", "timestamp": "t"],
            ["id": 4, "role": "assistant", "content": "fourth", "timestamp": "t"]
        ]

        let normalized = MessageNormalizer.normalizeMessages(rows.map(AnyCodable.from))
        XCTAssertEqual(normalized.map(\.content), ["first", "second", "third", "fourth"])
    }

    func testChronologicalStabilizationPreservesMergedToolCallOutputs() {
        let t1854: Double = 1797846849.566
        let t1935: Double = 1797849333.0
        let t1936: Double = 1797849360.0

        let rows: [[String: Any]] = [
            ["id": 238263, "role": "user", "content": "19:35 owner request", "timestamp": t1935],
            [
                "id": 238264,
                "role": "assistant",
                "content": "",
                "timestamp": t1936,
                "tool_calls": [
                    ["id": "call_1", "type": "function", "function": ["name": "read_file", "arguments": "{\"path\":\"/tmp/a\"}"]]
                ]
            ],
            [
                "id": 238265,
                "role": "tool",
                "tool_call_id": "call_1",
                "tool_name": "read_file",
                "content": "file-body-ok",
                "timestamp": t1936 + 1
            ],
            [
                "id": 238304,
                "role": "assistant",
                "content": "18:54 stale note",
                "timestamp": t1854,
                "message_uid": "e7771adf833b4572b92964ce67db85f0"
            ]
        ]

        let normalized = MessageNormalizer.normalizeMessages(rows.map(AnyCodable.from))
        XCTAssertEqual(normalized.map(\.role), [.assistant, .user, .tool])
        XCTAssertEqual(normalized.first?.content, "18:54 stale note")
        XCTAssertEqual(normalized.last?.tool?.output, "file-body-ok")
    }

    // MARK: - Joins of separate responses

    private let t1854: Double = 1797846849.566
    private let t1935: Double = 1797849333.0

    private func page(_ rows: [[String: Any]]) -> [ChatMessage] {
        MessageNormalizer.normalizeMessages(rows.map(AnyCodable.from))
    }

    private func row(_ id: Int, _ role: String, _ text: String, _ time: Double, uid: String? = nil) -> [String: Any] {
        var row: [String: Any] = ["id": id, "role": role, "content": text, "timestamp": time]
        row["message_uid"] = uid ?? "uid-\(id)"
        return row
    }

    private func ids(_ rows: [ChatMessage]) -> [Int] { rows.map { Int(Double($0.id) ?? -1) } }

    /// The newest page starts with a reply whose slot compaction moved past
    /// the owner message that followed it; that message is on the older page.
    func testOlderPageMovesTheHeldStaleReplyAboveItsNewerOwnerMessage() throws {
        let held = page([
            row(238194, "assistant", "19:11 reply", t1935 - 1_421),
            row(238400, "assistant", "19:40 reply", t1935 + 300)
        ])
        let older = page([
            row(237500, "user", "19:10 question", t1935 - 1_500),
            row(237568, "user", "19:15 question", t1935 - 1_188),
            row(237600, "assistant", "19:16 reply", t1935 - 1_100)
        ])
        let landed = try XCTUnwrap(PersistedTranscriptWindow.mergingOlderPage(older, onto: held))
        XCTAssertEqual(ids(landed.rows), [237500, 238194, 237568, 237600, 238400])
        XCTAssertEqual(landed.pageCount, 4, "The page region ends after its own newest row")
    }

    func testMovedReplyKeepsItsReasoningAndToolRows() throws {
        var stale = row(238194, "assistant", "19:11 reply", t1935 - 1_421)
        stale["reasoning"] = "thinking"
        stale["tool_calls"] = [["id": "call_9", "type": "function", "function": ["name": "read_file", "arguments": "{}"]]]
        let held = page([stale, [
            "id": 238195, "role": "tool", "tool_call_id": "call_9", "tool_name": "read_file", "content": "ok",
            "timestamp": t1935 - 1_420, "message_uid": "uid-238195"
        ]])
        XCTAssertEqual(held.map(\.role), [.reasoning, .assistant, .tool])
        XCTAssertEqual(Set(held.map(\.laaMessageUID)), ["uid-238194"])
        let older = page([row(237568, "user", "19:15 question", t1935 - 1_188)])
        let landed = try XCTUnwrap(PersistedTranscriptWindow.mergingOlderPage(older, onto: held))
        XCTAssertEqual(landed.rows.map(\.role), [.reasoning, .assistant, .tool, .user])
        XCTAssertEqual(landed.rows[2].tool?.output, "ok")
    }

    /// Compaction gives a kept row a new id and the same `message_uid`.
    func testReinsertedCopyReplacesTheHeldRowAtItsOwnPlace() {
        let held = page([
            row(237106, "assistant", "18:54 reply", t1854, uid: "e7771adf"),
            row(238263, "user", "19:35 owner message", t1935),
            row(238280, "assistant", "19:36 reply", t1935 + 60)
        ])
        let appended = held + page([row(238304, "assistant", "18:54 reply", t1854, uid: "e7771adf")])
        XCTAssertEqual(ids(PersistedTranscriptWindow.laaChronological(appended)), [238304, 238263, 238280])
    }

    /// A refreshed tail starting with a reply that was moved up must not cut
    /// the owner messages between that reply and the rest of the tail.
    func testGraftKeepsOwnerMessagesBelowAMovedReply() throws {
        let tailRows = [
            row(238194, "assistant", "19:11 reply", t1935 - 1_421),
            row(238400, "assistant", "19:40 reply", t1935 + 300)
        ]
        let older = page([
            row(237500, "user", "19:10 question", t1935 - 1_500),
            row(237568, "user", "19:15 question", t1935 - 1_188)
        ])
        let previous = try XCTUnwrap(PersistedTranscriptWindow.mergingOlderPage(older, onto: page(tailRows))).rows
        XCTAssertEqual(ids(previous), [237500, 238194, 237568, 238400])
        var window = PersistedTranscriptWindowState(
            requestedSessionID: "s", profile: "laa-monet", pageSize: 120, resolvedSessionID: "s",
            runtimeSessionID: "s", nextOffset: 2, canLoadEarlier: true, hasBackfilledPrefix: true
        )
        let refreshed = page(tailRows + [row(238500, "user", "19:50 question", t1935 + 900)])
        var transcript = previous
        for _ in 0..<2 {
            let grafted = PersistedTranscriptWindow.grafting(refreshedTail: refreshed, ontoBackfilled: transcript, window: window)
            XCTAssertTrue(grafted.grafted)
            XCTAssertEqual(ids(grafted.messages), [237500, 238194, 237568, 238400, 238500])
            transcript = grafted.messages
        }
        // Without a moved reply the graft anchors on the tail's first row, as before.
        window.hasBackfilledPrefix = true
        let plain = page([row(1, "user", "a", 1_000), row(2, "assistant", "b", 1_001), row(3, "user", "c", 1_002)])
        let kept = PersistedTranscriptWindow.grafting(refreshedTail: Array(plain[1...]), ontoBackfilled: plain, window: window)
        XCTAssertEqual(ids(kept.messages), [1, 2, 3])
    }

    /// Live rows carry this device's clock; a skewed clock must not move a
    /// reply above the message it answers.
    func testLiveRowsAndOrderedTranscriptsStayUntouched() {
        let live = [
            ChatMessage(id: "local-1", role: .user, content: "now", timestamp: String(t1935 + 600)),
            ChatMessage(id: "live-1", role: .assistant, content: "streaming", timestamp: String(t1935))
        ]
        XCTAssertEqual(PersistedTranscriptWindow.laaChronological(live), live)
        let ordered = page([
            row(1, "user", "q", t1854), row(2, "assistant", "a", t1854 + 5),
            row(3, "user", "q2", t1935), row(4, "assistant", "a2", t1935 - 10)
        ])
        XCTAssertEqual(PersistedTranscriptWindow.laaChronological(ordered), ordered, "Within the tolerance nothing moves")
        XCTAssertEqual(PersistedTranscriptWindow.laaChronological(ordered + live), ordered + live)
    }
}
#endif
