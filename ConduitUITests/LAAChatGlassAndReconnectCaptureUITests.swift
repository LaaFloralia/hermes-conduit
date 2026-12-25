#if LAA_BUILD
import XCTest

/// Authorized fixture-only iOS Simulator capture suite covering the Iris iOS
/// visual pass (Set 1 busy photo + glass & ✨ chip, Ada 5-button Read Aloud bar,
/// Work multidigit counts at default / +1 / genuine AX Dynamic Type, Chat
/// reconnect states + 44pt header Retry target, and S357 Work review sheet
/// Bridge surface labels). Runs strictly offline against loopback / in-memory
/// fixtures (never real Bridge or credentials).
final class LAAChatGlassAndReconnectCaptureUITests: XCTestCase {
    private func capture(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func launchChatFixture(
        fixture: String,
        kind: String = "photo",
        photo: String? = "busy",
        bubble: String = "glass",
        dark: Bool = false,
        extra: [String] = []
    ) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        var args = [
            "-LAA_UI_TEST_BACKGROUND",
            "-LAA_V2_CHAT_FIXTURE", fixture,
            "-LAA_CAPTURE_SURFACE", "chat",
            "-LAA_CAPTURE_KIND", kind,
            "-LAA_CAPTURE_BUBBLE", bubble,
            "-LAA_FIXTURE_PUSH_CHAT",
            "-AppleLanguages", "(ja)",
            "-AppleLocale", "ja_JP",
        ]
        if let photo {
            args += ["-LAA_CAPTURE_PHOTO", photo]
        }
        if dark {
            args.append("-LAA_V2_DARK")
        }
        args += extra
        app.launchArguments = args
        app.launchInLab()
        XCTAssertTrue(app.staticTexts["fixture.capture.ready"].waitForExistence(timeout: 30))
        return app
    }

    private func launchWorkSessions(fixture: String, theme: String, extra: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "-laa-tab", "work",
            "-laa-work-section", "sessions",
            "-LAA_UI_TEST_ISOLATED_BRIDGE",
            "-LAA_UI_TEST_BRIDGE_OFFLINE",
            "-laa-work-reviewer-fixture", fixture,
            "-conduit.themePreference", theme,
            "-AppleLanguages", "(ja)",
            "-AppleLocale", "ja_JP",
        ] + extra
        app.launchEnvironment["LAA_BRIDGE_DEFAULT_ADDRESS"] = "http://127.0.0.1:1"
        app.launchInLab()
        let sessionsSegment = app.buttons["work.section.sessions"].firstMatch
        if sessionsSegment.waitForExistence(timeout: 15) {
            sessionsSegment.tap()
        }
        return app
    }

    // MARK: - 1. Set 1 busy photo + glass & Ada 5-button bar (including Read Aloud)

    func testCaptureSet1BusyPhotoGlassAndAdaFiveButtonBarLightAndDark() {
        for dark in [false, true] {
            let scheme = dark ? "dark" : "light"

            // Set 1: busy photo + Liquid Glass including ✨ reaction chip edge
            do {
                let app = launchChatFixture(fixture: "owner-fix", dark: dark)
                defer { app.terminate() }
                XCTAssertTrue(app.buttons["chat.message.copy"].firstMatch.waitForExistence(timeout: 10))
                Thread.sleep(forTimeInterval: 1.0)
                capture(app, "ios-set1-\(scheme)-busy-glass")
            }

            // Set 8 (iOS): Ada reply with all 5 action buttons including Read Aloud + Steer bubble
            do {
                let app = launchChatFixture(
                    fixture: "owner-fix-full",
                    dark: dark,
                    extra: ["-LAA_FIXTURE_PROFILE", "laa-cto"]
                )
                defer { app.terminate() }
                XCTAssertTrue(app.buttons["chat.message.copy"].firstMatch.waitForExistence(timeout: 10))
                XCTAssertTrue(app.buttons["chat.message.reply"].firstMatch.exists)
                Thread.sleep(forTimeInterval: 1.0)
                capture(app, "ios-set8-\(scheme)-ada-fullbar-steer")
            }
        }
    }

    // MARK: - 2. Work multidigit counts at default, +1 step, and genuine AX size

    func testCaptureWorkMultidigitDefaultPlusOneAndAccessibilityLightAndDark() {
        let sizes: [(tag: String, category: String)] = [
            ("default", "UICTContentSizeCategoryL"),
            ("plus1", "UICTContentSizeCategoryXL"),
            ("ax", "UICTContentSizeCategoryAccessibilityXL"),
        ]
        for theme in ["light", "dark"] {
            for size in sizes {
                let app = launchWorkSessions(
                    fixture: "multidigit",
                    theme: theme,
                    extra: ["-UIPreferredContentSizeCategoryName", size.category]
                )
                defer { app.terminate() }
                XCTAssertTrue(app.buttons["work.sessions.reviewer"].waitForExistence(timeout: 20))
                Thread.sleep(forTimeInterval: 0.8)
                capture(app, "ios-work-multidigit-\(theme)-\(size.tag)")
            }
        }
    }

    // MARK: - 3. Chat reconnect states + 44pt header Retry target (req_8a46d2e0247c)

    func testCaptureChatReconnectStatesAndRetryTarget() {
        // Reconnecting & Slow (with Retry button >= 44pt height) in Light & Dark
        for dark in [false, true] {
            let scheme = dark ? "dark" : "light"

            do {
                let app = launchChatFixture(
                    fixture: "owner-fix",
                    dark: dark,
                    extra: ["-LAA_FIXTURE_RECONNECT", "reconnecting"]
                )
                defer { app.terminate() }
                Thread.sleep(forTimeInterval: 1.2)
                XCTAssertFalse(app.buttons["laa.employee.header.retry"].exists,
                               "Reconnecting state must not expose manual Retry button")
                capture(app, "ios-reconnect-\(scheme)-reconnecting-glass")
            }

            do {
                let app = launchChatFixture(
                    fixture: "owner-fix",
                    dark: dark,
                    extra: ["-LAA_FIXTURE_RECONNECT", "slow"]
                )
                defer { app.terminate() }
                let retry = app.buttons["laa.employee.header.retry"].firstMatch
                XCTAssertTrue(retry.waitForExistence(timeout: 10), "Slow reconnect must expose header Retry button")
                XCTAssertGreaterThanOrEqual(retry.frame.height, 44, "Header Retry hit target must be >= 44pt")
                capture(app, "ios-reconnect-\(scheme)-slow-retry-glass")
                retry.tap()
                XCTAssertTrue(retry.waitForNonExistence(timeout: 5),
                              "Tapping Retry must dismiss the manual Retry button within 5s")
            }
        }

        // Offline, Sign-in, Repair, and Mid-reply (no Working badge while disconnected)
        for state in ["offline", "signin", "repair", "midreply"] {
            let app = launchChatFixture(
                fixture: "owner-fix",
                dark: false,
                extra: ["-LAA_FIXTURE_RECONNECT", state]
            )
            defer { app.terminate() }
            Thread.sleep(forTimeInterval: 1.0)
            if state == "midreply" {
                XCTAssertFalse(app.descendants(matching: .any)["chat.working"].firstMatch.exists,
                               "Disconnected mid-reply must not claim Working")
            }
            capture(app, "ios-reconnect-light-\(state)-glass")
        }
    }

    // MARK: - 4. S357 Work review sheet Bridge surface labels (req_f6d7f09a5609)

    func testCaptureS357WorkReviewSheetSurfaces() {
        for theme in ["light", "dark"] {
            let app = launchWorkSessions(fixture: "s357-surfaces", theme: theme)
            defer { app.terminate() }
            let reviewer = app.buttons["work.sessions.reviewer"].firstMatch
            XCTAssertTrue(reviewer.waitForExistence(timeout: 20))
            reviewer.tap()
            let veritas = app.descendants(matching: .any)["work.sessions.reviewer.detail"].firstMatch
            XCTAssertTrue(veritas.waitForExistence(timeout: 10))
            capture(app, "ios-s357-veritas-sheet-\(theme)")

            let openSession = app.buttons["work.sessions.reviewer.openSession.ses_fixture_s18"].firstMatch
            XCTAssertTrue(openSession.waitForExistence(timeout: 5))
            openSession.tap()
            let card = app.descendants(matching: .any)["work.session.ses_fixture_s18.reviewerCard"].firstMatch
            XCTAssertTrue(card.waitForExistence(timeout: 10))
            let hasSurfaceLabel = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label CONTAINS %@", "iPhone（TestFlight）"))
                .firstMatch
                .waitForExistence(timeout: 5)
            XCTAssertTrue(hasSurfaceLabel, "S357 review card must render translated Bridge surface labels")
            capture(app, "ios-s357-detail-surfaces-\(theme)")
        }
    }
}
#endif
