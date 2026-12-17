#if LAA_BUILD
import XCTest

/// Deterministic two-seat Dots status area checks for both iPhone and Mac Catalyst
/// using the isolated work-ui-fixture Bridge and DEBUG-only `-laa-work-dots-fixture`.
final class LAAWorkDotsUITests: XCTestCase {
    private func launchSessions(fixture: String) throws -> XCUIApplication {
        guard (try? LabUI.data(LabUI.origin("work-control", legacyPort: 19585), "/reset")) != nil else {
            throw XCTSkip("Start scripts/laa/work-ui-fixture.mjs")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "-laa-tab", "work",
            "-laa-mac-section", "work",
            "-laa-work-section", "sessions",
            "-LAA_UI_TEST_ISOLATED_BRIDGE",
            "-LAA_UI_TEST_PAIR_CODE", "TEST-TEST",
            "-laa-work-dots-fixture", fixture,
            "-AppleLanguages", "(ja)",
            "-AppleLocale", "ja_JP",
        ]
        app.launchEnvironment["LAA_BRIDGE_DEFAULT_ADDRESS"] = LabUI.origin("work", legacyPort: 19584)
        app.launchInLab()

        let sessionsSegment = app.buttons["work.section.sessions"].firstMatch
        if sessionsSegment.waitForExistence(timeout: 15) {
            sessionsSegment.tap()
        }
        return app
    }

    func testDualActiveShowsBothSeatsAndAttributionAndOpensDetailSheet() throws {
        let app = try launchSessions(fixture: "dual-active")
        defer { app.terminate() }

        let pro = app.buttons["work.sessions.dots.pro"].firstMatch
        let plus = app.buttons["work.sessions.dots.plus"].firstMatch
        XCTAssertTrue(pro.waitForExistence(timeout: 20))
        XCTAssertTrue(plus.waitForExistence(timeout: 5))

        let proValue = String(describing: pro.value ?? "")
        let plusValue = String(describing: plus.value ?? "")
        XCTAssertTrue(proValue.contains("Running"), "unexpected Pro value: \(proValue)")
        XCTAssertTrue(proValue.contains("Ada"), "unexpected Pro value: \(proValue)")
        XCTAssertTrue(plusValue.contains("Running"), "unexpected Plus value: \(plusValue)")
        XCTAssertTrue(plusValue.contains("Adviser"), "unexpected Plus value: \(plusValue)")

        pro.tap()
        let detail = app.descendants(matching: .any)["work.sessions.dots.detail"].firstMatch
        XCTAssertTrue(detail.waitForExistence(timeout: 10))
    }

    func testMixedAndUnavailableStatesNeverLabelSeatsIdle() throws {
        let app = try launchSessions(fixture: "mixed-states")
        defer { app.terminate() }

        let pro = app.buttons["work.sessions.dots.pro"].firstMatch
        let plus = app.buttons["work.sessions.dots.plus"].firstMatch
        XCTAssertTrue(pro.waitForExistence(timeout: 20))
        XCTAssertTrue(plus.waitForExistence(timeout: 5))

        let proValue = String(describing: pro.value ?? "")
        let plusValue = String(describing: plus.value ?? "")
        XCTAssertTrue(proValue.contains("Unconfirmed"))
        XCTAssertFalse(proValue.contains("Idle"))
        XCTAssertFalse(proValue.lowercased().contains("gmail"))
        XCTAssertTrue(plusValue.contains("Stale"))
        XCTAssertFalse(plusValue.contains("Idle"))
    }
}
#endif
