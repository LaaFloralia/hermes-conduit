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
}
#endif
