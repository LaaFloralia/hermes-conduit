#if LAA_BUILD
import Foundation

/// Per paired device, for one unfinished New Session. Never stores writing,
/// approvals, an inferred project or a new global model default.
struct LAAWorkLaunchChoices: Codable, Equatable {
    struct Model: Codable, Equatable {
        let id, provider, model, effort: String
        let metered, fast: Bool
        let harness, billing: String?
        let nonConfidential, nonCommercial, onHold: Bool

        init(_ p: LAAWorkSessionOptions.Profile, fast: Bool, harness: String?) {
            id = p.id; provider = p.provider; model = p.model; effort = p.effort
            metered = LAAWorkModelSelection.metered(p); billing = p.billing
            nonConfidential = p.nonConfidential == true; nonCommercial = p.nonCommercial == true
            onHold = p.onHold == true; self.fast = fast && p.fast; self.harness = harness
        }

        /// Disappearing seats and stricter billing/constraints require a new pick;
        /// purely descriptive `billing` copy tweaks on the same seat do not invalidate it.
        func matches(_ p: LAAWorkSessionOptions.Profile) -> Bool {
            guard p.available != false,
                  !LAAModelFilter.isHiddenByPolicy(model: p.model, provider: p.provider) else { return false }
            let current = Self(p, fast: fast, harness: harness)
            guard id == current.id,
                  provider == current.provider,
                  model == current.model,
                  effort == current.effort,
                  fast == current.fast,
                  harness == current.harness,
                  metered == current.metered else { return false }
            if !nonConfidential && current.nonConfidential { return false }
            if !nonCommercial && current.nonCommercial { return false }
            if !onHold && current.onHold { return false }
            return true
        }
    }

    var project: String?
    var model: Model?
    var bypass = true

    func projectID(openedFrom id: String) -> String { id.isEmpty ? (project ?? "") : id }
    private static func key(_ device: String) -> String { "laa.work.launch.choices.\(device)" }
    static func load(_ device: String, in defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: key(device)),
              let choices = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return choices
    }
    func save(_ device: String, in defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key(device)) }
    }
    func consume(_ device: String, in defaults: UserDefaults = .standard) {
        guard self == Self.load(device, in: defaults) else { return }
        defaults.removeObject(forKey: Self.key(device))
    }
}
#endif
