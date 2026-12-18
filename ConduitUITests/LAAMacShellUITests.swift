#if LAA_BUILD && targetEnvironment(macCatalyst)
import XCTest

/// The Mac window on the Catalyst destination: the sidebar lists and switches
/// every section, ⌘1–⌘6 reach them from the keyboard, and the Chat section
/// keeps its list with the detail column explaining itself until a
/// conversation opens.
///
/// Selecting a chat row and seeing the conversation beside it needs a Hermes
/// dashboard with the staff profiles, which this fixture-free target does not
/// have; the rule itself is covered by
/// `LAAMacCatalystTests.testChatDetailResolvesFromShownAndOpen`, and the live
/// path by the parent's Bridge check.
final class LAAMacShellUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    private static let sections = ["chats", "work", "today", "focus", "studio", "usage"]

    private func launch(_ section: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-laa-mac-section", section]
        app.launchInLab()
        return app
    }

    private func row(_ app: XCUIApplication, _ section: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "laa.mac.section.\(section)").firstMatch
    }

    func testSidebarListsEverySection() {
        let app = launch("chats")
        for section in Self.sections {
            XCTAssertTrue(row(app, section).waitForExistence(timeout: 30), "missing sidebar row \(section)")
        }
        XCTAssertFalse(row(app, "brain").exists, "Doc/Brain must stay retired from the sidebar")
        XCTAssertFalse(row(app, "drive").exists, "Drive stays inside Astrantia")
        // The Mac's own connection state sits under the sections.
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "laa.mac.connection").firstMatch.exists)
    }

    func testSidebarSwitchesSections() {
        let app = launch("work")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "work.segment").firstMatch
            .waitForExistence(timeout: 30))

        row(app, "usage").tap()
        XCTAssertTrue(app.buttons["laa.usage.refresh"].waitForExistence(timeout: 20),
                      "Usage did not open beside the sidebar")

        row(app, "focus").tap()
        XCTAssertTrue(app.staticTexts["laa.focus.title"].waitForExistence(timeout: 20),
                      "Focus did not open beside the sidebar")
        XCTAssertTrue(app.buttons["laa.focus.section.goals"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["laa.focus.section.alignment"].exists)
    }

    func testCommandNumbersSwitchSections() {
        let app = launch("chats")
        XCTAssertTrue(row(app, "chats").waitForExistence(timeout: 30))

        app.typeKey("4", modifierFlags: .command) // Focus
        XCTAssertTrue(app.staticTexts["laa.focus.title"].waitForExistence(timeout: 20),
                      "⌘4 did not open Focus")

        app.typeKey("5", modifierFlags: .command) // Astrantia
        XCTAssertTrue(app.staticTexts["laa.assets.title"].waitForExistence(timeout: 20),
                      "⌘5 did not open Astrantia")

        app.typeKey("6", modifierFlags: .command) // Usage
        XCTAssertTrue(app.buttons["laa.usage.refresh"].waitForExistence(timeout: 20),
                      "⌘6 did not open Usage")

        app.typeKey("3", modifierFlags: .command) // Plan
        XCTAssertTrue(app.staticTexts["laa.today.title"].waitForExistence(timeout: 20),
                      "⌘3 did not open Plan")
    }

    func testQuickSearchOpensMatchedDriveFileInDesktopDetail() {
        let app = XCUIApplication()
        app.launchArguments += ["-laa-mac-section", "chats", "-LAA_UI_TEST_ISOLATED_BRIDGE",
                                "-laa-search-fixture", "drive-file", "-laa-assets-fixture", "normal",
                                "-LAA_UI_TEST_DRIVE_NO_SPEECH"]
        app.launchInLab()
        defer { app.terminate() }

        let result = app.buttons["unifiedSearch.result.drive:fixture"]
        XCTAssertTrue(result.waitForExistence(timeout: 30))
        result.click()

        // Only the resolved metadata uses the item ID as the filename. The
        // search row and the Drive root both show the friendly name instead.
        XCTAssertTrue(app.buttons["laa.drive.open"].waitForExistence(timeout: 15))
        let filename = app.staticTexts.matching(NSPredicate(format: "label == %@ OR value == %@",
                                                           "ultra_doc_2", "ultra_doc_2")).firstMatch
        XCTAssertTrue(filename.waitForExistence(timeout: 5))
    }

    func testFitWindowChangesFrameAndCanRestoreIt() {
        let app = XCUIApplication()
        app.launchEnvironment["LAA_UI_TEST_APPEARANCE_SCHEME"] = "Light"
        app.launchEnvironment["LAA_UI_TEST_THEME_SUITE"] = "laa.appearance-test.\(UUID().uuidString)"
        app.launchArguments += ["-laa-mac-section", "today", "-laa-mac-window", "940x620", "-LAA_UI_TEST_ISOLATED_BRIDGE"]
        app.launchInLab()
        let fit = app.buttons["laa.mac.window.fit"].firstMatch
        XCTAssertTrue(fit.waitForExistence(timeout: 20))
        let window = app.windows.firstMatch
        let initial = window.frame
        fit.click()
        let moved = NSPredicate { _, _ in window.frame != initial }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: moved, object: nil)], timeout: 6), .completed)
        let frame = window.frame
        XCTAssertLessThanOrEqual(frame.width, 1441)
        XCTAssertLessThanOrEqual(frame.height, 901)
        XCTAssertTrue(app.staticTexts["laa.today.title"].exists)
        let shot = XCTAttachment(screenshot: window.screenshot())
        shot.name = "mac-fit-window-light"
        shot.lifetime = .keepAlways
        add(shot)
        fit.click()
        let restored = NSPredicate { _, _ in
            let current = window.frame
            return abs(current.minX - initial.minX) < 3 && abs(current.minY - initial.minY) < 3
                && abs(current.width - initial.width) < 3 && abs(current.height - initial.height) < 3
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: restored, object: nil)], timeout: 6), .completed)
        let geometry = XCTAttachment(string: "Before: \(initial)\nFit: \(frame)\nRestored: \(window.frame)")
        geometry.name = "mac-fit-window-frames"
        geometry.lifetime = .keepAlways
        add(geometry)
    }

    func testWorkProjectInspectorFitsWithSidebarAtOwnerWindowSizes() {
        for (width, height) in [(1280, 800), (1440, 900)] {
            let app = XCUIApplication()
            app.launchArguments += ["-LAA_WORK_PROJECT_FIXTURE", "detail", "-laa-mac-window", "\(width)x\(height)", "-LAA_UI_TEST_ISOLATED_BRIDGE"]
            app.launchInLab()
            defer { app.terminate() }
            let sidebar = app.descendants(matching: .any).matching(identifier: "laa.work.project.fixture.sidebar").firstMatch
            let reading = app.descendants(matching: .any).matching(identifier: "laa.work.project.reading").firstMatch
            let inspector = app.descendants(matching: .any).matching(identifier: "laa.work.project.inspector").firstMatch
            XCTAssertTrue(sidebar.waitForExistence(timeout: 15))
            XCTAssertTrue(reading.waitForExistence(timeout: 15))
            XCTAssertTrue(inspector.waitForExistence(timeout: 15), "Inspector missing at \(width)×\(height)")
            let window = app.windows.firstMatch.frame
            XCTAssertEqual(window.width, CGFloat(width), accuracy: 3)
            XCTAssertEqual(window.height, CGFloat(height), accuracy: 36) // AppKit title bar may be included.
            XCTAssertLessThan(sidebar.frame.maxX, reading.frame.minX)
            XCTAssertLessThan(reading.frame.midX, inspector.frame.minX)
            XCTAssertLessThanOrEqual(inspector.frame.maxX, window.maxX + 1)
        }
    }

    /// Chat keeps its list; the detail column says what to do rather than
    /// showing an empty conversation.
    func testChatStartsWithListAndEmptyDetail() {
        let app = launch("chats")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "laa.chats.list").firstMatch
            .waitForExistence(timeout: 30), "the chat list is missing")
        let empty = app.descendants(matching: .any).matching(identifier: "laa.mac.chats.empty").firstMatch
        let signIn = app.buttons["laa.bridge.pair"]
        XCTAssertTrue(empty.waitForExistence(timeout: 10) || signIn.exists,
                      "the detail column showed neither the empty state nor sign-in")
    }
}
#endif
