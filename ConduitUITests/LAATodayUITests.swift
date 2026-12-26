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
            #if os(iOS) && !targetEnvironment(macCatalyst)
            verifyCalendarDock(app, appearance: appearance)
            #endif
            app.terminate()
        }
    }

    #if os(iOS) && !targetEnvironment(macCatalyst)
    private func verifyCalendarDock(_ app: XCUIApplication, appearance: String) {
        func mode(_ name: String) -> XCUIElement { app.buttons["laa.calendar.mode." + name] }
        func capture(_ state: String) {
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "plan-dock-\(state)-\(appearance)"
            shot.lifetime = .keepAlways
            add(shot)
        }
        let week = mode("week")
        guard week.waitForExistence(timeout: 5) else { return XCTFail("No calendar rail") }
        for key in ["list", "day", "week", "month", "year"] {
            let button = mode(key)
            XCTAssertTrue(button.isHittable, key)
            XCTAssertGreaterThanOrEqual(button.frame.width, 44, key)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44, key)
        }
        let timeline = app.scrollViews["laa.today.timeline.scroll"]
        XCTAssertTrue(timeline.waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(timeline.frame.maxY, week.frame.minY, "Time labels cannot scroll behind the dock")
        XCTAssertEqual(week.label, "Week")
        week.tap()
        XCTAssertTrue(week.isSelected)
        let anchor = week.frame.midX
        mode("list").tap()
        let back = mode("calendar")
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        XCTAssertEqual(back.value as? String, "Agenda")
        back.tap()
        XCTAssertTrue(week.isSelected, "Calendar resumes its previous scale")
        app.buttons["laa.today.calendar.next"].tap()
        let today = mode("today")
        XCTAssertTrue(today.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(today.frame.width, 44)
        XCTAssertGreaterThanOrEqual(today.frame.height, 44)
        XCTAssertEqual(week.frame.midX, anchor, accuracy: 0.5)
        capture("away")
        today.tap()
        XCTAssertTrue(today.waitForNonExistence(timeout: 5))
        XCTAssertEqual(week.frame.midX, anchor, accuracy: 0.5)
        let year = mode("year")
        let start = week.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = year.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: end.withOffset(CGVector(dx: 0, dy: -80)))
        XCTAssertTrue(week.isSelected, "Lifting above the rail cancels")
        start.press(forDuration: 0.1, thenDragTo: end)
        XCTAssertTrue(year.isSelected, "Scrub commits on release")
        capture("year")
    }
    #endif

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
            XCTAssertTrue(app.staticTexts["Connection"].exists)
            XCTAssertTrue(app.staticTexts["Profile"].exists)
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "settings-after-\(appearance)"
            shot.lifetime = .keepAlways
            add(shot)
            app.buttons["laa.settings.done"].tap()
            XCTAssertTrue(app.staticTexts["laa.today.title"].waitForExistence(timeout: 10))
            XCTAssertTrue(app.laaTab("Plan").isSelected, "Settings dismissal keeps Plan selected")
            XCTAssertTrue(app.laaSettingsEntry.exists, "Profile entry returns after Settings")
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
        #if !targetEnvironment(macCatalyst)
        let tabBar = app.tabBars.firstMatch
        XCTAssertTrue(tabBar.waitForExistence(timeout: 10), "Native tab bar missing")
        let tabTitles = ["Chat", "Work", "Plan", "Focus", "Astrantia"]
        let tabs = tabBar.buttons.allElementsBoundByIndex.filter { !$0.label.isEmpty }
            .sorted { $0.frame.minX < $1.frame.minX }
        XCTAssertEqual(tabs.map(\.label), tabTitles, "Five native tabs in exact order")
        XCTAssertEqual(tabs.filter(\.isSelected).map(\.label), ["Plan"], "Plan is selected on Today")
        XCTAssertFalse(app.laaTab("Doc").exists, "Doc must not return to the tab bar")
        #else
        for name in ["Chat", "Work", "Plan", "Focus", "Astrantia"] {
            XCTAssertTrue(app.laaTab(name).exists, "Missing tab \(name)")
        }
        XCTAssertFalse(app.laaTab("Doc").exists, "Doc must not return to the tab bar")
        #endif
        XCTAssertFalse(app.buttons["laa.today.section.goals"].exists, "Goals moved to Focus")
        XCTAssertFalse(app.buttons["laa.today.section.alignment"].exists, "Align moved to Focus")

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

        // Floating mode dock must never overlap the native tab bar; the profile entry lives in the header.
        #if !targetEnvironment(macCatalyst)
        XCTAssertLessThanOrEqual(modes.frame.maxY, tabBar.frame.minY,
                                 "Calendar mode dock overlaps the native tab bar")
        let settingsEntry = app.buttons["laa.tabbar.app"]
        XCTAssertTrue(settingsEntry.waitForExistence(timeout: 5), "Profile entry missing on Today")
        XCTAssertTrue(settingsEntry.label.contains("Settings"), "Profile entry AX label: \(settingsEntry.label)")
        XCTAssertLessThanOrEqual(settingsEntry.frame.maxY, tabBar.frame.minY,
                                 "Profile entry must sit above the native tab bar")
        XCTAssertLessThan(settingsEntry.frame.midY, app.windows.firstMatch.frame.midY,
                          "Profile entry must sit in the header, not the bottom bar")
        #endif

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
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "laa.today.payments.root").firstMatch.waitForExistence(timeout: 5))
        routineTab.tap()
        XCTAssertTrue(app.otherElements["laa.today.routine.root"].waitForExistence(timeout: 5))
        scheduleTab.tap()
        XCTAssertTrue(app.otherElements["laa.today.calendar.header"].waitForExistence(timeout: 5))

        XCTAssertFalse(app.activityIndicators.firstMatch.exists)
    }
    /// Iris P2 (2026-12-09): at 06:44 the Day timeline opens on `hour-5`; the `05:00` gutter
    /// label must sit wholly inside the scroll viewport, not sliced under the All Day rule.
    func testDayTimelineFirstHourLabelIsNotClippedAtScrollTop() {
        for appearance in ["light", "dark"] {
            let app = XCUIApplication()
            app.launchEnvironment["CONDUIT_UITEST"] = "1"
            app.launchArguments += ["-laa-tab", "today", "-LAA_UI_TEST_ISOLATED_BRIDGE", "-LAA_UI_TEST_TODAY_FIXTURE",
                                    "-laa-today-now", "06:44",
                                    "-conduit.themePreference", appearance, "-AppleLanguages", "(ja)", "-AppleLocale", "ja_JP"]
            app.launchInLab()
            let scroll = app.scrollViews["laa.today.timeline.scroll"]
            XCTAssertTrue(scroll.waitForExistence(timeout: 30), appearance)
            let label = app.staticTexts["05:00"]
            XCTAssertTrue(label.waitForExistence(timeout: 10), appearance)
            // Let the onAppear scrollTo settle: wait until the label stops moving.
            var last = label.frame.minY
            for _ in 0..<15 {
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
                let now = label.frame.minY
                if abs(now - last) < 0.5 { break }
                last = now
            }
            XCTAssertGreaterThanOrEqual(label.frame.minY, scroll.frame.minY - 0.5,
                                        "05:00 top \(label.frame.minY) is above the viewport top \(scroll.frame.minY) (\(appearance))")
            XCTAssertLessThan(label.frame.minY - scroll.frame.minY, 40,
                              "05:00 should be the first visible hour at 06:44 (\(appearance))")
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "today-day-0644-\(appearance)-iphone16promax"
            shot.lifetime = .keepAlways
            add(shot)
            app.terminate()
        }
    }

    func testPaymentsSubscriptionCalendarInteractions() {
        let app = XCUIApplication()
        app.launchEnvironment["CONDUIT_UITEST"] = "1"
        app.launchArguments += [
            "-laa-tab", "today",
            "-laa-today-section", "payments",
            "-LAA_UI_TEST_ISOLATED_BRIDGE",
            "-LAA_UI_TEST_TODAY_FIXTURE",
            "-AppleLanguages", "(ja)", "-AppleLocale", "ja_JP"
        ]
        app.launchInLab()
        defer { app.terminate() }

        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "laa.today.payments.root").firstMatch.waitForExistence(timeout: 30))
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "laa.today.payments.calendar").firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["laa.today.payments.monthTitle"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["laa.today.payments.upcomingTotal"].exists)
        XCTAssertTrue(app.buttons["laa.today.payments.sort"].exists)

        // Tap multi-subscription day 11 to open cell-anchored detail panel, then tap again to close.
        let day11 = app.buttons["laa.today.payments.day.11"]
        XCTAssertTrue(day11.waitForExistence(timeout: 5))
        day11.tap()
        let panelTitle = app.staticTexts["laa.today.payments.selectedDayTitle"]
        XCTAssertTrue(panelTitle.waitForExistence(timeout: 5))
        let openShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        openShot.name = "payments-ui-day11-open"
        openShot.lifetime = .keepAlways
        add(openShot)
        day11.tap()
        XCTAssertTrue(panelTitle.waitForNonExistence(timeout: 5))

        // Step to next month, verify This Month appears inside the glass switcher, and return.
        let next = app.buttons["laa.today.payments.next"]
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        next.tap()
        let thisMonth = app.buttons["laa.today.payments.today"]
        XCTAssertTrue(thisMonth.waitForExistence(timeout: 5))
        let nextShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        nextShot.name = "payments-ui-next-month"
        nextShot.lifetime = .keepAlways
        add(nextShot)
        thisMonth.tap()
        XCTAssertTrue(thisMonth.waitForNonExistence(timeout: 5))

        // Toggle Year overview and return to Month.
        let periodToggle = app.buttons["laa.today.payments.periodToggle"]
        XCTAssertTrue(periodToggle.waitForExistence(timeout: 5))
        periodToggle.tap()
        XCTAssertTrue(app.buttons["laa.today.payments.annual.1"].waitForExistence(timeout: 5))
        periodToggle.tap()
        XCTAssertTrue(app.buttons["laa.today.payments.day.11"].waitForExistence(timeout: 5))
    }
}
#endif
