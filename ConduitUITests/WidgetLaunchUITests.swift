//
//  WidgetLaunchUITests.swift
//  ConduitUITests
//
//  These scenarios exercise the DEBUG-only fixture delivery path into the same
//  URL admission used by .onOpenURL. They do not simulate WidgetKit or prove
//  that an installed Home Screen widget delivered a tap.
//

import XCTest

final class WidgetLaunchUITests: XCTestCase {
    private enum Identity {
        static let connectedDashboard = "-CONDUIT_UI_TEST_CONNECTED_DASHBOARD"
        static let seededProfiles = "-CONDUIT_UI_TEST_PROFILES"
        static let coldWidgetURL = "-CONDUIT_UI_TEST_WIDGET_URL"
        static let widgetDeliveryMode = "-CONDUIT_UI_TEST_WIDGET_DELIVERY"
        static let holdWidgetReadiness = "-CONDUIT_UI_TEST_WIDGET_HOLD_READINESS"
        static let sourceProfile = "-CONDUIT_UI_TEST_WIDGET_SOURCE_PROFILE"
        static let persistentDraft = "-CONDUIT_UI_TEST_PERSISTENT_DRAFTS"
        static let deliverWidgetURL = "widgetUITestDeliverURL"

        // The DEBUG fixture seeds this deterministic workspace and one saved
        // conversation before it admits a launch URL. It must use the normal
        // app URL-ingestion/coordinator path, not fake the visible outcome.
        static let dashboardID = "8D516B21-6B3C-4F5A-A0D6-6F6E8B73A901"
        static let profile = "work"
        static let sessionID = "widget-ui-test-session"

        // Machine-readable outcome surfaces owned by the DEBUG fixture. They
        // expose app state/presentation, never claim that audio was captured.
        static let workspaceOutcome = "widgetUITestWorkspace"
        static let conversationOutcome = "widgetUITestConversation"
        static let freshConversationOutcome = "widgetUITestFreshConversation"
        static let deferredTalkOutcome = "widgetUITestTalkDeferred"
        static let recoveryOutcome = "widgetUITestRecovery"
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testColdWidgetResumeOpensRequestedWorkspace() throws {
        let app = launchApp(coldURL: resumeURL)

        XCTAssertTrue(app.otherElements[Identity.workspaceOutcome].waitForExistence(timeout: 10), tree(app))
        XCTAssertEqual(app.otherElements[Identity.workspaceOutcome].value as? String, Identity.profile)
        XCTAssertTrue(app.otherElements[Identity.conversationOutcome].waitForExistence(timeout: 10), tree(app))
        XCTAssertEqual(app.otherElements[Identity.conversationOutcome].value as? String, Identity.sessionID)
    }

    func testWarmWidgetNewChatCreatesFreshConversation() throws {
        let app = launchApp(warmURL: newChatURL)
        let deliver = app.buttons[Identity.deliverWidgetURL]
        XCTAssertTrue(deliver.waitForExistence(timeout: 10), tree(app))

        deliver.tap()

        let freshConversation = app.otherElements[Identity.freshConversationOutcome]
        XCTAssertTrue(freshConversation.waitForExistence(timeout: 10), tree(app))
        XCTAssertTrue((freshConversation.value as? String)?.isEmpty == false, "New Chat must expose the identity created by the app operation. Tree:\n\(app.debugDescription)")
        XCTAssertNotEqual(freshConversation.value as? String, Identity.sessionID, "New Chat must not resume the seeded conversation")
    }

    func testWidgetTalkWaitsForForegroundReadiness() throws {
        let app = launchApp(warmURL: talkURL, holdReadiness: true)
        let deliver = app.buttons[Identity.deliverWidgetURL]
        XCTAssertTrue(deliver.waitForExistence(timeout: 10), tree(app))

        deliver.tap()

        let deferred = app.otherElements[Identity.deferredTalkOutcome]
        XCTAssertTrue(deferred.waitForExistence(timeout: 10), tree(app))
        XCTAssertEqual(deferred.value as? String, "waiting-for-foreground-readiness")
        // The fixture exposes this marker only while the real launch request
        // remains pending and the actual voice sheet/call are both inactive.
        // Audio non-activation is separately covered by Task 3's unit spies.
    }

    #if LAA_BUILD
    func testEmployeeRowOpensAnotherProfilesConversation() throws {
        let profile = "laa-cfo"
        let app = launchApp(warmURL: employeeURL(action: "employeeChat", profile: profile), sourceProfile: "laa-monet")
        let employee = app.buttons["laa.chats.person.\(profile)"]
        app.returnToV2Tabs(revealing: employee)
        XCTAssertTrue(employee.waitForExistence(timeout: 15), tree(app))
        XCTAssertTrue(employee.isEnabled, tree(app))

        employee.tap()

        let conversation = app.otherElements[Identity.conversationOutcome]
        XCTAssertTrue(conversation.waitForExistence(timeout: 20), tree(app))
        XCTAssertEqual(app.otherElements[Identity.workspaceOutcome].value as? String, profile)
        XCTAssertEqual(conversation.value as? String, Identity.sessionID)
    }

    /// The tap answers at once: the employee's opening screen shows while the
    /// launch waits, and Back returns to the list instead of to a chat.
    func testEmployeeRowShowsOpeningScreenWhileTheChatLoads() throws {
        let profile = "laa-cfo"
        let app = launchApp(warmURL: employeeURL(action: "employeeChat", profile: profile), holdReadiness: true,
                            sourceProfile: "laa-monet")
        let employee = app.buttons["laa.chats.person.\(profile)"]
        app.returnToV2Tabs(revealing: employee)
        XCTAssertTrue(employee.waitForExistence(timeout: 15), tree(app))

        employee.tap()

        let opening = app.descendants(matching: .any)["laa.chats.opening"]
        XCTAssertTrue(opening.waitForExistence(timeout: 3), tree(app))
        let back = app.navigationBars.buttons.matching(NSPredicate(
            format: "identifier == 'BackButton' OR label == 'Back' OR label == 'Chats'")).firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5), tree(app))
        back.tap()
        XCTAssertTrue(employee.waitForExistence(timeout: 10), tree(app))
        XCTAssertFalse(opening.exists, tree(app))
    }

    func testEveryEmployeeLinkReachesItsConversationAndVoicePath() throws {
        for employee in ["monet", "argus", "cfo", "cio", "cos", "cto", "cso"] {
            let profile = "laa-\(employee)"
            let chat = launchApp(coldURL: employeeURL(action: "employeeChat", profile: profile))
            let conversation = chat.otherElements[Identity.conversationOutcome]
            XCTAssertTrue(conversation.waitForExistence(timeout: 15), "\(profile): \(tree(chat))")
            XCTAssertEqual(chat.otherElements[Identity.workspaceOutcome].value as? String, profile)
            XCTAssertEqual(conversation.value as? String, Identity.sessionID)
            chat.terminate()

            let call = launchApp(coldURL: employeeURL(action: "talk", profile: profile))
            let voicePath = call.otherElements["widgetUITestVoicePath"]
            XCTAssertTrue(voicePath.waitForExistence(timeout: 15), "\(profile): \(tree(call))")
            XCTAssertEqual(voicePath.value as? String, profile)
            call.terminate()
        }
    }

    func testMonetUncensoredWidgetOpensItsConversation() throws {
        let profile = "laa-monet-uncensored"
        let app = launchApp(coldURL: employeeURL(action: "employeeChat", profile: profile))
        let conversation = app.otherElements[Identity.conversationOutcome]
        XCTAssertTrue(conversation.waitForExistence(timeout: 15), tree(app))
        XCTAssertEqual(app.otherElements[Identity.workspaceOutcome].value as? String, profile)
        XCTAssertEqual(conversation.value as? String, Identity.sessionID)
        XCTAssertFalse(app.otherElements["widgetUITestVoicePath"].exists)
    }

    /// A new chat Hermes doesn't list yet stays the employee's chat: back on
    /// the list, a tap on the employee opens it, not their previous one.
    func testNewChatIsReopenedFromTheListBeforeHermesListsIt() throws {
        for profile in ["laa-monet-uncensored", "laa-monet"] {
            let app = launchApp(warmURL: employeeURL(action: "newChat", profile: profile),
                                extra: ["-CONDUIT_UI_TEST_UNLISTED_CREATE"])
            let deliver = app.buttons[Identity.deliverWidgetURL]
            XCTAssertTrue(deliver.waitForExistence(timeout: 15), "\(profile): \(tree(app))")
            deliver.tap()
            let fresh = app.otherElements[Identity.freshConversationOutcome]
            XCTAssertTrue(fresh.waitForExistence(timeout: 15), "\(profile): \(tree(app))")
            XCTAssertEqual(app.otherElements[Identity.workspaceOutcome].value as? String, profile)
            let created = fresh.value as? String

            let employee = app.buttons["laa.chats.person.\(profile)"]
            app.returnToV2Tabs(revealing: employee)
            XCTAssertTrue(employee.waitForExistence(timeout: 15), "\(profile): \(tree(app))")
            employee.tap()

            XCTAssertTrue(app.descendants(matching: .any)["composer.field"].firstMatch.waitForExistence(timeout: 20),
                          "\(profile): \(tree(app))")
            XCTAssertTrue(fresh.waitForExistence(timeout: 10), "\(profile): \(tree(app))")
            XCTAssertEqual(fresh.value as? String, created, profile)
            XCTAssertFalse(app.otherElements[Identity.conversationOutcome].exists, "\(profile): the previous chat opened")
            app.terminate()
        }
    }

    private func employeeURL(action: String, profile: String) -> URL {
        var components = URLComponents()
        components.scheme = "conduit"
        components.host = "widget"
        components.path = "/v1/\(action)"
        components.queryItems = [
            URLQueryItem(name: "dashboard", value: Identity.dashboardID.lowercased()),
            URLQueryItem(name: "profile", value: profile)
        ]
        return components.url!
    }
    #endif

    func testRemovedWidgetTargetShowsRecovery() throws {
        let app = launchApp(coldURL: missingConversationURL)

        let recovery = app.otherElements[Identity.recoveryOutcome]
        XCTAssertTrue(recovery.waitForExistence(timeout: 10), tree(app))
        XCTAssertEqual(recovery.value as? String, "conversation-unavailable")
        XCTAssertEqual(app.otherElements[Identity.workspaceOutcome].value as? String, Identity.profile, "Recovery must remain scoped to the requested workspace. Tree:\n\(app.debugDescription)")
        XCTAssertNotEqual(app.otherElements[Identity.conversationOutcome].value as? String, Identity.sessionID, "A missing conversation must not be replaced by the current conversation. Tree:\n\(app.debugDescription)")
    }

    func testFullEditorCanOpenAndCloseForAShortDraft() throws {
        let app = launchApp(coldURL: resumeURL, persistentDraftID: UUID())
        XCTAssertTrue(app.otherElements[Identity.conversationOutcome].waitForExistence(timeout: 15), tree(app))
        let field = app.textViews["composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), tree(app))
        field.tap()
        field.typeText("short")
        let expand = app.buttons["composer.expand-editor"]
        XCTAssertTrue(expand.waitForExistence(timeout: 5), tree(app))
        expand.tap()
        let full = app.textViews["composer.fullEditor.field"]
        XCTAssertTrue(full.waitForExistence(timeout: 5), tree(app))
        XCTAssertEqual(full.value as? String, "short")
        full.typeText(" text")
        app.buttons["composer.collapse-editor"].tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5), tree(app))
        XCTAssertEqual(field.value as? String, "short text")
    }

    func testDraftSurvivesAppTerminationAndRelaunch() throws {
        let app = launchApp(coldURL: resumeURL, persistentDraftID: UUID())
        XCTAssertTrue(app.otherElements[Identity.conversationOutcome].waitForExistence(timeout: 15), tree(app))
        let field = app.textViews["composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), tree(app))
        field.tap()
        field.typeText("Draft survives relaunch")
        XCTAssertEqual(field.value as? String, "Draft survives relaunch")
        app.terminate()
        app.launchInLab()
        XCTAssertTrue(app.otherElements[Identity.conversationOutcome].waitForExistence(timeout: 15), tree(app))
        let restored = app.textViews["composer.field"]
        XCTAssertTrue(restored.waitForExistence(timeout: 10), tree(app))
        XCTAssertEqual(restored.value as? String, "Draft survives relaunch")
    }

    func testUnknownDeliveryIsReviewedBeforeRestoringTheDraft() throws {
        let app = launchApp(coldURL: resumeURL, persistentDraftID: UUID(), unknownDelivery: true)
        let review = app.buttons["composer.unknown-delivery"]
        XCTAssertTrue(review.waitForExistence(timeout: 15), tree(app))
        review.tap()
        // LAA's composer words the choice in Japanese (LAAChatLabels).
        let restore = app.buttons.matching(NSPredicate(format: "label IN %@", ["Restore to draft", "下書きに戻す"])).firstMatch
        XCTAssertTrue(restore.waitForExistence(timeout: 5), tree(app))
        restore.tap()
        let field = app.textViews["composer.field"]
        XCTAssertEqual(field.value as? String, "Interrupted message")
        app.terminate()
        app.launchInLab()
        XCTAssertTrue(field.waitForExistence(timeout: 15), tree(app))
        XCTAssertEqual(field.value as? String, "Interrupted message")
        XCTAssertFalse(review.exists)
    }

    func testInputTextSizeIsIndependentAndPersists() throws {
        let app = launchApp(coldURL: resumeURL, persistentDraftID: UUID())
        func openChatSettings() {
            #if LAA_BUILD
            // Hortensia opens Settings from the glass tab bar's app card.
            let entry = app.laaSettingsEntry
            app.returnToV2Tabs(revealing: entry)
            if !entry.exists, app.buttons["BackButton"].exists { app.buttons["BackButton"].tap() }
            if entry.waitForExistence(timeout: 10) {
                app.openLAASettings()
                let chat = app.buttons["settings.chat"]
                for _ in 0..<6 where !chat.isHittable { app.swipeUp() }
                XCTAssertTrue(chat.waitForExistence(timeout: 5), tree(app))
                chat.tap()
                return
            }
            #endif
            let settings = app.buttons.matching(NSPredicate(
                format: "identifier == %@ OR label == %@ OR label == %@", "gearshape", "Settings", "設定"
            )).firstMatch
            app.returnToV2Tabs(revealing: settings)
            if !settings.exists, app.buttons["BackButton"].exists { app.buttons["BackButton"].tap() }
            XCTAssertTrue(settings.waitForExistence(timeout: 10), tree(app))
            settings.tap()
            let chat = app.buttons["settings.chat"]
            for _ in 0..<6 where !chat.isHittable { app.swipeUp() }
            XCTAssertTrue(chat.waitForExistence(timeout: 5), tree(app))
            chat.tap()
        }
        func reveal(_ element: XCUIElement) {
            for _ in 0..<10 where !element.isHittable { app.swipeUp() }
            XCTAssertTrue(element.isHittable, tree(app))
        }
        openChatSettings()
        let input = app.sliders["settings.input-text-size"]
        let response = app.sliders["settings.chat-text-size"]
        reveal(input)
        let responseValue = response.value as? String
        input.adjust(toNormalizedSliderPosition: 0)
        XCTAssertEqual(input.value as? String, "Smallest")
        input.adjust(toNormalizedSliderPosition: 1)
        XCTAssertEqual(input.value as? String, "Largest")
        XCTAssertEqual(response.value as? String, responseValue)
        app.terminate()
        app.launchInLab()
        openChatSettings()
        reveal(input)
        XCTAssertEqual(input.value as? String, "Largest")
        input.adjust(toNormalizedSliderPosition: 0.75)
    }

    // MARK: - Launch fixture

    private var resumeURL: URL {
        widgetURL(action: "resume", includeConversation: true)
    }

    private var missingConversationURL: URL {
        widgetURL(action: "resume", includeConversation: true, sessionID: "evicted-widget-ui-test-session")
    }

    private var newChatURL: URL {
        widgetURL(action: "newChat", includeConversation: false)
    }

    private var talkURL: URL {
        widgetURL(action: "talk", includeConversation: false)
    }

    private func widgetURL(action: String, includeConversation: Bool, sessionID: String = Identity.sessionID) -> URL {
        var components = URLComponents()
        components.scheme = "conduit"
        components.host = "widget"
        components.path = "/v1/\(action)"
        var items = [
            URLQueryItem(name: "dashboard", value: Identity.dashboardID.lowercased()),
            URLQueryItem(name: "profile", value: Identity.profile)
        ]
        if includeConversation {
            items += [
                URLQueryItem(name: "kind", value: "dashboard"),
                URLQueryItem(name: "scope", value: Identity.profile),
                URLQueryItem(name: "session", value: sessionID),
                URLQueryItem(name: "unverified", value: "false")
            ]
        }
        components.queryItems = items
        guard let url = components.url else { preconditionFailure("Widget fixture URL must be valid") }
        return url
    }

    private func launchApp(coldURL: URL? = nil, warmURL: URL? = nil, holdReadiness: Bool = false,
                           sourceProfile: String? = nil,
                           persistentDraftID: UUID? = nil, unknownDelivery: Bool = false,
                           extra: [String] = []) -> XCUIApplication {
        precondition(coldURL == nil || warmURL == nil, "Choose cold or warm fixture delivery")
        let app = XCUIApplication()
        app.launchEnvironment["CONDUIT_UITEST"] = "1"
        app.launchArguments += [
            Identity.connectedDashboard, "https://conduit-ui-test.invalid",
            Identity.seededProfiles, "work,staging"
        ]
        if let coldURL {
            app.launchArguments += [Identity.coldWidgetURL, coldURL.absoluteString]
        } else if let warmURL {
            app.launchArguments += [Identity.coldWidgetURL, warmURL.absoluteString, Identity.widgetDeliveryMode, "warm"]
        }
        if holdReadiness {
            app.launchArguments.append(Identity.holdWidgetReadiness)
        }
        if let sourceProfile {
            app.launchArguments += [Identity.sourceProfile, sourceProfile]
        }
        if let persistentDraftID {
            app.launchArguments += [Identity.persistentDraft, persistentDraftID.uuidString]
        }
        if unknownDelivery { app.launchArguments.append("-CONDUIT_UI_TEST_UNKNOWN_DELIVERY") }
        app.launchArguments += extra
        app.launchInLab()
        return app
    }

    private func tree(_ app: XCUIApplication) -> String {
        "Widget launch outcome missing. Tree:\n\(app.debugDescription)"
    }
}
