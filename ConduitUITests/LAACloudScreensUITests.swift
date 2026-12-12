#if LAA_BUILD && os(iOS) && !targetEnvironment(macCatalyst)
import XCTest

/// One screenshot per main tab on the fixture dashboard, for the Xcode Cloud
/// HortensiaCloud scheme (project-cloud.yml). It replaces `laa-sim shots`,
/// which launched the same tabs with the same fixture arguments on a Mac mini
/// simulator before the 2026-12-09 owner decision removed it. No server, no
/// real Bridge: the arguments mirror hq/harness/sim-lab/sim-lab.json.
final class LAACloudScreensUITests: XCTestCase {
    private static let tabs = ["chats", "today", "studio", "work", "brain", "source", "usage"]

    #if targetEnvironment(simulator)
    /// Keep the continuous Xcode test video. The checkpoints locate cuts;
    /// they are never substituted for the app's real animation.
    func testChatTurnRecording() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["CONDUIT_UITEST"] = "1"
        app.launchArguments = ["-LAA_UI_TEST_BACKGROUND", "-LAA_V2_CHAT_FIXTURE", "empty",
                               "-LAA_CAPTURE_SURFACE", "chat", "-LAA_CAPTURE_KIND", "paper",
                               "-LAA_FIXTURE_PUSH_CHAT", "-LAA_FIXTURE_PROFILE", "laa-monet",
                               "-LAA_UI_TEST_ISOLATED_BRIDGE", "-LAA_FIXTURE_CONNECTED",
                               "-LAA_CAPTURE_CHAT_TURN", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchInLab()
        defer { app.terminate() }
        func element(_ id: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: id).firstMatch
        }
        func mark(_ stage: String) {
            let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            attachment.name = "screen-chat-turn-" + stage
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        XCTAssertTrue(app.staticTexts["fixture.capture.ready"].waitForExistence(timeout: 30))
        let field = app.textViews["composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        let working = element("chat.working")
        let reply = element("chat.message.assistant")
        XCTAssertFalse(working.exists)
        XCTAssertFalse(reply.exists)
        Thread.sleep(forTimeInterval: 1.2)
        mark("idle")
        field.tap()
        field.typeText("Team meeting at 10. ")
        field.typeText("Draft due at noon. ")
        field.typeText("Plan my morning.")
        let send = app.buttons["composer.action"]
        XCTAssertTrue(send.isHittable && send.isEnabled)
        mark("composed")
        Thread.sleep(forTimeInterval: 0.7)
        send.tap()
        XCTAssertTrue(working.waitForExistence(timeout: 10))
        XCTAssertTrue(element("chat.message.user").exists)
        mark("thinking")
        Thread.sleep(forTimeInterval: 1.8)
        XCTAssertTrue(working.exists)
        mark("thinking-later")
        XCTAssertTrue(reply.waitForExistence(timeout: 15))
        XCTAssertTrue(working.waitForNonExistence(timeout: 10))
        mark("answer")
        Thread.sleep(forTimeInterval: 4)
        XCTAssertEqual(app.state, .runningForeground)
    }
    #endif

    func testTabScreens() {
        continueAfterFailure = true
        for tab in Self.tabs {
            let app = XCUIApplication()
            app.launchEnvironment["CONDUIT_UITEST"] = "1"
            app.launchArguments += ["-CONDUIT_UITEST", "1",
                                    "-CONDUIT_UI_TEST_CONNECTED_DASHBOARD", "https://conduit-ui-test.invalid",
                                    "-CONDUIT_UI_TEST_PROFILES", "work,staging",
                                    "-LAA_UI_TEST_ISOLATED_BRIDGE",
                                    "-AppleLanguages", "(ja)", "-AppleLocale", "ja_JP",
                                    "-laa-tab", tab]
            app.launchInLab()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30), "\(tab) did not reach the foreground")
            // The same settle time laa-sim shots used (sim-lab.json settleSec).
            _ = XCTWaiter.wait(for: [XCTestExpectation(description: "settle \(tab)")], timeout: 8)
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "tab-\(tab)-iphone16promax"
            shot.lifetime = .keepAlways
            add(shot)
            app.terminate()
        }
    }
}
#endif
