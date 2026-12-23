#if LAA_BUILD
import SwiftUI
import UIKit

/// One editable run of Markdown. UIKit owns the text while it is being typed
/// (so the IME, selection and undo are the system's), and the SwiftUI layer
/// hears about every settled change.
struct LAAMarkdownTextView: UIViewRepresentable {
    let text: String
    let session: LAAMarkdownEditingSession
    @Binding var height: CGFloat
    let autoFocus: Bool
    let isEnabled: Bool
    var identifier: String = ""
    var segmentID: UUID? = nil
    var isTrailingSegment: Bool = false
    var containerWidth: CGFloat = 0
    var styleToken: String = ""
    var focusRequestID: Int = 0
    var onOpenLink: ((String) -> Void)? = nil
    var onPasteImage: ((NSItemProvider) -> Void)? = nil
    let onTextChange: (String) -> Void
    let onSelectionChange: (NSRange) -> Void

    @AppStorage(ChatTypography.inputPreferenceKey) private var inputTextSizeRaw = ChatTypography.defaultInputSize.rawValue

    private var inputScale: CGFloat { ChatTypography.inputSize(rawValue: inputTextSizeRaw).scale }

    func makeUIView(context: Context) -> LAAMarkdownUITextView {
        let view = LAAMarkdownUITextView()
        view.inputScale = inputScale
        context.coordinator.lastInputScale = inputScale
        view.delegate = context.coordinator
        view.session = session
        view.segmentID = segmentID
        if isTrailingSegment { session.trailingTextView = view }
        view.onOpenLink = onOpenLink
        view.onPasteImage = onPasteImage
        view.isEditable = isEnabled
        if !identifier.isEmpty { view.accessibilityIdentifier = identifier }
        view.text = text
        view.onCheckboxTap = { [weak view] location in
            guard let view, view.isEditable else { return }
            if view.markedTextRange != nil { view.unmarkText() }
            let caret = view.selectedRange
            let edit = LAAMarkdownFormat.toggleCheckbox(text: view.text, selection: NSRange(location: location, length: 0))
            view.apply(LAAMarkdownEdit(text: edit.text, selection: caret), revealCaret: false)
        }
        view.onTraitsChanged = { [weak coordinator = context.coordinator, weak view] in
            guard let coordinator, let view, view.acceptsLiveStyling else { return }
            coordinator.restyle(view, full: true)
            coordinator.refreshHeight(view)
        }
        context.coordinator.autoFocus = autoFocus
        context.coordinator.lastStyleToken = styleToken
        context.coordinator.lastFocusRequestID = focusRequestID
        view.requestInitialFocus(autoFocus && isEnabled)
        context.coordinator.attach(view)
        return view
    }

    func updateUIView(_ view: LAAMarkdownUITextView, context: Context) {
        context.coordinator.parent = self
        view.session = session
        view.segmentID = segmentID
        if isTrailingSegment { session.trailingTextView = view }
        view.onOpenLink = onOpenLink
        view.onPasteImage = onPasteImage
        view.isEditable = isEnabled
        view.requestInitialFocus(autoFocus && isEnabled)
        if !identifier.isEmpty { view.accessibilityIdentifier = identifier }
        context.coordinator.autoFocus = autoFocus

        if focusRequestID != context.coordinator.lastFocusRequestID {
            context.coordinator.lastFocusRequestID = focusRequestID
            if focusRequestID > 0 && isEnabled {
                view.requestExplicitFocus()
            }
        }

        let styleChanged = styleToken != context.coordinator.lastStyleToken
        if styleChanged {
            context.coordinator.lastStyleToken = styleToken
        }

        let scale = inputScale
        let scaleChanged = abs(scale - context.coordinator.lastInputScale) > 0.0001
        if scaleChanged {
            context.coordinator.lastInputScale = scale
            view.inputScale = scale
            if !view.acceptsLiveStyling { view.needsFullRestyleAfterEdit = true }
        }

        var didMutate = false
        if view.text != text, view.markedTextRange == nil {
            if view.isFirstResponder, !view.applying {
                // The editor holding the keyboard is the live text: a model
                // that lags (an IME commit the delegate has not seen yet) must
                // never replace what the person just typed.
                context.coordinator.adoptLiveText(view)
            } else {
                let caret = view.selectedRange
                let newLength = (text as NSString).length
                let clampedLoc = min(caret.location, newLength)
                let clampedLen = min(caret.length, max(0, newLength - clampedLoc))
                view.text = text
                view.selectedRange = NSRange(location: clampedLoc, length: clampedLen)
                context.coordinator.restyle(view, full: true)
                didMutate = true
            }
        } else if (styleChanged || scaleChanged), view.acceptsLiveStyling {
            context.coordinator.restyle(view, full: true)
            didMutate = true
        }

        let widthChanged = containerWidth > 0 && abs(containerWidth - context.coordinator.lastKnownWidth) > 0.5
        if widthChanged { context.coordinator.lastKnownWidth = containerWidth }

        if didMutate || widthChanged || session.hasPendingAttachmentCaret(for: segmentID) {
            DispatchQueue.main.async { [weak view] in
                guard let view else { return }
                context.coordinator.refreshHeight(view)
                session.restoreAttachmentCaret(in: view)
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: LAAMarkdownUITextView, context: Context) -> CGSize? {
        let proposed = proposal.width.flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
        let width = proposed ?? (containerWidth > 0 ? containerWidth : nil)
        guard let width else { return nil }
        return CGSize(width: width, height: context.coordinator.measuredHeight(of: uiView, width: width))
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: LAAMarkdownTextView
        private weak var view: LAAMarkdownUITextView?
        private var lastCaretLine = NSNotFound
        private var lastSelection: NSRange?
        private var styling = false
        private var hadMarkedText = false
        var autoFocus = false
        var lastStyleToken = ""
        var lastFocusRequestID = 0
        var lastKnownWidth: CGFloat = 0
        var lastInputScale: CGFloat = 0
        private var adoptGeneration = 0
        private var pendingHeight: CGFloat?
        private var heightMeasure: (width: CGFloat, textSize: UIContentSizeCategory, scale: CGFloat, height: CGFloat)?

        init(parent: LAAMarkdownTextView) {
            self.parent = parent
        }

        func attach(_ view: LAAMarkdownUITextView) {
            self.view = view
            paragraphBeforeEdit = nil
            view.session = parent.session
            parent.session.attachIfNeeded(view)
            view.onTextSettled = { [weak self, weak view] in
                guard let self, let view else { return }
                self.sendText(view)
            }
            view.onSelectionSettled = { [weak self, weak view] in
                guard let self, let view else { return }
                self.selectionChanged(view)
            }
            // Style initial text (including empty notes so typingAttributes
            // immediately carry our body font and line height).
            restyle(view, full: true)
            // Reporting from inside a view update would publish the format
            // bar's state mid-update; do it on the next run loop turn.
            Task { @MainActor [weak self, weak view] in
                guard let self, let view else { return }
                self.reportSelection(view)
            }
            view.requestInitialFocus(autoFocus)
        }

        // MARK: UITextViewDelegate

        func textViewDidBeginEditing(_ textView: UITextView) {
            // An already-selected (0, 0) caret still changes the active run.
            // Tables and attachments may have several text views around them.
            lastSelection = nil
            if let markdown = textView as? LAAMarkdownUITextView {
                ensureVisibleTypingAttributes(markdown)
            }
            reportSelection(textView)
        }

        private struct CharacterEdit: Equatable {
            let range: NSRange
            let delta: Int
        }

        private struct ParagraphEditPlan {
            let edit: LAAMarkdownFormat.ParagraphEdit
            let literal: LAAMarkdownBlockKind?
            let expected: CharacterEdit
            let replacement: String
            let expectedSource: String
        }

        private var paragraphBeforeEdit: ParagraphEditPlan?

        func textViewDidChange(_ textView: UITextView) {
            guard !styling, !isApplyingEdit(textView), let markdown = textView as? LAAMarkdownUITextView else { return }
            let before = paragraphBeforeEdit
            paragraphBeforeEdit = nil
            guard markdown.acceptsLiveStyling else {
                hadMarkedText = true
                // Grow height during multi-line IME composition without touching attributes.
                heightMeasure = nil
                refreshHeight(markdown)
                return
            }
            let finishedIME = hadMarkedText
            hadMarkedText = false
            markdown.requestCaretReveal()
            let source = markdown.textStorage.string as NSString
            if !finishedIME, !markdown.needsFullRestyleAfterEdit, let before, source.length == before.edit.expectedLength,
               (source as String) == before.expectedSource, NSMaxRange(before.expected.range) <= source.length,
               source.substring(with: before.expected.range).utf16.elementsEqual(before.replacement.utf16),
               let paragraphs = LAAMarkdownFormat.completeParagraphs(in: source, covering: before.edit.newRange),
               !paragraphs.contains(where: { changesLiteralContext(in: source, range: $0, literal: before.literal) }) {
                // TextKit already moved suffix attributes by the edit's UTF-16
                // delta. Regenerate only the paragraphs whose contents changed.
                for range in paragraphs { applyParagraph(markdown, range: range, literal: before.literal) }
                if NSMaxRange(before.edit.newRange) == source.length {
                    markdown.emptyLastParagraphKind = paragraphs.last?.length == 0 ? before.literal : nil
                }
                lastCaretLine = LAAMarkdownFormat.paragraph(in: source, at: markdown.selectedRange.location).location
                ensureVisibleTypingAttributes(markdown)
                sendText(markdown)
                return
            }
            markdown.needsFullRestyleAfterEdit = false
            restyle(markdown, full: true)
            sendText(markdown)
        }

        func prepareLocalizedEdit(_ view: LAAMarkdownUITextView, range: NSRange, replacement: String) {
            paragraphBeforeEdit = nil
            let source = view.textStorage.string as NSString
            guard let edit = LAAMarkdownFormat.ParagraphEdit(in: source, replacing: range, with: replacement),
                  let paragraphs = LAAMarkdownFormat.completeParagraphs(in: source, covering: edit.oldRange),
                  let first = paragraphs.first else { return }
            let literal = view.literalKind(at: first.location)
            for paragraph in paragraphs {
                let location = paragraph.location
                let boundary = location < source.length &&
                    view.textStorage.attribute(LAAMarkdownFormat.literalBoundaryAttribute, at: location, effectiveRange: nil) != nil
                if boundary || view.literalKind(at: location) != literal || changesLiteralContext(in: source, range: paragraph, literal: literal) {
                    return
                }
            }
            let insertedLength = replacement.utf16.count
            let expected = CharacterEdit(range: NSRange(location: range.location, length: insertedLength), delta: insertedLength - range.length)
            let expectedSource = source.replacingCharacters(in: range, with: replacement)
            paragraphBeforeEdit = ParagraphEditPlan(edit: edit, literal: literal, expected: expected,
                                                    replacement: replacement, expectedSource: expectedSource)
        }

        private func changesLiteralContext(in source: NSString, range: NSRange, literal: LAAMarkdownBlockKind?) -> Bool {
            let line = source.substring(with: range)
            if LAAMarkdownFormat.canChangeLiteralContext(line, at: range.location) { return true }
            return literal == .frontmatter && ["---", "..."].contains(line.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !styling, !isApplyingEdit(textView) else { return }
            selectionChanged(textView)
        }

        private func isApplyingEdit(_ textView: UITextView) -> Bool {
            (textView as? LAAMarkdownUITextView)?.applying == true
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            guard !isApplyingEdit(textView) else { return true }
            if let markdown = textView as? LAAMarkdownUITextView, markdown.acceptsLiveStyling {
                prepareLocalizedEdit(markdown, range: range, replacement: text)
                let source = markdown.textStorage.string as NSString
                if text.isEmpty && range.length == 1 {
                    let para = LAAMarkdownFormat.paragraph(in: source, at: range.location)
                    if markdown.literalKind(at: para.location) == nil,
                       let removal = LAAMarkdownFormat.backspaceMarkerRemoval(in: source, range: range) {
                        return !markdown.replaceLocally(removal.range, with: removal.replacement, caret: removal.caret)
                    }
                }
                if let edit = LAAMarkdownFormat.typingShortcut(in: source, range: range, input: text),
                   markdown.literalKind(at: edit.range.location) == nil {
                    return !markdown.replaceLocally(edit.range, with: edit.replacement)
                }
            }
            if text == "\t", let markdown = textView as? LAAMarkdownUITextView,
               markdown.acceptsLiveStyling,
               let edit = LAAMarkdownFormat.indentChange(text: textView.text, selection: range, outdent: false) {
                markdown.apply(edit)
                return false
            }
            guard text == "\n" else { return true }
            guard let markdownView = textView as? LAAMarkdownUITextView, markdownView.acceptsLiveStyling else { return true }
            let source = markdownView.textStorage.string as NSString
            let para = LAAMarkdownFormat.paragraph(in: source, at: range.location)
            guard NSMaxRange(range) <= NSMaxRange(para), markdownView.literalKind(at: para.location) == nil else { return true }
            let localCaret = range.location - para.location
            let paragraph = source.substring(with: para) as NSString
            let remaining = paragraph.replacingCharacters(in: .init(location: localCaret, length: range.length), with: "")
            guard let edit = LAAMarkdownFormat.returnInsertion(text: remaining, caret: localCaret) else { return true }
            return !markdownView.replaceLocally(para, with: edit.text, caret: para.location + edit.selection.location)
        }

        func textView(_ textView: UITextView, shouldInteractWith URL: URL, in characterRange: NSRange,
                      interaction: UITextItemInteraction) -> Bool {
            guard URL.scheme == "laabrain-source",
                  let target = URLComponents(url: URL, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "target" })?.value else { return true }
            parent.onOpenLink?(target)
            return false
        }

        // MARK: Helpers

        /// Called from `updateUIView`: publishing a draft change inside a view
        /// update is not allowed, so the report lands on the next turn. It
        /// reads the text when it lands — never a value captured here — and a
        /// superseded or mid-composition report is dropped, so input that
        /// arrives first is not rolled back to an older draft.
        func adoptLiveText(_ textView: UITextView) {
            adoptGeneration += 1
            let generation = adoptGeneration
            Task { @MainActor [weak self, weak textView] in
                guard let self, let textView,
                      let markdown = textView as? LAAMarkdownUITextView,
                      generation == self.adoptGeneration,
                      let text = markdown.settledTextForAdoption() else { return }
                self.parent.onTextChange(text)
            }
        }

        private func sendText(_ textView: UITextView) {
            if let markdown = textView as? LAAMarkdownUITextView, markdown.needsFullRestyleAfterEdit {
                markdown.needsFullRestyleAfterEdit = false
                restyle(textView, full: true)
            }
            parent.onTextChange(textView.text)
            refreshHeight(textView)
            reportSelection(textView)
            if let markdown = textView as? LAAMarkdownUITextView {
                markdown.session?.refreshUndoState()
            }
        }

        private func selectionChanged(_ textView: UITextView) {
            guard let view = textView as? LAAMarkdownUITextView else {
                reportSelection(textView)
                return
            }
            // Japanese IME candidate selection can clear markedTextRange while
            // firing only textViewDidChangeSelection (without a second
            // textViewDidChange). Flush styling and live draft sync now.
            if hadMarkedText && view.acceptsLiveStyling {
                hadMarkedText = false
                restyle(view, full: true)
                sendText(view)
            }
            if view.isFirstResponder, !styling, !isApplyingEdit(view), view.acceptsLiveStyling {
                nudgeCaretPastHiddenMarker(view)
                view.requestCaretReveal()
            }
            reportSelection(view)
            guard view.acceptsLiveStyling else { return }
            let location = LAAMarkdownFormat.paragraph(in: view.textStorage.string as NSString, at: view.selectedRange.location).location
            if location != lastCaretLine {
                let previous = lastCaretLine
                lastCaretLine = location
                // The line being edited shows its inline markers; the one it left
                // hides them again.
                restyle(view, locations: [previous, location])
            }
            ensureVisibleTypingAttributes(view)
        }

        /// Prevents a tap on the left edge of a heading, bullet, or checkbox from
        /// landing inside the invisible `0.1 pt` marker characters and corrupting them.
        private func nudgeCaretPastHiddenMarker(_ view: LAAMarkdownUITextView) {
            let selection = view.selectedRange
            guard selection.length == 0 else { return }
            let source = view.textStorage.string as NSString
            let para = LAAMarkdownFormat.paragraph(in: source, at: selection.location)
            guard view.literalKind(at: para.location) == nil else { return }
            var contentsEnd = NSMaxRange(para)
            if contentsEnd > para.location && source.character(at: contentsEnd - 1) == 10 { contentsEnd -= 1 }
            if contentsEnd > para.location && source.character(at: contentsEnd - 1) == 13 { contentsEnd -= 1 }
            let lineText = source.substring(with: NSRange(location: para.location, length: contentsEnd - para.location))
            guard let line = LAAMarkdownParser.lines(in: lineText, startingAt: para.location).first,
                  line.markerRange.length > 0 else { return }
            switch line.kind {
            case .heading, .bullet, .checkbox: break
            default: return
            }
            let markerStart = line.range.location + line.markerRange.location
            let markerEnd = markerStart + line.markerRange.length
            guard selection.location >= markerStart && selection.location < markerEnd else { return }
            styling = true
            defer { styling = false }
            if let prev = lastSelection, prev.length == 0, prev.location == markerEnd, markerStart > 0 {
                // Hardware keyboard Left Arrow from start of content steps up to the previous line.
                view.selectedRange = NSRange(location: markerStart - 1, length: 0)
            } else {
                view.selectedRange = NSRange(location: min(markerEnd, source.length), length: 0)
            }
        }

        private func ensureVisibleTypingAttributes(_ view: LAAMarkdownUITextView) {
            guard view.markedTextRange == nil, view.selectedRange.length == 0 else { return }
            let currentFont = view.typingAttributes[.font] as? UIFont
            let currentColor = view.typingAttributes[.foregroundColor] as? UIColor
            let isHidden = (currentFont?.pointSize ?? 0) < 1 || currentColor == .clear || view.typingAttributes[.paragraphStyle] == nil
            if isHidden {
                let source = view.textStorage.string as NSString
                let caret = view.selectedRange.location
                let para = LAAMarkdownFormat.paragraph(in: source, at: caret)
                view.typingAttributes = LAAMarkdownStyler.baseTypingAttributes(
                    for: source, at: caret, literalKind: view.literalKind(at: para.location),
                    inputScale: view.inputScale
                )
            }
        }

        private func reportSelection(_ textView: UITextView) {
            let selection = textView.selectedRange
            // nil until the first report: a segment that opens with the caret
            // at (0,0) still has to hand its id to the model, or a table would
            // be inserted into the segment that was focused before it.
            guard selection != lastSelection else { return }
            lastSelection = selection
            parent.onSelectionChange(selection)
            if let view = textView as? LAAMarkdownUITextView {
                view.session?.caretMoved(in: view)
                Task { @MainActor [weak view] in
                    guard let view else { return }
                    view.session?.updateBlock(view)
                }
            }
        }

        func restyle(_ textView: UITextView, locations: [Int]) {
            guard let view = textView as? LAAMarkdownUITextView else { return }
            let source = view.textStorage.string as NSString
            for location in locations where location != NSNotFound && location <= source.length {
                let range = LAAMarkdownFormat.paragraph(in: source, at: location)
                // A fence delimiter must keep its exact cached boundary attributes.
                if view.literalKind(at: range.location) == nil { applyParagraph(view, range: range, literal: nil) }
            }
        }

        func restyle(_ textView: UITextView, full: Bool) {
            paragraphBeforeEdit = nil
            let text = textView.text ?? ""
            let range = NSRange(location: 0, length: (text as NSString).length)
            let scale = (textView as? LAAMarkdownUITextView)?.inputScale ?? parent.inputScale
            let output = LAAMarkdownStyler.output(for: text, caretLocation: textView.selectedRange.location,
                                                  detectsLinks: parent.onOpenLink != nil, inputScale: scale)
            apply(textView, target: range, output: output)
            if let view = textView as? LAAMarkdownUITextView {
                view.emptyLastParagraphKind = output.emptyLastParagraphKind
            }
            if textView.markedTextRange == nil { refreshHeight(textView) }
        }

        private func applyParagraph(_ view: LAAMarkdownUITextView, range: NSRange, literal: LAAMarkdownBlockKind?) {
            let output = LAAMarkdownStyler.paragraphOutput(in: view.textStorage.string as NSString, range: range,
                                                           caretLocation: view.selectedRange.location, literalKind: literal,
                                                           detectsLinks: parent.onOpenLink != nil, inputScale: view.inputScale)
            apply(view, target: range, output: output)
        }

        private func apply(_ textView: UITextView, target: NSRange, output: LAAMarkdownStyler.Output) {
            heightMeasure = nil
            let storage = textView.textStorage
            let limit = NSRange(location: 0, length: storage.length)
            styling = true
            storage.beginEditing()
            for run in output.runs {
                let clipped = NSIntersectionRange(run.range, limit)
                guard clipped.length > 0 else { continue }
                guard NSIntersectionRange(clipped, target).length > 0 else { continue }
                if run.reset {
                    storage.setAttributes(run.attributes, range: clipped)
                } else {
                    storage.addAttributes(run.attributes, range: clipped)
                }
            }
            for link in output.links where NSIntersectionRange(link.range, target).length > 0 {
                var url = URLComponents(); url.scheme = "laabrain-source"; url.host = "open"
                url.queryItems = [URLQueryItem(name: "target", value: link.target)]
                if let value = url.url { storage.addAttribute(.link, value: value, range: link.range) }
            }
            if let view = textView as? LAAMarkdownUITextView { view.setGlyphs(output.glyphs, in: NSIntersectionRange(target, limit)) }
            storage.endEditing()
            // Hidden Markdown markers must never become the next character's
            // font. In particular an empty checklist item still has a body-size caret.
            if textView.selectedRange.length == 0, textView.markedTextRange == nil {
                let source = storage.string as NSString
                let caret = min(textView.selectedRange.location, source.length)
                let para = LAAMarkdownFormat.paragraph(in: source, at: caret)
                if let base = output.runs.first(where: { $0.reset && $0.range.location == para.location }) {
                    textView.typingAttributes = base.attributes
                } else if let view = textView as? LAAMarkdownUITextView {
                    view.typingAttributes = LAAMarkdownStyler.baseTypingAttributes(
                        for: source, at: caret, literalKind: view.literalKind(at: para.location),
                        inputScale: view.inputScale
                    )
                }
            }
            styling = false
        }

        func measuredHeight(of textView: UITextView, width: CGFloat) -> CGFloat {
            let textSize = textView.traitCollection.preferredContentSizeCategory
            let scale = (textView as? LAAMarkdownUITextView)?.inputScale ?? parent.inputScale
            if !textView.isFirstResponder, let measure = heightMeasure, abs(measure.width - width) < 0.5,
               measure.textSize == textSize, abs(measure.scale - scale) < 0.0001 {
                return measure.height
            }
            let size = textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
            var contentHeight = ceil(size.height)
            let rawText = textView.text ?? ""
            if rawText.hasSuffix("\n"), let manager = textView.textLayoutManager {
                manager.ensureLayout(for: manager.documentRange)
                var usedMaxY: CGFloat = 0
                manager.enumerateTextLayoutFragments(from: manager.documentRange.endLocation, options: [.reverse, .ensuresLayout]) { fragment in
                    usedMaxY = fragment.layoutFragmentFrame.maxY
                    return false
                }
                let insetY = textView.textContainerInset.top + textView.textContainerInset.bottom
                let line = ceil(UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: LAAMarkdownStyler.inputBodySize(scale: scale))).lineHeight * 1.7)
                contentHeight = max(contentHeight, ceil(usedMaxY + insetY + line * 0.25))
            }
            let height = max(LAASpacing.minimumTouchTarget, contentHeight + 4)
            heightMeasure = textView.isFirstResponder ? nil : (width, textSize, scale, height)
            return height
        }

        func refreshHeight(_ textView: UITextView) {
            let width = textView.bounds.width > 0 ? textView.bounds.width : parent.containerWidth
            guard width > 0 else { return }
            let height = measuredHeight(of: textView, width: width)
            guard abs(height - parent.height) > 0.5 else { return }
            textView.invalidateIntrinsicContentSize()
            pendingHeight = height
            Task { @MainActor [weak self] in
                guard let self, let pending = self.pendingHeight else { return }
                if abs(pending - self.parent.height) > 0.5 { self.parent.height = pending }
            }
        }
    }
}

final class LAAMarkdownTrackedUndoManager: UndoManager {
    private(set) var registrationCount = 0

    override func registerUndo(withTarget target: Any, selector: Selector, object: Any?) {
        registrationCount += 1
        super.registerUndo(withTarget: target, selector: selector, object: object)
    }

    override func prepare(withInvocationTarget target: Any) -> Any {
        registrationCount += 1
        return super.prepare(withInvocationTarget: target)
    }
}

/// Keeps the selection and offers the format bar one active text run.
@MainActor
final class LAAMarkdownEditingSession: ObservableObject {
    enum Action: Equatable {
        case block(LAAMarkdownFormat.Block)
        case checkbox
        case inline(String)
        case table
        case indent(outdent: Bool)
        case undo, redo, dismissKeyboard
    }

    @Published private(set) var isEditing = false
    func editingChanged(_ editing: Bool) { if isEditing != editing { isEditing = editing } }

    @Published private(set) var block: LAAMarkdownFormat.Block = .body
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false

    weak var textView: LAAMarkdownUITextView?
    weak var trailingTextView: LAAMarkdownUITextView?
    private var lastSelection = NSRange(location: 0, length: 0)
    var onInsertTable: (() -> Void)?
    // The editor can replace its UITextViews when an attachment splits a run.
    let undoManager: UndoManager = LAAMarkdownTrackedUndoManager()
    var trackedUndoManager: LAAMarkdownTrackedUndoManager? { undoManager as? LAAMarkdownTrackedUndoManager }
    private var attachmentSelection: (id: UUID, range: NSRange)?

    func scheduleAttachmentSelection(_ id: UUID, _ range: NSRange) {
        attachmentSelection = (id, range)
    }

    func hasPendingAttachmentCaret(for segmentID: UUID?) -> Bool {
        guard let segmentID, let pending = attachmentSelection else { return false }
        return pending.id == segmentID
    }

    func restoreAttachmentCaret(in view: LAAMarkdownUITextView) {
        guard let selection = attachmentSelection, view.segmentID == selection.id, view.window != nil, view.isEditable,
              NSMaxRange(selection.range) <= view.textStorage.length, view.becomeFirstResponder() else { return }
        attachmentSelection = nil
        view.selectedRange = selection.range
        attach(view)
    }

    var selection: NSRange { lastSelection }

    func refreshUndoState() {
        let u = undoManager.canUndo
        let r = undoManager.canRedo
        if canUndo != u { canUndo = u }
        if canRedo != r { canRedo = r }
    }

    func attachIfNeeded(_ view: LAAMarkdownUITextView) {
        guard textView == nil else { return }
        attach(view)
    }

    func attach(_ view: LAAMarkdownUITextView) {
        textView = view
        lastSelection = view.selectedRange
        updateBlock(view)
        refreshUndoState()
    }

    func didBeginEditing(_ view: LAAMarkdownUITextView) {
        attach(view)
        editingChanged(true)
    }

    func didEndEditing(_ view: LAAMarkdownUITextView) {
        // Defer one turn so tapping from one text segment to another does not
        // flash-hide the format bar in between resign and becomeFirstResponder.
        DispatchQueue.main.async { [weak self, weak view] in
            guard let self else { return }
            if let active = self.textView, active.isFirstResponder {
                self.editingChanged(true)
            } else if self.textView == nil || self.textView === view {
                self.editingChanged(false)
            }
        }
    }

    /// Commits any active IME composition and synchronizes the live UIKit text
    /// into the document model before saving, closing, or inserting attachments.
    func commitPendingInput() {
        guard let view = textView else { return }
        if view.markedTextRange != nil {
            view.unmarkText()
        }
        view.onTextSettled?()
    }

    /// A structural change (a table appearing) rebuilds the runs, so the old
    /// text view is gone and must not keep the keyboard.
    func resignForStructureChange() {
        textView?.resignFirstResponder()
        textView = nil
        editingChanged(false)
    }

    func caretMoved(in view: LAAMarkdownUITextView) {
        lastSelection = view.selectedRange
    }

    func updateBlock(_ view: LAAMarkdownUITextView) {
        let source = view.textStorage.string as NSString
        let range = LAAMarkdownFormat.paragraph(in: source, at: view.selectedRange.location)
        let style = view.literalKind(at: range.location) == nil
            ? LAAMarkdownParser.lines(in: source.substring(with: range), startingAt: range.location).first.map(LAAMarkdownFormat.block(of:)) ?? .body
            : .body
        if style != block { block = style }
    }

    func focusEnd() {
        guard let view = trailingTextView ?? textView, view.isEditable else { return }
        if !view.isFirstResponder {
            _ = view.becomeFirstResponder()
        }
        let end = (view.text as NSString).length
        view.selectedRange = NSRange(location: end, length: 0)
        view.requestCaretReveal()
    }

    func apply(_ action: Action) {
        if action == .dismissKeyboard {
            commitPendingInput()
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            editingChanged(false)
            return
        }
        guard action != .table else {
            commitPendingInput()
            onInsertTable?()
            return
        }
        if action == .undo {
            commitPendingInput()
            undoManager.undo()
            refreshUndoState()
            if let view = textView { updateBlock(view) }
            return
        }
        if action == .redo {
            commitPendingInput()
            undoManager.redo()
            refreshUndoState()
            if let view = textView { updateBlock(view) }
            return
        }
        guard let view = textView, view.isEditable else { return }
        if !view.isFirstResponder {
            _ = view.becomeFirstResponder()
        }
        if view.markedTextRange != nil {
            view.unmarkText()
        }
        // The bar may be tapped after focus shifted briefly: restore the caret
        // the person last placed instead of applying at the file start.
        let selection = view.selectedRange.length > 0 || view.isFirstResponder ? view.selectedRange : lastSelection
        let edit: LAAMarkdownEdit
        switch action {
        case .dismissKeyboard, .undo, .redo, .table: return
        case .indent(let outdent):
            guard let change = LAAMarkdownFormat.indentChange(text: view.text, selection: selection, outdent: outdent) else { return }
            edit = change
        case .block(let target):
            edit = LAAMarkdownFormat.setBlock(target, text: view.text, selection: selection)
        case .checkbox:
            edit = LAAMarkdownFormat.toggleCheckbox(text: view.text, selection: selection)
        case .inline(let marker):
            edit = LAAMarkdownFormat.wrapInline(marker, text: view.text, selection: selection)
        }
        view.apply(edit)
        block = LAAMarkdownFormat.blockStyle(at: edit.selection.location, in: edit.text)
        refreshUndoState()
    }
}

/// A text view that draws list glyphs in the margin (the characters stay in
/// the source, hidden) and lets a tap on a checkbox tick it.
final class LAAMarkdownUITextView: UITextView {
    // TextKit moves attributes with source characters, so only the edited
    // paragraph's markers need replacing when UTF-16 offsets shift.
    static let listGlyphAttribute = NSAttributedString.Key("laa.markdown.listGlyph")
    var glyphs: [LAAMarkdownStyler.Glyph] { glyphs(in: NSRange(location: 0, length: textStorage.length)) }

    func setGlyphs(_ glyphs: [LAAMarkdownStyler.Glyph], in range: NSRange) {
        if range.length > 0 {
            textStorage.removeAttribute(Self.listGlyphAttribute, range: range)
            for glyph in glyphs where NSLocationInRange(glyph.lineLocation, range) {
                textStorage.addAttribute(Self.listGlyphAttribute, value: NSNumber(value: glyph.kind.marker),
                                         range: NSRange(location: glyph.lineLocation, length: 1))
            }
        }
        setNeedsDisplay()
    }

    private func glyphs(in range: NSRange) -> [LAAMarkdownStyler.Glyph] {
        guard range.length > 0 else { return [] }
        var result: [LAAMarkdownStyler.Glyph] = []
        textStorage.enumerateAttribute(Self.listGlyphAttribute, in: range, options: [.longestEffectiveRangeNotRequired]) { value, run, _ in
            guard let marker = (value as? NSNumber)?.intValue, let kind = LAAMarkdownStyler.Glyph.Kind(marker: marker) else { return }
            result.append(.init(lineLocation: run.location, kind: kind))
        }
        return result
    }

    override var undoManager: UndoManager? { session?.undoManager ?? super.undoManager }
    var onOpenLink: ((String) -> Void)?
    var onPasteImage: ((NSItemProvider) -> Void)?
    var onTraitsChanged: (() -> Void)?
    /// Composer text size scale for the Brain editor. Changing it updates the
    /// view's fallback font; the coordinator restyles the text right after.
    var inputScale: CGFloat = LAAMarkdownStyler.storedInputScale() {
        didSet {
            guard abs(inputScale - oldValue) > 0.0001, acceptsLiveStyling else { return }
            font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: LAAMarkdownStyler.inputBodySize(scale: inputScale)))
        }
    }
    var segmentID: UUID?
    var onCheckboxTap: ((Int) -> Void)?
    var onTextSettled: (() -> Void)?
    var onSelectionSettled: (() -> Void)?
    weak var session: LAAMarkdownEditingSession?
    private(set) var applying = false
    /// A command replaces the whole document through the text input system,
    /// which drops every attribute it had: the next pass must style all of it,
    /// not only the caret's paragraph.
    var needsFullRestyleAfterEdit = false
    private var wantsInitialFocus = false
    private var didInitialFocus = false
    private var initialFocusScheduled = false
    private var needsCaretReveal = false
    private var lastLaidOutSize: CGSize = .zero

    func requestCaretReveal() {
        needsCaretReveal = true
        setNeedsLayout()
    }

    func requestInitialFocus(_ requested: Bool) {
        wantsInitialFocus = wantsInitialFocus || requested
        fulfillInitialFocus()
    }

    func requestExplicitFocus() {
        didInitialFocus = false
        wantsInitialFocus = true
        fulfillInitialFocus()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        fulfillInitialFocus()
    }

    private func fulfillInitialFocus() {
        guard wantsInitialFocus, !didInitialFocus, !initialFocusScheduled, window != nil, isEditable else { return }
        initialFocusScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.initialFocusScheduled = false
            guard self.window != nil, self.isEditable, !self.didInitialFocus else { return }
            self.didInitialFocus = self.becomeFirstResponder()
        }
    }

    /// False while an IME composes: restyling or replacing characters then
    /// would abandon the conversion the person is in the middle of.
    var acceptsLiveStyling: Bool { markedTextRange == nil }

    /// The text this view may publish right now. Nil while an IME composes or
    /// once the view has left the hierarchy: publishing either would overwrite
    /// a newer draft.
    func settledTextForAdoption() -> String? {
        guard window != nil, acceptsLiveStyling else { return nil }
        return text
    }

    init() {
        super.init(frame: .zero, textContainer: nil)
        isEditable = true
        isSelectable = true
        isScrollEnabled = false
        backgroundColor = .clear
        textContainerInset = UIEdgeInsets(top: 2, left: 0, bottom: 2, right: 0)
        textContainer.lineFragmentPadding = 0
        textContainer.widthTracksTextView = true
        textContainer.heightTracksTextView = false
        alwaysBounceHorizontal = false
        showsHorizontalScrollIndicator = false
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        adjustsFontForContentSizeCategory = true
        showsVerticalScrollIndicator = false
        font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: LAAMarkdownStyler.inputBodySize(scale: inputScale)))
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.cancelsTouchesInView = true
        tap.delegate = self
        addGestureRecognizer(tap)
        registerForTraitChanges([
            UITraitUserInterfaceStyle.self,
            UITraitPreferredContentSizeCategory.self,
            UITraitAccessibilityContrast.self
        ]) { (self: LAAMarkdownUITextView, _) in
            self.onTraitsChanged?()
            self.setNeedsDisplay()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func paste(_ sender: Any?) {
        if isEditable, let onPasteImage,
           let provider = UIPasteboard.general.itemProviders.first(where: { $0.hasItemConformingToTypeIdentifier("public.image") }) {
            onPasteImage(provider)
        } else { super.paste(sender) }
    }

    var emptyLastParagraphKind: LAAMarkdownBlockKind?
    func literalKind(at location: Int) -> LAAMarkdownBlockKind? {
        if location == textStorage.length {
            switch emptyLastParagraphKind {
            case .code, .frontmatter: return emptyLastParagraphKind
            default: return nil
            }
        }
        guard location < textStorage.length,
              let kind = textStorage.attribute(LAAMarkdownFormat.literalTypingAttribute, at: location, effectiveRange: nil) as? String else { return nil }
        return kind == "frontmatter" ? .frontmatter : .code
    }

    override func insertText(_ text: String) {
        let beforeText = self.text ?? ""
        let beforeSelection = selectedRange
        let tracked = session?.trackedUndoManager
        let beforeCount = tracked?.registrationCount ?? 0
        super.insertText(text)
        bridgeSessionUndoIfMissed(tracked: tracked, beforeCount: beforeCount,
                                  beforeText: beforeText, beforeSelection: beforeSelection)
    }

    @discardableResult func replaceLocally(_ selection: NSRange, with replacement: String, caret: Int? = nil) -> Bool {
        guard isEditable, acceptsLiveStyling,
              let from = position(from: beginningOfDocument, offset: selection.location),
              let to = position(from: from, offset: selection.length),
              let range = textRange(from: from, to: to) else { return false }
        let beforeText = self.text ?? ""
        let beforeSelection = selectedRange
        let tracked = session?.trackedUndoManager
        let beforeCount = tracked?.registrationCount ?? 0
        (delegate as? LAAMarkdownTextView.Coordinator)?.prepareLocalizedEdit(self, range: selection, replacement: replacement)
        applying = true
        replace(range, withText: replacement)
        selectedRange = NSRange(location: caret ?? selection.location + replacement.utf16.count, length: 0)
        applying = false
        bridgeSessionUndoIfMissed(tracked: tracked, beforeCount: beforeCount,
                                  beforeText: beforeText, beforeSelection: beforeSelection)
        delegate?.textViewDidChange?(self)
        onSelectionSettled?()
        return true
    }

    private func bridgeSessionUndoIfMissed(tracked: LAAMarkdownTrackedUndoManager?, beforeCount: Int,
                                           beforeText: String, beforeSelection: NSRange) {
        guard let undo = tracked, !undo.isUndoing, !undo.isRedoing else { return }
        guard undo.registrationCount == beforeCount else { return }
        let afterText = self.text ?? ""
        guard afterText != beforeText else { return }
        if let native = super.undoManager, native !== undo, native.canUndo {
            native.removeAllActions()
        }
        registerTextUndo(from: beforeText, selection: beforeSelection, to: afterText, afterSelection: selectedRange)
    }

    private func registerTextUndo(from beforeText: String, selection beforeSelection: NSRange,
                                  to afterText: String, afterSelection: NSRange) {
        guard let undo = session?.undoManager else { return }
        undo.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated {
                target.applyUndoText(beforeText, selection: beforeSelection,
                                     inverseText: afterText, inverseSelection: afterSelection)
            }
        }
    }

    private func applyUndoText(_ nextText: String, selection nextSelection: NSRange,
                               inverseText: String, inverseSelection: NSRange) {
        registerTextUndo(from: inverseText, selection: inverseSelection, to: nextText, afterSelection: nextSelection)
        let length = (nextText as NSString).length
        let clamped = NSRange(
            location: min(nextSelection.location, length),
            length: min(nextSelection.length, max(0, length - min(nextSelection.location, length)))
        )
        applying = true
        text = nextText
        selectedRange = clamped
        applying = false
        needsFullRestyleAfterEdit = true
        delegate?.textViewDidChange?(self)
        onSelectionSettled?()
    }

    /// Whole-document edit from a toolbar command. Goes through the text
    /// input system so one undo step puts the previous text back.
    func apply(_ edit: LAAMarkdownEdit, revealCaret: Bool = true) {
        guard markedTextRange == nil else { return }
        // Apply only the changed characters. Selecting and replacing the entire
        // note made UIKit reveal its end before returning to the list caret.
        let old = text ?? ""
        var oldStart = old.startIndex, newStart = edit.text.startIndex
        while oldStart < old.endIndex, newStart < edit.text.endIndex, old[oldStart] == edit.text[newStart] {
            old.formIndex(after: &oldStart); edit.text.formIndex(after: &newStart)
        }
        var oldEnd = old.endIndex, newEnd = edit.text.endIndex
        while oldEnd > oldStart, newEnd > newStart,
              old[old.index(before: oldEnd)] == edit.text[edit.text.index(before: newEnd)] {
            old.formIndex(before: &oldEnd); edit.text.formIndex(before: &newEnd)
        }
        let changed = NSRange(oldStart..<oldEnd, in: old)
        let inserted = String(edit.text[newStart..<newEnd])
        let length = (edit.text as NSString).length
        let clampedSelection = NSRange(
            location: min(edit.selection.location, length),
            length: min(edit.selection.length, max(0, length - min(edit.selection.location, length)))
        )
        guard changed.length > 0 || !inserted.isEmpty else {
            if selectedRange != clampedSelection {
                selectedRange = clampedSelection
                onSelectionSettled?()
            }
            return
        }
        guard let from = position(from: beginningOfDocument, offset: changed.location),
              let to = position(from: from, offset: changed.length), let range = textRange(from: from, to: to) else { return }
        applying = true
        replace(range, withText: inserted)
        selectedRange = clampedSelection
        applying = false
        needsFullRestyleAfterEdit = true
        let source = textStorage.string as NSString
        let para = LAAMarkdownFormat.paragraph(in: source, at: clampedSelection.location)
        typingAttributes = LAAMarkdownStyler.baseTypingAttributes(
            for: source, at: clampedSelection.location, literalKind: literalKind(at: para.location),
            inputScale: inputScale
        )
        if revealCaret { requestCaretReveal() }
        onTextSettled?()
        onSelectionSettled?()
        setNeedsDisplay()
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            didInitialFocus = true
            session?.didBeginEditing(self)
            requestCaretReveal()
        }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { session?.didEndEditing(self) }
        return accepted
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // This view is a paragraph inside the document's vertical scroll view.
        // UITextView can still change its internal offset to reveal a caret.
        if contentOffset != .zero { contentOffset = .zero }
        if needsCaretReveal, isFirstResponder, markedTextRange == nil {
            needsCaretReveal = false
            revealCaretInDocument()
        }
        if bounds.size != lastLaidOutSize {
            lastLaidOutSize = bounds.size
            setNeedsDisplay()
        }
    }

    private var lastRevealedCaret: CGRect = .null
    private var lastViewportSize: CGSize = .zero
    private var lastViewportInsets = UIEdgeInsets.zero

    // MARK: Caret

    /// UITextView draws the caret as tall as the line's box, and these lines
    /// are 1.7 times their font (headings add space above), so the caret stood
    /// far taller than the text. It is drawn from the typing font's ascender
    /// to its descender on the line's own baseline, read from TextKit 2's line
    /// fragments; when that geometry is unavailable the system's box is kept.
    override func caretRect(for position: UITextPosition) -> CGRect {
        let system = super.caretRect(for: position)
        return textCaretRect(for: position, system: system) ?? system
    }

    /// The line box the system would draw. Revealing the caret keeps using it,
    /// so the whole line, not only its glyphs, scrolls into view as before.
    func systemCaretRect(for position: UITextPosition) -> CGRect {
        super.caretRect(for: position)
    }

    private func textCaretRect(for position: UITextPosition, system: CGRect) -> CGRect? {
        guard !system.isNull, !system.isInfinite, system.height > 0,
              let manager = textLayoutManager else { return nil }
        let offset = self.offset(from: beginningOfDocument, to: position)
        guard let font = caretFont(at: offset),
              let line = caretLine(at: offset, near: system, manager: manager) else { return nil }
        let height = font.ascender - font.descender
        // A blank line is shorter than the text typed into it; a taller caret
        // would reach into the rows around it, so the system's box stays.
        guard height > 0, height <= line.bounds.height else { return nil }
        let scale = max(traitCollection.displayScale, 1)
        // Hidden markers set an empty item's baseline at the box's foot; the
        // caret never hangs below the line.
        let top = (min(line.baseline - font.ascender, line.bounds.maxY - height) * scale).rounded() / scale
        return CGRect(x: system.minX, y: top, width: system.width, height: (height * scale).rounded() / scale)
    }

    /// The font the next character takes: the typing attributes at the caret,
    /// otherwise the text at that position. Hidden Markdown markers (0.1 pt)
    /// never size the caret.
    private func caretFont(at offset: Int) -> UIFont? {
        func visible(_ value: Any?) -> UIFont? {
            guard let font = value as? UIFont, font.pointSize >= 1 else { return nil }
            return font
        }
        let selection = selectedRange
        if selection.length == 0, selection.location == offset || markedTextRange != nil,
           let font = visible(typingAttributes[.font]) {
            return font
        }
        let storage = textStorage
        for index in [offset, offset - 1] where index >= 0 && index < storage.length {
            if let font = visible(storage.attribute(.font, at: index, effectiveRange: nil)) { return font }
        }
        // An item that holds only its hidden marker (UITextView's own font is
        // the first character's, often a hidden heading mark): the body size
        // its text will take.
        return UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: LAAMarkdownStyler.inputBodySize(scale: inputScale)))
    }

    /// The baseline and box, in this view's coordinates, of the line fragment
    /// the system placed the caret on.
    private func caretLine(at offset: Int, near system: CGRect,
                           manager: NSTextLayoutManager) -> (baseline: CGFloat, bounds: CGRect)? {
        let start = manager.documentRange.location
        var fragments: [NSTextLayoutFragment] = []
        for index in [offset, offset - 1] where index >= 0 {
            guard let location = manager.location(start, offsetBy: index),
                  let fragment = manager.textLayoutFragment(for: location),
                  !fragments.contains(where: { $0 === fragment }) else { continue }
            fragments.append(fragment)
        }
        let inset = textContainerInset
        var best: (baseline: CGFloat, bounds: CGRect, matchesText: Bool, distance: CGFloat)?
        for fragment in fragments {
            let frame = fragment.layoutFragmentFrame
            let local = offset - manager.offset(from: start, to: fragment.rangeInElement.location)
            for line in fragment.textLineFragments {
                let bounds = line.typographicBounds.offsetBy(dx: frame.minX + inset.left, dy: frame.minY + inset.top)
                guard bounds.height > 0 else { continue }
                let range = line.characterRange
                let matchesText = NSLocationInRange(local, range) || NSMaxRange(range) == local
                let distance = abs(bounds.midY - system.midY)
                // Text position first; at a soft wrap both lines hold the
                // offset, and the one the system drew on is the nearer.
                if let current = best,
                   current.matchesText && !matchesText || (current.matchesText == matchesText && current.distance <= distance) {
                    continue
                }
                best = (bounds.minY + line.glyphOrigin.y, bounds, matchesText, distance)
            }
        }
        // A line that does not overlap the system's box is not the caret's.
        guard let best, best.bounds.minY < system.maxY, best.bounds.maxY > system.minY else { return nil }
        return (best.baseline, best.bounds)
    }

    private func revealCaretInDocument() {
        guard let selectedTextRange else { return }
        let caret = systemCaretRect(for: selectedTextRange.end)
        guard !caret.isNull, !caret.isInfinite, caret.height > 0 else { return }
        var ancestor = superview
        while let container = ancestor {
            if let scroll = container as? UIScrollView, scroll.isScrollEnabled {
                guard caret != lastRevealedCaret || scroll.bounds.size != lastViewportSize || scroll.adjustedContentInset != lastViewportInsets else { return }
                lastRevealedCaret = caret; lastViewportSize = scroll.bounds.size; lastViewportInsets = scroll.adjustedContentInset
                let padded = CGRect(
                    x: caret.minX,
                    y: max(0, caret.minY - 12),
                    width: max(caret.width, 2),
                    height: caret.height + 32
                )
                let target = convert(padded, to: scroll)
                let clamped = CGRect(
                    x: max(0, target.minX),
                    y: max(0, target.minY),
                    width: target.width,
                    height: target.height
                )
                scroll.scrollRectToVisible(clamped, animated: false)
                break
            }
            ancestor = container.superview
        }
    }

    override func draw(_ rect: CGRect) {
        super.draw(rect)
        guard !rect.isEmpty else { return }
        let ink = UIColor(LAAColor.secondaryText)
        let accent = UIColor(LAAColor.link)
        let checkmarkInk = UIColor(LAAColor.ownBubbleText)
        for (glyph, line) in positionedGlyphs(in: rect) where line.intersects(rect.insetBy(dx: -40, dy: -24)) {
            let x = max(line.minX - LAAMarkdownStyler.gutter + 2, 0)
            switch glyph.kind {
            case .bullet:
                let size: CGFloat = 5
                let dot = CGRect(x: x + 5, y: line.midY - size / 2 + 1, width: size, height: size)
                ink.setFill()
                UIBezierPath(ovalIn: dot).fill()
            case .checkbox(let checked):
                let box = checkboxRect(in: line)
                let path = UIBezierPath(ovalIn: box)
                path.lineWidth = 1.4
                if checked {
                    accent.setFill()
                    path.fill()
                    let check = UIBezierPath()
                    check.move(to: CGPoint(x: box.minX + 4, y: box.midY))
                    check.addLine(to: CGPoint(x: box.minX + 7, y: box.maxY - 4))
                    check.addLine(to: CGPoint(x: box.maxX - 3, y: box.minY + 4))
                    check.lineWidth = 2
                    check.lineCapStyle = .round
                    check.lineJoinStyle = .round
                    checkmarkInk.setStroke()
                    check.stroke()
                } else {
                    ink.setStroke()
                    path.stroke()
                }
            }
        }
    }

    private func positionedGlyphs(in rect: CGRect) -> [(LAAMarkdownStyler.Glyph, CGRect)] {
        // Drawing and hit testing read just the paragraphs around the visible
        // region, including a generous margin for glyphs that straddle its edge.
        let source = textStorage.string as NSString
        guard source.length > 0 else { return [] }
        let x = bounds.midX
        let top = closestPosition(to: CGPoint(x: x, y: max(0, rect.minY - 48)))
        let bottom = closestPosition(to: CGPoint(x: x, y: rect.maxY + 48))
        let start = top.map { offset(from: beginningOfDocument, to: $0) } ?? 0
        let end = bottom.map { offset(from: beginningOfDocument, to: $0) } ?? source.length
        let lower = LAAMarkdownFormat.paragraph(in: source, at: min(start, end))
        let upper = LAAMarkdownFormat.paragraph(in: source, at: max(start, end))
        let range = NSRange(location: lower.location, length: max(0, NSMaxRange(upper) - lower.location))
        let glyphs = glyphs(in: range)
        guard !glyphs.isEmpty else { return [] }
        guard let manager = textLayoutManager else {
            return glyphs.compactMap { glyph in lineRect(for: glyph.lineLocation).map { (glyph, $0) } }
        }
        // Walk TextKit 2 fragments directly so empty list items (`- [ ] `) and
        // multi-line lists always get accurate baseline/box geometry.
        let startOfDocument = manager.documentRange.location
        let startOfRange = manager.location(startOfDocument, offsetBy: range.location) ?? startOfDocument
        let inset = textContainerInset
        var index = 0
        var result: [(LAAMarkdownStyler.Glyph, CGRect)] = []
        result.reserveCapacity(glyphs.count)
        manager.enumerateTextLayoutFragments(from: startOfRange, options: [.ensuresLayout]) { fragment in
            let fragmentRange = fragment.rangeInElement
            let lower = manager.offset(from: startOfDocument, to: fragmentRange.location)
            let upper = manager.offset(from: startOfDocument, to: fragmentRange.endLocation)
            let frame = fragment.layoutFragmentFrame
            while index < glyphs.count, glyphs[index].lineLocation < upper {
                let glyph = glyphs[index]
                index += 1
                let local = glyph.lineLocation - lower
                if local >= 0, let line = fragment.textLineFragments.first(where: { NSLocationInRange(local, $0.characterRange) }) {
                    let box = line.typographicBounds.offsetBy(dx: frame.minX + inset.left, dy: frame.minY + inset.top)
                    if box.height > 0 { result.append((glyph, box)); continue }
                }
                if let box = lineRect(for: glyph.lineLocation) { result.append((glyph, box)) }
            }
            return index < glyphs.count
        }
        while index < glyphs.count {
            let glyph = glyphs[index]
            if let box = lineRect(for: glyph.lineLocation) { result.append((glyph, box)) }
            index += 1
        }
        return result
    }

    private func lineRect(for location: Int) -> CGRect? {
        guard location >= 0, location <= textStorage.length,
              let position = position(from: beginningOfDocument, offset: location),
              let range = textRange(from: position, to: position) else { return nil }
        let rect = firstRect(for: range)
        if !rect.isNull, !rect.isInfinite, rect.height > 0 { return rect }
        let fallback = systemCaretRect(for: position)
        guard !fallback.isNull, !fallback.isInfinite, fallback.height > 0 else { return nil }
        return fallback
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: self)
        if let location = checkboxLocation(at: point) { onCheckboxTap?(location) }
        else if let target = linkTarget(at: point) { onOpenLink?(target) }
    }

    private func linkTarget(at point: CGPoint) -> String? {
        guard !isFirstResponder, onOpenLink != nil, let position = closestPosition(to: point) else { return nil }
        let location = offset(from: beginningOfDocument, to: position)
        for link in LAAMarkdownSourceLinks.links(in: text) {
            if NSLocationInRange(location, link.range) { return link.target }
        }
        return nil
    }

    func checkboxLocation(at point: CGPoint) -> Int? {
        var nearest: (location: Int, distance: CGFloat)?
        let touch = CGRect(origin: point, size: .zero).insetBy(dx: -22, dy: -22)
        for (glyph, line) in positionedGlyphs(in: touch) {
            guard case .checkbox = glyph.kind else { continue }
            let target = checkboxRect(in: line).insetBy(dx: -11, dy: -11)
            guard target.contains(point) else { continue }
            let distance = abs(point.y - line.midY)
            if distance < (nearest?.distance ?? .greatestFiniteMagnitude) { nearest = (glyph.lineLocation, distance) }
        }
        return nearest?.location
    }

    private func checkboxRect(in line: CGRect) -> CGRect {
        let size: CGFloat = 22
        let gap: CGFloat = 8
        return CGRect(x: max(line.minX - size - gap, 0), y: line.midY - size / 2, width: size, height: size)
    }
}

extension LAAMarkdownUITextView: UIGestureRecognizerDelegate {
    /// Only a tap on a checkbox is taken from the text view; every other touch
    /// keeps the system's selection and caret behaviour.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer is UITapGestureRecognizer else { return true }
        if checkboxLocation(at: touch.location(in: self)) != nil || linkTarget(at: touch.location(in: self)) != nil { return true }
        return false
    }
}
#endif
