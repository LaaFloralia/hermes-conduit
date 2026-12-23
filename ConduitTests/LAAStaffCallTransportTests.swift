#if LAA_BUILD
import XCTest
@testable import Conduit

/// An employee's call keeps the chat connection coming back while the
/// phone is locked, and speaks as that employee from its first words
/// (owner, 2026-11-09: the call said "I'm ChatGPT", and after one request
/// every other one was answered with "not connected").
@MainActor
final class LAAStaffCallTransportTests: XCTestCase {
    private final class ReconnectRecorder {
        var scheduledDelays: [TimeInterval] = []
    }

    private func makeAppState(recorder: ReconnectRecorder) -> AppState {
        let defaults = makeScratchDefaults("LAAStaffCallTransportTests")
        let appState = AppState(
            defaults: defaults,
            loadSavedConnection: false,
            reconnectScheduler: { delay, _ in
                recorder.scheduledDelays.append(delay)
                return {}
            },
            reconnectExecutor: { _ in }
        )
        appState.connection = HermesConnection(baseUrl: "https://example.com", ticket: "test-ticket")
        appState.isConnected = false
        appState.isConnecting = false
        appState.reconnectJitter = { 1 }
        appState.deviceConditions = { DeviceConditions() }
        return appState
    }

    func testALiveCallOnALockedPhoneReconnectsADroppedSocket() {
        let recorder = ReconnectRecorder()
        let appState = makeAppState(recorder: recorder)
        appState.handleScenePhase(.background)
        appState.scheduleReconnect(immediately: true)
        XCTAssertTrue(recorder.scheduledDelays.isEmpty, "without a call, off screen still waits for the screen")

        appState.liveVoiceCallActiveForTesting = true
        appState.recoverTransportForCarPlayIfNeeded()
        XCTAssertEqual(recorder.scheduledDelays.count, 1, "the running call re-arms the reconnect")
    }

    func testACallRequestOffScreenWaitsForTheReconnectInsteadOfFailingAtOnce() async throws {
        let recorder = ReconnectRecorder()
        let appState = makeAppState(recorder: recorder)
        appState.handleScenePhase(.background)
        appState.liveVoiceCallActiveForTesting = true
        appState.isConnecting = true
        appState.voiceRequestConnectionWait = .seconds(30)
        let client = HermesClient(
            connection: HermesConnection(baseUrl: "https://example.com", ticket: "test-ticket"),
            profile: "laa-monet"
        )
        appState.client = client

        var finished = false
        let request = Task { @MainActor () -> HermesClient? in
            defer { finished = true }
            return try? await appState.clientForVoiceRequest()
        }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertFalse(finished, "the request waits for the connection to come back")

        appState.isConnected = true
        appState.isConnecting = false
        let resolved = await request.value
        XCTAssertTrue(resolved === client)
    }

    func testEveryEmployeeCallNamesTheEmployeeAndGreetsByName() throws {
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let app = harness.appState
        app.setActiveProfileForTesting("default")
        XCTAssertNil(app.laaStaffCallStaff, "a workspace call is unchanged")
        XCTAssertNil(app.liveVoiceStyle.greeting)

        for staff in LAAStaff.allCases where staff.supportsCalls {
            app.laaStaffCallPlan = try XCTUnwrap(app.laaEmployeeCallPlan(profile: "laa-\(staff.rawValue)"))
            // The words that lead the call's instructions on every engine.
            let identity = try XCTUnwrap(app.laaStaffCallStaff?.callIdentity)
            XCTAssertTrue(identity.hasPrefix("[LAA employee call. You are \(staff.name), \(staff.role) at LAA"), staff.name)
            XCTAssertTrue(identity.contains("Never call yourself Gemini, ChatGPT"))
            XCTAssertEqual(app.liveVoiceStyle.greeting, "社長、\(staff.name)です。")
            XCTAssertTrue(app.liveVoiceStyle.openingPrompt?.contains("Say: \"社長、\(staff.name)です。\"") == true)
        }
        app.laaStaffCallPlan = nil
        XCTAssertNil(app.liveVoiceStyle.greeting)
    }

    func testTheEmployeeIsToldWhoTheyAreBeforeTheGreetingOnEverySession() async {
        let session = FakeGPTLiveSessionControl()
        session.briefingApplied = true
        let client = FakeGPTLiveClient()
        let jobs = FakeVoiceJobBackend()
        let controller = GPTLiveConversationController(
            makeSession: { session },
            availability: { try await client.availability() },
            briefing: { "[rules]" },
            openingPrompt: { "[greet]" },
            supervisor: VoiceBackgroundJobSupervisor(backend: jobs.backend, pollInterval: .seconds(3_600)),
            requestPermission: { true },
            headsetMute: HeadsetMicrophoneMute(system: FakeSystemInputMute())
        )
        controller.callIdentity = { LAAStaff.cto.callIdentity }
        await controller.start()
        session.becomeReady()
        XCTAssertEqual(session.appended.map(\.channel), [.commentary, .speakable])
        XCTAssertTrue(session.appended.first?.text.contains("You are Ada, \(LAAStaff.cto.role) at LAA") == true)
        XCTAssertEqual(session.appended.last?.text, "[greet]")
        session.becomeReady()
        XCTAssertEqual(session.appended.count, 3, "a new session hears it again, the greeting stays once per call")
        XCTAssertEqual(session.appended.last?.channel, .commentary)
        controller.stop()
    }

    func testAJapaneseTurnThatOnlySaysItIsCheckingClaimsTheRequest() {
        for said in ["了解です、確認します。", "はい、Macで確認しますね。少しお待ちください。", "はい、Macで確認してお伝えしますね。",
                     "承知しました。調べてみます。", "少々お待ちください。"] {
            XCTAssertTrue(GPTLiveConversationController.claimsToSendToHermes(said), said)
        }
        for said in ["確認しましょうか？", "確認しました。問題ありません。", "今日は2025年12月19日、金曜日です。",
                     "Adaです。LAAのCTOを担当しています。", "Macで確認しますか", "それはできません。",
                     "はい、社長。ご用件をどうぞ。"] {
            XCTAssertFalse(GPTLiveConversationController.claimsToSendToHermes(said), said)
        }
    }

    func testAGreetingTheOwnerSetForTheEmployeeStillWins() throws {
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let app = harness.appState
        app.setActiveProfileForTesting("default")
        app.setLiveVoiceStyle(LiveVoiceStyle(greeting: "お疲れさまです、Adaです"), profile: "laa-cto")
        app.laaStaffCallPlan = try XCTUnwrap(app.laaEmployeeCallPlan(profile: "laa-cto"))
        XCTAssertEqual(app.liveVoiceStyle.greeting, "お疲れさまです、Adaです")
        app.laaStaffCallPlan = nil
    }
}
#endif

#if LAA_BUILD
/// Writes the instructions an employee call sends, for the headless call
/// check in the work folder. Runs only when that folder is named.
@MainActor
final class LAAStaffCallBriefingDumpTests: XCTestCase {
    func testDumpEmployeeBriefings() throws {
        guard let folder = ProcessInfo.processInfo.environment["LAA_BRIEFING_DUMP_DIR"] else {
            throw XCTSkip("no dump folder")
        }
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let app = harness.appState
        for profile in ["laa-monet", "laa-cfo", "laa-cto"] {
            let persona = try String(contentsOfFile: "\(folder)/persona-\(profile).txt", encoding: .utf8)
            app.laaStaffCallPlan = try XCTUnwrap(app.laaEmployeeCallPlan(profile: profile))
            // What leads the call on every engine: who answers, then the
            // employee's SOUL as the call speaks it.
            let identity = try XCTUnwrap(app.laaStaffCallStaff?.callIdentity)
            try (identity + LAASpokenWords.strip(persona)).write(toFile: "\(folder)/briefing-\(profile).txt", atomically: true, encoding: .utf8)
            try (app.liveVoiceStyle.greeting ?? "").write(toFile: "\(folder)/greeting-\(profile).txt", atomically: true, encoding: .utf8)
            try (app.liveVoiceStyle.openingPrompt ?? "").write(toFile: "\(folder)/opening-\(profile).txt", atomically: true, encoding: .utf8)
        }
        app.laaStaffCallPlan = nil
    }
}
#endif
