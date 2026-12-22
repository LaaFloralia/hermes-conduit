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

    private func check(_ condition: Bool, _ message: String, _ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        if !condition {
            let attachment = XCTAttachment(string: app.debugDescription)
            attachment.name = "debug-\(message)"; attachment.lifetime = .keepAlways; add(attachment)
        }
        XCTAssertTrue(condition, message, file: file, line: line)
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
        let row = app.buttons["settings.auto-me"]; check(reveal(row, in: app), "auto-me row", app); row.tap()
        check(any(app, "settings.auto-me.detail").waitForExistence(timeout: 10), "auto-me detail", app)
        let toggle = app.switches["settings.auto-me.enabled"]; check(toggle.waitForExistence(timeout: 10), "auto-me toggle", app)
        let initial = switchIsOn(toggle)
        defer { if switchIsOn(toggle) != initial { toggle.tap() } }
        toggle.tap()
        check(switchIsOn(toggle) != initial, "Auto ME toggle flips", app)
        let optInNote = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "opt-in")).firstMatch
        check(optInNote.waitForExistence(timeout: 10), "opt-in note", app)
        let manualNote = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "manual model and effort selection always wins")).firstMatch
        check(manualNote.exists, "manual priority note", app)
        let unsupportedNote = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Unsupported gateways keep using your current settings")).firstMatch
        check(unsupportedNote.exists, "unsupported gateway note", app)
        capture("settings-auto-me")
        let examples = app.buttons["settings.auto-me.examples"].exists ? app.buttons["settings.auto-me.examples"] : app.buttons["Examples"]
        check(reveal(examples, in: app), "examples disclosure", app); examples.tap()
        let design = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Design · UI · 3D", "Thorough")).firstMatch
        check(design.waitForExistence(timeout: 10), "design example label", app)
        check(design.label.contains("Thorough"), "design request tier: \(design.label)", app)
        check(!design.label.contains("GPT 6.3 Astra"), "design example has no model claim: \(design.label)", app)
        check(!design.label.contains("High"), "design example has no effort claim: \(design.label)", app)
        let quick = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Small Talk · Default", "Standard")).firstMatch
        check(reveal(quick, in: app), "quick example label", app)
        check(quick.label.contains("Standard"), "quick request tier: \(quick.label)", app)
        capture("settings-auto-me-examples")
    }

    func testSessionMatrixRows() {
        let app = openSettings()
        let row = app.buttons["settings.session-matrix"]; check(reveal(row, in: app), "matrix row", app); row.tap()
        check(any(app, "settings.session-matrix.detail").waitForExistence(timeout: 10), "matrix detail", app)
        check(any(app, "settings.session-matrix.table").exists, "matrix table", app)
        let expected: [(String, String, String, String, String)] = [
            ("標準（実装・調査・日本語）", "Helium High", "DS1214 High", "Standard", "preset-helium-ds1214"),
            ("デザイン・UI・3D・Studio", "Helium High", "Astra High (design)", "Design & Astra", "preset-helium-astra"),
            ("セキュリティ・設計（L）", "Neon High", "DS1214 High", "Pro Eco", "preset-neon-ds1214"),
            ("難所・重大（Hard / Critical）", "Neon XHigh", "DS1214 Max", "Flagship", "preset-neon-astra-helium"),
            ("トレード・Gazania（Apex）", "Carbon High", "DS1214 Max", "Carbon", "preset-carbon-astra-helium")
        ]
        for (title, main, sub, presetTitle, preset) in expected {
            for text in [title, main, sub, presetTitle, preset] {
                let match = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@ OR label CONTAINS %@", text, text)).firstMatch
                check(match.exists, "matrix \(text)", app)
            }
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
        let row = app.buttons["settings.staff-models"]; check(reveal(row, in: app), "staff-models row", app); row.tap()
        check(any(app, "laa.staffModels").waitForExistence(timeout: 10), "staff-models sheet", app)
        let picker = app.segmentedControls["laa.staffModels.channel"]; check(picker.waitForExistence(timeout: 10), "channel picker", app)
        check(picker.buttons.count == 2, "two channels", app)
        for label in ["チャット", "電話"] { check(picker.buttons[label].exists, "channel \(label)", app) }
        check(picker.buttons["チャット"].isSelected, "chat selected", app)
        check(any(app, "laa.staffModels.scope").exists, "scope menu", app)
        check(any(app, "laa.staffModels.laa-monet.row").waitForExistence(timeout: 10), "monet row", app)
        checkActiveScope(app, model: "Gemini 4 Neon", effort: "XHigh", defaultContains: ["現在と同じ"], defaultExcludes: [])
        capture("settings-staff-models-chat")
        picker.buttons["電話"].tap()
        let callSelected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == true"), object: picker.buttons["電話"])
        check(XCTWaiter.wait(for: [callSelected], timeout: 10) == .completed, "call selected", app)
        checkActiveScope(app, model: "Gemini 4 Carbon", effort: "High", defaultContains: ["Gemini 4 Neon", "xhigh"], defaultExcludes: ["現在と同じ"])
        check((any(app, "laa.staffModels.scope").value as? String) == "現在", "scope value 現在", app)
        capture("settings-staff-models-call")
        app.buttons["laa.staffModels.close"].tap()
    }

    private func checkActiveScope(_ app: XCUIApplication, model: String, effort: String, defaultContains: [String], defaultExcludes: [String]) {
        check(app.staticTexts["現在の設定"].exists, "now caption", app)
        let modelPicker = any(app, "laa.staffModels.laa-monet.model")
        check(modelPicker.waitForExistence(timeout: 10), "model picker", app)
        let modelValue = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", model), object: modelPicker)
        check(XCTWaiter.wait(for: [modelValue], timeout: 10) == .completed, "model value \(model): \(String(describing: modelPicker.value))", app)
        let effortPicker = any(app, "laa.staffModels.laa-monet.effort")
        check(effortPicker.waitForExistence(timeout: 10), "effort picker", app)
        let effortValue = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", effort), object: effortPicker)
        check(XCTWaiter.wait(for: [effortValue], timeout: 10) == .completed, "effort value \(effort): \(String(describing: effortPicker.value))", app)
        let def = any(app, "laa.staffModels.laa-monet.default")
        check(def.waitForExistence(timeout: 10), "default block", app)
        if let first = defaultContains.first {
            let defReady = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", first), object: def)
            check(XCTWaiter.wait(for: [defReady], timeout: 10) == .completed, "default contains \(first): \(def.label)", app)
        }
        check(def.label.contains("デフォルト"), "default caption: \(def.label)", app)
        for text in defaultContains { check(def.label.contains(text), "default contains \(text): \(def.label)", app) }
        for text in defaultExcludes { check(!def.label.contains(text), "default excludes \(text): \(def.label)", app) }
    }
}
#endif
