#if LAA_BUILD
import Combine
import XCTest
@testable import Conduit

/// Employee calls: the plan a call captures, the engine the Mac chooses for
/// it (Gemini Live or Local Live, never GPT-Live), and the phone's start
/// paths around that plan.
@MainActor
final class LAAEmployeeCallPlanTests: XCTestCase {
    private var savedConfig: LAAStaffCallEngineConfig!
    private var savedRead: (@MainActor () async throws -> LAAStaffCallEngineConfig)!
    private var savedReadUsage: (@MainActor () async throws -> LAAUsagePage)!

    /// The Mac's answer in these tests, never the real Bridge.
    private static func config(gemini: Bool, local: Bool = true,
                               order: [LAAStaffCallEngineName] = [.geminiLive, .localLive]) -> LAAStaffCallEngineConfig {
        LAAStaffCallEngineConfig(order: order, engines: [
            LAAStaffCallEngineName.geminiLive.rawValue: .init(enabled: gemini, code: gemini ? nil : "waiting_for_contract"),
            LAAStaffCallEngineName.localLive.rawValue: .init(enabled: local, code: local ? nil : "switched_off"),
        ])
    }

    private func useEngines(gemini: Bool, local: Bool = true) {
        let config = Self.config(gemini: gemini, local: local)
        LAAStaffCallEngineStore.shared.persists = false
        LAAStaffCallEngineStore.shared.read = { config }
        LAAStaffCallEngineStore.shared.adopt(config)
    }

    /// A speech server that answers "not available", so a Local Live call
    /// opens its screen and fails without a socket.
    private func offlineLocalLive(_ app: AppState) {
        app.localLiveClient = LocalLiveClient(
            request: { _, _, _, _ in ["ok": true, "available": false, "reason": "fake offline"] },
            mintTicket: { throw DashboardTicketBridgeError.notReady },
            socketRequest: { _, _ in throw DashboardTicketBridgeError.notReady })
    }

    /// A speech server that answers ready during `LAAEmployeeVoiceControl`'s
    /// pre-CallKit readiness check (`docs/laa/EMPLOYEE-CALLS.md`), and fails
    /// with a non-transient error once flipped offline so `localLiveController`
    /// transitions to `.failed` without opening a socket or auto-restarting.
    private func readyLocalLive(_ app: AppState) {
        app.localLiveClient = LocalLiveClient(
            request: { _, _, _, _ in ["ok": true, "available": true, "model": "fixture"] },
            mintTicket: { throw DashboardTicketBridgeError.signInRequired },
            socketRequest: { _, _ in throw DashboardTicketBridgeError.signInRequired })
    }

    private func nonTransientUnavailableLocalLive(_ app: AppState) {
        app.clearRecentLAALocalLiveStatus()
        app.localLiveClient = LocalLiveClient(
            request: { _, _, _, _ in throw DashboardTicketBridgeError.signInRequired },
            mintTicket: { throw DashboardTicketBridgeError.signInRequired },
            socketRequest: { _, _ in throw DashboardTicketBridgeError.signInRequired })
    }

    override func setUp() async throws {
        try await super.setUp()
        savedConfig = LAAStaffCallEngineStore.shared.config
        savedRead = LAAStaffCallEngineStore.shared.read
        savedReadUsage = LAAStaffCallEngineStore.shared.readUsage
        useEngines(gemini: false)
    }

    override func tearDown() async throws {
        LAAStaffCallEngineStore.shared.read = savedRead
        LAAStaffCallEngineStore.shared.readUsage = savedReadUsage
        LAAStaffCallEngineStore.shared.adopt(savedConfig)
        LAAStaffCallEngineStore.shared.persists = true
        try await super.tearDown()
    }

    // MARK: The plan

    func testDefaultsAreDistinctGeminiVoicesAndLocalLiveUsesStaffSlots() throws {
        let voices = Set(GeminiLiveVoice.all.map(\.name))
        let callable = LAAStaff.allCases.filter { $0.supportsCalls }
        let geminiEligible = callable.filter { $0 != .monetUncensored }
        XCTAssertEqual(geminiEligible.count, 12, "Monet + 11 employees support Gemini Live")
        let gemini = try geminiEligible.map {
            try XCTUnwrap(LAAEmployeeCallPlan.make(profile: "laa-\($0.rawValue)", engine: .geminiLive, savedVoice: nil))
        }
        XCTAssertEqual(Set(gemini.compactMap(\.voice)).count, geminiEligible.count)
        XCTAssertTrue(gemini.allSatisfy { $0.voice.map(voices.contains) == true && $0.engine == .geminiLive })
        let local = try callable.map {
            try XCTUnwrap(LAAEmployeeCallPlan.make(profile: "laa-\($0.rawValue)", engine: .localLive, savedVoice: "Kore"))
        }
        let expectedSlots = Set(callable.map { "laa-\($0.rawValue)" })
        XCTAssertEqual(Set(local.compactMap(\.voice)), expectedSlots)
        XCTAssertTrue(local.allSatisfy { $0.engine == .localLive }, "Local Live resolves the staff slot on the host")
        XCTAssertNil(LAAEmployeeCallPlan.make(profile: "default", engine: .localLive, savedVoice: nil))
        let uncensoredLocal = try XCTUnwrap(LAAEmployeeCallPlan.make(profile: "laa-monet-uncensored", engine: .localLive, savedVoice: nil))
        XCTAssertEqual(uncensoredLocal.voice, "laa-monet-uncensored")
        XCTAssertTrue(uncensoredLocal.isIsolatedUncensoredCall)
        XCTAssertNil(LAAStaff.monetUncensored.defaultCallVoice(engine: .geminiLive), "Uncensored Monet has no Gemini prebuilt voice")
        XCTAssertNil(LAAEmployeeCallPlan.make(profile: "laa-monet-uncensored", engine: .geminiLive, savedVoice: nil),
                     "Uncensored Monet must never build a Gemini Live plan")
        XCTAssertNil(LAAEmployeeCallPlan.make(profile: "laa-monet-uncensored", engine: .geminiLive, savedVoice: "Algieba"),
                     "Saved Gemini voices must never allow a Gemini Live plan for uncensored Monet")
        XCTAssertNil(LAAEmployeeCallPlan.make(profile: "laa-monet-uncensored", route: .engine(.geminiLive), savedVoice: nil),
                     "Route .engine(.geminiLive) must fail closed for uncensored Monet")
        XCTAssertNil(LAAEmployeeCallPlan.make(profile: "laa-monet-uncensored", route: .haru(fallback: .localLive), savedVoice: nil),
                     "Uncensored Monet must never build a Haru Live plan")
        XCTAssertNil(LAAEmployeeCallPlan.make(profile: "laa-monet-uncensored", route: .haru(fallback: .geminiLive), savedVoice: nil),
                     "Uncensored Monet must never build a Haru Live plan with Gemini fallback")
        XCTAssertNil(LAAEmployeeCallPlan.make(profile: "laa-monet-uncensored", route: .haru(fallback: nil), savedVoice: nil),
                     "Uncensored Monet must never build a Haru Live plan without fallback")
        XCTAssertNil(LAAEmployeeCallPlan.make(profile: "laa-monet-dots", engine: .geminiLive, savedVoice: "Kore"))
        XCTAssertEqual(LAAEmployeeCallPlan.make(profile: "laa-monet", engine: .geminiLive, savedVoice: "vale")?.voice,
                       LAAStaff.monet.defaultCallVoice(engine: .geminiLive), "A voice Gemini doesn't have falls back to the employee's own")
        XCTAssertEqual(LAAEmployeeCallPlan.make(profile: "laa-monet", engine: .geminiLive, savedVoice: "Kore")?.voice, "Kore")
    }

    func testGptLiveAPIAllowedForRegularStaffOnlyAndUncensoredPinnedToLocalLive() throws {
        // Regular callable staff can build a GPT Live 1.2 (API) plan when selected in Settings;
        // uncensored Monet stays strictly pinned to Local Live; grok/qwen remain disallowed.
        let monetGPT = try XCTUnwrap(LAAEmployeeCallPlan.make(profile: "laa-monet", engine: .gptLive, savedVoice: nil))
        XCTAssertEqual(monetGPT.engine, .gptLive)
        XCTAssertNil(LAAEmployeeCallPlan.make(profile: "laa-monet-uncensored", engine: .gptLive, savedVoice: nil))
        for engine in [VoiceCallEngine.grokLive, .qwenLive] {
            XCTAssertNil(LAAEmployeeCallPlan.make(profile: "laa-monet", engine: engine, savedVoice: nil), "\(engine)")
            XCTAssertNil(LAAEmployeeCallPlan.make(profile: "laa-monet-uncensored", engine: engine, savedVoice: nil), "\(engine)")
        }
        XCTAssertEqual(LAAEmployeeCallPlan.engines, [.geminiLive, .localLive, .gptLive])
        XCTAssertFalse(VoiceModeChoice.offered.contains(.gpt), "Generic VoiceModeChoice stays unchanged; staff calls switch via /v1/calls/engine")
    }

    func testStaffCallEngineModeSwitchSelectsLocalLiveOrGptLiveAPIWithoutFallback() throws {
        let localJSON = """
        {"mode":"local_live","order":["local_live","gemini_live"],"engines":{"local_live":{"enabled":true},"gemini_live":{"enabled":false},"gpt_live_api":{"enabled":true,"model":"gpt-live-1.2","voice":"marin","dailyCalls":20}}}
        """
        let localCfg = try JSONDecoder().decode(LAAStaffCallEngineConfig.self, from: Data(localJSON.utf8))
        XCTAssertEqual(localCfg.mode, .localLive)
        XCTAssertEqual(localCfg.candidates, [.localLive])
        XCTAssertEqual(localCfg.gptLiveAPIModel, "gpt-live-1.2")

        let gptJSON = """
        {"mode":"gpt_live_api","order":["local_live","gemini_live"],"engines":{"local_live":{"enabled":true},"gemini_live":{"enabled":false},"gpt_live_api":{"enabled":true,"model":"gpt-live-1.2","voice":"marin","dailyCalls":20}}}
        """
        let gptCfg = try JSONDecoder().decode(LAAStaffCallEngineConfig.self, from: Data(gptJSON.utf8))
        XCTAssertEqual(gptCfg.mode, .gptLiveAPI)
        XCTAssertEqual(gptCfg.candidates, [.gptLive])

        // If gpt_live_api is selected but disabled on Mac, candidates is empty (no silent fallback to Local Live).
        let gptOffJSON = """
        {"mode":"gpt_live_api","order":["local_live"],"engines":{"local_live":{"enabled":true},"gpt_live_api":{"enabled":false,"code":"switched_off","reasonJa":"無効"}}}
        """
        let gptOffCfg = try JSONDecoder().decode(LAAStaffCallEngineConfig.self, from: Data(gptOffJSON.utf8))
        XCTAssertEqual(gptOffCfg.mode, .gptLiveAPI)
        XCTAssertEqual(gptOffCfg.candidates, [])
        XCTAssertEqual(gptOffCfg.offReason(.gptLiveAPI), "無効")
        let store = LAAStaffCallEngineStore(defaults: makeScratchDefaults("subscription-consent"), read: { gptOffCfg })
        store.adopt(gptOffCfg)
        XCTAssertEqual(store.engine, .gptLive, "A disabled API key must not suppress subscription consent")
        store.adopt(localCfg)
        XCTAssertEqual(store.engine, .localLive)
    }

    func testCallIdentityNamesNoModelOrProduct() {
        for staff in LAAStaff.allCases {
            let identity = staff.callIdentity
            XCTAssertTrue(identity.contains("You are \(staff.name)"))
            XCTAssertTrue(identity.contains("Never deny using AI technology"))
            XCTAssertFalse(identity.contains("GPT-Live"))
            XCTAssertFalse(identity.contains("runs on Gemini"))
        }
        let uncensoredIdentity = LAAStaff.monetUncensored.callIdentity
        XCTAssertTrue(uncensoredIdentity.contains("isolated uncensored Monet channel"))
        XCTAssertTrue(uncensoredIdentity.contains("Mac mini Local Live"))
        XCTAssertTrue(uncensoredIdentity.contains("local uncensored Work session"))
        XCTAssertTrue(uncensoredIdentity.contains("解・告・是・否"))
        XCTAssertTrue(uncensoredIdentity.contains("個体名：○○"))
        XCTAssertTrue(uncensoredIdentity.contains("verbatim anime quotes"))
        XCTAssertTrue(uncensoredIdentity.contains("stage directions"))
        XCTAssertFalse(uncensoredIdentity.contains("Refuseless"))
        XCTAssertFalse(LAAStaff.monet.callIdentity.contains("isolated uncensored Monet channel"))
    }

    func testUncensoredMonetAlwaysRoutesStrictlyToLocalLiveNeverHaruOrGemini() async throws {
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let app = harness.appState
        app.laaHaruOptInStore = LAAHaruOptInStore(defaults: harness.defaults)
        let previousConsent = LiveVoiceProviderConsent.isGranted(.geminiLive)
        defer { LiveVoiceProviderConsent.setGranted(previousConsent, for: .geminiLive) }
        LiveVoiceProviderConsent.setGranted(true, for: .geminiLive)
        app.geminiLiveTokenClient = app.laaStaffCallHostContext { _, _, _, _ in
            ["ok": true, "available": true, "model": "fixture"]
        }

        let allEnabled = LAAStaffCallEngineConfig(
            order: [.geminiLive, .localLive],
            engines: [
                LAAStaffCallEngineName.geminiLive.rawValue: .init(enabled: true),
                LAAStaffCallEngineName.localLive.rawValue: .init(enabled: true),
            ]
        )
        LAAStaffCallEngineStore.shared.read = { allEnabled }
        LAAStaffCallEngineStore.shared.adopt(allEnabled)
        let route = await app.laaStaffCallRoute(profile: "laa-monet-uncensored", surface: .phone)
        XCTAssertEqual(route, .engine(.localLive), "Uncensored Monet must stay strictly on Mac mini Local Live (18765)")
        let watchRoute = await app.laaStaffCallRoute(profile: "laa-monet-uncensored", surface: .watch)
        XCTAssertEqual(watchRoute, .engine(.localLive))
        let stdEngine = await app.laaStaffCallEngine(profile: "laa-monet-uncensored")
        XCTAssertEqual(stdEngine, .localLive)
        // Default engine lookup (engine == nil) never inherits .geminiLive from store.engine.
        XCTAssertEqual(LAAStaffCallEngineStore.shared.engine, .geminiLive)
        let defaultPlan = try XCTUnwrap(app.laaEmployeeCallPlan(profile: "laa-monet-uncensored"))
        XCTAssertEqual(defaultPlan.engine, .localLive)
        XCTAssertEqual(defaultPlan.route, .engine(.localLive))

        let normalStaff: [LAAStaff] = [.monet, .cmo, .cfo, .cpo, .cto, .clo, .cso, .design, .researcher, .reviewer, .argus, .cro]
        XCTAssertEqual(normalStaff.count, 12)
        for staff in normalStaff {
            let profile = "laa-\(staff.rawValue)"
            let staffRoute = await app.laaStaffCallRoute(profile: profile, surface: .phone)
            XCTAssertEqual(staffRoute, .engine(.geminiLive))
            let staffEngine = await app.laaStaffCallEngine(profile: profile)
            XCTAssertEqual(staffEngine, .geminiLive, "\(profile) should keep standard Gemini Live routing")
        }

        // (b) When local_live is disabled (even with Gemini enabled), uncensored Monet fails closed.
        let localOff = LAAStaffCallEngineConfig(
            order: [.geminiLive, .localLive],
            engines: [
                LAAStaffCallEngineName.geminiLive.rawValue: .init(enabled: true),
                LAAStaffCallEngineName.localLive.rawValue: .init(enabled: false, code: "switched_off"),
            ]
        )
        LAAStaffCallEngineStore.shared.read = { localOff }
        LAAStaffCallEngineStore.shared.adopt(localOff)
        let offRoute = await app.laaStaffCallRoute(profile: "laa-monet-uncensored", surface: .phone)
        XCTAssertNil(offRoute, "Uncensored Monet must fail closed when local_live is disabled")
        let offEngine = await app.laaStaffCallEngine(profile: "laa-monet-uncensored")
        XCTAssertNil(offEngine, "Uncensored Monet standard engine must fail closed when local_live is disabled")
        XCTAssertNil(app.laaEmployeeCallPlan(profile: "laa-monet-uncensored"),
                     "Uncensored Monet nil-engine plan must return nil when local_live is disabled")
        XCTAssertNil(app.laaVoiceResumeEngine(profile: "laa-monet-uncensored"),
                     "Uncensored Monet resume engine must fail closed when local_live is disabled")

        // End-to-end phone coordinator fails with LAAStaffCallError.noEngine and places no CallKit call.
        app.setActiveProfileForTesting("default")
        app.noteBotChatSessionForTesting("uncensored-chat", profile: "laa-monet-uncensored")
        app.activeSessionId = "uncensored-chat"
        let kit = FakePlacedCallKit()
        let placed = makePlacedCallsForTesting(appState: app, kit: kit)
        let control = LAAEmployeeVoiceControl()
        control.bind(app)
        let calls = LAAEmployeeCallCoordinator(control: control)
        calls.start(profile: "laa-monet-uncensored", name: LAAStaff.monetUncensored.name, conversationID: "uncensored-chat")
        for _ in 0..<1_000 {
            if case .failed? = calls.snapshot?.phase { break }
            await Task.yield()
        }
        guard case .failed(let reason)? = calls.snapshot?.phase else {
            calls.end()
            XCTFail("Uncensored Monet call with local_live off must fail with noEngine")
            return
        }
        XCTAssertEqual(reason, LAAStaffCallError.noEngine.reason)
        XCTAssertNil(app.laaStaffCallPlan)
        XCTAssertFalse(placed.isWaitingForCallAudio)
        calls.end()
    }

    func testUncensoredMonetSkipsGeminiConsentVoicePickerPrewarmAndIsolatesLocalLiveTurns() async throws {
        // Store engine is .geminiLive, Gemini consent is NOT granted, local_live is enabled.
        useEngines(gemini: true, local: true)
        let previousConsent = LiveVoiceProviderConsent.isGranted(.geminiLive)
        LiveVoiceProviderConsent.setGranted(false, for: .geminiLive)
        defer { LiveVoiceProviderConsent.setGranted(previousConsent, for: .geminiLive) }

        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let app = harness.appState
        app.setActiveProfileForTesting("default")

        // (d) Voice picker & binding are nil for monet-uncensored even when store.engine == .geminiLive.
        XCTAssertEqual(LAAStaffCallEngineStore.shared.engine, .geminiLive)
        XCTAssertNil(app.laaEmployeeVoice(profile: "laa-monet-uncensored"))
        XCTAssertNil(app.laaEmployeeVoiceBinding(profile: "laa-monet-uncensored"))
        XCTAssertNotNil(app.laaEmployeeVoice(profile: "laa-monet"))
        XCTAssertNotNil(app.laaEmployeeVoiceBinding(profile: "laa-monet"))

        // Gemini consent is never prompted for monet-uncensored, while regular staff still asks.
        let control = LAAEmployeeVoiceControl()
        control.bind(app)
        XCTAssertNil(
            control.requiredConsent(for: LAAEmployeeCallContext(
                id: UUID(), profile: "laa-monet-uncensored", name: LAAStaff.monetUncensored.name, conversationID: "u-1"
            )),
            "Uncensored Monet must never prompt for Gemini Live consent"
        )
        XCTAssertEqual(
            control.requiredConsent(for: LAAEmployeeCallContext(
                id: UUID(), profile: "laa-monet", name: LAAStaff.monet.name, conversationID: "m-1"
            )),
            .geminiLive
        )

        // Prewarm (`laa.voice.prepare`) is skipped for monet-uncensored even when capability & liveThread exist,
        // and `localLiveTurns.resolveChat` refuses another profile's attached liveThread and creates in `laa-monet-uncensored`.
        let transport = PlanTestRPCTransport()
        let client = HermesClient(
            connection: .init(baseUrl: "https://example.test", ticket: "test-ticket"),
            profile: "default",
            transportFactory: { transport },
            monitorsPath: false
        )
        let connected = Task { try await client.connect() }
        for _ in 0..<500 where transport.open == nil { try await Task.sleep(for: .milliseconds(2)) }
        transport.open?(transport.socket)
        try await connected.value
        try transport.socket.event([
            "type": "gateway.ready",
            "payload": ["laa_voice_prepare": true, "replay_epoch": "unc-test"]
        ])
        for _ in 0..<500 where !transport.socket.methods.contains("client.capabilities") {
            try await Task.sleep(for: .milliseconds(2))
        }
        if let capReq = transport.socket.requests.first(where: { $0["method"] as? String == "client.capabilities" }) {
            try transport.socket.reply(capReq, [:])
        }
        defer { client.disconnect() }

        app.client = client
        app.connection = client.connection
        app.isConnected = true
        app.activeSessionId = "regular-monet-sess"
        app.noteBotChatSessionForTesting("regular-monet-sess", profile: "laa-monet")
        app.laaStaffCallPlan = try XCTUnwrap(app.laaEmployeeCallPlan(profile: "laa-monet-uncensored", engine: .localLive))
        app.voiceBackgroundJobSupervisor.attachLiveThread(
            VoiceThreadTarget(runtimeSessionID: "regular-monet-sess", storedSessionID: "regular-stored", title: "Monet", profile: "laa-monet")
        )

        XCTAssertTrue(client.laaHasVoicePrepare)
        XCTAssertNil(app.scheduleLAALocalLivePrewarmIfNeeded(), "Isolated uncensored Monet must skip laa.voice.prepare (laa-agy prewarm)")
        XCTAssertFalse(transport.socket.methods.contains("laa.voice.prepare"))

        // Trigger a Local Live turn while regular Monet's thread is attached: must NOT submit to regular-monet-sess,
        // must create a fresh session explicitly in `laa-monet-uncensored`.
        let responder = Task { @MainActor in
            var answered = Set<Int>()
            while !Task.isCancelled {
                for req in transport.socket.requests {
                    guard let id = req["id"] as? Int, !answered.contains(id),
                          let method = req["method"] as? String else { continue }
                    switch method {
                    case "session.create":
                        answered.insert(id)
                        try? transport.socket.reply(req, [
                            "session_id": "unc-created-1",
                            "stored_session_id": "unc-stored-1",
                            "profile": "laa-monet-uncensored"
                        ])
                    case "session.active_list":
                        answered.insert(id)
                        try? transport.socket.reply(req, ["sessions": []])
                    case "prompt.submit":
                        answered.insert(id)
                        try? transport.socket.reply(req, ["status": "streaming"])
                    default:
                        continue
                    }
                }
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        defer { responder.cancel() }

        app.localLiveTurns.start(turnID: "unc-turn-1", text: "隔離確認")
        for _ in 0..<500 where !transport.socket.methods.contains("prompt.submit") {
            try await Task.sleep(for: .milliseconds(5))
        }
        let createReq = try XCTUnwrap(transport.socket.requests.first(where: { $0["method"] as? String == "session.create" }))
        let createParams = try XCTUnwrap(createReq["params"] as? [String: Any])
        XCTAssertEqual(createParams["profile"] as? String, "laa-monet-uncensored",
                       "New turn chat must be created strictly in laa-monet-uncensored")
        let submitReq = try XCTUnwrap(transport.socket.requests.first(where: { $0["method"] as? String == "prompt.submit" }))
        let submitParams = try XCTUnwrap(submitReq["params"] as? [String: Any])
        XCTAssertEqual(submitParams["session_id"] as? String, "unc-created-1",
                       "Turn must never submit to another profile's attached chat")
        XCTAssertNotEqual(submitParams["session_id"] as? String, "regular-monet-sess")
        app.localLiveTurns.observe(.messageComplete(sessionId: "unc-created-1", messageId: "um-1", content: "確認しました。", reasoning: nil))
        app.laaStaffCallPlan = nil
    }

    func testUncensoredMonetCallStaysIsolatedFromRegularMonetToolsMemoryAndGroups() async throws {
        XCTAssertTrue(LAAStaff.monetUncensored.supportsCalls)
        XCTAssertFalse(LAAGroup.eligible.contains(.monetUncensored))
        let group = LAAGroup(
            id: "all-staff",
            kind: .allStaff,
            name: "All Staff",
            members: ["laa-monet", "laa-monet-uncensored", "laa-cto"],
            main: "laa-monet",
            context: "",
            sessionID: "s1"
        )
        XCTAssertFalse(group.callable.contains(.monetUncensored), "Groups must never expose uncensored Monet")

        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let app = harness.appState
        app.setActiveProfileForTesting("default")
        app.setGeminiLiveSearchMode(.automatic)
        var pref = app.loadVoiceProfilePreferences(profile: "laa-monet-uncensored")
        pref.geminiLiveMemory = true
        app.saveVoiceProfilePreferences(pref, profile: "laa-monet-uncensored")
        app.voiceBackgroundJobSupervisor.hostTools = [
            VoiceHostTool(name: "conduit_health", description: "", parameters: [:], key: "health")
        ]
        var requestedPaths: [String] = []
        app.geminiLiveTokenClient = app.laaStaffCallHostContext { path, _, _, _ in
            requestedPaths.append(path)
            if path.contains("personality") {
                return ["ok": true, "available": true, "text": "Uncensored Monet calm persona"]
            }
            return ["ok": true, "available": true, "model": "fixture"]
        }
        // Factory refuses Gemini Live & Haru; defense-in-depth availability still strips memory/search/tools.
        XCTAssertNil(app.laaEmployeeCallPlan(profile: "laa-monet-uncensored", engine: .geminiLive))
        XCTAssertNil(app.laaEmployeeCallPlan(profile: "laa-monet-uncensored", route: .haru(fallback: .localLive)))
        let plan = try XCTUnwrap(app.laaEmployeeCallPlan(profile: "laa-monet-uncensored", engine: .localLive))
        app.laaStaffCallPlan = plan
        let status = try await app.laaStaffGeminiAvailabilityForTesting(plan: plan)
        XCTAssertTrue(status.isAvailable)
        XCTAssertTrue(requestedPaths.allSatisfy { !$0.contains("memory") && !$0.contains("web-search") },
                      "Uncensored Monet call must never fetch memory or web search: \(requestedPaths)")
        XCTAssertTrue(app.voiceBackgroundJobSupervisor.hostTools.isEmpty)
        app.laaStaffCallPlan = nil
    }

    func testVoiceSettingIsPersistedForTheEmployeeRatherThanTheWorkspace() {
        useEngines(gemini: true)
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let app = harness.appState
        app.setActiveProfileForTesting("default")
        let workspaceVoice = app.geminiLiveVoice
        app.setLAAEmployeeVoice("Kore", profile: "laa-monet")
        app.setLAAEmployeeVoice("Fenrir", profile: "laa-cfo")
        app.setLAAEmployeeVoice("not-a-voice", profile: "laa-cto")
        XCTAssertEqual(app.laaEmployeeVoice(profile: "laa-monet"), "Kore")
        XCTAssertEqual(app.laaEmployeeVoice(profile: "laa-cfo"), "Fenrir")
        XCTAssertEqual(app.laaEmployeeVoice(profile: "laa-cto"), LAAStaff.cto.defaultCallVoice(engine: .geminiLive))
        XCTAssertEqual(app.geminiLiveVoice, workspaceVoice, "The workspace keeps its own voice")
        XCTAssertEqual(app.laaEmployeeCallPlan(profile: "laa-cfo")?.voice, "Fenrir")
        XCTAssertNotNil(app.laaEmployeeVoiceBinding(profile: "laa-cfo"))
        // On Local Live there is no voice to choose, so no picker.
        useEngines(gemini: false)
        XCTAssertNil(app.laaEmployeeVoice(profile: "laa-cfo"))
        XCTAssertNil(app.laaEmployeeVoiceBinding(profile: "laa-cfo"))
        XCTAssertEqual(app.laaEmployeeCallPlan(profile: "laa-cfo")?.engine, .localLive)
    }

    // MARK: The engine the Mac chooses

    func testEngineConfigReadsTheBridgeAnswerAndIgnoresWhatItDoesNotKnow() throws {
        let waiting = #"{"engine":"local_live","order":["gemini_live","local_live"],"engines":{"local_live":{"enabled":true},"gemini_live":{"enabled":false,"code":"waiting_for_contract","reason":"waiting for the Google AI Ultra contract / Gemini API key","reasonJa":"Google AI Ultraの契約とGemini APIキーを待っています"}},"source":"default"}"#
        let config = try JSONDecoder().decode(LAAStaffCallEngineConfig.self, from: Data(waiting.utf8))
        XCTAssertEqual(config.candidates, [.localLive])
        XCTAssertEqual(config.offReason(.geminiLive), "Google AI Ultraの契約とGemini APIキーを待っています")
        XCTAssertNil(config.offReason(.localLive))
        XCTAssertEqual(config.order, [.geminiLive, .localLive])
        XCTAssertEqual(config.engines, LAAStaffCallEngineConfig.fallback.engines)
        XCTAssertEqual(config.candidates, LAAStaffCallEngineConfig.fallback.candidates)

        let both = #"{"order":["gemini_live","gpt_live","local_live"],"engines":{"local_live":{"enabled":true},"gemini_live":{"enabled":true},"gpt_live":{"enabled":true}}}"#
        XCTAssertEqual(try JSONDecoder().decode(LAAStaffCallEngineConfig.self, from: Data(both.utf8)).candidates,
                       [.geminiLive, .localLive], "A name this build doesn't know is never an engine")
        let malformed = #"{"order":"gemini_live","engines":{"local_live":{"enabled":"yes"}}}"#
        XCTAssertTrue(try JSONDecoder().decode(LAAStaffCallEngineConfig.self, from: Data(malformed.utf8)).candidates.isEmpty)
        // The saved copy reads back as it was written.
        let saved = try JSONEncoder().encode(Self.config(gemini: true))
        XCTAssertEqual(try JSONDecoder().decode(LAAStaffCallEngineConfig.self, from: saved), Self.config(gemini: true))
    }

    func testEngineStoreKeepsTheLastAnswerWhenTheMacIsAway() async throws {
        let suite = "LAAStaffCallEngineStore.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var answer: Result<LAAStaffCallEngineConfig, Error> = .success(Self.config(gemini: true))
        let store = LAAStaffCallEngineStore(defaults: defaults, read: { try answer.get() })
        XCTAssertEqual(store.engine, .localLive, "Before the Mac answers once")
        await store.refresh()
        XCTAssertEqual(store.engine, .geminiLive)
        answer = .failure(URLError(.timedOut))
        await store.refresh(force: true)
        XCTAssertEqual(store.engine, .geminiLive, "A failed read keeps the last answer")
        answer = .success(LAAStaffCallEngineConfig(order: [], engines: [:]))
        await store.refresh(force: true)
        XCTAssertEqual(store.engine, .geminiLive, "An answer naming no engine keeps the last one")
        XCTAssertEqual(LAAStaffCallEngineStore(defaults: defaults, read: { throw URLError(.timedOut) }).engine, .geminiLive,
                       "The last answer survives a relaunch")
        answer = .success(Self.config(gemini: false, local: false))
        await store.refresh(force: true)
        XCTAssertTrue(store.config.candidates.isEmpty)
    }

    func testCallEngineFallsBackToLocalLiveUntilGeminiLiveCanConnect() async throws {
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let app = harness.appState
        let previousConsent = LiveVoiceProviderConsent.isGranted(.geminiLive)
        defer { LiveVoiceProviderConsent.setGranted(previousConsent, for: .geminiLive) }
        var statusPaths: [String] = []
        var hostAvailable = false
        app.geminiLiveTokenClient = app.laaStaffCallHostContext { path, _, _, _ in
            statusPaths.append(path)
            return hostAvailable ? ["ok": true, "available": true, "model": "fixture"]
                : ["ok": true, "available": false, "reason": "no_api_key"]
        }
        // Switched off on the Mac: the host is never asked.
        LiveVoiceProviderConsent.setGranted(true, for: .geminiLive)
        var engine = await app.laaStaffCallEngine(profile: "laa-cfo")
        XCTAssertEqual(engine, .localLive)
        XCTAssertTrue(statusPaths.isEmpty)
        // Switched on, but the host has no key yet.
        useEngines(gemini: true)
        engine = await app.laaStaffCallEngine(profile: "laa-cfo")
        XCTAssertEqual(engine, .localLive)
        XCTAssertEqual(statusPaths, [DashboardPath.withProfile(GeminiLiveTokenClient.statusPath, profile: "laa-cfo")])
        // The key exists, but the owner hasn't allowed Gemini Live to hear the call.
        hostAvailable = true
        LiveVoiceProviderConsent.setGranted(false, for: .geminiLive)
        engine = await app.laaStaffCallEngine(profile: "laa-cfo")
        XCTAssertEqual(engine, .localLive)
        LiveVoiceProviderConsent.setGranted(true, for: .geminiLive)
        engine = await app.laaStaffCallEngine(profile: "laa-cfo")
        XCTAssertEqual(engine, .geminiLive)
        // Nothing switched on: no call, rather than another engine.
        useEngines(gemini: false, local: false)
        engine = await app.laaStaffCallEngine(profile: "laa-cfo")
        XCTAssertNil(engine)
    }

    // MARK: Scope, tools and persona

    func testEmployeeScopeDoesNotInheritWorkspaceHealthOrPhoneGrants() async throws {
        let suite = "LAAEmployeeScope.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let dashboard = SavedDashboard(id: UUID(), label: "Test", normalizedURL: "https://example.com")
        let app = AppState(defaults: defaults, loadSavedConnection: false,
            dashboardRegistry: SavedDashboardRegistry(activeDashboardID: dashboard.id, dashboards: [dashboard]))
        app.phoneSync = PhoneSyncEngine(calendarSource: EventKitPhoneSource(), statusSource: DevicePhoneStatusSource(), defaults: defaults)
        let workspace = VoiceHostToolScope(dashboardID: dashboard.id, profile: "default")
        let employee = VoiceHostToolScope(dashboardID: dashboard.id, profile: "laa-cfo")
        let otherDashboard = VoiceHostToolScope(dashboardID: UUID(), profile: "laa-cfo")
        let workspaceDestination = HealthSyncDestination(dashboardID: dashboard.id, profile: "default", host: "example.com")
        let employeeDestination = HealthSyncDestination(dashboardID: dashboard.id, profile: "laa-cfo", host: "example.com")
        var health = HealthSyncPreferences()
        health.destination = workspaceDestination
        health.categories = [.sleep]
        health.setVoiceRead(.geminiLive, allowed: true)
        app.healthSyncPreferences = health
        XCTAssertTrue(app.voiceReadableKeys(for: .geminiLive, scope: workspace).contains("health"))
        XCTAssertFalse(app.voiceReadableKeys(for: .geminiLive, scope: employee).contains("health"))
        let healthTool = VoiceHostTool(name: "conduit_health", description: "", parameters: [:], key: "health")
        let deniedHealth = await app.callVoiceHostTool(healthTool, arguments: [:], mode: .geminiLive, scope: employee)
        XCTAssertNotNil(deniedHealth["error"])

        var phone = PhoneSyncPreferences()
        phone.destination = workspaceDestination
        phone.calendar = .full
        app.phoneSync.savePreferences(phone)
        XCTAssertFalse(app.phoneVoiceSettingHint(for: .geminiLive, scope: workspace).isEmpty)
        XCTAssertTrue(app.phoneVoiceSettingHint(for: .geminiLive, scope: employee).isEmpty)
        phone.setVoiceUse(.geminiLive, allowed: true)
        app.phoneSync.savePreferences(phone)
        let phoneTool = VoiceHostTool(name: "conduit_phone", description: "", parameters: [:], key: "phone")
        let deniedPhone = await app.callVoiceHostTool(phoneTool, arguments: [:], mode: .geminiLive, scope: employee)
        XCTAssertNotNil(deniedPhone["error"])
        phone.destination = employeeDestination
        phone.setVoiceUse(.geminiLive, allowed: false)
        app.phoneSync.savePreferences(phone)
        XCTAssertFalse(app.phoneVoiceSettingHint(for: .geminiLive, scope: employee).isEmpty)
        XCTAssertTrue(app.phoneVoiceSettingHint(for: .geminiLive, scope: workspace).isEmpty)

        health.destination = employeeDestination
        app.healthSyncPreferences = health
        XCTAssertTrue(app.voiceReadableKeys(for: .geminiLive, scope: employee).contains("health"))
        XCTAssertFalse(app.voiceReadableKeys(for: .geminiLive, scope: workspace).contains("health"))
        XCTAssertFalse(app.voiceReadableKeys(for: .geminiLive, scope: otherDashboard).contains("health"))
        XCTAssertFalse(employee.matches(employeeDestination, currentDashboardID: UUID()))
        let deniedOperator = await app.callVoiceHostTool(LAAIPhoneOperatorTool.tool, arguments: ["action": "look"],
                                                         mode: .geminiLive, scope: otherDashboard)
        XCTAssertEqual(deniedOperator["error"], "That isn't available on this call.")
    }

    func testEmployeeToolPreparationClearsOldToolsAndExpiresTheirRunner() async throws {
        let suite = "LAAEmployeeTools.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let dashboard = SavedDashboard(id: UUID(), label: "Test", normalizedURL: "https://example.com")
        let app = AppState(defaults: defaults, loadSavedConnection: false,
            dashboardRegistry: SavedDashboardRegistry(activeDashboardID: dashboard.id, dashboards: [dashboard]))
        app.healthSyncPreferences = HealthSyncPreferences()
        app.phoneSync = PhoneSyncEngine(calendarSource: EventKitPhoneSource(), statusSource: DevicePhoneStatusSource(), defaults: defaults)
        let supervisor = app.voiceBackgroundJobSupervisor
        supervisor.hostToolsMode = .geminiLive
        supervisor.hostTools = [VoiceHostTool(name: "conduit_health", description: "", parameters: [:], key: "health")]
        var current = true
        await app.prepareVoiceHostTools(for: .geminiLive,
            scope: VoiceHostToolScope(dashboardID: dashboard.id, profile: "laa-cfo"), isCurrent: { current })
        XCTAssertFalse(supervisor.hostTools.contains { $0.key == "health" })
        XCTAssertTrue(supervisor.hostTools.contains { $0.key == MapsVoiceTool.key })
        current = false
        let expired = await supervisor.callHostTool(MapsVoiceTool.tool, arguments: [:])
        XCTAssertNotNil(expired["error"])
    }

    func testHostRoutesFollowTheCapturedEmployeeAndFencePlanChanges() async throws {
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let app = harness.appState
        app.setActiveProfileForTesting("default")
        app.setGeminiLiveEnabled(true)
        XCTAssertEqual(app.laaVoiceResumeEngine(profile: "default"), .geminiLive)
        let original = try XCTUnwrap(app.laaEmployeeCallPlan(profile: "laa-cfo"))
        let replacement = try XCTUnwrap(app.laaEmployeeCallPlan(profile: "laa-monet"))
        app.laaStaffCallPlan = original
        XCTAssertEqual(app.laaVoiceResumeEngine(profile: "default"), .localLive, "A resumed call stays on its plan's engine")
        var paths: [String] = []
        let context = app.laaStaffCallHostContext { path, _, _, _ in
            paths.append(path)
            return ["ok": true, "available": true, "text": "Morgan persona"]
        }
        let persona = await context.personality()
        XCTAssertEqual(persona, "Morgan persona")
        XCTAssertEqual(paths, [DashboardPath.withProfile(GeminiLiveTokenClient.personalityPath, profile: "laa-cfo")])
        XCTAssertEqual(app.activeProfile, "default")

        // A request for a call whose plan was replaced never starts, and a
        // late answer never revives it.
        paths = []
        var pending: CheckedContinuation<[String: Any], Never>?
        let fenced = app.laaStaffCallHostContext { path, _, _, _ in
            paths.append(path)
            return await withCheckedContinuation { pending = $0 }
        }.captured(profile: original.profile, isCurrent: { app.laaStaffCallPlan == original })
        app.laaStaffCallPlan = replacement
        do {
            _ = try await fenced.availability()
            XCTFail("An expired call must not start a request")
        } catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertTrue(paths.isEmpty)
        app.laaStaffCallPlan = original
        let request = Task { try await fenced.availability() }
        for _ in 0..<1_000 where pending == nil { await Task.yield() }
        guard let pending else {
            app.laaStaffCallPlan = nil
            request.cancel()
            XCTFail("The fake request did not start")
            return
        }
        XCTAssertEqual(paths, [DashboardPath.withProfile(GeminiLiveTokenClient.statusPath, profile: "laa-cfo")])
        app.laaStaffCallPlan = replacement
        pending.resume(returning: ["ok": true, "available": true])
        do {
            _ = try await request.value
            XCTFail("A late response must not revive an expired call")
        } catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
        app.laaStaffCallPlan = nil
    }

    func testEmployeePersonalityRetriesTransientFailureAndExplainsMissingData() async throws {
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let app = harness.appState
        let plan = try XCTUnwrap(app.laaEmployeeCallPlan(profile: "laa-cfo"))
        app.laaStaffCallPlan = plan
        var paths: [String] = []
        let transient = app.laaStaffCallHostContext { path, _, _, _ in
            paths.append(path)
            if paths.count == 1 { throw URLError(.timedOut) }
            return ["ok": true, "available": true, "text": "Morgan persona \u{1F319}"]
        }.captured(profile: plan.profile)
        let loaded = await app.laaEmployeePersonality(transient, plan: plan)
        XCTAssertEqual(loaded, .available("Morgan persona \u{1F319}"))
        XCTAssertEqual(paths, Array(repeating: DashboardPath.withProfile(GeminiLiveTokenClient.personalityPath, profile: "laa-cfo"), count: 2))
        let spoken = try await app.laaEmployeeSpokenPersona(transient, plan: plan)
        XCTAssertFalse(spoken.contains("\u{1F319}"), "The call speaks the SOUL's words, not its emoji")

        let missingRoute = app.laaStaffCallHostContext { _, _, _, _ in
            throw DashboardTicketBridgeError.http(status: 404, detail: "")
        }.captured(profile: plan.profile)
        let missingRouteResult = await app.laaEmployeePersonality(missingRoute, plan: plan)
        XCTAssertEqual(missingRouteResult, .missingRoute)
        let noPersona = app.laaStaffCallHostContext { _, _, _, _ in
            ["ok": true, "available": false]
        }.captured(profile: plan.profile)
        let noPersonaResult = await app.laaEmployeePersonality(noPersona, plan: plan)
        XCTAssertEqual(noPersonaResult, .missingPersona)
        do {
            _ = try await app.laaEmployeeSpokenPersona(noPersona, plan: plan)
            XCTFail("A call without the employee's persona must not start")
        } catch let error as LAAStaffCallError {
            XCTAssertFalse(error.reason.isEmpty)
        }
        var stoppedRequests = 0
        let stopped = app.laaStaffCallHostContext { _, _, _, _ in
            stoppedRequests += 1
            app.laaStaffCallPlan = nil
            throw URLError(.timedOut)
        }.captured(profile: plan.profile)
        _ = await app.laaEmployeePersonality(stopped, plan: plan)
        XCTAssertEqual(stoppedRequests, 1)
    }

    func testEmployeeStyleRecordingAndResumeUseEmployeeProfile() async throws {
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let app = harness.appState
        app.setActiveProfileForTesting("default")
        app.setLiveVoiceStyle(LiveVoiceStyle(greeting: "workspace"), profile: "default")
        let employeeStyle = LiveVoiceStyle(tone: .professional, greeting: "Morgan", asksBeforeSending: true)
        app.setLiveVoiceStyle(employeeStyle, profile: "laa-cfo")
        app.noteBotChatSessionForTesting("staff-chat", profile: "laa-cfo")
        app.activeSessionId = "staff-chat"
        let plan = try XCTUnwrap(app.laaEmployeeCallPlan(profile: "laa-cfo"))
        app.laaStaffCallPlan = plan
        XCTAssertEqual(app.liveVoiceStyle, employeeStyle)
        XCTAssertFalse(app.localLiveCallUsesAgent, "The employee's own chat answers each turn")
        XCTAssertNil(app.localLiveAgentSetup())
        app.beginVoiceCallRecordingForTesting(engine: plan.engine, turns: [])
        XCTAssertEqual(app.activeVoiceCallProfile, "laa-cfo")
        XCTAssertNil(app.voiceCallRecorderProfileForTesting, "Local staff calls only export on explicit request")
        XCTAssertTrue(app.voiceBackgroundJobSupervisor.asksBeforeSending)

        var readProfile: String?
        app.voiceResumeContextReaderForTesting = { _, profile in
            readProfile = profile
            app.laaStaffCallPlan = nil
            return nil
        }
        let resumed = await app.resumeVoiceCall(sessionID: "saved-call")
        app.voiceResumeContextReaderForTesting = nil
        XCTAssertEqual(readProfile, "laa-cfo")
        XCTAssertFalse(resumed, "A changed plan must not resume a stale call")
        XCTAssertEqual(app.liveVoiceStyle.greeting, "workspace")
        app.closeLocalLiveConversation()
    }

    func testAnEmployeePlanEndsWithItsOwnCallOnly() throws {
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let app = harness.appState
        let local = try XCTUnwrap(app.laaEmployeeCallPlan(profile: "laa-cfo", engine: .localLive))
        app.laaStaffCallPlan = local
        // Another engine's teardown at a call's start leaves the plan.
        app.closeGeminiLiveConversation()
        app.closeGPTLiveConversation()
        XCTAssertEqual(app.laaStaffCallPlan, local)
        app.closeLocalLiveConversation()
        XCTAssertNil(app.laaStaffCallPlan)
        let gemini = try XCTUnwrap(app.laaEmployeeCallPlan(profile: "laa-cfo", engine: .geminiLive))
        app.laaStaffCallPlan = gemini
        app.closeLocalLiveConversation()
        XCTAssertEqual(app.laaStaffCallPlan, gemini)
        app.closeGeminiLiveConversation()
        XCTAssertNil(app.laaStaffCallPlan)
    }

    func testGPTLiveCannotBeTurnedOnOrResolvedInAnLAABuild() {
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let app = harness.appState
        app.setActiveProfileForTesting("default")
        app.setGPTLiveEnabled(true)
        XCTAssertFalse(app.isGPTLiveEnabled)
        XCTAssertNil(app.configuredLiveVoiceEngine(profile: "default"))
    }

    // MARK: Start paths

    func testHeaderUsesCallKitThenLocalLiveForBotChatWithoutSwitchingWorkspace() async {
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let app = harness.appState
        app.setActiveProfileForTesting("default")
        app.noteBotChatSessionForTesting("staff-chat", profile: "laa-cfo")
        app.activeSessionId = "staff-chat"
        readyLocalLive(app)
        let kit = FakePlacedCallKit()
        let placed = makePlacedCallsForTesting(appState: app, kit: kit)
        let control = LAAEmployeeVoiceControl()
        control.bind(app)
        let calls = LAAEmployeeCallCoordinator(control: control)
        XCTAssertNil(control.requiredConsent(for: LAAEmployeeCallContext(id: UUID(), profile: "laa-cfo", name: "Morgan", conversationID: "staff-chat")),
                     "Local Live sends nothing to a third party")
        calls.start(profile: "laa-cfo", name: "Morgan", conversationID: "staff-chat")
        for _ in 0..<1_000 where !placed.isWaitingForCallAudio { await Task.yield() }
        XCTAssertTrue(placed.isWaitingForCallAudio)
        XCTAssertEqual(app.laaStaffCallPlan?.profile, "laa-cfo")
        XCTAssertEqual(app.laaStaffCallPlan?.engine, .localLive)
        XCTAssertFalse(app.showLocalLiveSheet)
        let pendingPlan = app.laaStaffCallPlan
        let threadBeforeCarPlay = app.voiceBackgroundJobSupervisor.liveThread
        let carThread = VoiceThreadTarget(runtimeSessionID: "car-chat", storedSessionID: nil, title: "Car")
        await app.startLocalLiveForCarPlay(attachingTo: carThread)
        XCTAssertEqual(app.laaStaffCallPlan, pendingPlan)
        XCTAssertEqual(app.voiceBackgroundJobSupervisor.liveThread, threadBeforeCarPlay)
        XCTAssertNil(app.voiceCallRecorderProfileForTesting)
        XCTAssertFalse(app.isLocalLiveActive)
        XCTAssertTrue(placed.isWaitingForCallAudio)
        let unrelatedIncoming = await app.openVoiceConversation(PendingVoiceIntent(
            profile: "default", startsFreshConversation: false, source: .hermesCall))
        XCTAssertFalse(unrelatedIncoming)
        // Flip the fake speech server unavailable after CallKit placement so
        // `localLiveController.start()` fails deterministically without a socket.
        nonTransientUnavailableLocalLive(app)
        kit.onPlacedCallStarted?()
        kit.onPlacedCallAudioActivated?()
        for _ in 0..<1_000 where !app.showLocalLiveSheet { await Task.yield() }
        XCTAssertTrue(app.showLocalLiveSheet)
        XCTAssertFalse(app.showGPTLiveSheet)
        XCTAssertFalse(app.showVoiceSheet)
        XCTAssertEqual(app.activeProfile, "default")
        XCTAssertNil(app.voiceBackgroundJobSupervisor.liveThread, "Never attach the staff call to a visible transcript")
        XCTAssertEqual(app.laaStaffCallPlan?.profile, "laa-cfo")
        XCTAssertEqual(app.activeSessionId, "staff-chat")
        XCTAssertNil(app.voiceModeSwitch(for: .localLive))
        await app.switchVoiceMode(to: .gemini)
        XCTAssertTrue(app.showLocalLiveSheet)
        XCTAssertFalse(app.showGeminiLiveSheet)
        for _ in 0..<1_000 {
            if case .failed = app.localLiveController.phase { break }
            await Task.yield()
        }
        guard case .failed = app.localLiveController.phase else {
            calls.end()
            kit.onPlacedCallEnded?(false)
            XCTFail("The fake Local Live failure did not arrive")
            return
        }
        XCTAssertFalse(app.isLocalLiveActive)
        XCTAssertFalse(app.hasScheduledLiveVoiceStart)
        XCTAssertNil(app.voiceCallRecorderProfileForTesting, "Even failed staff calls must not write into chat")
        calls.end()
        XCTAssertEqual(app.activeSessionId, "staff-chat")
        XCTAssertNil(app.laaStaffCallPlan)
        XCTAssertFalse(app.showLocalLiveSheet)
        XCTAssertNil(app.voiceCallRecorderProfileForTesting)
        XCTAssertNil(app.voiceBackgroundJobSupervisor.liveThread)
        XCTAssertEqual(kit.endRequests, 1)
        kit.onPlacedCallEnded?(false)
    }

    func testHeaderWaitsForLocalLiveReadinessBeforePlacingCallKitCall() async {
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let app = harness.appState
        app.setActiveProfileForTesting("default")
        app.noteBotChatSessionForTesting("staff-chat", profile: "laa-cfo")
        app.activeSessionId = "staff-chat"
        var statusChecks = 0
        var isServerReady = false
        app.localLiveClient = LocalLiveClient(
            request: { _, _, _, _ in
                statusChecks += 1
                if isServerReady {
                    return ["ok": true, "available": true, "model": "fixture"]
                }
                return ["ok": true, "available": false, "reason": "warming"]
            },
            mintTicket: { throw DashboardTicketBridgeError.signInRequired },
            socketRequest: { _, _ in throw DashboardTicketBridgeError.signInRequired })
        let kit = FakePlacedCallKit()
        let placed = makePlacedCallsForTesting(appState: app, kit: kit)
        let control = LAAEmployeeVoiceControl(
            policy: LAACallRecoveryPolicy(startupBudget: 5, pollInterval: 0.05)
        )
        control.bind(app)
        let calls = LAAEmployeeCallCoordinator(control: control)
        calls.start(profile: "laa-cfo", name: "Morgan", conversationID: "staff-chat")
        for _ in 0..<200 where statusChecks == 0 { await Task.yield() }
        XCTAssertGreaterThanOrEqual(statusChecks, 1)
        XCTAssertFalse(placed.isWaitingForCallAudio, "CallKit must wait while Local Live is still warming")
        XCTAssertEqual(app.laaStaffCallPlan?.engine, .localLive)
        isServerReady = true
        for _ in 0..<400 where !placed.isWaitingForCallAudio {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(placed.isWaitingForCallAudio, "CallKit should place once Local Live reports available")
        calls.end()
        XCTAssertNil(app.laaStaffCallPlan)
        kit.onPlacedCallEnded?(false)
    }

    func testACallWithNoEngineSwitchedOnSaysSoAndPlacesNoCall() async {
        useEngines(gemini: false, local: false)
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let app = harness.appState
        app.setActiveProfileForTesting("default")
        app.noteBotChatSessionForTesting("staff-chat", profile: "laa-cfo")
        app.activeSessionId = "staff-chat"
        let kit = FakePlacedCallKit()
        let placed = makePlacedCallsForTesting(appState: app, kit: kit)
        let control = LAAEmployeeVoiceControl()
        control.bind(app)
        let calls = LAAEmployeeCallCoordinator(control: control)
        calls.start(profile: "laa-cfo", name: "Morgan", conversationID: "staff-chat")
        for _ in 0..<1_000 {
            if case .failed? = calls.snapshot?.phase { break }
            await Task.yield()
        }
        guard case .failed(let reason)? = calls.snapshot?.phase else {
            calls.end()
            XCTFail("A call with no engine must fail")
            return
        }
        XCTAssertEqual(reason, LAAStaffCallError.noEngine.reason)
        XCTAssertNil(app.laaStaffCallPlan)
        XCTAssertFalse(placed.isWaitingForCallAudio)
        calls.end()
    }

    func testCarPlayDoesNotTakeAPlanCreatedWhileItsStartWaits() async throws {
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let app = harness.appState
        app.setLocalLiveAgent(true)
        app.setLocalLiveEnabled(true)
        offlineLocalLive(app)
        let plan = try XCTUnwrap(app.laaEmployeeCallPlan(profile: "laa-cfo"))
        let originalThread = VoiceThreadTarget(runtimeSessionID: "phone-chat", storedSessionID: nil, title: "Phone")
        app.voiceBackgroundJobSupervisor.attachLiveThread(originalThread)
        harness.coordinator.handleConnect(harness.spy)
        defer { harness.coordinator.handleDisconnect() }
        await harness.coordinator.waitForPresentation()
        harness.coordinator.liveCallStartGate = { app.laaStaffCallPlan = plan }
        await harness.coordinator.establishVoice(generation: harness.coordinator.connectionGeneration)
        XCTAssertEqual(app.laaStaffCallPlan, plan)
        XCTAssertEqual(app.voiceBackgroundJobSupervisor.liveThread, originalThread)
        XCTAssertNil(app.voiceCallRecorderProfileForTesting)
        XCTAssertFalse(app.isLocalLiveActive)

        let row = CarPlayChatRow(sessionID: "car-chat", storedSessionID: nil, title: "Car", detail: "")
        await harness.coordinator.performOpenChat(row, generation: harness.coordinator.connectionGeneration)
        XCTAssertNil(harness.coordinator.chosenChat)
        XCTAssertEqual(app.laaStaffCallPlan, plan)
        XCTAssertEqual(app.voiceBackgroundJobSupervisor.liveThread, originalThread)
        // The phone is still waiting on CallKit: the car has no call to end.
        harness.coordinator.endTapped()
        XCTAssertEqual(app.laaStaffCallPlan, plan)
        app.laaStaffCallPlan = nil
    }

    func testEmployeeWidgetUsesItsProfileAndTheSameCallKitPath() async {
        let suite = "LAAEmployeeCallWidget.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let dashboard = SavedDashboard(id: UUID(), label: "Test", normalizedURL: "https://example.com")
        let app = AppState(defaults: defaults, loadSavedConnection: false,
            dashboardRegistry: SavedDashboardRegistry(activeDashboardID: dashboard.id, dashboards: [dashboard]))
        app.connection = HermesConnection(baseUrl: "https://example.com", ticket: "test-ticket")
        app.isConnected = true
        app.setActiveProfileForTesting("laa-cto")
        offlineLocalLive(app)
        let kit = FakePlacedCallKit()
        let placed = makePlacedCallsForTesting(appState: app, kit: kit)
        let lease = WidgetLaunchLease(isCurrent: { true })
        let workspace = WidgetWorkspaceID(dashboardID: dashboard.id, profile: "laa-cto")
        let launch = Task { await app.openWidgetVoice(workspace: workspace, lease: lease) }
        for _ in 0..<1_000 where !placed.isWaitingForCallAudio { await Task.yield() }
        XCTAssertTrue(placed.isWaitingForCallAudio)
        XCTAssertEqual(app.laaStaffCallPlan?.profile, "laa-cto")
        XCTAssertEqual(app.laaStaffCallPlan?.engine, .localLive)
        let widgetPlan = app.laaStaffCallPlan
        app.noteBotChatSessionForTesting("morgan-chat", profile: "laa-cfo")
        app.activeSessionId = "morgan-chat"
        let control = LAAEmployeeVoiceControl()
        control.bind(app)
        let calls = LAAEmployeeCallCoordinator(control: control)
        XCTAssertFalse(app.isVoiceCallInProgress, "CallKit is still waiting for audio")
        XCTAssertEqual(LAAEmployeeCallAvailability.reason(appState: app, bridge: .paired, calls: calls),
                       "別の通話を終了してください")
        XCTAssertFalse(calls.startEmployeeConversation(app))
        XCTAssertNil(calls.snapshot)
        XCTAssertEqual(app.laaStaffCallPlan, widgetPlan)
        XCTAssertTrue(placed.isWaitingForCallAudio)
        kit.onPlacedCallStarted?()
        kit.onPlacedCallAudioActivated?()
        let outcome = await launch.value
        XCTAssertEqual(outcome, .handled)
        XCTAssertTrue(app.showLocalLiveSheet)
        app.closeLocalLiveConversation()
        XCTAssertNil(app.laaStaffCallPlan)
        kit.onPlacedCallEnded?(false)
    }

    func testGPTLiveModeRoutesGroupMenuAndWidgetCallsViaSubscriptionWithoutNoEngine() async throws {
        let suite = "LAAEmployeeCallGPTWidget.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let dashboard = SavedDashboard(id: UUID(), label: "Test", normalizedURL: "https://example.com")
        let app = AppState(defaults: defaults, loadSavedConnection: false,
            dashboardRegistry: SavedDashboardRegistry(activeDashboardID: dashboard.id, dashboards: [dashboard]))
        app.connection = HermesConnection(baseUrl: "https://example.com", ticket: "test-ticket")
        app.isConnected = true
        app.setActiveProfileForTesting("laa-cto")

        let now = Date()
        let iso = ISO8601DateFormatter()
        let makeUsagePage: (Double) throws -> LAAUsagePage = { remaining in
            let json = """
            {
              "items": [
                {
                  "id": "provider.codex.quota",
                  "kind": "quota",
                  "label": "ChatGPT Pro",
                  "value": \(remaining),
                  "unit": "percent",
                  "source": "codexbar-usage-proxy",
                  "observedAt": "\(iso.string(from: now))",
                  "availability": "available",
                  "stale": false,
                  "estimated": false,
                  "expired": false,
                  "detail": {
                    "freshUntil": "\(iso.string(from: now.addingTimeInterval(600)))",
                    "windows": [
                      {
                        "label": "Weekly",
                        "remainingPercent": \(remaining),
                        "resetsAt": "\(iso.string(from: now.addingTimeInterval(86_400)))",
                        "windowMinutes": 10080
                      }
                    ]
                  }
                }
              ],
              "nextCursor": null
            }
            """
            return try JSONDecoder().decode(LAAUsagePage.self, from: Data(json.utf8))
        }

        // Even with `gpt_live_api.enabled == false` (no OpenAI API key),
        // ChatGPT subscription routing succeeds when quota and 1.2 model match.
        let gptModeNoAPIKey = LAAStaffCallEngineConfig(
            order: [.gptLiveAPI, .localLive, .geminiLive],
            engines: [
                LAAStaffCallEngineName.localLive.rawValue: .init(enabled: true),
                LAAStaffCallEngineName.geminiLive.rawValue: .init(enabled: false),
                LAAStaffCallEngineName.gptLiveAPI.rawValue: .init(enabled: false, code: "key_reference_missing", model: "gpt-live-1.2"),
            ],
            mode: .gptLiveAPI
        )
        LAAStaffCallEngineStore.shared.persists = false
        LAAStaffCallEngineStore.shared.read = { gptModeNoAPIKey }
        LAAStaffCallEngineStore.shared.adopt(gptModeNoAPIKey)
        LAAStaffCallEngineStore.shared.readUsage = { try makeUsagePage(78) }
        app.gptLiveClient = GPTLiveClient(
            profile: { "laa-cto" },
            billing: { .subscription },
            request: { _, _, _, _ in
                ["ok": true, "auth": "subscription", "available": true, "model": "gpt-live-1.2", "voice": "marin"]
            }
        )

        // All 12 regular staff resolve to .gptSubscription; monetUncensored stays pinned to .localLive.
        let normalStaff: [LAAStaff] = [.monet, .cmo, .cfo, .cpo, .cto, .clo, .cso, .design, .researcher, .reviewer, .argus, .cro]
        for staff in normalStaff {
            let route = await app.laaStaffCallRoute(profile: "laa-\(staff.rawValue)", surface: .phone)
            XCTAssertEqual(route, .gptSubscription, "Expected .gptSubscription for laa-\(staff.rawValue)")
        }
        let uncensoredRoute = await app.laaStaffCallRoute(profile: "laa-monet-uncensored", surface: .phone)
        XCTAssertEqual(uncensoredRoute, .engine(.localLive))

        // openWidgetVoice (used by All Staff LAAGroupCallMenu and Widgets) must open the call screen
        // with a subscription-pinned plan rather than failing with .noEngine.
        let kit = FakePlacedCallKit()
        let placed = makePlacedCallsForTesting(appState: app, kit: kit)
        let lease = WidgetLaunchLease(isCurrent: { true })
        let workspace = WidgetWorkspaceID(dashboardID: dashboard.id, profile: "laa-cto")
        let launch = Task { await app.openWidgetVoice(workspace: workspace, lease: lease) }
        for _ in 0..<1_000 where !placed.isWaitingForCallAudio { await Task.yield() }
        XCTAssertTrue(placed.isWaitingForCallAudio)
        XCTAssertEqual(app.laaStaffCallPlan?.profile, "laa-cto")
        XCTAssertEqual(app.laaStaffCallPlan?.engine, .gptLive)
        XCTAssertEqual(app.laaStaffCallPlan?.route, .gptSubscription)
        XCTAssertTrue(app.laaStaffCallPlan?.usesGPTSubscription == true)
        kit.onPlacedCallStarted?()
        kit.onPlacedCallAudioActivated?()
        let outcome = await launch.value
        XCTAssertEqual(outcome, .handled)
        XCTAssertTrue(app.showGPTLiveSheet)
        app.closeGPTLiveConversation()
        XCTAssertNil(app.laaStaffCallPlan)
        kit.onPlacedCallEnded?(false)

        // When subscription quota is exhausted or host reports legacy model, fail closed with .noEngine
        // (never silently fall back to paid OpenAI API billing).
        LAAStaffCallEngineStore.shared.readUsage = { try makeUsagePage(0) }
        let exhaustedOutcome = await app.openWidgetVoice(workspace: workspace, lease: WidgetLaunchLease(isCurrent: { true }))
        XCTAssertEqual(exhaustedOutcome, .failed(LAAStaffCallError.noEngine.reason))
        XCTAssertNil(app.laaStaffCallPlan)

        LAAStaffCallEngineStore.shared.readUsage = { try makeUsagePage(78) }
        app.gptLiveClient = GPTLiveClient(
            profile: { "laa-cto" },
            billing: { .subscription },
            request: { _, _, _, _ in
                ["ok": true, "auth": "subscription", "available": true, "model": "gpt-live-1-codex", "voice": "marin"]
            }
        )
        let legacyOutcome = await app.openWidgetVoice(workspace: workspace, lease: WidgetLaunchLease(isCurrent: { true }))
        XCTAssertEqual(legacyOutcome, .failed(LAAStaffCallError.noEngine.reason))
        XCTAssertNil(app.laaStaffCallPlan)
    }

    func testPhoneOpenCannotTakeOrEndAPlanCreatedBeforeItsAsyncStart() async throws {
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let app = harness.appState
        app.setActiveProfileForTesting("default")
        app.noteBotChatSessionForTesting("morgan-chat", profile: "laa-cfo")
        app.activeSessionId = "morgan-chat"
        let kit = FakePlacedCallKit()
        _ = makePlacedCallsForTesting(appState: app, kit: kit)
        let control = LAAEmployeeVoiceControl()
        control.bind(app)
        let calls = LAAEmployeeCallCoordinator(control: control)
        XCTAssertTrue(calls.startEmployeeConversation(app))
        // The phone's Task has not run yet; a widget/Siri launch takes the
        // plan before that Task enters the real AppState host.
        let widgetPlan = try XCTUnwrap(app.laaEmployeeCallPlan(profile: "laa-cto"))
        app.laaStaffCallPlan = widgetPlan
        for _ in 0..<1_000 {
            if case .failed? = calls.snapshot?.phase { break }
            await Task.yield()
        }
        if case .failed? = calls.snapshot?.phase {} else {
            XCTFail("The later phone open must be rejected")
        }
        XCTAssertEqual(app.laaStaffCallPlan, widgetPlan)
        calls.end()
        XCTAssertEqual(app.laaStaffCallPlan, widgetPlan)
        XCTAssertEqual(kit.endRequests, 0)
        XCTAssertFalse(app.showLocalLiveSheet)
        kit.onPlacedCallEnded?(false)
        app.laaStaffCallPlan = nil
    }

    func testComposerUpdatesWhenAnEmployeePlanAppearsAndClears() async throws {
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let app = harness.appState
        let updates = ComposerUpdates(app)
        let initial = updates.inputs
        let appeared = expectation(description: "pending call makes the composer update")
        let first = updates.objectWillChange.sink { _ in appeared.fulfill() }
        app.laaStaffCallPlan = try XCTUnwrap(app.laaEmployeeCallPlan(profile: "laa-cto"))
        await fulfillment(of: [appeared], timeout: 5)
        first.cancel()
        XCTAssertNotEqual(updates.inputs, initial)
        let cleared = expectation(description: "cleared call makes the composer update")
        let second = updates.objectWillChange.sink { _ in cleared.fulfill() }
        app.laaStaffCallPlan = nil
        await fulfillment(of: [cleared], timeout: 5)
        second.cancel()
        XCTAssertEqual(updates.inputs, initial)
    }

    func testConsentCannotStartASecondCallWhileAWidgetPlanWaits() throws {
        // Gemini Live is the Mac's choice here: it asks before it may hear.
        useEngines(gemini: true)
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let previousConsent = LiveVoiceProviderConsent.isGranted(.geminiLive)
        LiveVoiceProviderConsent.setGranted(false, for: .geminiLive)
        defer { LiveVoiceProviderConsent.setGranted(previousConsent, for: .geminiLive) }
        let app = harness.appState
        app.noteBotChatSessionForTesting("morgan-chat", profile: "laa-cfo")
        app.activeSessionId = "morgan-chat"
        let control = LAAEmployeeVoiceControl()
        control.bind(app)
        let calls = LAAEmployeeCallCoordinator(control: control)
        XCTAssertTrue(calls.startEmployeeConversation(app))
        XCTAssertEqual(calls.consentRequest?.mode, .geminiLive)
        let widgetPlan = try XCTUnwrap(app.laaEmployeeCallPlan(profile: "laa-cto"))
        app.laaStaffCallPlan = widgetPlan
        calls.answerConsent(true)
        calls.consentDidDismiss()
        XCTAssertNil(calls.snapshot)
        XCTAssertEqual(app.laaStaffCallPlan, widgetPlan)
        app.laaStaffCallPlan = nil
    }

    func testActiveLiveCallAllowsBrowsingOtherProfileChatsOnSameDashboard() throws {
        let suite = "LAAEmployeeCallPlanTests.sameDashboardBrowse.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let dashboard = SavedDashboard(id: UUID(), label: "Test", normalizedURL: "https://example.com")
        let app = AppState(
            defaults: defaults,
            loadSavedConnection: false,
            dashboardRegistry: SavedDashboardRegistry(activeDashboardID: dashboard.id, dashboards: [dashboard])
        )
        let dashboardID = try XCTUnwrap(app.activeDashboardID)
        let otherDashboardID = UUID()
        app.setActiveProfileForTesting("laa-researcher")
        app.laaStaffCallPlan = try XCTUnwrap(app.laaEmployeeCallPlan(profile: "laa-researcher"))
        app.captureVoiceCallScope(engine: .localLive, isHaru: false)
        app.showLocalLiveSheet = true
        defer {
            app.closeLocalLiveConversation()
            app.laaStaffCallPlan = nil
        }

        XCTAssertTrue(app.isVoiceCallInProgress)
        XCTAssertTrue(app.hasProfileSwitchSurvivingVoiceCall)
        XCTAssertFalse(app.isVoiceCallBlockingProfileSwitch)

        let otherProfileChat = try XCTUnwrap(WidgetLaunchLink(
            action: .employeeChat,
            workspace: WidgetWorkspaceID(dashboardID: dashboardID, profile: "laa-cfo"),
            reference: nil
        ))
        XCTAssertFalse(app.voiceCallBlocksWidgetLink(otherProfileChat),
                       "same-dashboard employee chat navigation stays open during a live call")

        let secondCall = try XCTUnwrap(WidgetLaunchLink(
            action: .talk,
            workspace: WidgetWorkspaceID(dashboardID: dashboardID, profile: "laa-cfo"),
            reference: nil
        ))
        XCTAssertTrue(app.voiceCallBlocksWidgetLink(secondCall),
                      "starting a second concurrent call must still be blocked")

        let otherDashboardChat = try XCTUnwrap(WidgetLaunchLink(
            action: .employeeChat,
            workspace: WidgetWorkspaceID(dashboardID: otherDashboardID, profile: "laa-cfo"),
            reference: nil
        ))
        XCTAssertTrue(app.voiceCallBlocksWidgetLink(otherDashboardChat),
                      "switching to another Hermes dashboard must still be blocked during a call")
    }

    func testEffectiveVoiceThreadProfilePreservesStaffCallProfileAcrossProfileSwitch() throws {
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let app = harness.appState
        app.setActiveProfileForTesting("laa-researcher")
        app.activeSessionId = "fermi-session"
        app.laaStaffCallPlan = try XCTUnwrap(app.laaEmployeeCallPlan(profile: "laa-researcher"))
        defer { app.laaStaffCallPlan = nil }

        let thread = VoiceThreadTarget(
            runtimeSessionID: "fermi-session",
            storedSessionID: "fermi-stored",
            title: "Fermi",
            profile: nil
        )
        XCTAssertEqual(app.effectiveVoiceThreadProfile(thread), "laa-researcher")
        XCTAssertTrue(app.isOpenChat(thread))

        app.setActiveProfileForTesting("laa-cfo")
        XCTAssertEqual(app.effectiveVoiceThreadProfile(thread), "laa-researcher")
        XCTAssertFalse(app.isOpenChat(thread),
                       "another employee's workspace must not match the call's open chat")
    }

    func testVoiceCallScopePinsEmployeeAndDefaultLiveCallsAcrossProfileSwitch() async throws {
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let app = harness.appState
        app.isConnected = true
        app.connection = HermesConnection(baseUrl: "https://example.com", ticket: "test-ticket")
        app.setActiveProfileForTesting("default")
        app.activeSessionId = "default-call-chat"
        app.setLiveVoiceStyle(LiveVoiceStyle(greeting: "default-hi"), profile: "default")
        app.setLiveVoiceStyle(LiveVoiceStyle(greeting: "cfo-hi"), profile: "laa-cfo")

        // Non-staff ("default") live call: no laaStaffCallPlan, pinned via VoiceCallScope.
        app.captureVoiceCallScope(engine: .geminiLive, isHaru: false)
        app.showGeminiLiveSheet = true
        app.beginVoiceCallRecordingForTesting(engine: .geminiLive, turns: [])
        app.setLocalLiveOwnChatForTesting(VoiceThreadTarget(
            runtimeSessionID: "own-default",
            storedSessionID: "own-default-stored",
            title: "",
            profile: app.activeVoiceCallProfile
        ))
        defer {
            app.closeGeminiLiveConversation()
            app.closeLocalLiveConversation()
            app.closeLAAHaruCall(reason: .userEnded)
            app.laaStaffCallPlan = nil
        }

        let thread = VoiceThreadTarget(runtimeSessionID: "default-call-chat", storedSessionID: nil, title: "Default", profile: nil)
        XCTAssertEqual(app.activeVoiceCallScope?.profile, "default")
        XCTAssertEqual(app.activeVoiceCallScope?.engine, .geminiLive)
        XCTAssertEqual(app.activeVoiceCallScope?.dashboardID, app.activeDashboardID)
        XCTAssertEqual(app.activeVoiceCallProfile, "default")
        XCTAssertEqual(app.effectiveCallQueryProfile, "default")
        XCTAssertEqual(app.voiceCallRecorderProfileForTesting, "default")
        XCTAssertEqual(app.localLiveOwnChatForTesting?.profile, "default")
        XCTAssertEqual(app.effectiveVoiceThreadProfile(thread), "default")
        XCTAssertTrue(app.isOpenChat(thread))

        // Browse another profile on the same dashboard: every call-scoped reader stays pinned.
        app.setActiveProfileForTesting("laa-cfo")
        XCTAssertEqual(app.activeVoiceCallProfile, "default")
        XCTAssertEqual(app.laaStaffCallProfile, "default")
        XCTAssertEqual(app.effectiveCallQueryProfile, "default")
        XCTAssertEqual(app.voiceCallRecorderProfileForTesting, "default")
        XCTAssertEqual(app.localLiveOwnChatForTesting?.profile, "default")
        XCTAssertEqual(app.effectiveVoiceThreadProfile(thread), "default")
        XCTAssertEqual(app.liveVoiceStyle.greeting, "default-hi")
        XCTAssertFalse(app.isOpenChat(thread))

        // Closing Gemini Live clears VoiceCallScope and returns activeVoiceCallProfile to activeProfile.
        app.closeGeminiLiveConversation()
        XCTAssertNil(app.activeVoiceCallScope)
        XCTAssertNil(app.effectiveCallQueryProfile)
        XCTAssertEqual(app.activeVoiceCallProfile, "laa-cfo")

        XCTAssertNil(app.laaEmployeeCallPlan(profile: "laa-researcher", route: .haru(fallback: .localLive)))
        XCTAssertNil(app.activeVoiceCallScope)
    }

    func testSpokenApprovalsAndQuestionsIgnoreBrowsedNonCallChatCards() async throws {
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let app = harness.appState
        app.setActiveProfileForTesting("laa-researcher")
        app.laaStaffCallPlan = try XCTUnwrap(app.laaEmployeeCallPlan(profile: "laa-researcher"))
        app.captureVoiceCallScope(engine: .localLive, isHaru: false)
        app.showLocalLiveSheet = true
        let callThread = VoiceThreadTarget(
            runtimeSessionID: "fermi-call-session",
            storedSessionID: "fermi-call-stored",
            title: "Fermi",
            profile: "laa-researcher"
        )
        app.voiceBackgroundJobSupervisor.attachLiveThread(callThread)
        defer {
            app.closeLocalLiveConversation()
            app.laaStaffCallPlan = nil
        }

        // User browses Morgan's chat which has a pending approval card and a pending question card.
        app.setActiveProfileForTesting("laa-cfo")
        app.activeSessionId = "cfo-browsed-session"
        let approvalMessage = ChatMessage(
            id: "approval-cfo",
            role: .approval,
            content: "Run rm -rf?",
            timestamp: "t1",
            approval: ApprovalActivity(
                sessionId: "cfo-browsed-session",
                requestId: "req-cfo-1",
                command: "rm -rf /tmp/demo",
                description: "Delete folder",
                choices: ["once", "deny"],
                allowPermanent: false,
                smartDenied: false,
                status: .pending,
                choice: nil,
                error: nil
            )
        )
        let clarifyMessage = ChatMessage(
            id: "clarify-cfo",
            role: .clarify,
            content: "Deploy to prod?",
            timestamp: "t2",
            clarify: ClarifyActivity(
                requestId: "clarify-cfo-1",
                question: "Deploy to prod?",
                choices: [ClarifyChoice(label: "Yes", value: "yes"), ClarifyChoice(label: "No", value: "no")],
                status: .pending,
                answer: nil,
                error: nil
            )
        )
        app.messages = [approvalMessage, clarifyMessage]

        XCTAssertFalse(app.openChatMatchesActiveVoiceCall,
                       "browsed non-call profile chat must not match the active voice call")
        XCTAssertTrue(app.spokenApprovalsWaiting().chatApprovals.isEmpty,
                      "pending approval card in browsed chat must be ignored by spokenApprovalsWaiting")
        let approved = await app.answerWaitingBySpeech("yes")
        XCTAssertFalse(approved, "saying yes during a call must not approve a browsed chat's card")
        XCTAssertEqual(app.messages.first(where: { $0.id == "approval-cfo" })?.approval?.status, .pending)

        let answered = await app.answerQuestionBySpeech("1")
        XCTAssertFalse(answered, "speaking an answer must not answer a browsed chat's question card")
        XCTAssertEqual(app.messages.first(where: { $0.id == "clarify-cfo" })?.clarify?.questions.first?.status, .pending)

        // Same profile, but browsing a different chat than the attached call thread must also be ignored.
        app.setActiveProfileForTesting("laa-researcher")
        app.activeSessionId = "fermi-other-session"
        app.messages = [
            ChatMessage(
                id: "approval-other",
                role: .approval,
                content: "Other chat approval",
                timestamp: "t3",
                approval: ApprovalActivity(
                    sessionId: "fermi-other-session",
                    requestId: "req-other-1",
                    command: "echo hi",
                    description: "Other chat",
                    choices: ["once", "deny"],
                    allowPermanent: false,
                    smartDenied: false,
                    status: .pending,
                    choice: nil,
                    error: nil
                )
            )
        ]
        XCTAssertFalse(app.openChatMatchesActiveVoiceCall)
        XCTAssertTrue(app.spokenApprovalsWaiting().chatApprovals.isEmpty)

        // Returning to the call's own chat matches and surfaces its pending approval card.
        app.activeSessionId = "fermi-call-session"
        app.messages = [
            ChatMessage(
                id: "approval-call",
                role: .approval,
                content: "Call chat approval",
                timestamp: "t4",
                approval: ApprovalActivity(
                    sessionId: "fermi-call-session",
                    requestId: "req-call-1",
                    command: "echo call",
                    description: "Call chat",
                    choices: ["once", "deny"],
                    allowPermanent: false,
                    smartDenied: false,
                    status: .pending,
                    choice: nil,
                    error: nil
                )
            )
        ]
        XCTAssertTrue(app.openChatMatchesActiveVoiceCall)
        XCTAssertEqual(app.spokenApprovalsWaiting().chatApprovals, ["approval-call"])
    }

    func testBackgroundJobsAndVoiceReadStayPinnedToCallProfileAcrossProfileSwitch() async throws {
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let app = harness.appState
        app.isConnected = true
        app.connection = HermesConnection(baseUrl: "https://example.com", ticket: "test-ticket")
        app.profiles = ["default", "laa-researcher", "laa-cfo"]
        app.setActiveProfileForTesting("laa-researcher")
        app.laaStaffCallPlan = try XCTUnwrap(app.laaEmployeeCallPlan(profile: "laa-researcher"))
        app.captureVoiceCallScope(engine: .localLive, isHaru: false)
        app.showLocalLiveSheet = true
        app.beginVoiceCallRecordingForTesting(engine: .localLive, turns: [])
        defer {
            app.voiceResumeContextReaderForTesting = nil
            app.closeLocalLiveConversation()
            app.laaStaffCallPlan = nil
        }

        // Switch UI to another employee while call continues.
        app.setActiveProfileForTesting("laa-cfo")
        app.activeSessionId = "cfo-session"
        app.sessions = [
            SessionSummary(
                id: "cfo-session",
                storedSessionId: nil,
                alternateIds: [],
                title: "Morgan Private Budget",
                model: "Hermes",
                updatedLabel: "",
                profile: "laa-cfo",
                source: .chat,
                isActive: false,
                isArchived: false,
                lineageRootId: nil
            )
        ]

        // Background job created for the call must be remembered and tagged under laa-researcher, never laa-cfo.
        app.voiceBackgroundJobSupervisor.onJobSessionCreated?(["job-rt-1", "job-st-1"])
        XCTAssertEqual(app.voiceJobSessionIDsByProfile["laa-researcher"], ["job-rt-1", "job-st-1"])
        XCTAssertNil(app.voiceJobSessionIDsByProfile["laa-cfo"],
                     "jobs started by Fermi's call must not leak into Morgan's browsed workspace")
        let researcherKey = app.voiceHistoryKeyForTesting(profile: "laa-researcher")
        let cfoKey = app.voiceHistoryKeyForTesting(profile: "laa-cfo")
        XCTAssertEqual(app.voiceSessionTagsByKey[researcherKey]?["job-rt-1"]?.kind, .job)
        XCTAssertNotEqual(app.voiceSessionTagsByKey[researcherKey]?["job-rt-1"]?.parentTitle, "Morgan Private Budget")
        XCTAssertNil(app.voiceSessionTagsByKey[cfoKey]?["job-rt-1"])

        // Profile target resolution compares against the call's profile, not the browsed profile.
        XCTAssertEqual(app.voiceJobProfileTarget(named: "laa-researcher"), .active)
        XCTAssertEqual(app.voiceJobProfileTarget(named: "laa-cfo"), .other("laa-cfo"))
        XCTAssertEqual(app.effectiveCallQueryProfile, "laa-researcher")

        // readChatForVoice reads under the call's profile, not the browsed profile.
        var requestedReadProfile: String?
        app.voiceResumeContextReaderForTesting = { _, profile in
            requestedReadProfile = profile
            return VoiceResumeContext(summary: "Fermi Notes", recent: [])
        }
        let context = try await app.readChatForVoice("fermi-note-1")
        XCTAssertEqual(requestedReadProfile, "laa-researcher")
        XCTAssertEqual(context.summary, "Fermi Notes")
    }

    func testClientForVoiceRequestWaitsDuringProfileSwitchingWithoutSchedulingReconnect() async throws {
        var scheduledReconnects = 0
        let suite = "LAAEmployeeCallPlanTests.profileSwitchTransport.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = AppState(
            defaults: defaults,
            loadSavedConnection: false,
            reconnectScheduler: { _, _ in
                scheduledReconnects += 1
                return {}
            },
            reconnectExecutor: { _ in }
        )
        _ = app.handleScenePhase(.active)
        let connection = HermesConnection(baseUrl: "https://example.com", ticket: "test-ticket")
        let initialClient = HermesClient(connection: connection, profile: "laa-researcher")
        let switchedClient = HermesClient(connection: connection, profile: "laa-cfo")
        app.connection = connection
        app.client = initialClient
        app.isConnected = true
        app.setTurnStateForTesting(.synchronizing)
        app.setIsProfileSwitchingForTesting(true)
        app.voiceRequestConnectionWait = .seconds(10)

        XCTAssertTrue(app.voiceRequestWaitsForTransport,
                      "in-flight profile switch must cause voice RPCs to wait rather than race the swapping socket")

        var finished = false
        let request = Task { @MainActor () -> HermesClient? in
            defer { finished = true }
            return try? await app.clientForVoiceRequest()
        }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertFalse(finished, "clientForVoiceRequest must wait until isProfileSwitching settles")
        XCTAssertEqual(scheduledReconnects, 0, "waiting on switchProfile must not schedule a competing reconnect")

        app.client = switchedClient
        app.setIsProfileSwitchingForTesting(false)
        let resolved = await request.value
        XCTAssertTrue(resolved === switchedClient, "request should resume with the post-switch connected client")
        XCTAssertEqual(scheduledReconnects, 0)

        // If profile switch never finishes within timeout, clientForVoiceRequest fails closed with notConnected.
        app.setIsProfileSwitchingForTesting(true)
        app.voiceRequestConnectionWait = .milliseconds(100)
        do {
            _ = try await app.clientForVoiceRequest()
            XCTFail("timed-out profile switch must throw HermesError.notConnected")
        } catch HermesError.notConnected {
            // Expected.
        }
        app.setIsProfileSwitchingForTesting(false)
    }

    func testBlockingCallModesNotifierUpdateAndNewChatQueueGuardsStayIntact() throws {
        let suite = "LAAEmployeeCallPlanTests.blockingModes.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let dashboard = SavedDashboard(id: UUID(), label: "Test", normalizedURL: "https://example.com")
        let app = AppState(
            defaults: defaults,
            loadSavedConnection: false,
            dashboardRegistry: SavedDashboardRegistry(activeDashboardID: dashboard.id, dashboards: [dashboard])
        )
        let dashboardID = try XCTUnwrap(app.activeDashboardID)
        app.showLogin = false
        app.isConnected = true
        app.connection = HermesConnection(baseUrl: "https://example.com", ticket: "test-ticket")
        app.setActiveProfileForTesting("laa-researcher")
        let otherProfileLink = try XCTUnwrap(WidgetLaunchLink(
            action: .employeeChat,
            workspace: WidgetWorkspaceID(dashboardID: dashboardID, profile: "laa-cfo"),
            reference: nil
        ))

        // Live call: allows same-dashboard browsing & queueing New Chat while still blocking notifier plugin updates.
        app.laaStaffCallPlan = try XCTUnwrap(app.laaEmployeeCallPlan(profile: "laa-researcher"))
        app.captureVoiceCallScope(engine: .localLive, isHaru: false)
        app.showLocalLiveSheet = true
        app.isConnecting = true
        XCTAssertTrue(app.canTapNewChat, "same-dashboard New Chat queueing stays available during a surviving live call")
        XCTAssertNotNil(app.notifierPluginUpdateBlocker, "Hermes-restarting plugin updates remain blocked during a live call")
        XCTAssertFalse(app.canUpdateNotifierPlugin)
        app.isConnecting = false
        app.closeLocalLiveConversation()
        app.laaStaffCallPlan = nil

        // Classic voice blocks profile switch and New Chat queueing.
        app.showVoiceSheet = true
        app.isConnecting = true
        XCTAssertTrue(app.isVoiceCallInProgress)
        XCTAssertFalse(app.hasProfileSwitchSurvivingVoiceCall)
        XCTAssertTrue(app.isVoiceCallBlockingProfileSwitch)
        XCTAssertTrue(app.voiceCallBlocksWidgetLink(otherProfileLink))
        XCTAssertFalse(app.canTapNewChat)
        app.isConnecting = false
        app.showVoiceSheet = false

        // CarPlay blocks profile switch.
        app.setCarPlayVoiceSurfaceActive(true)
        XCTAssertTrue(app.isVoiceCallBlockingProfileSwitch)
        XCTAssertTrue(app.voiceCallBlocksWidgetLink(otherProfileLink))
        app.setCarPlayVoiceSurfaceActive(false)

        // Watch blocks profile switch.
        app.setWatchVoiceCallActive(true)
        XCTAssertTrue(app.isVoiceCallBlockingProfileSwitch)
        XCTAssertTrue(app.voiceCallBlocksWidgetLink(otherProfileLink))
        app.setWatchVoiceCallActive(false)

        // Native Hermes call blocks profile switch.
        app.isNativeHermesCallActive = true
        XCTAssertTrue(app.isVoiceCallBlockingProfileSwitch)
        XCTAssertTrue(app.voiceCallBlocksWidgetLink(otherProfileLink))
        app.isNativeHermesCallActive = false
    }
}

private final class PlanTestRPCTransport: HermesWebSocketTransport {
    let socket = PlanTestRPCSocket()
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

private final class PlanTestRPCSocket: HermesWebSocket, @unchecked Sendable {
    private struct Disconnected: Error {}
    private let lock = NSLock()
    private var _requests: [[String: Any]] = []
    private let stream = AsyncThrowingStream<URLSessionWebSocketTask.Message, Error>.makeStream()
    private lazy var iterator = stream.stream.makeAsyncIterator()

    var requests: [[String: Any]] { lock.withLock { _requests } }
    var methods: [String] { requests.compactMap { $0["method"] as? String } }
    var closeCode: URLSessionWebSocketTask.CloseCode { .invalid }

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

    func drop() { stream.continuation.finish(throwing: Disconnected()) }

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
}
#endif
