#if LAA_BUILD
import XCTest

/// Offline UI captures for the Iris Sessions UX: Veritas header cell, compute
/// cell, both detail sheets, Session rows and the inspection card. Runs
/// strictly isolated with in-memory credentials against loopback port 1 and a
/// DEBUG-only `-laa-work-reviewer-fixture <name>` (never production auth).
final class LAAWorkSessionsUXCaptureUITests: XCTestCase {
    private func launchSessions(fixture: String, theme: String = "light", extra: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        var args = [
            "-laa-tab", "work",
            "-laa-work-section", "sessions",
            "-LAA_UI_TEST_ISOLATED_BRIDGE",
            "-LAA_UI_TEST_BRIDGE_OFFLINE",
            "-laa-work-reviewer-fixture", fixture,
            "-conduit.themePreference", theme,
            "-AppleLanguages", "(ja)",
            "-AppleLocale", "ja_JP",
        ]
        if fixture != "unknown" {
            args += ["-laa-work-dots-fixture", "dual-active", "-laa-work-build-env-fixture", "idle"]
        }
        args += extra
        app.launchArguments = args
        app.launchEnvironment["LAA_BRIDGE_DEFAULT_ADDRESS"] = "http://127.0.0.1:1"
        app.launchInLab()

        let sessionsSegment = app.buttons["work.section.sessions"].firstMatch
        if sessionsSegment.waitForExistence(timeout: 15) {
            sessionsSegment.tap()
        }
        return app
    }

    private func capture(_ app: XCUIApplication, _ stem: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "ux-\(stem)"
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func dismissSheet(_ app: XCUIApplication, detail: XCUIElement) {
        let close = app.buttons["Close"].firstMatch
        if close.waitForExistence(timeout: 2) { close.tap() }
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: detail)
        if XCTWaiter.wait(for: [gone], timeout: 4) != .completed, detail.exists {
            detail.swipeDown()
            _ = XCTWaiter.wait(for: [gone], timeout: 4)
        }
    }

    private func computeValue(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) -> String {
        let compute = app.buttons["work.sessions.compute"].firstMatch
        XCTAssertTrue(compute.waitForExistence(timeout: 20), file: file, line: line)
        return String(describing: compute.value ?? "")
    }

    private func hasText(_ app: XCUIApplication, containing text: String) -> Bool {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", text))
            .firstMatch
            .waitForExistence(timeout: 5)
    }

    // MARK: Failover

    func testFailoverLight() throws {
        try runFailover(theme: "light")
    }

    func testFailoverDark() throws {
        try runFailover(theme: "dark")
    }

    private func runFailover(theme: String) throws {
        let app = launchSessions(fixture: "failover", theme: theme)
        defer { app.terminate() }

        let reviewer = app.buttons["work.sessions.reviewer"].firstMatch
        let compute = app.buttons["work.sessions.compute"].firstMatch
        XCTAssertTrue(reviewer.waitForExistence(timeout: 20))
        XCTAssertTrue(compute.waitForExistence(timeout: 5))
        #if !targetEnvironment(macCatalyst)
        let swarms = app.buttons["work.sessions.pipeline.swarms"].firstMatch
        XCTAssertTrue(swarms.waitForExistence(timeout: 5))
        XCTAssertLessThan(abs(reviewer.frame.midX - swarms.frame.midX), 8,
                          "Veritas sits below Swarms in the same column")
        XCTAssertGreaterThan(reviewer.frame.minY, swarms.frame.midY)
        #endif
        XCTAssertGreaterThanOrEqual(reviewer.frame.height, 44)
        XCTAssertGreaterThanOrEqual(compute.frame.height, 44)
        capture(app, "failover-sessions-\(theme)")

        reviewer.tap()
        let veritas = app.descendants(matching: .any)["work.sessions.reviewer.detail"].firstMatch
        XCTAssertTrue(veritas.waitForExistence(timeout: 10))
        capture(app, "failover-veritas-sheet-\(theme)")
        dismissSheet(app, detail: veritas)

        compute.tap()
        let google = app.descendants(matching: .any)["work.sessions.compute.detail"].firstMatch
        XCTAssertTrue(google.waitForExistence(timeout: 10))
        capture(app, "failover-google-sheet-\(theme)")
    }

    // MARK: Attention

    func testAttentionLight() throws {
        try runAttention(theme: "light")
    }

    func testAttentionDark() throws {
        try runAttention(theme: "dark")
    }

    private func runAttention(theme: String) throws {
        let app = launchSessions(fixture: "attention", theme: theme)
        defer { app.terminate() }

        let reviewer = app.buttons["work.sessions.reviewer"].firstMatch
        XCTAssertTrue(reviewer.waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["work.sessions.compute"].firstMatch.waitForExistence(timeout: 5))
        capture(app, "attention-sessions-\(theme)")

        reviewer.tap()
        let veritas = app.descendants(matching: .any)["work.sessions.reviewer.detail"].firstMatch
        XCTAssertTrue(veritas.waitForExistence(timeout: 10))
        capture(app, "attention-veritas-sheet-\(theme)")

        let openSession = app.buttons["work.sessions.reviewer.openSession.ses_fixture_s18"].firstMatch
        XCTAssertTrue(openSession.waitForExistence(timeout: 5), "review jump button for S18 must exist")
        openSession.tap()
        let dismissed = NSPredicate(format: "exists == false")
        expectation(for: dismissed, evaluatedWith: veritas)
        waitForExpectations(timeout: 5)
        let card = app.descendants(matching: .any)["work.session.ses_fixture_s18.reviewerCard"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        let toggle = app.buttons["work.session.ses_fixture_s18.reviewerCard.toggle"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertTrue(toggle.isHittable, "reviewer inspection card header must stay visible and hittable below nav bar")
        XCTAssertTrue(hasText(app, containing: "iPhone（TestFlight）"), "translated surface label must be visible")
        capture(app, "attention-detail-\(theme)")
    }

    // MARK: Priority / Limited / Unknown / After 12/28

    func testPriorityLimitedUnknownAfter1228Light() throws {
        // Priority: Ultra 1 in use, Web Now.
        do {
            let app = launchSessions(fixture: "priority", theme: "light")
            defer { app.terminate() }
            let value = computeValue(app)
            XCTAssertTrue(value.contains("Ultra 1"), "unexpected compute value: \(value)")
            XCTAssertTrue(value.contains("実行中"), "unexpected compute value: \(value)")
            capture(app, "priority-sessions-light")

            app.buttons["work.sessions.compute"].firstMatch.tap()
            let sheet = app.descendants(matching: .any)["work.sessions.compute.detail"].firstMatch
            XCTAssertTrue(sheet.waitForExistence(timeout: 10))
            XCTAssertTrue(app.staticTexts["Ultra 1"].firstMatch.waitForExistence(timeout: 5))
            XCTAssertTrue(hasText(app, containing: "WebGemini、稼働中"), "priority WebGemini should read as running")
            capture(app, "priority-google-sheet-light")
        }

        // Limited: all Google seats exhausted, Web limited.
        do {
            let app = launchSessions(fixture: "limited", theme: "light")
            defer { app.terminate() }
            let value = computeValue(app)
            XCTAssertTrue(value.contains("使えるGoogleの枠がありません"), "unexpected compute value: \(value)")
            XCTAssertTrue(value.contains("上限に達しています"), "unexpected compute value: \(value)")
            capture(app, "limited-sessions-light")

            app.buttons["work.sessions.compute"].firstMatch.tap()
            let sheet = app.descendants(matching: .any)["work.sessions.compute.detail"].firstMatch
            XCTAssertTrue(sheet.waitForExistence(timeout: 10))
            XCTAssertTrue(app.staticTexts["Ultra 1"].firstMatch.waitForExistence(timeout: 5))
            XCTAssertTrue(hasText(app, containing: "Limited"), "limited seats should read Limited")
            capture(app, "limited-google-sheet-light")
        }

        // Unknown: no compute data, every value is unconfirmed.
        do {
            let app = launchSessions(fixture: "unknown", theme: "light")
            defer { app.terminate() }
            let value = computeValue(app)
            XCTAssertTrue(value.contains("未確認"), "unexpected compute value: \(value)")
            XCTAssertFalse(value.contains("0%"), "unknown must never show 0%: \(value)")
            capture(app, "unknown-sessions-light")
        }

        // After 12/28: Ultra 1 is no longer eligible and must not appear.
        do {
            let app = launchSessions(fixture: "after-1228", theme: "light")
            defer { app.terminate() }
            let value = computeValue(app)
            XCTAssertTrue(value.contains("Ultra 2"), "unexpected compute value: \(value)")
            XCTAssertFalse(value.contains("Ultra 1"), "Ultra 1 must not appear after 12/28: \(value)")
            XCTAssertFalse(value.contains("U1"), "U1 must not appear after 12/28: \(value)")
            capture(app, "after1228-sessions-light")
        }
    }

    // MARK: Accessibility sizes

    func testFailoverAccessibilityLight() throws {
        let app = launchSessions(
            fixture: "failover",
            theme: "light",
            extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        )
        defer { app.terminate() }

        let reviewer = app.buttons["work.sessions.reviewer"].firstMatch
        let compute = app.buttons["work.sessions.compute"].firstMatch
        XCTAssertTrue(reviewer.waitForExistence(timeout: 20))
        XCTAssertTrue(compute.waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(compute.frame.maxY, reviewer.frame.minY + 1,
                                 "large text lists 02 Router above 04 Veritas")
        capture(app, "failover-ax-sessions-light")

        reviewer.tap()
        let veritas = app.descendants(matching: .any)["work.sessions.reviewer.detail"].firstMatch
        XCTAssertTrue(veritas.waitForExistence(timeout: 10))
        capture(app, "failover-ax-veritas-sheet-light")
        dismissSheet(app, detail: veritas)

        compute.tap()
        let google = app.descendants(matching: .any)["work.sessions.compute.detail"].firstMatch
        XCTAssertTrue(google.waitForExistence(timeout: 10))
        capture(app, "failover-ax-google-sheet-light")
    }
}
#endif
