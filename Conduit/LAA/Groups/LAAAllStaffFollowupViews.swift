#if LAA_BUILD
import LAAKit
import SwiftUI

extension LAACopy {
    enum AllStaffFollowups {
        static let title = "依頼一覧"
        static let buttonLabel = "依頼一覧"
        static let buttonHint = "All Staffで指示した依頼の進捗・完了内容の確認と最終完了を行います"
        static let tabActive = "進行・確認待ち"
        static let tabHistory = "完了済み"
        static let pendingOwnerSection = "完了確認待ち"
        static let inProgressSection = "対応中"
        static let readySection = "着手待ち"
        static let waitingSection = "待機中（完了後予約）"
        static let emptyTitle = "進行中の依頼はありません"
        static let emptyNote = "All Staffで指示した内容や「〇〇完了後に実行」の予約がここにまとまります。"
        static let emptyHistoryTitle = "完了済みの依頼はまだありません"
        static let add = "追加"
        static let edit = "編集"
        static let save = "保存"
        static let cancelItem = "取り消す"
        static let deleteItem = "削除"
        static let runNow = "All Staffへ渡す"
        static let confirmDoneAction = "依頼を完了にする"
        static let confirmDoneHint = "完了内容を確認し、この依頼を最終完了として閉じます"
        static let reopenAction = "追加修正を依頼"
        static let reopenPlaceholder = "追加で直したい点や確認したいことを入力"
        static let reopenSubmit = "差し戻してAll Staffへ送る"
        static let completionSectionTitle = "完了内容"
        static let verifiedArtifactsTitle = "実物確認済み"
        static let requestSectionTitle = "依頼内容"
        static let metaSectionTitle = "対応情報"
        static let ownerConfirmedBadge = "社長完了確認済み"
        static let confirmLockedRunTitle = "社長承認ロック中の項目です"
        static let confirmLockedRunAction = "確認してAll Staffへ渡す"
        static let confirmLockedRunNote = "この項目は社長承認ロック対象です。All Staffチャットへ指示を渡し、Monetと着手確認を行います（プロジェクトのロック自体は自動解除されません）。"
        static let confirmDeleteTitle = "この依頼を削除しますか？"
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
/// an accent badge when completed requests await owner final confirmation.
struct LAAAllStaffFollowupButton: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var bridge: LAABridgeSession
    @ObservedObject private var store = LAAAllStaffFollowupsStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var showSheet = false

    private var badgeCount: Int {
        store.pendingOwnerCount > 0 ? store.pendingOwnerCount : store.activeCount
    }

    private var badgeText: String? {
        guard badgeCount > 0 else { return nil }
        return badgeCount > 99 ? "99+" : "\(badgeCount)"
    }

    private var badgeFill: Color {
        store.pendingOwnerCount > 0 ? LAAColor.link : LAAColor.filledControl
    }

    var body: some View {
        Button {
            Haptics.selection()
            showSheet = true
        } label: {
            ZStack(alignment: .topTrailing) {
                LAACompactGlassIcon(icon: nil, systemName: "checklist", tint: LAAColor.link)
                if let badgeText {
                    Text(verbatim: badgeText)
                        .laaTextStyle(.note)
                        .fontWeight(.semibold)
                        .monospacedDigit()
                        .foregroundStyle(LAAColor.filledControlText)
                        .padding(.horizontal, LAASpace.s4)
                        .frame(minWidth: 18, minHeight: 18)
                        .background(
                            badgeFill,
                            in: RoundedRectangle(cornerRadius: LAARadius.selectionChip)
                        )
                        .offset(x: 2, y: 1)
                        .accessibilityHidden(true)
                        .accessibilityIdentifier("laa.allStaff.followup.badge")
                }
            }
        }
        .buttonStyle(.plain)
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
        .onChange(of: scenePhase) { _, phase in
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

/// All Staff Request List sheet: keeps every owner instruction in one clean,
/// scannable list (confirm-pending -> in-progress -> ready -> waiting | done)
/// so nothing is buried in chat, and lets the owner review concise completion
/// summaries before confirming final completion.
struct LAAAllStaffFollowupSheet: View {
    let onClose: () -> Void
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var bridge: LAABridgeSession
    @ObservedObject private var store = LAAAllStaffFollowupsStore.shared

    private enum Tab: String, CaseIterable, Identifiable {
        case active, history
        var id: String { rawValue }
    }

    @State private var selectedTab: Tab = .active
    @State private var editorItem: LAAAllStaffFollowup?
    @State private var showingCreate = false
    @State private var actionError: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                tabBar
                Divider().overlay(LAAColor.separator)
                content
            }
            .background(LAAColor.background.ignoresSafeArea())
            .navigationTitle(Text(verbatim: LAACopy.AllStaffFollowups.title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    LAACloseButton(action: onClose)
                        .accessibilityIdentifier("laa.allStaff.followup.close")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await store.refresh(bridge) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .foregroundStyle(LAAColor.link)
                            .laaControlHitTarget()
                    }
                    .buttonStyle(.plain)
                    .disabled(store.loading || bridge.status != .paired)
                    .accessibilityLabel(Text(verbatim: LAACopy.AllStaffFollowups.refresh))
                    .accessibilityIdentifier("laa.allStaff.followup.refresh")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingCreate = true
                    } label: {
                        Image(systemName: "plus")
                            .foregroundStyle(LAAColor.link)
                            .laaControlHitTarget()
                    }
                    .buttonStyle(.plain)
                    .disabled(bridge.status != .paired || store.unavailableOnBridge)
                    .accessibilityLabel(Text(verbatim: LAACopy.AllStaffFollowups.add))
                    .accessibilityIdentifier("laa.allStaff.followup.add")
                }
            }
            .task(id: bridge.revision) {
                await store.refresh(bridge)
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
            .navigationDestination(for: String.self) { itemID in
                LAAAllStaffRequestDetailView(
                    itemID: itemID,
                    onEdit: { editorItem = $0 },
                    onDismissSheet: onClose
                )
                .environmentObject(appState)
                .environmentObject(bridge)
            }
        }
        .tint(LAAColor.link)
        .laaSheetSize(.page)
        .presentationBackground(LAAColor.background)
        .accessibilityIdentifier("laa.allStaff.followup.sheet")
    }

    private var tabBar: some View {
        Picker(selection: $selectedTab) {
            Text(verbatim: "\(LAACopy.AllStaffFollowups.tabActive) (\(store.activeItems.count))").tag(Tab.active)
            Text(verbatim: "\(LAACopy.AllStaffFollowups.tabHistory) (\(store.historyItems.count))").tag(Tab.history)
        } label: {
            Text(verbatim: LAACopy.AllStaffFollowups.title)
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, LAASpacing.horizontal)
        .padding(.vertical, LAASpacing.x3)
        .accessibilityIdentifier("laa.allStaff.followup.tabs")
    }

    @ViewBuilder
    private var content: some View {
        if bridge.status != .paired {
            emptyState(
                symbol: "link.badge.plus",
                title: LAACopy.AllStaffFollowups.unpairedNotice,
                note: nil,
                showAdd: false
            )
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: LAASpacing.x4) {
                    if let message = actionError {
                        errorBanner(message)
                    } else if let message = store.errorMessage {
                        if !store.items.isEmpty && store.readIsStale {
                            LAAReconnectNotice(active: store.loading)
                                .accessibilityIdentifier("laa.allStaff.followup.error")
                        } else {
                            errorBanner(message)
                        }
                    }
                    if store.loading && store.items.isEmpty {
                        LAALoadingDots().padding(.vertical, LAASpace.s24)
                    } else if selectedTab == .active {
                        activeList
                    } else {
                        historyList
                    }
                }
                .padding(.horizontal, LAASpacing.horizontal)
                .padding(.vertical, LAASpacing.x4)
            }
        }
    }

    @ViewBuilder
    private var activeList: some View {
        if store.activeItems.isEmpty {
            emptyState(
                symbol: "checklist",
                title: LAACopy.AllStaffFollowups.emptyTitle,
                note: LAACopy.AllStaffFollowups.emptyNote,
                showAdd: !store.unavailableOnBridge
            )
        } else {
            if !store.pendingOwnerItems.isEmpty {
                sectionHeader(LAACopy.AllStaffFollowups.pendingOwnerSection, count: store.pendingOwnerItems.count)
                ForEach(store.pendingOwnerItems) { item in
                    rowLink(item, isHistory: false)
                }
            }
            if !store.inProgressItems.isEmpty {
                sectionHeader(LAACopy.AllStaffFollowups.inProgressSection, count: store.inProgressItems.count)
                ForEach(store.inProgressItems) { item in
                    rowLink(item, isHistory: false)
                }
            }
            if !store.readyItems.isEmpty {
                sectionHeader(LAACopy.AllStaffFollowups.readySection, count: store.readyItems.count)
                ForEach(store.readyItems) { item in
                    rowLink(item, isHistory: false)
                }
            }
            if !store.waitingItems.isEmpty {
                sectionHeader(LAACopy.AllStaffFollowups.waitingSection, count: store.waitingItems.count)
                ForEach(store.waitingItems) { item in
                    rowLink(item, isHistory: false)
                }
            }
        }
    }

    @ViewBuilder
    private var historyList: some View {
        if store.historyItems.isEmpty {
            emptyState(
                symbol: "checkmark.circle",
                title: LAACopy.AllStaffFollowups.emptyHistoryTitle,
                note: nil,
                showAdd: false
            )
        } else {
            ForEach(store.historyItems) { item in
                rowLink(item, isHistory: true)
            }
        }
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
        .padding(.top, LAASpacing.x1)
    }

    private func rowLink(_ item: LAAAllStaffFollowup, isHistory: Bool) -> some View {
        NavigationLink(value: item.id) {
            LAAAllStaffFollowupRow(item: item, isHistory: isHistory)
        }
        .buttonStyle(.plain)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: LAASpacing.x2) {
            Rectangle().fill(LAAColor.attention).frame(width: 2).accessibilityHidden(true)
            Text(verbatim: message)
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.attention)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, LAASpacing.x1)
        .accessibilityIdentifier("laa.allStaff.followup.error")
    }

    private func emptyState(symbol: String, title: String, note: String?, showAdd: Bool) -> some View {
        VStack(alignment: .leading, spacing: LAASpacing.x3) {
            Image(systemName: symbol)
                .font(.system(size: LAASpace.s24))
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
                    .laaTextStyle(.body)
                    .padding(.horizontal, LAASpacing.x4)
                    .frame(minHeight: LAASpacing.minimumTouchTarget)
                    .foregroundStyle(LAAColor.filledControlText)
                    .background(LAAColor.filledControl, in: RoundedRectangle(cornerRadius: LAARadius.card))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("laa.allStaff.followup.emptyAdd")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, LAASpacing.x6)
        .padding(.horizontal, LAASpacing.horizontal)
    }
}

/// Compact, scannable row for one All Staff request: concise title, status pill,
/// single-block preview (completion summary when done, else concise request),
/// and quiet metadata chip. Tapping opens `LAAAllStaffRequestDetailView`.
private struct LAAAllStaffFollowupRow: View {
    let item: LAAAllStaffFollowup
    let isHistory: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x2) {
            HStack(alignment: .firstTextBaseline, spacing: LAASpacing.x2) {
                Image(systemName: item.status.symbolName)
                    .font(.system(size: LAAType.bodySize, weight: .semibold))
                    .foregroundStyle(statusColor)
                    .accessibilityHidden(true)
                Text(verbatim: item.title)
                    .laaTextStyle(.body)
                    .fontWeight(.semibold)
                    .foregroundStyle(LAAColor.text)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: LAASpacing.x2)
                Text(verbatim: statusText)
                    .laaTextStyle(.note)
                    .fontWeight(item.status == .completedPendingOwner ? .semibold : .regular)
                    .foregroundStyle(statusColor)
            }

            if !item.concisePreview.isEmpty {
                Text(verbatim: item.concisePreview)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(item.status == .completedPendingOwner ? LAAColor.text : LAAColor.secondaryText)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }

            footerRow
        }
        .padding(.vertical, LAASpacing.x3)
        .contentShape(Rectangle())
        .overlay(alignment: .top) {
            Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule).accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("laa.allStaff.followup.row.\(item.id)")
    }

    private var statusText: String {
        if isHistory, let timestamp = LAAAllStaffFollowupAPI.formattedTimestamp(item.historyTimestamp) {
            return "\(item.status.japaneseLabel) · \(timestamp)"
        }
        return item.status.japaneseLabel
    }

    private var statusColor: Color {
        switch item.status {
        case .completedPendingOwner, .ready, .inProgress, .triggered, .completed:
            return LAAColor.link
        case .waiting, .cancelled, .unknown:
            return LAAColor.secondaryText
        }
    }

    @ViewBuilder
    private var footerRow: some View {
        let hasCondition = (item.status == .waiting || item.status == .ready) && !item.trigger.conditionText.isEmpty
        let linked = item.linkedContextSummary
        let model = item.modelEffortLabel
        if hasCondition || linked != nil || model != nil || item.isApprovalLocked {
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
                }
                if hasCondition {
                    Label {
                        Text(verbatim: item.trigger.conditionText)
                    } icon: {
                        Image(systemName: item.trigger.type.symbolName)
                    }
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.secondaryText)
                    .lineLimit(1)
                } else if let linked {
                    Text(verbatim: linked)
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.secondaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if let model {
                    Text(verbatim: model)
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// Detail screen for a single All Staff request: displays concise completion
/// summary + verified artifacts once Monet finishes, and puts final request
/// completion strictly in the owner's hands (`依頼を完了にする`).
struct LAAAllStaffRequestDetailView: View {
    let itemID: String
    let onEdit: (LAAAllStaffFollowup) -> Void
    let onDismissSheet: () -> Void
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var bridge: LAABridgeSession
    @ObservedObject private var store = LAAAllStaffFollowupsStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var showingReopenInput = false
    @State private var reopenNote = ""
    @State private var confirmingLockedRun = false
    @State private var confirmingDelete = false
    @State private var actionError: String?

    private var item: LAAAllStaffFollowup? { store.item(id: itemID) }

    var body: some View {
        Group {
            if let item {
                ScrollView {
                    VStack(alignment: .leading, spacing: LAASpacing.x4) {
                        if let actionError {
                            HStack(alignment: .top, spacing: LAASpacing.x2) {
                                Rectangle().fill(LAAColor.attention).frame(width: 2)
                                Text(verbatim: actionError)
                                    .laaTextStyle(.secondary)
                                    .foregroundStyle(LAAColor.attention)
                            }
                        }

                        headerCard(item)

                        if item.status == .completedPendingOwner || item.status == .completed || (item.completionSummary?.isEmpty == false) {
                            completionCard(item)
                        }

                        requestCard(item)

                        if item.status != .completed && item.status != .cancelled {
                            secondaryActions(item)
                        }
                    }
                    .padding(.horizontal, LAASpacing.horizontal)
                    .padding(.vertical, LAASpacing.x4)
                }
                .background(LAAColor.background.ignoresSafeArea())
                .navigationTitle(Text(verbatim: item.status.japaneseLabel))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(role: .destructive) {
                            confirmingDelete = true
                        } label: {
                            Image(systemName: "trash")
                                .foregroundStyle(LAAColor.attention)
                        }
                        .disabled(store.saving)
                        .accessibilityLabel(Text(verbatim: LAACopy.AllStaffFollowups.deleteItem))
                        .accessibilityIdentifier("laa.allStaff.followup.delete.\(item.id)")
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
                Text(verbatim: LAACopy.AllStaffFollowups.emptyTitle)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
            }
        }
        .accessibilityIdentifier("laa.allStaff.followup.detail")
    }

    private func headerCard(_ item: LAAAllStaffFollowup) -> some View {
        VStack(alignment: .leading, spacing: LAASpacing.x2) {
            HStack(spacing: LAASpacing.x2) {
                Label {
                    Text(verbatim: item.status.japaneseLabel)
                } icon: {
                    Image(systemName: item.status.symbolName)
                }
                .laaTextStyle(.note)
                .fontWeight(.semibold)
                .foregroundStyle(LAAColor.link)

                Spacer(minLength: 0)

                if let ts = LAAAllStaffFollowupAPI.formattedTimestamp(item.historyTimestamp) {
                    Text(verbatim: ts)
                        .laaTextStyle(.note)
                        .monospacedDigit()
                        .foregroundStyle(LAAColor.secondaryText)
                }
            }

            Text(verbatim: item.title)
                .laaTextStyle(.heading)
                .foregroundStyle(LAAColor.text)
                .fixedSize(horizontal: false, vertical: true)

            if item.isApprovalLocked {
                HStack(alignment: .firstTextBaseline, spacing: LAASpacing.x2) {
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
                            .laaTextStyle(.note)
                            .foregroundStyle(LAAColor.secondaryText)
                    }
                }
            }
        }
    }

    private func completionCard(_ item: LAAAllStaffFollowup) -> some View {
        VStack(alignment: .leading, spacing: LAASpacing.x3) {
            VStack(alignment: .leading, spacing: LAASpacing.x3) {
                HStack {
                    Text(verbatim: LAACopy.AllStaffFollowups.completionSectionTitle)
                        .laaTextStyle(.section)
                        .foregroundStyle(LAAColor.link)
                    Spacer(minLength: 0)
                    if item.status == .completed, item.ownerConfirmedAt != nil {
                        Label {
                            Text(verbatim: LAACopy.AllStaffFollowups.ownerConfirmedBadge)
                        } icon: {
                            Image(systemName: "checkmark.circle.fill")
                        }
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.link)
                    }
                }

                if let summary = item.completionSummary, !summary.isEmpty {
                    Text(verbatim: summary)
                        .laaTextStyle(.body)
                        .foregroundStyle(LAAColor.text)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !item.verifiedArtifacts.isEmpty {
                    Divider().overlay(LAAColor.separator)
                    VStack(alignment: .leading, spacing: LAASpacing.x1) {
                        Text(verbatim: LAACopy.AllStaffFollowups.verifiedArtifactsTitle)
                            .laaTextStyle(.note)
                            .foregroundStyle(LAAColor.secondaryText)
                        ForEach(item.verifiedArtifacts, id: \.self) { artifact in
                            Text(verbatim: "・\(artifact)")
                                .laaTextStyle(.note)
                                .foregroundStyle(LAAColor.secondaryText)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            .padding(LAASpacing.x3)
            .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: LAARadius.card))
            .overlay(
                RoundedRectangle(cornerRadius: LAARadius.card)
                    .stroke(item.status == .completedPendingOwner ? LAAColor.link : LAAColor.separator, lineWidth: item.status == .completedPendingOwner ? 1.25 : 1)
            )

            if item.status == .completedPendingOwner {
                Button {
                    confirmCompletion(item)
                } label: {
                    HStack(spacing: LAASpacing.x2) {
                        Image(systemName: "checkmark.circle.fill")
                        Text(verbatim: LAACopy.AllStaffFollowups.confirmDoneAction)
                    }
                }
                .buttonStyle(.laaPrimary)
                .disabled(store.saving)
                .accessibilityHint(Text(verbatim: LAACopy.AllStaffFollowups.confirmDoneHint))
                .accessibilityIdentifier("laa.allStaff.followup.confirm.\(item.id)")
            }

            if item.status == .completedPendingOwner || item.status == .completed {
                if showingReopenInput {
                    VStack(alignment: .leading, spacing: LAASpacing.x2) {
                        TextField(text: $reopenNote, axis: .vertical) {
                            Text(verbatim: LAACopy.AllStaffFollowups.reopenPlaceholder)
                        }
                        .laaTextStyle(.secondary)
                        .lineLimit(2...5)
                        .padding(LAASpacing.x2)
                        .overlay(
                            RoundedRectangle(cornerRadius: LAARadius.selectionChip)
                                .stroke(LAAColor.separator, lineWidth: 1)
                        )
                        .accessibilityIdentifier("laa.allStaff.followup.reopen.input")

                        HStack(spacing: LAASpacing.x3) {
                            Button {
                                reopenItem(item)
                            } label: {
                                Text(verbatim: LAACopy.AllStaffFollowups.reopenSubmit)
                                    .laaTextStyle(.secondary)
                                    .fontWeight(.semibold)
                                    .foregroundStyle(LAAColor.link)
                                    .frame(minHeight: LAASpacing.minimumTouchTarget)
                            }
                            .buttonStyle(.plain)
                            .disabled(store.saving)
                            .accessibilityIdentifier("laa.allStaff.followup.reopen.submit")

                            Button {
                                showingReopenInput = false
                                reopenNote = ""
                            } label: {
                                Text(verbatim: LAACopy.cancel)
                                    .laaTextStyle(.secondary)
                                    .foregroundStyle(LAAColor.secondaryText)
                                    .frame(minHeight: LAASpacing.minimumTouchTarget)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } else {
                    Button {
                        showingReopenInput = true
                    } label: {
                        Label {
                            Text(verbatim: LAACopy.AllStaffFollowups.reopenAction)
                        } icon: {
                            Image(systemName: "arrow.uturn.backward")
                        }
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.secondaryText)
                        .frame(minHeight: LAASpacing.minimumTouchTarget)
                    }
                    .buttonStyle(.plain)
                    .disabled(store.saving)
                    .accessibilityIdentifier("laa.allStaff.followup.reopen.\(item.id)")
                }
            }
        }
    }

    private func requestCard(_ item: LAAAllStaffFollowup) -> some View {
        VStack(alignment: .leading, spacing: LAASpacing.x3) {
            Text(verbatim: LAACopy.AllStaffFollowups.requestSectionTitle)
                .laaTextStyle(.section)
                .foregroundStyle(LAAColor.secondaryText)

            if let brief = item.summary, !brief.isEmpty {
                Text(verbatim: brief)
                    .laaTextStyle(.body)
                    .foregroundStyle(LAAColor.text)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !item.instruction.isEmpty && item.instruction != item.summary {
                Text(verbatim: item.instruction)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !item.trigger.conditionText.isEmpty {
                Label {
                    Text(verbatim: "\(item.trigger.type.japaneseBadge): \(item.trigger.conditionText)")
                } icon: {
                    Image(systemName: item.trigger.type.symbolName)
                }
                .laaTextStyle(.note)
                .foregroundStyle(LAAColor.secondaryText)
            }

            if item.linkedContextSummary != nil || item.modelEffortLabel != nil {
                Divider().overlay(LAAColor.separator)
                VStack(alignment: .leading, spacing: LAASpacing.x1) {
                    if let linked = item.linkedContextSummary {
                        Text(verbatim: "対象: \(linked)")
                            .laaTextStyle(.note)
                            .foregroundStyle(LAAColor.secondaryText)
                    }
                    if let model = item.modelEffortLabel {
                        Text(verbatim: "実行設定: \(model)")
                            .laaTextStyle(.note)
                            .foregroundStyle(LAAColor.secondaryText)
                    }
                }
            }
        }
        .padding(LAASpacing.x3)
        .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: LAARadius.card))
        .overlay(
            RoundedRectangle(cornerRadius: LAARadius.card)
                .stroke(LAAColor.separator, lineWidth: 1)
        )
    }

    private func secondaryActions(_ item: LAAAllStaffFollowup) -> some View {
        HStack(spacing: LAASpacing.x3) {
            if item.status == .waiting || item.status == .ready {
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
                    .laaTextStyle(.secondary)
                    .fontWeight(.semibold)
                    .foregroundStyle(LAAColor.link)
                    .frame(minHeight: LAASpacing.minimumTouchTarget)
                }
                .buttonStyle(.plain)
                .disabled(store.saving)
                .accessibilityIdentifier("laa.allStaff.followup.run.\(item.id)")
            }

            Button {
                onEdit(item)
            } label: {
                Label {
                    Text(verbatim: LAACopy.AllStaffFollowups.edit)
                } icon: {
                    Image(systemName: "pencil")
                }
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
                .frame(minHeight: LAASpacing.minimumTouchTarget)
            }
            .buttonStyle(.plain)
            .disabled(store.saving)
            .accessibilityIdentifier("laa.allStaff.followup.edit.\(item.id)")

            Spacer(minLength: 0)

            Button {
                cancelItem(item)
            } label: {
                Text(verbatim: LAACopy.AllStaffFollowups.cancelItem)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
                    .frame(minHeight: LAASpacing.minimumTouchTarget)
            }
            .buttonStyle(.plain)
            .disabled(store.saving)
            .accessibilityIdentifier("laa.allStaff.followup.cancel.\(item.id)")
        }
    }

    private func confirmCompletion(_ item: LAAAllStaffFollowup) {
        actionError = nil
        Task { @MainActor in
            do {
                _ = try await store.confirm(bridge, id: item.id)
                Haptics.selection()
                dismiss()
            } catch {
                actionError = LAAAllStaffFollowupAPI.errorMessage(error)
            }
        }
    }

    private func reopenItem(_ item: LAAAllStaffFollowup) {
        actionError = nil
        let note = reopenNote.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { @MainActor in
            do {
                let result = try await store.reopen(bridge, id: item.id, note: note.isEmpty ? nil : note)
                showingReopenInput = false
                reopenNote = ""
                onDismissSheet()
                _ = await appState.sendMessage(result.handoffMessage, queued: appState.isBusy)
            } catch {
                actionError = LAAAllStaffFollowupAPI.errorMessage(error)
            }
        }
    }

    private func runNow(_ item: LAAAllStaffFollowup, ownerConfirmed: Bool) {
        actionError = nil
        Task { @MainActor in
            do {
                let result = try await store.trigger(bridge, id: item.id, ownerConfirmed: ownerConfirmed)
                onDismissSheet()
                let message = result.handoffMessage.isEmpty
                    ? LAAAllStaffFollowupAPI.fallbackHandoffMessage(for: item)
                    : result.handoffMessage
                _ = await appState.sendMessage(message, queued: appState.isBusy)
            } catch {
                actionError = LAAAllStaffFollowupAPI.errorMessage(error)
            }
        }
    }

    private func cancelItem(_ item: LAAAllStaffFollowup) {
        actionError = nil
        Task { @MainActor in
            do {
                try await store.cancel(bridge, id: item.id)
                dismiss()
            } catch {
                actionError = LAAAllStaffFollowupAPI.errorMessage(error)
            }
        }
    }

    private func deleteItem(_ item: LAAAllStaffFollowup) {
        actionError = nil
        Task { @MainActor in
            do {
                try await store.delete(bridge, id: item.id)
                dismiss()
            } catch {
                actionError = LAAAllStaffFollowupAPI.errorMessage(error)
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
                  let date = ISO8601DateFormatter().date(from: raw) else {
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
                    .laaTextStyle(.body)
                    .accessibilityIdentifier("laa.allStaff.followup.editor.title")

                    TextField(text: $summary) {
                        Text(verbatim: LAACopy.AllStaffFollowups.fieldSummaryPlaceholder)
                    }
                    .laaTextStyle(.secondary)
                    .accessibilityIdentifier("laa.allStaff.followup.editor.summary")
                } header: {
                    Text(verbatim: LAACopy.AllStaffFollowups.fieldTitle)
                }

                Section {
                    TextEditor(text: $instruction)
                        .laaTextStyle(.body)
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
                    .laaTextStyle(.body)
                    .accessibilityIdentifier("laa.allStaff.followup.editor.conditionText")

                    if triggerType == .sessionCompleted {
                        TextField(text: $sessionIDsText) {
                            Text(verbatim: LAACopy.AllStaffFollowups.fieldSessions)
                        }
                        .laaTextStyle(.secondary)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("laa.allStaff.followup.editor.sessionIds")
                    }

                    if triggerType == .projectRequirementsCompleted || triggerType == .allPendingExcept {
                        TextField(text: $triggerProjectID) {
                            Text(verbatim: LAACopy.AllStaffFollowups.fieldProject)
                        }
                        .laaTextStyle(.secondary)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("laa.allStaff.followup.editor.triggerProject")

                        TextField(text: $requirementIDsText) {
                            Text(verbatim: LAACopy.AllStaffFollowups.fieldRequirements)
                        }
                        .laaTextStyle(.secondary)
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
                ToolbarItem(placement: .cancellationAction) {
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

        let isoFormatter = ISO8601DateFormatter()
        let trigger = LAAAllStaffFollowupTrigger(
            type: triggerType,
            sessionIds: triggerType == .sessionCompleted ? parseIDs(sessionIDsText) : [],
            projectId: (triggerType == .projectRequirementsCompleted || triggerType == .allPendingExcept) && !cleanTriggerProject.isEmpty ? cleanTriggerProject : nil,
            requirementIds: (triggerType == .projectRequirementsCompleted || triggerType == .allPendingExcept) ? parseIDs(requirementIDsText) : [],
            afterAt: triggerType == .time ? isoFormatter.string(from: afterDate) : nil,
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
