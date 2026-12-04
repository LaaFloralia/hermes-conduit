#if LAA_BUILD && DEBUG
import XCTest

final class LAADocRulesAndStudioUITests: XCTestCase {
    func testLight() { check(style: "light") }
    #if !targetEnvironment(macCatalyst)
    func testDark() { check(style: "dark") }

    func testComposerClearsTabBarAndKeyboard() {
        let app = XCUIApplication()
        app.launchArguments = ["-laa-tab", "studio", "-LAA_UI_TEST_ISOLATED_BRIDGE", "-laa-studio-fixture", "grouped"]
        app.launchInLab()
        let field = screen(app, "laa.atelier.prompt")
        let submit = app.buttons["laa.atelier.submit"]
        let tabBar = app.buttons["laa.tabbar.app"]
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        XCTAssertTrue(tabBar.waitForExistence(timeout: 10))
        XCTAssertLessThanOrEqual(submit.frame.maxY, tabBar.frame.minY + 1)
        capture(app, "atelier-keyboard-closed")
        field.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
        XCTAssertLessThanOrEqual(submit.frame.maxY, keyboard.frame.minY + 1)
        capture(app, "atelier-keyboard-open")
    }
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
        let atelier = screen(app, "laa.atelier.screen.atelier")
        XCTAssertTrue(atelier.waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["laa.studio.work.fixture-image"].exists)
        let drive = app.buttons["studio.drive"]
        XCTAssertTrue(drive.waitForExistence(timeout: 15)); drive.tap()
        XCTAssertTrue(screen(app, "laa.atelier.screen.drive").waitForExistence(timeout: 15))
        let officialBucket = app.buttons["laa.drive.bucket.official"]
        XCTAssertTrue(officialBucket.waitForExistence(timeout: 15)); officialBucket.tap()
        XCTAssertTrue(app.buttons["laa.atelier.library.catalog"].exists)
        app.buttons["laa.atelier.section.works"].tap()
        XCTAssertTrue(screen(app, "laa.atelier.screen.works").waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["laa.studio.work.fixture-image"].waitForExistence(timeout: 15))
        let imagesFilter = app.buttons["laa.studio.filter.Images"].firstMatch
        XCTAssertTrue(imagesFilter.exists)
        imagesFilter.tap()
        XCTAssertFalse(app.buttons["laa.studio.work.70175325-5cf4-421f-8a6f-95beae8fca92"].exists)
        XCTAssertTrue(app.buttons["laa.studio.work.fixture-image"].exists)
        app.buttons["laa.studio.filter.all"].firstMatch.tap()
        capture(app, "studio-grouped-" + variant)
        openRules(app, menu: app.buttons["laa.studio.menu"].firstMatch, entry: "laa.studio.rules")
        capture(app, "studio-rules-" + variant)
        let back = app.buttons["BackButton"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 10)); back.tap()
        XCTAssertTrue(screen(app, "laa.atelier.screen.works").waitForExistence(timeout: 10))
        app.buttons["studio.drive"].tap()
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
    }

    private func screen(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }
}
#endif
