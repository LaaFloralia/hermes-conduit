#if LAA_BUILD
import LAAKit
import SwiftUI
import UniformTypeIdentifiers

private struct BrainRemoteScope: Equatable {
    let address: String
    let deviceID: String?
    let revision: Int
    let inbox: Bool
}
private struct BrainLoadKey: Equatable {
    let remote: BrainRemoteScope?
    let localRevision: Int
    let canLoad: Bool
}
private struct BrainSearchKey: Equatable { let source: BrainLoadedSource?; let remote: BrainRemoteScope?; let localRevision: Int; let indexRevision: Int; let query: String }
private enum BrainLoadedSource: Equatable {
    case local(LAABrainLocalVault.Location?)
    case remote(BrainRemoteScope)
}

/// Pure iPhone lifecycle, edge-swipe, and header-chrome rules for Doc (`LAABrainView`).
enum LAABrainPhoneLifecycle {
    nonisolated static func shouldLoad(
        scenePhase: ScenePhase,
        isOnScreen: Bool,
        desktop: Bool,
        tabActive: Bool,
        hasPendingRoute: Bool = false,
        fixtureActive: Bool = false
    ) -> Bool {
        if fixtureActive || hasPendingRoute { return true }
        return LAAAppActivityState.shouldPoll(
            scenePhase: scenePhase,
            isOnScreen: isOnScreen,
            desktop: desktop,
            tabActive: tabActive
        )
    }

    /// Avoids re-scanning/re-indexing the local vault or re-fetching `/v1/brain/files`
    /// every time the owner switches away from Doc and back while the source and
    /// revision are unchanged and no prior load failed.
    nonisolated static func needsAutomaticLoad(
        canLoad: Bool,
        isLocal: Bool,
        loadedMatchesTarget: Bool,
        loadedLocalRevision: Int?,
        currentLocalRevision: Int,
        hasError: Bool
    ) -> Bool {
        guard canLoad else { return false }
        if !loadedMatchesTarget || hasError { return true }
        if isLocal { return loadedLocalRevision != currentLocalRevision }
        return false
    }

    nonisolated static func allowsSubTabEdgeSwipe(
        tabActive: Bool,
        desktop: Bool,
        behindSettingsCard: Bool,
        localSelected: Bool,
        pathEmpty: Bool,
        localMode: Int,
        modalOpen: Bool
    ) -> Bool {
        tabActive && !desktop && !behindSettingsCard && localSelected && pathEmpty && localMode != 1 && !modalOpen
    }

    nonisolated static func showsHeaderActions(behindSettingsCard: Bool) -> Bool {
        !behindSettingsCard
    }
}

struct LAABrainPending: Codable {
    let request: LAABrainCreateBody
    let bytes: Data
    let keyValue: String
    let deviceID: String
}

struct LAABrainView: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @StateObject private var readingPositions = LAABrainReadingPositions()
    @StateObject private var local = LAABrainLocalVault()
    @ObservedObject private var dailyRequest = LAABrainDailyRequest.shared
    @ObservedObject private var searchRouter = LAASearchRouter.shared
    let onRequestSettings: () -> Void
    @Environment(\.laaDesktop) private var laaDesktop
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaWindowOnScreen) private var windowOnScreen
    @Environment(\.laaTabActive) private var tabActive
    @Environment(\.laaBehindSettingsCard) private var behindSettingsCard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var path: [LAABrainRoute] = []
    @State private var desktopSelection: LAABrainReference?
    @State private var desktopFolder = ""
    @State private var desktopFolderOpen = false
    @State private var rootRows = LAABrainRootRows()
    @State private var dailyOpening = false
    @State private var dailyNeedsSelection = false
    @State private var autoEditPath: String?
    @State private var editorIsOpen = false
    @State private var files: [LAABrainFile] = []
    @State private var folderPaths: [String] = []
    @State private var localMode = 1
    @AppStorage(LAABrainFolderSort.storageKey) private var folderSortRaw = LAABrainFolderSort.name.rawValue
    @State private var showMacSource = true
    @State private var localCreate: LAABrainLocalCreateTarget?
    @State private var localCreateDrafts: [LAABrainLocalCreateView.DraftKey: LAABrainLocalCreateView.Draft] = [:]
    @State private var hits: [LAABrainHit] = []
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @State private var includeInbox = false
    @State private var isLoading = false
    @State private var isSearching = false
    @State private var listError: LAABridgeError?
    @State private var searchError: LAABridgeError?
    @State private var showPairing = false
    @State private var showCreate = false
    @State private var renameTarget: LAABrainItemTarget?
    @State private var deleteTarget: LAABrainItemTarget?
    @State private var deleting = false
    @State private var showRecovery = false
    @State private var hasRecoveryItems = false
    @State private var chooseFolder = false
    @State private var localError: String?
    @State private var localReadFailed = false
    @State private var loadedLocalRevision: Int?
    @State private var index: LAABrainIndex?
    @State private var indexRevision = 0
    @State private var isIndexing = false
    @State private var pins = Set<String>()
    @State private var selectedTag: String?
    @State private var pending: LAABrainPending?
    @State private var loadedSource: BrainLoadedSource?
    @State private var activeRemoteScope: BrainRemoteScope?
    /// The note a Chat link just opened, kept for a moment so the Bridge
    /// listing's first sync (which clears the stack) does not close it.
    @State private var docLinkRoute: (route: LAABrainRoute, at: Date)?
    /// Why a Chat link's note didn't open; kept apart from `localError`,
    /// which the first load clears, until another note opens.
    @State private var docLinkMessage: String?

    private var allowsRemoteSource: Bool {
        #if targetEnvironment(macCatalyst)
        LAABrainDesktopNavigation.allowsRemoteSource(
            macCatalyst: true, showMacSource: showMacSource, useBridgeFixture: useBridgeFixture
        )
        #else
        LAABrainDesktopNavigation.allowsRemoteSource(
            macCatalyst: false, showMacSource: showMacSource, useBridgeFixture: useBridgeFixture
        )
        #endif
    }

    private var remoteScope: BrainRemoteScope? {
        guard !local.isSelected, allowsRemoteSource, LAABrainData.available(bridge) else { return nil }
        return .init(address: bridge.address, deviceID: bridge.deviceID, revision: bridge.revision, inbox: includeInbox)
    }
    private var showsRemoteListing: Bool {
        guard let remoteScope else { return false }
        return loadedSource == .remote(remoteScope)
    }

    private var hasPendingRoute: Bool {
        dailyRequest.id != nil
            || !(searchRouter.pendingBrainPath?.isEmpty ?? true)
            || searchRouter.pendingDocTarget != nil
    }

    private var isFixtureActive: Bool {
        #if DEBUG
        LAABrainLocalVault.snapshotFixtureRoot != nil || useBridgeFixture
        #else
        false
        #endif
    }

    private var canLoad: Bool {
        LAABrainPhoneLifecycle.shouldLoad(
            scenePhase: scenePhase,
            isOnScreen: windowOnScreen,
            desktop: laaDesktop,
            tabActive: tabActive,
            hasPendingRoute: hasPendingRoute,
            fixtureActive: isFixtureActive
        )
    }

    private var hasCoveringModal: Bool {
        dailyBlocked || renameTarget != nil || deleteTarget != nil
    }

    private var targetLoadedSource: BrainLoadedSource? {
        if local.isSelected { return .local(local.location) }
        return remoteScope.map(BrainLoadedSource.remote)
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
            if laaDesktop {
                desktopBody
                    .navigationTitle("")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbarBackground(.hidden, for: .navigationBar)
                    .toolbar { desktopToolbar }
            } else {
            ZStack {
                LAAColor.background.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: LAASpacing.section) {
                        heading
                        if let message = localError ?? docLinkMessage { localErrorText(message) }
                        if local.isSelected {
                            if local.state == .needsAccess { localAccessView }
                            else { localBrowser }
                        } else if showMacSource || useBridgeFixture {
                            if LAABrainData.available(bridge) { browser } else { connectionView }
                        } else {
                            localIntroduction
                        }
                    }
                    .padding(.horizontal, LAASpacing.horizontal)
                    .padding(.top, LAATabHeaderLayout.topInsetIPhone)
                    .padding(.bottom, LAASpacing.x4)
                    .laaPageWidth()
                }
                .scrollDismissesKeyboard(.interactively)
                .refreshable { await load() }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar(.hidden, for: .navigationBar)
            .toolbar {
                LAASettingsToolbar(action: onRequestSettings)
            }
            }
            }
            .laaInteractivePopEnabled()
            .laaSubTabEdgeSwipe(
                selection: $localMode,
                items: localMode == 1 ? [1] : [1, localMode],
                enabled: LAABrainPhoneLifecycle.allowsSubTabEdgeSwipe(
                    tabActive: tabActive,
                    desktop: laaDesktop,
                    behindSettingsCard: behindSettingsCard,
                    localSelected: local.isSelected,
                    pathEmpty: path.isEmpty,
                    localMode: localMode,
                    modalOpen: hasCoveringModal
                )
            )
            .navigationDestination(for: LAABrainRoute.self) { route in
                if local.isSelected || showsRemoteListing { switch route {
                case .folder(let folder):
                    folderDestination(folder)
                        .navigationTitle("")
                        .navigationBarBackButtonHidden(true)
                        .laaEdgeSwipeBack()
                        .toolbar {
                            if #available(iOS 26.0, *) {
                                ToolbarItem(placement: .topBarLeading) {
                                    LAADocBackButton(title: LAABrainHierarchy.backTitle(for: folder)) {
                                        if !path.isEmpty { path.removeLast() }
                                    }
                                }
                                .sharedBackgroundVisibility(.hidden)
                            } else {
                                ToolbarItem(placement: .topBarLeading) {
                                    LAADocBackButton(title: LAABrainHierarchy.backTitle(for: folder)) {
                                        if !path.isEmpty { path.removeLast() }
                                    }
                                }
                            }
                            if local.isReady {
                                let ensureHQ = folder.caseInsensitiveCompare("HQ") == .orderedSame
                                if #available(iOS 26.0, *) {
                                    ToolbarItem(placement: .topBarTrailing) {
                                        createMenu(parent: folder, ensureParent: ensureHQ)
                                    }
                                    .sharedBackgroundVisibility(.hidden)
                                } else {
                                    ToolbarItem(placement: .topBarTrailing) {
                                        createMenu(parent: folder, ensureParent: ensureHQ)
                                    }
                                }
                            }
                        }
                case .note(let reference):
                    LAABrainNoteView(reference: reference, files: files, local: local, isLocal: local.isReady,
                                     index: index, isPinned: pins.contains(reference.path),
                                     togglePin: { togglePin(reference.path) }, path: $path,
                                     autoEditPath: $autoEditPath, editorIsOpen: $editorIsOpen, readingPositions: readingPositions)
                        .laaHidesTabBar()
                } }
            }
        }
        .tint(LAAColor.link)
        .sheet(isPresented: $showPairing) { LAAPairingView().environmentObject(bridge) }
        .sheet(isPresented: $showCreate) {
            LAABrainCreateView(pending: $pending) { created in
                showCreate = false
                open(.note(LAABrainReference(path: created.path, includeInbox: true)))
            }.environmentObject(bridge)
                .environment(\.locale, Locale(identifier: "ja_JP"))
                .laaSheetSize(.page)
        }
        .sheet(item: $localCreate) { target in
            if let root = try? local.snapshot() {
                let key = LAABrainLocalCreateView.DraftKey(root: root, target: target)
                LAABrainLocalCreateView(root: root, rootName: local.location?.rawValue ?? root.lastPathComponent,
                                        target: target, local: local, files: files, draft: Binding(
                                            get: { localCreateDrafts[key] ?? .init() },
                                            set: { localCreateDrafts[key] = $0.isEmpty ? nil : $0 }
                                        )) { newPath, kind in
                    switch kind {
                    case .note: open(.note(LAABrainReference(path: newPath, includeInbox: true)))
                    case .folder: open(.folder(newPath))
                    }
                    Task { await load() }
                }
                .environmentObject(bridge)
                .environment(\.locale, Locale(identifier: "ja_JP"))
                .laaSheetSize(target.kind == .note ? .page : .form)
            }
        }
        .sheet(item: $renameTarget) { target in
            if let root = try? local.snapshot() {
                LAABrainRenameView(root: root, rootName: local.location?.rawValue ?? root.lastPathComponent,
                                   target: target) { destination in
                    applyRename(target: target, destination: destination, root: root)
                    Task { await load() }
                }
                .laaSheetSize(.form)
            }
        }
        .confirmationDialog(
            Text(verbatim: deleteDialogTitle),
            isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }),
            titleVisibility: .visible
        ) {
            if let target = deleteTarget {
                Button(role: .destructive) {
                    deleteTarget = nil
                    Task { await performDelete(target) }
                } label: { Text(verbatim: "削除") }
                    .accessibilityIdentifier("laa.brain.delete.confirm")
                Button(role: .cancel) { deleteTarget = nil } label: { Text(verbatim: LAACopy.Brain.cancel) }
            }
        } message: {
            if let target = deleteTarget {
                Text(verbatim: target.isFolder
                     ? "このフォルダと中の項目を .trash に移動します。"
                     : "このノートを .trash に移動します。復元履歴にも残ります。")
            }
        }
        .sheet(isPresented: $showRecovery) {
            if let root = try? local.snapshot() {
                LAABrainRecoveryCatalogueView(root: root) { Task { await load() } }
                    .laaSheetSize(.page)
            } else {
                Text(verbatim: "フォルダへのアクセスを確認してください。")
            }
        }
        .fileImporter(isPresented: $chooseFolder, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            do {
                guard let selected = try result.get().first else { return }
                try local.connect(selected)
                resetLocalNavigation(); dailyNeedsSelection = false
                openDailyIfPossible()
            } catch { localError = (error as? LAABrainVaultError)?.message ?? LAABrainVaultError.unreadable.message }
        }
        .onChange(of: remoteScope, initial: true) { _, scope in synchronizeRemote(scope) }
        .task(id: BrainLoadKey(remote: remoteScope, localRevision: local.revision, canLoad: canLoad)) {
            let loadedMatches = targetLoadedSource != nil && loadedSource == targetLoadedSource
            let hasError = local.isSelected ? localReadFailed : (listError != nil)
            guard LAABrainPhoneLifecycle.needsAutomaticLoad(
                canLoad: canLoad,
                isLocal: local.isSelected,
                loadedMatchesTarget: loadedMatches,
                loadedLocalRevision: loadedLocalRevision,
                currentLocalRevision: local.revision,
                hasError: hasError
            ) else { return }
            await load()
        }
        .task(id: BrainSearchKey(source: loadedSource, remote: remoteScope, localRevision: local.revision, indexRevision: indexRevision, query: query)) { await search() }
        .onChange(of: dailyRequest.id, initial: true) { _, _ in openDailyIfPossible() }
        .onChange(of: local.state) { _, _ in openDailyIfPossible() }
        .onChange(of: dailyBlocked) { _, _ in openDailyIfPossible() }
        .onChange(of: showRecovery) { _, isPresented in
            if !isPresented { Task { await refreshRecoveryAvailability() } }
        }
        .onChange(of: editorIsOpen) { _, isOpen in
            if !isOpen { Task { await refreshRecoveryAvailability() } }
        }
        .onChange(of: searchRouter.pendingBrainPath, initial: true) { _, targetPath in
            guard let targetPath, !targetPath.isEmpty else { return }
            searchRouter.pendingBrainPath = nil
            open(.note(LAABrainReference(path: targetPath, includeInbox: true)))
        }
        .onChange(of: desktopSelection?.path) { _, selected in if selected != nil { docLinkMessage = nil } }
        .onChange(of: path.count) { _, depth in if depth > 0 { docLinkMessage = nil } }
        .onChange(of: searchRouter.pendingDocTarget, initial: true) { _, target in
            guard let target else { return }
            searchRouter.pendingDocTarget = nil
            openDocTarget(target)
        }
        // Include presented sheets: upstream keys otherwise turn only some actions English.
        .environment(\.locale, Locale(identifier: "ja_JP"))
    }

    private var dailyBlocked: Bool {
        editorIsOpen || localCreate != nil || showCreate || showRecovery || showPairing || chooseFolder
    }

    // MARK: Desktop (Mac) list and detail

    /// The Mac shell gives this screen the whole detail column. The list keeps
    /// the phone's search, source and folder browsing; choosing a note fills
    /// the reading column instead of pushing the list away.
    private var desktopBody: some View {
        let commands = LAABrainDesktopNavigation.commandAvailability(
            localReady: local.isReady,
            remoteBrowserAvailable: !local.isSelected && allowsRemoteSource && LAABrainData.available(bridge),
            isLoading: isLoading,
            modalOpen: dailyBlocked || dailyOpening || renameTarget != nil || deleteTarget != nil
        )
        return LAAMacListDetail(listWidth: LAADesktopMetrics.listIdealWidth) {
            desktopList
        } detail: {
            desktopDetail
        }
        .background(LAAColor.background.ignoresSafeArea())
        .background {
            LAABrainDesktopShortcuts(canCreate: commands.canCreate,
                                     create: createFromKeyboard,
                                     canSearch: commands.canSearch,
                                     search: { searchFocused = true },
                                     canReload: commands.canReload,
                                     reload: { Task { await load() } })
        }
    }

    private var desktopList: some View {
        let navigablePaths = desktopNotePaths
        return VStack(alignment: .leading, spacing: 0) {
            heading
            .padding(.horizontal, LAASpacing.horizontal)
            .padding(.top, LAATabHeaderLayout.topInsetMac)
            ScrollViewReader { proxy in
                ScrollView {
                    LAAMacKeyboardList(count: navigablePaths.count,
                                      selectedIndex: desktopSelection.flatMap { navigablePaths.firstIndex(of: $0.path) },
                                      move: { index in
                                          guard navigablePaths.indices.contains(index) else { return }
                                          selectDesktopNote(path: navigablePaths[index])
                                      },
                                      open: {},
                                      clear: { desktopSelection = nil }) {
                        VStack(alignment: .leading, spacing: LAASpacing.x4) {
                            #if !targetEnvironment(macCatalyst)
                            sourceSelector
                            #endif
                            #if targetEnvironment(macCatalyst)
                            if local.isSelected {
                                if local.state == .needsAccess { localAccessView } else { localBrowser }
                            } else if useBridgeFixture {
                                if LAABrainData.available(bridge) { browser } else { connectionView }
                            } else { noteHome }
                            #else
                            if local.isSelected {
                                if local.state == .needsAccess { localAccessView } else { localBrowser }
                            } else if showMacSource || useBridgeFixture {
                                if LAABrainData.available(bridge) { browser } else { connectionView }
                            } else {
                                localIntroduction
                            }
                            #endif
                            if let message = localError ?? docLinkMessage { localErrorText(message) }
                        }
                        .padding(.horizontal, LAASpacing.x4)
                        .padding(.vertical, LAASpacing.x4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .onChange(of: desktopSelection?.path) { _, selectedPath in
                    guard let selectedPath else { return }
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
                        proxy.scrollTo(LAABrainDesktopNavigation.rowScrollID(for: selectedPath))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private var desktopDetail: some View {
        if (local.isSelected || showsRemoteListing), let selection = desktopSelection {
            LAABrainNoteView(reference: selection, files: files, local: local, isLocal: local.isReady,
                             index: index, isPinned: pins.contains(selection.path),
                             togglePin: { togglePin(selection.path) }, path: desktopPath,
                             autoEditPath: $autoEditPath, editorIsOpen: $editorIsOpen, readingPositions: readingPositions,
                             showsBackButton: false, usesNavigationTitle: false,
                             leave: { desktopSelection = nil; Task { await load() } })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            LAAMacEmptyDetail(symbol: "doc.text", title: "Choose Note",
                              message: "左の一覧からノートを選ぶと、ここに本文を表示します。")
        }
    }

    @ToolbarContentBuilder private var desktopToolbar: some ToolbarContent {
        if local.isReady {
            LAAChromeToolbarItem(placement: .topBarLeading) { createMenu(parent: desktopFolder) }
        }
        if !local.isSelected && allowsRemoteSource && LAABrainData.available(bridge) {
            LAAChromeToolbarItem(placement: .topBarLeading) {
                LAAChromeIconButton(systemName: "plus", label: LAACopy.Brain.newNote, identifier: "laa.brain.create") { showCreate = true }
            }
        }
        #if targetEnvironment(macCatalyst)
        ToolbarItem(placement: .topBarTrailing) { macLocalSelector }
        #endif
        if LAASettingsEntry.showsToolbarGear {
            ToolbarItem(placement: .topBarTrailing) {
                LAASettingsButton(action: onRequestSettings)
            }
        }
    }

    private var desktopActions: LAABrainDesktopActions? {
        guard laaDesktop else { return nil }
        return LAABrainDesktopActions(
            selectedPath: desktopSelection?.path ?? "",
            folder: desktopFolder,
            select: { desktopSelection = $0 },
            openFolder: { desktopFolder = $0 }
        )
    }

    private func createFromKeyboard() {
        guard !dailyBlocked && !dailyOpening && renameTarget == nil && deleteTarget == nil else { return }
        if local.isReady {
            localCreate = LAABrainLocalCreateTarget(parent: desktopFolder, kind: .note)
        } else if !local.isSelected && allowsRemoteSource && LAABrainData.available(bridge) {
            showCreate = true
        }
    }

    /// Deduplicated note paths the keyboard moves through, in display order.
    private var desktopNotePaths: [String] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !term.isEmpty {
            return LAABrainDesktopNavigation.deduplicatedPaths(hits.map(\.path))
        }
        switch localMode {
        case 1 where !desktopFolderOpen:
            let paths = rootRows.pinnedFiles.map(\.path) + (rootRows.recent.map { [$0.path] } ?? [])
            return LAABrainDesktopNavigation.deduplicatedPaths(paths)
        case 2:
            guard let selectedTag else { return [] }
            return LAABrainDesktopNavigation.deduplicatedPaths((index?.files(tag: selectedTag) ?? []).map(\.path))
        case 3:
            let byPath = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0) })
            let paths = files.filter { $0.conflictOriginalPath != nil }.flatMap { conflict -> [String] in
                if let origPath = conflict.conflictOriginalPath, byPath[origPath] != nil {
                    return [conflict.path, origPath]
                }
                return [conflict.path]
            }
            return LAABrainDesktopNavigation.deduplicatedPaths(paths)
        default:
            return LAABrainDesktopNavigation.deduplicatedPaths(folderNotes(desktopFolder).map(\.path))
        }
    }

    private func selectDesktopNote(path: String) {
        if let file = files.first(where: { $0.path == path }) {
            desktopSelection = LAABrainReference(file: file, includeInbox: includeInbox)
        } else {
            desktopSelection = LAABrainReference(path: path, includeInbox: includeInbox)
        }
    }

    /// The detail column's routes: a link or a moved note it opens selects
    /// that note in the columns rather than pushing a page over the list.
    private var desktopPath: Binding<[LAABrainRoute]> {
        Binding(get: { [] }, set: { routes in if let route = routes.last { showBrainRoute(route) } })
    }

    /// A note or folder the list, a new note or the gallery opens: pushed on
    /// the phone, shown in the columns on the Mac.
    private func open(_ route: LAABrainRoute) {
        if laaDesktop { showBrainRoute(route) } else { path.append(route) }
    }

    /// Feed the phone's route into the column that is showing it.
    private func showBrainRoute(_ route: LAABrainRoute?) {
        guard laaDesktop else {
            path = route.map { [$0] } ?? []
            return
        }
        switch route {
        case .note(let reference): desktopSelection = reference
        case .folder(let folder): desktopFolder = folder; desktopFolderOpen = true; localMode = 1
        case nil: desktopSelection = nil
        }
        path = []
    }

    @MainActor private func openDailyIfPossible() {
        guard let request = dailyRequest.id, !dailyOpening, !dailyBlocked else { return }
        #if targetEnvironment(macCatalyst)
        if local.location != .brain || !local.isReady {
            if local.location != .brain { resetLocalNavigation() }
            guard local.prepareDaily() else {
                if !dailyNeedsSelection {
                    dailyNeedsSelection = true
                    localError = "今日のノートを開くにはBrainフォルダを選んでください。"
                    chooseFolder = true
                }
                return
            }
        }
        #else
        // Doc normally opens the Mac source without a bookmark. The shortcut
        // can only edit the local vault, so offer its folder chooser instead.
        if !local.isSelected { showMacSource = false }
        #endif
        guard local.isReady, let root = try? local.snapshot() else { return }
        dailyOpening = true
        Task {
            do {
                let dailyPath = try await Task.detached(priority: .userInitiated) {
                    try LAABrainDailyNote.open(root: root)
                }.value
                dailyOpening = false
                guard dailyRequest.id == request else { openDailyIfPossible(); return }
                guard !dailyBlocked else { return }
                guard (try? local.snapshot()) == root else { openDailyIfPossible(); return }
                autoEditPath = dailyPath
                showBrainRoute(.note(LAABrainReference(path: dailyPath, includeInbox: true)))
                localError = nil
                dailyRequest.consume(request)
            } catch {
                dailyOpening = false
                guard dailyRequest.id == request else { openDailyIfPossible(); return }
                guard !dailyBlocked else { return }
                guard (try? local.snapshot()) == root else { openDailyIfPossible(); return }
                localError = AppLocalization.string("今日のノートを開けません。フォルダとノートを確認してください。")
                showBrainRoute(nil)
                dailyRequest.consume(request)
            }
        }
    }

    private var useBridgeFixture: Bool {
        #if DEBUG
        LAABrainData.isTestFixture
        #else
        false
        #endif
    }

    /// A Brain/HQ note a Chat link named: the note itself, at its heading,
    /// from the folder or Bridge listing Doc reads (LAAChatDocLinks.resolve).
    @MainActor private func openDocTarget(_ target: LAADocTarget) {
        #if targetEnvironment(macCatalyst)
        let usesLocal = local.isSelected || !useBridgeFixture
        let canSwitch = true
        #else
        let usesLocal = local.isSelected
        let canSwitch = false
        #endif
        let root = try? local.snapshot()
        let resolution = LAAChatDocLinks.resolve(
            target, usesLocal: usesLocal, localRootName: local.isReady ? local.rootName : nil,
            canSwitchLocation: canSwitch, remoteAvailable: LAABrainData.available(bridge)
        ) { candidate in
            guard let root else { return false }
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: root.appendingPathComponent(candidate).path, isDirectory: &isDirectory)
                && !isDirectory.boolValue
        }
        docLinkMessage = nil
        switch resolution {
        case .note(let notePath):
            let route = LAABrainRoute.note(LAABrainReference(path: notePath, includeInbox: true, anchor: target.anchor))
            if !usesLocal { showMacSource = true; docLinkRoute = (route, Date()) }
            showBrainRoute(route)
        case .remoteHQ(let notePath):
            let route = LAABrainRoute.note(LAABrainReference(remoteHQPath: notePath, anchor: target.anchor))
            showMacSource = true
            docLinkRoute = (route, Date())
            showBrainRoute(route)
        case .switchLocation(let docRoot, let notePath):
            #if targetEnvironment(macCatalyst)
            let location: LAABrainLocalVault.Location = docRoot == .brain ? .brain : .hq
            resetLocalNavigation()
            local.select(location)
            if local.isReady, let switched = try? local.snapshot(),
               FileManager.default.fileExists(atPath: switched.appendingPathComponent(notePath).path) {
                showBrainRoute(.note(LAABrainReference(path: notePath, includeInbox: true, anchor: target.anchor)))
            } else if !local.isReady {
                chooseFolder = true
            } else {
                docLinkMessage = LAAChatDocLinks.missingMessage(target)
            }
            #else
            _ = (docRoot, notePath)
            docLinkMessage = LAAChatDocLinks.missingMessage(target)
            #endif
        case .unavailable:
            docLinkMessage = LAAChatDocLinks.missingMessage(target)
        }
    }

    private func resetLocalNavigation() {
        path = []; desktopSelection = nil; desktopFolder = ""; desktopFolderOpen = false
        files = []; folderPaths = []; rootRows = .init()
        loadedSource = nil
        loadedLocalRevision = nil
        index = nil; indexRevision += 1; hits = []; query = ""; selectedTag = nil
        pins = []; localMode = 1; autoEditPath = nil; localError = nil; hasRecoveryItems = false
        isLoading = false; isIndexing = false; isSearching = false; localReadFailed = false
    }

    #if targetEnvironment(macCatalyst)
    private var macLocalSelector: some View {
        Menu {
            ForEach(LAABrainLocalVault.Location.allCases, id: \.rawValue) { target in
                Button {
                    guard local.location != target || !local.isReady else { return }
                    resetLocalNavigation()
                    local.select(target)
                    if !local.isReady { chooseFolder = true }
                } label: {
                    if local.location == target { Label(target.rawValue, systemImage: "checkmark") }
                    else { Text(verbatim: target.rawValue) }
                }
                .disabled(dailyBlocked || dailyOpening)
                .accessibilityIdentifier("laa.brain.location.\(target.rawValue)")
            }
            if local.location != nil {
                Divider()
                Button("Choose Folder", systemImage: "folder") { chooseFolder = true }
                    .disabled(dailyBlocked || dailyOpening)
                    .accessibilityIdentifier("laa.brain.chooseFolder")
            }
            if local.isReady && hasRecoveryItems { recoveryAction }
        } label: {
            HStack(spacing: LAASpace.s4) {
                Image(systemName: "folder")
                    .foregroundStyle(LAAColor.link)
                    .accessibilityHidden(true)
                Text(verbatim: local.location?.rawValue ?? "Source")
                    .laaFont(LAAControl.Mac.secondary.label, weight: .medium)
                    .foregroundStyle(LAAColor.text)
                Image(systemName: "chevron.down")
                    .font(.system(size: LAAType.canvas.label, weight: .semibold))
                    .foregroundStyle(LAAColor.secondaryText)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, LAASpace.s12)
            .frame(minHeight: LAAControl.Mac.secondary.height)
            .background(RoundedRectangle(cornerRadius: LAAControl.Mac.secondary.radius).fill(LAAColor.subtleSurface))
            .overlay(RoundedRectangle(cornerRadius: LAAControl.Mac.secondary.radius).strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule))
            .contentShape(RoundedRectangle(cornerRadius: LAAControl.Mac.secondary.radius))
        }
        .accessibilityIdentifier("laa.brain.source")
    }
    #endif

    private var localIntroduction: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x3) {
            Text("フォルダを選んでください。")
            Button("フォルダを選ぶ") { chooseFolder = true }
                .buttonStyle(.laaPrimary).accessibilityIdentifier("laa.brain.chooseFolder")
            Button { showMacSource = true } label: {
                Text(verbatim: "Open via Mac")
                    .laaTextStyle(.secondary)
                    .laaControlHitTarget()
            }
            .buttonStyle(.plain)
            .foregroundStyle(LAAColor.link)
            .accessibilityIdentifier("laa.brain.openMac")
        }.foregroundStyle(LAAColor.text)
    }

    /// The folder this app reads sits on the Mac when the Mac runs it, so the
    /// phone's device name would be wrong there.
    private var localFolderLabel: String { LAADeviceCopy.shown("このiPhoneのフォルダ") }

    private func createMenu(parent: String, ensureParent: Bool = false) -> some View {
        LAAChromeIconMenu(icon: .new, label: "新規作成", identifier: "laa.brain.localCreate") {
            Button {
                localCreate = LAABrainLocalCreateTarget(parent: parent, kind: .note, ensureParent: ensureParent)
            } label: {
                Label { Text(verbatim: "新規ノート") } icon: { Image(systemName: "square.and.pencil") }
            }
            .accessibilityIdentifier("laa.brain.localCreate.note")
            Button {
                localCreate = LAABrainLocalCreateTarget(parent: parent, kind: .folder, ensureParent: ensureParent)
            } label: {
                Label { Text(verbatim: "新規フォルダ") } icon: { Image(systemName: "folder.badge.plus") }
            }
            .accessibilityIdentifier("laa.brain.localCreate.folder")
        }
    }

    private var localBrowser: some View {
        VStack(alignment: .leading, spacing: LAASpacing.section) {
            LAASearchField(placeholder: LAACopy.Brain.search, text: $query,
                           identifier: "laa.brain.search", focus: $searchFocused)
            if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { searchResults }
            else if localReadFailed {
                Text(verbatim: "ノートを読み込めません。")
                Button { Task { await load() } } label: {
                    Text(verbatim: "再読み込み")
                        .fontWeight(.semibold)
                        .foregroundStyle(LAAColor.link)
                        .laaControlHitTarget()
                }
                .buttonStyle(.plain)
            } else if isLoading && files.isEmpty && folderPaths.isEmpty {
                skeletonRows
            } else if (2...4).contains(localMode) {
                Button { localMode = 1 } label: {
                    Label { Text(verbatim: LAACopy.Brain.back) } icon: { Image(systemName: "chevron.left") }
                        .foregroundStyle(LAAColor.link)
                        .laaControlHitTarget()
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("laa.brain.filter.back")
                if localMode == 2 { tagBrowser }
                else if localMode == 3 { conflictBrowser }
                else { galleryBrowser }
            }
            else if laaDesktop && desktopFolderOpen { desktopFolderBrowser }
            else { noteHome }
        }.foregroundStyle(LAAColor.text)
    }

    private var skeletonRows: some View {
        VStack(spacing: LAASpacing.x2) {
            ForEach(0..<3) { _ in RoundedRectangle(cornerRadius: LAARadius.card).fill(LAAColor.subtleSurface).frame(height: LAASpacing.minimumRowHeight) }
        }.accessibilityLabel("Loading")
    }

    private func paperPanel<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .padding(.horizontal, LAASpacing.x4)
            .frame(maxWidth: .infinity, alignment: .leading)

    }

    private var noteHome: some View {
        VStack(alignment: .leading, spacing: LAASpacing.section) {
            paperPanel {
                todayDailyRow
                rootContainerRow(title: "Brain", destination: LAABrainHierarchy.brainDestination(in: folderPaths, rootName: local.rootName),
                                 identifier: "laa.brain.folder.Brain")
                rootContainerRow(title: "HQ", destination: LAABrainHierarchy.hqDestination(in: folderPaths, rootName: local.rootName),
                                 identifier: "laa.brain.folder.HQ")
                rootContainerRow(title: "Inbox", destination: LAABrainHierarchy.inboxDestination(in: folderPaths, rootName: local.rootName),
                                 identifier: "laa.brain.root.inbox", systemImage: "tray", localRoot: (location: .brain, folder: "Inbox"))
                ForEach(rootRows.pinnedFolders, id: \.self) { folder in pinnedFolderRow(folder) }
                ForEach(rootRows.pinnedFiles) { noteLink($0) }
            }
            if let recent = rootRows.recent {
                VStack(alignment: .leading, spacing: LAASpacing.x2) {
                    sectionHeading("Recents")
                    paperPanel { noteLink(recent, assignsScrollID: !rootRows.pinnedFiles.contains { $0.path == recent.path }) }
                }
                .accessibilityIdentifier("laa.brain.recents")
            }
        }
    }

    private var folderSort: LAABrainFolderSort {
        get { LAABrainFolderSort(rawValue: folderSortRaw) ?? .name }
    }

    private func setFolderSort(_ next: LAABrainFolderSort) {
        folderSortRaw = next.rawValue
    }

    /// Compact heading-right toggle (`名前` / `更新`) visible inside every Doc folder view
    /// on both iPhone and Mac (fup_37cffec9f50f).
    private var folderSortToggle: some View {
        Button {
            setFolderSort(folderSort.toggled)
        } label: {
            HStack(spacing: LAASpace.s4) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: LAAType.canvas.label, weight: .semibold))
                    .accessibilityHidden(true)
                Text(verbatim: folderSort.shortLabel)
                    .laaTextStyle(.secondary)
                    .fontWeight(folderSort == .updated ? .semibold : .regular)
            }
            .foregroundStyle(folderSort == .updated ? LAAColor.link : LAAColor.secondaryText)
            .padding(.horizontal, LAASpace.s8)
            .frame(minHeight: (laaDesktop ? LAACanvas.mac : .iphone).touchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "並び替え: \(folderSort.menuLabel)"))
        .accessibilityValue(Text(verbatim: folderSort.menuLabel))
        .accessibilityIdentifier("laa.brain.folder.sort")
    }

    private var desktopFolderBrowser: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x2) {
            Button { desktopFolder = ""; desktopFolderOpen = false } label: {
                Label { Text(verbatim: LAACopy.tabTitle(.brain)) } icon: { Image(systemName: "chevron.left") }
                    .laaControlHitTarget()
            }
            .buttonStyle(LAATactileButtonStyle())
            HStack(alignment: .center, spacing: LAASpace.s8) {
                LAABrainDesktopBreadcrumb(folder: desktopFolder, rootName: local.location?.rawValue ?? "Brain") { desktopFolder = $0 }
                folderSortToggle
            }
            paperPanel { folderContents(desktopFolder) }
        }
    }

    private func pinnedFolderRow(_ folder: String) -> some View {
        let name = folder.split(separator: "/").last.map(String.init) ?? folder
        return Button {
            if let route = rootRows.pinnedFolderRoute(for: folder) { showBrainRoute(route) }
        } label: { rootFolderContent(name) }
            .buttonStyle(LAATactileButtonStyle())
            .accessibilityIdentifier("laa.brain.pinned.folder.\(folder)")
            .contextMenu { itemPinButton(.folder(path: folder, name: name)) }
    }

    private var todayDailyRow: some View {
        Button { dailyRequest.enqueue() } label: {
            HStack(spacing: LAASpacing.x3) {
                Image(systemName: "calendar").foregroundStyle(LAAColor.link)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "Daily Note").laaTextStyle(.body).foregroundStyle(LAAColor.text)
                    Text(verbatim: LAADateText.string(.now, .day)).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                }
                Spacer()
                Image(systemName: "square.and.pencil").foregroundStyle(LAAColor.secondaryText)
            }
            .padding(.vertical, LAASpacing.x2)
            .frame(minHeight: LAACanvas.iphone.rowMinHeight)
            .overlay(alignment: .bottom) { LAAListDivider() }
            .contentShape(Rectangle())
        }
        .buttonStyle(LAATactileButtonStyle())
        .accessibilityIdentifier("laa.brain.daily")
    }

    /// `localRoot` is the Mac folder a row opens when its own folder is outside
    /// the selected one (Inbox: Brain's Inbox); Brain and HQ open their roots.
    private func rootContainerRow(title: String, destination: String, identifier: String, systemImage: String = "folder",
                                  localRoot: (location: LAABrainLocalVault.Location, folder: String)? = nil) -> some View {
        Button {
            #if targetEnvironment(macCatalyst)
            if laaDesktop && !showsRemoteListing && (!local.isReady || LAABrainHierarchy.isMissingContainer(destination, in: folderPaths)),
               let target = localRoot ?? LAABrainLocalVault.Location(rawValue: title).map({ (location: $0, folder: "") }) {
                resetLocalNavigation(); local.select(target.location)
                if !local.isReady { chooseFolder = true }
                else { showBrainRoute(.folder(target.folder)) }
                return
            }
            #endif
            showBrainRoute(.folder(destination))
        } label: { rootFolderContent(title, systemImage: systemImage) }
        .buttonStyle(LAATactileButtonStyle())
        .accessibilityIdentifier(identifier)
    }

    private func rootFolderContent(_ title: String, systemImage: String = "folder") -> some View {
        HStack(spacing: LAASpacing.x3) {
            Image(systemName: systemImage).foregroundStyle(LAAColor.link)
            Text(verbatim: title).laaTextStyle(.body).foregroundStyle(LAAColor.text)
            Spacer(minLength: 0)
            Image(systemName: "chevron.forward")
                .font(.system(size: LAAType.canvas.label, weight: .semibold))
                .foregroundStyle(LAAColor.secondaryText)
        }
        .frame(maxWidth: .infinity, minHeight: LAACanvas.iphone.rowMinHeight, alignment: .leading)
        .overlay(alignment: .bottom) { LAAListDivider() }
        .contentShape(Rectangle())
    }

    private var localOptionsMenu: some View {
        LAAChromeIconMenu(systemName: "ellipsis", label: AppLocalization.string("Folder Menu"), identifier: "laa.brain.localOptions") {
            Button("Tags") { localMode = 2; selectedTag = nil }.accessibilityIdentifier("laa.brain.filter.tags")
            Button("Gallery") { localMode = 4 }.accessibilityIdentifier("laa.brain.filter.gallery")
            if rootRows.hasConflicts { Button("Conflicts") { localMode = 3 } }
            Divider()
            Button { setFolderSort(.name) } label: {
                if folderSort == .name { Label { Text(verbatim: "名前順") } icon: { Image(systemName: "checkmark") } }
                else { Text(verbatim: "名前順") }
            }
            .accessibilityIdentifier("laa.brain.sort.name")
            Button { setFolderSort(.updated) } label: {
                if folderSort == .updated { Label { Text(verbatim: "更新順") } icon: { Image(systemName: "checkmark") } }
                else { Text(verbatim: "更新順") }
            }
            .accessibilityIdentifier("laa.brain.sort.updated")
            if !laaDesktop && local.isReady {
                Divider()
                Button("Choose Folder") { chooseFolder = true }
                if hasRecoveryItems { recoveryAction }
                Button("Use Mac") {
                    do { try local.disconnect(); showMacSource = true; path = []; query = "" }
                    catch { localError = LAABrainVaultError.unreadable.message }
                }
            }
        }
    }

    private func localErrorText(_ message: String) -> some View {
        Text(verbatim: message).laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
    }

    private var recoveryAction: some View {
        Button("Recovery", systemImage: "clock.arrow.circlepath") { showRecovery = true }
            .accessibilityIdentifier("laa.brain.recovery.open")
    }

    nonisolated static func hasRecoveryEntries(root: URL, journal: LAABrainSaveJournal = LAABrainSaveJournal()) -> Bool {
        do {
            let catalogue = try journal.catalogue(vault: LAABrainSaveJournal.vaultID(root))
            return !catalogue.notes.isEmpty || catalogue.unreadable > 0
        } catch {
            return false
        }
    }

    @MainActor private func refreshRecoveryAvailability() async {
        guard local.isReady, let root = try? local.snapshot() else {
            hasRecoveryItems = false
            return
        }
        let hasRecovery = await Task.detached(priority: .utility) {
            Self.hasRecoveryEntries(root: root)
        }.value
        guard (try? local.snapshot()) == root else { return }
        hasRecoveryItems = hasRecovery
    }

    private var sourceSelector: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x2) {
            HStack {
                Label { Text(verbatim: local.isSelected ? LAACopy.Brain.localFolder : LAACopy.Brain.macConnection) }
                    icon: { Image(systemName: local.isSelected ? "folder" : "desktopcomputer") }
                    .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                Spacer()
                Button { chooseFolder = true } label: {
                    Text(verbatim: local.isSelected ? LAACopy.Brain.changeFolder : LAACopy.Brain.chooseFolder)
                        .laaTextStyle(.secondary)
                        .laaControlHitTarget()
                }
                .accessibilityIdentifier("laa.brain.chooseFolder")
            }
            if local.isSelected {
                Button {
                    do { try local.disconnect(); localError = nil; path = []; query = ""; selectedTag = nil }
                    catch { localError = LAABrainVaultError.unreadable.message }
                } label: {
                    Text(verbatim: LAACopy.Brain.useMac)
                        .laaTextStyle(.secondary)
                        .laaControlHitTarget()
                }
                .accessibilityIdentifier("laa.brain.useMac")
            }
        }
    }

    private var localAccessView: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x2) {
            #if targetEnvironment(macCatalyst)
            if local.location == nil {
                Text(verbatim: "Brain または HQ を選んでください。")
            } else {
                Text(verbatim: LAABrainVaultError.access.message).foregroundStyle(LAAColor.attention)
                Button("フォルダを選ぶ") { chooseFolder = true }.laaGlassButton(prominent: true)
            }
            #else
            Text(verbatim: LAABrainVaultError.access.message).foregroundStyle(LAAColor.attention)
            Button("フォルダを選ぶ") { chooseFolder = true }.laaGlassButton(prominent: true)
            #endif
        }
    }

    private var heading: some View {
        LAATabHeaderRow(title: LAACopy.Brain.title, identifier: "laa.brain.title") {
            if LAABrainPhoneLifecycle.showsHeaderActions(behindSettingsCard: behindSettingsCard) {
                HStack(spacing: LAAButtonMetrics.clusterSpacing) {
                    if local.isReady { localOptionsMenu }
                    LAAChromeIconButton(systemName: "arrow.clockwise", label: LAACopy.Studio.refresh, identifier: "laa.brain.refresh") {
                        Task { await load() }
                    }
                    .disabled(isLoading || (!local.isReady && remoteScope == nil))
                    if local.isReady {
                        LAAChromeIconButton(systemName: "plus", label: LAACopy.Brain.newNote, identifier: "laa.brain.create") {
                            localCreate = LAABrainLocalCreateTarget(
                                parent: LAABrainHierarchy.inboxParent(in: folderPaths),
                                kind: .note,
                                ensureParent: true
                            )
                        }
                    } else if !local.isSelected && allowsRemoteSource && LAABrainData.available(bridge) {
                        LAAChromeIconButton(systemName: "plus", label: LAACopy.Brain.newNote, identifier: "laa.brain.create") {
                            showCreate = true
                        }
                    }
                }
                .fixedSize()
            }
        }
    }

    private var browser: some View {
        VStack(alignment: .leading, spacing: LAASpacing.section) {
            LAASearchField(placeholder: LAACopy.Brain.search, text: $query,
                           identifier: "laa.brain.search", focus: $searchFocused)
            if showsRemoteListing, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { searchResults }
            else if let listError, activeRemoteScope == remoteScope {
                failure(listError, showsCached: showsRemoteListing && !files.isEmpty, refreshing: isLoading)
                if showsRemoteListing, !files.isEmpty { noteHome }
            } else if showsRemoteListing {
                if laaDesktop && desktopFolderOpen { desktopFolderBrowser } else { noteHome }
            }
            else { skeletonRows }
        }.foregroundStyle(LAAColor.text)
    }

    private var conflictBrowser: some View {
        let conflicts = files.filter { $0.conflictOriginalPath != nil }
        let conflictPaths = Set(conflicts.map(\.path))
        let firstConflictIDByOriginalPath = conflicts.reduce(into: [String: String]()) { map, conflict in
            guard let originalPath = conflict.conflictOriginalPath,
                  !conflictPaths.contains(originalPath),
                  map[originalPath] == nil else { return }
            map[originalPath] = conflict.id
        }
        return VStack(alignment: .leading, spacing: LAASpacing.x3) {
            sectionHeading("競合")
            Text(verbatim: "両方の内容が残っています。見比べて残す内容を選んでください。")
                .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
            ForEach(conflicts) { conflict in
                VStack(alignment: .leading, spacing: LAASpacing.x1) {
                    Text(verbatim: "Conflict Copy").laaTextStyle(.section).foregroundStyle(LAAColor.attention)
                    noteLink(conflict)
                    if let original = files.first(where: { $0.path == conflict.conflictOriginalPath }) {
                        let assignsID = firstConflictIDByOriginalPath[original.path] == conflict.id
                        Text(verbatim: "Original Note").laaTextStyle(.section).foregroundStyle(LAAColor.secondaryText)
                        noteLink(original, assignsScrollID: assignsID)
                    } else {
                        Text(verbatim: "元のノートが見つかりません。").laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                    }
                }
            }
        }
    }

    private func sectionHeading(_ title: String) -> some View {
        Text(verbatim: title).laaTextStyle(.section).fontWeight(.semibold)
            .foregroundStyle(LAAColor.text).accessibilityAddTraits(.isHeader)
    }

    private var connectionView: some View {
        LAABridgeConnectPrompt(identifier: "laa.bridge.openPairing") { showPairing = true }
    }

    @ViewBuilder private var galleryBrowser: some View {
        if isIndexing { ProgressView(LAACopy.Brain.indexing) }
        else if let index {
            LAABrainGalleryView(index: index, files: files, local: local) { open(.note($0)) }
        }
    }

    @ViewBuilder private var tagBrowser: some View {
        if isIndexing { ProgressView(LAACopy.Brain.indexing) }
        else if let selectedTag {
            Button { self.selectedTag = nil } label: {
                Label { Text(verbatim: LAACopy.Brain.back) } icon: { Image(systemName: "chevron.left") }
                    .foregroundStyle(LAAColor.link)
                    .laaControlHitTarget()
            }
            .buttonStyle(.plain)
            sectionHeading("#" + selectedTag)
            ForEach(index?.files(tag: selectedTag) ?? []) { noteLink($0) }
        } else if let index, !index.tags.isEmpty {
            sectionHeading(LAACopy.Brain.tags)
            ForEach(index.tags, id: \.self) { tag in
                Button { selectedTag = tag } label: {
                    Text(verbatim: "#" + tag)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .laaControlHitTarget()
                }
                .buttonStyle(.plain).foregroundStyle(LAAColor.link)
            }
        } else {
            Text(verbatim: "タグはありません。").foregroundStyle(LAAColor.secondaryText)
        }
        if let index, index.unreadableCount > 0 {
            Text(verbatim: "\(index.unreadableCount) notes could not be indexed.")
                .laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
        }
    }

    @ViewBuilder private func folderDestination(_ folder: String) -> some View {
        if (!local.isReady && folder.caseInsensitiveCompare("HQ") == .orderedSame)
            || (local.isReady && LAABrainHierarchy.isMissingContainer(folder, in: folderPaths)) {
            ZStack {
                LAAColor.background.ignoresSafeArea()
                VStack(alignment: .leading, spacing: LAASpacing.x3) {
                    LAABrainDesktopBreadcrumb(folder: folder, rootName: "Doc") { parent in
                        if parent.isEmpty { path = []; return }
                        path = LAABrainHierarchy.routePath(to: parent)
                    }
                    Text(verbatim: "BrainとHQを表示するには、両方が入ったフォルダ（このiPhone内の「LAA」）を選択してください。")
                        .laaTextStyle(.body)
                        .foregroundStyle(LAAColor.text)
                    Button { chooseFolder = true } label: { Text(verbatim: LAACopy.Brain.chooseFolder) }
                        .buttonStyle(.laaPrimary)
                        .accessibilityIdentifier("laa.brain.chooseFolder")
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, LAACanvas.iphone.margin)
                .padding(.vertical, LAASpacing.x2)
                .laaPageWidth()
            }
        } else {
            let children = folderNames(folder)
            let notes = folderNotes(folder)
            List {
                HStack(alignment: .center, spacing: LAASpace.s8) {
                    LAABrainDesktopBreadcrumb(folder: folder, rootName: folder.isEmpty ? (local.rootName?.caseInsensitiveCompare("HQ") == .orderedSame ? "HQ" : "Brain") : "Doc") { parent in
                        if parent.isEmpty { path = []; return }
                        path = LAABrainHierarchy.routePath(to: parent)
                    }
                    folderSortToggle
                }
                .listRowInsets(EdgeInsets(top: LAASpacing.x1, leading: LAACanvas.iphone.margin,
                                          bottom: LAASpacing.x1, trailing: LAACanvas.iphone.margin))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

                if let message = localError ?? docLinkMessage {
                    localErrorText(message)
                        .listRowInsets(EdgeInsets(top: LAASpacing.x1, leading: LAACanvas.iphone.margin,
                                                  bottom: LAASpacing.x1, trailing: LAACanvas.iphone.margin))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }

                if local.isReady && children.isEmpty && notes.isEmpty && !isLoading {
                    Text(verbatim: "このフォルダは空です。右上の＋から作成できます。")
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.secondaryText)
                        .accessibilityIdentifier("laa.brain.emptyFolder")
                        .listRowInsets(EdgeInsets(top: LAASpacing.x2, leading: LAACanvas.iphone.margin,
                                                  bottom: LAASpacing.x2, trailing: LAACanvas.iphone.margin))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }

                ForEach(children, id: \.self) { name in
                    folderListRow(name, parent: folder)
                }
                ForEach(notes) { file in
                    noteListRow(file)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(LAAColor.background.ignoresSafeArea())
            .environment(\.defaultMinListRowHeight, LAACanvas.iphone.rowMinHeight)
            .refreshable { await load() }
        }
    }

    @ViewBuilder private func folderListRow(_ name: String, parent: String) -> some View {
        let child = parent.isEmpty ? name : parent + "/" + name
        let target = LAABrainItemTarget.folder(path: child, name: name)
        Button { open(.folder(child)) } label: {
            HStack(spacing: LAASpacing.x3) {
                Image(systemName: "folder").foregroundStyle(LAAColor.link)
                Text(verbatim: name).laaTextStyle(.body).foregroundStyle(LAAColor.text)
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward")
                    .font(.system(size: LAAType.canvas.label, weight: .semibold))
                    .foregroundStyle(LAAColor.secondaryText)
            }
            .frame(maxWidth: .infinity, minHeight: LAACanvas.iphone.rowMinHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("laa.brain.folder.\(child)")
        .listRowInsets(EdgeInsets(top: 0, leading: LAACanvas.iphone.margin, bottom: 0, trailing: LAACanvas.iphone.margin))
        .listRowBackground(Color.clear)
        .listRowSeparatorTint(LAAColor.separator)
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        .contextMenu { itemContextMenu(target) }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) { itemSwipeActions(target) }
        .accessibilityActions {
            itemPinButton(target)
            if local.isReady {
                Button { renameTarget = target } label: { Text(verbatim: "名前を変更") }
                Button(role: .destructive) { deleteTarget = target } label: { Text(verbatim: "削除") }
            }
        }
    }

    @ViewBuilder private func noteListRow(_ file: LAABrainFile) -> some View {
        let reference = LAABrainReference(file: file, includeInbox: includeInbox)
        let target = LAABrainItemTarget.note(file)
        Button { open(.note(reference)) } label: {
            noteRowContent(file)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("laa.brain.note")
        .listRowInsets(EdgeInsets(top: 0, leading: LAACanvas.iphone.margin, bottom: 0, trailing: LAACanvas.iphone.margin))
        .listRowBackground(Color.clear)
        .listRowSeparatorTint(LAAColor.separator)
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        .contextMenu {
            if local.isReady { itemContextMenu(target) }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if local.isReady { itemSwipeActions(target) }
        }
        .accessibilityActions {
            if local.isReady {
                Button { renameTarget = target } label: { Text(verbatim: "名前を変更") }
                Button { togglePin(file.path) } label: {
                    Text(verbatim: pins.contains(file.path) ? LAACopy.Brain.unpin : LAACopy.Brain.pin)
                }
                Button(role: .destructive) { deleteTarget = target } label: { Text(verbatim: "削除") }
            }
        }
    }

    @ViewBuilder private func itemSwipeActions(_ target: LAABrainItemTarget) -> some View {
        if local.isReady {
            Button(role: .destructive) { deleteTarget = target } label: {
                Label { Text(verbatim: "削除") } icon: { Image(systemName: "trash") }
            }
            .disabled(deleting)
            .accessibilityIdentifier(target.isFolder ? "laa.brain.folder.delete" : "laa.brain.note.delete")
            Button { renameTarget = target } label: {
                Label { Text(verbatim: "名前を変更") } icon: { Image(systemName: "pencil") }
            }
            .tint(LAAColor.link)
            .disabled(deleting)
            .accessibilityIdentifier(target.isFolder ? "laa.brain.folder.rename" : "laa.brain.note.rename")
        }
        itemPinButton(target).tint(LAAColor.link)
    }

    @ViewBuilder private func itemContextMenu(_ target: LAABrainItemTarget) -> some View {
        itemPinButton(target)
        if local.isReady {
            Button { renameTarget = target } label: {
                Label { Text(verbatim: "名前を変更") } icon: { Image(systemName: "pencil") }
            }
            .disabled(deleting)
            Divider()
            Button(role: .destructive) { deleteTarget = target } label: {
                Label { Text(verbatim: "削除") } icon: { Image(systemName: "trash") }
            }
            .disabled(deleting)
        }
    }

    private func itemPinButton(_ target: LAABrainItemTarget) -> some View {
        let key = target.isFolder ? target.path + "/" : target.path
        let pinned = pins.contains(key)
        return Button { togglePin(key) } label: {
            Label { Text(verbatim: pinned ? LAACopy.Brain.unpin : LAACopy.Brain.pin) }
                icon: { Image(systemName: pinned ? "pin.slash" : "pin") }
        }
        .accessibilityIdentifier(target.isFolder ? "laa.brain.folder.pin" : "laa.brain.note.pin")
    }

    private func noteRowContent(_ file: LAABrainFile) -> some View {
        HStack(alignment: .top, spacing: LAASpacing.x4) {
            Image(systemName: "doc.text").foregroundStyle(LAAColor.link)
            VStack(alignment: .leading, spacing: LAASpacing.x1) {
                Text(verbatim: LAADateText.noteTitle(file.title)).laaTextStyle(.body).foregroundStyle(LAAColor.text)
                if !local.isReady { Text(verbatim: file.path).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText) }
                if file.conflictOriginalPath != nil { Text(verbatim: local.isReady ? "Conflict Copy" : "Sync conflict").laaTextStyle(.secondary).foregroundStyle(LAAColor.attention) }
                if file.unreadable != nil { Text(verbatim: "本文を読み込めません").laaTextStyle(.secondary).foregroundStyle(LAAColor.attention) }
            }
            Spacer(minLength: 0)
            if folderSort == .updated, let badge = LAABrainHierarchy.updatedBadge(for: file.modifiedAt) {
                Text(verbatim: badge)
                    .laaTextStyle(.note)
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.secondaryText)
                    .lineLimit(1)
            } else if !local.isReady, let date = MessageTimestampFormatter.date(from: file.modifiedAt) {
                Text(verbatim: LAADateText.string(date, .monthDay)).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
            }
        }
        .padding(.vertical, LAASpacing.x2)
        .frame(maxWidth: .infinity, minHeight: LAACanvas.iphone.rowMinHeight, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var deleteDialogTitle: String {
        guard let target = deleteTarget else { return "" }
        return target.isFolder
            ? "フォルダ「\(target.displayName)」を削除しますか？"
            : "「\(target.displayName)」を削除しますか？"
    }

    @MainActor private func applyRename(target: LAABrainItemTarget, destination: String, root: URL) {
        let updated = LAABrainHierarchy.updatedPins(pins, renamingItem: target.path, to: destination, isFolder: target.isFolder)
        if updated != pins {
            do {
                try LAABrainPins.save(updated, root: root)
                pins = updated
            } catch { localError = "ピンを保存できませんでした。" }
        }
        if target.isFolder {
            path = LAABrainHierarchy.updatedRoutePath(path, renamingFolder: target.path, to: destination)
        }
        if laaDesktop {
            let next = LAABrainDesktopNavigation.reconcileRename(
                folder: desktopFolder,
                folderOpen: desktopFolderOpen,
                selection: desktopSelection,
                oldPath: target.path,
                newPath: destination,
                isFolder: target.isFolder
            )
            desktopFolder = next.folder
            desktopFolderOpen = next.folderOpen
            desktopSelection = next.selection
        }
    }

    @MainActor private func performDelete(_ target: LAABrainItemTarget) async {
        guard !deleting, let root = try? local.snapshot() else { return }
        deleting = true
        localError = nil
        let sourcePath = target.path
        let isFolder = target.isFolder
        do {
            _ = try await Task.detached(priority: .userInitiated) {
                if isFolder {
                    return try LAABrainFolderStore.trashFolder(root: root, path: sourcePath)
                } else {
                    return try LAABrainFolderStore.trashNote(root: root, path: sourcePath)
                }
            }.value
            let updated = LAABrainHierarchy.updatedPins(pins, removingItem: sourcePath, isFolder: isFolder)
            if updated != pins {
                try? LAABrainPins.save(updated, root: root)
                pins = updated
            }
            if isFolder {
                path = LAABrainHierarchy.updatedRoutePath(path, removingFolder: sourcePath)
            }
            if laaDesktop {
                let next = LAABrainDesktopNavigation.reconcileDelete(
                    folder: desktopFolder,
                    folderOpen: desktopFolderOpen,
                    selection: desktopSelection,
                    removedPath: sourcePath,
                    isFolder: isFolder
                )
                desktopFolder = next.folder
                desktopFolderOpen = next.folderOpen
                desktopSelection = next.selection
            }
            deleting = false
            await load()
        } catch LAABrainSaveCoordinator.SaveError.pendingRecovery {
            deleting = false
            localError = "未完了の保存履歴があります。先に復元履歴を確認してください。"
        } catch LAABrainSaveCoordinator.SaveError.sourceChanged {
            deleting = false
            localError = "別の変更があります。読み込み直してからやり直してください。"
        } catch {
            deleting = false
            localError = isFolder ? "フォルダを削除できませんでした。" : "ノートを削除できませんでした。"
        }
    }

    @ViewBuilder private func folderLink(_ name: String, parent: String) -> some View {
        let child = parent.isEmpty ? name : parent + "/" + name
        if let desktop = desktopActions {
            LAABrainDesktopFolderRow(name: name) { desktop.openFolder(child) }
                .accessibilityIdentifier("laa.brain.folder.\(child)")
                .contextMenu { itemContextMenu(.folder(path: child, name: name)) }
        } else {
            NavigationLink(value: LAABrainRoute.folder(child)) {
                HStack(spacing: LAASpacing.x3) {
                    Image(systemName: "folder").foregroundStyle(LAAColor.link)
                    Text(verbatim: name).laaTextStyle(.body).foregroundStyle(LAAColor.text)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: LAACanvas.iphone.rowMinHeight, alignment: .leading)
                .overlay(alignment: .bottom) { Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule) }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("laa.brain.folder.\(child)")
            .contextMenu { itemContextMenu(.folder(path: child, name: name)) }
        }
    }

    private func folderNames(_ folder: String) -> [String] {
        let names: [String]
        if local.isReady {
            let prefix = folder.isEmpty ? "" : folder + "/"
            names = folderPaths.compactMap { candidate -> String? in
                guard candidate.hasPrefix(prefix) else { return nil }
                let remainder = String(candidate.dropFirst(prefix.count))
                return remainder.isEmpty || remainder.contains("/") ? nil : remainder
            }
        } else {
            names = LAABrainPaths.folders(in: files, parent: folder)
        }
        let visible = Self.visibleFolderNames(names, parent: folder)
        return LAABrainHierarchy.sortedFolderNames(visible, parent: folder, files: files, by: folderSort)
    }

    static func visibleFolderNames(_ names: [String], parent: String) -> [String] {
        guard parent.isEmpty || parent == "Brain" else { return names }
        return names.filter { $0 != LAABrainDailyNote.folder }
    }

    private func folderNotes(_ folder: String) -> [LAABrainFile] {
        LAABrainHierarchy.sortedFiles(files.filter { $0.folder == folder }, by: folderSort)
    }

    @ViewBuilder private func folderContents(_ folder: String, excluding excluded: Set<String> = []) -> some View {
        let children = folderNames(folder)
        let notes = folderNotes(folder).filter { !excluded.contains($0.path) }
        if local.isReady && children.isEmpty && notes.isEmpty && !isLoading {
            Text("このフォルダは空です。右上の＋から作成できます。")
                .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                .accessibilityIdentifier("laa.brain.emptyFolder")
        }
        ForEach(children, id: \.self) { name in folderLink(name, parent: folder) }
        ForEach(notes) { file in noteLink(file) }
    }

    @ViewBuilder private func noteLink(_ file: LAABrainFile, assignsScrollID: Bool = true) -> some View {
        let reference = LAABrainReference(file: file, includeInbox: includeInbox)
        if let desktop = desktopActions {
            let row = LAABrainDesktopNoteRow(
                file: file, isSelected: desktop.selectedPath == file.path,
                showsPath: !local.isReady, isPinned: pins.contains(file.path),
                updatedLabel: folderSort == .updated ? LAABrainHierarchy.updatedBadge(for: file.modifiedAt) : nil,
                open: { desktop.select(reference) },
                togglePin: { togglePin(file.path) },
                rename: local.isReady ? { renameTarget = .note(file) } : nil,
                delete: local.isReady ? { deleteTarget = .note(file) } : nil,
                actionsDisabled: deleting
            )
            if assignsScrollID {
                row.id(LAABrainDesktopNavigation.rowScrollID(for: file.path))
            } else {
                row
            }
        } else {
            NavigationLink(value: LAABrainRoute.note(reference)) {
                noteRowContent(file)
                    .overlay(alignment: .bottom) { Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule) }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("laa.brain.note")
            .contextMenu {
                if local.isReady { itemContextMenu(.note(file)) }
            }
        }
    }

    @ViewBuilder private var searchResults: some View {
        if let searchError { failure(searchError) }
        else if isSearching || (local.isReady && isIndexing) { ProgressView().accessibilityLabel(Text(verbatim: "Searching")) }
        else if hits.isEmpty { Text(verbatim: "検索結果はありません。").foregroundStyle(LAAColor.secondaryText) }
        else {
            let firstHitIDByPath = hits.reduce(into: [String: LAABrainHit.ID]()) { map, hit in
                if map[hit.path] == nil { map[hit.path] = hit.id }
            }
            Text(verbatim: "Search Results").laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
            ForEach(hits) { hit in
                if let desktop = desktopActions {
                    let row = Button { desktop.select(LAABrainReference(path: hit.path, includeInbox: includeInbox)) } label: {
                        VStack(alignment: .leading, spacing: LAASpacing.x1) {
                            Text(verbatim: hit.path).laaTextStyle(.body).fontWeight(.semibold).foregroundStyle(LAAColor.text)
                            if !hit.section.isEmpty { Text(verbatim: hit.section).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText) }
                            Text(verbatim: hit.text).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText).lineLimit(4)
                        }
                        .padding(.horizontal, LAASpacing.x3)
                        .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumRowHeight, alignment: .leading)
                        .background(desktop.selectedPath == hit.path ? LAAColor.selectionFill : Color.clear,
                                    in: RoundedRectangle(cornerRadius: LAASpacing.x2))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityIdentifier("laa.brain.searchResult")
                        .help(hit.path)
                    if firstHitIDByPath[hit.path] == hit.id {
                        row.id(LAABrainDesktopNavigation.rowScrollID(for: hit.path))
                    } else {
                        row
                    }
                } else {
                    NavigationLink(value: LAABrainRoute.note(LAABrainReference(path: hit.path, includeInbox: includeInbox))) {
                        VStack(alignment: .leading, spacing: LAASpacing.x1) {
                            Text(verbatim: hit.path).laaTextStyle(.body).fontWeight(.semibold).foregroundStyle(LAAColor.text)
                            if !hit.section.isEmpty { Text(verbatim: hit.section).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText) }
                            Text(verbatim: hit.text).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText).lineLimit(4)
                        }.frame(maxWidth: .infinity, minHeight: LAASpacing.minimumRowHeight, alignment: .leading)
                    }.buttonStyle(.plain).accessibilityIdentifier("laa.brain.searchResult")
                }
            }
        }
        if local.isReady, let index, index.unreadableCount > 0 {
            Text(verbatim: "\(index.unreadableCount) notes could not be indexed.")
                .laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
        }
    }

    @MainActor private func togglePin(_ path: String) {
        do {
            var updated = pins
            if updated.contains(path) { updated.remove(path) } else { updated.insert(path) }
            try LAABrainPins.save(updated, root: local.isReady ? local.snapshot() : nil)
            pins = updated
            rootRows = .init(files: files, folders: folderPaths, pins: updated)
        } catch { localError = "ピンを保存できませんでした。" }
    }

    private func failure(_ error: LAABridgeError, showsCached: Bool = false, refreshing: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: LAASpace.s8) {
            Group {
                if error.isConnectionInterrupted && showsCached {
                    LAAReconnectNotice(active: refreshing)
                } else {
                    Label { Text(verbatim: error == .forbidden ? LAACopy.Brain.ownerPermissionRequired : error.japaneseText) } icon: {
                        Image(systemName: "triangle.fill").imageScale(.small)
                    }
                    .foregroundStyle(LAAColor.attention)
                }
            }
            .accessibilityIdentifier(error == .forbidden ? "laa.brain.ownerPermission" : "laa.brain.readError")
            Button { Task { if query.isEmpty { await load() } else { await search() } } } label: {
                Text(verbatim: LAACopy.Brain.retry).fontWeight(.semibold).foregroundStyle(LAAColor.link)
                    .laaControlHitTarget()
            }
            .buttonStyle(.plain)
            .disabled(refreshing)
        }
    }

    private func clearRemotePresentation() {
        files = []; folderPaths = []; rootRows = .init(); hits = []; searchError = nil; loadedSource = nil
        path = []; desktopSelection = nil; desktopFolder = ""; desktopFolderOpen = false; autoEditPath = nil
        query = ""; showCreate = false; isSearching = false
    }

    private func synchronizeRemote(_ scope: BrainRemoteScope?) {
        guard activeRemoteScope != scope else { return }
        activeRemoteScope = scope
        if !local.isSelected { clearRemotePresentation(); listError = nil; isLoading = false }
        if let docLinkRoute, Date().timeIntervalSince(docLinkRoute.at) < 5 { showBrainRoute(docLinkRoute.route) }
    }

    @MainActor private func load() async {
        if local.isSelected {
            let selectedRoot = try? local.snapshot()
            let loadRevision = local.revision
            let targetSource = BrainLoadedSource.local(local.location)
            if loadedSource != targetSource { files = []; folderPaths = []; pins = []; rootRows = .init(); loadedLocalRevision = nil }
            listError = nil; localReadFailed = false; isLoading = true; isIndexing = false
            do {
                let root = try local.snapshot()
                let (listing, hasRecovery) = try await Task.detached(priority: .userInitiated) {
                    (try LAABrainVaultIO.listing(root: root), Self.hasRecoveryEntries(root: root))
                }.value
                try Task.checkCancellation()
                guard (try? local.snapshot()) == root else { return }
                let result = listing.files
                files = result; folderPaths = listing.folders; loadedSource = targetSource
                hasRecoveryItems = hasRecovery; isLoading = false; localError = nil; isIndexing = true
                do { pins = try LAABrainPins.load(root: root) }
                catch { localError = "ピンを読み込めませんでした。" }
                rootRows = .init(files: result, folders: listing.folders, pins: pins)
                let job = Task.detached(priority: .utility) {
                    LAABrainIndex(files: result) { path in try LAABrainVaultIO.note(root: root, path: path).text }
                }
                let built = await withTaskCancellationHandler(operation: { await job.value }, onCancel: { job.cancel() })
                try Task.checkCancellation()
                guard (try? local.snapshot()) == root else { return }
                index = built; indexRevision += 1; isIndexing = false; loadedLocalRevision = loadRevision
            } catch is CancellationError {
                isLoading = false; isIndexing = false
                return
            }
            catch {
                guard selectedRoot == (try? local.snapshot()) else { return }
                localError = (error as? LAABrainVaultError)?.message ?? LAABrainVaultError.unreadable.message
                localReadFailed = true; isLoading = false; isIndexing = false
            }
            return
        }
        index = nil; isIndexing = false; hasRecoveryItems = false; loadedLocalRevision = nil
        do { pins = try LAABrainPins.load(root: nil) }
        catch { localError = "ピンを読み込めませんでした。" }
        let scope = remoteScope
        synchronizeRemote(scope)
        guard let scope else { return }
        let targetSource = BrainLoadedSource.remote(scope)
        if loadedSource != targetSource { clearRemotePresentation(); listError = nil }
        isLoading = true
        do {
            var result: [LAABrainFile] = []
            var cursor: String?
            var seen = Set<String>()
            repeat {
                var params = [URLQueryItem(name: "limit", value: "200")]
                if let cursor { params.append(URLQueryItem(name: "cursor", value: cursor)) }
                guard let route = LAABrainPaths.request("/v1/brain/files", items: params, includeInbox: scope.inbox) else { throw LAABridgeError.invalidResponse }
                let page: LAABrainPage = try await LAABrainData.read(route, bridge: bridge)
                try Task.checkCancellation()
                guard remoteScope == scope else { return }
                result.append(contentsOf: page.items)
                cursor = page.nextCursor
                if let cursor, !seen.insert(cursor).inserted || seen.count > 100 { throw LAABridgeError.invalidResponse }
            } while cursor != nil
            let remoteFolders = LAABrainHierarchy.folderPaths(for: result)
            files = result; folderPaths = remoteFolders; loadedSource = targetSource; listError = nil; isLoading = false
            rootRows = .init(files: result, folders: remoteFolders, pins: pins)
        } catch is CancellationError {
            isLoading = false
            return
        }
        catch {
            guard !Task.isCancelled, remoteScope == scope else { return }
            let failure = (error as? LAABridgeError) ?? .invalidResponse
            if loadedSource != targetSource || failure != .networkUnreachable { clearRemotePresentation() }
            listError = failure; isLoading = false
        }
    }

    @MainActor private func search() async {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if local.isSelected {
            hits = []; searchError = nil
            guard !term.isEmpty, local.isReady else { isSearching = false; return }
            guard let index, !isIndexing, let root = try? local.snapshot() else { isSearching = false; return }
            let searchIndexRevision = indexRevision
            isSearching = true
            do {
                try await Task.sleep(for: .milliseconds(350))
                let results = await Task.detached(priority: .userInitiated) { index.search(term) }.value
                try Task.checkCancellation()
                guard (try? local.snapshot()) == root, searchIndexRevision == indexRevision,
                      term == query.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
                hits = results; isSearching = false
            } catch is CancellationError { return }
            catch { localError = LAABrainVaultError.unreadable.message; isSearching = false }
            return
        }
        guard let scope = remoteScope, showsRemoteListing, !term.isEmpty else { hits = []; searchError = nil; isSearching = false; return }
        hits = []; searchError = nil; isSearching = true
        do {
            try await Task.sleep(for: .milliseconds(350))
            guard let route = LAABrainPaths.request("/v1/brain/search", items: [URLQueryItem(name: "q", value: term), URLQueryItem(name: "k", value: "50")], includeInbox: scope.inbox) else { throw LAABridgeError.invalidResponse }
            let result: LAABrainSearch = try await LAABrainData.read(route, bridge: bridge)
            try Task.checkCancellation()
            guard remoteScope == scope, showsRemoteListing, term == query.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            hits = result.results; isSearching = false
        } catch is CancellationError { return }
        catch {
            guard !Task.isCancelled, remoteScope == scope, showsRemoteListing else { return }
            let failure = (error as? LAABridgeError) ?? .invalidResponse
            if failure == .forbidden || failure == .unauthorized || failure == .revoked {
                clearRemotePresentation(); listError = failure
            } else { searchError = failure }
            isSearching = false
        }
    }
}
#endif
