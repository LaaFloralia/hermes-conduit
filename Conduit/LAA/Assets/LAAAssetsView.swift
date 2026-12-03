#if LAA_BUILD
import SwiftUI

private struct LAADriveSelection: Hashable, Identifiable {
    let account: LAADriveAccountID
    let entry: LAADriveListingItem
    let images: [LAADriveItem]
    var poster: UIImage? = nil
    var id: String { "\(account.rawValue):\(entry.id)" }
}

struct LAAAssetsView: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    let onRequestSettings: () -> Void
    @State private var showUpload = false
    @State private var uploadFolderID: String?
    @State private var driveRevision = 0
    @State private var driveLayoutToggle = 0
    @State private var driveAccount: LAADriveAccountID = .workspace
    @State private var studioSelected = false
    @ObservedObject private var linkRequest = LAAWorkLinkRequest.shared
    private let initialStudioSection: LAAStudioHomeView.Section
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
    @State private var desktopSelected: LAADriveSelection?
    @State private var deepLinkTask: Task<Void, Never>?
    @State private var deepLinkTrail: [LAADriveListingItem]?
    @State private var deepLinkToken: UInt64 = 0
    @State private var deepLinkExternalURL: URL?
    @State private var deepLinkFailed = false
    @State private var preserveSelectionOnAccountChange = false

    init(onRequestSettings: @escaping () -> Void, initialStudioSelected: Bool = false, initialStudioSection: LAAStudioHomeView.Section = .atelier,
         isActive: Bool = true) {
        self.onRequestSettings = onRequestSettings
        self.initialStudioSection = initialStudioSection
        self.isActive = isActive
        _studioSelected = State(initialValue: initialStudioSelected)
    }

    var body: some View {
        Group {
            if laaDesktop && !studioSelected { desktopContent } else { phoneContent }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            LAASettingsToolbar(action: onRequestSettings)
            // Removed, not only hidden, while the settings card is open: UIKit keeps a bar item in the
            // accessibility tree even when its SwiftUI content is hidden.
            if !studioSelected && !behindSettingsCard {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { driveLayoutToggle &+= 1 } label: { Image(systemName: "square.grid.2x2") }
                        .accessibilityLabel(Text(verbatim: "Toggle View"))
                        .accessibilityIdentifier("laa.drive.layout")
                        .laaHiddenBehindSettingsCard()
                }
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
            Task { await thumbnailCache.removeAll() }
        }
        .onDisappear { folderTask?.cancel(); deepLinkTask?.cancel() }
        // A Drive link opens the Studio tab on its Drive page, then resolves
        // to the exact folder or file once.
        .task { openWorkLink() }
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

    private var phoneContent: some View {
        ZStack {
            LAAColor.background.ignoresSafeArea()
            if studioSelected {
                LAAStudioHomeView(initialSection: initialStudioSection, isActive: isActive) { studioSelected = false }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: LAASpacing.x4) {
                        heading
                        segments
                        if LAADriveData.available(bridge) {
                            driveBrowser
                            deepLinkStatus
                            folderStatus
                        } else {
                            connection
                            deepLinkStatus
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, LAASpacing.x4)
                    .laaPageWidth()
                }
            }
        }
        .laaSubTabEdgeSwipe(
            selection: $studioSelected,
            items: [true, false],
            enabled: !laaDesktop && selected == nil && !showUpload && !showPairing
        )
    }

    // MARK: Desktop (Mac) list and preview

    /// The Mac shell gives Drive its own sidebar entry, so the phone's
    /// Studio/Drive segment bar has nothing left to switch here.
    private var desktopContent: some View {
        LAAMacListDetail(listWidth: LAADesktopMetrics.listIdealWidth) {
            desktopList
        } detail: {
            desktopDetail
        }
        .background(LAAColor.background.ignoresSafeArea())
    }

    private var desktopList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LAASpacing.x4) {
                LAATabHeading(title: LAACopy.Assets.drive, identifier: "laa.assets.title")
                if LAADriveData.available(bridge) {
                    driveBrowser
                    deepLinkStatus
                    folderStatus
                } else {
                    connection
                    deepLinkStatus
                }
            }
            .padding(.horizontal, LAASpacing.x4)
            .padding(.vertical, LAASpacing.x4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
            LAADriveDetailView(item: desktopSelected.entry.item,
                               account: desktopSelected.account,
                               webViewURL: desktopSelected.entry.safeWebViewURL,
                               images: desktopSelected.images,
                               contentMaxWidth: LAADesktopMetrics.documentWidth,
                               usesNavigationTitle: false)
                .id(desktopSelected.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            LAAMacEmptyDetail(symbol: "folder", title: "Choose File",
                              message: "左の一覧からファイルを選ぶと、ここにプレビューと情報を表示します。")
        }
    }

    private var driveBrowser: some View {
        LAADriveBrowserView(revision: bridge.revision, refreshID: driveRevision, account: driveAccount, onSelectAccount: { next in
            driveAccount = next
        }, cached: { query in
            LAADriveData.cachedListing(query, bridge: bridge)
        }, upload: { folderID in uploadFolderID = folderID; showUpload = true }, load: { query in
            try await LAADriveData.listingPage(query, bridge: bridge)
        }, loadThumbnail: { entry in
            try await thumbnail(entry)
        }, resolveShortcut: { entry, visited in
            try await LAADriveShortcutResolver.resolve(entry, visitedFolderIDs: visited) { id in
                try await LAADriveData.listingMetadata(id, account: driveAccount, bridge: bridge)
            }
        }, errorMessage: LAADrivePresentation.message, open: { entry, images in
            let currentAccount = driveAccount
            if laaDesktop {
                desktopSelected = .init(account: currentAccount, entry: entry, images: images)
            } else {
                selected = .init(account: currentAccount, entry: entry, images: images, poster: LAADriveDecodedThumbnails.value(entry: entry, revision: bridge.revision, account: currentAccount))
            }
        }, saveFolder: { entry in
            planFolder(entry)
        }, saveFile: { entry in
            saveFile(entry)
        }, desktop: laaDesktop, selectedID: desktopSelected?.id, layoutToggle: driveLayoutToggle,
           deepLinkTrail: deepLinkTrail, deepLinkToken: deepLinkToken)
    }

    @ViewBuilder private var deepLinkStatus: some View {
        if deepLinkFailed {
            HStack(spacing: LAASpacing.x3) {
                Text(verbatim: "Driveリンクを開けませんでした").laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
                if let deepLinkExternalURL {
                    Button(String("Google Driveで開く")) { UIApplication.shared.open(deepLinkExternalURL) }
                }
                Button(String("閉じる")) { deepLinkFailed = false }
            }
            .accessibilityIdentifier("laa.drive.deepLink.error")
        }
    }

    private func openWorkLink() {
        guard linkRequest.claim("assets.drive") != nil, let link = linkRequest.driveLink else { return }
        studioSelected = false
        deepLinkFailed = false
        deepLinkExternalURL = link.externalURL
        deepLinkTask?.cancel()
        deepLinkTask = Task { @MainActor in
            do {
                let resolution = try await LAADriveDeepLinkResolver.resolve(link, fetchMetadata: { id, account in
                    try await LAADriveData.listingMetadata(id, account: account, bridge: bridge)
                }, fetchListing: { query in
                    try await LAADriveData.listingPage(query, bridge: bridge)
                })
                try Task.checkCancellation()
                apply(resolution)
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                deepLinkFailed = true
            }
            deepLinkTask = nil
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

    /// Keep the adjacent Drive page under the same phone tab title.
    private var heading: some View {
        LAATabHeading(title: LAATab.studio.title, identifier: "laa.assets.title")
    }

    private var segments: some View {
        LAASegmentedControl(values: [true, false], selection: $studioSelected, title: { $0 ? LAACopy.Assets.studio : LAACopy.Assets.drive },
                            identifier: { $0 ? "studio.section.studio" : "studio.drive" })
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("studio.segment")
    }

    private var connection: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x3) {
            Text(verbatim: bridge.status == .keychainError ? LAABridgeError.keychain.japaneseText :
                 bridge.status == .revoked || bridge.status == .unauthorized ? LAABridgeError.revoked.japaneseText : LAACopy.bridgeNotPairedBody)
            if bridge.status != .keychainError {
                Button { showPairing = true } label: { Text(verbatim: LAACopy.Brain.connect) }
                    .laaGlassButton(prominent: true).accessibilityIdentifier("laa.assets.pair")
            }
        }.laaTextStyle(.body).foregroundStyle(LAAColor.text)
    }
}
#endif
