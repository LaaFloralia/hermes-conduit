#if LAA_BUILD
import CoreFoundation
import Foundation
import XCTest
@testable import Conduit

/// Deterministic offline tests for the one-turn Auto ME opt-in plumbing:
/// the pure send gate, the `gateway.ready` capability, the exact
/// `prompt.submit` wire key, and the unchanged manual/off/unsupported paths.
@MainActor
final class LAAAutoMEWireTests: XCTestCase {
    private let epoch = "auto-me-wire-epoch"
    private var priorGroupsDashboardID: UUID?

    override func setUp() async throws {
        try await super.setUp()
        LAAChatModelAllowList.resetForTesting()
        priorGroupsDashboardID = LAAGroupsStore.shared.dashboardID
        LAAGroupsStore.shared.restore(dashboardID: UUID())
    }

    override func tearDown() async throws {
        LAAChatModelAllowList.resetForTesting()
        LAAGroupsStore.shared.restore(dashboardID: priorGroupsDashboardID ?? UUID())
        try await super.tearDown()
    }

    // MARK: - Pure gate

    private func turn(
        isEnabled: Bool = true,
        gatewaySupportsAutoME: Bool = true,
        isQueued: Bool = false,
        isVoice: Bool = false,
        isCall: Bool = false,
        isPendingReplay: Bool = false,
        isGroup: Bool = false,
        isHidden: Bool = false,
        isSlash: Bool = false,
        hasText: Bool = true,
        isAttachmentOnly: Bool = false,
        isCurrentConversation: Bool = true,
        hasKnownManualPin: Bool = false
    ) -> LAAChatAutoMESendGate.Turn {
        .init(
            isEnabled: isEnabled,
            gatewaySupportsAutoME: gatewaySupportsAutoME,
            isQueued: isQueued,
            isVoice: isVoice,
            isCall: isCall,
            isPendingReplay: isPendingReplay,
            isGroup: isGroup,
            isHidden: isHidden,
            isSlash: isSlash,
            hasText: hasText,
            isAttachmentOnly: isAttachmentOnly,
            isCurrentConversation: isCurrentConversation,
            hasKnownManualPin: hasKnownManualPin
        )
    }

    func testGateEligibleOnlyForRegularOneToOneTurn() {
        XCTAssertTrue(LAAChatAutoMESendGate.eligible(turn()))
        let ineligible: [(String, LAAChatAutoMESendGate.Turn)] = [
            ("toggle off", turn(isEnabled: false)),
            ("gateway without capability", turn(gatewaySupportsAutoME: false)),
            ("queued", turn(isQueued: true)),
            ("voice", turn(isVoice: true)),
            ("call", turn(isCall: true)),
            ("pending replay", turn(isPendingReplay: true)),
            ("group", turn(isGroup: true)),
            ("hidden", turn(isHidden: true)),
            ("slash", turn(isSlash: true)),
            ("blank text", turn(hasText: false)),
            ("attachment-only", turn(isAttachmentOnly: true)),
            ("stale/wrong conversation", turn(isCurrentConversation: false)),
            ("known manual pin", turn(hasKnownManualPin: true))
        ]
        for (name, value) in ineligible {
            XCTAssertFalse(LAAChatAutoMESendGate.eligible(value), name)
        }
    }

    // MARK: - AppState regular send

    func testRegularSendCarriesAutoMEOnlyOnPromptSubmitWhenCapabilityAndToggleOn() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: LAAChatAutoMEStore.defaultsKey)
        let (client, socket) = try await connect(
            profile: "laa-monet",
            capabilities: ["laa_auto_me": true, "client_turn_id": true]
        )
        defer { client.disconnect() }
        let app = try makeAppState(defaults: defaults, client: client, profile: "laa-monet", sessionID: "sess-auto")
        let before = defaults.persistentDomain(forName: suite) ?? [:]
        let params = try await sendRegular(app, socket, text: "予定を要約して")
        let after = defaults.persistentDomain(forName: suite) ?? [:]
        XCTAssertEqual(params["session_id"] as? String, "sess-auto")
        XCTAssertEqual(params["text"] as? String, "予定を要約して")
        XCTAssertTrue(isJSONBoolTrue(params["laa_auto_me"]))
        XCTAssertNotNil(params["client_turn_id"] as? String)
        XCTAssertNil(params["surface"])
        XCTAssertNil(params["voice_turn"])
        XCTAssertNil(params["queued"])
        XCTAssertNil(params["display_kind"])
        XCTAssertEqual(socket.methods.filter { $0 == "prompt.submit" }.count, 1)
        assertOnlyPromptSubmitCarriesAutoME(socket)
        assertNoModelOrSessionMutationRPCs(socket)
        XCTAssertTrue(
            (before as NSDictionary).isEqual(after as NSDictionary),
            "regular send must not write preferences"
        )
    }

    func testToggleOffLeavesWireUnchanged() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let (client, socket) = try await connect(
            profile: "laa-monet",
            capabilities: ["laa_auto_me": true, "client_turn_id": true]
        )
        defer { client.disconnect() }
        let app = try makeAppState(defaults: defaults, client: client, profile: "laa-monet", sessionID: "sess-auto")
        let params = try await sendRegular(app, socket, text: "予定を要約して")
        XCTAssertNil(params["laa_auto_me"])
        XCTAssertNotNil(params["client_turn_id"] as? String)
        assertNoAutoMEAnywhere(socket)
    }

    func testOldGatewayWithoutCapabilityNeverGetsAutoME() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: LAAChatAutoMEStore.defaultsKey)
        let (client, socket) = try await connect(
            profile: "laa-monet",
            capabilities: ["client_turn_id": true]
        )
        defer { client.disconnect() }
        let app = try makeAppState(defaults: defaults, client: client, profile: "laa-monet", sessionID: "sess-auto")
        let params = try await sendRegular(app, socket, text: "予定を要約して")
        XCTAssertNil(params["laa_auto_me"])
        XCTAssertNotNil(params["client_turn_id"] as? String)
        assertNoAutoMEAnywhere(socket)
    }

    func testKnownManualPinDoesNotCarryAutoME() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: LAAChatAutoMEStore.defaultsKey)
        let list = LAAChatModelAllowList(
            keys: ["gpt-6-3-astra"],
            routeMeta: ["pi\u{1F}gpt-6-3-astra": .init(manual: true)]
        )
        defaults.set(try JSONEncoder().encode(list), forKey: LAAChatModelAllowList.storageKey)
        LAAChatModelAllowList.resetForTesting()
        let (client, socket) = try await connect(
            profile: "laa-monet",
            capabilities: ["laa_auto_me": true]
        )
        defer { client.disconnect() }
        let app = try makeAppState(defaults: defaults, client: client, profile: "laa-monet", sessionID: "sess-auto")
        app.runtime.model = "gpt-6.3-astra"
        app.runtime.provider = "pi"
        let params = try await sendRegular(app, socket, text: "予定")
        XCTAssertNil(params["laa_auto_me"])
        assertNoAutoMEAnywhere(socket)
    }

    func testGroupTurnDoesNotCarryAutoME() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: LAAChatAutoMEStore.defaultsKey)
        let groups = LAAGroupsStore.shared
        let priorDashboardID = groups.dashboardID
        let cacheKey = "laa.groups.listing.v1"
        let priorCache = UserDefaults.standard.object(forKey: cacheKey)
        defer {
            UserDefaults.standard.set(priorCache, forKey: cacheKey)
            groups.restore(dashboardID: priorDashboardID ?? UUID())
        }
        let group = LAAGroup(
            id: LAAGroup.allStaffID,
            kind: .allStaff,
            name: "All Staff",
            members: [LAAGroup.monet, "laa-cto"],
            main: LAAGroup.monet,
            context: "",
            sessionID: "all-staff-session"
        )
        groups.adopt(
            LAAGroupsListing(groups: [group], direct: [LAAGroup.monet: "direct-monet"]),
            dashboardID: UUID()
        )
        let (client, socket) = try await connect(
            profile: LAAGroup.monet,
            capabilities: ["laa_auto_me": true, "laa_groups": true]
        )
        defer { client.disconnect() }
        client.laaAddressee = { _ in "laa-cto" }
        let app = try makeAppState(
            defaults: defaults,
            client: client,
            profile: LAAGroup.monet,
            sessionID: "all-staff-session"
        )
        let params = try await sendRegular(app, socket, text: "予定")
        XCTAssertEqual(params["laa_addressee"] as? String, "laa-cto")
        XCTAssertNil(params["laa_auto_me"])
        assertNoAutoMEAnywhere(socket)
    }

    func testPendingReplayDoesNotCarryAutoMEAndPreservesRequestID() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: LAAChatAutoMEStore.defaultsKey)
        let (client, socket) = try await connect(
            profile: "laa-monet",
            capabilities: ["laa_auto_me": true, "client_turn_id": true]
        )
        defer { client.disconnect() }
        let app = try makeAppState(defaults: defaults, client: client, profile: "laa-monet", sessionID: "sess-auto")
        let pendingID = UUID()
        let sending = Task { @MainActor in
            await LAAChatTurnIdentity.$pendingID.withValue(pendingID) {
                await app.submitComposer(text: "予定")
            }
        }
        let prompt = try await waitForRequest("prompt.submit", socket)
        try socket.reply(prompt, ["status": "streaming"])
        _ = await sending.value
        let params = try XCTUnwrap(prompt["params"] as? [String: Any])
        XCTAssertNil(params["laa_auto_me"])
        XCTAssertEqual(params["client_turn_id"] as? String, pendingID.uuidString)
        assertNoAutoMEAnywhere(socket)
    }

    // MARK: - HermesClient wire

    func testRefusedAutoMEParamIsNotResubmitted() async throws {
        let (client, socket) = try await connect(
            profile: "laa-monet",
            capabilities: ["laa_auto_me": true]
        )
        defer { client.disconnect() }
        let sending = Task { @MainActor in
            try await client.sendPrompt("sess-1", text: "予定", autoME: true)
        }
        let prompt = try await waitForRequest("prompt.submit", socket)
        try socket.replyError(prompt, code: 4000, message: "unknown param laa_auto_me")
        do {
            _ = try await sending.value
            XCTFail("expected the refusal to propagate")
        } catch {
            // Expected: no resubmit with or without the opt-in.
        }
        XCTAssertEqual(socket.methods.filter { $0 == "prompt.submit" }.count, 1)
    }

    func testCapabilityResetsAtDisconnectAndOnReadyFalse() async throws {
        let (client, socket) = try await connect(
            profile: "laa-monet",
            capabilities: ["laa_auto_me": true]
        )
        defer { client.disconnect() }
        XCTAssertTrue(client.laaHasAutoME)
        try socket.event([
            "type": "gateway.ready",
            "payload": ["replay_epoch": epoch, "laa_auto_me": false]
        ])
        try await wait { client.laaHasAutoME == false }
        XCTAssertFalse(client.laaHasAutoME)
        try socket.event([
            "type": "gateway.ready",
            "payload": ["replay_epoch": epoch, "laa_auto_me": true]
        ])
        try await wait { client.laaHasAutoME == true }
        XCTAssertTrue(client.laaHasAutoME)
        client.disconnect()
        XCTAssertFalse(client.laaHasAutoME)
    }

    func testSendPromptGuardsVoiceQueuedAndHiddenTurns() async throws {
        let (client, socket) = try await connect(
            profile: "laa-monet",
            capabilities: ["laa_auto_me": true]
        )
        defer { client.disconnect() }

        let voiceSending = Task { @MainActor in
            try await client.sendPrompt(
                "sess-1", text: "予定", surface: AppState.spokenPromptSurface,
                voiceTurn: true, autoME: true
            )
        }
        let voicePrompt = try await waitForRequest("prompt.submit", socket, occurrence: 1)
        try socket.reply(voicePrompt, ["status": "streaming"])
        _ = try await voiceSending.value
        XCTAssertNil((voicePrompt["params"] as? [String: Any])?["laa_auto_me"], "voice")

        let queuedSending = Task { @MainActor in
            try await client.sendPrompt("sess-1", text: "予定", queued: true, autoME: true)
        }
        let queuedPrompt = try await waitForRequest("prompt.submit", socket, occurrence: 2)
        try socket.reply(queuedPrompt, ["status": "streaming"])
        _ = try await queuedSending.value
        XCTAssertNil((queuedPrompt["params"] as? [String: Any])?["laa_auto_me"], "queued")

        let hiddenSending = Task { @MainActor in
            try await client.sendPrompt("sess-1", text: "予定", hidden: true, autoME: true)
        }
        let hiddenPrompt = try await waitForRequest("prompt.submit", socket, occurrence: 3)
        try socket.reply(hiddenPrompt, ["status": "streaming"])
        _ = try await hiddenSending.value
        XCTAssertNil((hiddenPrompt["params"] as? [String: Any])?["laa_auto_me"], "hidden")

        assertNoAutoMEAnywhere(socket)
    }

    // MARK: - Helpers

    private func makeDefaults() throws -> (UserDefaults, String) {
        let suite = "LAAAutoMEWireTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        return (defaults, suite)
    }

    private func makeAppState(
        defaults: UserDefaults,
        client: HermesClient,
        profile: String,
        sessionID: String
    ) throws -> AppState {
        let cacheDefaults = try XCTUnwrap(UserDefaults(suiteName: "LAAAutoMEWireTests.cache.\(UUID().uuidString)"))
        let app = AppState(
            defaults: defaults,
            loadSavedConnection: false,
            sessionPresentationCache: SessionPresentationCache(defaults: cacheDefaults)
        )
        app.setActiveProfileForTesting(profile)
        app.client = client
        app.connection = client.connection
        app.isConnected = true
        app.activeSessionId = sessionID
        return app
    }

    private func connect(
        profile: String? = nil,
        capabilities: [String: Any] = [:]
    ) async throws -> (HermesClient, AutoMEWireSocket) {
        let transport = AutoMEWireTransport()
        let client = HermesClient(
            connection: .init(baseUrl: "https://auto-me-wire.invalid", ticket: "fixture"),
            profile: profile,
            transportFactory: { transport },
            monitorsPath: false
        )
        let connected = Task { try await client.connect() }
        try await wait { transport.open != nil }
        transport.open?(transport.socket)
        var payload = capabilities
        payload["replay_epoch"] = epoch
        try transport.socket.event(["type": "gateway.ready", "payload": payload])
        let handshake = try await waitForRequest("client.capabilities", transport.socket)
        try transport.socket.reply(handshake, [:])
        try await connected.value
        return (client, transport.socket)
    }

    private func sendRegular(
        _ app: AppState,
        _ socket: AutoMEWireSocket,
        text: String
    ) async throws -> [String: Any] {
        let sending = Task { @MainActor in await app.submitComposer(text: text) }
        let prompt = try await waitForRequest("prompt.submit", socket)
        try socket.reply(prompt, ["status": "streaming"])
        _ = await sending.value
        return try XCTUnwrap(prompt["params"] as? [String: Any])
    }

    private func waitForRequest(
        _ method: String,
        _ socket: AutoMEWireSocket,
        occurrence: Int = 1
    ) async throws -> [String: Any] {
        try await wait { socket.requests.filter { $0["method"] as? String == method }.count >= occurrence }
        return socket.requests.filter { $0["method"] as? String == method }[occurrence - 1]
    }

    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        struct FixtureTimeout: Error {}
        XCTFail("Fixture did not reach expected state")
        throw FixtureTimeout()
    }

    private func isJSONBoolTrue(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID() && number.boolValue
    }

    private func assertOnlyPromptSubmitCarriesAutoME(
        _ socket: AutoMEWireSocket,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for request in socket.requests {
            let method = request["method"] as? String ?? ""
            let params = request["params"] as? [String: Any] ?? [:]
            if method == "prompt.submit" {
                XCTAssertNotNil(params["laa_auto_me"], "prompt.submit should carry laa_auto_me", file: file, line: line)
            } else {
                XCTAssertNil(params["laa_auto_me"], "\(method) must not carry laa_auto_me", file: file, line: line)
            }
        }
    }

    private func assertNoAutoMEAnywhere(
        _ socket: AutoMEWireSocket,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for request in socket.requests {
            let method = request["method"] as? String ?? ""
            let params = request["params"] as? [String: Any] ?? [:]
            XCTAssertNil(params["laa_auto_me"], "\(method) must not carry laa_auto_me", file: file, line: line)
        }
    }

    private func assertNoModelOrSessionMutationRPCs(
        _ socket: AutoMEWireSocket,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let forbidden: Set<String> = [
            "config.set", "model.set", "session.set_model", "session.resume", "session.create",
            "session.steer", "session.redirect", "session.interrupt", "session.title",
            "session.yolo", "session.busy_input_mode", "session.delete", "session.archive"
        ]
        let found = socket.methods.filter { forbidden.contains($0) }
        XCTAssertTrue(found.isEmpty, "Unexpected model/session mutation RPCs: \(found)", file: file, line: line)
    }
}

private final class AutoMEWireTransport: HermesWebSocketTransport {
    let socket = AutoMEWireSocket()
    var open: ((any HermesWebSocket) -> Void)?
    func makeSocket(
        request: URLRequest,
        onOpen: @escaping (any HermesWebSocket) -> Void,
        onCloseBeforeOpen: @escaping (any HermesWebSocket) -> Void
    ) -> any HermesWebSocket {
        open = onOpen
        return socket
    }
    func invalidate() {}
}

private final class AutoMEWireSocket: HermesWebSocket, @unchecked Sendable {
    private struct Disconnected: Error {}
    private let lock = NSLock()
    private var _requests: [[String: Any]] = []
    private var closed = false
    private let stream = AsyncThrowingStream<URLSessionWebSocketTask.Message, Error>.makeStream()
    private lazy var iterator = stream.stream.makeAsyncIterator()

    var requests: [[String: Any]] { lock.withLock { _requests } }
    var methods: [String] { requests.compactMap { $0["method"] as? String } }
    var closeCode: URLSessionWebSocketTask.CloseCode { lock.withLock { closed ? .normalClosure : .invalid } }

    func resume() {}
    func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) { drop() }

    func send(_ message: URLSessionWebSocketTask.Message, completionHandler: @escaping @Sendable (Error?) -> Void) {
        do {
            if case .string(let text) = message,
               let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] {
                lock.withLock { _requests.append(object) }
            }
            completionHandler(nil)
        } catch {
            completionHandler(error)
        }
    }

    func receive() async throws -> URLSessionWebSocketTask.Message {
        guard let message = try await iterator.next() else { throw Disconnected() }
        return message
    }

    func drop() {
        lock.withLock { closed = true }
        stream.continuation.finish(throwing: Disconnected())
    }

    func deliver(_ payload: [String: Any]) throws {
        let bytes = try JSONSerialization.data(withJSONObject: payload)
        stream.continuation.yield(.string(String(decoding: bytes, as: UTF8.self)))
    }

    func event(_ body: [String: Any]) throws {
        try deliver(["jsonrpc": "2.0", "method": "event", "params": body])
    }

    func reply(_ request: [String: Any], _ result: [String: Any]) throws {
        try deliver(["jsonrpc": "2.0", "id": try XCTUnwrap(request["id"]), "result": result])
    }

    func replyError(_ request: [String: Any], code: Int, message: String) throws {
        try deliver([
            "jsonrpc": "2.0",
            "id": try XCTUnwrap(request["id"]),
            "error": ["code": code, "message": message]
        ])
    }
}
#endif
