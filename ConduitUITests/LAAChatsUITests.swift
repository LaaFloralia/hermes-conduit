import XCTest

final class LAAChatsUITests: XCTestCase {
    #if LAA_BUILD
    private func launch(_ mode: String = "normal", extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-CONDUIT_UI_TEST_CONNECTED_DASHBOARD", "https://chats-ui-test.invalid",
                               "-LAA_UI_TEST_CHATS", "-LAA_CHATS_STATE", mode] + extra
        app.launchInLab()
        XCTAssertTrue(app.staticTexts["laa.chats.heading"].waitForExistence(timeout: 30))
        return app
    }

    private func closeSelection(_ app: XCUIApplication, expected: String) {
        let selected = app.staticTexts["laa.chats.fixture.selection"]
        XCTAssertTrue(selected.waitForExistence(timeout: 10))
        XCTAssertEqual(selected.label, expected)
        app.buttons["laa.chats.fixture.done"].tap()
    }

    /// Every employee and group is listed without a See all, and the list
    /// has no Recent section.
    func testEmployeeGroupAndNewChatRoutes() {
        let app = launch()
        XCTAssertFalse(app.images["laa.chats.host.monet"].exists)
        app.buttons["laa.chats.person.laa-monet"].tap()
        closeSelection(app, expected: "person:laa-monet")
        XCTAssertFalse(app.buttons["laa.chats.seeAll.employees"].exists)
        XCTAssertFalse(app.staticTexts["RECENT"].exists)
        // Dots (派遣社員) is retired from Hortensia (2026-12-14); Astrantia's Muse remains backend-only.
        XCTAssertFalse(app.buttons["laa.chats.person.laa-monet-dots"].exists)
        XCTAssertFalse(app.buttons["laa.chats.person.laa-soap"].exists)
        for text in ["Monet（Dots）", "Monet · Dots"] {
            XCTAssertFalse(app.staticTexts[text].exists, text)
        }
        app.buttons["laa.chats.person.laa-cto"].tap()
        closeSelection(app, expected: "person:laa-cto")
        app.buttons["laa.chats.group.team"].tap()
        closeSelection(app, expected: "group:team")
        app.buttons["laa.chats.new"].tap()
        XCTAssertTrue(app.textFields["laa.group.editor.name"].waitForExistence(timeout: 10))
    }

    func testHeaderOpensControlsWithoutChangingAutoRecommend() {
        let app = launch(extra: ["-LAA_UI_TEST_WEATHER"])
        let weather = app.buttons["laa.chats.weather"]
        let recommend = app.buttons["laa.chats.autoRecommend"]
        let toggle = app.descendants(matching: .any)["laa.chats.autoRecommend.toggle"].firstMatch
        XCTAssertTrue(weather.waitForExistence(timeout: 5))
        XCTAssertTrue(recommend.isHittable)
        XCTAssertEqual(weather.frame.size, recommend.frame.size)
        XCTAssertEqual(weather.frame.midY, recommend.frame.midY, accuracy: 1)
        XCTAssertLessThanOrEqual(weather.frame.maxX, recommend.frame.minX)
        XCTAssertFalse(toggle.exists)
        XCTAssertEqual(recommend.value as? String, "オフ")
        recommend.tap()
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        app.buttons["laa.chats.autoRecommend.close"].tap()
        XCTAssertTrue(toggle.waitForNonExistence(timeout: 5))
        XCTAssertEqual(recommend.value as? String, "オフ")
        recommend.tap()
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        app.buttons["laa.chats.autoRecommend.close"].tap()
        XCTAssertTrue(toggle.waitForNonExistence(timeout: 5))
        XCTAssertEqual(recommend.value as? String, "オン")
        weather.tap()
        XCTAssertTrue(app.links["laa.weather.attribution"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["laa.weather.assetpack.proof"].exists)
        app.buttons["laa.weather.close"].tap()
    }

    func testListScreenshots() {
        for theme in ["light", "dark"] {
            let app = launch(extra: ["-conduit.themePreference", theme])
            for (name, swipe) in [("employees", false), ("groups", true)] {
                if swipe { app.swipeUp() }
                let shot = XCTAttachment(screenshot: app.screenshot())
                shot.name = "chats-\(name)-\(theme)"
                shot.lifetime = .keepAlways
                add(shot)
            }
            app.terminate()
        }
    }

    #if !targetEnvironment(macCatalyst)
    /// Device regression: native toolbar chrome must not resize a SwiftUI label
    /// differently between these two tabs. The attachments preserve the glass for visual review.
    func testChatAndDocPlusShareToolbarSlot() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("Native Liquid Glass toolbar requires iOS 26") }
        let chat = launch(extra: ["-LAA_MEASURE_CHROME"])
        let chatPlus = chat.buttons["laa.chats.new"]
        XCTAssertTrue(chatPlus.waitForExistence(timeout: 10))
        let chatSlot = chatPlus.frame.size
        assertCircle(chat, id: "laa.chats.new")
        let chatCapture = XCTAttachment(screenshot: chat.screenshot())
        chatCapture.name = "canonical-chat-plus"
        chatCapture.lifetime = .keepAlways
        add(chatCapture)
        chat.terminate()

        // Doc tab UI was removed in aeb16e61f (forwarded to laanotes://), so compare
        // Chat's + slot against the live Plan/Today tab's Doc+ ratio create button.
        let plan = XCUIApplication()
        plan.launchArguments = ["-laa-tab", "today", "-LAA_UI_TEST_ISOLATED_BRIDGE", "-LAA_UI_TEST_TODAY_FIXTURE", "-LAA_MEASURE_CHROME"]
        plan.launchInLab()
        let planPlus = plan.buttons["laa.calendar.create"]
        XCTAssertTrue(planPlus.waitForExistence(timeout: 30))
        assertCircle(plan, id: "laa.calendar.create")
        XCTAssertEqual(chatSlot.width, planPlus.frame.width, accuracy: 1)
        XCTAssertEqual(chatSlot.height, planPlus.frame.height, accuracy: 1)
        XCTAssertGreaterThanOrEqual(planPlus.frame.width, 43)
        XCTAssertGreaterThanOrEqual(planPlus.frame.height, 43)
        let planCapture = XCTAttachment(screenshot: plan.screenshot())
        planCapture.name = "canonical-plan-plus"
        planCapture.lifetime = .keepAlways
        add(planCapture)
    }

    func testAllStaffCallMenuMatchesBothButtonSlotsAndVisualCircles() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("Native Liquid Glass toolbar requires iOS 26") }
        let app = XCUIApplication()
        app.launchArguments = ["-LAA_UI_TEST_BACKGROUND", "-LAA_V2_CHAT_FIXTURE", "simple", "-LAA_CAPTURE_SURFACE", "chat",
                               "-LAA_CAPTURE_KIND", "paper", "-LAA_FIXTURE_PUSH_CHAT", "-LAA_FIXTURE_CALLABLE",
                               "-LAA_FIXTURE_ALL_STAFF_CHROME", "-LAA_MEASURE_CHROME"]
        app.launchInLab()
        // LAAAllStaffFollowupButton moved out in aeb55d923 and was retired in 98ee57381;
        // LAAEmployeeChatToolbar now holds the two trailing buttons (call and background).
        let ids = ["laa.group.call", "laa.employee.background"]
        let frames = ids.map { id -> CGRect in
            let element = app.descendants(matching: .any).matching(identifier: id).firstMatch
            XCTAssertTrue(element.waitForExistence(timeout: 25), id)
            assertCircle(app, id: id)
            return element.frame
        }
        for frame in frames {
            XCTAssertEqual(frame.width, 44, accuracy: 1)
            XCTAssertEqual(frame.height, 44, accuracy: 1)
            XCTAssertEqual(frame.midY, frames[0].midY, accuracy: 1)
        }
        for index in frames.indices {
            for next in frames.indices where next > index {
                XCTAssertLessThanOrEqual(frames[index].intersection(frames[next]).width, 1)
            }
        }
        let ordered = frames.sorted { $0.minX < $1.minX }
        for index in 0..<(ordered.count - 1) {
            let slotGap = ordered[index + 1].minX - ordered[index].maxX
            // Adjacent 44 pt hit frames sit flush (<= 2 pt gap), keeping visual 36 pt circles ~8 pt apart.
            XCTAssertLessThanOrEqual(slotGap, 2, "All Staff trailing chrome buttons are spaced too far apart (\(slotGap) pt)")
        }
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "all-staff-canonical-toolbar"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testAllStaffHeaderDisplaysSelectedStaffNameAndRoleAndUpdatesOnSwitch() {
        let app = XCUIApplication()
        app.launchArguments = ["-LAA_UI_TEST_BACKGROUND", "-LAA_V2_CHAT_FIXTURE", "simple", "-LAA_CAPTURE_SURFACE", "chat",
                               "-LAA_CAPTURE_KIND", "paper", "-LAA_FIXTURE_PUSH_CHAT", "-LAA_FIXTURE_CALLABLE",
                               "-LAA_FIXTURE_ALL_STAFF_CHROME"]
        // No `-laa.allStaff.headerShowcaseProfile.v2` launch argument: the
        // argument domain would shadow the header's write on a switch. The
        // fixture resets the key, so the header opens on the default Shannon.
        app.launchInLab()

        let header = app.buttons["laa.group.header"]
        XCTAssertTrue(header.waitForExistence(timeout: 25))
        XCTAssertTrue(header.label.contains("Shannon"), "Expected Shannon in header label, got: \(header.label)")
        XCTAssertTrue(header.label.contains("市場リスク・検証"), "Expected role in header label, got: \(header.label)")
        XCTAssertFalse(header.label.contains("All Staff"), "Header must not show fixed All Staff: \(header.label)")

        let call = app.descendants(matching: .any).matching(identifier: "laa.group.call").firstMatch
        XCTAssertTrue(call.waitForExistence(timeout: 10))
        XCTAssertLessThanOrEqual(header.frame.intersection(call.frame).width, 1)

        // Which view a touch at the trailing switch reaches (DEBUG probe).
        let probe = app.descendants(matching: .any)["fixture.header.hit"]
        let hitBeforeTap = probe.waitForExistence(timeout: 5) ? probe.label : "no probe"

        let next = app.buttons["laa.group.header.next"]
        XCTAssertTrue(next.waitForExistence(timeout: 10))
        next.tap()

        let updated = app.buttons["laa.group.header"]
        let irisPredicate = NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Iris", "Design")
        let expectation = XCTNSPredicateExpectation(predicate: irisPredicate, object: updated)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 5), .completed,
                       "Expected header to update to Iris (Design) after switch, got: \(updated.label); "
                       + "hit at switch: \(hitBeforeTap)")

        // Compact three-slot carousel sits inside the navigation bar (no separate outside-bar intro carousel).
        XCTAssertFalse(app.buttons["laa.group.header.intro"].exists)
        func expectStaff(_ name: String) {
            let hasName = NSPredicate(format: "label BEGINSWITH %@", name)
            let change = XCTNSPredicateExpectation(predicate: hasName, object: header)
            XCTAssertEqual(XCTWaiter.wait(for: [change], timeout: 5), .completed, "\(name): \(header.label)")
            XCTAssertTrue(call.exists)
        }
        for name in ["Ada", "Flora", "Morgan", "Kepler", "Solon", "Talos", "Fermi", "Veritas", "Argus", "Monet", "Shannon"] {
            next.tap()
            expectStaff(name)
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "all-staff-\(name)"
            shot.lifetime = .keepAlways
            add(shot)
        }
        let prev = app.buttons["laa.group.header.prev"]
        XCTAssertTrue(prev.waitForExistence(timeout: 5))
        prev.tap()
        expectStaff("Monet")

        // Exercise horizontal swipe gestures in both directions across the compact header stage.
        let headerCenter = header.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        headerCenter.press(forDuration: 0.05, thenDragTo: headerCenter.withOffset(CGVector(dx: -60, dy: 0)))
        expectStaff("Shannon")
        headerCenter.press(forDuration: 0.05, thenDragTo: headerCenter.withOffset(CGVector(dx: 60, dy: 0)))
        expectStaff("Monet")

        header.tap()
        let closeGroup = app.buttons["laa.group.editor.close"]
        XCTAssertTrue(closeGroup.waitForExistence(timeout: 5))
        closeGroup.tap()
        expectStaff("Monet")
    }

    private func assertCircle(_ app: XCUIApplication, id: String, file: StaticString = #filePath, line: UInt = #line) {
        let measure = app.staticTexts["fixture.chrome.circle." + id].firstMatch
        XCTAssertTrue(measure.waitForExistence(timeout: 10), file: file, line: line)
        XCTAssertEqual(measure.label, "36.0×36.0", id, file: file, line: line)
    }
    #endif

    func testPhoneListHasNoSearchField() {
        let app = launch()
        XCTAssertFalse(app.textFields["laa.chats.search"].exists)
        XCTAssertTrue(app.buttons["laa.chats.person.laa-monet"].exists)
    }

    func testEmployeeSettingsDoNotOpenOrSendAChat() {
        let app = launch()
        let settings = app.buttons["laa.chats.staffModels"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        settings.tap()
        XCTAssertTrue(app.buttons["再読み込み"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["laa.chats.fixture.selection"].exists)
    }

    func testGroupCreationUsesExistingForm() {
        let app = launch()
        app.buttons["laa.chats.new"].tap()
        let name = app.textFields["laa.group.editor.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap(); name.typeText("Planning")
        app.buttons["laa.group.editor.member.laa-cto"].tap()
        let create = app.buttons["laa.group.editor.save"]
        XCTAssertTrue(create.isEnabled)
        app.buttons["laa.group.editor.close"].tap()
    }

    func testEmptyLoadingErrorAndOffline() {
        for (mode, value) in [("empty", "グループはまだありません。"), ("loading", "laa.lab.loading"),
                              ("error", "Macから読み込めませんでした。"),
                              ("offline", "Macに接続できません。"),
                              ("unsupported", "この接続先はグループに対応していません。")] {
            let app = launch(mode)
            let key = mode == "loading" ? "identifier" : "label"
            let state = app.descendants(matching: .any).matching(NSPredicate(format: "%K == %@", key, value)).firstMatch
            XCTAssertTrue(state.waitForExistence(timeout: 10), mode)
            XCTAssertFalse(app.buttons["laa.chats.new"].isEnabled, mode)
            app.terminate()
        }
    }
    #else
    func testOnlyAvailableInLAABuild() throws { throw XCTSkip("LAA build only") }
    #endif
}
