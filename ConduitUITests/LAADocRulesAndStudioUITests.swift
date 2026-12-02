#if LAA_BUILD && DEBUG
import XCTest

final class LAADocRulesAndStudioUITests: XCTestCase {
    func testLight() { check(style: "light") }
    #if !targetEnvironment(macCatalyst)
    func testDark() { check(style: "dark") }
    #endif

    private func check(style: String) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-laa-tab", "studio", "-LAA_UI_TEST_ISOLATED_BRIDGE", "-laa-studio-fixture", "grouped",
                               "-laa-assets-fixture", "browse", "-laa-doc-rules-fixture", "-conduit.themePreference", style]
        app.launchInLab()
        defer { app.terminate() }
        #if targetEnvironment(macCatalyst)
        let macStudio = app.buttons["laa.mac.section.studio"]
        XCTAssertTrue(macStudio.waitForExistence(timeout: 30)); macStudio.click()
        let variant = "mac-" + style
        #else
        let variant = style
        #endif
        let studioMenu = app.buttons["laa.studio.menu"].firstMatch
        XCTAssertTrue(studioMenu.waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["laa.studio.work.fixture-image"].exists)
        let openAllWorks = app.buttons["laa.studio.openAllWorks"].firstMatch
        XCTAssertTrue(openAllWorks.waitForExistence(timeout: 15))
        openAllWorks.tap()
        XCTAssertTrue(app.buttons["laa.studio.work.fixture-image"].waitForExistence(timeout: 15))
        let imagesFilter = app.buttons["laa.studio.filter.Images"].firstMatch
        XCTAssertTrue(imagesFilter.exists)
        imagesFilter.tap()
        XCTAssertFalse(app.buttons["laa.studio.work.fixture-doc"].exists)
        XCTAssertTrue(app.buttons["laa.studio.work.fixture-image"].exists)
        app.buttons["laa.studio.filter.all"].firstMatch.tap()
        capture(app, "studio-grouped-" + variant)
        app.buttons["Done"].firstMatch.tap()
        openRules(app, menu: studioMenu, entry: "laa.studio.rules")
        capture(app, "studio-rules-" + variant)
        app.buttons["Done"].firstMatch.tap()
        #if targetEnvironment(macCatalyst)
        app.buttons["laa.mac.section.drive"].click()
        #else
        app.buttons["studio.drive"].tap()
        #endif
        let driveMenu = app.descendants(matching: .any).matching(identifier: "laa.drive.browser.menu").firstMatch
        openRules(app, menu: driveMenu, entry: "laa.drive.rules")
        capture(app, "drive-rules-" + variant)
    }

    private func openRules(_ app: XCUIApplication, menu: XCUIElement, entry: String) {
        XCTAssertTrue(menu.waitForExistence(timeout: 20)); menu.tap()
        let button = app.descendants(matching: .any).matching(identifier: entry).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 15)); button.tap()
        let rendered = app.descendants(matching: .any).matching(identifier: "laa.doc.rules.body").firstMatch
        XCTAssertTrue(rendered.waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["Retry"].exists)
        XCTAssertTrue(app.buttons["Done"].firstMatch.exists)
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }
}
#endif
