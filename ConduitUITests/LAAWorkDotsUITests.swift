#if LAA_BUILD
import XCTest

/// Deterministic single-row Dots1/Dots2 and build-environment status strip checks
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

    func testDualActiveShowsBothSeatsInOneRowAndOpensDetailSheet() throws {
        let app = try launchSessions(fixture: "dual-active", buildEnvFixture: "parallel-running")
        defer { app.terminate() }

        let pro = app.buttons["work.sessions.dots.pro"].firstMatch
        let plus = app.buttons["work.sessions.dots.plus"].firstMatch
        XCTAssertTrue(pro.waitForExistence(timeout: 20))
        XCTAssertTrue(plus.waitForExistence(timeout: 5))

        // Both seats sit side-by-side in ONE compact row (same vertical centerline).
        XCTAssertLessThan(abs(pro.frame.midY - plus.frame.midY), 6, "Dots1 and Dots2 must share a single row")
        XCTAssertLessThan(pro.frame.maxX, plus.frame.maxX)

        XCTAssertTrue(pro.label.contains("Dots1"), "unexpected Pro label: \(pro.label)")
        XCTAssertTrue(plus.label.contains("Dots2"), "unexpected Plus label: \(plus.label)")

        let proValue = String(describing: pro.value ?? "")
        let plusValue = String(describing: plus.value ?? "")
        XCTAssertTrue(proValue.contains("Running"), "unexpected Pro value: \(proValue)")
        XCTAssertTrue(proValue.contains("Ada"), "unexpected Pro value: \(proValue)")
        XCTAssertTrue(plusValue.contains("Running"), "unexpected Plus value: \(plusValue)")
        XCTAssertTrue(plusValue.contains("Adviser"), "unexpected Plus value: \(plusValue)")

        // Freed second row renders Xcode Cloud and Grok VM side-by-side directly below Dots.
        let xcc = app.buttons["work.sessions.buildEnv.xcodeCloud"].firstMatch
        let grok = app.buttons["work.sessions.buildEnv.grokMacVm"].firstMatch
        XCTAssertTrue(xcc.waitForExistence(timeout: 5))
        XCTAssertTrue(grok.waitForExistence(timeout: 5))
        XCTAssertLessThan(abs(xcc.frame.midY - grok.frame.midY), 6, "Build lanes must share a single row")
        XCTAssertGreaterThan(xcc.frame.minY, pro.frame.midY, "Build lanes must sit below Dots strip")
        XCTAssertTrue(String(describing: xcc.value ?? "").contains("Running"))
        XCTAssertTrue(String(describing: grok.value ?? "").contains("Running"))

        pro.tap()
        let detail = app.descendants(matching: .any)["work.sessions.dots.detail"].firstMatch
        XCTAssertTrue(detail.waitForExistence(timeout: 10))
        let openSession = app.buttons["work.sessions.dots.openSession.ses_1111111111111111"].firstMatch
        XCTAssertTrue(openSession.waitForExistence(timeout: 5), "Dots detail sheet must expose verified session navigation")
    }

    func testMixedAndUnavailableStatesNeverLabelSeatsIdleAndBuildEnvDetailOpens() throws {
        let app = try launchSessions(fixture: "mixed-states", buildEnvFixture: "unavailable")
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

        let xcc = app.buttons["work.sessions.buildEnv.xcodeCloud"].firstMatch
        let grok = app.buttons["work.sessions.buildEnv.grokMacVm"].firstMatch
        XCTAssertTrue(xcc.waitForExistence(timeout: 5))
        XCTAssertTrue(grok.waitForExistence(timeout: 5))
        XCTAssertLessThan(abs(xcc.frame.midY - grok.frame.midY), 6, "Build lanes must share a single row")
        let xccValue = String(describing: xcc.value ?? "")
        let grokValue = String(describing: grok.value ?? "")
        XCTAssertTrue(xccValue.contains("Unavailable"))
        XCTAssertFalse(xccValue.contains("Idle"))
        XCTAssertTrue(grokValue.contains("Capped"))
        XCTAssertFalse(grokValue.contains("Idle"))
        xcc.tap()
        let buildDetail = app.descendants(matching: .any)["work.sessions.buildEnv.detail"].firstMatch
        XCTAssertTrue(buildDetail.waitForExistence(timeout: 10))
    }

    func testDotsUnavailableFixtureRendersUnavailableAndOpensDetailSheet() throws {
        let app = try launchSessions(fixture: "unavailable", buildEnvFixture: "idle")
        defer { app.terminate() }

        let pro = app.buttons["work.sessions.dots.pro"].firstMatch
        let plus = app.buttons["work.sessions.dots.plus"].firstMatch
        XCTAssertTrue(pro.waitForExistence(timeout: 20))
        XCTAssertTrue(plus.waitForExistence(timeout: 5))
        XCTAssertLessThan(abs(pro.frame.midY - plus.frame.midY), 6, "Dots1 and Dots2 must share a single row")

        let proValue = String(describing: pro.value ?? "")
        let plusValue = String(describing: plus.value ?? "")
        XCTAssertTrue(proValue.contains("Unavailable"), "unexpected Pro value: \(proValue)")
        XCTAssertFalse(proValue.contains("Idle"))
        XCTAssertTrue(plusValue.contains("Busy"), "unexpected Plus value: \(plusValue)")
        XCTAssertFalse(plusValue.contains("Idle"))

        let xcc = app.buttons["work.sessions.buildEnv.xcodeCloud"].firstMatch
        let grok = app.buttons["work.sessions.buildEnv.grokMacVm"].firstMatch
        XCTAssertTrue(xcc.waitForExistence(timeout: 5))
        XCTAssertTrue(grok.waitForExistence(timeout: 5))
        XCTAssertTrue(String(describing: xcc.value ?? "").contains("Idle"))
        XCTAssertTrue(String(describing: grok.value ?? "").contains("Idle"))

        pro.tap()
        let detail = app.descendants(matching: .any)["work.sessions.dots.detail"].firstMatch
        XCTAssertTrue(detail.waitForExistence(timeout: 10))
    }
}
#endif
