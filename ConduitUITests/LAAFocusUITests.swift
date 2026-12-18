#if LAA_BUILD
import XCTest

final class LAAFocusUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    private func launchFocus(extra: [String] = [], appearance: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["CONDUIT_UITEST"] = "1"
        #if targetEnvironment(macCatalyst)
        app.launchArguments += ["-laa-mac-section", "focus"]
        #else
        app.launchArguments += ["-laa-tab", "focus"]
        #endif
        app.launchArguments += ["-LAA_UI_TEST_ISOLATED_BRIDGE", "-LAA_UI_TEST_FOCUS_FIXTURE",
                                "-AppleLanguages", "(ja)", "-AppleLocale", "ja_JP"]
        if let appearance {
            app.launchArguments += ["-conduit.themePreference", appearance]
        }
        app.launchArguments += extra
        app.launchInLab()
        return app
    }

    private func attach(_ app: XCUIApplication, named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testFocusSectionsCrossTabJumpsAndNoDuplicatePlanControls() {
        let app = launchFocus(appearance: "light")
        defer { app.terminate() }

        XCTAssertTrue(app.staticTexts["laa.focus.title"].waitForExistence(timeout: 30))
        let goals = app.buttons["laa.focus.section.goals"]
        let align = app.buttons["laa.focus.section.alignment"]
        XCTAssertTrue(goals.waitForExistence(timeout: 10))
        XCTAssertTrue(align.exists)
        XCTAssertTrue(goals.isSelected)

        // Daily execution sections remain exclusively inside Plan.
        XCTAssertFalse(app.buttons["laa.today.section.schedule"].exists)
        XCTAssertFalse(app.buttons["laa.today.section.payments"].exists)
        XCTAssertFalse(app.buttons["laa.today.section.routine"].exists)
        attach(app, named: "focus-goals-light")

        // Switch to Align and verify the provenance jump to Plan > Routine.
        align.tap()
        XCTAssertTrue(align.isSelected)
        attach(app, named: "focus-align-light")

        let routineCategory = app.buttons["laa.today.alignment.category.routine"]
        XCTAssertTrue(routineCategory.waitForExistence(timeout: 10))
        routineCategory.tap()
        let jumpRoutine = app.buttons["laa.today.alignment.jump.routine"]
        XCTAssertTrue(jumpRoutine.waitForExistence(timeout: 10))
        jumpRoutine.tap()

        XCTAssertTrue(app.staticTexts["laa.today.title"].waitForExistence(timeout: 15))
        let routineSection = app.buttons["laa.today.section.routine"]
        XCTAssertTrue(routineSection.waitForExistence(timeout: 10))
        XCTAssertTrue(routineSection.isSelected)
        XCTAssertFalse(app.buttons["laa.today.section.goals"].exists)
        XCTAssertFalse(app.buttons["laa.today.section.alignment"].exists)

        // Return to Focus > Align and verify the provenance jump to Focus > Goals.
        #if targetEnvironment(macCatalyst)
        app.descendants(matching: .any).matching(identifier: "laa.mac.section.focus").firstMatch.tap()
        #else
        app.laaTab("Focus").tap()
        #endif
        XCTAssertTrue(app.staticTexts["laa.focus.title"].waitForExistence(timeout: 15))
        let alignAgain = app.buttons["laa.focus.section.alignment"]
        XCTAssertTrue(alignAgain.waitForExistence(timeout: 10))
        if !alignAgain.isSelected { alignAgain.tap() }
        let goalCategory = app.buttons["laa.today.alignment.category.goal"]
        XCTAssertTrue(goalCategory.waitForExistence(timeout: 10))
        goalCategory.tap()
        let jumpGoals = app.buttons["laa.today.alignment.jump.goals"]
        XCTAssertTrue(jumpGoals.waitForExistence(timeout: 10))
        jumpGoals.tap()
        XCTAssertTrue(app.buttons["laa.focus.section.goals"].isSelected)
    }

    func testFocusDarkAppearanceAndAccessibilityText() {
        let dark = launchFocus(appearance: "dark")
        XCTAssertTrue(dark.staticTexts["laa.focus.title"].waitForExistence(timeout: 30))
        attach(dark, named: "focus-goals-dark")
        dark.buttons["laa.focus.section.alignment"].tap()
        XCTAssertTrue(dark.buttons["laa.focus.section.alignment"].isSelected)
        attach(dark, named: "focus-align-dark")
        dark.terminate()

        #if !targetEnvironment(macCatalyst)
        let large = launchFocus(
            extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"],
            appearance: "light"
        )
        XCTAssertTrue(large.staticTexts["laa.focus.title"].waitForExistence(timeout: 30))
        let goals = large.buttons["laa.focus.section.goals"]
        let align = large.buttons["laa.focus.section.alignment"]
        XCTAssertTrue(goals.waitForExistence(timeout: 10))
        XCTAssertTrue(align.exists)
        XCTAssertTrue(goals.isHittable)
        XCTAssertTrue(align.isHittable)
        attach(large, named: "focus-goals-axl-light")
        large.terminate()
        #endif
    }
}
#endif
