#if LAA_BUILD
import LAAKit
import SwiftUI

/// The LAA list is a presentation of the existing Hermes state. Employee
/// taps use the same identity-preserving route as the employee widget.
@MainActor
struct LAAChatsView: View {
    @ObservedObject var appState: AppState
    @EnvironmentObject private var bridge: LAABridgeSession
    @EnvironmentObject private var usageState: LAAUsageState
    /// The Mac's list column asks for a highlighted row and forwards the
    /// menu bar's search, reload and new-chat requests. The phone passes none.
    var selection: LAAChatsListSelection? = nil
    var sharedProjectStore: LAAChatProjectStore? = nil
    var onOpenProject: ((LAAChatProject) -> Void)? = nil
    var showsGlassTabBar = false
    var onOpenUsage: ((LAAUsagePresentation) -> Void)? = nil
    var onOpenSearch: (() -> Void)? = nil
    @ObservedObject private var groupsStore = LAAGroupsStore.shared
    @Environment(\.v2Shell) private var shell
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaSettingsAction) private var settings
    @State private var showingGroupEditor = false
    @State private var deletion: LAAGroup?
    @State private var deletingGroup = false
    @State private var deletionFailure: String?
    @State private var showingProjectEditor = false
    @State private var openedProjectID: String?
    @State private var ownedProjectStore = LAAChatProjectStore()
    /// Kept previews: a staff profile's latest chat by profile, and Monet's
    /// conversations (its 1:1 and every group) by session id.
    @State private var cachedPreviews: [String: OfflineCachedMessage] = [:]
    @State private var previewDashboard: UUID?

    private var projectStore: LAAChatProjectStore { sharedProjectStore ?? ownedProjectStore }

    private struct PreviewRequest: Hashable {
        let dashboard: UUID?
        let profiles: [String]
        /// Monet's conversations whose kept copy gives a row its preview.
        let monetSessions: [String]
        let visible: Bool
    }

    private var previewRequest: PreviewRequest {
        PreviewRequest(dashboard: appState.activeDashboardID, profiles: appState.profiles,
                       monetSessions: monetSessionIDs, visible: shown)
    }

    /// The listing, when it is this dashboard's.
    private var listing: LAAGroupsListing? {
        groupsStore.dashboardID == appState.activeDashboardID ? groupsStore.listing : nil
    }

    private var monetSessionIDs: [String] {
        guard let listing else { return [] }
        return [listing.direct[LAAGroup.monet]].compactMap { $0 } + listing.groups.map(\.sessionID)
    }

    private var isRootCovered: Bool { shell.isRootCovered || openedProjectID != nil }
    private var shown: Bool { shell.isTabActive && !isRootCovered }

    private var snapshot: LAAChatsSnapshot {
        let open = openRow
        let live = open == nil ? nil : LAAChatsPreview.latest(appState.messages)
        let monetDirect = self.monetDirect
        let people = LAAStaff.allCases.compactMap { staff -> LAAChatsPerson? in
            let expected = "laa-\(staff.rawValue)"
            let found = appState.profiles.first { AppState.profilesMatch($0, expected) }
            // Keep Dots identifiable while profiles reconnect, but never route it to Monet.
            guard staff == .monet || staff == .monetDots || found != nil else { return nil }
            let profile = found ?? expected
            let name = staff.name
            // Monet's row is its 1:1 (`Monet｜個別`) once the listing names
            // it: a group's words never stand under Monet.
            let direct = staff == .monet ? monetDirect : nil
            let localMessage = open == .person(profile) ? live : nil
            let cached = cachedPreview(direct ?? profile)
            let rosterPreview = direct != nil ? nil
                : appState.botRoster.first(where: { AppState.profilesMatch($0.name, profile) })?.lastPreview
            let preview = LAAChatsPreview.choose(live: localMessage, cached: cached, roster: rosterPreview)
            return LAAChatsPerson(profile: profile, name: name, role: staff.role,
                                  available: found == expected,
                                  lastMessage: preview.map { LAAChatsPreview.excerpt($0.text) },
                                  lastMessageAt: preview?.timestamp.flatMap(MessageTimestampFormatter.date(from:)))
        }
        let groupsState: LAAChatsLoadState
        if !appState.isConnected {
            groupsState = appState.isConnecting ? .loading : .offline
        } else {
            switch groupsStore.phase {
            case .idle, .loading: groupsState = listing == nil ? .loading : .ready
            case .ready: groupsState = .ready
            case .unsupported: groupsState = .unsupported
            case .failed(let message): groupsState = .failed(message)
            }
        }
        let sessionUnread = unreadBySession(Set(monetSessionIDs))
        var unread = appState.unreadChatCounts(profiles: Set(people.map(\.profile)))
        // Monet's profile holds every group too: its row counts its 1:1 only.
        if let direct = monetDirect { unread[LAAGroup.monet] = sessionUnread[direct] ?? 0 }
        let groups = (listing?.groups ?? []).map { group -> LAAChatsGroupRow in
            let liveRow: ChatMessage? = open == .group(group.id)
                ? (group.kind == .routines ? LAAChatsPreview.latestInRoutines(appState.messages) : live)
                : nil
            let cachedRow = cachedPreview(group.sessionID)
            let previewText: String?
            let previewTimestamp: String?
            if let liveRow {
                previewText = LAAChatsPreview.groupExcerpt(role: liveRow.role, text: liveRow.content, speaker: liveRow.laaSpeaker)
                previewTimestamp = liveRow.timestamp
            } else if let cachedRow {
                previewText = LAAChatsPreview.groupExcerpt(role: cachedRow.role, text: cachedRow.content, speaker: cachedRow.laaSpeaker)
                previewTimestamp = cachedRow.timestamp
            } else {
                previewText = nil
                previewTimestamp = nil
            }
            return LAAChatsGroupRow(group: group,
                                    lastMessage: previewText,
                                    lastMessageAt: previewTimestamp.flatMap(MessageTimestampFormatter.date(from:)),
                                    unread: sessionUnread[group.sessionID] ?? 0)
        }
        return LAAChatsSnapshot(
            people: people,
            rooms: [],
            groupsState: groupsState,
            canCreateChat: appState.canTapNewChat,
            canCreateGroup: appState.isConnected && (appState.client?.laaHasGroups ?? false),
            unreadByProfile: unread.filter { $0.value > 0 },
            groups: groups
        )
    }

    private enum OpenRow: Equatable { case person(String), group(String) }

    /// The row whose conversation is open in this app: a group (one of
    /// Monet's conversations), else the profile's 1:1. Rooms open none.
    private var openRow: OpenRow? {
        guard appState.activeRoomSurface == nil else { return nil }
        if let group = appState.laaActiveGroup { return .group(group.id) }
        return .person(appState.conversationIdentityProfile)
    }

    private var monetDirect: String? { listing?.direct[LAAGroup.monet] }

    private func cachedPreview(_ key: String) -> OfflineCachedMessage? {
        previewDashboard == appState.activeDashboardID ? cachedPreviews[key] : nil
    }

    /// Unread messages in Monet's 1:1 and each group, by session id, from the
    /// chat lists already loaded (no extra read). Absent: not loaded.
    private func unreadBySession(_ ids: Set<String>) -> [String: Int] {
        guard !ids.isEmpty else { return [:] }
        var counts: [String: Int] = [:]
        func add(_ row: SessionSummary) {
            guard !row.isArchived,
                  let key = ([row.id, row.storedSessionId].compactMap { $0 } + row.alternateIds).first(where: ids.contains),
                  counts[key] == nil else { return }
            counts[key] = appState.chatReadState.unreadCount(row, profile: appState.rowProfile(row)) ?? 0
        }
        appState.sessions.forEach(add)
        if appState.allProfilesCatalog.isLoaded, appState.allProfilesCatalog.dashboardID == appState.activeDashboardID {
            appState.allProfilesCatalog.sessions.forEach(add)
        }
        return counts
    }

    var body: some View {
        Group {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-LAA_UI_TEST_CHATS") {
                LAAChatsFixtureView()
            } else {
                liveContent
            }
            #else
            liveContent
            #endif
        }
        .task(id: previewRequest) { await refreshLocalPreviews(previewRequest) }
        // The model lineup Chat's menus offer comes from Work's catalog
        // (LAAChatModelAllowList); read it when the list is first shown.
        .task(id: bridge.revision) {
            await LAAChatModelAllowList.refresh(bridge)
            projectStore.attach(bridge: bridge)
            await projectStore.refresh()
        }
    }

    private var liveContent: some View {
        LAAChatsContent(snapshot: snapshot, settingsAvailable: settings != nil,
                        selection: selection,
                        usageState: usageState,
                        openUsage: onOpenUsage,
                        openUnifiedSearch: onOpenSearch,
                        openPerson: openPerson, callPerson: { person in
            guard let dashboard = appState.activeDashboardID,
                  let link = WidgetLaunchLink(action: .talk,
                    workspace: WidgetWorkspaceID(dashboardID: dashboard, profile: person.profile), reference: nil) else { return }
            _ = appState.routeWidgetLaunchURL(link.url)
        }, openGroup: { group in
            appState.laaOpenGroup(group)
        }, deleteGroup: { group in
            guard !deletingGroup, group.deletable else { return }
            deletion = group
        }, projects: projectStore.displayedProjects, ultra1Status: projectStore.ultra1, openProject: { project in
            if let onOpenProject {
                onOpenProject(project)
            } else {
                openedProjectID = project.id
            }
        }, newProject: {
            showingProjectEditor = true
        }, newChat: {
            appState.startNewChat()
        }, newGroup: {
            showingGroupEditor = true
        }, openSettings: {
            settings?()
        }, retry: {
            Task { await refresh() }
        }, searchChanged: {
            if shown { appState.noteChatListInteraction() }
        })
        .laaTabBarClearance(showsGlassTabBar)
        .transformEnvironment(\.v2Shell) { $0.isRootCovered = $0.isRootCovered || openedProjectID != nil }
        .navigationDestination(item: $openedProjectID) { projectID in
            LAAChatProjectView(projectID: projectID, store: projectStore)
                .laaHidesTabBar()
        }
        .onChange(of: appState.activeDashboardID) { _, _ in deletion = nil }
        .confirmationDialog(LAACopy.Groups.deleteTitle, isPresented: Binding(
            get: { deletion != nil }, set: { if !$0 { deletion = nil } }
        ), titleVisibility: .visible, presenting: deletion) { group in
            Button(LAACopy.Groups.delete, role: .destructive) { deleteGroup(group) }
            Button("キャンセル", role: .cancel) {}
        } message: { group in
            Text(verbatim: "「\(group.name)」\n\(LAACopy.Groups.deleteNote)")
        }
        .alert(LAACopy.Groups.delete, isPresented: Binding(
            get: { deletionFailure != nil }, set: { if !$0 { deletionFailure = nil } }
        )) { Button("OK", role: .cancel) {} } message: { Text(verbatim: deletionFailure ?? "") }
        .sheet(isPresented: $showingGroupEditor) {
            LAAGroupEditor(group: nil) { showingGroupEditor = false }
                .environmentObject(appState)
        }
        .sheet(isPresented: $showingProjectEditor) {
            LAAChatProjectEditor(store: projectStore) { created in
                if let onOpenProject {
                    onOpenProject(created)
                } else {
                    openedProjectID = created.id
                }
            }
        }
        .task(id: "\(appState.activeDashboardID?.uuidString ?? "-")|\(appState.activeProfile)|\(appState.isConnected)|\(appState.turnState == .synchronizing)|\(shown)") {
            guard shown else { return }
            // The catalog, roster and group listing are independent reads:
            // start them together instead of waiting for each round trip in
            // turn. The listing kept on this device shows until its read lands.
            if let dashboard = appState.activeDashboardID { groupsStore.restore(dashboardID: dashboard) }
            async let catalog: Void = appState.loadSessionCatalogIfNeeded()
            guard appState.isConnected else {
                await catalog
                return
            }
            async let roster: Void = appState.refreshBotRoster()
            await loadGroups()
            _ = await (catalog, roster)
        }
        .task(id: "\(appState.activeProfile)|\(shown)") {
            guard shown else { return }
            await appState.runChatListPolling()
        }
        .task(id: "\(appState.activeProfile)|\(appState.isAllProfilesChatsOn)|\(appState.isConnected)|\(shown)") {
            guard shown, appState.isConnected, appState.isAllProfilesChatsOn else { return }
            await appState.runAllProfilesCatalogPolling()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active && shown { appState.chatListBecameActive() }
        }
        .refreshable { await refresh() }
    }

    private func refresh() async {
        projectStore.attach(bridge: bridge)
        async let projectsRefresh: Void = projectStore.refresh()
        // Pulling the offline list tries to connect again; the task keyed on
        // isConnected reloads everything once it succeeds.
        guard appState.isConnected else {
            if !appState.isConnecting { await appState.reconnect() }
            await projectsRefresh
            return
        }
        await appState.loadSessions(forceRefresh: true)
        await appState.refreshBotRoster()
        await loadGroups()
        if appState.isAllProfilesChatsOn { appState.refreshAllProfilesCatalog() }
        await projectsRefresh
    }

    /// The groups section's one read: All Staff, 定期実行 and the owner's
    /// own groups, with Monet's 1:1, from the dashboard's Hermes.
    private func deleteGroup(_ group: LAAGroup) {
        guard !deletingGroup, group.deletable,
              let client = appState.client, let dashboard = appState.activeDashboardID,
              let current = groupsStore.group(id: group.id), current.sessionID == group.sessionID,
              current.name == group.name, current.deletable else {
            deletionFailure = LAACopy.Groups.unavailable
            return
        }
        let wasOpen = appState.laaActiveGroup?.id == group.id
        deletingGroup = true
        Task {
            defer { deletingGroup = false }
            do {
                try await groupsStore.delete(client, dashboardID: dashboard, id: group.id)
                if wasOpen, appState.activeDashboardID == dashboard,
                   appState.laaActiveSessionIDs.contains(group.sessionID), selection?.groupID == group.id {
                    appState.laaOpenGroup(id: LAAGroup.allStaffID)
                }
            } catch {
                guard appState.activeDashboardID == dashboard else { return }
                deletionFailure = LAAGroupsFailure.message(error)
                // A disconnected response may have committed. Read, never replay a delete.
                await groupsStore.load(client, dashboardID: dashboard, force: true)
            }
        }
    }

    private func loadGroups() async {
        guard appState.isConnected, let client = appState.client,
              let dashboard = appState.activeDashboardID else { return }
        await groupsStore.load(client, dashboardID: dashboard)
    }

    private func refreshLocalPreviews(_ request: PreviewRequest) async {
        guard request.visible, let dashboard = request.dashboard else { return }
        let monetSessions = request.monetSessions
        let routinesSession = listing?.group(id: LAAGroup.routinesID)?.sessionID
        // Monet's row reads its 1:1's kept copy once the listing names it.
        let profiles = snapshot.people
            .filter { $0.lastMessage == nil || $0.profile != appState.conversationIdentityProfile }
            .map(\.profile)
            .filter { monetSessions.isEmpty || !AppState.profilesMatch($0, LAAGroup.monet) }
        let directory = appState.laaChatPreviewDirectory
        let result = await Task.detached(priority: .utility) {
            let store = OfflineChatCacheStore(directory: directory)
            var result: [String: OfflineCachedMessage] = [:]
            for profile in profiles {
                guard let snapshot = store.load(dashboardID: dashboard, profile: profile) else { continue }
                let chatIDs = Set(snapshot.sessions.filter { $0.source == .chat }.map(\.id))
                guard let entry = snapshot.transcripts.filter({ chatIDs.contains($0.sessionID) })
                    .max(by: { $0.savedAt < $1.savedAt }),
                      let transcript = store.loadTranscript(entry.sessionID, dashboardID: dashboard, profile: profile) else { continue }
                result[profile] = LAAChatsPreview.latest(transcript.messages)
            }
            // Monet's 1:1 and each group: the kept copy of that conversation.
            for sessionID in monetSessions {
                guard let transcript = store.loadTranscript(sessionID, dashboardID: dashboard, profile: LAAGroup.monet) else { continue }
                result[sessionID] = sessionID == routinesSession
                    ? LAAChatsPreview.latestInRoutines(transcript.messages)
                    : LAAChatsPreview.latest(transcript.messages)
            }
            return result
        }.value
        guard !Task.isCancelled, request == previewRequest else { return }
        previewDashboard = dashboard
        cachedPreviews = result
    }

    private func openPerson(_ person: LAAChatsPerson) {
        guard person.available else { return }
        // Monet's row is its own 1:1, apart from All Staff (owner, 2026-11-29).
        if LAAStaff(profile: person.profile) == .monet, person.available {
            appState.laaOpenMonetDirect()
            return
        }
        guard person.available, LAAStaff(profile: person.profile) != nil,
              let dashboardID = appState.activeDashboardID,
              let link = WidgetLaunchLink(action: .employeeChat,
                  workspace: WidgetWorkspaceID(dashboardID: dashboardID, profile: person.profile), reference: nil) else { return }
        _ = appState.routeWidgetLaunchURL(link.url)
    }
}
#endif
