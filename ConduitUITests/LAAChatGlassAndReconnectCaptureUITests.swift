#if LAA_BUILD
import CryptoKit
import UIKit
import XCTest

/// Authorized fixture-only iOS Simulator capture suite covering the Iris iOS
/// visual pass (Set 1 busy photo + glass & ✨ chip, Ada 5-button Read Aloud bar,
/// Work multidigit counts at default / +1 / genuine AX Dynamic Type, Chat
/// reconnect states + 44pt header Retry target, and S357 Work review sheet
/// Bridge surface labels). Runs strictly offline against loopback / in-memory
/// fixtures (never real Bridge or credentials).
final class LAAChatGlassAndReconnectCaptureUITests: XCTestCase {
    private var binary = ""

    private func capture(_ app: XCUIApplication, _ name: String) {
        captureReconnect(app, name)
    }

    // Use the full-bleed daylight portrait for light glass. Keep the original
    // dense checker behind dark glass for direct comparison with prior runs.
    // Explicit stress exposures and paper always win.
    private func launchChatFixture(
        fixture: String,
        kind: String = "photo",
        photo: String? = nil,
        bubble: String = "glass",
        dark: Bool = false,
        screen: CGSize = CGSize(width: 390, height: 844),
        extra: [String] = []
    ) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        var args = [
            "-LAA_UI_TEST_BACKGROUND", "-LAA_FIXTURE_HASH_BINARY",
            "-LAA_V2_CHAT_FIXTURE", fixture,
            "-LAA_CAPTURE_SURFACE", "chat",
            "-LAA_CAPTURE_KIND", kind,
            "-LAA_CAPTURE_BUBBLE", bubble,
            "-LAA_FIXTURE_PUSH_CHAT",
            "-LAA_UI_TEST_ISOLATED_BRIDGE",
            "-LAA_UI_TEST_BRIDGE_OFFLINE",
            "-AppleLanguages", "(ja)",
            "-AppleLocale", "ja_JP",
        ]
        if kind == "photo" {
            args += ["-LAA_CAPTURE_PHOTO", photo ?? (dark ? "busy" : "busy-portrait")]
        }
        if dark {
            args.append("-LAA_V2_DARK")
        }
        args += extra
        app.launchArguments = args
        app.launchEnvironment["LAA_BRIDGE_DEFAULT_ADDRESS"] = "http://127.0.0.1:1"
        app.launchInLab()
        XCTAssertTrue(app.staticTexts["fixture.capture.ready"].waitForExistence(timeout: 30))
        assertScreen(app, "chat-\(fixture)", size: screen)
        return app
    }

    private func launchWorkSessions(fixture: String, theme: String, extra: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "-laa-tab", "work", "-LAA_FIXTURE_HASH_BINARY",
            "-laa-work-section", "sessions",
            "-LAA_UI_TEST_ISOLATED_BRIDGE",
            "-LAA_UI_TEST_BRIDGE_OFFLINE",
            "-laa-work-reviewer-fixture", fixture,
            "-conduit.themePreference", theme,
            "-AppleLanguages", "(ja)",
            "-AppleLocale", "ja_JP",
        ] + extra
        app.launchEnvironment["LAA_BRIDGE_DEFAULT_ADDRESS"] = "http://127.0.0.1:1"
        app.launchInLab()
        let sessionsSegment = app.buttons["work.section.sessions"].firstMatch
        if sessionsSegment.waitForExistence(timeout: 15) {
            sessionsSegment.tap()
        }
        assertScreen(app, "work-\(fixture)-\(theme)", size: CGSize(width: 390, height: 844))
        return app
    }

    /// Exercise both header layouts. Compare the actual top-edge pixels of
    /// each installed photo against the matching paper screen, not the editor.
    func testWallpaperExtendsThroughStaffAndEmployeeHeaders() {
        let screen = CGSize(width: 440, height: 956)
        for dark in [false, true] {
            for allStaff in [true, false] {
                let staff = allStaff ? "all-staff" : "ada"
                let theme = dark ? "dark" : "light"
                let profile = allStaff ? ["-LAA_FIXTURE_ALL_STAFF_CHROME", "-LAA_FIXTURE_CALLABLE"]
                                       : ["-LAA_FIXTURE_PROFILE", "laa-cto"]
                for mode in ["paper", "photo", "midreply"] {
                    let tag = "header-\(staff)-\(theme)-\(mode)"
                    let extra = mode == "midreply" ? ["-LAA_FIXTURE_RECONNECT", "midreply"] : []
                    let app = launchChatFixture(
                        fixture: "owner-fix", kind: mode == "paper" ? "paper" : "photo",
                        photo: mode == "paper" ? nil : "busy", dark: dark, screen: screen, extra: profile + extra
                    )
                    defer { app.terminate() }
                    let header = app.buttons[allStaff ? "laa.group.header" : "laa.employee.header"].firstMatch
                    XCTAssertTrue(header.waitForExistence(timeout: 12), tag)
                    XCTAssertGreaterThan(header.frame.height, 0, tag)
                    XCTAssertLessThan(header.frame.minY, screen.height / 3, tag)
                    attachText(tag + "-frame", "frame=\(header.frame);label=\(header.label)")
                    let time = Date().timeIntervalSince1970
                    let png = app.screenshot().pngRepresentation
                    XCTAssertEqual(pngPixelSize(png)?.width, 1320, tag)
                    XCTAssertEqual(pngPixelSize(png)?.height, 2868, tag)
                    keepPNG(png, name: tag, at: time)
                }
            }
        }
    }

    // MARK: - 1. Set 1 busy photo + glass & Ada 5-button bar (including Read Aloud)

    /// Both exposures, same geometry and landmarks. Do not infer the active
    /// view from the launch arguments, or count a stale screenshot as a pass.
    func testTrackBPhotoAppearanceMatrix() {
        let size = CGSize(width: 440, height: 956)
        var build: String?
        var captures = Set<String>()
        for dark in [false, true] {
            for exposure in ["bright", "dark"] {
                for style in ["standard", "glass"] {
                    for reduced in [false, true] {
                        let mode = reduced ? "reduce-transparency" : "normal"
                        let theme = dark ? "dark" : "light"
                        let expected = "440-\(theme)-photo-\(exposure)-\(style)-\(mode)"
                        var extra = ["-LAA_TRACK_B_MATRIX", "-LAA_CHAT_CAPTURE_WIDTH", "440",
                                     "-LAA_FIXTURE_PROFILE", "laa-cto"]
                        if reduced { extra.append("-LAA_CAPTURE_REDUCE_TRANSPARENCY") }
                        let app = launchChatFixture(fixture: "owner-fix", photo: exposure, bubble: style,
                                                    dark: dark, screen: size, extra: extra)
                        defer { app.terminate() }
                        let identity = String(binary.components(separatedBy: ";launch=")[0])
                        if let build { XCTAssertEqual(identity, build) } else { build = identity }
                        let elements = app.descendants(matching: .any)
                        let marker = elements["fixture.trackB.surface"].firstMatch
                        XCTAssertTrue(marker.waitForExistence(timeout: 10), expected)
                        XCTAssertEqual(marker.label, expected)
                        for id in ["chat.sender.owner", "chat.sender.agent"] {
                            let header = elements[id].firstMatch
                            XCTAssertTrue(header.waitForExistence(timeout: 10), id)
                            XCTAssertTrue(app.frame.intersects(header.frame), id)
                        }
                        let time = Date().timeIntervalSince1970
                        let png = app.screenshot().pngRepresentation
                        XCTAssertEqual(pngPixelSize(png)?.width, 1320)
                        XCTAssertEqual(pngPixelSize(png)?.height, 2868)
                        XCTAssertTrue(captures.insert(expected).inserted)
                        keepPNG(png, name: "trackB-" + expected, at: time)
                    }
                }
            }
        }
        XCTAssertEqual(captures.count, 16)
    }

    func testCaptureSet1BusyPhotoGlassAndAdaFiveButtonBarLightAndDark() {
        for dark in [false, true] {
            let scheme = dark ? "dark" : "light"

            // Set 1: busy photo + Liquid Glass including ✨ reaction chip edge
            do {
                let app = launchChatFixture(fixture: "owner-fix", dark: dark)
                defer { app.terminate() }
                XCTAssertTrue(app.buttons["chat.message.copy"].firstMatch.waitForExistence(timeout: 10))
                Thread.sleep(forTimeInterval: 1.0)
                capture(app, "ios-set1-\(scheme)-busy-glass")
            }

            // Set 8 (iOS): Ada reply with all 5 action buttons including Read Aloud + Steer bubble
            do {
                let app = launchChatFixture(
                    fixture: "owner-fix-full",
                    dark: dark,
                    extra: ["-LAA_FIXTURE_PROFILE", "laa-cto"]
                )
                defer { app.terminate() }
                XCTAssertTrue(app.buttons["chat.message.copy"].firstMatch.waitForExistence(timeout: 10))
                for action in ["reply", "read", "like", "handoff"] {
                    XCTAssertTrue(app.buttons["chat.message.\(action)"].firstMatch.exists, action)
                }
                Thread.sleep(forTimeInterval: 1.0)
                capture(app, "ios-set8-\(scheme)-ada-fullbar-steer")
            }
        }
    }

    // MARK: - 2. Work multidigit counts at default, +1 step, and genuine AX size

    func testCaptureWorkMultidigitDefaultPlusOneAndAccessibilityLightAndDark() {
        let sizes: [(tag: String, category: String)] = [
            ("default", "UICTContentSizeCategoryL"),
            ("plus1", "UICTContentSizeCategoryXL"),
            ("ax", "UICTContentSizeCategoryAccessibilityXL"),
        ]
        for theme in ["light", "dark"] {
            for size in sizes {
                let app = launchWorkSessions(
                    fixture: "multidigit",
                    theme: theme,
                    extra: ["-UIPreferredContentSizeCategoryName", size.category]
                )
                defer { app.terminate() }
                // Keep the full matrix as negative evidence if one measurement fails.
                // Every failed assertion still fails this selector.
                continueAfterFailure = true
                XCTAssertTrue(app.buttons["work.sessions.reviewer"].waitForExistence(timeout: 20))
                Thread.sleep(forTimeInterval: 0.8)
                XCTAssertTrue(binary.hasSuffix(";size=\(size.category)"), "Actual Dynamic Type: \(binary)")
                capture(app, "ios-work-multidigit-\(theme)-\(size.tag)")
                let tag = "\(theme)-\(size.tag)"
                for (ref, count) in [("ses_fixture_s19", "11"), ("ses_fixture_s82", "20"),
                                     ("ses_fixture_s18", "67"), ("ses_fixture_s349", "103")] {
                    verifyMultidigitChild(app, ref: ref, count: count, tag: tag)
                }
            }
        }
    }

    // MARK: - Reconnect readout / hook helpers

    private func checkReadout(_ app: XCUIApplication, _ name: String, equals expected: String) {
        let marker = app.staticTexts["fixture.capture.ready"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: marker)
        let result = XCTWaiter.wait(for: [ready], timeout: 5)
        let actual = marker.exists ? marker.value as? String : nil
        attachText("readout-\(name)", actual ?? "missing")
        XCTAssertEqual(result, .completed, "\(name): expected \(expected), got \(actual ?? "missing")")
        XCTAssertEqual(actual, expected, name)
    }

    private func attachText(_ name: String, _ text: String) {
        let attachment = XCTAttachment(string: text)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Hash the exact bytes retained by XCTest. Different hashes alone do not
    /// establish different states (timestamps can change between launches).
    @discardableResult
    private func captureReconnect(_ app: XCUIApplication, _ name: String) -> String {
        let shotTime = Date().timeIntervalSince1970
        let png = app.screenshot().pngRepresentation
        XCTAssertEqual(pngPixelSize(png)?.width, 1170)
        XCTAssertEqual(pngPixelSize(png)?.height, 2532)
        return keepPNG(png, name: name, at: shotTime)
    }

    @discardableResult
    private func keepPNG(_ png: Data, name: String, at shotTime: TimeInterval) -> String {
        XCTAssertFalse(png.isEmpty)
        XCTAssertFalse(binary.isEmpty)
        let digest = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        attachText("\(name).sha256", "\(digest)  \(name).png")
        attachText("\(name).binary", "\(binary);test=\(self.name);shot=\(name);captured=\(shotTime);png=\(digest)")
        return digest
    }

    private func pngPixelSize(_ data: Data) -> (width: Int, height: Int)? {
        guard data.count >= 24 else { return nil }
        let bytes = [UInt8](data.prefix(24))
        guard bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47 else { return nil }
        let width = (Int(bytes[16]) << 24) | (Int(bytes[17]) << 16) | (Int(bytes[18]) << 8) | Int(bytes[19])
        let height = (Int(bytes[20]) << 24) | (Int(bytes[21]) << 16) | (Int(bytes[22]) << 8) | Int(bytes[23])
        return (width, height)
    }

    /// Require the selected physical portrait geometry at 3x, never a resized capture.
    private func assertScreen(_ app: XCUIApplication, _ tag: String, size expected: CGSize) {
        binary = ""
        let marker = app.descendants(matching: .any)["fixture.capture.binary"].firstMatch
        XCTAssertTrue(marker.waitForExistence(timeout: 10), tag)
        binary = marker.label
        XCTAssertNotNil(binary.range(of: "^exe=[0-9a-f]{64};debug=([0-9a-f]{64}|absent);bundle=.+;build=.+;launch=.+;sampled=.+;size=.+$", options: .regularExpression), tag)
        attachText("binary-\(tag)", binary)
        let frame = app.frame
        XCTAssertEqual(frame.width, expected.width, accuracy: 0.5, tag)
        XCTAssertEqual(frame.height, expected.height, accuracy: 0.5, tag)
        XCTAssertLessThan(frame.width, frame.height, "\(tag): screen must be portrait")
        let png = app.screenshot().pngRepresentation
        let size = pngPixelSize(png)
        XCTAssertEqual(size?.width, Int(expected.width * 3), tag)
        XCTAssertEqual(size?.height, Int(expected.height * 3), tag)
        attachText("screen-\(tag)", "appFrame=\(frame);pixels=\(size?.width ?? -1)x\(size?.height ?? -1)")
    }

    /// Prove that a nonempty row crosses into the title rather than inferring
    /// scroll-through from the disappearance of the last message alone.
    private func scrollUnder(_ control: XCUIElement, in app: XCUIApplication, tag: String) {
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "長い会話の"))
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42))
        func drag(_ distance: CGFloat) {
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: distance)),
                        withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        for _ in 0..<3 { drag(237) }
        let boundary = control.frame.maxY
        for attempt in 0..<6 {
            if let frame = rows.allElementsBoundByIndex.map(\.frame).first(where: {
                $0.minY < boundary - 2 && $0.maxY > boundary + 2 && $0.height < app.frame.height / 2
            }) {
                attachText("\(tag)-underlap", "row=\(frame);control=\(control.frame)")
                return
            }
            if attempt < 5 { drag(37) }
        }
        XCTFail("\(tag): no message spans the bottom edge of the header")
    }

    /// The same long transcript renders behind employee and All Staff chrome.
    /// Use screen coordinates to exercise the real hit target, not an AX action.
    func testScrollingChatTopEdge390() {
        for staff in [false, true] {
            for dark in [false, true] {
                for photo in [false, true] {
                    let scope = staff ? "all-staff" : "employee"
                    let tag = "edge-\(scope)-\(dark ? "dark" : "light")-\(photo ? "photo" : "paper")"
                    let extra = staff ? ["-LAA_FIXTURE_ALL_STAFF_CHROME", "-LAA_FIXTURE_CALLABLE"]
                                      : ["-LAA_FIXTURE_PROFILE", "laa-cto"]
                    let app = launchChatFixture(fixture: "long", kind: photo ? "photo" : "paper",
                                                photo: photo ? "busy" : nil, dark: dark,
                                                extra: extra + ["-LAA_FIXTURE_RUNTIME", "gpt-6.3-astra,openai,high,fast"])
                    defer { app.terminate() }
                    let header = app.buttons[staff ? "laa.group.header" : "laa.employee.header"].firstMatch
                    XCTAssertTrue(header.waitForExistence(timeout: 10), tag)
                    XCTAssertTrue(app.textViews["composer.field"].waitForExistence(timeout: 10), tag)
                    let elements = app.descendants(matching: .any)
                    XCTAssertFalse(elements["composer.runtime.fast"].exists, tag)
                    XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Fast'")).firstMatch.exists, tag)
                    let transcript = elements["chat.transcript"].firstMatch
                    let last = transcript.descendants(matching: .any)
                        .matching(NSPredicate(format: "label CONTAINS %@", "長い会話の24件目")).firstMatch
                    XCTAssertTrue(last.waitForExistence(timeout: 10), tag)
                    scrollUnder(header, in: app, tag: tag)
                    XCTAssertFalse(last.exists && app.frame.intersects(last.frame), tag)
                    XCTAssertTrue(app.buttons.matching(identifier: "chat.message.copy").allElementsBoundByIndex
                        .contains { $0.isHittable }, tag)
                    XCTAssertTrue(header.isHittable, tag)
                    capture(app, tag)
                    let point = header.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                    attachText(tag + "-header", "header=\(header.frame);tap=\(point.screenPoint)")
                    point.tap()
                    let close = app.buttons[staff ? "laa.group.editor.close" : "laa.staff.intro.close"].firstMatch
                    XCTAssertTrue(close.waitForExistence(timeout: 5), "\(tag): header must receive the tap")
                }
            }
        }
    }

    /// Crop the current screenshot to the control's frame for visual single-line checks.
    private func attachCrop(_ app: XCUIApplication, _ element: XCUIElement, _ name: String) {
        let frame = element.frame
        XCTAssertTrue(app.frame.contains(frame), "\(name): clipped target")
        let time = Date().timeIntervalSince1970
        let screen = app.screenshot()
        keepPNG(screen.pngRepresentation, name: name + "-context", at: time)
        guard let image = screen.image.cgImage, image.width == 1170, image.height == 2532,
              let crop = image.cropping(to: frame.offsetBy(dx: -app.frame.minX, dy: -app.frame.minY)
                .applying(CGAffineTransform(scaleX: 3, y: 3)).integral),
              let data = UIImage(cgImage: crop).pngData() else {
            XCTFail("\(name): could not crop \(frame) from screenshot")
            return
        }
        keepPNG(data, name: name, at: time)
    }

    private func verifyMultidigitChild(_ app: XCUIApplication, ref: String, count: String, tag: String) {
        let element = app.descendants(matching: .any)["work.session.\(ref).children"].firstMatch
        var swipes = 0
        // A hittable center alone doesn't guarantee an unobscured crop:
        // keep the entire control outside the floating top and bottom chrome.
        let viewport = CGRect(x: app.frame.minX, y: app.frame.minY + app.frame.height * 0.22,
                              width: app.frame.width, height: app.frame.height * 0.64)
        while !(element.exists && element.isHittable && viewport.contains(element.frame)) && swipes < 12 {
            let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42))
            let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.69))
            if element.exists && element.frame.midY < app.frame.midY {
                top.press(forDuration: 0.05, thenDragTo: bottom)
            } else {
                bottom.press(forDuration: 0.05, thenDragTo: top)
            }
            swipes += 1
        }
        XCTAssertTrue(element.waitForExistence(timeout: 5), "\(tag): \(ref) children control must exist")
        XCTAssertTrue(element.isHittable, "\(tag): \(ref) children control must be hittable")
        let frame = element.frame
        XCTAssertGreaterThanOrEqual(frame.width, 44, "\(tag): \(ref) width must be >= 44pt")
        XCTAssertGreaterThanOrEqual(frame.height, 44, "\(tag): \(ref) height must be >= 44pt")
        let value = element.value as? String
        XCTAssertEqual(value, count, "\(tag): \(ref) value must be \(count)")
        attachText("multidigit-\(tag)-\(ref)",
                   "frame=\(frame);label=\(element.label);value=\(value ?? "nil");swipes=\(swipes)")
        attachCrop(app, element, "ios-work-multidigit-\(tag)-\(ref)-crop")
    }

    private func launchReconnectFixture(state: String, dark: Bool = false, fixture: String = "owner-fix") -> XCUIApplication {
        let app = launchChatFixture(
            fixture: fixture,
            dark: dark,
            extra: ["-LAA_FIXTURE_RECONNECT", state, "-LAA_CHAT_CAPTURE_WIDTH", "390"]
        )
        let surface = app.descendants(matching: .any)["fixture.reconnect.surface"].firstMatch
        XCTAssertTrue(surface.waitForExistence(timeout: 5))
        XCTAssertEqual(surface.label, "390-\(dark ? "dark" : "light")-photo-glass")
        return app
    }

    private func verifyRetry(dark: Bool, tag: String, dy: CGFloat? = nil) {
        let app = launchReconnectFixture(state: "slow", dark: dark, fixture: dy == nil ? "owner-fix" : "long")
        defer { app.terminate() }
        let retry = app.buttons["laa.employee.header.retry"].firstMatch
        XCTAssertTrue(retry.waitForExistence(timeout: 10), "Slow reconnect must expose header Retry button")
        XCTAssertGreaterThanOrEqual(retry.frame.height, 44, "Header Retry hit target must be >= 44pt")
        XCTAssertTrue(retry.isHittable, tag)
        let hook = app.descendants(matching: .any)["laa.employee.header.connecting"].firstMatch
        XCTAssertTrue(hook.waitForExistence(timeout: 5))
        XCTAssertEqual(hook.label, "Macの応答が遅れています")
        checkReadout(app, "\(tag)-before", equals: "path=up;repair=0;manual=1;calls=0;preserve=0")
        if let dy {
            scrollUnder(retry, in: app, tag: tag)
            XCTAssertTrue(retry.isHittable, "\(tag): a row behind Retry must not take its hit target")
            captureReconnect(app, "ios-reconnect-\(tag)-scrolled")
            let frame = retry.frame
            let point = retry.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .withOffset(CGVector(dx: 0, dy: dy))
            let target = point.screenPoint
            attachText("coords-\(tag)", "frame=\(frame);target=\(target);dy=\(dy)")
            XCTAssertTrue(frame.contains(target), tag)
            XCTAssertEqual(target.x, frame.midX, accuracy: 0.5)
            XCTAssertEqual(target.y, frame.midY + dy, accuracy: 0.5)
            point.tap()
        } else {
            captureReconnect(app, "ios-reconnect-\(tag)-retry-glass")
            retry.tap()
        }
        let dismissed = retry.waitForNonExistence(timeout: 5)
        checkReadout(app, "\(tag)-after", equals: "path=up;repair=0;manual=0;calls=1;preserve=1")
        XCTAssertTrue(dismissed, "\(tag): tapping Retry must dismiss the manual Retry button within 5s")
    }

    // MARK: - 3. Chat reconnect states + 44pt header Retry target (req_8a46d2e0247c)

    func testCaptureChatReconnectStatesAndRetryTarget() {
        // Reconnecting & Slow (with Retry button >= 44pt height) in Light & Dark
        for dark in [false, true] {
            let scheme = dark ? "dark" : "light"

            do {
                let app = launchReconnectFixture(state: "reconnecting", dark: dark)
                defer { app.terminate() }
                Thread.sleep(forTimeInterval: 1.2)
                XCTAssertFalse(app.buttons["laa.employee.header.retry"].exists,
                               "Reconnecting state must not expose manual Retry button")
                captureReconnect(app, "ios-reconnect-\(scheme)-reconnecting-glass")
            }

            verifyRetry(dark: dark, tag: "\(scheme)-slow")
        }

        // R3's vertical offsets were measured in Catalyst points (0.77 per UIKit point).
        // Each tap needs a fresh launch: the previous tap should have removed Retry.
        let edge: CGFloat = 16.3 / 0.77
        verifyRetry(dark: false, tag: "light-slow-center", dy: 0)
        verifyRetry(dark: false, tag: "light-slow-above", dy: -edge)
        verifyRetry(dark: false, tag: "light-slow-below", dy: edge)

        // Offline, Sign-in, Repair, and Mid-reply (no Working badge while disconnected)
        var hashes: [String: String] = [:]
        for dark in [false, true] {
            let scheme = dark ? "dark" : "light"
            for state in ["offline", "signin", "repair", "midreply"] {
                hashes[state] = verifyRecoveryState(state, scheme: scheme, dark: dark)
            }
            XCTAssertNotEqual(hashes["offline"], hashes["repair"], "Duplicate offline/repair captures")
        }
    }

    private func verifyRecoveryState(_ state: String, scheme: String, dark: Bool) -> String {
            let app = launchReconnectFixture(state: state, dark: dark)
            defer { app.terminate() }
            Thread.sleep(forTimeInterval: 1.0)
            let retry = app.buttons["laa.employee.header.retry"].firstMatch
            let repair = app.buttons["composer.repair-connection"].firstMatch
            let hook = app.descendants(matching: .any)["laa.employee.header.connecting"].firstMatch
            let tag = "\(scheme)-\(state)"
            switch state {
            case "offline":
                checkReadout(app, tag, equals: "path=down;repair=0;manual=0;calls=0;preserve=0")
                XCTAssertEqual(hook.label, "オフラインです")
                XCTAssertFalse(retry.exists, "Offline must not expose manual Retry")
                XCTAssertFalse(repair.exists, "Offline must not expose composer repair")
            case "repair":
                checkReadout(app, tag, equals: "path=up;repair=1;manual=1;calls=0;preserve=0")
                XCTAssertEqual(hook.label, "接続を修復してください")
                XCTAssertTrue(retry.waitForExistence(timeout: 5), "Repair must expose header Retry")
                XCTAssertTrue(repair.waitForExistence(timeout: 5), "Repair must expose composer repair")
                XCTAssertTrue(repair.isHittable)
                XCTAssertTrue(retry.isHittable)
                attachText("controls-\(tag)", "secondary=\(retry.frame);primary=\(repair.frame)")
            case "signin":
                XCTAssertEqual(hook.label, "再ログインが必要です")
                XCTAssertTrue(retry.isHittable)
                attachText("controls-\(tag)", "login=\(retry.frame)")
            case "midreply":
                XCTAssertFalse(app.descendants(matching: .any)["chat.working"].firstMatch.exists,
                               "Disconnected mid-reply must not claim Working")
            default:
                break
            }
            return captureReconnect(app, "ios-reconnect-\(tag)-glass")
    }

    func testCaptureRunningToolAfterFixtureReconnect() {
        for dark in [false, true] {
            let tag = dark ? "dark" : "light"
            let app = launchReconnectFixture(state: "resume-tool", dark: dark)
            defer { app.terminate() }
            let activity = app.descendants(matching: .any)["chat.working"].firstMatch
            let retry = app.buttons["laa.employee.header.retry"].firstMatch
            XCTAssertTrue(retry.waitForExistence(timeout: 10))
            checkReadout(app, tag + "-tool-before", equals: "path=up;repair=0;manual=1;calls=0;preserve=0;running=0;readFile=1")
            XCTAssertFalse(activity.exists)
            capture(app, "ios-tool-\(tag)-before")
            attachText("tool-\(tag)-retry", "frame=\(retry.frame);hittable=\(retry.isHittable)")
            XCTAssertGreaterThanOrEqual(retry.frame.height, 44)
            XCTAssertTrue(retry.isHittable)
            retry.tap()
            checkReadout(app, tag + "-tool-resumed", equals: "path=up;repair=0;manual=0;calls=1;preserve=1;running=1;readFile=1")
            XCTAssertTrue(retry.waitForNonExistence(timeout: 5))
            XCTAssertTrue(activity.waitForExistence(timeout: 5))
            XCTAssertTrue(app.frame.intersects(activity.frame))
            attachText("tool-\(tag)-visible", "frame=\(activity.frame);label=\(activity.label)")
            capture(app, "ios-tool-\(tag)-resumed")

            // VoiceOver readout audit: the activity container must expose exactly
            // one staticText `.word` with the spoken tool label, and the container
            // itself must not duplicate that label.
            let wordInActivity = activity.descendants(matching: .any).matching(identifier: "chat.working.word")
            let staticWordInActivity = activity.staticTexts.matching(identifier: "chat.working.word")
            let appStaticWord = app.staticTexts.matching(identifier: "chat.working.word")
            let globalWord = app.descendants(matching: .any).matching(identifier: "chat.working.word")
            let word = staticWordInActivity.firstMatch
            let wordExists = word.waitForExistence(timeout: 5)
            let activityDescendants = activity.descendants(matching: .any).allElementsBoundByIndex
            let activityLabel = activity.label
            let wordLabel = wordExists ? word.label : "<missing>"
            let wordFrame = wordExists ? "\(word.frame)" : "<missing>"
            let wordType = wordExists ? "\(word.elementType.rawValue)" : "<missing>"
            let wordIdentifier = wordExists ? word.identifier : "<missing>"
            let anyWord = wordInActivity.firstMatch
            let anyWordExists = anyWord.exists
            let anyWordLabel = anyWordExists ? anyWord.label : "<missing>"
            let anyWordType = anyWordExists ? "\(anyWord.elementType.rawValue)" : "<missing>"
            let descendantDump = activityDescendants
                .map { "(\($0.elementType.rawValue), \($0.identifier), \($0.label))" }
                .joined(separator: "\n")
            let workingWithFiles = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label == %@", "Working with files"))
                .allElementsBoundByIndex
                .map { "(\($0.elementType.rawValue), \($0.identifier), \($0.label))" }
                .joined(separator: "\n")
            let activityWorkingWithFiles = activity.descendants(matching: .any)
                .matching(NSPredicate(format: "label == %@", "Working with files"))
                .allElementsBoundByIndex
                .map { "(\($0.elementType.rawValue), \($0.identifier), \($0.label))" }
                .joined(separator: "\n")
            let diagnostic = """
            activity.type=\(activity.elementType.rawValue)
            activity.identifier=\(activity.identifier)
            activity.label=\(activityLabel)
            word.type=\(wordType)
            word.identifier=\(wordIdentifier)
            word.label=\(wordLabel)
            word.frame=\(wordFrame)
            wordInActivity.firstMatch.exists=\(anyWordExists)
            wordInActivity.firstMatch.type=\(anyWordType)
            wordInActivity.firstMatch.label=\(anyWordLabel)
            wordInActivity.count=\(wordInActivity.count)
            staticWordInActivity.count=\(staticWordInActivity.count)
            appStaticWord.count=\(appStaticWord.count)
            globalWord.count=\(globalWord.count)
            activityDescendants:
            \(descendantDump)
            app elements matching "Working with files":
            \(workingWithFiles)
            activity descendants matching "Working with files":
            \(activityWorkingWithFiles)
            activity.debugDescription:
            \(activity.debugDescription)
            """
            attachText("tool-\(tag)-word-accessibility", diagnostic)
            // Keep both Light and Dark diagnostics if one assertion fails; every failure still fails the test.
            continueAfterFailure = true
            XCTAssertTrue(wordExists, "chat.working.word staticText must exist inside activity-container (\(tag))")
            XCTAssertEqual(wordInActivity.count, 1, "activity-container must contain exactly one chat.working.word element (\(tag))")
            XCTAssertEqual(staticWordInActivity.count, 1, "activity-container must contain exactly one staticText chat.working.word (\(tag))")
            XCTAssertEqual(appStaticWord.count, 1, "app must expose exactly one staticText chat.working.word (\(tag))")
            XCTAssertEqual(globalWord.count, 1, "app must expose exactly one chat.working.word element (\(tag))")
            guard wordExists else { continue }
            XCTAssertFalse(word.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                           "chat.working.word label must not be empty (\(tag))")
            XCTAssertEqual(word.label, "Working with files", "read_file must read as Working with files (\(tag))")
            XCTAssertNotEqual(activity.label, word.label,
                              "activity-container must not duplicate the .word readout (\(tag))")
            let readoutLabels = [activity.label] + activityDescendants.map(\.label)
            let readoutOccurrences = readoutLabels.filter { $0 == word.label }.count
            XCTAssertEqual(readoutOccurrences, 1,
                           "activity-container must expose the .word label exactly once (\(tag)); got \(readoutOccurrences)")
            XCTAssertTrue(app.frame.intersects(word.frame),
                          "chat.working.word must be inside the app frame (\(tag))")
            XCTAssertTrue(activity.frame.intersects(word.frame),
                          "chat.working.word must be inside activity-container frame (\(tag))")

            // Shimmer-cycle verification: 5 samples 0.40s apart span 1.6s of the
            // 1.7s cycle, covering both the sweep and pause phases.
            var cycleSamples: [String] = []
            for sample in 0..<5 {
                if sample > 0 { Thread.sleep(forTimeInterval: 0.40) }
                let sampleWordExists = word.exists
                let sampleWordLabel = sampleWordExists ? word.label : "<missing>"
                let sampleActivityLabel = activity.label
                let sampleWordInActivityCount = wordInActivity.count
                let sampleStaticWordInActivityCount = staticWordInActivity.count
                let sampleAppStaticWordCount = appStaticWord.count
                let sampleGlobalWordCount = globalWord.count
                let sampleDescendants = activity.descendants(matching: .any).allElementsBoundByIndex
                let sampleReadoutLabels = [sampleActivityLabel] + sampleDescendants.map(\.label)
                let sampleReadoutOccurrences = sampleReadoutLabels.filter { $0 == sampleWordLabel }.count
                cycleSamples.append("sample=\(sample);wordExists=\(sampleWordExists);word.label=\(sampleWordLabel);activity.label=\(sampleActivityLabel);wordInActivity=\(sampleWordInActivityCount);staticWordInActivity=\(sampleStaticWordInActivityCount);appStaticWord=\(sampleAppStaticWordCount);globalWord=\(sampleGlobalWordCount);readoutOccurrences=\(sampleReadoutOccurrences)")
                XCTAssertTrue(sampleWordExists, "cycle sample \(sample): chat.working.word staticText must exist (\(tag))")
                XCTAssertEqual(sampleWordInActivityCount, 1, "cycle sample \(sample): activity-container must contain exactly one chat.working.word element (\(tag))")
                XCTAssertEqual(sampleStaticWordInActivityCount, 1, "cycle sample \(sample): activity-container must contain exactly one staticText chat.working.word (\(tag))")
                XCTAssertEqual(sampleAppStaticWordCount, 1, "cycle sample \(sample): app must expose exactly one staticText chat.working.word (\(tag))")
                XCTAssertEqual(sampleGlobalWordCount, 1, "cycle sample \(sample): app must expose exactly one chat.working.word element (\(tag))")
                XCTAssertEqual(sampleWordLabel, "Working with files", "cycle sample \(sample): read_file must read as Working with files (\(tag))")
                XCTAssertNotEqual(sampleActivityLabel, sampleWordLabel, "cycle sample \(sample): activity-container must not duplicate the .word readout (\(tag))")
                XCTAssertEqual(sampleReadoutOccurrences, 1, "cycle sample \(sample): activity-container must expose the .word label exactly once (\(tag)); got \(sampleReadoutOccurrences)")
            }
            attachText("tool-\(tag)-cycle-samples", cycleSamples.joined(separator: "\n"))
        }
    }

    // MARK: - 4. S357 Work review sheet Bridge surface labels (req_f6d7f09a5609)

    func testCaptureS357WorkReviewSheetSurfaces() {
        for theme in ["light", "dark"] {
            let app = launchWorkSessions(fixture: "s357-surfaces", theme: theme)
            defer { app.terminate() }
            let reviewer = app.buttons["work.sessions.reviewer"].firstMatch
            XCTAssertTrue(reviewer.waitForExistence(timeout: 20))
            reviewer.tap()
            let veritas = app.descendants(matching: .any)["work.sessions.reviewer.detail"].firstMatch
            XCTAssertTrue(veritas.waitForExistence(timeout: 10))
            capture(app, "ios-s357-veritas-sheet-\(theme)")

            let openSession = app.buttons["work.sessions.reviewer.openSession.ses_fixture_s18"].firstMatch
            XCTAssertTrue(openSession.waitForExistence(timeout: 5))
            openSession.tap()
            let card = app.descendants(matching: .any)["work.session.ses_fixture_s18.reviewerCard"].firstMatch
            XCTAssertTrue(card.waitForExistence(timeout: 10))
            let hasSurfaceLabel = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label CONTAINS %@", "iPhone（TestFlight）"))
                .firstMatch
                .waitForExistence(timeout: 5)
            XCTAssertTrue(hasSurfaceLabel, "S357 review card must render translated Bridge surface labels")
            capture(app, "ios-s357-detail-surfaces-\(theme)")

            // Keep the anchored view above, then inspect the lower edge of the
            // actual scroll viewport. Never tap Reconnect or contact the Bridge.
            let reconnect = app.buttons["Reconnect"].firstMatch
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.68))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.38))
            start.press(forDuration: 0.05, thenDragTo: end)
            capture(app, "ios-s357-detail-bottom-\(theme)")
            if reconnect.exists {
                attachText("s357-\(theme)-reconnect", "frame=\(reconnect.frame);hittable=\(reconnect.isHittable)")
                XCTAssertTrue(reconnect.isHittable, "The failure action must clear the composer")
            }
        }
    }
}
#endif
