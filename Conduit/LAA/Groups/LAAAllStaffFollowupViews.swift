#if LAA_BUILD
import LAAKit
import SwiftUI

extension LAACopy {
    enum AllStaffFollowups {
        static let title = "待機キュー"
        static let buttonLabel = "待機キュー"
        static let buttonHint = "完了後に実行する予約指示を確認・追加します"
        static let tabActive = "待機中"
        static let tabHistory = "履歴"
        static let readySection = "条件達成（確認・引渡し可）"
        static let waitingSection = "完了待ち"
        static let emptyTitle = "待機中の指示はありません"
        static let emptyNote = "「これが完了したら次をやって」という指示を登録しておけます。"
        static let emptyHistoryTitle = "履歴はまだありません"
        static let add = "追加"
        static let edit = "編集"
        static let save = "保存"
        static let cancelItem = "取り消す"
        static let deleteItem = "削除"
        static let runNow = "All Staffへ渡す"
        static let confirmLockedRunTitle = "社長承認ロック中の項目です"
        static let confirmLockedRunAction = "確認してAll Staffへ渡す"
        static let confirmLockedRunNote = "この項目は社長承認ロック対象です。All Staffチャットへ指示を渡し、Monetと着手確認を行います（プロジェクトのロック自体は自動解除されません）。"
        static let confirmDeleteTitle = "待機項目を削除しますか？"
        static let lockBadge = "社長承認ロック"
        static let fieldTitle = "件名"
        static let fieldTitlePlaceholder = "例: Gazania改修の着手確認"
        static let fieldInstruction = "次にやる作業"
        static let fieldTriggerType = "完了待ち条件"
        static let fieldConditionText = "条件メモ"
        static let fieldConditionPlaceholder = "例: Harness最適化が完了したら"
        static let fieldSessions = "対象セッションID（カンマまたは改行区切り）"
        static let fieldProject = "対象プロジェクトID（任意）"
        static let fieldRequirements = "対象要件ID（任意・カンマ区切り）"
        static let fieldAfterAt = "実行可能になる日時"
        static let fieldAssignTo = "担当候補（任意）"
        static let fieldRequireApproval = "着手前に社長承認を必須にする"
        static let assignAuto = "指定なし（Monet調整）"
        static let newTitle = "待機指示を追加"
        static let editTitle = "待機指示を編集"
        static let unpairedNotice = "MacのBridgeと接続すると待機キューを読み込めます。"
        static let refresh = "更新"
        static func activeBadgeValue(_ count: Int) -> String { count > 0 ? "\(count)件待機中" : "待機なし" }
    }
}

/// All Staff-only toolbar clock/queue button (vector SF Symbol, no emoji) with a
/// subtle active count badge. Presented in its own ToolbarItem so Mac Catalyst
/// never collapses it into the call menu.
struct LAAAllStaffFollowupButton: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var bridge: LAABridgeSession
    @ObservedObject private var store = LAAAllStaffFollowupsStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var showSheet = false

    private var clockSymbol: String {
        if #available(iOS 18.0, *) {
            return "clock.arrow.trianglehead.2.counterclockwise.rotate.90"
        }
        return "clock.arrow.circlepath"
    }

    private var badgeText: String? {
        let count = store.activeCount
        guard count > 0 else { return nil }
        return count > 99 ? "99+" : "\(count)"
    }

    var body: some View {
        Button {
            Haptics.selection()
            showSheet = true
        } label: {
            ZStack(alignment: .topTrailing) {
                LAACompactGlassIcon(icon: nil, systemName: clockSymbol, tint: LAAColor.link)
                if let badgeText {
                    Text(verbatim: badgeText)
                        .laaTextStyle(.note)
                        .fontWeight(.semibold)
                        .monospacedDigit()
                        .foregroundStyle(LAAColor.filledControlText)
                        .padding(.horizontal, 5)
                        .frame(minWidth: 18, minHeight: 18)
                        .background(
                            LAAColor.filledControl,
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
        .accessibilityValue(Text(verbatim: LAACopy.AllStaffFollowups.activeBadgeValue(store.activeCount)))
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

/// Follow-up Queue sheet for All Staff: separates active (`waiting` / `ready`)
/// items from history (`triggered` / `completed` / `cancelled`) and enforces
/// owner confirmation for locked items.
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
    @State private var confirmingLockedRun: LAAAllStaffFollowup?
    @State private var confirmingDelete: LAAAllStaffFollowup?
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
                            .frame(minWidth: LAASpacing.minimumTouchTarget, minHeight: LAASpacing.minimumTouchTarget)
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
                            .frame(minWidth: LAASpacing.minimumTouchTarget, minHeight: LAASpacing.minimumTouchTarget)
                    }
                    .buttonStyle(.plain)
                    .disabled(bridge.status != .paired || store.unavailableOnBridge)
                    .accessibilityLabel(Text(verbatim: LAACopy.AllStaffFollowups.add))
                    .accessibilityIdentifier("laa.allStaff.followup.add")
                }
            }
            .task {
                await store.refresh(bridge)
            }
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
            .confirmationDialog(
                Text(verbatim: LAACopy.AllStaffFollowups.confirmLockedRunTitle),
                isPresented: Binding(
                    get: { confirmingLockedRun != nil },
                    set: { if !$0 { confirmingLockedRun = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button(LAACopy.AllStaffFollowups.confirmLockedRunAction) {
                    if let item = confirmingLockedRun {
                        confirmingLockedRun = nil
                        runNow(item, ownerConfirmed: true)
                    }
                }
                Button(role: .cancel) { confirmingLockedRun = nil } label: {
                    Text(verbatim: LAACopy.cancel)
                }
            } message: {
                Text(verbatim: LAACopy.AllStaffFollowups.confirmLockedRunNote)
            }
            .confirmationDialog(
                Text(verbatim: LAACopy.AllStaffFollowups.confirmDeleteTitle),
                isPresented: Binding(
                    get: { confirmingDelete != nil },
                    set: { if !$0 { confirmingDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button(role: .destructive) {
                    if let item = confirmingDelete {
                        confirmingDelete = nil
                        deleteItem(item)
                    }
                } label: {
                    Text(verbatim: LAACopy.AllStaffFollowups.deleteItem)
                }
                Button(role: .cancel) { confirmingDelete = nil } label: {
                    Text(verbatim: LAACopy.cancel)
                }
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
                    if let message = actionError ?? store.errorMessage {
                        errorBanner(message)
                    }
                    if store.loading && store.items.isEmpty {
                        HStack {
                            Spacer()
                            ProgressView()
                            Spacer()
                        }
                        .padding(.vertical, LAASpacing.x6)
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
                symbol: "clock",
                title: LAACopy.AllStaffFollowups.emptyTitle,
                note: LAACopy.AllStaffFollowups.emptyNote,
                showAdd: !store.unavailableOnBridge
            )
        } else {
            if !store.readyItems.isEmpty {
                sectionHeader(LAACopy.AllStaffFollowups.readySection, count: store.readyItems.count)
                ForEach(store.readyItems) { item in
                    rowView(item, isHistory: false)
                }
            }
            if !store.waitingItems.isEmpty {
                sectionHeader(LAACopy.AllStaffFollowups.waitingSection, count: store.waitingItems.count)
                ForEach(store.waitingItems) { item in
                    rowView(item, isHistory: false)
                }
            }
        }
    }

    @ViewBuilder
    private var historyList: some View {
        if store.historyItems.isEmpty {
            emptyState(
                symbol: "clock.arrow.circlepath",
                title: LAACopy.AllStaffFollowups.emptyHistoryTitle,
                note: nil,
                showAdd: false
            )
        } else {
            ForEach(store.historyItems) { item in
                rowView(item, isHistory: true)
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

    private func rowView(_ item: LAAAllStaffFollowup, isHistory: Bool) -> some View {
        LAAAllStaffFollowupRow(
            item: item,
            busy: store.saving,
            isHistory: isHistory,
            onRunNow: {
                if item.isApprovalLocked {
                    confirmingLockedRun = item
                } else {
                    runNow(item, ownerConfirmed: false)
                }
            },
            onEdit: { editorItem = item },
            onCancel: { cancelItem(item) },
            onDelete: { confirmingDelete = item }
        )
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
                .font(.system(size: 24))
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

    private func runNow(_ item: LAAAllStaffFollowup, ownerConfirmed: Bool) {
        actionError = nil
        Task { @MainActor in
            do {
                let result = try await store.trigger(bridge, id: item.id, ownerConfirmed: ownerConfirmed)
                onClose()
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
            } catch {
                actionError = LAAAllStaffFollowupAPI.errorMessage(error)
            }
        }
    }
}

/// Paper-and-rule row for one follow-up item: scannable status, title, next
/// instruction, trigger condition badge, linked context, owner-approval lock,
/// and direct actions.
private struct LAAAllStaffFollowupRow: View {
    let item: LAAAllStaffFollowup
    let busy: Bool
    let isHistory: Bool
    let onRunNow: () -> Void
    let onEdit: () -> Void
    let onCancel: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x2) {
            HStack(alignment: .firstTextBaseline, spacing: LAASpacing.x2) {
                Image(systemName: item.status.symbolName)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(statusColor)
                    .accessibilityHidden(true)
                Text(verbatim: item.title)
                    .laaTextStyle(.body)
                    .fontWeight(.semibold)
                    .foregroundStyle(LAAColor.text)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: LAASpacing.x2)
                if isHistory, let timestamp = LAAAllStaffFollowupAPI.formattedTimestamp(item.historyTimestamp) {
                    Text(verbatim: "\(item.status.japaneseLabel) · \(timestamp)")
                        .laaTextStyle(.note)
                        .monospacedDigit()
                        .foregroundStyle(LAAColor.secondaryText)
                } else {
                    Text(verbatim: item.status.japaneseLabel)
                        .laaTextStyle(.note)
                        .foregroundStyle(statusColor)
                }
            }

            if !item.instruction.isEmpty {
                Text(verbatim: item.instruction)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            conditionBar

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
                    .accessibilityIdentifier("laa.allStaff.followup.lock.\(item.id)")

                    if let reason = item.ownerApprovalReason, !reason.isEmpty {
                        Text(verbatim: reason)
                            .laaTextStyle(.note)
                            .foregroundStyle(LAAColor.secondaryText)
                            .lineLimit(2)
                    }
                }
            }

            actionBar
        }
        .padding(.vertical, LAASpacing.x3)
        .padding(.horizontal, LAASpacing.x3)
        .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: LAARadius.card))
        .overlay(
            RoundedRectangle(cornerRadius: LAARadius.card)
                .stroke(item.status == .ready ? LAAColor.link : LAAColor.separator, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.allStaff.followup.row.\(item.id)")
    }

    private var statusColor: Color {
        switch item.status {
        case .ready: return LAAColor.link
        case .waiting: return LAAColor.secondaryText
        case .triggered, .completed: return LAAColor.link
        case .cancelled: return LAAColor.secondaryText
        case .unknown: return LAAColor.secondaryText
        }
    }

    private var conditionBar: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x1) {
            HStack(spacing: LAASpacing.x2) {
                Label {
                    Text(verbatim: item.trigger.type.japaneseBadge)
                } icon: {
                    Image(systemName: item.trigger.type.symbolName)
                }
                .laaTextStyle(.note)
                .foregroundStyle(LAAColor.text)
                .padding(.horizontal, LAASpacing.x2)
                .padding(.vertical, 3)
                .background(LAAColor.subtleSurface, in: RoundedRectangle(cornerRadius: LAARadius.selectionChip))
                .overlay(
                    RoundedRectangle(cornerRadius: LAARadius.selectionChip)
                        .stroke(LAAColor.separator, lineWidth: 1)
                )

                if let linked = item.linkedContextSummary {
                    Text(verbatim: linked)
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.link)
                        .lineLimit(1)
                }
            }

            if !item.trigger.conditionText.isEmpty {
                Text(verbatim: item.trigger.conditionText)
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var actionBar: some View {
        HStack(spacing: LAASpacing.x3) {
            if !isHistory {
                Button(action: onRunNow) {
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
                .disabled(busy)
                .accessibilityIdentifier("laa.allStaff.followup.run.\(item.id)")

                Button(action: onEdit) {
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
                .disabled(busy)
                .accessibilityIdentifier("laa.allStaff.followup.edit.\(item.id)")

                Spacer(minLength: 0)

                Button(action: onCancel) {
                    Text(verbatim: LAACopy.AllStaffFollowups.cancelItem)
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.secondaryText)
                        .frame(minHeight: LAASpacing.minimumTouchTarget)
                }
                .buttonStyle(.plain)
                .disabled(busy)
                .accessibilityIdentifier("laa.allStaff.followup.cancel.\(item.id)")
            } else {
                Spacer(minLength: 0)
            }

            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash")
                    .font(.system(size: 14))
                    .foregroundStyle(LAAColor.attention)
                    .frame(minWidth: LAASpacing.minimumTouchTarget, minHeight: LAASpacing.minimumTouchTarget)
            }
            .buttonStyle(.plain)
            .disabled(busy)
            .accessibilityLabel(Text(verbatim: LAACopy.AllStaffFollowups.deleteItem))
            .accessibilityIdentifier("laa.allStaff.followup.delete.\(item.id)")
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
