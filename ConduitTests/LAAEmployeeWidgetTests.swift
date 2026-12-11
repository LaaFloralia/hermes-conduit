#if LAA_BUILD
import XCTest
@testable import Conduit

@MainActor
final class LAAEmployeeWidgetTests: XCTestCase {
    private let dashboardID = UUID(uuidString: "8D516B21-6B3C-4F5A-A0D6-6F6E8B73A901")!

    func testEveryEmployeeHasTheSpecifiedProfileAndArtwork() {
        let expected = [
            "monet": "Monet", "monet-uncensored": "Monet（無検閲）", "cmo": "Flora", "cfo": "Morgan",
            "cpo": "Kepler", "cto": "Ada", "clo": "Solon", "cso": "Talos",
            "design": "Iris", "researcher": "Fermi", "reviewer": "Veritas",
            "argus": "Argus", "cro": "Shannon"
        ]
        XCTAssertEqual(LAAWidgetEmployee.allCases.count, expected.count)
        XCTAssertEqual(LAAWidgetEmployee.defaultEmployee, .monet)
        for employee in LAAWidgetEmployee.allCases {
            XCTAssertEqual(employee.name, expected[employee.rawValue])
            XCTAssertEqual(employee.profile, "laa-\(employee.rawValue)")
            XCTAssertEqual(LAAWidgetEmployee.forProfile(employee.profile), employee)
            XCTAssertEqual(employee.heroImage, "LAAEmployee-\(employee.rawValue)-hero")
        }
        XCTAssertNil(LAAWidgetEmployee.forProfile("laa-unknown"))
        for retired in ["laa-ciel", "laa-ciel-uncensored", "laa-cos", "laa-cio"] {
            XCTAssertNil(LAAWidgetEmployee.forProfile(retired))
            XCTAssertNil(LAAWidgetEmployee(rawValue: String(retired.dropFirst(4))))
        }
    }

    func testEveryEmployeeLinkPreservesProfileDashboardAndAction() throws {
        let current = WidgetWorkspaceID(dashboardID: dashboardID, profile: "default")
        let snapshot = WidgetSnapshot(appLanguage: "ja", currentWorkspaceID: current, workspaces: [])
        for employee in LAAWidgetEmployee.allCases {
            for action in [WidgetLaunchAction.employeeChat, .talk] {
                let link = LAAEmployeeWidgetLinks.link(employee: employee, action: action, snapshot: snapshot)
                let decoded = try XCTUnwrap(WidgetLaunchLink(url: link.url))
                XCTAssertEqual(decoded.action, action)
                XCTAssertEqual(decoded.workspace?.dashboardID, dashboardID)
                XCTAssertEqual(decoded.workspace?.profile, employee.profile)
                XCTAssertNil(decoded.reference)
            }
        }
    }

    func testNoDashboardKeepsEmployeeAndReportsMissingDestination() async throws {
        let link = LAAEmployeeWidgetLinks.link(employee: .argus, action: .talk, snapshot: nil)
        XCTAssertEqual(link.workspace?.dashboardID, LAAEmployeeWidgetLinks.unresolvedDashboard)
        XCTAssertEqual(link.workspace?.profile, "laa-argus")
        let state = try makeState(dashboards: [])
        _ = state.handleScenePhase(.active)
        let result = await state.prepareWidgetLaunch(link, lease: WidgetLaunchLease(isCurrent: { true }))
        XCTAssertEqual(result, .failed(LAAEmployeeWidgetLinks.missingDashboardMessage))
    }

    func testMissingProfileIsExplainedRatherThanOpeningAnotherEmployee() async throws {
        let dashboard = SavedDashboard(id: dashboardID, label: "Test", normalizedURL: "https://widget-test.invalid")
        let state = try makeState(dashboards: [dashboard])
        _ = state.handleScenePhase(.active)
        state.isConnected = true
        state.profiles = ["default"]
        state.widgetSettledCatalogOwner = WidgetWorkspaceID(dashboardID: dashboardID, profile: "default")
        let snapshot = WidgetSnapshot(appLanguage: "ja", currentWorkspaceID: state.widgetSettledCatalogOwner, workspaces: [])
        let link = LAAEmployeeWidgetLinks.link(employee: .cso, action: .employeeChat, snapshot: snapshot)
        let result = await state.prepareWidgetLaunch(link, lease: WidgetLaunchLease(isCurrent: { true }))
        XCTAssertEqual(result, .failed(LAAEmployeeWidgetLinks.missingProfileMessage))
        XCTAssertNotEqual(state.activeProfile, "laa-cso")
    }

    func testOfflineReconnectDefersWithoutOpeningAnotherProfile() async throws {
        let dashboard = SavedDashboard(id: dashboardID, label: "Test", normalizedURL: "https://widget-test.invalid")
        let state = try makeState(dashboards: [dashboard])
        _ = state.handleScenePhase(.active)
        state.isConnected = false
        state.isConnecting = true
        let snapshot = WidgetSnapshot(appLanguage: "ja", currentWorkspaceID:
            WidgetWorkspaceID(dashboardID: dashboardID, profile: "default"), workspaces: [])
        let link = LAAEmployeeWidgetLinks.link(employee: .argus, action: .talk, snapshot: snapshot)

        let result = await state.prepareWidgetLaunch(link, lease: WidgetLaunchLease(isCurrent: { true }))

        XCTAssertEqual(result, .deferred)
        XCTAssertNotEqual(state.activeProfile, "laa-argus")
    }

    func testEmptyEmployeeCatalogCreatesConversationInThatProfile() async throws {
        let dashboard = SavedDashboard(id: dashboardID, label: "Test", normalizedURL: "http://127.0.0.1")
        let state = try makeState(dashboards: [dashboard])
        state.setActiveProfileForTesting("laa-monet")
        let connection = HermesConnection(baseUrl: dashboard.normalizedURL, ticket: "test")
        let transport = ClarifyFakeTransport()
        let socket = ClarifyFakeSocket()
        transport.nextSocket = { socket }
        let client = HermesClient(connection: connection, profile: "laa-monet",
                                  transportFactory: { transport }, keepaliveInterval: nil, monitorsPath: false)
        defer {
            state.client = nil
            client.disconnect()
        }
        var createProfiles: [String?] = []
        socket.onSend = { [weak socket] in
            guard let socket, let text = socket.sentTexts.last,
                  let request = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
                  request["method"] as? String == "session.create", let id = request["id"] as? Int else { return }
            createProfiles.append((request["params"] as? [String: Any])?["profile"] as? String)
            socket.deliver(#"{"jsonrpc":"2.0","id":\#(id),"result":{"session_id":"new-monet","stored_session_id":"new-monet","profile":"laa-monet"}}"#)
        }
        transport.open(socket)
        try await client.connect()
        socket.deliver(#"{"jsonrpc":"2.0","method":"event","params":{"type":"gateway.ready","payload":{"reasoning_delta_optin":false}}}"#)
        state.connection = connection
        state.client = client
        state.isConnected = client.isConnected
        state.profiles = ["default", "laa-monet"]
        state.sessions = []
        let workspace = WidgetWorkspaceID(dashboardID: dashboardID, profile: "laa-monet")
        state.widgetSettledCatalogOwner = workspace
        let link = try XCTUnwrap(WidgetLaunchLink(action: .employeeChat, workspace: workspace, reference: nil))

        let result = await state.performWidgetLaunch(link, lease: WidgetLaunchLease(isCurrent: { true }))

        XCTAssertEqual(result, .handled)
        XCTAssertEqual(state.activeSessionId, "new-monet")
        XCTAssertEqual(state.activeProfile, "laa-monet")
        XCTAssertEqual(createProfiles, ["laa-monet"], "An empty catalog creates once, in the selected employee's profile")
        XCTAssertTrue(client.laaHasAttachment("new-monet"))
    }

    /// A tapped employee's chat shows at once (the opening screen) while the
    /// launch waits; backing out drops the launch so it can't come back later.
    func testEmployeeChatOpensAtOnceAndBackingOutDropsTheLaunch() throws {
        let dashboard = SavedDashboard(id: dashboardID, label: "Test", normalizedURL: "https://widget-test.invalid")
        let state = try makeState(dashboards: [dashboard])
        state.setActiveProfileForTesting("laa-monet")
        state.isConnected = false
        state.isConnecting = true
        let workspace = WidgetWorkspaceID(dashboardID: dashboardID, profile: "laa-cso")
        let link = try XCTUnwrap(WidgetLaunchLink(action: .employeeChat, workspace: workspace, reference: nil))

        XCTAssertTrue(state.routeWidgetLaunchURL(link.url))
        XCTAssertEqual(state.laaOpeningEmployeeChat, "laa-cso")

        state.laaCancelOpeningEmployeeChat()
        XCTAssertNil(state.laaOpeningEmployeeChat)
        XCTAssertNil(state.widgetLaunchCoordinator.pendingLink)
    }

    func testOnlyEmployeeChatLaunchesShowTheOpeningScreen() throws {
        let dashboard = SavedDashboard(id: dashboardID, label: "Test", normalizedURL: "https://widget-test.invalid")
        let state = try makeState(dashboards: [dashboard])
        let workspace = WidgetWorkspaceID(dashboardID: dashboardID, profile: "laa-argus")
        let newChat = try XCTUnwrap(WidgetLaunchLink(action: .newChat, workspace: workspace, reference: nil))
        let chat = try XCTUnwrap(WidgetLaunchLink(action: .employeeChat, workspace: workspace, reference: nil))

        state.widgetLaunchPendingLinkChanged(newChat)
        XCTAssertNil(state.laaOpeningEmployeeChat, "a New Chat shows as its own pending chat")
        XCTAssertEqual(state.pendingNewChat, workspace)
        state.widgetLaunchPendingLinkChanged(chat)
        XCTAssertEqual(state.laaOpeningEmployeeChat, "laa-argus")
        XCTAssertNil(state.pendingNewChat)
        // The launch's result arrives after the pending link clears: the
        // opening screen keeps its employee until that result is known.
        state.widgetLaunchPendingLinkChanged(nil)
        XCTAssertEqual(state.laaOpeningEmployeeChat, "laa-argus")
        state.laaEmployeeChatLaunchEnded(chat, outcome: .handled)
        XCTAssertNil(state.laaOpeningEmployeeChat)
        // Nothing pending: there is no launch to drop.
        state.laaCancelOpeningEmployeeChat()
        XCTAssertNil(state.laaOpeningEmployeeChat)
    }

    /// Owner, 2026-12-04: the widget's Chat is All Staff and its Call is
    /// Monet, so the app receives Monet's chat (All Staff) and Monet's call
    /// whatever employee the widget shows.
    func testWidgetChatResolvesToAllStaffAndCallToMonet() throws {
        let dashboard = SavedDashboard(id: dashboardID, label: "Test", normalizedURL: "https://widget-test.invalid")
        let snapshot = WidgetSnapshot(appLanguage: "ja", currentWorkspaceID: WidgetWorkspaceID(dashboardID: dashboardID, profile: "laa-cto"),
                                      workspaces: [])
        let chat = try XCTUnwrap(WidgetLaunchLink(url: LAAEmployeeWidgetLinks.chat(snapshot: snapshot).url))
        let call = try XCTUnwrap(WidgetLaunchLink(url: LAAEmployeeWidgetLinks.call(snapshot: snapshot).url))
        XCTAssertEqual(chat.action, .employeeChat)
        XCTAssertEqual(chat.workspace, WidgetWorkspaceID(dashboardID: dashboardID, profile: LAAGroup.monet))
        XCTAssertNil(chat.reference)
        XCTAssertEqual(call.action, .talk)
        XCTAssertEqual(call.workspace, WidgetWorkspaceID(dashboardID: dashboardID, profile: LAAGroup.monet))
        XCTAssertNil(call.reference)
        XCTAssertTrue(LAAWidgetEmployee.allCases.filter { $0 != .monet }.allSatisfy { $0.profile != chat.workspace?.profile })

        // The app reads Monet's reference-free chat as All Staff.
        let groups = LAAGroupsStore.shared
        let priorDashboardID = groups.dashboardID
        let cacheKey = "laa.groups.listing.v1"
        let priorCache = UserDefaults.standard.object(forKey: cacheKey)
        defer {
            UserDefaults.standard.set(priorCache, forKey: cacheKey)
            groups.restore(dashboardID: priorDashboardID ?? UUID())
        }
        let allStaff = LAAGroup(id: LAAGroup.allStaffID, kind: .allStaff, name: "All Staff",
                                members: [LAAGroup.monet, "laa-cto"], main: LAAGroup.monet, context: "", sessionID: "all-staff-session")
        groups.adopt(LAAGroupsListing(groups: [allStaff], direct: [LAAGroup.monet: "direct-monet"]), dashboardID: dashboardID)
        let state = try makeState(dashboards: [dashboard])
        let workspace = try XCTUnwrap(chat.workspace)
        XCTAssertEqual(state.laaEmployeeChatReference(chat, workspace: workspace)?.sessionID, "all-staff-session")

        // Chat reaches the router as Monet's opening chat while connecting
        // (cold launch). Call is the plain Monet Talk link the existing Talk
        // routing tests cover (`AppStateWidgetLaunchTests`).
        state.setActiveProfileForTesting("laa-cto")
        state.isConnected = false
        state.isConnecting = true
        XCTAssertTrue(state.routeWidgetLaunchURL(chat.url))
        XCTAssertEqual(state.laaOpeningEmployeeChat, LAAGroup.monet)
        XCTAssertEqual(state.widgetLaunchCoordinator.pendingLink, chat)
        state.laaCancelOpeningEmployeeChat()
        XCTAssertEqual(call, WidgetLaunchLink(action: .talk, workspace: WidgetWorkspaceID(dashboardID: dashboardID, profile: LAAGroup.monet),
                                              reference: nil))
    }

    private func makeState(dashboards: [SavedDashboard]) throws -> AppState {
        let suite = "LAAEmployeeWidgetTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return AppState(defaults: defaults, loadSavedConnection: false,
            dashboardRegistry: SavedDashboardRegistry(activeDashboardID: dashboards.first?.id, dashboards: dashboards),
            clearSessionPresentationCache: {}, sessionPresentationCache: SessionPresentationCache(defaults: defaults))
    }
}
#endif
