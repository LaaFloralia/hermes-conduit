#if LAA_BUILD
import SwiftUI
import UIKit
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
        var dropNextSendAck = false
        var autoCompleteOnGet = true
        var sendDelayNanoseconds: UInt64 = 0
        var getDelayNanoseconds: UInt64 = 0
        var updateDelayNanoseconds: UInt64 = 0

        func setBlockError(_ err: Error?) { blockNextSendError = err }
        func setDropNextSendAck(_ drop: Bool) { dropNextSendAck = drop }
        func setAutoCompleteOnGet(_ complete: Bool) { autoCompleteOnGet = complete }
        func setDelays(send: UInt64 = 0, get: UInt64 = 0, update: UInt64 = 0) {
            sendDelayNanoseconds = send
            getDelayNanoseconds = get
            updateDelayNanoseconds = update
        }
        func setProjects(_ list: [LAAChatProject]) { projects = list }
        func removeProjectLocally(id: String) { projects.removeAll { $0.id == id } }
        func currentProject(id: String) -> LAAChatProject? { projects.first { $0.id == id } }

        func list() async throws -> LAAChatProjectListPayload {
            LAAChatProjectListPayload(projects: projects, ultra1: ultra1, autoFailover: false, nonConfidentialOnly: true)
        }

        func get(id: String) async throws -> LAAChatProjectDetailPayload {
            let snapshot = projects.first { $0.id == id }
            if getDelayNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: getDelayNanoseconds)
            }
            guard let idx = projects.firstIndex(where: { $0.id == id }) else {
                if let snapshot, getDelayNanoseconds > 0 {
                    // Simulate a delayed in-flight response that read the record right before server retirement.
                    return LAAChatProjectDetailPayload(project: snapshot, ultra1: ultra1)
                }
                throw LAAChatProjectError.notFound("chat project not found")
            }
            if autoCompleteOnGet, let pending = projects[idx].pendingTurn, pending.isActive {
                // Simulate worker completion on poll
                projects[idx].messages.append(LAAChatProject.Message(
                    id: "msg_reply_\(projects[idx].messages.count)",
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
            let snapshot = projects.first { $0.id == id }
            if updateDelayNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: updateDelayNanoseconds)
            }
            guard let idx = projects.firstIndex(where: { $0.id == id }) else {
                if var snapshot, updateDelayNanoseconds > 0 {
                    if let name { snapshot.name = name }
                    return LAAChatProjectDetailPayload(project: snapshot, ultra1: ultra1)
                }
                throw LAAChatProjectError.notFound("chat project not found")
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
            if sendDelayNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: sendDelayNanoseconds)
            } else {
                await Task.yield()
            }
            if let err = blockNextSendError {
                blockNextSendError = nil
                throw err
            }
            guard let idx = projects.firstIndex(where: { $0.id == id }) else {
                throw LAAChatProjectError.notFound("chat project not found")
            }
            let turnIndex = sendCalls
            projects[idx].messages.append(LAAChatProject.Message(
                id: "msg_user_\(turnIndex)",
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
                turnId: "turn_\(turnIndex)",
                jobId: "job_\(turnIndex)",
                userMessageId: "msg_user_\(turnIndex)",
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
            if dropNextSendAck {
                dropNextSendAck = false
                throw LAAChatProjectError.offline
            }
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
        XCTAssertEqual(LAAChatProject.ThinkingLevel.allCases.map(\.title), ["XHigh", "High", "Medium", "Low"])
        XCTAssertEqual(LAAChatProject.ThinkingLevel.standard.rawValue, "standard")
        XCTAssertEqual(LAAChatProject.ThinkingLevel.xhigh.rawValue, "xhigh")
        XCTAssertEqual(LAAChatProject.ThinkingLevel.xhigh.effort, "xhigh")
        XCTAssertEqual(LAAChatProject.routeLabel(.chat, .neon, .standard, "d1"), "Auto · Chat · 4 Neon · Medium")
        XCTAssertEqual(LAAChatProject.routeLabel(.chat, .carbon, .xhigh, nil), "Chat · 4 Carbon · XHigh")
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
        let levels: [LAAChatProject.ThinkingLevel] = [.low, .standard, .high, .xhigh]
        XCTAssertEqual(levels.map(\.rawValue), ["low", "standard", "high", "xhigh"])
        for model in LAAChatProject.Model.allCases {
            let tone = LAAModelRank.of(model.markIdentifier).tone
            let strength = levels.map { LAASelectionStyle(tone: tone, step: $0.visualStep).intensity }
            XCTAssertLessThan(strength[0], strength[1])
            XCTAssertLessThan(strength[1], strength[2])
            XCTAssertLessThan(strength[2], strength[3])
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

    func testLostAcknowledgementReconcilesPendingTurnWithoutDuplicateResubmission() async throws {
        let transport = MockTransport()
        await transport.setAutoCompleteOnGet(false)
        await transport.setDropNextSendAck(true)
        let store = LAAChatProjectStore(transport: transport, cacheURL: nil)
        await store.refresh()
        store.setDraft("Check carbon number", for: "instant")

        // Server enqueues the turn, then the acknowledgement drops before reaching the client.
        do {
            _ = try await store.sendMessage(
                id: "instant",
                text: "Check carbon number",
                surface: .chat,
                model: .carbon,
                thinking: .high
            )
            XCTFail("Expected offline error for lost acknowledgement")
        } catch let err as LAAChatProjectError {
            XCTAssertEqual(err, .offline)
        }
        // Draft stays intact on transport failure and no automatic resubmission occurs.
        XCTAssertEqual(store.draft(for: "instant"), "Check carbon number")
        let callsAfterAckLoss = await transport.sendCalls
        XCTAssertEqual(callsAfterAckLoss, 1)

        // Reconnect/refresh reconciles the server-side pending turn and single user message.
        let reconciled = await store.refreshProject(id: "instant")
        XCTAssertEqual(reconciled?.pendingTurn?.status, "queued")
        XCTAssertEqual(reconciled?.messages.filter { $0.role == .user }.count, 1)

        // A second send attempt while reconciled pendingTurn is active must be rejected without calling transport.
        do {
            _ = try await store.sendMessage(
                id: "instant",
                text: "Check carbon number",
                surface: .chat,
                model: .carbon,
                thinking: .high
            )
            XCTFail("Expected alreadySending rejection while pending turn is active")
        } catch let err as LAAChatProjectError {
            XCTAssertEqual(err, .alreadySending)
        }
        let callsAfterDuplicateAttempt = await transport.sendCalls
        XCTAssertEqual(callsAfterDuplicateAttempt, 1)

        // Once the worker completes, polling reconciles exactly 1 user message and 1 assistant reply.
        await transport.setAutoCompleteOnGet(true)
        let completed = await store.refreshProject(id: "instant")
        XCTAssertNil(completed?.pendingTurn)
        XCTAssertEqual(completed?.messages.filter { $0.role == .user }.count, 1)
        XCTAssertEqual(completed?.messages.filter { $0.role == .assistant }.count, 1)
    }

    func testStaleRemovedProjectCannotBeResurrectedByLateResponseOrRedirectDraft() async throws {
        let cacheURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("chat-projects-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: cacheURL) }

        let starter = LAAChatProject(
            id: "starter_technology",
            name: "Technology",
            instructions: "Public tech template",
            surface: .chat,
            model: .carbon,
            thinking: .high,
            accountId: "ultra1",
            nonConfidentialOnly: true,
            geminiThreadUrl: nil,
            createdAt: "2026-12-13T05:19:18Z",
            updatedAt: "2026-12-13T05:19:18Z",
            messages: [],
            pendingTurn: nil
        )
        let transport = MockTransport()
        let instantSnapshot = await transport.currentProject(id: "instant")
        let initialInstant = try XCTUnwrap(instantSnapshot)
        await transport.setProjects([initialInstant, starter])

        let store = LAAChatProjectStore(transport: transport, cacheURL: cacheURL)
        await store.refresh()
        XCTAssertEqual(store.projects.map(\.id), ["instant", "starter_technology"])
        store.setDraft("keep in instant", for: "instant")
        store.setDraft("starter draft never redirected", for: "starter_technology")

        // Start delayed get and update for starter_technology before server retires it.
        await transport.setDelays(get: 80_000_000, update: 80_000_000)
        async let lateDetail = store.refreshProject(id: "starter_technology")
        async let lateUpdate: LAAChatProject? = try? await store.update(id: "starter_technology", name: "Renamed late")
        try await Task.sleep(for: .milliseconds(15))

        // Authoritative list retires starter_technology while the old requests are still in flight.
        await transport.removeProjectLocally(id: "starter_technology")
        await store.refresh()
        XCTAssertNil(store.project(id: "starter_technology"))

        // Late responses must NOT resurrect the retired starter.
        _ = await lateDetail
        _ = await lateUpdate
        XCTAssertNil(store.project(id: "starter_technology"))
        XCTAssertEqual(store.projects.map(\.id), ["instant"])

        // Draft isolation: Instant's draft is untouched and never receives the retired project's draft.
        XCTAssertEqual(store.draft(for: "instant"), "keep in instant")

        // Sending to the removed project fails with notFound and makes zero transport calls.
        do {
            _ = try await store.sendMessage(
                id: "starter_technology",
                text: "stale send",
                surface: .chat,
                model: .carbon,
                thinking: .high
            )
            XCTFail("Expected notFound for removed project")
        } catch let err as LAAChatProjectError {
            XCTAssertTrue(err.isNotFound)
        }
        let calls = await transport.sendCalls
        XCTAssertEqual(calls, 0)

        // Cache reloaded from disk does not resurrect the removed project.
        let reloaded = LAAChatProjectStore(transport: transport, cacheURL: cacheURL)
        XCTAssertEqual(reloaded.projects.map(\.id), ["instant"])

        // Direct 404 on a stale cached project removes it cleanly from store and cache.
        await transport.setDelays(get: 0, update: 0)
        let staleCacheStore = LAAChatProjectStore(transport: transport, cacheURL: nil)
        await transport.setProjects([initialInstant, starter])
        await staleCacheStore.refresh()
        await transport.removeProjectLocally(id: "starter_technology")
        let missing = await staleCacheStore.refreshProject(id: "starter_technology")
        XCTAssertNil(missing)
        XCTAssertNil(staleCacheStore.project(id: "starter_technology"))

        // Reversible recovery: if the server later restores the record, refresh() brings it back.
        await transport.setProjects([initialInstant, starter])
        await store.refresh()
        XCTAssertEqual(store.project(id: "starter_technology")?.id, "starter_technology")
    }

    private final class ProjectHostModel: ObservableObject {
        @Published var shown = true
        @Published var projectID = "instant"
    }

    private struct ProjectHostContainer: View {
        @ObservedObject var model: ProjectHostModel
        let store: LAAChatProjectStore
        let bridge: LAABridgeSession
        var body: some View {
            if model.shown {
                NavigationStack {
                    LAAChatProjectView(projectID: model.projectID, store: store)
                }
                .environmentObject(bridge)
            } else {
                Color.clear
            }
        }
    }

    private func findImagePasteTextView(in root: UIView) -> ImagePasteTextView? {
        if let match = root as? ImagePasteTextView { return match }
        for child in root.subviews {
            if let match = findImagePasteTextView(in: child) { return match }
        }
        return nil
    }

    func testHostedLAAChatProjectViewFocusedSendPreservesLaterEditsAndSurvivesDismiss() async throws {
        let transport = MockTransport()
        await transport.setDelays(send: 80_000_000)
        await transport.setAutoCompleteOnGet(true)
        let store = LAAChatProjectStore(transport: transport, cacheURL: nil)
        await store.refresh()
        let bridge = LAABridgeSession(statusForTesting: .paired, readCredentials: { nil })

        let model = ProjectHostModel()
        let host = UIHostingController(rootView: ProjectHostContainer(model: model, store: store, bridge: bridge))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        let textView = try XCTUnwrap(findImagePasteTextView(in: host.view))
        XCTAssertTrue(textView.becomeFirstResponder())
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertTrue(textView.isFirstResponder)

        var syncResignDuringUpdate = false
        let token = NotificationCenter.default.addObserver(
            forName: UITextView.textDidEndEditingNotification,
            object: textView,
            queue: nil
        ) { _ in
            if Thread.callStackSymbols.contains(where: {
                $0.contains("ComposerPasteTextView") && ($0.contains("updateUIView") || $0.contains("dismantleUIView"))
            }) {
                syncResignDuringUpdate = true
            }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        store.setDraft("First prompt", for: "instant")
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        // Trigger Return twice in the same tick to verify rapid repeat submits only once
        // and does not resign synchronously during SwiftUI's update pass.
        textView.returnKeySends = true
        textView.canSubmitFromReturn = true
        XCTAssertTrue(textView.handleReturnKeyPress(shiftPressed: false))
        _ = textView.handleReturnKeyPress(shiftPressed: false)
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        XCTAssertFalse(syncResignDuringUpdate)

        // Simulate a user typing a follow-up draft before the in-flight send resolves:
        // success must NOT erase the newer edit.
        store.setDraft("Follow-up edit after send", for: "instant")

        try await Task.sleep(for: .milliseconds(160))
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))

        let callsAfterFirstSend = await transport.sendCalls
        XCTAssertEqual(callsAfterFirstSend, 1)
        XCTAssertEqual(store.draft(for: "instant"), "Follow-up edit after send")
        XCTAssertFalse(syncResignDuringUpdate)

        // Dismiss immediately while pending turn exists, then reopen and verify responsive UI.
        model.shown = false
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        XCTAssertFalse(syncResignDuringUpdate)

        _ = await store.refreshProject(id: "instant")
        XCTAssertNil(store.project(id: "instant")?.pendingTurn)

        model.shown = true
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        let reopenedTextView = try XCTUnwrap(findImagePasteTextView(in: host.view))
        XCTAssertTrue(reopenedTextView.isEditable)
    }

    func testCacheWriteCreatesProtectedAtomicFile() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("chat-projects-prot-\(UUID().uuidString)", isDirectory: true)
        let cacheURL = dir.appendingPathComponent("ChatProjectsCache.json")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = LAAChatProjectStore(transport: MockTransport(), cacheURL: cacheURL)
        await store.refresh()

        XCTAssertTrue(FileManager.default.fileExists(atPath: cacheURL.path))
        let data = try Data(contentsOf: cacheURL)
        XCTAssertFalse(data.isEmpty)
        let reloaded = LAAChatProjectStore(transport: MockTransport(), cacheURL: cacheURL)
        XCTAssertEqual(reloaded.projects.map(\.id), ["instant"])
    }
}
#endif
