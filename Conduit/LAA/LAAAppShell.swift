#if LAA_BUILD
import LAAKit
import SwiftUI

/// The LAA tabs reuse Conduit's chat list and conversation screens. The
/// remaining tabs share the LAA Bridge connection independently of Hermes.
struct LAAAppShell: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.scenePhase) private var scenePhase
    let onRequestSettings: () -> Void

    @ObservedObject private var workLinkRequest = LAAWorkLinkRequest.shared
    @ObservedObject private var searchRouter = LAASearchRouter.shared
    @StateObject private var usageState = LAAUsageState()
    @ObservedObject private var dailyRequest = LAABrainDailyRequest.shared
    @ObservedObject private var pushNotifications = PushNotificationService.shared
    @ObservedObject private var pendingVoiceIntents = PendingVoiceIntentStore.shared
    @ObservedObject var employeeCalls: LAAEmployeeCallCoordinator
    @SceneStorage("laa.app.tab") private var storedTab = LAATab.chats.rawValue
    @State private var selectedTab: LAATab = LAAAppShell.normalizedDestination(LAATab.launched ?? .chats)
    @State private var appliedStoredTab = false
    @State private var riseGate = LAAStaffRiseGate()
    @State private var usagePresentation: LAAUsagePresentation?
    @State private var showWeatherSheet = false
    @State private var showNotesUnavailable = false
    @State private var settingsCardOpen = false
    @State private var openSettingsAfterDismiss = false
    @ObservedObject private var tabBarVisibility = LAATabBarVisibility.shared
    @AppStorage(LAAWatchAmbientSource.decisionCountKey) private var decisionCount = 0
    @State private var chatsPath: [V2Route] = []
    @State private var spotlightSyncGate = LAASpotlightSyncGate()
    #if DEBUG
    @State private var seededDailyFixture = false
    #endif

    nonisolated static func normalizedDestination(_ tab: LAATab) -> LAATab {
        switch tab {
        case .chats, .work, .today, .focus, .studio: tab
        case .source: .studio
        case .brain, .usage: .chats
        }
    }

    nonisolated static func restoredTab(rawValue: String) -> LAATab {
        let key = rawValue.lowercased()
        if key == "drive" || key == "source" { return .studio }
        if let tab = LAATab(rawValue: key) { return normalizedDestination(tab) }
        return .chats
    }

    private var requiresLogin: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.environment["CONDUIT_UITEST"] == "1",
           ProcessInfo.processInfo.arguments.contains("-LAA_UI_TEST_FORCE_LOGIN") { return true }
        #endif
        return appState.showLogin || (appState.connection == nil && appState.offlineChatPresentation == nil)
    }

    private var conversationVisible: Bool {
        selectedTab == .chats && chatsPath.last == .conversation
    }

    private var callCoveringTabs: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-LAA_UI_TEST_CALL_COVERS_TABS") { return true }
        #endif
        return LAATabBarVisibility.isCovered(
            legacyCallPresented: appState.isVoiceCallScreenPresented,
            employeeCallActive: employeeCalls.snapshot != nil,
            employeeCallPresented: employeeCalls.isShowingCall
        )
    }

    private var interruptRise: Bool {
        #if DEBUG
        // A test that names an opening is there to see it.
        if !ProcessInfo.processInfo.arguments.contains("-laa-launch-style"),
           ProcessInfo.processInfo.environment["CONDUIT_UITEST"] == "1" || LAATab.launched != nil { return true }
        #endif
        if requiresLogin || employeeCalls.snapshot != nil || employeeCalls.isShowingCall || appState.waitingCall != nil
            || appState.isVoiceCallInProgress || appState.isVoiceCallScreenPresented { return true }
        if workLinkRequest.generation != 0 || dailyRequest.id != nil
            || pushNotifications.pendingTarget != nil || pendingVoiceIntents.hasPendingIntent
            || appState.hasPendingExplicitNavigation
            || appState.laaWidgetUsagePending || appState.pendingConnectLink != nil { return true }
        if searchRouter.pendingTab != nil || searchRouter.pendingChatReveal != 0 || searchRouter.pendingStudioID != nil
            || searchRouter.pendingDocTarget != nil || searchRouter.pendingNotesHandoffURL != nil
            || searchRouter.pendingTaskID != nil || searchRouter.pendingBrainPath != nil { return true }
        if !chatsPath.isEmpty || appState.laaOpeningEmployeeChat != nil || appState.activeRoomSurface != nil { return true }
        return usagePresentation != nil || showWeatherSheet || searchRouter.isPresented || settingsCardOpen
            || showNotesUnavailable || appState.sharedDraftChoice != nil
            || appState.isSettingsSheetPresented || appState.settingsLinkRequest != nil || appState.showModelPicker
            || appState.showContextSheet || appState.showWorkspaceSheet || appState.showGatewaySheet || appState.showAgentsSheet
            || appState.chatCallTranscript != nil || appState.liveVoiceConsentRequest != nil
    }

    var body: some View {
        bar
            .overlay(alignment: .top) {
                if let notice = appState.pinSyncNotice {
                    V2NoticeBanner(notice: notice) { appState.dismissPinSyncNotice(notice.id) }
                        .padding(.horizontal, 16)
                        .padding(.top, 6)
                }
            }
            .environmentObject(bridge)
            .environmentObject(employeeCalls)
            .environmentObject(usageState)
            .modifier(LAADecisionBadgeSync(bridge: bridge, active: scenePhase == .active))
            // A shortcut or widget may start a call outside a chat, and a user
            // may browse other chats/workspaces while a call stays active. Keep
            // a single return bar visible whenever the call's own chat is not on screen.
            .safeAreaInset(edge: .top, spacing: 0) {
                if let context = employeeCalls.snapshot?.context,
                   !conversationVisible || appState.laaOpeningEmployeeChat != nil
                    || context.profile != appState.conversationIdentityProfile
                    || context.conversationID != appState.activeSessionId {
                    LAAInCallBar(calls: employeeCalls, profile: context.profile, conversationID: context.conversationID)
                }
            }
            .tint(LAAColor.link)
            .background(LAAColor.background.ignoresSafeArea())
            .overlay {
                if riseGate.isArmed {
                    let generation = riseGate.generation
                    LAALaunchOpening(
                        interrupted: interruptRise,
                        dismissed: Binding(
                            get: { riseGate.isDismissed || riseGate.generation != generation },
                            set: { dismissed in if dismissed { riseGate.dismiss(generation: generation) } }
                        )
                    )
                }
            }
            .laaSettingsAction(onRequestSettings)
            .laaChromeMeasureReadout()
            .laaOwnerAvatarSync(bridge, active: scenePhase == .active)
            .laaStaffThinkingSync(bridge, active: scenePhase == .active)
            .task(id: "\(bridge.revision)|\(scenePhase == .active)") {
                let active = scenePhase == .active
                if active && bridge.status == .paired {
                    Task { await LAADeviceBuildReporter.shared.report(trigger: "foreground") }
                }
                await usageState.synchronize(bridge: bridge, active: active)
                guard active else { return }
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(120)) } catch { return }
                    guard !Task.isCancelled else { return }
                    await usageState.refreshAutomatically(bridge: bridge)
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { LAAUsageBackground.schedule() }
                if phase == .active { LAAStaffCallActivityController.shared.reconcile(snapshot: employeeCalls.snapshot) }
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                riseGate.scenePhaseDidChange(phase, interrupted: interruptRise)
            }
            .onChange(of: appState.laaWidgetUsagePending, initial: true) { _, pending in
                guard pending else { return }
                usagePresentation = LAAUsagePresentation(source: nil)
                appState.laaWidgetUsagePending = false
                appState.requestSettingsDismissal()
            }
            .sheet(item: $usagePresentation) { presentation in
                LAAUsageSheet(state: usageState, source: presentation.source).environmentObject(bridge)
            }
            .sheet(isPresented: $showWeatherSheet) {
                LAAFukuokaWeatherSheet(
                    reading: LAAWeatherDebugFixture.reading ?? LAAFukuokaWeatherStore.production.read(),
                    store: .production
                )
            }
            .onChange(of: workLinkRequest.generation, initial: true) { _, _ in
                if workLinkRequest.driveLink != nil {
                    selectedTab = .studio
                } else if let candidate = workLinkRequest.url,
                          let handoff = LAANotesHandoff.url(for: candidate) {
                    if workLinkRequest.claim("app.shell.notes") != nil {
                        LAANotesHandoff.open(handoff) {
                            showNotesUnavailable = true
                        }
                    } else {
                        return
                    }
                } else {
                    guard let url = workLinkRequest.url, let host = url.host?.lowercased() else { return }
                    if let routedTab = LAAFocusSection.destinationTab(for: url) {
                        selectedTab = routedTab
                    } else {
                        switch host {
                        case "work": selectedTab = .work
                        case "weather":
                            if workLinkRequest.claim("app.shell.weather") != nil {
                                showWeatherSheet = true
                            }
                        case "brain", "doc", "tasks":
                            if let claimed = workLinkRequest.claim("app.shell.notes") {
                                let fallback = host == "tasks" ? LAANotesHandoff.tasksURL : LAANotesHandoff.rootURL
                                LAANotesHandoff.open(LAANotesHandoff.url(for: claimed) ?? fallback) {
                                    showNotesUnavailable = true
                                }
                            }
                        case "assets", "drive": selectedTab = .studio
                        case "chat":
                            selectedTab = .chats
                            if let group = workLinkRequest.chatGroupTarget, workLinkRequest.claim("app.shell.chat") != nil {
                                appState.laaOpenGroup(id: group)
                            } else if workLinkRequest.claim("app.shell.chat") != nil,
                               let profile = workLinkRequest.chatProfileTarget {
                                let dashboardID = appState.activeDashboardID
                                    ?? appState.savedDashboardRegistry.dashboards.first?.id
                                    ?? LAAEmployeeWidgetLinks.unresolvedDashboard
                                let workspace = WidgetWorkspaceID(dashboardID: dashboardID, profile: profile)
                                if let link = WidgetLaunchLink(action: .employeeChat, workspace: workspace, reference: nil) {
                                    _ = appState.routeWidgetLaunchURL(link.url)
                                }
                            }
                        default: return
                        }
                    }
                }
                appState.requestSettingsDismissal()
            }
            .onChange(of: dailyRequest.id, initial: true) { _, request in
                guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
                guard let request else { return }
                dailyRequest.consume(request)
                LAANotesHandoff.open(LAANotesHandoff.dailyURL) { showNotesUnavailable = true }
                appState.requestSettingsDismissal()
            }
            .onChange(of: searchRouter.pendingTab, initial: true) { _, tab in
                guard let tab else { return }
                searchRouter.pendingTab = nil
                selectSearchTab(tab)
                appState.requestSettingsDismissal()
            }
            .onChange(of: searchRouter.pendingBrainPath, initial: true) { _, path in
                guard let path, !path.isEmpty else { return }
                searchRouter.pendingBrainPath = nil
                LAANotesHandoff.open(LAANotesHandoff.url(forBrainPath: path)) { showNotesUnavailable = true }
                appState.requestSettingsDismissal()
            }
            .onChange(of: searchRouter.pendingDocTarget, initial: true) { _, target in
                guard let target else { return }
                searchRouter.pendingDocTarget = nil
                LAANotesHandoff.open(LAANotesHandoff.url(for: target) ?? LAANotesHandoff.rootURL) { showNotesUnavailable = true }
                appState.requestSettingsDismissal()
            }
            .onChange(of: searchRouter.pendingNotesHandoffURL, initial: true) { _, url in
                guard let url else { return }
                searchRouter.pendingNotesHandoffURL = nil
                LAANotesHandoff.open(url) { showNotesUnavailable = true }
                appState.requestSettingsDismissal()
            }
            .onChange(of: searchRouter.pendingStudioID, initial: true) { _, id in
                guard let id, !id.isEmpty else { return }
                selectedTab = .studio
                appState.requestSettingsDismissal()
            }
            .onChange(of: searchRouter.pendingTaskID, initial: true) { _, id in
                guard let id, !id.isEmpty else { return }
                searchRouter.pendingTaskID = nil
                LAANotesHandoff.open(LAANotesHandoff.url(forTaskID: id)) { showNotesUnavailable = true }
                appState.requestSettingsDismissal()
            }
            .sheet(isPresented: $searchRouter.isPresented) {
                NavigationStack {
                    LAAUnifiedSearchView(onSelectTab: selectSearchTab)
                }
                .environmentObject(appState)
                .environmentObject(bridge)
            }
            .alert(LAANotesHandoff.unavailableTitle, isPresented: $showNotesUnavailable) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(verbatim: LAANotesHandoff.unavailableMessage)
            }
            .task {
                LAAAssetPackBootstrap.activateIfNeeded()
                if #available(iOS 26.4, macOS 26.4, *) {
                    await LAAAssetPackDiagnostics.runIfNeeded()
                }
            }
            .task(id: "\(bridge.revision)|\(scenePhase == .active)|\(appState.botRoster.count)|\(appState.sessions.count)") {
                let revision = bridge.revision
                let rosterCount = appState.botRoster.count
                let sessionCount = appState.sessions.count
                guard LAASpotlightIndexer.isEnabled(),
                      let plan = spotlightSyncGate.plan(
                          active: scenePhase == .active,
                          bridgeRevision: revision,
                          rosterCount: rosterCount,
                          sessionCount: sessionCount
                      ) else { return }
                if plan.delaySeconds > 0 {
                    do {
                        try await Task.sleep(for: .milliseconds(Int((plan.delaySeconds * 1000).rounded())))
                    } catch { return }
                }
                guard !Task.isCancelled, scenePhase == .active, LAASpotlightIndexer.isEnabled() else { return }
                spotlightSyncGate.markSynced(bridgeRevision: revision, rosterCount: rosterCount, sessionCount: sessionCount)
                await LAASpotlightIndexer.syncFromApp(appState: appState, bridge: bridge)
            }
            .environment(\.v2Shell, V2ShellContext(
                pickProfile: { profile in
                    guard profile != appState.activeProfile, !appState.isProfileSwitching else { return }
                    Haptics.medium()
                    Task { await appState.switchProfile(to: profile) }
                },
                values: .init(isTabActive: selectedTab == .chats, isRootCovered: !chatsPath.isEmpty)
            ))
            .onChange(of: conversationVisible, initial: true) { wasVisible, visible in
                // An opening chat keeps the list "covered": the chat underneath
                // isn't on screen yet, so it isn't counted as seen.
                let covered = !visible || appState.laaOpeningEmployeeChat != nil
                if appState.showSidebar != covered { appState.showSidebar = covered }
                // Only leaving drops it: a cold widget launch opens its chat
                // before the screen is up, and must not cancel itself.
                if wasVisible, !visible { appState.laaCancelOpeningEmployeeChat() }
            }
            // A tapped employee's chat shows at once; the conversation replaces
            // the opening screen when the switch lands (LAAConversationRoute).
            .onChange(of: appState.laaOpeningEmployeeChat, initial: true) { old, new in
                if new != nil {
                    appState.requestSettingsDismissal()
                    openConversation()
                } else if old != nil, appState.showSidebar, conversationVisible {
                    // Still covered: the launch ended without opening a chat
                    // (its failure is a notice), so return to the list.
                    closeConversation()
                }
            }
            .onChange(of: appState.showSidebar) { _, covered in
                if !covered, !conversationVisible {
                    if requiresLogin || callCoveringTabs {
                        appState.showSidebar = true
                    } else {
                        openConversation()
                    }
                } else if covered, conversationVisible {
                    closeConversation()
                }
            }
            // Match V2Shell's room lifecycle: popping the room leaves it, but
            // reopening the same room during the transition keeps it alive.
            .onChange(of: chatsPath.contains(.conversation)) { _, pushed in
                guard !pushed, appState.activeRoomSurface != nil else { return }
                let epoch = appState.groupRoomEpoch
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(400))
                    guard !chatsPath.contains(.conversation), appState.activeRoomSurface != nil else { return }
                    if appState.groupRoomEpoch == epoch {
                        appState.closeGroupRoom()
                    } else if !callCoveringTabs {
                        openConversation()
                    }
                }
            }
            .onChange(of: appState.activeRoomSurface?.room.roomID) { old, new in
                if old != nil, new == nil {
                    closeConversation()
                } else if new != nil, !conversationVisible, !callCoveringTabs {
                    openConversation()
                }
            }
            .onChange(of: requiresLogin) { _, needsLogin in
                if needsLogin { chatsPath.removeAll() }
            }
            .onAppear {
                if !appliedStoredTab {
                    appliedStoredTab = true
                    let suppressRestore: Bool
                    #if DEBUG
                    suppressRestore = ProcessInfo.processInfo.environment["CONDUIT_UITEST"] == "1" || LAATab.launched != nil
                    #else
                    suppressRestore = false
                    #endif
                    if !suppressRestore && workLinkRequest.generation == 0 && chatsPath.isEmpty && appState.laaOpeningEmployeeChat == nil {
                        selectedTab = Self.restoredTab(rawValue: storedTab)
                    }
                }
                #if DEBUG
                LAAPluginUITestFixture.seedStatusIfEnabled(appState)
                if !seededDailyFixture && ProcessInfo.processInfo.arguments.contains("-laa-brain-daily-fixture") {
                    seededDailyFixture = true
                    dailyRequest.enqueue()
                }
                #endif
            }
            .onDisappear { appState.showSidebar = false }
    }

    private func selectSearchTab(_ tab: LAATab) {
        if tab == .brain {
            LAANotesHandoff.open(LAANotesHandoff.rootURL) { showNotesUnavailable = true }
            return
        }
        // Search already published the exact Drive URL. Both the sheet callback
        // and pendingTab can fire for one tap; neither should reopen the root.
        selectedTab = tab == .source ? .studio : tab
    }

    @ViewBuilder
    private var bar: some View {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-LAA_UI_TEST_PAIR_ALL") {
            LAANotificationPairAllFixtureScreen()
        } else if ProcessInfo.processInfo.arguments.contains("-LAA_UI_TEST_BACKGROUND") {
            LAABackgroundUITestFixtureScreen()
        } else if ProcessInfo.processInfo.environment["CONDUIT_UITEST"] == "1",
                  ProcessInfo.processInfo.arguments.contains("-LAA_UI_TEST_PLUGIN_CATALOG") {
            LAAPluginCatalogUITestScreen()
        } else {
            normalBar
        }
        #else
        normalBar
        #endif
    }

    /// Keep selection, stacks, safe-area insets and continuous touch tracking
    /// on the same native bar. No overlay or gesture sits over the tabs.
    @ViewBuilder private var nativeTabs: some View {
        if #available(iOS 18, *) {
            TabView(selection: $selectedTab) {
                ForEach(LAATab.destinations) { tab in
                    Tab(value: tab) { root(tab) } label: { tabLabel(tab) }
                        .badge(tab == .work ? decisionCount : 0)
                }
            }
            .tabViewStyle(.tabBarOnly)
        } else {
            TabView(selection: $selectedTab) {
                ForEach(LAATab.destinations) { tab in
                    root(tab)
                        .tabItem { tabLabel(tab) }
                        .badge(tab == .work ? decisionCount : 0)
                        .tag(tab)
                }
            }
        }
    }

    private func tabLabel(_ tab: LAATab) -> some View {
        Label { Text(verbatim: tab.title) } icon: { Image(systemName: tab.symbol) }
    }

    private func root(_ tab: LAATab) -> some View {
        Group {
            if tab == .chats {
                chatsTab.environment(\.laaTabActive, selectedTab == .chats)
            } else {
                LAANonChatTab(tab: tab, isActive: selectedTab == tab,
                              generation: tab == .today ? workLinkRequest.planGeneration
                                  : (tab == .focus ? workLinkRequest.focusGeneration : workLinkRequest.generation),
                              eventID: tab == .today ? workLinkRequest.calendarEvent?.id : nil,
                              calendarID: tab == .today ? workLinkRequest.calendarEvent?.calendarID : nil,
                              usageState: usageState, selectedTab: $selectedTab,
                              onRequestSettings: onRequestSettings)
                    .equatable()
            }
        }
        .environment(\.laaTabBarScope, tab)
        .toolbar(callCoveringTabs || tabBarVisibility.isHidden(for: tab) ? .hidden : .automatic, for: .tabBar)
    }

    private var normalBar: some View {
        nativeTabs
        .environment(\.laaProfileSheet, callCoveringTabs ? nil : $settingsCardOpen)
        .onChange(of: callCoveringTabs) { _, covered in
            if covered {
                openSettingsAfterDismiss = false
                settingsCardOpen = false
            }
        }
        .sheet(isPresented: $settingsCardOpen, onDismiss: {
            guard openSettingsAfterDismiss else { return }
            openSettingsAfterDismiss = false
            onRequestSettings()
        }) {
            LAAProfileSheet {
                openSettingsAfterDismiss = true
                settingsCardOpen = false
            }
            .environmentObject(appState)
            .environmentObject(bridge)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .onChange(of: selectedTab) { _, next in
            settingsCardOpen = false
            storedTab = Self.normalizedDestination(next).rawValue
        }
        .onChange(of: scenePhase) { _, phase in if phase != .active { settingsCardOpen = false } }
        // Hide scrollbar indicators across iPhone tabs so vertical/horizontal scrollbars never clutter phone chrome (fup_d1afac1f5519).
        .scrollIndicators(.hidden)
    }

    @ViewBuilder
    private var chatsTab: some View {
        if requiresLogin {
            LoginView()
                .safeAreaInset(edge: .top) {
                    LAAProfileButton().frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, LAASpacing.horizontal)
                }
        } else {
            NavigationStack(path: $chatsPath) {
                // LAAChatsContent owns the bar (an empty title and the
                // settings button); a title here would repeat the "Chat"
                // heading in the body.
                LAAChatsView(appState: appState,
                             onOpenUsage: { usagePresentation = $0 },
                             onOpenSearch: { searchRouter.present() })
                    .laaInteractivePopEnabled()
                    .navigationDestination(for: V2Route.self) { route in
                        switch route {
                        case .conversation:
                            LAAConversationRoute()
                        case .project(let project):
                            V2ProjectPage(project: project)
                        case .artifacts:
                            V2ArtifactsPage()
                                .laaHidesTabBar()
                        }
                    }
            }
        }
    }

    private func openConversation() {
        selectedTab = .chats
        if chatsPath.last != .conversation { chatsPath.append(.conversation) }
    }

    private func closeConversation() {
        if chatsPath.last == .conversation { chatsPath.removeLast() }
    }
}

/// AppState publishes while a conversation streams. Compare only destination
/// inputs here so those updates do not rebuild the four other tab roots. Their
/// own observable data and environment still update normally; navigation and
/// scroll state stay in the existing tab identity.
private struct LAANonChatTab: View, Equatable {
    let tab: LAATab
    let isActive: Bool
    let generation: UInt64
    let eventID: String?
    let calendarID: String?
    let usageState: LAAUsageState
    @Binding var selectedTab: LAATab
    let onRequestSettings: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.tab == rhs.tab && lhs.isActive == rhs.isActive && lhs.generation == rhs.generation
            && lhs.eventID == rhs.eventID && lhs.calendarID == rhs.calendarID
            && lhs.usageState === rhs.usageState
        // The Binding location and settings action belong to the shell's
        // lifetime, so they do not change when AppState publishes.
    }

    var body: some View {
        Group {
            NavigationStack {
                Group {
                    if tab == .today {
                        LAATodayView(openBrain: { LAASearchRouter.shared.pendingNotesHandoffURL = LAANotesHandoff.dailyURL },
                                     onRequestSettings: onRequestSettings,
                                     initialEventID: eventID, initialCalendarID: calendarID)
                            .id(generation)
                    } else if tab == .focus {
                        LAAFocusView(onRequestSettings: onRequestSettings)
                    } else if tab == .studio {
                        LAAAssetsView(onRequestSettings: onRequestSettings, isActive: isActive)
                    } else if tab == .usage {
                        LAAUsageView(state: usageState)
                    } else if tab == .work {
                        LAAWorkHub(onRequestSettings: onRequestSettings)
                    } else {
                        LAAAssetsView(onRequestSettings: onRequestSettings, initialSection: .drive, isActive: isActive)
                    }
                }
                .laaInteractivePopEnabled()
            }
        }
        .environment(\.laaTabActive, isActive)
    }
}

#endif
