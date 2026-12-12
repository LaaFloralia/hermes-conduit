#if LAA_BUILD
import Foundation

/// One profile, not a conversation override. Never guess capabilities from a cached model.
struct LAAStaffModelSetting: Decodable, Identifiable, Equatable, Sendable {
    struct Choice: Decodable, Equatable, Sendable {
        let model: String
        let provider: String
        let efforts: [String]
        let supportsFast: Bool
    }

    let profile: String
    let revision: String
    let choices: [Choice]
    var model: String
    var provider: String
    var effort: String
    var fast: Bool
    var id: String { profile }
    var current: Choice? { choices.first { $0.model == model && $0.provider == provider } }

    static func decode(_ value: Any) throws -> [Self] {
        struct Listing: Decodable { let staffSettings: [LAAStaffModelSetting] }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let rows = try decoder.decode(Listing.self, from: JSONSerialization.data(withJSONObject: value)).staffSettings
        guard !rows.isEmpty, Set(rows.map(\.profile)).count == rows.count,
              rows.allSatisfy({ !$0.revision.isEmpty && !$0.choices.isEmpty }) else { throw CocoaError(.coderReadCorrupt) }
        return rows
    }

    func selecting(_ choice: Choice) -> Self? {
        guard choices.contains(choice), !choice.efforts.isEmpty else { return nil }
        var next = self
        next.model = choice.model
        next.provider = choice.provider
        if !choice.efforts.contains(effort) {
            next.effort = choice.efforts.contains("high") ? "high" : choice.efforts[0]
        }
        next.fast = fast && choice.supportsFast
        return next
    }

    var params: [String: Any]? {
        guard let current, current.efforts.contains(effort), !fast || current.supportsFast else { return nil }
        return ["profile": profile, "model": model, "provider": provider, "effort": effort,
                "fast": fast, "revision": revision]
    }

    func confirms(_ requested: Self) -> Bool {
        profile == requested.profile && model == requested.model && provider == requested.provider
            && effort == requested.effort && fast == requested.fast
    }
}
#endif
