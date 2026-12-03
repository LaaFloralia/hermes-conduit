#if LAA_BUILD
import SwiftUI

/// The note being edited, as the text runs and tables the editor lays out.
/// Text edits do not republish the whole document (that would redraw the
/// editor under the keyboard on every keystroke); only structural changes —
/// a table added or removed — do.
@MainActor
final class LAAMarkdownDocumentModel: ObservableObject {
    struct Segment: Identifiable {
        enum Content {
            case text(String)
            case table(LAAMarkdownTable)
            case attachment(String)
        }
        let id: UUID
        var content: Content
        /// An empty run offered after a table that ends the note, so there is
        /// somewhere to put the caret and keep writing. While it stays empty it
        /// is not part of the saved text, and saving does not add a newline.
        var isTrailingEntry = false

        var isEmptyText: Bool {
            if case .text(let text) = content { return text.isEmpty }
            return false
        }
    }

    private(set) var segments: [Segment]
    @Published private(set) var revision = 0
    /// The text run the caret was last in, so the format bar's table button
    /// inserts where the person is writing.
    var activeTextSegment: UUID?

    private let onChange: (String) -> Void

    init(text: String, onChange: @escaping (String) -> Void) {
        self.onChange = onChange
        self.segments = Self.build(text)
        self.activeTextSegment = segments.first { if case .text = $0.content { return true }; return false }?.id
    }

    /// The document text, rebuilt through the parser so it always joins the
    /// same way it was split. An untouched trailing entry contributes nothing,
    /// so opening and saving a table-only note writes the same bytes back.
    var sourceText: String {
        LAAMarkdownParser.text(from: segments.filter { !($0.isTrailingEntry && $0.isEmptyText) }.map { segment -> LAAMarkdownSegment in
            switch segment.content {
            case .text(let text), .attachment(let text): return .text(text)
            case .table(let table): return .table(table)
            }
        })
    }

    /// Takes a draft the editor did not type: restoring a version from the
    /// history, or the other side of a save conflict. Without this the grid
    /// and text views would keep the old text and the next keystroke would
    /// write it over the restored version.
    func reload(_ text: String) {
        guard text != sourceText else { return }
        segments = Self.build(text)
        activeTextSegment = segments.first { if case .text = $0.content { return true }; return false }?.id
        revision += 1
    }

    private static func build(_ text: String) -> [Segment] {
        var result: [Segment] = []
        for part in LAAMarkdownParser.segments(in: text) {
            switch part {
            case .table(let table): result.append(Segment(id: UUID(), content: .table(table)))
            case .text(let source):
                let kinds = LAAMarkdownParser.lines(in: source)
                var pending: [String] = []
                func flush() {
                    if !pending.isEmpty { result.append(Segment(id: UUID(), content: .text(pending.joined(separator: "\n")))); pending.removeAll() }
                }
                for (index, line) in source.components(separatedBy: "\n").enumerated() {
                    let literal: Bool
                    if kinds.indices.contains(index) {
                        switch kinds[index].kind { case .code, .fence, .frontmatter: literal = true; default: literal = false }
                    } else { literal = false }
                    if !literal, let embed = LAABrainEmbedSpec.parse(line), !embed.hasSurroundingText {
                        flush(); result.append(Segment(id: UUID(), content: .attachment(line)))
                    } else { pending.append(line) }
                }
                flush()
            }
        }
        // A note that ends on a table row has no text run after it, so the
        // caret has nowhere to go and the toolbar has no run to insert into.
        // Offer an empty one; it disappears from the saved text while empty.
        if result.last.map({ if case .table = $0.content { return true }; if case .attachment = $0.content { return true }; return false }) == true {
            result.append(Segment(id: UUID(), content: .text(""), isTrailingEntry: true))
        }
        return result
    }

    struct ImageInsertion: Equatable {
        let segmentID: UUID
        let source: String
        let selection: NSRange
    }

    func imageInsertion(at selection: NSRange) -> ImageInsertion? {
        guard let id = activeTextSegment, let segment = segment(id), case let .text(source) = segment.content,
              Range(selection, in: source) != nil else { return nil }
        return .init(segmentID: id, source: source, selection: selection)
    }

    func contains(_ insertion: ImageInsertion) -> Bool {
        guard let segment = segment(insertion.segmentID), case let .text(source) = segment.content else { return false }
        return source == insertion.source
    }

    /// Insert a standalone image at the selection, splitting only the active run.
    @discardableResult
    func insertImage(_ filename: String, at insertion: ImageInsertion, undoManager: UndoManager? = nil,
                     restoreSelection: ((UUID, NSRange) -> Void)? = nil) -> UUID? {
        guard let index = segments.firstIndex(where: { $0.id == insertion.segmentID }), contains(insertion),
              Range(insertion.selection, in: insertion.source) != nil else { return nil }
        let source = insertion.source as NSString
        var before = source.substring(to: insertion.selection.location) as NSString
        var after = source.substring(from: NSMaxRange(insertion.selection)) as NSString
        var embed = "![[\(filename)]]"
        let endsWithBreak = before.length > 0 && before.character(at: before.length - 1) == 10
        let beginsWithCRLF = after.length >= 2 && after.character(at: 0) == 13 && after.character(at: 1) == 10
        let startsWithBreak = beginsWithCRLF || (after.length > 0 && after.character(at: 0) == 10)
        if endsWithBreak { before = before.substring(to: before.length - 1) as NSString }
        if startsWithBreak {
            if beginsWithCRLF { embed += "\r" }
            after = after.substring(from: beginsWithCRLF ? 2 : 1) as NSString
        }
        let caret = UUID()
        var replacement: [Segment] = []
        if before.length > 0 || endsWithBreak { replacement.append(.init(id: UUID(), content: .text(before as String))) }
        replacement.append(.init(id: UUID(), content: .attachment(embed)))
        replacement.append(.init(id: caret, content: .text(after as String), isTrailingEntry: after.length == 0 && !startsWithBreak))
        replaceImageRuns(index...index, with: replacement, selection: (caret, NSRange(location: 0, length: 0)),
                         prior: (insertion.segmentID, insertion.selection), undoManager: undoManager, restoreSelection: restoreSelection)
        return caret
    }

    private func replaceImageRuns(_ range: ClosedRange<Int>, with replacement: [Segment],
                                  selection: (id: UUID, range: NSRange), prior: (id: UUID, range: NSRange),
                                  undoManager: UndoManager?, restoreSelection: ((UUID, NSRange) -> Void)?) {
        let removed = Array(segments[range])
        if let undoManager {
            undoManager.registerUndo(withTarget: self) { [weak undoManager] model in
                MainActor.assumeIsolated {
                    guard let start = model.segments.firstIndex(where: { $0.id == replacement[0].id }),
                          model.segments.count - start >= replacement.count else { return }
                    let end = start + replacement.count - 1
                    guard model.segments[start...end].map(\.id) == replacement.map(\.id) else { return }
                    model.replaceImageRuns(start...end, with: removed, selection: prior, prior: selection,
                                           undoManager: undoManager, restoreSelection: restoreSelection)
                }
            }
        }
        segments.replaceSubrange(range, with: replacement)
        activeTextSegment = selection.id
        restoreSelection?(selection.id, selection.range)
        onChange(sourceText)
        revision += 1
    }

    func segment(_ id: UUID) -> Segment? { segments.first { $0.id == id } }

    func updateText(_ id: UUID, text: String) {
        guard let index = segments.firstIndex(where: { $0.id == id }) else { return }
        segments[index].content = .text(text)
        onChange(sourceText)
    }

    func updateAttachment(_ id: UUID, source: String) {
        guard let index = segments.firstIndex(where: { $0.id == id }), case .attachment(let previous) = segments[index].content,
              source != previous else { return }
        segments.replaceSubrange(index...index, with: Self.build(source))
        onChange(sourceText)
        revision += 1
    }

    func table(_ id: UUID) -> LAAMarkdownTable? {
        guard let segment = segments.first(where: { $0.id == id }), case .table(let table) = segment.content else { return nil }
        return table
    }

    func updateTable(_ id: UUID, table: LAAMarkdownTable) {
        guard let index = segments.firstIndex(where: { $0.id == id }) else { return }
        guard case .table(let existing) = segments[index].content, existing != table else { return }
        // A cell edit is not structural: republishing here would re-render the
        // grid and the focused field under the IME on every keystroke. The
        // grid reads this model, so it never edits a stale snapshot.
        segments[index].content = .table(table)
        onChange(sourceText)
    }

    /// Rows and columns added or removed change the grid's shape, so those do
    /// republish.
    func updateTableStructure(_ id: UUID, table: LAAMarkdownTable) {
        updateTable(id, table: table)
        revision += 1
    }

    func removeTable(_ id: UUID) {
        guard let index = segments.firstIndex(where: { $0.id == id }) else { return }
        segments.remove(at: index)
        if segments.isEmpty { segments = [Segment(id: UUID(), content: .text(""), isTrailingEntry: true)] }
        ensureTrailingEntry()
        onChange(sourceText)
        revision += 1
    }

    /// Puts a table where the caret is and splits the run around it, so the
    /// grid is editable immediately. A table written straight after another
    /// one reads back as a single table, so a blank line is kept between the
    /// runs that hold them — the document is only split at table boundaries,
    /// and the neighbouring table is in the next run. Returns false when the
    /// caret is in a fence that never closes: the table would still be code
    /// there, so the note is left exactly as it was.
    @discardableResult
    func insertTable(selection: NSRange, into segmentID: UUID? = nil) -> Bool {
        let id = segmentID ?? activeTextSegment
            ?? segments.first(where: { if case .text = $0.content { return true }; return false })?.id
        guard let id, let index = segments.firstIndex(where: { $0.id == id }),
              case .text(let text) = segments[index].content else { return false }
        var edit = LAAMarkdownFormat.insertTable(text: text, selection: selection)
        guard edit.text != text else { return false }
        if index > 0, isTable(segments[index - 1]), Self.startsWithTableRow(edit.text) {
            edit = LAAMarkdownEdit(text: "\n" + edit.text,
                                   selection: NSRange(location: edit.selection.location + 1,
                                                      length: edit.selection.length))
        }
        if index + 1 < segments.count, isTable(segments[index + 1]), Self.endsWithTableRow(edit.text) {
            edit = LAAMarkdownEdit(text: edit.text + "\n", selection: edit.selection)
        }
        let replacement = Self.build(edit.text)
        segments.replaceSubrange(index...index, with: replacement)
        if case .text(let first)? = segments.first?.content, first.isEmpty, segments.count > 1 {
            segments.removeFirst()
        }
        ensureTrailingEntry()
        onChange(sourceText)
        revision += 1
        return true
    }

    /// A note that ends on a table row has no run for the caret: after a table
    /// is added or removed, put the empty entry back. It costs no bytes while
    /// it stays empty, so an untouched save is unchanged.
    private func ensureTrailingEntry() {
        if case .table? = segments.last?.content {
            segments.append(Segment(id: UUID(), content: .text(""), isTrailingEntry: true))
        }
    }

    private func isTable(_ segment: Segment) -> Bool {
        if case .table = segment.content { return true }
        return false
    }

    private static func startsWithTableRow(_ text: String) -> Bool {
        guard let first = LAAMarkdownParser.split(text).first else { return false }
        return first.trimmingCharacters(in: .whitespaces).hasPrefix("|")
    }

    private static func endsWithTableRow(_ text: String) -> Bool {
        guard let last = LAAMarkdownParser.split(text).last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
        else { return false }
        return last.trimmingCharacters(in: .whitespaces).hasPrefix("|")
    }
}
#endif
