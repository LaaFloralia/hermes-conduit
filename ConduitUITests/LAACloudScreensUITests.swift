#if LAA_BUILD && os(iOS) && !targetEnvironment(macCatalyst)
import XCTest

/// One screenshot per main tab on the fixture dashboard, for the Xcode Cloud
/// HortensiaCloud scheme (project-cloud.yml). It replaces `laa-sim shots`,
/// which launched the same tabs with the same fixture arguments on a Mac mini
/// simulator before the 2026-12-09 owner decision removed it. No server, no
/// real Bridge: the arguments mirror hq/harness/sim-lab/sim-lab.json.
final class LAACloudScreensUITests: XCTestCase {
    private static let tabs = ["chats", "today", "studio", "work", "brain", "source", "usage"]

    func testDriveSearchOpensMatchedFile() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["CONDUIT_UITEST"] = "1"
        app.launchArguments += ["-CONDUIT_UITEST", "1",
                                "-CONDUIT_UI_TEST_CONNECTED_DASHBOARD", "https://conduit-ui-test.invalid",
                                "-CONDUIT_UI_TEST_PROFILES", "work,staging",
                                "-LAA_UI_TEST_ISOLATED_BRIDGE", "-LAA_UI_TEST_DRIVE_NO_SPEECH",
                                "-laa-tab", "chats", "-laa-search-fixture", "drive-file",
                                "-laa-assets-fixture", "normal", "-AppleLanguages", "(ja)", "-AppleLocale", "ja_JP"]
        app.launchInLab()
        defer { app.terminate() }
        let search = app.buttons["laa.chats.unifiedSearch"]
        XCTAssertTrue(search.waitForExistence(timeout: 30))
        search.tap()
        let result = app.buttons["unifiedSearch.result.drive:fixture"]
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        result.tap()

        // Listing metadata in the isolated Drive fixture names each file by ID.
        // The root and the search result itself never display this filename.
        let detail = app.descendants(matching: .any)["laa.drive.detail"].firstMatch
        XCTAssertTrue(detail.waitForExistence(timeout: 15))
        let filename = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "ultra_doc_2")).firstMatch
        XCTAssertTrue(filename.waitForExistence(timeout: 5))
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "drive-search-file-iphone16promax"
        shot.lifetime = .keepAlways
        add(shot)
    }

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
