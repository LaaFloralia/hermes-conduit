#if LAA_BUILD
import Foundation
import SwiftUI

struct LAADecisionFormattedText: Equatable {
    let blocks: [LAADecisionTextBlock]
    let technicalDetails: [String]
}

enum LAADecisionTextBlock: Equatable {
    case paragraph(String)
    case bulletItem(String)
    case numberedItem(number: String, text: String)

    var text: String {
        switch self {
        case .paragraph(let text), .bulletItem(let text): return text
        case .numberedItem(_, let text): return text
        }
    }

    var isListItem: Bool {
        if case .paragraph = self { return false }
        return true
    }
}

enum LAADecisionInlineSegment: Equatable {
    case text(String)
    case bold(String)
    case code(String)
    case link(label: String, url: URL)
}

/// Decision summaries arrive as plain records: some already have paragraphs,
/// while older ones pack a numbered explanation into one line. This formatter
/// is deliberately small and deterministic: it extracts machine-oriented
/// references, splits readable blocks, and recognizes only the inline markup
/// the board renders.
enum LAADecisionTextFormatter {
    static func format(_ text: String) -> LAADecisionFormattedText {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let extracted = extractTechnicalDetails(from: normalized)
        return LAADecisionFormattedText(blocks: blocks(in: cleanupAfterExtraction(extracted.visible)),
                                        technicalDetails: extracted.details)
    }

    static func inlineSegments(in text: String) -> [LAADecisionInlineSegment] {
        guard !text.isEmpty else { return [] }
        let ns = text as NSString
        let whole = NSRange(location: 0, length: ns.length)
        var segments: [LAADecisionInlineSegment] = []
        var cursor = 0

        func appendPlain(to end: Int) {
            guard end > cursor else { return }
            append(.text(ns.substring(with: NSRange(location: cursor, length: end - cursor))), to: &segments)
        }

        for match in inlinePattern.matches(in: text, range: whole) {
            guard match.range.location >= cursor else { continue }
            appendPlain(to: match.range.location)
            if match.range(at: 1).location != NSNotFound {
                let label = ns.substring(with: match.range(at: 1))
                let target = ns.substring(with: match.range(at: 2))
                if let url = URL(string: target), isSupportedLink(url) {
                    append(.link(label: markdownLinkLabel(label, for: url), url: url), to: &segments)
                } else {
                    append(.text(ns.substring(with: match.range)), to: &segments)
                }
            } else if match.range(at: 3).location != NSNotFound {
                append(.bold(ns.substring(with: match.range(at: 3))), to: &segments)
            } else if match.range(at: 4).location != NSNotFound {
                let codeValue = ns.substring(with: match.range(at: 4))
                let trimmed = codeValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if let url = URL(string: trimmed), isSupportedLink(url) {
                    append(.link(label: compactLinkLabel(for: url), url: url), to: &segments)
                } else {
                    append(.code(codeValue), to: &segments)
                }
            } else if match.range(at: 5).location != NSNotFound {
                var range = match.range(at: 5)
                var token = ns.substring(with: range)
                while let last = token.last, trailingURLPunctuation.contains(last) {
                    token.removeLast()
                    range.length -= 1
                }
                if let url = URL(string: token), !token.isEmpty, isSupportedLink(url) {
                    append(.link(label: compactLinkLabel(for: url), url: url), to: &segments)
                } else {
                    append(.text(token), to: &segments)
                }
                cursor = range.location + range.length
                continue
            }
            cursor = NSMaxRange(match.range)
        }
        appendPlain(to: ns.length)
        return segments
    }

    /// A Markdown link never hides where it goes: a plain label names the target host after it, and a label that
    /// reads like an address is replaced by the real target, so 「[apple.com](https://evil.example)」 cannot pass
    /// for Apple. Validated in-app Drive file links (`hortensia://drive` / `laa://drive` with explicit `account`,
    /// `itemID`, and `kind != .folder`) render cleanly as `<label> ↗` without a noisy `（drive）` suffix.
    /// The label is folded first (NFKC, so fullwidth letters and dots count; 。 and ｡ read as dots), and
    /// a label carrying invisible or direction-changing characters is never shown. Scans characters instead of
    /// compiling a pattern on the main thread.
    static func markdownLinkLabel(_ label: String, for url: URL) -> String {
        if looksLikeAddress(label) { return compactLinkLabel(for: url) }
        let cleaned = withoutInvisible(label).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return compactLinkLabel(for: url) }
        if LAADecisionLinks.validatedDirectDriveFileLink(url) != nil {
            return "\(cleaned) ↗"
        }
        let host = displayHost(for: url)
        return host.isEmpty ? compactLinkLabel(for: url) : "\(cleaned)（\(host)）"
    }

    /// The target host as typed (percent-encoded, so ASCII), without `www.` and without invisible characters.
    static func displayHost(for url: URL) -> String {
        var host = url.host(percentEncoded: true) ?? ""
        if host.lowercased().hasPrefix("www.") { host = String(host.dropFirst(4)) }
        return withoutInvisible(host)
    }

    static func withoutInvisible(_ text: String) -> String {
        var visible = String.UnicodeScalarView()
        visible.append(contentsOf: text.unicodeScalars.filter { !isInvisible($0) })
        return String(visible)
    }

    static func looksLikeAddress(_ label: String) -> Bool {
        var scalars: [Unicode.Scalar] = []
        for scalar in label.precomposedStringWithCompatibilityMapping.lowercased().unicodeScalars {
            if isInvisible(scalar) { return true }
            scalars.append(scalar == "\u{3002}" || scalar == "\u{FF61}" ? "." : scalar)
        }
        var folded = String.UnicodeScalarView()
        folded.append(contentsOf: scalars)
        let text = String(folded)
        if text.contains("://") || text.hasPrefix("www.") { return true }
        for index in scalars.indices where scalars[index] == "." && index > 0 {
            let before = scalars[index - 1]
            guard before.properties.isAlphabetic || before.properties.numericType != nil || before == "-" else { continue }
            var letters = 0
            var next = index + 1
            while next < scalars.count, scalars[next].properties.isAlphabetic {
                letters += 1
                next += 1
            }
            if letters >= 2 { return true }
        }
        return false
    }

    /// Characters that draw nothing or reorder what follows them (zero-width, bidi controls, line separators).
    static func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .format, .control, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned:
            return true
        default:
            return false
        }
    }

    /// Host first and never shortened, so the registrable domain always shows; only the path and query are cut.
    /// Validated in-app Drive deep links distinguish direct file playback from folder navigation while keeping
    /// external `https://` URLs strictly showing their real domain so they cannot masquerade as in-app links.
    static func compactLinkLabel(for url: URL) -> String {
        if let direct = LAADecisionLinks.validatedDirectDriveFileLink(url),
           let account = direct.account?.rawValue, !account.isEmpty {
            return "アプリ内で直接開く（\(account)） ↗"
        }
        let scheme = url.scheme?.lowercased() ?? ""
        if (scheme == "hortensia" || scheme == "laa"), let drive = LAADriveDeepLink(url: url) {
            if drive.kind == .folder {
                if let account = drive.account?.rawValue, !account.isEmpty {
                    return "フォルダを開く（\(account)） ↗"
                }
                return "フォルダを開く ↗"
            }
            if let account = drive.account?.rawValue, !account.isEmpty {
                return "Drive（\(account)）を開く ↗"
            }
            return "Driveを開く ↗"
        }
        let host = displayHost(for: url)
        guard !host.isEmpty else {
            var text = url.absoluteString
            if let scheme = text.range(of: "://") { text = String(text[scheme.upperBound...]) }
            return withoutInvisible(text)
        }
        var rest = ""
        if !url.path.isEmpty, url.path != "/" { rest = url.path }
        if let query = url.query, !query.isEmpty, (host + rest).count + query.count + 1 <= 64 { rest += "?" + query }
        rest = withoutInvisible(rest)
        let room = max(0, 72 - host.count)
        if rest.count > room {
            if room >= 12 {
                let head = (room - 1) / 2
                rest = String(rest.prefix(head)) + "…" + String(rest.suffix(room - 1 - head))
            } else {
                rest = rest.isEmpty ? "" : "/…"
            }
        }
        return host + rest
    }

    private static func isSupportedLink(_ url: URL) -> Bool {
        if let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" {
            return url.host()?.isEmpty == false
        }
        return LAADecisionLinks.isSupportedAppLink(url)
    }

    private static let inlinePattern = try! NSRegularExpression(pattern:
        #"\[([^\]\n]+)\]\(((?i:https?|hortensia|laa)://[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]+)\)|\*\*([^*\n]+?)\*\*|`([^`\n]+)`|((?i:https?|hortensia|laa)://[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]+)"#)

    private static let trailingURLPunctuation: Set<Character> = [".", ",", ";", ":", "!", "?", ")", "。", "、", "，", "；", "：", "！", "？", "）", "」", "』"]

    private static func append(_ segment: LAADecisionInlineSegment, to segments: inout [LAADecisionInlineSegment]) {
        switch segment {
        case .text(let value) where value.isEmpty,
             .bold(let value) where value.isEmpty,
             .code(let value) where value.isEmpty:
            return
        case .text(let value):
            if case .text(let existing)? = segments.last {
                segments[segments.count - 1] = .text(existing + value)
            } else {
                segments.append(segment)
            }
        default:
            segments.append(segment)
        }
    }

    // MARK: Technical references

    private static let detailReferencePattern = try! NSRegularExpression(pattern:
        #"[（(]\s*詳細\s*[:：]\s*([^()（）]+?)\s*[)）]"#)

    /// `/Users/...` and `/Volumes/...`, but not the same characters inside an
    /// http(s) URL or a `file://` URL.
    private static let localPathPattern = try! NSRegularExpression(pattern:
        #"(?<![A-Za-z0-9@._%+\-:/])/(?:Users|Volumes)/[^\s\[\]\{\}<>\(\)（）「」『』\"'“”‘’、。，,；;：:！？!?]+"#)

    private static func extractTechnicalDetails(from text: String) -> (visible: String, details: [String]) {
        let ns = text as NSString
        let whole = NSRange(location: 0, length: ns.length)
        let referenceMatches = detailReferencePattern.matches(in: text, range: whole)
        var extractions: [(range: NSRange, detail: String, location: Int)] = []

        for match in referenceMatches {
            let inner = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !inner.isEmpty { extractions.append((match.range, inner, match.range.location)) }
        }

        for match in localPathPattern.matches(in: text, range: whole) {
            guard !referenceMatches.contains(where: { NSIntersectionRange($0.range, match.range).length > 0 }) else { continue }
            var range = match.range
            var path = ns.substring(with: range)
            while path.hasSuffix(".") {
                path.removeLast()
                range.length -= 1
            }
            guard !path.isEmpty else { continue }
            var replacement = range
            while NSMaxRange(replacement) < ns.length {
                let character = ns.character(at: NSMaxRange(replacement))
                guard character == 0x20 || character == 0x09 else { break }
                replacement.length += 1
            }
            extractions.append((replacement, path, match.range.location))
        }

        guard !extractions.isEmpty else { return (text, []) }
        let mutable = NSMutableString(string: text)
        for extraction in extractions.sorted(by: { $0.range.location > $1.range.location }) {
            mutable.replaceCharacters(in: extraction.range, with: "")
        }
        var seen = Set<String>()
        let details = extractions.sorted(by: { $0.location < $1.location }).map(\.detail).filter { seen.insert($0).inserted }
        return (mutable as String, details)
    }

    private static func cleanupAfterExtraction(_ text: String) -> String {
        var result = text
        for (pattern, template) in [
            (#"\(\s*\)"#, ""),
            (#"（\s*）"#, ""),
            (#"[ \t]+([。、，,；;：:）\)])"#, "$1"),
        ] {
            result = result.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return result
    }

    // MARK: Blocks

    private static func blocks(in text: String) -> [LAADecisionTextBlock] {
        var blocks: [LAADecisionTextBlock] = []
        for rawLine in text.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            for piece in splitInlineListItems(line) {
                if let block = classify(piece) { blocks.append(block) }
            }
        }
        return blocks
    }

    private static func classify(_ piece: String) -> LAADecisionTextBlock? {
        let trimmed = piece.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        if let marker = numberedMarker(at: trimmed.startIndex, in: trimmed) {
            let content = String(trimmed[marker.end...]).trimmingCharacters(in: .whitespaces)
            return content.isEmpty ? nil : .numberedItem(number: marker.number, text: content)
        }
        if let end = bulletMarkerEnd(at: trimmed.startIndex, in: trimmed) {
            let content = String(trimmed[end...]).trimmingCharacters(in: .whitespaces)
            return content.isEmpty ? nil : .bulletItem(content)
        }
        return .paragraph(trimmed)
    }

    private static func splitInlineListItems(_ line: String) -> [String] {
        var boundaries: [String.Index] = []
        var index = line.startIndex
        while index < line.endIndex {
            if numberedMarker(at: index, in: line) != nil, shouldSplitNumbered(at: index, in: line) {
                boundaries.append(index)
            } else if bulletMarkerEnd(at: index, in: line) != nil, shouldSplitBullet(at: index, in: line) {
                boundaries.append(index)
            }
            index = line.index(after: index)
        }
        guard !boundaries.isEmpty else { return [line] }
        var pieces: [String] = []
        var start = line.startIndex
        for boundary in boundaries where boundary != start {
            pieces.append(String(line[start..<boundary]))
            start = boundary
        }
        pieces.append(String(line[start...]))
        return pieces
    }

    private static func shouldSplitNumbered(at index: String.Index, in text: String) -> Bool {
        if index == text.startIndex { return true }
        var cursor = index
        while cursor > text.startIndex {
            let before = text.index(before: cursor)
            let character = text[before]
            if character.isWhitespace {
                cursor = before
                continue
            }
            return "。）).".contains(character)
        }
        return true
    }

    private static func shouldSplitBullet(at index: String.Index, in text: String) -> Bool {
        if index == text.startIndex { return true }
        let before = text.index(before: index)
        return text[before].isWhitespace || "。）).".contains(text[before])
    }

    private static func numberedMarker(at index: String.Index, in text: String) -> (number: String, end: String.Index)? {
        var cursor = index
        var number = ""
        while cursor < text.endIndex, text[cursor].isNumber {
            number.append(text[cursor])
            cursor = text.index(after: cursor)
        }
        guard !number.isEmpty, cursor < text.endIndex else { return nil }
        guard [".", "．", "、", ")"].contains(text[cursor]) else { return nil }
        cursor = text.index(after: cursor)
        guard cursor < text.endIndex, text[cursor].isWhitespace else { return nil }
        while cursor < text.endIndex, text[cursor].isWhitespace {
            cursor = text.index(after: cursor)
        }
        return (number, cursor)
    }

    private static func bulletMarkerEnd(at index: String.Index, in text: String) -> String.Index? {
        guard index < text.endIndex, ["-", "•", "・"].contains(text[index]) else { return nil }
        var cursor = text.index(after: index)
        guard cursor < text.endIndex, text[cursor].isWhitespace else { return nil }
        while cursor < text.endIndex, text[cursor].isWhitespace {
            cursor = text.index(after: cursor)
        }
        return cursor
    }
}

/// The readable decision body: paragraphs and lists in the owner's language,
/// with machine paths folded under a quiet disclosure.
struct LAADecisionFormattedBody: View {
    private let formatted: LAADecisionFormattedText
    @State private var detailsOpen = false

    init(text: String) {
        formatted = LAADecisionTextFormatter.format(text)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x3) {
            ForEach(Array(displayGroups.enumerated()), id: \.offset) { _, group in
                if group.count == 1, case .paragraph(let text) = group[0] {
                    inlineText(text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    VStack(alignment: .leading, spacing: LAASpacing.x2) {
                        ForEach(Array(group.enumerated()), id: \.offset) { _, block in
                            blockView(block)
                        }
                    }
                }
            }
            if !formatted.technicalDetails.isEmpty { technicalDetails }
        }
        .laaTextStyle(.body)
        .lineSpacing(6)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var displayGroups: [[LAADecisionTextBlock]] {
        var groups: [[LAADecisionTextBlock]] = []
        for block in formatted.blocks {
            if block.isListItem, var last = groups.last, last.allSatisfy(\.isListItem) {
                last.append(block)
                groups[groups.count - 1] = last
            } else {
                groups.append([block])
            }
        }
        return groups
    }

    @ViewBuilder private func blockView(_ block: LAADecisionTextBlock) -> some View {
        switch block {
        case .paragraph(let text):
            inlineText(text)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .bulletItem(let text):
            HStack(alignment: .firstTextBaseline, spacing: LAASpacing.x2) {
                Text(verbatim: "•")
                    .foregroundStyle(LAAColor.secondaryText)
                inlineText(text)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .numberedItem(let number, let text):
            HStack(alignment: .firstTextBaseline, spacing: LAASpacing.x2) {
                Text(verbatim: number + ".")
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.link)
                inlineText(text)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var technicalDetails: some View {
        DisclosureGroup(isExpanded: $detailsOpen) {
            VStack(alignment: .leading, spacing: LAASpacing.x1) {
                ForEach(formatted.technicalDetails, id: \.self) { detail in
                    Text(LAADecisionLinks.attributed(detail))
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            .padding(.top, LAASpacing.x1)
        } label: {
            Text(verbatim: "詳細・参照パス")
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
        }
        .tint(LAAColor.link)
        .accessibilityIdentifier("work.decision.technical-details")
    }

    /// Builds a single unified `AttributedString` rather than `Text + Text` concatenation so
    /// iOS SwiftUI registers link tap hit-testing reliably inside scrolling decision sheets (fup_3189b3346eb2).
    private func inlineText(_ text: String) -> Text {
        var combined = AttributedString()
        for segment in LAADecisionTextFormatter.inlineSegments(in: text) {
            switch segment {
            case .text(let value):
                combined += AttributedString(value)
            case .bold(let value):
                var piece = AttributedString(value)
                piece.inlinePresentationIntent = .stronglyEmphasized
                combined += piece
            case .code(let value):
                var piece = AttributedString(value)
                piece.inlinePresentationIntent = .code
                piece.backgroundColor = LAAColor.subtleSurface
                piece.foregroundColor = LAAColor.secondaryText
                combined += piece
            case .link(let label, let url):
                var piece = AttributedString(label)
                piece.link = url
                piece.underlineStyle = .single
                piece.foregroundColor = LAAColor.link
                combined += piece
            }
        }
        return Text(combined)
    }
}
#endif
