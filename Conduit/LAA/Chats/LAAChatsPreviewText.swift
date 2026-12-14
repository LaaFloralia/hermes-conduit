#if LAA_BUILD
import Foundation

/// The Chat list's preview reads a reply's links the way the transcript
/// draws them: a Markdown link as its label, and a file path or Drive
/// address (`hortensia://drive?…`, `drive.google.com/…`) as the file
/// chip's name (`ChatView.swift:42`, `Google Drive`). Without this a row
/// whose reply starts with a Drive link showed `hortensia://drive?acc…`
/// and nothing else (Mac 2612091715, Chat › Groups).
enum LAAChatsPreviewText {
    /// How much of a reply the preview reads: one line of the list shows
    /// far less, and a long reply is never scanned to its end.
    static let headLimit = 600

    /// `text` with links as their labels, named files as their names, and dense
    /// completion reports / alerts condensed to a clean single-line preview.
    static func readable(_ text: String) -> String {
        if let digestPreview = LAAChatDigest.listPreview(for: text) {
            return digestPreview
        }
        let written = labels(in: head(of: text))
        guard written.contains("/") else { return written }
        return labels(in: LAAFileLinks.linkified(written, resolve: LAAFileLinks.url(for:)))
    }

    /// The first `headLimit` characters, ended at a line break or space
    /// when there is one, so an address is not read half-way.
    static func head(of text: String) -> String {
        guard let end = text.index(text.startIndex, offsetBy: headLimit, limitedBy: text.endIndex),
              end < text.endIndex else { return text }
        let cut = text[..<end]
        guard let gap = cut.lastIndex(where: { $0 == "\n" || $0 == " " }), gap > cut.startIndex else {
            return String(cut)
        }
        return String(cut[..<gap])
    }

    /// Markdown links and images read as their label; an unlabelled link to
    /// a file reads as the file's name, any other as nothing.
    private static let markdownLink = try! NSRegularExpression(pattern: #"!?\[([^\]\n]*)\]\(([^)\n]*)\)"#)

    static func labels(in text: String) -> String {
        guard text.contains("](") else { return text }
        let ns = text as NSString
        let found = markdownLink.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !found.isEmpty else { return text }
        let result = NSMutableString(string: text)
        for match in found.reversed() {
            let label = ns.substring(with: match.range(at: 1))
                .replacingOccurrences(of: "`", with: "")
                .trimmingCharacters(in: .whitespaces)
            let shown = label.isEmpty
                ? URL(string: ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces))
                    .flatMap(LAAFileLinks.reference(for:))?.label ?? ""
                : label
            result.replaceCharacters(in: match.range, with: shown)
        }
        return result as String
    }
}
#endif
