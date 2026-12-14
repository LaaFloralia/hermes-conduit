#if LAA_BUILD
import LAAKit
import SwiftUI

extension EnvironmentValues {
    @Entry var laaAtelierReceiptProblem = false
}

struct LAAStudioPollKey: Equatable {
    let revision: Int
    let active: Bool
    var shouldPoll: Bool { active }

    static func isForeground(
        isActive: Bool,
        tabActive: Bool = true,
        desktop: Bool,
        scenePhase: ScenePhase,
        isOnScreen: Bool,
        covered: Bool = false,
        section: LAAStudioHomeView.Section = .atelier,
        hasPendingStudioTarget: Bool = false,
        fixtureActive: Bool = false
    ) -> Bool {
        guard isActive && tabActive else { return false }
        if !desktop && covered { return false }
        if section == .drive && !hasPendingStudioTarget { return false }
        if fixtureActive { return true }
        return LAAAppActivityState.shouldPoll(
            scenePhase: scenePhase,
            isOnScreen: isOnScreen,
            desktop: desktop,
            tabActive: isActive && tabActive,
            covered: !desktop && covered
        )
    }
}

struct LAAStudioHomeView: View {
    enum Section: String, CaseIterable { case atelier = "Atelier", works = "Works", drive = "Drive" }
    enum Library: String, CaseIterable, Identifiable {
        case principles = "Principles", references = "References", catalog = "Catalog", review = "Review"
        var id: String { rawValue }
    }
    enum Detail: Hashable, Identifiable {
        case piece(String), work(String), request(String), create, rules, library(Library)
        var id: Self { self }
    }
    private struct PresentationKey: Equatable {
        let revision: Int
        let address: String
        let deviceID: String?
        let authorized: Bool
        var scope: String { LAAStudioCache.scope(address: address, deviceID: deviceID) }
    }
    private struct GalleryKey: Equatable {
        let snapshot: Int
        let records: Int
    }
    private struct JobPollKey: Equatable {
        let id: String?
        let revision: Int
        let active: Bool
    }

    @EnvironmentObject private var bridge: LAABridgeSession
    @ObservedObject private var searchRouter = LAASearchRouter.shared
    @Environment(\.laaDesktop) private var desktop
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaWindowOnScreen) private var windowOnScreen
    @Environment(\.laaTabActive) private var tabActive
    @Environment(\.laaBehindSettingsCard) private var behindSettingsCard
    @Environment(\.laaTabBarVisible) private var tabBarVisible
    let isActive: Bool
    let atelier: LAAAtelierSession
    let driveContent: () -> AnyView
    let driveDesktopDetail: () -> AnyView
    let canReloadDrive: Bool
    let onReloadDrive: () -> Void
    let driveIsGrid: Bool
    let showsDriveLayoutToggle: Bool
    let onToggleDriveLayout: (() -> Void)?
    @Binding var requestedLibraryID: String?
    @State private var snapshot: LAAStudioSnapshot?
    @State private var snapshotETag: String?
    @State private var loading = false
    @State private var loadInFlight = false
    @State private var reloadAfterCompletion = false
    @State private var error: String?
    @State private var pairing = false
    @State private var submitted: LAAStudioRecord?
    @State private var presentation: PresentationKey?
    @State private var snapshotRevision = 0
    @State private var cachedPieces: [LAAAtelierWorkItem] = []
    @State private var sourceWorks: [LAAAtelierWorkItem] = []
    @State private var piecesByID: [String: LAAAtelierWorkItem] = [:]
    @State private var phoneDetail: Detail?
    @State private var retryJob: LAAStudioRecord?
    @State private var dismissedJobIDs: Set<String> = []
    @State private var confirmDiscardReceipt = false
    @State private var reviewed: [String: Int] = [:]
    @State private var reviewChecks: [String: Date] = [:]
    @Binding var section: Section
    @State private var detail: Detail?
    @State private var userClearedDetail = false
    @State private var pendingSectionDetail: Detail?
    @State private var hasLoadedLiveSnapshot = false
    @State private var libraryPage: Library?
    @State private var preview: LAAAtelierWorkItem?
    @FocusState private var promptFocused: Bool
    @FocusState private var recentFocused: Bool

    @MainActor init(
        section: Binding<Section>,
        isActive: Bool = true,
        atelier: LAAAtelierSession? = nil,
        requestedLibraryID: Binding<String?> = .constant(nil),
        canReloadDrive: Bool = false,
        onReloadDrive: @escaping () -> Void = {},
        driveIsGrid: Bool = true,
        showsDriveLayoutToggle: Bool = false,
        onToggleDriveLayout: (() -> Void)? = nil,
        driveContent: @escaping () -> AnyView = { AnyView(EmptyView()) },
        driveDesktopDetail: @escaping () -> AnyView = { AnyView(EmptyView()) }
    ) {
        _section = section
        self.isActive = isActive
        self.atelier = atelier ?? .init()
        _requestedLibraryID = requestedLibraryID
        self.canReloadDrive = canReloadDrive
        self.onReloadDrive = onReloadDrive
        self.driveIsGrid = driveIsGrid
        self.showsDriveLayoutToggle = showsDriveLayoutToggle
        self.onToggleDriveLayout = onToggleDriveLayout
        self.driveContent = driveContent
        self.driveDesktopDetail = driveDesktopDetail
    }

    nonisolated static func publishesMacCommands(for section: Section) -> Bool {
        section != .drive
    }

    /// Sends `If-None-Match` only when a live in-memory snapshot matches the
    /// saved ETag and the caller is not requesting a forced full read.
    nonisolated static func conditionalRequestETag(
        hasSnapshot: Bool,
        etag: String?,
        forceFresh: Bool = false
    ) -> String? {
        guard hasSnapshot, !forceFresh, let etag, !etag.isEmpty else { return nil }
        return etag
    }

    /// Visible loading state (`canReload` / Mac menu bar / reconnect spinner):
    /// true during initial load, error recovery, or explicit user refreshes,
    /// and false during steady-state 8 s background polls so the Reload button
    /// and Mac `focusedSceneValue` menu bar do not churn twice every 8 seconds.
    nonisolated static func showsVisibleLoading(
        hasSnapshot: Bool,
        hasError: Bool,
        userInitiated: Bool
    ) -> Bool {
        !hasSnapshot || hasError || userInitiated
    }

    nonisolated static func macCommands(
        available: Bool,
        loading: Bool,
        supportsAtelier: Bool = false,
        section: Section = .atelier,
        modalPresented: Bool = false,
        focusPrompt: @escaping () -> Void = {},
        createWork: (() -> Void)? = nil,
        reload: @escaping () -> Void
    ) -> LAAMacSectionCommands {
        let isWorks = section == .works
        let newTitle = isWorks || !supportsAtelier ? LAACopy.Studio.newRequest : "New Atelier Prompt"
        let canCreate = available && !modalPresented && (isWorks || supportsAtelier)
        return LAAMacSectionCommands(
            newTitle: newTitle,
            canCreate: canCreate,
            create: isWorks ? (createWork ?? focusPrompt) : focusPrompt,
            canSearch: false,
            canReload: available && !loading && !modalPresented,
            reload: reload
        )
    }

    nonisolated static func allowsIrisAnimation(
        isActive: Bool,
        tabActive: Bool,
        desktop: Bool,
        behindSettingsCard: Bool,
        hasPhoneDetail: Bool,
        hasLibraryPage: Bool,
        hasPreview: Bool,
        showingPairing: Bool
    ) -> Bool {
        guard isActive && tabActive && !hasPreview && !showingPairing else { return false }
        if !desktop && (behindSettingsCard || hasPhoneDetail || hasLibraryPage) {
            return false
        }
        return true
    }

    private var irisAnimationActive: Bool {
        Self.allowsIrisAnimation(
            isActive: isActive,
            tabActive: tabActive,
            desktop: desktop,
            behindSettingsCard: behindSettingsCard,
            hasPhoneDetail: phoneDetail != nil,
            hasLibraryPage: libraryPage != nil,
            hasPreview: preview != nil,
            showingPairing: pairing
        )
    }

    private var currentPresentation: PresentationKey {
        .init(revision: bridge.revision, address: bridge.address, deviceID: bridge.deviceID, authorized: LAAStudioData.available(bridge))
    }
    private var canDisplay: Bool { currentPresentation.authorized && currentPresentation == presentation }
    private var galleryKey: GalleryKey { .init(snapshot: snapshotRevision, records: atelier.recordsRevision) }

    var body: some View {
        // Catalyst may first report .inactive; poll while a Mac window is on
        // screen and pause when hidden, miniaturized, or fully occluded.
        // iPhone suspends the task offscreen.
        #if DEBUG
        let fixtureActive = LAAStudioData.snapshotFixture != nil
        #else
        let fixtureActive = false
        #endif
        let hasPendingStudioTarget = !(searchRouter.pendingStudioID?.isEmpty ?? true)
        let phoneCovered = !desktop && (phoneDetail != nil || libraryPage != nil || preview != nil || pairing)
        let foreground = LAAStudioPollKey.isForeground(
            isActive: isActive,
            tabActive: tabActive,
            desktop: desktop,
            scenePhase: scenePhase,
            isOnScreen: windowOnScreen,
            covered: phoneCovered,
            section: section,
            hasPendingStudioTarget: hasPendingStudioTarget,
            fixtureActive: fixtureActive
        )
        let jobForeground = LAAStudioPollKey.isForeground(
            isActive: isActive,
            tabActive: tabActive,
            desktop: desktop,
            scenePhase: scenePhase,
            isOnScreen: windowOnScreen,
            covered: phoneCovered,
            fixtureActive: fixtureActive
        )
        let authorization = currentPresentation
        let pollKey = LAAStudioPollKey(revision: bridge.revision, active: foreground && authorization.authorized)
        let jobID = atelier.storageFailure || atelier.knownMissing ? activeJob?.id : atelier.pendingID ?? activeJob?.id
        let jobKey = JobPollKey(id: jobID, revision: bridge.revision, active: jobForeground && canDisplay)
        let gallery = galleryKey
        Group {
            if desktop {
                LAAMacListDetail {
                    column
                } detail: {
                    NavigationStack { desktopDetail }
                        .id(detail)
                }
                .onKeyPress(.escape) {
                    guard LAAStudioDesktopNavigation.handlesOuterEscape(section: section, detail: detail) else {
                        return .ignored
                    }
                    userClearedDetail = true
                    detail = nil
                    return .handled
                }
            } else { column.laaTabBarClearance(tabBarVisible) }
        }
        .background(LAAColor.background.ignoresSafeArea())
        .tint(LAAColor.link)
        .sheet(isPresented: $pairing) { LAAPairingView().environmentObject(bridge).laaSheetSize(.form) }
        .sheet(item: $preview) { item in
            if canDisplay {
                NavigationStack {
                    LAAAtelierDetail(item: item, providerLabel: providerLabel(item), authorizedRevision: authorization.revision, autoPlay: true)
                    .navigationTitle(Text(verbatim: "Preview"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(String("Done")) { preview = nil }.accessibilityIdentifier("laa.atelier.preview.done")
                        }
                    }
                }
                .environmentObject(bridge)
                .laaSheetSize(.page)
            }
        }
        .navigationDestination(item: $libraryPage) { item in libraryDetail(item).laaTabBarClearance(tabBarVisible) }
        .navigationDestination(item: $phoneDetail) { item in
            if case .rules = item { renderDetail(item) }
            else { renderDetail(item).laaTabBarClearance(tabBarVisible) }
        }
        .onChange(of: section) { _, item in
            promptFocused = false
            userClearedDetail = false
            if let pending = pendingSectionDetail {
                detail = pending
                pendingSectionDetail = nil
            } else {
                detail = item == .atelier ? latest.map { .piece($0.id) } : nil
            }
            if desktop && item == .atelier { recentFocused = true }
        }
        .onChange(of: requestedLibraryID) { _, id in
            guard let id, let target = Library.allCases.first(where: { $0.rawValue.lowercased() == id.lowercased() }) else { return }
            requestedLibraryID = nil
            open(target)
        }
        .onChange(of: searchRouter.pendingStudioID, initial: true) { _, _ in
            resolvePendingStudioTarget()
        }
        .onChange(of: snapshotRevision) { _, _ in
            resolvePendingStudioTarget()
        }
        .onChange(of: hasLoadedLiveSnapshot) { _, _ in
            resolvePendingStudioTarget()
        }
        .onReceive(NotificationCenter.default.publisher(for: .laaStudioChanged)) { notice in
            guard canDisplay else { return }
            if let record = notice.object as? LAAStudioRecord, !record.request.fromAtelier { submitted = record }
            Task { await load(refreshReviews: true) }
        }
        .refreshable { await load(refreshReviews: true, userInitiated: true) }
        .laaMacSectionCommands(Self.macCommands(
            available: canDisplay,
            loading: loading,
            supportsAtelier: snapshot?.supportsAtelier == true,
            section: section,
            modalPresented: pairing || preview != nil || retryJob != nil || confirmDiscardReceipt,
            focusPrompt: focusPrompt,
            createWork: { openDetail(.create) }
        ) {
            Task { await load(refreshReviews: true, userInitiated: true) }
        }, enabled: Self.publishesMacCommands(for: section))
        .onChange(of: latest?.id, initial: true) { previous, id in
            let reconciled = LAAStudioDesktopNavigation.reconcileAtelierLatest(
                section: section,
                currentDetail: detail,
                previousLatestID: previous,
                latestID: id,
                userCleared: userClearedDetail
            )
            if reconciled != detail {
                detail = reconciled
                if desktop, id != nil, reconciled != nil, !promptFocused { recentFocused = true }
            }
        }
        .onChange(of: authorization, initial: true) { _, key in updatePresentation(key) }
        .task(id: pollKey) { await poll(pollKey, authorization: authorization) }
        .task(id: jobKey) { await pollJob(jobKey) }
        .task(id: gallery) { await rebuildGallery(gallery) }
        .environment(\.laaAtelierReceiptProblem, atelier.storageFailure)
        .confirmationDialog(Text(verbatim: "同じ設定で新しく制作依頼を送りますか？"),
                            isPresented: Binding(get: { retryJob != nil }, set: { if !$0 { retryJob = nil } }),
                            titleVisibility: .visible, presenting: retryJob) { job in
            Button(String("新しく依頼を送る")) { retryJob = nil; Task { await submitRevision(job) } }
        } message: { _ in
            Text(verbatim: "元の設定を引き継ぎ、新しい依頼IDで送信します。再生成する前に、MacのAstrantiaに保存済みの出力がないか確認してください。")
        }
        .confirmationDialog(Text(verbatim: "読み取れない送信控えを削除しますか？"), isPresented: $confirmDiscardReceipt, titleVisibility: .visible) {
            Button(String("Macで確認済み"), role: .destructive) { if canDisplay { atelier.recoverStorage(discardAfterCheckingMac: true) } }
        } message: {
            Text(verbatim: "削除する前にMacのAstrantiaで既存の依頼を確認してください。控えを削除しても実行中の依頼はキャンセルされません。")
        }
    }

    private var activeJob: LAAStudioRecord? {
        guard canDisplay, let snapshot else { return nil }
        let active = atelier.records(in: snapshot).filter(\.active)
        return active.first { ["running", "accepted", "importing"].contains($0.status) } ?? active.max { $0.updatedAt < $1.updatedAt }
    }

    private var displayedJob: LAAStudioRecord? {
        if let activeJob { return activeJob }
        guard let snapshot else { return nil }
        let latestRecord = atelier.records(in: snapshot).max { $0.updatedAt < $1.updatedAt }
        guard let latestRecord,
              Self.shouldDisplayAtelierIssue(
                  latestRecord,
                  dismissedIDs: dismissedJobIDs,
                  latestPieceStamp: cachedPieces.first?.stamp
              ) else { return nil }
        return latestRecord
    }

    /// Maximum number of recent creations displayed compactly under the Iris stage in Atelier.
    nonisolated static let atelierRecentLimit = 2

    /// Returns only the latest 1-2 generated items for the compact Atelier Recent list.
    nonisolated static func atelierRecentItems<Item>(_ items: [Item], limit: Int = atelierRecentLimit) -> [Item] {
        Array(items.prefix(max(0, limit)))
    }

    /// Determines whether an Atelier failure/recovery banner should be shown on the idle stage.
    /// Hides issues already dismissed by the owner or superseded by a newer completed piece.
    nonisolated static func shouldDisplayAtelierIssue(
        _ record: LAAStudioRecord,
        dismissedIDs: Set<String>,
        latestPieceStamp: String?
    ) -> Bool {
        guard !dismissedIDs.contains(record.id) else { return false }
        guard record.awaitingAtelierRecovery || ["failed", "interrupted", "stopped", "expired"].contains(record.status) else {
            return false
        }
        if !record.awaitingAtelierRecovery,
           let pieceStamp = latestPieceStamp,
           let pieceDate = MessageTimestampFormatter.date(from: pieceStamp),
           let recordDate = MessageTimestampFormatter.date(from: record.updatedAt),
           pieceDate > recordDate {
            return false
        }
        return true
    }

    /// Atelier initial/idle screen features Iris prominently rather than placing the previous generated
    /// artifact in the center; older creations live compactly in Recent.
    nonisolated static func atelierShowsIrisHero(generating: Bool) -> Bool {
        !generating
    }

    private var latest: LAAAtelierWorkItem? { canDisplay ? cachedPieces.first : nil }

    /// A new piece is on its way: sending, awaiting its receipt check, or in production.
    private var atelierGenerating: Bool {
        Self.atelierStageIsGenerating(activeJob: activeJob != nil, pendingID: atelier.pendingID, sending: atelier.busy)
    }

    /// While a new piece is being made the stage shows only the waiting canvas, never the
    /// previous result (owner, 2026-12-04: the last piece stayed on top and looked finished).
    /// The previous pieces stay in Recent.
    nonisolated static func atelierStageIsGenerating(activeJob: Bool, pendingID: String?, sending: Bool) -> Bool {
        activeJob || pendingID != nil || sending
    }

    nonisolated static func atelierHeroPiece<Item>(latest: Item?, generating: Bool) -> Item? {
        generating ? nil : latest
    }
    private var selectedPiece: LAAAtelierWorkItem? {
        guard canDisplay, case let .piece(id) = detail else { return nil }
        return piecesByID[id]
    }

    private func rebuildGallery(_ key: GalleryKey) async {
        guard canDisplay, let snapshot else { return }
        let records = atelier.records(in: snapshot)
        let result = await Task.detached(priority: .userInitiated) {
            let pieces = LAAAtelierWorkItem.collect(snapshot, records: records)
            let project = snapshot.projects.first { $0.id == snapshot.atelier?.projectId }
            let byAsset = Dictionary(pieces.filter { $0.projectID == project?.id }.map { ($0.asset.id, $0) }, uniquingKeysWith: { left, _ in left })
            let sources = (project?.assets ?? []).filter { ["image", "video"].contains($0.kind) }
                .sorted { ($1.createdAt ?? "", $1.id) < ($0.createdAt ?? "", $0.id) }.prefix(20).map { asset in
                    byAsset[asset.id] ?? .init(projectID: project?.id ?? "", asset: asset, record: nil, stamp: asset.createdAt)
                }
            return (pieces, Dictionary(pieces.map { ($0.id, $0) }, uniquingKeysWith: { left, _ in left }), sources)
        }.value
        guard !Task.isCancelled, canDisplay, key == galleryKey else { return }
        (cachedPieces, piecesByID, sourceWorks) = result
        reconcileDetail(pieceIDs: Set(piecesByID.keys))
    }

    private var column: some View {
        VStack(alignment: .leading, spacing: 0) {
            LAAStudioTabChrome(
                section: $section,
                canReload: section == .drive ? canReloadDrive : (LAAStudioData.available(bridge) && !loading),
                driveIsGrid: driveIsGrid,
                showsDriveLayoutToggle: showsDriveLayoutToggle,
                onToggleDriveLayout: onToggleDriveLayout
            ) {
                if section == .drive {
                    onReloadDrive()
                } else {
                    Task { await load(refreshReviews: true, userInitiated: true) }
                }
            }
            if section == .drive {
                driveContent()
            } else {
                if canDisplay, let error {
                    VStack(alignment: .leading, spacing: LAASpacing.x2) {
                        if snapshot != nil {
                            LAAReconnectNotice(active: loading)
                        } else {
                            HStack(alignment: .center, spacing: LAASpacing.x2) {
                                Text(verbatim: error)
                                    .laaTextStyle(.secondary)
                                    .foregroundStyle(LAAColor.attention)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                                Button {
                                    Task { await load(refreshReviews: true, userInitiated: true) }
                                } label: {
                                    Text(verbatim: LAACopy.Studio.retry)
                                }
                                .laaButton(.text)
                                .disabled(loading)
                                .accessibilityIdentifier("laa.studio.retry.load")
                            }
                        }
                    }
                    .padding(.horizontal, LAASpacing.horizontal)
                    .padding(.vertical, LAASpacing.x2)
                }
                if !LAAStudioData.available(bridge) {
                    LAABridgeConnectPrompt(permissionMessage: bridge.studioAuthorizationRevoked ? LAACopy.Studio.permission : nil,
                                           identifier: "laa.studio.pair") { pairing = true }
                        .padding(LAASpacing.horizontal)
                    Spacer(minLength: 0)
                } else if canDisplay, let snapshot {
                    if atelier.storageFailure { receiptRecovery }
                    switch section {
                    case .atelier:
                        if snapshot.supportsAtelier, let capability = snapshot.atelier {
                            atelierContent(snapshot, capability: capability)
                        } else { LAAStudioCreateView(snapshot: snapshot, embedded: true) }
                    case .works:
                        works(snapshot)
                    case .drive: EmptyView()
                    }
                } else {
                    if loading && section == .atelier {
                        Spacer(minLength: 0)
                        LAAAtelierIrisCraftView(
                            size: desktop ? 104 : 132,
                            status: "Connecting",
                            phase: nil,
                            centered: true
                        )
                        .padding(LAASpacing.horizontal)
                        Spacer(minLength: 0)
                    } else {
                        if loading { LAALoadingDots().padding(LAASpacing.horizontal) }
                        Spacer(minLength: 0)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var welcome: some View {
        // laa-design:staff-voice
        Text(verbatim: "光や手触りのこと、まずは一言から。")
            .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
    }

    private func atelierContent(_ snapshot: LAAStudioSnapshot, capability: LAAAtelierCapability) -> some View {
        let hasIssue = displayedJob != nil && activeJob == nil && atelier.pendingID == nil
        let generating = atelierGenerating
        let recentItems = Self.atelierRecentItems(cachedPieces)
        let centerStage = !desktop && recentItems.isEmpty && !hasIssue
        return GeometryReader { proxy in
            ScrollView {
                VStack(alignment: centerStage ? .center : .leading, spacing: LAASpacing.x4) {
                    if Self.atelierShowsIrisHero(generating: generating) {
                        irisHeroStage(compactForIssue: hasIssue)
                    }
                    if desktop { composer(snapshot, capability: capability).padding(.bottom, LAASpacing.x2) }
                    if generating, activeJob == nil, atelier.busy { sendingStage }
                    jobStatus(snapshot)
                    recentList
                }
                .padding(.horizontal, LAASpacing.horizontal)
                .padding(.vertical, LAASpacing.x3)
                .padding(.bottom, centerStage ? LAASpacing.x6 : 0)
                .frame(maxWidth: .infinity,
                       minHeight: centerStage ? max(0, proxy.size.height) : nil,
                       alignment: centerStage ? .center : .topLeading)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.atelier.screen.atelier")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !desktop {
                composer(snapshot, capability: capability)
                    .padding(.horizontal, LAASpacing.horizontal)
                    .padding(.top, LAASpacing.x2)
                    .padding(.bottom, LAASpacing.x2)
            }
        }
    }

    /// The live responsive crafting canvas immediately after Send, before the server's first status poll.
    private var sendingStage: some View {
        LAAAtelierIrisCraftView(
            size: desktop ? 124 : 164,
            status: "Sending",
            phase: .drafting,
            isActive: irisAnimationActive,
            centered: true
        )
        .frame(maxWidth: .infinity)
        .padding(.vertical, LAASpacing.x4)
        .accessibilityIdentifier("laa.atelier.job.sending")
    }

    private func irisHeroStage(compactForIssue: Bool) -> some View {
        let irisSize: CGFloat = desktop ? (compactForIssue ? 116 : 148) : (compactForIssue ? 156 : 196)
        return VStack(spacing: LAASpacing.x2) {
            LAAAtelierIrisIdleStage(
                size: irisSize,
                isActive: irisAnimationActive,
                promptActive: promptFocused || !atelier.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            )
            VStack(spacing: LAASpacing.x1) {
                Text(verbatim: LAAStaff.design.name)
                    .laaTextStyle(.title)
                    .foregroundStyle(LAAColor.text)
                    .multilineTextAlignment(.center)
                Text(verbatim: "Atelier · \(LAAStaff.design.role)")
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
                    .multilineTextAlignment(.center)
            }
            welcome
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, desktop ? LAASpacing.x2 : LAASpacing.x1)
        .padding(.bottom, LAASpacing.x1)
        .accessibilityIdentifier("laa.atelier.empty")
    }

    private func composer(_ snapshot: LAAStudioSnapshot, capability: LAAAtelierCapability) -> some View {
        LAAAtelierComposer(session: atelier, snapshot: snapshot, capability: capability, sourceWorks: sourceWorks,
                           focused: $promptFocused, bridgeAvailable: LAAStudioData.available(bridge)) {
            promptFocused = false
            if desktop { recentFocused = true }
            Task { await atelier.submit(snapshot, bridge: bridge) }
        }
    }

    nonisolated static func atelierFailureMessage(for job: LAAStudioRecord) -> String {
        if job.status == "approval" { return LAACopy.Studio.approvalOnMac }
        if job.awaitingAtelierRecovery {
            return "Astrantiaが依頼を受信していません。再試行する前に状況を確認してください。"
        }
        if job.status == "failed" || job.status == "interrupted" || job.status == "stopped" {
            let reported = job.report?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !reported.isEmpty && reported != "Check Astrantia on the Mac for a saved output before retrying." {
                return reported
            }
            if job.status == "stopped" { return "" }
            return "制作を完了できませんでした。再試行する前にMacのAstrantiaで保存済みの出力を確認してください。"
        }
        return ""
    }

    private func engineLabel(for job: LAAStudioRecord, in snapshot: LAAStudioSnapshot) -> String? {
        guard let provider = job.request.generate?.provider else { return nil }
        return snapshot.atelier?.mediaOptions.first { $0.kind == job.request.generate?.kind }?
            .engines.first { $0.id == provider }?.label ?? provider
    }

    @ViewBuilder private func jobStatus(_ snapshot: LAAStudioSnapshot) -> some View {
        if let job = displayedJob, atelier.pendingID == nil {
            if job.active, job.request.generate != nil {
                let phase = LAAAtelierCraftPhase(status: job.status, phase: job.report?.phase)
                VStack(spacing: LAASpacing.x3) {
                    LAAAtelierIrisCraftView(
                        size: desktop ? 124 : 164,
                        status: LAAStudioPresentation.status(job.status),
                        phase: phase,
                        start: atelier.firstSeen[job.id] ?? MessageTimestampFormatter.date(from: job.updatedAt),
                        isActive: irisAnimationActive && phase != nil,
                        centered: true
                    )
                    if job.canStop {
                        Button { Task { await atelier.stop(job, bridge: bridge) } } label: { Text(verbatim: "Stop") }
                            .laaButton(.secondary)
                            .disabled(atelier.busy)
                            .accessibilityIdentifier("laa.atelier.stop")
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, LAASpacing.x4)
                .accessibilityIdentifier("laa.atelier.job.status")
            } else {
                let isAttention = job.awaitingAtelierRecovery || job.status == "failed" || job.status == "interrupted"
                let detailText = Self.atelierFailureMessage(for: job)
                VStack(alignment: .leading, spacing: LAASpacing.x2) {
                    HStack(alignment: .center, spacing: LAASpacing.x2) {
                        HStack(spacing: LAASpacing.x1) {
                            if isAttention {
                                Text(verbatim: "▲")
                                    .laaTextStyle(.note)
                                    .foregroundStyle(LAAColor.attention)
                                    .accessibilityHidden(true)
                            }
                            Text(verbatim: LAAStudioPresentation.status(job.status))
                                .laaTextStyle(.body)
                                .fontWeight(.semibold)
                                .foregroundStyle(isAttention ? LAAColor.attention : LAAColor.text)
                            if let label = engineLabel(for: job, in: snapshot) {
                                Text(verbatim: "· \(label)")
                                    .laaTextStyle(.secondary)
                                    .foregroundStyle(LAAColor.secondaryText)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                        if job.canStop {
                            Button { Task { await atelier.stop(job, bridge: bridge) } } label: { Text(verbatim: "Stop") }
                                .laaButton(.text).disabled(atelier.busy).accessibilityIdentifier("laa.atelier.stop")
                        } else if job.awaitingAtelierRecovery || ["failed", "interrupted"].contains(job.status) {
                            if job.awaitingAtelierRecovery {
                                Button { Task { _ = await checkJob(job.id) } } label: { Text(verbatim: "Check Status") }
                                    .laaButton(.text).disabled(atelier.busy).accessibilityIdentifier("laa.atelier.job.check")
                            }
                            if job.revisionRoute(in: snapshot) == .atelier {
                                Button { retryJob = job } label: { Text(verbatim: "Retry") }
                                    .laaButton(.secondary).disabled(atelier.blocksStart)
                                    .accessibilityIdentifier("laa.atelier.retry")
                            }
                            if !job.awaitingAtelierRecovery {
                                Button {
                                    dismissedJobIDs.insert(job.id)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: LAAIconSize.inline, weight: .semibold))
                                        .foregroundStyle(LAAColor.secondaryText)
                                        .frame(minWidth: LAASpacing.minimumTouchTarget, minHeight: LAASpacing.minimumTouchTarget)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(Text(verbatim: "エラー表示を閉じる"))
                                .accessibilityIdentifier("laa.atelier.job.dismiss")
                            }
                        }
                    }
                    .accessibilityIdentifier("laa.atelier.job.status")
                    if !detailText.isEmpty {
                        Text(verbatim: detailText)
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("laa.atelier.job.detail")
                    }
                }
                .padding(.vertical, LAASpacing.x3)
                .overlay(alignment: .top) { LAAListDivider().allowsHitTesting(false) }
                .overlay(alignment: .bottom) { LAAListDivider().allowsHitTesting(false) }
            }
        }
        if !atelier.storageFailure, let notice = atelier.notice {
            Text(verbatim: notice).laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
        }
        if let id = atelier.pendingID, !atelier.busy, !atelier.storageFailure {
            HStack {
                Button { Task { _ = await checkJob(id) } } label: { Text(verbatim: LAACopy.Studio.check) }
                    .laaButton(.text).accessibilityIdentifier("laa.atelier.check")
                if atelier.knownMissing, snapshot.atelier != nil {
                    Button { Task { await atelier.resend(snapshot, bridge: bridge) } } label: { Text(verbatim: "Resend") }
                        .laaButton(.secondary).accessibilityIdentifier("laa.atelier.resend")
                }
            }
        }
    }

    private var receiptRecovery: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x1) {
            Text(verbatim: atelier.notice ?? LAACopy.Studio.saveFailed)
                .laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
            Button { atelier.recoverStorage() } label: { Text(verbatim: "Retry Receipt Storage") }
                .laaButton(.text).accessibilityIdentifier("laa.atelier.receipt.retry")
            if atelier.canDiscardUnreadable {
                Button { confirmDiscardReceipt = true } label: { Text(verbatim: "Clear Unreadable Receipt") }
                    .laaButton(.text).accessibilityIdentifier("laa.atelier.receipt.clear")
            }
        }.padding(.horizontal, LAASpacing.horizontal)
    }

    private func submitRevision(_ job: LAAStudioRecord) async {
        guard canDisplay, let authorization = presentation, !atelier.blocksStart else { return }
        // A provider can save its output before the final completion report.
        // Do not create a second job if a fresh read now sees that output.
        guard let checked = await checkJob(job.id), checked.canRequestAgain,
              !job.awaitingAtelierRecovery || checked.awaitingAtelierRecovery else { return }
        do {
            let fresh = try await LAAStudioData.snapshot(bridge)
            guard authorization == currentPresentation, !fresh.atelierChecksAreCached else { return }
            let pieces = await Task.detached(priority: .userInitiated) {
                LAAAtelierWorkItem.collect(fresh, records: fresh.requests + [checked])
            }.value
            guard authorization == currentPresentation else { return }
            if checked.status != "completed", pieces.contains(where: { $0.record?.id == job.id || $0.asset.requestId == job.id }) {
                await load()
                if authorization == currentPresentation {
                    error = "この依頼の出力はすでに保存されています。Atelierの一覧、またはMacのAstrantiaで確認してください。"
                }
                return
            }
            await atelier.submit(fresh, retry: checked, bridge: bridge)
        } catch {
            if authorization == currentPresentation { self.error = LAAStudioData.message(error) }
        }
    }

    private var recentList: some View {
        let items = Self.atelierRecentItems(cachedPieces)
        let ids = items.map(\.id)
        return VStack(alignment: .leading, spacing: 0) {
            if !items.isEmpty {
                LAASectionHeader("Recent").padding(.bottom, LAASpacing.x1)
                LazyVStack(spacing: 0) {
                    ForEach(items) { item in
                        LAAAtelierRecentRow(item: item, selected: desktop && detail == .piece(item.id)) {
                            if desktop {
                                userClearedDetail = false
                                detail = .piece(item.id)
                                recentFocused = true
                            } else {
                                preview = item
                            }
                        }
                    }
                }
            }
        }
        #if targetEnvironment(macCatalyst)
        .focusable()
        .focusEffectDisabled()
        .focused($recentFocused)
        .onKeyPress(.upArrow) { move(-1, in: ids) }
        .onKeyPress(.downArrow) { move(1, in: ids) }
        .onKeyPress(.return) {
            guard let first = LAAStudioDesktopNavigation.returnAtelierPiece(currentID: selectedPiece?.id, in: ids) else {
                return .ignored
            }
            userClearedDetail = false
            detail = .piece(first)
            return .handled
        }
        .onKeyPress(.space) {
            guard let selectedPiece else { return .ignored }
            preview = selectedPiece
            return .handled
        }
        #endif
    }

    private func move(_ offset: Int, in ids: [String]) -> KeyPress.Result {
        guard let next = LAAStudioDesktopNavigation.stepAtelierPiece(currentID: selectedPiece?.id, in: ids, delta: offset) else {
            return .ignored
        }
        userClearedDetail = false
        detail = .piece(next)
        return .handled
    }

    private func works(_ snapshot: LAAStudioSnapshot) -> some View {
        LAAStudioAllWorksView(snapshot: snapshot, submitted: submitted, reviewed: reviewed, desktop: desktop,
                              desktopSelection: desktopSelection, onOpen: { openDetail(.work($0.id)) },
                              onRequest: { openDetail(.request($0.id)) },
                              onNew: { openDetail(.create) }, onRules: { openDetail(.rules) },
                              onLibrary: { open(.catalog) },
                              onOpenLibraryKind: { key in
                                  if let target = Library.allCases.first(where: { $0.rawValue.lowercased() == key.lowercased() }) {
                                      open(target)
                                  }
                              })
    }
    private var desktopSelection: LAAStudioDesktopSelection? {
        switch detail {
        case .work(let id): .work(id)
        case .request(let id): .request(id)
        default: nil
        }
    }

    private func openDetail(_ item: Detail) {
        guard canDisplay else { return }
        if desktop {
            userClearedDetail = false
            detail = item
        } else {
            phoneDetail = item
        }
    }

    private func open(_ item: Library) {
        if desktop {
            userClearedDetail = false
            detail = .library(item)
        } else {
            libraryPage = item
        }
    }

    @ViewBuilder private func libraryDetail(_ item: Library) -> some View {
        if canDisplay, let snapshot {
            switch item {
            case .principles, .catalog:
                ScrollView {
                    VStack(alignment: .leading, spacing: LAASpacing.x3) {
                        if snapshot.supportsV2 { LAAStudioCatalogView(snapshot: snapshot, showsPrinciples: item == .principles) }
                        else if item == .principles {
                            ForEach(snapshot.principles) { principle in Text(verbatim: principle.name).laaTextStyle(.body) }
                        } else {
                            Text(verbatim: "カタログを開くにはMacのアプリを更新してください。")
                                .laaTextStyle(.body).foregroundStyle(LAAColor.secondaryText)
                        }
                    }.padding(LAASpacing.horizontal)
                }.navigationTitle(Text(verbatim: item.rawValue))
            case .references:
                LAAStudioReferencePicker(browsing: true) { _ in }
            case .review:
                LAAStudioAllWorksView(snapshot: snapshot, submitted: nil, reviewed: reviewed, desktop: false, reviewOnly: true)
            }
        }
    }

    private func canRender(_ detail: Detail) -> Bool {
        guard canDisplay, let snapshot else { return false }
        switch detail {
        case .piece(let id):
            return (desktop && section == .atelier && atelierGenerating && id == latest?.id) || piecesByID[id] != nil
        case .work(let id):
            return snapshot.projects.contains { $0.id == id }
        case .request(let id):
            return atelier.localRecords[id] != nil || snapshot.requests.contains { $0.id == id } || submitted?.id == id
        case .create, .rules, .library:
            return true
        }
    }

    @ViewBuilder private var desktopDetail: some View {
        if let detail, canRender(detail) {
            renderDetail(detail)
        } else if section == .drive {
            driveDesktopDetail()
        } else if canDisplay {
            emptyDesktopDetail
        }
    }

    @ViewBuilder private var emptyDesktopDetail: some View {
        switch section {
        case .works:
            LAAMacEmptyDetail(
                symbol: "square.grid.2x2",
                title: "作品を選んでください。",
                message: "左の一覧から作品または制作依頼を選ぶと、ここに詳細を表示します。"
            )
            .accessibilityIdentifier("laa.studio.works.emptyDetail")
        case .atelier:
            if latest != nil {
                LAAMacEmptyDetail(symbol: "photo", title: "Preview")
            } else {
                LAAMacEmptyDetail(
                    symbol: "sparkles",
                    title: "Atelier",
                    message: "左の入力欄から制作を始めると、ここにプレビューを表示します。"
                )
            }
        case .drive:
            driveDesktopDetail()
        }
    }

    @ViewBuilder private func renderDetail(_ detail: Detail) -> some View {
        if canDisplay, let snapshot {
            switch detail {
            case .piece(let id):
                if desktop, section == .atelier, atelierGenerating, id == latest?.id {
                    LAAMacEmptyDetail(symbol: "hourglass", title: "In Production")
                } else if let piece = piecesByID[id] {
                    LAAAtelierDetail(item: piece, providerLabel: providerLabel(piece), authorizedRevision: bridge.revision)
                }
            case .work(let id):
                if let work = snapshot.projects.first(where: { $0.id == id }) {
                    LAAStudioWorkView(project: work, snapshot: snapshot)
                }
            case .request(let id):
                if let record = atelier.localRecords[id] ?? snapshot.requests.first(where: { $0.id == id }) ?? (submitted?.id == id ? submitted : nil) {
                    LAAStudioRequestView(initial: record, initialProject: snapshot.projects.first { $0.id == record.request.projectId },
                                         snapshot: snapshot, atelierBlocked: atelier.blocksStart, onAtelierRevision: { retryJob = $0 })
                }
            case .create: LAAStudioCreateView(snapshot: snapshot, embedded: desktop)
            case .rules: LAADriveOperatingRulesView(surface: .studio, onBack: desktop ? { self.detail = nil } : nil)
            case .library(let item): libraryDetail(item)
            }
        }
    }

    private func providerLabel(_ item: LAAAtelierWorkItem) -> String? {
        guard let id = item.record?.request.generate?.provider else { return nil }
        return snapshot?.atelier?.mediaOptions.first { $0.kind == item.record?.request.generate?.kind }?
            .engines.first { $0.id == id }?.label ?? id
    }

    private func switchTo(_ item: Section) {
        guard section != item else { return }
        promptFocused = false
        userClearedDetail = false
        section = item
        detail = item == .atelier ? latest.map { .piece($0.id) } : nil
        if desktop && item == .atelier { recentFocused = true }
    }

    private func focusPrompt() {
        switchTo(.atelier)
        Task { @MainActor in
            await Task.yield()
            promptFocused = true
        }
    }

    private func clearDisplay() {
        snapshot = nil; snapshotETag = nil; submitted = nil; snapshotRevision += 1
        hasLoadedLiveSnapshot = false
        userClearedDetail = false
        pendingSectionDetail = nil
        cachedPieces = []; sourceWorks = []; piecesByID = [:]; reviewed = [:]; reviewChecks = [:]
        detail = nil; phoneDetail = nil; libraryPage = nil; preview = nil; retryJob = nil
        dismissedJobIDs = []
        confirmDiscardReceipt = false; promptFocused = false; recentFocused = false
    }

    private func reconcileDetail(pieceIDs: Set<String>? = nil) {
        guard desktop, let snapshot else { return }
        let projectIDs = Set(snapshot.projects.map(\.id))
        var requestIDs = Set(snapshot.requests.map(\.id))
        requestIDs.formUnion(atelier.localRecords.keys)
        if let submitted { requestIDs.insert(submitted.id) }
        let next = LAAStudioDesktopNavigation.reconcileLiveDetail(
            detail,
            pieceIDs: pieceIDs,
            projectIDs: projectIDs,
            requestIDs: requestIDs
        )
        if next != detail {
            detail = next
        }
    }

    static func resolveStudioTarget(
        _ id: String,
        snapshot: LAAStudioSnapshot,
        localRecords: [String: LAAStudioRecord]
    ) -> Detail? {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if snapshot.projects.contains(where: { $0.id == trimmed }) {
            return .work(trimmed)
        }
        if localRecords[trimmed] != nil || snapshot.requests.contains(where: { $0.id == trimmed }) {
            return .request(trimmed)
        }
        return nil
    }

    private func resolvePendingStudioTarget() {
        guard canDisplay, let id = searchRouter.pendingStudioID, !id.isEmpty, let snapshot else { return }
        if let target = Self.resolveStudioTarget(id, snapshot: snapshot, localRecords: atelier.localRecords) {
            searchRouter.pendingStudioID = nil
            if desktop {
                userClearedDetail = false
                if section != .works {
                    pendingSectionDetail = target
                    section = .works
                } else {
                    detail = target
                }
            } else {
                section = .works
                phoneDetail = target
            }
        } else if hasLoadedLiveSnapshot {
            searchRouter.pendingStudioID = nil
        }
    }

    private func updatePresentation(_ key: PresentationKey) {
        guard key != presentation else { return }
        if let old = presentation {
            LAAStudioCache.invalidateDisplay(scope: old.scope)
            LAAStudioThumbnailCache.shared.clear()
            atelier.connect(nil)
        }
        clearDisplay()
        error = nil; loading = false; loadInFlight = false; reloadAfterCompletion = false
        presentation = key
        atelier.connect(key.authorized ? key.scope : nil)
    }

    private func poll(_ pollKey: LAAStudioPollKey, authorization: PresentationKey) async {
        guard authorization == currentPresentation else { return }
        updatePresentation(authorization)
        // Never restore display bytes before a read has verified this pairing.
        guard pollKey.shouldPoll else { return }
        await load()
        while !Task.isCancelled {
            let interval = snapshot == nil ? 3 : 8
            do { try await Task.sleep(for: .seconds(interval)) } catch { return }
            await load()
        }
    }

    private func pollJob(_ key: JobPollKey) async {
        guard key.active, let id = key.id else { return }
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard key.revision == bridge.revision, canDisplay else { return }
            if let record = await checkJob(id), !record.active { return }
            if atelier.knownMissing { return }
        }
    }

    private func checkJob(_ id: String) async -> LAAStudioRecord? {
        guard canDisplay else { return nil }
        let record = await atelier.reconcile(id, bridge: bridge)
        if record?.status == "completed" {
            // Accepting a terminal result changes the polling task identity;
            // reload independently so cancellation can't abort the new snapshot.
            let revision = bridge.revision
            Task { @MainActor in
                guard revision == bridge.revision else { return }
                await load(completed: true)
            }
        }
        return record
    }

    private func load(refreshReviews: Bool = false, completed: Bool = false, userInitiated: Bool = false) async {
        guard canDisplay, let authorization = presentation else { return }
        if loadInFlight {
            if completed || userInitiated { reloadAfterCompletion = true }
            return
        }
        loadInFlight = true
        let showLoading = Self.showsVisibleLoading(hasSnapshot: snapshot != nil, hasError: error != nil, userInitiated: userInitiated)
        if showLoading { loading = true }
        defer {
            if presentation == authorization {
                loadInFlight = false
                if showLoading { loading = false }
                if reloadAfterCompletion {
                    reloadAfterCompletion = false
                    Task { await load(refreshReviews: true) }
                }
            }
        }
        do {
            let requestETag = Self.conditionalRequestETag(hasSnapshot: snapshot != nil, etag: snapshotETag)
            let fetched = try await LAAStudioData.snapshot(bridge, ifNoneMatch: requestETag)
            guard authorization == currentPresentation, !Task.isCancelled else { return }
            switch fetched {
            case .notModified(let etag):
                if let etag, !etag.isEmpty { snapshotETag = etag }
                guard let current = snapshot else {
                    snapshotETag = nil
                    let fresh = try await LAAStudioData.snapshot(bridge, ifNoneMatch: nil)
                    guard authorization == currentPresentation, !Task.isCancelled else { return }
                    if case .updated(let result, let freshETag) = fresh {
                        await applyFetchedSnapshot(result, etag: freshETag, authorization: authorization, refreshReviews: refreshReviews)
                    }
                    return
                }
                hasLoadedLiveSnapshot = true
                error = current.online ? nil : LAACopy.Studio.disconnected
                if current.supportsV2 { await checkReviews(current, authorization: authorization, force: refreshReviews) }
            case .updated(let result, let etag):
                await applyFetchedSnapshot(result, etag: etag, authorization: authorization, refreshReviews: refreshReviews)
            }
        } catch is CancellationError { }
        catch {
            if authorization != currentPresentation { updatePresentation(currentPresentation); return }
            guard !Task.isCancelled else { return }
            if LAAStudioData.isAuthorizationFailure(error) {
                LAAStudioCache.invalidateDisplay(scope: authorization.scope)
                LAAStudioThumbnailCache.shared.clear()
                clearDisplay()
            } else if LAAStudioData.isTransportInterruption(error) || snapshot != nil {
                snapshot?.stale = true
                // Local stale flag diverges from the last server ETag; force a full
                // 200 on reconnect so `stale` clears cleanly.
                snapshotETag = nil
            }
            self.error = LAAStudioData.message(error)
        }
    }

    private func applyFetchedSnapshot(_ result: LAAStudioSnapshot, etag: String?, authorization: PresentationKey, refreshReviews: Bool) async {
        snapshotETag = etag
        hasLoadedLiveSnapshot = true
        atelier.observe(result)
        if !result.sameContent(as: snapshot) {
            if snapshot?.projects != result.projects || snapshot?.requests != result.requests { snapshotRevision += 1 }
            snapshot = result
            reconcileDetail()
            #if DEBUG
            if LAAStudioData.fixture == nil { LAAStudioCache.saveSnapshot(result, scope: authorization.scope) }
            #else
            LAAStudioCache.saveSnapshot(result, scope: authorization.scope)
            #endif
        }
        error = result.online ? nil : LAACopy.Studio.disconnected
        if let submitted, result.requests.contains(where: { $0.id == submitted.id }) { self.submitted = nil }
        if result.supportsV2 { await checkReviews(result, authorization: authorization, force: refreshReviews) }
    }

    private func checkReviews(_ snapshot: LAAStudioSnapshot, authorization: PresentationKey, force: Bool) async {
        let before = reviewed
        for project in LAAStudioPresentation.awaitingReview(snapshot) {
            let key = project.id + "-" + String(project.revision)
            if !force, let checked = reviewChecks[key], Date().timeIntervalSince(checked) < 60 { continue }
            guard authorization == currentPresentation, !Task.isCancelled else { return }
            if let detail = try? await LAAStudioData.project(project.id, bridge: bridge) {
                guard authorization == currentPresentation, !Task.isCancelled else { return }
                reviewChecks[key] = Date()
                if detail.reviews.contains(where: { $0.target == .project && $0.revision == project.revision && $0.verdict != nil }) {
                    reviewed[project.id] = project.revision
                } else { reviewed.removeValue(forKey: project.id) }
            }
        }
        // Write only on a change: this runs on every poll, mostly with nothing awaiting review.
        if authorization == currentPresentation, reviewed != before {
            LAAStudioCache.save(reviewed, scope: authorization.scope, item: "reviewed")
        }
    }
}

/// Unified 3-section header chrome for Astrantia (`Atelier` / `Works` / `Drive`),
/// matching Today's Liquid Glass segmented track on iPhone and underline bar on Mac Catalyst.
struct LAAStudioTabChrome: View {
    @Binding var section: LAAStudioHomeView.Section
    let canReload: Bool
    var driveIsGrid: Bool = true
    var showsDriveLayoutToggle: Bool = false
    var onToggleDriveLayout: (() -> Void)? = nil
    let reload: () -> Void

    @Environment(\.laaDesktop) private var desktop
    @Environment(\.laaBehindSettingsCard) private var behindSettingsCard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Namespace private var highlight
    @State private var hovered: LAAStudioHomeView.Section?

    nonisolated static func showsHeaderActions(behindSettingsCard: Bool) -> Bool {
        !behindSettingsCard
    }

    private var hitHeight: CGFloat {
        desktop ? LAAControl.Mac.hitArea * LAAType.platformScale : LAAControl.IPhone.hitArea
    }

    private var trackHeight: CGFloat {
        desktop ? LAATabHeaderLayout.innerTabTrackHeightMac : LAATabHeaderLayout.innerTabTrackHeightIPhone
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LAASpace.s12) {
            LAATabHeaderRow(title: LAACopy.tabTitle(.studio), identifier: "laa.assets.title") {
                if Self.showsHeaderActions(behindSettingsCard: behindSettingsCard) {
                    HStack(spacing: LAAButtonMetrics.clusterSpacing) {
                        if section == .drive && showsDriveLayoutToggle, let onToggleDriveLayout {
                            LAAChromeIconButton(
                                systemName: driveIsGrid ? "list.bullet" : "square.grid.2x2",
                                label: driveIsGrid ? "List View" : "Grid View",
                                identifier: "laa.drive.layout",
                                action: onToggleDriveLayout
                            )
                        }
                        LAAChromeIconButton(systemName: "arrow.clockwise", label: LAACopy.Studio.refresh,
                                            identifier: "laa.studio.refresh", action: reload)
                            .disabled(!canReload)
                    }
                    .fixedSize()
                }
            }
            sectionSelector
        }
        .padding(.horizontal, LAASpacing.horizontal)
        .padding(.top, desktop ? LAATabHeaderLayout.topInsetMac : LAATabHeaderLayout.topInsetIPhone)
        .padding(.bottom, LAASpace.s8)
    }

    private var sectionSelector: some View {
        let items = LAAStudioHomeView.Section.allCases
        return HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element) { index, item in
                let selected = section == item
                if !desktop && index > 0 {
                    Rectangle()
                        .fill(LAAColor.separator)
                        .frame(width: LAAStroke.rule, height: LAASpace.s12)
                        .opacity(section != item && section != items[index - 1] ? 1 : 0)
                        .accessibilityHidden(true)
                }
                Button {
                    if reduceMotion {
                        section = item
                    } else {
                        withAnimation(.spring(response: LAAMotionToken.snappy.response,
                                              dampingFraction: LAAMotionToken.snappy.damping)) {
                            section = item
                        }
                    }
                } label: {
                    Text(verbatim: item.rawValue)
                        .laaTextStyle(.secondary)
                        .fontWeight(selected ? .semibold : .medium)
                        .foregroundStyle(selected ? LAAColor.link : LAAColor.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .padding(.horizontal, desktop ? LAASpace.s12 : LAASpace.s8)
                        .frame(maxWidth: desktop ? nil : .infinity,
                               minHeight: desktop ? trackHeight : LAATabHeaderLayout.innerTabPillHeightIPhone)
                        .background {
                            if selected && !desktop {
                                // laa-design:allow pill Selection inside the glass segmented track follows the OS shape.
                                Capsule()
                                    .fill(LAAColor.selectionFill)
                                    .overlay(
                                        // laa-design:allow pill Matching subtle outline for crisp glass contrast.
                                        Capsule().strokeBorder(LAAColor.link.opacity(0.28), lineWidth: LAAStroke.rule)
                                    )
                                    .matchedGeometryEffect(id: "studio.section.pill", in: highlight)
                            } else if desktop && hovered == item && !selected {
                                RoundedRectangle(cornerRadius: LAARadius.selection)
                                    .fill(LAAColor.subtleSurface)
                            }
                        }
                        .overlay(alignment: .bottom) {
                            if desktop && selected {
                                Rectangle()
                                    .fill(LAAColor.link)
                                    .frame(height: LAAStroke.ruleStrong)
                                    .padding(.horizontal, LAASpace.s12)
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(minHeight: hitHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    if inside { hovered = item } else if hovered == item { hovered = nil }
                }
                .accessibilityLabel(Text(verbatim: item.rawValue))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier(item == .drive ? "studio.drive" : "laa.atelier.section.\(item.rawValue.lowercased())")
            }
        }
        .padding(.horizontal, LAASpace.s4)
        .frame(height: (!desktop && !typeSize.isAccessibilitySize) ? trackHeight : nil)
        .modifier(LAAStudioSectionTrackModifier(desktop: desktop))
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .overlay(alignment: .bottom) {
            if desktop {
                LAAListDivider().allowsHitTesting(false)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.atelier.sections")
    }
}

private struct LAAStudioSectionTrackModifier: ViewModifier {
    let desktop: Bool
    func body(content: Content) -> some View {
        if desktop {
            content
        } else {
            content.laaGlassCapsule(interactive: false)
        }
    }
}
#endif
