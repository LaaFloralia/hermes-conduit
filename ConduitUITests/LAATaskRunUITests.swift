#if LAA_BUILD
import XCTest

/// The task execution record against the synthetic Work fixture
/// (`scripts/laa/work-ui-fixture.mjs`): assigning a task to AI staff with a
/// model, the completion confirmation on the row and in the detail, the
/// running refusal, the status link into its session, and the free answer on a
/// long decision. The `testShots*` runs save the 440 × 956 pt pictures.
final class LAATaskRunUITests: XCTestCase {
    private let longDecisionID = "dec_0000000000000a04"
    private let port = Int(ProcessInfo.processInfo.environment["LAA_WORK_FIXTURE_PORT"] ?? "") ?? 19584

    @discardableResult
    private func fixture(_ path: String) -> [String: Any]? {
        let done = expectation(description: "fixture \(path)")
        var payload: [String: Any]?
        guard let request = try? LabUI.request(LabUI.origin("work-control", legacyPort: port + 1), "\(path)") else { return nil }
        LabUI.session.dataTask(with: request) { data, response, _ in
            if LabUI.matches(response), let data { payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] }
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 10)
        return payload
    }

    private func launch(dark: Bool = false, board: String = "off") throws -> XCUIApplication {
        guard fixture("/reset") != nil else { throw XCTSkip("Start scripts/laa/work-ui-fixture.mjs") }
        fixture("/decisions/\(board)")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-laa-tab", "work", "-LAA_UI_TEST_ISOLATED_BRIDGE", "-LAA_UI_TEST_CLEAR_WORK_STORE",
                               "-conduit.themePreference", dark ? "dark" : "light",
                               "-AppleLanguages", "(ja)", "-AppleLocale", "ja_JP"]
        app.launchEnvironment["LAA_BRIDGE_DEFAULT_ADDRESS"] = LabUI.origin("work", legacyPort: port)
        app.launchInLab()
        // On a reused simulator, the saved Chat login can take focus on launch.
        // Select Work explicitly without connecting to a Hermes dashboard.
        let workTab = app.tabBars.buttons["Work"].firstMatch
        if workTab.waitForExistence(timeout: 10), !workTab.isSelected { workTab.tap() }
        XCTAssertTrue(app.buttons["work.connect"].waitForExistence(timeout: 30))
        app.buttons["work.connect"].tap()
        let code = app.secureTextFields["laa.bridge.code"]
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        code.tap(); code.typeText("TEST-TEST")
        let pair = app.buttons["laa.bridge.pair"]
        if !pair.isHittable { app.swipeUp() }
        pair.tap()
        XCTAssertTrue(app.buttons["work.section.projects"].waitForExistence(timeout: 30))
        return app
    }

    private func row(_ app: XCUIApplication, _ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func answered(_ id: String) -> [String: Any]? {
        (fixture("/state")?["answered"] as? [[String: Any]])?.first { $0["id"] as? String == id }
    }

    private func completedIDs() -> [String] {
        ((fixture("/state")?["completed"] as? [[String: Any]]) ?? []).compactMap { $0["id"] as? String }
    }

    /// A production-sized decision: the free answer is visible without
    /// choosing anything, typing selects it, and it is sent as optionIndex
    /// null with the note.
    func testFreeAnswerOnALongDecision() throws {
        let app = try launch(board: "long")
        let board = app.buttons["work.section.decisions"]
        XCTAssertTrue(board.waitForExistence(timeout: 20))
        board.tap()
        let card = app.buttons["work.decision.\(longDecisionID)"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20))
        card.tap()
        XCTAssertTrue(app.staticTexts["選択肢以外で答える"].waitForExistence(timeout: 10))
        let field = noteField(app)
        scrollTo(app, field)
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertTrue(field.isHittable, "The free answer is on screen without opening a card")
        XCTAssertFalse(app.buttons["work.decision.send"].isEnabled)
        field.tap()
        field.typeText("制作を優先し、公開は11月28日にします。")
        XCTAssertTrue(app.buttons["work.decision.send"].isEnabled)
        XCTAssertFalse(app.buttons["work.decision.option.0"].isSelected)
        app.buttons["work.decision.send"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["work.decision.sent"].firstMatch.waitForExistence(timeout: 15))
        // The request carries the words in note with optionIndex null; the
        // Bridge stores a free answer in the label (note stays null there).
        let sent = fixture("/state")?["lastAnswer"] as? [String: Any]
        XCTAssertEqual(sent?["id"] as? String, longDecisionID)
        XCTAssertTrue(sent?["optionIndex"] is NSNull)
        XCTAssertEqual(sent?["note"] as? String, "制作を優先し、公開は11月28日にします。")
        let answer = answered(longDecisionID)
        XCTAssertEqual(answer?["label"] as? String, "制作を優先し、公開は11月28日にします。")
        XCTAssertEqual(answer?["delivery"] as? String, "delivered")
    }

    // MARK: Pictures

    func testDecisionShotsLight() throws { try decisionShots(dark: false) }
    func testDecisionShotsDark() throws { try decisionShots(dark: true) }

    private func decisionShots(dark: Bool) throws {
        let suffix = dark ? "dark" : "light"
        let app = try launch(dark: dark, board: "long")
        // The selected Work section is Projects on launch (9602ddcc).
        app.buttons["work.section.decisions"].tap()
        let card = app.buttons["work.decision.\(longDecisionID)"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20))
        card.tap()
        let field = noteField(app)
        scrollTo(app, field)
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        shot(app, "c-decision-free-text-\(suffix)")
    }

    // MARK: Helpers

    /// The free answer, by identifier when SwiftUI exposes it; otherwise the
    /// detail's only text field (it is the note).
    private func noteField(_ app: XCUIApplication) -> XCUIElement {
        let byID = app.descendants(matching: .any)["work.decision.note"].firstMatch
        if byID.exists { return byID }
        return app.textViews.firstMatch.exists ? app.textViews.firstMatch : app.textFields.firstMatch
    }

    /// Waits for the fixture to record the create. A missing request prints
    /// what the open form said, so the reason is in the test log.
    private func waitForCreated(_ app: XCUIApplication, _ title: String) -> [String: Any]? {
        for _ in 0..<24 {
            let rows = (fixture("/state")?["created"] as? [[String: Any]]) ?? []
            if let created = rows.last, created["title"] as? String == title { return created }
            Thread.sleep(forTimeInterval: 0.5)
        }
        print("CREATE MISSING for \(title); texts: " + app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " | "))
        return nil
    }

    private func openDetail(_ app: XCUIApplication, _ title: String) {
        let target = row(app, title)
        XCTAssertTrue(target.waitForExistence(timeout: 10))
        target.press(forDuration: 1.2)
        let detail = app.buttons["Details"]
        XCTAssertTrue(detail.waitForExistence(timeout: 5))
        detail.tap()
        XCTAssertTrue(app.staticTexts["work.task.detail.title"].firstMatch.waitForExistence(timeout: 15))
    }

    private func scrollTo(_ app: XCUIApplication, _ element: XCUIElement) {
        var moves = 0
        // A field below the fold may not be in the tree yet, so scroll while
        // it is missing as well as while it is on screen but not reachable.
        while (!element.exists || !element.isHittable) && moves < 6 {
            app.swipeUp(); moves += 1
        }
    }
}
#endif
