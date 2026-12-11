#if LAA_BUILD
import LAAKit
import SwiftUI
import UniformTypeIdentifiers

/// Work › Projects, after Claude Projects: a name, shared instructions and
/// reference files, with sessions started inside the project.
struct LAAWorkProjectsSection: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaDesktop) private var laaDesktop
    @Environment(\.laaWindowOnScreen) private var windowOnScreen
    @Environment(\.laaTabActive) private var tabActive
    @ObservedObject var drafts: ComposerDraftStore
    let refreshID: Int
    /// The Work hub's search on the phone.
    var query = ""
    @Binding var linkedProject: String?
    /// Bumped by the top bar's New button (the hub's `+`), which opens the
    /// project editor here. Zero means no request.
    var createID = 0
    var onCreateConsumed: () -> Void = {}
    /// Wraps the list in its own `ScrollView` so `.navigationDestination(item:)`
    /// stays attached OUTSIDE the `ScrollView` (as SwiftUI requires).
    var scrollsInternally = false
    var onRefresh: (() async -> Void)? = nil

    init(drafts: ComposerDraftStore, refreshID: Int, query: String = "", linkedProject: Binding<String?> = .constant(nil),
         createID: Int = 0, onCreateConsumed: @escaping () -> Void = {},
         scrollsInternally: Bool = false, onRefresh: (() async -> Void)? = nil) {
        self.drafts = drafts; self.refreshID = refreshID; self.query = query
        _linkedProject = linkedProject
        self.createID = createID; self.onCreateConsumed = onCreateConsumed
        self.scrollsInternally = scrollsInternally; self.onRefresh = onRefresh
    }

    @State private var projects: [LAAWorkProject] = []
    /// The sessions, only to mark the projects with work running or waiting.
    @State private var sessions: [LAAWorkSession] = []
    @State private var failure: String?
    @State private var loading = false
    /// Set once a read answered, so a periodic re-read does not flash the
    /// empty text over an empty list.
    @State private var hasLoaded = false
    @State private var showNew = false
    @State private var editorID = 0
    @State private var showArchived = false
    @State private var archivePrompt: LAAWorkArchivePrompt?
    @State private var opened: LAAWorkProject?
    @State private var openRow: String?
    @State private var restoredCacheScope: String?
    /// The meters' ends rest at 0 until the list first shows rows, then slide
    /// to their values once ("メーターが着く"); re-reads and scrolling do not replay it.
    @State private var metersArrived = false

    private var shouldPoll: Bool {
        LAAAppActivityState.shouldPoll(
            scenePhase: scenePhase,
            isOnScreen: windowOnScreen,
            desktop: laaDesktop,
            tabActive: tabActive,
            covered: opened != nil
        )
    }

    var body: some View {
        container
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("work.projects")
        .laaWorkArchivePrompt($archivePrompt)
        .navigationDestination(item: $opened) { project in
            LAAWorkProjectHome(project: project, drafts: drafts)
                .onAppear { LAAWorkSessionProjects.noteOpened(project.id) }
        }
        // The New action lives in the top bar, not as a filled button above the list.
        .onChange(of: createID, initial: true) { _, value in
            guard value > 0 else { return }; showNew = true; onCreateConsumed()
        }
        .sheet(isPresented: $showNew, onDismiss: { editorID += 1 }) {
            LAAWorkProjectEditor(project: nil, canEditInstructions: true, drafts: drafts).environmentObject(bridge)
        }
        .task(id: "\(bridge.revision)-\(linkedProject ?? "")") {
            guard let id = linkedProject, bridge.status == .paired else { return }
            do {
                let project: LAAWorkProject = try await bridge.read("/v1/projects/\(id)")
                guard !Task.isCancelled, linkedProject == id else { return }
                opened = project
                linkedProject = nil
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, linkedProject == id else { return }
                linkedProject = nil
                failure = (error as? LAABridgeError)?.japaneseText ?? "プロジェクトを開けませんでした。"
            }
        }
        // Re-read like the session list (every five seconds while active and visible),
        // so a requirement Monet finishes moves the row's count without a pull.
        // Pauses when backgrounded, when another iPhone tab is selected, or while a
        // pushed project detail covers the list.
        .task(id: "\(bridge.revision)-\(refreshID)-\(editorID)-\(showArchived)-\(shouldPoll)") {
            let scope = "\(bridge.deviceID ?? "")|\(showArchived)"
            if restoredCacheScope != scope {
                restoreCache(archived: showArchived)
                restoredCacheScope = scope
            }
            guard shouldPoll else { return }
            if !showArchived && !sessions.isEmpty {
                LAAWorkPrefetcher.shared.prefetch(sessions: sessions, bridge: bridge, drafts: drafts)
            }
            await load()
            while !Task.isCancelled {
                do { try await Task.sleep(for: LAAWorkProjectHome.interval) } catch { return }
                await load()
            }
        }
    }

    @ViewBuilder private var container: some View {
        if scrollsInternally {
            ScrollView {
                listBody
                    .padding(.horizontal, LAAType.canvas.margin * LAAType.platformScale)
                    .padding(.top, LAASpace.s8)
                    .padding(.bottom, LAASpacing.x8)
            }
            .scrollIndicators(.hidden)
            .refreshable { await onRefresh?() }
        } else {
            listBody
        }
    }

    private var listBody: some View {
        VStack(alignment: .leading, spacing: LAASpace.s8) {
            if let failure { LAAWorkFailure(text: failure) { Task { await load() } } }
            if loading && projects.isEmpty { LAALoadingDots() }
            if visibleProjects.isEmpty && (hasLoaded || !loading) && failure == nil {
                Text(verbatim: showArchived ? "アーカイブしたプロジェクトはありません。" : "名前・指示・資料をまとめ、その中でセッションを始められます。")
                    .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
            }
            if !visibleProjects.isEmpty {
                VStack(spacing: LAASpace.s12) {
                    ForEach(visibleProjects) { project in
                        LAAWorkSwipeRow(id: project.id, openID: $openRow,
                                        leading: .init(title: project.isArchived ? LAACopy.WorkTab.unarchive : LAACopy.WorkTab.archive,
                                                       systemImage: project.isArchived ? "tray.and.arrow.up" : "archivebox",
                                                       tint: LAAColor.attention,
                                                       identifier: "work.project.archive.\(project.id)") { toggleArchive(project) },
                                        rowBackground: LAAColor.background,
                                        onOpen: { opened = project }) {
                            LAAWorkProjectRow(project: project,
                                              activity: project.isArchived ? .idle : LAAWorkProjectActivity.of(project.id, sessions: sessions),
                                              arrived: metersArrived)
                        }
                        .contextMenu {
                            Button { toggleArchive(project) } label: {
                                Label { Text(verbatim: project.isArchived ? LAACopy.WorkTab.unarchive : LAACopy.WorkTab.archive) } icon: { Image(systemName: "archivebox") }
                            }
                        }
                        .accessibilityIdentifier("work.project.\(project.id)")
                    }
                }
                .onAppear { arriveMeters() }
                .onDisappear { metersArrived = false }
            }
            Button {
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
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("work.projects.archiveToggle")
        }
    }

    private func arriveMeters() {
        guard !metersArrived else { return }
        Task { @MainActor in metersArrived = true }
    }

    private var visibleProjects: [LAAWorkProject] {
        projects.filter { LAAWorkRef.matches(query, ref: $0.ref, text: [$0.name]) }
    }

    private func projectsCacheTarget(archived: Bool) -> String {
        archived ? "projects:archived" : "projects:list"
    }

    /// SWR first paint: hydrate cached projects and session activity marks
    /// immediately so cold launch and tab switches never blank-flash (req_3ac6c391f91f).
    private func restoreCache(archived: Bool) {
        let target = projectsCacheTarget(archived: archived)
        if let cached = LAAWorkSessionCache.read([LAAWorkProject].self, store: drafts, device: bridge.deviceID, target: target) {
            projects = cached
            hasLoaded = true
        } else {
            projects = []
            hasLoaded = false
        }
        if !archived, sessions.isEmpty,
           let cachedSessions = LAAWorkSessionCache.read([LAAWorkSession].self, store: drafts, device: bridge.deviceID, target: "list") {
            sessions = cachedSessions
        }
    }

    @MainActor private func load() async {
        guard bridge.status == .paired else { return }
        let archived = showArchived
        let target = projectsCacheTarget(archived: archived)
        loading = true
        defer { loading = false }
        do {
            let query = archived ? [URLQueryItem(name: "archived", value: "only")] : []
            let projectTag = projects.isEmpty ? nil : LAAWorkSessionCache.etag(store: drafts, device: bridge.deviceID, target: target)
            let result: LAAConditionalPageResult<LAAWorkProject> = try await LAAWorkPaging.pagesConditional(
                bridge, "/v1/projects", query: query, ifNoneMatch: projectTag)
            guard !Task.isCancelled, showArchived == archived else { return }
            switch result {
            case .unchanged(let tag):
                if let tag { LAAWorkSessionCache.saveETag(tag, store: drafts, device: bridge.deviceID, target: target) }
                failure = nil; hasLoaded = true
            case .updated(let loaded, _, let tag):
                if loaded != projects { projects = loaded }
                failure = nil; hasLoaded = true
                LAAWorkSessionCache.save(loaded, store: drafts, device: bridge.deviceID, target: target)
                LAAWorkSessionCache.saveETag(tag, store: drafts, device: bridge.deviceID, target: target)
            }
            // The marks are a hint: a failed session read leaves the last ones.
            if !archived {
                let sessionsTag = sessions.isEmpty ? nil : LAAWorkSessionCache.etag(store: drafts, device: bridge.deviceID, target: "list")
                if let sessionResult: LAAConditionalPageResult<LAAWorkSession> = try? await LAAWorkPaging.pagesConditional(
                    bridge, "/v1/sessions", ifNoneMatch: sessionsTag), !Task.isCancelled {
                    switch sessionResult {
                    case .unchanged(let tag):
                        if let tag { LAAWorkSessionCache.saveETag(tag, store: drafts, device: bridge.deviceID, target: "list") }
                    case .updated(let rows, _, let tag):
                        if rows != sessions { sessions = rows }
                        let scoped = LAAWorkSessionScope.default(rows.filter { !$0.isArchived }, projects: projects)
                        LAAWorkSessionCache.save(scoped, store: drafts, device: bridge.deviceID, target: "list")
                        LAAWorkSessionCache.saveETag(tag, store: drafts, device: bridge.deviceID, target: "list")
                        LAAWorkPrefetcher.shared.prefetch(sessions: scoped, bridge: bridge, drafts: drafts)
                    }
                }
            }
        } catch is CancellationError {
            return
        } catch let error as LAABridgeError {
            failure = error.japaneseText
        } catch {
            failure = "プロジェクトを読み取れませんでした。"
        }
    }

    /// Archiving asks first; bringing a project back does not.
    private func toggleArchive(_ project: LAAWorkProject) {
        if project.isArchived { Task { await setArchived(project) }; return }
        archivePrompt = .project(project) { Task { await setArchived(project) } }
    }

    @MainActor private func setArchived(_ project: LAAWorkProject) async {
        openRow = nil
        let archiving = !project.isArchived
        do {
            try await LAAWorkHTTP.setProjectArchived(project, archived: archiving, bridge: bridge)
            await load()
        } catch let error as LAABridgeHTTPError {
            let text = LAAWorkHTTP.isVersionConflict(error) ? "別の端末で更新されています。読み直してからもう一度操作してください。" : LAAWorkArchivePrompt.refusal(error)
            if archiving { archivePrompt = .init(title: LAAWorkArchivePrompt.refusedTitle, message: text, archive: nil) } else { failure = text }
            await load()
        } catch {
            if archiving { archivePrompt = .refused(error) } else { failure = "変更を保存できませんでした。" }
        }
    }
}
#endif
