#if LAA_BUILD
import Foundation
import XCTest
@testable import Conduit

/// Hermes stores a new chat only at its first message, so the catalog reads
/// after New Chat don't list it. These hold the new chat to its employee
/// until Hermes does. Synthetic rows only.
@MainActor
final class LAANewChatRetentionTests: XCTestCase {
    private let profiles = ["laa-monet-uncensored", "laa-monet"]

    private final class Server {
        var rows: [SessionSummary] = []
        var created = 0
        var opened: [String] = []
        var reads = 0
        var gone: Set<String> = []
    }

    private func row(_ id: String, profile: String, title: String = "Previous", at: TimeInterval = 1) -> SessionSummary {
        SessionSummary(id: id, storedSessionId: id, alternateIds: [], title: title, model: "Fixture", updatedLabel: "",
                       lastActivityAt: at, profile: profile, source: .chat, isActive: false, isArchived: false,
                       lineageRootId: nil)
    }

    private func makeState(_ profile: String, server: Server) async throws -> (AppState, WidgetWorkspaceID) {
        let dashboard = SavedDashboard(id: UUID(), label: "Fixture", normalizedURL: "https://new-chat.invalid")
        let defaults = makeScratchDefaults("LAANewChatRetentionTests-\(profile)")
        let state = AppState(
            defaults: defaults, loadSavedConnection: false,
            dashboardRegistry: .init(activeDashboardID: dashboard.id, dashboards: [dashboard]),
            sessionCatalogLoader: { _ in server.reads += 1; return server.rows },
            chatResumeLifecycleOperations: ChatResumeLifecycleOperations(
                openSession: { _, id, _ in
                    server.opened.append(id)
                    if server.gone.contains(id) { throw RpcError(code: 4007, message: "session not found") }
                    return SessionResumeResult(sessionId: id, storedSessionId: id, messages: [],
                                               snapshot: SessionRuntimeSnapshot(object: ["running": .bool(false)]))
                },
                refreshContext: { _, _ in }
            ),
            sessionPresentationCache: SessionPresentationCache(defaults: defaults), composerDraftStore: .init())
        _ = state.handleScenePhase(.active)
        state.deviceConditionsChanged(.init(pathSatisfied: true))
        state.showLogin = false
        state.setActiveProfileForTesting(profile)
        let connection = HermesConnection(baseUrl: dashboard.normalizedURL, ticket: "test")
        state.connection = connection
        state.client = try await connectedClient(connection, profile: profile)
        state.isConnected = true
        state.profiles = profiles
        state.sessions = server.rows
        let workspace = WidgetWorkspaceID(dashboardID: dashboard.id, profile: profile)
        state.widgetSettledCatalogOwner = workspace
        state.widgetSessionCreatorOverride = { _, _ in
            server.created += 1
            return ("runtime-\(server.created)", "stored-\(server.created)", profile)
        }
        return (state, workspace)
    }

    /// Answers every RPC with an empty result; nothing leaves the test.
    private func connectedClient(_ connection: HermesConnection, profile: String) async throws -> HermesClient {
        let client = HermesClient(connection: connection, profile: profile,
                                  transportFactory: { LAAClarifyFixtureTransport() },
                                  keepaliveInterval: nil, monitorsPath: false)
        try await client.connect()
        addTeardownBlock { @MainActor in client.disconnect() }
        return client
    }

    private func wait(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<1_000 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail(what)
    }

    private func create(_ state: AppState, _ server: Server) async throws {
        let before = server.reads
        state.startNewChat()
        state.startNewChat()
        try await wait("the new chat did not start") { !state.isStartingNewChat }
        // The read New Chat itself starts, which used to drop the new row.
        try await wait("New Chat did not read the list") { server.reads > before }
        await state.loadSessions(forceRefresh: true)
    }

    func testNewChatStaysListedAndReopensBeforeHermesListsIt() async throws {
        for profile in profiles {
            let server = Server()
            server.rows = [row("previous", profile: profile)]
            let (state, workspace) = try await makeState(profile, server: server)

            try await create(state, server)

            XCTAssertEqual(server.created, 1, "\(profile): a double tap creates one chat")
            XCTAssertEqual(state.activeSessionId, "runtime-1", profile)
            let listed = state.sessions.filter { $0.id == "stored-1" }
            XCTAssertEqual(listed.count, 1, "\(profile): the reload keeps the new chat")
            XCTAssertEqual(listed.first?.profile, profile)
            XCTAssertEqual(listed.first?.isActive, true)

            // Another chat, then the employee again from the previous one.
            _ = await state.openSession("previous")
            XCTAssertEqual(state.activeSessionId, "previous", profile)
            await state.loadSessions(forceRefresh: true)
            XCTAssertEqual(state.sessions.first { $0.id == "stored-1" }?.isActive, false, profile)
            _ = await state.openSession("stored-1")
            XCTAssertEqual(server.opened.last, "stored-1", profile)

            let link = try XCTUnwrap(WidgetLaunchLink(action: .employeeChat, workspace: workspace, reference: nil))
            state.widgetLaunchCoordinator.receive(link)
            try await wait("the employee's chat did not open") { !state.widgetLaunchCoordinator.hasPendingRequest }
            XCTAssertEqual(state.activeSessionId, "stored-1", "\(profile): the employee opens the new chat")
            XCTAssertEqual(server.created, 1, "\(profile): opening it creates nothing")
        }
    }

    /// The reported path: New Chat, Back, then a tap on the employee.
    func testEmployeeTapRightAfterNewChatOpensItNotThePreviousChat() async throws {
        for profile in profiles {
            let server = Server()
            server.rows = [row("previous", profile: profile)]
            let (state, workspace) = try await makeState(profile, server: server)
            try await create(state, server)

            let link = try XCTUnwrap(WidgetLaunchLink(action: .employeeChat, workspace: workspace, reference: nil))
            state.widgetLaunchCoordinator.receive(link)
            try await wait("the employee's chat did not open") { !state.widgetLaunchCoordinator.hasPendingRequest }

            XCTAssertFalse(server.opened.contains("previous"), "\(profile): the previous chat opened")
            XCTAssertTrue(["runtime-1", "stored-1"].contains(state.activeSessionId ?? ""), profile)
            XCTAssertEqual(server.created, 1, profile)
        }
    }

    func testHermesRowReplacesTheKeptOneAndItsRemovalIsFollowed() async throws {
        for profile in profiles {
            let server = Server()
            server.rows = [row("previous", profile: profile)]
            let (state, _) = try await makeState(profile, server: server)
            try await create(state, server)

            server.rows.insert(row("stored-1", profile: profile, title: "Titled by Hermes", at: 2), at: 0)
            await state.loadSessions(forceRefresh: true)
            XCTAssertEqual(state.sessions.filter { $0.id == "stored-1" }.map(\.title), ["Titled by Hermes"], profile)

            server.rows.removeFirst()
            await state.loadSessions(forceRefresh: true)
            XCTAssertFalse(state.sessions.contains { $0.id == "stored-1" }, "\(profile): deleted elsewhere stays deleted")
        }
    }

    /// Hermes lost the unsent chat (a restart): the tap moves on, once.
    func testEmployeeTapMovesOnWhenHermesLostTheUnsentChat() async throws {
        for profile in profiles {
            let server = Server()
            server.rows = [row("previous", profile: profile)]
            let (state, workspace) = try await makeState(profile, server: server)
            try await create(state, server)
            // A reconnect: the new socket holds no chat, so the tap resumes.
            state.client = try await connectedClient(XCTUnwrap(state.connection), profile: profile)
            server.gone = ["stored-1"]

            let link = try XCTUnwrap(WidgetLaunchLink(action: .employeeChat, workspace: workspace, reference: nil))
            state.widgetLaunchCoordinator.receive(link)
            try await wait("the employee's chat did not open") { !state.widgetLaunchCoordinator.hasPendingRequest }
            XCTAssertEqual(server.opened, ["stored-1", "previous"], profile)
            XCTAssertEqual(state.activeSessionId, "previous", profile)
            await state.loadSessions(forceRefresh: true)
            XCTAssertFalse(state.sessions.contains { $0.id == "stored-1" }, profile)
            XCTAssertEqual(server.created, 1, profile)
        }
    }

    func testKeptChatFollowsItsProfileAndItsRemoval() async throws {
        let server = Server()
        let (state, _) = try await makeState("laa-monet-uncensored", server: server)
        try await create(state, server)

        state.setActiveProfileForTesting("laa-monet")
        await state.loadSessions(forceRefresh: true)
        XCTAssertFalse(state.sessions.contains { $0.id == "stored-1" }, "another employee never lists it")

        state.setActiveProfileForTesting("laa-monet-uncensored")
        await state.loadSessions(forceRefresh: true)
        let kept = try XCTUnwrap(state.sessions.first { $0.id == "stored-1" })
        state.removeSessionFromLiveCatalog(kept)
        await state.loadSessions(forceRefresh: true)
        XCTAssertFalse(state.sessions.contains { $0.id == "stored-1" }, "a deleted new chat stays deleted")
    }
}
#endif
