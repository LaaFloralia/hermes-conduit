#if LAA_BUILD && !targetEnvironment(macCatalyst)
import XCTest

final class LAAGlassTabBarUITests: XCTestCase {
    private let destinations = [("Chat", "laa.chats.heading"), ("Work", "work.section.projects"),
                                ("Plan", "laa.today.title"), ("Focus", "laa.focus.title"),
                                ("Astrantia", "laa.assets.title")]

    override func setUpWithError() throws { continueAfterFailure = false }

    private func launch(_ extra: [String] = [], tab: String = "chats") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["CONDUIT_UITEST"] = "1"
        app.launchArguments = ["-laa-tab", tab, "-LAA_UI_TEST_ISOLATED_BRIDGE",
                               "-CONDUIT_UI_TEST_CONNECTED_DASHBOARD", "https://glass-tabbar-test.invalid"] + extra
        app.launchInLab()
        return app
    }

    /// The native SwiftUI TabView bar: five named tabs in order, one selected, and the
    /// profile entry in the header above it (not in the bar).
    private func assertTabs(_ app: XCUIApplication, selected: String,
                            file: StaticString = #filePath, line: UInt = #line) {
        let bar = app.tabBars.firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 10), "Native tab bar missing on \(selected)", file: file, line: line)
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThan(bar.frame.midY, window.midY, "Tab bar must sit at the bottom", file: file, line: line)
        XCTAssertLessThanOrEqual(bar.frame.maxY, window.maxY + 1, "Tab bar must stay on screen", file: file, line: line)
        let tabs = bar.buttons.allElementsBoundByIndex.filter { !$0.label.isEmpty }
        let ordered = tabs.sorted { $0.frame.minX < $1.frame.minX }
        XCTAssertEqual(ordered.map(\.label), destinations.map { $0.0 },
                       "Five native tabs in exact order on \(selected):\n\(app.debugDescription)", file: file, line: line)
        XCTAssertFalse(app.laaTab("Doc").exists, "Doc must not return to the tab bar on \(selected)", file: file, line: line)
        XCTAssertEqual(tabs.filter(\.isSelected).map(\.label), [selected], file: file, line: line)
        XCTAssertTrue(tabs.allSatisfy(\.isHittable), selected, file: file, line: line)
        for (title, _) in destinations {
            XCTAssertEqual(app.laaTab(title).label, title, "AX label for \(title)", file: file, line: line)
        }
        let icon = app.laaSettingsEntry
        XCTAssertTrue(icon.waitForExistence(timeout: 10), "Profile entry missing on \(selected)", file: file, line: line)
        XCTAssertTrue(icon.isHittable, "Profile entry not hittable on \(selected)", file: file, line: line)
        XCTAssertTrue(icon.label.contains("Settings"), "Profile entry AX label: \(icon.label)", file: file, line: line)
        XCTAssertLessThanOrEqual(icon.frame.maxY, bar.frame.minY,
                                 "Profile entry must sit in the header above the tab bar on \(selected)", file: file, line: line)
        XCTAssertFalse(app.buttons["laa.settings.open"].exists, selected, file: file, line: line)
    }

    private func assertDestinationButtonsHidden(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        for (title, _) in destinations {
            XCTAssertFalse(app.laaTab(title).exists, "Unexpected tab: \(title)", file: file, line: line)
        }
    }

    private func attachScreen(_ app: XCUIApplication, named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Native tab-bar scrubbing: press on one tab and drag across the tab centers to another.
    func testNativeTabBarSlideSelectsDestinationAndCaptures() {
        let app = launch(tab: "work")
        assertTabs(app, selected: "Work")
        let chat = app.laaTab("Chat")
        let plan = app.laaTab("Plan")
        let work = app.laaTab("Work")
        XCTAssertTrue(chat.isHittable && plan.isHittable && work.isHittable)

        let chatCenter = chat.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let planCenter = plan.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        chatCenter.press(forDuration: 0.1, thenDragTo: planCenter)
        XCTAssertTrue(plan.isSelected, "Sliding across the tab bar selects the destination")
        XCTAssertTrue(app.staticTexts["laa.today.title"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["laa.tabbar.card"].exists,
                       "A tab-bar slide must not open the settings sheet")
        attachScreen(app, named: "native-tab-slide-plan")

        let planStart = plan.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let workEnd = work.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        planStart.press(forDuration: 0.1, thenDragTo: workEnd)
        XCTAssertTrue(work.isSelected, "Sliding back selects Work")
        XCTAssertTrue(app.buttons["work.section.projects"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["laa.tabbar.card"].exists)
        attachScreen(app, named: "native-tab-slide-work")

        // Pulling up from a tab is not a settings gesture any more: it neither opens the sheet nor changes selection.
        let origin = work.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        origin.press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: 4, dy: -96)))
        XCTAssertFalse(app.descendants(matching: .any)["laa.tabbar.card"].waitForExistence(timeout: 1),
                       "Pulling from a tab must not open the settings sheet")
        assertTabs(app, selected: "Work")
    }

    func testUsageSheetReturnsToItsGaugeAndTab() {
        let app = launch(tab: "work")
        let gauge = app.buttons["work.usage"]
        XCTAssertTrue(gauge.waitForExistence(timeout: 10))
        gauge.tap()
        let close = app.buttons["laa.usage.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        assertTabs(app, selected: "Work")
        XCTAssertTrue(gauge.isHittable)
    }

    func testFiveNamedTabsAndSelectionOnEveryRoot() {
        let app = launch(["-LAA_UI_TEST_CHATS"])
        for (title, marker) in destinations {
            let tab = app.laaTab(title)
            XCTAssertTrue(tab.waitForExistence(timeout: 10), title)
            if title != "Chat" { tab.tap() }
            XCTAssertTrue(app.descendants(matching: .any).matching(identifier: marker).firstMatch
                .waitForExistence(timeout: 10), "Missing \(title) root")
            assertTabs(app, selected: title)
        }
    }

    func testWorkTabBadgeWhenAvailable() {
        let app = launch(["-LAA_UI_TEST_CHATS", "-laa.work.decisionCount", "5"])
        let work = app.laaTab("Work")
        XCTAssertTrue(work.waitForExistence(timeout: 10))
        XCTAssertTrue(work.label.hasPrefix("Work"), "Work keeps its name with a badge: \(work.label)")
        let value = String(describing: work.value ?? "")
        if !value.isEmpty || work.label != "Work" {
            XCTAssertTrue(value.contains("5") || work.label.contains("5"),
                          "Work badge should show 5: label=\(work.label) value=\(value)")
        }
        assertTabs(app, selected: "Chat")
    }

    func testSettingsSheetShowsRowsAndSwipeDismissesWithoutChangingSelection() {
        let app = launch(["-LAA_UI_TEST_CHATS"])
        assertTabs(app, selected: "Chat")
        app.laaSettingsEntry.tap()
        let card = app.descendants(matching: .any)["laa.tabbar.card"]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        let header = app.descendants(matching: .any)["laa.tabbar.card.header"]
        XCTAssertTrue(header.waitForExistence(timeout: 5))
        XCTAssertTrue(header.label.contains("Administration"), "Sheet header: \(header.label)")
        XCTAssertFalse(header.label.contains("Hortensia"))
        for row in ["mac", "mode", "theme", "notifications", "settings"] {
            XCTAssertTrue(card.descendants(matching: .any).matching(identifier: "laa.tabbar.\(row)").firstMatch.exists,
                          "Missing settings sheet row: \(row)\n\(card.debugDescription)")
        }
        XCTAssertTrue(app.buttons["laa.tabbar.close"].isHittable)
        XCTAssertFalse(app.laaSettingsEntry.exists)
        assertDestinationButtonsHidden(app)
        attachScreen(app, named: "settings-sheet-open")

        // A system sheet dismisses by dragging it down; the selected tab stays Chat.
        let top = header.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        top.press(forDuration: 0.05, thenDragTo: top.withOffset(CGVector(dx: 0, dy: 400)))
        XCTAssertTrue(card.waitForNonExistence(timeout: 10), "Swiping the sheet down dismisses it")
        assertTabs(app, selected: "Chat")
    }

    func testExpandedCardHidesRootToolbarFromAccessibility() {
        let app = launch(tab: "studio")
        let drive = app.buttons["studio.drive"]
        XCTAssertTrue(drive.waitForExistence(timeout: 10))
        drive.tap()
        let layout = app.buttons["laa.drive.layout"]
        XCTAssertTrue(layout.waitForExistence(timeout: 10))
        XCTAssertTrue(layout.isHittable, "Drive layout is a visible root toolbar action before opening the sheet")

        let icon = app.laaSettingsEntry
        XCTAssertTrue(icon.isHittable)
        icon.tap()
        let card = app.descendants(matching: .any)["laa.tabbar.card"]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        attachScreen(app, named: "drive-settings-sheet")
        let inTree = layout.exists
        let hittable = inTree && layout.isHittable
        // XCTest cannot traverse VoiceOver focus. Require the background action
        // to be absent from its accessibility snapshot, not merely covered.
        XCTAssertFalse(inTree, "Drive layout leaked behind the sheet (hittable: \(hittable))\n\(app.debugDescription)")

        app.buttons["laa.tabbar.close"].tap()
        XCTAssertTrue(card.waitForNonExistence(timeout: 10))
        XCTAssertTrue(layout.waitForExistence(timeout: 10))
        XCTAssertTrue(layout.isHittable)
    }

    func testFirstLoginFootActionsClearCollapsedBar() {
        let app = launch(["-LAA_UI_TEST_FORCE_LOGIN", "-LAA_UI_TEST_FIRST_LOGIN"])
        let icon = app.laaSettingsEntry
        XCTAssertTrue(icon.waitForExistence(timeout: 10))
        XCTAssertTrue(icon.isHittable)
        XCTAssertTrue(icon.label.contains("Settings"))
        let bar = app.tabBars.firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 10))
        let tab = app.laaTab("Chat")
        XCTAssertTrue(tab.isHittable)
        let barTop = bar.frame.minY
        XCTAssertLessThanOrEqual(icon.frame.maxY, barTop, "Profile entry sits in the header above the tab bar")
        let setup = app.buttons["login.connection-setup"]
        XCTAssertTrue(setup.waitForExistence(timeout: 10))
        attachScreen(app, named: "first-login-tab-clearance")
        for action in [app.buttons["login.connect"], setup] {
            XCTAssertTrue(action.exists)
            // On a small screen (iPhone SE) the login page scrolls: bring the whole action above the bar (a
            // partly clipped button is already hittable), then require it to rest there, never under the bar.
            for _ in 0..<3 where !action.isHittable || action.frame.maxY > barTop { app.scrollViews.firstMatch.swipeUp() }
            XCTAssertTrue(action.isHittable, "\(action.identifier) cannot be reached above the tab bar")
            XCTAssertLessThanOrEqual(action.frame.maxY, barTop,
                                     "\(action.identifier) overlaps the native tab bar\n\(app.debugDescription)")
        }
        XCTAssertTrue(setup.isHittable)
    }

    /// At accessibility text sizes the sheet's rows scroll; the Settings entry stays below them, on screen.
    func testSettingsEntryStaysReachableAtLargeText() {
        for size in ["UICTContentSizeCategoryAccessibilityXL", "UICTContentSizeCategoryAccessibilityXXXL"] {
            let app = launch(["-LAA_UI_TEST_CHATS", "-UIPreferredContentSizeCategoryName", size])
            let icon = app.laaSettingsEntry
            XCTAssertTrue(icon.waitForExistence(timeout: 10), size)
            icon.tap()
            let card = app.descendants(matching: .any)["laa.tabbar.card"]
            XCTAssertTrue(card.waitForExistence(timeout: 10), size)
            let entry = app.buttons["laa.tabbar.settings"]
            XCTAssertTrue(entry.waitForExistence(timeout: 10), size)
            attachScreen(app, named: "card-\(size)")
            XCTAssertTrue(entry.isHittable, "Settings is under the fold at \(size)\n\(card.debugDescription)")
            XCTAssertTrue(card.frame.contains(CGPoint(x: entry.frame.midX, y: entry.frame.maxY - 1)), size)
            XCTAssertTrue(app.buttons["laa.tabbar.close"].isHittable, size)
            app.terminate()
        }
    }

    func testCloseButtonCollapsesWithoutChangingSelection() {
        let app = launch(tab: "work")
        assertTabs(app, selected: "Work")
        app.laaSettingsEntry.tap()
        let close = app.buttons["laa.tabbar.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        XCTAssertTrue(close.isHittable)
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["laa.tabbar.card"].exists)
        assertTabs(app, selected: "Work")
    }

    func testSettingsRowOpensSheet() {
        let app = launch(["-LAA_UI_TEST_CHATS"])
        app.openLAASettings()
        XCTAssertTrue(app.buttons["settings.chat"].waitForExistence(timeout: 10))
        let done = app.buttons["laa.settings.done"]
        XCTAssertTrue(done.isHittable)
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["laa.tabbar.card"].exists)
        assertTabs(app, selected: "Chat")
    }

    func testConversationHidesBarAndBackRestoresIt() {
        // Deliver the seeded resume URL from the debug widget fixture; no Hermes or Bridge request is needed.
        let link = "conduit://widget/v1/resume?dashboard=8d516b21-6b3c-4f5a-a0d6-6f6e8b73a901&profile=work&kind=dashboard&scope=work&session=widget-ui-test-session&unverified=false"
        let app = launch(["-CONDUIT_UI_TEST_PROFILES", "work,staging",
                          "-CONDUIT_UI_TEST_WIDGET_URL", link, "-CONDUIT_UI_TEST_WIDGET_DELIVERY", "warm"])
        assertTabs(app, selected: "Chat")
        let deliver = app.buttons["widgetUITestDeliverURL"]
        XCTAssertTrue(deliver.waitForExistence(timeout: 10))
        deliver.tap()
        let composer = app.textViews["composer.field"]
        XCTAssertTrue(composer.waitForExistence(timeout: 30))
        XCTAssertTrue(app.laaSettingsEntry.waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.tabBars.firstMatch.waitForNonExistence(timeout: 10))
        assertDestinationButtonsHidden(app)
        let back = app.navigationBars.buttons["BackButton"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 10))
        XCTAssertTrue(back.isHittable)
        back.tap()
        XCTAssertTrue(composer.waitForNonExistence(timeout: 10))
        assertTabs(app, selected: "Chat")
    }
}
#endif
