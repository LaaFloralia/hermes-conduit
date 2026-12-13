#if LAA_BUILD
import XCTest
@testable import Conduit

@MainActor
final class LAAChatProjectTests: XCTestCase {
    private actor MockTransport: LAAChatProjectTransport {
        var projects: [LAAChatProject] = [
            LAAChatProject(
                id: "instant",
                name: "Instant",
                instructions: "",
                surface: .chat,
                model: .carbon,
                thinking: .high,
                accountId: "ultra1",
                nonConfidentialOnly: true,
                geminiThreadUrl: nil,
                createdAt: "2026-12-12T00:00:00Z",
                updatedAt: "2026-12-12T00:00:00Z",
                messages: [],
                pendingTurn: nil
            )
        ]
        var ultra1 = LAAUltraAccountStatus(
            accountId: "ultra1",
            role: "interactive_chat_project",
            priority: "interactive",
            budgetPct: 90,
            autoFailover: false,
            plan: "ULTRA",
            checkedAt: "2026-12-12T00:00:00Z",
            fresh: true,
            fiveHour: .init(usedPercent: 3, resets: "05:25", resetsAt: nil),
            weekly: .init(usedPercent: 1, resets: "12/13", resetsAt: nil),
            preLimitReached: false
        )
        var blockNextSendError: Error?

        func setBlockError(_ err: Error?) { blockNextSendError = err }

        func list() async throws -> LAAChatProjectListPayload {
            LAAChatProjectListPayload(projects: projects, ultra1: ultra1, autoFailover: false, nonConfidentialOnly: true)
        }

        func get(id: String) async throws -> LAAChatProjectDetailPayload {
            guard let idx = projects.firstIndex(where: { $0.id == id }) else {
                throw LAAChatProjectError.server("not found")
            }
            if let pending = projects[idx].pendingTurn, pending.isActive {
                // Simulate worker completion on poll
                projects[idx].messages.append(LAAChatProject.Message(
                    id: "msg_reply",
                    role: .assistant,
                    text: "Carbon atomic number is 6.",
                    createdAt: "2026-12-12T00:00:10Z",
                    surface: pending.surface,
                    model: pending.model,
                    thinking: pending.thinking,
                    accountId: "ultra1",
                    threadUrl: "https://gemini.google.com/u/1/app/1234567890abcdef",
                    unverified: true,
                    writebackAllowed: false
                ))
                projects[idx].geminiThreadUrl = "https://gemini.google.com/u/1/app/1234567890abcdef"
                projects[idx].pendingTurn = nil
            }
            return LAAChatProjectDetailPayload(project: projects[idx], ultra1: ultra1)
        }

        func create(name: String, instructions: String, surface: LAAChatProject.Surface,
                    model: LAAChatProject.Model, thinking: LAAChatProject.ThinkingLevel?, autoRoute: Bool) async throws -> LAAChatProjectDetailPayload {
            let p = LAAChatProject(
                id: "cp_test1",
                name: name,
                instructions: instructions,
                surface: surface,
                model: model,
                thinking: surface == .chat ? thinking : nil,
                accountId: "ultra1",
                nonConfidentialOnly: true,
                geminiThreadUrl: nil,
                createdAt: "2026-12-12T00:01:00Z",
                updatedAt: "2026-12-12T00:01:00Z",
                messages: [],
                pendingTurn: nil
            )
            projects.append(p)
            return LAAChatProjectDetailPayload(project: p, ultra1: ultra1)
        }

        func update(id: String, name: String?, instructions: String?, surface: LAAChatProject.Surface?,
                    model: LAAChatProject.Model?, thinking: LAAChatProject.ThinkingLevel?, autoRoute: Bool?) async throws -> LAAChatProjectDetailPayload {
            guard let idx = projects.firstIndex(where: { $0.id == id }) else {
                throw LAAChatProjectError.server("not found")
            }
            if let autoRoute { projects[idx].autoRoute = autoRoute }
            if let name { projects[idx].name = name }
            if let instructions { projects[idx].instructions = instructions }
            if let surface {
                if projects[idx].surface != surface { projects[idx].geminiThreadUrl = nil }
                projects[idx].surface = surface
            }
            if let model { projects[idx].model = model }
            projects[idx].thinking = projects[idx].surface == .chat ? (thinking ?? projects[idx].thinking) : nil
            return LAAChatProjectDetailPayload(project: projects[idx], ultra1: ultra1)
        }

        func delete(id: String) async throws {
            projects.removeAll { $0.id == id }
        }

        private(set) var sendCalls = 0

        func sendMessage(id: String, text: String, surface: LAAChatProject.Surface,
                         model: LAAChatProject.Model, thinking: LAAChatProject.ThinkingLevel?, autoRoute: Bool) async throws -> LAAChatProjectDetailPayload {
            sendCalls += 1
            await Task.yield()
            if let err = blockNextSendError {
                blockNextSendError = nil
                throw err
            }
            guard let idx = projects.firstIndex(where: { $0.id == id }) else {
                throw LAAChatProjectError.server("not found")
            }
            projects[idx].messages.append(LAAChatProject.Message(
                id: "msg_user",
                role: .user,
                text: text,
                createdAt: "2026-12-12T00:00:05Z",
                surface: surface,
                model: model,
                thinking: thinking,
                accountId: "ultra1",
                threadUrl: nil,
                unverified: nil,
                writebackAllowed: nil
            ))
            projects[idx].pendingTurn = LAAChatProject.PendingTurn(
                turnId: "turn_1",
                jobId: "job_1",
                userMessageId: "msg_user",
                status: "queued",
                surface: surface,
                model: model,
                thinking: thinking,
                accountId: "ultra1",
                threadUrl: nil,
                createdAt: "2026-12-12T00:00:05Z",
                updatedAt: "2026-12-12T00:00:05Z",
                error: nil,
                message: nil,
                resetsAt: nil
            )
            return LAAChatProjectDetailPayload(project: projects[idx], ultra1: ultra1)
        }

        func resetThread(id: String, clearMessages: Bool) async throws -> LAAChatProjectDetailPayload {
            guard let idx = projects.firstIndex(where: { $0.id == id }) else {
                throw LAAChatProjectError.server("not found")
            }
            projects[idx].geminiThreadUrl = nil
            if clearMessages { projects[idx].messages = [] }
            return LAAChatProjectDetailPayload(project: projects[idx], ultra1: ultra1)
        }

        func dismissPending(id: String) async throws -> LAAChatProjectDismissPayload {
            guard let idx = projects.firstIndex(where: { $0.id == id }) else {
                throw LAAChatProjectError.server("not found")
            }
            projects[idx].pendingTurn = nil
            return LAAChatProjectDismissPayload(project: projects[idx], draftText: "Restored draft", ultra1: ultra1)
        }
    }

    func testRefreshSendAndAsyncCollectLifecycle() async throws {
        let transport = MockTransport()
        let store = LAAChatProjectStore(transport: transport, cacheURL: nil)
        await store.refresh()
        XCTAssertEqual(store.projects.count, 1)
        XCTAssertEqual(store.projects.first?.id, "instant")
        XCTAssertEqual(store.ultra1?.compactBadgeText, "Ultra1 5h 3%")

        let queued = try await store.sendMessage(
            id: "instant",
            text: "Atomic number of carbon?",
            surface: .chat,
            model: .carbon,
            thinking: .high
        )
        XCTAssertEqual(queued.pendingTurn?.status, "queued")
        XCTAssertTrue(queued.pendingTurn?.isActive == true)

        let completed = await store.refreshProject(id: "instant")
        XCTAssertNil(completed?.pendingTurn)
        XCTAssertEqual(completed?.messages.count, 2)
        XCTAssertEqual(completed?.messages.last?.unverified, true)
        XCTAssertEqual(completed?.messages.last?.writebackAllowed, false)
        XCTAssertEqual(completed?.geminiThreadUrl, "https://gemini.google.com/u/1/app/1234567890abcdef")
    }

    func testConfidentialityBlockAndUltra1LimitErrorSurfacing() async {
        let transport = MockTransport()
        let store = LAAChatProjectStore(transport: transport, cacheURL: nil)
        await store.refresh()

        await transport.setBlockError(LAAChatProjectError.confidentialBlocked(message: "Blocked", findings: ["brain"]))
        do {
            _ = try await store.sendMessage(id: "instant", text: "Brain/note", surface: .chat, model: .carbon, thinking: .high)
            XCTFail("Expected confidentialBlocked")
        } catch let err as LAAChatProjectError {
            XCTAssertEqual(err, .confidentialBlocked(message: "Blocked", findings: ["brain"]))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        await transport.setBlockError(LAAChatProjectError.ultraLimitReached(message: "Ultra1 90%", resets: "05:25"))
        do {
            _ = try await store.sendMessage(id: "instant", text: "Public prompt", surface: .task, model: .carbon, thinking: nil)
            XCTFail("Expected ultraLimitReached")
        } catch let err as LAAChatProjectError {
            XCTAssertTrue(err.localizedDescription.contains("05:25"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testSimultaneousSendAcrossViewsQueuesOnlyOnce() async throws {
        let transport = MockTransport()
        let store = LAAChatProjectStore(transport: transport, cacheURL: nil)
        await store.refresh()
        async let first = store.sendMessage(id: "instant", text: "Example", surface: .chat, model: .neon, thinking: .standard)
        async let second = store.sendMessage(id: "instant", text: "Example", surface: .chat, model: .neon, thinking: .standard)
        let a = try? await first
        let b = try? await second
        let calls = await transport.sendCalls
        XCTAssertEqual([a, b].compactMap { $0 }.count, 1)
        XCTAssertEqual(calls, 1)
    }

    func testAutoLabelsAndDraftIsolation() async throws {
        XCTAssertEqual(LAAChatProject.ThinkingLevel.allCases.map(\.title), ["High", "Medium", "Low"])
        XCTAssertEqual(LAAChatProject.ThinkingLevel.standard.rawValue, "standard")
        XCTAssertEqual(LAAChatProject.routeLabel(.chat, .neon, .standard, "d1"), "Auto · Chat · 4 Neon · Medium")
        XCTAssertEqual(LAAChatProject.routeLabel(.task, .carbon, .high, "rules"), "Auto (Rules) · Task VM · 4 Carbon")
        let store = LAAChatProjectStore(transport: MockTransport(), cacheURL: nil)
        await store.refresh()
        store.setDraft("research", for: "instant")
        let saved = try await store.update(id: "instant", autoRoute: true)
        XCTAssertEqual(saved.modeSummary, "Auto")
        XCTAssertEqual(saved.model, .carbon)
        XCTAssertEqual(store.draft(for: "starter_sandbox"), "")
        XCTAssertEqual(store.draft(for: "instant"), "research")
    }

    func testProjectSelectionRoundTripsAndDetectsIgnoredAuto() async throws {
        let store = LAAChatProjectStore(transport: MockTransport(), cacheURL: nil)
        await store.refresh()
        let initial = try XCTUnwrap(store.project(id: "instant"))
        var choice = LAAProjectSelection(initial)
        XCTAssertTrue(choice.matches(initial))
        XCTAssertEqual(store.ultra1?.queuePriority, 2)
        choice.automatic = true
        XCTAssertFalse(choice.matches(initial), "An old Bridge may echo the unchanged project on an Auto PATCH")
        for surface in LAAChatProject.Surface.allCases {
            choice.surface = surface
            for model in LAAChatProject.Model.allCases {
                choice.model = model
                for effort in LAAChatProject.ThinkingLevel.allCases {
                    choice.thinking = effort
                    for automatic in [false, true] {
                        choice.automatic = automatic
                        let saved = try await store.update(id: initial.id, surface: choice.surface, model: choice.model,
                                                           thinking: choice.wireEffort, autoRoute: choice.automatic)
                        XCTAssertEqual(saved.thinking, surface == .chat ? effort : nil)
                        XCTAssertTrue(choice.matches(saved))
                        XCTAssertEqual(choice.modeTitle, automatic ? "Auto" : surface.shortLabel)
                    }
                }
            }
        }
    }

    func testGeminiModelMaterialAndLargerTypeAreMonotonic() {
        let levels: [LAAChatProject.Model] = [.hydrogen, .neon, .carbon]
        let ranks = levels.map { LAAModelRank.of($0.markIdentifier) }
        XCTAssertEqual(ranks, [.none, .neon, .carbon])
        let strength = ranks.map { LAASelectionStyle(tone: $0.tone, step: $0.step).intensity }
        XCTAssertLessThan(strength[0], strength[1])
        XCTAssertLessThan(strength[1], strength[2])
        XCTAssertNotEqual(ranks[1].tone, ranks[2].tone)
        let sizes = [ChatTextSize.default, .larger, .largest].map { size in
            ChatTypography.font(for: .body, appearance: LAAReadingStyle.reading(ChatTextAppearance(size: size))).pointSize
        }
        XCTAssertLessThan(sizes[0], sizes[1])
        XCTAssertLessThan(sizes[1], sizes[2])
    }

    func testProjectEffortPaletteTracksAllThreeLevelsWithoutChangingWireValues() {
        let levels: [LAAChatProject.ThinkingLevel] = [.low, .standard, .high]
        XCTAssertEqual(levels.map(\.rawValue), ["low", "standard", "high"])
        for model in LAAChatProject.Model.allCases {
            let tone = LAAModelRank.of(model.markIdentifier).tone
            let strength = levels.map { LAASelectionStyle(tone: tone, step: $0.visualStep).intensity }
            XCTAssertLessThan(strength[0], strength[1])
            XCTAssertLessThan(strength[1], strength[2])
        }
    }

    func testRapidSelectionIsImmediateSharedAndSavedBeforeSend() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let transport = MockTransport()
        let store = LAAChatProjectStore(transport: transport, cacheURL: url)
        await store.refresh()
        let initial = try XCTUnwrap(store.project(id: "instant"))
        var choice = store.selection(for: initial)
        for mode in [LAAProjectSelection.Mode.task, .auto, .chat] {
            choice.mode = mode
            store.select(choice, for: initial.id)
            XCTAssertTrue(store.isSavingSelection(initial.id))
            XCTAssertEqual(store.selection(for: initial).mode, mode)
            XCTAssertEqual(LAAProjectSelection(store.displayedProjects.first).mode, mode)
            if mode == .auto { XCTAssertEqual(choice.surface, .task) }
        }
        choice.model = .neon
        choice.thinking = .standard
        store.select(choice, for: initial.id)
        XCTAssertTrue(choice.matches(try XCTUnwrap(store.displayedProjects.first)))
        for _ in 0..<100 where store.isSavingSelection(initial.id) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(store.isSavingSelection(initial.id))
        XCTAssertNil(store.selectionErrors[initial.id])
        let remote = try await transport.get(id: initial.id)
        XCTAssertTrue(choice.matches(remote.project))
        let reloaded = LAAChatProjectStore(transport: transport, cacheURL: url)
        XCTAssertTrue(choice.matches(try XCTUnwrap(reloaded.projects.first)))
    }

    func testSelectionAndSearchIncludeProjects() {
        let project = LAAChatProject(
            id: "cp_oss",
            name: "OSS Benchmark",
            instructions: "Public comparison only",
            surface: .task,
            model: .carbon,
            thinking: nil,
            accountId: "ultra1",
            nonConfidentialOnly: true,
            geminiThreadUrl: nil,
            createdAt: "2026-12-12T00:00:00Z",
            updatedAt: "2026-12-12T00:00:00Z",
            messages: [],
            pendingTurn: nil
        )
        XCTAssertEqual(project.modeSummary, "Task VM · Carbon")
        XCTAssertTrue(LAAChatsSearch.project(project, matches: "benchmark"))
        XCTAssertTrue(LAAChatsSearch.project(project, matches: "Task VM"))
        XCTAssertFalse(LAAChatsSearch.project(project, matches: "unrelated"))

        let sel = LAAChatsListSelection(projectID: "cp_oss")
        XCTAssertTrue(sel.matches(rowID: LAAChatsRowID.project("cp_oss")))
        XCTAssertFalse(sel.matches(rowID: LAAChatsRowID.group("all-staff")))
        XCTAssertFalse(sel.isEmpty)
    }
}
#endif
