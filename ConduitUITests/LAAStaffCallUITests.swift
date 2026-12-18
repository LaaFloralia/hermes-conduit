#if LAA_BUILD
import XCTest
import UIKit

final class LAAStaffCallUITests: XCTestCase {
    func testStaffVoiceSettings() {
        let app = launch("-laa-speech-settings")
        let irodori = app.buttons["laa.staffVoice.tts.irodori"]
        XCTAssertTrue(irodori.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'haru'")).firstMatch.exists)
        irodori.tap()
        let haas = app.buttons["laa.staffVoice.stt.haas"]
        XCTAssertTrue(haas.waitForExistence(timeout: 3))
        haas.tap()
        XCTAssertTrue(haas.isSelected && irodori.isSelected)
        XCTAssertTrue(app.staticTexts["laa.staffVoice.missing"].exists)
        attachScreenshot(name: "employee-speech-pending")
    }

    func testCallChatReturnAndEnd() {
        let app = launch()
        XCTAssertTrue(app.buttons["laa.employee.call"].waitForExistence(timeout: 10))
        app.buttons["laa.employee.header"].tap()
        XCTAssertTrue(app.staticTexts["社長秘書・総合アドバイザー"].waitForExistence(timeout: 5))
        app.buttons["laa.staff.intro.close"].tap()
        app.buttons["laa.employee.call"].tap()
        XCTAssertTrue(app.buttons["laa.call.chat"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["laa.call.name"].exists)
        XCTAssertFalse(app.staticTexts["laa.call.engine"].exists)
        XCTAssertEqual(app.buttons["laa.call.mute"].label, "消音")
        XCTAssertEqual(app.buttons["laa.call.chat"].label, "チャット")
        XCTAssertEqual(app.buttons["laa.call.end"].label, "終了")
        app.buttons["laa.call.mute"].tap()
        XCTAssertEqual(app.buttons["laa.call.mute"].label, "消音を解除")
        app.buttons["laa.call.back"].tap()
        XCTAssertTrue(app.buttons["laa.call.return"].waitForExistence(timeout: 5))
        app.buttons["laa.call.return"].tap()
        XCTAssertTrue(app.buttons["laa.call.chat"].waitForExistence(timeout: 5))
        app.buttons["laa.call.chat"].tap()
        XCTAssertTrue(app.staticTexts["laa.fixture.conversation"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["laa.call.return"].waitForExistence(timeout: 5))
        attachScreenshot(name: "staff-chat-in-call")
        app.buttons["laa.call.return"].tap()
        XCTAssertTrue(app.buttons["laa.call.end"].waitForExistence(timeout: 5))
        app.buttons["laa.call.end"].tap()
        XCTAssertTrue(app.staticTexts["laa.fixture.conversation"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["laa.call.return"].exists)
    }

    func testEmployeeVoiceSettingAndCall() {
        // The picker exists only where the engine has voices to choose:
        // this launch's engine is Gemini Live.
        let app = launch("-laa-gemini-call-engine", "-AppleLanguages", "(en)", "-conduit.appLanguage", "en")
        XCTAssertTrue(app.buttons["laa.employee.header"].waitForExistence(timeout: 10))
        app.buttons["laa.employee.header"].tap()
        let picker = app.descendants(matching: .any)["laa.employee.voice-setting"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        attachScreenshot(name: "employee-voice-settings")
        picker.tap()
        let choice = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Kore")).firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 5))
        choice.tap()
        app.buttons["laa.staff.intro.close"].tap()
        app.buttons["laa.employee.call"].tap()
        XCTAssertTrue(app.buttons["laa.call.end"].waitForExistence(timeout: 10))
        attachScreenshot(name: "employee-call")
    }

    func testLocalLiveEngineOffersNoVoiceToChoose() {
        let app = launch()
        XCTAssertTrue(app.buttons["laa.employee.header"].waitForExistence(timeout: 10))
        app.buttons["laa.employee.header"].tap()
        XCTAssertTrue(app.staticTexts["社長秘書・総合アドバイザー"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["laa.employee.voice-setting"].exists)
    }

    func testEmployeeCallStartsFromThePhoneNotTheComposer() {
        let app = launch("-laa-composer-fixture")
        let field = app.textViews["composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        // The expanded composer has no mic or voice button (owner, 2026-11-09).
        XCTAssertTrue(app.buttons["composer.action"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["composer.voice"].exists)
        XCTAssertFalse(app.buttons["composer.dictate"].exists)
        let phone = app.buttons["laa.employee.call"]
        XCTAssertTrue(phone.isEnabled)
        phone.tap()
        let name = app.staticTexts["laa.call.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        XCTAssertEqual(name.label, "Morgan")
        XCTAssertFalse(app.staticTexts["laa.call.engine"].exists)
        app.buttons["laa.call.chat"].tap()
        let context = app.staticTexts["laa.fixture.call-context"]
        XCTAssertTrue(context.waitForExistence(timeout: 5))
        XCTAssertEqual(context.label, "laa-cfo|fixture-conversation")
    }

    func testPhoneResumesSavedEmployeeCallWithPersona() {
        // The argument domain supplies consent only to this test process.
        let app = launch("-laa-composer-fixture", "-laa-saved-call",
                         "-conduit.liveVoiceProviderConsent.gemini-live", "YES")
        XCTAssertTrue(app.staticTexts["laa.fixture.saved-call"].waitForExistence(timeout: 10))
        let phone = app.buttons["laa.employee.call"]
        XCTAssertTrue(phone.waitForExistence(timeout: 10))
        XCTAssertTrue(phone.isEnabled)
        phone.tap()
        XCTAssertTrue(app.staticTexts["laa.call.name"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["laa.call.name"].label, "Morgan")
        assertLabel(app, "laa.fixture.resume-evidence",
                    "fixture-conversation|laa-cfo|fixture-conversation|laa-cfo")
        assertLabel(app, "laa.fixture.status-path",
                    "/api/plugins/conduit_push/gemini-live/status?profile=laa-cfo")
        assertLabel(app, "laa.fixture.persona-path",
                    "/api/plugins/conduit_push/personality?profile=laa-cfo")
        app.buttons["laa.call.chat"].tap()
        let context = app.staticTexts["laa.fixture.call-context"]
        XCTAssertTrue(context.waitForExistence(timeout: 5))
        XCTAssertEqual(context.label, "laa-cfo|fixture-conversation")
    }

    func testPhoneIsDisabledWhileWidgetCallWaits() {
        let app = launch("-laa-composer-fixture", "-laa-pending-call")
        let pending = app.buttons["laa.fixture.pending-call"]
        XCTAssertTrue(pending.waitForExistence(timeout: 10))
        pending.tap()
        let phone = app.buttons["laa.employee.call"]
        XCTAssertTrue(phone.waitForExistence(timeout: 5))
        XCTAssertFalse(phone.isEnabled)
        XCTAssertFalse(app.staticTexts["laa.call.name"].exists)
    }

    func testDefaultCallButtonsDisableDuringPendingEmployeePlanAndRecover() {
        let app = launch("-laa-composer-fixture", "-laa-default-call", "-laa-pending-call")
        let home = app.buttons["laa.fixture.default-call"]
        XCTAssertTrue(home.waitForExistence(timeout: 10))
        XCTAssertTrue(home.isEnabled)
        let field = app.textViews["composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        // A plain chat's composer has no voice button either.
        XCTAssertTrue(app.buttons["composer.action"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["laa.voice.button"].exists)
        let pending = app.buttons["laa.fixture.pending-call"]
        pending.tap()
        XCTAssertFalse(home.isEnabled)
        XCTAssertFalse(app.staticTexts["laa.call.name"].exists)
        pending.tap()
        XCTAssertTrue(home.isEnabled)
    }

    func testDictationMenuExplainsUnavailableCallDuringPendingPlan() {
        let app = launch("-laa-composer-fixture", "-laa-default-call", "-laa-pending-call", "-laa-dictation-button")
        let pending = app.buttons["laa.fixture.pending-call"]
        XCTAssertTrue(pending.waitForExistence(timeout: 10))
        pending.tap()
        let dictation = app.buttons["laa.fixture.dictation"]
        XCTAssertTrue(dictation.waitForExistence(timeout: 5))
        XCTAssertTrue(dictation.isEnabled)
        dictation.press(forDuration: 1)
        let call = app.buttons["laa.voice.menu.call"]
        XCTAssertTrue(call.waitForExistence(timeout: 5))
        XCTAssertFalse(call.isEnabled)
        XCTAssertTrue(call.label.contains("別の通話を終了してください"))
        // Reopen the fixture to leave the native menu before checking the
        // clear state; the transition itself is covered by the previous test.
        app.terminate()
        let cleared = launch("-laa-composer-fixture", "-laa-default-call", "-laa-pending-call", "-laa-dictation-button")
        let clearedDictation = cleared.buttons["laa.fixture.dictation"]
        XCTAssertTrue(clearedDictation.waitForExistence(timeout: 10))
        clearedDictation.press(forDuration: 1)
        let clearedCall = cleared.buttons["laa.voice.menu.call"]
        XCTAssertTrue(clearedCall.waitForExistence(timeout: 5))
        XCTAssertTrue(clearedCall.isEnabled)
        XCTAssertFalse(clearedCall.label.contains("別の通話を終了してください"))
    }

    private func assertLabel(_ app: XCUIApplication, _ identifier: String, _ label: String) {
        let matching = app.staticTexts.matching(identifier: identifier)
            .matching(NSPredicate(format: "label == %@", label)).firstMatch
        XCTAssertTrue(matching.waitForExistence(timeout: 10),
                      "\(identifier) was \(app.staticTexts[identifier].label)")
    }

    func testUnavailableBridgeExplainsDisabledCallAndClassicVoiceIsNotRequired() {
        for (argument, reason) in [("-laa-unpaired", "端末を接続すると通話できます"),
                                   ("-laa-revoked", "端末を再接続してください"),
                                   ("-laa-offline", "Macに接続してください")] {
            let app = launch(argument)
            let button = app.buttons["laa.employee.call"]
            XCTAssertTrue(button.waitForExistence(timeout: 10))
            XCTAssertFalse(button.isEnabled)
            let header = app.descendants(matching: .any)["laa.employee.header"]
            XCTAssertTrue(header.waitForExistence(timeout: 5))
            header.tap()
            XCTAssertTrue(app.staticTexts[reason].waitForExistence(timeout: 5))
            app.terminate()
        }
        let app = launch("-laa-no-voice")
        let button = app.buttons["laa.employee.call"]
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        XCTAssertTrue(button.isEnabled)
    }

    func testLightDarkAndReduceMotionScreenshots() throws {
        for (name, args) in [("light", [String]()), ("dark", ["-laa-dark"]),
                             ("reduce-motion", ["-laa-reduce-motion"])] {
            let app = launch(args)
            let call = app.buttons["laa.employee.call"]
            XCTAssertTrue(call.waitForExistence(timeout: 10))
            attachScreenshot(name: "staff-chat-\(name)")
            call.tap()
            XCTAssertTrue(app.buttons["laa.call.end"].waitForExistence(timeout: 10))
            attachScreenshot(name: "staff-call-\(name)")
            let background = try LAAScreenPixel.sideBackground(XCUIScreen.main.screenshot())
            if name == "dark" {
                XCTAssertLessThan(background.max() ?? 255, 64, "Dark call background must use the dark token")
            } else {
                XCTAssertGreaterThan(background.min() ?? 0, 200, "Light call background must use the light token")
            }
            app.terminate()
        }
    }

    func testNativeCallShowsSystemRoutePicker() {
        let app = launch("-laa-native-call")
        let call = app.buttons["laa.employee.call"]
        XCTAssertTrue(call.waitForExistence(timeout: 10))
        call.tap()
        let picker = app.descendants(matching: .any)["laa.call.audio-route"]
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        XCTAssertEqual(picker.label, "スピーカー、音声の出力先")
        attachScreenshot(name: "staff-call-system-route")
    }

    func testFailedCallShowsRetryButtonAndReconnects() {
        let app = launch("-laa-call-failed-once")
        let call = app.buttons["laa.employee.call"]
        XCTAssertTrue(call.waitForExistence(timeout: 10))
        call.tap()
        let retry = app.buttons["laa.call.retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["音声サービスの起動が間に合いませんでした"].exists)
        retry.tap()
        XCTAssertTrue(app.buttons["laa.call.chat"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["laa.call.chat"].isEnabled)
        XCTAssertFalse(retry.exists)
        app.buttons["laa.call.end"].tap()
    }

    private func attachScreenshot(name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func launch(_ arguments: String...) -> XCUIApplication { launch(arguments) }
    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-laa-staff-call-fixture"] + arguments
        app.launchInLab()
        return app
    }
}

enum LAAScreenPixel {
    static func sideBackground(_ screenshot: XCUIScreenshot) throws -> [UInt8] {
        let image = try XCTUnwrap(UIImage(data: screenshot.pngRepresentation)?.cgImage)
        // A point at the side avoids the centred avatar, text and controls.
        let pixel = try XCTUnwrap(image.cropping(to: CGRect(x: image.width / 100, y: image.height / 2,
                                                           width: 1, height: 1)))
        var rgba = [UInt8](repeating: 0, count: 4)
        let rendered = rgba.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: 1, height: 1,
                                          bitsPerComponent: 8, bytesPerRow: 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                            CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        XCTAssertTrue(rendered)
        return Array(rgba.prefix(3))
    }

}
#endif
