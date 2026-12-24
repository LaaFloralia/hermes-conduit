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
        let rawRows = try decoder.decode(Listing.self, from: JSONSerialization.data(withJSONObject: value)).staffSettings
        guard !rawRows.isEmpty, Set(rawRows.map(\.profile)).count == rawRows.count,
              rawRows.allSatisfy({ !$0.revision.isEmpty && !$0.choices.isEmpty }) else { throw CocoaError(.coderReadCorrupt) }
        return rawRows.map { $0.canonicalizingChoices() }
    }

    /// Collapse identical `(provider, model)` choices and drop any conflicting
    /// `(provider, model)` pairs whose capabilities disagree, so `current`,
    /// `selecting`, `params`, and UI pickers behave identically regardless of
    /// server choice ordering.
    private func canonicalizingChoices() -> Self {
        var firstByKey: [String: Choice] = [:]
        var conflicting = Set<String>()
        var unique: [Choice] = []
        for choice in choices {
            let key = choice.provider + "\u{1F}" + choice.model
            var seenEfforts = Set<String>()
            let normalizedEfforts = choice.efforts
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty && $0 != "max" && seenEfforts.insert($0).inserted }
            let normalized = Choice(model: choice.model, provider: choice.provider,
                                    efforts: normalizedEfforts, supportsFast: choice.supportsFast)
            if let existing = firstByKey[key] {
                if existing != normalized { conflicting.insert(key) }
                continue
            }
            firstByKey[key] = normalized
            unique.append(normalized)
        }
        let clean = unique.filter { !conflicting.contains($0.provider + "\u{1F}" + $0.model) }
        return Self(profile: profile, revision: revision, choices: clean,
                    model: model, provider: provider, effort: effort, fast: fast)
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

    /// Only offer pairs valid for every regular employee, never the isolated identity.
    static func commonChoices(_ rows: [Self]) -> [Choice] {
        guard let first = rows.first else { return [] }
        return first.choices.compactMap { choice in
            let efforts = choice.efforts.filter { effort in
                rows.allSatisfy { row in
                    row.choices.contains { $0.model == choice.model && $0.provider == choice.provider && $0.efforts.contains(effort) }
                }
            }
            guard !efforts.isEmpty else { return nil }
            let supportsFast = rows.allSatisfy { row in
                row.choices.contains { $0.model == choice.model && $0.provider == choice.provider && $0.supportsFast }
            }
            return Choice(model: choice.model, provider: choice.provider, efforts: efforts, supportsFast: supportsFast)
        }
    }

    func applying(model: String, provider: String, effort: String, fast: Bool? = nil) -> Self? {
        guard let choice = choices.first(where: { $0.model == model && $0.provider == provider }),
              var next = selecting(choice) else { return nil }
        next.effort = effort
        if let fast { next.fast = fast }
        return next.params == nil ? nil : next
    }

    func filteringChoices(_ isIncluded: (Choice) -> Bool) -> Self {
        Self(profile: profile, revision: revision, choices: choices.filter(isIncluded),
             model: model, provider: provider, effort: effort, fast: fast)
    }

    struct ExcludedChoice: Equatable, Sendable {
        let model: String
        let provider: String
        let reason: String
    }

    /// Choices present in at least one row that are not valid for every row in `rows`.
    static func excludedFromCommon(_ rows: [Self]) -> [ExcludedChoice] {
        guard !rows.isEmpty else { return [] }
        let common = Set(commonChoices(rows).map { $0.provider + "\u{1F}" + $0.model })
        var seen = Set<String>()
        var out: [ExcludedChoice] = []
        for row in rows {
            for choice in row.choices {
                let key = choice.provider + "\u{1F}" + choice.model
                guard !common.contains(key), seen.insert(key).inserted else { continue }
                let missingCount = rows.filter { r in
                    !r.choices.contains { $0.provider == choice.provider && $0.model == choice.model }
                }.count
                let reason = missingCount > 0
                    ? "一部社員（\(missingCount)名）の候補に含まれないため一括変更できません。"
                    : "全社員で共通する推論強度がないため一括変更できません。"
                out.append(ExcludedChoice(model: choice.model, provider: choice.provider, reason: reason))
            }
        }
        return out
    }

    /// Stable canonical ordering matching Employees: Monet first, seated regular employees,
    /// then Monet（無検閲）. Unknown profiles are dropped.
    static func ordered(_ rows: [Self], profileOrder: [String]) -> [Self] {
        let rank = Dictionary(uniqueKeysWithValues: profileOrder.enumerated().map { ($1.lowercased(), $0) })
        return rows.enumerated()
            .compactMap { index, row -> (rank: Int, index: Int, row: Self)? in
                let key = row.profile.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard let pos = rank[key] else { return nil }
                return (pos, index, row)
            }
            .sorted { lhs, rhs in
                lhs.rank != rhs.rank ? lhs.rank < rhs.rank : lhs.index < rhs.index
            }
            .map(\.row)
    }
}
#endif
