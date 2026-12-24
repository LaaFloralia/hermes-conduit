#if LAA_BUILD && os(iOS) && !targetEnvironment(macCatalyst)
import XCTest

/// The real app under a finger, for the launch film. Every test is one shot, recorded from outside
/// (`simctl io recordVideo`); `mark` writes when each thing happened, so sound can be laid on the frame.
/// Synthetic fixtures only (`scripts/laa/lab/capture-fixture.mjs`); skipped without `LAA_LAB_PORT`.
final class LAALaunchFilmUITests: XCTestCase {
    private let env = ProcessInfo.processInfo.environment
    private var theme: String { env["LAA_SWEEP_THEME"] ?? "light" }
    private var opened = Date()

    override func setUpWithError() throws {
        guard env["LAA_LAB_PORT"] != nil else { throw XCTSkip("Needs the lab fixtures (LAA_LAB_PORT)") }
        continueAfterFailure = true
    }

    func testFilmParcel() {
        let app = launch(["-laa-tab", "today", "-LAA_UI_TEST_TODAY_FIXTURE", "-laa-launch-style", "parcel"])
        let parcel = app.buttons["laa.parcel.enter"]
        XCTAssertTrue(parcel.waitForExistence(timeout: 20), "the parcel is the opening")
        pause(2.2); mark("rest")
        let left = app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.53))
        mark("tear")
        left.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.80, dy: 0.44)),
                   withVelocity: 300, thenHoldForDuration: 0.1)
        XCTAssertTrue(parcel.waitForNonExistence(timeout: 5)); mark("open")
        pause(2.5); still(app, "parcel-open")
        // The recorder writes a frame when the next change comes: without one, the film ends on the closing lid.
        let week = app.buttons["laa.calendar.mode.week"]
        if week.waitForExistence(timeout: 4) { mark("after"); week.tap(); pause(1.5) }
    }

    func testFilmTabs() {
        let app = launch(["-laa-tab", "chats", "-LAA_UI_TEST_CHATS", "-LAA_UI_TEST_TODAY_FIXTURE", "-LAA_UI_TEST_FOCUS_FIXTURE",
                          "-laa-studio-fixture", "v2"])
        pause(2.5); still(app, "tab-chat")
        for (name, key) in [("Work", "work"), ("Plan", "plan"), ("Focus", "focus"), ("Astrantia", "studio"), ("Chat", "chat")] {
            let tab = app.laaTab(name)
            guard tab.waitForExistence(timeout: 8) else { XCTFail("no tab \(name)"); continue }
            mark("tab-\(key)"); tab.tap(); pause(1.7); still(app, "tab-\(key)")
        }
    }

    func testFilmCassette() {
        let app = launch(["-laa-tab", "today", "-LAA_UI_TEST_TODAY_FIXTURE", "-LAA_BGM_FIXTURE"])
        let entry = app.laaSettingsEntry
        XCTAssertTrue(entry.waitForExistence(timeout: 20))
        pause(1.5); mark("card"); entry.tap()
        let play = app.buttons["laa.tabbar.bgm.toggle"]
        XCTAssertTrue(play.waitForExistence(timeout: 8))
        pause(1.2); still(app, "card"); mark("play"); play.tap()
        pause(4); still(app, "cassette-playing")
        XCTAssertEqual(play.label, "Pause")   // the deck's own keys, named like the player's
        mark("next"); app.buttons["laa.tabbar.bgm.next"].tap()
        pause(3.5); still(app, "cassette-next")
        mark("stop"); play.tap(); pause(1.6)
        XCTAssertEqual(play.label, "Play")
        still(app, "cassette-stopped")
    }

    func testFilmDeck() {
        let app = launch(["-LAA_REFERENCE_MOTION", "player", "-LAA_BGM_FIXTURE"])
        let play = app.buttons["laa.bgm.deck.playPause"]
        XCTAssertTrue(play.waitForExistence(timeout: 20))
        pause(1.5); mark("play"); play.tap()
        pause(4); still(app, "deck-playing")
        for name in ["next", "next", "prev"] {
            mark(name); app.buttons["laa.bgm.deck.\(name)"].tap(); pause(2.2)
        }
        still(app, "deck-changed")
        mark("pause"); play.tap(); pause(1.8); still(app, "deck-paused")
    }

    func testFilmPlan() {
        let app = launch(["-laa-tab", "today", "-LAA_UI_TEST_TODAY_FIXTURE"])
        XCTAssertTrue(app.staticTexts["laa.today.title"].waitForExistence(timeout: 30))
        pause(1.5)
        for mode in ["day", "week", "month", "year", "day"] {
            let button = app.buttons["laa.calendar.mode." + mode]
            guard button.waitForExistence(timeout: 6) else { continue }
            mark(mode); button.tap(); pause(1.6)
        }
        let low = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
        mark("join"); low.press(forDuration: 0.03, thenDragTo: low.withOffset(CGVector(dx: 0, dy: -260)), withVelocity: 200, thenHoldForDuration: 0.3)
        pause(1.5); still(app, "plan")
    }

    func testFilmChat() {
        let app = launch(["-LAA_UI_TEST_BACKGROUND", "-LAA_CAPTURE_SURFACE", "chat", "-LAA_CAPTURE_KIND", "paper", "-LAA_FIXTURE_PUSH_CHAT",
                          "-LAA_FIXTURE_PROFILE", "laa-monet", "-LAA_V2_CHAT_FIXTURE", "typing", "-LAA_FIXTURE_STAFF_THINKING",
                          "-LAA_FIXTURE_THINKING_SEED", "8", "-LAA_FIXTURE_WORKING_AGENTS", "3"])
        pause(4); still(app, "chat-working")
        let field = app.textViews["composer.field"]
        if field.waitForExistence(timeout: 10) {
            mark("focus"); field.tap(); pause(0.6); mark("type"); field.typeText("Plan tomorrow, please"); pause(1.2)
        }
        still(app, "chat-typed")
    }

    func testFilmRefresh() {
        let app = launch(["-LAA_REFERENCE_MOTION", "refresh"])
        XCTAssertTrue(app.staticTexts["laa.reference.count"].waitForExistence(timeout: 20)); pause(1)
        let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        mark("pull"); top.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72)), withVelocity: 380, thenHoldForDuration: 0.5)
        mark("release"); pause(4); still(app, "refresh")
    }

    func testFilmCall() {
        let app = launch(["-LAA_REFERENCE_MOTION", "call"])
        XCTAssertTrue(app.staticTexts["laa.reference.call"].waitForExistence(timeout: 20))
        pause(4.5); mark("answer"); app.buttons["laa.reference.answer"].tap(); pause(3); still(app, "call")
    }

    func testFilmWork() {
        let app = launch(["-laa-tab", "work", "-laa-work-section", "sessions"])
        let row = app.descendants(matching: .any)["work.session.ses_c0c0c0c0c0c0c0c0"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20)); pause(1.5); still(app, "work")
        var swipes = 0
        while !row.isHittable && swipes < 6 { app.swipeUp(); swipes += 1 }
        mark("open"); row.tap(); pause(4); still(app, "work-detail")
    }

    /// Every glyph takes the theme's colours: the card's five sets, one after another.
    func testFilmTheme() {
        let app = launch(["-laa-tab", "today", "-LAA_UI_TEST_TODAY_FIXTURE"])
        let entry = app.laaSettingsEntry
        XCTAssertTrue(entry.waitForExistence(timeout: 20))
        pause(1.5); mark("card"); entry.tap()
        let sets = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'laa.tabbar.theme.'"))
        XCTAssertTrue(sets.firstMatch.waitForExistence(timeout: 8)); pause(1.2)
        for index in Array(1..<max(2, sets.count)) + [0] {
            mark("theme-\(index)"); sets.element(boundBy: index).tap(); pause(1.3)
            if index == 2 { still(app, "theme") }
        }
        mark("close"); app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap(); pause(1)
    }

    /// Screens that carry icons, one still each: the glyphs are judged where they are used.
    func testFilmScreens() {
        for (name, arguments) in [
            ("studio", ["-laa-tab", "studio", "-laa-studio-fixture", "v2"]), ("focus", ["-laa-tab", "focus", "-LAA_UI_TEST_FOCUS_FIXTURE"]),
            ("chats", ["-laa-tab", "chats", "-LAA_UI_TEST_CHATS"]), ("usage", ["-laa-tab", "usage"]), ("decisions", ["-laa-tab", "work", "-laa-work-section", "decisions"]),
            ("projects", ["-laa-tab", "work", "-laa-work-section", "projects"]),
        ] {
            let app = launch(arguments); pause(3.5); still(app, "screen-\(name)"); app.terminate()
        }
        let app = launch(["-laa-tab", "work"]); pause(2); app.openLAASettings(); pause(2); still(app, "screen-settings")
        let row = app.descendants(matching: .any)["settings.appearance"].firstMatch
        if scroll(app, to: row) {
            row.tap(); pause(1.5)
            let opening = app.descendants(matching: .any)["settings.appearance.launchStyle"].firstMatch
            XCTAssertTrue(scroll(app, to: opening), "the opening is chosen in Appearance")
            pause(0.6); still(app, "screen-appearance")
            opening.tap(); pause(1.2); still(app, "screen-opening")
        } else { XCTFail("no Appearance row") }
        app.terminate()
        let drive = launch(["-laa-tab", "studio", "-laa-studio-fixture", "v2", "-laa-assets-fixture", "normal"])
        let entry = drive.buttons["studio.drive"]
        if entry.waitForExistence(timeout: 15) { entry.tap(); pause(2.5); still(drive, "screen-drive") }
    }

    /// Japanese in the writing fields: whole at the top, on the same line empty and typed.
    func testFilmFields() {
        let words = "ごきげんな窓辺の花を、朝の光で。"
        func write(_ name: String, _ app: XCUIApplication, _ identifier: String) {
            let kinds = [XCUIElement.ElementType.textView.rawValue, XCUIElement.ElementType.textField.rawValue]
            let field = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@ AND elementType IN %@", identifier, kinds)).firstMatch
            guard field.waitForExistence(timeout: 20) else { return XCTFail("no \(identifier)") }
            pause(1.5); still(app, "field-\(name)-empty")
            field.tap(); pause(0.8); field.typeText(words); pause(1); still(app, "field-\(name)-typed")
            app.terminate()
        }
        write("studio", launch(["-laa-tab", "studio", "-laa-studio-fixture", "v2"]), "laa.atelier.prompt")
        let work = launch(["-laa-tab", "work", "-laa-work-section", "sessions"])
        let row = work.descendants(matching: .any)["work.session.ses_c0c0c0c0c0c0c0c0"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        for _ in 0..<6 where !row.isHittable { work.swipeUp() }
        row.tap(); write("session", work, "work.composer.field")
    }

    // MARK: - Helpers

    private func launch(_ arguments: [String]) -> XCUIApplication {
        let port = env["LAA_LAB_PORT"]!
        let app = XCUIApplication()
        app.launchArguments = ["-LAA_UI_TEST_ISOLATED_BRIDGE", "-LAA_UI_TEST_WORK_FIXTURE_PORT", port, "-LAA_UI_TEST_CLEAR_WORK_STORE",
                               "-CONDUIT_UI_TEST_CONNECTED_DASHBOARD", "https://lab-capture.invalid", "-conduit.themePreference", theme]
            + (theme == "dark" ? ["-LAA_V2_DARK"] : []) + (arguments.contains("-laa-launch-style") ? [] : ["-laa-launch-style", "off"]) + arguments
        app.launchEnvironment["CONDUIT_UITEST"] = "1"
        app.launchEnvironment["LAA_BRIDGE_DEFAULT_ADDRESS"] = "http://127.0.0.1:\(port)"
        app.launchInLab()
        opened = Date()
        return app
    }

    private func scroll(_ app: XCUIApplication, to element: XCUIElement) -> Bool {
        for _ in 0..<8 {
            if element.exists && element.isHittable && element.frame.maxY < app.frame.maxY - 60 { return true }
            let low = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
            low.press(forDuration: 0.03, thenDragTo: low.withOffset(CGVector(dx: 0, dy: -320)), withVelocity: 500, thenHoldForDuration: 0.1)
            pause(0.4)
        }
        return element.exists && element.isHittable
    }

    private func pause(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    /// Wall-clock time of an action, printed for the recorder's log.
    private func mark(_ name: String) { print("FILM_MARK \(self.name) \(name) \(String(format: "%.3f", Date().timeIntervalSince1970))") }

    private func still(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "film-\(name)-\(theme)"
        shot.lifetime = .keepAlways
        add(shot)
    }
}
#endif
