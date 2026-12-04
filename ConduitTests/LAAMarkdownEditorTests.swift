#if LAA_BUILD && DEBUG
import XCTest
@testable import Conduit

/// The note editor must never lose a character it was not asked to change:
/// these tests lock the Markdown round trip, the block toggles, tables,
/// unsupported syntax and the IME gate.
final class LAAMarkdownEditorTests: XCTestCase {
    // MARK: Round trip

    private func assertRoundTrip(_ source: String, file: StaticString = #filePath, line: UInt = #line) {
        let segments = LAAMarkdownParser.segments(in: source)
        XCTAssertEqual(LAAMarkdownParser.text(from: segments), source, "source survives a parse", file: file, line: line)
    }

    func testRoundTripKeepsSourceExactly() {
        assertRoundTrip("")
        assertRoundTrip("\n")
        assertRoundTrip("一行だけ")
        assertRoundTrip("見出し\n\n本文\n- 箇条書き\n")
        assertRoundTrip("---\ntitle: x\ntags: [a]\n---\n# 見出し\n本文\n")
        assertRoundTrip("| a | b |\n| --- | --- |\n| 1 | 2 |\n")
        assertRoundTrip("前\n| a | b |\n| --- | --- |\n| 1 | 2 |\n後\n")
    }

    func testUnsupportedSyntaxSurvives() {
        let source = """
        ---
        title: メモ
        ---
        ::: callout
        %% コメント %%
        <div class="x">html</div>
        [key]: value
        ```swift
        let a = 1
        ```
        [[別のノート|別名]] と ==強調==
        ![[画像.png]]
        """
        assertRoundTrip(source)
        XCTAssertEqual(LAAMarkdownParser.segments(in: source).count, 1)
    }

    // MARK: Tables

    func testUntouchedTableIsWrittenBackByteForByte() {
        let source = "|a|b|\n|:--|--:|\n|1|2|"
        let segments = LAAMarkdownParser.segments(in: source)
        guard case .table(let table) = segments[0] else { return XCTFail("expected a table") }
        XCTAssertEqual(table.alignments, [.left, .right])
        XCTAssertFalse(table.edited)
        XCTAssertEqual(table.markdown, source)
    }

    func testEditingACellRewritesOnlyThatTable() {
        let source = "前\n| a | b |\n| --- | --- |\n| 1 | 2 |\n後"
        let segments = LAAMarkdownParser.segments(in: source)
        guard case .table(var table) = segments[1] else { return XCTFail("expected a table") }
        table.setCell("3", row: 0, column: 1)
        var edited = segments
        edited[1] = .table(table)
        XCTAssertEqual(LAAMarkdownParser.text(from: edited),
                       "前\n| a | b |\n| --- | --- |\n| 1 | 3 |\n後")
    }

    func testCellsKeepPipesAndStayRectangular() {
        var table = LAAMarkdownTable(header: ["a|b"], alignments: [.none], rows: [["r"]], rawLines: nil)
        table.normalise()
        table.addColumn()
        table.addRow()
        XCTAssertEqual(LAAMarkdownTable.cells(in: table.markdownLines[0]), ["a|b", ""])
        XCTAssertEqual(table.rows.count, 2)
        table.removeColumn(1)
        table.removeRow(0)
        XCTAssertEqual(table.markdown, "| a\\|b |\n| --- |\n|  |")
    }

    func testInsertTableIsARealTable() {
        let edit = LAAMarkdownFormat.insertTable(text: "前の行", selection: NSRange(location: 0, length: 0))
        XCTAssertTrue(edit.text.hasPrefix("前の行\n| 見出し1 | 見出し2 |\n| --- | --- |"))
        let segments = LAAMarkdownParser.segments(in: edit.text)
        XCTAssertTrue(segments.contains { if case .table = $0 { return true } else { return false } })
    }

    // MARK: Blocks

    func testBlockTogglesApplyAndRemove() {
        let body = "一文目\n二文目\n"
        let bullet = LAAMarkdownFormat.setBlock(.bullet, text: body, selection: NSRange(location: 0, length: 0))
        XCTAssertEqual(bullet.text, "- 一文目\n二文目\n")
        XCTAssertEqual(bullet.selection, NSRange(location: 2, length: 0))
        XCTAssertEqual(LAAMarkdownFormat.setBlock(.bullet, text: bullet.text, selection: bullet.selection).text, body)
        XCTAssertEqual(LAAMarkdownFormat.setBlock(.ordered, text: body, selection: NSRange(location: 0, length: 10)).text,
                       "1. 一文目\n1. 二文目\n")
        XCTAssertEqual(LAAMarkdownFormat.setBlock(.heading1, text: "見出し", selection: NSRange(location: 0, length: 0)).text,
                       "# 見出し")
    }

    func testCheckboxToggles() {
        let added = LAAMarkdownFormat.toggleCheckbox(text: "買う", selection: NSRange(location: 0, length: 0))
        XCTAssertEqual(added.text, "- [ ] 買う")
        let checked = LAAMarkdownFormat.toggleCheckbox(text: added.text, selection: NSRange(location: 0, length: 0))
        XCTAssertEqual(checked.text, "- [x] 買う")
        let cleared = LAAMarkdownFormat.toggleCheckbox(text: checked.text, selection: NSRange(location: 0, length: 0))
        XCTAssertEqual(cleared.text, "- [ ] 買う")
    }

    func testReturnContinuesListsAndEndsOnAnEmptyItem() {
        XCTAssertEqual(LAAMarkdownFormat.returnInsertion(text: "- あ", caret: 3)?.text, "- あ\n- ")
        XCTAssertEqual(LAAMarkdownFormat.returnInsertion(text: "2. あ", caret: 4)?.text, "2. あ\n3. ")
        XCTAssertEqual(LAAMarkdownFormat.returnInsertion(text: "- [x] あ", caret: 7)?.text, "- [x] あ\n- [ ] ")
        XCTAssertEqual(LAAMarkdownFormat.returnInsertion(text: "> あ", caret: 3)?.text, "> あ\n> ")
        XCTAssertEqual(LAAMarkdownFormat.returnInsertion(text: "- ", caret: 2)?.text, "")
        XCTAssertNil(LAAMarkdownFormat.returnInsertion(text: "本文", caret: 1))
    }

    func testInlineWrapKeepsTheSourceMarkers() {
        let bold = LAAMarkdownFormat.wrapInline("**", text: "重要な文", selection: NSRange(location: 0, length: 4))
        XCTAssertEqual(bold.text, "**重要な文**")
        XCTAssertEqual(bold.selection, NSRange(location: 2, length: 4))
        XCTAssertEqual(LAAMarkdownFormat.wrapInline("**", text: bold.text, selection: bold.selection).text, "重要な文")
        XCTAssertEqual(LAAMarkdownFormat.wrapInline("**", text: "**重要な文**", selection: NSRange(location: 2, length: 4)).text,
                       "重要な文")
    }

    func testOnlyTheCaretLineChanges() {
        let long = (0..<50).map { "行\($0)" }.joined(separator: "\n") + "\n"
        let edit = LAAMarkdownFormat.setBlock(.bullet, text: long, selection: NSRange(location: 60, length: 0))
        let changed = zip(long.components(separatedBy: "\n"), edit.text.components(separatedBy: "\n")).filter { $0 != $1 }
        XCTAssertEqual(changed.count, 1)
    }

    // MARK: Styling ranges

    func testLinesExposeMarkersToHide() {
        let lines = LAAMarkdownParser.lines(in: "# 見出し\n- [x] 済み\n3. 番号\n> 引用\n```swift\nlet a = 1\n```")
        XCTAssertEqual(lines[0].kind, .heading(level: 1))
        XCTAssertEqual(lines[0].marker, "# ")
        XCTAssertEqual(lines[0].content, "見出し")
        XCTAssertEqual(lines[1].kind, .checkbox(checked: true))
        XCTAssertEqual(lines[1].marker, "- [x] ")
        XCTAssertEqual(lines[2].marker, "3. ")
        XCTAssertEqual(lines[3].marker, "> ")
        XCTAssertEqual(lines[4].kind, .fence(language: "swift"))
        XCTAssertEqual(lines[5].kind, .code)
    }

    func testInlineSpansFindTheirTextAndMarkers() {
        let line = "- **太字** と本文"
        let content = NSRange(location: 2, length: (line as NSString).length - 2)
        let spans = LAAMarkdownInline.spans(in: line, contentRange: content)
        XCTAssertEqual(spans.count, 1)
        XCTAssertEqual(spans.first?.style, .bold)
        XCTAssertEqual(spans.first?.range, NSRange(location: 4, length: 2))
        XCTAssertEqual(spans.first?.markers.count, 2)
        XCTAssertEqual(LAAMarkdownInline.spans(in: "- 200 * 3", contentRange: NSRange(location: 2, length: 5)).count, 0)
    }

// MARK: Data loss (review 2026-11-06)

    /// Edits one cell, saves (the joined source) and reads it back, the way
    /// the editor's 保存 then reopening the note does.
    private func editAndReload(_ source: String, row: Int, column: Int, value: String,
                               file: StaticString = #filePath, line: UInt = #line) -> LAAMarkdownTable? {
        var segments = LAAMarkdownParser.segments(in: source)
        guard let index = segments.firstIndex(where: { if case .table = $0 { return true } else { return false } }),
              case .table(var table) = segments[index] else {
            XCTFail("expected a table", file: file, line: line)
            return nil
        }
        table.setCell(value, row: row, column: column)
        segments[index] = .table(table)
        let saved = LAAMarkdownParser.text(from: segments)
        guard case .table(let reloaded) = LAAMarkdownParser.segments(in: saved)[index] else {
            XCTFail("the edited table must parse again", file: file, line: line)
            return nil
        }
        return reloaded
    }

    func testOneCellEditKeepsWiderRowsEmptyRowsEmojiAndEscapes() {
        let wide = "| a | b |\n| --- | --- |\n| 1 | 2 | 3 |"
        let wideReloaded = editAndReload(wide, row: 0, column: 0, value: "9")
        XCTAssertEqual(wideReloaded?.header, ["a", "b"], "a wider row must not grow the header")
        XCTAssertEqual(wideReloaded?.rows[0], ["9", "2", "3"], "extra cells survive the edit")

        let emptyRow = "| a | b |\n| --- | --- |\n|  |  |\n| c | d |"
        let emptyReloaded = editAndReload(emptyRow, row: -1, column: 0, value: "見出し")
        XCTAssertEqual(emptyReloaded?.rows.count, 2, "an empty row is still a row")
        XCTAssertEqual(emptyReloaded?.rows[0], ["", ""])
        XCTAssertEqual(emptyReloaded?.rows[1], ["c", "d"])

        let emoji = "| 😀 | 家族👨‍👩‍👧 |\n| --- | --- |\n| 🎉 | b |"
        let emojiReloaded = editAndReload(emoji, row: 0, column: 1, value: "x")
        XCTAssertEqual(emojiReloaded?.header, ["😀", "家族👨‍👩‍👧"], "non-BMP characters survive")
        XCTAssertEqual(emojiReloaded?.rows[0], ["🎉", "x"])

        let escaped = "| a\\|b | c |\n| --- | --- |\n| 1 | 2 |"
        let escapedReloaded = editAndReload(escaped, row: 0, column: 1, value: "3")
        XCTAssertEqual(escapedReloaded?.header, ["a|b", "c"], "an escaped pipe stays in its cell")
        XCTAssertEqual(escapedReloaded?.rows[0], ["1", "3"])
    }

    func testFencedPipesAreCodeNotATable() {
        let source = "```\n| a | b |\n| --- | --- |\n```\n| x | y |\n| --- | --- |\n| 1 | 2 |"
        assertRoundTrip(source)
        let segments = LAAMarkdownParser.segments(in: source)
        XCTAssertEqual(segments.count, 2)
        guard case .text(let code) = segments[0] else { return XCTFail("the fence must stay text") }
        XCTAssertTrue(code.contains("| a | b |"))
        guard case .table(let table) = segments[1] else { return XCTFail("the table after the fence") }
        XCTAssertEqual(table.header, ["x", "y"])
        assertRoundTrip("~~~\n| a | b |\n| --- | --- |\n~~~\n本文")
    }

    func testMixedDocumentOnlyChangesTheEditedTable() {
        let mixed = """
        # 見出し

        ```
        | コード | 表 |
        | --- | --- |
        ```

        | 項目 | 値 |
        | --- | --- |
        | あ | 1 |
        | い | 2 |

        末尾の段落
        """
        var segments = LAAMarkdownParser.segments(in: mixed)
        guard let index = segments.firstIndex(where: { if case .table = $0 { return true } else { return false } }),
              case .table(var table) = segments[index] else { return XCTFail("expected a table") }
        table.setCell("変更", row: 0, column: 0)
        segments[index] = .table(table)
        let saved = LAAMarkdownParser.text(from: segments)
        XCTAssertTrue(saved.contains("```\n| コード | 表 |\n| --- | --- |\n```"))
        XCTAssertTrue(saved.contains("# 見出し"))
        XCTAssertTrue(saved.contains("末尾の段落"))
        guard case .table(let reloaded) = LAAMarkdownParser.segments(in: saved)[index] else {
            return XCTFail("the saved table must parse again")
        }
        XCTAssertEqual(reloaded.header, ["項目", "値"])
        XCTAssertEqual(reloaded.rows, [["変更", "1"], ["い", "2"]])
    }

func testHeaderEditPastTheHeaderWidthGrowsItSafely() {
        let ragged = "| a | b |\n| --- | --- |\n| 1 | 2 | 3 |"
        let reloaded = editAndReload(ragged, row: -1, column: 2, value: "x")
        XCTAssertEqual(reloaded?.header, ["a", "b", "x"])
        XCTAssertEqual(reloaded?.rows[0], ["1", "2", "3"])
    }

    func testBackslashesAndPastedNewlinesStayInTheirCell() {
        let slashes = "| a\\\\b | c\\|d |\n| --- | --- |\n| 1 | 2 |"
        let reloaded = editAndReload(slashes, row: 0, column: 0, value: "z")
        XCTAssertEqual(reloaded?.header[0], "a\\b", "a doubled backslash reads as one backslash")
        XCTAssertEqual(reloaded?.header[1], "c|d", "an escaped pipe survives")
        XCTAssertEqual(reloaded?.rows[0], ["z", "2"])

        var table = LAAMarkdownTable.from(["| a | b |", "| --- | --- |", "| 1 | 2 |"])!
        table.setCell("line1\nline2", row: 0, column: 0)
        let saved = table.markdown
        XCTAssertFalse(saved.contains("\n\n"), "a pasted newline must not add a row")
        XCTAssertEqual(LAAMarkdownTable.from(LAAMarkdownParser.split(saved))?.rows[0], ["line1<br>line2", "2"],
                       "a pasted newline is written as <br>, the table's own break")
        XCTAssertEqual(LAAMarkdownTable.from(LAAMarkdownParser.split("| a<br>b | c |\n| --- | --- |"))?.header,
                       ["a<br>b", "c"], "a literal <br> stays as written")
    }

    // MARK: Live model (the grid reads this, not a snapshot)

    @MainActor func testConsecutiveCellEditsOnTheLiveModelKeepBoth() {
        let model = LAAMarkdownDocumentModel(text: "| a | b |\n| --- | --- |\n| 1 | 2 |") { _ in }
        guard let id = model.segments.first(where: { if case .table = $0.content { return true } else { return false } })?.id else {
            return XCTFail("expected a table segment")
        }
        var first = model.table(id)!
        first.setCell("A", row: 0, column: 0)
        model.updateTable(id, table: first)
        var second = model.table(id)!
        second.setCell("B", row: 0, column: 1)
        model.updateTable(id, table: second)
        XCTAssertEqual(model.table(id)?.rows[0], ["A", "B"], "the second edit keeps the first")
        XCTAssertEqual(model.sourceText, "| a | b |\n| --- | --- |\n| A | B |")
    }

    @MainActor func testCellTypingDoesNotRepublishTheDocument() {
        let model = LAAMarkdownDocumentModel(text: "| a | b |\n| --- | --- |\n| 1 | 2 |") { _ in }
        guard let id = model.segments.first(where: { if case .table = $0.content { return true } else { return false } })?.id else {
            return XCTFail("expected a table segment")
        }
        let revision = model.revision
        var table = model.table(id)!
        table.setCell("A", row: 0, column: 0)
        model.updateTable(id, table: table)
        XCTAssertEqual(model.revision, revision, "a cell edit must not redraw the grid under an IME composition")
        var grown = model.table(id)!
        grown.addRow()
        model.updateTableStructure(id, table: grown)
        XCTAssertGreaterThan(model.revision, revision, "adding a row changes the grid's shape and republishes")
    }

@MainActor func testRestoredVersionReplacesTheDraftAndTypingKeepsIt() {
        let model = LAAMarkdownDocumentModel(text: "古い内容") { _ in }
        model.reload("履歴から復元した内容")
        XCTAssertEqual(model.sourceText, "履歴から復元した内容", "the restored version is what the editor holds")
        guard let id = model.segments.first?.id else { return XCTFail("expected a text segment") }
        model.updateText(id, text: "履歴から復元した内容に追記")
        XCTAssertEqual(model.sourceText, "履歴から復元した内容に追記", "typing after a restore edits the restored text")
        let revision = model.revision
        model.reload("履歴から復元した内容に追記")
        XCTAssertEqual(model.revision, revision, "the editor's own edit must not reinitialise the model")
    }

    func testEscapedTrailingPipeSurvivesAnEditElsewhere() {
        let source = "| a | b\\|\n| --- | --- |\n| 1 | 2 |"
        let reloaded = editAndReload(source, row: -1, column: 0, value: "x")
        XCTAssertEqual(reloaded?.header, ["x", "b|"], "the escaped trailing pipe stays in its cell")
        XCTAssertEqual(reloaded?.rows[0], ["1", "2"])

        // An even number of backslashes leaves a real delimiter; an odd number
        // escapes the pipe into the cell. Either way another cell's edit must
        // not change it.
        for line in ["| a | b\\|", "| a | b\\\\|", "| a | b\\\\\\|", "| a | b"] {
            let text = line + "\n| --- | --- |\n| 1 | 2 |"
            guard let table = LAAMarkdownTable.from(LAAMarkdownParser.split(text)) else {
                return XCTFail("expected a table for \(line)")
            }
            var edited = table
            edited.setCell("z", row: -1, column: 0)
            let reparsed = LAAMarkdownTable.from(LAAMarkdownParser.split(edited.markdown))
            XCTAssertEqual(reparsed?.header.count, table.header.count, "cell count stays stable for \(line)")
            XCTAssertEqual(reparsed?.header.last, table.header.last, "the last cell keeps its text for \(line)")
        }
    }

    func testCRLFTableStaysEditableAndKeepsItsLineEndings() {
        let source = "前置き\r\n| 項目 | 値 |\r\n| --- | --- |\r\n| あ | 1 |\r\n後置き\r\n"
        assertRoundTrip(source)
        let segments = LAAMarkdownParser.segments(in: source)
        XCTAssertEqual(segments.count, 3, "a CRLF table is a table, not text")
        guard case .table(let table) = segments[1] else { return XCTFail("expected a table") }
        XCTAssertEqual(table.header, ["項目", "値"])
        XCTAssertEqual(table.rows, [["あ", "1"]])
        XCTAssertTrue(table.trailingReturn, "the table knows it ended with CRLF")
        var edited = table
        edited.setCell("3", row: 0, column: 1)
        XCTAssertEqual(edited.markdown, "| 項目 | 値 |\r\n| --- | --- |\r\n| あ | 3 |\r",
                       "an edited CRLF table stays CRLF")
        XCTAssertEqual(LAAMarkdownTable.from(LAAMarkdownParser.split(edited.markdown))?.rows, [["あ", "3"]])
    }

    @MainActor func testInsertingATableGoesIntoTheFocusedRun() {
        let text = "# 見出し\n\n| a | b |\n| --- | --- |\n| 1 | 2 |\n\n末尾の段落\n"
        let model = LAAMarkdownDocumentModel(text: text) { _ in }
        XCTAssertEqual(model.segments.count, 3, "text, table, text")
        guard let trailing = model.segments.last, case .text(let trailingText) = trailing.content else {
            return XCTFail("expected a trailing text run")
        }
        XCTAssertEqual(trailingText, "\n末尾の段落\n", "the run after the table starts with the blank line")
        // The caret at the end of the paragraph puts the table after it.
        model.insertTable(selection: NSRange(location: 6, length: 0), into: trailing.id)
        XCTAssertEqual(model.segments.count, 5, "the table split the focused run")
        guard case .text(let untouched) = model.segments[0].content else { return XCTFail("first run stays text") }
        XCTAssertEqual(untouched, "# 見出し\n", "the run before the table is untouched")
        guard case .table(let original) = model.segments[1].content else { return XCTFail("the original table stays") }
        XCTAssertEqual(original.header, ["a", "b"])
        guard case .text(let paragraph) = model.segments[2].content else { return XCTFail("the paragraph stays text") }
        XCTAssertEqual(paragraph, "\n末尾の段落", "the paragraph is not rewritten")
        guard case .table(let inserted) = model.segments[3].content else { return XCTFail("the new table follows it") }
        XCTAssertEqual(inserted.header, ["見出し1", "見出し2"])
        XCTAssertEqual(model.sourceText,
                       "# 見出し\n\n| a | b |\n| --- | --- |\n| 1 | 2 |\n\n末尾の段落\n| 見出し1 | 見出し2 |\n| --- | --- |\n|  |  |\n",
                       "the table lands after the trailing paragraph, not at the old run")
        XCTAssertEqual(LAAMarkdownParser.segments(in: model.sourceText).count, 5,
                       "the saved note reads back with both tables")
    }

    @MainActor func testInsertingOnTheBlankLineKeepsABlankLineBeforeTheTable() {
        let text = "# 見出し\n\n| a | b |\n| --- | --- |\n| 1 | 2 |\n\n末尾の段落\n"
        let model = LAAMarkdownDocumentModel(text: text) { _ in }
        guard let trailing = model.segments.last, case .text(let trailingText) = trailing.content else {
            return XCTFail("expected a trailing text run")
        }
        // A caret on the blank line right after the table: the new table must
        // not touch the existing one, or the two would read back as one.
        model.insertTable(selection: NSRange(location: 0, length: 0), into: trailing.id)
        XCTAssertEqual(trailingText, "\n末尾の段落\n")
        let reparsed = LAAMarkdownParser.segments(in: model.sourceText)
        XCTAssertEqual(reparsed.count, 5, "blank line, table, blank line, table, text")
        let tables = reparsed.compactMap { segment -> LAAMarkdownTable? in
            if case .table(let table) = segment { return table }
            return nil
        }
        XCTAssertEqual(tables.count, 2, "the two tables stay separate")
        XCTAssertEqual(tables.first?.header, ["a", "b"], "the existing table is unchanged")
        XCTAssertEqual(tables.last?.header, ["見出し1", "見出し2"])
        XCTAssertTrue(model.sourceText.contains("| 1 | 2 |\n\n| 見出し1"),
                      "a blank line separates the tables")
        XCTAssertTrue(model.sourceText.hasSuffix("末尾の段落\n"), "the paragraph stays after the tables")
    }

    func testToolbarAddsAMarkerToAnEmptyLine() {
        XCTAssertEqual(LAAMarkdownFormat.setBlock(.bullet, text: "", selection: NSRange(location: 0, length: 0)).text,
                       "- ")
        XCTAssertEqual(LAAMarkdownFormat.setBlock(.ordered, text: "", selection: NSRange(location: 0, length: 0)).text,
                       "1. ")
        XCTAssertEqual(LAAMarkdownFormat.toggleCheckbox(text: "", selection: NSRange(location: 0, length: 0)).text,
                       "- [ ] ")
        XCTAssertEqual(LAAMarkdownFormat.setBlock(.heading2, text: "\n", selection: NSRange(location: 0, length: 0)).text,
                       "## \n")

        // An empty line inside a note takes a marker; its neighbours do not.
        XCTAssertEqual(LAAMarkdownFormat.setBlock(.bullet, text: "a\n\nb", selection: NSRange(location: 2, length: 0)).text,
                       "a\n- \nb")
        // A blank line inside a longer selection is paragraph spacing: it is
        // left as it is.
        XCTAssertEqual(LAAMarkdownFormat.setBlock(.bullet, text: "a\n\nb", selection: NSRange(location: 0, length: 4)).text,
                       "- a\n\n- b")
        // Choosing the same block again clears the marker, including on a line
        // that was empty before.
        let bullet = LAAMarkdownFormat.setBlock(.bullet, text: "", selection: NSRange(location: 0, length: 0))
        XCTAssertEqual(LAAMarkdownFormat.setBlock(.bullet, text: bullet.text, selection: bullet.selection).text, "")
    }

    func testCRLFLineKindsIgnoreTheCarriageReturn() {
        let lines = LAAMarkdownParser.lines(in: "---\r\ntitle: x\r\n---\r\n# 見出し\r\n- 箇条書き\r\n---\r\n")
        XCTAssertEqual(lines[0].kind, .frontmatter)
        XCTAssertEqual(lines[2].kind, .frontmatter)
        XCTAssertEqual(lines[3].kind, .heading(level: 1))
        XCTAssertEqual(lines[3].content, "見出し", "no carriage return in the content")
        XCTAssertEqual(lines[4].kind, .bullet)
        XCTAssertEqual(lines[5].kind, .rule)
        XCTAssertEqual(lines[5].range.location, 35, "offsets still count the carriage returns")
    }

    func testEveryBackslashCountBeforeAPipeRoundTrips() {
        // Typed values: 0–5 backslashes before a pipe.
        for count in 0...5 {
            let value = "a" + String(repeating: "\\", count: count) + "|b"
            var table = LAAMarkdownTable(header: ["h", "keep"], alignments: [.none, .none],
                                         rows: [[value, "x"]], rawLines: nil)
            table.setCell("y", row: 0, column: 1)
            let reloaded = LAAMarkdownTable.from(LAAMarkdownParser.split(table.markdown))
            XCTAssertEqual(reloaded?.rows.count, 1, "row count stays 1 for \(count) backslashes")
            XCTAssertEqual(reloaded?.rows[0].count, 2, "cell count stays 2 for \(count) backslashes")
            XCTAssertEqual(reloaded?.rows[0][0], value, "\(count) backslashes and a pipe round trip")
            XCTAssertEqual(reloaded?.rows[0][1], "y", "the edited neighbour is kept for \(count)")
        }

        // The same value read from an existing note: escaping writes 2n+1
        // backslashes, so another cell's edit must not re-split the row.
        for count in 0...5 {
            let encoded = "a" + String(repeating: "\\", count: 2 * count + 1) + "|b"
            let source = "| h | keep |\n| --- | --- |\n| \(encoded) | x |"
            guard let table = LAAMarkdownTable.from(LAAMarkdownParser.split(source)) else {
                return XCTFail("existing table parses for \(count)")
            }
            XCTAssertEqual(table.rows[0].count, 2, "existing row keeps 2 cells for \(count)")
            var edited = table
            edited.setCell("y", row: 0, column: 1)
            let reparsed = LAAMarkdownTable.from(LAAMarkdownParser.split(edited.markdown))
            XCTAssertEqual(reparsed?.rows[0].count, 2, "existing cell count stable for \(count)")
            XCTAssertEqual(reparsed?.rows[0][0], table.rows[0][0], "existing cell value stable for \(count)")
        }
    }

    func testEditingOneCellKeepsAnotherCellsMarkdownEscapes() {
        let source = "| \\*literal\\* | other |\n| --- | --- |\n| 1 | 2 |"
        guard let table = LAAMarkdownTable.from(LAAMarkdownParser.split(source)) else {
            return XCTFail("the table parses")
        }
        XCTAssertEqual(table.header[0], "\\*literal\\*", "the escaped star reads as written")
        var edited = table
        edited.setCell("changed", row: 0, column: 1)
        XCTAssertTrue(edited.markdown.contains("\\*literal\\*"),
                      "the untouched cell keeps its single backslashes")
        XCTAssertFalse(edited.markdown.contains("\\\\*literal"),
                       "the untouched cell is not re-escaped")
        XCTAssertEqual(LAAMarkdownTable.from(LAAMarkdownParser.split(edited.markdown))?.header[0],
                       "\\*literal\\*", "the escape survives a save and reload")

        // An edited cell keeps its own escape too: only what the row needs is
        // added.
        var typed = LAAMarkdownTable(header: ["h"], alignments: [.none], rows: [["a"]], rawLines: nil)
        typed.setCell("\\*literal\\*", row: 0, column: 0)
        XCTAssertTrue(typed.markdown.contains("\\*literal\\*"), "an edited cell keeps its escape")
        XCTAssertFalse(typed.markdown.contains("\\\\*literal"), "an edited cell is not over-escaped")

        // Adding and removing rows or columns carries the raw text with the
        // cells that remain.
        var shifted = table
        shifted.addColumn()
        XCTAssertEqual(shifted.markdownCell(row: -1, column: 0), "\\*literal\\*", "an added column keeps the header raw")
        shifted.setCell("x", row: 0, column: 1)
        shifted.addRow()
        XCTAssertTrue(shifted.markdown.contains("\\*literal\\*"), "adding rows keeps the escaped header")
        var removed = table
        removed.addColumn()
        removed.removeColumn(1)
        XCTAssertEqual(removed.markdownCell(row: -1, column: 0), "\\*literal\\*", "removing a column keeps the raw")
        removed.removeRow(0)
        XCTAssertEqual(removed.markdownCell(row: -1, column: 0), "\\*literal\\*", "removing a row keeps the header raw")
    }

    // MARK: A note that ends on a table

    @MainActor func testTableOnlyNoteKeepsItsBytesAndTakesTextAfterIt() {
        let text = "| a | b |\n| --- | --- |\n| 1 | 2 |"
        let model = LAAMarkdownDocumentModel(text: text) { _ in }
        XCTAssertEqual(model.segments.count, 2, "the table and an entry after it")
        guard let entry = model.segments.last, entry.isTrailingEntry else {
            return XCTFail("expected an empty entry after the table")
        }
        XCTAssertEqual(model.sourceText, text, "an empty entry adds no bytes")
        model.updateText(entry.id, text: "")
        XCTAssertEqual(model.sourceText, text, "leaving it empty keeps the note unchanged")
        model.updateText(entry.id, text: "続き")
        XCTAssertEqual(model.sourceText, text + "\n続き", "text after the table is separated by one newline")
        let reloaded = LAAMarkdownDocumentModel(text: model.sourceText) { _ in }
        XCTAssertEqual(reloaded.sourceText, model.sourceText)
        XCTAssertEqual(reloaded.segments.count, 2, "the saved note reads back as a table and text")
    }

    @MainActor func testNoteEndingOnATableOffersAnEntryAndTheToolbarUsesIt() {
        let text = "# 見出し\n\n| a | b |\n| --- | --- |"
        let model = LAAMarkdownDocumentModel(text: text) { _ in }
        XCTAssertEqual(model.sourceText, text, "opening it changes nothing")
        guard let entry = model.segments.last, entry.isTrailingEntry else {
            return XCTFail("expected an empty entry after the last table")
        }
        model.insertTable(selection: NSRange(location: 0, length: 0), into: entry.id)
        XCTAssertTrue(model.sourceText.hasPrefix(text + "\n\n| 見出し1 | 見出し2 |"),
                      "the toolbar's table lands after the existing table")
        let tables = LAAMarkdownParser.segments(in: model.sourceText).filter {
            if case .table = $0 { return true } else { return false }
        }
        XCTAssertEqual(tables.count, 2, "both tables survive a reload")
    }

    @MainActor func testNoteEndingOnATableWithANewlineAppendsAfterIt() {
        let text = "| a | b |\n| --- | --- |\n| 1 | 2 |\n"
        let model = LAAMarkdownDocumentModel(text: text) { _ in }
        XCTAssertEqual(model.sourceText, text)
        guard let run = model.segments.last else { return XCTFail("expected a run") }
        XCTAssertFalse(run.isTrailingEntry, "the newline already gives the caret a place")
        model.updateText(run.id, text: "続き")
        XCTAssertEqual(model.sourceText, text + "続き")
    }

    @MainActor func testInsertingATableFromTheEntryKeepsARunForWhatFollows() {
        let text = "| a | b |\n| --- | --- |\n| 1 | 2 |"
        let model = LAAMarkdownDocumentModel(text: text) { _ in }
        guard let entry = model.segments.last, entry.isTrailingEntry else {
            return XCTFail("expected an empty entry after the table")
        }
        model.insertTable(selection: NSRange(location: 0, length: 0), into: entry.id)
        XCTAssertEqual(model.sourceText,
                       text + "\n\n| 見出し1 | 見出し2 |\n| --- | --- |\n|  |  |",
                       "the new table follows the existing one, separated by a blank line")
        // The note now ends on the new table: a run must exist to keep writing
        // without saving and reopening.
        guard let follow = model.segments.last, case .text(let empty) = follow.content else {
            return XCTFail("no run after the new table")
        }
        XCTAssertTrue(empty.isEmpty)
        XCTAssertTrue(follow.isTrailingEntry)
        XCTAssertEqual(model.sourceText,
                       text + "\n\n| 見出し1 | 見出し2 |\n| --- | --- |\n|  |  |",
                       "the empty run still costs no bytes")
        model.updateText(follow.id, text: "続き")
        XCTAssertEqual(model.sourceText,
                       text + "\n\n| 見出し1 | 見出し2 |\n| --- | --- |\n|  |  |\n続き")
        let reloaded = LAAMarkdownParser.segments(in: model.sourceText)
        XCTAssertEqual(reloaded.count, 4, "table, blank line, table, text — after a reload")
    }

    @MainActor func testRemovingTheLastTableLeavesAnEntryAndNoStrayBytes() {
        let text = "| a | b |\n| --- | --- |\n| 1 | 2 |"
        let model = LAAMarkdownDocumentModel(text: text) { _ in }
        guard let tableID = model.segments.first(where: { if case .table = $0.content { return true } else { return false } })?.id else {
            return XCTFail("expected a table")
        }
        model.removeTable(tableID)
        XCTAssertEqual(model.sourceText, "", "nothing is left to write")
        guard let run = model.segments.last, case .text = run.content else {
            return XCTFail("the empty document keeps a run")
        }
        XCTAssertTrue(run.isTrailingEntry)
        model.updateText(run.id, text: "本文")
        XCTAssertEqual(model.sourceText, "本文")
    }

    @MainActor func testTwoCellEditsAndAnAddedRowKeepTheRestOnReload() {
        let source = "| 項目 | 値 |\n| --- | --- |\n| あ | 1 |\n"
        let model = LAAMarkdownDocumentModel(text: source) { _ in }
        guard let id = model.segments.first(where: { if case .table = $0.content { return true } else { return false } })?.id,
              var table = model.table(id) else { return XCTFail("expected a table") }
        table.setCell("あAAA", row: 0, column: 0)
        model.updateTable(id, table: table)
        table.addRow()
        model.updateTableStructure(id, table: table)
        table.setCell("BBB", row: 1, column: 0)
        model.updateTable(id, table: table)

        guard let saved = LAAMarkdownTable.from(LAAMarkdownParser.split(model.sourceText)) else {
            return XCTFail("the saved table parses")
        }
        XCTAssertEqual(saved.header, ["項目", "値"], "the header is untouched")
        XCTAssertEqual(saved.rows[0], ["あAAA", "1"], "the first cell keeps its edit, its neighbour is unchanged")
        XCTAssertEqual(saved.rows[1], ["BBB", ""], "the added row keeps its own edit")
        XCTAssertEqual(saved.rows.count, 2, "a trailing newline is not a row")
        // The cells nobody edited keep the exact Markdown they were read with.
        XCTAssertEqual(saved.markdownCell(row: -1, column: 0), "項目")
        XCTAssertEqual(saved.markdownCell(row: 0, column: 1), "1")
    }

    // MARK: A table beside a CRLF line or a code fence

    @MainActor func testTableAtTheEndOfACRLFRunStaysATable() {
        let source = "a\r\n| 項目 | 値 |\r\n| --- | --- |\r\n| 1 | 2 |\r\n"
        let model = LAAMarkdownDocumentModel(text: source) { _ in }
        guard let run = model.segments.first, case .text(let text) = run.content else {
            return XCTFail("expected the run before the table")
        }
        XCTAssertEqual(text, "a\r", "the run ends with the line's carriage return")
        XCTAssertTrue(model.insertTable(selection: NSRange(location: 2, length: 0), into: run.id))
        XCTAssertEqual(model.sourceText,
                       "a\r\n| 見出し1 | 見出し2 |\n| --- | --- |\n|  |  |\n\n| 項目 | 値 |\r\n| --- | --- |\r\n| 1 | 2 |\r\n",
                       "the table gets the line feed the CRLF run does not carry, and the note keeps its bytes")
        let tables = LAAMarkdownParser.segments(in: model.sourceText).filter {
            if case .table = $0 { return true } else { return false }
        }
        XCTAssertEqual(tables.count, 2, "the inserted table reads back as a table")
    }

    @MainActor func testTableInsideAClosedFenceGoesAfterTheBlock() {
        let source = "```swift\nlet x = 1\n```\n\n本文\n"
        let expected = "```swift\nlet x = 1\n```\n| 見出し1 | 見出し2 |\n| --- | --- |\n|  |  |\n\n本文\n"
        // The code line, then the closing fence itself: both are inside the
        // block, and code is never an insertion point.
        for caret in [12, 21] {
            let model = LAAMarkdownDocumentModel(text: source) { _ in }
            guard let run = model.segments.first else { return XCTFail("expected a run") }
            XCTAssertTrue(model.insertTable(selection: NSRange(location: caret, length: 0), into: run.id))
            XCTAssertEqual(model.sourceText, expected, "the block is unchanged and the table follows it (caret \(caret))")
        }
    }

    @MainActor func testTableAfterAClosedFenceAtTheEndKeepsTheNotesEnd() {
        let source = "```\na\n```\n"
        let model = LAAMarkdownDocumentModel(text: source) { _ in }
        guard let run = model.segments.first else { return XCTFail("expected a run") }
        XCTAssertTrue(model.insertTable(selection: NSRange(location: 5, length: 0), into: run.id))
        XCTAssertEqual(model.sourceText,
                       "```\na\n```\n| 見出し1 | 見出し2 |\n| --- | --- |\n|  |  |\n",
                       "the table follows the fence and the note's final newline is kept")
    }

    @MainActor func testTableInsideAnUnclosedFenceChangesNothing() {
        let source = "```\n| a | b |\n| --- | --- |\n"
        let model = LAAMarkdownDocumentModel(text: source) { _ in }
        guard let run = model.segments.first else { return XCTFail("expected a run") }
        XCTAssertFalse(model.insertTable(selection: NSRange(location: 8, length: 0), into: run.id),
                       "there is no place after an unclosed fence that is not still code")
        XCTAssertEqual(model.sourceText, source, "the note is byte for byte what it was")
        XCTAssertEqual(model.revision, 0, "nothing is republished")
        XCTAssertEqual(model.segments.count, 1)
    }

    // MARK: Deferred reports cannot roll a newer draft back

    @MainActor func testAdoptionReadsTheLiveTextAndSkipsComposition() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        let view = LAAMarkdownUITextView()
        window.addSubview(view)
        XCTAssertNotNil(view.window, "the view is in the hierarchy")
        view.text = "新しい入力"
        view.selectedRange = NSRange(location: (view.text as NSString).length, length: 0)
        XCTAssertEqual(view.settledTextForAdoption(), "新しい入力",
                       "the report reads the text when it lands, not when it was queued")
        // A composition is in progress: nothing may be published yet.
        view.setMarkedText("かな", selectedRange: NSRange(location: 2, length: 0))
        XCTAssertNil(view.settledTextForAdoption(), "a composition in progress is never published")
        // Committing it keeps the characters that were being converted.
        view.unmarkText()
        let committed = view.settledTextForAdoption() ?? ""
        XCTAssertEqual(committed, "新しい入力かな",
                       "the committed text has no lost, duplicated or reordered characters")
        XCTAssertTrue(committed.contains("かな"), "the committed characters are published")
        XCTAssertTrue(committed.contains("新しい入力"), "the text before the composition is kept")
        XCTAssertNotEqual(committed, "新しい入力", "the composition was committed, not dropped")
        view.removeFromSuperview()
        XCTAssertNil(view.settledTextForAdoption(), "a view that left the hierarchy publishes nothing")
    }

    @MainActor func testAReportFromASegmentThatNoLongerExistsIsDropped() {
        let model = LAAMarkdownDocumentModel(text: "古い内容") { _ in }
        let staleID = model.segments[0].id
        // A restored version rebuilds the runs; the old view can still send a
        // report for the segment it was created for.
        model.reload("履歴から復元した内容")
        model.updateText(staleID, text: "古い内容に追記")
        XCTAssertEqual(model.sourceText, "履歴から復元した内容",
                       "a report from the old run cannot overwrite the restored note")
        model.updateText(model.segments[0].id, text: "履歴から復元した内容に追記")
        XCTAssertEqual(model.sourceText, "履歴から復元した内容に追記")
    }

    @MainActor func testANewerReportIsNotReplacedByAnOlderOne() {
        // The document model only ever stores what it is told; the guard that
        // keeps an older draft from landing lives with the view (it reads the
        // live text). What the model owes is that the newest text wins.
        let model = LAAMarkdownDocumentModel(text: "最初") { _ in }
        let id = model.segments[0].id
        model.updateText(id, text: "最初と追記")
        model.updateText(id, text: "最初と追記と続き")
        XCTAssertEqual(model.sourceText, "最初と追記と続き")
        XCTAssertEqual(model.segments.count, 1)
    }

    // MARK: IME

    @MainActor func testStylingWaitsForTheIMECompositionToEnd() {
        let view = LAAMarkdownUITextView()
        view.text = "本文"
        XCTAssertTrue(view.acceptsLiveStyling)
        view.setMarkedText("かな", selectedRange: NSRange(location: 2, length: 0))
        XCTAssertFalse(view.acceptsLiveStyling, "composition must not be restyled or replaced")
        view.unmarkText()
        XCTAssertTrue(view.acceptsLiveStyling)
    }

    // MARK: Regression fixes (2026-12-04 audit)

    func testBlockStyleRecognisesCaretAtLineEndAndEmptyMarkers() {
        XCTAssertEqual(LAAMarkdownFormat.blockStyle(at: 2, in: "- "), .bullet)
        XCTAssertEqual(LAAMarkdownFormat.blockStyle(at: 6, in: "- [ ] "), .checkbox)
        XCTAssertEqual(LAAMarkdownFormat.blockStyle(at: 10, in: "## Heading"), .heading2)
        XCTAssertEqual(LAAMarkdownFormat.blockStyle(at: 9, in: "# Heading"), .heading1)
        XCTAssertEqual(LAAMarkdownFormat.blockStyle(at: 11, in: "### Heading"), .heading3)
        XCTAssertEqual(LAAMarkdownFormat.blockStyle(at: 7, in: "> Quote"), .quote)
        XCTAssertEqual(LAAMarkdownFormat.blockStyle(at: 7, in: "1. Item"), .ordered)
    }

    func testBackspaceAtMarkerBoundaryRemovesMarkerOrOutdentsCleanly() throws {
        let heading = "## 見出し" as NSString
        let removedHeading = try XCTUnwrap(LAAMarkdownFormat.backspaceMarkerRemoval(in: heading, range: NSRange(location: 2, length: 1)))
        XCTAssertEqual(heading.replacingCharacters(in: removedHeading.range, with: removedHeading.replacement), "見出し")
        XCTAssertEqual(removedHeading.caret, 0)

        let checkbox = "- [ ] タスク" as NSString
        let removedCheckbox = try XCTUnwrap(LAAMarkdownFormat.backspaceMarkerRemoval(in: checkbox, range: NSRange(location: 5, length: 1)))
        XCTAssertEqual(checkbox.replacingCharacters(in: removedCheckbox.range, with: removedCheckbox.replacement), "タスク")
        XCTAssertEqual(removedCheckbox.caret, 0)

        let nested = "  - [ ] ネスト" as NSString
        let outdented = try XCTUnwrap(LAAMarkdownFormat.backspaceMarkerRemoval(in: nested, range: NSRange(location: 7, length: 1)))
        XCTAssertEqual(nested.replacingCharacters(in: outdented.range, with: outdented.replacement), "- [ ] ネスト")
        XCTAssertEqual(outdented.caret, 6)

        let tabNested = "\t- タブ" as NSString
        let tabOutdented = try XCTUnwrap(LAAMarkdownFormat.backspaceMarkerRemoval(in: tabNested, range: NSRange(location: 2, length: 1)))
        XCTAssertEqual(tabNested.replacingCharacters(in: tabOutdented.range, with: tabOutdented.replacement), "- タブ")
        XCTAssertEqual(tabOutdented.caret, 2)
    }

    func testReturnBeforeListMarkerDoesNotDuplicateMarker() {
        XCTAssertNil(LAAMarkdownFormat.returnInsertion(text: "- [ ] item", caret: 0))
        XCTAssertNil(LAAMarkdownFormat.returnInsertion(text: "- [ ] item", caret: 3))
        XCTAssertEqual(LAAMarkdownFormat.returnInsertion(text: "- [ ] item", caret: 6)?.text, "- [ ] \n- [ ] item")
    }

    func testMultilineSelectionAndTabOutdentPreserveRanges() throws {
        let multi = "一文目\n二文目\n"
        let bulleted = LAAMarkdownFormat.setBlock(.bullet, text: multi, selection: NSRange(location: 0, length: 7))
        XCTAssertEqual(bulleted.text, "- 一文目\n- 二文目\n")
        XCTAssertEqual(bulleted.selection.location, 2)
        XCTAssertEqual(bulleted.selection.length, 9)
        let toggledBack = LAAMarkdownFormat.setBlock(.bullet, text: bulleted.text, selection: bulleted.selection)
        XCTAssertEqual(toggledBack.text, multi)

        let tabbed = "\t- item"
        let outdented = try XCTUnwrap(LAAMarkdownFormat.indentChange(text: tabbed, selection: NSRange(location: 3, length: 0), outdent: true))
        XCTAssertEqual(outdented.text, "- item")
        XCTAssertEqual(outdented.selection, NSRange(location: 2, length: 0))
    }

    func testStandardMarkdownLinksAreStyledWithoutAffectingImageEmbeds() {
        let line = "See [Guide](https://example.com) and ![alt](pic.png)"
        let spans = LAAMarkdownInline.spans(in: line, contentRange: NSRange(location: 0, length: (line as NSString).length))
        XCTAssertEqual(spans.count, 1)
        XCTAssertEqual(spans.first?.style, .link)
        XCTAssertEqual((line as NSString).substring(with: spans[0].range), "Guide")
    }

    // MARK: Doc table layout, wrapping, inline display, IME protection & fidelity (2026-12-04)

    func testDocTable390ptThreeOrFewerColumnsFitWithoutHorizontalScroll() {
        for viewport in [CGFloat(390), CGFloat(342)] {
            // 1 long column wraps inside viewport without horizontal scroll.
            let one = LAAMarkdownTableLayout.resolveColumnWidths(ideals: [800], availableWidth: viewport)
            XCTAssertFalse(one.scrollsHorizontally, "1 column must fit \(viewport)pt without h-scroll")
            XCTAssertLessThanOrEqual(one.totalWidth, viewport)
            XCTAssertEqual(one.columnWidths, [viewport])

            // 2 columns: narrow column keeps natural width, wide column takes remaining space.
            let two = LAAMarkdownTableLayout.resolveColumnWidths(ideals: [60, 720], availableWidth: viewport)
            XCTAssertFalse(two.scrollsHorizontally, "2 columns must fit \(viewport)pt without h-scroll")
            XCTAssertLessThanOrEqual(two.totalWidth, viewport)
            XCTAssertEqual(two.columnWidths[0], 60)
            XCTAssertGreaterThan(two.columnWidths[1], 240)

            // 3 long columns share space proportionally and fit without horizontal scroll.
            let threeAllLong = LAAMarkdownTableLayout.resolveColumnWidths(ideals: [500, 500, 500], availableWidth: viewport)
            XCTAssertFalse(threeAllLong.scrollsHorizontally, "3 columns must fit \(viewport)pt without h-scroll")
            XCTAssertLessThanOrEqual(threeAllLong.totalWidth, viewport)
            XCTAssertTrue(threeAllLong.columnWidths.allSatisfy { $0 >= LAAMarkdownTableLayout.minimumTapTarget })

            // 3 mixed columns: narrow column stays narrow, wide column gets proportionally more room.
            let threeMixed = LAAMarkdownTableLayout.resolveColumnWidths(ideals: [56, 150, 620], availableWidth: viewport)
            XCTAssertFalse(threeMixed.scrollsHorizontally, "3 mixed columns must fit \(viewport)pt without h-scroll")
            XCTAssertLessThanOrEqual(threeMixed.totalWidth, viewport)
            XCTAssertEqual(threeMixed.columnWidths[0], 56)
            XCTAssertGreaterThan(threeMixed.columnWidths[2], threeMixed.columnWidths[1])
            XCTAssertGreaterThan(threeMixed.columnWidths[1], threeMixed.columnWidths[0])
        }
    }

    func testDocTable390ptFourOrMoreSubstantiveColumnsScrollHorizontally() {
        let fourCols = LAAMarkdownTableLayout.resolveColumnWidths(
            ideals: [120, 145, 280, 340],
            availableWidth: 390
        )
        XCTAssertTrue(fourCols.scrollsHorizontally, "4 substantive columns at 390pt must scroll horizontally")
        XCTAssertGreaterThan(fourCols.totalWidth, 390)
        XCTAssertEqual(fourCols.columnWidths.count, 4)
        XCTAssertLessThan(fourCols.columnWidths[0], fourCols.columnWidths[2], "Column widths stay variable based on content")
        XCTAssertTrue(fourCols.columnWidths.allSatisfy { $0 >= LAAMarkdownTableLayout.minimumTapTarget })

        let fiveCols = LAAMarkdownTableLayout.resolveColumnWidths(
            ideals: [80, 110, 190, 260, 400],
            availableWidth: 390
        )
        XCTAssertTrue(fiveCols.scrollsHorizontally, "5 columns at 390pt must scroll horizontally")
        XCTAssertGreaterThan(fiveCols.totalWidth, 390)
        XCTAssertEqual(fiveCols.columnWidths[0], 80, "Narrow column stays compact even in scroll mode")
        XCTAssertGreaterThan(fiveCols.columnWidths[4], 200, "Wide scrolling column stays readable instead of crushed")
    }

    func testDocTableEnforcesMinimum44ptTapTargetWidthAndHeight() {
        XCTAssertGreaterThanOrEqual(LAAMarkdownTableLayout.minimumTapTarget, 44)
        XCTAssertGreaterThanOrEqual(LAAMarkdownTableLayout.minimumColumnWidth, 44)

        let emptyLayout = LAAMarkdownTableLayout.resolveColumnWidths(ideals: [0, 8, 20], availableWidth: 390)
        XCTAssertFalse(emptyLayout.scrollsHorizontally)
        XCTAssertEqual(emptyLayout.columnWidths.count, 3)
        for width in emptyLayout.columnWidths {
            XCTAssertGreaterThanOrEqual(width, 44, "Every table cell must meet the 44pt minimum tap width")
        }

        // Even under extreme compression (10 columns at 390pt), no column drops below 44pt.
        let dense = LAAMarkdownTableLayout.resolveColumnWidths(
            ideals: Array(repeating: 10, count: 10),
            availableWidth: 390
        )
        XCTAssertTrue(dense.scrollsHorizontally)
        XCTAssertTrue(dense.columnWidths.allSatisfy { $0 >= 44 })
    }

    @MainActor func testDocTableInlineMarkdownDisplayRendersCleanlyAndMeasuresResolvedLabel() throws {
        let formatted = "**条件（異論2点）**と`laa_app_gate`と[運用ガイド](https://example.com/very/long/path/guide)と[[Brain/Note|参照ノート]]"
        XCTAssertEqual(
            LAAMarkdownTableInlineRenderer.plainDisplayText(for: formatted),
            "条件（異論2点）とlaa_app_gateと運用ガイドと参照ノート",
            "Inline Markdown delimiters and link URLs are hidden in display mode"
        )
        let runs = LAAMarkdownTableInlineRenderer.runs(for: formatted)
        XCTAssertTrue(runs.contains { $0.text == "条件（異論2点）" && $0.isBold }, "CJK bold spans must render bold")
        XCTAssertTrue(runs.contains { $0.text == "laa_app_gate" && $0.isCode }, "Inline code renders in code style")
        XCTAssertTrue(runs.contains { $0.text == "運用ガイド" && $0.isLink }, "Markdown link renders resolved label")
        XCTAssertTrue(runs.contains { $0.text == "参照ノート" && $0.isLink }, "Wiki link renders alias")

        // Intraword underscores, escaped punctuation, balanced-paren URLs, and explicit <br>.
        XCTAssertEqual(LAAMarkdownTableInlineRenderer.plainDisplayText(for: "laa_macbook_build"), "laa_macbook_build")
        XCTAssertTrue(LAAMarkdownTableInlineRenderer.runs(for: "laa_macbook_build").allSatisfy { !$0.isItalic })
        XCTAssertEqual(LAAMarkdownTableInlineRenderer.plainDisplayText(for: "\\*literal\\*"), "*literal*")
        XCTAssertTrue(LAAMarkdownTableInlineRenderer.runs(for: "\\*literal\\*").allSatisfy { !$0.isItalic })
        XCTAssertEqual(
            LAAMarkdownTableInlineRenderer.plainDisplayText(for: "[Swift](https://en.wikipedia.org/wiki/Swift_(programming_language))"),
            "Swift"
        )
        XCTAssertEqual(LAAMarkdownTableInlineRenderer.plainDisplayText(for: "1行目<br>2行目<br />3行目"), "1行目\n2行目\n3行目")
        XCTAssertEqual(LAAMarkdownTableInlineRenderer.plainDisplayText(for: "`<br>`"), "<br>")

        // Column measurement uses the resolved link label, not the long URL.
        let linkTable = try XCTUnwrap(LAAMarkdownTable.from([
            "| 項目 | 資料 |",
            "| --- | --- |",
            "| A | [手引き](https://example.com/extremely/long/url/that/must/not/inflate/table/column/width) |"
        ]))
        let plainTable = try XCTUnwrap(LAAMarkdownTable.from([
            "| 項目 | 資料 |",
            "| --- | --- |",
            "| A | 手引き |"
        ]))
        let linkLayout = LAAMarkdownTableLayout.resolve(table: linkTable, availableWidth: 390)
        let plainLayout = LAAMarkdownTableLayout.resolve(table: plainTable, availableWidth: 390)
        XCTAssertFalse(linkLayout.scrollsHorizontally)
        XCTAssertEqual(linkLayout.columnWidths[1], plainLayout.columnWidths[1], accuracy: 2,
                       "Link column width must track the visible label, not the raw Markdown URL")
    }

    @MainActor func testDocTableLiveModelResolvesThreeColFitAndFourColScrollAt390pt() throws {
        let threeCol = try XCTUnwrap(LAAMarkdownTable.from([
            "| 項目 | 現状 | 改善案 |",
            "| --- | --- | --- |",
            "| テーブル表示 | 96pt固定幅の1行入力欄で末尾が省略される | 内容に応じた可変幅と複数行折り返しで全文を表示する |"
        ]))
        let threeResolved = LAAMarkdownTableLayout.resolve(table: threeCol, availableWidth: 390)
        XCTAssertFalse(threeResolved.scrollsHorizontally, "3-column Doc table must fit 390pt without h-scroll")
        XCTAssertLessThanOrEqual(threeResolved.totalWidth, 390)
        XCTAssertGreaterThan(threeResolved.columnWidths[2], threeResolved.columnWidths[0])

        let fourCol = try XCTUnwrap(LAAMarkdownTable.from([
            "| ハーネス | 実行基盤 | 強みと特徴 | 運用上の注意点 |",
            "| --- | --- | --- | --- |",
            "| Claude Code | ローカル端末と専用ツール群 | 長時間タスクの計画と検証が安定している | 作業ツリー分離と容量監視を徹底する必要がある |"
        ]))
        let fourResolved = LAAMarkdownTableLayout.resolve(table: fourCol, availableWidth: 390)
        XCTAssertTrue(fourResolved.scrollsHorizontally, "4-column Doc table with descriptions must scroll horizontally at 390pt")
        XCTAssertGreaterThan(fourResolved.totalWidth, 390)
        XCTAssertTrue(fourResolved.columnWidths.allSatisfy { $0 >= 44 })
    }

    @MainActor func testDocTableEditingExpandsVerticallyWithoutWideningColumnOrTruncating() {
        let lockedContentWidth: CGFloat = 120
        let shortText = "短いセル"
        let longText = "このセルは長い日本語とEnglishテキストを含んでおり、列幅を広げずに縦方向へ自然に折り返して全文を表示できる必要があります。"

        let shortHeight = LAAMarkdownTableLayout.measuredEditingHeight(
            for: shortText,
            contentWidth: lockedContentWidth,
            isHeader: false
        )
        let longHeight = LAAMarkdownTableLayout.measuredEditingHeight(
            for: longText,
            contentWidth: lockedContentWidth,
            isHeader: false
        )
        XCTAssertGreaterThan(longHeight, shortHeight * 2.5,
                             "Long cell text must expand vertically inside the locked column width")

        let textView = LAAMarkdownTableCellUITextView()
        textView.font = LAAMarkdownTableInlineRenderer.uiFont(isHeader: false, isBold: false, isItalic: false)
        XCTAssertFalse(textView.isScrollEnabled, "Cell editor must auto-expand vertically rather than clipping/scrolling internally")
        XCTAssertEqual(textView.textContainer.maximumNumberOfLines, 0, "Cell editor must never truncate lines")
        XCTAssertEqual(textView.textContainer.lineBreakMode, .byWordWrapping)

        textView.text = shortText
        let shortSize = textView.sizeThatFits(CGSize(width: lockedContentWidth, height: .greatestFiniteMagnitude))
        textView.text = longText
        let longSize = textView.sizeThatFits(CGSize(width: lockedContentWidth, height: .greatestFiniteMagnitude))
        XCTAssertLessThanOrEqual(longSize.width, lockedContentWidth + 1, "Cell editor must not widen past locked column width")
        XCTAssertGreaterThan(longSize.height, shortSize.height * 2.5, "Cell editor height must grow vertically for wrapped text")
    }

    @MainActor func testDocTableLayoutSessionFreezesColumnsDuringEditAndProtectsJapaneseIME() {
        var session = LAAMarkdownTableLayoutSession()
        let initialLayout = LAAMarkdownTableLayoutResult(columnWidths: [72, 148, 170], scrollsHorizontally: false)
        var liveCalls = 0

        let before = session.activeLayout(expectedColumnCount: 3) {
            liveCalls += 1
            return initialLayout
        }
        XCTAssertEqual(before, initialLayout)
        XCTAssertEqual(liveCalls, 1)

        // Entering edit mode locks column widths and suppresses live recalculation.
        let cellA = LAAMarkdownTableCellCoord(row: 0, column: 1)
        let cellB = LAAMarkdownTableCellCoord(row: 0, column: 2)
        session.beginEditing(cellA, currentLayout: initialLayout)
        XCTAssertTrue(session.isEditing)

        let duringEdit = session.activeLayout(expectedColumnCount: 3) {
            liveCalls += 1
            return LAAMarkdownTableLayoutResult(columnWidths: [72, 240, 240], scrollsHorizontally: true)
        }
        XCTAssertEqual(duringEdit, initialLayout, "Column widths and scroll mode must stay frozen while editing")
        XCTAssertEqual(liveCalls, 1, "Live column recalculation must be suppressed during active cell editing")

        // Jumping directly to another cell keeps the frozen layout and ignores stale endEditing for cellA.
        session.beginEditing(cellB, currentLayout: LAAMarkdownTableLayoutResult(columnWidths: [100, 100, 100], scrollsHorizontally: false))
        session.endEditing(ifMatching: cellA)
        XCTAssertEqual(session.editingCell, cellB, "Stale endEditing from previous cell must not drop focus on the new cell")
        XCTAssertEqual(session.frozenLayout, initialLayout)

        // Ending edit on the active cell unfreezes so layout re-resolves cleanly.
        session.endEditing(ifMatching: cellB)
        XCTAssertFalse(session.isEditing)
        let after = session.activeLayout(expectedColumnCount: 3) {
            liveCalls += 1
            return LAAMarkdownTableLayoutResult(columnWidths: [72, 200, 118], scrollsHorizontally: false)
        }
        XCTAssertEqual(liveCalls, 2)
        XCTAssertEqual(after.columnWidths, [72, 200, 118])

        // UIKit IME composition guard on the cell editor view.
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let cellView = LAAMarkdownTableCellUITextView()
        window.addSubview(cellView)
        cellView.text = "確定"
        cellView.selectedRange = NSRange(location: (cellView.text as NSString).length, length: 0)
        XCTAssertTrue(cellView.acceptsLiveCommit)
        XCTAssertEqual(cellView.committableText, "確定")
        XCTAssertTrue(cellView.shouldFinishEditingOnInput("\n"), "Plain Return outside IME finishes editing without adding newlines")
        XCTAssertFalse(cellView.shouldFinishEditingOnInput("a\nb"), "Multi-character paste is not hijacked as Return")

        cellView.setMarkedText("かんじ", selectedRange: NSRange(location: 3, length: 0))
        XCTAssertFalse(cellView.acceptsLiveCommit, "Marked IME composition must never trigger live model commit")
        XCTAssertNil(cellView.committableText)
        XCTAssertFalse(cellView.shouldFinishEditingOnInput("\n"), "Return during IME composition must confirm candidates, not end editing")

        cellView.unmarkText()
        XCTAssertTrue(cellView.acceptsLiveCommit)
        XCTAssertEqual(cellView.committableText, "確定かんじ", "Committed IME text must land intact with zero character loss")
        cellView.removeFromSuperview()
    }

    @MainActor func testDocTableCommitPreservesUnmodifiedCellsAndAvoidsExtraNewlines() throws {
        // 1. Opening and closing a cell without changing text must keep raw table lines byte-for-byte.
        let compactSource = "|**見出し**|\\*固定\\*|[文書](https://example.com)|\n|:--|:--:|--:|\n|あ|1行目<br>2行目|値|"
        var changeCallbacks = 0
        let untouchedModel = LAAMarkdownDocumentModel(text: compactSource) { _ in changeCallbacks += 1 }
        let untouchedID = try XCTUnwrap(untouchedModel.segments.first(where: {
            if case .table = $0.content { return true }
            return false
        })?.id)

        let didMutate = LAAMarkdownTableLayout.commitCellEdit(
            "\\*固定\\*",
            row: -1,
            column: 1,
            in: untouchedModel,
            segmentID: untouchedID
        )
        XCTAssertFalse(didMutate, "Unmodified cell must be a strict no-op")
        XCTAssertEqual(changeCallbacks, 0, "Unmodified cell must not trigger autosave/onChange")
        XCTAssertEqual(untouchedModel.table(untouchedID)?.edited, false)
        XCTAssertEqual(untouchedModel.sourceText, compactSource, "Untouched table must serialize byte-for-byte identically")

        // 2. Editing one cell with a long wrapped sentence adds zero extra newlines or <br> tags,
        //    leaves model.revision unchanged (no grid rebuild), and preserves unmodified sibling cells verbatim.
        let baseRevision = untouchedModel.revision
        let longWrappedEdit = "長い文章を編集しても自動折り返しは表示上だけで行われ、Markdown原文には余分な改行が一切入らないことを確認するテスト文字列"
        let didEdit = LAAMarkdownTableLayout.commitCellEdit(
            longWrappedEdit,
            row: 0,
            column: 0,
            in: untouchedModel,
            segmentID: untouchedID
        )
        XCTAssertTrue(didEdit)
        XCTAssertEqual(untouchedModel.revision, baseRevision, "Cell edit must not republish revision under IME")
        let saved = untouchedModel.sourceText
        XCTAssertEqual(saved.components(separatedBy: "\n").count, 3, "Saving wrapped cell text must not add extra Markdown lines")
        XCTAssertTrue(saved.contains("| \(longWrappedEdit) |"), "Long wrapped cell stays on one Markdown line without extra <br>")
        XCTAssertTrue(saved.contains("\\*固定\\*"), "Unmodified escaped header cell serializes verbatim")
        XCTAssertTrue(saved.contains("[文書](https://example.com)"), "Unmodified link cell serializes verbatim")
        XCTAssertTrue(saved.contains("1行目<br>2行目"), "Unmodified explicit <br> cell serializes verbatim")
    }
}
#endif
