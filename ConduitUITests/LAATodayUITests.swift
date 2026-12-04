#if LAA_BUILD
import XCTest

final class LAATodayUITests: XCTestCase {
    func testTodayAppearanceSnapshots() {
        for appearance in ["light", "dark"] {
            let app = XCUIApplication()
            app.launchEnvironment["CONDUIT_UITEST"] = "1"
            app.launchArguments += ["-laa-tab", "today", "-LAA_UI_TEST_ISOLATED_BRIDGE", "-LAA_UI_TEST_TODAY_FIXTURE",
                                    "-conduit.themePreference", appearance, "-AppleLanguages", "(ja)", "-AppleLocale", "ja_JP"]
            app.launchInLab()
            XCTAssertTrue(app.staticTexts["laa.today.title"].waitForExistence(timeout: 30))
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "today-\(appearance)-iphone16promax"
            shot.lifetime = .keepAlways
            add(shot)
            app.terminate()
        }
    }

    func testSettingsSectionsAndDismissal() {
        for appearance in ["light", "dark"] {
            let app = XCUIApplication()
            app.launchEnvironment["CONDUIT_UITEST"] = "1"
            app.launchArguments += ["-laa-tab", "today", "-LAA_UI_TEST_ISOLATED_BRIDGE", "-conduit.themePreference", appearance,
                                    "-AppleLanguages", "(ja)", "-AppleLocale", "ja_JP"]
            app.launchInLab()
            app.openLAASettings()
            XCTAssertTrue(app.buttons["settings.chat"].waitForExistence(timeout: 10))
            XCTAssertFalse(app.buttons["settings.ai-usage"].exists)
            XCTAssertTrue(app.staticTexts["Connect"].exists)
            XCTAssertTrue(app.staticTexts["プロフィール"].exists)
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "settings-after-\(appearance)"
            shot.lifetime = .keepAlways
            add(shot)
            app.buttons["laa.settings.done"].tap()
            XCTAssertTrue(app.staticTexts["laa.today.title"].waitForExistence(timeout: 10))
            app.terminate()
        }
    }

    func testTodayThreeInternalTabsHabitRemovalAndNonOverlappingTabBar() {
        let app = XCUIApplication()
        app.launchEnvironment["CONDUIT_UITEST"] = "1"
        app.launchArguments += ["-laa-tab", "today", "-LAA_UI_TEST_ISOLATED_BRIDGE", "-LAA_UI_TEST_TODAY_FIXTURE"]
        app.launchInLab()
        defer { app.terminate() }

        XCTAssertTrue(app.staticTexts["laa.today.title"].waitForExistence(timeout: 30))
        for name in ["Chat", "Work", "Today", "Doc", "Astrantia"] {
            XCTAssertTrue(app.buttons[name].exists, "Missing tab \(name)")
        }

        // Legacy standalone Habit tab and mode are completely removed.
        XCTAssertFalse(app.buttons["laa.calendar.mode.habits"].exists)
        XCTAssertFalse(app.buttons["laa.habits.create"].exists)
        XCTAssertFalse(app.buttons["Habits"].exists)

        // 3 internal tabs: 予定 / 支払い / ルーティン.
        let scheduleTab = app.buttons["laa.today.section.schedule"]
        let paymentsTab = app.buttons["laa.today.section.payments"]
        let routineTab = app.buttons["laa.today.section.routine"]
        XCTAssertTrue(scheduleTab.waitForExistence(timeout: 5))
        XCTAssertTrue(paymentsTab.exists)
        XCTAssertTrue(routineTab.exists)
        XCTAssertTrue(scheduleTab.isSelected)

        // CollectUI Liquid Glass header card + floating mode dock.
        XCTAssertTrue(app.otherElements["laa.today.calendar.header"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["laa.today.calendar.largeDate"].exists)
        XCTAssertTrue(app.otherElements["laa.today.weekstrip"].exists)

        let modes = app.otherElements["laa.calendar.mode"]
        XCTAssertTrue(modes.waitForExistence(timeout: 5))
        XCTAssertEqual(modes.buttons.count, 4)

        // Floating mode dock must never overlap or obscure LAAGlassTabBar.
        let settingsEntry = app.buttons["laa.tabbar.app"]
        if settingsEntry.waitForExistence(timeout: 5) {
            XCTAssertLessThanOrEqual(modes.frame.maxY, settingsEntry.frame.minY,
                                     "Calendar mode dock overlaps bottom LAAGlassTabBar")
        }

        // Switch calendar modes D -> W -> M -> Y -> Agenda -> D.
        for id in ["laa.calendar.mode.week", "laa.calendar.mode.month", "laa.calendar.mode.year",
                   "laa.calendar.mode.list", "laa.calendar.mode.day"] {
            let button = app.buttons[id]
            XCTAssertTrue(button.waitForExistence(timeout: 5), "Missing mode button \(id)")
            button.tap()
        }

        // Step period forward so contextual Today jump appears, then jump back.
        let nextButton = app.buttons["laa.today.calendar.next"]
        XCTAssertTrue(nextButton.waitForExistence(timeout: 5))
        nextButton.tap()
        let jumpToday = app.buttons["laa.calendar.mode.today"]
        XCTAssertTrue(jumpToday.waitForExistence(timeout: 5))
        jumpToday.tap()

        // Switch internal tabs to 支払い and ルーティン and back to 予定.
        paymentsTab.tap()
        XCTAssertTrue(app.otherElements["laa.today.payments.root"].waitForExistence(timeout: 5))
        routineTab.tap()
        XCTAssertTrue(app.otherElements["laa.today.routine.root"].waitForExistence(timeout: 5))
        scheduleTab.tap()
        XCTAssertTrue(app.otherElements["laa.today.calendar.header"].waitForExistence(timeout: 5))

        XCTAssertFalse(app.activityIndicators.firstMatch.exists)
    }
}
#endif
