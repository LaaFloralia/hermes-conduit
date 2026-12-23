#if LAA_BUILD
import XCTest
@testable import Conduit

/// R2 intentionally stopped inferring failures from English assistant text.
@MainActor
final class LAAFailedTurnCopyTests: XCTestCase {
    func testSavedFailedTurnUsesDisplayMetadataOnly() {
        let prose = "This turn did not complete. Some actions may already have run; verify their effects before resending."
        let rows: [[String: Any]] = [
            ["role": "assistant", "text": prose, "display_kind": "failed_turn", "failure_class": "model_unavailable"],
            // Hermes types every boundary row it writes; one without a class still reads in Japanese.
            ["role": "assistant", "text": prose, "display_kind": "failed_turn"],
            ["role": "assistant", "text": prose]
        ]
        XCTAssertEqual(MessageNormalizer.normalizeMessages(rows.map(AnyCodable.from)).map(\.content),
                       [ChatRuntimeFailure(.modelUnavailable).localizedDescription,
                        ChatRuntimeFailure(.internal).localizedDescription, prose])
    }

    /// 2026-12-23 08:05: three staff chats ended with `failure_reason=billing`
    /// (the subscription window was spent) and read as an unknown failure.
    func testGatewayFailureReasonsKeepTheirMeaning() {
        let expected: [String: ChatRuntimeFailure.Code] = [
            "billing": .quotaExhausted, "rate_limit": .quotaExhausted, "upstream_rate_limit": .quotaExhausted,
            "model_not_found": .modelUnavailable, "model_entitlement": .modelUnavailable,
            "timeout": .timeout, "overloaded": .runtimeUnavailable, "gateway_connection": .runtimeUnavailable,
            "context_overflow": .contextOverflow, "payload_too_large": .contextOverflow,
            "owner_reply_withheld": .replyWithheld, "session_busy": .rejected,
            // The outcome is open: the notice must keep asking to check for finished actions.
            "laa_pi_no_replay": .internal, "server_error": .internal, "loop_error": .internal, "unknown": .internal
        ]
        for (reason, code) in expected {
            let live = HermesChatFailure.terminal(type: "message.complete", payload: [
                "status": .string("error"), "failure_reason": .string(reason)
            ])
            XCTAssertEqual(live?.code, code, "live \(reason)")
            let saved = MessageNormalizer.normalizeMessages([AnyCodable.from([
                "role": "assistant", "text": "Your request was not processed.", "display_kind": "failed_turn",
                "display_metadata": ["error_surface": ["layer": "provider", "code": reason, "retryable": false]]
            ] as [String: Any])])
            XCTAssertEqual(saved.map(\.content), [ChatRuntimeFailure(code).localizedDescription], "saved \(reason)")
        }
    }

    func testLiveFailureUsesStatusAndCodeInsteadOfText() {
        let prose = "Your request was not processed. Send it again if you still want me to carry it out."
        func parse(_ payload: [String: Any]) -> StreamEvent? {
            StreamEventParser.parse(params: AnyCodable.from(["type": "message.complete", "session_id": "fixture", "payload": payload]))
        }
        guard case .messageError(_, let message) = parse(["status": "failed", "failure_class": "tool_failed", "text": prose]) else {
            return XCTFail("Expected the structured failure")
        }
        XCTAssertEqual(message, ChatRuntimeFailure(.toolFailed).localizedDescription)
        // The gateway's own terminal status for a failed turn is "error" (prompt_turn.py).
        guard case .messageError(_, let untyped) = parse(["status": "error", "text": prose]) else {
            return XCTFail("Expected the status-only failure")
        }
        XCTAssertEqual(untyped, ChatRuntimeFailure(.internal).localizedDescription)
        guard case .messageComplete(_, _, let retained, _, _) = parse(["text": prose]) else {
            return XCTFail("Unmarked prose must stay a normal reply")
        }
        XCTAssertEqual(retained, prose)
    }

    /// The typed notice stays first; the gateway's machine `error` field is
    /// shown under it verbatim, so a guard's refusal says what to do next.
    func testLiveFailureShowsGatewayReasonUnderNotice() {
        let prose = "Something went wrong. Your message was not answered.\nDetails: x\nTry again."
        func parse(_ type: String, _ payload: [String: Any]) -> StreamEvent? {
            StreamEventParser.parse(params: AnyCodable.from(["type": type, "session_id": "fixture", "payload": payload]))
        }
        let guardText = "この会話にはローカルツールの履歴が含まれるため、非機密専用のColabモデルへ送信できません。Colabモデルを使う場合は新しい会話を開くか、Mac miniローカルの無検閲モデルを選んでください。"
        let notice = ChatRuntimeFailure(.internal).localizedDescription
        guard case .messageError(_, let shown) = parse("message.complete", [
            "status": "error", "text": prose, "error": guardText, "recoverable": true,
            "error_surface": ["layer": "provider", "code": "unknown", "retryable": true]
        ]) else { return XCTFail("Expected the failure") }
        XCTAssertEqual(shown, notice + "\n理由：" + guardText)
        XCTAssertFalse(shown.contains("Your message was not answered"))

        // Classification still reads machine fields only: a typed class keeps its notice.
        guard case .messageError(_, let typed) = parse("message.complete", [
            "status": "failed", "failure_class": "model_unavailable", "error": "404 model not found"
        ]) else { return XCTFail("Expected the typed failure") }
        XCTAssertEqual(typed, ChatRuntimeFailure(.modelUnavailable).localizedDescription + "\n理由：404 model not found")

        // A nested provider object, collapsed whitespace, capped length.
        let long = "Error code: 400\n\n  " + String(repeating: "a", count: 400)
        guard case .messageError(_, let capped) = parse("message.complete", [
            "status": "error", "error": ["message": long]
        ]) else { return XCTFail("Expected the nested failure") }
        let reason = capped.components(separatedBy: "\n理由：").last
        XCTAssertEqual(reason?.count, HermesChatFailure.reasonLimit)
        XCTAssertEqual(reason?.hasPrefix("Error code: 400 aaa"), true)
        XCTAssertEqual(reason?.hasSuffix("…"), true)
        XCTAssertEqual(capped.components(separatedBy: "\n").count, 2)

        // An `error` event's message; an empty one adds nothing.
        guard case .messageError(_, let refused) = parse("error", ["message": "Context injection refused."]) else {
            return XCTFail("Expected the error event")
        }
        XCTAssertEqual(refused, notice + "\n理由：Context injection refused.")
        guard case .messageError(_, let bare) = parse("error", ["message": "  \n "]) else {
            return XCTFail("Expected the bare error event")
        }
        XCTAssertEqual(bare, notice)

        // An interrupted turn stays an interruption, with no reason line.
        guard case .messageInterrupted = parse("message.complete", ["status": "interrupted", "error": "stopped"]) else {
            return XCTFail("Expected the interruption")
        }
    }

    func testOwnerReplyWithheldMapsAndRendersConsistentNotice() {
        let expectedNotice = "安全確認のため、応答の表示を控えました。"
        XCTAssertEqual(ChatRuntimeFailure(.replyWithheld).localizedDescription, expectedNotice)
        XCTAssertEqual(LAAChatRuntimeCopy.failureNotice(.init(.replyWithheld)), expectedNotice)
        XCTAssertNotEqual(expectedNotice, ChatRuntimeFailure(.internal).localizedDescription)
        XCTAssertFalse(expectedNotice.contains("owner_reply_withheld"))

        // Direct, nested error_surface, and case-insensitive mappings all resolve to .replyWithheld.
        let directPayloads: [[String: Any]] = [
            ["code": "owner_reply_withheld"],
            ["code": "OWNER_REPLY_WITHHELD"],
            ["failure_reason": "owner_reply_withheld"],
            ["failure_class": "owner_reply_withheld"],
            ["code": "reply_withheld"],
            ["error": ["code": "owner_reply_withheld"]],
            ["status": "error", "error_surface": ["layer": "runtime", "code": "owner_reply_withheld", "retryable": false]],
        ]
        for raw in directPayloads {
            let payload = AnyCodable.from(raw).objectValue ?? [:]
            XCTAssertEqual(HermesChatFailure.failure(payload).code, .replyWithheld, "Expected .replyWithheld for \(raw)")
        }

        // Live message.complete frame emitted by Hermes tui_gateway.
        func parse(_ payload: [String: Any]) -> StreamEvent? {
            StreamEventParser.parse(params: AnyCodable.from(["type": "message.complete", "session_id": "fixture", "payload": payload]))
        }
        guard case .messageError(_, let bareLive) = parse([
            "status": "error",
            "recoverable": false,
            "error_surface": ["layer": "runtime", "code": "owner_reply_withheld", "retryable": false]
        ]) else {
            return XCTFail("Expected live owner_reply_withheld error")
        }
        XCTAssertEqual(bareLive, expectedNotice)

        let safeReason = "条件が未確定のため返答を保留しました。"
        guard case .messageError(_, let reasonedLive) = parse([
            "status": "error",
            "text": safeReason,
            "error": safeReason,
            "recoverable": false,
            "error_surface": ["layer": "runtime", "code": "owner_reply_withheld", "retryable": false]
        ]) else {
            return XCTFail("Expected live owner_reply_withheld error with safe reason")
        }
        XCTAssertEqual(reasonedLive, expectedNotice + "\n理由：" + safeReason)

        // Persisted failed_turn rows (both object and JSON-string display_metadata).
        let jsonMetadata = #"{"error":"Withheld.","error_surface":{"layer":"runtime","code":"owner_reply_withheld","retryable":false}}"#
        let rows: [[String: Any]] = [
            [
                "role": "assistant",
                "content": "Withheld.",
                "display_kind": "failed_turn",
                "finish_reason": "error",
                "display_metadata": [
                    "error": "Withheld.",
                    "error_surface": ["layer": "runtime", "code": "owner_reply_withheld", "retryable": false]
                ]
            ],
            [
                "role": "assistant",
                "content": "Withheld.",
                "display_kind": "failed_turn",
                "finish_reason": "error",
                "display_metadata": jsonMetadata
            ]
        ]
        XCTAssertEqual(MessageNormalizer.normalizeMessages(rows.map(AnyCodable.from)).map(\.content),
                       [expectedNotice, expectedNotice])
    }

    func testExistingFailureCodeMappingsRemainIntact() {
        let stringCases: [([String: Any], ChatRuntimeFailure.Code)] = [
            (["code": "rate_limit"], .quotaExhausted),
            (["code": "rate_limited"], .quotaExhausted),
            (["code": "insufficient_quota"], .quotaExhausted),
            (["quota_exhausted": true], .quotaExhausted),
            (["code": "model_not_found"], .modelUnavailable),
            (["code": "unsupported_model"], .modelUnavailable),
            (["code": "cancelled"], .interrupted),
            (["code": "keyboardinterrupt"], .interrupted),
            (["code": "request_timeout"], .timeout),
            (["code": "deadline_exceeded"], .timeout),
            (["code": "context_length_exceeded"], .contextOverflow),
            (["code": "prompt_too_long"], .contextOverflow),
            (["code": "tool_error"], .toolFailed),
            (["code": "tool_execution_failed"], .toolFailed),
            (["code": "connection_error"], .runtimeUnavailable),
            (["code": "service_unavailable"], .runtimeUnavailable),
            (["code": "overloaded"], .runtimeUnavailable),
            (["code": "busy"], .rejected),
            (["code": "steer_rejected"], .rejected),
            (["code": "invalid_params"], .rejected),
            (["status": "error", "error_surface": ["layer": "provider", "code": "unknown", "retryable": true]], .internal),
            (["code": "unrecognized_code"], .internal),
        ]
        for (raw, expected) in stringCases {
            let payload = AnyCodable.from(raw).objectValue ?? [:]
            XCTAssertEqual(HermesChatFailure.failure(payload).code, expected, "Mismatch for \(raw)")
        }

        let numberCases: [(Int, ChatRuntimeFailure.Code)] = [
            (402, .quotaExhausted),
            (429, .quotaExhausted),
            (408, .timeout),
            (504, .timeout),
            (-32602, .rejected),
            (4009, .rejected),
            (502, .runtimeUnavailable),
            (503, .runtimeUnavailable),
            (500, .internal),
        ]
        for (number, expected) in numberCases {
            let payload = AnyCodable.from(["code": number]).objectValue ?? [:]
            XCTAssertEqual(HermesChatFailure.failure(payload).code, expected, "Mismatch for code \(number)")
        }
    }
}
#endif
