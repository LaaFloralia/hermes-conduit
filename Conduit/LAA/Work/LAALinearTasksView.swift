#if LAA_BUILD
import SwiftUI

/// Pure Mac split-view selection rules for Work › Tasks: preserves an explicit
/// Escape across `boardInputs` / poll updates, clears or advances a lingering
/// selection when a task is completed or archived, and never auto-selects rows
/// while viewing the archive.
enum LAALinearTasksDesktopSelection {
    enum EscapeAction: Equatable {
        case clearSearch
        case clearPicks
        case clearSelection
        case none
    }

    static func reconcile(
        current: String?,
        availableIDs: [String],
        navigableIDs: [String],
        archivedOnly: Bool,
        userCleared: Bool
    ) -> String? {
        if let current, availableIDs.contains(current) { return current }
        if archivedOnly { return nil }
        if current == nil && userCleared { return nil }
        return navigableIDs.first
    }

    static func returnSelection(current: String?, navigableIDs: [String]) -> String? {
        guard current == nil else { return nil }
        return navigableIDs.first
    }

    static func searchHandoffTarget(current: String?, navigableIDs: [String]) -> String? {
        if let current, navigableIDs.contains(current) { return current }
        return navigableIDs.first
    }

    static func escapeAction(
        searchFocused: Bool,
        query: String,
        hasPicks: Bool,
        batchInProgress: Bool,
        hasSelection: Bool
    ) -> EscapeAction {
        if searchFocused || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .clearSearch
        }
        if hasPicks && !batchInProgress {
            return .clearPicks
        }
        return hasSelection ? .clearSelection : .none
    }
}

/// Work's task list (owner, 2026-11-11: 「タスクがめちゃくちゃ見にくい」).
/// Sections by genre (or due date, assignee, priority) that fold, a box that
/// picks a task and a button under the controls that completes the picked
/// ones (owner, 2026-11-12), one line of glass controls (the range toggles,
/// the count menu and the grouping; 2026-11-14), and rows that show only
/// what is set. The sections are worked out once per change
/// of their inputs (`LAATaskBoard`), not on every redraw, and a refresh that
/// brings the same tasks changes nothing on screen.
struct LAALinearTasksView: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.laaDesktop) private var laaDesktop
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaWindowOnScreen) private var windowOnScreen
    @Environment(\.laaTabActive) private var tabActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var taskRoute = LAALinearTaskRoute.shared
    @ObservedObject private var searchRouter = LAASearchRouter.shared
    @ObservedObject private var linkRequest = LAAWorkLinkRequest.shared
    @ObservedObject var drafts: ComposerDraftStore
    /// The Work hub's search on the phone; the Mac column keeps its own field.
    var query = ""
    var createID = 0
    var onCreateConsumed: () -> Void = {}
    /// The list's pulldown can show the archive in place of the open tasks;
    /// it is not kept, so the tab always opens on the open tasks.
    @State private var archivedOnly = false
    @State private var items: [LAALinearTask] = []
    @State private var board = LAATaskBoard()
    @State private var quick: LAATaskQuickFilter = .all
    @State private var loading = false
    @State private var busy = false
    @State private var failure: String?
    /// A short note that clears itself (a running task's refused circle).
    @State private var notice: String?
    @State private var loaded = false
    @State private var loadID = UUID()
    @State private var loadedDevice: String?
    @State private var loadedArchive = false
    @State private var editor: Editor?
    @State private var detail: LAALinearTask?
    @State private var deleting: LAALinearTask?
    @State private var completing: LAALinearTask?
    @State private var acknowledge = false
    @State private var desktopSelection: DesktopSelection?
    @State private var userClearedSelection = false
    @State private var desktopSearch = ""
    @State private var pendingTaskTarget: String?
    /// The rows whose boxes are ticked. Picking writes nothing; the batch
    /// bar's button completes them.
    @State private var picks = LAATaskPicks()
    @State private var batchProgress: LAATaskBatchProgress?
    /// The picked tasks waiting on the confirmation a session asks for.
    @State private var confirmingBatch: [LAALinearTask]?
    @AppStorage(LAALinearTaskFilter.storageKey) private var filterRaw = LAALinearTaskFilter.related.rawValue
    @AppStorage(LAATaskGrouping.storageKey) private var groupingRaw = LAATaskGrouping.genre.rawValue
    @AppStorage(LAATaskFolding.storageKey) private var foldedRaw = ""
    @FocusState private var searchFocused: Bool
    @FocusState private var listFocused: Bool
    private struct Editor: Identifiable {
        var id: String
        var task: LAALinearTask?
    }
    private enum DesktopSelection: Equatable {
        case task(String)
    }

    private var journalKey: ComposerDraftKey {
        LAAWorkDrafts.key(deviceID: bridge.deviceID ?? "unpaired", target: "linear-owner-operation")
    }
    private var pending: ComposerDraftStore.Submission? { LAAWorkDrafts.pending(drafts, key: journalKey) }
    private var activeQuery: String { laaDesktop ? desktopSearch : query }
    private var searching: Bool { !activeQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var filter: LAALinearTaskFilter { LAALinearTaskFilter(rawValue: filterRaw) ?? .related }
    private var grouping: LAATaskGrouping { LAATaskGrouping(rawValue: groupingRaw) ?? .genre }
    private var groupingBinding: Binding<LAATaskGrouping> {
        Binding(get: { grouping }, set: { value in
            if reduceMotion { groupingRaw = value.rawValue }
            else { withAnimation(.snappy(duration: 0.25)) { groupingRaw = value.rawValue } }
        })
    }
    private var folded: Set<String> { LAATaskFolding.decode(foldedRaw) }
    private var locked: Bool { busy || pending != nil }

    private var boardInputs: LAATaskBoard.Inputs {
        LAATaskBoard.Inputs(items: items, archived: archivedOnly, filter: filter, quick: archivedOnly ? .all : quick,
                            query: activeQuery, grouping: grouping, day: LAADateText.string(Date(), .dateFile))
    }

    /// The rows in screen order, without the folded sections: what ↑↓ walk.
    private var visibleIDs: [String] {
        let closed = folded
        return board.sections.filter { !closed.contains($0.id) }.flatMap { $0.rows.map(\.id) }
    }

    /// How a task comes back from the archive: the phone swipes the row, the
    /// Mac uses the row's menu, so the hint names the one that is there.
    private var archivedFooter: String {
        guard archivedOnly else { return "LAA担当" }
        return laaDesktop ? "アーカイブしたタスクです。" : "アーカイブしたタスクです。スワイプで戻せます。"
    }

    private var archivedDescription: String {
        if archivedOnly {
            return laaDesktop ? "行を右クリックすると戻せます。" : "アーカイブしたタスクは、スワイプで戻せます。"
        }
        if quick != .all { return "「\(quick.title)」に当てはまるタスクはありません。" }
        return searching ? "短い番号（T12）か題名の一部で探せます。" : "＋から追加できます。"
    }

    private var emptyTitle: String {
        archivedOnly ? "No Archive" : searching || quick != .all ? "No Matching Tasks" : "No Tasks"
    }

    var body: some View {
        Group {
            if laaDesktop { desktopBody } else { phoneBody }
        }
        .tint(LAAColor.link)
        .refreshable { await load() }
        .onChange(of: boardInputs, initial: true) { _, inputs in
            board = LAATaskBoard(inputs)
            reconcileDesktopSelection()
        }
        .onChange(of: searchRouter.pendingTaskID, initial: true) { _, id in
            guard let id, !id.isEmpty else { return }
            searchRouter.pendingTaskID = nil
            pendingTaskTarget = id
            resolvePendingTaskTarget()
        }
        .onChange(of: linkRequest.generation, initial: true) { _, _ in
            guard let url = linkRequest.claim("work.linear.tasks"),
                  let id = LAALinearTaskRoute.issueID(from: url) else { return }
            pendingTaskTarget = id
            resolvePendingTaskTarget()
        }
        .onChange(of: items) { _, _ in resolvePendingTaskTarget() }
        .onChange(of: loaded) { _, _ in resolvePendingTaskTarget() }
        .onChange(of: loading) { _, _ in resolvePendingTaskTarget() }
        // A filter, a search, a fold or a completion that takes a picked row
        // off the screen also unpicks it.
        .onChange(of: visibleIDs) { _, ids in
            guard batchProgress == nil else { return }
            picks.keep(only: ids)
        }
        .onChange(of: createID, initial: true) { _, value in
            guard value > 0, !busy, pending == nil else { return }
            // A new task belongs to the open list, so creating leaves the archive.
            archivedOnly = false
            editor = Editor(id: UUID().uuidString.lowercased(), task: nil)
            onCreateConsumed()
        }
        .task(id: "\(bridge.revision)-\(shouldPoll)-\(archivedOnly)") {
            guard shouldPoll else { return }
            await load(quiet: loaded && loadedDevice == bridge.deviceID && loadedArchive == archivedOnly)
            // Only a task a staff member is still working on changes quickly;
            // leave the list quiet otherwise. The task ends with the view, so
            // another Work section, an inactive iPhone tab, a covering sheet,
            // an off-screen Mac window, or the background stops the loop.
            guard !archivedOnly else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                guard !Task.isCancelled, items.contains(where: { $0.isOpen && $0.isAgentActive }) else { continue }
                await load(quiet: true)
            }
        }
        .task(id: notice) {
            guard notice != nil else { return }
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            notice = nil
        }
        .sensoryFeedback(.selection, trigger: picks)
        .sheet(item: $taskRoute.target) { target in
            NavigationStack {
                LAAPersonalTaskDetailView(id: target.id, drafts: drafts)
                    .toolbar { LAAChromeToolbarItem(placement: .cancellationAction) {
                        LAACloseButton { taskRoute.target = nil }.accessibilityIdentifier("work.task.route.close")
                    } }
            }
            .environmentObject(bridge)
            .laaSheetSize(.page)
        }
        .sheet(item: $detail) { task in
            NavigationStack {
                LAAPersonalTaskDetailView(id: task.identifier.isEmpty ? task.id : "linear:\(task.identifier)", drafts: drafts,
                                          ref: task.ref, ownerTask: task, onCompleted: { id in
                    items.removeAll { $0.id == id }
                    detail = nil
                    Task { await load(quiet: true) }
                })
                    .toolbar { LAAChromeToolbarItem(placement: .cancellationAction) {
                        LAACloseButton { detail = nil }
                        #if DEBUG
                        .accessibilityIdentifier("work.task.detail.close")
                        #endif
                    } }
            }
            .environmentObject(bridge)
        }
        .sheet(item: $editor) { value in
            LAALinearTaskEditor(id: value.id, task: value.task, busy: busy || pending != nil, failure: $failure) { body in
                submit(method: value.task == nil ? "POST" : "PATCH", id: value.id,
                       body: body, version: value.task?.updatedAt)
            }
            .environmentObject(bridge)
            .laaSheetSize(.form)
        }
        .confirmationDialog(Text(verbatim: "このタスクを削除しますか？"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button(role: .destructive) {
                if let task = deleting { submit(method: "POST", id: task.id, body: nil, version: task.updatedAt, action: "archive") }
                deleting = nil
            } label: { Text(verbatim: "Delete") }
            Button(role: .cancel) { deleting = nil } label: { Text(verbatim: LAACopy.cancel) }
        } message: { Text(verbatim: "アーカイブに移り、あとで戻せます。") }
        .confirmationDialog(Text(verbatim: "完了にしますか？"), isPresented: Binding(get: { completing != nil },
            set: { if !$0 { completing = nil } }), titleVisibility: .visible) {
            Button {
                if let task = completing { complete(task) }
                completing = nil
            } label: { Text(verbatim: "Complete") }
            Button(role: .cancel) { completing = nil } label: { Text(verbatim: LAACopy.cancel) }
        } message: {
            Text(verbatim: completing.map(LAATaskRunCopy.completionMessage(for:)) ?? "")
        }
        .confirmationDialog(Text(verbatim: "操作の控えを閉じますか？"), isPresented: $acknowledge) {
            Button { if let pending { _ = drafts.finishSubmission(pending.id, restoring: false) }; Task { await load() } }
            label: { Text(verbatim: "結果を確認して閉じる") }
        } message: { Text(verbatim: "タスクの反映結果を確認した場合だけ閉じてください。この操作は変更を取り消しません。") }
    }

    // MARK: Shared pieces

    private var controls: some View {
        VStack(alignment: .leading, spacing: 0) {
            LAATaskControls(filter: filterBinding, grouping: groupingBinding, quick: $quick, archived: archiveBinding,
                            counts: board.counts, shown: board.total,
                            allFolded: !board.sections.isEmpty && board.sections.allSatisfy { folded.contains($0.id) },
                            foldAll: { fold in setFolded(fold ? Set(board.sections.map(\.id)) : []) })
            // Under the controls, only while something is picked.
            if !archivedOnly, !picks.isEmpty || batchProgress != nil {
                LAATaskBatchBar(count: batchProgress?.total ?? picks.count, progress: batchProgress,
                                enabled: bridge.status == .paired && !locked,
                                clear: { withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) { picks.clear() } },
                                complete: completeSelected)
                    .padding(.top, LAASpacing.x1)
                    // On the bar, so the popover points at the button pressed.
                    .confirmationDialog(Text(verbatim: LAATaskRunCopy.batchTitle(count: confirmingBatch?.count ?? 0)),
                                        isPresented: Binding(get: { confirmingBatch != nil },
                                                             set: { if !$0 { confirmingBatch = nil } }),
                                        titleVisibility: .visible) {
                        Button {
                            if let tasks = confirmingBatch { completeAll(tasks) }
                            confirmingBatch = nil
                        } label: { Text(verbatim: "Complete") }
                        Button(role: .cancel) { confirmingBatch = nil } label: { Text(verbatim: LAACopy.cancel) }
                    } message: {
                        Text(verbatim: LAATaskRunCopy.batchMessage(for: confirmingBatch ?? []))
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: picks.isEmpty)
    }

    /// The two toggles' range, kept on the device.
    private var filterBinding: Binding<LAALinearTaskFilter> {
        Binding(get: { filter }, set: { filterRaw = $0.rawValue })
    }

    /// The archive, chosen from the count menu; not kept.
    private var archiveBinding: Binding<Bool> {
        Binding(get: { archivedOnly }, set: { value in
            archivedOnly = value
            if laaDesktop {
                userClearedSelection = false
                if value { desktopSelection = nil }
            }
        })
    }

    private func header(_ section: LAATaskSection) -> some View {
        LAATaskSectionHeader(section: section, folded: folded.contains(section.id)) { toggleFold(section.id) }
    }

    private func toggleFold(_ id: String) {
        var value = folded
        if value.contains(id) { value.remove(id) } else { value.insert(id) }
        setFolded(value, keeping: board.sections.map(\.id))
    }

    /// Other groupings' folds are kept; only this grouping's are replaced.
    private func setFolded(_ value: Set<String>, keeping current: [String]? = nil) {
        let mine = Set(current ?? board.sections.map(\.id))
        let others = folded.subtracting(mine)
        let next = LAATaskFolding.encode(others.union(value))
        if reduceMotion { foldedRaw = next } else { withAnimation(.snappy(duration: 0.25)) { foldedRaw = next } }
    }

    private func rowView(_ row: LAATaskRowModel, selected: Bool = false) -> some View {
        LAATaskRow(row: row, showsGenre: grouping != .genre, picked: picks.contains(row.id), selected: selected,
                   desktop: laaDesktop, toggle: { togglePick(row) }, open: { open(row) })
            .equatable()
    }

    private func open(_ row: LAATaskRowModel) {
        if laaDesktop {
            userClearedSelection = false
            desktopSelection = .task(row.id)
            listFocused = true
        }
        else if !row.task.isArchived { detail = row.task }
    }

    private func resolvePendingTaskTarget() {
        guard let target = pendingTaskTarget, !target.isEmpty else { return }
        if let match = LAATaskBoard.matchingTask(for: target, in: items) {
            pendingTaskTarget = nil
            if match.isArchived && !archivedOnly { archivedOnly = true }
            if !match.isArchived && !filter.matches(match) { filterRaw = LAALinearTaskFilter.related.rawValue }
            if quick != .all { quick = .all }
            if laaDesktop && !desktopSearch.isEmpty { desktopSearch = "" }
            let resolvedBoard = LAATaskBoard(LAATaskBoard.Inputs(
                items: items,
                archived: match.isArchived ? true : archivedOnly,
                filter: filter,
                quick: .all,
                query: laaDesktop ? "" : query,
                grouping: grouping,
                day: LAADateText.string(Date(), .dateFile)
            ))
            if let section = resolvedBoard.sections.first(where: { $0.rows.contains(where: { $0.id == match.id }) }),
               folded.contains(section.id) {
                var next = folded
                next.remove(section.id)
                setFolded(next, keeping: resolvedBoard.sections.map(\.id))
            }
            if laaDesktop {
                userClearedSelection = false
                desktopSelection = .task(match.id)
                listFocused = true
            } else if !match.isArchived {
                detail = match
            } else {
                taskRoute.target = .init(id: match.identifier.isEmpty ? match.id : match.identifier)
            }
            return
        }
        guard loaded && !loading else { return }
        pendingTaskTarget = nil
        taskRoute.target = .init(id: target)
    }

    @ViewBuilder private var messages: some View {
        if let failure {
            HStack(alignment: .top, spacing: LAASpacing.x2) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(LAAColor.attention)
                Text(verbatim: failure).laaTextStyle(.secondary).foregroundStyle(LAAColor.text)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: LAASpacing.x2)
                Button { Task { await load() } } label: {
                    Text(verbatim: LAACopy.WorkTab.retry).laaTextStyle(.secondary).foregroundStyle(LAAColor.link)
                }.buttonStyle(.borderless).frame(minHeight: 44)
            }
            .accessibilityIdentifier("work.tasks.failure")
        }
        if let notice {
            Label { Text(verbatim: notice) } icon: { Image(systemName: "info.circle") }
                .laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
                .accessibilityIdentifier("work.tasks.notice")
        }
    }

    @ViewBuilder private var pendingNotice: some View {
        if let pending, !busy {
            VStack(alignment: .leading, spacing: LAASpacing.x2) {
                Text(verbatim: "保存結果を確認できませんでした。").foregroundStyle(LAAColor.attention)
                HStack(spacing: LAASpacing.x4) {
                    Button { startSend(pending, retry: true) } label: { Text(verbatim: "保存結果を確認") }
                        .disabled(busy || !LAAWorkDrafts.canRepeat(pending))
                    Button { acknowledge = true } label: { Text(verbatim: "結果を確認済み") }
                        .disabled(busy)
                }
                .buttonStyle(.borderless)
            }
            .laaTextStyle(.secondary)
        }
    }

    // MARK: Phone

    private var phoneBody: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 0) {
                    controls
                    Rectangle()
                        .fill(LAAColor.separator)
                        .frame(height: 0.5)
                        .padding(.top, LAASpacing.x1)
                }
                .listRowInsets(EdgeInsets(top: 0, leading: LAASpacing.horizontal, bottom: LAASpacing.x1,
                                          trailing: LAASpacing.horizontal))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            if failure != nil || notice != nil || (pending != nil && !busy) {
                Section {
                    messages
                    pendingNotice
                }
                .listRowInsets(EdgeInsets(top: 0, leading: LAASpacing.horizontal, bottom: 0, trailing: LAASpacing.horizontal))
                .listRowBackground(Color.clear)
            }
            if loading && !loaded { LAALoadingDots().listRowBackground(Color.clear) }
            ForEach(board.sections) { section in
                Section {
                    if !folded.contains(section.id) {
                        ForEach(section.rows) { row in phoneRow(row) }
                    }
                } header: {
                    header(section)
                        .padding(.horizontal, LAASpacing.horizontal)
                        .listRowInsets(EdgeInsets())
                        .background(LAAColor.background)
                }
            }
            if loaded && board.sections.isEmpty && !loading && failure == nil {
                ContentUnavailableView {
                    Label { Text(verbatim: emptyTitle) } icon: { Image(systemName: "checkmark.circle") }
                } description: {
                    Text(verbatim: archivedDescription)
                }.listRowBackground(Color.clear)
            }
            // A row, not a section footer: a plain list draws its footer on an
            // opaque band, so the caption would sit on white below the last row.
            Section {
                Text(verbatim: archivedFooter)
                    .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .listRowInsets(EdgeInsets(top: LAASpacing.x4, leading: LAASpacing.horizontal,
                                              bottom: LAASpacing.x4, trailing: LAASpacing.horizontal))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
        // Ruled rows on the paper, not a card per section (work-good).
        .listStyle(.plain).textCase(nil)
        // The controls sit right under the hub's search, not a section gap below.
        .contentMargins(.top, LAASpacing.x1, for: .scrollContent)
        .environment(\.defaultMinListRowHeight, 44)
        .scrollContentBackground(.hidden)
        .accessibilityIdentifier("work.tasks.list")
    }

    private func phoneRow(_ row: LAATaskRowModel) -> some View {
        let task = row.task
        return rowView(row)
            .listRowInsets(EdgeInsets(top: 0, leading: LAASpacing.horizontal, bottom: 0, trailing: LAASpacing.horizontal))
            .listRowBackground(picks.contains(row.id) ? LAAColor.selectionFill : Color.clear)
            .listRowSeparatorTint(LAAColor.separator)
            // The separator starts under the number, not under the box.
            .alignmentGuide(.listRowSeparatorLeading) { dimensions in dimensions[.leading] + 34 }
            .contextMenu {
                if archivedOnly {
                    Button {
                        submit(method: "POST", id: task.id, body: nil, version: task.updatedAt, action: "restore")
                    } label: { Label { Text(verbatim: "Restore") } icon: { Image(systemName: "arrow.uturn.backward") } }
                        .disabled(locked)
                } else {
                    Button { detail = task } label: { Label { Text(verbatim: "Details") } icon: { Image(systemName: "doc.text") } }
                    Button { editor = Editor(id: task.id, task: task) } label: {
                        Label { Text(verbatim: "Edit") } icon: { Image(systemName: "pencil") }
                    }
                    .accessibilityIdentifier("work.linear.edit")
                    .disabled(locked)
                    if task.isOpen {
                        Button { completing = task } label: {
                            Label { Text(verbatim: "Complete") } icon: { Image(systemName: "checkmark.circle") }
                        }.disabled(locked || task.completionBlockedReason != nil)
                    }
                    Divider()
                    Button(role: .destructive) { deleting = task } label: {
                        Label { Text(verbatim: "Delete") } icon: { Image(systemName: "trash") }
                    }.disabled(locked)
                }
            }
            .disabled(locked)
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if archivedOnly {
                    Button { submit(method: "POST", id: task.id, body: nil, version: task.updatedAt, action: "restore") } label: {
                        Label { Text(verbatim: "Restore") } icon: { Image(systemName: "arrow.uturn.backward") }
                    }.tint(LAAColor.link).disabled(locked)
                } else {
                    // First on the trailing edge, so a swipe ends on Complete.
                    Button {
                        guard task.completionBlockedReason == nil else { return }
                        completing = task
                    } label: {
                        Label { Text(verbatim: "Complete") } icon: { Image(systemName: "checkmark") }
                    }.tint(LAAColor.link)
                        .disabled(locked || task.completionBlockedReason != nil)
                    Button(role: .destructive) { deleting = task } label: {
                        Label { Text(verbatim: "Delete") } icon: { Image(systemName: "trash") }
                    }.disabled(locked)
                }
            }
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                if !archivedOnly {
                    Button { editor = Editor(id: task.id, task: task) } label: {
                        Label { Text(verbatim: "Edit") } icon: { Image(systemName: "pencil") }
                    }.tint(LAAColor.decorativeTan).disabled(locked)
                }
            }
    }

    // MARK: Mac

    private var boardRowIDs: [String] {
        board.sections.flatMap { $0.rows.map(\.id) }
    }

    private var selectedTaskID: String? {
        guard case let .task(id) = desktopSelection else { return nil }
        return id
    }

    private var selectedTask: LAALinearTask? {
        guard let id = selectedTaskID else { return nil }
        return items.first { $0.id == id }
    }

    private func reconcileDesktopSelection() {
        guard laaDesktop else { return }
        let next = LAALinearTasksDesktopSelection.reconcile(
            current: selectedTaskID,
            availableIDs: boardRowIDs,
            navigableIDs: visibleIDs,
            archivedOnly: archivedOnly,
            userCleared: userClearedSelection
        )
        let target = next.map(DesktopSelection.task)
        if desktopSelection != target {
            desktopSelection = target
        }
    }

    private func clearDesktopSelectionIfRemoved(_ id: String) {
        guard case let .task(selectedID) = desktopSelection,
              selectedID.lowercased() == id.lowercased() else { return }
        userClearedSelection = false
        desktopSelection = nil
    }

    nonisolated static func macCommands(
        paired: Bool,
        busy: Bool,
        hasPending: Bool,
        loading: Bool,
        modalPresented: Bool = false,
        create: @escaping () -> Void,
        focusSearch: @escaping () -> Void,
        reload: @escaping () -> Void
    ) -> LAAMacSectionCommands {
        LAAMacSectionCommands(
            newTitle: "New Task",
            canCreate: paired && !busy && !hasPending && !modalPresented,
            create: create,
            canSearch: !modalPresented,
            focusSearch: focusSearch,
            canReload: paired && !loading && !busy && !modalPresented,
            reload: reload
        )
    }

    private var desktopBody: some View {
        LAAMacListDetail(listWidth: 460) {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: LAASpacing.x2) {
                    controls
                    LAASearchField(placeholder: "Search", text: $desktopSearch,
                                   identifier: "work.tasks.desktop.search", focus: $searchFocused)
                        .onSubmit { handoffSearchToList() }
                        .onKeyPress(.downArrow) {
                            handoffSearchToList()
                            return .handled
                        }
                        .onKeyPress(.escape) {
                            desktopSearch = ""
                            searchFocused = false
                            listFocused = true
                            return .handled
                        }
                    messages
                    pendingNotice
                    if loading && !loaded { LAALoadingDots() }
                }
                .padding(.horizontal, LAASpacing.x4)
                .padding(.top, LAASpacing.x2)
                .padding(.bottom, LAASpacing.x3)
                Rectangle().fill(LAAColor.separator).frame(height: 1)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                            ForEach(board.sections) { section in
                                Section {
                                    if !folded.contains(section.id) {
                                        ForEach(section.rows) { row in desktopRow(row).id(row.id) }
                                    }
                                } header: {
                                    header(section)
                                        .padding(.horizontal, LAASpacing.x3)
                                        .padding(.top, LAASpacing.x2)
                                        .background(LAAColor.background)
                                }
                            }
                            if loaded && board.sections.isEmpty && !loading && failure == nil {
                                VStack(alignment: .leading, spacing: LAASpacing.x1) {
                                    Text(verbatim: emptyTitle).fontWeight(.semibold)
                                    Text(verbatim: archivedDescription).laaTextStyle(.secondary)
                                        .foregroundStyle(LAAColor.secondaryText)
                                }
                                .padding(LAASpacing.x4)
                            }
                        }
                        .padding(.horizontal, LAASpacing.x2)
                        .padding(.bottom, LAASpacing.x6)
                    }
                    .onChange(of: desktopSelection) { _, value in
                        guard case let .task(id)? = value else { return }
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { proxy.scrollTo(id) }
                    }
                }
            }
            .background(LAAColor.background)
            .accessibilityIdentifier("work.desktop.tasks.list")
            .focusable()
            .focusEffectDisabled()
            .focused($listFocused)
            .onAppear { listFocused = true }
            .onKeyPress(.upArrow) { move(-1); return .handled }
            .onKeyPress(.downArrow) { move(1); return .handled }
            // No key picks or completes a task: the list takes focus with the
            // first row open, so a stray key must not act on it. Picking is a
            // click on the box and completing a click on the batch button.
            .onKeyPress(.return) {
                if let first = LAALinearTasksDesktopSelection.returnSelection(current: selectedTaskID, navigableIDs: visibleIDs) {
                    userClearedSelection = false
                    desktopSelection = .task(first)
                }
                return .handled
            }
        } detail: {
            desktopDetail
        }
        .onKeyPress(.escape) {
            switch LAALinearTasksDesktopSelection.escapeAction(
                searchFocused: searchFocused,
                query: desktopSearch,
                hasPicks: !picks.isEmpty,
                batchInProgress: batchProgress != nil,
                hasSelection: desktopSelection != nil
            ) {
            case .clearSearch:
                desktopSearch = ""
                searchFocused = false
                listFocused = true
                return .handled
            case .clearPicks:
                picks.clear()
                return .handled
            case .clearSelection:
                userClearedSelection = true
                desktopSelection = nil
                listFocused = true
                return .handled
            case .none:
                return .ignored
            }
        }
        // ⌘N, ⌘F and ⌘R come from the menu bar, which reads the commands
        // this split publishes.
        .laaMacSectionCommands(Self.macCommands(
            paired: bridge.status == .paired,
            busy: busy,
            hasPending: pending != nil,
            loading: loading,
            modalPresented: editor != nil || taskRoute.target != nil || detail != nil
                || deleting != nil || completing != nil || confirmingBatch != nil || acknowledge,
            create: {
                guard bridge.status == .paired, !busy, pending == nil, editor == nil else { return }
                archivedOnly = false
                editor = Editor(id: UUID().uuidString.lowercased(), task: nil)
            },
            focusSearch: { searchFocused = true },
            reload: {
                guard bridge.status == .paired, !loading, !busy else { return }
                Task { await load(quiet: false) }
            }
        ))
        .accessibilityIdentifier("work.desktop.tasks")
    }

    private func desktopRow(_ row: LAATaskRowModel) -> some View {
        let task = row.task
        return rowView(row, selected: selectedTask?.id == row.id)
            .contextMenu {
                Button {
                    userClearedSelection = false
                    desktopSelection = .task(task.id)
                    listFocused = true
                } label: { Text(verbatim: "Open") }
                if task.isArchived {
                    Button {
                        submit(method: "POST", id: task.id, body: nil, version: task.updatedAt, action: "restore")
                    } label: { Text(verbatim: "Restore") }
                } else {
                    Button { editor = Editor(id: task.id, task: task) } label: { Text(verbatim: "Edit") }
                        .accessibilityIdentifier("work.linear.edit")
                    Button { completing = task } label: { Text(verbatim: "Complete") }
                        .disabled(locked || !task.isOpen || task.completionBlockedReason != nil)
                    Divider()
                    Button(role: .destructive) { deleting = task } label: { Text(verbatim: "Archive") }
                }
            }
            .disabled(locked)
            .help(Text(verbatim: task.title))
    }

    @ViewBuilder private var desktopDetail: some View {
        if let selectedTask {
            NavigationStack {
                LAAPersonalTaskDetailView(id: selectedTask.identifier.isEmpty ? selectedTask.id : "linear:\(selectedTask.identifier)", drafts: drafts,
                                          ref: selectedTask.ref, ownerTask: selectedTask, onCompleted: { id in
                    items.removeAll { $0.id == id }
                    picks.remove(id)
                    clearDesktopSelectionIfRemoved(id)
                    Task { await load(quiet: true) }
                })
                    .id(selectedTask.id)
            }
        } else {
            LAAMacEmptyDetail(symbol: "checklist", title: "タスクを選んでください。",
                              message: "左の一覧からタスクを選ぶと、ここに詳細とコメントを表示します。")
        }
    }

    private func handoffSearchToList() {
        searchFocused = false
        listFocused = true
        if let target = LAALinearTasksDesktopSelection.searchHandoffTarget(current: selectedTaskID, navigableIDs: visibleIDs) {
            userClearedSelection = false
            desktopSelection = .task(target)
        }
    }

    private func move(_ delta: Int) {
        let ids = visibleIDs
        let current = selectedTask.flatMap { ids.firstIndex(of: $0.id) }
        if let next = LAAWorkDesktopList.next(current: current, count: ids.count, delta: delta) {
            userClearedSelection = false
            desktopSelection = .task(ids[next])
        }
    }

    // MARK: Picking and the batch button

    /// The box only picks: nothing is written until the batch button. A
    /// running task says why it cannot be picked.
    private func togglePick(_ row: LAATaskRowModel) {
        guard batchProgress == nil, !row.task.isArchived, row.task.isOpen else { return }
        if !picks.contains(row.id), let reason = row.task.completionBlockedReason { notice = reason; return }
        picks.toggle(row.id)
    }

    /// The picked rows that are on screen, in screen order, as the list has
    /// them now (the latest `updatedAt` for If-Match).
    private var pickedTasks: [LAALinearTask] {
        picks.ordered(in: visibleIDs).compactMap { id in items.first { $0.id == id } }
    }

    /// Completes every picked task. Plain tasks go at once (the button is the
    /// second step); when one has a session to archive, one confirmation
    /// names them all first, as a single completion does.
    private func completeSelected() {
        let tasks = pickedTasks
        guard !tasks.isEmpty, bridge.status == .paired, !locked else { return }
        if let blocked = tasks.first(where: { $0.completionBlockedReason != nil }) {
            notice = blocked.completionBlockedReason
            picks.remove(blocked.id)
            return
        }
        if tasks.contains(where: { $0.run?.sessionId?.isEmpty == false }) { confirmingBatch = tasks; return }
        completeAll(tasks)
    }

    /// One after another on the protected path. Each confirmed completion
    /// leaves the list and the picks at once; a refused one stays picked
    /// with the reason, and an unknown outcome stops there, keeping the rest
    /// picked and its request on the device for the retry.
    private func completeAll(_ tasks: [LAALinearTask]) {
        guard !tasks.isEmpty, bridge.status == .paired, !busy, pending == nil else { return }
        busy = true
        failure = nil
        batchProgress = LAATaskBatchProgress(done: 0, total: tasks.count)
        Task {
            let result = await LAALinearTaskCompletion.completeAll(tasks, bridge: bridge, drafts: drafts,
                                                                   key: journalKey) { task, outcome in
                batchProgress?.done += 1
                guard outcome == .completed else { return }
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                    items.removeAll { $0.id == task.id }
                    picks.remove(task.id)
                    clearDesktopSelectionIfRemoved(task.id)
                }
            }
            batchProgress = nil
            busy = false
            await load(quiet: true)
            picks.keep(only: visibleIDs)
            let failed = tasks.compactMap { task in result.failed[task.id].map { (task, $0) } }
            failure = LAATaskRunCopy.batchFailure(completed: result.completed.count, failed: failed,
                                                  unknown: result.unknown.flatMap { id in tasks.first { $0.id == id } })
        }
    }

    private func submit(method: String, id: String, body: Data?, version: String?, action: String? = nil) {
        guard bridge.status == .paired, !busy, pending == nil else { return }
        let mutation = LAALinearTaskMutation(method: method, id: id, body: body, version: version, action: action)
        guard mutation.isValid, let data = try? JSONEncoder().encode(mutation),
              let item = LAAWorkDrafts.reserve(drafts, key: journalKey, text: "タスクの変更", body: data,
                                             idempotency: LAABridgeIdempotencyKey()) else {
            failure = "入力を端末に保存できません。もう一度お試しください。"; return
        }
        drafts.markSubmissionUnknown(item.id)
        startSend(item)
    }

    private func startSend(_ item: ComposerDraftStore.Submission, retry: Bool = false) {
        guard !busy else { return }
        busy = true
        Task { await send(item, retry: retry) }
    }

    private func send(_ item: ComposerDraftStore.Submission, retry: Bool = false) async {
        defer { busy = false }
        guard item.key == journalKey, LAAWorkDrafts.canRepeat(item),
              let (bytes, key) = LAAWorkDrafts.request(item),
              let mutation = try? JSONDecoder().decode(LAALinearTaskMutation.self, from: bytes), mutation.isValid else { return }
        failure = nil
        let device = bridge.deviceID
        if mutation.action == "complete" {
            switch await LAALinearTaskCompletion.send(item, bridge: bridge, drafts: drafts, device: device) {
            case .completed:
                items.removeAll { $0.id.lowercased() == mutation.id.lowercased() }
                picks.remove(mutation.id)
                clearDesktopSelectionIfRemoved(mutation.id)
                detail = nil
                await load(quiet: true)
            case .failed(let message):
                await load(quiet: true)
                failure = message
            case .unknown:
                failure = "保存結果を確認できません。接続を確認して、もう一度お試しください。"
            }
            return
        }
        do {
            if let action = mutation.action {
                struct ArchiveResult: Decodable { let id: String; let archived: Bool }
                let result: LAABridgeResponse<ArchiveResult> = try await bridge.request(method: mutation.method, path: mutation.path,
                    idempotencyKey: key, ifMatch: mutation.version)
                guard result.data.id == mutation.id, result.data.archived == (action == "archive") else { throw LAABridgeError.invalidResponse }
            } else {
                let result: LAABridgeResponse<LAALinearTask> = try await bridge.request(method: mutation.method, path: mutation.path,
                    jsonBody: mutation.body, idempotencyKey: key, ifMatch: mutation.version)
                guard result.data.id.lowercased() == mutation.id.lowercased() else { throw LAABridgeError.invalidResponse }
            }
            guard bridge.deviceID == device else { return }
            guard drafts.finishSubmission(item.id, restoring: false) else {
                failure = "反映されましたが、端末の控えを更新できません。再確認してください。"; return
            }
            if mutation.action == "archive" || mutation.action == "restore" {
                items.removeAll { $0.id.lowercased() == mutation.id.lowercased() }
                picks.remove(mutation.id)
                clearDesktopSelectionIfRemoved(mutation.id)
                if detail?.id.lowercased() == mutation.id.lowercased() { detail = nil }
            }
            editor = nil
            await load()
        } catch let error as LAABridgeHTTPError where [400, 403, 404, 412, 422, 428].contains(error.status)
            || (error.status == 409 && ["linear_owner_task_conflict", "linear_owner_task_archived"].contains(error.code ?? "")) {
            guard bridge.deviceID == device else { return }
            let archivedMessage = error.status == 409 && error.code == "linear_owner_task_archived"
                ? "このタスクはアーカイブ済みです。読み直してください。" : nil
            let scopeMessage = mutation.action == nil
                ? LAALinearTaskCreate.refusalMessage(status: error.status, code: error.code, body: mutation.body) : nil
            if retry {
                failure = scopeMessage ?? archivedMessage ?? "前の操作の結果は未確認です。タスクの状態を確認してください。"
            } else if !drafts.finishSubmission(item.id, restoring: false) {
                failure = "端末の控えを更新できません。入力を保持しています。"
            } else {
                failure = scopeMessage ?? archivedMessage ?? (error.status == 412 ? "ほかの場所で更新されています。編集画面を閉じて読み直してください。" : "操作が受け付けられませんでした。入力と接続を確認してください。")
            }
        } catch {
            guard bridge.deviceID == device else { return }
            editor = nil
            await reconcile(item, mutation: mutation, device: device)
        }
    }

    private func reconcile(_ item: ComposerDraftStore.Submission, mutation: LAALinearTaskMutation, device: String?) async {
        do {
            let current: LAALinearTask = try await bridge.read("/v1/linear-owner-tasks/\(mutation.id)")
            guard bridge.deviceID == device, mutation.isReflected(in: current),
                  drafts.finishSubmission(item.id, restoring: false) else { throw LAABridgeError.invalidResponse }
            if mutation.action == "archive" || mutation.action == "restore" {
                items.removeAll { $0.id.lowercased() == mutation.id.lowercased() }
                picks.remove(mutation.id)
                clearDesktopSelectionIfRemoved(mutation.id)
                if detail?.id.lowercased() == mutation.id.lowercased() { detail = nil }
            }
            editor = nil
            await load()
        } catch {
            if bridge.deviceID == device { failure = "保存結果を確認できません。接続を確認して、もう一度お試しください。" }
        }
    }

    /// Completing from a row's swipe or menu: one confirmation, then the same
    /// protected request path as every other task write.
    private func complete(_ task: LAALinearTask) {
        guard bridge.status == .paired, !busy, pending == nil else { return }
        if let reason = task.completionBlockedReason { notice = reason; return }
        busy = true
        failure = nil
        Task {
            defer { busy = false }
            switch await LAALinearTaskCompletion.complete(task, bridge: bridge, drafts: drafts, key: journalKey) {
            case .completed:
                items.removeAll { $0.id == task.id }
                picks.remove(task.id)
                clearDesktopSelectionIfRemoved(task.id)
                detail = nil
                await load(quiet: true)
            case .failed(let message):
                await load(quiet: true)
                failure = message
            case .unknown:
                failure = "保存結果を確認できません。接続を確認して、もう一度お試しください。"
            }
        }
    }

    private var shouldPoll: Bool {
        LAAAppActivityState.shouldPoll(
            scenePhase: scenePhase,
            isOnScreen: windowOnScreen,
            desktop: laaDesktop,
            tabActive: tabActive,
            covered: !laaDesktop && (detail != nil || taskRoute.target != nil || editor != nil)
        )
    }

    private func load(quiet: Bool = false) async {
        let device = bridge.deviceID
        if loadedDevice != device || loadedArchive != archivedOnly {
            // The pulldown switched between the open tasks and the archive:
            // each has its own snapshot, so one never shows as the other.
            if loadedDevice != device { editor = nil }
            items = []; loaded = false; loadedDevice = device; loadedArchive = archivedOnly
            if let device, let snapshot: LAALinearTaskCache.OwnerSnapshot = LAALinearTaskCache.read(device: device, scope: archivedOnly ? "archive" : "owner") {
                items = snapshot.items; loaded = true
            }
        }
        guard bridge.status == .paired else { return }
        let epoch = UUID(); loadID = epoch
        if !quiet { loading = true }
        defer { if !quiet, loadID == epoch { loading = false } }
        do {
            let page: LAAWorkPage<LAALinearTask> = try await bridge.read(archivedOnly ? "/v1/linear-owner-tasks?archived=only" : "/v1/linear-owner-tasks")
            guard loadID == epoch, device == bridge.deviceID, loadedArchive == archivedOnly, !Task.isCancelled else { return }
            guard page.nextCursor == nil else { throw LAABridgeError.invalidResponse }
            // The same tasks again (the 15-second refresh, a pull) change
            // nothing: no new sections, no redraw, no snapshot write.
            let changed = page.items != items
            if changed { items = page.items }
            if !loaded { loaded = true }
            // A quiet read (the 15-second refresh, the read after a write)
            // leaves a write's refusal on screen: only a read the owner asked
            // for clears it. A failed quiet read never sets one either.
            if !quiet, failure != nil { failure = nil }
            if changed, let device {
                let snapshot = LAALinearTaskCache.OwnerSnapshot(items: page.items)
                let scope = archivedOnly ? "archive" : "owner"
                // Encoding and the file write stay off the main thread.
                Task.detached(priority: .utility) { LAALinearTaskCache.save(snapshot, device: device, scope: scope) }
            }
            if !busy, let pending, let (bytes, _) = LAAWorkDrafts.request(pending),
               let mutation = try? JSONDecoder().decode(LAALinearTaskMutation.self, from: bytes), mutation.isValid {
                // A restarted app may have missed a successful reply. Read only;
                // never replace its key or replay a write during refresh.
                if let current: LAALinearTask = try? await bridge.read("/v1/linear-owner-tasks/\(mutation.id)"),
                   loadID == epoch, device == bridge.deviceID, mutation.isReflected(in: current) {
                    _ = drafts.finishSubmission(pending.id, restoring: false)
                }
            }
        } catch is CancellationError { return }
        catch {
            guard loadID == epoch, device == bridge.deviceID, !quiet else { return }
            failure = loaded ? "タスクの更新が止まっています。接続を確認してください。" : "タスクの一覧が応答しません。接続を確認して再試行してください。"
        }
    }
}

/// A task's number at the head of its row: the short number the owner says
/// (`T12`), or Linear's own identifier from a Bridge that sends none, so every
/// row carries a unique number. Muted, monospaced, in a column of its own.
struct LAATaskNumberLabel: View {
    let task: LAALinearTask
    @ScaledMetric(relativeTo: .footnote) private var width: CGFloat = 34

    static func number(_ task: LAALinearTask) -> String? {
        LAAWorkRef.display(task.ref) ?? LAAWorkRef.display(task.identifier)
    }

    var body: some View {
        if let value = Self.number(task) {
            Text(verbatim: value)
                .laaTextStyle(.secondary).fontWeight(.medium).monospacedDigit()
                .foregroundStyle(LAAColor.secondaryText)
                .lineLimit(1).fixedSize()
                .frame(minWidth: width, alignment: .leading)
                .accessibilityIdentifier("work.ref.\(value)")
        }
    }
}

struct LAALinearTaskEditor: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.dismiss) private var dismiss
    let id: String
    let task: LAALinearTask?
    let busy: Bool
    /// Live, so a refusal from the Bridge reaches the open form.
    @Binding var failure: String?
    let save: (Data) -> Void
    @State private var title: String
    @State private var detail: String
    @State private var priority: Int
    @State private var hasDueDate: Bool
    @State private var dueDate: Date
    /// "" is 社長; anything else is a `LAAStaff` raw value.
    @State private var assignee: String
    @State private var profile: String
    @State private var options: LAAWorkSessionOptions?
    @State private var optionsFailed = false
    @State private var localFailure: String?

    init(id: String, task: LAALinearTask?, busy: Bool, failure: Binding<String?>, save: @escaping (Data) -> Void) {
        self.id = id; self.task = task; self.busy = busy; self._failure = failure; self.save = save
        _title = State(initialValue: task?.title ?? "")
        _detail = State(initialValue: task?.description ?? "")
        _priority = State(initialValue: task?.priority ?? 0)
        _hasDueDate = State(initialValue: task?.dueDate != nil)
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyy-MM-dd"
        _dueDate = State(initialValue: task?.dueDate.flatMap { formatter.date(from: $0) } ?? Date())
        // A new task goes to Monet until the owner chooses someone else, as
        // the create form promises.
        _assignee = State(initialValue: task == nil ? LAAStaff.monet.rawValue : "")
        _profile = State(initialValue: "")
    }

    #if DEBUG
    /// Snapshots show the create form with its model rows already resolved.
    init(id: String, task: LAALinearTask?, busy: Bool, failure: Binding<String?>, options: LAAWorkSessionOptions?,
         save: @escaping (Data) -> Void) {
        self.init(id: id, task: task, busy: busy, failure: failure, save: save)
        _options = State(initialValue: options)
        _profile = State(initialValue: options?.defaultProfile ?? options?.profiles.first?.id ?? "")
    }
    #endif

    private var staff: String? { assignee.isEmpty ? nil : assignee }
    private var selectedProfile: LAAWorkSessionOptions.Profile? { options?.profiles.first { $0.id == profile } }
    private var titleText: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool {
        guard !busy, !titleText.isEmpty, titleText.utf16.count <= 200, detail.utf16.count <= 20000 else { return false }
        guard task == nil, staff != nil else { return true }
        // A staff task is refused without one of the Bridge's profiles.
        return selectedProfile != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(text: $title, axis: .vertical) { Text(verbatim: "Title") }
                        .accessibilityIdentifier("work.linear.title")
                    TextField(text: $detail, axis: .vertical) { Text(verbatim: "Description") }.lineLimit(4...10)
                }
                Section {
                    if let task {
                        LabeledContent { Text(verbatim: task.assigneeDisplay) } label: { Text(verbatim: LAACopy.WorkTab.ownerFilter) }
                        if let model = task.run?.profileLabel ?? task.run?.profile {
                            LabeledContent { Text(verbatim: model) } label: { Text(verbatim: "Model") }
                        }
                        Text(verbatim: "担当とモデルは作成後に変えません。")
                            .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                    } else {
                        Picker(selection: $assignee) {
                            Text(verbatim: "社長").tag("")
                            ForEach(LAATaskStaff.assignable, id: \.rawValue) { item in
                                Text(verbatim: item.name).tag(item.rawValue)
                            }
                        } label: { Text(verbatim: LAACopy.WorkTab.ownerFilter) }
                        .accessibilityIdentifier("work.linear.assignee")
                        if staff != nil { modelPicker }
                        if let footer = LAALinearTaskCreate.footer(staff: staff) {
                            Text(verbatim: footer)
                                .laaTextStyle(.secondary)
                                .foregroundStyle(LAAColor.secondaryText)
                                .accessibilityIdentifier("work.linear.createFooter")
                        }
                    }
                }
                Section {
                    Toggle(isOn: $hasDueDate) { Text(verbatim: "Due Date") }
                        .toggleStyle(.laaLiquidGlass)
                    if hasDueDate { DatePicker(selection: $dueDate, displayedComponents: .date) { Text(verbatim: "Date") } }
                    Picker(selection: $priority) {
                        ForEach(0...4, id: \.self) { value in Text(verbatim: LAALinearTask.priorityLabel(value)).tag(value) }
                    } label: { Text(verbatim: "Priority") }
                }
                if let message = localFailure ?? failure { Text(verbatim: message).foregroundStyle(LAAColor.attention) }
            }
            .disabled(busy)
            .navigationTitle(Text(verbatim: task == nil ? "Add Task" : "Edit Task"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                LAAChromeToolbarItem(placement: .cancellationAction) { LAACloseButton { dismiss() }.accessibilityIdentifier("work.task.editor.close") }
                ToolbarItem(placement: .confirmationAction) {
                    Button { commit() } label: { Text(verbatim: LAACopy.save) }
                        .disabled(!canSave)
                        .accessibilityIdentifier("work.linear.save")
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .task(id: bridge.revision) { await loadOptions() }
    }

    /// The same two capsules as a new session (LAAModelEffortPickers): the
    /// model, then the efforts that model offers. The profile id is what is
    /// sent, as before.
    @ViewBuilder private var modelPicker: some View {
        if let options, !options.profiles.isEmpty {
            let chosen = LAAWorkModelSelection.model(of: profile, in: options)
            let groups = LAAWorkModelSelection.harnesses(LAAWorkModelSelection.models(options), picker: options)
            let group = LAAWorkModelSelection.group(of: profile, fast: false, in: groups)
            HStack(spacing: LAASpacing.x2) {
                Text(verbatim: "Model").layoutPriority(1)
                Spacer(minLength: LAASpacing.x2)
                LAAModelEffortPickers(
                    harness: group?.harness,
                    model: selectedProfile?.model, provider: selectedProfile?.provider,
                    effort: selectedProfile?.effort, name: chosen?.label ?? "Select Model",
                    effortFixed: (chosen?.profiles.count ?? 0) == 1,
                    identifier: "work.linear",
                    menuKey: [profile, String(describing: groups), chosen?.id ?? "", group?.id ?? ""]
                        .joined(separator: "\u{1E}"),
                    sheetBuilder: .init {
                        LAAWorkModelSelection.pickerSnapshot(
                            groups: groups,
                            current: group,
                            chosen: chosen,
                            identifier: "work.linear.harness",
                            pick: { _, item in
                                if let next = LAAWorkModelSelection.profile(switchingTo: item, from: selectedProfile) { profile = next.id }
                            }
                        )
                    }
                ) {
                    if let chosen {
                        if chosen.profiles.count < 2 { LAAMenuReason(text: "このモデルで選べる推論はこれだけです。") }
                        Section {
                            ForEach(chosen.profiles) { item in
                                LAAEffortMenu.Row(effort: item.effort, selected: item.id == profile,
                                                  identifier: "work.linear.effort.\(item.effort)") { profile = item.id }
                            }
                        }
                    } else {
                        LAAMenuReason(text: "先にモデルを選んでください。")
                    }
                }
            }
        } else if optionsFailed {
            Button { Task { await loadOptions(force: true) } } label: { Text(verbatim: "Retry") }
        } else {
            LAALoadingDots()
        }
    }

    private func loadOptions(force: Bool = false) async {
        guard force || options == nil else { return }
        optionsFailed = false
        if let loaded: LAAWorkSessionOptions = try? await LAAWorkOptionsStore.read(bridge, force: force) {
            options = loaded
            if profile.isEmpty {
                profile = LAAWorkModelSelection.initialDefaultProfile(in: loaded, last: nil).profile
            }
        } else {
            optionsFailed = true
        }
    }

    private func commit() {
        localFailure = nil
        if task == nil {
            guard let data = LAALinearTaskCreate.body(id: id, title: titleText, description: detail,
                priority: priority, dueDate: hasDueDate ? LAALinearTask.today(dueDate) : nil,
                staff: staff, profile: staff == nil ? nil : profile) else {
                localFailure = "モデルを選んでください。"
                return
            }
            save(data)
        } else {
            let body: [String: Any] = ["title": titleText, "description": detail, "priority": priority,
                "dueDate": hasDueDate ? LAALinearTask.today(dueDate) as Any : NSNull()]
            if let data = try? JSONSerialization.data(withJSONObject: body, options: .sortedKeys) { save(data) }
        }
    }
}
#endif
