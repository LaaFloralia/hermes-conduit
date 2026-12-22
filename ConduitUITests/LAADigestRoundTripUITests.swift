#if LAA_BUILD
import XCTest

/// Fixture-backed UI test for the production reply digest card round trip.
final class LAADigestRoundTripUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    private let tailMarker = "TAILMARKER-7F3A"

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["CONDUIT_UITEST": "1", "LAA_BRIDGE_DEFAULT_ADDRESS": "http://127.0.0.1:1"]
        app.launchArguments = ["-AppleLanguages", "(en)", "-conduit.appLanguage", "en", "-conduit.themePreference", "light",
            "-CONDUIT_UI_TEST_CONNECTED_DASHBOARD", "https://chats-ui-test.invalid", "-LAA_UI_TEST_ISOLATED_BRIDGE",
            "-LAA_UI_TEST_CHATS", "-LAA_UI_TEST_REPLY_CARD", "-laa-tab", "chats"]
        app.launchInLab()
        return app
    }

    private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }

    private func tail(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", tailMarker)).firstMatch
    }

    private func assertNoCountOrTableLabel(_ app: XCUIApplication, _ state: String) {
        let bad = app.descendants(matching: .any).matching(NSPredicate(
            format: "label MATCHES %@ OR label == %@", "[0-9]+ items", "Table"))
        XCTAssertEqual(bad.count, 0, "unexpected count/Table label in \(state)")
    }

    private func waitForLabel(_ element: XCUIElement, _ label: String, timeout: TimeInterval = 10) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", label), object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    func testReplyCardFullSummaryRoundTrip() {
        let app = launch()
        let toggle = app.buttons["chat.digest.header.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 15), "digest header toggle")
        XCTAssertTrue(waitForLabel(toggle, "Full reply"), "initial label: \(toggle.label)")
        XCTAssertTrue(tail(app).waitForExistence(timeout: 10), "tail marker visible in full reply")
        assertNoCountOrTableLabel(app, "full")
        capture("digest-reply-full")

        toggle.tap()
        XCTAssertTrue(waitForLabel(toggle, "Reply summary"), "summary label: \(toggle.label)")
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: tail(app))
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 10), .completed, "tail marker hidden in summary")
        assertNoCountOrTableLabel(app, "summary")
        capture("digest-reply-summary")

        toggle.tap()
        XCTAssertTrue(waitForLabel(toggle, "Full reply"), "restored label: \(toggle.label)")
        XCTAssertTrue(tail(app).waitForExistence(timeout: 10), "tail marker restored in full reply")
        assertNoCountOrTableLabel(app, "full-restored")
        capture("digest-reply-full-restored")
    }
}
#endif
