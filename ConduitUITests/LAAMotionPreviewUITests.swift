#if LAA_BUILD
import XCTest

/// Owner preview of the shared Liquid Glass springs (2026-12-22, `LAAInteractionMotion`):
/// the Today week strip, the calendar dock, the tab bar lens and its settings card, and
/// the chat composer, in light and dark, with and without Reduce Motion
/// (`-LAA_FORCE_REDUCE_MOTION`, simulator Debug only), and on opaque surfaces under Reduce
/// Transparency (`-LAA_FORCE_REDUCE_TRANSPARENCY`). Each step attaches a still after
/// the spring has settled; a screen recording of the same run shows the motion itself.
/// Labels and selection traits are the same in every variant, and at accessibility text
/// sizes the controls stay on screen and hittable. Fixtures only; nothing reaches a Bridge.
final class LAAMotionPreviewUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = true }

    // MARK: Today: week strip, period step, swipe, dock, tab bar, settings card

    func testPreviewTodayLight() { today(dark: false, reduced: false) }
    func testPreviewTodayDark() { today(dark: true, reduced: false) }
    func testPreviewTodayLightReduceMotion() { today(dark: false, reduced: true) }
    func testPreviewTodayDarkReduceMotion() { today(dark: true, reduced: true) }

    // MARK: Chat composer: focus, type, clear, slash tray

    func testPreviewComposerLight() { composer(dark: false, reduced: false) }
    func testPreviewComposerDark() { composer(dark: true, reduced: false) }
    func testPreviewComposerLightReduceMotion() { composer(dark: false, reduced: true) }
    func testPreviewComposerDarkReduceMotion() { composer(dark: true, reduced: true) }

    // MARK: Reduce Transparency: the same controls on opaque surfaces

    func testPreviewReduceTransparency() {
        for dark in [false, true] {
            let variant = (dark ? "dark" : "light") + "-opaque"
            let app = launchToday(dark: dark, reduced: false, extra: ["-LAA_FORCE_REDUCE_TRANSPARENCY"])
            still(app, "today-\(variant)-0-rest")
            let entry = app.laaSettingsEntry
            XCTAssertTrue(entry.waitForExistence(timeout: 10), variant)
            entry.tap()
            let close = app.buttons["laa.tabbar.close"]
            XCTAssertTrue(close.waitForExistence(timeout: 10), variant)
            settle()
            still(app, "today-\(variant)-1-card")
            close.tap()
            XCTAssertTrue(close.waitForNonExistence(timeout: 10), variant)
            app.terminate()

            let chat = launchComposer(dark: dark, reduced: false, extra: ["-LAA_FORCE_REDUCE_TRANSPARENCY"])
            let field = chat.textViews["composer.field"]
            field.tap()
            field.typeText("Hello")
            settle()
            XCTAssertTrue(chat.buttons["composer.action"].isEnabled, variant)
            still(chat, "composer-\(variant)-typed")
            chat.terminate()
        }
    }

    // MARK: Accessibility text sizes

    func testPreviewLargeTextKeepsControlsOnScreen() {
        for size in ["UICTContentSizeCategoryAccessibilityL", "UICTContentSizeCategoryAccessibilityXXXL"] {
            let app = launchToday(dark: false, reduced: false, extra: ["-UIPreferredContentSizeCategoryName", size])
            let window = app.windows.firstMatch.frame
            let strip = app.otherElements["laa.today.weekstrip"]
            XCTAssertTrue(strip.waitForExistence(timeout: 10), size)
            XCTAssertGreaterThanOrEqual(strip.frame.minX, window.minX - 0.5, size)
            XCTAssertLessThanOrEqual(strip.frame.maxX, window.maxX + 0.5, size)
            let days = dayCells(app)
            XCTAssertEqual(days.count, 7, "\(size): seven days in the strip")
            for day in days {
                XCTAssertFalse(day.label.isEmpty, "\(size): \(day.identifier) has a spoken name")
                XCTAssertTrue(window.contains(CGPoint(x: day.frame.midX, y: day.frame.midY)), "\(size): \(day.identifier)")
            }
            for key in ["list", "day", "week", "month", "year"] {
                let mode = app.buttons["laa.calendar.mode." + key]
                XCTAssertTrue(mode.waitForExistence(timeout: 5), "\(size): \(key)")
                XCTAssertTrue(mode.isHittable, "\(size): \(key)")
            }
            XCTAssertTrue(app.laaSettingsEntry.isHittable, size)
            still(app, "large-text-today-\(size)")
            app.terminate()

            let chat = launchComposer(dark: false, reduced: false, extra: ["-UIPreferredContentSizeCategoryName", size])
            let field = chat.textViews["composer.field"]
            let send = chat.buttons["composer.action"]
            let chatWindow = chat.windows.firstMatch.frame
            field.tap()
            field.typeText("Hello")
            XCTAssertTrue(send.isEnabled, size)
            XCTAssertTrue(send.isHittable, size)
            XCTAssertTrue(chatWindow.contains(send.frame), "\(size): Send leaves the screen \(send.frame)")
            XCTAssertTrue(chatWindow.contains(CGPoint(x: field.frame.midX, y: field.frame.midY)), size)
            still(chat, "large-text-composer-\(size)")
            chat.terminate()
        }
    }

    // MARK: Flows

    private func today(dark: Bool, reduced: Bool) {
        let variant = name(dark: dark, reduced: reduced)
        let app = launchToday(dark: dark, reduced: reduced)
        defer { app.terminate() }
        still(app, "today-\(variant)-0-rest")

        // Week strip: tap another day; the selection moves on the week spring (Reduce Motion: in place).
        var days = dayCells(app)
        XCTAssertEqual(days.count, 7, variant)
        XCTAssertEqual(days.filter(\.isSelected).count, 1, "\(variant): one selected day")
        if let target = days.first(where: { !$0.isSelected }) {
            let id = target.identifier
            let label = target.label
            target.tap()
            settle()
            let tapped = app.descendants(matching: .any).matching(identifier: id).firstMatch
            XCTAssertTrue(tapped.isSelected, "\(variant): \(id) is selected after the tap")
            XCTAssertEqual(tapped.label, label, "\(variant): the day keeps its spoken name")
            days = dayCells(app)
            XCTAssertEqual(days.filter(\.isSelected).count, 1, "\(variant): still one selected day")
            still(app, "today-\(variant)-1-day")
        }

        // A press that slides off its day before lifting selects nothing (the standard Button cancel).
        let selectedBefore = dayCells(app).first(where: \.isSelected)?.identifier
        if let other = dayCells(app).first(where: { !$0.isSelected }) {
            let start = other.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 160)))
            settle()
            XCTAssertEqual(dayCells(app).first(where: \.isSelected)?.identifier, selectedBefore,
                           "\(variant): sliding off a day cancels its press")
        }

        // Repeated presses and a reversal land where the last one points, with one selected day.
        let startWeek = dayCells(app).map(\.identifier)
        let next = app.buttons["laa.today.calendar.next"]
        let previous = app.buttons["laa.today.calendar.previous"]
        XCTAssertTrue(next.waitForExistence(timeout: 5), variant)
        XCTAssertTrue(previous.exists, variant)
        for _ in 0..<3 { next.tap() }
        for _ in 0..<3 { previous.tap() }
        settle()
        XCTAssertEqual(dayCells(app).map(\.identifier), startWeek, "\(variant): three ahead and three back")
        XCTAssertEqual(dayCells(app).filter(\.isSelected).count, 1, variant)
        let strip = app.otherElements["laa.today.weekstrip"]
        strip.swipeLeft()
        strip.swipeRight()
        settle()
        XCTAssertEqual(dayCells(app).map(\.identifier), startWeek, "\(variant): a swipe and its reversal")
        let quick = dayCells(app)
        if quick.count == 7 {
            for index in [0, 6, 3] { quick[index].tap() }
            settle()
            let landed = dayCells(app)
            XCTAssertTrue(landed[3].isSelected, "\(variant): the last of three quick taps wins")
            XCTAssertEqual(landed.filter(\.isSelected).count, 1, variant)
        }
        still(app, "today-\(variant)-1b-repeated")

        // Next period: the strip pages; the Today lens joins the dock.
        XCTAssertTrue(next.waitForExistence(timeout: 5), variant)
        next.tap()
        settle()
        let jump = app.buttons["laa.calendar.mode.today"]
        XCTAssertTrue(jump.waitForExistence(timeout: 5), variant)
        XCTAssertGreaterThanOrEqual(jump.frame.width, 44, variant)
        still(app, "today-\(variant)-2-next")
        jump.tap()
        XCTAssertTrue(jump.waitForNonExistence(timeout: 5), variant)
        settle()
        still(app, "today-\(variant)-3-back-to-today")

        // Swipe the strip a week ahead and back.
        XCTAssertTrue(strip.exists, variant)
        strip.swipeLeft()
        settle()
        still(app, "today-\(variant)-4-swiped")
        strip.swipeRight()
        settle()

        // Dock: the lens lands on Week, then Agenda and back.
        let week = app.buttons["laa.calendar.mode.week"]
        XCTAssertTrue(week.waitForExistence(timeout: 5), variant)
        XCTAssertEqual(week.label, "Week", variant)
        week.tap()
        settle()
        XCTAssertTrue(week.isSelected, variant)
        still(app, "today-\(variant)-5-dock-week")
        app.buttons["laa.calendar.mode.list"].tap()
        let calendar = app.buttons["laa.calendar.mode.calendar"]
        XCTAssertTrue(calendar.waitForExistence(timeout: 5), variant)
        settle()
        still(app, "today-\(variant)-6-dock-agenda")
        calendar.tap()
        settle()
        XCTAssertTrue(week.isSelected, "\(variant): the calendar resumes its scale")

        // Tab bar: the lens lands on another tab and back; names and selection hold.
        let tabs = ["Chat", "Work", "Plan", "Focus", "Astrantia"]
        for title in tabs { XCTAssertTrue(app.laaTab(title).exists, "\(variant): \(title)") }
        let start = tabs.first { app.laaTab($0).isSelected }
        XCTAssertNotNil(start, "\(variant): one tab is selected")
        let other = start == "Focus" ? "Work" : "Focus"
        app.laaTab(other).tap()
        settle()
        XCTAssertTrue(app.laaTab(other).isSelected, variant)
        still(app, "today-\(variant)-7-tab-\(other.lowercased())")
        if let start {
            // Quick switches and a reversal: the last tab pressed is the one selected.
            app.laaTab("Work" == other ? "Focus" : "Work").tap()
            app.laaTab(start).tap()
            settle()
            XCTAssertTrue(app.laaTab(start).isSelected, variant)
            XCTAssertEqual(tabs.filter { app.laaTab($0).isSelected }, [start], variant)
        }

        // Settings card: the profile circle opens on the bar spring and closes again.
        let entry = app.laaSettingsEntry
        XCTAssertTrue(entry.waitForExistence(timeout: 10), variant)
        // VoiceOver reads "<owner name>, Settings" (LAAGlassTabBar.settingsAccessibilityLabel);
        // the springs leave that wording to the Settings work.
        XCTAssertTrue(entry.label.contains("Settings"), "\(variant): \(entry.label)")
        entry.tap()
        let close = app.buttons["laa.tabbar.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 10), variant)
        settle()
        still(app, "today-\(variant)-8-card")
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 10), variant)
        settle()
        XCTAssertTrue(app.laaSettingsEntry.waitForExistence(timeout: 5), variant)
        still(app, "today-\(variant)-9-card-closed")
    }

    private func composer(dark: Bool, reduced: Bool) {
        let variant = name(dark: dark, reduced: reduced)
        let app = launchComposer(dark: dark, reduced: reduced)
        defer { app.terminate() }
        let field = app.textViews["composer.field"]
        let send = app.buttons["composer.action"]
        let attach = app.buttons["composer.attach"]
        XCTAssertTrue(send.exists, variant)
        XCTAssertTrue(attach.exists, variant)
        XCTAssertFalse(send.isEnabled, "\(variant): Send is off with nothing to send")
        still(app, "composer-\(variant)-0-rest")

        field.tap()
        settle()
        still(app, "composer-\(variant)-1-focused")
        field.typeText("Hello")
        settle()
        XCTAssertTrue(send.isEnabled, "\(variant): Send turns on with text")
        still(app, "composer-\(variant)-2-typed")

        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5))
        settle()
        XCTAssertFalse(send.isEnabled, "\(variant): Send turns off again")
        still(app, "composer-\(variant)-3-cleared")

        field.typeText("/")
        settle()
        still(app, "composer-\(variant)-4-slash")
        field.typeText(XCUIKeyboardKey.delete.rawValue)
        settle()
        still(app, "composer-\(variant)-5-slash-closed")
    }

    // MARK: Launch and capture

    private func launchToday(dark: Bool, reduced: Bool, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["CONDUIT_UITEST"] = "1"
        app.launchArguments += ["-laa-tab", "today", "-LAA_UI_TEST_ISOLATED_BRIDGE", "-LAA_UI_TEST_TODAY_FIXTURE",
                                "-conduit.themePreference", dark ? "dark" : "light",
                                "-AppleLanguages", "(ja)", "-AppleLocale", "ja_JP"]
            + (reduced ? ["-LAA_FORCE_REDUCE_MOTION"] : []) + extra
        app.launchInLab()
        XCTAssertTrue(app.staticTexts["laa.today.title"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.otherElements["laa.today.weekstrip"].waitForExistence(timeout: 10))
        settle()
        return app
    }

    private func launchComposer(dark: Bool, reduced: Bool, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-LAA_UI_TEST_BACKGROUND", "-LAA_V2_CHAT_FIXTURE", "simple",
                               "-LAA_CAPTURE_SURFACE", "chat", "-LAA_CAPTURE_KIND", "paper", "-LAA_FIXTURE_PUSH_CHAT"]
            + (dark ? ["-LAA_V2_DARK"] : []) + (reduced ? ["-LAA_FORCE_REDUCE_MOTION"] : []) + extra
        app.launchInLab()
        XCTAssertTrue(app.staticTexts["fixture.capture.ready"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.textViews["composer.field"].waitForExistence(timeout: 15))
        settle()
        return app
    }

    private func dayCells(_ app: XCUIApplication) -> [XCUIElement] {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "laa.today.weekstrip.day."))
            .allElementsBoundByIndex
            .filter { $0.exists && $0.frame.width > 0 }
    }

    private func name(dark: Bool, reduced: Bool) -> String {
        (dark ? "dark" : "light") + (reduced ? "-reduced" : "")
    }

    /// The week spring settles in 0.30 s; leave the run loop well past it before a still.
    private func settle() {
        RunLoop.current.run(until: Date().addingTimeInterval(0.7))
    }

    private func still(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "motion-preview-" + name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
#endif
