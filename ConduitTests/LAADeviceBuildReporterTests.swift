#if LAA_BUILD
import XCTest
@testable import Conduit

/// Unit tests for passive installed-build reporting (req_3cd6d6d09f28).
@MainActor
final class LAADeviceBuildReporterTests: XCTestCase {
    private let credsA = LAABridgeCredentials(
        baseURL: URL(string: "https://mac.example.ts.net:8445")!,
        deviceID: "dev_0123456789abcdef",
        token: "tok_a"
    )
    private let credsB = LAABridgeCredentials(
        baseURL: URL(string: "https://mac.example.ts.net:8445")!,
        deviceID: "dev_fedcba9876543210",
        token: "tok_b"
    )

    func testPayloadExtractsInfoDictionaryAndSanitizesOSVersion() {
        let payload = LAADeviceBuildPayload.current(
            trigger: "launch",
            info: [
                "CFBundleVersion": "2611292100",
                "CFBundleShortVersionString": "0.1.15",
                "CFBundleIdentifier": "com.laa-inc.laa",
            ],
            platform: "ios",
            osVersion: "Version 27.0\n(Build 24A123)!"
        )
        XCTAssertEqual(
            payload,
            LAADeviceBuildPayload(
                build: "2611292100",
                version: "0.1.15",
                bundleId: "com.laa-inc.laa",
                platform: "ios",
                osVersion: "Version 27.0(Build 24A123)",
                trigger: "launch"
            )
        )
        XCTAssertNil(LAADeviceBuildPayload.current(trigger: "launch", info: [:], platform: "ios", osVersion: "27.0"))
    }

    func testThrottleSkipsDuplicateWithinWindowAndRetriesAfterFailureOrBuildChange() async {
        var now = Date(timeIntervalSince1970: 1_764_432_000)
        var build = "2611292100"
        var nextResult = true
        var sent: [(LAADeviceBuildPayload, String)] = []

        let reporter = LAADeviceBuildReporter(
            minInterval: 300,
            now: { now },
            readCredentials: { [credsA] in credsA },
            makePayload: { trigger in
                LAADeviceBuildPayload(
                    build: build,
                    version: "0.1.15",
                    bundleId: "com.laa-inc.laa",
                    platform: "ios",
                    osVersion: "27.0",
                    trigger: trigger
                )
            },
            transport: { payload, creds in
                await MainActor.run { sent.append((payload, creds.deviceID)) }
                return await MainActor.run { nextResult }
            }
        )

        // First launch sends immediately.
        let first = await reporter.report(trigger: "launch")
        XCTAssertTrue(first)
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent[0].0.trigger, "launch")

        // Immediate foreground within 300s is throttled.
        now = now.addingTimeInterval(60)
        let throttled = await reporter.report(trigger: "foreground")
        XCTAssertTrue(throttled)
        XCTAssertEqual(sent.count, 1)

        // After 300s, sends again.
        now = now.addingTimeInterval(245)
        let afterWindow = await reporter.report(trigger: "foreground")
        XCTAssertTrue(afterWindow)
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(sent[1].0.trigger, "foreground")

        // Upgraded build bypasses throttle immediately.
        build = "2611300015"
        now = now.addingTimeInterval(5)
        nextResult = false
        let failedUpgrade = await reporter.report(trigger: "background")
        XCTAssertFalse(failedUpgrade)
        XCTAssertEqual(sent.count, 3)

        // Failed report is NOT throttled on next attempt.
        nextResult = true
        now = now.addingTimeInterval(2)
        let retriedUpgrade = await reporter.report(trigger: "foreground")
        XCTAssertTrue(retriedUpgrade)
        XCTAssertEqual(sent.count, 4)
        XCTAssertEqual(sent[3].0.build, "2611300015")

        // Switching paired device bypasses throttle immediately.
        let otherDevice = await reporter.report(trigger: "foreground", credentials: credsB)
        XCTAssertTrue(otherDevice)
        XCTAssertEqual(sent.count, 5)
        XCTAssertEqual(sent[4].1, credsB.deviceID)
    }
}
#endif
