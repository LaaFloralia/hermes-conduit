#if LAA_BUILD
import XCTest
@testable import Conduit

/// Chat no longer offers a Fast control, but the speed Hermes reports for a
/// chat is still decoded and kept per chat, and Work's session Fast pill
/// remains the supported Fast control.
final class LAAChatFastTests: XCTestCase {
    func testSpeedIsKeptAgainstTheChatItWasReportedFor() {
        var runtime = LAAChatRuntime()
        XCTAssertNil(runtime.shown(for: ["monet"]).speed)
        runtime.applySpeed(sessionID: "monet", fast: true, serviceTier: "priority")
        XCTAssertEqual(runtime.shown(for: ["monet"]).speed, .fast)
        // Another chat reads unknown, not the previous chat's speed.
        XCTAssertNil(runtime.shown(for: ["ada"]).speed)
        runtime.applySpeed(sessionID: "monet", fast: true, serviceTier: "ultrafast")
        XCTAssertEqual(runtime.shown(for: ["monet"]).speed, .ultrafast)
        // A report without `fast` keeps the value; `fast: false` is normal.
        runtime.applySpeed(sessionID: "monet", fast: nil, serviceTier: nil)
        XCTAssertEqual(runtime.shown(for: ["monet"]).speed, .ultrafast)
        runtime.applySpeed(sessionID: "monet", fast: false, serviceTier: nil)
        XCTAssertEqual(runtime.shown(for: ["monet"]).speed, .normal)
        // The model and effort are untouched by a speed report.
        XCTAssertEqual(runtime.shown(for: ["monet"]), .init(model: nil, provider: nil, effort: nil, speed: .normal))
    }

    func testNoChatProfileUsesFixedMuseRuntime() {
        XCTAssertNil(LAAChatFixedRuntime.of(profile: "laa-soap"))
        XCTAssertNil(LAAChatFixedRuntime.of(profile: "laa-monet"))
        XCTAssertNil(LAAChatFixedRuntime.of(profile: "laa-monet-dots"))
    }

    @MainActor func testModelSettingsDoNotExposeASecondFastControl() {
        let keys = SettingsView.modelFields.map(\.key)
        XCTAssertFalse(keys.contains("agent.service_tier"))
        XCTAssertTrue(keys.contains("model_context_length"))
    }
}
#endif
