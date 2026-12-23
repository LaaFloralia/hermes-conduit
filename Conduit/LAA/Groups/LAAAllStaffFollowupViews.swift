#if LAA_BUILD
import LAAKit
import SwiftUI

extension LAACopy {
    enum AllStaffFollowups {
        static let title = "依頼一覧"
        static let buttonLabel = "依頼一覧"
        static let buttonHint = "All Staffで指示した依頼の進捗・成果物の確認とクローズを行います"
        // Kept for backward compatibility with existing unit tests.
        static let tabActive = "進行・確認待ち"
        static let tabPendingOwner = "確認待ち"
        static let tabInProgress = "進行中"
        static let tabHistory = "完了履歴"
        static let pendingOwnerSection = "完了確認待ち"
        static let pendingAttentionSection = "要確認・残件あり"
        static let pendingQuietSection = "通常の完了（一覧のみ）"
        static let quietCompletedNote = "一覧へ記録済み"
        static let inProgressSection = "対応中"
        static let readySection = "着手待ち"
        static let waitingSection = "待機中（完了後予約）"
        static let emptyPendingTitle = "確認待ちの依頼はありません"
        static let emptyPendingNote = "完了報告が届いた依頼がここに並び、成果物を確認してクローズできます。"
        static let emptyTitle = "進行中の依頼はありません"
        static let emptyNote = "All Staffで指示した依頼や完了後予約がここにまとまります。"
        static let emptyHistoryTitle = "完了履歴はまだありません"
        static let emptyHistoryNote = "クローズまたは取り消した依頼がここに記録されます。"
        static let selectPromptTitle = "依頼を選択"
        static let selectPromptNote = "左の一覧から項目を選ぶと成果物とクローズ操作が表示されます。"
        static let add = "追加"
        static let edit = "編集"
        static let save = "保存"
        static let cancelItem = "取り消す"
        static let deleteItem = "削除"
        static let runNow = "All Staffへ渡す"
        static let confirmDoneAction = "完了してクローズ"
        static let confirmDoneProgress = "更新中…"
        static let confirmDoneHint = "内容を確認し、この依頼を完了としてクローズします"
        static let bulkConfirmButton = "すべて完了にする"
        static let bulkConfirmTitle = "確認待ちをすべて完了にしますか？"
        static let bulkConfirmAction = "すべて完了にしてクローズ"
        static let reopenAction = "差し戻す・追加指示"
        static let reopenHistoryAction = "再オープンして依頼"
        static let reopenPlaceholder = "追加で直したい点や確認したいことを入力"
        static let reopenSubmit = "差し戻してAll Staffへ送る"
        static let completionSectionTitle = "成果の要点"
        static let activeSummaryTitle = "進捗・内容"
        static let verifiedArtifactsTitle = "成果物"
        static let requestSectionTitle = "依頼の概要"
        static let technicalSectionTitle = "技術詳細"
        static let metaSectionTitle = "対応情報"
        static let ownerConfirmedBadge = "完了確認済み"
        static let cancelledBadge = "取消済み"
        static let swipeClose = "完了"
        static let swipeCancel = "取消"
        static let confirmLockedRunTitle = "社長承認ロック中の項目です"
        static let confirmLockedRunAction = "確認してAll Staffへ渡す"
        static let confirmLockedRunNote = "この項目は社長承認ロック対象です。All Staffチャットへ指示を渡し、Monetと着手確認を行います（プロジェクトのロック自体は自動解除されません）。"
        static let confirmDeleteTitle = "この依頼を削除しますか？"
        static let confirmCancelTitle = "この依頼を取り消しますか？"
        static let lockBadge = "社長承認ロック"
        static let fieldTitle = "依頼タイトル"
        static let fieldTitlePlaceholder = "例: Gazania改修の着手確認"
        static let fieldSummary = "簡潔な要約（任意）"
        static let fieldSummaryPlaceholder = "一覧で見やすい一言メモ"
        static let fieldInstruction = "依頼内容"
        static let fieldTriggerType = "開始タイミング・完了待ち条件"
        static let fieldConditionText = "条件メモ"
        static let fieldConditionPlaceholder = "例: Harness最適化が完了したら"
        static let fieldSessions = "対象セッションID（カンマまたは改行区切り）"
        static let fieldProject = "対象プロジェクトID（任意）"
        static let fieldRequirements = "対象要件ID（任意・カンマ区切り）"
        static let fieldAfterAt = "実行可能になる日時"
        static let fieldAssignTo = "担当候補（任意）"
        static let fieldRequireApproval = "着手前に社長承認を必須にする"
        static let assignAuto = "指定なし（Monet調整）"
        static let newTitle = "依頼を追加"
        static let editTitle = "依頼を編集"
        static let unpairedNotice = "MacのBridgeと接続すると依頼一覧を読み込めます。"
        static let refresh = "更新"
        static func activeBadgeValue(active: Int, pendingOwner: Int) -> String {
            if pendingOwner > 0 { return "確認待ち\(pendingOwner)件・進行\(active)件" }
            return active > 0 ? "\(active)件進行中" : "依頼なし"
        }
        static func activeBadgeValue(_ count: Int) -> String { activeBadgeValue(active: count, pendingOwner: 0) }
    }
}

/// All Staff-only toolbar request list button (vector SF Symbol, no emoji) with
/// a right-top dot only while completion reports await the owner's confirmation.
struct LAAAllStaffFollowupButton: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var bridge: LAABridgeSession
    @ObservedObject private var store = LAAAllStaffFollowupsStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var showSheet = false

    private var showsDot: Bool {
        LAAAllStaffComposerBadges.followupDot(items: store.items)
    }

    var body: some View {
        Button {
            Haptics.selection()
            showSheet = true
        } label: {
            LAAChromeIconSurface(systemName: "checklist", tint: LAAColor.secondaryText, badgeCount: showsDot ? 1 : 0,
                                 badgeIdentifier: "laa.allStaff.followup.badge", badgeDot: true,
                                 probeIdentifier: "laa.allStaff.followup.button")
        }
        .buttonStyle(LAATactilePressButtonStyle())
        .accessibilityLabel(Text(verbatim: LAACopy.AllStaffFollowups.buttonLabel))
        .accessibilityValue(Text(verbatim: LAACopy.AllStaffFollowups.activeBadgeValue(
            active: store.activeCount,
            pendingOwner: store.pendingOwnerCount
        )))
        .accessibilityHint(Text(verbatim: LAACopy.AllStaffFollowups.buttonHint))
        .accessibilityIdentifier("laa.allStaff.followup.button")
        .macTooltip(LAACopy.AllStaffFollowups.buttonLabel)
        .task(id: "\(bridge.status)|\(bridge.revision)") {
            await store.refreshIfStale(bridge)
        }
        // Mac's main scene is already active at launch; `initial` covers that first phase.
        .onChange(of: scenePhase, initial: true) { _, phase in
            guard phase == .active else { return }
            Task { await store.refreshIfStale(bridge) }
        }
        .sheet(isPresented: $showSheet) {
            LAAAllStaffFollowupSheet(onClose: { showSheet = false })
                .environmentObject(appState)
                .environmentObject(bridge)
        }
    }
}

private struct LAAAllStaffDetailSelection: Identifiable, Equatable {
    let id: String
}

/// Pure selection reconciliation and keyboard-navigation logic for the Mac
/// All Staff request list split view. Keeps row highlights synchronized with
/// the active tab's visual order, preserves explicit Escape clearing across
/// refreshes, and steps cleanly with ↑/↓/Return.
enum LAAAllStaffFollowupDesktopSelection {
    static func rowScrollID(_ id: String) -> String {
        "laa.allStaff.followup.scroll.\(id)"
    }

    static func deduplicated(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        result.reserveCapacity(ids.count)
        for id in ids where seen.insert(id).inserted {
            result.append(id)
        }
        return result
    }

    /// Reconciles the current desktop selection against the active tab's
    /// displayed items. Keeps `current` if still visible; keeps `nil` after
    /// an explicit Escape (`userCleared == true`); otherwise selects the
    /// first visible item.
    static func reconcile(
        current: String?,
        navigableIDs: [String],
        userCleared: Bool
    ) -> String? {
        let unique = deduplicated(navigableIDs)
        if let current, unique.contains(current) { return current }
        guard !userCleared else { return nil }
        return unique.first
    }

    /// Steps through deduplicated `navigableIDs` for ↑ (`delta: -1`) or ↓ (`delta: 1`).
    static func step(current: String?, navigableIDs: [String], delta: Int) -> String? {
        let unique = deduplicated(navigableIDs)
        guard !unique.isEmpty else { return nil }
        let index = current.flatMap { unique.firstIndex(of: $0) }
        guard let next = LAAWorkDesktopList.next(current: index, count: unique.count, delta: delta) else {
            return nil
        }
        return unique[next]
    }

    /// Re-opens the first visible item on Return after Escape, leaving an
    /// existing selection unchanged.
    static func returnSelection(current: String?, navigableIDs: [String]) -> String? {
        guard current == nil else { return nil }
        return deduplicated(navigableIDs).first
    }

    /// Resolves the detail pane's item ID strictly within the active tab's
    /// visible rows so the detail pane never diverges from list selection.
    static func resolvedDetailID(current: String?, navigableIDs: [String]) -> String? {
        guard let current, deduplicated(navigableIDs).contains(current) else { return nil }
        return current
    }
}

/// All Staff Request List sheet: scannable 3-tab list (`確認待ち` / `進行中` / `完了履歴`),
/// swipe-to-close and bulk confirm, and a concise deliverable-first detail view
/// (modal sheet on iPhone, side-by-side detail pane on Mac).
struct LAAAllStaffFollowupSheet: View {
    let onClose: () -> Void
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var bridge: LAABridgeSession
    @ObservedObject private var store = LAAAllStaffFollowupsStore.shared
    @Environment(\.laaDesktop) private var laaDesktop
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion

    private enum Tab: String, CaseIterable, Identifiable {
        case pendingOwner, inProgress, history
        var id: String { rawValue }

        var title: String {
            switch self {
            case .pendingOwner: return LAACopy.AllStaffFollowups.tabPendingOwner
            case .inProgress: return LAACopy.AllStaffFollowups.tabInProgress
            case .history: return LAACopy.AllStaffFollowups.tabHistory
            }
        }
    }

    @State private var selectedTab: Tab
    @State private var hasAppliedInitialTab = false
    @State private var phoneSelection: LAAAllStaffDetailSelection?
    @State private var desktopSelectedID: String?
    @State private var userClearedSelection = false
    @FocusState private var listFocused: Bool
    @State private var editorItem: LAAAllStaffFollowup?
    @State private var showingCreate = false
    @State private var confirmingBulkClose = false
    @State private var actionError: String?
    @State private var feedbackNotice: String?

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }

    init(onClose: @escaping () -> Void) {
        self.onClose = onClose
        let initialStore = LAAAllStaffFollowupsStore.shared
        let initialTab: Tab = (initialStore.pendingOwnerCount > 0 || initialStore.items.isEmpty) ? .pendingOwner : .inProgress
        _selectedTab = State(initialValue: initialTab)
    }

    private var visibleItems: [LAAAllStaffFollowup] {
        switch selectedTab {
        case .pendingOwner:
            return store.pendingQuietItems.isEmpty
                ? store.pendingOwnerItems
                : store.pendingAttentionItems + store.pendingQuietItems
        case .inProgress: return store.workingItems
        case .history: return store.historyItems
        }
    }

    private var visibleItemIDs: [String] {
        LAAAllStaffFollowupDesktopSelection.deduplicated(visibleItems.map(\.id))
    }

    var body: some View {
        NavigationStack {
            Group {
                if bridge.status != .paired {
                    emptyState(
                        symbol: "link.badge.plus",
                        title: LAACopy.AllStaffFollowups.unpairedNotice,
                        note: nil,
                        showAdd: false
                    )
                } else if laaDesktop {
                    LAAMacListDetail(listWidth: 370) {
                        listColumn
                            .focusable()
                            .focusEffectDisabled()
                            .focused($listFocused)
                            .onAppear { listFocused = true }
                            .onKeyPress(.upArrow) {
                                stepDesktopSelection(by: -1)
                            }
                            .onKeyPress(.downArrow) {
                                stepDesktopSelection(by: 1)
                            }
                            .onKeyPress(.return) {
                                guard let next = LAAAllStaffFollowupDesktopSelection.returnSelection(
                                    current: desktopSelectedID,
                                    navigableIDs: visibleItemIDs
                                ) else { return .ignored }
                                userClearedSelection = false
                                desktopSelectedID = next
                                return .handled
                            }
                    } detail: {
                        desktopDetailPane
                    }
                    .onKeyPress(.escape) {
                        guard desktopSelectedID != nil else { return .ignored }
                        userClearedSelection = true
                        desktopSelectedID = nil
                        listFocused = true
                        return .handled
                    }
                } else {
                    listColumn
                }
            }
            .background(LAAColor.background.ignoresSafeArea())
            .navigationTitle(Text(verbatim: LAACopy.AllStaffFollowups.title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                LAAChromeToolbarItem(placement: .cancellationAction) {
                    LAACloseButton(action: onClose).accessibilityIdentifier("laa.allStaff.followup.close")
                }
                LAAChromeToolbarItem {
                    HStack(spacing: LAAButtonMetrics.clusterSpacing) {
                        LAAChromeIconButton(systemName: "arrow.clockwise", label: LAACopy.AllStaffFollowups.refresh,
                                            identifier: "laa.allStaff.followup.refresh") {
                            Task { await store.refresh(bridge) }
                        }
                        .disabled(store.loading || bridge.status != .paired)
                        LAAChromeIconButton(systemName: "plus", label: LAACopy.AllStaffFollowups.add,
                                            identifier: "laa.allStaff.followup.add") {
                            showingCreate = true
                        }
                        .disabled(bridge.status != .paired || store.unavailableOnBridge)
                    }
                    .fixedSize()
                }
            }
            .task(id: bridge.revision) {
                await store.refresh(bridge)
                applyInitialSelectionIfNeeded()
            }
            .onChange(of: selectedTab) { _, _ in
                syncDesktopSelection(resetUserCleared: true)
            }
            .onChange(of: visibleItemIDs, initial: true) { _, _ in
                syncDesktopSelection()
            }
            .onChange(of: store.items) { _, _ in
                applyInitialSelectionIfNeeded()
                syncDesktopSelection()
            }
            .laaMacSectionCommands(LAAMacSectionCommands(
                newTitle: LAACopy.AllStaffFollowups.newTitle,
                canCreate: bridge.status == .paired && !store.unavailableOnBridge,
                create: { showingCreate = true },
                canReload: bridge.status == .paired && !store.loading,
                reload: { Task { await store.refresh(bridge) } }
            ), enabled: !showingCreate && editorItem == nil)
            .sheet(isPresented: $showingCreate) {
                LAAAllStaffFollowupEditorSheet(editing: nil) {
                    showingCreate = false
                }
                .environmentObject(bridge)
            }
            .sheet(item: $editorItem) { item in
                LAAAllStaffFollowupEditorSheet(editing: item) {
                    editorItem = nil
                }
                .environmentObject(bridge)
            }
            .sheet(item: $phoneSelection) { selection in
                NavigationStack {
                    LAAAllStaffRequestDetailView(
                        itemID: selection.id,
                        embeddedInSplit: false,
                        onEdit: { target in
                            phoneSelection = nil
                            editorItem = target
                        },
                        onClosedItem: { message in
                            phoneSelection = nil
                            showFeedback(message)
                        },
                        onDismissDetail: { phoneSelection = nil },
                        onDismissSheet: {
                            phoneSelection = nil
                            onClose()
                        }
                    )
                    .environmentObject(appState)
                    .environmentObject(bridge)
                }
                .tint(LAAColor.link)
                .presentationBackground(LAAColor.background)
                .presentationDragIndicator(.visible)
            }
            .confirmationDialog(
                Text(verbatim: LAACopy.AllStaffFollowups.bulkConfirmTitle),
                isPresented: $confirmingBulkClose,
                titleVisibility: .visible
            ) {
                Button(LAACopy.AllStaffFollowups.bulkConfirmAction) {
                    confirmAllPending()
                }
                Button(role: .cancel) {} label: { Text(verbatim: LAACopy.cancel) }
            } message: {
                Text(verbatim: "確認待ちの\(store.pendingOwnerItems.count)件をすべて完了履歴へ移します。")
            }
        }
        .tint(LAAColor.link)
        .laaSheetSize(.page)
        .presentationBackground(LAAColor.background)
        .accessibilityIdentifier("laa.allStaff.followup.sheet")
    }

    private var listColumn: some View {
        VStack(spacing: 0) {
            tabBar
            statusBanners
            if selectedTab == .pendingOwner && store.pendingOwnerItems.count >= 2 {
                bulkConfirmBar
            }
            Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule).accessibilityHidden(true)
            listContent
        }
    }

    private var tabBar: some View {
        LAASegmentedControl(
            values: Tab.allCases,
            selection: $selectedTab,
            title: \.title,
            identifier: { "laa.allStaff.followup.tab.\($0.rawValue)" },
            count: { tab in
                switch tab {
                case .pendingOwner: return store.pendingOwnerItems.count
                case .inProgress: return store.workingItems.count
                case .history: return store.historyItems.count
                }
            },
            compact: laaDesktop
        )
        .padding(.horizontal, LAASpacing.horizontal)
        .padding(.vertical, LAASpacing.x2)
        .accessibilityIdentifier("laa.allStaff.followup.tabs")
    }

    @ViewBuilder
    private var statusBanners: some View {
        if let message = actionError {
            bannerRow(text: message, color: LAAColor.attention, symbol: "exclamationmark.circle")
                .accessibilityIdentifier("laa.allStaff.followup.error")
        } else if let notice = feedbackNotice {
            bannerRow(text: notice, color: LAAColor.positive, symbol: "checkmark.circle")
                .accessibilityIdentifier("laa.allStaff.followup.feedback")
        } else if let message = store.errorMessage {
            if !store.items.isEmpty && store.readIsStale {
                LAAReconnectNotice(active: store.loading)
                    .padding(.horizontal, LAASpacing.horizontal)
                    .padding(.bottom, LAASpacing.x2)
                    .accessibilityIdentifier("laa.allStaff.followup.error")
            } else {
                bannerRow(text: message, color: LAAColor.attention, symbol: "exclamationmark.circle")
                    .accessibilityIdentifier("laa.allStaff.followup.error")
            }
        }
    }

    private func bannerRow(text: String, color: Color, symbol: String) -> some View {
        HStack(alignment: .center, spacing: LAASpacing.x2) {
            Image(systemName: symbol)
                .font(.system(size: LAAType.secondarySize, weight: .regular))
                .foregroundStyle(color)
                .accessibilityHidden(true)
            Text(verbatim: text)
                .laaTextStyle(.secondary)
                .foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, LAASpacing.horizontal)
        .padding(.bottom, LAASpacing.x2)
    }

    private var bulkConfirmBar: some View {
        HStack(spacing: LAASpacing.x2) {
            Text(verbatim: "確認待ち \(store.pendingOwnerItems.count)件")
                .laaTextStyle(.note)
                .monospacedDigit()
                .foregroundStyle(LAAColor.secondaryText)
            Spacer(minLength: 0)
            Button {
                confirmingBulkClose = true
            } label: {
                HStack(spacing: LAASpacing.x1) {
                    if store.saving {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: LAAType.secondarySize, weight: .regular))
                    }
                    Text(verbatim: LAACopy.AllStaffFollowups.bulkConfirmButton)
                }
            }
            .laaButton(.text)
            .disabled(store.saving)
            .accessibilityIdentifier("laa.allStaff.followup.bulkConfirm")
        }
        .padding(.horizontal, LAASpacing.horizontal)
        .padding(.bottom, LAASpacing.x1)
    }

    @ViewBuilder
    private var listContent: some View {
        if store.loading && store.items.isEmpty {
            LAALoadingDots().padding(.vertical, LAASpace.s24)
        } else if visibleItems.isEmpty {
            switch selectedTab {
            case .pendingOwner:
                emptyState(
                    symbol: "checkmark.circle",
                    title: LAACopy.AllStaffFollowups.emptyPendingTitle,
                    note: LAACopy.AllStaffFollowups.emptyPendingNote,
                    showAdd: false
                )
            case .inProgress:
                emptyState(
                    symbol: "checklist",
                    title: LAACopy.AllStaffFollowups.emptyTitle,
                    note: LAACopy.AllStaffFollowups.emptyNote,
                    showAdd: !store.unavailableOnBridge
                )
            case .history:
                emptyState(
                    symbol: "clock.arrow.circlepath",
                    title: LAACopy.AllStaffFollowups.emptyHistoryTitle,
                    note: LAACopy.AllStaffFollowups.emptyHistoryNote,
                    showAdd: false
                )
            }
        } else {
            ScrollViewReader { scrollProxy in
                List {
                    if selectedTab == .pendingOwner, !store.pendingQuietItems.isEmpty {
                        if !store.pendingAttentionItems.isEmpty {
                            Section {
                                ForEach(store.pendingAttentionItems) { item in
                                    listRow(item)
                                }
                            } header: {
                                sectionHeader(
                                    LAACopy.AllStaffFollowups.pendingAttentionSection,
                                    count: store.pendingAttentionItems.count
                                )
                            }
                        }
                        Section {
                            ForEach(store.pendingQuietItems) { item in
                                listRow(item)
                            }
                        } header: {
                            sectionHeader(
                                LAACopy.AllStaffFollowups.pendingQuietSection,
                                count: store.pendingQuietItems.count
                            )
                        }
                    } else if selectedTab == .inProgress, hasMultipleWorkingSubgroups {
                        if !store.inProgressItems.isEmpty {
                            Section {
                                ForEach(store.inProgressItems) { item in
                                    listRow(item)
                                }
                            } header: {
                                sectionHeader(LAACopy.AllStaffFollowups.inProgressSection, count: store.inProgressItems.count)
                            }
                        }
                        if !store.readyItems.isEmpty {
                            Section {
                                ForEach(store.readyItems) { item in
                                    listRow(item)
                                }
                            } header: {
                                sectionHeader(LAACopy.AllStaffFollowups.readySection, count: store.readyItems.count)
                            }
                        }
                        if !store.waitingItems.isEmpty {
                            Section {
                                ForEach(store.waitingItems) { item in
                                    listRow(item)
                                }
                            } header: {
                                sectionHeader(LAACopy.AllStaffFollowups.waitingSection, count: store.waitingItems.count)
                            }
                        }
                    } else {
                        ForEach(visibleItems) { item in
                            listRow(item)
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(LAAColor.background)
                .refreshable {
                    await store.refresh(bridge)
                }
                .onChange(of: desktopSelectedID) { _, id in
                    guard laaDesktop, let id else { return }
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
                        scrollProxy.scrollTo(LAAAllStaffFollowupDesktopSelection.rowScrollID(id))
                    }
                }
            }
        }
    }

    private var hasMultipleWorkingSubgroups: Bool {
        let nonEmptyCount = [!store.inProgressItems.isEmpty, !store.readyItems.isEmpty, !store.waitingItems.isEmpty]
            .filter { $0 }
            .count
        return nonEmptyCount > 1
    }

    private func sectionHeader(_ title: String, count: Int) -> some View {
        HStack(spacing: LAASpacing.x2) {
            Text(verbatim: title)
                .laaTextStyle(.section)
                .foregroundStyle(LAAColor.secondaryText)
            Text(verbatim: "\(count)")
                .laaTextStyle(.note)
                .monospacedDigit()
                .foregroundStyle(LAAColor.secondaryText)
            Spacer(minLength: 0)
        }
        .textCase(nil)
        .listRowInsets(EdgeInsets(top: LAASpacing.x2, leading: LAASpacing.horizontal, bottom: LAASpacing.x1, trailing: LAASpacing.horizontal))
        .listRowBackground(LAAColor.background)
    }

    private func listRow(_ item: LAAAllStaffFollowup) -> some View {
        let isSelected = laaDesktop && desktopSelectedID == item.id
        return Button {
            Haptics.selection()
            if laaDesktop {
                userClearedSelection = false
                desktopSelectedID = item.id
                listFocused = true
            } else {
                phoneSelection = LAAAllStaffDetailSelection(id: item.id)
            }
        } label: {
            LAAAllStaffFollowupRow(item: item, isSelected: isSelected)
        }
        .buttonStyle(.plain)
        .id(LAAAllStaffFollowupDesktopSelection.rowScrollID(item.id))
        .listRowInsets(EdgeInsets(top: 0, leading: LAASpacing.horizontal, bottom: 0, trailing: LAASpacing.horizontal))
        .listRowBackground(isSelected ? LAAColor.selectionFill : LAAColor.background)
        .listRowSeparatorTint(LAAColor.separator)
        .swipeActions(edge: .trailing, allowsFullSwipe: item.canOwnerClose) {
            if item.canOwnerClose {
                Button {
                    quickClose(item)
                } label: {
                    Label(LAACopy.AllStaffFollowups.swipeClose, systemImage: "checkmark.circle")
                }
                .tint(LAAColor.filledButton)

                Button(role: .destructive) {
                    quickCancel(item)
                } label: {
                    Label(LAACopy.AllStaffFollowups.swipeCancel, systemImage: "xmark.circle")
                }
                .tint(LAAColor.critical)
            }
        }
        .contextMenu {
            if item.canOwnerClose {
                Button {
                    quickClose(item)
                } label: {
                    Label(LAACopy.AllStaffFollowups.confirmDoneAction, systemImage: "checkmark.circle")
                }
            }
            Button {
                editorItem = item
            } label: {
                Label(LAACopy.AllStaffFollowups.edit, systemImage: "pencil")
            }
            if item.canOwnerClose {
                Button(role: .destructive) {
                    quickCancel(item)
                } label: {
                    Label(LAACopy.AllStaffFollowups.cancelItem, systemImage: "xmark.circle")
                }
            }
        }
    }

    @ViewBuilder
    private var desktopDetailPane: some View {
        if let selectedID = LAAAllStaffFollowupDesktopSelection.resolvedDetailID(
            current: desktopSelectedID,
            navigableIDs: visibleItemIDs
        ), store.item(id: selectedID) != nil {
            LAAAllStaffRequestDetailView(
                itemID: selectedID,
                embeddedInSplit: true,
                onEdit: { editorItem = $0 },
                onClosedItem: { message in
                    showFeedback(message)
                    syncDesktopSelection()
                },
                onDismissDetail: {},
                onDismissSheet: onClose
            )
            .id(selectedID)
            .environmentObject(appState)
            .environmentObject(bridge)
        } else {
            LAAMacEmptyDetail(
                symbol: "checklist",
                title: LAACopy.AllStaffFollowups.selectPromptTitle,
                message: LAACopy.AllStaffFollowups.selectPromptNote
            )
        }
    }

    private func applyInitialSelectionIfNeeded() {
        if !hasAppliedInitialTab, !store.items.isEmpty {
            hasAppliedInitialTab = true
            if store.pendingOwnerItems.isEmpty && !store.workingItems.isEmpty {
                selectedTab = .inProgress
            }
        }
        syncDesktopSelection()
    }

    private func syncDesktopSelection(resetUserCleared: Bool = false) {
        guard laaDesktop else { return }
        if resetUserCleared {
            userClearedSelection = false
        }
        let next = LAAAllStaffFollowupDesktopSelection.reconcile(
            current: desktopSelectedID,
            navigableIDs: visibleItemIDs,
            userCleared: userClearedSelection
        )
        if desktopSelectedID != next {
            desktopSelectedID = next
        }
    }

    private func stepDesktopSelection(by delta: Int) -> KeyPress.Result {
        guard let next = LAAAllStaffFollowupDesktopSelection.step(
            current: desktopSelectedID,
            navigableIDs: visibleItemIDs,
            delta: delta
        ) else { return .ignored }
        userClearedSelection = false
        desktopSelectedID = next
        return .handled
    }

    private func quickClose(_ item: LAAAllStaffFollowup) {
        actionError = nil
        Task { @MainActor in
            do {
                _ = try await store.confirm(bridge, id: item.id)
                Haptics.selection()
                showFeedback("完了にしてクローズしました")
                syncDesktopSelection()
            } catch {
                actionError = LAAAllStaffFollowupAPI.errorMessage(error)
                Haptics.error()
            }
        }
    }

    private func quickCancel(_ item: LAAAllStaffFollowup) {
        actionError = nil
        Task { @MainActor in
            do {
                try await store.cancel(bridge, id: item.id)
                Haptics.selection()
                showFeedback("依頼を取り消しました")
                syncDesktopSelection()
            } catch {
                actionError = LAAAllStaffFollowupAPI.errorMessage(error)
                Haptics.error()
            }
        }
    }

    private func confirmAllPending() {
        actionError = nil
        Task { @MainActor in
            do {
                let ids = try await store.confirmAllPendingOwner(bridge)
                Haptics.selection()
                if !ids.isEmpty {
                    showFeedback("確認待ち\(ids.count)件を完了にしました")
                }
                syncDesktopSelection()
            } catch {
                actionError = LAAAllStaffFollowupAPI.errorMessage(error)
                Haptics.error()
            }
        }
    }

    private func showFeedback(_ message: String) {
        feedbackNotice = message
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(2600))
            if feedbackNotice == message {
                feedbackNotice = nil
            }
        }
    }

    private func emptyState(symbol: String, title: String, note: String?, showAdd: Bool) -> some View {
        VStack(alignment: .leading, spacing: LAASpacing.x3) {
            Image(systemName: symbol)
                .font(.system(size: LAASpace.s24, weight: .regular))
                .foregroundStyle(LAAColor.secondaryText)
                .accessibilityHidden(true)
            Text(verbatim: title)
                .laaTextStyle(.heading)
                .foregroundStyle(LAAColor.text)
                .fixedSize(horizontal: false, vertical: true)
            if let note {
                Text(verbatim: note)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if showAdd {
                Button {
                    showingCreate = true
                } label: {
                    Label {
                        Text(verbatim: LAACopy.AllStaffFollowups.newTitle)
                    } icon: {
                        Image(systemName: "plus")
                    }
                }
                .laaButton(.primary)
                .accessibilityIdentifier("laa.allStaff.followup.emptyAdd")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.vertical, LAASpacing.x6)
        .padding(.horizontal, LAASpacing.horizontal)
    }
}

/// Scannable, clutter-free row for one All Staff request:
/// clean title (max 2 lines), concise status mark, and 1-2 line human summary.
/// Raw internal IDs, git SHAs, and execution model strings are omitted from list cards.
private struct LAAAllStaffFollowupRow: View {
    let item: LAAAllStaffFollowup
    let isSelected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x1) {
            HStack(alignment: .firstTextBaseline, spacing: LAASpacing.x2) {
                statusDot
                Text(verbatim: item.displayTitle)
                    .laaTextStyle(.body)
                    .fontWeight(.semibold)
                    .foregroundStyle(LAAColor.text)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: LAASpacing.x2)
                Text(verbatim: trailingMeta)
                    .laaTextStyle(.note)
                    .monospacedDigit()
                    .fontWeight(isEmphasizedPending ? .semibold : .regular)
                    .foregroundStyle(statusColor)
            }

            let preview = item.concisePreview
            if !preview.isEmpty {
                Text(verbatim: preview)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .padding(.leading, LAASpace.s16)
            }

            if item.isApprovalLocked || showsDeliverableHint || showsLiveSessionPhase {
                HStack(spacing: LAASpacing.x2) {
                    if item.isApprovalLocked {
                        Label {
                            Text(verbatim: LAACopy.AllStaffFollowups.lockBadge)
                        } icon: {
                            Image(systemName: "lock.fill")
                        }
                        .laaTextStyle(.note)
                        .fontWeight(.semibold)
                        .foregroundStyle(LAAColor.attention)
                        .accessibilityIdentifier("laa.allStaff.followup.lock.\(item.id)")
                    } else if showsDeliverableHint {
                        let count = item.humanDeliverables.count
                        Text(verbatim: "成果物 \(count)件")
                            .laaTextStyle(.note)
                            .monospacedDigit()
                            .foregroundStyle(LAAColor.link)
                    } else if let phaseLabel = item.linkedSessionPhaseLabel {
                        Label {
                            Text(verbatim: phaseLabel)
                        } icon: {
                            Image(systemName: "terminal")
                        }
                        .laaTextStyle(.note)
                        .foregroundStyle(liveSessionPhaseColor)
                        .accessibilityIdentifier("laa.allStaff.followup.sessionPhase.\(item.id)")
                    }
                    Spacer(minLength: 0)
                    if let shortDate = LAAAllStaffFollowupAPI.formattedShortDate(item.historyTimestamp),
                       !item.status.isHistory {
                        Text(verbatim: shortDate)
                            .laaTextStyle(.note)
                            .monospacedDigit()
                            .foregroundStyle(LAAColor.secondaryText)
                    }
                }
                .padding(.leading, LAASpace.s16)
                .padding(.top, LAASpacing.x1)
            }
        }
        .padding(.vertical, LAASpacing.x3)
        .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumRowHeight, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("laa.allStaff.followup.row.\(item.id)")
    }

    private var showsDeliverableHint: Bool {
        item.status == .completedPendingOwner && !item.humanDeliverables.isEmpty
    }

    private var showsLiveSessionPhase: Bool {
        item.status.isOpenWork && item.linkedSessionPhaseLabel != nil
    }

    private var liveSessionPhaseColor: Color {
        switch item.linkedSessionPhase {
        case "awaiting_decision", "error", "blocked": return LAAColor.attention
        case "awaiting_review": return LAAColor.caution
        case "running", "starting", "created": return LAAColor.link
        default: return LAAColor.secondaryText
        }
    }

    private var statusDot: some View {
        Circle()
            .fill(statusColor)
            .frame(width: LAASpace.s8, height: LAASpace.s8)
            .alignmentGuide(.firstTextBaseline) { d in d[VerticalAlignment.center] + 3 }
            .accessibilityHidden(true)
    }

    private var isEmphasizedPending: Bool {
        item.status == .completedPendingOwner && (!item.isQuietCompletion || item.effectiveAttentionLevel != "none")
    }

    private var trailingMeta: String {
        if item.status.isHistory, let date = LAAAllStaffFollowupAPI.formattedShortDate(item.historyTimestamp) {
            return "\(item.status.japaneseLabel) · \(date)"
        }
        return item.displayStatusLabel
    }

    private var statusColor: Color {
        switch item.status {
        case .completedPendingOwner:
            switch item.effectiveAttentionLevel {
            case "needs_owner": return LAAColor.attention
            case "residual": return LAAColor.caution
            case "deliverable": return LAAColor.link
            default:
                return item.isQuietCompletion ? LAAColor.secondaryText : LAAColor.link
            }
        case .completed: return LAAColor.positive
        case .ready: return LAAColor.caution
        case .inProgress, .triggered: return LAAColor.link
        case .waiting, .cancelled, .unknown: return LAAColor.secondaryText
        }
    }
}

/// Deliverable-first detail screen for a single All Staff request.
/// Places the concise Japanese summary and human-readable deliverables at the top,
/// tucks raw repo SHAs / prompts / IDs into a collapsed `技術詳細` disclosure,
/// and pins a thumb-reachable `完了してクローズ` bar at the bottom for every active item.
struct LAAAllStaffRequestDetailView: View {
    let itemID: String
    var embeddedInSplit: Bool = false
    let onEdit: (LAAAllStaffFollowup) -> Void
    var onClosedItem: ((String) -> Void)? = nil
    var onDismissDetail: (() -> Void)? = nil
    let onDismissSheet: () -> Void

    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var bridge: LAABridgeSession
    @ObservedObject private var store = LAAAllStaffFollowupsStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.laaDesktop) private var laaDesktop

    @State private var showingReopenInput = false
    @State private var reopenNote = ""
    @State private var showingTechnicalDetails = false
    @State private var confirmingLockedRun = false
    @State private var confirmingCancel = false
    @State private var confirmingDelete = false
    @State private var isMutating = false
    @State private var actionError: String?

    private var item: LAAAllStaffFollowup? { store.item(id: itemID) }

    var body: some View {
        Group {
            if let item {
                ScrollView {
                    VStack(alignment: .leading, spacing: LAASpacing.x6) {
                        headerSection(item)
                        summarySection(item)

                        if let sessionURL = item.linkedSessionURL {
                            linkedSessionSection(item, url: sessionURL)
                        }

                        let deliverables = item.humanDeliverables
                        if !deliverables.isEmpty {
                            deliverablesSection(deliverables)
                        }

                        if shouldShowContextOverview(item) {
                            contextOverviewSection(item)
                        }

                        if showingReopenInput {
                            reopenComposer(item)
                        }

                        if LAAAllStaffFollowupPresentation.hasTechnicalDetails(for: item) {
                            technicalDetailsDisclosure(item)
                        }
                    }
                    .padding(.horizontal, embeddedInSplit ? LAASpacing.x6 : LAASpacing.horizontal)
                    .padding(.top, LAASpacing.x4)
                    .padding(.bottom, LAASpacing.x8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollDismissesKeyboard(.interactively)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    stickyActionBar(item)
                }
                .background(embeddedInSplit ? LAAColor.surface : LAAColor.background)
                .navigationTitle(Text(verbatim: embeddedInSplit ? "" : item.status.japaneseLabel))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if !embeddedInSplit {
                        LAAChromeToolbarItem(placement: .cancellationAction) {
                            LAACloseButton {
                                if let onDismissDetail { onDismissDetail() } else { dismiss() }
                            }
                            .accessibilityIdentifier("laa.allStaff.followup.detail.close")
                        }
                        LAAChromeToolbarItem {
                            LAAChromeIconButton(systemName: "trash", label: LAACopy.AllStaffFollowups.deleteItem,
                                                identifier: "laa.allStaff.followup.delete.\(item.id)",
                                                tint: LAAColor.critical, role: .destructive) {
                                confirmingDelete = true
                            }
                            .disabled(isMutating || store.saving)
                        }
                    }
                }
                .confirmationDialog(
                    Text(verbatim: LAACopy.AllStaffFollowups.confirmLockedRunTitle),
                    isPresented: $confirmingLockedRun,
                    titleVisibility: .visible
                ) {
                    Button(LAACopy.AllStaffFollowups.confirmLockedRunAction) {
                        runNow(item, ownerConfirmed: true)
                    }
                    Button(role: .cancel) {} label: { Text(verbatim: LAACopy.cancel) }
                } message: {
                    Text(verbatim: LAACopy.AllStaffFollowups.confirmLockedRunNote)
                }
                .confirmationDialog(
                    Text(verbatim: LAACopy.AllStaffFollowups.confirmCancelTitle),
                    isPresented: $confirmingCancel,
                    titleVisibility: .visible
                ) {
                    Button(role: .destructive) {
                        cancelItem(item)
                    } label: {
                        Text(verbatim: LAACopy.AllStaffFollowups.cancelItem)
                    }
                    Button(role: .cancel) {} label: { Text(verbatim: LAACopy.cancel) }
                }
                .confirmationDialog(
                    Text(verbatim: LAACopy.AllStaffFollowups.confirmDeleteTitle),
                    isPresented: $confirmingDelete,
                    titleVisibility: .visible
                ) {
                    Button(role: .destructive) {
                        deleteItem(item)
                    } label: {
                        Text(verbatim: LAACopy.AllStaffFollowups.deleteItem)
                    }
                    Button(role: .cancel) {} label: { Text(verbatim: LAACopy.cancel) }
                }
            } else {
                VStack(spacing: LAASpacing.x2) {
                    Text(verbatim: LAACopy.AllStaffFollowups.emptyTitle)
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.secondaryText)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .accessibilityIdentifier("laa.allStaff.followup.detail")
    }

    // MARK: - Sections

    private func headerSection(_ item: LAAAllStaffFollowup) -> some View {
        VStack(alignment: .leading, spacing: LAASpacing.x2) {
            HStack(alignment: .center, spacing: LAASpacing.x2) {
                Label {
                    Text(verbatim: statusHeaderLabel(item))
                } icon: {
                    Image(systemName: item.status.symbolName)
                }
                .laaTextStyle(.note)
                .fontWeight(.semibold)
                .foregroundStyle(statusColor(item))

                Spacer(minLength: 0)

                if let ts = LAAAllStaffFollowupAPI.formattedTimestamp(item.historyTimestamp) {
                    Text(verbatim: ts)
                        .laaTextStyle(.note)
                        .monospacedDigit()
                        .foregroundStyle(LAAColor.secondaryText)
                }

                if embeddedInSplit {
                    LAAChromeIconButton(systemName: "trash", label: LAACopy.AllStaffFollowups.deleteItem,
                                        identifier: "laa.allStaff.followup.delete.\(item.id)",
                                        tint: LAAColor.critical, role: .destructive) {
                        confirmingDelete = true
                    }
                    .disabled(isMutating || store.saving)
                }
            }

            Text(verbatim: item.displayTitle)
                .laaTextStyle(.heading)
                .foregroundStyle(LAAColor.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            if item.isApprovalLocked {
                HStack(alignment: .top, spacing: LAASpacing.x2) {
                    Rectangle().fill(LAAColor.attention).frame(width: LAAStroke.ruleStrong).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: LAASpacing.x1) {
                        Label {
                            Text(verbatim: LAACopy.AllStaffFollowups.lockBadge)
                        } icon: {
                            Image(systemName: "lock.fill")
                        }
                        .laaTextStyle(.note)
                        .fontWeight(.semibold)
                        .foregroundStyle(LAAColor.attention)
                        if let reason = item.ownerApprovalReason, !reason.isEmpty {
                            Text(verbatim: reason)
                                .laaTextStyle(.secondary)
                                .foregroundStyle(LAAColor.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.top, LAASpacing.x1)
            }
        }
    }

    private func summarySection(_ item: LAAAllStaffFollowup) -> some View {
        let isCompletedSide = item.status == .completedPendingOwner || item.status == .completed
        let heading = isCompletedSide
            ? LAACopy.AllStaffFollowups.completionSectionTitle
            : LAACopy.AllStaffFollowups.activeSummaryTitle
        let accentColor = item.status == .completed ? LAAColor.positive
            : (item.status == .completedPendingOwner ? LAAColor.link : LAAColor.separator)

        return VStack(alignment: .leading, spacing: LAASpacing.x2) {
            Text(verbatim: heading)
                .laaTextStyle(.section)
                .foregroundStyle(isCompletedSide ? LAAColor.link : LAAColor.secondaryText)
                .accessibilityAddTraits(.isHeader)

            HStack(alignment: .top, spacing: LAASpacing.x3) {
                Rectangle()
                    .fill(accentColor)
                    .frame(width: LAAStroke.ruleStrong)
                    .accessibilityHidden(true)
                Text(verbatim: item.conciseDetailSummary)
                    .laaTextStyle(.body)
                    .foregroundStyle(LAAColor.text)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .accessibilityIdentifier("laa.allStaff.followup.detail.summary")
        }
    }

    private func linkedSessionSection(_ item: LAAAllStaffFollowup, url: URL) -> some View {
        Button {
            openDeliverableURL(url)
        } label: {
            HStack(alignment: .center, spacing: LAASpacing.x3) {
                Image(systemName: "terminal")
                    .font(.system(size: LAAIconSize.row * LAAType.platformScale, weight: .regular))
                    .foregroundStyle(LAAColor.link)
                    .frame(width: LAASpace.s24, alignment: .center)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: LAASpacing.x1) {
                    Text(verbatim: "Work Sessionを開く")
                        .laaTextStyle(.body)
                        .fontWeight(.medium)
                        .foregroundStyle(LAAColor.text)
                    let subtitle = [item.linkedSessionName, item.linkedSessionPhaseLabel]
                        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                        .joined(separator: " · ")
                    if !subtitle.isEmpty {
                        Text(verbatim: subtitle)
                            .laaTextStyle(.note)
                            .foregroundStyle(LAAColor.secondaryText)
                            .lineLimit(2)
                    }
                }

                Spacer(minLength: LAASpacing.x2)

                Image(systemName: "arrow.up.right")
                    .font(.system(size: LAAIconSize.inline * LAAType.platformScale, weight: .regular))
                    .foregroundStyle(LAAColor.link)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, LAASpacing.x3)
            .padding(.vertical, LAASpacing.x3)
            .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumRowHeight, alignment: .leading)
            .background(embeddedInSplit ? LAAColor.background : LAAColor.surface,
                        in: RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous)
                    .strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("laa.allStaff.followup.detail.openSession")
    }

    private func deliverablesSection(_ deliverables: [LAAAllStaffDeliverable]) -> some View {
        VStack(alignment: .leading, spacing: LAASpacing.x2) {
            Text(verbatim: LAACopy.AllStaffFollowups.verifiedArtifactsTitle)
                .laaTextStyle(.section)
                .foregroundStyle(LAAColor.secondaryText)
                .accessibilityAddTraits(.isHeader)

            VStack(spacing: 0) {
                ForEach(Array(deliverables.enumerated()), id: \.element.id) { index, deliverable in
                    if index > 0 {
                        Rectangle()
                            .fill(LAAColor.separator)
                            .frame(height: LAAStroke.rule)
                            .accessibilityHidden(true)
                    }
                    deliverableRow(deliverable)
                }
            }
            .background(embeddedInSplit ? LAAColor.background : LAAColor.surface,
                        in: RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous)
                    .strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule)
            )
            .accessibilityIdentifier("laa.allStaff.followup.detail.deliverables")
        }
    }

    @ViewBuilder
    private func deliverableRow(_ deliverable: LAAAllStaffDeliverable) -> some View {
        let rowBody = HStack(alignment: .center, spacing: LAASpacing.x3) {
            Image(systemName: deliverable.symbolName)
                .font(.system(size: LAAIconSize.row * LAAType.platformScale, weight: .regular))
                .foregroundStyle(deliverableTint(deliverable.kind))
                .frame(width: LAASpace.s24, alignment: .center)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: LAASpacing.x1) {
                Text(verbatim: deliverable.title)
                    .laaTextStyle(.body)
                    .fontWeight(.medium)
                    .foregroundStyle(LAAColor.text)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = deliverable.detail, !detail.isEmpty {
                    Text(verbatim: detail)
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: LAASpacing.x2)

            if deliverable.url != nil {
                Image(systemName: "arrow.up.right")
                    .font(.system(size: LAAIconSize.inline * LAAType.platformScale, weight: .regular))
                    .foregroundStyle(LAAColor.link)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, LAASpacing.x3)
        .padding(.vertical, LAASpacing.x3)
        .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumRowHeight, alignment: .leading)
        .contentShape(Rectangle())

        if let url = deliverable.url {
            Button {
                openDeliverableURL(url)
            } label: {
                rowBody
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text(verbatim: "リンクを開きます"))
        } else {
            rowBody
        }
    }

    private func deliverableTint(_ kind: LAAAllStaffDeliverable.Kind) -> Color {
        switch kind {
        case .release, .verification: return LAAColor.positive
        case .link, .document, .code, .highlight: return LAAColor.link
        }
    }

    private func shouldShowContextOverview(_ item: LAAAllStaffFollowup) -> Bool {
        let isCompletedSide = item.status == .completedPendingOwner || item.status == .completed
        let cleanedSummary = item.summary.map(LAAAllStaffFollowupPresentation.cleanHumanProse) ?? ""
        let hasDistinctSummary = isCompletedSide
            && !cleanedSummary.isEmpty
            && cleanedSummary != item.conciseDetailSummary
        let hasTriggerNote = !item.trigger.conditionText.isEmpty
            && item.trigger.conditionText != "社長の指示・確認後に実行"
        return hasDistinctSummary || hasTriggerNote
    }

    private func contextOverviewSection(_ item: LAAAllStaffFollowup) -> some View {
        let cleanedSummary = item.summary.map(LAAAllStaffFollowupPresentation.cleanHumanProse) ?? ""
        let isCompletedSide = item.status == .completedPendingOwner || item.status == .completed

        return VStack(alignment: .leading, spacing: LAASpacing.x2) {
            Text(verbatim: LAACopy.AllStaffFollowups.requestSectionTitle)
                .laaTextStyle(.section)
                .foregroundStyle(LAAColor.secondaryText)
                .accessibilityAddTraits(.isHeader)

            if isCompletedSide && !cleanedSummary.isEmpty && cleanedSummary != item.conciseDetailSummary {
                Text(verbatim: cleanedSummary)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !item.trigger.conditionText.isEmpty && item.trigger.conditionText != "社長の指示・確認後に実行" {
                Label {
                    Text(verbatim: "\(item.trigger.type.japaneseBadge): \(item.trigger.conditionText)")
                } icon: {
                    Image(systemName: item.trigger.type.symbolName)
                }
                .laaTextStyle(.note)
                .foregroundStyle(LAAColor.secondaryText)
            }
        }
    }

    private func reopenComposer(_ item: LAAAllStaffFollowup) -> some View {
        VStack(alignment: .leading, spacing: LAASpacing.x2) {
            Text(verbatim: LAACopy.AllStaffFollowups.reopenAction)
                .laaTextStyle(.section)
                .foregroundStyle(LAAColor.link)

            TextField(text: $reopenNote, axis: .vertical) {
                Text(verbatim: LAACopy.AllStaffFollowups.reopenPlaceholder)
            }
            .laaInputTextFont()
            .lineLimit(2...5)
            .padding(LAASpacing.x3)
            .background(LAAColor.subtleSurface, in: RoundedRectangle(cornerRadius: LAARadius.selectionChip))
            .overlay(
                RoundedRectangle(cornerRadius: LAARadius.selectionChip)
                    .strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule)
            )
            .accessibilityIdentifier("laa.allStaff.followup.reopen.input")

            HStack(spacing: LAASpacing.x3) {
                Button {
                    reopenItem(item)
                } label: {
                    Text(verbatim: LAACopy.AllStaffFollowups.reopenSubmit)
                }
                .laaButton(.secondary)
                .disabled(isMutating || store.saving)
                .accessibilityIdentifier("laa.allStaff.followup.reopen.submit")

                Button {
                    showingReopenInput = false
                    reopenNote = ""
                } label: {
                    Text(verbatim: LAACopy.cancel)
                }
                .laaButton(.text)
            }
        }
        .padding(.top, LAASpacing.x2)
        .overlay(alignment: .top) {
            Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule).accessibilityHidden(true)
        }
        .onKeyPress(.escape) {
            showingReopenInput = false
            reopenNote = ""
            return .handled
        }
    }

    private func technicalDetailsDisclosure(_ item: LAAAllStaffFollowup) -> some View {
        DisclosureGroup(isExpanded: $showingTechnicalDetails) {
            VStack(alignment: .leading, spacing: LAASpacing.x3) {
                if let rawDone = item.completionSummary?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !rawDone.isEmpty,
                   rawDone != item.conciseDetailSummary {
                    techField(label: "完了報告原文", value: rawDone, monospaced: false)
                }

                if !item.verifiedArtifacts.isEmpty {
                    VStack(alignment: .leading, spacing: LAASpacing.x1) {
                        Text(verbatim: "参照・コミット一覧")
                            .laaTextStyle(.note)
                            .foregroundStyle(LAAColor.secondaryText)
                        ForEach(item.verifiedArtifacts, id: \.self) { artifact in
                            Text(verbatim: artifact)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(LAAColor.secondaryText)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                if !item.instruction.isEmpty {
                    techField(label: "依頼原文", value: item.instruction, monospaced: false)
                }

                if let linked = item.linkedContextSummary {
                    techField(label: "対象", value: linked, monospaced: false)
                }

                if let model = item.modelEffortLabel {
                    techField(label: "実行モデル", value: model, monospaced: false)
                }

                if let sessionID = item.linkedSessionId, !sessionID.isEmpty {
                    techField(label: "Session ID", value: sessionID, monospaced: true)
                }

                techField(label: "依頼 ID", value: item.id, monospaced: true)
            }
            .padding(.top, LAASpacing.x3)
        } label: {
            Text(verbatim: LAACopy.AllStaffFollowups.technicalSectionTitle)
                .laaTextStyle(.note)
                .foregroundStyle(LAAColor.secondaryText)
        }
        .tint(LAAColor.secondaryText)
        .padding(.top, LAASpacing.x2)
        .overlay(alignment: .top) {
            Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule).accessibilityHidden(true)
        }
        .accessibilityIdentifier("laa.allStaff.followup.detail.tech")
    }

    private func techField(label: String, value: String, monospaced: Bool) -> some View {
        VStack(alignment: .leading, spacing: LAASpacing.x1) {
            Text(verbatim: label)
                .laaTextStyle(.note)
                .foregroundStyle(LAAColor.secondaryText)
            Group {
                if monospaced {
                    Text(verbatim: value).font(.system(.caption, design: .monospaced))
                } else {
                    Text(verbatim: value).laaTextStyle(.note)
                }
            }
            .foregroundStyle(LAAColor.secondaryText)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Sticky Bottom Action Bar

    private func stickyActionBar(_ item: LAAAllStaffFollowup) -> some View {
        VStack(alignment: .leading, spacing: LAASpacing.x2) {
            if let actionError {
                HStack(alignment: .top, spacing: LAASpacing.x2) {
                    Rectangle().fill(LAAColor.attention).frame(width: LAAStroke.ruleStrong).accessibilityHidden(true)
                    Text(verbatim: actionError)
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.attention)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityIdentifier("laa.allStaff.followup.detail.error")
            }

            if item.canOwnerClose {
                Button {
                    confirmCompletion(item)
                } label: {
                    HStack(spacing: LAASpacing.x2) {
                        if isMutating {
                            ProgressView()
                                .controlSize(.small)
                                .tint(LAAColor.filledButtonText)
                        } else {
                            Image(systemName: "checkmark.circle.fill")
                        }
                        Text(verbatim: isMutating ? LAACopy.AllStaffFollowups.confirmDoneProgress : LAACopy.AllStaffFollowups.confirmDoneAction)
                    }
                    .frame(maxWidth: laaDesktop ? nil : .infinity)
                }
                .laaButton(.primary)
                .frame(maxWidth: laaDesktop ? .infinity : nil, alignment: .trailing)
                .disabled(isMutating || store.saving)
                .accessibilityHint(Text(verbatim: LAACopy.AllStaffFollowups.confirmDoneHint))
                .accessibilityIdentifier("laa.allStaff.followup.confirm.\(item.id)")

                HStack(spacing: LAASpacing.x4) {
                    if item.status == .completedPendingOwner {
                        Button {
                            withAnimation(LAAGlassMotion.event(.bar)) { showingReopenInput.toggle() }
                        } label: {
                            Label {
                                Text(verbatim: LAACopy.AllStaffFollowups.reopenAction)
                            } icon: {
                                Image(systemName: "arrow.uturn.backward")
                            }
                        }
                        .laaButton(.text)
                        .disabled(isMutating || store.saving)
                        .accessibilityIdentifier("laa.allStaff.followup.reopen.\(item.id)")
                    } else if item.status == .waiting || item.status == .ready {
                        Button {
                            if item.isApprovalLocked {
                                confirmingLockedRun = true
                            } else {
                                runNow(item, ownerConfirmed: false)
                            }
                        } label: {
                            Label {
                                Text(verbatim: LAACopy.AllStaffFollowups.runNow)
                            } icon: {
                                Image(systemName: "paperplane")
                            }
                        }
                        .laaButton(.text)
                        .disabled(isMutating || store.saving)
                        .accessibilityIdentifier("laa.allStaff.followup.run.\(item.id)")
                    }

                    Button {
                        onEdit(item)
                    } label: {
                        Text(verbatim: LAACopy.AllStaffFollowups.edit)
                            .foregroundStyle(LAAColor.secondaryText)
                    }
                    .laaButton(.text)
                    .disabled(isMutating || store.saving)
                    .accessibilityIdentifier("laa.allStaff.followup.edit.\(item.id)")

                    Spacer(minLength: 0)

                    Button {
                        confirmingCancel = true
                    } label: {
                        Text(verbatim: LAACopy.AllStaffFollowups.cancelItem)
                            .foregroundStyle(LAAColor.secondaryText)
                    }
                    .laaButton(.text)
                    .disabled(isMutating || store.saving)
                    .accessibilityIdentifier("laa.allStaff.followup.cancel.\(item.id)")
                }
            } else {
                HStack(spacing: LAASpacing.x4) {
                    Button {
                        withAnimation(LAAGlassMotion.event(.bar)) { showingReopenInput.toggle() }
                    } label: {
                        Label {
                            Text(verbatim: LAACopy.AllStaffFollowups.reopenHistoryAction)
                        } icon: {
                            Image(systemName: "arrow.uturn.backward")
                        }
                    }
                    .laaButton(.text)
                    .disabled(isMutating || store.saving)
                    .accessibilityIdentifier("laa.allStaff.followup.reopen.\(item.id)")

                    Spacer(minLength: 0)

                    Button {
                        onEdit(item)
                    } label: {
                        Text(verbatim: LAACopy.AllStaffFollowups.edit)
                            .foregroundStyle(LAAColor.secondaryText)
                    }
                    .laaButton(.text)
                    .disabled(isMutating || store.saving)
                    .accessibilityIdentifier("laa.allStaff.followup.edit.\(item.id)")
                }
            }
        }
        .padding(.horizontal, embeddedInSplit ? LAASpacing.x6 : LAASpacing.horizontal)
        .padding(.top, LAASpacing.x3)
        .padding(.bottom, LAASpacing.x3)
        .background(embeddedInSplit ? LAAColor.surface : LAAColor.background)
        .overlay(alignment: .top) {
            Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule).accessibilityHidden(true)
        }
        .accessibilityIdentifier("laa.allStaff.followup.detail.actionBar")
    }

    // MARK: - Helpers & Actions

    private func statusHeaderLabel(_ item: LAAAllStaffFollowup) -> String {
        switch item.status {
        case .completed: return LAACopy.AllStaffFollowups.ownerConfirmedBadge
        case .cancelled: return LAACopy.AllStaffFollowups.cancelledBadge
        default: return item.status.japaneseLabel
        }
    }

    private func statusColor(_ item: LAAAllStaffFollowup) -> Color {
        switch item.status {
        case .completedPendingOwner, .inProgress, .triggered: return LAAColor.link
        case .completed: return LAAColor.positive
        case .ready: return LAAColor.caution
        case .waiting, .cancelled, .unknown: return LAAColor.secondaryText
        }
    }

    private func openDeliverableURL(_ url: URL) {
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "hortensia" || scheme == "laa" {
            onDismissSheet()
            LAAWorkLinkRequest.shared.open(url)
        } else {
            openURL(url)
        }
    }

    private func confirmCompletion(_ item: LAAAllStaffFollowup) {
        guard !isMutating else { return }
        actionError = nil
        isMutating = true
        Task { @MainActor in
            defer { isMutating = false }
            do {
                _ = try await store.confirm(bridge, id: item.id)
                Haptics.selection()
                if let onClosedItem {
                    onClosedItem("完了にしてクローズしました")
                } else {
                    dismiss()
                }
            } catch {
                actionError = LAAAllStaffFollowupAPI.errorMessage(error)
                Haptics.error()
            }
        }
    }

    private func reopenItem(_ item: LAAAllStaffFollowup) {
        guard !isMutating else { return }
        actionError = nil
        isMutating = true
        let note = reopenNote.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { @MainActor in
            defer { isMutating = false }
            do {
                let result = try await store.reopen(bridge, id: item.id, note: note.isEmpty ? nil : note)
                showingReopenInput = false
                reopenNote = ""
                onDismissSheet()
                _ = await appState.sendMessage(result.handoffMessage, queued: appState.isBusy)
            } catch {
                actionError = LAAAllStaffFollowupAPI.errorMessage(error)
                Haptics.error()
            }
        }
    }

    private func runNow(_ item: LAAAllStaffFollowup, ownerConfirmed: Bool) {
        guard !isMutating else { return }
        actionError = nil
        isMutating = true
        Task { @MainActor in
            defer { isMutating = false }
            do {
                let result = try await store.trigger(bridge, id: item.id, ownerConfirmed: ownerConfirmed)
                onDismissSheet()
                let message = result.handoffMessage.isEmpty
                    ? LAAAllStaffFollowupAPI.fallbackHandoffMessage(for: item)
                    : result.handoffMessage
                _ = await appState.sendMessage(message, queued: appState.isBusy)
            } catch {
                actionError = LAAAllStaffFollowupAPI.errorMessage(error)
                Haptics.error()
            }
        }
    }

    private func cancelItem(_ item: LAAAllStaffFollowup) {
        guard !isMutating else { return }
        actionError = nil
        isMutating = true
        Task { @MainActor in
            defer { isMutating = false }
            do {
                try await store.cancel(bridge, id: item.id)
                Haptics.selection()
                if let onClosedItem {
                    onClosedItem("依頼を取り消しました")
                } else {
                    dismiss()
                }
            } catch {
                actionError = LAAAllStaffFollowupAPI.errorMessage(error)
                Haptics.error()
            }
        }
    }

    private func deleteItem(_ item: LAAAllStaffFollowup) {
        guard !isMutating else { return }
        actionError = nil
        isMutating = true
        Task { @MainActor in
            defer { isMutating = false }
            do {
                try await store.delete(bridge, id: item.id)
                Haptics.selection()
                if let onClosedItem {
                    onClosedItem("依頼を削除しました")
                } else {
                    dismiss()
                }
            } catch {
                actionError = LAAAllStaffFollowupAPI.errorMessage(error)
                Haptics.error()
            }
        }
    }
}

/// Add or Edit form for an All Staff follow-up item.
struct LAAAllStaffFollowupEditorSheet: View {
    let editing: LAAAllStaffFollowup?
    let onClose: () -> Void
    @EnvironmentObject private var bridge: LAABridgeSession
    @ObservedObject private var store = LAAAllStaffFollowupsStore.shared

    @State private var title: String
    @State private var summary: String
    @State private var instruction: String
    @State private var triggerType: LAAAllStaffFollowupTriggerType
    @State private var conditionText: String
    @State private var sessionIDsText: String
    @State private var triggerProjectID: String
    @State private var requirementIDsText: String
    @State private var afterDate: Date
    @State private var targetProjectID: String
    @State private var targetRequirementID: String
    @State private var assignTo: String
    @State private var requiresOwnerApproval: Bool
    @State private var failure: String?

    init(editing: LAAAllStaffFollowup?, onClose: @escaping () -> Void) {
        self.editing = editing
        self.onClose = onClose
        _title = State(initialValue: editing?.title ?? "")
        _summary = State(initialValue: editing?.summary ?? "")
        _instruction = State(initialValue: editing?.instruction ?? "")
        let initialType = editing?.trigger.type ?? .manual
        _triggerType = State(initialValue: initialType == .unknown ? .manual : initialType)
        _conditionText = State(initialValue: editing?.trigger.conditionText ?? "")
        _sessionIDsText = State(initialValue: (editing?.trigger.sessionIds ?? []).joined(separator: ", "))
        _triggerProjectID = State(initialValue: editing?.trigger.projectId ?? "")
        _requirementIDsText = State(initialValue: (editing?.trigger.requirementIds ?? []).joined(separator: ", "))
        let parsedAfter: Date = {
            guard let raw = editing?.trigger.afterAt,
                  let date = LAAAllStaffFollowupAPI.timestampParserBasic.date(from: raw) else {
                return Date().addingTimeInterval(3600)
            }
            return date
        }()
        _afterDate = State(initialValue: parsedAfter)
        _targetProjectID = State(initialValue: editing?.target.projectId ?? "")
        _targetRequirementID = State(initialValue: editing?.target.requirementId ?? "")
        _assignTo = State(initialValue: editing?.target.assignTo ?? "")
        _requiresOwnerApproval = State(initialValue: editing?.requiresOwnerApproval ?? false)
    }

    private var canSave: Bool {
        guard !store.saving else { return false }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanInstruction = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty, !cleanInstruction.isEmpty else { return false }
        switch triggerType {
        case .sessionCompleted:
            return !parseIDs(sessionIDsText).isEmpty
        case .projectRequirementsCompleted:
            return !triggerProjectID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .allPendingExcept, .time, .manual, .unknown:
            return true
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(text: $title) {
                        Text(verbatim: LAACopy.AllStaffFollowups.fieldTitlePlaceholder)
                    }
                    .laaInputTextFont()
                    .accessibilityIdentifier("laa.allStaff.followup.editor.title")

                    TextField(text: $summary) {
                        Text(verbatim: LAACopy.AllStaffFollowups.fieldSummaryPlaceholder)
                    }
                    .laaInputTextFont()
                    .accessibilityIdentifier("laa.allStaff.followup.editor.summary")
                } header: {
                    Text(verbatim: LAACopy.AllStaffFollowups.fieldTitle)
                }

                Section {
                    TextEditor(text: $instruction)
                        .laaInputTextFont()
                        .frame(minHeight: LAASpace.s96)
                        .scrollContentBackground(.hidden)
                        .accessibilityLabel(Text(verbatim: LAACopy.AllStaffFollowups.fieldInstruction))
                        .accessibilityIdentifier("laa.allStaff.followup.editor.instruction")
                } header: {
                    Text(verbatim: LAACopy.AllStaffFollowups.fieldInstruction)
                }

                Section {
                    Picker(selection: $triggerType) {
                        ForEach(LAAAllStaffFollowupTriggerType.editableCases) { kind in
                            Text(verbatim: kind.japaneseBadge).tag(kind)
                        }
                    } label: {
                        Text(verbatim: LAACopy.AllStaffFollowups.fieldTriggerType)
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("laa.allStaff.followup.editor.triggerType")

                    TextField(text: $conditionText) {
                        Text(verbatim: LAACopy.AllStaffFollowups.fieldConditionPlaceholder)
                    }
                    .laaInputTextFont()
                    .accessibilityIdentifier("laa.allStaff.followup.editor.conditionText")

                    if triggerType == .sessionCompleted {
                        TextField(text: $sessionIDsText) {
                            Text(verbatim: LAACopy.AllStaffFollowups.fieldSessions)
                        }
                        .laaInputTextFont()
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("laa.allStaff.followup.editor.sessionIds")
                    }

                    if triggerType == .projectRequirementsCompleted || triggerType == .allPendingExcept {
                        TextField(text: $triggerProjectID) {
                            Text(verbatim: LAACopy.AllStaffFollowups.fieldProject)
                        }
                        .laaInputTextFont()
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("laa.allStaff.followup.editor.triggerProject")

                        TextField(text: $requirementIDsText) {
                            Text(verbatim: LAACopy.AllStaffFollowups.fieldRequirements)
                        }
                        .laaInputTextFont()
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("laa.allStaff.followup.editor.requirementIds")
                    }

                    if triggerType == .time {
                        DatePicker(
                            LAACopy.AllStaffFollowups.fieldAfterAt,
                            selection: $afterDate,
                            displayedComponents: [.date, .hourAndMinute]
                        )
                        .accessibilityIdentifier("laa.allStaff.followup.editor.afterAt")
                    }
                } header: {
                    Text(verbatim: LAACopy.AllStaffFollowups.fieldTriggerType)
                }

                Section {
                    Picker(selection: $assignTo) {
                        Text(verbatim: LAACopy.AllStaffFollowups.assignAuto).tag("")
                        ForEach(LAAGroup.eligible, id: \.self) { staff in
                            Text(verbatim: LAAChatPerson.name(staff.name)).tag(LAAGroup.profile(staff))
                        }
                    } label: {
                        Text(verbatim: LAACopy.AllStaffFollowups.fieldAssignTo)
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("laa.allStaff.followup.editor.assignTo")

                    Toggle(isOn: $requiresOwnerApproval) {
                        Label {
                            Text(verbatim: LAACopy.AllStaffFollowups.fieldRequireApproval)
                        } icon: {
                            Image(systemName: "lock.fill")
                                .foregroundStyle(requiresOwnerApproval ? LAAColor.attention : LAAColor.secondaryText)
                        }
                    }
                    .toggleStyle(.laaLiquidGlass)
                    .disabled(editing?.ownerApprovalLockSource == "requirement_lock")
                    .accessibilityIdentifier("laa.allStaff.followup.editor.requireApproval")
                }

                if let failure {
                    Section {
                        Text(verbatim: failure)
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.attention)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(LAAColor.background.ignoresSafeArea())
            .navigationTitle(Text(verbatim: editing == nil ? LAACopy.AllStaffFollowups.newTitle : LAACopy.AllStaffFollowups.editTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                LAAChromeToolbarItem(placement: .cancellationAction) {
                    LAACloseButton(action: onClose)
                        .accessibilityIdentifier("laa.allStaff.followup.editor.close")
                }
                ToolbarItem(placement: .confirmationAction) {
                    if store.saving {
                        ProgressView()
                    } else {
                        Button(action: save) {
                            Text(verbatim: LAACopy.AllStaffFollowups.save)
                        }
                        .disabled(!canSave)
                        .accessibilityIdentifier("laa.allStaff.followup.editor.save")
                    }
                }
            }
        }
        .tint(LAAColor.link)
        .interactiveDismissDisabled(store.saving)
        .laaSheetSize(.form)
        .presentationBackground(LAAColor.background)
        .accessibilityIdentifier("laa.allStaff.followup.editor")
    }

    private func parseIDs(_ raw: String) -> [String] {
        raw.components(separatedBy: CharacterSet(charactersIn: ",\n "))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func save() {
        guard canSave else { return }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanInstruction = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCondition = conditionText.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTriggerProject = triggerProjectID.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTargetProject = targetProjectID.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTargetRequirement = targetRequirementID.trimmingCharacters(in: .whitespacesAndNewlines)

        let trigger = LAAAllStaffFollowupTrigger(
            type: triggerType,
            sessionIds: triggerType == .sessionCompleted ? parseIDs(sessionIDsText) : [],
            projectId: (triggerType == .projectRequirementsCompleted || triggerType == .allPendingExcept) && !cleanTriggerProject.isEmpty ? cleanTriggerProject : nil,
            requirementIds: (triggerType == .projectRequirementsCompleted || triggerType == .allPendingExcept) ? parseIDs(requirementIDsText) : [],
            afterAt: triggerType == .time ? LAAAllStaffFollowupAPI.timestampParserBasic.string(from: afterDate) : nil,
            conditionText: cleanCondition
        )
        let target = LAAAllStaffFollowupTarget(
            projectId: cleanTargetProject.isEmpty ? nil : cleanTargetProject,
            requirementId: cleanTargetRequirement.isEmpty ? nil : cleanTargetRequirement,
            assignTo: assignTo.isEmpty ? nil : assignTo
        )
        let payload = LAAAllStaffFollowupAPI.WritePayload(
            title: cleanTitle,
            summary: cleanSummary.isEmpty ? nil : cleanSummary,
            instruction: cleanInstruction,
            source: editing == nil ? "owner" : nil,
            trigger: trigger,
            target: target,
            requiresOwnerApproval: requiresOwnerApproval
        )

        failure = nil
        Task { @MainActor in
            do {
                try await store.save(bridge, editingID: editing?.id, payload: payload)
                onClose()
            } catch {
                failure = LAAAllStaffFollowupAPI.errorMessage(error)
            }
        }
    }
}
#endif
