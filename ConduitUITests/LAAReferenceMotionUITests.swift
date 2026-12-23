#if LAA_BUILD
import XCTest

/// The reference motions of 2026-12-22 under a finger. A screen recording of the same run is compared with the
/// references frame by frame; the stills are the resting states.
final class LAAReferenceMotionUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = true }

    func testParcelPeelsBackAndTearsOpen() {
        let app = launch("parcel")
        let parcel = app.buttons["laa.parcel.enter"]
        XCTAssertTrue(parcel.waitForExistence(timeout: 20))
        pause(3.4) // The strip's own hint.
        still(app, "parcel-0-closed")
        // A short pull is put back.
        let left = app.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.53))
        left.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.20, dy: 0.60)),
                   withVelocity: 120, thenHoldForDuration: 0.4)
        pause(0.6)
        XCTAssertTrue(parcel.exists)
        // A long one tears it off.
        left.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.36)),
                   withVelocity: 260, thenHoldForDuration: 0.5)
        XCTAssertTrue(parcel.waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["laa.reference.parcel"].label, "open")
        still(app, "parcel-1-open")
    }

    func testParcelOpensOnATapAndStaysAwayUnderReduceMotion() {
        let app = launch("parcel")
        let parcel = app.buttons["laa.parcel.enter"]
        XCTAssertTrue(parcel.waitForExistence(timeout: 20))
        parcel.tap()
        XCTAssertTrue(parcel.waitForNonExistence(timeout: 5))
        app.terminate()
        let reduced = launch("parcel", "-LAA_FORCE_REDUCE_MOTION")
        XCTAssertTrue(reduced.staticTexts["laa.reference.title"].waitForExistence(timeout: 20))
        XCTAssertFalse(reduced.buttons["laa.parcel.enter"].exists)
    }

    func testPullToRefreshRunsOncePerPull() {
        let runs: [(String, [String])] = [("refresh", []), ("refresh-veritas", []), ("refresh", ["-LAA_FORCE_REDUCE_MOTION"])]
        for (surface, extra) in runs {
            let app = launch(surface, extra)
            let count = app.staticTexts["laa.reference.count"]
            XCTAssertTrue(count.waitForExistence(timeout: 20))
            let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
            top.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72)),
                      withVelocity: 420, thenHoldForDuration: 0.5)
            pause(0.9)
            still(app, "refresh-\(surface)-\(extra.isEmpty ? "motion" : "reduced")")
            let done = expectation(for: NSPredicate(format: "label == '1'"), evaluatedWith: count)
            wait(for: [done], timeout: 8)
            pause(1.2)
            XCTAssertEqual(count.label, "1")
            // The figure was really there: every phase once, and it came down onto the list.
            let trace = app.staticTexts["laa.reference.trace"].label.split(separator: "|").map(String.init)
            XCTAssertEqual(trace.first, "pulling>working>leaving>idle")
            XCTAssertGreaterThan(Int(trace.last ?? "") ?? 0, 110)
            app.terminate()
        }
    }

    func testCallConnectsOutOfTheDrawing() {
        for dark in [false, true] {
            let app = launch("call", dark ? ["-conduit.themePreference", "dark"] : [])
            XCTAssertTrue(app.staticTexts["laa.reference.call"].waitForExistence(timeout: 20))
            pause(3.8)
            still(app, "call-\(dark ? "dark" : "light")-0-connecting")
            app.buttons["laa.reference.answer"].tap()
            pause(1)
            still(app, "call-\(dark ? "dark" : "light")-1-connected")
            app.terminate()
        }
    }

    func testPlayerMovesItsSleeves() {
        let app = launch("player")
        let track = app.staticTexts["laa.reference.track"]
        XCTAssertTrue(track.waitForExistence(timeout: 20))
        pause(0.6)
        still(app, "player-0")
        let window = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
        window.press(forDuration: 0.03, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.45)),
                     withVelocity: 500, thenHoldForDuration: 0)
        pause(1)
        XCTAssertNotEqual(track.label, "0")
        still(app, "player-1-swiped")
        // The page still scrolls from the player, and that changes no track.
        let swiped = track.label, before = track.frame.minY
        window.press(forDuration: 0.03, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)),
                     withVelocity: 500, thenHoldForDuration: 0.2)
        pause(0.8)
        XCTAssertLessThan(track.frame.minY, before - 80)
        XCTAssertEqual(track.label, swiped)
    }

    func testTodayJoinAndTabIcons() {
        for reduced in [false, true] {
            let app = XCUIApplication()
            app.launchEnvironment["CONDUIT_UITEST"] = "1"
            app.launchArguments += ["-laa-tab", "today", "-LAA_UI_TEST_ISOLATED_BRIDGE", "-LAA_UI_TEST_TODAY_FIXTURE",
                                    "-conduit.themePreference", "light"] + (reduced ? ["-LAA_FORCE_REDUCE_MOTION"] : [])
            app.launchInLab()
            XCTAssertTrue(app.staticTexts["laa.today.title"].waitForExistence(timeout: 30))
            let name = reduced ? "reduced" : "motion"
            let day = app.buttons["laa.calendar.mode.day"]
            if day.waitForExistence(timeout: 8) { day.tap() }
            pause(1)
            XCTAssertTrue(app.descendants(matching: .any)["laa.today.liquidFocusHeader"].firstMatch.exists, "the sheets start apart")
            still(app, "today-\(name)-0-apart")
            let low = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
            low.press(forDuration: 0.03, thenDragTo: low.withOffset(CGVector(dx: 0, dy: -64)), withVelocity: 90, thenHoldForDuration: 0.6)
            low.press(forDuration: 0.03, thenDragTo: low.withOffset(CGVector(dx: 0, dy: -190)), withVelocity: 160, thenHoldForDuration: 0.4)
            pause(0.8)
            still(app, "today-\(name)-1-joined")
            for tab in ["Chat", "Work", "Focus", "Astrantia", "Plan"] where app.laaTab(tab).exists {
                app.laaTab(tab).tap()
                pause(0.9)
                still(app, "tab-\(name)-\(tab.lowercased())")
            }
            app.terminate()
        }
    }

    private func launch(_ surface: String, _ extra: String...) -> XCUIApplication { launch(surface, extra) }

    private func launch(_ surface: String, _ extra: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        let theme = extra.contains("-conduit.themePreference") ? [] : ["-conduit.themePreference", "light"]
        app.launchArguments = ["-LAA_REFERENCE_MOTION", surface, "-LAA_UI_TEST_ISOLATED_BRIDGE"] + theme + extra
        app.launchInLab()
        return app
    }

    private func pause(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private func still(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot(), quality: .medium)
        shot.name = "reference-motion-" + name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
#endif
