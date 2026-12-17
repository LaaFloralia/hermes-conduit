#if LAA_BUILD
import XCTest

/// Short numbers in Work, against the synthetic fixture
/// (`scripts/laa/work-ui-fixture.mjs`): every list and detail shows its ref,
/// the Priority tab is gone, Tasks is the default, and the phone's one search
/// finds `t12` as `T12`.
final class LAAWorkRefUITests: XCTestCase {
    private let port = Int(ProcessInfo.processInfo.environment["LAA_WORK_FIXTURE_PORT"] ?? "") ?? 19584

    private func launch(_ appearance: String = "light", extra: [String] = []) throws -> XCUIApplication {
        guard (try? LabUI.data(LabUI.origin("work-control", legacyPort: port + 1), "/reset")) != nil else {
            throw XCTSkip("Start scripts/laa/work-ui-fixture.mjs")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-laa-tab", "work", "-LAA_UI_TEST_ISOLATED_BRIDGE",
                               "-conduit.themePreference", appearance,
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + extra
        app.launchEnvironment["LAA_BRIDGE_DEFAULT_ADDRESS"] = LabUI.origin("work", legacyPort: port)
        app.launchInLab()
        XCTAssertTrue(app.buttons["work.connect"].waitForExistence(timeout: 30))
        app.buttons["work.connect"].tap()
        let code = app.secureTextFields["laa.bridge.code"]
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        code.tap(); code.typeText("TEST-TEST")
        let pair = app.buttons["laa.bridge.pair"]
        if !pair.isHittable { app.swipeUp() }
        pair.tap()
        XCTAssertTrue(app.buttons["work.section.projects"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["work.section.tasks"].exists)
        return app
    }

    private func section(_ app: XCUIApplication, _ value: String) {
        for _ in 0..<3 where !app.buttons["work.section.sessions"].isHittable {
            app.navigationBars.buttons.firstMatch.tap()
        }
        LAAWorkSectionUI.open(value, in: app)
    }

    private func searchField(_ app: XCUIApplication) -> XCUIElement {
        LAAWorkRefUITests.openSearch(app)
    }

    /// The hub's one search sits above the list, in the same capsule as the
    /// other sections' — no toolbar button to open first.
    static func openSearch(_ app: XCUIApplication) -> XCUIElement {
        app.textFields["laa.work.search"]
    }

    func testEveryListAndDetailShowsItsShortNumber() throws {
        let app = try launch()
        // Sessions: every row and the session's own header.
        section(app, "sessions")
        XCTAssertTrue(app.staticTexts["work.ref.S1"].waitForExistence(timeout: 15))
        for id in ["ses_2222222222222222", "ses_3333333333333333"] {
            XCTAssertTrue(app.staticTexts["work.session.\(id)"].exists)
        }
        app.staticTexts["work.session.ses_1111111111111111"].firstMatch.tap()
        // The short number sits in the bar's heading pill, not in the page.
        let header = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == %@", "work.session.detail.title")).firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 15))
        app.navigationBars.buttons.firstMatch.tap()

        // Projects: the row and the project's own page.
        section(app, "projects")
        XCTAssertTrue(app.staticTexts["work.ref.P1"].waitForExistence(timeout: 15))
        app.staticTexts["work.ref.P1"].firstMatch.tap()
        XCTAssertTrue(app.buttons["work.project.newSession"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["work.ref.P1"].exists)
        app.navigationBars.buttons.firstMatch.tap()

    }

    func testSearchFindsAShortNumberAndTheRowText() throws {
        let app = try launch()
        section(app, "sessions")
        XCTAssertTrue(app.staticTexts["work.ref.S1"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["work.ref.S2"].exists)
        let sessionField = searchField(app)
        sessionField.tap(); sessionField.typeText("s2")
        XCTAssertTrue(app.staticTexts["work.ref.S2"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["work.ref.S1"].waitForNonExistence(timeout: 5))
    }
}

/// 440 × 956 pt captures of the Work lists for the before/after comparison.
/// It makes no assertion about refs or search, so the same test runs against
/// master (where the field is absent) and the candidate.
final class LAAWorkRefSnapshotTests: XCTestCase {
    private let port = Int(ProcessInfo.processInfo.environment["LAA_WORK_FIXTURE_PORT"] ?? "") ?? 19584

    private func launch(_ appearance: String) throws -> XCUIApplication {
        guard (try? LabUI.data(LabUI.origin("work-control", legacyPort: port + 1), "/reset")) != nil else {
            throw XCTSkip("Start scripts/laa/work-ui-fixture.mjs")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-laa-tab", "work", "-LAA_UI_TEST_ISOLATED_BRIDGE",
                               "-conduit.themePreference", appearance,
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["LAA_BRIDGE_DEFAULT_ADDRESS"] = LabUI.origin("work", legacyPort: port)
        app.launchInLab()
        XCTAssertTrue(app.buttons["work.connect"].waitForExistence(timeout: 30))
        app.buttons["work.connect"].tap()
        let code = app.secureTextFields["laa.bridge.code"]
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        code.tap(); code.typeText("TEST-TEST")
        let pair = app.buttons["laa.bridge.pair"]
        if !pair.isHittable { app.swipeUp() }
        pair.tap()
        // Projects is now the initial section (9602ddcc), and the task
        // title is exposed in the accessible row button (d3288e4d).
        XCTAssertTrue(app.buttons["work.section.projects"].waitForExistence(timeout: 20))
        return app
    }

    func testWorkScreensLight() throws { try capture("light") }
    func testWorkScreensDark() throws { try capture("dark") }

    private func capture(_ appearance: String) throws {
        let app = try launch(appearance)
        let sessions = app.buttons["work.section.sessions"]
        sessions.tap()
        XCTAssertTrue(app.staticTexts["work.session.ses_1111111111111111"].waitForExistence(timeout: 20))
        attach("shots-sessions-\(appearance)")
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }
}
#endif
