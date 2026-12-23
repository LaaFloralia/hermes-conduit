#if LAA_BUILD && targetEnvironment(macCatalyst)
import LAAKit
import SwiftUI

/// The Mac window: a sidebar of sections beside a detail column, in place of
/// the phone's five tabs. The reused iPhone screens keep their compact size
/// class inside the columns, so their layout and controls are unchanged; the
/// shell branches on `laaDesktop`, never on the size class.
///
/// Everything `LAAAppShell` keeps outside the tabs — the notice banner, the
/// in-call bar, the Usage sheet and its refresh loop, widget and daily
/// requests, Settings — is kept here too, so a Mac keeps the phone's
/// behaviour and only its frame changes.
struct LAAMacShell: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.scenePhase) private var scenePhase
    let onRequestSettings: () -> Void
    @ObservedObject var employeeCalls: LAAEmployeeCallCoordinator

    @ObservedObject private var commands = LAAMacCommandsModel.shared
    @ObservedObject private var workLinkRequest = LAAWorkLinkRequest.shared
    @ObservedObject private var searchRouter = LAASearchRouter.shared
    @ObservedObject private var dailyRequest = LAABrainDailyRequest.shared
    @StateObject private var usageState = LAAUsageState()

    /// The section the window shows. Persisted per window, so reopening the
    /// app returns to where the reader was.
    @SceneStorage("laa.mac.section") private var storedSection = LAAMacSection.chats.rawValue
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var showUsage = false
    @State private var showWeatherSheet = false
    @State private var showNotesUnavailable = false
    /// The chat section's detail column holds a conversation, so the in-call
    /// bar can step aside the way it does on the phone.
    @State private var chatConversationShown = false
    @State private var spotlightSyncGate = LAAMacSpotlightSyncGate()
    @State private var windowOnScreen = LAAAppActivity.shared.isOnScreen
    @State private var rememberedPlanSection: LAATodaySection = {
        #if DEBUG
        return LAATodaySection.launched ?? .schedule
        #else
        return .schedule
        #endif
    }()
    @State private var rememberedFocusSection: LAAFocusSection = {
        #if DEBUG
        return LAAFocusSection.launched ?? .goals
        #else
        return .goals
        #endif
    }()
    @State private var rememberedAlignmentCategory: LAATodayAlignmentCategory = .plan
    #if DEBUG
    @State private var seededDailyFixture = false
    #endif

    nonisolated static func restoredSection(rawValue: String) -> LAAMacSection {
        let key = rawValue.lowercased()
        if key == "drive" || key == "source" { return .studio }
        return LAAMacSection(rawValue: key) ?? .chats
    }

    private var section: LAAMacSection {
        #if DEBUG
        // The capture process opens a single named section. Resolve it before
        // SwiftUI lays out the restored (often Chat) section on first render.
        if LAALabCaptureFixture.enabled, let launched = LAAMacSection.launched { return launched }
        #endif
        return Self.restoredSection(rawValue: storedSection)
    }
    private var sectionBinding: Binding<LAAMacSection> {
        Binding(get: { section }, set: { storedSection = $0.rawValue })
    }

    private var requiresLogin: Bool { LAAMacLogin.isRequired(appState) }

    private var hasOpenChatConversation: Bool {
        chatConversationShown && (appState.activeRoomSurface != nil || appState.activeSessionId != nil)
    }

    private var canCloseChatConversation: Bool {
        LAAMacCloseChatCommand.isEnabled(
            activeSection: section,
            hasOpenConversation: hasOpenChatConversation,
            requiresLogin: requiresLogin,
            modalPresented: showUsage || searchRouter.isPresented
        )
    }

    private var conversationVisible: Bool {
        section == .chats && chatConversationShown && !requiresLogin
    }

    private var shouldPoll: Bool {
        Self.shouldPoll(scenePhase: scenePhase, isOnScreen: windowOnScreen)
    }

    static func shouldPoll(scenePhase: ScenePhase, isOnScreen: Bool) -> Bool {
        LAAAppActivityState.shouldPoll(scenePhase: scenePhase, isOnScreen: isOnScreen, desktop: true)
    }

    var body: some View {
        split
            .overlay(alignment: .top) {
                if let notice = appState.pinSyncNotice {
                    V2NoticeBanner(notice: notice) { appState.dismissPinSyncNotice(notice.id) }
                        .padding(.horizontal, LAASpace.s16)
                        .padding(.top, LAASpace.s8)
                }
            }
            .environmentObject(bridge)
            .environmentObject(employeeCalls)
            .environmentObject(usageState)
            .modifier(LAADecisionBadgeSync(bridge: bridge, active: scenePhase != .background))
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
            .laaSettingsAction(onRequestSettings)
            .environment(\.laaDesktop, true)
            .environment(\.laaMacModalPresented, showUsage || searchRouter.isPresented)
            .laaTrackWindowOnScreen()
            .onReceive(
                LAAAppActivity.shared.$state
                    .map(\.isOnScreen)
                    .removeDuplicates()
            ) { visible in
                if windowOnScreen != visible { windowOnScreen = visible }
            }
            .laaOwnerAvatarSync(bridge, active: shouldPoll)
            .laaStaffThinkingSync(bridge, active: shouldPoll)
            .task(id: "\(bridge.revision)|\(shouldPoll)") {
                let active = shouldPoll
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
            }
            .onChange(of: appState.laaWidgetUsagePending, initial: true) { _, pending in
                guard pending else { return }
                showUsage = true
                appState.laaWidgetUsagePending = false
                appState.requestSettingsDismissal()
            }
            .sheet(isPresented: $showUsage) {
                NavigationStack { LAAUsageView(state: usageState, isModalSheet: true).modifier(LAAUsageSheetClose()) }
                    .environmentObject(bridge)
                    .laaSheetSize(.page)
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $showWeatherSheet) {
                LAAFukuokaWeatherSheet(
                    reading: LAAWeatherDebugFixture.reading ?? LAAFukuokaWeatherStore.production.read(),
                    store: .production
                )
            }
            .onChange(of: workLinkRequest.generation, initial: true) { _, _ in
                if workLinkRequest.isWeatherLink {
                    if workLinkRequest.claim("mac.shell.weather") != nil {
                        showWeatherSheet = true
                        appState.requestSettingsDismissal()
                    }
                    return
                }
                if let candidate = workLinkRequest.url,
                   let handoff = LAANotesHandoff.url(for: candidate) {
                    if workLinkRequest.claim("mac.shell.notes") != nil {
                        LAANotesHandoff.open(handoff) {
                            showNotesUnavailable = true
                        }
                        appState.requestSettingsDismissal()
                    }
                    return
                }
                if let host = workLinkRequest.url?.host?.lowercased(),
                   (host == "brain" || host == "doc" || host == "tasks"),
                   let url = workLinkRequest.claim("mac.shell.notes") {
                    let fallback = host == "tasks" ? LAANotesHandoff.tasksURL : LAANotesHandoff.rootURL
                    LAANotesHandoff.open(LAANotesHandoff.url(for: url) ?? fallback) {
                        showNotesUnavailable = true
                    }
                    appState.requestSettingsDismissal()
                    return
                }
                let target: LAAMacSection?
                if workLinkRequest.driveLink != nil {
                    target = .studio
                } else if let url = workLinkRequest.url {
                    target = LAAMacSection(linkURL: url)
                } else {
                    target = nil
                }
                guard let target else { return }
                storedSection = target.rawValue
                if target == .chats, workLinkRequest.url?.host == "chat",
                   let group = workLinkRequest.chatGroupTarget,
                   workLinkRequest.claim("mac.shell.chat") != nil {
                    appState.laaOpenGroup(id: group)
                } else if target == .chats,
                   workLinkRequest.url?.host == "chat",
                   workLinkRequest.claim("mac.shell.chat") != nil,
                   let profile = workLinkRequest.chatProfileTarget {
                    let dashboardID = appState.activeDashboardID
                        ?? appState.savedDashboardRegistry.dashboards.first?.id
                        ?? LAAEmployeeWidgetLinks.unresolvedDashboard
                    let workspace = WidgetWorkspaceID(dashboardID: dashboardID, profile: profile)
                    if let link = WidgetLaunchLink(action: .employeeChat, workspace: workspace, reference: nil) {
                        _ = appState.routeWidgetLaunchURL(link.url)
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
            .onChange(of: commands.pendingSection) { _, requested in
                guard let requested else { return }
                storedSection = requested.rawValue
                commands.pendingSection = nil
            }
            .onChange(of: commands.toggleSidebar) { _, _ in
                columnVisibility = columnVisibility == .detailOnly ? .all : .detailOnly
            }
            .onChange(of: commands.quickSearch) { _, _ in
                if showUsage { showUsage = false }
                searchRouter.toggle()
            }
            .onChange(of: searchRouter.pendingChatReveal) { _, count in
                guard count > 0 else { return }
                storedSection = LAAMacSection.chats.rawValue
                chatConversationShown = true
                appState.showSidebar = false
                appState.requestSettingsDismissal()
            }
            .onChange(of: commands.openSettings) { _, _ in onRequestSettings() }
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
                storedSection = LAAMacSection.studio.rawValue
                appState.requestSettingsDismissal()
            }
            .onChange(of: searchRouter.pendingTaskID, initial: true) { _, id in
                guard let id, !id.isEmpty else { return }
                searchRouter.pendingTaskID = nil
                LAANotesHandoff.open(LAANotesHandoff.url(forTaskID: id)) { showNotesUnavailable = true }
                appState.requestSettingsDismissal()
            }
            .sheet(isPresented: $searchRouter.isPresented) {
                LAAUnifiedSearchView(onSelectTab: selectSearchTab)
                .environmentObject(appState)
                .environmentObject(bridge)
                .laaSheetSize(.page)
            }
            .alert(LAANotesHandoff.unavailableTitle, isPresented: $showNotesUnavailable) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(verbatim: LAANotesHandoff.unavailableMessage)
            }
            .task(id: "\(bridge.revision)|\(shouldPoll)|\(appState.botRoster.count)|\(appState.sessions.count)") {
                let revision = bridge.revision
                let rosterCount = appState.botRoster.count
                let sessionCount = appState.sessions.count
                guard let plan = spotlightSyncGate.plan(
                    active: shouldPoll,
                    bridgeRevision: revision,
                    rosterCount: rosterCount,
                    sessionCount: sessionCount
                ) else { return }
                if plan.delaySeconds > 0 {
                    do {
                        try await Task.sleep(for: .milliseconds(Int((plan.delaySeconds * 1000).rounded())))
                    } catch { return }
                }
                guard !Task.isCancelled, shouldPoll, LAASpotlightIndexer.isEnabled() else { return }
                await LAASpotlightIndexer.syncFromApp(appState: appState, bridge: bridge)
                guard !Task.isCancelled else { return }
                spotlightSyncGate.markSynced(bridgeRevision: revision, rosterCount: rosterCount, sessionCount: sessionCount)
            }
            .onChange(of: commands.closeConversation) { _, _ in
                guard canCloseChatConversation else { return }
                appState.showSidebar = true
            }
            // Another section has no conversation on screen, so the chat
            // stops counting as seen and its streaming rows stop redrawing.
            .onChange(of: section, initial: true) { _, new in
                appState.showSidebar = !(new == .chats && chatConversationShown)
                commands.activeSection = new
            }
            .onChange(of: canCloseChatConversation, initial: true) { _, canClose in
                if commands.hasOpenConversation != canClose {
                    commands.hasOpenConversation = canClose
                }
            }
            .onChange(of: requiresLogin) { _, needsLogin in
                if needsLogin { chatConversationShown = false }
            }
            .onAppear {
                #if DEBUG
                // The screenshot script names the section it opens; from then
                // on the sidebar owns the selection.
                if let launched = LAAMacSection.launched { storedSection = launched.rawValue }
                LAAPluginUITestFixture.seedStatusIfEnabled(appState)
                if !seededDailyFixture && ProcessInfo.processInfo.arguments.contains("-laa-brain-daily-fixture") {
                    seededDailyFixture = true
                    dailyRequest.enqueue()
                }
                if ProcessInfo.processInfo.arguments.contains("-laa-search-fixture") {
                    searchRouter.present()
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
        // The router already published the exact Drive link. The sheet and
        // pendingTab can both fire; reopening the root invalidates that lookup.
        let target = tab == .source ? LAAMacSection.studio : LAAMacSection.allCases.first { $0.tab == tab } ?? .chats
        storedSection = target.rawValue
    }

    private var split: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            LAAMacSidebar(section: sectionBinding, onRequestSettings: onRequestSettings)
                .navigationSplitViewColumnWidth(min: LAADesktopMetrics.sidebarMinWidth, ideal: LAADesktopMetrics.sidebarIdealWidth,
                                                max: LAADesktopMetrics.sidebarMaxWidth)
                .toolbar {
                    LAAChromeToolbarItem { fitButton }
                }
        } detail: {
            // One navigation identity per section: a page pushed in one
            // (Drive Rules) must not stay on screen after choosing another.
            detail.id(section)
        }
        .navigationSplitViewStyle(.balanced)
        .background(LAAColor.background.ignoresSafeArea())
    }

    private var fitButton: some View {
        LAAChromeIconButton(icon: .windowFit, label: AppLocalization.string("Fit Window"), identifier: "laa.mac.window.fit") {
            commands.fitWindow += 1
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch section {
        case .chats:
            LAAMacChatsSection(conversationShown: $chatConversationShown,
                               modalPresented: showUsage || searchRouter.isPresented)
                .laaMacClearBar()
        case .work:
            NavigationStack { LAAWorkHub(onRequestSettings: onRequestSettings).laaMacClearBar().laaInteractivePopEnabled() }
                .laaCompactColumn()
        case .today:
            NavigationStack {
                LAATodayView(openBrain: { LAANotesHandoff.open(LAANotesHandoff.dailyURL) { showNotesUnavailable = true } },
                             onRequestSettings: onRequestSettings,
                             initialSection: rememberedPlanSection,
                             onSectionChange: { rememberedPlanSection = $0 },
                             initialEventID: workLinkRequest.calendarEvent?.id,
                             initialCalendarID: workLinkRequest.calendarEvent?.calendarID)
                    .id(workLinkRequest.planGeneration)
                    .laaMacClearBar()
                    .laaInteractivePopEnabled()
            }
            .laaCompactColumn()
        case .focus:
            NavigationStack {
                LAAFocusView(onRequestSettings: onRequestSettings,
                             initialSection: rememberedFocusSection,
                             initialAlignmentCategory: rememberedAlignmentCategory,
                             onSectionChange: { rememberedFocusSection = $0 },
                             onAlignmentCategoryChange: { rememberedAlignmentCategory = $0 })
                    .laaMacClearBar()
                    .laaInteractivePopEnabled()
            }
            .laaCompactColumn()
        case .studio:
            NavigationStack {
                LAAAssetsView(onRequestSettings: onRequestSettings, initialSection: storedSection == "drive" ? .drive : .atelier)
                    .laaMacClearBar().laaInteractivePopEnabled()
            }
            .laaCompactColumn()
        case .usage:
            // Usage centres its own card grid; a readable width here would
            // narrow it back to two columns.
            NavigationStack {
                LAAUsageView(state: usageState).laaMacClearBar()
            }
            .laaCompactColumn()
        }
    }
}

private extension View {
    /// A Mac column's navigation bar draws no plane of its own: on Catalyst
    /// its default background is a pale band with a ruled edge across the
    /// top of the column (32–72 pt, FINDINGS 14), which the design does not
    /// draw. Scrolled content still gets the soft scroll-edge effect below.
    /// Applied inside each NavigationStack, where the bar reads it.
    func laaMacClearBar() -> some View {
        toolbarBackground(.hidden, for: .navigationBar)
    }

    /// The reused iPhone screens keep the compact size class they were laid
    /// out for, inside a column that can be any width.
    func laaCompactColumn() -> some View {
        environment(\.horizontalSizeClass, .compact)
            .background(LAAColor.background.ignoresSafeArea())
            .modifier(LAAMacFlatTopEdge())
    }
}

/// iOS 26 blurs and tints the top of a scroll view under a navigation bar. A
/// Mac column keeps that effect — hiding it let content run under the bar —
/// in its soft style: the hard style laid a pale band with a ruled edge over
/// the top of every column (32–72 pt), a plane the design does not draw.
struct LAAMacFlatTopEdge: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            content
        }
    }
}

/// Retained alias for Mac callers and tests; the gate now lives in
/// `LAASpotlightIndexer.swift` and is shared by both iPhone (`LAAAppShell`)
/// and Mac (`LAAMacShell`).
typealias LAAMacSpotlightSyncGate = LAASpotlightSyncGate
#endif
