#if LAA_BUILD
import Foundation
import XCTest
@testable import Conduit

@MainActor
private final class FakeHaruGrantProvider: HaruGrantProviding {
    var grants: [Result<HaruConnectGrant, Error>] = []
    var requests: [(rotate: Bool, takeover: Bool, ttlMinutes: Int, voiceSlot: String?)] = []
    var disconnectCount = 0

    static func sampleGrant(
        host: String = "relay.example.test",
        token: String = String(repeating: "a", count: 32) + "." + String(repeating: "B", count: 43),
        expiresInMs: Int = 3_600_000,
        voiceSlot: String? = "monet"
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
            model: "haru-4b",
            gpu: "L4",
            voiceLang: "ja",
            relayRegion: "apac",
            framing: ["opus-binary-v1", "pcm16-binary-v1"],
            audioInputRate: 16_000,
            audioOutputRate: 24_000,
            nonConfidentialOnly: true,
            recordingDisabled: true,
            voiceSlot: voiceSlot,
            voiceSlots: nil
        )
    }

    func requestConnectGrant(rotate: Bool, takeover: Bool, ttlMinutes: Int, voiceSlot: String?) async throws -> HaruConnectGrant {
        requests.append((rotate, takeover, ttlMinutes, voiceSlot))
        if grants.isEmpty { return Self.sampleGrant(voiceSlot: voiceSlot) }
        return try grants.removeFirst().get()
    }

    func disconnectClient() async {
        disconnectCount += 1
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
        let setup = HaruLiveProtocol.encodeSetup(sampleRate: 16_000, voiceSlot: "laa-monet")
        XCTAssertEqual(setup.first, HaruLiveProtocol.kindSetup)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(setup.dropFirst())) as? [String: Any])
        XCTAssertEqual(json["type"] as? String, "setup")
        XCTAssertEqual(json["sample_rate"] as? Int, 16_000)
        XCTAssertEqual(json["voice_slot"] as? String, "monet")

        XCTAssertNil(HaruLiveProtocol.normalizedVoiceSlot("../secret"))
        XCTAssertEqual(HaruLiveProtocol.decode(Data([0x00])), .handshake)
        let ackPayload = Data([HaruLiveProtocol.kindSetup]) + Data("{\"type\":\"setup_ack\",\"voice_slot\":\"monet\",\"mode\":\"custom_slot\"}".utf8)
        XCTAssertEqual(HaruLiveProtocol.decode(ackPayload), .setupAck(voiceSlot: "monet", mode: "custom_slot"))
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
        session.start()

        try await waitUntil { session.isReady }
        XCTAssertEqual(events.first, .setupComplete)
        XCTAssertEqual(socket.sentFrames.first?.first, HaruLiveProtocol.kindSetup)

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
