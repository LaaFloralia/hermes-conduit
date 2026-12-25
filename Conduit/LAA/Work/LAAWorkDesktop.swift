#if LAA_BUILD
import LAAKit
import SwiftUI

extension View {
    /// Catalyst can consume Escape in the native text responder before an
    /// ancestor's onKeyPress. Publish a real cancel shortcut only while this
    /// column owns a layer. An empty column or a covering sheet gets no binding.
    func workCancelShortcut(active: Bool, modalPresented: Bool, action: @escaping () -> Void) -> some View {
        background {
            if active && !modalPresented {
                Button(action: action) { EmptyView() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// Small, testable list behaviour shared by the Mac Work columns.
enum LAAWorkDesktopList {
    /// Precomputed desktop session rows and O(1) lookup tables for a single
    /// render pass, avoiding repeated O(N) ancestor scans during project
    /// sorting and row layout.
    struct SessionIndex {
        struct Reveal: Equatable {
            let id: String
            let ancestors: Set<String>
        }

        let reveal: Reveal?
        let ordered: [LAAWorkSession]
        let childrenByID: [String: [LAAWorkSession]]
        let depthsByID: [String: Int]
        let projectsByID: [String: LAAWorkProject]
        let projectBySessionID: [String: LAAWorkProject]
        let groupProjectIDBySessionID: [String: String]

        static func build(
            sessions: [LAAWorkSession],
            projects: [LAAWorkProject],
            search: String,
            projectOrder: Bool,
            expanded: Set<String>,
            revealID: String? = nil
        ) -> SessionIndex {
            let searching = !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let filtered = sessions.filter {
                LAAWorkRef.matches(search, ref: $0.ref, text: [$0.name, $0.observed?.model ?? $0.requested?.model ?? ""])
            }
            let groups = LAAWorkSessionOrder.sections(filtered)
            var rows = groups.active + groups.pinned + groups.recent
            let byID = Dictionary(filtered.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let projectsByID = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let projectRank = Dictionary(projects.enumerated().map { ($0.element.id, $0.offset) },
                                         uniquingKeysWith: { first, _ in first })

            var groupProjectIDBySessionID: [String: String] = [:]
            groupProjectIDBySessionID.reserveCapacity(filtered.count)
            for row in filtered {
                var current = row
                var seen = Set<String>()
                while let parent = current.parentId, seen.insert(parent).inserted, let found = byID[parent] {
                    current = found
                }
                if let rawID = current.projectId ?? row.projectId, projectsByID[rawID] != nil {
                    groupProjectIDBySessionID[row.id] = rawID
                }
            }

            if projectOrder {
                // Keep Active -> Pinned -> Recent and parent-child adjacency
                // inside each project bucket; order known projects by their
                // list position and collect unknown/missing projects into one
                // trailing "No Project" group so the header never duplicates.
                var buckets: [Int: [LAAWorkSession]] = [:]
                var ungrouped: [LAAWorkSession] = []
                for row in rows {
                    if let pid = groupProjectIDBySessionID[row.id], let rank = projectRank[pid] {
                        buckets[rank, default: []].append(row)
                    } else {
                        ungrouped.append(row)
                    }
                }
                var grouped: [LAAWorkSession] = []
                grouped.reserveCapacity(rows.count)
                for rank in buckets.keys.sorted() {
                    grouped.append(contentsOf: buckets[rank] ?? [])
                }
                grouped.append(contentsOf: ungrouped)
                rows = grouped
            }

            // A link can open the pane before its list page arrives. Only issue
            // a scroll when this render actually includes the destination.
            let reveal = revealID.flatMap { id -> Reveal? in
                guard let target = byID[id] else { return nil }
                var ancestors = Set<String>()
                if !searching {
                    var parent = target.parentId
                    while let key = parent, key != id, let row = byID[key], ancestors.insert(key).inserted {
                        parent = row.parentId
                    }
                }
                return Reveal(id: id, ancestors: ancestors)
            }
            let visibleExpansion = reveal.map { expanded.union($0.ancestors) } ?? expanded
            let ordered = searching ? rows : LAAWorkSessionOrder.visible(rows, expanded: visibleExpansion)
            let orderedByID = Dictionary(ordered.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var depthsByID: [String: Int] = [:]
            depthsByID.reserveCapacity(ordered.count)
            var projectBySessionID: [String: LAAWorkProject] = [:]
            for row in ordered {
                var parent = row.parentId
                var depth = 0
                var seen = Set([row.id])
                while let id = parent, seen.insert(id).inserted, let found = orderedByID[id], depth < 4 {
                    depth += 1
                    parent = found.parentId
                }
                depthsByID[row.id] = depth
                if let pid = row.projectId, let project = projectsByID[pid] {
                    projectBySessionID[row.id] = project
                }
            }

            return SessionIndex(
                reveal: reveal,
                ordered: ordered,
                childrenByID: LAAWorkSessionOrder.descendants(filtered),
                depthsByID: depthsByID,
                projectsByID: projectsByID,
                projectBySessionID: projectBySessionID,
                groupProjectIDBySessionID: groupProjectIDBySessionID
            )
        }

        func projectHeader(at index: Int, projectsByID: [String: LAAWorkProject]) -> (show: Bool, project: LAAWorkProject?) {
            guard ordered.indices.contains(index) else { return (false, nil) }
            let currentID = groupProjectIDBySessionID[ordered[index].id]
            let previousID = index > 0 ? groupProjectIDBySessionID[ordered[index - 1].id] : nil
            guard index == 0 || currentID != previousID else { return (false, nil) }
            return (true, currentID.flatMap { projectsByID[$0] })
        }
    }

    #if targetEnvironment(macCatalyst)
    /// Keep one index per list across pane, focus and modal changes. Rows are
    /// part of the key, not just their IDs: the index holds their displayed values.
    final class SessionIndexCache {
        private struct Key: Equatable {
            let sessions: [LAAWorkSession]
            let projects: [LAAWorkProject]
            let search: String
            let projectOrder: Bool
            let expanded: Set<String>
            let revealID: String?
        }

        private var last: (key: Key, index: SessionIndex)?
        private(set) var buildCount = 0

        func index(
            sessions: [LAAWorkSession],
            projects: [LAAWorkProject],
            search: String,
            projectOrder: Bool,
            expanded: Set<String>,
            revealID: String? = nil
        ) -> SessionIndex {
            let next = Key(sessions: sessions, projects: projects, search: search,
                           projectOrder: projectOrder, expanded: expanded, revealID: revealID)
            if let last, last.key == next { return last.index }
            let built = SessionIndex.build(sessions: sessions, projects: projects, search: search,
                                           projectOrder: projectOrder, expanded: expanded, revealID: revealID)
            last = (next, built)
            buildCount += 1
            return built
        }
    }
    #endif

    static func next(current: Int?, count: Int, delta: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let current else { return delta < 0 ? count - 1 : 0 }
        return min(max(current + delta, 0), count - 1)
    }

    static func matches(_ text: String, query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || text.localizedCaseInsensitiveContains(query)
    }

    /// On Mac Catalyst an unfocused visible window reports `.inactive`, so
    /// periodic polling continues there while pausing when `.background` or
    /// when every Mac window is hidden, miniaturized, or fully occluded.
    static func shouldPoll(scenePhase: ScenePhase, isOnScreen: Bool = true) -> Bool {
        LAAAppActivityState.shouldPoll(scenePhase: scenePhase, isOnScreen: isOnScreen, desktop: true)
    }

    static func sessionsCacheTarget(archived: Bool) -> String {
        archived ? "archived" : "list"
    }

    static func matchingSession(for target: String, in sessions: [LAAWorkSession]) -> LAAWorkSession? {
        sessions.first(where: { $0.id == target }) ?? sessions.first(where: { $0.delegateSessionId == target })
    }

    /// Shows the loading state only on initial load, empty-list refreshes,
    /// error recovery, or explicit user retries. Steady-state 5 s background
    /// polls stay silent so unchanged `304 Not Modified` responses do not flip
    /// `@State loading` and rebuild the Mac Work tree twice every five seconds.
    static func showsVisibleLoading(
        hasLoaded: Bool,
        hasItems: Bool,
        hasFailure: Bool,
        userInitiated: Bool
    ) -> Bool {
        !hasLoaded || !hasItems || hasFailure || userInitiated
    }

    /// Precomputes `LAAWorkProjectActivity` for every project in a single O(S)
    /// pass via an ID lookup dictionary, matching `LAAWorkProjectActivity.of(_:sessions:)`
    /// without O(P * S^2) ancestor rescans inside `ForEach`.
    static func projectActivities(sessions: [LAAWorkSession]) -> [String: LAAWorkProjectActivity] {
        guard !sessions.isEmpty else { return [:] }
        let byID = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var waitingByProject: [String: Int] = [:]
        var runningByProject: [String: Int] = [:]
        for row in sessions where !row.isArchived {
            var current = row
            var seen = Set<String>()
            while let parent = current.parentId, seen.insert(parent).inserted, let found = byID[parent] {
                current = found
            }
            guard let projectID = current.projectId ?? row.projectId else { continue }
            if row.needsDecision {
                waitingByProject[projectID, default: 0] += 1
            }
            if row.phase == "running" || row.phase == "created" {
                runningByProject[projectID, default: 0] += 1
            }
        }
        var result: [String: LAAWorkProjectActivity] = [:]
        let projectIDs = Set(waitingByProject.keys).union(runningByProject.keys)
        result.reserveCapacity(projectIDs.count)
        for projectID in projectIDs {
            if let waiting = waitingByProject[projectID], waiting > 0 {
                result[projectID] = .decision(waiting)
            } else if let running = runningByProject[projectID], running > 0 {
                result[projectID] = .running(running)
            }
        }
        return result
    }

    /// Returns the first session to auto-open when every pane is empty, while
    /// preserving an explicit Escape or Close Session across later 5 s polls.
    static func autoSelectSessionID(
        allPanesEmpty: Bool,
        userCleared: Bool,
        firstSessionID: String?
    ) -> String? {
        guard allPanesEmpty, !userCleared else { return nil }
        return firstSessionID
    }

    /// Layered Mac Escape handling for Work › Sessions and Work › Projects:
    /// clear/exit an active or non-empty search first, else clear the open
    /// detail selection, else return `.none` so SwiftUI passes Escape through.
    enum EscapeAction: Equatable {
        case clearSearch
        case clearSelection
        case none
    }

    static func escapeAction(searchFocused: Bool, query: String, hasSelection: Bool) -> EscapeAction {
        if searchFocused || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .clearSearch
        }
        return hasSelection ? .clearSelection : .none
    }

    /// Resolves the row to highlight/open when handing keyboard focus from a
    /// desktop search field down into the list via `↓` or `Return`.
    static func searchHandoffTarget(current: String?, orderedIDs: [String]) -> String? {
        if let current, orderedIDs.contains(current) { return current }
        return orderedIDs.first
    }

    static func sessionsMacCommands(
        paired: Bool,
        loading: Bool,
        modalPresented: Bool = false,
        create: @escaping () -> Void,
        focusSearch: @escaping () -> Void,
        reload: @escaping () -> Void
    ) -> LAAMacSectionCommands {
        LAAMacSectionCommands(
            newTitle: "New Session",
            canCreate: paired && !modalPresented,
            create: create,
            canSearch: !modalPresented,
            focusSearch: focusSearch,
            canReload: paired && !loading && !modalPresented,
            reload: reload
        )
    }

    static func projectsMacCommands(
        paired: Bool,
        loading: Bool,
        modalPresented: Bool = false,
        create: @escaping () -> Void,
        focusSearch: @escaping () -> Void,
        reload: @escaping () -> Void
    ) -> LAAMacSectionCommands {
        LAAMacSectionCommands(
            newTitle: "New Project",
            canCreate: paired && !modalPresented,
            create: create,
            canSearch: !modalPresented,
            focusSearch: focusSearch,
            canReload: paired && !loading && !modalPresented,
            reload: reload
        )
    }

    /// Keep the scope and its rows together. A link can resolve before the
    /// polling task mounts, or switch it to a different archive scope.
    struct ProjectSnapshot {
        private(set) var archived: Bool?
        var rows: [LAAWorkProject] = []
        var hasLoaded = false

        mutating func restoreIfNeeded(archived: Bool, cache: () -> [LAAWorkProject]?) {
            guard self.archived != archived else { return }
            let cached = cache()
            self.archived = archived
            rows = cached ?? []
            hasLoaded = cached != nil
        }

        mutating func open(_ project: LAAWorkProject, cache: () -> [LAAWorkProject]?) {
            restoreIfNeeded(archived: project.isArchived, cache: cache)
            if let index = rows.firstIndex(where: { $0.id == project.id }) {
                rows[index] = project
            } else {
                rows.insert(project, at: 0)
            }
            // A detail plus cached rows is not the list described by its ETag.
            hasLoaded = false
        }
    }

    /// Reconciles desktop list selection after cache restore or live poll:
    /// keeps a valid selection, preserves an explicit Escape (`userCleared`),
    /// and falls back to the first item on initial load or when the selected
    /// item leaves the list.
    static func reconciledSelection(
        current: String?,
        availableIDs: [String],
        userCleared: Bool
    ) -> String? {
        if let current, availableIDs.contains(current) {
            return current
        }
        if current == nil && userCleared {
            return nil
        }
        return availableIDs.first
    }
}

/// Keeps pointer hover state local to each row so moving the cursor across a
/// desktop list does not recompute the parent list's ordering and grouping.
private struct LAAWorkDesktopRowBackground: ViewModifier {
    let selected: Bool
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .background { LAAListRowChrome(selected: selected, hovered: hovered) }
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
    }
}

/// Work › Sessions on the Mac. The list stays put; the selected session opens
/// in the detail column and keeps its own live observation.
struct LAAWorkDesktopSessionsView: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaWindowOnScreen) private var windowOnScreen
    @Environment(\.laaMacModalPresented) private var parentModalPresented
    @ObservedObject var drafts: ComposerDraftStore
    @ObservedObject private var sessionCache = LAAWorkSessionCache.shared
    @ObservedObject private var linkRequest = LAAWorkLinkRequest.shared
    let refreshID: Int
    var createID = 0
    var onCreateConsumed: () -> Void = {}
    @State private var sessions: [LAAWorkSession] = []
    @State private var projects: [LAAWorkProject] = []
    @State private var options: LAAWorkSessionOptions?
    @State private var search = ""
    @State private var showArchived = false
    @State private var loadedArchived: Bool?
    @State private var archivedTotalCount: Int?
    @State private var recentArchived: [LAAWorkSession] = []
    @State private var showRecentArchived = false
    @State private var loadingRecentArchived = false
    #if targetEnvironment(macCatalyst)
    /// The panes beside the list, saved per window so a relaunch returns to
    /// the same arrangement. The highlighted row is the focused pane's.
    @SceneStorage("laa.work.sessionPanes") private var storedPanes = ""
    @State private var panes = LAAWorkPaneLayout()
    @State private var panesRestored = false
    /// Every session a successful read has listed, active or archived: a pane
    /// keeps what it shows while that session still exists somewhere.
    @State private var knownIDs = Set<String>()
    @State private var sessionIndexCache = LAAWorkDesktopList.SessionIndexCache()
    private var selectedID: String? { panes.focused?.sessionID }
    #else
    @State private var selectedID: String?
    #endif
    @State private var scrollTargetID: String?
    @State private var reviewFocusID: String?
    #if DEBUG
    @State private var appliedFixtureReviewFocus = false
    #endif
    @State private var userClearedSelection = false
    @State private var failure: String?
    @State private var engineDown = false
    @State private var loading = false
    @State private var hasLoaded = false
    @State private var showLauncher = false
    @State private var reloadID = 0
    @State private var expanded = Set<String>()
    @State private var projectOrder = false
    @State private var editingProject: LAAWorkProject?
    @State private var archivePrompt: LAAWorkArchivePrompt?
    @State private var paneModalPresented = false
    @FocusState private var searchFocused: Bool
    @FocusState private var listFocused: Bool

    private var localModalPresented: Bool {
        showLauncher || editingProject != nil || archivePrompt != nil || paneModalPresented
    }

    private var effectiveModalPresented: Bool {
        parentModalPresented || localModalPresented
    }

    private var searching: Bool { !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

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

    private var sessionIndex: LAAWorkDesktopList.SessionIndex {
        #if targetEnvironment(macCatalyst)
        sessionIndexCache.index(
            sessions: displayedSessions, projects: projects, search: search,
            projectOrder: projectOrder, expanded: expanded,
            revealID: scrollTargetID == selectedID ? scrollTargetID : nil
        )
        #else
        LAAWorkDesktopList.SessionIndex.build(
            sessions: displayedSessions,
            projects: projects,
            search: search,
            projectOrder: projectOrder,
            expanded: expanded,
            revealID: scrollTargetID == selectedID ? scrollTargetID : nil
        )
        #endif
    }

    private var allKnownSessions: [LAAWorkSession] {
        guard !recentArchived.isEmpty else { return displayedSessions }
        let existing = Set(displayedSessions.map(\.id))
        return displayedSessions + recentArchived.filter { !existing.contains($0.id) }
    }

    private var selected: LAAWorkSession? { allKnownSessions.first { $0.id == selectedID } }

    /// Opens a session where the list's selection goes: the focused pane on
    /// the Mac, the one detail column otherwise. Nil empties it.
    private func select(_ id: String?) {
        if scrollTargetID != nil { scrollTargetID = nil }
        if reviewFocusID != nil { reviewFocusID = nil }
        userClearedSelection = (id == nil)
        #if targetEnvironment(macCatalyst)
        if let id { panes.open(id) } else { panes.clear() }
        #else
        selectedID = id
        #endif
    }

    var body: some View {
        let index = self.sessionIndex
        let ordered = index.ordered
        let projectsByID = index.projectsByID
        LAAMacListDetail {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    HStack(spacing: LAASpace.s8) {
                        LAASearchField(placeholder: "Search", text: $search,
                                       identifier: "work.sessions.desktop.search", focus: $searchFocused)
                            .accessibilityIdentifier("work.sessions.search")
                            .onSubmit { handoffSearchToList(ordered) }
                            .onKeyPress(.downArrow) {
                                handoffSearchToList(ordered)
                                return .handled
                            }
                        LAAChromeIconMenu(icon: .more, label: "List View", identifier: "work.sessions.menu") {
                            Button { projectOrder = false } label: { Text(verbatim: "Recent First") }
                            Button { projectOrder = true } label: { Text(verbatim: "By Project") }
                            Button { scrollTargetID = nil; showArchived.toggle() } label: {
                                Text(verbatim: showArchived ? "Recent" : LAACopy.WorkTab.archivedMenuLabel(archivedTotalCount))
                            }
                        }
                    }
                    // Only running Sessions are 実行中; the rest wait (BUS-508).
                    if !showArchived && (hasLoaded || showsReviewerFixture) {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .center, spacing: LAASpace.s8) {
                                LAAWorkSessionTallyLine(tally: LAAWorkSessionTally(sessions: displayedSessions), compact: true)
                                Spacer(minLength: LAASpace.s8)
                                LAAWorkReviewer(
                                    tally: LAAWorkReviewerTally(sessions: displayedSessions),
                                    sessions: displayedSessions,
                                    onOpenSession: { sessionID in
                                        openResolvedSession(sessionID, archived: false, focusReviewer: true)
                                    },
                                    compact: true, inline: true
                                )
                            }
                            VStack(alignment: .leading, spacing: LAASpace.s4) {
                                LAAWorkSessionTallyLine(tally: LAAWorkSessionTally(sessions: displayedSessions), compact: true)
                                LAAWorkReviewer(
                                    tally: LAAWorkReviewerTally(sessions: displayedSessions),
                                    sessions: displayedSessions,
                                    onOpenSession: { sessionID in
                                        openResolvedSession(sessionID, archived: false, focusReviewer: true)
                                    },
                                    compact: true
                                )
                            }
                        }
                    } else if showArchived && hasLoaded,
                              let total = LAAWorkRecentArchive.resolvedTotal(reported: archivedTotalCount, loadedCount: sessions.count) {
                        HStack(spacing: LAASpace.s8) {
                            Text(verbatim: LAACopy.WorkTab.archived)
                                .laaTextStyle(.secondary).fontWeight(.medium).foregroundStyle(LAAColor.text)
                            Text(verbatim: total.formatted())
                                .laaTextStyle(.secondary).monospacedDigit().foregroundStyle(LAAColor.secondaryText)
                                .accessibilityIdentifier("work.sessions.archivedTotal")
                        }
                    }
                    if let failure, !showsReviewerFixture {
                        LAAWorkFailure(text: failure) { Task { await load(userInitiated: true) } }
                    }
                    if engineDown && failure == nil { LAAWorkEngineDownLine() }
                    if loading && !hasLoaded && displayedSessions.isEmpty { LAALoadingDots() }
                    LAAWorkDotsStrip(
                        isVisible: LAAWorkDesktopList.shouldPoll(scenePhase: scenePhase, isOnScreen: windowOnScreen),
                        refreshToken: refreshID &+ reloadID,
                        showTopRule: true
                    ) { sessionID in
                        openResolvedSession(sessionID, archived: false)
                    }
                    LAAWorkBuildEnvStrip(
                        isVisible: LAAWorkDesktopList.shouldPoll(scenePhase: scenePhase, isOnScreen: windowOnScreen),
                        refreshToken: refreshID &+ reloadID,
                        showTopRule: true
                    )
                }
                .padding(.horizontal, LAASpacing.x3)
                .padding(.vertical, LAASpace.s8)
                Rectangle().fill(LAAColor.separator).frame(height: 1)
                ScrollViewReader { scrollProxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(ordered.enumerated()), id: \.element.id) { rowOffset, session in
                                if projectOrder {
                                    let header = index.projectHeader(at: rowOffset, projectsByID: projectsByID)
                                    if header.show {
                                        let project = header.project
                                        Text(verbatim: project?.name ?? "No Project")
                                            .laaTextStyle(.section).foregroundStyle(LAAColor.secondaryText)
                                            .padding(LAASpace.s12).frame(maxWidth: .infinity, alignment: .leading)
                                            .contextMenu {
                                                if let project {
                                                    Button(String("Edit")) { editingProject = project }
                                                    Button(String("Archive")) {
                                                        archivePrompt = .project(project) {
                                                            Task {
                                                                do { try await LAAWorkHTTP.setProjectArchived(project, archived: true, bridge: bridge) }
                                                                catch { archivePrompt = .refused(error) }
                                                                reloadID += 1
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                    }
                                }
                                sessionRow(
                                    session,
                                    children: index.childrenByID[session.id] ?? [],
                                    depth: index.depthsByID[session.id] ?? 0,
                                    projectName: index.projectBySessionID[session.id]?.name
                                )
                                .id(session.id)
                            }
                            if ordered.isEmpty && !loading && failure == nil {
                                Text(verbatim: showArchived ? LAACopy.macNoArchivedSessions : LAACopy.macNoSessions)
                                    .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                                    .padding(LAASpacing.x4)
                            }
                            if !showArchived && !searching,
                               let totalArchived = LAAWorkRecentArchive.resolvedTotal(reported: archivedTotalCount, loadedCount: recentArchived.count),
                               totalArchived > 0 {
                                desktopRecentArchivedDisclosure(total: totalArchived, projectsByID: projectsByID)
                            }
                        }
                    }
                    .onChange(of: index.reveal, initial: true) { _, reveal in
                        guard let reveal else { return }
                        if !reveal.ancestors.isSubset(of: expanded) { expanded.formUnion(reveal.ancestors) }
                        scrollProxy.scrollTo(reveal.id)
                        scrollTargetID = nil
                    }
                    .onChange(of: search) { _, query in
                        if !query.isEmpty && scrollTargetID != nil { scrollTargetID = nil }
                    }
                }
            }
            .background(LAAColor.background)
            .focusable()
            .focusEffectDisabled()
            .focused($listFocused)
            .onAppear { listFocused = true }
            .onKeyPress(.upArrow) { move(-1, in: ordered); return .handled }
            .onKeyPress(.downArrow) {
                if searchFocused { handoffSearchToList(ordered) } else { move(1, in: ordered) }
                return .handled
            }
            .onKeyPress(.return) {
                if selectedID == nil, let first = ordered.first?.id {
                    select(first)
                    scrollTargetID = first
                }
                return .handled
            }
            .laaMacSectionCommands(LAAWorkDesktopList.sessionsMacCommands(
                paired: bridge.status == .paired,
                loading: loading,
                modalPresented: effectiveModalPresented,
                create: { showLauncher = true },
                focusSearch: { searchFocused = true },
                reload: { reloadID += 1 }
            ))
        } detail: {
            #if targetEnvironment(macCatalyst)
            LAAWorkPaneArea(layout: $panes, sessions: allKnownSessions, projects: projects, options: options, drafts: drafts,
                            canCreate: bridge.status == .paired, onNewSession: { showLauncher = true },
                            onModalPresentedChange: { paneModalPresented = $0 },
                            reviewFocusID: reviewFocusID)
                .environment(\.laaMacModalPresented, effectiveModalPresented)
            #else
            if let selected {
                NavigationStack {
                    LAAWorkSessionDetail(id: selected.id, projects: projects, workspaces: [], drafts: drafts,
                                         seed: selected, initialChildren: allKnownSessions.filter { $0.parentId == selected.id },
                                         cacheDeviceID: bridge.deviceID,
                                         focusReviewer: reviewFocusID == selected.id)
                        .id(selected.id)
                }
            } else {
                LAAMacEmptyDetail(symbol: "rectangle.stack", title: LAACopy.macNoSessionTitle)
            }
            #endif
        }
        .workCancelShortcut(active: escapeAction != .none, modalPresented: effectiveModalPresented) {
            switch escapeAction {
            case .clearSearch: search = ""; searchFocused = false
            case .clearSelection: select(nil)
            case .none: return
            }
            listFocused = true
        }
        .accessibilityIdentifier("work.desktop.sessions")
        .laaWorkArchivePrompt($archivePrompt)
        #if targetEnvironment(macCatalyst)
        .onAppear { ensurePanesRestored() }
        .onChange(of: panes) { oldValue, value in
            storedPanes = value.encoded
            if let scrollTargetID, value.focused?.sessionID != scrollTargetID { self.scrollTargetID = nil }
            let hadSession = oldValue.panes.contains { $0.sessionID != nil }
            let allEmpty = value.panes.allSatisfy { $0.sessionID == nil }
            if !allEmpty {
                if userClearedSelection { userClearedSelection = false }
            } else if hadSession && !sessions.isEmpty {
                if !userClearedSelection { userClearedSelection = true }
            }
        }
        #endif
        #if DEBUG
        .onAppear { applyFixtureReviewFocusIfNeeded() }
        #endif
        .task(id: "\(linkRequest.generation)|\(bridge.revision)") { [generation = linkRequest.generation] in
            await openLinkedSession(generation: generation)
        }
        // Edit is a modal form; opening a session stays in the pane beside the list.
        .sheet(item: $editingProject, onDismiss: { reloadID += 1 }) { project in
            LAAWorkProjectEditor(project: project, canEditInstructions: true, drafts: drafts)
                .environmentObject(bridge)
                .laaSheetSize(.form)
        }
        .onChange(of: createID, initial: true) { _, value in
            guard value > 0 else { return }; showLauncher = true; onCreateConsumed()
        }
        .sheet(isPresented: $showLauncher, onDismiss: { reloadID += 1 }) {
            LAAWorkSessionLauncher(projects: projects, options: options, drafts: drafts) { created in
                showLauncher = false; select(created.id); reloadID += 1
            }
            .environmentObject(bridge)
            .laaSheetSize(.form)
        }
        .task(id: "\(bridge.revision)-\(refreshID)-\(reloadID)-\(showArchived)-\(LAAWorkDesktopList.shouldPoll(scenePhase: scenePhase, isOnScreen: windowOnScreen))") {
            let targetArchived = showArchived
            if loadedArchived != targetArchived {
                let cached = LAAWorkSessionCache.read(
                    [LAAWorkSession].self,
                    store: drafts,
                    device: bridge.deviceID,
                    target: LAAWorkDesktopList.sessionsCacheTarget(archived: targetArchived)
                )
                sessions = cached ?? []
                LAAWorkPrefetcher.shared.prefetch(sessions: sessions, bridge: bridge, drafts: drafts, archived: targetArchived)
                hasLoaded = cached != nil
                loadedArchived = targetArchived
            }
            if projects.isEmpty,
               let cachedProjects = LAAWorkSessionCache.read([LAAWorkProject].self, store: drafts, device: bridge.deviceID, target: "projects:list") {
                projects = cachedProjects
            }
            if archivedTotalCount == nil {
                archivedTotalCount = LAAWorkSessionCache.read(Int.self, store: drafts, device: bridge.deviceID, target: LAAWorkRecentArchive.countCacheTarget)
            }
            if recentArchived.isEmpty,
               let cachedRecent = LAAWorkSessionCache.read([LAAWorkSession].self, store: drafts, device: bridge.deviceID, target: LAAWorkRecentArchive.cacheTarget) {
                recentArchived = LAAWorkRecentArchive.bounded(cachedRecent)
            }
            #if DEBUG
            applyFixtureReviewFocusIfNeeded()
            #endif
            guard LAAWorkDesktopList.shouldPoll(scenePhase: scenePhase, isOnScreen: windowOnScreen) else { return }
            await load()
            #if DEBUG
            applyFixtureReviewFocusIfNeeded()
            #endif
            // The phone's list re-reads every five seconds. Without the same
            // here a row kept its old state, model and time for as long as
            // the window stayed open.
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                await load()
            }
        }
    }

    private func desktopRecentArchivedDisclosure(total: Int, projectsByID: [String: LAAWorkProject]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
            Button {
                let willExpand = !showRecentArchived
                withAnimation(LAAGlassMotion.event(.bar)) { showRecentArchived = willExpand }
                if willExpand { Task { await loadRecentArchived() } }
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
                .padding(.horizontal, LAASpacing.x3)
                .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumTouchTarget, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(Text(verbatim: showRecentArchived ? LAACopy.WorkProject.expandedValue : LAACopy.WorkProject.collapsedValue))
            .accessibilityHint(Text(verbatim: showRecentArchived ? LAACopy.WorkProject.collapseHint : LAACopy.WorkProject.expandHint))
            .accessibilityIdentifier("work.sessions.archivedDisclosure")

            if showRecentArchived {
                if loadingRecentArchived && recentArchived.isEmpty {
                    LAALoadingDots().padding(LAASpacing.x3)
                } else if !recentArchived.isEmpty {
                    ForEach(recentArchived) { session in
                        sessionRow(
                            session,
                            children: [],
                            depth: 0,
                            projectName: session.projectId.flatMap { projectsByID[$0]?.name }
                        )
                        .id("archived-\(session.id)")
                    }
                } else {
                    Text(verbatim: LAACopy.macNoArchivedSessions)
                        .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                        .padding(LAASpacing.x3)
                }
            }
        }
    }

    private func sessionRow(_ session: LAAWorkSession, children: [LAAWorkSession], depth: Int, projectName: String?) -> some View {
        let open = searching || expanded.contains(session.id)
        return HStack(spacing: 0) {
            sessionButton(session, open: open, children: children, depth: depth, projectName: projectName)
            if !children.isEmpty && !searching {
                LAAWorkChildDisclosure(id: session.id, count: children.count, open: open) {
                    expanded.formSymmetricDifference([session.id])
                }
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
            }
        }
    }

    private func sessionButton(_ session: LAAWorkSession, open: Bool, children: [LAAWorkSession], depth: Int, projectName: String?) -> some View {
        Button {
            select(session.id)
        } label: {
            LAAWorkSessionRow(session: session, projectName: projectName, options: options,
                              childNeedsDecision: !open && children.contains(where: \.needsDecision),
                              lastMessage: sessionCache.lastMessage(device: bridge.deviceID, sessionID: session.id)?.snippet,
                              pane: paneBadge(session.id))
                .padding(.leading, CGFloat(depth) * 16)
                .modifier(LAAWorkDesktopRowBackground(selected: selectedID == session.id))
        }
        .buttonStyle(.plain)
        #if targetEnvironment(macCatalyst)
        // A row dragged onto a pane opens there; onto a pane's edge, beside it.
        .onDrag { LAAWorkPaneDrag.provider(.session(session.id)) } preview: {
            LAAWorkPaneDragPreview(title: session.name,
                                   model: session.observed ?? session.requested,
                                   harness: LAAHarness.sessionHarness(for: session))
        }
        #endif
        .contextMenu {
            #if targetEnvironment(macCatalyst)
            if panes.pane(showing: session.id) == nil {
                Button { _ = panes.split(edge: .trailing, sessionID: session.id) } label: {
                    Label { Text(verbatim: LAACopy.paneOpenRight) } icon: { Image(systemName: "rectangle.split.2x1") }
                }
                .disabled(!panes.canSplit)
                Button { _ = panes.split(edge: .bottom, sessionID: session.id) } label: {
                    Label { Text(verbatim: LAACopy.paneOpenBelow) } icon: { Image(systemName: "rectangle.split.1x2") }
                }
                .disabled(!panes.canSplit)
                Divider()
            }
            #endif
            Button { Task { await update(session, favorite: !session.isFavorite) } } label: {
                Label { Text(verbatim: session.isFavorite ? LAACopy.WorkTab.unpin : LAACopy.WorkTab.pin) } icon: { Image(systemName: "pin") }
            }
            Button {
                if session.isArchived { Task { await update(session, archived: false) } }
                else {
                    let pinnedInTree = LAAWorkArchivePrompt.hasPinnedInTree(session, in: sessions)
                    archivePrompt = .session(session, pinnedInTree: pinnedInTree) {
                        Task { await update(session, archived: true, unpinForArchive: pinnedInTree ? true : nil) }
                    }
                }
            } label: {
                Label { Text(verbatim: session.isArchived ? LAACopy.WorkTab.unarchive : LAACopy.WorkTab.archive) } icon: { Image(systemName: "archivebox") }
            }
            LAAWorkProjectMoveMenu(session: session, projects: projects) { project in
                Task { await move(session, to: project) }
            }
        }
        .accessibilityAddTraits(selectedID == session.id ? .isSelected : [])
        .accessibilityIdentifier("work.session.\(session.id)")
    }

    /// With more than one pane, a row that is on screen carries its pane's
    /// number, the same number the pane's heading shows.
    private func paneBadge(_ id: String) -> LAAWorkPaneBadge.Value? {
        #if targetEnvironment(macCatalyst)
        guard panes.panes.count > 1, let pane = panes.pane(showing: id), let number = panes.number(of: pane.id) else { return nil }
        return .init(number: number, focused: pane.id == panes.focusedID)
        #else
        return nil
        #endif
    }

    private var escapeAction: LAAWorkDesktopList.EscapeAction {
        LAAWorkDesktopList.escapeAction(searchFocused: searchFocused, query: search, hasSelection: selectedID != nil)
    }

    private func handoffSearchToList(_ rows: [LAAWorkSession]) {
        searchFocused = false
        listFocused = true
        if let target = LAAWorkDesktopList.searchHandoffTarget(current: selectedID, orderedIDs: rows.map(\.id)) {
            select(target)
            scrollTargetID = target
        }
    }

    private func move(_ delta: Int, in rows: [LAAWorkSession]) {
        let ids = rows.map(\.id)
        let index = selectedID.flatMap { ids.firstIndex(of: $0) }
        if let next = LAAWorkDesktopList.next(current: index, count: ids.count, delta: delta) {
            let nextID = ids[next]
            select(nextID)
            scrollTargetID = nextID
        }
    }

    private func ensurePanesRestored() {
        #if targetEnvironment(macCatalyst)
        guard !panesRestored else { return }
        panesRestored = true
        panes = LAAWorkPaneLayout.decoded(storedPanes)
        #if DEBUG
        // `-laa-work-panes S2,S3:v,S5` opens those sessions side by side
        // (`:v` stacks a pane under the previous one), for the window
        // shots without driving the mouse.
        if let preset = LAAWorkPanePreset.launched { panes = preset }
        #endif
        #endif
    }

    #if DEBUG
    /// `-laa-work-review-focus <sessionID>`: open that fixture session with
    /// the reviewer sheet focused, for deterministic captures. Runs on appear,
    /// before the poll guard and after each load so a cold Dark-mode launch
    /// never misses the fixture rows.
    private func applyFixtureReviewFocusIfNeeded() {
        guard !appliedFixtureReviewFocus else { return }
        let args = ProcessInfo.processInfo.arguments
        guard let focusIndex = args.firstIndex(of: "-laa-work-review-focus"),
              focusIndex + 1 < args.count else { return }
        let focusID = args[focusIndex + 1]
        guard displayedSessions.contains(where: { $0.id == focusID }) else { return }
        appliedFixtureReviewFocus = true
        openResolvedSession(focusID, archived: false, focusReviewer: true)
    }
    #endif

    @MainActor private func openResolvedSession(_ id: String, archived: Bool, focusReviewer: Bool = false) {
        ensurePanesRestored()
        #if targetEnvironment(macCatalyst)
        knownIDs.insert(id)
        #endif
        if showArchived != archived { showArchived = archived }
        if searching { search = "" }
        select(id)
        reviewFocusID = focusReviewer ? id : nil
        scrollTargetID = id
    }

    @MainActor private func openLinkedSession(generation: UInt64) async {
        let result = await linkRequest.resolveDesktopSessionLink(
            generation: generation, bridge: bridge, sessions: sessions
        ) {
            try await LAAWorkPaging.all(
                bridge, "/v1/sessions", query: [URLQueryItem(name: "scope", value: "all")]
            )
        }
        switch result {
        case .ignored: return
        case .notFound: failure = "リンク先の会話を確認できません。"
        case .unavailable: failure = "リンク先の会話を読み取れません。再接続して確認してください。"
        case .open(let id, let archived):
            let initialFilter = showArchived
            openResolvedSession(id, archived: archived ?? initialFilter)
            // A late metadata response must not move a different pane or
            // undo a manual archive filter change after the link opened.
            guard archived == nil, bridge.status == .paired,
                  let row: LAAWorkSession = try? await bridge.read("/v1/sessions/\(id)"),
                  !Task.isCancelled, linkRequest.generation == generation,
                  selectedID == id, row.id == id, showArchived == initialFilter else { return }
            if row.isArchived != showArchived {
                showArchived = row.isArchived
                scrollTargetID = row.id
            }
        }
    }

    @MainActor private func load(userInitiated: Bool = false) async {
        guard bridge.status == .paired else { return }
        ensurePanesRestored()
        let archived = showArchived
        let sessionsTarget = LAAWorkDesktopList.sessionsCacheTarget(archived: archived)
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
            let sessionTag = sessions.isEmpty ? nil : LAAWorkSessionCache.etag(store: drafts, device: bridge.deviceID, target: sessionsTarget)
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
            switch loadedProjectsResult {
            case .unchanged(let tag):
                if let tag { LAAWorkSessionCache.saveETag(tag, store: drafts, device: bridge.deviceID, target: projectsTarget) }
            case .updated(let loadedProjects, _, let tag):
                if loadedProjects != projects { projects = loadedProjects }
                LAAWorkSessionCache.save(loadedProjects, store: drafts, device: bridge.deviceID, target: projectsTarget)
                LAAWorkSessionCache.saveETag(tag, store: drafts, device: bridge.deviceID, target: projectsTarget)
            }
            switch read {
            case .unchanged(let tag):
                if let tag { LAAWorkSessionCache.saveETag(tag, store: drafts, device: bridge.deviceID, target: sessionsTarget) }
                if !hasLoaded { hasLoaded = true }
                if loadedArchived != archived { loadedArchived = archived }
            case .updated(let loaded, let down, let tag, let total, let archivedTotal, _):
                if engineDown != down { engineDown = down }
                let nextSessions = LAAWorkSessionListFilter.filter(loaded, archived: archived)
                if nextSessions != sessions { sessions = nextSessions }
                if let reportedArchived = archived ? (total ?? archivedTotal) : archivedTotal {
                    if archivedTotalCount != reportedArchived { archivedTotalCount = reportedArchived }
                    LAAWorkSessionCache.save(reportedArchived, store: drafts, device: bridge.deviceID, target: LAAWorkRecentArchive.countCacheTarget)
                }
                if !hasLoaded { hasLoaded = true }
                if loadedArchived != archived { loadedArchived = archived }
                LAAWorkSessionCache.save(nextSessions, store: drafts, device: bridge.deviceID, target: sessionsTarget)
                LAAWorkSessionCache.saveETag(tag, store: drafts, device: bridge.deviceID, target: sessionsTarget)
                LAAPerfSignpost.shared.attach(bridge: bridge)
                LAAWorkPrefetcher.shared.prefetch(sessions: nextSessions, bridge: bridge, drafts: drafts, archived: archived)
            }
            if failure != nil { failure = nil }
            if !archived && showRecentArchived {
                await loadRecentArchived()
            }
            #if targetEnvironment(macCatalyst)
            let sessionIDs = Set(allKnownSessions.map(\.id))
            if !sessionIDs.isSubset(of: knownIDs) { knownIDs.formUnion(sessionIDs) }
            // A saved pane from another Bridge, or a session that is gone,
            // empties rather than showing a failure. Archived sessions the
            // owner opened stay: they were listed.
            if !archived,
               panes.panes.contains(where: { pane in pane.sessionID.map { !knownIDs.contains($0) } ?? false }) {
                panes.forget(sessionsNotIn: knownIDs)
            }
            // As the one detail column did: an area with nothing open shows
            // the first session rather than an empty page, unless the owner
            // explicitly cleared it via Escape or Close Session.
            if let first = LAAWorkDesktopList.autoSelectSessionID(
                allPanesEmpty: panes.panes.allSatisfy({ $0.sessionID == nil }),
                userCleared: userClearedSelection,
                firstSessionID: sessions.first?.id
            ) {
                panes.open(first)
            }
            #else
            let nextSelection = LAAWorkDesktopList.reconciledSelection(
                current: selectedID,
                availableIDs: sessions.map(\.id),
                userCleared: userClearedSelection
            )
            if selectedID != nextSelection { selectedID = nextSelection }
            #endif
        } catch is CancellationError {
            return
        } catch let error as LAABridgeError {
            guard showArchived == archived else { return }
            if !hasLoaded { hasLoaded = true }
            failure = error.japaneseText
        } catch {
            guard showArchived == archived else { return }
            if !hasLoaded { hasLoaded = true }
            failure = LAACopy.macSessionsUnreadable
        }
        if options == nil { options = try? await LAAWorkOptionsStore.read(bridge) }
    }

    @MainActor private func loadRecentArchived() async {
        guard bridge.status == .paired else { return }
        let target = LAAWorkRecentArchive.cacheTarget
        if recentArchived.isEmpty,
           let cached = LAAWorkSessionCache.read([LAAWorkSession].self, store: drafts, device: bridge.deviceID, target: target),
           !cached.isEmpty {
            recentArchived = LAAWorkRecentArchive.bounded(cached)
        }
        let tag = recentArchived.isEmpty ? nil : LAAWorkSessionCache.etag(store: drafts, device: bridge.deviceID, target: target)
        loadingRecentArchived = true
        defer { loadingRecentArchived = false }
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
                #if targetEnvironment(macCatalyst)
                knownIDs.formUnion(bounded.map(\.id))
                #endif
                LAAWorkSessionCache.save(bounded, store: drafts, device: bridge.deviceID, target: target)
                LAAWorkSessionCache.saveETag(newTag, store: drafts, device: bridge.deviceID, target: target)
                if let count = total ?? archivedTotal {
                    if archivedTotalCount != count { archivedTotalCount = count }
                    LAAWorkSessionCache.save(count, store: drafts, device: bridge.deviceID, target: LAAWorkRecentArchive.countCacheTarget)
                }
            }
        } catch {
            // Keep cached recent archived rows intact on transient errors.
        }
    }

    /// Moves the Session (and its children, on the Bridge) to another project.
    @MainActor private func move(_ session: LAAWorkSession, to project: LAAWorkProject) async {
        do {
            let updated = try await LAAWorkSessionProjects.move(session, to: project, bridge: bridge)
            if let index = sessions.firstIndex(where: { $0.id == updated.id }) { sessions[index] = updated }
            failure = nil
            reloadID += 1
        } catch {
            failure = LAAWorkSessionProjects.failure(error)
        }
    }

    @MainActor private func update(_ session: LAAWorkSession, favorite: Bool? = nil, archived: Bool? = nil, unpinForArchive: Bool? = nil) async {
        struct Change: Encodable { let favorite: Bool?; let archived: Bool?; let unpinForArchive: Bool? }
        guard let body = try? JSONEncoder().encode(Change(favorite: favorite, archived: archived, unpinForArchive: unpinForArchive)) else { return }
        do {
            let updated: LAAWorkSession = try await LAAWorkHTTP.write(bridge, path: "/v1/sessions/\(session.id)", body: body,
                                                                     key: LAABridgeIdempotencyKey(), method: "PATCH")
            if updated.isArchived != showArchived { sessions.removeAll { $0.id == updated.id } }
            else if let index = sessions.firstIndex(where: { $0.id == updated.id }) { sessions[index] = updated }
            if !updated.isArchived {
                recentArchived.removeAll { $0.id == updated.id }
            }
            failure = nil
            // Archiving takes the children along.
            if archived != nil {
                reloadID += 1
                if showRecentArchived { await loadRecentArchived() }
            }
        } catch let error as LAABridgeHTTPError {
            if archived == true, unpinForArchive != true, LAAWorkArchivePrompt.isPinnedRefusal(error) {
                archivePrompt = .pinnedRetry(session) {
                    Task { await update(session, archived: true, unpinForArchive: true) }
                }
                return
            }
            // A refused archive changes nothing; say why in full.
            if archived == true { archivePrompt = .refused(error); return }
            failure = LAAWorkHTTP.message(error)
        } catch {
            if archived == true { archivePrompt = .refused(error); return }
            failure = "変更を保存できません。"
        }
    }
}

/// Work › Projects on the Mac.
struct LAAWorkDesktopProjectsView: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaWindowOnScreen) private var windowOnScreen
    @Environment(\.laaMacModalPresented) private var parentModalPresented
    @ObservedObject var drafts: ComposerDraftStore
    let refreshID: Int
    @Binding var linkedProject: String?
    var createID = 0
    var onCreateConsumed: () -> Void = {}

    init(drafts: ComposerDraftStore, refreshID: Int, linkedProject: Binding<String?> = .constant(nil),
         createID: Int = 0, onCreateConsumed: @escaping () -> Void = {}) {
        self.drafts = drafts; self.refreshID = refreshID
        _linkedProject = linkedProject
        self.createID = createID; self.onCreateConsumed = onCreateConsumed
    }

    @State private var snapshot = LAAWorkDesktopList.ProjectSnapshot()
    private var projects: [LAAWorkProject] { snapshot.rows }
    /// Only for the rows' marks of work running or waiting for the owner.
    @State private var sessions: [LAAWorkSession] = []
    @State private var search = ""
    @State private var selectedID: String?
    @State private var scrollTargetID: String?
    @State private var userClearedSelection = false
    @State private var failure: String?
    @State private var loading = false
    @State private var showNew = false
    @State private var reloadID = 0
    @State private var showArchived = false
    @State private var archivePrompt: LAAWorkArchivePrompt?
    /// The meters' ends rest at 0 until the list first shows rows, then slide
    /// to their values once ("メーターが着く"); scrolling and re-reads do not replay it.
    @State private var metersArrived = false
    @FocusState private var searchFocused: Bool
    @FocusState private var listFocused: Bool

    private var effectiveModalPresented: Bool {
        parentModalPresented || showNew || archivePrompt != nil
    }

    private var visible: [LAAWorkProject] {
        projects.filter { LAAWorkRef.matches(search, ref: $0.ref, text: [$0.name]) }
    }
    private var selected: LAAWorkProject? { projects.first { $0.id == selectedID } }

    var body: some View {
        let visible = self.visible
        let activities = showArchived ? [:] : LAAWorkDesktopList.projectActivities(sessions: sessions)
        LAAMacListDetail {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: LAASpacing.x3) {
                    HStack(spacing: LAASpace.s8) {
                        LAASearchField(placeholder: "Search", text: $search,
                                       identifier: "work.projects.desktop.search", focus: $searchFocused)
                            .onSubmit { handoffSearchToList(visible) }
                            .onKeyPress(.downArrow) {
                                handoffSearchToList(visible)
                                return .handled
                            }
                        LAAChromeIconButton(icon: .refresh, label: "Reload Project", identifier: "work.projects.reload") { reloadID += 1 }
                    }
                    if let failure { Text(verbatim: failure).laaTextStyle(.secondary).foregroundStyle(LAAColor.attention) }
                    if loading && projects.isEmpty { LAALoadingDots() }
                }
                .padding(LAASpacing.x3)
                Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
                ScrollViewReader { scrollProxy in
                    ScrollView {
                        LazyVStack(spacing: LAASpace.s8) {
                            ForEach(visible) { project in
                                let isSelected = selectedID == project.id
                                Button {
                                    userClearedSelection = false
                                    selectedID = project.id
                                } label: {
                                    LAAWorkProjectRow(project: project,
                                                      activity: project.isArchived ? .idle : (activities[project.id] ?? .idle),
                                                      selected: isSelected, arrived: metersArrived)
                                        .padding(.horizontal, LAASpace.s8)
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button {
                                        if project.isArchived { Task { await setArchived(project) } }
                                        else { archivePrompt = .project(project) { Task { await setArchived(project) } } }
                                    } label: {
                                        Label { Text(verbatim: project.isArchived ? LAACopy.WorkTab.unarchive : LAACopy.WorkTab.archive) } icon: { Image(systemName: "archivebox") }
                                    }
                                }
                                .accessibilityAddTraits(isSelected ? .isSelected : [])
                                .accessibilityIdentifier("work.project.\(project.id)")
                                .id(project.id)
                            }
                            if visible.isEmpty && (snapshot.hasLoaded || !loading) && failure == nil {
                                Text(verbatim: showArchived ? LAACopy.macNoArchivedProjects : LAACopy.macNoProjects)
                                    .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                                    .padding(LAASpacing.x4)
                            }
                            Button {
                                userClearedSelection = false
                                showArchived.toggle()
                            } label: {
                                HStack(spacing: LAASpace.s8) {
                                    LAAIconImage(showArchived ? .back : .archive, size: LAAIconSize.inline)
                                    Text(verbatim: showArchived ? "Back" : "Archived")
                                }
                                .laaTextStyle(.secondary)
                                .fontWeight(.medium)
                                .foregroundStyle(LAAColor.secondaryText)
                                .frame(minHeight: LAASpacing.minimumTouchTarget)
                                .padding(.horizontal, LAASpace.s16)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(.top, LAASpace.s8)
                            .accessibilityIdentifier("work.projects.archiveToggle")
                        }
                        .padding(.vertical, LAASpace.s8)
                        .onChange(of: visible.isEmpty, initial: true) { _, empty in
                            guard !empty, !metersArrived else { return }
                            Task { @MainActor in metersArrived = true }
                        }
                        .onDisappear { metersArrived = false }
                    }
                    .onChange(of: scrollTargetID) { _, id in
                        guard let id else { return }
                        scrollProxy.scrollTo(id)
                        scrollTargetID = nil
                    }
                }
            }
            .background(LAAColor.background)
            .focusable()
            .focusEffectDisabled()
            .focused($listFocused)
            .onAppear { listFocused = true }
            .onKeyPress(.upArrow) { move(-1, in: visible); return .handled }
            .onKeyPress(.downArrow) {
                if searchFocused { handoffSearchToList(visible) } else { move(1, in: visible) }
                return .handled
            }
            .onKeyPress(.return) {
                if selectedID == nil, let first = visible.first?.id {
                    userClearedSelection = false
                    selectedID = first
                    scrollTargetID = first
                }
                return .handled
            }
            .laaMacSectionCommands(LAAWorkDesktopList.projectsMacCommands(
                paired: bridge.status == .paired,
                loading: loading,
                modalPresented: effectiveModalPresented,
                create: { showNew = true },
                focusSearch: { searchFocused = true },
                reload: { reloadID += 1 }
            ))
        } detail: {
            if let selected {
                NavigationStack {
                    LAAWorkProjectHome(project: selected, drafts: drafts).id(selected.id)
                        .onAppear { LAAWorkSessionProjects.noteOpened(selected.id) }
                }
            } else {
                LAAMacEmptyDetail(symbol: "folder", title: LAACopy.macNoProjectTitle)
            }
        }
        .workCancelShortcut(active: escapeAction != .none, modalPresented: effectiveModalPresented) {
            switch escapeAction {
            case .clearSearch: search = ""; searchFocused = false
            case .clearSelection: userClearedSelection = true; selectedID = nil
            case .none: return
            }
            listFocused = true
        }
        .accessibilityIdentifier("work.desktop.projects")
        .laaWorkArchivePrompt($archivePrompt)
        .onChange(of: createID, initial: true) { _, value in
            guard value > 0 else { return }; showNew = true; onCreateConsumed()
        }
        .sheet(isPresented: $showNew, onDismiss: { reloadID += 1 }) {
            LAAWorkProjectEditor(project: nil, canEditInstructions: true, drafts: drafts)
                .environmentObject(bridge)
                .laaSheetSize(.form)
        }
        .task(id: "\(bridge.revision)-\(linkedProject ?? "")") {
            guard let id = linkedProject, bridge.status == .paired else { return }
            do {
                let project: LAAWorkProject = try await bridge.read("/v1/projects/\(id)")
                guard !Task.isCancelled, linkedProject == id else { return }
                guard project.id == id else { throw LAABridgeError.invalidResponse }
                let switchingScope = snapshot.archived != project.isArchived
                snapshot.open(project) { cachedProjects(archived: project.isArchived) }
                showArchived = project.isArchived
                if switchingScope { restoreSessionsIfNeeded(archived: project.isArchived) }
                search = ""
                userClearedSelection = false
                selectedID = id
                scrollTargetID = id
                linkedProject = nil
                reloadID += 1 // Supersede even a same-scope poll that predates the link.
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, linkedProject == id else { return }
                linkedProject = nil
                failure = (error as? LAABridgeError)?.japaneseText ?? "プロジェクトを開けませんでした。"
            }
        }
        // The phone's interval: the Mac list had no re-read of its own
        // (PROJECT-RULES: both lists are checked).
        .task(id: "\(bridge.revision)-\(refreshID)-\(reloadID)-\(showArchived)-\(LAAWorkDesktopList.shouldPoll(scenePhase: scenePhase, isOnScreen: windowOnScreen))") {
            let targetArchived = showArchived
            if snapshot.archived != targetArchived {
                snapshot.restoreIfNeeded(archived: targetArchived) { cachedProjects(archived: targetArchived) }
                if snapshot.hasLoaded { reconcileProjectSelection() }
                restoreSessionsIfNeeded(archived: targetArchived)
            }
            guard LAAWorkDesktopList.shouldPoll(scenePhase: scenePhase, isOnScreen: windowOnScreen) else { return }
            await load()
            while !Task.isCancelled {
                do { try await Task.sleep(for: LAAWorkProjectHome.interval) } catch { return }
                await load()
            }
        }
    }

    private var escapeAction: LAAWorkDesktopList.EscapeAction {
        LAAWorkDesktopList.escapeAction(searchFocused: searchFocused, query: search, hasSelection: selectedID != nil)
    }

    private func handoffSearchToList(_ rows: [LAAWorkProject]) {
        searchFocused = false
        listFocused = true
        if let target = LAAWorkDesktopList.searchHandoffTarget(current: selectedID, orderedIDs: rows.map(\.id)) {
            userClearedSelection = false
            selectedID = target
            scrollTargetID = target
        }
    }

    private func projectsCacheTarget(archived: Bool) -> String {
        archived ? "projects:archived" : "projects:list"
    }

    private func cachedProjects(archived: Bool) -> [LAAWorkProject]? {
        LAAWorkSessionCache.read([LAAWorkProject].self, store: drafts, device: bridge.deviceID,
                                 target: projectsCacheTarget(archived: archived))
    }

    private func reconcileProjectSelection() {
        let nextSelection = LAAWorkDesktopList.reconciledSelection(
            current: selectedID,
            availableIDs: projects.map(\.id),
            userCleared: userClearedSelection
        )
        if selectedID != nextSelection { selectedID = nextSelection }
    }

    private func restoreSessionsIfNeeded(archived: Bool) {
        if !archived, sessions.isEmpty,
           let cachedSessions = LAAWorkSessionCache.read([LAAWorkSession].self, store: drafts, device: bridge.deviceID, target: "list") {
            sessions = cachedSessions
            LAAWorkPrefetcher.shared.prefetch(sessions: cachedSessions, bridge: bridge, drafts: drafts)
        }
    }

    private func move(_ delta: Int, in projects: [LAAWorkProject]) {
        let ids = projects.map(\.id)
        let index = selectedID.flatMap { ids.firstIndex(of: $0) }
        if let next = LAAWorkDesktopList.next(current: index, count: ids.count, delta: delta) {
            let nextID = ids[next]
            userClearedSelection = false
            selectedID = nextID
            scrollTargetID = nextID
        }
    }

    @MainActor private func load(userInitiated: Bool = false) async {
        guard bridge.status == .paired else { return }
        let archived = showArchived
        let target = projectsCacheTarget(archived: archived)
        let requestID = reloadID
        let showLoading = LAAWorkDesktopList.showsVisibleLoading(
            hasLoaded: snapshot.hasLoaded,
            hasItems: !projects.isEmpty,
            hasFailure: failure != nil,
            userInitiated: userInitiated
        )
        if showLoading && !loading { loading = true }
        defer { if showArchived == archived && reloadID == requestID && loading { loading = false } }
        do {
            let query = archived ? [URLQueryItem(name: "archived", value: "only")] : []
            let projectTag = snapshot.hasLoaded && !projects.isEmpty
                ? LAAWorkSessionCache.etag(store: drafts, device: bridge.deviceID, target: target) : nil
            let sessionsTag = (!archived && !sessions.isEmpty) ? LAAWorkSessionCache.etag(store: drafts, device: bridge.deviceID, target: "list") : nil
            async let projectFetch: LAAConditionalPageResult<LAAWorkProject> = LAAWorkPaging.pagesConditional(
                bridge, "/v1/projects", query: query, ifNoneMatch: projectTag)
            async let sessionFetch: LAAConditionalPageResult<LAAWorkSession>? = archived ? nil : (try? await LAAWorkPaging.pagesConditional(
                bridge, "/v1/sessions", ifNoneMatch: sessionsTag))
            let (result, sessionResult) = try await (projectFetch, sessionFetch)
            guard !Task.isCancelled, showArchived == archived, reloadID == requestID else { return }
            if failure != nil { failure = nil }
            if !snapshot.hasLoaded { snapshot.hasLoaded = true }
            switch result {
            case .unchanged(let tag):
                if let tag { LAAWorkSessionCache.saveETag(tag, store: drafts, device: bridge.deviceID, target: target) }
            case .updated(let loaded, _, let tag):
                if loaded != projects { snapshot.rows = loaded }
                LAAWorkSessionCache.save(loaded, store: drafts, device: bridge.deviceID, target: target)
                LAAWorkSessionCache.saveETag(tag, store: drafts, device: bridge.deviceID, target: target)
            }
            if let sessionResult {
                switch sessionResult {
                case .unchanged(let tag):
                    if let tag { LAAWorkSessionCache.saveETag(tag, store: drafts, device: bridge.deviceID, target: "list") }
                case .updated(let rows, _, let tag):
                    if rows != sessions { sessions = rows }
                    let activeRows = LAAWorkSessionListFilter.filter(rows, archived: false)
                    LAAWorkSessionCache.save(activeRows, store: drafts, device: bridge.deviceID, target: "list")
                    LAAWorkSessionCache.saveETag(tag, store: drafts, device: bridge.deviceID, target: "list")
                    LAAWorkPrefetcher.shared.prefetch(sessions: activeRows, bridge: bridge, drafts: drafts)
                }
            }
            reconcileProjectSelection()
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, showArchived == archived, reloadID == requestID else { return }
            failure = LAACopy.macProjectsUnreadable
        }
    }

    @MainActor private func setArchived(_ project: LAAWorkProject) async {
        do {
            try await LAAWorkHTTP.setProjectArchived(project, archived: !project.isArchived, bridge: bridge)
            reloadID += 1
        } catch let error as LAABridgeHTTPError {
            if !project.isArchived { archivePrompt = .refused(error); return }
            failure = LAAWorkHTTP.message(error)
        } catch {
            if !project.isArchived { archivePrompt = .refused(error); return }
            failure = "変更を保存できません。"
        }
    }
}
#endif
