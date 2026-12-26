#if LAA_BUILD
import LAAKit
import SwiftUI

/// Work › Sessions. Sessions start in /Users/laa; favourites stay on top,
/// swiping left pins a row, swiping right archives it, and a parent's children
/// stay folded under it until opened.
struct LAAWorkSessionsSection: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaDesktop) private var laaDesktop
    @Environment(\.laaWindowOnScreen) private var windowOnScreen
    @Environment(\.laaTabActive) private var tabActive
    @Environment(\.laaBehindSettingsCard) private var behindSettingsCard
    @ObservedObject var drafts: ComposerDraftStore
    @ObservedObject private var sessionCache = LAAWorkSessionCache.shared
    let refreshID: Int
    /// The Work hub's search on the phone; nil keeps this list's own field.
    var query: String? = nil
    var createID = 0
    var onCreateConsumed: () -> Void = {}
    /// Wraps the list in its own `ScrollView` so `.navigationDestination(item:)`
    /// modifiers stay attached OUTSIDE the `ScrollView` (as SwiftUI requires).
    var scrollsInternally = false
    var onRefresh: (() async -> Void)? = nil
    @State private var projectOrder = false
    @State private var editingProject: LAAWorkProject?
    @State private var projectHome: LAAWorkProject?

    @ObservedObject private var linkRequest = LAAWorkLinkRequest.shared
    @State private var search = ""
    @State private var linkedSessionID: String?
    @State private var linkedSessionFocusReviewer = false
    #if DEBUG
    @State private var appliedFixtureReviewFocus = false
    #endif
    @State private var sessions: [LAAWorkSession] = []
    @State private var projects: [LAAWorkProject] = []
    @State private var options: LAAWorkSessionOptions?
    @State private var showArchived = false
    @State private var archivedTotalCount: Int?
    @State private var recentArchived: [LAAWorkSession] = []
    @State private var showRecentArchived = false
    @State private var loadingRecentArchived = false
    @State private var archivePrompt: LAAWorkArchivePrompt?
    @State private var showLauncher = false
    @State private var opened: LAAWorkSession?
    @State private var failure: String?
    @State private var engineDown = false
    @State private var loading = false
    @State private var hasLoaded = false
    @State private var openRow: String?
    @State private var expanded = Set<String>()
    @State private var restoredCacheScope: String?
    @State private var dotsRefreshID = 0
    @State private var renderIndexCache = RenderIndexCache()
    /// One digit of a child count, for the list's trailing gutter.
    @ScaledMetric(relativeTo: .footnote) private var digit: CGFloat = 8.2

    private var searchText: String { query ?? search }
    private var viewTitle: String {
        showArchived ? LAACopy.WorkTab.archived : projectOrder ? LAACopy.WorkTab.byProject : LAACopy.WorkTab.newest
    }
    private var searching: Bool { !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    nonisolated static func shouldPoll(
        scenePhase: ScenePhase,
        isOnScreen: Bool,
        desktop: Bool,
        tabActive: Bool,
        behindSettingsCard: Bool,
        hasArchivePrompt: Bool,
        hasOpenedSession: Bool,
        hasLinkedSession: Bool,
        hasProjectHome: Bool,
        showLauncher: Bool,
        hasEditingProject: Bool
    ) -> Bool {
        LAAAppActivityState.shouldPoll(
            scenePhase: scenePhase,
            isOnScreen: isOnScreen,
            desktop: desktop,
            tabActive: tabActive,
            covered: behindSettingsCard || hasArchivePrompt || hasOpenedSession || hasLinkedSession || hasProjectHome || showLauncher || hasEditingProject
        )
    }

    nonisolated static func conditionalSessionsETag(
        restoredScope: String?,
        targetScope: String,
        hasSessions: Bool,
        cachedETag: String?
    ) -> String? {
        guard restoredScope == targetScope, hasSessions, let cachedETag, !cachedETag.isEmpty else { return nil }
        return cachedETag
    }

    private var shouldPoll: Bool {
        Self.shouldPoll(
            scenePhase: scenePhase,
            isOnScreen: windowOnScreen,
            desktop: laaDesktop,
            tabActive: tabActive,
            behindSettingsCard: behindSettingsCard,
            hasArchivePrompt: archivePrompt != nil,
            hasOpenedSession: opened != nil,
            hasLinkedSession: linkedSessionID != nil,
            hasProjectHome: projectHome != nil,
            showLauncher: showLauncher,
            hasEditingProject: editingProject != nil
        )
    }

    /// DEBUG-only fixture rows let offline UI capture tests render the header
    /// and matching Session rows without a live Bridge.
    private var displayedSessions: [LAAWorkSession] {
        #if DEBUG
        if sessions.isEmpty, let fixture = LAAWorkReviewerFixture.launched { return fixture.sessions }
        #endif
        return sessions
    }

    private var showsReviewerFixture: Bool {
        #if DEBUG
        return LAAWorkReviewerFixture.launched != nil
        #else
        return false
        #endif
    }

    var body: some View {
        container
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("work.sessions")
        .laaWorkArchivePrompt($archivePrompt)
        .navigationDestination(item: $opened) { session in
            LAAWorkSessionDetail(id: session.id, projects: projects, workspaces: [], drafts: drafts,
                                 seed: session, initialChildren: displayedSessions.filter { $0.parentId == session.id },
                                 cacheDeviceID: bridge.deviceID)
        }
        .navigationDestination(item: $linkedSessionID) { id in
            LAAWorkSessionDetail(id: id, projects: projects, workspaces: [], drafts: drafts,
                                 seed: displayedSessions.first { $0.id == id } ?? recentArchived.first { $0.id == id },
                                 initialChildren: (displayedSessions + recentArchived).filter { $0.parentId == id },
                                 cacheDeviceID: bridge.deviceID,
                                 focusReviewer: linkedSessionFocusReviewer)
        }
        .onChange(of: createID, initial: true) { _, value in
            guard value > 0 else { return }; showLauncher = true; onCreateConsumed()
        }
        .sheet(item: $editingProject, onDismiss: { Task { await load() } }) { project in
            LAAWorkProjectEditor(project: project, canEditInstructions: true, drafts: drafts).environmentObject(bridge)
        }
        .navigationDestination(item: $projectHome) { project in
            LAAWorkProjectHome(project: project, drafts: drafts)
                .onAppear { LAAWorkSessionProjects.noteOpened(project.id) }
        }
        .task(id: linkRequest.generation) { [generation = linkRequest.generation] in
            await openLinkedSession(generation: generation)
        }
        #if DEBUG
        .onAppear { applyFixtureReviewFocusIfNeeded() }
        #endif
        .sheet(isPresented: $showLauncher) {
            LAAWorkSessionLauncher(projects: projects, options: options, drafts: drafts) { created in
                showLauncher = false
                showArchived = false
                Task {
                    await load(userInitiated: true)
                    opened = created
                }
            }
            .environmentObject(bridge)
        }
        .task(id: "\(bridge.revision)-\(refreshID)-\(showArchived)-\(shouldPoll)") {
            let scope = cacheScope(archived: showArchived)
            if restoredCacheScope != scope {
                restoreCache(archived: showArchived)
                restoredCacheScope = scope
            }
            if projects.isEmpty {
                let cachedProjects = LAAWorkSessionCache.read([LAAWorkProject].self, store: drafts, device: bridge.deviceID, target: "projects:list") ?? []
                if !cachedProjects.isEmpty { projects = cachedProjects }
            }
            if archivedTotalCount == nil {
                archivedTotalCount = LAAWorkSessionCache.read(Int.self, store: drafts, device: bridge.deviceID, target: LAAWorkRecentArchive.countCacheTarget)
            }
            if recentArchived.isEmpty {
                let cachedRecent = LAAWorkSessionCache.read([LAAWorkSession].self, store: drafts, device: bridge.deviceID, target: LAAWorkRecentArchive.cacheTarget) ?? []
                if !cachedRecent.isEmpty { recentArchived = LAAWorkRecentArchive.bounded(cachedRecent) }
            }
            #if DEBUG
            applyFixtureReviewFocusIfNeeded()
            #endif
            guard shouldPoll else { return }
            if !sessions.isEmpty {
                LAAWorkPrefetcher.shared.prefetch(sessions: sessions, bridge: bridge, drafts: drafts, archived: showArchived)
            }
            LAAPerfSignpost.shared.attach(bridge: bridge)
            await load()
            #if DEBUG
            applyFixtureReviewFocusIfNeeded()
            #endif
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                await load()
            }
        }
    }

    @ViewBuilder private var container: some View {
        if scrollsInternally {
            ScrollView {
                listBody
                    .padding(.horizontal, LAASpacing.horizontal)
                    .padding(.bottom, LAASpacing.x8)
            }
            .modifier(LAAWorkListBottomEdge())
            .laaStaffRefreshable(.reviewer) {
                dotsRefreshID &+= 1
                await load(userInitiated: true)
                await onRefresh?()
            }
        } else {
            listBody
        }
    }

    private var listBody: some View {
        let index = renderIndexCache.index(sessions: displayedSessions, projects: projects, query: searchText, projectOrder: projectOrder)
        return VStack(alignment: .leading, spacing: LAASpace.s12) {
            sessionsHeader
            if let failure, !showsReviewerFixture { LAAWorkFailure(text: failure) { Task { await load(userInitiated: true) } } }
            if engineDown && failure == nil { LAAWorkEngineDownLine() }
            if loading && !hasLoaded && displayedSessions.isEmpty { LAALoadingDots() }

            if query == nil {
                LAASearchField(placeholder: LAACopy.WorkTab.searchSessions, text: $search,
                               identifier: "work.sessions.search", glass: false)
            }
            if index.isEmpty && !loading && failure == nil {
                Text(verbatim: showArchived ? "No Archived Sessions" : "No Sessions")
                    .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                    .padding(.vertical, LAASpacing.x4)
            }
            if projectOrder {
                ForEach(index.activeProjects) { project in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: project.name).laaTextStyle(.section)
                            .foregroundStyle(LAAColor.text).frame(minHeight: 32, alignment: .bottom)
                            .contextMenu {
                                Button(String("Open")) {
                                    linkRequest.dismissPhoneSessionLink()
                                    projectHome = project
                                }
                                Button(String("Edit")) {
                                    linkRequest.dismissPhoneSessionLink()
                                    editingProject = project
                                }
                                Button(String("Archive")) {
                                    linkRequest.dismissPhoneSessionLink()
                                    archivePrompt = .project(project) { Task { await archiveProject(project) } }
                                }
                            }
                        let rows = shown(index.rowsByProjectID[project.id] ?? [])
                        if rows.isEmpty { Text(verbatim: "No Sessions").laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText) }
                        else { group("", headingID: "", rows, index: index) }
                    }
                }
                let ungrouped = shown(index.ungroupedRows)
                if !ungrouped.isEmpty {
                    group("No Project", headingID: "work.sessions.ungrouped.heading", ungrouped, index: index)
                }
            } else {
                if !index.active.isEmpty {
                    group("Active", headingID: "work.sessions.active.heading", shown(index.active), index: index)
                }
                if !index.pinned.isEmpty {
                    group(LAACopy.WorkTab.pinned, headingID: "work.sessions.pinned.heading", shown(index.pinned), index: index)
                }
                if !index.recent.isEmpty {
                    group(showArchived ? LAACopy.WorkTab.archived : LAACopy.WorkTab.recent,
                          headingID: showArchived ? "work.sessions.archived.heading" : "work.sessions.recent.heading",
                          shown(index.recent), index: index)
                }
            }
            if !showArchived && !searching,
               let totalArchived = LAAWorkRecentArchive.resolvedTotal(reported: archivedTotalCount, loadedCount: recentArchived.count),
               totalArchived > 0 {
                recentArchivedDisclosure(total: totalArchived, projectNamesByID: index.projectNamesByID)
            }
        }
    }

    private var sessionsHeader: some View {
        VStack(alignment: .leading, spacing: LAASpace.s12) {
            if !showArchived {
                LAAWorkReviewer(
                    tally: LAAWorkReviewerTally(sessions: displayedSessions),
                    sessions: displayedSessions,
                    hasLoadedSessions: hasLoaded || showsReviewerFixture,
                    onOpenSession: { sessionID in
                        linkRequest.dismissPhoneSessionLink()
                        linkedSessionFocusReviewer = true
                        linkedSessionID = sessionID
                    },
                    compact: true,
                    pipeline: .init(
                        isVisible: shouldPoll,
                        refreshToken: refreshID &+ dotsRefreshID,
                        onOpenSwarmSession: { sessionID in
                            linkRequest.dismissPhoneSessionLink()
                            linkedSessionFocusReviewer = false
                            linkedSessionID = sessionID
                        }
                    )
                )
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: LAASpace.s8) {
                    viewPicker
                    Spacer(minLength: LAASpace.s8)
                    headerStatusTrailing
                }
                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    viewPicker
                    headerStatusTrailing
                }
            }
            Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
        }
    }

    private var viewPicker: some View {
        // The list's view is one pulldown labelled with the current
        // choice, the same control the Tasks list starts with.
        LAAWorkListPicker(title: viewTitle, identifier: "work.sessions.menu", compact: true) {
            LAAWorkPickerItem(title: LAACopy.WorkTab.newest, selected: !projectOrder && !showArchived) {
                linkRequest.dismissPhoneSessionLink()
                projectOrder = false
                if showArchived { showArchived = false }
            }
            LAAWorkPickerItem(title: LAACopy.WorkTab.byProject, selected: projectOrder && !showArchived,
                              identifier: "work.sessions.byProject") {
                linkRequest.dismissPhoneSessionLink()
                projectOrder = true
                if showArchived { showArchived = false }
            }
            Divider()
            LAAWorkPickerItem(title: LAACopy.WorkTab.archivedMenuLabel(archivedTotalCount), selected: showArchived,
                              identifier: "work.sessions.archiveToggle") {
                linkRequest.dismissPhoneSessionLink()
                showArchived.toggle()
            }
        }
    }

    @ViewBuilder private var headerStatusTrailing: some View {
        // Only running Sessions are 実行中; the rest wait (BUS-508).
        if !showArchived && (hasLoaded || (showsReviewerFixture && !displayedSessions.isEmpty)) {
            LAAWorkSessionTallyLine(tally: LAAWorkSessionTally(sessions: displayedSessions), compact: true)
        } else if showArchived && hasLoaded,
                  let total = LAAWorkRecentArchive.resolvedTotal(reported: archivedTotalCount, loadedCount: sessions.count) {
            Text(verbatim: total.formatted())
                .laaTextStyle(.secondary).monospacedDigit()
                .foregroundStyle(LAAColor.secondaryText)
                .accessibilityIdentifier("work.sessions.archivedTotal")
        }
    }

    private func recentArchivedDisclosure(total: Int, projectNamesByID: [String: String]) -> some View {
        VStack(alignment: .leading, spacing: LAASpace.s8) {
            Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
            Button {
                let willExpand = !showRecentArchived
                withAnimation(LAAGlassMotion.event(.bar)) { showRecentArchived = willExpand }
                if willExpand { Task { await loadRecentArchived(userInitiated: true) } }
            } label: {
                HStack(spacing: LAASpace.s8) {
                    Text(verbatim: LAACopy.WorkTab.archived)
                        .laaTextStyle(.section)
                        .foregroundStyle(LAAColor.text)
                    Text(verbatim: total.formatted())
                        .laaTextStyle(.secondary).monospacedDigit()
                        .foregroundStyle(LAAColor.secondaryText)
                        .accessibilityIdentifier("work.sessions.archivedTotal")
                    Spacer(minLength: LAASpace.s4)
                    if showRecentArchived && !recentArchived.isEmpty {
                        Text(verbatim: LAACopy.WorkTab.recentArchivedLimit(recentArchived.count))
                            .laaTextStyle(.note).monospacedDigit()
                            .foregroundStyle(LAAColor.secondaryText)
                    }
                    Image(systemName: "chevron.down")
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .fontWeight(.regular)
                        .frame(width: LAAIconSize.inline * LAAType.platformScale,
                               height: LAAIconSize.inline * LAAType.platformScale)
                        .foregroundStyle(LAAColor.secondaryText)
                        .rotationEffect(.degrees(showRecentArchived ? 0 : -90))
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumTouchTarget, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(Text(verbatim: showRecentArchived ? LAACopy.WorkProject.expandedValue : LAACopy.WorkProject.collapsedValue))
            .accessibilityHint(Text(verbatim: showRecentArchived ? LAACopy.WorkProject.collapseHint : LAACopy.WorkProject.expandHint))
            .accessibilityIdentifier("work.sessions.archivedDisclosure")

            if showRecentArchived {
                if loadingRecentArchived && recentArchived.isEmpty {
                    LAALoadingDots()
                } else if !recentArchived.isEmpty {
                    let archivedIndex = RenderIndex.build(sessions: recentArchived, projects: projects, query: "", projectOrder: false)
                    group("", headingID: "", shown(archivedIndex.allOrdered), index: archivedIndex)
                } else {
                    Text(verbatim: LAACopy.WorkProject.noArchived)
                        .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                }
            }
        }
        .padding(.top, LAASpace.s4)
    }

    /// A search shows every match, so a child it found is not left folded away.
    private func shown(_ rows: [LAAWorkSession]) -> [LAAWorkSession] {
        searching ? rows : LAAWorkSessionOrder.visible(rows, expanded: expanded)
    }

    private func group(_ title: String, headingID: String, _ rows: [LAAWorkSession], index: RenderIndex) -> some View {
        group(title, headingID: headingID, rows,
              children: index.descendants,
              listMaxFolded: index.maxDescendantCount,
              depthsByID: index.depthsByID,
              projectNamesByID: index.projectNamesByID)
    }

    private func group(
        _ title: String,
        headingID: String,
        _ rows: [LAAWorkSession],
        children: [String: [LAAWorkSession]],
        listMaxFolded: Int,
        depthsByID: [String: Int],
        projectNamesByID: [String: String]
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if !title.isEmpty {
                HStack {
                    Text(verbatim: title).laaTextStyle(.section).foregroundStyle(LAAColor.text)
                        .accessibilityIdentifier(headingID)
                    Spacer()
                    Text(verbatim: String(rows.count)).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                }.padding(.bottom, LAASpacing.x2)
            }
            // When any row in the card has a children toggle, every row keeps
            // the same trailing gutter so the short numbers stay in one column.
            // Its width comes from the whole list, so cards line up too.
            let cardHasToggles = !searching && rows.contains { !(children[$0.id] ?? []).isEmpty }
            let gutterWidth = cardHasToggles
                ? LAAWorkChildDisclosure.phoneGutter(maxCount: listMaxFolded, digit: digit) : 0
            VStack(spacing: 0) {
                ForEach(rows) { session in
                    let folded = children[session.id] ?? []
                    let open = searching || expanded.contains(session.id)
                    let hasToggle = !searching && !folded.isEmpty
                    HStack(spacing: 0) {
                        LAAWorkSwipeRow(id: session.id, openID: $openRow,
                                        leading: .init(title: session.isArchived ? LAACopy.WorkTab.unarchive : LAACopy.WorkTab.archive,
                                                       systemImage: session.isArchived ? "tray.and.arrow.up" : "archivebox",
                                                       tint: LAAColor.attention,
                                                       identifier: "work.session.archive.\(session.id)") { toggleArchive(session) },
                                        trailing: .init(title: session.isFavorite ? LAACopy.WorkTab.unpin : LAACopy.WorkTab.pin,
                                                        systemImage: session.isFavorite ? "pin.slash" : "pin",
                                                        tint: LAAColor.link) { Task { await update(session, favorite: !session.isFavorite) } },
                                        onOpen: {
                                            linkRequest.dismissPhoneSessionLink()
                                            opened = session
                                        }) {
                            LAAWorkSessionRow(session: session,
                                              projectName: session.projectId.flatMap { projectNamesByID[$0] },
                                              options: options,
                                              childNeedsDecision: !open && folded.contains(where: \.needsDecision),
                                              lastMessage: sessionCache.lastMessage(device: bridge.deviceID, sessionID: session.id)?.snippet,
                                              // Without a toggle the gutter belongs to the
                                              // row, so a tap there still opens the session.
                                              trailingPadding: hasToggle ? 0 : max(gutterWidth, LAASpacing.x4))
                                .padding(.leading, CGFloat(depthsByID[session.id] ?? 0) * 16)
                        }
                        .contextMenu {
                            Button { Task { await update(session, favorite: !session.isFavorite) } } label: {
                                Label { Text(verbatim: session.isFavorite ? LAACopy.WorkTab.unpin : LAACopy.WorkTab.pin) } icon: { Image(systemName: "pin") }
                            }
                            Button { toggleArchive(session) } label: {
                                Label { Text(verbatim: session.isArchived ? LAACopy.WorkTab.unarchive : LAACopy.WorkTab.archive) } icon: { Image(systemName: "archivebox") }
                            }
                            LAAWorkProjectMoveMenu(session: session, projects: projects) { project in
                                Task { await move(session, to: project) }
                            }
                        }
                        if hasToggle {
                            LAAWorkChildDisclosure(id: session.id, count: folded.count, open: open, minWidth: gutterWidth) {
                                withAnimation(LAAGlassMotion.event(.bar)) { expanded.formSymmetricDifference([session.id]) }
                            }
                            .layoutPriority(1)
                        }
                    }
                    // The toggle sits outside the swipe row, whose own surface
                    // stops at its edge; without this the page showed through
                    // as a notch at the card's right side.
                    .background(LAAColor.surface)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous))
        }
    }

    private func cacheScope(archived: Bool) -> String {
        "\(bridge.deviceID ?? "")|\(archived)"
    }

    private func restoreCache(archived: Bool) {
        let target = archived ? "archived" : "list"
        if let cached = LAAWorkSessionCache.read([LAAWorkSession].self, store: drafts, device: bridge.deviceID, target: target),
           !cached.isEmpty {
            sessions = cached
            hasLoaded = true
        } else {
            sessions = []
            hasLoaded = false
        }
    }

    @MainActor private func openLinkedSession(generation: UInt64) async {
        if linkRequest.sessionsListLink {
            // Pop an existing detail only for this tap, never on a later tab restore.
            guard linkRequest.claimPhoneSessionsList(generation: generation) else { return }
            opened = nil
            linkedSessionFocusReviewer = false
            linkedSessionID = nil
            projectHome = nil
            showArchived = false
            return
        }
        let result = await linkRequest.resolvePhoneSessionLink(generation: generation) { target in
            if let known = sessions.first(where: { $0.delegateSessionId == target }) { return known.id }
            let rows: [LAAWorkSession] = try await LAAWorkPaging.all(bridge, "/v1/sessions", query: [URLQueryItem(name: "scope", value: "all")])
            return rows.first { $0.delegateSessionId == target }?.id
        }
        switch result {
        case .ignored: break
        case .open(let id):
            linkedSessionFocusReviewer = false
            linkedSessionID = id
        case .notFound: failure = "リンク先の会話を確認できません。"
        case .unavailable: failure = "リンク先の会話を読み取れません。再接続して確認してください。"
        }
    }

    @MainActor private func load(userInitiated: Bool = false) async {
        guard bridge.status == .paired else { return }
        let archived = showArchived
        let scope = cacheScope(archived: archived)
        if restoredCacheScope != scope {
            restoreCache(archived: archived)
            restoredCacheScope = scope
        }
        let sessionsTarget = archived ? "archived" : "list"
        let projectsTarget = "projects:list"
        let showLoading = LAAWorkDesktopList.showsVisibleLoading(
            hasLoaded: hasLoaded,
            hasItems: !sessions.isEmpty,
            hasFailure: failure != nil,
            userInitiated: userInitiated
        )
        if showLoading && !loading { loading = true }
        defer { if showArchived == archived && loading { loading = false } }
        do {
            let sessionTag = Self.conditionalSessionsETag(
                restoredScope: restoredCacheScope,
                targetScope: scope,
                hasSessions: !sessions.isEmpty,
                cachedETag: LAAWorkSessionCache.etag(store: drafts, device: bridge.deviceID, target: sessionsTarget)
            )
            let projectTag = projects.isEmpty ? nil : LAAWorkSessionCache.etag(store: drafts, device: bridge.deviceID, target: projectsTarget)
            async let page: LAAConditionalSessionPageResult<LAAWorkSession> = archived
                ? LAAWorkPaging.singlePageConditional(
                    bridge, "/v1/sessions",
                    query: [URLQueryItem(name: "archived", value: "only"),
                            URLQueryItem(name: "limit", value: String(LAAWorkRecentArchive.archivedViewLimit))],
                    ifNoneMatch: sessionTag)
                : LAAWorkPaging.pagesConditionalWithMeta(
                    bridge, "/v1/sessions", query: [], ifNoneMatch: sessionTag)
            async let projectPage: LAAConditionalPageResult<LAAWorkProject> = LAAWorkPaging.pagesConditional(
                bridge, "/v1/projects", ifNoneMatch: projectTag)
            let (read, loadedProjectsResult) = try await (page, projectPage)
            guard !Task.isCancelled, showArchived == archived else { return }
            let effectiveProjects: [LAAWorkProject]
            switch loadedProjectsResult {
            case .unchanged(let tag):
                if let tag { LAAWorkSessionCache.saveETag(tag, store: drafts, device: bridge.deviceID, target: projectsTarget) }
                effectiveProjects = projects
            case .updated(let loadedProjects, _, let tag):
                if loadedProjects != projects { projects = loadedProjects }
                LAAWorkSessionCache.save(loadedProjects, store: drafts, device: bridge.deviceID, target: projectsTarget)
                LAAWorkSessionCache.saveETag(tag, store: drafts, device: bridge.deviceID, target: projectsTarget)
                effectiveProjects = loadedProjects
            }
            switch read {
            case .unchanged(let tag):
                if let tag { LAAWorkSessionCache.saveETag(tag, store: drafts, device: bridge.deviceID, target: sessionsTarget) }
            case .updated(let loaded, let down, let tag, let total, let archivedTotal, _):
                if engineDown != down { engineDown = down }
                // Keep active rows plus completed subagents of active parent sessions.
                let visible = LAAWorkSessionListFilter.filter(loaded, archived: archived)
                let nextSessions = archived ? visible : LAAWorkSessionScope.default(visible, projects: effectiveProjects)
                if nextSessions != sessions { sessions = nextSessions }
                if let reportedArchived = archived ? (total ?? archivedTotal) : archivedTotal {
                    if archivedTotalCount != reportedArchived { archivedTotalCount = reportedArchived }
                    LAAWorkSessionCache.save(reportedArchived, store: drafts, device: bridge.deviceID, target: LAAWorkRecentArchive.countCacheTarget)
                }
                LAAWorkSessionCache.save(nextSessions, store: drafts, device: bridge.deviceID, target: sessionsTarget)
                LAAWorkSessionCache.saveETag(tag, store: drafts, device: bridge.deviceID, target: sessionsTarget)
                LAAPerfSignpost.shared.attach(bridge: bridge)
                LAAWorkPrefetcher.shared.prefetch(sessions: nextSessions, bridge: bridge, drafts: drafts, archived: archived)
            }
            if failure != nil { failure = nil }
            if !hasLoaded { hasLoaded = true }
            if !archived && showRecentArchived {
                await loadRecentArchived(userInitiated: userInitiated)
            }
        } catch is CancellationError {
            return
        } catch let error as LAABridgeError {
            guard showArchived == archived else { return }
            failure = error.japaneseText
        } catch let error as LAABridgeHTTPError {
            guard showArchived == archived else { return }
            failure = error.legacyError.japaneseText
        } catch {
            guard showArchived == archived else { return }
            failure = "Macからの応答を読み取れませんでした。"
        }
        if options == nil { options = try? await LAAWorkOptionsStore.read(bridge) }
    }

    /// Loads only the most recent ~10 archived sessions on demand without fetching all historical rows.
    @MainActor private func loadRecentArchived(userInitiated: Bool = false) async {
        guard bridge.status == .paired else { return }
        let target = LAAWorkRecentArchive.cacheTarget
        if recentArchived.isEmpty {
            let cached = LAAWorkSessionCache.read([LAAWorkSession].self, store: drafts, device: bridge.deviceID, target: target) ?? []
            if !cached.isEmpty { recentArchived = LAAWorkRecentArchive.bounded(cached) }
        }
        let tag = recentArchived.isEmpty ? nil : LAAWorkSessionCache.etag(store: drafts, device: bridge.deviceID, target: target)
        let showRecentLoading = recentArchived.isEmpty || userInitiated
        if showRecentLoading && !loadingRecentArchived { loadingRecentArchived = true }
        defer { if loadingRecentArchived { loadingRecentArchived = false } }
        do {
            let result: LAAConditionalSessionPageResult<LAAWorkSession> = try await LAAWorkPaging.singlePageConditional(
                bridge, "/v1/sessions",
                query: [URLQueryItem(name: "archived", value: "only"),
                        URLQueryItem(name: "limit", value: String(LAAWorkRecentArchive.recentLimit))],
                ifNoneMatch: tag
            )
            guard !Task.isCancelled else { return }
            switch result {
            case .unchanged(let newTag):
                if let newTag { LAAWorkSessionCache.saveETag(newTag, store: drafts, device: bridge.deviceID, target: target) }
            case .updated(let loaded, _, let newTag, let total, let archivedTotal, _):
                let bounded = LAAWorkRecentArchive.bounded(loaded)
                if bounded != recentArchived { recentArchived = bounded }
                LAAWorkSessionCache.save(bounded, store: drafts, device: bridge.deviceID, target: target)
                LAAWorkSessionCache.saveETag(newTag, store: drafts, device: bridge.deviceID, target: target)
                if let count = total ?? archivedTotal {
                    if archivedTotalCount != count { archivedTotalCount = count }
                    LAAWorkSessionCache.save(count, store: drafts, device: bridge.deviceID, target: LAAWorkRecentArchive.countCacheTarget)
                }
            }
        } catch {
            // Keep any cached recent archived rows intact on transient errors.
        }
    }

    @MainActor private func archiveProject(_ project: LAAWorkProject) async {
        do { try await LAAWorkHTTP.setProjectArchived(project, archived: true, bridge: bridge); await load() }
        catch { archivePrompt = .refused(error) }
    }

    /// Archiving asks first; bringing a session back does not.
    private func toggleArchive(_ session: LAAWorkSession) {
        if session.isArchived { Task { await update(session, archived: false) }; return }
        let pinnedInTree = LAAWorkArchivePrompt.hasPinnedInTree(session, in: sessions)
        linkRequest.dismissPhoneSessionLink()
        archivePrompt = .session(session, pinnedInTree: pinnedInTree) {
            Task { await update(session, archived: true, unpinForArchive: pinnedInTree ? true : nil) }
        }
    }

    /// Moves the Session (and its children, on the Bridge) to another project.
    @MainActor private func move(_ session: LAAWorkSession, to project: LAAWorkProject) async {
        openRow = nil
        do {
            let updated = try await LAAWorkSessionProjects.move(session, to: project, bridge: bridge)
            if let index = sessions.firstIndex(where: { $0.id == updated.id }) { sessions[index] = updated }
            failure = nil
            await load()
        } catch {
            failure = LAAWorkSessionProjects.failure(error)
        }
    }

    @MainActor private func update(_ session: LAAWorkSession, favorite: Bool? = nil, archived: Bool? = nil, unpinForArchive: Bool? = nil) async {
        openRow = nil
        struct Change: Encodable { let favorite: Bool?; let archived: Bool?; let unpinForArchive: Bool? }
        guard let body = try? JSONEncoder().encode(Change(favorite: favorite, archived: archived, unpinForArchive: unpinForArchive)) else { return }
        do {
            let updated: LAAWorkSession = try await LAAWorkHTTP.write(bridge, path: "/v1/sessions/\(session.id)", body: body,
                                                                     key: LAABridgeIdempotencyKey(), method: "PATCH")
            withAnimation(LAAGlassMotion.event(.bar)) {
                if updated.isArchived != showArchived { sessions.removeAll { $0.id == updated.id } }
                else if let index = sessions.firstIndex(where: { $0.id == updated.id }) { sessions[index] = updated }
                if !updated.isArchived {
                    recentArchived.removeAll { $0.id == updated.id }
                }
            }
            failure = nil
            // Archiving takes the children along.
            if archived != nil {
                await load()
                if showRecentArchived { await loadRecentArchived() }
            }
        } catch let error as LAABridgeHTTPError {
            // If a session or descendant was pinned on another device since the
            // list loaded, ask once to confirm unpinning and archiving atomically.
            if archived == true, unpinForArchive != true, LAAWorkArchivePrompt.isPinnedRefusal(error) {
                archivePrompt = .pinnedRetry(session) {
                    Task { await update(session, archived: true, unpinForArchive: true) }
                }
                return
            }
            // A refused archive changes nothing: the row stays, and the
            // reason is said in full rather than in the one-line banner.
            if archived == true { archivePrompt = .refused(error); return }
            failure = error.status == 404 || error.status == 405 ? "MacのLAAアプリを最新にすると使えます。" : LAAWorkHTTP.message(error)
        } catch {
            if archived == true { archivePrompt = .refused(error); return }
            failure = "変更を保存できませんでした。"
        }
    }
    /// Memoizes `RenderIndex.build` across SwiftUI body re-evaluations so
    /// unrelated state changes (open row, expansion, prompts, sheets) reuse the
    /// last index instead of rebuilding it. The key compares every input with
    /// exact equality, so a stale index can never be served. Reference-type
    /// storage keeps the memo out of `@State` mutation (no view-update churn).
    final class RenderIndexCache {
        struct Key: Equatable {
            let sessions: [LAAWorkSession]
            let projects: [LAAWorkProject]
            let query: String
            let projectOrder: Bool
        }

        private var key: Key?
        private var cached: RenderIndex?
        /// Number of actual `RenderIndex.build` calls; unit tests assert hits.
        private(set) var buildCount = 0

        func index(
            sessions: [LAAWorkSession],
            projects: [LAAWorkProject],
            query: String,
            projectOrder: Bool
        ) -> RenderIndex {
            let next = Key(sessions: sessions, projects: projects, query: query, projectOrder: projectOrder)
            if next == key, let cached { return cached }
            let built = RenderIndex.build(sessions: sessions, projects: projects, query: query, projectOrder: projectOrder)
            key = next
            cached = built
            buildCount += 1
            return built
        }
    }

    /// Precomputed O(S log S + P) render index for iPhone Work › Sessions,
    /// eliminating duplicate rows/sections passes and O(S²)/O(P×S²) scans
    /// inside ForEach during redraws and search.
    struct RenderIndex {
        let allOrdered: [LAAWorkSession]
        let active: [LAAWorkSession]
        let pinned: [LAAWorkSession]
        let recent: [LAAWorkSession]
        let descendants: [String: [LAAWorkSession]]
        /// The largest child count in the list; it sizes every card's gutter.
        let maxDescendantCount: Int
        let depthsByID: [String: Int]
        let projectNamesByID: [String: String]
        let activeProjects: [LAAWorkProject]
        let rowsByProjectID: [String: [LAAWorkSession]]
        let ungroupedRows: [LAAWorkSession]

        var isEmpty: Bool { allOrdered.isEmpty }

        nonisolated static func filter(sessions: [LAAWorkSession], query: String) -> [LAAWorkSession] {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return sessions }
            let byID = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var ids = Set(sessions.filter {
                LAAWorkRef.matches(query, ref: $0.ref,
                                   text: [$0.name, $0.observed?.model ?? $0.requested?.model ?? ""])
            }.map(\.id))
            for session in sessions where ids.contains(session.id) {
                var parent = session.parentId
                var seen = Set<String>()
                while let id = parent, seen.insert(id).inserted, let row = byID[id] {
                    ids.insert(id)
                    parent = row.parentId
                }
            }
            return sessions.filter { ids.contains($0.id) }
        }

        nonisolated static func build(
            sessions: [LAAWorkSession],
            projects: [LAAWorkProject],
            query: String,
            projectOrder: Bool
        ) -> RenderIndex {
            let matches = filter(sessions: sessions, query: query)
            let ordered = LAAWorkSessionOrder.rows(matches)
            let allOrdered = ordered.pinned + ordered.recent
            let descendants = LAAWorkSessionOrder.descendants(allOrdered)

            let allByID = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var depthsByID: [String: Int] = [:]
            depthsByID.reserveCapacity(matches.count)
            for row in matches {
                var parent = row.parentId
                var depth = 0
                var seen = Set([row.id])
                while let id = parent, seen.insert(id).inserted, let found = allByID[id], depth < 4 {
                    depth += 1
                    parent = found.parentId
                }
                depthsByID[row.id] = depth
            }

            let projectNamesByID = Dictionary(projects.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            let activeProjects = projects.filter { !$0.isArchived }

            var active: [LAAWorkSession] = []
            var pinned: [LAAWorkSession] = []
            var recent: [LAAWorkSession] = []
            var rowsByProjectID: [String: [LAAWorkSession]] = [:]
            var ungroupedRows: [LAAWorkSession] = []

            if projectOrder {
                let matchByID = Dictionary(matches.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                let activeProjectIDs = Set(activeProjects.map(\.id))
                for row in allOrdered {
                    var current = row
                    var seen = Set<String>()
                    while let parent = current.parentId, seen.insert(parent).inserted, let found = matchByID[parent] {
                        current = found
                    }
                    let resolvedProjectID = current.projectId ?? row.projectId
                    if let pid = resolvedProjectID, activeProjectIDs.contains(pid) {
                        rowsByProjectID[pid, default: []].append(row)
                    } else {
                        ungroupedRows.append(row)
                    }
                }
            } else {
                let ids = Set(allOrdered.map(\.id))
                let roots = allOrdered.filter { $0.parentId == nil || !ids.contains($0.parentId!) }
                var activeIDs = Set<String>()
                for root in roots {
                    let tree = [root] + (descendants[root.id] ?? [])
                    if tree.contains(where: LAAWorkSessionOrder.isActive) {
                        activeIDs.formUnion(tree.map(\.id))
                    }
                }
                active = allOrdered.filter { activeIDs.contains($0.id) }
                pinned = ordered.pinned.filter { !activeIDs.contains($0.id) }
                recent = ordered.recent.filter { !activeIDs.contains($0.id) }
            }

            return RenderIndex(
                allOrdered: allOrdered,
                active: active,
                pinned: pinned,
                recent: recent,
                descendants: descendants,
                maxDescendantCount: descendants.values.map(\.count).max() ?? 0,
                depthsByID: depthsByID,
                projectNamesByID: projectNamesByID,
                activeProjects: activeProjects,
                rowsByProjectID: rowsByProjectID,
                ungroupedRows: ungroupedRows
            )
        }
    }

    #if DEBUG
    /// `-laa-work-review-focus <sessionID>`: open that fixture session with
    /// the reviewer sheet focused, for deterministic captures at 390 pt.
    private func applyFixtureReviewFocusIfNeeded() {
        guard !appliedFixtureReviewFocus else { return }
        let args = ProcessInfo.processInfo.arguments
        guard let focusIndex = args.firstIndex(of: "-laa-work-review-focus"),
              focusIndex + 1 < args.count else { return }
        let focusID = args[focusIndex + 1]
        guard displayedSessions.contains(where: { $0.id == focusID }) else { return }
        appliedFixtureReviewFocus = true
        linkedSessionFocusReviewer = true
        linkedSessionID = focusID
    }
    #endif
}

/// Which sessions the Work list starts with: the LAA project (started in
/// /Users/laa) and their children, plus anything the owner pinned. A session
/// from another repo's old worktree does not appear until it is pinned or
/// opened from the archive.
enum LAAWorkSessionScope {
    static func `default`(_ sessions: [LAAWorkSession], projects: [LAAWorkProject]) -> [LAAWorkSession] {
        let laaProjects = Set(projects.filter { $0.name == "LAA" }.map(\.id))
        var keep = Set<String>()
        for session in sessions {
            if session.isFavorite
                || session.cwd == "/Users/laa"
                || session.projectId.map(laaProjects.contains) == true { keep.insert(session.id) }
        }
        var changed = true
        while changed {
            changed = false
            for session in sessions where !keep.contains(session.id) {
                guard let parent = session.parentId, keep.contains(parent) else { continue }
                keep.insert(session.id)
                changed = true
            }
        }
        return sessions.filter { keep.contains($0.id) }
    }
}

/// One session row: status, name, then project · model · time on one line.
struct LAAWorkSessionRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let session: LAAWorkSession
    let projectName: String?
    let options: LAAWorkSessionOptions?
    var childNeedsDecision = false
    /// Cached final turn, one line; nil simply leaves it out, never a placeholder.
    var lastMessage: String? = nil
    /// On the Mac with more than one pane, the number of the pane that shows
    /// this session, beside its short number. Nil on the phone.
    var pane: LAAWorkPaneBadge.Value? = nil
    /// The phone list passes 0 when a children toggle follows the row, and the
    /// gutter's width when the other rows in the card have one.
    var trailingPadding: CGFloat = LAASpacing.x4

    /// At accessibility sizes the short number sits under the metadata line and
    /// the model is left out, so the row still fits a 390 pt screen.
    private var stacksRef: Bool { dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        HStack(alignment: .center, spacing: LAASpacing.x3) {
            LAAWorkStatusMark(phase: session.needsDecision || childNeedsDecision ? "awaiting_decision" : session.phase)
            LAAHarnessMark(harness: LAAHarness.sessionHarness(for: session), size: 20)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: LAASpacing.x1) {
                    Text(verbatim: session.name).laaTextStyle(.body).fontWeight(.medium)
                        .foregroundStyle(LAAColor.text).lineLimit(2).truncationMode(.middle)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("work.session.\(session.id)")
                    if session.isFavorite { LAASymbol("pin.fill").laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText) }
                }
                metadataLine
                if stacksRef { LAAWorkRefLabel(ref: session.ref) }
                if let reviewer = session.reviewer {
                    LAAWorkReviewerRowLine(reviewer: reviewer, sessionID: session.id)
                }
                if let lastMessage, !lastMessage.isEmpty {
                    Text(verbatim: lastMessage).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText).lineLimit(1)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if let pane { LAAWorkPaneBadge(value: pane) }
            if !stacksRef { LAAWorkRefLabel(ref: session.ref) }
        }
        .padding(.leading, LAASpacing.x4).padding(.trailing, trailingPadding).padding(.vertical, LAASpacing.x3)
        .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumRowHeight, alignment: .leading).contentShape(Rectangle())
    }

    @ViewBuilder private var metadataLine: some View {
        let model = stacksRef ? nil : LAAWorkSessionStyle.model(session, options: options)
        let account = LAAWorkSessionStyle.accountText(session)
        let time = LAAWorkSessionStyle.relative(session.updatedAt)
        let compactTime = LAAWorkSessionStyle.relativeCompact(session.updatedAt)
        if stacksRef {
            metadataRow(model: nil, account: account, time: time)
        } else {
            // The full row is measured at its ideal width, so ViewThatFits drops
            // the model whenever it would truncate to a sliver or clip the date.
            ViewThatFits(in: .horizontal) {
                metadataRow(model: model, account: account, time: time)
                    .fixedSize(horizontal: true, vertical: false)
                metadataRow(model: nil, account: account, time: time)
                    .fixedSize(horizontal: true, vertical: false)
                metadataRow(model: nil, account: account, time: compactTime)
            }
        }
    }

    private func metadataRow(model: String?, account: String?, time: String?) -> some View {
        HStack(spacing: 0) {
            if let model {
                Text(verbatim: model)
                    .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                    .lineLimit(1).truncationMode(.tail)
                    .layoutPriority(0)
            }
            if let account {
                if model != nil { metadataSeparator }
                Text(verbatim: account)
                    .laaTextStyle(.secondary).fontWeight(.medium)
                    .foregroundStyle(LAAColor.text)
                    .lineLimit(1)
                    .layoutPriority(1)
                    .accessibilityIdentifier("work.session.\(session.id).account")
            }
            if let time {
                if model != nil || account != nil { metadataSeparator }
                Text(verbatim: time)
                    .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                    .lineLimit(1)
                    .monospacedDigit()
                    .layoutPriority(1)
            }
        }
    }

    private var metadataSeparator: some View {
        Text(verbatim: " · ")
            .laaTextStyle(.secondary)
            .foregroundStyle(LAAColor.secondaryText)
            .lineLimit(1)
            .layoutPriority(1)
    }
}

/// A Mac pane's number: on its heading and on the list row it shows. The
/// focused pane's is filled, the others' sit on the subtle surface.
struct LAAWorkPaneBadge: View {
    struct Value: Equatable {
        let number: Int
        let focused: Bool
    }

    let value: Value

    var body: some View {
        Text(verbatim: "\(value.number)")
            .laaTextStyle(.section).monospacedDigit()
            .foregroundStyle(value.focused ? LAAColor.filledButtonText : LAAColor.secondaryText)
            .frame(minWidth: 20, minHeight: 20)
            .background(value.focused ? LAAColor.filledButton : LAAColor.subtleSurface, in: Circle())
            .accessibilityLabel(Text(verbatim: "ペイン\(value.number)"))
    }
}

/// Opens and closes a parent's children. It sits beside the swipe row, not in
/// it, so a tap here cannot also open the session.
struct LAAWorkChildDisclosure: View {
    @Environment(\.laaDesktop) private var laaDesktop
    let id: String
    let count: Int
    let open: Bool
    /// The phone list passes its gutter, so the gutter's whole width presses
    /// the toggle.
    var minWidth: CGFloat = LAASpacing.minimumTouchTarget
    let toggle: () -> Void

    /// The trailing column the phone list keeps for its largest child count, so
    /// every row's short number lines up: 8 + 8 padding, 4 gap, 16 chevron and
    /// 10 clearance, plus the digits. Callers scale `digit` with footnote text.
    static func phoneGutter(maxCount: Int, digit: CGFloat = 8.2) -> CGFloat {
        let scale = LAAType.platformScale
        return maxCount > 0 ? (30 + 16 * scale) + CGFloat(String(maxCount).count) * digit * scale : 0
    }

    /// The smallest hit target the disclosure keeps on either axis. Slightly
    /// over 44 pt so floating-point layout cannot round it down to 44.
    static let minimumHitTarget: CGFloat = 46

    var body: some View {
        let hitMin = max(Self.minimumHitTarget, LAASpacing.minimumTouchTarget)
        Button(action: toggle) {
            HStack(spacing: LAASpacing.x1) {
                Text(verbatim: "\(count)").laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Image(systemName: "chevron.down")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.semibold)
                    .frame(width: LAAIconSize.inline * LAAType.platformScale,
                           height: LAAIconSize.inline * LAAType.platformScale)
                    .foregroundStyle(LAAColor.secondaryText)
                    .rotationEffect(.degrees(open ? 0 : -90))
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, LAASpacing.x2)
            .frame(minWidth: max(minWidth, hitMin), minHeight: hitMin, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: open ? "Collapse children" : "Expand children"))
        .accessibilityValue(Text(verbatim: "\(count)"))
        .accessibilityIdentifier("work.session.\(id).children")
    }
}

enum LAAWorkSessionOrder {
    static func isActive(_ row: LAAWorkSession) -> Bool {
        row.needsDecision || ["running", "created", "awaiting_decision"].contains(row.phase)
    }

    static func projectID(_ row: LAAWorkSession, in rows: [LAAWorkSession]) -> String? {
        var current = row
        var seen = Set<String>()
        while let parent = current.parentId, seen.insert(parent).inserted, let found = rows.first(where: { $0.id == parent }) { current = found }
        return current.projectId ?? row.projectId
    }

    /// Keep a whole conversation tree together, promoting a parent when any
    /// child is running or waiting for a decision.
    static func sections(_ sessions: [LAAWorkSession]) -> (active: [LAAWorkSession], pinned: [LAAWorkSession], recent: [LAAWorkSession]) {
        let ordered = rows(sessions)
        let all = ordered.pinned + ordered.recent
        let children = descendants(all)
        let ids = Set(all.map(\.id))
        let roots = all.filter { $0.parentId == nil || !ids.contains($0.parentId!) }
        var active = Set<String>()
        for root in roots {
            let tree = [root] + (children[root.id] ?? [])
            if tree.contains(where: isActive) { active.formUnion(tree.map(\.id)) }
        }
        return (all.filter { active.contains($0.id) }, ordered.pinned.filter { !active.contains($0.id) }, ordered.recent.filter { !active.contains($0.id) })
    }

    /// Favourites first, then the rest; each newest first.
    static func rows(_ sessions: [LAAWorkSession]) -> (pinned: [LAAWorkSession], recent: [LAAWorkSession]) {
        let sorted = sessions.sorted { $0.updatedAt > $1.updatedAt }
        let ids = Set(sessions.map(\.id))
        var childrenByParent: [String: [LAAWorkSession]] = [:]
        childrenByParent.reserveCapacity(sorted.count)
        var roots: [LAAWorkSession] = []
        for row in sorted {
            if let parent = row.parentId, ids.contains(parent) {
                childrenByParent[parent, default: []].append(row)
            } else {
                roots.append(row)
            }
        }
        var visited = Set<String>()
        visited.reserveCapacity(sorted.count)
        func tree(_ row: LAAWorkSession) -> [LAAWorkSession] {
            guard visited.insert(row.id).inserted else { return [] }
            var out = [row]
            if let kids = childrenByParent[row.id] {
                for kid in kids { out.append(contentsOf: tree(kid)) }
            }
            return out
        }
        var pinned: [LAAWorkSession] = [], recent: [LAAWorkSession] = []
        for root in roots {
            let rows = tree(root)
            if rows.contains(where: \.isFavorite) { pinned += rows } else { recent += rows }
        }
        recent += sorted.filter { !visited.contains($0.id) }
        return (pinned, recent)
    }
    /// Everything under each session that has children, however deep.
    static func descendants(_ rows: [LAAWorkSession]) -> [String: [LAAWorkSession]] {
        let byID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [String: [LAAWorkSession]] = [:]
        for row in rows {
            var parent = row.parentId, seen = Set([row.id])
            while let id = parent, seen.insert(id).inserted, let found = byID[id] {
                result[id, default: []].append(row)
                parent = found.parentId
            }
        }
        return result
    }
    /// The rows left once closed parents fold their children away.
    static func visible(_ rows: [LAAWorkSession], expanded: Set<String>) -> [LAAWorkSession] {
        let byID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return rows.filter { row in
            var parent = row.parentId, seen = Set([row.id])
            while let id = parent, seen.insert(id).inserted, let found = byID[id] {
                if !expanded.contains(id) { return false }
                parent = found.parentId
            }
            return true
        }
    }
    static func depth(_ row: LAAWorkSession, in rows: [LAAWorkSession]) -> Int {
        var parent = row.parentId, depth = 0, seen = Set([row.id])
        while let id = parent, seen.insert(id).inserted, let found = rows.first(where: { $0.id == id }), depth < 4 {
            depth += 1; parent = found.parentId
        }
        return depth
    }
}

enum LAAWorkSessionStyle {
    static func effort(_ raw: String?) -> String? {
        if raw?.isEmpty == true { return raw }
        return LAAEffort.name(raw)
    }

    /// "Opus 5.5 High": Claude's model names stand alone, so its prefix is dropped,
    /// and a trailing build number ("-1017") is left to the detail screen.
    static func shortLabel(_ label: String) -> String {
        let name = label.hasPrefix("Claude ") ? String(label.dropFirst("Claude ".count)) : label
        return name.replacingOccurrences(of: #"-\d{4}$"#, with: "", options: .regularExpression)
    }

    /// A multi-model Orchestrator+Swarm preset label ("Standard: Helium + DS1214 (H)")
    /// or its `preset:` wire id: never a single model name to rewrite.
    static func isPresetWireOrLabel(_ raw: String) -> Bool {
        let lower = raw.lowercased()
        if lower.hasPrefix("preset:") { return true }
        return raw.contains(":") && raw.contains("+") && !raw.contains("[") && !raw.hasPrefix("/") && !lower.hasPrefix("laa-")
    }

    static func profileLabel(_ profile: LAAWorkSessionOptions.Profile, fast: Bool = false) -> String {
        let base = (profile.preset == true || profile.model.lowercased().hasPrefix("preset:"))
            ? profile.label : displayModel(profile.label)
        return [base, effort(profile.effort)].compactMap { $0 }.joined(separator: " ") + (fast ? " · Fast" : "")
    }

    static func accountLabel(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else { return nil }
        if raw == "ultra" || raw == "ultra1" { return "Ultra 1" }
        if raw.hasPrefix("ultra") {
            let suffix = raw.dropFirst("ultra".count)
            if !suffix.isEmpty, suffix.first != "0",
               suffix.allSatisfy({ $0.isASCII && $0.isNumber }),
               let number = Int(suffix), number >= 2 {
                return "Ultra \(number)"
            }
        }
        return raw
    }

    /// Account slot of the row metadata line: session-scoped active
    /// `pi-colab-llm` Sessions show their Colab seat instead of the account.
    static func accountText(_ session: LAAWorkSession, now: Date = Date()) -> String? {
        if let colab = colabBadge(session, now: now) { return colab }
        return accountLabel(session.account)
    }

    static func colabBadge(_ session: LAAWorkSession, now: Date = Date()) -> String? {
        guard !session.isArchived, session.phase != "closed" else { return nil }
        let provider = session.observed?.provider ?? session.requested?.provider
        guard provider == "pi-colab-llm" else { return nil }
        guard let colab = session.colab, colab.scope == .session, colab.isActive(at: now) else { return nil }
        switch LAAWorkComputePresentation.normalizeAccount(colab.account) {
        case "ultra1": return "Colab U1"
        case "ultra2": return "Colab U2"
        default: return "Colab"
        }
    }

    static func model(_ session: LAAWorkSession, options: LAAWorkSessionOptions?) -> String? {
        // A model, provider or effort the owner changed after the start is the
        // row's model now; the starting profile would name the old one.
        let profile = options?.switchingOptions.profiles.first { $0.id == session.profile }
        if let profile,
           let observed = session.observed, let model = observed.model,
           (observed.provider.map { $0 != profile.provider } ?? false)
               || model != profile.model
               || (observed.effort.map { $0 != profile.effort } ?? false),
           let applied = appliedModel(session, options: options) {
            return applied.replacingOccurrences(of: " · ", with: " ")
        }
        if let profile {
            return profileLabel(profile, fast: session.fast == true)
        }
        // The same name the follow-up chip and the heading show; the id only
        // when nothing readable is there.
        let provider = session.observed?.provider ?? session.requested?.provider
        let model = session.observed?.model ?? session.requested?.model
        return model.map { [modelName($0, provider: provider, options: options) ?? displayModel($0),
                            effort(session.observed?.effort ?? session.requested?.effort)].compactMap { $0 }.joined(separator: " · ") }
    }

    static func displayModel(_ raw: String) -> String {
        let lower = raw.lowercased()
        if Self.isPresetWireOrLabel(raw) { return shortLabel(raw) }
        if lower.contains("deepseek") {
            let name = (lower.contains("abliterated") || lower.contains("uncensored"))
                ? "DeepSeek V4.1 Flash Abliterated" : "DeepSeek V4.1 Flash"
            if lower.contains("ultrafast") { return name + " UltraFast" }
            // Refuseless serves Abliterated and Abliterated Fast side by side (2026-12-19): keep Fast visible.
            return lower.contains("fast") ? name + " Fast" : name
        }
        if lower.contains("ds1214") {
            let name = (lower.contains("abliterated") || lower.contains("uncensored"))
                ? "DeepSeek V4.1 Flash Abliterated" : "DeepSeek V4.1 Flash"
            if lower.contains("ultrafast") { return name + " UltraFast" }
            return lower.contains("fast") ? name + " Fast" : name
        }
        if lower == "gemini-pro-orchestrator-neon" { return LAAModelDisplay.neonOrchestrator }
        if lower.hasPrefix("minimax-") {
            return LAAModelCapsule.readableName(raw) ?? shortLabel(raw)
        }
        if lower.hasPrefix("gpt-oss-120b") { return "GPT-OSS 120B" }
        if lower.contains("gpt-6.1-sol") { return "GPT 6.1 Sol" }
        if lower.contains("gpt-6.1-terra") { return "GPT 6.1 Terra" }
        // A Claude wire id the model table does not list ("claude-opus-4-8",
        // the model a provider's own fallback ran on): "Opus 4.8".
        // Pure string parsing avoids repeated libswift_StringProcessing Regex
        // bytecode compilation on the main thread (iOS 0x8BADF00D watchdog crash).
        if let parsed = Self.parseClaudeWireID(lower) {
            return parsed
        }
        if lower.contains("opus") {
            return shortLabel(raw).replacingOccurrences(of: "claude-opus-", with: "Opus ").replacingOccurrences(of: "-", with: ".")
        }
        // A human Colab label can contain a GPU pair (A100/L4). Only hide actual route paths.
        if lower.hasPrefix("laa-colab-open-llm") || lower.hasPrefix("colab-") {
            return LAAModelCapsule.readableName(raw) ?? "Colab"
        }
        if lower.contains("（colab") && !lower.hasPrefix("/") && !lower.hasPrefix("laa-") { return shortLabel(raw) }
        if raw.contains("[") || raw.contains("/") || raw.hasPrefix("laa-") { return "AI" }
        return shortLabel(raw)
    }

    private static func parseClaudeWireID(_ lower: String) -> String? {
        guard lower.hasPrefix("claude-") else { return nil }
        var parts = lower.dropFirst("claude-".count).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return nil }
        let family = String(parts.removeFirst())
        guard ["opus", "sonnet", "haiku", "fable", "mythos"].contains(family) else { return nil }
        if let last = parts.last, last.count == 8, last.allSatisfy(\.isASCII), last.allSatisfy(\.isNumber) {
            parts.removeLast()
        }
        guard (1...2).contains(parts.count) else { return nil }
        let major = parts[0]
        guard !major.isEmpty, major.allSatisfy(\.isASCII), major.allSatisfy(\.isNumber) else { return nil }
        if parts.count == 2 {
            let minor = parts[1]
            guard (1...2).contains(minor.count), minor.allSatisfy(\.isASCII), minor.allSatisfy(\.isNumber) else { return nil }
            return "\(family.capitalized) \(major).\(minor)"
        }
        return "\(family.capitalized) \(major)"
    }

    /// What the daemon reports as applied, not what the Bridge requested. Nil
    /// unless the daemon has reported both the model and its applied effort.
    static func appliedModel(_ session: LAAWorkSession, options: LAAWorkSessionOptions?) -> String? {
        guard let observed = session.observed, let model = observed.model, !model.isEmpty,
              let effort = effort(observed.effort), !effort.isEmpty else { return nil }
        let matched = options?.switchingOptions.profiles.first { $0.provider == observed.provider && $0.model == model }
        if let matched, matched.preset == true || model.lowercased().hasPrefix("preset:") {
            return "\(matched.label) · \(effort)"
        }
        return "\(displayModel(matched?.label ?? model)) · \(effort)"
    }

    /// The efforts the owner can move a running session to: what Paseo lists
    /// for the model, or, when the Bridge could not ask it, the efforts of the
    /// model table's profiles. The table alone left Fable and Mythos with
    /// High only, also after switching away from Mythos (owner, 2026-11-13).
    static func offeredEfforts(provider: String?, model: String?, options: LAAWorkSessionOptions?) -> Set<String> {
        guard let options, let model else { return [] }
        let listed = (options.efforts?.first { $0.provider == provider && $0.model == model }?.efforts ?? [])
            .filter { $0.lowercased() != "max" }
        if !listed.isEmpty { return Set(listed) }
        return Set(options.switchingOptions.profiles.filter {
            $0.provider == provider && $0.model == model && $0.effort.lowercased() != "max"
        }.map(\.effort))
    }

    /// The effort menu of a running session, lowest first. Empty when the
    /// model is unknown or nothing is offered for it: no menu from a guess.
    /// The daemon's current value is always listed, even when it is not
    /// offered, so the menu shows what is applied (a historical Max stays
    /// disabled because offeredEfforts never contains it).
    static func effortChoices(_ session: LAAWorkSession, options: LAAWorkSessionOptions?) -> [String] {
        guard let observed = session.observed else { return [] }
        var values = offeredEfforts(provider: observed.provider, model: observed.model, options: options)
        guard !values.isEmpty else { return [] }
        if let current = observed.effort, !current.isEmpty { values.insert(current) }
        return values.sorted { effortRank($0) < effortRank($1) }
    }

    static func effortRank(_ value: String) -> Int { LAAEffort.rank(value) }

    static func isDeepEffort(_ value: String?) -> Bool { LAAEffort.isDeep(value) }

    /// A model's name as the transcript and the pill show it: the model table's
    /// label when it lists the model, else a name read from the wire id.
    static func modelName(_ model: String?, provider: String?, options: LAAWorkSessionOptions?) -> String? {
        guard let model, !model.isEmpty else { return nil }
        let profiles = options?.switchingOptions.profiles
        let matched = profiles?.first { $0.provider == provider && $0.model == model }
            ?? profiles?.first { $0.model == model }
        if let matched, matched.preset == true || model.lowercased().hasPrefix("preset:") {
            return matched.label
        }
        let name = displayModel(matched?.label ?? model)
        return name == "AI" ? nil : name
    }

    /// The provider alone, for a reply whose exact model the Bridge cannot
    /// vouch for: Paseo never moves a session to another provider.
    static func providerName(_ provider: String?, model: String? = nil) -> String? {
        LAAModelFace.face(model: model, provider: provider).providerName
    }

    /// What the owner last asked for: a later change in the app wins over the
    /// request that started the session.
    static func asked(_ session: LAAWorkSession) -> (model: String?, effort: String?) {
        (session.ownerChanged?.model ?? session.requested?.model,
         session.ownerChanged?.effort ?? session.requested?.effort)
    }

    /// The mismatch, as the owner reads it: "依頼 Fable 5.2 → 実行 Opus 4.8".
    /// Nil when request and observation agree, or either is unknown.
    struct Mismatch: Equatable {
        let requested: String
        let running: String
        /// "11/11 07:46 に切替を確認": only when the Bridge itself saw the
        /// switch to the running model and the owner did not ask for it.
        let seen: String?
    }

    static func mismatch(_ session: LAAWorkSession, options: LAAWorkSessionOptions?) -> Mismatch? {
        guard session.modelMismatch, let observed = session.observed else { return nil }
        let wanted = asked(session)
        let provider = observed.provider ?? session.requested?.provider
        var requested: [String] = [], running: [String] = []
        if let model = wanted.model, let actual = observed.model, !model.isEmpty, !actual.isEmpty, model != actual {
            requested.append(modelName(model, provider: provider, options: options) ?? model)
            running.append(modelName(actual, provider: provider, options: options) ?? actual)
        }
        if let effort = wanted.effort, let actual = observed.effort, !effort.isEmpty, !actual.isEmpty, effort != actual {
            requested.append(self.effort(effort) ?? effort)
            running.append(self.effort(actual) ?? actual)
        }
        guard !requested.isEmpty else { return nil }
        var seen: String?
        if let change = session.modelChange, change.byOwner != true, change.to?.model == observed.model,
           let date = change.seenAt.flatMap(LAAWorkFreshness.date) {
            seen = LAADateText.string(date, .monthDayTime) + " に切替を確認"
        }
        return Mismatch(requested: requested.joined(separator: " "), running: running.joined(separator: " "), seen: seen)
    }

    struct ModelChoice: Hashable {
        let model: String
        let label: String
    }

    /// The models the session's provider can switch to, from the same model
    /// table as the new-session picker, in its order. Paseo changes a model only
    /// within its provider, so another provider's models are never offered.
    static func modelChoices(_ session: LAAWorkSession, options: LAAWorkSessionOptions?) -> [ModelChoice] {
        guard let options, let provider = session.observed?.provider ?? session.requested?.provider else { return [] }
        var seen = Set<String>()
        return options.switchingOptions.profiles.filter { $0.provider == provider && seen.insert($0.model).inserted }
            .map { profile in
                let isPreset = profile.preset == true || profile.model.lowercased().hasPrefix("preset:")
                return ModelChoice(model: profile.model,
                                   label: isPreset ? profile.label : displayModel(shortLabel(profile.label)))
            }
    }

    /// The list mark's colour, so the detail heading names a phase in the
    /// same colour the row did (an error is red in both).
    static func statusColor(_ phase: String) -> Color {
        LAAWorkStatus.session(phase).color
    }

    static func relative(_ text: String) -> String? {
        MessageTimestampFormatter.date(from: text).map { LAADateText.relative($0) }
    }

    /// The row's time when the full relative label is too wide: within a day
    /// the same relative text, older than a day the month and day without the
    /// weekday ("M月d日").
    static func relativeCompact(_ text: String) -> String? {
        guard let date = MessageTimestampFormatter.date(from: text) else { return nil }
        if abs(Date.now.timeIntervalSince(date)) < 86_400 { return LAADateText.relative(date) }
        return LAADateText.string(date, .monthDay)
    }
}

enum LAAWorkPaging {
    @MainActor static func all<T: Decodable>(_ bridge: LAABridgeSession, _ path: String,
                                             query: [URLQueryItem] = []) async throws -> [T] {
        try await pages(bridge, path, query: query).items
    }

    /// Every page, and whether the Bridge said the Work engine was down while
    /// it answered from its stored rows.
    @MainActor static func pages<T: Decodable>(_ bridge: LAABridgeSession, _ path: String,
                                               query: [URLQueryItem] = []) async throws -> (items: [T], engineDown: Bool) {
        var all: [T] = []
        var engineDown = false
        var cursor: String?
        var seen = Set<String>()
        repeat {
            let items = query + (cursor.map { [URLQueryItem(name: "cursor", value: $0)] } ?? [])
            let page: LAAWorkPage<T> = try await bridge.read(LAAWorkPresentation.path(path, query: items))
            all.append(contentsOf: page.items)
            if page.engine?.available == false { engineDown = true }
            cursor = page.nextCursor
            if let cursor, !seen.insert(cursor).inserted { throw LAABridgeError.invalidResponse }
        } while cursor != nil && seen.count < 50
        guard cursor == nil else { throw LAABridgeError.invalidResponse }
        return (all, engineDown)
    }

    /// Conditional full-list fetch using `If-None-Match` on page 1. A 304 skips
    /// JSON decoding and list diffing completely; multi-page results return a nil
    /// ETag so subsequent refreshes always paginate completely.
    @MainActor static func pagesConditional<T: Decodable>(
        _ bridge: LAABridgeSession,
        _ path: String,
        query: [URLQueryItem] = [],
        ifNoneMatch: String?
    ) async throws -> LAAConditionalPageResult<T> {
        let firstPath = LAAWorkPresentation.path(path, query: query)
        let firstResponse: LAABridgeResponse<LAAWorkPage<T>>
        do {
            firstResponse = try await bridge.request(method: "GET", path: firstPath, ifNoneMatch: ifNoneMatch)
        } catch let error as LAABridgeHTTPError where error.status == 304 && ifNoneMatch != nil {
            return .unchanged(etag: error.currentETag ?? ifNoneMatch)
        } catch let error as LAABridgeHTTPError {
            throw error.legacyError
        }
        let firstPage = firstResponse.data
        var all = firstPage.items
        var engineDown = firstPage.engine?.available == false
        var cursor = firstPage.nextCursor
        guard cursor != nil else {
            return .updated(items: all, engineDown: engineDown, etag: firstResponse.etag)
        }
        var seen = Set<String>()
        if let firstCursor = cursor { seen.insert(firstCursor) }
        while let nextCursor = cursor, seen.count < 50 {
            let items = query + [URLQueryItem(name: "cursor", value: nextCursor)]
            let page: LAAWorkPage<T> = try await bridge.read(LAAWorkPresentation.path(path, query: items))
            all.append(contentsOf: page.items)
            if page.engine?.available == false { engineDown = true }
            cursor = page.nextCursor
            if let cursor, !seen.insert(cursor).inserted { throw LAABridgeError.invalidResponse }
        }
        guard cursor == nil else { throw LAABridgeError.invalidResponse }
        return .updated(items: all, engineDown: engineDown, etag: nil)
    }

    /// Conditional full-list fetch preserving Bridge page-level count metadata (`total` and `archivedTotal`).
    @MainActor static func pagesConditionalWithMeta<T: Decodable>(
        _ bridge: LAABridgeSession,
        _ path: String,
        query: [URLQueryItem] = [],
        ifNoneMatch: String?
    ) async throws -> LAAConditionalSessionPageResult<T> {
        let firstPath = LAAWorkPresentation.path(path, query: query)
        let firstResponse: LAABridgeResponse<LAAWorkPage<T>>
        do {
            firstResponse = try await bridge.request(method: "GET", path: firstPath, ifNoneMatch: ifNoneMatch)
        } catch let error as LAABridgeHTTPError where error.status == 304 && ifNoneMatch != nil {
            return .unchanged(etag: error.currentETag ?? ifNoneMatch)
        } catch let error as LAABridgeHTTPError {
            throw error.legacyError
        }
        let firstPage = firstResponse.data
        var all = firstPage.items
        var engineDown = firstPage.engine?.available == false
        var cursor = firstPage.nextCursor
        let total = firstPage.total
        let archivedTotal = firstPage.archivedTotal
        guard cursor != nil else {
            return .updated(items: all, engineDown: engineDown, etag: firstResponse.etag,
                            total: total, archivedTotal: archivedTotal, hasMore: false)
        }
        var seen = Set<String>()
        if let firstCursor = cursor { seen.insert(firstCursor) }
        while let nextCursor = cursor, seen.count < 50 {
            let items = query + [URLQueryItem(name: "cursor", value: nextCursor)]
            let page: LAAWorkPage<T> = try await bridge.read(LAAWorkPresentation.path(path, query: items))
            all.append(contentsOf: page.items)
            if page.engine?.available == false { engineDown = true }
            cursor = page.nextCursor
            if let cursor, !seen.insert(cursor).inserted { throw LAABridgeError.invalidResponse }
        }
        guard cursor == nil else { throw LAABridgeError.invalidResponse }
        return .updated(items: all, engineDown: engineDown, etag: nil,
                        total: total, archivedTotal: archivedTotal, hasMore: false)
    }

    /// Single-page conditional fetch that never follows `nextCursor` (for bounded recent-10 archive reads).
    @MainActor static func singlePageConditional<T: Decodable>(
        _ bridge: LAABridgeSession,
        _ path: String,
        query: [URLQueryItem] = [],
        ifNoneMatch: String?
    ) async throws -> LAAConditionalSessionPageResult<T> {
        let firstPath = LAAWorkPresentation.path(path, query: query)
        let firstResponse: LAABridgeResponse<LAAWorkPage<T>>
        do {
            firstResponse = try await bridge.request(method: "GET", path: firstPath, ifNoneMatch: ifNoneMatch)
        } catch let error as LAABridgeHTTPError where error.status == 304 && ifNoneMatch != nil {
            return .unchanged(etag: error.currentETag ?? ifNoneMatch)
        } catch let error as LAABridgeHTTPError {
            throw error.legacyError
        }
        let page = firstResponse.data
        return .updated(
            items: page.items,
            engineDown: page.engine?.available == false,
            etag: firstResponse.etag,
            total: page.total,
            archivedTotal: page.archivedTotal,
            hasMore: page.nextCursor != nil
        )
    }
}

/// Bounded recent-archive helpers shared by iPhone (`LAAWorkSessionsSection`)
/// and Mac (`LAAWorkDesktopSessionsView`).
enum LAAWorkRecentArchive {
    static let recentLimit = 10
    static let archivedViewLimit = 50
    static let cacheTarget = "archived:recent10"
    static let countCacheTarget = "archived:total"

    static func bounded(_ rows: [LAAWorkSession]) -> [LAAWorkSession] {
        Array(rows.filter(\.isArchived).prefix(recentLimit))
    }

    static func resolvedTotal(reported: Int?, loadedCount: Int) -> Int? {
        if let reported { return max(0, reported) }
        return loadedCount > 0 ? loadedCount : nil
    }
}

/// The list is the last confirmed state because the Work engine did not answer.
struct LAAWorkEngineDownLine: View {
    var body: some View {
        Label(LAACopy.WorkTab.engineDownList, systemImage: "exclamationmark.triangle.fill")
            .laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("work.sessions.engineDown")
    }
}

struct LAAWorkFailure: View {
    let text: String
    let retry: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: LAASpacing.x2) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(LAAColor.attention)
            Text(verbatim: text).laaTextStyle(.secondary).foregroundStyle(LAAColor.text).lineLimit(1)
            Spacer(minLength: LAASpacing.x2)
            Button(action: retry) {
                Text(verbatim: LAACopy.WorkTab.retry)
                    .laaTextStyle(.secondary).foregroundStyle(LAAColor.link)
                    .laaControlHitTarget()
            }
            .buttonStyle(.plain)
        }
        .padding(LAASpacing.x3)
        .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous))
    }
}

/// A row that reveals one action on each side. A short swipe opens the
/// button and leaves it there to be chosen; a full swipe chooses it. Either
/// way the action decides whether to ask first (archiving always asks).
/// The drag only claims clearly horizontal movement so the page still scrolls.
struct LAAWorkSwipeRow<Content: View>: View {
    struct Action {
        let title: String
        let systemImage: String
        let tint: Color
        var identifier: String? = nil
        let run: () -> Void
    }
    let id: String
    @Binding var openID: String?
    let leading: Action
    var trailing: Action?
    var rowBackground: Color = LAAColor.surface
    let onOpen: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var offset: CGFloat = 0
    @State private var settled: CGFloat = 0

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                actionButton(leading, shown: offset > 0).frame(width: max(0, offset)).opacity(offset > 0 ? 1 : 0)
                Spacer(minLength: 0)
                if let trailing { actionButton(trailing, shown: offset < 0).frame(width: max(0, -offset)).opacity(offset < 0 ? 1 : 0) }
            }
            content()
                .background(rowBackground)
                .contentShape(Rectangle())
                .offset(x: offset)
                // A completed drag must not also activate the row. Keep the
                // gesture on the content so the revealed buttons stay separate.
                .simultaneousGesture(drag.exclusively(before: TapGesture().onEnded { open() }))
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { open() }
                .accessibilityAction(named: Text(verbatim: leading.title)) { leading.run() }
                .accessibilityActions {
                    if let trailing { Button { trailing.run() } label: { Text(verbatim: trailing.title) } }
                }
        }
        .clipped()
        .laaSwipeNavigationExcluded()
        .onChange(of: openID) { _, value in
            if value != id && offset != 0 { withAnimation(LAAGlassMotion.event(.bar)) { offset = 0 }; settled = 0 }
        }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 18)
                .onChanged { value in
                    guard abs(value.translation.width) > abs(value.translation.height) * 1.4 else { return }
                    if openID != id { openID = id }
                    offset = settled + value.translation.width
                    if trailing == nil { offset = max(0, offset) }
                }
                .onEnded { value in
                    guard abs(value.translation.width) > abs(value.translation.height) * 1.4 else {
                        withAnimation(LAAGlassMotion.event(.bar)) { offset = settled }
                        return
                    }
                    switch LAAWorkSwipe.outcome(settled: settled, moved: value.translation.width,
                                                predicted: value.predictedEndTranslation.width, hasTrailing: trailing != nil) {
                    case .runLeading: finish(leading)
                    case .runTrailing: if let trailing { finish(trailing) }
                    case .rest(let target):
                        withAnimation(LAAGlassMotion.event(.bar)) { offset = target }
                        settled = target
                    }
                }
    }

    private func open() {
        if offset != 0 {
            withAnimation(LAAGlassMotion.event(.bar)) { offset = 0 }
            settled = 0
        } else {
            onOpen()
        }
    }

    private func actionButton(_ action: Action, shown: Bool) -> some View {
        Button { finish(action) } label: {
            VStack(spacing: 2) {
                Image(systemName: action.systemImage)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.semibold)
                    .frame(width: LAAButtonMetrics.chromeIcon.glyph, height: LAAButtonMetrics.chromeIcon.glyph)
                Text(verbatim: action.title).laaTextStyle(.note).fontWeight(.semibold).lineLimit(1)
            }
            .foregroundStyle(LAAColor.filledButtonText)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(action.tint)
        }
        .buttonStyle(.plain)
        // Reachable once it is on screen; VoiceOver uses the row's actions.
        .accessibilityHidden(!shown)
        .accessibilityLabel(Text(verbatim: action.title))
        .accessibilityIdentifier(action.identifier ?? "")
    }

    private func finish(_ action: Action) {
        withAnimation(LAAGlassMotion.event(.bar)) { offset = 0 }
        settled = 0
        action.run()
    }
}

/// Where a swipe on a Work row ends. A short swipe (about a third of the
/// button) opens the button and leaves it there; the action runs only from a
/// full swipe the finger really made, so a quick flick opens the button
/// instead of choosing it (2026-11-13).
enum LAAWorkSwipe {
    static let reveal: CGFloat = 88
    static let commit: CGFloat = 200
    static let open: CGFloat = 28

    enum Outcome: Equatable { case runLeading, runTrailing, rest(CGFloat) }

    static func outcome(settled: CGFloat, moved: CGFloat, predicted: CGFloat, hasTrailing: Bool) -> Outcome {
        let reached = settled + moved
        if reached > commit { return .runLeading }
        if reached < -commit, hasTrailing { return .runTrailing }
        let final = settled + predicted
        let target: CGFloat
        if settled > 0 {
            // Open on the left: a drag back to the left closes it.
            target = moved < -open ? (hasTrailing && final < -open ? -reveal : 0) : reveal
        } else if settled < 0 {
            target = moved > open ? (final > open ? reveal : 0) : -reveal
        } else if max(reached, final) > open {
            target = reveal
        } else if hasTrailing, min(reached, final) < -open {
            target = -reveal
        } else {
            target = 0
        }
        return .rest(target)
    }
}
/// iPhone findings 2026-11 (Sessions list at rest): the rows that run under
/// the floating glass tab bar read as cut through. iOS 26's soft bottom scroll
/// edge fades them under the bar, as the Chat transcript does under its
/// composer; the tab root's `laaTabBarClearance` still lets the last row
/// scroll clear of the glass.
struct LAAWorkListBottomEdge: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectStyle(.soft, for: .bottom)
        } else {
            content
        }
    }
}
#endif
