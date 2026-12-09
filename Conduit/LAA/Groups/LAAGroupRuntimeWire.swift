#if LAA_BUILD
import Foundation

/// Pure wire decoders and report-merge rules for LAA group and staff runtimes.
/// Kept Foundation-only so `scripts/laa/test-group-runtime-wire.swift` compiles
/// and runs directly via `swiftc -D LAA_BUILD` without Xcode or simulators.
enum LAAGroupRuntimeWire {
    struct Runtime: Equatable, Sendable {
        var provider: String?
        var model: String?
        var effort: String?

        init(provider: String? = nil, model: String? = nil, effort: String? = nil) {
            self.provider = LAAGroupRuntimeWire.clean(provider)
            self.model = LAAGroupRuntimeWire.clean(model)
            self.effort = LAAGroupRuntimeWire.clean(effort)
        }

        var isEmpty: Bool {
            provider == nil && model == nil && effort == nil
        }
    }

    static func clean(_ raw: Any?) -> String? {
        guard let string = raw as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func parseRuntime(_ raw: Any?) -> Runtime? {
        guard let object = raw as? [String: Any] else { return nil }
        let parsed = Runtime(
            provider: clean(object["provider"]),
            model: clean(object["model"]),
            effort: clean(object["effort"])
        )
        return parsed.isEmpty ? nil : parsed
    }

    /// Decodes per-profile runtimes from a `laa.groups.list` payload.
    /// Reads canonical `staff[*]` (`profile` + `runtime`) first, then fills
    /// any missing profile from the legacy top-level `runtime` map. All-empty
    /// entries are dropped.
    static func staffRuntimes(listing: [String: Any]) -> [String: Runtime] {
        var result: [String: Runtime] = [:]
        if let staff = listing["staff"] as? [Any] {
            for item in staff {
                guard let row = item as? [String: Any],
                      let profile = clean(row["profile"]),
                      let runtime = parseRuntime(row["runtime"]) else { continue }
                result[profile] = runtime
            }
        }
        if let legacy = listing["runtime"] as? [String: Any] {
            for (rawProfile, rawRuntime) in legacy {
                guard let profile = clean(rawProfile),
                      result[profile] == nil,
                      let runtime = parseRuntime(rawRuntime) else { continue }
                result[profile] = runtime
            }
        }
        return result
    }

    /// Decodes the current runtime from a `laa.groups.member_options` payload.
    /// Prefers the canonical nested `runtime` object and falls back to legacy
    /// top-level flat `provider`/`model`/`effort` keys when `runtime` is absent
    /// or empty.
    static func memberOptionsRuntime(_ payload: [String: Any]) -> Runtime {
        if let nested = parseRuntime(payload["runtime"]) {
            return nested
        }
        return Runtime(
            provider: clean(payload["provider"]),
            model: clean(payload["model"]),
            effort: clean(payload["effort"])
        )
    }

    /// Resolves the provider for a `LAAChatRuntime.apply` report.
    /// Keeps `previousProvider` (when non-empty) if the incoming report is for
    /// the same session and same model and carries no provider; otherwise uses
    /// the incoming report's provider (trimmed, empty -> nil).
    static func reportProvider(
        previousSessionID: String?,
        previousModel: String?,
        previousProvider: String?,
        sessionID: String?,
        model: String?,
        provider: String?
    ) -> String? {
        if let incomingProvider = clean(provider) {
            return incomingProvider
        }
        guard let cleanSession = clean(sessionID),
              cleanSession == clean(previousSessionID),
              let cleanModel = clean(model),
              cleanModel == clean(previousModel),
              let cleanPrevProvider = clean(previousProvider) else {
            return nil
        }
        return cleanPrevProvider
    }
}
#endif
