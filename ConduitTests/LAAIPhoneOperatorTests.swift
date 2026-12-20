#if LAA_BUILD
import XCTest
@testable import Conduit

private final class LAAIPhoneOperatorStub: URLProtocol {
    nonisolated(unsafe) static var replies: [String: (status: Int, body: Data)] = [:]
    nonisolated(unsafe) static var paths: [String] = []
    nonisolated(unsafe) static var bodies: [String: Data] = [:]

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let key = "\(request.httpMethod ?? "GET") \(request.url!.path)"
        Self.paths.append(key)
        if let body = Self.readBody(from: request) {
            Self.bodies[key] = body
        }
        let reply = Self.replies[key] ?? (404, Data(#"{"value":{"error":"not found"}}"#.utf8))
        client?.urlProtocol(self, didReceive: HTTPURLResponse(
            url: request.url!, statusCode: reply.status, httpVersion: nil,
            headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func readBody(from request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 1024
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: bufferSize)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }

    override func stopLoading() {}
}

@MainActor
final class LAAIPhoneOperatorTests: XCTestCase {
    private func stubClient() -> LAAIPhoneOperatorClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LAAIPhoneOperatorStub.self]
        let session = URLSession(configuration: config)
        return LAAIPhoneOperatorClient(baseURL: URL(string: "http://127.0.0.1:8100")!, session: session)!
    }

    override func setUp() {
        super.setUp()
        LAAIPhoneOperatorTool.resetTurnStateForTesting()
        LAAIPhoneOperatorStub.paths = []
        LAAIPhoneOperatorStub.bodies = [:]
        LAAIPhoneOperatorStub.replies = [
            "GET /status": (200, Data(#"{"value":{"ready":true}}"#.utf8)),
            "POST /session": (200, Data(#"{"sessionId":"s1","value":{}}"#.utf8)),
            "GET /session/s1/wda/activeAppInfo": (200, Data(#"{"value":{"bundleId":"com.apple.mobilesafari"}}"#.utf8)),
            "GET /session/s1/source": (200, Data("""
                <?xml version="1.0" encoding="UTF-8"?>
                <AppiumAUT>
                  <XCUIElementTypeApplication type="XCUIElementTypeApplication" label="Safari" x="0" y="0" width="390" height="844">
                    <XCUIElementTypeButton type="XCUIElementTypeButton" label="Safari" x="10" y="20" width="100" height="40"/>
                    <XCUIElementTypeSecureTextField type="XCUIElementTypeSecureTextField" label="パスワード" value="secret" x="10" y="100" width="200" height="40"/>
                  </XCUIElementTypeApplication>
                </AppiumAUT>
                """.utf8)),
            "POST /session/s1/wda/tap": (200, Data(#"{"value":{}}"#.utf8)),
            "POST /session/s1/wda/keys": (200, Data(#"{"value":{}}"#.utf8)),
            "POST /session/s1/wda/dragfromtoforduration": (200, Data(#"{"value":{}}"#.utf8)),
            "POST /session/s1/wda/homescreen": (200, Data(#"{"value":{}}"#.utf8)),
        ]
    }

    func testClientAcceptsOnlyLoopbackRunner() {
        XCTAssertNil(LAAIPhoneOperatorClient(baseURL: URL(string: "http://192.168.1.2:8100")!))
        XCTAssertNil(LAAIPhoneOperatorClient(baseURL: URL(string: "https://127.0.0.1:8100")!))
        XCTAssertNil(LAAIPhoneOperatorClient(baseURL: URL(string: "http://127.0.0.1:8200")!))
        XCTAssertNotNil(LAAIPhoneOperatorClient(baseURL: URL(string: "http://127.0.0.1:8100")!))
    }

    func testProbeAndLookParseRunnerAndHideSecureValues() async throws {
        let client = stubClient()
        let report = await client.probe()
        XCTAssertEqual(report, LAAIPhoneOperatorAccessReport(reachable: true, ready: true, message: "接続できました。音声からiPhoneを操作できます。"))
        let screen = try await client.look()
        XCTAssertEqual(screen.app, "com.apple.mobilesafari")
        XCTAssertEqual(screen.elements.count, 3)
        let button = try XCTUnwrap(screen.elements.first { $0.type == "XCUIElementTypeButton" })
        XCTAssertEqual(button.label, "Safari")
        XCTAssertEqual(button.center.x, 60)
        XCTAssertEqual(button.center.y, 40)
        let secure = try XCTUnwrap(screen.elements.first { $0.secure })
        XCTAssertNil(secure.value)
    }

    func testPolicyRefusesSensitiveActionsAndKeepsSafeOnes() throws {
        XCTAssertNoThrow(try LAAIPhoneOperatorPolicy.check(action: "look"))
        XCTAssertNoThrow(try LAAIPhoneOperatorPolicy.check(action: "type", text: "渋谷駅"))
        XCTAssertThrowsError(try LAAIPhoneOperatorPolicy.check(action: "type", text: "パスワードを入れて"))
        XCTAssertThrowsError(try LAAIPhoneOperatorPolicy.check(action: "tap", label: "削除"))
        XCTAssertThrowsError(try LAAIPhoneOperatorPolicy.check(action: "launch", bundleId: "com.apple.Passbook"))
        XCTAssertThrowsError(try LAAIPhoneOperatorPolicy.check(action: "erase"))
        XCTAssertThrowsError(try LAAIPhoneOperatorPolicy.check(action: "type", text: String(repeating: "a", count: 401)))
    }

    func testToolRunsLookAndLabelTapOnlyWithSpokenRequest() async throws {
        let client = stubClient()
        let turn = { (UUID(), "Safariを開いて") }
        let look = await LAAIPhoneOperatorTool.run(["action": "look"], client: client,
                                                   enabled: true, isSupported: true, lastUserTurn: turn)
        let lookJSON = try XCTUnwrap(look["result"])
        XCTAssertTrue(lookJSON.contains("Safari"))
        XCTAssertFalse(lookJSON.contains("secret"))
        XCTAssertFalse(lookJSON.contains("パスワード"))
        XCTAssertFalse(lookJSON.contains("XCUIElementTypeSecureTextField"))
        XCTAssertFalse(lookJSON.contains("\"y\":100"))

        let tap = await LAAIPhoneOperatorTool.run(["action": "tap", "label": "Safari"], client: client,
                                                  enabled: true, isSupported: true, lastUserTurn: turn)
        XCTAssertTrue(tap["result"]?.contains("タップ") == true)
        XCTAssertTrue(LAAIPhoneOperatorStub.paths.contains("POST /session/s1/wda/tap"))

        let refused = await LAAIPhoneOperatorTool.run(["action": "type", "text": "認証コード"], client: client,
                                                      enabled: true, isSupported: true, lastUserTurn: turn)
        XCTAssertNotNil(refused["error"])
        XCTAssertFalse(LAAIPhoneOperatorStub.paths.contains("POST /session/s1/wda/keys"))

        let silent = await LAAIPhoneOperatorTool.run(["action": "look"], client: client,
                                                     enabled: true, isSupported: true,
                                                     lastUserTurn: { (nil, "") })
        XCTAssertNotNil(silent["error"])
        let missingID = await LAAIPhoneOperatorTool.run(["action": "look"], client: client,
                                                        enabled: true, isSupported: true,
                                                        lastUserTurn: { (nil, "見て") })
        XCTAssertNotNil(missingID["error"])
        let disabled = await LAAIPhoneOperatorTool.run(["action": "look"], client: client,
                                                       enabled: false, isSupported: true, lastUserTurn: turn)
        XCTAssertNotNil(disabled["error"])
    }

    func testAllowedTypeSendsOneCharacterStringsJSON() async throws {
        let client = stubClient()
        let result = await LAAIPhoneOperatorTool.run(["action": "type", "text": "渋谷駅"], client: client,
                                                     enabled: true, isSupported: true,
                                                     lastUserTurn: { (UUID(), "渋谷駅と入力して") })
        XCTAssertNotNil(result["result"])
        XCTAssertTrue(LAAIPhoneOperatorStub.paths.contains("POST /session/s1/wda/keys"))
        let body = try XCTUnwrap(LAAIPhoneOperatorStub.bodies["POST /session/s1/wda/keys"])
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(payload["value"] as? [String], ["渋", "谷", "駅"])
    }

    func testActiveAppBlocksSensitiveBundlesAndUnknownMutatingActions() async throws {
        let client = stubClient()
        let blockedBundles = [
            "com.apple.Passwords",
            "com.apple.Preferences",
            "com.apple.Settings",
            "com.apple.mobilephone",
            "com.apple.mobilemail",
            "com.apple.MobileSMS",
            "com.apple.Passbook",
            "com.agilebits.onepassword-ios",
        ]
        for bundleId in blockedBundles {
            LAAIPhoneOperatorStub.paths = []
            LAAIPhoneOperatorStub.replies["GET /session/s1/wda/activeAppInfo"] = (
                200, Data(#"{"value":{"bundleId":"\#(bundleId)"}}"#.utf8))
            for action in [
                ["action": "look"],
                ["action": "tap", "x": 50, "y": 40],
                ["action": "type", "text": "hello"],
                ["action": "swipe", "fromX": 100, "fromY": 500, "toX": 100, "toY": 200],
            ] as [[String: Any]] {
                let outcome = await LAAIPhoneOperatorTool.run(
                    action, client: client, enabled: true, isSupported: true,
                    lastUserTurn: { (UUID(), "確認して") })
                XCTAssertNotNil(outcome["error"], "\(bundleId) should refuse \(action)")
            }
            XCTAssertFalse(LAAIPhoneOperatorStub.paths.contains("GET /session/s1/source"), "\(bundleId) should not read /source")
            XCTAssertFalse(LAAIPhoneOperatorStub.paths.contains("POST /session/s1/wda/tap"))
            XCTAssertFalse(LAAIPhoneOperatorStub.paths.contains("POST /session/s1/wda/keys"))
            XCTAssertFalse(LAAIPhoneOperatorStub.paths.contains("POST /session/s1/wda/dragfromtoforduration"))
        }

        // Unknown foreground app refuses mutating actions but allows read-only look.
        LAAIPhoneOperatorStub.paths = []
        LAAIPhoneOperatorStub.replies["GET /session/s1/wda/activeAppInfo"] = (200, Data(#"{"value":{}}"#.utf8))
        let lookUnknown = await LAAIPhoneOperatorTool.run(
            ["action": "look"], client: client, enabled: true, isSupported: true,
            lastUserTurn: { (UUID(), "画面を見て") })
        XCTAssertNotNil(lookUnknown["result"])
        for action in [
            ["action": "tap", "x": 50, "y": 40],
            ["action": "type", "text": "hello"],
            ["action": "swipe", "fromX": 100, "fromY": 500, "toX": 100, "toY": 200],
        ] as [[String: Any]] {
            let outcome = await LAAIPhoneOperatorTool.run(
                action, client: client, enabled: true, isSupported: true,
                lastUserTurn: { (UUID(), "操作して") })
            XCTAssertNotNil(outcome["error"], "Unknown active app should refuse \(action)")
        }
        XCTAssertFalse(LAAIPhoneOperatorStub.paths.contains("POST /session/s1/wda/tap"))
        XCTAssertFalse(LAAIPhoneOperatorStub.paths.contains("POST /session/s1/wda/keys"))
        XCTAssertFalse(LAAIPhoneOperatorStub.paths.contains("POST /session/s1/wda/dragfromtoforduration"))
    }

    func testTapCoordinateAndLabelSafetyChecks() async throws {
        let client = stubClient()
        // Coordinate tap inside secure element is refused.
        let tapSecure = await LAAIPhoneOperatorTool.run(
            ["action": "tap", "x": 50, "y": 120], client: client, enabled: true, isSupported: true,
            lastUserTurn: { (UUID(), "ここをタップ") })
        XCTAssertNotNil(tapSecure["error"])
        XCTAssertFalse(LAAIPhoneOperatorStub.paths.contains("POST /session/s1/wda/tap"))

        // Substring label tap matching a secure element is refused.
        let tapSecureLabel = await LAAIPhoneOperatorTool.run(
            ["action": "tap", "label": "パス"], client: client, enabled: true, isSupported: true,
            lastUserTurn: { (UUID(), "パスをタップ") })
        XCTAssertNotNil(tapSecureLabel["error"])

        // Safe coordinate tap succeeds.
        let tapSafe = await LAAIPhoneOperatorTool.run(
            ["action": "tap", "x": 50, "y": 40], client: client, enabled: true, isSupported: true,
            lastUserTurn: { (UUID(), "Safariをタップ") })
        XCTAssertNotNil(tapSafe["result"])
        XCTAssertTrue(LAAIPhoneOperatorStub.paths.contains("POST /session/s1/wda/tap"))

        // Substring label and coordinate taps hitting sensitive buttons are refused.
        LAAIPhoneOperatorStub.paths = []
        LAAIPhoneOperatorStub.replies["GET /session/s1/source"] = (200, Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <AppiumAUT>
              <XCUIElementTypeApplication type="XCUIElementTypeApplication" label="Notes" x="0" y="0" width="390" height="844">
                <XCUIElementTypeButton type="XCUIElementTypeButton" label="削除する" x="10" y="200" width="120" height="44"/>
                <XCUIElementTypeButton type="XCUIElementTypeButton" label="閉じる" x="10" y="20" width="80" height="40"/>
              </XCUIElementTypeApplication>
            </AppiumAUT>
            """.utf8))
        let substringRefused = await LAAIPhoneOperatorTool.run(
            ["action": "tap", "label": "する"], client: client, enabled: true, isSupported: true,
            lastUserTurn: { (UUID(), "押して") })
        XCTAssertNotNil(substringRefused["error"])
        let coordSensitiveRefused = await LAAIPhoneOperatorTool.run(
            ["action": "tap", "x": 60, "y": 220], client: client, enabled: true, isSupported: true,
            lastUserTurn: { (UUID(), "押して") })
        XCTAssertNotNil(coordSensitiveRefused["error"])
        XCTAssertFalse(LAAIPhoneOperatorStub.paths.contains("POST /session/s1/wda/tap"))

        // Sensitive alert blocks even benign coordinate/label taps.
        LAAIPhoneOperatorStub.replies["GET /session/s1/source"] = (200, Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <AppiumAUT>
              <XCUIElementTypeApplication type="XCUIElementTypeApplication" label="Store" x="0" y="0" width="390" height="844">
                <XCUIElementTypeAlert type="XCUIElementTypeAlert" label="購入の確認" x="40" y="300" width="310" height="200">
                  <XCUIElementTypeButton type="XCUIElementTypeButton" label="OK" x="200" y="440" width="100" height="44"/>
                </XCUIElementTypeAlert>
              </XCUIElementTypeApplication>
            </AppiumAUT>
            """.utf8))
        let alertCoordRefused = await LAAIPhoneOperatorTool.run(
            ["action": "tap", "x": 250, "y": 460], client: client, enabled: true, isSupported: true,
            lastUserTurn: { (UUID(), "OKを押して") })
        XCTAssertNotNil(alertCoordRefused["error"])
        let alertLabelRefused = await LAAIPhoneOperatorTool.run(
            ["action": "tap", "label": "OK"], client: client, enabled: true, isSupported: true,
            lastUserTurn: { (UUID(), "OKを押して") })
        XCTAssertNotNil(alertLabelRefused["error"])
        XCTAssertFalse(LAAIPhoneOperatorStub.paths.contains("POST /session/s1/wda/tap"))
    }

    func testTurnFreshnessAndPerTurnActionCap() async throws {
        let client = stubClient()
        let base = ContinuousClock.now
        let turnA = UUID()
        let turnB = UUID()

        // Cap mutating actions per user turn while still allowing read-only look.
        for index in 0..<LAAIPhoneOperatorPolicy.maxMutatingActionsPerTurn {
            let outcome = await LAAIPhoneOperatorTool.run(
                ["action": "home"], client: client, enabled: true, isSupported: true,
                now: base + .seconds(index),
                lastUserTurn: { (turnA, "ホームに戻って") })
            XCTAssertNotNil(outcome["result"], "Action \(index + 1) should succeed")
        }
        let capped = await LAAIPhoneOperatorTool.run(
            ["action": "home"], client: client, enabled: true, isSupported: true,
            now: base + .seconds(10),
            lastUserTurn: { (turnA, "もう一度") })
        XCTAssertNotNil(capped["error"], "Exceeding maxMutatingActionsPerTurn must be refused")
        let lookStillAllowed = await LAAIPhoneOperatorTool.run(
            ["action": "look"], client: client, enabled: true, isSupported: true,
            now: base + .seconds(11),
            lastUserTurn: { (turnA, "画面を見て") })
        XCTAssertNotNil(lookStillAllowed["result"])

        // New turn resets cap; retired turn is refused as stale.
        let freshTurn = await LAAIPhoneOperatorTool.run(
            ["action": "home"], client: client, enabled: true, isSupported: true,
            now: base + .seconds(12),
            lastUserTurn: { (turnB, "ホームへ") })
        XCTAssertNotNil(freshTurn["result"])
        let replayedTurn = await LAAIPhoneOperatorTool.run(
            ["action": "home"], client: client, enabled: true, isSupported: true,
            now: base + .seconds(13),
            lastUserTurn: { (turnA, "古い指示") })
        XCTAssertNotNil(replayedTurn["error"], "Retired turn ID must be refused")

        // Expired turn past maxTurnAge is refused.
        let expired = await LAAIPhoneOperatorTool.run(
            ["action": "look"], client: client, enabled: true, isSupported: true,
            now: base + .seconds(12) + LAAIPhoneOperatorPolicy.maxTurnAge + .seconds(1),
            lastUserTurn: { (turnB, "画面を見て") })
        XCTAssertNotNil(expired["error"], "Expired turn must be refused")
    }

    func testRunnerErrorUsesFormatLocalizationKey() {
        let description = LAAIPhoneOperatorError.runner("HTTP 500").errorDescription ?? ""
        XCTAssertTrue(description.contains("HTTP 500"), description)
        XCTAssertFalse(description.contains("%@"), description)
        XCTAssertFalse(description.contains("\\("), description)
    }

    func testNonFiniteNumericArgumentsAreRejectedWithoutCrashing() async {
        let client = stubClient()
        let nanTap = await LAAIPhoneOperatorTool.run(
            ["action": "tap", "x": Double.nan, "y": 40.0], client: client, enabled: true, isSupported: true,
            lastUserTurn: { (UUID(), "タップして") })
        XCTAssertEqual(nanTap["error"], LAAIPhoneOperatorError.invalidArguments.localizedDescription)

        let infSwipe = await LAAIPhoneOperatorTool.run(
            ["action": "swipe", "fromX": 10.0, "fromY": 20.0, "toX": 30.0, "toY": 40.0, "duration": Double.infinity],
            client: client, enabled: true, isSupported: true,
            lastUserTurn: { (UUID(), "スワイプして") })
        XCTAssertEqual(infSwipe["error"], LAAIPhoneOperatorError.invalidArguments.localizedDescription)
        XCTAssertFalse(LAAIPhoneOperatorStub.paths.contains("POST /session/s1/wda/tap"))
        XCTAssertFalse(LAAIPhoneOperatorStub.paths.contains("POST /session/s1/wda/dragfromtoforduration"))

        // Exercise default client (.shared) and isSupported (isDeviceSupported) resolution on MainActor.
        let disabledDefault = await LAAIPhoneOperatorTool.run(
            ["action": "look"], enabled: false, lastUserTurn: { (UUID(), "画面を見て") })
        XCTAssertEqual(disabledDefault["error"], LAAIPhoneOperatorError.disabled.localizedDescription)
    }
}
#endif
