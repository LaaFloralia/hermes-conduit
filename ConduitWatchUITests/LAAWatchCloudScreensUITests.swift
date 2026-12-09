import XCTest

/// Apple Watch screen captures for the Xcode Cloud HortensiaWatchCapture scheme
/// (project-cloud.yml): the Watch app's fixture lab mode, no phone, no Hermes.
/// It never taps Talk or Call.
final class LAAWatchCloudScreensUITests: XCTestCase {
    func testWatchScreens() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-laa-watch-lab", "-AppleLanguages", "(ja)", "-AppleLocale", "ja_JP"]
        app.launch()
        XCTAssertTrue(app.buttons["watch.home.talk"].waitForExistence(timeout: 30))
        shot(app, "home")
        let staff = app.buttons["watch.home.staff.monet"]
        XCTAssertTrue(staff.waitForExistence(timeout: 10))
        staff.tap()
        XCTAssertTrue(app.buttons["watch.employee.talk"].waitForExistence(timeout: 15))
        shot(app, "employee")
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "watch-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
