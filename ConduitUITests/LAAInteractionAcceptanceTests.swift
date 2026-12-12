#if LAA_BUILD
import XCTest

/// Independent acceptance suite for Hortensia h3 (Liquid Glass interaction motion,
/// responsiveness, Light/Dark, Dynamic Type enlargement, and Reduce Motion).
/// Uses isolated lab fixtures only; never touches production Bridge or Hermes.
final class LAAInteractionAcceptanceTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func launchChatFixture(
        fixture: String = "simple",
        dark: Bool = false,
        kind: String = "paper",
        bubble: String? = "glass",
        extra: [String] = []
    ) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["CONDUIT_UITEST"] = "1"
        app.launchArguments = [
            "-LAA_UI_TEST_BACKGROUND",
            "-LAA_V2_CHAT_FIXTURE", fixture,
            "-LAA_CAPTURE_SURFACE", "chat",
            "-LAA_CAPTURE_KIND", kind,
            "-LAA_FIXTURE_PUSH_CHAT",
            "-AppleLanguages", "(ja)",
            "-AppleLocale", "ja_JP",
        ]
            + (bubble.map { ["-LAA_CAPTURE_BUBBLE", $0] } ?? [])
            + (dark ? ["-LAA_V2_DARK"] : [])
            + extra
        app.launchInLab()
        XCTAssertTrue(app.staticTexts["fixture.capture.ready"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.textViews["composer.field"].waitForExistence(timeout: 15))
        return app
    }

    /// Proves input focus, send burst, streaming answer arrival, and post-answer composer responsiveness.
    func testChatInputSendAndStreamingAnswerStayResponsive() {
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            let app = launchChatFixture(fixture: "simple", dark: dark, kind: "paper", bubble: "glass", extra: ["-LAA_FIXTURE_STREAM"])
            defer { app.terminate() }

            let field = app.textViews["composer.field"]
            XCTAssertTrue(field.isHittable, "Composer field must be interactive in \(mode)")
            field.tap()
            field.typeText("モーション検証の送信")
            attach(app, "h3-input-\(mode)")

            let send = app.buttons["composer.action"]
            XCTAssertTrue(send.waitForExistence(timeout: 5))
            XCTAssertTrue(send.isHittable)
            send.tap()

            let sent = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label CONTAINS %@", "モーション検証の送信")).firstMatch
            XCTAssertTrue(sent.waitForExistence(timeout: 10), "Sent message must appear promptly in \(mode)")
            attach(app, "h3-send-streaming-\(mode)")

            // Wait for streamed answer to settle and prove composer stays interactive without stalling.
            let reply = app.descendants(matching: .any).matching(identifier: "chat.message.assistant").firstMatch
            XCTAssertTrue(reply.waitForExistence(timeout: 12), "Assistant answer must render in \(mode)")
            XCTAssertTrue(field.isHittable, "Composer must remain unobstructed after answer in \(mode)")
            attach(app, "h3-answer-settled-\(mode)")
        }
    }

    /// Proves thinking status pill & working indicator communicate state clearly in Light/Dark and AX-XXXL.
    func testThinkingIndicatorReadableAcrossAppearanceAndLargeDynamicType() {
        let matrix: [(name: String, dark: Bool, extra: [String])] = [
            ("light-default", false, ["-LAA_FIXTURE_WORKING_AGENTS", "2"]),
            ("dark-default", true, ["-LAA_FIXTURE_WORKING_AGENTS", "2"]),
            ("light-ax-xxxl", false, ["-LAA_FIXTURE_WORKING_AGENTS", "2", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]),
        ]
        for item in matrix {
            let app = launchChatFixture(fixture: "typing", dark: item.dark, kind: "paper", bubble: "glass", extra: item.extra)
            defer { app.terminate() }

            let typing = app.buttons["chat.typing"]
            XCTAssertTrue(typing.waitForExistence(timeout: 10), "Thinking control missing for \(item.name)")
            XCTAssertFalse((typing.value as? String ?? "").isEmpty, "Thinking state text must be conveyed for \(item.name)")
            let field = app.textViews["composer.field"]
            XCTAssertTrue(field.isHittable, "Thinking indicator must not block composer in \(item.name)")
            attach(app, "h3-thinking-\(item.name)")
        }
    }

    /// Proves Reduce Motion preserves call state and all interactive call controls cleanly.
    func testReducedMotionCallScreenPreservesStateAndControls() {
        let app = XCUIApplication()
        app.launchEnvironment["CONDUIT_UITEST"] = "1"
        app.launchArguments = ["-laa-staff-call-fixture", "-laa-reduce-motion"]
        app.launchInLab()
        defer { app.terminate() }

        let callButton = app.buttons["laa.employee.call"]
        XCTAssertTrue(callButton.waitForExistence(timeout: 10))
        callButton.tap()

        let mute = app.buttons["laa.call.mute"]
        let chat = app.buttons["laa.call.chat"]
        let end = app.buttons["laa.call.end"]
        XCTAssertTrue(mute.waitForExistence(timeout: 10))
        XCTAssertTrue(mute.isHittable)
        XCTAssertTrue(chat.isHittable)
        XCTAssertTrue(end.isHittable)
        XCTAssertEqual(mute.label, "消音")
        attach(app, "h3-call-reduce-motion-active")

        mute.tap()
        XCTAssertEqual(mute.label, "消音を解除")
        end.tap()
        XCTAssertTrue(app.staticTexts["laa.fixture.conversation"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["laa.call.return"].exists)
        attach(app, "h3-call-reduce-motion-ended")
    }

    #if !targetEnvironment(macCatalyst)
    /// Proves iPhone 5-tab Liquid Glass navigation and Work segment switching stay responsive at large text.
    func testIPhoneNavigationAndSettingsCardAtLargeText() {
        let app = XCUIApplication()
        app.launchEnvironment["CONDUIT_UITEST"] = "1"
        app.launchArguments = [
            "-laa-tab", "chats",
            "-LAA_UI_TEST_ISOLATED_BRIDGE",
            "-LAA_UI_TEST_CHATS",
            "-CONDUIT_UI_TEST_CONNECTED_DASHBOARD", "https://interaction-accept.invalid",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL",
        ]
        app.launchInLab()
        defer { app.terminate() }

        for (tab, marker) in [("Chat", "laa.chats.heading"), ("Work", "work.section.projects"), ("Plan", "laa.today.title")] {
            let button = app.laaTab(tab)
            XCTAssertTrue(button.waitForExistence(timeout: 10), tab)
            XCTAssertTrue(button.isHittable, tab)
            if tab != "Chat" { button.tap() }
            XCTAssertTrue(app.descendants(matching: .any).matching(identifier: marker).firstMatch.waitForExistence(timeout: 10), tab)
            attach(app, "h3-nav-\(tab.lowercased())-ax-xl")
        }

        // Settings card remains reachable & dismissible at enlarged text
        app.laaSettingsEntry.tap()
        let card = app.descendants(matching: .any)["laa.tabbar.card"]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["laa.tabbar.settings"].isHittable)
        attach(app, "h3-nav-settings-card-ax-xl")
        app.buttons["laa.tabbar.close"].tap()
        XCTAssertTrue(card.waitForNonExistence(timeout: 10))
    }
    #endif
}
#endif
