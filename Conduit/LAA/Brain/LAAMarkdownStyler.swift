#if LAA_BUILD
import SwiftUI
import UIKit

/// Draws the note as formatted Markdown while every character stays the
/// original source: block markers become glyphs in the margin, heading marks
/// are hidden, tables are edited outside the text view. Attributes only — the
/// characters are never rewritten, so the IME, selection and undo behave as in
/// any other text view, and saving writes exactly what was read unless the
/// person edited it.
@MainActor
enum LAAMarkdownStyler {
    struct Glyph: Equatable {
        enum Kind: Equatable {
            case bullet
            case checkbox(checked: Bool)

            var marker: Int {
                switch self {
                case .bullet: 1
                case .checkbox(false): 2
                case .checkbox(true): 3
                }
            }

            init?(marker: Int) {
                switch marker {
                case 1: self = .bullet
                case 2: self = .checkbox(checked: false)
                case 3: self = .checkbox(checked: true)
                default: return nil
                }
            }
        }
        let lineLocation: Int
        let kind: Kind
    }

    struct Run {
        let range: NSRange
        /// A reset clears what an earlier render put on the line (a heading
        /// that became a paragraph must lose its size); the runs after it add
        /// to that base.
        let reset: Bool
        let attributes: [NSAttributedString.Key: Any]
    }

    struct Output {
        let runs: [Run]
        let glyphs: [Glyph]
        let links: [LAAMarkdownSourceLinks.Link]
        let parsedParagraphCount: Int
        let emptyLastParagraphKind: LAAMarkdownBlockKind?
    }

    /// Width of one list level's gutter. Glyphs are drawn inside it.
    static let gutter: CGFloat = 28

    // MARK: Fonts

    /// The stored composer text size, resolved safely: an unset or
    /// out-of-range value falls back to the default input size instead of
    /// `UserDefaults.integer(forKey:)`'s 0 (`.smallest`).
    nonisolated static func storedInputScale(in defaults: UserDefaults = .standard) -> CGFloat {
        let raw = defaults.object(forKey: ChatTypography.inputPreferenceKey) as? Int
        return raw.map(ChatTypography.inputSize(rawValue:))?.scale ?? ChatTypography.defaultInputSize.scale
    }

    /// Body point size for the Brain editor at `scale` (before Dynamic Type).
    nonisolated static func inputBodySize(scale: CGFloat = storedInputScale()) -> CGFloat {
        LAAType.bodySize * scale
    }

    private static func bodyFont(inputScale: CGFloat = storedInputScale()) -> UIFont {
        UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: inputBodySize(scale: inputScale)))
    }

    private static func bodyFont(weight: UIFont.Weight, inputScale: CGFloat = storedInputScale()) -> UIFont {
        UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: inputBodySize(scale: inputScale), weight: weight))
    }

    private static func italicBodyFont(inputScale: CGFloat = storedInputScale()) -> UIFont {
        UIFontMetrics(forTextStyle: .body).scaledFont(for: .italicSystemFont(ofSize: inputBodySize(scale: inputScale)))
    }

    private static func headingFont(_ level: Int, inputScale: CGFloat = storedInputScale()) -> UIFont {
        switch level {
        case 1: return UIFontMetrics(forTextStyle: .title1).scaledFont(for: .systemFont(ofSize: 24 * inputScale, weight: .bold))
        case 2: return UIFontMetrics(forTextStyle: .title2).scaledFont(for: .systemFont(ofSize: 20 * inputScale, weight: .bold))
        default: return UIFontMetrics(forTextStyle: .title3).scaledFont(for: .systemFont(ofSize: 18 * inputScale, weight: .semibold))
        }
    }

    /// Always-visible typing attributes for the paragraph at `location`, so the
    /// next typed or IME-composed character never inherits a hidden `0.1 pt` marker.
    static func baseTypingAttributes(for source: NSString, at location: Int,
                                     literalKind: LAAMarkdownBlockKind?,
                                     inputScale: CGFloat = storedInputScale()) -> [NSAttributedString.Key: Any] {
        let clamped = min(max(0, location), source.length)
        let paraRange = LAAMarkdownFormat.paragraph(in: source, at: clamped)
        let output = paragraphOutput(in: source, range: paraRange, caretLocation: clamped,
                                     literalKind: literalKind, detectsLinks: false, inputScale: inputScale)
        if let base = output.runs.first(where: { $0.reset }) {
            return base.attributes
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = 1.7
        paragraph.paragraphSpacing = 0
        paragraph.lineBreakMode = .byWordWrapping
        return [
            .font: bodyFont(inputScale: inputScale),
            .foregroundColor: UIColor(LAAColor.text),
            .paragraphStyle: paragraph
        ]
    }

    private static func monoFont(size: CGFloat) -> UIFont {
        UIFontMetrics(forTextStyle: .body).scaledFont(for: .monospacedSystemFont(ofSize: size, weight: .regular))
    }

    private static var hiddenFont: UIFont { .systemFont(ofSize: 0.1) }

    private static var clearInk: UIColor { .clear }

    // MARK: Styling

    /// `caretLocation` marks the line being edited: its inline markers stay
    /// visible so they can be typed or removed, while block markers are drawn
    /// as glyphs everywhere.
    static func output(for text: String, caretLocation: Int?, limit: NSRange? = nil, detectsLinks: Bool = false,
                       inputScale: CGFloat = storedInputScale()) -> Output {
        render(lines: LAAMarkdownParser.lines(in: text), textLength: (text as NSString).length,
               caretLocation: caretLocation, limit: limit, detectsLinks: detectsLinks, inputScale: inputScale)
    }

    /// Style a single paragraph using the literal context cached in text
    /// storage by the previous render. Delimiter edits rebuild that cache.
    static func paragraphOutput(in source: NSString, range: NSRange, caretLocation: Int?,
                                literalKind: LAAMarkdownBlockKind?, detectsLinks: Bool,
                                inputScale: CGFloat = storedInputScale()) -> Output {
        var contentsEnd = NSMaxRange(range)
        if contentsEnd > range.location && source.character(at: contentsEnd - 1) == 10 { contentsEnd -= 1 }
        let contents = source.substring(with: .init(location: range.location, length: contentsEnd - range.location))
        let lines = LAAMarkdownParser.lines(in: contents, startingAt: range.location).prefix(1).map { line in
            guard let literalKind else { return line }
            return LAAMarkdownLine(range: line.range, text: line.text, kind: literalKind,
                                   markerRange: .init(location: 0, length: 0), contentRange: .init(location: 0, length: line.range.length), indent: 0)
        }
        return render(lines: lines, textLength: source.length, caretLocation: caretLocation,
                      limit: nil, detectsLinks: detectsLinks, lastParagraphEnd: NSMaxRange(range), inputScale: inputScale)
    }

    private static func render(lines: [LAAMarkdownLine], textLength: Int, caretLocation: Int?,
                               limit: NSRange?, detectsLinks: Bool, lastParagraphEnd: Int? = nil,
                               inputScale: CGFloat = storedInputScale()) -> Output {
        var runs: [Run] = []
        runs.reserveCapacity(lines.count)
        var glyphs: [Glyph] = []
        let ink = UIColor(LAAColor.text)
        let secondary = UIColor(LAAColor.secondaryText)
        let link = UIColor(LAAColor.link)
        let paper = UIColor(LAAColor.subtleSurface)
        let rule = UIColor(LAAColor.separator)
        let font = bodyFont(inputScale: inputScale)
        let strongFont = bodyFont(weight: .semibold, inputScale: inputScale)
        let italic = italicBodyFont(inputScale: inputScale)
        let headings = [headingFont(1, inputScale: inputScale), headingFont(2, inputScale: inputScale), headingFont(3, inputScale: inputScale)]
        let monoSmall = monoFont(size: 13)
        let monoMedium = monoFont(size: 14)
        let monoInline = monoFont(size: 15)
        let hiddenAttributes: [NSAttributedString.Key: Any] = [.font: hiddenFont, .foregroundColor: clearInk]
        let caretLine = caretLocation.flatMap { location in
            lines.first { location >= $0.range.location && location <= NSMaxRange($0.range) }
        }
        for (index, line) in lines.enumerated() {
            let level = line.listLevel
            let indent = gutter * CGFloat(level)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineHeightMultiple = 1.7
            // Markdown's blank source line supplies the paragraph gap. Adding
            // another margin to every source line doubles that space and spreads lists apart.
            paragraph.paragraphSpacing = 0
            paragraph.lineBreakMode = .byWordWrapping

            // Glyphs are collected for every line; the text view draws them
            // from its own geometry, so limiting the runs below cannot make a
            // bullet disappear.
            switch line.kind {
            case .bullet:
                glyphs.append(Glyph(lineLocation: line.range.location, kind: .bullet))
            case .checkbox(let checked):
                glyphs.append(Glyph(lineLocation: line.range.location, kind: .checkbox(checked: checked)))
            default:
                break
            }
            if let limit, NSIntersectionRange(line.range, limit).length == 0,
               !(line.range.length == 0 && NSLocationInRange(line.range.location, limit)) {
                continue
            }

            var attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: ink
            ]
            var markerIsGlyph = false

            switch line.kind {
            case .frontmatter:
                attributes[.font] = monoSmall
                attributes[.foregroundColor] = secondary
                attributes[LAAMarkdownFormat.literalTypingAttribute] = "frontmatter"
                if ["---", "..."].contains(line.text.trimmingCharacters(in: .whitespaces)) {
                    attributes[LAAMarkdownFormat.literalBoundaryAttribute] = true
                }
            case .heading(let headingLevel):
                attributes[.font] = headings[min(headingLevel, 3) - 1]
                let isFirst = line.range.location == 0
                switch headingLevel {
                case 1:
                    paragraph.paragraphSpacingBefore = isFirst ? 0 : 28
                    paragraph.paragraphSpacing = 10
                case 2:
                    paragraph.paragraphSpacingBefore = isFirst ? 0 : 24
                    paragraph.paragraphSpacing = 8
                default:
                    paragraph.paragraphSpacingBefore = isFirst ? 0 : 18
                    paragraph.paragraphSpacing = 6
                }
                markerIsGlyph = true
            case .bullet:
                paragraph.firstLineHeadIndent = indent + gutter
                paragraph.headIndent = indent + gutter
                markerIsGlyph = true
            case .checkbox(let checked):
                if checked { attributes[.foregroundColor] = secondary }
                paragraph.firstLineHeadIndent = indent + 31
                paragraph.headIndent = indent + 31
                paragraph.paragraphSpacing = 8
                markerIsGlyph = true
            case .ordered:
                paragraph.firstLineHeadIndent = indent
                paragraph.headIndent = indent + gutter
            case .quote:
                paragraph.firstLineHeadIndent = indent + 2
                paragraph.headIndent = indent + gutter
                attributes[.foregroundColor] = secondary
                attributes[.font] = italic
            case .fence, .code:
                attributes[.font] = monoMedium
                attributes[.backgroundColor] = paper
                attributes[LAAMarkdownFormat.literalTypingAttribute] = "code"
                if case .fence = line.kind { attributes[LAAMarkdownFormat.literalBoundaryAttribute] = true }
            case .table:
                attributes[.font] = monoSmall
                attributes[.foregroundColor] = secondary
            case .raw:
                attributes[.font] = monoMedium
                attributes[.foregroundColor] = secondary
            case .rule:
                attributes[.foregroundColor] = rule
            case .blank:
                paragraph.lineHeightMultiple = 1
                paragraph.minimumLineHeight = 12
                paragraph.maximumLineHeight = 12
            case .paragraph:
                break
            }

            // A list item or heading whose only characters are its hidden
            // marker would collapse to the marker's 0.1 pt line and overlap
            // the row above; it keeps the height its text will take.
            if markerIsGlyph, let font = attributes[.font] as? UIFont {
                paragraph.minimumLineHeight = floor(font.lineHeight * paragraph.lineHeightMultiple)
            }
            attributes[.paragraphStyle] = paragraph
            // The whole line first: paragraph style and block typography. The
            // terminating newline is part of the paragraph, so an empty line
            // (and the space between two blocks) takes its style too.
            let end = lines.indices.contains(index + 1) ? lines[index + 1].range.location : lastParagraphEnd ?? textLength
            let paragraphRange = NSRange(location: line.range.location, length: end - line.range.location)
            runs.append(Run(range: paragraphRange, reset: true, attributes: attributes))

            if markerIsGlyph, line.markerRange.length > 0 {
                runs.append(Run(range: line.markerInDocument, reset: false,
                                attributes: hiddenAttributes))
            }
            if case .quote = line.kind, line.markerRange.length > 0 {
                runs.append(Run(range: line.markerInDocument, reset: false,
                                attributes: [.foregroundColor: rule]))
            }

            // Inline spans: hide the markers on every line but the one being
            // edited, so the text reads like the rendered note.
            if case .code = line.kind { continue }
            if case .fence = line.kind { continue }
            if case .frontmatter = line.kind { continue }
            let editingThisLine = caretLine?.range.location == line.range.location
            for span in LAAMarkdownInline.spans(in: line.text, contentRange: line.contentRange) {
                var spanAttributes: [NSAttributedString.Key: Any] = [:]
                switch span.style {
                case .bold: spanAttributes[.font] = strongFont
                case .italic: spanAttributes[.font] = italic
                case .strike: spanAttributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                case .code:
                    spanAttributes[.font] = monoInline
                    spanAttributes[.backgroundColor] = paper
                case .highlight:
                    spanAttributes[.backgroundColor] = UIColor(LAAColor.selectionFill)
                case .link:
                    spanAttributes[.foregroundColor] = link
                    spanAttributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                }
                if !spanAttributes.isEmpty {
                    runs.append(Run(range: NSRange(location: line.range.location + span.range.location, length: span.range.length),
                                    reset: false, attributes: spanAttributes))
                }
                if !editingThisLine {
                    let length = (line.text as NSString).length
                    for marker in span.markers where marker.length > 0 && NSMaxRange(marker) <= length {
                        runs.append(Run(range: NSRange(location: line.range.location + marker.location, length: marker.length), reset: false,
                                        attributes: hiddenAttributes))
                    }
                }
            }
        }
        return Output(runs: runs, glyphs: glyphs,
                      links: detectsLinks ? LAAMarkdownSourceLinks.links(in: lines, intersecting: limit) : [],
                      parsedParagraphCount: lines.count,
                      emptyLastParagraphKind: lines.last.flatMap { $0.range.location == textLength ? $0.kind : nil })
    }
}
#endif
