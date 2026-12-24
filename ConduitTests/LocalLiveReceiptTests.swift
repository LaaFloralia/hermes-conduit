#if LAA_BUILD
import XCTest
@testable import Conduit

@MainActor
final class LocalLiveReceiptTests: XCTestCase {
    private let post = #"{"ok":true,"group":"all-staff","speaker":"laa-cto","posted":true,"duplicate":false,"rowId":4,"key":"speech-lab:17"}"#
    private var submissions = 0
    private var spoken: [String] = []

    private func start() async throws -> LocalLiveTurnRunner {
        let runner = LocalLiveTurnRunner(backend: .init(
            resolveChat: { .init(runtimeID: "rt", profile: "laa-cto", isRunning: false) },
            isBusy: { _ in false }, submit: { [weak self] chat, _ in
                self?.submissions += 1
                return .started(runtimeID: chat.runtimeID)
            }, redirect: { _, _ in .notRunning }))
        runner.onDelta = { [weak self] _, text in self?.spoken.append(text) }
        runner.start(turnID: "a", text: "All Staffに共有して")
        for _ in 0..<500 where !runner.isFollowingReply { await Task.yield() }
        XCTAssertTrue(runner.isFollowingReply)
        return runner
    }

    private func stream(_ runner: LocalLiveTurnRunner, _ event: String, _ value: String) throws {
        let json = #"{"type":"tool.\#(event)","session_id":"rt","payload":{"name":"laa_all_staff","tool_id":"tool","context":"display context","args_text":"truncated","output":"summary","\#(event == "start" ? "args" : "result")":\#(value)}}"#
        let raw = try JSONDecoder().decode(AnyCodable.self, from: Data(json.utf8))
        let parsed = try XCTUnwrap(StreamEventParser.parse(params: raw))
        if case .toolStart(_, _, let input, _) = parsed {
            XCTAssertFalse(input?.contains("private fixture") == true)
            XCTAssertTrue(input?.contains("post") == true)
        }
        runner.observe(parsed)
    }

    func testReceiptAndReconnectReplayAreBoundToOneTurnAndOneSpeaker() async throws {
        let runner = try await start()
        runner.observe(.messageDelta(sessionId: "rt", text: "already posted"))
        try stream(runner, "start", #"{"op":"post","key":"speech-lab:17","text":"private fixture"}"#)
        runner.observe(.toolComplete(sessionId: "other", toolName: "laa_all_staff", toolOutput: post, toolID: "tool"))
        XCTAssertEqual(runner.allStaffOutcome, .checking)
        XCTAssertTrue(spoken.isEmpty)
        try stream(runner, "complete", post)
        try stream(runner, "complete", post)
        runner.observe(.messageComplete(sessionId: "rt", messageId: "m", content: "sent", reasoning: nil))
        runner.start(turnID: "a", text: "All Staffに共有して")
        await Task.yield()
        XCTAssertEqual(submissions, 1)
        XCTAssertEqual(runner.allStaffOutcome, .posted(4))
        XCTAssertEqual(spoken, [try XCTUnwrap(LocalLiveReceipt.Outcome.posted(4).line)])
    }

    func testDenialWinsOverSpokenClaim() async throws {
        let runner = try await start()
        try stream(runner, "start", #"{"op":"post"}"#)
        try stream(runner, "complete", #"{"ok":false,"status":"denied"}"#)
        runner.observe(.messageComplete(sessionId: "rt", messageId: "m", content: "posted", reasoning: nil))
        XCTAssertEqual(runner.allStaffOutcome, .denied)
        XCTAssertEqual(spoken, [try XCTUnwrap(LocalLiveReceipt.Outcome.denied.line)])
    }

    func testMissingReceiptAndDelayedCompletionDoNotReportSuccess() async throws {
        let runner = try await start()
        try stream(runner, "start", #"{"op":"post"}"#)
        runner.observe(.messageError(sessionId: "rt", message: "disconnected"))
        try stream(runner, "complete", post)
        XCTAssertEqual(runner.allStaffOutcome, .unconfirmed)
        XCTAssertEqual(spoken, [try XCTUnwrap(LocalLiveReceipt.Outcome.unconfirmed.line)])
    }

    func testOnlyAcknowledgementOrDroppedTurnIsUnconfirmed() async throws {
        let runner = try await start()
        runner.observe(.messageComplete(sessionId: "rt", messageId: "m", content: "posted", reasoning: nil))
        XCTAssertEqual(runner.allStaffOutcome, .unconfirmed)
        XCTAssertEqual(spoken, [try XCTUnwrap(LocalLiveReceipt.Outcome.unconfirmed.line)])
        let next = try await start()
        try stream(next, "start", #"{"op":"post"}"#)
        next.dropTurn()
        try stream(next, "complete", post)
        XCTAssertEqual(next.allStaffOutcome, .unconfirmed)
        XCTAssertEqual(spoken.count, 1)
    }

    func testLookupAndFailClosedCases() {
        var receipt = LocalLiveReceipt()
        receipt.start(id: "get", input: #"{"op":"read"}"#)
        receipt.complete(id: "get", output: #"{"ok":true,"group":"all-staff","count":1,"messages":[{"id":4}]}"#, profile: "laa-cto")
        XCTAssertEqual(receipt.outcome, .read)
        receipt.start(id: "lookup", input: #"{"op":"followups"}"#)
        receipt.complete(id: "lookup", output: #"{"ok":true,"totalMatched":0,"items":[]}"#, profile: "laa-cto")
        XCTAssertEqual(receipt.outcome, .read)
        for value in ["ok", #"{"ok":true}"#, post.replacingOccurrences(of: "laa-cto", with: "laa-cfo"),
                      post.replacingOccurrences(of: "speech-lab:17", with: "other"),
                      post.replacingOccurrences(of: ":4,", with: ":0,")] {
            var item = LocalLiveReceipt()
            item.start(id: "one", input: #"{"op":"post","key":"speech-lab:17"}"#)
            item.complete(id: "one", output: value, profile: "laa-cto")
            XCTAssertEqual(item.outcome, .unconfirmed)
        }
    }

    private let list = #"{"ok":true,"group":"all-staff","count":1,"messages":[{"id":4}]}"#
    private let timeout = #"{"error":"all_staff_timeout","ok":false,"failureClass":"timeout","status":"unconfirmed","retryable":true}"#

    func testRetriedLookupIsAnsweredInsteadOfReportedAsFailed() async throws {
        let runner = try await start()
        runner.observe(.toolStart(sessionId: "rt", toolName: "laa_all_staff", toolInput: #"{"op":"read"}"#, toolID: "first"))
        runner.observe(.toolComplete(sessionId: "rt", toolName: "laa_all_staff", toolOutput: timeout, toolID: "first"))
        XCTAssertEqual(runner.allStaffOutcome, .failed)
        runner.observe(.toolStart(sessionId: "rt", toolName: "laa_all_staff", toolInput: #"{"op":"read"}"#, toolID: "again"))
        runner.observe(.toolComplete(sessionId: "rt", toolName: "laa_all_staff", toolOutput: list, toolID: "again"))
        XCTAssertEqual(runner.allStaffOutcome, .read)
        runner.observe(.messageComplete(sessionId: "rt", messageId: "m", content: "新しい共有は1件です。", reasoning: nil))
        XCTAssertEqual(spoken, ["新しい共有は1件です。"])
    }

    func testFailedLookupNeverSoundsLikeAnUnconfirmedPost() {
        for op in ["read", "followups"] {
            // A pre-tool block arrives as a bare error without `ok`.
            for output in [timeout, #"{"error":"Voice-turn gather limit reached."}"#, "busy"] {
                var receipt = LocalLiveReceipt()
                receipt.start(id: "one", input: #"{"op":"\#(op)"}"#)
                receipt.complete(id: "one", output: output, profile: "laa-cto")
                XCTAssertEqual(receipt.outcome, .failed)
            }
        }
    }

    func testLookupDoesNotClearDenialParallelFailureOrPost() {
        func outcome(op: String, output: String, parallel: Bool = false) -> LocalLiveReceipt.Outcome? {
            var receipt = LocalLiveReceipt()
            receipt.start(id: "one", input: #"{"op":"\#(op)"}"#)
            if parallel { receipt.start(id: "two", input: #"{"op":"read"}"#) }
            receipt.complete(id: "one", output: output, profile: "laa-cto")
            if !parallel { receipt.start(id: "two", input: #"{"op":"read"}"#) }
            receipt.complete(id: "two", output: list, profile: "laa-cto")
            return receipt.outcome
        }
        XCTAssertEqual(outcome(op: "read", output: timeout), .read)
        XCTAssertEqual(outcome(op: "read", output: #"{"ok":false,"status":"denied"}"#), .denied)
        XCTAssertEqual(outcome(op: "read", output: timeout, parallel: true), .failed)
        XCTAssertEqual(outcome(op: "followups", output: timeout), .failed)
        XCTAssertEqual(outcome(op: "post", output: timeout), .unconfirmed)
        XCTAssertEqual(outcome(op: "post", output: #"{"ok":false,"status":"failed"}"#), .failed)
    }
}
#endif
