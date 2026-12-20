#if LAA_BUILD
import XCTest

/// Deterministic single-row Dots1/Dots2 and build-environment status strip checks
/// for both iPhone and Mac Catalyst using the isolated work-ui-fixture Bridge and
/// DEBUG-only `-laa-work-dots-fixture` / `-laa-work-build-env-fixture`.
final class LAAWorkDotsUITests: XCTestCase {
    private func launchSessions(fixture: String, buildEnvFixture: String? = nil) throws -> XCUIApplication {
        guard (try? LabUI.data(LabUI.origin("work-control", legacyPort: 19585), "/reset")) != nil else {
            throw XCTSkip("Start scripts/laa/work-ui-fixture.mjs")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        var args = [
            "-laa-tab", "work",
            "-laa-mac-section", "work",
            "-laa-work-section", "sessions",
            "-LAA_UI_TEST_ISOLATED_BRIDGE",
            "-LAA_UI_TEST_PAIR_CODE", "TEST-TEST",
            "-laa-work-dots-fixture", fixture,
            "-AppleLanguages", "(ja)",
            "-AppleLocale", "ja_JP",
        ]
        if let buildEnvFixture {
            args += ["-laa-work-build-env-fixture", buildEnvFixture]
        }
        app.launchArguments = args
        app.launchEnvironment["LAA_BRIDGE_DEFAULT_ADDRESS"] = LabUI.origin("work", legacyPort: 19584)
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
        XCTAssertTrue(xcc.waitForExistence(timeout: 5))
        let xccValue = String(describing: xcc.value ?? "")
        XCTAssertTrue(xccValue.contains("Unavailable"))
        XCTAssertFalse(xccValue.contains("Idle"))
        xcc.tap()
        let buildDetail = app.descendants(matching: .any)["work.sessions.buildEnv.detail"].firstMatch
        XCTAssertTrue(buildDetail.waitForExistence(timeout: 10))
    }
}
#endif
