#if LAA_BUILD
import XCTest

/// Deterministic Dots1/Dots2 and build-lane checks behind pipeline stages 03 and 05
/// for both iPhone and Mac Catalyst using DEBUG-only `-laa-work-dots-fixture` /
/// `-laa-work-build-env-fixture` with strictly isolated in-memory credentials
/// (never production auth, real data, secrets, or Keychain writes on unsigned VMs).
final class LAAWorkDotsUITests: XCTestCase {
    private func launchSessions(fixture: String, buildEnvFixture: String? = nil) throws -> XCUIApplication {
        let workOrigin = LabUI.origin("work", legacyPort: 19584)
        let fixtureAvailable = (try? LabUI.data(LabUI.origin("work-control", legacyPort: 19585), "/reset")) != nil
        continueAfterFailure = false
        let app = XCUIApplication()
        var args = [
            "-laa-tab", "work",
            "-laa-mac-section", "work",
            "-laa-work-section", "sessions",
            "-LAA_UI_TEST_ISOLATED_BRIDGE",
            "-laa-work-dots-fixture", fixture,
            "-AppleLanguages", "(ja)",
            "-AppleLocale", "ja_JP",
        ]
        if let buildEnvFixture {
            args += ["-laa-work-build-env-fixture", buildEnvFixture]
        }
        if fixtureAvailable,
           let workOrigin,
           let port = URLComponents(string: workOrigin)?.port,
           port > 1024 {
            // Pair in-memory directly against the local synthetic work-ui-fixture Bridge.
            args += ["-LAA_UI_TEST_WORK_FIXTURE_PORT", String(port)]
            app.launchEnvironment["LAA_BRIDGE_DEFAULT_ADDRESS"] = workOrigin
        } else {
            // No fixture daemon running (e.g. standalone unsigned VM XCTest run):
            // stay strictly offline against loopback port 1 with in-memory credentials.
            args += ["-LAA_UI_TEST_BRIDGE_OFFLINE"]
            app.launchEnvironment["LAA_BRIDGE_DEFAULT_ADDRESS"] = "http://127.0.0.1:1"
        }
        app.launchArguments = args
        app.launchInLab()

        let sessionsSegment = app.buttons["work.section.sessions"].firstMatch
        if sessionsSegment.waitForExistence(timeout: 15) {
            sessionsSegment.tap()
        }
        return app
    }

    private func value(_ app: XCUIApplication, _ identifier: String) -> String {
        let element = app.descendants(matching: .any)[identifier].firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: 10), "\(identifier) must exist")
        return String(describing: element.value ?? "")
    }

    /// Opens a stage's sheet and waits for its content.
    private func open(_ app: XCUIApplication, stage: String, detail identifier: String) -> XCUIElement {
        let button = app.buttons["work.sessions.pipeline.\(stage)"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 20))
        XCTAssertGreaterThanOrEqual(button.frame.height, 44)
        button.tap()
        let detail = app.descendants(matching: .any)[identifier].firstMatch
        XCTAssertTrue(detail.waitForExistence(timeout: 10))
        return detail
    }

    private func openSwarms(_ app: XCUIApplication) -> XCUIElement {
        let detail = open(app, stage: "swarms", detail: "work.sessions.dots.detail")
        XCTAssertTrue(app.descendants(matching: .any)["work.sessions.compute.live.colab"].firstMatch.isHittable,
                      "the live block must be visible without scrolling")
        return detail
    }

    private func openRelease(_ app: XCUIApplication) -> XCUIElement {
        open(app, stage: "release", detail: "work.sessions.buildEnv.detail")
    }

    private func close(_ app: XCUIApplication, _ detail: XCUIElement) {
        app.buttons["Close"].firstMatch.tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: detail)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 5), .completed)
    }

    func testDualActiveStagesOpenSheetsWithBothSeatsAndLanes() throws {
        let app = try launchSessions(fixture: "dual-active", buildEnvFixture: "parallel-running")
        defer { app.terminate() }

        let lanes = openRelease(app)
        XCTAssertTrue(value(app, "work.sessions.buildEnv.xcodeCloud").contains("Running"))
        XCTAssertTrue(value(app, "work.sessions.buildEnv.grokMacVm").contains("Running"))
        close(app, lanes)

        _ = openSwarms(app)
        let pro = value(app, "work.sessions.dots.pro")
        XCTAssertTrue(pro.contains("Running"), "unexpected Pro value: \(pro)")
        XCTAssertTrue(pro.contains("Ada"), "unexpected Pro value: \(pro)")
        let plus = value(app, "work.sessions.dots.plus")
        XCTAssertTrue(plus.contains("Running"), "unexpected Plus value: \(plus)")
        XCTAssertTrue(plus.contains("Adviser"), "unexpected Plus value: \(plus)")
        let openSession = app.buttons["work.sessions.dots.openSession.ses_1111111111111111"].firstMatch
        XCTAssertTrue(openSession.waitForExistence(timeout: 5), "Dots detail sheet must expose verified session navigation")
    }

    func testMixedAndUnavailableStatesNeverReadAsIdle() throws {
        let app = try launchSessions(fixture: "mixed-states", buildEnvFixture: "unavailable")
        defer { app.terminate() }

        let lanes = openRelease(app)
        let xcc = value(app, "work.sessions.buildEnv.xcodeCloud")
        XCTAssertTrue(xcc.contains("Unavailable"), "unexpected Xcode Cloud value: \(xcc)")
        XCTAssertFalse(xcc.contains("Idle"))
        let grok = value(app, "work.sessions.buildEnv.grokMacVm")
        XCTAssertTrue(grok.contains("Capped"), "unexpected Grok value: \(grok)")
        XCTAssertFalse(grok.contains("Idle"))
        close(app, lanes)

        _ = openSwarms(app)
        let pro = value(app, "work.sessions.dots.pro")
        XCTAssertTrue(pro.contains("Unconfirmed"), "unexpected Pro value: \(pro)")
        XCTAssertFalse(pro.contains("Idle"))
        XCTAssertFalse(pro.lowercased().contains("gmail"))
        let plus = value(app, "work.sessions.dots.plus")
        XCTAssertTrue(plus.contains("Stale"), "unexpected Plus value: \(plus)")
        XCTAssertFalse(plus.contains("Idle"))
    }

    func testUnavailableDotsAndIdleLanes() throws {
        let app = try launchSessions(fixture: "unavailable", buildEnvFixture: "idle")
        defer { app.terminate() }

        let lanes = openRelease(app)
        XCTAssertTrue(value(app, "work.sessions.buildEnv.xcodeCloud").contains("Idle"))
        XCTAssertTrue(value(app, "work.sessions.buildEnv.grokMacVm").contains("Idle"))
        close(app, lanes)

        _ = openSwarms(app)
        let pro = value(app, "work.sessions.dots.pro")
        XCTAssertTrue(pro.contains("Unavailable"), "unexpected Pro value: \(pro)")
        XCTAssertFalse(pro.contains("Idle"))
        let plus = value(app, "work.sessions.dots.plus")
        XCTAssertTrue(plus.contains("Busy"), "unexpected Plus value: \(plus)")
        XCTAssertFalse(plus.contains("Idle"))
    }
}
#endif
