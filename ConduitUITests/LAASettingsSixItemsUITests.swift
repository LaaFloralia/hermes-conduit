#if LAA_BUILD
import XCTest

/// Fixture-backed UI tests for the six Settings items; no live bridge, writes restored.
final class LAASettingsSixItemsUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["CONDUIT_UITEST": "1", "LAA_BRIDGE_DEFAULT_ADDRESS": "http://127.0.0.1:1"]
        app.launchArguments = ["-AppleLanguages", "(en)", "-conduit.appLanguage", "en", "-conduit.themePreference", "light",
            "-CONDUIT_UI_TEST_CONNECTED_DASHBOARD", "https://chats-ui-test.invalid", "-LAA_UI_TEST_ISOLATED_BRIDGE",
            "-LAA_UI_TEST_CHATS", "-LAA_UI_TEST_STAFF_MODELS", "-laa-tab", "work"]
        app.launchInLab()
        return app
    }

    private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }

    private func openSettings() -> XCUIApplication {
        let app = launch(); app.openLAASettings()
        XCTAssertTrue(app.buttons["settings.chat"].waitForExistence(timeout: 15)); return app
    }

    private func any(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }

    /// Bounded small drags until the element exists and is hittable.
    private func reveal(_ element: XCUIElement, in app: XCUIApplication, maxSwipes: Int = 20) -> Bool {
        for _ in 0...maxSwipes {
            if element.exists && element.isHittable { return true }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
            start.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)))
        }
        return element.exists && element.isHittable
    }

    private func switchIsOn(_ element: XCUIElement) -> Bool {
        let value = element.value as? String
        return value == "1" || (value == nil && (element.value as? Bool) == true)
    }

    /// Baseline-compatible Settings root capture with a neutral name.
    func testSettingsRootScreenshot() {
        _ = openSettings(); capture("settings-root")
    }

    /// Candidate-only: the six new Settings items are present.
    func testSettingsSixItemsPresent() {
        let app = openSettings()
        let ids = ["settings.staff-models", "settings.staff-directory", "settings.auto-me",
                   "settings.session-matrix", "settings.input-text-size", "settings.chat-text-size"]
        for id in ids { XCTAssertTrue(any(app, id).exists, id) }
        capture("settings-six-items")
    }

    func testTypographySizeSteps() {
        let app = openSettings()
        let labels = ["Smallest", "Smaller", "Default", "Larger", "Largest"]
        for id in ["settings.input-text-size", "settings.chat-text-size"] {
            let slider = app.sliders[id]
            XCTAssertTrue(reveal(slider, in: app), id)
            let initial = slider.value as? String
            XCTAssertTrue(labels.contains(initial ?? ""), "\(id) initial: \(initial ?? "nil")")
            defer {
                if let initial, let index = labels.firstIndex(of: initial) {
                    _ = reveal(slider, in: app); slider.adjust(toNormalizedSliderPosition: CGFloat(index) / 4.0)
                }
            }
            for (index, label) in labels.enumerated() {
                slider.adjust(toNormalizedSliderPosition: CGFloat(index) / 4.0)
                XCTAssertEqual(slider.value as? String, label, "\(id) step \(index)")
            }
            capture("settings-typography-\(id)")
        }
        for id in ["settings.typography.input", "settings.typography.display"] { XCTAssertTrue(app.staticTexts[id].exists, id) }
    }

    func testAutoMEToggleAndExamples() {
        let app = openSettings()
        let row = app.buttons["settings.auto-me"]; XCTAssertTrue(reveal(row, in: app)); row.tap()
        XCTAssertTrue(any(app, "settings.auto-me.detail").waitForExistence(timeout: 10))
        let toggle = app.switches["settings.auto-me.enabled"]; XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        let initial = switchIsOn(toggle)
        defer { if switchIsOn(toggle) != initial { toggle.tap() } }
        toggle.tap()
        XCTAssertNotEqual(switchIsOn(toggle), initial, "Auto ME toggle flips")
        capture("settings-auto-me")
        let examples = any(app, "settings.auto-me.examples"); XCTAssertTrue(reveal(examples, in: app)); examples.tap()
        XCTAssertTrue(reveal(any(app, "settings.auto-me.example.design"), in: app))
        capture("settings-auto-me-examples")
    }

    func testSessionMatrixRows() {
        let app = openSettings()
        let row = app.buttons["settings.session-matrix"]; XCTAssertTrue(reveal(row, in: app)); row.tap()
        XCTAssertTrue(any(app, "settings.session-matrix.detail").waitForExistence(timeout: 10))
        XCTAssertTrue(any(app, "settings.session-matrix.table").exists)
        let expected: [(String, String)] = [("standard", "Helium High"), ("design", "Astra High (design)"),
            ("security", "Neon High"), ("critical", "Neon XHigh"), ("trading", "Carbon High")]
        for (id, needle) in expected {
            let row = any(app, "settings.session-matrix.row.\(id)")
            XCTAssertTrue(row.waitForExistence(timeout: 5), id); XCTAssertTrue(row.label.contains(needle), "\(id): \(row.label)")
        }
        capture("settings-session-matrix")
    }

    func testStaffDirectory() {
        let app = openSettings()
        let row = app.buttons["settings.staff-directory"]; XCTAssertTrue(reveal(row, in: app)); row.tap()
        XCTAssertTrue(any(app, "settings.directory").waitForExistence(timeout: 10))
        let first = app.buttons["settings.directory.monet"]; XCTAssertTrue(first.waitForExistence(timeout: 5)); first.tap()
        XCTAssertTrue(any(app, "laa.staff.intro").waitForExistence(timeout: 10)); XCTAssertTrue(any(app, "laa.staff.intro.motto").exists)
        capture("settings-staff-intro")
        app.buttons["laa.staff.intro.close"].tap()
        let regular: [(String, String)] = [("monet", "Monet"), ("cmo", "Flora"), ("cfo", "Morgan"), ("cpo", "Kepler"),
            ("cto", "Ada"), ("clo", "Solon"), ("cso", "Talos"), ("design", "Iris"), ("researcher", "Fermi"),
            ("reviewer", "Veritas"), ("argus", "Argus"), ("cro", "Shannon")]
        for (id, name) in regular {
            let item = app.buttons["settings.directory.\(id)"]
            XCTAssertTrue(reveal(item, in: app), id); XCTAssertTrue(item.label.contains(name), "\(id): \(item.label)")
        }
        let isolated = app.buttons["settings.directory.monet-uncensored"]; XCTAssertTrue(reveal(isolated, in: app))
        XCTAssertTrue(isolated.label.contains("Monet（無検閲）"), isolated.label)
        XCTAssertTrue(reveal(app.staticTexts["Isolated"], in: app))
        capture("settings-staff-directory")
    }

    func testStaffModels() {
        let app = openSettings()
        let row = app.buttons["settings.staff-models"]; XCTAssertTrue(reveal(row, in: app)); row.tap()
        XCTAssertTrue(any(app, "laa.staffModels").waitForExistence(timeout: 10)); let picker = app.segmentedControls["laa.staffModels.channel"]; XCTAssertTrue(picker.waitForExistence(timeout: 10))
        XCTAssertEqual(picker.buttons.count, 2); for label in ["チャット", "電話"] { XCTAssertTrue(picker.buttons[label].exists, label) }
        XCTAssertTrue(picker.buttons["チャット"].isSelected)
        XCTAssertTrue(any(app, "laa.staffModels.scope").exists); XCTAssertTrue(any(app, "laa.staffModels.laa-monet.row").waitForExistence(timeout: 10))
        for suffix in ["now", "default"] { XCTAssertTrue(any(app, "laa.staffModels.laa-monet.\(suffix)").exists, suffix) }
        capture("settings-staff-models-chat")
        picker.buttons["電話"].tap()
        let callSelected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == true"), object: picker.buttons["電話"])
        XCTAssertEqual(XCTWaiter.wait(for: [callSelected], timeout: 10), .completed)
        XCTAssertTrue(any(app, "laa.staffModels.laa-monet.now").waitForExistence(timeout: 10)); XCTAssertTrue(any(app, "laa.staffModels.laa-monet.default").exists)
        XCTAssertEqual(any(app, "laa.staffModels.scope").value as? String, "現在")
        capture("settings-staff-models-call")
        app.buttons["laa.staffModels.close"].tap()
    }
}
#endif
