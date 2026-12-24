#if LAA_BUILD
import XCTest

/// The composer's model and effort pickers show what Hermes reports for each
/// employee's running agent, and a hollow mark for what it does not report; each
/// opens its own menu and changes this chat only (owner, 2026-11-12).
final class LAAChatRuntimeChipUITests: XCTestCase {
    private func launch(profile: String, runtime: String?, dark: Bool = false, models: String? = nil, offline: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-LAA_UI_TEST_BACKGROUND", "-LAA_V2_CHAT_FIXTURE", "simple",
                               "-LAA_CAPTURE_SURFACE", "chat", "-LAA_CAPTURE_KIND", "paper",
                               "-LAA_FIXTURE_PUSH_CHAT", "-LAA_FIXTURE_PROFILE", profile]
            + (runtime.map { ["-LAA_FIXTURE_RUNTIME", $0] } ?? []) + (dark ? ["-LAA_V2_DARK"] : [])
            + (models.map { ["-LAA_FIXTURE_CHAT_MODELS", $0] } ?? [])
            + (offline ? ["-LAA_GROUPS_STATE", "offline"] : [])
        app.launchInLab()
        XCTAssertTrue(app.staticTexts["fixture.capture.ready"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.textViews["composer.field"].waitForExistence(timeout: 15))
        return app
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }

    private func any(_ id: String, _ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func chipValue(_ app: XCUIApplication) -> String {
        let model = any("composer.runtime.model", app)
        let effort = any("composer.runtime.effort", app)
        XCTAssertTrue(model.waitForExistence(timeout: 10))
        XCTAssertTrue(effort.exists)
        let field = app.textViews["composer.field"]
        XCTAssertGreaterThanOrEqual(model.frame.minY, field.frame.maxY - 1, "the pickers sit in the row under the field")
        XCTAssertEqual(model.frame.midY, effort.frame.midY, accuracy: 1, "the two capsules share a line")
        XCTAssertEqual(model.frame.height, effort.frame.height, accuracy: 1, "and a height")
        XCTAssertLessThanOrEqual(model.frame.maxX, effort.frame.minX, "the effort follows the model")
        return (model.value as? String ?? "") + " · " + (effort.value as? String ?? "")
    }

    private func menuRow(_ name: String, _ app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", name, name + ",")).firstMatch
    }

    private func dismissMenu(_ app: XCUIApplication) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
        Thread.sleep(forTimeInterval: 0.6)
    }

    private func waitValue(_ element: XCUIElement, _ value: String) {
        expectation(for: NSPredicate(format: "value == %@", value), evaluatedWith: element)
        waitForExpectations(timeout: 10)
    }

    /// The harness first (owner, 2026-11-26): the capsule ahead of the model
    /// names what runs this chat's Hermes provider; the model menu lists only
    /// that harness's models; another harness's model is picked in its own
    /// submenu and switches this chat through Hermes, read back.
    func testHarnessCapsuleLeadsAndNarrowsTheModels() {
        for dark in [false, true] {
            let app = launch(profile: "laa-monet", runtime: "gemini-4-neon,laa-agy,high", dark: dark, models: "harness")
            let harness = any("composer.runtime.harness", app), model = any("composer.runtime.model", app)
            let effort = any("composer.runtime.effort", app)
            XCTAssertTrue(harness.waitForExistence(timeout: 10))
            waitValue(harness, "Antigravity")
            waitValue(model, "Gemini 4 Neon")
            XCTAssertEqual(harness.label, "Harness")
            XCTAssertEqual(harness.frame.midY, model.frame.midY, accuracy: 1, "the harness sits on the model's line")
            XCTAssertEqual(harness.frame.height, model.frame.height, accuracy: 1, "at the model's height")
            XCTAssertLessThanOrEqual(harness.frame.maxX, model.frame.minX, "and leads it")
            XCTAssertLessThanOrEqual(model.frame.maxX, effort.frame.minX)
            capture(app, "chat-harness-\(dark ? "dark" : "light")")
            guard !dark else { app.terminate(); continue }

            model.tap()
            XCTAssertTrue(menuRow("Gemini 4 Neon", app).waitForExistence(timeout: 5))
            XCTAssertFalse(menuRow("Opus 5.5", app).exists, "the model menu lists the running harness's models only")
            dismissMenu(app)

            harness.tap()
            // One level: each harness is a heading over its own models.
            for name in ["Antigravity", "Hermes", "DSH", "Claude Code"] {
                XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", name))
                    .firstMatch.waitForExistence(timeout: 5), name)
            }
            capture(app, "chat-harness-menu")
            // A menu row does not carry its identifier into the tree on iOS:
            // found by identifier where present, else by label.
            let opus = app.buttons.matching(NSPredicate(
                format: "identifier == %@ OR (label CONTAINS %@ AND NOT (identifier BEGINSWITH %@))",
                "composer.runtime.harness.claudeCode.claude-opus-5-5", "Opus 5.5", "composer.runtime.model")).firstMatch
            if !opus.waitForExistence(timeout: 5) {
                let tree = XCTAttachment(string: app.debugDescription)
                tree.name = "tree-chat-harness-menu"; tree.lifetime = .keepAlways; add(tree)
                XCTFail("no Opus row under Claude Code"); app.terminate(); return
            }
            opus.tap()
            waitValue(model, "Claude Opus 5.5")
            waitValue(harness, "Claude Code")
            capture(app, "chat-harness-switched")
            app.terminate()
        }
    }

    func testAstraSwitchReacquiresEffortsAndSwitchesBack() {
        let app = launch(profile: "laa-monet", runtime: "claude-mythos-5-2,claude,high", models: "astra")
        let model = any("composer.runtime.model", app)
        let effort = any("composer.runtime.effort", app)
        capture(app, "mythos-before-switch")
        model.tap()
        let astra = menuRow("GPT 6.2 Astra", app)
        XCTAssertTrue(astra.waitForExistence(timeout: 5)); astra.tap()
        waitValue(model, "GPT 6.2 Astra")
        effort.tap()
        let xhigh = menuRow("XHigh", app)
        XCTAssertTrue(xhigh.waitForExistence(timeout: 5))
        XCTAssertFalse(menuRow("Max", app).exists, "Effort Max is forbidden and hidden in the effort menu")
        XCTAssertFalse(menuRow("Ultra", app).exists)
        capture(app, "astra-efforts-after-switch")
        xhigh.tap(); waitValue(effort, "XHigh")
        capture(app, "astra-xhigh-saved")
        model.tap(); menuRow("Mythos 5.2", app).tap()
        let confirm = app.buttons["切り替える"]
        if confirm.waitForExistence(timeout: 3) { confirm.tap() }
        waitValue(model, "Claude Mythos 5.2")
        effort.tap(); menuRow("High", app).tap(); waitValue(effort, "High")
        app.terminate()
    }

    /// Every model's name whole (owner, 2026-11-14): the longest Claude name
    /// with Ultra Code leaves no room beside + and Send, so the capsules
    /// take their own line above them; none is cut or off screen.
    func testLongNamesTakeTheirOwnLineWhole() {
        let app = launch(profile: "laa-monet", runtime: "claude-mythos-5-2,claude,ultracode", dark: true, models: "astra")
        let model = any("composer.runtime.model", app)
        XCTAssertTrue(model.waitForExistence(timeout: 10))
        waitValue(model, "Claude Mythos 5.2")
        let effort = any("composer.runtime.effort", app), action = any("composer.action", app)
        let attach = any("composer.attach", app), window = app.windows.firstMatch.frame
        XCTAssertTrue(action.exists && attach.exists)
        for element in [model, effort, action, attach] {
            XCTAssertGreaterThanOrEqual(element.frame.minX, window.minX)
            XCTAssertLessThanOrEqual(element.frame.maxX, window.maxX)
        }
        XCTAssertLessThanOrEqual(model.frame.maxX, effort.frame.minX, "the effort follows the model")
        // On a wide phone the whole row fits on one line; on a narrower one
        // the capsules move to their own line above + and Send. Either way
        // the name stays whole.
        if abs(model.frame.midY - attach.frame.midY) > 1 {
            XCTAssertLessThan(model.frame.maxY, attach.frame.minY + 1, "the capsules sit on their own line above +")
        } else {
            XCTAssertLessThanOrEqual(attach.frame.maxX, model.frame.minX, "+ leads the one line")
            XCTAssertLessThanOrEqual(effort.frame.maxX, action.frame.minX, "Send ends the one line")
        }
        XCTAssertEqual(attach.frame.midY, action.frame.midY, accuracy: 1, "+ and Send share the line under them")
        capture(app, "long-name-own-line")
        app.terminate()
    }

    func testKeyboardKeepsComposerControlsAboveKeyboard() {
        let app = launch(profile: "laa-monet", runtime: "gpt-6.2-astra,openai-codex,xhigh", models: "astra")
        let field = app.textViews["composer.field"]
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        field.typeText("今ってssdつながってる？")
        capture(app, "keyboard-composer-controls")
        let keyboardTop = app.keyboards.firstMatch.frame.minY
        let window = app.windows.firstMatch.frame
        for id in ["composer.action", "composer.attach", "composer.runtime.model", "composer.runtime.effort"] {
            let control = any(id, app)
            XCTAssertTrue(control.isHittable, id)
            XCTAssertLessThanOrEqual(control.frame.maxY, keyboardTop, id)
            XCTAssertLessThanOrEqual(control.frame.maxX, window.maxX, "\(id) stays on screen")
        }
        let header = app.buttons["laa.employee.header"]
        // The compact header floats over the transcript (owner, 2026-11-13):
        // it stays on screen above the keyboard and takes no row of its own.
        XCTAssertTrue(header.isHittable, "the mascot and name stay in view with the keyboard up")
        // The owner enlarged the mascot from 56 to 78 pt (235f474d, 415086d8).
        // Keep the prior budget for the rest of the heading (the name pill).
        XCTAssertLessThan(header.frame.height, 78 + (100 - 56), "the compact mascot and name")
        XCTAssertLessThan(any("chat.transcript", app).frame.minY, header.frame.maxY, "the transcript runs under the header")
        app.terminate()
    }

    func testOfflineMultilineKeyboardKeepsControls() {
        let app = launch(profile: "laa-monet", runtime: "gpt-6.2-astra,openai-codex,xhigh", models: "astra", offline: true)
        let field = app.textViews["composer.field"]
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        field.typeText("1\n2\n3\n4\n5\n6\n7\n8\n9\n10")
        capture(app, "offline-multiline-keyboard-controls")
        let keyboardTop = app.keyboards.firstMatch.frame.minY
        for id in ["composer.action", "composer.attach", "composer.runtime.model", "composer.runtime.effort"] {
            let control = any(id, app)
            XCTAssertTrue(control.isHittable, id)
            XCTAssertLessThanOrEqual(control.frame.maxY, keyboardTop, id)
        }
        app.terminate()
    }

    func testFailedPreviewKeepsControlsAndDraftOnRecovery() {
        let app = XCUIApplication()
        app.launchArguments = ["-LAA_UI_TEST_BACKGROUND", "-LAA_V2_CHAT_FIXTURE", "simple",
            "-LAA_CAPTURE_SURFACE", "chat", "-LAA_CAPTURE_KIND", "paper", "-LAA_FIXTURE_PUSH_CHAT",
            "-LAA_FIXTURE_PROFILE", "laa-monet", "-LAA_FIXTURE_PREVIEW_FAILED"]
        app.launchInLab()
        let field = app.textViews["laa.chats.preview.composer"]
        XCTAssertTrue(field.waitForExistence(timeout: 30))
        field.tap(); field.typeText("saved draft")
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        let keyboardTop = app.keyboards.firstMatch.frame.minY
        for id in ["laa.chats.preview.runtime.model", "laa.chats.preview.runtime.effort", "laa.chats.preview.send"] {
            let control = any(id, app)
            XCTAssertTrue(control.exists)
            XCTAssertLessThanOrEqual(control.frame.maxY, keyboardTop)
        }
        XCTAssertFalse(any("laa.chats.preview.send", app).isEnabled)
        XCTAssertTrue(any("laa.chats.preview.retry", app).isHittable)
        capture(app, "failed-preview-keyboard-controls")
        app.buttons["fixture.preview.recover"].tap()
        let liveField = app.textViews["composer.field"]
        XCTAssertTrue(liveField.waitForExistence(timeout: 10))
        XCTAssertEqual(liveField.value as? String, "saved draft")
        capture(app, "preview-recovered-draft")
        app.terminate()
    }

    func testClarifyKeyboardAnswerReachesSameRequestAndResumes() {
        let app = XCUIApplication()
        app.launchArguments = ["-LAA_UI_TEST_BACKGROUND", "-LAA_V2_CHAT_FIXTURE", "simple", "-LAA_CAPTURE_SURFACE", "chat", "-LAA_CAPTURE_KIND", "paper", "-LAA_FIXTURE_PUSH_CHAT", "-LAA_FIXTURE_PROFILE", "laa-monet", "-LAA_FIXTURE_CLARIFY"]
        app.launchInLab()
        let answer = any("clarify.answer.q0", app)
        XCTAssertTrue(answer.waitForExistence(timeout: 30))
        capture(app, "clarify-pending-before-input")
        answer.tap(); answer.typeText("1200 JPY")
        let send = app.buttons["clarify.send.q0"]
        XCTAssertTrue(send.isEnabled); capture(app, "clarify-input-send-enabled")
        send.tap()
        XCTAssertTrue(app.textViews.matching(NSPredicate(format: "value == %@", "同じ質問への回答を受領：1200 JPY")).firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(answer.exists)
        capture(app, "clarify-answered-resumed")
        app.terminate()
    }

    func testClarifyTerminalStatesHaveNoAnswerControls() {
        for end in ["timeout", "cancelled", "resolved"] {
            let app = XCUIApplication()
            app.launchArguments = ["-LAA_UI_TEST_BACKGROUND", "-LAA_V2_CHAT_FIXTURE", "simple", "-LAA_CAPTURE_SURFACE", "chat", "-LAA_CAPTURE_KIND", "paper", "-LAA_FIXTURE_PUSH_CHAT", "-LAA_FIXTURE_PROFILE", "laa-monet", "-LAA_FIXTURE_CLARIFY", "-LAA_FIXTURE_CLARIFY_END", end]
            app.launchInLab()
            XCTAssertTrue(app.staticTexts["fixture.capture.ready"].waitForExistence(timeout: 30))
            let terminal = any(end == "resolved" ? "clarify.answeredElsewhere.q0" : "clarify.expired.q0", app)
            XCTAssertTrue(terminal.waitForExistence(timeout: 10))
            let answer = any("clarify.answer.q0", app)
            XCTAssertFalse(answer.exists)
            XCTAssertFalse(app.buttons["clarify.send.q0"].exists)
            capture(app, "clarify-terminal-" + end)
            app.terminate()
        }
    }

    /// Each capsule opens its own menu; a model Hermes takes, or one it asks
    /// to confirm first, and an effort are read back into the capsules.
    func testModelAndEffortChangeFromTheirOwnMenus() {
        for dark in [false, true] {
            let app = launch(profile: "laa-monet", runtime: "claude-opus-5-5,claude,high", dark: dark, models: "several")
            let theme = dark ? "dark" : "light"
            let model = any("composer.runtime.model", app)
            let effort = any("composer.runtime.effort", app)
            XCTAssertEqual(chipValue(app), "Claude Opus 5.5 · High")

            model.tap()
            let sonnet = app.buttons["Sonnet 5.5"].firstMatch
            XCTAssertTrue(sonnet.waitForExistence(timeout: 5), "the model menu lists Hermes' models")
            XCTAssertFalse(menuRow("XHigh", app).exists, "the model menu lists models only")
            capture(app, "chat-model-menu-\(theme)")
            sonnet.tap()
            waitValue(model, "Claude Sonnet 5.5")
            XCTAssertEqual(effort.value as? String, "High", "the effort is left alone")

            // Mythos asks first, as Hermes' confirm_required does.
            model.tap()
            app.buttons["Mythos 5.2"].firstMatch.tap()
            let confirm = app.alerts.buttons["切り替える"]
            XCTAssertTrue(confirm.waitForExistence(timeout: 5), "the confirmation must come up")
            capture(app, "chat-model-confirm-\(theme)")
            XCTAssertEqual(model.value as? String, "Claude Sonnet 5.5", "nothing changes before the confirmation")
            confirm.tap()
            waitValue(model, "Claude Mythos 5.2")

            effort.tap()
            let xhigh = menuRow("XHigh", app)
            XCTAssertTrue(xhigh.waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["Fable 5.2"].exists, "the effort menu lists efforts only")
            capture(app, "chat-effort-menu-\(theme)")
            xhigh.tap()
            waitValue(effort, "XHigh")
            XCTAssertEqual(model.value as? String, "Claude Mythos 5.2")
            capture(app, "chat-changed-\(theme)")
            app.terminate()
        }
    }

    /// A profile with one model still opens the menu and says why; the
    /// effort stays changeable.
    func testOneModelSaysWhyAndKeepsTheEffort() {
        let app = launch(profile: "laa-monet", runtime: "claude-opus-5-5,claude,high", models: "single")
        let model = any("composer.runtime.model", app)
        XCTAssertTrue(model.waitForExistence(timeout: 10))
        model.tap()
        XCTAssertTrue(app.buttons["この社員で選べるモデルはこれだけです。"].waitForExistence(timeout: 5)
                      || app.staticTexts["この社員で選べるモデルはこれだけです。"].exists)
        capture(app, "chat-single-model-menu")
        dismissMenu(app)
        let effort = any("composer.runtime.effort", app)
        effort.tap()
        let xhigh = menuRow("XHigh", app)
        XCTAssertTrue(xhigh.waitForExistence(timeout: 5))
        XCTAssertFalse(menuRow("Max", app).exists, "Effort Max is forbidden and hidden in the effort menu")
        xhigh.tap()
        waitValue(effort, "XHigh")
        app.terminate()
    }

    /// 2026-12-24 owner policy: a legacy/stored Max runtime effort renders safely
    /// on the capsule without crashing, remains hidden from the effort menu, and
    /// allows switching cleanly to an allowed effort tier (XHigh).
    func testLegacyMaxRuntimeEffortRendersSafelyAndHidesMaxInPicker() {
        let app = launch(profile: "laa-monet", runtime: "gpt-6.2-astra,openai-codex,max", models: "astra")
        let effort = any("composer.runtime.effort", app)
        XCTAssertTrue(effort.waitForExistence(timeout: 10))
        waitValue(effort, "Max")
        effort.tap()
        let xhigh = menuRow("XHigh", app)
        XCTAssertTrue(xhigh.waitForExistence(timeout: 5))
        XCTAssertTrue(menuRow("High", app).exists)
        XCTAssertFalse(menuRow("Max", app).exists, "Effort Max must stay hidden even when legacy runtime reports max")
        xhigh.tap()
        waitValue(effort, "XHigh")
        app.terminate()
    }

    /// Hermes cannot be reached: the model menu still opens, says so and
    /// offers to read again.
    func testUnreachableHermesSaysWhy() {
        let app = launch(profile: "laa-monet", runtime: nil)
        let model = any("composer.runtime.model", app)
        XCTAssertTrue(model.waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 1)
        model.tap()
        let reason = "モデルの一覧を読み取れませんでした。"
        XCTAssertTrue(app.buttons[reason].waitForExistence(timeout: 10) || app.staticTexts[reason].exists)
        XCTAssertTrue(app.buttons["読み直す"].exists)
        capture(app, "chat-unreachable-model-menu")
        app.terminate()
    }

    func testEachEmployeeShowsItsOwnRunningModelAndEffort() {
        let cases: [(profile: String, runtime: String?, expected: String)] = [
            ("laa-monet", "claude-opus-5-5,claude,high", "Claude Opus 5.5 · High"),
            ("laa-cto", "deepseek-v4.1-flash,laa-dsh,xhigh", "DeepSeek V4.1 Flash · XHigh"),
            ("laa-cfo", "deepseek-v4.1-flash,laa-dsh,", "DeepSeek V4.1 Flash · Unknown"),
            ("laa-cso", nil, "Unknown · Unknown"),
        ]
        for (profile, runtime, expected) in cases {
            for dark in [false, true] {
                let app = launch(profile: profile, runtime: runtime, dark: dark)
                XCTAssertEqual(chipValue(app), expected, profile)
                let placeholder = app.staticTexts["composer.placeholder"]
                XCTAssertTrue(placeholder.exists, profile)
                XCTAssertEqual(placeholder.label, "Message")
                capture(app, "chip-\(profile)-\(dark ? "dark" : "light")")
                app.terminate()
            }
        }
    }
}
#endif
