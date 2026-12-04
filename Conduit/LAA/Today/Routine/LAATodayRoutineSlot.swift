#if LAA_BUILD
import LAAKit
import SwiftUI

/// Modular state boundary for Today › ルーティン (Custom Daily Routines synced with Alstroemeria,
/// `fup_454d2876fd52`). Replaces the retired standalone Habit tab.
@MainActor final class LAATodayRoutineStore: ObservableObject {
    @Published private(set) var items: [LAAOwnerRoutineItem] = []
    @Published private(set) var checkedIDs: Set<String> = []
    @Published private(set) var scheduleLabel: String = "平日・出勤日"
    @Published private(set) var rest: LAAOwnerRoutineRest?
    @Published private(set) var isLoading = false
    @Published private(set) var isMutating = false
    @Published private(set) var errorMessage: String?

    @Published var selectedDateISO: String
    @Published var filter: LAATodayRoutineFilter = .active
    @Published var isReordering = false

    private let todayProvider: () -> Date

    var canCreate: Bool { true }

    init(todayProvider: @escaping () -> Date = { Date() }) {
        self.todayProvider = todayProvider
        self.selectedDateISO = LAATodayRoutineEngine.isoDate(todayProvider())
    }

    var todayISO: String {
        LAATodayRoutineEngine.isoDate(todayProvider())
    }

    var isViewingToday: Bool {
        selectedDateISO == todayISO
    }

    var visibleItems: [LAAOwnerRoutineItem] {
        LAATodayRoutineEngine.filtered(items, by: filter)
    }

    var groupedItems: [LAAOwnerRoutineGroup] {
        LAATodayRoutineEngine.grouped(visibleItems)
    }

    var progress: LAAOwnerRoutineProgress {
        LAATodayRoutineEngine.progress(items: items, checkedIDs: checkedIDs)
    }

    func shiftDay(by delta: Int, bridge: LAABridgeSession) {
        selectedDateISO = LAATodayRoutineEngine.shiftISODate(selectedDateISO, byDays: delta)
        Task { await refresh(bridge: bridge) }
    }

    func jumpToToday(bridge: LAABridgeSession) {
        selectedDateISO = todayISO
        Task { await refresh(bridge: bridge) }
    }

    func refresh(bridge: LAABridgeSession) async {
        guard bridge.status == .paired else {
            errorMessage = nil
            return
        }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let response: LAAOwnerRoutineListResponse = try await bridge.read("/v1/owner-routines?date=\(selectedDateISO)")
            items = response.items
            checkedIDs = Set(response.checkedIds)
            if let label = response.scheduleLabel, !label.isEmpty {
                scheduleLabel = label
            }
            rest = response.rest
        } catch is CancellationError {
            return
        } catch {
            errorMessage = (error as? LAABridgeError)?.japaneseText ?? "ルーティンを読み込めませんでした。"
        }
    }

    func toggleCheck(id: String, bridge: LAABridgeSession) async {
        guard bridge.status == .paired else { return }
        let nextDone = !checkedIDs.contains(id)
        if nextDone {
            checkedIDs.insert(id)
        } else {
            checkedIDs.remove(id)
        }
        do {
            let body = try JSONEncoder().encode(LAAOwnerRoutineCheckPayload(done: nextDone))
            let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
            let response: LAABridgeResponse<LAAOwnerRoutineListResponse> = try await bridge.request(
                method: "PUT",
                path: "/v1/owner-routines/\(encoded)/check/\(selectedDateISO)",
                jsonBody: body
            )
            checkedIDs = Set(response.data.checkedIds)
        } catch {
            if nextDone {
                checkedIDs.remove(id)
            } else {
                checkedIDs.insert(id)
            }
            errorMessage = (error as? LAABridgeError)?.japaneseText ?? "達成状態を更新できませんでした。"
        }
    }

    func createItem(_ payload: LAAOwnerRoutineCreatePayload, bridge: LAABridgeSession) async -> Bool {
        guard bridge.status == .paired else {
            errorMessage = LAACopy.pairingTitle
            return false
        }
        isMutating = true
        errorMessage = nil
        defer { isMutating = false }
        do {
            let body = try JSONEncoder().encode(payload)
            let result: LAABridgeResponse<LAAOwnerRoutineItem> = try await bridge.request(
                method: "POST",
                path: "/v1/owner-routines",
                jsonBody: body
            )
            items.append(result.data)
            return true
        } catch {
            errorMessage = (error as? LAABridgeError)?.japaneseText ?? "ルーティンを追加できませんでした。"
            return false
        }
    }

    func updateItem(id: String, payload: LAAOwnerRoutinePatchPayload, bridge: LAABridgeSession) async -> Bool {
        guard bridge.status == .paired else { return false }
        isMutating = true
        errorMessage = nil
        defer { isMutating = false }
        do {
            let body = try JSONEncoder().encode(payload)
            let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
            let result: LAABridgeResponse<LAAOwnerRoutineItem> = try await bridge.request(
                method: "PATCH",
                path: "/v1/owner-routines/\(encoded)",
                jsonBody: body
            )
            if let idx = items.firstIndex(where: { $0.id == id }) {
                items[idx] = result.data
            }
            return true
        } catch {
            errorMessage = (error as? LAABridgeError)?.japaneseText ?? "ルーティンを更新できませんでした。"
            return false
        }
    }

    func deleteItem(id: String, bridge: LAABridgeSession) async -> Bool {
        guard bridge.status == .paired else { return false }
        isMutating = true
        errorMessage = nil
        defer { isMutating = false }
        do {
            let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
            let _: LAABridgeResponse<LAAOwnerRoutineDeleteResponse> = try await bridge.request(
                method: "DELETE",
                path: "/v1/owner-routines/\(encoded)"
            )
            items.removeAll { $0.id == id }
            checkedIDs.remove(id)
            return true
        } catch {
            errorMessage = (error as? LAABridgeError)?.japaneseText ?? "ルーティンを削除できませんでした。"
            return false
        }
    }

    func moveItem(id: String, direction: Int, bridge: LAABridgeSession) async {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        let target = idx + direction
        guard items.indices.contains(target) else { return }
        let previous = items
        items.swapAt(idx, target)
        let ids = items.map(\.id)
        do {
            let body = try JSONEncoder().encode(LAAOwnerRoutineOrderPayload(ids: ids))
            let response: LAABridgeResponse<LAAOwnerRoutineListResponse> = try await bridge.request(
                method: "PUT",
                path: "/v1/owner-routines/order",
                jsonBody: body
            )
            items = response.data.items
        } catch {
            items = previous
            errorMessage = (error as? LAABridgeError)?.japaneseText ?? "並び順を保存できませんでした。"
        }
    }

    func updateScheduleLabel(_ nextLabel: String, bridge: LAABridgeSession) async -> Bool {
        let trimmed = nextLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, bridge.status == .paired else { return false }
        isMutating = true
        errorMessage = nil
        defer { isMutating = false }
        do {
            let body = try JSONEncoder().encode(LAAOwnerRoutineOrderPayload(scheduleLabel: trimmed))
            let response: LAABridgeResponse<LAAOwnerRoutineListResponse> = try await bridge.request(
                method: "PUT",
                path: "/v1/owner-routines/order",
                jsonBody: body
            )
            scheduleLabel = response.data.scheduleLabel ?? trimmed
            return true
        } catch {
            errorMessage = (error as? LAABridgeError)?.japaneseText ?? "スケジュール名を更新できませんでした。"
            return false
        }
    }

    func reset() {
        items = []
        checkedIDs = []
        isLoading = false
        isMutating = false
        errorMessage = nil
        isReordering = false
    }
}

// MARK: - Today › ルーティン Main View

struct LAATodayRoutineView: View {
    @ObservedObject var store: LAATodayRoutineStore
    let createID: Int
    let onCreateConsumed: () -> Void
    let onConnect: () -> Void

    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.laaDesktop) private var desktop
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var showCreateSheet = false
    @State private var editingItem: LAAOwnerRoutineItem?
    @State private var inspectedItem: LAAOwnerRoutineItem?
    @State private var desktopSelectedID: String?
    @State private var showScheduleSheet = false

    var body: some View {
        Group {
            if desktop {
                LAAMacListDetail(listWidth: 440) {
                    ScrollView(.vertical) {
                        mainColumn
                            .padding(.horizontal, LAASpacing.horizontal)
                            .padding(.vertical, LAASpace.s16)
                    }
                    .background(LAAColor.background)
                } detail: {
                    desktopDetailPane
                }
            } else {
                ScrollView(.vertical) {
                    mainColumn
                        .padding(.vertical, LAASpace.s12)
                }
            }
        }
        .onChange(of: createID) { _, value in
            guard value > 0 else { return }
            onCreateConsumed()
            showCreateSheet = true
        }
        .sheet(isPresented: $showCreateSheet) {
            LAATodayRoutineEditorSheet(existing: nil) { payload in
                await store.createItem(payload, bridge: bridge)
            } onPatch: { _, _ in
                false
            }
            .laaSheetSize(.form)
        }
        .sheet(item: $editingItem) { item in
            LAATodayRoutineEditorSheet(existing: item) { _ in
                false
            } onPatch: { id, patch in
                await store.updateItem(id: id, payload: patch, bridge: bridge)
            }
            .laaSheetSize(.form)
        }
        .sheet(item: $inspectedItem) { item in
            LAATodayRoutineDetailSheet(
                item: item,
                isChecked: store.checkedIDs.contains(item.id),
                onToggleCheck: {
                    Task { await store.toggleCheck(id: item.id, bridge: bridge) }
                },
                onEdit: {
                    let target = item
                    inspectedItem = nil
                    editingItem = target
                },
                onDelete: {
                    Task {
                        let ok = await store.deleteItem(id: item.id, bridge: bridge)
                        if ok { inspectedItem = nil }
                    }
                }
            )
            .laaSheetSize(.form)
        }
        .sheet(isPresented: $showScheduleSheet) {
            LAATodayRoutineScheduleSheet(currentLabel: store.scheduleLabel) { nextLabel in
                await store.updateScheduleLabel(nextLabel, bridge: bridge)
            }
            .laaSheetSize(.form)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.today.routine.root")
    }

    // MARK: - Main Column

    private var mainColumn: some View {
        VStack(alignment: .leading, spacing: LAASpace.s16) {
            if bridge.status != .paired {
                pairingBanner
            }

            if let error = store.errorMessage {
                Text(verbatim: error)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.attention)
                    .accessibilityIdentifier("laa.today.routine.error")
            }

            headerAndProgress
            filterBar

            if store.groupedItems.isEmpty {
                emptyState
            } else {
                LazyVStack(alignment: .leading, spacing: LAASpace.s24) {
                    ForEach(store.groupedItems) { group in
                        periodSection(group)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var pairingBanner: some View {
        HStack(spacing: LAASpace.s12) {
            Text(verbatim: "Macへ接続するとAlstroemeriaのルーティンと同期します。")
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
            Spacer(minLength: LAASpace.s8)
            Button(action: onConnect) {
                Text(verbatim: LAACopy.pairingTitle)
            }
            .laaButton(.secondary)
            .accessibilityIdentifier("laa.today.routine.connect")
        }
        .padding(.vertical, LAASpace.s8)
        .overlay(alignment: .bottom) { Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule) }
    }

    private var headerAndProgress: some View {
        let prog = store.progress
        let ratio: CGFloat = prog.total > 0 ? CGFloat(prog.done) / CGFloat(prog.total) : 0
        return VStack(alignment: .leading, spacing: LAASpace.s12) {
            HStack(alignment: .center, spacing: LAASpace.s8) {
                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    Button {
                        showScheduleSheet = true
                    } label: {
                        Text(verbatim: store.scheduleLabel)
                            .laaTextStyle(.note)
                            .foregroundStyle(LAAColor.link)
                            .accessibilityIdentifier("laa.today.routine.scheduleLabel")
                    }
                    .buttonStyle(.plain)

                    Text(verbatim: LAATodayRoutineEngine.displayDateLabel(store.selectedDateISO, todayISO: store.todayISO))
                        .laaTextStyle(.heading)
                        .monospacedDigit()
                        .foregroundStyle(LAAColor.text)
                        .accessibilityIdentifier("laa.today.routine.dateTitle")
                }

                Spacer(minLength: LAASpace.s8)

                if !store.isViewingToday {
                    Button {
                        store.jumpToToday(bridge: bridge)
                    } label: {
                        Text(verbatim: "今日")
                            .laaTextStyle(.note)
                            .fontWeight(.semibold)
                            .foregroundStyle(LAAColor.link)
                            .padding(.horizontal, LAASpace.s8)
                            .frame(minHeight: desktop ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("laa.today.routine.today")
                }

                HStack(spacing: LAASpace.s4) {
                    Button {
                        store.shiftDay(by: -1, bridge: bridge)
                    } label: {
                        Image(systemName: "arrow.left")
                            .font(.system(size: LAAIconSize.inline, weight: .semibold))
                            .foregroundStyle(LAAColor.text)
                            .frame(minWidth: desktop ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea,
                                   minHeight: desktop ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: "前の日"))
                    .accessibilityIdentifier("laa.today.routine.prevDay")

                    Button {
                        store.shiftDay(by: 1, bridge: bridge)
                    } label: {
                        Image(systemName: "arrow.right")
                            .font(.system(size: LAAIconSize.inline, weight: .semibold))
                            .foregroundStyle(LAAColor.text)
                            .frame(minWidth: desktop ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea,
                                   minHeight: desktop ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: "次の日"))
                    .accessibilityIdentifier("laa.today.routine.nextDay")
                }
            }

            // Progress indicator: DESIGN.md dot-on-rule meter + fraction on right
            HStack(spacing: LAASpace.s12) {
                GeometryReader { proxy in
                    let x = max(0, min(proxy.size.width, proxy.size.width * ratio))
                    ZStack(alignment: .leading) {
                        Rectangle()
                            .fill(LAAColor.separator)
                            .frame(height: LAAStroke.rule)
                        if prog.total > 0 {
                            Rectangle()
                                .fill(LAAColor.link)
                                .frame(width: x, height: LAAStroke.ruleStrong)
                            Circle()
                                .fill(LAAColor.link)
                                .frame(width: 6, height: 6)
                                .offset(x: max(0, x - 3))
                        }
                    }
                    .frame(maxHeight: .infinity, alignment: .center)
                }
                .frame(height: 16)

                Text(verbatim: "\(prog.done) / \(prog.total)")
                    .laaTextStyle(.body)
                    .fontWeight(.semibold)
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.text)
                    .accessibilityIdentifier("laa.today.routine.progress")
            }
        }
        .padding(.vertical, LAASpace.s8)
        .overlay(alignment: .bottom) { Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule) }
    }

    private var filterBar: some View {
        HStack(spacing: LAASpace.s12) {
            ForEach(LAATodayRoutineFilter.allCases) { option in
                let selected = store.filter == option
                Button {
                    store.filter = option
                } label: {
                    Text(verbatim: option.jaTitle)
                        .laaTextStyle(.secondary)
                        .fontWeight(selected ? .semibold : .regular)
                        .foregroundStyle(selected ? LAAColor.link : LAAColor.secondaryText)
                        .frame(minHeight: desktop ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea)
                        .overlay(alignment: .bottom) {
                            if selected {
                                Rectangle().fill(LAAColor.link).frame(height: LAAStroke.ruleStrong)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("laa.today.routine.filter.\(option.rawValue)")
            }

            Spacer(minLength: LAASpace.s8)

            Button {
                if reduceMotion {
                    store.isReordering.toggle()
                } else {
                    withAnimation(.spring(response: LAAMotionToken.snappy.response,
                                          dampingFraction: LAAMotionToken.snappy.damping)) {
                        store.isReordering.toggle()
                    }
                }
            } label: {
                Text(verbatim: store.isReordering ? "完了" : "並替")
                    .laaTextStyle(.secondary)
                    .fontWeight(.semibold)
                    .foregroundStyle(store.isReordering ? LAAColor.link : LAAColor.secondaryText)
                    .frame(minHeight: desktop ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("laa.today.routine.reorderToggle")
        }
        .overlay(alignment: .bottom) { Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule) }
    }

    private func periodSection(_ group: LAAOwnerRoutineGroup) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(verbatim: group.period)
                    .laaTextStyle(.section)
                    .fontWeight(.semibold)
                    .foregroundStyle(LAAColor.secondaryText)
                Spacer(minLength: 0)
                let doneInGroup = group.items.filter { store.checkedIDs.contains($0.id) }.count
                Text(verbatim: "\(doneInGroup)/\(group.items.count)")
                    .laaTextStyle(.note)
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.secondaryText)
            }
            .padding(.bottom, LAASpace.s8)

            ForEach(group.items) { item in
                routineRow(item)
            }
        }
    }

    private func routineRow(_ item: LAAOwnerRoutineItem) -> some View {
        let checked = store.checkedIDs.contains(item.id)
        let selected = desktop && desktopSelectedID == item.id
        return HStack(alignment: .center, spacing: LAASpace.s12) {
            Button {
                Task { await store.toggleCheck(id: item.id, bridge: bridge) }
            } label: {
                ZStack {
                    Circle()
                        .fill(checked ? LAAColor.link : Color.clear)
                        .frame(width: 20, height: 20)
                    Circle()
                        .strokeBorder(checked ? LAAColor.link : LAAColor.secondaryText, lineWidth: 1.5)
                        .frame(width: 20, height: 20)
                    if checked {
                        Image(systemName: "checkmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(LAAColor.filledButtonText)
                    }
                }
                .frame(minWidth: desktop ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea,
                       minHeight: desktop ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: checked ? "\(item.name)の達成を取り消す" : "\(item.name)を達成にする"))
            .accessibilityIdentifier("laa.today.routine.check.\(item.id)")

            Button {
                if desktop {
                    desktopSelectedID = item.id
                } else {
                    inspectedItem = item
                }
            } label: {
                HStack(alignment: .top, spacing: LAASpace.s12) {
                    if let time = item.time, !time.isEmpty {
                        Text(verbatim: time)
                            .laaTextStyle(.secondary)
                            .monospacedDigit()
                            .foregroundStyle(checked ? LAAColor.secondaryText : LAAColor.link)
                            .frame(width: 48, alignment: .leading)
                    }

                    VStack(alignment: .leading, spacing: LAASpace.s4) {
                        HStack(spacing: LAASpace.s8) {
                            Text(verbatim: item.name)
                                .laaTextStyle(.body)
                                .fontWeight(.medium)
                                .foregroundStyle(checked ? LAAColor.secondaryText : LAAColor.text)
                                .strikethrough(checked, color: LAAColor.secondaryText)
                            if item.parsedStatus != .adopted {
                                Text(verbatim: "○ \(item.parsedStatus.jaTitle)")
                                    .laaTextStyle(.note)
                                    .foregroundStyle(LAAColor.secondaryText)
                            }
                        }

                        if let step = item.firstStep, !step.isEmpty {
                            Text(verbatim: step)
                                .laaTextStyle(.note)
                                .foregroundStyle(LAAColor.secondaryText)
                                .lineLimit(2)
                        }
                    }

                    Spacer(minLength: 0)
                }
                .padding(.vertical, LAASpace.s12)
                .frame(maxWidth: .infinity, minHeight: LAACanvas.iphone.rowTwoLine, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("laa.today.routine.item.\(item.id)")

            if store.isReordering {
                HStack(spacing: LAASpace.s4) {
                    Button {
                        Task { await store.moveItem(id: item.id, direction: -1, bridge: bridge) }
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: LAAIconSize.inline, weight: .semibold))
                            .foregroundStyle(LAAColor.link)
                            .frame(minWidth: desktop ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea,
                                   minHeight: desktop ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: "上へ移動"))

                    Button {
                        Task { await store.moveItem(id: item.id, direction: 1, bridge: bridge) }
                    } label: {
                        Image(systemName: "arrow.down")
                            .font(.system(size: LAAIconSize.inline, weight: .semibold))
                            .foregroundStyle(LAAColor.link)
                            .frame(minWidth: desktop ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea,
                                   minHeight: desktop ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: "下へ移動"))
                }
            }
        }
        .padding(.horizontal, selected ? LAASpace.s8 : 0)
        .background(
            selected ? LAAColor.selectionFill : Color.clear,
            in: RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous)
        )
        .overlay(alignment: .bottom) { Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule) }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: LAASpace.s12) {
            if store.isLoading {
                LAALoadingDots()
            } else {
                Text(verbatim: "表示するルーティンがありません。")
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
                Button {
                    showCreateSheet = true
                } label: {
                    Text(verbatim: "ルーティンを追加")
                }
                .laaButton(.secondary)
                .accessibilityIdentifier("laa.today.routine.emptyAdd")
            }
        }
        .padding(.vertical, LAASpace.s16)
    }

    // MARK: - Desktop Detail Column

    @ViewBuilder
    private var desktopDetailPane: some View {
        let current = store.items.first { $0.id == desktopSelectedID } ?? store.visibleItems.first
        if let item = current {
            LAATodayRoutineDetailContent(
                item: item,
                isChecked: store.checkedIDs.contains(item.id),
                onToggleCheck: {
                    Task { await store.toggleCheck(id: item.id, bridge: bridge) }
                },
                onEdit: {
                    editingItem = item
                },
                onDelete: {
                    Task {
                        let ok = await store.deleteItem(id: item.id, bridge: bridge)
                        if ok { desktopSelectedID = nil }
                    }
                }
            )
            .padding(LAASpace.s24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(LAAColor.background)
        } else {
            LAAMacEmptyDetail(
                symbol: "repeat",
                title: LAACopy.Today.sectionRoutine,
                message: "左の一覧からルーティンを選ぶと内容と編集項目を表示します。"
            )
        }
    }
}

// MARK: - Routine Detail Sheet & Content

private struct LAATodayRoutineDetailSheet: View {
    let item: LAAOwnerRoutineItem
    let isChecked: Bool
    let onToggleCheck: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LAATodayRoutineDetailContent(
                    item: item,
                    isChecked: isChecked,
                    onToggleCheck: {
                        onToggleCheck()
                        dismiss()
                    },
                    onEdit: onEdit,
                    onDelete: onDelete
                )
                .padding(LAASpace.s16)
            }
            .background(LAAColor.background.ignoresSafeArea())
            .navigationTitle(Text(verbatim: item.name))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String("Done")) { dismiss() }
                        .accessibilityIdentifier("laa.today.routine.detail.done")
                }
            }
        }
    }
}

private struct LAATodayRoutineDetailContent: View {
    let item: LAAOwnerRoutineItem
    let isChecked: Bool
    let onToggleCheck: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void
    @State private var confirmDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: LAASpace.s16) {
            VStack(alignment: .leading, spacing: LAASpace.s4) {
                Text(verbatim: item.time.map { "\(item.period) · \($0)" } ?? item.period)
                    .laaTextStyle(.note)
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.link)
                Text(verbatim: item.name)
                    .laaTextStyle(.heading)
                    .foregroundStyle(LAAColor.text)
            }

            VStack(alignment: .leading, spacing: LAASpace.s12) {
                detailBlock(title: "行動", body: item.action)
                if let firstStep = item.firstStep, !firstStep.isEmpty {
                    detailBlock(title: "最初の一歩", body: firstStep)
                }
                HStack {
                    Text(verbatim: "状態")
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.secondaryText)
                    Spacer()
                    Text(verbatim: item.parsedStatus.jaTitle)
                        .laaTextStyle(.body)
                        .foregroundStyle(LAAColor.text)
                }
                .padding(.vertical, LAASpace.s8)
                .overlay(alignment: .bottom) { Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule) }
            }

            HStack(spacing: LAASpace.s12) {
                Button(action: onToggleCheck) {
                    Text(verbatim: isChecked ? "未完了に戻す" : "今日を達成にする")
                }
                .laaButton(.primary)
                .accessibilityIdentifier("laa.today.routine.detail.toggle")

                Button(action: onEdit) {
                    Text(verbatim: "編集")
                }
                .laaButton(.secondary)
                .accessibilityIdentifier("laa.today.routine.detail.edit")
            }

            Text(verbatim: "Alstroemeria（Real › Habits）の正本と同期しています。")
                .laaTextStyle(.note)
                .foregroundStyle(LAAColor.secondaryText)

            Button(role: .destructive) {
                confirmDelete = true
            } label: {
                Text(verbatim: "このルーティンを削除")
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.attention)
                    .frame(minHeight: LAASpacing.minimumTouchTarget)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("laa.today.routine.detail.delete")
            .confirmationDialog(Text(verbatim: "「\(item.name)」を削除しますか？"), isPresented: $confirmDelete, titleVisibility: .visible) {
                Button(String("削除"), role: .destructive, action: onDelete)
                Button(String("キャンセル"), role: .cancel) {}
            }
        }
    }

    private func detailBlock(title: String, body: String) -> some View {
        VStack(alignment: .leading, spacing: LAASpace.s4) {
            Text(verbatim: title)
                .laaTextStyle(.note)
                .foregroundStyle(LAAColor.secondaryText)
            Text(verbatim: body)
                .laaTextStyle(.body)
                .foregroundStyle(LAAColor.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, LAASpace.s12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule) }
    }
}

// MARK: - Create / Edit Routine Sheet

private struct LAATodayRoutineEditorSheet: View {
    let existing: LAAOwnerRoutineItem?
    let onCreate: (LAAOwnerRoutineCreatePayload) async -> Bool
    let onPatch: (String, LAAOwnerRoutinePatchPayload) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var period: String
    @State private var useCustomPeriod: Bool
    @State private var customPeriod: String
    @State private var hasTime: Bool
    @State private var hour: Int
    @State private var minute: Int
    @State private var action: String
    @State private var firstStep: String
    @State private var status: LAAOwnerRoutineStatus
    @State private var saving = false

    init(
        existing: LAAOwnerRoutineItem?,
        onCreate: @escaping (LAAOwnerRoutineCreatePayload) async -> Bool,
        onPatch: @escaping (String, LAAOwnerRoutinePatchPayload) async -> Bool
    ) {
        self.existing = existing
        self.onCreate = onCreate
        self.onPatch = onPatch
        let initialPeriod = existing?.period ?? "起床後"
        let isPreset = LAATodayRoutineEngine.presetPeriods.contains(initialPeriod)
        _name = State(initialValue: existing?.name ?? "")
        _period = State(initialValue: isPreset ? initialPeriod : "起床後")
        _useCustomPeriod = State(initialValue: !isPreset)
        _customPeriod = State(initialValue: isPreset ? "" : initialPeriod)
        if let parsed = LAATodayRoutineEngine.parseTime(existing?.time) {
            _hasTime = State(initialValue: true)
            _hour = State(initialValue: parsed.hour)
            _minute = State(initialValue: parsed.minute)
        } else {
            _hasTime = State(initialValue: existing == nil)
            _hour = State(initialValue: 7)
            _minute = State(initialValue: 0)
        }
        _action = State(initialValue: existing?.action ?? "")
        _firstStep = State(initialValue: existing?.firstStep ?? "")
        _status = State(initialValue: existing?.parsedStatus ?? .adopted)
    }

    private var effectivePeriod: String {
        useCustomPeriod ? customPeriod.trimmingCharacters(in: .whitespacesAndNewlines) : period
    }

    private var canSave: Bool {
        !saving
            && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !effectivePeriod.isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(header: Text(verbatim: "ルーティン")) {
                    TextField(String("名前（例：朝のストレッチ）"), text: $name)
                        .accessibilityIdentifier("laa.today.routine.editor.name")
                    Toggle(String("区分を自由入力する"), isOn: $useCustomPeriod)
                    if useCustomPeriod {
                        TextField(String("区分（例：休日・朝）"), text: $customPeriod)
                    } else {
                        Picker(String("区分"), selection: $period) {
                            ForEach(LAATodayRoutineEngine.presetPeriods, id: \.self) { p in
                                Text(verbatim: p).tag(p)
                            }
                        }
                    }
                    Toggle(String("時刻を設定"), isOn: $hasTime)
                    if hasTime {
                        HStack {
                            Picker(String("時"), selection: $hour) {
                                ForEach(0..<24, id: \.self) { h in
                                    Text(verbatim: String(format: "%02d時", h)).tag(h)
                                }
                            }
                            Picker(String("分"), selection: $minute) {
                                ForEach(stride(from: 0, to: 60, by: 5).map { $0 }, id: \.self) { m in
                                    Text(verbatim: String(format: "%02d分", m)).tag(m)
                                }
                            }
                        }
                    }
                }

                Section(header: Text(verbatim: "詳細")) {
                    TextField(String("やること（詳細）"), text: $action, axis: .vertical)
                        .lineLimit(2...5)
                        .accessibilityIdentifier("laa.today.routine.editor.action")
                    TextField(String("最初の一歩（任意）"), text: $firstStep)
                    Picker(String("状態"), selection: $status) {
                        ForEach(LAAOwnerRoutineStatus.allCases) { st in
                            Text(verbatim: st.jaTitle).tag(st)
                        }
                    }
                }

                Section(footer: Text(verbatim: "保存するとAlstroemeria（Real › Habits）の正本へ即時反映されます。")) {
                    EmptyView()
                }
            }
            .scrollContentBackground(.hidden)
            .background(LAAColor.background)
            .navigationTitle(Text(verbatim: existing == nil ? "ルーティンを追加" : "ルーティンを編集"))
            .navigationBarTitleDisplayMode(.inline)
            .tint(LAAColor.link)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String("Cancel")) { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String("Save")) {
                        Task { await submit() }
                    }
                    .disabled(!canSave)
                    .accessibilityIdentifier("laa.today.routine.editor.save")
                }
            }
        }
    }

    @MainActor
    private func submit() async {
        saving = true
        defer { saving = false }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAction = action.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedStep = firstStep.trimmingCharacters(in: .whitespacesAndNewlines)
        let timeValue: String? = hasTime ? LAATodayRoutineEngine.formatTime(hour: hour, minute: minute) : nil
        let ok: Bool
        if let existing {
            let patch = LAAOwnerRoutinePatchPayload(
                period: effectivePeriod,
                time: timeValue ?? "",
                name: trimmedName,
                action: trimmedAction.isEmpty ? trimmedName : trimmedAction,
                firstStep: trimmedStep,
                goalId: existing.goalId,
                status: status.rawValue
            )
            ok = await onPatch(existing.id, patch)
        } else {
            let payload = LAAOwnerRoutineCreatePayload(
                period: effectivePeriod,
                time: timeValue,
                name: trimmedName,
                action: trimmedAction.isEmpty ? trimmedName : trimmedAction,
                firstStep: trimmedStep.isEmpty ? nil : trimmedStep,
                goalId: nil,
                status: status.rawValue
            )
            ok = await onCreate(payload)
        }
        if ok { dismiss() }
    }
}

private struct LAATodayRoutineScheduleSheet: View {
    let currentLabel: String
    let onSave: (String) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var label: String
    @State private var saving = false

    init(currentLabel: String, onSave: @escaping (String) async -> Bool) {
        self.currentLabel = currentLabel
        self.onSave = onSave
        _label = State(initialValue: currentLabel)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(header: Text(verbatim: "スケジュール名")) {
                    TextField(String("例：平日・出勤日"), text: $label)
                }
            }
            .scrollContentBackground(.hidden)
            .background(LAAColor.background)
            .navigationTitle(Text(verbatim: "スケジュール設定"))
            .navigationBarTitleDisplayMode(.inline)
            .tint(LAAColor.link)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String("Cancel")) { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String("Save")) {
                        saving = true
                        Task {
                            let ok = await onSave(label)
                            saving = false
                            if ok { dismiss() }
                        }
                    }
                    .disabled(saving || label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
#endif
