#if LAA_BUILD
import Foundation

/// Speech and assistant prose are not tool outcomes. Bind a receipt to the
/// current runtime, speaker, tool invocation and, when supplied, request key.
struct LocalLiveReceipt {
    enum Outcome: Equatable {
        case checking, read, posted(Int), denied, failed, unconfirmed
        var line: String? {
            switch self {
            case .checking, .read: nil
            case .posted: "All Staffで受領を確認しました。"
            case .denied: "この操作は許可されていません。"
            case .failed: "照会または送信に失敗しました。"
            case .unconfirmed: "All Staffの結果は未確認です。再送していません。"
            }
        }
    }
    private struct Result: Decodable {
        let ok: Bool
        let group, speaker, key, status, failureClass: String?
        let posted, duplicate: Bool?
        let rowId, count, totalMatched: Int?
        let messages, items: [Item]?
        struct Item: Decodable {}
    }
    private struct Invocation {
        var op: String?
        var key: String?
        var outcome: Outcome = .checking
    }
    private var invocations: [String: Invocation] = [:]
    private var requested = false

    var outcome: Outcome? {
        if invocations.isEmpty { return requested ? .checking : nil }
        let results = invocations.values.map(\.outcome)
        for status in [Outcome.denied, .unconfirmed, .failed, .checking] where results.contains(status) { return status }
        return results.first { $0 != .read } ?? .read
    }

    mutating func seal() {
        if requested && invocations.isEmpty { invocations[""] = Invocation(outcome: .unconfirmed) }
        for key in invocations.keys where invocations[key]?.outcome == .checking {
            invocations[key]?.outcome = .unconfirmed
        }
    }

    mutating func expect(_ text: String) {
        let words = text.lowercased().filter { !$0.isWhitespace && $0 != "-" }
        requested = ["allstaff", "オールスタッフ", "全体チャット", "全員チャット"].contains { words.contains($0) }
    }

    mutating func start(id: String?, input: String?) {
        let token = id ?? ""
        guard invocations[token] == nil else { return }
        let args = input.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        invocations[token] = Invocation(op: args?["op"] as? String, key: args?["key"] as? String)
    }

    mutating func complete(id: String?, output: String?, profile: String?) {
        let token = id ?? ""
        guard let invocation = invocations[token], invocation.outcome == .checking else { return }
        invocations[token]?.outcome = .unconfirmed
        guard let output, output.utf8.count <= 32768,
              let result = try? JSONDecoder().decode(Result.self, from: Data(output.utf8)) else { return }
        if !result.ok {
            if result.status == "denied" || result.failureClass == "denied" { invocations[token]?.outcome = .denied }
            else if result.status == "failed" { invocations[token]?.outcome = .failed }
            return
        }
        guard let profile, let staff = LAAStaff(profile: profile), staff != .monetUncensored else { return }
        if invocation.op == "followups" {
            if let items = result.items, let total = result.totalMatched, total >= items.count { invocations[token]?.outcome = .read }
            return
        }
        guard result.group == "all-staff" else { return }
        if invocation.op == "read" {
            if let items = result.messages, result.count == items.count { invocations[token]?.outcome = .read }
            return
        }
        guard !token.isEmpty, invocation.op == "post", result.speaker == profile,
              let row = result.rowId, row > 0, let key = result.key, !key.isEmpty,
              invocation.key == nil || invocation.key == key,
              let posted = result.posted, let duplicate = result.duplicate, posted != duplicate else { return }
        invocations[token]?.outcome = .posted(row)
    }
}
#endif
