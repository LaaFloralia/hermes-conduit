#if LAA_BUILD && DEBUG
import XCTest
import SwiftUI
@testable import Conduit

final class LAAMarkdownInteractionTests: XCTestCase {
    func testMetadataAndUnknownMarkdownRemainByteIdentical() {
        for source in ["---\r\ncustom: [x, y]\r\nunknown: |\r\n  value\r\n...\r\n\r\n:::custom\r\nBody", "---\na: b\n---", "---\nunclosed\nBody", "plain\n"] {
            let document = LAABrainEditableSource(source)
            XCTAssertEqual(Data(document.replacingBody(document.body).utf8), Data(source.utf8))
            XCTAssertEqual(document.replacingBody(document.body + "追加"), source + "追加")
        }
    }

    @MainActor func testReadingPositionIsScopedByVaultAndDocument() {
        let positions = LAABrainReadingPositions()
        positions.remember(520, for: "vault-A/note")
        positions.remember(90, for: "vault-B/note")
        positions.remember(-10, for: "vault-A/note")
        XCTAssertEqual(positions.offset(for: "vault-A/note"), 520)
        XCTAssertEqual(positions.offset(for: "vault-B/note"), 90)
        XCTAssertEqual(positions.offset(for: "other"), 0)
    }

    func testSourceLinksKeepOriginalOffsetsAndIgnoreCode() {
        let source = "prefix\n[[Other#Details|次のメモ]]\n`[[code]]`\n```\n[[fenced]]\n```\n[text](https://example.com)"
        let links = LAAMarkdownSourceLinks.links(in: source)
        XCTAssertEqual(links.map(\.target), ["Other#Details|次のメモ", "https://example.com"])
        XCTAssertEqual((source as NSString).substring(with: links[0].range), "[[Other#Details|次のメモ]]")
    }

    @MainActor func testAttachmentSegmentsKeepTheirOriginalPositionAndBytes() {
        for source in ["前\n\n![[Assets/image.png]]\n\n後", "![[Other]]", "\n![a](Assets/a.png)\r\n後\r\n", "```\n![[literal]]\n```"] {
            let model = LAAMarkdownDocumentModel(text: source) { _ in }
            XCTAssertEqual(Data(model.sourceText.utf8), Data(source.utf8))
            if !source.hasPrefix("```") {
                XCTAssertTrue(model.segments.contains { if case .attachment = $0.content { return true }; return false })
            }
        }
    }

    @MainActor func testImageInsertionPromotesOnlyTheAffectedRunAndReturnsCaretAfterTheImage() throws {
        var saved = ""
        let model = LAAMarkdownDocumentModel(text: "![[existing.jpg]]\nAlpha omega\n![[tail.jpg]]", onChange: { saved = $0 })
        let before = try XCTUnwrap(model.segments.first?.id)
        let tail = model.segments[2].id
        let insertion = try XCTUnwrap(model.imageInsertion(at: NSRange(location: 6, length: 0)))
        let caret = try XCTUnwrap(model.insertImage("new.jpg", at: insertion))
        XCTAssertEqual(saved, "![[existing.jpg]]\nAlpha \n![[new.jpg]]\nomega\n![[tail.jpg]]")
        XCTAssertEqual(model.segments.first?.id, before)
        XCTAssertEqual(model.segments[4].id, tail)
        guard case .attachment("![[new.jpg]]") = model.segments[2].content,
              case .text("omega")? = model.segment(caret)?.content else { return XCTFail("Preview and caret run missing") }
        XCTAssertEqual(model.activeTextSegment, caret)
    }

    @MainActor func testAttachmentUndoRestoresExactBytesAndSelectedRange() throws {
        let selectedText = "\u{2000B}"
        let source = "![[old.jpg]]\r\nAlpha \(selectedText) omega\r\n![[end.jpg]]"
        let session = LAAMarkdownEditingSession()
        let undo = session.undoManager
        undo.groupsByEvent = false
        var saved = ""
        let model = LAAMarkdownDocumentModel(text: source) { saved = $0 }
        let original = try XCTUnwrap(model.activeTextSegment)
        let selected = NSRange(location: 6, length: 2) // One scalar, two UTF-16 code units.
        let initialView = LAAMarkdownUITextView()
        if case let .text(text)? = model.segment(original)?.content { initialView.text = text }
        initialView.selectedRange = selected
        let insertion = try XCTUnwrap(model.imageInsertion(at: initialView.selectedRange))
        var restoredRange: NSRange?
        undo.beginUndoGrouping()
        let result = model.insertImage("new.jpg", at: insertion, undoManager: undo) { [weak session] id, range in
            restoredRange = range
            session?.scheduleAttachmentSelection(id, range)
        }
        undo.endUndoGrouping()
        let inserted = try XCTUnwrap(result)
        XCTAssertFalse(saved.contains(selectedText))
        XCTAssertEqual(restoredRange, NSRange(location: 0, length: 0))
        session.apply(.undo)
        XCTAssertEqual(Data(saved.utf8), Data(source.utf8))
        XCTAssertEqual(model.activeTextSegment, original)
        XCTAssertEqual(restoredRange, selected)
        let restoredView = LAAMarkdownUITextView()
        restoredView.segmentID = original
        restoredView.session = session
        restoredView.text = initialView.text
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 440, height: 956))
        let controller = UIViewController()
        window.rootViewController = controller
        controller.view.addSubview(restoredView)
        restoredView.frame = window.bounds
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        session.restoreAttachmentCaret(in: restoredView)
        XCTAssertEqual(restoredView.selectedRange, selected)
        session.apply(.redo)
        XCTAssertEqual(model.activeTextSegment, inserted)
        XCTAssertEqual(restoredRange, NSRange(location: 0, length: 0))
    }

    @MainActor func testCoordinatorEditsOnlyTheAffectedChecklistGlyphRange() throws {
        let prefix = String(repeating: "- [ ] Earlier task\n", count: 1_200)
        let source = prefix + "- [ ] Target\n- [ ] Tail"
        let parent = LAAMarkdownTextView(text: source, session: .init(), height: .constant(44),
                                        autoFocus: false, isEnabled: true, onTextChange: { _ in }, onSelectionChange: { _ in })
        let coordinator = parent.makeCoordinator()
        let view = LAAMarkdownUITextView()
        view.text = source
        view.delegate = coordinator
        coordinator.attach(view)
        XCTAssertEqual(view.glyphs.count, 1_202)
        let row = (prefix as NSString).length
        view.selectedRange = NSRange(location: row + 3, length: 0)
        // A diagnostic marker outside the edited paragraph must survive; a
        // whole-list recompute would replace it with the original checkbox.
        let marker = LAAMarkdownUITextView.listGlyphAttribute
        view.textStorage.addAttribute(marker, value: NSNumber(value: LAAMarkdownStyler.Glyph.Kind.bullet.marker),
                                      range: NSRange(location: 0, length: 1))
        XCTAssertTrue(view.replaceLocally(NSRange(location: row + 3, length: 1), with: "x"))
        XCTAssertTrue(view.replaceLocally(NSRange(location: row + 6, length: 0), with: "New "))
        XCTAssertEqual(view.glyphs.first, .init(lineLocation: 0, kind: .bullet))
        XCTAssertEqual(Array(view.glyphs.suffix(2)), [
            .init(lineLocation: row, kind: .checkbox(checked: true)),
            .init(lineLocation: row + "- [x] New Target\n".utf16.count, kind: .checkbox(checked: false)),
        ])

        // The adjacent, untouched row must keep its marker and move with the
        // text, even when Return replaces the entire paragraph above it.
        func location(_ text: String) -> Int { (view.text as NSString).range(of: text).location }
        view.textStorage.addAttribute(marker, value: NSNumber(value: LAAMarkdownStyler.Glyph.Kind.bullet.marker),
                                      range: NSRange(location: location("- [ ] Tail"), length: 1))
        func assertUntouchedMarkers(file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(view.glyphs.first, .init(lineLocation: 0, kind: .bullet), file: file, line: line)
            XCTAssertEqual(view.glyphs.last, .init(lineLocation: location("- [ ] Tail"), kind: .bullet), file: file, line: line)
        }
        func pressListReturn(at offset: Int) {
            XCTAssertFalse(coordinator.textView(view, shouldChangeTextIn: NSRange(location: offset, length: 0), replacementText: "\n"))
        }
        pressListReturn(at: location("Target"))
        XCTAssertTrue(view.text.hasSuffix("- [x] New \n- [ ] Target\n- [ ] Tail"))
        XCTAssertEqual(view.glyphs.dropLast().last, .init(lineLocation: location("- [ ] Target"), kind: .checkbox(checked: false)))
        assertUntouchedMarkers()

        // A raw split and backspace across its newline have different old/new
        // paragraph counts from auto-continuation, but the same local scope.
        let split = location("Target") + 3
        XCTAssertTrue(view.replaceLocally(NSRange(location: split, length: 0), with: "\n"))
        XCTAssertTrue(view.text.contains("- [ ] Tar\nget\n"))
        assertUntouchedMarkers()
        let newline = NSRange(location: split, length: 1)
        XCTAssertTrue(coordinator.textView(view, shouldChangeTextIn: newline, replacementText: ""))
        XCTAssertTrue(view.replaceLocally(newline, with: ""))
        XCTAssertTrue(view.text.contains("- [ ] Target\n"))
        assertUntouchedMarkers()

        pressListReturn(at: location("Target") + "Target".utf16.count)
        XCTAssertTrue(view.text.hasSuffix("- [ ] Target\n- [ ] \n- [ ] Tail"))
        pressListReturn(at: NSMaxRange((view.text as NSString).range(of: "- [ ] \n")) - 1)
        XCTAssertTrue(view.text.hasSuffix("- [ ] Target\n\n- [ ] Tail"))
        XCTAssertEqual(view.glyphs.count, 1_203)
        assertUntouchedMarkers()
    }

    @MainActor func testCoordinatorRescansWhenTextKitEditsADifferentParagraphThanPlanned() {
        let source = "aaa\nxxx\n- [ ] task"
        let planned = NSRange(location: 0, length: 3)
        let fence = NSRange(location: 4, length: 3)
        let checklist = 8
        // Also test a matching first-line value, so replacement text alone
        // cannot pass when TextKit actually edited the second line.
        for replacement in ["bbb", "aaa"] {
            let parent = LAAMarkdownTextView(text: source, session: .init(), height: .constant(44),
                                            autoFocus: false, isEnabled: true, onTextChange: { _ in }, onSelectionChange: { _ in })
            let coordinator = parent.makeCoordinator()
            let view = LAAMarkdownUITextView()
            view.text = source
            view.delegate = coordinator
            coordinator.attach(view)
            XCTAssertEqual(view.glyphs, [.init(lineLocation: checklist, kind: .checkbox(checked: false))])

            XCTAssertTrue(coordinator.textView(view, shouldChangeTextIn: planned, replacementText: replacement))
            view.textStorage.replaceCharacters(in: fence, with: "```") // No matching shouldChangeTextIn call.
            coordinator.textViewDidChange(view)

            XCTAssertEqual(view.text, "aaa\n```\n- [ ] task")
            XCTAssertEqual(view.literalKind(at: checklist), .code)
            XCTAssertTrue(view.glyphs.isEmpty, "The restyle must include the checklist now inside the fence")
        }
    }

    @MainActor func testCoordinatorRescansWhenNewlinesChangeLiteralDelimiters() {
        for (opener, closer, literal) in [("```", "```", LAAMarkdownBlockKind.code), ("~~~", "~~~", .code), ("---", "...", .frontmatter)] {
            let source = "\(opener)\n- [ ] hidden\n\(closer)\n- [ ] after"
            let parent = LAAMarkdownTextView(text: source, session: .init(), height: .constant(44),
                                            autoFocus: false, isEnabled: true, onTextChange: { _ in }, onSelectionChange: { _ in })
            let coordinator = parent.makeCoordinator()
            let view = LAAMarkdownUITextView()
            view.text = source
            view.delegate = coordinator
            coordinator.attach(view)
            func location(_ text: String) -> Int { (view.text as NSString).range(of: text).location }
            XCTAssertEqual(view.literalKind(at: location("- [ ] hidden")), literal)
            XCTAssertEqual(view.glyphs.map(\.lineLocation), [location("- [ ] after")])

            XCTAssertTrue(view.replaceLocally(NSRange(location: 1, length: 0), with: "\n"))
            XCTAssertNil(view.literalKind(at: location("- [ ] hidden")))
            XCTAssertTrue(view.glyphs.contains { $0.lineLocation == location("- [ ] hidden") })
            XCTAssertEqual(view.literalKind(at: location("- [ ] after")), literal == .code ? .code : nil)
            XCTAssertTrue(view.replaceLocally(NSRange(location: 1, length: 1), with: ""))
            XCTAssertEqual(view.text, source)
            XCTAssertEqual(view.literalKind(at: location("- [ ] hidden")), literal)
            XCTAssertEqual(view.glyphs.map(\.lineLocation), [location("- [ ] after")])

            let splitCloser = location("\n\(closer)\n") + 2
            XCTAssertTrue(view.replaceLocally(NSRange(location: splitCloser, length: 0), with: "\n"))
            XCTAssertEqual(view.literalKind(at: location("- [ ] after")), literal)
            XCTAssertTrue(view.glyphs.isEmpty)
            XCTAssertTrue(view.replaceLocally(NSRange(location: splitCloser, length: 1), with: ""))
            XCTAssertNil(view.literalKind(at: location("- [ ] after")))
            XCTAssertEqual(view.glyphs.map(\.lineLocation), [location("- [ ] after")])
        }
    }

    @MainActor func testParagraphRestyleNearEndScansOneParagraphAndKeepsLiteralContext() throws {
        let prefix = "---\nname: fixture\n---\n```\n- a literal bullet\n```\n" + String(repeating: "Long unrelated paragraph.\n", count: 12_000)
        let seed = (prefix + "[]\nAfter") as NSString
        let caret = (prefix as NSString).length + 2
        let edit = try XCTUnwrap(LAAMarkdownFormat.typingShortcut(in: seed, range: .init(location: caret, length: 0), input: " "))
        let source = seed.replacingCharacters(in: edit.range, with: edit.replacement) as NSString
        let range = LAAMarkdownFormat.paragraph(in: source, at: edit.range.location)
        let output = LAAMarkdownStyler.paragraphOutput(in: source, range: range, caretLocation: NSMaxRange(range) - 1,
                                                       literalKind: nil, detectsLinks: true)
        XCTAssertEqual(output.parsedParagraphCount, 1)
        XCTAssertEqual(output.glyphs, [.init(lineLocation: range.location, kind: .checkbox(checked: false))])
        XCTAssertTrue(output.runs.allSatisfy { NSIntersectionRange($0.range, range) == $0.range })
        let literal = LAAMarkdownStyler.paragraphOutput(in: source, range: range, caretLocation: nil,
                                                       literalKind: .code, detectsLinks: true)
        XCTAssertEqual(literal.parsedParagraphCount, 1)
        XCTAssertTrue(literal.glyphs.isEmpty)
        XCTAssertNotNil(literal.runs.first?.attributes[LAAMarkdownFormat.literalTypingAttribute])
    }

    func testReturnInCodeAndFrontmatterDoesNotContinueAList() {
        for source in ["```\n- [ ] literal\n```", "~~~md\n- literal\n~~~", "---\n- literal\n---"] {
            let caret = (source as NSString).range(of: "literal").location + 7
            XCTAssertNil(LAAMarkdownFormat.returnInsertion(text: source, caret: caret), source)
        }
    }

    func testNestedEmptyItemsExitCleanlyAndCRLFIsPreserved() throws {
        for source in ["  - [ ] ", "    - ", "  3. "] {
            let edit = try XCTUnwrap(LAAMarkdownFormat.returnInsertion(text: source, caret: (source as NSString).length))
            XCTAssertEqual(edit.text, "")
            XCTAssertEqual(edit.selection, NSRange(location: 0, length: 0))
        }
        let source = "intro\r\n- [ ] task"
        let next = try XCTUnwrap(LAAMarkdownFormat.returnInsertion(text: source, caret: (source as NSString).length))
        XCTAssertEqual(next.text, source + "\r\n- [ ] ")
    }

    @MainActor func testInlineStylesStayOnTheirOwnLine() throws {
        let source = "Untouched first line\nSecond **bold** and `code`\nThird [[Note|link]]"
        let output = LAAMarkdownStyler.output(for: source, caretLocation: 0)
        let ns = source as NSString
        let styled = NSMutableAttributedString(string: source)
        for run in output.runs where run.range.length > 0 {
            if run.reset { styled.setAttributes(run.attributes, range: run.range) }
            else { styled.addAttributes(run.attributes, range: run.range) }
        }
        let first = try XCTUnwrap(styled.attribute(.font, at: 2, effectiveRange: nil) as? UIFont)
        let bold = try XCTUnwrap(styled.attribute(.font, at: ns.range(of: "bold").location, effectiveRange: nil) as? UIFont)
        XCTAssertFalse(first.fontDescriptor.symbolicTraits.contains(.traitBold))
        XCTAssertTrue(bold.fontDescriptor.symbolicTraits.contains(.traitBold))
        let marker = try XCTUnwrap(styled.attribute(.font, at: ns.range(of: "**").location, effectiveRange: nil) as? UIFont)
        XCTAssertLessThan(marker.pointSize, 1)
    }

    @MainActor func testCompletedChecklistUsesSecondaryInk() throws {
        let output = LAAMarkdownStyler.output(for: "- [x] complete", caretLocation: nil)
        let color = try XCTUnwrap(output.runs.first?.attributes[.foregroundColor] as? UIColor)
        XCTAssertEqual(color, UIColor(LAAColor.secondaryText))
    }

    @MainActor func testReturnKeepsThreeChecklistRowsAndBodySizeCaret() throws {
        let session = LAAMarkdownEditingSession()
        let parent = LAAMarkdownTextView(text: "- [ ] first", session: session, height: .constant(44),
                                       autoFocus: false, isEnabled: true, onTextChange: { _ in }, onSelectionChange: { _ in })
        let coordinator = parent.makeCoordinator()
        let view = LAAMarkdownUITextView()
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let previousWindow = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
        let window = (previousWindow?.windowScene ?? scenes.first).map { UIWindow(windowScene: $0) }
            ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 440, height: 956))
        window.frame = CGRect(x: 0, y: 0, width: 440, height: 956)
        let container = UIViewController()
        container.view.addSubview(view)
        window.rootViewController = container
        window.makeKeyAndVisible()
        defer {
            view.resignFirstResponder()
            view.removeFromSuperview()
            window.isHidden = true
            window.rootViewController = nil
            previousWindow?.makeKeyAndVisible()
        }
        view.frame = CGRect(x: 0, y: 0, width: 400, height: 600)
        view.session = session
        view.text = "- [ ] first"
        view.delegate = coordinator
        coordinator.attach(view)
        _ = view.becomeFirstResponder()
        for label in ["second", "third"] {
            view.selectedRange = NSRange(location: (view.text as NSString).length, length: 0)
            XCTAssertFalse(coordinator.textView(view, shouldChangeTextIn: view.selectedRange, replacementText: "\n"))
            let font = try XCTUnwrap(view.typingAttributes[.font] as? UIFont)
            XCTAssertGreaterThan(font.pointSize, 10, "hidden markers cannot become the typing font")
            view.insertText(label)
            coordinator.textViewDidChange(view)
        }
        XCTAssertEqual(view.text, "- [ ] first\n- [ ] second\n- [ ] third")
        XCTAssertEqual(view.glyphs.count, 3)
        XCTAssertEqual(view.selectedRange.location, (view.text as NSString).length)
        RunLoop.current.run(until: Date())
        view.undoManager?.undo()
        XCTAssertFalse(view.text.hasSuffix("third"))
        RunLoop.current.run(until: Date())
        view.undoManager?.redo()
        XCTAssertTrue(view.text.hasSuffix("third"))
    }

    @MainActor func testLongUnbrokenTextWrapsAndCannotPanItsOrigin() async throws {
        let source = "LEFT " + String(repeating: "abcdefghijklmnopqrstuvwxyz0123456789", count: 14) + " RIGHT\n" + String(repeating: "長い日本語の本文", count: 30)
        let host = UIHostingController(rootView: LAAMarkdownEditor(text: source) { _ in })
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 440, height: 956))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        host.view.frame = window.bounds
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        host.view.layoutIfNeeded()
        func find(_ view: UIView) -> LAAMarkdownUITextView? {
            if let text = view as? LAAMarkdownUITextView { return text }
            return view.subviews.lazy.compactMap(find).first
        }
        let text = try XCTUnwrap(find(host.view))
        XCTAssertLessThanOrEqual(text.bounds.width, 408)
        XCTAssertGreaterThan(text.bounds.width, 300)
        let first = text.caretRect(for: text.beginningOfDocument)
        let end = text.caretRect(for: text.endOfDocument)
        XCTAssertGreaterThan(end.minY, first.minY + 100)
        XCTAssertLessThanOrEqual(end.maxX, text.bounds.maxX + 1)
        text.contentOffset = CGPoint(x: 80, y: 30)
        text.setNeedsLayout(); text.layoutIfNeeded()
        XCTAssertEqual(text.contentOffset, .zero)
        XCTAssertEqual(text.text, source, "layout never rewrites the Markdown")
    }

    @MainActor func testCheckboxTapTargetsKeepAdjacentRowsDistinct() throws {
        let source = "- [ ] first\n- [ ] second\n- [x] third"
        let parent = LAAMarkdownTextView(text: source, session: LAAMarkdownEditingSession(), height: .constant(200),
                                       autoFocus: false, isEnabled: true, onTextChange: { _ in }, onSelectionChange: { _ in })
        let coordinator = parent.makeCoordinator()
        let view = LAAMarkdownUITextView()
        view.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        view.text = source
        coordinator.attach(view)
        view.layoutIfNeeded()
        for glyph in view.glyphs {
            let position = try XCTUnwrap(view.position(from: view.beginningOfDocument, offset: glyph.lineLocation))
            let line = view.caretRect(for: position)
            let x = max(line.minX - LAAMarkdownStyler.gutter + 2, 0) + 9
            XCTAssertEqual(view.checkboxLocation(at: CGPoint(x: x, y: line.midY)), glyph.lineLocation)
            XCTAssertEqual(view.checkboxLocation(at: CGPoint(x: x + 20, y: line.midY)), glyph.lineLocation)
        }
    }

    @MainActor func testCaretIsAsTallAsTheTypingFontNotTheLineBox() throws {
        let source = "# Heading\nBody text\n- [ ] "
        let parent = LAAMarkdownTextView(text: source, session: LAAMarkdownEditingSession(), height: .constant(200),
                                       autoFocus: false, isEnabled: true, onTextChange: { _ in }, onSelectionChange: { _ in })
        let coordinator = parent.makeCoordinator()
        let view = LAAMarkdownUITextView()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 440, height: 956))
        window.addSubview(view)
        window.isHidden = false
        defer { window.isHidden = true }
        view.frame = CGRect(x: 0, y: 0, width: 400, height: 400)
        view.text = source
        view.delegate = coordinator
        coordinator.attach(view)
        view.layoutIfNeeded()
        var heights: [String: CGFloat] = [:]
        // Ends of the heading and the body line, and an empty checklist item
        // whose only characters are hidden markers.
        // The expected font is read from a visible character: "H" for the
        // heading, "B" for the body and the empty item.
        for (label, location, sample) in [("heading", 9, 2), ("body", 19, 10), ("empty item", 26, 10)] {
            view.selectedRange = NSRange(location: location, length: 0)
            coordinator.textViewDidChangeSelection(view)
            view.layoutIfNeeded()
            let position = try XCTUnwrap(view.position(from: view.beginningOfDocument, offset: location))
            let caret = view.caretRect(for: position)
            let line = view.systemCaretRect(for: position)
            let font = try XCTUnwrap(view.textStorage.attribute(.font, at: sample, effectiveRange: nil) as? UIFont)
            XCTAssertEqual(caret.height, font.ascender - font.descender, accuracy: 1, label)
            XCTAssertEqual(caret.minX, line.minX, label)
            heights[label] = caret.height
            // The system sizes an empty item's caret from its hidden markers;
            // the other lines keep the caret inside their own box.
            guard label != "empty item" else { continue }
            XCTAssertLessThan(caret.height, line.height, label)
            XCTAssertGreaterThanOrEqual(caret.minY, line.minY - 0.5, "\(label) stays on its own line")
            XCTAssertLessThanOrEqual(caret.maxY, line.maxY + 0.5, "\(label) stays on its own line")
        }
        XCTAssertGreaterThan(heights["heading"] ?? 0, (heights["body"] ?? 0) + 3, "a heading's caret follows its larger font")
    }

    @MainActor func testEmptyNoteFocusWaitsUntilTheViewHasAWindow() async throws {
        let host = UIHostingController(rootView: LAAMarkdownEditor(text: "", autoFocus: true) { _ in })
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 440, height: 956))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        host.view.frame = window.bounds; host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        func find(_ view: UIView) -> LAAMarkdownUITextView? {
            if let text = view as? LAAMarkdownUITextView { return text }
            return view.subviews.lazy.compactMap(find).first
        }
        let text = try XCTUnwrap(find(host.view))
        XCTAssertTrue(text.isFirstResponder, "empty notes accept input without a tap")
        text.resignFirstResponder(); text.setNeedsLayout(); text.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(text.isFirstResponder, "closing the keyboard does not immediately reopen it")
    }

    @MainActor func testHeadingHierarchyAndLineEndInlineMarkersStayVisible() throws {
        let source = "# H1\n## H2\n### H3\n**bold**"
        let ns = source as NSString
        let endCaret = ns.length
        let output = LAAMarkdownStyler.output(for: source, caretLocation: endCaret)
        let styled = NSMutableAttributedString(string: source)
        for run in output.runs where run.range.length > 0 {
            if run.reset { styled.setAttributes(run.attributes, range: run.range) }
            else { styled.addAttributes(run.attributes, range: run.range) }
        }
        let f1 = try XCTUnwrap(styled.attribute(.font, at: ns.range(of: "H1").location, effectiveRange: nil) as? UIFont)
        let f2 = try XCTUnwrap(styled.attribute(.font, at: ns.range(of: "H2").location, effectiveRange: nil) as? UIFont)
        let f3 = try XCTUnwrap(styled.attribute(.font, at: ns.range(of: "H3").location, effectiveRange: nil) as? UIFont)
        XCTAssertGreaterThan(f1.pointSize, f2.pointSize, "H1 must be larger than H2")
        XCTAssertGreaterThan(f2.pointSize, f3.pointSize, "H2 must be larger than H3")
        // Caret at the very end of `**bold**` must keep `**` markers visible (not collapsed to 0.1pt).
        let openStars = try XCTUnwrap(styled.attribute(.font, at: ns.range(of: "**bold**").location, effectiveRange: nil) as? UIFont)
        XCTAssertGreaterThan(openStars.pointSize, 10, "caret at line end must keep inline markers visible")
    }

    @MainActor func testBaseTypingAttributesAreNeverHiddenOnEmptyMarkers() throws {
        for sample in ["- [ ] ", "- ", "## "] {
            let ns = sample as NSString
            let attrs = LAAMarkdownStyler.baseTypingAttributes(for: ns, at: ns.length, literalKind: nil)
            let font = try XCTUnwrap(attrs[.font] as? UIFont)
            let color = try XCTUnwrap(attrs[.foregroundColor] as? UIColor)
            XCTAssertGreaterThan(font.pointSize, 10, "typing font on \(sample) must be visible")
            XCTAssertNotEqual(color, .clear, "typing color on \(sample) must be visible")
        }
    }

    @MainActor func testJapaneseIMECommitViaSelectionChangeFlushesToModel() throws {
        var latest = ""
        let session = LAAMarkdownEditingSession()
        let parent = LAAMarkdownTextView(text: "前", session: session, height: .constant(44),
                                       autoFocus: false, isEnabled: true,
                                       onTextChange: { latest = $0 }, onSelectionChange: { _ in })
        let coordinator = parent.makeCoordinator()
        let view = LAAMarkdownUITextView()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 440, height: 956))
        window.addSubview(view)
        view.text = "前"
        view.delegate = coordinator
        coordinator.attach(view)
        view.selectedRange = NSRange(location: 1, length: 0)
        view.setMarkedText("かな", selectedRange: NSRange(location: 2, length: 0))
        coordinator.textViewDidChange(view)
        XCTAssertEqual(latest, "", "marked composition is not published mid-IME")
        // Simulate UIKit clearing markedTextRange and firing only selectionChanged on candidate tap.
        view.unmarkText()
        coordinator.textViewDidChangeSelection(view)
        XCTAssertEqual(latest, "前かな", "committed IME text must flush on selection change")
    }

    @MainActor func testRemoveAttachmentCoalescesAdjacentRunsAndSupportsUndoRedo() throws {
        var saved = ""
        let source = "前\n![[photo.jpg]]\n後"
        let session = LAAMarkdownEditingSession()
        let undo = session.undoManager
        undo.groupsByEvent = false
        let model = LAAMarkdownDocumentModel(text: source) { saved = $0 }
        XCTAssertEqual(model.segments.count, 3)
        let attachmentID = model.segments[1].id
        undo.beginUndoGrouping()
        let nextID = model.removeAttachment(attachmentID, undoManager: undo)
        undo.endUndoGrouping()
        XCTAssertNotNil(nextID)
        XCTAssertEqual(saved, "前\n後")
        XCTAssertEqual(model.segments.count, 1)
        session.apply(.undo)
        XCTAssertEqual(saved, source)
        XCTAssertEqual(model.segments.count, 3)
        session.apply(.redo)
        XCTAssertEqual(saved, "前\n後")
        XCTAssertEqual(model.segments.count, 1)
    }

    @MainActor func testDeletingTableAfterAttachmentKeepsTrailingEntry() throws {
        let source = "![[pic.jpg]]\n| a | b |\n| --- | --- |\n| 1 | 2 |"
        let model = LAAMarkdownDocumentModel(text: source) { _ in }
        guard let tableID = model.segments.first(where: { if case .table = $0.content { return true }; return false })?.id else {
            return XCTFail("expected a table segment")
        }
        model.removeTable(tableID)
        guard let last = model.segments.last, case .text = last.content else {
            return XCTFail("a trailing text run must remain after deleting a table following an attachment")
        }
        XCTAssertTrue(last.isTrailingEntry)
        XCTAssertEqual(model.sourceText, "![[pic.jpg]]")
    }
}
#endif
