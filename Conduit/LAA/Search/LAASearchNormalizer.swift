#if LAA_BUILD
import Foundation
import SwiftUI

/// Japanese query folding shared with bridge/src/search/normalize.mjs. This is
/// intentionally scalar-based: search runs on every keystroke and must not use
/// runtime Regex compilation.
enum LAASearchNormalizer {
    static func normalize(_ text: String, stripProlonged: Bool = false) -> String {
        let folded = (text as NSString).precomposedStringWithCompatibilityMapping.lowercased()
        var output = String.UnicodeScalarView()
        var pendingSpace = false
        for scalar in folded.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                pendingSpace = !output.isEmpty
                continue
            }
            if stripProlonged && scalar.value == 0x30FC { continue }
            if pendingSpace {
                output.append(" ")
                pendingSpace = false
            }
            if scalar.value >= 0x3041 && scalar.value <= 0x3096, let shifted = Unicode.Scalar(scalar.value + 0x60) {
                output.append(shifted)
            } else {
                output.append(scalar)
            }
        }
        return String(output)
    }

    static func tokenize(_ query: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quoted = false
        func push() {
            let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { tokens.append(trimmed) }
            current = ""
        }
        for character in query {
            if character == "\"" {
                if quoted { push(); quoted = false } else { push(); quoted = true }
                continue
            }
            if !quoted && (character.isWhitespace || character == "\u{3000}") { push() }
            else { current.append(character) }
        }
        push()
        return tokens
    }

    static func parseShortRef(_ query: String) -> String? {
        let mapped = (query as NSString).precomposedStringWithCompatibilityMapping.uppercased()
        var compact = ""
        for scalar in mapped.unicodeScalars where scalar != " " && scalar != "-" && scalar != "_" && scalar.value != 0x3000 {
            compact.unicodeScalars.append(scalar)
        }
        guard compact.count >= 2, compact.count <= 6, let letter = compact.first, "TSPRKJF".contains(letter) else { return nil }
        let digits = compact.dropFirst()
        guard digits.allSatisfy({ $0.isNumber }), let number = Int(digits), number > 0, number < 100000 else { return nil }
        return "\(letter)\(number)"
    }

    static func matches(_ query: String, ref: String?, in text: String) -> Bool {
        if let ref, let wanted = parseShortRef(query), LAAWorkRef.normalise(ref) == wanted { return true }
        let haystack = normalize(text, stripProlonged: true)
        return tokenize(normalize(query, stripProlonged: true)).allSatisfy { haystack.contains($0) }
    }

    static func matches(_ query: String, ref: String? = nil, in values: [String?]) -> Bool {
        matches(query, ref: ref, in: values.compactMap { $0 }.joined(separator: "\n"))
    }

    static func snippet(in text: String, query: String, maxLength: Int = 180) -> String {
        let hasSlip = LAASearchInternalFilter.isInternalText(text) && text.contains("RESULT:")
        let slipKeys = ["RESULT:", "REQUEST:", "CHANGED:", "VERIFIED:", "RESIDUAL:", "NEEDS_OWNER:", "MEMORY:"]
        let visible = text.components(separatedBy: .newlines)
            .filter { line in
                if LAASearchInternalFilter.isInternalText(line) { return false }
                if hasSlip {
                    let upper = line.trimmingCharacters(in: .whitespaces).uppercased()
                    if slipKeys.contains(where: { upper.hasPrefix($0) }) { return false }
                }
                return true
            }
            .joined(separator: "\n")
        let oneLine = visible.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !oneLine.isEmpty else { return "" }
        let characters = Array(oneLine)
        guard characters.count > maxLength else { return oneLine }
        let folded = normalize(oneLine, stripProlonged: true)
        var normalizedPosition: String.Index?
        for token in tokenize(normalize(query, stripProlonged: true)) {
            if let range = folded.range(of: token) { normalizedPosition = range.lowerBound; break }
        }
        let centre: Int
        if let normalizedPosition, !folded.isEmpty {
            let ratio = Double(folded.distance(from: folded.startIndex, to: normalizedPosition)) / Double(folded.count)
            centre = Int(Double(characters.count) * ratio)
        } else { centre = 0 }
        let start = max(0, min(centre - maxLength / 3, characters.count - maxLength))
        let part = String(characters[start..<min(characters.count, start + maxLength)])
        return "\(start > 0 ? "…" : "")\(part)\(start + maxLength < characters.count ? "…" : "")"
    }

    static func highlighted(_ text: String, query: String, highlightColor: Color = LAAColor.link) -> AttributedString {
        var attributed = AttributedString(text)
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        for token in tokenize(query) where !token.isEmpty {
            let candidates = highlightCandidates(for: token)
            for candidate in candidates {
                var position = text.startIndex
                while position < text.endIndex,
                      let range = text.range(of: candidate, options: options, range: position..<text.endIndex) {
                    if let lower = AttributedString.Index(range.lowerBound, within: attributed),
                       let upper = AttributedString.Index(range.upperBound, within: attributed) {
                        attributed[lower..<upper].foregroundColor = highlightColor
                    }
                    position = range.upperBound
                }
            }
        }
        return attributed
    }

    private static func highlightCandidates(for token: String) -> [String] {
        let folded = normalize(token)
        var hiragana = String.UnicodeScalarView()
        for scalar in folded.unicodeScalars {
            if scalar.value >= 0x30A1 && scalar.value <= 0x30F6, let shifted = Unicode.Scalar(scalar.value - 0x60) {
                hiragana.append(shifted)
            } else {
                hiragana.append(scalar)
            }
        }
        var seen: Set<String> = []
        return [token, folded, String(hiragana)].filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}
#endif
