#if LAA_BUILD
// swiftc -parse-as-library -D LAA_BUILD Conduit/Voice/LocalLive/LocalLiveReceipt.swift Conduit/LAA/Staff/StaffAssets.swift scripts/laa/test-local-live-receipt.swift -o /tmp/test-local-live-receipt && /tmp/test-local-live-receipt
import Foundation

@main struct LocalLiveReceiptFixture {
    private static let list = #"{"ok":true,"group":"all-staff","count":1,"messages":[{"id":4}]}"#
    private static let post = #"{"ok":true,"group":"all-staff","speaker":"laa-cto","posted":true,"duplicate":false,"rowId":4,"key":"k"}"#
    private static let timeout = #"{"ok":false,"error":"all_staff_timeout","failureClass":"timeout","status":"unconfirmed"}"#
    private static let blocked = #"{"error":"Voice-turn gather limit reached."}"#
    private static let denied = #"{"ok":false,"status":"denied"}"#

    private static func expect(_ actual: LocalLiveReceipt.Outcome?, _ wanted: LocalLiveReceipt.Outcome, _ message: String) {
        guard actual == wanted else {
            fputs("FAIL: \(message): \(String(describing: actual))\n", stderr)
            exit(1)
        }
    }

    /// Runs one call, then a read: after it finished, or at the same time.
    private static func outcome(_ op: String, _ output: String, thenRead: Bool = false, parallel: Bool = false) -> LocalLiveReceipt.Outcome? {
        var receipt = LocalLiveReceipt()
        receipt.start(id: "one", input: "{\"op\":\"\(op)\",\"key\":\"k\"}")
        if parallel { receipt.start(id: "two", input: #"{"op":"read"}"#) }
        receipt.complete(id: "one", output: output, profile: "laa-cto")
        if thenRead { receipt.start(id: "two", input: #"{"op":"read"}"#) }
        if thenRead || parallel { receipt.complete(id: "two", output: list, profile: "laa-cto") }
        return receipt.outcome
    }

    static func main() {
        for op in ["read", "followups"] {
            for output in [timeout, blocked, "busy"] { expect(outcome(op, output), .failed, "\(op) failure") }
        }
        expect(outcome("read", timeout, thenRead: true), .read, "retried read is answered")
        expect(outcome("read", denied, thenRead: true), .denied, "denial survives a read")
        expect(outcome("read", timeout, parallel: true), .failed, "parallel failure survives")
        expect(outcome("followups", timeout, thenRead: true), .failed, "another kind of lookup is no retry")
        expect(outcome("post", timeout, thenRead: true), .unconfirmed, "unconfirmed post survives a read")
        expect(outcome("post", blocked), .unconfirmed, "blocked post stays unconfirmed")
        expect(outcome("post", post), .posted(4), "matched post")
        print("Local Live receipt: lookup, retry, denial and post checks passed")
    }
}
#endif
