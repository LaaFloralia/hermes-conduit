#if LAA_BUILD
import Foundation

/// Friendly Japanese routine names matching Bridge `DISPLAY_NAMES` with clean
/// fallback stripping for unmapped/transcript names.
enum LAARoutineDisplayName {
    private static let redundantPrefixes = [
        "Monet｜", "Flora｜", "Kepler｜", "Solon｜", "Ada｜", "Morgan｜", "Shannon｜", "Sherlock｜", "Talos｜", "Argus｜", "Fermi｜", "Iris｜", "Veritas｜", "Euler｜", "Merlin｜",
        "Monet:", "Flora:", "Kepler:", "Solon:", "Ada:", "Morgan:", "Shannon:", "Sherlock:", "Talos:", "Argus:", "Fermi:", "Iris:", "Veritas:", "Euler:", "Merlin:",
        "現職業務｜", "Studio｜", "キャンペーン・助成金｜", "LAA完成 v2｜", "Pokémon GO：", "Pokémon GO:"
    ]

    private static let whitespaceRegex = try! NSRegularExpression(pattern: "\\s+")
    private static let trailingMetadataRegex = try! NSRegularExpression(
        pattern: "[（(](?:[A-Za-z0-9._:-]{3,}|毎日[^）)]*|毎時[^）)]*|毎週[^）)]*|毎月[^）)]*|[月火水木金土日・、]+[\\d:〜～\\-]+|第\\d+[月火水木金土日][^）)]*|\\d+[〜～\\-]\\d+日[^）)]*|直接実行|全repo[^）)]*)[）)]\\s*$"
    )
    private static let dividerLineRegex = try! NSRegularExpression(pattern: "^[-=*_─━]{3,}$")
    private static let tableSeparatorRegex = try! NSRegularExpression(pattern: "^\\|?(?:\\s*:?-{2,}:?\\s*\\|)+\\s*:?-{2,}:?\\s*\\|?$")
    private static let markdownHeadingRegex = try! NSRegularExpression(pattern: "^#{1,6}\\s+")

    private static func replacing(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }

    private static func matches(_ regex: NSRegularExpression, in text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return regex.firstMatch(in: text, range: range) != nil
    }

    static func clean(_ raw: String, displayName: String? = nil) -> String {
        if let displayName {
            let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return normalize(raw)
    }

    static func normalize(_ raw: String) -> String {
        var text = replacing(whitespaceRegex, in: raw, with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in redundantPrefixes where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            break
        }
        text = replacing(trailingMetadataRegex, in: text, with: "")
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? raw.trimmingCharacters(in: .whitespacesAndNewlines) : cleaned
    }

    /// Condenses verbose routine report bodies to essential lines (stripping decorative
    /// dividers and Markdown table separators) so routine cards show routine name + key points.
    static func conciseBody(_ raw: String, maxLines: Int = 5, maxChars: Int = 340) -> (text: String, isTruncated: Bool) {
        let lines = raw.components(separatedBy: .newlines)
        var kept: [String] = []
        var totalChars = 0
        var truncated = false
        for rawLine in lines {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if line.hasPrefix("@image:") || line.hasPrefix("@file:") || line.hasPrefix("MEDIA:") {
                kept.append(line)
                continue
            }
            if matches(dividerLineRegex, in: line) { continue }
            if matches(tableSeparatorRegex, in: line) { continue }
            if line.hasPrefix("|"), line.hasSuffix("|") {
                let cells = line.trimmingCharacters(in: CharacterSet(charactersIn: "|"))
                    .components(separatedBy: "|")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                if cells.isEmpty { continue }
                if cells.count >= 3, ["期限", "項目", "対象", "日付", "名前"].contains(where: { cells[0].contains($0) }) {
                    continue
                }
                line = "・" + cells.prefix(4).joined(separator: " / ")
            } else if let match = markdownHeadingRegex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                      let range = Range(match.range, in: line) {
                let heading = String(line[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if ["概要", "詳細", "まとめ", "サマリー", "Summary", "Details"].contains(heading) { continue }
                line = heading
            }
            if ["以上です。", "以上です", "以上。", "ご確認をお願いします。", "よろしくお願いします。"].contains(line) {
                continue
            }
            if line.hasPrefix("http://") || line.hasPrefix("https://"), !kept.isEmpty {
                continue
            }
            if kept.count >= maxLines || totalChars + line.count > maxChars {
                if kept.isEmpty {
                    kept.append(String(line.prefix(max(1, maxChars - 1))).trimmingCharacters(in: .whitespaces) + "…")
                }
                truncated = true
                break
            }
            kept.append(line)
            totalChars += line.count + 1
        }
        if kept.isEmpty {
            return (raw.trimmingCharacters(in: .whitespacesAndNewlines), false)
        }
        var result = kept.joined(separator: "\n")
        if truncated, !result.hasSuffix("…") {
            result += "…"
        }
        return (result, truncated)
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
