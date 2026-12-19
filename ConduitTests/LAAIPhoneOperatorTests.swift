#if LAA_BUILD
import XCTest
@testable import Conduit

private final class LAAIPhoneOperatorStub: URLProtocol {
    nonisolated(unsafe) static var replies: [String: (status: Int, body: Data)] = [:]
    nonisolated(unsafe) static var paths: [String] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let key = "\(request.httpMethod ?? "GET") \(request.url!.path)"
        Self.paths.append(key)
        let reply = Self.replies[key] ?? (404, Data(#"{"value":{"error":"not found"}}"#.utf8))
        client?.urlProtocol(self, didReceive: HTTPURLResponse(
            url: request.url!, statusCode: reply.status, httpVersion: nil,
            headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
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
        LAAIPhoneOperatorStub.paths = []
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
        XCTAssertNotNil(look["result"])
        XCTAssertTrue(look["result"]?.contains("Safari") == true)
        XCTAssertFalse(look["result"]?.contains("secret") == true)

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
        let disabled = await LAAIPhoneOperatorTool.run(["action": "look"], client: client,
                                                       enabled: false, isSupported: true, lastUserTurn: turn)
        XCTAssertNotNil(disabled["error"])
    }
}
#endif
