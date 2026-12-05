#if LAA_BUILD
import Foundation

/// Friendly Japanese routine names matching Bridge `DISPLAY_NAMES` with clean
/// fallback stripping for unmapped/transcript names.
enum LAARoutineDisplayName {
    private static let redundantPrefixes = [
        "Monet｜", "Euler｜", "Merlin｜", "Ada｜", "Morgan｜", "Shannon｜", "Sherlock｜", "Talos｜", "Argus｜",
        "Monet:", "Euler:", "Merlin:", "Ada:", "Morgan:", "Shannon:", "Sherlock:", "Talos:", "Argus:",
        "現職業務｜", "Studio｜", "キャンペーン・助成金｜", "LAA完成 v2｜", "Pokémon GO：", "Pokémon GO:"
    ]

    static func clean(_ raw: String, displayName: String? = nil) -> String {
        if let displayName {
            let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return normalize(raw)
    }

    static func normalize(_ raw: String) -> String {
        var text = raw.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in redundantPrefixes where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            break
        }
        text = text.replacingOccurrences(
            of: "（(?:[A-Za-z0-9._:-]{3,}|毎日[^）]*|全repo[^）]*)）\\s*$",
            with: "",
            options: .regularExpression
        )
        text = text.replacingOccurrences(
            of: "\\(([A-Za-z0-9._:-]{3,})\\)\\s*$",
            with: "",
            options: .regularExpression
        )
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? raw.trimmingCharacters(in: .whitespacesAndNewlines) : cleaned
    }

    static func matchCandidates(name: String, displayName: String?, matchNames: [String]?) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        let seeds = (matchNames ?? []) + [displayName ?? "", clean(name, displayName: displayName), normalize(name), name]
        for seed in seeds {
            let trimmed = seed.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            for key in [trimmed.lowercased(), normalize(trimmed).lowercased()] where !key.isEmpty && seen.insert(key).inserted {
                out.append(key)
            }
        }
        return out
    }
}
#endif
