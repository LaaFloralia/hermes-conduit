#if LAA_BUILD
import Foundation
import XCTest
@testable import Conduit

@MainActor
private final class FakeHaruGrantProvider: HaruGrantProviding {
    var grants: [Result<HaruConnectGrant, Error>] = []
    var grantDelay: Duration?
    var ignoreCancellationGrantContinuation: CheckedContinuation<HaruConnectGrant, Error>?
    var useUncooperativeGrantOnce = false
    var startResults: [Result<HaruStartResult, Error>] = []
    var requests: [(rotate: Bool, takeover: Bool, ttlMinutes: Int, voiceSlot: String?, strict: Bool)] = []
    var startCount = 0
    var disconnectCount = 0
    var disconnectTokens: [String?] = []

    static func sampleGrant(
        host: String = "relay.example.test",
        token: String = String(repeating: "a", count: 32) + "." + String(repeating: "B", count: 43),
        expiresInMs: Int = 3_600_000,
        voiceSlot: String? = "monet",
        strict: Bool? = true
    ) -> HaruConnectGrant {
        HaruConnectGrant(
            webSocketUrl: "wss://\(host)/v1/client",
            protocol: "laa-haru.v1",
            token: token,
            rotated: true,
            kicked: false,
            expiresAt: "2027-01-01T00:00:00Z",
            expiresInMs: expiresInMs,
            connectExpiresAt: "2027-01-01T00:05:00Z",
            connectExpiresInMs: 300_000,
            model: "haru-122b",
            gpu: "A100",
            voiceLang: "ja",
            relayRegion: "apac",
            framing: ["opus-binary-v1", "pcm16-binary-v1"],
            audioInputRate: 16_000,
            audioOutputRate: 24_000,
            nonConfidentialOnly: true,
            recordingDisabled: true,
            strict: strict,
            voiceSlot: voiceSlot,
            voiceSlots: nil
        )
    }

    static func sampleStartResult(state: String = "starting") -> HaruStartResult {
        HaruStartResult(
            ok: true,
            state: state,
            model: "haru-122b",
            gpu: "A100",
            voiceLang: "ja",
            relayRegion: "apac",
            startedAtUtc: "2026-12-06T00:00:00Z"
        )
    }

    func requestConnectGrant(rotate: Bool, takeover: Bool, ttlMinutes: Int, voiceSlot: String?, strict: Bool) async throws -> HaruConnectGrant {
        requests.append((rotate, takeover, ttlMinutes, voiceSlot, strict))
        if useUncooperativeGrantOnce {
            useUncooperativeGrantOnce = false
            return try await withCheckedThrowingContinuation { cont in
                ignoreCancellationGrantContinuation = cont
            }
        }
        if let grantDelay { try await Task.sleep(for: grantDelay) }
        if grants.isEmpty { return Self.sampleGrant(voiceSlot: voiceSlot, strict: strict) }
        return try grants.removeFirst().get()
    }

    func requestStart() async throws -> HaruStartResult {
        startCount += 1
        if startResults.isEmpty { return Self.sampleStartResult() }
        return try startResults.removeFirst().get()
    }

    func disconnectClient() async {
        await disconnectClient(expectedToken: nil)
    }

    func disconnectClient(expectedToken: String?) async {
        disconnectCount += 1
        disconnectTokens.append(expectedToken)
    }
}

@MainActor
private final class FakeHaruSocket: HaruRelaySocket {
    var sentFrames: [Data] = []
    var incomingQueue: [Result<Data, Error>] = []
    var pendingReceive: CheckedContinuation<Data, Error>?
    var closed = false
    var closeToReport: GeminiLiveServerClose?

    func send(_ data: Data) async throws {
        guard !closed else { throw CancellationError() }
        sentFrames.append(data)
    }

    func receive() async throws -> Data {
        guard !closed else { throw CancellationError() }
        if !incomingQueue.isEmpty {
            return try incomingQueue.removeFirst().get()
        }
        return try await withCheckedThrowingContinuation { cont in
            pendingReceive = cont
        }
    }

    func pushIncoming(_ data: Data) {
        if let cont = pendingReceive {
            pendingReceive = nil
            cont.resume(returning: data)
        } else {
            incomingQueue.append(.success(data))
        }
    }

    func failIncoming(_ error: Error, close: GeminiLiveServerClose? = nil) {
        closeToReport = close
        if let cont = pendingReceive {
            pendingReceive = nil
            cont.resume(throwing: error)
        } else {
            incomingQueue.append(.failure(error))
        }
    }

    func close() {
        closed = true
        if let cont = pendingReceive {
            pendingReceive = nil
            cont.resume(throwing: CancellationError())
        }
    }

    func serverClose(within timeout: Duration) async -> GeminiLiveServerClose? {
        closeToReport
    }
}

@MainActor
final class HaruLiveVoiceTests: XCTestCase {
    private var savedConfig: LAAStaffCallEngineConfig!
    private var savedRead: (@MainActor () async throws -> LAAStaffCallEngineConfig)!

    override func setUp() async throws {
        try await super.setUp()
        savedConfig = LAAStaffCallEngineStore.shared.config
        savedRead = LAAStaffCallEngineStore.shared.read
        LAAStaffCallEngineStore.shared.persists = false
    }

    override func tearDown() async throws {
        LAAStaffCallEngineStore.shared.read = savedRead
        LAAStaffCallEngineStore.shared.adopt(savedConfig)
        LAAStaffCallEngineStore.shared.persists = true
        try await super.tearDown()
    }

    // MARK: - Protocol & Grant Validation

    func testProtocolEncodesSetupWithVoiceSlotAndIgnoresTextFrames() throws {
        let setup = HaruLiveProtocol.encodeSetup(sampleRate: 16_000, voiceSlot: "laa-monet", strict: true)
        XCTAssertEqual(setup.first, HaruLiveProtocol.kindSetup)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(setup.dropFirst())) as? [String: Any])
        XCTAssertEqual(json["type"] as? String, "setup")
        XCTAssertEqual(json["sample_rate"] as? Int, 16_000)
        XCTAssertEqual(json["voice_slot"] as? String, "monet")
        XCTAssertEqual(json["strict"] as? Bool, true)

        XCTAssertNil(HaruLiveProtocol.normalizedVoiceSlot("../secret"))
        XCTAssertEqual(HaruLiveProtocol.decode(Data([0x00])), .handshake)
        let ackPayload = Data([HaruLiveProtocol.kindSetup])
            + Data("{\"type\":\"setup_ack\",\"ok\":true,\"requested_slot\":\"monet\",\"voice_slot\":\"monet\",\"mode\":\"custom_slot\"}".utf8)
        XCTAssertEqual(
            HaruLiveProtocol.decode(ackPayload),
            .setupAck(.init(ok: true, voiceSlot: "monet", mode: "custom_slot", error: nil, requestedSlot: "monet"))
        )
        let errAckPayload = Data([HaruLiveProtocol.kindSetup])
            + Data("{\"type\":\"setup_ack\",\"ok\":false,\"error\":\"voice_slot_unavailable\",\"requested_slot\":\"cto\",\"voice_slot\":null,\"mode\":\"error\"}".utf8)
        XCTAssertEqual(
            HaruLiveProtocol.decode(errAckPayload),
            .setupAck(.init(ok: false, voiceSlot: nil, mode: "error", error: "voice_slot_unavailable", requestedSlot: "cto"))
        )
        XCTAssertEqual(HaruLiveProtocol.decode(Data([0x02, 0x68, 0x69])), .textIgnored)
        XCTAssertEqual(HaruLiveProtocol.decode(Data([0x12, 0x01, 0x02, 0x03])), .audio(Data([0x01, 0x02])))

        // Local Live session.update forwards staff profile as audio.output.voice
        let localUpdate = LocalLiveProtocol.sessionUpdate(voice: "laa-monet")
        let localAudio = (localUpdate["session"] as? [String: Any])?["audio"] as? [String: Any]
        let localOutput = localAudio?["output"] as? [String: Any]
        XCTAssertEqual(localOutput?["voice"] as? String, "laa-monet")
        let defaultUpdate = LocalLiveProtocol.sessionUpdate(voice: nil)
        let defaultOutput = ((defaultUpdate["session"] as? [String: Any])?["audio"] as? [String: Any])?["output"] as? [String: Any]
        XCTAssertNil(defaultOutput?["voice"])
    }

    func testGrantValidationEnforcesTLSPathHostPinningAndRedactsToken() throws {
        let secret = String(repeating: "Z", count: 43)
        let token = String(repeating: "f", count: 32) + "." + secret
        let grant = FakeHaruGrantProvider.sampleGrant(host: "relay.example.test", token: token)

        XCTAssertFalse(grant.description.contains(secret))
        XCTAssertFalse(grant.debugDescription.contains(secret))

        let validated = try grant.validated(allowedHosts: ["relay.example.test"])
        XCTAssertEqual(validated.url.absoluteString, "wss://relay.example.test/v1/client")
        XCTAssertFalse(validated.description.contains(secret))

        // Unpinned host fails closed (B6)
        XCTAssertThrowsError(try grant.validated(allowedHosts: ["other.example.test"])) { error in
            XCTAssertEqual(error as? HaruGrantValidationError, .unpinnedHost)
        }

        // Insecure scheme or query string fails closed
        let insecure = HaruConnectGrant(
            webSocketUrl: "ws://relay.example.test/v1/client?token=leak",
            protocol: "laa-haru.v1", token: token, rotated: true, kicked: false,
            expiresAt: "2027-01-01T00:00:00Z", expiresInMs: 60_000,
            connectExpiresAt: nil, connectExpiresInMs: nil,
            model: "haru-4b", gpu: "L4", voiceLang: "ja", relayRegion: "apac",
            framing: ["pcm16-binary-v1"], audioInputRate: 16_000, audioOutputRate: 24_000,
            nonConfidentialOnly: true, recordingDisabled: true, voiceSlot: nil, voiceSlots: nil
        )
        XCTAssertThrowsError(try insecure.validated(allowedHosts: [])) { error in
            XCTAssertEqual(error as? HaruGrantValidationError, .invalidURL)
        }
    }

    // MARK: - Burst Gate & Barge-in

    func testBurstGatePreRollsSpeechClosesOnSilenceAndSuppressesCleanly() {
        var gate = HaruSpeechBurstGate(subWindowSamples: 480, speechRMSThreshold: 0.008, preRollWindows: 2, silenceHangWindows: 3)
        let silence = Data(repeating: 0, count: 960)
        var loud = Data(capacity: 960)
        for _ in 0..<480 {
            let sample = Int16(8_000).littleEndian
            withUnsafeBytes(of: sample) { loud.append(contentsOf: $0) }
        }

        // Silence stays idle
        XCTAssertTrue(gate.ingest(silence).isEmpty)
        XCTAssertTrue(gate.ingest(silence).isEmpty)
        XCTAssertFalse(gate.isSpeaking)

        // Voiced frame flushes 2 pre-roll windows + voiced window
        let opened = gate.ingest(loud)
        XCTAssertTrue(gate.isSpeaking)
        if case .audio(let pcm, let rate)? = opened.first {
            XCTAssertEqual(pcm.count, 960 * 3)
            XCTAssertEqual(rate, 24_000)
        } else {
            XCTFail("Expected pre-rolled audio burst")
        }

        // 3 quiet windows close the burst with .turnComplete
        _ = gate.ingest(silence)
        _ = gate.ingest(silence)
        let closed = gate.ingest(silence)
        XCTAssertTrue(closed.contains(.turnComplete))
        XCTAssertFalse(gate.isSpeaking)

        // Barge-in suppression drops voiced audio until hang silence emits .turnComplete
        _ = gate.ingest(loud)
        XCTAssertTrue(gate.beginSuppression())
        XCTAssertTrue(gate.isSuppressed)
        XCTAssertTrue(gate.ingest(loud).isEmpty)
        XCTAssertTrue(gate.ingest(silence).isEmpty)
        XCTAssertTrue(gate.ingest(silence).isEmpty)
        XCTAssertEqual(gate.ingest(silence), [.turnComplete])
        XCTAssertFalse(gate.isSuppressed)
    }

    // MARK: - HaruLiveSession State Machine & Talos Guardrails

    func testSessionHandshakeAudioNonConfidentialFilterBargeInAndPurge() async throws {
        let provider = FakeHaruGrantProvider()
        let socket = FakeHaruSocket()
        let session = HaruLiveSession(
            grantProvider: provider,
            allowedRelayHosts: { ["relay.example.test"] },
            voiceSlot: "laa-monet",
            makeSocket: { _, _ in socket },
            uplinkInterval: .milliseconds(10)
        )

        var events: [GeminiLiveProtocol.ServerEvent] = []
        session.onEvent = { events.append($0) }

        socket.pushIncoming(Data([HaruLiveProtocol.kindHandshake]))
        let validAck = Data([HaruLiveProtocol.kindSetup])
            + Data("{\"type\":\"setup_ack\",\"ok\":true,\"requested_slot\":\"monet\",\"voice_slot\":\"monet\",\"mode\":\"custom_slot\"}".utf8)
        socket.pushIncoming(validAck)
        session.start()

        try await waitUntil { session.isReady }
        XCTAssertEqual(events.first, .setupComplete)
        XCTAssertEqual(socket.sentFrames.first?.first, HaruLiveProtocol.kindSetup)
        let setupJson = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(socket.sentFrames[0].dropFirst())) as? [String: Any])
        XCTAssertEqual(setupJson["strict"] as? Bool, true)
        XCTAssertEqual(setupJson["voice_slot"] as? String, "monet")
        XCTAssertEqual(provider.requests.first?.strict, true)
        XCTAssertEqual(session.activeVoiceSlot, "monet")
        XCTAssertEqual(session.activeVoiceMode, "custom_slot")

        // Talos guardrail: non-audio frames are dropped and never sent over WS
        var failedCount = 0
        session.send(.textTurn("secret brain note"), onSent: { XCTFail("must not send text") }, onFailure: { failedCount += 1 })
        session.send(.contextNote("chat history"), onSent: { XCTFail("must not send context") }, onFailure: { failedCount += 1 })
        session.send(.toolResponse(id: "1", name: "t", result: [:], scheduling: nil), onSent: { XCTFail("must not send tools") }, onFailure: { failedCount += 1 })
        XCTAssertEqual(session.droppedNonAudioCount, 3)
        XCTAssertEqual(failedCount, 3)

        // Uplink PCM16 is framed with 0x11
        session.send(.audio(Data(repeating: 0x11, count: HaruLiveProtocol.uplinkChunkBytes)))
        try await waitUntil { socket.sentFrames.count >= 2 }
        XCTAssertEqual(socket.sentFrames[1].first, HaruLiveProtocol.kindPCMIn)

        // Idle cancelResponse emits .turnComplete asynchronously (B12)
        let beforeCancelCount = events.count
        session.cancelResponse()
        XCTAssertEqual(events.count, beforeCancelCount, "Must not emit synchronously inside interruptSpeaking")
        try await waitUntil { events.contains(.turnComplete) }

        // Stop closes socket and triggers client-only disconnect
        session.stop()
        XCTAssertTrue(socket.closed)
        try await waitUntil { provider.disconnectCount == 1 }
    }

    func testStopPurgesPartialUplinkAfterPacerAdvancesDataStartIndex() async throws {
        let provider = FakeHaruGrantProvider()
        let socket = FakeHaruSocket()
        let session = HaruLiveSession(
            grantProvider: provider,
            allowedRelayHosts: { ["relay.example.test"] },
            makeSocket: { _, _ in socket },
            uplinkInterval: .milliseconds(5)
        )
        socket.pushIncoming(Data([HaruLiveProtocol.kindHandshake]))
        session.start()
        try await waitUntil { session.isReady }
        // A complete frame followed by unpaced PCM leaves a non-zero startIndex.
        let size = HaruLiveProtocol.uplinkChunkBytes
        session.send(.audio(Data(repeating: 0x11, count: size + 64)), onSent: nil, onFailure: { XCTFail("uplink rejected") })
        try await waitUntil { socket.sentFrames.count >= 2 }
        XCTAssertEqual(socket.sentFrames[1].count, size + 1)
        session.stop()
        XCTAssertEqual(session.state, .stopped)
        XCTAssertTrue(socket.closed)
        XCTAssertEqual(socket.sentFrames.count, 2)
        try await waitUntil { provider.disconnectCount == 1 }
    }

    func testSessionRetriesOnceOn401AndRecoversOnceOnMidCallDrop() async throws {
        let provider = FakeHaruGrantProvider()
        var sockets: [FakeHaruSocket] = []
        let session = HaruLiveSession(
            grantProvider: provider,
            allowedRelayHosts: { ["relay.example.test"] },
            makeSocket: { _, _ in
                let s = FakeHaruSocket()
                sockets.append(s)
                if sockets.count == 1 {
                    s.failIncoming(URLError(.userAuthenticationRequired), close: GeminiLiveServerClose(code: 401, reason: "", isHTTPStatus: true))
                } else {
                    s.pushIncoming(Data([HaruLiveProtocol.kindHandshake]))
                }
                return s
            },
            uplinkInterval: .milliseconds(20)
        )

        var replaced = 0
        session.onConnectionReplaced = { replaced += 1 }
        session.start()

        try await waitUntil { session.isReady && sockets.count == 2 }
        XCTAssertEqual(provider.requests.count, 2)
        XCTAssertEqual(provider.requests[1].takeover, false)

        // Mid-call transient drop triggers single recovery with takeover=true
        sockets[1].failIncoming(URLError(.networkConnectionLost), close: nil)
        try await waitUntil { replaced == 1 && session.isReady && sockets.count == 3 }
        XCTAssertEqual(provider.requests[2].takeover, true)

        // Second mid-call drop fails cleanly without infinite loop
        var fatal: HaruFailureKind?
        session.onFatalFailure = { fatal = $0 }
        sockets[2].failIncoming(URLError(.networkConnectionLost), close: nil)
        try await waitUntil { fatal == .connectionLost }
    }

    // MARK: - Routing, Opt-in Gate & Automatic Fallback

    func testHaruOptInAndWatchExclusionAndOneShotFallbackPlan() async throws {
        let suite = "LAAHaruOptInTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let optIn = LAAHaruOptInStore(defaults: defaults)
        XCTAssertFalse(optIn.effectiveEnabled(promoted: false), "Default OFF before promotion")
        XCTAssertTrue(optIn.effectiveEnabled(promoted: true), "Auto ON once promoted")
        optIn.setExplicitChoice(false)
        XCTAssertFalse(optIn.effectiveEnabled(promoted: true), "Explicit OFF overrides promotion")
        optIn.setExplicitChoice(true)
        XCTAssertTrue(optIn.effectiveEnabled(promoted: false), "Explicit ON allows verification before promotion")

        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [d = harness.defaults, s = harness.defaultsSuiteName] in
            d.removePersistentDomain(forName: s)
        }
        let app = harness.appState
        app.laaHaruOptInStore = optIn

        let haruConfig = LAAStaffCallEngineConfig(
            order: [.haruLive, .localLive],
            engines: [
                LAAStaffCallEngineName.haruLive.rawValue: .init(enabled: true, promoted: false, relayHosts: ["relay.example.test"]),
                LAAStaffCallEngineName.localLive.rawValue: .init(enabled: true),
            ]
        )
        LAAStaffCallEngineStore.shared.read = { haruConfig }

        // Phone surface routes to Haru with local_live fallback when opted in
        let phoneRoute = await app.laaStaffCallRoute(profile: "laa-monet", surface: .phone)
        XCTAssertEqual(phoneRoute, .haru(fallback: .localLive))

        // Watch surface NEVER routes to Haru
        let watchRoute = await app.laaStaffCallRoute(profile: "laa-monet", surface: .watch)
        XCTAssertEqual(watchRoute, .engine(.localLive))

        // Stale cache (refresh failure) NEVER routes to Haru
        LAAStaffCallEngineStore.shared.read = { throw URLError(.timedOut) }
        let offlineRoute = await app.laaStaffCallRoute(profile: "laa-monet", surface: .phone)
        XCTAssertEqual(offlineRoute, .engine(.localLive))

        // Plan preserves ID on one-shot fallback and refuses second fallback
        let haruPlan = try XCTUnwrap(LAAEmployeeCallPlan.make(profile: "laa-monet", route: .haru(fallback: .localLive), savedVoice: nil))
        XCTAssertTrue(haruPlan.isHaru)
        XCTAssertEqual(haruPlan.voiceSlot, "monet")
        let fbPlan = try XCTUnwrap(haruPlan.fallingBackFromHaru(savedVoice: nil))
        XCTAssertEqual(fbPlan.id, haruPlan.id)
        XCTAssertFalse(fbPlan.isHaru)
        XCTAssertEqual(fbPlan.activeVoiceEngine, .localLive)
        XCTAssertTrue(fbPlan.fellBackFromHaru)
        XCTAssertNil(fbPlan.fallingBackFromHaru(savedVoice: nil))
    }

    func testHaruFailureTriggersAutomaticFallbackWithoutRecordingOrDroppingCall() async throws {
        let suite = "LAAHaruFallbackAppTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [d = harness.defaults, s = harness.defaultsSuiteName] in
            d.removePersistentDomain(forName: s)
        }
        let app = harness.appState
        let optIn = LAAHaruOptInStore(defaults: defaults)
        optIn.setExplicitChoice(true)
        app.laaHaruOptInStore = optIn
        app.isConnected = true
        app.localLiveClient = LocalLiveClient(
            request: { _, _, _, _ in ["ok": true, "available": false, "reason": "test offline"] },
            mintTicket: { throw DashboardTicketBridgeError.notReady },
            socketRequest: { _, _ in throw DashboardTicketBridgeError.notReady }
        )

        let haruPlan = try XCTUnwrap(LAAEmployeeCallPlan.make(profile: "laa-monet", route: .haru(fallback: .localLive), savedVoice: nil))
        app.laaStaffCallPlan = haruPlan
        app.laaHaruCallShown = true
        XCTAssertNil(app.voiceCallRecorderSessionIDForTesting, "Haru must never start voice recording")

        // Trigger synchronous fallback
        app.laaHaruCallFailed(.unavailable)

        XCTAssertFalse(app.laaHaruCallShown)
        XCTAssertTrue(app.showLocalLiveSheet, "Fallback must open local_live")
        XCTAssertEqual(app.laaStaffCallPlan?.id, haruPlan.id, "Plan ID preserved across fallback")
        XCTAssertEqual(app.laaStaffCallPlan?.activeVoiceEngine, .localLive)
        XCTAssertEqual(app.laaHaruFallbackNotice, LAAHaruCopy.fallbackBanner)
        XCTAssertTrue(optIn.isCoolingDown, "Failure activates cooldown")
        XCTAssertTrue(app.isVoiceCallScreenPresented)

        app.endLiveVoiceCall()
        app.clearLAACallHandoff()
    }

    // MARK: - Strict Staff Voice Slot, Excluded Staff, Auto-Start One-Shot & Promoted Copy

    func testStrictStaffVoiceRejectsBridge503SetupAckErrorAndSlotOrModeMismatch() async throws {
        // 1) Bridge 503 haru_voice_slot_unavailable triggers .voiceSlotUnavailable without opening a socket
        let provider503 = FakeHaruGrantProvider()
        provider503.grants = [.failure(LAABridgeHTTPError(
            status: 503,
            code: "haru_voice_slot_unavailable",
            message: "unavailable",
            retryable: false,
            details: nil,
            requestId: nil,
            currentETag: nil
        ))]
        var socketOpened = false
        let session503 = HaruLiveSession(
            grantProvider: provider503,
            allowedRelayHosts: { ["relay.example.test"] },
            voiceSlot: "laa-cto",
            makeSocket: { _, _ in
                socketOpened = true
                return FakeHaruSocket()
            }
        )
        var fatal503: HaruFailureKind?
        session503.onFatalFailure = { fatal503 = $0 }
        session503.start()
        try await waitUntil { fatal503 == .voiceSlotUnavailable }
        XCTAssertFalse(socketOpened)
        XCTAssertFalse(session503.isReady)
        XCTAssertEqual(provider503.requests.first?.strict, true)

        // 2) setup_ack error from VM rejects strict staff call
        let errSocket = FakeHaruSocket()
        errSocket.pushIncoming(Data([HaruLiveProtocol.kindSetup])
            + Data("{\"type\":\"setup_ack\",\"ok\":false,\"error\":\"voice_slot_unavailable\",\"requested_slot\":\"cto\",\"voice_slot\":null,\"mode\":\"error\"}".utf8))
        let errSession = HaruLiveSession(
            grantProvider: FakeHaruGrantProvider(),
            allowedRelayHosts: { ["relay.example.test"] },
            voiceSlot: "laa-cto",
            makeSocket: { _, _ in errSocket }
        )
        var fatalErr: HaruFailureKind?
        errSession.onFatalFailure = { fatalErr = $0 }
        errSession.start()
        try await waitUntil { fatalErr == .voiceSlotUnavailable }
        XCTAssertFalse(errSession.isReady)
        XCTAssertTrue(errSocket.closed)

        // 3) setup_ack with wrong slot (default synthetic fallback) rejects strict staff call
        let wrongSlotSocket = FakeHaruSocket()
        wrongSlotSocket.pushIncoming(Data([HaruLiveProtocol.kindSetup])
            + Data("{\"type\":\"setup_ack\",\"ok\":true,\"requested_slot\":\"cto\",\"voice_slot\":\"default\",\"mode\":\"synthetic\"}".utf8))
        let wrongSlotSession = HaruLiveSession(
            grantProvider: FakeHaruGrantProvider(),
            allowedRelayHosts: { ["relay.example.test"] },
            voiceSlot: "laa-cto",
            makeSocket: { _, _ in wrongSlotSocket }
        )
        var fatalWrongSlot: HaruFailureKind?
        wrongSlotSession.onFatalFailure = { fatalWrongSlot = $0 }
        wrongSlotSession.start()
        try await waitUntil { fatalWrongSlot == .voiceSlotUnavailable }
        XCTAssertFalse(wrongSlotSession.isReady)
        XCTAssertNil(wrongSlotSession.activeVoiceSlot)

        // 4) setup_ack with matching slot name but synthetic mode rejects strict staff call
        let wrongModeSocket = FakeHaruSocket()
        wrongModeSocket.pushIncoming(Data([HaruLiveProtocol.kindSetup])
            + Data("{\"type\":\"setup_ack\",\"ok\":true,\"requested_slot\":\"cto\",\"voice_slot\":\"cto\",\"mode\":\"synthetic\"}".utf8))
        let wrongModeSession = HaruLiveSession(
            grantProvider: FakeHaruGrantProvider(),
            allowedRelayHosts: { ["relay.example.test"] },
            voiceSlot: "laa-cto",
            makeSocket: { _, _ in wrongModeSocket }
        )
        var fatalWrongMode: HaruFailureKind?
        wrongModeSession.onFatalFailure = { fatalWrongMode = $0 }
        wrongModeSession.start()
        try await waitUntil { fatalWrongMode == .voiceSlotUnavailable }
        XCTAssertFalse(wrongModeSession.isReady)

        // 5) AppState falls back once with dedicated voice-slot banner
        let suite = "LAAHaruStrictFallbackTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [d = harness.defaults, s = harness.defaultsSuiteName] in
            d.removePersistentDomain(forName: s)
        }
        let app = harness.appState
        let optIn = LAAHaruOptInStore(defaults: defaults)
        optIn.setExplicitChoice(true)
        app.laaHaruOptInStore = optIn
        app.isConnected = true
        app.localLiveClient = LocalLiveClient(
            request: { _, _, _, _ in ["ok": true, "available": false, "reason": "test offline"] },
            mintTicket: { throw DashboardTicketBridgeError.notReady },
            socketRequest: { _, _ in throw DashboardTicketBridgeError.notReady }
        )
        let plan = try XCTUnwrap(LAAEmployeeCallPlan.make(profile: "laa-cto", route: .haru(fallback: .localLive), savedVoice: nil))
        app.laaStaffCallPlan = plan
        app.laaHaruCallShown = true
        app.laaHaruCallFailed(.voiceSlotUnavailable)
        XCTAssertFalse(app.laaHaruCallShown)
        XCTAssertTrue(app.showLocalLiveSheet)
        XCTAssertEqual(app.laaStaffCallPlan?.activeVoiceEngine, .localLive)
        XCTAssertEqual(app.laaHaruFallbackNotice, LAAHaruCopy.voiceSlotUnavailableBanner)
        app.endLiveVoiceCall()
        app.clearLAACallHandoff()
    }

    func testExcludedStaffSkipsHaruAndDoesNotAutoStart() async throws {
        let suite = "LAAHaruExcludedStaffTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [d = harness.defaults, s = harness.defaultsSuiteName] in
            d.removePersistentDomain(forName: s)
        }
        let app = harness.appState
        let optIn = LAAHaruOptInStore(defaults: defaults)
        app.laaHaruOptInStore = optIn
        let provider = FakeHaruGrantProvider()
        app.laaHaruGrantProvider = provider

        // Live Haru skips excludedStaff ("cfo") while routing non-excluded staff ("monet") to Haru
        LAAStaffCallEngineStore.shared.read = {
            LAAStaffCallEngineConfig(
                order: [.haruLive, .localLive],
                engines: [
                    LAAStaffCallEngineName.haruLive.rawValue: .init(
                        enabled: true,
                        promoted: true,
                        autoStart: true,
                        excludedStaff: ["cfo", "laa-argus"],
                        requireStaffVoice: true,
                        relayHosts: ["relay.example.test"]
                    ),
                    LAAStaffCallEngineName.localLive.rawValue: .init(enabled: true),
                ]
            )
        }
        let excludedRoute = await app.laaStaffCallRoute(profile: "laa-cfo", surface: .phone)
        XCTAssertEqual(excludedRoute, .engine(.localLive))
        let excludedArgus = await app.laaStaffCallRoute(profile: "laa-argus", surface: .phone)
        XCTAssertEqual(excludedArgus, .engine(.localLive))
        let includedRoute = await app.laaStaffCallRoute(profile: "laa-monet", surface: .phone)
        XCTAssertEqual(includedRoute, .haru(fallback: .localLive))

        // Stopped Haru + autoStart still never triggers start for an excluded staff member
        LAAStaffCallEngineStore.shared.read = {
            LAAStaffCallEngineConfig(
                order: [.haruLive, .localLive],
                engines: [
                    LAAStaffCallEngineName.haruLive.rawValue: .init(
                        enabled: false,
                        code: "runtime_unavailable",
                        promoted: true,
                        autoStart: true,
                        excludedStaff: ["cfo"],
                        requireStaffVoice: true,
                        runtimeState: "stopped"
                    ),
                    LAAStaffCallEngineName.localLive.rawValue: .init(enabled: true),
                ]
            )
        }
        let stoppedExcluded = await app.laaStaffCallRoute(profile: "laa-cfo", surface: .phone)
        XCTAssertEqual(stoppedExcluded, .engine(.localLive))
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(provider.startCount, 0)
    }

    func testAutoStartRequestsStartOnceOnFallbackAndRespectsCooldown() async throws {
        let suite = "LAAHaruAutoStartTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [d = harness.defaults, s = harness.defaultsSuiteName] in
            d.removePersistentDomain(forName: s)
        }
        let app = harness.appState
        let optIn = LAAHaruOptInStore(defaults: defaults)
        app.laaHaruOptInStore = optIn
        let provider = FakeHaruGrantProvider()
        app.laaHaruGrantProvider = provider

        let stoppedAutoStart = LAAStaffCallEngineConfig(
            order: [.haruLive, .localLive],
            engines: [
                LAAStaffCallEngineName.haruLive.rawValue: .init(
                    enabled: false,
                    code: "runtime_unavailable",
                    promoted: true,
                    autoStart: true,
                    excludedStaff: [],
                    requireStaffVoice: true,
                    runtimeState: "stopped"
                ),
                LAAStaffCallEngineName.localLive.rawValue: .init(enabled: true),
            ]
        )
        LAAStaffCallEngineStore.shared.read = { stoppedAutoStart }

        // First call places on fallback engine and requests start once
        let firstRoute = await app.laaStaffCallRoute(profile: "laa-monet", surface: .phone)
        XCTAssertEqual(firstRoute, .engine(.localLive))
        try await waitUntil { provider.startCount == 1 }
        XCTAssertTrue(optIn.isAutoStartCoolingDown)
        XCTAssertFalse(optIn.isCoolingDown, "Auto-start cooldown must not block connecting once Haru becomes ready")

        // Second rapid call while still stopped stays on fallback and does NOT send a duplicate start
        let secondRoute = await app.laaStaffCallRoute(profile: "laa-cto", surface: .phone)
        XCTAssertEqual(secondRoute, .engine(.localLive))
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(provider.startCount, 1)

        // Once Haru becomes ready, the next call routes to Haru even during autoStart cooldown
        LAAStaffCallEngineStore.shared.read = {
            LAAStaffCallEngineConfig(
                order: [.haruLive, .localLive],
                engines: [
                    LAAStaffCallEngineName.haruLive.rawValue: .init(
                        enabled: true,
                        promoted: true,
                        autoStart: true,
                        excludedStaff: [],
                        requireStaffVoice: true,
                        runtimeState: "ready"
                    ),
                    LAAStaffCallEngineName.localLive.rawValue: .init(enabled: true),
                ]
            )
        }
        let readyRoute = await app.laaStaffCallRoute(profile: "laa-monet", surface: .phone)
        XCTAssertEqual(readyRoute, .haru(fallback: .localLive))

        // Failure cooldown blocks autoStart when stopped again
        optIn.clearCooldown()
        optIn.recordFailureCooldown()
        LAAStaffCallEngineStore.shared.read = { stoppedAutoStart }
        let cooledRoute = await app.laaStaffCallRoute(profile: "laa-monet", surface: .phone)
        XCTAssertEqual(cooledRoute, .engine(.localLive))
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(provider.startCount, 1)

        // autoStart == false never requests start
        optIn.clearCooldown()
        LAAStaffCallEngineStore.shared.read = {
            LAAStaffCallEngineConfig(
                order: [.haruLive, .localLive],
                engines: [
                    LAAStaffCallEngineName.haruLive.rawValue: .init(
                        enabled: false,
                        code: "runtime_unavailable",
                        promoted: true,
                        autoStart: false,
                        runtimeState: "stopped"
                    ),
                    LAAStaffCallEngineName.localLive.rawValue: .init(enabled: true),
                ]
            )
        }
        let manualRoute = await app.laaStaffCallRoute(profile: "laa-monet", surface: .phone)
        XCTAssertEqual(manualRoute, .engine(.localLive))
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(provider.startCount, 1)
    }

    func testPromotedCopyDropsVerificationWordingKeepsNoticeAndSettingsStatesAndCounts() {
        // Non-promoted keeps verification wording
        XCTAssertTrue(LAAHaruCopy.settingsTitle(promoted: false).contains("検証用"))
        XCTAssertTrue(LAAHaruCopy.activeBanner(promoted: false).contains("検証用"))
        XCTAssertTrue(LAAHaruCopy.noticeTitle(promoted: false).contains("検証用"))

        // Promoted drops verification-only wording while keeping non-confidential / no-recording notice
        XCTAssertFalse(LAAHaruCopy.settingsTitle(promoted: true).contains("検証用"))
        XCTAssertFalse(LAAHaruCopy.settingsSubtitle(promoted: true).contains("検証用"))
        XCTAssertFalse(LAAHaruCopy.activeBanner(promoted: true).contains("検証用"))
        XCTAssertFalse(LAAHaruCopy.noticeTitle(promoted: true).contains("検証用"))
        XCTAssertFalse(LAAHaruCopy.noticeBody(promoted: true).contains("検証用"))

        XCTAssertTrue(LAAHaruCopy.settingsSubtitle(promoted: true).contains("機密NG・記録なし"))
        XCTAssertTrue(LAAHaruCopy.activeBanner(promoted: true).contains("機密NG・記録なし"))
        XCTAssertTrue(LAAHaruCopy.noticeBody(promoted: true).contains("機密情報"))
        XCTAssertTrue(LAAHaruCopy.noticeBody(promoted: true).contains("保存されず"))
        // Brand-copy layer compliance: uses Doc / AI社員, never upstream or internal vault names
        XCTAssertTrue(LAAHaruCopy.noticeBody(promoted: true).contains("Doc"))
        XCTAssertFalse(LAAHaruCopy.noticeBody(promoted: true).contains("Brain"))
        XCTAssertFalse(LAAHaruCopy.noticeBody(promoted: false).contains("Brain"))

        // Voice slot readiness count (e.g. 11/11 including monet-uncensored and reviewer, or 10/10 for legacy 10-slot lists)
        let staffIds = ["monet", "monet-uncensored", "argus", "cfo", "cio", "cos", "cso", "cto", "researcher", "design", "reviewer"]
        let allEleven: [HaruVoiceSlotInfo] = [
            HaruVoiceSlotInfo(staff: "default", mode: "synthetic", ready: true, durationSec: nil, nonConfidentialAck: true, updatedAtUtc: nil)
        ] + staffIds.map {
            HaruVoiceSlotInfo(staff: $0, mode: "custom_slot", ready: true, durationSec: 15.0, nonConfidentialAck: true, updatedAtUtc: nil)
        }
        XCTAssertEqual(LAAHaruCopy.voiceSlotReadinessSummary(slots: allEleven), "11/11")
        let legacyTen: [HaruVoiceSlotInfo] = allEleven.filter { $0.staff != "monet-uncensored" }
        XCTAssertEqual(LAAHaruCopy.voiceSlotReadinessSummary(slots: legacyTen), "10/10")
        let oneReady: [HaruVoiceSlotInfo] = staffIds.enumerated().map { idx, id in
            HaruVoiceSlotInfo(staff: id, mode: idx == 0 ? "custom_slot" : "synthetic", ready: true, durationSec: nil, nonConfidentialAck: true, updatedAtUtc: nil)
        }
        XCTAssertEqual(LAAHaruCopy.voiceSlotReadinessSummary(slots: oneReady), "1/11")
        XCTAssertEqual(LAAHaruCopy.voiceSlotReadinessSummary(slots: nil), "0/13")
        XCTAssertEqual(HaruLiveProtocol.normalizedVoiceSlot("laa-monet-uncensored"), "monet-uncensored")
        XCTAssertEqual(HaruLiveProtocol.normalizedVoiceSlot("laa-reviewer"), "reviewer")

        // Settings states: starting, ready, stopped, cuCap
        let stoppedState = LAAHaruSettingsState.resolve(
            status: HaruRuntimeStatus(available: false, enabled: true, state: "stopped"),
            loading: false, startingRequest: false, cuCapReached: false
        )
        XCTAssertEqual(stoppedState, .stopped)
        XCTAssertTrue(stoppedState.canStart)
        XCTAssertFalse(stoppedState.canStop)

        let startingState = LAAHaruSettingsState.resolve(
            status: HaruRuntimeStatus(available: false, enabled: true, state: "starting"),
            loading: false, startingRequest: false, cuCapReached: false
        )
        XCTAssertEqual(startingState, .starting)
        XCTAssertFalse(startingState.canStart)
        XCTAssertTrue(startingState.canStop)

        let readyState = LAAHaruSettingsState.resolve(
            status: HaruRuntimeStatus(available: true, enabled: true, state: "ready", originConnected: true),
            loading: false, startingRequest: false, cuCapReached: false
        )
        XCTAssertEqual(readyState, .ready)
        XCTAssertFalse(readyState.canStart)
        XCTAssertTrue(readyState.canStop)

        let cuCapState = LAAHaruSettingsState.resolve(
            status: HaruRuntimeStatus(available: false, enabled: true, cuCapReached: true, state: "cu_cap", reason: "haru_cu_cap"),
            loading: false, startingRequest: false, cuCapReached: false
        )
        XCTAssertEqual(cuCapState, .cuCap)
        XCTAssertEqual(cuCapState.label, LAAHaruCopy.statusCuCap)
        XCTAssertTrue(cuCapState.canStart)
        XCTAssertFalse(cuCapState.canStop)
    }

    func testInitialDeadlineIncludesStalledGrantBeforeSocketCreation() async throws {
        let provider = FakeHaruGrantProvider()
        provider.grantDelay = .seconds(60)
        let session = HaruLiveSession(grantProvider: provider, makeSocket: { _, _ in
            XCTFail("A timed-out grant cannot open a socket")
            return FakeHaruSocket()
        }, handshakeTimeout: .milliseconds(50), grantAllowance: .milliseconds(20))
        var failures: [HaruFailureKind] = []
        session.onFatalFailure = { failures.append($0) }
        session.start()
        try await waitUntil { !failures.isEmpty }
        await Task.yield()
        XCTAssertEqual(failures, [.handshakeTimeout])
        XCTAssertEqual(provider.requests.count, 1)
        XCTAssertEqual(provider.disconnectCount, 0)
        session.stop()
    }

    func testHaruSessionDefaultsHandshakeTimeoutTo15SecondsAndFailsOnHandshakeTimeout() async throws {
        let defaultSession = HaruLiveSession(grantProvider: FakeHaruGrantProvider())
        XCTAssertEqual(defaultSession.handshakeTimeout, .seconds(15))
        XCTAssertEqual(defaultSession.initialConnectBudget, .seconds(20))

        let stalledSocket = FakeHaruSocket()
        let shortSession = HaruLiveSession(
            grantProvider: FakeHaruGrantProvider(),
            allowedRelayHosts: { ["relay.example.test"] },
            voiceSlot: "laa-monet",
            makeSocket: { _, _ in stalledSocket },
            handshakeTimeout: .milliseconds(120)
        )
        var fatal: HaruFailureKind?
        shortSession.onFatalFailure = { fatal = $0 }
        shortSession.start()
        try await waitUntil { fatal == .handshakeTimeout }
        XCTAssertTrue(stalledSocket.closed)
    }

    func testDelayedStaleGrantAfterReplacementStartDoesNotRevokeNewGrant() async throws {
        let provider = FakeHaruGrantProvider()
        provider.grantDelay = .milliseconds(160)
        let session = HaruLiveSession(
            grantProvider: provider,
            allowedRelayHosts: { ["relay.example.test"] },
            makeSocket: { _, _ in FakeHaruSocket() },
            handshakeTimeout: .milliseconds(40),
            grantAllowance: .milliseconds(10)
        )
        var failures: [HaruFailureKind] = []
        session.onFatalFailure = { failures.append($0) }
        session.start()
        try await waitUntil { failures == [.handshakeTimeout] }
        session.stop()
        // Replacement call starts before the first call's slow grant request finishes.
        provider.grantDelay = .seconds(5)
        session.start()
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertEqual(provider.disconnectCount, 0)
        session.stop()
    }

    func testUncooperativeLateGrantAcrossTwoSessionInstancesDoesNotRevokeReplacement() async throws {
        let providerA = FakeHaruGrantProvider()
        providerA.useUncooperativeGrantOnce = true
        let scope = "two-instance-\(UUID().uuidString)"
        let sessionA = HaruLiveSession(
            grantProvider: providerA,
            allowedRelayHosts: { ["relay.example.test"] },
            connectScopeKey: scope,
            makeSocket: { _, _ in FakeHaruSocket() },
            handshakeTimeout: .milliseconds(35),
            grantAllowance: .milliseconds(10)
        )
        var failuresA: [HaruFailureKind] = []
        sessionA.onFatalFailure = { failuresA.append($0) }
        sessionA.start()
        try await waitUntil { failuresA == [.handshakeTimeout] }
        sessionA.stop()

        let providerB = FakeHaruGrantProvider()
        let socketB = FakeHaruSocket()
        let setupAckB = Data([HaruLiveProtocol.kindSetup]) + Data(try JSONSerialization.data(withJSONObject: [
            "type": "setup_ack",
            "ok": true,
            "requested_slot": "default",
            "voice_slot": "default",
            "mode": "synthetic",
        ]))
        socketB.pushIncoming(setupAckB)
        let sessionB = HaruLiveSession(
            grantProvider: providerB,
            allowedRelayHosts: { ["relay.example.test"] },
            connectScopeKey: scope,
            makeSocket: { _, _ in socketB }
        )
        sessionB.start()
        try await waitUntil { sessionB.state == .ready }

        // Force provider A's cancellation-ignoring grant to resolve AFTER session B is ready.
        providerA.ignoreCancellationGrantContinuation?.resume(returning: FakeHaruGrantProvider.sampleGrant(
            token: String(repeating: "c", count: 32) + "." + String(repeating: "D", count: 43),
            voiceSlot: "default",
            strict: false
        ))
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(providerA.disconnectCount, 0)
        XCTAssertEqual(providerB.disconnectCount, 0)
        XCTAssertEqual(sessionB.state, .ready)
        sessionB.stop()
    }

    func testHandshakeFailureCleanupPassesIssuedTokenAndDoesNotRevokeReplacement() async throws {
        let tokenA = String(repeating: "e", count: 32) + "." + String(repeating: "F", count: 43)
        let providerA = FakeHaruGrantProvider()
        providerA.grants = [.success(FakeHaruGrantProvider.sampleGrant(token: tokenA, voiceSlot: "default", strict: false))]
        let scope = "fail-scope-\(UUID().uuidString)"
        let socketA = FakeHaruSocket()
        let sessionA = HaruLiveSession(
            grantProvider: providerA,
            allowedRelayHosts: { ["relay.example.test"] },
            connectScopeKey: scope,
            makeSocket: { _, _ in socketA },
            handshakeTimeout: .milliseconds(50),
            grantAllowance: .milliseconds(10)
        )
        var failuresA: [HaruFailureKind] = []
        sessionA.onFatalFailure = { failuresA.append($0) }
        sessionA.start()
        try await waitUntil { failuresA == [.handshakeTimeout] }
        try await waitUntil { providerA.disconnectCount == 1 }
        XCTAssertEqual(providerA.disconnectTokens, [tokenA])
        sessionA.stop()

        // If replacement session B already claimed the scope before A fails, A does not even issue disconnect.
        let providerA2 = FakeHaruGrantProvider()
        providerA2.grants = [.success(FakeHaruGrantProvider.sampleGrant(token: tokenA, voiceSlot: "default", strict: false))]
        let sessionA2 = HaruLiveSession(
            grantProvider: providerA2,
            allowedRelayHosts: { ["relay.example.test"] },
            connectScopeKey: scope,
            makeSocket: { _, _ in FakeHaruSocket() },
            handshakeTimeout: .milliseconds(70),
            grantAllowance: .milliseconds(10)
        )
        let providerB = FakeHaruGrantProvider()
        let socketB = FakeHaruSocket()
        let setupAckB = Data([HaruLiveProtocol.kindSetup]) + Data(try JSONSerialization.data(withJSONObject: [
            "type": "setup_ack",
            "ok": true,
            "requested_slot": "default",
            "voice_slot": "default",
            "mode": "synthetic",
        ]))
        socketB.pushIncoming(setupAckB)
        let sessionB = HaruLiveSession(
            grantProvider: providerB,
            allowedRelayHosts: { ["relay.example.test"] },
            connectScopeKey: scope,
            makeSocket: { _, _ in socketB }
        )
        var failuresA2: [HaruFailureKind] = []
        sessionA2.onFatalFailure = { failuresA2.append($0) }
        sessionA2.start()
        try await Task.sleep(for: .milliseconds(25))
        sessionB.start()
        try await waitUntil { sessionB.state == .ready }
        try await waitUntil { failuresA2 == [.handshakeTimeout] }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(providerA2.disconnectCount, 0)
        XCTAssertEqual(providerB.disconnectCount, 0)
        sessionB.stop()
    }

    func testActiveCallRouteSummaryDistinguishesHaruAndLocalLiveStates() {
        let haruFirstLocalFallback = LAAStaffCallEngineConfig(
            order: [.haruLive, .localLive],
            engines: [
                "haru_live": .init(enabled: false, code: "runtime_unavailable", promoted: true, runtimeState: "stopped"),
                "local_live": .init(enabled: true),
            ]
        )
        let haruReadyConfig = LAAStaffCallEngineConfig(
            order: [.haruLive, .localLive],
            engines: [
                "haru_live": .init(enabled: true, promoted: true, runtimeState: "ready"),
                "local_live": .init(enabled: true),
            ]
        )
        let localOnlyConfig = LAAStaffCallEngineConfig(
            order: [.localLive],
            engines: ["local_live": .init(enabled: true)]
        )
        let noneConfig = LAAStaffCallEngineConfig(order: [.localLive], engines: ["local_live": .init(enabled: false)])

        XCTAssertEqual(
            LAAHaruCopy.activeCallRouteSummary(
                config: haruReadyConfig,
                haruStatus: HaruRuntimeStatus(available: true, enabled: true, state: "ready", originConnected: true),
                optedIn: true
            ),
            "Colab HARU（優先稼働中）"
        )
        XCTAssertEqual(
            LAAHaruCopy.activeCallRouteSummary(
                config: haruFirstLocalFallback,
                haruStatus: HaruRuntimeStatus(available: false, enabled: true, state: "stopped"),
                optedIn: true
            ),
            "Local Live（Mac mini・HARU停止中）"
        )
        XCTAssertEqual(
            LAAHaruCopy.activeCallRouteSummary(
                config: haruFirstLocalFallback,
                haruStatus: HaruRuntimeStatus(available: false, enabled: true, state: "starting"),
                optedIn: true
            ),
            "Local Live（Mac mini・HARU起動中）"
        )
        XCTAssertEqual(
            LAAHaruCopy.activeCallRouteSummary(
                config: haruFirstLocalFallback,
                haruStatus: HaruRuntimeStatus(available: false, enabled: true, cuCapReached: true, state: "cu_cap", reason: "haru_cu_cap"),
                optedIn: true
            ),
            "Local Live（Mac mini・HARU CU上限）"
        )
        XCTAssertEqual(
            LAAHaruCopy.activeCallRouteSummary(
                config: haruFirstLocalFallback,
                haruStatus: HaruRuntimeStatus(available: false, enabled: true, state: "stopped"),
                optedIn: false
            ),
            "Local Live（Mac mini・HARUオフ）"
        )
        XCTAssertEqual(
            LAAHaruCopy.activeCallRouteSummary(config: localOnlyConfig, haruStatus: nil, optedIn: false),
            LAAHaruCopy.callRouteLocalLive
        )
        XCTAssertEqual(
            LAAHaruCopy.activeCallRouteSummary(config: noneConfig, haruStatus: nil, optedIn: false),
            "通話の接続先なし"
        )
    }

    func testHaruBackendCopyAndDecodingSupportModalColabAndSafeFallbacks() throws {
        // Explicit backend normalization and route labels
        XCTAssertEqual(LAAHaruCopy.callRouteHaru(backend: "modal"), "Modal HARU")
        XCTAssertEqual(LAAHaruCopy.callRouteHaru(backend: " Modal \n"), "Modal HARU")
        XCTAssertEqual(LAAHaruCopy.callRouteHaru(backend: "colab"), "Colab HARU")
        XCTAssertEqual(LAAHaruCopy.callRouteHaru(backend: "COLAB"), "Colab HARU")
        XCTAssertEqual(LAAHaruCopy.callRouteHaru(backend: nil), "Colab HARU")
        XCTAssertEqual(LAAHaruCopy.callRouteHaru(backend: ""), "Colab HARU")
        XCTAssertEqual(LAAHaruCopy.callRouteHaru(backend: "   "), "Colab HARU")
        XCTAssertEqual(LAAHaruCopy.callRouteHaru(backend: "runpod"), "HARU")

        XCTAssertEqual(LAAHaruCopy.priorityRunningRouteLabel(backend: "modal"), "Modal HARU（優先稼働中）")
        XCTAssertEqual(LAAHaruCopy.priorityRunningRouteLabel(backend: "colab"), "Colab HARU（優先稼働中）")
        XCTAssertEqual(LAAHaruCopy.priorityRunningRouteLabel(backend: nil), "Colab HARU（優先稼働中）")
        XCTAssertEqual(LAAHaruCopy.priorityRunningRouteLabel(backend: "runpod"), "HARU（優先稼働中）")

        // Bridge JSON decoding for /v1/calls/engine and /v1/calls/haru/status
        let modalEngineJSON = Data("""
        {
          "order": ["haru_live", "local_live"],
          "engines": {
            "haru_live": { "enabled": true, "backend": "modal", "promoted": false, "runtimeState": "ready" },
            "local_live": { "enabled": true }
          }
        }
        """.utf8)
        let decodedModalConfig = try JSONDecoder().decode(LAAStaffCallEngineConfig.self, from: modalEngineJSON)
        XCTAssertEqual(decodedModalConfig.haruBackend, "modal")

        let colabEngineJSON = Data("""
        {
          "order": ["haru_live", "local_live"],
          "engines": {
            "haru_live": { "enabled": true, "backend": "colab", "promoted": true, "runtimeState": "ready" },
            "local_live": { "enabled": true }
          }
        }
        """.utf8)
        let decodedColabConfig = try JSONDecoder().decode(LAAStaffCallEngineConfig.self, from: colabEngineJSON)
        XCTAssertEqual(decodedColabConfig.haruBackend, "colab")

        let legacyEngineJSON = Data("""
        {
          "order": ["haru_live", "local_live"],
          "engines": {
            "haru_live": { "enabled": true, "promoted": true, "runtimeState": "ready" },
            "local_live": { "enabled": true }
          }
        }
        """.utf8)
        let decodedLegacyConfig = try JSONDecoder().decode(LAAStaffCallEngineConfig.self, from: legacyEngineJSON)
        XCTAssertNil(decodedLegacyConfig.haruBackend)

        let modalStatusJSON = Data("""
        {
          "available": true,
          "enabled": true,
          "backend": "modal",
          "state": "ready",
          "originConnected": true,
          "clientConnected": false,
          "expiresInMs": 600000,
          "nonConfidentialOnly": true,
          "recordingDisabled": true
        }
        """.utf8)
        let decodedModalStatus = try JSONDecoder().decode(HaruRuntimeStatus.self, from: modalStatusJSON)
        XCTAssertEqual(decodedModalStatus.backend, "modal")

        let legacyStatusJSON = Data("""
        {
          "available": true,
          "enabled": true,
          "state": "ready",
          "originConnected": true,
          "clientConnected": false,
          "expiresInMs": 600000,
          "nonConfidentialOnly": true,
          "recordingDisabled": true
        }
        """.utf8)
        let decodedLegacyStatus = try JSONDecoder().decode(HaruRuntimeStatus.self, from: legacyStatusJSON)
        XCTAssertNil(decodedLegacyStatus.backend)

        // activeCallRouteSummary: Modal, Colab, status-vs-config precedence, unknown, and no-fallback branch
        XCTAssertEqual(
            LAAHaruCopy.activeCallRouteSummary(
                config: decodedModalConfig,
                haruStatus: decodedModalStatus,
                optedIn: true
            ),
            "Modal HARU（優先稼働中）"
        )
        XCTAssertEqual(
            LAAHaruCopy.activeCallRouteSummary(
                config: decodedModalConfig,
                haruStatus: decodedLegacyStatus,
                optedIn: true
            ),
            "Modal HARU（優先稼働中）"
        )
        XCTAssertEqual(
            LAAHaruCopy.activeCallRouteSummary(
                config: decodedModalConfig,
                haruStatus: HaruRuntimeStatus(available: true, enabled: true, backend: "   ", state: "ready", originConnected: true),
                optedIn: true
            ),
            "Modal HARU（優先稼働中）"
        )
        XCTAssertEqual(
            LAAHaruCopy.activeCallRouteSummary(
                config: decodedColabConfig,
                haruStatus: decodedModalStatus,
                optedIn: true
            ),
            "Modal HARU（優先稼働中）"
        )
        XCTAssertEqual(
            LAAHaruCopy.activeCallRouteSummary(
                config: decodedModalConfig,
                haruStatus: HaruRuntimeStatus(available: true, enabled: true, backend: "colab", state: "ready", originConnected: true),
                optedIn: true
            ),
            "Colab HARU（優先稼働中）"
        )
        XCTAssertEqual(
            LAAHaruCopy.activeCallRouteSummary(
                config: decodedLegacyConfig,
                haruStatus: HaruRuntimeStatus(available: true, enabled: true, backend: "custom-gpu", state: "ready", originConnected: true),
                optedIn: true
            ),
            "HARU（優先稼働中）"
        )

        let haruOnlyModalConfig = LAAStaffCallEngineConfig(
            order: [.haruLive],
            engines: ["haru_live": .init(enabled: true, backend: "modal", promoted: true, runtimeState: "ready")]
        )
        let haruOnlyColabConfig = LAAStaffCallEngineConfig(
            order: [.haruLive],
            engines: ["haru_live": .init(enabled: true, backend: "colab", promoted: true, runtimeState: "ready")]
        )
        let haruOnlyUnknownConfig = LAAStaffCallEngineConfig(
            order: [.haruLive],
            engines: ["haru_live": .init(enabled: true, backend: "vertex", promoted: true, runtimeState: "ready")]
        )
        XCTAssertEqual(
            LAAHaruCopy.activeCallRouteSummary(config: haruOnlyModalConfig, haruStatus: nil, optedIn: true),
            "Modal HARU（優先稼働中）"
        )
        XCTAssertEqual(
            LAAHaruCopy.activeCallRouteSummary(config: haruOnlyColabConfig, haruStatus: nil, optedIn: true),
            "Colab HARU（優先稼働中）"
        )
        XCTAssertEqual(
            LAAHaruCopy.activeCallRouteSummary(config: haruOnlyUnknownConfig, haruStatus: nil, optedIn: true),
            "HARU（優先稼働中）"
        )

        // @MainActor LAAHaruCopy.callRouteHaru tracks LAAStaffCallEngineStore.shared.config
        LAAStaffCallEngineStore.shared.adopt(decodedModalConfig)
        XCTAssertEqual(LAAHaruCopy.callRouteHaru, "Modal HARU")
        LAAStaffCallEngineStore.shared.adopt(decodedColabConfig)
        XCTAssertEqual(LAAHaruCopy.callRouteHaru, "Colab HARU")
        LAAStaffCallEngineStore.shared.adopt(decodedLegacyConfig)
        XCTAssertEqual(LAAHaruCopy.callRouteHaru, "Colab HARU")
        LAAStaffCallEngineStore.shared.adopt(haruOnlyUnknownConfig)
        XCTAssertEqual(LAAHaruCopy.callRouteHaru, "HARU")
    }

    private func waitUntil(timeout: Duration = .seconds(2), _ predicate: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTFail("Condition not met within \(timeout)")
    }
}
#endif
