#if LAA_BUILD && os(iOS) && !targetEnvironment(macCatalyst)
import XCTest

/// Pictures of every screen that carries toolbar, header, composer, tab, card
/// or sheet controls, with the frame of each control beside the picture. It
/// only navigates and captures, so the same file runs on the version before a
/// design change and on the version after it. Synthetic fixtures only; needs
/// `scripts/laa/work-ui-fixture.mjs` and `scripts/laa/lab/capture-fixture.mjs`.
final class LAADesignSweepUITests: XCTestCase {
    private let env = ProcessInfo.processInfo.environment
    private var theme: String { env["LAA_SWEEP_THEME"] ?? "light" }
    private static let parent = "ses_c0c0c0c0c0c0c0c0"

    override func setUpWithError() throws {
        guard env["LAA_LAB_PORT"] != nil else { throw XCTSkip("Needs the lab fixtures (LAA_LAB_PORT)") }
        continueAfterFailure = true
    }

    func testPlan() {
        for section in ["schedule", "payments", "routine"] {
            run("plan-\(section)", ["-laa-tab", "today", "-laa-today-section", section, "-LAA_UI_TEST_TODAY_FIXTURE"])
        }
        for mode in ["week", "month", "year"] {
            run("plan-\(mode)", ["-laa-tab", "today", "-laa-today-mode", mode, "-LAA_UI_TEST_TODAY_FIXTURE"])
        }
    }

    func testFocus() {
        for section in ["goals", "alignment"] {
            run("focus-\(section)", ["-laa-tab", "focus", "-laa-focus-section", section, "-LAA_UI_TEST_FOCUS_FIXTURE"])
        }
    }

    func testChatControls() {
        let chat = ["-LAA_UI_TEST_BACKGROUND", "-LAA_CAPTURE_SURFACE", "chat", "-LAA_CAPTURE_KIND", "paper", "-LAA_FIXTURE_PUSH_CHAT",
                    "-LAA_FIXTURE_PROFILE", "laa-monet"]
        run("chat-working", chat + ["-LAA_V2_CHAT_FIXTURE", "typing", "-LAA_FIXTURE_STAFF_THINKING", "-LAA_FIXTURE_THINKING_SEED", "8",
                                    "-LAA_FIXTURE_WORKING_AGENTS", "3"])
        run("chat-keyboard", chat + ["-LAA_V2_CHAT_FIXTURE", "simple", "-LAA_FIXTURE_RUNTIME", "claude-opus-5-5,claude,high",
                                     "-LAA_FIXTURE_CHAT_MODELS", "several"]) { app in
            let field = app.textViews["composer.field"]
            guard field.waitForExistence(timeout: 15) else { return }
            field.tap(); field.typeText("寸法を確かめます")
        }
        run("chat-clarify", chat + ["-LAA_V2_CHAT_FIXTURE", "simple", "-LAA_FIXTURE_CLARIFY"])
        run("group-chrome", ["-LAA_UI_TEST_BACKGROUND", "-LAA_CAPTURE_SURFACE", "group", "-LAA_V2_CHAT_FIXTURE", "rich",
                             "-LAA_CAPTURE_KIND", "paper", "-LAA_FIXTURE_ALL_STAFF_CHROME"])
    }

    func testCall() {
        run("call-before", ["-laa-staff-call-fixture"] + (theme == "dark" ? ["-laa-dark"] : []))
        run("call-active", ["-laa-staff-call-fixture"] + (theme == "dark" ? ["-laa-dark"] : [])) { app in
            let call = app.buttons["laa.employee.call"]
            guard call.waitForExistence(timeout: 10) else { return }
            call.tap()
            _ = app.buttons["laa.call.end"].waitForExistence(timeout: 10)
        }
        run("player", ["-LAA_REFERENCE_MOTION", "player"])
    }

    func testWorkDetail() {
        let work = ["-laa-tab", "work", "-laa-work-section", "sessions"]
        run("work-sessions-tree", work) { app in
            _ = app.staticTexts["work.session.\(Self.parent)"].firstMatch.waitForExistence(timeout: 20)
        }
        // The first frame after the tap: the fixture holds the children read
        // for six seconds, so an early pill came from what the list knew.
        let app = launch(work)
        let row = app.descendants(matching: .any)["work.session.\(Self.parent)"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        var swipes = 0
        while !row.isHittable && swipes < 6 { app.swipeUp(); swipes += 1 }
        row.tap()
        let opened = Date()
        let pill = app.descendants(matching: .any)["work.working"].firstMatch
        let shown = pill.waitForExistence(timeout: 12)
        let wait = Date().timeIntervalSince(opened)
        note("work-pill-wait-\(theme)", shown ? String(format: "%.2f", wait) : "missing")
        capture(app, "work-detail-first")
        Thread.sleep(forTimeInterval: 7)
        capture(app, "work-detail-settled")
        app.terminate()

        run("work-launcher", work) { app in
            let new = app.buttons.matching(NSPredicate(format: "label IN %@", ["New", "新規", "Newメニュー"])).firstMatch
            if new.waitForExistence(timeout: 15) { new.tap() }
        }
    }

    func testSheets() {
        for id in ["settings.appearance", "settings.chat", "settings.models", "settings.notifications", "settings.usage"] {
            run("sheet-" + id.replacingOccurrences(of: ".", with: "-"), ["-laa-tab", "work"]) { app in
                app.openLAASettings()
                let row = app.descendants(matching: .any)[id].firstMatch
                var swipes = 0
                while !(row.exists && row.isHittable) && swipes < 6 { app.swipeUp(); swipes += 1 }
                if row.exists && row.isHittable { row.tap() }
            }
        }
        run("sheet-search", ["-laa-tab", "chats", "-LAA_UI_TEST_CHATS", "-laa-search-fixture", "results"]) { app in
            let search = app.buttons["laa.chats.unifiedSearch"]
            if search.waitForExistence(timeout: 15) { search.tap() }
        }
        run("sheet-account-card", ["-laa-tab", "chats", "-LAA_UI_TEST_CHATS"]) { app in
            let entry = app.laaSettingsEntry
            if entry.waitForExistence(timeout: 15) { entry.tap() }
        }
        run("studio-home", ["-laa-tab", "studio", "-laa-studio-fixture", "v2"])
        run("drive-home", ["-laa-tab", "studio", "-laa-studio-fixture", "v2", "-laa-assets-fixture", "normal"]) { app in
            let drive = app.buttons["studio.drive"]
            if drive.waitForExistence(timeout: 15) { drive.tap() }
        }
    }

    // MARK: - Helpers

    private func launch(_ arguments: [String]) -> XCUIApplication {
        let port = env["LAA_LAB_PORT"]!
        let app = XCUIApplication()
        app.launchArguments = ["-LAA_UI_TEST_ISOLATED_BRIDGE", "-LAA_UI_TEST_WORK_FIXTURE_PORT", port, "-LAA_UI_TEST_CLEAR_WORK_STORE",
                               "-CONDUIT_UI_TEST_CONNECTED_DASHBOARD", "https://lab-capture.invalid",
                               "-conduit.themePreference", theme, "-AppleLanguages", "(ja)", "-AppleLocale", "ja_JP"]
            + (theme == "dark" ? ["-LAA_V2_DARK"] : []) + arguments
        app.launchEnvironment["CONDUIT_UITEST"] = "1"
        app.launchEnvironment["LAA_BRIDGE_DEFAULT_ADDRESS"] = "http://127.0.0.1:\(port)"
        app.launchInLab()
        return app
    }

    private func run(_ name: String, _ arguments: [String], _ steps: (XCUIApplication) -> Void = { _ in }) {
        let app = launch(arguments)
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30), "\(name) did not open")
        Thread.sleep(forTimeInterval: 3)
        steps(app)
        Thread.sleep(forTimeInterval: 2)
        capture(app, name)
        app.terminate()
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "sweep-\(name)-\(theme)"
        shot.lifetime = .keepAlways
        add(shot)
        guard let root = try? app.snapshot() else { return }
        var rows: [String] = []
        func walk(_ node: XCUIElementSnapshot) {
            if [.button, .menuButton, .popUpButton, .switch, .textField, .textView, .image].contains(node.elementType), !node.frame.isEmpty {
                let f = node.frame
                rows.append(String(format: "%d\t%.1f\t%.1f\t%.1f\t%.1f\t%@\t%@", node.elementType.rawValue, f.minX, f.minY, f.width, f.height,
                                   node.identifier, node.label.replacingOccurrences(of: "\n", with: " ")))
            }
            node.children.forEach(walk)
        }
        walk(root)
        note("frames-\(name)-\(theme)", rows.joined(separator: "\n"))
    }

    private func note(_ name: String, _ text: String) {
        let item = XCTAttachment(string: text)
        item.name = name
        item.lifetime = .keepAlways
        add(item)
    }
}
#endif
