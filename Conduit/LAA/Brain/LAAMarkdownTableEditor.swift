#if LAA_BUILD
import LAAKit
import SwiftUI
import UIKit

/// Inline Markdown display renderer for Hortensia Doc table cells.
///
/// Renders non-editing cells cleanly (bold, italic, strikethrough, inline code,
/// highlights, Markdown/wiki links, explicit `<br>` breaks, and escaped
/// punctuation) without ever mutating the underlying raw Markdown stored in
/// `LAAMarkdownTable`.
enum LAAMarkdownTableInlineRenderer {
    struct Run: Equatable {
        let text: String
        var isBold = false
        var isItalic = false
        var isStrikethrough = false
        var isCode = false
        var isHighlight = false
        var isLink = false
    }

    private struct StyleState: Equatable {
        var isBold = false
        var isItalic = false
        var isStrikethrough = false
        var isHighlight = false
        var isLink = false
    }

    private static let escapablePunctuation: Set<Character> = ["*", "_", "`", "~", "=", "[", "]", "\\", "<", ">"]

    /// Parses raw cell Markdown into flat styled runs for display and measurement.
    /// Does not use regular expressions so repeated renders stay linear and fast.
    static func runs(for source: String) -> [Run] {
        var result: [Run] = []
        parse(source, state: StyleState(), into: &result)
        return result
    }

    /// Plain visible text produced from `source` after hiding inline Markdown
    /// delimiters and converting explicit `<br>` tags to visual newlines.
    static func plainDisplayText(for source: String) -> String {
        runs(for: source).map(\.text).joined()
    }

    @MainActor
    static func displayAttributedString(for source: String, isHeader: Bool) -> AttributedString {
        let baseFont = uiFont(isHeader: isHeader, isBold: false, isItalic: false)
        let codeFont = uiCodeFont()
        let parsed = runs(for: source)
        guard !parsed.isEmpty else { return AttributedString("") }

        var output = AttributedString()
        for run in parsed {
            var fragment = AttributedString(run.text)
            if run.isCode {
                fragment.font = Font(codeFont)
                fragment.backgroundColor = LAAColor.subtleSurface
                fragment.foregroundColor = run.isLink ? LAAColor.link : LAAColor.text
            } else {
                let resolvedFont = (run.isBold || run.isItalic)
                    ? uiFont(isHeader: isHeader, isBold: run.isBold, isItalic: run.isItalic)
                    : baseFont
                fragment.font = Font(resolvedFont)
                fragment.foregroundColor = run.isLink ? LAAColor.link : LAAColor.text
            }
            if run.isStrikethrough {
                fragment.strikethroughStyle = .single
            }
            if run.isHighlight {
                fragment.backgroundColor = LAAColor.selectionFill
            }
            if run.isLink {
                fragment.underlineStyle = .single
            }
            output.append(fragment)
        }
        return output
    }

    @MainActor
    static func measurementAttributedString(for source: String, isHeader: Bool) -> NSAttributedString {
        let baseFont = uiFont(isHeader: isHeader, isBold: false, isItalic: false)
        let codeFont = uiCodeFont()
        let parsed = runs(for: source)
        let output = NSMutableAttributedString()
        for run in parsed {
            let font: UIFont
            if run.isCode {
                font = codeFont
            } else if run.isBold || run.isItalic {
                font = uiFont(isHeader: isHeader, isBold: run.isBold, isItalic: run.isItalic)
            } else {
                font = baseFont
            }
            output.append(NSAttributedString(string: run.text, attributes: [.font: font]))
        }
        return output
    }

    @MainActor
    static func uiFont(isHeader: Bool, isBold: Bool, isItalic: Bool) -> UIFont {
        let baseSize = LAAType.bodySize
        let wantsBold = isHeader || isBold
        let base: UIFont
        if wantsBold && isItalic {
            let system = UIFont.systemFont(ofSize: baseSize, weight: .semibold)
            if let descriptor = system.fontDescriptor.withSymbolicTraits([.traitBold, .traitItalic]) {
                base = UIFont(descriptor: descriptor, size: baseSize)
            } else {
                base = system
            }
        } else if wantsBold {
            base = UIFont.systemFont(ofSize: baseSize, weight: .semibold)
        } else if isItalic {
            base = UIFont.italicSystemFont(ofSize: baseSize)
        } else {
            base = UIFont.systemFont(ofSize: baseSize, weight: .regular)
        }
        return UIFontMetrics(forTextStyle: .body).scaledFont(for: base)
    }

    @MainActor
    static func uiCodeFont() -> UIFont {
        let size = LAAType.canvas.codeInline * LAAType.platformScale
        return UIFontMetrics(forTextStyle: .body).scaledFont(
            for: UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
        )
    }

    // MARK: Scanner

    private static func parse(_ source: String, state: StyleState, into output: inout [Run]) {
        var buffer = ""
        func flush() {
            guard !buffer.isEmpty else { return }
            append(Run(
                text: buffer,
                isBold: state.isBold,
                isItalic: state.isItalic,
                isStrikethrough: state.isStrikethrough,
                isCode: false,
                isHighlight: state.isHighlight,
                isLink: state.isLink
            ), into: &output)
            buffer.removeAll(keepingCapacity: true)
        }

        var index = source.startIndex
        let end = source.endIndex

        while index < end {
            let ch = source[index]

            // Backslash escape for inline punctuation (keeps raw Markdown untouched).
            if ch == "\\" {
                let next = source.index(after: index)
                if next < end, escapablePunctuation.contains(source[next]) {
                    buffer.append(source[next])
                    index = source.index(after: next)
                    continue
                }
                buffer.append(ch)
                index = next
                continue
            }

            // Inline code span: literal content, no nested parsing.
            if ch == "`" {
                let afterOpen = source.index(after: index)
                if let close = source[afterOpen...].firstIndex(of: "`"), close > afterOpen {
                    flush()
                    let codeText = String(source[afterOpen..<close])
                    append(Run(
                        text: codeText,
                        isBold: state.isBold,
                        isItalic: state.isItalic,
                        isStrikethrough: state.isStrikethrough,
                        isCode: true,
                        isHighlight: state.isHighlight,
                        isLink: state.isLink
                    ), into: &output)
                    index = source.index(after: close)
                    continue
                }
            }

            // Explicit HTML line break (<br>, <br/>, <br />).
            if ch == "<", let afterBreak = matchLineBreakTag(in: source, at: index) {
                buffer.append("\n")
                index = afterBreak
                continue
            }

            // Wiki link [[target]] or [[target|alias]] (skip ![[embeds]]).
            if ch == "[", !isPrecededByBang(in: source, at: index) {
                let next = source.index(after: index)
                if next < end, source[next] == "[" {
                    let innerStart = source.index(after: next)
                    if let closeRange = source[innerStart...].range(of: "]]"), closeRange.lowerBound > innerStart {
                        let inner = String(source[innerStart..<closeRange.lowerBound])
                        let parts = inner.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
                        let visible = parts.count > 1 ? String(parts[1]) : String(parts[0])
                        if !visible.isEmpty {
                            flush()
                            var linkState = state
                            linkState.isLink = true
                            parse(visible, state: linkState, into: &output)
                            index = closeRange.upperBound
                            continue
                        }
                    }
                }

                // Markdown link [label](url).
                if let (label, afterLink) = matchMarkdownLink(in: source, at: index) {
                    flush()
                    var linkState = state
                    linkState.isLink = true
                    parse(label, state: linkState, into: &output)
                    index = afterLink
                    continue
                }
            }

            // Double-character inline markers: **, __, ~~, ==.
            if let (inner, afterClose, kind) = matchDoubleMarker(in: source, at: index) {
                flush()
                var nested = state
                switch kind {
                case .bold: nested.isBold = true
                case .strike: nested.isStrikethrough = true
                case .highlight: nested.isHighlight = true
                }
                parse(inner, state: nested, into: &output)
                index = afterClose
                continue
            }

            // Single-character inline markers: *, _.
            if (ch == "*" || ch == "_"), let (inner, afterClose) = matchSingleItalic(in: source, at: index, marker: ch) {
                flush()
                var nested = state
                nested.isItalic = true
                parse(inner, state: nested, into: &output)
                index = afterClose
                continue
            }

            buffer.append(ch)
            index = source.index(after: index)
        }

        flush()
    }

    private enum DoubleMarkerKind {
        case bold, strike, highlight
    }

    private static func append(_ run: Run, into output: inout [Run]) {
        guard !run.text.isEmpty else { return }
        if var last = output.last,
           last.isBold == run.isBold,
           last.isItalic == run.isItalic,
           last.isStrikethrough == run.isStrikethrough,
           last.isCode == run.isCode,
           last.isHighlight == run.isHighlight,
           last.isLink == run.isLink {
            last = Run(
                text: last.text + run.text,
                isBold: last.isBold,
                isItalic: last.isItalic,
                isStrikethrough: last.isStrikethrough,
                isCode: last.isCode,
                isHighlight: last.isHighlight,
                isLink: last.isLink
            )
            output[output.count - 1] = last
        } else {
            output.append(run)
        }
    }

    private static func isPrecededByBang(in source: String, at index: String.Index) -> Bool {
        guard index > source.startIndex else { return false }
        return source[source.index(before: index)] == "!"
    }

    private static func isASCIIWordCharacter(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1, let scalar = character.unicodeScalars.first else { return false }
        return (scalar.value >= 0x30 && scalar.value <= 0x39)
            || (scalar.value >= 0x41 && scalar.value <= 0x5A)
            || (scalar.value >= 0x61 && scalar.value <= 0x7A)
    }

    private static func matchLineBreakTag(in source: String, at index: String.Index) -> String.Index? {
        let rest = source[index...]
        guard rest.count >= 4 else { return nil }
        var cursor = source.index(after: index) // after '<'
        let bChar = source[cursor]
        guard bChar == "b" || bChar == "B" else { return nil }
        cursor = source.index(after: cursor)
        guard cursor < source.endIndex else { return nil }
        let rChar = source[cursor]
        guard rChar == "r" || rChar == "R" else { return nil }
        cursor = source.index(after: cursor)
        while cursor < source.endIndex && source[cursor] == " " {
            cursor = source.index(after: cursor)
        }
        if cursor < source.endIndex && source[cursor] == "/" {
            cursor = source.index(after: cursor)
            while cursor < source.endIndex && source[cursor] == " " {
                cursor = source.index(after: cursor)
            }
        }
        guard cursor < source.endIndex && source[cursor] == ">" else { return nil }
        return source.index(after: cursor)
    }

    private static func matchMarkdownLink(in source: String, at openBracket: String.Index) -> (label: String, after: String.Index)? {
        let labelStart = source.index(after: openBracket)
        guard labelStart < source.endIndex else { return nil }
        var cursor = labelStart
        while cursor < source.endIndex {
            let ch = source[cursor]
            if ch == "\\" {
                let next = source.index(after: cursor)
                cursor = next < source.endIndex ? source.index(after: next) : next
                continue
            }
            if ch == "[" { return nil }
            if ch == "]" {
                let afterBracket = source.index(after: cursor)
                guard afterBracket < source.endIndex, source[afterBracket] == "(" else { return nil }
                let urlStart = source.index(after: afterBracket)
                var urlCursor = urlStart
                var parenDepth = 0
                var closeParen: String.Index?
                while urlCursor < source.endIndex {
                    let u = source[urlCursor]
                    if u == "\\" {
                        let next = source.index(after: urlCursor)
                        urlCursor = next < source.endIndex ? source.index(after: next) : next
                        continue
                    }
                    if u == "(" {
                        parenDepth += 1
                    } else if u == ")" {
                        if parenDepth == 0 {
                            closeParen = urlCursor
                            break
                        }
                        parenDepth -= 1
                    }
                    urlCursor = source.index(after: urlCursor)
                }
                guard let closeParen, closeParen > urlStart else { return nil }
                let label = String(source[labelStart..<cursor])
                guard !label.isEmpty else { return nil }
                return (label, source.index(after: closeParen))
            }
            cursor = source.index(after: cursor)
        }
        return nil
    }

    private static func matchDoubleMarker(in source: String, at index: String.Index) -> (inner: String, after: String.Index, kind: DoubleMarkerKind)? {
        let next = source.index(after: index)
        guard next < source.endIndex, source[index] == source[next] else { return nil }
        let ch = source[index]
        let kind: DoubleMarkerKind
        let marker: String
        switch ch {
        case "*": kind = .bold; marker = "**"
        case "_":
            // Prevent intraword underscores such as foo__bar__baz from styling.
            if index > source.startIndex, isASCIIWordCharacter(source[source.index(before: index)]) { return nil }
            kind = .bold; marker = "__"
        case "~": kind = .strike; marker = "~~"
        case "=": kind = .highlight; marker = "=="
        default: return nil
        }

        let innerStart = source.index(after: next)
        guard innerStart < source.endIndex, !source[innerStart].isWhitespace else { return nil }
        guard let closeRange = findUnescaped(marker, in: source, from: innerStart),
              closeRange.lowerBound > innerStart else { return nil }
        let lastInner = source[source.index(before: closeRange.lowerBound)]
        guard !lastInner.isWhitespace else { return nil }
        if ch == "_", closeRange.upperBound < source.endIndex, isASCIIWordCharacter(source[closeRange.upperBound]) {
            return nil
        }
        return (String(source[innerStart..<closeRange.lowerBound]), closeRange.upperBound, kind)
    }

    private static func matchSingleItalic(in source: String, at index: String.Index, marker: Character) -> (inner: String, after: String.Index)? {
        let innerStart = source.index(after: index)
        guard innerStart < source.endIndex else { return nil }
        // Do not steal the leading char of a double marker or whitespace.
        if source[innerStart] == marker || source[innerStart].isWhitespace { return nil }
        if marker == "_", index > source.startIndex, isASCIIWordCharacter(source[source.index(before: index)]) {
            return nil
        }

        var cursor = innerStart
        while cursor < source.endIndex {
            let ch = source[cursor]
            if ch == "\\" {
                let next = source.index(after: cursor)
                cursor = next < source.endIndex ? source.index(after: next) : next
                continue
            }
            if ch == "`" {
                let afterTick = source.index(after: cursor)
                if let closeTick = source[afterTick...].firstIndex(of: "`") {
                    cursor = source.index(after: closeTick)
                    continue
                }
            }
            if ch == marker {
                let afterClose = source.index(after: cursor)
                // Skip double markers inside an italic span.
                if afterClose < source.endIndex, source[afterClose] == marker {
                    cursor = source.index(after: afterClose)
                    continue
                }
                let prev = source[source.index(before: cursor)]
                if !prev.isWhitespace {
                    if marker == "_", afterClose < source.endIndex, isASCIIWordCharacter(source[afterClose]) {
                        cursor = afterClose
                        continue
                    }
                    return (String(source[innerStart..<cursor]), afterClose)
                }
            }
            cursor = source.index(after: cursor)
        }
        return nil
    }

    private static func findUnescaped(_ needle: String, in source: String, from start: String.Index) -> Range<String.Index>? {
        var cursor = start
        while cursor < source.endIndex {
            let ch = source[cursor]
            if ch == "\\" {
                let next = source.index(after: cursor)
                cursor = next < source.endIndex ? source.index(after: next) : next
                continue
            }
            if ch == "`" {
                let afterTick = source.index(after: cursor)
                if let closeTick = source[afterTick...].firstIndex(of: "`") {
                    cursor = source.index(after: closeTick)
                    continue
                }
            }
            if source[cursor...].hasPrefix(needle) {
                let upper = source.index(cursor, offsetBy: needle.count)
                return cursor..<upper
            }
            cursor = source.index(after: cursor)
        }
        return nil
    }
}

/// Resolved column widths and horizontal scroll decision for a Doc Markdown table.
struct LAAMarkdownTableLayoutResult: Equatable {
    let columnWidths: [CGFloat]
    let scrollsHorizontally: Bool

    var totalWidth: CGFloat {
        columnWidths.reduce(0, +)
    }
}

/// Coordinate of a cell in `LAAMarkdownTable` (`row == -1` is the header row).
struct LAAMarkdownTableCellCoord: Hashable {
    let row: Int
    let column: Int
}

/// Pure state machine that locks column widths and horizontal-scroll mode while
/// a cell is actively being edited (including during Japanese IME composition),
/// so typing never triggers disruptive horizontal reflow.
struct LAAMarkdownTableLayoutSession: Equatable {
    private(set) var editingCell: LAAMarkdownTableCellCoord?
    private(set) var frozenLayout: LAAMarkdownTableLayoutResult?

    var isEditing: Bool { editingCell != nil }

    func activeLayout(
        expectedColumnCount: Int,
        live: () -> LAAMarkdownTableLayoutResult
    ) -> LAAMarkdownTableLayoutResult {
        if let frozenLayout,
           editingCell != nil,
           frozenLayout.columnWidths.count == expectedColumnCount {
            return frozenLayout
        }
        return live()
    }

    mutating func beginEditing(
        _ cell: LAAMarkdownTableCellCoord,
        currentLayout: LAAMarkdownTableLayoutResult
    ) {
        if editingCell == nil || frozenLayout == nil {
            frozenLayout = currentLayout
        }
        editingCell = cell
    }

    mutating func endEditing(ifMatching cell: LAAMarkdownTableCellCoord? = nil) {
        if let cell, editingCell != cell { return }
        editingCell = nil
        frozenLayout = nil
    }

    mutating func resetForStructureChange() {
        editingCell = nil
        frozenLayout = nil
    }
}

/// Content-driven, zero-truncation column width calculator scoped exclusively to
/// Hortensia Doc's `LAAMarkdownTableEditor` (never shared with chat tables).
///
/// Layout policy:
/// - Every cell meets the minimum 44pt tap target in both width and height.
/// - At 390pt viewport width (and 342pt inside Doc's 24pt horizontal margins),
///   tables with up to 3 columns always fit without horizontal scrolling by
///   proportionally sharing width above a readable floor while wrapping text.
/// - Tables with 4+ substantive columns preserve a 114pt readable floor per
///   column and scroll horizontally rather than crushing or truncating cells.
enum LAAMarkdownTableLayout {
    static let cellHorizontalPadding: CGFloat = LAASpacing.x2
    static let cellVerticalPadding: CGFloat = LAASpacing.x3
    static let minimumTapTarget: CGFloat = max(44, LAASpacing.minimumTouchTarget)
    static let minimumColumnWidth: CGFloat = minimumTapTarget
    static let readableShrinkFloorWidth: CGFloat = 114
    static let widthSafetyAllowance: CGFloat = 4
    static let defaultCompactViewportWidth: CGFloat = 342

    private static let widthCache: NSCache<NSString, NSNumber> = {
        let cache = NSCache<NSString, NSNumber>()
        cache.countLimit = 512
        return cache
    }()

    /// Pure width distribution step (directly unit-testable without UIKit).
    static func resolveColumnWidths(
        ideals: [CGFloat],
        availableWidth: CGFloat
    ) -> LAAMarkdownTableLayoutResult {
        guard !ideals.isEmpty else {
            return LAAMarkdownTableLayoutResult(columnWidths: [], scrollsHorizontally: false)
        }

        let floored = ideals.map { max(minimumColumnWidth, ceil($0)) }
        let columnCount = floored.count

        guard availableWidth > 0 else {
            let widths = floored.map { min($0, 240) }
            return LAAMarkdownTableLayoutResult(columnWidths: widths, scrollsHorizontally: false)
        }

        let scrollMaxColumnWidth = min(max(220, (availableWidth * 0.62).rounded()), 280)

        let naturalTotal = floored.reduce(0, +)
        if naturalTotal <= availableWidth {
            return LAAMarkdownTableLayoutResult(columnWidths: floored, scrollsHorizontally: false)
        }

        let shrinkFloor: CGFloat
        if columnCount <= 3 {
            let evenShare = floor(availableWidth / CGFloat(columnCount))
            shrinkFloor = max(minimumColumnWidth, min(readableShrinkFloorWidth, evenShare))
        } else {
            shrinkFloor = readableShrinkFloorWidth
        }

        let fitCapped = floored.map { min($0, max(minimumColumnWidth, availableWidth)) }
        let cappedTotal = fitCapped.reduce(0, +)
        if cappedTotal <= availableWidth {
            return LAAMarkdownTableLayoutResult(columnWidths: fitCapped, scrollsHorizontally: false)
        }

        let shrinkable = fitCapped.reduce(0) { $0 + max($1 - shrinkFloor, 0) }
        let deficit = cappedTotal - availableWidth

        if deficit <= shrinkable && shrinkable > 0 {
            let factor = deficit / shrinkable
            var fitted = fitCapped.map { width -> CGFloat in
                let shrunk = width - max(width - shrinkFloor, 0) * factor
                return max(minimumColumnWidth, floor(shrunk * 2) / 2)
            }
            let used = fitted.reduce(0, +)
            let slack = floor((availableWidth - used) * 2) / 2
            if slack >= 0.5, let widest = fitted.indices.max(by: { fitted[$0] < fitted[$1] }) {
                fitted[widest] += slack
            }
            return LAAMarkdownTableLayoutResult(columnWidths: fitted, scrollsHorizontally: false)
        }

        let scrollingWidths = floored.map { min($0, scrollMaxColumnWidth) }
        let overflows = scrollingWidths.reduce(0, +) > availableWidth + 0.5
        return LAAMarkdownTableLayoutResult(columnWidths: scrollingWidths, scrollsHorizontally: overflows)
    }

    /// Computes resolved column widths for a live `LAAMarkdownTable` using the
    /// rendered display width of each cell (so raw Markdown markers and link
    /// URLs do not inflate column widths).
    @MainActor
    static func resolve(
        table: LAAMarkdownTable,
        availableWidth: CGFloat
    ) -> LAAMarkdownTableLayoutResult {
        let columnCount = max(1, table.columnCount)
        var ideals = [CGFloat](repeating: minimumColumnWidth, count: columnCount)

        for column in 0..<columnCount {
            let headerWidth = idealTotalWidth(for: table.cell(row: -1, column: column), isHeader: true)
            ideals[column] = max(ideals[column], headerWidth)
        }
        for row in table.rows.indices {
            for column in 0..<columnCount {
                let bodyWidth = idealTotalWidth(for: table.cell(row: row, column: column), isHeader: false)
                ideals[column] = max(ideals[column], bodyWidth)
            }
        }
        return resolveColumnWidths(ideals: ideals, availableWidth: availableWidth)
    }

    @MainActor
    static func idealTotalWidth(for rawCell: String, isHeader: Bool) -> CGFloat {
        guard !rawCell.isEmpty else { return minimumColumnWidth }
        let category = UIApplication.shared.preferredContentSizeCategory.rawValue
        let cacheKey = "\(category)|\(isHeader ? "h" : "b")|\(rawCell)" as NSString
        if let cached = widthCache.object(forKey: cacheKey) {
            return CGFloat(cached.doubleValue)
        }

        let attributed = LAAMarkdownTableInlineRenderer.measurementAttributedString(for: rawCell, isHeader: isHeader)
        let fullText = attributed.string as NSString
        var maxLineWidth: CGFloat = 0

        if fullText.length > 0 {
            var lineStart = 0
            while lineStart < fullText.length {
                var start = 0
                var end = 0
                var contentsEnd = 0
                fullText.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: lineStart, length: 0))
                let lineLength = contentsEnd - start
                if lineLength > 0 {
                    let slice = attributed.attributedSubstring(from: NSRange(location: start, length: lineLength))
                    let rect = slice.boundingRect(
                        with: CGSize(width: 100_000, height: CGFloat.greatestFiniteMagnitude),
                        options: [.usesLineFragmentOrigin, .usesFontLeading],
                        context: nil
                    )
                    maxLineWidth = max(maxLineWidth, ceil(rect.width))
                }
                if end <= lineStart { break }
                lineStart = end
            }
        }

        let total = max(minimumColumnWidth, maxLineWidth + cellHorizontalPadding * 2 + widthSafetyAllowance)
        widthCache.setObject(NSNumber(value: Double(total)), forKey: cacheKey)
        return total
    }

    @MainActor
    static func measuredEditingHeight(
        for text: String,
        contentWidth: CGFloat,
        isHeader: Bool
    ) -> CGFloat {
        let font = LAAMarkdownTableInlineRenderer.uiFont(isHeader: isHeader, isBold: false, isItalic: false)
        let minLineHeight = ceil(font.lineHeight)
        guard !text.isEmpty, contentWidth > 1 else { return minLineHeight }

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        let attributed = NSAttributedString(
            string: text,
            attributes: [.font: font, .paragraphStyle: paragraph]
        )
        let rect = attributed.boundingRect(
            with: CGSize(width: contentWidth, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
        return max(minLineHeight, ceil(rect.height))
    }

    /// Writes an edited cell value back to `model` ONLY when the text actually
    /// changed, preserving `rawLines` and untouched `rawCells` byte-for-byte.
    @MainActor
    @discardableResult
    static func commitCellEdit(
        _ newValue: String,
        row: Int,
        column: Int,
        in model: LAAMarkdownDocumentModel,
        segmentID: UUID
    ) -> Bool {
        guard var latest = model.table(segmentID) else { return false }
        guard latest.cell(row: row, column: column) != newValue else { return false }
        latest.setCell(newValue, row: row, column: column)
        model.updateTable(segmentID, table: latest)
        return true
    }
}

/// Synchronously flushes an active cell's UIKit input before focus moves or a
/// structural table edit (add/remove row or column) executes.
@MainActor
private final class LAAMarkdownTableEditController: ObservableObject {
    var commitActiveEdit: (() -> Void)?

    func flushActiveEdit() {
        commitActiveEdit?()
    }
}

/// A Markdown table shown as a readable, wrapped table in Hortensia Doc and
/// edited cell-by-cell in place without truncating text or interrupting IME.
///
/// - Non-editing cells render inline Markdown cleanly with unlimited vertical
///   wrapping and variable content-driven column widths.
/// - Tapping a cell switches that cell into a vertically expanding raw-Markdown
///   editor while locking the table's column widths and scroll mode so Japanese
///   IME composition is never disrupted.
/// - Unmodified cells are never written back through `setCell`, keeping raw
///   Markdown byte-for-byte intact.
struct LAAMarkdownTableEditor: View {
    @ObservedObject var model: LAAMarkdownDocumentModel
    let segmentID: UUID
    var containerWidth: CGFloat? = nil

    @Environment(\.laaDesktop) private var laaDesktop
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var editController = LAAMarkdownTableEditController()
    @State private var layoutSession = LAAMarkdownTableLayoutSession()
    @State private var measuredWidth: CGFloat = 0
    @State private var confirmingRemoval = false

    private var table: LAAMarkdownTable {
        model.table(segmentID) ?? LAAMarkdownTable(header: [""], alignments: [.none], rows: [], rawLines: nil)
    }

    private var effectiveViewportWidth: CGFloat {
        if let containerWidth, containerWidth > 0 { return containerWidth }
        if measuredWidth > 0 { return measuredWidth }
        return laaDesktop ? LAACanvas.mac.readingMeasure : LAAMarkdownTableLayout.defaultCompactViewportWidth
    }

    private var styleToken: String {
        "\(LAASelectedTheme.shared.themeID)-\(colorScheme == .dark ? "d" : "l")-\(dynamicTypeSize)"
    }

    private var activeLayout: LAAMarkdownTableLayoutResult {
        let currentTable = table
        let width = effectiveViewportWidth
        return layoutSession.activeLayout(expectedColumnCount: max(1, currentTable.columnCount)) {
            LAAMarkdownTableLayout.resolve(table: currentTable, availableWidth: width)
        }
    }

    var body: some View {
        let layout = activeLayout
        VStack(alignment: .leading, spacing: LAASpacing.x2) {
            Group {
                if layout.scrollsHorizontally {
                    ScrollView(.horizontal, showsIndicators: true) {
                        tableGrid(layout: layout)
                    }
                } else {
                    tableGrid(layout: layout)
                }
            }
            .padding(.vertical, LAASpacing.x1)

            HStack(spacing: LAASpacing.x3) {
                Button { changeStructure { $0.addRow() } } label: {
                    Label { Text(verbatim: "Add Row") } icon: { Image(systemName: "plus") }
                        .laaTextStyle(.secondary)
                }
                .buttonStyle(.plain)
                .foregroundStyle(LAAColor.link)
                .accessibilityIdentifier("laa.markdown.table.addRow")
                Button { changeStructure { $0.addColumn() } } label: {
                    Label { Text(verbatim: "Add Column") } icon: { Image(systemName: "plus") }
                        .laaTextStyle(.secondary)
                }
                .buttonStyle(.plain)
                .foregroundStyle(LAAColor.link)
                .accessibilityIdentifier("laa.markdown.table.addColumn")
                Spacer(minLength: LAASpacing.x2)
                Button(role: .destructive) {
                    editController.flushActiveEdit()
                    confirmingRemoval = true
                } label: {
                    Label { Text(verbatim: "Delete Table") } icon: { Image(systemName: "trash") }
                        .laaTextStyle(.secondary)
                }
                .buttonStyle(.plain)
                .foregroundStyle(LAAColor.attention)
                .accessibilityIdentifier("laa.markdown.table.remove")
            }
            .padding(.horizontal, LAASpacing.x1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { newWidth in
            guard newWidth > 0, abs(newWidth - measuredWidth) > 0.5 else { return }
            measuredWidth = newWidth
        }
        .onChange(of: model.revision) { _, _ in
            layoutSession.resetForStructureChange()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.markdown.table")
        .confirmationDialog(Text(verbatim: "この表を削除しますか？"), isPresented: $confirmingRemoval, titleVisibility: .visible) {
            Button(role: .destructive) {
                layoutSession.resetForStructureChange()
                model.removeTable(segmentID)
            } label: { Text(verbatim: "Delete Table") }
                .accessibilityIdentifier("laa.markdown.table.removeConfirm")
            Button(LAACopy.Brain.cancel, role: .cancel) { }
        } message: {
            Text(verbatim: "この表をノートから削除します。")
        }
    }

    private func tableGrid(layout: LAAMarkdownTableLayoutResult) -> some View {
        let currentTable = table
        let columnCount = max(1, currentTable.columnCount)
        return VStack(alignment: .leading, spacing: 0) {
            headerRow(table: currentTable, columnCount: columnCount, widths: layout.columnWidths)
            ForEach(Array(currentTable.rows.indices), id: \.self) { row in
                bodyRow(row, table: currentTable, columnCount: columnCount, widths: layout.columnWidths)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: LAARadius.small)
                .strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule)
        }
        .clipShape(RoundedRectangle(cornerRadius: LAARadius.small))
    }

    private func headerRow(table: LAAMarkdownTable, columnCount: Int, widths: [CGFloat]) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(0..<columnCount, id: \.self) { column in
                cellView(
                    row: -1,
                    column: column,
                    columnCount: columnCount,
                    width: columnWidth(at: column, in: widths),
                    alignment: columnAlignment(at: column, in: table),
                    isLastRow: table.rows.isEmpty
                )
                .contextMenu {
                    if columnCount > 1 {
                        Button(role: .destructive) {
                            changeStructure { $0.removeColumn(column) }
                        } label: { Text(verbatim: "Delete Column") }
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(LAAColor.subtleSurface)
    }

    private func bodyRow(_ row: Int, table: LAAMarkdownTable, columnCount: Int, widths: [CGFloat]) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(0..<columnCount, id: \.self) { column in
                cellView(
                    row: row,
                    column: column,
                    columnCount: columnCount,
                    width: columnWidth(at: column, in: widths),
                    alignment: columnAlignment(at: column, in: table),
                    isLastRow: row == table.rows.count - 1
                )
                .contextMenu {
                    Button(role: .destructive) {
                        changeStructure { $0.removeRow(row) }
                    } label: { Text(verbatim: "Delete Row") }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func cellView(
        row: Int,
        column: Int,
        columnCount: Int,
        width: CGFloat,
        alignment: LAAMarkdownTable.Alignment,
        isLastRow: Bool
    ) -> some View {
        let coord = LAAMarkdownTableCellCoord(row: row, column: column)
        let isHeader = row < 0
        let isEditing = layoutSession.editingCell == coord
        let rawValue = model.table(segmentID)?.cell(row: row, column: column) ?? ""
        let contentWidth = max(1, width - LAAMarkdownTableLayout.cellHorizontalPadding * 2)
        let label = isHeader ? "見出し\(column + 1)" : "\(row + 1)行目\(column + 1)列目"
        let identifier = "laa.markdown.table.cell.\(row).\(column)"

        Group {
            if isEditing {
                LAAMarkdownTableCellEditorHost(
                    initialText: rawValue,
                    contentWidth: contentWidth,
                    isHeader: isHeader,
                    alignment: alignment.nsTextAlignment,
                    identifier: identifier,
                    accessibilityLabel: label,
                    styleToken: styleToken,
                    controller: editController,
                    onCommitText: { newValue in
                        LAAMarkdownTableLayout.commitCellEdit(
                            newValue,
                            row: row,
                            column: column,
                            in: model,
                            segmentID: segmentID
                        )
                    },
                    onDidEndEditing: {
                        layoutSession.endEditing(ifMatching: coord)
                    }
                )
                .id(coord)
                .padding(.horizontal, LAAMarkdownTableLayout.cellHorizontalPadding)
                .padding(.vertical, LAAMarkdownTableLayout.cellVerticalPadding)
                .frame(
                    minWidth: width,
                    maxWidth: width,
                    minHeight: LAAMarkdownTableLayout.minimumTapTarget,
                    maxHeight: .infinity,
                    alignment: alignment.topFrameAlignment
                )
                .background(LAAColor.selectionFill)
                .overlay {
                    Rectangle().strokeBorder(LAAColor.link, lineWidth: LAAStroke.rule)
                }
            } else {
                displayCellContent(
                    rawValue: rawValue,
                    isHeader: isHeader,
                    alignment: alignment
                )
                .padding(.horizontal, LAAMarkdownTableLayout.cellHorizontalPadding)
                .padding(.vertical, LAAMarkdownTableLayout.cellVerticalPadding)
                .frame(
                    minWidth: width,
                    maxWidth: width,
                    minHeight: LAAMarkdownTableLayout.minimumTapTarget,
                    maxHeight: .infinity,
                    alignment: alignment.topFrameAlignment
                )
                .background(isHeader ? LAAColor.subtleSurface : LAAColor.surface)
                .contentShape(Rectangle())
                .onTapGesture {
                    beginEditing(coord)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: label))
                .accessibilityValue(Text(verbatim: rawValue))
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier(identifier)
            }
        }
        .overlay(alignment: .bottom) {
            if !isLastRow {
                Rectangle()
                    .fill(LAAColor.separator)
                    .frame(height: isHeader ? LAAStroke.rule : 0.5)
            }
        }
        .overlay(alignment: .trailing) {
            if column < columnCount - 1 {
                Rectangle()
                    .fill(LAAColor.separator)
                    .frame(width: 0.5)
            }
        }
    }

    @ViewBuilder
    private func displayCellContent(
        rawValue: String,
        isHeader: Bool,
        alignment: LAAMarkdownTable.Alignment
    ) -> some View {
        if rawValue.isEmpty {
            Text(verbatim: " ")
                .laaTextStyle(.body)
                .accessibilityHidden(true)
        } else {
            Text(LAAMarkdownTableInlineRenderer.displayAttributedString(for: rawValue, isHeader: isHeader))
                .multilineTextAlignment(alignment.swiftUITextAlignment)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func beginEditing(_ coord: LAAMarkdownTableCellCoord) {
        guard layoutSession.editingCell != coord else { return }
        editController.flushActiveEdit()
        let current = activeLayout
        layoutSession.beginEditing(coord, currentLayout: current)
    }

    private func changeStructure(_ change: (inout LAAMarkdownTable) -> Void) {
        editController.flushActiveEdit()
        layoutSession.resetForStructureChange()
        guard var copy = model.table(segmentID) else { return }
        change(&copy)
        model.updateTableStructure(segmentID, table: copy)
    }

    private func columnWidth(at column: Int, in widths: [CGFloat]) -> CGFloat {
        widths.indices.contains(column) ? widths[column] : LAAMarkdownTableLayout.minimumColumnWidth
    }

    private func columnAlignment(at column: Int, in table: LAAMarkdownTable) -> LAAMarkdownTable.Alignment {
        table.alignments.indices.contains(column) ? table.alignments[column] : .none
    }
}

private extension LAAMarkdownTable.Alignment {
    var swiftUITextAlignment: TextAlignment {
        switch self {
        case .center: return .center
        case .right: return .trailing
        case .left, .none: return .leading
        }
    }

    var topFrameAlignment: Alignment {
        switch self {
        case .center: return .top
        case .right: return .topTrailing
        case .left, .none: return .topLeading
        }
    }

    var nsTextAlignment: NSTextAlignment {
        switch self {
        case .center: return .center
        case .right: return .right
        case .left: return .left
        case .none: return .natural
        }
    }
}

/// Hosts the active UIKit table cell editor and tracks its vertically wrapped
/// height within the locked column width.
private struct LAAMarkdownTableCellEditorHost: View {
    let initialText: String
    let contentWidth: CGFloat
    let isHeader: Bool
    let alignment: NSTextAlignment
    let identifier: String
    let accessibilityLabel: String
    let styleToken: String
    let controller: LAAMarkdownTableEditController
    let onCommitText: (String) -> Void
    let onDidEndEditing: () -> Void

    @State private var measuredHeight: CGFloat = 0

    private var resolvedHeight: CGFloat {
        let initial = LAAMarkdownTableLayout.measuredEditingHeight(
            for: initialText,
            contentWidth: contentWidth,
            isHeader: isHeader
        )
        return measuredHeight > 0 ? measuredHeight : initial
    }

    var body: some View {
        LAAMarkdownTableCellTextView(
            initialText: initialText,
            contentWidth: contentWidth,
            isHeader: isHeader,
            alignment: alignment,
            identifier: identifier,
            accessibilityLabel: accessibilityLabel,
            styleToken: styleToken,
            controller: controller,
            onHeightChange: { height in
                if abs(height - measuredHeight) > 0.5 {
                    measuredHeight = height
                }
            },
            onCommitText: onCommitText,
            onDidEndEditing: onDidEndEditing
        )
        .frame(width: contentWidth, height: resolvedHeight, alignment: .topLeading)
    }
}

/// UIKit text view for an active Doc table cell.
///
/// Protects Japanese IME composition (`markedTextRange != nil`) from external
/// text overwrites and premature model commits, wraps vertically inside the
/// locked column width with zero horizontal widening, and finishes editing on
/// plain Return (outside IME) so unintended newlines never enter raw Markdown.
final class LAAMarkdownTableCellUITextView: UITextView {
    private var wantsFocus = false
    private var didInitialFocus = false
    private var focusScheduled = false
    var onLeaveWindow: (() -> Void)?

    /// False while an IME composition is active: callers must not overwrite
    /// text or publish uncommitted composition characters.
    var acceptsLiveCommit: Bool { markedTextRange == nil }

    /// The text ready to commit right now, or `nil` while composing in IME.
    var committableText: String? {
        guard markedTextRange == nil else { return nil }
        return text ?? ""
    }

    /// Plain Return outside IME finishes the cell edit instead of inserting a
    /// raw newline into the Markdown table; IME confirmation and pasted text
    /// pass through normally.
    func shouldFinishEditingOnInput(_ replacementText: String) -> Bool {
        replacementText == "\n" && markedTextRange == nil
    }

    init() {
        super.init(frame: .zero, textContainer: nil)
        isEditable = true
        isSelectable = true
        isScrollEnabled = false
        backgroundColor = .clear
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        textContainer.widthTracksTextView = true
        textContainer.heightTracksTextView = false
        textContainer.lineBreakMode = .byWordWrapping
        textContainer.maximumNumberOfLines = 0
        alwaysBounceHorizontal = false
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        adjustsFontForContentSizeCategory = true
        returnKeyType = .done
        smartQuotesType = .no
        smartDashesType = .no
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func requestInitialFocus() {
        wantsFocus = true
        fulfillFocusIfReady()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            onLeaveWindow?()
        } else {
            fulfillFocusIfReady()
        }
    }

    private func fulfillFocusIfReady() {
        guard wantsFocus, !didInitialFocus, window != nil, isEditable else { return }
        if becomeFirstResponder() {
            didInitialFocus = true
            return
        }
        guard !focusScheduled else { return }
        focusScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.focusScheduled = false
            guard self.window != nil, self.isEditable, !self.didInitialFocus else { return }
            self.didInitialFocus = self.becomeFirstResponder()
        }
    }
}

private struct LAAMarkdownTableCellTextView: UIViewRepresentable {
    let initialText: String
    let contentWidth: CGFloat
    let isHeader: Bool
    let alignment: NSTextAlignment
    let identifier: String
    let accessibilityLabel: String
    let styleToken: String
    let controller: LAAMarkdownTableEditController
    let onHeightChange: (CGFloat) -> Void
    let onCommitText: (String) -> Void
    let onDidEndEditing: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> LAAMarkdownTableCellUITextView {
        let view = LAAMarkdownTableCellUITextView()
        view.delegate = context.coordinator
        applyVisualStyle(to: view)
        view.text = initialText
        let length = (initialText as NSString).length
        view.selectedRange = NSRange(location: length, length: 0)
        view.accessibilityIdentifier = identifier
        view.accessibilityLabel = accessibilityLabel
        context.coordinator.lastCommittedText = initialText
        context.coordinator.lastStyleToken = styleToken
        context.coordinator.attach(view)
        view.onLeaveWindow = { [weak coordinator = context.coordinator, weak view] in
            guard let coordinator, let view else { return }
            coordinator.flushUncommittedText(from: view)
        }
        view.requestInitialFocus()
        DispatchQueue.main.async { [weak coordinator = context.coordinator, weak view] in
            guard let coordinator, let view else { return }
            coordinator.reportHeight(for: view)
        }
        return view
    }

    func updateUIView(_ view: LAAMarkdownTableCellUITextView, context: Context) {
        context.coordinator.parent = self
        view.accessibilityIdentifier = identifier
        view.accessibilityLabel = accessibilityLabel
        if view.textAlignment != alignment {
            view.textAlignment = alignment
        }
        if context.coordinator.lastStyleToken != styleToken {
            context.coordinator.lastStyleToken = styleToken
            applyVisualStyle(to: view)
            DispatchQueue.main.async { [weak coordinator = context.coordinator, weak view] in
                guard let coordinator, let view else { return }
                coordinator.reportHeight(for: view)
            }
        }
        // Never overwrite live user input or an active Japanese IME composition.
        if view.markedTextRange == nil && !view.isFirstResponder && view.text != initialText {
            view.text = initialText
            context.coordinator.lastCommittedText = initialText
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: LAAMarkdownTableCellUITextView, context: Context) -> CGSize? {
        let width = max(1, contentWidth)
        let measured = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        let minLineHeight = ceil((uiView.font ?? LAAMarkdownTableInlineRenderer.uiFont(isHeader: isHeader, isBold: false, isItalic: false)).lineHeight)
        return CGSize(width: width, height: max(minLineHeight, ceil(measured.height)))
    }

    private func applyVisualStyle(to view: LAAMarkdownTableCellUITextView) {
        view.font = LAAMarkdownTableInlineRenderer.uiFont(isHeader: isHeader, isBold: false, isItalic: false)
        view.textColor = UIColor(LAAColor.text)
        view.tintColor = UIColor(LAAColor.link)
        view.textAlignment = alignment
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: LAAMarkdownTableCellTextView
        var lastCommittedText = ""
        var lastStyleToken = ""
        private var lastReportedHeight: CGFloat = 0
        private weak var attachedView: LAAMarkdownTableCellUITextView?

        init(parent: LAAMarkdownTableCellTextView) {
            self.parent = parent
        }

        func attach(_ view: LAAMarkdownTableCellUITextView) {
            attachedView = view
            parent.controller.commitActiveEdit = { [weak self, weak view] in
                guard let self, let view else { return }
                self.flushUncommittedText(from: view)
            }
        }

        func flushUncommittedText(from view: LAAMarkdownTableCellUITextView) {
            if view.markedTextRange != nil {
                view.unmarkText()
            }
            let current = view.text ?? ""
            guard current != lastCommittedText else { return }
            lastCommittedText = current
            parent.onCommitText(current)
        }

        func reportHeight(for view: LAAMarkdownTableCellUITextView) {
            let width = max(1, parent.contentWidth)
            let measured = view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
            let minLineHeight = ceil((view.font ?? LAAMarkdownTableInlineRenderer.uiFont(isHeader: parent.isHeader, isBold: false, isItalic: false)).lineHeight)
            let targetHeight = max(minLineHeight, ceil(measured.height))
            guard abs(targetHeight - lastReportedHeight) > 0.5 else { return }
            lastReportedHeight = targetHeight
            parent.onHeightChange(targetHeight)
        }

        func textView(
            _ textView: UITextView,
            shouldChangeTextIn range: NSRange,
            replacementText text: String
        ) -> Bool {
            if let cellView = textView as? LAAMarkdownTableCellUITextView,
               cellView.shouldFinishEditingOnInput(text) {
                flushUncommittedText(from: cellView)
                _ = cellView.resignFirstResponder()
                return false
            }
            return true
        }

        func textViewDidChange(_ textView: UITextView) {
            guard let cellView = textView as? LAAMarkdownTableCellUITextView else { return }
            // Expand vertically inside the locked column width even while composing in IME.
            reportHeight(for: cellView)
            // Never commit uncommitted Japanese IME composition text to the model.
            guard let committed = cellView.committableText else { return }
            guard committed != lastCommittedText else { return }
            lastCommittedText = committed
            parent.onCommitText(committed)
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            if let cellView = textView as? LAAMarkdownTableCellUITextView {
                flushUncommittedText(from: cellView)
            }
            parent.onDidEndEditing()
        }
    }
}
#endif
