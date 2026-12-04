#if LAA_BUILD
import XCTest

final class LAABrainUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    private func launch(_ mode: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-laa-tab", "brain", "-LAA_UI_TEST_ISOLATED_BRIDGE"]
        if let mode { app.launchArguments += ["-laa-brain-fixture", mode] }
        app.launchInLab()
        return app
    }

    private func dismissKeyboard(_ app: XCUIApplication) {
        let keyboard = app.keyboards.firstMatch
        guard keyboard.exists else { return }
        let dismiss = app.buttons["laa.brain.fixture.dismissKeyboard"]
        XCTAssertTrue(dismiss.waitForExistence(timeout: 10))
        dismiss.tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 10))
    }

    private func openLocalCompany(_ app: XCUIApplication) {
        let root = app.buttons["laa.brain.folder.Brain"]
        if root.exists || root.waitForExistence(timeout: 5) { root.tap() }
        let company = app.buttons["laa.brain.folder.Company"]
        XCTAssertTrue(company.waitForExistence(timeout: 30))
        if !company.isHittable { app.swipeUp() }
        company.tap()
    }

    private func openNoteMenu(_ app: XCUIApplication) {
        if app.buttons["laa.brain.rawToggle"].isHittable { return }
        let menu = app.buttons["laa.brain.menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 15)); menu.tap()
    }

    private func waitForAutosave(_ app: XCUIApplication) {
        let settled = NSPredicate { _, _ in
            app.buttons["laa.brain.conflict.useDraft"].exists ||
            app.buttons["laa.brain.recovery.preserve"].exists ||
            app.buttons["laa.brain.edit.exportDraft"].exists ||
            (app.staticTexts["laa.brain.edit.status"].exists && app.staticTexts["laa.brain.edit.status"].label == "保存済み")
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: settled, object: app)], timeout: 20), .completed)
    }

    private func focusLocalEditor(_ editor: XCUIElement) {
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: editor)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 10), .completed)
        // The editor fills the sheet. Tap the text near its top, rather than
        // the blank center of its scrolling viewport.
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.70, dy: 0.10)).tap()
    }

    private func openLocalRecovery(_ app: XCUIApplication) {
        let options = app.buttons["laa.brain.localOptions"]
        XCTAssertTrue(options.waitForExistence(timeout: 30))
        options.tap()
        let recovery = app.buttons["laa.brain.recovery.open"]
        XCTAssertTrue(recovery.waitForExistence(timeout: 10))
        recovery.tap()
    }

    func testChecklistOnlyLight() { checklistOnly(style: "Light") }
    func testChecklistOnlyDark() { checklistOnly(style: "Dark") }
    private func checklistOnly(style: String) {
        let app = XCUIApplication()
        app.launchArguments += ["-LAA_UI_TEST_ISOLATED_BRIDGE", "-laa-brain-local-fixture", "-laa-brain-daily-fixture", "-AppleInterfaceStyle", style, "-conduit.themePreference", style.lowercased()]
        app.launchInLab()
        let editor = app.textViews["laa.brain.edit.text"].firstMatch
        focusLocalEditor(editor)
        app.buttons["laa.markdown.format.checkbox"].tap()
        editor.typeText("first\nsecond\nthird")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["laa.markdown.format.checkbox"].isHittable)
        // XCTest can report an accessory as hittable before the keyboard finishes sliding in.
        RunLoop.current.run(until: Date().addingTimeInterval(0.7))
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "doc-checklist-" + style.lowercased(); shot.lifetime = .keepAlways; add(shot)
        XCTAssertEqual(editor.value as? String, "- [ ] first\n- [ ] second\n- [ ] third")
    }

    func testAutosaveKeepsEditingAndReloadsTheSavedText() {
        let app = XCUIApplication()
        app.launchArguments += ["-LAA_UI_TEST_ISOLATED_BRIDGE", "-laa-brain-local-fixture", "-laa-brain-daily-fixture"]
        app.launchInLab()
        let editor = app.textViews["laa.brain.edit.text"].firstMatch
        focusLocalEditor(editor)
        editor.typeText("AUTOSAVED")
        let status = app.staticTexts["laa.brain.edit.status"]
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        let saved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "保存済み"), object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 15), .completed)
        XCTAssertTrue(editor.exists, "automatic saving keeps the editor open")
        editor.typeText("-SECOND")
        app.buttons["laa.markdown.format.dismiss"].tap()
        waitForAutosave(app)
        openNoteMenu(app)
        let raw = app.buttons["laa.brain.rawToggle"]
        XCTAssertTrue(raw.waitForExistence(timeout: 15)); raw.tap()
        XCTAssertEqual(app.staticTexts["laa.brain.raw"].label, "AUTOSAVED-SECOND")
        app.buttons["laa.brain.raw.close"].tap()
        app.buttons["laa.brain.back"].tap()
        let daily = app.buttons["laa.brain.daily"]
        XCTAssertTrue(daily.waitForExistence(timeout: 15)); daily.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 15))
        XCTAssertEqual(editor.value as? String, "AUTOSAVED-SECOND", "reopening reads the saved file")
    }

    func testEditingStressLight() { editingStress(style: "Light") }
    func testEditingStressDark() { editingStress(style: "Dark") }

    private func editingStress(style: String) {
        let app = XCUIApplication()
        app.launchArguments += ["-LAA_UI_TEST_ISOLATED_BRIDGE", "-laa-brain-local-fixture",
                                "-laa-brain-daily-fixture", "-AppleInterfaceStyle", style, "-conduit.themePreference", style.lowercased()]
        app.launchInLab()
        let editor = app.textViews["laa.brain.edit.text"].firstMatch
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 20), "an empty note is ready to type immediately")
        focusLocalEditor(editor)
        let longLine = "https://example.com/" + String(repeating: "abcdefgh0123456789", count: 12)
        editor.typeText("LEFT " + longLine + " RIGHT\n")
        let longShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        longShot.name = "doc-wrap-" + style.lowercased(); longShot.lifetime = .keepAlways; add(longShot)
        XCTAssertLessThanOrEqual(editor.frame.width, app.frame.width, "body must fit the viewport")
        app.buttons["laa.markdown.format.checkbox"].tap()
        editor.typeText("first\nsecond\nthird")
        let checkShot = XCTAttachment(screenshot: app.screenshot())
        checkShot.name = "doc-checklist-" + style.lowercased(); checkShot.lifetime = .keepAlways; add(checkShot)
        XCTAssertTrue((editor.value as? String ?? "").contains("- [ ] first\n- [ ] second\n- [ ] third"))
        editor.typeText("\n\nplain")
        XCTAssertTrue((editor.value as? String ?? "").hasSuffix("- [ ] third\nplain"))
    }

    func testManageRenameTrashAndGalleryLight() { manageRenameTrashAndGallery(style: "Light") }
    func testManageRenameTrashAndGalleryDark() { manageRenameTrashAndGallery(style: "Dark") }

    func testOwnerScopeDenialExplainsTheMacGrant() {
        let app = launch("ownerDenied")
        XCTAssertTrue(app.descendants(matching: .any)["laa.brain.ownerPermission"].firstMatch.waitForExistence(timeout: 15))
    }

    private func manageRenameTrashAndGallery(style: String) {
        let app = XCUIApplication()
        app.launchArguments += ["-laa-tab", "brain", "-LAA_UI_TEST_ISOLATED_BRIDGE", "-laa-brain-local-fixture", "-AppleInterfaceStyle", style, "-conduit.themePreference", style.lowercased()]
        app.launchInLab()
        let filters = app.buttons["laa.brain.localOptions"]
        XCTAssertTrue(filters.waitForExistence(timeout: 30))
        filters.tap()
        app.buttons["laa.brain.filter.gallery"].tap()
        let gallery = app.buttons["laa.brain.gallery.note"].firstMatch
        XCTAssertTrue(gallery.waitForExistence(timeout: 15))
        let galleryShot = XCTAttachment(screenshot: app.screenshot())
        galleryShot.name = "brain-gallery-" + style.lowercased(); galleryShot.lifetime = .keepAlways; add(galleryShot)
        gallery.tap()
        openNoteMenu(app)
        let manage = app.buttons["laa.brain.manage"]
        XCTAssertTrue(manage.waitForExistence(timeout: 10)); manage.tap()
        let field = app.textFields["laa.brain.manage.name"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        let manageShot = XCTAttachment(screenshot: app.screenshot())
        manageShot.name = "brain-manage-" + style.lowercased(); manageShot.lifetime = .keepAlways; add(manageShot)
        field.tap(); field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5) + "Renamed")
        app.buttons["laa.brain.manage.move"].tap()
        XCTAssertTrue(app.staticTexts["laa.brain.note.title"].waitForExistence(timeout: 15))
        openNoteMenu(app)
        XCTAssertTrue(manage.waitForExistence(timeout: 10)); manage.tap()
        app.buttons["laa.brain.manage.trash"].tap()
        // The confirmation is one visible action expressed as two nested buttons
        // with the same label and frame, so either one is the same button.
        let confirm = app.buttons["laa.brain.manage.confirmTrash"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "Trash confirmation missing. Tree:\n\(app.debugDescription)"); confirm.tap()
        XCTAssertTrue(app.buttons["laa.brain.gallery.note"].firstMatch.waitForNonExistence(timeout: 15))
        app.buttons["laa.brain.filter.back"].tap()
        XCTAssertTrue(filters.waitForExistence(timeout: 15))
    }

    func testBrowseReadRawAndSearch() {
        let app = launch("normal")
        openLocalCompany(app)
        XCTAssertTrue(app.staticTexts["Start"].waitForExistence(timeout: 30))
        XCTAssertFalse(app.buttons["Tags"].exists)
        app.staticTexts["Start"].tap()
        openNoteMenu(app)
        XCTAssertTrue(app.buttons["laa.brain.rawToggle"].waitForExistence(timeout: 10))
        app.buttons["laa.brain.rawToggle"].tap()
        XCTAssertTrue(app.staticTexts["laa.brain.raw"].waitForExistence(timeout: 5))
        let back = app.buttons["laa.brain.back"]
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        back.tap()
        XCTAssertTrue(app.staticTexts["Other"].waitForExistence(timeout: 5))
        app.staticTexts["Other"].tap()
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        back.tap()
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        back.tap()
        let search = app.textFields["laa.brain.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        search.typeText("sample\n")
        XCTAssertTrue(app.buttons["laa.brain.searchResult"].firstMatch.waitForExistence(timeout: 10))
        app.buttons["laa.brain.searchResult"].firstMatch.tap()
        openNoteMenu(app)
        XCTAssertTrue(app.buttons["laa.brain.rawToggle"].waitForExistence(timeout: 10))
    }

    /// Owner, 2026-12-04: Doc's first page shows Daily Note, Brain, HQ and Inbox,
    /// from the Mac's Bridge listing and from a folder on this device.
    func testInitialViewShowsInboxAndOpensItsNote() {
        let remote = launch("normal")
        assertInitialRowsAndOpenInbox(remote)
        remote.terminate()

        let local = XCUIApplication()
        local.launchArguments += ["-laa-tab", "brain", "-LAA_UI_TEST_ISOLATED_BRIDGE", "-laa-brain-local-fixture"]
        local.launchInLab()
        assertInitialRowsAndOpenInbox(local)
    }

    private func assertInitialRowsAndOpenInbox(_ app: XCUIApplication) {
        let inbox = app.buttons["laa.brain.root.inbox"]
        XCTAssertTrue(inbox.waitForExistence(timeout: 30), "Inbox row missing. Tree:\n\(app.debugDescription)")
        for identifier in ["laa.brain.daily", "laa.brain.folder.Brain", "laa.brain.folder.HQ"] {
            XCTAssertTrue(app.buttons[identifier].exists, identifier)
        }
        if !inbox.isHittable { app.swipeUp() }
        inbox.tap()
        let note = app.staticTexts["Idea"]
        XCTAssertTrue(note.waitForExistence(timeout: 15), "Inbox note missing. Tree:\n\(app.debugDescription)")
        note.tap()
        XCTAssertTrue(app.staticTexts["laa.brain.note.title"].waitForExistence(timeout: 15))
    }

    func testNoteHomeStartsWithFoldersNotRecent() {
        let app = launch("normal")
        XCTAssertTrue(app.staticTexts["Folders"].waitForExistence(timeout: 30))
        XCTAssertFalse(app.staticTexts["最近"].exists)
        XCTAssertFalse(app.staticTexts["Recent"].exists)
        XCTAssertFalse(app.staticTexts["Start"].exists)
        openLocalCompany(app)
        XCTAssertTrue(app.staticTexts["Start"].waitForExistence(timeout: 10))
    }

    func testCreateReportsTheConflictSafePath() {
        let app = launch("normal")
        let create = app.buttons["laa.brain.create"]
        XCTAssertTrue(create.waitForExistence(timeout: 30))
        create.tap()
        let name = app.textFields["laa.brain.newName"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap()
        name.typeText("Test")
        let editor = app.textViews["laa.brain.newContent"]
        editor.tap()
        editor.typeText("Hello")
        dismissKeyboard(app)
        app.swipeUp()
        XCTAssertEqual(editor.value as? String, "Hello")
        let save = app.buttons["laa.brain.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        XCTAssertTrue(save.isEnabled)
        save.tap()
        let createdPath = app.staticTexts["laa.brain.createdPath"]
        XCTAssertTrue(createdPath.waitForExistence(timeout: 10))
        XCTAssertEqual(createdPath.label, "Inbox/Test 2.md")
    }

    func testCreateWhileJapaneseTextIsMarked() {
        let app = launch("marked")
        let create = app.buttons["laa.brain.create"]
        XCTAssertTrue(create.waitForExistence(timeout: 30))
        create.tap()
        let name = app.textFields["laa.brain.newName"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap()
        name.typeText("Marked")
        let editor = app.textViews["laa.brain.newContent"]
        editor.tap()
        editor.typeText("Before ")
        app.buttons["laa.brain.fixture.compose"].tap()
        let didMark = app.staticTexts["laa.brain.fixture.didMark"]
        XCTAssertTrue(didMark.waitForExistence(timeout: 10))
        XCTAssertEqual(didMark.label, "marked")
        let save = app.buttons["laa.brain.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        XCTAssertTrue(save.isEnabled)
        save.tap()
        let markedAtSave = app.staticTexts["laa.brain.fixture.markedAtSave"]
        XCTAssertTrue(markedAtSave.waitForExistence(timeout: 10))
        XCTAssertEqual(markedAtSave.label, "marked")
        XCTAssertEqual(app.staticTexts["laa.brain.fixture.submittedContent"].label, "Before かな")
    }

    func testMarkdownWikiLinkAndFrontmatter() {
        let app = launch("normal")
        openLocalCompany(app)
        XCTAssertTrue(app.staticTexts["Start"].waitForExistence(timeout: 30))
        app.staticTexts["Start"].tap()
        openNoteMenu(app)
        let metadata = app.buttons["Info"]
        XCTAssertTrue(metadata.waitForExistence(timeout: 10))
        metadata.tap()
        XCTAssertTrue(app.staticTexts["---\nstatus: draft\n---"].waitForExistence(timeout: 5))
        app.buttons["laa.brain.note.info.close"].tap()
        // On recent iOS, UITextView exposes this attributed link as a text
        // view with an external-link suffix instead of as a Link element.
        let nativeLink = app.links["次のメモ"]
        let textLink = app.textViews.matching(NSPredicate(format: "label BEGINSWITH %@", "次のメモ")).firstMatch
        let link = nativeLink.exists ? nativeLink : textLink
        XCTAssertTrue(link.waitForExistence(timeout: 10))
        link.tap()
        XCTAssertTrue(app.staticTexts["Other"].waitForExistence(timeout: 10))
    }

    func testMissingCreateScopeIsExplained() {
        let app = launch("denied")
        let create = app.buttons["laa.brain.create"]
        XCTAssertTrue(create.waitForExistence(timeout: 30))
        create.tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "メモを新規作成する権限がありません")).firstMatch.waitForExistence(timeout: 10))
        app.swipeUp()
        let save = app.buttons["laa.brain.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        XCTAssertFalse(save.isEnabled)
    }

    func testUncertainCreateRemainsPendingWhenRetryLosesPermission() {
        let app = launch("uncertain")
        let create = app.buttons["laa.brain.create"]
        XCTAssertTrue(create.waitForExistence(timeout: 30))
        create.tap()
        let name = app.textFields["laa.brain.newName"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap()
        name.typeText("Test")
        let editor = app.textViews["laa.brain.newContent"]
        editor.tap()
        editor.typeText("Hello")
        dismissKeyboard(app)
        app.swipeUp()
        let save = app.buttons["laa.brain.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        XCTAssertTrue(save.isEnabled)
        save.tap()
        let acknowledge = app.buttons["Inboxを確認する"]
        XCTAssertTrue(acknowledge.waitForExistence(timeout: 10))
        app.swipeUp()
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(app.staticTexts["以前の保存結果を確定できません。Inboxを確認してから次の操作を行ってください。"].waitForExistence(timeout: 10))
        XCTAssertTrue(acknowledge.exists)
        acknowledge.tap()
        XCTAssertTrue(name.isEnabled)
    }

    func testEmptyAndOfflineStates() {
        let empty = launch("empty")
        XCTAssertTrue(empty.staticTexts["ノートはありません。"].waitForExistence(timeout: 30))
        empty.terminate()
        let offline = launch("offline")
        XCTAssertTrue(offline.staticTexts["Macに届きません。TailscaleとMacの接続を確認してください。"].waitForExistence(timeout: 30))
        offline.terminate()
        let failed = launch("failed")
        XCTAssertTrue(failed.descendants(matching: .any)["laa.brain.readError"].waitForExistence(timeout: 30))
    }

    func testUnpairedStateOffersPairing() {
        // An unpaired Bridge opens straight on the connection view, which
        // carries the pairing button itself.
        let app = launch()
        XCTAssertTrue(app.buttons["laa.bridge.openPairing"].waitForExistence(timeout: 30))
    }

    func testLocalFixtureCanBeBrowsedWithoutMac() {
        let app = XCUIApplication()
        app.launchArguments += ["-laa-tab", "brain", "-LAA_UI_TEST_ISOLATED_BRIDGE", "-laa-brain-local-fixture"]
        app.launchInLab()
        XCTAssertTrue(app.descendants(matching: .any)["laa.brain.title"].waitForExistence(timeout: 30))
        openLocalCompany(app)
        XCTAssertTrue(app.staticTexts["Start"].waitForExistence(timeout: 30))
        XCTAssertFalse(app.buttons["laa.brain.create"].exists)
        app.staticTexts["Start"].tap()
        openNoteMenu(app)
        XCTAssertTrue(app.buttons["laa.brain.rawToggle"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.textViews["laa.brain.edit.text"].firstMatch.waitForExistence(timeout: 10))
        app.buttons["laa.brain.rawToggle"].tap()
        XCTAssertTrue(app.staticTexts["laa.brain.raw"].label.contains("オフラインの検索本文"))
    }

    func testDailyShortcutCreatesEmptyNoteAndOpensEditor() {
        let app = XCUIApplication()
        app.launchArguments += ["-LAA_UI_TEST_ISOLATED_BRIDGE", "-laa-brain-local-fixture", "-laa-brain-daily-fixture"]
        app.launchInLab()
        let editor = app.textViews["laa.brain.edit.text"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 30))
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: editor)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 15), .completed)
        XCTAssertTrue((editor.value as? String ?? "").isEmpty)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Daily editor"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        focusLocalEditor(editor)
        editor.typeText("DAILY-FIXTURE")
        waitForAutosave(app)
        openNoteMenu(app)
        XCTAssertTrue(app.buttons["laa.brain.rawToggle"].waitForExistence(timeout: 20))
        app.buttons["laa.brain.rawToggle"].tap()
        XCTAssertEqual(app.staticTexts["laa.brain.raw"].label, "DAILY-FIXTURE")
    }

    func testTableCellsKeepTwoEditsThroughSaveAndReload() {
        let app = XCUIApplication()
        app.launchArguments += ["-laa-tab", "brain", "-LAA_UI_TEST_ISOLATED_BRIDGE",
                                "-laa-brain-local-fixture", "-laa-brain-table-fixture"]
        app.launchInLab()
        openLocalCompany(app)
        let note = app.staticTexts["Table"]
        XCTAssertTrue(note.waitForExistence(timeout: 30))
        note.tap()
        let edit = app.textViews["laa.brain.edit.text"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 20))
        edit.tap()
        // The fixture table is a header row and one body row: the cells that
        // exist are -1.* (header) and 0.*. A second row is added, so the test
        // edits two different cells and leaves one cell untouched.
        let first = app.descendants(matching: .any)["laa.markdown.table.cell.0.0"]
        XCTAssertTrue(first.waitForExistence(timeout: 20))
        first.tap()
        first.typeText("AAA")
        let addRow = app.buttons["laa.markdown.table.addRow"]
        XCTAssertTrue(addRow.waitForExistence(timeout: 10))
        addRow.tap()
        let second = app.descendants(matching: .any)["laa.markdown.table.cell.1.0"]
        XCTAssertTrue(second.waitForExistence(timeout: 10))
        if !second.isHittable { app.swipeUp() }
        second.tap()
        second.typeText("BBB")
        XCTAssertTrue((first.value as? String ?? "").contains("AAA"), "the first cell keeps its edit")
        XCTAssertTrue((second.value as? String ?? "").contains("BBB"), "the second cell takes its own edit")
        let untouched = app.descendants(matching: .any)["laa.markdown.table.cell.0.1"]
        XCTAssertEqual(untouched.value as? String, "1", "the cell nobody edited is unchanged")
        waitForAutosave(app)
        openNoteMenu(app)
        XCTAssertTrue(app.buttons["laa.brain.rawToggle"].waitForExistence(timeout: 20))
        app.buttons["laa.brain.rawToggle"].tap()
        let raw = app.staticTexts["laa.brain.raw"]
        XCTAssertTrue(raw.waitForExistence(timeout: 10))
        XCTAssertTrue(raw.label.contains("AAA"), "the saved Markdown keeps the first cell")
        XCTAssertTrue(raw.label.contains("BBB"), "the saved Markdown keeps the second cell")
        XCTAssertTrue(raw.label.contains("項目") && raw.label.contains("値"), "the header survives the save")
        XCTAssertTrue(raw.label.contains("| 1 |"), "the untouched cell survives the save")
    }

    func testFormatBarKeepsTheBlockFormatsReachableWithoutScrolling() {
        let app = XCUIApplication()
        app.launchArguments += ["-laa-tab", "brain", "-LAA_UI_TEST_ISOLATED_BRIDGE",
                                "-laa-brain-local-fixture", "-laa-brain-table-fixture"]
        app.launchInLab()
        openLocalCompany(app)
        let note = app.staticTexts["Table"]
        XCTAssertTrue(note.waitForExistence(timeout: 30))
        note.tap()
        let edit = app.textViews["laa.brain.edit.text"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 20))
        edit.tap()
        focusLocalEditor(app.textViews["laa.brain.edit.text"].firstMatch)
        XCTAssertTrue(app.descendants(matching: .any)["laa.markdown.formatBar"].waitForExistence(timeout: 20),
                      "the bar is its own element")
        // Eight controls fit without scrolling. Extended formats now live
        // in the heading button's context menu instead of crowding this row.
        for identifier in ["laa.markdown.format.heading", "laa.markdown.format.bullet",
                           "laa.markdown.format.image", "laa.markdown.format.checkbox",
                           "laa.markdown.format.indent", "laa.markdown.format.outdent",
                           "laa.markdown.format.undo", "laa.markdown.format.dismiss"] {
            let button = app.buttons[identifier]
            XCTAssertTrue(button.waitForExistence(timeout: 20), "\(identifier) keeps its identifier")
            XCTAssertTrue(button.isHittable, "\(identifier) is reachable without scrolling")
            XCTAssertLessThanOrEqual(button.frame.maxX, app.frame.maxX, "\(identifier) is inside the screen")
            if identifier != "laa.markdown.format.image" {
                XCTAssertEqual(button.label, expectedLabel(identifier), "\(identifier) is the right control")
            } else {
                XCTAssertTrue(["画像を挿入", "Insert Image"].contains(button.label))
            }
        }
        app.buttons["laa.markdown.format.heading"].press(forDuration: 0.8)
        XCTAssertTrue(app.buttons["laa.markdown.format.table"].waitForExistence(timeout: 10))
    }

    private func expectedLabel(_ identifier: String) -> String {
        switch identifier {
        case "laa.markdown.format.heading": return "書式"
        case "laa.markdown.format.bullet": return "箇条書き"
        case "laa.markdown.format.checkbox": return "チェックリスト"
        case "laa.markdown.format.indent": return "インデントを進める"
        case "laa.markdown.format.outdent": return "インデントを戻す"
        case "laa.markdown.format.undo": return "Undo"
        case "laa.markdown.format.dismiss": return "Hide Keyboard"
        default: return ""
        }
    }

    func testDailyShortcutWithoutVaultOffersFolderSelection() {
        let app = XCUIApplication()
        app.launchArguments += ["-LAA_UI_TEST_ISOLATED_BRIDGE", "-laa-brain-no-vault-fixture", "-laa-brain-daily-fixture"]
        app.launchInLab()
        let folder = app.buttons["laa.brain.chooseFolder"]
        XCTAssertTrue(folder.waitForExistence(timeout: 30))
        XCTAssertTrue(folder.isHittable, "a shortcut cannot use the default Mac source to open today's local note")
        XCTAssertFalse(app.textViews["laa.brain.edit.text"].exists)
        app.terminate()
        app.launchArguments = ["-LAA_UI_TEST_ISOLATED_BRIDGE", "-laa-brain-local-fixture"]
        app.launchInLab()
        XCTAssertTrue(app.textViews["laa.brain.edit.text"].waitForExistence(timeout: 30))
    }

    func testDailyShortcutOpensExistingTextWithoutReplacingIt() {
        let app = XCUIApplication()
        app.launchArguments += ["-LAA_UI_TEST_ISOLATED_BRIDGE", "-laa-brain-local-fixture", "-laa-brain-daily-fixture", "-laa-brain-daily-existing-fixture"]
        app.launchInLab()
        let editor = app.textViews["laa.brain.edit.text"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 30))
        let hasExisting = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS 'EXISTING-DAILY-FIXTURE'"), object: editor)
        XCTAssertEqual(XCTWaiter.wait(for: [hasExisting], timeout: 15), .completed)
        XCTAssertTrue(editor.isEnabled)
    }

    func testLocalFixtureSearchTagsAndPin() {
        let app = XCUIApplication()
        app.launchArguments += ["-laa-tab", "brain", "-LAA_UI_TEST_ISOLATED_BRIDGE", "-laa-brain-local-fixture"]
        app.launchInLab()
        let display = app.buttons["laa.brain.localOptions"]
        XCTAssertTrue(display.waitForExistence(timeout: 30))
        display.tap()
        app.buttons["laa.brain.filter.tags"].tap()
        XCTAssertTrue(app.buttons["#garden"].waitForExistence(timeout: 30))
        app.buttons["#garden"].tap()
        XCTAssertTrue(app.staticTexts["Start"].waitForExistence(timeout: 10))
        app.staticTexts["Start"].tap()
        openNoteMenu(app)
        let pin = app.buttons["laa.brain.pin"]
        XCTAssertTrue(pin.waitForExistence(timeout: 10))
        pin.tap()
        openNoteMenu(app)
        XCTAssertEqual(app.buttons["laa.brain.pin"].label, "Unpin")
        app.tap()
        app.buttons["laa.brain.back"].tap()
        app.buttons["laa.brain.filter.back"].tap()
        XCTAssertTrue(app.staticTexts["Pinned"].waitForExistence(timeout: 10))
        let search = app.textFields["laa.brain.search"]
        search.tap()
        search.typeText("fixture-search\n")
        XCTAssertTrue(app.buttons["laa.brain.searchResult"].firstMatch.waitForExistence(timeout: 10))
    }

    func testLocalFixtureEmbedsAndQuickSwitch() {
        let app = XCUIApplication()
        app.launchArguments += ["-laa-tab", "brain", "-LAA_UI_TEST_ISOLATED_BRIDGE", "-laa-brain-local-fixture"]
        app.launchInLab()
        openLocalCompany(app)
        XCTAssertTrue(app.staticTexts["Start"].waitForExistence(timeout: 30))
        app.staticTexts["Start"].tap()
        XCTAssertTrue(app.images["laa.brain.embed.image"].waitForExistence(timeout: 15))
        let editor = app.textViews["laa.brain.edit.text"].firstMatch
        XCTAssertTrue(editor.exists)
        XCTAssertFalse(app.buttons["laa.brain.edit"].exists)
        XCTAssertTrue(app.buttons["laa.brain.menu"].exists)
    }

    func testConflictCopyOffersOriginalWithoutEditingCopy() {
        let app = XCUIApplication()
        app.launchArguments += ["-laa-tab", "brain", "-LAA_UI_TEST_ISOLATED_BRIDGE", "-laa-brain-local-fixture",
                                "-laa-brain-save-fixture", "-laa-brain-conflict-copy-fixture"]
        app.launchInLab()
        openLocalCompany(app)
        let copy = app.staticTexts["Start.sync-conflict-20261101-ABC"]
        XCTAssertTrue(copy.waitForExistence(timeout: 30))
        copy.tap()
        XCTAssertTrue(app.staticTexts["laa.brain.conflictCopy"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.textViews["laa.brain.edit.text"].firstMatch.exists)
        let original = app.buttons["laa.brain.conflictOriginal"]
        XCTAssertTrue(original.waitForExistence(timeout: 10))
        original.tap()
        XCTAssertTrue(app.textViews["laa.brain.edit.text"].firstMatch.waitForExistence(timeout: 10))
    }

    func testUnsafeIgnoreOffersDraftExportWithoutReplacingNote() {
        let app = XCUIApplication()
        app.launchArguments += ["-laa-tab", "brain", "-LAA_UI_TEST_ISOLATED_BRIDGE", "-laa-brain-local-fixture",
                                "-laa-brain-save-fixture", "-laa-brain-unsafe-ignore-fixture", "-laa-brain-force-fallback-fixture"]
        app.launchInLab()
        openLocalCompany(app)
        XCTAssertTrue(app.staticTexts["Start"].waitForExistence(timeout: 30))
        app.staticTexts["Start"].tap()
        XCTAssertTrue(app.textViews["laa.brain.edit.text"].firstMatch.waitForExistence(timeout: 10))
        app.textViews["laa.brain.edit.text"].firstMatch.tap()
        let editor = app.textViews["laa.brain.edit.text"].firstMatch
        focusLocalEditor(editor)
        editor.typeText("\nEXPORT-DRAFT")
        waitForAutosave(app)
        XCTAssertTrue(app.buttons["laa.brain.edit.exportDraft"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'ノートは変更していません'")).firstMatch.exists)
    }

    func testLocalExchangeRetainsAndRestoresInterveningVersion() {
        let app = XCUIApplication()
        app.launchArguments += ["-laa-tab", "brain", "-LAA_UI_TEST_ISOLATED_BRIDGE", "-laa-brain-local-fixture",
                                "-laa-brain-save-fixture", "-laa-brain-save-race-fixture"]
        app.launchInLab()
        openLocalCompany(app)
        XCTAssertTrue(app.staticTexts["Start"].waitForExistence(timeout: 30))
        app.staticTexts["Start"].tap()
        let edit = app.textViews["laa.brain.edit.text"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 10))
        edit.tap()
        let editor = app.textViews["laa.brain.edit.text"].firstMatch
        focusLocalEditor(editor)
        editor.typeText("\nMY-FIXTURE-DRAFT")
        waitForAutosave(app)
        XCTAssertTrue(app.buttons["laa.brain.conflict.useDraft"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["INTERVENING-FIXTURE"].exists)
        openNoteMenu(app)
        app.buttons["laa.brain.history"].tap()
        let displaced = app.buttons["laa.brain.history.version.displaced"].firstMatch
        XCTAssertTrue(displaced.waitForExistence(timeout: 10))
        displaced.tap()
        XCTAssertTrue(app.staticTexts["INTERVENING-FIXTURE"].waitForExistence(timeout: 5))
        app.buttons["laa.brain.history.use"].tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        XCTAssertEqual(editor.value as? String, "INTERVENING-FIXTURE")
        // Typing after the restore must extend the restored version, not the
        // draft the editor was first opened with.
        focusLocalEditor(editor)
        editor.typeText("+AFTER-RESTORE")
        waitForAutosave(app)
        openNoteMenu(app)
        let raw = app.buttons["laa.brain.rawToggle"]
        XCTAssertTrue(raw.waitForExistence(timeout: 15))
        raw.tap()
        let restored = app.staticTexts["laa.brain.raw"].label
        XCTAssertTrue(restored.contains("INTERVENING-FIXTURE"), "the restored version is what got saved")
        XCTAssertTrue(restored.contains("AFTER-RESTORE"), "typing after the restore is kept")
        XCTAssertFalse(restored.contains("MY-FIXTURE-DRAFT"), "the pre-restore draft is gone")
    }

    func testMissingStageRequiresExplicitReview() {
        let app = XCUIApplication()
        app.launchArguments += ["-laa-tab", "brain", "-LAA_UI_TEST_ISOLATED_BRIDGE", "-laa-brain-local-fixture",
                                "-laa-brain-save-fixture", "-laa-brain-save-missing-stage-fixture"]
        app.launchInLab()
        openLocalCompany(app)
        XCTAssertTrue(app.staticTexts["Start"].waitForExistence(timeout: 30))
        app.staticTexts["Start"].tap()
        XCTAssertTrue(app.textViews["laa.brain.edit.text"].firstMatch.waitForExistence(timeout: 10))
        app.textViews["laa.brain.edit.text"].firstMatch.tap()
        let editor = app.textViews["laa.brain.edit.text"].firstMatch
        focusLocalEditor(editor)
        editor.typeText("\nSAVED-DRAFT")
        waitForAutosave(app)
        let preserve = app.buttons["laa.brain.recovery.preserve"]
        XCTAssertTrue(preserve.waitForExistence(timeout: 15))
        preserve.tap()
        XCTAssertTrue(app.staticTexts["laa.brain.recovery.missingStage"].waitForExistence(timeout: 10))
        app.buttons["laa.brain.recovery.viewHistory"].tap()
        let draft = app.buttons["laa.brain.history.version.draft"].firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        draft.tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'SAVED-DRAFT'")).firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["laa.brain.history.use"].isEnabled)
        // The detail title (Draft on this simulator) and native back label
        // come from different localization paths. The bar has only Back here.
        let backToHistory = app.navigationBars.firstMatch.buttons.firstMatch
        XCTAssertTrue(backToHistory.waitForExistence(timeout: 10))
        backToHistory.tap()
        XCTAssertTrue(draft.waitForExistence(timeout: 10), "Back returns to the version list")
        app.buttons["laa.brain.history.close"].tap()
        app.buttons["laa.brain.recovery.clearMissing"].tap()
        app.alerts.firstMatch.buttons["laa.brain.recovery.confirmClearMissing"].firstMatch.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 15))
        openNoteMenu(app)
        app.buttons["laa.brain.history"].tap()
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        draft.tap()
        XCTAssertTrue(app.buttons["laa.brain.history.use"].waitForExistence(timeout: 10))
        app.buttons["laa.brain.history.use"].tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        XCTAssertTrue((editor.value as? String ?? "").contains("SAVED-DRAFT"))
    }

    func testDeletedNoteHistoryPreservesAndRestoresInterruptedVersion() {
        let app = XCUIApplication()
        app.launchArguments += ["-laa-tab", "brain", "-LAA_UI_TEST_ISOLATED_BRIDGE", "-laa-brain-local-fixture",
                                "-laa-brain-save-fixture", "-laa-brain-history-fixture"]
        app.launchInLab()
        openLocalRecovery(app)
        let deleted = app.staticTexts["Company/Deleted.md"]
        XCTAssertTrue(deleted.waitForExistence(timeout: 15))
        deleted.tap()
        let preserve = app.buttons["laa.brain.recovery.preserve"]
        XCTAssertTrue(preserve.waitForExistence(timeout: 10))
        preserve.tap()
        let interrupted = app.buttons["laa.brain.recovery.version.interrupted"].firstMatch
        XCTAssertTrue(interrupted.waitForExistence(timeout: 10))
        interrupted.tap()
        XCTAssertTrue(app.staticTexts["INTERRUPTED-FIXTURE"].waitForExistence(timeout: 10))
        app.buttons["laa.brain.recovery.restore"].tap()
        let result = app.staticTexts["laa.brain.recovery.result"]
        XCTAssertTrue(result.waitForExistence(timeout: 15))
        XCTAssertTrue(result.label.contains("フォルダ直下にコピーを復元しました"))
    }

    func testRenamedNoteHistoryRestoresNonUTF8VersionAsCopy() {
        let app = XCUIApplication()
        app.launchArguments += ["-laa-tab", "brain", "-LAA_UI_TEST_ISOLATED_BRIDGE", "-laa-brain-local-fixture",
                                "-laa-brain-save-fixture", "-laa-brain-history-fixture"]
        app.launchInLab()
        openLocalRecovery(app)
        let renamed = app.staticTexts["Company/Renamed.md"]
        XCTAssertTrue(renamed.waitForExistence(timeout: 15))
        renamed.tap()
        let displaced = app.buttons["laa.brain.recovery.version.displaced"].firstMatch
        XCTAssertTrue(displaced.waitForExistence(timeout: 10))
        displaced.tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'UTF-8'")).firstMatch.waitForExistence(timeout: 10))
        app.buttons["laa.brain.recovery.restore"].tap()
        let result = app.staticTexts["laa.brain.recovery.result"]
        XCTAssertTrue(result.waitForExistence(timeout: 15))
        XCTAssertTrue(result.label.contains("フォルダ直下にコピーを復元しました"))
    }

    func testRecoveryOffersFilesWhenExclusiveRenameIsUnavailable() {
        let app = XCUIApplication()
        app.launchArguments += ["-laa-tab", "brain", "-LAA_UI_TEST_ISOLATED_BRIDGE", "-laa-brain-local-fixture",
                                "-laa-brain-save-fixture", "-laa-brain-history-fixture", "-laa-brain-history-force-export-fixture"]
        app.launchInLab()
        openLocalRecovery(app)
        let renamed = app.staticTexts["Company/Renamed.md"]
        XCTAssertTrue(renamed.waitForExistence(timeout: 15))
        renamed.tap()
        let displaced = app.buttons["laa.brain.recovery.version.displaced"].firstMatch
        XCTAssertTrue(displaced.waitForExistence(timeout: 10))
        displaced.tap()
        let restore = app.buttons["laa.brain.recovery.restore"]
        XCTAssertTrue(restore.waitForExistence(timeout: 10))
        restore.tap()
        let result = app.staticTexts["laa.brain.recovery.result"]
        XCTAssertTrue(result.waitForExistence(timeout: 15))
        XCTAssertTrue(result.label.contains("ファイルに書き出す"))
        XCTAssertTrue(app.buttons["laa.brain.recovery.export"].exists)
    }
    func testLocalCreateFolderNoteAndEdit() {
        let app = XCUIApplication()
        app.launchArguments += ["-laa-tab", "brain", "-LAA_UI_TEST_ISOLATED_BRIDGE", "-laa-brain-local-fixture", "-laa-brain-save-fixture"]
        app.launchInLab()
        openLocalCompany(app)
        XCTAssertTrue(app.staticTexts["Empty"].waitForExistence(timeout: 10))
        app.staticTexts["Empty"].tap()
        XCTAssertTrue(app.staticTexts["laa.brain.emptyFolder"].waitForExistence(timeout: 10))
        app.buttons["laa.brain.localCreate"].tap()
        app.buttons["laa.brain.localCreate.folder"].tap()
        let name = app.textFields["laa.brain.localCreate.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap(); name.typeText("Projects")
        app.buttons["laa.brain.localCreate.confirm"].tap()
        XCTAssertTrue(app.staticTexts["laa.brain.folder.current"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.staticTexts["laa.brain.folder.current"].label, "Projects")
        app.buttons["laa.brain.localCreate"].tap()
        app.buttons["laa.brain.localCreate.note"].tap()
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap(); name.typeText("Draft")
        let initialBody = app.textViews["laa.brain.localCreate.body"]
        initialBody.tap(); initialBody.typeText("First line")
        app.buttons["laa.brain.localCreate.confirm"].tap()
        XCTAssertTrue(app.staticTexts["laa.brain.note.title"].waitForExistence(timeout: 15))
        app.textViews["laa.brain.edit.text"].firstMatch.tap()
        let editor = app.textViews["laa.brain.edit.text"].firstMatch
        focusLocalEditor(editor)
        editor.typeText("\nNew markdown note")
        let edited = editor.value as? String ?? ""
        XCTAssertTrue(edited.contains("First line"), edited)
        XCTAssertTrue(edited.contains("New markdown note"), edited)
        waitForAutosave(app)
        openNoteMenu(app)
        XCTAssertTrue(app.buttons["laa.brain.rawToggle"].waitForExistence(timeout: 15))
        app.buttons["laa.brain.rawToggle"].tap()
        let rendered = app.staticTexts["laa.brain.raw"].label
        XCTAssertTrue(rendered.contains("First line"))
        XCTAssertTrue(rendered.contains("New markdown note"))
    }

    func testDocumentHomeAndReadingLight() { documentHomeAndReading(style: "light") }
    func testDocumentHomeAndReadingDark() { documentHomeAndReading(style: "dark") }

    private func documentHomeAndReading(style: String) {
        let app = XCUIApplication()
        app.launchArguments = ["-laa-tab", "brain", "-LAA_UI_TEST_ISOLATED_BRIDGE", "-laa-brain-local-fixture", "-laa-brain-review-fixture",
                               "-conduit.themePreference", style]
        app.launchInLab()
        XCTAssertTrue(app.buttons["laa.brain.daily"].waitForExistence(timeout: 30))
        XCTAssertFalse(app.staticTexts["最近"].exists)
        XCTAssertFalse(app.staticTexts["Pinned"].exists)
        XCTAssertFalse(app.buttons["laa.brain.recovery.open"].isHittable)
        let home = XCTAttachment(screenshot: app.screenshot()); home.name = "doc-list-" + style; home.lifetime = .keepAlways; add(home)
        openLocalCompany(app)
        XCTAssertEqual(app.staticTexts["laa.brain.folder.current"].label, "Company")
        let folder = XCTAttachment(screenshot: app.screenshot()); folder.name = "doc-folder-" + style; folder.lifetime = .keepAlways; add(folder)
        app.staticTexts["Start"].firstMatch.tap()
        let editor = app.textViews["laa.brain.edit.text"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["laa.brain.edit"].exists)
        XCTAssertFalse(app.buttons["laa.brain.edit.save"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["laa.markdown.formatBar"].exists)
        focusLocalEditor(editor)
        editor.typeText("追記")
        waitForAutosave(app)
        app.buttons["laa.markdown.format.dismiss"].tap()
        openNoteMenu(app)
        app.buttons["laa.brain.rawToggle"].tap()
        XCTAssertTrue(app.staticTexts["laa.brain.raw"].label.contains("追記"))
        app.terminate()
        app.launchInLab()
        openLocalCompany(app)
        let dateNote = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@",
                                                         "laa.brain.note", "11月11日")).firstMatch
        XCTAssertTrue(dateNote.waitForExistence(timeout: 10))
        dateNote.tap()
        XCTAssertEqual(app.staticTexts["laa.brain.note.title"].label, "11月11日（水）")
        XCTAssertTrue(app.staticTexts["11月10日 更新"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["リンク"].waitForExistence(timeout: 10))
        let read = XCTAttachment(screenshot: app.screenshot()); read.name = "doc-reading-" + style; read.lifetime = .keepAlways; add(read)
    }

    func testMetadataIsHiddenAndRetainedThroughAutomaticSave() {
        let app = XCUIApplication()
        app.launchArguments = ["-laa-tab", "brain", "-LAA_UI_TEST_ISOLATED_BRIDGE", "-laa-brain-local-fixture", "-laa-brain-document-fixture"]
        app.launchInLab()
        openLocalCompany(app)
        let start = app.staticTexts["Start"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 30)); start.tap()
        let editor = app.textViews["laa.brain.edit.text"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 15))
        XCTAssertFalse((editor.value as? String ?? "").contains("custom: [keep, exact]"))
        XCTAssertFalse(app.staticTexts["Company/Start.md"].exists)
        focusLocalEditor(editor); editor.typeText("追加")
        waitForAutosave(app)
        app.buttons["laa.markdown.format.dismiss"].tap()
        openNoteMenu(app); app.buttons["laa.brain.rawToggle"].tap()
        let raw = app.staticTexts["laa.brain.raw"].label
        XCTAssertTrue(raw.hasPrefix("---\r\ncustom: [keep, exact]\r\nunknown: |\r\n  untouched\r\n---\r\n"))
        XCTAssertTrue(raw.contains(":::custom unsupported"))
        XCTAssertTrue(raw.contains("Add"))
        app.buttons["laa.brain.raw.close"].tap()
        let link = app.buttons["laa.brain.embed.note"].firstMatch
        for _ in 0..<14 {
            if link.exists && link.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(link.isHittable)
        let before = editor.frame.minY
        link.tap()
        let destination = app.staticTexts["laa.brain.note.title"]
        let opened = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Other"), object: destination)
        XCTAssertEqual(XCTWaiter.wait(for: [opened], timeout: 10), .completed)
        app.buttons["laa.brain.back"].tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in abs(editor.frame.minY - before) < 80 }, object: editor)
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 10), .completed, "returning from a document link keeps the reading position")
    }

}
#endif
