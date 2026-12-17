#if LAA_BUILD
import LAAKit
import SwiftUI

private struct LAADriveSelection: Hashable, Identifiable {
    let account: LAADriveAccountID
    let entry: LAADriveListingItem
    let images: [LAADriveItem]
    var poster: UIImage? = nil
    var id: String { "\(account.rawValue):\(entry.id)" }
}

struct LAADriveAccountsRefreshKey: Equatable, Sendable {
    let active: Bool
    let bridgeRevision: Int
    let driveRevision: Int
    let driveAvailable: Bool
}

struct LAAAssetsView: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaWindowOnScreen) private var windowOnScreen
    @Environment(\.laaTabActive) private var laaTabActive
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    let onRequestSettings: () -> Void
    @State private var showUpload = false
    @State private var uploadFolderID: String?
    @State private var driveRevision = 0
    @State private var driveLayoutToggle = 0
    @State private var driveIsGrid = true
    @State private var driveAccount: LAADriveAccountID = .workspace
    @State private var driveAccounts: [LAADriveAccountSummary] = []
    @State private var driveAccountsLoadedStamp: String?
    @State private var section: LAAStudioHomeView.Section
    @State private var atelier = LAAAtelierSession()
    @ObservedObject private var linkRequest = LAAWorkLinkRequest.shared
    @Environment(\.laaTabBarVisible) private var tabBarVisible
    private let isActive: Bool
    @State private var showPairing = false
    @State private var selected: LAADriveSelection?
    @State private var thumbnailCache = LAADriveThumbnailCache(diskDirectory: LAADriveThumbnailCache.defaultDirectory())
    @State private var folderTask: Task<Void, Never>?
    @State private var folderPlan: LAADriveOfflineFolderPlan?
    @State private var confirmFolder = false
    @State private var folderMessage: String?
    @Environment(\.laaDesktop) private var laaDesktop
    @Environment(\.laaBehindSettingsCard) private var behindSettingsCard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var desktopSelected: LAADriveSelection?
    @State private var deepLinkTask: Task<Void, Never>?
    @State private var deepLinkTrailTask: Task<Void, Never>?
    @State private var deepLinkTrail: [LAADriveListingItem]?
    @State private var deepLinkToken: UInt64 = 0
    @State private var deepLinkExternalURL: URL?
    @State private var deepLinkFailed = false
    @State private var preserveSelectionOnAccountChange = false
    @State private var requestedLibraryID: String?
    @State private var studioNavigationDepth = 1

    init(onRequestSettings: @escaping () -> Void, initialSection: LAAStudioHomeView.Section = .atelier, isActive: Bool = true) {
        self.onRequestSettings = onRequestSettings
        self.isActive = isActive
        _section = State(initialValue: initialSection)
    }

    nonisolated static func isStudioDetailNavigationActive(
        navigationStackDepth: Int,
        hasRequestedLibrary: Bool = false
    ) -> Bool {
        navigationStackDepth > 1 || hasRequestedLibrary
    }

    nonisolated static func allowsSubTabEdgeSwipe(
        isActive: Bool,
        tabActive: Bool,
        desktop: Bool,
        behindSettingsCard: Bool,
        hasDriveSelection: Bool,
        hasStudioDetailNavigation: Bool,
        showUpload: Bool,
        showPairing: Bool,
        confirmFolder: Bool = false
    ) -> Bool {
        isActive
            && tabActive
            && !desktop
            && !behindSettingsCard
            && !hasDriveSelection
            && !hasStudioDetailNavigation
            && !showUpload
            && !showPairing
            && !confirmFolder
    }

    nonisolated static func shouldFetchDriveAccounts(
        scenePhase: ScenePhase,
        isOnScreen: Bool,
        desktop: Bool,
        isActive: Bool,
        tabActive: Bool,
        driveAvailable: Bool,
        loadedStamp: String?,
        currentStamp: String
    ) -> Bool {
        guard driveAvailable, loadedStamp != currentStamp else { return false }
        return LAAAppActivityState.shouldPoll(
            scenePhase: scenePhase,
            isOnScreen: isOnScreen,
            desktop: desktop,
            tabActive: isActive && tabActive
        )
    }

    private var driveAccountsStamp: String {
        "\(bridge.revision)|\(driveRevision)"
    }

    private var driveAccountsRefreshKey: LAADriveAccountsRefreshKey {
        let driveAvailable = LAADriveData.available(bridge)
        let active = LAAAppActivityState.shouldPoll(
            scenePhase: scenePhase,
            isOnScreen: windowOnScreen,
            desktop: laaDesktop,
            tabActive: isActive && laaTabActive
        )
        return LAADriveAccountsRefreshKey(
            active: active,
            bridgeRevision: bridge.revision,
            driveRevision: driveRevision,
            driveAvailable: driveAvailable
        )
    }

    var body: some View {
        LAAStudioHomeView(
            section: $section,
            isActive: isActive,
            atelier: atelier,
            requestedLibraryID: $requestedLibraryID,
            canReloadDrive: LAADriveData.available(bridge),
            onReloadDrive: { driveRevision &+= 1 },
            driveIsGrid: driveIsGrid,
            showsDriveLayoutToggle: !behindSettingsCard,
            onToggleDriveLayout: { driveLayoutToggle &+= 1 },
            driveContent: { AnyView(driveBody) },
            driveDesktopDetail: { AnyView(desktopDetail) }
        )
        .background(LAAColor.background.ignoresSafeArea())
        .background {
            if !laaDesktop {
                LAAAssetsNavigationStackProbe { depth in
                    if studioNavigationDepth != depth {
                        studioNavigationDepth = depth
                    }
                }
            }
        }
        .laaSubTabEdgeSwipe(
            selection: $section,
            items: LAAStudioHomeView.Section.allCases,
            enabled: Self.allowsSubTabEdgeSwipe(
                isActive: isActive,
                tabActive: laaTabActive,
                desktop: laaDesktop,
                behindSettingsCard: behindSettingsCard,
                hasDriveSelection: selected != nil,
                hasStudioDetailNavigation: Self.isStudioDetailNavigationActive(
                    navigationStackDepth: studioNavigationDepth,
                    hasRequestedLibrary: requestedLibraryID != nil
                ),
                showUpload: showUpload,
                showPairing: showPairing,
                confirmFolder: confirmFolder
            )
        )
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar(laaDesktop ? .visible : .hidden, for: .navigationBar)
        .toolbar {
            if laaDesktop {
                LAASettingsToolbar(action: onRequestSettings)
            }
        }
        .tint(LAAColor.link)
        .sheet(isPresented: $showUpload) { LAADriveUpload(folderId: uploadFolderID, account: driveAccount) { driveRevision &+= 1 }.environmentObject(bridge).laaSheetSize(.form) }
        .sheet(isPresented: $showPairing) { LAAPairingView().environmentObject(bridge) }
        .navigationDestination(item: $selected) { selected in
            if selected.entry.item.isMedia || selected.entry.item.isImage {
                LAADrivePreviewView(item: selected.entry.item, account: selected.account, images: selected.images, poster: selected.poster)
            } else {
                LAADriveDetailView(item: selected.entry.item, account: selected.account, webViewURL: selected.entry.safeWebViewURL, images: selected.images)
            }
        }
        .onChange(of: driveAccount) { _, _ in
            if preserveSelectionOnAccountChange {
                preserveSelectionOnAccountChange = false
            } else {
                selected = nil
                desktopSelected = nil
            }
            folderTask?.cancel()
            folderTask = nil
            folderPlan = nil
            confirmFolder = false
            folderMessage = nil
        }
        .onChange(of: bridge.revision) { _, _ in
            selected = nil
            desktopSelected = nil
            folderTask?.cancel()
            folderPlan = nil
            confirmFolder = false
            folderMessage = nil
            LAADriveDecodedThumbnails.removeAll()
            LAADriveFolderMetadataCache.shared.removeAll()
            LAADriveStreamGrantCache.shared.removeAll()
            Task { await thumbnailCache.removeAll() }
        }
        .onDisappear {
            folderTask?.cancel()
            LAADriveStreamGrantCache.shared.cancelPrefetches()
            // Do not cancel an in-flight Drive deep link while this tab stays active
            // (transient sheet dismissals on iPhone fire onDisappear while switching to Studio).
            if !isActive {
                deepLinkTask?.cancel()
                deepLinkTask = nil
                deepLinkTrailTask?.cancel()
                deepLinkTrailTask = nil
            }
        }
        // Keep the bottom glass tab bar visible whenever Drive is active so focusing
        // the top Drive search bar never hides the bottom navigation bar.
        .laaTabBarKeepsVisibleDuringKeyboard(isActive && section == .drive)
        .onChange(of: section) { _, _ in
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        .task(id: driveAccountsRefreshKey) {
            let driveAvailable = LAADriveData.available(bridge)
            guard driveAvailable else {
                driveAccounts = []
                driveAccountsLoadedStamp = nil
                return
            }
            let stamp = driveAccountsStamp
            guard Self.shouldFetchDriveAccounts(
                scenePhase: scenePhase,
                isOnScreen: windowOnScreen,
                desktop: laaDesktop,
                isActive: isActive,
                tabActive: laaTabActive,
                driveAvailable: driveAvailable,
                loadedStamp: driveAccountsLoadedStamp,
                currentStamp: stamp
            ) else { return }
            if let loaded = try? await LAADriveData.accounts(bridge: bridge) {
                guard !Task.isCancelled else { return }
                driveAccounts = loaded
                driveAccountsLoadedStamp = stamp
                let options = LAADriveFolderTaxonomy.accountOptions(from: loaded, selected: driveAccount)
                if let current = options.first(where: { $0.account == driveAccount }), !current.configured,
                   let fallback = options.first(where: \.configured) {
                    driveAccount = fallback.account
                }
            }
        }
        // A Drive link opens the Studio tab on its Drive page, then resolves
        // to the exact folder or file once (wait until this tab is active so
        // iOS NavigationStack never drops the destination push on a hidden tab).
        .task { openWorkLink() }
        .onChange(of: isActive) { _, active in
            if active {
                openWorkLink()
            } else {
                deepLinkTask?.cancel()
                deepLinkTask = nil
                deepLinkTrailTask?.cancel()
                deepLinkTrailTask = nil
            }
        }
        .onChange(of: linkRequest.generation) { _, _ in openWorkLink() }
        .confirmationDialog(String("このフォルダを端末に保存しますか？"), isPresented: $confirmFolder, titleVisibility: .visible) {
            Button(String("Save Files")) { if let folderPlan { saveFolder(folderPlan) } }
            Button(String("Cancel"), role: .cancel) { folderPlan = nil }
        } message: {
            if let folderPlan {
                let minimumSpace = ByteCountFormatter.string(fromByteCount: folderPlan.knownBytes, countStyle: .file)
                Text(verbatim: "Files: \(folderPlan.files.count)") +
                Text(verbatim: "\n") + Text(verbatim: "Required Space: \(minimumSpace)") +
                Text(verbatim: "\n") + Text(verbatim: "取得できなかった項目: \(folderPlan.issues.count)") +
                Text(verbatim: "\n") + Text(verbatim: "失敗した場合も、保存済みのファイルは残ります。")
            }
        }
    }

    /// Fallback Mac menu commands when Drive is open without `LAADriveBrowserView`
    /// (unpaired or unauthorized Bridge). When Drive is available, `LAADriveBrowserView`
    /// is the sole `laaMacSectionCommands` publisher so `⌘F` Search, `⌘R` Reload, and
    /// `Upload Files` never collide across nested `focusedSceneValue` writers.
    nonisolated static func unpairedDriveMacCommands() -> LAAMacSectionCommands {
        LAAMacSectionCommands(
            newTitle: AppLocalization.string("Upload Files"),
            canCreate: false,
            canSearch: false,
            canReload: false
        )
    }

    /// Returns the Drive entry ID to highlight in `LAADriveBrowserView` only when
    /// the current desktop selection belongs to the active Drive account.
    nonisolated static func selectedBrowserItemID(
        selectedAccount: LAADriveAccountID?,
        selectedEntryID: String?,
        currentAccount: LAADriveAccountID
    ) -> String? {
        guard let selectedAccount, let selectedEntryID, !selectedEntryID.isEmpty,
              selectedAccount == currentAccount else { return nil }
        return selectedEntryID
    }

    private var driveBody: some View {
        let driveAvailable = LAADriveData.available(bridge)
        return ScrollViewReader { scrollProxy in
            ScrollView {
                VStack(alignment: .leading, spacing: LAASpacing.x4) {
                    deepLinkStatus
                    if driveAvailable {
                        driveBrowser(scrollToItem: { scrollID in
                            guard laaDesktop, !scrollID.isEmpty else { return }
                            withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
                                scrollProxy.scrollTo(scrollID)
                            }
                        })
                        folderStatus
                    } else { connection }
                }
                .padding(.horizontal, LAASpacing.horizontal)
                .padding(.vertical, LAASpacing.x4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDismissesKeyboard(.interactively)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.atelier.screen.drive")
        .laaMacSectionCommands(Self.unpairedDriveMacCommands(), enabled: !driveAvailable)
    }

    @ViewBuilder private var folderStatus: some View {
        if let folderMessage {
            HStack {
                Text(verbatim: folderMessage).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                if folderTask != nil { Button(String("Cancel")) { folderTask?.cancel() } }
            }
            .accessibilityIdentifier("laa.drive.folderStatus")
        }
    }

    @ViewBuilder private var desktopDetail: some View {
        if let desktopSelected {
            if desktopSelected.entry.item.isMedia || desktopSelected.entry.item.isImage {
                LAADrivePreviewView(item: desktopSelected.entry.item,
                                    account: desktopSelected.account,
                                    images: desktopSelected.images,
                                    poster: desktopSelected.poster)
                    .id(desktopSelected.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                LAADriveDetailView(item: desktopSelected.entry.item,
                                   account: desktopSelected.account,
                                   webViewURL: desktopSelected.entry.safeWebViewURL,
                                   images: desktopSelected.images,
                                   contentMaxWidth: LAADesktopMetrics.documentWidth,
                                   usesNavigationTitle: false)
                    .id(desktopSelected.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            LAAMacEmptyDetail(symbol: "folder", title: "Choose File",
                              message: "左の一覧からファイルを選ぶと、ここにプレビューと情報を表示します。")
        }
    }

    private func driveBrowser(scrollToItem: @escaping (String) -> Void) -> some View {
        LAADriveBrowserView(revision: bridge.revision, refreshID: driveRevision, account: driveAccount,
                            availableAccounts: driveAccounts,
                            onSelectAccount: { next in
            driveAccount = next
        }, cached: { query in
            LAADriveData.cachedListing(query, bridge: bridge)
        }, upload: { folderID in uploadFolderID = folderID; showUpload = true }, load: { query in
            let page = try await LAADriveData.listingPage(query, bridge: bridge)
            LAADriveFolderMetadataCache.shared.store(page.items, revision: bridge.revision, account: query.account)
            return page
        }, loadThumbnail: { entry in
            try await thumbnail(entry)
        }, resolveShortcut: { entry, visited in
            try await LAADriveShortcutResolver.resolve(entry, visitedFolderIDs: visited) { id in
                try await LAADriveData.listingMetadata(id, account: driveAccount, bridge: bridge)
            }
        }, errorMessage: LAADrivePresentation.message, open: { entry, images in
            let currentAccount = driveAccount
            if entry.item.isMedia {
                LAADriveStreamGrantCache.shared.prefetch(id: entry.item.id, account: currentAccount, bridge: bridge)
            }
            let poster = LAADriveDecodedThumbnails.value(entry: entry, revision: bridge.revision, account: currentAccount)
            if laaDesktop {
                desktopSelected = .init(account: currentAccount, entry: entry, images: images, poster: poster)
            } else {
                selected = .init(account: currentAccount, entry: entry, images: images, poster: poster)
            }
        }, saveFolder: { entry in
            planFolder(entry)
        }, saveFile: { entry in
            saveFile(entry)
        }, desktop: laaDesktop,
           selectedID: Self.selectedBrowserItemID(
               selectedAccount: desktopSelected?.account,
               selectedEntryID: desktopSelected?.entry.id,
               currentAccount: driveAccount
           ),
           layoutToggle: driveLayoutToggle,
           onLayoutChange: { driveIsGrid = $0 }, deepLinkTrail: deepLinkTrail, deepLinkToken: deepLinkToken,
           onOpenLibraryItem: { itemID in requestedLibraryID = itemID },
           onScrollToItem: scrollToItem)
    }

    @ViewBuilder private var deepLinkStatus: some View {
        if deepLinkTask != nil {
            HStack(spacing: LAASpacing.x2) {
                ProgressView()
                    .tint(LAAColor.link)
                Text(verbatim: "指定ファイルを開いています…")
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
            }
            .padding(.vertical, LAASpacing.x2)
            .accessibilityIdentifier("laa.drive.deepLink.loading")
        } else if deepLinkFailed {
            HStack(spacing: LAASpacing.x3) {
                Text(verbatim: "Driveリンクを開けませんでした").laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
                if let deepLinkExternalURL {
                    Button(LAACopy.Drive.workspace) { UIApplication.shared.open(deepLinkExternalURL) }
                }
                Button(String("Close")) { deepLinkFailed = false }
            }
            .accessibilityIdentifier("laa.drive.deepLink.error")
        }
    }

    private func cachedFolderOrFreshMetadata(id: String, account: LAADriveAccountID, allowFolderCache: Bool) async throws -> LAADriveListingItem {
        let revision = bridge.revision
        if allowFolderCache,
           let cached = LAADriveFolderMetadataCache.shared.folder(for: .init(revision: revision, account: account, id: id)) {
            return cached
        }
        let fetched = try await LAADriveData.listingMetadata(id, account: account, bridge: bridge)
        LAADriveFolderMetadataCache.shared.store(fetched, revision: revision, account: account)
        return fetched
    }

    private func openWorkLink() {
        guard isActive else { return }
        guard linkRequest.driveLink != nil || ["assets", "drive"].contains(linkRequest.url?.host ?? ""),
              linkRequest.claim("assets.drive") != nil else { return }
        let generation = linkRequest.generation
        deepLinkTask?.cancel()
        deepLinkTask = nil
        deepLinkTrailTask?.cancel()
        deepLinkTrailTask = nil
        section = .drive
        deepLinkFailed = false
        deepLinkExternalURL = nil
        preserveSelectionOnAccountChange = false
        selected = nil; desktopSelected = nil
        deepLinkTrail = []; deepLinkToken &+= 1
        guard let link = linkRequest.driveLink else { return }
        deepLinkExternalURL = link.externalURL
        deepLinkTask = Task { @MainActor in
            defer { if linkRequest.generation == generation { deepLinkTask = nil } }
            do {
                let targetID = link.itemID
                // Open file deep links after a single metadata GET instead of blocking
                // playback on 5-6 serial ancestor folder GETs; resolve the breadcrumb
                // trail asynchronously in the background.
                let resolution = try await LAADriveDeepLinkResolver.resolve(
                    link,
                    includeFileAncestors: false,
                    fetchMetadata: { id, account in
                        try await cachedFolderOrFreshMetadata(id: id, account: account, allowFolderCache: id != targetID || link.kind == .folder)
                    },
                    fetchListing: { query in
                        let page = try await LAADriveData.listingPage(query, bridge: bridge)
                        LAADriveFolderMetadataCache.shared.store(page.items, revision: bridge.revision, account: query.account)
                        return page
                    }
                )
                try Task.checkCancellation()
                guard linkRequest.generation == generation else { return }
                apply(resolution)
                if case .file(let account, let trail, let item) = resolution, trail.isEmpty, !item.parents.isEmpty {
                    deepLinkTrailTask = Task { @MainActor in
                        defer { if linkRequest.generation == generation { deepLinkTrailTask = nil } }
                        guard let resolvedTrail = try? await LAADriveDeepLinkResolver.ancestorTrail(
                            of: item,
                            account: account,
                            fetchMetadata: { id, acct in
                                try await cachedFolderOrFreshMetadata(id: id, account: acct, allowFolderCache: true)
                            }
                        ) else { return }
                        guard !Task.isCancelled, linkRequest.generation == generation, !resolvedTrail.isEmpty else { return }
                        deepLinkTrail = resolvedTrail
                        deepLinkToken &+= 1
                    }
                }
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled, linkRequest.generation == generation else { return }
                deepLinkFailed = true
            }
        }
    }

    private func apply(_ resolution: LAADriveDeepLinkResolver.Resolution) {
        let account: LAADriveAccountID
        let trail: [LAADriveListingItem]
        var file: LAADriveListingItem?
        switch resolution {
        case .root(let resolvedAccount):
            account = resolvedAccount
            trail = []
        case .folder(let resolvedAccount, let resolvedTrail):
            account = resolvedAccount
            trail = resolvedTrail
        case .file(let resolvedAccount, let resolvedTrail, let item):
            account = resolvedAccount
            trail = resolvedTrail
            file = item
        }
        deepLinkTrail = trail
        deepLinkToken &+= 1
        if driveAccount != account {
            preserveSelectionOnAccountChange = file != nil
            driveAccount = account
        }
        if let file {
            let images = file.item.isMedia || file.item.isImage ? [file.item] : []
            let selection = LAADriveSelection(account: account, entry: file, images: images,
                                              poster: LAADriveDecodedThumbnails.value(entry: file, revision: bridge.revision, account: account))
            if laaDesktop { desktopSelected = selection } else { selected = selection }
        }
    }

    private func saveFile(_ entry: LAADriveListingItem) {
        guard folderTask == nil else { return }
        let account = driveAccount
        folderTask = Task {
            do {
                try await LAADriveOfflineOperations.shared.save(entry.item, account: account, bridge: bridge)
                folderMessage = "この端末に保存しました"
            } catch is CancellationError { }
            catch { folderMessage = LAADriveOfflineOperations.message(error) }
            folderTask = nil
        }
    }

    private func planFolder(_ entry: LAADriveListingItem) {
        guard folderTask == nil else { return }
        folderMessage = AppLocalization.string("Preparing…")
        let revision = bridge.revision
        let account = driveAccount
        folderTask = Task {
            do {
                let plan = try await LAADriveOfflineFolder.plan(rootID: entry.id) { id, cursor in
                    try await LAADriveData.listingPage(.init(account: account, section: .my, folderID: id, cursor: cursor), bridge: bridge)
                }
                try Task.checkCancellation()
                guard bridge.revision == revision, driveAccount == account else { throw CancellationError() }
                folderPlan = plan
                folderMessage = nil
                confirmFolder = true
            } catch is CancellationError { folderMessage = AppLocalization.string("Cancelled") }
            catch { folderMessage = LAADriveOfflineOperations.message(error) }
            folderTask = nil
        }
    }

    private func saveFolder(_ plan: LAADriveOfflineFolderPlan) {
        guard folderTask == nil else { return }
        folderPlan = nil
        let account = driveAccount
        folderMessage = "\(AppLocalization.string("Saving offline")) 0 / \(plan.files.count)"
        folderTask = Task {
            let result = await LAADriveOfflineFolder.save(plan) { entry in
                try await LAADriveOfflineOperations.shared.save(entry.item, account: account, bridge: bridge)
            } progress: { completed, total in
                folderMessage = "\(AppLocalization.string("Saving offline")) \(completed) / \(total)"
            }
            let outcome = result.cancelled ? AppLocalization.string("Cancelled") : AppLocalization.string("Finished")
            let saved = AppLocalization.string("Saved")
            let failed = AppLocalization.string("Failed")
            let omitted = AppLocalization.string("Items or pages not included: \(plan.issues.count)")
            folderMessage = "\(outcome) · \(saved) \(result.savedIDs.count) · \(failed) \(result.failedIDs.count) · \(omitted)"
            folderTask = nil
        }
    }

    private func thumbnail(_ entry: LAADriveListingItem) async throws -> Data? {
        let pairingID = bridge.deviceID
        let revision = bridge.revision
        let account = driveAccount
        let key = pairingID.flatMap { LAADriveThumbnailKey(pairingID: $0, account: account, fileID: entry.id, version: entry.thumbnailVersion ?? entry.version) }
        if let cached = await thumbnailCache.value(for: key) {
            guard bridge.revision == revision, bridge.deviceID == pairingID, driveAccount == account else { throw CancellationError() }
            return cached
        }
        do {
            let data: Data
            if account == .workspace {
                data = try await bridge.driveThumbnail(id: entry.id)
            } else {
                data = try await bridge.withAuthenticatedClient { client, credentials in
                    try await client.driveThumbnail(id: entry.id, account: account, credentials: credentials)
                }
            }
            guard bridge.revision == revision, bridge.deviceID == pairingID, driveAccount == account else { throw CancellationError() }
            await thumbnailCache.insert(data, for: key)
            return data
        } catch {
            if let error = error as? LAABridgeHTTPError, [403, 404].contains(error.status), let pairingID {
                LAADriveDecodedThumbnails.invalidate(entry: entry, revision: revision, account: account)
                await thumbnailCache.invalidate(pairingID: pairingID, account: account, fileID: entry.id)
            }
            throw error
        }
    }

    private var connection: some View {
        LAABridgeConnectPrompt(identifier: "laa.assets.pair") { showPairing = true }
    }
}

/// Observes the enclosing iPhone `UINavigationController` stack depth so `LAAAssetsView`
/// suppresses within-tab sub-tab edge swipes whenever any Studio or Drive detail screen
/// (`phoneDetail`, `libraryPage`, `NavigationLink`, etc.) is pushed onto the stack.
struct LAAAssetsNavigationStackProbe: UIViewControllerRepresentable {
    let onDepthChange: (Int) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onDepthChange: onDepthChange)
    }

    func makeUIViewController(context: Context) -> ProbeController {
        let controller = ProbeController()
        controller.onReportDepth = { [weak coordinator = context.coordinator] depth in
            coordinator?.report(depth: depth)
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: ProbeController, context: Context) {
        context.coordinator.onDepthChange = onDepthChange
        uiViewController.reportNavigationDepth()
    }

    final class Coordinator {
        var onDepthChange: (Int) -> Void
        private var lastDepth = 1

        init(onDepthChange: @escaping (Int) -> Void) {
            self.onDepthChange = onDepthChange
        }

        func report(depth: Int) {
            let normalized = max(1, depth)
            guard normalized != lastDepth else { return }
            lastDepth = normalized
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.onDepthChange(self.lastDepth)
            }
        }
    }

    final class ProbeController: UIViewController {
        var onReportDepth: ((Int) -> Void)?

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            reportNavigationDepth()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            if let coordinator = transitionCoordinator {
                if !coordinator.isInteractive {
                    reportNavigationDepth()
                }
                coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                    self?.reportNavigationDepth(allowWhileInteractive: true)
                }
            } else {
                reportNavigationDepth()
            }
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            reportNavigationDepth()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            reportNavigationDepth()
            if let coordinator = transitionCoordinator {
                coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                    self?.reportNavigationDepth(allowWhileInteractive: true)
                }
            }
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            reportNavigationDepth()
        }

        func reportNavigationDepth(allowWhileInteractive: Bool = false) {
            if !allowWhileInteractive, transitionCoordinator?.isInteractive == true {
                return
            }
            let depth = navigationController?.viewControllers.count ?? 1
            onReportDepth?(depth)
        }
    }
}
#endif
