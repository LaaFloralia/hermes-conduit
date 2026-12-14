#if LAA_BUILD
import Foundation
import XCTest
@testable import Conduit

/// Regression tests pinning LAA call voice routing, non-contamination, prewarm gating,
/// and call-start trace marks without touching any production Bridge or Hermes host.
@MainActor
final class LAACallVoiceRouteTests: XCTestCase {
    private let epoch = "voice-route-epoch"

    // MARK: - Voice Turn Marking & Non-Contamination

    func testLocalLiveBothPathsSendVoiceTurnWhileTypedTurnDoesNot() async throws {
        let suite = "LAACallVoiceRouteTests.bothPaths.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let (client, socket) = try await connect(profile: "laa-monet", capabilities: ["laa_voice_prepare": true])
        defer { client.disconnect() }

        let app = makeAppState(defaults: defaults, client: client, profile: "laa-monet", sessionID: "sess-open")
        app.laaApplyChatModelReport(sessionID: "sess-open", model: "gemini-4-neon", provider: "laa-agy", effort: "high")
        app.laaStaffCallPlan = LAAEmployeeCallPlan.make(profile: "laa-monet", engine: .localLive, savedVoice: nil)

        let beforeShown = app.laaChatRuntime.shown(for: ["sess-open"])
        XCTAssertEqual(beforeShown.model, "gemini-4-neon")
        XCTAssertEqual(beforeShown.effort, "high")

        // 1) Open-chat composer path (`chat.runtimeID == app.activeSessionId`)
        app.voiceBackgroundJobSupervisor.attachLiveThread(
            VoiceThreadTarget(runtimeSessionID: "sess-open", storedSessionID: "stored-open", title: "Monet", profile: nil)
        )
        app.localLiveTurns.start(turnID: "turn-open", text: "今日の予定を教えて")
        let openSubmit = try await waitForRequest("prompt.submit", socket, occurrence: 1)
        let openParams = try XCTUnwrap(openSubmit["params"] as? [String: Any])
        XCTAssertEqual(openParams["session_id"] as? String, "sess-open")
        XCTAssertEqual(openParams["surface"] as? String, AppState.spokenPromptSurface)
        XCTAssertEqual(openParams["voice_turn"] as? Bool, true)
        try socket.reply(openSubmit, ["status": "streaming"])
        let openComplete = StreamEvent.messageComplete(sessionId: "sess-open", messageId: "m1", content: "了解です。", reasoning: nil)
        app.handleStreamEvent(openComplete)
        app.localLiveTurns.observe(openComplete)

        // 2) Background path (`chat.runtimeID != app.activeSessionId`)
        app.voiceBackgroundJobSupervisor.attachLiveThread(
            VoiceThreadTarget(runtimeSessionID: "sess-bg", storedSessionID: "stored-bg", title: "Monet BG", profile: nil)
        )
        let responder = Task { @MainActor in
            var answered = Set<Int>()
            while !Task.isCancelled {
                for req in socket.requests {
                    guard let id = req["id"] as? Int, !answered.contains(id),
                          let method = req["method"] as? String else { continue }
                    switch method {
                    case "session.active_list":
                        answered.insert(id)
                        try? socket.reply(req, [
                            "sessions": [[
                                "id": "sess-bg",
                                "session_key": "stored-bg",
                                "status": "idle"
                            ]]
                        ])
                    case "prompt.submit":
                        if let params = req["params"] as? [String: Any],
                           params["session_id"] as? String == "sess-bg" {
                            answered.insert(id)
                            try? socket.reply(req, ["status": "streaming"])
                        }
                    default:
                        continue
                    }
                }
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        defer { responder.cancel() }

        app.localLiveTurns.start(turnID: "turn-bg", text: "別の話を確認して")
        let bgSubmit = try await waitForRequest("prompt.submit", socket, occurrence: 2)
        let bgParams = try XCTUnwrap(bgSubmit["params"] as? [String: Any])
        XCTAssertEqual(bgParams["session_id"] as? String, "sess-bg")
        XCTAssertEqual(bgParams["surface"] as? String, AppState.spokenPromptSurface)
        XCTAssertEqual(bgParams["voice_turn"] as? Bool, true)
        app.localLiveTurns.observe(.messageComplete(sessionId: "sess-bg", messageId: "m2", content: "確認しました。", reasoning: nil))

        // 3) Typed turn must NOT carry `voice_turn` or `surface: voice-live`
        let typedTask = Task { await app.submitComposer(text: "通常のテキスト入力です") }
        let typedSubmit = try await waitForRequest("prompt.submit", socket, occurrence: 3)
        let typedParams = try XCTUnwrap(typedSubmit["params"] as? [String: Any])
        XCTAssertEqual(typedParams["session_id"] as? String, "sess-open")
        XCTAssertNil(typedParams["voice_turn"])
        XCTAssertNil(typedParams["surface"])
        try socket.reply(typedSubmit, ["status": "streaming"])
        _ = await typedTask.value
        app.handleStreamEvent(.messageComplete(sessionId: "sess-open", messageId: "m3", content: "承知しました。", reasoning: nil))

        // Non-contamination invariants
        assertNoModelMutationRPCs(in: socket)
        let afterShown = app.laaChatRuntime.shown(for: ["sess-open"])
        XCTAssertEqual(app.runtime.model, "gemini-4-neon")
        XCTAssertEqual(app.runtime.provider, "laa-agy")
        XCTAssertEqual(app.runtime.reasoningEffort, "high")
        XCTAssertEqual(afterShown.model, beforeShown.model)
        XCTAssertEqual(afterShown.effort, beforeShown.effort)
    }

    func testCallLifecycleNormalEndAndAbnormalDropNeverMutateChatModelOrIssueConfigSet() async throws {
        let suite = "LAACallVoiceRouteTests.lifecycle.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let (client, socket) = try await connect(profile: "laa-cto", capabilities: ["laa_voice_prepare": true])
        defer { client.disconnect() }

        let app = makeAppState(defaults: defaults, client: client, profile: "laa-cto", sessionID: "sess-cto")
        app.localLiveClient = offlineLocalLiveClient()
        app.laaApplyChatModelReport(sessionID: "sess-cto", model: "claude-opus-5-5", provider: "claude-code", effort: "medium")

        let beforeShown = app.laaChatRuntime.shown(for: ["sess-cto"])
        let thread = VoiceThreadTarget(runtimeSessionID: "sess-cto", storedSessionID: "stored-cto", title: "CTO", profile: nil)

        // Cycle 1: Call start (with prewarm) -> spoken turn -> normal end
        let plan1 = try XCTUnwrap(LAAEmployeeCallPlan.make(profile: "laa-cto", engine: .localLive, savedVoice: nil))
        app.laaStaffCallPlan = plan1
        app.voiceBackgroundJobSupervisor.attachLiveThread(thread)
        let prewarm1 = app.scheduleLAALocalLivePrewarmIfNeeded()
        XCTAssertNotNil(prewarm1)
        let prepareReq1 = try await waitForRequest("laa.voice.prepare", socket, occurrence: 1)
        let prepareParams1 = try XCTUnwrap(prepareReq1["params"] as? [String: Any])
        XCTAssertEqual(prepareParams1["session_id"] as? String, "sess-cto")
        try socket.reply(prepareReq1, ["prepared": true])
        await prewarm1?.value

        // Calling again for the same call plan must be a no-op (once per call)
        XCTAssertNil(app.scheduleLAALocalLivePrewarmIfNeeded())

        app.localLiveTurns.start(turnID: "t1", text: "状況を教えて")
        let submit1 = try await waitForRequest("prompt.submit", socket, occurrence: 1)
        XCTAssertEqual((submit1["params"] as? [String: Any])?["voice_turn"] as? Bool, true)
        try socket.reply(submit1, ["status": "streaming"])
        let complete1 = StreamEvent.messageComplete(sessionId: "sess-cto", messageId: "m1", content: "問題ありません。", reasoning: nil)
        app.handleStreamEvent(complete1)
        app.localLiveTurns.observe(complete1)

        // Normal end
        app.closeLocalLiveConversation()
        XCTAssertNil(app.laaStaffCallPlan)
        assertNoModelMutationRPCs(in: socket)
        XCTAssertEqual(app.runtime.model, "claude-opus-5-5")
        XCTAssertEqual(app.runtime.provider, "claude-code")
        XCTAssertEqual(app.runtime.reasoningEffort, "medium")
        XCTAssertEqual(app.laaChatRuntime.shown(for: ["sess-cto"]).model, beforeShown.model)
        XCTAssertEqual(app.laaChatRuntime.shown(for: ["sess-cto"]).effort, beforeShown.effort)

        // Cycle 2: Call start -> spoken turn -> abnormal drop mid-reply
        let plan2 = try XCTUnwrap(LAAEmployeeCallPlan.make(profile: "laa-cto", engine: .localLive, savedVoice: nil))
        app.laaStaffCallPlan = plan2
        app.voiceBackgroundJobSupervisor.attachLiveThread(thread)
        app.localLiveTurns.start(turnID: "t2", text: "ビルドはどうなってる")
        let submit2 = try await waitForRequest("prompt.submit", socket, occurrence: 2)
        XCTAssertEqual((submit2["params"] as? [String: Any])?["voice_turn"] as? Bool, true)
        try socket.reply(submit2, ["status": "streaming"])

        // Abnormal drop before messageComplete arrives
        app.localLiveTurns.dropTurn()
        socket.drop()
        app.closeLocalLiveConversation()

        assertNoModelMutationRPCs(in: socket)
        XCTAssertEqual(app.runtime.model, "claude-opus-5-5")
        XCTAssertEqual(app.runtime.provider, "claude-code")
        XCTAssertEqual(app.runtime.reasoningEffort, "medium")
        XCTAssertEqual(app.laaChatRuntime.shown(for: ["sess-cto"]).model, beforeShown.model)
        XCTAssertEqual(app.laaChatRuntime.shown(for: ["sess-cto"]).effort, beforeShown.effort)
    }

    func testVoiceTurn4000RefusalResendsOnceWithoutKeyAndDoesNotRetryAgain() async throws {
        // Case A: 4000 on first voice turn -> resends once without voice_turn -> succeeds;
        // subsequent voice turns omit voice_turn directly without retry.
        do {
            let (client, socket) = try await connect(profile: "laa-monet")
            defer { client.disconnect() }

            let send1 = Task {
                try await client.sendPrompt("sess-1", text: "もしもし", surface: AppState.spokenPromptSurface, voiceTurn: true)
            }
            let first = try await waitForRequest("prompt.submit", socket, occurrence: 1)
            let firstParams = try XCTUnwrap(first["params"] as? [String: Any])
            XCTAssertEqual(firstParams["voice_turn"] as? Bool, true)
            XCTAssertEqual(firstParams["surface"] as? String, AppState.spokenPromptSurface)

            try socket.deliver([
                "jsonrpc": "2.0",
                "id": try XCTUnwrap(first["id"]),
                "error": [
                    "code": 4000,
                    "message": "invalid params for prompt.submit: voice_turn: Extra inputs are not permitted"
                ]
            ])

            let resend = try await waitForRequest("prompt.submit", socket, occurrence: 2)
            let resendParams = try XCTUnwrap(resend["params"] as? [String: Any])
            XCTAssertNil(resendParams["voice_turn"])
            XCTAssertEqual(resendParams["surface"] as? String, AppState.spokenPromptSurface)
            try socket.reply(resend, ["status": "streaming"])
            let outcome = try await send1.value
            XCTAssertEqual(outcome, .accepted)

            let send2 = Task {
                try await client.sendPrompt("sess-1", text: "次のお願い", surface: AppState.spokenPromptSurface, voiceTurn: true)
            }
            let third = try await waitForRequest("prompt.submit", socket, occurrence: 3)
            XCTAssertNil((third["params"] as? [String: Any])?["voice_turn"])
            try socket.reply(third, ["status": "streaming"])
            _ = try await send2.value
            XCTAssertEqual(socket.methods.filter { $0 == "prompt.submit" }.count, 3)
            assertNoModelMutationRPCs(in: socket)
        }

        // Case B: If the single resend ALSO fails with 4000, it must NOT retry a third time.
        do {
            let (client, socket) = try await connect(profile: "laa-monet")
            defer { client.disconnect() }

            let send = Task {
                try await client.sendPrompt("sess-2", text: "テスト", surface: AppState.spokenPromptSurface, voiceTurn: true)
            }
            let first = try await waitForRequest("prompt.submit", socket, occurrence: 1)
            XCTAssertEqual((first["params"] as? [String: Any])?["voice_turn"] as? Bool, true)
            try socket.deliver([
                "jsonrpc": "2.0",
                "id": try XCTUnwrap(first["id"]),
                "error": [
                    "code": 4000,
                    "message": "invalid params for prompt.submit: voice_turn: Extra inputs are not permitted"
                ]
            ])

            let second = try await waitForRequest("prompt.submit", socket, occurrence: 2)
            XCTAssertNil((second["params"] as? [String: Any])?["voice_turn"])
            try socket.deliver([
                "jsonrpc": "2.0",
                "id": try XCTUnwrap(second["id"]),
                "error": [
                    "code": 4000,
                    "message": "invalid params for prompt.submit: voice_turn: Extra inputs are not permitted"
                ]
            ])

            do {
                _ = try await send.value
                XCTFail("Expected second 4000 refusal to throw instead of retrying again")
            } catch let rpcError as RpcError {
                XCTAssertEqual(rpcError.code, 4000)
            }
            try await Task.sleep(for: .milliseconds(30))
            XCTAssertEqual(socket.methods.filter { $0 == "prompt.submit" }.count, 2)
            assertNoModelMutationRPCs(in: socket)
        }
    }

    func testOffscreenDialAndTurnShareResolutionAndDoNotAwaitSurfaceOrPrepare() async throws {
        for busy in [false, true] {
            let suite = "LAACallVoiceRouteTests.binding.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let (client, socket) = try await connect(profile: "laa-cto", capabilities: ["laa_voice_prepare": true])
            defer { client.disconnect() }
            let app = makeAppState(defaults: defaults, client: client, profile: "laa-cto", sessionID: "other")
            app.laaStaffCallPlan = app.laaEmployeeCallPlan(profile: "laa-cto", engine: .localLive)
            app.voiceBackgroundJobSupervisor.attachLiveThread(.init(runtimeSessionID: "old", storedSessionID: "key", title: "", profile: "laa-cto"))
            var reports = 0
            app.turnSurfaceSender = { _ in reports += 1; try await Task.sleep(for: .seconds(5)) }
            let preparing = try XCTUnwrap(app.scheduleLAALocalLivePrewarmIfNeeded())
            let active = try await waitForRequest("session.active_list", socket)
            app.localLiveTurns.start(turnID: "one", text: "test")
            let start = ContinuousClock.now
            try socket.reply(active, ["sessions": [["id": "resolved", "session_key": "key", "status": busy ? "working" : "idle"]]])
            let prepare = try await waitForRequest("laa.voice.prepare", socket)
            let submit = try await waitForRequest("prompt.submit", socket)
            XCTAssertLessThan(start.duration(to: .now), .milliseconds(500))
            XCTAssertEqual(socket.methods.filter { $0 == "session.active_list" }.count, 1)
            XCTAssertEqual((prepare["params"] as? [String: Any])?["session_id"] as? String, "resolved")
            let params = try XCTUnwrap(submit["params"] as? [String: Any])
            XCTAssertEqual(params["session_id"] as? String, "resolved")
            XCTAssertEqual(params["voice_turn"] as? Bool, true)
            XCTAssertEqual(params["surface"] as? String, AppState.spokenPromptSurface)
            XCTAssertEqual(params["queued"] as? Bool ?? false, busy)
            try await wait { reports == 1 }
            try socket.reply(prepare, ["prepared": true])
            try socket.reply(submit, ["status": busy ? "queued" : "streaming"])
            await preparing.value
            app.localLiveTurns.reset()
            // A later turn reads runtime identity AND busy in one fresh RPC,
            // so rotation cannot send to the old runtime.
            app.localLiveTurns.start(turnID: "two", text: "again")
            let refresh = try await waitForRequest("session.active_list", socket, occurrence: 2)
            try socket.reply(refresh, ["sessions": [["id": "rotated", "session_key": "key", "status": "idle"]]])
            let rotated = try await waitForRequest("prompt.submit", socket, occurrence: 2)
            XCTAssertEqual((rotated["params"] as? [String: Any])?["session_id"] as? String, "rotated")
            XCTAssertEqual(socket.methods.filter { $0 == "session.active_list" }.count, 2)
            try socket.reply(rotated, ["status": "streaming"])
            app.localLiveTurns.reset()
            // A reconnect cannot inherit the old runtime, even under the same plan.
            app.isConnected = false
            app.isConnected = true
            let second = try XCTUnwrap(app.scheduleLAALocalLivePrewarmIfNeeded())
            let newRead = try await waitForRequest("session.active_list", socket, occurrence: 3)
            app.laaStaffCallPlan = nil
            try socket.reply(newRead, ["sessions": [["id": "dead", "session_key": "key", "status": "idle"]]])
            await second.value
            XCTAssertEqual(socket.methods.filter { $0 == "laa.voice.prepare" }.count, 1)
        }
    }

    func testBridgeHintRequiresLiveReadApprovedSlotAndCommittedLocalRoute() async throws {
        let store = LAAStaffCallEngineStore(read: { .fallback })
        store.persists = false
        var hints: [LAAStaffCallEngineStore.Prewarm] = []
        store.sendLocalPrewarm = { hints.append($0) }
        let local = try XCTUnwrap(LAAEmployeeCallPlan.make(profile: "laa-cto", engine: .localLive, savedVoice: nil))
        XCTAssertNil(store.prewarmLocalSpeech(local))
        await store.refresh()
        XCTAssertNil(LAAEmployeeCallPlan.make(profile: "laa-monet-dots", engine: .localLive, savedVoice: nil))
        let uncensored = try XCTUnwrap(LAAEmployeeCallPlan.make(profile: "laa-monet-uncensored", engine: .localLive, savedVoice: nil))
        XCTAssertNil(store.prewarmLocalSpeech(uncensored))
        for name in ["cmo", "cpo", "clo"] {
            let plan = try XCTUnwrap(LAAEmployeeCallPlan.make(profile: "laa-" + name, engine: .localLive, savedVoice: nil))
            await store.prewarmLocalSpeech(plan)?.value
        }
        XCTAssertEqual(hints.map(\.voiceSlot), ["cmo", "cpo", "clo"])
        hints.removeAll()
        let haru = try XCTUnwrap(LAAEmployeeCallPlan.make(profile: "laa-cto", route: .haru(fallback: .localLive), savedVoice: nil))
        XCTAssertNil(store.prewarmLocalSpeech(haru))
        let fallback = try XCTUnwrap(haru.fallingBackFromHaru(savedVoice: nil))
        await store.prewarmLocalSpeech(fallback)?.value
        XCTAssertEqual(hints, [.init(profile: "laa-cto", voiceSlot: "cto", callId: haru.id)])
        store.read = { throw URLError(.timedOut) }
        await store.refresh()
        XCTAssertNil(store.prewarmLocalSpeech(local))
    }

    func testEngineStoreRefreshCachesWithinTTLCoalescesConcurrentAndSupportsForce() async throws {
        let suite = "LAACallVoiceRouteTests.engineTTL.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var current = Date(timeIntervalSinceReferenceDate: 900_000_000)
        var reads = 0
        var shouldFail = true
        let liveConfig = LAAStaffCallEngineConfig(
            order: [.geminiLive, .localLive],
            engines: [
                LAAStaffCallEngineName.geminiLive.rawValue: .init(enabled: true),
                LAAStaffCallEngineName.localLive.rawValue: .init(enabled: true),
            ]
        )
        let store = LAAStaffCallEngineStore(defaults: defaults, now: { current }, read: {
            reads += 1
            if shouldFail { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(40))
            return liveConfig
        })
        store.persists = false

        // 1) Failed read does not populate TTL cache.
        await store.refresh()
        XCTAssertEqual(reads, 1)
        XCTAssertFalse(store.lastRefreshSucceeded)

        // 2) Concurrent refresh calls coalesce into a single in-flight read (single-flight).
        shouldFail = false
        async let first = store.refresh()
        async let second = store.refresh()
        let (c1, c2) = await (first, second)
        XCTAssertEqual(reads, 2, "concurrent refresh calls must share one in-flight read")
        XCTAssertEqual(c1, liveConfig)
        XCTAssertEqual(c2, liveConfig)
        XCTAssertTrue(store.lastRefreshSucceeded)

        // 3) Within TTL, another non-forced refresh returns cached config without re-reading.
        current = current.addingTimeInterval(LAAStaffCallEngineStore.refreshTTL - 1)
        let cached = await store.refresh()
        XCTAssertEqual(reads, 2, "refresh within TTL must return cached config")
        XCTAssertEqual(cached, liveConfig)

        // 4) Force refresh bypasses TTL.
        _ = await store.refresh(force: true)
        XCTAssertEqual(reads, 3, "force refresh must bypass TTL")

        // 5) Advancing past TTL triggers a fresh read.
        current = current.addingTimeInterval(LAAStaffCallEngineStore.refreshTTL + 1)
        _ = await store.refresh()
        XCTAssertEqual(reads, 4, "refresh after TTL expiry must re-read")

        // 6) Swapping `read` invalidates TTL immediately.
        store.read = {
            reads += 1
            return .fallback
        }
        let swapped = await store.refresh()
        XCTAssertEqual(reads, 5, "replacing read closure must invalidate TTL cache")
        XCTAssertEqual(swapped, .fallback)
    }

    // MARK: - Prewarm Flag Gating & Engine Exclusions

    func testVoicePrepareFlagGatingAndExclusions() async throws {
        let suite = "LAACallVoiceRouteTests.prewarm.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // 1) Flag absent -> never calls laa.voice.prepare
        let (noFlagClient, noFlagSocket) = try await connect(profile: "laa-monet", capabilities: [:])
        XCTAssertFalse(noFlagClient.laaHasVoicePrepare)
        let appNoFlag = makeAppState(defaults: defaults, client: noFlagClient, profile: "laa-monet", sessionID: "sess-1")
        appNoFlag.laaStaffCallPlan = LAAEmployeeCallPlan.make(profile: "laa-monet", engine: .localLive, savedVoice: nil)
        appNoFlag.voiceBackgroundJobSupervisor.attachLiveThread(
            VoiceThreadTarget(runtimeSessionID: "sess-1", storedSessionID: "stored-1", title: "Monet", profile: nil)
        )
        XCTAssertNil(appNoFlag.scheduleLAALocalLivePrewarmIfNeeded())
        let directNil = try await noFlagClient.prepareVoiceSession("sess-1")
        XCTAssertNil(directNil)
        XCTAssertFalse(noFlagSocket.methods.contains("laa.voice.prepare"))
        noFlagClient.disconnect()

        // 2) Flag present -> excluded for Haru Live, Gemini Live, and Local Live without attached chat
        let (client, socket) = try await connect(profile: "laa-monet", capabilities: ["laa_voice_prepare": true])
        XCTAssertTrue(client.laaHasVoicePrepare)
        let app = makeAppState(defaults: defaults, client: client, profile: "laa-monet", sessionID: "sess-2")
        let thread = VoiceThreadTarget(runtimeSessionID: "sess-2", storedSessionID: "stored-2", title: "Monet", profile: nil)

        // No chat attached yet
        app.laaStaffCallPlan = LAAEmployeeCallPlan.make(profile: "laa-monet", engine: .localLive, savedVoice: nil)
        app.voiceBackgroundJobSupervisor.detachLiveThread()
        XCTAssertNil(app.scheduleLAALocalLivePrewarmIfNeeded())

        // Haru Live (even with attached chat)
        app.voiceBackgroundJobSupervisor.attachLiveThread(thread)
        app.laaStaffCallPlan = LAAEmployeeCallPlan.make(profile: "laa-monet", route: .haru(fallback: .localLive), savedVoice: nil)
        XCTAssertNil(app.scheduleLAALocalLivePrewarmIfNeeded())

        // Gemini Live (even with attached chat)
        app.laaStaffCallPlan = LAAEmployeeCallPlan.make(profile: "laa-monet", engine: .geminiLive, savedVoice: nil)
        XCTAssertNil(app.scheduleLAALocalLivePrewarmIfNeeded())

        try await Task.sleep(for: .milliseconds(30))
        XCTAssertFalse(socket.methods.contains("laa.voice.prepare"))

        // Local Live with attached chat -> sends once, records sanitized trace mark, ignores skip outcome
        LiveCallTrace.shared.begin("Local Live")
        app.laaStaffCallPlan = LAAEmployeeCallPlan.make(profile: "laa-monet", engine: .localLive, savedVoice: nil)
        let task = app.scheduleLAALocalLivePrewarmIfNeeded()
        XCTAssertNotNil(task)
        let req = try await waitForRequest("laa.voice.prepare", socket, occurrence: 1)
        try socket.reply(req, ["prepared": false, "reason": "already_live"])
        await task?.value
        // Commit 2969dd5e8 enforces a strict trace-reason allowlist; non-allowlisted reasons sanitize to "skipped".
        XCTAssertTrue(LiveCallTrace.shared.steps.contains { $0.contains("Voice prewarm: skipped (skipped)") })

        client.disconnect()
        XCTAssertFalse(client.laaHasVoicePrepare)
    }

    // MARK: - Call-Start Trace Marks (No Content)

    func testMonotonicStagesDoNotCountAcknowledgementOrRequireGreeting() throws {
        let trace = LiveCallTrace()
        let start = ContinuousClock.now
        trace.beginPending()
        trace.mark(.dialStart, at: start)
        trace.mark(.prewarmFired, at: start + .milliseconds(11))
        trace.begin("Local Live")
        trace.mark(.socketOpen, at: start + .milliseconds(29))
        trace.mark(.socketOpen, at: start + .milliseconds(30))
        let report = try XCTUnwrap(trace.report)
        XCTAssertTrue(report.contains("socketOpen +29ms delta=18ms"))
        XCTAssertEqual(report.components(separatedBy: "socketOpen").count, 2)
        var count = 0
        let output = LAALocalLiveTracingOutput(wrapping: RouteTestAudioOutput(), onFirstAudio: {}, onFirstReplyAudio: { count += 1 })
        output.beginAcknowledgement()
        output.armFirstReplyAudio()
        try output.play(Data([1, 0]), sampleRate: 24_000)
        XCTAssertEqual(count, 0)
        output.responseEnded()
        try output.play(Data([1, 0]), sampleRate: 24_000)
        XCTAssertEqual(count, 1)
        output.resetForCall()
        output.armFirstReplyAudio()
        try output.play(Data([1, 0]), sampleRate: 24_000)
        XCTAssertEqual(count, 2)
        // Shared single-response stream: transcript advancing past acknowledgement unblocks substantive audio.
        output.resetForCall()
        output.beginAcknowledgement(text: "承知しました。")
        output.armFirstReplyAudio()
        output.noteTranscriptDelta("承知しました。")
        try output.play(Data([1, 0]), sampleRate: 24_000)
        XCTAssertEqual(count, 2)
        output.noteTranscriptDelta("結論です。")
        try output.play(Data([1, 0]), sampleRate: 24_000)
        XCTAssertEqual(count, 3)

        // Segment-done boundary (output_audio_transcript.done) clears acknowledgement even when deltas matched exactly.
        output.resetForCall()
        output.beginAcknowledgement(text: LocalLiveTurnRunner.progressLine)
        output.armFirstReplyAudio()
        output.noteTranscriptDelta(LocalLiveTurnRunner.progressLine)
        try output.play(Data([1, 0]), sampleRate: 24_000)
        XCTAssertEqual(count, 3)
        output.noteTranscriptSegmentDone(LocalLiveTurnRunner.progressLine)
        try output.play(Data([1, 0]), sampleRate: 24_000)
        XCTAssertEqual(count, 4)
    }

    func testCallStartTraceMarksForHaruAndLocalLiveContainNoContent() async throws {
        // 1) Pending engine-read mark stays hidden before begin, then attaches cleanly on begin
        let trace = LiveCallTrace()
        let t0 = Date(timeIntervalSince1970: 2_000)
        trace.beginPending(at: t0)
        trace.notePending("Engine read done (48ms, fresh=true)", at: t0 + 0.05)
        XCTAssertNil(trace.report, "Pre-connect pending marks must not publish a report before a call begins")
        trace.begin("Haru Live", at: t0 + 0.2)
        XCTAssertEqual(trace.steps.count, 2)
        XCTAssertTrue(trace.steps[0].contains("Engine read done (48ms, fresh=true)"))
        XCTAssertTrue(trace.steps[1].contains("Starting call"))

        // 2) HaruLiveSession emits grant received -> socket open -> setup_ack -> first audio
        let provider = RouteTestHaruGrantProvider()
        let haruSocket = RouteTestHaruSocket()
        let session = HaruLiveSession(
            grantProvider: provider,
            allowedRelayHosts: { ["relay.example.test"] },
            voiceSlot: "laa-monet",
            makeSocket: { _, _ in haruSocket },
            uplinkInterval: .milliseconds(10)
        )
        var haruMarks: [String] = []
        session.onTrace = { haruMarks.append($0) }
        haruSocket.pushIncoming(Data([HaruLiveProtocol.kindSetup])
            + Data("{\"type\":\"setup_ack\",\"ok\":true,\"requested_slot\":\"monet\",\"voice_slot\":\"monet\",\"mode\":\"custom_slot\"}".utf8))
        haruSocket.pushIncoming(Data([HaruLiveProtocol.kindPCMOut]) + Data(repeating: 0x05, count: 960))
        session.start()
        try await wait { haruMarks.contains("Haru first audio") }
        XCTAssertEqual(haruMarks, [
            "Haru grant received",
            "Haru socket open",
            "Haru setup_ack",
            "Haru first audio"
        ])
        XCTAssertFalse(haruMarks.joined(separator: "\n").contains(RouteTestHaruGrantProvider.tokenSecret))
        session.stop()

        // 3) Local Live tracing wrappers emit socket open + first audio + first reply audio without content
        var localMarks: [String] = []
        let innerSocket = RouteTestGeminiSocket()
        let tracedSocket = LAALocalLiveTracingSocket(wrapping: innerSocket) {
            localMarks.append("Local Live socket open")
        }
        try await tracedSocket.send("{\"type\":\"session.update\"}")
        try await tracedSocket.send("{\"type\":\"ping\"}")
        XCTAssertEqual(localMarks, ["Local Live socket open"])

        let innerOutput = RouteTestAudioOutput()
        let tracedOutput = LAALocalLiveTracingOutput(
            wrapping: innerOutput,
            onFirstAudio: { localMarks.append("Local Live first audio") },
            onFirstReplyAudio: { localMarks.append("Local Live first reply audio") }
        )
        try tracedOutput.play(Data(repeating: 0x01, count: 64), sampleRate: 24_000)
        try tracedOutput.play(Data(repeating: 0x02, count: 64), sampleRate: 24_000)
        tracedOutput.armFirstReplyAudio()
        try tracedOutput.play(Data(repeating: 0x03, count: 64), sampleRate: 24_000)
        try tracedOutput.play(Data(repeating: 0x04, count: 64), sampleRate: 24_000)
        XCTAssertEqual(localMarks, [
            "Local Live socket open",
            "Local Live first audio",
            "Local Live first reply audio"
        ])
    }

    // MARK: - Helpers

    private func assertNoModelMutationRPCs(in socket: RecordingRPCSocket, file: StaticString = #filePath, line: UInt = #line) {
        let forbidden = socket.methods.filter { method in
            method == "config.set" || method.contains("set_model") || method.contains("model.set")
        }
        XCTAssertTrue(forbidden.isEmpty, "Unexpected model/config mutation RPCs during call: \(forbidden)", file: file, line: line)
    }

    private func makeAppState(defaults: UserDefaults, client: HermesClient, profile: String, sessionID: String) -> AppState {
        let app = AppState(
            defaults: defaults,
            loadSavedConnection: false,
            sessionPresentationCache: SessionPresentationCache(defaults: defaults)
        )
        app.setActiveProfileForTesting(profile)
        app.client = client
        app.connection = client.connection
        app.isConnected = true
        app.activeSessionId = sessionID
        return app
    }

    private func offlineLocalLiveClient() -> LocalLiveClient {
        LocalLiveClient(
            request: { _, _, _, _ in ["ok": true, "available": false, "reason": "test offline"] },
            mintTicket: { throw DashboardTicketBridgeError.notReady },
            socketRequest: { _, _ in throw DashboardTicketBridgeError.notReady }
        )
    }

    func testLAAEmployeeCallsEnableEchoCancellationByDefaultAndReuseFreshLocalStatus() throws {
        let suite = "LAACallVoiceRouteTests.echoCancellation.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = AppState(
            defaults: defaults,
            loadSavedConnection: false,
            sessionPresentationCache: SessionPresentationCache(defaults: defaults)
        )
        app.saveVoiceProfilePreferences(VoiceProfilePreferences(), profile: app.activeProfile)
        XCTAssertFalse(app.liveVoiceSpeakerBargeInEnabled, "non-employee default remains unchanged")
        XCTAssertFalse(app.laaEmployeeCallEchoCancellationEnabled, "without an employee plan, follows standard setting")

        app.laaStaffCallPlan = LAAEmployeeCallPlan.make(profile: "laa-cto", engine: .localLive, savedVoice: nil)
        XCTAssertTrue(app.laaEmployeeCallEchoCancellationEnabled, "employee calls enable hardware AEC by default for live barge-in")

        var optOut = VoiceProfilePreferences()
        optOut.liveVoiceSpeakerBargeIn = false
        app.saveVoiceProfilePreferences(optOut, profile: app.activeProfile)
        XCTAssertFalse(app.laaEmployeeCallEchoCancellationEnabled, "explicit false opt-out is respected")

        // Fresh verified Local Live status is consumed once to avoid a redundant status RTT on dial.
        let status = SpeechServerVoiceStatus(response: ["available": true, "model_name": "mlx"], dashboardBaseURL: nil)
        app.recordRecentLAALocalLiveStatus(status)
        XCTAssertEqual(app.consumeRecentLAALocalLiveStatus(), status)
        XCTAssertNil(app.consumeRecentLAALocalLiveStatus(), "cached status is single-use")

        app.recordRecentLAALocalLiveStatus(status)
        app.clearRecentLAALocalLiveStatus()
        XCTAssertNil(app.consumeRecentLAALocalLiveStatus())
        app.laaStaffCallPlan = nil
    }

    private func connect(profile: String? = nil, capabilities: [String: Any] = [:]) async throws -> (HermesClient, RecordingRPCSocket) {
        let transport = RecordingRPCTransport()
        let client = HermesClient(
            connection: .init(baseUrl: "https://voice-route.invalid", ticket: "fixture"),
            profile: profile,
            transportFactory: { transport },
            monitorsPath: false
        )
        let connected = Task { try await client.connect() }
        try await wait { transport.open != nil }
        transport.open?(transport.socket)
        try await connected.value
        var payload = capabilities
        payload["replay_epoch"] = epoch
        try transport.socket.event(["type": "gateway.ready", "payload": payload])
        let handshake = try await waitForRequest("client.capabilities", transport.socket)
        try transport.socket.reply(handshake, [:])
        return (client, transport.socket)
    }

    private func waitForRequest(_ method: String, _ socket: RecordingRPCSocket, occurrence: Int = 1) async throws -> [String: Any] {
        try await wait { socket.requests.filter { $0["method"] as? String == method }.count >= occurrence }
        return socket.requests.filter { $0["method"] as? String == method }[occurrence - 1]
    }

    func testLocalLiveBackgroundOnlySessionCreatesHiddenRowAndExportsOnlyOnExplicitCommand() async throws {
        let suite = "LAACallVoiceRouteTests.bgOnly.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let (client, socket) = try await connect(profile: "laa-monet", capabilities: ["laa_voice_prepare": true])
        defer { client.disconnect() }

        let app = makeAppState(defaults: defaults, client: client, profile: "laa-monet", sessionID: "sess-visible")
        app.laaStaffCallPlan = LAAEmployeeCallPlan.make(profile: "laa-monet", engine: .localLive, savedVoice: nil)
        app.setLAALocalLiveOriginChatForTesting(
            VoiceThreadTarget(runtimeSessionID: "sess-visible", storedSessionID: "stored-visible", title: "Monet", profile: "laa-monet"),
            seed: "\n\n<laa_call_chat>\n社長: 前の話題\n</laa_call_chat>"
        )
        // Live thread is nil in background-only staff calls (no open-chat composer writes).
        app.voiceBackgroundJobSupervisor.attachLiveThread(nil)

        // Responder for hidden session.create + prompt.submit
        let responder = Task { @MainActor in
            var answered = Set<Int>()
            while !Task.isCancelled {
                for req in socket.requests {
                    guard let id = req["id"] as? Int, !answered.contains(id),
                          let method = req["method"] as? String else { continue }
                    switch method {
                    case "session.create":
                        answered.insert(id)
                        try? socket.reply(req, ["session_id": "sess-bg-hidden", "stored_session_id": "stored-bg-hidden", "profile": "laa-monet"])
                    case "session.active_list":
                        answered.insert(id)
                        try? socket.reply(req, ["sessions": [["id": "sess-bg-hidden", "session_key": "stored-bg-hidden", "status": "idle"]]])
                    case "prompt.submit":
                        answered.insert(id)
                        try? socket.reply(req, ["status": "streaming"])
                    default:
                        continue
                    }
                }
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        defer { responder.cancel() }

        app.localLiveTurns.start(turnID: "bg-t1", text: "今日の予定を教えて")
        let createReq = try await waitForRequest("session.create", socket, occurrence: 1)
        let createParams = try XCTUnwrap(createReq["params"] as? [String: Any])
        XCTAssertEqual(createParams["hidden"] as? Bool, true)

        let bgSubmit = try await waitForRequest("prompt.submit", socket, occurrence: 1)
        let bgParams = try XCTUnwrap(bgSubmit["params"] as? [String: Any])
        XCTAssertEqual(bgParams["session_id"] as? String, "sess-bg-hidden")
        XCTAssertEqual(bgParams["voice_turn"] as? Bool, true)
        XCTAssertTrue((bgParams["text"] as? String ?? "").contains("前の話題"))
        // Visible chat must NOT receive live call turns.
        XCTAssertNotEqual(bgParams["session_id"] as? String, "sess-visible")
        app.localLiveTurns.observe(.messageComplete(sessionId: "sess-bg-hidden", messageId: "m1", content: "午後に1件です。", reasoning: nil))

        // Passive mention of chat does NOT trigger export.
        XCTAssertNil(LAACallTranscriptExport.exportTarget(for: "チャットを確認して"))
        XCTAssertEqual(LAACallTranscriptExport.exportTarget(for: "チャットに書き出して"), .originChat)
        XCTAssertEqual(LAACallTranscriptExport.exportTarget(for: "All Staffに書き出して"), .allStaff)

        // Explicit export command writes cleanly to the originating visible chat.
        let confirmation = await app.laaExportLocalLiveTranscript(
            target: .originChat,
            spokenCommand: "チャットに書き出して",
            plan: try XCTUnwrap(app.laaStaffCallPlan),
            entriesOverride: [
                VoiceConversationTranscriptEntry(speaker: .user, text: "今日の予定を教えて"),
                VoiceConversationTranscriptEntry(speaker: .assistant, text: "午後に1件です。"),
                VoiceConversationTranscriptEntry(speaker: .user, text: "チャットに書き出して")
            ]
        )
        XCTAssertEqual(confirmation, LAACallTranscriptExport.confirmationLine(target: .originChat, exportedCount: 2))
        let exportSubmit = try await waitForRequest("prompt.submit", socket, occurrence: 2)
        let exportParams = try XCTUnwrap(exportSubmit["params"] as? [String: Any])
        XCTAssertEqual(exportParams["session_id"] as? String, "sess-visible")
        let exportedBody = exportParams["text"] as? String ?? ""
        XCTAssertTrue(exportedBody.contains("今日の予定を教えて"))
        XCTAssertTrue(exportedBody.contains("午後に1件です。"))
        XCTAssertFalse(exportedBody.contains("社長: チャットに書き出して"))

        // Isolated uncensored Monet fails closed on All Staff export.
        let uncensoredPlan = try XCTUnwrap(LAAEmployeeCallPlan.make(profile: "laa-monet-uncensored", engine: .localLive, savedVoice: nil))
        let blocked = await app.laaExportLocalLiveTranscript(
            target: .allStaff,
            spokenCommand: "All Staffに書き出して",
            plan: uncensoredPlan,
            entriesOverride: [VoiceConversationTranscriptEntry(speaker: .user, text: "秘密の話")]
        )
        XCTAssertTrue(blocked?.contains("All Staffへ書き出せません") == true)
    }

    func testBargeInCancelInterruptsRunningHermesTurnAndAllowsImmediateNextTurn() async throws {
        var interruptedRuntimeIDs: [String] = []
        var submittedTexts: [String] = []
        let runner = LocalLiveTurnRunner(backend: LocalLiveTurnRunner.Backend(
            resolveChat: { LocalLiveTurnRunner.Chat(runtimeID: "rt-1", profile: "laa-monet", isRunning: false) },
            isBusy: { _ in false },
            submit: { chat, text in
                submittedTexts.append(text)
                return .started(runtimeID: chat.runtimeID)
            },
            redirect: { _, _ in .notRunning },
            interrupt: { runtimeID, _ in
                interruptedRuntimeIDs.append(runtimeID)
                return true
            }
        ))

        runner.start(turnID: "turn-1", text: "長い説明をお願い")
        try await wait { submittedTexts.count == 1 }
        // Owner interrupts mid-AI-speech.
        runner.cancel(turnID: "turn-1")
        runner.start(turnID: "turn-2", text: "やっぱ短く結論だけ")
        try await wait { submittedTexts.count == 2 }
        XCTAssertEqual(interruptedRuntimeIDs, ["rt-1"])
        XCTAssertEqual(submittedTexts, ["長い説明をお願い", "やっぱ短く結論だけ"])
    }

    func testFallbackEngineConfigPrefersLocalLiveFirst() {
        XCTAssertEqual(LAAStaffCallEngineConfig.fallback.order.first, .localLive)
        XCTAssertEqual(LAAStaffCallEngineConfig.fallback.candidates, [.localLive])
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
}

private final class RecordingRPCTransport: HermesWebSocketTransport {
    let socket = RecordingRPCSocket()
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

private final class RecordingRPCSocket: HermesWebSocket, @unchecked Sendable {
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

@MainActor
private final class RouteTestHaruGrantProvider: HaruGrantProviding {
    static let tokenSecret = String(repeating: "R", count: 43)

    func requestConnectGrant(rotate: Bool, takeover: Bool, ttlMinutes: Int, voiceSlot: String?, strict: Bool) async throws -> HaruConnectGrant {
        HaruConnectGrant(
            webSocketUrl: "wss://relay.example.test/v1/client",
            protocol: "laa-haru.v1",
            token: String(repeating: "a", count: 32) + "." + Self.tokenSecret,
            rotated: true,
            kicked: false,
            expiresAt: "2099-01-01T00:00:00Z",
            expiresInMs: 3_600_000,
            connectExpiresAt: "2099-01-01T00:05:00Z",
            connectExpiresInMs: 300_000,
            model: "haru-122b",
            gpu: "A100",
            voiceLang: "ja",
            relayRegion: "hnd",
            framing: [HaruLiveProtocol.pcmFramingCapability],
            audioInputRate: 16_000,
            audioOutputRate: 24_000,
            nonConfidentialOnly: true,
            recordingDisabled: true,
            strict: strict,
            voiceSlot: voiceSlot,
            voiceSlots: nil
        )
    }

    func disconnectClient() async {}

    func requestStart() async throws -> HaruStartResult {
        HaruStartResult(ok: true, state: "starting", model: "haru-122b", gpu: "A100", voiceLang: "ja", relayRegion: "hnd", startedAtUtc: nil)
    }
}

@MainActor
private final class RouteTestHaruSocket: HaruRelaySocket {
    var onOpen: (@MainActor () -> Void)?
    private var incoming: [Data] = []
    private var waiting: CheckedContinuation<Data, Error>?
    private var closed = false

    func pushIncoming(_ data: Data) {
        if let waiting {
            self.waiting = nil
            waiting.resume(returning: data)
        } else {
            incoming.append(data)
        }
    }

    func send(_ data: Data) async throws {
        if closed { throw CancellationError() }
        onOpen?()
    }

    func receive() async throws -> Data {
        if !incoming.isEmpty { return incoming.removeFirst() }
        if closed { throw CancellationError() }
        return try await withCheckedThrowingContinuation { waiting = $0 }
    }

    func close() {
        closed = true
        let w = waiting
        waiting = nil
        w?.resume(throwing: CancellationError())
    }
}

@MainActor
private final class RouteTestGeminiSocket: GeminiLiveSocket {
    func send(_ text: String) async throws {}
    func receive() async throws -> Data { throw CancellationError() }
    func close() {}
}

@MainActor
private final class RouteTestAudioOutput: GeminiLiveAudioOutput {
    var isPlaying: Bool { false }
    func play(_ pcm: Data, sampleRate: Double) throws {}
    func interrupt() {}
    func stop() {}
    func setMuted(_ muted: Bool) {}
}
#endif
